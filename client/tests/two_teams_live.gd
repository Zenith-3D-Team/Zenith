extends SceneTree
## One team's Zenith in the two-team look: tools/look/two_teams_live.py starts one of these for each team, moves the game on
## and writes what to do next into <dir>/<who>.do, one JSON object a line. Each is done in turn and answered with
## `two_teams_live: <who> <number> done`; a picture also prints what this client holds and shows of the other team then.
##   {"do": "looks", "name", "at": [x, y]}   the other base: remote view, map, far view, players list (a picture of each)
##   {"do": "watch", "name", "at", "seconds"}  a camera of our own over the place, a picture every second; when a character
##                                             other than our own comes into it or goes
##   {"do": "far", "name", "at", "seconds", "chunks"}  our own camera over the place until the far view holds something
##                                             else in so many chunks there
##   {"do": "walk", "to": x}                  walks along the x axis with the keys, as a player would
##   {"do": "quit"}
## --live-to=<dir>  --live-who=<name>

const BASE := Vector2(48.0, 32.0)  # tiles round a place that count as the base
const SETTLE := 2.5
const VIEW := {"distance": 44.0, "pitch": 55.0}

var _main: Node = null
var _ui: Node = null
var _dir := ""
var _who := ""
var _read := 0  # lines of the .do file done
var _cam := Camera3D.new()
var _saving: Array[int] = []


func _initialize() -> void:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--live-to="):
			_dir = arg.get_slice("=", 1)
		elif arg.begins_with("--live-who="):
			_who = arg.get_slice("=", 1)
	if DisplayServer.get_name() != "headless":
		DisplayServer.window_set_flag(DisplayServer.WINDOW_FLAG_NO_FOCUS, true)
	_run.call_deferred()


func _say(text: String) -> void:
	print("two_teams_live: %s %s" % [_who, text])


func _run() -> void:
	_main = (load("res://scenes/main.tscn") as PackedScene).instantiate()
	root.add_child(_main)
	var bridge := root.get_node("Bridge")
	var limit := Time.get_ticks_msec() + 180000
	while not bridge.world_ready:
		await process_frame
		if Time.get_ticks_msec() > limit:
			_say("FAIL: no world")
			quit(1)
			return
	_ui = _main.hud.ui
	_main.rig._yaw_goal = 0.0  # north up: the right key then walks along the x axis
	_main.rig.yaw_degrees = 0.0
	_cam.fov = 40.0
	_cam.far = 2000.0
	root.add_child(_cam)
	_say("here")
	while true:
		var next := _next()
		if next.is_empty():
			await process_frame
			continue
		var what := str(next["do"])
		if what == "quit":
			break
		elif what == "looks":
			await _looks(str(next["name"]), _place(next))
		elif what == "watch":
			await _watch(str(next["name"]), _place(next), float(next["seconds"]))
		elif what == "far":
			await _far(str(next["name"]), _place(next), float(next["seconds"]), int(next["chunks"]))
		elif what == "walk":
			await _walk(float(next["to"]))
		_say("%d done" % _read)
	for id in _saving:
		WorkerThreadPool.wait_for_task_completion(id)
	_say("bye")
	quit()


func _next() -> Dictionary:
	var text := FileAccess.get_file_as_string(_dir.path_join(_who + ".do"))
	var lines := text.left(text.rfind("\n") + 1).split("\n", false)  # (a line still being written has no end yet)
	if lines.size() <= _read:
		return {}
	_read += 1
	var got: Variant = JSON.parse_string(lines[_read - 1])
	return got if got is Dictionary else {}


func _place(cmd: Dictionary) -> Vector2:
	return Vector2(float(cmd["at"][0]), float(cmd["at"][1]))


func _wait(seconds: float) -> void:
	await create_timer(seconds).timeout


func _looks(name: String, at: Vector2) -> void:
	# The far view first, from home: the camera alone goes there, the world is still loaded round the character.
	await _over(at)
	await _picture(name + "-far", at)
	_main.rig.camera.make_current()
	_ui.open_map(true)
	_ui.map_view.following = false
	_ui.map_view.centre = at
	_ui.map_view.zoom = 8.0
	await _wait(SETTLE)
	await _picture(name + "-map", at)
	_ui.open_map(false)
	_ui.players_window.toggle()
	await _wait(1.2)
	await _picture(name + "-players", at)
	_ui.players_window.toggle()
	_ui.remote_view(at)
	_main.rig.pitch_degrees = float(VIEW["pitch"])
	_main.rig.distance = float(VIEW["distance"])
	_main.rig._distance_goal = float(VIEW["distance"])
	await _wait(SETTLE + 1.0)
	await _picture(name + "-3d", at)
	_ui.end_remote_view()
	await _wait(0.5)


## Our own camera over the place, looking north and down. Nothing else follows it: the client loads as before.
func _over(at: Vector2) -> void:
	_cam.global_position = Vector3(at.x, 42.0, at.y + 34.0)
	_cam.look_at(Vector3(at.x, 0.0, at.y), Vector3.UP)
	_cam.make_current()
	await _wait(SETTLE)


func _far(name: String, at: Vector2, seconds: float, chunks: int) -> void:
	var before := _far_data(at)
	await _over(at)
	var started := Time.get_ticks_msec()
	var changed := {}
	while changed.size() < chunks and Time.get_ticks_msec() - started < seconds * 1000.0:
		await process_frame
		var now := _far_data(at)
		for c: Vector2i in now:
			if now[c] != before[c] and not changed.has(c):
				changed[c] = "%s after %.0f s" % [c, SETTLE + (Time.get_ticks_msec() - started) / 1000.0]
	_say("far %s: %d of %d chunks changed %s" % [name, changed.size(), chunks, ", ".join(changed.values())])
	_main.rig.camera.make_current()


## What the far view has of the buildings round the place: chunk -> what stands there.
func _far_data(at: Vector2) -> Dictionary:
	var out := {}
	var area := Rect2(at - BASE / 2.0, BASE)
	for cy in range(floori(area.position.y / 32.0), floori(area.end.y / 32.0) + 1):
		for cx in range(floori(area.position.x / 32.0), floori(area.end.x / 32.0) + 1):
			var ch: Variant = _main.distant_horizon._mem_chunks.get(Vector2i(cx, cy))
			out[Vector2i(cx, cy)] = hash(ch.protos) if ch != null else 0
	return out


func _watch(name: String, at: Vector2, seconds: float) -> void:
	await _over(at)
	var started := Time.get_ticks_msec()
	var shot := 0
	var there := {}
	while Time.get_ticks_msec() - started < seconds * 1000.0:
		await process_frame
		var now := _strangers()
		for unit: int in now:
			if not there.has(unit):
				_say("comes %s unit %d x %.1f" % [name, unit, (now[unit] as Vector2).x])
		for unit: int in there:
			if not now.has(unit):
				_say("goes %s unit %d x %.1f" % [name, unit, (there[unit] as Vector2).x])
		there = now
		if Time.get_ticks_msec() - started > shot * 1000:
			shot += 1
			await _picture("%s-%02d" % [name, shot], at)
	_main.rig.camera.make_current()


## The characters this client holds that aren't its own: unit -> where.
func _strangers() -> Dictionary:
	var out := {}
	for unit: int in _main.movers._movers:
		if unit != int(_ui.model.me_unit) and _main.movers.proto_name_of(unit) == "character":
			var p: Variant = _main.movers.position_of(unit)
			if p is Vector3:
				out[unit] = Vector2((p as Vector3).x, (p as Vector3).z)
	return out


func _walk(to: float) -> void:
	_main.rig.camera.make_current()
	var from: float = _main.avatar.position.x
	var key := "move_right" if to > from else "move_left"
	var limit := Time.get_ticks_msec() + 60000
	Input.action_press(key)
	while (to - float(_main.avatar.position.x)) * signf(to - from) > 0.0 and Time.get_ticks_msec() < limit:
		await process_frame
	Input.action_release(key)
	await _wait(0.5)
	_say("walked %.1f to %.1f (z %.1f)" % [from, _main.avatar.position.x, _main.avatar.position.z])


func _picture(name: String, at: Vector2) -> void:
	_say("holds %s %s" % [name, JSON.stringify(_held(at))])
	if DisplayServer.get_name() == "headless":
		return
	await RenderingServer.frame_post_draw
	var image := root.get_texture().get_image()
	var path := _dir.path_join("%s-%s.png" % [_who, name])
	_saving.append(WorkerThreadPool.add_task(func() -> void: image.save_png(path)))


## What of the other team this client has round the place: buildings and movers by name, the players it lists (with where
## it says they are) and those its map marks, how many warnings it has there, and whether the place is loaded in full or
## left to the far view.
func _held(at: Vector2) -> Dictionary:
	var area := Rect2(at - BASE / 2.0, BASE)
	var ents := {}
	for rec: Variant in _main.world.entities_overlapping(area):
		var proto: Variant = _main.world.protos.entity(int(rec.proto_id))
		var called := str(proto.name) if proto != null else "?"
		if rec.extra.has("gh"):
			called = "ghost"
		ents[called] = int(ents.get(called, 0)) + 1
	var moving := {}
	for unit: int in _main.movers._movers:
		var p: Variant = _main.movers.position_of(unit)
		if p is Vector3 and area.has_point(Vector2((p as Vector3).x, (p as Vector3).z)) and unit != int(_ui.model.me_unit):
			var kind: String = _main.movers.proto_name_of(unit)
			moving[kind] = int(moving.get(kind, 0)) + 1
	var listed := []
	for p: Dictionary in _ui.model.players:
		listed.append([p["name"], p["surface"]])
	var marked := []
	for r: Array in _ui.model.others_on(int(_ui.model.character_si)):
		marked.append([r[3], roundi((r[0] as Vector2).x), roundi((r[0] as Vector2).y)])
	var warned := 0
	for alert: Dictionary in _ui.model.alerts:
		for e: Dictionary in alert["entities"]:
			warned += int(area.has_point(e["position"]))
	return {"ents": ents, "movers": moving, "listed": listed, "marked": marked, "warned": warned, "fps": Engine.get_frames_per_second(),
		"full": _main.world.chunks.has(Vector2i(floori(at.x / 32.0), floori(at.y / 32.0))), "me": roundi(_main.avatar.position.x)}
