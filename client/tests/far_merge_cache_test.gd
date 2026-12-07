extends SceneTree
## Far chunks' merged meshes kept (walk-stutter task 8, --far-merge-cache, far_merge_cache.gd), on the mock's
## busy base (`fixtures/far_gather_busy.jsonl`, as far_gather_job_test.gd):
##  1. every chunk merged once; near and far again unchanged: the same meshes put in with no gather or merge;
##  2. a chunk counted as changed with nothing in it changed: gathered, the same merge found in memory;
##  3. a real change (a record gone): merged afresh, a different mesh; pack choices and the quality preset
##     changing let every kept mesh go;
##  4. the LRU: count and byte caps, oldest first;
##  5. disk: files written, the memory emptied, every chunk read back with no merge, the files' arrays byte-equal
##     to the fresh merges' arrays and the meshes' surfaces equal; a corrupt and a truncated file dropped and those
##     chunks merged afresh; the merges a pass and the main thread's ms, before (off) and after.
##   godot --headless --audio-driver Dummy --path client --log-file <abs-log> -s res://tests/far_merge_cache_test.gd

const ChunkView := preload("res://scripts/world/chunk_view.gd")
const FarChunks := preload("res://scripts/world/far_chunks.gd")
const FarMergeCache := preload("res://scripts/world/far_merge_cache.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const ModelLods := preload("res://scripts/world/model_lods.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const JobPool := preload("res://scripts/world/job_pool.gd")

const DIR := "user://far-merge-cache-test"
var _fails := 0
var _checks := 0


func _initialize() -> void:
	call_deferred("_run")


func check(ok: bool, what: String) -> void:
	_checks += 1
	print(("ok   " if ok else "FAIL ") + what)
	if not ok:
		_fails += 1


func _run() -> void:
	NativeLibrary.ensure()
	_lru()
	var msgs: Array = []
	var f := FileAccess.open("res://tests/fixtures/far_gather_busy.jsonl", FileAccess.READ)
	while f != null and not f.eof_reached():
		var line := f.get_line()
		if line.is_empty():
			continue
		var m: Variant = JSON.parse_string(line)
		if m is Dictionary:
			msgs.append(m)
	var host := Node3D.new()
	root.add_child(host)
	var w: Node3D = load("res://scripts/world/world.gd").new()
	host.add_child(w)
	w.set_process(false)
	var far: FarChunks = w.far_chunks
	far.set_process(false)
	for m: Dictionary in msgs:
		if str(m.get("t", "")) == "chunk":
			w._spawn_chunk(Vector2i(int(m.get("cx", 0)), int(m.get("cy", 0))), [])
	for m: Dictionary in msgs:
		w.handle(m)
	var cvs: Array = []
	for c: Vector2i in w.chunks:
		if not (w.chunks[c] as ChunkView).entities.is_empty():
			cvs.append(w.chunks[c])
	cvs.sort_custom(func(a: ChunkView, b: ChunkView) -> bool: return a.coord.y < b.coord.y or (a.coord.y == b.coord.y and a.coord.x < b.coord.x))
	var until := Time.get_ticks_msec() + 30000
	while Time.get_ticks_msec() < until:
		ModelLibrary.poll()
		var waiting := false
		for cv: ChunkView in cvs:
			await cv.collect_entities(w.protos, w.working, 0, false)
			waiting = waiting or cv.waiting_models or cv.belt_waiting
			var ws := FarChunks.State.new()
			for rec in cv.entities.values():
				far._gather(cv, ws, rec)
			waiting = waiting or ws.incomplete
		if not waiting:
			break
		await process_frame
	for cv: ChunkView in cvs:
		await _build(w, cv)
	var n := cvs.size()
	check(n >= 10, "busy base loaded (%d chunks)" % n)

	# Before: --far-merge-cache=off, two passes.
	FarMergeCache.mode = "off"
	var off_ms := 0.0
	for _p in 2:
		var r: Array = await _pass(w, far, cvs, true)
		off_ms += float(r[1])
	var off_merges := far.merges_done
	check(off_merges == 2 * n, "off: every pass merges every chunk (%d)" % off_merges)

	# 1. Memory: a pass merges, near and far again puts the same meshes in.
	FarMergeCache.mode = "memory"
	far.cache.clear()
	far.merges_done = 0
	var r1: Array = await _pass(w, far, cvs, true)
	var meshes := {}
	for cv: ChunkView in cvs:
		meshes[cv.coord] = cv.far.node.mesh if cv.far.node != null else null
	check(far.merges_done == n and far.cache.size() == n, "memory: first pass merges and keeps every chunk (%d, %d kept)" % [far.merges_done, far.cache.size()])
	var r2: Array = await _pass(w, far, cvs, true)
	var same := 0
	for cv: ChunkView in cvs:
		if cv.far.node != null and cv.far.node.mesh == meshes[cv.coord]:
			same += 1
	check(far.merges_done == n and far.fast_hits == n and same == n,
		"memory: near and far again, no merge, the kept meshes (%d merges, %d fast, %d same)" % [far.merges_done, far.fast_hits, same])
	print("pass ms (main thread): off %.2f a pass; memory first %.2f, again %.2f" % [off_ms / 2.0, float(r1[1]), float(r2[1])])

	# 2. Counted as changed, nothing in it changed: gathered, the same merge in memory.
	var c0: ChunkView = cvs[0]
	c0.content_rev += 1
	await _build(w, c0)  # (built again for it, as world.gd does: its lists made again, the same)
	await _pass(w, far, [c0], true)
	check(far.mem_hits == 1 and far.merges_done == n and c0.far.node.mesh == meshes[c0.coord],
		"an unchanged chunk counted as changed: gathered, its merge found in memory (%d mem, %d merges)" % [far.mem_hits, far.merges_done])

	# 3. A real change: a mergeable record gone, merged afresh.
	var c1: ChunkView = cvs[1]
	var gone := ""
	for key in c1.entities:
		var rec = c1.entities[key]
		var pr = w.protos.entity(rec.proto_id)
		if pr != null and not FarChunks._kept_type(pr.type):
			gone = str(key)
			w._remove(key)
			break
	await _build(w, c1)
	var before := far.merges_done
	await _pass(w, far, [c1], true)
	check(gone != "" and far.merges_done == before + 1 and c1.far.node.mesh != meshes[c1.coord],
		"a chunk changed (record %s gone): merged afresh, a new mesh" % gone)
	var kept := far.cache.size()
	ModelLibrary.layout_generation += 1  # (pack choices: ModelLibrary.choices_changed)
	await _pass(w, far, [c0], true)
	check(kept > 1 and far.cache.size() == 1 and far.merges_done == before + 2,
		"pack choices changed: every kept mesh let go, merged afresh (%d -> %d kept)" % [kept, far.cache.size()])
	var q := ModelLods.quality_name
	ModelLods.quality_name = "low" if q != "low" else "high"
	await _pass(w, far, [c0], true)
	check(far.cache.size() == 1 and far.merges_done == before + 3, "quality preset changed: kept meshes let go, merged afresh")
	ModelLods.quality_name = q

	# 5. Disk.
	FarMergeCache.mode = "disk"
	_wipe(DIR)
	far.cache.clear()
	far.cache.configure("far-test", 1, 0x1234, DIR)
	far.cache.finish_all()
	far.cache.remember_writes = true
	for cv: ChunkView in cvs:
		cv.far.kept_key = ""
	far.merges_done = 0
	await _pass(w, far, cvs, true)
	far.cache.finish_all()
	var fresh := _surfaces(cvs)
	check(far.merges_done == n and far.cache.written.size() == n, "disk: every chunk merged and written (%d writes)" % far.cache.written.size())
	var files_equal := 0
	for cv: ChunkView in cvs:
		var key: String = cv.far.kept_key
		var a := FarMergeCache.Codec.read_arrays(far.cache.path_for(cv.coord, key), key)
		if not a.is_empty() and var_to_bytes(a) == var_to_bytes(far.cache.written[cv.coord]):
			files_equal += 1
	check(files_equal == n, "disk: each file's arrays byte-equal to its fresh merge's (%d of %d)" % [files_equal, n])
	# A new session: a configure lists the folder; memory empty; a corrupt and a truncated file.
	var bad_a: ChunkView = cvs[2]
	var bad_b: ChunkView = cvs[3]
	_spoil(far.cache.path_for(bad_a.coord, bad_a.far.kept_key), false)
	_spoil(far.cache.path_for(bad_b.coord, bad_b.far.kept_key), true)
	far.cache.configure("", -1, 0)
	far.cache.configure("far-test", 1, 0x1234, DIR)
	far.cache.finish_all()
	far.cache.clear()
	for cv: ChunkView in cvs:
		cv.far.kept_key = ""
	far.merges_done = 0
	far.disk_hits = 0
	var rd: Array = await _pass(w, far, cvs, true)
	far.cache.finish_all()
	var back := _surfaces(cvs)
	check(far.disk_hits == n - 2 and far.merges_done == 2 and far.cache.disk_bad == 2,
		"disk: read back with no merge, the 2 spoilt files merged afresh (%d read, %d merged, %d bad)" % [far.disk_hits, far.merges_done, far.cache.disk_bad])
	check(back == fresh, "disk: meshes read back equal the fresh merges' surfaces")
	print("pass ms (main thread): from disk %.2f" % float(rd[1]))
	_wipe(DIR)
	print("far_merge_cache_test: %d checks, %d failed" % [_checks, _fails])
	print("FAR_MERGE_CACHE_TEST %s" % ("PASS" if _fails == 0 else "FAIL"))
	host.queue_free()
	await process_frame
	quit(0 if _fails == 0 else 1)


## A full build of the chunk with its lists kept (chunk_view.gd DrawLists), as world.gd's for a change.
func _build(w, cv: ChunkView) -> void:
	cv.draw_rev += 1
	await cv.collect_entities(w.protos, w.working, 0, false)
	var job: ChunkView.ChunkPrepJob = cv._prep_pending
	cv._prep_pending = null
	if job != null:
		job.run()
		await cv.apply_prepared(job, w.working, null, null, 0)
	w._dirty.clear()
	w._dirty_live.clear()


## The chunks near (merged meshes dropped) then far and asked, run until each is put in: [installed, main ms].
func _pass(w, far: FarChunks, cvs: Array, near_first: bool) -> Array:
	var keep_cap := FarChunks.installs_per_frame
	FarChunks.installs_per_frame = 0
	for cv: ChunkView in cvs:
		var s: FarChunks.State = cv.far
		if near_first and s.node != null:
			FarChunks._drop_merged(s)
		s.far = true
		s.covers = false
		s.full = true
		s.phase = FarChunks.IDLE
		FarChunks.ask(cv)
	var spent := 0
	var parts := [0, 0, 0]
	var frames := 0
	var done := 0
	var until := Time.get_ticks_msec() + 60000
	while Time.get_ticks_msec() < until:
		var t0 := Time.get_ticks_usec()
		far._collect()
		var t1 := Time.get_ticks_usec()
		far._poll_bakes()
		far._start_merges()
		var t2 := Time.get_ticks_usec()
		far._install()
		var t3 := Time.get_ticks_usec()
		spent += t3 - t0
		parts[0] += t1 - t0
		parts[1] += t2 - t1
		parts[2] += t3 - t2
		frames += 1
		JobPool.pump(0)
		done = 0
		for cv: ChunkView in cvs:
			if cv.far.phase == FarChunks.IDLE and cv.far.covers:
				done += 1
		if done == cvs.size():
			break
		await process_frame
	FarChunks.installs_per_frame = keep_cap
	print("  pass over %d chunks: %d frames; main ms collect %.2f, bakes+merges started %.2f, installs %.2f" % [cvs.size(), frames,
		parts[0] / 1000.0, parts[1] / 1000.0, parts[2] / 1000.0])
	w._dirty.clear()
	w._dirty_live.clear()
	return [done, spent / 1000.0]


static func _surfaces(cvs: Array) -> Array:
	var out: Array = []
	for cv: ChunkView in cvs:
		var mesh: ArrayMesh = cv.far.node.mesh if cv.far.node != null else null
		var surfaces: Array = []
		if mesh != null:
			for i in mesh.get_surface_count():
				surfaces.append(var_to_bytes(mesh.surface_get_arrays(i)))
		out.append([cv.coord, surfaces])
	return out


## A file spoilt: garbage (`truncate` false) or its compressed stream cut in half.
static func _spoil(path: String, truncate: bool) -> void:
	var data := FileAccess.get_file_as_bytes(path)
	var f := FileAccess.open(path, FileAccess.WRITE)
	if truncate:
		f.store_buffer(data.slice(0, data.size() / 2))
	else:
		var junk := data.duplicate()
		for i in range(32, junk.size(), 7):
			junk[i] = (junk[i] + 101) & 255
		f.store_buffer(junk)
	f.close()


static func _wipe(dir_path: String) -> void:
	var abs_dir := ProjectSettings.globalize_path(dir_path)
	var d := DirAccess.open(abs_dir)
	if d == null:
		return
	for sub in d.get_directories():
		var sd := DirAccess.open(abs_dir.path_join(sub))
		for sub2 in sd.get_directories():
			var p := abs_dir.path_join(sub).path_join(sub2)
			for file in DirAccess.get_files_at(p):
				DirAccess.remove_absolute(p.path_join(file))
			DirAccess.remove_absolute(p)
		DirAccess.remove_absolute(abs_dir.path_join(sub))


## 4: the LRU's caps, oldest first.
func _lru() -> void:
	var c := FarMergeCache.new()
	var keep := [FarMergeCache.max_count, FarMergeCache.max_bytes]
	FarMergeCache.max_count = 3
	FarMergeCache.max_bytes = 1000
	for k in ["a", "b", "c", "d"]:
		var e := FarMergeCache.Entry.new()
		e.key = k
		e.bytes = 100
		c.put(e)
	check(c.size() == 3 and not c.has("a") and c.has("d") and c.evicted == 1, "LRU count cap: the oldest let go")
	c.take("b")  # b the newest now
	var big := FarMergeCache.Entry.new()
	big.key = "e"
	big.bytes = 750
	c.put(big)
	check(c.has("b") and c.has("e") and c.has("d") and not c.has("c") and c.bytes <= 1000,
		"LRU byte cap: oldest first, a used one kept (%d bytes)" % c.bytes)
	FarMergeCache.max_count = keep[0]
	FarMergeCache.max_bytes = keep[1]
