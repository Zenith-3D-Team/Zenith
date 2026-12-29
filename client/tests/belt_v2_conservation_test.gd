extends SceneTree
## Belt v2 conservation & pc retry escalation regression suite (Wave 2A Fixes A-D).
##
##   godot --headless --audio-driver Dummy --log-file <abs> --path client -s res://tests/belt_v2_conservation_test.gd
##   Optional user args after `--`:
##     --belt-v2-whole-carry-guard=on|off   (default on)
##     --belt-v2-sink-shift-cap=on|off      (default on)
##     --belt-v2-cross-piece-ask=on|off     (default on)
##     --belt-v2-rw-coalesce=on|off         (default off; Test 2 explicitly exercises =on vs =off)
##     --belt-v2-pc-escalate=on|off         (default on)
##
## Covers:
## 1. Case 1 (Chain 128 j=1122 whole-line pull-back, np >= L.length, lvl=5 ask, 0 temp_uid).
## 2. Case 2 (Chain 360 j=2220 same-tick batch, 0 net loss, 0 TEMP, rw coalescing 4->0 + 0->4 -> 4->4).
## 3. Case 3 (END_SINK interior d=-1400 shift cap, BUS_SHIFT_FILL gating, sink-edge drops_front control).
## 4. GREW(4->7) over-capacity carry regression (16/256 collision guard on unread neighbor).
## 5. Opposite legitimate-removal controls (R=[], EV_TAKE, END_OPEN exit).
## 6. Per-(kind, stack) conservation & canon_hash() rollback equivalence.
## 7. pc retry escalation, same-tick stale guard, healthy OUT_SAME/sl clear, duplicate-key pu.

const NativeLibrary := preload("res://scripts/native_library.gd")
const BeltV2 := preload("res://scripts/world/belt_v2_adapter.gd")

const OBS_READ := 0
const OBS_WALL := 1
const OBS_CHECK := 2
const OBS_ROW := 4
const OBS_CHECK_EX := 7
const OUT_SAME := 0
const OUT_SHIFT := 2
const OUT_WHOLE := 3
const OUT_DIFFER := 6

const END_DEAD := 0
const END_SINK := 1
const END_OBSERVED := 2
const END_NEXT := 3
const END_SPLIT := 4
const SH_STRAIGHT := 0
const SH_CURVE := 1
const SH_HIDDEN := 2
const SH_SPLITTER := 3
const SH_LOADER := 4

const BUS_ROW_HOLDS := 4096
const BUS_ROW_FLOW := 8192
const BUS_SHIFT_FRONT := 256
const BUS_SHIFT_FILL := 512
const BUS_SHIFT_PACKED := 16384
const GAP := 64
const TEMP_BIT := 562949953421312  # 1 << 49 (legacy bit; canonical PROV_TEMP is below)
const PROV_BIT := 2251799813685248  # 1 << 51 (lines_v2.h PROVISIONAL)
const PROV_TEMP := 3940649673949184  # (1 << 51) | (1 << 50) | (1 << 49) (lines_v2.h PROV_TEMP)

var fails := 0
var checks := 0

var opt_whole_carry_guard := true
var opt_sink_shift_cap := true
var opt_cross_piece_ask := true
var opt_rw_coalesce_override := -1  # -1 = auto test off vs on; 0 = force off; 1 = force on
var opt_pc_escalate := true
var opt_assert_hidden_gap_engine := false


func _init() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_exists("BeltLinesNative"):
		print("belt_v2_conservation_test: SKIP (no native library with BeltLinesNative)")
		quit(0)
		return
	for a: String in OS.get_cmdline_user_args():
		if a == "--belt-v2-whole-carry-guard=off":
			opt_whole_carry_guard = false
		elif a == "--belt-v2-whole-carry-guard=on":
			opt_whole_carry_guard = true
		elif a == "--belt-v2-sink-shift-cap=off":
			opt_sink_shift_cap = false
		elif a == "--belt-v2-sink-shift-cap=on":
			opt_sink_shift_cap = true
		elif a == "--belt-v2-cross-piece-ask=off":
			opt_cross_piece_ask = false
		elif a == "--belt-v2-cross-piece-ask=on":
			opt_cross_piece_ask = true
		elif a == "--belt-v2-rw-coalesce=off":
			opt_rw_coalesce_override = 0
		elif a == "--belt-v2-rw-coalesce=on":
			opt_rw_coalesce_override = 1
		elif a == "--belt-v2-pc-escalate=off":
			opt_pc_escalate = false
		elif a == "--belt-v2-pc-escalate=on":
			opt_pc_escalate = true
		elif a == "--assert-hidden-gap-engine":
			opt_assert_hidden_gap_engine = true

	print("belt_v2_conservation_test: opts whole_carry_guard=%s sink_shift_cap=%s cross_piece_ask=%s rw_coalesce=%d pc_escalate=%s" % [
		opt_whole_carry_guard, opt_sink_shift_cap, opt_cross_piece_ask, opt_rw_coalesce_override, opt_pc_escalate])

	_test_case1_whole_pullback_ask()
	_test_asks_while_busy()
	_test_asks_in_view()
	_test_case2_batch_and_rw_coalesce()
	_test_case3_end_sink_shift_cap()
	_test_grew_4_to_7_carry_guard()
	_test_legitimate_removals()
	_test_kind_stack_and_rollback()
	_test_pc_escalation_and_stale_guard()
	_test_case3d_small_sink_shift_no_relabel()
	_test_sink_mid_free()
	_test_ring_shift_off_flag()
	_test_sink_held_shift_fill_no_hole()
	_test_sink_interior_shift_no_4to0_wipe()
	_test_temp_ttl_recovery_ask()
	_test_end_hold_expired_fallback()
	_test_sink_shift_rehold_stop_go()
	_test_hidden_gap_overcap()
	_test_ew_budget_isolated_transition()
	_test_creep_budget()
	_test_edge_names()
	_test_edge_names_after()
	_test_moving_line_through_rebuild()
	_test_moving_line_new_front()
	_test_take_order()
	_test_take_read_window()
	_test_packed_no_dup()
	_test_same_line_keep()
	_test_ring_wrap_turbo_120()
	_test_ring_wrap_station_a_front()
	_test_same_line_keep_skips_closed_loop()

	print("belt_v2_conservation_test: %d checks, %d failures" % [checks, fails])
	print("belt_v2_conservation_test: %s" % ("PASS" if fails == 0 else "FAIL"))
	quit(1 if fails > 0 else 0)


func _ok(cond: bool, what: String) -> bool:
	checks += 1
	if not cond:
		fails += 1
		push_error("belt_v2_conservation_test: " + what)
		print("FAIL: " + what)
	return cond


func _new_eng() -> RefCounted:
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e.call("set_window", 32)
	if e.has_method("set_whole_preserve"):
		e.call("set_whole_preserve", false)
	if e.has_method("set_shift_no_overlap"):
		e.call("set_shift_no_overlap", true)
	if e.has_method("set_whole_carry_guard"):
		e.call("set_whole_carry_guard", opt_whole_carry_guard)
	if e.has_method("set_sink_shift_cap"):
		e.call("set_sink_shift_cap", opt_sink_shift_cap)
	if e.has_method("set_cross_piece_ask"):
		e.call("set_cross_piece_ask", opt_cross_piece_ask)
	if e.has_method("set_pc_escalate"):
		e.call("set_pc_escalate", opt_pc_escalate)
	if e.has_method("set_bus_fix"):
		e.call("set_bus_fix", BUS_SHIFT_FRONT | BUS_SHIFT_FILL | BUS_SHIFT_PACKED)
	if e.has_method("set_det_split"):
		e.call("set_det_split", true)
	if e.has_method("set_fullread_ask_suppress"):
		e.call("set_fullread_ask_suppress", true)
	return e


func _zero7() -> PackedInt64Array:
	return PackedInt64Array([0, 0, 0, 0, 0, 0, 0])


func _count_temp(e: RefCounted) -> int:
	var snap: PackedInt64Array = e.call("snapshot")
	var n := 0
	for i in range(0, snap.size() - 4, 5):
		var uid: int = int(snap[i + 2])
		if (uid & TEMP_BIT) != 0 or (uid & PROV_BIT) != 0:
			n += 1
	return n


func _piece_count(e: RefCounted, key: int) -> int:
	var pi: PackedInt64Array = e.call("piece_items", key)
	return int(pi.size() / 4)


func _ask_level_for(asks: PackedInt64Array, key: int) -> int:
	var best := 0
	for i in range(0, asks.size() - 1, 2):
		if int(asks[i]) == key:
			best = maxi(best, int(asks[i + 1]))
	return best


func _parse_rw_for_key(rw: PackedInt64Array, key: int) -> Array:
	var out: Array = []
	var i := 0
	while i + 5 < rw.size():
		var tick: int = int(rw[i])
		var k: int = int(rw[i + 1])
		var cause: int = int(rw[i + 2])
		var res_code: int = int(rw[i + 3])
		var nb: int = int(rw[i + 4])
		var na: int = int(rw[i + 5])
		var next_i: int = i + 6 + (nb + na) * 2
		if nb < 0 or na < 0 or next_i > rw.size():
			break
		if k == key and res_code == 0:
			out.append({"tick": tick, "cause": cause, "nb": nb, "na": na})
		i = next_i
	return out


func _multiset_on_piece(e: RefCounted, key: int) -> Dictionary:
	var pi: PackedInt64Array = e.call("piece_items", key)
	var m: Dictionary = {}
	for i in range(0, pi.size() - 3, 4):
		var ks: String = "%d:%d" % [int(pi[i + 1]), int(pi[i + 2])]
		m[ks] = int(m.get(ks, 0)) + 1
	return m


# 1. Case 1: Chain 128 (1120 -> 1122 -> 1112), whole-line pull-back empties unread 1122, np >= L.length.
func _test_case1_whole_pullback_ask() -> void:
	var e := _new_eng()
	var pieces := PackedInt64Array([
		1112, 256, 16, -1, END_DEAD, SH_STRAIGHT,
		1122, 256, 16, 1112, END_DEAD, SH_STRAIGHT,
		1120, 256, 16, 1122, END_DEAD, SH_STRAIGHT,
	])
	var items := PackedInt64Array([
		1112, 13, 2827, 7, 1,
		1112, 77, 258993643, 7, 1,
		1112, 141, 258985553, 7, 1,
		1112, 205, 258986757, 7, 1,
		1122, 13, 258993918, 7, 1,
		1122, 77, 258994319, 7, 1,
		1122, 215, 258994816, 7, 1,  # gap 138 > GAP+2 -> Case A rejects
		1120, 151, 258979662, 7, 1,  # shifted by dm=+320 -> np=983 >= 768
	])
	e.call("build", pieces, items, 100)
	var obs := PackedInt64Array([
		OBS_READ, 1120, 100, 4,
		258986757, 7, 13, 1,
		258993918, 7, 77, 1,
		258994319, 7, 141, 1,
		258994816, 7, 205, 1,
	])
	var out: PackedInt64Array = e.call("observe", obs, 100)
	_ok(out.size() >= 5 and int(out[3]) == OUT_WHOLE, "case1: expected OUT_WHOLE, got %s" % out)
	_ok(_piece_count(e, 1122) == 0, "case1: pullback emptied unread 1122 (got %d)" % _piece_count(e, 1122))
	_ok(_count_temp(e) == 0, "case1: zero temp_uid minted (got %d)" % _count_temp(e))
	var asks: PackedInt64Array = e.call("take_wire_asks_leveled")
	_ok(_ask_level_for(asks, 1122) == 5, "case1: unread emptied 1122 must receive lvl=5 ask (got %s)" % asks)
	var inv: PackedInt64Array = e.call("invariant_counts")
	_ok(inv == _zero7(), "case1: invariant_counts zero7 (got %s)" % inv)
	_ok(bool(e.call("ledger_ok")), "case1: ledger_ok")


# 1b. The requests come out while the worker still has work. A staged job counts as work, so "busy" is certain here, not a race.
func _test_asks_while_busy() -> void:
	for each_job: bool in [true, false]:
		var e := _new_eng()
		e.call("set_asks_each_job", each_job)
		e.call("build", PackedInt64Array([
			1112, 256, 16, -1, END_DEAD, SH_STRAIGHT,
			1122, 256, 16, 1112, END_DEAD, SH_STRAIGHT,
			1120, 256, 16, 1122, END_DEAD, SH_STRAIGHT,
		]), PackedInt64Array([
			1112, 13, 2827, 7, 1,
			1112, 77, 258993643, 7, 1,
			1112, 141, 258985553, 7, 1,
			1112, 205, 258986757, 7, 1,
			1122, 13, 258993918, 7, 1,
			1122, 77, 258994319, 7, 1,
			1122, 215, 258994816, 7, 1,
			1120, 151, 258979662, 7, 1,
		]), 100)
		e.call("set_defer", true)
		e.call("observe_wire_async", [{"sl": PackedInt64Array([
			1120, 100, 4,
			258986757, 7, 13, 1,
			258993918, 7, 77, 1,
			258994319, 7, 141, 1,
			258994816, 7, 205, 1,
		])}], 100)
		e.call("wait")
		e.call("observe_wire_async", [], 101)
		var busy: bool = e.call("busy")
		var asks: PackedInt64Array = e.call("take_wire_asks_leveled")
		_ok(busy, "asks_while_busy: the engine has work left")
		if each_job:
			_ok(_ask_level_for(asks, 1122) == 5, "asks_while_busy: the finished job's request is there (got %s)" % asks)
			_ok((e.call("take_wire_asks_leveled") as PackedInt64Array).is_empty(), "asks_while_busy: and handed over once")
		else:
			_ok(asks.is_empty(), "asks_while_busy, off: held back until the engine is idle, as before (got %s)" % asks)
		e.call("wait")
		asks = e.call("take_wire_asks_leveled")
		_ok(_ask_level_for(asks, 1122) == (0 if each_job else 5), "asks_while_busy: once in all, switch %s (got %s)" % [each_job, asks])


## An engine that only wants lanes read again.
class AskingEngine extends RefCounted:
	var wants := PackedInt64Array()

	func take_wire_asks_leveled() -> PackedInt64Array:
		var w := wants
		wants = PackedInt64Array()
		return w


# 1c. Of the engine's requests those for lanes in view go out, at most ASKS_A_TAKE at a time, and each lane once.
func _test_asks_in_view() -> void:
	var was: Array = [BeltV2.det_split, BeltV2.fullread_ask_suppress, BeltV2.async_on, BeltV2.asks_each_job]
	BeltV2.det_split = true
	BeltV2.fullread_ask_suppress = true
	BeltV2.async_on = false
	for each_job: bool in [true, false]:
		BeltV2.asks_each_job = each_job
		var lm := PackedInt64Array()
		var all := PackedInt64Array()
		var far_lane := 8001 + 8 * 300
		for i in 301:  # (300 lanes side by side at x 1 to 4, one at x 100)
			var key := 8001 + 8 * i
			var x := 256 * 100 if key == far_lane else 256 + 2 * i
			lm.append_array(PackedInt64Array([key, i + 1, 256, 16, x, 0, 0, 0, x, 256, 0, -1]))
			all.append_array(PackedInt64Array([key, 5]))
		var ad: RefCounted = BeltV2.new()
		ad.call("route", [{"t": "bs", "k": 100, "p": 6, "part": 1, "parts": 1, "lm": lm}])
		ad.newest = 100
		_ok(ad.has_v2(8001) and ad.has_v2(far_lane), "asks_in_view: the lanes are the engine's")
		var eng := AskingEngine.new()
		ad.eng = eng
		eng.wants = PackedInt64Array([8001, 5, far_lane, 5, 8001, 5])
		ad.ask_view = Rect2(-5, -5, 20, 20)
		var got: Dictionary = ad.call("take_asks_leveled")
		var want := PackedInt64Array([8001]) if each_job else PackedInt64Array([8001, far_lane])
		_ok(got["l"] == want, "asks_in_view: lanes out of view are let go, switch %s (got %s)" % [each_job, got])
		ad._inflight_asks.clear()
		eng.wants = all
		got = ad.call("take_asks_leveled")
		var n: int = (got["l"] as PackedInt64Array).size()
		_ok(n == (BeltV2.ASKS_A_TAKE if each_job else 301), "asks_in_view: a flood is cut to what a take may hold, switch %s (got %d)" % [each_job, n])
	BeltV2.det_split = was[0]
	BeltV2.fullread_ask_suppress = was[1]
	BeltV2.async_on = was[2]
	BeltV2.asks_each_job = was[3]


# 2. Case 2: Chain 360 (2782 -> 2222 -> 2220 -> 2216), same-tick batch + coalesced rw.
func _run_case2(coalesce_on: bool) -> Dictionary:
	var e := _new_eng()
	if e.has_method("set_rw_coalesce"):
		e.call("set_rw_coalesce", coalesce_on)
	if e.has_method("set_rewrite_log_on"):
		e.call("set_rewrite_log_on", true)
	var pieces := PackedInt64Array([
		2216, 256, 16, -1, END_DEAD, SH_STRAIGHT,
		2220, 256, 16, 2216, END_DEAD, SH_STRAIGHT,
		2222, 256, 16, 2220, END_DEAD, SH_STRAIGHT,
		2782, 256, 16, 2222, END_DEAD, SH_STRAIGHT,
	])
	var items := PackedInt64Array([
		2220, 13, 258837519, 7, 1,
		2220, 77, 258866630, 7, 1,
		2220, 141, 258859435, 7, 1,
		2220, 205, 258865887, 7, 1,
		2222, 13, 258855552, 7, 1,
		2222, 77, 258829101, 7, 1,
	])
	e.call("build", pieces, items, 200)
	if e.has_method("set_bus_fix"):
		e.call("set_bus_fix", BUS_SHIFT_FRONT | BUS_SHIFT_FILL) # disable shift_packed so 2222 executes raw OUT_SHIFT 4->0 on 2220
	var obs := PackedInt64Array([
		OBS_READ, 2782, 200, 2,
		258855552, 7, 13, 1,
		258829101, 7, 77, 1,
		OBS_READ, 2222, 200, 4,
		258837519, 7, 13, 1,
		258866630, 7, 77, 1,
		258859435, 7, 141, 1,
		258865887, 7, 205, 1,
		OBS_READ, 2220, 200, 4,
		258841827, 7, 13, 1,
		258839769, 7, 77, 1,
		258831392, 7, 141, 1,
		258822292, 7, 205, 1,
	])
	e.call("observe", obs, 200)
	var rw: PackedInt64Array = e.call("take_rewrites")
	var asks: PackedInt64Array = e.call("take_wire_asks_leveled")
	return {
		"count_2220": _piece_count(e, 2220),
		"temp": _count_temp(e),
		"rw_2220": _parse_rw_for_key(rw, 2220),
		"ask_2220": _ask_level_for(asks, 2220),
		"inv": e.call("invariant_counts"),
		"ledger": bool(e.call("ledger_ok")),
	}


func _test_case2_batch_and_rw_coalesce() -> void:
	var raw_res: Dictionary = _run_case2(false)
	var raw_rw: Array = raw_res["rw_2220"]
	_ok(int(raw_res["count_2220"]) == 4, "case2(raw): 2220 kept 4 truth items (got %d)" % int(raw_res["count_2220"]))
	_ok(int(raw_res["temp"]) == 0, "case2(raw): zero TEMP UIDs (got %d)" % int(raw_res["temp"]))
	_ok(raw_rw.size() == 2, "case2(raw): expected 2 raw rw records (4->0, 0->4), got %s" % [raw_rw])
	_ok(int(raw_res["ask_2220"]) == 0, "case2(raw): batch-covered 2220 gets no spurious ask (got %d)" % int(raw_res["ask_2220"]))
	_ok(bool(raw_res["ledger"]) and (raw_res["inv"] as PackedInt64Array) == _zero7(), "case2(raw): ledger+invariants ok")

	var test_coalesce := (opt_rw_coalesce_override != 0)
	if test_coalesce:
		var coal_res: Dictionary = _run_case2(true)
		var coal_rw: Array = coal_res["rw_2220"]
		_ok(int(coal_res["count_2220"]) == 4, "case2(coalesce): 2220 kept 4 items")
		_ok(int(coal_res["temp"]) == 0, "case2(coalesce): zero TEMP UIDs")
		_ok(coal_rw.size() == 1 and int((coal_rw[0] as Dictionary)["nb"]) == 4 and int((coal_rw[0] as Dictionary)["na"]) == 4,
			"case2(coalesce): expected 1 coalesced 4->4 record, got %s" % [coal_rw])


# 3. Case 3: END_SINK interior d=-1400 boundary shift + BUS_SHIFT_FILL gating + sink-edge drops_front control.
func _test_case3_end_sink_shift_cap() -> void:
	# 3a: interior d=-1400 on 10-piece END_SINK non-loader chain
	var e := _new_eng()
	var pieces := PackedInt64Array()
	for i in 10:
		var key: int = 3000 + i
		var nxt: int = -1 if i == 0 else (3000 + i - 1)
		pieces.append_array(PackedInt64Array([key, 256, 8, nxt, END_SINK, SH_STRAIGHT]))
	var items := PackedInt64Array()
	for slot in 40:
		var place: int = 8 + slot * GAP
		var p_idx: int = int(place / 256)
		var pos: int = place % 256
		items.append_array(PackedInt64Array([3000 + p_idx, pos, 50000 + slot, 7, 1]))
	e.call("build", pieces, items, 300)
	# p2 (off=512..767) receives slots 30..33 (engine places 1928..2120) at p2 local 16..208 (line 528..720): d = -1400
	var obs := PackedInt64Array([
		OBS_READ, 3002, 300, 4,
		50030, 7, 16, 1,
		50031, 7, 80, 1,
		50032, 7, 144, 1,
		50033, 7, 208, 1,
	])
	e.call("observe", obs, 300)
	var wiped := 0
	for k in [3006, 3007, 3008, 3009]:
		if _piece_count(e, k) == 0:
			wiped += 1
	_ok(wiped == 0, "case3a: END_SINK interior d=-1400 must not wipe upstream pieces (wiped=%d)" % wiped)
	_ok(bool(e.call("ledger_ok")), "case3a: ledger_ok")
	var inv: PackedInt64Array = e.call("invariant_counts")
	# All structural invariants except provisional try_packed() placeholders (inv[4]) must stay 0.
	var struct_ok: bool = inv.size() == 7 and int(inv[0]) == 0 and int(inv[1]) == 0 and int(inv[2]) == 0 and int(inv[3]) == 0 and int(inv[5]) == 0 and int(inv[6]) == 0
	_ok(struct_ok, "case3a: structural invariants zero (excl prov=%d): %s" % [int(inv[4]) if inv.size() >= 5 else -1, inv])

	# 3b: BUS_SHIFT_FILL gating on END_SINK backward shift d=+128 (= 2*GAP, front rests at 13 < GAP)
	var e_fill := _new_eng()
	var p_fill := PackedInt64Array([
		3100, 256, 8, -1, END_SINK, SH_STRAIGHT,
		3101, 256, 8, 3100, END_SINK, SH_STRAIGHT,
		3102, 256, 8, 3101, END_SINK, SH_STRAIGHT,
	])
	var it_fill := PackedInt64Array([
		3100, 13, 60000, 7, 1,
		3100, 77, 60001, 7, 1,
		3100, 141, 60002, 7, 1,
		3100, 205, 60003, 7, 1,
		3101, 13, 60004, 7, 1,
		3101, 77, 60005, 7, 1,
	])
	e_fill.call("build", p_fill, it_fill, 310)
	var obs_fill := PackedInt64Array([
		OBS_READ, 3101, 310, 2,
		60004, 7, 141, 1,
		60005, 7, 205, 1,
	])
	e_fill.call("observe", obs_fill, 310)
	_ok(_count_temp(e_fill) == 0, "case3b: BUS_SHIFT_FILL must not mint TEMP on END_SINK (got %d)" % _count_temp(e_fill))
	_ok(bool(e_fill.call("ledger_ok")), "case3b: ledger_ok")

	# 3c: Control — legitimate sink-edge drops_front on p0 (front piece) must NOT be blocked
	var e_edge := _new_eng()
	var p_edge := PackedInt64Array([
		3200, 256, 8, -1, END_SINK, SH_STRAIGHT,
		3201, 256, 8, 3200, END_SINK, SH_STRAIGHT,
	])
	var it_edge := PackedInt64Array([
		3200, 13, 70000, 7, 1,
		3200, 77, 70001, 7, 1,
		3200, 141, 70002, 7, 1,
		3200, 205, 70003, 7, 1,
		3201, 13, 70004, 7, 1,
		3201, 77, 70005, 7, 1,
	])
	e_edge.call("build", p_edge, it_edge, 320)
	# d = -256 on front piece 3200 drops front 4 items legitimately off sink edge
	var obs_edge := PackedInt64Array([
		OBS_READ, 3200, 320, 2,
		70004, 7, 13, 1,
		70005, 7, 77, 1,
	])
	var out_edge: PackedInt64Array = e_edge.call("observe", obs_edge, 320)
	var total_after: int = int((e_edge.call("snapshot") as PackedInt64Array).size() / 5)
	_ok(out_edge.size() >= 5 and int(out_edge[3]) == OUT_SHIFT, "case3c: sink-edge drain runs OUT_SHIFT (got %s)" % out_edge)
	_ok(total_after == 2, "case3c: sink-edge drain leaves 2 items (got %d)" % total_after)
	_ok(bool(e_edge.call("ledger_ok")), "case3c: ledger_ok")

	# 3e: Normal express-belt 1-update forward shift (d=-144 on speed=24) on interior END_SINK must NOT trigger OUT_WHOLE cap.
	var e_catch := _new_eng()
	var p_catch := PackedInt64Array([
		3250, 256, 24, -1, END_SINK, SH_STRAIGHT,
		3251, 256, 24, 3250, END_SINK, SH_STRAIGHT,
		3252, 256, 24, 3251, END_SINK, SH_STRAIGHT,
	])
	var it_catch := PackedInt64Array([
		3250, 0, 70500, 7, 1, 3250, 64, 70501, 7, 1, 3250, 128, 70502, 7, 1, 3250, 192, 70503, 7, 1,
		3251, 0, 70504, 7, 1, 3251, 64, 70505, 7, 1, 3251, 128, 70506, 7, 1, 3251, 192, 70507, 7, 1,
		3252, 0, 70508, 7, 1, 3252, 64, 70509, 7, 1, 3252, 128, 70510, 7, 1, 3252, 192, 70511, 7, 1,
	])
	e_catch.call("build", p_catch, it_catch, 325)
	var out_catch: PackedInt64Array = e_catch.call("observe", PackedInt64Array([
		OBS_READ, 3251, 325, 4,
		70507, 7, 48, 1, 70508, 7, 112, 1, 70509, 7, 176, 1, 70510, 7, 240, 1,
	]), 325)
	var ws_catch: Dictionary = e_catch.call("wire_stats")
	_ok(out_catch.size() >= 5 and int(out_catch[3]) == OUT_SHIFT, "case3e: d=-144 express interior END_SINK stays OUT_SHIFT (got %s)" % out_catch)
	_ok(int(ws_catch.get("shift_packed_cap", 0)) == 0, "case3e: shift_packed_cap must stay 0 on d=-144 catch-up (got %d)" % int(ws_catch.get("shift_packed_cap", 0)))
	_ok(bool(e_catch.call("ledger_ok")), "case3e: ledger_ok")


# 4. GREW(4->7) over-capacity carry regression (16/256 collision onto unread neighbor p0).
func _test_grew_4_to_7_carry_guard() -> void:
	var e := _new_eng()
	var pieces := PackedInt64Array([
		4000, 256, 16, -1, END_DEAD, SH_STRAIGHT,
		4001, 256, 16, 4000, END_DEAD, SH_STRAIGHT,
		4002, 256, 16, 4001, END_DEAD, SH_STRAIGHT,
	])
	var items := PackedInt64Array([
		# Unread p0 (len=1.0) holds 4 packed items at @29, @93, @157, @221 (301-221=80 >= GAP from R[0])
		4000, 29, 80001, 7, 1,
		4000, 93, 80002, 7, 1,
		4000, 157, 80003, 7, 1,
		4000, 221, 80004, 7, 1,
		# Read p1 (256..511) holds 4 items (places 269, 333, 397, 461)
		4001, 13, 80011, 7, 1,
		4001, 77, 80012, 7, 1,
		4001, 141, 80013, 7, 1,
		4001, 205, 80014, 7, 1,
		# Back p2 (512..767) holds 3 items (places 557, 621, 685; 557-493=64 >= GAP from R[3])
		4002, 45, 80021, 7, 1,
		4002, 109, 80022, 7, 1,
		4002, 173, 80023, 7, 1,
	])
	e.call("build", pieces, items, 400)
	# dds = [-256, -256, -256, +32] -> OUT_WHOLE median dm = -256 -> 80011..80013 land at @13, @77, @141 (16 away from p0!)
	var obs := PackedInt64Array([
		OBS_READ, 4001, 400, 4,
		80021, 7, 45, 1,
		80022, 7, 109, 1,
		80023, 7, 173, 1,
		80014, 7, 237, 1,
	])
	e.call("observe", obs, 400)
	var p0_n := _piece_count(e, 4000)
	var inv: PackedInt64Array = e.call("invariant_counts")
	_ok(p0_n <= 4, "grew4to7: unread p0 must stay <= 4 items (got %d)" % p0_n)
	_ok(int(inv[1]) == 0, "grew4to7: unpermitted_overlaps must be 0 (got %s)" % inv)
	_ok(bool(e.call("ledger_ok")), "grew4to7: ledger_ok")


# 5. Opposite legitimate-removal controls: R=[], EV_TAKE, END_OPEN exit.
func _test_legitimate_removals() -> void:
	# 5a: genuine R=[] full read clears piece without spurious ask or restore
	var e1 := _new_eng()
	e1.call("build", PackedInt64Array([5000, 256, 16, -1, END_DEAD, SH_STRAIGHT]), PackedInt64Array([
		5000, 13, 90001, 7, 1,
		5000, 77, 90002, 7, 1,
		5000, 141, 90003, 7, 1,
		5000, 205, 90004, 7, 1,
	]), 500)
	e1.call("observe", PackedInt64Array([OBS_READ, 5000, 500, 0]), 500)
	_ok(_piece_count(e1, 5000) == 0, "ctrl5a: R=[] clears piece")
	_ok(_count_temp(e1) == 0, "ctrl5a: zero phantoms/temp")
	_ok((e1.call("take_wire_asks_leveled") as PackedInt64Array).is_empty(), "ctrl5a: zero re-asks on R=[]")

	# 5b: EV_TAKE removes front item cleanly
	var e2 := _new_eng()
	e2.call("build", PackedInt64Array([5100, 256, 16, -1, END_DEAD, SH_STRAIGHT]), PackedInt64Array([
		5100, 13, 91001, 7, 1,
		5100, 77, 91002, 7, 1,
	]), 510)
	_ok(bool(e2.call("take_hand", 511, 5100, -1, 7, 1)), "ctrl5b: take_hand succeeded")
	e2.call("step_to", 511)
	_ok(_piece_count(e2, 5100) == 1, "ctrl5b: 1 item remains after EV_TAKE (got %d)" % _piece_count(e2, 5100))
	_ok((e2.call("take_wire_asks_leveled") as PackedInt64Array).is_empty(), "ctrl5b: zero re-asks on EV_TAKE")

	# 5c: END_OPEN (free END_SINK) front exit clears naturally
	var e3 := _new_eng()
	if e3.has_method("set_sink_guess_new"):
		e3.call("set_sink_guess_new", true)
	e3.call("build", PackedInt64Array([5200, 256, 16, -1, END_SINK, SH_STRAIGHT]), PackedInt64Array([
		5200, 16, 92001, 7, 1,
		5200, 80, 92002, 7, 1,
	]), 520)
	e3.call("step_to", 530)
	_ok(_piece_count(e3, 5200) == 0, "ctrl5c: END_OPEN items exited naturally (got %d)" % _piece_count(e3, 5200))
	_ok(_count_temp(e3) == 0, "ctrl5c: zero phantoms/temp")
	_ok((e3.call("take_wire_asks_leveled") as PackedInt64Array).is_empty(), "ctrl5c: zero re-asks on END_OPEN exit")


# 6. Per-(kind, stack) conservation & canon_hash() rollback equivalence.
func _test_kind_stack_and_rollback() -> void:
	var e := _new_eng()
	var pieces := PackedInt64Array([
		6000, 256, 16, -1, END_DEAD, SH_STRAIGHT,
		6001, 256, 16, 6000, END_DEAD, SH_STRAIGHT,
		6002, 256, 16, 6001, END_DEAD, SH_STRAIGHT,
	])
	var items := PackedInt64Array([
		6000, 61, 100001, 7, 1,
		6000, 125, 100002, 12, 2,
		6000, 189, 100003, 19, 4,
		6001, 13, 100011, 7, 2,
		6001, 77, 100012, 12, 4,
		6001, 141, 100013, 19, 1,
		6001, 205, 100014, 7, 4,
		6002, 13, 100021, 12, 1,
		6002, 77, 100022, 19, 2,
		6002, 141, 100023, 7, 4,
	])
	e.call("build", pieces, items, 600)
	var before_p0 := _multiset_on_piece(e, 6000)
	var obs := PackedInt64Array([
		OBS_READ, 6001, 600, 4,
		100021, 12, 45, 1,
		100022, 19, 109, 2,
		100023, 7, 173, 4,
		100014, 7, 237, 4,
	])
	e.call("observe", obs, 600)
	var after_p0 := _multiset_on_piece(e, 6000)
	_ok(before_p0 == after_p0, "ks6: unread p0 per-(kind,stack) conserved (%s vs %s)" % [before_p0, after_p0])
	_ok((e.call("invariant_counts") as PackedInt64Array) == _zero7(), "ks6: invariant_counts zero7")
	_ok(bool(e.call("ledger_ok")), "ks6: ledger_ok")

	# Rollback equivalence: clean control vs engine that stepped + ran rejected/no-op relabel + rewound
	var ea := _new_eng()
	var eb := _new_eng()
	ea.call("build", pieces, items, 600)
	eb.call("build", pieces, items, 600)
	ea.call("step_to", 605)
	eb.call("step_to", 605)
	var h_clean: int = int(eb.call("canon_hash"))
	# Refused relabel onto non-existent/same-line conflicting uid must leave canon_hash intact
	var r_ok: bool = bool(ea.call("relabel", 999999, 100001))
	_ok(not r_ok, "ks6: invalid relabel refused")
	_ok(int(ea.call("canon_hash")) == h_clean, "ks6: canon_hash unchanged after refused attempt")
	ea.call("step_to", 610)
	eb.call("step_to", 610)
	ea.call("rewind", 5)
	eb.call("rewind", 5)
	_ok(int(ea.call("canon_hash")) == int(eb.call("canon_hash")), "ks6: rewind canon_hash matches clean control")


# 7. pc retry escalation, same-tick stale guard, healthy OUT_SAME/sl clear, duplicate-key pu.
func _test_pc_escalation_and_stale_guard() -> void:
	# 7a: lines_v2_wire.cpp OBS_CHECK / OBS_CHECK_EX escalation
	var e := _new_eng()
	e.call("build", PackedInt64Array([7001, 256, 16, -1, END_DEAD, SH_STRAIGHT]), PackedInt64Array([
		7001, 13, 110001, 7, 1,
		7001, 77, 110002, 7, 1,
		7001, 141, 110003, 7, 1,
		7001, 205, 110004, 7, 1,
	]), 100)
	# Wrong front UID with matching count and positions -> must escalate to lvl=5
	e.call("observe", PackedInt64Array([OBS_CHECK, 7001, 100, 4, 13, 205, 999999, 110004]), 100)
	var a_uid: PackedInt64Array = e.call("take_wire_asks_leveled")
	_ok(_ask_level_for(a_uid, 7001) == 5, "pc7a: wrong fu UID must escalate to lvl=5 (got %s)" % a_uid)
	# Wrong pf_mid_pos with matching count/positions/UIDs -> must escalate to lvl=5
	e.call("observe", PackedInt64Array([OBS_CHECK_EX, 7001, 100, 4, 13, 205, 110001, 110004, 4, 150, 0]), 100)
	var a_pf: PackedInt64Array = e.call("take_wire_asks_leveled")
	_ok(_ask_level_for(a_pf, 7001) == 5, "pc7a: wrong pf_mid_pos must escalate to lvl=5 (got %s)" % a_pf)
	# Pure phase drift within GAP with matching UIDs -> stays lvl=3
	e.call("observe", PackedInt64Array([OBS_CHECK, 7001, 100, 4, 21, 213, 110001, 110004]), 100)
	var a_drift: PackedInt64Array = e.call("take_wire_asks_leveled")
	_ok(_ask_level_for(a_drift, 7001) == 3, "pc7a: pure phase drift stays lvl=3 (got %s)" % a_drift)

	# 7b: belt_v2_adapter.gd _inflight_asks same-tick stale guard, unverified pc retention, OUT_SAME & sl clear
	var saved_det: bool = BeltV2.det_split
	var saved_sup: bool = BeltV2.fullread_ask_suppress
	var saved_async: bool = BeltV2.async_on
	BeltV2.det_split = true
	BeltV2.fullread_ask_suppress = true
	BeltV2.async_on = false
	var ad: RefCounted = BeltV2.new()
	var has_pc_esc_prop: bool = "pc_escalate" in ad
	var saved_pc_esc: bool = bool(ad.get("pc_escalate")) if has_pc_esc_prop else true
	if has_pc_esc_prop:
		ad.set("pc_escalate", opt_pc_escalate)
	# Seed piece 7001 into adapter's router/engine
	ad.call("route", [{"t": "bs", "k": 100, "p": 6, "part": 1, "parts": 1, "lm": PackedInt64Array([7001, 1, 256, 16, 256, 0, 0, 0, 0, 0, 0, -1]), "sl": PackedInt64Array([7001, 100, 4, 110001, 7, 13, 1, 110002, 7, 77, 1, 110003, 7, 141, 1, 110004, 7, 205, 1])}])
	ad.newest = 100
	ad._inflight_asks[7001] = {"sent": 100, "attempts": 1, "level": 2, "topo": ad._ask_topo}
	# Same-tick stale pc (t_pc == 100 == sent) must NOT erase or mark replied
	ad._clear_inflight_from_parts([{"pc": PackedInt64Array([7001, 100, 4, 13, 205])}])
	_ok(ad._inflight_asks.has(7001) and not bool((ad._inflight_asks[7001] as Dictionary).get("pc_replied", false)),
		"pc7b: same-tick t_pc==sent must not clear or mark replied (%s)" % [ad._inflight_asks.get(7001, {})])
	# Newer pc (t_pc == 105 > sent) must NOT erase unverified lvl<=3 entry
	ad._clear_inflight_from_parts([{"pc": PackedInt64Array([7001, 105, 4, 13, 205])}])
	_ok(ad._inflight_asks.has(7001), "pc7b: unverified pc t_pc>sent must not erase _inflight_asks")
	# Subsequent mismatch triggers immediate lvl=5 escalation with attempts=2
	if ad.has_v2(7001):
		ad.asks.append(7001)
		var drained: Dictionary = ad.call("take_asks_leveled")
		var d_lv: PackedInt64Array = drained["lv"]
		_ok(d_lv.size() == 1 and int(d_lv[0]) == 5, "pc7b: mismatch after pc reply escalates to lvl=5 (got %s)" % [drained])
		_ok(ad._inflight_asks.has(7001) and int((ad._inflight_asks[7001] as Dictionary)["attempts"]) == 2,
			"pc7b: escalated ask preserves attempts=2 (got %s)" % [ad._inflight_asks.get(7001, {})])
		# Healthy OUT_SAME at t=110 > sent clears cleanly
		var ok_res := PackedInt64Array([OBS_CHECK, 7001, 110, OUT_SAME, 0])
		ad._count_range(ok_res, 110, 0, ok_res.size())
		_ok(not ad._inflight_asks.has(7001), "pc7b: healthy OUT_SAME clears _inflight_asks")
		# Healthy sl at t=115 >= sent clears cleanly
		ad._inflight_asks[7001] = {"sent": 110, "attempts": 1, "level": 5, "topo": ad._ask_topo}
		ad._clear_inflight_from_parts([{"sl": PackedInt64Array([7001, 115, 0])}])
		_ok(not ad._inflight_asks.has(7001), "pc7b: healthy sl clears _inflight_asks")
	else:
		_ok(false, "pc7b: adapter router did not register piece 7001 on v2")
	if has_pc_esc_prop:
		ad.set("pc_escalate", saved_pc_esc)
	BeltV2.det_split = saved_det
	BeltV2.fullread_ask_suppress = saved_sup
	BeltV2.async_on = saved_async

	# 7c: duplicate-key pu in one part must not overwrite first record's fu/bu
	var e_dup := _new_eng()
	var rt: RefCounted = ClassDB.instantiate("BeltLaneRouterNative")
	var part_seed: Array = [{
		"t": "bs",
		"k": 100,
		"p": 6,
		"part": 1,
		"parts": 1,
		"lm": PackedInt64Array([7001, 1, 256, 16, 256, 0, 0, 0, 0, 0, 0, -1]),
		"sl": PackedInt64Array([7001, 100, 4, 120001, 7, 13, 1, 120002, 7, 77, 1, 120003, 7, 141, 1, 120004, 7, 205, 1]),
	}]
	rt.call("route_update", part_seed, true, true)
	rt.call("route_update", [], true, true)  # clear changed_ so snap_keys does not suppress pc on 7001
	if e_dup.has_method("set_sink_guess_new"):
		e_dup.call("set_sink_guess_new", true)
	e_dup.call("build", PackedInt64Array([7001, 256, 16, -1, END_SINK, SH_STRAIGHT]), PackedInt64Array([
		7001, 13, 120001, 7, 1,
		7001, 77, 120002, 7, 1,
		7001, 141, 120003, 7, 1,
		7001, 205, 120004, 7, 1,
	]), 100)
	# At t=100: [120001@13, 120002@77, 120003@141, 120004@205]
	# At t=101 (free END_SINK, spd=16): 120001 exits (<0), leaving [120002@61, 120003@125, 120004@189]
	if e_dup.has_method("collect_parts") and e_dup.has_method("observe_collected"):
		var dup_parts: Array = [{
			"k": 101,
			"pc": PackedInt64Array([
				7001, 100, 4, 13, 205,
				7001, 101, 3, 61, 189,
			]),
			"pu": PackedInt64Array([
				7001, 120001, 120004,
				7001, 120002, 120004,
			]),
		}]
		e_dup.call("collect_parts", dup_parts, rt, true, true)
		var dup_out: PackedInt64Array = e_dup.call("observe_collected", 101, false)
		var checks_seen := 0
		var differs := 0
		for i in range(0, dup_out.size() - 4, 5):
			if int(dup_out[i]) == OBS_CHECK:
				checks_seen += 1
				if int(dup_out[i + 3]) == OUT_DIFFER:
					differs += 1
		_ok(checks_seen == 2 and differs == 0,
			"pc7c: duplicate-key pu in one part must preserve both fu/bu (seen=%d differs=%d out=%s)" % [checks_seen, differs, dup_out])
	else:
		_ok(false, "pc7c: missing collect_parts/observe_collected")


# 3d. Small END_SINK shift (d=+64 <= 2*GAP) must NOT trigger try_packed OUT_RELABEL or mint TEMP UIDs.
func _test_case3d_small_sink_shift_no_relabel() -> void:
	var e := _new_eng()
	var pieces := PackedInt64Array([
		3300, 256, 8, -1, END_SINK, SH_STRAIGHT,
		3301, 256, 8, 3300, END_SINK, SH_STRAIGHT,
	])
	var items := PackedInt64Array([
		3300, 13, 71000, 7, 1,
		3300, 77, 71001, 7, 1,
		3300, 141, 71002, 7, 1,
		3300, 205, 71003, 7, 1,
		3301, 13, 71004, 7, 1,
		3301, 77, 71005, 7, 1,
	])
	e.call("build", pieces, items, 330)
	var obs := PackedInt64Array([
		OBS_READ, 3301, 330, 2,
		71004, 7, 77, 1,
		71005, 7, 141, 1,
	])
	var out: PackedInt64Array = e.call("observe", obs, 330)
	var ws: Dictionary = e.call("wire_stats")
	_ok(out.size() >= 5 and int(out[3]) == OUT_SHIFT, "case3d: small d=+64 END_SINK shift stays OUT_SHIFT (got %s)" % out)
	_ok(int(ws.get("shift_packed_relabel", 0)) == 0, "case3d: shift_packed_relabel must be 0 on END_SINK (got %d)" % int(ws.get("shift_packed_relabel", 0)))
	_ok(_count_temp(e) == 0, "case3d: zero TEMP UIDs on small END_SINK shift (got %d)" % _count_temp(e))
	_ok(bool(e.call("ledger_ok")), "case3d: ledger_ok")


# 8. sink_mid_free: packed interior forward read on a held END_SINK SHAPE_LOADER frees the line at back-dated tick.
func _test_sink_mid_free() -> void:
	for mode_on in [true, false]:
		var e := _new_eng()
		if e.has_method("set_sink_mid_free"):
			e.call("set_sink_mid_free", mode_on)
		var pieces := PackedInt64Array([
			3400, 128, 24, -1, END_SINK, 4,  # SHAPE_LOADER = 4
			3401, 256, 24, 3400, END_SINK, 0,
		])
		var items := PackedInt64Array([
			3400, 0, 72000, 7, 1,
			3400, 64, 72001, 7, 1,
			3401, 0, 72002, 7, 1,
			3401, 64, 72003, 7, 1,
			3401, 128, 72004, 7, 1,
			3401, 192, 72005, 7, 1,
		])
		e.call("build", pieces, items, 100)
		# Hold loader 3400 via two identical front reads at t=100 and t=106.
		e.call("observe", PackedInt64Array([OBS_READ, 3400, 100, 2, 72000, 7, 0, 1, 72001, 7, 64, 1]), 100)
		e.call("observe", PackedInt64Array([OBS_READ, 3400, 106, 2, 72000, 7, 0, 1, 72001, 7, 64, 1]), 106)
		# Interior piece 3401 (len 256, off 128) holds 72002@128, 72003@192, 72004@256, 72005@320;
		# shifted forward by d=-24 (1 express tick) -> 72003@168 (local 40), 72004@232 (104), 72005@296 (168).
		e.call("observe", PackedInt64Array([
			OBS_READ, 3401, 112, 3,
			72003, 7, 40, 1,
			72004, 7, 104, 1,
			72005, 7, 168, 1,
		]), 112)
		var ws: Dictionary = e.call("wire_stats")
		var li: int = int(e.call("line_of", 3400))
		var info: PackedInt64Array = e.call("line_info", li) if li >= 0 else PackedInt64Array()
		var sf: int = int(info[7]) if info.size() >= 8 else -1
		if mode_on:
			_ok(int(ws.get("sink_mid_frees", 0)) == 1 and sf == 1,
				"sink_mid_free(on): held loader freed (mid_frees=%d sink_free=%d)" % [int(ws.get("sink_mid_frees", 0)), sf])
		else:
			_ok(int(ws.get("sink_mid_frees", 0)) == 0 and sf == 0,
				"sink_mid_free(off): held loader stays held (mid_frees=%d sink_free=%d)" % [int(ws.get("sink_mid_frees", 0)), sf])
		_ok(bool(e.call("ledger_ok")), "sink_mid_free(%s): ledger_ok" % str(mode_on))


# 9. --belt-v2-ring-shift=off disables shift_tail explicitly instead of falling back to -1 / both.
func _test_ring_shift_off_flag() -> void:
	var saved_st: bool = BeltV2.shift_tail
	var saved_rs: int = BeltV2.ring_shift
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off", "--belt-v2-ring-shift=off"]))
	_ok(BeltV2.shift_tail == false and BeltV2.ring_shift == 0,
		"ring-shift=off: sets shift_tail=false and ring_shift=0 (got st=%s rs=%d)" % [BeltV2.shift_tail, BeltV2.ring_shift])
	BeltV2.shift_tail = saved_st
	BeltV2.ring_shift = saved_rs


# 10. Held non-loader END_SINK d > 0 backward shift fills instead of carving a hole.
func _test_sink_held_shift_fill_no_hole() -> void:
	var e := _new_eng()
	var pieces := PackedInt64Array([
		3500, 256, 8, -1, END_SINK, SH_STRAIGHT,
		3501, 256, 8, 3500, END_SINK, SH_STRAIGHT,
		3502, 256, 8, 3501, END_SINK, SH_STRAIGHT,
	])
	var items := PackedInt64Array([
		3500, 13, 73000, 7, 1,
		3500, 77, 73001, 7, 1,
		3500, 141, 73002, 7, 1,
		3500, 205, 73003, 7, 1,
		3501, 13, 73004, 7, 1,
		3501, 77, 73005, 7, 1,
	])
	e.call("build", pieces, items, 100)
	# Confirm front piece 3500 standing (two identical reads -> sink_free=false).
	e.call("observe", PackedInt64Array([OBS_READ, 3500, 100, 4, 73000, 7, 13, 1, 73001, 7, 77, 1, 73002, 7, 141, 1, 73003, 7, 205, 1]), 100)
	e.call("observe", PackedInt64Array([OBS_READ, 3500, 106, 4, 73000, 7, 13, 1, 73001, 7, 77, 1, 73002, 7, 141, 1, 73003, 7, 205, 1]), 106)
	e.call("observe", PackedInt64Array([OBS_READ, 3501, 106, 2, 73004, 7, 141, 1, 73005, 7, 205, 1]), 106)
	var ws: Dictionary = e.call("wire_stats")
	var c0 := _piece_count(e, 3500)
	var c1 := _piece_count(e, 3501)
	if opt_sink_shift_cap:
		_ok(c0 == 4 and c1 == 4, "sink_held_fill: held non-loader END_SINK d=+128 leaves no hole (c0=%d c1=%d)" % [c0, c1])
		_ok(int(ws.get("shift_front_filled", 0)) >= 2, "sink_held_fill: BUS_SHIFT_FILL filled gap (got %d)" % int(ws.get("shift_front_filled", 0)))
	_ok(bool(e.call("ledger_ok")), "sink_held_fill: ledger_ok")

	# Observed non-loader END_SINK (front_seen=1, sink_free=true) with d=+64 keeps front AND fills 1-slot gap (no hole).
	var e_obs := _new_eng()
	var p_obs := PackedInt64Array([
		3550, 256, 24, -1, END_SINK, SH_STRAIGHT,
		3551, 256, 24, 3550, END_SINK, SH_STRAIGHT,
	])
	var it_obs := PackedInt64Array([
		3550, 52, 73500, 7, 1, 3550, 116, 73501, 7, 1, 3550, 180, 73502, 7, 1, 3550, 244, 73503, 7, 1,
		3551, 52, 73504, 7, 1, 3551, 116, 73505, 7, 1,
	])
	e_obs.call("build", p_obs, it_obs, 100)
	e_obs.call("observe", PackedInt64Array([OBS_READ, 3550, 100, 4, 73500, 7, 52, 1, 73501, 7, 116, 1, 73502, 7, 180, 1, 73503, 7, 244, 1]), 100)
	e_obs.call("observe", PackedInt64Array([OBS_READ, 3551, 100, 2, 73504, 7, 116, 1, 73505, 7, 180, 1]), 100)
	var obs_c0 := _piece_count(e_obs, 3550)
	var obs_c1 := _piece_count(e_obs, 3551)
	_ok(obs_c0 == 4 and obs_c1 == 3, "sink_obs_fill: front_seen=1 non-loader END_SINK d=+64 fills 1-slot gap (c0=%d c1=%d)" % [obs_c0, obs_c1])
	_ok(bool(e_obs.call("ledger_ok")), "sink_obs_fill: ledger_ok")


# 11. Interior END_SINK (non-loader and SHAPE_LOADER) large d > 0 shift avoids 4->0 OUT_SHIFT wipes.
func _test_sink_interior_shift_no_4to0_wipe() -> void:
	for is_loader in [false, true]:
		var e := _new_eng()
		if e.has_method("set_rewrite_log_on"):
			e.call("set_rewrite_log_on", true)
		var base_k := 3700 if is_loader else 3600
		var pieces := PackedInt64Array()
		for i in 15:
			var k := base_k + i
			var nxt := -1 if i == 0 else (base_k + i - 1)
			var sh := 4 if (is_loader and i == 0) else SH_STRAIGHT
			pieces.append_array(PackedInt64Array([k, 256, 24, nxt, END_SINK, sh]))
		var items := PackedInt64Array()
		for i in 15:
			for s in 4:
				items.append_array(PackedInt64Array([base_k + i, 8 + s * GAP, 74000 + i * 4 + s, 7, 1]))
		e.call("build", pieces, items, 100)
		var f_obs := PackedInt64Array([
			OBS_READ, base_k, 100, 4,
			74000, 7, 8, 1, 74001, 7, 72, 1, 74002, 7, 136, 1, 74003, 7, 200, 1,
		])
		e.call("observe", f_obs, 100)
		var f_obs2 := PackedInt64Array([
			OBS_READ, base_k, 106, 4,
			74000, 7, 8, 1, 74001, 7, 72, 1, 74002, 7, 136, 1, 74003, 7, 200, 1,
		])
		e.call("observe", f_obs2, 106)
		e.call("take_rewrites")
		# Piece +12 read with piece +1's four items -> d = +2816 (11 pieces = 44 slots back)
		e.call("observe", PackedInt64Array([
			OBS_READ, base_k + 12, 106, 4,
			74004, 7, 8, 1, 74005, 7, 72, 1, 74006, 7, 136, 1, 74007, 7, 200, 1,
		]), 106)
		var rw: PackedInt64Array = e.call("take_rewrites")
		var wipe_n := 0
		var i := 0
		while i + 5 < rw.size():
			var nb := int(rw[i + 4])
			var na := int(rw[i + 5])
			var rc := int(rw[i + 3])
			var next_i := i + 6 + (nb + na) * 2
			if nb < 0 or na < 0 or next_i > rw.size():
				break
			if rc == 0 and nb >= 3 and na == 0:
				wipe_n += 1
			i = next_i
		var hole_pieces := 0
		for p in range(1, 12):
			if _piece_count(e, base_k + p) < 4:
				hole_pieces += 1
		var tag := "loader" if is_loader else "non_loader"
		_ok(wipe_n == 0, "sink_no_4to0(%s): zero 4->0 OUT_SHIFT wipes (got %d)" % [tag, wipe_n])
		_ok(hole_pieces == 0, "sink_no_4to0(%s): zero interior hole pieces (got %d)" % [tag, hole_pieces])
		_ok(bool(e.call("ledger_ok")), "sink_no_4to0(%s): ledger_ok" % tag)


# 12. Bounded TEMP placeholder lifetime: narrow throttled lvl=5 ask, no blind delete, cleanup on resolve/retire/off.
func _test_temp_ttl_recovery_ask() -> void:
	# (a) Ask fires at >= temp_ttl, throttled thereafter, item preserved.
	var e := _new_eng()
	if not e.has_method("set_temp_ttl"):
		_ok(false, "temp_ttl: missing set_temp_ttl binding")
		return
	e.call("set_temp_ttl", 240)
	e.call("build", PackedInt64Array([3801, 256, 16, -1, END_DEAD, SH_STRAIGHT]), PackedInt64Array([
		3801, 0, PROV_TEMP | 42, 7, 1,
	]), 100)
	e.call("step_to", 339)  # age = 239 < 240
	var a_early: PackedInt64Array = e.call("take_wire_asks_leveled")
	_ok(_ask_level_for(a_early, 3801) == 0, "temp_ttl(a): no ask before TTL (age 239, got %s)" % a_early)
	_ok(int((e.call("wire_stats") as Dictionary).get("temp_tracked", 0)) == 1, "temp_ttl(a): provisional tracked")
	e.call("step_to", 340)  # age = 240 >= 240
	var a_due: PackedInt64Array = e.call("take_wire_asks_leveled")
	_ok(_ask_level_for(a_due, 3801) == 5, "temp_ttl(a): narrow lvl=5 ask at TTL (age 240, got %s)" % a_due)
	_ok(_piece_count(e, 3801) == 1, "temp_ttl(a): item NOT blindly deleted")
	e.call("step_to", 360)  # still within throttle window
	var a_throt: PackedInt64Array = e.call("take_wire_asks_leveled")
	_ok(_ask_level_for(a_throt, 3801) == 0, "temp_ttl(a): throttled within TTL window (got %s)" % a_throt)
	e.call("step_to", 580)  # 240 ticks after last ask -> re-ask once
	var a_reask: PackedInt64Array = e.call("take_wire_asks_leveled")
	_ok(_ask_level_for(a_reask, 3801) == 5, "temp_ttl(a): throttled re-ask after TTL window (got %s)" % a_reask)

	# (b) Resolving provisional UID clears tracking and stops asks.
	e.call("observe", PackedInt64Array([OBS_READ, 3801, 580, 1, 999001, 7, 0, 1]), 580)
	e.call("step_to", 900)
	var a_res: PackedInt64Array = e.call("take_wire_asks_leveled")
	_ok(_ask_level_for(a_res, 3801) == 0, "temp_ttl(b): no ask after resolution (got %s)" % a_res)
	_ok(int((e.call("wire_stats") as Dictionary).get("temp_tracked", -1)) == 0, "temp_ttl(b): tracking cleared after resolution")

	# (c) Retiring piece clears tracking and stops asks.
	var e_ret := _new_eng()
	e_ret.call("set_temp_ttl", 240)
	e_ret.call("build", PackedInt64Array([3802, 256, 16, -1, END_DEAD, SH_STRAIGHT]), PackedInt64Array([
		3802, 0, PROV_TEMP | 43, 7, 1,
	]), 100)
	e_ret.call("step_to", 120)
	e_ret.call("patch", PackedInt64Array(), PackedInt64Array([3802]), PackedInt64Array(), PackedInt64Array(), 120)
	e_ret.call("step_to", 500)
	var a_ret: PackedInt64Array = e_ret.call("take_wire_asks_leveled")
	_ok(a_ret.is_empty(), "temp_ttl(c): no ask after piece retire (got %s)" % a_ret)
	_ok(int((e_ret.call("wire_stats") as Dictionary).get("temp_tracked", -1)) == 0, "temp_ttl(c): tracking cleared after retire")

	# (d) temp_ttl=0 (off) disables tracking and asks.
	var e_off := _new_eng()
	e_off.call("set_temp_ttl", 0)
	e_off.call("build", PackedInt64Array([3803, 256, 16, -1, END_DEAD, SH_STRAIGHT]), PackedInt64Array([
		3803, 0, PROV_TEMP | 44, 7, 1,
	]), 100)
	e_off.call("step_to", 2100)
	var a_off: PackedInt64Array = e_off.call("take_wire_asks_leveled")
	_ok(a_off.is_empty(), "temp_ttl(d): off emits zero asks (got %s)" % a_off)
	_ok(int((e_off.call("wire_stats") as Dictionary).get("temp_tracked", -1)) == 0, "temp_ttl(d): off clears tracking")


	# (f) Non-PROV_TEMP provisional UID (e.g. fill_loaders bit51 only) is NOT flagged as a TEMP placeholder ask.
	var e_fl := _new_eng()
	e_fl.call("set_temp_ttl", 240)
	e_fl.call("build", PackedInt64Array([3804, 256, 16, -1, END_DEAD, SH_STRAIGHT]), PackedInt64Array([
		3804, 0, PROV_BIT | 99, 7, 1,
	]), 100)
	e_fl.call("step_to", 2100)
	var a_fl: PackedInt64Array = e_fl.call("take_wire_asks_leveled")
	_ok(a_fl.is_empty(), "temp_ttl(f): fill_loaders provisional emits zero temp_ttl asks (got %s)" % a_fl)
	_ok(int((e_fl.call("wire_stats") as Dictionary).get("temp_tracked", -1)) == 0, "temp_ttl(f): fill_loaders not tracked as TEMP")


func _side_open_holds(e: RefCounted) -> int:
	var sf: PackedInt64Array = e.call("side_info", 0)
	var n := 0
	for q in range(19, sf.size(), 4):
		if int(sf[q + 2]) < 0:
			n += 1
	return n


# 13. Expired end_hold in Wire falls back to fresh observation tick without stranding Engine or Wire open_holds.
func _test_end_hold_expired_fallback() -> void:
	const IN0 := 8101
	const IN1 := 8102
	const OUT0 := 8103
	const OUT1 := 8104
	const UNIT_SIDE := 200  # unit 100, side 0
	var mk_side := func(bus_fix: int, front_uid: int) -> RefCounted:
		var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
		e.call("set_window", 16)
		e.call("set_det_split", false)
		e.call("set_bus_fix", bus_fix)
		e.call("build", PackedInt64Array([
			IN0, 179, 8, -1, END_OBSERVED, SH_SPLITTER,
			IN1, 179, 8, -1, END_OBSERVED, SH_SPLITTER,
			OUT0, 128, 8, -1, END_DEAD, SH_SPLITTER,
			OUT1, 128, 8, -1, END_DEAD, SH_SPLITTER,
		]), PackedInt64Array([
			IN0, 0, front_uid, 7, 1,
		]), 100)
		e.call("set_junctions", PackedInt64Array([1, 100, 0, IN0, IN1, OUT0, OUT1, -1, -1, 0, 0]))
		return e

	# (a) Expired since=120 at t=200 (window=16 -> ring_min=185), f0=0 ends hold via fallback and lets item cross.
	var ea: RefCounted = mk_side.call(BUS_ROW_HOLDS, 21)
	ea.call("step_to", 110)
	ea.call("observe", PackedInt64Array([OBS_ROW, UNIT_SIDE, 110, 100, 21, 0]), 110)
	_ok(int((ea.call("wire_stats") as Dictionary).get("open_holds", -1)) == 1 and _side_open_holds(ea) == 1,
		"end_hold_fallback(a): open hold latched at t=110")
	ea.call("step_to", 200)
	_ok(_piece_count(ea, IN0) == 1 and _piece_count(ea, OUT0) + _piece_count(ea, OUT1) == 0,
		"end_hold_fallback(a): held item blocked before expired end_hold")
	ea.call("observe", PackedInt64Array([OBS_ROW, UNIT_SIDE, 200, 120, 0, 0]), 200)
	var wsa: Dictionary = ea.call("wire_stats")
	_ok(int(wsa.get("engine_holds_refused", 0)) == 1,
		"end_hold_fallback(a): Engine::end_hold strictly refused expired tick=120 (got %s)" % [wsa.get("engine_holds_refused", 0)])
	_ok(int(wsa.get("holds_end_fallback", 0)) == 1,
		"end_hold_fallback(a): Wire recovered via holds_end_fallback (got %s)" % [wsa.get("holds_end_fallback", 0)])
	_ok(int(wsa.get("open_holds", -1)) == 0 and _side_open_holds(ea) == 0,
		"end_hold_fallback(a): Wire and Engine both cleared open hold (wire=%s eng=%d)" % [wsa.get("open_holds", -1), _side_open_holds(ea)])
	ea.call("step_to", 215)
	_ok(_piece_count(ea, OUT0) + _piece_count(ea, OUT1) == 1,
		"end_hold_fallback(a): item 21 crossed out after fallback ended hold")
	_ok(bool(ea.call("ledger_ok")), "end_hold_fallback(a): ledger_ok")

	# (b) Expired since=120 at t=200 with new front f0=22 + BUS_ROW_FLOW (cancel_finite=true).
	var eb: RefCounted = mk_side.call(BUS_ROW_HOLDS | BUS_ROW_FLOW, 21)
	eb.call("step_to", 110)
	eb.call("observe", PackedInt64Array([OBS_ROW, UNIT_SIDE, 110, 100, 21, 0]), 110)
	eb.call("step_to", 200)
	eb.call("observe", PackedInt64Array([OBS_ROW, UNIT_SIDE, 200, 120, 22, 0]), 200)
	var wsb: Dictionary = eb.call("wire_stats")
	_ok(int(wsb.get("engine_holds_refused", 0)) == 1 and int(wsb.get("holds_end_fallback", 0)) == 1,
		"end_hold_fallback(b): BUS_ROW_FLOW expired end_hold refused+recovered (ref=%s fb=%s)" % [
			wsb.get("engine_holds_refused", 0), wsb.get("holds_end_fallback", 0)])
	_ok(_side_open_holds(eb) == 0 or int(wsb.get("open_holds", -1)) == _side_open_holds(eb),
		"end_hold_fallback(b): Wire/Engine open_holds stay in sync (wire=%s eng=%d)" % [wsb.get("open_holds", -1), _side_open_holds(eb)])

	# (c) In-window end_hold (t=200, since=195) succeeds directly with 0 refusals and 0 fallbacks.
	var ec: RefCounted = mk_side.call(BUS_ROW_HOLDS, 21)
	ec.call("step_to", 110)
	ec.call("observe", PackedInt64Array([OBS_ROW, UNIT_SIDE, 110, 100, 21, 0]), 110)
	ec.call("step_to", 200)
	ec.call("observe", PackedInt64Array([OBS_ROW, UNIT_SIDE, 200, 195, 0, 0]), 200)
	var wsc: Dictionary = ec.call("wire_stats")
	_ok(int(wsc.get("engine_holds_refused", 0)) == 0 and int(wsc.get("holds_end_fallback", 0)) == 0
		and int(wsc.get("open_holds", -1)) == 0 and _side_open_holds(ec) == 0,
		"end_hold_fallback(c): in-window end_hold succeeds without fallback (ws=%s eng=%d)" % [wsc, _side_open_holds(ec)])


# 14. Exact stop-go k=10785 d=+64 (xs={1}, ms={1}) packed shift latches EV_SINK(mode=0) on first read.
func _test_sink_shift_rehold_stop_go() -> void:
	const K := 10785
	var run_case := func(rehold_on: bool, piece_len: int) -> Dictionary:
		var e := _new_eng()
		if not e.has_method("set_sink_shift_rehold"):
			_ok(false, "sink_shift_rehold: missing set_sink_shift_rehold binding")
			return {}
		e.call("set_sink_shift_rehold", rehold_on)
		e.call("set_sink_shift_cap", opt_sink_shift_cap)
		e.call("set_sink_guess_new", true)
		e.call("build", PackedInt64Array([K, piece_len, 24, -1, END_SINK, SH_STRAIGHT]), PackedInt64Array([
			K, 0, 14652, 7, 1,
			K, 64, 14678, 7, 1,
			K, 128, 14703, 7, 1,
			K, 192, 14730, 7, 1,
		]), 1531)
		var r1: PackedInt64Array = e.call("observe", PackedInt64Array([
			OBS_READ, K, 1531, 4,
			14624, 7, 0, 1,
			14652, 7, 64, 1,
			14678, 7, 128, 1,
			14703, 7, 192, 1,
		]), 1531)
		var ws1: Dictionary = e.call("wire_stats")
		e.call("step_to", 1532)
		var after_1t: PackedInt64Array = e.call("piece_items", K)
		e.call("step_to", 1537)
		var r2: PackedInt64Array = e.call("observe", PackedInt64Array([
			OBS_READ, K, 1537, 4,
			14624, 7, 0, 1,
			14652, 7, 64, 1,
			14678, 7, 128, 1,
			14703, 7, 192, 1,
		]), 1537)
		var ws2: Dictionary = e.call("wire_stats")
		return {
			"r1_out": int(r1[3]) if r1.size() >= 4 else -1,
			"r2_out": int(r2[3]) if r2.size() >= 4 else -1,
			"holds_1": int(ws1.get("sink_holds", -1)),
			"holds_2": int(ws2.get("sink_holds", -1)),
			"after_1t": after_1t,
			"ledger_ok": bool(e.call("ledger_ok")),
		}

	# len=280 -> 14730 at 192+64=256 < 280 stays in piece (exact xs={14624}, ms={14730}).
	var on_280: Dictionary = run_case.call(true, 280)
	_ok(not on_280.is_empty() and int(on_280["r1_out"]) == OUT_SHIFT and int(on_280["holds_1"]) == 1,
		"sink_shift_rehold(on,280): first d=+64 read emits EV_SINK(mode=0) (got %s)" % [on_280])
	_ok(not on_280.is_empty() and int(on_280["r2_out"]) == OUT_SAME and int(on_280["holds_2"]) == 1,
		"sink_shift_rehold(on,280): latched hold stops repeat drain-and-snap loop (got %s)" % [on_280])
	var it_on: PackedInt64Array = on_280.get("after_1t", PackedInt64Array())
	_ok(it_on.size() == 16 and int(it_on[0]) == 14624 and int(it_on[3]) == 0 and int(it_on[4]) == 14652 and int(it_on[7]) == 64,
		"sink_shift_rehold(on,280): front stays held at [0,64,128,192] after 1 tick (got %s)" % [it_on])
	_ok(bool(on_280.get("ledger_ok", false)), "sink_shift_rehold(on,280): ledger_ok")

	# len=256 -> 14730 moves off piece (xs={14624}, ms={}) still latches EV_SINK(mode=0).
	var on_256: Dictionary = run_case.call(true, 256)
	_ok(not on_256.is_empty() and int(on_256["holds_1"]) == 1 and int(on_256["r2_out"]) == OUT_SAME,
		"sink_shift_rehold(on,256): latches on first read and stops loop (got %s)" % [on_256])

	# Control (off): reproduces the old unheld drain loop (sink_holds==0, 14624 drains off on t=1532).
	var off_280: Dictionary = run_case.call(false, 280)
	var it_off: PackedInt64Array = off_280.get("after_1t", PackedInt64Array())
	_ok(not off_280.is_empty() and int(off_280["holds_1"]) == 0 and int(off_280["r2_out"]) == OUT_SHIFT,
		"sink_shift_rehold(off,280): control reproduces repeating drain-and-snap loop (got %s)" % [off_280])
	_ok(it_off.size() >= 8 and int(it_off[0]) == 14652 and int(it_off[3]) == 40,
		"sink_shift_rehold(off,280): control drains 14624 and shifts 14652 to 40 (got %s)" % [it_off])



# 14. Wave 5-1: SHAPE_HIDDEN over-cap observed_gap (stream.bin 176627: len=256, spd=8, 20 items spaced 12..13).
# Note: Engine::set_items/splice_items/patch in lines_v2.cpp are owned by W5-2; use --assert-hidden-gap-engine once merged.
func _test_hidden_gap_overcap() -> void:
	const K_HID := 176627
	const K_UP := 176682
	const POS20 := [0, 12, 25, 38, 51, 63, 76, 89, 102, 114, 127, 140, 153, 165, 178, 191, 204, 216, 229, 242]

	var make_read := func(tick: int, base_uid: int) -> PackedInt64Array:
		var obs := PackedInt64Array([OBS_READ, K_HID, tick, POS20.size()])
		for i in POS20.size():
			obs.append_array(PackedInt64Array([base_uid + i, 2, int(POS20[i]), 1]))
		return obs

	var run_hid := func(hid_on: bool, with_upstream_rebuild: bool) -> Dictionary:
		var e := _new_eng()
		if not e.has_method("set_hidden_gap"):
			_ok(false, "hidden_gap: missing set_hidden_gap binding")
			return {}
		e.call("set_hidden_gap", hid_on)
		var pieces := PackedInt64Array([K_HID, 256, 8, -1, END_DEAD, SH_HIDDEN])
		var items := PackedInt64Array([
			K_HID, 0, 9001, 2, 1,
			K_HID, 64, 9002, 2, 1,
			K_HID, 128, 9003, 2, 1,
			K_HID, 192, 9004, 2, 1,
		])
		if with_upstream_rebuild:
			pieces.append_array(PackedInt64Array([K_UP, 128, 8, K_HID, END_DEAD, SH_STRAIGHT]))
			items.append_array(PackedInt64Array([K_UP, 32, 9101, 2, 1]))
		e.call("build", pieces, items, 100)
		var r1: PackedInt64Array = e.call("observe", make_read.call(100, 10001), 100)
		var p_t100: PackedInt64Array = e.call("piece_items", K_HID)
		if with_upstream_rebuild:
			# Shift upstream piece -> compose() emits EV_REBUILD touching the whole line including K_HID.
			e.call("observe", PackedInt64Array([OBS_READ, K_UP, 100, 1, 9101, 2, 48, 1]), 100)
		e.call("step_to", 120)
		var p_t120: PackedInt64Array = e.call("piece_items", K_HID)
		var p_up120: PackedInt64Array = e.call("piece_items", K_UP) if with_upstream_rebuild else PackedInt64Array()
		var back_moved := 0
		var pos0 := {}
		for i in range(0, p_t100.size(), 4):
			pos0[int(p_t100[i])] = int(p_t100[i + 3])
		for i in range(0, p_t120.size(), 4):
			var uid := int(p_t120[i])
			if pos0.has(uid) and int(p_t120[i + 3]) > int(pos0[uid]):
				back_moved += 1
		var pushed_to_up := 0
		for i in range(0, p_up120.size(), 4):
			if int(p_up120[i]) >= 10001 and int(p_up120[i]) <= 10020:
				pushed_to_up += 1
		return {
			"r1_out": int(r1[3]) if r1.size() >= 4 else -1,
			"n_t100": int(p_t100.size() / 4),
			"n_t120": int(p_t120.size() / 4),
			"back_moved": back_moved,
			"pushed_to_up": pushed_to_up,
			"ledger_ok": bool(e.call("ledger_ok")),
		}

	var e_bind := _new_eng()
	_ok(e_bind.has_method("get_hidden_gap") and bool(e_bind.call("get_hidden_gap")),
		"hidden_gap: default binding is true")
	e_bind.call("set_hidden_gap", false)
	_ok(not bool(e_bind.call("get_hidden_gap")), "hidden_gap: set_hidden_gap(false) sticks")

	var off_r: Dictionary = run_hid.call(false, false)
	_ok(not off_r.is_empty() and int(off_r["n_t100"]) == 20,
		"hidden_gap(off): over-cap read lands 20 items (got %s)" % [off_r])
	_ok(not off_r.is_empty() and int(off_r["back_moved"]) > 0,
		"hidden_gap(off): control reproduces backward motion on END_DEAD SHAPE_HIDDEN (got %s)" % [off_r])

	var on_r: Dictionary = run_hid.call(true, false)
	_ok(not on_r.is_empty() and int(on_r["r1_out"]) == OUT_WHOLE and int(on_r["n_t100"]) == 20 and bool(on_r["ledger_ok"]),
		"hidden_gap(on): over-cap read applies OUT_WHOLE with 20 items and ledger_ok (got %s)" % [on_r])

	var reb_r: Dictionary = run_hid.call(true, true)
	_ok(not reb_r.is_empty() and int(reb_r["r1_out"]) == OUT_WHOLE and bool(reb_r["ledger_ok"]),
		"hidden_gap(on,rebuild): upstream EV_REBUILD keeps ledger_ok (got %s)" % [reb_r])

	var engine_ok := (int(on_r.get("back_moved", 1)) == 0 and int(on_r.get("n_t120", 0)) == 20
			and int(reb_r.get("back_moved", 1)) == 0 and int(reb_r.get("n_t120", 0)) == 20
			and int(reb_r.get("pushed_to_up", 1)) == 0)
	if opt_assert_hidden_gap_engine:
		_ok(engine_ok, "hidden_gap(on): no backward motion on END_DEAD SHAPE_HIDDEN or after EV_REBUILD (on=%s reb=%s)" % [on_r, reb_r])
	elif not engine_ok:
		print("belt_v2_conservation_test: [PENDING-W5-2] hidden_gap END_DEAD no-backward awaits lines_v2.cpp:454,696,860,2477,2629 (on=%s reb=%s)" % [on_r, reb_r])
	else:
		_ok(true, "hidden_gap(on): no backward motion on END_DEAD SHAPE_HIDDEN or after EV_REBUILD")

	# Normal capacity SHAPE_HIDDEN (len=256, 4 items spaced 64) unaffected.
	var e_norm := _new_eng()
	e_norm.call("set_hidden_gap", true)
	e_norm.call("build", PackedInt64Array([176699, 256, 8, -1, END_DEAD, SH_HIDDEN]), PackedInt64Array([
		176699, 0, 8101, 2, 1,
		176699, 64, 8102, 2, 1,
		176699, 128, 8103, 2, 1,
		176699, 192, 8104, 2, 1,
	]), 100)
	e_norm.call("step_to", 110)
	_ok(int(e_norm.call("piece_items", 176699).size() / 4) == 4 and bool(e_norm.call("ledger_ok")),
		"hidden_gap(on): normal-capacity SHAPE_HIDDEN unaffected")



# 15c. (--belt-v2-edge-names) A full lane leading out, and a read of a belt in its middle that has every item where the engine has it,
# under the names one item back. names: the lane stands: only names change. kind: one item is of another kind: that is no name.
# loader: a loader drains the lane's end, single items and stacks: as before. moved: the lane really went on by one item between two
# reads. mixed: kinds that come round every 2 or 4 items, the lane went on by as many: all matches though they are other items.
func _test_edge_names() -> void:
	const N := 6
	var other := {}
	for on: bool in [true, false]:
		for case: String in ["names", "kind", "loader1", "loader4", "moved", "mixed2", "mixed4"]:
			var e := _new_eng()
			e.call("set_window", 64)
			e.call("set_relabel", true)
			e.call("set_edge_names", on)
			e.call("set_sink_guess_new", false)
			var stack := 4 if case == "loader4" else 1
			var period: int = {"mixed2": 2, "mixed4": 4}.get(case, 1)
			var by: int = period # items the game's lane is ahead by
			var recs := PackedInt64Array()
			var its := PackedInt64Array()
			for b in N:
				recs.append_array(PackedInt64Array([900 + b * 8, 256, 24, -1 if b == 0 else 892 + b * 8, END_SINK, SH_LOADER if case.begins_with("loader") and b == 0 else SH_STRAIGHT]))
				for q in 4:
					its.append_array(PackedInt64Array([900 + b * 8, 64 * q, 100 + b * 4 + q, 2 + (b * 4 + q) % period, stack]))
			e.call("build", recs, its, 100)
			e.call("sink", 100, 900, 0, 0, 0)
			var read := func(piece: int, tick: int) -> void:
				var o := PackedInt64Array([OBS_READ, 900 + piece * 8, tick, 4])
				for q in 4:
					var i := piece * 4 + q + by
					o.append_array(PackedInt64Array([100 + i if i < N * 4 else 500 + i, 9 if case == "kind" and q == 0 else 2 + i % period, 64 * q, stack]))
				e.call("observe", o, tick)
			read.call(2, 104)
			var tag := "edge_names=%s, %s" % ["on" if on else "off", case]
			var ids := func() -> Array:
				var all: PackedInt64Array = e.call("items")
				var u := {}
				for i in range(0, all.size(), 5):
					u[all[i]] = true
				return [int(all.size() / 5), u.size()]
			var n: Array = ids.call()
			_ok(n[0] == n[1], "%s: no name twice (%s)" % [tag, n])
			if case in ["kind", "loader1", "loader4"]:
				var got := Array(e.call("piece_items", 916))
				if on:
					other[case] = got
				else:
					_ok(other[case] == got, "%s: the same with it on or off (%s, %s)" % [tag, other[case], got])
			else:
				_ok((n[0] == N * 4) == on, "%s: %s (%s of %d items left)" % [tag, "no item goes" if on else "as before, items go", n[0], N * 4])
			# the other belts read after it, front to back: at the end every belt is as read
			for b in N:
				read.call(b, 110 + b * 6)
			n = ids.call()
			_ok(n[0] == n[1], "%s: read all over: no name twice (%s)" % [tag, n])
			if on and not case.begins_with("loader"):
				var wrong := 0
				for b in N:
					var p := Array(e.call("piece_items", 900 + b * 8))
					for q in 4:
						var i := b * 4 + q + by
						if p.size() != 16 or not p.has(100 + i if i < N * 4 else 500 + i):
							wrong += 1
				_ok(wrong == 0 and n[0] == N * 4, "%s: read all over: every name where the game has it (%d wrong, %s items)" % [tag, wrong, n[0]])
			_ok(bool(e.call("ledger_ok")), "%s: ledger kept" % tag)


# 15e. (--belt-v2-edge-names) What comes after a rename. The game's full lane leading out went on by one item, its splitter let one
# in from the belt behind; the read of the lane's last belt says so, its last name is the one the engine has in front of the
# splitter. Then a hand takes by name: one of the new names, a name of another belt, or one dated before the read. Then the
# lane is let go: the splitter goes on.
func _test_edge_names_after() -> void:
	const N := 4
	const IN0 := 8101
	const IN1 := 8102
	const OUT0 := 8103
	const OUT1 := 8104
	for case: String in ["none", "take new name", "take other belt", "take before the read"]:
		var e := _new_eng()
		e.call("set_window", 64)
		e.call("set_relabel", true)
		e.call("set_edge_names", true)
		e.call("set_sink_guess_new", false)
		var recs := PackedInt64Array()
		var its := PackedInt64Array()
		for b in N:
			recs.append_array(PackedInt64Array([900 + b * 8, 256, 24, -1 if b == 0 else 892 + b * 8, END_SINK, SH_STRAIGHT]))
			for q in 4:
				its.append_array(PackedInt64Array([900 + b * 8, 64 * q, 100 + b * 4 + q, 2, 1]))
		recs.append_array(PackedInt64Array([OUT0, 128, 24, 900 + (N - 1) * 8, END_SINK, SH_SPLITTER, OUT1, 128, 24, -1, END_DEAD, SH_SPLITTER,
			IN0, 179, 24, -1, END_SPLIT, SH_SPLITTER, IN1, 179, 24, -1, END_SPLIT, SH_SPLITTER]))
		its.append_array(PackedInt64Array([OUT0, 0, 116, 2, 1, OUT0, 64, 117, 2, 1, OUT1, 0, 201, 2, 1, OUT1, 64, 202, 2, 1,
			IN0, 0, 118, 2, 1, IN0, 64, 119, 2, 1]))
		e.call("build", recs, its, 100)
		e.call("set_junctions", PackedInt64Array([1, 100, 0, IN0, IN1, OUT0, OUT1, -1, -1, 0, 0]))
		e.call("sink", 100, 900, 0, 0, 0)
		e.call("step_to", 104)
		var count := func() -> Array:
			var all: PackedInt64Array = e.call("items")
			var u := {}
			for i in range(0, all.size(), 5):
				u[all[i]] = true
			return [int(all.size() / 5), u.size()]
		var start: int = count.call()[0]
		# the belt before the splitter in the game's state: 117 and 118 stand on it now
		e.call("observe", PackedInt64Array([OBS_READ, OUT0, 104, 2, 117, 2, 0, 1, 118, 2, 64, 1]), 104)
		var tag := "after edge_names, %s" % case
		_ok(Array(e.call("piece_items", OUT0)).slice(0, 1) == [117] and int(e.call("find_uid", 118)) == int(e.call("find_uid", 117)), "%s: the belt has the read's names" % tag)
		_ok(count.call() == [start, start], "%s: none gone, no name twice (%s of %d)" % [tag, count.call(), start])
		var gone := 0
		if case != "none":
			var uid: int = {"take new name": 118, "take other belt": 105, "take before the read": 116}[case]
			gone = 1
			e.call("step_to", 108)
			e.call("take", 102 if case == "take before the read" else 108, uid, 908 if uid == 105 else OUT0)
			_ok(count.call() == [start - 1, start - 1], "%s: one item gone, no name twice (%s of %d)" % [tag, count.call(), start])
			_ok(int(e.call("find_uid", uid)) < 0, "%s: the one taken is gone" % tag)
		# the read of the belt behind the splitter: 119 is in front now
		e.call("observe", PackedInt64Array([OBS_READ, IN0, 110, 1, 119, 2, 0, 1]), 110)
		_ok(count.call()[0] == count.call()[1], "%s: belt behind the splitter read: no name twice (%s)" % [tag, count.call()])
		e.call("sink", 112, 900, 1, -1, 0)
		e.call("step_to", 200)
		_ok(_piece_count(e, IN0) == 0, "%s: let go, the splitter goes on (%d left before it)" % [tag, _piece_count(e, IN0)])
		_ok(count.call()[0] == count.call()[1] and bool(e.call("ledger_ok")), "%s: at the end no name twice, ledger kept (%s)" % [tag, count.call()])


# 15b. (--belt-v2-creep-budget) A full lane at the edge of the loaded belts that creeps: a read 40 ticks after the last shows the
# next item in front. It goes on by that one item and stands; before, it ran free (another front item than last time) and drained.
func _test_creep_budget() -> void:
	const K0 := 3978114
	const K1 := 3978122
	const IDS := [8498, 839, 9435, 4685, 3543, 4682, 5933, 7989]

	var make_chain := func(on: bool) -> Object:
		var e := _new_eng()
		e.call("set_window", 64)
		e.call("set_creep_budget", on)
		e.call("set_sink_guess_new", false)
		e.call("set_sink_quiet_out", 7)
		e.call("set_quiet_after", 12)
		var its := PackedInt64Array()
		for i in 8:
			its.append_array(PackedInt64Array([K0 if i < 4 else K1, 13 + 64 * (i % 4), IDS[i], 2, 1]))
		e.call("build", PackedInt64Array([
			K0, 256, 16, -1, END_SINK, SH_STRAIGHT,
			K1, 256, 16, K0, END_SINK, SH_STRAIGHT,
		]), its, 100)
		return e
	# A read of K0 on `tick` with the lane moved on by `gone` items and `off` more.
	var read := func(e: Object, tick: int, gone: int, now: int) -> PackedInt64Array:
		var o := PackedInt64Array([OBS_READ, K0, tick, 4 if gone <= 4 else 8 - gone])
		for q in (4 if gone <= 4 else 8 - gone):
			o.append_array(PackedInt64Array([IDS[gone + q], 2, 13 + 64 * q, 1]))
		return e.call("observe", o, now)

	var e_bind := _new_eng()
	_ok(e_bind.has_method("get_creep_budget") and bool(e_bind.call("get_creep_budget")), "creep_budget: on by default")
	for on: bool in [true, false]:
		var e: Object = make_chain.call(on)
		read.call(e, 100, 0, 100)
		read.call(e, 101, 0, 101)
		var r: PackedInt64Array = read.call(e, 141, 1, 141)
		e.call("observe", PackedInt64Array(), 160)
		var gone := 8 - int(e.call("items").size() / 5)
		if on:
			var k0: PackedInt64Array = e.call("piece_items", K0)
			_ok(gone == 1, "creep_budget(on): one item in 40 ticks: one item goes, then the lane stands (gone %d)" % gone)
			_ok(k0.size() >= 4 and int(k0[0]) == IDS[1] and int(k0[3]) == 13, "creep_budget(on): the next item where the read has it (%s)" % [k0])
			_ok(int(r[3]) == OUT_SAME, "creep_budget(on): the read finds the lane right (%s)" % [r])
			_ok(bool(e.call("ledger_ok")), "creep_budget(on): ledger_ok")
			# The same item read again: it stays held; then a belt that runs at full speed is let go as before.
			read.call(e, 165, 1, 165)
			read.call(e, 173, 3, 173)
			var ss: PackedInt64Array = e.call("sink_state", K0)
			_ok(ss.size() >= 2 and int(ss[0]) == 1 and int(ss[1]) == -1, "creep_budget(on): two items in 8 ticks is full speed: it runs free (%s)" % [ss])
		else:
			_ok(gone >= 3, "creep_budget(off): as before, the lane runs off (gone %d)" % gone)
	# A wall (`ew`) with the same front item 8 further on, 40 ticks after the read before: that far, not free.
	for on: bool in [true, false]:
		var e: Object = make_chain.call(on)
		e.call("observe", PackedInt64Array([OBS_READ, K0, 100, 4, IDS[0], 2, 13, 1, IDS[1], 2, 77, 1, IDS[2], 2, 141, 1, IDS[3], 2, 205, 1]), 100)
		e.call("observe", PackedInt64Array([OBS_READ, K0, 101, 4, IDS[0], 2, 13, 1, IDS[1], 2, 77, 1, IDS[2], 2, 141, 1, IDS[3], 2, 205, 1]), 101)
		e.call("observe", PackedInt64Array([OBS_WALL, K0, 141, IDS[0], 5]), 141)
		e.call("observe", PackedInt64Array(), 160)
		var gone := 8 - int(e.call("items").size() / 5)
		if on:
			var k0: PackedInt64Array = e.call("piece_items", K0)
			_ok(gone == 0 and int(k0[3]) == 5, "creep_budget(on, wall): the same item 8 further on: that far (gone %d, %s)" % [gone, k0])
		else:
			_ok(gone >= 2, "creep_budget(off, wall): as before, it runs off (gone %d)" % gone)
	var saved: bool = BeltV2.creep_budget
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-creep-budget=off"]))
	_ok(not BeltV2.creep_budget, "creep_budget(flag): =off")
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-creep-budget=on"]))
	_ok(BeltV2.creep_budget, "creep_budget(flag): =on")
	BeltV2.creep_budget = saved


# 14b. A packed moving line leading out of the loaded area keeps moving when a chunk edge makes the lines again (track
# station A's packed straight: held at each rebuild till its next read, its items piled up and were rewritten).
func _test_moving_line_through_rebuild() -> void:
	const K0 := 8901
	const K1 := 8902
	const K2 := 8903
	for hold in [false, true]:
		var e := _new_eng()
		if not e.has_method("set_sink_hold_rebuild"):
			_ok(false, "rebuild_moving: missing set_sink_hold_rebuild binding")
			return
		e.call("set_sink_guess_new", false)
		e.call("set_bus_fix", 1) # (BUS_SINK_KEEP, as the client sets it)
		e.call("set_sink_hold_rebuild", hold)
		var pcs := PackedInt64Array([
			K0, 256, 8, -1, END_SINK, SH_STRAIGHT,
			K1, 256, 8, K0, END_SINK, SH_STRAIGHT,
		])
		var its := PackedInt64Array()
		for i in 8:
			its.append_array(PackedInt64Array([K0 if i < 4 else K1, 32 + 64 * (i % 4), 7001 + i, 7, 1]))
		e.call("build", pcs, its, 100)
		e.call("step_to", 102)
		var before := int(e.call("items").size() / 5)
		# (the next lane upstream comes into the square: the line is made again, K0 still its front)
		e.call("patch", PackedInt64Array([K2, 256, 8, K1, END_SINK, SH_STRAIGHT]), PackedInt64Array(), PackedInt64Array(),
			PackedInt64Array([K2]), 102)
		e.call("step_to", 126)
		var left := int(e.call("items").size() / 5)
		if hold:
			_ok(left == before, "rebuild_moving(hold=on): as before, the line stands at its end after the rebuild (%d of %d left)" % [left, before])
		else:
			_ok(before - left == 3, "rebuild_moving: 24 ticks at 8 after the rebuild, 3 of %d items went on out (%d)" % [before, before - left])
		_ok(bool(e.call("ledger_ok")), "rebuild_moving(hold=%s): ledger_ok" % hold)


# 14b2. The same when the next lane downstream comes into the square: a front no read has shown yet, then a wire update that
# reads another lane only (it held such a front at once, whatever the rebuild did).
func _test_moving_line_new_front() -> void:
	const F0 := 8911
	const K0 := 8912
	const K1 := 8913
	const OTHER := 8914
	for hold in [false, true]:
		var e := _new_eng()
		e.call("set_sink_guess_new", false)
		e.call("set_bus_fix", 1)
		e.call("set_sink_hold_rebuild", hold)
		var its := PackedInt64Array()
		for i in 8:
			its.append_array(PackedInt64Array([K0 if i < 4 else K1, 32 + 64 * (i % 4), 7101 + i, 7, 1]))
		e.call("build", PackedInt64Array([
			K0, 256, 8, -1, END_SINK, SH_STRAIGHT,
			K1, 256, 8, K0, END_SINK, SH_STRAIGHT,
			OTHER, 256, 8, -1, END_DEAD, SH_STRAIGHT,
		]), its, 100)
		e.call("step_to", 102)
		e.call("patch", PackedInt64Array([F0, 256, 8, -1, END_SINK, SH_STRAIGHT, K0, 256, 8, F0, END_SINK, SH_STRAIGHT]),
			PackedInt64Array(), PackedInt64Array(), PackedInt64Array([F0]), 102)
		e.call("observe", PackedInt64Array([0, OTHER, 103, 0]), 104)
		# (the first item is 16 past K0's end by 102, 240 from the new front's: out on tick 133, the next 8 later)
		e.call("step_to", 150)
		var left := int(e.call("items").size() / 5)
		if hold:
			_ok(left == 8, "new_front(hold=on): as before, the line stands at the new front (%d of 8 left)" % left)
		else:
			_ok(left < 8, "new_front: the line goes on out over a front no read has shown yet (%d of 8 left)" % left)
		_ok(bool(e.call("ledger_ok")), "new_front(hold=%s): ledger_ok" % hold)


# 14c. (--belt-v2-take-order) A hand's pick (take_hand) chooses its item after the tick's belt movement, as the game does.
func _test_take_order() -> void:
	const P0 := 8951
	const P1 := 8952
	const T := 101
	var mk := func(items: Array) -> Object:
		var e := _new_eng()
		var its := PackedInt64Array()
		for it: Array in items:
			its.append_array(PackedInt64Array([it[0], it[1], it[2], 7, 1]))
		e.call("build", PackedInt64Array([P0, 256, 8, -1, END_DEAD, SH_STRAIGHT, P1, 256, 8, P0, END_DEAD, SH_STRAIGHT]), its, 100)
		return e
	var uids := func(e: Object) -> Array:
		var out: Array = []
		for p in [P0, P1]:
			var have: PackedInt64Array = e.call("piece_items", p)
			for q in range(0, have.size(), 4):
				out.append(int(have[q]))
		return out
	if not _new_eng().has_method("set_take_after_walk"):
		_ok(false, "take_order: missing set_take_after_walk binding")
		return
	for late in [false, true]:
		for game in [true, false]:
			ClassDB.class_call_static("BeltLinesNative", "set_take_after_walk", game)
			# 501 rolls onto the hand's belt on the pick's own tick: 4 from the belt's end at 8 a tick
			var e: Object = mk.call([[P1, 4, 501], [P1, 150, 502]])
			if late:
				e.call("step_to", T + 6)
			e.call("take_hand", T, P0, -1, 7, 1)
			e.call("step_to", T + 6)
			_ok(uids.call(e) == ([502] if game else [501, 502]),
				"take_order(%s,late=%s): an item rolling in on the pick's tick (left %s)" % ["game" if game else "old", late, uids.call(e)])
			_ok(bool(e.call("ledger_ok")), "take_order(game=%s,late=%s): ledger_ok" % [game, late])
	ClassDB.class_call_static("BeltLinesNative", "set_take_after_walk", false)


# 14d. A pick known to within some ticks (a hand waiting at the belt) whose lane was read in between: the read has the item
# off, so the pick takes no second one, whichever of the two comes first. A read before that window, or on the pick's own
# tick, changes nothing.
func _test_take_read_window() -> void:
	const P0 := 8961
	const P1 := 8962
	const T := 104
	var run := func(within: int, gone_at: int, read_at: int, pick_first: bool) -> Array:
		var e := _new_eng()
		var its := PackedInt64Array()
		for i in 8:
			its.append_array(PackedInt64Array([P0 if i < 4 else P1, 64 * (i % 4), 601 + i, 7, 1]))
		e.call("build", PackedInt64Array([P0, 256, 8, -1, END_DEAD, SH_STRAIGHT, P1, 256, 8, P0, END_DEAD, SH_STRAIGHT]), its, 100)
		# the game: 604 taken at the end of tick `gone_at`, the four behind it walk up 8 a tick from the next
		var reads := PackedInt64Array()
		for p in [P0, P1]:
			var here := PackedInt64Array()
			var n := 0
			for i in 8:
				if i == 3 and read_at >= gone_at:
					continue
				var at := 64 * i - (mini(64, 8 * (read_at - gone_at)) if i > 3 and read_at > gone_at else 0)
				if (at < 256) == (p == P0):
					here.append_array(PackedInt64Array([601 + i, 7, at % 256, 1]))
					n += 1
			reads.append_array(PackedInt64Array([0, p, read_at, n]))
			reads.append_array(here)
		if within < 0:
			e.call("observe", reads, T + 2) # (the read alone)
		elif pick_first:
			e.call("step_to", T + 1)
			e.call("take_hand", T, P0, -1, 7, 1, within)
			e.call("observe", reads, T + 2)
		else:
			# (a hand has picked before, so the lanes' reads are kept)
			e.call("take_hand", 101, 9999, -1, 7, 1, 1)
			e.call("observe", reads, T + 2)
			e.call("take_hand", T, P0, -1, 7, 1, within)
		e.call("step_to", T + 20)
		var left: Array = []
		for p in [P0, P1]:
			var have: PackedInt64Array = e.call("piece_items", p)
			for q in range(0, have.size(), 4):
				left.append(int(have[q]))
		left.append(bool(e.call("ledger_ok")))
		return left
	var want := [601, 602, 603, 605, 606, 607, 608, true]
	for first in [true, false]:
		var how := "the pick's record first" if first else "the read first"
		_ok(run.call(1, T - 1, T - 1, first) == want, "take_read(within 1, read on T-1, %s): one item gone (%s)" % [how, run.call(1, T - 1, T - 1, first)])
		_ok(run.call(2, T - 2, T - 2, first) == want, "take_read(within 2, read on T-2, %s): one item gone (%s)" % [how, run.call(2, T - 2, T - 2, first)])
		# (605 has walked up into the first lane by that read, which names it in 604's stead there: as the read alone does)
		var alone: Array = run.call(-1, T - 2, T - 1, first)
		_ok(alone.size() == want.size() and run.call(2, T - 2, T - 1, first) == alone, "take_read(within 2, read on T-1, %s): as the read alone, one item gone (%s, alone %s)" % [how, run.call(2, T - 2, T - 1, first), alone])
		_ok(run.call(1, T, T - 2, first) == want, "take_read(within 1, read before the window, %s): the pick is taken (%s)" % [how, run.call(1, T, T - 2, first)])
		_ok(run.call(0, T, T, first) == want, "take_read(certain, read on its own tick, %s): one item gone (%s)" % [how, run.call(0, T, T, first)])
	# (the fault itself: told as certain, the same pick takes a second item)
	_ok(run.call(0, T - 1, T - 1, true).size() == want.size() - 1, "take_read(control): without the window a second item goes (%s)" % [run.call(0, T - 1, T - 1, true)])


# 15. Wave 5-1: bounded isolated ew (OBS_WALL) exit on non-loader END_SINK (ch=348: 3978114, spd=16).
func _test_ew_budget_isolated_transition() -> void:
	const K0 := 3978114
	const K1 := 3978122

	var make_chain := func(ew_on: bool, front_pos: int, win: int) -> Object:
		var e := _new_eng()
		if not e.has_method("set_ew_budget"):
			_ok(false, "ew_budget: missing set_ew_budget binding")
			return null
		e.call("set_window", win)
		e.call("set_ew_budget", ew_on)
		e.call("set_sink_guess_new", false)
		e.call("set_sink_quiet_out", 7)
		e.call("set_quiet_after", 12)
		e.call("build", PackedInt64Array([
			K0, 256, 16, -1, END_SINK, SH_STRAIGHT,
			K1, 256, 16, K0, END_SINK, SH_STRAIGHT,
		]), PackedInt64Array([
			K0, front_pos, 8498, 2, 1,
			K0, front_pos + 64, 839, 2, 1,
			K0, front_pos + 128, 9435, 2, 1,
			K0, front_pos + 192, 4685, 2, 1,
			K1, front_pos, 3543, 2, 1,
			K1, front_pos + 64, 4682, 2, 1,
			K1, front_pos + 128, 5933, 2, 1,
			K1, front_pos + 192, 7989, 2, 1,
		]), 100)
		e.call("observe", PackedInt64Array([
			OBS_READ, K0, 100, 4,
			8498, 2, front_pos, 1,
			839, 2, front_pos + 64, 1,
			9435, 2, front_pos + 128, 1,
			4685, 2, front_pos + 192, 1,
		]), 100)
		# Second standing read holds K0 at front_pos (matching ch=348 before ew arrived).
		e.call("observe", PackedInt64Array([
			OBS_READ, K0, 101, 4,
			8498, 2, front_pos, 1,
			839, 2, front_pos + 64, 1,
			9435, 2, front_pos + 128, 1,
			4685, 2, front_pos + 192, 1,
		]), 101)
		return e

	var e_bind := _new_eng()
	_ok(e_bind.has_method("get_ew_budget") and bool(e_bind.call("get_ew_budget")),
		"ew_budget: default binding is true")
	e_bind.call("set_ew_budget", false)
	_ok(not bool(e_bind.call("get_ew_budget")), "ew_budget: set_ew_budget(false) sticks")

	# Primary ch=348 regression: single ew at pos=13, spd=16, followed by 18 quiet ticks pops 1, not 4.
	var e_on: Object = make_chain.call(true, 13, 64)
	if e_on != null:
		var r_ew: PackedInt64Array = e_on.call("observe", PackedInt64Array([OBS_WALL, K0, 106, 839, 13]), 124)
		var total_on := int(e_on.call("items").size() / 5)
		var k0_on: PackedInt64Array = e_on.call("piece_items", K0)
		var ss_on: PackedInt64Array = e_on.call("sink_state", K0)
		_ok(8 - total_on == 1, "ew_budget(on,pos=13): single ew + 18 quiet ticks pops 1 (popped=%d, k0=%s, r=%s)" % [8 - total_on, k0_on, r_ew])
		_ok(k0_on.size() >= 4 and int(k0_on[0]) == 839 and int(k0_on[3]) == 13,
			"ew_budget(on,pos=13): new front 839 rests at 13 (got %s)" % [k0_on])
		_ok(ss_on.size() >= 2 and int(ss_on[1]) == 0,
			"ew_budget(on,pos=13): sink_budget exhausted to 0 (got %s)" % [ss_on])
		_ok(int(r_ew[3]) == OUT_SAME, "ew_budget(on,pos=13): exact budget gives OUT_SAME (got %s)" % [r_ew])
		_ok(bool(e_on.call("ledger_ok")), "ew_budget(on,pos=13): ledger_ok")

	# Control (ew_budget=off): reproduces unbounded mode=1 drain (>= 4 items popped in 18 quiet ticks at spd=16).
	var e_off: Object = make_chain.call(false, 13, 64)
	if e_off != null:
		e_off.call("observe", PackedInt64Array([OBS_WALL, K0, 106, 839, 13]), 124)
		var total_off := int(e_off.call("items").size() / 5)
		_ok(8 - total_off >= 4, "ew_budget(off,pos=13): control reproduces multi-item drain (popped=%d)" % [8 - total_off])

	# pos=0 boundary check (no 1-unit off-by-one shift or 2nd pop).
	var e_p0: Object = make_chain.call(true, 0, 64)
	if e_p0 != null:
		var r_p0: PackedInt64Array = e_p0.call("observe", PackedInt64Array([OBS_WALL, K0, 106, 839, 0]), 124)
		var popped_p0 := 8 - int(e_p0.call("items").size() / 5)
		var k0_p0: PackedInt64Array = e_p0.call("piece_items", K0)
		_ok(popped_p0 == 1 and k0_p0.size() >= 4 and int(k0_p0[0]) == 839 and int(k0_p0[3]) == 0 and int(r_p0[3]) == OUT_SAME,
			"ew_budget(on,pos=0): pops 1 and rests at 0 with OUT_SAME (popped=%d k0=%s r=%s)" % [popped_p0, k0_p0, r_p0])

	# Clamped rewind window (win=2 -> backdate clamped to 104): OBS_WALL clamp zeroes leftover budget so still only 1 pop.
	var e_cl: Object = make_chain.call(true, 13, 2)
	if e_cl != null:
		e_cl.call("observe", PackedInt64Array([OBS_WALL, K0, 106, 839, 13]), 124)
		var popped_cl := 8 - int(e_cl.call("items").size() / 5)
		var ss_cl: PackedInt64Array = e_cl.call("sink_state", K0)
		_ok(popped_cl == 1 and ss_cl.size() >= 2 and int(ss_cl[1]) == 0,
			"ew_budget(on,win=2): clamped backdate still pops 1 and zeroes budget (popped=%d ss=%s)" % [popped_cl, ss_cl])

	# Consecutive ew steps pop 1 each (flowing wall edge keeps stepping).
	var e_seq: Object = make_chain.call(true, 13, 64)
	if e_seq != null:
		e_seq.call("observe", PackedInt64Array([OBS_WALL, K0, 106, 839, 13]), 106)
		e_seq.call("observe", PackedInt64Array([OBS_WALL, K0, 110, 9435, 13]), 128)
		var popped_seq := 8 - int(e_seq.call("items").size() / 5)
		_ok(popped_seq == 2, "ew_budget(on,seq): two ew transitions pop 2 (got %d)" % popped_seq)

	# sl (OBS_READ) front-UID transition after an ew_budget hold opens unbounded free mode (flowing lanes do not freeze).
	var e_sl: Object = make_chain.call(true, 13, 64)
	if e_sl != null:
		e_sl.call("observe", PackedInt64Array([OBS_WALL, K0, 106, 839, 13]), 106)
		e_sl.call("observe", PackedInt64Array([OBS_READ, K0, 110, 3, 9435, 2, 13, 1, 4685, 2, 77, 1, 3543, 2, 141, 1]), 110)
		var ss_sl: PackedInt64Array = e_sl.call("sink_state", K0)
		_ok(ss_sl.size() >= 2 and int(ss_sl[0]) == 1 and int(ss_sl[1]) == -1,
			"ew_budget(on,sl): follow-up sl transition restores unbounded sink_free (got %s)" % [ss_sl])

	# Edge-flow owned lane budget must not be clobbered by OBS_WALL clamp.
	var e_ef: Object = make_chain.call(true, 13, 64)
	if e_ef != null:
		e_ef.call("sink", 101, K0, 2, 128, 500)
		e_ef.call("observe", PackedInt64Array([OBS_WALL, K0, 101, 8498, 13]), 101)
		var ss_ef: PackedInt64Array = e_ef.call("sink_state", K0)
		_ok(ss_ef.size() >= 3 and int(ss_ef[1]) == 128 and int(ss_ef[2]) == 500,
			"ew_budget(on,ef): edge-owned sink_budget is preserved (got %s)" % [ss_ef])



# 16. Wave 6-1: try_packed() rset.count(all[src].uid) must not mint duplicate temp_uid() inflating packed span count.
func _test_packed_no_dup() -> void:
	var e_bind := _new_eng()
	_ok(e_bind.has_method("get_packed_no_dup") and bool(e_bind.call("get_packed_no_dup")),
		"packed_no_dup: default binding is true")
	e_bind.call("set_packed_no_dup", false)
	_ok(not bool(e_bind.call("get_packed_no_dup")), "packed_no_dup: set_packed_no_dup(false) sticks")

	var run_tp := func(no_dup: bool) -> Dictionary:
		var e := _new_eng()
		e.call("set_packed_no_dup", no_dup)
		var pieces := PackedInt64Array([
			145641, 64, 8, -1, END_DEAD, SH_STRAIGHT,
			145642, 176, 8, 145641, END_DEAD, SH_STRAIGHT,
			145643, 256, 8, 145642, END_DEAD, SH_STRAIGHT,
			145644, 256, 8, 145643, END_DEAD, SH_STRAIGHT,
			145645, 256, 8, 145644, END_DEAD, SH_STRAIGHT,
			145646, 256, 8, 145645, END_DEAD, SH_STRAIGHT,
		])
		var items := PackedInt64Array([
			145641, 0, 70001, 2, 1,
			145642, 16, 70002, 2, 1,
			145642, 96, 70003, 2, 1,
			145643, 0, 70004, 2, 1,
			145643, 80, 70005, 2, 1,
			145643, 144, 70006, 2, 1,
			145643, 208, 70007, 2, 1,
			145644, 16, 70008, 2, 1,
			145644, 80, 70009, 2, 1,
			145644, 144, 70010, 2, 1,
			145644, 208, 70011, 2, 1,
			145645, 16, 70012, 2, 1,
			145645, 80, 70013, 2, 1,
			145645, 144, 70014, 2, 1,
			145645, 208, 70015, 2, 1,
			145646, 16, 70016, 2, 1,
		])
		e.call("build", pieces, items, 100)
		var out: PackedInt64Array = e.call("observe", PackedInt64Array([
			OBS_READ, 145642, 100, 3,
			70005, 2, 0, 1,
			70006, 2, 64, 1,
			70007, 2, 128, 1,
		]), 100)
		var ws: Dictionary = e.call("wire_stats")
		var snap: PackedInt64Array = e.call("snapshot")
		var p0_items: PackedInt64Array = e.call("piece_items", 145641)
		var p0_temp := 0
		for i in range(0, p0_items.size() - 3, 4):
			if (int(p0_items[i]) & TEMP_BIT) != 0 or (int(p0_items[i]) & PROV_BIT) != 0:
				p0_temp += 1
		var inv: PackedInt64Array = e.call("invariant_counts")
		return {
			"out": int(out[3]) if out.size() >= 4 else -1,
			"shift_packed": int(ws.get("shift_packed", 0)),
			"total": int(snap.size() / 5),
			"temps": _count_temp(e),
			"p0_temp": p0_temp,
			"ledger": bool(e.call("ledger_ok")),
			"inv": inv,
		}

	var off_r: Dictionary = run_tp.call(false)
	_ok(int(off_r["shift_packed"]) == 1 and int(off_r["total"]) == 16 and int(off_r["temps"]) == 5 and int(off_r["p0_temp"]) == 1,
		"packed_no_dup(off): control reproduces duplicate temp_uid on q=0 (got %s)" % [off_r])

	var on_r: Dictionary = run_tp.call(true)
	_ok(int(on_r["shift_packed"]) == 1 and int(on_r["total"]) == 15 and int(on_r["p0_temp"]) == 0
			and int(on_r["temps"]) == 4 and bool(on_r["ledger"]),
		"packed_no_dup(on): skips duplicate temp_uid on q=0 when src=q+k is in rset (got %s)" % [on_r])
	var on_inv: PackedInt64Array = on_r["inv"]
	_ok(on_inv.size() == 7 and on_inv[0] == 0 and on_inv[1] == 0 and on_inv[2] == 0 and on_inv[3] == 0 and on_inv[5] == 0 and on_inv[6] == 0,
		"packed_no_dup(on): structural invariants 0 (got %s)" % [on_inv])



# 17. Wave 6-1: same-line stale read P matching unread packed Q items preserves Q's count when displaced < stolen.
func _test_same_line_keep() -> void:
	var e_bind := _new_eng()
	_ok(e_bind.has_method("get_same_line_keep") and bool(e_bind.call("get_same_line_keep")),
		"same_line_keep: default binding is true")
	e_bind.call("set_same_line_keep", false)
	_ok(not bool(e_bind.call("get_same_line_keep")), "same_line_keep: set_same_line_keep(false) sticks")

	var run_slk := func(keep_on: bool, with_p_item: bool) -> Dictionary:
		var e := _new_eng()
		e.call("set_same_line_keep", keep_on)
		var pieces := PackedInt64Array([
			1086171, 256, 8, -1, END_DEAD, SH_STRAIGHT,
			1086417, 256, 8, 1086171, END_DEAD, SH_STRAIGHT,
			1086465, 256, 8, 1086417, END_DEAD, SH_STRAIGHT,
		])
		var items := PackedInt64Array([
			1086417, 0, 8101, 2, 1,
			1086417, 64, 8102, 2, 1,
			1086417, 128, 8103, 2, 1,
			1086465, 0, 8201, 2, 1,
			1086465, 64, 8202, 2, 1,
			1086465, 128, 8203, 2, 1,
			1086465, 192, 8204, 2, 1,
		])
		if with_p_item:
			items.append_array(PackedInt64Array([1086171, 128, 8001, 2, 1]))
		e.call("build", pieces, items, 100)
		var out: PackedInt64Array = e.call("observe", PackedInt64Array([
			OBS_READ, 1086171, 100, 4,
			8101, 2, 0, 1,
			8201, 2, 64, 1,
			8202, 2, 128, 1,
			8999, 2, 192, 1,
		]), 100)
		var asks: PackedInt64Array = e.call("take_wire_asks_leveled")
		var inv: PackedInt64Array = e.call("invariant_counts")
		return {
			"out": int(out[3]) if out.size() >= 4 else -1,
			"c_p": _piece_count(e, 1086171),
			"c_q1": _piece_count(e, 1086417),
			"c_q2": _piece_count(e, 1086465),
			"ask_q1": _ask_level_for(asks, 1086417),
			"ask_q2": _ask_level_for(asks, 1086465),
			"ledger": bool(e.call("ledger_ok")),
			"inv": inv,
		}

	# displaced.size() == 1 < stolen.size() == 3 (Q1 relabels 8101->8001; Q2 needs 2 preserved slots).
	var off_1: Dictionary = run_slk.call(false, true)
	_ok(int(off_1["out"]) == OUT_WHOLE and int(off_1["c_q1"]) == 3 and int(off_1["c_q2"]) == 2,
		"same_line_keep(off,disp=1): control reproduces Q2 drop 4->2 (got %s)" % [off_1])
	var on_1: Dictionary = run_slk.call(true, true)
	_ok(int(on_1["out"]) == OUT_WHOLE and int(on_1["c_p"]) == 4 and int(on_1["c_q1"]) == 3 and int(on_1["c_q2"]) == 4
			and int(on_1["ask_q2"]) == 5 and bool(on_1["ledger"]),
		"same_line_keep(on,disp=1): Q1 stays 3, Q2 stays 4 with lvl=5 ask (got %s)" % [on_1])

	# displaced.size() == 0 < stolen.size() == 3 (EV_PIECE_SET path: Q1 drops 3->2, Q2 drops 4->2 when off).
	var off_0: Dictionary = run_slk.call(false, false)
	_ok(int(off_0["out"]) == OUT_WHOLE and int(off_0["c_q1"]) == 2 and int(off_0["c_q2"]) == 2,
		"same_line_keep(off,disp=0): control reproduces Q1 3->2 and Q2 4->2 (got %s)" % [off_0])
	var on_0: Dictionary = run_slk.call(true, false)
	_ok(int(on_0["out"]) == OUT_WHOLE and int(on_0["c_p"]) == 4 and int(on_0["c_q1"]) == 3 and int(on_0["c_q2"]) == 4
			and int(on_0["ask_q1"]) == 5 and int(on_0["ask_q2"]) == 5 and bool(on_0["ledger"]),
		"same_line_keep(on,disp=0): Q1 stays 3, Q2 stays 4 with lvl=5 asks (got %s)" % [on_0])



func _ring_snap_has_uid(snap: PackedInt64Array, uid: int) -> Dictionary:
	for i in range(0, snap.size(), 5):
		if int(snap[i + 2]) == uid:
			return {"piece": int(snap[i]), "pos": int(snap[i + 1]), "kind": int(snap[i + 3]), "stack": int(snap[i + 4])}
	return {}


# 18. Wave 7-1 (Rank 1, Station W): 120-piece closed turbo ring (tot_len=30,120, 457 items, raw_d=-29,264 -> mod_d=+856).
func _test_ring_wrap_turbo_120() -> void:
	var e_bind := _new_eng()
	_ok(e_bind.has_method("get_ring_wrap") and bool(e_bind.call("get_ring_wrap")),
		"ring_wrap: default binding is true")
	e_bind.call("set_ring_wrap", false)
	_ok(not bool(e_bind.call("get_ring_wrap")), "ring_wrap: set_ring_wrap(false) sticks")

	# Downstream ring order: 618 (0,106) -> 737 (106,106) -> 736 (212,256) -> ... -> 621 -> 620 (29608,256) -> 619 (29864,256) -> 618
	# 116 straight pieces (256) + 4 curve corners (106) = 29,696 + 424 = 30,120.
	var ring_keys: Array[int] = [618, 737]
	for u in range(736, 618, -1):
		ring_keys.append(u)
	var curve_set := {618: true, 737: true, 678: true, 677: true}
	var pieces_arr: Array[int] = []
	var offsets := {}
	var cur_off := 0
	for i in ring_keys.size():
		var k: int = ring_keys[i]
		var nk: int = ring_keys[(i + ring_keys.size() - 1) % ring_keys.size()]
		var plen: int = 106 if curve_set.has(k) else 256
		var sh: int = SH_CURVE if curve_set.has(k) else SH_STRAIGHT
		offsets[k] = cur_off
		cur_off += plen
		pieces_arr.append_array([k, plen, 32, nk, END_NEXT, sh])
	_ok(ring_keys.size() == 120 and cur_off == 30120,
		"ring_wrap_turbo_120: fixture geometry 120 pieces tot_len=30120 (got n=%d len=%d)" % [ring_keys.size(), cur_off])

	var place_to_piece := func(pl: int) -> Array[int]:
		var m: int = ((pl % 30120) + 30120) % 30120
		var best_k: int = ring_keys[0]
		var best_off: int = 0
		for k in ring_keys:
			var o: int = int(offsets[k])
			if o <= m and o >= best_off:
				best_off = o
				best_k = k
		return [best_k, m - best_off]

	# 457 packed items starting at place=568 (u=735@100); item idx=455 sits at place=29,688 (u=620@80).
	var items_arr: Array[int] = []
	var uid_5562 := 5562
	for q in 457:
		var pl: int = 568 + q * GAP
		var pp: Array[int] = place_to_piece.call(pl)
		var uid: int = uid_5562 if q == 455 else (10000 + q)
		items_arr.append_array([pp[0], pp[1], uid, 151, 1])
	var pieces := PackedInt64Array(pieces_arr)
	var items := PackedInt64Array(items_arr)

	var run_ring := func(wrap_on: bool, rs_mode: int) -> Dictionary:
		var e := _new_eng()
		e.call("set_ring_wrap", wrap_on)
		if e.has_method("set_ring_shift"):
			e.call("set_ring_shift", rs_mode)
		e.call("build", pieces, items, 2853)
		# Observe uid=5562 on u=736 (off=212) at pos=212 -> target=424, raw_d = 424 - 29688 = -29264, mod_d = +856.
		var out: PackedInt64Array = e.call("observe", PackedInt64Array([
			OBS_READ, 736, 2853, 1,
			uid_5562, 151, 212, 1,
		]), 2853)
		var snap: PackedInt64Array = e.call("snapshot")
		var hit_5562: Dictionary = _ring_snap_has_uid(snap, uid_5562)
		var hit_0: Dictionary = _ring_snap_has_uid(snap, 10000)
		var pos_0: int = (int(offsets[int(hit_0["piece"])]) + int(hit_0["pos"])) if not hit_0.is_empty() else -1
		var inv: PackedInt64Array = e.call("invariant_counts")
		return {
			"out": int(out[3]) if out.size() >= 4 else -1,
			"total": int(snap.size() / 5),
			"temps": _count_temp(e),
			"hit_5562": hit_5562,
			"pos_0": pos_0,
			"ledger": bool(e.call("ledger_ok")),
			"inv": inv,
		}

	var off_r: Dictionary = run_ring.call(false, 3)
	_ok(int(off_r["out"]) == OUT_SHIFT and int(off_r["total"]) <= 10,
		"ring_wrap_turbo_120(off): control reproduces closed-ring OUT_SHIFT wipe (got %s)" % [off_r])

	for rs_mode in [3, 0]:
		var on_r: Dictionary = run_ring.call(true, rs_mode)
		var h5562: Dictionary = on_r["hit_5562"]
		_ok(int(on_r["out"]) == OUT_SHIFT and int(on_r["total"]) == 457 and int(on_r["temps"]) == 0
				and not h5562.is_empty() and int(h5562["piece"]) == 736 and int(h5562["pos"]) == 212
				and int(on_r["pos_0"]) == (568 + 856) and bool(on_r["ledger"]),
			"ring_wrap_turbo_120(on,rs=%d): 457==457, mod_d=+856, 0 temps, ledger_ok (got %s)" % [rs_mode, on_r])
		var on_inv: PackedInt64Array = on_r["inv"]
		_ok(on_inv.size() == 7 and on_inv[0] == 0 and on_inv[1] == 0 and on_inv[2] == 0 and on_inv[3] == 0 and on_inv[5] == 0 and on_inv[6] == 0,
			"ring_wrap_turbo_120(on,rs=%d): structural invariants 0 (got %s)" % [rs_mode, on_inv])



# 19. Wave 7-1 (Rank 2, Station A): 3-color closed loop front-item preservation when pos=14 shifts across seam (d=-78).
func _test_ring_wrap_station_a_front() -> void:
	# 16 straight pieces of len=256 (tot_len=4,096, 64 exact packed slots cycling copper=67, gear=149, iron=151).
	# Downstream order in Engine::build is reverse of off: 393 -> 392 -> ... -> 379 -> 378 -> 393.
	var pieces_arr: Array[int] = []
	for i in 16:
		var k: int = 378 + i
		var nk: int = 378 + ((i + 15) % 16)
		pieces_arr.append_array([k, 256, 16, nk, END_NEXT, SH_STRAIGHT])
	var colors: Array[int] = [67, 149, 151]
	var items_arr: Array[int] = []
	for q in 64:
		var pl: int = 14 + q * GAP
		var pi: int = pl / 256
		var pos: int = pl % 256
		items_arr.append_array([378 + pi, pos, 3134 + q, colors[q % 3], 1])
	var pieces := PackedInt64Array(pieces_arr)
	var items := PackedInt64Array(items_arr)

	var run_a := func(wrap_on: bool) -> Dictionary:
		var e := _new_eng()
		e.call("set_ring_wrap", wrap_on)
		if e.has_method("set_ring_shift"):
			e.call("set_ring_shift", 3)
		e.call("build", pieces, items, 1213)
		# Shift piece 378 by d=-78: uid=3134 (pos=14) moves to -64 -> wrapped to 4032 (piece 393 @ 192).
		var out: PackedInt64Array = e.call("observe", PackedInt64Array([
			OBS_READ, 378, 1213, 4,
			3135, 149, 0, 1,
			3136, 151, 64, 1,
			3137, 67, 128, 1,
			3138, 149, 192, 1,
		]), 1213)
		var snap: PackedInt64Array = e.call("snapshot")
		var inv: PackedInt64Array = e.call("invariant_counts")
		return {
			"out": int(out[3]) if out.size() >= 4 else -1,
			"total": int(snap.size() / 5),
			"temps": _count_temp(e),
			"u3134": _ring_snap_has_uid(snap, 3134),
			"u3135": _ring_snap_has_uid(snap, 3135),
			"ledger": bool(e.call("ledger_ok")),
			"inv": inv,
		}

	var off_a: Dictionary = run_a.call(false)
	_ok(int(off_a["out"]) == OUT_SHIFT and int(off_a["total"]) == 63 and (off_a["u3134"] as Dictionary).is_empty(),
		"ring_wrap_station_a(off): control reproduces uid=3134 front drop 64->63 (got %s)" % [off_a])

	var on_a: Dictionary = run_a.call(true)
	var u3134: Dictionary = on_a["u3134"]
	var u3135: Dictionary = on_a["u3135"]
	_ok(int(on_a["out"]) == OUT_SHIFT and int(on_a["total"]) == 64 and int(on_a["temps"]) == 0
			and not u3134.is_empty() and int(u3134["piece"]) == 393 and int(u3134["pos"]) == 192
			and int(u3134["kind"]) == 67 and not u3135.is_empty() and int(u3135["piece"]) == 378
			and int(u3135["pos"]) == 0 and bool(on_a["ledger"]),
		"ring_wrap_station_a(on): preserves all 64 items and wraps uid=3134 across seam to 393@192 (got %s)" % [on_a])
	var on_inv: PackedInt64Array = on_a["inv"]
	_ok(on_inv.size() == 7 and on_inv[0] == 0 and on_inv[1] == 0 and on_inv[2] == 0 and on_inv[3] == 0 and on_inv[5] == 0 and on_inv[6] == 0,
		"ring_wrap_station_a(on): structural invariants 0 (got %s)" % [on_inv])


# 20. Wave 7-1: same_line_keep skips closed loops (L.next_line == li) to prevent PROV_TEMP loop churn.
func _test_same_line_keep_skips_closed_loop() -> void:
	var e := _new_eng()
	e.call("set_same_line_keep", true)
	e.call("set_cross_piece_ask", false)
	var pieces := PackedInt64Array([
		8001, 256, 24, 8002, END_NEXT, SH_STRAIGHT,
		8002, 256, 24, 8003, END_NEXT, SH_STRAIGHT,
		8003, 256, 24, 8001, END_NEXT, SH_STRAIGHT,
	])
	var items := PackedInt64Array([
		8002, 0, 9101, 2, 1,
		8002, 64, 9102, 2, 1,
		8002, 128, 9103, 2, 1,
		8003, 0, 9201, 2, 1,
		8003, 64, 9202, 2, 1,
		8003, 128, 9203, 2, 1,
		8003, 192, 9204, 2, 1,
	])
	e.call("build", pieces, items, 100)
	var out: PackedInt64Array = e.call("observe", PackedInt64Array([
		OBS_READ, 8001, 100, 4,
		9101, 2, 0, 1,
		9201, 2, 64, 1,
		9202, 2, 128, 1,
		9999, 2, 192, 1,
	]), 100)
	var asks: PackedInt64Array = e.call("take_wire_asks_leveled")
	_ok(int(out[3]) == OUT_WHOLE and _count_temp(e) == 0 and _piece_count(e, 8002) == 2 and _piece_count(e, 8003) == 2
			and _ask_level_for(asks, 8002) < 5 and _ask_level_for(asks, 8003) < 5 and bool(e.call("ledger_ok")),
		"same_line_keep_closed_loop: 0 PROV_TEMP and no same_line_keep lvl=5 ask on closed loop (out=%s temps=%d c2=%d c3=%d ask2=%d ask3=%d)" % [
			out, _count_temp(e), _piece_count(e, 8002), _piece_count(e, 8003), _ask_level_for(asks, 8002), _ask_level_for(asks, 8003)])
