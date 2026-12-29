extends RefCounted
## What stands at the moment a menu backdrop's recording starts (backdrop_recorder.gd): the belts with every item at
## its place on one and the same tick, and where the movers, the hands and the ground items are.
##
## After the resync the bridge tells the belt lanes one by one, on a busy square over about six seconds. Recorded from
## the first of them on, each lane was known from another moment: the menu put them side by side, the items of one lane
## didn't fit the next one's, and most belts stood. So the recorder first listens (the lead, note()) till the bridge
## has told the whole square (`bs` `ld`), and then takes the lanes' items from the client's own belt engine, which has
## them all on one tick (take()). The recording's seconds start there; nothing before it is in the file but this state.
##
## messages() makes the file's messages of it, on the recorder's worker. The belts' is a `bs` with `whole` 1.

const WireDecode := preload("res://scripts/net/wire_decode.gd")
const Wire := preload("res://scripts/util/wire.gd")

## The lead's updates are kept this many ticks: the engine may stand behind the newest of them, and an inserter's
## swing told before the start may land after it.
const KEEP := 240
## A mover not told of for this many ticks is gone (every one in reach is told of all the time).
const MOVER_SEEN := 60
## The belts' engine is never this many ticks past the newest update: then its clock is wrong (put_right()).
const AHEAD := 600
## A source's rate and progress in `ss` and `sv`; the kinds the belt engine plans by itself (a drill, its bonus).
const SCHED_SCALE := 16777216
const DRILLS := [1, 6]
## The ids of items the belt engine made up itself have this bit; the menu's engine counts its own from 1 again, so the
## start's get numbers no counter comes to (lines_v2.h, the ranges below 2^52).
const MADE_UP := 1 << 51
const MADE_UP_HERE := MADE_UP | (1 << 49) | (1 << 40)

## Lane key -> its newest `lm` row; source id -> its newest `ss` row, `sv` row; belt unit -> its newest `of`; item id -> its
## quality's name, its spoil tick (`qu`, `sp`); inserter -> its newest `ie` row, `ih` row; [splitter, side] -> its row of
## fronts that stand (`sx`).
var _metas := {}
var _schedules := {}
var _puts := {}
var _off := {}
var _quality := {}
var _spoil := {}
var _hands := {}
var _held := {}
var _standing := {}
var _square := {}  # the newest `fx`, `fy`, `fr`
var _ring: Array = []  # [tick, message], in order
var _ground: Array = []  # the newest `gi` update's parts
var _newest := 0  # the newest tick heard

## The engine's tick and its items then ([lane, place, id, item, stack, ...], front first along each line), and the
## lanes it has.
var tick := -1
var _items := PackedInt64Array()
var _lanes := PackedInt64Array()


## A live update of the lead (`bs` and the hands' ones already plain). `near`: whether a lane, by its key, is one of the square's.
func note(msg: Dictionary, near: Callable) -> void:
	var t := str(msg.get("t", ""))
	var k := int(msg.get("k", 0))
	_newest = maxi(_newest, k)
	match t:
		"bs":
			_note_lanes(msg, near)
		"ih":
			for row: Array in rows(msg.get("l"), 4, int(msg.get("z", 0)) == 1):
				_held[int(row[0])] = row
			return
		"gi":
			if _ground.is_empty() or int(_ground[0].get("k", 0)) != k:
				_ground = []
			_ground.append(msg)
			return
		"rb":
			return  # (the recorder keeps the robots itself)
	_ring.append([k, msg])
	while int(_ring[0][0]) < k - KEEP:
		_settle(_ring.pop_front()[1])


## The rows of an update no newer than the start: what is told again when it changes. (Later ones follow by themselves.)
func _settle(msg: Dictionary) -> void:
	if str(msg["t"]) == "ie":
		for row: Array in rows(msg.get("l"), 9, int(msg.get("z", 0)) == 1):
			if int(row[0]) != 6:  # (6: an item put on a belt, not where a hand is)
				_hands[int(row[1])] = row
	if str(msg["t"]) != "bs":
		return
	for row: Array in rows(msg.get("ss"), 11, false):
		var id := int(row[0])
		if int(row[10]) == 4:
			_schedules.erase(id)
			_puts.erase(id)
			continue
		if _puts.has(id):  # (the newer schedule; which put is announced stays, as the engine keeps it)
			var put: Array = _puts[id]
			if _schedules.has(id) and int(_schedules[id][2]) != int(row[2]):
				put[6] = 0  # (its place was on another lane)
			put[8] = row[10]
			put[9] = row[7]
			put[10] = row[8]
			put[11] = row[6]
		_schedules[id] = row
	for row: Array in rows(msg.get("sv"), 12, false):
		if _schedules.has(int(row[0])) and int(_schedules[int(row[0])][1]) in DRILLS:
			_puts[int(row[0])] = row
	for row: Array in rows(msg.get("sx"), 7, false):
		if int(row[3]) == -1 and (int(row[5]) != 0 or int(row[6]) != 0):
			_standing[[int(row[0]), int(row[1])]] = row
		else:
			_standing.erase([int(row[0]), int(row[1])])  # (it flows)


func _note_lanes(msg: Dictionary, near: Callable) -> void:
	for key in Wire.array(msg.get("dl")):
		_metas.erase(int(key))
	var a := Wire.array(msg.get("lm"))
	for i in range(0, a.size() - 11, 12):
		if near.call(int(a[i])):
			_metas[int(a[i])] = a.slice(i, i + 12)
	for entry: Array in [["of", _off], ["qu", _quality], ["sp", _spoil]]:
		var l := Wire.array(msg.get(entry[0]))
		for i in range(0, l.size() - 1, 2):
			entry[1][int(l[i])] = l[i + 1]
	for key: String in ["fx", "fy", "fr"]:
		if msg.has(key):
			_square[key] = msg[key]


## The belts now, from the running belt engine `v2` (belt_v2_adapter.gd). Returns the square's lanes that are not on
## it (on v1, the few it can't run): their items are to be asked for.
func take(v2: RefCounted) -> Array:
	_items = v2.eng.call("snapshot")
	tick = int(v2.eng.call("tick"))
	if tick > _newest + AHEAD:
		print("backdrop: the belts' clock is at %d, the newest update at %d: that one's tick is taken" % [tick, _newest])
		tick = _newest
	_lanes = v2.v2_keys()
	var on := {}
	for key in _lanes:
		on[key] = true
	return _metas.keys().filter(func(key: int) -> bool: return not on.has(key))


## A file's live messages (in order) whose start (`whole`) lies on a tick far from the first update after it: recorded while
## the belts' clock was wrong (belt_items.gd without_lone_holds()). The start's messages go to the tick before that update, in place.
## `places`: where a message's lists have ticks (menu_background.gd _tick_places()).
static func put_right(live: Array, places: Callable) -> void:
	var wrong := -1
	var right := -1
	for msg: Dictionary in live:
		var k := int(msg.get("k", 0))
		if wrong < 0:
			if msg.has("whole"):
				wrong = k
		elif k != wrong:
			right = k - 1
			break
	if right < 0 or absi(wrong - right) <= AHEAD:
		return
	var moved := 0
	for msg: Dictionary in live:
		if int(msg.get("k", 0)) != wrong:
			continue
		var at: Dictionary = places.call(msg)
		for key: String in at:
			for i: int in at[key]:
				if int(msg[key][i]) == wrong:
					msg[key][i] = right
		msg["k"] = right
		moved += 1
	print("menu: the backdrop's start was on tick %d, its updates begin at %d: put right (%d messages)" % [wrong, right + 1, moved])


## The start as the file's messages, all at 0 s. `cut` cuts one to the square, as the recorder cuts a live update.
func messages(cut: Callable) -> Array:
	for entry: Array in _ring:
		if int(entry[0]) <= tick:
			_settle(entry[1])
	var out: Array = [cut.call(_belts())]
	var movers := {}
	var swings := {}
	var stacks := {}
	var later: Array = []
	for entry: Array in _ring:
		var k := int(entry[0])
		var msg: Dictionary = entry[1]
		var t := str(msg["t"])
		if t == "mv":
			if k >= int(_ring[-1][0]) - MOVER_SEEN:
				for rec: Array in cut.call(msg)["l"]:
					movers[int(rec[0])] = rec
		elif k > tick:
			later.append(cut.call(msg))  # (heard, but the engine hadn't come to it yet)
		elif t == "hsw":
			for row: Array in rows(msg.get("l"), 11, int(msg.get("z", 0)) == 1):
				if int(row[0]) != 2:  # (2: a take, which ends no swing)
					swings[int(row[1])] = row
			var bs := Wire.array(msg.get("bs"))
			for i in range(0, bs.size() - 1, 2):
				stacks[int(bs[i])] = bs[i + 1]
	out.append(_message("mv", movers.values()))
	out.append(cut.call(_message("ih", _flat(_held.values()))))
	out.append(cut.call(_message("ie", _flat(_hands.values()))))
	var under_way := _under_way(swings.values(), stacks)
	if not under_way.is_empty():
		var swing := _message("hsw", _flat(under_way))
		swing["bs"] = []
		for row: Array in under_way:
			if stacks.has(int(row[1])):
				swing["bs"].append_array([row[1], stacks[int(row[1])]])
		out.append(cut.call(swing))
	for msg: Dictionary in _ground:
		var part: Dictionary = cut.call(msg)
		part["k"] = tick
		out.append(part)
	# (`mv` too when nothing moved: it is what ends the last loop's movers.)
	out = out.filter(func(m: Dictionary) -> bool: return str(m["t"]) in ["bs", "gi", "mv"] or not (m["l"] as Array).is_empty())
	out.append_array(later)
	for i in out.size():
		out[i] = (out[i] as Dictionary).duplicate()
		out[i]["dt"] = 0.0
	return out


## The swings that have items to put down after the start, with only these: a hand puts its items down one after another
## (`stacks`: how many at once), as far apart as the belt needs to make room (as BeltLinesNative's hsw_batch plans them).
func _under_way(swings: Array, stacks: Dictionary) -> Array:
	var speeds := {}
	for row: Array in _metas.values():
		speeds[int(row[0]) >> 3] = int(row[3])
	var out: Array = []
	for row: Array in swings:
		if int(row[0]) != 1:
			continue
		var first := int(row[2]) + int(row[6])
		var speed := maxi(1, speeds.get(int(row[7]), 8))
		var apart := (64 + speed - 1) / speed
		var down := 0 if first > tick else (tick - first) / apart + 1
		var left := int(row[4]) - down * maxi(1, int(stacks.get(int(row[1]), 1)))
		if left > 0:
			var rest := row.duplicate()
			rest[4] = left
			rest[6] = int(row[6]) + down * apart
			out.append(rest)
	return out


## The drills' newest puts. A put with 4 in its flags says the bridge won't read the lane for the next one: the engine then
## plans that one itself. One that has come by the start is on the belt already, so it is not to be planned again.
func _announced() -> Array:
	var out: Array = []
	for id: int in _puts:
		var row: Array = _puts[id].duplicate()
		var rate := int(row[11])
		if int(row[3]) & 4 != 0 and rate > 0:
			# (The first put after the row's own tick, as BeltLinesNative's sched_parts reckons it.)
			var nth := maxi(1, floori(float(int(row[2]) - int(row[10])) * rate / SCHED_SCALE) - 1)
			var at := -1
			while at <= int(row[2]):
				at = int(row[10]) + floori(float(nth * SCHED_SCALE - int(row[9])) / rate) + 2
				nth += 1
			if at <= tick:
				row[3] = int(row[3]) & ~4
		out.append(row)
	return out


## Every lane of the square with its items, all read on `tick`.
func _belts() -> Dictionary:
	var items := {}
	for key in _lanes:
		if _metas.has(key):
			items[key] = []
	var qu: Array = []
	var sp: Array = []
	var made_up := 0
	for i in range(0, _items.size() - 4, 5):
		var lane: Variant = items.get(_items[i])
		if lane == null:
			continue
		var id := _items[i + 2]
		if id & MADE_UP != 0:
			made_up += 1
			id = MADE_UP_HERE + made_up
		(lane as Array).append([_items[i + 1], id, _items[i + 3], _items[i + 4]])
		if _quality.has(id):
			qu.append_array([id, _quality[id]])
		if _spoil.has(id):
			sp.append_array([id, _spoil[id]])
	var sl: Array = []
	for key: int in items:
		var lane: Array = items[key]
		lane.sort()  # (front first: a ring's line may begin in the middle of a lane)
		sl.append_array([key, tick, lane.size()])
		for item: Array in lane:
			sl.append_array([item[1], item[2], item[0], item[3]])
	var of: Array = []
	for unit: int in _off:
		of.append_array([unit, _off[unit]])
	# The fronts that stand, as standing now: the bridge says so only every 300 ticks, and the menu's engine takes no news
	# that old. Without them every queue at a splitter moved up at a loop's start.
	var sx: Array = []
	for row: Array in _standing.values():
		sx.append_array([row[0], row[1], tick, -1, mini(row[4], tick), row[5], row[6]])
	var msg := {"t": "bs", "k": tick, "p": 6, "part": 1, "parts": 1, "whole": 1, "lm": _flat(_metas.values()), "sl": sl,
		"ss": _flat(_schedules.values()), "sv": _flat(_announced()), "sx": sx, "qu": qu, "sp": sp, "of": of}
	msg.merge(_square)
	return msg


func _message(t: String, l: Array) -> Dictionary:
	return {"t": t, "k": tick, "p": 2, "part": 1, "parts": 1, "l": l}


static func _flat(list: Array) -> Array:
	var out: Array = []
	for row: Array in list:
		out.append_array(row)
	return out


## A flat list's records of `width` numbers, a delta-coded one's (`deltas`: each against the one before) written out.
static func rows(list: Variant, width: int, deltas: bool) -> Array:
	var l := Wire.array(list)
	var out: Array = []
	var sums: Array = []
	sums.resize(width)
	sums.fill(0)
	for i in range(0, l.size() - width + 1, width):
		for j in width:
			sums[j] = int(sums[j]) + int(l[i + j]) if deltas else int(l[i + j])
		out.append(sums.duplicate())
	return out
