extends SceneTree
## Inserter picks one at a time (fix/inserter-pick-one, scripts/world/ie_picks.gd, --inserter-pick=one|old).
##
## The bridge checks a hand waiting at a belt every 2 ticks, so a bulk hand of 12 picking three stacks of 4 on ticks
## 103, 104, 105 (as Factorio 2.1 does, docs/BELT-DETERMINISM.md section 14) is told as two picked records: 4 on 103
## (exact, c 0) and 12 on 105 (c 1). Before the fix every consumer took the second record as one pick: two stacks off
## the belt on tick 105 and the hand's count 4 -> 12 at once. With the switch on the record becomes the picks of 104
## (8) and 105 (12):
## 1. the expander itself: splits, repeats give the same rows, delta lists, unknown pick size and exact records left,
##    a hand of 4 on single items, `old` passing the message through;
## 2. belt v2 (belt_v2_adapter.gd, --belt-v2-predict-takes): the stacks leave the line one a tick, 103, 104, 105, by
##    the hindmost rule; with `old` two leave together on 105;
## 3. the arms (inserter_arms.gd's event path): the drawn held count goes 4, 8, 12 on 103, 104, 105; `old` 4, 4, 12.
##
##   godot --headless --audio-driver Dummy --path client -s res://tests/inserter_pick_test.gd

const NativeLibrary := preload("res://scripts/native_library.gd")
const IePicks := preload("res://scripts/world/ie_picks.gd")
const BeltV2 := preload("res://scripts/world/belt_v2_adapter.gd")
const Arms := preload("res://scripts/world/inserter_arms.gd")

const Y := 10820 + 30720
const SPEED := 8
const UNIT := 9101
const BELT := 503

var fails := 0
var checks := 0


func _init() -> void:
	_expander()
	if NativeLibrary.ensure() and ClassDB.class_exists("BeltLinesNative"):
		_v2_takes()
	else:
		print("inserter_pick_test: v2 part SKIPPED (no native library with BeltLinesNative)")
	_arms_counts()
	IePicks.enabled = true
	BeltV2.read_flags(PackedStringArray())
	print("inserter_pick_test: %d checks, %d failures" % [checks, fails])
	print("inserter_pick_test: %s" % ("PASS" if fails == 0 else "FAIL"))
	quit(1 if fails > 0 else 0)


func _check(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		fails += 1
		print("FAIL: " + what)


## The records the bridge sends for a bulk hand of 12 over a stacked belt: a sync (empty), an exact pick of one stack on
## 103, then the check on 105 that saw two more (c 1). [kind, unit, tick, count, item, c, hand x, hand y, belt]
static func bulk_records(hx: int, hy: int) -> Array:
	return [4, UNIT, 101, 0, 0, 0, hx, hy - 200, 0,
		1, UNIT, 103, 4, 7, 0, hx, hy, BELT,
		1, UNIT, 105, 12, 7, 1, hx, hy, BELT]


static func rows_of(list: Array) -> Array:
	var out: Array = []
	for i in range(0, list.size() - 8, 9):
		out.append([int(list[i]), int(list[i + 2]), int(list[i + 3]), int(list[i + 5])])
	return out


func _expander() -> void:
	IePicks.enabled = true
	var ex := IePicks.new()
	var m := ex.expand({"t": "ie", "k": 105, "l": bulk_records(900, Y)})
	var rows := rows_of(m["l"])
	_check(rows == [[4, 101, 0, 0], [1, 103, 4, 0], [1, 104, 8, 0], [1, 105, 12, 0]],
		"one: the 4 -> 12 record on 105 becomes picks on 104 (8) and 105 (12) (%s)" % [rows])
	var again := rows_of(ex.expand({"t": "ie", "k": 106, "l": bulk_records(900, Y)})["l"])
	_check(again == rows, "one: the same message again gives the same rows (%s)" % [again])
	_check(ex.split == 1 and ex.picks == 2, "one: one record split into two picks (%d, %d)" % [ex.split, ex.picks])
	# delta-coded (z 1): each number the difference from the record before
	var plain := bulk_records(900, Y)
	var delta: Array = []
	for i in plain.size():
		delta.append(plain[i] - (plain[i - 9] if i >= 9 else 0))
	var d := rows_of(IePicks.new().expand({"t": "ie", "k": 105, "z": 1, "l": delta})["l"])
	_check(d == rows, "one: a delta-coded list gives the same picks (%s)" % [d])
	# no exact pick before: its pick size unknown, the record left as it came
	var no_size := [4, UNIT, 101, 0, 0, 0, 0, 0, 0, 1, UNIT, 105, 12, 7, 1, 0, 0, BELT]
	var ns := rows_of(IePicks.new().expand({"t": "ie", "l": no_size})["l"])
	_check(ns.size() == 2 and ns[1] == [1, 104, 12, 0], "one: pick size unknown, not split, a tick back (%s)" % [ns])
	# a hand of 4 on single items: picks of 1, a check two ticks on that saw two more
	var single := [4, UNIT, 101, 0, 0, 0, 0, 0, 0, 1, UNIT, 103, 1, 7, 0, 0, 0, BELT, 1, UNIT, 105, 3, 7, 1, 0, 0, BELT]
	var sg := rows_of(IePicks.new().expand({"t": "ie", "l": single})["l"])
	_check(sg == [[4, 101, 0, 0], [1, 103, 1, 0], [1, 104, 2, 0], [1, 105, 3, 0]], "one: single items one a tick (%s)" % [sg])
	# a rise of one pick (a stack) told late: left
	var one_stack := [4, UNIT, 101, 0, 0, 0, 0, 0, 0, 1, UNIT, 103, 4, 7, 0, 0, 0, BELT, 1, UNIT, 105, 8, 7, 1, 0, 0, BELT]
	var os := rows_of(IePicks.new().expand({"t": "ie", "l": one_stack})["l"])
	_check(os.size() == 3 and os[2] == [1, 104, 8, 0], "one: one stack's rise not split, a tick back (%s)" % [os])
	# a hand's own record before bounds the window: a check one tick after the last record is left where it is
	var tight := [4, UNIT, 101, 0, 0, 0, 0, 0, 0, 1, UNIT, 103, 4, 7, 0, 0, 0, BELT, 1, UNIT, 104, 12, 7, 1, 0, 0, BELT]
	var tg := rows_of(IePicks.new().expand({"t": "ie", "l": tight})["l"])
	_check(tg.size() == 3 and tg[2] == [1, 104, 12, 1], "one: a window of one tick, left as told (%s)" % [tg])
	# old: the message itself
	IePicks.enabled = false
	var msg := {"t": "ie", "k": 105, "l": bulk_records(900, Y)}
	_check(IePicks.new().expand(msg) == msg, "old: the message passes through")
	# with no switch given, one is the default
	IePicks.enabled = false
	IePicks.read_flags()
	_check(IePicks.enabled, "default: one")
	IePicks.enabled = true


## v2: a line of stacks of 4, the bulk hand over the front belt; the front piece's items after each tick.
func _v2_takes() -> void:
	for mode in ["one", "old"]:
		IePicks.enabled = mode == "one"
		BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off",
			"--belt-v2-predict-takes=on"]))
		var ad: RefCounted = BeltV2.new()
		var run: Array = []
		for i in 4:
			run.append(_lane(BELT - 3 + i, 1, i))
		var front := int(run[3][0])
		var sl_flat := PackedInt64Array()
		sl_flat.append_array(PackedInt64Array(_sl(front, 100, [[7001, 7, 0, 4], [7002, 7, 64, 4], [7003, 7, 128, 4], [7004, 7, 192, 4]])))
		for k in 3:
			sl_flat.append_array(PackedInt64Array(_sl(int(run[k][0]), 100, [])))
		ad.route([{"t": "bs", "k": 100, "lm": _flat(run), "sl": sl_flat}])
		ad.route([{"t": "bs", "k": 102}])
		var ex := IePicks.new()
		for rep in 3:
			ad.route_ie(ex.expand({"t": "ie", "k": 105, "l": bulk_records(3 * 256 + 140, Y)}))
		var counts: Array = []
		for k in [103, 104, 105]:
			ad.route([{"t": "bs", "k": k}])
			var have: PackedInt64Array = ad.eng.call("piece_items", front)
			counts.append(have.size() / 4)
		var tag := "v2 %s" % mode
		if mode == "one":
			_check(int(ad.counters["ie_takes"]) == 3, "%s: three picks routed (%s)" % [tag, ad.counters["ie_takes"]])
			_check(counts == [3, 2, 1],
				"%s: one stack leaves on each of 103, 104, 105 (the front piece's stacks after each: %s)" % [tag, counts])
		else:
			_check(int(ad.counters["ie_takes"]) == 2, "%s: two records routed as two takes (%s)" % [tag, ad.counters["ie_takes"]])
			_check(counts == [3, 3, 1],
				"%s: as before, two stacks leave together on 105 (the front piece's stacks after 103, 104, 105: %s)" % [tag, counts])
		_check(bool(ad.eng.call("ledger_ok")), "%s: ledger kept" % tag)


## The arms' event path (GDScript, no native pose): the drawn count on each tick.
func _arms_counts() -> void:
	for mode in ["one", "old"]:
		IePicks.enabled = mode == "one"
		var arm := Arms.Arm.new()
		var ex := IePicks.new()
		var m := ex.expand({"t": "ie", "k": 105, "l": bulk_records(0, 0)})
		var l: Array = m["l"]
		for i in range(0, l.size() - 8, 9):
			arm.add_event(float(l[i + 2]), int(l[i]), int(l[i + 3]), int(l[i + 4]), int(l[i + 5]), 0.0, 0.0, int(l[i + 8]))
		var drawn: Array = []
		for t in [103, 104, 105]:
			var i := arm.ev_ticks.bsearch(float(t), false) - 1
			drawn.append(arm.ev_count[i])
		if mode == "one":
			_check(drawn == [4, 8, 12], "arms one: the held count grows a stack a tick (%s)" % [drawn])
		else:
			_check(drawn == [4, 4, 12], "arms old: as before, 4 then 12 at once (%s)" % [drawn])


static func _lane(unit: int, line: int, i: int) -> Array:
	var ex := (i + 1) * 256
	return [unit * 8 + line, 1, 256, SPEED, ex, Y, ex - 128, Y, ex - 255, Y, 0, 0]


static func _flat(recs: Array) -> PackedInt64Array:
	var out := PackedInt64Array()
	for r: Array in recs:
		for v in r:
			out.append(int(v))
	return out


static func _sl(key: int, tick: int, items: Array) -> Array:
	var r := [key, tick, items.size()]
	for it: Array in items:
		r.append_array(it)
	return r
