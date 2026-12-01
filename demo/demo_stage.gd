extends Node3D
## 主场景和效果演示共用的面板输入与雾渲染切换。

@export_node_path("Node3D") var fog_field_path := NodePath("FogField")

@onready var _field := get_node(fog_field_path) as InteractiveFogField
@onready var _hud := $HUD as FogDemoHUD
@onready var _environment: Environment = $WorldEnvironment.environment

var _custom_fog_active := false
var _previous_native_fog := true


func _ready() -> void:
	_hud.reset_requested.connect(_reset)
	_hud.fog_quality_selected.connect(_set_fog_renderer)


func _exit_tree() -> void:
	if _custom_fog_active:
		_environment.volumetric_fog_enabled = _previous_native_fog


func _reset() -> void:
	_field.reset_simulation()


func _set_fog_renderer(index: int) -> void:
	var custom := index in [FogDemoHUD.FogQuality.THIN_LAYER, FogDemoHUD.FogQuality.HORIZONTAL_SLICES]
	if custom != _custom_fog_active:
		if custom:
			_previous_native_fog = _environment.volumetric_fog_enabled
		_environment.volumetric_fog_enabled = false if custom else _previous_native_fog
		_custom_fog_active = custom
	_field.get_node("HorizontalSlices").set_active(index == FogDemoHUD.FogQuality.HORIZONTAL_SLICES)


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed(&"fog_reset"):
		_reset()
	elif event.is_action_pressed(&"fog_pause"):
		_hud.toggle_pause()
	elif event.is_action_pressed(&"fog_debug"):
		_hud.toggle_debug()
