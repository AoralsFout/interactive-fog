extends "res://demo/demo_stage.gd"

const Effect = preload("res://demo/effects/one_shot_effect.gd")

var _effects: Array[Effect] = []
var _current: Effect


func _ready() -> void:
	super()
	# 场景独享 Environment，减少快速波前的原生体积雾残影。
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
	_hud.set_effect_input_hint(_current.input_hint)
	_reset()


func _reset() -> void:
	_current.rewind()
	_hud.set_paused(false)
	super()


func _advance_effect(time: float, step: float) -> void:
	_current.advance(time, step, _field)


func _input(event: InputEvent) -> void:
	if _current != null:
		_current.track_drag(event, _field)


func _unhandled_input(event: InputEvent) -> void:
	# 按下由 GUI 优先处理，已经开始的拖曳可以在面板上松开。
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT and event.pressed:
		if _field.simulation_enabled and _current.begin_drag(event.position, _field):
			get_viewport().set_input_as_handled()
			return
	super(event)
