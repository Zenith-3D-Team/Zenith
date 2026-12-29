extends SceneTree
## Side belts onto an underground belt's visible half (--belt-v2-ug-join), through the v2 adapter and its router with
## made-up updates. Every line of the rule table (docs/BELT-RULES.md section 5, measured on Factorio 2.1) as a planted
## case: with the switch the item lands on the tick and place the game puts it, without it (the default) it waits at its
## lane's end as before. Then: a late read that contradicts the prediction, the underground mined, put back and turned,
## the edge of the sent area, two side belts onto one entrance. In each the items are counted: none appears or vanishes.
## The same rule against the game's own recordings: tools/belt_live/lines_replay.py on client/tests/data/belt_ug_join_*.json.
##
##   godot --headless --audio-driver Dummy --path client -s res://tests/belt_v2_ug_join_test.gd   (exit 1 on failure)

const NativeLibrary := preload("res://scripts/native_library.gd")
const BeltV2 := preload("res://scripts/world/belt_v2_adapter.gd")

const Y := 10820  # the run's middle
const T0 := 100
# units: a belt behind, the entrance, the exit, the belt after it; the side belts from the left (north) and right (south)
const BACK := 40
const IN := 41
const OUT := 42
const AHEAD := 43
const NORTH := 50
const SOUTH := 51

var fails := 0
var checks := 0


func _init() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_exists("BeltLaneRouterNative"):
		print("belt_v2_ug_join_test: SKIP (no native library)")
		quit(0)
		return
	if not ClassDB.instantiate("BeltLaneRouterNative").has_method("set_ug_join"):
		_check(false, "the library has no set_ug_join: rebuild belt_sim")
	else:
		_switch()
		_table()
		_hood()
		_late_reads()
		_mined_and_turned()
		_edge()
		_two_feeders()
	BeltV2.read_flags(PackedStringArray())
	print("belt_v2_ug_join_test: %d checks, %d failures" % [checks, fails])
	print("belt_v2_ug_join_test: %s" % ("PASS" if fails == 0 else "FAIL"))
	quit(1 if fails > 0 else 0)


func _check(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		fails += 1
		print("FAIL: " + what)


static func k(unit: int, line: int) -> int:
	return unit * 8 + line


## A lane record going from `a` (its entry end) to `b` (its exit end).
static func rec(key: int, kind: int, length: int, speed: int, a: Vector2i, b: Vector2i, nxt: int) -> Array:
	var m := (a + b) / 2
	return [key, kind, length, speed, b.x, b.y, m.x, m.y, a.x, a.y, 0, nxt]


## The run: a belt, an entrance in tile column 1, one tile between, the exit in column 3, a belt. Lane 1 is the north one.
static func run_lanes(speed: int) -> Array:
	var out: Array = []
	for line in [1, 2]:
		var y: int = Y + (-60 if line == 1 else 60)
		out.append(rec(k(BACK, line), 1, 256, speed, Vector2i(0, y), Vector2i(256, y), k(IN, line)))
		out.append(rec(k(IN, line), 3, 128, speed, Vector2i(256, y), Vector2i(384, y), k(IN, line + 2)))
		out.append(rec(k(IN, line + 2), 4, 512, speed, Vector2i(384, y), Vector2i(896, y), k(OUT, line)))
		out.append(rec(k(OUT, line), 3, 128, speed, Vector2i(896, y), Vector2i(1024, y), k(AHEAD, line)))
		out.append(rec(k(AHEAD, line), 1, 256, speed, Vector2i(1024, y), Vector2i(1280, y), 0))
	return out


## A side belt ending beside the tile in column `col`, from the north (its lane 1 is the east one) or the south (the west one).
static func side_lanes(unit: int, col: int, speed: int) -> Array:
	var cx := col * 256 + 128
	var out: Array = []
	for line in [1, 2]:
		if unit == NORTH:
			var x: int = cx + (60 if line == 1 else -60)
			out.append(rec(k(unit, line), 1, 256, speed, Vector2i(x, Y - 384), Vector2i(x, Y - 128), 0))
		else:
			var x: int = cx + (-60 if line == 1 else 60)
			out.append(rec(k(unit, line), 1, 256, speed, Vector2i(x, Y + 384), Vector2i(x, Y + 128), 0))
	return out


static func flat(recs: Array) -> PackedInt64Array:
	var out := PackedInt64Array()
	for r: Array in recs:
		for v in r:
			out.append(int(v))
	return out


## Reads of lanes as they were at `tick`: {lane key: [[unique id, place], ...]}, a lane in `lanes` without items as empty.
static func reads(lanes: Array, items: Dictionary, tick: int) -> PackedInt64Array:
	var out := PackedInt64Array()
	for key: int in lanes:
		var its: Array = items.get(key, [])
		out.append_array(PackedInt64Array([key, tick, its.size()]))
		for it: Array in its:
			out.append_array(PackedInt64Array([int(it[0]), 7, int(it[1]), 1]))
	return out


static func keys(recs: Array) -> Array:
	return recs.map(func(r: Array) -> int: return int(r[0]))


func _start(on: bool, lanes: Array, items: Dictionary) -> RefCounted:
	var a := PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off"])
	if on:
		a.append("--belt-v2-ug-join=on")
	BeltV2.read_flags(a)
	var ad: RefCounted = BeltV2.new()
	ad.route([{"t": "bs", "k": T0, "lm": flat(lanes), "sl": reads(keys(lanes), items, T0)}])
	return ad


func _to(ad: RefCounted, tick: int) -> void:
	ad.route([{"t": "bs", "k": tick}])


## {unique id: [lane key, place]}; an id held twice is a failure.
func _items(ad: RefCounted, what: String) -> Dictionary:
	var v: PackedInt64Array = ad.eng.call("items")
	var out := {}
	for i in range(0, v.size(), 5):
		_check(not out.has(v[i]), "%s: item %d is there twice" % [what, v[i]])
		out[v[i]] = [v[i + 1], v[i + 2]]
	_check(bool(ad.eng.call("ledger_ok")) and bool(ad.eng.call("check_blocks")), "%s: ledger and blocks" % what)
	return out


func _switch() -> void:
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2"]))
	_check(not BeltV2.ug_join, "off by default")
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-ug-join=on"]))
	_check(BeltV2.ug_join, "=on read")
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2"]))
	_check(not BeltV2.ug_join, "a new read puts the default back")


## The rule table. [name, exit?, side speed, underground speed, the side item's place, the main lane's item as [unit,
## line offset, place] (before its own step) or [], where the side item is one tick on: [lane key, place]]
func _table() -> void:
	var f := k(NORTH, 2)  # the lane that meets an entrance
	var e := k(NORTH, 1)  # and an exit
	var i1 := k(IN, 1)
	var o1 := k(OUT, 1)
	var cases: Array = [
		["entrance, nothing ahead", false, 8, 8, 0, [], [i1, 52]],
		["entrance, nothing ahead, the step partly used up", false, 8, 8, 7, [], [i1, 59]],
		["entrance, 64 behind the one ahead (the 117 of the recordings)", false, 8, 8, 0, [i1, 61], [i1, 117]],
		["entrance, the furthest back: 63 past", false, 8, 8, 0, [i1, 67], [i1, 123]],
		["entrance, an item exactly level with the lane: waits", false, 8, 8, 0, [i1, 68], [f, 0]],
		["entrance, an item just behind the lane isn't in the way", false, 8, 8, 0, [i1, 69], [i1, 52]],
		["entrance, the one ahead just gone under the ground: closer than 64", false, 32, 32, 0, [i1, 0], [i1, 28]],
		["entrance, the one ahead at the half's very front: 64 behind it", false, 32, 32, 0, [i1, 32], [i1, 64]],
		["entrance, a slow side belt onto a fast underground", false, 24, 32, 8, [], [i1, 39]],
		["entrance, a slow side belt's whole step", false, 8, 32, 0, [], [i1, 28]],
		["entrance, a fast side belt onto a slow underground", false, 24, 16, 8, [], [i1, 50]],
		["entrance, turbo onto yellow", false, 32, 8, 0, [], [i1, 52]],
		["exit, nothing ahead", true, 8, 8, 0, [], [o1, 59]],
		["exit, 64 behind the one ahead", true, 8, 8, 0, [o1, 61], [o1, 117]],
		["exit, the furthest back: past the half, under the ground", true, 8, 8, 0, [o1, 74], [k(IN, 3), 2]],
		["exit, an item exactly level: waits", true, 8, 8, 0, [o1, 75], [e, 0]],
		["exit, an item just behind isn't in the way", true, 8, 8, 0, [o1, 76], [o1, 59]],
		["exit, a slow side belt onto a fast underground", true, 24, 32, 8, [], [o1, 46]],
		["exit, a fast side belt onto a slow underground", true, 32, 8, 0, [], [o1, 59]],
	]
	for c: Array in cases:
		var from := e if bool(c[1]) else f
		for on: bool in [true, false]:
			var what := "%s (%s)" % [c[0], "on" if on else "off"]
			var items := {from: [[1, int(c[4])]]}
			if not (c[5] as Array).is_empty():
				items[int(c[5][0])] = [[2, int(c[5][1])]]
			var lanes := run_lanes(int(c[3])) + side_lanes(NORTH, 3 if bool(c[1]) else 1, int(c[2]))
			var ad := _start(on, lanes, items)
			var before := _items(ad, what).size()
			_to(ad, T0 + 1)
			var now := _items(ad, what)
			_check(now.size() == before and before == items.size(), "%s: %d items, then %d" % [what, before, now.size()])
			var want: Array = c[6] if on else [from, 0]
			_check(now.get(1) == want, "%s: at %s, want %s" % [what, now.get(1), want])


## Only the lane at the open half gets in; the one facing the hood stands for good, on an entrance and on an exit.
func _hood() -> void:
	for on: bool in [true, false]:
		for col in [1, 3]:
			var shut := k(NORTH, 1 if col == 1 else 2)
			var ad := _start(on, run_lanes(8) + side_lanes(NORTH, col, 8), {shut: [[1, 40], [2, 104]]})
			_to(ad, T0 + 300)
			var now := _items(ad, "hood")
			_check(now == {1: [shut, 0], 2: [shut, 64]}, "column %d, switch %s: the lane at the hood stands: %s" % [col, on, now])


## The game's word against the prediction, 7 ticks late: it wins, and the item is there once.
func _late_reads() -> void:
	var f := k(NORTH, 2)
	var i1 := k(IN, 1)
	var lanes := run_lanes(8) + side_lanes(NORTH, 1, 8)
	# the client let it in on tick 101; the game says it still stood at its lane's end on tick 104: it goes in after that
	var ad := _start(true, lanes, {f: [[1, 0]]})
	_to(ad, 110)
	_check(_items(ad, "late").get(1) == [k(IN, 3), 492], "joined on 101: %s" % [_items(ad, "late")])
	ad.route([{"t": "bs", "k": 111, "sl": reads([f, i1], {f: [[1, 0]]}, 104)}])
	var now := _items(ad, "late, still standing")
	_check(now == {1: [i1, 4]}, "the word that it stood at 104 wins, then it goes in on 105 (4 at 111): %s" % [now])
	# the game had it in, further back than the client: its place counts
	ad = _start(true, lanes, {f: [[1, 0]]})
	_to(ad, 110)
	ad.route([{"t": "bs", "k": 111, "sl": reads([i1, f], {i1: [[1, 90]]}, 104)}])
	now = _items(ad, "late, further back")
	_check(now == {1: [i1, 34]}, "the game's place at 104 (90) wins (34 at 111): %s" % [now])
	# a word every 5 ticks that it still stands, for as long as it does: never lost, never doubled
	ad = _start(true, lanes, {f: [[1, 0], [2, 64]]})
	for t in range(105, 206, 5):
		ad.route([{"t": "bs", "k": t, "sl": reads([f, i1, k(IN, 3)], {f: [[1, 0], [2, 64]]}, t)}])
		now = _items(ad, "standing words")
		_check(now == {1: [f, 0], 2: [f, 64]}, "tick %d: both where the game says: %s" % [t, now])
	# without the switch the item gets in by the game's word only, as before
	ad = _start(false, lanes, {f: [[1, 0]]})
	_to(ad, 110)
	_check(_items(ad, "off") == {1: [f, 0]}, "off: it waits: %s" % [_items(ad, "off")])
	ad.route([{"t": "bs", "k": 111, "sl": reads([i1, f], {i1: [[1, 90]]}, 104)}])
	_check(_items(ad, "off, told") == {1: [i1, 34]}, "off: the word puts it in: %s" % [_items(ad, "off, told")])


func _mined_and_turned() -> void:
	var f := k(NORTH, 2)
	var g := k(NORTH, 1)
	var side := side_lanes(NORTH, 1, 8)
	var start := {f: [[1, 0], [2, 64], [3, 128]], g: [[4, 0], [5, 64]]}
	# mined after the first got in: what is on the side belt stays on it and stands, the rest of the run keeps its items
	var ad := _start(true, run_lanes(8) + side, start)
	_to(ad, 102)
	_check(_items(ad, "mined").size() == 5, "five before")
	var gone := PackedInt64Array([k(IN, 1), k(IN, 2), k(IN, 3), k(IN, 4)])
	ad.route([{"t": "bs", "k": 103, "dl": gone}])
	_to(ad, 160)
	var now := _items(ad, "mined")
	_check(now == {2: [f, 0], 3: [f, 64], 4: [g, 0], 5: [g, 64]}, "mined: the side belt's four stand, the one on it went with it: %s" % [now])
	# put back: they go in again
	var again := run_lanes(8).filter(func(r: Array) -> bool: return int(r[0]) in gone)
	ad.route([{"t": "bs", "k": 161, "lm": flat(again), "sl": reads(keys(again), {}, 161)}])
	_to(ad, 162)
	now = _items(ad, "put back")
	_check(now.size() == 4 and now.get(2) == [k(IN, 1), 52] and now.get(4) == [g, 0], "put back: the next goes in: %s" % [now])
	# turned to face west: its open half is the east one, so the side belt's other lane gets in and this one stands
	ad = _start(true, side + run_lanes(8).filter(func(r: Array) -> bool: return int(r[0]) in gone), start)
	_to(ad, 101)
	_check(_items(ad, "turned").get(1) == [k(IN, 1), 52], "before the turn lane 2 gets in")
	var west: Array = []
	for line in [1, 2]:
		var y: int = Y + (60 if line == 1 else -60)
		west.append(rec(k(IN, line), 3, 128, 8, Vector2i(512, y), Vector2i(384, y), k(IN, line + 2)))
		west.append(rec(k(IN, line + 2), 4, 256, 8, Vector2i(384, y), Vector2i(128, y), 0))
	ad.route([{"t": "bs", "k": 102, "lm": flat(west), "sl": reads(keys(west), {}, 102)}])
	_to(ad, 103)
	now = _items(ad, "turned")
	_check(now.size() == 4 and now.get(4) == [k(IN, 2), 52] and now.get(2) == [f, 40], "turned: lane 1 gets in on the other lane, lane 2 runs up: %s" % [now])
	_to(ad, 260)
	now = _items(ad, "turned, later")
	_check(now.size() == 4 and now.get(2) == [f, 0] and now.get(3) == [f, 64], "turned: lane 2 stands for good: %s" % [now])


## The lane at the edge of what is sent: an entrance whose hidden lanes and exit aren't sent, one that comes later, one
## side lane alone.
func _edge() -> void:
	var f := k(NORTH, 2)
	var side := side_lanes(NORTH, 1, 8)
	var half := run_lanes(8).filter(func(r: Array) -> bool: return int(r[0]) in [k(BACK, 1), k(BACK, 2), k(IN, 1), k(IN, 2)])
	for r: Array in half:
		if int(r[1]) == 3:
			r[11] = -1
	var ad := _start(true, half + side, {f: [[1, 0], [2, 64]]})
	_to(ad, 101)
	var now := _items(ad, "edge")
	_check(now == {1: [k(IN, 1), 52], 2: [f, 56]}, "no hidden lanes sent: it goes in at the same place: %s" % [now])
	# the side belt sent before the underground: its items wait, then go in
	ad = _start(true, side, {f: [[1, 0], [2, 64]]})
	_to(ad, 130)
	_check(_items(ad, "edge, before") == {1: [f, 0], 2: [f, 64]}, "no underground yet: both stand: %s" % [_items(ad, "edge, before")])
	var run := run_lanes(8)
	ad.route([{"t": "bs", "k": 131, "lm": flat(run), "sl": reads(keys(run), {}, 131)}])
	_to(ad, 132)
	now = _items(ad, "edge, come")
	_check(now == {1: [k(IN, 1), 52], 2: [f, 56]}, "the underground came: the first goes in: %s" % [now])
	# only the lane that meets the exit is sent: the same place as with both
	ad = _start(true, run + [side_lanes(NORTH, 3, 8)[0]], {k(NORTH, 1): [[1, 0]]})
	_to(ad, 101)
	_check(_items(ad, "edge, one lane") == {1: [k(OUT, 1), 59]}, "one side lane alone onto an exit: %s" % [_items(ad, "edge, one lane")])


## Side belts from both sides onto one entrance: each fills its own lane, 64 apart, and no item is lost on the way.
func _two_feeders() -> void:
	var north := k(NORTH, 2)
	var south := k(SOUTH, 1)
	var lanes := run_lanes(8) + side_lanes(NORTH, 1, 8) + side_lanes(SOUTH, 1, 8)
	var items := {north: [], south: [], k(BACK, 1): [[21, 30], [22, 200]]}
	for i in 4:
		items[north].append([1 + i, i * 64])
		items[south].append([11 + i, i * 64])
	var ad := _start(true, lanes, items)
	_to(ad, 101)
	var now := _items(ad, "two")
	_check(now.get(1) == [k(IN, 1), 52] and now.get(11) == [k(IN, 2), 52], "both first ones go in on one tick, each on its lane: %s" % [now])
	for t in range(102, 420):
		_to(ad, t)
		now = _items(ad, "two")
		if now.size() != 10:
			_check(false, "tick %d: %d items of 10" % [t, now.size()])
			break
	var lane1 := 0
	for uid: int in now:
		if int(now[uid][0]) % 8 in [1, 3]:
			lane1 += 1
	_check(now.size() == 10 and lane1 == 6, "all ten on the run, the north's four and the belt's two on lane 1: %s" % [now])
	_check(int(now[1][0]) == k(AHEAD, 1) and int(now[1][1]) == 0, "the first is at the run's end: %s" % [now[1]])
