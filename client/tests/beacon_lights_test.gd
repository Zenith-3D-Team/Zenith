extends Node3D
## Headless checks of beacons' lights in their modules' colours (beacon_lights.gd).

const WorldMirror := preload("res://scripts/world/world.gd")
const ChunkView := preload("res://scripts/world/chunk_view.gd")
const BeaconLights := preload("res://scripts/world/beacon_lights.gd")
const ModelPacks := preload("res://scripts/world/model_packs.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const ModGraphics := preload("res://scripts/world/mod_graphics.gd")
const FrameBudget := preload("res://scripts/world/frame_budget.gd")
const TestEnv := preload("res://tests/test_env.gd")

const BEACON := 61
const CHEST := 62
const CHUNK := Vector2i.ZERO
const MIXED_TIERS := (2 << 8) | (1 << 12) | (2 << 16) | (3 << 18)
const SPEED := Color("63f9ff")
const EFFICIENCY := Color("5eff5e")

var passes := 0
var fails := 0


## A remote view that has not seen the ground.
class Fog extends Node:
	var on := false

	func hiding() -> bool:
		return on

	func seen(_at: Vector2) -> bool:
		return false


func check(cond: bool, msg: String) -> void:
	if cond:
		passes += 1
	else:
		fails += 1
		print("FAIL: %s" % msg)


func _ready() -> void:
	_run.call_deferred()


func _run() -> void:
	TestEnv.isolate("beacon_lights")
	var looks_was: Dictionary = ModGraphics.looks
	ModelPacks.configure("", ["builtin:placeholders"], [])
	ModelPacks.wait()
	_test_lights()
	ModGraphics.looks = looks_was
	TestEnv.clean()
	await get_tree().process_frame
	print("beacon_lights_test: %d passed, %d failed" % [passes, fails])
	get_tree().quit(1 if fails > 0 else 0)


## The colours shown, by the beacons' places from west to east (4 tiles apart); null for a dark one.
func _shown(lights: BeaconLights, n: int) -> Array:
	var out: Array = []
	out.resize(n)
	var glows: PackedFloat32Array = (lights.halos if BeaconLights.enabled else lights.drawn).get(CHUNK, PackedFloat32Array())
	var stride := 16 if BeaconLights.enabled else 20
	for i in glows.size() / stride:
		out[roundi(glows[i * stride + 3] / 4.0) - 1] = Color(glows[i * stride + 12], glows[i * stride + 13], glows[i * stride + 14])
	return out


func _same(got: Array, want: Array) -> bool:
	for i in want.size():
		if (got[i] == null) != (want[i] == null) or got[i] != null \
				and not (got[i] as Color).is_equal_approx((want[i] as Color).srgb_to_linear()):
			return false
	return got.size() == want.size()


## A frame of its own for the shared slice of time (the engine's own frames count for nothing here).
func _step(node: Node, delta: float) -> void:
	FrameBudget.test_next_frame()
	node.call(&"_process", delta)


func _insert(lights: BeaconLights, tier: int, at: Vector3, paint: Color, lamp: Color, power: bool) -> bool:
	var rows: PackedFloat32Array = lights.modules[tier - 1].get(CHUNK, PackedFloat32Array())
	for i in range(0, rows.size(), 20):
		if not Vector3(rows[i + 3], rows[i + 7], rows[i + 11]).is_equal_approx(at):
			continue
		var box := Color(rows[i + 12], rows[i + 13], rows[i + 14])
		var bulb := Color(rows[i + 16], rows[i + 17], rows[i + 18])
		return box.is_equal_approx(paint.srgb_to_linear()) and bulb.is_equal_approx(lamp.srgb_to_linear()) \
			and (rows[i + 19] > 0.5) == power
	return false


func _test_inserts(lights: BeaconLights) -> void:
	check(lights._layers.size() == 3, "all three named meshes load")
	check(_insert(lights, 2, Vector3(11.5, 0.24, 4.657), Color("70b6ff"), SPEED, true),
		"slot one carries the blue housing and cyan bulbs of a speed module 2")
	check(_insert(lights, 3, Vector3(12.59375, 0.21, 3.638), Color("00ff00"), EFFICIENCY, true),
		"slot two has its own paint, lamps and tier, with no tier bits in its colour")
	check(_insert(lights, 1, Vector3(3.5, 0.24, 4.657), Color("70b6ff"), SPEED, true),
		"missing tier bits use tier one")
	check(_insert(lights, 1, Vector3(20.59375, 0.21, 3.638), Color("70b6ff"), SPEED, false),
		"the case stays on an unpowered beacon, the lamps have no power")
	var rows: Array[PackedFloat32Array] = [PackedFloat32Array(), PackedFloat32Array(), PackedFloat32Array()]
	lights._add_modules(rows, MIXED_TIERS, "dir:no-sockets", Transform3D.IDENTITY)
	check(rows[0].is_empty() and rows[1].is_empty() and rows[2].is_empty(), "no sockets on an unknown pack")
	lights._add_modules(rows, MIXED_TIERS, "builtin:fue5", Transform3D.IDENTITY)
	check(rows[1].size() == 20 and rows[2].size() == 20 and is_equal_approx(rows[1][3], -0.665)
		and is_equal_approx(rows[2][3], 0.665) and is_equal_approx(rows[1][7], 0.492)
		and rows[1][1] < 0.0 and rows[2][1] > 0.0,
		"FUE5 boards tilt in opposite directions")
	var at := Transform3D(Basis(Vector3.UP, PI/2.0), Vector3.ZERO)
	lights._add_modules(rows, 2 << 8, "builtin:placeholders", at)
	check(rows[0].size() == 20 and is_equal_approx(rows[0][3], 0.657) and is_equal_approx(rows[0][11], 0.5),
		"one installed, turned with its building")


## The rows of the glows in the world's order: [x, y, z, colour].
func _glow_rows(lights: BeaconLights) -> Array:
	var rows: PackedFloat32Array = lights.halos.get(CHUNK, PackedFloat32Array())
	var out: Array = []
	for i in range(0, rows.size(), 16):
		out.append([rows[i + 3], rows[i + 7], rows[i + 11], Color(rows[i + 12], rows[i + 13], rows[i + 14], rows[i + 15])])
	return out


## A pack without a measured mast keeps the glow alone, standing over its lamp; with one, the glow goes up the mast near by.
func _test_glow_only(lights: BeaconLights) -> void:
	var rows := _glow_rows(lights)
	check(rows.size() > 0 and rows.all(func(r: Array) -> bool: return is_equal_approx(r[1], 2.34) and r[3].a == 1.0),
		"a measured pack: the glow stands where main's did and may go up the mast")
	for id: String in ["dir:some-pack", "builtin:vasillo"]:
		check(not BeaconLights.FIT.has(id), "%s has no measured mast" % id)
	var fits: Dictionary = BeaconLights.FIT
	check(fits.keys() == ["builtin:placeholders", "builtin:fue5"], "the measured masts")
	# Somebody's own folder of models with a beacon in it (here a copy of the placeholder).
	var dir := OS.get_user_data_dir().path_join("models")
	DirAccess.make_dir_recursive_absolute(dir.path_join("mine"))
	DirAccess.copy_absolute(ProjectSettings.globalize_path("res://assets/models/packs/placeholders/beacon.glb"),
		dir.path_join("mine/beacon.glb"))
	ModelPacks.configure(dir, ["dir:mine", "builtin:placeholders"], [])
	ModelPacks.wait()
	ModelLibrary.choices_changed([], "*")
	_step(lights, 1.0)
	var pack := ModelLibrary.drawing_pack("beacon", "beacon", {}, 0)
	rows = _glow_rows(lights)
	check(str(pack.get("id", "")) == "dir:mine" and rows.size() > 0 and not lights._glows.visible
		and lights.drawn.is_empty() and rows.all(func(r: Array) -> bool: return is_equal_approx(r[1], 2.34) and r[3].a == 0.0),
		"no measured mast (pack %s): the steady glow and no electricity" % [pack.get("id", "")])
	ModelPacks.configure("", ["builtin:fue5"], [])
	ModelPacks.wait()
	ModelLibrary.choices_changed([], "*")
	_step(lights, 1.0)
	rows = _glow_rows(lights)
	check(rows.size() > 0 and is_equal_approx(rows[0][1], 1.7) and lights._glows.visible, "FUE5: its own glow height, with electricity")
	ModelPacks.configure("", ["builtin:placeholders"], [])
	ModelPacks.wait()
	ModelLibrary.choices_changed([], "*")
	_step(lights, 1.0)


## Further off than the electricity shows, only the glows are sent to be drawn.
func _test_far(lights: BeaconLights) -> void:
	var camera := Camera3D.new()
	add_child(camera)
	camera.position = Vector3(16.0, 12.0, 4.0)
	camera.current = true
	lights._look_in = 0.0
	_step(lights, 0.01)
	check(lights._glows.visible and lights._halos.visible and not _no_inserts(lights), "near: electricity, glow and modules")
	camera.position = Vector3(16.0, 90.0, 4.0)
	lights._look_in = 0.0
	_step(lights, 0.01)
	check(not lights._glows.visible and lights._halos.visible and _no_inserts(lights), "far: the glow alone")
	camera.position = Vector3(16.0, 12.0, 4.0)
	lights._look_in = 0.0
	_step(lights, 0.01)
	check(lights._glows.visible and not _no_inserts(lights), "and near again")
	camera.free()


## Every radius in the table clears the pack's own .glb (within 0.05 of its height) and stands off it by 0.05 at most.
func _test_fit() -> void:
	for id: String in BeaconLights.FIT:
		var fit: Array = BeaconLights.FIT[id]
		check(fit.size() == 36, "%s: a radius every 0.05 from 0.75 to 2.5" % id)
		var path := "res://assets/models/packs/%s/beacon.glb" % id.trim_prefix("builtin:")
		var faces := _faces(path)
		check(faces.size() > 0, "%s reads" % path)
		var worst_poke := 0.0
		var worst_off := 0.0
		for k in fit.size():
			var mast := 0.0
			for j in range(-5, 6):
				mast = maxf(mast, _slice(faces, 0.75 + 0.05 * k + 0.01 * j))
			worst_poke = maxf(worst_poke, mast - float(fit[k]))
			worst_off = maxf(worst_off, float(fit[k]) - mast)
		check(worst_poke <= 0.0, "%s: the sleeve encloses the mast (into it by %.3f)" % [id, worst_poke])
		check(worst_off <= 0.05, "%s: no further than 0.05 off it (%.3f)" % [id, worst_off])


func _faces(path: String) -> PackedVector3Array:
	var state := GLTFState.new()
	var doc := GLTFDocument.new()
	var out := PackedVector3Array()
	if doc.append_from_file(path, state) != OK:
		return out
	var scene := doc.generate_scene(state)
	for node: Node in scene.find_children("*", "ImporterMeshInstance3D", true, false):
		var mi := node as ImporterMeshInstance3D
		for s in mi.mesh.get_surface_count():
			var arrays := mi.mesh.get_surface_arrays(s)
			var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
			for i: int in arrays[Mesh.ARRAY_INDEX]:
				out.append(mi.transform * verts[i])
	for node: Node in scene.find_children("*", "MeshInstance3D", true, false):
		var mi := node as MeshInstance3D
		for v in mi.mesh.get_faces():
			out.append(mi.transform * v)
	scene.free()
	return out


## The furthest point of the model from its middle at a height, within 0.7 (further is not the mast: legs, boxes).
func _slice(faces: PackedVector3Array, h: float) -> float:
	var best := 0.0
	for i in range(0, faces.size(), 3):
		for e: Array in [[0, 1], [1, 2], [2, 0]]:
			var a := faces[i + e[0]]
			var b := faces[i + e[1]]
			if (a.y - h) * (b.y - h) <= 0.0 and a.y != b.y:
				var p := a.lerp(b, (h - a.y) / (b.y - a.y))
				var r := Vector2(p.x, p.z).length()
				if r < 0.7:
					best = maxf(best, r)
	return best


func _no_inserts(lights: BeaconLights) -> bool:
	for layer: MultiMeshInstance3D in lights._layers.values():
		if layer.visible:
			return false
	return true


func _test_legacy(world: WorldMirror) -> void:
	var was := BeaconLights.enabled
	BeaconLights.enabled = false
	var legacy := BeaconLights.new()
	legacy.world = world
	add_child(legacy)
	world.working[700] = 1
	_step(legacy, 1.0)
	check(_same(_shown(legacy, 7), [Color("76d7f9"), null, null, null, null, null, null]),
		"tint off retains the cyan bands with an older bridge")
	world.machine_state[701] = 15  # no modules: the old clip stood still unless `st` said working
	legacy._dirty[CHUNK] = false
	_step(legacy, 1.0)
	check(_same(_shown(legacy, 7), [Color("76d7f9"), null, null, null, null, null, null]),
		"tint off follows st, not mst")
	world.machine_state.clear()
	world.working.erase(700)
	_step(legacy, 1.0)
	check(legacy.drawn.is_empty() and legacy._layers.is_empty() and legacy._halos == null, "legacy bands stop; no inserts, no glow")
	legacy.free()
	BeaconLights.enabled = was


func _test_lights() -> void:
	ModGraphics.looks = {"bt": {"speed-module": ["70b6ffff", "63f9ffff", null, null], "speed-module-2": ["70b6ffff", "63f9ffff", null, null],
		"efficiency-module": ["00ff00ff", "5eff5eff", null, null], "plain-module": ["112233ff", null, null, null],
		"dark-module": ["112233ff", "000000ff", null, null]},
		"bn": {"beacon": "ff0000ff"}}
	var world := WorldMirror.new()
	add_child(world)
	world.set_process(false)
	world.protos.add_entities([[BEACON, "beacon", "beacon", -1.5, -1.5, 1.5, 1.5, 120, 120, 120, 3, 3],
		[CHEST, "iron-chest", "container", -0.5, -0.5, 0.5, 0.5, 120, 120, 120, 1, 1]])
	world.chunks[CHUNK] = ChunkView.new()
	var fog := Fog.new()
	add_child(fog)
	var lights := BeaconLights.new()
	lights.world = world
	lights.fog = fog
	add_child(lights)
	check(BeaconLights.enabled, "on by default (and the library can list a chunk's beacons)")
	for i in 7:
		world._add([700 + i, BEACON, (i + 1) * 4 * 256, 4 * 256, 0, {}])
	world._add([720, CHEST, 30 * 256, 4 * 256, 0, {}])
	world.entities_changed.emit(CHUNK)
	_step(lights, 1.0)
	check(int(FrameBudget.used.get(&"effects", 0)) > 0, "chunks are read in the effects' slice of the frame")
	check(_same(_shown(lights, 7), [null, null, null, null, null, null, null]) and not lights._glows.visible and not lights._halos.visible,
		"nothing said of them (an older bridge): none lit")

	_test_legacy(world)

	# Efficiency is the first colour and speed the second (modules by name, one place for the same colour).
	world.handle({"t": "mst", "k": 1, "r": 1, "l": [700, 256 * 34, 701, 256 * 17, 702, MIXED_TIERS, 703, 15, 704, 6 + 256 * 34,
		705, 7 + 256 * 2, 706, 256 * 15]})
	_step(lights, 0.01)
	var mixed := Color((SPEED.r + EFFICIENCY.r) / 2.0, (SPEED.g + EFFICIENCY.g) / 2.0, (SPEED.b + EFFICIENCY.b) / 2.0)
	var got := _shown(lights, 7)
	check(_same(got, [SPEED, EFFICIENCY, mixed, Color.RED, null, SPEED, Color.WHITE]),
		"speed, efficiency, both, none, without power, low power, a module without a colour: %s" % [got])
	check(lights._halos.visible and lights._halos.multimesh.instance_count == 6, "a glow each: %d" % lights._halos.multimesh.instance_count)
	check(lights._glows.visible and lights._glows.multimesh.instance_count == 6, "and electricity on a measured mast")

	_test_inserts(lights)
	world.handle({"t": "mst", "k": 1, "r": 2, "l": [700, 6 + 256 * 34, 704, 256 * 17, 702, 256 * 18]})
	_step(lights, 0.01)
	got = _shown(lights, 7)
	check(_same(got, [null, EFFICIENCY, mixed, Color.RED, EFFICIENCY, SPEED, Color.WHITE]), "a change shows at once: %s" % [got])

	check(not lights.modules[1].has(CHUNK) and not lights.modules[2].has(CHUNK),
		"changing only tier bits removes the old instances")
	check(_insert(lights, 1, Vector3(3.5, 0.24, 4.657), Color("70b6ff"), SPEED, false),
		"power loss darkens the insert on the same update")

	fog.on = true
	_step(lights, 1.0)
	check(not lights._glows.visible and not lights._halos.visible and _no_inserts(lights), "the remote view hides every layer")
	lights.reset()
	world.entities_changed.emit(CHUNK)
	lights._look_in = 0.0
	_step(lights, 0.01)
	check(not lights.halos.is_empty() and not lights._halos.visible, "nor in one that comes meanwhile, not for a moment")
	fog.on = false
	_step(lights, 1.0)
	check(lights._halos.visible and not _no_inserts(lights), "and back")

	# The pack changed in a running game: the seats of the one drawn now, and back.
	ModelPacks.configure("", ["builtin:fue5"], [])
	ModelPacks.wait()
	ModelLibrary.choices_changed([], "*")
	_step(lights, 1.0)
	check(_insert(lights, 1, Vector3(3.335, 0.492, 4.665), Color("70b6ff"), SPEED, false)
		and not _insert(lights, 1, Vector3(3.5, 0.24, 4.657), Color("70b6ff"), SPEED, false), "another pack, its own seats")
	ModelPacks.configure("", ["builtin:placeholders"], [])
	ModelPacks.wait()
	ModelLibrary.choices_changed([], "*")
	_step(lights, 1.0)
	check(_insert(lights, 1, Vector3(3.5, 0.24, 4.657), Color("70b6ff"), SPEED, false), "and back")
	_test_glow_only(lights)
	_test_far(lights)
	_test_fit()
	# Frozen: dark, the cases stay.
	world.handle({"t": "mst", "k": 1, "r": 2, "l": [701, 9 + 256 * 1]})
	_step(lights, 0.01)
	check(_shown(lights, 7)[1] == null and _insert(lights, 1, Vector3(7.5, 0.24, 4.657), Color("00ff00"), EFFICIENCY, false),
		"a frozen beacon: dark, its module still in it")

	world.handle({"t": "mst", "k": 1, "r": 3, "l": []})
	_step(lights, 0.01)
	check(lights.drawn.is_empty() and lights.halos.is_empty() and not lights._halos.visible and _no_inserts(lights), "all forgotten")
	world.handle({"t": "mst", "k": 1, "r": 4, "l": [700, 6 | (2 << 8)]})
	_step(lights, 0.01)
	check(lights.drawn.is_empty() and not _no_inserts(lights), "only an unpowered module in the chunk")
	fog.on = true
	_step(lights, 1.0)
	check(_no_inserts(lights), "fog hides the unpowered module too")
	fog.on = false
	_step(lights, 1.0)
	check(not _no_inserts(lights), "the module returns even with no discharge")
	world.handle({"t": "mst", "k": 1, "r": 5, "l": [700, 256 * 34]})
	_step(lights, 0.01)
	check(not lights.drawn.is_empty(), "said again: lit again")
	# Every frame is full with other work: each waiting chunk still has its turn.
	for i in 5:
		lights._dirty[Vector2i(50 + i, 0)] = true
	var frames := 0
	while not lights._dirty.is_empty() and frames < 200:
		FrameBudget.test_next_frame()
		FrameBudget.grant(&"build")
		FrameBudget.spent(&"build", 20000, 50)
		lights._process(0.0)
		frames += 1
	check(lights._dirty.is_empty(), "with every frame full all are read in the end: %d frames" % frames)
	FrameBudget.spent(&"build", 0, 0)
	world.chunks.erase(CHUNK)
	world.entities_changed.emit(CHUNK)
	_step(lights, 0.01)
	check(lights.drawn.is_empty() and lights._where.is_empty() and _no_inserts(lights), "a chunk gone takes them with it")
	lights.queue_free()
	fog.queue_free()
	world.queue_free()
