extends SceneTree
## Perf audit S2: model file sizes read on a worker (--model-size-cache), the job pool's pump bounded
## (--pump-budget), model levels made a few at a time (--lods-make-slice).
## Run headless:
##   godot --headless --audio-driver Dummy --path client -s res://tests/pa_s2_test.gd
## Prints "PA S2 FAILS: 0" when all pass; quits with 1 otherwise.

const ModelPacks := preload("res://scripts/world/model_packs.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const ModelLods := preload("res://scripts/world/model_lods.gd")
const JobPool := preload("res://scripts/world/job_pool.gd")
const TestEnv := preload("res://tests/test_env.gd")

var _fails := 0


func _check(cond: bool, what: String) -> void:
	if not cond:
		_fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	TestEnv.isolate("pa_s2_test")
	_run.call_deferred()


func _run() -> void:
	_sizes()
	_pump()
	_levels()
	print("PA S2 FAILS: ", _fails)
	quit(1 if _fails > 0 else 0)


func _load_at(path: String) -> Object:
	var l: Object = ModelLibrary.Load.new()
	l.path = path
	return l


func _sizes() -> void:
	var dir := OS.get_user_data_dir().path_join("pa_s2")
	DirAccess.make_dir_recursive_absolute(dir)
	var paths: Array = []
	for i in 200:
		var p := dir.path_join("m%d.glb" % i)
		var f := FileAccess.open(p, FileAccess.WRITE)
		f.store_buffer(PackedByteArray([1, 2, 3, 4]) if i % 2 == 0 else PackedByteArray([1, 2, 3, 4, 5, 6]))
		f.close()
		paths.append(p)
	# on: the main thread never opens the file; unmeasured counts as 0 until the worker has it
	ModelPacks.size_cache_on = true
	ModelPacks._sizes.clear()
	ModelPacks.unmeasured_bytes = 1000
	_check(_load_at(paths[0]).file_bytes() == 1000, "unmeasured size counts as a share of the bound, no open")
	_check(ModelPacks._want_sizes.has(paths[0]), "a miss is wanted by the next size job")
	ModelPacks._read_sizes(paths)
	_check(ModelPacks.cached_size(paths[1]) == 6, "worker's size cached")
	_check(_load_at(paths[0]).file_bytes() == 4, "file_bytes from the cache")
	var t0 := Time.get_ticks_usec()
	for p: String in paths:
		_load_at(p).file_bytes()
	var on_us := Time.get_ticks_usec() - t0
	# off: as before, the file is opened here
	ModelPacks.size_cache_on = false
	ModelPacks._sizes.clear()
	_check(_load_at(paths[1]).file_bytes() == 6, "off: size from the file")
	t0 = Time.get_ticks_usec()
	for p: String in paths:
		_load_at(p).file_bytes()
	var off_us := Time.get_ticks_usec() - t0
	print("file_bytes main thread, 200 files (headless, warm disk): cache on ", on_us, " us, off ", off_us, " us")
	ModelPacks.size_cache_on = true
	# a worker job through the pool
	ModelPacks._sizes.clear()
	var id := JobPool.submit(ModelPacks._read_sizes.bind(paths), JobPool.FAR, "t")
	JobPool.finish(id)
	_check(ModelPacks.cached_size(paths[199]) == 6, "worker job filled the cache")


func _pump() -> void:
	_check(JobPool.pump_budget == 500, "pump budget defaults to 500 us")
	if not JobPool.native():
		return
	# 20,000 finished jobs waiting: a 1 us budget handles a few and leaves the rest, an unbounded pump all
	var ids: Array = []
	for i in 20000:
		ids.append(JobPool.submit(func() -> void: pass, JobPool.FAR, "t"))
	while JobPool.pending() > 0 and not JobPool.is_done(ids[-1]):
		OS.delay_usec(1000)
	OS.delay_msec(50)
	var first := JobPool.pump(1).size()
	var rest := JobPool.pump(0).size()
	_check(first < 20000 and first + rest == 20000, "pump(1 us) leaves jobs for the next pump (%d + %d)" % [first, rest])
	for id: int in ids:
		JobPool.release(id)


func _mesh() -> ArrayMesh:
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3(0, 0, 0), Vector3(1, 0, 0), Vector3(0, 1, 0)])
	arrays[Mesh.ARRAY_NORMAL] = PackedVector3Array([Vector3.BACK, Vector3.BACK, Vector3.BACK])
	arrays[Mesh.ARRAY_INDEX] = PackedInt32Array([0, 1, 2])
	var m := ArrayMesh.new()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return m


func _levels() -> void:
	var made: Array = []
	for k in 5:
		var a := []
		a.resize(Mesh.ARRAY_MAX)
		a[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3(0, 0, 0), Vector3(1, 0, 0), Vector3(0, 1, 0)])
		a[Mesh.ARRAY_NORMAL] = PackedVector3Array([Vector3.BACK, Vector3.BACK, Vector3.BACK])
		a[Mesh.ARRAY_INDEX] = PackedInt32Array([0, 1, 2])
		made.append([float(k), [a], 0.5])
	var sync_mesh := _mesh()
	ModelLods.make_slice = false
	ModelLods._make_levels(sync_mesh, made)
	var want: Array = ModelLods._levels[sync_mesh]
	var sliced := _mesh()
	ModelLods.make_slice = true
	var gen: int = ModelLods.level_generation
	ModelLods._make_levels(sliced, made)
	_check(not ModelLods._levels.has(sliced), "sliced: nothing made in the call")
	_check(ModelLods.busy(), "sliced: busy while pending")
	var pumps := 0
	while ModelLods.busy() and pumps < 50:
		ModelLods.finish_usec = 1
		ModelLods._pump_levels()
		pumps += 1
	var got: Array = ModelLods._levels.get(sliced, [])
	_check(got.size() == want.size() and got.size() == 5, "sliced: same number of levels")
	_check(pumps > 1, "sliced: took several pumps")
	_check(ModelLods.level_generation == gen + 1, "sliced: generation bumped once")
	for i in mini(got.size(), want.size()):
		_check(float(got[i][1]) == float(want[i][1]) and (got[i][0] as ArrayMesh).get_surface_count() == 1, "level %d equal" % i)
	ModelLods.finish_usec = 2000
