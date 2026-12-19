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
const PerfLog := preload("res://scripts/world/perf_log.gd")
const Switches := preload("res://scripts/switches.gd")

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
	_test_v2_far_chunk_visibility()
	_test_gd_refuses()
	call_deferred("_run_autoload_tests")  # belt_lanes.gd / world.gd need Bridge after autoload registration.


func _run_autoload_tests() -> void:
	_test_loaded_square_vs_covered_isolation()
	_test_wires_native_far_mask()
	_test_adaptive_focus_cadence()
	_test_shader_compile_smoke()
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


class ActiveV2 extends "res://scripts/world/belt_v2_adapter.gd":
	func v2_count() -> int:
		return 1


func _test_v2_pending_square(bi: BeltItems, far: FakeLanes) -> void:
	var draw := preload("res://scripts/world/belt_lines_draw.gd").new()
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e.call("build", PackedInt64Array([7100, 512, 8, -1, 1, 0]), PackedInt64Array(), 108)
	draw.async_skip = true
	draw.first_capture_worker = false
	draw.follow_clock = false
	draw.attach(e)
	bi._v2_draw = draw
	draw.square_at_tick = bi._v2_handover_square
	var old := Vector3(-12, 0, 24)
	var next := Vector3(-6, 0, 24)
	var ahead := Vector3(0, 0, 24)
	bi._v2._sq_hist = [[100, old], [106, next], [110, ahead]]
	var view := Vector4(-1e6, -1e6, 1e6, 1e6)
	draw._frame_pre(PackedInt64Array(), 101.0, view)
	bi._v2_sync_handover(101.0)
	check(far.calls[-1][0].z == 0.0, "v2 first pending frame leaves the existing far icons visible")
	draw._mark_presented()
	bi._v2_sync_handover(101.0)
	check(far.calls[-1][0] == old, "v2 initial far mask matches uploaded frame")
	draw._frame_pre(PackedInt64Array(), 111.0, view)
	check(draw.last_drawn == 108.0 and draw._sample_square == next, "v2 resolves near square at the captured sample")
	bi._v2_sync_handover(111.0)
	check(far.calls[-1][0] == old, "v2 pending frame must not mask six tiles of far icons before upload")
	bi._v2._sq_hist = [[110, ahead]]
	draw._mark_presented()
	bi._v2_sync_handover(111.0)
	check(far.calls[-1][0] == next, "v2 upload keeps the submitted square even after history advances")
	draw.clear()
	check(draw.presented_square.z < 0.0, "v2 reset forgets the previous far mask")
	bi._v2_sync_handover(111.0)
	check(far.calls[-1][0].z == 0.0, "v2 sync after clear must not mask distant icons with stale square before upload")
	bi._v2_draw = null
	draw.free()


func _test_v2_far_chunk_visibility() -> void:
	var sim: RefCounted = ClassDB.instantiate("BeltSimNative")
	var draw: RefCounted = ClassDB.instantiate("BeltDrawNative")
	var key := 813
	var c := Vector2i.ZERO
	var opt := {"base": 0.0, "known": {1: [Vector3.ZERO, false, 0.07, 0]}, "view_all": true, "far_hold": true,
			"far_built": {}, "fold": 100.0, "square": Vector3(0.0, 0.0, 20.0)}
	draw.set_sim(sim)
	sim.set_lane(key, BeltSim.STRAIGHT, 256, 8, Vector2i(2816, 0), Vector2i(2688, 0), Vector2i(2560, 0), 0, 0)
	draw.set_lane(key, _lane_meta(10, 0))
	sim.step_to(99)
	sim.load_lane(key, 100, PackedInt64Array([912, 1, 128, 1]))
	sim.step_to(101)
	draw.run_job(sim.take_changes(), opt)
	sim.drop_lane(key)
	draw.drop_lane(key)
	sim.step_to(102)
	opt.fold = 101.0
	opt.square = Vector3(0.0, 0.0, 5.0)
	var pending: Dictionary = draw.run_job(sim.take_changes(), opt)
	check(pending.held_chunks.has(c) and pending.kept_chunks.has(c), "no mesh yet: keep item and hold chunk")
	opt.far_built = {c: true}
	opt.fold = 102.0
	sim.step_to(103)
	var built: Dictionary = draw.run_job(sim.take_changes(), opt)
	check(not built.held_chunks.has(c) and built.kept_chunks.has(c), "built mesh: keep only the unresolved tile")
	var bi := BeltItems.new()
	var far := FakeLanes.new()
	bi.lanes = far
	bi._v2 = ActiveV2.new()
	# A previously hidden chunk becomes available, leaves range and returns.
	for result: Dictionary in [pending, built, pending, built]:
		bi._kept_chunks = result.kept_chunks
		bi._ho_last = [opt.square, result.held_chunks, [7]]
		far.hand_over(opt.square, result.held_chunks, [7])
		var ready: bool = not result.held_chunks.has(c)
		for dx in [0, 1, -1, 0]:
			bi._v2.square = Vector3(dx, 0.0, 5.0)
			bi._v2_sync_handover(102.0)
			var last: Array = far.calls[-1]
			check((not last[1].has(c)) == ready, "v2 shift %d must keep chunk visible=%s despite a missing tile" % [dx, ready])
			check(last[0] == bi._v2.square and last[2] == [7], "sync updates coverage and retains unknown look")
	_test_v2_pending_square(bi, far)
	bi.free()
	far.free()


func _test_loaded_square_vs_covered_isolation() -> void:
	var BeltLanes: GDScript = load("res://scripts/world/belt_lanes.gd")
	var lanes: Node3D = BeltLanes.new()
	root.add_child(lanes)
	lanes.set_process(false)
	lanes.sync = true
	lanes.near = 48
	lanes.focus = Vector2(5.0, 6.0)
	check(lanes.loaded_square.z < 0.0 and lanes.covered.z < 0.0,
		"loaded_square and covered both start unknown (z < 0)")

	# Simulating main.gd:2061 setting loaded_square every frame must not clobber covered/handover.
	lanes.loaded_square = Vector3(10.0, 20.0, 12.0)
	check(lanes.covered.z < 0.0, "setting loaded_square leaves covered untouched")
	check(lanes.hand_over_centre() == lanes.focus and is_equal_approx(lanes.near_edge(), 46.0),
		"handover boundary ignores loaded_square before hand_over()")

	lanes.hand_over(Vector3(100.0, 200.0, 36.0), {}, [])
	check(lanes.covered == Vector3(100.0, 200.0, 36.0) and lanes.loaded_square == Vector3(10.0, 20.0, 12.0),
		"hand_over() mutates covered without touching loaded_square")
	check(lanes.hand_over_centre() == Vector2(100.0, 200.0) and is_equal_approx(lanes.near_edge(), 36.0),
		"near_edge and hand_over_centre follow covered exclusively")

	# _auto() must read loaded_square, not covered.
	var bridge: Node = root.get_node("Bridge")
	var ready_was: bool = bridge.world_ready
	var cap_was: float = BeltLanes.auto_cap
	bridge.world_ready = true
	lanes.bridge_work = 400.0
	lanes.covered = Vector3(100.0, 200.0, 48.0)  # non-binding if misread
	lanes.loaded_square = Vector3(10.0, 20.0, 12.0)  # binding (< near 48)
	BeltLanes.auto_cap = 6000.0
	lanes._frames = PackedFloat32Array()
	lanes._auto_t = 0.0
	for i in 101:
		lanes._auto(0.01)
	check(roundi(BeltLanes.auto_cap) == 7200,
		"_auto() grows cap when loaded_square binds despite covered==near (got %d)" % roundi(BeltLanes.auto_cap))

	lanes.loaded_square = Vector3(10.0, 20.0, 48.0)  # non-binding (== near)
	lanes.covered = Vector3(100.0, 200.0, 12.0)  # binding if misread
	BeltLanes.auto_cap = 6000.0
	lanes._frames = PackedFloat32Array()
	lanes._auto_t = 0.0
	for i in 101:
		lanes._auto(0.01)
	check(roundi(BeltLanes.auto_cap) == 6000,
		"_auto() does not grow cap when loaded_square==near despite covered<near (got %d)" % roundi(BeltLanes.auto_cap))

	# log_square() must also read loaded_square, not covered.
	lanes._cut_since = -1
	PerfLog.entries.clear()
	PerfLog.test_msec = 1000
	lanes.loaded_square = Vector3(10.0, 20.0, 20.0)
	lanes.covered = Vector3(100.0, 200.0, 48.0)
	lanes.log_square()
	PerfLog.test_msec += BeltLanes.SQUARE_HOLD_MSEC + 1
	lanes.log_square()
	check(PerfLog.is_open("square", "square"),
		"log_square() opens cut entry from loaded_square even when covered==near")
	lanes.loaded_square = Vector3(10.0, 20.0, 48.0)
	lanes.covered = Vector3(100.0, 200.0, 20.0)
	lanes.log_square()
	check(not PerfLog.is_open("square", "square"),
		"log_square() restores cut entry from loaded_square even when covered<near")

	# truth_coverage() reports requested/loaded/presented/cut + 20x20 far_rows.
	lanes.handle({"t": "bfar", "cx": 0, "cy": 0, "l": [128, 128, 4, 1, 0], "c": [1, 0]})
	lanes.focus = Vector2(0.5, 0.5)
	var empty_rects: Array[Rect2] = []
	var tc: Dictionary = lanes.truth_coverage(empty_rects)
	check(tc.has("requested") and tc.has("loaded") and tc.has("presented") and tc.has("cut") and tc.far_rows.size() == 20,
		"truth_coverage emits requested/loaded/presented/cut and 20 far_rows")
	check(tc.loaded == [10.0, 20.0, 48.0] and tc.presented == [100.0, 200.0, 20.0],
		"truth_coverage distinguishes loaded_square vs presented covered")
	var ox: int = int(tc.origin[0])
	var oy: int = int(tc.origin[1])
	var bit_set := (int(tc.far_rows[0 - oy]) & (1 << (0 - ox))) != 0
	check(bit_set, "truth_coverage marks built 1-item belt tile in far_rows")

	bridge.world_ready = ready_was
	BeltLanes.auto_cap = cap_was
	PerfLog.entries.clear()
	PerfLog.test_msec = -1
	lanes.reset()
	lanes.queue_free()


func _test_wires_native_far_mask() -> void:
	var nat: Object = ClassDB.instantiate(&"WiresNative")
	check(nat != null, "WiresNative instantiates")
	if nat == null:
		return

	# Packed, sparse (count=1), single-lane, empty, negative-coord, and 2x1 straddling splitter + 1x2 loader.
	var msgs := [
		[
			Vector2i(0, 0),
			PackedInt32Array([
				1 * 256 + 128, 2 * 256 + 128, 4, 1, 1,   # packed 1x1
				3 * 256 + 128, 4 * 256 + 128, 4, 1, 0,   # sparse single-lane 1x1
				5 * 256 + 128, 6 * 256 + 128, 4, 0, 0,   # empty 1x1 (must stay 0)
				10 * 256 + 128, 20 * 256, 0, 1, 0,       # 1x2 vertical loader at (10.5, 20.0)
			]),
			PackedInt32Array([4, 4, 1, 0, 0, 0, 1, 0]),
			PackedInt32Array(),
			false,
		],
		[
			Vector2i(-1, -1),
			PackedInt32Array([
				-128, -128, 4, 0, 2,                     # (-1, -1) single lane -> local (31, 31)
				-32 * 256 + 128, -32 * 256 + 128, 4, 2, 0,  # (-32, -32) -> local (0, 0)
			]),
			PackedInt32Array([0, 2, 1, 0]),
			PackedInt32Array(),
			false,
		],
		[
			Vector2i(1, 0),
			PackedInt32Array([
				32 * 256, 5 * 256 + 128, 0, 1, 1,        # 2x1 splitter straddling x=32 (tiles 31,5 and 32,5)
			]),
			PackedInt32Array([2, 2]),
			PackedInt32Array(),
			false,
		],
	]
	var res: Array = nat.call(&"build_batch", msgs, 0.2, null, {}, {}, 0.234, 0.0, 0.0, false, false)
	check(res.size() == 3, "build_batch returns 3 chunk entries")

	var m0: PackedByteArray = res[0][5]
	var sp0: PackedInt32Array = res[0][6]
	check(m0.size() == 1024 and m0[2 * 32 + 1] == 128 and m0[4 * 32 + 3] == 128 and m0[6 * 32 + 5] == 0,
		"chunk (0,0) far_tile_mask marks packed & single-lane 1x1 belts as 128 and leaves empty=0")
	check(sp0 == PackedInt32Array([10 * 256 + 128, 20 * 256]),
		"chunk (0,0) far_splitters records exact 1/256-tile loader centre: %s" % [sp0])

	var m_neg: PackedByteArray = res[1][5]
	check(m_neg.size() == 1024 and m_neg[31 * 32 + 31] == 128 and m_neg[0] == 128,
		"negative chunk (-1,-1) far_tile_mask maps (-1,-1)->(31,31) and (-32,-32)->(0,0)")

	var m_sp: PackedByteArray = res[2][5]
	var sp_sp: PackedInt32Array = res[2][6]
	check(m_sp.is_empty() and sp_sp == PackedInt32Array([32 * 256, 5 * 256 + 128]),
		"splitter-only chunk (1,0) keeps far_tile_mask empty and emits far_splitters")

	var masks := {Vector2i(0, 0): m0, Vector2i(-1, -1): m_neg}
	var splitters := {Vector2i(0, 0): sp0, Vector2i(1, 0): sp_sp}
	var vis := {Vector2i(0, 0): true, Vector2i(-1, -1): true, Vector2i(1, 0): true}

	# Case A: sq=(0,0,32) -> far owns straddling splitter at (32.0, 5.5), stamps 255 on BOTH tiles (31,5) and (32,5).
	var buf_a: PackedByteArray = nat.call(&"compose_far_mask", masks, splitters, vis, {}, Vector3(0.0, 0.0, 32.0), 159.0)
	check(buf_a.size() == 512 * 512, "compose_far_mask uses 512x512 buffer for sq.z <= 224")
	check(buf_a[(256 + 2) * 512 + (256 + 1)] == 128 and buf_a[(256 + 4) * 512 + (256 + 3)] == 128 and buf_a[(256 + 6) * 512 + (256 + 5)] == 0,
		"compose_far_mask blits packed and sparse 1x1 tiles as 128")
	check(buf_a[255 * 512 + 255] == 128 and buf_a[224 * 512 + 224] == 128,
		"compose_far_mask blits negative-coord chunk (-1,-1)")
	check(buf_a[(256 + 5) * 512 + (256 + 31)] == 255 and buf_a[(256 + 5) * 512 + (256 + 32)] == 255,
		"straddling 2x1 splitter owned by far stamps 255 on both halves (31,5) and (32,5)")
	check(buf_a[(256 + 19) * 512 + (256 + 10)] == 0 and buf_a[(256 + 20) * 512 + (256 + 10)] == 0,
		"1x2 loader inside near square stamps 0 on both halves (10,19) and (10,20)")

	# Case B: sq=(0,0,32.5) -> near owns straddling splitter at (32.0, 5.5), stamps 0 on BOTH halves.
	var buf_b: PackedByteArray = nat.call(&"compose_far_mask", masks, splitters, vis, {}, Vector3(0.0, 0.0, 32.5), 159.0)
	check(buf_b[(256 + 5) * 512 + (256 + 31)] == 0 and buf_b[(256 + 5) * 512 + (256 + 32)] == 0,
		"straddling 2x1 splitter owned by near stamps 0 on both halves (31,5) and (32,5)")

	# Case C: held chunk (0,0) is excluded, while (-1,-1) remains visible.
	var buf_c: PackedByteArray = nat.call(&"compose_far_mask", masks, splitters, vis, {Vector2i(0, 0): true}, Vector3(0.0, 0.0, 32.0), 159.0)
	check(buf_c[(256 + 2) * 512 + (256 + 1)] == 0 and buf_c[255 * 512 + 255] == 128,
		"held chunk (0,0) is masked out while non-held (-1,-1) remains")

	# Case D: sq.z > 224 auto-grows buffer to 1024x1024.
	var buf_d: PackedByteArray = nat.call(&"compose_far_mask", masks, splitters, vis, {}, Vector3(0.0, 0.0, 225.0), 300.0)
	check(buf_d.size() == 1024 * 1024 and buf_d[(512 + 2) * 1024 + (512 + 1)] == 128,
		"compose_far_mask auto-grows to 1024x1024 when sq.z > 224")

	# Case E: BeltLanes --belt-v2-far-yield gate passes w=0 when off, w=reach when on.
	var BeltLanes: GDScript = load("res://scripts/world/belt_lanes.gd")
	var lanes: Node3D = BeltLanes.new()
	root.add_child(lanes)
	lanes.set_process(false)
	lanes.sync = true
	lanes.distance = 160
	lanes.handle({"t": "bfar", "cx": 0, "cy": 0, "l": [128, 128, 4, 1, 0], "c": [1, 0]})
	var yield_was: bool = BeltLanes.v2_far_yield
	BeltLanes.v2_far_yield = false
	lanes.hand_over(Vector3(0.0, 0.0, 24.0), {}, [])
	var off_bounds: Variant = RenderingServer.global_shader_parameter_get(&"f3d_v2_far_bounds")
	check(is_zero_approx(lanes._packed_bounds.w) and (off_bounds == null or (off_bounds is Vector4 and is_zero_approx((off_bounds as Vector4).w))),
		"--belt-v2-far-yield=off forces f3d_v2_far_bounds.w == 0.0")
	BeltLanes.v2_far_yield = true
	lanes.hand_over(Vector3(0.0, 0.0, 24.0), {}, [])
	var on_bounds: Variant = RenderingServer.global_shader_parameter_get(&"f3d_v2_far_bounds")
	check(is_equal_approx(lanes._packed_bounds.w, 159.0) and lanes._far_image != null and lanes._far_image.get_data()[256 * 512 + 256] == 128 and (on_bounds == null or (on_bounds is Vector4 and is_equal_approx((on_bounds as Vector4).w, 159.0))),
		"--belt-v2-far-yield=on sets f3d_v2_far_bounds.w == distance - 1.0 and uploads composed mask")
	BeltLanes.v2_far_yield = yield_was
	lanes.reset()
	lanes.queue_free()


func _test_adaptive_focus_cadence() -> void:
	var WorldMirror: GDScript = load("res://scripts/world/world.gd")
	var bridge: Node = root.get_node("Bridge")
	var cap_was: Variant = bridge.capture
	var fast_was: bool = WorldMirror.focus_fast_walk
	bridge.capture = []
	var w: Node = WorldMirror.new()
	w.name = "FocusCadenceTestWorld"
	root.add_child(w)
	w.set_process(false)
	w.surface_index = 1
	w.view_radius = 2

	# Initial focus send at (0, 0).
	WorldMirror.focus_fast_walk = true
	w._focus = Vector2(0.0, 0.0)
	w._update_focus(0.30)
	var first_msg: Variant = JSON.parse_string(String(bridge.capture[0])) if bridge.capture.size() == 1 else null
	check(first_msg is Dictionary and String((first_msg as Dictionary).get("t", "")) == "focus",
		"adaptive focus: initial focus sends")

	# Stationary / slow (< 3.0 tiles): still uses 0.25 s cadence.
	bridge.capture.clear()
	w._focus = Vector2(2.0, 0.0)
	w._update_focus(0.12)
	check(bridge.capture.is_empty(), "adaptive focus: < 3 tiles waits past 0.12 s")
	w._update_focus(0.15)
	check(bridge.capture.size() == 1, "adaptive focus: < 3 tiles sends by 0.27 s (>= 0.25 s)")

	# Fast walk (>= 3.0 tiles): uses 0.10 s cadence.
	bridge.capture.clear()
	w._focus = Vector2(6.0, 0.0)
	w._update_focus(0.05)
	check(bridge.capture.is_empty(), "adaptive focus: >= 3 tiles waits at 0.05 s")
	w._update_focus(0.06)
	check(bridge.capture.size() == 1, "adaptive focus: >= 3 tiles sends at 0.11 s (>= 0.10 s)")

	# Teleport (>= 16.0 tiles): immediate (0 s).
	bridge.capture.clear()
	w._focus = Vector2(30.0, 0.0)
	w._update_focus(0.0)
	check(bridge.capture.size() == 1, "adaptive focus: >= 16 tiles teleports immediately (0 s)")

	# --focus-fast-walk=off restores 0.25 s cadence even for large jumps.
	WorldMirror.focus_fast_walk = false
	bridge.capture.clear()
	w._focus = Vector2(100.0, 0.0)
	w._update_focus(0.15)
	check(bridge.capture.is_empty(), "--focus-fast-walk=off holds even >= 16 tiles at 0.15 s")
	w._update_focus(0.12)
	check(bridge.capture.size() == 1, "--focus-fast-walk=off sends after 0.25 s")

	WorldMirror.focus_fast_walk = fast_was
	bridge.capture = cap_was
	w.queue_free()


func _test_shader_compile_smoke() -> void:
	for path: String in [
		"res://shaders/item.gdshader",
		"res://shaders/item_own.gdshader",
		"res://shaders/item_own_blend.gdshader",
		"res://shaders/item_own_cut.gdshader",
		"res://shaders/item_card.gdshader",
		"res://shaders/item_shadow.gdshader",
		"res://shaders/item_contact.gdshader",
	]:
		var sh: Resource = ResourceLoader.load(path)
		check(sh is Shader and not (sh as Shader).code.is_empty(),
			"shader loads cleanly in Godot: %s" % path)
	var v2_inc := FileAccess.get_file_as_string("res://shaders/belt_lines_v2.gdshaderinc")
	var body_inc := FileAccess.get_file_as_string("res://shaders/item_body.gdshaderinc")
	var card_sh := FileAccess.get_file_as_string("res://shaders/item_card.gdshader")
	var shadow_sh := FileAccess.get_file_as_string("res://shaders/item_shadow.gdshader")
	check(v2_inc.contains("v2_far_owns") and v2_inc.contains("clamp(s - float(i), 0.01, 0.99)"),
		"belt_lines_v2.gdshaderinc uses piece-interior v2_far_owns")
	check(body_inc.contains("v2_far_owns") and card_sh.contains("v2_far_owns") and shadow_sh.contains("v2_far_owns"),
		"item_body, item_card, and item_shadow mirror v2_far_owns on MV/shadow paths")
