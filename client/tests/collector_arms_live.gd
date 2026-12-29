extends SceneTree
## Asteroid collectors' arms in real Factorio, in a window: tools/look/collector_arms_live.py starts the server, builds the
## platform and answers this script's cues (chunks, power). It saves pictures of better collectors' arms reaching and
## folding, of their shadows and held chunks, and of arms standing still while the camera goes away, where the models
## change detail. Every frame it also checks what a picture can't show: jumps, and held chunks away from their head.
## --live-to=<dir>

const CollectorLayer := preload("res://scripts/world/collectors.gd")
## Camera place, what it looks at (tiles: x, height, y).
const VIEWS := {
	"front": [Vector3(-1.5, 11.0, -34.0), Vector3(-1.5, 0.5, -17.5)],
	"top": [Vector3(-1.5, 27.0, -18.0), Vector3(-1.5, 0.0, -19.5)],
	"near": [Vector3(6.5, 4.5, -21.5), Vector3(1.5, 0.8, -16.5)],
	"shadow": [Vector3(4.5, 8.0, -8.5), Vector3(1.0, 0.4, -16.5)],
	"strip": [Vector3(17.0, 9.0, -25.0), Vector3(10.0, 0.0, -18.5)],  # platform beside the arms, for their shadows
	"west": [Vector3(-21.0, 8.0, -1.0), Vector3(-13.0, 0.5, -9.0)],
}
## name, the cue for the runner, view, seconds, a picture every (seconds)
const STEPS := [
	["rest", "none", "front", 1.0, 0.9],
	["catch-front", "still", "front", 2.4, 0.2],
	["catch-top", "still", "top", 2.4, 0.2],
	["catch-near", "still", "near", 2.4, 0.12],
	["catch-shadow", "still", "shadow", 2.4, 0.2],
	["catch-strip", "still", "strip", 2.4, 0.12],
	["catch-west", "still", "west", 2.4, 0.2],
	["drift", "drift", "front", 3.0, 0.3],
	["power-off", "off", "front", 2.4, 0.2],
	["power-on", "on", "front", 2.0, 0.3],
]
const AWAY := 20  # pictures of still arms, from near to far
const NEAR := 9.0
const FAR := 130.0


## Runs after every other node of the frame: the heads are where this frame put them, and `delta` is what moved them.
class Last extends Node:
	var then: Callable

	func _process(delta: float) -> void:
		then.call(delta)


var _main: Node = null
var _layer: CollectorLayer = null
var _dir := ""
var _arms := {}  # unit -> arms, as the bridge says
var _want := PackedInt32Array()  # the arms each collector should have, sorted
var _cam := Camera3D.new()
var _saving: Array[int] = []
var _heads := {}  # [unit, arm] -> where its head was the frame before
var _jumps := 0
var _worst_jump := 0.0
var _worst_held := 0.0
var _most_out := 0
var _most_held := 0
var _frames := 0
var _told := 0
var _peak_out := 0  # in this step
var _peak_held := 0
var _watch := false


func _initialize() -> void:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--live-to="):
			_dir = arg.get_slice("=", 1)
		elif arg.begins_with("--live-arms="):
			for n in arg.get_slice("=", 1).split(","):
				_want.append(int(n))
	_want.sort()
	if DisplayServer.get_name() != "headless":
		DisplayServer.window_set_flag(DisplayServer.WINDOW_FLAG_NO_FOCUS, true)
	_run.call_deferred()


func _run() -> void:
	_main = (load("res://scenes/main.tscn") as PackedScene).instantiate()
	root.add_child(_main)
	var bridge := root.get_node("Bridge")
	if not await _until(func() -> bool: return bridge.world_ready, 120.0):
		return _fail("no world")
	_layer = _main.collectors
	var last := Last.new()
	last.process_priority = 1000000
	last.then = _look_at_arms
	root.add_child(last)
	print("collector_arms_live: here")  # the runner builds the platform and boards it
	if not await _until(_found, 60.0):
		return _fail("not all collectors came with their arms: %s, wanted %s" % [_arms, _want])
	await create_timer(5.0).timeout  # models and shadows
	for layer in _main.find_children("*", "CanvasLayer", true, false):
		(layer as CanvasLayer).visible = false
	_cam.fov = 45.0
	_cam.far = 500.0
	root.add_child(_cam)
	_watch = true
	for s: Array in STEPS:
		await _step(s)
	await _away()
	_watch = false
	for id in _saving:
		WorkerThreadPool.wait_for_task_completion(id)
	print("collector_arms_live: result jumps=%d worst_step=%.2f held_off=%.2f most_out=%d most_held=%d" % [_jumps, _worst_jump,
		_worst_held, _most_out, _most_held])
	print("collector_arms_live: done")
	quit()


func _step(s: Array) -> void:
	_place(str(s[2]))
	await create_timer(0.25).timeout  # nothing of the last view left in the picture
	print("collector_arms_live: cue %s" % s[1])
	var started := Time.get_ticks_msec()
	var first := _frames
	var shot := 1
	_peak_out = 0
	_peak_held = 0
	while Time.get_ticks_msec() - started < float(s[3]) * 1000.0:
		await process_frame
		if Time.get_ticks_msec() - started >= shot * float(s[4]) * 1000.0:
			await _shot("%s-%02d" % [s[0], shot])
			shot += 1
	print("collector_arms_live: step %s: %d fps, at most %d arms out and %d chunks held, at the end %s" % [s[0],
		roundi((_frames - first) * 1000.0 / (Time.get_ticks_msec() - started)), _peak_out, _peak_held, _states()])


## The arms held where they are (time stands still in the client) while the game's own camera goes from near to far.
func _away() -> void:
	print("collector_arms_live: cue still")
	await create_timer(0.55).timeout
	Engine.time_scale = 0.0
	var rig: Node3D = _main.rig
	rig.target = null
	rig.max_distance = FAR
	rig.global_position = Vector3(-1.5, 0.0, -18.0)
	rig.yaw_degrees = 180.0
	rig._yaw_goal = 180.0
	rig.pitch_degrees = 50.0
	(rig.camera as Camera3D).make_current()
	for i in AWAY:
		var d := NEAR * pow(FAR / NEAR, i / float(AWAY - 1))
		rig.distance = d
		rig._distance_goal = d
		await create_timer(0.2, true, false, true).timeout
		await _shot("away-%02d-%03d-tiles" % [i, roundi(d)])
	print("collector_arms_live: step away: the last camera distance %.0f, %s" % [rig.distance, _states()])
	Engine.time_scale = 1.0


func _place(view: String) -> void:
	_cam.global_position = VIEWS[view][0]
	_cam.look_at(VIEWS[view][1], Vector3.UP)
	_cam.make_current()


func _shot(name: String) -> void:
	if DisplayServer.get_name() == "headless":
		return
	await RenderingServer.frame_post_draw
	var image := root.get_texture().get_image()
	_saving.append(WorkerThreadPool.add_task(func() -> void: image.save_jpg(_dir.path_join(name + ".jpg"), 0.92)))


## Each collector's arms: how many are out, and what they hold.
func _states() -> String:
	var out: Array[String] = []
	for unit: int in _arms:
		var busy := 0
		var held := 0
		for arm in int(_arms[unit]):
			var state: Array = _layer.arm_state(unit, arm)
			busy += 1 if state[0] != "idle" else 0
			held += 1 if state[1] != "" else 0
		out.append("%d arms: %d out, %d hold" % [_arms[unit], busy, held])
	return "; ".join(out)


func _look_at_arms(delta: float) -> void:
	_frames += 1
	if not _watch:
		return
	var out := 0
	var holding := 0
	for unit: int in _arms:
		var held: Array = _layer._collectors.get(unit, [])
		for arm in int(_arms[unit]):
			var state: Array = _layer.arm_state(unit, arm)
			if state[0] == "":
				continue
			var head: Vector3 = _layer.head_of(unit, arm)
			var key := [unit, arm]
			# The fastest arm, legendary: 0.45 tiles a tick, twice that towards a chunk the game says was caught.
			if _heads.has(key):
				var went := head.distance_to(_heads[key])
				_worst_jump = maxf(_worst_jump, went)
				if went > 54.0 * delta + 0.1:
					_jumps += 1
					if _told < 12:
						_told += 1
						print("collector_arms_live: jump unit %d arm %d: %.2f tiles in %.1f ms, now %s" % [unit, arm, went, delta * 1000.0, state])
			_heads[key] = head
			out += 1 if state[0] != "idle" else 0
			if arm < held.size() and (held[arm] as MeshInstance3D).visible:
				holding += 1
				_worst_held = maxf(_worst_held, (held[arm] as MeshInstance3D).global_position.distance_to(head))
	_peak_out = maxi(_peak_out, out)
	_peak_held = maxi(_peak_held, holding)
	_most_out = maxi(_most_out, out)
	_most_held = maxi(_most_held, holding)


## All collectors are there, each with as many arms as its quality gives, and their arms are being drawn.
func _found() -> bool:
	_arms.clear()
	var counts := PackedInt32Array()
	for unit: int in _layer._collectors:
		var n := (_layer._collectors[unit] as Array).size()
		_arms[unit] = n
		counts.append(n)
	counts.sort()
	return counts == _want


func _until(done: Callable, seconds: float) -> bool:
	var limit := Time.get_ticks_msec() + int(seconds * 1000.0)
	while not done.call():
		await process_frame
		if Time.get_ticks_msec() > limit:
			return false
	return true


func _fail(why: String) -> void:
	print("collector_arms_live: FAIL: ", why)
	quit(1)
