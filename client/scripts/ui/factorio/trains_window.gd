extends PanelContainer
## Factorio 2.1's "Train overview" (the side menu's Trains button): nearly the whole screen, a surface dropdown at the top left, then the tabs Trains,
## Stations and Groups with their counts. Each tab has a striped list on the left that filters the
## grid of cards on the right (All, then each station or group); "No Trains found." in a red banner
## when the grid is empty. A train's card shows a live view of the train from above
## (train_view.gd) and its state, with its carriages, cargo and fluids in the tooltip; clicking it
## looks at the train in remote view. The search button filters by station, group and state. From the mod's `trl`
## (every train of the force, on every surface), asked for again every few seconds while open.
##
## As Factorio's (O1, O2): the Trains tab lists the trains' routes ("Coal Base → Coal Mine #1 [2]":
## the schedule's stops joined by arrows and how many trains share it, "[Empty]", "Manual mode"),
## with no "All trains" row: none chosen shows every train, the chosen one clicked again too. The
## Stations tab lists the force's stops by name from the mod's `tsl` ("[n]" stops), each card with
## "Trains: n / limit", the circuit network's limit and disabled icons and "(Note: Some stops do
## not have a train limit set)". `--trains-overview=old`: All and the stations with their trains, as before.

const Kit := preload("res://scripts/ui/factorio/kit.gd")
const RichText := preload("res://scripts/ui/factorio/rich_text.gd")
const MenuKit := preload("res://scripts/menu/menu_kit.gd")
const GuiAssets := preload("res://scripts/ui/factorio/gui_assets.gd")
const SpacePanels := preload("res://scripts/ui/factorio/space_panels.gd")
const LocaleNames := preload("res://scripts/world/locale_names.gd")
const TrainView := preload("res://scripts/ui/factorio/train_view.gd")
const LoadingSpinner := preload("res://scripts/ui/factorio/loading_spinner.gd")
const Switches := preload("res://scripts/switches.gd")

## S6: "Heading to X [N m]", the tiles left on the train's path (`dist`), in the cards, the train's window
## and the stop's cards; a train at a signal is heading to its stop too (gui-train-state has no signal
## state). `--train-distance=off`: "Heading to X" and "Waiting at a signal", as before.
static var train_distance_on := Switches.on("--train-distance")
## utility-constants.lua's gui_remark_color: core.cfg's __REMARK_COLOR_BEGIN__, the "[N m]".
const REMARK := "34,181,255"

signal close_requested
## Look at a train: its position (tiles) on the character's surface.
signal show_at(at: Vector2)

const REFRESH := 3.0
## Seconds to show the loading icon for a list that doesn't come, before saying there are no trains.
const WAIT_AT_MOST := 15.0
## Factorio's window at 1920x1080, 100% (GUI pixels).
const WIDTH := 1588
const HEIGHT := 917
const TOP := 27
const LIST_WIDTH := 410
const CARD := Vector2(290, 290)
## The square view on a card.
const VIEW := 258
const COLUMNS := 4
const TABS := ["Trains", "Stations", "Groups"]
## Factorio's "[2]" after a name in a list (list-count-remark), in its remark blue.
const REMARK_COLOR := Color8(34, 181, 255)
## Between a route's stops, as Factorio's Trains tab writes them.
const ARROW := " → "
const EMPTY_ROUTE := "[Empty]"
const MANUAL_ROUTE := "Manual mode"
## Factorio's circuit icons on a station card ([gui-trains] circuit-limit-tooltip / circuit-disabled-tooltip).
const CIRCUIT_LIMIT_TIP := "Train limit set by circuit network."
const CIRCUIT_DISABLED_TIP := "Train stop disabled by circuit network."
const LIMIT_NOTE := "(Note: Some stops do not have a train limit set)"

var model
## "Trains", "Stations" or "Groups".
var tab := "Trains"
## The list's choice: "" all, else a station's or group's name.
var filter := ""
## The surface shown (index), -1 the character's.
var surface := -1
var search := ""
## The planet shown while the character's surface isn't in the dropdown (a platform), else 0.
var _unlisted_si := 0

var _surfaces := OptionButton.new()
var _tab_buttons := {}
var _list := VBoxContainer.new()
var _grid := GridContainer.new()
var _banner: PanelContainer
var _search_box := LineEdit.new()
var _timer := 0.0
## The window is open with nothing to show yet and the mod's `trl` on its way (owner's P46).
var _waiting := false
var _wait_left := 0.0
var _loading := CenterContainer.new()
## The Stations tab's stations on the shown surface from `tsl`: name -> its entry (ui_model.stations_overview).
var _station_info := {}


func _ready() -> void:
	theme = MenuKit.theme()
	theme_type_variation = "FFrame"
	visible = false
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", Kit.px(8))
	add_child(box)
	var bar := Kit.title_bar("Train overview", true)
	_search_box.placeholder_text = "Search"
	_search_box.custom_minimum_size = Kit.pxv(200, 24)
	_search_box.visible = false
	_search_box.text_changed.connect(func(t: String) -> void:
		search = t.strip_edges().to_lower()
		_rebuild())
	bar.add_child(_search_box)
	bar.move_child(_search_box, bar.get_child_count() - 2)
	var glass := Kit.close_button()
	glass.name = "Search"
	glass.tooltip_text = "Search (Ctrl+F)"
	var icon := GuiAssets.core_sprite("icons/search.png")
	if icon != null:
		glass.icon = icon
	glass.pressed.connect(toggle_search)
	bar.add_child(glass)
	bar.move_child(glass, bar.get_child_count() - 2)
	(bar.get_child(bar.get_child_count() - 1) as Button).pressed.connect(func() -> void: close_requested.emit())
	box.add_child(bar)

	var top := HBoxContainer.new()
	_surfaces.focus_mode = Control.FOCUS_NONE
	_surfaces.custom_minimum_size = Kit.pxv(130, 28)
	_surfaces.item_selected.connect(func(i: int) -> void:
		surface = _surfaces.get_item_id(i)
		filter = ""
		_rebuild())
	top.add_child(_surfaces)
	box.add_child(top)

	var body := VBoxContainer.new()
	body.add_theme_constant_override("separation", 0)
	body.size_flags_vertical = Control.SIZE_EXPAND_FILL
	box.add_child(body)
	var tabs := HBoxContainer.new()
	tabs.add_theme_constant_override("separation", Kit.px(2))
	var tab_row := MarginContainer.new()
	tab_row.add_theme_constant_override("margin_left", Kit.px(12))
	tab_row.add_child(tabs)
	body.add_child(tab_row)
	for t in TABS:
		var b := Button.new()
		b.name = "Tab" + t
		b.theme_type_variation = "FTab"
		b.toggle_mode = true
		b.focus_mode = Control.FOCUS_NONE
		b.custom_minimum_size = Kit.pxv(82, 34)
		var name: String = t
		b.pressed.connect(func() -> void: show_tab(name))
		tabs.add_child(b)
		_tab_buttons[t] = b
	var pane := Kit.panel("FTabPane")
	pane.size_flags_vertical = Control.SIZE_EXPAND_FILL
	body.add_child(pane)
	var split := HBoxContainer.new()
	split.add_theme_constant_override("separation", Kit.px(8))
	pane.add_child(split)

	var left: Array = Kit.deep_scroll(Kit.pxv(LIST_WIDTH, 100))
	(left[0] as Control).size_flags_vertical = Control.SIZE_EXPAND_FILL
	split.add_child(left[0])
	_list.add_theme_constant_override("separation", 0)
	_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	(left[1] as ScrollContainer).add_child(_list)

	var right_frame := Kit.panel("FDeepFrame")
	right_frame.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right_frame.size_flags_vertical = Control.SIZE_EXPAND_FILL
	split.add_child(right_frame)
	var right := VBoxContainer.new()
	right.add_theme_constant_override("separation", 0)
	right_frame.add_child(right)
	_banner = PanelContainer.new()
	var red := StyleBoxFlat.new()
	red.bg_color = Color8(100, 24, 24)
	red.content_margin_top = Kit.px(4)
	red.content_margin_bottom = Kit.px(4)
	_banner.add_theme_stylebox_override("panel", red)
	var warn := HBoxContainer.new()
	warn.alignment = BoxContainer.ALIGNMENT_CENTER
	warn.add_theme_constant_override("separation", Kit.px(6))
	var w_icon := TextureRect.new()
	w_icon.texture = GuiAssets.core_sprite("icons/mip/warning-white.png")
	w_icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	w_icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	w_icon.custom_minimum_size = Kit.pxv(16, 16)
	warn.add_child(w_icon)
	var w_text := Kit.label("No Trains found.", "FHeading")
	w_text.name = "BannerText"
	w_text.add_theme_color_override("font_color", Kit.WHITE)
	warn.add_child(w_text)
	_banner.add_child(warn)
	right.add_child(_banner)
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.focus_mode = Control.FOCUS_NONE
	right.add_child(scroll)
	_grid.columns = COLUMNS
	_grid.add_theme_constant_override("h_separation", Kit.px(2))
	_grid.add_theme_constant_override("v_separation", Kit.px(2))
	scroll.add_child(_grid)
	_loading.name = "Loading"
	_loading.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_loading.visible = false
	var spinner := LoadingSpinner.new()
	spinner.custom_minimum_size = Kit.pxv(48, 48)
	_loading.add_child(spinner)
	right_frame.add_child(_loading)
	model.trains_overview_changed.connect(func() -> void:
		_waiting = false
		_rebuild())
	model.trains_overview_requested.connect(func() -> void: open(true))
	model.stations_overview_changed.connect(_rebuild)
	show_tab("Trains")


func is_open() -> bool:
	return visible


func open(on: bool) -> void:
	visible = on
	if on:
		# Asked for at once: the list would otherwise be empty (or the last one) for REFRESH seconds.
		_request()
		_timer = REFRESH
		_waiting = model.trains_overview.is_empty()
		_wait_left = WAIT_AT_MOST
		_fill_surfaces()
		_layout()
		_rebuild()


func toggle_search() -> void:
	_search_box.visible = not _search_box.visible
	if _search_box.visible:
		_search_box.grab_focus()
	else:
		_search_box.text = ""
		search = ""
		_rebuild()


## Ctrl+F: the search, as its button says (factorio_ui.gd would open crafting's behind it).
func _unhandled_key_input(event: InputEvent) -> void:
	var k := event as InputEventKey
	if visible and k != null and k.pressed and k.ctrl_pressed and k.keycode == KEY_F:
		toggle_search()
		get_viewport().set_input_as_handled()


func show_tab(t: String) -> void:
	tab = t
	filter = ""
	for k in _tab_buttons:
		(_tab_buttons[k] as Button).set_pressed_no_signal(k == t)
	_rebuild()


func _process(delta: float) -> void:
	if not visible:
		return
	_layout()
	if _waiting:
		_wait_left -= delta
		if _wait_left <= 0.0:
			_waiting = false
			_rebuild()
	_timer -= delta
	if _timer <= 0.0:
		_timer = REFRESH
		_request()


func _request() -> void:
	model.request_trains_overview()
	if factorio_lists():
		model.request_stations_overview()


## O1, O2: the lists as Factorio's (routes, stations from `tsl`); `--trains-overview=old`: as before.
static func factorio_lists() -> bool:
	return Switches.value("--trains-overview", "") != "old"


## A train's route as Factorio's Trains tab writes it (O1): its schedule's stops joined by arrows
## ("…" where the mod cut it short), "[Empty]" for an empty schedule, "Manual mode" for a train in
## manual mode; "" when the bridge sent no route.
static func route_text(t: Dictionary) -> String:
	if bool(t.get("manual", false)):
		return MANUAL_ROUTE
	var n := int(t.get("route_n", -1))
	if n < 0:
		return ""
	if n == 0:
		return EMPTY_ROUTE
	var names := PackedStringArray()
	for name in t.get("route", []):
		names.append(str(name))
	if n > names.size():
		names.append("…")
	return ARROW.join(names)


## The Trains tab lists routes (O1): Factorio's, when the bridge sends them (one bridge sends every
## train's or none's: the first says).
func _by_route() -> bool:
	return tab == "Trains" and factorio_lists() and not model.trains_overview.is_empty() and int((model.trains_overview[0] as Dictionary).get("route_n", -1)) >= 0


## What the list on the left groups a train by in this tab: its route, station or group.
func _key_of(t: Dictionary) -> String:
	if tab == "Groups":
		return str(t["group"])
	if _by_route():
		return route_text(t)
	return str(t["stop"])


func _layout() -> void:
	var view := get_viewport_rect().size
	custom_minimum_size = Vector2(minf(Kit.px(WIDTH), view.x - Kit.px(8)), maxf(Kit.px(300), minf(Kit.px(HEIGHT), view.y - Kit.px(TOP) - Kit.px(125))))
	size = custom_minimum_size
	position = Vector2(roundf((view.x - size.x) / 2.0), minf(Kit.px(TOP), maxf(0.0, view.y - size.y)))


func _fill_surfaces() -> void:
	_surfaces.clear()
	var shown: int = surface if surface > 0 else model.character_si
	var i := 0
	var listed := false
	_unlisted_si = 0
	for s in model.map_surfaces:
		if str(s["planet"]) == "":
			continue  # platforms have no trains
		var planet := str(s["planet"])
		_surfaces.add_icon_item(SpacePanels.planet_icon(planet), LocaleNames.space_location(planet), int(s["si"]))
		if int(s["si"]) == shown:
			_surfaces.select(i)
			listed = true
		i += 1
	if _surfaces.item_count == 0:
		_surfaces.add_item(LocaleNames.space_location(str(model.planet.get("name", "nauvis"))), model.character_si)
	elif not listed:
		# The character is on a platform (no trains): the first planet, as the dropdown shows.
		_surfaces.select(0)
		_unlisted_si = _surfaces.get_item_id(0)
	_surfaces.add_theme_constant_override("icon_max_width", Kit.px(20))


func _shown_si() -> int:
	if surface > 0:
		return surface
	return _unlisted_si if _unlisted_si > 0 else model.character_si


## The trains on the shown surface that match the search.
func _trains() -> Array:
	var si := _shown_si()
	var out: Array = []
	for t in model.trains_overview:
		if si != 0 and int(t["si"]) != si and int(t["si"]) != 0:
			continue
		if search != "" and not (str(t["stop"]).to_lower().contains(search) or str(t["group"]).to_lower().contains(search)
				or state_text(t).to_lower().contains(search) or (factorio_lists() and route_text(t).to_lower().contains(search))):
			continue
		out.append(t)
	return out


## [name, trains] of each station (where trains are or are heading) or group; Factorio's lists
## (O1, O2): [route, trains] of each route, [name, stops] of each station.
func _entries(trains: Array) -> Array:
	if tab == "Stations" and factorio_lists() and model.stations_known:
		return _station_entries(trains)
	var counts := {}
	for t in trains:
		var n := _key_of(t)
		if n != "":
			counts[n] = int(counts.get(n, 0)) + 1
	if _by_route():
		# Routes by name; an empty schedule and manual mode after them.
		var routes := counts.keys().filter(func(n: String) -> bool: return n != EMPTY_ROUTE and n != MANUAL_ROUTE)
		routes.sort_custom(func(a: String, b: String) -> bool: return RichText.plain(a).naturalnocasecmp_to(RichText.plain(b)) < 0)
		for last in [EMPTY_ROUTE, MANUAL_ROUTE]:
			if counts.has(last):
				routes.append(last)
		return routes.map(func(n: String) -> Array: return [n, counts[n]])
	if tab == "Stations":
		for n in _stop_names():
			# A station with no train in view is listed only when it matches the search too.
			if not counts.has(n) and (search == "" or str(n).to_lower().contains(search)):
				counts[n] = 0
	var names := counts.keys()
	names.sort()
	return names.map(func(n: String) -> Array: return [n, counts[n]])


## The Stations tab from the mod's `tsl` (O2): the stations on the shown surface whose name, or a
## shown train's stop, matches the search, as [name, stops].
func _station_entries(trains: Array) -> Array:
	_station_info.clear()
	var si := _shown_si()
	var heading := {}
	for t in trains:
		heading[str(t["stop"])] = true
	for st in model.stations_overview:
		var name := str(st["name"])
		if (si == 0 or int(st["si"]) == si) and (search == "" or name.to_lower().contains(search) or heading.has(name)):
			_station_info[name] = st
	var names := _station_info.keys()
	names.sort_custom(func(a: String, b: String) -> bool: return RichText.plain(a).naturalnocasecmp_to(RichText.plain(b)) < 0)
	return names.map(func(n: String) -> Array: return [n, int(_station_info[n]["stops"])])


func _stop_names() -> Array:
	var ui = get_parent()
	if ui != null and ui.has_method("stop_names"):
		return ui.stop_names()
	return []


func _rebuild() -> void:
	if not visible:
		return
	var trains := _trains()
	var groups := {}
	for t in trains:
		if str(t["group"]) != "":
			groups[str(t["group"])] = true
	var counts := {"Trains": trains.size(), "Stations": _entries_for("Stations", trains).size(), "Groups": groups.size()}
	for k in _tab_buttons:
		(_tab_buttons[k] as Button).text = "%s  %d" % [k, counts[k]]
	for c in _list.get_children():
		_list.remove_child(c)
		c.queue_free()
	for c in _grid.get_children():
		_grid.remove_child(c)
		c.queue_free()
	var entries := _entries(trains)
	# Factorio's Trains and Stations tabs have no "All" row (O1, O2): none chosen shows them all.
	var factorio_list: bool = _by_route() or (tab == "Stations" and factorio_lists() and bool(model.stations_known))
	var first := 0
	if not factorio_list:
		_list.add_child(_list_row("All", trains.size(), filter == "", 0, true))
		first = 1
	for i in entries.size():
		if factorio_list:
			var name := str(entries[i][0])
			_list.add_child(_remark_row(name, int(entries[i][1]), filter == name, ("Route_" if tab == "Trains" else "List_") + name))
		else:
			_list.add_child(_list_row(str(entries[i][0]), int(entries[i][1]), filter == str(entries[i][0]), i + 1))
	for i in maxi(0, 30 - entries.size() - first):
		_list.add_child(_list_row("", -1, false, entries.size() + first + i))
	var shown: Array = []
	if tab == "Stations" and filter == "":
		for e in entries:
			if factorio_list and _station_info.has(str(e[0])):
				_grid.add_child(_station_card_info(str(e[0]), _station_info[str(e[0])]))
			else:
				_grid.add_child(_station_card(str(e[0]), int(e[1])))
	else:
		for t in trains:
			if filter == "" or _key_of(t) == filter:
				shown.append(t)
		for t in shown:
			_grid.add_child(_card(t))
	var empty := _grid.get_child_count() == 0
	_banner.visible = empty and not _waiting
	_loading.visible = _waiting
	(_banner.find_child("BannerText", true, false) as Label).text = "No Stations found." if tab == "Stations" and filter == "" else "No Trains found."
	# Factorio draws the empty grid's cells.
	var cells := maxi(COLUMNS * 3, _grid.get_child_count() + (COLUMNS - _grid.get_child_count() % COLUMNS) % COLUMNS)
	for i in cells - _grid.get_child_count():
		_grid.add_child(_blank_card())


func _entries_for(t: String, trains: Array) -> Array:
	var keep := tab
	tab = t
	var out := _entries(trains)
	tab = keep
	return out


## A row of the striped list: the name and how many trains; clicking it filters the grid.
## `all`: the first row, every train (a station may be called "All" too).
func _list_row(text: String, n: int, selected: bool, index: int, all := false) -> Control:
	var b := Button.new()
	b.focus_mode = Control.FOCUS_NONE
	b.alignment = HORIZONTAL_ALIGNMENT_LEFT
	b.custom_minimum_size.y = Kit.px(28)
	b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	if n < 0:
		var s := StyleBoxFlat.new()
		s.bg_color = Color8(47, 47, 47) if index % 2 == 0 else Color8(40, 40, 40)
		b.add_theme_stylebox_override("normal", s)
		b.add_theme_stylebox_override("hover", s)
		b.add_theme_stylebox_override("pressed", s)
		b.add_theme_stylebox_override("disabled", s)
		b.disabled = true
		return b
	b.name = "List_" + text
	b.theme_type_variation = "FListItemSelected" if selected else "FListItem"
	if not all:
		RichText.decorate_button(b, text)
		b.text = "%s (%d)" % [b.text, n]
	else:
		b.text = "All trains (%d)" % n
	var name := "" if all else text
	b.pressed.connect(func() -> void:
		filter = name
		_rebuild())
	return b


## A row of Factorio's list (O1, O2): the name with its icons and the count in the remark blue
## ("Coal Base → Coal Mine #1 [2]"); clicking it filters the grid, clicking it again shows them all.
func _remark_row(text: String, n: int, selected: bool, node_name: String) -> Control:
	var b := Button.new()
	b.name = node_name
	b.focus_mode = Control.FOCUS_NONE
	b.custom_minimum_size.y = Kit.px(28)
	b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	b.clip_contents = true
	b.theme_type_variation = "FListItemSelected" if selected else "FListItem"
	b.tooltip_text = RichText.plain(text)
	var row := HBoxContainer.new()
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	row.offset_left = Kit.px(8)
	row.add_theme_constant_override("separation", Kit.px(4))
	b.add_child(row)
	var label := RichText.label(text, Kit.BLACK if selected else Kit.WHITE)
	label.name = "Name"
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.add_child(label)
	var count := Kit.label("[%d]" % n)
	count.name = "Count"
	count.add_theme_color_override("font_color", REMARK_COLOR)
	count.mouse_filter = Control.MOUSE_FILTER_IGNORE
	count.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.add_child(count)
	if not selected:
		# Factorio's hovered row: black text on its orange.
		var recolour := func(c: Color) -> void:
			label.clear()
			RichText.fill(label, text, c)
		b.mouse_entered.connect(recolour.bind(Kit.BLACK))
		b.mouse_exited.connect(recolour.bind(Kit.WHITE))
	var choose := func() -> void:
		filter = "" if filter == text else text
		_rebuild()
	b.pressed.connect(choose)
	return b


## The world's movers (the locomotives the client draws), for the cards' live views.
func _movers() -> Node:
	var root := get_tree().root if is_inside_tree() else null
	return root.find_child("Movers", true, false) if root != null else null


func _card_style(bg: Color) -> StyleBoxFlat:
	var s := StyleBoxFlat.new()
	s.bg_color = bg
	s.set_content_margin_all(Kit.px(8))
	return s


func _blank_card() -> Control:
	var p := PanelContainer.new()
	p.custom_minimum_size = Kit.pxv(CARD.x, CARD.y)
	p.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	p.add_theme_stylebox_override("panel", _card_style(Color8(36, 36, 36)))
	p.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return p


## A train's card: a live view of the train from above (train_view.gd), its state under it,
## carriages and cargo; click: look at it.
func _card(t: Dictionary) -> Control:
	var p := PanelContainer.new()
	p.name = "Train%d" % int(t["id"])
	p.custom_minimum_size = Kit.pxv(CARD.x, CARD.y)
	p.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	p.add_theme_stylebox_override("panel", _card_style(Color8(36, 36, 36)))
	p.mouse_filter = Control.MOUSE_FILTER_STOP
	var at: Vector2 = t["position"]
	var here: bool = int(t["si"]) == model.character_si or model.character_si == 0
	p.tooltip_text = "Click: look at it" if here else "On another surface"
	p.gui_input.connect(func(e: InputEvent) -> void:
		var mb := e as InputEventMouseButton
		if mb != null and mb.pressed and mb.button_index == MOUSE_BUTTON_LEFT and here:
			show_at.emit(at))
	# Factorio's card (trains_nauvis.png): a square view of the train in a deep frame, under it its
	# state in a dark box, nothing else. The cargo and carriages are in the tooltip.
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", Kit.px(8))
	v.mouse_filter = Control.MOUSE_FILTER_IGNORE
	p.add_child(v)
	var frame := Kit.panel("FDeepFrame")
	frame.mouse_filter = Control.MOUSE_FILTER_IGNORE
	frame.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	var preview := TrainView.new()
	preview.name = "View"
	preview.custom_minimum_size = Kit.pxv(VIEW, VIEW)
	preview.cache = get_parent().get("map_cache") if get_parent() != null else null
	preview.movers = _movers()
	preview.show_train(int(t["unit"]), at)
	frame.add_child(preview)
	v.add_child(frame)
	var box := PanelContainer.new()
	var dark := StyleBoxFlat.new()
	dark.bg_color = Color8(31, 30, 31)
	dark.border_color = Color8(14, 14, 14)
	dark.set_border_width_all(1)
	dark.content_margin_top = Kit.px(4)
	dark.content_margin_bottom = Kit.px(4)
	box.add_theme_stylebox_override("panel", dark)
	box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	box.custom_minimum_size.x = Kit.px(VIEW)
	box.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	var state := RichText.text_label(state_text(t, true))
	state.name = "State"
	state.set("clip_text", true)
	state.set("horizontal_alignment", HORIZONTAL_ALIGNMENT_CENTER)
	box.add_child(state)
	v.add_child(box)
	var cargo: Array = []
	for entry in t["cargo"]:
		if entry is Array and entry.size() >= 2:
			cargo.append("%s × %s" % [Kit.count_text(int(entry[1])), Kit.pretty(str(entry[0]))])
	for entry in t["fluid"]:
		if entry is Array and entry.size() >= 2:
			cargo.append("%s × %s" % [Kit.count_text(int(entry[1])), Kit.pretty(str(entry[0]))])
	cargo.push_front("%d carriages" % int(t["carriages"]))
	cargo.push_front(p.tooltip_text)
	p.tooltip_text = "\n".join(cargo)
	return p


## A station's card: its name and the trains heading there or waiting; click: its trains.
func _station_card(name: String, n: int) -> Control:
	var b := Button.new()
	b.name = "Station_" + name
	b.focus_mode = Control.FOCUS_NONE
	b.custom_minimum_size = Kit.pxv(CARD.x, CARD.y)
	b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	b.add_theme_stylebox_override("normal", _card_style(Color8(36, 36, 36)))
	b.add_theme_stylebox_override("hover", _card_style(Color8(52, 52, 52)))
	b.add_theme_stylebox_override("pressed", _card_style(Color8(52, 52, 52)))
	b.add_theme_color_override("font_color", Kit.WHITE)
	b.add_theme_color_override("font_hover_color", Kit.WHITE)
	# A name with icons (G8) shows its first icon in the stop's place and the rest as text.
	var named := RichText.icon_and_text(name)
	b.icon = named[0] if named[0] != null else Kit.item_icon("train-stop")
	b.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
	b.vertical_icon_alignment = VERTICAL_ALIGNMENT_TOP
	b.add_theme_constant_override("icon_max_width", Kit.px(64))
	b.text = "%s\n%d trains" % [named[1], n]
	b.pressed.connect(func() -> void:
		filter = name
		_rebuild())
	return b


## Factorio's station card (O2): the stop's icon, its name with how many stops have it ("[2]"),
## "Trains: 2 / 3" (their trains and limits added up; no limit anywhere: the trains alone), the
## circuit network's limit and disabled icons with Factorio's tooltips, and "(Note: Some stops do
## not have a train limit set)" when only some have one. Click: its trains.
func _station_card_info(name: String, info: Dictionary) -> Control:
	var b := Button.new()
	b.name = "Station_" + name
	b.focus_mode = Control.FOCUS_NONE
	b.custom_minimum_size = Kit.pxv(CARD.x, CARD.y)
	b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	b.add_theme_stylebox_override("normal", _card_style(Color8(36, 36, 36)))
	b.add_theme_stylebox_override("hover", _card_style(Color8(52, 52, 52)))
	b.add_theme_stylebox_override("pressed", _card_style(Color8(52, 52, 52)))
	var v := VBoxContainer.new()
	v.mouse_filter = Control.MOUSE_FILTER_IGNORE
	v.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	v.offset_left = Kit.px(8)
	v.offset_top = Kit.px(8)
	v.offset_right = -Kit.px(8)
	v.offset_bottom = -Kit.px(8)
	v.alignment = BoxContainer.ALIGNMENT_CENTER
	v.add_theme_constant_override("separation", Kit.px(6))
	b.add_child(v)
	var named := RichText.icon_and_text(name)
	var icon := TextureRect.new()
	icon.texture = named[0] if named[0] != null else Kit.item_icon("train-stop")
	icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	icon.custom_minimum_size = Kit.pxv(64, 64)
	icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
	v.add_child(icon)
	var title := HBoxContainer.new()
	title.alignment = BoxContainer.ALIGNMENT_CENTER
	title.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var label := RichText.text_label(name, "", Kit.WHITE)
	label.name = "Name"
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	title.add_child(label)
	var count := Kit.label("[%d]" % int(info["stops"]))
	count.name = "Count"
	count.add_theme_color_override("font_color", REMARK_COLOR)
	count.mouse_filter = Control.MOUSE_FILTER_IGNORE
	title.add_child(count)
	v.add_child(title)
	var limit := int(info["limit"])
	var trains_text := "Trains: %d / %d" % [int(info["trains"]), limit] if limit >= 0 else "Trains: %d" % int(info["trains"])
	var trains := Kit.label(trains_text)
	trains.name = "Trains"
	trains.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	trains.mouse_filter = Control.MOUSE_FILTER_IGNORE
	v.add_child(trains)
	var icons := HBoxContainer.new()
	icons.alignment = BoxContainer.ALIGNMENT_CENTER
	icons.mouse_filter = Control.MOUSE_FILTER_IGNORE
	if int(info["circuit_limit"]) > 0:
		icons.add_child(_circuit_icon("CircuitLimit", CIRCUIT_LIMIT_TIP, Color.WHITE))
	if int(info["disabled"]) > 0:
		icons.add_child(_circuit_icon("CircuitDisabled", CIRCUIT_DISABLED_TIP, Color(0.9, 0.2, 0.2)))
	v.add_child(icons)
	if limit >= 0 and int(info["unlimited"]) > 0:
		var note := Kit.label(LIMIT_NOTE, "FSmallLabel")
		note.name = "LimitNote"
		note.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		note.mouse_filter = Control.MOUSE_FILTER_IGNORE
		v.add_child(note)
	var choose := func() -> void:
		filter = name
		_rebuild()
	b.pressed.connect(choose)
	return b


## A circuit network icon on a station card with Factorio's tooltip (circuit_network_panel's
## picture; the disabled one tinted as Factorio's disabled stop on the map: not checked against
## Factorio's own card).
func _circuit_icon(node_name: String, tip: String, tint: Color) -> Control:
	var icon := TextureRect.new()
	icon.name = node_name
	icon.texture = GuiAssets.core_sprite("icons/mip/circuit-connection.png")
	icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	icon.custom_minimum_size = Kit.pxv(24, 24)
	icon.self_modulate = tint
	icon.tooltip_text = tip
	icon.mouse_filter = Control.MOUSE_FILTER_PASS
	return icon


## Factorio's state names in its own words (core.cfg [gui-train-state]); `rich`: the distance in
## Factorio's remark colour, as rich text.
static func state_text(t: Dictionary, rich := false) -> String:
	var state := str(t["state"])
	var stop := str(t["stop"])
	match state:
		"wait_station":
			return "Waiting at %s" % stop if stop != "" else "Waiting at a station"
		"on_the_path", "arrive_station":
			return "Heading to %s%s" % [stop, _distance(t, rich)] if stop != "" else "On the way"
		"wait_signal", "arrive_signal":
			if train_distance_on and stop != "":
				return "Heading to %s%s" % [stop, _distance(t, rich)]
			return "Waiting at a signal"
		"no_schedule":
			return "No schedule"
		"no_path":
			return "No path to %s" % stop if stop != "" else "No path"
		"destination_full":
			return "Destination full %s" % stop if stop != "" else "Destination full"
		"manual_control":
			return "Manually driving"
		"manual_control_stop":
			return "Manually stopped"
	return state.replace("_", " ").capitalize()


## heading-to's " [N m]": the tiles left on its path (`dist`, -1 or absent: none).
static func _distance(t: Dictionary, rich: bool) -> String:
	var d := int(t.get("dist", -1))
	if not train_distance_on or d < 0:
		return ""
	return " [color=%s][%dm][/color]" % [REMARK, d] if rich else " [%dm]" % d
