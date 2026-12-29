extends SceneTree
## Pictures of raised paving borders (Visuals.set_paving_borders): the real world.gd, terrain mesher, shaders and lift on
## a made-up patch of ground, with no game or server, drawn into a SubViewport. Needs a real driver (not --headless).
##   godot --audio-driver Dummy --path client -s res://tests/paving_border_shots.gd --log-file <abs>
##     -- --shots-to=<dir> [--models-dir=<packs folder>] [--shots-bare] [--shots-only=<view>,...] [--shots-height=<tiles>]
##     [--shots-off] [--shots-wet] [--shots-hills] [--shots-shore] [--shots-corners] [--shots-on]
##   bare: the ground alone, nothing that moves; without a packs folder the ground is Factorio's own pictures
##   (the Factorio look); off: only the "before" pictures; wet: in the rain; hills: on a steep, bumpy height field; shore: strips of all three
##   down to the water, its own views (SHORE_VIEWS); corners: ponds whose corners rows of all three run into (_corner_views);
##   on: only the "after" pictures
## The window itself shows nothing: keep it minimized and unfocusable (an override.cfg in client/).

const TestEnv := preload("res://tests/test_env.gd")
const SIZE := 32
const TILES := ["grass-1", "stone-path", "concrete", "refined-concrete", "water", "hazard-concrete-left"]
## name -> [eye, looks at, fov]
const VIEWS := {
	"low": [Vector3(19.5, 3.4, 26.0), Vector3(30.0, 0.0, 14.5), 42.0],
	"path-corner": [Vector3(23.0, 1.5, 9.4), Vector3(25.2, 0.0, 11.4), 40.0],
	"concrete-corner": [Vector3(29.0, 1.6, 21.0), Vector3(30.6, 0.0, 18.2), 40.0],
	"refined-corner": [Vector3(41.4, 1.7, 6.4), Vector3(39.0, 0.0, 9.4), 40.0],
	"meet": [Vector3(30.8, 1.9, 23.4), Vector3(34.6, 0.0, 20.8), 42.0],
	"path-meets": [Vector3(26.0, 1.7, 23.8), Vector3(28.4, 0.0, 21.2), 40.0],
	"belts": [Vector3(21.6, 1.5, 17.2), Vector3(26.0, 0.1, 14.2), 42.0],
	"pipes": [Vector3(35.6, 1.4, 6.4), Vector3(36.9, 0.1, 8.6), 42.0],
	"machine": [Vector3(24.8, 2.2, 7.0), Vector3(28.6, 0.4, 11.4), 40.0],
	"shore": [Vector3(38.5, 2.4, 25.5), Vector3(38.0, 0.0, 20.5), 42.0],
	"top": [Vector3(31.0, 17.0, 15.6), Vector3(31.0, 0.0, 15.0), 48.0],
	"top-close": [Vector3(27.5, 5.0, 20.7), Vector3(27.5, 0.0, 20.5), 48.0],
	"top-refined": [Vector3(35.5, 5.0, 8.7), Vector3(35.5, 0.0, 8.5), 48.0],
	"fade-44": [Vector3(29.0, 20.0, 59.2), Vector3(29.0, 0.0, 20.0), 11.0],  # stones, half-way, painted
	"fade-52": [Vector3(29.0, 23.6, 66.3), Vector3(29.0, 0.0, 20.0), 9.3],
	"fade-61": [Vector3(29.0, 27.7, 74.4), Vector3(29.0, 0.0, 20.0), 7.9],
	"far": [Vector3(31.0, 22.0, 70.0), Vector3(31.0, 0.0, 14.0), 30.0],
}

const SHORE_VIEWS := {
	"shore-low": [Vector3(35.5, 1.6, 26.5), Vector3(31.5, 0.0, 20.0), 50.0],
	"shore-high": [Vector3(32.0, 9.0, 26.0), Vector3(32.0, 0.0, 20.5), 60.0],
	"shore-path": [Vector3(28.6, 1.1, 23.2), Vector3(26.8, -0.1, 21.3), 45.0],
	"shore-concrete": [Vector3(34.6, 1.1, 23.2), Vector3(32.8, -0.1, 21.3), 45.0],
	"shore-refined": [Vector3(40.6, 1.1, 23.2), Vector3(38.8, -0.1, 21.3), 45.0],
	"shore-corner": [Vector3(44.6, 1.2, 24.0), Vector3(42.9, -0.1, 21.8), 45.0],
	"shore-meet": [Vector3(46.2, 1.3, 23.6), Vector3(46.6, -0.1, 21.2), 45.0],
	"shore-fade-44": [Vector3(32.0, 20.0, 59.2), Vector3(32.0, 0.0, 20.5), 11.0],
	"shore-fade-61": [Vector3(32.0, 27.7, 74.4), Vector3(32.0, 0.0, 20.5), 7.9],
}

## Ponds, a column to a kind of paving: strips along its north and south, along its west and east, a block at each
## corner, and a cross of water whose inner corners are paved.
const PONDS: Array[String] = ["rows-ns", "rows-we", "blocks", "inner"]
const PAVINGS: Array[String] = ["path", "concrete", "refined"]
var _corners := "--shots-corners" in OS.get_cmdline_user_args()
var _shore := "--shots-shore" in OS.get_cmdline_user_args()
var _dir := ""
var _views: Dictionary = VIEWS
var _world: Node3D
var _view: SubViewport
var _cam: Camera3D


func _corner_tile(x: int, z: int) -> int:
	var column := floori(x / 12.0)
	var row := floori(z / 12.0)
	if column < 0 or column > 2 or row < 0 or row > 3:
		return 0
	var paving := column + 1
	# The pond is 4 to 7 each way.
	var px := posmod(x, 12)
	var pz := posmod(z, 12)
	var in_x := px >= 4 and px < 8
	var in_z := pz >= 4 and pz < 8
	match row:
		0:
			return 4 if in_x and in_z else (paving if pz in [3, 8] and px >= 1 and px < 11 else 0)
		1:
			return 4 if in_x and in_z else (paving if px in [3, 8] and pz >= 1 and pz < 11 else 0)
		2:
			return 4 if in_x and in_z else (paving if px in [2, 3, 8, 9] and pz in [2, 3, 8, 9] else 0)
	if px < 3 or px > 8 or pz < 3 or pz > 8:
		return 0
	return 4 if px in [5, 6] or pz in [5, 6] else paving


## name -> as VIEWS: each pond from the south and each of its corners from over the water, by where the water lies.
func _corner_views() -> Dictionary:
	var out := {}
	for row in PONDS.size():
		for column in PAVINGS.size():
			var middle := Vector3(column * 12 + 6, 0, row * 12 + 6)
			var name := "corner-%s-%s" % [PONDS[row], PAVINGS[column]]
			out[name] = [middle + Vector3(0, 6.0, 7.5), middle + Vector3(0, 0, 0.3), 48.0]
			for way: Array in [["se", Vector3(-1, 0, -1)], ["sw", Vector3(1, 0, -1)], ["ne", Vector3(-1, 0, 1)], ["nw", Vector3(1, 0, 1)]]:
				var to: Vector3 = way[1]
				var corner := middle + to * (2.0 if row < 3 else 1.4)
				out["%s-%s" % [name, way[0]]] = [corner - to * (1.25 if row < 3 else 0.9) + Vector3(0, 1.5, 0),
					corner + to * 0.35 - Vector3(0, 0.1, 0), 50.0]
	return out


func _tile(x: int, z: int) -> int:
	if _corners:
		return _corner_tile(x, z)
	if _shore:
		# Strips down to a straight shore, a row ending at a corner of the water, two kinds side by side.
		if z >= 22 and (x < 41 or x >= 43):
			return 4
		if z < 16 or z >= 22:
			return 0
		return {24: 1, 25: 1, 26: 1, 30: 2, 31: 2, 32: 2, 36: 3, 37: 3, 38: 3, 41: 2, 42: 2, 43: 2, 46: 1, 47: 3, 48: 2}.get(x, 0)
	if z >= 22 and x >= 36:
		return 4
	if x < 24 or x >= 41 or z < 8 or z >= 22:
		return 0
	if x < 28:
		return 0 if x < 26 and z < 11 else 1
	if x < 34:
		return 0 if x >= 30 and z >= 18 else 2  # an L: a corner inwards and one outwards, over the chunk edge at 32
	if x >= 39 and z < 10:
		return 0
	return 5 if z == 12 and x > 36 else 3


func _initialize() -> void:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--shots-to="):
			_dir = a.get_slice("=", 1)
	DirAccess.make_dir_recursive_absolute(_dir)
	TestEnv.isolate("paving-border-shots")
	_run.call_deferred()


func _run() -> void:
	var Visuals: Script = load("res://scripts/world/visuals.gd")
	var Packs: Script = load("res://scripts/world/model_packs.gd")
	var Main: Script = load("res://scripts/main.gd")
	if TestEnv.models_dir() != "":
		Packs.configure(TestEnv.models_dir(), [], [])
		Packs.wait()
	print("packs: ", Packs.packs.map(func(p: Dictionary) -> String: return str(p.get("name"))))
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
	env.ambient_light_color = Color(0.62, 0.70, 0.85)
	env.ambient_light_energy = 0.45
	env.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	var holder := WorldEnvironment.new()
	holder.environment = env
	_view.add_child(holder)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-22.0, -62.0, 0.0)
	sun.light_energy = 1.5
	sun.light_color = Color(1.0, 0.93, 0.82)
	sun.shadow_enabled = true
	sun.shadow_bias = Main.SUN_SHADOW_BIAS
	sun.shadow_normal_bias = Main.SUN_SHADOW_NORMAL_BIAS
	sun.directional_shadow_max_distance = 60.0
	_view.add_child(sun)
	_cam = Camera3D.new()
	_cam.near = 0.05
	_view.add_child(_cam)
	_cam.current = true
	_aim("low")
	var bridge := root.get_node("Bridge")
	bridge.world_ready = true
	_world = load("res://scripts/world/world.gd").new()
	_view.add_child(_world)
	_world.surface_index = 1
	_world.set_focus(Vector2(31, 16))
	var rows: Array = []
	for i in TILES.size():
		rows.append([i, TILES[i], 80, 110, 60] if i != 4 else [i, TILES[i], 40, 80, 110])
	_world.protos.add_tiles(rows)
	_world.protos.add_entities([
		[1, "transport-belt", "transport-belt", -0.4, -0.4, 0.4, 0.4, 250, 200, 40, 1, 1],
		[2, "assembling-machine-2", "assembling-machine", -1.2, -1.2, 1.2, 1.2, 60, 100, 160, 3, 3],
		[3, "pipe", "pipe", -0.3, -0.3, 0.3, 0.3, 150, 150, 150, 1, 1],
		[4, "stone-wall", "wall", -0.3, -0.3, 0.3, 0.3, 150, 150, 150, 1, 1],
		[5, "steel-chest", "container", -0.35, -0.35, 0.35, 0.35, 150, 150, 150, 1, 1]])
	for cy in range(-1, 2):
		for cx in range(-1, 3):
			_send_chunk(Vector2i(cx, cy))
	var ok := true
	var only := ""
	var height := 0.045
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--shots-only="):
			only = a.get_slice("=", 1)
		elif a.begins_with("--shots-height="):
			height = float(a.get_slice("=", 1))
	if "--shots-wet" in OS.get_cmdline_user_args():
		RenderingServer.global_shader_parameter_set(&"f3d_weather_wet", Vector4(1.0, 1.0, 0.0, 0.0))
	if "--shots-hills" in OS.get_cmdline_user_args():
		var hills := Image.create_empty(64, 64, false, Image.FORMAT_RF)
		for z in 64:
			for x in 64:
				hills.set_pixel(x, z, Color(1.1 * sin(x * 0.9) * cos(z * 0.8) + 0.05 * x, 0, 0))
		load("res://scripts/world/ground_height.gd").set_field(hills, Vector2(-32, -48), 2.0)
	if _corners:
		_views = _corner_views()
	elif _shore:
		_views = SHORE_VIEWS
	var on_only := "--shots-on" in OS.get_cmdline_user_args()
	for state: String in ["after"] if on_only else ["before"] if "--shots-off" in OS.get_cmdline_user_args() else ["before", "after"]:
		Visuals.set_paving_borders(height if state == "after" else 0.0)
		await _settle()
		for name: String in _views:
			if only != "" and name not in only.split(","):
				continue
			_aim(name)
			for i in 6:
				await process_frame
				RenderingServer.force_draw(false)
			var img := _view.get_texture().get_image()
			ok = img != null and img.save_png(_dir.path_join("%s-%s.png" % [name, state])) == OK and ok
	print("paving_border_shots: ", "PASS" if ok else "FAIL")
	_world.queue_free()
	await process_frame
	load("res://scripts/world/job_pool.gd").quit()
	TestEnv.clean()
	quit(0 if ok else 1)


func _aim(name: String) -> void:
	var v: Array = _views[name]
	_cam.fov = v[2]
	_cam.look_at_from_position(v[0], v[1])


## Until no ground or model waits, and a while more for what is drawn late.
func _settle() -> void:
	var until := Time.get_ticks_msec() + 25000
	var calm := 0
	while calm < 40 and Time.get_ticks_msec() < until:
		await process_frame
		RenderingServer.force_draw(false)
		var busy: bool = not _world._terrain_jobs.is_empty() or not _world._dirty_terrain.is_empty() or not _world._dirty.is_empty() \
			or not _world._waiting_gfx.is_empty()
		for c in _world.chunks:
			busy = busy or _world.chunks[c].waiting_models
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
	var e := PackedInt32Array()
	var unit := 1000 + (c.x + 4) * 5000 + (c.y + 4) * 50000
	for row: Array in _things():
		var pos: Vector2 = row[1]
		if Vector2i((pos / 32.0).floor()) == c:
			e.append_array([unit + e.size(), row[0], int(pos.x * 256), int(pos.y * 256), row[2]])
	_world.handle({"t": "ents", "cx": c.x, "cy": c.y, "part": 1, "parts": 1, "e": e, "xi": PackedInt32Array(), "xe": []})


## [prototype, middle, direction]
func _things() -> Array:
	var out: Array = []
	if "--shots-bare" in OS.get_cmdline_user_args():
		return out
	for x in range(19, 44):
		out.append([1, Vector2(x + 0.5, 14.5), 4])  # across every edge
	for z in range(5, 14):
		out.append([1, Vector2(25.5, z + 0.5), 8])
	for x in range(20, 30):
		out.append([1, Vector2(x + 0.5, 17.5), 12])
	for z in range(4, 21):
		out.append([1, Vector2(23.5, z + 0.5), 0] if z not in [14, 17] else [5, Vector2(18.5, z + 0.5), 0])  # along the path's edge
	out.append([2, Vector2(28.5, 11.5), 0])  # path and concrete
	out.append([2, Vector2(40.5, 17.5), 0])  # refined and grass
	for x in range(34, 38):
		out.append([4, Vector2(x + 0.5, 11.5), 0])
	for z in range(5, 11):
		out.append([3, Vector2(36.5, z + 0.5), 0])  # over the refined concrete's north edge
	return out
