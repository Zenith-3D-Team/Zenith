extends SceneTree
## How often ground and horizon cells are made as chunks arrive one by one (world.gd _ground_keys, _kept_serves and
## far_around; distant_horizon.gd bake_world_chunk): once each where there is no shore, on dry land and on open water,
## and at most once more by a shore, when the last neighbour is there. Before, every arrival had all its far neighbours
## made again, also in a desert. And: which tile's change reaches the chunk next door, and that the four switches for
## the old shore hold near and far.
##   godot --headless --audio-driver Dummy --path client --log-file <abs>/godot.log -s res://tests/far_shore_jobs_test.gd

const TestWatchdog := preload("res://tests/test_watchdog.gd")
const TestEnv := preload("res://tests/test_env.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const ChunkView := preload("res://scripts/world/chunk_view.gd")
const TerrainMesher := preload("res://scripts/world/terrain_mesher.gd")
const DistantHorizon := preload("res://scripts/world/distant_horizon.gd")
const JobPool := preload("res://scripts/world/job_pool.gd")
const Switches := preload("res://scripts/switches.gd")

const SIZE := 32
const GRASS := 0
const WATER := 1
const PAVING := 2
const REACH := 3  # chunks from the middle of the field

var WorldMirror: GDScript = null  # needs the autoloads, which come after this script
var fails := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	WorldMirror = load("res://scripts/world/world.gd")
	TestWatchdog.watch(self)
	TestEnv.isolate("far-shore-jobs-test")
	_run.call_deferred()


func _run() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_has_method(&"TerrainMesherNative", &"kinds_in"):
		print("FAIL: TerrainMesherNative.kinds_in not loaded")
		quit(1)
		return
	var was := TerrainMesher.shore_fill
	TerrainMesher.shore_fill = true
	var field := (2 * REACH + 1) * (2 * REACH + 1)
	var land := func(_x: int, _z: int) -> int: return GRASS
	var sea := func(_x: int, _z: int) -> int: return WATER
	var coast := func(_x: int, z: int) -> int: return GRASS if z < 14 else WATER
	for case: Array in [["a field of grass", land], ["open water", sea]]:
		var made := _arrive(case[1])
		check(made == Vector2i(field, field), "%s: each of %d chunks' far ground and horizon cells once (%s)" % [case[0], field, made])
	var by_shore := _arrive(coast)
	var row := 2 * REACH + 1
	# The shore runs through one row of chunks; on the land the row before it stands beside water.
	check(by_shore.x > field and by_shore.x <= field + 2 * row, "a coast: far ground once more by the shore only (%d of %d)" % [by_shore.x, field])
	check(by_shore.y > field and by_shore.y <= field + row, "and horizon cells once more on it only (%d of %d)" % [by_shore.y, field])
	TerrainMesher.shore_fill = false
	check(_arrive(coast) == Vector2i(field, field), "--shore-line=old: once each, as before")
	TerrainMesher.shore_fill = true
	_test_reach()
	await _test_horizon_keeps()
	TerrainMesher.shore_fill = was
	_test_switches()
	JobPool.quit()
	TestEnv.clean()
	print("FAR SHORE JOBS FAILS: %d" % fails)
	quit(1 if fails > 0 else 0)


func _tiles(world: Callable, c: Vector2i) -> PackedInt32Array:
	var ids := PackedInt32Array()
	ids.resize(SIZE * SIZE)
	for z in SIZE:
		for x in SIZE:
			ids[z * SIZE + x] = world.call(c.x * SIZE + x, c.y * SIZE + z)
	return ids


func _world() -> Node3D:
	var w : Node3D = WorldMirror.new()
	w.protos.tile_is_water = PackedByteArray([0, 1, 0])
	return w


func _arrives(w: Node3D, c: Vector2i, ids: PackedInt32Array) -> void:
	var cv := ChunkView.new()
	cv.coord = c
	cv.set_tiles(ids)
	w.chunks[c] = cv


func _drop(w: Node3D) -> void:
	for cv: ChunkView in w.chunks.values():
		cv.free()
	w.chunks.clear()
	w.free()


## A field of chunks from the middle outwards, each drawing itself and those round it as world.gd does (all of them
## far): how many meshes were made, and how many times the horizon was asked for cells it didn't have.
func _arrive(world: Callable) -> Vector2i:
	var w := _world()
	var dh := DistantHorizon.new()
	dh.enabled = true
	dh.radius_chunks = 64
	var cache := {}
	var made := 0
	var order: Array[Vector2i] = []
	for z in range(-REACH, REACH + 1):
		for x in range(-REACH, REACH + 1):
			order.append(Vector2i(x, z))
	order.sort_custom(func(a: Vector2i, b: Vector2i) -> bool: return [a.length_squared(), a.x, a.y] < [b.length_squared(), b.x, b.y])
	for c in order:
		_arrives(w, c, _tiles(world, c))
		for d: Vector2i in [Vector2i.ZERO] + Array(TerrainMesher.NEIGHBOURS):
			var n: Vector2i = c + d
			if not w.chunks.has(n):
				continue
			var job := TerrainMesher.new()
			job.coord = n
			job.tile_ids = w.chunks[n].tile_ids
			for dz in range(-1, 2):
				for dx in range(-1, 2):
					var at := n + Vector2i(dx, dz)
					job.around.append(w.chunks[at].tile_ids if w.chunks.has(at) else PackedInt32Array())
			job.kind_of = w.protos.tile_is_water
			job.textured = true
			job.coarse = true
			var keys: PackedInt64Array = WorldMirror._ground_keys(job)
			if not WorldMirror._kept_serves(cache.get(n, []), keys[0], keys[1], job.around):
				made += 1
				cache[n] = [keys[1], null, null, keys[0]]
			dh.bake_world_chunk(n.x, n.y, 1, job.tile_ids, {}, w.protos, w.far_around(n))
	var asked := dh.bakes_asked
	dh.finish_all()
	dh.free()
	_drop(w)
	return Vector2i(made, asked)


## Whether a tile laid at `at` in the middle chunk has the one to the west drawn again.
func _reaches(at: Vector2i, id: int, before: int) -> bool:
	var w := _world()
	var world := func(_x: int, _z: int) -> int: return before
	_arrives(w, Vector2i.ZERO, _tiles(world, Vector2i.ZERO))
	_arrives(w, Vector2i(-1, 0), _tiles(world, Vector2i(-1, 0)))
	w._dirty_terrain.clear()
	w._on_tiles([at.x, at.y, id])
	var out: bool = w._dirty_terrain.has(Vector2i(-1, 0))
	check(w._dirty_terrain.has(Vector2i.ZERO), "its own chunk is drawn again")
	_drop(w)
	return out


func _test_reach() -> void:
	check(_reaches(Vector2i(0, 16), PAVING, GRASS), "the first row reaches the chunk next door")
	check(_reaches(Vector2i(1, 16), PAVING, GRASS), "the second too: its ground lies over the water there")
	check(not _reaches(Vector2i(2, 16), PAVING, GRASS), "paving on the third doesn't")
	check(_reaches(Vector2i(2, 16), GRASS, WATER), "landfill on the third does: a strip may show next door")
	check(not _reaches(Vector2i(3, 16), GRASS, WATER), "on the fourth not")
	check(not _reaches(Vector2i(16, 16), GRASS, WATER), "nor in the middle")


## A strip on the line between two chunks is in the horizon's cells once both are there, stays when the other goes,
## and cells that come out the same are not written again.
func _test_horizon_keeps() -> void:
	var world := func(_x: int, z: int) -> int: return GRASS if z in [31, 32] else WATER
	var w := _world()
	for z in range(-1, 2):
		for x in range(-1, 2):
			_arrives(w, Vector2i(x, z), _tiles(world, Vector2i(x, z)))
	var dh := DistantHorizon.new()
	dh.enabled = true
	dh.radius_chunks = 64
	dh.quality = "medium"
	root.add_child(dh)
	dh.configure("far-shore-jobs", 1, null)
	dh.ensure_palette_and_cache(w.protos, {})
	var cam := Camera3D.new()
	cam.position = Vector3(0.0, 200.0, 0.0)
	root.add_child(cam)
	var c := Vector2i.ZERO
	var own: PackedInt32Array = w.chunks[c].tile_ids
	dh.bake_world_chunk(0, 0, 1, own, {}, w.protos, w.far_around(c))
	await _settle(dh, cam)
	var first: Object = dh._mem_chunks.get(c)
	check(first != null and (first.get("tiles") as PackedInt32Array).count(GRASS) == 8, "the strip is in the cells")
	dh._baked_sig.erase(c)
	dh.bake_world_chunk(0, 0, 1, own, {}, w.protos, w.far_around(c))
	await _settle(dh, cam)
	check(first != null and dh._mem_chunks.get(c) == first, "the same cells again are not written")
	# The chunks to the south go, and something is built: the cells are made again, without what is gone.
	for x in range(-1, 2):
		(w.chunks[Vector2i(x, 1)] as ChunkView).free()
		w.chunks.erase(Vector2i(x, 1))
	var asked := dh.bakes_asked
	dh.bake_world_chunk(0, 0, 1, own, {}, w.protos, w.far_around(c))
	check(dh.bakes_asked == asked, "a neighbour that goes asks for nothing")
	dh.bake_world_chunk(0, 0, 2, own, {}, w.protos, w.far_around(c))
	await _settle(dh, cam)
	var last: Object = dh._mem_chunks.get(c)
	check(dh.bakes_asked == asked + 1 and last != null and int(last.get("rev")) == 2 and (last.get("tiles") as PackedInt32Array).count(GRASS) == 8,
		"and the strip stays when the chunk beside it has gone")
	dh.finish_all()
	dh.free()
	cam.free()
	_drop(w)


func _settle(dh: DistantHorizon, cam: Camera3D) -> void:
	for i in 200:
		dh.update(cam, Color.WHITE, 0.016, false)
		if dh._bake_jobs.is_empty() and dh._bake_queue.is_empty():
			return
		await process_frame
		OS.delay_msec(5)
	check(false, "the horizon's bakes end")


func _test_switches() -> void:
	var args := Switches.args().duplicate()
	Switches.set_test_args(PackedStringArray())
	check(TerrainMesher.shore_wanted(), "the shore in the water tiles is the default")
	for flag: String in ["--shore-line=old", "--shore-corners=old", "--shore-bank=old", "--terrain-opt=old"]:
		Switches.set_test_args(PackedStringArray([flag]))
		check(not TerrainMesher.shore_wanted(), flag + " keeps the old shore, near and far")
	Switches.set_test_args(args)
