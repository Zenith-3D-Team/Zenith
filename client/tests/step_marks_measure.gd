extends SceneTree
## Measures the character's footprints and puddle steps as drawn, in a window (step_marks.gd):
##   python tools/look/step_marks_mock.py --port 35410 --start 408.5,-100.5
##   godot --audio-driver Dummy --resolution 1920x1080 --path client -s res://tests/step_marks_measure.gd
##       --log-file <abs> -- --factorio-port=35410 --port=35411 --no-menu --measure=feet|aim|puddles --measure-to=<dir>
## feet, aim: 60 steps straight on (aim: shooting), each print against the foot that is down as it is drawn, and
## against where that foot was at its lowest. puddles: where a step would splash against the water drawn, on each strip
## the character can see from where it starts (start on the first strip's middle, z 0.5).

const StepMarks := preload("res://scripts/fx/step_marks.gd")
const WeatherState := preload("res://scripts/world/weather_state.gd")
const STEPS := 60
const STRIPS := ["sand", "red-desert", "dirt", "grass", "concrete", "dry-dirt", "stone-path"]
const WET := {"ground_wetness": 0.6, "puddle_amount": 0.0, "puddle_reflect": 0.0, "wet_darken": 0.0, "rain_ripples": 0.0}

var _mode := "feet"
var _dir := ""
var _main: Node = null
var _walk := -1
var _wait := 0.0


func _initialize() -> void:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--measure="):
			_mode = arg.get_slice("=", 1)
		elif arg.begins_with("--measure-to="):
			_dir = arg.get_slice("=", 1)
	DirAccess.make_dir_recursive_absolute(_dir)
	DisplayServer.window_set_flag(DisplayServer.WINDOW_FLAG_NO_FOCUS, true)
	_run.call_deferred()


func _process(delta: float) -> bool:
	_wait -= delta
	if _walk >= 0 and _wait <= 0.0:
		_wait = 0.2
		var bridge := root.get_node("Bridge")
		bridge.send({"t": "walk", "d": _walk})
		if _mode == "aim":
			var at: Vector3 = _main.avatar.position + Vector3(0.0, 0.0, 12.0)
			bridge.send({"t": "shoot", "m": 0, "x": int(at.x * 256), "y": int(at.z * 256)})
	return false


func _run() -> void:
	_main = (load("res://scenes/main.tscn") as PackedScene).instantiate()
	root.add_child(_main)
	var limit := Time.get_ticks_msec() + 300000
	while not root.get_node("Bridge").world_ready:
		await process_frame
		if Time.get_ticks_msec() > limit:
			print("step_marks_measure: FAIL: no world")
			quit(1)
			return
	await create_timer(12.0).timeout
	for layer in _main.find_children("*", "CanvasLayer", true, false):
		(layer as CanvasLayer).visible = false
	if _mode == "puddles":
		await _puddles()
	else:
		await _feet()
	root.get_node("Bridge").send({"t": "shoot", "m": -1, "x": 0, "y": 0})
	quit(0)


func _feet() -> void:
	var avatar: Node3D = _main.avatar
	var marks: Node3D = _main.find_child("StepMarks", true, false)
	_view(20.0, 30.0, 6.0)
	_walk = 8
	await create_timer(1.5).timeout
	var seen: int = marks._print_next
	var heights := {"right_foot": [], "left_foot": []}  # [frame, height, place]
	var prints: Array = []  # [frame, place, right]
	var near := 0
	var worst := 0.0
	var frame := 0
	var combat := 0
	var from: Vector3 = avatar.position
	var began := Time.get_ticks_usec()
	while prints.size() < STEPS and frame < 4000:
		await process_frame  # the frame before is whole now: body, legs and print as drawn
		frame += 1
		var low := Vector3(0.0, INF, 0.0)
		for foot: String in heights:
			var o: Vector3 = (avatar.frame_of(foot) as Transform3D).origin
			(heights[foot] as Array).append([frame, o.y, Vector2(o.x, o.z)])
			if o.y < low.y:
				low = o
		combat += int(bool(avatar._gltf != null and avatar._gltf.gun_shown))
		if marks._print_next == seen:
			continue
		var i: int = marks._print_next - 1
		seen = marks._print_next
		var t: Transform3D = marks._prints.get_instance_transform(i)
		var at := Vector2(t.origin.x, t.origin.z)
		var off := at.distance_to(Vector2(low.x, low.z))
		near += int(off <= 0.15)
		worst = maxf(worst, off)
		prints.append([frame, at, bool(avatar.foot_right())])
		if prints.size() == 20:
			await RenderingServer.frame_post_draw
			root.get_texture().get_image().save_png(_dir.path_join("measure-%s.png" % _mode))
	var seconds := (Time.get_ticks_usec() - began) / 1e6
	var speed: float = from.distance_to(avatar.position) / seconds
	for i in 6:
		await process_frame
	var on_plant := 0
	var offs: Array = []
	for p: Array in prints:  # the foot at its lowest within 5 frames of the print
		var best := INF
		var place := Vector2.ZERO
		for h: Array in heights["right_foot" if p[2] else "left_foot"]:
			if absi(int(h[0]) - int(p[0])) <= 5 and float(h[1]) < best:
				best = h[1]
				place = h[2]
		var d := place.distance_to(p[1])
		offs.append(d)
		on_plant += int(d <= 0.15)
	offs.sort()
	print("step_marks_measure: %s at %.1f tiles/s, %.0f fps, gun out in %d of %d frames: %d of %d prints within 0.15 of the foot that is down (worst %.2f)" % [
		_mode, speed, frame / seconds, combat, frame, near, prints.size(), worst])
	if not offs.is_empty():
		print("step_marks_measure: %s against that foot at its lowest: %d of %d within 0.15, median %.2f, worst %.2f" % [
			_mode, on_plant, prints.size(), offs[offs.size() / 2], offs[-1]])
	_walk = -1


func _puddles() -> void:
	var avatar: Node3D = _main.avatar
	var first: float = avatar.position.x
	var native: Object = ClassDB.instantiate(&"WeatherNative")
	_view(0.0, 89.0, 20.0)
	for i in STRIPS.size():
		if i > 0:
			_walk = 4
			while avatar.position.x < first + 16.0 * i:
				await process_frame
		_walk = -1
		root.get_node("Bridge").send({"t": "walk", "d": -1})
		WeatherState.set_state("measure", WET)
		await create_timer(1.5).timeout
		var dry := await _picture()
		var wet_state := WET.duplicate()
		wet_state["puddle_amount"] = 0.8
		WeatherState.set_state("measure", wet_state)
		await create_timer(1.0).timeout
		var wet := await _picture()
		_compare(STRIPS[i], first + 16.0 * i, avatar.position, dry, wet, native)


func _compare(strip: String, mid: float, body: Vector3, dry: Image, wet: Image, native: Object) -> void:
	var camera := root.get_camera_3d()
	var low := StepMarks.FLOOR_LOW if StepMarks.is_floor(strip) else StepMarks.SOIL_LOW
	var size := Vector2(root.get_visible_rect().size)
	var ours := 0
	var ours_wet := 0
	var drawn := 0
	var old := 0
	var old_wet := 0
	var points := 0
	for ix in 56:
		for iz in 60:
			var at := Vector2(mid - 7.0 + ix * 0.25, body.z - 7.5 + iz * 0.25)
			if at.distance_to(Vector2(body.x, body.z)) < 2.0:
				continue
			var px := camera.unproject_position(Vector3(at.x, body.y, at.y)) / size * Vector2(dry.get_size())
			if px.x < 3.0 or px.y < 3.0 or px.x > dry.get_width() - 4.0 or px.y > dry.get_height() - 4.0:
				continue
			points += 1
			var is_wet := _light(wet, px) < 0.76 * _light(dry, px)
			var here := StepMarks._puddle_at(at, low) >= StepMarks.PUDDLE_DEPTH
			var then := float(native.call(&"puddle_depth_at", at.x, at.y, 0.8 if StepMarks.is_floor(strip) else 0.68, 0.12, 1.0)) >= 0.35
			drawn += int(is_wet)
			ours += int(here)
			ours_wet += int(here and is_wet)
			old += int(then)
			old_wet += int(then and is_wet)
			if here:
				wet.fill_rect(Rect2i(Vector2i(px) - Vector2i.ONE, Vector2i(3, 3)), Color.RED)
	wet.save_png(_dir.path_join("puddles-%s-%s.png" % ["east" if mid > 0.0 else "west", strip]))
	print("step_marks_measure: %s x %.0f z %.0f: %d points, water drawn on %d; %d computed, %d of them on it (%.0f%%), %.0f%% of the water found; before %.0f%% of %d" % [
		strip, mid, body.z, points, drawn, ours, ours_wet, 100.0 * ours_wet / maxi(ours, 1), 100.0 * ours_wet / maxi(drawn, 1),
		100.0 * old_wet / maxi(old, 1), old])


func _light(image: Image, px: Vector2) -> float:
	var sum := 0.0
	for y in range(-2, 3):
		for x in range(-2, 3):
			sum += image.get_pixel(int(px.x) + x, int(px.y) + y).srgb_to_linear().get_luminance()
	return sum


func _picture() -> Image:
	await RenderingServer.frame_post_draw
	return root.get_texture().get_image()


func _view(yaw: float, pitch: float, distance: float) -> void:
	_main.rig.yaw_degrees = yaw
	_main.rig.pitch_degrees = pitch
	_main.rig.distance = distance
	_main.rig._yaw_goal = yaw
	_main.rig._distance_goal = distance
