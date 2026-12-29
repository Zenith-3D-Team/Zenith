extends PanelContainer
## Factorio's shortcut bar, right of the quickbar (shortcut_bar_window_frame): every shortcut of
## shortcuts.lua in its order (Alt-mode, undo, redo, copy, cut, paste, import string, blueprint,
## blueprint book, deconstruction and upgrade planner, the equipment toggles, copper, green and red
## wire, the remotes), with its own icons (base/graphics/icons/shortcut-toolbar) on
## shortcut_bar_button and its blue, red and green kinds. Like Factorio's the buttons fill columns
## top to bottom (two rows when there is room).
##
## The ⋮ button on the right (shortcut_bar_expand_button) opens Factorio's chooser above the bar:
## a row per shortcut with its small icon, a checkbox that shows or hides it on the bar (kept in
## settings: [interface] hidden_shortcuts) and its name; a row's handle drags it up or down, which is the
## bar's order too ([interface] shortcut_order; none saved: Factorio's). Shortcuts that need research the force
## hasn't done (the remotes) are greyed out there and never on the bar. Its search button filters
## the rows.
##
## `pressed(name)` goes to factorio_ui.gd, which does what the shortcut's key does, and which picks
## the number of columns and a scale so the bar fits beside the quickbar. Toggles (Alt-mode, the
## equipment) show pressed while on. Factorio's last shortcut, "Toggle visibility of tall
## entities", isn't here: its see-through fade was taken out at the owner's word.
##
## Mods' own shortcuts (mod_shortcuts.gd) come after Factorio's, on the bar and in the chooser, under the
## name "mod:<prototype>". One the mod has made unavailable is greyed out.

const Kit := preload("res://scripts/ui/factorio/kit.gd")
const GuiAssets := preload("res://scripts/ui/factorio/gui_assets.gd")
const Controls := preload("res://scripts/player/controls.gd")
const TipButton := preload("res://scripts/ui/factorio/tip_button.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const EntityPanels := preload("res://scripts/ui/factorio/entity_panels.gd")
const ItemSounds := preload("res://scripts/fx/item_sounds.gd")
const Sfx := preload("res://scripts/fx/sfx.gd")
const ItemIcons := preload("res://scripts/world/item_icons.gd")
const ModShortcuts := preload("res://scripts/ui/factorio/mod_shortcuts.gd")

## W4: shortcuts that make a new item in the cursor (Factorio's item_spawned), and the tools taken
## whose item has a pick_sound of its own (the copy and cut tools: copy-cursor, cut-cursor). The book
## and a new upgrade planner play theirs in planner_ui.gd give_new.
const SPAWNS := ["blueprint", "decon"]
const TOOL_ITEMS := {"copy": "copy-paste-tool", "cut": "cut-paste-tool"}

signal pressed(name: String)

## [name, icon, tooltip (Factorio's shortcut name), action whose key is shown, style, technology
## that must be researched before it is available ("" always)], in Factorio's order: shortcuts.lua's
## `order` strings sorted, ties by name (so copper, green, red wire; the three remotes artillery,
## discharge, spidertron). The wires have no style there: plain grey buttons like the others.
const SHORTCUTS := [
	["alt", "alt-mode", "Toggle \"Alt-mode\"", "alt_mode", "", ""],
	["undo", "undo", "Undo", "undo", "", "construction-robotics"], ["redo", "redo", "Redo", "redo", "", "construction-robotics"],
	["copy", "copy", "Copy", "copy", "", "construction-robotics"], ["cut", "cut", "Cut", "cut", "", "construction-robotics"],
	["paste", "paste", "Paste", "paste", "", "construction-robotics"],
	["import", "import-string", "Import string", "", "", "construction-robotics"],
	["blueprint", "new-blueprint", "Blueprint", "give_blueprint", "blue", "construction-robotics"],
	["book", "new-blueprint-book", "Blueprint book", "give_blueprint_book", "blue", "construction-robotics"],
	["decon", "new-deconstruction-planner", "Deconstruction planner", "give_deconstruction_planner", "red", "construction-robotics"],
	["upgrade", "new-upgrade-planner", "Upgrade planner", "give_upgrade_planner", "green", "construction-robotics"],
	["roboport", "toggle-personal-roboport", "Toggle personal roboport", "toggle_personal_roboport", "", "personal-roboport-equipment"],
	["exoskeleton", "toggle-exoskeleton", "Toggle exoskeleton", "toggle_equipment_movement_bonus", "", "exoskeleton-equipment"],
	["copper-wire", "new-copper-wire", "Make copper wire", "give_copper_wire", "", "electronics"],
	["green-wire", "new-green-wire", "Make green wire", "give_green_wire", "", "circuit-network"],
	["red-wire", "new-red-wire", "Make red wire", "give_red_wire", "", "circuit-network"],
	["artillery", "artillery-targeting-remote", "Create artillery targeting remote", "give_artillery_remote", "", "artillery"],
	["discharge", "discharge-defense-remote", "Create discharge defense remote", "give_discharge_remote", "", "discharge-defense-equipment"],
	["spidertron", "new-rts-tool", "Create spidertron remote", "give_spidertron_remote", "", "spidertron"],
]
## Toggles: drawn pressed while on.
const TOGGLES := ["alt", "roboport", "exoskeleton"]
const STYLES := {"": "FPageButton", "blue": "FBluePageButton", "red": "FRedPageButton", "green": "FGreenPageButton"}

var _buttons := {}
var _order: Array[Button] = []
var _grid := GridContainer.new()
var _columns := 6
var _gaps: Array[Control] = []
var _available := {}  # name -> false while its equipment is missing
var _locked := {}  # name -> true while its technology (shortcuts.lua's technology_to_unlock) isn't researched
var _hidden := {}  # name -> true: unticked in the chooser
var _saved_order: Array = []  # names as dragged in the chooser; [] = Factorio's order
var _dragging := ""  # the name whose handle is held
var _expand := Button.new()
## The chooser above the bar.
var chooser := PanelContainer.new()
var _rows := {}  # name -> [row, checkbox]
var _search := LineEdit.new()
## SHORTCUTS, then the mods' as rows of the same kind with their mod_shortcuts.gd entry as a seventh value.
var _list: Array = SHORTCUTS.duplicate()
var _rows_box := VBoxContainer.new()
var _rows_scroll := ScrollContainer.new()
var _techs := {}
## Zenith's toggle -> the mods' buttons that do the same.
var _twins := {}


func _ready() -> void:
	theme_type_variation = "FSlotWindow"
	# shortcut_bar_window_frame: no padding on the right (the expand button's column is there)
	add_theme_stylebox_override("panel", Kit.style_with_margins("slot_window", 8, 8, 4, 8))  # right_padding = 0: just the border
	anchor_left = 0.5
	anchor_right = 0.5
	anchor_top = 1.0
	anchor_bottom = 1.0
	grow_vertical = Control.GROW_DIRECTION_BEGIN
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 0)
	add_child(row)
	var inner := Kit.panel("FQuickbarInner")  # shortcut_bar_inner_panel
	row.add_child(inner)
	_grid.add_theme_constant_override("h_separation", 0)
	_grid.add_theme_constant_override("v_separation", 0)
	inner.add_child(_grid)
	# shortcut_bar_expand_button: 8x16 frame_button with the ⋮ dots at the top of its column
	_expand.theme_type_variation = "FFrameAction"
	_expand.focus_mode = Control.FOCUS_NONE
	_expand.toggle_mode = true
	_expand.custom_minimum_size = Kit.pxv(8, 16)
	_expand.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	_expand.tooltip_text = "Choose which shortcuts show"
	var dots := GuiAssets.core_region("icons/mip/open-panel-options-8x16-white.png", Rect2i(0, 0, 8, 16))
	if dots != null:
		_expand.icon = dots
		_expand.expand_icon = true
		_expand.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
		_expand.add_theme_color_override("icon_hover_color", Kit.BLACK)
		_expand.add_theme_color_override("icon_pressed_color", Kit.BLACK)
	else:
		_expand.text = "⋮"
	for state in ["normal", "hover", "pressed", "hover_pressed"]:
		var look := str({"normal": "frame_action", "hover": "frame_action_hover"}.get(state, "frame_action_pressed"))
		_expand.add_theme_stylebox_override(state, Kit.style_with_margins(look, 0, 0, 0, 0))
	_expand.toggled.connect(open_chooser)
	row.add_child(_expand)
	var hidden = Settings.get_value("interface", "hidden_shortcuts") if Settings.has_value("interface", "hidden_shortcuts") else []
	if hidden is Array:
		for n in hidden:
			_hidden[str(n)] = true
	var order = Settings.get_value("interface", "shortcut_order") if Settings.has_value("interface", "shortcut_order") else []
	if order is Array:
		for n in order:
			_saved_order.append(str(n))
	for s in SHORTCUTS:
		_add_button(s)
	_build_chooser()
	_apply_order()
	_refresh_visible()
	if not ModShortcuts.shortcuts.is_empty():
		update_mods()


func _add_button(s: Array) -> void:
	var b := TipButton.new()
	b.focus_mode = Control.FOCUS_NONE
	b.theme_type_variation = STYLES.get(str(s[4]), "FPageButton")
	b.custom_minimum_size = Kit.pxv(Kit.SLOT, Kit.SLOT)
	b.toggle_mode = TOGGLES.has(s[0])
	_dress(b, s)
	var keys := Controls.keys_text(str(s[3])) if str(s[3]) != "" else ""
	b.tooltip_text = str(s[2]) + (" (%s)" % keys if keys != "" else "")
	var name := str(s[0])
	var does := name
	if s.size() > 6:
		does = s[6]["does"]
	var on_press := func() -> void:
		_item_sound(does)
		pressed.emit(name)
		if s.size() > 6 and b.toggle_mode:
			_show_state(name, s[6])  # the click switched the button here, not the mod's shortcut
	b.pressed.connect(on_press)
	_grid.add_child(b)
	_buttons[name] = b
	_order.append(b)
	if str(s[5]) != "":
		_locked[name] = int(_techs.get(str(s[5]), {}).get("state", 0)) != 2


## The button's icon, or the first letters of its name.
func _dress(b: Button, s: Array) -> void:
	var icon := _icon(s)
	b.icon = icon
	b.text = str(s[2]).substr(0, 2) if icon == null else ""
	if icon != null:
		b.expand_icon = true
		b.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
		b.add_theme_constant_override("icon_max_width", Kit.px(28))  # the x56 icons at half size
		b.add_theme_constant_override("h_separation", 0)


## A mod's: its own from the graphics list when that has it, else that of the item it gives.
static func _icon(s: Array) -> Texture2D:
	if s.size() <= 6:
		return GuiAssets.shortcut_icon(str(s[1]))
	var own := ItemIcons.texture_for_kind("shortcut", s[6]["name"])
	if own == null and s[6]["item"] != "":
		own = Kit.item_icon(s[6]["item"])
	return own


## The mods' shortcuts as mod_shortcuts.gd has them now: new buttons and rows when the list is another, their
## state (available, switched on) in any case.
func update_mods() -> void:
	var mods: Array = []
	for m: Dictionary in ModShortcuts.shortcuts:
		mods.append(["mod:" + str(m["name"]), "", ModShortcuts.title_of(m["title"], m["name"]), "", "", m["tech"], m])
	if mods != _list.slice(SHORTCUTS.size()):
		for s: Array in _list.slice(SHORTCUTS.size()):
			var old: Button = _buttons[s[0]]
			_grid.remove_child(old)
			old.queue_free()
			_order.erase(old)
			_buttons.erase(s[0])
			(_rows[s[0]][0] as Control).queue_free()
			_rows.erase(s[0])
			_locked.erase(s[0])
		_list = SHORTCUTS + mods
		_twins.clear()
		for s: Array in mods:
			_add_button(s)
			_add_row(s)
			if TOGGLES.has(s[6]["does"]):
				_twins.get_or_add(s[6]["does"], []).append(_buttons[s[0]])
		_apply_order()
		_refresh_visible()
	for s: Array in mods:
		_show_state(s[0], s[6])


func _show_state(name: String, m: Dictionary) -> void:
	var b: Button = _buttons[name]
	var does: String = m["does"]
	var state: Array = ModShortcuts.states.get(m["name"], [true, false])
	b.tooltip_text = ModShortcuts.tooltip(m)
	b.disabled = not bool(state[0])
	b.toggle_mode = TOGGLES.has(does) or bool(m["toggles"])
	b.set_pressed_no_signal(is_on(does) if TOGGLES.has(does) else bool(state[1]))


## The graphics list came (the mods' own pictures with it).
func refresh_mod_icons() -> void:
	for s: Array in _list.slice(SHORTCUTS.size()):
		_dress(_buttons[s[0]], s)
		(_rows[s[0]][2] as Button).icon = _icon(s)


## Shows a toggle shortcut on or off (Alt-mode).
## W4's sound for shortcut `name` (`--inv-move-sfx=off`: none, as before).
static func _item_sound(name: String) -> void:
	if not ItemSounds.sounds_on:
		return
	if SPAWNS.has(name):
		Sfx.play_utility("item_spawned")
	elif TOOL_ITEMS.has(name):
		var sound := ItemSounds.pick_sound(str(TOOL_ITEMS[name]))
		if str(sound[0]) != ItemSounds.GENERIC:
			Sfx.play_ui(str(sound[0]), float(sound[1]))


func set_on(name: String, on: bool) -> void:
	var b: Button = _buttons.get(name)
	if b != null:
		b.set_pressed_no_signal(on)
	for twin: Button in _twins.get(name, []):
		twin.set_pressed_no_signal(on)


func is_on(name: String) -> bool:
	var b: Button = _buttons.get(name)
	return b != null and b.button_pressed


## Whether a shortcut can be used: the equipment toggles while the armour has the equipment, the
## technology once researched (Factorio shows those only when unlocked).
func show_shortcut(name: String, on: bool) -> void:
	if _available.get(name, true) != on:
		_available[name] = on
		_refresh_visible()


## Whether a shortcut works now, also one taken off the bar in the chooser.
func usable(name: String) -> bool:
	return bool(_available.get(name, true)) and not bool(_locked.get(name, false))


## The shortcuts with a technology to unlock (shortcuts.lua's technology_to_unlock: "must be researched
## before this shortcut can be used") once it is researched (techs: ui_model.gd's, state 2 = researched).
func update_unlocks(techs: Dictionary) -> void:
	_techs = techs
	var changed := false
	for s in _list:
		if str(s[5]) != "":
			var locked: bool = int(techs.get(str(s[5]), {}).get("state", 0)) != 2
			if _locked.get(str(s[0]), false) != locked:
				_locked[str(s[0])] = locked
				changed = true
	if changed:
		_refresh_visible()


## Shows or hides a shortcut on the bar, as the chooser's checkbox does (saved in the settings).
func choose(name: String, on: bool) -> void:
	if on:
		_hidden.erase(name)
	else:
		_hidden[name] = true
	Settings.set_value("interface", "hidden_shortcuts", _hidden.keys())
	_refresh_visible()


func set_columns(n: int) -> void:
	_columns = clampi(n, 1, _list.size())
	_arrange()


## Every shortcut's name in the bar's and the chooser's order: the dragged one, then what it doesn't name
## (a mod's new shortcut) as the list has them.
func ordered_names() -> Array:
	var all: Array = []
	for s in _list:
		all.append(str(s[0]))
	var out: Array = []
	for n: String in _saved_order:
		if all.has(n) and not out.has(n):
			out.append(n)
	for n: String in all:
		if not out.has(n):
			out.append(n)
	return out


## Puts shortcut `name` at place `to` (0-based) of the order, as dragging its handle in the chooser does.
## `save`: write it to the settings (at the drag's end).
func move_shortcut(name: String, to: int, save := true) -> void:
	var names := ordered_names()
	if not names.has(name):
		return
	names.erase(name)
	names.insert(clampi(to, 0, names.size()), name)
	_saved_order = names
	_apply_order()
	_arrange()
	if save:
		_save_order()


func _save_order() -> void:
	# A mod's shortcut that isn't here now keeps its place at the end for when it is back.
	var keep: Array = ordered_names()
	for n: String in _saved_order:
		if not keep.has(n):
			keep.append(n)
	_saved_order = keep
	Settings.set_value("interface", "shortcut_order", keep)


func _apply_order() -> void:
	var names := ordered_names()
	_order.clear()
	for i in names.size():
		var name: String = names[i]
		_order.append(_buttons[name])
		if _rows.has(name):
			_rows_box.move_child(_rows[name][0], i)


## A held handle's row goes where the mouse is: before the first other row whose middle is below it.
func _drag_to(y: float) -> void:
	var to := 0
	for n: String in ordered_names():
		if n == _dragging:
			continue
		var r: Control = _rows[n][0]
		if r.visible and y < r.get_global_rect().get_center().y:
			break
		to += 1
	if ordered_names().find(_dragging) != to:
		move_shortcut(_dragging, to, false)


func _grip_input(event: InputEvent, name: String) -> void:
	var mb := event as InputEventMouseButton
	if mb != null and mb.button_index == MOUSE_BUTTON_LEFT:
		if mb.pressed:
			_dragging = name
		else:
			_end_drag()
		return
	var mm := event as InputEventMouseMotion
	if mm != null and _dragging == name:
		if mm.button_mask & MOUSE_BUTTON_MASK_LEFT == 0:
			_end_drag()  # the release went elsewhere
		else:
			_drag_to((_rows[name][0] as Control).get_global_mouse_position().y)


## The handle is let go: the order it left is saved.
func _end_drag() -> void:
	if _dragging != "":
		_dragging = ""
		_save_order()


## Every shortcut, the mods' with them.
func count() -> int:
	return _list.size()


## The number of shortcuts showing.
func shown_count() -> int:
	# Counted in a loop: factorio_ui.gd's layout() asks every frame (filter() made an array and
	# called a lambda per button each time).
	var n := 0
	for b: Button in _order:
		if b.visible:
			n += 1
	return n


func button(name: String) -> Button:
	return _buttons.get(name)


# --- the chooser -------------------------------------------------------------------------------

## Factorio's chooser: a frame with search and close buttons over a list of rows.
func _build_chooser() -> void:
	chooser.theme_type_variation = "FFrame"
	chooser.theme = EntityPanels.theme()  # Factorio's checkboxes
	chooser.top_level = true
	chooser.visible = false
	chooser.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(chooser)
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", Kit.px(8))
	chooser.add_child(col)
	var head := HBoxContainer.new()
	head.add_theme_constant_override("separation", Kit.px(8))
	head.custom_minimum_size.y = Kit.px(28)
	col.add_child(head)
	_search.placeholder_text = "Search"
	_search.visible = false
	_search.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_search.text_changed.connect(_filter)
	head.add_child(_search)
	var space := Control.new()
	space.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	space.mouse_filter = Control.MOUSE_FILTER_IGNORE
	head.add_child(space)
	var find := Kit.close_button()
	find.tooltip_text = "Search"
	var lens := GuiAssets.core_sprite("icons/search.png")
	if lens != null:
		find.icon = lens
	var toggle_search := func() -> void:
		_search.visible = not _search.visible
		space.visible = not _search.visible
		if _search.visible:
			_search.grab_focus()
		else:
			_search.text = ""
			_filter("")
	find.pressed.connect(toggle_search)
	head.add_child(find)
	var close := Kit.close_button()
	close.pressed.connect(func() -> void: open_chooser(false))
	head.add_child(close)
	var list_frame := Kit.panel("FDeepFrame")
	col.add_child(list_frame)
	_rows_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_rows_scroll.focus_mode = Control.FOCUS_NONE
	list_frame.add_child(_rows_scroll)
	_rows_box.add_theme_constant_override("separation", 0)
	_rows_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_rows_scroll.add_child(_rows_box)
	for s in SHORTCUTS:
		_add_row(s)
	chooser.custom_minimum_size.x = Kit.px(490)


func _add_row(s: Array) -> void:
	var name := str(s[0])
	var r := PanelContainer.new()
	r.theme_type_variation = "FSubheader"  # shortcut_selection_row: a dark strip with a line under it
	var h := HBoxContainer.new()
	h.add_theme_constant_override("separation", Kit.px(8))
	r.add_child(h)
	# the shortcut's small icon (x24) on a small button of its kind
	var icon := Button.new()
	icon.theme_type_variation = STYLES.get(str(s[4]), "FPageButton")
	icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
	icon.focus_mode = Control.FOCUS_NONE
	icon.custom_minimum_size = Kit.pxv(20, 20)
	icon.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	icon.icon = GuiAssets.data_sprite("base/graphics/icons/shortcut-toolbar/mip/%s-x24.png" % str(s[1])) if s.size() <= 6 else null
	if icon.icon == null:
		icon.icon = _icon(s)
	icon.expand_icon = true
	icon.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
	for state in ["normal", "hover", "pressed", "disabled"]:
		var kind := str(STYLES.get(str(s[4]), "FPageButton")).trim_prefix("F").to_snake_case()
		icon.add_theme_stylebox_override(state, Kit.style_with_margins(kind, 2, 2, 2, 2))
	h.add_child(icon)
	var c := CheckBox.new()
	c.text = str(s[2])
	c.focus_mode = Control.FOCUS_NONE
	c.button_pressed = not _hidden.has(name)
	c.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	c.toggled.connect(func(on: bool) -> void: choose(name, on))
	h.add_child(c)
	var grip := Kit.panel("FDraggable")  # Factorio's reorder handle
	grip.custom_minimum_size = Kit.pxv(16, 20)
	grip.mouse_filter = Control.MOUSE_FILTER_STOP
	grip.mouse_default_cursor_shape = Control.CURSOR_VSIZE
	grip.gui_input.connect(_grip_input.bind(name))
	h.add_child(grip)
	_rows_box.add_child(r)
	_rows[name] = [r, c, icon]


func open_chooser(on: bool) -> void:
	_expand.set_pressed_no_signal(on)
	chooser.visible = on
	if not on:
		_end_drag()  # closed mid-drag: no release comes
	if on:
		_refresh_chooser()
		# As tall as its rows, but no taller than the room above the bar: then it scrolls.
		var room := get_global_rect().position.y - Kit.px(70)
		_rows_scroll.custom_minimum_size.y = minf(_rows_box.get_combined_minimum_size().y, maxf(room, Kit.px(120)))
		chooser.reset_size()
		_place_chooser()


func chooser_open() -> bool:
	return chooser.visible


func _process(_delta: float) -> void:
	if chooser.visible:
		_place_chooser()


## Over the bar, its left edge on the bar's, kept inside the window.
func _place_chooser() -> void:
	var bar := get_global_rect()
	var view := get_viewport_rect().size
	var s := chooser.size
	chooser.global_position = Vector2(clampf(bar.position.x, 0.0, maxf(0.0, view.x - s.x)), maxf(0.0, bar.position.y - s.y))


func _refresh_chooser() -> void:
	for s in _list:
		var name := str(s[0])
		var c: CheckBox = _rows[name][1]
		var usable: bool = not _locked.get(name, false)
		c.disabled = not usable
		c.set_pressed_no_signal(usable and not _hidden.has(name))
		c.modulate = Color.WHITE if usable else Color(1, 1, 1, 0.45)


func _filter(text: String) -> void:
	var t := text.strip_edges().to_lower()
	for s in _list:
		var r: Control = _rows[str(s[0])][0]
		r.visible = t == "" or str(s[2]).to_lower().contains(t)


func _refresh_visible() -> void:
	for s in _list:
		var name := str(s[0])
		var b: Button = _buttons[name]
		b.visible = bool(_available.get(name, true)) and not _locked.get(name, false) and not _hidden.has(name)
	if chooser.visible:
		_refresh_chooser()
	_arrange()


## The grid fills rows, Factorio's bar fills columns: put the visible buttons in the order that
## reads top to bottom, then left to right.
func _arrange() -> void:
	var shown: Array[Button] = []
	for b in _order:
		if b.visible:
			shown.append(b)
	var cols := mini(_columns, maxi(1, shown.size()))
	var rows := ceili(float(shown.size()) / cols)
	cols = ceili(float(shown.size()) / maxi(1, rows))
	_grid.columns = maxi(1, cols)
	for gap in _gaps:
		_grid.remove_child(gap)
		gap.queue_free()
	_gaps.clear()
	var placed := 0
	for r in rows:
		for c in cols:
			var i := c * rows + r
			if i < shown.size():
				_grid.move_child(shown[i], placed)
			else:  # the last column's empty cells: Factorio's dark slot recess
				var gap := Kit.empty_cell()
				_grid.add_child(gap)
				_grid.move_child(gap, placed)
				_gaps.append(gap)
			placed += 1
	for b in _order:
		if not b.visible:
			_grid.move_child(b, _grid.get_child_count() - 1)
