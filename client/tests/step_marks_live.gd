extends SceneTree
## Pictures of the character's footprints and step effects (step_marks.gd) in a real Factorio save, in a window:
## tools/look/step_marks_live.py starts the server on a copy of a save, puts the character on open ground of each kind
## and starts this. It walks 2.5 s on each spot, dry and then in rain, and saves the walk close, at a normal zoom and far.
## --live-spots=name,x,z,direction;...  --live-to=<dir>  --live-states=dry,rain (none: the weather add-on's own)

const StepMarks := preload("res://scripts/fx/step_marks.gd")
const WeatherState := preload("res://scripts/world/weather_state.gd")
const WEATHER := {
	"dry": {},
	"rain": {"ground_wetness": 0.9, "model_wetness": 0.8, "puddle_amount": 0.5, "rain_ripples": 0.7},
}
## name -> [yaw, pitch, distance]
const VIEWS := {"close": [20.0, 42.0, 7.0], "normal": [0.0, 50.0, 16.0], "far": [0.0, 55.0, 30.0]}

var _main: Node = null
var _dir := ""
var _spots: Array = []
var _states: PackedStringArray = ["dry", "rain"]
var _walk := -1
var _wait := 0.0


func _initialize() -> void:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--live-to="):
			_dir = arg.get_slice("=", 1)
		elif arg.begins_with("--live-states="):
			_states = arg.get_slice("=", 1).split(",")
		elif arg.begins_with("--live-spots="):
			for spot in arg.get_slice("=", 1).split(";", false):
				var p := spot.split(",")
				_spots.append([p[0], Vector2(float(p[1]), float(p[2])), int(p[3])])
	DirAccess.make_dir_recursive_absolute(_dir)
	DisplayServer.window_set_flag(DisplayServer.WINDOW_FLAG_NO_FOCUS, true)
	_run.call_deferred()


func _process(delta: float) -> bool:
	_wait -= delta
	if _walk >= 0 and _wait <= 0.0:
		_wait = 0.2
		root.get_node("Bridge").send({"t": "walk", "d": _walk})
	return false


func _run() -> void:
	_main = (load("res://scenes/main.tscn") as PackedScene).instantiate()
	root.add_child(_main)
	var bridge := root.get_node("Bridge")
	var limit := Time.get_ticks_msec() + 150000
	while not bridge.world_ready:
		await process_frame
		if Time.get_ticks_msec() > limit:
			print("step_marks_live: FAIL: no world")
			quit(1)
			return
	await create_timer(8.0).timeout
	var marks: Node3D = _main.find_child("StepMarks", true, false)
	var avatar: Node3D = _main.avatar
	for state: String in _states:
		if WEATHER.has(state):
			if (WEATHER[state] as Dictionary).is_empty():
				WeatherState.clear()
			else:
				WeatherState.set_state("step-shots", WEATHER[state])
		for spot: Array in _spots:
			print("step_marks_live: put %s" % spot[0])  # step_marks_live.py moves the character there
			var start: Vector2 = spot[1]
			limit = Time.get_ticks_msec() + 15000
			while Vector2(avatar.position.x, avatar.position.z).distance_to(start) > 1.0 and Time.get_ticks_msec() < limit:
				await process_frame
			_view("close")
			await create_timer(2.5).timeout  # the ground there drawn
			for layer in _main.find_children("*", "CanvasLayer", true, false):
				(layer as CanvasLayer).visible = false
			_walk = int(spot[2])
			_wait = 0.0
			var taken := {}
			RenderingServer.viewport_set_measure_render_time(root.get_viewport_rid(), true)
			var gpu := 0.0
			var frames := 0
			var until := Time.get_ticks_msec() + 1600
			while Time.get_ticks_msec() < until:
				await process_frame
				gpu += RenderingServer.viewport_get_measured_render_time_gpu(root.get_viewport_rid())
				frames += 1
			for view: String in VIEWS:
				_view(view)
				for i in 8:
					await process_frame
				await RenderingServer.frame_post_draw
				taken[view] = root.get_texture().get_image()
			var went := Vector2(avatar.position.x, avatar.position.z).distance_to(start)
			var wet := float(WeatherState.state.get("ground_wetness", 0.0)) if WeatherState.active else 0.0
			print("step_marks_live: %s %s: walked %.1f tiles, prints %d, bits %d, ground wetness %.2f, %d fps, GPU %.2f ms" % [state, spot[0],
				went, marks._prints_used, marks._bits_used, wet, roundi(frames / 1.6), gpu / maxi(frames, 1)])
			_walk = -1
			bridge.send({"t": "walk", "d": -1})
			for view: String in taken:
				(taken[view] as Image).save_png(_dir.path_join("%s-%s-%s.png" % [state, spot[0], view]))
			marks.clear()
	print("step_marks_live: done")
	quit()


func _view(view: String) -> void:
	var v: Array = VIEWS[view]
	_main.rig.yaw_degrees = float(v[0])
	_main.rig.pitch_degrees = float(v[1])
	_main.rig.distance = float(v[2])
	_main.rig._yaw_goal = float(v[0])
	_main.rig._distance_goal = float(v[2])
