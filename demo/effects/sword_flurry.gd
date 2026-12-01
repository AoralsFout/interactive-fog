extends "res://demo/effects/one_shot_effect.gd"

const SLASHES := [
	{"start": 0.45, "path": [Vector2(-5.45, 2.9), Vector2(-2.6, 1.2), Vector2(-0.45, -2.7)]},
	{"start": 0.77, "path": [Vector2(2.6, 1.8), Vector2(-0.9, 1.7), Vector2(-5.6, -2.35)]},
	{"start": 1.06, "path": [Vector2(-4.1, -3.7), Vector2(-3.6, 0.1), Vector2(-1.3, 3.6)]},
	{"start": 1.31, "path": [Vector2(2.3, -2.9), Vector2(-0.75, -0.85), Vector2(0.85, 3.25)]},
	{"start": 1.98, "path": [Vector2(5.8, -2.5), Vector2(-0.4, 6.65), Vector2(-7.1, -1.3)]},
]
const QUICK_SEGMENTS := 6
const FINISHER_WIND_SAMPLES := 7
const FINISHER_SEGMENTS := FINISHER_WIND_SAMPLES * 2
const FINISHER_WIND_DURATION := 1.4

var _slash_index := 0
var _laid_segments := 0
var _wind_ages: Array[float] = []


func rewind() -> void:
	_slash_index = 0
	_laid_segments = 0
	_wind_ages.clear()


func advance(time: float, step: float, field: InteractiveFogField) -> void:
	_advance_slash(time, step, field)
	if not _wind_ages.is_empty():
		_advance_finisher_wind(step, field)


func _advance_slash(time: float, step: float, field: InteractiveFogField) -> void:
	if _slash_index >= SLASHES.size():
		return
	var slash: Dictionary = SLASHES[_slash_index]
	var start_time: float = slash.start
	if time < start_time:
		return

	var finishing := _slash_index == SLASHES.size() - 1
	var segments := FINISHER_SEGMENTS if finishing else QUICK_SEGMENTS
	var travel_time := 0.27 if finishing else 0.13
	var progress := clampf((time - start_time + step * 0.5) / travel_time, 0.0, 1.0)
	var covered := ceili(progress * segments)
	while _laid_segments < covered:
		var from := maxf(float(_laid_segments) - 0.18, 0.0) / segments
		var to := float(_laid_segments + 1) / segments
		_emit_segment(field, slash.path, from, to, finishing)
		# 每两个横斩段共用一股风，从刀锋到达这一段时开始计时。
		if finishing and _laid_segments % 2 == 0:
			_wind_ages.append(0.0)
		_laid_segments += 1
	if _laid_segments == segments:
		_slash_index += 1
		_laid_segments = 0


func _emit_segment(field: InteractiveFogField, path: Array, from: float, to: float, finishing: bool) -> void:
	var start := _point_on_slash(path, from)
	var end := _point_on_slash(path, to)
	var center := start.lerp(end, 0.5)
	var taper := sin(PI * (from + to) * 0.5)
	if finishing:
		var direction := _finisher_direction()
		field.part(start, end, lerpf(0.95, 1.62, taper), 6.0, 0.54, direction)
		field.disturb(center, 2.05, direction * 1.2)
	else:
		var tangent := Vector2(end.x - start.x, end.z - start.z).normalized()
		field.part(start, end, lerpf(0.20, 0.39, taper), 5.8, 0.15)
		field.disturb(center, 0.66, tangent * 0.36, 0.55 if _slash_index % 2 == 0 else -0.55)


func _advance_finisher_wind(step: float, field: InteractiveFogField) -> void:
	var path: Array = SLASHES.back().path
	var direction := _finisher_direction()
	var world_direction := Vector3(direction.x, 0.0, direction.y)
	for index in range(_wind_ages.size()):
		var active_step := minf(step, FINISHER_WIND_DURATION - _wind_ages[index])
		if active_step <= 0.0:
			continue
		var age := (_wind_ages[index] + active_step * 0.5) / FINISHER_WIND_DURATION
		_wind_ages[index] += active_step
		var impulse := 12.0 * (1.0 - smoothstep(0.0, 1.0, age)) * active_step
		var outer_offset := lerpf(0.65, 2.6, age)
		var progress := (index + 0.5) / FINISHER_WIND_SAMPLES
		var center := _point_on_slash(path, progress) + world_direction * outer_offset
		var across_arc := lerpf(0.32, 1.0, sin(PI * progress))
		field.disturb(center, 2.25, direction * impulse * across_arc)
	if _wind_ages.size() == FINISHER_WIND_SAMPLES and _wind_ages.back() >= FINISHER_WIND_DURATION:
		_wind_ages.clear()


func _finisher_direction() -> Vector2:
	var forward := global_basis.z
	return Vector2(forward.x, forward.z).normalized()


func _point_on_slash(path: Array, progress: float) -> Vector3:
	var start: Vector2 = path[0]
	var bend: Vector2 = path[1]
	var end: Vector2 = path[2]
	var point := start.lerp(bend, progress).lerp(bend.lerp(end, progress), progress)
	return to_global(Vector3(point.x, 0.0, point.y))
