extends "res://demo/effects/one_shot_effect.gd"

const FILL_START := 0.42
const CHARGE_INTERVAL := 0.55
const FEED_INTERVAL := 0.18
const FEED_DURATION := 0.24
const OPEN_START := 1.42
const OPEN_TIME := 0.24
const CLOSE_START := 2.60
const CLOSE_TIME := 0.10
const LEAF_TRAVEL := 0.45
const JET_SAMPLES := 5
const JET_REACH_SPEED := 4.8

@onready var _north_leaf: FogObstacle3D = $NorthLeaf
@onready var _south_leaf: FogObstacle3D = $SouthLeaf
@onready var _north_closed_z := _north_leaf.position.z
@onready var _south_closed_z := _south_leaf.position.z
@onready var _obstacles: Array[FogObstacle3D] = [
	$NorthRail, $SouthRail, $NorthPost, $SouthPost, $NorthLeaf, $SouthLeaf,
]

var _opening := 0.0
var _next_charge := FILL_START
var _next_feed := OPEN_START


func _ready() -> void:
	visibility_changed.connect(_sync_obstacles)
	_sync_obstacles()


func rewind() -> void:
	_next_charge = FILL_START
	_next_feed = OPEN_START
	_set_opening(0.0)


func advance(time: float, step: float, field: InteractiveFogField) -> void:
	var opening := smoothstep(OPEN_START, OPEN_START + OPEN_TIME, time)
	var closing := smoothstep(CLOSE_START, CLOSE_START + CLOSE_TIME, time)
	_set_opening(opening * (1.0 - closing))
	var heading := Vector2(global_basis.x.x, global_basis.x.z).normalized()
	if time >= _next_charge and time < OPEN_START:
		var center := -1.12 if _next_charge == FILL_START else -1.80
		field.gather(to_global(Vector3(center, 0, 0)), 3.0, 0.73, 1.0)
		_next_charge += CHARGE_INTERVAL
	if time >= FILL_START and time < OPEN_START + OPEN_TIME:
		var reservoir := to_global(Vector3(-1.32, 0, 0))
		field.relax_compressed_fog(Rect2(reservoir.x - 1.1, reservoir.z - 1.55, 2.2, 3.1))
	if time >= _next_feed and time + FEED_DURATION <= CLOSE_START + CLOSE_TIME:
		# 上游补给在闸板彻底关合前结束。
		field.part(to_global(Vector3(-4.90, 0, 0)), to_global(Vector3(-1.02, 0, 0)),
			1.35, 2.95, FEED_DURATION, heading)
		_next_feed += FEED_INTERVAL
	if _opening > 0.05:
		_drive_jet(time, step, field, heading)


func _drive_jet(time: float, step: float, field: InteractiveFogField, heading: Vector2) -> void:
	var flow := _opening * step
	field.disturb(to_global(Vector3(-0.90, 0, 0)), 1.20, heading * (16.0 * flow))
	field.disturb(to_global(Vector3(0.15, 0, 0)), 0.58, heading * (39.0 * flow))
	# 沿轴向逐段带起喷流周围的雾，减慢刚出缝时的卷边。
	for index in range(JET_SAMPLES):
		var distance := 0.72 + 0.68 * index
		var arrival := time - OPEN_START - distance / JET_REACH_SPEED
		var coflow := smoothstep(0.05, 0.21, arrival)
		if coflow <= 0.0:
			break
		var acceleration := lerpf(23.0, 15.0, float(index) / (JET_SAMPLES - 1))
		field.disturb(to_global(Vector3(distance, 0, 0)), 0.86, heading * (acceleration * coflow * flow))


func _set_opening(opening: float) -> void:
	if is_equal_approx(opening, _opening):
		return
	_opening = opening
	_north_leaf.position.z = _north_closed_z - LEAF_TRAVEL * opening
	_south_leaf.position.z = _south_closed_z + LEAF_TRAVEL * opening


func _sync_obstacles() -> void:
	for obstacle in _obstacles:
		obstacle.enabled = is_visible_in_tree()
