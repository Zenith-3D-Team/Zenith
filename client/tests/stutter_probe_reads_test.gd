extends Node
## stutter_probe.gd (walk-t1): with the render thread on its own the probe reads nothing of the renderer's on
## the main thread (each read waits for that thread and, on Godot's debug build, logs a warning: the walk's
## 63 ms frames were the probe measuring itself). Its passes and steps come from RenderStats' render-thread copy
## and a stamp run on the render thread gives the frame's `rt_lag`; `--probe-render-reads=old` reads on the
## main thread as before. Run with the render thread on its own (check.py passes the flag):
##   godot --headless --audio-driver Dummy --path client --render-thread separate res://tests/stutter_probe_reads_test.tscn

const StutterProbe := preload("res://scripts/debug/stutter_probe.gd")
const Probing := preload("res://scripts/debug/probing.gd")
const GroundHeight := preload("res://scripts/world/ground_height.gd")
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
	check(bool(_probe.get("_stamps")), "default: --probe-stamps is on")
	check(not bool(_probe.get("_pso_diag")), "default: --probe-pso-diag is off")
	# Row 0.4: --probe-stamps=off disables stamp collection cleanly; --probe-pso-diag opts into deep PSO node scan.
	Switches.set_test_args(PackedStringArray(["--probe-stamps=off", "--probe-pso-diag"]))
	var no_stamps: Node = StutterProbe.new()
	check(not bool(no_stamps.get("_stamps")), "--probe-stamps=off disables _stamps")
	check(bool(no_stamps.get("_pso_diag")), "--probe-pso-diag enables _pso_diag")
	no_stamps.free()
	Switches.set_test_args(PackedStringArray([]))
	var prev_on := Probing.on
	var prev_stamps := Probing.stamps_on
	Probing.on = true
	Probing.stamps_on = false
	var before_cnt := int(Probing.counts.get("test_stamp_04", 0))
	Probing.stamp_count("test_stamp_04", 3)
	check(int(Probing.counts.get("test_stamp_04", 0)) == before_cnt, "Probing.stamp_count is a no-op when stamps_on is false")
	Probing.stamps_on = true
	Probing.stamp_count("test_stamp_04", 3)
	check(int(Probing.counts.get("test_stamp_04", 0)) == before_cnt + 3, "Probing.stamp_count increments when on and stamps_on")
	Probing.counts.erase("test_stamp_04")
	var before_prof := int(Probing.prof.get("test_prof_04", 0))
	Probing.stamps_on = false
	Probing.stamp_add_usec("test_prof_04", 500)
	Probing.stamp_add("test_prof_04", Time.get_ticks_usec() - 500)
	check(int(Probing.prof.get("test_prof_04", 0)) == before_prof, "Probing.stamp_add* are no-ops when stamps_on is false")
	Probing.on = false
	Probing.stamps_on = true
	Probing.stamp_add_usec("test_prof_04", 500)
	check(int(Probing.prof.get("test_prof_04", 0)) == before_prof, "Probing.stamp_add_usec is a no-op when Probing.on is false")
	Probing.on = true
	Probing.stamps_on = true
	Probing.stamp_add_usec("test_prof_04", 500)
	check(int(Probing.prof.get("test_prof_04", 0)) == before_prof + 500, "Probing.stamp_add_usec records when on and stamps_on")
	Probing.prof.erase("test_prof_04")
	Probing.on = prev_on
	Probing.stamps_on = prev_stamps
	# cam-spike F0: route "fly" and the main thread's CPU clock.
	var fly: Array = StutterProbe.ROUTES["fly"]
	var codes := fly.map(func(l: Array) -> int: return int(l[0]))
	check(codes.has(StutterProbe.FLY_LEG) and codes.has(StutterProbe.FLY_CUT) and codes[-1] == StutterProbe.FLY_HAND
		and codes.all(func(c: int) -> bool: return StutterProbe.LEG_NAMES.has(c)), "route fly: its legs named, the camera handed back last (%s)" % str(codes))
	# Row 0.5: route "outback" (east 15 s, turn pause 1 s, west 15 s, settle 1 s = 32 s) and named legs.
	var ob: Array = StutterProbe.ROUTES["outback"]
	var ob_dirs := ob.map(func(l: Array) -> int: return int(l[0]))
	var ob_secs := 0.0
	for leg_row: Array in ob:
		ob_secs += float(leg_row[1])
	check(ob_dirs == [4, -1, 12, -1] and absf(ob_secs - 32.0) < 0.01, "route outback: east 15s, pause 1s, west 15s, settle 1s (dirs=%s secs=%.1f)" % [str(ob_dirs), ob_secs])
	var ob_probe: Node = StutterProbe.new()
	ob_probe.set("_route_name", "outback")
	ob_probe.set("_route", ob)
	check(ob_probe.call("leg_names") == ["0 out", "1 turn", "2 return", "3 settle"], "route outback leg_names() emits out/turn/return/settle")
	ob_probe.free()
	# Row 0.7: ground pop-in counter detects >0.25 tile jumps at world-snapped grid points and ignores <=0.25.
	var prev_async := GroundHeight.async_grid
	var prev_on_pop := Probing.on
	var prev_stamps_pop := Probing.stamps_on
	GroundHeight.async_grid = false
	GroundHeight.clear()
	Probing.on = true
	Probing.stamps_on = true
	var pop_probe: Node = StutterProbe.new()
	var ph_off := {}
	pop_probe.call("_sample_ground_pop", Vector2.ZERO, ph_off, true)
	check(not ph_off.has("pop_ground_jumps"), "ground pop-in: flat/off ground emits no jumps")
	var _make_flat_field := func(val: float) -> Image:
		var img := Image.create(32, 32, false, Image.FORMAT_RF)
		img.fill(Color(val, 0.0, 0.0, 1.0))
		img.set_meta(&"lift_range", Vector2(minf(0.0, val), maxf(0.0, val)))
		return img
	var origin := Vector2(-256.0, -256.0)
	GroundHeight.set_field(_make_flat_field.call(0.0) as Image, origin, 16.0)
	var ph0 := {}
	pop_probe.call("_sample_ground_pop", Vector2.ZERO, ph0, true)
	check(not ph0.has("pop_ground_jumps"), "ground pop-in: first frame seeds grid without false jumps")
	GroundHeight.set_field(_make_flat_field.call(0.20) as Image, origin, 16.0)
	var ph1 := {}
	pop_probe.call("_sample_ground_pop", Vector2.ZERO, ph1, true)
	check(not ph1.has("pop_ground_jumps"), "ground pop-in: 0.20 tile step (<= 0.25) is not counted")
	GroundHeight.set_field(_make_flat_field.call(0.70) as Image, origin, 16.0)
	var ph2 := {}
	pop_probe.call("_sample_ground_pop", Vector2.ZERO, ph2, true)
	check(int(ph2.get("pop_ground_jumps", 0)) == 81 and float(ph2.get("pop_ground_max", 0.0)) >= 0.49
		and int(pop_probe.get("_pop_ground_jumps_total")) == 81,
		"ground pop-in: 0.50 tile jump across 9x9 grid counts 81 jumps (got %s)" % str(ph2))
	# Row 0.7 boundary: record_totals=false (warmup/shot) emits per-frame phase without inflating run totals.
	GroundHeight.set_field(_make_flat_field.call(1.50) as Image, origin, 16.0)
	var ph_warm := {}
	pop_probe.call("_sample_ground_pop", Vector2.ZERO, ph_warm, false)
	check(int(ph_warm.get("pop_ground_jumps", 0)) == 81 and int(pop_probe.get("_pop_ground_jumps_total")) == 81
		and int(pop_probe.get("_pop_ground_jump_frames")) == 1,
		"ground pop-in: record_totals=false leaves run totals unchanged (got %s, total=%d)" % [str(ph_warm), int(pop_probe.get("_pop_ground_jumps_total"))])
	# Row 0.7 boundary: stamps_on=false disables _sample_ground_pop completely.
	Probing.stamps_on = false
	GroundHeight.set_field(_make_flat_field.call(3.50) as Image, origin, 16.0)
	var ph_off_stamp := {}
	pop_probe.call("_sample_ground_pop", Vector2.ZERO, ph_off_stamp, true)
	check(not ph_off_stamp.has("pop_ground_jumps") and int(pop_probe.get("_pop_ground_jumps_total")) == 81,
		"ground pop-in: Probing.stamps_on=false disables sampling cleanly")
	Probing.stamps_on = true
	# Row 0.7 boundary: GroundHeight.clear() clears cached prev heights so re-enabling does not false-jump.
	GroundHeight.clear()
	var ph_cleared := {}
	pop_probe.call("_sample_ground_pop", Vector2.ZERO, ph_cleared, true)
	check(not ph_cleared.has("pop_ground_jumps"), "ground pop-in: GroundHeight.clear() resets prev grid")
	# Row 0.7 boundary: sloped terrain + focus crossing 32-tile cell boundary must NOT count newly entered grid points as jumps!
	var _make_sloped_field := func(offset: float) -> Image:
		var img := Image.create(64, 64, false, Image.FORMAT_RF)
		for y in 64:
			for x in 64:
				var h := float(x + y) * 1.5 + offset
				img.set_pixel(x, y, Color(h, 0.0, 0.0, 1.0))
		img.set_meta(&"lift_range", Vector2(offset, 126.0 * 1.5 + offset))
		return img
	var slope_origin := Vector2(-512.0, -512.0)
	GroundHeight.set_field(_make_sloped_field.call(0.0) as Image, slope_origin, 16.0)
	var ph_s0 := {}
	pop_probe.call("_sample_ground_pop", Vector2(0.0, 0.0), ph_s0, true)
	check(not ph_s0.has("pop_ground_jumps"), "ground pop-in: sloped terrain initial seed has 0 jumps")
	var ph_s1 := {}
	pop_probe.call("_sample_ground_pop", Vector2(35.0, 35.0), ph_s1, true)
	check(not ph_s1.has("pop_ground_jumps"), "ground pop-in: shifting focus across 32-tile cell boundary on sloped terrain emits 0 false jumps (got %s)" % str(ph_s1))
	GroundHeight.set_field(_make_sloped_field.call(0.60) as Image, slope_origin, 16.0)
	var ph_s2 := {}
	pop_probe.call("_sample_ground_pop", Vector2(35.0, 35.0), ph_s2, true)
	check(int(ph_s2.get("pop_ground_jumps", 0)) == 81, "ground pop-in: real 0.60 tile shift on sloped terrain is detected across all 81 grid points (got %s)" % str(ph_s2))
	pop_probe.free()
	GroundHeight.clear()
	GroundHeight.async_grid = prev_async
	Probing.on = prev_on_pop
	Probing.stamps_on = prev_stamps_pop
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
			var rs_snap: Dictionary = RenderStats.read(vp, 0.0, true)
			var passes_reuse: Array = _probe.call("_passes", vp, rs_snap)
			check(_main_reads_seen == 0 and StutterProbe.main_reads + RenderStats.main_thread_reads == 0,
				"no renderer read on the main thread in %d frames (%d with one)" % [_frames, _main_reads_seen])
			check(rs_snap.has("tex_mem") and rs_snap.has("buf_mem") and rs_snap.has("draws") and rs_snap.has("prims")
				and rs_snap.has("pl_canvas") and rs_snap.has("pl_mesh") and rs_snap.has("pl_surface")
				and rs_snap.has("pl_draw") and rs_snap.has("pl_spec"),
				"RenderStats.read() exposes tex_mem, buf_mem, draws, prims, and all 5 pl_* counters from render thread (%s)" % str(rs_snap.keys()))
			check(passes.size() == 4 and passes_reuse.size() == 4, "the passes are four numbers (%s)" % str(passes))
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
