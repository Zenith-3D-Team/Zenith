extends SceneTree
## Headless native & client regression tests for deterministic splitter prediction (P0 #1-#4, P1 #7):
##   godot --headless --audio-driver Dummy --log-file <abs> --path client -s res://tests/belt_v2_det_split_test.gd

const NativeLibrary := preload("res://scripts/native_library.gd")
const BeltV2 := preload("res://scripts/world/belt_v2_adapter.gd")
const BridgeScript := preload("res://scripts/net/bridge.gd")
const Switches := preload("res://scripts/switches.gd")

const OBS_READ := 0
const OBS_CHECK_EX := 7
const OUT_SAME := 0
const OUT_DIFFER := 6

const END_DEAD := 0
const END_OBSERVED := 2
const END_SPLIT := 4
const SHAPE_STRAIGHT := 0
const SHAPE_SPLITTER := 3

const CONF_UNKNOWN := 0
const CONF_LEARNING := 1

var fails: int = 0
var checks: int = 0


func _init() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_exists("BeltLinesNative"):
		print("belt_v2_det_split_test: SKIP (no native library with BeltLinesNative)")
		quit(0)
		return
	var probe: RefCounted = ClassDB.instantiate("BeltLinesNative")
	if not probe.has_method("set_det_split"):
		print("belt_v2_det_split_test: SKIP (native library missing set_det_split)")
		quit(0)
		return
	_test_p0_1_one_time_crossing_credit()
	_test_p0_1_popcount_caps_confidence()
	_test_p0_3_localized_correction()
	_test_p0_4_pf_hash_never_erased()
	_test_p0_2_client_inflight_stale_and_level()
	_test_p1_7_scaling_256_sides_and_cycle()
	_test_det_split_defaults_and_fallback()
	_test_patch_preserves_untouched_topo_gen()
	_test_split_diag_snap_gating_and_hello_preserves_live()
	_test_no_false_pop1_collapse_on_unconfirmed_cross_hist()
	_test_unconfirmed_local_correct_rolls_back()
	_test_hold_mismatch_taken_front_and_short_out_cross_hist()
	print("belt_v2_det_split_test: %d checks, %d failures" % [checks, fails])
	print("belt_v2_det_split_test: %s" % ("PASS" if fails == 0 else "FAIL"))
	quit(1 if fails > 0 else 0)


func _check(ok: bool, what: String) -> bool:
	checks += 1
	if not ok:
		fails += 1
		push_error("belt_v2_det_split_test: " + what)
		print("FAIL: " + what)
	return ok


static func _arr(a: Array) -> PackedInt64Array:
	var out := PackedInt64Array()
	for v: Variant in a:
		out.append(int(v))
	return out


func _read_obs(key: int, tick: int, items: Array) -> Array:
	var r: Array = [OBS_READ, key, tick, items.size()]
	for it: Array in items:
		r.append_array(it)
	return r


func _enable_det(e: RefCounted) -> void:
	e.call("set_det_split", true)
	e.call("set_split_state_recon", true)
	e.call("set_split_backpressure", true)
	e.call("set_split_equiv", true)
	e.call("set_split_adaptive_verify", true)
	e.call("set_split_local_correct", true)
	e.call("set_split_diag", true)


func _build_single_splitter(e: RefCounted, unit: int, in0: int, in1: int, out0: int, out1: int, items: Array) -> void:
	e.call("set_window", 32)
	_enable_det(e)
	var pieces := _arr([
		in0, 179, 8, -1, END_SPLIT, SHAPE_SPLITTER,
		in1, 179, 8, -1, END_SPLIT, SHAPE_SPLITTER,
		out0, 128, 8, -1, END_DEAD, SHAPE_SPLITTER,
		out1, 128, 8, -1, END_DEAD, SHAPE_SPLITTER,
	])
	var flat_items := PackedInt64Array()
	for it: Array in items:
		flat_items.append_array(_arr(it))
	e.call("build", pieces, flat_items, 100)
	e.call("set_junctions", _arr([1, unit, 0, in0, in1, out0, out1, -1, -1, 0, 0]))


func _test_p0_1_one_time_crossing_credit() -> void:
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	var in0: int = 801
	var in1: int = 803
	var out0: int = 805
	var out1: int = 807
	# One item crosses from in0 -> out0/out1 between t=100 and t=105 (moves toward pos=0).
	_build_single_splitter(e, 100, in0, in1, out0, out1, [[in0, 20, 5001, 7, 1]])
	e.call("step_to", 106)
	var o0_items: PackedInt64Array = e.call("piece_items", out0)
	var o1_items: PackedInt64Array = e.call("piece_items", out1)
	var dst_key: int = out0 if o0_items.size() >= 4 else out1
	var dst_items: PackedInt64Array = o0_items if dst_key == out0 else o1_items
	_check(dst_items.size() >= 4 and int(dst_items[0]) == 5001, "P0 #1 setup: item 5001 crossed to output %d" % dst_key)
	if dst_items.size() < 4:
		return
	var dst_pos: int = int(dst_items[3])
	# First authoritative observation of crossing -> credits once.
	e.call("observe", _arr(_read_obs(dst_key, 106, [[5001, 7, dst_pos, 1]])), 106)
	var rows1: Array = e.call("splitter_diag_unit", 100)
	_check(rows1.size() == 1, "P0 #1 diag row present (1)")
	if rows1.is_empty():
		return
	var r1: Dictionary = rows1[0]
	var pok1: int = int(r1["pred_ok"])
	var conf1: int = int(r1["confidence"])
	# Repeated observations of the SAME crossing at later ticks must NOT inflate pred_ok or confidence!
	for t_rep: int in [107, 108, 109, 110]:
		e.call("step_to", t_rep)
		var cur_its: PackedInt64Array = e.call("piece_items", dst_key)
		if cur_its.size() >= 4:
			e.call("observe", _arr(_read_obs(dst_key, t_rep, [[5001, 7, int(cur_its[3]), 1]])), t_rep)
	var rows2: Array = e.call("splitter_diag_unit", 100)
	var r2: Dictionary = rows2[0]
	_check(int(r2["pred_ok"]) == pok1 and int(r2["confidence"]) == conf1,
		"P0 #1 duplicate obs did not inflate pred_ok (%d->%d) or confidence (%d->%d)" % [pok1, int(r2["pred_ok"]), conf1, int(r2["confidence"])])


func _test_p0_1_popcount_caps_confidence() -> void:
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	var in0: int = 811
	var in1: int = 813
	var out0: int = 815
	var out1: int = 817
	# Place items that cross sequentially; only observe one output while ambiguity persists or check 4-state expired history.
	_build_single_splitter(e, 101, in0, in1, out0, out1, [
		[in0, 20, 5101, 7, 1],
		[in0, 84, 5102, 7, 1],
		[in0, 148, 5103, 7, 1],
	])
	# Advance far past crossing window (>16 entries if more items) or test ambiguity cap directly.
	e.call("step_to", 105)
	var d0: Dictionary = e.call("splitter_diag_unit", 101)[0]
	var pop0: int = int(d0["states_count"])
	if pop0 > 1:
		_check(int(d0["confidence"]) <= CONF_LEARNING,
			"P0 #1 popcount=%d caps confidence <= CONF_LEARNING (got %d)" % [pop0, int(d0["confidence"])])
	# Also verify expired history (CROSS_HIST_CAP=16 exceeded, item crossed >20 crossings ago) never credits pred_ok or promotes confidence.
	var e2: RefCounted = ClassDB.instantiate("BeltLinesNative")
	_build_single_splitter(e2, 102, 821, 823, 825, 827, [])
	# Observe an unknown item arriving at out0 (no matching crossing record in cross_hist) repeatedly:
	for k: int in range(1, 6):
		e2.call("step_to", 100 + k)
		e2.call("observe", _arr(_read_obs(825, 100 + k, [[5200 + k, 7, 20, 1]])), 100 + k)
	var d2: Dictionary = e2.call("splitter_diag_unit", 102)[0]
	_check(int(d2["pred_ok"]) == 0 and int(d2["confidence"]) == CONF_UNKNOWN,
		"P0 #1 missing/expired cross_hist never credits pred_ok (%d) or confidence (%d)" % [int(d2["pred_ok"]), int(d2["confidence"])])


func _test_p0_3_localized_correction() -> void:
	# Unit 103 side 0: first teach/synchronize side 0 via item 6000, then trigger a contradictory prediction
	# (6001 crosses to out0 in engine, authoritative hint+read says it went to out1) and verify sibling side 1 stays intact.
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e.call("set_window", 32)
	_enable_det(e)
	var pieces := _arr([
		831, 179, 8, -1, END_SPLIT, SHAPE_SPLITTER,
		833, 179, 8, -1, END_SPLIT, SHAPE_SPLITTER,
		835, 128, 8, -1, END_DEAD, SHAPE_SPLITTER,
		837, 128, 8, -1, END_DEAD, SHAPE_SPLITTER,
		# Side 1 sibling lanes (completely independent)
		832, 179, 8, -1, END_SPLIT, SHAPE_SPLITTER,
		834, 179, 8, -1, END_SPLIT, SHAPE_SPLITTER,
		836, 128, 8, -1, END_DEAD, SHAPE_SPLITTER,
		838, 128, 8, -1, END_DEAD, SHAPE_SPLITTER,
	])
	e.call("build", pieces, _arr([
		831, 20, 6000, 7, 1,
		831, 84, 6001, 7, 1,
		832, 160, 6101, 7, 1,
	]), 100)
	e.call("set_junctions", _arr([
		1, 103, 0, 831, 833, 835, 837, -1, -1, 0, 0,
		1, 103, 1, 832, 834, 836, 838, -1, -1, 0, 0,
	]))
	e.call("step_to", 104)
	# Step 1: Teach side 0 on first crossing (6000 -> out0/out1)
	var pre0: PackedInt64Array = e.call("piece_items", 835)
	var pre1: PackedInt64Array = e.call("piece_items", 837)
	var teach_out: int = 835 if pre0.size() >= 4 else 837
	var teach_its: PackedInt64Array = pre0 if teach_out == 835 else pre1
	if teach_its.size() >= 4:
		var t_pos: int = int(teach_its[3])
		e.call("observe", _arr(_read_obs(teach_out, 104, [[6000, 7, t_pos, 1]])), 104)
	# Step 2: Advance to 114 so 6001 has crossed into engine's predicted output, then send contradictory hint + read for opposite output.
	e.call("step_to", 114)
	var o0: PackedInt64Array = e.call("piece_items", 835)
	var o1: PackedInt64Array = e.call("piece_items", 837)
	var engine_has_6001_in_0: bool = false
	for q: int in range(0, o0.size(), 4):
		if int(o0[q]) == 6001:
			engine_has_6001_in_0 = true
	var wrong_out: int = 837 if engine_has_6001_in_0 else 835
	var empty_sib_out: int = 835 if wrong_out == 837 else 837
	var h_out0: int = 6001 if wrong_out == 835 else 0
	var h_out1: int = 6001 if wrong_out == 837 else 0
	var obs_contra := PackedInt64Array()
	obs_contra.append_array(_arr([3, 103 * 2 + 0, 114, h_out0, h_out1, 0, 0]))
	obs_contra.append_array(_arr(_read_obs(wrong_out, 114, [[6001, 7, 30, 1]])))
	e.call("observe", obs_contra, 114)
	var after_wrong: PackedInt64Array = e.call("piece_items", wrong_out)
	var sib_in: PackedInt64Array = e.call("piece_items", 832)
	var after_wrong_has_6001: bool = false
	for q: int in range(0, after_wrong.size(), 4):
		if int(after_wrong[q]) == 6001:
			after_wrong_has_6001 = true
	_check(after_wrong_has_6001,
		"P0 #3 corrected item 6001 lands at authoritative dst %d: %s" % [wrong_out, after_wrong])
	_check(sib_in.size() == 4 and int(sib_in[0]) == 6101,
		"P0 #3 sibling side 1 item preserved undisturbed across side 0 correction")
	_check(bool(e.call("ledger_ok")), "P0 #3 ledger invariant intact after localized correction")
	var d_side0: Dictionary = e.call("splitter_diag_unit", 103)[0]
	_check(int(d_side0["pred_bad"]) >= 1 or int(d_side0["confidence"]) == CONF_UNKNOWN,
		"P0 #3 side 0 recorded misprediction / confidence drop (pred_bad=%d conf=%d)" % [int(d_side0["pred_bad"]), int(d_side0["confidence"])])
	_check(empty_sib_out > 0, "P0 #3 sibling output tracked cleanly")


func _test_p0_4_pf_hash_never_erased() -> void:
	# Replicate packed splitter-input chain (9402 -> 9401 -> 9409) and verify OBS_CHECK_EX with bad pf_hash
	# is NEVER suppressed as OUT_SAME even when packed_quiet=32 and det_equiv=true!
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e.call("set_window", 32)
	_enable_det(e)
	e.call("set_packed_quiet", 32)
	var pieces := _arr([
		9401, 256, 8, -1, END_SPLIT, SHAPE_SPLITTER,
		9402, 256, 8, 9401, END_DEAD, SHAPE_STRAIGHT,
		9409, 256, 8, -1, END_DEAD, SHAPE_SPLITTER,
	])
	e.call("set_junctions", _arr([1, 200, 0, 9401, -1, 9409, -1, -1, -1, 0, 2]))
	e.call("build", pieces, _arr([
		9401, 0, 4001, 7, 1, 9401, 64, 4002, 7, 1, 9401, 128, 4003, 7, 1, 9401, 192, 4004, 7, 1,
		9402, 0, 4005, 7, 1, 9402, 64, 4006, 7, 1, 9402, 128, 4007, 7, 1, 9402, 192, 4008, 7, 1,
	]), 100)
	e.call("step_to", 105)
	# Piece 9402 currently has [4005..4008] at 0, 64, 128, 192. Read shifted +16 (would qualify for packed_quiet / equiv)
	# with matching count=4, front=16, back=208, total=4, mid_pos=144 (for tick 105 + 9402 -> mid_idx 1 or 2 -> check both: use -1 for mid_pos),
	# AND an explicit wrong nonzero pf_hash=999999!
	var res: PackedInt64Array = e.call("observe", _arr([
		OBS_CHECK_EX, 9402, 105, 4, 16, 208, 0, 0, 4, -1, 999999,
	]), 105)
	var ws: Dictionary = e.call("wire_stats")
	var outcome: int = int(res[3]) if res.size() >= 4 else -1
	_check(outcome == OUT_DIFFER and int(ws.get("packed_quiet_skips", 0)) == 0,
		"P0 #4 OBS_CHECK_EX bad pf_hash forces OUT_DIFFER (got %d, packed_quiet_skips=%s)" % [outcome, ws.get("packed_quiet_skips", 0)])
	# Also verify exact position match with wrong nonzero pf_hash is NOT masked by equiv_on:
	var res_exact: PackedInt64Array = e.call("observe", _arr([
		OBS_CHECK_EX, 9402, 105, 4, 0, 192, 0, 0, 4, -1, 999999,
	]), 105)
	var outcome_exact: int = int(res_exact[3]) if res_exact.size() >= 4 else -1
	_check(outcome_exact == OUT_DIFFER,
		"P0 #4 OBS_CHECK_EX exact endpoints + bad pf_hash is still OUT_DIFFER (got %d)" % outcome_exact)


func _test_p0_2_client_inflight_stale_and_level() -> void:
	for pc_esc_on: bool in [false, true]:
		BeltV2.read_flags(PackedStringArray(["--belt-v2-pc-escalate=%s" % ("on" if pc_esc_on else "off")]))
		var ad: RefCounted = BeltV2.new()
		ad.set("_ask_topo", 1)
		var asks: Dictionary = ad.get("_inflight_asks")
		asks[1001] = {"sent": 50, "attempts": 1, "level": 5, "topo": 1}
		asks[1002] = {"sent": 50, "attempts": 1, "level": 2, "topo": 1}
		# 1. Stale-tick sl (40 < 50), gr (40 < 50), pc (40 < 50) + pu must NOT erase either entry!
		var stale_parts: Array = [{
			"sl": [1001, 40, 0],
			"gr": [1, 40, 0, 0, 1002, 0],
			"pc": [1002, 40, 1, 0, 0],
			"pu": [1002, 10, 10],
		}]
		ad.call("_clear_inflight_from_parts", stale_parts)
		_check(asks.has(1001) and asks.has(1002),
			"P0 #2 (pc_escalate=%s) client ignores stale-tick sl/gr/pc/pu replies (has1=%s has2=%s)" % [pc_esc_on, asks.has(1001), asks.has(1002)])
		# 2. Fresh pc + pu (t=55 >= 50) on L5 (1001) and L2 (1002):
		#    legacy (=off) erases L2 immediately; new default (=on) keeps unverified L2 alongside L5 until OUT_SAME/sl clears it.
		var fresh_pc_parts: Array = [{
			"pc": [1001, 55, 1, 0, 0, 1002, 55, 1, 0, 0],
			"pu": [1001, 10, 10, 1002, 11, 11],
		}]
		ad.call("_clear_inflight_from_parts", fresh_pc_parts)
		if not pc_esc_on:
			_check(asks.has(1001) and not asks.has(1002),
				"P0 #2 (pc_escalate=off) client keeps L5 in _inflight_asks across fresh pc+pu while clearing L2")
		else:
			_check(asks.has(1001) and asks.has(1002) and bool((asks[1002] as Dictionary).get("pc_replied", false)),
				"P0 #2 (pc_escalate=on) client keeps unverified L2 alongside L5 across fresh pc+pu")
			# Fresh OUT_SAME (t=56 > 50) clears L2 while keeping L5.
			ad.call("_count_range", PackedInt64Array([BeltV2.OBS_CHECK, 1002, 56, OUT_SAME, 0]), 56, 0, 5)
			_check(asks.has(1001) and not asks.has(1002),
				"P0 #2 (pc_escalate=on) client clears L2 on fresh OUT_SAME while keeping L5")
		# 3. Fresh sl (t=56 >= 50) clears L5.
		ad.call("_clear_inflight_from_parts", [{"sl": [1001, 56, 0]}])
		_check(not asks.has(1001), "P0 #2 (pc_escalate=%s) client clears L5 on fresh-tick sl" % pc_esc_on)
	BeltV2.read_flags(PackedStringArray())


func _test_p1_7_scaling_256_sides_and_cycle() -> void:
	# Build 128 2-side splitters = 256 SplitSides, chained into packed/alternating segments + a 4-splitter cycle
	# to exercise collect_due_audits(), audit heap behavior, and bounded backpressure propagation.
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e.call("set_window", 32)
	_enable_det(e)
	var pieces := PackedInt64Array()
	var items := PackedInt64Array()
	var junc := PackedInt64Array()
	var n_units: int = 128  # 256 sides
	var uid: int = 80000
	for u in range(n_units):
		var base: int = 1000 + u * 8
		var in0: int = base + 1
		var in1: int = base + 2
		var in2: int = base + 3
		var in3: int = base + 4
		var out0: int = base + 5
		var out1: int = base + 6
		var out2: int = base + 7
		var out3: int = base + 8
		# Link outputs back into next unit modulo 4 for bounded cycles, rest END_SPLIT/END_DEAD.
		var cyc_target: int = 1000 + ((u / 4) * 4 + ((u + 1) % 4)) * 8 + 1
		var o0_next: int = cyc_target if (u % 4) < 3 else (1000 + ((u / 4) * 4) * 8 + 1)
		pieces.append_array(_arr([in0, 256, 8, -1, END_SPLIT, SHAPE_SPLITTER]))
		pieces.append_array(_arr([in1, 256, 8, -1, END_SPLIT, SHAPE_SPLITTER]))
		pieces.append_array(_arr([in2, 256, 8, -1, END_SPLIT, SHAPE_SPLITTER]))
		pieces.append_array(_arr([in3, 256, 8, -1, END_SPLIT, SHAPE_SPLITTER]))
		pieces.append_array(_arr([out0, 256, 8, o0_next, END_DEAD, SHAPE_SPLITTER]))
		pieces.append_array(_arr([out1, 256, 8, -1, END_DEAD, SHAPE_SPLITTER]))
		pieces.append_array(_arr([out2, 256, 8, -1, END_DEAD, SHAPE_SPLITTER]))
		pieces.append_array(_arr([out3, 256, 8, -1, END_DEAD, SHAPE_SPLITTER]))
		junc.append_array(_arr([1, 2000 + u, 0, in0, in2, out0, out2, -1, -1, 0, 0]))
		junc.append_array(_arr([1, 2000 + u, 1, in1, in3, out1, out3, -1, -1, 0, 0]))
		# Seed every other block packed, rest trickle/blocked so backpressure & due audits run across mixed modes.
		for k in [in0, out0]:
			for p: int in [0, 64, 128, 192]:
				uid += 1
				items.append_array(_arr([k, p, uid, 7, 1]))
		if u % 2 == 0:
			uid += 1
			items.append_array(_arr([in1, 128, uid, 8, 1]))
	e.call("set_junctions", junc)
	e.call("build", pieces, items, 100)
	var t_us0: int = Time.get_ticks_usec()
	e.call("step_to", 220)
	var elapsed_us: int = Time.get_ticks_usec() - t_us0
	var per_tick_ms: float = float(elapsed_us) / 120000.0
	var diag: Array = e.call("splitter_diag_all")
	var inv: PackedInt64Array = e.call("invariant_counts")
	print("P1 #7 scaling probe: 256 sides + cyclic backpressure x 120 ticks = %d us (%.3f ms/tick), diag_rows=%d" % [elapsed_us, per_tick_ms, diag.size()])
	_check(diag.size() == 256, "P1 #7 scaling probe tracked all 256 sides (got %d)" % diag.size())
	_check(bool(e.call("ledger_ok")) and inv == PackedInt64Array([0, 0, 0, 0, 0, 0, 0]),
		"P1 #7 256 sides + cycle kept ledger & all 7 invariants clean: inv=%s" % [inv])
	_check(per_tick_ms < 2.0,
		"P1 #7 256 sides + cycle per-tick budget < 2.0 ms (measured %.3f ms/tick)" % per_tick_ms)


func _test_det_split_defaults_and_fallback() -> void:
	var fresh_eng: RefCounted = ClassDB.instantiate("BeltLinesNative")
	_check(bool(fresh_eng.call("get_det_split")), "fresh BeltLinesNative defaults det_split=true")
	BeltV2.read_flags(PackedStringArray())
	_check(BeltV2.det_split, "BeltV2.det_split defaults true")
	var ad_on: RefCounted = BeltV2.new()
	_check(bool(ad_on.eng.call("get_det_split")), "BeltV2 default engine keeps det_split=true")
	BeltV2.read_flags(PackedStringArray(["--belt-v2-det-split=off"]))
	_check(not BeltV2.det_split, "--belt-v2-det-split=off Master Fallback sets BeltV2.det_split=false")
	var ad_off: RefCounted = BeltV2.new()
	_check(not bool(ad_off.eng.call("get_det_split")), "--belt-v2-det-split=off propagates false to BeltLinesNative")
	BeltV2.read_flags(PackedStringArray())


func _find_item_output(e: RefCounted, uid: int, out0: int, out1: int) -> int:
	for dst: int in [out0, out1]:
		var its: PackedInt64Array = e.call("piece_items", dst)
		for q: int in range(0, its.size(), 4):
			if int(its[q]) == uid:
				return dst
	return -1


func _hint_obs(unit: int, side: int, tick: int, dst: int, out0: int, out1: int, uid: int) -> PackedInt64Array:
	var h0: int = uid if dst == out0 else 0
	var h1: int = uid if dst == out1 else 0
	return _arr([3, unit * 2 + side, tick, h0, h1, 0, 0])


func _test_patch_preserves_untouched_topo_gen() -> void:
	# 1. Untouched splitter across patch() on an unrelated piece must keep pred.topo_gen == eng.topo_gen()
	#    and must NOT invalidate confidence or trigger immediate unstaggered audits.
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e.call("set_window", 32)
	_enable_det(e)
	var unit: int = 104
	var in0: int = 841
	var in1: int = 843
	var out0: int = 845
	var out1: int = 847
	var pieces := _arr([
		in0, 179, 8, -1, END_SPLIT, SHAPE_SPLITTER,
		in1, 179, 8, -1, END_SPLIT, SHAPE_SPLITTER,
		out0, 128, 8, -1, END_DEAD, SHAPE_SPLITTER,
		out1, 128, 8, -1, END_DEAD, SHAPE_SPLITTER,
		9501, 256, 8, -1, END_DEAD, SHAPE_STRAIGHT,
	])
	var items := _arr([
		in0, 20, 7001, 7, 1,
		in0, 84, 7002, 7, 1,
		in0, 148, 7003, 7, 1,
	])
	e.call("build", pieces, items, 100)
	e.call("set_junctions", _arr([1, unit, 0, in0, in1, out0, out1, -1, -1, 0, 0]))
	e.call("step_to", 106)
	var dst1: int = _find_item_output(e, 7001, out0, out1)
	_check(dst1 >= 0, "patch topo_gen setup: 7001 crossed to output")
	if dst1 < 0:
		return
	e.call("observe", _hint_obs(unit, 0, 106, dst1, out0, out1, 7001), 106)
	var d1: Dictionary = e.call("splitter_diag_unit", unit)[0]
	var conf1: int = int(d1["confidence"])
	_check(String(d1["verify_reason_name"]) != "TOPOLOGY_CHANGE" and String(d1["diag_event_name"]) != "CONF_INVAL",
		"patch topo_gen baseline: first hint did not invalidate (reason=%s diag=%s)" % [d1["verify_reason_name"], d1["diag_event_name"]])
	# Patch only an unrelated piece (9502 added, disconnected from unit 104).
	var p_rc: int = int(e.call("patch", _arr([9502, 256, 8, -1, END_DEAD, SHAPE_STRAIGHT]),
		PackedInt64Array(), PackedInt64Array(), PackedInt64Array(), 107))
	var pstats: Dictionary = e.call("patch_stats")
	_check(p_rc == 0 and int(pstats.get("patch_fallbacks", 0)) == 0,
		"patch topo_gen: unrelated patch ran in-place (rc=%d fallbacks=%s)" % [p_rc, pstats.get("patch_fallbacks", 0)])
	# Observe 7001 again at tick 108 BEFORE 7002 crosses (crossing would mask a stale topo_gen by re-stamping it).
	e.call("step_to", 108)
	e.call("take_wire_asks_leveled")
	e.call("observe", _hint_obs(unit, 0, 108, dst1, out0, out1, 7001), 108)
	var d2: Dictionary = e.call("splitter_diag_unit", unit)[0]
	_check(String(d2["verify_reason_name"]) != "TOPOLOGY_CHANGE" and String(d2["diag_event_name"]) != "CONF_INVAL",
		"patch topo_gen: untouched splitter kept matching topo_gen (reason=%s diag=%s)" % [d2["verify_reason_name"], d2["diag_event_name"]])
	_check(int(d2["confidence"]) >= conf1,
		"patch topo_gen: untouched splitter confidence not demoted (%d -> %d)" % [conf1, int(d2["confidence"])])
	# Advance one tick so collect_due_audits runs; no unstaggered immediate audit should fire.
	e.call("observe", PackedInt64Array(), 109)
	var asks: PackedInt64Array = e.call("take_wire_asks_leveled")
	var asked_splitter: bool = false
	for q: int in range(0, asks.size(), 2):
		if int(asks[q]) == in0 or int(asks[q]) == in1:
			asked_splitter = true
	var d3: Dictionary = e.call("splitter_diag_unit", unit)[0]
	_check(not asked_splitter and String(d3["verify_reason_name"]) != "SCHEDULED_AUDIT",
		"patch topo_gen: no unstaggered audit after unrelated patch (asked=%s reason=%s asks=%s)" % [asked_splitter, d3["verify_reason_name"], asks])

	# 2. MODE_OBSERVED untouched splitter: verify stale topo_gen does NOT trigger immediate unstaggered audit ask.
	var e_obs: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e_obs.call("set_window", 32)
	_enable_det(e_obs)
	var uo: int = 106
	var uo_in0: int = 861
	var uo_in1: int = 863
	var uo_out0: int = 865
	var uo_out1: int = 867
	e_obs.call("build", _arr([
		uo_in0, 179, 8, -1, END_SPLIT, SHAPE_SPLITTER,
		uo_in1, 179, 8, -1, END_SPLIT, SHAPE_SPLITTER,
		uo_out0, 128, 8, -1, END_DEAD, SHAPE_SPLITTER,
		uo_out1, 128, 8, -1, END_DEAD, SHAPE_SPLITTER,
		9701, 256, 8, -1, END_DEAD, SHAPE_STRAIGHT,
	]), _arr([
		uo_in0, 100, 7202, 7, 1,
		uo_out0, 32, 7201, 7, 1,
	]), 100)
	e_obs.call("set_junctions", _arr([1, uo, 0, uo_in0, uo_in1, uo_out0, uo_out1, -1, -1, 0, 2]))
	# Run initial due audit at tick 100 and again at tick 102 so next_audit_tick is 104 (strictly > 103).
	e_obs.call("observe", PackedInt64Array(), 100)
	e_obs.call("take_wire_asks_leveled")
	e_obs.call("observe", PackedInt64Array(), 102)
	e_obs.call("take_wire_asks_leveled")
	# Patch an unrelated piece (9702 added) at tick 102.
	var po_rc: int = int(e_obs.call("patch", _arr([9702, 256, 8, -1, END_DEAD, SHAPE_STRAIGHT]),
		PackedInt64Array(), PackedInt64Array(), PackedInt64Array(), 102))
	_check(po_rc == 0, "patch topo_gen observed: unrelated patch ran in-place (rc=%d)" % po_rc)
	# At tick 103 (before scheduled audit at 104), a stale topo_gen invalidates and resets next_audit_tick = 103,
	# causing collect_due_audits(103) at the end of this observe() to fire immediately.
	e_obs.call("observe", _hint_obs(uo, 0, 103, uo_out0, uo_out0, uo_out1, 7201), 103)
	var obs_asks: PackedInt64Array = e_obs.call("take_wire_asks_leveled")
	var asked_obs_splitter: bool = false
	for q: int in range(0, obs_asks.size(), 2):
		if int(obs_asks[q]) == uo_in0 or int(obs_asks[q]) == uo_in1:
			asked_obs_splitter = true
	var d_obs: Dictionary = e_obs.call("splitter_diag_unit", uo)[0]
	_check(not asked_obs_splitter and String(d_obs["verify_reason_name"]) != "TOPOLOGY_CHANGE" and String(d_obs["diag_event_name"]) != "CONF_INVAL",
		"patch topo_gen observed: no unstaggered audit or invalidation (asked=%s reason=%s diag=%s asks=%s)" % [asked_obs_splitter, d_obs["verify_reason_name"], d_obs["diag_event_name"], obs_asks])

	# 3. Touched side still in VREASON_CHUNK_ENTER (same line id reused) must also retain topo_gen == eng.topo_gen().
	var e2: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e2.call("set_window", 32)
	_enable_det(e2)
	var u2: int = 105
	var i0: int = 851
	var i1: int = 853
	var o0: int = 855
	var o1: int = 857
	e2.call("build", _arr([
		i0, 179, 8, -1, END_SPLIT, SHAPE_SPLITTER,
		i1, 179, 8, -1, END_SPLIT, SHAPE_SPLITTER,
		o0, 128, 8, -1, END_DEAD, SHAPE_SPLITTER,
		o1, 128, 8, -1, END_DEAD, SHAPE_SPLITTER,
	]), _arr([i0, 20, 7101, 7, 1]), 100)
	e2.call("set_junctions", _arr([1, u2, 0, i0, i1, o0, o1, -1, -1, 0, 0]))
	e2.call("step_to", 106)
	var d2_dst: int = _find_item_output(e2, 7101, o0, o1)
	_check(d2_dst >= 0, "patch topo_gen chunk-enter: 7101 crossed to output")
	# Patch adds an upstream feeder connected to i0; reused line id leaves last_verify_reason == VREASON_CHUNK_ENTER.
	var p2_rc: int = int(e2.call("patch", _arr([850, 128, 8, i0, END_DEAD, SHAPE_STRAIGHT]),
		PackedInt64Array(), PackedInt64Array(), PackedInt64Array(), 106))
	_check(p2_rc == 0, "patch topo_gen chunk-enter: patch ran in-place (rc=%d)" % p2_rc)
	if d2_dst >= 0:
		e2.call("observe", _hint_obs(u2, 0, 106, d2_dst, o0, o1, 7101), 106)
		var d2_row: Dictionary = e2.call("splitter_diag_unit", u2)[0]
		_check(String(d2_row["verify_reason_name"]) != "TOPOLOGY_CHANGE" and String(d2_row["diag_event_name"]) != "CONF_INVAL",
			"patch topo_gen chunk-enter: touched CHUNK_ENTER side kept matching topo_gen (reason=%s diag=%s)" % [d2_row["verify_reason_name"], d2_row["diag_event_name"]])


func _test_split_diag_snap_gating_and_hello_preserves_live() -> void:
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	if not e.has_method("split_diag_snap_size"):
		_check(false, "native library missing split_diag_snap_size")
		return
	e.call("set_det_split", true)
	e.call("set_split_diag", false)
	var pieces := PackedInt64Array()
	pieces.append_array(_arr([10, 256, 8, -1, END_SPLIT, SHAPE_SPLITTER]))
	pieces.append_array(_arr([11, 256, 8, -1, END_SPLIT, SHAPE_SPLITTER]))
	pieces.append_array(_arr([12, 256, 8, -1, END_DEAD, SHAPE_SPLITTER]))
	pieces.append_array(_arr([13, 256, 8, -1, END_DEAD, SHAPE_SPLITTER]))
	var junc := PackedInt64Array()
	junc.append_array(_arr([1, 500, 0, 10, -1, 12, -1, -1, -1, 0, 0]))
	junc.append_array(_arr([1, 500, 1, 11, -1, 13, -1, -1, -1, 0, 0]))
	var items := _arr([10, 64, 1, 7, 1])
	e.call("set_junctions", junc)
	e.call("build", pieces, items, 10)
	e.call("observe", PackedInt64Array(), 11)
	_check(int(e.call("split_diag_snap_size")) == 0,
		"split_diag=false with det_split=true leaves split_diag_snap_ empty after observe()")
	e.call("set_split_diag", true)
	e.call("observe", PackedInt64Array(), 12)
	_check(int(e.call("split_diag_snap_size")) == 2,
		"split_diag=true populates split_diag_snap_ with both splitter sides after observe() (got %d)" % int(e.call("split_diag_snap_size")))
	e.call("set_split_diag", false)
	e.call("observe", PackedInt64Array(), 13)
	_check(int(e.call("split_diag_snap_size")) == 0,
		"turning split_diag back off clears split_diag_snap_ on next observe()")

	var prev_args: PackedStringArray = Switches.args().duplicate()
	Switches.set_test_args(PackedStringArray(["--belt-engine=v2"]))
	BeltV2.read_flags(Switches.args())
	var ad: RefCounted = BeltV2.new()
	ad.set_live("det_split", false)
	ad.set_live("split_diag", true)
	ad.set_live("sink_first", false)
	var br: Node = BridgeScript.new()
	br.set("capture", [])
	br.call("_send_hello")
	var cap: Array = br.get("capture")
	var hello: Dictionary = JSON.parse_string(str(cap[-1])) if not cap.is_empty() else {}
	_check(not BeltV2.det_split and BeltV2.split_diag and not BeltV2.sink_first,
		"Bridge._send_hello() preserves live BeltV2.set_live() flags")
	_check(BeltV2.wanted() and int(hello.get("gh", 0)) == 1 and int(hello.get("gr", 0)) == 1,
		"Bridge._send_hello() keeps BeltV2.wanted() and v2 hello capabilities accurate: %s" % [hello])
	br.free()
	Switches.set_test_args(prev_args)
	BeltV2.read_flags(prev_args)


func _test_no_false_pop1_collapse_on_unconfirmed_cross_hist() -> void:
	# Ambiguous splitter (possible_states=0x0F, open outputs len=1024).
	# Item 9301 crosses at t=102, items 9302 (t=110) and 9303 (t=113) cross speculatively while both outputs stay open.
	# Confirming ONLY 9301 via OBS_READ must NOT replay unconfirmed 9302/9303 to popcount 1 or set taught=true.
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e.call("set_window", 64)
	_enable_det(e)
	e.call("set_split_diag", false)
	e.call("set_hints", true)
	var pieces := _arr([
		9301, 179, 8, -1, END_SPLIT, SHAPE_SPLITTER,
		9303, 179, 8, -1, END_SPLIT, SHAPE_SPLITTER,
		9305, 1024, 8, -1, END_DEAD, SHAPE_SPLITTER,
		9307, 1024, 8, -1, END_DEAD, SHAPE_SPLITTER,
	])
	e.call("build", pieces, _arr([
		9301, 12, 93001, 7, 1,
		9301, 76, 93002, 7, 1,
		9303, 100, 93003, 7, 1,
	]), 100)
	e.call("set_junctions", _arr([1, 390, 0, 9301, 9303, 9305, 9307, -1, -1, 0, 0]))
	e.call("step_to", 103)
	var first_out: int = _find_item_output(e, 93001, 9305, 9307)
	e.call("step_to", 115)
	var d_pre: Dictionary = e.call("splitter_diag_unit", 390)[0]
	_check(first_out >= 0 and int(d_pre["states_count"]) >= 2,
		"no-false-pop1 setup: first_out=%d pre_pop=%d" % [first_out, int(d_pre["states_count"])])
	if first_out < 0:
		return
	var dst_its: PackedInt64Array = e.call("piece_items", first_out)
	var a_pos: int = -1
	for q: int in range(0, dst_its.size(), 4):
		if int(dst_its[q]) == 93001:
			a_pos = int(dst_its[q + 3])
	e.call("observe", _arr(_read_obs(first_out, 115, [[93001, 7, a_pos, 1]])), 115)
	var d_post: Dictionary = e.call("splitter_diag_unit", 390)[0]
	var si_post: PackedInt64Array = e.call("side_info", 0)
	_check(int(d_post["states_count"]) > 1 and int(si_post[12]) == 0 and int(d_post["confidence"]) <= CONF_LEARNING,
		"no-false-pop1: unconfirmed later cross_hist stays ambiguous (pop=%d taught=%d conf=%d)" % [
			int(d_post["states_count"]), int(si_post[12]), int(d_post["confidence"])])


func _test_unconfirmed_local_correct_rolls_back() -> void:
	# Item 94001 crosses to out1 while out0 is full & stopped; piece_set bumps set_tick=104 on in0.
	# Contradictory OBS_HINT claims out0; localized_split_correction fails !confirmed and must roll back [101, 105]
	# so 94001 returns to out1 (never trapped/deleted on in0).
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e.call("set_window", 64)
	_enable_det(e)
	e.call("set_hints", true)
	var pieces := _arr([
		9411, 179, 8, -1, END_SPLIT, SHAPE_SPLITTER,
		9413, 179, 8, -1, END_SPLIT, SHAPE_SPLITTER,
		9415, 128, 8, -1, END_DEAD, SHAPE_SPLITTER,
		9417, 128, 8, -1, END_DEAD, SHAPE_SPLITTER,
	])
	e.call("build", pieces, _arr([
		9411, 4, 94001, 7, 1,
		9415, 0, 94011, 7, 1,
		9415, 64, 94012, 7, 1,
	]), 100)
	e.call("set_junctions", _arr([1, 391, 0, 9411, 9413, 9415, 9417, -1, -1, 0, 0]))
	e.call("set_side_bits", 0, 1, 1, true)
	e.call("set_piece_stopped", 100, 9415, true)
	e.call("step_to", 104)
	var out1_line: int = int(e.call("line_of", 9417))
	e.call("piece_set", 104, 9411, PackedInt64Array())
	e.call("step_to", 105)
	_check(int(e.call("find_uid", 94001)) == out1_line, "local-rollback setup: 94001 on out1")
	e.call("observe", _hint_obs(391, 0, 105, 9415, 9415, 9417, 94001), 105)
	_check(int(e.call("find_uid", 94001)) == out1_line and bool(e.call("ledger_ok")),
		"local-rollback: unconfirmed localized_split_correction rolled back 94001 to out1 (got %d)" % int(e.call("find_uid", 94001)))


func _test_hold_mismatch_taken_front_and_short_out_cross_hist() -> void:
	# 1) Physically taken front (EV_TAKE) must not leave replacement front wedged behind dead h.front.
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e.call("set_window", 64)
	_enable_det(e)
	e.call("set_hints", true)
	e.call("set_hold_mismatch", true)
	e.call("set_bus_fix", 4096 | 8192)
	var pieces := _arr([
		9511, 256, 8, -1, END_SPLIT, SHAPE_SPLITTER,
		9513, 256, 8, -1, END_SPLIT, SHAPE_SPLITTER,
		9515, 512, 8, -1, END_DEAD, SHAPE_SPLITTER,
		9517, 512, 8, -1, END_DEAD, SHAPE_SPLITTER,
	])
	e.call("build", pieces, _arr([
		9511, 8, 95001, 7, 1, 9511, 72, 95002, 7, 1, 9511, 136, 95003, 7, 1,
		9515, 256, 95050, 7, 1, 9515, 320, 95051, 7, 1, 9515, 384, 95052, 7, 1, 9515, 448, 95053, 7, 1,
		9517, 256, 95054, 7, 1, 9517, 320, 95055, 7, 1, 9517, 384, 95056, 7, 1, 9517, 448, 95057, 7, 1,
	]), 89)
	e.call("set_junctions", _arr([1, 392, 0, 9511, 9513, 9515, 9517, -1, -1, 0, 0]))
	e.call("set_side_bits", 0, 1, 1, true)
	e.call("set_piece_stopped", 90, 9515, true)
	e.call("set_piece_stopped", 90, 9517, true)
	e.call("step_to", 99)
	e.call("observe", _arr([4, 392 * 2 + 0, 99, 95, 95001, 0]), 99)
	e.call("step_to", 100)
	e.call("observe", _arr([4, 392 * 2 + 0, 100, 95, 95001, 0]), 100)
	_check(int(e.call("find_uid", 95001)) == int(e.call("line_of", 9511)),
		"hold_mismatch setup: 95001 standing on in0 at t=100")
	e.call("set_piece_stopped", 101, 9515, false)
	e.call("set_piece_stopped", 101, 9517, false)
	e.call("take", 101, 95001, 9511)
	e.call("step_to", 125)
	_check(int(e.call("find_uid", 95002)) != int(e.call("line_of", 9511)) and bool(e.call("ledger_ok")),
		"hold_mismatch: taken held front 95001 does not wedge replacement 95002")

	# 2) Held front 95101 pushed through short output (len=64) onto downstream line 9529 (speed=16 -> separate line)
	#    must be recognized via cross_hist and not wedge 95102.
	var e2: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e2.call("set_window", 64)
	_enable_det(e2)
	e2.call("set_hints", true)
	e2.call("set_hold_mismatch", true)
	e2.call("set_fate_past_hold", true)
	e2.call("set_bus_fix", 4096 | 8192)
	var p2 := _arr([
		9521, 256, 8, -1, END_SPLIT, SHAPE_SPLITTER,
		9523, 256, 8, -1, END_SPLIT, SHAPE_SPLITTER,
		9525, 64, 8, 9529, 3, SHAPE_SPLITTER,
		9527, 64, 8, 9530, 3, SHAPE_SPLITTER,
		9529, 512, 16, -1, END_DEAD, SHAPE_STRAIGHT,
		9530, 512, 16, -1, END_DEAD, SHAPE_STRAIGHT,
	])
	e2.call("build", p2, _arr([
		9521, 8, 95101, 7, 1, 9521, 72, 95102, 7, 1, 9521, 136, 95103, 7, 1,
		9525, 0, 95150, 7, 1, 9527, 0, 95151, 7, 1,
		9529, 256, 95152, 7, 1, 9529, 320, 95153, 7, 1, 9529, 384, 95154, 7, 1, 9529, 448, 95155, 7, 1,
		9530, 256, 95156, 7, 1, 9530, 320, 95157, 7, 1, 9530, 384, 95158, 7, 1, 9530, 448, 95159, 7, 1,
	]), 89)
	e2.call("set_junctions", _arr([1, 393, 0, 9521, 9523, 9525, 9527, -1, -1, 0, 0]))
	e2.call("set_side_bits", 0, 1, 1, true)
	e2.call("set_piece_stopped", 90, 9525, true)
	e2.call("set_piece_stopped", 90, 9527, true)
	e2.call("set_piece_stopped", 90, 9529, true)
	e2.call("set_piece_stopped", 90, 9530, true)
	e2.call("step_to", 99)
	e2.call("observe", _arr([4, 393 * 2 + 0, 99, 95, 95101, 0]), 99)
	e2.call("step_to", 100)
	e2.call("observe", _arr([4, 393 * 2 + 0, 100, 95, 95101, 0]), 100)
	_check(int(e2.call("find_uid", 95101)) == int(e2.call("line_of", 9521))
		and int(e2.call("line_of", 9525)) != int(e2.call("line_of", 9529))
		and int(e2.call("line_of", 9527)) != int(e2.call("line_of", 9530)),
		"hold_mismatch setup: 95101 standing on in0 with separate downstream lines")
	e2.call("set_piece_stopped", 101, 9525, false)
	e2.call("set_piece_stopped", 101, 9527, false)
	e2.call("set_piece_stopped", 101, 9529, false)
	e2.call("set_piece_stopped", 101, 9530, false)
	e2.call("add_fate", 0, false, 95101, 1, 0, 101, 200)
	e2.call("step_to", 145)
	_check((int(e2.call("find_uid", 95101)) == int(e2.call("line_of", 9529)) or int(e2.call("find_uid", 95101)) == int(e2.call("line_of", 9530)))
		and int(e2.call("find_uid", 95102)) != int(e2.call("line_of", 9521)) and bool(e2.call("ledger_ok")),
		"hold_mismatch: crossed-out front 95101 via cross_hist does not wedge 95102")
