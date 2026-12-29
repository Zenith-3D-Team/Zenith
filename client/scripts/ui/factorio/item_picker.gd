extends PanelContainer
## Factorio's "choose an item / signal" dialog (choose-elem-button's popup): a search field and a
## grid of every item (and, for signals, fluids and virtual signals) as slot buttons. Click one to
## pick it; right click or Esc closes. factorio_ui.gd owns one; machine screens open it with
## `choose(kinds, callback)`, and the callback gets (type, name): "item", "fluid", "virtual" or
## "entity" (enemies, for a turret's priority targets). Signals: `choose_signal(kinds, on_signal)`,
## with signal_kit.gd's kinds, from the bridge's signal index when it has one.
##
## The item list is the mod's item dictionary (iprotos), so it holds every item the game knows,
## sorted by name (the bridge has no item groups for items that can't be hand-crafted).

const Kit := preload("res://scripts/ui/factorio/kit.gd")
const Slot := preload("res://scripts/ui/factorio/slot.gd")
const MenuKit := preload("res://scripts/menu/menu_kit.gd")
const GuiAssets := preload("res://scripts/ui/factorio/gui_assets.gd")
const Switches := preload("res://scripts/switches.gd")
const CraftingPanel := preload("res://scripts/ui/factorio/crafting_panel.gd")
const SpacePanels := preload("res://scripts/ui/factorio/space_panels.gd")
const SignalKit := preload("res://scripts/ui/factorio/signal_kit.gd")

static var use_tabs := not (Switches.has("--item-picker-tabs=off"))
## Signal choosers show the bridge's signal index (`sigx`): every mod's signals, and recipes, entities, planets, asteroid
## chunks and qualities. `--item-picker-signals=old`: the lists below, as with a bridge that has no index.
static var use_index := not Switches.has("--item-picker-signals=old")

## Factorio's virtual signals (base game), in its own order: the "Signals" tab's subgroups (special, numbers, letters, punctuation,
## maths, colours, symbols, shapes, arrows, more arrows, pictographs), each starting a row.
const VIRTUAL_GROUPS := [
	["signal-everything", "signal-each", "signal-anything"],
	["signal-0", "signal-1", "signal-2", "signal-3", "signal-4", "signal-5", "signal-6", "signal-7", "signal-8", "signal-9"],
	["signal-A", "signal-B", "signal-C", "signal-D", "signal-E", "signal-F", "signal-G", "signal-H", "signal-I", "signal-J", "signal-K", "signal-L", "signal-M", "signal-N", "signal-O", "signal-P", "signal-Q", "signal-R", "signal-S", "signal-T", "signal-U", "signal-V", "signal-W", "signal-X", "signal-Y", "signal-Z", "signal-comma", "signal-letter-dot", "signal-exclamation-mark", "signal-question-mark"],
	["signal-colon", "signal-slash", "signal-apostrophe", "signal-quotation-mark", "signal-ampersand", "signal-circumflex-accent", "signal-number-sign", "signal-percent"],
	["signal-plus", "signal-minus", "signal-multiplication", "signal-division", "signal-equal", "signal-not-equal", "signal-less-than", "signal-greater-than", "signal-less-than-or-equal-to", "signal-greater-than-or-equal-to", "signal-left-parenthesis", "signal-right-parenthesis", "signal-left-square-bracket", "signal-right-square-bracket"],
	["signal-red", "signal-green", "signal-blue", "signal-yellow", "signal-pink", "signal-cyan", "signal-white", "signal-grey", "signal-black"],
	["signal-check", "signal-deny", "signal-no-entry", "signal-heart", "signal-alert", "signal-star", "signal-info"],
	["shape-vertical", "shape-horizontal", "shape-curve", "shape-curve-2", "shape-corner", "shape-corner-2", "shape-t", "shape-t-2", "shape-cross", "shape-diagonal-cross", "shape-diagonal", "shape-diagonal-2", "shape-curve-3", "shape-curve-4", "shape-corner-4", "shape-corner-3", "shape-t-4", "shape-t-3", "shape-circle", "signal-dot"],
	["up-arrow", "up-right-arrow", "right-arrow", "down-right-arrow", "down-arrow", "down-left-arrow", "left-arrow", "up-left-arrow"],
	["signal-rightwards-leftwards-arrow", "signal-upwards-downwards-arrow", "signal-shuffle", "signal-left-right-arrow", "signal-up-down-arrow", "signal-clockwise-circle-arrow", "signal-anticlockwise-circle-arrow", "signal-input", "signal-output"],
	["signal-fuel", "signal-lightning", "signal-battery-low", "signal-battery-mid-level", "signal-battery-full", "signal-radioactivity", "signal-thermometer-blue", "signal-thermometer-red", "signal-fire", "signal-snowflake", "signal-explosion", "signal-liquid", "signal-stack-size", "signal-recycle", "signal-trash-bin", "signal-science-pack", "signal-map-marker", "signal-white-flag", "signal-lock", "signal-unlock", "signal-speed", "signal-clock", "signal-hourglass", "signal-alarm", "signal-sun", "signal-moon", "signal-mining", "signal-skull", "signal-damage", "signal-weapon", "signal-ghost"],
]
## Internal items that never go in a filter.
const HIDDEN := ["item-unknown", "blueprint", "blueprint-book", "deconstruction-planner", "upgrade-planner",
	"copy-paste-tool", "cut-paste-tool", "selection-tool", "spidertron-remote", "artillery-targeting-remote",
	"discharge-defense-remote"]
## The base game's hidden items (prototypes.item with `hidden`): Factorio's chooser leaves them out.
const HIDDEN_ITEMS := ["artillery-wagon-cannon", "bottomless-chest", "burner-generator", "coin", "electric-energy-interface",
	"electric-energy-interface-equipment", "empty-module-slot", "express-loader", "fast-loader", "heat-interface", "infinity-cargo-wagon",
	"infinity-chest", "infinity-pipe", "lane-splitter", "linked-belt", "linked-chest", "loader", "no-item", "one-way-valve", "overflow-valve",
	"proxy-container", "rocket-part", "science", "simple-entity-with-force", "simple-entity-with-owner", "space-platform-hub",
	"spidertron-rocket-launcher-1", "spidertron-rocket-launcher-2", "spidertron-rocket-launcher-3", "spidertron-rocket-launcher-4",
	"tank-cannon", "tank-flamethrower", "tank-machine-gun", "top-up-valve", "turbo-loader", "vehicle-machine-gun"]
## Factorio's wildcard signals (base signal.lua, the "parameters" subgroup of the Unsorted tab):
## only an interrupt's conditions, targets and target names take them (S1). The kinds that ask for
## them: "parameters" all four, "parameter:item" / ":fuel" / ":fluid" / ":signal" one.
const PARAMETERS := ["signal-item-parameter", "signal-fuel-parameter", "signal-fluid-parameter", "signal-signal-parameter"]
## base.cfg's virtual-signal-name and virtual-signal-description for them.
const PARAMETER_NAMES := {"signal-item-parameter": "Item parameter", "signal-fuel-parameter": "Fuel parameter",
	"signal-fluid-parameter": "Fluid parameter", "signal-signal-parameter": "Signal parameter"}
const PARAMETER_TIP := "Special Wildcard signal\nWhen used in schedule interrupt, it will match the first %s that passes all wait conditions and replace the signal with that %s.\nThis also replaces the rich text tag in the target stop name."
const ROWS := 8
const ROWS_WITH_TABS := 6
const TABS_PER_ROW := 5
const CORE_GROUP_ICONS := {"enemies": "enemies", "environment": "environment", "tiles": "tiles-editor", "other": "unsorted"}

## Item names (and fluid names) to choose from; factorio_ui.gd fills these from the prototypes.
var items: Callable  # -> Array of item names
var fluids: Callable  # -> Array of fluid names
var entities: Callable  # -> Array of entity names a turret can target
var tiles: Callable  # -> Array of tile prototype names (a deconstruction planner's tile filters)
var map_entities: Callable  # -> Array of the entity names a deconstruction planner can filter on (buildings, trees, rocks)
var pedia_groups: Callable  # -> Array of [group_name, order]
var pedia_index: Callable  # -> Array of {"kind", "name", "group", "sub", "order"}
var on_open: Callable  # called before filling when choose() opens
var signal_index: Callable  # -> Array of {"type", "name", "group", "sub"} in the order shown; empty until it is there
var signal_groups: Callable  # -> Array of [group_name, order]
var ask_signals: Callable  # called when a signal chooser opens
var qualities: Callable  # -> Array of the unlocked qualities' names

## The text field a pick goes into (logic_kit.gd's icon_button): it gets the keyboard back when the chooser closes.
var typing_in = null

var _search: LineEdit
var _tabs := GridContainer.new()
var _tab_strip := Kit.panel("FDeepFrame")
var _scroll: ScrollContainer
var _group := ""
## The value area under the grid, Factorio's two shapes: "Or set a constant" (a decider's or
## arithmetic combinator's second operand: a header, a slider, the number and "Set constant") and a
## constant combinator signal's value ("Set request": the number, a slider and the green tick).
var _constant_row: VBoxContainer
var _constant_head: Control
var _constant_box: LineEdit
var _constant_slider: HSlider
var _constant_ok: Button
var _value_tick: Button
var _on_constant := Callable()
var _grid := Kit.slot_grid()
var _title: Label
var _kinds: Array = ["item"]
var _callback := Callable()
var _docked_mode := false
var _ghost_pick_cb := Callable()
var _qualities_fn := Callable()
var _quality := "normal"
var _quality_host := HBoxContainer.new()
## A signal chooser's quality as it opened, for its quality row; "" when it offers none.
var _signal_quality := ""
## An item filter's chooser (choose_filter): the quality row without the signal index too.
var _filter_row := false
var _from_index := false  # the grid shows the signal index
## choose_mapper(): the upgrade planner's chooser has a quality row of its own; its "From" side also a comparator, ""
## for any quality.
var _mapper := false
var _mapper_from := false
var _comparator := ""
var _late: Array = []  # the grid's slots still without their picture
var _entries: Array = []
var _group_rank := {}


func _ready() -> void:
	theme = MenuKit.theme()
	theme_type_variation = "FFrame"
	visible = false
	set_process(false)
	set_anchors_and_offsets_preset(Control.PRESET_CENTER)
	grow_horizontal = Control.GROW_DIRECTION_BOTH
	grow_vertical = Control.GROW_DIRECTION_BOTH
	z_index = 20
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", Kit.px(8))
	add_child(box)
	var bar := Kit.title_bar("Select an item", true)
	_title = bar.get_child(0)
	(bar.get_child(bar.get_child_count() - 1) as Button).pressed.connect(close)
	box.add_child(bar)
	_search = MenuKit.textbox("", "Search")
	_search.custom_minimum_size.x = Kit.px(Kit.SLOT * Kit.COLUMNS)
	var on_search := func(_t: String) -> void:
		_fill()
		reset_size()
	_search.text_changed.connect(on_search)
	# Enter leaves the search, the text kept (Factorio 2.1.7, I4; it opens with the keys in it).
	_search.gui_input.connect(func(ev: InputEvent) -> void: CraftingPanel.search_enter(_search, ev))
	box.add_child(_search)
	var content := VBoxContainer.new()
	content.add_theme_constant_override("separation", 0)
	box.add_child(content)
	_tabs.add_theme_constant_override("h_separation", 0)
	_tabs.add_theme_constant_override("v_separation", 0)
	_tab_strip.add_child(_tabs)
	_tab_strip.visible = false
	content.add_child(_tab_strip)
	var pane := Kit.panel("FTabPane")
	pane.size_flags_vertical = Control.SIZE_EXPAND_FILL
	content.add_child(pane)
	var deep: Array = Kit.deep_scroll(Kit.pxv(Kit.SLOT * Kit.COLUMNS, Kit.SLOT * ROWS))
	pane.add_child(deep[0])
	_scroll = deep[1]
	_scroll.add_child(_grid)
	_quality_host.name = "QualityHost"
	_quality_host.visible = false
	box.add_child(_quality_host)
	_build_value_area(box)


## Opens the dialog for these kinds ("item", "fluid", "virtual", and in an interrupt the wildcards:
## "parameters", "parameter:item"...); `callback(type, name)` gets the choice (a wildcard is "virtual").
func choose(kinds: Array, callback: Callable, title := "") -> void:
	if on_open.is_valid():
		on_open.call()
	_constant_row.visible = false
	_on_constant = Callable()
	typing_in = null
	_kinds = kinds
	_callback = callback
	_signal_quality = ""
	_mapper = false
	_filter_row = false
	if _asks_signals():
		want_index()
	var plain: Array = kinds.filter(func(k) -> bool: return parameters_of(str(k)).is_empty())
	_title.text = title if title != "" else ("Select a signal" if plain.size() > 1 else
		{"fluid": "Select a fluid", "entity": "Select an entity"}.get(str(plain[0]) if not plain.is_empty() else "", "Select an item"))
	_search.text = ""
	if _scroll != null:
		_scroll.scroll_vertical = 0
	_fill()
	_quality_host.visible = false
	_signal_quality_row()
	visible = true
	reset_size()
	_search.grab_focus.call_deferred()


## choose() for a signal: `on_signal` gets the SignalID picked ({"type", "name", "quality"?}). The quality row, starting at
## `quality`, is there when the bridge sent its signal index and more than one quality is unlocked.
func choose_signal(kinds: Array, on_signal: Callable, title := "", quality_now := "") -> void:
	var picked := func(type_name: String, name: String) -> void:
		on_signal.call(SignalKit.id(type_name, name, quality() if SignalKit.takes_quality(type_name, name) else ""))
	choose(kinds, picked, title)
	_signal_quality = quality_now if quality_now != "" else "normal"
	_signal_quality_row()
	reset_size()


## choose() for one side of an upgrade planner's rule: an item, and under the grid its quality, once more than one is
## unlocked. `from_side` also has Factorio's comparator, "" being any quality. `on_pick` gets (name, quality, comparator);
## quality is "" when no quality row was shown.
func choose_mapper(kinds: Array, on_pick: Callable, title: String, from_side: bool, quality_now := "", comparator_now := "") -> void:
	var picked := func(_type: String, name: String) -> void:
		on_pick.call(name, _quality if _quality_host.visible else "", _comparator if _quality_host.visible else "")
	choose(kinds, picked, title)
	_mapper = true
	_mapper_from = from_side
	_comparator = comparator_now if from_side else ""
	_quality = quality_now if quality_now != "" else "normal"
	_qualities_fn = qualities
	_rebuild_quality_row()
	reset_size()


## choose() for an item filter (an inserter's, a splitter's): `on_pick` gets (item, quality), with a quality row as
## Factorio's filter chooser has when more than one quality is unlocked, starting at `quality_now`.
func choose_filter(on_pick: Callable, quality_now := "") -> void:
	var picked := func(_type: String, name: String) -> void:
		on_pick.call(name, quality())
	choose(["item"], picked)
	_filter_row = true
	_signal_quality = quality_now if quality_now != "" else "normal"
	_signal_quality_row()
	reset_size()


## Asks the bridge for its signal index, unless it is there or this chooser wouldn't show it.
func want_index() -> void:
	if use_tabs and use_index and ask_signals.is_valid():
		ask_signals.call()


## Whether the bridge's signal index is there to choose from.
func has_index() -> bool:
	return use_tabs and use_index and signal_index.is_valid() and not (signal_index.call() as Array).is_empty()


## Whether this chooser has a quality row for its signal; still known when it has closed.
func offers_quality() -> bool:
	return _signal_quality != "" and _quality_host.visible


func quality() -> String:
	return _quality if offers_quality() else "normal"


func _signal_quality_row() -> void:
	if _docked_mode:
		return  # open_for_ghost() has its own
	if _mapper:
		_rebuild_quality_row()
		return
	if not _quality_host.visible:
		_quality = _signal_quality
	_qualities_fn = qualities if _signal_quality != "" and (_from_index or _filter_row) else Callable()
	_rebuild_quality_row()


## Refreshes the grid and tabs while open (e.g. when prototype group metadata arrives).
func refresh() -> void:
	if not visible:
		return
	_fill()
	_signal_quality_row()
	reset_size()


func _build_value_area(box: VBoxContainer) -> void:
	_constant_row = VBoxContainer.new()
	_constant_row.name = "ConstantRow"
	_constant_row.add_theme_constant_override("separation", Kit.px(4))
	_constant_row.visible = false
	var head := Kit.panel("FSubheader")
	head.custom_minimum_size.y = Kit.px(32)
	var hl := Kit.label("Or set a constant", "FHeading")
	hl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	var hm := MarginContainer.new()
	hm.add_theme_constant_override("margin_left", Kit.px(8))
	hm.add_child(hl)
	head.add_child(hm)
	_constant_head = head
	_constant_row.add_child(head)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", Kit.px(8))
	_constant_box = MenuKit.textbox("0")
	_constant_box.name = "ConstantBox"
	_constant_box.custom_minimum_size.x = Kit.px(80)
	_constant_box.alignment = HORIZONTAL_ALIGNMENT_CENTER
	_constant_box.text_submitted.connect(func(_t: String) -> void: _set_constant())
	_constant_slider = MenuKit.slider(0, 100, 1, 0)
	_constant_slider.name = "ConstantSlider"
	_constant_slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_constant_slider.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_constant_slider.value_changed.connect(func(v: float) -> void:
		if _constant_box.text.strip_edges() != str(int(v)):
			_constant_box.text = str(int(v)))
	row.add_child(_constant_slider)
	row.add_child(_constant_box)
	_constant_ok = MenuKit.button("Set constant", "FGreenButton")
	_constant_ok.name = "ConstantOk"
	_constant_ok.pressed.connect(_set_constant)
	row.add_child(_constant_ok)
	_value_tick = Button.new()
	_value_tick.name = "ValueOk"
	_value_tick.theme_type_variation = "FGreenButton"
	_value_tick.custom_minimum_size = Kit.pxv(28, 28)
	_value_tick.focus_mode = Control.FOCUS_NONE
	_value_tick.tooltip_text = "Confirm"
	var tick := GuiAssets.core_sprite("icons/mip/confirm.png")
	if tick != null:
		_value_tick.icon = tick
		_value_tick.expand_icon = true
		_value_tick.add_theme_constant_override("icon_max_width", Kit.px(20))
	else:
		_value_tick.text = "✔"
	_value_tick.pressed.connect(_set_constant)
	row.add_child(_value_tick)
	var pad := MarginContainer.new()
	for side in ["left", "right"]:
		pad.add_theme_constant_override("margin_" + side, Kit.px(8))
	pad.add_child(row)
	_constant_row.add_child(pad)
	box.add_child(_constant_row)


## The chooser of a "signal or constant" operand: the signals, and under them "Or set a constant"
## holding `constant`; on_constant(value) gets a constant set.
func choose_or_constant(kinds: Array, on_signal: Callable, constant: int, on_constant: Callable, quality_now := "") -> void:
	choose_signal(kinds, on_signal, "Select a signal", quality_now)
	_show_value(constant, on_constant, true)


## A constant combinator's signal: the chooser to swap the signal, and its value under the grid
## (a number box, a slider and the green tick), as Factorio's "Set request" popup.
func choose_with_value(kinds: Array, on_signal: Callable, value: int, on_value: Callable, quality_now := "") -> void:
	choose_signal(kinds, on_signal, "Set request", quality_now)
	_show_value(value, on_value, false)


func _show_value(value: int, on_value: Callable, constant: bool) -> void:
	_on_constant = on_value
	_constant_row.visible = true
	_constant_head.visible = constant
	_constant_ok.visible = constant
	_value_tick.visible = not constant
	# Factorio's order: the slider, then the number for a constant; the number first for a value.
	var row := _constant_box.get_parent()
	row.move_child(_constant_box, 1 if constant else 0)
	_constant_slider.max_value = maxf(100.0, float(absi(value)) * 2.0)
	_constant_slider.set_value_no_signal(clampf(value, _constant_slider.min_value, _constant_slider.max_value))
	_constant_box.text = str(value)
	reset_size()
	_constant_box.grab_focus.call_deferred()
	_constant_box.select_all.call_deferred()


func _set_constant() -> void:
	var t := _constant_box.text.strip_edges()
	if not t.is_valid_int() or not _on_constant.is_valid():
		return
	var f := _on_constant
	close()
	f.call(clampi(int(t), -2147483648, 2147483647))  # 32-bit, as Factorio's own box


## Non-modal docked remote-view ghost item panel (Bug 8): keeps panel open across picks.
func set_docked_mode(on: bool) -> void:
	_docked_mode = on
	if on:
		z_index = 0
		set_anchors_and_offsets_preset(Control.PRESET_TOP_LEFT)
		grow_horizontal = Control.GROW_DIRECTION_END
		grow_vertical = Control.GROW_DIRECTION_END


func open_for_ghost(on_pick: Callable, qualities_fn := Callable()) -> void:
	set_docked_mode(true)
	if on_open.is_valid():
		on_open.call()
	_constant_row.visible = false
	_on_constant = Callable()
	_ghost_pick_cb = on_pick
	_signal_quality = ""
	_mapper = false
	_qualities_fn = qualities_fn
	_kinds = ["item"]
	_title.text = "Select an item"
	_search.text = ""
	if _scroll != null:
		_scroll.scroll_vertical = 0
	_rebuild_quality_row()
	_fill()
	visible = true
	reset_size()


func _rebuild_quality_row() -> void:
	for c in _quality_host.get_children():
		_quality_host.remove_child(c)
		c.queue_free()
	var quals: Array = _qualities_fn.call() if _qualities_fn.is_valid() else []
	if quals.size() > 1:
		var on_q := func(q: String) -> void:
			_quality = q
			_rebuild_quality_row()
		if _mapper and _mapper_from:
			var cmp := MenuKit.dropdown([["Any quality", ""], ["=", "="], ["\u2260", "\u2260"], [">", ">"], ["<", "<"],
				["\u2265", "\u2265"], ["\u2264", "\u2264"]], _comparator)
			cmp.name = "Comparator"
			cmp.custom_minimum_size = Kit.pxv(120, 28)
			cmp.item_selected.connect(func(i: int) -> void: _comparator = str(cmp.get_item_metadata(i)))
			_quality_host.add_child(cmp)
		_quality_host.add_child(SpacePanels.quality_row(quals, _quality, on_q))
		_quality_host.visible = true
	else:
		_quality = "normal"
		_quality_host.visible = false


func close() -> void:
	_on_constant = Callable()
	visible = false
	_search.release_focus()
	_callback = Callable()
	# Later, so an Esc that closed the chooser isn't the text field's too.
	if is_instance_valid(typing_in) and typing_in.is_visible_in_tree():
		typing_in.grab_focus.call_deferred()
	typing_in = null
	if not _docked_mode:
		_ghost_pick_cb = Callable()


func is_open() -> bool:
	return visible


## Open for a text field that is `node` or in it: that text is still being written, though the chooser has the keyboard.
func writes_into(node: Node) -> bool:
	return writing() and (typing_in == node or node.is_ancestor_of(typing_in))


## Open for some text field: the keys are still typing, also once Enter has left the search.
func writing() -> bool:
	return visible and is_instance_valid(typing_in)


func _unhandled_key_input(event: InputEvent) -> void:
	var key := event as InputEventKey
	if visible and key != null and key.pressed and key.physical_keycode == KEY_ESCAPE:
		close()
		get_viewport().set_input_as_handled()
	elif writing() and key != null and key.pressed:
		get_viewport().set_input_as_handled()  # not the game's: E would open the inventory behind the chat


## The slots whose pictures a worker is reading.
func _process(_delta: float) -> void:
	SignalKit.poll_icons()
	var still: Array = []
	for s in _late:
		if SignalKit.icon_request(s.signal_type, s.item):
			s.picture_later = false
		else:
			still.append(s)
	_late = still
	if _late.is_empty():
		set_process(false)


func _clear_grid() -> void:
	_late.clear()
	for c in _grid.get_children():
		_grid.remove_child(c)
		c.queue_free()


## The wildcard signals a kind asks for ("parameters", "parameter:item"...), else [].
static func parameters_of(kind: String) -> Array:
	if kind == "parameters":
		return PARAMETERS
	if kind.begins_with("parameter:"):
		var one := "signal-%s-parameter" % kind.substr(10)
		return [one] if PARAMETERS.has(one) else []
	return []


## A signal's name in the chooser's tooltip: the wildcards' as Factorio's locale has them.
static func signal_name(name: String) -> String:
	return str(PARAMETER_NAMES.get(name, Kit.pretty(name)))


func _make_slot(type_name: String, name: String) -> Slot:
	var s := Slot.new()
	s.theme_type_variation = "FSlotButton"
	if _from_index:
		s.set_signal(SignalKit.id(type_name, name))
		if not SignalKit.icon_request(type_name, name):
			s.picture_later = true
			_late.append(s)
			set_process(true)
	else:
		s.set_stack(name, -1)
	if PARAMETER_NAMES.has(name):
		var what := name.trim_prefix("signal-").trim_suffix("-parameter")
		s.set_tip(signal_name(name), [[PARAMETER_TIP % [what, what], "", Kit.WHITE]])
	else:
		s.set_tip(_shown_name(type_name, name))
	var on_click := func(button_index: int, _shift: bool) -> void:
		if _docked_mode and _ghost_pick_cb.is_valid():
			if button_index == MOUSE_BUTTON_LEFT:
				_ghost_pick_cb.call(name, _quality)
			return
		if button_index == MOUSE_BUTTON_LEFT and _callback.is_valid():
			var f := _callback
			close()
			f.call(type_name, name)
		elif button_index == MOUSE_BUTTON_RIGHT:
			close()
	s.clicked.connect(on_click)
	return s


func _shown_name(type_name: String, name: String) -> String:
	return SignalKit.label(type_name, name) if _from_index else Kit.pretty(name)


func _matches_query(type_name: String, name: String, q: String) -> bool:
	return q == "" or name.contains(q) or _shown_name(type_name, name).to_lower().contains(q)


func _tab_button(group: String) -> Button:
	var b := Button.new()
	b.theme_type_variation = "FTab"
	b.set_meta("ui_click", "filter_group_tab")  # Factorio's item-group tab: gui-square-button-large
	b.toggle_mode = true
	b.button_pressed = group == _group
	b.focus_mode = Control.FOCUS_NONE
	b.custom_minimum_size = Kit.pxv(71, 72)
	b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	b.tooltip_text = Kit.group_name(group)
	var icon := GuiAssets.group_icon(group)
	if icon == null and CORE_GROUP_ICONS.has(group):
		icon = GuiAssets.core_sprite("icons/category/%s.png" % CORE_GROUP_ICONS[group])
	if icon != null:
		b.icon = icon
		b.expand_icon = true
		b.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
		b.add_theme_constant_override("icon_max_width", Kit.px(64))
	else:
		b.text = Kit.group_name(group)
		b.clip_text = true
	var pick := func() -> void:
		_group = group
		for t in _tabs.get_children():
			if t is Button:
				(t as Button).set_pressed_no_signal(t == b)
		if _scroll != null:
			_scroll.scroll_vertical = 0
		_fill_tabbed_grid(_search.text.strip_edges().to_lower(), _tab_strip.visible)
	b.pressed.connect(pick)
	return b


func _virtual_skip(kind: String) -> Array:
	return {"virtual:plain": SignalKit.SPECIAL, "virtual:each": ["signal-everything", "signal-anything"],
		"virtual:no-anything": ["signal-anything"]}.get(kind, [])


## Whether this chooser is for signals, not for one kind of thing: virtual signals are asked for, or several plain kinds.
func _asks_signals() -> bool:
	var plain := 0
	for kind_v in _kinds:
		var kind := str(kind_v)
		if kind == "virtual" or kind.begins_with("virtual:"):
			return true
		if parameters_of(kind).is_empty():
			plain += 1
	return plain > 1


## The kinds asked for that can be listed without the signal index.
func _old_kinds() -> Array:
	return _kinds.filter(func(k) -> bool: return not SignalKit.MORE.has(str(k))) if _asks_signals() else _kinds


func _fill() -> void:
	var q := _search.text.strip_edges().to_lower()
	var signals: Array = signal_index.call() if use_tabs and use_index and _asks_signals() and signal_index.is_valid() else []
	_from_index = not signals.is_empty()
	var groups_raw: Array = []
	var index_raw: Array = []
	if _from_index:
		groups_raw = signal_groups.call() if signal_groups.is_valid() else []
	elif use_tabs:
		groups_raw = pedia_groups.call() if pedia_groups.is_valid() else []
		index_raw = pedia_index.call() if pedia_index.is_valid() else []
	if not _from_index and (groups_raw.is_empty() or index_raw.is_empty()):
		_tab_strip.visible = false
		if _scroll != null:
			_scroll.custom_minimum_size.y = Kit.px(Kit.SLOT * ROWS)
		_fill_flat(q)
		return
	_entries = []
	if _from_index:
		_add_signals(signals)
	else:
		_add_named(index_raw)
	var has_group := {}
	for e in _entries:
		has_group[str(e["group"])] = true
	_show_tabs(q, groups_raw, has_group)


## Factorio's wildcards a kind asks for: in the Unsorted tab ("other"), its "parameters" subgroup first
## (item-groups.lua order "a").
func _add_parameters(wild: Array) -> void:
	for name in wild:
		var i := PARAMETERS.find(name)
		_entries.append({"kind": "virtual", "name": str(name), "group": "other", "sub": "parameters",
			"order": "z[interrupt-parameters]-%d" % i, "rank": -100 + i})


## The signal index's rows of the kinds asked for.
func _add_signals(rows: Array) -> void:
	var wanted := {}
	var skip: Array = PARAMETERS.duplicate()  # the game refuses them outside interrupts, and no flag says so
	for kind_v in _kinds:
		var kind := str(kind_v)
		var wild := parameters_of(kind)
		if not wild.is_empty():
			_add_parameters(wild)
		elif kind.begins_with("virtual"):
			wanted["virtual"] = true
			skip.append_array(_virtual_skip(kind))
		else:
			wanted[kind] = true
	for i in rows.size():
		var r: Dictionary = rows[i]
		var type := str(r["type"])
		var name := str(r["name"])
		if not wanted.has(type) or (type == "virtual" and skip.has(name)):
			continue
		_entries.append({"kind": type, "name": name, "group": str(r["group"]), "sub": str(r["sub"]), "order": "", "rank": i})


## The kinds asked for from the client's own lists, placed by Factoriopedia's index.
func _add_named(index_raw: Array) -> void:
	var by_key := {}
	for i in index_raw.size():
		var e: Dictionary = index_raw[i]
		var ek := "%s/%s" % [str(e.get("kind", "")), str(e.get("name", ""))]
		by_key[ek] = {
			"group": str(e.get("group", "other")),
			"sub": str(e.get("sub", "other")),
			"order": str(e.get("order", "")),
			"rank": i,
		}
	for kind_v in _old_kinds():
		var kind := str(kind_v)
		var wild := parameters_of(kind)
		if not wild.is_empty():
			_add_parameters(wild)
			continue
		if kind == "virtual" or kind.begins_with("virtual:"):
			var skip := _virtual_skip(kind)
			for gi in VIRTUAL_GROUPS.size():
				var vg: Array = VIRTUAL_GROUPS[gi]
				for si in vg.size():
					var name := str(vg[si])
					if skip.has(name):
						continue
					_entries.append({
						"kind": "virtual", "name": name, "group": "signals",
						"sub": "virtual_%02d" % gi, "order": "%02d|%03d" % [gi, si],
						"rank": gi * 100 + si,
					})
			continue
		var names: Array = []
		if kind == "item" and items.is_valid():
			names = items.call()
		elif kind == "fluid" and fluids.is_valid():
			names = fluids.call()
		elif kind == "entity" and entities.is_valid():
			names = entities.call()
		elif kind == "tile" and tiles.is_valid():
			names = tiles.call()
		elif kind == "map_entity" and map_entities.is_valid():
			names = map_entities.call()
		for n in names:
			var name := str(n)
			if HIDDEN.has(name) or (kind == "item" and HIDDEN_ITEMS.has(name)):
				continue
			var meta := {}
			if kind == "map_entity":
				meta = by_key.get("entity/" + name, by_key.get("item/" + name, {}))
			else:
				meta = by_key.get("%s/%s" % [kind, name], {})
			var group := "fluids" if kind == "fluid" else str(meta.get("group", "other"))
			var sub := str(meta.get("sub", "fluid" if kind == "fluid" else kind))
			var order := str(meta.get("order", name))
			var rank := int(meta.get("rank", 1000000))
			_entries.append({
				"kind": kind, "name": name, "group": group,
				"sub": sub, "order": order, "rank": rank,
			})


## The tabs of the groups the entries are in, in Factorio's order, and the grid.
func _show_tabs(q: String, groups_raw: Array, has_group: Dictionary) -> void:
	var active_groups: Array = []
	for g in groups_raw:
		var gname := str(g[0]) if g is Array and g.size() >= 1 else str(g)
		if gname != "technologies" and has_group.has(gname) and not active_groups.has(gname):
			active_groups.append(gname)
	for extra in ["fluids", "signals", "other"]:
		if has_group.has(extra) and not active_groups.has(extra):
			active_groups.append(extra)
	for gname in has_group.keys():
		var gs := str(gname)
		if gs != "technologies" and not active_groups.has(gs):
			active_groups.append(gs)
	_group_rank = {}
	for i in active_groups.size():
		_group_rank[str(active_groups[i])] = i
	if (_group == "" or not active_groups.has(_group)) and not active_groups.is_empty():
		_group = str(active_groups[0])
	var show_tabs := active_groups.size() > 1 and q == ""
	_tab_strip.visible = show_tabs
	if _scroll != null:
		_scroll.custom_minimum_size.y = Kit.px(Kit.SLOT * (ROWS_WITH_TABS if show_tabs else ROWS))
	for child in _tabs.get_children():
		_tabs.remove_child(child)
		child.queue_free()
	if show_tabs:
		_tabs.columns = clampi(active_groups.size(), 1, TABS_PER_ROW)
		for g in active_groups:
			_tabs.add_child(_tab_button(str(g)))
	_fill_tabbed_grid(q, show_tabs)


func _fill_tabbed_grid(q: String, show_tabs: bool) -> void:
	_clear_grid()
	var shown: Array = []
	for entry in _entries:
		var e: Dictionary = entry
		if q != "":
			if _matches_query(str(e["kind"]), str(e["name"]), q):
				shown.append(e)
		elif str(e["group"]) == _group:
			shown.append(e)
	var sort_entries := func(a: Dictionary, b: Dictionary) -> bool:
		var ga := int(_group_rank.get(str(a["group"]), 999))
		var gb := int(_group_rank.get(str(b["group"]), 999))
		if ga != gb:
			return ga < gb
		var ra := int(a["rank"])
		var rb := int(b["rank"])
		if ra != rb:
			return ra < rb
		var oa := str(a["order"])
		var ob := str(b["order"])
		if oa != ob:
			return oa < ob
		return str(a["name"]) < str(b["name"])
	shown.sort_custom(sort_entries)
	var cells := 0
	var prev_sub := ""
	for entry in shown:
		var e: Dictionary = entry
		var sub := str(e["sub"])
		if q == "" and prev_sub != "" and sub != prev_sub:
			while cells % Kit.COLUMNS != 0:
				_grid.add_child(Kit.empty_cell())
				cells += 1
		prev_sub = sub
		_grid.add_child(_make_slot(str(e["kind"]), str(e["name"])))
		cells += 1
	while cells % Kit.COLUMNS != 0:
		_grid.add_child(Kit.empty_cell())
		cells += 1
	var min_rows := ROWS_WITH_TABS if show_tabs else ROWS
	while cells < Kit.COLUMNS * min_rows:
		_grid.add_child(Kit.empty_cell())
		cells += 1


func _fill_flat(q: String) -> void:
	_clear_grid()
	var cells := 0
	var blocks: Array = []  # [kind, names, sort them?]: each starts a row
	for kind in _old_kinds():
		var names: Array = []
		if not parameters_of(str(kind)).is_empty():
			blocks.append(["virtual", parameters_of(str(kind)), false])
			continue
		if kind == "item" and items.is_valid():
			names = items.call()
		elif kind == "fluid" and fluids.is_valid():
			names = fluids.call()
		elif kind == "virtual" or kind.begins_with("virtual:"):
			# "virtual:plain" has no Each / Anything / Everything (a constant combinator's, a comparison's second signal);
			# "virtual:each" has Each only (an arithmetic combinator's operands), "virtual:no-anything" all but Anything (an output).
			var skip: Array = _virtual_skip(str(kind))
			for group in VIRTUAL_GROUPS:
				blocks.append(["virtual", group.filter(func(n: String) -> bool: return not skip.has(n)), false])
			continue
		elif kind == "entity" and entities.is_valid():
			names = entities.call()
		elif kind == "tile" and tiles.is_valid():
			names = tiles.call()
		elif kind == "map_entity" and map_entities.is_valid():
			names = map_entities.call()
		blocks.append([kind, names, true])
	for block in blocks:
		var kind: String = block[0]
		var names: Array = block[1].duplicate()
		if block[2]:
			names.sort()
		for n in names:
			var name := str(n)
			if HIDDEN.has(name) or (kind == "item" and HIDDEN_ITEMS.has(name)) or not _matches_query(kind, name, q):
				continue
			_grid.add_child(_make_slot(kind, name))
			cells += 1
		# Each kind starts a row, like Factorio's groups.
		while cells % Kit.COLUMNS != 0:
			_grid.add_child(Kit.empty_cell())
			cells += 1
	while cells < Kit.COLUMNS * ROWS:
		_grid.add_child(Kit.empty_cell())
		cells += 1
