extends Node
## Single player pauses while the Esc menu is open (menu_pause.gd), headless: the real Esc menu, and a stand-in for the server
## whose RCON answers as the bridge does (save_back.lua). However the menu is opened, closed, left or answered, the game must
## run again. The bridge's side: tools/mod_tests/bridge_world/84_save_back.py; real Factorio: tools/saves_in_place_check.py pause.

const TestEnv := preload("res://tests/test_env.gd")
const FrontEndScript := preload("res://scripts/menu/front_end.gd")
const MomentHold := preload("res://scripts/world/moment_hold.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const SettingsWindow := preload("res://scripts/menu/settings_window.gd")
const Switches := preload("res://scripts/switches.gd")
const RealTime := preload("res://scripts/util/real_time.gd")

const OFF := "/f3d-pause off"
const MENU := "/f3d-pause menu"

var passes := 0
var fails := 0
var fe: Node = null
var main: Node = null
var server: Node = null
var rcon: RefCounted = null
var pause: Node = null
var bridge_talks := true
var all_sent: Array = []


func check(ok: bool, what: String) -> void:
	if ok:
		passes += 1
	else:
		fails += 1
		print("FAIL: " + what)


func _stand_in(source: String) -> Object:
	var s := GDScript.new()
	s.source_code = source
	s.reload()
	return s.new()


func _stand_in_main() -> Node:
	return _stand_in("""extends Node
var events: Array = []
var world = null
var hud = null

class FakeHud extends Node:
	var said: Array = []
	var ui = null
	func show_message(t: String) -> void:
		said.append(t)

class FakeUi extends RefCounted:
	var model = FakeModel.new()
	var show_factorio := Callable()
	var show_model_packs := Callable()
	func escape() -> bool:
		return false

class FakeModel extends RefCounted:
	var players := {}

class FakeWorld extends RefCounted:
	var drawn := true
	func square_drawn(_r: int) -> bool:
		return drawn

func _init() -> void:
	hud = FakeHud.new()
	hud.ui = FakeUi.new()
	world = FakeWorld.new()
	add_child(hud)

func end_game() -> void:
	events.append("end_game")

func set_game_input(_on: bool) -> void:
	pass
""") as Node


func _stand_in_server() -> Node:
	return _stand_in("""extends "res://scripts/menu/server_launcher.gd"
var running := true
var calls: Array = []
var save_works := true

class FakeRcon extends "res://scripts/menu/rcon.gd":
	var sent: Array = []
	var game_paused := false
	var others := 0
	var says := ""  # instead of the bridge's own answer to `menu`
	var frames := 1  # how long an answer takes
	var lose := 0  # answers that get lost: the command was run
	var dead := 0  # commands that never arrive

	func is_open() -> bool:
		return true

	func run(tree: SceneTree, command: String, _timeout := 0) -> String:
		var ticket := await _acquire_turn()
		sent.append(command)
		last_ok = dead <= 0
		var reply := ""
		if dead > 0:
			dead -= 1
		else:
			reply = _bridge(command)
		for i in frames:
			await tree.process_frame
		if last_ok and lose > 0:
			lose -= 1
			last_ok = false
			reply = ""
		_release_turn(ticket)
		return reply

	func _bridge(command: String) -> String:
		match command:
			"/f3d-pause menu":
				if says != "":
					return says
				if game_paused:
					return "already"
				if others > 0:
					return "shared"
				game_paused = true
				return "paused"
			"/f3d-pause off":
				game_paused = false
				return "resumed"
			"/f3d-pause check":
				return ("paused %d" if game_paused else "running %d") % others
		return ""

func _init() -> void:
	rcon = FakeRcon.new()

func is_running() -> bool:
	return running

func start(_path: String, _host := {}, _exact := false) -> bool:
	return false

func save() -> bool:
	calls.append(["save", rcon.game_paused])
	await get_tree().process_frame
	return save_works

func save_as(_name: String, _to := "") -> bool:
	calls.append(["save_as", rcon.game_paused])
	return save_works

func stop(save_first: bool) -> void:
	calls.append(["stop", save_first, rcon.game_paused])
	running = false
""") as Node


func _ready() -> void:
	TestEnv.isolate("menu-pause")
	_run.call_deferred()


func _process(_delta: float) -> void:
	if rcon != null and bridge_talks and not rcon.game_paused:
		Bridge._last_read_msec = Time.get_ticks_msec()


func _run() -> void:
	Settings.set_value("factorio", "save_mode", "copy")
	Settings.set_value("factorio", "world_facts", false)  # (world_facts_test's; the game here is a stand-in without a world)
	main = _stand_in_main()
	add_child(main)
	fe = _stand_in("""extends "res://scripts/menu/front_end.gd"
func _show_background(_on: bool) -> void:
	pass
func _show_main_menu(_sub := "") -> void:
	pass
func _server_died() -> void:
	pass
""") as Node
	fe.main = main
	add_child(fe)
	pause = fe.menu_pause
	server = _stand_in_server()
	fe.launcher.queue_free()
	fe.launcher = server
	fe.add_child(server)
	rcon = server.rcon
	Bridge.capture = []
	await _opened_and_closed()
	await _twice()
	await _never()
	await _refused()
	await _answers_lost()
	await _busy()
	await _changes_while_paused()
	await _needed_running()
	await _saves()
	await _leaving()
	await _nothing_heard()
	await _loaded_paused()
	_what_waits()
	check(all_sent.all(func(c: String) -> bool: return c.begins_with("/f3d-pause ")), "only the bridge's own command is sent, never a Lua command: %s" % [all_sent])
	Bridge.capture = null
	Bridge.world_ready = false
	fe.queue_free()
	await get_tree().process_frame
	TestEnv.clean()
	print("menu_pause_test: %d passed, %d failed" % [passes, fails])
	get_tree().quit(1 if fails > 0 else 0)


# --- helpers ---------------------------------------------------------------------------------

## A game played alone, just begun, nothing sent yet.
func play() -> void:
	if fe._esc_menu != null:
		fe._close_esc_menu()
	await rest()
	all_sent.append_array(rcon.sent)
	for key: String in ["others", "lose", "dead"]:
		rcon.set(key, 0)
	rcon.sent.clear()
	rcon.says = ""
	rcon.frames = 1
	rcon.game_paused = false
	bridge_talks = true
	server.running = true
	server.calls.clear()
	server.save_works = true
	server.hosting = {}
	main.events.clear()
	main.hud.said.clear()
	main.world.drawn = true
	fe._clear_overlays()
	fe.state = FrontEndScript.State.PLAYING
	fe.session = "launched"
	Bridge.world_ready = true


func until(what: Callable, most := 8.0) -> bool:
	var end := Time.get_ticks_msec() + int(most * 1000.0)
	while Time.get_ticks_msec() < end:
		if what.call():
			return true
		await get_tree().process_frame
	return false


func seconds(s: float) -> void:
	await get_tree().create_timer(s, true, false, true).timeout


func rest() -> void:
	await until(func() -> bool: return not pause._asking and not pause.paused and pause._released_at == 0)


## Paused by the open menu.
func opened() -> void:
	await play()
	fe._toggle_esc_menu()
	check(await until(func() -> bool: return pause.paused and not pause._asking) and rcon.game_paused, "the menu open: the game is paused")


func runs(what: String, within := 8.0) -> void:
	check(await until(func() -> bool: return not rcon.game_paused and not pause.paused and not pause._asking, within), what + ": the game runs again")
	check(not MomentHold.on and not Bridge.quiet_expected() and not Bridge._sends_held, what + ": the picture, the connection's timeout and what is sent are as before")


# --- the cases -------------------------------------------------------------------------------

func _opened_and_closed() -> void:
	await opened()
	check(rcon.sent == [MENU] and MomentHold.on and Bridge._sends_held and Bridge.quiet_expected(), "opened: the bridge pauses, the picture stands: %s" % [rcon.sent])
	MomentHold.end()  # as a screenshot does when it is taken
	await get_tree().process_frame
	await get_tree().process_frame
	check(MomentHold.on, "a screenshot's end doesn't let the picture go")
	check(Engine.time_scale < 0.01, "paused: the engine's clock stands, and the shaders' with it (%s)" % Engine.time_scale)
	await get_tree().process_frame
	_goes_on_under_the_menu()
	fe._toggle_esc_menu()
	await runs("closed")
	check(rcon.sent == [MENU, OFF], "closed: one command lets it go: %s" % [rcon.sent])
	check(is_equal_approx(Engine.time_scale, 1.0), "let go: the clock runs as before")


## What must not stand with the clock: it takes its frames' length by the wall clock (real_time.gd), and its timers
## ignore the engine's.
func _goes_on_under_the_menu() -> void:
	var real := RealTime.delta(Engine.time_scale / 60.0)
	check(is_equal_approx(real, 1.0 / 60.0), "a frame's length by the wall clock while paused: %s" % real)
	var button_check: float = fe._backdrop_button_check
	fe._refresh_backdrop_button(real)
	check(button_check > fe._backdrop_button_check, "the greyed backdrop button is checked again")
	for path: String in ["fx/ambience", "fx/layered_music", "fx/sfx", "fx/flame_sound", "menu/front_end", "menu/world_facts",
			"menu/backdrop_recorder", "ui/factorio/debug_menu", "ui/factorio/alerts", "ui/factorio/model_preview", "net/bridge", "main"]:
		check(_source(path).contains("RealTime.delta(delta)"), "%s goes on under a paused menu" % path)
	for path: String in ["menu/core_split", "ui/factorio/perf_warning", "menu/shader_refresh"]:
		var source := _source(path)
		check(source.count("Timer.new()") == source.count(".ignore_time_scale = true"), "%s's Timer ignores the slowed clock" % path)
	for path: String in ["main", "fx/event_sounds", "ui/factorio/map_view", "ui/hud", "menu/server_launcher", "menu/front_end", "menu/core_split"]:
		for line: String in _source(path).split("\n"):
			if line.contains("create_timer("):
				check(line.contains("true, false, true)"), "%s: a timer that ignores the slowed clock: %s" % [path, line.strip_edges()])


func _source(path: String) -> String:
	return FileAccess.get_file_as_string("res://scripts/%s.gd" % path)


func _twice() -> void:
	await play()
	fe._toggle_esc_menu()
	fe._toggle_esc_menu()
	await seconds(0.3)
	check(rcon.sent.is_empty(), "Esc twice at once: nothing is sent: %s" % [rcon.sent])
	await play()
	rcon.frames = 25
	fe._toggle_esc_menu()
	await until(func() -> bool: return not rcon.sent.is_empty())
	fe._toggle_esc_menu()
	check(pause._asking, "Esc again before the answer has come")
	await runs("Esc twice")
	check(rcon.sent == [MENU, OFF], "Esc twice: %s" % [rcon.sent])
	await play()
	rcon.frames = 25
	fe._toggle_esc_menu()
	await until(func() -> bool: return not rcon.sent.is_empty())
	fe._toggle_esc_menu()
	fe._toggle_esc_menu()
	await seconds(1.0)
	check(rcon.game_paused and pause.paused, "Esc three times: the menu is open and the game paused")


func _never() -> void:
	for how: String in ["hosted", "joined", "setting", "switch", "loading", "not ready"]:
		await play()
		match how:
			"hosted":
				server.hosting = {"name": "x"}
			"joined":
				fe.session = "address"
			"setting":
				Settings.set_value("interface", "pause_in_menu", false)
			"switch":
				Switches.set_test_args(PackedStringArray(["--pause-in-menu=off"]))
			"loading":
				fe._played_seconds = 0.0
				main.world.drawn = false
			"not ready":
				Bridge.world_ready = false
		fe._toggle_esc_menu()
		await seconds(0.3)
		check(rcon.sent.is_empty() and not pause.paused and not MomentHold.on, "%s: nothing is sent and nothing stands still: %s" % [how, rcon.sent])
		if how == "loading":
			main.world.drawn = true
			check(await until(func() -> bool: return pause.paused), "loaded meanwhile: paused then")
		Settings.reset_value("interface", "pause_in_menu")
		Switches.set_test_args(PackedStringArray())


func _refused() -> void:
	for said: String in ["shared", "resumed", "Unknown command \"f3d-pause\". Type /h or /help for more help about commands.", ""]:
		await play()
		rcon.says = said if said != "" else "already"
		rcon.game_paused = said == ""  # someone's own pause
		fe._toggle_esc_menu()
		await until(func() -> bool: return rcon.sent.size() > 0 and not pause._asking)
		await seconds(1.2)
		check(rcon.sent == [MENU] and not pause.paused and not MomentHold.on and not Bridge.quiet_expected(), "the bridge says %s: not paused by the menu, and not asked again: %s" % [rcon.says, rcon.sent])
		fe._toggle_esc_menu()
		await seconds(0.2)
		check(rcon.sent == [MENU], "and closing leaves the game as it is: %s" % [rcon.sent])


func _answers_lost() -> void:
	await play()
	rcon.lose = 1
	fe._toggle_esc_menu()
	await until(func() -> bool: return rcon.sent.size() >= 2)
	await runs("the answer to the pause got lost")
	await seconds(0.5)
	check(rcon.sent == [MENU, OFF], "let go at once, and not paused again under this menu: %s" % [rcon.sent])
	await opened()
	rcon.dead = 2
	fe._toggle_esc_menu()
	check(await until(func() -> bool: return not main.hud.said.is_empty()) and str(main.hud.said[0]).contains(OFF) and pause.paused,
		"RCON gone: tried again, and the player is told what to type: %s" % [main.hud.said])
	await runs("RCON is back")


func _busy() -> void:
	await play()
	rcon.says = "busy"
	fe._toggle_esc_menu()
	await until(func() -> bool: return rcon.sent.size() > 0 and not pause._asking)
	check(not pause.paused and not MomentHold.on, "busy: it runs on")
	rcon.says = ""
	check(await until(func() -> bool: return pause.paused, 3.0) and rcon.sent == [MENU, MENU], "and is asked again: %s" % [rcon.sent])


func _changes_while_paused() -> void:
	await opened()
	rcon.others = 1
	await runs("someone joins")
	check(rcon.sent.back() == OFF, "let go for them")
	await opened()
	rcon.game_paused = false
	await runs("someone lets it go with a command")
	check(not rcon.sent.has(OFF), "it isn't paused again, and nothing more is needed: %s" % [rcon.sent])
	await opened()
	Settings.set_value("interface", "pause_in_menu", false)
	await runs("the setting turned off under the menu", 1.0)
	Settings.reset_value("interface", "pause_in_menu")
	await opened()
	server.saving = 1  # Save game into the played copy: the server runs for it, then is paused again
	rcon.game_paused = false
	fe._toggle_esc_menu()
	await seconds(0.3)
	check(not rcon.sent.has(OFF), "closed while the copy is saved: it waits for the save")
	rcon.game_paused = true
	server.saving = 0
	await runs("the save is written")
	await opened()
	server.running = false
	check(await until(func() -> bool: return not pause.paused) and not MomentHold.on and not Bridge._sends_held, "the server has died: nothing stands still")


func _needed_running() -> void:
	await opened()
	rcon.frames = 25
	fe._toggle_esc_menu()
	await until(func() -> bool: return rcon.sent.has(OFF))
	fe._toggle_esc_menu()
	check(await until(func() -> bool: return rcon.game_paused and pause.paused, 1.5), "opened again while it is let go: paused again without a wait: %s" % [rcon.sent])
	await opened()
	pause.let_run()
	await runs("the player's own Factorio joins")
	await seconds(0.3)
	check(not rcon.game_paused and fe._esc_menu != null, "and it runs on behind this menu")
	# "Recommended" measures what this PC manages: with the game running, also when the window is closed meanwhile.
	await opened()
	var window: Control = SettingsWindow.new()
	window.in_game = true
	window.run_game = pause.run_under_menu
	add_child(window)
	var button := Button.new()
	window.add_child(button)
	window._recommend(button)
	await runs("measuring under the menu")
	window.queue_free()
	check(await until(func() -> bool: return pause.paused, 3.0) and pause._jobs == 0, "the settings closed: paused again")


func _saves() -> void:
	await opened()
	server.save_path = "World.zip"
	server.save_works = false
	fe._save_game()
	await until(func() -> bool: return not server.calls.is_empty() and fe._progress.is_empty())
	check(server.calls == [["save", false]], "Save game (a copy): the game runs for it: %s" % [server.calls])
	check(await until(func() -> bool: return pause.paused), "it failed and the menu is still open: paused again")
	server.save_works = true
	fe._clear_overlays()
	fe._save_game_as("Other")
	await until(func() -> bool: return server.calls.size() == 2 and fe._progress.is_empty())
	check(server.calls[1] == ["save_as", false] and fe._esc_menu == null, "Save as too, and the menu closes: %s" % [server.calls])
	await runs("saved")


func _leaving() -> void:
	await opened()
	rcon.frames = 10
	await fe._leave_game(true)
	check(server.calls == [["stop", true, false]] and rcon.sent.back() == OFF, "Exit to menu: the game runs before the server is told to save and quit: %s" % [server.calls])
	await runs("left")
	await opened()
	rcon.frames = 10
	await fe._switch_to_save("Another.zip", true)
	check(server.calls.has(["stop", true, false]), "Load game from the game: the same: %s" % [server.calls])
	await opened()
	rcon.dead = 1000
	server.running = false
	await fe._leave_game(false)
	check(not pause.paused and not MomentHold.on and not Bridge._sends_held, "the server gone: left without waiting for it")


func _nothing_heard() -> void:
	await opened()
	bridge_talks = false
	fe._toggle_esc_menu()
	check(await until(func() -> bool: return rcon.sent.count(OFF) >= 2), "let go, but nothing comes from the bridge: said again: %s" % [rcon.sent])
	bridge_talks = true
	await rest()
	var n: int = rcon.sent.size()
	await seconds(2.3)
	check(rcon.sent.size() == n, "until it is heard: %s" % [rcon.sent])


## A world saved while paused: its bridge never answers the client.
func _loaded_paused() -> void:
	await play()
	rcon.game_paused = true
	fe.state = FrontEndScript.State.MENU
	pause.wake_loaded(1000)
	check(rcon.sent.is_empty(), "waiting for the welcome: not at once")
	rcon.lose = 1
	pause.wake_loaded(3100)
	await until(func() -> bool: return not pause._asking)
	pause.wake_loaded(3200)
	await until(func() -> bool: return not pause._asking)
	pause.wake_loaded(3300)
	check(rcon.sent == [OFF, OFF] and not rcon.game_paused, "nothing for 3 s: let go, until that was answered: %s" % [rcon.sent])


func _what_waits() -> void:
	Bridge.capture = []
	Bridge.hold_sends(true)
	for t: String in ["hello", "ups", "bre", "gre", "sub", "rate", "nack", "bfar"]:
		Bridge.send({"t": t})
	var went: Array = Bridge.capture.map(func(line: String) -> String: return str(JSON.parse_string(line)["t"]))
	check(went == ["sub", "rate", "nack", "bfar"], "while paused only what is sent on a change goes out: %s" % [went])
	Bridge.connected = true
	Bridge.hold_sends(false)
	Bridge.connected = false
	check(Bridge.capture.size() == 5 and str(Bridge.capture.back()).contains("hello"), "and a hello at once after it")
