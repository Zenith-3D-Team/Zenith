extends RefCounted
## What a backdrop keeps of the game's picture besides its chunks, belts, hands and movers (backdrop_recorder.gd): shots,
## beams and explosions, turrets, collectors' arms and the chunks they catch, health bars, deaths, stumps and corpses,
## flames on creatures, legs, robots' loads, vehicles' colours, fluids and power, a platform's flight, and what is built,
## changed or lost meanwhile. backdrop_layers.gd draws them.
##
## Kinds of message (docs/PROTOCOL.md): some tell what happens and are kept as they come; some tell each time all
## there is, so the newest one from before the recording's start stands at its start (start()); `ts` tells turret by turret,
## `vc` vehicle by vehicle, `crp` chunk by chunk. Each is cut to the square (cut()), by a place in it or by its entity: a
## file may be given to others, and says nothing of the map beyond its picture.

const WireDecode := preload("res://scripts/net/wire_decode.gd")
const Wire := preload("res://scripts/util/wire.gd")

enum {EVENT, WHOLE, ONCE, TURRETS, CHANGE, PAINT, REMAINS, ADRIFT}
## ONCE: whole, and slow to change (all pipes' and heat pipes' contents, a long list): only as it stood at the start.
## CHANGE: the world's own: what is built, changed or gone, and what each machine is doing (`mst`, on a change only: the
## recorder takes all the square's from the game's world as the seconds start). ADRIFT: things thrown overboard, each once.
const KINDS := {
	"pj": WHOLE, "gf": WHOLE, "hp": WHOLE, "en": WHOLE, "ach": WHOLE, "acol": WHOLE, "legs": WHOLE, "seg": WHOLE, "cp": WHOLE,
	"rc": WHOLE, "tr": WHOLE, "pw": WHOLE, "plat": WHOLE, "terr": WHOLE, "sk": WHOLE, "fl": ONCE, "ht": ONCE, "ts": TURRETS,
	"vc": PAINT, "crp": REMAINS, "ptd": WHOLE, "pej": ADRIFT,
	"tf": EVENT, "died": EVENT, "afx": EVENT, "lt": EVENT, "rk": EVENT, "esnd": EVENT,
	"add": CHANGE, "upd": CHANGE, "del": CHANGE, "tv": CHANGE, "mst": CHANGE,
}
## Told seldom (on a change): heard from the handshake on, for a recording made any time later.
const SELDOM := ["terr", "vc", "crp", "ptd", "pej"]
## message -> its flat lists -> [numbers a record, where in it the place is (x, then y); -1: it goes by its unit, the first].
const FLAT := {
	"pj": {"p": [4, 2], "b": [6, 2], "x": [3, 1], "e": [3, 1]},
	"gf": {"l": [5, 2], "m": [3, 0]}, "sk": {"l": [3, -1]}, "vc": {"l": [3, -1]},
	"hp": {"l": [2, -1], "s": [2, -1]}, "en": {"l": [3, -1]}, "pw": {"l": [2, -1]}, "ht": {"l": [2, -1]}, "fl": {"l": [6, -1]},
	"rc": {"l": [3, -1], "q": [2, -1]},
}
## The same for lists of rows.
const ROWS := {
	"ts": {"l": -1}, "acol": {"l": -1, "g": -1}, "ach": {"l": 1}, "legs": {"l": -1}, "cp": {"l": -1}, "lt": {"l": 0},
	"pej": {"l": 1},
}
## Of a platform's record: what its flight looks like, nothing of its name or schedule.
const FLIGHT := ["i", "sp", "from", "to", "d", "loc", "len", "pa"]
## `died` and `afx` have the damage's type as `dt`, a file's messages their seconds: the type goes by another name there.
const DAMAGE := "dmt"


## Where a recording is, for cut(): the chunks within `radius` of `c0`; what flies, `wide` chunks further (space has no
## ground that ends there); `units` entity -> its chunk; `moving` the movers kept; `platform` the one looked at (0: none).
class Square:
	var c0 := Vector2i.ZERO
	var radius := 2
	var wide := 0
	var units := {}
	var moving := {}
	var platform := 0

	func _init(c0_: Vector2i, radius_: int, wide_ := 0, units_ := {}, moving_ := {}, platform_ := 0) -> void:
		c0 = c0_
		radius = radius_
		wide = wide_
		units = units_
		moving = moving_
		platform = platform_

	func _off(x: int, y: int) -> int:
		return maxi(absi(floori(x / 8192.0) - c0.x), absi(floori(y / 8192.0) - c0.y))

	func has_place(x: int, y: int) -> bool:
		return _off(x, y) <= radius

	func sees(x: int, y: int) -> bool:
		return _off(x, y) <= radius + wide

	func has_chunk(cx: int, cy: int) -> bool:
		return maxi(absi(cx - c0.x), absi(cy - c0.y)) <= radius

	func has_unit(unit: int) -> bool:
		if moving.has(unit):
			return true
		var c: Variant = units.get(unit)
		return c is Vector2i and maxi(absi(c.x - c0.x), absi(c.y - c0.y)) <= radius


var _whole := {}  # message -> its newest whole update's parts, all of them
var _coming := {}  # message -> the parts so far of one still coming
var _turrets := {}  # unit -> its newest `ts` row
var _paint := {}  # unit -> its newest colour, as `vc` has it: [unit, 0xRRGGBB or -1, alpha]
var _remains := {}  # Vector2i chunk -> what lies there, `crp`'s list as it came
var _adrift := {}  # [item, x, y, tick] -> a `pej` row, till it vanishes


## A message (plain) from before the start.
func note(msg: Dictionary) -> void:
	var t := str(msg.get("t", ""))
	match KINDS.get(t, EVENT):
		WHOLE, ONCE:
			if t == "acol" and not msg.has("l"):
				return  # (chunks caught, nothing that stands)
			var part := int(msg.get("part", 1))
			var parts: Array = _coming.get(t, [])
			if parts.any(func(p: Dictionary) -> bool: return int(p.get("k", 0)) != int(msg.get("k", 0)) or int(p.get("part", 1)) == part):
				parts = []
			parts.append(msg)
			_coming[t] = parts
			if parts.size() >= int(msg.get("parts", 1)):
				_whole[t] = parts
				_coming.erase(t)
		TURRETS:
			for row in Wire.array(msg.get("l")):
				if row is Array and (row as Array).size() >= 4:
					_turrets[int(row[0])] = row
		PAINT:
			var l := Wire.array(msg.get("l"))
			for i in range(0, l.size() - 2, 3):
				_paint[int(l[i])] = l.slice(i, i + 3)
		REMAINS:
			var chunk := Vector2i(int(msg.get("cx", 0)), int(msg.get("cy", 0)))
			var l := Wire.array(msg.get("l"))
			if l.is_empty():
				_remains.erase(chunk)
			else:
				_remains[chunk] = l
		ADRIFT:
			for row in Wire.array(msg.get("l")):
				if row is Array and (row as Array).size() >= 7:
					_adrift[[int(row[0]), int(row[1]), int(row[2]), int(row[5])]] = row
			for key: Array in _adrift.keys():
				if int(_adrift[key][6]) <= int(msg.get("k", 0)):
					_adrift.erase(key)


## Another surface: what lies there is told anew.
func left_surface() -> void:
	_remains.clear()
	_whole.erase("ptd")
	_adrift.clear()


## The seldom told ones that another recording's notes have too.
func keep_seldom(from: RefCounted) -> void:
	for t: String in SELDOM:
		if from._whole.has(t):
			_whole[t] = from._whole[t]
	_paint = from._paint.duplicate()
	_remains = from._remains.duplicate()
	_adrift = from._adrift.duplicate()


## What lay in the square at the start, chunk by chunk (a still picture has them too).
func remains(k: int, square: Square) -> Array:
	var out: Array = []
	for chunk: Vector2i in _remains:
		if square.has_chunk(chunk.x, chunk.y):
			out.append({"t": "crp", "k": k, "cx": chunk.x, "cy": chunk.y, "l": _remains[chunk], "dt": 0.0})
	return out


## What stood at the start, as the file's messages at 0 s, on tick `k`. `cut`: cuts one to the square.
func start(k: int, cut_to: Callable) -> Array:
	var out: Array = []
	var told: Array = _whole.values()
	if not _turrets.is_empty():
		var rows: Array = []
		for row: Array in _turrets.values():
			row = row.duplicate()
			row[2] = 0  # (its shots were fired before)
			rows.append(row)
		told.append([{"t": "ts", "l": rows}])
	if not _paint.is_empty():
		var l: Array = []
		for of: Array in _paint.values():
			l.append_array(of)
		told.append([{"t": "vc", "l": l}])
	var adrift := _adrift.values().filter(func(row: Array) -> bool: return int(row[6]) > k)
	if not adrift.is_empty():
		told.append([{"t": "pej", "l": adrift}])
	for parts: Array in told:
		var left: Array = []
		for msg: Dictionary in parts:
			var part: Dictionary = (cut_to.call(msg) as Dictionary).duplicate()
			if part.is_empty():
				continue  # (another platform's, or on the ground)
			if str(part["t"]) == "acol":
				part.erase("g")
			part["k"] = k
			part["dt"] = 0.0
			if not _empty(part):
				left.append(part)
		for i in left.size():  # (a list is taken with its last part)
			if left[i].has("parts"):
				left[i]["part"] = i + 1
				left[i]["parts"] = left.size()
		out.append_array(left)
	return out


## Nothing to draw in it: at the start that needs no telling.
static func _empty(msg: Dictionary) -> bool:
	for key: String in ["l", "p", "b", "x", "m", "s"]:
		if msg.get(key) is Array and not (msg[key] as Array).is_empty():
			return false
	return true


## A message (plain) cut to the square: a new one, or {} when it is about something outside.
static func cut(msg: Dictionary, square: Square) -> Dictionary:
	var t := str(msg.get("t", ""))
	var copy := msg.duplicate()
	if FLAT.has(t):
		for key: String in FLAT[t]:
			if msg.has(key):
				copy[key] = _cut_flat(Wire.array(msg[key]), FLAT[t][key][0], FLAT[t][key][1], square)
		if t == "gf":
			_cut_marks(copy)
			copy.erase("fl")  # (the force's flares on the whole surface, for the map)
			copy.erase("si")
		return copy
	if ROWS.has(t):
		if t == "cp":  # (nor where a pod is going)
			copy["l"] = Wire.array(msg.get("l")).map(func(row: Variant) -> Variant:
				return row.slice(0, 3) + [""] + row.slice(4) if row is Array and row.size() >= 4 else row)
			msg = copy
		for key: String in ROWS[t]:
			if msg.has(key):
				var at: int = ROWS[t][key]
				copy[key] = Wire.array(msg[key]).filter(func(row: Variant) -> bool:
					if not (row is Array) or (row as Array).size() < at + 2:
						return false
					return square.sees(int(row[at]), int(row[at + 1])) if at >= 0 else square.has_unit(int(row[0])))
		if t == "lt":  # (`f`, a flash from anywhere on the surface, isn't shown in a backdrop, fx.gd)
			copy.erase("f")
			return copy if not (copy.get("l", []) as Array).is_empty() else {}
		if t == "pej":
			copy.erase("si")
			return copy if not (copy["l"] as Array).is_empty() else {}
		return copy
	match t:
		"tf":
			return copy if square.has_unit(int(msg.get("u", 0))) or square.sees(int(msg.get("x", 0)), int(msg.get("y", 0))) else {}
		"died", "afx", "rk", "esnd":
			return copy if square.sees(int(msg.get("x", 0)), int(msg.get("y", 0))) else {}
		"add", "upd":
			var e := Wire.array(msg.get("e"))
			if e.size() < 5 or not square.has_place(int(e[2]), int(e[3])):
				return {}
			copy["e"] = cut_record(e, square)
			return copy
		"del":
			var unit := int(msg.get("u", 0))
			return copy if (square.has_unit(unit) if unit > 0 else square.has_place(int(msg.get("x", 0)), int(msg.get("y", 0)))) else {}
		"crp", "tv":
			return copy if square.has_chunk(int(msg.get("cx", 0)), int(msg.get("cy", 0))) else {}
		"mst":  # (an empty one means "forget them all": never made of one that had only others')
			copy["l"] = []
			var l := Wire.array(msg.get("l"))
			for i in range(0, l.size() - 1, 2):
				if square.has_unit(int(l[i])):
					copy["l"].append_array([l[i], l[i + 1]])
			return copy if not (copy["l"] as Array).is_empty() else {}
		"ptd":  # (in whole tiles; an empty one: all are mended)
			copy["l"] = []
			copy.erase("si")
			var l := Wire.array(msg.get("l"))
			for i in range(0, l.size() - 2, 3):
				if square.has_place(int(l[i]) * 256, int(l[i + 1]) * 256):
					copy["l"].append_array([l[i], l[i + 1], l[i + 2]])
		"seg":
			copy["l"] = Wire.array(msg.get("l")).filter(func(row: Variant) -> bool:
				var parts := Wire.array(row[2]) if row is Array and (row as Array).size() >= 3 else []
				for i in range(0, parts.size() - 3, 4):
					if square.sees(int(parts[i + 1]), int(parts[i + 2])):
						return true
				return false)
		"tr":
			copy["l"] = []
			for row in Wire.array(msg.get("l")):
				if row is Array and (row as Array).size() >= 7 and Wire.array(row[6]).any(func(u: Variant) -> bool: return square.has_unit(int(u))):
					row = (row as Array).duplicate()
					row[5] = ""  # (where it is going is not in the picture)
					copy["l"].append(row)
		"plat":
			return _flight(msg, square.platform)
	return copy


## An entity's record (`ents`, `add`, `upd`) without the far ends of its wires that lie outside the square (`wf`): the same
## one when it has none there.
static func cut_record(e: Array, square: Square) -> Array:
	if e.size() < 6 or not (e[5] is Dictionary) or not (e[5] as Dictionary).has("wf"):
		return e
	var wf := Wire.array(e[5]["wf"])
	var left: Array = []
	for i in range(0, wf.size() - 3, 4):
		if square.has_place(int(e[2]) + int(wf[i + 1]), int(e[3]) + int(wf[i + 2])):
			left.append_array(wf.slice(i, i + 4))
	if left.size() == wf.size():
		return e
	var out := e.duplicate()
	var extra := (e[5] as Dictionary).duplicate()
	if left.is_empty():
		extra.erase("wf")
	else:
		extra["wf"] = left
	out[5] = extra
	return out


## The names of the marks left in a cut `gf`, and not the square round the player its list was whole for (`ma`): of what
## lies outside the picture nothing can be said to be gone.
static func _cut_marks(copy: Dictionary) -> void:
	copy.erase("ma")
	var m: Array = copy.get("m", [])
	var was := Wire.array(copy.get("mn"))
	var names: Array = []
	for i in range(2, m.size(), 3):
		var k := int(m[i]) - 1
		var name := str(was[k]) if k >= 0 and k < was.size() else ""
		if not names.has(name):
			names.append(name)
		m[i] = names.find(name) + 1
	if m.is_empty():
		copy.erase("m")
		copy.erase("mn")
	else:
		copy["mn"] = names


static func to_file(msg: Dictionary) -> Dictionary:
	if msg.get("dt") is String:
		msg[DAMAGE] = msg["dt"]
	return msg


## As the bridge sent it.
static func from_file(msg: Dictionary) -> Dictionary:
	msg = msg.duplicate()
	msg["dt"] = str(msg.get(DAMAGE, ""))
	return msg


static func _cut_flat(l: Array, width: int, at: int, square: Square) -> Array:
	var out: Array = []
	for i in range(0, l.size() - width + 1, width):
		if square.sees(int(l[i + at]), int(l[i + at + 1])) if at >= 0 else square.has_unit(int(l[i])):
			out.append_array(l.slice(i, i + width))
	return out


## A `plat` with only the platform looked at, and of it only its flight; {} without it.
static func _flight(msg: Dictionary, platform: int) -> Dictionary:
	for rec in Wire.array(msg.get("l")):
		if platform > 0 and rec is Dictionary and int(rec.get("i", 0)) == platform:
			var flight := {}
			for key: String in FLIGHT:
				if rec.get(key) != null:
					flight[key] = rec[key]
			return {"t": "plat", "k": msg.get("k", 0), "l": [flight], "days": msg.get("days", [])}
	return {}
