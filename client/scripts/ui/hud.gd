extends CanvasLayer
## On-screen info around the Factorio-style UI (scripts/ui/factorio/): the connection and debug
## line (F4), help, messages from the server, the mining progress and the character's health
## over the quickbar, and what the character is driving. All text is Factorio's font, white with
## a dark border like Factorio's in-game text.
##
## Over the health bar, as in Factorio, the armour's shield (purple) while not full; the armour's
## battery charge updates the vertical bar beside the bottom-left armour slot (`--power-bar=middle`
## restores the old bar above the quickbar). Taking damage flashes the screen's edges red, and low
## health tints it red (damage_overlay.gd).

const MachineScreen := preload("res://scripts/ui/factorio/machine_screen.gd")
const FactorioUi := preload("res://scripts/ui/factorio/factorio_ui.gd")
const Kit := preload("res://scripts/ui/factorio/kit.gd")
const LocaleNames := preload("res://scripts/world/locale_names.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const Switches := preload("res://scripts/switches.gd")
const DamageOverlay := preload("res://scripts/ui/damage_overlay.gd")
const NightVisionOverlay := preload("res://scripts/ui/night_vision_overlay.gd")
const Controls := preload("res://scripts/player/controls.gd")
const ControlsInfo := preload("res://scripts/menu/controls_info.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

static var _nat_inst: RefCounted = null


static func _nat() -> RefCounted:
	if _nat_inst == null:
		NativeLibrary.ensure()
		if ClassDB.class_exists(&"FactorioUiNative"):
			_nat_inst = ClassDB.instantiate(&"FactorioUiNative")
	return _nat_inst

## Short names for keys in the help (OS.get_keycode_string's are long).
const KEY_SHORT := {"QuoteLeft": "`", "Comma": ",", "Period": ".", "Slash": "/", "PageUp": "PgUp", "PageDown": "PgDn",
	"Equal": "=", "Minus": "-", "BracketLeft": "[", "BracketRight": "]", "Semicolon": ";", "Apostrophe": "'",
	"BackSlash": "\\", "Backslash": "\\", "Escape": "Esc", "Kp Add": "Numpad +", "Kp Subtract": "Numpad -",
	"Kp Multiply": "Numpad *", "Kp Divide": "Numpad /", "Kp Enter": "Numpad Enter"}
## Factorio's health bar goes from green through yellow to red.
const HEALTH_COLORS := [Color(0.9, 0.1, 0.1), Color(1.0, 0.85, 0.1), Color(0.1, 0.9, 0.1)]
## style.lua's shield_progressbar colour, and the batteries' charge.
const SHIELD_COLOR := Color(0.8, 0.2, 0.8)
const ENERGY_COLOR := Color(0.95, 0.8, 0.15)

var status := Label.new()
var cursor_label := Label.new()
var help := RichTextLabel.new()
var _help_queued := false
var mining_bar: ProgressBar = null
var health_bar: ProgressBar = null
var shield_bar: ProgressBar = null
var energy_bar: ProgressBar = null
var damage := DamageOverlay.new()
## The green edge of night vision (main.gd sets its level with set_night_vision).
var night_edge := NightVisionOverlay.new()
## [[gun, ammo, magazines], ...] per gun slot ("" when empty), and the selected slot (1-based).
var guns: Array = []
var selected_gun := 1
var screen := MachineScreen.new()

var _messages := VBoxContainer.new()
## Factorio's short refusals are flying text where the pointer is (its published
## create_local_flying_text with create_at_cursor); in first person the crosshair is that place. It
## stands there a moment, then rises and fades. There is only ever one: a repeat moves it back to the
## pointer (a held command is refused again every 0.15 s), another refusal takes its place.
## Settings → Interface "Refusals at the pointer" off: at the top with the other messages, as before.
const REFUSAL_HOLD := 0.25  # longer than the resend, so a held refusal stands still
const REFUSAL_RISE_TIME := 1.75
const REFUSAL_RISE := 40.0
const REFUSAL_GAP := 16.0  # above the pointer, clear of the crosshair's dot
## Where a refusal is written, in the viewport (camera_rig.gd pointer_position); the mouse without one.
var pointer := Callable()
var _refusal: Label
var _refusal_tween: Tween
var _health_color := -1.0
## The Factorio-style inventory, crafting, machine screens and quickbar (scripts/ui/factorio/).
var ui := FactorioUi.new()


func _ready() -> void:
	var root := Control.new()
	root.set_anchors_preset(Control.PRESET_FULL_RECT)
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.theme = Kit.theme()  # themes don't pass through the CanvasLayer from the window
	root.texture_filter = Kit.FILTER
	add_child(root)
	# Under everything else: the red of damage and low health over the world.
	root.add_child(night_edge)
	root.add_child(damage)

	status.position = Kit.pxv(12, 8)
	status.theme_type_variation = "FSmallLabel"
	root.add_child(status)

	# Messages appear top centre, like Factorio's flying "Out of reach" / "Inventory full" text.
	_messages.anchor_left = 0.5
	_messages.anchor_right = 0.5
	_messages.offset_left = -Kit.px(400)
	_messages.offset_right = Kit.px(400)
	_messages.offset_top = Kit.px(48)
	_messages.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(_messages)

	# Factorio has no help text: a panel in the free space on the left in Factorio's tooltip frame,
	# headings in its caption colour and keys in the blue its hints use. factorio_ui.gd's layout
	# places it, smaller when the window is crowded, and scrolled by the mouse wheel over it when
	# even that doesn't fit. The mouse passes through it to the world (its scroll bar excepted).
	help.bbcode_enabled = true
	help.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	help.fit_content = false
	help.scroll_active = false
	help.add_theme_stylebox_override("normal", Kit.style("tooltip"))
	help.add_theme_color_override("default_color", Kit.WHITE)
	for weight in ["normal", "bold"]:
		var f := Kit.font("regular" if weight == "normal" else "bold")
		if f != null:
			help.add_theme_font_override("%s_font" % weight, f)
		help.add_theme_font_size_override("%s_font_size" % weight, Kit.px(13))
	help.mouse_filter = Control.MOUSE_FILTER_IGNORE
	refresh_help()
	Settings.listen(_on_setting)
	root.add_child(help)

	ui.screen = screen
	ui.status_label = status
	ui.help_label = help
	ui.cursor_label = cursor_label
	root.add_child(ui)
	root.move_child(_messages, -1)  # over the map view and windows ("Can't put a tag there")

	# Above the quickbar: mining progress (orange), then the character's health when hurt.
	mining_bar = Kit.progress_bar(Kit.BAR_ORANGE)
	mining_bar.custom_minimum_size.y = Kit.px(8)
	mining_bar.visible = false
	ui.quickbar.add_bar(mining_bar)
	# The armour's shield (shield_progressbar's purple) over the health bar; `energy_bar` stays
	# hidden unless `--power-bar=middle` restores the old middle yellow bar.
	energy_bar = Kit.progress_bar(ENERGY_COLOR)
	energy_bar.custom_minimum_size.y = Kit.px(8)
	energy_bar.visible = false
	energy_bar.mouse_filter = Control.MOUSE_FILTER_PASS
	ui.quickbar.add_bar(energy_bar)
	shield_bar = Kit.progress_bar(SHIELD_COLOR)
	shield_bar.custom_minimum_size.y = Kit.px(8)
	shield_bar.visible = false
	shield_bar.mouse_filter = Control.MOUSE_FILTER_PASS
	ui.quickbar.add_bar(shield_bar)
	var on_grid := func(kind: String) -> void:
		if kind == "char":
			_show_energy()
	ui.model.equipment_changed.connect(on_grid)
	health_bar = Kit.progress_bar(HEALTH_COLORS[2])
	health_bar.custom_minimum_size.y = Kit.px(8)
	health_bar.max_value = 250
	health_bar.value = 250
	health_bar.visible = false
	health_bar.mouse_filter = Control.MOUSE_FILTER_PASS
	ui.quickbar.add_bar(health_bar)

	# Driving: speed and the way out, bottom left above the weapon slots (factorio_ui.gd places it).
	cursor_label.theme_type_variation = "FSmallLabel"
	cursor_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(cursor_label)


func _exit_tree() -> void:
	Settings.unlisten(_on_setting)


func _on_setting(section: String, key: String) -> void:
	# Rebound in Settings → Controls, an add-on's controls added or taken away, or Factorio's own
	# keys or Zenith 0.2.2's switched on or off (read after this). An add-on adds its controls one by one: once for all.
	if section == "controls" or (section == "factorio" and key in ["use_factorio_keys", Controls.OLD_KEYS_SETTING]) \
			or (section == "interface" and key == "quality_wheel"):
		if not _help_queued:
			_help_queued = true
			refresh_help.call_deferred()


## The help with the keys bound now; factorio_ui.gd fits it to its room again (`full_bbcode`, or
## `scroll_bbcode` when it has to scroll). `full_text` is the same without the colours.
func refresh_help() -> void:
	_help_queued = false
	var sections := help_sections()
	var fmt: Dictionary = _nat().hud_format_help(sections, _action_keys(sections),
		Kit.KEY_TEXT.to_html(false), Kit.CAPTION.to_html(false))
	var bbcode := str(fmt["full_bbcode"])
	if str(help.get_meta("full_bbcode", "")) == bbcode:
		return  # as fitted already (the fit may show the scrolling one)
	help.set_meta("full_text", str(fmt["text"]))
	help.set_meta("full_bbcode", bbcode)
	help.set_meta("scroll_bbcode", str(fmt["scroll_bbcode"]))
	help.text = bbcode


## What the help shows: [[heading, [item, ...]], ...]. An item is {a: its actions, w: what it does}, its
## keys the ones bound to them now (Settings → Controls, or Factorio's own keys) and left out when
## none of them has one; {k: fixed keys, w: ...} for the mouse and keys that can't be rebound.
## `r` shows the actions' keys as a range (1-0), `j` joins them otherwise (" / " by default), `all`
## takes each action's alternative key too (the first only otherwise).
## Add-ons' controls come last, under each add-on loaded now (api.keys, ControlsInfo.extra).
static func help_sections() -> Array:
	var quickbar: Array = range(1, 11).map(func(i: int) -> String: return "quickbar_%d" % i)
	var pages: Array = range(1, 11).map(func(i: int) -> String: return "quickbar_page_%d" % i)
	var second: Array = range(1, 11).map(func(i: int) -> String: return "quickbar_secondary_%d" % i)
	var out: Array = [
		["", [
			{"a": ["toggle_help"], "w": "hide help"},
			{"k": "Keys", "w": "Settings → Controls"}]],
		["Moving and camera", [
			{"a": ["move_up", "move_left", "move_down", "move_right"], "j": "", "w": "walk, or drive"},
			{"a": ["enter_vehicle"], "w": "get in or out (beside a silo: its rocket)"},
			{"a": ["connect_train", "disconnect_train"], "w": "couple, uncouple the train you drive or point at"},
			{"k": "Wheel", "w": "zoom"},
			{"k": "Middle mouse drag", "w": "turn and tilt"},
			{"a": ["camera_left", "camera_right"], "w": "turn"},
			{"a": ["camera_tilt_up", "camera_tilt_down"], "w": "tilt"},
			{"a": ["first_person"], "w": "first person"},
			{"a": ["factorio_view"], "w": "orthographic, from Factorio's angle"}]],
		["Fighting", [
			{"a": ["shoot_enemies"], "w": "shoot nearby enemies"},
			{"a": ["shoot_cursor"], "w": "shoot at the cursor"},
			{"a": ["next_gun"], "w": "next weapon"}]],
		["Building and mining", [
			{"k": "Left mouse", "w": "build, or open what's under it"},
			{"k": "Right mouse", "w": "mine"},
			{"k": "Shift+left", "w": "ghost"},
			{"k": "Ctrl+Shift+left", "w": "super-forced"},
			{"a": ["rotate", "reverse_rotate"], "w": "rotate"},
			{"a": ["flip_horizontal", "flip_vertical"], "w": "flip"},
			{"a": ["pipette", "clear_cursor"], "w": "pipette, or put away what you hold"},
			{"a": ["drop_item"], "w": "drop one"},
			{"a": ["pick_up"], "w": "pick up from the ground and belts"},
			{"k": "Shift+right / Shift+left", "w": "copy / paste settings"},
			{"k": "Ctrl+left / right", "w": "fast transfer / half"},
			{"k": "%s+wheel" % Settings.quality_wheel().capitalize(), "w": "quality"},
			{"a": ["cycle_quality_up", "cycle_quality_down"], "w": "quality"},
			{"a": ["larger_tile_area", "smaller_tile_area"], "w": "tile area"}]],
		["Blueprints, planners and wires", [
			{"a": ["copy", "cut", "paste"], "w": "copy, cut, paste"},
			{"a": ["undo", "redo"], "w": "undo, redo"},
			{"a": ["give_blueprint"], "w": "blueprint"},
			{"a": ["give_blueprint_book"], "w": "blueprint book"},
			{"a": ["blueprint_library"], "w": "blueprint library"},
			{"k": "Shift+wheel", "w": "book page (pasting: the copies before)"},
			{"a": ["cycle_blueprint_forwards", "cycle_blueprint_backwards"], "w": "book page"},
			{"a": ["cycle_clipboard_forwards", "cycle_clipboard_backwards"], "w": "next, previous clipboard"},
			{"a": ["move_blueprint_entities_up", "move_blueprint_entities_left", "move_blueprint_entities_down",
				"move_blueprint_entities_right"], "w": "a held blueprint's entities a tile (absolute snapping)"},
			{"a": ["move_blueprint_absolute_grid_up", "move_blueprint_absolute_grid_left", "move_blueprint_absolute_grid_down",
				"move_blueprint_absolute_grid_right"], "w": "its absolute grid a tile"},
			{"a": ["toggle_blueprint_snap_to_grid"], "w": "its snap to grid on or off"},
			{"a": ["give_deconstruction_planner"], "w": "deconstruction planner"},
			{"a": ["give_upgrade_planner"], "w": "upgrade planner"},
			{"k": "Shift+drag", "w": "cancel marks"},
			{"a": ["give_red_wire", "give_green_wire", "give_copper_wire"], "w": "red, green, copper wire"},
			{"a": ["give_artillery_remote", "give_discharge_remote", "give_spidertron_remote"],
				"w": "artillery, discharge, spidertron remote"},
			{"a": ["toggle_rail_layer"], "w": "rail layer (rails in hand)"}]],
		["Inventory and crafting", [
			{"a": ["open_screen"], "w": "inventory, or close windows"},
			{"a": ["focus_search"], "w": "search"},
			{"a": quickbar, "r": true, "w": "quickbar (again: put it back)"},
			{"a": pages, "r": true, "w": "quickbar page"},
			{"a": ["rotate_quickbars"], "w": "swap the quickbars"},
			{"a": ["next_quickbar", "previous_quickbar"], "w": "next, previous quickbar"},
			{"a": second, "r": true, "w": "the second quickbar"},
			{"k": "Click a recipe", "w": "craft 1 (right: 5, Shift: all)"},
			{"k": "Shift / Ctrl+click a stack", "w": "move it / all of the kind"},
			{"k": "Middle click a slot", "w": "filter"},
			{"a": ["toggle_personal_logistics", "toggle_personal_roboport", "toggle_equipment_movement_bonus"],
				"w": "logistic requests, roboport, exoskeletons on or off"}]],
		["Windows", [
			{"a": ["open_technology"], "w": "technologies"},
			{"a": ["toggle_map"], "w": "map"},
			{"a": ["production_statistics", "kill_statistics"], "w": "production, kill statistics"},
			{"a": ["logistic_networks"], "w": "logistic networks"},
			{"a": ["toggle_trains"], "w": "trains"},
			{"a": ["toggle_factoriopedia"], "w": "Factoriopedia"},
			{"a": ["open_logistics", "open_character_info", "open_crafting"], "w": "your logistics, character, crafting"},
			{"k": "Alt+click", "w": "its page"},
			{"a": ["toggle_console"], "all": true, "j": " or ", "w": "chat and console"},
			{"a": ["toggle_players"], "w": "players"},
			{"a": ["alt_mode"], "w": "Alt-mode"},
			{"a": ["activate_tooltip"], "w": "the tooltip at once"},
			{"k": "Shift+wheel", "w": "scroll the entity info (too long for its room)"},
			{"k": "Esc", "w": "close, or the game menu"},
			{"a": ["increase_ui_scale", "decrease_ui_scale", "reset_ui_scale"], "w": "UI scale"}]],
		["Map and remote view", [
			{"a": ["move_up", "move_left", "move_down", "move_right"], "j": "", "w": "move (or drag; Shift: faster)"},
			{"k": "Wheel", "w": "zoom; in past the closest: the 3D remote view there, out again: the map"},
			{"k": "Right click", "w": "remove a ghost, or a tag"},
			{"k": "Double click", "w": "tag"},
			{"k": "Drag a tag", "w": "move it"},
			{"a": ["focus_search"], "w": "search the map"},
			{"a": ["next_surface", "previous_surface"], "w": "next, previous surface"},
			{"a": ["browse_back", "browse_forward"], "w": "back, forward"},
			{"k": "Esc", "w": "close the map, or end the remote view"}]],
		["Zenith's own", [
			{"a": ["show_factorio"], "w": "the same game in Factorio"},
			{"a": ["debug_line"], "w": "status line"}]],
	]
	if Settings.dev_tools():
		(out[-1][1] as Array).append({"a": ["debug_menu"], "w": "debug menu (testing tools, dev builds)"})
	for addon in _addon_sections():
		out.append(addon)
	return out


## Each add-on loaded now with its controls (api.keys): its own keys, then those that work only
## while it has the camera (they may be Zenith's own keys, WASD to fly).
static func _addon_sections() -> Array:
	var names: Array = []
	var own := {}
	var camera := {}
	for action in ControlsInfo.extra:
		var name := str(ControlsInfo.extra[action][0])
		if not names.has(name):
			names.append(name)
			own[name] = []
			camera[name] = []
		var item := {"a": [action], "w": _short_label(str(ControlsInfo.extra[action][1]))}
		(camera[name] if str(Settings.contexts.get(action, "global")).ends_with(":camera") else own[name]).append(item)
	var out: Array = []
	for name in names:
		var items: Array = own[name]
		if not (camera[name] as Array).is_empty():
			items.append({"k": "With its camera", "w": ""})
			items.append_array(camera[name])
		out.append(["%s (add-on)" % name, items])
	return out


## An add-on's label for Settings → Controls without its explanation in brackets, lower case after
## the key as the rest of the help ("Free camera on/off (also ends any shot)": "free camera on/off").
static func _short_label(label: String) -> String:
	return _nat().hud_short_label(label)


static func _action_keys(sections: Array) -> Dictionary:
	var out := {}
	for section in sections:
		for item: Dictionary in section[1]:
			for a in item.get("a", []):
				var act := str(a)
				if not out.has(act):
					out[act] = Controls.keys_text(act)
	return out


## Every action the help names (the UI test checks each bound one is there).
static func help_actions(sections: Array = []) -> Array:
	var s := sections if not sections.is_empty() else help_sections()
	var fmt: Dictionary = _nat().hud_format_help(s, {}, Kit.KEY_TEXT.to_html(false), Kit.CAPTION.to_html(false))
	return fmt["actions"] as Array


## The help as plain text: a heading per line, then "keys: what · keys: what"; an item without keys
## is left out, and so is a heading with nothing under it.
static func help_text(sections: Array = []) -> String:
	var s := sections if not sections.is_empty() else help_sections()
	var fmt: Dictionary = _nat().hud_format_help(s, _action_keys(s), Kit.KEY_TEXT.to_html(false), Kit.CAPTION.to_html(false))
	return str(fmt["text"])


static func _key(action: String) -> String:
	return _short(Controls.keys_text(action).get_slice(" / ", 0))


static func _short(k: String) -> String:
	return _nat().hud_short_key(k)


## The ten quickbar actions are on 1, 2, ... 9, 0 with the same modifiers (as by default): then the
## help writes "1-0"; rebound otherwise, it lists their keys.
static func _in_a_row(actions: Array) -> bool:
	var keys := PackedStringArray()
	for a in actions:
		keys.append(_short(Controls.keys_text(str(a)).get_slice(" / ", 0)))
	return bool(_nat().hud_in_a_row(keys))


## Two actions' first keys as a range: "1-0", "Shift+1-0" when they share their modifiers.
static func _range(first: String, last: String) -> String:
	var a := _short(Controls.keys_text(first).get_slice(" / ", 0))
	var b := _short(Controls.keys_text(last).get_slice(" / ", 0))
	return _nat().hud_range_text(a, b)


## night vision's 0..1 (main.gd): the screen's edge and the icon over the shortcut bar follow it.
func set_night_vision(level: float) -> void:
	night_edge.level = level
	ui.night_icon.level = level


func reset() -> void:
	if _refusal != null:
		_refusal.hide()
	set_inventory([])
	set_recipes([])
	set_guns(1, [])
	mining_bar.visible = false
	shield_bar.visible = false
	energy_bar.visible = false
	ui.weapons.set_energy(0.0, 0.0)
	damage.reset()
	screen.close_local()


func count_of(item: String) -> int:
	return ui.model.count_of(item)


## [[name, count], ...]
func set_inventory(list: Array) -> void:
	ui.model.set_inventory_totals(list)


## Recipe names.
func set_recipes(list: Array) -> void:
	ui.model.set_recipe_list(list)


func show_message(text: String) -> void:
	if text == "":
		return
	# The same message again restarts its timer instead of stacking up.
	for child in _messages.get_children():
		if child is Label and (child as Label).text == text and not child.is_queued_for_deletion():
			_messages.remove_child(child)
			child.queue_free()
	var label := Label.new()
	label.text = text
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.theme_type_variation = "FGameLabel"
	_messages.add_child(label)
	while _messages.get_child_count() > 5:
		var oldest := _messages.get_child(0)
		_messages.remove_child(oldest)
		oldest.queue_free()
	var id := label.get_instance_id()  # not the label itself: it may be gone by then
	var expire := func() -> void:
		var old := instance_from_id(id)
		if old != null:
			old.queue_free()
	# Factorio's "Chat message delay" (Settings → Interface).
	# (By the wall clock: a paused game's engine clock stands, menu_pause.gd.)
	get_tree().create_timer(clampf(float(Settings.get_value("interface", "message_delay")), 1.0, 60.0), true, false, true).timeout.connect(expire)


## A refused action ("Out of reach", "Can't build here"): see REFUSAL_HOLD above.
func show_refusal(text: String) -> void:
	if text == "":
		return
	text = LocaleNames.refusal(text)  # the client's own are written in English; what arrives localised stays
	var root := _messages.get_parent()
	if root == null or not bool(Settings.get_value("interface", "refusal_at_pointer")):
		show_message(text)
		return
	if _refusal == null:
		_refusal = Label.new()
		_refusal.theme_type_variation = "FGameLabel"
		_refusal.mouse_filter = Control.MOUSE_FILTER_IGNORE
		root.add_child(_refusal)  # after _messages: over the windows too
	_refusal.text = text
	_refusal.size = _refusal.get_combined_minimum_size()
	var at: Vector2 = pointer.call() if pointer.is_valid() else get_viewport().get_mouse_position()
	var room := get_viewport().get_visible_rect().size - _refusal.size
	var top := at - Vector2(_refusal.size.x * 0.5, _refusal.size.y + float(Kit.px(REFUSAL_GAP)))
	_refusal.position = top.clamp(Vector2.ZERO, room.max(Vector2.ZERO))
	_refusal.modulate.a = 1.0
	_refusal.visible = true
	if _refusal_tween != null:
		_refusal_tween.kill()
	_refusal_tween = _refusal.create_tween()
	_refusal_tween.set_ignore_time_scale(true)  # (as show_message: a paused game's clock stands)
	_refusal_tween.tween_interval(REFUSAL_HOLD)
	_refusal_tween.tween_property(_refusal, "position:y", _refusal.position.y - float(Kit.px(REFUSAL_RISE)), REFUSAL_RISE_TIME)
	_refusal_tween.parallel().tween_property(_refusal, "modulate:a", 0.0, REFUSAL_RISE_TIME * 0.4).set_delay(REFUSAL_RISE_TIME * 0.6)
	_refusal_tween.tween_callback(_refusal.hide)


static func _power_bar_middle() -> bool:
	return Switches.value("--power-bar").to_lower() in ["middle", "old"]


## Factorio shows the character's health over the quickbar while it is hurt.
func set_health(hp: int, max_hp: int) -> void:
	damage.set_health(hp, max_hp)
	if _power_bar_middle():
		ui.weapons.set_health(hp, max_hp)  # legacy bar beside the armour slot
	var st: Dictionary = _nat().hud_health_state(hp, max_hp, _health_color)
	health_bar.max_value = int(st["max_value"])
	health_bar.value = int(st["value"])
	health_bar.visible = bool(st["visible"])
	health_bar.tooltip_text = str(st["tooltip"])
	if bool(st["update_color"]):
		_health_color = float(st["frac"])
		health_bar.add_theme_stylebox_override("fill", Kit.bar_style(st["color"] as Color))


## The armour's shield (`me.sd`, `me.msd`; max 0 without shields), shown over the health bar
## while it isn't full. Shield lost counts as damage taken for the red flash.
func set_shield(shield: int, max_shield: int) -> void:
	damage.set_shield(shield, max_shield)
	var st: Dictionary = _nat().hud_shield_state(shield, max_shield)
	shield_bar.visible = bool(st["visible"])
	shield_bar.max_value = int(st["max_value"])
	shield_bar.value = int(st["value"])
	shield_bar.tooltip_text = str(st["tooltip"])


## The armour's batteries (`eq` bat / mbat), shown beside the bottom-left armour slot
## (`--power-bar=middle` restores the old yellow bar over the quickbar while not full).
func _show_energy() -> void:
	var g: Dictionary = ui.model.grid("char")
	var full := float(g.get("max_battery", 0))
	var now := float(g.get("battery", 0))
	if _power_bar_middle():
		var st: Dictionary = _nat().hud_energy_state(now, full)
		energy_bar.visible = bool(st["visible"])
		energy_bar.max_value = float(st["max_value"])
		energy_bar.value = float(st["value"])
		energy_bar.tooltip_text = str(st["tooltip"])
	else:
		energy_bar.visible = false
		ui.weapons.set_energy(now, full)


## {t: "guns", sel, l, v}: the weapon slots beside the quickbar show them (`v`: a vehicle's, N3).
func set_guns(sel: int, list: Array, vehicle := 0) -> void:
	guns = list
	selected_gun = sel
	ui.model.set_guns(sel, list, vehicle)


func set_mining(progress: int) -> void:
	mining_bar.visible = progress >= 0
	mining_bar.value = progress
