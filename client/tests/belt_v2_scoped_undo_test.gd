extends SceneTree
## Native regression test for scoped replay undo log integrity across unmasked lines:
##
##   godot --headless --audio-driver Dummy --log-file <abs> --path client -s res://tests/belt_v2_scoped_undo_test.gd
##
## Reproduces:
## 1. Unmasked line compaction + later full fallback rewind zero-filling UIDs (recB3).
## 2. EV_RELABEL under scoped_relabel where e.uids[1] lives outside the replay group:
##    must flag scope_escape and abort to whole-engine rewind instead of lb = -1 duplicating UIDs.
## 3. The rewind window's memory: a tick replayed many times kept a copy of its lines per replay, and a slot of the
##    window never gave memory back, so Zenith's grew for hours while standing in a busy base.

const NativeLibrary := preload("res://scripts/native_library.gd")
const END_DEAD := 0
const END_SINK := 1
const SH_STRAIGHT := 0

var fails := 0
var checks := 0


func _init() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_exists("BeltLinesNative"):
		print("belt_v2_scoped_undo_test: SKIP (no native library with BeltLinesNative)")
		quit(0)
		return
	_test_unmasked_save_items_no_prior_save()
	_test_unmasked_save_items_with_prior_save()
	_test_scoped_relabel_outside_escape()
	_test_replays_leave_no_copies()
	_test_large_tick_gives_back()
	print("belt_v2_scoped_undo_test: %d checks, %d failures" % [checks, fails])
	print("belt_v2_scoped_undo_test: %s" % ("PASS" if fails == 0 else "FAIL"))
	quit(1 if fails > 0 else 0)


func _ok(cond: bool, what: String) -> bool:
	checks += 1
	if not cond:
		fails += 1
		push_error("belt_v2_scoped_undo_test: " + what)
		print("FAIL: " + what)
	return cond


func _setup_engine(scoped: bool) -> RefCounted:
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	# L0 (key 100, speed 64) fed by L_feed (key 101, speed 32 -> different speed splits into feeder line,
	# same component c0), plus disconnected components L1 (key 200) and L2 (key 300).
	var pieces := PackedInt64Array([
		100, 2560, 64, -1, END_SINK, SH_STRAIGHT,
		101, 256, 32, 100, END_DEAD, SH_STRAIGHT,
		200, 2560, 64, -1, END_SINK, SH_STRAIGHT,
		300, 2560, 64, -1, END_SINK, SH_STRAIGHT,
	])
	e.call("build", pieces, PackedInt64Array(), 0)
	e.call("set_window", 500)
	e.call("set_sleep", true)
	e.call("set_scoped_replay", scoped)
	if e.has_method("set_scoped_events"):
		e.call("set_scoped_events", scoped)
	if e.has_method("set_scoped_order"):
		e.call("set_scoped_order", scoped)
	if e.has_method("set_sched_order"):
		e.call("set_sched_order", true)
	return e


func _count_zero_uids(flat: PackedInt64Array) -> int:
	var z := 0
	for i in range(0, flat.size(), 5):
		if flat[i] == 0:
			z += 1
	return z


func _run_scenario(scoped: bool, touch_at_mid: bool) -> Dictionary:
	var e: RefCounted = _setup_engine(scoped)
	# Open L0's sink so items at pos=0 drain out 1/tick, raising L0.head to 255 without compacting yet.
	e.call("sink", 1, 100, 1, 0, 0)
	for t in range(1, 256):
		e.call("put", t, 100, 0, t, 1, 1)
		e.call("step_to", t)
	# Stop L0 at 256..261. Put 10 items onto L0 at t=256 (so L0.items.size() == 265, LineSave{size=265} at 258),
	# and put item 9001 on feeder 101 at pos=80 so it transfers onto L0's back via put_back() at T_grow=258.
	e.call("set_piece_stopped", 256, 100, true)
	for i in 10:
		e.call("put", 256, 100, 1280 + i * 64, 5000 + i, 1, 1)
	e.call("put", 256, 101, 80, 9001, 1, 1)
	e.call("step_to", 256)
	e.call("step_to", 257)
	e.call("step_to", 258)
	e.call("step_to", 259)
	if touch_at_mid:
		# Scenario B: L0 has a LineSave at T_mid=260, no ItemsSave.
		e.call("set_piece_stopped", 260, 100, false)
		e.call("step_to", 260)
		e.call("set_piece_stopped", 261, 100, true)
		e.call("step_to", 261)
	else:
		# Scenario A (exact recB3): L0 is asleep/untouched at T_mid=260 -> no LineSave in u(260).
		e.call("step_to", 260)
		e.call("step_to", 261)
	# Unstop L0 and drain 5 more items so L0.head > 256 && L0.head * 2 > items.size() -> L0 compacts (head=0, size~=11).
	e.call("set_piece_stopped", 262, 100, false)
	for t in range(262, 267):
		e.call("put", t, 100, 0, 1000 + t, 1, 1)
		e.call("step_to", t)
	e.call("step_to", 272)

	# Scoped replay on component L1 (piece 200) starting at 257 (before T_grow=258),
	# with an event at T_mid=260 hinted to piece 200 (L1) that takes uid=9001 on unmasked L0 (piece 100).
	var batch1 := PackedInt64Array([
		4, 257, 200, 100, 8001, 1, 1, 0,
		6, 260, 200, 0, 9001, 0, 0, 0,
	])
	e.call("schedule_async", batch1, PackedInt64Array(), false)

	if touch_at_mid:
		# Hit L0 a second time from component L2 (piece 300) at T_mid=260 to exercise repeated partial replays.
		var batch2 := PackedInt64Array([
			4, 257, 300, 100, 8002, 1, 1, 0,
			6, 260, 300, 0, 5005, 0, 0, 0,
		])
		e.call("schedule_async", batch2, PackedInt64Array(), false)

	var items: PackedInt64Array = e.call("items")
	var st: Dictionary = e.call("stats")
	return {
		"zeros": _count_zero_uids(items),
		"items": items,
		"hash": int(e.call("state_hash")),
		"ledger_ok": bool(e.call("ledger_ok")),
		"blocks_ok": bool(e.call("check_blocks")),
		"scoped_replays": int(st.get("scoped_replays", 0)),
		"scoped_fallbacks": int(st.get("scoped_fallbacks", 0)),
	}


func _test_unmasked_save_items_no_prior_save() -> void:
	var ref: Dictionary = _run_scenario(false, false)
	var got: Dictionary = _run_scenario(true, false)
	_ok(int(got["scoped_replays"]) >= 1, "no_prior_save: scoped replay ran (%d)" % int(got["scoped_replays"]))
	_ok(int(got["scoped_fallbacks"]) >= 1, "no_prior_save: scoped fallback ran (%d)" % int(got["scoped_fallbacks"]))
	_ok(int(got["zeros"]) == 0, "no_prior_save: zero uid==0 items (got %d zeros)" % int(got["zeros"]))
	_ok(bool(got["ledger_ok"]), "no_prior_save: ledger_ok")
	_ok(bool(got["blocks_ok"]), "no_prior_save: check_blocks")
	_ok(int(got["hash"]) == int(ref["hash"]), "no_prior_save: state_hash matches un-scoped reference (%d vs %d)" % [int(got["hash"]), int(ref["hash"])])
	_ok(got["items"] == ref["items"], "no_prior_save: items match un-scoped reference (got %d vs %d)" % [
		(got["items"] as PackedInt64Array).size(), (ref["items"] as PackedInt64Array).size()])


func _test_unmasked_save_items_with_prior_save() -> void:
	var ref: Dictionary = _run_scenario(false, true)
	var got: Dictionary = _run_scenario(true, true)
	_ok(int(got["scoped_replays"]) >= 1, "with_prior_save: scoped replay ran (%d)" % int(got["scoped_replays"]))
	_ok(int(got["scoped_fallbacks"]) >= 1, "with_prior_save: scoped fallback ran (%d)" % int(got["scoped_fallbacks"]))
	_ok(int(got["zeros"]) == 0, "with_prior_save: zero uid==0 items (got %d zeros)" % int(got["zeros"]))
	_ok(bool(got["ledger_ok"]), "with_prior_save: ledger_ok")
	_ok(bool(got["blocks_ok"]), "with_prior_save: check_blocks")
	_ok(int(got["hash"]) == int(ref["hash"]), "with_prior_save: state_hash matches un-scoped reference (%d vs %d)" % [int(got["hash"]), int(ref["hash"])])
	_ok(got["items"] == ref["items"], "with_prior_save: items match un-scoped reference (got %d vs %d)" % [
		(got["items"] as PackedInt64Array).size(), (ref["items"] as PackedInt64Array).size()])


func _run_relabel_escape_scenario(scoped: bool) -> Dictionary:
	var e: RefCounted = _setup_engine(scoped)
	e.call("set_scoped_relabel", true)
	e.call("put", 5, 200, 64, 7001, 1, 1)
	e.call("step_to", 11)
	# Relabel 7001 -> 7002 on L1 at tick 11 (queued in events_[11] with hit1 == -1).
	e.call("relabel", 7001, 7002)
	e.call("take", 12, 7002, 200)
	e.call("put", 13, 100, 64, 7002, 1, 1)
	e.call("step_to", 14)
	# Trigger scoped replay on L1 from tick 8: at tick 11 EV_RELABEL(7001 -> 7002) finds 7002 live on unmasked L0!
	var batch := PackedInt64Array([
		4, 8, 200, 128, 7003, 1, 1, 0,
	])
	e.call("schedule_async", batch, PackedInt64Array(), false)
	var inv: PackedInt64Array = e.call("invariant_counts")
	var st: Dictionary = e.call("stats")
	return {
		"inv": inv,
		"items": e.call("items"),
		"hash": int(e.call("state_hash")),
		"scoped_fallbacks": int(st.get("scoped_fallbacks", 0)),
	}


func _test_scoped_relabel_outside_escape() -> void:
	var ref: Dictionary = _run_relabel_escape_scenario(false)
	var got: Dictionary = _run_relabel_escape_scenario(true)
	var inv: PackedInt64Array = got["inv"]
	_ok(inv == PackedInt64Array([0, 0, 0, 0, 0, 0, 0]),
		"scoped_relabel_outside_escape: zero invariant violations (got %s)" % inv)
	_ok(int(got["scoped_fallbacks"]) >= 1,
		"scoped_relabel_outside_escape: triggered scoped fallback (%d)" % int(got["scoped_fallbacks"]))
	_ok(int(got["hash"]) == int(ref["hash"]),
		"scoped_relabel_outside_escape: hash matches un-scoped reference (%d vs %d)" % [int(got["hash"]), int(ref["hash"])])
	_ok(got["items"] == ref["items"],
		"scoped_relabel_outside_escape: items match un-scoped reference")


# One line of 200 standing items (a second one far away, so replays are scoped), the window 32 ticks as in the game.
func _setup_long_line(scoped: bool) -> RefCounted:
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	var snap := PackedInt64Array()
	for i in 200:
		snap.append_array([100, 64 * i, 1000 + i, 1, 1])
	e.call("build", PackedInt64Array([
		100, 64 * 1000, 8, -1, END_DEAD, SH_STRAIGHT,
		200, 2560, 8, -1, END_DEAD, SH_STRAIGHT,
	]), snap, 0)
	e.call("set_window", 32)
	e.call("set_sleep", true)
	e.call("set_scoped_replay", scoped)
	e.call("set_scoped_events", scoped)
	e.call("set_scoped_order", scoped)
	e.call("set_sched_order", true)
	return e


func _undo_bytes(e: RefCounted) -> int:
	return int((e.call("stats") as Dictionary).get("undo_bytes", -1))


# Per tick one item put (its line's items saved) and five puts told 20 ticks late, each of which replays those ticks.
func _run_many_replays(scoped: bool) -> Dictionary:
	var e: RefCounted = _setup_long_line(scoped)
	var n := 0
	for t in range(1, 101):
		e.call("put", t, 100, 64 * (300 + t), 5000 + t, 1, 1)
		e.call("step_to", t)
		if t > 32:
			for k in 5:
				n += 1
				e.call("schedule_async", PackedInt64Array([4, t - 20, 100, 64 * (420 + n), 9000 + n, 1, 1, 0]), PackedInt64Array(), false)
				e.call("stats") # (waits for the engine's thread: a replay each)
	return {
		"bytes": _undo_bytes(e),
		"replays": int((e.call("stats") as Dictionary).get("scoped_replays", 0)),
		"hash": int(e.call("state_hash")),
		"items": e.call("items"),
	}


func _test_replays_leave_no_copies() -> void:
	var ref: Dictionary = _run_many_replays(false)
	var got: Dictionary = _run_many_replays(true)
	print("belt_v2_scoped_undo_test: window's records %d KB with whole replays, %d KB with %d scoped ones" % [
		int(ref["bytes"]) / 1024, int(got["bytes"]) / 1024, int(got["replays"])])
	_ok(int(got["replays"]) >= 300, "replays_leave_no_copies: scoped replays ran (%d)" % int(got["replays"]))
	_ok(int(ref["bytes"]) > 0, "replays_leave_no_copies: undo_bytes is reported")
	_ok(int(got["bytes"]) <= int(ref["bytes"]) * 4,
		"replays_leave_no_copies: scoped replays hold at most four times what whole ones do (%d vs %d bytes)" % [int(got["bytes"]), int(ref["bytes"])])
	_ok(int(got["hash"]) == int(ref["hash"]) and got["items"] == ref["items"], "replays_leave_no_copies: the same belts as with whole replays")


# A tick with 400 puts on one line saves it 400 times over; two windows of quiet ticks later that memory is free.
func _test_large_tick_gives_back() -> void:
	var e: RefCounted = _setup_long_line(true)
	e.call("step_to", 40)
	for i in 400:
		e.call("put", 41, 100, 64 * (300 + i), 5000 + i, 1, 1)
	e.call("step_to", 41)
	var large := _undo_bytes(e)
	e.call("step_to", 41 + 32 * 2)
	var after := _undo_bytes(e)
	print("belt_v2_scoped_undo_test: a large tick held %d KB, two windows later %d KB" % [large / 1024, after / 1024])
	_ok(large > 2 * 1024 * 1024, "large_tick_gives_back: the tick was large (%d bytes)" % large)
	_ok(after < large / 8, "large_tick_gives_back: its memory is given back (%d of %d bytes)" % [after, large])
