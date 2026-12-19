extends Node
## Q28: the locomotive window's camera (entity_panels.gd's _train_camera + train_camera.gd).
## 1) It draws the main world (the SubViewport's World3D is the main viewport's), with no upscaler.
## 2) Opening it centres the view AHEAD tiles in front of the carriage as drawn (movers' position_of / yaw_of).
## 3) Following a train that runs west, slows, stops and reverses east, each frame the view's centre steps no
##    further than the train did plus the ease floor (FLOOR tiles a second): no jump on opening, reversing or
##    while standing; it ends ahead of the train the new way.
## 4) Late or missing bridge updates don't move it: the drawn pose alone drives it (a far-off `tr.pos` aim
##    is overridden by the next frame), and with no drawn carriage it falls back to the message's aim.
## 5) `--train-pip=old`: nothing follows; the camera stays on the message's aim, the viewport's scaling untouched.
## 6) The area (world.gd set_pip_area, owner's go): a square round a train 300 tiles from the focus gets its
##    chunks made and asked for in the `sub` (rows past the view's square, `r` raised to reach them), the focus
##    says `pa`; a view's step doesn't unload them; released, they go after a second, not at once; set again
##    before then (a rebuilt window), they stay. A train camera's follower sets it round its view (heard pos
##    before its carriage is drawn); `--train-pip-area=off`: none.
## godot --headless --audio-driver Dummy --path client res://tests/train_pip_test.tscn

const EntityPanels := preload("res://scripts/ui/factorio/entity_panels.gd")
const TrainCamera := preload("res://scripts/ui/factorio/train_camera.gd")
const Switches := preload("res://scripts/switches.gd")
const TestEnv := preload("res://tests/test_env.gd")
const WorldMirror := preload("res://scripts/world/world.gd")

const FAKE_MOVERS := """extends Node
var at := {}
var yaw := {}
func position_of(unit: int) -> Variant:
	return at.get(unit)
func yaw_of(unit: int) -> float:
	return float(yaw.get(unit, 0.0))
"""

const FAKE_SCREEN := """extends Control
var unit := 0
"""

var passes := 0
var fails := 0


func check(cond: bool, msg: String) -> void:
	if cond:
		passes += 1
	else:
		fails += 1
		print("FAIL: %s" % msg)


func _script(src: String) -> GDScript:
	var s := GDScript.new()
	s.source_code = src
	s.reload()
	return s


func _open(screen: Control, tr: Dictionary) -> Array:
	var frame: Control = EntityPanels._train_camera(screen, tr)
	screen.add_child(frame)
	var holder: SubViewportContainer = frame.get_child(0)
	var vp: SubViewport = holder.get_child(0)
	var follow = holder.get_node_or_null("TrainFollow")
	if follow != null:
		follow.step(0.0)  # its first _process: in the tree now, so it finds the movers
	return [frame, vp, follow, screen.get_meta("train_camera")]


func _ready() -> void:
	TestEnv.isolate("train-pip-test")
	_run.call_deferred()


func _run() -> void:
	var root := get_tree().root
	var movers: Node = _script(FAKE_MOVERS).new()
	movers.name = "Movers"
	root.add_child(movers)
	var screen_script := _script(FAKE_SCREEN)

	# 1 + 2: opening on a locomotive drawn at (10, h, -48) facing west (yaw +90 degrees: -Z turned to -X).
	Switches.set_test_args(PackedStringArray())
	var screen: Control = screen_script.new()
	screen.set("unit", 700)
	root.add_child(screen)
	var at := Vector3(10.0, 1.5, -48.0)
	movers.at[700] = at
	movers.yaw[700] = PI / 2.0
	var parts := _open(screen, {"pos": [int(40.0 * 256), int(-48.0 * 256)]})  # the message's pos lags 30 tiles
	var vp: SubViewport = parts[1]
	var follow = parts[2]
	var cam: Camera3D = parts[3]
	check(vp.find_world_3d() == root.find_world_3d() and vp.world_3d == root.world_3d, "the train camera draws the main world")
	check(vp.scaling_3d_mode == Viewport.SCALING_3D_MODE_BILINEAR and is_equal_approx(vp.scaling_3d_scale, 1.0) and not vp.use_taa,
		"the picture is drawn at its size without the main view's upscaler")
	check(follow != null and follow.following(), "a follower drives the camera")
	var want := at + Vector3(-TrainCamera.AHEAD, 0.0, 0.0)
	check(follow != null and follow.centre.distance_to(want) < 0.01, "opened: centred %.0f tiles ahead (west) of the drawn carriage, not on the message's pos (got %s)" % [TrainCamera.AHEAD, str(follow.centre if follow != null else null)])
	check(cam.global_position.distance_to(want + Vector3(0.0, TrainCamera.EYE_UP, TrainCamera.EYE_SOUTH)) < 0.01 \
		and (-cam.global_transform.basis.z).dot((want - cam.global_position).normalized()) > 0.999, "the camera looks down at that point from the south")

	# 3: the train runs west, slows, stops, reverses east; the drawn pose each frame.
	var dt := 1.0 / 60.0
	var x := at.x
	var worst := 0.0
	var worst_frame := -1
	var last_centre: Vector3 = follow.centre
	var last_at := at
	var speeds: Array = []
	for i in 120:
		speeds.append(-0.15)  # 9 tiles a second west
	for i in 60:
		speeds.append(-0.15 * (1.0 - i / 60.0))  # braking
	for i in 30:
		speeds.append(0.0)  # standing at a stop
	for i in 60:
		speeds.append(0.15 * i / 60.0)  # away east
	for i in 600:
		speeds.append(0.15)
	for f in speeds.size():
		x += float(speeds[f])
		var now := Vector3(x, 1.5 + 0.2 * sin(f * 0.05), -48.0)  # hills: the drawn height changes too
		movers.at[700] = now
		movers.yaw[700] = PI / 2.0  # the locomotive keeps facing west: reversing doesn't turn it
		follow.step(dt)
		var cam_step: float = (follow.centre - last_centre).length()
		var train_step := (now - last_at).length()
		var over := cam_step - (train_step + TrainCamera.FLOOR * dt)
		if over > worst:
			worst = over
			worst_frame = f
		last_centre = follow.centre
		last_at = now
	check(worst <= 1e-4, "each frame the view steps no more than the train plus the ease floor (worst excess %.5f tiles at frame %d)" % [worst, worst_frame])
	check(follow.centre.distance_to(last_at + Vector3(TrainCamera.AHEAD, 0.0, 0.0)) < 0.01, "after reversing it is ahead the new way (east, the way it travels, not the way it faces)")

	# 4: a late window message (tr.pos far behind) aims the camera; the next frame takes it back, no step.
	var before: Vector3 = follow.centre
	EntityPanels.aim_train_camera(cam, Vector2(last_at.x - 30.0, last_at.z))
	follow.step(dt)
	check(follow.centre.distance_to(before) <= TrainCamera.FLOOR * dt + 1e-4 and cam.global_position.distance_to(follow.centre + Vector3(0.0, TrainCamera.EYE_UP, TrainCamera.EYE_SOUTH)) < 1e-3,
		"a late message's aim doesn't move the view (the drawn pose drives it)")
	movers.at.erase(700)
	check(not follow.step(dt) and not follow.following(), "with no drawn carriage the window's messages aim it again")
	screen.queue_free()

	# 5: --train-pip=old.
	Switches.set_test_args(PackedStringArray(["--train-pip=old"]))
	movers.at[700] = at
	var old_screen: Control = screen_script.new()
	old_screen.set("unit", 700)
	root.add_child(old_screen)
	var old_parts := _open(old_screen, {"pos": [int(40.0 * 256), int(-48.0 * 256)]})
	var old_vp: SubViewport = old_parts[1]
	var old_follow = old_parts[2]
	var old_cam: Camera3D = old_parts[3]
	check(old_follow == null or (not old_follow.step(dt) and not old_follow.following()), "--train-pip=old: nothing follows the drawn carriage")
	check(old_cam.global_position.distance_to(Vector3(40.0, 22.0, -48.0 + 16.0)) < 0.01, "--train-pip=old: the camera stays on the message's pos")
	check(old_vp.scaling_3d_mode == SubViewport.new().scaling_3d_mode, "--train-pip=old: the viewport's scaling as before")
	Switches.set_test_args(PackedStringArray())
	old_screen.queue_free()

	await _test_area()
	print("train_pip_test: %d passed, %d failed" % [passes, fails])
	get_tree().quit(1 if fails > 0 else 0)


func _sent(cap: Array, t: String) -> Array:
	var out: Array = []
	for line in cap:
		var m = JSON.parse_string(str(line))
		if m is Dictionary and str(m.get("t", "")) == t:
			out.append(m)
	return out


func _test_area() -> void:
	var cap_was = Bridge.capture
	var subs_was := Bridge.square_subs
	Bridge.capture = []
	Bridge.square_subs = 50
	var w = WorldMirror.new()
	w.name = "World"
	get_tree().root.add_child(w)
	w.set_process(false)
	w.surface_index = 1
	w.view_radius = 2
	w._focus = Vector2(16.0, 16.0)
	for i in 3:
		w._update_subscription(10.0)
	w._update_focus(1.0)
	var own: int = w.chunks.size()
	Bridge.capture.clear()
	w.set_pip_area(Vector2(300.0, 0.0), 40)
	var rect: Rect2i = w.pip_chunks()
	check(rect == Rect2i(Vector2i(8, -2), Vector2i(3, 4)), "the area round (300, 0), 40 tiles: chunks 8..10 x -2..1 (%s)" % str(rect))
	var made := true
	for y in range(-2, 2):
		for x in range(8, 11):
			made = made and w.chunks.has(Vector2i(x, y))
	check(made and w.chunks.size() == own + 12, "its 12 chunks are made at once beside the view's %d" % own)
	w._update_subscription(0.1)
	w._update_focus(1.0)
	var subs := _sent(Bridge.capture, "sub")
	var rows_ok := false
	var r_ok := false
	if not subs.is_empty():
		var sub: Dictionary = subs[-1]
		r_ok = int(sub["r"]) >= 10
		var want := {-2: false, -1: false, 0: false, 1: false}
		for row in sub["w"]:
			if int(row[0]) in want and int(row[1]) == 8 and int(row[2]) == 3:
				want[int(row[0])] = true
		rows_ok = not want.values().has(false)
	check(rows_ok and r_ok, "the sub asks for them: rows 8+3 on -2..1, r raised to reach them (%s)" % str(subs.back() if not subs.is_empty() else null))
	var focus := _sent(Bridge.capture, "focus")
	check(not focus.is_empty() and focus[-1].get("pa") is Array and (focus[-1]["pa"] as Array).map(func(v): return int(v)) == [300 * 256, 0, 40], "the focus says pa [x, y, r] (%s)" % str(focus.back() if not focus.is_empty() else null))
	for i in 3:
		w._update_subscription(10.0)
	check(w.chunks.has(Vector2i(9, -1)), "the view's own steps keep the area's chunks")
	w.release_pip_area()
	w._update_subscription(0.1)
	check(w.chunks.has(Vector2i(9, -1)) and w.pip_chunks() == rect, "released: kept for a second (a rebuilt window takes it on)")
	w.set_pip_area(Vector2(300.0, 0.0), 40)
	w._update_subscription(0.1)
	check(w.chunks.has(Vector2i(9, -1)) and w._pip_release_msec == -1, "set again before the second is up: it stays")
	w.release_pip_area()
	w._pip_release_msec = 1  # due now
	Bridge.capture.clear()
	w._update_subscription(10.0)
	w._update_focus(1.0)
	var gone: bool = w.pip_chunks().size == Vector2i.ZERO and (not w.chunks.has(Vector2i(9, -1)) or w._warm.has(Vector2i(9, -1)))
	check(gone, "a second after its release the area goes (unloaded or kept as the view's leftovers)")
	focus = _sent(Bridge.capture, "focus")
	check(not focus.is_empty() and not focus[-1].has("pa"), "the focus no longer says pa")

	# The follower sets it: round the heard position before the carriage is drawn, round its view after.
	Switches.set_test_args(PackedStringArray())
	var movers: Node = get_tree().root.get_node("Movers") if get_tree().root.has_node("Movers") else null
	if movers == null:
		movers = _script(FAKE_MOVERS).new()
		movers.name = "Movers"
		get_tree().root.add_child(movers)
	movers.at.erase(700)
	TrainCamera._resume.clear()  # (the windows above left their followers' state)
	var screen: Control = _script(FAKE_SCREEN).new()
	screen.set("unit", 700)
	get_tree().root.add_child(screen)
	var parts := _open(screen, {"pos": [int(500.0 * 256), int(64.0 * 256)]})
	var follow = parts[2]
	follow.update_area()
	check(w._pip_at == Vector2(500.0, 64.0) and w._pip_r == TrainCamera.AREA_R, "the camera's area round the heard train before its carriage is drawn (%s)" % str(w._pip_at))
	movers.at[700] = Vector3(500.0, 0.0, 64.0)
	movers.yaw[700] = 0.0  # north
	follow.step(0.016)
	follow.update_area()
	check(w._pip_at.distance_to(Vector2(500.0, 64.0 - TrainCamera.AHEAD)) < 0.01, "round the view's centre once drawn (%s)" % str(w._pip_at))
	screen.queue_free()
	await get_tree().process_frame
	check(w._pip_release_msec >= 0, "the window gone: the area released")
	w.set_pip_area(Vector2.INF, 0)
	Switches.set_test_args(PackedStringArray(["--train-pip-area=off"]))
	var off_screen: Control = _script(FAKE_SCREEN).new()
	off_screen.set("unit", 700)
	get_tree().root.add_child(off_screen)
	var off_follow = _open(off_screen, {"pos": [int(500.0 * 256), int(64.0 * 256)]})[2]
	off_follow.step(0.016)
	off_follow.update_area()
	check(not w._pip_at.is_finite() and w.pip_chunks().size == Vector2i.ZERO, "--train-pip-area=off: no area")
	Switches.set_test_args(PackedStringArray())
	off_screen.queue_free()
	movers.queue_free()
	w.queue_free()
	await get_tree().process_frame
	Bridge.capture = cap_was
	Bridge.square_subs = subs_was
