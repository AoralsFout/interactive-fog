extends "res://tests/flow_transport.gd"
## 冲击路径真实 GPU 验收：径向扩张、密度通量、共同材质轨迹、障碍遮挡和输入接线。


func _run() -> void:
	if DisplayServer.get_name() == "headless":
		quit(1)
		return
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(OUTPUT))
	_field = load("res://fog/scenes/fog_field.tscn").instantiate() as InteractiveFogField
	_field.settings = FogSettings.new()
	_field.settings.wind_velocity = Vector2.ZERO
	_field.settings.turbulence_strength = 0.0
	_field.settings.density_variation = 0.0
	_field.simulation_enabled = false
	root.add_child(_field)
	await _frames(8)
	var ready := _field.get_state_texture() != null and _field.get_state_texture().get_width() == _field.settings.get_density_resolution()
	_check(ready, "expansion GPU pipeline initializes with the real density texture")
	if not ready:
		_field.queue_free()
		await _frames(3)
		quit(1)
		return
	_field.set_process(false)
	await _reset()
	var before := _state()
	var mass_before := _mass(before)
	_field.burst(Vector3.ZERO, 3.0, 0.65, 1.0, 0.0)
	await _steps(6)
	var early := _ring(_state(), 0.3, 4.0)
	await _steps(14)
	var after := _state()
	var late := _ring(after, 0.3, 4.0)
	var mass_error := absf(_mass(after) / mass_before - 1.0)
	_check(_sample(after, Vector2.ZERO).r < 0.15, "expansion transports fog out of center: %.4f" % _sample(after, Vector2.ZERO).r)
	_check(late.density > 1.5, "conservative transport builds a dense wave front: %.3f" % late.density)
	_check(late.radius > early.radius + 1.0, "wave front expands: %.2f -> %.2f m" % [early.radius, late.radius])
	_check(mass_error < 0.0005, "expansion redistributes existing fog: relative mass error %.6f" % mass_error)
	_check(_bounded(after), "expansion keeps density finite, positive and below safety cap")
	var marker := _find_material(Vector2(0.6, 0.0))
	_check(marker.x > 2.0 and absf(marker.y) < 0.2, "material coordinates move with radial density transport: %s" % marker)
	_save_density(before, "expansion-before")
	_save_density(after, "expansion-after")
	# 清空区里再次释放小冲击，不能凭空补出基准浓度圆环。
	var empty_before := _disk_mass(after, 1.6)
	_field.burst(Vector3.ZERO, 1.0, 0.4, 1.0, 0.0, 0.25)
	await _steps(12)
	var nested := _state()
	_check(absf(_disk_mass(nested, 1.6) - empty_before) / maxf(empty_before, 0.001) < 0.03,
		"nested wave in a depleted region does not create fog")
	_check(_ring(nested, 0.5, 1.4).density < 0.8, "depleted source produces only a weak nested rim")

	await _reset()
	_field.burst(Vector3.ZERO, 3.0, 0.65, 1.0, 0.0)
	for index in range(40):
		_field._advance_simulation(1.0 / 60.0)
		await _frames(1)
	var frequency_error := _difference(after, _state())
	_check(frequency_error < 0.04, "30/60Hz expansion agrees: MAE %.6f" % frequency_error)
	_field.burst(Vector3.ZERO, 3.0)
	await _steps(3)
	var frozen := _state()
	var time := _field.get_simulation_time()
	await _frames(12)
	_check(_difference(frozen, _state()) < 0.0001 and is_equal_approx(time, _field.get_simulation_time()), "pause freezes an active expansion")
	await _reset()
	await _steps(6)
	_check(_difference(before, _state()) < 0.0002, "reset cancels active expansion and clears transient state")

	var wall := FogObstacle3D.new()
	wall.sync_prefab_geometry = false
	wall.shape = FogObstacle3D.Shape.BOX
	wall.box_size = Vector2(0.4, 10.0)
	wall.position.x = 1.5
	root.add_child(wall)
	await _reset()
	var behind := _sample(_state(), Vector2(2.2, 0.0)).r
	_field.burst(Vector3.ZERO, 3.0, 0.65, 1.0, 0.0)
	await _steps(20)
	_check(absf(_sample(_state(), Vector2(2.2, 0.0)).r - behind) < 0.005,
		"solid wall occludes the radial impulse behind it")
	_check(_sample(_state(), Vector2(1.5, 0.0)).r < 0.001, "wave cannot transport density through solid cells")
	_save_density(_state(), "expansion-wall")
	wall.queue_free()
	await _frames(2)
	await _reset()
	for index in range(FogSimulationGPU.MAX_BURSTS):
		_field.burst(Vector3((index - 1.5) * 0.4, 0, 0), 2.5)
	_field.burst(Vector3.ZERO, 2.5)
	_check(_field.get("_active_bursts").size() == FogSimulationGPU.MAX_BURSTS, "overlap limit prevents shock buffer overflow")
	await _steps(25)
	_check(_bounded(_state()), "overlapping waves remain stable and bounded")
	await _reset()
	# A distant pulse must not change a local pulse's CFL step count or weaken its front.
	var first_center := Vector3(-6.0, 0.0, -4.0)
	_field.burst(first_center, 3.0, 0.65, 1.0, 0.0)
	await _steps(14)
	var isolated := _state()
	var coords := _field.get_coordinate_texture()
	var isolated_marker := _sample(coords.get_image(), Vector2(-4.0, -4.0))
	await _reset()
	for x in [-6.0, 6.0]:
		for z in [-4.0, 4.0]:
			_field.burst(Vector3(x, 0.0, z), 3.0, 0.65, 1.0, 0.0)
	await _steps(14)
	var separated := _state()
	var max_error := 0.0
	for x in range(50, 205, 2):
		for y in range(85, 215, 2):
			max_error = maxf(max_error, absf(isolated.get_pixel(x, y).r - separated.get_pixel(x, y).r))
	_check(max_error < 0.001, "disjoint shocks preserve the isolated density profile: %.6f" % max_error)
	var grouped_marker := _sample(coords.get_image(), Vector2(-4.0, -4.0))
	_check(absf(grouped_marker.r - isolated_marker.r) < 0.001, "retained coordinate texture tracks regional updates")
	_check(absf(_mass(separated) / mass_before - 1.0) < 0.0005, "disjoint shock regions conserve total density")
	await _reset()
	var edge_before := _mass(_state())
	_field.burst(Vector3(-10.5, 0, 0), 3.0, 0.65, 1.0, 0.0)
	await _steps(20)
	_check(_mass(_state()) < edge_before and absf(_sample(_state(), Vector2(10.5, 0.0)).r - 1.0) < 0.001,
		"open boundary lets fog leave without wrapping or creating a remote wave")
	await _square_expansion(mass_before)
	await _compression_relaxation()
	_field.queue_free()
	await _frames(4)
	await _input_path()
	await _cube_drop_path()
	print("FLOW_EXPANSION_RESULT failures=%d" % _failures)
	quit(0 if _failures == 0 else 1)


func _square_expansion(mass_before: float) -> void:
	await _reset()
	var angle := deg_to_rad(28.0)
	_field.burst_square(Vector3.ZERO, 1.0, 2.3, angle, 0.8, 1.2, 0.55)
	await _steps(20)
	var after := _state()
	var nearest := INF
	var farthest := 0.0
	var weakest := INF
	# Face and corner peaks should have the same square half-width, even on a rotated footprint.
	for direction: Vector2 in [Vector2.RIGHT, Vector2.DOWN, Vector2.ONE, Vector2(1.0, -1.0)]:
		var peak := 0.0
		var width := 0.0
		for index in range(49):
			var distance := 2.0 + index * 0.05
			var density := _sample(after, direction.rotated(angle) * distance).r
			if density > peak:
				peak = density
				width = distance
		nearest = minf(nearest, width)
		farthest = maxf(farthest, width)
		weakest = minf(weakest, peak)
	_check(nearest > 2.7 and farthest - nearest < 0.35 and weakest > 1.4,
		"rotated square front reaches all faces and corners (%.2f–%.2f m, weakest density %.2f)" %
		[nearest, farthest, weakest])
	_check(_sample(after, Vector2.ZERO).r < 0.2 and absf(_mass(after) / mass_before - 1.0) < 0.001,
		"square expansion clears the footprint and conserves total fog")


func _compression_relaxation() -> void:
	await _reset()
	var bounds := Rect2(-6.0, -6.0, 12.0, 12.0)
	var normal := _state()
	_field.relax_compressed_fog(bounds)
	await _steps(1)
	_check(_difference(normal, _state()) < 0.00001, "relaxation leaves uncompressed fog intact")

	_field.burst_square(Vector3.ZERO, 1.0, 2.3, 0.0, 0.8, 1.2, 0.55, true)
	await _steps(25)
	var packed := _state()
	var peak := 0.0
	var crest := 0.0
	for index in range(200):
		var x := 2.5 + index * 0.0125
		var density := _sample(packed, Vector2(x, 0.0)).r
		if density > peak:
			peak = density
			crest = x
	for index in range(18):
		_field.relax_compressed_fog(bounds)
		await _steps(1)
	var spread := _state()
	var relaxed_peak := 0.0
	for index in range(200):
		relaxed_peak = maxf(relaxed_peak, _sample(spread, Vector2(2.5 + index * 0.0125, 0.0)).r)
	var inner := Vector2(crest - 0.25, 0.0)
	var outer := Vector2(crest + 0.25, 0.0)
	_check(relaxed_peak < peak * 0.65
		and _sample(spread, inner).r > _sample(packed, inner).r + 0.1
		and _sample(spread, outer).r > _sample(packed, outer).r + 0.1,
		"after the push ends the crest softens and feeds both flanks (peak %.2f -> %.2f)" %
		[peak, relaxed_peak])
	_check(absf(_mass(spread) / _mass(packed) - 1.0) < 0.0003,
		"compression relaxation conserves the fog mass")


func _cube_drop_path() -> void:
	var demo := preload("res://demo/effects.tscn").instantiate()
	_field = demo.get_node("FogField")
	var cube: FogObstacle3D = demo.get_node("Effects/CubeDrop/Cube")
	var hud: FogDemoHUD = demo.get_node("HUD")
	_field.settings.density_variation = 0.0
	_field.settings.turbulence_strength = 0.0
	_field.settings.thickness = 3.0
	root.add_child(demo)
	await _wait_for_cube(cube, 2.6)
	_check(_sample(_state(), Vector2.ZERO).r > 0.99, "cube above the fog leaves density undisturbed")
	await _wait_for_cube(cube, 1.0)
	var airborne := _state()
	_check(cube.global_position.y > 0.0 and _sample(airborne, Vector2.ZERO).r < 0.8
		and _sample(airborne, Vector2(1.4, 0.0)).g > 0.5,
		"descending cube displaces thick fog outward before ground contact")

	_field.settings.thickness = 0.85
	(hud.get_node("%ResetButton") as Button).pressed.emit()
	await _wait_for_cube(cube, 0.0)
	var first_contact := _state()
	_check(is_zero_approx(cube.global_position.y)
		and _sample(first_contact, Vector2(0.8, 0.0)).g > 3.0
		and _sample(first_contact, Vector2(0.0, 0.8)).b > 3.0,
		"first ground-contact step already pushes thin fog outward along both axes")
	demo.queue_free()
	await _frames(4)


func _wait_for_cube(cube: Node3D, height: float) -> void:
	for index in range(240):
		if cube.global_position.y <= height:
			return
		await _frames(1)
	_check(false, "cube reaches target height %.2f" % height)


func _ring(image: Image, minimum: float, maximum: float) -> Dictionary:
	var best := {"radius": 0.0, "density": 0.0}
	for index in range(65):
		var radius := lerpf(minimum, maximum, float(index) / 64.0)
		var sum := 0.0
		for angle_index in range(32):
			var angle := float(angle_index) * TAU / 32.0
			sum += _sample(image, Vector2(cos(angle), sin(angle)) * radius).r
		var average := sum / 32.0
		if average > best.density:
			best = {"radius": radius, "density": average}
	return best


func _disk_mass(image: Image, radius: float) -> float:
	var total := 0.0
	for y in range(image.get_height()):
		for x in range(image.get_width()):
			var p := ((Vector2(x, y) + Vector2.ONE * 0.5) / Vector2(image.get_size()) - Vector2.ONE * 0.5) * _field.settings.area_size
			if p.length() < radius:
				total += image.get_pixel(x, y).r
	return total


func _bounded(image: Image) -> bool:
	for y in range(image.get_height()):
		for x in range(image.get_width()):
			var d := image.get_pixel(x, y).r
			if not is_finite(d) or d < 0.0 or d > _field.settings.max_compressed_density + 0.01:
				return false
	return true


func _input_path() -> void:
	var demo := load("res://demo/main.tscn").instantiate() as Node3D
	demo.get_node("Obstacles/MovingWall").free()
	_field = demo.get_node("FogField") as InteractiveFogField
	_field.settings.wind_velocity = Vector2.ZERO
	_field.settings.turbulence_strength = 0.0
	_field.settings.density_variation = 0.0
	root.add_child(demo)
	demo.set_process(false)
	var player := demo.get_node("Player") as FogDemoPlayer
	player.set_physics_process(false)
	await _frames(8)
	_field.set_process(false)
	var hud := demo.get_node("HUD") as FogDemoHUD
	var burst_button := hud.get_node("%BurstButton") as Button
	burst_button.pressed.emit()
	_check(demo.get("brush_mode") == 2 and burst_button.button_pressed, "visible tool button selects burst")
	var camera := demo.get_node("CameraRig/Camera3D") as Camera3D
	var center := Vector3(0.0, 0.0, 6.0)
	var click := InputEventMouseButton.new()
	click.button_index = MOUSE_BUTTON_LEFT
	click.position = camera.unproject_position(center)
	click.pressed = true
	root.push_input(click, true)
	var release := click.duplicate() as InputEventMouseButton
	release.pressed = false
	root.push_input(release, true)
	_check(_field.get("_active_bursts").size() == 1 and not demo.get("_painting"), "one left click queues a burst without starting a stroke")
	await _steps(10)
	_check(_sample(_state(), Vector2(center.x, center.z)).r < 0.6, "left click moves fog outward from the clicked position")
	await _jump_path(player, hud)
	demo.queue_free()
	await _frames(4)


func _jump_path(player: FogDemoPlayer, hud: FogDemoHUD) -> void:
	var takeoffs: Array[Vector3] = []
	var landings: Array[Vector3] = []
	player.jumped.connect(func(point: Vector3) -> void: takeoffs.append(point))
	player.landed.connect(func(point: Vector3) -> void: landings.append(point))
	(player.get_node("FogInteractor") as FogInteractor3D).enabled = false
	player.position = Vector3(-4.0, 0.0, 6.0)
	player.set_physics_process(true)
	await _reset()
	await _frames(10)
	_check(player.is_on_floor() and landings.is_empty() and _field.get("_active_bursts").is_empty(), "settling onto the floor at spawn emits no landing effect")
	var part_button := hud.get_node("%PartButton") as Button
	part_button.grab_focus()
	var space := InputEventKey.new()
	space.device = 0
	space.physical_keycode = KEY_SPACE
	space.pressed = true
	Input.parse_input_event(space)
	Input.flush_buffered_events()
	await _frames(4)
	_check(takeoffs.size() == 1 and player.position.y > 0.1 and not player.is_on_floor(), "physical Space takes the player off the floor")
	Input.action_press(&"move_right")
	await _steps(8)
	var gathered := _sample(_state(), Vector2(-4.0, 6.0)).r
	_check(gathered > 1.1 and gathered < 3.0, "takeoff draws fog into the starting footprint: %.3f" % gathered)
	await _frames(48)
	Input.action_release(&"move_right")
	var release := space.duplicate() as InputEventKey
	release.pressed = false
	Input.parse_input_event(release)
	Input.flush_buffered_events()
	_check(takeoffs.size() == 1 and landings.size() == 1 and player.is_on_floor(), "holding Space produces one jump and one landing")
	_check(not part_button.button_pressed, "Space does not activate a focused fog tool")
	if landings.is_empty():
		return
	var landing := landings[0]
	_check(landing.distance_to(Vector3(-4.0, 0.0, 6.0)) > 1.2, "jump can land away from the takeoff point")
	await _steps(11)
	var dispersed := _sample(_state(), Vector2(landing.x, landing.z)).r
	_check(dispersed < 0.7, "landing sends fog outward at the actual contact point: %.3f" % dispersed)
