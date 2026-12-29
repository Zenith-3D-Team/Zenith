extends SceneTree
## Pictures of plain and mixed ground, to look for lines along tile, picture and chunk borders: the real world.gd, terrain
## mesher and shaders with no game or server, drawn into a SubViewport. Needs a real driver (not --headless).
##   godot --audio-driver Dummy --path client -s res://tests/ground_seam_shots.gd --log-file <abs>
##     -- --shots-to=<dir> --shots-ground=<tile>[+<tile>...],... [--shots-only=<view>,...] [--shots-set=<shader value>=<number>,...[;<the next round's>]]
##     [--pack-tiles=on] (the look's own ground instead of Factorio's pictures)
##   A ground of several tiles is a patchwork of them. Pictures: <first tile>[-mix][-<round>]-<view>.png.

const TestEnv := preload("res://tests/test_env.gd")
const SIZE := 32
const R := 5  # chunks each way from the middle
const APART := 16  # chunks from one ground to the next
## name -> [eye, looks at, fov]
const VIEWS := {
	"top8": [Vector3(16, 8, 16.001), Vector3(16, 0, 16), 50.0],
	"top16": [Vector3(16, 16, 16.001), Vector3(16, 0, 16), 50.0],
	"top26": [Vector3(16, 25.7, 16.001), Vector3(16, 0, 16), 50.0],
	"top50": [Vector3(16, 50, 16.001), Vector3(16, 0, 16), 50.0],
	"top100": [Vector3(16, 100, 16.001), Vector3(16, 0, 16), 50.0],
	"top200": [Vector3(16, 200, 16.001), Vector3(16, 0, 16), 50.0],
	"eye": [Vector3(3, 1.7, 40), Vector3(8, 0.6, 28), 75.0],
	"game": [Vector3(16, 14, 38), Vector3(16, 0, 22), 50.0],
	"far": [Vector3(16, 45, 80), Vector3(16, 0, 20), 50.0],
	"skim": [Vector3(0.3, 3.0, 100), Vector3(0.3, 0, 60), 60.0],
}
var _dir := ""
var _world: Node3D
var _view: SubViewport
var _cam: Camera3D
var _kinds: PackedInt32Array
var _noise := FastNoiseLite.new()


func _arg(name: String, fallback := "") -> String:
	for a in OS.get_cmdline_user_args():
		if a.begins_with(name + "="):
			return a.substr(name.length() + 1)
	return fallback


func _initialize() -> void:
	_dir = _arg("--shots-to")
	DirAccess.make_dir_recursive_absolute(_dir)
	TestEnv.isolate("ground-seam-shots")
	_run.call_deferred()


func _run() -> void:
	var Visuals: Script = load("res://scripts/world/visuals.gd")
	var Main: Script = load("res://scripts/main.gd")
	_noise.seed = 7
	_noise.frequency = 0.09
	_view = SubViewport.new()
	_view.size = Vector2i(1536, 1536)
	_view.own_world_3d = true
	_view.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	root.add_child(_view)
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0.55, 0.65, 0.78)
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.62, 0.70, 0.85)
	env.ambient_light_energy = 0.45
	var holder := WorldEnvironment.new()
	holder.environment = env
	_view.add_child(holder)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-40.0, -62.0, 0.0)
	sun.light_energy = 1.5
	sun.shadow_enabled = true
	sun.shadow_bias = Main.SUN_SHADOW_BIAS
	sun.shadow_normal_bias = Main.SUN_SHADOW_NORMAL_BIAS
	_view.add_child(sun)
	_cam = Camera3D.new()
	_cam.near = 0.05
	_cam.far = 2000.0
	_view.add_child(_cam)
	_cam.current = true
	var bridge := root.get_node("Bridge")
	bridge.world_ready = true
	_world = load("res://scripts/world/world.gd").new()
	_view.add_child(_world)
	_world.surface_index = 1
	_world.set_focus(Vector2(16, 16))
	var grounds := _arg("--shots-ground").split(",")
	var names: PackedStringArray = []
	for g in grounds:
		for t in g.split("+"):
			if t not in names:
				names.append(t)
	var rows: Array = []
	for i in names.size():
		rows.append([i, names[i], 40, 80, 110] if "water" in names[i] else [i, names[i], 80, 110, 60])
	_world.protos.add_tiles(rows)
	var only := _arg("--shots-only").split(",", false)
	var ok := true
	for g in grounds:
		_kinds = PackedInt32Array()
		for t in g.split("+"):
			_kinds.append(names.find(t))
		# Each ground in a place of its own, the last one's chunks gone.
		var at := Vector2i(grounds.find(g) * APART, 0)
		for c: Vector2i in _world.chunks.keys():
			_world.chunks[c].queue_free()
			_world.chunks.erase(c)
		_world.set_focus(Vector2(at * SIZE) + Vector2(16, 16))
		for cy in range(-R, R + 1):
			for cx in range(-R, R + 1):
				_send_chunk(at + Vector2i(cx, cy))
		await _settle()
		var rounds := _arg("--shots-set").split(";")
		for shot in rounds.size() * VIEWS.size():
			var name: String = VIEWS.keys()[shot % VIEWS.size()]
			var turn := shot / VIEWS.size()
			if shot % VIEWS.size() == 0:
				for pair in rounds[turn].split(",", false):
					var to := pair.get_slice("=", 1)
					Visuals.set_terrain_param(StringName(pair.get_slice("=", 0)), (to == "true") if to in ["true", "false"] else float(to))
			if not only.is_empty() and name not in only:
				continue
			var v: Array = VIEWS[name]
			_cam.fov = v[2]
			var off := Vector3(at.x * SIZE, 0, 0)
			_cam.look_at_from_position(v[0] + off, v[1] + off, Vector3(0, 0, -1) if name.begins_with("top") else Vector3.UP)
			for i in 5:
				await process_frame
				RenderingServer.force_draw(false)
			var img := _view.get_texture().get_image()
			ok = img != null and img.save_png(_dir.path_join("%s%s%s-%s.png" % [g.get_slice("+", 0), "-mix" if "+" in g else "", "-%d" % turn if rounds.size() > 1 else "", name])) == OK and ok
	print("ground_seam_shots: ", "PASS" if ok else "FAIL")
	_world.queue_free()
	await process_frame
	load("res://scripts/world/job_pool.gd").quit()
	TestEnv.clean()
	quit(0 if ok else 1)


func _tile(x: int, z: int) -> int:
	if _kinds.size() == 1:
		return _kinds[0]
	return _kinds[clampi(int((_noise.get_noise_2d(x, z) + 0.45) / 0.9 * _kinds.size()), 0, _kinds.size() - 1)]


func _settle() -> void:
	var until := Time.get_ticks_msec() + 30000
	var calm := 0
	while calm < 30 and Time.get_ticks_msec() < until:
		await process_frame
		RenderingServer.force_draw(false)
		var busy: bool = not _world._terrain_jobs.is_empty() or not _world._dirty_terrain.is_empty() or not _world._dirty.is_empty() \
			or not _world._waiting_gfx.is_empty()
		calm = 0 if busy else calm + 1
	print("settled: calm ", calm)


func _send_chunk(c: Vector2i) -> void:
	if not _world.chunks.has(c):
		var cv: Node3D = load("res://scripts/world/chunk_view.gd").new()
		cv.coord = c
		_world.chunks[c] = cv
		_world.add_child(cv)
	var tiles: Array = []
	for z in SIZE:
		for x in SIZE:
			var id := _tile(c.x * SIZE + x, c.y * SIZE + z)
			if not tiles.is_empty() and tiles[-2] == id:
				tiles[-1] += 1
			else:
				tiles.append_array([id, 1])
	_world.handle({"t": "chunk", "cx": c.x, "cy": c.y, "rs": 1, "rv": 1, "n": 1, "parts": 1, "tiles": tiles})
	_world.handle({"t": "ents", "cx": c.x, "cy": c.y, "part": 1, "parts": 1, "e": PackedInt32Array(), "xi": PackedInt32Array(), "xe": []})
