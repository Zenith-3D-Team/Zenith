extends Node
## --dh-invalidate-wait (lod_cache.gd invalidate_region): a `lodr` message's region invalidation must not
## wait for the cache's running write job on the main thread (seen: a 3.0 s `lodr` handler on a first join,
## the job writing the regions just received). A write job standing in for a slow one (a worker-pool task
## sleeping) is running while a region whose file exists is invalidated:
## - default: returns at once, the region's books cleared (loaded, revision), its file still there until the
##   job is done, then removed by _write_done (poll_write / wait_write);
## - `invalidate_waits`: blocks until the job is done and removes the file at once, as before.
## Also: a surface switch writes every region not yet on disk without waiting, and the chunks held stay under
## `memory_limit` over a long walk (distant_horizon.gd drops them with the cache's), all read back from disk.

const LodCache := preload("res://scripts/world/lod_cache.gd")
const LodData := preload("res://scripts/world/lod_data.gd")
const TestEnv := preload("res://tests/test_env.gd")
const DistantHorizon := preload("res://scripts/world/distant_horizon.gd")

var passes := 0
var fails := 0


func check(cond: bool, msg: String) -> void:
	if cond:
		passes += 1
	else:
		fails += 1
		print("FAIL: %s" % msg)


func _ready() -> void:
	_run.call_deferred()


func _slow_job() -> void:
	OS.delay_msec(400)


func _chunk(cx: int, cy: int, res: int, rv := 1) -> LodData.LodChunk:
	@warning_ignore("integer_division")
	var cells := (32 / res) * (32 / res)
	return LodData.LodChunk.from_msg({"cx": cx, "cy": cy, "res": res, "rv": rv, "tl": [1, cells], "el": [0, 0, cells]})


func _held(cache: Object, cx: int, cy: int) -> bool:
	cache.load_region_sync(LodCache.region_of(cx, cy).x, LodCache.region_of(cx, cy).y)
	return cache.get_chunk(cx, cy) != null


func _test_switch(base: String) -> void:
	var cache := LodCache.new()
	cache.configure("switch", 1, 7, base)
	# Region 9 is on disk with one chunk; a second comes while it is not read.
	cache.put_chunk(_chunk(9 * 16, 0, 16), 1)
	cache.flush_dirty()
	cache.clear_memory()
	cache.put_chunk(_chunk(9 * 16 + 1, 0, 16), 1)
	cache.wait_reads()
	cache._loaded.erase(Vector2i(9, 0))
	cache._regions[Vector2i(9, 0)].erase(Vector2i(9 * 16, 0))
	for rx in 8:
		cache.put_chunk(_chunk(rx * 16, 0, 16), 1)
	cache._write_task = WorkerThreadPool.add_task(_slow_job, false, "lod_cache_memory_slow")
	var t0 := Time.get_ticks_msec()
	cache.configure("switch", 2, 7, base)
	var took := Time.get_ticks_msec() - t0
	check(took < 300, "a surface switch waited %d ms for the write job" % took)
	# Back before it is written: not read half, and not taken for absent.
	cache.configure("switch", 1, 7, base)
	cache.request_region(0, 0)
	check(not cache.is_region_loaded(0, 0), "a region still to be written is taken as read")
	cache.wait_write()
	var lost := 0
	for rx in 8:
		lost += int(not _held(cache, rx * 16, 0))
	check(lost == 0, "%d of 8 unwritten regions lost on a surface switch" % lost)
	check(_held(cache, 9 * 16, 0) and _held(cache, 9 * 16 + 1, 0), "a region not read in: its file's chunks and the new one are both kept")
	cache.wait_reads()
	cache.wait_write()


func _test_walk(base: String) -> void:
	const ROWS := 16
	const LENGTH := 2000
	const LIMIT := 3 * 1024 * 1024
	var dh := DistantHorizon.new()
	dh.enabled = true
	dh.radius_chunks = 24
	var cache := LodCache.new()
	cache.configure("walk", 1, 7, base)
	cache.set("memory_limit", LIMIT)
	dh._cache = cache
	dh._cache_configured = true
	dh._charted_known = true
	for cy in ROWS:
		dh._charted_rows[cy] = PackedInt32Array([0, LENGTH])
	var before := int(Performance.get_monitor(Performance.MEMORY_STATIC))
	var most := 0
	var most_held := 0
	var counted := 0
	for x in LENGTH:
		for cy in ROWS:
			dh.set_chunk(_chunk(x, cy, 4))
		if x % 8 == 7:
			cache.flush_dirty()  # (stands for the sliced flushes of the seconds these steps take)
			if dh.has_method("_trim_memory"):
				dh.call("_trim_memory", Vector2i(x, ROWS / 2))
			if cache.has_method("memory_bytes"):
				counted = int(cache.call("memory_bytes"))
				most = maxi(most, counted)
			most_held = maxi(most_held, dh._mem_chunks.size())
	var grew := int(Performance.get_monitor(Performance.MEMORY_STATIC)) - before
	print("walk of %d chunks (%d taken in): most counted %d KB, most held %d, engine memory grew %d KB; %d bytes a chunk counted at res 4" % [
		LENGTH, LENGTH * ROWS, most >> 10, most_held, grew >> 10, counted / maxi(1, dh._mem_chunks.size())])
	check(most_held <= 4000, "%d chunks held at once: it grows with the walk" % most_held)
	check(most > 0 and most <= LIMIT, "counted bytes %d, limit %d" % [most, LIMIT])

	# Back over the whole way: everything comes from the disk, nothing is asked from the game.
	var asked := 0
	var missing := 0
	var looked := 0
	for x in range(LENGTH - 8, -1, -40):
		var st := DistantHorizon.SectionState.new()
		st.sec_chunks = 4
		st.sx = x / 4
		st.sy = 1
		st.key = Vector3i(0, st.sx, st.sy)
		st.cell_tiles = 4.0
		var bucket := [[true, false, 0, 4, 0.0, st]]
		for pass_n in 2:
			st.complete = false
			st.needs_missing_scan = true
			st.next_sub_msec = 0
			st.scan_row = 0
			dh._requested_chunks.clear()
			dh._in_flight.clear()
			dh._scan_resume.clear()
			dh.sub_scan_budget_usec = 1000000000
			asked += (dh._collect_want_batch(bucket, false, -1, 1000000 + x)[1] as Array).size()
			cache.wait_reads()
		for cy in range(4, 8):
			looked += 1
			missing += int(not dh._mem_chunks.has(Vector2i(st.sx * 4, cy)))
		if dh.has_method("_trim_memory"):
			dh.call("_trim_memory", Vector2i(x, ROWS / 2))
	check(asked == 0, "%d chunks on disk were asked from the game again" % asked)
	check(missing == 0 and looked > 100, "%d of %d chunks not read back" % [missing, looked])
	dh.free()


func _run() -> void:
	TestEnv.isolate("lod_cache_invalidate_test")
	var was: bool = LodCache.invalidate_waits
	var was_slice: bool = LodCache.cache_slice

	# 1. Legacy mode (--dh-cache-slice=off): exact old behaviour for both invalidate_waits values
	LodCache.cache_slice = false
	for waits in [false, true]:
		LodCache.invalidate_waits = waits
		var cache = LodCache.new()
		cache.configure("invalidate-test", 1, 12345, "user://lod-cache-invalidate-test")
		var abs_dir := ProjectSettings.globalize_path(cache._surface_dir)
		DirAccess.make_dir_recursive_absolute(abs_dir)
		var path := ProjectSettings.globalize_path(cache._region_path(3, -2))
		var f := FileAccess.open(path, FileAccess.WRITE)
		f.store_string("stale region file")
		f.close()
		check(FileAccess.file_exists(path), "the region's file written (waits %s)" % str(waits))
		cache._write_task = WorkerThreadPool.add_task(_slow_job, false, "lod_cache_invalidate_test")
		var t0 := Time.get_ticks_msec()
		cache.invalidate_region(3, -2, 7)
		var took := Time.get_ticks_msec() - t0
		check(bool(cache.is_region_loaded(3, -2)) and int(cache._region_revs.get(Vector2i(3, -2), -1)) == 7, "the region's books cleared and its revision set (waits %s)" % str(waits))
		if waits:
			check(took >= 300, "waited for the write job, as before (%d ms)" % took)
			check(not FileAccess.file_exists(path), "the file removed at once after the wait")
			check(cache._write_task < 0 and cache._invalidated_pending.is_empty(), "nothing deferred")
		else:
			check(took < 150, "returned without waiting for the write job (%d ms)" % took)
			check(FileAccess.file_exists(path) and cache._invalidated_pending.has(Vector2i(3, -2)), "the file's removal deferred until the job is done")
			cache.poll_write()
			check(FileAccess.file_exists(path) and cache._write_task >= 0, "the job still running: the file stays")
			cache.wait_write()
			check(not FileAccess.file_exists(path) and cache._invalidated_pending.is_empty() and cache._write_task < 0, "the job done: the file removed, nothing pending")
		# Without a job running the file goes at once, either way.
		f = FileAccess.open(path, FileAccess.WRITE)
		f.store_string("stale again")
		f.close()
		cache.invalidate_region(3, -2, 8)
		check(not FileAccess.file_exists(path), "no job running: the file removed at once (waits %s)" % str(waits))
		DirAccess.remove_absolute(abs_dir)

	# 2. Sliced mode (--dh-cache-slice=on, default): async worker deletes + capped flush_dirty_async
	LodCache.cache_slice = true
	LodCache.invalidate_waits = false
	var sc = LodCache.new()
	sc.configure("slice-test", 1, 12345, "user://lod-cache-slice-test")
	var s_dir := ProjectSettings.globalize_path(sc._surface_dir)
	DirAccess.make_dir_recursive_absolute(s_dir)
	var s_path := ProjectSettings.globalize_path(sc._region_path(3, -2))
	var sf := FileAccess.open(s_path, FileAccess.WRITE)
	sf.store_string("stale sliced region")
	sf.close()
	sc._write_task = WorkerThreadPool.add_task(_slow_job, false, "lod_cache_slice_slow")
	var st0 := Time.get_ticks_msec()
	sc.invalidate_region(3, -2, 11)
	var stook := Time.get_ticks_msec() - st0
	check(stook < 150, "cache_slice=on: invalidate_region returns without waiting (%d ms)" % stook)
	check(sc._pending_deletes.has(Vector2i(3, -2)) and FileAccess.file_exists(s_path), "cache_slice=on: delete queued while write runs")
	sc.wait_write()
	check(not FileAccess.file_exists(s_path) and sc._pending_deletes.is_empty() and sc._write_task < 0,
		"cache_slice=on: wait_write drains serial worker delete")
	# No job running: invalidate_region dispatches worker delete, wait_write completes it
	sf = FileAccess.open(s_path, FileAccess.WRITE)
	sf.store_string("stale sliced 2")
	sf.close()
	sc.invalidate_region(3, -2, 12)
	sc.wait_write()
	check(not FileAccess.file_exists(s_path) and sc._pending_deletes.is_empty(),
		"cache_slice=on: idle invalidate_region deletes via worker")
	# Re-writing a chunk at >= new_rev cancels a pending delete for that region
	sf = FileAccess.open(s_path, FileAccess.WRITE)
	sf.store_string("stale sliced 3")
	sf.close()
	sc._write_task = WorkerThreadPool.add_task(_slow_job, false, "lod_cache_slice_slow2")
	sc.invalidate_region(3, -2, 15)
	check(sc._pending_deletes.has(Vector2i(3, -2)), "cache_slice=on: pending delete queued before put_chunk")
	var fresh := LodData.LodChunk.from_msg({"cx": 3 * LodCache.REGION, "cy": -2 * LodCache.REGION, "res": 32, "rv": 15, "tl": [1, 1], "el": [0, 0, 1]})
	sc.put_chunk(fresh, 15)
	check(not sc._pending_deletes.has(Vector2i(3, -2)), "cache_slice=on: put_chunk cancels pending delete for rewritten region")
	sc.wait_write()
	# Capped flush_dirty_async: 5 dirty regions flush <= FLUSH_SLICE_REGIONS per call; flush_dirty drains all
	sc.clear_memory()
	for rx in 5:
		var ch := LodData.LodChunk.from_msg({"cx": rx * LodCache.REGION, "cy": 0, "res": 32, "rv": 1, "tl": [1, 1], "el": [0, 0, 1]})
		sc._loaded[Vector2i(rx, 0)] = true
		sc.put_chunk(ch, 1)
	check(sc._dirty.size() == 5, "cache_slice=on: 5 dirty regions queued")
	sc.flush_dirty_async()
	check(sc._dirty.size() >= 3 and sc._dirty.size() <= 4 and bool(sc.has_pending_flush()),
		"cache_slice=on: flush_dirty_async caps to 1-2 regions (%d remaining)" % sc._dirty.size())
	sc.wait_write()
	var flushed_rest: int = sc.flush_dirty()
	check(flushed_rest >= 3 and sc._dirty.is_empty() and not bool(sc.has_pending_flush()),
		"cache_slice=on: flush_dirty drains all remaining dirty regions (%d written)" % flushed_rest)
	for rx in 5:
		var rp := ProjectSettings.globalize_path(sc._region_path(rx, 0))
		check(FileAccess.file_exists(rp), "cache_slice=on: region %d written to disk" % rx)
		DirAccess.remove_absolute(rp)
	if FileAccess.file_exists(s_path):
		DirAccess.remove_absolute(s_path)
	DirAccess.remove_absolute(s_dir)

	var base := "user://lod-cache-memory-test"
	_test_switch(base)
	_test_walk(base)
	LodCache.invalidate_waits = was
	LodCache.cache_slice = was_slice
	TestEnv.clean()
	await get_tree().process_frame
	print("lod_cache_invalidate_test: %d passed, %d failed" % [passes, fails])
	print("FAILS: %d" % fails)
	get_tree().quit(1 if fails > 0 else 0)
