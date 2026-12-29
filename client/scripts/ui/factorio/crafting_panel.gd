extends VBoxContainer
## The hand-crafting side of the character window, laid out like Factorio's: the item group tabs
## (when the mod sends groups), then the selected group's recipes as a 10-wide grid of slot
## buttons, a new row for each subgroup. Recipes the inventory can't make now are red. Click:
## craft 1, right click: 5, Shift+click: as many as possible, like Factorio. The tooltip lists
## ingredients (red where short), time and products once the mod sends them. Ctrl+F (or the
## search field in the title bar) filters recipes by name across every group, as Factorio's search.
## The group tabs are filter_group_tab buttons (71 wide at least, 72 high) stretched over the
## width, five to a row as in Factorio's 10-slot-wide panel.

const ActionSounds := preload("res://scripts/player/action_sounds.gd")
const Kit := preload("res://scripts/ui/factorio/kit.gd")
const GuiAssets := preload("res://scripts/ui/factorio/gui_assets.gd")
const Info := preload("res://scripts/ui/factorio/info_text.gd")
const Slot := preload("res://scripts/ui/factorio/slot.gd")
const UiModel := preload("res://scripts/ui/factorio/ui_model.gd")
const MenuKit := preload("res://scripts/menu/menu_kit.gd")
const Switches := preload("res://scripts/switches.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const Wire := preload("res://scripts/util/wire.gd")
const SurfaceConditions := preload("res://scripts/ui/factorio/surface_conditions.gd")

## I4 / Q21: `--type-search=on` starts the crafting/chooser search when typing a letter over it
## without Ctrl+F (off by default so Shift/letters over the inventory never hijack focus; Ctrl+F
## and clicking the search field still open it, and Enter always leaves the field).
static var type_search := Switches.on("--type-search", false)

## --recipe-made-in=off: restore category text ("Made in: ...") instead of machine icon rows.
static var recipe_made_in := not (Switches.has("--recipe-made-in=off"))

## E (first open): a recipe list whose shown recipes are the same (groups, tab, search and that
## tab's recipe names, subgroups and icons) keeps its slots and only restyles them (counts, red,
## tooltips: `_refresh_counts`, 0.5-0.75 ms) instead of freeing and making the ~90 cells again
## (8-12 ms on every open in play, since each `craftable` ends in recipes_changed).
## `--crafting-rebuild=old`: every recipes_changed rebuilds the whole grid, as before.
static var keep_grid := Switches.value("--crafting-rebuild") != "old"

## E: the grid's first build runs while the window is still shut after join, PREBUILD_CELLS cells
## a frame, so the first open finds it made. `--inventory-prebuild=off`: built at the first open, as
## before (also character_window.gd's 110 inventory slots).
static var prebuild := Switches.on("--inventory-prebuild")
const PREBUILD_CELLS := 16

## H2: Factorio's recipe notifications (Settings → Interface → "Enable recipe notifications", on by
## default, read from Factorio's config.ini as the other interface settings): the recipes a finished
## research unlocks carry Factorio's notification mark (core/graphics/icons/mip/notification.png, the
## yellow "!") on their slot, here and in a machine's recipe chooser (production_panels.gd), and their
## group's tab carries it too, until the mouse goes over the recipe in either, as in Factorio (hovering
## clears it). The bridge's character has no player, so the marks are the client's own for the session
## (UiModel.recipe_notes), not LuaPlayer.get_recipe_notifications(). `--recipe-notifications=off`: none,
## as before.
static var notes_on := Switches.on("--recipe-notifications")
## Factorio's notification sprite: 20 pixels drawn at half (utility-sprites.lua `notification`).
const NOTE_SIZE := 10
const NOTE_NAME := "RecipeNotification"

## Rows of recipes visible at once, with and without tabs (the panel then matches the inventory).
const ROWS_WITH_TABS := 6
const ROWS := 8
const TABS_PER_ROW := 5

var model: UiModel

var _tabs := GridContainer.new()
var _tab_strip := Kit.panel("FDeepFrame")
var _grid := Kit.slot_grid()
var _scroll: ScrollContainer
var _group := ""
## Factorio's recipe search: shown with Ctrl+F; while it has text the grid holds every match.
var search: LineEdit


func _ready() -> void:
	add_theme_constant_override("separation", 0)
	search = MenuKit.textbox("", "Search recipes (Esc: clear)")
	search.theme = MenuKit.theme()
	search.focus_mode = Control.FOCUS_CLICK
	search.visible = false
	search.text_changed.connect(func(_t: String) -> void: _fill_grid())
	search.gui_input.connect(_on_search_key)
	add_child(search)
	_tabs.add_theme_constant_override("h_separation", 0)
	_tabs.add_theme_constant_override("v_separation", 0)
	_tab_strip.add_child(_tabs)
	add_child(_tab_strip)
	var pane := Kit.panel("FTabPane")
	pane.size_flags_vertical = Control.SIZE_EXPAND_FILL
	add_child(pane)
	var deep: Array = Kit.deep_scroll(Kit.pxv(Kit.SLOT * Kit.COLUMNS, Kit.SLOT * ROWS_WITH_TABS))
	pane.add_child(deep[0])
	_scroll = deep[1]
	_scroll.add_child(_grid)
	model.recipes_changed.connect(_rebuild)
	model.inventory_changed.connect(_refresh_counts)
	model.planet_changed.connect(_refresh_counts)  # what the new surface forbids
	set_process(false)
	model.research_done.connect(_note_research)
	visibility_changed.connect(func() -> void:
		if not is_visible_in_tree():
			return
		if _rebuild_stale or _pre_plan.size() > 0:
			_rebuild()
		else:
			if _counts_stale:
				_refresh_counts()
			_refresh_notes())
	_rebuild()


## The whole grid is built again only while it shows: a new recipe list or details (`recipes`,
## `rdet`, `craftable` all end in recipes_changed) cost 16-27 ms a time on the owner's save, while
## the panel was shut. Built when it next shows (or, before its first build, in slices while shut).
var _rebuild_stale := false
## The tab strip's groups and the grid's shown recipes as last built ("" = none yet).
var _tabs_sig := ""
var _grid_sig := ""
## A hidden first build in progress: the cells still to add (a recipe Dictionary, or null for an
## empty cell) from `_pre_next`, for the grid `_pre_sig`.
var _pre_plan: Array = []
var _pre_next := 0
var _pre_sig := ""
## Whether a build has made recipe cells yet (the panel's first, in _ready, has none before join).
var _built_recipes := false


func _rebuild() -> void:
	if is_inside_tree() and not is_visible_in_tree():
		_rebuild_stale = true
		if prebuild and not _built_recipes and not model.recipes.is_empty():
			_start_prebuild()
		return
	_rebuild_stale = false
	_set_tabs()
	_fill_grid()
	_mark_tabs()


## The group tabs, made again only when the groups changed (`--crafting-rebuild=old`: every time).
func _set_tabs() -> void:
	if model.groups.size() > 0 and not model.groups.has(_group):
		_group = model.groups[0]
	var with_tabs := model.groups.size() > 1
	_tab_strip.visible = with_tabs
	_scroll.custom_minimum_size.y = Kit.px(Kit.SLOT * (ROWS_WITH_TABS if with_tabs else ROWS))
	var sig := ",".join(PackedStringArray(model.groups))
	if keep_grid and sig == _tabs_sig and _tabs.get_child_count() == (model.groups.size() if with_tabs else 0):
		for t in _tabs.get_children():
			(t as Button).set_pressed_no_signal(str(t.get_meta("group", "")) == _group)
		return
	_tabs_sig = sig
	for child in _tabs.get_children():
		_tabs.remove_child(child)  # out of the layout now, not at the end of the frame
		child.queue_free()
	_tabs.columns = clampi(model.groups.size(), 1, TABS_PER_ROW)
	if with_tabs:
		for g in model.groups:
			_tabs.add_child(_tab(str(g)))


## Ctrl+F: shows the search field and puts the keys in it. `typed` (I4, a letter typed over the
## panel): the search starts with it in place of what it held.
func focus_search(typed := "") -> void:
	search.visible = true
	search.grab_focus()
	start_search(search, typed)


## A search field just focused: its text selected (Ctrl+F; typing replaces it), or `typed` in its
## place with the caret after it (I4), the field told of the change as if typed.
static func start_search(box: LineEdit, typed: String) -> void:
	if typed == "":
		box.select_all()
		return
	box.text = typed
	box.caret_column = typed.length()
	box.text_changed.emit(typed)


## Enter in a search field leaves it, the text kept (Factorio 2.1.7).
static func search_enter(box: LineEdit, event: InputEvent) -> bool:
	var key := event as InputEventKey
	if key == null or not key.pressed or not (key.keycode in [KEY_ENTER, KEY_KP_ENTER] or key.physical_keycode in [KEY_ENTER, KEY_KP_ENTER]):
		return false
	box.release_focus()
	box.accept_event()
	return true


func _on_search_key(event: InputEvent) -> void:
	if search_enter(search, event):
		return
	var key := event as InputEventKey
	if key != null and key.pressed and key.physical_keycode == KEY_ESCAPE:
		search.text = ""
		search.visible = false
		search.release_focus()
		_fill_grid()
		search.accept_event()


func _tab(group: String) -> Button:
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
			(t as Button).set_pressed_no_signal(t == b)
		_fill_grid()
	b.pressed.connect(pick)
	b.set_meta("group", group)
	return b


func _fill_grid() -> void:
	var plan := _grid_plan()
	var sig: String = plan[0]
	if keep_grid and _pre_plan.size() > 0 and sig == _pre_sig:
		_prebuild_step(_pre_plan.size())  # opened before the hidden build ended: the rest now
	if keep_grid and sig == _grid_sig and _pre_plan.is_empty():
		_restyle()  # the same cells: counts, red, tooltips and notification marks only
		_refresh_notes()
		return
	_pre_plan = []
	set_process(false)
	_clear_grid()
	for cell in plan[1]:
		_grid.add_child(_cell(cell))
	_grid_sig = sig
	_built_recipes = _built_recipes or not model.recipes.is_empty()


## The grid's cells as the model stands: [signature, cells], each cell a recipe Dictionary or null
## (an empty cell); the signature: the search, the tab and each shown recipe's name, subgroup, icon and
## ingredients (its slot's hover lights are made from them). Each subgroup starts a row, as in Factorio; at least the panel's rows are filled.
func _grid_plan() -> Array:
	var cells: Array = []
	var parts := PackedStringArray()
	var with_tabs := model.groups.size() > 1
	var subgroup := ""
	var query := search.text.strip_edges().to_lower() if search != null else ""
	parts.append("%s|%s|%s" % [query, with_tabs, _group if with_tabs and query == "" else ""])
	for r in model.recipes:
		if query != "":
			var name := str(r["name"])
			if not (name.contains(query) or Kit.recipe_name(name).to_lower().contains(query)):
				continue
		elif with_tabs and r["group"] != _group:
			continue
		if r["subgroup"] != subgroup and cells.size() % Kit.COLUMNS != 0:
			while cells.size() % Kit.COLUMNS != 0:
				cells.append(null)
		subgroup = r["subgroup"]
		cells.append(r)
		parts.append("%s/%s/%s/%s" % [r["name"], subgroup, _icon_item(r), r.get("ingredients", [])])
	var rows := ROWS_WITH_TABS if with_tabs else ROWS
	while cells.size() < rows * Kit.COLUMNS or cells.size() % Kit.COLUMNS != 0:
		cells.append(null)
	return [";".join(parts), cells]


func _cell(cell: Variant) -> Control:
	return Kit.empty_cell() if cell == null else _recipe_slot(cell)


func _clear_grid() -> void:
	for child in _grid.get_children():
		_grid.remove_child(child)  # out of the layout now, not at the end of the frame
		child.queue_free()


## E: the first build while shut, in slices (`_process`). A change of the shown recipes on the way
## starts it again; one of counts only is restyled when the panel shows.
func _start_prebuild() -> void:
	_set_tabs()  # picks the shown tab the plan follows
	var plan := _grid_plan()
	if _pre_plan.size() > 0 and plan[0] == _pre_sig:
		_counts_stale = true
		return
	_clear_grid()
	_pre_sig = plan[0]
	_pre_plan = plan[1]
	_pre_next = 0
	set_process(true)


func _process(_delta: float) -> void:
	if _pre_plan.is_empty():
		set_process(false)
		return
	_prebuild_step(PREBUILD_CELLS)


## Adds up to `n` of the hidden build's cells; the last one makes the grid current.
func _prebuild_step(n: int) -> void:
	var end := mini(_pre_plan.size(), _pre_next + n)
	for i in range(_pre_next, end):
		_grid.add_child(_cell(_pre_plan[i]))
	_pre_next = end
	if _pre_next < _pre_plan.size():
		return
	_pre_plan = []
	set_process(false)
	_grid_sig = _pre_sig
	_built_recipes = true
	_rebuild_stale = false
	_counts_stale = true  # counts as they were while it was built: restyled when the panel shows


## Whether a hidden first build is still under way (tests, probes).
func prebuilding() -> bool:
	return _pre_plan.size() > 0


func _recipe_slot(r: Dictionary) -> Slot:
	var s := Slot.new()
	var name: String = r["name"]
	s.item = _icon_item(r)
	s.set_meta("recipe", name)
	_style_recipe(s, r)
	if model.recipe_notes.has(name) and notes_shown():
		add_note(s)
	s.mouse_entered.connect(func() -> void: clear_note(name, s))
	var craft := func(button_index: int, shift: bool) -> void:
		if button_index == MOUSE_BUTTON_MIDDLE:
			return
		var cur := model.recipe(name)
		if not bool(cur.get("hand", true)):
			_show_notice("Cannot be crafted by hand", true)
			return
		var forbidden := model.cant_craft_reason(name, true)
		if forbidden != "":
			_show_notice(forbidden, true)
			return
		var n := 5 if button_index == MOUSE_BUTTON_RIGHT else 1
		if shift:  # Factorio: as many as the inventory has ingredients for
			n = maxi(1, int(cur.get("craftable", 1)))
		model.craft(name, n)
	s.clicked.connect(craft)
	# I2: its ingredients light up in the inventory while hovered, as Factorio's crafting menu does.
	var ingredients: Array = []
	for ing in r.get("ingredients", []):
		if ing is Array and not (ing as Array).is_empty():
			ingredients.append(str(ing[0]))
	model.hover_lights(s, "craft:" + name, ingredients)
	return s


## `refused`: a refused action, said with Factorio's cannot_build (v032-snd-w2b; --action-sounds).
func _show_notice(text: String, refused := false) -> void:
	show_notice(self, text, refused)


static func show_notice(from: Node, text: String, refused := false) -> void:
	if refused:
		ActionSounds.refuse_sound(ActionSounds.REFUSE)
	var p := from.get_parent()
	while p != null:
		if refused and p.has_method("hud_refusal"):
			p.hud_refusal(text)
			return
		if p.has_method("hud_message"):
			p.hud_message(text)
			return
		if p.has_method("show_message"):
			p.show_message(text)
			return
		p = p.get_parent()


## Factorio's recipe tooltip: "Ingredients:" (have/need in red where the inventory is short),
## the crafting time, "Products:", "Total raw:". The item's own lines follow (Slot.info), as
## Factorio's second box.
func _tip_lines(r: Dictionary) -> Array:
	return recipe_tip_lines(model, r)


## `inventory`: measured against the character's inventory (hand-crafting, the queue). An ingredient
## is red, as have/need, only when it is neither held nor hand-craftable from what is held (J16:
## ui_model.short_ingredients); a Total raw item red, as have/need, when fewer are held than one
## craft breaks down to. Without (an assembler's recipe chooser, J14) nothing is red but a surface
## condition the surface on show fails (with, the character's own).
static func recipe_tip_lines(m, r: Dictionary, inventory := true) -> Array:
	var lines: Array = preload("res://scripts/ui/factorio/mod_owners.gd").lead("recipe", str(r.get("name", "")), [])  # E5: "Base mod › Space Age"
	var short: Dictionary = m.short_ingredients(r) if inventory else {}
	if not r.get("ingredients", []).is_empty():
		lines.append(["Ingredients:"])
		for ing in r["ingredients"]:
			if ing is Array and ing.size() >= 2:
				var missing := short.has(str(ing[0]))
				var amount := ("%d/%s" % [int(short[str(ing[0])]), _amount(float(ing[1]))]) if missing else _amount(float(ing[1]))
				lines.append(["%s × %s" % [amount, Kit.pretty(str(ing[0]))], str(ing[0]), Kit.RED_TEXT if missing else Kit.WHITE])
	if float(r.get("energy", -1.0)) >= 0.0:
		lines.append(["⏱ %s s Crafting time" % str(snappedf(float(r["energy"]), 0.01))])
	var products: Array = r.get("products", [])
	if not products.is_empty():
		lines.append(["Products:"])
		for p in products:
			if p is Array and p.size() >= 2:
				# A chance or a range as Factoriopedia writes it: "0.7% × Uranium-235".
				var amount := Info.amount_text(float(p[1]), p[2]) if p.size() > 2 and p[2] is Array else _amount(float(p[1])) + " × "
				lines.append([amount + Kit.pretty(str(p[0])), str(p[0])])
				if p.size() > 2 and p[2] is Array and (p[2] as Array).size() > 3:
					lines.append(["  " + Info.extra_text(p[2]), "", Kit.DISABLED_TEXT])
	var conditions: Array = r["conditions"] if r.has("conditions") else m.conditions_of(str(r.get("name", "")))
	lines.append_array(SurfaceConditions.tip_lines("crafting-surface-conditions", conditions, m.craft_props(inventory)))
	# Settings → Interface → "Show total raw in recipe tooltips" (Factorio's, on by default) off: none.
	var raw: Dictionary = {"too_complex": false, "expanded": false}
	if bool(Settings.get_value("interface", "show_total_raw")):
		raw = m.total_raw(str(r.get("name", "")), r)
	if bool(raw["too_complex"]):
		lines.append(["Total raw:"])
		lines.append(["Too complex to calculate", "", Kit.DISABLED_TEXT])
	elif bool(raw["expanded"]):
		# Only worth a section when something was broken down: otherwise it repeats the ingredients.
		lines.append(["Total raw:"])
		lines.append(["⏱ %s s" % str(snappedf(float(raw["time"]), 0.01))])
		var names: Array = raw["items"].keys()
		names.sort()
		for item in names:
			var need := float(raw["items"][item])
			var have: int = m.count_of(str(item)) if inventory else 0
			if inventory and have < need:
				lines.append(["%d/%s × %s" % [have, _amount(need), Kit.pretty(str(item))], str(item), Kit.RED_TEXT])
			else:
				lines.append(["%s × %s" % [_amount(need), Kit.pretty(str(item))], str(item)])
	if inventory and not bool(r.get("hand", true)):
		lines.append(["Cannot be crafted by hand", "", Kit.RED_TEXT])
		var machines: Array[String] = m.made_in(r) if recipe_made_in and m != null and m.has_method("made_in") else ([] as Array[String])
		if not machines.is_empty():
			lines.append(["Made in:", machines, Kit.DISABLED_TEXT, "icons"])
		else:
			var cats: Array = r.get("categories", [])
			if not cats.is_empty():
				var cat_names: Array = []
				for c in cats:
					cat_names.append(Kit.pretty(str(c)))
				lines.append(["Made in: %s" % ", ".join(PackedStringArray(cat_names)), "", Kit.DISABLED_TEXT])
	return lines


static func _amount(v: float) -> String:
	return str(int(v)) if is_equal_approx(v, roundf(v)) else str(snappedf(v, 0.01))


## Red when the inventory can't make it (only known with ingredient data), with the count it can;
## faded too when no hand can, or none on this surface.
## The tooltip's lines are worked out as it opens (J16 follows intermediates: too much to do for
## every slot on each inventory change).
func _style_recipe(s: Slot, r: Dictionary) -> void:
	var name := str(r["name"])
	var hand := bool(r.get("hand", true)) and not model.forbids_recipe(name, true)
	var n: int = r["craftable"]
	s.theme_type_variation = "FRedSlotButton" if (not hand or n == 0) else "FSlotButton"
	s.ghost = not hand
	s.count = n if (hand and n > 0) else -1
	s.set_tip("%s (Recipe)" % Kit.recipe_name(name))
	if not s.tip_fn.is_valid():
		s.tip_fn = func() -> Array: return _tip_lines(model.recipe(name))
	s.queue_redraw()


## The icon to show: the recipe's own icon when it has one (fluids, multi-product and cracking
## recipes via Kit.item_icon), else its single product, else the recipe's name.
func _icon_item(r: Dictionary) -> String:
	var name := str(r["name"])
	if GuiAssets.other_icon(name) != null:
		return name
	var products: Array = r["products"]
	if products.size() == 1 and products[0] is Array:
		return str(products[0][0])
	return name


## Closed, only noted (as character_window.gd's slots): drawn when the panel shows.
var _counts_stale := false


func _refresh_counts() -> void:
	if not is_visible_in_tree():
		_counts_stale = true
		return
	_restyle()


func _restyle() -> void:
	_counts_stale = false
	for child in _grid.get_children():
		if child is Slot and child.has_meta("recipe"):
			var r := model.recipe(str(child.get_meta("recipe")))
			if not r.is_empty():
				_style_recipe(child, r)


## Whether recipe notifications show: the switch and Settings → Interface → "Enable recipe notifications".
static func notes_shown() -> bool:
	return notes_on and bool(Settings.get_value("interface", "recipe_notifications"))


## A research finished (`rdone`): the recipes it unlocks get the notification mark.
func _note_research(done: Array, _more: int, _tick: int) -> void:
	if not notes_shown():
		return
	var added := false
	for d in done:
		var tech = model.techs.get(str((d as Dictionary).get("name", ""))) if d is Dictionary else null
		if not (tech is Dictionary):
			continue
		for e in Wire.array((tech as Dictionary).get("effects")):
			if e is Array and (e as Array).size() >= 2 and str(e[0]) == "unlock-recipe":
				model.recipe_notes[str(e[1])] = true
				added = true
	if not added:
		return
	if is_inside_tree() and not is_visible_in_tree():
		_rebuild_stale = true
		return
	for child in _grid.get_children():
		if child is Slot and child.has_meta("recipe") and model.recipe_notes.has(str(child.get_meta("recipe"))):
			add_note(child)
	_mark_tabs()


## The mouse over a recipe: its notification goes, as in Factorio.
func clear_note(name: String, s: Control) -> void:
	if not model.recipe_notes.erase(name):
		return
	remove_note(s)
	_mark_tabs()


## Factorio's mark in the top left corner of a slot or tab (once).
static func add_note(c: Control) -> void:
	if c.get_node_or_null(NOTE_NAME) != null:
		return
	var mark := TextureRect.new()
	mark.name = NOTE_NAME
	mark.texture = GuiAssets.core_sprite("icons/mip/notification.png")
	mark.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	mark.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	mark.mouse_filter = Control.MOUSE_FILTER_IGNORE
	mark.position = Kit.pxv(2, 2)
	mark.size = Kit.pxv(NOTE_SIZE, NOTE_SIZE)
	c.add_child(mark)


## The mark off a slot or tab.
static func remove_note(c: Control) -> void:
	var mark := c.get_node_or_null(NOTE_NAME)
	if mark != null:
		c.remove_child(mark)
		mark.queue_free()


## A group's tab carries the mark while one of its recipes (in the panel) has one.
func _mark_tabs() -> void:
	var marked := {}
	if notes_shown():
		for r in model.recipes:
			if model.recipe_notes.has(str(r["name"])):
				marked[str(r["group"])] = true
	mark_group_tabs(_tabs, marked)


## Marks the tabs (children with a "group" meta) whose group is in `marked`, unmarks the rest.
static func mark_group_tabs(tabs: Node, marked: Dictionary) -> void:
	for t in tabs.get_children():
		if marked.has(str(t.get_meta("group", ""))):
			add_note(t)
		else:
			remove_note(t)


## The marks as the notes are now (one cleared in a machine's recipe chooser meanwhile goes).
func _refresh_notes() -> void:
	var shown := notes_shown()
	for child in _grid.get_children():
		if child is Slot and child.has_meta("recipe"):
			if shown and model.recipe_notes.has(str(child.get_meta("recipe"))):
				add_note(child)
			else:
				remove_note(child)
	_mark_tabs()
