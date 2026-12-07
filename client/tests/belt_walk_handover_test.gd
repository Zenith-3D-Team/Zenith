extends SceneTree
## (--belt-walk-handover, G1c Client Fix C1) Verifies:
## 1) Default-OFF preservation (`Job.walk_handover == false`, `BeltSimNative.walk_handover == false`,
##    `BeltDrawNative.walk_handover == false`), and CLI/live wiring via `--belt-walk-handover`.
## 2) Early spawn of newly-loaded `sl` items when `t0 > now` (`show_at == now` instead of holding in
##    `waiting` until `_drawn >= t0`), and normal holding once the lane is no longer newly loaded.
## 3) `BeltDrawNative._keep_or_drop` preserves `kept` items inside `sq` before their lane's snapshot
##    is applied, and drops them once the snapshot applies.
## 4) `BeltSimNative.set_lane_at` skips `far_load_quantum` deferral for lanes inside `_win + 16`
##    (`WIN_WALK_PAD = 16`), while still deferring lanes outside `_win + 16`.
## 5) `BeltItems._apply` keeps `handover_square` strictly monotonic from `square_ticks` (`applied_t` matched,
##    never shrunk by `unapplied_lanes`; holds `square_ticks[0][1]` before `square_ticks[0][0]`), `_apply_early`
##    erases `kept` on promotion, `_apply_check` marks agreed checks, and `_keep_or_drop` drops stale `kept`
##    when the lane already has a live drawn item.
##   godot --headless --audio-driver Dummy --path client --log-file <abs>/godot.log -s res://tests/belt_walk_handover_test.gd

const BeltSim := preload("res://scripts/world/belt_sim.gd")
const BeltItems := preload("res://scripts/world/belt_items.gd")
const BeltGroups := preload("res://scripts/world/belt_groups.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

var fails := 0
var checks := 0


func check(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		fails += 1
		printerr("FAIL: ", what)


class FakeLanes extends Node:
	var calls: Array = []
	var distance := 0
	var chunks_ver := 0
	var near := 0

	func sim_radius() -> int:
		return 0

	func draw_window() -> int:
		return 0

	func built_chunks() -> Dictionary:
		return {}

	func tiles_for(_c: Dictionary) -> Dictionary:
		return {}

	func set_near_3d_exhausted(_v: bool) -> void:
		pass

	func take_snapshots(_s: Array) -> void:
		pass

	func hand_over(sq: Vector3, held: Dictionary, unknown: Array) -> void:
		calls.append([sq, held.duplicate(), unknown.duplicate()])


func _lane_meta(x0_tiles: int, y0_tiles: int) -> PackedInt32Array:
	var x0 := x0_tiles * 256
	var xm := x0 + 128
	var x1 := x0 + 256
	var y := y0_tiles * 256
	return PackedInt32Array([BeltSim.STRAIGHT, 256, 8, x1, y, xm, y, x0, y])


func _initialize() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_exists("BeltSimNative") or not ClassDB.class_exists("BeltDrawNative"):
		printerr("FAIL: native BeltSimNative / BeltDrawNative not loaded")
		quit(1)
		return
	_test_defaults_and_flags()
	_test_early_spawn()
	_test_keep_or_drop_before_snapshot()
	_test_far_load_quantum_pad()
	_test_apply_handover_square_clamp()
	_test_verify_snapshot_marking()
	_test_drop_lane_filters_loaded()
	_test_off_keeps_nothing()
	_test_applied_t_negative_clamps()
	_test_square_ticks_seeding()
	_test_early_promotes_kept_erasing_kept()
	_test_keep_or_drop_live_lane_drops_kept()
	_test_gd_refuses()
	print("belt_walk_handover_test: %d checks, %d failures" % [checks, fails])
	quit(1 if fails > 0 else 0)


func _test_defaults_and_flags() -> void:
	check(not BeltItems.Job.walk_handover, "default OFF: Job.walk_handover is false")
	check(not BeltItems.live_in_use("walk_handover"), "default OFF: live_in_use('walk_handover') is false")
	var sim_def: RefCounted = ClassDB.instantiate("BeltSimNative")
	var draw_def: RefCounted = ClassDB.instantiate("BeltDrawNative")
	check(sim_def.get("walk_handover") == false, "default OFF: BeltSimNative.walk_handover is false")
	check(draw_def.get("walk_handover") == false, "default OFF: BeltDrawNative.walk_handover is false")

	BeltItems.read_flags(PackedStringArray(["--belt-walk-handover"]))
	check(BeltItems.Job.walk_handover, "flag --belt-walk-handover enables Job.walk_handover")
	var st_on: RefCounted = BeltItems.State.new()
	check(st_on.sim.get("walk_handover") == true, "State._init pushes walk_handover=true to BeltSimNative")
	check(st_on.draw.get("walk_handover") == true, "State._init pushes walk_handover=true to BeltDrawNative")

	BeltItems.read_flags(PackedStringArray(["--belt-walk-handover=off"]))
	check(not BeltItems.Job.walk_handover, "flag --belt-walk-handover=off disables Job.walk_handover")


func _test_early_spawn() -> void:
	var key := 801
	var meta := _lane_meta(0, 0)
	var known := {1: [Vector3.ZERO, false, 0.07, 0]}

	# Off: item on newly-loaded lane with t0 > now stays in waiting until _drawn >= t0.
	var sim_off: RefCounted = ClassDB.instantiate("BeltSimNative")
	var draw_off: RefCounted = ClassDB.instantiate("BeltDrawNative")
	draw_off.set_sim(sim_off)
	sim_off.set_lane(key, BeltSim.STRAIGHT, 256, 8, Vector2i(256, 0), Vector2i(128, 0), Vector2i(0, 0), 0, 0)
	draw_off.set_lane(key, meta)
	sim_off.step_to(100)
	sim_off.take_changes()
	sim_off.load_lane(key, 105, PackedInt64Array([777, 1, 128, 1]))
	sim_off.step_to(106)
	var ch_off: Dictionary = sim_off.take_changes()
	draw_off.run_job(ch_off, {"fold": 100.0, "base": 0.0, "known": known, "view_all": true, "early": true, "later_tick": true, "walk_handover": false})
	check(not draw_off.has_item(777), "walk_handover=false: newly-loaded sl item at t0=105 > now=100 waits")

	# On: newly-loaded lane spawns item immediately with show_at == now.
	var sim_on: RefCounted = ClassDB.instantiate("BeltSimNative")
	var draw_on: RefCounted = ClassDB.instantiate("BeltDrawNative")
	draw_on.set_sim(sim_on)
	draw_on.set("walk_handover", true)
	sim_on.set_lane(key, BeltSim.STRAIGHT, 256, 8, Vector2i(256, 0), Vector2i(128, 0), Vector2i(0, 0), 0, 0)
	draw_on.set_lane(key, meta)
	sim_on.step_to(100)
	sim_on.take_changes()
	sim_on.load_lane(key, 105, PackedInt64Array([777, 1, 128, 1]))
	sim_on.step_to(106)
	var ch_on: Dictionary = sim_on.take_changes()
	var loaded: PackedInt64Array = sim_on.take_loaded_lanes()
	draw_on.run_job(ch_on, {"fold": 100.0, "base": 0.0, "known": known, "view_all": true, "early": true, "later_tick": true,
		"walk_handover": true, "loaded_lanes": loaded})
	check(draw_on.has_item(777), "walk_handover=true: newly-loaded sl item at t0=105 > now=100 spawns early")
	check(is_equal_approx(draw_on.show_of(777), 100.0), "walk_handover=true: early-spawned item has show_at == now (got %s)" % draw_on.show_of(777))
	var drawn: Array = draw_on.drawn(1, 100.0)
	check(drawn.size() == 1 and drawn[0] != null, "walk_handover=true: early-spawned item is visible at fold=100.0")

	# Subsequent item on the same lane (after snapshot was retired) is NOT newly-loaded -> waits normally.
	sim_on.load_lane(key, 115, PackedInt64Array([778, 1, 200, 1]))
	sim_on.step_to(116)
	var ch_later: Dictionary = sim_on.take_changes()
	var loaded2: PackedInt64Array = sim_on.take_loaded_lanes()
	check(loaded2.is_empty(), "walk_handover=true: second snapshot on already-snapped lane is not in take_loaded_lanes()")
	draw_on.run_job(ch_later, {"fold": 110.0, "base": 0.0, "view_all": true, "early": true, "later_tick": true, "walk_handover": true, "loaded_lanes": loaded2})
	check(not draw_on.has_item(778), "walk_handover=true: later item on retired lane stays in waiting")


func _test_keep_or_drop_before_snapshot() -> void:
	var key := 801
	var meta := _lane_meta(10, 0)
	var known := {1: [Vector3.ZERO, false, 0.07, 0]}
	var far_built := {Vector2i(0, 0): true}

	for mode: bool in [false, true]:
		var sim: RefCounted = ClassDB.instantiate("BeltSimNative")
		var draw: RefCounted = ClassDB.instantiate("BeltDrawNative")
		draw.set_sim(sim)
		draw.set("walk_handover", mode)
		sim.set("walk_handover", mode)  # (as State sets both: the simulation keeps snapshots only with it on)
		sim.set_lane(key, BeltSim.STRAIGHT, 256, 8, Vector2i(11 * 256, 0), Vector2i(10 * 256 + 128, 0), Vector2i(10 * 256, 0), 0, 0)
		draw.set_lane(key, meta)
		sim.step_to(99)
		sim.load_lane(key, 100, PackedInt64Array([901, 1, 128, 1]))
		sim.step_to(101)
		var ch0: Dictionary = sim.take_changes()
		draw.run_job(ch0, {"fold": 100.0, "base": 0.0, "known": known, "view_all": true, "far_hold": true,
			"far_built": far_built, "square": Vector3(0.0, 0.0, 20.0), "walk_handover": mode})
		check(draw.has_item(901), "keep_or_drop setup (%s): item 901 present" % mode)

		# Lane leaves sq -> item enters kept.
		sim.drop_lane(key)
		draw.drop_lane(key)
		sim.step_to(102)
		var ch1: Dictionary = sim.take_changes()
		draw.run_job(ch1, {"fold": 101.0, "base": 0.0, "view_all": true, "far_hold": true,
			"far_built": far_built, "square": Vector3(0.0, 0.0, 5.0), "walk_handover": mode})
		check(draw.has_item(901), "keep_or_drop (%s): item 901 kept after leaving sq" % mode)

		# sq expands back over (10.5, 0) and lm arrives BEFORE snapshot is applied.
		sim.set_lane(key, BeltSim.STRAIGHT, 256, 8, Vector2i(11 * 256, 0), Vector2i(10 * 256 + 128, 0), Vector2i(10 * 256, 0), 0, 0)
		draw.set_lane(key, meta)
		sim.step_to(103)
		var ch2: Dictionary = sim.take_changes()
		draw.run_job(ch2, {"fold": 102.0, "base": 0.0, "view_all": true, "far_hold": true,
			"far_built": far_built, "square": Vector3(0.0, 0.0, 20.0), "walk_handover": mode})
		if not mode:
			check(not draw.has_item(901), "walk_handover=false: kept item inside sq dropped immediately before snapshot")
		else:
			check(draw.has_item(901), "walk_handover=true: kept item inside sq preserved until snapshot applies")
			# Now apply empty snapshot for key -> stale kept item is dropped cleanly.
			sim.load_lane(key, 103, PackedInt64Array())
			sim.step_to(104)
			var ch3: Dictionary = sim.take_changes()
			var loaded: PackedInt64Array = sim.take_loaded_lanes()
			draw.run_job(ch3, {"fold": 103.0, "base": 0.0, "view_all": true, "far_hold": true,
				"far_built": far_built, "square": Vector3(0.0, 0.0, 20.0), "walk_handover": true, "loaded_lanes": loaded})
			check(not draw.has_item(901), "walk_handover=true: stale kept item inside sq dropped once snapshot applies")


func _test_far_load_quantum_pad() -> void:
	var sim: RefCounted = ClassDB.instantiate("BeltSimNative")
	sim.far_load_quantum = 16
	# Draw window: center (0,0), r=20, margin=4 -> half-side = 24 tiles; +16 walk pad -> 40 tiles.
	sim.set_draw_window(0.0, 0.0, 20.0, 4.0)
	sim.step_to(1)

	# Lane at x=30..31 tiles: outside _win (24), inside _win + 16 (40).
	sim.walk_handover = false
	sim.set_lane_at(5, 901, BeltSim.STRAIGHT, 256, 8, Vector2i(31 * 256, 0), Vector2i(30 * 256 + 128, 0), Vector2i(30 * 256, 0), 0, 0, false)
	var d0 := int((sim.correction_stats(false) as Dictionary)["far_loads_deferred"])
	check(d0 == 1, "walk_handover=false: lane at 30 tiles (outside _win=24) defers to quantum (got %d)" % d0)

	sim.walk_handover = true
	sim.set_lane_at(5, 902, BeltSim.STRAIGHT, 256, 8, Vector2i(31 * 256, 256), Vector2i(30 * 256 + 128, 256), Vector2i(30 * 256, 256), 0, 0, false)
	var d1 := int((sim.correction_stats(false) as Dictionary)["far_loads_deferred"])
	check(d1 == 1, "walk_handover=true: lane at 30 tiles (inside _win+16=40) has zero deferral (got %d)" % d1)

	# Lane at x=50..51 tiles: outside _win + 16 (40) -> still defers.
	sim.set_lane_at(5, 903, BeltSim.STRAIGHT, 256, 8, Vector2i(51 * 256, 0), Vector2i(50 * 256 + 128, 0), Vector2i(50 * 256, 0), 0, 0, false)
	var d2 := int((sim.correction_stats(false) as Dictionary)["far_loads_deferred"])
	check(d2 == 2, "walk_handover=true: lane at 50 tiles (outside _win+16=40) still defers (got %d)" % d2)


func _test_apply_handover_square_clamp() -> void:
	BeltItems.Job.walk_handover = true
	var bi := BeltItems.new()
	var fl := FakeLanes.new()
	bi.lanes = fl
	bi._sync = true
	root.add_child(bi)
	bi._drawn = 100.0

	# Feed lm for a lane at x=60.5 tiles with fr=96, WITHOUT sl yet -> G1c: handover_square stays monotonic (never shrinks below 96.0).
	var key := 100 * 8 + 1
	var lm := [key, BeltSim.STRAIGHT, 256, 8, 61 * 256, 0, 60 * 256 + 128, 0, 60 * 256, 0, 0, 0]
	bi.handle({"t": "bs", "k": 100, "p": 6, "fx": 0, "fy": 0, "fr": 96, "lm": lm})
	bi._start(0.016)
	check(fl.calls.size() >= 1, "apply handover: lanes.hand_over called on job apply")
	if fl.calls.size() >= 1:
		var sq_kept: Vector3 = fl.calls[-1][0]
		check(is_equal_approx(sq_kept.z, 96.0), "apply handover: unapplied_lanes must not shrink handover_sq.z below 96.0 (got %s)" % sq_kept)

	# Feed sl at tick 100 -> handover_square remains monotonically 96.0.
	bi.handle({"t": "bs", "k": 100, "p": 6, "fx": 0, "fy": 0, "fr": 96, "sl": [key, 100, 1, 555, 1, 128, 1]})
	bi._start(0.016)
	if fl.calls.size() >= 2:
		var sq_full: Vector3 = fl.calls[-1][0]
		check(is_equal_approx(sq_full.z, 96.0), "apply handover: handover_square stays 96.0 after snapshot processed (got %s)" % sq_full)

	root.remove_child(bi)
	bi.free()
	fl.free()
	BeltItems.Job.walk_handover = false


func _test_verify_snapshot_marking() -> void:
	# (a) verify_lane (_vskip early break on agreeing sl) marks has_snapshot and take_loaded_lanes().
	var s1: RefCounted = ClassDB.instantiate("BeltSimNative")
	s1.walk_handover = true
	s1.verify_lane = true
	s1.set_lane(801, BeltSim.STRAIGHT, 256, 8, Vector2i(256, 0), Vector2i(128, 0), Vector2i(0, 0), 0, 0)
	s1.set_lane_group(801, 801, 0)
	s1.step_to(100)
	s1.load_lane(801, 100, PackedInt64Array())
	s1.step_to(100)
	var st1: Dictionary = s1.verify_stats(true)
	var l1: PackedInt64Array = s1.take_loaded_lanes()
	check(int(st1["skip_read"]) == 1 and s1.has_snapshot(801) and (801 in l1),
		"verify_lane _vskip marks snapshot: st=%s has=%s loaded=%s" % [st1, s1.has_snapshot(801), l1])

	# (b) verify_exact exact-match sl (_vexact_lane_read early break) marks has_snapshot and take_loaded_lanes().
	var s2: RefCounted = ClassDB.instantiate("BeltSimNative")
	s2.walk_handover = true
	s2.verify_exact = true
	s2.set_lane(801, BeltSim.STRAIGHT, 256, 8, Vector2i(256, 0), Vector2i(128, 0), Vector2i(0, 0), 0, 0)
	s2.set_lane_group(801, 801, 0)
	s2.step_to(100)
	s2.load_lane(801, 100, PackedInt64Array())
	s2.step_to(100)
	var st2: Dictionary = s2.verify_stats(true)
	var l2: PackedInt64Array = s2.take_loaded_lanes()
	check(int(st2["verify_exact_ok"]) == 1 and s2.has_snapshot(801) and (801 in l2),
		"verify_exact sl exact match marks snapshot: st=%s has=%s loaded=%s" % [st2, s2.has_snapshot(801), l2])

	# (c) verify_exact B1 whole-line rebuild marks ALL lanes in the rebuilt line.
	var s3: RefCounted = ClassDB.instantiate("BeltSimNative")
	s3.walk_handover = true
	s3.verify_exact = true
	s3.set_lane(801, BeltSim.STRAIGHT, 256, 8, Vector2i(256, 0), Vector2i(128, 0), Vector2i(0, 0), 0, 0)
	s3.set_lane(802, BeltSim.STRAIGHT, 256, 8, Vector2i(512, 0), Vector2i(384, 0), Vector2i(256, 0), 0, 801)
	s3.set_lane_group(801, 801, 0)
	s3.set_lane_group(802, 801, 0)
	s3.step_to(100)
	s3.load_lane(801, 100, PackedInt64Array([11, 1, 0, 1]))
	s3.load_lane(802, 100, PackedInt64Array([12, 1, 64, 1]))
	s3.step_to(100)
	var l3: PackedInt64Array = s3.take_loaded_lanes()
	check(s3.has_snapshot(801) and s3.has_snapshot(802) and (801 in l3) and (802 in l3),
		"verify_exact B1 rebuild marks all lanes: has801=%s has802=%s loaded=%s" % [s3.has_snapshot(801), s3.has_snapshot(802), l3])

	# (d) case 13 (gr) exact match AND applied both mark has_snapshot and take_loaded_lanes().
	var s4: RefCounted = ClassDB.instantiate("BeltSimNative")
	s4.walk_handover = true
	s4.verify_exact = true
	s4.set_lane(801, BeltSim.STRAIGHT, 256, 8, Vector2i(256, 0), Vector2i(128, 0), Vector2i(0, 0), 0, 0)
	s4.set_lane(802, BeltSim.STRAIGHT, 256, 8, Vector2i(512, 0), Vector2i(384, 0), Vector2i(256, 0), 0, 801)
	s4.step_to(100)
	s4.load_group(100, 801, PackedInt64Array([801, 0, 802, 0]))
	s4.step_to(100)
	var st4a: Dictionary = s4.verify_stats(true)
	var l4a: PackedInt64Array = s4.take_loaded_lanes()
	check(int(st4a["verify_exact_ok"]) == 1 and s4.has_snapshot(801) and s4.has_snapshot(802) and (801 in l4a) and (802 in l4a),
		"gr exact match marks all lanes: st=%s loaded=%s" % [st4a, l4a])
	var s5: RefCounted = ClassDB.instantiate("BeltSimNative")
	s5.walk_handover = true
	s5.verify_exact = true
	s5.set_lane(801, BeltSim.STRAIGHT, 256, 8, Vector2i(256, 0), Vector2i(128, 0), Vector2i(0, 0), 0, 0)
	s5.set_lane(802, BeltSim.STRAIGHT, 256, 8, Vector2i(512, 0), Vector2i(384, 0), Vector2i(256, 0), 0, 801)
	s5.step_to(100)
	s5.load_group(100, 801, PackedInt64Array([801, 1, 21, 1, 0, 1, 802, 1, 22, 1, 64, 1]))
	s5.step_to(100)
	var st5: Dictionary = s5.verify_stats(true)
	var l5: PackedInt64Array = s5.take_loaded_lanes()
	check(int(st5["group_applied"]) == 1 and s5.has_snapshot(801) and s5.has_snapshot(802) and (801 in l5) and (802 in l5),
		"gr applied marks all lanes: st=%s loaded=%s" % [st5, l5])

	# (e) verify_exact waiting sl queued for gre does NOT mark has_snapshot until gr arrives.
	var s6: RefCounted = ClassDB.instantiate("BeltSimNative")
	s6.walk_handover = true
	s6.verify_exact = true
	s6.exact_gre = true
	s6.exact_gr_served = true
	s6.set_lane(801, BeltSim.STRAIGHT, 256, 8, Vector2i(0, 0), Vector2i(128, 0), Vector2i(256, 0), 0, 0)
	s6.set_lane(802, BeltSim.STRAIGHT, 256, 8, Vector2i(256, 0), Vector2i(384, 0), Vector2i(512, 0), 0, 801)
	s6.set_lane_group(801, 801, 0)
	s6.set_lane_group(802, 801, 0)
	s6.step_to(100)
	s6.load_lane(801, 100, PackedInt64Array([51, 1, 64, 1]))
	s6.step_to(100)
	var st6: Dictionary = s6.verify_stats(true)
	var gre6: PackedInt64Array = s6.take_exact_gre()
	var l6_drop: PackedInt64Array = s6.take_loaded_lanes()
	check(int(st6["verify_exact_mismatch"]) == 1 and gre6 == PackedInt64Array([801])
		and not s6.has_snapshot(801) and not (801 in l6_drop),
		"waiting sl queued for gre does NOT mark has_snapshot before gr: has=%s loaded=%s gre=%s st=%s" % [s6.has_snapshot(801), l6_drop, gre6, st6])
	s6.load_group(101, 801, PackedInt64Array([801, 1, 51, 1, 56, 1, 802, 0]))
	s6.step_to(101)
	var l6_gr: PackedInt64Array = s6.take_loaded_lanes()
	check(s6.has_snapshot(801) and s6.has_snapshot(802) and (801 in l6_gr) and (802 in l6_gr),
		"gr arrival marks has_snapshot on group lanes: has801=%s has802=%s loaded=%s" % [s6.has_snapshot(801), s6.has_snapshot(802), l6_gr])

	# (f) G1c: agreeing check_lane (_apply_check) marks has_snapshot; mismatching check_lane does not.
	var s7: RefCounted = ClassDB.instantiate("BeltSimNative")
	s7.walk_handover = true
	s7.set_lane(801, BeltSim.STRAIGHT, 256, 8, Vector2i(256, 0), Vector2i(128, 0), Vector2i(0, 0), 0, 0)
	s7.set_lane(802, BeltSim.STRAIGHT, 256, 8, Vector2i(512, 0), Vector2i(384, 0), Vector2i(256, 0), 0, 801)
	s7.step_to(100)
	check(not s7.has_snapshot(801) and not s7.has_snapshot(802), "pre-check: no snapshot marked yet")
	s7.check_lane(801, 100, 0, -1, -1, 0, 0)
	s7.check_lane(802, 100, 1, 0, 0, 0, 0)
	s7.step_to(100)
	var l7: PackedInt64Array = s7.take_loaded_lanes()
	check(s7.has_snapshot(801) and (801 in l7) and not s7.has_snapshot(802) and not (802 in l7),
		"agreed check marks snapshot while mismatch does not: has801=%s has802=%s loaded=%s" % [s7.has_snapshot(801), s7.has_snapshot(802), l7])


func _test_drop_lane_filters_loaded() -> void:
	var sim: RefCounted = ClassDB.instantiate("BeltSimNative")
	sim.walk_handover = true
	sim.set_lane(801, BeltSim.STRAIGHT, 256, 8, Vector2i(256, 0), Vector2i(128, 0), Vector2i(0, 0), 0, 0)
	sim.step_to(100)
	sim.load_lane(801, 100, PackedInt64Array([777, 1, 128, 1]))
	sim.step_to(100)
	# Drop (and re-add without snapshot) before draining take_loaded_lanes().
	sim.drop_lane(801)
	sim.set_lane(801, BeltSim.STRAIGHT, 256, 8, Vector2i(256, 0), Vector2i(128, 0), Vector2i(0, 0), 0, 0)
	var loaded: PackedInt64Array = sim.take_loaded_lanes()
	check(not sim.has_snapshot(801) and not (801 in loaded),
		"drop_lane + re-add before drain filters stale key out of take_loaded_lanes(): has=%s loaded=%s" % [sim.has_snapshot(801), loaded])


## With the switch off nothing is kept for it however many updates come: square_ticks, unapplied_lanes and _sl_tick
## stay empty; toggling off live clears accumulated state.
func _test_off_keeps_nothing() -> void:
	BeltItems.Job.walk_handover = false
	var bi := BeltItems.new()
	var fl := FakeLanes.new()
	bi.lanes = fl
	bi._sync = true
	root.add_child(bi)
	bi._drawn = 100.0
	for k in range(100, 400, 6):
		var key := (k + 1000) * 8 + 1
		var lm := [key, BeltSim.STRAIGHT, 256, 8, 61 * 256, 0, 60 * 256 + 128, 0, 60 * 256, 0, 0, 0]
		bi.handle({"t": "bs", "k": k, "p": 6, "fx": k * 256, "fy": 0, "fr": 96, "lm": lm, "sl": [key, k, 1, 5000 + k, 1, 128, 1]})
		bi._start(0.016)
	var st: RefCounted = bi._state
	check(st.square_ticks.is_empty() and st.unapplied_lanes.is_empty() and st._sl_tick.is_empty(),
		"walk_handover off: nothing kept after 50 updates (square_ticks %d, unapplied %d, sl ticks %d)"
		% [st.square_ticks.size(), st.unapplied_lanes.size(), st._sl_tick.size()])
	# On, then off live: what it kept is cleared.
	BeltItems.Job.walk_handover = true
	for k in range(400, 430, 6):
		bi.handle({"t": "bs", "k": k, "p": 6, "fx": k * 256, "fy": 0, "fr": 96})
		bi._start(0.016)
	check(not st.square_ticks.is_empty(), "walk_handover on: square history kept")
	BeltItems.set_live("walk_handover", false)
	bi._take_live()
	check(st.square_ticks.is_empty() and st.unapplied_lanes.is_empty() and st._sl_tick.is_empty() and not BeltItems.Job.walk_handover,
		"walk_handover switched off live: accumulated state cleared")
	root.remove_child(bi)
	bi.free()
	fl.free()
	BeltItems.Job.walk_handover = false


func _test_applied_t_negative_clamps() -> void:
	BeltItems.Job.walk_handover = true
	var bi := BeltItems.new()
	var fl := FakeLanes.new()
	bi.lanes = fl
	bi._sync = true
	root.add_child(bi)
	bi._drawn = -1.0
	bi._state.square = Vector3(0.0, 0.0, 96.0)
	bi._state.square_ticks = [[100, Vector3(0.0, 0.0, 96.0)]]
	bi._start(0.016)
	check(fl.calls.size() >= 1, "applied_t < 0: hand_over called")
	if fl.calls.size() >= 1:
		var sq: Vector3 = fl.calls[-1][0]
		check(is_equal_approx(sq.z, 96.0), "applied_t < square_ticks[0][0] holds earliest square_ticks[0][1] 96.0 (got %s)" % sq)
	bi._drawn = 50.0
	bi._start(0.016)
	if fl.calls.size() >= 2:
		var sq50: Vector3 = fl.calls[-1][0]
		check(is_equal_approx(sq50.z, 96.0), "applied_t=50 < 100 holds earliest square_ticks[0][1] 96.0 (got %s)" % sq50)
	root.remove_child(bi)
	bi.free()
	fl.free()
	BeltItems.Job.walk_handover = false


func _test_square_ticks_seeding() -> void:
	BeltItems.Job.walk_handover = true
	var bi := BeltItems.new()
	var fl := FakeLanes.new()
	bi.lanes = fl
	bi._sync = true
	root.add_child(bi)
	bi._drawn = 50.0
	bi.handle({"t": "bs", "k": 50, "p": 6})
	bi._start(0.016)
	bi.handle({"t": "bs", "k": 100, "p": 6, "fx": 0, "fy": 0, "fr": 96})
	bi._start(0.016)
	var st: RefCounted = bi._state
	check(st.square_ticks.size() == 2 and int(st.square_ticks[0][0]) == 0 and is_equal_approx((st.square_ticks[0][1] as Vector3).z, 96.0),
		"k > 0 fr arrival on empty square_ticks seeds [0, state.square]: %s" % [st.square_ticks])
	root.remove_child(bi)
	bi.free()
	fl.free()
	BeltItems.Job.walk_handover = false

	# Toggling walk_handover live ON after state.square is set also seeds [0, state.square].
	var bi2 := BeltItems.new()
	var fl2 := FakeLanes.new()
	bi2.lanes = fl2
	bi2._sync = true
	root.add_child(bi2)
	bi2.handle({"t": "bs", "k": 100, "p": 6, "fx": 0, "fy": 0, "fr": 96})
	bi2._start(0.016)
	check(bi2._state.square_ticks.is_empty(), "walk_handover off: square_ticks empty before enable")
	BeltItems.set_live("walk_handover", true)
	bi2._take_live()
	check(bi2._state.square_ticks.size() == 1 and int(bi2._state.square_ticks[0][0]) == 0 and is_equal_approx((bi2._state.square_ticks[0][1] as Vector3).z, 96.0),
		"_take_live walk_handover enable seeds [0, state.square]: %s" % [bi2._state.square_ticks])
	BeltItems.set_live("walk_handover", false)
	bi2._take_live()
	root.remove_child(bi2)
	bi2.free()
	fl2.free()


func _test_early_promotes_kept_erasing_kept() -> void:
	var key := 810
	var meta := _lane_meta(10, 0)
	var known := {1: [Vector3.ZERO, false, 0.07, 0]}
	var far_built := {Vector2i(0, 0): true}
	var sim: RefCounted = ClassDB.instantiate("BeltSimNative")
	var draw: RefCounted = ClassDB.instantiate("BeltDrawNative")
	draw.set_sim(sim)
	draw.set("walk_handover", true)
	sim.set("walk_handover", true)
	sim.set_lane(key, BeltSim.STRAIGHT, 256, 8, Vector2i(11 * 256, 0), Vector2i(10 * 256 + 128, 0), Vector2i(10 * 256, 0), 0, 0)
	draw.set_lane(key, meta)
	sim.step_to(99)
	sim.load_lane(key, 100, PackedInt64Array([910, 1, 128, 1]))
	sim.step_to(101)
	var ch0: Dictionary = sim.take_changes()
	draw.run_job(ch0, {"fold": 100.0, "base": 0.0, "known": known, "view_all": true, "far_hold": true,
		"far_built": far_built, "square": Vector3(0.0, 0.0, 20.0), "walk_handover": true})
	check(draw.has_item(910), "_apply_early setup: item 910 drawn")
	# Move item 910 into kept by dropping the lane while sq is shrunk.
	sim.drop_lane(key)
	draw.drop_lane(key)
	sim.step_to(102)
	var ch1: Dictionary = sim.take_changes()
	draw.run_job(ch1, {"fold": 101.0, "base": 0.0, "view_all": true, "far_hold": true,
		"far_built": far_built, "square": Vector3(0.0, 0.0, 5.0), "walk_handover": true})
	check(draw.has_item(910), "_apply_early kept test: item 910 enters kept")
	# Re-enter lane AND load same uid with future t0=105 > now=102 -> _apply_early must erase it from kept.
	sim.set_lane(key, BeltSim.STRAIGHT, 256, 8, Vector2i(11 * 256, 0), Vector2i(10 * 256 + 128, 0), Vector2i(10 * 256, 0), 0, 0)
	draw.set_lane(key, meta)
	sim.load_lane(key, 105, PackedInt64Array([910, 1, 128, 1]))
	sim.step_to(106)
	var ch2: Dictionary = sim.take_changes()
	var loaded2: PackedInt64Array = sim.take_loaded_lanes()
	draw.run_job(ch2, {"fold": 102.0, "base": 0.0, "known": known, "view_all": true, "early": true, "later_tick": true,
		"far_hold": true, "far_built": far_built, "square": Vector3(0.0, 0.0, 5.0), "walk_handover": true, "loaded_lanes": loaded2})
	check(draw.has_item(910) and is_equal_approx(draw.show_of(910), 102.0),
		"_apply_early promoted kept item cleanly (has=%s show=%s)" % [draw.has_item(910), draw.show_of(910)])
	# Expand square over (10.5, 0): if kept wasn't erased on promotion, _keep_or_drop would delete 910 now.
	sim.step_to(107)
	var ch3: Dictionary = sim.take_changes()
	draw.run_job(ch3, {"fold": 103.0, "base": 0.0, "view_all": true, "far_hold": true,
		"far_built": far_built, "square": Vector3(0.0, 0.0, 20.0), "walk_handover": true})
	check(draw.has_item(910), "_apply_early erased kept so expanding square does not drop promoted item 910")


func _test_keep_or_drop_live_lane_drops_kept() -> void:
	var key := 820
	var meta := _lane_meta(10, 0)
	var known := {1: [Vector3.ZERO, false, 0.07, 0]}
	var far_built := {Vector2i(0, 0): true}
	var sim: RefCounted = ClassDB.instantiate("BeltSimNative")
	var draw: RefCounted = ClassDB.instantiate("BeltDrawNative")
	draw.set_sim(sim)
	draw.set("walk_handover", true)
	sim.set("walk_handover", true)
	sim.set_lane(key, BeltSim.STRAIGHT, 256, 8, Vector2i(11 * 256, 0), Vector2i(10 * 256 + 128, 0), Vector2i(10 * 256, 0), 0, 0)
	draw.set_lane(key, meta)
	sim.step_to(99)
	sim.load_lane(key, 100, PackedInt64Array([920, 1, 128, 1]))
	sim.step_to(101)
	var ch0: Dictionary = sim.take_changes()
	draw.run_job(ch0, {"fold": 100.0, "base": 0.0, "known": known, "view_all": true, "far_hold": true,
		"far_built": far_built, "square": Vector3(0.0, 0.0, 20.0), "walk_handover": true})
	sim.drop_lane(key)
	draw.drop_lane(key)
	sim.step_to(102)
	var ch1: Dictionary = sim.take_changes()
	draw.run_job(ch1, {"fold": 101.0, "base": 0.0, "view_all": true, "far_hold": true,
		"far_built": far_built, "square": Vector3(0.0, 0.0, 5.0), "walk_handover": true})
	check(draw.has_item(920), "_keep_or_drop live_lanes setup: 920 kept")
	# Re-add key WITHOUT snapshot, place a NEW live drawn item 921 via put_at, and expand sq over (10.5, 0).
	# key is in fresh_lanes & not in snapped_lanes, EXCEPT key now has live drawn item 921 -> drop stale kept 920.
	sim.set_lane(key, BeltSim.STRAIGHT, 256, 8, Vector2i(11 * 256, 0), Vector2i(10 * 256 + 128, 0), Vector2i(10 * 256, 0), 0, 0)
	draw.set_lane(key, meta)
	sim.put_at(103, key, 921, 1, 1, 64, false)
	sim.step_to(104)
	var ch2: Dictionary = sim.take_changes()
	draw.run_job(ch2, {"fold": 103.0, "base": 0.0, "known": known, "view_all": true, "far_hold": true,
		"far_built": far_built, "square": Vector3(0.0, 0.0, 20.0), "walk_handover": true})
	check(draw.has_item(921) and not draw.has_item(920),
		"_keep_or_drop drops stale kept 920 once fresh lane has live drawn 921 (has921=%s has920=%s)" % [draw.has_item(921), draw.has_item(920)])


## The C++-only switches are turned off when belt_sim.gd simulates (--belt-sim-native=off).
func _test_gd_refuses() -> void:
	var was_gd: bool = BeltItems.State.force_gd
	BeltItems.State.force_gd = true
	BeltItems.Job.walk_handover = true
	BeltItems.Job.split_balance = true
	BeltGroups.exact_on = true
	var off: PackedStringArray = BeltItems.refuse_native_only()
	check("--belt-walk-handover" in off and "--belt-sim-split-balance" in off and "--belt-verify-exact" in off,
		"belt_sim.gd: the C++-only switches refused: %s" % [off])
	check(not BeltItems.Job.walk_handover and not BeltItems.Job.split_balance and not BeltGroups.exact_on,
		"belt_sim.gd: refused switches are off (no hello gr)")
	BeltItems.State.force_gd = was_gd
	BeltItems.Job.walk_handover = true
	check(BeltItems.refuse_native_only().is_empty() and BeltItems.Job.walk_handover, "C++ simulation: nothing refused")
	BeltItems.Job.walk_handover = false
