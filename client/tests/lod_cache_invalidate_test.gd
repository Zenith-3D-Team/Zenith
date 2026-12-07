extends Node
## --dh-invalidate-wait (lod_cache.gd invalidate_region): a `lodr` message's region invalidation must not
## wait for the cache's running write job on the main thread (seen: a 3.0 s `lodr` handler on a first join,
## the job writing the regions just received). A write job standing in for a slow one (a worker-pool task
## sleeping) is running while a region whose file exists is invalidated:
## - default: returns at once, the region's books cleared (loaded, revision), its file still there until the
##   job is done, then removed by _write_done (poll_write / wait_write);
## - `invalidate_waits`: blocks until the job is done and removes the file at once, as before.

const LodCache := preload("res://scripts/world/lod_cache.gd")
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
	LodCache.invalidate_waits = was
	TestEnv.clean()
	await get_tree().process_frame
	print("lod_cache_invalidate_test: %d passed, %d failed" % [passes, fails])
	print("FAILS: %d" % fails)
	get_tree().quit(1 if fails > 0 else 0)
