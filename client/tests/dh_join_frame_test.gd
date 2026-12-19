extends SceneTree
## --dh-prune-async (dh-join-frame): the Distant Horizon cache's disk cap (LodCache.prune_disk) at the join ran on
## the main thread and opened every .zlod file of every save for its size (3,493 files: 16.7 s in one frame on a
## PC with a virus scanner, main_dh's whole 3.5 s on the owner's). Now a worker does it and the main thread only
## applies the removed files.
## Checks: the main thread's time to start it with 3,000 files (async well under the scan), the same files
## removed and the same regions forgotten both ways (over the cap), nothing removed under it, one at a time.
## Run: godot --headless --audio-driver Dummy --path client --log-file <abs> --script res://tests/dh_join_frame_test.gd

const LodCache := preload("res://scripts/world/lod_cache.gd")
const LodData := preload("res://scripts/world/lod_data.gd")
const SafeDelete := preload("res://scripts/safe_delete.gd")
const TestEnv := preload("res://tests/test_env.gd")

const FILES := 3000

var fails := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _init() -> void:
	TestEnv.isolate("dh-join-frame-test")
	call_deferred("_run")


## A cache folder: `FILES` small region files over 60 other saves' folders, plus this save's surface with one old region
## (written first, a second before the rest) and one newer one. Returns the base dir (user://).
func _make(tag: String) -> Dictionary:
	var base := "user://lod-join-" + tag
	var abs_base := ProjectSettings.globalize_path(base)
	var old_path := abs_base.path_join("save-a").path_join("s0").path_join("r_0_0.zlod")
	DirAccess.make_dir_recursive_absolute(old_path.get_base_dir())
	var f := FileAccess.open(old_path, FileAccess.WRITE)
	f.store_buffer(PackedByteArray([1, 2, 3, 4, 5, 6, 7, 8]))
	f.close()
	OS.delay_msec(1100)
	var payload := PackedByteArray()
	payload.resize(64)
	for i in FILES:
		var dir := abs_base.path_join("other-%d" % (i % 60)).path_join("s%d" % (i % 3))
		if i < 60 * 3:
			DirAccess.make_dir_recursive_absolute(dir)
		var g := FileAccess.open(dir.path_join("r_%d_%d.zlod" % [i, i % 7]), FileAccess.WRITE)
		g.store_buffer(payload)
		g.close()
	var new_path := abs_base.path_join("save-a").path_join("s0").path_join("r_1_0.zlod")
	var h := FileAccess.open(new_path, FileAccess.WRITE)
	h.store_buffer(payload)
	h.close()
	return {"base": base, "old": old_path, "new": new_path, "total": FILES * 64 + 8 + 64}


func _cache(base: String) -> LodCache:
	var c := LodCache.new()
	c.configure("save-a", 0, 555, base)
	c._loaded[Vector2i(0, 0)] = true
	c._loaded[Vector2i(1, 0)] = true
	return c


func _rm(base: String) -> void:
	SafeDelete.remove_tree(ProjectSettings.globalize_path(base))


func _run() -> void:
	var a := _make("sync")
	var b := _make("async")
	# Over the cap by the old region only: it goes, nothing else, and its region is forgotten.
	var cap := int(a["total"]) - 8
	var ca := _cache(a["base"])
	var t0 := Time.get_ticks_usec()
	var freed := ca.prune_disk(cap)
	var sync_us := Time.get_ticks_usec() - t0
	check(freed == 8, "sync prune freed the old region (%d)" % freed)
	check(not FileAccess.file_exists(a["old"]) and FileAccess.file_exists(a["new"]), "sync prune kept the newer one")
	check(not ca._loaded.has(Vector2i(0, 0)) and ca._loaded.has(Vector2i(1, 0)), "sync prune forgot only the removed region")

	var cb := _cache(b["base"])
	t0 = Time.get_ticks_usec()
	cb.prune_disk_start(cap)
	var start_us := Time.get_ticks_usec() - t0
	check(cb._prune_task >= 0, "async prune started on a worker")
	cb.prune_disk_start(cap)  # one at a time
	var guard := Time.get_ticks_msec() + 60000
	while cb._prune_task >= 0 and Time.get_ticks_msec() < guard:
		cb.poll_write()
		OS.delay_msec(2)
	check(cb._prune_task < 0, "async prune finished")
	check(not FileAccess.file_exists(b["old"]) and FileAccess.file_exists(b["new"]), "async prune removed the same file")
	check(not cb._loaded.has(Vector2i(0, 0)) and cb._loaded.has(Vector2i(1, 0)), "async prune forgot the same region")

	# Under the cap: nothing removed, either way.
	var cc := _cache(b["base"])
	cc.prune_disk_start(1 << 30)
	cc.wait_prune()
	check(FileAccess.file_exists(b["new"]) and cc._loaded.has(Vector2i(1, 0)), "under the cap nothing is removed")

	print("dh_join_frame: %d files, main thread: sync prune %.1f ms, async start %.2f ms" % [FILES, sync_us / 1000.0, start_us / 1000.0])
	check(start_us * 4 < sync_us or start_us < 2000, "starting the prune costs the main thread far less than doing it")
	_rm(a["base"])
	_rm(b["base"])
	print("dh_join_frame_test: %s" % ("PASS" if fails == 0 else "%d FAILED" % fails))
	quit(1 if fails > 0 else 0)
