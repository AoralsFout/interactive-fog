@tool
class_name InteractiveFogField
extends Node3D
## 对场景公开的雾场接口：管理参数、收集交互、驱动 GPU、同步 FogVolume。
## 本节点的 XZ 是雾场中心；未指定高度图时，Y 是雾层底部。
## 场景节点均由 .tscn 提供；本脚本只创建瞬态 GPU 资源和运行时材质副本。

signal textures_changed
signal appearance_changed
signal settings_replaced
## 播放中的固定步开始前触发。time 是该步结束时的模拟时间。
signal simulation_step_started(time: float, step: float)

@export var settings: FogSettings:
	set(value):
		if settings != null and settings.changed.is_connected(_on_settings_changed):
			settings.changed.disconnect(_on_settings_changed)
		settings = value
		if settings != null:
			settings.changed.connect(_on_settings_changed)
		_on_settings_changed()
		if is_inside_tree():
			settings_replaced.emit()
## 静态世界空间高度图，必须覆盖整个雾场的 XZ 区域。
@export var height_map: FogHeightMap:
	set(value):
		if height_map != null:
			height_map.changed.disconnect(_on_settings_changed)
		height_map = value
		if height_map != null:
			height_map.changed.connect(_on_settings_changed)
		_on_settings_changed()
## 编辑器中持续播放模拟。关闭后仍可修改外观，保留当前预览状态。
@export var preview_in_editor := true
@export var simulation_enabled := true
@export_node_path("FogVolume") var volume_path := NodePath("FogVolume")
@export_tool_button("重置雾场", "Reload") var reset_button: Callable = reset_simulation

## 缩放每帧积累的模拟时间。求解器的固定步长保持不变。
var playback_speed := 1.0:
	set(value):
		playback_speed = clampf(value, 0.25, 1.0)

var _simulation: FogSimulationGPU
var _volume: FogVolume
var _render_material: ShaderMaterial
var _appearance_dirty := true
var _needs_reset := true
var _resolution := 0
var _accumulator := 0.0
var _simulation_time := 0.0
var _obstacle_revision := -1
var _previous_obstacles := PackedFloat32Array()
var _previous_domain := Vector4(INF, INF, INF, INF)
var _interactor_positions: Dictionary = {}
var _cut_positions: Dictionary = {}
var _active_cuts: Array[FogCut] = []
var _pending_impulses: Array[PackedFloat32Array] = []
var _active_bursts: Array[FogBurst] = []
var _pending_square_pushes: Array[PackedFloat32Array] = []
var _compression_bounds := Rect2()
var _expansions := PackedFloat32Array()
var _warned_obstacle_limit := false
var _warned_stamp_limit := false
var _last_global_position := Vector3(INF, INF, INF)
var _height_map_warning := ""


func _ready() -> void:
	if settings == null:
		settings = FogSettings.new()
	_volume = get_node_or_null(volume_path) as FogVolume
	if _volume == null or not _volume.material is ShaderMaterial:
		push_error("交互雾：volume_path 必须指向带 ShaderMaterial 的 FogVolume。")
		set_process(false)
		return
	# 通过 RenderingServer 指派瞬态材质，不覆盖 .tscn 的 material 属性。
	# 这样编辑器保存场景时，不会把 Texture2DRD 等 GPU 临时资源写入场景文件。
	_render_material = _volume.material.duplicate() as ShaderMaterial
	RenderingServer.fog_volume_set_material(_volume.get_base(), _render_material.get_rid())
	_on_settings_changed()
	update_configuration_warnings()


func _exit_tree() -> void:
	# 恢复场景原材质后再释放 GPU 资源，兼容编辑器关闭场景和脚本热重载。
	if is_instance_valid(_volume) and _volume.material != null:
		RenderingServer.fog_volume_set_material(_volume.get_base(), _volume.material.get_rid())
	if _simulation != null:
		_simulation.shutdown()
		_simulation = null


func _process(delta: float) -> void:
	if settings == null or _render_material == null:
		return
	if _resolution != settings.resolution and _supports_gpu():
		_rebuild_simulation()
	if global_position != _last_global_position:
		_appearance_dirty = true
		_last_global_position = global_position
		update_configuration_warnings()
		update_gizmos()
	if _appearance_dirty:
		_apply_appearance()
		_appearance_dirty = false
	if _simulation == null:
		return
	var playing := simulation_enabled and (not Engine.is_editor_hint() or preview_in_editor)
	if not playing and not _needs_reset:
		# 暂停期间仍跟踪交互器，恢复时不会把静止期间的位移误当成巨大速度。
		_interactor_positions.clear()
		_cut_positions.clear()
		var domain := Vector4(settings.area_size.x, settings.area_size.y, global_position.x, global_position.z)
		if FogObstacle3D.footprint_revision != _obstacle_revision or domain != _previous_domain:
			# 暂停只冻结流动，移动障碍或调整区域仍应立刻更新静态遮罩。
			_advance_simulation(0.0)
		return
	var step := 1.0 / settings.simulation_hz
	_accumulator += minf(delta, 0.1) * playback_speed
	if _needs_reset or _accumulator >= step:
		# 每个画面最多提交一次，避免窗口卡住后排队大量 GPU 作业。
		# 模拟在极低帧率下会减速，这是比追帧爆发更适合此类视觉效果的退化方式。
		_accumulator = fmod(_accumulator, step)
		if playing:
			simulation_step_started.emit(_simulation_time + step, step)
		_advance_simulation(step)


func _supports_gpu() -> bool:
	return DisplayServer.get_name() != "headless" and RenderingServer.get_current_rendering_method() == "forward_plus"


func _rebuild_simulation() -> void:
	if _simulation != null:
		_simulation.shutdown()
	_simulation = FogSimulationGPU.new()
	_resolution = settings.resolution
	_simulation.start(_resolution, settings.get_density_resolution())
	_render_material.set_shader_parameter("state_texture", _simulation.state_texture)
	_render_material.set_shader_parameter("obstacle_texture", _simulation.obstacle_texture)
	_render_material.set_shader_parameter("coordinate_texture", _simulation.coordinate_texture)
	_render_material.set_shader_parameter("use_simulation", true)
	_appearance_dirty = true
	reset_simulation()
	textures_changed.emit()


func reset_simulation() -> void:
	_needs_reset = true
	_accumulator = 0.0
	_simulation_time = 0.0
	_obstacle_revision = -1
	_previous_obstacles.clear()
	_previous_domain = Vector4(INF, INF, INF, INF)
	_interactor_positions.clear()
	_cut_positions.clear()
	_active_cuts.clear()
	_pending_impulses.clear()
	_active_bursts.clear()
	_pending_square_pushes.clear()
	_compression_bounds = Rect2()
	_expansions.clear()


## 注入一次速度冲量；雾量由同一速度场搬运，不直接清除密度或指定浓雾环。
func disturb(world_position: Vector3, radius: float, velocity := Vector2.ZERO,
		swirl_speed := 0.0) -> void:
	if _pending_impulses.size() + _active_bursts.size() >= FogSimulationGPU.MAX_STAMPS:
		return
	_pending_impulses.append(PackedFloat32Array([
		world_position.x, world_position.z, maxf(radius, 0.05), swirl_speed,
		velocity.x, velocity.y, 0.0, 0.0,
	]))


## 径向扩散：推开中心、在移动波前压缩雾量，保留同一密度和材质坐标的历史。
func burst(world_position: Vector3, radius: float, duration := 0.65,
		strength := 1.0, swirl := 1.5, rim_width := 0.45) -> void:
	_queue_burst(world_position, radius, duration, maxf(strength, 0.0), swirl, rim_width)


## 从正方形足迹向外推雾。angle 是 XZ 平面中从 +X 朝 +Z 的弧度，spread 是每条边的位移。
func burst_square(world_position: Vector3, half_width: float, spread: float, angle := 0.0,
		duration := 0.8, strength := 1.0, rim_width := 0.45, quick_start := false) -> void:
	var start := maxf(half_width, 0.05)
	_queue_burst(world_position, start + maxf(spread, 0.0), duration, maxf(strength, 0.0),
		0.0, rim_width, start, angle, quick_start)


## 在下一个固定步沿当前方形波前推雾。speed 是四边各自朝外的速度。
func push_square(world_position: Vector3, half_width: float, speed: float, angle := 0.0,
		rim_width := 0.45) -> void:
	if speed <= 0.0 or _burst_limit_reached():
		return
	_pending_square_pushes.append(FogBurst.pack_wave(world_position, maxf(half_width, 0.05),
		minf(speed, FogBurst.MAX_SPEED), maxf(rim_width, 0.08),
		FogSimulationGPU.ShockType.SQUARE, Vector2.from_angle(angle)))


## 本固定步内，把世界 XZ 范围里的过量密度搬向相邻稀处。
func relax_compressed_fog(world_bounds: Rect2) -> void:
	if world_bounds.has_area():
		_compression_bounds = _compression_bounds.merge(world_bounds) if _compression_bounds.has_area() else world_bounds


## 向中心聚雾，沿用径向扩散的通量搬运与障碍遮挡。
func gather(world_position: Vector3, radius: float, duration := 0.24, strength := 0.18) -> void:
	_queue_burst(world_position, radius, duration, -maxf(strength, 0.0), 0.0, 0.25)


func _queue_burst(world_position: Vector3, radius: float, duration: float,
		strength: float, swirl: float, rim_width: float, square_half_width := 0.0, angle := 0.0,
		quick_start := false) -> void:
	if _burst_limit_reached() or _pending_impulses.size() + _active_bursts.size() >= FogSimulationGPU.MAX_STAMPS:
		return
	_active_bursts.append(FogBurst.new(
		world_position, radius, duration, strength, swirl, rim_width, square_half_width, angle, quick_start))


func _burst_limit_reached() -> bool:
	return _active_bursts.size() + _pending_square_pushes.size() >= FogSimulationGPU.MAX_BURSTS


func get_coordinate_texture() -> Texture2D:
	return _simulation.coordinate_texture if _simulation != null else null


## 沿线段拨雾，密度与材质坐标共享守恒搬运。direction 为零时向两侧拨开，非零时统一沿世界 XZ 方向推送。
func part(from: Vector3, to: Vector3, radius := 0.65, speed := 3.0, duration := 0.3,
		direction := Vector2.ZERO) -> void:
	if _active_cuts.size() >= FogSimulationGPU.MAX_CUT_SEGMENTS:
		_active_cuts.pop_front()
	_active_cuts.append(FogCut.new(from, to, radius, speed, duration, direction))


func get_diagnostics_texture() -> Texture2D:
	return _simulation.diagnostics_texture if _simulation != null else null


func get_state_texture() -> Texture2D:
	return _simulation.state_texture if _simulation != null else null


func get_obstacle_texture() -> Texture2D:
	return _simulation.obstacle_texture if _simulation != null else null


func get_simulation_time() -> float:
	return _simulation_time


func _advance_simulation(step: float) -> void:
	var obstacles := _previous_obstacles
	if _obstacle_revision != FogObstacle3D.footprint_revision:
		obstacles = _collect_obstacles()
		_obstacle_revision = FogObstacle3D.footprint_revision
	_expansions.clear()
	var stamps := _collect_stamps(step) if step > 0.0 else PackedFloat32Array()
	var domain := Vector4(settings.area_size.x, settings.area_size.y, global_position.x, global_position.z)
	var reset := _needs_reset or domain != _previous_domain
	var rebuild := reset or obstacles != _previous_obstacles
	if step == 0.0 and not rebuild:
		return
	_previous_obstacles = obstacles
	_previous_domain = domain
	_simulation_time += step
	# 七个 vec4，所有计算阶段通过 fluid_common.glslinc 共用此布局。
	var parameters := PackedFloat32Array([
		domain.x, domain.y, domain.z, domain.w,
		settings.wind_velocity.x, settings.wind_velocity.y, settings.turbulence_strength, settings.turbulence_scale,
		step, _simulation_time, log(2.0) / settings.inflow_half_life, settings.velocity_damping,
		settings.wind_response, settings.max_speed, settings.downslope_strength, settings.max_downslope_speed,
		float(obstacles.size()) / 8.0, float(stamps.size()) / FogSimulationGPU.STAMP_FLOAT_COUNT,
		1.0 if reset else 0.0, float(_resolution),
		settings.density_variation, settings.density_pattern_scale, settings.detail_reset_period, 0.0,
		settings.vorticity_strength, float(_expansions.size()) / FogSimulationGPU.SHOCK_FLOAT_COUNT, 0.0, settings.max_compressed_density,
	])
	var slope_texture: Texture2D
	var slope_bounds := Rect2()
	if step > 0.0 and not reset and settings.downslope_strength > 0.0 and height_map != null and _get_height_map_warning().is_empty():
		slope_texture = height_map.get_height_texture()
		slope_bounds = height_map.world_bounds
	var compression_bounds := _compression_bounds
	if step > 0.0:
		_compression_bounds = Rect2()
	_simulation.advance(parameters, stamps, obstacles, rebuild, settings.pressure_iterations, _expansions,
			settings.multigrid_cycles if settings.pressure_solver == FogSettings.PressureSolver.MULTIGRID else 0,
			slope_texture, slope_bounds, compression_bounds)
	_render_material.set_shader_parameter("simulation_time", _simulation_time)
	_needs_reset = false


func _collect_obstacles() -> PackedFloat32Array:
	var data := PackedFloat32Array()
	for node in get_tree().get_nodes_in_group(&"interactive_fog_obstacles"):
		var obstacle := node as FogObstacle3D
		if obstacle == null or not obstacle.enabled:
			continue
		if data.size() >= FogSimulationGPU.MAX_OBSTACLES * 8:
			if not _warned_obstacle_limit:
				push_warning("交互雾：最多支持 32 个障碍足迹，超出部分已忽略。")
				_warned_obstacle_limit = true
			break
		data.append_array(obstacle.pack_gpu_data())
	return data


func _collect_stamps(step: float) -> PackedFloat32Array:
	var data := PackedFloat32Array()
	# 一次性冲击转换为每秒速率，GPU 乘 dt 后得到与频率无关的冲量。
	# 将切向与方向速度冲量转换为加速度，位置与半径保持米制。
	for impulse in _pending_impulses:
		var rate := impulse.duplicate()
		for i in range(3, 6):
			rate[i] /= step
		data.append_array(rate)
	_pending_impulses.clear()
	var ongoing_bursts: Array[FogBurst] = []
	for wave in _active_bursts:
		data.append_array(wave.advance(step))
		_expansions.append_array(wave.pack_expansion())
		if not wave.is_finished():
			ongoing_bursts.append(wave)
	_active_bursts = ongoing_bursts
	for push in _pending_square_pushes:
		_expansions.append_array(push)
	_pending_square_pushes.clear()
	var live_positions: Dictionary = {}
	var live_cut_positions: Dictionary = {}
	for node in get_tree().get_nodes_in_group(&"interactive_fog_interactors"):
		var interactor := node as FogInteractor3D
		if interactor == null:
			continue
		var id := interactor.get_instance_id()
		var position_now := interactor.global_position
		var previous: Vector3 = _interactor_positions.get(id, position_now)
		live_positions[id] = position_now
		# 各雾场分别保存采样位置，多雾场可共享同一交互器而不会互相消耗状态。
		var velocity := Vector2(position_now.x - previous.x, position_now.z - previous.z) / step
		if not interactor.enabled:
			continue
		if not _interactor_reaches_fog(position_now, interactor.vertical_reach):
			continue
		if interactor.mode == FogInteractor3D.Mode.PART:
			var cut_previous: Vector3 = _cut_positions.get(id, position_now)
			live_cut_positions[id] = position_now
			if _cut_positions.has(id) and (velocity.length() > interactor.minimum_speed or interactor.emit_when_stationary):
				part(cut_previous, position_now, interactor.radius, interactor.part_speed, interactor.part_duration)
			continue
		if not interactor.emit_when_stationary and velocity.length() < interactor.minimum_speed:
			continue
		if data.size() >= FogSimulationGPU.MAX_STAMPS * FogSimulationGPU.STAMP_FLOAT_COUNT:
			if not _warned_stamp_limit:
				push_warning("交互雾：单步最多支持 16 个交互作用，超出部分已忽略。")
				_warned_stamp_limit = true
			continue
		data.append_array(interactor.pack_gpu_stamp(velocity.limit_length(settings.max_speed * 2.0)))
	_interactor_positions = live_positions
	_cut_positions = live_cut_positions
	var ongoing_cuts: Array[FogCut] = []
	for cut in _active_cuts:
		_expansions.append_array(cut.advance(step))
		if not cut.is_finished():
			ongoing_cuts.append(cut)
	_active_cuts = ongoing_cuts
	return data


func _interactor_reaches_fog(position: Vector3, reach: float) -> bool:
	if reach < 0.0:
		return true
	var thickness := settings.get_volume_height()
	if height_map == null:
		return absf(position.y - global_position.y) <= thickness + reach
	var relative_height := position.y - get_ground_height(position)
	return relative_height >= -reach and relative_height <= thickness + reach


## World-space ground Y, or INF outside a configured height map.
func get_ground_height(world_position: Vector3) -> float:
	if height_map == null:
		return global_position.y
	return height_map.sample_height(Vector2(world_position.x, world_position.z))


func get_render_height_map() -> FogHeightMap:
	return height_map if _get_height_map_warning().is_empty() else null


## Vertical bounds relative to this node, for the volume and its editor gizmo.
func get_volume_y_bounds() -> Vector2:
	var thickness := settings.get_volume_height()
	if height_map == null or not _get_height_map_warning().is_empty():
		return Vector2(0.0, thickness)
	var limits := height_map.get_height_limits(_get_area_bounds())
	return limits - Vector2.ONE * global_position.y + Vector2(0.0, thickness)


func _get_area_bounds() -> Rect2:
	var center := Vector2(global_position.x, global_position.z)
	return Rect2(center - settings.area_size * 0.5, settings.area_size)


func _get_height_map_warning() -> String:
	if height_map == null:
		return ""
	if not height_map.is_valid():
		return "雾场高度图需要有效的世界坐标范围、至少 2 × 2 的纹理及有限的高度数据。"
	if settings != null and not height_map.world_bounds.encloses(_get_area_bounds()):
		return "高度图必须覆盖整个雾场的 XZ 区域。"
	return ""


func _apply_appearance() -> void:
	var warning := _get_height_map_warning()
	if warning != _height_map_warning and not warning.is_empty() and not Engine.is_editor_hint():
		push_warning(warning)
	_height_map_warning = warning
	var bounds := get_volume_y_bounds()
	_volume.position = Vector3(0.0, (bounds.x + bounds.y) * 0.5, 0.0)
	_volume.size = Vector3(settings.area_size.x, bounds.y - bounds.x, settings.area_size.y)
	apply_render_parameters(_render_material)
	appearance_changed.emit()


func apply_render_parameters(material: ShaderMaterial) -> void:
	var terrain := get_render_height_map()
	var values := {
		"area_size": settings.area_size, "world_origin": global_position,
		"thickness": settings.thickness, "density": settings.density if _height_map_warning.is_empty() else 0.0,
		"use_height_map": terrain != null,
		"fog_albedo": settings.albedo, "fog_emission": settings.emission,
		"height_falloff": settings.height_falloff, "edge_fade": settings.edge_fade,
		"obstacle_fade": maxf(settings.obstacle_fade, settings.area_size[settings.area_size.max_axis_index()] / settings.resolution),
		"detail_scale": settings.detail_scale, "detail_amount": settings.detail_amount,
		"detail_reset_period": settings.detail_reset_period,
		"detail_sharpness": settings.detail_sharpness, "detail_warp": settings.detail_warp,
	}
	for key in values:
		material.set_shader_parameter(key, values[key])
	if terrain != null:
		var rect := terrain.world_bounds
		material.set_shader_parameter("height_map_rect", Vector4(rect.position.x, rect.position.y, rect.size.x, rect.size.y))
		material.set_shader_parameter("height_map_texture", terrain.get_height_texture())


func _on_settings_changed() -> void:
	_appearance_dirty = true
	if is_inside_tree():
		update_configuration_warnings()
		update_gizmos()


func _get_configuration_warnings() -> PackedStringArray:
	var warnings := PackedStringArray()
	if settings == null:
		warnings.append("请指定 FogSettings 资源；可在 Inspector 中新建或加载预设。")
	if RenderingServer.get_current_rendering_method() != "forward_plus":
		warnings.append("此 demo 的 FogVolume 渲染需要 Forward+。")
	if is_inside_tree() and not global_basis.is_equal_approx(Basis.IDENTITY):
		warnings.append("雾场沿世界 XZ 平面铺开：请保持自身及父节点旋转为零、缩放为一，使用 area_size 调整尺寸。")
	if is_inside_tree():
		var warning := _get_height_map_warning()
		if not warning.is_empty():
			warnings.append(warning)
	return warnings
