extends SceneTree
## GameClockNative and FrameBudgetNative verification + benchmarks.
##
##   godot --headless --audio-driver Dummy --path client -s res://tests/clock_budget_native_test.gd

const GameClock := preload("res://scripts/world/game_clock.gd")
const FrameBudget := preload("res://scripts/world/frame_budget.gd")
const MomentHold := preload("res://scripts/world/moment_hold.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

var fails := 0
var checked := 0


func check(cond: bool, what: String) -> void:
	checked += 1
	if not ok_bool(cond):
		fails += 1
		if fails <= 20:
			print("FAIL: ", what)


func ok_bool(cond: bool) -> bool:
	return cond


func _feed_clock(clock: Variant, k: float, ups: float, seconds: float, dt := 0.05) -> float:
	var steps := int(round(seconds / dt))
	for _i in steps:
		clock.advance(dt)
		k += ups * dt
		clock.heard(k)
	return k


func _test_game_clock() -> void:
	check(NativeLibrary.ensure() and ClassDB.class_exists(&"GameClockNative"),
		"GameClockNative class is registered")

	var smooth_was := GameClock.smooth_rate
	var resync_was := GameClock.resync
	var hold_was := MomentHold.on

	# Direct GameClockNative basics
	var nat: RefCounted = ClassDB.instantiate(&"GameClockNative")
	check(nat.tick == -1.0 and nat.newest == -1.0 and nat.gap == 2.0 and nat.rate == 60.0 and nat.ease == 0.25,
		"GameClockNative initial properties match GDScript defaults")
	check(nat.advance(0.05) == -1.0, "advance() before first heard() returns -1.0")
	nat.heard(100.0, 4.0)
	check(nat.tick == 100.0 and nat.newest == 100.0 and nat.gap == 4.0 and nat.gap_goal() == 4.0,
		"first heard() sets tick, newest, gap, gap_goal")
	# Stale packet ignored
	nat.heard(99.0, 2.0)
	check(nat.newest == 100.0 and nat.gap == 4.0, "stale heard(k <= newest) is ignored")

	# Gap easing: up (slowed by ease) vs down (at 1.0x rate)
	nat.heard(104.0, 20.0)
	check(nat.gap_goal() == 20.0 and nat.gap == 4.0, "gap_goal set to 20.0 without instant jump")
	nat.advance(0.1)
	# delta * rate * ease = 0.1 * 60 * 0.25 = 1.5 -> gap = 5.5
	check(is_equal_approx(nat.gap, 5.5), "gap eases up at ease=0.25 (%f)" % nat.gap)
	nat.heard(110.0, 2.0)
	check(nat.gap_goal() == 2.0, "shorter period sets lower gap_goal")
	nat.advance(0.05)
	# delta * rate * 1.0 = 0.05 * 60 * 1.0 = 3.0 -> 5.5 -> 2.5
	check(is_equal_approx(nat.gap, 2.5), "gap eases down at 1.0x rate (%f)" % nat.gap)

	# tick_heard preserves gap and gap_goal
	var th := GameClock.new()
	th.heard(500.0, 12.0)
	th.heard(512.0, 16.0)
	var gg_before := th.gap_goal()
	th.advance(0.05)
	var g_before := th.gap
	th.tick_heard(515.0)
	check(th.newest == 515.0 and th.gap_goal() == gg_before and th.gap == g_before,
		"tick_heard updates newest without clobbering gap or gap_goal")

	# tick_heard when tick < 0 delegates to heard(k, 2.0)
	var th0 := GameClock.new()
	th0.tick_heard(42.0)
	check(th0.tick == 42.0 and th0.gap == 2.0, "initial tick_heard sets tick and gap=2.0")

	# MomentHold stops advance() and prevents jump snap on heard()/tick_heard()
	MomentHold.on = false
	var mh := GameClock.new()
	mh.heard(1000.0, 2.0)
	var drawn0 := mh.advance(0.05)
	MomentHold.on = true
	var drawn_hold := mh.advance(0.25)
	check(is_equal_approx(drawn_hold, mh.tick - mh.gap * GameClock.DELAY_SENDS) and drawn_hold < drawn0 + 4.0,
		"MomentHold.on freezes advance() at tick - gap * DELAY_SENDS")
	var tick_before_jump := mh.tick
	mh.heard(2000.0, 2.0)
	check(mh.tick == tick_before_jump and mh.newest == 2000.0,
		"MomentHold.on prevents jump snap in heard()")
	mh.tick_heard(2500.0)
	check(mh.tick == tick_before_jump and mh.newest == 2500.0,
		"MomentHold.on prevents jump snap in tick_heard()")
	MomentHold.on = false
	mh.heard(2600.0, 2.0)
	check(mh.tick == 2600.0, "turning MomentHold off allows jump snap again")

	# Rate smoothing + resync via GameClock wrapper
	GameClock.smooth_rate = true
	GameClock.resync = true
	var rc := GameClock.new()
	rc.heard(1000.0)
	var k := _feed_clock(rc, 1000.0, 15.0, 1.05)
	k = _feed_clock(rc, k, 60.0, 5.0)
	check(absf(rc.rate - 60.0) < 3.0, "resync recovers from 15 UPS join backlog to ~60 within 5s (got %.2f)" % rc.rate)

	# Slowdown resync
	var sc := GameClock.new()
	sc.heard(1000.0)
	k = _feed_clock(sc, 1000.0, 60.0, 4.0)
	k = _feed_clock(sc, k, 30.0, 5.0)
	check(absf(sc.rate - 30.0) < 3.0, "resync tracks real slowdown to 30 UPS (got %.2f)" % sc.rate)

	# Stall guard (span > 2.0)
	var st := GameClock.new()
	st.heard(1000.0)
	st.advance(2.5)
	st.heard(1005.0)
	check(is_equal_approx(st.rate, 60.0), "span > 2.0 stall guard keeps rate at 60.0 (got %.2f)" % st.rate)

	GameClock.smooth_rate = smooth_was
	GameClock.resync = resync_was
	MomentHold.on = hold_was


func _test_frame_budget() -> void:
	check(NativeLibrary.ensure() and ClassDB.class_exists(&"FrameBudgetNative"),
		"FrameBudgetNative class is registered")

	var shared_was := FrameBudget.shared
	var belts_was := FrameBudget.belts_first
	var far_boost_was := FrameBudget.far_priority_boost
	var hard_was := FrameBudget.hard_cap
	var red_was := FrameBudget.reduce_floors
	var floor_was := FrameBudget.floor_cap
	var spent_was := FrameBudget.spent_aware
	var pred_was := FrameBudget.predict
	var joint_was := FrameBudget.stream_joint
	var boost_was := FrameBudget.boost
	var nodl_was := FrameBudget.test_no_deadline
	var other_was := FrameBudget.test_other_usec

	# 1. shared=false returns full scaled slice
	FrameBudget.reset()
	FrameBudget.shared = false
	FrameBudget.boost = false
	check(FrameBudget.grant(&"build") == 6000 and FrameBudget.grant(&"messages", 2) == 8000,
		"shared=false returns own slice * scale")
	FrameBudget.boost = true
	check(FrameBudget.grant(&"build") == 6000 * FrameBudget.BOOST,
		"boost=true multiplies slice by BOOST")
	FrameBudget.boost = false

	# 2. Priority, LOW_RESERVE, starvation
	FrameBudget.shared = true
	FrameBudget.reset()
	FrameBudget.test_no_deadline = true
	FrameBudget.test_other_usec = 6000
	FrameBudget.waiting(&"messages", 10)
	FrameBudget.waiting(&"build", 5)
	FrameBudget.waiting(&"wires", 5)
	check(FrameBudget.grant(&"wires") == 0, "wires blocked while higher-priority systems wait")
	var gm := FrameBudget.grant(&"messages")
	FrameBudget.spent(&"messages", gm, 0)
	var gb := FrameBudget.grant(&"build")
	check(gb > 0, "build gets grant after messages finish (%d)" % gb)
	FrameBudget.spent(&"build", 6000, 5)
	var starved_max := 0
	for _i in FrameBudget.STARVE_FRAMES:
		FrameBudget.test_next_frame()
		FrameBudget.spent(&"build", 6000, 5)
		starved_max = maxi(starved_max, FrameBudget.grant(&"wires"))
	check(starved_max == FrameBudget.MIN_SLICE,
		"starved system gets MIN_SLICE after STARVE_FRAMES (%d)" % starved_max)

	# 3. Reducers + floor_cap
	FrameBudget.reset()
	FrameBudget.hard_cap = true
	FrameBudget.reduce_floors = true
	FrameBudget.floor_cap = true
	FrameBudget.belts_first = true
	FrameBudget.test_no_deadline = false
	FrameBudget.test_other_usec = 60000
	FrameBudget.spent(&"pick", 6000, 0)
	for s: StringName in [&"messages", &"lanes", &"states", &"terrain", &"blueprint", &"build", &"hydrate", &"models", &"unload", &"pipelines", &"lods", &"belt_lods", &"shadows", &"far_decide", &"far_collect", &"far_install"]:
		FrameBudget.waiting(s, 20)
	var msg_g := FrameBudget.grant(&"messages")
	var norm_sum := 0
	for s: StringName in [&"lanes", &"states", &"terrain", &"blueprint", &"build", &"hydrate", &"models", &"unload", &"pipelines"]:
		norm_sum += FrameBudget.grant(s)
	var red_sum := 0
	for s: StringName in [&"lods", &"belt_lods", &"shadows", &"far_decide", &"far_collect", &"far_install"]:
		red_sum += FrameBudget.grant(s)
	check(msg_g >= 1000 and norm_sum + red_sum <= FrameBudget.FLOOR_TOTAL_MAX and red_sum >= FrameBudget.REDUCER_RESERVE_MIN,
		"floor_cap preserves messages (%d), caps total (%d <= %d), reserves reducers (%d >= %d)" % [msg_g, norm_sum + red_sum, FrameBudget.FLOOR_TOTAL_MAX, red_sum, FrameBudget.REDUCER_RESERVE_MIN])

	# 4. far_urgent + far_priority_boost
	FrameBudget.reset()
	FrameBudget.test_no_deadline = true
	FrameBudget.test_other_usec = 0
	FrameBudget.far_priority_boost = true
	FrameBudget.far_urgent = true
	FrameBudget.waiting(&"far_collect", 3)
	var fc_urgent := FrameBudget.grant(&"far_collect")
	check(fc_urgent >= 600 and fc_urgent <= 2000, "far_urgent raises far_collect slice/floor (%d)" % fc_urgent)

	# 5. stream_joint + joint_defer + joint_went
	FrameBudget.reset()
	FrameBudget.stream_joint = true
	FrameBudget.test_no_deadline = true
	FrameBudget.test_other_usec = 0
	FrameBudget.test_spent_other_usec = 0
	FrameBudget.grant(&"messages")
	FrameBudget.spent(&"messages", 3000, 0)
	FrameBudget.waiting(&"build", 5)
	var jb := FrameBudget.grant(&"build")
	check(jb == 500 and bool(FrameBudget.joint_clipped.get(&"build", false)),
		"stream_joint clips build to remainder/floor (%d)" % jb)
	var now := Time.get_ticks_usec()
	check(FrameBudget.joint_defer(&"build", now, 500, 2000), "joint_defer defers oversized build")
	FrameBudget.joint_went(&"build")
	var defers := 0
	for _i in FrameBudget.STARVE_FRAMES + 5:
		if FrameBudget.joint_defer(&"build", now, 500, 2000):
			defers += 1
		else:
			break
	check(defers == FrameBudget.STARVE_FRAMES, "joint_defer caps consecutive defers at STARVE_FRAMES (%d)" % defers)

	# 6. predict: item_est, note_item, fits, _item_ema direct access
	FrameBudget.reset()
	FrameBudget.predict = true
	check(FrameBudget.item_est(&"wires") == 0, "item_est is 0 initially")
	FrameBudget.note_item(&"wires", 1000)
	FrameBudget.note_item(&"wires", 3000)
	check(FrameBudget.item_est(&"wires") == 2000, "note_item rises halfway toward slow item (%d)" % FrameBudget.item_est(&"wires"))
	FrameBudget.note_item(&"wires", 0)
	check(FrameBudget.item_est(&"wires") == 1800, "note_item decays by ITEM_EMA=0.1 (%d)" % FrameBudget.item_est(&"wires"))
	FrameBudget._item_ema["terrain"] = 10000000.0
	check(FrameBudget.item_est(&"terrain") == 10000000, "direct _item_ema write visible to item_est")
	var t_now := Time.get_ticks_usec()
	check(FrameBudget.fits(t_now, 100, 0, 99999), "fits() always allows first item (done=0)")
	check(not FrameBudget.fits(t_now, 100, 1, 500), "fits() blocks second item exceeding allow")

	# 7. queued direct access + snapshot + frame_end
	FrameBudget.reset()
	FrameBudget.queued[&"lods"] = 7
	FrameBudget.test_no_deadline = true
	FrameBudget.test_other_usec = 3000
	var g_lods := FrameBudget.grant(&"lods")
	FrameBudget.spent(&"lods", g_lods, 2)
	var snap := FrameBudget.snapshot()
	check(snap.has("pool") and snap.has(&"lods") and int(snap[&"lods"][2]) == 2,
		"queued direct write + snapshot() consistent (%s)" % [snap])
	FrameBudget.frame_end()
	check(FrameBudget._end_frame == Engine.get_process_frames(), "frame_end() updates _end_frame")

	FrameBudget.reset()
	FrameBudget.shared = shared_was
	FrameBudget.belts_first = belts_was
	FrameBudget.far_priority_boost = far_boost_was
	FrameBudget.hard_cap = hard_was
	FrameBudget.reduce_floors = red_was
	FrameBudget.floor_cap = floor_was
	FrameBudget.spent_aware = spent_was
	FrameBudget.predict = pred_was
	FrameBudget.stream_joint = joint_was
	FrameBudget.boost = boost_was
	FrameBudget.test_no_deadline = nodl_was
	FrameBudget.test_other_usec = other_was


func _bench() -> void:
	# GameClockNative direct vs GameClock wrapper
	var nat_clock: RefCounted = ClassDB.instantiate(&"GameClockNative")
	nat_clock.heard(1000.0, 2.0)
	var t0 := Time.get_ticks_usec()
	var k := 1000.0
	for _i in 50000:
		nat_clock.advance(0.016667)
		k += 1.0
		nat_clock.heard(k, 2.0)
	var dt_clock_nat := Time.get_ticks_usec() - t0

	var gd_clock := GameClock.new()
	gd_clock.heard(1000.0, 2.0)
	t0 = Time.get_ticks_usec()
	k = 1000.0
	for _i in 50000:
		gd_clock.advance(0.016667)
		k += 1.0
		gd_clock.heard(k, 2.0)
	var dt_clock_wrap := Time.get_ticks_usec() - t0

	# FrameBudgetNative direct vs FrameBudget static wrapper (10,000 frames x 4 grants/spents)
	var nat_fb: RefCounted = ClassDB.instantiate(&"FrameBudgetNative")
	nat_fb.test_no_deadline = true
	nat_fb.test_other_usec = 5000
	t0 = Time.get_ticks_usec()
	for _f in 10000:
		nat_fb.test_next_frame()
		var gm: int = nat_fb.grant(&"messages")
		nat_fb.spent(&"messages", gm, 0)
		var gb: int = nat_fb.grant(&"build")
		nat_fb.spent(&"build", gb, 2)
		var gl: int = nat_fb.grant(&"lods")
		nat_fb.spent(&"lods", gl, 1)
		nat_fb.item_est(&"messages", "ents")
		nat_fb.note_item(&"messages", 200, "ents")
	var dt_fb_nat := Time.get_ticks_usec() - t0

	var shared_was := FrameBudget.shared
	var nodl_was := FrameBudget.test_no_deadline
	var other_was := FrameBudget.test_other_usec
	FrameBudget.reset()
	FrameBudget.shared = true
	FrameBudget.test_no_deadline = true
	FrameBudget.test_other_usec = 5000
	t0 = Time.get_ticks_usec()
	for _f in 10000:
		FrameBudget.test_next_frame()
		var gm := FrameBudget.grant(&"messages")
		FrameBudget.spent(&"messages", gm, 0)
		var gb := FrameBudget.grant(&"build")
		FrameBudget.spent(&"build", gb, 2)
		var gl := FrameBudget.grant(&"lods")
		FrameBudget.spent(&"lods", gl, 1)
		FrameBudget.item_est(&"messages", "ents")
		FrameBudget.note_item(&"messages", 200, "ents")
	var dt_fb_wrap := Time.get_ticks_usec() - t0
	FrameBudget.reset()
	FrameBudget.shared = shared_was
	FrameBudget.test_no_deadline = nodl_was
	FrameBudget.test_other_usec = other_was

	print("BENCH GameClock 50k (heard+advance): native=%.2f ms, wrapper=%.2f ms" % [dt_clock_nat / 1000.0, dt_clock_wrap / 1000.0])
	print("BENCH FrameBudget 10k frames (3 grants+spents+predict): native=%.2f ms, wrapper=%.2f ms" % [dt_fb_nat / 1000.0, dt_fb_wrap / 1000.0])


## What building is granted when the frame's scripts are far past their time and all that asks before it takes its floor;
## the last frames took `lengths` ms.
func _late_build(lengths: Array, due := false) -> int:
	FrameBudget.reset()
	FrameBudget.world_due = due
	FrameBudget.test_other_usec = 250000
	FrameBudget.test_no_deadline = false
	for ms: int in lengths:
		FrameBudget.late_note(ms * 1000)
	FrameBudget.test_next_frame()
	for sys: StringName in [&"states", &"terrain", &"models", &"effects"]:
		FrameBudget.waiting(sys, 5)
		FrameBudget.grant(sys)
	FrameBudget.waiting(&"build", 32)
	return FrameBudget.grant(&"build")


## --late-frame-share: chunks are built on a PC whose every frame is late too.
func _test_late_share() -> void:
	var share_was := FrameBudget.late_share
	var other_was := FrameBudget.test_other_usec
	var nodl_was := FrameBudget.test_no_deadline
	FrameBudget.late_share = false
	var floors := _late_build([280, 300, 290, 285])
	check(floors <= 1000, "late: without the share building has a crumb of a frame of 280 ms (%d us)" % floors)
	FrameBudget.late_share = true
	var got := _late_build([280, 300, 290, 285])
	check(got == 22400, "late: with it 8%% of the shortest of the last frames (%d us)" % got)
	check(_late_build([16, 17, 290, 16]) == floors, "late: one long frame among short ones is a hitch, nothing changes")
	check(_late_build([33, 40, 50, 45]) == floors, "late: at 20 frames a second and more nothing changes")
	check(_late_build([280, 300, 290]) == floors, "late: nor before four frames are known")
	# The view not filled yet, frames of 34-60 ms (the Second PC's first start).
	var most := int(FrameBudget.SYSTEMS[&"build"][1])
	check(_late_build([34, 60, 35, 50]) == floors, "due: building has a crumb of such frames once the view is there")
	check(_late_build([34, 60, 35, 50], true) == most, "due: its whole slice while the view isn't")
	FrameBudget.waiting(&"messages", 3000)
	check(FrameBudget.grant(&"messages", 1, true) == 2 * int(FrameBudget.SYSTEMS[&"messages"][1]), "due: messages behind get twice theirs")
	check(_late_build([16, 17, 17, 16], true) == floors, "due: nothing changes at 60 frames a second")
	check(_late_build([280, 300, 290, 285], true) == 22400, "due: the share of a long frame where that is more")
	FrameBudget.late_share = false
	check(_late_build([34, 60, 35, 50], true) == floors, "due: --late-frame-share=off, as before")
	FrameBudget.late_share = share_was
	FrameBudget.reset()
	FrameBudget.test_other_usec = other_was
	FrameBudget.test_no_deadline = nodl_was


func _initialize() -> void:
	_test_game_clock()
	_test_frame_budget()
	_test_late_share()
	_bench()
	print("clock_budget_native_test: %d checked, %d failures" % [checked, fails])
	quit(1 if fails > 0 else 0)
