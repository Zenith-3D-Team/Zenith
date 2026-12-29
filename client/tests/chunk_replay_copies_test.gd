extends SceneTree
## --belt-replay-chunks (chunk_disk_cache.gd): a replay's client reads the chunk copies of its recording, whatever copy of the same chunk
## another run left where it keeps its own, and writes neither. (The whole client on a recording: tools/replay_same.py --only plain,left.)
##
## And a chunk late by the wall clock is asked for again in play only: a replayed client wants its chunks at another pace than the recorded
## one did, so that it did so 86 times for one that came 240 s later. One whose copy the recording lacks is still asked for (world.gd _on_same).
##
## Run: godot --headless --audio-driver Dummy --path client --log-file <abs> -s res://tests/chunk_replay_copies_test.gd

const ChunkDiskCache := preload("res://scripts/world/chunk_disk_cache.gd")
const SafeDelete := preload("res://scripts/safe_delete.gd")

const HASH := 4711
const OLD := 4  # (the copy version of the recordings made with 0.3.3)

var _fails := 0


func _initialize() -> void:
	call_deferred("_run")


func check(ok: bool, msg: String) -> void:
	if not ok:
		_fails += 1
		printerr("FAIL: " + msg)


func _tiles(id: int) -> PackedInt32Array:
	var t := PackedInt32Array()
	t.resize(1024)
	t.fill(id)
	return t


## Copies of chunk (0, 0) whose tiles are all `id`, in `dir`.
func _lay(dir: String, id: int) -> void:
	var c := ChunkDiskCache.new()
	c.configure("save", 1, HASH, dir)
	c.put_chunk(0, 0, 5, 0, _tiles(id), PackedInt32Array(), PackedInt32Array(), "")
	check(c.flush_sync() == 1, "one region written to %s" % dir)
	c.wait_all()


## The tile id a client finds for chunk (0, 0), -1 without a copy; read at once or as in play, in the background.
func _found(dir: String, waiting: bool) -> int:
	var c := ChunkDiskCache.new()
	c.configure("save", 1, HASH, dir)
	var got := {}
	if waiting:
		c.request_chunk(0, 0)
		for _i in 500:
			c.poll(0.0)
			if c.has_region_loaded(0, 0):
				break
			OS.delay_msec(10)
		got = c.get_loaded_chunk(0, 0)
	else:
		got = c.get_chunk_sync(0, 0)
	c.put_chunk(0, 0, 6, 0, _tiles(99), PackedInt32Array(), PackedInt32Array(), "")
	c.flush_sync()
	c.wait_all()
	return -1 if got.is_empty() else int((got["tiles"] as PackedInt32Array)[0])


func _late_chunk() -> void:
	var bridge: Node = get_root().get_node("Bridge")
	var world: Node = (load("res://scripts/world/world.gd") as GDScript).new()
	var cv: Node = (load("res://scripts/world/chunk_view.gd") as GDScript).new()
	cv.set("created_msec", Time.get_ticks_msec() - 60000)
	(world.get("chunks") as Dictionary)[Vector2i(-6, -5)] = cv
	for replay: bool in [false, true]:
		bridge.set("replay_on", replay)
		bridge.set("_pending_resync", 0)
		world.call("_watch_for_missing", 3.5)
		check(int(bridge.get("_pending_resync")) == (0 if replay else 1), "a chunk late by the clock is asked for again in play only (replay: %s)" % replay)
	var sent: Array = []
	bridge.set("capture", sent)
	world.call("_on_same", {"cx": -6, "cy": -5, "rs": 1, "same": 5})
	check(sent.size() == 1 and str(sent[0]).contains("resync"), "a replay asks for a chunk whose copy the recording lacks")
	# Its copy is there, but no background job has read it yet.
	var dir := OS.get_temp_dir().path_join("zenith-replay-late-%d" % OS.get_process_id())
	_lay(dir, 7)
	for replay: bool in [false, true]:
		bridge.set("replay_on", replay)
		sent.clear()
		(world.get("_cache") as Dictionary).clear()
		var disk := ChunkDiskCache.new()
		disk.configure("save", 1, HASH, dir)
		world.set("_disk_cache", disk)
		world.set("surface_index", 1)
		world.call("_on_same", {"cx": 0, "cy": 0, "rs": 1, "same": 5})
		check(sent.is_empty() == replay, "a replay ahead of its background reads takes the copy at once (replay: %s): %s" % [replay, sent])
	SafeDelete.remove_tree(dir)
	bridge.set("capture", null)
	bridge.set("_pending_resync", 0)
	bridge.set("replay_on", false)
	cv.free()
	world.free()


func _run() -> void:
	var root := OS.get_temp_dir().path_join("zenith-replay-copies-%d" % OS.get_process_id())
	var user := root.path_join("chunk-cache")
	_lay(root.path_join("made"), 7)
	_lay(user, 3)
	# The recording's: the same copy, of an older version and another build's names.
	var from := root.path_join("made/save/s1/r_0_0.zchk")
	var rec := root.path_join("recording/s1/r_0_0.zchk")
	DirAccess.make_dir_recursive_absolute(rec.get_base_dir())
	var f := FileAccess.open_compressed(from, FileAccess.READ, FileAccess.COMPRESSION_ZSTD)
	var bytes := f.get_buffer(f.get_length())
	f.close()
	bytes.encode_u16(4, OLD)
	bytes.encode_s64(14, HASH + 1)
	f = FileAccess.open_compressed(rec, FileAccess.WRITE, FileAccess.COMPRESSION_ZSTD)
	f.store_buffer(bytes)
	f.close()
	var left := user.path_join("save/s1/r_0_0.zchk")
	var was := [FileAccess.get_md5(left), FileAccess.get_md5(rec)]
	for waiting: bool in [false, true]:
		ChunkDiskCache.replay_dir = root.path_join("recording")
		check(_found(user, waiting) == 7, "the recording's copy is read, not the one another run left (waiting: %s)" % waiting)
		ChunkDiskCache.replay_dir = root.path_join("none")
		check(_found(user, waiting) == -1, "a recording without the chunk has none, whatever another run left (waiting: %s)" % waiting)
	check([FileAccess.get_md5(left), FileAccess.get_md5(rec)] == was, "neither copy was written")
	ChunkDiskCache.replay_dir = ""
	check(_found(user, false) == 3, "outside a replay the client's own copy is read (so the copy laid there was a good one)")
	SafeDelete.remove_tree(root)
	_late_chunk()
	print("chunk_replay_copies_test: %s" % ("OK" if _fails == 0 else "%d FAILED" % _fails))
	quit(1 if _fails else 0)
