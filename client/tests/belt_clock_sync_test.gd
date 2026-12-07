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


func _initialize() -> void:
	_test_game_clock_smooth()
	_test_belt_surface_scroll()
	_test_read_flags()
	print("BELT CLOCK SYNC FAILS: %d" % fails)
	quit(1 if fails > 0 else 0)
