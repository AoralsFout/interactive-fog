extends "res://demo/effects/one_shot_effect.gd"

enum Phase { WAITING, CHARGING, CUTTING, SHOCK, WAKE }

const REPLAY_DELAY := 0.5
const CHARGE_TIME := 1.15
const GATHER_INTERVAL := 0.24
const CUT_TIME := 0.18
const CUT_SEGMENTS := 5
const SHOCK_TIME := 0.82

@onready var _obstacles: Array[FogObstacle3D] = [$Pillar, $Wall]

var _phase := Phase.WAITING
var _phase_time := 0.0
var _replaying := true
var _dragging := false
var _release_pending := false
var _core := Vector3.ZERO
var _target := Vector3.ZERO
var _aim_sample := Vector3.ZERO
var _heading := Vector3.RIGHT
var _charge := 0.0
var _gather_wait := 0.0
var _cut_length := 0.0
var _cut_segments := 0
var _shock_duration := 0.0


func _ready() -> void:
	visibility_changed.connect(_sync_obstacles)
	_sync_obstacles()


func rewind() -> void:
	_phase = Phase.WAITING
	_phase_time = 0.0
	_replaying = true
	_dragging = false
	_release_pending = false


func begin_drag(screen_position: Vector2, field: InteractiveFogField) -> bool:
	if _dragging or _release_pending or _phase in [Phase.CUTTING, Phase.SHOCK]:
		return false
	var target := _point_under_cursor(screen_position, field)
	if not _can_place(target, field):
		return false
	_replaying = false
	_dragging = true
	_begin_charge(target)
	return true


func track_drag(event: InputEvent, field: InteractiveFogField) -> void:
	if not _dragging:
		return
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT and not event.pressed:
		_release_drag()
	elif event is InputEventMouseMotion:
		var hovered := get_viewport().gui_get_hovered_control()
		if hovered != null and hovered.mouse_filter != Control.MOUSE_FILTER_IGNORE:
			return
		var target := _point_under_cursor(event.position, field)
		if _can_place(target, field):
			_aim_at(target)


func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT and _dragging:
		_release_drag()


func advance(time: float, step: float, field: InteractiveFogField) -> void:
	if _phase == Phase.WAITING and time >= REPLAY_DELAY:
		_begin_charge(_replay_target(0.0))
	if _phase == Phase.CHARGING and (_release_pending or (_replaying and _phase_time >= CHARGE_TIME)):
		_begin_cut(field)
	match _phase:
		Phase.CHARGING:
			if _replaying:
				_aim_at(_replay_target(_phase_time / CHARGE_TIME))
			_advance_charge(step, field)
		Phase.CUTTING:
			if _phase_time >= CUT_TIME:
				_begin_shock(field)
			else:
				_advance_cut(step, field)
		Phase.SHOCK:
			_advance_shock(step, field)
	_phase_time += step


func _begin_charge(target: Vector3) -> void:
	_phase = Phase.CHARGING
	_phase_time = 0.0
	_core = target
	_target = target
	_aim_sample = target
	_heading = global_basis.x.normalized()
	_charge = 0.0
	_gather_wait = 0.0


func _release_drag() -> void:
	_dragging = false
	_release_pending = true


func _advance_charge(step: float, field: InteractiveFogField) -> void:
	_charge = smoothstep(0.0, CHARGE_TIME, _phase_time + step)
	var next := _core.move_toward(_target, 5.0 * step * (1.0 - exp(-_core.distance_to(_target) * 2.5)))
	if _can_place(next, field):
		var movement := next - _core
		_core = next
		var side := _heading.cross(Vector3.UP) * 0.72
		var drag_impulse := Vector2(movement.x, movement.z) * 1.4
		var spin := lerpf(7.5, 14.0, _charge) * step
		field.disturb(_core + side, 1.95, drag_impulse, spin)
		field.disturb(_core - side, 1.95, drag_impulse, spin)

	_gather_wait -= step
	if _gather_wait <= 0.0001:
		field.gather(_core, lerpf(2.25, 3.10, _charge), 0.28, lerpf(0.66, 0.87, _charge))
		_gather_wait += GATHER_INTERVAL


func _begin_cut(field: InteractiveFogField) -> void:
	_phase = Phase.CUTTING
	_phase_time = 0.0
	_release_pending = false
	_cut_segments = 0
	var reach := lerpf(2.7, 5.4, _charge)
	_cut_length = 0.0
	# 在首个固体或场边界前停住，让冲击与后续流动在障碍两侧塑形。
	for sample in range(1, 1 + ceili(reach / 0.12)):
		var distance := minf(sample * 0.12, reach)
		if not _can_place(_core + _heading * distance, field):
			break
		_cut_length = distance


func _advance_cut(step: float, field: InteractiveFogField) -> void:
	if is_zero_approx(_cut_length):
		return
	var progress := minf((_phase_time + step) / CUT_TIME, 1.0)
	var segments := ceili(progress * CUT_SEGMENTS)
	var segment_length := _cut_length / CUT_SEGMENTS
	while _cut_segments < segments:
		var distance := segment_length * _cut_segments
		var start := _core + _heading * maxf(distance - 0.18, 0.0)
		var end := _core + _heading * (distance + segment_length)
		field.part(start, end, lerpf(0.68, 1.05, _charge), lerpf(4.2, 6.0, _charge), 0.32)
		_cut_segments += 1


func _begin_shock(field: InteractiveFogField) -> void:
	_phase = Phase.SHOCK
	_phase_time = 0.0
	_shock_duration = lerpf(0.48, SHOCK_TIME, _charge)
	var aim := Vector2(_heading.x, _heading.z)
	field.disturb(_core, 2.5, aim * lerpf(0.65, 1.8, _charge), 0.0)
	field.burst(_core, lerpf(2.65, 4.85, _charge), _shock_duration,
		lerpf(0.78, 0.98, _charge), lerpf(1.1, 3.8, _charge), lerpf(0.55, 0.82, _charge))


func _advance_shock(step: float, field: InteractiveFogField) -> void:
	var rollup_time := _shock_duration * 0.52
	if _phase_time < rollup_time and _phase_time + step >= rollup_time:
		# 波前掠过裂口两侧时给速度场一对反向旋流，之后由流体继续搬运余波。
		var downstream := _core + _heading * lerpf(1.2, 2.05, _charge)
		var lateral := _heading.cross(Vector3.UP) * lerpf(0.78, 1.4, _charge)
		for direction: float in [-1.0, 1.0]:
			var center := downstream + lateral * direction
			if _can_place(center, field):
				field.disturb(center, lerpf(1.45, 2.3, _charge), Vector2.ZERO,
					lerpf(2.7, 10.5, _charge) * direction)
	if _phase_time >= _shock_duration:
		_phase = Phase.WAKE


func _aim_at(target: Vector3) -> void:
	_target = target
	var travel := target - _aim_sample
	if travel.length_squared() >= 0.0144:
		_heading = travel.normalized()
		_aim_sample = target


func _replay_target(progress: float) -> Vector3:
	var start := Vector3(-4.25, 0.0, 2.35)
	var bend := Vector3(-3.9, 0.0, 0.2)
	var end := Vector3(-1.45, 0.0, 0.62)
	return to_global(start.lerp(bend, progress).lerp(bend.lerp(end, progress), progress))


func _point_under_cursor(screen_position: Vector2, field: InteractiveFogField) -> Vector3:
	var camera := get_viewport().get_camera_3d()
	if camera == null:
		return Vector3.INF
	var plane := Plane(Vector3.UP, field.global_position.y)
	var hit: Variant = plane.intersects_ray(camera.project_ray_origin(screen_position),
		camera.project_ray_normal(screen_position))
	return Vector3.INF if hit == null else hit


func _can_place(point: Vector3, field: InteractiveFogField) -> bool:
	if not point.is_finite():
		return false
	var offset := point - field.global_position
	var extent := field.settings.area_size * 0.5 - Vector2.ONE * 0.12
	if absf(offset.x) >= extent.x or absf(offset.z) >= extent.y:
		return false
	for obstacle in _obstacles:
		var local := obstacle.to_local(point)
		var xz := Vector2(local.x, local.z)
		var clearance := obstacle.padding + 0.08
		if obstacle.shape == FogObstacle3D.Shape.CIRCLE:
			if xz.length_squared() <= pow(obstacle.radius + clearance, 2.0):
				return false
		else:
			var half_size := obstacle.box_size * 0.5 + Vector2.ONE * clearance
			if absf(xz.x) <= half_size.x and absf(xz.y) <= half_size.y:
				return false
	return true


func _sync_obstacles() -> void:
	for obstacle in _obstacles:
		obstacle.enabled = is_visible_in_tree()
