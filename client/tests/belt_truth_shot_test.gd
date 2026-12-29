extends SceneTree
## belt_truth_log.gd's screenshots (lt-frame-gate): `--belt-truth-shots-gpu-async` on by default (the window copied on the
## render thread, the PNG made on a worker: no frame waits for the GPU), `=off` = Viewport.get_image() as before; the
## worker's bytes-to-PNG step keeps colours for RGBA8 and BGRA8 windows and refuses a short buffer. The command file
## (`--belt-truth-cmd-thread`, on by default) is read on a worker: whole lines only, the position after them, and a
## command found there runs on the main thread a call later.
##   godot --headless --audio-driver Dummy --path client -s res://tests/belt_truth_shot_test.gd

const BeltTruthLog := preload("res://scripts/world/belt_truth_log.gd")

var fails := 0


func _check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL " + what)


func _px(img: Image, x: int, y: int) -> Color:
	return img.get_pixel(x, y)


func _initialize() -> void:
	var dir := OS.get_user_data_dir().path_join("belt_truth_shot_test")
	DirAccess.make_dir_recursive_absolute(dir)
	# The switch: on by default, off by --belt-truth-shots-gpu-async=off.
	var log_path := dir.path_join("log.jsonl")
	# A frame timing run must not turn on the native per-item correction recorder.
	for full in [false, true]:
		var sim: Object = ClassDB.instantiate("BeltLinesNative")
		var args := PackedStringArray(["--belt-truth-log=" + log_path])
		if not full:
			args.append("--belt-truth-log-items=off")
		var recorder: RefCounted = BeltTruthLog.from_args(args)
		recorder.call("applied", sim, 1.0)
		_check(bool(sim.call("get_rewrite_log_on")) == full, "native rewrite logging, full=%s" % full)
		recorder.call("close")
	var on: RefCounted = BeltTruthLog.from_args(PackedStringArray(["--belt-truth-log=" + log_path]))
	_check(on != null and bool(on.get("shots_gpu_async")), "gpu-async shots on by default")
	if on != null:
		on.call("close")
	var off: RefCounted = BeltTruthLog.from_args(PackedStringArray(["--belt-truth-log=" + log_path, "--belt-truth-shots-gpu-async=off"]))
	_check(off != null and not bool(off.get("shots_gpu_async")), "=off: get_image() as before")
	if off != null:
		off.call("close")
	# RGBA8 bytes: red, green / blue, white.
	var rgba := PackedByteArray([255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 255])
	var p1 := dir.path_join("rgba.png")
	_check(BeltTruthLog.shot_save(rgba, 2, 2, false, p1), "RGBA8 saved")
	var img := Image.load_from_file(p1)
	_check(img != null and img.get_width() == 2 and img.get_height() == 2, "RGBA8 png is 2x2")
	if img != null:
		_check(_px(img, 0, 0).is_equal_approx(Color(1, 0, 0)), "RGBA8 red (%s)" % _px(img, 0, 0))
		_check(_px(img, 1, 0).is_equal_approx(Color(0, 1, 0)), "RGBA8 green")
		_check(_px(img, 0, 1).is_equal_approx(Color(0, 0, 1)), "RGBA8 blue")
		_check(_px(img, 1, 1).is_equal_approx(Color(1, 1, 1)), "RGBA8 white")
	# BGRA8 bytes of the same picture come out the same.
	var bgra := PackedByteArray([0, 0, 255, 255, 0, 255, 0, 255, 255, 0, 0, 255, 255, 255, 255, 255])
	var p2 := dir.path_join("bgra.png")
	_check(BeltTruthLog.shot_save(bgra, 2, 2, true, p2), "BGRA8 saved")
	var img2 := Image.load_from_file(p2)
	if img2 != null:
		_check(_px(img2, 0, 0).is_equal_approx(Color(1, 0, 0)), "BGRA8 red after the swap (%s)" % _px(img2, 0, 0))
		_check(_px(img2, 0, 1).is_equal_approx(Color(0, 0, 1)), "BGRA8 blue after the swap")
	else:
		_check(false, "BGRA8 png loads")
	var p4 := dir.path_join("part.png")
	_check(BeltTruthLog.shot_save(bgra, 2, 2, true, p4, Rect2i(1, 0, 1, 2)), "a part saved")
	var img4 := Image.load_from_file(p4)
	_check(img4 != null and img4.get_size() == Vector2i(1, 2) and _px(img4, 0, 0).is_equal_approx(Color(0, 1, 0)) \
			and _px(img4, 0, 1).is_equal_approx(Color(1, 1, 1)), "only that part of the picture, in its colours")
	# A short buffer is refused, nothing written.
	var p3 := dir.path_join("short.png")
	_check(not BeltTruthLog.shot_save(PackedByteArray([1, 2, 3]), 2, 2, false, p3), "short buffer refused")
	_check(not FileAccess.file_exists(p3), "nothing written for a short buffer")
	# The command file read on a worker.
	var cmd := dir.path_join("cmd.txt")
	var cf := FileAccess.open(cmd, FileAccess.WRITE)
	cf.store_string("rects\t1,2,5,6\nrects\t0,0,1")
	cf.close()
	var r: Array = BeltTruthLog.read_cmd_file(cmd, 0)
	_check(str(r[0]) == "rects\t1,2,5,6" and int(r[1]) == 14, "whole lines only, position after them (%s)" % [r])
	_check(str(BeltTruthLog.read_cmd_file(cmd, 14)[0]) == "", "a part line waits")
	var lg: RefCounted = BeltTruthLog.from_args(PackedStringArray(["--belt-truth-log=" + log_path, "--belt-truth-cmd=" + cmd]))
	_check(bool(lg.get("cmd_thread")), "command thread on by default")
	lg.call("_read_cmds_async")
	_check((lg.get("_rects") as Array).is_empty(), "nothing run while the worker reads")
	var tries := 0
	while int(lg.get("_cmd_task")) >= 0 and tries < 500:
		OS.delay_msec(2)
		lg.call("_read_cmds_async")
		tries += 1
	_check((lg.get("_rects") as Array).size() == 1, "the worker's command ran on the main thread (%d rects)" % (lg.get("_rects") as Array).size())
	_check(int(lg.get("_cmd_pos")) == 14, "position kept")
	# The gate's frame stamp: the frame's start in microseconds (`--belt-truth-frame-stamp=old` = mid-frame whole ms).
	_check(BeltTruthLog.frame_stamp_start, "frame-start stamp on by default")
	lg.set("_pf_us", 1234567)
	_check(absf(float(lg.call("_frame_ms")) - 1234.567) < 0.0005, "ms from the frame start, to the microsecond (%s)" % lg.call("_frame_ms"))
	lg.call("close")
	var lg_off: RefCounted = BeltTruthLog.from_args(PackedStringArray(["--belt-truth-log=" + log_path, "--belt-truth-cmd=" + cmd, "--belt-truth-cmd-thread=off"]))
	_check(not bool(lg_off.get("cmd_thread")), "=off: read on the main thread")
	lg_off.call("_read_cmds")
	_check((lg_off.get("_rects") as Array).size() == 1, "=off reads at once")
	lg_off.call("close")
	print("belt_truth_shot_test: %s" % ("PASS" if fails == 0 else "%d FAIL" % fails))
	quit(1 if fails > 0 else 0)
