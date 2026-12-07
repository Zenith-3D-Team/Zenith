extends Node
## stutter_probe.gd (walk-t1): with the render thread on its own the probe reads nothing of the renderer's on
## the main thread (each read waits for that thread and, on Godot's debug build, logs a warning: the walk's
## 63 ms frames were the probe measuring itself). Its passes and steps come from RenderStats' render-thread copy
## and a stamp run on the render thread gives the frame's `rt_lag`; `--probe-render-reads=old` reads on the
## main thread as before. Run with the render thread on its own (check.py passes the flag):
##   godot --headless --audio-driver Dummy --path client --render-thread separate res://tests/stutter_probe_reads_test.tscn

const StutterProbe := preload("res://scripts/debug/stutter_probe.gd")
const RenderStats := preload("res://scripts/debug/render_stats.gd")
const Switches := preload("res://scripts/switches.gd")

var fails := 0
var _probe: Node
var _frames := 0
var _lags: Array = []
var _behind := 0
var _stage := 0
var _main_reads_seen := 0


func check(ok: bool, what: String) -> void:
	print(("PASS: " if ok else "FAIL: ") + what)
	if not ok:
		fails += 1


func _ready() -> void:
	Switches.set_test_args(PackedStringArray([]))
	check(RenderStats.threaded(), "the renderer runs on its own thread (--render-thread separate is seen without the project setting)")
	_probe = StutterProbe.new()
	check(bool(_probe.get("_rt_copy")), "default: the probe takes the renderer's numbers from the render-thread copy")
	check(not bool(_probe.get("_times")), "default: no measured render times (they'd be read on the main thread)")
	# cam-spike F0: route "fly" and the main thread's CPU clock.
	var fly: Array = StutterProbe.ROUTES["fly"]
	var codes := fly.map(func(l: Array) -> int: return int(l[0]))
	check(codes.has(StutterProbe.FLY_LEG) and codes.has(StutterProbe.FLY_CUT) and codes[-1] == StutterProbe.FLY_HAND
		and codes.all(func(c: int) -> bool: return StutterProbe.LEG_NAMES.has(c)), "route fly: its legs named, the camera handed back last (%s)" % str(codes))
	var c0 := StutterProbe.thread_cpu_usec()
	var spin := 0
	var t_spin := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t_spin < 80:  # (Windows counts thread time in scheduler ticks of ~15.6 ms)
		spin += 1
	var c1 := StutterProbe.thread_cpu_usec()
	check(c0 < 0 or c1 > c0, "the main thread's CPU clock moves while it works (%d -> %d us, -1 without the native call)" % [c0, c1])


func _process(_delta: float) -> void:
	_frames += 1
	var vp := get_viewport().get_viewport_rid()
	if _stage == 0:
		var before := StutterProbe.main_reads + RenderStats.main_thread_reads
		var passes: Array = _probe.call("_passes", vp)
		_probe.call("_pass_times")
		_probe.call("_render_cpu", vp)
		_probe.call("_render_gpu", vp)
		if StutterProbe.main_reads + RenderStats.main_thread_reads != before:
			_main_reads_seen += 1
		var out := {}
		StutterProbe.rt_phase(out)
		if out.has("rt_lag"):
			_lags.append(float(out["rt_lag"]))
		_behind += int(out.get("rt_behind", 0))
		StutterProbe.queue_rt_stamp()
		if _frames >= 40:
			check(_main_reads_seen == 0, "no renderer read on the main thread in %d frames (%d with one)" % [_frames, _main_reads_seen])
			check(passes.size() == 4, "the passes are four numbers (%s)" % str(passes))
			check(_lags.size() >= 10, "the render-thread stamp ran and was reported (%d lags, %d frames behind)" % [_lags.size(), _behind])
			var id := StutterProbe.render_thread_id()
			check(id != 0 and id != OS.get_main_thread_id(), "the stamp ran on the render thread, not the main one")
			check(_lags.all(func(v: float) -> bool: return v >= 0.0), "lags are not negative")
			# The old way, as the switch asks: read on the main thread.
			Switches.set_test_args(PackedStringArray(["--probe-render-reads=old"]))
			var old: Node = StutterProbe.new()
			check(not bool(old.get("_rt_copy")), "--probe-render-reads=old: no render-thread copy")
			var b := StutterProbe.main_reads
			old.call("_passes", vp)
			old.call("_pass_times")
			check(StutterProbe.main_reads == b + 5, "--probe-render-reads=old: the four passes and the steps read on the main thread")
			check(bool(old.get("_times")) == (int(ProjectSettings.get_setting("rendering/driver/threads/thread_model", 1)) != 2),
				"--probe-render-reads=old: measured render times by the old expression (the project setting)")
			old.free()
			# --render-reads=old (the game's own reads back as before, walk-t2's A/B) leaves the probe on the copy.
			Switches.set_test_args(PackedStringArray(["--render-reads=old"]))
			RenderStats.old = true
			var game_old: Node = StutterProbe.new()
			var c := StutterProbe.main_reads
			var direct := RenderStats.main_thread_reads
			game_old.call("_passes", vp)
			game_old.call("_pass_times")
			game_old.call("_render_cpu", vp)
			check(bool(game_old.get("_rt_copy")) and StutterProbe.main_reads == c and RenderStats.main_thread_reads == direct,
				"--render-reads=old: the probe still reads nothing on the main thread")
			RenderStats.old = false
			game_old.free()
			Switches.set_test_args(PackedStringArray([]))
			_stage = 1
		return
	if _stage == 1:
		_stage = 2
		_probe.free()
		print("stutter_probe_reads_test: %d failures" % fails)
		get_tree().quit(1 if fails > 0 else 0)
