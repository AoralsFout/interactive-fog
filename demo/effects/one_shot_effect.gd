extends Node3D
## 起点由效果场景声明。演示台在切换及重播时调用 rewind，
## 当前效果在每个雾场固定步求解前推进。

@export var title: String


func rewind() -> void:
	pass


func advance(_time: float, _step: float, _field: InteractiveFogField) -> void:
	pass
