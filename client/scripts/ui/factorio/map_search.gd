extends RefCounted
## M4: Factorio 2.0's map search, the remote view's Search (FFF-400, FFF-426; 2.0.0's changelog: "a surface wide
## search for recipe production, resources and train stations", and the map tags). What the text finds on the
## shown surface, as a list (map_view.gd's search panel) and highlighted on the map in Factorio's chart search
## colours (utility constants `chart_search_highlight` yellow, `selected_chart_search_highlight` teal for the
## result picked):
##   - production: the force's machines making a recipe whose name, or a product's, holds the text, a result per
##     group of them (machines within 32 tiles of each other), each machine outlined;
##   - resources: a patch per result, its cells (8 tiles) outlined;
##   - map tags by their text or icon (the client has them), a tag lying on a group of the same search's machines
##     merged into that group's row (FFF-400: "map tags merge into one group when they are on top of assemblers");
##   - train stops by name, at the end of the list (FFF-400: there can be many).
## Items in chests and on belts aren't searched: Factorio leaves them out too (FFF-400).
##
## The bridge does the finding (`msearch`, map_search.lua): the client sends the text and the prototype names
## whose names in the player's language hold it (LocaleNames: the mod has no player to translate for), the
## bridge looks a few squares a tick under its work budget and answers once. The tags are matched here at once.
## --map-search=off: tags only, as before.

const Kit := preload("res://scripts/ui/factorio/kit.gd")
const LocaleNames := preload("res://scripts/world/locale_names.gd")
const ItemIcons := preload("res://scripts/world/item_icons.gd")
const RichText := preload("res://scripts/ui/factorio/rich_text.gd")
const Switches := preload("res://scripts/switches.gd")

static var on := Switches.on("--map-search")

## Factorio's chart search colours (core/prototypes/utility-constants.lua).
const HIGHLIGHT := Color(1, 1, 0)
const SELECTED := Color(0.3, 0.7, 0.7)
## A resource's cells (map_search.lua's CELL), in tiles.
const CELL := 8
## The locale's sections whose names are sent with the text.
const SECTIONS := ["recipe-name", "item-name", "fluid-name", "entity-name"]
const MAX_NAMES := 400
const MAX_TEXT := 60
## Rows the list shows at most (Factorio's result frame is 500 GUI pixels high at most).
const MAX_ROWS := 40

## The results, in the list's order: {"kind" ("p" production, "res", "tag", "st" a train stop), "name", "label",
## "at" (tiles), "n", "boxes" (PackedVector3Array: a machine's middle and its width, tiles), "edges"
## (PackedVector2Array: a patch's outline as segment pairs, tiles), "cells" (Array of Rect2, tiles), "tag" ({})}.
var results: Array = []
## The result picked in the list (-1 none): teal on the map.
var selected := -1
## Waiting for the bridge's answer.
var searching := false
## The bridge's last answer for the text shown (its production, resources and stops), kept so the tags can be
## matched again when they change.
var _found: Array = []
var _q := 0
var _text := ""
var _si := 0


## The text sent (lower case, trimmed).
static func clean(text: String) -> String:
	return text.strip_edges().to_lower().substr(0, MAX_TEXT)


## Asks the bridge for what `text` finds on surface `si` (0: the character's), and matches the tags now.
func ask(text: String, si: int, tags: Array, centre: Vector2) -> void:
	_text = clean(text)
	_si = si
	_found = []
	selected = -1
	_q += 1
	searching = _text != ""
	if _text != "":
		var cmd := {"t": "msearch", "q": _q, "s": _text, "n": LocaleNames.names_containing(SECTIONS, _text, MAX_NAMES)}
		if si > 0:
			cmd["si"] = si
		Bridge.send(cmd)
	_build(tags, centre)


## Forgets the results (the search closed).
func clear() -> void:
	_q += 1
	_text = ""
	_found = []
	results = []
	selected = -1
	searching = false


func text() -> String:
	return _text


## The bridge's `msearch`: true when it was this search's answer (the list is built again).
func take(msg: Dictionary, tags: Array, centre: Vector2) -> bool:
	if int(msg.get("q", -1)) != _q or _text == "":
		return false
	searching = false
	_found = []
	for r in _array(msg.get("p")):
		if r is Array and r.size() >= 5:
			var boxes := PackedVector3Array()
			var flat: Array = _array(r[4])
			for i in range(0, flat.size() - 2, 3):
				boxes.append(Vector3(float(flat[i]) / 2.0, float(flat[i + 1]) / 2.0, float(flat[i + 2])))
			var name := str(r[0])
			_found.append({"kind": "p", "name": name, "label": Kit.recipe_name(name), "at": Vector2(int(r[1]), int(r[2])) / 256.0,
				"n": int(r[3]), "boxes": boxes, "edges": PackedVector2Array(), "cells": [], "tag": {}})
	for r in _array(msg.get("res")):
		if r is Array and r.size() >= 5:
			var cells: Array = []
			var keys := {}
			var flat: Array = _array(r[4])
			for i in range(0, flat.size() - 2, 3):
				var cy := int(flat[i])
				var cx := int(flat[i + 1])
				for k in int(flat[i + 2]):
					keys[Vector2i(cx + k, cy)] = true
				cells.append(Rect2(Vector2(cx, cy) * CELL, Vector2(int(flat[i + 2]), 1) * CELL))
			var name := str(r[0])
			_found.append({"kind": "res", "name": name, "label": Kit.entity_name(name), "at": Vector2(int(r[1]), int(r[2])) / 256.0,
				"n": int(r[3]), "boxes": PackedVector3Array(), "edges": cell_edges(keys), "cells": cells, "tag": {}})
	for r in _array(msg.get("st")):
		if r is Array and r.size() >= 3:
			var at := Vector2(int(r[1]), int(r[2])) / 256.0
			_found.append({"kind": "st", "name": "train-stop", "label": RichText.plain(str(r[0])), "at": at, "n": 1,
				"boxes": PackedVector3Array([Vector3(at.x, at.y, 2.0)]), "edges": PackedVector2Array(), "cells": [], "tag": {}})
	_build(tags, centre)
	return true


## The tags changed (or the view moved far): the list again, the bridge's answer kept.
func retag(tags: Array, centre: Vector2) -> void:
	if _text != "":
		_build(tags, centre)


## The tags the text finds (its text, or its icon's name).
static func tags_matching(tags: Array, needle: String) -> Array:
	var out: Array = []
	for tag in tags:
		var hay := (str(tag.get("text", "")) + " " + Kit.pretty(str(tag.get("icon_name", "")))).to_lower()
		if needle == "" or hay.contains(needle):
			out.append(tag)
	return out


func _build(tags: Array, centre: Vector2) -> void:
	var picked: Dictionary = results[selected] if selected >= 0 and selected < results.size() else {}
	var production: Array = []
	var others: Array = []
	var stops: Array = []
	for r in _found:
		var copy: Dictionary = r.duplicate()
		match str(r["kind"]):
			"p":
				production.append(copy)
			"st":
				stops.append(copy)
			_:
				others.append(copy)
	var tag_rows: Array = []
	for tag in tags_matching(tags, _text):
		var at: Vector2 = tag["position"]
		var group := _group_under(production, at)
		if not group.is_empty():
			if str(group["tag"].get("text", "")) == "" and str(tag.get("text", "")) != "":
				group["tag"] = tag
				group["label"] = RichText.plain(str(tag["text"]))
			continue
		var label := RichText.plain(str(tag.get("text", "")))
		tag_rows.append({"kind": "tag", "name": str(tag.get("icon_name", "")), "label": label if label != "" else Kit.pretty(str(tag.get("icon_name", ""))),
			"at": at, "n": 1, "boxes": PackedVector3Array(), "edges": PackedVector2Array(), "cells": [], "tag": tag})
	var nearest := func(a: Dictionary, b: Dictionary) -> bool:
		return (a["at"] as Vector2).distance_squared_to(centre) < (b["at"] as Vector2).distance_squared_to(centre)
	for list: Array in [production, others, tag_rows, stops]:
		list.sort_custom(nearest)
	results = production + others + tag_rows + stops
	selected = -1
	if not picked.is_empty():
		for i in results.size():
			if results[i]["kind"] == picked["kind"] and results[i]["at"] == picked["at"]:
				selected = i


## The production group whose machines cover a point (2 tiles round them), or {}.
static func _group_under(groups: Array, at: Vector2) -> Dictionary:
	for g in groups:
		for b: Vector3 in g["boxes"]:
			if absf(at.x - b.x) <= b.z / 2.0 + 2.0 and absf(at.y - b.y) <= b.z / 2.0 + 2.0:
				return g
	return {}


## The sides of a set of cells (Vector2i keys) that no other cell of the set shares, as segment pairs (tiles).
static func cell_edges(keys: Dictionary) -> PackedVector2Array:
	var out := PackedVector2Array()
	for c: Vector2i in keys:
		var x0 := float(c.x * CELL)
		var y0 := float(c.y * CELL)
		var x1 := x0 + CELL
		var y1 := y0 + CELL
		if not keys.has(c + Vector2i.UP):
			out.append_array([Vector2(x0, y0), Vector2(x1, y0)])
		if not keys.has(c + Vector2i.DOWN):
			out.append_array([Vector2(x0, y1), Vector2(x1, y1)])
		if not keys.has(c + Vector2i.LEFT):
			out.append_array([Vector2(x0, y0), Vector2(x0, y1)])
		if not keys.has(c + Vector2i.RIGHT):
			out.append_array([Vector2(x1, y0), Vector2(x1, y1)])
	return out


## A result's icon: the recipe's, the resource's, the tag's or a train stop's.
static func icon_of(r: Dictionary) -> Texture2D:
	match str(r["kind"]):
		"p":
			var t := ItemIcons.texture_for_kind("recipe", str(r["name"]))
			return t if t != null else Kit.item_icon(str(r["name"]))
		"res":
			var t := ItemIcons.texture_for_kind("entity", str(r["name"]))
			return t if t != null else Kit.item_icon(str(r["name"]))
		"tag":
			return Kit.item_icon(str(r["name"])) if str(r["name"]) != "" else null
	return Kit.item_icon("train-stop")


## The list row's text: the name, and how many machines a production group has.
static func row_text(r: Dictionary) -> String:
	if str(r["kind"]) == "p" and int(r["n"]) > 1:
		return "%s  ×%d" % [str(r["label"]), int(r["n"])]
	return str(r["label"])


## Draws the results on the map: each machine and stop outlined, each patch's cells shaded and outlined, a tag
## ringed; the picked one in teal. `to_screen` maps tiles to the canvas.
func draw(canvas: CanvasItem, to_screen: Callable, scale: float, area: Rect2) -> int:
	var drawn := 0
	var width := maxf(1.0, Kit.px(2))
	var least := float(Kit.px(6))
	for i in results.size():
		var r: Dictionary = results[i]
		var colour := SELECTED if i == selected else HIGHLIGHT
		var view := area.grow(least)
		for b: Vector3 in r["boxes"]:
			var c: Vector2 = to_screen.call(Vector2(b.x, b.y))
			var side := maxf(b.z * scale, least)
			var rect := Rect2(c - Vector2(side, side) / 2.0, Vector2(side, side))
			if view.intersects(rect):
				canvas.draw_rect(rect, colour, false, width)
				drawn += 1
		if not (r["cells"] as Array).is_empty():
			var fill := Color(colour, 0.25)
			for cell: Rect2 in r["cells"]:
				var p: Vector2 = to_screen.call(cell.position)
				var rect := Rect2(p, cell.size * scale)
				if view.intersects(rect):
					canvas.draw_rect(rect, fill)
					drawn += 1
			var edges: PackedVector2Array = r["edges"]
			var pts := PackedVector2Array()
			pts.resize(edges.size())
			for k in edges.size():
				pts[k] = to_screen.call(edges[k])
			if not pts.is_empty():
				canvas.draw_multiline(pts, colour, width)
		if str(r["kind"]) == "tag":
			var c: Vector2 = to_screen.call(r["at"])
			if view.has_point(c):
				canvas.draw_arc(c, float(Kit.px(16)), 0.0, TAU, 24, colour, width)
				drawn += 1
	return drawn


static func _array(v) -> Array:
	return v if v is Array else []
