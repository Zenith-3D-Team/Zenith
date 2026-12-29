extends SceneTree
## Pictures of group builds of the Nauvis review, drawn into a SubViewport from made-up records: flipped buildings with
## their pipes, wrecks under ghosts, reactors and heat pipes, buffer stops, a pump's arm at a wagon. Needs a real driver
## (not --headless); the window itself shows nothing.
##   godot --audio-driver Dummy --path client -s res://tests/building_shots.gd --log-file <abs>
##     -- --shots-to=<dir> --shots-name=<suffix> [--models-dir=<packs folder>] [the switches, e.g. --rail-ends=old]

const TestEnv := preload("res://tests/test_env.gd")
const PROTOS := [
	[1, "heat-pipe", "heat-pipe", -0.3, -0.3, 0.3, 0.3, 90, 60, 40, 1, 1],
	[2, "nuclear-reactor", "reactor", -2.2, -2.2, 2.2, 2.2, 90, 90, 90, 5, 5],
	[3, "heat-exchanger", "boiler", -1.3, -0.8, 1.3, 0.8, 90, 90, 90, 3, 2],
	[4, "straight-rail", "straight-rail", -1.0, -1.0, 1.0, 1.0, 90, 90, 90, 2, 2],
	[5, "curved-rail-a", "curved-rail-a", -1.0, -2.0, 1.0, 2.0, 90, 90, 90, 2, 4],
	[6, "pumpjack", "mining-drill", -1.2, -1.2, 1.2, 1.2, 40, 90, 40, 3, 3],
	[7, "pump", "pump", -0.3, -0.9, 0.3, 0.9, 90, 90, 90, 1, 2],
	[8, "entity-ghost", "entity-ghost", -0.5, -0.5, 0.5, 0.5, 90, 90, 200, 1, 1],
	[9, "gun-turret-remnants", "corpse", -0.7, -0.7, 0.7, 0.7, 90, 90, 90, 2, 2],
	[10, "gun-turret", "ammo-turret", -0.7, -0.7, 0.7, 0.7, 90, 90, 40, 2, 2],
	[12, "pipe", "pipe", -0.3, -0.3, 0.3, 0.3, 90, 90, 90, 1, 1],
	[13, "elevated-straight-rail", "elevated-straight-rail", -1.0, -1.0, 1.0, 1.0, 90, 90, 90, 2, 2],
	[15, "burner-mining-drill", "mining-drill", -0.7, -0.7, 0.7, 0.7, 90, 60, 40, 2, 2],
	[16, "recycler", "furnace", -0.7, -1.7, 0.7, 1.7, 90, 90, 90, 2, 4],
	[17, "assembling-machine-2", "assembling-machine", -1.2, -1.2, 1.2, 1.2, 60, 100, 160, 3, 3],
	[18, "half-diagonal-rail", "half-diagonal-rail", -1.0, -2.0, 1.0, 2.0, 90, 90, 90, 2, 4],
]
const REACTOR_HC := [[-2, -2, 0], [0, -2, 0], [2, -2, 0], [2, -2, 4], [2, 0, 4], [2, 2, 4], [2, 2, 8], [0, 2, 8], [-2, 2, 8],
	[-2, 2, 12], [-2, 0, 12], [-2, -2, 12]]
## name -> [eye, looks at, fov]; the "top" ones from Factorio's side, 45 degrees from the south.
const VIEWS := {
	"flipped-top": [Vector3(10, 22, 29), Vector3(10, 0, 7), 42.0],
	"flipped-close": [Vector3(9.5, 5.0, 12.5), Vector3(9.5, 0.6, 5.5), 50.0],
	"nuclear-top": [Vector3(42, 20, 27), Vector3(42, 0, 8), 40.0],
	"nuclear-close": [Vector3(42.0, 5.0, 14.0), Vector3(41.5, 0.3, 8.3), 50.0],
	"rails-top": [Vector3(11, 14, 41), Vector3(11, 0, 27), 44.0],
	"rail-close": [Vector3(5.6, 1.6, 27.4), Vector3(4.8, 0.2, 24.8), 42.0],
	"elevated-close": [Vector3(20.5, 7.4, 29.5), Vector3(17.2, 4.6, 26.5), 42.0],
	"wreck": [Vector3(29, 6, 34), Vector3(29, 0.4, 28), 45.0],
	"pump": [Vector3(45.5, 4.6, 33.0), Vector3(43.0, 1.4, 27.0), 42.0],
}

var _dir := ""
var _name := "after"
var _world: Node3D
var _view: SubViewport
var _cam: Camera3D
var _unit := 100


class Wagons extends Node:
	func fluid_wagons() -> Array:
		return [[9001, Vector2(43, 26), Vector2(1, 0)]]


func _initialize() -> void:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--shots-to="):
			_dir = a.get_slice("=", 1)
		elif a.begins_with("--shots-name="):
			_name = a.get_slice("=", 1)
	DirAccess.make_dir_recursive_absolute(_dir)
	TestEnv.isolate("building-shots")
	_run.call_deferred()


func _put(proto: int, at: Vector2, dir := 0, extra := {}) -> void:
	_unit += 1
	_world._add([_unit, proto, roundi(at.x * 256.0), roundi(at.y * 256.0), dir, extra])


func _scene() -> void:
	# Above unflipped, below flipped, each with a pipe where its own leaves.
	for d in 4:
		for f in 2:
			var at := Vector2(3.5 + d * 5.0, 4.5 + f * 6.0)
			var out := Vector2(-1 if f == 1 else 1, -2)
			for _t in d:
				out = Vector2(-out.y, out.x)
			_put(6, at, d * 4, {"mi": 1} if f == 1 else {})
			var step := Vector2(0, -1)
			for _t in d:
				step = Vector2(-step.y, step.x)
			_put(12, at + out, 0, {"pc": [5, 10][d % 2]})
	for f in 2:
		_put(15, Vector2(3.0, 16.0 + f * 3.0), 0, {"mi": 1} if f == 1 else {})
		_put(16, Vector2(8.0, 16.0 + f * 5.0), 4, {"mi": 1} if f == 1 else {})
		_put(16, Vector2(13.0 + f * 3.0, 17.0), 0, {"mi": 1} if f == 1 else {})
	for at: Vector2 in [Vector2(36.5, 4.5), Vector2(41.5, 4.5), Vector2(36.5, 9.5), Vector2(41.5, 9.5)]:
		_put(2, at)
	for x in 6:
		_put(1, Vector2(44.5 + x, 4.5))
	_put(3, Vector2(46.5, 3.0))
	_put(3, Vector2(49.5, 6.0), 8)
	for i in 3:
		_put(4, Vector2(5, 25 + i * 2))
	_put(5, Vector2(11, 26))
	_put(18, Vector2(9, 32))
	_put(4, Vector2(13, 31), 2)
	_put(4, Vector2(3, 33), 4)
	for i in 3:
		_put(13, Vector2(17, 27 + i * 2))
	for i in 2:
		_world._add([0, 9, (28 + i * 4) * 256, 28 * 256, 0, {"rm": 10}])
		_put(8, Vector2(28 + i * 4, 28), 0, {"gh": 10, "wk": 1} if i == 0 else {"gh": 10})
	for i in 8:
		_put(4, Vector2(35 + i * 2, 26), 4)
	_put(7, Vector2(43.5, 28.0), 0)
	_put(7, Vector2(41.5, 24.0), 0)


func _run() -> void:
	var Packs: Script = load("res://scripts/world/model_packs.gd")
	if TestEnv.models_dir() != "":
		Packs.configure(TestEnv.models_dir(), [], [])
		Packs.wait()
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
	env.ambient_light_color = Color(0.75, 0.80, 0.9)
	env.ambient_light_energy = 0.8
	env.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	var holder := WorldEnvironment.new()
	holder.environment = env
	_view.add_child(holder)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-50.0, -62.0, 0.0)
	sun.light_energy = 1.6
	sun.shadow_enabled = true
	sun.directional_shadow_max_distance = 80.0
	_view.add_child(sun)
	_cam = Camera3D.new()
	_cam.near = 0.05
	_view.add_child(_cam)
	_cam.current = true
	_cam.look_at_from_position(Vector3(25, 40, 60), Vector3(25, 0, 16))
	var bridge := root.get_node("Bridge")
	bridge.world_ready = true
	_world = load("res://scripts/world/world.gd").new()
	_view.add_child(_world)
	_world.surface_index = 1
	_world.set_focus(Vector2(25, 16))
	_world.protos.add_tiles([[0, "grass-1", 80, 90, 50]])
	_world.protos.add_entities(PROTOS)
	for cy in range(-1, 3):
		for cx in range(-1, 3):
			var c := Vector2i(cx, cy)
			if not _world.chunks.has(c):
				var cv: Node3D = load("res://scripts/world/chunk_view.gd").new()
				cv.coord = c
				cv.joins = _world.joins
				_world.chunks[c] = cv
				_world.add_child(cv)
			_world.handle({"t": "chunk", "cx": cx, "cy": cy, "n": 0, "parts": 0, "tiles": [0, 1024]})
	_world.fluid_ports_from({1: {"x": {"hc": [[0, 0, 0], [0, 0, 4], [0, 0, 8], [0, 0, 12]]}}, 2: {"x": {"hc": REACTOR_HC}},
		3: {"x": {"hc": [[0, 0.5, 8]]}}, 6: {"x": {"fb": [[1, -1, 0, "o"]]}}})
	_scene()
	var ghosts: Node3D = load("res://scripts/world/ghosts.gd").new()
	ghosts.world = _world
	_view.add_child(ghosts)
	for c in _world.chunks:
		ghosts._dirty[c] = true
	var wagons := Wagons.new()
	root.add_child(wagons)
	var arms: Node3D = load("res://scripts/world/wagon_arms.gd").new()
	arms.world = _world
	arms.movers = wagons
	_view.add_child(arms)
	var wagon := MeshInstance3D.new()
	var Models: Script = load("res://scripts/world/model_library.gd")
	await _settle()
	wagon.mesh = Models.mesh_for("fluid-wagon")
	wagon.transform = Transform3D(Basis(Vector3.UP, -PI / 2.0), Vector3(43, 0, 26))
	_view.add_child(wagon)
	for part in Models.parts_for("fluid-wagon"):
		var mi := MeshInstance3D.new()
		mi.mesh = part.mesh
		wagon.add_child(mi)
	await _settle()
	var ok := true
	for name: String in VIEWS:
		var v: Array = VIEWS[name]
		_cam.fov = v[2]
		_cam.look_at_from_position(v[0], v[1])
		for i in 8:
			await process_frame
			RenderingServer.force_draw(false)
		var img := _view.get_texture().get_image()
		ok = img != null and img.save_png(_dir.path_join("%s-%s.png" % [name, _name])) == OK and ok
	print("building_shots: ", "PASS" if ok else "FAIL")
	ghosts.free()
	arms.free()
	_world.queue_free()
	await process_frame
	load("res://scripts/world/job_pool.gd").quit()
	TestEnv.clean()
	quit(0 if ok else 1)


## Until no ground or model waits, and a while more for what is drawn late.
func _settle() -> void:
	var until := Time.get_ticks_msec() + 20000
	var calm := 0
	while calm < 90 and Time.get_ticks_msec() < until:
		await process_frame
		RenderingServer.force_draw(false)
		var busy: bool = not _world._terrain_jobs.is_empty() or not _world._dirty.is_empty() or not _world._waiting_gfx.is_empty()
		for c in _world.chunks:
			busy = busy or _world.chunks[c].waiting_models
		calm = 0 if busy else calm + 1
	print("settled: calm ", calm)
