extends "res://demo/effects/one_shot_effect.gd"

const RELEASE_DELAY := 0.55
const IMPACT_DURATION := 0.8
const IMPACT_SPREAD := 2.3
const RIM_WIDTH := 1.05
const RELAXATION_TAIL := 1.1
const RELAXATION_MARGIN := 1.4
const FOG_TOP_FRACTION := 0.75
const SWEEP_GAIN := 2.35
const MAX_SWEEP_SPEED := 5.0

@onready var _cube: FogObstacle3D = $Cube
@onready var _start: Vector3 = _cube.global_position
@onready var _gravity := float(ProjectSettings.get_setting("physics/3d/default_gravity"))

var _landed_at := INF
var _front_half_width := 0.0


func rewind() -> void:
	_landed_at = INF
	_cube.enabled = false
	_cube.global_position = _start
	_front_half_width = _cube.box_size.x * _cube.global_basis.x.length() * 0.5


func advance(time: float, step: float, field: InteractiveFogField) -> void:
	if not is_inf(_landed_at):
		# 冲击源位于方块底部中央。等雾被推出后才启用足迹，避免固体遮挡冲击源。
		var elapsed := time - _landed_at
		if not _cube.enabled and elapsed >= IMPACT_DURATION:
			_cube.enabled = true
		if elapsed < IMPACT_DURATION + RELAXATION_TAIL:
			_relax_rim(field, _front_half_width + IMPACT_SPREAD)
		return

	var floor_y := field.get_ground_height(_start)
	var fall_time := maxf(time - RELEASE_DELAY, 0.0)
	var previous_y := _cube.global_position.y
	var bottom_y := maxf(_start.y - 0.5 * _gravity * fall_time * fall_time, floor_y)
	_cube.global_position.y = bottom_y
	if bottom_y >= previous_y:
		return
	var axis := _cube.global_basis.x
	var angle := atan2(axis.z, axis.x)
	if bottom_y == floor_y:
		_landed_at = time
		field.burst_square(_cube.global_position, _front_half_width, IMPACT_SPREAD,
			angle, IMPACT_DURATION, 1.2, RIM_WIDTH, true)
		_relax_rim(field, _front_half_width)
		return

	# 可见雾顶低于名义层高。对线性衰减的竖向密度积分，覆盖本步跨过雾顶的部分。
	var fog_height := field.settings.thickness * FOG_TOP_FRACTION
	var previous_depth := clampf(floor_y + fog_height - previous_y, 0.0, fog_height)
	var depth := clampf(floor_y + fog_height - bottom_y, 0.0, fog_height)
	var swept_fog := (depth * depth - previous_depth * previous_depth) / (2.0 * fog_height)
	var spread := minf(swept_fog * SWEEP_GAIN, MAX_SWEEP_SPEED * step)
	if spread > 0.0:
		field.push_square(_cube.global_position, _front_half_width + spread * 0.5,
			spread / step, angle, RIM_WIDTH)
		_front_half_width += spread
		_relax_rim(field, _front_half_width)


func _relax_rim(field: InteractiveFogField, half_width: float) -> void:
	var center := Vector2(_start.x, _start.z)
	var cube_axis := _cube.global_basis.x
	var axis := Vector2(cube_axis.x, cube_axis.z).normalized().abs()
	var extent := Vector2.ONE * ((half_width + RIM_WIDTH) * (axis.x + axis.y) + RELAXATION_MARGIN)
	field.relax_compressed_fog(Rect2(center - extent, extent * 2.0))
