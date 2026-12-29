extends PanelContainer
## An open machine's screen, the right side of the character window like in Factorio (the
## inventory stays on the left), from the mod's "gui" messages (twice a second while open). Under
## the title (the entity's name) Factorio's status line (a coloured dot and "Working", "No
## ingredients", "No fuel", "Normal" for a chest...) and the entity preview, then
## production_panels.gd's rows as Factorio lays them out:
##   chest:      a 10-wide grid with the red X limit button inside it (click it, then a slot, to
##               move the limit there; right click: no limit); logistic chests' filters, requests
##               and trash slots
##   assembler:  the recipe row (gear: Factorio's recipe chooser, a window of its own, as is an
##               assembler without a recipe), ingredients, progress with %, products, fuel, modules
##   furnace:    the product row, source, progress, result (the recycler's 12), fuel, modules
##   drills, burners, reactors, labs, beacons, the agricultural tower: their own rows
##   others:     each inventory as a row of slots
## then what entity_panels.gd draws for the kind (inserter filters, splitter priorities, power
## switch, rocket parts, pole statistics, train stop, schedule, roboport logistics),
## entity_settings.gd's (colour, speaker, pump filter, turret targets, display panel messages),
## circuit_panel.gd's (combinators, the circuit and logistic connection, the network signals),
## and the fluid boxes of entities that aren't production machines. Slots report clicks to
## factorio_ui.gd (slot_clicked), which picks stacks up into the cursor or moves them. Without slot
## data from the mod (`gui.slots`) the slots are the item totals and a click takes them
## (take/put). The mod closes the screen when the machine is gone or out of reach.

const ListJoin := preload("res://scripts/ui/factorio/list_join.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")
const Kit := preload("res://scripts/ui/factorio/kit.gd")
const GuiAssets := preload("res://scripts/ui/factorio/gui_assets.gd")
const Slot := preload("res://scripts/ui/factorio/slot.gd")
const EntityPanels := preload("res://scripts/ui/factorio/entity_panels.gd")
const SpacePanels := preload("res://scripts/ui/factorio/space_panels.gd")
const ProductionPanels := preload("res://scripts/ui/factorio/production_panels.gd")
const MenuKit := preload("res://scripts/menu/menu_kit.gd")
const LogicWindows := preload("res://scripts/ui/factorio/logic_windows.gd")
const CircuitWindow := preload("res://scripts/ui/factorio/circuit_window.gd")
const SmoothBar := preload("res://scripts/ui/factorio/smooth_bar.gd")
const LogicKit := preload("res://scripts/ui/factorio/logic_kit.gd")
const EditorWindows := preload("res://scripts/ui/factorio/editor_windows.gd")
const ScheduleEditor := preload("res://scripts/ui/factorio/schedule_editor.gd")
const Wire := preload("res://scripts/util/wire.gd")
const OpenSounds := preload("res://scripts/fx/open_sounds.gd")
const Switches := preload("res://scripts/switches.gd")
const LocaleNames := preload("res://scripts/world/locale_names.gd")

## Shown or hidden (the window lays itself out around it).
signal opened_changed(open: bool)
## A slot of the machine was clicked. `index` is 1-based, or 0 without slot data (then `item` and
## `count` are the total of that item in `role`).
signal slot_clicked(role: String, index: int, item: String, count: int, button_index: int, shift: bool, ctrl: bool)
signal slots_updated
signal open_network_requested(id: int)
signal items_panel_toggled(pressed: bool)
signal search_changed(query: String)

const ROLE_TITLES := {
	"chest": "Contents", "input": "Ingredients", "output": "Products", "fuel": "Fuel",
	"burnt": "Burnt result", "modules": "Modules", "cargo": "Cargo", "ammo": "Ammo", "trunk": "Trunk",
	"turret_ammo": "Ammo", "car_ammo": "Ammo", "trash": "Trash", "robots": "Robots", "repair": "Repair packs",
	"rocket": "Rocket inventory",
}
const OTHER_ROLES := ["input", "output", "fuel", "burnt", "modules", "chest", "cargo", "ammo", "trunk", "turret_ammo",
	"car_ammo", "robots", "repair", "rocket", "trash"]
## Space Age's hub and landing pad hold hundreds of slots: their inventories scroll after this
## many rows, so the platform's settings under them stay on screen.
const SCROLL_ROWS := 4
const SCROLLED_KINDS := ["hub", "pad"]
## No message for this long means the mod refused to open it (it says why) or the link is gone.
const STALE_MSEC := 3000
## Entity status (defines.entity_status names) -> the dot Factorio shows. Anything else is yellow.
## (waiting_to_launch_rocket green and out_of_logistic_network red: measured in 2.1's windows, Nauvis review.)
const GREEN_STATUS := ["working", "normal", "charging", "discharging", "fully_charged", "networks_connected",
	"waiting_to_launch_rocket"]
const RED_STATUS := ["item_ingredient_shortage", "fluid_ingredient_shortage", "full_output", "waiting_for_space_in_destination",
	"no_modules_to_transmit", "no_food", "full_burnt_result_output", "no_power", "no_fuel", "no_recipe", "no_ingredients", "no_input_fluid", "no_minable_resources",
	"no_research_in_progress", "missing_required_fluid", "missing_science_packs", "disabled", "disabled_by_script",
	"disabled_by_control_behavior", "marked_for_deconstruction", "not_plugged_in_electric_network", "no_ammo", "broken",
	"networks_disconnected", "frozen", "not_connected_to_rail", "out_of_logistic_network"]
## Status names whose English text isn't the name with spaces (core.cfg's [entity-status]).
const STATUS_TEXT := {
	"full_output": "Output full", "waiting_for_space_in_destination": "Target full",
	"cant_divide_segments": "Cannot divide segments", "not_enough_space_in_output": "Not enough space in the output",
	"full_burnt_result_output": "Burnt result output full",
	"waiting_for_rockets_to_arrive": "Waiting for rocket to arrive",
	"not_connected_to_hub_or_pad": "Not connected to hub or landing pad",
	"too_far_from_pad_to_unload": "Too far from landing pad to unload",
	"computing_navigation": "Computing Navigation",
}
## A cargo bay opens the landing pad or hub it is joined to: the bridge answers with that one's unit, and the
## window goes over to it (_joined). A message of the window open before may still be on its way for this long.
const BAY_OLD_MSEC := 250

var protos: ProtoDB
## The open window's entity prototype and whether it's a ghost, for its close sound.
var _sound_proto := 0
var _sound_ghost := false
## Set by factorio_ui.gd: the UI model (commands), the item chooser, the held item, the names of
## train stops near the camera, and opening the statistics window (kind, target).
var model = null
var picker = null
var held_item := Callable()
var held_quality := Callable()
var stop_names := Callable()
var open_stats := Callable()
## (unit, map position): remote view following a mover (a train window's camera click).
var remote_follow := Callable()
## (unit, map position): start remote driving a locomotive; stop_remote_drive() ends it; unit 0 none.
var remote_drive := Callable()
var stop_remote_drive := Callable()
## Train stop card click: opens that train's locomotive schedule on the remote view map (factorio_ui.gd).
var train_card_picked := Callable()
var remote_drive_unit := 0
## platform_windows.gd: the question before a hub's platform is deleted.
var platform_windows: Control = null
## (unit, prototype name, type): the model chooser for the open building (M8, model_chooser.gd),
## from the title bar's Model button.
var open_model := Callable()
var model_button: Button
## (prototype name): opens Factoriopedia on the open entity's page (title bar Factoriopedia button).
var open_pedia := Callable()
var pedia_button: Button
var search_button: Button
var search_field: LineEdit
## Unit number of the entity being shown or asked for; 0 when closed.
var unit := 0
## The open entity's identity as `open` named it ({u, p, x, y}) and its prototype name.
var target := {}
var _unit_before := 0
var _asked_msec := 0
var proto_name := ""
## Where the stack in the cursor came from: [role, index], or [] (factorio_ui.gd sets it).
var hand_slot: Array = []

var _title: Label
var items_button: Button
var _hub_tab := "Logistics"
var _body := VBoxContainer.new()
var _columns := HBoxContainer.new()
var _fit := ScrollContainer.new()  # round _columns: the screen's height bounded by Zenith's window
## Zenith's window height the screen leaves free: the title bar, the HUD below, a margin.
const WINDOW_ROOM := 220
var _progress: ProgressBar = null
var _recipes: Array = []  # what the assembler can make (`rl`), kept between messages
var _recipe_groups: Array = []  # their item groups (`rg`), for the chooser's tabs
var _recipes_uncraftable := {}  # recipes in `rl` the machine can't make (`ru`: surface / limits)
var _recipes_no_quality := {}  # recipes in `rl` that don't accept non-normal quality (`rnq`)
var _picking := false  # the recipe chooser is showing (the gear button)
var _pick_quality := "normal"  # the quality the recipe chooser sets (Space Age)
var _pick_group := ""  # the chooser's group tab
var _was_alone := false
## The entity preview, kept while the same prototype's screen is rebuilt.
var _preview: Control = null
var _preview_proto := ""
var _preview_rocket := false
## What the progress bar shows: "pr" (crafting) or "mp" (mining).
var _progress_key := "pr"
## The progress and fuel bars drawn on between the twice-a-second states (I26).
var _progress_smooth := SmoothBar.new(true, 1000)
var _fuel_smooth := SmoothBar.new(false, 1000)
## smooth-progress: the productivity bonus bar, a lab's research bar and its packs' pies run on the
## same way, moved in place instead of rebuilding the screen at each 5% / 1% / message
## (`--smooth-bars=old`: set from the message on each rebuild, as before).
static var smooth_more := Switches.value("--smooth-bars") != "old"
var _bonus_smooth := SmoothBar.new(true, 1000)
var _research_smooth := SmoothBar.new(false, 2500, true)  # `rs` comes once a second
var _research_seen := -1.0
var _research_tech := ""
var _pack_smooth: Dictionary = {}  # lab pack slot (1-based) -> SmoothBar
var _sig := ""
var _scroll_key := ""  # unit|kind of the last build, whose scroll places a rebuild keeps
var _last_msec := 0
var _last: Dictionary = {}
## Setting the chest's limit: the next slot click moves the bar there.
var _setting_bar := false
## Hovered 1-based slot index while _setting_bar is true (0 when not hovering a slot).
var _bar_hover := 0
var _bar_slots: Array[Slot] = []
## The circuit and logistic connection windows docked on the right (circuit_window.gd).
var circuit_dock = CircuitWindow.new()
var _clicked_beside: LineEdit = null  # the number box the mouse button went down beside
var _pressed_in := false  # the left button last went down over this window or the circuit window


func _ready() -> void:
	theme = EntityPanels.theme()
	theme_type_variation = "FFrameRight"
	visible = false
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", Kit.px(8))
	add_child(box)
	# Factorio's entity window is one frame: the entity's name heads the character window's half
	# (character_window.gd shows title_text() there), this half carries on the drag handle to the
	# close button, and the contents sit in an inside_shallow_frame.
	var bar := Kit.title_bar("", true)
	_title = bar.get_child(0)
	_title.visible = false
	items_button = LogicKit.frame_button("icons/mip/select-icon.png", "Items (ghost cursor for remote logistics & modules)", true)
	items_button.name = "ItemsButton"
	items_button.toggle_mode = true
	items_button.visible = false
	if items_button.icon == null:
		items_button.text = "Items"
	items_button.toggled.connect(func(on: bool) -> void:
		items_panel_toggled.emit(on)
		_watch_items_panel())
	bar.add_child(items_button)
	bar.move_child(items_button, 0)
	(bar.get_child(bar.get_child_count() - 1) as Button).pressed.connect(close)
	circuit_dock.screen = self
	circuit_dock.add_buttons(bar)
	# M8: Zenith's own, beside Factorio's circuit buttons: this building's model from another pack.
	model_button = LogicKit.frame_button("icons/mip/grid-view.png", "Model: draw this building with another model pack's model", false)
	model_button.name = "ModelButton"
	model_button.toggle_mode = false
	if model_button.icon == null:
		model_button.text = "3D"
	var on_model := func() -> void:
		var proto: ProtoDB.EntityProto = protos.entities_by_name.get(proto_name) if protos != null else null
		if open_model.is_valid() and unit > 0 and proto != null:
			open_model.call(unit, proto_name, proto.type)
	model_button.pressed.connect(on_model)
	bar.add_child(model_button)
	bar.move_child(model_button, bar.get_child_count() - 2)
	# Factorio 2.1 title bar buttons: search (with inline field to its left) and Factoriopedia.
	search_field = MenuKit.textbox("", "Search")
	search_field.name = "EntitySearch"
	search_field.focus_mode = Control.FOCUS_CLICK
	search_field.custom_minimum_size.x = Kit.px(110)
	search_field.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	search_field.visible = false
	var on_search_text := func(_t: String) -> void:
		_apply_entity_search()
	search_field.text_changed.connect(on_search_text)
	var on_search_key := func(ev: InputEvent) -> void:
		if ProductionPanels.CraftingPanel.search_enter(search_field, ev):
			return
		var k := ev as InputEventKey
		if k != null and k.pressed and k.physical_keycode == KEY_ESCAPE:
			if search_field.text != "":
				search_field.text = ""
				_apply_entity_search()
			else:
				search_field.visible = false
				search_field.release_focus()
				_apply_entity_search()
			search_field.accept_event()
	search_field.gui_input.connect(on_search_key)
	bar.add_child(search_field)
	bar.move_child(search_field, bar.get_child_count() - 2)
	search_button = LogicKit.frame_button("icons/search.png", "Search (Ctrl+F)", false)
	search_button.name = "SearchButton"
	search_button.toggle_mode = false
	if search_button.icon == null:
		search_button.icon = GuiAssets.core_sprite("icons/mip/search.png")
	if search_button.icon == null:
		search_button.text = "S"
	var on_search_btn := func() -> void:
		_toggle_search()
	search_button.pressed.connect(on_search_btn)
	bar.add_child(search_button)
	bar.move_child(search_button, bar.get_child_count() - 2)
	var pedia_tip := LocaleNames.words("gui.open-in-factoriopedia", "Open in Factoriopedia")
	pedia_button = LogicKit.frame_button("icons/mip/factoriopedia.png", pedia_tip, false)
	pedia_button.name = "PediaButton"
	pedia_button.toggle_mode = false
	if pedia_button.icon == null:
		pedia_button.icon = GuiAssets.side_menu_icon(10)
	if pedia_button.icon == null:
		pedia_button.text = "?"
	var on_pedia := func() -> void:
		if open_pedia.is_valid() and proto_name != "":
			open_pedia.call(proto_name)
	pedia_button.pressed.connect(on_pedia)
	bar.add_child(pedia_button)
	bar.move_child(pedia_button, bar.get_child_count() - 2)
	_dock.call_deferred()
	box.add_child(bar)
	# Factorio's bigger windows (silo, landing pad, hub) add columns of their own beside the first.
	_columns.add_theme_constant_override("separation", Kit.px(12))
	_columns.size_flags_vertical = Control.SIZE_EXPAND_FILL
	# Bounded by Zenith's window: as tall as the screen needs, but no taller than the room above the
	# HUD, then it scrolls (owner: a modded storehouse's slots and requests ran off the bottom).
	_fit.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_fit.focus_mode = Control.FOCUS_NONE
	_fit.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_fit.add_child(_columns)
	box.add_child(_fit)
	_columns.minimum_size_changed.connect(_fit_to_window)
	get_viewport().size_changed.connect(_fit_to_window)
	var shallow := Kit.panel("FShallowFrame")
	shallow.size_flags_vertical = Control.SIZE_EXPAND_FILL
	shallow.custom_minimum_size.x = Kit.px(Kit.SLOT * Kit.COLUMNS + 24)
	_columns.add_child(shallow)
	var pad := MarginContainer.new()
	for side in ["left", "top", "right", "bottom"]:
		pad.add_theme_constant_override("margin_" + side, Kit.px(12))
	pad.add_theme_constant_override("margin_top", Kit.px(8))
	shallow.add_child(pad)
	_body.add_theme_constant_override("separation", Kit.px(8))
	_body.size_flags_vertical = Control.SIZE_EXPAND_FILL
	pad.add_child(_body)


## The panel the Items button opens (beside this screen in the character window) also closes by itself (its X, Esc):
## the button lets go then, or the next click would only unpress it.
func _watch_items_panel() -> void:
	var panel := get_parent().get_node_or_null("RemoteItemsPanel") as Control if get_parent() != null else null
	if panel == null or panel.has_meta("items_button_watched"):
		return
	panel.set_meta("items_button_watched", true)
	panel.visibility_changed.connect(func() -> void:
		if not panel.visible:
			items_button.set_pressed_no_signal(false))


## The screen as tall as its contents, up to what Zenith's window has room for; beyond, it scrolls.
func _fit_to_window() -> void:
	if not is_inside_tree():
		return
	var want := _columns.get_combined_minimum_size()
	var vp := get_viewport_rect().size
	var cap_y := maxf(Kit.px(200), vp.y - Kit.px(WINDOW_ROOM))
	var cap_x := maxf(Kit.px(320), vp.x - Kit.px(48))
	var scrolls_y := want.y > cap_y
	var scrolls_x := want.x > cap_x
	_fit.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO if scrolls_x else ScrollContainer.SCROLL_MODE_DISABLED
	var fitted := Vector2(minf(want.x + (Kit.px(12) if scrolls_y else 0.0), cap_x), minf(want.y, cap_y))
	if not _fit.custom_minimum_size.is_equal_approx(fitted):
		_fit.custom_minimum_size = fitted


## Asks the mod to open an entity. The panel shows once its first state arrives.
func request(target_unit: int, cmd: Dictionary) -> void:
	_leave_number_box()
	if target_unit != unit:
		_drop_chooser()
	# Opening another entity from an open window: only the new one's open sound plays.
	var switching := visible
	_unit_before = unit
	_asked_msec = Time.get_ticks_msec()
	unit = target_unit
	target = cmd.duplicate()
	_progress_smooth = SmoothBar.new(true, 1000)
	_fuel_smooth = SmoothBar.new(false, 1000)
	_bonus_smooth = SmoothBar.new(true, 1000)
	_research_smooth = SmoothBar.new(false, 2500, true)
	_research_seen = -1.0
	_research_tech = ""
	_pack_smooth.clear()
	_last_msec = Time.get_ticks_msec()
	_sig = ""
	_recipes = []
	_recipe_groups = []
	_recipes_uncraftable = {}
	_recipes_no_quality = {}
	_pick_group = ""
	_picking = false
	_hub_tab = "Logistics"
	_setting_bar = false
	_bar_hover = 0
	_bar_slots.clear()
	set_meta("chooser_search", "")
	set_meta("silo_pick", null)
	set_meta("storage_filter_q", "normal")
	_clear_entity_search()
	_last = {}
	_set_open(false, switching)
	Bridge.send(cmd)


func is_open() -> bool:
	return visible and unit != 0


## The open entity's name, for the window's title.
func title_text() -> String:
	return _title.text


## The circuit window goes right of the screen, in the same row of the character window.
func _dock() -> void:
	var parent := get_parent()
	if parent != null and circuit_dock.get_parent() == null:
		parent.add_child(circuit_dock)
		parent.move_child(circuit_dock, get_index() + 1)


## Entity types whose Factorio window is a narrow one of its own, without the character's
## inventory beside it (seen in tools/ui_reference's pictures).
const ALONE_TYPES := ["lamp", "programmable-speaker", "power-switch", "display-panel", "pump", "storage-tank",
	"splitter", "lane-splitter", "transport-belt", "arithmetic-combinator", "decider-combinator", "constant-combinator",
	"selector-combinator", "offshore-pump", "accumulator", "radar", "heat-interface", "rail-signal", "rail-chain-signal",
	"locomotive", "train-stop", "pipe", "pipe-to-ground", "heat-pipe", "land-mine",
	"loader", "loader-1x1", "infinity-pipe", "electric-energy-interface"]


## Whether the open entity was opened from map or 3D remote view (or is out of reach). The hub the
## character sits in isn't: the view round it is a remote one (`rv`), the hub itself is in reach.
func is_remote_view() -> bool:
	if model != null and unit != 0 and unit == int(model.own_hub):
		return far()
	return int(target.get("rv", 0)) == 1 or far()


## Whether the open entity's window has the character's inventory beside it.
func shows_inventory() -> bool:
	if choosing_recipe() or is_remote_view():
		return false
	var proto: ProtoDB.EntityProto = protos.entities_by_name.get(proto_name) if protos != null else null
	if proto != null and proto.type == "boiler" and not knows_slots("fuel") and not (_last.get("inv", {}) as Dictionary).has("fuel"):
		return false  # a heat exchanger: the compact window, its temperature only
	return proto == null or not ALONE_TYPES.has(proto.type)


## Factorio opens an assembler without a recipe (or after its gear button) as the recipe chooser
## alone: "Select a recipe for assembling".
func choosing_recipe() -> bool:
	if str(_last.get("kind", "")) != "crafter" or int(_last.get("fixed", 0)) == 1:
		return false
	return _picking or str(_last.get("recipe", "")) == ""


## Ctrl+F while an entity window (or its recipe chooser) is open: focuses its search box. `typed`
## (I4, a letter typed over the chooser): only the recipe chooser starts searching on bare typing.
func focus_search(typed := "") -> bool:
	if not is_open():
		return false
	if choosing_recipe():
		var box: LineEdit = find_child("ChooserSearch", true, false)
		if box == null:
			return false
		box.visible = true
		box.grab_focus()
		ProductionPanels.CraftingPanel.start_search(box, typed)
		return true
	if typed != "" or search_field == null:
		return false
	search_field.visible = true
	search_field.grab_focus()
	search_field.select_all()
	return true


func _toggle_search() -> void:
	if not is_open():
		return
	if choosing_recipe():
		var box: LineEdit = find_child("ChooserSearch", true, false)
		if box == null:
			return
		if box.visible and box.text == "":
			box.visible = false
			box.release_focus()
		else:
			box.visible = true
			box.grab_focus()
			box.select_all()
		return
	if search_field == null:
		return
	if search_field.visible and search_field.text == "":
		search_field.visible = false
		search_field.release_focus()
		_apply_entity_search()
	else:
		search_field.visible = true
		search_field.grab_focus()
		search_field.select_all()


func _clear_entity_search() -> void:
	if search_field != null:
		search_field.text = ""
		search_field.visible = false
		if search_field.has_focus():
			search_field.release_focus()
	_apply_entity_search()


static func slot_matches_query(s: Slot, q: String) -> bool:
	for candidate in [s.item, s.filter_item, s.ghost_req_item]:
		var name := str(candidate)
		if name != "" and (name.to_lower().contains(q) or Kit.pretty(name).to_lower().contains(q)):
			return true
	return false


func _apply_entity_search() -> void:
	var q := search_field.text.strip_edges().to_lower() if search_field != null and search_field.visible else ""
	for c in _columns.find_children("*", "Button", true, false):
		if c is Slot:
			var s := c as Slot
			if q == "":
				s.set_search_state(0)
			else:
				s.set_search_state(1 if slot_matches_query(s, q) else -1)
	search_changed.emit(q)


## The open entity's prototype type ("" unknown).
func proto_type() -> String:
	var proto: ProtoDB.EntityProto = protos.entities_by_name.get(proto_name) if protos != null else null
	return proto.type if proto != null else ""


## On its own (no inventory half) the screen is a whole frame with its own title.
func set_alone(alone: bool) -> void:
	theme_type_variation = "FFrame" if alone else "FFrameRight"
	_title.visible = alone


## Closes the screen and tells the mod.
func close() -> void:
	if unit != 0:
		EditorWindows.commit_field(self)
		_leave_number_box()
		Bridge.send({"t": "close"})
	close_local()


## Hides the screen without a message (the mod closed it, or the session restarted).
func close_local() -> void:
	drop_number()
	_drop_chooser()
	unit = 0
	_set_open(false)


## A chooser opened from this entity's window closes with it: its answer goes to whatever the screen shows then, so
## it would set the next entity's. One writing into another window's text field (the chat's) stays.
func _drop_chooser() -> void:
	if unit == 0 or picker == null or not picker.is_open():
		return
	if picker.writing() and not (is_ancestor_of(picker.typing_in) or circuit_dock.is_ancestor_of(picker.typing_in)):
		return
	picker.typing_in = null
	picker.close()


## Takes up to n of an item out of the machine (inventory `role`, or anywhere if "").
func take(role: String, item: String, n: int) -> void:
	var cmd := {"t": "take", "u": unit, "item": item, "n": n}
	if role != "":
		cmd["inv"] = role
	Bridge.send(cmd)


## Puts up to n of an item from the character's inventory into the machine.
func put(item: String, n: int) -> void:
	if is_open() and n > 0:
		Bridge.send({"t": "put", "u": unit, "item": item, "n": n})


## Opened from the remote view out of reach (`gui.far`): items can't move, modules are asked for.
func far() -> bool:
	return int(_last.get("far", 0)) == 1


## Pending insert_plan ghost request on (role, 1-based slot index), or {}.
func slot_insert_request(role: String, idx: int) -> Dictionary:
	var irq = _last.get("irq")
	if irq is Dictionary and (irq as Dictionary).get(role) is Array:
		for entry in irq[role]:
			if entry is Array and entry.size() >= 3 and int(entry[0]) == idx:
				return {"item": str(entry[1]), "count": int(entry[2]), "quality": str(entry[3]) if entry.size() >= 4 else "normal"}
	if role == "modules":
		var mrq := module_requests()
		if idx >= 1 and idx <= mrq.size() and mrq[idx - 1] != "":
			return {"item": str(mrq[idx - 1]), "count": 1, "quality": "normal"}
	return {}


## Whether (role, 1-based slot index) is scheduled for bot removal via removal_plan.
func slot_removal_request(role: String, idx: int) -> bool:
	var rrq = _last.get("rrq")
	if rrq is Dictionary and (rrq as Dictionary).get(role) is Array:
		for entry in rrq[role]:
			if entry is Array and entry.size() >= 1 and int(entry[0]) == idx:
				return true
	return false


func _has_any_requestable_slots() -> bool:
	var slots = _last.get("slots")
	if slots is Dictionary and not (slots as Dictionary).is_empty():
		return true
	var inv = _last.get("inv")
	if inv is Dictionary and not (inv as Dictionary).is_empty():
		return true
	return module_requests().size() > 0 or str(_last.get("kind", "")) in ["hub", "pad", "silo", "container", "crafter", "furnace", "lab", "turret", "vehicle", "roboport"]


## Each module slot's requested module ("" for none; `gui.mrq`), for the faint icons Factorio draws.
func module_requests() -> Array:
	var out: Array = []
	for v in (_last.get("mrq", []) if _last.get("mrq") is Array else []):
		out.append(str(v))
	return out


## The machine's inventories come slot by slot (`gui.slots`), plus virtual slots for an inserter's
## hand and a transport belt's lanes.
func knows_slots(role: String) -> bool:
	if role == "hand":
		return _last.get("ins") is Dictionary
	if role == "belt_1" or role == "belt_2":
		return _last.get("bl") is Array
	var slots = _last.get("slots")
	return slots is Dictionary and slots.get(role) is Array


## The stack in slot `index` (1-based) of the machine's `role`, as {"item", "count"} or {}.
func stack_at(role: String, index: int) -> Dictionary:
	var list := _slot_list(role)
	return list[index - 1] if index >= 1 and index <= list.size() else {}


## The status line's text and dot colour for an entity status name ("" when the mod sent none).
static func status_text(status: String) -> String:
	if status == "":
		return ""
	# In the player's language from Factorio's locale; its keys are the names with dashes, but for one.
	var key := "waiting-for-rocket-to-arrive" if status == "waiting_for_rockets_to_arrive" else status.replace("_", "-")
	return LocaleNames.words("entity-status." + key, STATUS_TEXT.get(status, status.substr(0, 1).to_upper() + status.substr(1).replace("_", " ")))


static func status_color(status: String) -> String:
	if GREEN_STATUS.has(status):
		return "green"
	if RED_STATUS.has(status):
		return "red"
	return "yellow"


func set_hand_slot(slot: Array) -> void:
	if slot != hand_slot:
		hand_slot = slot.duplicate()
		_rebuild_now()


## The window asked for is a cargo bay's and `msg` that of the landing pad or hub it belongs to.
func _joined(msg: Dictionary) -> bool:
	if unit == 0 or not _last.is_empty() or protos == null or not (str(msg.get("kind", "")) in ["pad", "hub"]):
		return false
	var proto: ProtoDB.EntityProto = protos.entity(int(target.get("p", 0)))
	if proto == null or proto.type != "cargo-bay":
		return false
	return int(msg.get("u", 0)) != _unit_before or Time.get_ticks_msec() - _asked_msec > BAY_OLD_MSEC


var _lists_in := {}  # the `gl` lists under way
var _long_lists := {}  # k -> [unit, list]: for that unit's next state


## `gl`: a list of the window's next state that was too long to go inside it.
func handle_list(msg: Dictionary) -> void:
	var k := str(msg.get("lk", ""))
	var list: Variant = ListJoin.take(_lists_in, k, msg)
	if list != null:
		_long_lists[k] = [int(msg.get("u", 0)), list]


func _take_lists(msg: Dictionary) -> void:
	for k in _long_lists.keys():
		if int(_long_lists[k][0]) != unit:
			continue
		if k != "stops":
			msg[k] = _long_lists[k][1]
			_long_lists.erase(k)
		elif msg.get("tr") is Dictionary and not msg["tr"].has("stops"):
			# (Kept: should a part of the next state's be lost, the last whole list stands.)
			msg["tr"]["stops"] = _long_lists[k][1]


func handle(msg: Dictionary) -> void:
	if _joined(msg):
		unit = int(msg.get("u", 0))
	if unit == 0 or int(msg.get("u", 0)) != unit:
		return  # a late message for a screen that has been closed or replaced
	if msg.get("closed", false):
		close_local()
		return
	_take_lists(msg)
	_last_msec = Time.get_ticks_msec()
	_last = msg
	var kind := str(msg.get("kind", "other"))
	var proto: ProtoDB.EntityProto = protos.entity(int(msg.get("p", 0))) if protos != null else null
	_title.text = Kit.entity_name(proto.name) if proto != null else "Machine"
	if int(msg.get("gh", 0)) == 1:
		_title.text = "Ghost: %s" % _title.text
	if choosing_recipe():
		_title.text = "Select a recipe for assembling"
	_title.set_meta("proto", proto.name if proto != null else "")
	proto_name = proto.name if proto != null else ""
	var rl = msg.get("rl")
	if rl is Array:
		_recipes = rl.duplicate()
		_recipe_groups = (msg.get("rg") as Array).duplicate() if msg.get("rg") is Array else []
		_recipes_uncraftable = {}
		for rname in Wire.array(msg.get("ru")):
			_recipes_uncraftable[str(rname)] = true
		_recipes_no_quality = {}
		for rname in Wire.array(msg.get("rnq")):
			_recipes_no_quality[str(rname)] = true
	var inv = msg.get("inv")
	if not (inv is Dictionary):
		inv = {}
	# Not `pw` (the buffer's fill): no row shows it, as in Factorio, and it changes on nearly every
	# message of a working machine, which rebuilt the whole screen each time.
	var sig := "%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s" % [kind, str(msg.get("recipe", "")), JSON.stringify(inv),
		JSON.stringify(msg.get("slots", {})), _picking, JSON.stringify(_recipes), str(msg.get("status", "")),
		JSON.stringify(msg.get("fb", [])), JSON.stringify(hand_slot), _setting_bar, _panel_sig(msg) + _production_sig(msg) + LogicWindows.sig_extra(self, msg)]
	# Not while a text field of the screen is being typed in: rebuilding would take it away.
	if sig != _sig and not _editing():
		_sig = sig
		_build(kind, str(msg.get("recipe", "")), inv)
	_report_bars(msg)
	if _preview != null:
		ProductionPanels.set_preview_health(_preview, msg.get("hp"))
	SpacePanels.refresh(self, msg)
	LogicWindows.refresh(self, msg)
	_follow_train(msg)
	_sound_proto = int(msg.get("p", 0))
	_sound_ghost = int(msg.get("gh", 0)) == 1
	_set_open(true)
	circuit_dock.refresh(msg, LogicWindows.entity_type(self))
	# The chooser and the machine are different windows (alone or beside the inventory).
	var alone := not shows_inventory()
	if alone != _was_alone:
		_was_alone = alone
		opened_changed.emit(true)
	if msg.has("slots") and msg["slots"] is Dictionary:
		slots_updated.emit()


## The train window's camera keeps above the train as it moves (entity_panels.gd's _train_camera).
func _follow_train(msg: Dictionary) -> void:
	var cam = get_meta("train_camera") if has_meta("train_camera") else null
	var tr = msg.get("tr")
	if is_instance_valid(cam) and cam is Camera3D:
		# Q28: the follower moves it every frame from the drawn carriage (train_camera.gd).
		var follow = (cam as Camera3D).get_parent().get_parent().get_node_or_null("TrainFollow")
		if follow != null and tr is Dictionary and tr.get("pos") is Array and (tr["pos"] as Array).size() >= 2:
			follow.hear(Vector2(int(tr["pos"][0]), int(tr["pos"][1])) / 256.0)
		if follow != null and follow.following():
			return
	if is_instance_valid(cam) and cam is Camera3D and tr is Dictionary and tr.get("pos") is Array and (tr["pos"] as Array).size() >= 2:
		EntityPanels.aim_train_camera(cam, Vector2(int(tr["pos"][0]), int(tr["pos"][1])) / 256.0)


func _process(delta: float) -> void:
	if unit != 0 and Time.get_ticks_msec() - _last_msec > STALE_MSEC:
		close_local()
		return
	_draw_bars(delta)


## A state's progress and fuel for the bars that run on between states (I26): a crafter's says
## how fast it goes (`ps`, unless short of power: then it is learnt), a drill's and the fuel's are
## learnt from the states; standing machines hold what the bridge says.
func _report_bars(msg: Dictionary) -> void:
	var status := str(msg.get("status", "working"))
	var running := status == "working" or status == "low_power" or status == ""
	if msg.has(_progress_key):
		var per_second := -1.0
		if _progress_key == "pr" and msg.has("ps") and status != "low_power":
			per_second = int(msg["ps"]) / 1000.0
		_progress_smooth.report(int(msg[_progress_key]) / 1000.0, per_second, running)
	if msg.has("bn"):
		_fuel_smooth.report(int(msg["bn"]) / 1000.0, -1.0, running)
	if smooth_more:
		_report_more(msg, status, running)
	_draw_bars(0.0)


## smooth-progress: the purple bonus bar (a crafter's runs at its craft rate times the bonus, a
## drill's is learnt), a lab's research (learnt from `rs`, reported only when it moved) and its
## packs' pies (learnt, like the fuel).
func _report_more(msg: Dictionary, status: String, running: bool) -> void:
	if msg.has("bp") and int(msg.get("pb", 0)) > 0:
		var bonus_rate := -1.0
		if _progress_key == "pr" and msg.has("ps") and status != "low_power":
			bonus_rate = int(msg["ps"]) / 1000.0 * int(msg["pb"]) / 1000.0
		_bonus_smooth.report(int(msg["bp"]) / 1000.0, bonus_rate, running)
	if str(msg.get("kind", "")) != "lab":
		return
	var tech := str(model.research) if model != null else ""
	var progress := float(model.research_progress) if model != null else 0.0
	if tech != _research_tech or not is_equal_approx(progress, _research_seen) or not running:
		_research_tech = tech
		_research_seen = progress
		_research_smooth.report(progress, -1.0, running and tech != "")
	var packs := _meta_node("lab_packs")
	if packs == null:
		return
	var seen := {}
	for entry in Wire.array(msg.get("ld")):
		if entry is Array and entry.size() >= 2:
			var i := int(entry[0])
			seen[i] = true
			if not _pack_smooth.has(i):
				_pack_smooth[i] = SmoothBar.new(false, 1000)
			(_pack_smooth[i] as SmoothBar).report(int(entry[1]) / 1000.0, -1.0, running)
	for i in _pack_smooth.keys():
		if not seen.has(i):
			_pack_smooth.erase(i)
			if i >= 1 and i <= packs.get_child_count() and packs.get_child(i - 1) is Slot:
				(packs.get_child(i - 1) as Slot).set_progress(-1.0)


## A bar or row production_panels.gd put in a meta of this screen, if it is still in it.
func _meta_node(key: String) -> Control:
	if not has_meta(key):
		return null
	var node = get_meta(key)
	return node if is_instance_valid(node) and node is Control and is_ancestor_of(node) else null


func _draw_bars(delta: float) -> void:
	if not visible:
		return
	if _progress != null and is_instance_valid(_progress):
		var v := _progress_smooth.advance(delta)
		if v >= 0.0:
			ProductionPanels.set_percent(_progress, v)
	var fuel := _fuel_bar()
	if fuel != null:
		var f := _fuel_smooth.advance(delta)
		if f >= 0.0:
			fuel.value = f * 1000.0
	if smooth_more:
		_draw_more(delta)


func _draw_more(delta: float) -> void:
	var bonus := _meta_node("bonus_bar") as ProgressBar
	if bonus != null:
		var b := _bonus_smooth.advance(delta)
		if b >= 0.0:
			bonus.value = b * 1000.0
	var research := _meta_node("lab_bar") as ProgressBar
	if research != null:
		var r := _research_smooth.advance(delta)
		if r >= 0.0:
			research.value = r * 1000.0
			var pct := _meta_node("lab_pct") as Label
			var shown := floori(r * 100.0)
			if pct != null and int(pct.get_meta("pct", -1)) != shown:
				pct.set_meta("pct", shown)
				pct.text = "%d%%" % shown
	if _pack_smooth.is_empty():
		return
	var packs := _meta_node("lab_packs")
	if packs == null:
		return
	for i in _pack_smooth:
		var p := (_pack_smooth[i] as SmoothBar).advance(delta)
		if p >= 0.0 and i >= 1 and i <= packs.get_child_count() and packs.get_child(i - 1) is Slot:
			(packs.get_child(i - 1) as Slot).set_progress(p)


## production_panels.gd's burner bar in the screen, if it has one.
func _fuel_bar() -> ProgressBar:
	if not has_meta("fuel_bar"):
		return null
	var bar = get_meta("fuel_bar")
	return bar if is_instance_valid(bar) and bar is ProgressBar and is_ancestor_of(bar) else null


## What entity_panels.gd draws from, for the rebuild check: the settings, without what changes all
## the time (a moving train's speed and state).
func _panel_sig(msg: Dictionary) -> String:
	var tr = msg.get("tr")
	var train_part: Variant = null
	if tr is Dictionary:
		if proto_type() == "locomotive":
			train_part = [tr.get("manual"), tr.get("sched"), tr.get("stops"), tr.get("ints"), tr.get("name")]
		else:
			train_part = [tr.get("manual"), tr.get("sched"), tr.get("cargo"), tr.get("fuel"), tr.get("fluids"), tr.get("stops"), tr.get("ints"), tr.get("name")]
	var ins = msg.get("ins")
	if ins is Dictionary and ins.has("h"):
		ins = ins.duplicate()
		ins.erase("h")  # the hand: logic_windows.gd's refresh() shows it without a rebuild
	var hub = msg.get("hub")
	var hub_part = [hub.get("n"), hub.get("pa"), hub.get("prov"), hub.get("sched"), hub.get("sec"), hub.get("dest"), hub.get("ints"), hub.get("reqc")] if hub is Dictionary else null
	return JSON.stringify([ins, msg.get("ao"), msg.get("desc"), msg.get("guns"), msg.get("spl"), msg.get("sw"), msg.get("rk"), msg.get("dp"), msg.get("bar"),
		msg.get("wfl"), msg.get("cb"), msg.get("stop"), msg.get("lg"), msg.get("sig"), train_part, msg.get("cc"), msg.get("col"), msg.get("spk"),
		msg.get("pf"), msg.get("tgt"), hub_part, msg.get("pad"), msg.get("eff"), msg.get("rq"), msg.get("ql"),
		msg.get("irq"), msg.get("rrq"), msg.get("mrq")])  # (what robots are to bring or take shows as soon as it is asked)


## machine_info.lua's fields that change the layout (the progress bar updates in place).
func _production_sig(msg: Dictionary) -> String:
	# A lab's research box follows the research (its name, each whole percent, the one that just finished):
	# with the labs standing still nothing else in its message changes.
	var research: Array = []
	if str(msg.get("kind", "")) == "lab" and model != null:
		# smooth-progress: the bar and its % move in place (_draw_more), so only the name and the end rebuild.
		var whole := -1 if smooth_more else floori(float(model.research_progress) * 100.0)
		research = [model.research, whole, model.research_finished, model.research_finished_level,
			ProductionPanels.lab_finished]
	# smooth-progress: the packs' pies (coming and going too) and the bonus bar move in place, so
	# neither each `ld` nor the bonus's 5% steps rebuild the screen any more.
	var ld = msg.get("ld") if not smooth_more else null
	var bp := -1 if smooth_more else roundi(int(msg.get("bp", 0)) / 50.0)
	return JSON.stringify([msg.get("rd"), msg.get("rp"), msg.get("fixed"), msg.get("mt"), msg.get("lc"), msg.get("li"), ld,
		int(msg.get("pb", 0)) > 0, msg.has("pb"), msg.has("bn"), bp, _recipes_uncraftable.size(), _recipes_no_quality.size(),
		roundi(int(msg.get("tc", 0)) / 100.0), _pick_group, _pick_quality, _recipe_groups.size(), research])


## The number box being typed in, in this window or the circuit window beside it: one that sends its number when left.
func _number_box() -> LineEdit:
	var focus := (get_viewport().gui_get_focus_owner() if is_inside_tree() else null) as LineEdit
	if focus == null or not focus.has_meta("sends_when_left"):
		return null
	return focus if is_ancestor_of(focus) or circuit_dock.is_ancestor_of(focus) else null


## Before the window closes or shows another entity: the bridge takes a number only for the entity it has open, so one
## typed without Enter goes out first.
func _leave_number_box() -> void:
	var box := _number_box()
	if box != null:
		box.release_focus()


## Escape, or an entity that is gone: a number typed without Enter isn't sent, to nobody.
func drop_number() -> void:
	var box := _number_box()
	if box != null:
		box.set_block_signals(true)
		box.release_focus()
		box.set_block_signals(false)


## A click beside a number box leaves it, as in Factorio (Godot keeps the focus: nothing else here takes it). At the
## button's release, before what was clicked hears of it: the game's answer never rebuilds the window in mid-click.
func _input(event: InputEvent) -> void:
	var mb := event as InputEventMouseButton
	if mb == null or mb.button_index != MOUSE_BUTTON_LEFT or not visible:
		return
	if mb.pressed:
		_pressed_in = _under(self, mb.position) or (circuit_dock.is_visible_in_tree() and _under(circuit_dock, mb.position))
		_clicked_beside = _number_box()
		if _clicked_beside != null:
			if _under(_clicked_beside, mb.position):
				_clicked_beside = null
	else:
		if is_instance_valid(_clicked_beside) and _clicked_beside.has_focus():
			_clicked_beside.release_focus()
		_clicked_beside = null


func _under(c: Control, at: Vector2) -> bool:
	return Rect2(Vector2.ZERO, c.size).has_point(c.get_global_transform_with_canvas().affine_inverse() * at)


## Whether a press on this window or the circuit window is still down: a state rebuilding one then would free the
## button or slider before the release, and the click would be lost. The next state draws it.
func clicking() -> bool:
	return _pressed_in and Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT)


func _editing() -> bool:
	# (Not this window's own rebuilds, `_rebuild_now`: they answer the press.)
	if _sig != "" and clicking():
		return true
	var focus: Control = get_viewport().gui_get_focus_owner() if is_inside_tree() else null
	if (focus is LineEdit or focus is TextEdit) and is_ancestor_of(focus):
		return true
	if EntityPanels.choosing(self) or (picker != null and picker.writes_into(self)):
		return true
	# An open request editor too: a delivery would rebuild it away, with what was set in it. The window catches up
	# with the first state after it closes (as the character's Logistics tab does).
	for re in find_children("RequestEditor", "Control", true, false):
		if (re as Control).is_visible_in_tree():
			return true
	for c in find_children("*", "ColorPickerButton", true, false):
		var pop: PopupPanel = (c as ColorPickerButton).get_popup()
		if pop != null and pop.visible:
			return true
	for pop_name in ["RequestEditor", "GroupEditor"]:
		for p in find_children(pop_name + "*", "Control", true, false):
			if (p as Control).visible:
				return true
	return false


## `quiet`: no close sound (another entity's window takes its place).
func _set_open(open: bool, quiet := false) -> void:
	if visible != open:
		visible = open
		# v032-open-sounds: the entity's open_sound as the bridge's answer opens it, its close_sound as
		# it closes (Esc, E, the mod closing it); a refused open never shows, so plays nothing.
		if open or not quiet:
			OpenSounds.play(_sound_proto, _sound_ghost, not open)
		opened_changed.emit(open)
	if not open:
		if items_button != null:
			items_button.set_pressed_no_signal(false)
			items_button.visible = false
		items_panel_toggled.emit(false)
		_clear_entity_search()
		# A popup left visible would count as being edited and keep the next window from being built.
		for pop_name in ["RequestEditor", "GroupEditor"]:
			for p in find_children(pop_name + "*", "Control", true, false):
				(p as Control).visible = false
		_setting_bar = false
		_bar_hover = 0
		_bar_slots.clear()
		circuit_dock.refresh({}, "")
		# The train window's "Change train group" and "Add interrupt" popups hang off the screen
		# itself, not its body: left behind, one showed over the next screen and moved that one's train.
		ScheduleEditor.drop_edit_window(self)
		remove_meta("interrupt_edit")
		for popup_name in ["TrainGroupDialog", "InterruptDialog"]:
			var popup := get_node_or_null(popup_name)
			if popup != null:
				remove_child(popup)
				popup.queue_free()


## The screen is rebuilt whenever what it shows changes (a hub's inventory every second on a busy
## platform), and its scroll boxes came back at the top: the hub's schedule jumped up while being
## scrolled (owner's G6). Their places are kept across rebuilds of the same entity's screen.
func _build(kind: String, recipe: String, inv: Dictionary) -> void:
	ScheduleEditor.drop_edit_window(self)  # schedule_editor.gd's interrupts() puts it back
	var kept: Array = []
	var same := _scroll_key == "%d|%s" % [unit, kind]
	var outer := _fit.scroll_vertical if same else 0
	var typed := _unsent_texts() if same and visible else {}
	if same:
		for sc in _columns.find_children("*", "ScrollContainer", true, false):
			kept.append((sc as ScrollContainer).scroll_vertical)
	_scroll_key = "%d|%s" % [unit, kind]
	_build_screen(kind, recipe, inv)
	for box in _columns.find_children("*", "TextEdit", true, false):
		if typed.has(str(box.name)):
			(box as TextEdit).text = typed[str(box.name)][0]
			(box.get_parent() as Control).visible = typed[str(box.name)][1]
	if kept.any(func(v: int) -> bool: return v > 0):
		_keep_scrolls(_columns.find_children("*", "ScrollContainer", true, false), kept)
	if outer > 0:
		_keep_scrolls([_fit], [outer])
	elif not same:
		_fit.scroll_vertical = 0


## What is typed in the large text boxes and not confirmed yet: {box's name: [text, whether
## it is open (a description's opens and closes with its button)]}. They are sent by their
## tick alone, so a rebuild (an icon picked meanwhile) puts it back. The boxes keep the text they were built
## with, or that was sent, as their meta `given`.
func _unsent_texts() -> Dictionary:
	var out := {}
	for box in _columns.find_children("*", "TextEdit", true, false):
		var text: String = (box as TextEdit).text
		if box.has_meta("given") and text != str(box.get_meta("given")):
			out[str(box.name)] = [text, (box.get_parent() as Control).visible]
	return out


## Puts the new scroll boxes back where the old ones were, once their contents are laid out (the
## scroll bar's range is known only then: set earlier, the value is clamped to 0).
func _keep_scrolls(scrolls: Array, kept: Array) -> void:
	if not is_inside_tree():
		return
	var applied: Array = []
	for i in mini(scrolls.size(), kept.size()):
		var sc: ScrollContainer = scrolls[i]
		var v: int = kept[i]
		if v <= 0:
			continue
		var bar := sc.get_v_scroll_bar()
		var put := func() -> void:
			if is_instance_valid(sc):
				sc.scroll_vertical = v
		bar.changed.connect(put)
		put.call()
		applied.append([bar, put])
	# Only while the rebuild settles: afterwards the player's own scrolling stays.
	for i in 2:
		if not is_inside_tree():
			break  # the game was left meanwhile
		await get_tree().process_frame
	for a in applied:
		var bar: ScrollBar = a[0]
		if is_instance_valid(bar) and bar.changed.is_connected(a[1]):
			bar.changed.disconnect(a[1])


func _build_screen(kind: String, recipe: String, inv: Dictionary) -> void:
	_bar_slots.clear()
	for child in _body.get_children():
		_body.remove_child(child)
		if child != _preview:  # the preview's 3D view is kept across rebuilds of the same entity
			child.queue_free()
	_progress = null
	_progress_key = "pr"
	for c in _columns.get_children():
		if c.has_meta("extra_column"):
			_columns.remove_child(c)
			c.queue_free()
	if choosing_recipe():  # the chooser has no status line
		if search_field != null:
			search_field.visible = false
			search_field.text = ""
			search_changed.emit("")
		if pedia_button != null:
			pedia_button.visible = proto_name != ""
		_body.add_child(_recipe_picker(recipe))
		return
	_body.add_child(_status_row(kind, recipe))
	var ptype := proto_type()
	# Factorio's entity preview under the status (a train's window has its camera instead).
	if kind != "train" and proto_name != "":
		var rocket := kind == "silo" and ProductionPanels.rocket_stands(_last)
		if _preview == null or _preview_proto != proto_name or _preview_rocket != rocket:
			if _preview != null:
				_preview.queue_free()
			var proto: ProtoDB.EntityProto = protos.entities_by_name.get(proto_name)
			_preview = ProductionPanels.preview(proto_name, ptype, proto.size() if proto != null else Vector2.ONE, rocket)
			_preview_proto = proto_name
			_preview_rocket = rocket
		if _preview.get_parent() != null:  # a window that wrapped it last time (the train stop's)
			_preview.get_parent().remove_child(_preview)
		var eprops = model.get("eprops") if model != null else null
		var pid := int(_last.get("p", 0))
		var ex: Dictionary = (eprops.get(pid, {}) as Dictionary).get("x", {}) if eprops is Dictionary and eprops.get(pid) is Dictionary else {}
		ProductionPanels.set_preview_arrows(_preview, ProductionPanels.preview_pipe_arrows(ptype, ex, ProductionPanels.recipe_details(self, recipe)))
		ProductionPanels.set_preview_health(_preview, _last.get("hp"))
		_body.add_child(_preview)
	var own := LogicWindows.build(self, kind, inv, _body)
	match "" if own else kind:
		"":
			pass
		"container":
			_build_chest(inv)
		"crafter":
			var gear := func() -> void:
				_picking = true
				_rebuild_now()
			_progress = ProductionPanels.crafter(self, _body, recipe, gear)
		"furnace":
			_progress = ProductionPanels.furnace(self, _body)
		"lab":
			ProductionPanels.lab(self, _body)
		"silo":  # Factorio's two columns: the rocket parts' production and progress; the rocket
			_progress = ProductionPanels.crafter(self, _body, str(_last.get("recipe", "")), Callable())
			if _last.get("rk") is Dictionary:
				_body.add_child(ProductionPanels.rocket_progress(_last["rk"]))
			var col := _column()
			if inv.has("rocket") or knows_slots("rocket"):
				col.add_child(Kit.label(LocaleNames.words("gui-rocket-silo.rocket-inventory-label", ROLE_TITLES["rocket"]), "FHeading"))
				col.add_child(ProductionPanels.bare_row(self, "rocket"))
			if _last.get("rw") is Array:
				col.add_child(ProductionPanels.rocket_capacity(_last["rw"]))
			if _last.get("rk") is Dictionary and ProductionPanels.silo_as_factorio:
				SpacePanels.silo_column(self, _last["rk"], col)
			else:
				if _last.get("rk") is Dictionary:
					col.add_child(SpacePanels.silo(self, _last["rk"]))
				_requests_column(col, "")
		"pad":  # the inventory with its X; then the requests and trash slots beside it
			_body.add_child(ProductionPanels.chest_grid(self, "chest", _bar_button() if _last.has("bar") else null, 0))
			var col := _column()
			_requests_column(col, "")
			if _last.get("pad") is Dictionary and not SpacePanels.pad_circuit_docked(_last):
				col.add_child(SpacePanels.pad_circuit(self, _last["pad"]))
		"hub":  # Bug 4 & 6: full-height inventory left; Logistics / Schedule tabbed right column
			if _last.get("hub") is Dictionary:
				_body.add_child(SpacePanels.provide_box(self, _last["hub"]))
			_body.add_child(ProductionPanels.chest_grid(self, "chest", _bar_button() if _last.has("bar") else null, 0))
			var col := _column()
			var tab_row := HBoxContainer.new()
			tab_row.add_theme_constant_override("separation", 0)
			col.add_child(tab_row)
			var log_pane := VBoxContainer.new()
			log_pane.add_theme_constant_override("separation", Kit.px(8))
			log_pane.size_flags_vertical = Control.SIZE_EXPAND_FILL
			var hub_sec: Array = (_last["hub"].get("sec") as Array).duplicate(true) if _last.get("hub") is Dictionary and _last["hub"].get("sec") is Array else []
			var hub_lc: Dictionary = _last.get("lc") if _last.get("lc") is Dictionary else {}
			var hub_ctx := SpacePanels.build_status_context(_slot_list("chest"), Wire.array(hub_lc.get("del")), Wire.array(hub_lc.get("pick")))
			if _last.get("hub") is Dictionary:
				log_pane.add_child(SpacePanels.hub_request_box(self, _last["hub"]))
			log_pane.add_child(SpacePanels.sections(self, hub_sec, Wire.array(_last["hub"].get("dest")) if _last.get("hub") is Dictionary else [], true, hub_ctx))
			if knows_slots("trash"):
				log_pane.add_child(ProductionPanels.trash_slots(self, LocaleNames.words("gui-logistic.space-trash-slots", "Orbital drop slots")))
			col.add_child(log_pane)
			var sched_pane := VBoxContainer.new()
			sched_pane.add_theme_constant_override("separation", Kit.px(8))
			sched_pane.size_flags_vertical = Control.SIZE_EXPAND_FILL
			if _last.get("hub") is Dictionary:
				sched_pane.add_child(SpacePanels.hub_platform(self, _last["hub"]))
			col.add_child(sched_pane)
			var hub_btns := {}
			var set_hub_tab := func(tname: String) -> void:
				_hub_tab = tname
				log_pane.visible = tname == "Logistics"
				sched_pane.visible = tname == "Schedule"
				for k in hub_btns:
					(hub_btns[k] as Button).set_pressed_no_signal(k == tname)
				_fit_to_window()
			for tname in ["Logistics", "Schedule"]:
				var tb := Button.new()
				tb.text = tname
				tb.name = "Hub" + tname + "Tab"
				tb.theme_type_variation = "FTab"
				tb.toggle_mode = true
				tb.button_pressed = _hub_tab == tname
				tb.focus_mode = Control.FOCUS_NONE
				tb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				tb.custom_minimum_size = Kit.pxv(110, 28)
				tb.add_theme_font_override("font", Kit.font("bold"))
				var tn: String = tname
				tb.pressed.connect(func() -> void: set_hub_tab.call(tn))
				tab_row.add_child(tb)
				hub_btns[tname] = tb
			set_hub_tab.call(_hub_tab)
		"collector":
			if _last.get("col") is Dictionary:
				_body.add_child(SpacePanels.collector(self, _last["col"]))
			_body.add_child(ProductionPanels.chest_grid(self, "output", _bar_button() if _last.has("bar") else null))
		_:
			if ptype in ProductionPanels.DRILL_TYPES:
				_progress_key = "mp"
				_progress = ProductionPanels.drill(self, _body)
			elif ptype in ProductionPanels.BURNER_TYPES:
				ProductionPanels.burner(self, _body)
			elif ptype == "beacon":
				_body.add_child(ProductionPanels.bare_row(self, "modules"))
			elif ptype == "agricultural-tower":
				ProductionPanels.agricultural_tower(self, _body)
			else:
				for role in OTHER_ROLES:
					if inv.has(role) or knows_slots(role):
						var grid := _labelled_grid(ROLE_TITLES[role], role, inv, Kit.COLUMNS)
						if kind in SCROLLED_KINDS and _slot_list(role).size() > Kit.COLUMNS * SCROLL_ROWS:
							grid = _scrolled(grid)
						_body.add_child(grid)
	_add_panels(kind)
	if items_button != null:
		items_button.visible = is_remote_view() and _has_any_requestable_slots()
	if pedia_button != null:
		pedia_button.visible = proto_name != ""
	if not (ptype in ProductionPanels.NO_FLUID_TYPES or kind in ["crafter", "furnace", "lab", "silo"] or LogicWindows.hides_fluids(self)):
		var fluids := _fluid_boxes()
		if fluids != null:
			_body.add_child(fluids)
	if search_field != null and search_field.visible and search_field.text != "":
		_apply_entity_search()


## A chest: its grid with the X, then a logistic chest's filters, or its requests and trash slots.
func _build_chest(_inv: Dictionary) -> void:
	_body.add_child(ProductionPanels.chest_grid(self, "chest", _bar_button() if _last.has("bar") else null))
	if _last.get("inf") is Dictionary:
		_body.add_child(ProductionPanels.line())
		_body.add_child(EditorWindows.infinity_chest(self, _last["inf"]))
	if _last.has("link"):
		_body.add_child(ProductionPanels.line())
		_body.add_child(EditorWindows.linked_chest(self, float(_last["link"])))
	var lg = _last.get("lg")
	if not (lg is Dictionary):
		return
	var mode := str(lg.get("mode", ""))
	if mode == "storage":
		_body.add_child(ProductionPanels.line())
		var cur_item := str(lg.get("filter", ""))
		var raw_q := str(lg.get("filter_q", ""))
		var cur_q := raw_q if raw_q != "" else (str(get_meta("storage_filter_q", "normal")) if cur_item == "" else "normal")
		var set_filter := func(_t: String, item: String) -> void:
			var cmd := {"t": "set_storage_filter", "u": unit, "item": item}
			if item != "" and cur_q != "" and cur_q != "normal":
				cmd["q"] = cur_q
			Bridge.send(cmd)
		var choose := func() -> Control:
			var s := EntityPanels.choose_slot(self, cur_item, ["item"], set_filter, "Anything")
			if cur_item != "" and raw_q != "" and raw_q != "normal":
				s.set_extra({"quality": raw_q})
				s.set_tip(Kit.pretty(cur_item), Slot.extra_lines({"quality": raw_q}) + [["Click: choose · Right click: clear", "", Kit.DISABLED_TEXT]])
			return s
		var quals := SpacePanels._unlocked_qualities(self)
		var q_row: Control = null
		if quals.size() > 1:
			var on_q := func(q: String) -> void:
				set_meta("storage_filter_q", q)
				if cur_item != "":
					Bridge.send({"t": "set_storage_filter", "u": unit, "item": cur_item, "q": q})
				else:
					_rebuild_now()
			q_row = SpacePanels.quality_row(quals, cur_q, on_q)
		_body.add_child(ProductionPanels.storage_filter(self, lg, choose, q_row))
	elif mode == "requester" or mode == "buffer":
		_body.add_child(ProductionPanels.line())
		var lc = _last.get("lc")
		var secs: Control
		if lc is Dictionary:
			var lc_dict: Dictionary = lc
			var status_ctx := SpacePanels.build_status_context(_slot_list("chest"), Wire.array(lc_dict.get("del")), Wire.array(lc_dict.get("pick")))
			secs = SpacePanels.sections(self, (lc_dict.get("sec") as Array).duplicate(true) if lc_dict.get("sec") is Array else [], [], false, status_ctx)
			# The sections' own heading is the chest's "Logistic requests" here.
			var heading := secs.get_child(0)
			secs.remove_child(heading)
			heading.queue_free()
		else:  # an older mod: section 1 only, as min / max requests
			var list: Array = (lg.get("requests") as Array).duplicate(true) if lg.get("requests") is Array else []
			var set_requests := func(l: Array) -> void: Bridge.send({"t": "set_requests", "u": unit, "l": l})
			secs = EntityPanels.request_grid(self, list, set_requests)
		_body.add_child(ProductionPanels.chest_requests(self, lg, lc if lc is Dictionary else {}, secs))
		if int(_last.get("gh", 0)) != 1 and (knows_slots("trash") or (_last.get("inv", {}) as Dictionary).has("trash")):
			_body.add_child(ProductionPanels.trash_slots(self))
	elif mode == "passive-provider" or mode == "active-provider":
		_body.add_child(ProductionPanels.line())
		_body.add_child(ProductionPanels.network_heading("Logistic network", lg.get("net") is Dictionary))


## Another column of the window, right of the first (a shallow frame like it), for the silo's,
## landing pad's and hub's windows. Returned empty; they go when the window is rebuilt.
func _column() -> VBoxContainer:
	var shallow := Kit.panel("FShallowFrame")
	shallow.size_flags_vertical = Control.SIZE_EXPAND_FILL
	shallow.custom_minimum_size.x = Kit.px(Kit.SLOT * Kit.COLUMNS + 24)
	shallow.set_meta("extra_column", true)
	var pad := MarginContainer.new()
	for side in ["left", "right", "bottom"]:
		pad.add_theme_constant_override("margin_" + side, Kit.px(12))
	pad.add_theme_constant_override("margin_top", Kit.px(8))
	shallow.add_child(pad)
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", Kit.px(8))
	pad.add_child(col)
	_columns.add_child(shallow)
	return col


## A labelled grid whose slots scroll after SCROLL_ROWS rows (the heading stays).
func _scrolled(labelled: Control) -> Control:
	var frame: Control = labelled.get_child(1)
	labelled.remove_child(frame)
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.focus_mode = Control.FOCUS_NONE
	scroll.custom_minimum_size = Vector2(0, Kit.px(Kit.SLOT * SCROLL_ROWS + 8))
	scroll.add_child(frame)
	labelled.add_child(scroll)
	return labelled


## What the kinds logic_windows.gd doesn't draw add, then logistics. The circuit and logistic
## connection and the network's signals are in the docked circuit window (circuit_window.gd).
func _add_panels(kind: String) -> void:
	if _last.get("eff") is Dictionary:
		_body.add_child(SpacePanels.effects(_last["eff"]))
	if _last.get("lg") is Dictionary and kind != "container" and kind != "roboport" and kind != "vehicle":
		_body.add_child(EntityPanels.logistics(self, _last["lg"]))


## A landing pad's or silo's "Trash unrequested" header with the network dot, its request sections
## (`gui.lc`, else the pad's own `sec`) and its trash slots.
func _requests_column(col: VBoxContainer, heading: String) -> void:
	var lc: Dictionary = _last.get("lc") if _last.get("lc") is Dictionary else {}
	var secs: Array = []
	if lc.get("sec") is Array:
		secs = (lc["sec"] as Array).duplicate(true)
	elif _last.get("pad") is Dictionary and _last["pad"].get("sec") is Array:
		secs = (_last["pad"]["sec"] as Array).duplicate(true)
	var in_net := int(lc.get("in_net", 0)) == 1 or (_last.get("lg") is Dictionary and (_last["lg"] as Dictionary).get("net") is Dictionary)
	col.add_child(ProductionPanels.network_heading(heading if heading != "" else LocaleNames.words("gui-logistic.title-requests", "Logistic requests"), in_net))
	var tu := func(on: bool) -> void: Bridge.send({"t": "set_chest_logistics", "u": unit, "tu": 1 if on else 0})
	var head := HBoxContainer.new()
	var box := MenuKit.checkbox(LocaleNames.words("trash-not-requested-items", "Trash unrequested"), int(lc.get("tu", 0)) == 1)
	box.toggled.connect(tu)
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	head.add_child(box)
	col.add_child(head)
	var inv_role := "rocket" if str(_last.get("kind", "")) == "silo" else "chest"
	var status_ctx := SpacePanels.build_status_context(_slot_list(inv_role), Wire.array(lc.get("del")), Wire.array(lc.get("pick")))
	var sections := SpacePanels.sections(self, secs, [], false, status_ctx)
	var title := sections.get_child(0)  # its own "Requests" heading: the column has its header
	sections.remove_child(title)
	title.queue_free()
	col.add_child(sections)
	if knows_slots("trash") or (_last.get("inv", {}) as Dictionary).has("trash"):
		col.add_child(ProductionPanels.trash_slots(self))


## Factorio's red X inside a chest's grid, at the limit: click it, then a slot, to move the limit
## there; right click: no limit.
func _bar_button() -> Slot:
	var b := Slot.new()
	b.name = "LimitButton"
	b.theme_type_variation = "FRedSlotButton"
	b.empty_icon = GuiAssets.core_sprite("icons/close.png")
	b.toggle_mode = true
	b.button_pressed = _setting_bar
	var bar := int(_last.get("bar", 0))
	var size := _slot_list(_bar_role()).size()
	b.set_tip("Limit", [["Limited to %d slots" % bar if bar < size else "No limit"],
		["Click, then click a slot: machines use only the slots before it", "", Kit.DISABLED_TEXT],
		["Right click: no limit", "", Kit.DISABLED_TEXT]])
	var on_click := func(button_index: int, _shift: bool) -> void:
		var cur_size := _slot_list(_bar_role()).size()
		var cur_bar := int(_last.get("bar", cur_size))
		if button_index == MOUSE_BUTTON_RIGHT:
			_setting_bar = false
			_bar_hover = 0
			if model != null:
				model.set_bar(unit, cur_size)
			_last["bar"] = cur_size
			_rebuild_now()
		elif button_index == MOUSE_BUTTON_LEFT:
			if _setting_bar:
				_setting_bar = false
				_bar_hover = 0
				if cur_bar < cur_size:
					if model != null:
						model.set_bar(unit, cur_size)
					_last["bar"] = cur_size
			else:
				if cur_bar < cur_size:
					if model != null:
						model.set_bar(unit, cur_size)
					_last["bar"] = cur_size
				_setting_bar = true
				_bar_hover = 0
			_rebuild_now()
	b.clicked.connect(on_click)
	b.mouse_entered.connect(func() -> void: set_bar_hover(0))
	b.mouse_exited.connect(func() -> void: set_bar_hover(0))
	return b


## Cancels chest limit-bar selection without changing the limit.
func cancel_bar_setting() -> bool:
	if not _setting_bar:
		return false
	_setting_bar = false
	_bar_hover = 0
	_refresh_bar_preview()
	_rebuild_now()
	return true


## Updates the live red-slot preview while setting the chest limit bar.
func set_bar_hover(index: int) -> void:
	var next := index if _setting_bar else 0
	if _bar_hover == next:
		return
	_bar_hover = next
	_refresh_bar_preview()


func _refresh_bar_preview() -> void:
	var size := _slot_list(_bar_role()).size()
	var bar := int(_last.get("bar", size))
	var preview := _setting_bar and _bar_hover > 0
	for s in _bar_slots:
		if not is_instance_valid(s):
			continue
		var want: bool = (s.slot_index >= _bar_hover) if preview else (_last.has("bar") and s.slot_index > bar)
		if s.blocked != want:
			s.blocked = want
			s.queue_redraw()


func _gui_input(event: InputEvent) -> void:
	var mb := event as InputEventMouseButton
	if _setting_bar and mb != null and mb.pressed and mb.button_index == MOUSE_BUTTON_RIGHT:
		cancel_bar_setting()
		accept_event()


func _unhandled_key_input(event: InputEvent) -> void:
	var key := event as InputEventKey
	if visible and _setting_bar and key != null and key.pressed and key.physical_keycode == KEY_ESCAPE:
		cancel_bar_setting()
		get_viewport().set_input_as_handled()


## The inventory with the limit bar: a chest's, a cargo wagon's, or an asteroid collector's output.
func _bar_role() -> String:
	if str(_last.get("kind", "")) == "collector":
		return "output"
	return "cargo" if knows_slots("cargo") or (_last.get("inv") is Dictionary and _last["inv"].has("cargo")) else "chest"


## Factorio's entity status: the dot and the status.
func _status_row(kind: String, recipe: String) -> Control:
	var status := str(_last.get("status", ""))
	if status == "" and kind == "crafter":
		status = "working" if recipe != "" else "no_recipe"
	if status == "" and kind == "container" and proto_type() != "character-corpse":
		status = "normal"  # a chest has no status; Factorio says "Normal"
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", Kit.px(4))
	if status != "":
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", Kit.px(6))
		var dot_tex := GuiAssets.status_dot(status_color(status))
		if dot_tex != null:
			var dot := TextureRect.new()
			dot.texture = dot_tex
			dot.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			dot.custom_minimum_size = Kit.pxv(16, 16)
			dot.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			dot.texture_filter = Kit.ICON_FILTER
			row.add_child(dot)
		else:
			var flat := ColorRect.new()
			flat.custom_minimum_size = Kit.pxv(10, 10)
			flat.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			flat.color = {"green": Color(0.2, 0.85, 0.2), "red": Color(0.9, 0.2, 0.2)}.get(status_color(status), Color(0.95, 0.75, 0.1))
			row.add_child(flat)
		row.add_child(Kit.label(status_text(status)))
		box.add_child(row)
	# Factorio's production windows have no energy bar or temperature line here: the temperature is
	# production_panels.gd's red bar, a lab's research its research box.
	return box


## The machine's fluid boxes (`gui.fb`), like Factorio's fluid box widgets: the fluid's icon and a
## bar in its colour with the amount, per box. Null when it has none.
func _fluid_boxes() -> Control:
	var fb = _last.get("fb")
	if not (fb is Array) or (fb as Array).is_empty():
		return null
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", Kit.px(4))
	box.add_child(Kit.label("Fluids", "FHeading"))
	for entry in fb:
		if not (entry is Array) or entry.size() < 3:
			continue
		var fluid := str(entry[0])
		var amount := float(entry[1])
		var capacity := maxf(1.0, float(entry[2]))
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", Kit.px(8))
		var s := Slot.new()
		s.mouse_filter = Control.MOUSE_FILTER_PASS
		if fluid != "":
			s.set_stack(fluid, -1)
		var lines: Array = [["%s / %s" % [_amount_text(amount), _amount_text(capacity)]]]
		if entry.size() > 3 and fluid != "":
			lines.append(["Temperature: %d °C" % int(entry[3])])
		s.set_tip(Kit.pretty(fluid) if fluid != "" else "Empty fluid box", lines)
		row.add_child(s)
		var bar := Kit.progress_bar(_fluid_color(fluid))
		bar.max_value = capacity
		bar.value = amount
		bar.custom_minimum_size = Kit.pxv(200, 12)
		bar.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		row.add_child(bar)
		var label := Kit.label(("%s / %s" % [_amount_text(amount), _amount_text(capacity)]) if fluid != "" else "Empty")
		label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		row.add_child(label)
		box.add_child(row)
	return box


func _fluid_color(fluid: String) -> Color:
	if protos != null and protos.fluid_colors.has(fluid):
		var c: Color = protos.fluid_colors[fluid]
		return c.lightened(0.15)
	return Color(0.3, 0.55, 0.9)


static func _amount_text(v: float) -> String:
	if v >= 1000.0:
		return ("%.1fk" % (v / 1000.0)).replace(".0k", "k")
	return str(roundi(v))


## A click in the chooser leaves its search box: with that focused, the screen isn't rebuilt (_editing), and the
## chooser stayed up after a recipe was picked.
func _leave_search() -> void:
	var box := find_child("ChooserSearch", true, false) as LineEdit
	if box != null:
		box.release_focus()


## The surface's properties changed: which recipes an open chooser fades.
func refresh_chooser() -> void:
	if visible and choosing_recipe():
		_rebuild_now()


func _rebuild_now() -> void:
	_sig = ""
	if not _last.is_empty():
		var heard := _last_msec  # a local rebuild isn't word from the mod (STALE_MSEC)
		handle(_last)
		_last_msec = heard


func _labelled_grid(title: String, role: String, inv: Dictionary, columns: int) -> Control:
	var box := VBoxContainer.new()
	box.add_child(Kit.label(title, "FHeading"))
	box.add_child(_grid_frame(role, inv, columns))
	return box


## The slots of one inventory: [{"item", "count"} or {}] from `gui.slots`, or the totals from `inv`.
func _slot_list(role: String) -> Array:
	if role == "hand":
		var ins = _last.get("ins")
		if ins is Dictionary:
			var h = ins.get("h")
			if h is Array and h.size() >= 2 and str(h[0]) != "" and int(h[1]) > 0:
				return [{"item": str(h[0]), "count": int(h[1])}]
		return [{}]
	if role == "belt_1" or role == "belt_2":
		var bl = _last.get("bl")
		var lane_idx := 0 if role == "belt_1" else 1
		var lane_out: Array = []
		if bl is Array and lane_idx < (bl as Array).size() and (bl as Array)[lane_idx] is Array:
			for entry in (bl as Array)[lane_idx]:
				if entry is Dictionary and str(entry.get("name", "")) != "" and int(entry.get("count", 0)) > 0:
					var d := {"item": str(entry["name"]), "count": int(entry["count"])}
					if entry.has("quality"):
						d["quality"] = str(entry["quality"])
					lane_out.append(d)
				elif entry is Array and (entry as Array).size() >= 2 and str(entry[0]) != "" and int(entry[1]) > 0:
					var d := {"item": str(entry[0]), "count": int(entry[1])}
					if (entry as Array).size() >= 3:
						d["quality"] = str(entry[2])
					lane_out.append(d)
		return lane_out
	var out: Array = []
	if knows_slots(role):
		for entry in _last["slots"][role]:
			if entry is Array and entry.size() >= 2 and str(entry[0]) != "" and int(entry[1]) > 0:
				var d := {"item": str(entry[0]), "count": int(entry[1])}
				if entry.size() >= 3:
					d["quality"] = str(entry[2])
				if entry.size() >= 4:
					d["freshness"] = int(entry[3]) / 1000.0
				out.append(d)
			else:
				out.append({})
		return out
	var inv = _last.get("inv")
	if inv is Dictionary and inv.get(role) is Array:
		for entry in inv[role]:
			if entry is Array and entry.size() >= 2:
				out.append({"item": str(entry[0]), "count": int(entry[1])})
	return out


## A deep frame holding one inventory as slots: every slot when the mod sends them, else its
## stacks padded with empty slots to the end of the row.
func _grid_frame(role: String, _inv: Dictionary, columns: int) -> Control:
	var frame := Kit.panel("FDeepFrame")
	frame.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	var stacks := _slot_list(role)
	var exact := knows_slots(role)
	var cols := mini(columns, maxi(1, stacks.size())) if exact or columns < Kit.COLUMNS else columns
	var grid := Kit.slot_grid(cols)
	frame.add_child(grid)
	for i in stacks.size():
		grid.add_child(_stack_slot(role, i + 1 if exact else 0, stacks[i]))
	var cells := stacks.size()
	var target := cells
	if not exact:
		target = maxi(1, ceili(cells / float(cols)) * cols)
	while cells < target:
		grid.add_child(_stack_slot(role, 0, {}))
		cells += 1
	if exact and role == "trunk":
		while cells == 0 or cells % cols != 0:
			grid.add_child(ProductionPanels.faint_cell())
			cells += 1
	return frame


## The inventories whose slots Factorio filters: a cargo wagon's cargo, a car's, tank's or spidertron's trunk.
const FILTERED_ROLES := {"cargo": true, "trunk": true}


## The open wagon's or trunk's filter on slot `index` ("" none): `wfl` is [[slot, item], ...].
func slot_filter(index: int) -> String:
	var list = _last.get("wfl")
	if list is Array:
		for f in list:
			if f is Array and f.size() >= 2 and int(f[0]) == index:
				return str(f[1])
	return ""


func _stack_slot(role: String, index: int, stack: Dictionary) -> Slot:
	var s := Slot.new()
	s.slot_role = role if index > 0 else ""
	s.slot_index = index
	s.set_extra(stack)
	var bar_slot := role == _bar_role() and index > 0 and _last.has("bar")
	if bar_slot:
		if _setting_bar and _bar_hover > 0:
			s.blocked = index >= _bar_hover
		elif index > int(_last["bar"]):
			s.blocked = true
		_bar_slots.append(s)
		var on_enter := func() -> void:
			if _setting_bar:
				set_bar_hover(index)
		var on_exit := func() -> void:
			if _setting_bar and _bar_hover == index:
				set_bar_hover(0)
		s.mouse_entered.connect(on_enter)
		s.mouse_exited.connect(on_exit)
	if FILTERED_ROLES.has(role) and index > 0:
		s.filter_item = slot_filter(index)
		s.set_filtered(s.filter_item != "")
	if stack.is_empty():
		var req := slot_insert_request(role, index) if index > 0 else {}
		if not req.is_empty():
			s.set_ghost_request(str(req["item"]), int(req["count"]), str(req.get("quality", "normal")))
			s.set_tip(Kit.pretty(str(req["item"])), [["Requested: %d (robots bring it)" % int(req["count"])],
				["Right click: cancel the request", "", Kit.DISABLED_TEXT]])
		elif role == "fuel":
			s.empty_icon = GuiAssets.core_sprite("icons/mip/empty-fuel-slot.png")
		elif role == "modules":
			s.empty_icon = GuiAssets.core_sprite("icons/mip/empty-module-slot.png")
	else:
		var item: String = stack["item"]
		var count: int = stack["count"]
		s.set_stack(item, count)
		s.set_removing(index > 0 and slot_removal_request(role, index))
		s.set_hand(hand_slot.size() >= 2 and hand_slot[0] == role and int(hand_slot[1]) == index and index > 0, Slot.hand_left_of(hand_slot, stack))
		s.set_tip(Kit.pretty(item), Slot.extra_lines(stack) + [["%d in the %s" % [count, str(ROLE_TITLES.get(role, role)).to_lower()]],
			["Click: pick up · Right click: half", "", Kit.DISABLED_TEXT],
			["Shift click: into your inventory", "", Kit.DISABLED_TEXT]])
	var on_click := func(button_index: int, shift: bool) -> void:
		if _setting_bar and button_index == MOUSE_BUTTON_RIGHT:
			cancel_bar_setting()
			return
		if bar_slot and _setting_bar and button_index == MOUSE_BUTTON_LEFT:
			_setting_bar = false
			_bar_hover = 0
			_last["bar"] = index - 1
			if model != null:
				model.set_bar(unit, index - 1)
			_rebuild_now()
			return
		slot_clicked.emit(role, index, s.item, s.count, button_index, shift, s.ctrl)
	s.clicked.connect(on_click)
	return s
## Factorio's recipe chooser (production_panels.gd): picking a recipe sets it with the chosen
## ingredient quality and goes back to the machine; the tick does too.
func _recipe_picker(current: String) -> Control:
	var on_group := func(g: String) -> void:
		_pick_group = g
		_leave_search()
		_rebuild_now()
	var pick := func(name: String) -> void:
		_picking = false
		var cmd := {"t": "set_recipe", "u": unit, "recipe": name}
		if _pick_quality != "normal":
			cmd["q"] = _pick_quality
		if model != null and model.has_method("invalidate_hover_info"):
			model.invalidate_hover_info(unit)
		Bridge.send(cmd)
		_leave_search()
		_rebuild_now()
	var on_quality := func(q: String) -> void:
		_pick_quality = q
		_leave_search()
		_rebuild_now()
	var done := func() -> void:
		_picking = false
		_leave_search()
		_rebuild_now()
	return ProductionPanels.recipe_chooser(self, _recipes, _recipe_groups, current, _pick_group, on_group, pick,
		_pick_quality, on_quality, done)
