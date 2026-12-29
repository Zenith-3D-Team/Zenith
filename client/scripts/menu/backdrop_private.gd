extends RefCounted
## A backdrop file may be given to others: what it holds of places, things and names outside its picture is taken out
## as it is written. cut() works from the file's own contents alone (its chunks are the picture), so files recorded
## before it are cleaned by the same function (backdrop_list.gd, when their folder is opened). It changes nothing that
## is drawn: a shot's end outside the picture is moved to the picture's edge.
## Still in the file: the prototypes' lists (names and sound files of the game's mods, which drawing needs), the far end
## of a robot's leg that crosses the edge, and the parts past the edge of a demolisher that is partly in the picture.

const Settings := preload("res://scripts/menu/settings.gd")
const Wire := preload("res://scripts/util/wire.gd")

## Set in a file that has been cut.
const MARK := "only"

## --menu-backdrop-only=off (Compatibility): files are written and left as before.
static var on := Settings.arg_value("--menu-backdrop-only=") != "off"


## `data` (a backdrop file's contents) with nothing from outside its picture; a new Dictionary where it changes, `data`'s
## messages untouched. Unchanged when off, or without a chunk to tell where the picture is.
static func cut(data: Dictionary) -> Dictionary:
	if not on:
		return data
	var centre := Wire.array(data.get("center"))
	if centre.size() < 2:
		return data
	var c0 := Vector2i(floori(float(centre[0]) / 32.0), floori(float(centre[1]) / 32.0))
	var messages := Wire.array(data.get("messages"))
	var radius := -1
	var units := {}  # entities and movers that are in the picture
	var planets := {str(data.get("planet", "")): true}  # the planets its sky shows
	for m: Variant in messages:
		if not m is Dictionary:
			continue
		match str(m.get("t", "")):
			"chunk":
				radius = maxi(radius, maxi(absi(int(m.get("cx", 0)) - c0.x), absi(int(m.get("cy", 0)) - c0.y)))
			"ents":
				for e: Variant in Wire.array(m.get("e")):
					_note_unit(units, e)
			"add", "upd":
				_note_unit(units, m.get("e"))
			"mv":
				for r: Variant in Wire.array(m.get("l")):
					_note_unit(units, r)
			"plat":
				for rec: Variant in Wire.array(m.get("l")):
					if rec is Dictionary:
						for key: String in ["from", "to", "loc"]:
							planets[str(rec.get(key, ""))] = true
	if radius < 0:
		return data
	var wide := 2 if bool(data.get("space", false)) else 0  # (backdrop_recorder.gd SPACE_REACH)
	var lo := (c0 - Vector2i.ONE * (radius + wide)) * 8192
	var hi := (c0 + Vector2i.ONE * (radius + wide + 1)) * 8192 - Vector2i.ONE
	var out: Array = []
	for m: Variant in messages:
		if not m is Dictionary:
			out.append(m)
			continue
		var t := str(m.get("t", ""))
		var copy: Dictionary = m
		match t:
			"terr":  # (every territory of the planet, chunk by chunk)
				copy = m.duplicate()
				copy.erase("c")
				var kept: Array = []
				for territory: Variant in Wire.array(m.get("l")):
					var flat := Wire.array(territory)
					var inside: Array = []
					for i in range(0, flat.size() - 1, 2):
						if maxi(absi(int(flat[i]) - c0.x), absi(int(flat[i + 1]) - c0.y)) <= radius:
							inside.append_array([flat[i], flat[i + 1]])
					if not inside.is_empty():
						kept.append(inside)
				copy["l"] = kept
			"plat":  # (the days of every planet a platform is at or flies between)
				copy = m.duplicate()
				copy["days"] = _named(Wire.array(m.get("days")), planets)
			"died", "afx":  # (where the attacker stood)
				if m.has("cx") and not _in(int(m.get("cx", 0)), int(m.get("cy", 0)), lo, hi):
					copy = m.duplicate()
					copy.erase("cx")
					copy.erase("cy")
			"tf":
				copy = m.duplicate()
				copy["x"] = clampi(int(m.get("x", 0)), lo.x, hi.x)
				copy["y"] = clampi(int(m.get("y", 0)), lo.y, hi.y)
			"pj":
				if m.has("b"):  # [id, name, from x, y, to x, y, ...]
					copy = m.duplicate()
					var beams := Wire.array(m.get("b")).duplicate()
					for i in range(0, beams.size() - 5, 6):
						var end := _to_edge(Vector2(float(beams[i + 2]), float(beams[i + 3])),
							Vector2(float(beams[i + 4]), float(beams[i + 5])), lo, hi)
						beams[i + 4] = end.x
						beams[i + 5] = end.y
					copy["b"] = beams
			"ts":  # [unit, orientation, shots, gun, target x, y]
				copy = m.duplicate()
				copy["l"] = Wire.array(m.get("l")).map(func(row: Variant) -> Variant:
					if not row is Array or row.size() < 6 or _in(int(row[4]), int(row[5]), lo, hi):
						return row
					var turned: Array = row.duplicate()
					turned[4] = clampi(int(row[4]), lo.x, hi.x)
					turned[5] = clampi(int(row[5]), lo.y, hi.y)
					return turned)
			"cp":  # [unit, state, destination type, surface, landing x, y]
				copy = m.duplicate()
				copy["l"] = Wire.array(m.get("l")).map(func(row: Variant) -> Variant:
					if not row is Array or row.size() < 6 or _in(int(row[4]), int(row[5]), lo, hi):
						return row
					return row.slice(0, 4))
			"tr":  # [id, state, manual, speed, stop unit, destination, carriages, colours?]
				copy = m.duplicate()
				copy["l"] = Wire.array(m.get("l")).map(func(row: Variant) -> Variant: return _train(row, units))
		out.append(copy)
	var cut_data := data.duplicate()
	cut_data["messages"] = out
	var spin: Variant = data.get("spin")
	if spin is Dictionary:
		var told: Dictionary = (spin as Dictionary).duplicate()
		told["l"] = _named(Wire.array(told.get("l")), planets)
		cut_data["spin"] = told
	cut_data[MARK] = 1
	return cut_data


## A record that starts [unit, ...].
static func _note_unit(units: Dictionary, record: Variant) -> void:
	if record is Array and not (record as Array).is_empty() and int(record[0]) != 0:
		units[int(record[0])] = true


## The rows [name, ...] whose name is one of `names`.
static func _named(rows: Array, names: Dictionary) -> Array:
	return rows.filter(func(row: Variant) -> bool: return row is Array and not (row as Array).is_empty() and names.has(str(row[0])))


## A train's record without the wagons and the stop that aren't in the picture.
static func _train(row: Variant, units: Dictionary) -> Variant:
	if not row is Array or (row as Array).size() < 7:
		return row
	var out: Array = (row as Array).duplicate()
	if not units.has(int(out[4])):
		out[4] = 0
	var carriages := Wire.array(out[6])
	var colours := Wire.array(out[7]) if out.size() >= 8 else []
	var left: Array = []
	var painted: Array = []
	for i in carriages.size():
		if units.has(int(carriages[i])):
			left.append(carriages[i])
			if i < colours.size():
				painted.append(colours[i])
	out[6] = left
	if out.size() >= 8:
		out[7] = painted
	return out


static func _in(x: int, y: int, lo: Vector2i, hi: Vector2i) -> bool:
	return x >= lo.x and x <= hi.x and y >= lo.y and y <= hi.y


## `to`, or the point where the line to it from `from` leaves lo..hi.
static func _to_edge(from: Vector2, to: Vector2, lo: Vector2i, hi: Vector2i) -> Vector2i:
	var part := 1.0
	for axis in 2:
		if to[axis] > hi[axis] and to[axis] > from[axis]:
			part = minf(part, (hi[axis] - from[axis]) / (to[axis] - from[axis]))
		elif to[axis] < lo[axis] and to[axis] < from[axis]:
			part = minf(part, (lo[axis] - from[axis]) / (to[axis] - from[axis]))
	var at := from.lerp(to, clampf(part, 0.0, 1.0))
	return Vector2i(clampi(roundi(at.x), lo.x, hi.x), clampi(roundi(at.y), lo.y, hi.y))
