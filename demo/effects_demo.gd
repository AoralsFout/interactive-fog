extends "res://demo/demo_stage.gd"

const Effect = preload("res://demo/effects/one_shot_effect.gd")

var _effects: Array[Effect] = []
var _current: Effect


func _ready() -> void:
	super()
	# 场景独享 Environment，减少原生体积雾残影，让触地当帧的排雾更清楚。
	_environment.volumetric_fog_temporal_reprojection_amount = 0.5
	var titles := PackedStringArray()
	for child in $Effects.get_children():
		var effect := child as Effect
		effect.hide()
		_effects.append(effect)
		titles.append(effect.title)
	_hud.show_effect_choices(titles)
	_hud.effect_selected.connect(_select_effect)
	_field.simulation_step_started.connect(_advance_effect)
	_select_effect(0)


func _select_effect(index: int) -> void:
	if _current != null:
		_current.rewind()
		_current.hide()
	_current = _effects[index]
	_current.show()
	_reset()


func _reset() -> void:
	_current.rewind()
	_hud.set_paused(false)
	super()


func _advance_effect(time: float, step: float) -> void:
	_current.advance(time, step, _field)
