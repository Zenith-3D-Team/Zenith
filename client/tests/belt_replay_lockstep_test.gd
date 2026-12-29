extends SceneTree
## Belt draw job lockstep (tools/belt_truth.py --record / --fixture; belt_items.gd _lockstep_setup):
##   1. a replay reads the recording's `<stream>.jobs` (start line, apply line, ticks taken; out-of-order lines
##      dropped) and maps a job started on line L to the recorded job that started last at or before L;
##   2. --belt-replay-lockstep=off, a missing `.jobs` file or --belt-items-sync leave it off (as live);
##   3. a recording (--belt-record) opens `<stream>.jobs` for writing;
##   5. in a replay every system does all it has each frame, whatever the wall clock says, and a slow frame is no lost connection;
##      --belt-replay-jitter=<seed> hands the same frames over late each time.
##   4. Bridge.frame_line() is -1 with neither a recording nor a replay.
##
##   godot --headless --audio-driver Dummy --path client -s res://tests/belt_replay_lockstep_test.gd

const BeltItems := preload("res://scripts/world/belt_items.gd")
const BridgeScript := preload("res://scripts/net/bridge.gd")
const FrameBudget := preload("res://scripts/world/frame_budget.gd")

var fails := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _write(path: String, text: String) -> void:
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string(text)
	f.close()


func _init() -> void:
	var dir := OS.get_user_data_dir().path_join("lockstep_test")
	DirAccess.make_dir_recursive_absolute(dir)
	var stream := dir.path_join("stream.bin")
	_write(stream + ".jobs", "10 12 2.5\n20 21 1.0\n15 30 9.0\n30 34 3.25\n")

	var bi: Node = BeltItems.new()
	bi.call("_lockstep_setup", PackedStringArray(["--belt-replay=" + stream]))
	check(bool(bi.get("_lock_on")), "a replay with a .jobs file runs in lockstep")
	var starts: PackedInt32Array = bi.get("_lock_starts")
	check(starts == PackedInt32Array([10, 20, 30]), "jobs read in order of start, the out-of-order line dropped (got %s)" % starts)
	var lags: PackedInt32Array = bi.get("_lock_lags")
	check(lags == PackedInt32Array([2, 1, 4]), "lags = apply - start (got %s)" % lags)
	var tooks: PackedFloat64Array = bi.get("_lock_tooks")
	check(is_equal_approx(tooks[2], 3.25), "ticks taken kept (got %s)" % tooks)
	check(int(bi.call("_lock_index", 10)) == 0, "a job on a recorded start line maps to that job")
	check(int(bi.call("_lock_index", 25)) == 1, "a job between recorded starts maps to the last one before it")
	check(int(bi.call("_lock_index", 5)) == 0, "a job before every recorded one maps to the first")
	check(int(bi.call("_lock_index", 99)) == 2, "a job after every recorded one maps to the last")
	bi.free()

	bi = BeltItems.new()
	bi.call("_lockstep_setup", PackedStringArray(["--belt-replay=" + stream, "--belt-replay-lockstep=off"]))
	check(not bool(bi.get("_lock_on")), "--belt-replay-lockstep=off: as live")
	bi.free()
	bi = BeltItems.new()
	bi.call("_lockstep_setup", PackedStringArray(["--belt-replay=" + dir.path_join("none.bin")]))
	check(not bool(bi.get("_lock_on")), "no .jobs file (a fixture recorded before them): as live")
	bi.free()
	bi = BeltItems.new()
	bi.set("_sync", true)
	bi.call("_lockstep_setup", PackedStringArray(["--belt-replay=" + stream]))
	check(not bool(bi.get("_lock_on")), "--belt-items-sync: jobs on the main thread, no lockstep")
	bi.free()

	var rec := dir.path_join("rec.bin")
	bi = BeltItems.new()
	bi.call("_lockstep_setup", PackedStringArray(["--belt-record=" + rec]))
	check(bi.get("_jobs_rec") != null and FileAccess.file_exists(rec + ".jobs"), "a recording writes <stream>.jobs")
	check(not bool(bi.get("_lock_on")), "a recording is not a replay")
	bi.set("_jobs_rec", null)
	bi.free()

	var bridge: Node = root.get_node_or_null("Bridge")
	if bridge != null:
		check(int(bridge.call("frame_line")) == -1, "Bridge.frame_line() is -1 with no recording or replay")

	# a recording of 40 frames, a datagram each
	var data := StreamPeerBuffer.new()
	var frames := StreamPeerBuffer.new()
	frames.put_data("F3DF".to_ascii_buffer())
	frames.put_u32(1)
	for i in 40:
		var body := JSON.stringify({"t": "nothing", "k": i}).to_utf8_buffer()
		data.put_u32(body.size())
		data.put_data(PackedByteArray([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]))
		data.put_data(body)
		frames.put_u32(i)
		frames.put_double(0.016)
		frames.put_u32(1)
	for f: Array in [[stream, data], [stream + ".frames", frames]]:
		var out := FileAccess.open(f[0], FileAccess.WRITE)
		out.store_buffer((f[1] as StreamPeerBuffer).data_array)
		out.close()
	var handed: Array = []
	for seed_: int in [0, 7, 7, 8]:
		var br: Node = BridgeScript.new()
		br._replay_load(stream)
		check(br.replay_on and FrameBudget.whole, "a replay does all of every frame's work")
		check(FrameBudget.grant(&"messages") > 1000000 and FrameBudget.fits(0, 1, 5, 1000000), "nothing is left for the next frame")
		if seed_ > 0:
			br._replay_jitter = RandomNumberGenerator.new()
			br._replay_jitter.seed = seed_
		br.connected = true
		br._last_packet_msec = Time.get_ticks_msec() - BridgeScript.TIMEOUT_MSEC - 1000
		br._quiet_by.clear()
		br._check_timeout()
		check(br.connected, "a slow frame in a replay is no lost connection")
		var by_frame := PackedInt32Array()
		for i in 60:
			br._replay_step()
			by_frame.append(br._replay_dg)
		check(br._replay_done and br._replay_dg == 40, "the recording is played to its end")
		br._last_packet_msec = Time.get_ticks_msec() - BridgeScript.TIMEOUT_MSEC - 1000
		br._check_timeout()
		check(not br.connected, "after its end a silence is one again")
		handed.append(by_frame)
		br.free()
	check(handed[1] == handed[2], "a jitter seed hands the same frames over late every time")
	check(handed[1] != handed[0] and handed[3] != handed[1], "and another seed other ones")
	FrameBudget.whole = false
	Engine.time_scale = 1.0
	check(FrameBudget.grant(&"messages") < 1000000, "live: a slice of the frame")

	print("belt_replay_lockstep_test: %s (%d failed)" % ["PASS" if fails == 0 else "FAIL", fails])
	quit(1 if fails > 0 else 0)
