extends Node
## A new world's first words (intro_message.gd), headless: the real front end and a stand-in for the game behind it.

const TestEnv := preload("res://tests/test_env.gd")
const Controls := preload("res://scripts/player/controls.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const FrontEndScript := preload("res://scripts/menu/front_end.gd")
const IntroMessage := preload("res://scripts/menu/intro_message.gd")
const ItemIcons := preload("res://scripts/world/item_icons.gd")
const LocaleNames := preload("res://scripts/world/locale_names.gd")
const ModFiles := preload("res://scripts/world/mod_files.gd")

var passes := 0
var fails := 0
var fe: Node = null
var main: Node = null


func check(ok: bool, what: String) -> void:
	if ok:
		passes += 1
	else:
		fails += 1
		print("FAIL: " + what)


func _stand_in(source: String) -> Node:
	var s := GDScript.new()
	s.source_code = source
	s.reload()
	return s.new()


func _ready() -> void:
	TestEnv.isolate("intro-message")
	_run.call_deferred()


func _run() -> void:
	Settings.set_value("factorio", "world_facts", false)  # (world_facts_test's; the game here is a stand-in without a world)
	# An install of its own, with other words than Factorio's.
	var data := ProjectSettings.globalize_path("user://intro_test")
	var cfg := data.path_join("base/scenarios/freeplay/locale/en/freeplay.cfg")
	DirAccess.make_dir_recursive_absolute(cfg.get_base_dir())
	var file := FileAccess.open(cfg, FileAccess.WRITE)
	file.store_string("msg-intro=T-one\\nT-two\nmsg-intro-space-age=T-space\nscenario-name=T-title\nscenario-name-space-age=T-space-title\n")
	file.close()
	ItemIcons.factorio_data_dir()
	ItemIcons.data_dir = data
	LocaleNames.language = "en"
	Controls.define()
	main = _stand_in("""extends Node
var world = null
var addons = null
var hud = null
var inputs: Array = []

class FakeModel extends RefCounted:
	var players := {}
	var lines: Array = []
	func console_line(text: String) -> void:
		lines.append(text)

class FakeUi extends RefCounted:
	var model := FakeModel.new()
	var show_factorio := Callable()
	var show_model_packs := Callable()
	func escape() -> bool:
		return false

class FakeHud extends Node:
	var ui := FakeUi.new()
	func show_message(_t: String) -> void:
		pass

func _init() -> void:
	hud = FakeHud.new()
	add_child(hud)

func set_game_input(on: bool) -> void:
	inputs.append(on)
""")
	add_child(main)
	fe = _stand_in("""extends "res://scripts/menu/front_end.gd"
func _show_background(_on: bool) -> void:
	pass
func _server_died() -> void:
	pass
""")
	fe.main = main
	add_child(fe)
	Bridge.capture = []
	await _alone()
	await _server()
	await _when()
	await _a_mods()
	_texts_of()
	Bridge.capture = null
	Bridge.world_ready = false
	fe.queue_free()
	await get_tree().process_frame
	TestEnv.clean()
	print("intro_message_test: %d passed, %d failed" % [passes, fails])
	get_tree().quit(1 if fails > 0 else 0)


func frames(n := 3) -> void:
	for i in n:
		await get_tree().process_frame


## In the game: on the server the menu started and shares with nobody, or connected to another.
func play(alone: bool) -> void:
	fe._clear_overlays()
	await frames()
	fe.state = FrontEndScript.State.PLAYING
	# (A launched game whose server isn't running is left by front_end.gd's _process: _server_died is a stand-in here.)
	fe.session = "launched" if alone else "direct"
	Bridge.world_ready = true
	main.inputs.clear()
	main.hud.ui.model.lines.clear()


func welcome(sid: String, intro: Variant = null) -> void:
	var msg := {"t": "welcome", "sid": sid}
	if intro != null:
		msg["intro"] = intro
	fe.intro_message._on_welcome(msg)


func open() -> Node:
	return fe._root.find_child("Intro", true, false)


func said() -> Array:
	var out: Array = []
	for l: RichTextLabel in open().find_children("*", "RichTextLabel", true, false):
		out.append(l.get_parsed_text())
	return out


func escape() -> void:
	var key := InputEventKey.new()
	key.keycode = KEY_ESCAPE
	key.physical_keycode = KEY_ESCAPE
	key.pressed = true
	fe._unhandled_input(key)


func _alone() -> void:
	await play(true)
	welcome("a", ["msg-intro"])
	await frames()
	check(open() != null and said() == ["T-one\nT-two"], "playing alone: a window with the install's words")
	check(open() != null and not open().find_children("*", "Label", true, false).filter(func(l: Label) -> bool: return l.text == "T-title").is_empty(),
		"under the scenario's name")
	check(main.inputs == [false] and main.hud.ui.model.lines.is_empty(), "the game's keys rest meanwhile, the chat stays empty: %s" % [main.inputs])
	escape()
	await frames()
	check(open() == null and main.inputs == [false, true] and fe._esc_menu == null, "Esc closes it, nothing else, and the keys are back: %s" % [main.inputs])
	welcome("a", ["msg-intro"])
	await frames()
	check(open() == null, "a second welcome of the same world shows nothing")
	welcome("b", ["msg-intro"])
	await frames()
	check(open() != null, "another new world does")
	for b: Button in open().find_children("*", "Button", true, false):
		if b.text == "OK":
			b.pressed.emit()
	await frames()
	check(open() == null and main.inputs.back() == true, "OK closes it")
	for code: Key in [KEY_ENTER, KEY_E]:
		welcome("key%d" % code, ["msg-intro-space-age"])
		await frames()
		check(open() != null and not open().find_children("*", "Label", true, false).filter(func(l: Label) -> bool: return l.text == "T-space-title").is_empty(),
			"Space Age has its own title")
		var key := InputEventKey.new()
		key.keycode = code
		key.physical_keycode = code
		key.pressed = true
		fe.intro_message._shortcut_input(key)
		await frames()
		check(open() == null, "%s closes it" % OS.get_keycode_string(code))


func _server() -> void:
	await play(false)
	welcome("c", ["msg-intro-space-age"])
	await frames()
	check(main.hud.ui.model.lines == ["T-space"] and open() == null and main.inputs.is_empty(), "on a server: in the chat: %s" % [main.hud.ui.model.lines])
	await play(true)
	fe.launcher.hosting = {"name": "open to others"}
	welcome("d", ["msg-intro"])
	await frames()
	check(main.hud.ui.model.lines == ["T-one\nT-two"] and open() == null, "also on our own one that others can join")
	fe.launcher.hosting = {}


func _when() -> void:
	await play(true)
	fe.state = FrontEndScript.State.BUSY
	welcome("e", ["msg-intro"])
	await frames()
	check(open() == null, "not under the loading screen")
	fe.state = FrontEndScript.State.PLAYING
	await frames()
	check(open() != null, "but once the game is there")
	await play(true)
	fe.state = FrontEndScript.State.BUSY
	welcome("f", ["msg-intro"])
	fe.state = FrontEndScript.State.MENU
	await frames()
	await play(true)
	await frames()
	check(open() == null, "left before it was shown: gone")
	welcome("f", ["msg-intro"])
	await frames()
	check(open() != null, "and it comes with the next visit")
	await play(true)
	welcome("g")
	fe.intro_message.enabled = false
	welcome("h", ["msg-intro"])
	await frames()
	fe.intro_message.enabled = true
	check(open() == null, "none without `intro`, none with --intro=off")


## The welcome starts the search for the mods' files, on a worker: a mod's own words come after it.
func _a_mods() -> void:
	var dir := ProjectSettings.globalize_path("user://intro_mods")
	var files := {"info.json": '{"name": "intro-mod", "version": "1.0.0"}', "locale/en/a.cfg": "[intro-mod]\nhello=T-mod __1__\n"}
	for path: String in files:
		var at := dir.path_join("intro-mod_1.0.0").path_join(path)
		DirAccess.make_dir_recursive_absolute(at.get_base_dir())
		var file := FileAccess.open(at, FileAccess.WRITE)
		file.store_string(files[path])
		file.close()
	ModFiles.extra_dirs = [dir]
	await play(false)
	ModFiles.set_mods({"intro-mod": "1.0.0"})
	welcome("mod", ["", ["intro-mod.hello", 3], " ", ["msg-intro-space-age"]])
	var until := Time.get_ticks_msec() + 8000
	while main.hud.ui.model.lines.is_empty() and Time.get_ticks_msec() < until:
		await get_tree().process_frame
	check(main.hud.ui.model.lines == ["T-mod 3 T-space"], "a mod's own words, with freeplay's inside: %s" % [main.hud.ui.model.lines])
	main.hud.ui.model.lines.clear()
	welcome("mod2", ["", "Hi ", ["elsewhere.hello"]])
	await frames(5)
	check(main.hud.ui.model.lines.is_empty(), "a mod that isn't here: nothing, not its key")
	ModFiles.extra_dirs = []
	ModFiles.set_mods({})


func _texts_of() -> void:
	check(IntroMessage.words(["", "a ", ["", "b"]]) == "a b" and IntroMessage.words("plain") == "plain", "a mod's own LocalisedString")
	check(IntroMessage.words(["no-such-mod.key"]) == "", "a key no locale has: nothing")
	ItemIcons.data_dir = ""
	check(IntroMessage.words(["msg-intro"]) == "", "no install: nothing")
