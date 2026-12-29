extends Node
## Q24 & Q25: autosave saving rules (--autosave-save=old) and direct in-game Load game
## (--load-direct=off), tested headless against stand-in Main / ServerLauncher nodes.

const TestEnv := preload("res://tests/test_env.gd")
const FrontEndScript := preload("res://scripts/menu/front_end.gd")
const ServerLauncher := preload("res://scripts/menu/server_launcher.gd")
const Saves := preload("res://scripts/menu/saves.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const Switches := preload("res://scripts/switches.gd")
const Programs := preload("res://scripts/menu/programs.gd")
const SaveFiles := preload("res://scripts/menu/save_files.gd")
const AutosaveIndicator := preload("res://scripts/ui/factorio/autosave_indicator.gd")

var passes := 0
var fails := 0


func check(cond: bool, msg: String) -> void:
	if cond:
		passes += 1
	else:
		fails += 1
		print("FAIL: %s" % msg)


func _write(path: String, text: String) -> void:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string(text)
	f.close()


func _remove_tree(path: String) -> void:
	if not DirAccess.dir_exists_absolute(path):
		return
	for f in DirAccess.get_files_at(path):
		DirAccess.remove_absolute(path.path_join(f))
	for d in DirAccess.get_directories_at(path):
		_remove_tree(path.path_join(d))
	DirAccess.remove_absolute(path)


func _make_standin_main() -> Node:
	var s := GDScript.new()
	s.source_code = """extends Node3D
var messages: Array = []
var events: Array = []
var input_enabled := true
var hud = null
var addons = null
var world = null
var rig = null
var avatar = null
var backdrop_recorder = null

class FakeHud extends Node:
	var messages: Array = []
	var ui = null
	func show_message(t: String) -> void:
		messages.append(t)

class FakeUi extends RefCounted:
	var model = null
	var show_factorio := Callable()
	var show_model_packs := Callable()
	func escape() -> bool:
		return false

class FakeModel extends RefCounted:
	var players: Dictionary = {}

func _init() -> void:
	hud = FakeHud.new()
	hud.ui = FakeUi.new()
	hud.ui.model = FakeModel.new()
	messages = hud.messages

func start_game() -> void:
	events.append("start_game")

func end_game() -> void:
	events.append("end_game")

func set_game_input(on: bool) -> void:
	input_enabled = on

func loaded_chunks() -> int:
	return 0
"""
	s.reload()
	return s.new()


func _make_standin_launcher(data_dir_path: String) -> Node:
	var s := GDScript.new()
	s.source_code = """extends "res://scripts/menu/server_launcher.gd"
var running := true
var rcon_open := true
var calls: Array = []

class FakeRcon extends "res://scripts/menu/rcon.gd":
	var opened := true
	func is_open() -> bool:
		return opened
	func close() -> void:
		opened = false

func _init() -> void:
	rcon = FakeRcon.new()

func is_running() -> bool:
	return running

func start(path: String, host := {}, exact_mods := false) -> bool:
	calls.append(["start", path.get_file(), exact_mods])
	init_save_target(path)
	running = true
	udp_port = 34510
	client_port = 34513
	return true

func save() -> bool:
	if not autosave_save_old() and is_autosave_session():
		if save_target_name == "":
			error = Saves.CANT_SAVE_OVER_AUTOSAVES
			return false
		return await save_as(save_target_name, save_target_path)
	calls.append(["save", save_path.get_file()])
	return true

func save_as(save_name: String, dest_path := "") -> bool:
	if not autosave_save_old() and Saves.is_autosave_name(save_name):
		error = Saves.CANT_SAVE_OVER_AUTOSAVES
		return false
	calls.append(["save_as", save_name, dest_path.get_file() if dest_path != "" else ""])
	return true

func stop(save_first: bool) -> void:
	calls.append(["stop", save_first, save_path.get_file(), save_target_name])
	running = false
"""
	s.reload()
	var inst: Node = s.new()
	inst.data_dir = data_dir_path
	return inst


## The real stop() with a program that only waits as Factorio; `on_quit` is what it does when it is told to /quit.
func _make_quitting_launcher(data_dir_path: String) -> Node:
	var s := GDScript.new()
	s.source_code = """extends "res://scripts/menu/server_launcher.gd"
var asked: Array = []
var said: Array = []
var on_quit := Callable()
var cant_save := ""

class FakeRcon extends "res://scripts/menu/rcon.gd":
	func is_open() -> bool:
		return true

func _init() -> void:
	rcon = FakeRcon.new()
	progress.connect(func(text: String, _f: float) -> void: said.append(text))

func _run_rcon_retry(command: String, _timeout_msec := 0) -> String:
	asked.append(command)
	if command == "/quit":
		on_quit.call()
	return ""

func save_as(save_name: String, _dest_path := "") -> bool:
	asked.append("save as " + save_name)
	error = cant_save
	return cant_save == ""
"""
	s.reload()
	var l: Node = s.new()
	l.data_dir = data_dir_path
	return l


func _run_sleeper(l: Node) -> void:
	l.pid = Programs.start("powershell.exe", ["-NoProfile", "-NonInteractive", "-Command", "Start-Sleep 60"]) if OS.get_name() == "Windows" \
		else Programs.start("/bin/sh", ["-c", "exec sleep 60"])


## Always play a copy: leaving waits for a save that is still being written, and says it when it came to nothing.
func _stopping(saves_dir: String, data_dir: String) -> void:
	var path := saves_dir.path_join("Slow.zip")
	var half := saves_dir.path_join("Slow.tmp.zip")
	var l := _make_quitting_launcher(data_dir)
	add_child(l)
	l.quit_timeout_msec = 700
	_write(path, "as it was")
	_age(path)
	l.init_save_target(path)
	_run_sleeper(l)
	l.on_quit = func() -> void:
		var f := FileAccess.open(half, FileAccess.WRITE)
		for i in 10:  # (2 s, well over the 0.7 it may stand still)
			f.store_string("more of it ")
			f.flush()
			await get_tree().create_timer(0.2).timeout
		f.close()
		DirAccess.rename_absolute(half, path)
		Programs.stop(l.pid)
	await l.stop(true)
	check(FileAccess.get_file_as_string(path) == "more of it ".repeat(10), "quit: waited for while the save grows: %s" % FileAccess.get_file_as_string(path).left(40))
	check(l.said.any(func(t: String) -> bool: return t.contains("Factorio") and t.contains("\"Slow\"")), "quit: it says what it waits for: %s" % [l.said])
	check(SaveFiles.unsaved() == "", "quit: saved, so nothing to say: " + SaveFiles.unsaved())

	# It writes nothing at all: ended after the wait as ever, and it is said at the next start.
	_age(path)
	_run_sleeper(l)
	l.on_quit = func() -> void: pass
	var began := Time.get_ticks_msec()
	await l.stop(true)
	check(Time.get_ticks_msec() - began < 15000 and not l.is_running(), "quit: a Factorio that writes nothing is ended")
	check(SaveFiles.unsaved().contains("\"Slow\" could not be saved: Factorio didn't write the save"), "quit: and it is written down: " + SaveFiles.unsaved())
	SaveFiles.unsaved_told()

	# It never comes to an end: the upper limit.
	l.quit_limit_msec = 2000
	_age(path)
	_run_sleeper(l)
	var going := [true]
	l.on_quit = func() -> void:
		var f := FileAccess.open(half, FileAccess.WRITE)
		while going[0]:
			f.store_string("on and on ")
			f.flush()
			await get_tree().create_timer(0.1).timeout
		f.close()
	began = Time.get_ticks_msec()
	await l.stop(true)
	going[0] = false
	check(Time.get_ticks_msec() - began < 15000 and not l.is_running() and SaveFiles.unsaved().contains("still writing"), "quit: not for ever: " + SaveFiles.unsaved())
	SaveFiles.unsaved_told()
	await get_tree().create_timer(0.3).timeout

	# Started from an autosave: it goes into the world's own save, and when that fails it is said.
	var auto := saves_dir.path_join("_autosave3.zip")
	_write(auto, "the autosave")
	l.init_save_target(auto, {"name": "Slow", "path": path})
	l.asked.clear()
	l.cant_save = "The server didn't save (no room)"
	_run_sleeper(l)
	await l.stop(true)
	check(l.asked == ["save as Slow"] and FileAccess.get_file_as_string(auto) == "the autosave", "autosave: saved under the world's name, never into the autosave: %s" % [l.asked])
	check(SaveFiles.unsaved().contains("The last minutes of \"Slow\" could not be saved: the server didn't save (no room).") and SaveFiles.unsaved().contains("Your save from "),
		"autosave: it couldn't be saved, and that is written down: " + SaveFiles.unsaved())
	# In a game started right away it is a line there, once.
	var game := _make_standin_main()
	add_child(game)
	var fe := _make_front_end(game, _make_standin_launcher(data_dir))
	await get_tree().process_frame
	fe._show_main_menu()
	fe.state = FrontEndScript.State.PLAYING
	for i in 3:
		await get_tree().process_frame
	check(game.messages.size() == 1 and str(game.messages[0]).contains("\"Slow\"") and SaveFiles.unsaved() == "", "a game is on: a line in it, once: %s" % [game.messages])
	fe.queue_free()
	game.queue_free()
	l.cant_save = ""
	_run_sleeper(l)
	await l.stop(true)
	check(SaveFiles.unsaved() == "", "autosave: saved, nothing to say")
	l.queue_free()
	await get_tree().process_frame


## As if saved an hour ago: its time tells whether it was written since.
func _age(path: String) -> void:
	var out: Array = []
	if OS.get_name() == "Windows":
		OS.execute("powershell.exe", ["-NoProfile", "-NonInteractive", "-Command", "(Get-Item -LiteralPath '%s').LastWriteTime = (Get-Date).AddHours(-1)" % path], out)
	else:
		OS.execute("/bin/sh", ["-c", "touch -t 202601010000 '%s'" % path], out)


func _make_front_end(main_node: Node, fake_launcher: Node) -> Node:
	var fe: Node = FrontEndScript.new()
	fe.main = main_node
	add_child(fe)
	fe.launcher.queue_free()
	fe.launcher = fake_launcher
	fe.add_child(fake_launcher)
	return fe


func _ready() -> void:
	TestEnv.isolate("q24-q25")
	call_deferred("_run")


func _run() -> void:
	var tmp := OS.get_temp_dir().replace("\\", "/").path_join("zenith-tests/q24-q25-%d" % OS.get_process_id())
	_remove_tree(tmp)
	var saves_dir := tmp.path_join("saves")
	var data_dir := tmp.path_join("data")
	var data_saves := data_dir.path_join("saves")
	DirAccess.make_dir_recursive_absolute(saves_dir)
	DirAccess.make_dir_recursive_absolute(data_saves)
	Settings.set_value("factorio", "saves", saves_dir)
	Settings.set_value("factorio", "server_data", data_dir)
	Settings.set_value("factorio", "save_mode", "copy")  # played in place: world_save_test.gd

	# --- Q24: autosave name detection & origin tracking ---
	check(Saves.is_autosave_name("_autosave1"), "Q24: _autosave1 is autosave")
	check(Saves.is_autosave_name("C:/foo/saves/_autosave2.zip"), "Q24: path _autosave2.zip is autosave")
	check(Saves.is_autosave_name("_autosave-platform-1-to-vulcanus.zip"), "Q24: platform autosave is autosave")
	check(Saves.is_autosave_name("_autosave1 (2).zip"), "Q24: copied _autosave1 (2) is autosave")
	check(Saves.is_autosave_name("_AUTOSAVE3"), "Q24: case-insensitive _AUTOSAVE3 is autosave")
	check(not Saves.is_autosave_name("MyBase.zip"), "Q24: MyBase is not autosave")
	check(not Saves.is_autosave_name("my_autosave_backup"), "Q24: my_autosave_backup is not autosave")

	var orig_path := saves_dir.path_join("Space Age/MyBase.zip")
	var auto1_data := data_saves.path_join("_autosave1.zip")
	var auto1_copy := saves_dir.path_join("_autosave1 (2).zip")
	var auto1_foreign := saves_dir.path_join("_autosave1.zip")
	var auto2_unknown := saves_dir.path_join("_autosave2.zip")
	_write(orig_path, "original base zip bytes")
	_write(auto1_data, "autosave1 exact payload 12345")
	_write(auto1_copy, "autosave1 exact payload 12345")
	_write(auto1_foreign, "different playthrough autosave with different byte length!!!!")
	_write(auto2_unknown, "never seen before autosave")

	Saves.record_autosave_origin(auto1_data, "MyBase", orig_path, data_dir)
	var hit_exact := Saves.lookup_autosave_origin(auto1_data, data_dir)
	check(str(hit_exact.get("name", "")) == "MyBase" and str(hit_exact.get("path", "")).ends_with("Space Age/MyBase.zip"),
		"Q24: exact autosave path resolves to origin: %s" % [hit_exact])
	var hit_copy := Saves.lookup_autosave_origin(auto1_copy, data_dir)
	check(str(hit_copy.get("name", "")) == "MyBase",
		"Q24: copied autosave (_autosave1 (2)) with same size resolves to origin: %s" % [hit_copy])
	var miss_foreign := Saves.lookup_autosave_origin(auto1_foreign, data_dir)
	check(miss_foreign.is_empty(),
		"Q24: unrelated _autosave1 with different size does NOT match MyBase: %s" % [miss_foreign])
	var miss_unknown := Saves.lookup_autosave_origin(auto2_unknown, data_dir)
	check(miss_unknown.is_empty(), "Q24: unknown _autosave2 returns empty origin")

	# record_autosave & record_session_autosaves find autosaves beside save_path (where Factorio 2.1 headless writes them)
	var beside_auto := orig_path.get_base_dir().path_join("_autosave0.zip")
	_write(beside_auto, "beside save_path autosave payload 999")
	var rec_launcher := ServerLauncher.new()
	rec_launcher.data_dir = data_dir
	rec_launcher.init_save_target(orig_path)
	rec_launcher._session_started = int(Time.get_unix_time_from_system()) - 2
	rec_launcher.record_autosave("_autosave0")
	var hit_beside := Saves.lookup_autosave_origin(beside_auto, data_dir)
	check(str(hit_beside.get("name", "")) == "MyBase" and str(hit_beside.get("path", "")).ends_with("Space Age/MyBase.zip"),
		"Q24: record_autosave finds _autosave0 beside save_path and records MyBase: %s" % [hit_beside])
	var beside_auto4 := orig_path.get_base_dir().path_join("_autosave4.zip")
	_write(beside_auto4, "session scan autosave payload 444")
	rec_launcher.record_session_autosaves()
	var hit_scan := Saves.lookup_autosave_origin(beside_auto4, data_dir)
	check(str(hit_scan.get("name", "")) == "MyBase",
		"Q24: record_session_autosaves finds _autosave4 beside save_path: %s" % [hit_scan])
	rec_launcher.free()

	# Safe target path never writes outside saves_dir
	var outside := ServerLauncher._safe_target_path("MyBase", "D:/elsewhere/Factorio/saves/MyBase.zip")
	check(outside == "" and ServerLauncher._safe_target_path("MyBase") == saves_dir.path_join("MyBase.zip"),
		"Q24: an origin outside saves_dir is never taken for the save of that name in it: %s" % outside)
	var strange := ServerLauncher.new()
	strange.data_dir = data_dir
	strange.init_save_target(saves_dir.path_join("_autosave7.zip"), {"name": "MyBase", "path": "D:/elsewhere/Factorio/saves/MyBase.zip"})
	check(strange.needs_save_name() and strange.save_target_path == "", "Q24: such an autosave asks for a name")
	strange.free()
	var inside := ServerLauncher._safe_target_path("MyBase", orig_path)
	check(inside == orig_path.simplify_path(),
		"Q24: subfolder origin inside saves_dir is preserved: %s" % inside)

	# AutosaveIndicator emits autosave_finished for fast single-poll and multi-poll saves
	var ind := AutosaveIndicator.new()
	var finished_names: Array = []
	ind.autosave_finished.connect(func(n: String) -> void: finished_names.append(n))
	ind.feed("62.124 Info AppManager.cpp:335: Saving to _autosave1 (blocking).\n62.207 Info AppManagerStates.cpp:2131: Saving finished\n", 1000)
	ind.feed("120.0 Info AppManager.cpp:335: Saving to _autosave2 (blocking).\n", 2000)
	ind.feed("120.5 Info AppManagerStates.cpp:2131: Saving finished\n", 2500)
	ind.feed("180.0 Info AppManager.cpp:335: Saving to _autosave3 (blocking).\n180.1 Error Saving failed\n", 3000)
	check(finished_names == ["_autosave1", "_autosave2"],
		"Q24: AutosaveIndicator emits autosave_finished for finished autosaves only: %s" % [finished_names])
	ind.free()

	# --- Q24 FrontEnd flows ---
	Switches.set_test_args(PackedStringArray())
	var main1 := _make_standin_main()
	add_child(main1)
	var fake1 := _make_standin_launcher(data_dir)
	var fe1 := _make_front_end(main1, fake1)
	await get_tree().process_frame

	# 1) Known-origin autosave: Save game writes over original save MyBase, not _autosave1
	fe1.state = FrontEndScript.State.PLAYING
	fe1.session = "launched"
	fake1.init_save_target(auto1_copy)
	check(fake1.is_autosave_session() and fake1.save_target_name == "MyBase" and not fake1.needs_save_name(),
		"Q24: known-origin autosave resolves target MyBase")
	fe1._toggle_esc_menu()
	var save_btn := fe1._esc_menu.find_child("SaveGame", true, false) as Button
	check(save_btn != null and save_btn.tooltip_text.contains("MyBase") and save_btn.tooltip_text.contains("_autosave1"),
		"Q24: Esc Save game tooltip names original save: %s" % (save_btn.tooltip_text if save_btn != null else "<null>"))
	await fe1._save_game()
	check(fake1.calls == [["save_as", "MyBase", "MyBase.zip"]] and main1.messages == ["Saved MyBase"],
		"Q24: Save game on known-origin autosave writes to MyBase, not _autosave1: calls=%s msgs=%s" % [fake1.calls, main1.messages])

	# 2) Unknown-origin autosave: Save game asks with name field, rejects _autosave*, adopts chosen name
	fake1.calls.clear()
	main1.messages.clear()
	fake1.init_save_target(auto2_unknown)
	check(fake1.needs_save_name(), "Q24: unknown-origin autosave needs_save_name")
	fe1._toggle_esc_menu()
	save_btn = fe1._esc_menu.find_child("SaveGame", true, false) as Button
	check(save_btn != null and save_btn.tooltip_text.contains("Choose a save name"),
		"Q24: unknown-origin Save game tooltip prompts for name: %s" % (save_btn.tooltip_text if save_btn != null else "<null>"))
	fe1._save_game()
	await get_tree().process_frame
	var save_as_overlay: Control = fe1._overlays.back() if not fe1._overlays.is_empty() else null
	check(save_as_overlay != null and save_as_overlay.name == "SaveAs",
		"Q24: Save game on unknown-origin autosave opens SaveAs dialog")
	var name_edit := save_as_overlay.find_child("SaveName", true, false) as LineEdit
	var confirm_btn := save_as_overlay.find_child("SaveAsConfirm", true, false) as Button
	check(name_edit != null and name_edit.text == "",
		"Q24: unknown-origin Save game dialog starts with empty name field (got '%s')" % (name_edit.text if name_edit != null else "<null>"))
	# Trying an _autosave* name must be blocked (Factorio 2.1 cant-save-over-autosaves)
	name_edit.text = "_autosave3"
	confirm_btn.pressed.emit()
	await get_tree().process_frame
	check(fake1.calls.is_empty() and fe1._overlays.size() == 2,
		"Q24: _autosave3 rejected with message box, no save_as called: calls=%s overlays=%d" % [fake1.calls, fe1._overlays.size()])
	fe1._pop_overlay()  # dismiss cant-save-over-autosaves message
	# Entering a valid name saves and adopts it for subsequent Save game clicks
	name_edit.text = "FactoryNew"
	confirm_btn.pressed.emit()
	await get_tree().process_frame
	await get_tree().process_frame
	check(fake1.calls == [["save_as", "FactoryNew", ""]] and fake1.save_target_name == "FactoryNew" and not fake1.needs_save_name(),
		"Q24: valid name saved and adopted as session target: calls=%s target=%s" % [fake1.calls, fake1.save_target_name])
	# Next Save game writes directly to FactoryNew
	fake1.calls.clear()
	await fe1._save_game()
	check(fake1.calls == [["save_as", "FactoryNew", "FactoryNew.zip"]],
		"Q24: subsequent Save game writes directly to adopted FactoryNew: %s" % [fake1.calls])

	# 3) _ask_save on unknown-origin autosave offers Save as... and runs continuation without overwriting autosave
	fake1.calls.clear()
	fake1.init_save_target(auto2_unknown)
	var ask_results: Array = []
	fe1._ask_save("Exit to menu", func(sv: bool) -> void: ask_results.append(sv))
	await get_tree().process_frame
	var ask_overlay: Control = fe1._overlays.back()
	var ask_confirm := ask_overlay.find_child("SaveConfirm", true, false) as Button
	check(ask_confirm != null and ask_confirm.text == "Save as…",
		"Q24: _ask_save on unknown autosave offers 'Save as…' (got '%s')" % (ask_confirm.text if ask_confirm != null else "<null>"))
	ask_confirm.pressed.emit()
	await get_tree().process_frame
	var ask_save_as: Control = fe1._overlays.back()
	check(ask_save_as != null and ask_save_as.name == "SaveAs", "Q24: Save as… opens SaveAs dialog")
	(ask_save_as.find_child("SaveName", true, false) as LineEdit).text = "SavedOnExit"
	(ask_save_as.find_child("SaveAsConfirm", true, false) as Button).pressed.emit()
	await get_tree().process_frame
	await get_tree().process_frame
	check(fake1.calls == [["save_as", "SavedOnExit", ""]] and ask_results == [false],
		"Q24: Save-as-on-exit saves SavedOnExit then stops without /quit overwriting autosave: calls=%s res=%s" % [fake1.calls, ask_results])

	# 4) --autosave-save=old restores old behavior
	Switches.set_test_args(PackedStringArray(["--autosave-save=old"]))
	fake1.calls.clear()
	fake1.init_save_target(auto2_unknown)
	check(not fake1.needs_save_name(), "Q24 old: needs_save_name is false with --autosave-save=old")
	await fe1._save_game()
	check(fake1.calls == [["save", "_autosave2.zip"]],
		"Q24 old: Save game overwrites _autosave2.zip directly: %s" % [fake1.calls])
	fe1.queue_free()
	main1.queue_free()
	await get_tree().process_frame

	# --- Q25: direct in-game Load game vs --load-direct=off ---
	var alpha_path := saves_dir.path_join("alpha.zip")
	var beta_path := saves_dir.path_join("beta.zip")
	_write(alpha_path, "alpha")
	_write(beta_path, "beta")

	# 1) Default (--load-direct on), launched server
	Switches.set_test_args(PackedStringArray())
	var main2 := _make_standin_main()
	add_child(main2)
	var fake2 := _make_standin_launcher(data_dir)
	var fe2 := _make_front_end(main2, fake2)
	await get_tree().process_frame
	fe2.state = FrontEndScript.State.PLAYING
	fe2.session = "launched"
	fake2.init_save_target(alpha_path)
	fe2._toggle_esc_menu()
	var load_btn := fe2._esc_menu.find_child("LoadGame", true, false) as Button
	check(load_btn != null, "Q25: Esc menu has LoadGame button")
	load_btn.pressed.emit()
	await get_tree().process_frame
	check(fe2.state == FrontEndScript.State.PLAYING and fe2._page == null and fe2._background == null
		and fe2._worlds_in_game and fe2._worlds_root != null and fe2._worlds_root.name == "Worlds",
		"Q25: Load game opens Worlds overlay over running game with no main menu or background")
	# Back returns to Esc menu without ending the game
	fe2._pop_overlay()
	await get_tree().process_frame
	check(fe2.state == FrontEndScript.State.PLAYING and main2.events.is_empty() and fake2.calls.is_empty()
		and not fe2._worlds_in_game and fe2._worlds_root == null,
		"Q25: closing in-game Load game overlay leaves current game untouched")
	# Open again, select beta.zip, click Load -> AskSave -> Don't save -> switches directly
	fe2._show_worlds("load", true)
	await get_tree().process_frame
	var beta_idx := -1
	var alpha_idx := -1
	for i in fe2._saves.size():
		if str(fe2._saves[i].get("name", "")) == "beta":
			beta_idx = i
		elif str(fe2._saves[i].get("name", "")) == "alpha":
			alpha_idx = i
	check(beta_idx >= 0 and alpha_idx >= 0, "Q25: alpha and beta listed in in-game Worlds")
	fe2._selected = alpha_idx
	fe2._fill_details()
	var del_btn := fe2._worlds_root.find_child("Delete", true, false) as Button
	check(del_btn != null and del_btn.disabled, "Q25: Delete disabled for currently running save alpha")
	fe2._selected = beta_idx
	fe2._fill_details()
	(fe2._worlds_root.find_child("Load", true, false) as Button).pressed.emit()
	await get_tree().process_frame
	var load_ask: Control = fe2._overlays.back()
	check(load_ask != null and load_ask.name == "AskSave", "Q25: clicking Load asks whether to save current game")
	(load_ask.find_child("DontSave", true, false) as Button).pressed.emit()
	await get_tree().process_frame
	await get_tree().process_frame
	check(fe2.state == FrontEndScript.State.CONNECTING
		and fe2._page == null and fe2._background == null
		and not fe2._progress.is_empty()
		and main2.events == ["end_game", "start_game"]
		and fake2.calls == [["stop", false, "alpha.zip", "alpha"], ["start", "beta.zip", false]],
		"Q25: direct load stops old server, starts beta.zip, enters CONNECTING with loading screen and zero main-menu visit: state=%s page=%s bg=%s events=%s calls=%s" % [
			fe2.state, fe2._page, fe2._background, main2.events, fake2.calls])
	Bridge.disconnect_from()
	fe2.queue_free()
	main2.queue_free()
	await get_tree().process_frame

	# 2) Direct load with Save and load
	var main3 := _make_standin_main()
	add_child(main3)
	var fake3 := _make_standin_launcher(data_dir)
	var fe3 := _make_front_end(main3, fake3)
	await get_tree().process_frame
	fe3.state = FrontEndScript.State.PLAYING
	fe3.session = "launched"
	fake3.init_save_target(alpha_path)
	fe3._switch_to_save(beta_path, true, true)
	await get_tree().process_frame
	await get_tree().process_frame
	check(fe3.state == FrontEndScript.State.CONNECTING and fe3._page == null and fe3._background == null
		and fake3.calls == [["stop", true, "alpha.zip", "alpha"], ["start", "beta.zip", true]],
		"Q25: direct load with save_current=true and exact_mods=true forwards both without visiting menu: %s" % [fake3.calls])
	Bridge.disconnect_from()
	fe3.queue_free()
	main3.queue_free()
	await get_tree().process_frame

	# 3) Direct load from external/hybrid session (session == "address")
	var main4 := _make_standin_main()
	add_child(main4)
	var fake4 := _make_standin_launcher(data_dir)
	fake4.running = false
	var fe4 := _make_front_end(main4, fake4)
	await get_tree().process_frame
	fe4.state = FrontEndScript.State.PLAYING
	fe4.session = "address"
	fe4.session_address = "127.0.0.1:34200"
	fe4._show_worlds("load", true)
	await get_tree().process_frame
	var ext_note := fe4._worlds_root.find_child("ExternalLoadNote", true, false) as Label
	check(ext_note != null and ext_note.text.contains("Ctrl+F9"),
		"Q25 hybrid: in-game Load shows note about Factorio window (Ctrl+F9)")
	fe4._switch_to_save(beta_path, false, false)
	await get_tree().process_frame
	await get_tree().process_frame
	check(fe4.state == FrontEndScript.State.CONNECTING and fe4._page == null and fe4._background == null
		and fe4.session == "launched"
		and main4.events == ["end_game", "start_game"]
		and fake4.calls == [["start", "beta.zip", false]],
		"Q25 hybrid: direct load disconnects external bridge and launches beta.zip without menu: events=%s calls=%s" % [main4.events, fake4.calls])
	Bridge.disconnect_from()
	fe4.queue_free()
	main4.queue_free()
	await get_tree().process_frame

	# 4) --load-direct=off restores old behavior (leaves to main menu first, then Worlds as _page)
	Switches.set_test_args(PackedStringArray(["--load-direct=off"]))
	var main5 := _make_standin_main()
	add_child(main5)
	var fake5 := _make_standin_launcher(data_dir)
	var fe5 := _make_front_end(main5, fake5)
	await get_tree().process_frame
	fe5.state = FrontEndScript.State.PLAYING
	fe5.session = "launched"
	fake5.init_save_target(alpha_path)
	fe5._toggle_esc_menu()
	(fe5._esc_menu.find_child("LoadGame", true, false) as Button).pressed.emit()
	await get_tree().process_frame
	var old_ask: Control = fe5._overlays.back()
	check(old_ask != null and old_ask.name == "AskSave", "Q25 old: --load-direct=off asks to save before Worlds")
	(old_ask.find_child("DontSave", true, false) as Button).pressed.emit()
	await get_tree().process_frame
	await get_tree().process_frame
	check(fe5.state == FrontEndScript.State.MENU and fe5._page != null and fe5._page.name == "Worlds"
		and not fe5._worlds_in_game and main5.events == ["end_game"],
		"Q25 old: --load-direct=off leaves to main menu first then shows Worlds page: state=%s page=%s" % [
			fe5.state, fe5._page.name if fe5._page != null else "<null>"])
	fe5.queue_free()
	main5.queue_free()
	await get_tree().process_frame

	# --- Q26: a start right after a stop waits for the folder lock (--server-lock-wait=off = before) ---
	var lock_s := GDScript.new()
	lock_s.source_code = """extends "res://scripts/menu/server_launcher.gd"
var free_at := 0
func _locked() -> bool:
	return Time.get_ticks_msec() < free_at
func _prepare() -> bool:
	# Only the lock check of the real one: the rest links the bridge and must not run in a test.
	_data = _data_dir()
	error = ""
	if _locked():
		error = "Another Factorio is using the server folder %s." % _data
		return false
	return true
"""
	lock_s.reload()
	var fake_exe := tmp.path_join("fake-factorio.exe")
	_write(fake_exe, "x")
	Settings.set_value("factorio", "executable", fake_exe)
	for wait_on in [true, false]:
		Switches.set_test_args(PackedStringArray([] if wait_on else ["--server-lock-wait=off"]))
		var lk: Node = lock_s.new()
		lk.data_dir = data_dir
		add_child(lk)
		lk.free_at = Time.get_ticks_msec() + 1200  # the old server's lock goes 1.2 s from now
		var ok_lk: bool = await lk.start(tmp.path_join("nonexistent.zip"))
		var msg: String = lk.error
		check(not ok_lk, "Q26: start on a missing save fails (%s)" % msg)
		if wait_on:
			check(not msg.contains("Another Factorio"), "Q26: start waits for the lock to go, no 'Another Factorio' error: %s" % msg)
		else:
			check(msg.contains("Another Factorio"), "Q26 old: --server-lock-wait=off fails on a held lock: %s" % msg)
		lk.free_at = Time.get_ticks_msec() + 200000
		check(not await lk.wait_unlocked(300), "Q26: wait_unlocked gives up after its timeout")
		lk.free_at = 0
		check(await lk.wait_unlocked(300), "Q26: wait_unlocked true once the lock is free")
		lk.queue_free()
	Switches.reset_cache()
	Settings.reset_value("factorio", "executable")
	await _stopping(saves_dir, data_dir)

	Switches.reset_cache()
	Settings.reset_value("factorio", "saves")
	Settings.reset_value("factorio", "server_data")
	_remove_tree(tmp)
	print("autosave_direct_load_test: %d passed, %d failed" % [passes, fails])
	get_tree().quit(1 if fails > 0 else 0)
