extends Node
## --dh-invalidate-wait (lod_cache.gd invalidate_region): a `lodr` message's region invalidation must not
## wait for the cache's running write job on the main thread (seen: a 3.0 s `lodr` handler on a first join,
## the job writing the regions just received). A write job standing in for a slow one (a worker-pool task
## sleeping) is running while a region whose file exists is invalidated:
## - default: returns at once, the region's books cleared (loaded, revision), its file still there until the
##   job is done, then removed by _write_done (poll_write / wait_write);
## - `invalidate_waits`: blocks until the job is done and removes the file at once, as before.

const LodCache := preload("res://scripts/world/lod_cache.gd")
const LodData := preload("res://scripts/world/lod_data.gd")
const TestEnv := preload("res://tests/test_env.gd")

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

	LodCache.invalidate_waits = was
	LodCache.cache_slice = was_slice
	TestEnv.clean()
	await get_tree().process_frame
	print("lod_cache_invalidate_test: %d passed, %d failed" % [passes, fails])
	print("FAILS: %d" % fails)
	get_tree().quit(1 if fails > 0 else 0)
