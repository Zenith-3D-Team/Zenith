extends SceneTree
## Verifies Fix #3 (belt clock smoothing & belt surface scroll sync):
##   1. GameClock smooth_rate = true bounds a sudden 3x burst spike to <= 1.33x per window and
##      smooths convergence/steering, while smooth_rate = false reproduces old faster jump.
##   2. BeltBlur.set_belt_tick_step(tick_delta) advances belt_surface_time by exact tick_delta / 60.0
##      at 30 / 45 / 60 UPS without double-stepping in BeltBlur.frame(), while offline/menu still
##      steps and surface_clock_wall = true tracks shader_time.
##   3. BeltItems.read_flags() handles --belt-surface-clock=wall and --belt-clock-smooth=off/on.
##
##   godot --headless --audio-driver Dummy --path client -s res://tests/belt_clock_sync_test.gd

const GameClock := preload("res://scripts/world/game_clock.gd")
const BeltBlur := preload("res://scripts/world/belt_blur.gd")
const BeltItems := preload("res://scripts/world/belt_items.gd")
const BeltLinesDraw := preload("res://scripts/world/belt_lines_draw.gd")


class FakeGPU:
	extends RefCounted
	var last_skipped := false

	func truth_points(_rects) -> Array:
		return [1]

	func frame(_lines, _tick, _camera, _delta) -> PackedInt64Array:
		return PackedInt64Array()

	func apply_staged(_ok, _camera, _prep, _wait) -> PackedInt64Array:
		return PackedInt64Array()

var fails := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _global_is(param: StringName, v: float) -> bool:
	var now: Variant = RenderingServer.global_shader_parameter_get(param)
	return now == null or is_equal_approx(float(now), v)


func _test_game_clock_smooth() -> void:
	# 1) Smooth mode (default): steady 60 UPS, then sudden 3x burst (180 ticks/sec).
	# Use period = 35.0 so maxf(60.0, gap * 4.0) = 140.0 keeps the 1.0s 3x burst (+120 ticks)
	# inside rate measurement instead of triggering the save-load jump reset.
	GameClock.smooth_rate = true
	var smooth := GameClock.new()
	check(GameClock.smooth_rate, "GameClock.smooth_rate defaults to true")
	smooth.heard(1000.0, 35.0)
	for i in 22:
		smooth.advance(0.05)
		smooth.heard(1000.0 + float(i + 1) * 3.0, 35.0)
	check(is_equal_approx(smooth.rate, 60.0), "smooth: steady 60 UPS settles at 60.0 (got %.3f)" % smooth.rate)

	# Half-second burst (11 * 0.05 = 0.55s) should NOT trigger a rate jump yet (RATE_WINDOW_SMOOTH = 1.0s).
	var k := 1066.0
	for _i in 11:
		smooth.advance(0.05)
		k += 9.0
		smooth.heard(k, 35.0)
	check(is_equal_approx(smooth.rate, 60.0), "smooth: 0.55s burst waits for 1.0s window (got %.3f)" % smooth.rate)

	# Complete the 1.0s window at 3x burst (180 ticks/s): clamped to <= 1.33x and lerped by 0.15.
	for _i in 10:
		smooth.advance(0.05)
		k += 9.0
		smooth.heard(k, 35.0)
	var max_allowed := 60.0 * 1.33
	var expected_smooth := lerpf(60.0, max_allowed, 0.15)
	check(smooth.rate <= max_allowed + 0.001 and is_equal_approx(smooth.rate, expected_smooth),
		"smooth: 3x burst bounded by 1.33x clamp + 0.15 lerp (got %.3f, expected %.3f)" % [smooth.rate, expected_smooth])

	# Verify tick_heard() applies the same smooth window & clamp.
	var th := GameClock.new()
	th.heard(2000.0, 35.0)
	for i in 22:
		th.advance(0.05)
		th.tick_heard(2000.0 + float(i + 1) * 3.0)
	check(is_equal_approx(th.rate, 60.0), "smooth tick_heard: steady 60 UPS settles at 60.0 (got %.3f)" % th.rate)
	var tk := 2066.0
	for _i in 21:
		th.advance(0.05)
		tk += 9.0
		th.tick_heard(tk)
	check(th.rate <= max_allowed + 0.001 and is_equal_approx(th.rate, expected_smooth),
		"smooth tick_heard: 3x burst bounded (got %.3f, expected %.3f)" % [th.rate, expected_smooth])

	# 2) Legacy mode (smooth_rate = false): 0.5s window and 0.3 lerp without 1.33x clamp.
	GameClock.smooth_rate = false
	var legacy := GameClock.new()
	legacy.heard(1000.0, 35.0)
	for i in 11:
		legacy.advance(0.05)
		legacy.heard(1000.0 + float(i + 1) * 3.0, 35.0)
	check(is_equal_approx(legacy.rate, 60.0), "legacy: 0.55s window measures 60.0 (got %.3f)" % legacy.rate)
	var lk := 1033.0
	for _i in 11:
		legacy.advance(0.05)
		lk += 9.0
		legacy.heard(lk, 35.0)
	var expected_legacy := lerpf(60.0, 180.0, 0.3)
	check(is_equal_approx(legacy.rate, expected_legacy) and legacy.rate > smooth.rate,
		"legacy: 3x burst jumps faster to %.3f vs smooth %.3f" % [legacy.rate, smooth.rate])

	# 3) Steering gain in advance(delta): 0.75 (smooth) vs 2.0 (legacy).
	GameClock.smooth_rate = true
	var cs := GameClock.new()
	cs.heard(1000.0, 2.0)
	cs.tick = 990.0
	cs.advance(0.1)
	var smooth_step := cs.tick - 990.0

	GameClock.smooth_rate = false
	var cl := GameClock.new()
	cl.heard(1000.0, 2.0)
	cl.tick = 990.0
	cl.advance(0.1)
	var legacy_step := cl.tick - 990.0
	check(is_equal_approx(smooth_step, 7.2) and is_equal_approx(legacy_step, 9.2),
		"advance() steer: smooth=%.3f (0.75x) vs legacy=%.3f (2.0x)" % [smooth_step, legacy_step])

	GameClock.smooth_rate = true

	# 4) Startup packet burst on the very first 1.0s window is clamped to <= 66 UPS, while
	# sustained higher speed ramps up across subsequent windows via 1.33x steps.
	var burst := GameClock.new()
	burst.heard(5000.0, 2.0)
	var bk := 5000.0
	for _i in 22:
		burst.advance(0.05)
		bk += 6.0
		burst.heard(bk, 2.0)
	check(burst.rate <= 66.001 and burst.rate >= 65.9,
		"smooth: first-window startup burst clamped to <= 66.0 (got %.3f)" % burst.rate)
	for _i in 22:
		burst.advance(0.05)
		bk += 6.0
		burst.heard(bk, 2.0)
	check(burst.rate > 66.001, "smooth: sustained higher rate ramps after first window (got %.3f)" % burst.rate)


func _test_belt_surface_scroll() -> void:
	var sg: Variant = ProjectSettings.get_setting("shader_globals/f3d_belt_surface_time", {})
	check(sg is Dictionary and str((sg as Dictionary).get("type", "")) == "float" and is_equal_approx(float((sg as Dictionary).get("value", -1.0)), 0.0),
		"project.godot defines shader_globals/f3d_belt_surface_time as float 0.0: %s" % [sg])

	BeltBlur.surface_clock_wall = false
	BeltBlur.belt_surface_time = 0.0
	BeltBlur._belt_clock_frame = -10
	BeltBlur._time_frame = -1

	# Exact tick_delta / 60.0 stepping at 30 / 45 / 60 UPS.
	for pair: Array in [[30.0, 0.5], [45.0, 0.75], [60.0, 1.0]]:
		var ups: float = float(pair[0])
		var expected_sec: float = float(pair[1])
		BeltBlur.belt_surface_time = 0.0
		var per_frame := ups / 60.0
		for _f in 60:
			BeltBlur.set_belt_tick_step(per_frame)
		check(is_equal_approx(BeltBlur.belt_surface_time, expected_sec),
			"set_belt_tick_step at %.0f UPS over 60 frames advances %.4fs (expected %.4fs)" % [ups, BeltBlur.belt_surface_time, expected_sec])
		check(_global_is(&"f3d_belt_surface_time", BeltBlur.belt_surface_time),
			"f3d_belt_surface_time shader global matches belt_surface_time (%.4f)" % BeltBlur.belt_surface_time)

	# frame(delta) must NOT double-step when set_belt_tick_step ran on this frame (or within 2 frames).
	BeltBlur.belt_surface_time = 1.0
	BeltBlur.set_belt_tick_step(1.0)
	var after_step := BeltBlur.belt_surface_time
	BeltBlur._time_frame = -1
	BeltBlur.frame(1.0 / 60.0)
	check(is_equal_approx(BeltBlur.belt_surface_time, after_step),
		"frame() does not double-step while set_belt_tick_step is active (%.4f == %.4f)" % [BeltBlur.belt_surface_time, after_step])

	# Offline / menu / before bs connects (f - _belt_clock_frame > 2): frame(delta) advances belt_surface_time.
	BeltBlur._belt_clock_frame = Engine.get_process_frames() - 3
	BeltBlur._time_frame = -1
	var before_offline := BeltBlur.belt_surface_time
	BeltBlur.frame(0.25)
	check(is_equal_approx(BeltBlur.belt_surface_time, before_offline + 0.25),
		"frame() advances belt_surface_time offline when f - _belt_clock_frame > 2 (%.4f -> %.4f)" % [before_offline, BeltBlur.belt_surface_time])

	# --belt-surface-clock=wall tracks shader_time and ignores set_belt_tick_step.
	BeltBlur.surface_clock_wall = true
	var before_wall_step := BeltBlur.belt_surface_time
	BeltBlur.set_belt_tick_step(5.0)
	check(is_equal_approx(BeltBlur.belt_surface_time, before_wall_step),
		"surface_clock_wall=true ignores set_belt_tick_step")
	BeltBlur._time_frame = -1
	BeltBlur.frame(1.0 / 60.0)
	check(is_equal_approx(BeltBlur.belt_surface_time, BeltBlur.shader_time),
		"surface_clock_wall=true tracks BeltBlur.shader_time (%.4f == %.4f)" % [BeltBlur.belt_surface_time, BeltBlur.shader_time])
	check(_global_is(&"f3d_belt_surface_time", BeltBlur.shader_time),
		"surface_clock_wall=true updates f3d_belt_surface_time global to shader_time")

	BeltBlur.surface_clock_wall = false
	BeltBlur.belt_surface_time = 0.0
	BeltBlur._belt_clock_frame = -10


func _test_presented_clock() -> void:
	var belts := BeltItems.new()
	var draw := BeltLinesDraw.new()
	draw.follow_tick(1000.0, 1000.0)
	var origin := draw.follow_tick(1006.0, 1018.0)
	var adjusted := draw.follow_tick(1006.25, 1018.0)
	check(adjusted - origin >= 0.25 * 0.96, "small capture delay corrects at less than 4% of tick speed")
	var gpu := FakeGPU.new()
	draw.native = gpu
	draw._v2_gpu = gpu
	belts._v2_draw = draw
	belts._drawn = 120.0
	draw.last_drawn = 110.0
	draw._run_gpu_frame(PackedInt64Array(), draw.last_drawn, null)
	belts._sync_belt_surface()
	check(BeltBlur.belt_surface_time == 0.0, "first presented sample sets the origin")
	belts._drawn += 0.5
	draw.last_drawn += 0.4375
	draw._run_gpu_frame(PackedInt64Array(), draw.last_drawn, null)
	belts._sync_belt_surface()
	check(is_equal_approx(BeltBlur.belt_surface_time * 60.0, 0.4375), "surface uses the V2 step")
	draw.truth_points(PackedFloat32Array())
	check(draw.truth_tick == 110.4375, "truth points use the uploaded tick")
	gpu.last_skipped = true
	draw.last_drawn += 0.5
	draw._run_gpu_frame(PackedInt64Array(), draw.last_drawn, null)
	belts._sync_belt_surface()
	check(is_equal_approx(BeltBlur.belt_surface_time * 60.0, 0.4375), "skipped upload retains surface phase")
	gpu.last_skipped = false
	draw._pending = true
	draw._pend_gpu = true
	draw._pend_gpu_ok = true
	draw.frame_end()
	draw.last_drawn += 0.5
	draw._last_uploaded = false
	belts._v2_split = true
	belts._v2_frame_end()
	draw.truth_points(PackedFloat32Array())
	check(draw.truth_tick == 110.4375 and draw.presented_tick == 110.9375, "cached truth retains its original tick")
	check(is_equal_approx(BeltBlur.belt_surface_time * 60.0, 0.9375), "late upload advances the surface once")
	belts._sync_belt_surface()
	check(is_equal_approx(BeltBlur.belt_surface_time * 60.0, 0.9375), "paused frame leaves the phase unchanged")
	belts._v2_draw = null
	draw.free()
	# Off-tree test, so _ready has not parented the card nodes.
	belts._cards.free()
	belts._lat_cards.free()
	belts._drop_cards.free()
	belts.free()
	BeltBlur.belt_surface_time = 0.0
	BeltBlur._belt_clock_frame = -10


func _test_read_flags() -> void:
	check(not BeltBlur.surface_clock_wall, "default BeltBlur.surface_clock_wall is false")
	check(BeltItems.clock_smooth, "default BeltItems.clock_smooth is true")
	check(GameClock.smooth_rate, "default GameClock.smooth_rate is true")

	BeltItems.read_flags(PackedStringArray(["--belt-surface-clock=wall", "--belt-clock-smooth=off"]))
	check(BeltBlur.surface_clock_wall, "--belt-surface-clock=wall sets BeltBlur.surface_clock_wall=true")
	check(not BeltItems.clock_smooth and not GameClock.smooth_rate,
		"--belt-clock-smooth=off sets clock_smooth=false and GameClock.smooth_rate=false")

	BeltItems.read_flags(PackedStringArray(["--belt-surface-clock=belt", "--belt-clock-smooth=on"]))
	check(not BeltBlur.surface_clock_wall, "--belt-surface-clock=belt restores surface_clock_wall=false")
	check(BeltItems.clock_smooth and GameClock.smooth_rate,
		"--belt-clock-smooth=on restores clock_smooth=true and GameClock.smooth_rate=true")

	BeltItems.read_flags(PackedStringArray(["--belt-clock-smooth=0"]))
	check(not BeltItems.clock_smooth and not GameClock.smooth_rate, "--belt-clock-smooth=0 disables smoothing")
	BeltItems.read_flags(PackedStringArray(["--belt-clock-smooth=false"]))
	check(not BeltItems.clock_smooth and not GameClock.smooth_rate, "--belt-clock-smooth=false disables smoothing")
	BeltItems.read_flags(PackedStringArray(["--belt-clock-smooth=true"]))
	check(BeltItems.clock_smooth and GameClock.smooth_rate, "--belt-clock-smooth=true restores smoothing")


func _test_clock_240fps_6tick_bs_cadence() -> void:
	var gc: RefCounted = ClassDB.instantiate("GameClockNative")
	check(not bool(gc.call("get_stall_lead")), "GameClockNative stall_lead defaults to false")
	gc.call("set_stall_lead", true)
	var pc: RefCounted = ClassDB.instantiate("BeltPresentClock")
	check(bool(pc.call("get_clock_align")), "BeltPresentClock clock_align defaults on")

	# Prime steady 60 UPS cadence (gap = 2.0) to settle clock rate & reserve
	var sim_k := 100.0
	for i in 12:
		gc.call("heard_sync", sim_k, 2.0, true, false, false)
		gc.call("advance", 2.0 / 60.0)
		sim_k += 2.0

	var cap_tick := sim_k - 2.0
	var tables_from := 80.0
	var bs_bursts := [6, 8, 10, 6, 7, 9, 6, 8]
	var burst_idx := 0
	var next_bs_at := cap_tick + float(bs_bursts[0])
	var t0_init := float(pc.call("compute_direct_target", float(gc.call("get_tick")), float(gc.call("get_gap")), 12.0))
	var prev_req := float(pc.call("follow", t0_init, cap_tick, tables_from))
	pc.call("mark_presented", prev_req)

	var repeats := 0
	var out_of_bounds := 0
	var bad_scale := 0
	var max_step := 0.0
	var sim_ticks_acc := 0.0
	for f in 240:
		var dt := 1.0 / 240.0
		gc.call("advance", dt)
		sim_ticks_acc += 60.0 * dt
		if sim_ticks_acc >= 2.0 - 1e-9:
			sim_ticks_acc -= 2.0
			sim_k += 2.0
			gc.call("heard_sync", sim_k, 2.0, true, false, false)
			if sim_k - 2.0 >= next_bs_at - 1e-9:
				cap_tick = next_bs_at
				burst_idx = (burst_idx + 1) % bs_bursts.size()
				next_bs_at = cap_tick + float(bs_bursts[burst_idx])

		var tgt := float(pc.call("compute_direct_target", float(gc.call("get_tick")), float(gc.call("get_gap")), 12.0))
		var req := float(pc.call("follow", tgt, cap_tick, tables_from))
		pc.call("mark_presented", req)
		var rs := float(pc.call("get_rate_scale"))
		if req <= prev_req + 1e-6:
			repeats += 1
		if req < tables_from - 1e-6 or req > cap_tick + 1e-6:
			out_of_bounds += 1
		if rs < 0.96 - 1e-6 or rs > 1.04 + 1e-6:
			bad_scale += 1
		max_step = maxf(max_step, req - prev_req)
		prev_req = req

	check(repeats == 0, "240fps + 6-10 tick bs cadence has 0 repeated ticks (repeats=%d)" % repeats)
	check(out_of_bounds == 0 and bad_scale == 0 and max_step <= 0.5,
		"240fps + bs cadence stays in [tables_from, cap_tick] with rate_scale in [0.96,1.04] (oob=%d scale=%d max_step=%.3f)" % [
			out_of_bounds, bad_scale, max_step])

	# Verify legacy clock_align=false keeps hard clamp at cap_tick - 6.0 vs clock_align=true entering (ct-6, ct]
	var pc_leg: RefCounted = ClassDB.instantiate("BeltPresentClock")
	pc_leg.call("set_clock_align", false)
	var pc_al: RefCounted = ClassDB.instantiate("BeltPresentClock")
	pc_leg.call("follow", 190.0, 200.0, 100.0)
	pc_al.call("follow", 190.0, 200.0, 100.0)
	for s in 12:
		var ct_s := 201.0 + float(s)
		pc_leg.call("follow", 190.0 + float(s) * 1.1, ct_s, 100.0)
		pc_al.call("follow", 190.0 + float(s) * 1.1, ct_s, 100.0)
	# At ct=212, lim = max(200, 200) = 200, soft_ceiling = 206.0: pushing target past 206 clamps legacy at 206.0,
	# while clock_align=true enters (206.0, 212.0] smoothly via rate steering without stalling!
	var leg1 := float(pc_leg.call("follow", 209.0, 212.0, 100.0))
	var leg2 := float(pc_leg.call("follow", 210.0, 212.0, 100.0))
	var al1 := float(pc_al.call("follow", 209.0, 212.0, 100.0))
	var al2 := float(pc_al.call("follow", 210.0, 212.0, 100.0))
	check(is_equal_approx(leg1, 206.0) and is_equal_approx(leg2, 206.0),
		"clock_align=false preserves legacy ct - 6.0 clamp (%.2f, %.2f)" % [leg1, leg2])
	check(al2 > 206.0 and al2 > al1 and al2 <= 212.0,
		"clock_align=true advances smoothly into (ct-6, ct] (%.2f -> %.2f <= 212)" % [al1, al2])


func _test_async_pipe_depth_1_lockstep() -> void:
	# Depth=0 vs Depth=1 isolation
	var draw0 := BeltLinesDraw.new()
	draw0.mode = "gpu"
	draw0.pipe_depth = 0
	var draw1 := BeltLinesDraw.new()
	draw1.mode = "gpu"
	draw1.frame_thread = true
	draw1.frame_nowait = true
	draw1.pipe_depth = 1
	root.add_child(draw0)
	root.add_child(draw1)
	check(draw0.get_pipe_depth() == 0 and draw1.get_pipe_depth() == 1,
		"pipe_depth 0 vs 1 isolation (d0=%d d1=%d)" % [draw0.get_pipe_depth(), draw1.get_pipe_depth()])

	# Double-buffered gpu_staged_[2] non-overwrite + late slot A withhold + truth_points tick isolation
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e.call("set_window", 32)
	var pieces := PackedInt64Array([95000, 4096, 8, -1, 0, 0])
	var items := PackedInt64Array([95000, 512, 950001, 1, 1])
	e.call("build", pieces, items, 100)
	var metas := PackedInt64Array([95000, 1, 4096, 8, 0, 0, -2048, 0, -4096, 0])

	draw1._cards.begin()
	draw1._cards.prepare(1)
	draw1._cards._turns[1] = true
	draw1.native.call("set_kind_full", 1, 1, 0.0, 0.07, true)
	draw1._cards._kind(1)
	draw1._cards._loading.erase(1)
	draw1.native.call("set_band_key_ready", 1, true)
	draw1.attach(e)
	draw1.set_pieces(metas)
	draw1.set_height(0.1)

	var nat: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	nat.call("set_draw_snap", true)
	nat.call("set_gpu_snap", true)
	nat.call("set_gpu_mode", true)
	nat.call("set_pipe_depth", 1)
	nat.call("set_height", 0.1)
	nat.call("attach", e)
	nat.call("set_pieces", metas)
	nat.call("set_kind_full", 1, 1, 0.0, 0.07, true)
	nat.call("set_band_key_ready", 1, true)
	draw1.native.call("capture")
	nat.call("capture")
	e.call("step_to", 120)
	draw1.native.call("capture")
	nat.call("capture")

	var sq_a := Vector3(1.0, 0.0, 1.0)
	var sq_b := Vector3(2.0, 0.0, 1.0)
	var ok_sa := bool(nat.call("gpu_stage_frame_meta", PackedInt64Array(), 101.0, false, 0, sq_a))
	var ok_sb := bool(nat.call("gpu_stage_frame_meta", PackedInt64Array(), 102.0, false, 0, sq_b))
	check(ok_sa and ok_sb and int(nat.call("get_staged_queued")) == 2,
		"double-buffered staged_[2] holds A+B without overwriting slot A (sa=%s sb=%s q=%d)" % [
			str(ok_sa), str(ok_sb), int(nat.call("get_staged_queued"))])

	nat.call("gpu_apply_staged", draw1._cards, false, 0, -1, -1)
	var pt_a := float(nat.call("get_presented_tick"))
	var ps_a := nat.call("get_presented_square") as Vector3
	var tp_a := nat.call("truth_points", PackedFloat32Array([-32.0, -4.0, 8.0, 4.0])) as Array
	var x_a := 0
	if tp_a.size() > 0:
		var pts_a := (tp_a[0] as Array)[1] as PackedInt32Array
		if pts_a.size() >= 2:
			x_a = pts_a[0]
	check(is_equal_approx(pt_a, 101.0) and ps_a.is_equal_approx(sq_a) and x_a == -(512 - 8) and int(nat.call("get_staged_queued")) == 1,
		"apply slot A leaves slot B intact & truth_points evaluates at presented_tick=101.0 (pt=%.2f x=%d q=%d)" % [
			pt_a, x_a, int(nat.call("get_staged_queued"))])

	nat.call("gpu_apply_staged", draw1._cards, false, 0, -1, -1)
	var pt_b := float(nat.call("get_presented_tick"))
	var ps_b := nat.call("get_presented_square") as Vector3
	var tp_b := nat.call("truth_points", PackedFloat32Array([-32.0, -4.0, 8.0, 4.0])) as Array
	var x_b := 0
	if tp_b.size() > 0:
		var pts_b := (tp_b[0] as Array)[1] as PackedInt32Array
		if pts_b.size() >= 2:
			x_b = pts_b[0]
	check(is_equal_approx(pt_b, 102.0) and ps_b.is_equal_approx(sq_b) and x_b == -(512 - 16) and int(nat.call("get_staged_queued")) == 0,
		"apply slot B advances cleanly to Frame N+1 (pt=%.2f x=%d sq=%s)" % [pt_b, x_b, str(ps_b)])

	# Full BeltLinesDraw pipe_depth=1 multi-frame async loop + f3d_belt_clock / f3d_belt_surface_time lockstep
	BeltBlur.surface_clock_wall = false
	BeltBlur.belt_surface_time = 0.0
	BeltBlur._belt_clock_frame = -10
	var clock_base := 100.0
	var last_surf_tick := -1.0

	var seen_pts: Array[float] = []
	var rects := PackedFloat32Array([-32.0, -4.0, 8.0, 4.0])
	var truth_mismatch := 0
	var surface_mismatch := 0
	for i in 32:
		var t_req := 100.0 + float(i) * 0.25
		draw1.frame_begin(PackedInt64Array(), t_req, null)
		if draw1._pipe_task_cpp:
			draw1.native.call("gpu_worker_wait")
		elif draw1._pipe_task >= 0:
			WorkerThreadPool.wait_for_task_completion(draw1._pipe_task)
			draw1._pipe_task = -1
		if draw1.frame_end():
			var pt := float(draw1.get_presented_tick())
			seen_pts.append(pt)
			if last_surf_tick < 0.0:
				last_surf_tick = pt
			else:
				BeltBlur.set_belt_tick_step(maxf(pt - last_surf_tick, 0.0))
				last_surf_tick = pt
			RenderingServer.global_shader_parameter_set(&"f3d_belt_clock", pt - clock_base)
			var tp: Array = draw1.truth_points(rects)
			if absf(draw1.truth_tick - pt) > 1e-5 or tp.is_empty():
				truth_mismatch += 1
			var surf_ticks := BeltBlur.belt_surface_time * 60.0
			if absf((pt - clock_base) - surf_ticks) > 1e-3 or not _global_is(&"f3d_belt_clock", pt - clock_base) or not _global_is(&"f3d_belt_surface_time", BeltBlur.belt_surface_time):
				surface_mismatch += 1
	# Drain final queued stage
	draw1.frame_begin(PackedInt64Array(), 108.0, null)
	if draw1._pipe_task >= 0:
		WorkerThreadPool.wait_for_task_completion(draw1._pipe_task)
		draw1._pipe_task = -1
	if draw1.frame_end():
		seen_pts.append(float(draw1.get_presented_tick()))

	var rep_pipe := 0
	var dbl_pipe := 0
	for k in range(1, seen_pts.size()):
		var dt_p := seen_pts[k] - seen_pts[k - 1]
		if dt_p <= 1e-6:
			rep_pipe += 1
		if dt_p > 0.35:
			dbl_pipe += 1
	check(seen_pts.size() >= 30 and rep_pipe == 0 and dbl_pipe == 0,
		"pipe_depth=1 32-frame cadence: 0 repeated ticks & 0 double-steps (n=%d rep=%d dbl=%d)" % [
			seen_pts.size(), rep_pipe, dbl_pipe])
	check(truth_mismatch == 0 and surface_mismatch == 0,
		"pipe_depth=1 lockstep: truth_tick==presented_tick & f3d_belt_clock==f3d_belt_surface_time*60 (tm=%d sm=%d)" % [
			truth_mismatch, surface_mismatch])

	# Late slot A test: while slot A worker task is genuinely still in-flight, frame_begin withholds slot B
	# and frame_end() returns false keeping presented_tick honest until slot A finishes.
	var before_late := float(draw1.get_presented_tick())
	var hold_sem := Semaphore.new()
	var hold_task_fn := func() -> void:
		hold_sem.wait()
	draw1._pipe_queued = false
	draw1._pipe_in_flight = true
	draw1._pipe_task_seq = draw1._pipe_begin_seq
	draw1._pipe_task_t = 108.25
	draw1._pipe_task_sq = Vector3(3.0, 0.0, 1.0)
	draw1._pipe_task_cam = null
	draw1._pipe_task_prep = {"want_mv": false, "mv_band": 0}
	draw1._pipe_task_cpp = false
	draw1._pipe_task = WorkerThreadPool.add_task(hold_task_fn, true, "late slot A test")
	draw1.frame_begin(PackedInt64Array(), 108.5, null)
	check(draw1._pipe_in_flight and not draw1._pipe_queued and is_equal_approx(draw1._pipe_task_t, 108.25),
		"late slot A busy at frame_begin withholds slot B (t=%.2f queued=%s)" % [draw1._pipe_task_t, str(draw1._pipe_queued)])
	var late_ok := draw1.frame_end()
	var after_late := float(draw1.get_presented_tick())
	check(not late_ok and is_equal_approx(after_late, before_late),
		"late slot A keeps frame_end=false and presented_tick honest (ok=%s %.3f==%.3f)" % [str(late_ok), after_late, before_late])
	hold_sem.post()
	if draw1._pipe_task_cpp:
		draw1.native.call("gpu_worker_wait")
		draw1._pipe_task_cpp = false
	elif draw1._pipe_task >= 0:
		WorkerThreadPool.wait_for_task_completion(draw1._pipe_task)
		draw1._pipe_task = -1
	draw1._pipe_in_flight = false
	draw1.frame_end()

	# Headless cadence (no frame_end() between frame_begin() calls): pipe_depth=1 consumes queued frames at frame_begin() without deadlocking.
	var hl_start := float(draw1.get_presented_tick())
	var hl_pts: Array[float] = []
	for i in 6:
		var hl_req := 109.0 + float(i) * 0.25
		draw1.frame_begin(PackedInt64Array(), hl_req, null)
		if draw1._pipe_task_cpp:
			draw1.native.call("gpu_worker_wait")
		elif draw1._pipe_task >= 0:
			WorkerThreadPool.wait_for_task_completion(draw1._pipe_task)
			draw1._pipe_task = -1
		var pt_now := float(draw1.get_presented_tick())
		if hl_pts.is_empty() or pt_now > hl_pts.back() + 1e-6:
			hl_pts.append(pt_now)
	draw1.frame_end()
	var hl_end := float(draw1.get_presented_tick())
	check(hl_end > hl_start + 0.5 and hl_pts.size() >= 3 and draw1.item_count() > 0,
		"pipe_depth=1 without intervening frame_end() consumes queued frames at frame_begin() (%.2f -> %.2f, steps=%d, items=%d)" % [
			hl_start, hl_end, hl_pts.size(), draw1.item_count()])

	draw0.clear()
	draw1.clear()
	draw0.queue_free()
	draw1.queue_free()
	BeltBlur.belt_surface_time = 0.0
	BeltBlur._belt_clock_frame = -10


func _test_stall_1000ms_bounded_recovery() -> void:
	# GameClockNative distinguishes real save-load/rewind (> 300 / < -60) from 1,000 ms (60..180 tick) stalls.
	var gc: RefCounted = ClassDB.instantiate("GameClockNative")
	gc.call("heard_sync", 1000.0, 2.0, true, false, false)
	check(is_equal_approx(float(gc.call("get_tick")), 1000.0), "GameClockNative primes tick=1000")
	gc.call("heard_sync", 1062.0, 2.0, true, false, false)
	check(is_equal_approx(float(gc.call("get_tick")), 1000.0),
		"GameClockNative does NOT hard-snap on 1,000 ms (62-tick) stall (got %.2f)" % float(gc.call("get_tick")))
	gc.call("heard_sync", 1180.0, 2.0, true, false, false)
	check(is_equal_approx(float(gc.call("get_tick")), 1000.0),
		"GameClockNative does NOT hard-snap on 180-tick (<= 300) stall (got %.2f)" % float(gc.call("get_tick")))
	gc.call("heard_sync", 1500.0, 2.0, true, false, false)
	check(is_equal_approx(float(gc.call("get_tick")), 1500.0),
		"GameClockNative DOES snap on real >300-tick forward jump (got %.2f)" % float(gc.call("get_tick")))
	gc.call("set_newest", 800.0)
	gc.call("heard_sync", 900.0, 2.0, true, false, false)
	check(is_equal_approx(float(gc.call("get_tick")), 900.0),
		"GameClockNative DOES snap on real < tick - 60 rewind (got %.2f)" % float(gc.call("get_tick")))

	# Default stall_lead=false never lets advance() extrapolate past newest_
	var gc_def: RefCounted = ClassDB.instantiate("GameClockNative")
	gc_def.call("heard_sync", 100.0, 2.0, true, false, false)
	var drawn_def := float(gc_def.call("advance", 0.25))
	check(drawn_def <= 100.0 + 1e-6, "GameClockNative default stall_lead=false caps drawn <= newest (%.3f <= 100)" % drawn_def)

	# BeltPresentClock bounds single-frame recovery to <= 4.0 ticks/frame after a 70-tick stall
	var pc: RefCounted = ClassDB.instantiate("BeltPresentClock")
	var tables_from := 950.0
	var req := float(pc.call("follow", 1000.0, 1012.0, tables_from))
	var max_step := 0.0
	var min_step := 9999.0
	var bounds_ok := true
	for f in 40:
		var next_r := float(pc.call("follow", 1070.0, 1082.0, tables_from))
		var st := next_r - req
		max_step = maxf(max_step, st)
		min_step = minf(min_step, st)
		if next_r < tables_from - 1e-6 or next_r > 1082.0 + 1e-6:
			bounds_ok = false
		req = next_r
	check(max_step <= 4.0 + 1e-5 and min_step >= -1e-6 and bounds_ok and absf(req - 1070.0) < 0.01,
		"BeltPresentClock recovers 70-tick stall at <=4.0 ticks/frame with 0 hard snaps (max=%.3f min=%.3f end=%.2f)" % [
			max_step, min_step, req])


func _test_ct_stall_sustained_excess_catchup() -> void:
	var pc: RefCounted = ClassDB.instantiate("BeltPresentClock")
	var draw_def := BeltLinesDraw.new()
	check(is_equal_approx(float(pc.call("get_draw_catchup")), 12.0) and is_equal_approx(draw_def.draw_catchup, 12.0),
		"draw_catchup defaults to 12.0 in BeltPresentClock and BeltLinesDraw (pc=%.1f gd=%.1f)" % [
			float(pc.call("get_draw_catchup")), draw_def.draw_catchup])
	draw_def.free()

	# 1. 24t ct stall past target (36t ct freeze from ct=tgt+12): BeltPresentClock clears inflated fc_delay_ cleanly back near target within ~120-130 frames.
	var tables_from := 900.0
	var tgt := 1000.0
	var ct := 1012.0
	var prev_req := float(pc.call("follow", tgt, ct, tables_from))
	for _i in 24:
		tgt += 1.0
		ct = tgt + 12.0
		prev_req = float(pc.call("follow", tgt, ct, tables_from))
	check(float(pc.call("get_delay")) < 0.01, "24t stall setup: steady delay near 0 (%.3f)" % float(pc.call("get_delay")))

	# Stall ct at current value while tgt advances 36t (12t lead + 24t deficit -> fc_delay_ = 24t)
	var ct_stalled := ct
	for _i in 36:
		tgt += 1.0
		prev_req = float(pc.call("follow", tgt, ct_stalled, tables_from))
	var inflated_delay := float(pc.call("get_delay"))
	check(inflated_delay >= 23.5, "24t ct stall inflates fc_delay_ to ~24t (got %.2f)" % inflated_delay)

	# Resume ct and run 135 frames (~120 window + <= 4t/frame catchup steps)
	var max_step := 0.0
	var min_step := 9999.0
	var bounds_ok := true
	var frames_to_clear := -1
	for f in 135:
		tgt += 1.0
		ct = tgt + 12.0
		var req := float(pc.call("follow", tgt, ct, tables_from))
		var st := req - prev_req
		max_step = maxf(max_step, st)
		min_step = minf(min_step, st)
		if req < tables_from - 1e-6 or req > ct + 1e-6:
			bounds_ok = false
		prev_req = req
		if frames_to_clear < 0 and float(pc.call("get_delay")) <= 0.5 and absf(req - tgt) <= 0.5:
			frames_to_clear = f + 1
	check(frames_to_clear > 0 and frames_to_clear <= 135,
		"24t ct stall clears inflated fc_delay_ cleanly back near target (cleared_in=%d, delay=%.3f, err=%.3f)" % [
			frames_to_clear, float(pc.call("get_delay")), absf(prev_req - tgt)])
	check(max_step <= 4.0 + 1e-5 and min_step >= -1e-6 and bounds_ok,
		"24t ct stall catchup stays bounded (max_step=%.3f min_step=%.3f bounds=%s)" % [
			max_step, min_step, str(bounds_ok)])

	# 2. Sub-draw_catchup (10t <= 12t) sustained excess at 240fps (step=0.25): drains after FC_WINDOW/2 instead of ratcheting.
	var pc_sus: RefCounted = ClassDB.instantiate("BeltPresentClock")
	var pc_off: RefCounted = ClassDB.instantiate("BeltPresentClock")
	pc_off.call("set_draw_catchup", -1.0)
	var t2 := 2000.0
	var ct2 := 2012.0
	pc_sus.call("follow", t2, ct2, 1900.0)
	pc_off.call("follow", t2, ct2, 1900.0)
	for _i in 80:
		t2 += 0.25
		ct2 = t2 + 12.0
		pc_sus.call("follow", t2, ct2, 1900.0)
		pc_off.call("follow", t2, ct2, 1900.0)
	var ct2_stalled := ct2
	for _i in 88:
		t2 += 0.25
		pc_sus.call("follow", t2, ct2_stalled, 1900.0)
		pc_off.call("follow", t2, ct2_stalled, 1900.0)
	check(float(pc_sus.call("get_delay")) >= 9.5, "10t stall inflates delay (~10t, got %.2f)" % float(pc_sus.call("get_delay")))
	# Resume ct2 and flush the 120-frame peak window, then run 90 frames past FC_WINDOW/2
	for _i in 120:
		t2 += 0.25
		ct2 = t2 + 12.0
		pc_sus.call("follow", t2, ct2, 1900.0)
		pc_off.call("follow", t2, ct2, 1900.0)
	var prev_sus := float(pc_sus.call("get_req_tick"))
	var sus_max_step := 0.0
	for _i in 90:
		t2 += 0.25
		ct2 = t2 + 12.0
		var r_sus := float(pc_sus.call("follow", t2, ct2, 1900.0))
		pc_off.call("follow", t2, ct2, 1900.0)
		sus_max_step = maxf(sus_max_step, r_sus - prev_sus)
		prev_sus = r_sus
	var d_sus := float(pc_sus.call("get_delay"))
	var d_off := float(pc_off.call("get_delay"))
	check(d_sus <= 4.0 and d_off > 6.0 and sus_max_step <= 4.0 + 1e-5,
		"sustained-excess drains 10t excess past FC_WINDOW/2 (on=%.2f off=%.2f max_step=%.3f)" % [d_sus, d_off, sus_max_step])


func _initialize() -> void:
	_test_game_clock_smooth()
	_test_belt_surface_scroll()
	_test_presented_clock()
	_test_read_flags()
	_test_clock_240fps_6tick_bs_cadence()
	_test_async_pipe_depth_1_lockstep()
	_test_stall_1000ms_bounded_recovery()
	_test_ct_stall_sustained_excess_catchup()
	print("BELT CLOCK SYNC FAILS: %d" % fails)
	quit(1 if fails > 0 else 0)
