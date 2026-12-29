extends SceneTree
## Belt v2 stage 2, track B: the wire's junction evidence (lines_v2_wire.cpp, M2-PLAN.md section 4), headless, on the
## native engine directly (BeltLinesNative: build / observe / wire_stats / take_calls_log):
##
##   godot --headless --audio-driver Dummy --path client -s res://tests/belt_v2_wire_m2_test.gd
##
## 1. Relabel: equal places, kinds and stacks with other ids: the engine's items take the read's ids (a swap too), nothing
##    moves (outcome RELABEL, 0 events that move, ledger intact); another kind is not a relabel.
## 2. A hint (`sx`) with an item on the output the engine has it on the other side of: one fate call for that item, for
##    the output the hint says (SEEN_OUT), none for one it agrees with.
## 3. A hint's AT_FRONT for an item the engine already crossed: a hold on that input from the crossing's tick to the hint's.
## 4. Rows: a front -> an open hold; the same front again -> nothing; another front or 0 -> end_hold at `since`.
## 5. `sh`: the last read of the input is replayed as a read at the sh's tick, then an open hold.
## 6. An item the engine crossed into an output lately that the read lacks (ABSENT_OUT): a hold on the input it came from
##    (a send-back); with the engine's junction rules absent (this build until track A's) the fall-back is a take at the
##    output and a put at the input's front: the item is still on the engine, `teleports` counted, the ledger holds.
## 7. Switches: hints off -> nothing; relabel off -> M1's compare; no junction table -> M1's compare.
## 8. The sink quiet by kind: a lane leading out is held after sink_quiet_out ticks, a loader's front after sink_quiet.
## 9. (track round) A shift on a ring: run (default) moves the run round the read's items, not the far items behind them
##    to the ring's cut; tail (before) moves those too; both (the default) also moves the packed items ahead of the read
##    with a shift towards the front (run leaves them, and they hold the moved ones back the next tick).
## 10. (bus round 18, --belt-v2-shift-front) a read naming a standing packed line's middle items further back: off moves the
##    whole run back (the front piece's lead leaves the line's end, room opens there); fill keeps the items ahead of the
##    read's where they stand and fills the room with provisional items; keep leaves it open.
## 11. (bus round 20, --belt-v2-row-fates) a standing row whose front changed while the hold goes on (hold-keep-any): off
##    gives no calls; on makes the items ahead of the new front fates at the row's tick; since back-dates them.
## Skips (exit 0) without the native library. Exit 1 at the end on any failure.

const NativeLibrary := preload("res://scripts/native_library.gd")

# BeltLinesNative's constants (lines_v2_wire.h)
const OBS_READ := 0
const OBS_WALL := 1
const OBS_HINT := 3
const OBS_ROW := 4
const OBS_HELD := 5
const OBS_CHECK_EX := 7
const OUT_SAME := 0
const OUT_PORT := 1
const OUT_SHIFT := 2
const OUT_WHOLE := 3
const OUT_DIFFER := 6
const OUT_FATE := 7
const OUT_HOLD := 8
const OUT_RELABEL := 9
const OUT_BACK := 10
const CALL_FATE := 0
const CALL_HOLD := 1
const CALL_END_HOLD := 2
const OPEN := 9223372036854775807
const END_DEAD := 0
const END_SINK := 1
const END_OBSERVED := 2
const END_NEXT := 3
const BeltV2 := preload("res://scripts/world/belt_v2_adapter.gd")
const END_SPLIT := 4
const END_SIDE := 5
const SHAPE_STRAIGHT := 0
const SHAPE_SPLITTER := 3
const SHAPE_LOADER := 4

# one splitter side: unit 100 side 0 -> keys in0 801, in1 803, out0 805, out1 807
const IN0 := 801
const IN1 := 803
const OUT0 := 805
const OUT1 := 807
const UNIT_SIDE := 100 * 2 + 0

var fails := 0
var checks := 0


func _init() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_exists("BeltLinesNative"):
		print("belt_v2_wire_m2_test: SKIP (no native library with BeltLinesNative)")
		quit(0)
		return
	if not ClassDB.class_exists("BeltLinesNative") or not ClassDB.instantiate("BeltLinesNative").has_method("set_junctions"):
		print("belt_v2_wire_m2_test: SKIP (library without set_junctions: rebuild belt_sim)")
		quit(0)
		return
	_relabel()
	_crossed_rebuild()
	_hint_fate()
	_hint_pair_direction()
	_hint_front()
	_rows()
	_hold_end_all()
	_fate_past_hold()
	_rekind_shift()
	_shift_front()
	_standing_science_queue(false)
	_standing_science_queue(true)
	_row_fates()
	_row_with_hint()
	_row_told_again()
	_wall_rename()
	_read_slip()
	_read_slip_real()
	_shift_room()
	_stand_fill()
	_stand_fill_not()
	_names_leave()
	_shift_far()
	_shift_touch()
	_ring_far()
	_ring_far_run()
	_creep_rule()
	_row_holds()
	_row_mid()
	_row_since_max()
	_sh()
	_absent_out()
	_switches()
	_sink_quiet()
	_ring_shift()
	_ring_shift_ahead()
	_new_backdate()
	_scoped_replay()
	_scoped_future_item()
	_row_flow()
	_shift_packed()
	_packed_quiet()
	_no_stack()
	_phase2_3_guards()
	_sink_ext_hold_and_splitter_bank()
	print("belt_v2_wire_m2_test: %d checks, %d failures" % [checks, fails])
	print("belt_v2_wire_m2_test: %s" % ("PASS" if fails == 0 else "FAIL"))
	quit(1 if fails > 0 else 0)


func _check(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		fails += 1
		print("FAIL: " + what)


static func arr(a: Array) -> PackedInt64Array:
	var out := PackedInt64Array()
	for v in a:
		out.append(int(v))
	return out


## One splitter side: four pieces of their own lines (inputs 179 long, observed ends; outputs 128 long, dead ends).
## items: [piece key, pos, uid, kind, stack]
func _side(items: Array, junctions := true) -> RefCounted:
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e.call("set_window", 32)
	e.call("set_det_split", false)
	e.call("set_calls_log", false)
	e.call("set_calls_log", true)
	var pieces: Array = []
	for k in [IN0, IN1]:
		pieces.append([k, 179, 8, -1, END_OBSERVED, SHAPE_SPLITTER])
	for k in [OUT0, OUT1]:
		pieces.append([k, 128, 8, -1, END_DEAD, SHAPE_SPLITTER])
	var flat := PackedInt64Array()
	for p: Array in pieces:
		flat.append_array(arr(p))
	var its := PackedInt64Array()
	for it: Array in items:
		its.append_array(arr(it))
	e.call("build", flat, its, 100)
	if junctions:
		# (the side observed only, MODE_OBSERVED: the engine's rule crosses nothing by itself, so what each check sees is the
		# wire's evidence alone; the rules with the wire are in _absent_out and belt_v2_router_m2_test)
		e.call("set_junctions", arr([1, 100, 0, IN0, IN1, OUT0, OUT1, -1, -1, 0, 2]))
	return e


func _read(key: int, tick: int, items: Array) -> Array:
	var r: Array = [OBS_READ, key, tick, items.size()]
	for it: Array in items:
		r.append_array(it)
	return r


func _calls(e: RefCounted) -> Array:
	var raw: PackedInt64Array = e.call("take_calls_log")
	var out: Array = []
	for i in range(0, raw.size(), 9):
		out.append({"kind": raw[i], "side": raw[i + 1], "half": raw[i + 2], "uid": raw[i + 3], "uid2": raw[i + 4],
			"a": raw[i + 5], "b": raw[i + 6], "out": raw[i + 7], "ok": raw[i + 8]})
	return out


func _outcomes(res: PackedInt64Array) -> Array:
	var out: Array = []
	for i in range(0, res.size(), 5):
		out.append(res[i + 3])
	return out


func _relabel() -> void:
	# two items on output 0 (uids 11, 12), one kind each, 64 apart
	var e := _side([[OUT0, 20, 11, 7, 1], [OUT0, 84, 12, 7, 1]])
	e.call("step_to", 110)
	var h0: int = e.call("state_hash")
	var cur: PackedInt64Array = e.call("piece_items", OUT0)  # [uid, kind, stack, pos] x n
	var res: PackedInt64Array = e.call("observe", arr(_read(OUT0, 110, [[11, 7, int(cur[3]), 1], [12, 7, int(cur[7]), 1]])), 110)
	_check(_outcomes(res) == [OUT_SAME], "same ids: SAME (got %s)" % [_outcomes(res)])
	# the engine moved 12 ticks on in the engine (END_DEAD: items at the end stand); read the places as the engine has them
	var its: PackedInt64Array = e.call("piece_items", OUT0)  # [uid, kind, stack, pos] x n
	var places: Array = []
	for i in range(0, its.size(), 4):
		places.append(its[i + 3])
	var kinds_ok := places.size() == 2
	_check(kinds_ok, "the engine has both items on the piece")
	if not kinds_ok:
		return
	var p0 := int(places[0])
	var p1 := int(places[1])
	res = e.call("observe", arr(_read(OUT0, 110, [[91, 7, p0, 1], [92, 7, p1, 1]])), 110)
	_check(_outcomes(res) == [OUT_RELABEL], "other ids on the same places: RELABEL (got %s)" % [_outcomes(res)])
	var after: PackedInt64Array = e.call("piece_items", OUT0)
	_check(after.size() == 8 and int(after[0]) == 91 and int(after[4]) == 92 and int(after[3]) == p0 and int(after[7]) == p1,
			"the engine's items took the ids, nothing moved: %s" % [after])
	_check(bool(e.call("ledger_ok")), "ledger ok after a relabel")
	var st: Dictionary = e.call("wire_stats")
	_check(int(st["relabel"]) == 1 and int(st["relabels"]) == 2 and int(st["shift"]) == 0 and int(st["whole"]) == 0 and int(st["port"]) == 0,
			"counted as a relabel only: %s" % [st])
	# a swap: the read names them the other way round
	res = e.call("observe", arr(_read(OUT0, 110, [[92, 7, p0, 1], [91, 7, p1, 1]])), 110)
	after = e.call("piece_items", OUT0)
	_check(_outcomes(res) == [OUT_RELABEL] and int(after[0]) == 92 and int(after[4]) == 91, "a swap of ids is a relabel: %s %s" % [_outcomes(res), after])
	_check(bool(e.call("ledger_ok")), "ledger ok after a swap")
	# another kind at one place is not a relabel
	res = e.call("observe", arr(_read(OUT0, 110, [[92, 7, p0, 1], [91, 8, p1, 1]])), 110)
	_check(_outcomes(res) != [OUT_RELABEL] and _outcomes(res) != [OUT_SAME], "another kind is not a relabel: %s" % [_outcomes(res)])
	_check(h0 != 0, "(state hash taken)")
	# (--belt-v2-read-rekind, bus round 5) the same places with another kind and an id the engine has on another line:
	# renamed and re-kinded in place, the other line's item takes the freed id, or an unknown one when that is of another kind; nothing removed or added
	for rk: bool in [true, false]:
		var e2 := _side([[OUT0, 20, 11, 7, 1], [OUT0, 84, 12, 7, 1], [OUT1, 40, 13, 9, 1]])
		e2.call("set_bus_fix", 8 if rk else 0)
		e2.call("step_to", 110)
		var c2: PackedInt64Array = e2.call("piece_items", OUT0)
		var q0 := int(c2[3])
		var q1 := int(c2[7])
		var o1: PackedInt64Array = e2.call("piece_items", OUT1)
		res = e2.call("observe", arr(_read(OUT0, 110, [[13, 8, q0, 1], [12, 7, q1, 1]])), 110)
		var a2: PackedInt64Array = e2.call("piece_items", OUT0)
		var b2: PackedInt64Array = e2.call("piece_items", OUT1)
		if rk:
			_check(_outcomes(res) == [OUT_RELABEL] and a2.size() == 8 and int(a2[0]) == 13 and int(a2[1]) == 8 and int(a2[3]) == q0 and
					int(a2[4]) == 12 and int(a2[7]) == q1, "read-rekind: renamed and re-kinded in place (%s %s)" % [_outcomes(res), a2])
			_check(b2.size() == 4 and int(b2[0]) >= (1 << 51) and int(b2[1]) == 9 and int(b2[3]) == int(o1[3]),
					"read-rekind: the other line's item keeps kind and place; the freed id is another kind's, so it gets an unknown one (%s)" % [b2])
			_check(bool(e2.call("ledger_ok")), "ledger ok after a re-kind")
		else:
			_check(_outcomes(res) != [OUT_RELABEL], "read-rekind off: not done in place (%s)" % [_outcomes(res)])


func _hint_fate() -> void:
	# item 11 on output 1 in the engine; the hint says output 0 had it
	var e := _side([[OUT1, 40, 11, 7, 1], [OUT0, 40, 12, 7, 1]])
	e.call("step_to", 110)
	var res: PackedInt64Array = e.call("observe", arr([OBS_HINT, UNIT_SIDE, 110, 11, 12, 0, 0]), 110)
	var calls := _calls(e)
	_check(_outcomes(res) == [OUT_FATE], "hint: FATE outcome (got %s)" % [_outcomes(res)])
	var fates := calls.filter(func(c: Dictionary) -> bool: return c.kind == CALL_FATE)
	_check(fates.size() == 2, "hint: both outputs' items are on the other side: 2 fates (got %d)" % fates.size())
	var by_uid := {}
	for c: Dictionary in fates:
		by_uid[c.uid] = c
	_check(by_uid.has(11) and by_uid[11].out == 0 and by_uid.has(12) and by_uid[12].out == 1, "hint: item 11 -> output 0, 12 -> output 1: %s" % [fates])
	# the engine agrees: a hint with each item on its own output is no call
	e = _side([[OUT0, 40, 11, 7, 1], [OUT1, 40, 12, 7, 1]])
	e.call("step_to", 110)
	res = e.call("observe", arr([OBS_HINT, UNIT_SIDE, 110, 11, 12, 0, 0]), 110)
	_check(_outcomes(res) == [OUT_SAME] and _calls(e).is_empty(), "hint the engine agrees with: no call (got %s)" % [_outcomes(res)])
	_check(int(e.call("wire_stats")["seen_out_ok"]) == 2, "seen_out_ok counted")
	# a hint for an id the engine doesn't have: nothing to correct here
	res = e.call("observe", arr([OBS_HINT, UNIT_SIDE, 111, 99, 0, 0, 0]), 111)
	_check(_calls(e).is_empty(), "unknown id: no call")


func _hint_pair_direction() -> void:
	# AT_FRONT reports that the previous front left. SEEN_OUT says which way it went.
	# Both input fronts advance at the same tick, with distinct materials on each half.
	for flags in [0, 4096 | 8192]:
		for swap in [false, true]:
			for extra in [false, true]:
				var seed := [[IN0, 0, 11, 7, 1], [IN0, 64, 12, 7, 1], [IN1, 0, 21, 8, 1], [IN1, 64, 22, 8, 1]]
				if extra:
					seed.append_array([[OUT0, 0, 13, 7, 1], [OUT1, 0, 23, 8, 1]])
				var e := _side(seed)
				e.call("set_bus_fix", flags)
				e.call("step_to", 110)
				var sx := arr([OBS_HINT, UNIT_SIDE, 110, 21 if swap else 11, 11 if swap else 21, 12, 22])
				if extra:
					sx.append_array(arr([OBS_HINT, UNIT_SIDE, 110, 13, 23, 12, 22]))
				e.call("observe", sx, 110)
				for dest in [OUT0, OUT1]:
					var source0: bool = (dest == OUT0) != swap
					var seen: PackedInt64Array = e.call("piece_items", dest)
					var offset := 4 if extra else 0
					_check(seen.size() == offset + 4 and seen[offset] == (11 if source0 else 21) and seen[offset + 1] == (7 if source0 else 8),
							"hint with both new fronts: output %d swap %s flags %d got %s" % [dest, swap, flags, seen])


## (`/f3d-bs let_repeat`) The row that lets a side go, said again by the bridge in its next two updates: with the shipped bus
## fixes (row-holds, row-flow, row-hint-fronts, row-teach; the adapter's set_hold_end_all).
func _row_told_again() -> void:
	var fix := 4096 | 8192 | 524288 | 1048576
	for lost: bool in [false, true]:
		var e := _side([[IN0, 5, 21, 7, 1], [IN1, 5, 22, 7, 1]])
		e.call("set_bus_fix", fix)
		e.call("step_to", 104)
		e.call("observe", arr([OBS_ROW, UNIT_SIDE, 104, 100, 21, 22]), 104)
		_check(_open_holds(e) == 2, "told again: both inputs held first")
		_calls(e)
		if not lost:
			e.call("observe", arr([OBS_ROW, UNIT_SIDE, 110, 108, 0, 0]), 110)
			_check(_open_holds(e) == 0, "told again: the row itself lets go")
			_calls(e)
		else:
			e.call("observe", arr([]), 110)
			_check(_open_holds(e) == 2, "told again: the row lost, still held")
		e.call("observe", arr([OBS_ROW, UNIT_SIDE, 116, 108, 0, 0]), 116)
		var calls := _calls(e)
		_check(_open_holds(e) == 0 and int(e.call("wire_stats")["open_holds"]) == 0, "told again (first lost: %s): nothing held" % lost)
		_check(calls.size() == (2 if lost else 0) and calls.all(func(c: Dictionary) -> bool: return c.kind == CALL_END_HOLD and c.a >= 108 and c.a < 116),
				"told again (first lost: %s): let go from its `since`, else nothing done: %s" % [lost, calls])
	# Within one tick the rows count in the order they stand: let go, then held anew, holds; the other way round lets go.
	for held_last: bool in [false, true]:
		var e := _side([[IN0, 5, 21, 7, 1]])
		e.call("set_bus_fix", fix)
		e.call("step_to", 104)
		e.call("observe", arr([OBS_ROW, UNIT_SIDE, 104, 100, 21, 0]), 104)
		var let := [OBS_ROW, UNIT_SIDE, 110, 108, 0, 0]
		var hold := [OBS_ROW, UNIT_SIDE, 110, 109, 21, 0]
		e.call("observe", arr(let + hold if held_last else hold + let), 110)
		_check(_open_holds(e) == (1 if held_last else 0), "two rows of one tick, the hold last: %s, %d held" % [held_last, _open_holds(e)])


func _hint_front() -> void:
	# input 0 holds 21 at its front; the hint says 21 is at input 0's front and 22 behind it on input 1
	var e := _side([[IN0, 5, 21, 7, 1], [IN1, 5, 22, 7, 1]])
	e.call("step_to", 110)
	var res: PackedInt64Array = e.call("observe", arr([OBS_HINT, UNIT_SIDE, 110, 0, 0, 21, 22]), 110)
	_check(_outcomes(res) == [OUT_SAME] and _calls(e).is_empty(), "AT_FRONT at the front: nothing (got %s)" % [_outcomes(res)])
	_check(int(e.call("wire_stats")["front_ok"]) == 2, "front_ok counted")
	# the engine has two on input 0, 21 behind 20; the hint puts 21 at the front: 20 crossed
	e = _side([[IN0, 5, 20, 7, 1], [IN0, 69, 21, 7, 1]])
	e.call("step_to", 110)
	res = e.call("observe", arr([OBS_HINT, UNIT_SIDE, 110, 0, 0, 21, 0]), 110)
	var calls := _calls(e)
	_check(_outcomes(res) == [OUT_FATE], "item ahead of the hinted front: FATE (got %s)" % [_outcomes(res)])
	_check(calls.size() == 1 and calls[0].kind == CALL_FATE and calls[0].uid == 20 and calls[0].out == -1 and calls[0].a == 110,
			"it crossed by the hint's tick: %s" % [calls])


func _rows() -> void:
	var e := _side([[IN0, 5, 21, 7, 1]])
	e.call("step_to", 110)
	e.call("observe", arr([OBS_ROW, UNIT_SIDE, 110, 100, 21, 0]), 110)
	var calls := _calls(e)
	_check(calls.size() == 1 and calls[0].kind == CALL_HOLD and calls[0].side == 0 and calls[0].half == 0 and calls[0].a == 110 and calls[0].b == OPEN,
			"a row's front: an open hold from its tick: %s" % [calls])
	_check(int(e.call("wire_stats")["open_holds"]) == 1, "one open hold")
	e.call("observe", arr([OBS_ROW, UNIT_SIDE, 116, 100, 21, 0]), 116)
	_check(_calls(e).is_empty(), "the same front again: nothing")
	var res: PackedInt64Array = e.call("observe", arr([OBS_ROW, UNIT_SIDE, 122, 118, 0, 0]), 122)
	calls = _calls(e)
	_check(calls.size() == 1 and calls[0].kind == CALL_END_HOLD and calls[0].half == 0 and calls[0].a == 118,
			"a row naming 0: the hold ends at `since`: %s" % [calls])
	_check(_outcomes(res) == [OUT_HOLD], "row outcome HOLD (got %s)" % [_outcomes(res)])
	_check(int(e.call("wire_stats")["open_holds"]) == 0, "no open hold left")
	# another front: ends the old one at since, holds the new
	e.call("observe", arr([OBS_ROW, UNIT_SIDE, 130, 100, 31, 0]), 130)
	_calls(e)
	e.call("observe", arr([OBS_ROW, UNIT_SIDE, 136, 133, 32, 0]), 136)
	calls = _calls(e)
	_check(calls.size() == 2 and calls[0].kind == CALL_END_HOLD and calls[0].a == 133 and calls[1].kind == CALL_HOLD and calls[1].a == 136,
			"another front: old one ends at since, the new one holds: %s" % [calls])
	# a read of the input ends the open hold
	e = _side([[IN0, 5, 21, 7, 1]])
	e.call("step_to", 110)
	e.call("observe", arr([OBS_ROW, UNIT_SIDE, 110, 100, 21, 0]), 110)
	_calls(e)
	var its: PackedInt64Array = e.call("piece_items", IN0)
	e.call("observe", arr(_read(IN0, 116, [[21, 7, int(its[3]), 1]])), 116)
	calls = _calls(e)
	_check(calls.size() == 1 and calls[0].kind == CALL_END_HOLD and calls[0].a == 116, "a read of the input ends its hold: %s" % [calls])


## (bus round 7, --belt-v2-hold-end=all, --belt-v2-hold-keep-any) the engine's side keeps a hold the wire no longer knows
## of (its table is made again on each junction change): a read that sees the input move ends every open hold, not only
## the newest; a standing read or a row naming another front keeps the hold.
func _open_holds(e: RefCounted) -> int:
	var sf: PackedInt64Array = e.call("side_info", 0)
	var n := 0
	for q in range(19, sf.size(), 4):
		if int(sf[q + 2]) < 0:
			n += 1
	return n


func _hold_end_all() -> void:
	for all: bool in [false, true]:
		var e := _side([[IN0, 5, 21, 7, 1], [IN0, 69, 22, 7, 1]])
		e.call("set_hold_end_all", all)
		e.call("step_to", 110)
		e.call("add_hold", 0, 0, 110, -1)  # (an older hold the wire's table lost)
		e.call("observe", arr([OBS_ROW, UNIT_SIDE, 110, 100, 21, 0]), 110)
		_check(_open_holds(e) == 2, "two open holds on the engine's side (got %d)" % _open_holds(e))
		# a read without 21: the game crossed it
		var its: PackedInt64Array = e.call("piece_items", IN0)
		e.call("observe", arr(_read(IN0, 116, [[22, 7, int(its[7]), 1]])), 116)
		_check(_open_holds(e) == (0 if all else 1), "hold-end=%s: open holds after the read %d" % ["all" if all else "newest", _open_holds(e)])
	# keep-any: a row naming another front keeps the hold open (no end and new hold)
	var e2 := _side([[IN0, 5, 21, 7, 1]])
	e2.call("set_hold_end_all", false)
	e2.call("set_hold_keep_any", true)
	e2.call("step_to", 110)
	e2.call("observe", arr([OBS_ROW, UNIT_SIDE, 110, 100, 21, 0]), 110)
	_calls(e2)
	e2.call("observe", arr([OBS_ROW, UNIT_SIDE, 136, 133, 32, 0]), 136)
	var calls := _calls(e2)
	_check(calls.is_empty() and _open_holds(e2) == 1, "keep-any: another front keeps the hold: %s" % [calls])
	_check(int(e2.call("wire_stats")["hold_kept_rows"]) == 1, "kept row counted")
	e2.call("set_hold_keep_any", false)


## (--belt-v2-fate-past-hold) a due fate takes its item through an open hold; the items behind it stay held. Off: the
## hold stops it too (as before).
func _fate_past_hold() -> void:
	for on: bool in [false, true]:
		var e := _side([[IN0, 5, 21, 7, 1], [IN0, 69, 22, 7, 1]])
		e.call("set_fate_past_hold", on)
		e.call("step_to", 110)
		e.call("add_hold", 0, 0, 110, -1)
		e.call("add_fate", 0, false, 21, -1, 0, 112, 200)
		e.call("step_to", 120)
		var its: PackedInt64Array = e.call("piece_items", IN0)
		var ids := []
		for q in range(0, its.size(), 4):
			ids.append(int(its[q]))
		if on:
			_check(not ids.has(21) and ids.has(22), "fate-past-hold: 21 crossed through the hold, 22 still held: %s" % [ids])
		else:
			_check(ids.has(21) and ids.has(22), "fate-past-hold off: the hold keeps 21 too: %s" % [ids])
		e.call("set_fate_past_hold", false)
	# (=one, bus round 10) the turn's output full: through a hold the item does not fall through to the other output
	for one: bool in [false, true]:
		var e2 := _side([[IN0, 5, 21, 7, 1], [OUT0, 0, 41, 7, 1], [OUT0, 64, 42, 7, 1]])
		e2.call("set_fate_past_hold", true)
		e2.call("set_fate_past_one", one)
		e2.call("set_side_bits", 0, 0, 0, 1)
		e2.call("step_to", 110)
		e2.call("add_hold", 0, 0, 110, -1)
		e2.call("add_fate", 0, false, 21, -1, 0, 112, 200)
		e2.call("step_to", 120)
		var o1: PackedInt64Array = e2.call("piece_items", OUT1)
		var i0: PackedInt64Array = e2.call("piece_items", IN0)
		if one:
			_check(o1.is_empty() and i0.size() == 4 and int(i0[0]) == 21, "fate-past-hold=one: 21 waits for its output (in %s, out1 %s)" % [i0, o1])
		else:
			_check(o1.size() == 4 and int(o1[0]) == 21, "fate-past-hold=on: 21 falls through to output 1 (%s)" % [o1])
		e2.call("set_fate_past_hold", false)
		e2.call("set_fate_past_one", false)


## (--belt-v2-rekind-shift, bus round 9) one standing line of two pieces; a read of its front piece names, at the engine's
## places, the ids the engine has two items further back: the whole line's ids move on by two (the back piece's items take
## provisional ids), not only the read's piece (read-rekind alone swaps the back piece's items to the freed ids 11, 12).
func _rekind_shift() -> void:
	for on: bool in [false, true]:
		var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
		e.call("set_window", 32)
		var pieces := arr([901, 256, 8, -1, END_DEAD, SHAPE_STRAIGHT, 902, 256, 8, 901, END_DEAD, SHAPE_STRAIGHT])
		e.call("build", pieces, arr([901, 0, 11, 7, 1, 901, 64, 12, 7, 1, 901, 128, 13, 7, 1, 901, 192, 14, 7, 1,
				902, 0, 15, 7, 1, 902, 64, 16, 7, 1]), 100)
		e.call("set_bus_fix", 8 | (32 if on else 0))
		e.call("step_to", 110)
		var f: PackedInt64Array = e.call("piece_items", 901)
		if f.size() != 16:
			_check(false, "rekind-shift: the front piece holds 4 items (%s)" % [f])
			return
		e.call("observe", arr(_read(901, 110, [[13, 7, int(f[3]), 1], [14, 7, int(f[7]), 1], [15, 7, int(f[11]), 1],
				[16, 7, int(f[15]), 1]])), 110)
		var a1: PackedInt64Array = e.call("piece_items", 901)
		var b1: PackedInt64Array = e.call("piece_items", 902)
		var front_ok := a1.size() == 16 and int(a1[0]) == 13 and int(a1[4]) == 14 and int(a1[8]) == 15 and int(a1[12]) == 16
		_check(front_ok, "rekind-shift=%s: the read's piece has the read's ids (%s)" % [on, a1])
		_check(b1.size() == 8, "rekind-shift=%s: the back piece keeps its two items (%s)" % [on, b1])
		if b1.size() == 8:
			var back := [int(b1[0]), int(b1[4])]
			if on:
				_check(not back.has(11) and not back.has(12) and not back.has(15) and not back.has(16),
						"rekind-shift: the back piece's ids moved on, new ones there (%s)" % [back])
			else:
				_check(back == [11, 12] or back == [12, 11], "read-rekind alone: the back piece takes the freed ids (%s)" % [back])
		_check(bool(e.call("ledger_ok")), "rekind-shift=%s: ledger ok" % [on])


## The science-line capture has a standing five-item tile with a 48-unit interval.
## The upstream read must not drive the first item through a closed end.
func _standing_science_queue(side: bool) -> void:
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e.call("set_window", 32)
	var pieces := arr([901, 256, 8, -1, END_DEAD, SHAPE_STRAIGHT,
			902, 256, 8, 901, END_DEAD, SHAPE_STRAIGHT, 903, 256, 8, 902, END_DEAD, SHAPE_STRAIGHT])
	var seed := []
	var uid := 1
	var positions := [[0, 64, 128, 192], [0, 64, 128, 176, 240], [48, 112, 176]]
	for tile in positions.size():
		for pos in positions[tile]:
			seed.append_array([901 + tile, pos, uid, 7, 1])
			uid += 1
	if side:
		# Real capture ends at a blocked side-load. A full receiving lane cannot accept the front.
		pieces.append_array(arr([904, 256, 8, -1, END_DEAD, SHAPE_STRAIGHT]))
		for j in 4:
			seed.append_array([904, 64 * j, 20 + j, 7, 1])
		e.call("set_junctions", arr([2, 901, 904, 100, 63, 0]))
	e.call("build", pieces, arr(seed), 100)
	e.call("set_shift_run", true)
	var line := int(e.call("line_of", 901))
	_check(int(e.call("line_info", line)[2]) == (END_SIDE if side else END_DEAD), "science queue end kind")
	var initial: PackedInt64Array = e.call("line_items", line)
	# Let the simulation open the squeeze, then deliver the actual five-item read.
	e.call("step_to", 104)
	_check(e.call("line_items", line) != initial, "unconfirmed compression still opens normally")
	e.call("observe", arr(_read(902, 104, [[5, 7, 0, 1], [6, 7, 64, 1], [7, 7, 128, 1], [8, 7, 176, 1], [9, 7, 240, 1]])), 104)
	e.call("observe", arr(_read(903, 104, [[10, 7, 48, 1], [11, 7, 112, 1], [12, 7, 176, 1]])), 104)
	_check(e.call("line_items", line) == initial, "paired reads restore measured positions")
	for tick in [110, 120]:
		e.call("step_to", tick)
		_check(e.call("line_items", line) == initial, "standing science queue keeps measured compression at %d" % tick)
		e.call("observe", arr(_read(903, tick, [[10, 7, 48, 1], [11, 7, 112, 1], [12, 7, 176, 1]])), tick)
		_check(e.call("line_items", line) == initial, "tail read conserves every standing science UID at %d" % tick)
	e.call("front_gone", 121, 901, PackedInt64Array([1]))
	e.call("step_to", 130)
	var released: PackedInt64Array = e.call("line_items", line)
	_check(released.size() == initial.size() - 3 and released[0] == 2 and released[1] == 0,
			"only the removed item leaves when the science queue advances")
	_check(released.size() >= 22 and released[19] - released[16] == 64,
			"the short gap opens after release")
	_check(bool(e.call("ledger_ok")), "standing science queue ledger")


## (--belt-v2-shift-front, bus round 18) a dead-end line of two pieces packed from its end (11..14 on the front piece, the
## back one empty); the game's read of the back piece has 13 and 14 there, 128 further back than the engine's: off (as
## before) moves the whole run back, so the front piece's first two places empty; keep leaves 11 and 12 at the end; fill
## also puts two provisional items between them and 13.
func _shift_front() -> void:
	for mode: int in [0, 256, 256 | 512]:
		var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
		e.call("set_window", 32)
		var pieces := arr([901, 256, 8, -1, END_DEAD, SHAPE_STRAIGHT, 902, 256, 8, 901, END_DEAD, SHAPE_STRAIGHT])
		e.call("build", pieces, arr([901, 0, 11, 7, 1, 901, 64, 12, 7, 1, 901, 128, 13, 7, 1, 901, 192, 14, 7, 1]), 100)
		e.call("set_bus_fix", 8 | 32 | mode)
		e.call("step_to", 110)
		var res: PackedInt64Array = e.call("observe", arr(_read(902, 110, [[13, 7, 0, 1], [14, 7, 64, 1]])), 110)
		var a1: PackedInt64Array = e.call("piece_items", 901)
		var b1: PackedInt64Array = e.call("piece_items", 902)
		var ids := []
		for i in range(0, a1.size(), 4):
			ids.append(int(a1[i]))
		_check(_outcomes(res).has(OUT_SHIFT), "shift-front %d: a shift (%s)" % [mode, _outcomes(res)])
		_check(b1.size() == 8 and int(b1[0]) == 13 and int(b1[4]) == 14, "shift-front %d: the read's piece as read (%s)" % [mode, b1])
		var st: Dictionary = e.call("wire_stats")
		if mode == 0:
			_check(ids == [11, 12], "shift-front off: the whole run moved back, the line's end emptied (%s)" % [ids])
			_check(int(st.get("shift_front_kept", 0)) == 0, "shift-front off: never kept")
		elif mode == 256:
			_check(ids == [11, 12] and int(a1[3]) == 0 and int(a1[7]) == 64, "shift-front keep: 11 and 12 stay at the end (%s)" % [a1])
			_check(int(st.get("shift_front_kept", 0)) == 1, "shift-front keep: counted")
		else:
			_check(ids.size() == 4 and ids[0] == 11 and ids[1] == 12 and ids[2] >= (1 << 51) and ids[3] >= (1 << 51),
					"shift-front fill: 11, 12 kept, two provisional items after them (%s)" % [a1])
			_check(int(st.get("shift_front_filled", 0)) == 2, "shift-front fill: two filled (%s)" % [st.get("shift_front_filled")])
		_check(bool(e.call("ledger_ok")), "shift-front %d: ledger ok" % [mode])


func _wall_rename() -> void:
	# (--belt-v2-wall-rename) a standing line of 16 whose front stands where the game's does, the `ew` names the item 12 places
	# back: off takes the 12 ahead of it off, on swaps the two names; another kind at the front: as before
	for c: Array in [[false, 7], [true, 7], [true, 8]]:
		var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
		e.call("set_window", 32)
		var items: Array = []
		for i in 16:
			items.append_array([901 + i / 4, (i % 4) * 64, 11 + i, int(c[1]) if i == 0 else 7, 1])
		e.call("build", arr([901, 256, 8, -1, END_DEAD, SHAPE_STRAIGHT, 902, 256, 8, 901, END_DEAD, SHAPE_STRAIGHT,
				903, 256, 8, 902, END_DEAD, SHAPE_STRAIGHT, 904, 256, 8, 903, END_DEAD, SHAPE_STRAIGHT]), arr(items), 100)
		e.call("set_bus_fix", 2097152 if c[0] else 0)
		e.call("step_to", 110)
		e.call("observe", arr([OBS_WALL, 901, 110, 23, 0]), 110)
		var n := 0
		for k in [901, 902, 903, 904]:
			n += (e.call("piece_items", k) as PackedInt64Array).size() / 4
		var front: PackedInt64Array = e.call("piece_items", 901)
		var renamed: bool = c[0] and c[1] == 7
		_check(n == (16 if renamed else 4), "wall-rename %s: %d items left" % [c, n])
		_check(front.size() >= 4 and int(front[0]) == 23, "wall-rename %s: the named item is the front (%s)" % [c, front])
		_check(bool(e.call("ledger_ok")), "wall-rename %s: ledger ok" % [c])


func _read_slip() -> void:
	# (--belt-v2-read-slip) a full standing line of 24, its second belt read while the game's line is in a step (every item 48
	# back), the names 6 places off: off goes by the names and takes the 6 items ahead off (the room runs up the line); on renames.
	# One place off (the client late by a quarter of an item) isn't a wrong name: no rename.
	for c: Array in [[false, 6], [true, 6], [true, 1]]:
		var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
		e.call("set_window", 32)
		var items: Array = []
		var lines: Array = []
		for i in 24:
			items.append_array([901 + i / 4, (i % 4) * 64, 11 + i, 7, 1])
		for i in 6:
			lines.append_array([901 + i, 256, 16, -1 if i == 0 else 900 + i, END_DEAD, SHAPE_STRAIGHT])
		e.call("build", arr(lines), arr(items), 100)
		e.call("set_bus_fix", (8 | 32) | (4194304 if c[0] else 0))
		e.call("step_to", 110)
		var first: int = 15 + int(c[1])
		e.call("observe", arr(_read(902, 110, [[first, 7, 48, 1], [first + 1, 7, 112, 1], [first + 2, 7, 176, 1],
				[first + 3, 7, 240, 1]])), 110)
		var at: Array[int] = []
		for i in 6:
			var v: PackedInt64Array = e.call("piece_items", 901 + i)
			for q in range(0, v.size(), 4):
				at.append(i * 256 + int(v[q + 3]))
		at.sort()
		var gap := 0
		for q in range(1, at.size()):
			gap = maxi(gap, at[q] - at[q - 1])
		var slips := int(e.call("wire_stats").get("read_slips", -1))
		_check(slips == (1 if c[0] and c[1] == 6 else 0), "read-slip %s: counted %d" % [c, slips])
		if c[1] == 6:
			_check(at.size() == (24 if c[0] else 18) and gap < 128, "read-slip %s: %d items, largest step %d" % [c, at.size(), gap])
		_check(bool(e.call("ledger_ok")), "read-slip %s: ledger ok" % [c])


func _slip_line(on: bool, holes: Array = []) -> RefCounted:
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e.call("set_window", 32)
	var items: Array = []
	var lines: Array = []
	for i in 24:
		if not i in holes:
			items.append_array([901 + i / 4, (i % 4) * 64, 11 + i, 7, 1])
	for i in 6:
		lines.append_array([901 + i, 256, 16, -1 if i == 0 else 900 + i, END_DEAD, SHAPE_STRAIGHT])
	e.call("build", arr(lines), arr(items), 100)
	e.call("set_bus_fix", (8 | 32) | (4194304 if on else 0))
	e.call("step_to", 110)
	return e


func _slip_ids(e: RefCounted) -> Array:
	var out: Array = []
	for i in 6:
		var v: PackedInt64Array = e.call("piece_items", 901 + i)
		for q in range(0, v.size(), 4):
			out.append(int(v[q]))
	return out


func _names_leave() -> void:
	# (--belt-v2-names-leave) a full line of 24, the third belt read with its names two places further on and one item gone: the
	# line's names go two places back. The last two (33, 34) are beyond the back then; off: they stood at the front, 5 belts off.
	for on: bool in [false, true]:
		var e := _slip_line(false)
		e.call("set_bus_fix", 8388608 if on else 0)
		e.call("observe", arr(_read(903, 110, [[17, 7, 0, 1], [18, 7, 64, 1], [19, 7, 128, 1], [21, 7, 192, 1]])), 110)
		var ids := _slip_ids(e)
		_check(ids.size() == 24 and ids.slice(8, 12) == [17, 18, 19, 21], "names-leave %s: 24 places, the belt read is right (%s)" % [on, ids])
		var ring: bool = ids.find(33) in [0, 1] and ids.find(34) in [0, 1]
		_check(ring != on, "names-leave %s: names off the back at the front: %s" % [on, ring])
		_check(int(e.call("wire_stats").get("names_left", -1)) == int(on), "names-leave %s: counted" % on)
		_check(bool(e.call("ledger_ok")), "names-leave %s: ledger ok" % on)
	# a longer one (120 places), read in the middle: not turned. The belt read is put right, the two
	# names pushed out at the back are unknown now, all others stay
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e.call("set_window", 32)
	var items: Array = []
	var lines: Array = []
	for i in 120:
		items.append_array([901 + i / 4, (i % 4) * 64, 1001 + i, 7, 1])
	for i in 30:
		lines.append_array([901 + i, 256, 16, -1 if i == 0 else 900 + i, END_DEAD, SHAPE_STRAIGHT])
	e.call("build", arr(lines), arr(items), 100)
	e.call("set_bus_fix", 8388608)
	e.call("step_to", 110)
	e.call("observe", arr(_read(916, 110, [[1059, 7, 0, 1], [1060, 7, 64, 1], [1061, 7, 128, 1], [1063, 7, 192, 1]])), 110)
	var got: PackedInt64Array = e.call("line_items", int(e.call("line_of", 901)))
	var names := {}
	var far := 0  # names away from the belt read (and the one ahead) that changed
	for i in 120:
		names[int(got[i * 3])] = true
		far += int((i < 56 or i >= 64) and i < 118 and int(got[i * 3]) != 1001 + i)
	_check(got.size() == 360 and names.size() == 120 and far == 0, "names-leave, long run: %d names, %d changed away from the belt read" % [names.size(), far])
	_check(not names.has(1119) and not names.has(1120), "names-leave, long run: the names pushed out are gone")
	_check(int(got[180]) == 1059 and int(got[183]) == 1060 and int(got[186]) == 1061 and int(got[189]) == 1063, "names-leave, long run: the belt read is right")


func _shift_far() -> void:
	# (--belt-v2-shift-far) a full line of 24 standing at a held end, a read at 105 that agrees. At 110 the last belt's read names
	# the front item, 20 places away: 5 belts in 5 ticks no lane runs (16 a tick). Off: the line moves by that and is empty but
	# for that belt. Real ones still move it: 4 ids agreeing, the lane last read 20 ticks before, one belt back.
	# (--belt-v2-edge-names: every item stands where the read has it, so neither may move the full lane: only names change)
	for c: Array in [[false, true, false], [true, true, false], [false, false, false], [true, false, false], [true, true, true], [true, false, true]]:
		var on: bool = c[0]
		var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
		e.call("set_window", 32)
		e.call("set_relabel", true)
		e.call("set_edge_names", c[2])
		var items: Array = []
		var lines: Array = []
		for i in 24:
			items.append_array([901 + i / 4, (i % 4) * 64, 11 + i, 7, 1])
		for i in 6:
			lines.append_array([901 + i, 256, 16, -1 if i == 0 else 900 + i, END_SINK, SHAPE_STRAIGHT])
		e.call("build", arr(lines), arr(items), 80)
		e.call("set_bus_fix", (8 | 32 | 16384) | (16777216 if on else 0))
		e.call("sink", 80, 901, 0, 0, false)
		var seen: int = 105 if c[1] else 90
		e.call("step_to", seen)
		e.call("observe", arr(_read(906, seen, [[31, 7, 0, 1], [32, 7, 64, 1], [33, 7, 128, 1], [34, 7, 192, 1]])
				+ _read(901, seen, [[11, 7, 0, 1], [12, 7, 64, 1], [13, 7, 128, 1], [14, 7, 192, 1]])
				+ _read(905, seen, [[27, 7, 0, 1], [28, 7, 64, 1], [29, 7, 128, 1], [30, 7, 192, 1]])), seen)
		e.call("step_to", 110)
		var last: Array = [[11, 7, 0, 1], [91, 7, 64, 1], [92, 7, 128, 1], [93, 7, 192, 1]] if c[1] \
				else [[27, 7, 0, 1], [28, 7, 64, 1], [29, 7, 128, 1], [30, 7, 192, 1]]
		e.call("observe", arr(_read(906, 110, last)), 110)
		var ids := _slip_ids(e)
		var far := int(e.call("wire_stats").get("shifts_far", -1))
		if c[2]:
			_check(ids.size() == 24 and ids.slice(-4) == last.map(func(x: Array) -> int: return x[0]), "edge-names, %s: the lane stays full, the belt read is right (%s)" % ["wrong name" if c[1] else "really back one belt", ids])
		elif c[1]:
			_check(ids.size() == (24 if on else 4), "shift-far %s, wrong name: %d items (%s)" % [on, ids.size(), ids])
			_check(far == int(on), "shift-far %s, wrong name: counted %d" % [on, far])
			_check(ids.slice(-4) == [11, 91, 92, 93], "shift-far %s, wrong name: the belt read is right" % on)
		else:
			_check(ids.size() == 20 and ids[0] == 11 and far == 0, "shift-far %s, really back one belt: %s, %d" % [on, ids, far])
		_check(bool(e.call("ledger_ok")), "shift-far %s: ledger ok" % on)


## A loop of 36 belts, `n` items `step` apart from place 0, moving 8 a tick; the names of
## the items a and b are swapped.
func _ring_far_eng(on: bool, n: int, step: int, a: int, b: int, off_by: int) -> RefCounted:
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e.call("set_window", 32)
	var lines: Array = []
	var items: Array = []
	for i in 36:
		lines.append_array([901 + i, 256, 8, 901 + (i + 35) % 36, END_NEXT, SHAPE_STRAIGHT])
	for q in n:
		var pl := posmod(q * step + off_by, 36 * 256)
		items.append_array([901 + pl / 256, pl % 256, 11 + (b if q == a else a if q == b else q), 7, 1])
	e.call("build", arr(lines), arr(items), 100)
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-ring-far=%s" % ("on" if on else "off")]))
	e.call("set_bus_fix", BeltV2.bus_fix_mask())
	return e


## What the game has on belt k at tick t: item q at q * step - 8 * (t - 100).
func _ring_far_read(k: int, t: int, n: int, step: int) -> Array:
	var its: Array = []
	for q in n:
		var pl := posmod(q * step - 8 * (t - 100), 36 * 256)
		if pl / 256 == k:
			its.append([pl % 256, 11 + q])
	its.sort()
	return _read(901 + k, t, its.map(func(x: Array) -> Array: return [x[1], 7, x[0], 1]))


## Items of the game that the engine has nothing within an eighth of a tile of, and items with the right name there.
func _ring_far_off(e: RefCounted, t: int, n: int, step: int) -> Array:
	var have := {}
	var snap: PackedInt64Array = e.call("snapshot")
	for i in range(0, snap.size(), 5):
		have[(int(snap[i]) - 901) * 256 + int(snap[i + 1])] = int(snap[i + 2])
	var none := 0
	var named := 0
	for q in n:
		var pl := posmod(q * step - 8 * (t - 100), 36 * 256)
		var found := false
		for d in range(-32, 33):
			var at: int = have.get(posmod(pl + d, 36 * 256), -1)
			if at >= 0:
				found = true
				named += int(at == 11 + q)
		none += int(not found)
	return [none, named]


func _ring_far() -> void:
	# (--belt-v2-ring-far) the 0.3.4 fault: a full loop, all right but for two names 60 places apart. A read of a belt whose only
	# known name is one of the two: the loop must not move by those 15 belts.
	for on: bool in [false, true]:
		var e := _ring_far_eng(on, 140, 64, 41, 101, 0)
		e.call("step_to", 104)
		# belt 10 holds items 41..44 at tick 104 (32 on); the game has put another in place of 42 and 43, and 44 is not told
		e.call("observe", arr(_read(911, 104, [[52, 7, 32, 1], [901, 7, 96, 1], [902, 7, 160, 1]])), 104)
		var r := _ring_far_off(e, 104, 140, 64)
		_check(int(e.call("wire_stats").get("shifts_ring_far", -1)) == int(on), "ring-far %s: counted" % on)
		_check(int(r[1]) >= 134 if on else int(r[1]) < 20, "ring-far %s: %d of 140 items still have their place and name" % [on, r[1]])
		_check(bool(e.call("ledger_ok")), "ring-far %s: ledger ok" % on)
	# a loop a quarter full that really is 3 belts back, last read long ago: moved as a whole as before
	var was: Array = []
	for on: bool in [false, true]:
		var back := _ring_far_eng(on, 36, 256, 0, 0, 768)
		back.call("step_to", 220)
		back.call("observe", arr(_ring_far_read(10, 220, 36, 256)), 220)
		was.append(_ring_far_off(back, 220, 36, 256))
		_check(int(back.call("wire_stats").get("shifts_ring_far", -1)) == 0, "ring-far %s: a loop that is really 3 belts back is not held" % on)
	_check(int(was[1][0]) == 0 and int(was[1][1]) >= 33 and was[0] == was[1], "ring-far: a loop that is really 3 belts back is moved (%s)" % [was])


func _ring_far_run() -> void:
	# (--belt-v2-ring-far) the same going on, on a loop of 120 belts with inner corners (106 long) and the little gaps a game's loop
	# has: a run of 100 names 8 places off, about six belts read every 6 ticks, 600 ticks, 4 runs. A full lane must not get a hole
	# of 8 items; before, up to 91.
	var worst := [0, 0]
	for sd: int in [0, 1, 7, 12]:
		for on in 2:
			worst[on] = maxi(worst[on], int(_ring_far_hole(on == 1, 1000 + sd)[0]))
	_check(worst[0] >= 8, "ring-far false, 4 runs: the fault shows, a hole of %d items" % worst[0])
	_check(worst[1] < 8, "ring-far true, 4 runs: the widest hole is %d items" % worst[1])
	# three kinds in turn, the wrong names with their kinds: no big hole either, and not more items of a wrong kind
	var hole := 0
	var kinds := [0, 0]
	for sd: int in [0, 1, 7, 12]:
		for on in 2:
			var r := _ring_far_hole(on == 1, 1000 + sd, 3)
			kinds[on] += int(r[1])
			hole = maxi(hole, int(r[0])) if on == 1 else hole
	_check(hole < 8, "ring-far true, mixed loop: the widest hole is %d items" % hole)
	_check(kinds[1] <= kinds[0], "ring-far, mixed loop: wrong kinds on / off %d / %d" % [kinds[1], kinds[0]])
	# the known weak case: 85 % full, the client really 6 belts behind. The loop comes right belt by belt, so that takes longer than
	# with the switch off (docs/SWITCHES.md). Only asked: once every belt was read, at most 40 of its about 395 items aren't right
	# (19 with three kinds at speed 32, none in the others when this was written)
	for k: int in [1, 3]:
		for speed: int in [8, 32]:
			var r := _ring_far_hole(true, 1000, k, 15, 1536, speed)
			_check(int(r[2]) <= 40, "ring-far true, 85 %% full and 6 belts behind, %d kinds, speed %d: %d items not right at the end" % [k, speed, r[2]])


## One run of _ring_far_run: [the widest hole (items) that came to be, items of a wrong kind over all updates, items without one
## of their kind in their place after every belt was read once more at the end]. `kinds` in turn, `drop` % of the items left out,
## the client `behind` (1/256 tile; no wrong names then).
func _ring_far_hole(on: bool, rng_seed: int, kinds := 1, drop := 0, behind := 0, speed := 8) -> Array:
	var rng := RandomNumberGenerator.new()
	rng.seed = rng_seed
	var n := 120
	var lines: Array = []
	var off := PackedInt32Array()
	var length := 0
	for i in n:
		var corner: bool = i in [0, 1, n / 2, n / 2 + 1]
		off.append(length)
		lines.append_array([1000 + i, 106 if corner else 256, speed, 1000 + (i + n - 1) % n, END_NEXT, 1 if corner else 0])
		length += 106 if corner else 256
	off.append(length)
	var gaps := {30: 38, 200: 612, 330: 44, 331: 30}
	var at := PackedInt32Array()
	var slot := 0
	var x := 0
	while x < length - 63:
		x += int(gaps.get(slot, 0))
		slot += 1
		if drop == 0 or rng.randi_range(1, 100) > drop:
			at.append(x)
		x += 64
	var m := at.size()
	var first := rng.randi_range(0, m - 1)
	var phase := behind if behind != 0 else rng.randi_range(-20, 20)
	var items: Array = []
	for q in m:
		var pl := posmod(at[q] + phase, length)
		var pk := off.bsearch(pl, false) - 1
		var rel := posmod(q - first, m)
		var id: int = (first + (rel + 8) % 100) % m if rel < 100 and behind == 0 else q
		items.append_array([1000 + pk, pl - off[pk], 5000 + id, 7 + id % kinds, 1])
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-ring-far=%s" % ("on" if on else "off")]))
	var e: RefCounted = BeltV2.new().eng
	e.call("set_bus_fix", BeltV2.bus_fix_mask())
	e.call("build", arr(lines), arr(items), 1000)
	var widest := 0
	var wrong := 0
	var left := 0
	for t in range(1006, 1606, 6):
		var belts := {}
		var from := rng.randi_range(0, n - 1)
		for q in 6:
			belts[(from + q) % n if rng.randf() < 0.7 else rng.randi_range(0, n - 1)] = true
		if t == 1600:
			for k in n:
				belts[k] = true
		var obs: Array = []
		for k: int in belts:
			var its: Array = []
			for q in m:
				var pl := posmod(at[q] - (t - 1000) * speed, length)
				if pl >= off[k] and pl < off[k + 1]:
					its.append([pl - off[k], 5000 + q])
			its.sort()
			obs += _read(1000 + k, t, its.map(func(i: Array) -> Array: return [i[1], 7 + (int(i[1]) - 5000) % kinds, i[0], 1]))
		e.call("observe", arr(obs), t)
		var snap: PackedInt64Array = e.call("snapshot")
		var have := PackedInt32Array()
		var kind_at := {}
		for i in range(0, snap.size(), 5):
			have.append(off[int(snap[i]) - 1000] + int(snap[i + 1]))
			kind_at[have[-1]] = int(snap[i + 3])
		have.sort()
		for i in have.size():
			var step := have[i] - have[i - 1] if i > 0 else have[0] + length - have[have.size() - 1]
			widest = maxi(widest, (step - 612) / 64 - 1) # 612: the loop's own gap
		left = 0
		for q in m:
			var pl := posmod(at[q] - (t - 1000) * speed, length)
			var bi := have.bsearch(pl)
			var got := -1
			for h: int in [bi % have.size(), bi - 1]:
				var d := absi(have[h] - pl)
				if mini(d, length - d) <= 32 and got != 7 + q % kinds:
					got = kind_at[have[h]]
			wrong += int(got >= 0 and got != 7 + q % kinds)
			left += int(got != 7 + q % kinds)
	return [widest, wrong, left]


func _shift_touch() -> void:
	# (--belt-v2-shift-touch) four items packed near the end, five more behind them 128 apart, all moving. The read of the end belt
	# shows it one item further on: the four move up; those behind weren't late and stay where they are. Off: they move too.
	for on: bool in [false, true]:
		var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
		e.call("set_window", 32)
		var items: Array = []
		var lines: Array = []
		for i in 4:
			items.append_array([901 + (i * 64 + 80) / 256, (i * 64 + 80) % 256, 11 + i, 7, 1])
		for i in 5:
			items.append_array([902 + (i * 128 + 144) / 256, (i * 128 + 144) % 256, 15 + i, 7, 1])
		for i in 6:
			lines.append_array([901 + i, 256, 16, -1 if i == 0 else 900 + i, END_DEAD, SHAPE_STRAIGHT])
		e.call("build", arr(lines), arr(items), 100)
		e.call("set_shift_run", true)
		e.call("set_shift_keep", true)
		e.call("set_bus_fix", 33554432 if on else 0)
		e.call("step_to", 101)
		var before := _touch_places(e)
		e.call("observe", arr(_read(901, 101, [[11, 7, 0, 1], [12, 7, 64, 1], [13, 7, 128, 1], [14, 7, 192, 1]])), 101)
		var after := _touch_places(e)
		var moved := 0
		for u in range(15, 20):
			moved += int(int(after.get(u, -1)) != int(before[u]))
		_check(int(after.get(14, -1)) == 192, "shift-touch %s: the end belt is the game's (%s)" % [on, after])
		_check(moved == (0 if on else 5), "shift-touch %s: %d of the 5 behind moved (%s -> %s)" % [on, moved, before, after])
		_check(int(e.call("wire_stats").get("shifts_touch", -1)) == int(on), "shift-touch %s: counted" % on)
		_check(bool(e.call("ledger_ok")), "shift-touch %s: ledger ok" % on)


func _touch_places(e: RefCounted) -> Dictionary:
	var out := {}
	for i in 6:
		var v: PackedInt64Array = e.call("piece_items", 901 + i)
		for q in range(0, v.size(), 4):
			out[int(v[q])] = i * 256 + int(v[q + 3])
	return out


func _shift_room() -> void:
	# (--belt-v2-shift-room) a moving packed line of 16, one update reads its first belt as the engine has it and its third belt
	# 3 and a half places further back: off tears the belt between them open, on fills the room; a gap that was there stays;
	# with the second belt read too (empty), nothing is put on it
	for c: Array in [[false, false, false], [true, false, false], [true, true, false], [true, false, true]]:
		var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
		e.call("set_window", 32)
		e.call("set_cross_piece_ask", true)  # (as in the client)
		var items: Array = []
		var lines: Array = []
		for i in 16:
			var at := 256 + i * 64 - (128 if c[1] and i < 3 else 0)
			items.append_array([901 + at / 256, at % 256, 11 + i, 7, 1])
		for i in 6:
			lines.append_array([901 + i, 256, 16, -1 if i == 0 else 900 + i, END_DEAD, SHAPE_STRAIGHT])
		e.call("build", arr(lines), arr(items), 100)
		e.call("set_bus_fix", 67108864 if c[0] else 0)
		e.call("set_shift_keep", true)  # (as in the client)
		e.call("step_to", 104)
		var was := _slip_places(e)
		var first: Array = []
		for i in 16:
			if was[i] < 256:
				first.append([11 + i, 7, was[i], 1])
		var third: int = was[3]
		var read: Array = []
		for i in range(3, 16):
			var p := third + (i - 3) * 64 + 224
			if p >= 512 and p < 768:
				read.append([11 + i, 7, p - 512, 1])
		e.call("observe", arr(_read(901, 104, first) + (_read(902, 104, []) if c[2] else []) + _read(903, 104, read)), 104)
		var at := _slip_places(e)
		var gap := 0
		for q in range(1, at.size()):
			gap = maxi(gap, at[q] - at[q - 1])
		var st: Dictionary = e.call("wire_stats")
		var fills: bool = c[0] and not c[1] and not c[2]
		_check(int(st.get("shift_rooms", -1)) == (1 if fills else 0), "shift-room %s: counted (%s)" % [c, st.get("shift_rooms")])
		_check(gap < 128 if fills else gap >= 256, "shift-room %s: largest step %d (%s -> %s)" % [c, gap, was, at])
		if not c[2]:
			_check(at.size() == (19 if fills else 16), "shift-room %s: %d items" % [c, at.size()])
		_check(bool(e.call("ledger_ok")), "shift-room %s: ledger ok" % [c])


func _stand_fill() -> void:
	# (--belt-v2-stand-fill) the game's lane is full and stands; ours has a standing row on its first belt and nothing behind it
	# but the two items a read put on the last belt. The same read again ("same", or "late": it comes 6 ticks after its tick):
	# off, they run off into the empty belts and the hole stays; on, the lane is full up to the row, and when the row goes on it
	# goes along. Nothing is filled when the lane ran: other items of the kind at the same places ("others"), one slot on
	# ("slot"), a little on ("moved"); nor when the belt read has a gap ("loose") or a belt on the way was read empty ("gap")
	var again := {"same": [[31, 0], [32, 64]], "late": [[31, 0], [32, 64]], "others": [[41, 0], [42, 64]], "slot": [[32, 0], [33, 64]],
			"moved": [[31, 0], [32, 64]], "loose": [[31, 0], [32, 96]], "gap": [[31, 0], [32, 64]]}
	for c: Array in [[false, "same"], [true, "same"], [true, "late"], [true, "others"], [true, "slot"], [true, "moved"], [true, "loose"], [true, "gap"]]:
		var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
		e.call("set_window", 32)
		var lines: Array = []
		for i in 6:
			lines.append_array([901 + i, 256, 16, -1 if i == 0 else 900 + i, END_DEAD, SHAPE_STRAIGHT])
		e.call("build", arr(lines), arr([901, 0, 11, 7, 1, 901, 64, 12, 7, 1, 901, 128, 13, 7, 1, 901, 192, 14, 7, 1]), 100)
		e.call("set_bus_fix", 134217728 if c[0] else 0)
		e.call("step_to", 104)
		var second: Array = []
		for p: Array in again[c[1]]:
			second.append([p[0], 7, p[1], 1])
		var first: Array = [[31, 7, 8 if c[1] == "moved" else 0, 1], [32, 7, 96 if c[1] == "loose" else (72 if c[1] == "moved" else 64), 1]]
		e.call("observe", arr(_read(906, 104, first)), 104)
		e.call("step_to", 116 if c[1] == "late" else 110)
		var said: Array = _read(904, 109, []) if c[1] == "gap" else []
		e.call("observe", arr(said + _read(906, 110, second)), 116 if c[1] == "late" else 110)
		e.call("step_to", 120)
		var at := _slip_places(e)
		var gap := 0
		for q in range(1, at.size()):
			gap = maxi(gap, at[q] - at[q - 1])
		var fills: bool = c[0] and c[1] in ["same", "late"]
		var st: Dictionary = e.call("wire_stats")
		_check(int(st.get("stand_fills", -1)) == int(fills), "stand-fill %s: counted (%s)" % [c, st.get("stand_fills")])
		_check(gap == 64 and at.size() == 22 if fills else gap > 500, "stand-fill %s: largest step %d, %d items (%s)" % [c, gap, at.size(), at])
		if fills:
			e.call("take", 121, 11, 901)
			e.call("step_to", 130)
			var on := _slip_places(e)
			_check(on.size() == 21 and on[20] == 1280, "stand-fill %s: goes along when the row goes on (%s)" % [c, on])
		_check(bool(e.call("ledger_ok")), "stand-fill %s: ledger ok" % [c])


func _stand_fill_not() -> void:
	# (--belt-v2-stand-fill) what stands with nothing ahead of it: at a belt a circuit or frost stopped ("stopped", told at the
	# update's tick, after the read's), also when it runs again by the second read ("runs again") and when it stopped before
	# with the lanes ("held"); and at the end of a line that a belt was built onto since, a read from before it coming after
	# ("built"). The room there is a real gap: it stays. "restart": the row ahead went on after the second read and before it
	# came: filled as it was at the read's tick, and all of it goes along
	for c: String in ["stopped", "runs again", "held", "built", "restart"]:
		var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
		e.call("set_window", 32)
		var lines: Array = []
		for i in 6:
			if c != "built" or i != 4:
				lines.append_array([901 + i, 256, 16, -1 if i == 0 or (c == "built" and i == 5) else 900 + i, END_DEAD, SHAPE_STRAIGHT])
		e.call("build", arr(lines), arr([901, 0, 11, 7, 1, 901, 64, 12, 7, 1, 901, 128, 13, 7, 1, 901, 192, 14, 7, 1]), 100)
		e.call("set_bus_fix", 134217728)
		if c in ["runs again", "held"]:
			e.call("schedule", arr([9, 101, 904, 1, 0, 0, 0, 0]))
		e.call("step_to", 104)
		var row: Array = [[31, 7, 0, 1], [32, 7, 64, 1]]
		e.call("observe", arr(_read(906, 104, row)), 104)
		e.call("step_to", 109)
		if c == "built":
			e.call("patch", arr([905, 256, 16, 904, END_DEAD, SHAPE_STRAIGHT, 906, 256, 16, 905, END_DEAD, SHAPE_STRAIGHT]), arr([]), arr([]), arr([905]), 109)
		if c == "restart":
			e.call("take", 112, 11, 901)
		e.call("step_to", 116 if c == "restart" else 110)
		if c == "stopped":
			e.call("schedule", arr([9, 110, 904, 1, 0, 0, 0, 0]))
		elif c == "runs again":
			e.call("schedule", arr([9, 110, 904, 0, 0, 0, 0, 0]))
		e.call("observe", arr(_read(906, 110 if c == "restart" else 108, row)), 116 if c == "restart" else 110)
		var st: Dictionary = e.call("wire_stats")
		_check(int(st.get("stand_fills", -1)) == int(c == "restart"), "stand-fill not, %s: counted (%s)" % [c, st.get("stand_fills")])
		e.call("step_to", 130)
		var at := _slip_places(e)
		var gap := 0
		for q in range(1, at.size()):
			gap = maxi(gap, at[q] - at[q - 1])
		_check(at.size() == (21 if c == "restart" else 6), "stand-fill not, %s: %d items (%s)" % [c, at.size(), at])
		if c == "restart":
			_check(gap == 64, "stand-fill not, restart: largest step %d (%s)" % [gap, at])
		_check(bool(e.call("ledger_ok")), "stand-fill not, %s: ledger ok" % c)


func _slip_places(e: RefCounted) -> Array:
	var out: Array = []
	for i in 6:
		var v: PackedInt64Array = e.call("piece_items", 901 + i)
		for q in range(0, v.size(), 4):
			out.append(i * 256 + int(v[q + 3]))
	out.sort()
	return out


func _read_slip_real() -> void:
	# (--belt-v2-read-slip) lines that really changed. The belt read must hold what the game has on it (ids, kinds, within an
	# item's length of the place) and no other belt may lose or gain a place because of a rename
	for c: Array in [
		# an inserter took two items off the second belt, the line behind closed up and is in a step; the first belt, read at the
		# same tick, still has its names: they stay
		["taken ahead", [], _read(901, 110, [[11, 7, 0, 1], [12, 7, 64, 1], [13, 7, 128, 1], [14, 7, 192, 1]]),
				903, [[21, 7, 16, 1], [22, 7, 80, 1], [23, 7, 144, 1], [24, 7, 208, 1]], 1],
		# another item in between, of another kind
		["another kind", [], [], 902, [[17, 7, 48, 1], [99, 8, 112, 1], [18, 7, 176, 1], [19, 7, 240, 1]], 1],
		# taken by hand from the belt itself: a gap in the read, on a line that is full here, and on one with its own gap
		["a real gap", [], [], 902, [[17, 7, 48, 1], [18, 7, 112, 1], [21, 7, 240, 1]], 0],
		["a gap in both", [6], [], 902, [[18, 7, 48, 1], [19, 7, 112, 1], [21, 7, 240, 1]], 0],
	]:
		var e := _slip_line(true, c[1])
		var before := _slip_ids(e).size()
		e.call("observe", arr((c[2] as Array) + _read(int(c[3]), 110, c[4])), 110)
		_check(int(e.call("wire_stats").get("read_slips", -1)) == int(c[5]), "read-slip real, %s: taken for names only %d" % [c[0], c[5]])
		if c[5] == 0:
			var off := _slip_line(false, c[1])
			off.call("observe", arr((c[2] as Array) + _read(int(c[3]), 110, c[4])), 110)
			_check(_slip_ids(e) == _slip_ids(off), "read-slip real, %s: as with the switch off" % c[0])
			continue
		var v: PackedInt64Array = e.call("piece_items", int(c[3]))
		var right: bool = v.size() == (c[4] as Array).size() * 4
		for q in (c[4] as Array).size() if right else 0:
			var it: Array = c[4][q]
			right = right and int(v[q * 4]) == it[0] and int(v[q * 4 + 1]) == it[1] and absi(int(v[q * 4 + 3]) - int(it[2])) < 64
		_check(right, "read-slip real, %s: the belt read is the game's (%s)" % [c[0], v])
		_check(_slip_ids(e).size() == before, "read-slip real, %s: no place lost or gained (%s)" % [c[0], _slip_ids(e)])
		if c[0] == "taken ahead":
			_check(_slip_ids(e).slice(0, 4) == [11, 12, 13, 14], "read-slip real, taken ahead: the first belt's names stay")
		_check(bool(e.call("ledger_ok")), "read-slip real, %s: ledger ok" % c[0])
	# two taken with no read further ahead to tell: renamed (the read can't be told from late names), and right again, nothing
	# too many, once the line's other belts are read
	var e := _slip_line(true)
	e.call("observe", arr(_read(903, 110, [[21, 7, 16, 1], [22, 7, 80, 1], [23, 7, 144, 1], [24, 7, 208, 1]])), 110)
	e.call("step_to", 112)
	var ids: Array = [11, 12, 13, 14, 15, 16]
	ids.append_array(range(19, 35))
	var truth: Array = []
	for i in 6:
		var on_belt: Array = []
		for q in range(i * 4, mini(i * 4 + 4, ids.size())):
			on_belt.append([ids[q], 7, (q % 4) * 64, 1])
		truth.append_array(_read(901 + i, 112, on_belt))
	e.call("observe", arr(truth), 112)
	_check(_slip_ids(e) == ids, "read-slip real, unseen: right after the next reads (%s)" % [_slip_ids(e)])
	_check(bool(e.call("ledger_ok")), "read-slip real, unseen: ledger ok")


func _creep_rule() -> void:
	# (--belt-v2-creep-budget) a full lane leading out stood, then its walls name the same front item nearer the end. A yellow
	# one 4 on in 6 ticks creeps: it goes those 4 and stands. A blue one 16 on ran two items and 16 (the wall keeps the name
	# till the next read): it must run on, as with the rule off. Without that, undergrounds and side-loads had twice the holes
	for c: Array in [[8, 44, true, true], [24, 32, true, false], [24, 32, false, false], [24, 44, true, true]]:
		var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
		e.call("set_window", 32)
		e.call("set_creep_budget", c[2])
		var items: Array = []
		for i in 16:
			items.append_array([901 + i / 4, 48 + (i % 4) * 64, 11 + i, 7, 1])
		e.call("build", arr([901, 256, c[0], -1, END_SINK, SHAPE_STRAIGHT, 902, 256, c[0], 901, END_DEAD, SHAPE_STRAIGHT,
				903, 256, c[0], 902, END_DEAD, SHAPE_STRAIGHT, 904, 256, c[0], 903, END_DEAD, SHAPE_STRAIGHT]), arr(items), 100)
		for t: int in [100, 106, 112]:
			e.call("step_to", t)
			e.call("observe", arr([OBS_WALL, 901, t, 11, 48]), t)
		var held := (e.call("piece_items", 901) as PackedInt64Array).duplicate()
		e.call("step_to", 118)
		e.call("observe", arr([OBS_WALL, 901, 118, 11, c[1]]), 118)
		e.call("step_to", 136)
		var v: PackedInt64Array = e.call("piece_items", 901)
		var st: Dictionary = e.call("wire_stats")
		_check(held.size() >= 4 and int(held[0]) == 11, "creep rule %s: held before (%s)" % [c, held])
		_check(v.size() >= 4 and (int(v[0]) == 11) == bool(c[3]), "creep rule %s: %s (%s)" % [c, "goes a bit and stands" if c[3] else "runs on", v])
		_check(int(st.get("creep_lets", -1)) == (1 if c[3] else 0) and int(st.get("creep_runs", -1)) == (1 if c[2] and not c[3] else 0),
				"creep rule %s: counted (%s, %s)" % [c, st.get("creep_lets"), st.get("creep_runs")])


func _row_with_hint() -> void:
	# (--belt-v2-row-hint-fronts) the bridge ends a side's rows with a row of no fronts beside the hint of a crossing: off lets
	# both inputs go, on holds the fronts the hint names
	for on: bool in [false, true]:
		var e := _side([[IN0, 5, 21, 7, 1], [IN1, 5, 22, 7, 1]])
		e.call("set_bus_fix", 524288 if on else 0)
		e.call("step_to", 110)
		e.call("observe", arr([OBS_HINT, UNIT_SIDE, 110, 0, 0, 21, 22, OBS_ROW, UNIT_SIDE, 110, 100, 0, 0]), 110)
		_check(_open_holds(e) == (2 if on else 0), "row-hint-fronts=%s: %d open holds" % [on, _open_holds(e)])
		_check(int(e.call("wire_stats").get("row_hint_fronts", -1)) == (1 if on else 0), "row-hint-fronts=%s counted" % on)
		# a row of no fronts at another tick than the hint's still lets them go
		e.call("observe", arr([OBS_ROW, UNIT_SIDE, 116, 112, 0, 0]), 116)
		_check(_open_holds(e) == 0, "row-hint-fronts=%s: a later empty row ends the holds" % on)
	# (--belt-v2-row-teach) the engine has 20 ahead of the front a row names: off leaves it, on lets it cross as a hint would
	for on: bool in [false, true]:
		var e := _side([[IN0, 5, 20, 7, 1], [IN0, 69, 21, 7, 1]])
		e.call("set_bus_fix", 1048576 if on else 0)
		e.call("step_to", 110)
		e.call("observe", arr([OBS_ROW, UNIT_SIDE, 110, 100, 21, 0]), 110)
		var fates := _calls(e).filter(func(c: Dictionary) -> bool: return c.kind == CALL_FATE and c.uid == 20)
		_check(fates.size() == (1 if on else 0), "row-teach=%s: %d fates of the item ahead" % [on, fates.size()])


func _row_fates() -> void:
	for mode: int in [0, 1024, 1024 | 2048]:
		var e := _side([[IN0, 5, 21, 7, 1], [IN0, 69, 22, 7, 1], [IN0, 133, 23, 7, 1]])
		e.call("set_hold_keep_any", true)
		e.call("set_bus_fix", mode)
		e.call("step_to", 110)
		e.call("observe", arr([OBS_ROW, UNIT_SIDE, 110, 100, 21, 0]), 110)
		_calls(e)
		# the side still stands, its front now 23: 21 and 22 crossed since the last row
		e.call("observe", arr([OBS_ROW, UNIT_SIDE, 116, 100, 23, 0]), 116)
		var calls := _calls(e)
		var fates := calls.filter(func(c: Dictionary) -> bool: return c.kind == CALL_FATE)
		var uids := fates.map(func(c: Dictionary) -> int: return int(c.uid))
		var holds := calls.filter(func(c: Dictionary) -> bool: return c.kind == CALL_HOLD or c.kind == CALL_END_HOLD)
		_check(holds.is_empty(), "row-fates %d: the hold goes on (%s)" % [mode, calls])
		var n := int(e.call("wire_stats").get("row_fates", 0))
		if mode == 0:
			_check(fates.is_empty() and n == 0, "row-fates off: no fates (%s)" % [calls])
		else:
			_check(uids == [21, 22] and n == 2, "row-fates %d: 21 and 22 fated, not 23 (%s)" % [mode, calls])
		_check(bool(e.call("ledger_ok")), "row-fates %d: ledger ok" % [mode])


## (bus round 22, --belt-v2-row-holds=front) three checks that fail with BUS_ROW_HOLDS off and pass with it on:
## 1. set_junctions preserves wire open_holds (including across side index shifts), and OBS_ROW ends all open holds.
## 2. OBS_ROW front change releases the old front at `since` while holding the new front from `since` without a burst.
## 3. OBS_READ with gone==true still keeps a matching front hold.
func _row_holds() -> void:
	# 1. set_junctions preserves open_holds + OBS_ROW ends all open holds (no zombie)
	for on: bool in [false, true]:
		var e := _side([[IN0, 5, 21, 7, 1]])
		e.call("set_bus_fix", 4096 if on else 0)
		e.call("step_to", 110)
		e.call("observe", arr([OBS_ROW, UNIT_SIDE, 110, 105, 21, 0]), 110)
		_check(int(e.call("wire_stats")["open_holds"]) == 1 and _open_holds(e) == 1,
				"row-holds %s: initial hold open" % [on])
		# re-send junctions with another side inserted at index 0 so our side moves to index 1
		e.call("set_junctions", arr([
			1, 99, 0, 991, 992, 993, 994, -1, -1, 0, 2,
			1, 100, 0, IN0, IN1, OUT0, OUT1, -1, -1, 0, 2]))
		var oh_after := int(e.call("wire_stats")["open_holds"])
		_check(oh_after == (1 if on else 0),
				"row-holds %s: open_holds across set_junctions (got %d)" % [on, oh_after])
		_calls(e)
		e.call("observe", arr([OBS_ROW, UNIT_SIDE, 116, 105, 21, 0]), 116)
		var sf1: PackedInt64Array = e.call("side_info", 1)
		var eng_open := 0
		for q in range(19, sf1.size(), 4):
			if int(sf1[q + 2]) < 0:
				eng_open += 1
		_check(eng_open == (1 if on else 2),
				"row-holds %s: open holds after same-front row post-set_junctions (got %d)" % [on, eng_open])
		e.call("observe", arr([OBS_ROW, UNIT_SIDE, 122, 118, 0, 0]), 122)
		sf1 = e.call("side_info", 1)
		eng_open = 0
		for q in range(19, sf1.size(), 4):
			if int(sf1[q + 2]) < 0:
				eng_open += 1
		_check(eng_open == (0 if on else 1),
				"row-holds %s: open holds after f=0 row (got %d)" % [on, eng_open])
		_check(bool(e.call("ledger_ok")), "row-holds %s part1: ledger ok" % [on])

	# 2. OBS_ROW front change releases old front at `since` while holding new front from `since` without a burst
	for on: bool in [false, true]:
		var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
		e.call("set_window", 32)
		e.call("set_calls_log", false)
		e.call("set_calls_log", true)
		e.call("set_hold_end_all", true)
		e.call("set_hold_keep_any", true)
		e.call("set_bus_fix", 4096 if on else 0)
		var flat := PackedInt64Array()
		for k in [IN0, IN1]:
			flat.append_array(arr([k, 179, 8, -1, END_OBSERVED, SHAPE_SPLITTER]))
		for k in [OUT0, OUT1]:
			flat.append_array(arr([k, 128, 8, -1, END_DEAD, SHAPE_SPLITTER]))
		var its := arr([IN0, 40, 21, 7, 1, IN0, 104, 22, 7, 1, IN0, 168, 23, 7, 1])
		e.call("build", flat, its, 100)
		# MODE_RULE (0): the splitter crosses on its own unless held
		e.call("set_junctions", arr([1, 100, 0, IN0, IN1, OUT0, OUT1, -1, -1, 0, 0]))
		e.call("step_to", 105)
		e.call("observe", arr([OBS_ROW, UNIT_SIDE, 105, 101, 21, 0]), 105)
		e.call("step_to", 120)
		var before_in: PackedInt64Array = e.call("piece_items", IN0)
		_check(before_in.size() >= 4 and int(before_in[0]) == 21,
				"row-holds %s: 21 held at IN0 before front change (got %s)" % [on, before_in])
		# Front changes from 21 to 22 with since=112: 21 should cross after 112 while 22 stays held (no burst)
		e.call("observe", arr([OBS_ROW, UNIT_SIDE, 120, 112, 22, 0]), 120)
		e.call("step_to", 135)
		var after_in: PackedInt64Array = e.call("piece_items", IN0)
		var out0_its: PackedInt64Array = e.call("piece_items", OUT0)
		var out1_its: PackedInt64Array = e.call("piece_items", OUT1)
		var crossed := out0_its.size() / 4 + out1_its.size() / 4
		if on:
			_check(crossed == 1 and after_in.size() == 8 and int(after_in[0]) == 22 and int(after_in[4]) == 23,
					"row-holds front: 21 crossed, 22 held without burst (crossed=%d in=%s)" % [crossed, after_in])
		else:
			_check(crossed == 0 and after_in.size() == 12 and int(after_in[0]) == 21,
					"row-holds off: hold_keep_any kept 21 stuck (crossed=%d in=%s)" % [crossed, after_in])
		_check(bool(e.call("ledger_ok")), "row-holds %s part2: ledger ok" % [on])

	# 3. OBS_READ with gone==true keeps a matching front hold
	for on: bool in [false, true]:
		var e := _side([[IN0, 0, 20, 7, 1], [IN0, 64, 21, 7, 1]])
		e.call("set_hold_end_all", true)
		e.call("set_hold_keep_any", false)
		e.call("set_bus_fix", 4096 if on else 0)
		e.call("step_to", 110)
		e.call("observe", arr([OBS_ROW, UNIT_SIDE, 110, 105, 21, 0]), 110)
		_calls(e)
		# Engine still has 20 ahead of 21, read shows only 21 (so gone==true for 20, and read front == 21)
		e.call("observe", arr(_read(IN0, 116, [[21, 7, 40, 1]])), 116)
		var calls := _calls(e)
		var ends := calls.filter(func(c: Dictionary) -> bool: return c.kind == CALL_END_HOLD)
		var ws: Dictionary = e.call("wire_stats")
		if on:
			_check(ends.is_empty() and int(ws["open_holds"]) == 1 and int(ws["hold_kept_reads"]) == 1,
					"row-holds front: gone==true kept matching front hold (ends=%s ws=%s)" % [ends, ws])
		else:
			_check(ends.size() == 1 and int(ws["open_holds"]) == 0,
					"row-holds off: gone==true ended hold (ends=%s ws=%s)" % [ends, ws])
		_check(bool(e.call("ledger_ok")), "row-holds %s part3: ledger ok" % [on])
	var reset_e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	reset_e.call("set_hold_end_all", false)
	reset_e.call("set_hold_keep_any", false)


## (--belt-v2-row-mid) a row's old front is released between its `since` and the row's tick: 0 = at `since` (before), a span
## within 12 ticks takes the share, a longer span (a stall, rewind or resync) and since >= tick keep the old end.
func _row_mid() -> void:
	var cases := [
		[0, 118, 122, 118],
		[25, 118, 122, 119],
		[50, 118, 122, 120],
		[25, 118, 130, 118 + 3],
		[25, 100, 140, 140],  # window=32 at t=140 -> ring_min=109; since=100 expired, honest fallback ends at t=140
		[25, 122, 122, 122],
	]
	for c: Array in cases:
		var e := _side([[IN0, 5, 21, 7, 1]])
		e.call("set_bus_fix", 4096)
		e.call("set_row_mid", int(c[0]))
		e.call("step_to", 110)
		e.call("observe", arr([OBS_ROW, UNIT_SIDE, 110, 105, 21, 0]), 110)
		_calls(e)
		e.call("step_to", int(c[2]))
		e.call("observe", arr([OBS_ROW, UNIT_SIDE, int(c[2]), int(c[1]), 0, 0]), int(c[2]))
		var ends := _calls(e).filter(func(x: Dictionary) -> bool: return x.kind == CALL_END_HOLD)
		_check(ends.size() == 1 and ends[0].a == int(c[3]),
				"row-mid %d since %d tick %d: hold ends at %d (got %s)" % [c[0], c[1], c[2], c[3], ends])


## (--belt-v2-row-since-max) a row that last saw the old front long ago lets it go at most that many ticks before the row
## (0 = at `since`, before); a younger one as the row says; row-mid takes its share of what is left.
func _row_since_max() -> void:
	var cases := [
		[0, 0, 112, 136, 112],
		[6, 0, 112, 136, 130],
		[6, 0, 132, 136, 132],
		[6, 50, 112, 136, 133],
	]
	for c: Array in cases:
		var e := _side([[IN0, 5, 21, 7, 1]])
		e.call("set_bus_fix", 4096)
		e.call("set_row_since_max", int(c[0]))
		e.call("set_row_mid", int(c[1]))
		e.call("step_to", 110)
		e.call("observe", arr([OBS_ROW, UNIT_SIDE, 110, 105, 21, 0]), 110)
		_calls(e)
		e.call("step_to", int(c[3]))
		e.call("observe", arr([OBS_ROW, UNIT_SIDE, int(c[3]), int(c[2]), 0, 0]), int(c[3]))
		var ends := _calls(e).filter(func(x: Dictionary) -> bool: return x.kind == CALL_END_HOLD)
		_check(ends.size() == 1 and ends[0].a == int(c[4]),
				"row-since-max %d mid %d since %d tick %d: hold ends at %d (got %s)" % [c[0], c[1], c[2], c[3], c[4], ends])


func _sh() -> void:
	var e := _side([[IN0, 5, 21, 7, 1]])
	e.call("step_to", 110)
	# a read of the input at 110, then an sh at 140: the read is replayed at 140, then the input holds
	var its: PackedInt64Array = e.call("piece_items", IN0)
	e.call("observe", arr(_read(IN0, 110, [[21, 7, int(its[3]), 1]])), 110)
	_calls(e)
	var res: PackedInt64Array = e.call("observe", arr([OBS_HELD, IN0, 140]), 140)
	var calls := _calls(e)
	var holds := calls.filter(func(c: Dictionary) -> bool: return c.kind == CALL_HOLD)
	_check(holds.size() == 1 and holds[0].half == 0 and holds[0].a == 140 and holds[0].b == OPEN, "sh: an open hold from its tick: %s" % [calls])
	_check(int(e.call("wire_stats")["replayed_sh"]) == 1, "the last read was replayed")
	_check(_outcomes(res).has(OUT_HOLD) and _outcomes(res).size() == 2, "the replay and the hold are two observations: %s" % [_outcomes(res)])
	# A mixed splitter can go far without ever having sent a packed row.
	# The bridge releases its unnamed input hold at the transition tick.
	e.call("set_bus_fix", 4096 | 8192)
	e.call("observe", arr([OBS_ROW, UNIT_SIDE, 152, 152, 0, 0]), 152)
	var ended := _calls(e).filter(func(c: Dictionary) -> bool: return c.kind == CALL_END_HOLD)
	_check(ended.size() == 1 and ended[0].half == 0 and ended[0].a == 152, "far transition releases input once")
	_check(int(e.call("wire_stats")["open_holds"]) == 0, "far transition clears the unnamed hold")


func _absent_out() -> void:
	# the engine crossed item 31 from input 0 (speed 8) into output 0 (speed 16: a tier change, so two lines and a hand-over)
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e.call("set_window", 32)
	e.call("set_det_split", false)
	e.call("set_calls_log", false)
	e.call("set_calls_log", true)
	var pieces := arr([IN0, 179, 8, OUT0, END_DEAD, SHAPE_SPLITTER, OUT0, 128, 16, -1, END_DEAD, SHAPE_SPLITTER,
			IN1, 179, 8, -1, END_OBSERVED, SHAPE_SPLITTER, OUT1, 128, 8, -1, END_DEAD, SHAPE_SPLITTER])
	e.call("build", pieces, arr([IN0, 20, 31, 7, 1]), 100)
	e.call("set_junctions", arr([1, 100, 0, IN0, IN1, OUT0, OUT1, -1, -1, 0, 0]))
	e.call("step_to", 112)
	var out_items: PackedInt64Array = e.call("piece_items", OUT0)
	_check(out_items.size() == 4 and int(out_items[0]) == 31, "the item crossed into output 0 by tick 112: %s" % [out_items])
	if out_items.size() != 4:
		return
	# the game read output 0 at tick 112 and has nothing on it: the item had not crossed yet
	var res: PackedInt64Array = e.call("observe", arr(_read(OUT0, 112, [])), 112)
	var calls := _calls(e)
	var holds := calls.filter(func(c: Dictionary) -> bool: return c.kind == CALL_HOLD)
	_check(holds.size() == 1 and holds[0].half == 0 and holds[0].b == 124, "ABSENT_OUT: a hold on input 0 until tick + 12: %s" % [calls])
	_check(int(e.call("wire_stats")["ev_absent_out"]) == 1, "ev_absent_out counted")
	var in_items: PackedInt64Array = e.call("piece_items", IN0)
	var junction_rules: bool = e.call("engine_has_junctions")
	if junction_rules:
		_check(in_items.size() == 4 and int(in_items[0]) == 31, "(engine rules) the item is back on the input: %s" % [in_items])
	else:
		# the fall-back: taken at the output, put at the input's front
		_check(in_items.size() == 4 and int(in_items[0]) == 31 and int(in_items[3]) == 0, "(stub) the item is put back at the input's front: %s %s" % [in_items, _outcomes(res)])
		_check(int(e.call("wire_stats")["teleports"]) == 1, "(stub) one teleport counted")
		_check(e.call("piece_items", OUT0).size() == 0, "(stub) none left on the output")
	_check(bool(e.call("ledger_ok")), "ledger ok after a send-back")
	# the read shows the crossed item at its place under another id (a filling loader's provisional id the game named):
	# present, no send-back (--belt-v2-absent-place); with the rule off, track B's id-only rule sends it back
	for by_place: bool in [true, false]:
		e = ClassDB.instantiate("BeltLinesNative")
		e.call("set_window", 32)
		e.call("set_calls_log", false)
		e.call("set_calls_log", true)
		e.call("set_absent_by_place", by_place)
		e.call("build", pieces, arr([IN0, 20, 31, 7, 1]), 100)
		e.call("set_junctions", arr([1, 100, 0, IN0, IN1, OUT0, OUT1, -1, -1, 0, 0]))
		e.call("step_to", 112)
		var at: PackedInt64Array = e.call("piece_items", OUT0)
		if at.size() != 4:
			_check(false, "absent-by-place: the item crossed: %s" % [at])
			continue
		# piece_items is [uid, kind, stack, pos]; a read's item is [uid, kind, pos, stack]
		e.call("observe", arr(_read(OUT0, 112, [[9031, int(at[1]), int(at[3]), int(at[2])]])), 112)
		var n_abs := int(e.call("wire_stats")["ev_absent_out"])
		if by_place:
			_check(n_abs == 0, "absent-by-place on: the same item under another id at its place is no send-back (%d)" % n_abs)
		else:
			_check(n_abs == 1, "absent-by-place off: id-only, a send-back (%d)" % n_abs)
	# AT_FRONT: the item is at input 0's front by a hint, the engine has it on the output
	e = ClassDB.instantiate("BeltLinesNative")
	e.call("set_window", 32)
	e.call("set_det_split", false)
	e.call("set_calls_log", false)
	e.call("set_calls_log", true)
	e.call("build", pieces, arr([IN0, 20, 31, 7, 1]), 100)
	e.call("set_junctions", arr([1, 100, 0, IN0, IN1, OUT0, OUT1, -1, -1, 0, 0]))
	e.call("step_to", 112)
	res = e.call("observe", arr([OBS_HINT, UNIT_SIDE, 112, 0, 0, 31, 0]), 112)
	calls = _calls(e)
	_check(_outcomes(res) == [OUT_BACK] and calls.size() == 1 and calls[0].kind == CALL_HOLD and calls[0].half == 0 and calls[0].b == 112 and calls[0].a < 112,
			"AT_FRONT of an item the engine crossed: a hold from its crossing to the hint: %s %s" % [_outcomes(res), calls])
	# the same item sent back twice in a row asks for the lanes round the side
	e.call("observe", arr([OBS_HINT, UNIT_SIDE, 113, 0, 0, 31, 0]), 113)
	var asks: PackedInt64Array = e.call("take_wire_asks")
	_check(asks.size() == 4 and asks.has(IN0) and asks.has(OUT1), "a second send-back of one item asks for the four lanes: %s" % [asks])


func _switches() -> void:
	var e := _side([[OUT1, 40, 11, 7, 1]])
	e.call("set_hints", false)
	e.call("step_to", 110)
	e.call("observe", arr([OBS_HINT, UNIT_SIDE, 110, 11, 0, 0, 0]), 110)
	_check(_calls(e).is_empty(), "--belt-v2-hints=off: no call")
	e = _side([[OUT0, 20, 11, 7, 1]])
	e.call("set_relabel", false)
	e.call("step_to", 110)
	var its: PackedInt64Array = e.call("piece_items", OUT0)
	var res: PackedInt64Array = e.call("observe", arr(_read(OUT0, 110, [[91, 7, int(its[3]), 1]])), 110)
	_check(_outcomes(res) != [OUT_RELABEL] and _outcomes(res) != [OUT_SAME], "--belt-v2-relabel=off: M1's compare (got %s)" % [_outcomes(res)])
	e = _side([[OUT1, 40, 11, 7, 1]], false)
	e.call("step_to", 110)
	res = e.call("observe", arr([OBS_HINT, UNIT_SIDE, 110, 11, 0, 0, 0]), 110)
	_check(_calls(e).is_empty(), "no junction table: the hint is nothing")


func _sink_quiet() -> void:
	# a lane leading out (END_SINK, a belt) and a loader's lane: observed once at tick 100, then 10 ticks on
	for loader in [false, true]:
		var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
		e.call("set_window", 32)
		var shape := SHAPE_LOADER if loader else SHAPE_STRAIGHT
		e.call("build", arr([900, 256, 8, -1, END_SINK, shape]), arr([900, 100, 41, 7, 1]), 100)
		e.call("set_sink_quiet", 18)
		e.call("set_sink_quiet_out", 7)
		e.call("observe", arr([OBS_WALL, 900, 100, 41, 100]), 100)
		e.call("observe", PackedInt64Array(), 110)
		var st: Dictionary = e.call("wire_stats")
		if loader:
			_check(int(st["sink_holds"]) == 0, "a loader's front keeps the 18-tick quiet (10 ticks: no hold yet)")
		else:
			_check(int(st["sink_holds"]) == 1, "a lane leading out is held after 7 quiet ticks (got %d)" % int(st["sink_holds"]))


## A moving express ring (pieces 20..23, cut at 20) with two items near the front and two far behind them; a read of
## piece 20 at tick 2 has the front two 8 further back. Returns uid -> line place after the read.
func _ring_shift_case(mode: int) -> Dictionary:
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e.call("set_window", 32)
	var flat := PackedInt64Array()
	for k in [20, 21, 22, 23]:
		flat.append_array(arr([k, 256, 24, 23 if k == 20 else k - 1, END_DEAD, SHAPE_STRAIGHT]))
	e.call("build", flat, arr([20, 150, 1, 1, 1, 20, 214, 2, 1, 1, 22, 100, 3, 1, 1, 23, 200, 4, 1, 1]), 0)
	e.call("set_ring_shift", mode)
	e.call("step_to", 2)
	var res: PackedInt64Array = e.call("observe", arr(_read(20, 2, [[1, 1, 150 - 48 + 8, 1], [2, 1, 214 - 48 + 8, 1]])), 2)
	var out := {"outcomes": _outcomes(res)}
	var li: PackedInt64Array = e.call("line_items", 0)
	for q in range(0, li.size(), 3):
		out[int(li[q])] = int(li[q + 1])
	return out


func _ring_shift() -> void:
	var tail := _ring_shift_case(0)
	var run := _ring_shift_case(1)
	_check(tail["outcomes"].has(OUT_SHIFT) and run["outcomes"].has(OUT_SHIFT), "ring read is a shift: %s %s" % [tail, run])
	_check(run.get(1) == 110 and run.get(2) == 174 and tail.get(1) == 110, "the read's items moved 8 back: %s %s" % [tail, run])
	_check(run.get(3) == 512 + 100 - 48 and run.get(4) == 768 + 200 - 48, "run: the far items keep their places: %s" % [run])
	_check(tail.get(3) == 512 + 100 - 48 + 8, "tail (before): the far items moved too: %s" % [tail])


## The same ring, a read of piece 21 with a third item 64 ahead of its two (on piece 20); the read has the two 4 further on.
func _ring_ahead_case(mode: int) -> Dictionary:
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e.call("set_window", 32)
	var flat := PackedInt64Array()
	for k in [20, 21, 22, 23]:
		flat.append_array(arr([k, 256, 24, 23 if k == 20 else k - 1, END_DEAD, SHAPE_STRAIGHT]))
	e.call("build", flat, arr([20, 250, 5, 1, 1, 21, 58, 1, 1, 1, 21, 122, 2, 1, 1, 23, 200, 4, 1, 1]), 0)
	e.call("set_ring_shift", mode)
	e.call("step_to", 2)
	var res: PackedInt64Array = e.call("observe", arr(_read(21, 2, [[1, 1, 58 - 48 - 4, 1], [2, 1, 122 - 48 - 4, 1]])), 2)
	var out := {"outcomes": _outcomes(res)}
	var li: PackedInt64Array = e.call("line_items", 0)
	for q in range(0, li.size(), 3):
		out[int(li[q])] = int(li[q + 1])
	return out


func _ring_shift_ahead() -> void:
	var run := _ring_ahead_case(1)
	var both := _ring_ahead_case(3)
	_check(both.get(1) == 256 + 6 and both.get(2) == 256 + 70 and run.get(1) == 256 + 6, "the read's items moved 4 on: %s %s" % [run, both])
	_check(both.get(5) == 250 - 48 - 4, "both: the packed item ahead moved with them: %s" % [both])
	_check(run.get(5) == 250 - 48, "run (round 1): the item ahead stayed: %s" % [run])
	_check(both.get(4) == 768 + 200 - 48, "both: the far item behind kept its place: %s" % [both])


## (track round 4, --belt-v2-new-backdate) a read's one item new to a flowing line with no drop place known is put
## that many ticks back upstream at the line's speed, kept when the read then agrees (off: put on the read's tick).
func _new_backdate_case(ticks: int, elsewhere := false, any := false) -> Array:
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e.call("set_window", 32)
	var flat := PackedInt64Array()
	flat.append_array(arr([30, 256, 24, -1, END_DEAD, SHAPE_STRAIGHT]))
	flat.append_array(arr([31, 256, 24, 30, END_DEAD, SHAPE_STRAIGHT]))
	flat.append_array(arr([32, 256, 24, 31, END_DEAD, SHAPE_STRAIGHT]))
	var items := arr([30, 20, 1, 1, 1])
	if elsewhere:
		# (another line, standing: item 7 is the engine's already, as one a merge or side-load brings)
		flat.append_array(arr([40, 256, 0, -1, END_DEAD, SHAPE_STRAIGHT]))
		items.append_array(arr([40, 100, 7, 1, 1]))
	e.call("build", flat, items, 0)
	e.call("set_new_backdate", ticks)
	if e.has_method("set_new_backdate_any"):
		e.call("set_new_backdate_any", any)
	e.call("step_to", 10)
	e.call("observe", arr(_read(31, 10, [[7, 1, 50, 1]])), 10)
	var li: PackedInt64Array = e.call("line_items", 0)
	var at := -1
	for q in range(0, li.size(), 3):
		if int(li[q]) == 7:
			at = int(li[q + 1])
	return [int((e.call("wire_stats") as Dictionary).get("new_backdated", -1)), at]


func _new_backdate() -> void:
	var on := _new_backdate_case(12)
	var off := _new_backdate_case(0)
	_check(on[0] == 1 and on[1] == 256 + 50, "new backdate 12: the new item put 12 ticks back, at the read's place now: %s" % [on])
	_check(off[0] == 0 and off[1] == 256 + 50, "new backdate off: put on the read's tick: %s" % [off])
	# (--belt-v2-new-backdate-only) an item the engine has on another line is not back-dated (new), as round 4 (any)
	var known := _new_backdate_case(12, true)
	var known_any := _new_backdate_case(12, true, true)
	_check(known[0] == 0, "new backdate, only new: an item the engine has elsewhere is not back-dated: %s" % [known])
	_check(known_any[0] == 1, "new backdate, any (round 4): it is: %s" % [known_any])
	# (--belt-v2-backdate-batch) two lines' new items read on one tick: tried in one rewind, same result as one by one
	var bon := _backdate_batch_case(true)
	var boff := _backdate_batch_case(false)
	_check(bon[0] == 2 and bon[1] == 1 and bon[2] == boff[2] and bon[3] == boff[3],
			"backdate batch: both back-dated in one batch, same places and outcomes as one by one: %s vs %s" % [bon, boff])


## (--belt-v2-scoped-replay, round 9) a back-date try replays only its line's group: a line of another network (here a
## second line, flowing) is not stepped again, and the tried line ends the same as by a replay of the whole engine.
func _scoped_replay_case(scoped: bool) -> Array:
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e.call("set_window", 32)
	var flat := PackedInt64Array()
	for base in [30, 50]:
		flat.append_array(arr([base, 256, 24, -1, END_DEAD, SHAPE_STRAIGHT]))
		flat.append_array(arr([base + 1, 256, 24, base, END_DEAD, SHAPE_STRAIGHT]))
		flat.append_array(arr([base + 2, 256, 24, base + 1, END_DEAD, SHAPE_STRAIGHT]))
	e.call("build", flat, arr([30, 20, 1, 1, 1, 50, 300, 2, 1, 1]), 0)
	e.call("set_new_backdate", 12)
	if e.has_method("set_scoped_replay"):
		e.call("set_scoped_replay", scoped)
	e.call("step_to", 10)
	var st0 := int((e.call("stats") as Dictionary).get("lines_stepped", 0))
	e.call("observe", arr(_read(31, 10, [[7, 1, 50, 1]])), 10)
	var places := []
	for line in range(2):
		var li: PackedInt64Array = e.call("line_items", line)
		for q in range(0, li.size(), 3):
			places.append([int(li[q]), int(li[q + 1])])
	places.sort()
	var st: Dictionary = e.call("stats")
	return [int((e.call("wire_stats") as Dictionary).get("new_backdated", -1)), places,
		int(st.get("scoped_replays", 0)), int(st.get("lines_stepped", 0)) - st0]


func _scoped_replay() -> void:
	var on := _scoped_replay_case(true)
	var off := _scoped_replay_case(false)
	_check(on[0] == 1 and off[0] == 1 and on[1] == off[1], "scoped replay: the try kept, same places as the whole engine's replay: %s vs %s" % [on, off])
	_check(on[2] >= 1 and off[2] == 0, "scoped replay: the try replayed its group only (off: the whole engine): %s vs %s" % [on[2], off[2]])
	_check(on[3] < off[3], "scoped replay: fewer lines stepped than the whole engine's replay: %d vs %d" % [on[3], off[3]])


## Late naming on 901 at tick 102 cannot consume an unrelated line's future
## item. UID 15 enters 902 two ticks later, after three items have left it.
func _scoped_future_item() -> void:
	var whole := PackedInt64Array()
	for scoped in [false, true]:
		var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
		e.call("set_window", 32)
		e.call("set_scoped_replay", true)
		e.call("set_scoped_events", scoped)
		e.call("build", arr([901, 512, 8, -1, END_DEAD, SHAPE_STRAIGHT, 902, 512, 8, -1, END_DEAD, SHAPE_STRAIGHT]),
				arr([902, 96, 11, 7, 1, 902, 160, 12, 7, 1, 902, 224, 13, 7, 1, 902, 288, 14, 7, 1]), 100)
		var original: PackedInt64Array = e.call("piece_items", 902)
		for uid in [11, 12, 13]:
			e.call("take", 103, uid, 902)
		e.call("put", 104, 902, 384, 15, 7, 1)
		e.call("step_to", 105)
		e.call("schedule", arr([3, 102, 901, 32, 15, 7, 1, 16]))
		var st: Dictionary = e.call("stats")
		var after: PackedInt64Array = e.call("piece_items", 902)
		if not scoped:
			whole = after
		_check(int(st["scoped_replays"]) == int(scoped), "scoped replay exercised as requested")
		_check(e.call("piece_items", 901) == arr([16, 7, 1, 8]), "late naming restored at the right tick")
		_check(after == whole and after == arr([14, 7, 1, 248, 15, 7, 1, 376]), "unrelated line intact: %s" % [after])
		e.call("rewind", 5)
		_check(e.call("piece_items", 902) == original, "earlier line items survive the fallback")
		e.call("step_to", 105)
		_check(e.call("piece_items", 902) == whole and bool(e.call("ledger_ok")), "repeat replay preserves exact items")


func _backdate_batch_case(batch: bool) -> Array:
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e.call("set_window", 32)
	var flat := PackedInt64Array()
	for base in [30, 50]:
		flat.append_array(arr([base, 256, 24, -1, END_DEAD, SHAPE_STRAIGHT]))
		flat.append_array(arr([base + 1, 256, 24, base, END_DEAD, SHAPE_STRAIGHT]))
		flat.append_array(arr([base + 2, 256, 24, base + 1, END_DEAD, SHAPE_STRAIGHT]))
	e.call("build", flat, arr([30, 20, 1, 1, 1, 50, 20, 2, 1, 1]), 0)
	e.call("set_new_backdate", 12)
	if e.has_method("set_new_backdate_batch"):
		e.call("set_new_backdate_batch", batch)
	e.call("step_to", 10)
	var obs := arr(_read(31, 10, [[7, 1, 50, 1]]))
	obs.append_array(arr(_read(51, 10, [[8, 1, 60, 1]])))
	var outs: PackedInt64Array = e.call("observe", obs, 10)
	var places := []
	for line in range(2):
		var li: PackedInt64Array = e.call("line_items", line)
		for q in range(0, li.size(), 3):
			places.append([int(li[q]), int(li[q + 1])])
	places.sort()
	var ws: Dictionary = e.call("wire_stats")
	return [int(ws.get("new_backdated", -1)), int(ws.get("new_backdate_batches", 0)), places, Array(outs)]


## (Fix 2 / BUS_ROW_FLOW, --belt-v2-row-flow=on|stand|free|off)
## 1) `on`: 3+ consecutive 6-tick front changes emit finite [h_from, o.tick] + deferred HOLD_OPEN at o.tick + 7.
## 2) `stand`: HOLD_OPEN only when confirmed standing (repeated front or o.tick - since >= 12 with unchanged front);
##    otherwise finite [o.tick, o.tick] only (no HOLD_OPEN).
## 3) `free`: OBS_ROW only ends old holds on front change / empty; never opens any hold.
## 4) OBS_READ proving front item crossed (gone) cancels a finite ABSENT_OUT hold via end_hold(..., cancel_finite=true).
func _row_flow() -> void:
	# 1) `on` vs `off`
	for flow_on: bool in [false, true]:
		var e := _side([[IN0, 0, 21, 7, 1], [IN0, 64, 22, 7, 1], [IN0, 128, 23, 7, 1]])
		e.call("set_bus_fix", 4096 | (8192 if flow_on else 0))
		e.call("step_to", 110)
		e.call("observe", arr([OBS_ROW, UNIT_SIDE, 110, 104, 21, 0]), 110)
		e.call("observe", arr([OBS_ROW, UNIT_SIDE, 116, 110, 22, 0]), 116)
		e.call("observe", arr([OBS_ROW, UNIT_SIDE, 122, 116, 23, 0]), 122)
		_calls(e)
		# Row 4 at t=128 (dt=6 <= 8, since=122, consec=3) -> finite [h_from, 128] + deferred HOLD_OPEN at 135
		e.call("observe", arr([OBS_ROW, UNIT_SIDE, 128, 122, 24, 0]), 128)
		var calls := _calls(e)
		var holds := calls.filter(func(c: Dictionary) -> bool: return c.kind == CALL_HOLD)
		var ws: Dictionary = e.call("wire_stats")
		if flow_on:
			_check(holds.size() == 2 and int(holds[0].b) == 128 and int(holds[1].a) == 135 and int(holds[1].b) > 1000000,
				"row-flow=on: 3+ fast front changes emit finite [h_from,128] + deferred HOLD_OPEN at 135 (%s)" % [holds])
			_check(int(ws.get("row_flow_finite", 0)) == 1,
				"row-flow=on: row_flow_finite=1 (%s)" % [ws.get("row_flow_finite", 0)])
		else:
			_check(holds.size() == 1 and int(holds[0].a) <= 128 and int(holds[0].b) > 1000000,
				"row-flow=off: front change opens immediate HOLD_OPEN (%s)" % [holds])
			_check(int(ws.get("row_flow_finite", 0)) == 0,
				"row-flow=off: row_flow_finite=0 (%s)" % [ws.get("row_flow_finite", 0)])
		_check(bool(e.call("ledger_ok")), "row-flow=%s: ledger ok" % [flow_on])

	# 2) `stand` mode (BUS_ROW_HOLDS | BUS_ROW_FLOW | BUS_ROW_FLOW_STAND = 4096 | 8192 | 131072)
	var es := _side([[IN0, 0, 21, 7, 1], [IN0, 64, 22, 7, 1], [IN0, 128, 23, 7, 1]])
	es.call("set_bus_fix", 4096 | 8192 | 131072)
	es.call("step_to", 110)
	_calls(es)
	# Initial row with since == o.tick -> bounded finite [110, 116] only, no HOLD_OPEN
	es.call("observe", arr([OBS_ROW, UNIT_SIDE, 110, 110, 21, 0]), 110)
	var hs1 := _calls(es).filter(func(c: Dictionary) -> bool: return c.kind == CALL_HOLD)
	_check(hs1.size() == 1 and int(hs1[0].a) == 110 and int(hs1[0].b) == 116 and int(es.call("wire_stats").get("open_holds", -1)) == 0,
		"row-flow=stand: initial since==tick emits finite [110,116] only (%s)" % [hs1])
	# Changed front 22 -> d_end=100, finite [101, 116] only, no HOLD_OPEN
	es.call("observe", arr([OBS_ROW, UNIT_SIDE, 116, 100, 22, 0]), 116)
	var hs2 := _calls(es).filter(func(c: Dictionary) -> bool: return c.kind == CALL_HOLD)
	_check(hs2.size() == 1 and int(hs2[0].a) == 101 and int(hs2[0].b) == 116 and int(es.call("wire_stats").get("open_holds", -1)) == 0,
		"row-flow=stand: changed front emits finite [101,116] only (%s)" % [hs2])
	# Repeated same front 22 -> confirmed standing, opens HOLD_OPEN!
	es.call("observe", arr([OBS_ROW, UNIT_SIDE, 122, 116, 22, 0]), 122)
	var hs3 := _calls(es).filter(func(c: Dictionary) -> bool: return c.kind == CALL_HOLD)
	_check(hs3.size() == 1 and int(hs3[0].b) > 1000000 and int(es.call("wire_stats").get("open_holds", -1)) == 1,
		"row-flow=stand: repeated same front opens HOLD_OPEN (%s)" % [hs3])
	_check(bool(es.call("ledger_ok")), "row-flow=stand: ledger ok")

	# 3) `free` mode (BUS_ROW_HOLDS | BUS_ROW_FLOW | BUS_ROW_FLOW_FREE = 4096 | 8192 | 65536)
	var ef := _side([[IN0, 0, 21, 7, 1], [IN0, 64, 22, 7, 1]])
	ef.call("set_bus_fix", 4096 | 8192 | 65536)
	ef.call("step_to", 110)
	_calls(ef)
	ef.call("observe", arr([OBS_ROW, UNIT_SIDE, 110, 90, 21, 0]), 110)
	ef.call("observe", arr([OBS_ROW, UNIT_SIDE, 120, 90, 21, 0]), 120)
	var hf := _calls(ef).filter(func(c: Dictionary) -> bool: return c.kind == CALL_HOLD)
	_check(hf.is_empty() and int(ef.call("wire_stats").get("open_holds", -1)) == 0,
		"row-flow=free: OBS_ROW never opens any hold (%s)" % [hf])
	_check(bool(ef.call("ledger_ok")), "row-flow=free: ledger ok")

	# 4) `adaptive` mode (BUS_ROW_HOLDS | BUS_ROW_FLOW | BUS_ROW_FLOW_ADAPTIVE = 4096 | 8192 | 262144)
	# Initial sighting with since==tick emits finite [o.tick, o.tick] only (never HOLD_OPEN);
	# repeated same front opens HOLD_OPEN once >= 24t elapsed; OBS_READ closing HOLD_OPEN resets timer.
	var ea := _side([[IN0, 0, 41, 7, 1], [IN0, 64, 42, 7, 1], [IN0, 128, 43, 7, 1]])
	ea.call("set_bus_fix", 4096 | 8192 | 262144)
	ea.call("step_to", 100)
	_calls(ea)
	ea.call("observe", arr([OBS_ROW, UNIT_SIDE, 100, 100, 41, 0]), 100)
	var ha1 := _calls(ea).filter(func(c: Dictionary) -> bool: return c.kind == CALL_HOLD)
	_check(ha1.size() == 1 and int(ha1[0].a) == 100 and int(ha1[0].b) == 106 and int(ea.call("wire_stats").get("open_holds", -1)) == 0,
		"row-flow=adaptive: initial since==tick emits finite [100,106] only (%s)" % [ha1])
	# At t=112 (< 24t since 100): bounded finite [100,118], no HOLD_OPEN
	ea.call("observe", arr([OBS_ROW, UNIT_SIDE, 112, 100, 41, 0]), 112)
	var ha2 := _calls(ea).filter(func(c: Dictionary) -> bool: return c.kind == CALL_HOLD)
	_check(ha2.size() == 1 and int(ha2[0].a) == 100 and int(ha2[0].b) == 118 and int(ea.call("wire_stats").get("open_holds", -1)) == 0,
		"row-flow=adaptive: unchanged at dt=12 (<24t) stays bounded finite (%s)" % [ha2])
	# At t=124 (>= 24t since 100): confirmed standing -> opens HOLD_OPEN
	ea.call("observe", arr([OBS_ROW, UNIT_SIDE, 124, 100, 41, 0]), 124)
	var ha3 := _calls(ea).filter(func(c: Dictionary) -> bool: return c.kind == CALL_HOLD)
	_check(ha3.size() == 1 and int(ha3[0].b) > 1000000 and int(ea.call("wire_stats").get("open_holds", -1)) == 1,
		"row-flow=adaptive: unchanged at dt=24 (>=24t) opens HOLD_OPEN (%s)" % [ha3])
	# OBS_READ proving front moved (fpos=10 > 2) closes HOLD_OPEN and resets timer so row at 128 stays finite
	ea.call("observe", arr(_read(IN0, 126, [[41, 7, 10, 1], [42, 7, 74, 1]])), 126)
	_check(int(ea.call("wire_stats").get("open_holds", -1)) == 0,
		"row-flow=adaptive: OBS_READ fpos>2 closes HOLD_OPEN")
	_calls(ea)
	ea.call("observe", arr([OBS_ROW, UNIT_SIDE, 128, 126, 41, 0]), 128)
	var ha4 := _calls(ea).filter(func(c: Dictionary) -> bool: return c.kind == CALL_HOLD)
	_check(ha4.size() == 1 and int(ha4[0].a) == 126 and int(ha4[0].b) == 134 and int(ea.call("wire_stats").get("open_holds", -1)) == 0,
		"row-flow=adaptive: OBS_ROW 2t after OBS_READ move stays bounded finite (%s)" % [ha4])
	# Re-confirm standing at t=152 (dt=24 since 128), then close via OBS_READ gone=true -> resets adaptive timer
	ea.call("observe", arr([OBS_ROW, UNIT_SIDE, 152, 128, 41, 0]), 152)
	_check(int(ea.call("wire_stats").get("open_holds", -1)) == 1,
		"row-flow=adaptive: re-standing dt=24 reopens HOLD_OPEN")
	ea.call("observe", arr(_read(IN0, 154, [[42, 7, 10, 1], [43, 7, 74, 1]])), 154)
	_check(int(ea.call("wire_stats").get("open_holds", -1)) == 0,
		"row-flow=adaptive: OBS_READ gone=true closes HOLD_OPEN")
	_calls(ea)
	ea.call("observe", arr([OBS_ROW, UNIT_SIDE, 156, 154, 42, 0]), 156)
	var ha5 := _calls(ea).filter(func(c: Dictionary) -> bool: return c.kind == CALL_HOLD)
	_check(ha5.size() == 1 and int(ha5[0].a) == 154 and int(ha5[0].b) == 162 and int(ea.call("wire_stats").get("open_holds", -1)) == 0,
		"row-flow=adaptive: OBS_ROW 2t after OBS_READ gone=true stays bounded finite (%s)" % [ha5])
	_check(bool(ea.call("ledger_ok")), "row-flow=adaptive: ledger ok")

	# Finite hold (e.g. ABSENT_OUT 12-tick hold) cancelled by OBS_READ proving front item crossed (gone=true)
	var e2 := _side([[IN0, 0, 31, 7, 1], [IN0, 64, 32, 7, 1]])
	e2.call("set_bus_fix", 4096 | 8192)
	var h2_ok: bool = bool(e2.call("add_hold", 0, 0, 101, 130)) # finite hold covering ticks 101..130
	_check(h2_ok, "row-flow finite cancel setup: add_hold [101,130] accepted")
	e2.call("step_to", 110)
	_calls(e2)
	# Read of IN0 at tick 110 showing 31 is gone (32 is now front -> gone=true!)
	e2.call("observe", arr(_read(IN0, 110, [[32, 7, 0, 1]])), 110)
	var ws_fin: Dictionary = e2.call("wire_stats")
	_check(int(ws_fin.get("hold_cancel_finite", 0)) >= 1,
		"row-flow: OBS_READ gone front cancels finite hold (hold_cancel_finite=%s)" % [ws_fin.get("hold_cancel_finite", 0)])
	_check(bool(e2.call("ledger_ok")), "row-flow finite cancel: ledger ok")


## (Fix 3 / BUS_SHIFT_PACKED, --belt-v2-shift-packed=on|off)
## 1) Packed 50-item line with d = -38*64 + 8 = -2424: with BUS_SHIFT_PACKED, decomposes into k=+38 slot ID shift +
##    r=+8 residual with 0 multi-tile holes carved; without it, OUT_SHIFT drops ~38 items off the front.
## 2) Packed 20-item line with d = +64 (k=-1, r=0) on piece 2: with BUS_SHIFT_PACKED, 0 holes, 0 shift_front_filled,
##    front piece keeps its exact IDs, logs RW_RELABEL (result=1) and 0 RW_SHIFT (result=0).
func _shift_packed() -> void:
	# Case 1: d = -38*64 + 8 (-2424) on 50-item packed line (14 pieces x 256 = 3584)
	for on: bool in [false, true]:
		var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
		e.call("set_window", 32)
		var pieces := PackedInt64Array()
		for i in 14:
			var key := 9100 + i
			var nxt := -1 if i == 0 else (9100 + i - 1)
			pieces.append_array([key, 256, 8, nxt, END_DEAD, SHAPE_STRAIGHT])
		var items := PackedInt64Array()
		for i in 50:
			var pl := i * 64
			items.append_array([9100 + (pl / 256), pl % 256, 1000 + i, 7, 1])
		e.call("build", pieces, items, 100)
		e.call("set_bus_fix", 16384 if on else 0)
		e.call("step_to", 105)
		# Read piece 0 (lo=0..256): items 1038..1041 (at 38*64..41*64 in engine) seen at 8, 72, 136, 200 -> d = -2424
		e.call("observe", arr(_read(9100, 105, [[1038, 7, 8, 1], [1039, 7, 72, 1], [1040, 7, 136, 1], [1041, 7, 200, 1]])), 105)
		var li: PackedInt64Array = e.call("line_items", 0)
		var cnt := li.size() / 3
		var max_gap := 0
		for q in range(3, li.size(), 3):
			max_gap = maxi(max_gap, int(li[q + 1]) - int(li[q - 2]))
		var ws: Dictionary = e.call("wire_stats")
		if on:
			_check(cnt == 50 and max_gap == 64,
				"shift-packed=on d=-2424: 0 holes carved (cnt=%d max_gap=%d)" % [cnt, max_gap])
			_check(int(ws.get("shift_packed", 0)) == 1,
				"shift-packed=on d=-2424: shift_packed counted (%s)" % [ws.get("shift_packed", 0)])
		else:
			_check(cnt <= 15,
				"shift-packed=off d=-2424: legacy OUT_SHIFT drops ~38 items (cnt=%d)" % [cnt])
		_check(bool(e.call("ledger_ok")), "shift-packed=%s d=-2424: ledger ok" % [on])

	# Case 2: d = +64 (k=-1, r=0) on 20-item packed line, reading piece 2 (lo=512)
	var e2: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e2.call("set_window", 32)
	var pieces2 := PackedInt64Array()
	for i in 6:
		pieces2.append_array([9200 + i, 256, 8, -1 if i == 0 else (9200 + i - 1), END_DEAD, SHAPE_STRAIGHT])
	var items2 := PackedInt64Array()
	for i in 20:
		var pl := i * 64
		items2.append_array([9200 + (pl / 256), pl % 256, 2000 + i, 7, 1])
	e2.call("build", pieces2, items2, 100)
	e2.call("set_bus_fix", 256 | 512 | 16384)
	e2.call("set_rewrite_log_on", true)
	e2.call("step_to", 105)
	# Piece 2 has items 2008..2011 at 512..704. Read sees 2007..2010 at 512..704 (d = +64, k = -1, r = 0)
	var res2: PackedInt64Array = e2.call("observe", arr(_read(9202, 105, [[2007, 7, 0, 1], [2008, 7, 64, 1], [2009, 7, 128, 1], [2010, 7, 192, 1]])), 105)
	var ws2: Dictionary = e2.call("wire_stats")
	var rw2: PackedInt64Array = e2.call("take_rewrites")
	var front2: PackedInt64Array = e2.call("piece_items", 9200)
	var li2: PackedInt64Array = e2.call("line_items", 0)
	_check(_outcomes(res2).has(OUT_RELABEL),
		"shift-packed d=+64 r=0: outcome is OUT_RELABEL (%s)" % [_outcomes(res2)])
	_check(li2.size() / 3 == 20 and int(ws2.get("shift_packed_relabel", 0)) == 1 and int(ws2.get("shift_front_filled", 0)) == 0,
		"shift-packed d=+64 r=0: 20 items intact, 0 shift_front_filled, shift_packed_relabel=1 (%s)" % [ws2])
	_check(front2.size() == 16 and int(front2[0]) == 2000 and int(front2[12]) == 2003,
		"shift-packed d=+64 r=0: standing front piece keeps exact IDs 2000..2003 (%s)" % [front2])
	# Rewrite log must contain RW_RELABEL (19) with result=1 and NO RW_SHIFT (12)
	var has_rw_relabel := false
	var has_rw_shift := false
	var ri := 0
	while ri + 5 < rw2.size():
		var cause := int(rw2[ri + 2])
		var res_flag := int(rw2[ri + 3])
		var nb := int(rw2[ri + 4])
		var na := int(rw2[ri + 5])
		if cause == 19 and res_flag == 1:
			has_rw_relabel = true
		if cause == 12:
			has_rw_shift = true
		ri += 6 + (nb + na) * 2
	_check(has_rw_relabel and not has_rw_shift,
		"shift-packed d=+64 r=0: logs RW_RELABEL (result=1) and 0 RW_SHIFT (rw=%s)" % [rw2])
	_check(bool(e2.call("ledger_ok")), "shift-packed d=+64 r=0: ledger ok")


## (Wave 2 / --belt-v2-packed-quiet=<n>)
## 1) Packed splitter-input chain (END_SPLIT) with small |d| = 16 <= 32: skipped (OUT_SAME, 0 RW_SHIFT, packed_quiet_skips=1).
## 2) Packed splitter-input chain with BUS_SHIFT_PACKED + d = -64*2 + 16 (k=+2, r=+16 <= 32): r clamped to 0 -> pure
##    in-place OUT_RELABEL (RW_RELABEL result=1, 0 RW_SHIFT, packed_quiet_skips=1, 0 holes).
## 3) Non-splitter packed line (END_DEAD) with |d| = 16: untouched (still OUT_SHIFT, packed_quiet_skips=0).
func _packed_quiet() -> void:
	# 1) Small |d| = 16 on packed splitter-input chain -> skipped when packed_quiet=32, shifted when packed_quiet=0
	for pq: int in [0, 32]:
		var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
		e.call("set_window", 32)
		var pieces := PackedInt64Array([
			9401, 256, 8, -1, END_SPLIT, SHAPE_SPLITTER,
			9402, 256, 8, 9401, END_DEAD, SHAPE_STRAIGHT,
			9409, 256, 8, -1, END_DEAD, SHAPE_SPLITTER,
		])
		e.call("set_junctions", arr([1, 200, 0, 9401, -1, 9409, -1, -1, -1, 0, 2]))
		e.call("build", pieces, arr([
			9401, 0, 4001, 7, 1, 9401, 64, 4002, 7, 1, 9401, 128, 4003, 7, 1, 9401, 192, 4004, 7, 1,
			9402, 0, 4005, 7, 1, 9402, 64, 4006, 7, 1, 9402, 128, 4007, 7, 1, 9402, 192, 4008, 7, 1,
		]), 100)
		e.call("set_packed_quiet", pq)
		e.call("set_rewrite_log_on", true)
		e.call("step_to", 105)
		# Piece 9402 has 4005..4008 at 0, 64, 128, 192; read sees them +16 behind (16, 80, 144, 208)
		var res: PackedInt64Array = e.call("observe", arr(_read(9402, 105, [
			[4005, 7, 16, 1], [4006, 7, 80, 1], [4007, 7, 144, 1], [4008, 7, 208, 1],
		])), 105)
		var ws: Dictionary = e.call("wire_stats")
		var rw: PackedInt64Array = e.call("take_rewrites")
		if pq == 32:
			_check(_outcomes(res).has(OUT_SAME) and int(ws.get("packed_quiet_skips", 0)) == 1 and rw.is_empty(),
				"packed-quiet=32 d=+16: skipped as OUT_SAME with 0 rewrites (outs=%s skips=%s rw=%s)" % [_outcomes(res), ws.get("packed_quiet_skips", 0), rw])
		else:
			_check(_outcomes(res).has(OUT_SHIFT) and int(ws.get("packed_quiet_skips", 0)) == 0,
				"packed-quiet=0 d=+16: legacy OUT_SHIFT (outs=%s)" % [_outcomes(res)])
		_check(bool(e.call("ledger_ok")), "packed-quiet=%d d=+16: ledger ok" % [pq])

	# 2) BUS_SHIFT_PACKED + packed_quiet=32 on d = -2*64 + 16 = -112 (k=+2, r=+16 <= 32) -> pure OUT_RELABEL (r=0)
	var e2: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e2.call("set_window", 32)
	var pieces2 := PackedInt64Array([
		9411, 256, 8, -1, END_SPLIT, SHAPE_SPLITTER,
		9412, 256, 8, 9411, END_DEAD, SHAPE_STRAIGHT,
		9413, 256, 8, 9412, END_DEAD, SHAPE_STRAIGHT,
		9419, 256, 8, -1, END_DEAD, SHAPE_SPLITTER,
	])
	e2.call("set_junctions", arr([1, 201, 0, 9411, -1, 9419, -1, -1, -1, 0, 2]))
	var items2 := PackedInt64Array()
	for i in 12:
		var pl := i * 64
		items2.append_array([9411 + (pl / 256), pl % 256, 4101 + i, 7, 1])
	e2.call("build", pieces2, items2, 100)
	e2.call("set_bus_fix", 16384)
	e2.call("set_packed_quiet", 32)
	e2.call("set_rewrite_log_on", true)
	e2.call("step_to", 105)
	# Piece 9412 has 4105..4108 at 0..192 (line 256..448); read sees 4107..4110 (line 384..576) at 16, 80, 144, 208 -> d=-112 (k=+2, r=+16)
	var res2: PackedInt64Array = e2.call("observe", arr(_read(9412, 105, [
		[4107, 7, 16, 1], [4108, 7, 80, 1], [4109, 7, 144, 1], [4110, 7, 208, 1],
	])), 105)
	var ws2: Dictionary = e2.call("wire_stats")
	var li2: PackedInt64Array = e2.call("line_items", 0)
	_check(_outcomes(res2).has(OUT_RELABEL) and int(ws2.get("shift_packed_relabel", 0)) == 1 and int(ws2.get("packed_quiet_skips", 0)) == 1 and li2.size() / 3 == 12,
		"packed-quiet=32 d=-112: pure in-place OUT_RELABEL (outs=%s ws=%s cnt=%d)" % [_outcomes(res2), ws2, li2.size() / 3])
	_check(bool(e2.call("ledger_ok")), "packed-quiet=32 d=-112: ledger ok")

	# 3) Non-splitter line (END_DEAD) with |d| = 16 must NOT be suppressed by packed_quiet
	var e3: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e3.call("set_window", 32)
	e3.call("build", PackedInt64Array([9421, 256, 8, -1, END_DEAD, SHAPE_STRAIGHT]), arr([
		9421, 0, 4201, 7, 1, 9421, 64, 4202, 7, 1, 9421, 128, 4203, 7, 1, 9421, 192, 4204, 7, 1,
	]), 100)
	e3.call("set_packed_quiet", 32)
	e3.call("step_to", 105)
	var res3: PackedInt64Array = e3.call("observe", arr(_read(9421, 105, [
		[4201, 7, 16, 1], [4202, 7, 80, 1], [4203, 7, 144, 1], [4204, 7, 208, 1],
	])), 105)
	var ws3: Dictionary = e3.call("wire_stats")
	_check(_outcomes(res3).has(OUT_SHIFT) and int(ws3.get("packed_quiet_skips", 0)) == 0,
		"packed-quiet=32 END_DEAD: untouched (outs=%s skips=%s)" % [_outcomes(res3), ws3.get("packed_quiet_skips", 0)])
	_check(bool(e3.call("ledger_ok")), "packed-quiet=32 END_DEAD: ledger ok")

	# 4) Misaligned quiet_r regression (ma - pq_ea != k and |R[0].pos - E[0].pos| > packed_quiet):
	#    E = all[2..5] at lo + [4, 68, 132, 196] (pq_ea=2), R = all[4..7] at lo + [56, 120, 184, 248] (ma=4) -> d=-76, k=1, r_raw=-12.
	#    Must NOT trigger quiet_r (52 > 48, ma - pq_ea = 2 != k = 1), must NOT drop seam item 4303 or fabricate a seam temp_uid.
	var e4: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e4.call("set_window", 32)
	var pieces4 := PackedInt64Array([
		9431, 128, 8, -1, END_SPLIT, SHAPE_SPLITTER,
		9432, 256, 8, 9431, END_DEAD, SHAPE_STRAIGHT,
		9433, 256, 8, 9432, END_DEAD, SHAPE_STRAIGHT,
		9434, 256, 8, 9433, END_DEAD, SHAPE_STRAIGHT,
		9439, 256, 8, -1, END_DEAD, SHAPE_SPLITTER,
	])
	e4.call("set_junctions", arr([1, 202, 0, 9431, -1, 9439, -1, -1, -1, 0, 2]))
	var items4 := PackedInt64Array([
		9439, 0, 4391, 7, 1, 9439, 64, 4392, 7, 1, 9439, 128, 4393, 7, 1, 9439, 192, 4394, 7, 1,
	])
	# Place 10 packed items at 12 + i*64 at tick 100 so after 1 tick (sp=8) they sit at 4 + i*64:
	# all[0..1] on 9431 (4, 68), all[2..5] on 9432 (lo=128 -> pos 4, 68, 132, 196), all[6..9] on 9433 (pos 4, 68, 132, 196).
	for i in 10:
		var pl := 12 + i * 64
		var pk := 9431 if pl < 128 else (9432 if pl < 384 else (9433 if pl < 640 else 9434))
		var off := 0 if pk == 9431 else (128 if pk == 9432 else (384 if pk == 9433 else 640))
		items4.append_array([pk, pl - off, 4300 + i, 7, 1])
	e4.call("build", pieces4, items4, 100)
	e4.call("set_bus_fix", 16384)
	e4.call("set_packed_quiet", 48)
	e4.call("step_to", 101)
	var res4: PackedInt64Array = e4.call("observe", arr(_read(9432, 101, [
		[4304, 7, 56, 1], [4305, 7, 120, 1], [4306, 7, 184, 1], [4307, 7, 248, 1],
	])), 101)
	var ws4: Dictionary = e4.call("wire_stats")
	var li4: PackedInt64Array = e4.call("line_items", 0)
	var uids4: Array[int] = []
	for q in range(0, li4.size(), 3):
		uids4.append(int(li4[q]))
	var idx_4303 := uids4.find(4303)
	var idx_4307 := uids4.find(4307)
	var idx_4308 := uids4.find(4308)
	_check(int(ws4.get("packed_quiet_skips", 0)) == 0 and int(ws4.get("shift_packed_relabel", 0)) == 0,
		"packed-quiet misaligned d=-76: quiet_r must not trigger (outs=%s ws=%s)" % [_outcomes(res4), ws4])
	_check(idx_4303 >= 0 and idx_4307 >= 0 and idx_4308 == idx_4307 + 1,
		"packed-quiet misaligned d=-76: seam item 4303 kept and no temp_uid between 4307..4308 (uids=%s)" % [uids4])
	_check(bool(e4.call("ledger_ok")), "packed-quiet misaligned d=-76: ledger ok")


## (Fix 4a / BUS_NO_STACK, --belt-v2-no-stack=on|off)
## 1) Refused sendback on an occupied splitter input (place=0 occupied): BUS_NO_STACK skips ev_put so gap=0 is never created.
## 2) shift_span boundary clamp: non-own items shifted past a covered item ahead/behind are clamped without dropping items.
func _no_stack() -> void:
	# 1) Refused sendback on occupied front (IN0 already has item at pos=0)
	for ns_on: bool in [false, true]:
		var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
		e.call("set_window", 4) # small window so sendback hold is refused -> hits OUT_PORT refused-sendback
		var pieces := PackedInt64Array([
			IN0, 256, 8, -1, END_SPLIT, SHAPE_SPLITTER,
			OUT0, 256, 8, -1, END_DEAD, SHAPE_SPLITTER,
		])
		e.call("set_junctions", arr([1, 100, 0, IN0, -1, OUT0, -1, -1, -1, 0, 0]))
		e.call("build", pieces, arr([IN0, 0, 51, 7, 1, IN0, 64, 52, 7, 1]), 100)
		e.call("set_bus_fix", 32768 if ns_on else 0)
		e.call("set_evidence_mask", 0) # disable ABSENT_OUT hold so OUT_PORT handles missing item on OUT0 via refused-sendback
		e.call("step_to", 103)
		# 51 crossed from IN0 into OUT0; put a blocker 53 at IN0 pos=0 so IN0 front is occupied!
		var out_now: PackedInt64Array = e.call("piece_items", OUT0)
		_check(out_now.size() >= 4, "no-stack=%s setup: item 51 crossed into OUT0 (%s)" % [ns_on, out_now])
		if out_now.size() >= 4:
			var in_now: PackedInt64Array = e.call("piece_items", IN0)
			if in_now.is_empty() or int(in_now[3]) >= 64:
				e.call("put", 103, IN0, 0, 53, 7, 1)
			# Read OUT0 as empty -> OUT_PORT tries refused-sendback of 51 to IN0 pos=0
			e.call("observe", arr(_read(OUT0, 103, [])), 103)
			var in_after: PackedInt64Array = e.call("piece_items", IN0)
			var min_gap := 999999
			for q in range(4, in_after.size(), 4):
				min_gap = mini(min_gap, int(in_after[q + 3]) - int(in_after[q - 1]))
			var ws: Dictionary = e.call("wire_stats")
			if ns_on:
				_check(min_gap >= 64 and int(ws.get("no_stack_drops", 0)) >= 1,
					"no-stack=on refused-sendback: no gap<64 overlap on IN0 (min_gap=%d drops=%s items=%s)" % [min_gap, ws.get("no_stack_drops", 0), in_after])
			else:
				_check(min_gap < 64,
					"no-stack=off refused-sendback: legacy stacks at pos=0 (min_gap=%d items=%s)" % [min_gap, in_after])
			_check(bool(e.call("ledger_ok")), "no-stack=%s refused-sendback: ledger ok" % [ns_on])

	# 2) shift_span boundary clamp: front piece covered at 0..192, back piece shifted forward by -16 -> middle item clamped >= ahead+64, 0 items dropped
	for ns_on: bool in [false, true]:
		var p2 := PackedInt64Array([
			9301, 256, 8, -1, END_DEAD, SHAPE_STRAIGHT,
			9302, 256, 8, 9301, END_DEAD, SHAPE_STRAIGHT,
			9303, 256, 8, 9302, END_DEAD, SHAPE_STRAIGHT,
		])
		var e4: RefCounted = ClassDB.instantiate("BeltLinesNative")
		e4.call("set_window", 32)
		e4.call("build", p2, arr([
			9301, 0, 11, 7, 1, 9301, 64, 12, 7, 1, 9301, 128, 13, 7, 1, 9301, 192, 14, 7, 1,
			9302, 0, 15, 7, 1, 9302, 64, 16, 7, 1, 9302, 128, 17, 7, 1, 9302, 192, 18, 7, 1,
			9303, 0, 19, 7, 1, 9303, 64, 20, 7, 1, 9303, 128, 21, 7, 1, 9303, 192, 22, 7, 1,
		]), 100)
		e4.call("set_shift_run", false)
		e4.call("set_shift_keep", true)
		e4.call("set_bus_fix", 32768 if ns_on else 0)
		e4.call("step_to", 105)
		var obs4 := arr(_read(9301, 105, [[11, 7, 0, 1], [12, 7, 64, 1], [13, 7, 128, 1], [14, 7, 192, 1]]))
		obs4.append_array(arr(_read(9303, 105, [[20, 7, 48, 1], [21, 7, 112, 1], [22, 7, 176, 1]])))
		e4.call("observe", obs4, 105)
		var li4: PackedInt64Array = e4.call("line_items", 0)
		var p15 := -1
		for q in range(0, li4.size(), 3):
			if int(li4[q]) == 15:
				p15 = int(li4[q + 1])
		var ws4: Dictionary = e4.call("wire_stats")
		if ns_on:
			_check(li4.size() / 3 == 12 and p15 >= 256 and int(ws4.get("no_stack_drops", 0)) >= 1,
				"no-stack=on shift_span clamp: keeps all 12 items and clamps 15 >= 256 (cnt=%d p15=%d drops=%s)" % [li4.size() / 3, p15, ws4.get("no_stack_drops", 0)])
		else:
			_check(li4.size() / 3 == 12 and p15 < 256,
				"no-stack=off shift_span: legacy squeezes 15 to 240 < 256 (cnt=%d p15=%d)" % [li4.size() / 3, p15])
		_check(bool(e4.call("ledger_ok")), "no-stack=%s shift_span: ledger ok" % [ns_on])

	# 3) Multi-item shift_span boundary clamp (d < 0, d = -96): 2+ non-own items cross ahead+GAP -> running floor_p keeps every gap >= 64
	var p3 := PackedInt64Array([
		9311, 256, 8, -1, END_DEAD, SHAPE_STRAIGHT,
		9312, 256, 8, 9311, END_DEAD, SHAPE_STRAIGHT,
		9313, 512, 8, 9312, END_DEAD, SHAPE_STRAIGHT,
	])
	var e5: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e5.call("set_window", 32)
	e5.call("build", p3, arr([
		9311, 0, 31, 7, 1, 9311, 64, 32, 7, 1, 9311, 128, 33, 7, 1, 9311, 192, 34, 7, 1,
		9312, 0, 35, 7, 1, 9312, 64, 36, 7, 1, 9312, 128, 37, 7, 1, 9312, 192, 38, 7, 1,
		9313, 0, 39, 7, 1, 9313, 64, 40, 7, 1, 9313, 128, 41, 7, 1, 9313, 192, 42, 7, 1,
		9313, 256, 43, 7, 1, 9313, 320, 44, 7, 1,
	]), 100)
	e5.call("set_shift_run", false)
	e5.call("set_shift_keep", true)
	e5.call("set_bus_fix", 32768)
	e5.call("step_to", 105)
	var obs5 := arr(_read(9311, 105, [[31, 7, 0, 1], [32, 7, 64, 1], [33, 7, 128, 1], [34, 7, 192, 1]]))
	obs5.append_array(arr(_read(9313, 105, [[43, 7, 160, 1], [44, 7, 224, 1]])))
	e5.call("observe", obs5, 105)
	var li5: PackedInt64Array = e5.call("line_items", 0)
	var min_gap5 := 999999
	for q in range(3, li5.size(), 3):
		min_gap5 = mini(min_gap5, int(li5[q + 1]) - int(li5[q - 2]))
	var ws5: Dictionary = e5.call("wire_stats")
	_check(li5.size() / 3 == 12 and min_gap5 >= 64 and int(ws5.get("shift_kept", 0)) >= 1 and int(ws5.get("no_stack_drops", 0)) >= 2,
		"no-stack=on shift_span multi-item d=-96: zero gap<64 stacks (cnt=%d min_gap=%d ws=%s items=%s)" % [li5.size() / 3, min_gap5, ws5, li5])
	_check(bool(e5.call("ledger_ok")), "no-stack=on shift_span multi-item d=-96: ledger ok")

	# 4) Multi-item shift_span boundary clamp (d > 0, d = +96): 2+ non-own items cross behind-GAP -> running ceil_p keeps every gap >= 64
	var p4 := PackedInt64Array([
		9321, 384, 8, -1, END_DEAD, SHAPE_STRAIGHT,
		9322, 256, 8, 9321, END_DEAD, SHAPE_STRAIGHT,
		9323, 256, 8, 9322, END_DEAD, SHAPE_STRAIGHT,
	])
	var e6: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e6.call("set_window", 32)
	e6.call("build", p4, arr([
		9321, 0, 51, 7, 1, 9321, 64, 52, 7, 1, 9321, 128, 53, 7, 1, 9321, 192, 54, 7, 1,
		9321, 256, 55, 7, 1, 9321, 320, 56, 7, 1,
		9322, 0, 57, 7, 1, 9322, 64, 58, 7, 1, 9322, 128, 59, 7, 1, 9322, 192, 60, 7, 1,
		9323, 0, 61, 7, 1, 9323, 64, 62, 7, 1, 9323, 128, 63, 7, 1, 9323, 192, 64, 7, 1,
	]), 100)
	e6.call("set_shift_run", false)
	e6.call("set_shift_keep", true)
	e6.call("set_bus_fix", 32768)
	e6.call("step_to", 105)
	var obs6 := arr(_read(9323, 105, [[61, 7, 0, 1], [62, 7, 64, 1], [63, 7, 128, 1], [64, 7, 192, 1]]))
	obs6.append_array(arr(_read(9321, 105, [[51, 7, 96, 1], [52, 7, 160, 1], [53, 7, 224, 1]])))
	e6.call("observe", obs6, 105)
	var li6: PackedInt64Array = e6.call("line_items", 0)
	var min_gap6 := 999999
	for q in range(3, li6.size(), 3):
		min_gap6 = mini(min_gap6, int(li6[q + 1]) - int(li6[q - 2]))
	var ws6: Dictionary = e6.call("wire_stats")
	_check(li6.size() / 3 == 12 and min_gap6 >= 64 and int(ws6.get("shift_kept", 0)) >= 1 and int(ws6.get("no_stack_drops", 0)) >= 2,
		"no-stack=on shift_span multi-item d=+96: zero gap<64 stacks (cnt=%d min_gap=%d ws=%s items=%s)" % [li6.size() / 3, min_gap6, ws6, li6])
	_check(bool(e6.call("ledger_ok")), "no-stack=on shift_span multi-item d=+96: ledger ok")


# After a corrected step, the snapshot's first item has already crossed the speed boundary.
# Its second item is now first. The new tail still needs applying on every replay.
func _crossed_rebuild() -> void:
	for case in [[false, false], [false, true], [true, false], [true, true]]:
		var overfull := bool(case[0])
		var crossed := bool(case[1])
		var third := 140 if overfull else 148
		var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
		var belts := arr([901, 256, 8, 902, END_NEXT, SHAPE_STRAIGHT, 902, 256, 16, -1, END_DEAD, SHAPE_STRAIGHT])
		var items := arr([902, 0, 28, 7, 1, 902, 64, 29, 7, 1, 902, 128, 30, 7, 1, 901, 0, 31 if crossed else 40, 7, 1, 901, 80, 32, 7, 1])
		if overfull:
			# A late correction can crowd the tail while the front still has exact pitch.
			# The two surviving front IDs still match. Apply both new tail IDs.
			items.append_array(arr([901, third, 33, 7, 1]))
		e.call("build", belts, items, 100)
		var snapshot := arr([901, 12, 31, 7, 1, 901, 76, 32, 7, 1, 901, third, 33, 7, 1, 901, 212, 34, 7, 1])
		if overfull:
			snapshot.append_array(arr([901, 244, 35, 7, 1]))
		e.call("rebuild", 107, 901, snapshot)
		for replay in [false, true]:
			if replay:
				_check(bool(e.call("rewind", 1)), "rebuild replay must rewind the handoff")
			e.call("step_to", 107)
			var up: PackedInt64Array = e.call("piece_items", 901)
			var down: PackedInt64Array = e.call("piece_items", 902)
			var expected := arr([32, 7, 1, 76, 33, 7, 1, third, 34, 7, 1, 212]) if crossed else arr([31, 7, 1, 12, 32, 7, 1, 76, 33, 7, 1, third, 34, 7, 1, 212])
			if overfull:
				expected.append_array(arr([35, 7, 1, 244]))
			_check(up == expected and down.size() == 16 and down[12] == (31 if crossed else 40),
					"rebuilt prefix crossed %s replay %s up %s down %s" % [crossed, replay, up, down])


func _pf_mix(h: int, v: int) -> int:
	var fp_mod := 2147483647
	var fp_mul := 65599
	var x := v % fp_mod
	if x < 0:
		x += fp_mod
	return (h * fp_mul + x + 1) % fp_mod


func _phase2_3_guards() -> void:
	# 1) OBS_CHECK_EX (`pf`): matching packed items -> OUT_SAME; interior hash mismatch -> OUT_DIFFER (`pf_differ=1`)
	var epf: RefCounted = ClassDB.instantiate("BeltLinesNative")
	epf.call("build", arr([10, 256, 8, -1, END_DEAD, SHAPE_STRAIGHT]),
			arr([10, 0, 501, 7, 1, 10, 64, 502, 7, 1, 10, 128, 503, 7, 1, 10, 192, 504, 7, 1]), 0)
	var h := 18652614
	for pair: Array in [[0, 501], [64, 502], [128, 503], [192, 504]]:
		h = _pf_mix(h, int(pair[0]))
		h = _pf_mix(h, int(pair[1]))
		h = _pf_mix(h, 7)
		h = _pf_mix(h, 1)
	if h == 0:
		h = 1
	var r_ok: PackedInt64Array = epf.call("observe", arr([OBS_CHECK_EX, 10, 0, 4, 0, 192, 501, 504, 4, 64, h]), 0)
	var wsp1: Dictionary = epf.call("wire_stats")
	_check(_outcomes(r_ok) == [OUT_SAME] and int(wsp1.get("pf_checks", 0)) == 1 and int(wsp1.get("pf_differ", 0)) == 0,
		"OBS_CHECK_EX matching pf accepts OUT_SAME (%s %s)" % [r_ok, wsp1])
	var r_bad: PackedInt64Array = epf.call("observe", arr([OBS_CHECK_EX, 10, 0, 4, 0, 192, 501, 504, 4, 64, h + 1]), 0)
	var wsp2: Dictionary = epf.call("wire_stats")
	_check(_outcomes(r_bad) == [OUT_DIFFER] and int(wsp2.get("pf_checks", 0)) == 2 and int(wsp2.get("pf_differ", 0)) == 1,
		"OBS_CHECK_EX mismatched pf triggers OUT_DIFFER (%s %s)" % [r_bad, wsp2])

	# 2) Blocked output -> trickle -> resume with diverged packed input UID (`hold_mismatch=true`, `no_stack_drops=0`)
	var eh: RefCounted = _side([[IN0, 0, 101, 7, 1], [IN0, 64, 102, 7, 1], [IN0, 128, 103, 7, 1]])
	eh.call("set_junctions", arr([1, 100, 0, IN0, IN1, OUT0, OUT1, -1, -1, 0, 1]))
	eh.call("set_bus_fix", 4096 | 8192 | 262144)
	eh.call("set_hold_mismatch", true)
	eh.call("observe", arr([OBS_ROW, UNIT_SIDE, 100, 70, 101, 0]), 100)
	eh.call("piece_set", 101, IN0, arr([199, 7, 1, 0, 102, 7, 1, 64, 103, 7, 1, 128]))
	eh.call("step_to", 112)
	var st_eh: Dictionary = eh.call("stats")
	var items_in0_held: PackedInt64Array = eh.call("piece_items", IN0)
	_check(int(st_eh.get("hold_uid_mismatch_held", 0)) > 0 and items_in0_held.size() == 12 and int(items_in0_held[0]) == 199,
		"hold_mismatch keeps packed diverged front 199 held when h.front 101 never crossed (%s %s)" % [st_eh, items_in0_held])
	# Trickle/release hold and step to resume clean crossing with no_stack_drops == 0
	eh.call("end_hold", 0, 0, 113, true, true)
	eh.call("step_to", 130)
	var ws_eh: Dictionary = eh.call("wire_stats")
	_check(int(eh.call("find_uid", 199)) != int(eh.call("line_of", IN0)) and int(ws_eh.get("no_stack_drops", -1)) == 0 and bool(eh.call("ledger_ok")),
		"hold_mismatch resumes draining cleanly after hold ends (%s)" % [ws_eh])

	# 3) row_mid + d_end+1 + side_output_backed through tier-cut END_NEXT stub -> backed END_DEAD
	var eb: RefCounted = ClassDB.instantiate("BeltLinesNative")
	eb.call("set_junctions", arr([1, 100, 0, IN0, IN1, OUT0, OUT1, -1, -1, 0, 0]))
	var eb_lines := arr([
		IN0, 256, 8, -1, END_SPLIT, SHAPE_STRAIGHT,
		IN1, 256, 8, -1, END_SPLIT, SHAPE_STRAIGHT,
		OUT0, 64, 8, 815, END_NEXT, SHAPE_STRAIGHT,
		815, 256, 8, -1, END_DEAD, SHAPE_STRAIGHT,
		OUT1, 64, 8, 816, END_NEXT, SHAPE_STRAIGHT,
		816, 256, 8, -1, END_DEAD, SHAPE_STRAIGHT,
	])
	var eb_items := arr([
		IN0, 0, 41, 7, 1, IN0, 64, 42, 7, 1,
		OUT0, 0, 410, 7, 1, 815, 0, 411, 7, 1,
		OUT1, 0, 412, 7, 1, 816, 0, 413, 7, 1,
	])
	eb.call("build", eb_lines, eb_items, 0)
	eb.call("set_piece_stopped", 0, 815, true)
	eb.call("set_piece_stopped", 0, 816, true)
	eb.call("set_bus_fix", 4096 | 8192 | 262144)
	eb.call("set_row_mid", 50)
	eb.call("step_to", 100)
	_calls(eb)
	eb.call("observe", arr([OBS_ROW, UNIT_SIDE, 124, 100, 41, 0]), 124)
	_calls(eb)
	eb.call("observe", arr([OBS_ROW, UNIT_SIDE, 130, 120, 42, 0]), 130)
	var hb := _calls(eb).filter(func(c: Dictionary) -> bool: return c.kind == CALL_HOLD)
	var eb_ends := _calls(eb)
	_check(hb.size() >= 1 and int(hb[0].a) == 126 and int(hb[0].b) == 136,
		"side_output_backed through tier-cut END_NEXT closes 1t past d_end=125 with bounded [126,136] (%s %s)" % [hb, eb_ends])
	eb.call("set_row_mid", 0)

	# 4) 1-crossing packed parity learning when !S.taught
	var el: RefCounted = _side([[IN0, 0, 601, 7, 1], [IN0, 64, 602, 7, 1]])
	el.call("set_junctions", arr([1, 100, 0, IN0, IN1, OUT0, OUT1, -1, -1, 0, 0]))
	var si0_before: PackedInt64Array = el.call("side_info", 0)
	el.call("step_to", 102)
	var out0_it: PackedInt64Array = el.call("piece_items", OUT0)
	var out1_it: PackedInt64Array = el.call("piece_items", OUT1)
	var hit_key: int = OUT0 if out0_it.size() >= 4 else OUT1
	var hit_it: PackedInt64Array = out0_it if out0_it.size() >= 4 else out1_it
	_check(hit_it.size() >= 4, "1-crossing setup: 601 crossed into output %d (%s / %s)" % [hit_key, out0_it, out1_it])
	if hit_it.size() >= 4:
		el.call("observe", arr(_read(hit_key, 102, [[int(hit_it[0]), int(hit_it[1]), int(hit_it[3]), int(hit_it[2])]])), 102)
	var si0_after: PackedInt64Array = el.call("side_info", 0)
	_check(int(si0_before[12]) == 0 and int(si0_after[12]) == 1 and bool(el.call("ledger_ok")),
		"1-crossing !S.taught parity learning sets S.taught=1 on confirmed crossing (%s -> %s)" % [si0_before[12], si0_after[12]])

	# 5) Whole-slot OUT_SHIFT on packed splitter output preserves unread stopped front without sliding < 0
	var eshift: RefCounted = ClassDB.instantiate("BeltLinesNative")
	eshift.call("set_junctions", arr([1, 100, 0, IN0, IN1, OUT0, OUT1, -1, -1, 0, 0]))
	var es_lines := arr([
		IN0, 256, 8, -1, END_SPLIT, SHAPE_STRAIGHT,
		IN1, 256, 8, -1, END_SPLIT, SHAPE_STRAIGHT,
		OUT0, 256, 8, -1, END_NEXT, SHAPE_STRAIGHT,
		806, 256, 8, -1, END_DEAD, SHAPE_STRAIGHT,
		OUT1, 256, 8, -1, END_DEAD, SHAPE_STRAIGHT,
	])
	# Make OUT0 back -> 806 front? Actually chain piece 806 (END_DEAD) <- OUT0 (next=806) -> front is 806, unread at [0,64,128], and OUT0 gets shifted read!
	es_lines = arr([
		IN0, 256, 8, -1, END_SPLIT, SHAPE_STRAIGHT,
		IN1, 256, 8, -1, END_SPLIT, SHAPE_STRAIGHT,
		OUT0, 256, 8, 806, END_NEXT, SHAPE_STRAIGHT,
		806, 256, 8, -1, END_DEAD, SHAPE_STRAIGHT,
		OUT1, 256, 8, -1, END_DEAD, SHAPE_STRAIGHT,
	])
	var es_items := arr([
		806, 0, 701, 7, 1, 806, 64, 702, 7, 1, 806, 128, 703, 7, 1,
		OUT0, 0, 704, 7, 1, OUT0, 64, 705, 7, 1, OUT0, 128, 706, 7, 1,
	])
	eshift.call("build", es_lines, es_items, 0)
	eshift.call("set_piece_stopped", 0, 806, true)
	eshift.call("observe", arr(_read(OUT0, 1, [[705, 7, 0, 1], [706, 7, 64, 1], [707, 7, 128, 1]])), 1)
	var ws_es: Dictionary = eshift.call("wire_stats")
	_check(int(eshift.call("find_uid", 701)) >= 0 and int(ws_es.get("no_stack_drops", -1)) == 0 and bool(eshift.call("ledger_ok")) and bool(eshift.call("check_blocks")),
		"splitter output OUT_SHIFT never slides unread front 701 < 0 (%s)" % [ws_es])

	# 6) Dense 4x4 diagonal splitters + feedback cycle + tier-cut END_NEXT + return_preflight (`no_stack_drops == 0`)
	var ed: RefCounted = ClassDB.instantiate("BeltLinesNative")
	ed.call("set_return_preflight", true)
	ed.call("set_window", 32)
	# 4 splitter units (201..204) in cascade + feedback edge from 204 out0 -> 201 in1
	var j_flat := PackedInt64Array([
		1, 201, 0, 2001, 2402, 2101, 2102, -1, -1, 0, 0,
		1, 202, 0, 2101, 2002, 2201, 2202, -1, 0, 0, 0,
		1, 203, 0, 2102, 2201, 2301, 2302, 0, -1, 0, 0,
		1, 204, 0, 2202, 2301, 2401, 2403, -1, -1, 0, 0,
	])
	var l_flat := PackedInt64Array([
		2001, 256, 8, -1, END_SPLIT, SHAPE_STRAIGHT,
		2002, 256, 8, -1, END_SPLIT, SHAPE_STRAIGHT,
		2101, 64, 8, -1, END_SPLIT, SHAPE_STRAIGHT,
		2102, 256, 8, -1, END_SPLIT, SHAPE_STRAIGHT,
		2201, 256, 8, -1, END_SPLIT, SHAPE_STRAIGHT,
		2202, 256, 8, -1, END_SPLIT, SHAPE_STRAIGHT,
		2301, 256, 8, -1, END_SPLIT, SHAPE_STRAIGHT,
		2302, 256, 16, 2399, END_NEXT, SHAPE_STRAIGHT,
		2399, 256, 16, -1, END_SINK, SHAPE_STRAIGHT,
		2401, 256, 8, 2402, END_NEXT, SHAPE_STRAIGHT,
		2402, 256, 8, -1, END_SPLIT, SHAPE_STRAIGHT,
		2403, 256, 8, -1, END_DEAD, SHAPE_STRAIGHT,
	])
	var i_flat := PackedInt64Array()
	var uid_d := 8000
	for pk_d: int in [2001, 2002, 2403]:
		for q_d in 3:
			uid_d += 1
			i_flat.append_array([pk_d, q_d * 64, uid_d, 7, 1])
	ed.call("set_junctions", j_flat)
	ed.call("build", l_flat, i_flat, 0)
	ed.call("set_piece_stopped", 0, 2403, true)
	ed.call("set_bus_fix", 4096 | 8192 | 262144)
	for tick_d in range(6, 96, 6):
		ed.call("step_to", tick_d)
		var obs_d := PackedInt64Array()
		for pk_r: int in [2001, 2101, 2302, 2402]:
			var pi_r: PackedInt64Array = ed.call("piece_items", pk_r)
			obs_d.append_array([OBS_READ, pk_r, tick_d, pi_r.size() / 4])
			for m in range(0, pi_r.size(), 4):
				obs_d.append_array([pi_r[m], pi_r[m + 1], pi_r[m + 3], pi_r[m + 2]])
		var p2402: PackedInt64Array = ed.call("piece_items", 2402)
		if p2402.size() >= 4:
			obs_d.append_array([OBS_ROW, 201 * 2 + 0, tick_d, tick_d - 6, p2402[0], 0])
		ed.call("observe", obs_d, tick_d)
	var ws_d: Dictionary = ed.call("wire_stats")
	var inv_d: Array = ed.call("invariant_counts")
	_check(bool(ed.call("ledger_ok")) and bool(ed.call("check_blocks")) and int(ws_d.get("no_stack_drops", -1)) == 0 and int(inv_d[0]) == 0,
		"dense 4x4 splitters + feedback cycle + tier-cut END_NEXT preserve ledger/blocks/UIDs/no_stack_drops (%s %s)" % [ws_d, inv_d])


func _sink_ext_hold_and_splitter_bank() -> void:
	# 1) Confirmed standing END_SINK prepended with unread front pieces holds position until EV_EXT_CLEAR.
	for ext_on in [true, false]:
		var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
		ClassDB.class_call_static(&"BeltLinesNative", &"set_sink_ext_hold", ext_on)
		e.call("set_sink_inherit", true)
		e.call("set_window", 32)
		e.call("set_bus_fix", 1 | 4096 | 8192)
		# Build confirmed standing END_SINK (piece 950 <- 951).
		e.call("build", arr([
			950, 256, 24, -1, END_SINK, SHAPE_STRAIGHT,
			951, 256, 24, 950, END_DEAD, SHAPE_STRAIGHT,
		]), arr([
			950, 13, 5001, 7, 1, 950, 77, 5002, 7, 1, 950, 141, 5003, 7, 1, 950, 205, 5004, 7, 1,
			951, 13, 5005, 7, 1, 951, 77, 5006, 7, 1, 951, 141, 5007, 7, 1, 951, 205, 5008, 7, 1,
		]), 100)
		e.call("observe", arr(_read(950, 100, [[5001, 7, 13, 1], [5002, 7, 77, 1], [5003, 7, 141, 1], [5004, 7, 205, 1]])), 100)
		e.call("observe", arr(_read(950, 102, [[5001, 7, 13, 1], [5002, 7, 77, 1], [5003, 7, 141, 1], [5004, 7, 205, 1]])), 102)
		e.call("step_to", 110)
		# Prepend two unread front pieces 948 <- 949 -> 950 <- 951 with no fresh items on 948/949.
		e.call("patch", arr([
			948, 256, 24, -1, END_SINK, SHAPE_STRAIGHT,
			949, 256, 24, 948, END_DEAD, SHAPE_STRAIGHT,
			950, 256, 24, 949, END_DEAD, SHAPE_STRAIGHT,
			951, 256, 24, 950, END_DEAD, SHAPE_STRAIGHT,
		]), PackedInt64Array(), PackedInt64Array(), PackedInt64Array(), 112)
		e.call("step_to", 120)
		var p951: PackedInt64Array = e.call("piece_items", 951)
		if ext_on:
			_check(p951.size() == 16 and int(p951[0]) == 5005 and int(p951[3]) == 13,
				"sink_ext_hold=on preserves standing 951 items across unread ext patch (%s)" % [p951])
			# Once OBS_READ clears unread_ext with an empty read on front piece 948/949, tail may resume.
			e.call("observe", arr(_read(948, 120, []) + _read(949, 120, [])), 120)
			e.call("step_to", 130)
			var p951_after: PackedInt64Array = e.call("piece_items", 951)
			_check(p951_after.is_empty() or int(p951_after[0]) != 5005 or int(p951_after[3]) != 13,
				"sink_ext_hold=on releases after EV_EXT_CLEAR on empty extension read (%s)" % [p951_after])
		else:
			_check(p951.size() < 16 or int(p951[0]) != 5005,
				"sink_ext_hold=off lets tail advance into unread extension (%s)" % [p951])
	ClassDB.class_call_static(&"BeltLinesNative", &"set_sink_ext_hold", true)

	# 2) Newly attached unread_ext splitter input packed at pos=0 holds across finite [t, t+4] until sh/cross.
	var es: RefCounted = ClassDB.instantiate("BeltLinesNative")
	es.call("set_window", 32)
	es.call("set_bus_fix", 1 | 4096 | 8192)
	es.call("build", arr([
		IN0, 256, 24, -1, END_SINK, SHAPE_STRAIGHT,
		960, 256, 24, IN0, END_DEAD, SHAPE_STRAIGHT,
	]), arr([
		IN0, 0, 6101, 7, 1, IN0, 64, 6102, 7, 1, IN0, 128, 6103, 7, 1, IN0, 192, 6104, 7, 1,
		960, 13, 6105, 7, 1, 960, 77, 6106, 7, 1, 960, 141, 6107, 7, 1, 960, 205, 6108, 7, 1,
	]), 200)
	es.call("observe", arr(_read(IN0, 200, [[6101, 7, 0, 1], [6102, 7, 64, 1], [6103, 7, 128, 1], [6104, 7, 192, 1]])), 200)
	es.call("observe", arr(_read(IN0, 202, [[6101, 7, 0, 1], [6102, 7, 64, 1], [6103, 7, 128, 1], [6104, 7, 192, 1]])), 202)
	es.call("step_to", 210)
	# Stream splitter in front of IN0 with unread splitter input piece 961 (p0), IN0 behind it.
	es.call("set_junctions", arr([1, 300, 0, 961, IN1, OUT0, OUT1, -1, -1, 0, 0]))
	es.call("patch", arr([
		961, 179, 24, -1, END_SPLIT, SHAPE_SPLITTER,
		IN0, 256, 24, 961, END_DEAD, SHAPE_STRAIGHT,
		960, 256, 24, IN0, END_DEAD, SHAPE_STRAIGHT,
		IN1, 179, 24, -1, END_SPLIT, SHAPE_SPLITTER,
		OUT0, 256, 24, -1, END_DEAD, SHAPE_STRAIGHT,
		OUT1, 256, 24, -1, END_DEAD, SHAPE_STRAIGHT,
	]), PackedInt64Array(), PackedInt64Array(), PackedInt64Array(), 212)
	# First OBS_READ on packed unread_ext splitter input (216) puts items and holds 6098 through tick 220 without premature cross.
	es.call("observe", arr(_read(961, 216, [[6098, 7, 0, 1], [6099, 7, 64, 1], [6100, 7, 128, 1]])), 220)
	var p960_hold: PackedInt64Array = es.call("piece_items", 960)
	var ws_ext: Dictionary = es.call("wire_stats")
	_check(int(es.call("find_uid", 6098)) == int(es.call("line_of", 961)) and int(ws_ext.get("row_flow_finite", 0)) >= 1 and p960_hold.size() == 16 and int(p960_hold[3]) == 13,
		"unread_ext packed splitter input holds across finite bridge lag (%s %s)" % [ws_ext, p960_hold])

	# 3) relabel uniform shift guard: shifted existing UIDs on same piece with offset pos use shift, not relabel overwrite.
	var er: RefCounted = ClassDB.instantiate("BeltLinesNative")
	er.call("set_window", 32)
	er.call("set_relabel", true)
	er.call("set_bus_fix", 4096 | 8192 | 16384)
	er.call("build", arr([
		970, 256, 24, -1, END_SINK, SHAPE_STRAIGHT,
		971, 256, 24, 970, END_DEAD, SHAPE_STRAIGHT,
	]), arr([
		970, 29, 7003, 7, 1, 970, 93, 7004, 7, 1, 970, 157, 7005, 7, 1, 970, 221, 7006, 7, 1,
		971, 29, 7007, 7, 1,
	]), 300)
	var rres: PackedInt64Array = er.call("observe", arr(_read(970, 300, [[7001, 7, 13, 1], [7002, 7, 77, 1], [7003, 7, 141, 1], [7004, 7, 205, 1]])), 300)
	var p970: PackedInt64Array = er.call("piece_items", 970)
	_check(not _outcomes(rres).has(OUT_RELABEL) and p970.size() == 16 and int(p970[0]) == 7001 and int(p970[3]) == 13 and int(p970[8]) == 7003 and int(p970[11]) == 141,
		"uniform offset shift with overlapping real UIDs avoids wrong-phase relabel (%s %s)" % [_outcomes(rres), p970])

	# 4) Regression bank (#496978): filtered + mixed-material splitter preserves item conservation & filter routing.
	var ef: RefCounted = ClassDB.instantiate("BeltLinesNative")
	ef.call("set_window", 32)
	ef.call("set_junctions", arr([1, 496978, 0, IN0, IN1, OUT0, OUT1, -1, 0, 7, 0]))
	ef.call("build", arr([
		IN0, 256, 16, -1, END_SPLIT, SHAPE_SPLITTER,
		IN1, 256, 16, -1, END_SPLIT, SHAPE_SPLITTER,
		OUT0, 512, 16, -1, END_DEAD, SHAPE_STRAIGHT,
		OUT1, 512, 16, -1, END_DEAD, SHAPE_STRAIGHT,
	]), arr([
		IN0, 0, 8101, 7, 2, IN0, 64, 8102, 8, 1, IN0, 128, 8103, 7, 1,
		IN1, 0, 8201, 8, 2, IN1, 64, 8202, 7, 1, IN1, 128, 8203, 8, 1,
	]), 0)
	for tk in range(1, 50):
		ef.call("step_to", tk)
	var o0: PackedInt64Array = ef.call("piece_items", OUT0)
	var o1: PackedInt64Array = ef.call("piece_items", OUT1)
	var o0_ok := o0.size() == 12
	for q in range(0, o0.size(), 4):
		o0_ok = o0_ok and int(o0[q + 1]) == 7
	var o1_ok := o1.size() == 12
	for q in range(0, o1.size(), 4):
		o1_ok = o1_ok and int(o1[q + 1]) == 8
	var inv_f: Array = ef.call("invariant_counts")
	_check(o0_ok and o1_ok and bool(ef.call("ledger_ok")) and int(inv_f[0]) == 0 and int(inv_f[1]) == 0,
		"filtered splitter 496978 routes mixed kinds cleanly without dup/overlap (%s / %s / %s)" % [o0, o1, inv_f])
