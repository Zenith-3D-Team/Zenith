extends SceneTree
## --belt-clock-margin=smooth|old (belt_clock_margin.gd): the drawn belt clock (game tick - margin) fed
## synthetic belt jobs at 60, 120, 240 and 470 fps (jobs of 0.4-1.2 frames, a 3-frame job now and then,
## a burst of slow jobs), with BeltItems' own `want`, _job_ticks and MIN_PACE guard around it:
##   - smooth: each frame's drawn step within a few percent of the frame's game time once settled, except
##     a catch-up's; never backwards; never past the game tick less DRAW_MARGIN;
##   - old: the step of BeltItems before (the half-speed frames this fixes show up, so the test fails on it);
##   - read_flags and the live switch.
##
##   godot --headless --audio-driver Dummy --path client -s res://tests/belt_clock_margin_test.gd

const BeltItems := preload("res://scripts/world/belt_items.gd")
const BeltClockMargin := preload("res://scripts/world/belt_clock_margin.gd")

var fails := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


## BeltItems' `want` (as _process has it, ahead_auto on, no inserter hand-over).
func _want(jt: float) -> float:
	var want := clampf(jt * BeltItems.margin_jobs + 1.0, BeltItems.DRAW_MARGIN, BeltItems.margin_max)
	var room := 2.0 * jt + BeltItems.AHEAD_MARGIN + 1.0
	return clampf(maxf(want, minf(room, want + BeltItems.lead_lag)), BeltItems.DRAW_MARGIN, BeltItems.margin_max)


## One run: `seconds` of frames at `fps`; returns {hitch_s, fast_s, back, past, worst_ratio_lo, worst_ratio_hi}.
func _run(fps: float, smooth: bool, seconds: float, seed_v: int) -> Dictionary:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_v
	var cm := BeltClockMargin.new()
	var t := 0.0
	var margin := BeltItems.DRAW_MARGIN
	var job_ticks := 1.0
	var drawn := -1.0
	var job_start := 0.0
	var job_len := 0.0
	var job_on := false
	var job_no := 0
	var hitches := 0
	var fasts := 0
	var back := 0
	var past := 0
	var lo := 9.0
	var hi := 0.0
	var settle := 3.0
	while t < seconds:
		var dt := (1.0 / fps) * rng.randf_range(0.97, 1.03)
		t += dt
		var tick := t * 60.0
		var step := dt * 60.0
		var jt := cm.estimate(job_ticks) if smooth else job_ticks
		var want := _want(jt)
		if smooth:
			margin = cm.margin_next(margin, want, step)
		else:
			margin = BeltClockMargin.margin_next_old(margin, want, step, true)
		var prev := drawn
		var d := tick - margin
		var least := drawn + BeltItems.MIN_PACE * step
		if drawn >= 0.0 and d < least and d > drawn - 60.0 and least <= tick:
			d = least
			margin = tick - d
		drawn = d
		if prev >= 0.0 and t > settle:
			var r := (drawn - prev) / step
			if drawn < prev:
				back += 1
			if r < 0.9:
				hitches += 1
			if r > 1.1:
				fasts += 1
			lo = minf(lo, r)
			hi = maxf(hi, r)
		if drawn > tick - BeltItems.DRAW_MARGIN + 0.000001:
			past += 1
		# The job: seen done by this frame (old's time), its own end (smooth's).
		if job_on and job_start + job_len <= t:
			job_on = false
			var took_seen := (t - job_start) * 60.0
			var capped := minf(took_seen, maxf(job_ticks * 2.0, 6.0))
			job_ticks = lerpf(job_ticks, capped, 0.25 if capped > job_ticks else 0.05)
			if smooth:
				cm.add_took(job_len * 60.0, int(t * 1000000.0))
		if not job_on:
			job_no += 1
			var frames := rng.randf_range(0.4, 1.2)
			if job_no % 47 == 0:
				frames = 3.0
			if job_no > 600 and job_no < 640:
				frames = rng.randf_range(1.4, 2.0)  # a burst of slow jobs
			job_len = frames / fps
			job_start = t
			job_on = true
	var span := seconds - settle
	return {"hitch_s": hitches / span, "fast_s": fasts / span, "back": back, "past": past, "lo": lo, "hi": hi}


func _test_rates() -> void:
	for fps: float in [60.0, 120.0, 240.0, 470.0]:
		var s := _run(fps, true, 30.0, 7)
		var o := _run(fps, false, 30.0, 7)
		print("fps %d: smooth hitches %.2f/s fast %.2f/s step %.3f-%.3f; old hitches %.2f/s fast %.2f/s step %.3f-%.3f" % [
			int(fps), s["hitch_s"], s["fast_s"], s["lo"], s["hi"], o["hitch_s"], o["fast_s"], o["lo"], o["hi"]])
		check(float(s["hitch_s"]) < 0.1, "smooth at %d fps: under 0.1 slow frame a second (%.2f)" % [int(fps), s["hitch_s"]])
		check(float(s["fast_s"]) < 0.1, "smooth at %d fps: under 0.1 fast frame a second (%.2f)" % [int(fps), s["fast_s"]])
		check(float(s["lo"]) > 0.9 and float(s["hi"]) < 1.1, "smooth at %d fps: every step within 10%% (%.3f-%.3f)" % [int(fps), s["lo"], s["hi"]])
		check(int(s["back"]) == 0 and int(o["back"]) == 0, "never backwards at %d fps" % int(fps))
		check(int(s["past"]) == 0 and int(o["past"]) == 0, "never past the game tick less DRAW_MARGIN at %d fps" % int(fps))
		if fps >= 120.0:
			check(float(o["hitch_s"]) > 0.5, "old at %d fps keeps its half-speed frames (%.2f/s)" % [int(fps), o["hitch_s"]])


func _test_catch_up() -> void:
	# A big rise in the jobs' time: the part past FAST_GAP goes at the old speed, then gently.
	var cm := BeltClockMargin.new()
	var m := cm.margin_next(2.0, 12.0, 0.5)
	check(is_equal_approx(m, 2.25), "a gap over FAST_GAP rises at FAST (%.3f)" % m)
	m = cm.margin_next(10.0, 12.0, 0.5)
	check(is_equal_approx(m, 10.01), "within FAST_GAP it rises by RISE of the step (%.4f)" % m)
	m = cm.margin_next(8.9, 12.0, 0.5)
	check(is_equal_approx(m, 9.0), "the fast part stops at FAST_GAP short (%.4f)" % m)
	m = cm.margin_next(10.0, 9.0, 0.5)
	check(is_equal_approx(m, 10.0), "within LOWER_BAND it stands (%.4f)" % m)
	m = cm.margin_next(10.0, 8.0, 0.5)
	check(is_equal_approx(m, 9.995), "past LOWER_BAND it lowers by LOWER (%.4f)" % m)
	m = cm.margin_next(9.0, 8.0, 0.5)
	check(is_equal_approx(m, 8.995), "once lowering it goes on to want + LOWER_KEEP (%.4f)" % m)
	# The estimate: one long job does not move a 90th percentile of many.
	var e := BeltClockMargin.new()
	for i in 100:
		e.add_took(0.5, i * 8000)
	e.add_took(6.0, 100 * 8000)
	check(is_equal_approx(e.estimate(1.0), 0.5), "one long job leaves the estimate (%.3f)" % e.estimate(1.0))
	check(is_equal_approx(BeltClockMargin.new().estimate(1.25), 1.25), "no job yet: the fallback")
	# Old: BeltItems' step as before.
	var old_m := move_toward(3.0, 10.0, 0.5 * 0.5)
	check(is_equal_approx(BeltClockMargin.margin_next_old(3.0, 10.0, 0.5, true), old_m), "old rises at half the step")
	check(is_equal_approx(BeltClockMargin.margin_next_old(10.0, 3.0, 0.5, true), move_toward(10.0, 3.0, 0.5 * 0.03)), "old lowers at 0.03 (smooth clock)")
	check(is_equal_approx(BeltClockMargin.margin_next_old(10.0, 3.0, 0.5, false), move_toward(10.0, 3.0, 0.5 * 0.05)), "old lowers at 0.05 (clock smooth off)")


func _test_flags() -> void:
	check(not BeltItems.clock_margin_smooth, "--belt-clock-margin defaults to old")
	BeltItems.read_flags(PackedStringArray(["--belt-clock-margin=smooth"]))
	check(BeltItems.clock_margin_smooth, "--belt-clock-margin=smooth")
	check(BeltItems.live_in_use("clock_margin"), "live_in_use(clock_margin)")
	BeltItems.read_flags(PackedStringArray(["--belt-clock-margin=old"]))
	check(not BeltItems.clock_margin_smooth, "--belt-clock-margin=old")
	var found := false
	for l: Array in BeltItems.LIVE_VERIFY:
		if l[0] == "clock_margin":
			found = true
	check(found, "clock_margin in the debug menu's Belt verification")


func _initialize() -> void:
	_test_rates()
	_test_catch_up()
	_test_flags()
	print("belt_clock_margin_test: %s" % ("PASS" if fails == 0 else "%d FAIL" % fails))
	quit(1 if fails > 0 else 0)
