extends Node
## The chat's lines (`chat`): the game's own in Factorio's words (`ls`) or, without them, the bridge's English; shouts and
## whispers marked; /shout, /whisper and /reply with a bridge that takes `to` (`welcome` ct) and with an older one, which
## must never be sent a whisper as a plain line.
##   godot --headless --audio-driver Dummy --path client res://tests/chat_lines_test.tscn

const ChatWindow := preload("res://scripts/ui/factorio/chat_window.gd")
const LocaleNames := preload("res://scripts/world/locale_names.gd")
const RichText := preload("res://scripts/ui/factorio/rich_text.gd")
const TestEnv := preload("res://tests/test_env.gd")
const UiModel := preload("res://scripts/ui/factorio/ui_model.gd")
const UiSounds := preload("res://scripts/ui/factorio/ui_sounds.gd")

var fails := 0
var chat: ChatWindow
var m: UiModel


func check(ok: bool, what: String) -> void:
	print(("ok   " if ok else "FAIL ") + what)
	if not ok:
		fails += 1


func _ready() -> void:
	TestEnv.isolate("chat-lines-test")
	_run.call_deferred()


func _run() -> void:
	Bridge.capture = []
	m = UiModel.new()
	chat = ChatWindow.new()
	chat.model = m
	add_child(chat)
	m.handle({"t": "pl", "me": 1.0, "u": 5.0, "l": [_player(1.0, "Me"), _player(2.0, "Ann")]})
	_lines()
	_icons()
	_sounds()
	await _commands()
	print("CHAT LINES FAILS: %d" % fails)
	chat.queue_free()
	TestEnv.clean()
	get_tree().quit(1 if fails > 0 else 0)


func _player(index: float, player_name: String) -> Array:
	return [index, player_name, 1.0, 255.0, 128.0, 0.0, 0.0, "nauvis", 0.0, 0.0, "", ""]


## The one line shown after that message, "" for none.
func _shown(msg: Dictionary) -> String:
	m.chat_log.clear()
	m.handle(msg)
	chat._refresh()
	return (chat._lines.get_child(0) as RichTextLabel).get_parsed_text() if chat._lines.get_child_count() == 1 else ""


func _event(ev: String, ls: Array, text: String, index := 2.0) -> String:
	return _shown({"t": "chat", "from": "", "ev": ev, "pi": index, "ls": ls, "text": text})


func _said(from: String, text: String, to := "") -> String:
	var msg := {"t": "chat", "from": from, "text": text}
	if to != "":
		msg["to"] = to
	return _shown(msg)


func _lines() -> void:
	# (A locale of the test's own: what the install says is Factorio's.)
	var kept := [LocaleNames._sections, LocaleNames._loaded, LocaleNames._mods_loaded]
	LocaleNames._sections = {"": {"was-kicked": "<__1__ out, by __2__: __3__>", "script": "a program", "noone-to-reply": "<nobody>"},
		"multiplayer": {"joined": "<__1__ in>"}, "entity-name": {"biter": "Biter"}, "command-output": {"shout": "SH", "whisper": "WH"}}
	LocaleNames._loaded = true
	var got := _event("join", ["multiplayer.joined", "Ann"], "Ann has joined")
	check(got == "<Ann in>", "a line of the game's in Factorio's words: %s" % got)
	got = _event("kick", ["was-kicked", "Ann", ["script"], "spam"], "Ann has been kicked")
	check(got == "<Ann out, by a program: spam>", "a text before the file's first section, with one inside: %s" % got)
	got = _event("leave", ["multiplayer.unheard-of", "Ann"], "Ann has left")
	check(got == "Ann has left", "a text this Factorio doesn't have: the bridge's own: %s" % got)
	got = _event("sings", ["multiplayer.unheard-of", "Ann"], "Ann sings")
	check(got == "Ann sings", "a kind this client doesn't know shows too: %s" % got)
	got = _shown({"t": "chat", "from": "Ann", "tg": "[AFK]", "text": "hi", "c": [1.0, 0.5, 0.0]})
	check(got == "Ann [AFK]: hi", "a player's line with their tag: %s" % got)
	got = _said("Ann", "hey", "*")
	check(got == "Ann (SH): hey" and m.last_whisper == "", "a shout: %s" % got)
	got = _said("Ann", "psst", "Me")
	check(got == "Ann (WH): psst" and m.last_whisper == "Ann", "a whisper to this player, who can reply: %s %s" % [got, m.last_whisper])
	got = _said("Bob (Zenith)", "me too", "Me")
	check(m.last_whisper == "Ann", "one who can't be answered isn't kept for /reply: %s" % m.last_whisper)
	got = _said("Me", "yes?", "Ann")
	check(got == "Me -> Ann (WH): yes?" and m.last_whisper == "Ann", "their own says to whom: %s" % got)
	chat.ignored["Ann"] = true
	got = _said("Ann", "still me", "Me")
	check(got == "", "/ignore hides whispers too: %s" % got)
	chat.ignored.clear()
	LocaleNames._sections = {}
	got = _said("Ann", "hey", "*")
	check(got == "Ann (shout): hey", "without an install in English: %s" % got)
	got = _event("join", ["multiplayer.joined", "Ann"], "Ann has joined")
	check(got == "Ann has joined", "the game's lines too: %s" % got)
	LocaleNames._sections = kept[0]
	LocaleNames._loaded = kept[1]
	LocaleNames._mods_loaded = kept[2]


func _icons() -> void:
	RichText.icon("special-item", "0")  # (the first icon asked for may still see the packs' list change)
	var blueprint := RichText.icon("special-item", "0eNq/x+A==")
	check(blueprint == RichText.icon("special-item", "0eNqxA"), "a blueprint's string may hold a slash")
	check(RichText.icon("achievement", "../../x") == null and RichText.icon("item", "a/b") == null, "other names never lead to other folders")
	# A name no file has is looked for once, until the mods' files are read anew.
	var assets = RichText.GuiAssets
	var items = RichText.ItemIcons
	var was := [items.data_dir, assets._tech_paths_loaded]
	var dir := ProjectSettings.globalize_path("user://chat_icons_test")
	var files := {"technology": dir.path_join("base/graphics/technology/zz-late.png"), "item-group": dir.path_join("base/graphics/item-group/zz-late.png")}
	items.factorio_data_dir()
	items.data_dir = dir
	for kind: String in files:
		DirAccess.make_dir_recursive_absolute(str(files[kind]).get_base_dir())
		DirAccess.remove_absolute(files[kind])
		var first := RichText.icon(kind, "zz-late")
		Image.create(8, 8, false, Image.FORMAT_RGBA8).save_png(files[kind])
		check(first == null and RichText.icon(kind, "zz-late") == null, "an unknown %s's files aren't looked through again" % kind)
		items.ModGraphics.generation += 1
		check(RichText.icon(kind, "zz-late") != null, "a new list of the mods' graphics: the %s is looked for again" % kind)
		DirAccess.remove_absolute(files[kind])
	items.data_dir = was[0]
	assets._tech_paths_loaded = was[1]
	items.ModGraphics.generation += 1


func _sounds() -> void:
	var played: Array = []
	var was := [UiSounds.mode, UiSounds.player]
	UiSounds.mode = "on"
	UiSounds.player = func(s: Dictionary) -> void: played.append(str(s.get("utility", "")))
	UiSounds.watch(m)
	_event("died", ["multiplayer.unheard-of", "Ann"], "Ann has died")
	check(played == ["console_player_died"], "another player's death sounds once: %s" % [played])
	played.clear()
	_event("died", ["multiplayer.unheard-of", "Me"], "Me has died", 1.0)
	_event("join", ["multiplayer.unheard-of", "Ann"], "Ann has joined")
	check(played.is_empty(), "the own one has its sound already, a join's comes with the players list: %s" % [played])
	UiSounds.mode = was[0]
	UiSounds.player = was[1]


## What went to the bridge since the last call: chat lines as [text, to], console commands as [text].
func _sent() -> Array:
	var out: Array = []
	for text: String in Bridge.capture:
		var msg: Dictionary = JSON.parse_string(text)
		if msg["t"] == "chat":
			out.append([msg["text"], msg.get("to", "")])
		elif msg["t"] == "cmd":
			out.append([msg["text"]])
	Bridge.capture.clear()
	return out


## The bridge's answer to the next console command.
func _answer(lines: Array, known := true) -> void:
	get_tree().create_timer(0.05).timeout.connect(func() -> void:
		m.handle({"t": "cmdr", "id": m._command_id, "l": lines, "ok": 1 if known else 0}))


func _commands() -> void:
	var con = chat.console
	var was := Bridge.chat_to
	con.has_rcon = func() -> bool: return false
	_sent()
	Bridge.chat_to = true
	await con.run("/shout hello all")
	await con.run("/w Ann  hi there")
	m.last_whisper = "Ann"
	await con.run("/r me too")
	m.say("plain")
	var got := _sent()
	check(got == [["hello all", "*"], ["hi there", "Ann"], ["me too", "Ann"], ["plain", ""]], "each to whom it is for: %s" % [got])
	m.last_whisper = ""
	var said := str(await con.run("/reply anyone?"))
	check(said != "" and _sent().is_empty(), "/reply with nobody to reply to: %s" % said)
	said = str(await con.run("/whisper Ann"))
	check(said.begins_with("/whisper") and _sent().is_empty(), "/whisper without a text says how: %s" % said)
	# A bridge that would say every line to everybody.
	Bridge.chat_to = false
	await con.run("/shout hello all")
	_answer(["Whispered to Ann: hi"])
	said = str(await con.run("/whisper Ann hi"))
	m.say("secret", "Ann")
	got = _sent()
	check(got == [["hello all", ""], ["/whisper Ann hi"]] and said == "Whispered to Ann: hi",
		"an older bridge: a shout is a plain line, a whisper a command and never a line: %s %s" % [got, said])
	said = str(await con.run("/reply hi"))
	check(said.contains("Ctrl+F9") and _sent().is_empty(), "/reply only in Factorio there: %s" % said)
	_answer(["Kicking Ann"])
	said = str(await con.run("/kick Ann spam"))
	check(said == "Kicking Ann" and _sent() == [["/kick Ann spam"]], "/kick goes to the bridge without RCON: %s" % said)
	_answer([], false)
	said = str(await con.run("/kick Ann spam"))
	check(said.contains("needs RCON"), "and says what it needs when the bridge doesn't know it: %s" % said)
	Bridge.chat_to = was
