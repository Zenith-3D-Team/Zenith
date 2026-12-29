extends SceneTree
## Pictures of the character's footprints and step effects (step_marks.gd), in a window: walks it over
## tools/look/step_marks_mock.py's strips dry, in rain (WeatherState set here, as an add-on would) and as
## the ground dries, and saves each strip close, at a normal zoom, far, and looking back in first person.
##   python tools/look/step_marks_mock.py --port 35410 --start 398.5,0.5
##   godot --audio-driver Dummy --resolution 1920x1080 --path client -s res://tests/step_marks_shots.gd
##     --log-file <file> -- --factorio-port=35410 --port=35411 --shots-to=<dir> [--shots-only=dry,rain,after]

const LATE := 3000.0  # the marks' clock at the start: 50 minutes into a session
const StepMarks := preload("res://scripts/fx/step_marks.gd")
const WeatherState := preload("res://scripts/world/weather_state.gd")

const STRIPS := ["sand", "red-desert", "dirt", "grass", "concrete", "dry-dirt", "stone-path"]
const FROM := 400.0
const WIDE := 16.0
const EAST := 4
const WEATHER := {
	"dry": {},
	"rain": {"ground_wetness": 0.9, "model_wetness": 0.8, "puddle_amount": 0.75, "rain_ripples": 0.7},
	"after": {"ground_wetness": 0.3, "model_wetness": 0.2, "puddle_amount": 0.6},
}
## name -> [yaw, pitch, distance]
const VIEWS := {"close": [20.0, 42.0, 7.0], "normal": [0.0, 50.0, 13.0], "far": [0.0, 55.0, 30.0]}


var _dir := ""
var _only: PackedStringArray = ["dry", "rain", "after"]
var _main: Node
var _walk := -1
var _marks: Node3D = null
var _ok := true
var _taken := {}  # name -> Image, written at the end of a walk: a slow frame moves the character on without steps
var _walk_wait := 0.0


func _initialize() -> void:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--shots-to="):
			_dir = arg.get_slice("=", 1)
		elif arg.begins_with("--shots-only="):
			_only = arg.get_slice("=", 1).split(",")
	DirAccess.make_dir_recursive_absolute(_dir)
	DisplayServer.window_set_flag(DisplayServer.WINDOW_FLAG_NO_FOCUS, true)
	_run.call_deferred()


func _process(delta: float) -> bool:
	_walk_wait -= delta
	if _walk >= 0 and _walk_wait <= 0.0:
		_walk_wait = 0.2
		root.get_node("Bridge").send({"t": "walk", "d": _walk})
	return false


func _stop() -> void:
	_walk = -1
	root.get_node("Bridge").send({"t": "walk", "d": -1})


func _go(dir: int) -> void:
	_walk = dir
	_walk_wait = 0.0


func _run() -> void:
	_main = (load("res://scenes/main.tscn") as PackedScene).instantiate()
	root.add_child(_main)
	var bridge := root.get_node("Bridge")
	var limit := Time.get_ticks_msec() + 400000
	while not bridge.world_ready:
		await process_frame
		if Time.get_ticks_msec() > limit:
			print("step_marks_shots: FAIL: no world")
			quit(1)
			return
	print("step_marks_shots: world ready at %d s" % (Time.get_ticks_msec() / 1000))
	await create_timer(12.0).timeout
	for layer in _main.find_children("*", "CanvasLayer", true, false):
		(layer as CanvasLayer).visible = false
	var avatar: Node3D = _main.avatar
	_marks = _main.find_child("StepMarks", true, false)
	_marks._clock = LATE
	for state: String in _only:
		if (WEATHER[state] as Dictionary).is_empty():
			WeatherState.clear()
		else:
			WeatherState.set_state("step-shots", WEATHER[state])
			var row := _wet_row()
			await _walk_to(avatar, 0 if row < avatar.position.z else 8, func() -> bool: return absf(avatar.position.z - row) < 0.3)
		await create_timer(1.0).timeout
		for i in STRIPS.size():
			var from := FROM + WIDE * i
			_view("close")
			await _walk_to(avatar, EAST, func() -> bool: return avatar.position.x > from + 9.0, false)
			await _shot("%s-%s-close" % [state, STRIPS[i]])
			_view("normal")
			await _frames(5)
			await _shot("%s-%s-normal" % [state, STRIPS[i]])
			_view("far")
			await _frames(5)
			await _shot("%s-%s-far" % [state, STRIPS[i]])
			if i == 2:
				_check_made()  # on dirt, where every step throws something
			if i in [0, 4]:
				_stop()
				await create_timer(0.4).timeout
				_main.rig.toggle_first_person()
				_main.rig._look_yaw = 90.0
				_main.rig._look_pitch = 32.0
				await _frames(20)
				await _shot("%s-%s-first-person" % [state, STRIPS[i]])
				_main.rig.toggle_first_person()
				await _frames(3)
		_stop()
		_save()
		await _walk_to(avatar, 12, func() -> bool: return avatar.position.x < FROM - 2.0)
		await create_timer(11.0).timeout  # the last prints gone
	print("step_marks_shots: %s" % ("PASS" if _ok else "FAIL"))
	quit(0 if _ok else 1)


## The renderer's own buffers: when the newest print and bit were made, late on the clock.
func _check_made() -> void:
	var newest := 0.0
	for i in int(_marks._prints_used):
		newest = maxf(newest, (_marks._prints.get_instance_transform(i) as Transform3D).origin.y)
	var bit := 0.0
	for i in int(_marks._bits_used):
		bit = maxf(bit, (_marks._bits.get_instance_transform(i) as Transform3D).basis.y.x)
	var good: bool = newest > LATE and bit > LATE and maxf(newest, bit) <= float(_marks._clock)
	_ok = _ok and good
	print("step_marks_shots: clock %.3f, newest print made %.3f, newest bit %.3f: %s" % [_marks._clock, newest, bit, "ok" if good else "FAIL"])


## The row (z) whose path meets a puddle in most strips, and one early on the concrete.
func _wet_row() -> float:
	var best := 0.5
	var most := -1.0
	for r in range(-30, 31):
		var score := 0.0
		for i in STRIPS.size():
			for x in (range(4, 6) if i == 4 else range(3, 9)):
				if StepMarks._puddle_at(Vector2(FROM + WIDE * i + x, r + 0.5)) > 0.9:
					score += 9.0 if i == 4 else 1.0
					break
		if score > most:
			most = score
			best = r + 0.5
	return best


func _walk_to(_avatar: Node3D, dir: int, there: Callable, stop := true) -> void:
	_go(dir)
	var limit := Time.get_ticks_msec() + 40000
	while not there.call() and Time.get_ticks_msec() < limit:
		await process_frame
	if stop:
		_stop()


func _view(view: String) -> void:
	var v: Array = VIEWS[view]
	_main.rig.yaw_degrees = float(v[0])
	_main.rig.pitch_degrees = float(v[1])
	_main.rig.distance = float(v[2])
	_main.rig._yaw_goal = float(v[0])
	_main.rig._distance_goal = float(v[2])


func _frames(n: int) -> void:
	for i in n:
		await process_frame


func _shot(shot: String) -> void:
	await RenderingServer.frame_post_draw
	_taken[shot] = root.get_texture().get_image()


func _save() -> void:
	for shot: String in _taken:
		(_taken[shot] as Image).save_png(_dir.path_join(shot + ".png"))
	_taken.clear()
