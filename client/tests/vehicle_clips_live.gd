extends SceneTree
## Clips on vehicles in real Factorio, in a window: tools/look/vehicle_clips_live.py starts the server, makes the pack and
## drives the car and the locomotive on this script's cues. At each rest it prints how many loops each clip has gone and how
## far each wheel has rolled; on the way it saves pictures from the vehicles' right side (south: they drive east).
## --live-to=<dir>  --live-short

const GroundHeight := preload("res://scripts/world/ground_height.gd")
const NAMES := {"car": "car", "locomotive": "loco", "spidertron": "spider"}
## name, the speed (tiles a tick), turns a tick, seconds, pictures at (seconds), the cue's extra word
const STEPS := [
	["parked", 0.0, 0.0, 2.0, [1.0], ""],
	["ahead", 0.05, 0.0, 4.0, [1.5, 2.5, 3.5], ""],
	["stop", 0.0, 0.0, 2.5, [2.0], ""],
	["reverse", -0.05, 0.0, 3.0, [1.5, 2.5], ""],
	["stop", 0.0, 0.0, 2.5, [2.0], ""],
	["fast", 0.25, 0.0, 3.6, [0.4, 3.0], ""],
	["brake", 0.0, 0.0, 3.0, [0.1, 2.0], ""],
	["turn", 0.12, 0.003, 2.5, [1.8], ""],
	["back", 0.0, 0.0, 2.5, [], "back"],
	["hills", 0.05, 0.0, 4.0, [1.5, 3.0], ""],
]

var _main: Node = null
var _dir := ""
var _short := false
var _units := {}  # "car", "loco", "spider" -> unit
var _loops := {}  # the same -> loops of its clip since the start, signed
var _phase := {}  # ... and the last reading, 0 to 1
var _rolled := {}  # ... tiles its first wheel has rolled
var _roll := {}
var _cam := Camera3D.new()
var _follow := ""  # whose side the camera rides along
var _saving: Array[int] = []  # the pictures being written, on other threads: a wait here would make the vehicles jump
var _frames := 0


func _initialize() -> void:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--live-to="):
			_dir = arg.get_slice("=", 1)
		elif arg == "--live-short":
			_short = true
	if DisplayServer.get_name() != "headless":
		DisplayServer.window_set_flag(DisplayServer.WINDOW_FLAG_NO_FOCUS, true)
	_run.call_deferred()


func _process(_delta: float) -> bool:
	_frames += 1
	for who: String in _units:
		var rig: Variant = _main.movers.vehicles._rigs.get(_units[who])
		if rig != null and not (rig.clips as Array).is_empty():
			var now := float(rig.clips[0][3])
			if _phase.has(who):
				_loops[who] = float(_loops[who]) + wrapf(now - float(_phase[who]), -0.5, 0.5)
			_phase[who] = now
		var mover: Variant = _main.movers._movers.get(_units[who])
		if mover != null and not (mover.wheels as Array).is_empty():
			var w: Array = mover.wheels[0]
			if _roll.has(who):
				_rolled[who] = float(_rolled[who]) - wrapf(float(w[4]) - float(_roll[who]), -PI, PI) * float(w[2])
			_roll[who] = float(w[4])
	if not _follow.is_empty():
		_aim(_follow)
	return false


func _run() -> void:
	_main = (load("res://scenes/main.tscn") as PackedScene).instantiate()
	root.add_child(_main)
	var bridge := root.get_node("Bridge")
	if not await _until(func() -> bool: return bridge.world_ready, 150.0):
		return _fail("no world")
	print("vehicle_clips_live: here")  # the runner brings the character
	if not await _until(_found, 40.0):
		return _fail("not all vehicles came: %s" % [_units])
	await create_timer(6.0).timeout
	for layer in _main.find_children("*", "CanvasLayer", true, false):
		(layer as CanvasLayer).visible = false
	_main.rig.pitch_degrees = 60.0
	_main.rig.distance = 45.0
	_main.rig._distance_goal = 45.0
	_cam.fov = 38.0
	_cam.far = 400.0
	root.add_child(_cam)
	for who: String in _units:
		var node: Node3D = _main.movers.node_of(_units[who])
		var kinds := node.get_children().map(func(c: Node) -> String: return c.get_class())
		print("vehicle_clips_live: drawn %s: %s" % [who, kinds])
	for s: Array in STEPS:
		await _step(s)
		if _short and s[0] == "stop":
			break
	for id in _saving:
		WorkerThreadPool.wait_for_task_completion(id)
	print("vehicle_clips_live: done")
	quit()


func _step(s: Array) -> void:
	if s[0] == "hills":
		_hills()
	print("vehicle_clips_live: cue %s goal=%s turn=%s %s" % [s[0], s[1], s[2], s[5]])
	var started := Time.get_ticks_msec()
	var first := _frames
	var spun := float(_loops.get("spider", 0.0))
	var shots: Array = s[4]
	for at: float in shots:
		while Time.get_ticks_msec() - started < at * 1000.0:
			await process_frame
		for who: String in ["car", "loco"]:
			await _shot("%s-%s-%.1f" % [who, s[0], at], who)
	while Time.get_ticks_msec() - started < float(s[3]) * 1000.0:
		await process_frame
	var seconds := (Time.get_ticks_msec() - started) / 1000.0
	print("vehicle_clips_live: step %s: %d fps, the spidertron's clip %.3f loops in %.2f s" % [s[0], roundi((_frames - first) / seconds),
		float(_loops.get("spider", 0.0)) - spun, seconds])
	if s[0] == "parked" or s[0] == "stop" or s[0] == "brake":
		await create_timer(0.3).timeout
		print("vehicle_clips_live: rest %s car=%.5f loco=%.5f car_wheel=%.4f loco_wheel=%.4f" % [s[0], float(_loops.car), float(_loops.loco),
			float(_rolled.car), float(_rolled.loco)])
	if s[0] == "hills":
		await _shot("spider-hills", "spider")


## The camera at `who`'s right side, low, a little ahead of it.
func _aim(who: String) -> void:
	var node: Node3D = _main.movers.node_of(_units[who])
	var reach := {"car": 5.5, "loco": 9.5, "spider": 8.0}
	var basis := node.global_transform.basis.orthonormalized()
	var lift: float = GroundHeight.at(node.global_position.x, node.global_position.z)
	var at := node.global_position + Vector3(0.0, lift + 0.9, 0.0)
	_cam.global_position = at + (basis.x * 0.94 - basis.z * 0.34) * float(reach[who]) + Vector3(0.0, 1.5, 0.0)
	_cam.look_at(at, Vector3.UP)


## A picture of `who` and what it should show: the arm's turn clockwise from upright. The camera rides along first, so that
## nothing of the last view is left in the picture.
func _shot(name: String, who: String) -> void:
	var node: Node3D = _main.movers.node_of(_units[who])
	_follow = who
	_aim(who)
	_cam.make_current()
	for i in 12:
		await process_frame
	if DisplayServer.get_name() != "headless":  # (nothing is drawn there: only the numbers)
		await RenderingServer.frame_post_draw
		var image := root.get_texture().get_image()
		var save := func() -> void: image.save_png(_dir.path_join(name + ".png"))
		_saving.append(WorkerThreadPool.add_task(save))
	var lean := Vector3.ZERO
	for child in node.get_children():
		if child.has_meta("clip_by_distance"):
			lean = (child as Node3D).transform.basis.get_euler() * 180.0 / PI
	print("vehicle_clips_live: shot %s: arm %.0f degrees, wheel %.0f, clip leans pitch %.2f roll %.2f, body the same: %s" % [name,
		float(_phase.get(who, 0.0)) * 360.0, rad_to_deg(float(_roll.get(who, 0.0))), lean.x, lean.z, _body_same(who)])


## Whether the clip's part stands as the body does (the suspension's lean).
func _body_same(who: String) -> bool:
	var rig: Variant = _main.movers.vehicles._rigs.get(_units[who])
	if rig == null or rig.body == null or (rig.clips as Array).is_empty():
		return false
	var clip := instance_from_id(int(rig.clips[0][0])) as Node3D
	return clip != null and clip.transform.is_equal_approx((rig.body as Node3D).transform)


func _found() -> bool:
	for unit: int in _main.movers._movers:
		var proto: String = _main.movers.proto_name_of(unit)
		if NAMES.has(proto) and _main.movers.node_of(unit) != null and (_main.movers.node_of(unit) as Node3D).get_child_count() > 0:
			var who: String = NAMES[proto]
			_units[who] = unit
			if not _loops.has(who):
				_loops[who] = 0.0
				_rolled[who] = 0.0
	return _units.size() == NAMES.size()


## Waves of 1.5 tiles, 38 tiles long, across both lanes, as an add-on's hills.
func _hills() -> void:
	var image := Image.create(192, 64, false, Image.FORMAT_RF)
	for x in image.get_width():
		var h := 0.75 * (1.0 - cos((x - 96) / 6.0))
		for y in image.get_height():
			image.set_pixel(x, y, Color(h, 0.0, 0.0))
	GroundHeight.set_field(image, Vector2(-96.0, -32.0), 1.0)
	GroundHeight.flush()


func _until(done: Callable, seconds: float) -> bool:
	var limit := Time.get_ticks_msec() + int(seconds * 1000.0)
	while not done.call():
		await process_frame
		if Time.get_ticks_msec() > limit:
			return false
	return true


func _fail(why: String) -> void:
	print("vehicle_clips_live: FAIL: ", why)
	quit(1)
