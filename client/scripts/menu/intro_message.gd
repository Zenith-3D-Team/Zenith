extends Node
## A new world's first words (`welcome.intro`, a LocalisedString), once per world, as Factorio's freeplay has them: in a
## window when this Zenith plays alone on its own server, as lines in the chat on a server (front_end.gd's child). They wait
## until the game is on the screen with nothing over it, a mod's own also until its files are found. The words are the player's install's; without one, none.
## --intro=off: nothing.

const Kit := preload("res://scripts/ui/factorio/kit.gd")
const MenuKit := preload("res://scripts/menu/menu_kit.gd")
const RichText := preload("res://scripts/ui/factorio/rich_text.gd")
const LocaleNames := preload("res://scripts/world/locale_names.gd")
const ModFiles := preload("res://scripts/world/mod_files.gd")
const Controls := preload("res://scripts/player/controls.gd")
const Switches := preload("res://scripts/switches.gd")

const TEXT_WIDTH := 520
const MODS_WAIT := 15000  # msec at most

static var _shown := {}  # save id -> true

var fe: Node = null
var enabled := Switches.on("--intro")
var _sid := ""
var _intro: Variant = null  # waiting to be shown
var _wait_until := 0  # msec, for the mods' files; 0: not waiting yet
var _overlay: Control = null


func _ready() -> void:
	set_process(false)
	Bridge.welcomed.connect(_on_welcome)


func _on_welcome(msg: Dictionary) -> void:
	var sid := str(msg.get("sid", ""))
	if sid != _sid:
		_sid = sid
		_intro = null
	if enabled and msg.has("intro") and not _shown.has(sid):
		_intro = msg["intro"]
		_wait_until = 0
	set_process(_intro != null)


## Nothing when a part of it has no words here (no install, a server's mod that isn't on this PC).
static func words(intro: Variant) -> String:
	var said := LocaleNames.localise(_with_freeplays(intro))
	return "" if said.contains("Unknown key: \"") else said


## Freeplay's own keys, also inside a mod's text, as their words: they are in its scenario's locale, not in a mod's.
static func _with_freeplays(v: Variant) -> Variant:
	if not (v is Array) or (v as Array).is_empty():
		return v
	var key := str(v[0])
	var text := LocaleNames.scenario_text("freeplay", key) if key.begins_with("msg-intro") else ""
	if text != "":
		return text
	var out: Array = [key]
	for i in range(1, (v as Array).size()):
		out.append(_with_freeplays(v[i]))
	return out


func _process(_delta: float) -> void:
	if fe.at_menu() or fe._perf != null:
		_intro = null  # left before it was shown, or a performance test's world
		set_process(false)
	elif Bridge.world_ready and fe.main != null and fe.main.hud != null and not fe.covers_game():
		# (The welcome starts the search for the mods' files.)
		if _wait_until == 0:
			_wait_until = Time.get_ticks_msec() + MODS_WAIT
		if _with_freeplays(_intro) is Array and not ModFiles.is_ready() and Time.get_ticks_msec() < _wait_until:
			return
		_show()


func _show() -> void:
	var text := words(_intro)
	var space_age := str(_intro).contains("msg-intro-space-age")
	_intro = null
	set_process(false)
	_shown[_sid] = true
	if text == "":
		return
	if not fe.plays_alone():
		fe.main.hud.ui.model.console_line(text)
		return
	var title := LocaleNames.scenario_text("freeplay", "scenario-name" + ("-space-age" if space_age else ""))
	_overlay = MenuKit.overlay(0.35)
	_overlay.name = "Intro"
	var parts := MenuKit.window(title if title != "" else "New game")
	MenuKit.overlay_center(_overlay).add_child(parts[0])
	var inner := Kit.panel("FShallowFrame")
	var pad := MarginContainer.new()
	for side in ["left", "top", "right", "bottom"]:
		pad.add_theme_constant_override("margin_" + side, Kit.px(12))
	var label := RichText.label(text)
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.custom_minimum_size.x = Kit.px(TEXT_WIDTH)
	pad.add_child(label)
	inner.add_child(pad)
	var box: VBoxContainer = parts[1]
	box.add_child(inner)
	var row: Array = MenuKit.dialog_buttons("", "OK")
	box.add_child(row[0])
	fe._on(row[2], fe._pop_overlay)
	_overlay.tree_exited.connect(_closed)
	fe._push_overlay(_overlay)
	fe.main.set_game_input(false)
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE


## Enter and E, as Factorio's confirm; Esc closes every overlay (front_end.gd).
func _shortcut_input(event: InputEvent) -> void:
	var key := event as InputEventKey
	if key == null or _overlay == null or fe._overlays.is_empty() or fe._overlays.back() != _overlay:
		return
	var enter := key.pressed and not key.echo and key.keycode in [KEY_ENTER, KEY_KP_ENTER] and key.get_modifiers_mask() == 0
	if enter or Controls.pressed(event, "open_screen"):
		get_viewport().set_input_as_handled()
		fe._pop_overlay()


func _closed() -> void:
	_overlay = null
	if is_inside_tree() and is_instance_valid(fe.main) and not fe.covers_game():
		fe.main.set_game_input(true)
