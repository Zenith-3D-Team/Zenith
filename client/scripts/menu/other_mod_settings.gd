extends RefCounted
## Settings > Mod settings: every mod's settings as the bridge lists them (`/f3d-setting list`, save_back.lua), the
## control of each, and changing one. Factorio lets only its console change another mod's setting, and one Lua command
## there ends the save's achievements: the first change asks (settings_window.gd lays the page out).
## `--mod-settings=own`: only the bridge's own map settings, as before.

const Kit := preload("res://scripts/ui/factorio/kit.gd")
const MenuKit := preload("res://scripts/menu/menu_kit.gd")
const LocaleNames := preload("res://scripts/world/locale_names.gd")
const Sfx := preload("res://scripts/fx/sfx.gd")
const Switches := preload("res://scripts/switches.gd")
const Commands := preload("res://scripts/ui/factorio/console_commands.gd")
const PickerStyle := preload("res://scripts/ui/factorio/color_picker_style.gd")

const BRIDGE := "factorio-3d-bridge"
const WARNING_TITLE := "Change another mod's setting"
const WARNING := "Factorio lets only its console change other mods' settings. Using it turns achievements off in this save for good. Zenith can't undo that."
const REFUSED_TITLE := "The setting wasn't changed"
const NOT_RUN := "Factorio didn't run the command."

## The player's yes to the warning, for the game being played.
static var lua_allowed := false
## The rows last listed in this game, for the settings search.
static var last_rows: Array = []
## Changes on their way: they finish (and this object lives) when the page is closed meanwhile.
static var _under_way: Array = []
## One Lua command at a time: the next must see whether Factorio held this one back.
static var _writing := false

var window: Control
## Callable(text): the game's message line, for what is said once the page is gone.
var tell := Callable()
var rcon
## The index of the player whose per-player settings are shown; 0: none.
var player := 0
## A number typed in was just refused and said so (settings_window.gd keeps the page open for it).
var refused := false
var _prompt: CanvasLayer = null
var _asked: Array = []  # [row, control, value] the prompt is about


static func enabled() -> bool:
	return Switches.value("--mod-settings", "all") != "own"


## The bridge changes its own settings itself (`/f3d-setting <name> <value>`): no Lua command, no question.
static func is_own(row: Dictionary) -> bool:
	return str(row["m"]) == BRIDGE


## Another game is being joined (front_end.gd): it is asked for again.
static func new_game() -> void:
	lua_allowed = false
	last_rows = []
	_writing = false


## Every row over `ask` (Callable(command) -> its answer, awaitable), `count` a page: {rows, player: its index or 0, name: the player's};
## {} from a bridge without the list, or no answer.
static func read(ask: Callable, count := 100) -> Dictionary:
	var rows: Array = []
	var index := 0
	var player_name := ""
	while ask.is_valid():
		var json := JSON.new()
		var said := str(await ask.call("/f3d-setting list %d %d" % [rows.size() + 1, count]))
		if json.parse(said) != OK or not json.data is Dictionary or not (json.data as Dictionary).has("l"):
			return {}
		var page: Dictionary = json.data
		index = int(page.get("pi", 0))
		player_name = str(page.get("p", ""))
		var got: Array = page["l"] if page["l"] is Array else []  # (an empty Lua table is {})
		rows.append_array(got)
		if got.is_empty() or rows.size() >= int(page.get("n", 0)):
			break
	last_rows = rows
	return {"rows": rows, "player": index, "name": player_name}


static func title(row: Dictionary) -> String:
	var name := str(row["n"])
	if row.has("ln"):
		var own := LocaleNames.localise(row["ln"])
		if own != "" and not own.begins_with("Unknown key"):
			return own
	var text := LocaleNames.lookup("mod-setting-name", name)
	return text if text != "" else name


## The row's tooltip: the mod's description and the default.
static func note(row: Dictionary) -> String:
	var text := LocaleNames.lookup("mod-setting-description", str(row["n"]))
	if str(row["t"]) == "color":
		return text
	var standard := "default %s" % _choice_text(row, typed(row, row.get("d")))
	return standard if text == "" else text + "\n" + standard


## An allowed value as the mod names it ([string-mod-setting]).
static func _choice_text(row: Dictionary, value: Variant) -> String:
	if value is String:
		var text := LocaleNames.lookup("string-mod-setting", "%s-%s" % [row["n"], value])
		if text != "":
			return text
	return _number(value) if value is float else str(value)


static func _number(v: float) -> String:
	return String.num(v, 14).trim_suffix(".0")


## A value out of JSON (all its numbers are floats) as the setting's own type; the default for none.
static func typed(row: Dictionary, raw: Variant) -> Variant:
	if raw == null:
		raw = row.get("d")
	match str(row["t"]):
		"bool":
			return raw == true
		"int":
			return int(raw) if raw != null else 0
		"double":
			return float(raw) if raw != null else 0.0
		"color":
			var c: Dictionary = raw if raw is Dictionary else {}
			var a: Array = raw if raw is Array else []
			var parts: Array = []
			for i in 4:
				parts.append(float(c.get("rgba"[i], a[i] if i < a.size() else (1.0 if i == 3 else 0.0))))
			var most := 255.0 if parts.any(func(p: float) -> bool: return p > 1.0) else 1.0  # (Factorio takes 0-255 too)
			return Color(parts[0] / most, parts[1] / most, parts[2] / most, parts[3] / most if parts[3] > 1.0 else parts[3])
	return str(raw) if raw != null else ""


static func _json(value: Variant) -> String:
	if value is Color:
		value = {"r": value.r, "g": value.g, "b": value.b, "a": value.a}
	return JSON.stringify(value, "", true, true)


## The console command that writes another mod's setting: "__zran" when it did, else Factorio's reason. The value goes in as
## JSON in a quoted string (JSON's escapes are Lua's), so nothing in it is ever read as Lua.
static func lua_command(row: Dictionary, value: Variant, player_index: int) -> String:
	var where := "settings.global" if str(row["k"]) == "map" else "settings.get_player_settings(%d)" % player_index
	return "/sc local v = helpers.json_to_table(%s)[1] local ok, err = pcall(function() %s[%s] = {value = v} end) rcon.print(ok and \"%s\" or tostring(err))" % [
		JSON.stringify("[" + _json(value) + "]"), where, JSON.stringify(str(row["n"])), Commands.LUA_RAN]


## The control of a row, named mod-<name>; greyed when it can't be changed here.
func control(row: Dictionary, editable: bool) -> Control:
	var v: Variant = typed(row, row.get("v"))
	var c: Control
	if row.get("a") is Array and not (row["a"] as Array).is_empty():
		var items: Array = (row["a"] as Array).map(func(a: Variant) -> Array:
			var value: Variant = typed(row, a)
			return [_choice_text(row, value), value])
		var pick := MenuKit.dropdown(items, v)
		pick.disabled = not editable
		pick.item_selected.connect(func(i: int) -> void:
			Sfx.play_ui("gui-click")
			change(row, pick, pick.get_item_metadata(i)))
		c = pick
	else:
		match str(row["t"]):
			"bool":
				var box := MenuKit.checkbox("", v)
				box.disabled = not editable
				box.toggled.connect(func(on: bool) -> void:
					Sfx.play_ui("gui-checkbox-click")
					change(row, box, on))
				c = box
			"int":
				var spin := SpinBox.new()
				spin.min_value = float(row.get("min", -2147483648.0))
				spin.max_value = float(row.get("max", 2147483647.0))
				spin.allow_lesser = true  # (or it makes a number typed outside the limits the nearest inside: _whole)
				spin.allow_greater = true
				spin.value = v
				spin.editable = editable
				spin.custom_minimum_size = Kit.pxv(160, 28)
				spin.get_line_edit().text_changed.connect(func(_t: String) -> void: spin.set_meta(&"typed", true))
				spin.value_changed.connect(func(to: float) -> void: _whole(row, spin, to))
				c = spin
			"color":
				var swatch := ColorPickerButton.new()
				swatch.color = v
				swatch.disabled = not editable
				swatch.focus_mode = Control.FOCUS_NONE
				swatch.custom_minimum_size = Kit.pxv(60, 28)
				swatch.picker_created.connect(func() -> void: PickerStyle.style(swatch.get_picker(), PickerStyle.presets()))
				swatch.popup_closed.connect(func() -> void: change(row, swatch, swatch.color))
				c = swatch
			_:
				var e := MenuKit.textbox("")
				e.editable = editable
				_show(row, e)
				e.text_submitted.connect(func(_t: String) -> void: _typed_in(row, e))
				e.focus_exited.connect(func() -> void: _typed_in(row, e))
				c = e
	c.name = ("mod-" + str(row["n"])).validate_node_name()
	return c


## A text box is left or Enter pressed: its text once, a number only when Factorio would take it.
func _typed_in(row: Dictionary, e: LineEdit) -> void:
	if e.text == str(e.get_meta(&"sent")):
		return
	e.set_meta(&"sent", e.text)
	if str(row["t"]) != "double":
		change(row, e, e.text)
		return
	var t := e.text.strip_edges()
	var low := float(row.get("min", -INF))
	var high := float(row.get("max", INF))
	if t.is_valid_float() and t.to_float() >= low and t.to_float() <= high:
		change(row, e, t.to_float())
		return
	var limits := [_number(low) if row.has("min") else "any", _number(high) if row.has("max") else "any"]
	_show(row, e)
	_refuse("%s isn't a number from %s to %s." % [t, limits[0], limits[1]] if row.has("min") or row.has("max") else "%s isn't a number." % t)


## A whole number's box got a value: one typed outside the limits is refused, the arrows and the wheel stop at them.
func _whole(row: Dictionary, spin: SpinBox, to: float) -> void:
	var typed_in := spin.has_meta(&"typed")
	if typed_in:
		spin.remove_meta(&"typed")
	if to >= spin.min_value and to <= spin.max_value:
		change(row, spin, int(to))
	elif typed_in:
		_show(row, spin)
		spin.get_line_edit().text = str(int(spin.value))
		_refuse("%s isn't a number from %s to %s." % [_number(to), _number(spin.min_value), _number(spin.max_value)])
	else:
		spin.value = clampf(to, spin.min_value, spin.max_value)


func _refuse(why: String) -> void:
	refused = true
	window._show_message(REFUSED_TITLE, why)


## The control shows the row's value again, sending nothing.
func _show(row: Dictionary, c: Control) -> void:
	var v: Variant = typed(row, row.get("v"))
	if c is OptionButton:
		for i in (c as OptionButton).item_count:
			if (c as OptionButton).get_item_metadata(i) == v:
				(c as OptionButton).select(i)
	elif c is CheckBox:
		(c as CheckBox).set_pressed_no_signal(v)
	elif c is SpinBox:
		(c as SpinBox).set_value_no_signal(v)
	elif c is ColorPickerButton:
		(c as ColorPickerButton).color = v
	elif c is LineEdit:
		(c as LineEdit).text = _number(v) if v is float else str(v)
		c.set_meta(&"sent", (c as LineEdit).text)


## The player set `c` to `value`: written at once, but the game's first change of another mod's setting asks before.
func change(row: Dictionary, c: Control, value: Variant) -> void:
	if value == typed(row, row.get("v")) and not c.has_meta(&"turn"):
		return
	if is_own(row) or lua_allowed:
		_write(row, c, value, false)
	else:
		_ask(row, c, value)


func prompt_open() -> bool:
	return is_instance_valid(_prompt)


func _page_open() -> bool:
	return is_instance_valid(window) and window.is_inside_tree()


## Why the change wasn't made: on the page, or in the game when the page is gone.
func _say(row: Dictionary, why: String) -> void:
	if _page_open():
		window._show_message(REFUSED_TITLE, why)
	elif tell.is_valid():
		tell.call("%s (%s): %s" % [REFUSED_TITLE, title(row), why])


func _ask(row: Dictionary, c: Control, value: Variant) -> void:
	if not _page_open():
		return
	if prompt_open():
		_show(row, c)
		return
	_asked = [row, c, value]
	var layer := CanvasLayer.new()
	layer.layer = 110  # over the menus and the game's UI
	layer.name = "ModSettingWarning"
	var o := MenuKit.overlay(0.35)
	o.theme = MenuKit.theme()  # no theme passes through a CanvasLayer
	layer.add_child(o)
	var parts := MenuKit.window(WARNING_TITLE)
	MenuKit.overlay_center(o).add_child(parts[0])
	var box: VBoxContainer = parts[1]
	box.add_child(MenuKit.paragraph(WARNING, 460))
	var row_of: Array = MenuKit.dialog_buttons("Cancel", "Change it anyway")
	box.add_child(row_of[0])
	(row_of[1] as Button).name = "Cancel"
	(row_of[2] as Button).name = "ChangeAnyway"
	(row_of[1] as Button).pressed.connect(answer.bind(false))
	(row_of[2] as Button).pressed.connect(answer.bind(true))
	window.add_child(layer)
	_prompt = layer
	window.get_viewport().gui_release_focus()  # no key reaches the control behind


## The warning's answer. No (Cancel, Esc): the control goes back, nothing was sent.
func answer(yes: bool) -> void:
	Sfx.play_ui("gui-click" if yes else "gui-back")
	if prompt_open():
		_prompt.queue_free()
	_prompt = null
	var asked := _asked
	_asked = []
	if asked.is_empty() or not is_instance_valid(asked[1]):
		return
	if yes:
		lua_allowed = true
		_write(asked[0], asked[1], asked[2], true)
	else:
		_show(asked[0], asked[1])


func _run(command: String) -> String:
	return str(await rcon.run(Engine.get_main_loop(), command)).strip_edges()


## Sends the change, then shows what the game has now: a mod may change it again at once.
func _write(row: Dictionary, control_of: Control, value: Variant, just_asked: bool) -> void:
	var c: Variant = control_of  # (freed when the page is closed or built again meanwhile)
	var turn := int(control_of.get_meta(&"turn", 0)) + 1
	control_of.set_meta(&"turn", turn)
	_under_way.append(self)
	var said := ""
	if is_own(row):
		said = await _run("/f3d-setting %s %s" % [row["n"], _json(value)])
		if said == "" and rcon.get("last_ok") == false:
			said = "The server didn't answer: " + str(rcon.get("error"))
	else:
		var command := lua_command(row, value, player)
		while _writing:
			await (Engine.get_main_loop() as SceneTree).process_frame
		if is_instance_valid(c) and int((c as Control).get_meta(&"turn", 0)) != turn:
			_under_way.erase(self)  # the same control was changed again meanwhile: that one goes
			return
		_writing = true
		if lua_allowed:
			said = await _run(command)
		if not lua_allowed or (said == "" and rcon.get("last_ok") != false):
			# Factorio held back the first Lua command of a save. Without a yes just given this isn't the save that was asked about.
			if not just_asked or not lua_allowed:
				lua_allowed = false
				_writing = false
				if is_instance_valid(c) and _page_open():
					(c as Control).remove_meta(&"turn")
					_ask(row, c, value)
				else:
					_say(row, NOT_RUN)
				_under_way.erase(self)
				return
			said = await _run(command)
		_writing = false
		if said.ends_with(Commands.LUA_RAN):
			said = ""
		elif said == "":
			said = NOT_RUN if rcon.get("last_ok") != false else "The server didn't answer: " + str(rcon.get("error"))
	var now := JSON.new()
	if now.parse(await _run("/f3d-setting get " + str(row["n"]))) == OK and now.data is Dictionary and (now.data as Dictionary).has("v"):
		row["v"] = now.data["v"]
	elif said == "":
		row["v"] = value
	if is_instance_valid(c) and int((c as Control).get_meta(&"turn", 0)) == turn:
		(c as Control).remove_meta(&"turn")
		_show(row, c)
	if said != "":
		_say(row, said)
	_under_way.erase(self)  # (last: it may be all that holds this object)
