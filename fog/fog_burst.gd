@tool
class_name FogBurst
extends RefCounted
## 扩散搬运场与可选旋流。正强度向外推雾，负强度向中心聚雾。

const MAX_SPEED := 8.0
var world_position: Vector3
var radius: float
var duration: float
var strength: float
var swirl: float
var rim_width: float
var elapsed := 0.0
var _initial_radius: float
var _front_radius := 0.0
var _front_speed := 0.0
var _shape := FogSimulationGPU.ShockType.RADIAL
var _square_axis := Vector2.ZERO
var _quick_start: bool


func _init(position: Vector3, size: float, lifetime: float, gain: float, spin: float,
		width := 0.45, square_half_width := 0.0, angle := 0.0, quick_start := false) -> void:
	world_position = position
	radius = maxf(size, 0.3)
	strength = clampf(gain, -2.0, 2.0)
	swirl = spin
	_initial_radius = clampf(radius * 0.15, 0.2, 0.45)
	if square_half_width > 0.0:
		_shape = FogSimulationGPU.ShockType.SQUARE
		_square_axis = Vector2.from_angle(angle)
		_initial_radius = square_half_width
		radius = maxf(radius, _initial_radius)
	rim_width = clampf(width, 0.08, radius * 0.6)
	_quick_start = quick_start
	# 限制两种曲线的峰值速度，避免极短冲击需要无界子步。
	var peak_slope := 2.0 if _quick_start else 1.5
	duration = maxf(maxf(lifetime, 0.2), peak_slope * (radius - _initial_radius) * absf(strength) / MAX_SPEED)


func _radius_at(time: float) -> float:
	var p := clampf(time / duration, 0.0, 1.0)
	var fraction := p * (2.0 - p) if _quick_start else p * p * (3.0 - 2.0 * p)
	return lerpf(_initial_radius, radius, fraction)


func advance(step: float) -> PackedFloat32Array:
	var before := _radius_at(elapsed)
	var active := minf(step, duration - elapsed)
	elapsed = minf(elapsed + step, duration)
	var after := _radius_at(elapsed)
	_front_radius = (before + after) * 0.5
	_front_speed = (after - before) / step * strength
	var spin_rate := swirl * active / maxf(step * duration, 0.0001)
	# 旋流经过正常压力求解并留下尾流；径向扩散在独立守恒搬运阶段执行。
	return PackedFloat32Array([
		world_position.x, world_position.z, _front_radius + rim_width, spin_rate,
		0.0, 0.0, 0.0, 0.0,
	])


func pack_expansion() -> PackedFloat32Array:
	return pack_wave(world_position, _front_radius, _front_speed, rim_width, _shape, _square_axis)


static func pack_wave(position: Vector3, half_width: float, speed: float, width: float,
		shape: FogSimulationGPU.ShockType, axis: Vector2) -> PackedFloat32Array:
	return PackedFloat32Array([
		position.x, position.z, half_width, speed, width, axis.x, float(shape), axis.y,
	])


func is_finished() -> bool:
	return elapsed >= duration
