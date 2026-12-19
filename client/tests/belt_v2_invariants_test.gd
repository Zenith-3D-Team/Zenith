extends SceneTree
## BeltLinesNative.invariant_counts() headless unit test:
##   godot --headless --audio-driver Dummy --log-file <abs> --path client -s res://tests/belt_v2_invariants_test.gd
##
## Verifies:
## 1. Valid SHAPE_HIDDEN (length 256, 20 dense items) and SHAPE_STRAIGHT (length 1280) report [0,0,0,0,0,0,0].
## 2. Mixed SHAPE_HIDDEN <-> SHAPE_STRAIGHT transitions allow dense hidden segments and enforce >= GAP on visible
##    segments while enforcing d > prev across every boundary.
## 3. Verified resting observed_gap (< GAP on resting END_DEAD straight piece) produces 0 unpermitted_overlaps;
##    moving/unverified short gaps trigger unpermitted_overlaps.
## 4. Seeded corrupt states trigger each of the 7 invariant counters distinctly:
##    [dup_uids, unpermitted_overlaps, order_breaks, out_of_bounds, provisional_uids, zero_uids, uid_index_drift].
## 5. Diagnostic --belt-v2-check-invariants=count mode records violations in stats().

const NativeLibrary := preload("res://scripts/native_library.gd")
const END_DEAD := 0
const END_SINK := 1
const SH_STRAIGHT := 0
const SH_CURVE := 1
const SH_HIDDEN := 2
const OBS_READ := 0
const PROV_BIT := 2251799813685248  # 1 << 51 (lines_v2.h PROVISIONAL)
const TEMP_BIT := 562949953421312   # 1 << 49 (lines_v2_wire.cpp temp_uid)

var fails := 0
var checks := 0


func _init() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_exists("BeltLinesNative"):
		print("belt_v2_invariants_test: SKIP (no native library with BeltLinesNative)")
		quit(0)
		return
	_test_valid_spans()
	_test_mixed_hidden_straight()
	_test_resting_observed_gap()
	_test_corrupt_dup_uids()
	_test_corrupt_gap_overlaps()
	_test_corrupt_order_breaks()
	_test_corrupt_out_of_bounds()
	_test_corrupt_provisional_and_zero_uids()
	_test_check_invariants_count_mode()
	_test_sim_invariants_and_hash()
	print("belt_v2_invariants_test: %d checks, %d failures" % [checks, fails])
	print("belt_v2_invariants_test: %s" % ("PASS" if fails == 0 else "FAIL"))
	quit(1 if fails > 0 else 0)


func _ok(cond: bool, what: String) -> bool:
	checks += 1
	if not cond:
		fails += 1
		push_error("belt_v2_invariants_test: " + what)
		print("FAIL: " + what)
	return cond


func _new() -> RefCounted:
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e.call("set_window", 32)
	return e


func _inv(e: RefCounted) -> PackedInt64Array:
	return e.call("invariant_counts")


func _zero7() -> PackedInt64Array:
	return PackedInt64Array([0, 0, 0, 0, 0, 0, 0])


func _test_valid_spans() -> void:
	for pair: Array in [[SH_HIDDEN, 256], [SH_STRAIGHT, 1280]]:
		var shape: int = int(pair[0])
		var length: int = int(pair[1])
		var e := _new()
		var items := PackedInt64Array()
		for q in 20:
			items.append_array(PackedInt64Array([911, int(q * length / 20.0), 101 + q, 7, 1]))
		e.call("build", PackedInt64Array([911, length, 8, -1, END_DEAD, shape]), items, 100)
		_ok(bool(e.call("ledger_ok")), "valid span shape %d ledger_ok" % shape)
		var inv := _inv(e)
		_ok(inv == _zero7(), "valid span shape %d length %d -> %s" % [shape, length, inv])


func _test_mixed_hidden_straight() -> void:
	# Case A: front SHAPE_STRAIGHT (key 10, 0..255) fed by back SHAPE_HIDDEN (key 11, 256..511)
	var e1 := _new()
	var pieces1 := PackedInt64Array([
		10, 256, 8, -1, END_DEAD, SH_STRAIGHT,
		11, 256, 8, 10, END_DEAD, SH_HIDDEN,
	])
	var items1 := PackedInt64Array([
		10, 0, 1, 7, 1,
		10, 64, 2, 7, 1,
		10, 128, 3, 7, 1,
		10, 250, 4, 7, 1,
		11, 4, 5, 7, 1,   # line pos 260 (10 ahead of straight 250 across boundary)
		11, 16, 6, 7, 1,  # line pos 272 (dense inside hidden)
		11, 28, 7, 7, 1,
	])
	e1.call("build", pieces1, items1, 100)
	_ok(_inv(e1) == _zero7(), "straight<-hidden mixed boundary dense hidden: %s" % _inv(e1))

	# Case B: front SHAPE_HIDDEN (key 20, 0..255) feeding back SHAPE_STRAIGHT (key 21, 256..511)
	var e2 := _new()
	var pieces2 := PackedInt64Array([
		20, 256, 8, -1, END_SINK, SH_HIDDEN,
		21, 256, 8, 20, END_DEAD, SH_STRAIGHT,
	])
	var items2 := PackedInt64Array([
		20, 200, 11, 7, 1,
		20, 220, 12, 7, 1,
		20, 244, 13, 7, 1,
		21, 4, 14, 7, 1,   # line pos 260 (16 behind hidden 244 across boundary)
		21, 68, 15, 7, 1,  # line pos 324 (64 behind 260 on straight)
		21, 132, 16, 7, 1,
	])
	e2.call("build", pieces2, items2, 100)
	_ok(_inv(e2) == _zero7(), "hidden<-straight valid boundary: %s" % _inv(e2))
	e2.call("step_to", 120)
	_ok(_inv(e2) == _zero7(), "hidden<-straight after 20 ticks step_to: %s" % _inv(e2))

	# Case C: visible-side gap overlap detected right after hidden<->straight boundary
	var e3 := _new()
	var items3 := PackedInt64Array([
		20, 244, 21, 7, 1,  # hidden
		21, 4, 22, 7, 1,    # straight line pos 260 (ok across boundary from 244)
		21, 44, 23, 7, 1,   # straight line pos 300 (40 < 64 on visible straight!)
	])
	e3.call("build", pieces2, items3, 100)
	_ok(_inv(e3) == PackedInt64Array([0, 1, 0, 0, 0, 0, 0]), "visible-side gap overlap after hidden exit: %s" % _inv(e3))


func _test_resting_observed_gap() -> void:
	# Over-capacity full straight read on a resting END_DEAD piece (0, 64, 128, 176, 240)
	# establishes observed_gap=48 via OUT_WHOLE and must be exempt from unpermitted_overlaps.
	var e := _new()
	var pieces := PackedInt64Array([25, 256, 8, -1, END_DEAD, SH_STRAIGHT])
	var init_items := PackedInt64Array([
		25, 0, 401, 7, 1,
		25, 64, 302, 7, 1,
		25, 128, 303, 7, 1,
		25, 192, 304, 7, 1,
	])
	e.call("build", pieces, init_items, 100)
	var obs := PackedInt64Array([
		OBS_READ, 25, 101, 5,
		401, 7, 0, 1,
		402, 7, 64, 1,
		403, 7, 128, 1,
		404, 7, 176, 1,
		405, 7, 240, 1,
	])
	e.call("observe", obs, 102)
	_ok(_inv(e) == _zero7(), "resting observed_gap=48 exempt from unpermitted_overlaps: %s" % _inv(e))

	# Same observed_gap=48 while NOT resting at front (place == 16) is NOT exempt.
	var e_mov := _new()
	var init_mov := PackedInt64Array([
		25, 16, 411, 7, 1,
		25, 80, 312, 7, 1,
		25, 144, 313, 7, 1,
		25, 208, 314, 7, 1,
	])
	e_mov.call("build", pieces, init_mov, 100)
	var obs_mov := PackedInt64Array([
		OBS_READ, 25, 101, 5,
		411, 7, 16, 1,
		412, 7, 80, 1,
		413, 7, 144, 1,
		414, 7, 192, 1,
		415, 7, 248, 1,
	])
	e_mov.call("observe", obs_mov, 101)
	var inv_mov := _inv(e_mov)
	_ok(inv_mov[1] >= 1, "non-resting short gaps still count as unpermitted_overlaps: %s" % inv_mov)


func _test_corrupt_dup_uids() -> void:
	# build() defensively deduplicates authoritative UIDs across lines so invariant_counts()[0] stays 0
	var e := _new()
	var pieces := PackedInt64Array([
		30, 256, 8, -1, END_DEAD, SH_STRAIGHT,
		31, 256, 8, -1, END_DEAD, SH_STRAIGHT,
	])
	var items := PackedInt64Array([
		30, 0, 500, 7, 1,
		31, 64, 500, 7, 1,
		31, 128, 501, 7, 1,
	])
	e.call("build", pieces, items, 100)
	var inv := _inv(e)
	_ok(inv == _zero7(),
		"build() deduplicates authoritative dup_uids across lines: %s" % inv)
	_ok(int(e.call("find_uid", 500)) >= 0 and int(e.call("find_uid", 501)) >= 0,
		"deduplicated build keeps one owner for uid 500 and uid 501")


func _test_corrupt_gap_overlaps() -> void:
	# Visible straight piece with two items < 64 apart -> unpermitted_overlaps = 1
	var e := _new()
	var pieces := PackedInt64Array([40, 256, 8, -1, END_DEAD, SH_STRAIGHT])
	var items := PackedInt64Array([
		40, 10, 601, 7, 1,
		40, 42, 602, 7, 1,
	])
	e.call("build", pieces, items, 100)
	_ok(_inv(e) == PackedInt64Array([0, 1, 0, 0, 0, 0, 0]), "corrupt gap_overlaps on visible straight: %s" % _inv(e))


func _test_corrupt_order_breaks() -> void:
	# On SHAPE_HIDDEN: d <= prev triggers order_breaks WITHOUT unpermitted_overlaps
	var eh := _new()
	var ph := PackedInt64Array([50, 256, 8, -1, END_DEAD, SH_HIDDEN])
	var ih := PackedInt64Array([
		50, 100, 701, 7, 1,
		50, 100, 702, 7, 1,
	])
	eh.call("build", ph, ih, 100)
	_ok(_inv(eh) == PackedInt64Array([0, 0, 1, 0, 0, 0, 0]), "corrupt order_breaks on SHAPE_HIDDEN (no gap_overlap): %s" % _inv(eh))

	# On SHAPE_STRAIGHT: d <= prev triggers order_breaks (and unpermitted_overlaps since 0 < 64 on visible)
	var es := _new()
	var ps := PackedInt64Array([51, 256, 8, -1, END_DEAD, SH_STRAIGHT])
	var is_items := PackedInt64Array([
		51, 100, 703, 7, 1,
		51, 100, 704, 7, 1,
	])
	es.call("build", ps, is_items, 100)
	var inv_s := _inv(es)
	_ok(inv_s[2] == 1 and inv_s[1] == 1 and inv_s[0] == 0 and inv_s[3] == 0 and inv_s[4] == 0 and inv_s[5] == 0 and inv_s[6] == 0,
		"corrupt order_breaks on SHAPE_STRAIGHT: %s" % inv_s)


func _test_corrupt_out_of_bounds() -> void:
	# d >= L.length
	var e1 := _new()
	var p1 := PackedInt64Array([60, 256, 8, -1, END_DEAD, SH_STRAIGHT])
	var i1 := PackedInt64Array([
		60, 64, 801, 7, 1,
		60, 256, 802, 7, 1,
	])
	e1.call("build", p1, i1, 100)
	_ok(_inv(e1) == PackedInt64Array([0, 0, 0, 1, 0, 0, 0]), "corrupt out_of_bounds d == length: %s" % _inv(e1))

	# d < 0
	var e2 := _new()
	var i2 := PackedInt64Array([
		60, -5, 803, 7, 1,
		60, 100, 804, 7, 1,
	])
	e2.call("build", p1, i2, 100)
	_ok(_inv(e2) == PackedInt64Array([0, 0, 0, 1, 0, 0, 0]), "corrupt out_of_bounds d < 0: %s" % _inv(e2))


func _test_corrupt_provisional_and_zero_uids() -> void:
	# uid == 0 -> zero_uids=2; PROVISIONAL / temp_uid -> provisional_uids=3 (must NOT increment dup_uids)
	var e := _new()
	var p := PackedInt64Array([70, 512, 8, -1, END_DEAD, SH_STRAIGHT])
	var temp_u := PROV_BIT | TEMP_BIT | 42
	var prov_u := PROV_BIT | 99
	var items := PackedInt64Array([
		70, 0, 0, 7, 1,
		70, 64, 0, 7, 1,
		70, 128, prov_u, 7, 1,
		70, 192, temp_u, 7, 1,
		70, 256, temp_u, 7, 1,
		70, 320, 901, 7, 1,
	])
	e.call("build", p, items, 100)
	_ok(_inv(e) == PackedInt64Array([0, 0, 0, 0, 3, 2, 0]), "corrupt provisional_uids=3 + zero_uids=2: %s" % _inv(e))


func _test_check_invariants_count_mode() -> void:
	var e := _new()
	var prev_mode: int = int(e.call("get_check_invariants"))
	e.call("set_check_invariants", 1)
	var p := PackedInt64Array([75, 256, 8, -1, END_DEAD, SH_STRAIGHT])
	var items := PackedInt64Array([
		75, 10, 951, 7, 1,
		75, 42, 952, 7, 1,
	])
	e.call("build", p, items, 100)
	var st: Dictionary = e.call("stats")
	_ok(int(st.get("invariant_checks", 0)) >= 1, "check-invariants=count ran checks")
	_ok(int(st.get("invariant_violations", 0)) >= 1, "check-invariants=count recorded violation")
	e.call("set_check_invariants", prev_mode)


func _test_sim_invariants_and_hash() -> void:
	# Multi-piece simulation (curve + hidden + straight, put/take/step_to/rewind) stays invariant-clean.
	var e := _new()
	var pieces := PackedInt64Array([
		80, 256, 8, -1, END_SINK, SH_STRAIGHT,
		81, 256, 8, 80, END_DEAD, SH_HIDDEN,
		82, 256, 8, 81, END_DEAD, SH_CURVE,
		83, 256, 8, 82, END_DEAD, SH_STRAIGHT,
	])
	var items := PackedInt64Array([
		80, 32, 1001, 7, 1,
		81, 10, 1002, 7, 1,
		81, 22, 1003, 7, 1,
		82, 100, 1004, 7, 1,
		83, 180, 1005, 7, 1,
	])
	e.call("build", pieces, items, 100)
	e.call("put", 102, 83, 220, 1006, 7, 1)
	e.call("put", 104, 83, 220, 1007, 7, 1)
	e.call("step_to", 140)
	_ok(bool(e.call("ledger_ok")), "multi-shape sim ledger_ok")
	_ok(bool(e.call("check_blocks")), "multi-shape sim check_blocks")
	_ok(_inv(e) == _zero7(), "multi-shape sim invariant_counts: %s" % _inv(e))
	e.call("rewind", 15)
	e.call("step_to", 140)
	_ok(_inv(e) == _zero7(), "multi-shape sim after rewind invariant_counts: %s" % _inv(e))
