extends "res://scripts/ui/factorio/global_window.gd"
## Factorio 2.0's "Alert overview" (core locale gui-alert.title), what a click on an alert's button opens, after FFF-400
## and its picture (https://cdn.factorio.com/assets/blog-sync/fff-400-alerts-gui.png): right over the alert bar; a planet's
## name, then a line for each group of alerts there, with the alert's picture and the sentence of its button's tooltip
## for that group's number ("144 entities are missing the material for construction."); left of it a button that pins the
## place (pins.gd); pointed at, what the group is made of. A click on a line goes there.
##
## The bridge gathers the groups (`alov`, alerts.lua) while the window is open: every kind on every surface, not only the
## 40 nearest of a kind the bar's `al` lists. Beside an older bridge they are made of those here.
##
## Not published, so chosen: how near alerts stand to be one group (the same chunk, or chunks that touch), that the window
## holds every kind, not only the clicked one (the picture has one kind only), and that it closes as one goes to a place.

const Alerts := preload("res://scripts/ui/factorio/alerts.gd")
const Pins := preload("res://scripts/ui/factorio/pins.gd")
const LocaleNames := preload("res://scripts/world/locale_names.gd")
const SpacePanels := preload("res://scripts/ui/factorio/space_panels.gd")

const WIDTH := 416  # the picture's list, at 100% size
const ROWS := 14  # lines high before it scrolls
const ROW := 28
const ASK_MSEC := 1000
const FRESH_MSEC := 5000  # the bridge's answer counts for this long

## A line's button: its tooltip is Factorio's (the sentence, then the group's entities with how many).
class Line extends Button:
	const K := preload("res://scripts/ui/factorio/kit.gd")

	func _make_custom_tooltip(_for_text: String) -> Object:
		return K.tooltip(str(get_meta("title")), get_meta("what"))

## The alert bar (alerts.gd) and the player's pins (pins.gd, null without), set by factorio_ui.gd.
var alerts: Alerts = null
var pins: Pins = null

var _rows := VBoxContainer.new()
var _scroll: ScrollContainer
var _sig := 0
var _asked := -ASK_MSEC
var _shape: Array = []  # what lines there are: [surface, kinds...] of each surface
var _stale := false  # they are others now, but a button is held: made anew once it is let go


func _ready() -> void:
	_init_frame(LocaleNames.words("gui-alert.title", "Alert overview"), false)
	var deep: Array = Kit.deep_scroll(Kit.pxv(WIDTH, ROW))
	body.add_child(deep[0])
	_scroll = deep[1]
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_rows.add_theme_constant_override("separation", 0)
	_rows.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_scroll.add_child(_rows)
	if alerts != null:
		alerts.updated.connect(_on_updated)
	if pins != null:
		pins.changed.connect(_on_updated)
	model.alert_lines_changed.connect(_on_updated)


func opened() -> void:
	_asked = -ASK_MSEC


func _process(_delta: float) -> void:
	if not visible:
		return
	var now := Time.get_ticks_msec()
	if now - _asked >= ASK_MSEC:
		_asked = now
		model.request_alert_lines()
	if _stale and not _held():
		rebuild()
	reset_size()
	var view := get_viewport_rect().size
	var at := (view - size) * 0.5
	if alerts != null and alerts.is_visible_in_tree():
		at = alerts.global_position - Vector2(0.0, size.y)
	position = at.round().clamp(Vector2.ZERO, (view - size).max(Vector2.ZERO))


## Counts and places change every second in a fight: the lines are only written anew then, so a tooltip stays and a click
## begun on one ends on it. Other lines than before: made anew, but not under a held button.
func _on_updated() -> void:
	if not visible or _signature() == _sig:
		return
	var groups := by_surface()
	if _shape_of(groups) != _shape:
		if _held():
			_stale = true
		else:
			rebuild()
		return
	_sig = _signature()
	var at := 0
	for group: Array in groups:
		at += 1
		for line: Dictionary in group[1]:
			_fill(_rows.get_child(at) as HBoxContainer, line)
			at += 1
	if more() > 0:
		(_rows.get_child(at) as Label).text = _more_text()


func _held() -> bool:
	return Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT) and get_global_rect().has_point(get_global_mouse_position())


func _shape_of(groups: Array) -> Array:
	var out: Array = [more() > 0, hash(model.map_surfaces)]  # (the surfaces' names are in their lines)
	for group: Array in groups:
		out.append([group[0]] + (group[1] as Array).map(func(line: Dictionary) -> String: return str(line["kind"])))
	return out


func _more_text() -> String:
	return "and %d more" % more()


func _signature() -> int:
	return hash([lines(), more(), pins.list if pins != null else [], model.map_surfaces])


func _answered() -> bool:
	return int(model.alert_lines_msec) > 0 and Time.get_ticks_msec() - int(model.alert_lines_msec) < FRESH_MSEC


## Alerts that stand in no line.
func more() -> int:
	return int(model.alert_lines_more) if _answered() else alerts.unlisted()


## The groups: [{"kind" (alerts.gd's), "si", "count", "position", "unit" (0: several), "names"}], the kinds the bar shows.
func lines() -> Array:
	if not _answered():
		return groups_of(alerts.shown_entries(), int(model.character_si))
	var out: Array = []
	for r: Dictionary in model.alert_lines:
		if not alerts.shows(str(r["kind"])):
			continue
		var line := r.duplicate()
		if str(r["kind"]) == "custom":
			line["kind"] = Alerts.custom_kind(r["icon"], str(r["subject"]))
		out.append(line)
	return out


## The bar's entries ([[kind, entry], ...]) as groups, by the bridge's rule: a kind's on a surface in chunks that touch.
static func groups_of(entries: Array, here: int) -> Array:
	var cells := {}  # [kind, surface] -> {chunk: entries}
	for a: Array in entries:
		var e: Dictionary = a[1]
		var si := int(e.get("si", 0))
		var k := [a[0], si if si != 0 else here]
		if not cells.has(k):
			cells[k] = {}
		var p: Vector2 = e["position"]
		var chunk := Vector2i(floori(p.x / 32.0), floori(p.y / 32.0))
		if not cells[k].has(chunk):
			cells[k][chunk] = []
		(cells[k][chunk] as Array).append(e)
	var out: Array = []
	for k: Array in cells:
		var left: Dictionary = cells[k]
		while not left.is_empty():
			var todo: Array = [left.keys()[0]]
			var group: Array = left[todo[0]]
			left.erase(todo[0])
			while not todo.is_empty():
				var c: Vector2i = todo.pop_back()
				for dx in range(-1, 2):
					for dy in range(-1, 2):
						var o := c + Vector2i(dx, dy)
						if left.has(o):
							group.append_array(left[o])
							left.erase(o)
							todo.append(o)
			var by := {}
			for e: Dictionary in group:
				by[str(e["name"])] = int(by.get(str(e["name"]), 0)) + 1
			out.append({"kind": k[0], "si": k[1], "count": group.size(), "position": group[0]["position"],
				"unit": int(group[0].get("unit", 0)) if group.size() == 1 else 0,
				"names": by.keys().map(func(n: String) -> Array: return [n, by[n]])})
	return out


## The lines by surface, the character's first, then as the map lists them, each surface's in the bar's order of kinds and
## the biggest group first: [[surface index, [line, ...]], ...].
func by_surface() -> Array:
	var here := int(model.character_si)
	var order: Array = [here]
	for s: Dictionary in model.map_surfaces:
		if not order.has(int(s["si"])):
			order.append(int(s["si"]))
	var on := {}
	for line: Dictionary in lines():
		var si := int(line["si"])
		if not on.has(si):
			on[si] = []
			if not order.has(si):
				order.append(si)
		(on[si] as Array).append(line)
	var kinds: Array = Alerts.KINDS.keys()
	var rank := func(kind: String) -> int: return kinds.find("custom" if kind.begins_with(Alerts.CUSTOM) else kind)
	var out: Array = []
	for si: int in order:
		if on.has(si):
			(on[si] as Array).sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
				var ra: int = rank.call(str(a["kind"]))
				var rb: int = rank.call(str(b["kind"]))
				if ra != rb:
					return ra < rb
				if int(a["count"]) != int(b["count"]):
					return int(a["count"]) > int(b["count"])
				return str(a["kind"]) + str(a["position"]) < str(b["kind"]) + str(b["position"]))
			out.append([si, on[si]])
	return out


func rebuild() -> void:
	if alerts == null:
		return
	_sig = _signature()
	_stale = false
	clear(_rows)
	var high := 0
	var groups := by_surface()
	_shape = _shape_of(groups)
	for group: Array in groups:
		_rows.add_child(_surface_head(int(group[0])))
		high += 1
		for line: Dictionary in group[1]:
			_rows.add_child(_row(line))
			high += 1
	if more() > 0:
		_rows.add_child(Kit.label(_more_text()))
		high += 1
	if high == 0:
		_rows.add_child(Kit.label("No alerts."))
		high = 1
	_scroll.custom_minimum_size = Kit.pxv(WIDTH, ROW * mini(high, ROWS))


func _surface_head(si: int) -> Control:
	var s: Dictionary = model.map_surface(si)
	var planet := str(s.get("planet", ""))
	var title := str(s.get("platform", ""))
	if planet != "":
		title = LocaleNames.space_location(planet)
	elif title == "":
		title = Kit.pretty(str(s.get("name", "%s %d" % [LocaleNames.words("factoriopedia.surface", "Surface"), si])))
	var line := HBoxContainer.new()
	line.name = "Surface%d" % si
	line.add_theme_constant_override("separation", 0)
	var corner := Control.new()  # the pins' column
	corner.custom_minimum_size = Kit.pxv(ROW, ROW)
	line.add_child(corner)
	var panel := Kit.panel("FSubheader")
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	panel.custom_minimum_size.y = Kit.px(ROW)
	var words := HBoxContainer.new()
	var icon := TextureRect.new()
	icon.texture = SpacePanels.planet_icon(planet) if planet != "" else null
	icon.custom_minimum_size = Kit.pxv(20, 20)
	icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	icon.visible = icon.texture != null
	words.add_child(icon)
	words.add_child(Kit.label(Alerts.RichText.plain(title), "FHeading"))
	panel.add_child(words)
	line.add_child(panel)
	return line


func _row(group: Dictionary) -> Control:
	var line := HBoxContainer.new()
	line.add_theme_constant_override("separation", 0)
	if pins != null and Pins.on:
		var pin := Button.new()
		pin.name = "Pin"
		pin.theme_type_variation = "FFrameAction"
		pin.focus_mode = Control.FOCUS_NONE
		pin.custom_minimum_size = Kit.pxv(ROW, ROW)
		pin.toggle_mode = true
		pin.icon = GuiAssets.core_sprite("icons/mip/pin.png")
		pin.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
		pin.add_theme_constant_override("icon_max_width", Kit.px(16))
		pin.pressed.connect(func() -> void: _toggle_pin(line.get_meta("group")))
		line.add_child(pin)
	var b := Line.new()
	b.name = "Alert"
	b.theme_type_variation = "FListItem"
	b.focus_mode = Control.FOCUS_NONE
	b.custom_minimum_size.y = Kit.px(ROW)
	b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	b.alignment = HORIZONTAL_ALIGNMENT_LEFT
	b.clip_text = true
	b.icon = Alerts.texture(str(group["kind"]))
	b.add_theme_constant_override("icon_max_width", Kit.px(20))
	b.pressed.connect(func() -> void:
		open(false)
		alerts.look_at_entry(line.get_meta("group")))
	if str(group["kind"]).begins_with(Alerts.CUSTOM) and str(group["kind"]).get_slice("|", 2) != "":
		var quality := TextureRect.new()  # the icon's quality in its corner, as on the bar's button
		quality.texture = GuiAssets.data_sprite("quality/graphics/icons/quality-%s.png" % str(group["kind"]).get_slice("|", 2))
		quality.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		quality.mouse_filter = Control.MOUSE_FILTER_IGNORE
		quality.position = Vector2(Kit.px(4), Kit.px(ROW - 13))
		quality.size = Kit.pxv(10, 10)
		b.add_child(quality)
	line.add_child(b)
	_fill(line, group)
	return line


## Writes a group into its line (made for a group of the same kind).
func _fill(line: HBoxContainer, group: Dictionary) -> void:
	line.set_meta("group", group)
	var said := Alerts.sentence_of(str(group["kind"]), int(group["count"]))
	var b := line.get_node("Alert") as Button
	b.text = said
	b.tooltip_text = said
	b.set_meta("title", said)
	b.set_meta("what", (group["names"] as Array).map(func(n: Array) -> Array:
		return ["%s × %d" % [Kit.entity_name(str(n[0])), int(n[1])], str(n[0])]))
	var pin := line.get_node_or_null("Pin") as Button
	if pin != null:
		var unit := int(group["unit"])
		var pinned := pins.of_unit(unit) if unit > 0 else pins.place_near(group["position"], int(group["si"]))
		pin.set_pressed_no_signal(not pinned.is_empty())
		pin.tooltip_text = LocaleNames.words("gui-permissions-names.RemovePin", "Remove pin") if pin.button_pressed \
			else LocaleNames.words("gui-permissions-names.AddPin", "Add pin")


## Pins the one entity, or the group's place; or takes the pin away.
func _toggle_pin(group: Dictionary) -> void:
	var unit := int(group["unit"])
	var what := str(group["names"][0][0]) if unit > 0 and not (group["names"] as Array).is_empty() else ""
	pins.toggle(group["position"], int(group["si"]), unit, what, str(group["kind"]).begins_with("train_"))
