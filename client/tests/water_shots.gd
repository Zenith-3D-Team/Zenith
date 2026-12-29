extends SceneTree
## Pictures of water of every kind, its banks and the coloured floors: the real world.gd, terrain mesher and shaders on a
## made-up patch of ground with no game or server, drawn into a SubViewport. Needs a real driver (not --headless) and
## the player's Factorio for the pictures. The window itself shows nothing: keep it minimized.
##   godot --audio-driver Dummy --path client -s res://tests/water_shots.gd --log-file <abs> -- --shots-to=<dir>
##     [--shots-only=<view>,...] [--water-look=old]
## Prints each pond's average colour as seen from straight above, brought to daylight in which the grey floor shows its
## picture's own brightness, so it can be held against Factorio's.

const TestEnv := preload("res://tests/test_env.gd")
const SIZE := 32
const POND := Vector2i(12, 9)  # a pond's tiles, with the ground round it
const COLUMNS := 5
## The ponds' waters, by rows, each with the ground round it.
const PONDS := [["water", "grass-1"], ["deepwater", "dirt-3"], ["water-green", "sand-1"], ["water-shallow", "grass-1"], ["water-mud", "landfill"],
	["wetland-yumako", "grass-1"], ["wetland-jellynut", "grass-1"], ["wetland-light-green-slime", "grass-1"], ["wetland-green-slime", "grass-1"], ["wetland-light-dead-skin", "grass-1"],
	["wetland-pink-tentacle", "grass-1"], ["wetland-red-tentacle", "grass-1"], ["gleba-deep-lake", "grass-1"], ["ammoniacal-ocean", "ice-rough"], ["brash-ice", "ice-rough"],
	["refined-concrete", "refined-concrete"], ["red-refined-concrete", "grass-1"], ["green-refined-concrete", "grass-1"], ["blue-refined-concrete", "grass-1"], ["yellow-refined-concrete", "grass-1"]]

var _dir := ""
var _world: Node3D
var _view: SubViewport
var _cam: Camera3D
var _names: Array[String] = ["grass-1"]


func _tile(x: int, z: int) -> int:
	var column := floori(float(x) / POND.x)
	var row := floori(float(z) / POND.y)
	if column < 0 or column >= COLUMNS or row < 0 or row * COLUMNS + column >= PONDS.size():
		return 0
	var pond: Array = PONDS[row * COLUMNS + column]
	var px := posmod(x, POND.x)
	var pz := posmod(z, POND.y)
	if px < 1 or pz < 1 or px >= POND.x - 1 or pz >= POND.y - 1:
		return 0
	# (The first pond opens into the second: water and deep water meet.)
	var wet := px >= 2 and px < POND.x - 2 and pz >= 2 and pz < POND.y - 2
	if row == 0 and pz >= 3 and pz < 6 and ((column == 0 and px >= 2) or (column == 1 and px < 3)):
		wet = true
	return _names.find(pond[0] if wet else pond[1])


func _initialize() -> void:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--shots-to="):
			_dir = a.get_slice("=", 1)
	DirAccess.make_dir_recursive_absolute(_dir)
	TestEnv.isolate("water-shots")
	_run.call_deferred()


func _run() -> void:
	for pond: Array in PONDS:
		for tile: String in pond:
			if not tile in _names:
				_names.append(tile)
	var Main: Script = load("res://scripts/main.gd")
	_view = SubViewport.new()
	_view.size = Vector2i(1600, 900)
	_view.own_world_3d = true
	_view.msaa_3d = Viewport.MSAA_4X
	_view.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	root.add_child(_view)
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0.55, 0.65, 0.78)
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color.WHITE
	env.ambient_light_energy = 0.45
	env.tonemap_mode = Environment.TONE_MAPPER_LINEAR
	var holder := WorldEnvironment.new()
	holder.environment = env
	_view.add_child(holder)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-55.0, -40.0, 0.0)
	sun.light_energy = 0.9
	sun.shadow_enabled = true
	sun.shadow_bias = Main.SUN_SHADOW_BIAS
	sun.shadow_normal_bias = Main.SUN_SHADOW_NORMAL_BIAS
	sun.directional_shadow_max_distance = 60.0
	_view.add_child(sun)
	_cam = Camera3D.new()
	_cam.near = 0.05
	_cam.far = 400.0
	_view.add_child(_cam)
	_cam.current = true
	root.get_node("Bridge").world_ready = true
	_world = load("res://scripts/world/world.gd").new()
	_view.add_child(_world)
	_world.surface_index = 1
	_world.set_focus(Vector2(COLUMNS * POND.x, 4 * POND.y) * 0.5)
	var rows: Array = []
	for i in _names.size():
		rows.append([i, _names[i], 80, 110, 60])
	_world.protos.add_tiles(rows)
	for cy in range(-1, 2):
		for cx in range(-1, 3):
			_send_chunk(Vector2i(cx, cy))
	await _settle()
	var only := ""
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--shots-only="):
			only = a.get_slice("=", 1)
	var middle := Vector3(COLUMNS * POND.x * 0.5, 0, 2.0 * POND.y)
	var views := {"all": [middle + Vector3(0, 60, 0.1), middle, 40.0]}
	for row in 4:
		var at := Vector3(COLUMNS * POND.x * 0.5, 0, (row + 0.5) * POND.y)
		views["row-%d" % row] = [at + Vector3(0, 40, 18), at, 45.0]
	views["close"] = [Vector3(6, 9, 6), Vector3(6, 0, 4.4), 45.0]
	views["north-bank"] = [Vector3(18, 4, 8), Vector3(18, 0, 2.4), 45.0]
	views["eye"] = [Vector3(1.5, 1.8, 6.5), Vector3(20, -0.6, 3), 70.0]
	views["glint"] = [Vector3(1.5, 1.8, 7.0), Vector3(12, -0.4, -4), 70.0]
	var ok := true
	for name: String in views:
		if only != "" and name not in only.split(","):
			continue
		var v: Array = views[name]
		_cam.fov = v[2]
		_cam.look_at_from_position(v[0], v[1], Vector3.UP if name != "all" else Vector3(0, 0, -1))
		for i in 8:
			await process_frame
			RenderingServer.force_draw(false)
		var img := _view.get_texture().get_image()
		ok = img != null and img.save_png(_dir.path_join(name + ".png")) == OK and ok
		if name == "all" and ok:
			_measure(img)
	print("water_shots: ", "PASS" if ok else "FAIL")
	_world.queue_free()
	await process_frame
	load("res://scripts/world/job_pool.gd").quit()
	TestEnv.clean()
	quit(0 if ok else 1)


func _measure(img: Image) -> void:
	var means: Array[Color] = []
	for i in PONDS.size():
		var at := Vector3((i % COLUMNS + 0.5) * POND.x, -0.2, (i / COLUMNS + 0.5) * POND.y)
		var from := Vector2i(_cam.unproject_position(at - Vector3(1.8, 0, 1.3)))
		var to := Vector2i(_cam.unproject_position(at + Vector3(1.8, 0, 1.3)))
		var part := img.get_region(Rect2i(from, to - from))
		part.srgb_to_linear()
		part.convert(Image.FORMAT_RGBAF)
		var sum := Color(0, 0, 0)
		for y in part.get_height():
			for x in part.get_width():
				sum += part.get_pixel(x, y)
		means.append(sum / float(part.get_width() * part.get_height()))
	# The grey floor's picture: its layer's average, which Factorio shows as it is.
	var Lod: Script = load("res://scripts/world/lod_data.gd")
	var grey: Color = Lod.LodPalette._terrain_average_linear("refined-concrete")
	var seen := means[PONDS.find(["refined-concrete", "refined-concrete"])]
	var k := grey.get_luminance() / maxf(seen.get_luminance(), 0.001)
	print("daylight: x %.3f" % k)
	for i in PONDS.size():
		var c := (means[i] * k).linear_to_srgb()
		print("seen %-28s %3d %3d %3d" % [PONDS[i][0], c.r8, c.g8, c.b8])


func _settle() -> void:
	var until := Time.get_ticks_msec() + 30000
	var calm := 0
	while calm < 40 and Time.get_ticks_msec() < until:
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
