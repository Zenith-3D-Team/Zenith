extends Node
## Worlds played in place (world_save.gd, front_end.gd; docs/SAVES-IN-PLACE.md), headless: the real menu and its windows, a
## stand-in for the server. Every way of saving must ask before it writes over the player's save, and none may touch it
## when it is cancelled or goes wrong. The files themselves: save_files_test.gd; real Factorio: tools/saves_in_place_check.py.

const TestEnv := preload("res://tests/test_env.gd")
const FrontEndScript := preload("res://scripts/menu/front_end.gd")
const Files := preload("res://scripts/menu/save_files.gd")
const Saves := preload("res://scripts/menu/saves.gd")
const Paths := preload("res://scripts/menu/paths.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const Kit := preload("res://scripts/ui/factorio/kit.gd")
const Programs := preload("res://scripts/menu/programs.gd")
const WorldFacts := preload("res://scripts/menu/world_facts.gd")
const WorldMods := preload("res://scripts/menu/world_mods.gd")
const ModChoices := preload("res://scripts/menu/mod_choices.gd")

var passes := 0
var fails := 0
var base := ""
var theirs := ""  # Factorio's saves folder
var mine := ""  # Zenith's
var data := ""
var fe: Node = null
var server: Node = null


func check(ok: bool, what: String) -> void:
	if ok:
		passes += 1
	else:
		fails += 1
		print("FAIL: " + what)


func save(path: String, text: String, init: String) -> void:  # (init "": without a level-init.dat)
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var zip := ZIPPacker.new()
	zip.open(path)
	for part: Array in [["level.dat0", text.repeat(50)], ["level-init.dat", init], ["control.lua", "require(\"__base__/script/freeplay/control.lua\")\n"]].filter(func(p: Array) -> bool: return str(p[0]) != "level-init.dat" or init != ""):
		zip.start_file("world/" + str(part[0]))
		zip.write_file(str(part[1]).to_utf8_buffer())
		zip.close_file()
	zip.close()


func text_of(path: String) -> String:
	var zip := ZIPReader.new()
	if zip.open(path) != OK:
		return ""
	var text := zip.read_file("world/level.dat0").get_string_from_utf8()
	return text.substr(0, text.length() / 50)


## What was saved in it when: "started", "played 1", "played 2"...
func holds(path: String, text: String) -> bool:
	return text_of(path) == text


func _stand_in_menu() -> Node:
	var s := GDScript.new()
	s.source_code = "extends \"res://scripts/menu/front_end.gd\"\nvar done: Array = []\n" \
		+ "func _quit(save: bool) -> void:\n\tdone.append([\"quit\", save])\n\tif launcher.is_running():\n\t\tawait launcher.stop(save)\n" \
		+ "func _leave_game(save: bool) -> void:\n\tdone.append([\"leave\", save])\n\tif launcher.is_running():\n\t\tawait launcher.stop(save)\n" \
		+ "func _server_died() -> void:\n\tpass\n" \
		+ "func _enter_game(_host: String, _port: int, _listen: int, _title: String) -> void:\n\tpass\n" \
		+ "func _switch_to_save(path: String, save: bool, _exact := false) -> void:\n\tdone.append([\"switch\", path, save])\n" \
		+ "func _create_and_launch(name: String, _m: Variant, _s: String, _e := \"\", _h := {}, into := \"\", _mods: Variant = null) -> void:\n\tdone.append([\"create\", name, into])\n" \
		+ "func real_create(name: String, into: String) -> void:\n\tawait super._create_and_launch(name, {}, \"\", \"\", {}, into)\n" \
		+ "func real_quit(save: bool) -> void:\n\tawait super._quit(save)\n"
	s.reload()
	return s.new()


func _stand_in_server() -> Node:
	var s := GDScript.new()
	s.source_code = """extends "res://scripts/menu/server_launcher.gd"
var running := false
var saves := 0
var broken := ""
var dead := ""
var stops: Array = []
var write := Callable()
var meanwhile := Callable()
var plain := 0
var slow := 0
var own := {}
var away := 0.0  # played as a copy: the seconds the save's file is missing while Factorio puts the new one in its place

class FakeRcon extends "res://scripts/menu/rcon.gd":
	func is_open() -> bool:
		return true

func _init() -> void:
	rcon = FakeRcon.new()

func is_running() -> bool:
	return running

func start(path: String, _host := {}, _exact := false) -> bool:
	if running:
		await stop(true)
	if world_save != null:
		path = await world_save.open(path, _data_dir())
		if path == "":
			error = world_save.error
			return false
		save_path = path
		adopt_world(world_save.world)
	else:
		init_save_target(path)
		if has_method("_keep_first"):
			error = await call("_keep_first", path)
			if error != "":
				return false
	running = true
	return true

# Played as a copy, Zenith's own save() and save_as() run: /server-save writes the file.
func _ensure_rcon_ready() -> bool:
	_data = _data_dir()
	return true

func _run_rcon_retry(command: String, _timeout_msec := 0) -> String:
	var to := save_path if command == "/server-save" else _data.path_join("saves").path_join(command.trim_prefix("/server-save ") + ".zip")
	saves += 1
	var text := "played %d" % saves
	if away > 0.0:
		DirAccess.remove_absolute(to)
		get_tree().create_timer(away).timeout.connect(func() -> void: write.call(to, text))
	else:
		write.call(to, text)
	return ""

func save_working(as_it_is := false) -> Dictionary:
	await get_tree().process_frame
	for i in slow:
		await get_tree().process_frame
	if dead != "":
		return {"ok": false, "why": dead, "own": {}}
	if as_it_is:
		plain += 1
	elif broken != "":
		return {"ok": false, "why": broken, "own": {}}
	if meanwhile.is_valid():
		meanwhile.call()
	saves += 1
	write.call(save_path, "played %d" % saves)
	return {"ok": true, "why": "", "own": own}

func stop(save_first: bool) -> void:
	stops.append(save_first)
	if save_first and world_save != null:
		await world_save.keep()
	if running and world_save != null:
		world_save.ended(not save_first)
	running = false
"""
	s.reload()
	return s.new()


func _ready() -> void:
	TestEnv.isolate("world-save")
	Engine.max_fps = 144  # (what is waited for below is counted in frames: a worker on a busy PC needs time)
	_run.call_deferred()


func _run() -> void:
	base = OS.get_temp_dir().replace("\\", "/").path_join("zenith-tests/world-save-%d-data" % OS.get_process_id())
	theirs = OS.get_environment("APPDATA").replace("\\", "/").path_join("Factorio/saves")
	mine = base.path_join("saves")
	data = base.path_join("data")
	for dir in [theirs, mine, data]:
		DirAccess.make_dir_recursive_absolute(dir)
	Settings.set_value("factorio", "saves", mine)
	Settings.set_value("factorio", "server_data", data)
	check(Paths.factorio_saves_dir() == theirs and Files.in_place(), "the test's own Factorio folder, and played in place unless set otherwise")
	Files._trash = func(p: String) -> bool: return DirAccess.rename_absolute(p, _bin(p)) == OK
	fe = _stand_in_menu()
	add_child(fe)
	await get_tree().process_frame
	server = _stand_in_server()
	fe.add_child(server)
	fe.launcher = server
	fe.world_save.launcher = server
	fe.world_save.windowless = false  # (asked, though this test has no window)
	Settings.set_value("factorio", "backup_when", "every")  # (asked each time, the old way; the default: at the end)
	await _the_list()
	await _the_tabs()
	await _save_game()
	await _the_tick()
	await _leaving()
	await _closing()
	await _changed()
	await _save_as()
	await _going_wrong()
	await _autosaves()
	await _made_in_zenith()
	await _going_on()
	await _after_a_crash()
	await _back_to_what_was_kept()
	await _backups()
	await _save_as_over_ticked()
	await _save_as_after_all_new()
	await _numbered_saves()
	await _older_autosave()
	await _autosave_of_before()
	await _names()
	await _names_like_factorios()
	await _menu_while_saving()
	await _cancelled_load()
	await _two_zeniths()
	await _cancelled_new_game()
	await _lost_on_leaving()
	await _same_names()
	await _keyboard()
	await _large_ui()
	await _as_a_copy()
	await _of_an_older_zenith()
	await _combining()
	await _facts()
	Settings.reset_value("factorio", "backup_when")
	await _the_first_time_only()
	fe.queue_free()
	await get_tree().process_frame
	TestEnv._remove_tree(base)
	TestEnv.clean()
	print("world_save_test: %d passed, %d failed" % [passes, fails])
	get_tree().quit(1 if fails > 0 else 0)


## A recycle bin of the test's own.
func _bin(path: String) -> String:
	DirAccess.make_dir_recursive_absolute(base.path_join("bin"))
	return base.path_join("bin/%d %s" % [DirAccess.get_files_at(base.path_join("bin")).size(), path.get_file()])


# --- helpers ---------------------------------------------------------------------------------

## A world of Factorio's, played: a new one each time.
func play(path: String) -> void:
	server.broken = ""
	server.own = {}
	server.running = false
	fe._clear_overlays()
	fe.done = []
	var init := Files.world_mark(path)
	server.write = func(to: String, text: String) -> void: save(to, text, _init_of(path))
	fe.launcher.world_save = fe.world_save if Files.in_place() else null
	var ok: bool = await server.start(path)
	check(ok, "played: %s %s %s" % [path.get_file(), server.error, init])
	fe.state = FrontEndScript.State.PLAYING
	fe.session = "launched"


func _init_of(path: String) -> String:
	var zip := ZIPReader.new()
	if zip.open(path) != OK:
		return "new"
	return zip.read_file("world/level-init.dat").get_string_from_utf8()


## The window asking now, once there is one ("" when none comes).
func asked() -> String:
	for i in 3000:
		await get_tree().process_frame
		if not fe._overlays.is_empty() and not fe.world_save.busy():
			return str((fe._overlays.back() as Node).name)
	return ""


func press(button: String) -> void:
	var o: Control = fe._overlays.back()
	var b := o.find_child(button, true, false) as BaseButton
	check(b != null, "the window %s has a button %s" % [o.name, button])
	if b != null:
		b.pressed.emit()
	await get_tree().process_frame


## Until nothing is being saved or asked any more.
func settled() -> void:
	for i in 8000:
		await get_tree().process_frame
		if not fe.world_save._busy and fe._progress.is_empty():
			await get_tree().process_frame
			return
	check(false, "saving came to an end")


func words(o: Control) -> String:
	return " | ".join(o.find_children("*", "Label", true, false).map(func(l: Label) -> String: return l.text))


func backups_of(name: String) -> Array:
	return Files.backups().filter(func(b: Dictionary) -> bool: return b["name"] == name)


# --- the cases -------------------------------------------------------------------------------

## The default: a backup and a window the first time Zenith writes to a save, then Save just saves.
func _the_first_time_only() -> void:
	var path := theirs.path_join("Once.zip")
	var other := theirs.path_join("Once other.zip")
	var own := mine.path_join("Once mine.zip")
	save(path, "started", "once")
	save(other, "other", "once other")
	save(own, "mine", "once mine")
	for world: String in [path, own]:
		var name := world.get_file().get_basename()
		await play(world)
		fe._save_game()
		var window := await asked() if world == path else ""  # (Zenith's own: no question, the backup all the same; _of_an_older_zenith)
		var text := words(fe._overlays.back()) if not fe._overlays.is_empty() else ""
		check(world == own or window == "Overwrite" and text.contains("kept under Backups") and fe._overlays.back().find_child("plain", true, false) == null
			and fe._overlays.back().find_child("DontAskAgain", true, false) == null, "the first save of %s asks, with no way round the backup: %s %s" % [name, window, text])
		if window != "":
			await press("backup")
		await settled()
		check(holds(world, "played %d" % server.saves) and backups_of(name).size() == 1, "one backup of %s" % name)
		var said: String = fe.world_save.said
		check(said.contains("Factorio's own list doesn't show it") == (world == own), "where it is, when Factorio doesn't list it: " + said)
		check(fe.world_save.asks_nothing(), "closing asks nothing now")
		fe._save_game()
		for i in 5:
			await get_tree().process_frame
		check(fe._overlays.is_empty(), "the next save just saves")
		fe._clear_overlays()
		await settled()
		check(holds(world, "played %d" % server.saves) and backups_of(name).size() == 1, "written, without a second backup")
		# Played on since the save: leaving asks, and nothing is written without a word.
		Bridge.newest_tick += 1000
		var before: int = server.saves
		fe._notification(NOTIFICATION_WM_CLOSE_REQUEST)
		var leaving := await asked()
		check(leaving == "AskSave" and holds(world, "played %d" % before), "closing with play since the save asks whether to save: " + leaving)
		if leaving == "AskSave":
			await press("DontSave")
		await settled()
		check(fe.done == [["quit", false]] and server.saves == before and holds(world, "played %d" % before), "Don't save: the save stays: %s" % [fe.done])
		# Saved just now: leaving asks nothing and writes nothing.
		await play(world)
		fe._save_game()
		for i in 5:
			await get_tree().process_frame
		await settled()
		before = server.saves
		fe._notification(NOTIFICATION_WM_CLOSE_REQUEST)
		for i in 30:
			await get_tree().process_frame
		check(fe.done == [["quit", false]] and server.saves == before, "closing right after a save asks nothing: %s" % [fe.done])
	# What the load screen says under a save: that it asks, only where it does.
	for dir: String in [theirs, mine]:
		var new_one := dir.path_join("Note.zip")
		save(new_one, "note", "note " + dir)
		var row := {"path": new_one, "name": "Note", "source": "factorio" if dir == theirs else "server"}
		check(fe.WorldSave.source_note(row).contains("asks before it first overwrites it") == (dir == theirs), "a save Zenith never wrote: it says that it asks, except for its own")
		Files.remember(new_one, Files.world_mark(new_one), {"made": true})
		check(not fe.WorldSave.source_note(row).contains("asks"), "one it made: it doesn't: " + fe.WorldSave.source_note(row))
		Settings.set_value("factorio", "backup_when", "every")
		check(fe.WorldSave.source_note(row).contains("asks before it overwrites it"), "with Every time it does")
		Settings.reset_value("factorio", "backup_when")
		DirAccess.remove_absolute(new_one)
	check(not fe.WorldSave.source_note({"path": path, "name": "Once", "source": "factorio"}).contains("asks"), "nor for one it has written: Save just saves")
	# Changed outside: still asked.
	await play(path)
	save(path, "from Factorio", "once")
	fe._save_game()
	var changed := await asked()
	check(changed == "Changed", "changed outside: asked: " + changed)
	if changed != "":
		await press("cancel")
	await settled()
	check(holds(path, "from Factorio"), "and left as it is")
	# Save as over another world: still asked.
	await play(path)
	fe._show_save_as()
	await asked()
	(fe._overlays.back().find_child("SaveName", true, false) as LineEdit).text = "Once other"
	await press("SaveAsConfirm")
	var over := await asked()
	check(over == "Overwrite", "over another world: asked: " + over)
	if over != "":
		await press("cancel")
	await settled()
	check(holds(other, "other"), "and left as it is")
	fe._clear_overlays()
	Files.put_aside(data)


func _the_list() -> void:
	save(theirs.path_join("Alpha.zip"), "started", "alpha")
	save(theirs.path_join("Old worlds/Beta.zip"), "started", "beta")
	save(theirs.path_join("_autosave1.zip"), "auto", "alpha")
	for cut in ["Alpha.tmp.zip", "Alpha.bak.zip"]:
		FileAccess.open(theirs.path_join(cut), FileAccess.WRITE).store_string("PK, and half of a save")
	save(mine.path_join("Mine.zip"), "started", "mine")
	var list := Saves.worlds()
	var names := list.map(func(e: Dictionary) -> String: return "%s:%s" % [e["source"], e["name"]])
	check(list[0].get("folder", false) and list[0]["name"] == "Old worlds" and names.size() == 4 and "factorio:Alpha" in names and "server:Mine" in names,
		"one list, folders first, nothing half written: %s" % [names])
	fe._show_worlds("load")
	var page := words(fe._page)
	check(page.contains("Factorio") and page.contains("Zenith") and not page.contains("copy") and fe._page.find_child("BackupsButton", true, false) != null, "the load screen: " + page)
	for i in fe._saves.size():
		if fe._saves[i]["name"] == "Alpha":
			fe._selected = i
	fe._fill_details()
	check(words(fe._page.find_child("Details", true, false)).contains("updates this save") and (fe._page.find_child("Delete", true, false) as Button).disabled,
		"a save of Factorio's says it is updated, and can't be deleted here")
	# A world with its own mods gets none of the Mods window's: the page doesn't say it does.
	var chosen_was: Variant = ModChoices.states()
	ModChoices.write({"some-mod": true})
	fe._fill_details()
	var mods_note := func() -> String: return (fe._page.find_child("ModsNote", true, false) as Label).text
	var usual: String = mods_note.call()
	WorldMods.keep_own(Files.world_mark(theirs.path_join("Alpha.zip")))
	fe._fill_details()
	check(usual.contains("some-mod") and mods_note.call() == "This world has its own mods; change them in the launcher.", "the note on mods: %s / %s" % [usual, mods_note.call()])
	DirAccess.remove_absolute(WorldMods.file_of(Files.world_mark(theirs.path_join("Alpha.zip"))))
	ModChoices.write(chosen_was)
	fe._open_worlds_folder(fe._saves[0])
	check(fe._saves.map(func(e: Dictionary) -> String: return e["name"]) == ["..", "Beta"], "folders in the saves folder open: %s" % [fe._saves])


## Load game's tabs, as the launcher's Worlds page: All, Zenith, Factorio; whose a save is goes by the folder it is in.
func _the_tabs() -> void:
	var names := func() -> Array: return fe._saves.map(func(e: Dictionary) -> String: return str(e["name"]))
	var chosen := func() -> String: return str(fe._saves[fe._selected]["name"]) if fe._selected >= 0 else ""
	Settings.set_value("factorio", "save_mode", "in_place")
	fe._show_main_menu()
	await get_tree().process_frame  # (a page of the same name still going would rename the new one)
	fe._show_worlds("load")
	var bar: Node = fe._page.find_child("Tabs", true, false)
	check(bar != null, "Load game has tabs")
	if bar == null:
		Settings.reset_value("factorio", "save_mode")
		return
	var tab := func(id: String) -> void:
		(fe._page.find_child("Tabs", true, false).find_child("Tab" + id, false, false) as Button).pressed.emit()
		await get_tree().process_frame
	check(bar.get_children().map(func(b: Button) -> String: return b.text) == ["All", "Zenith", "Factorio"], "the launcher's words in its order")
	var all: Array = names.call()
	check(all.size() == 4 and _froms() == 3, "All: every save, each saying where it is from: %s" % [all])
	for i in fe._saves.size():
		if fe._saves[i]["name"] == "Alpha":
			fe._selected = i
	await tab.call("Factorio")
	check(names.call() == ["Old worlds", "_autosave1", "Alpha"] or names.call() == ["Old worlds", "Alpha", "_autosave1"], "Factorio: its folder and saves only: %s" % [names.call()])
	check(chosen.call() == "Alpha" and _froms() == 0, "the chosen save stays chosen, no column: %s %d" % [chosen.call(), _froms()])
	await tab.call("Zenith")
	check(names.call() == ["Mine"] and chosen.call() == "Mine", "Zenith: its saves; the first is chosen: %s %s" % [names.call(), chosen.call()])
	await tab.call("All")
	check(names.call() == all and chosen.call() == "Mine", "All again, newest first, Mine still chosen: %s" % [names.call()])
	await tab.call("Factorio")
	fe._show_main_menu()
	await get_tree().process_frame
	fe._show_worlds("load")
	var pressed := (fe._page.find_child("Tabs", true, false).find_child("TabFactorio", false, false) as Button).button_pressed
	check(pressed and not "Mine" in names.call(), "the tab is remembered: %s" % [names.call()])
	await tab.call("All")
	fe._open_worlds_folder(fe._saves[0])
	await tab.call("Factorio")
	check(names.call() == ["..", "Beta"], "a folder of the tab's own stays open: %s" % [names.call()])
	await tab.call("Zenith")
	check(names.call() == ["Mine"], "another's folder is left: %s" % [names.call()])
	DirAccess.rename_absolute(theirs, theirs + " away")
	DirAccess.make_dir_recursive_absolute(theirs)
	await tab.call("Factorio")
	var list: Node = fe._page.find_child("List", true, false)
	check(names.call() == [] and words(list).contains("Factorio has no saves on this computer."), "an empty tab says so: %s" % words(list))
	check((fe._page.find_child("Load", true, false) as Button).disabled and (fe._page.find_child("Delete", true, false) as Button).disabled, "nothing to load or delete there")
	DirAccess.remove_absolute(theirs)
	DirAccess.rename_absolute(theirs + " away", theirs)
	Settings.set_value("factorio", "save_mode", "copy")
	fe._show_main_menu()
	await get_tree().process_frame
	fe._show_worlds("load")
	check(not words(fe._page).contains("Server saves") and not words(fe._page).contains("Factorio's saves (loaded as a copy)"), "a copy, Factorio tab: no headings: " + words(fe._page))
	check(not "Mine" in names.call() and "Alpha" in names.call(), "a copy: Factorio's only: %s" % [names.call()])
	Settings.set_value("factorio", "save_mode", "in_place")

	var reopen := func() -> void:
		fe._show_main_menu()
		await get_tree().process_frame
		fe._show_worlds("load")
	var on := func(id: String) -> bool: return (fe._page.find_child("Tabs", true, false).find_child("Tab" + id, false, false) as Button).button_pressed
	# Only Factorio has saves: the Zenith tab says where the new ones are, and isn't opened again while it is empty.
	DirAccess.rename_absolute(mine.path_join("Mine.zip"), mine.path_join("Mine.away"))
	await reopen.call()
	await tab.call("Zenith")
	list = fe._page.find_child("List", true, false)
	check(words(list).contains("Nothing here. New worlds are saved with Factorio's: see All or Factorio."), "empty Zenith tab: where the new worlds are: %s" % words(list))
	await reopen.call()
	check(on.call("All") and "Alpha" in names.call() and Settings.get_value("interface", "load_tab") == "zenith", "the remembered tab is empty: opens on All, the choice kept: %s" % [names.call()])
	DirAccess.rename_absolute(mine.path_join("Mine.away"), mine.path_join("Mine.zip"))
	# What was kept of a world of Factorio's stands beside it there too.
	var kept := data.path_join("playing/kept")
	save(kept.path_join("Alpha kept.zip"), "played", "alpha")
	FileAccess.open(kept.path_join("Alpha kept.json"), FileAccess.WRITE).store_string(JSON.stringify({"name": "Alpha progress", "path": theirs.path_join("Alpha.zip")}))
	await reopen.call()
	await tab.call("Factorio")
	check("Alpha progress" in names.call() and _froms() == 1, "Factorio: its world's kept progress too, marked: %s %d" % [names.call(), _froms()])
	await tab.call("Zenith")
	check("Alpha progress" in names.call(), "Zenith: still there: %s" % [names.call()])
	DirAccess.remove_absolute(kept.path_join("Alpha kept.zip"))
	DirAccess.remove_absolute(kept.path_join("Alpha kept.json"))
	# Zenith's saves setting in Factorio's folder: what is there is Factorio's.
	var within := theirs.path_join("Within")
	save(within.path_join("Inside.zip"), "started", "inside")
	for setting: String in [within, theirs]:
		Settings.set_value("factorio", "saves", setting)
		Settings.reset_value("interface", "load_tab")
		await reopen.call()
		var one: String = "Inside" if setting == within else "Alpha"
		await tab.call("Factorio")
		check(setting == within or one in names.call(), "saves = Factorio's folder: %s is Factorio's: %s" % [one, names.call()])
		check(setting == theirs or "Within" in names.call(), "saves inside it: the folder is Factorio's: %s" % [names.call()])
		if setting == within:
			fe._open_worlds_folder(fe._saves.filter(func(e: Dictionary) -> bool: return e["name"] == "Within")[0])
			check("Inside" in names.call(), "and its saves: %s" % [names.call()])
		await tab.call("Zenith")
		check(not one in names.call() and not "Within" in names.call(), "and not Zenith's: %s" % [names.call()])
	Settings.set_value("factorio", "saves", mine)
	DirAccess.remove_absolute(within.path_join("Inside.zip"))
	DirAccess.remove_absolute(within)
	Settings.reset_value("interface", "load_tab")
	Settings.reset_value("factorio", "save_mode")
	fe._show_main_menu()
	await get_tree().process_frame


## How many rows say where their save is from.
func _froms() -> int:
	return fe._page.find_children("*", "Label", true, false).filter(func(l: Label) -> bool: return l.name == "From" and l.visible and not l.is_queued_for_deletion() and not l.get_parent().get_parent().is_queued_for_deletion()).size()


func _save_game() -> void:
	var path := theirs.path_join("Alpha.zip")
	await play(path)
	check(holds(server.save_path, "started") and not Files.same_path(server.save_path, path) and server.active_save_name() == "Alpha", "a copy is what the server runs on")
	fe._save_game()
	var window: String = await asked()
	var text := words(fe._overlays.back())
	check(window == "Overwrite" and text.contains("early in development") and text.contains("overwrite your world \"Alpha\"") and text.contains("Make a backup first") and text.contains("achievements"),
		"Save game asks first: %s: %s" % [window, text])
	check(server.saves == 0 and holds(path, "started"), "nothing is written while it asks")
	await press("cancel")
	await settled()
	check(server.saves == 0 and holds(path, "started") and Files.backups().is_empty(), "Cancel: nothing happens")
	fe._save_game()
	await asked()
	fe._pop_overlay()  # Esc
	await settled()
	check(server.saves == 0 and holds(path, "started"), "Esc: the same")
	fe._save_game()
	await asked()
	await press("plain")
	await settled()
	check(holds(path, "played 1"), "Save without a backup: written into Factorio's save")
	check(backups_of("Alpha").size() == 1 and holds(backups_of("Alpha")[0]["path"], "started") and fe.world_save.said.contains("Backups"),
		"but the first time one untouched copy is kept, and said: %s" % fe.world_save.said)
	fe._save_game()
	check(await asked() == "Overwrite", "asked again each time")
	await press("plain")
	await settled()
	check(holds(path, "played 2") and backups_of("Alpha").size() == 1, "and no more copies unasked")
	fe._save_game()
	await asked()
	await press("backup")
	await settled()
	check(holds(path, "played 3") and backups_of("Alpha").size() == 2 and backups_of("Alpha").any(func(b: Dictionary) -> bool: return holds(b["path"], "played 2")),
		"Back up and save: the save as it was is in the backups")
	check(fe._overlays.is_empty() and fe._progress.is_empty() and server.running, "and the game goes on")


func _the_tick() -> void:
	var path := theirs.path_join("Ticked.zip")
	save(path, "started", "ticked")
	await play(path)
	fe._save_game()
	await asked()
	(fe._overlays.back().find_child("DontAskAgain", true, false) as CheckBox).button_pressed = true
	await press("cancel")
	await settled()
	fe._save_game()
	check(await asked() == "Overwrite", "ticked and cancelled is not ticked")
	(fe._overlays.back().find_child("DontAskAgain", true, false) as CheckBox).button_pressed = true
	await press("backup")
	await settled()
	fe._save_game()
	await settled()
	check(holds(path, "played %d" % server.saves) and fe._overlays.is_empty() and backups_of("Ticked").size() == 1, "ticked: saved without asking, one backup for the session")
	await play(path)
	fe._save_game()
	await settled()
	check(holds(path, "played %d" % server.saves) and backups_of("Ticked").size() == 2, "and one in the next session")
	await play(theirs.path_join("Alpha.zip"))
	fe._save_game()
	check(await asked() == "Overwrite", "another world still asks")
	await press("cancel")
	await settled()
	check(Files.ask_again() == 1, "Settings: ask again")
	await play(path)
	fe._save_game()
	check(await asked() == "Overwrite", "and it does")
	await press("cancel")
	await settled()


func _leaving() -> void:
	var path := theirs.path_join("Leaving.zip")
	for how: Array in [["_ask_exit_to_menu", "leave"], ["_ask_quit", "quit"], ["_ask_load_game", "leave"]]:
		save(path, "started", "leaving")
		await play(path)
		fe.call(how[0])
		var text := ""
		var window: String = await asked()
		if window != "":
			text = words(fe._overlays.back())
		check(window == "Overwrite" and text.contains("Save \"Leaving\" first?") and text.contains("overwrite your world") and not text.contains("server") and holds(path, "started"),
			"%s asks once, for saving and overwriting: %s: %s" % [how[0], window, text])
		await press("cancel")
		await settled()
		check(fe.done.is_empty() and server.running and holds(path, "started"), "%s: Cancel there stays in the game" % how[0])
		fe.call(how[0])
		await asked()
		await press("backup")
		await settled()
		check(fe.done == [[how[1], false]] and holds(path, "played %d" % server.saves), "%s: saved, then left without the server saving again: %s" % [how[0], fe.done])
		fe._clear_overlays()
	save(path, "started", "leaving")
	await play(path)
	fe._ask_exit_to_menu()
	await asked()
	var saves: int = server.saves
	await press("DontSave")
	await settled()
	check(fe.done == [["leave", false]] and server.saves == saves and holds(path, "started"), "Don't save: the save stays")
	# Pressed twice at once: one window.
	await play(path)
	fe._ask_exit_to_menu()
	fe._ask_exit_to_menu()
	await asked()
	for i in 10:
		await get_tree().process_frame
	check(fe._overlays.size() == 1, "Exit pressed twice asks once: %d" % fe._overlays.size())
	await press("cancel")
	await settled()
	# Changed in Factorio meanwhile: that is the question, and leaving without saving is there too.
	save(path, "in Factorio", "leaving")
	fe._ask_exit_to_menu()
	check(await asked() == "Changed", "changed meanwhile: asked about that, once")
	await press("DontSave")
	await settled()
	check(fe.done == [["leave", false]] and holds(path, "in Factorio"), "and left without saving: %s" % [fe.done])
	# Ticked: there is nothing to ask about the overwriting, so only whether to save.
	await play(path)
	Files.remember(path, Files.world_mark(path), {"choice": "plain"})
	fe._ask_quit()
	check(await asked() == "AskSave" and words(fe._overlays.back()).contains("Save \"Leaving\" first?"), "ticked: asks whether to save")
	# It goes wrong then: the player can still leave.
	server.broken = "Factorio didn't write the save"
	await press("SaveConfirm")
	check(await asked() == "Refused", "and says when it can't")
	await press("DontSave")
	await settled()
	check(fe.done == [["quit", false]] and holds(path, "in Factorio"), "from where the player can leave too: %s" % [fe.done])
	Files.ask_again()
	fe._save_game()
	await asked()
	check(fe._overlays.back().find_child("DontSave", true, false) == null, "Save game itself has no Don't save")
	await press("cancel")
	await settled()
	fe._clear_overlays()
	# Another world from the game.
	await play(path)
	fe._show_worlds("load", true)
	for i in fe._saves.size():
		if fe._saves[i]["name"] == "Alpha":
			fe._selected = i
	fe._load_selected()
	for i in 60:
		await get_tree().process_frame
	check(await asked() == "Overwrite", "another world from the game asks about this one")
	await press("plain")
	await settled()
	check(fe.done == [["switch", theirs.path_join("Alpha.zip"), false]] and holds(path, "played %d" % server.saves), "saves it and goes on to that save itself, no copy: %s" % [fe.done])
	fe._clear_overlays()


func _closing() -> void:
	var path := theirs.path_join("Closing.zip")
	save(path, "started", "closing")
	await play(path)
	fe._notification(NOTIFICATION_WM_CLOSE_REQUEST)
	check(await asked() == "Overwrite" and fe.done.is_empty(), "closing the window asks, once")
	fe._notification(NOTIFICATION_WM_CLOSE_REQUEST)
	for i in 30:
		await get_tree().process_frame
	check(fe.done == [["quit", true]] and holds(path, "started") and not server.running, "closed again meanwhile: Zenith ends, the save untouched")
	fe._clear_overlays()
	await settled()
	# The next start: what was played is on the load screen, and goes into the save from there.
	check(fe._world_called(fe._latest_server_save()) == "Closing" and fe._latest_server_save().get_base_dir().get_file() == "kept", "Continue goes on with it: " + fe._latest_server_save())
	var kept := Saves.worlds().filter(func(e: Dictionary) -> bool: return e["source"] == "kept")
	check(kept.size() == 1 and kept[0]["name"] == "Closing" and holds(kept[0]["path"], "played %d" % server.saves), "what was played is kept: %s" % [kept])
	if kept.size() == 1:
		await play(kept[0]["path"])
		check(server.save_target_path == path and holds(server.save_path, "played %d" % server.saves), "played on, for the same save")
		fe._save_game()
		await asked()
		await press("backup")
		await settled()
		check(holds(path, "played %d" % server.saves) and Saves.worlds().all(func(e: Dictionary) -> bool: return e["source"] != "kept"), "saved, and no longer listed twice")
		server.running = false
		check(fe._latest_server_save() == path, "Continue: that save again: " + fe._latest_server_save())
	# The character is in a rocket: Factorio can't give it back. Closed twice, it is kept as it is.
	await play(path)
	server.broken = "the character is on its way"
	fe._notification(NOTIFICATION_WM_CLOSE_REQUEST)
	await asked()
	fe._notification(NOTIFICATION_WM_CLOSE_REQUEST)
	for i in 30:
		await get_tree().process_frame
	Files.put_aside(data)
	kept = Saves.worlds().filter(func(e: Dictionary) -> bool: return e["source"] == "kept")
	check(server.plain == 1 and kept.size() == 1 and holds(kept[0]["path"], "played %d" % server.saves), "a save the bridge refuses is kept as it is: %s" % [kept])
	for e: Dictionary in kept:
		Files.forget_kept(e["path"])
	fe._clear_overlays()
	# /server-save, typed or a friend's, writes the copy too: that isn't thrown away.
	await play(path)
	check(fe.save_from_console(), "/server-save in the game is Save game")
	check(await asked() == "Overwrite", "and asks")
	await press("cancel")
	await settled()
	server.write.call(server.save_path, "a friend's save")
	server.running = false
	Files.put_aside(data)
	kept = Saves.worlds().filter(func(e: Dictionary) -> bool: return e["source"] == "kept")
	check(kept.size() == 1 and holds(kept[0]["path"], "a friend's save"), "a save on the server that never got into the player's is kept: %s" % [kept])
	for e: Dictionary in kept:
		Files.forget_kept(e["path"])
	# Ticked: still asked whether to save.
	Files.remember(path, Files.world_mark(path), {"choice": "plain"})
	await play(path)
	var was := text_of(path)
	fe._notification(NOTIFICATION_WM_CLOSE_REQUEST)
	check(await asked() == "AskSave" and holds(path, was), "ticked: closing asks before it saves")
	await press("SaveConfirm")
	await settled()
	check(fe.done == [["quit", false]] and holds(path, "played %d" % server.saves), "and saves: %s" % [fe.done])
	# Closing while a save is under way: waits for the save, then closes by itself once written.
	await play(path)
	server.slow = 20
	fe._save_game()
	for i in 20:
		if fe.world_save.busy():
			break
		await get_tree().process_frame
	check(fe.world_save.busy(), "closing while saving: save is under way")
	fe._notification(NOTIFICATION_WM_CLOSE_REQUEST)
	fe._notification(NOTIFICATION_WM_CLOSE_REQUEST)
	await get_tree().process_frame
	check(fe.done.is_empty() and fe.world_save.busy(), "closing while a save runs never quits before it finishes")
	await settled()
	await get_tree().process_frame
	check(fe.done == [["quit", false]] and holds(path, "played %d" % server.saves), "closing while a save runs closes once written: %s" % [fe.done])
	# Closing while a save is running and it fails: never closes on a refused save.
	await play(path)
	var kept_text := text_of(path)
	server.slow = 15
	server.broken = "Factorio didn't write the save"
	fe._save_game()
	for i in 20:
		if fe.world_save.busy():
			break
		await get_tree().process_frame
	fe._notification(NOTIFICATION_WM_CLOSE_REQUEST)
	check(await asked() == "Refused" and fe.done.is_empty(), "closing while a failing save runs doesn't close when refused")
	await press("cancel")
	await settled()
	check(fe.done.is_empty() and holds(path, kept_text), "cancelling after refused save stays open: %s" % [fe.done])
	server.broken = ""
	# Closing while Exit-to-menu save is running: quits once saved instead of going to the menu.
	await play(path)
	server.slow = 20
	fe._ask_exit_to_menu()
	await asked()
	await press("SaveConfirm")
	for i in 20:
		if fe.world_save.busy():
			break
		await get_tree().process_frame
	fe._notification(NOTIFICATION_WM_CLOSE_REQUEST)
	await get_tree().process_frame
	check(fe.done.is_empty(), "closing while Exit-to-menu save runs waits for the save")
	await settled()
	await get_tree().process_frame
	check(fe.done == [["quit", false]] and holds(path, "played %d" % server.saves), "closing while Exit-to-menu save runs quits once written: %s" % [fe.done])
	# Closing twice on a ticked world while its save runs: quits once.
	await play(path)
	server.slow = 20
	fe._notification(NOTIFICATION_WM_CLOSE_REQUEST)
	await asked()
	await press("SaveConfirm")
	for i in 20:
		if fe.world_save.busy():
			break
		await get_tree().process_frame
	fe._notification(NOTIFICATION_WM_CLOSE_REQUEST)
	await settled()
	await get_tree().process_frame
	check(fe.done == [["quit", false]] and holds(path, "played %d" % server.saves), "closing twice while ticked save runs quits once: %s" % [fe.done])
	server.slow = 0


func _changed() -> void:
	var path := theirs.path_join("Changed.zip")
	save(path, "started", "changed")
	await play(path)
	Files.remember(path, Files.world_mark(path), {"choice": "plain"})
	save(path, "in Factorio", "changed")
	fe._save_game()
	var window: String = await asked()
	check(window == "Changed" and words(fe._overlays.back()).contains("outside Zenith") and fe._overlays.back().find_child("DontAskAgain", true, false) == null,
		"changed in Factorio meanwhile: asked, ticked or not: %s" % window)
	await press("cancel")
	await settled()
	check(holds(path, "in Factorio"), "Cancel keeps that")
	fe._save_game()
	await asked()
	await press("over")
	await settled()
	check(holds(path, "played %d" % server.saves) and holds(backups_of("Changed")[0]["path"], "in Factorio"), "overwritten when told to, with the changed save in the backups")
	save(path, "in Factorio again", "changed")
	fe._save_game()
	await asked()
	await press("new")
	check(await asked() == "SaveAs", "or saved as a new world")
	await press("SaveAsConfirm")
	await settled()
	check(holds(path, "in Factorio again") and holds(theirs.path_join("Changed (2).zip"), "played %d" % server.saves) and server.save_target_name == "Changed (2)",
		"beside it, and played on there: %s" % server.save_target_name)
	# Deleted meanwhile.
	await play(path)
	DirAccess.remove_absolute(path)
	fe._save_game()
	await settled()
	check(holds(path, "played %d" % server.saves), "a save deleted meanwhile is written again")


func _save_as() -> void:
	var path := theirs.path_join("From.zip")
	var other := theirs.path_join("Over.zip")
	save(path, "started", "from")
	save(other, "other", "over")
	await play(path)
	fe._show_save_as()
	check(await asked() == "SaveAs", "Save as asks for a name")
	var edit := fe._overlays.back().find_child("SaveName", true, false) as LineEdit
	check(edit.text == "From (2)", "a free one offered: " + edit.text)
	edit.text = "Ünd wëiter"
	await press("SaveAsConfirm")
	await settled()
	var fresh := theirs.path_join("Ünd wëiter.zip")
	check(holds(fresh, "played %d" % server.saves) and holds(path, "started") and server.save_target_path == fresh, "a new name: a new save in Factorio's folder, the first one untouched")
	fe._save_game()
	check(await asked() == "Overwrite" and words(fe._overlays.back()).contains("Ünd wëiter"), "from then on that one is saved, asked about as any")
	await press("plain")
	await settled()
	check(backups_of("Ünd wëiter").is_empty() and holds(path, "started"), "made by Zenith: no copy is kept unasked")
	fe._show_save_as()
	await asked()
	(fe._overlays.back().find_child("SaveName", true, false) as LineEdit).text = "Over"
	await press("SaveAsConfirm")
	check(await asked() == "Overwrite" and words(fe._overlays.back()).contains("\"Over\"") and holds(other, "other"), "a name that is taken: asked about that world")
	await press("plain")
	await settled()
	check(holds(other, "played %d" % server.saves) and holds(backups_of("Over")[0]["path"], "other") and server.save_target_path == other, "written over it, its first copy kept")
	# Over a world that is ticked: asked all the same, the tick was for its own progress.
	var ticked := theirs.path_join("Over ticked.zip")
	save(ticked, "its own", "over ticked")
	Files.remember(ticked, Files.world_mark(ticked), {"choice": "plain", "kept": "x.zip"})
	fe._show_save_as()
	await asked()
	(fe._overlays.back().find_child("SaveName", true, false) as LineEdit).text = "Over ticked"
	await press("SaveAsConfirm")
	check(await asked() == "Overwrite" and holds(ticked, "its own"), "Save as over a ticked world asks")
	# And from there as a new world: that is the one played on, the ticked one is left alone from then on.
	await press("new")
	await asked()
	(fe._overlays.back().find_child("SaveName", true, false) as LineEdit).text = "Third"
	await press("SaveAsConfirm")
	await settled()
	check(server.save_target_name == "Third" and fe.world_save.world["path"] == theirs.path_join("Third.zip"), "saved as a new world from there: that one is played: %s" % server.save_target_name)
	fe._save_game()
	check(await asked() == "Overwrite" and words(fe._overlays.back()).contains("Third"), "and saved")
	await press("plain")
	await settled()
	check(holds(ticked, "its own") and holds(theirs.path_join("Third.zip"), "played %d" % server.saves), "the ticked world is as it was")
	# Over it after all: its tick is gone, it is another world now.
	fe._show_save_as()
	await asked()
	(fe._overlays.back().find_child("SaveName", true, false) as LineEdit).text = "Over ticked"
	await press("SaveAsConfirm")
	await asked()
	await press("plain")
	await settled()
	check(holds(ticked, "played %d" % server.saves), "written over when told to")
	fe._save_game()
	check(await asked() == "Overwrite", "and the tick of the world before isn't this one's")
	await press("cancel")
	await settled()
	# A name that was free when it was typed, and isn't when it is written.
	var late := theirs.path_join("Late.zip")
	server.meanwhile = func() -> void: save(late, "Factorio's", "late")
	fe._show_save_as()
	await asked()
	(fe._overlays.back().find_child("SaveName", true, false) as LineEdit).text = "Late"
	await press("SaveAsConfirm")
	check(await asked() == "Changed" and holds(late, "Factorio's"), "a save that appears meanwhile isn't written over unasked")
	server.meanwhile = Callable()
	await press("cancel")
	await settled()
	fe._show_save_as()
	await asked()
	(fe._overlays.back().find_child("SaveName", true, false) as LineEdit).text = "_autosave1"
	await press("SaveAsConfirm")
	check(str(fe._overlays.back().name) == "Message", "an autosave's name is refused")
	fe._clear_overlays()
	await settled()


func _going_wrong() -> void:
	var path := theirs.path_join("Wrong.zip")
	save(path, "started", "wrong")
	await play(path)
	server.broken = "Factorio didn't write the save"
	fe._save_game()
	await asked()
	await press("backup")
	check(await asked() == "Refused" and words(fe._overlays.back()).contains("didn't write") and holds(path, "started") and backups_of("Wrong").is_empty(),
		"Factorio can't save: said so, the save untouched")
	server.broken = ""
	await press("again")
	check(await asked() == "Overwrite", "tried again")
	Files._space_for_test = 1000
	await press("backup")
	check(await asked() == "Refused" and words(fe._overlays.back()).contains("disk is full") and holds(path, "started"), "a full disk: said so, the save untouched: " + words(fe._overlays.back()))
	Files._space_for_test = -1
	await press("cancel")
	await settled()
	check(server.running and fe._progress.is_empty() and holds(path, "started"), "and the game goes on")
	Files.put_aside(data)
	check(Saves.worlds().any(func(e: Dictionary) -> bool: return e["source"] == "kept" and e["name"] == "Wrong"), "what was played is on the load screen")
	for e: Dictionary in Saves.worlds():
		if e["source"] == "kept":
			Files.forget_kept(e["path"])
	# A save that can't be copied is not played on the original.
	Files._space_for_test = 1000
	server.running = false
	var ok: bool = await server.start(path)
	Files._space_for_test = -1
	check(not ok and server.error.contains("disk is full") and holds(path, "started"), "no room for the copy: not played: " + server.error)
	# Left while it is being written (the server dies, or Exit in the Esc menu): the writing is finished first.
	await play(path)
	Files.remember(path, Files.world_mark(path), {"choice": "plain"})
	server.slow = 20
	fe._save_game()
	for i in 12:
		await get_tree().process_frame
	check(fe.world_save.busy(), "a save is under way")
	var shown: Control = fe._progress.get("root")
	check(shown != null and shown.find_children("*", "Button", true, false).is_empty(), "its window offers no Cancel, which would do nothing")
	var waited := [false]
	var leave := func() -> void:
		await fe._save_finished()
		waited[0] = true
	leave.call()
	await get_tree().process_frame
	check(not waited[0], "leaving waits for it")
	await settled()
	await get_tree().process_frame
	check(waited[0] and holds(path, "played %d" % server.saves), "and goes on when it is written")
	server.slow = 0
	# Try again after a refused first save: one backup of one state is enough, never none.
	var set_ro := func(p: String, on: bool) -> void:
		if OS.get_name() == "Windows":
			FileAccess.set_read_only_attribute(p, on)
		else:
			FileAccess.set_unix_permissions(p, FileAccess.UNIX_READ_OWNER if on else FileAccess.UNIX_READ_OWNER | FileAccess.UNIX_WRITE_OWNER)
	var retry_path := theirs.path_join("Retry.zip")
	save(retry_path, "started", "retry")
	await play(retry_path)
	server.meanwhile = func() -> void: set_ro.call(retry_path, true)
	fe._save_game()
	await asked()
	await press("backup")
	check(await asked() == "Refused" and holds(retry_path, "started") and backups_of("Retry").size() == 1,
		"refused after backup: save untouched, one backup made (%d)" % backups_of("Retry").size())
	server.meanwhile = Callable()
	set_ro.call(retry_path, false)
	await press("again")
	check(await asked() == "Overwrite", "retry asks again")
	await press("backup")
	await settled()
	check(holds(retry_path, "played %d" % server.saves) and backups_of("Retry").size() == 1 and holds(backups_of("Retry")[0]["path"], "started"),
		"Try again (backup) makes no second backup of the same state: %d" % backups_of("Retry").size())
	check(str(Files.remembered(retry_path, Files.world_mark(retry_path)).get("kept", "")) != "",
		"first backup is still recorded after retry")
	# Same when the player chooses Save without a backup on a first-time save.
	var retry_plain := theirs.path_join("Retry plain.zip")
	save(retry_plain, "started", "retry plain")
	await play(retry_plain)
	server.meanwhile = func() -> void: set_ro.call(retry_plain, true)
	fe._save_game()
	await asked()
	await press("plain")
	check(await asked() == "Refused" and backups_of("Retry plain").size() == 1,
		"first plain save refused after untouched backup (%d)" % backups_of("Retry plain").size())
	server.meanwhile = Callable()
	set_ro.call(retry_plain, false)
	await press("again")
	await asked()
	await press("plain")
	await settled()
	check(holds(retry_plain, "played %d" % server.saves) and backups_of("Retry plain").size() == 1 and fe.world_save.said.contains("Backups"),
		"Try again (plain) keeps the one untouched backup: %d" % backups_of("Retry plain").size())
	# Never none: if that backup was removed before Try again, a fresh one is made.
	var retry_gone := theirs.path_join("Retry gone.zip")
	save(retry_gone, "started", "retry gone")
	await play(retry_gone)
	server.meanwhile = func() -> void: set_ro.call(retry_gone, true)
	fe._save_game()
	await asked()
	await press("backup")
	check(await asked() == "Refused" and backups_of("Retry gone").size() == 1, "backup made before refusal")
	for b: Dictionary in backups_of("Retry gone"):
		DirAccess.remove_absolute(str(b["path"]))
	server.meanwhile = Callable()
	set_ro.call(retry_gone, false)
	await press("again")
	await asked()
	await press("backup")
	await settled()
	check(holds(retry_gone, "played %d" % server.saves) and backups_of("Retry gone").size() == 1 and holds(backups_of("Retry gone")[0]["path"], "started"),
		"deleted backup before Try again is remade (never none): %d" % backups_of("Retry gone").size())
	# Changed state before Try again: the new state gets its own backup too.
	var retry_changed := theirs.path_join("Retry changed.zip")
	save(retry_changed, "started", "retry changed")
	await play(retry_changed)
	server.meanwhile = func() -> void: set_ro.call(retry_changed, true)
	fe._save_game()
	await asked()
	await press("backup")
	check(await asked() == "Refused" and backups_of("Retry changed").size() == 1, "first state backed up before refusal")
	server.meanwhile = Callable()
	set_ro.call(retry_changed, false)
	save(retry_changed, "outside", "retry changed")
	await press("again")
	check(await asked() == "Changed", "changed before Try again asks about the change")
	await press("over")
	await settled()
	var rc_baks := backups_of("Retry changed")
	check(holds(retry_changed, "played %d" % server.saves) and rc_baks.size() == 2
		and rc_baks.any(func(b: Dictionary) -> bool: return holds(b["path"], "started"))
		and rc_baks.any(func(b: Dictionary) -> bool: return holds(b["path"], "outside")),
		"changed state before Try again gets its own backup: %d" % rc_baks.size())


func _autosaves() -> void:
	var path := theirs.path_join("Auto.zip")
	save(path, "started", "auto")
	await play(path)
	var auto := server.save_path.get_base_dir().path_join("_autosave1.zip") as String
	save(auto, "autosaved", "auto")
	server.record_autosave("_autosave1")
	Files.remember(path, Files.world_mark(path), {"choice": "plain"})
	var row := Saves.worlds().filter(func(e: Dictionary) -> bool: return e["source"] == "autosave")
	check(row.size() == 1 and row[0]["of"] == "Auto", "Zenith's autosave is listed, with its world: %s" % [row])
	# Saved after it, and left: stop() goes over the session's autosaves, and this one is still of the save before.
	server._session_started = int(Time.get_unix_time_from_system()) - 60
	fe._save_game()
	await settled()
	server.record_session_autosaves()
	await play(auto)
	fe._save_game()
	check(await asked() == "Changed" and words(fe._overlays.back()).contains("since the autosave"), "an autosave from before the last save says so, also after leaving")
	await press("cancel")
	await settled()
	save(path, "started", "auto")
	Saves.record_autosave_origin(auto, "Auto", path, data, FileAccess.get_sha256(path))
	save(auto, "autosaved", "auto")
	Saves.record_autosave_origin(auto, "Auto", path, data, FileAccess.get_sha256(path))
	await play(auto)
	check(server.save_target_path == path and not server.needs_save_name(), "and played as that world")
	fe._save_game()
	check(await asked() == "Overwrite", "saving an autosave over it always asks")
	await press("cancel")
	await settled()
	save(path, "played on", "auto")
	fe._save_game()
	check(await asked() == "Changed" and words(fe._overlays.back()).contains("since the autosave"), "more so when the world has gone on since: " + words(fe._overlays.back()))
	await press("cancel")
	await settled()
	# (Newer than the last save by a second or not: then it was put aside before it was played.)
	check(holds(path, "played on") and (holds(auto, "autosaved") or Saves.worlds().any(func(e: Dictionary) -> bool: return e["source"] == "kept" and holds(e["path"], "autosaved"))), "neither is touched")
	await play(theirs.path_join("_autosave1.zip"))
	check(server.needs_save_name(), "Factorio's own autosave needs a name")
	fe._save_game()
	check(await asked() == "SaveAs", "which is asked")
	(fe._overlays.back().find_child("SaveName", true, false) as LineEdit).text = "Rescued"
	await press("SaveAsConfirm")
	await settled()
	check(holds(theirs.path_join("Rescued.zip"), "played %d" % server.saves) and holds(theirs.path_join("_autosave1.zip"), "auto") and not server.needs_save_name(), "saved as that, the autosave as it was")
	server.stop(false)


func _made_in_zenith() -> void:
	check(Files.new_world_path("New") == theirs.path_join("New.zip"), "a new world goes to Factorio's saves folder")
	var path := theirs.path_join("New.zip")
	save(path, "started", "new")
	Files.remember(path, Files.world_mark(path), {"made": true})
	var real: Node = FrontEndScript.new()
	real.state = FrontEndScript.State.MENU
	fe.add_child(real)
	await get_tree().process_frame
	var had := FileAccess.get_sha256(path)
	real._create_and_launch("New", "default", "", "", {}, path)
	check(FileAccess.get_sha256(path) == had and real.state == FrontEndScript.State.MENU and words(real._overlays.back()).contains("already a save"), "a new world never goes over a save (--menu-new=)")
	real.queue_free()
	await play(path)
	server.own = {"u": 15, "x": 1.0, "y": 2.0, "s": "nauvis"}
	fe._save_game()
	check(await asked() == "Overwrite", "a world made in Zenith asks too")
	await press("plain")
	await settled()
	var zip := ZIPReader.new()
	zip.open(path)
	check(holds(path, "played %d" % server.saves) and backups_of("New").is_empty() and zip.read_file("world/control.lua").get_string_from_utf8().contains("unit = 15"),
		"no copy unasked, and its character is there for its first player in Factorio")
	zip.close()
	check(fe._may_delete({"path": path, "source": "factorio"}) and not fe._may_delete({"path": theirs.path_join("Alpha.zip"), "source": "factorio"}), "only it can be deleted from Factorio's folder")
	server.running = false


## Continue and --menu-launch= (the launcher's): what was played and never got into its save, and asked when both went on.
func _going_on() -> void:
	var path := theirs.path_join("Going on.zip")
	save(path, "started", "going on")
	await play(path)
	server.write.call(server.save_path, "not in it yet")
	await server.stop(false)
	server.write = Callable()
	fe._clear_overlays()
	fe.session = ""
	fe.state = FrontEndScript.State.MENU
	var start := func(given: String) -> void:
		server.running = false
		fe.state = FrontEndScript.State.MENU
		fe._go_on(given)
		for i in 3000:
			await get_tree().process_frame
			if server.running or not fe._overlays.is_empty():
				break
	var end := func() -> void:
		server.running = false
		fe.session = ""
		fe._clear_overlays()
		fe._hide_progress()
	for given: String in [path, path.to_upper().replace("/", "\\") if OS.get_name() == "Windows" else path]:
		await start.call(given)
		check(server.running and holds(server.save_path, "not in it yet") and server.save_target_path == path and holds(path, "started"), "started with the save's path, what was played goes on: %s in %s" % [text_of(server.save_path), server.save_target_path])
		await end.call()
	save(path, "in Factorio", "going on")
	await start.call(path)
	var window: String = str(fe._overlays.back().name) if not fe._overlays.is_empty() else ""
	check(window == "GoOnFrom" and words(fe._overlays.back()).contains("changed outside Zenith") and not words(fe._overlays.back()).contains("unexpectedly") and not server.running, "the save was changed too: asked: " + window)
	if window == "GoOnFrom":
		await press("cancel")
		for i in 10:
			await get_tree().process_frame
		check(not server.running and fe.state == FrontEndScript.State.MENU, "Cancel: nothing starts")
		for pick: Array in [["kept", "not in it yet"], ["save", "in Factorio"]]:
			await start.call(path)
			await press(pick[0])
			for i in 3000:
				await get_tree().process_frame
				if server.running:
					break
			check(server.running and holds(server.save_path, pick[1]) and server.save_target_path == path and holds(path, "in Factorio"), "%s: %s is played" % [pick[0], pick[1]])
			await end.call()
		await start.call(path)
		check(fe._overlays.is_empty() and server.running and holds(server.save_path, "in Factorio"), "asked once: the save was chosen")
		await end.call()
	Settings.set_value("factorio", "save_mode", "copy")
	await start.call(path)
	check(server.running and server.save_path == path and server.world_save == null and not DirAccess.get_files_at(Files.kept_dir(data)).is_empty(), "always a copy: the path as it is given, what was kept stays")
	await end.call()
	Settings.reset_value("factorio", "save_mode")
	for e: Dictionary in Saves.worlds():
		if e["source"] == "kept":
			Files.forget_kept(e["path"])
	# Names for new worlds, in the real menu: also one a crash left between two names, in either folder.
	var real: Node = FrontEndScript.new()
	real.state = FrontEndScript.State.MENU
	fe.add_child(real)
	await get_tree().process_frame
	for at: String in [theirs.path_join("Caught.zip"), mine.path_join("Caught.zip")]:
		save(at, "caught", "caught")
		DirAccess.rename_absolute(at, at + Files.OLD)
		for into: String in [theirs.path_join("Caught.zip"), ""]:
			if into == "" and at.begins_with(theirs):
				continue  # (made in Zenith's folder: a name in Factorio's is another file)
			real._create_and_launch("Caught", "default", "", "", {}, into)
			check(real.state == FrontEndScript.State.MENU and words(real._overlays.back()).contains("already a save"), "a name a save had before a crash isn't free: %s" % at)
		DirAccess.rename_absolute(at + Files.OLD, at)
		check(holds(at, "caught"), "it is as it was")
		DirAccess.remove_absolute(at)
	save(mine.path_join("Taken.zip"), "taken", "taken")
	for name: String in ["Taken", "_autosave1", "World.tmp"]:
		real._clear_overlays()
		real._create_and_launch(name, "default", "", "")
		check(real.state == FrontEndScript.State.MENU and not real._overlays.is_empty() and holds(mine.path_join("Taken.zip"), "taken"), "--menu-new= makes no world called " + name)
	DirAccess.remove_absolute(mine.path_join("Taken.zip"))
	real.queue_free()
	await get_tree().process_frame
	# Save as over the name of a save that a crash caught.
	var caught := theirs.path_join("Caught.zip")
	save(caught, "caught", "caught")
	DirAccess.rename_absolute(caught, caught + Files.OLD)
	await play(path)
	fe._show_save_as()
	await asked()
	(fe._overlays.back().find_child("SaveName", true, false) as LineEdit).text = "Caught"
	await press("SaveAsConfirm")
	check(await asked() == "Overwrite" and holds(caught, "caught"), "Save as under it: it is there again and asked about")
	await press("cancel")
	await settled()
	server.running = false
	DirAccess.remove_absolute(caught)


## Zenith or Factorio crashed: what the autosaves hold is safe before anything else is played, and asked about once.
func _after_a_crash() -> void:
	var path := theirs.path_join("Crash.zip")
	save(path, "started", "crash")
	var kept := func() -> Array: return Saves.worlds().filter(func(e: Dictionary) -> bool: return e["source"] == "kept" and e["name"] == "Crash")
	var begin := func(given: String) -> void:
		server.running = false
		fe.state = FrontEndScript.State.MENU
		fe.session = ""
		fe._go_on(given)
		for i in 3000:
			await get_tree().process_frame
			if server.running or not fe._overlays.is_empty():
				return
	var until_on := func() -> void:
		for i in 3000:
			await get_tree().process_frame
			if server.running:
				return
	await play(path)
	var auto := server.save_path.get_base_dir().path_join("_autosave1.zip") as String
	OS.delay_msec(1100)
	save(auto, "played for an hour", "crash")
	server.record_autosave("_autosave1")
	save(auto.get_base_dir().path_join("_autosave2.zip"), "and a bit", "crash")  # (nothing noted it any more)
	# Gone, with nothing told to anybody. Another world is played next: what was in the slots isn't written over.
	await play(theirs.path_join("Alpha.zip"))
	check((kept.call() as Array).size() == 2 and not FileAccess.file_exists(auto), "before another world is played the autosaves are kept: %s" % [kept.call()])
	save(auto, "Alpha's", "alpha")
	await server.stop(false)
	server.write = func(to: String, text: String) -> void: save(to, text, "crash")
	DirAccess.remove_absolute(auto)
	# Two in one second: the newer one is told by its time.
	await begin.call(path)
	var text := words(fe._overlays.back()) if not fe._overlays.is_empty() else ""
	check(text.contains("Zenith ended unexpectedly while you played \"Crash\"") and text.contains("an autosave") and text.contains("the save of") and not text.contains("changed outside"), "asked, whichever way it is started: " + text)
	var o: Control = fe._overlays.back() if not fe._overlays.is_empty() else null
	check(o != null and (o.find_child("kept", true, false) as Button).theme_type_variation == &"FGreenButton" or o != null and (o.find_child("kept", true, false) as Button).get_index() > (o.find_child("save", true, false) as Button).get_index(), "the newer one is the suggestion")
	await press("kept")
	await until_on.call()
	check(server.running and text_of(server.save_path) in ["played for an hour", "and a bit"] and server.save_target_path == path and holds(path, "started"), "gone on from the autosave, for the same save: " + text_of(server.save_path))
	# A second crash before anything was saved: still there, and asked again.
	await begin.call(path)
	check(not fe._overlays.is_empty() and str(fe._overlays.back().name) == "GoOnFrom" and (kept.call() as Array).size() == 2, "a second crash: nothing lost, asked again")
	await press("kept")
	await until_on.call()
	# Factorio alone, after an autosave of that session.
	OS.delay_msec(1100)
	save(auto, "and on", "crash")
	fe.world_save.server_died()
	server.running = false
	await begin.call(path)
	text = words(fe._overlays.back()) if not fe._overlays.is_empty() else ""
	check(text.contains("Factorio ended unexpectedly") and (kept.call() as Array).size() == 3, "Factorio crashed: " + text)
	await press("save")
	await until_on.call()
	check(server.running and holds(server.save_path, "started") and (kept.call() as Array).size() == 3, "from the save after all: the others stay under Kept")
	# Left without saving: said by the player, so nothing is asked, but the autosave isn't written over either.
	OS.delay_msec(1100)
	save(auto, "left behind", "crash")
	await server.stop(false)
	check(Files._read(Files.playing_dir(data).path_join(Files.WORLD_FILE)).get("discarded", false) == true, "world.json says it was left on purpose")
	await begin.call(path)
	check(fe._overlays.is_empty() and server.running and holds(server.save_path, "started") and (kept.call() as Array).any(func(e: Dictionary) -> bool: return holds(e["path"], "left behind")), "left without saving: not asked, and still there")
	# Saved: the autosaves before that are in it, and may be used again.
	OS.delay_msec(1100)
	save(auto, "in the save", "crash")
	OS.delay_msec(1100)
	fe.state = FrontEndScript.State.PLAYING
	fe.session = "launched"
	fe._save_game()
	await asked()
	await press("plain")
	await settled()
	var before: int = (kept.call() as Array).size()
	await begin.call(path)
	check(fe._overlays.is_empty() and server.running and (kept.call() as Array).size() == before and FileAccess.file_exists(auto), "a crash after saving: nothing to ask: %s, %s, %d -> %d, %s, %s" % [fe._overlays, server.running, before, (kept.call() as Array).size(), FileAccess.file_exists(auto), fe.world_save.said])
	# Nobody there to ask.
	fe.world_save.windowless = true
	OS.delay_msec(1100)
	save(auto, "alone", "crash")
	await begin.call(path)
	check(fe._overlays.is_empty() and server.running and holds(server.save_path, "alone"), "without a window the newer one is gone on with: %s, %s, %s, %s" % [fe._overlays, server.running, text_of(server.save_path), kept.call()])
	# Picked in the list by its name: the same question.
	fe.world_save.windowless = false
	OS.delay_msec(1100)
	save(auto, "listed", "crash")
	server.running = false
	fe.state = FrontEndScript.State.MENU
	fe.session = ""
	fe._show_worlds("load")
	for i in fe._saves.size():
		if fe._saves[i]["name"] == "Crash" and fe._saves[i]["source"] == "factorio":
			fe._selected = i
	fe._load_selected()
	check(await asked() == "GoOnFrom" and not server.running, "loaded from the list: asked too")
	await press("cancel")
	await get_tree().process_frame
	check(not server.running, "Cancel: nothing starts")
	fe._clear_overlays()
	fe._hide_progress()
	for e: Dictionary in kept.call():
		Files.forget_kept(e["path"])
	DirAccess.remove_absolute(auto)
	if fe._page != null:
		fe._page.queue_free()
		fe._page = null


## A kept state is played, and the player goes back to that very state from the game, saving what came of it first.
func _back_to_what_was_kept() -> void:
	var path := theirs.path_join("Back to.zip")
	save(path, "started", "back to")
	await play(path)
	server.write.call(server.save_path, "to go back to")
	server.running = false
	Files.put_aside(data)
	var kept := func() -> Array: return Saves.worlds().filter(func(e: Dictionary) -> bool: return e["source"] == "kept" and e["name"] == "Back to")
	check((kept.call() as Array).size() == 1, "it is under Kept: %s" % [kept.call()])
	if (kept.call() as Array).size() != 1:
		return
	var at: String = kept.call()[0]["path"]
	await play(at)
	check(server.save_target_path == path and holds(server.save_path, "to go back to"), "played on, for its save")
	fe._show_worlds("load", true)
	for i in fe._saves.size():
		if fe._saves[i]["path"] == at:
			fe._selected = i
	fe._load_selected()
	for i in 60:
		await get_tree().process_frame
	check(await asked() == "Overwrite", "going back to it asks about the world that is played")
	await press("backup")
	await settled()
	check(holds(path, "played %d" % server.saves) and fe.done == [["switch", at, false]], "that is saved, and the game goes on to what was picked: %s" % [fe.done])
	check(not fe.world_save.said.contains("recycle bin"), "nothing went to the recycle bin: %s" % fe.world_save.said)
	check(holds(at, "to go back to") and FileAccess.file_exists(at.get_basename() + ".json"), "which is still there, and whose it is")
	fe._clear_overlays()
	await play(at)
	check(server.running and server.save_target_path == path and holds(server.save_path, "to go back to"), "and it is played: %s" % server.error)
	# Saved without going back to it: in its save now, so off the list, and in the recycle bin.
	fe._save_game()
	check(await asked() == "Changed" and holds(path, "played %d" % server.saves), "saving it over what came after it is asked about")
	var text := words(fe._overlays.back())
	check(text.contains("since the state you loaded") and not text.contains("outside Zenith"), "and not called a change from outside: %s" % text)
	await press("over")
	await settled()
	var binned := Array(DirAccess.get_files_at(base.path_join("bin"))).filter(func(f: String) -> bool: return f.ends_with(at.get_file()))
	check((kept.call() as Array).is_empty() and not FileAccess.file_exists(at.get_basename() + ".json"), "saved: no longer listed twice")
	check(binned.size() == 1 and holds(base.path_join("bin").path_join(binned[0]), "to go back to"), "and in the recycle bin, not gone: %s" % [binned])
	check(fe.world_save.said.contains("is in the recycle bin"), "which the player is told: %s" % fe.world_save.said)
	server.running = false
	fe._clear_overlays()


func _backups() -> void:
	fe._clear_overlays()
	var refreshed := [0]
	fe.world_save.show_backups(func() -> void: refreshed[0] += 1)
	var window: Control = fe._overlays.back()
	var rows: int = window.find_child("BackupList", true, false).get_child_count()
	check(rows == Files.backups().size() and rows > 3, "the backups are listed: %d" % rows)
	var total := (window.find_child("BackupsTotal", true, false) as Label).text
	check(total.begins_with("%d backups, " % rows) and total.contains("MB"), "how many and how much room: " + total)
	(window.find_child("Restore", true, false) as Button).pressed.emit()
	for i in 60:
		await get_tree().process_frame
	var newest: Dictionary = Files.backups()[0]
	var back := theirs.path_join("%s (2).zip" % newest["name"])
	check(refreshed[0] == 1 and FileAccess.file_exists(back) and FileAccess.get_sha256(back) == FileAccess.get_sha256(newest["path"]) and FileAccess.file_exists(newest["path"]),
		"one is put back as a world of its own: %s" % back)
	# Pressed twice, and a save beside it: each job ends by itself.
	var before := DirAccess.get_files_at(theirs).size()
	fe.world_save.show_backups(func() -> void: pass)
	window = fe._overlays.back()
	(window.find_child("Restore", true, false) as Button).pressed.emit()
	(window.find_child("Restore", true, false) as Button).pressed.emit()
	for i in 90:
		await get_tree().process_frame
	check(fe.world_save._tasks.is_empty() and DirAccess.get_files_at(theirs).size() > before, "Restore pressed twice at once comes to an end")
	fe._clear_overlays()


## The tick is for saving that world again, not for putting another one in its place.
func _save_as_over_ticked() -> void:
	var a := theirs.path_join("Mine now.zip")
	var b := theirs.path_join("Ticked before.zip")
	save(a, "started", "mine now")
	save(b, "hours of play", "ticked before")
	Files.remember(b, Files.world_mark(b), {"choice": "plain", "kept": "an old one.zip"})
	await play(a)
	fe._show_save_as()
	await asked()
	(fe._overlays.back().find_child("SaveName", true, false) as LineEdit).text = "Ticked before"
	await press("SaveAsConfirm")
	var window: String = await asked()
	check(window != "" and holds(b, "hours of play"), "Save as over ANOTHER world that is ticked asks before replacing it: window \"%s\", it holds \"%s\", backups %d" % [window, text_of(b), backups_of("Ticked before").size()])
	if window != "":
		await press("cancel")
	await settled()


## Save as over B, then "Save as a new world" C: the game goes on in C, and B stays B's.
func _save_as_after_all_new() -> void:
	var a := theirs.path_join("First A.zip")
	var b := theirs.path_join("Second B.zip")
	save(a, "started", "first a")
	save(b, "b's own", "second b")
	await play(a)
	fe._show_save_as()
	await asked()
	(fe._overlays.back().find_child("SaveName", true, false) as LineEdit).text = "Second B"
	await press("SaveAsConfirm")
	check(await asked() == "Overwrite", "asked about B")
	await press("new")
	await asked()
	(fe._overlays.back().find_child("SaveName", true, false) as LineEdit).text = "Third C"
	await press("SaveAsConfirm")
	await settled()
	var c := theirs.path_join("Third C.zip")
	check(holds(c, "played %d" % server.saves) and holds(b, "b's own"), "saved as C, B as it was")
	check(server.save_target_path == c and fe.world_save.world["path"] == c, "and the game goes on in C, not in B: %s, %s" % [server.save_target_path.get_file(), str(fe.world_save.world["path"]).get_file()])
	check(Files.same_path(Files.last_played(), c), "Continue is C: " + Files.last_played().get_file())


## Factorio players keep "World 1", "World 2", ... of one world and delete old ones: a deleted one's tick isn't for the others.
func _numbered_saves() -> void:
	var one := theirs.path_join("Numbered 1.zip")
	var two := theirs.path_join("Numbered 2.zip")
	save(one, "one", "numbered")
	save(two, "two", "numbered")
	Files.remember(one, Files.world_mark(one), {"choice": "plain", "kept": "Numbered 1 2026-01-01 10-00.zip"})
	DirAccess.remove_absolute(one)
	await play(two)
	fe._save_game()
	var window: String = await asked()
	if window != "":
		await press("plain")
	await settled()
	check(window == "Overwrite", "a save Zenith never wrote asks, though a deleted one of the same world was ticked: window \"%s\"" % window)
	check(backups_of("Numbered 2").size() == 1, "and its untouched copy is kept: %d" % backups_of("Numbered 2").size())


## An autosave from before Save game, loaded after the session: the world has gone on since, and that is said.
func _older_autosave() -> void:
	var path := theirs.path_join("Later.zip")
	save(path, "started", "later")
	await play(path)
	var auto := server.save_path.get_base_dir().path_join("_autosave2.zip") as String
	server._session_started = int(Time.get_unix_time_from_system())
	save(auto, "autosaved", "later")
	server.record_autosave("_autosave2")
	fe._save_game()
	await asked()
	await press("plain")
	await settled()
	server.record_session_autosaves()  # (launcher.stop does)
	await play(auto)
	fe._save_game()
	var window: String = await asked()
	check(window == "Changed", "an autosave older than the save says the save has gone on: window \"%s\"" % window)
	await press("cancel")
	await settled()
	server.running = false


## One of a Zenith before 0.3.4, which didn't write down what the save was then, in Zenith's own folder.
func _autosave_of_before() -> void:
	var path := mine.path_join("Before.zip")
	var auto := mine.path_join("_autosave4.zip")
	save(auto, "ten o'clock", "before")
	Saves.record_autosave_origin(auto, "Before", path, data)
	OS.delay_msec(1100)
	save(path, "eleven o'clock", "before")
	await play(auto)
	fe._save_game()
	var window := await asked()
	check(window == "Changed" and words(fe._overlays.back()).contains("since the autosave"), "an autosave of an older Zenith whose save went on since asks too: window \"%s\"" % window)
	if window != "":
		await press("cancel")
	await settled()
	server.running = false
	for file: String in [path, auto]:
		DirAccess.remove_absolute(file)


## A world whose name has a sign Zenith's own names can't have.
func _names() -> void:
	var path := theirs.path_join("Bob's #1 & 50%.zip")
	save(path, "started", "bob")
	await play(theirs.path_join("Alpha.zip"))
	fe._show_save_as()
	await asked()
	var row: Button = null
	for l: Label in fe._overlays.back().find_children("*", "Label", true, false):
		if l.text == "Bob's #1 & 50%":
			row = l.get_parent().get_parent() as Button
	check(row != null, "it is in Save as's list")
	if row != null:
		row.pressed.emit()
	await press("SaveAsConfirm")
	var window: String = await asked()
	var text := words(fe._overlays.back()) if window != "" else ""
	check(window == "Overwrite" and text.contains("Bob's #1 & 50%"), "clicked there and Save: asked about that world: window \"%s\" %s; target %s" % [window, text, server.save_target_path.get_file()])
	if window != "":
		await press("cancel")
	await settled()
	# Its autosave.
	await play(path)
	var auto := server.save_path.get_base_dir().path_join("_autosave3.zip") as String
	save(auto, "autosaved bob", "bob")
	server.record_autosave("_autosave3")
	await play(auto)
	check(server.save_target_path == path and server.active_save_name() == "Bob's #1 & 50%", "its autosave has its name: " + server.active_save_name())
	server.running = false


## Names as Factorio's own beside a save it writes: refused for a new world, and a whole save that has one is listed.
func _names_like_factorios() -> void:
	var path := theirs.path_join("MyBase.zip")
	save(path, "started", "mybase")
	save(theirs.path_join("MyBase.bak.zip"), "safety copy", "mybase")
	save(theirs.path_join("Alone.tmp.zip"), "called so", "alone")
	save(theirs.path_join("_autosave7.tmp.zip"), "auto", "mybase")
	FileAccess.open(theirs.path_join("MyBase.tmp.zip"), FileAccess.WRITE).store_string("PK, and half of a save")
	save(theirs.path_join("Old worlds/Deep.bak.zip"), "safety copy", "deep")
	FileAccess.open(theirs.path_join("Old worlds/Deep.tmp.zip"), FileAccess.WRITE).store_string("")
	var names := Saves.worlds().map(func(e: Dictionary) -> String: return e["name"])
	check("MyBase" in names and "MyBase.bak" in names and "Alone.tmp" in names, "a whole save is listed whatever its name: %s" % [names])
	check(not "MyBase.tmp" in names and not "_autosave7.tmp" in names, "what Factorio left half written isn't: %s" % [names])
	fe._worlds_dir = {"source": "factorio", "dir": theirs.path_join("Old worlds"), "root": theirs}
	fe._list_worlds()
	names = fe._saves.map(func(e: Dictionary) -> String: return e["name"])
	check("Deep.bak" in names and not "Deep.tmp" in names, "the same in a folder: %s" % [names])
	fe._worlds_dir = {}
	# Save as and New game take no such name.
	await play(path)
	fe._show_save_as()
	await asked()
	var listed: bool = fe._overlays.back().find_children("*", "Label", true, false).any(func(l: Label) -> bool: return l.text == "MyBase.bak")
	check(listed, "it is in Save as's list too")
	(fe._overlays.back().find_child("SaveName", true, false) as LineEdit).text = "Safety.bak"
	await press("SaveAsConfirm")
	check(str(fe._overlays.back().name) == "Message" and words(fe._overlays.back()).contains(".bak"), "Save as refuses such a name")
	fe._clear_overlays()
	await settled()
	server.running = false
	fe.state = FrontEndScript.State.MENU
	fe.session = ""
	await fe.real_create("Safety.bak", theirs.path_join("Safety.bak.zip"))
	check(not fe._overlays.is_empty() and str(fe._overlays.back().name) == "Message" and fe.state == FrontEndScript.State.MENU, "a new game does as well")
	check(not FileAccess.file_exists(theirs.path_join("Safety.bak.zip")), "and nothing is written")
	fe._clear_overlays()
	for file in ["MyBase.bak", "MyBase.tmp", "Alone.tmp", "_autosave7.tmp", "Old worlds/Deep.bak", "Old worlds/Deep.tmp"]:
		DirAccess.remove_absolute(theirs.path_join(file + ".zip"))


## The game's menu opened and left while a save is being written.
func _menu_while_saving() -> void:
	var path := theirs.path_join("Hasty.zip")
	save(path, "started", "hasty")
	await play(path)
	fe._save_game()
	await asked()
	(fe._overlays.back().find_child("plain", true, false) as Button).pressed.emit()
	fe._save_game()  # again at once
	fe._show_save_as()
	check(server.saves >= 0 and fe._overlays.size() <= 1, "pressed twice: one save")
	await settled()
	check(holds(path, "played %d" % server.saves) and fe._overlays.is_empty(), "and it is saved once, whole")
	server.running = false


## The real start(), create_map() and Cancel, without Factorio: it stops where the server would be started. `sleeper`: a program
## that only waits is Factorio (making the map).
func _launcher_without_factorio() -> Node:
	var s := GDScript.new()
	s.source_code = """extends "res://scripts/menu/server_launcher.gd"
var synced: Array = []
var got_to_server := 0
var slow := 0
var sleeper := false

func _prepare() -> bool:
	error = ""
	_data = _data_dir()
	_exe = _data.path_join("no-factorio.exe")
	if sleeper:
		_exe = "powershell.exe" if OS.get_name() == "Windows" else "/bin/sh"
	return true

func _common() -> Array:
	if not sleeper:
		return super._common()
	# (what follows is a comment to the one, and unused by the other)
	return ["-NoProfile", "-NonInteractive", "-Command", "Start-Sleep 60 #"] if OS.get_name() == "Windows" else ["-c", "exec sleep 60"]

func _sync_mods(save: String, _exact := false) -> bool:
	synced.append(save.get_file())
	for i in slow:
		if slow == 0:
			break
		await get_tree().process_frame
	return true

func _server_settings(_host: Dictionary) -> String:
	got_to_server += 1
	return ""

func _no_start() -> String:
	return "no Factorio in this test"
"""
	s.reload()
	return s.new()


## A load cancelled while its save is still being copied: it must not go on under the world that is loaded next.
func _cancelled_load() -> void:
	var big := theirs.path_join("Big.zip")
	var small := theirs.path_join("Small.zip")
	save(big, "started", "big")
	save(small, "started", "small")
	var playing := Files.playing_dir(data)
	var last := Files.last_played()
	var real := _launcher_without_factorio()
	fe.add_child(real)
	fe.launcher = real
	fe.world_save.launcher = real
	fe._clear_overlays()
	fe.session = ""
	fe.state = FrontEndScript.State.MENU
	fe._launch(big)  # (not waited for: it is copying now)
	check(real._starting and not fe.world_save._tasks.is_empty() and fe.state == FrontEndScript.State.BUSY, "the save is being copied")
	fe._cancel_launch()
	check(not await real.start(small) and real.error.contains("still loading"), "one start at a time: " + real.error)
	fe._launch(small)
	check(fe.state != FrontEndScript.State.MENU and not fe._progress.is_empty(), "Cancel holds the menu until the copy has ended")
	for i in 1200:
		if fe.state == FrontEndScript.State.MENU:
			break
		await get_tree().process_frame
	check(fe.state == FrontEndScript.State.MENU and not real._starting and fe.world_save._tasks.is_empty(), "then the menu is back, and nothing of the cancelled load goes on")
	check(real.synced.is_empty() and real.save_path == "" and real.save_target_path == "" and fe.world_save.world.is_empty() and Files.last_played() == last,
		"cancelled: it is not the world that is played: %s, %s, %s" % [real.synced, real.save_path, fe.world_save.world])
	check(not FileAccess.file_exists(playing.path_join("Big.zip")) and not FileAccess.file_exists(playing.path_join(Files.WORLD_FILE)) and holds(big, "started"),
		"its copy and the note are gone, the save is as it was")
	check(fe._overlays.is_empty() and fe._progress.is_empty(), "and nothing is said about it")
	# The next world is the one that is played, and stays it.
	var started: bool = await real.start(small)
	check(not started and real.got_to_server == 1 and real.synced == ["Small.zip"], "the next one gets as far as the server: %s" % real.error)
	check(real.save_path == playing.path_join("Small.zip") and Files.same_path(real.save_target_path, small) and Files.same_path(str(fe.world_save.world["path"]), small),
		"and is saved into its own save: %s" % real.save_target_path)
	# Cancelled one step later, while the mods are matched: no server is started for it.
	real.slow = 5
	fe._launch(big)
	for i in 1200:
		if real.synced.size() == 2:
			break
		await get_tree().process_frame
	await fe._cancel_launch()
	check(real.synced.size() == 2 and real.got_to_server == 1 and fe.state == FrontEndScript.State.MENU, "cancelled while the mods are matched: no server")
	fe._clear_overlays()
	fe.launcher = server
	fe.world_save.launcher = server
	real.queue_free()
	await get_tree().process_frame


## A second Zenith's load screen while the first one is starting a world: its copy is there, and its Factorio hasn't got the folder yet.
func _two_zeniths() -> void:
	var path := theirs.path_join("First.zip")
	save(path, "started", "first")
	save(theirs.path_join("Second.zip"), "started", "second")
	var first := _launcher_without_factorio()
	fe.add_child(first)
	fe.world_save.launcher = first
	first.world_save = fe.world_save
	first.slow = 1000000
	var ended := [false]
	var starting := func() -> void:
		await first.start(path)
		ended[0] = true
	starting.call()
	await _until(func() -> bool: return not first.synced.is_empty())
	var copy := Files.playing_dir(data).path_join("First.zip")
	check(holds(copy, "started") and not ended[0], "the first Zenith has its copy and is matching the mods")
	if OS.get_name() != "Windows":
		print("a second Zenith: NOT RUN, elsewhere than on Windows it takes a program of its own")
	# The second one is another program: it only sees the file the first one holds.
	var held: FileAccess = Files._starting
	Files._starting = null
	if held == null or OS.get_name() != "Windows":
		Files._starting = held
	var second := _launcher_without_factorio()
	fe.add_child(second)
	var its_worlds: Node = load("res://scripts/menu/world_save.gd").new()
	its_worlds.fe = fe
	its_worlds.launcher = second
	fe.add_child(its_worlds)
	fe.launcher = second
	fe._put_aside()
	check(FileAccess.file_exists(copy) and FileAccess.file_exists(Files.playing_dir(data).path_join(Files.WORLD_FILE)), "the second one's load screen leaves the first one's copy alone")
	second.world_save = its_worlds
	check(OS.get_name() != "Windows" or not await second.start(theirs.path_join("Second.zip")) and second.error.contains("Another Zenith") and holds(copy, "started"),
		"nor does it play in the same folder: " + second.error)
	Files._starting = held
	first.slow = 0
	await _until(func() -> bool: return ended[0])
	check(ended[0] and first.got_to_server == 1 and FileAccess.file_exists(copy), "the first one goes on to its server")
	# Its start has ended, here without a server: the folder is free again.
	fe._put_aside()
	check(not FileAccess.file_exists(copy), "then the folder is free")
	fe.launcher = server
	fe.world_save.launcher = server
	for n: Node in [first, second, its_worlds]:
		n.queue_free()
	await get_tree().process_frame


## What was played can't be written as Zenith ends: said at the next start, once.
func _lost_on_leaving() -> void:
	var path := theirs.path_join("Lost.zip")
	save(path, "started", "lost")
	var next_start := func() -> void:
		fe._clear_overlays()
		fe.state = FrontEndScript.State.MENU
		fe.session = ""
		fe._show_main_menu()
		for i in 5:
			await get_tree().process_frame
	await play(path)
	server.dead = "the disk is full: 12 MB more needed"
	await server.stop(true)
	await next_start.call()
	var text := words(fe._overlays.back()) if not fe._overlays.is_empty() else ""
	check(text.contains("The last minutes of \"Lost\" could not be saved: the disk is full: 12 MB more needed.") and text.contains("Your save from " + Saves.when(FileAccess.get_modified_time(path)) + " is unchanged.")
		and holds(path, "started"), "the next start says what was lost and why: " + text)
	if not fe._overlays.is_empty():
		fe._pop_overlay()
	await get_tree().process_frame
	await next_start.call()
	check(fe._overlays.is_empty(), "once")
	# The disk is so full that not even that can be written down: nothing is said, and nothing breaks.
	await play(path)
	Files.SafeFile.arrives_for_test = 5
	await server.stop(true)
	Files.SafeFile.arrives_for_test = -1
	Files.SafeFile.untold()
	await next_start.call()
	check(fe._overlays.is_empty() and not server.running and holds(path, "started"), "no room for the note either: harmless")
	check(str(server.get("unsaid")).contains("The last minutes of \"Lost\" could not be saved"), "it is said at once instead: %s" % server.get("unsaid"))
	if fe.has_method("_say_unsaid"):
		fe.call("_say_unsaid")
		check(not fe._overlays.is_empty() and words(fe._overlays.back()).contains("Lost"), "on screen")
		fe._clear_overlays()
	server.dead = ""
	fe._clear_overlays()
	if fe._page != null:
		fe._page.queue_free()
		fe._page = null
	Files.put_aside(data)


func _until(done: Callable) -> void:
	var started := Time.get_ticks_msec()
	while not done.call() and Time.get_ticks_msec() - started < 20000:
		await get_tree().process_frame


## A new game cancelled while Factorio makes its map: that ends too, before another world can be loaded.
func _cancelled_new_game() -> void:
	var small := theirs.path_join("Small.zip")  # (_cancelled_load)
	var path := theirs.path_join("Given up.zip")
	var real := _launcher_without_factorio()
	real.player_mods = false
	real.sleeper = true
	fe.add_child(real)
	fe.launcher = real
	fe.world_save.launcher = real
	fe._clear_overlays()
	fe.session = ""
	fe.state = FrontEndScript.State.MENU
	var making := func() -> bool: return real._helper_pid > 0
	var in_menu := func() -> bool: return fe.state == FrontEndScript.State.MENU
	fe.real_create("Given up", path)  # (not waited for: its map is being made)
	await _until(making)
	var creator: int = real._helper_pid
	check(creator > 0 and Programs.running(creator) and real._starting and fe.state == FrontEndScript.State.BUSY, "the map is being made")
	var made: String = real.made_path(path)
	var half := made.get_basename() + ".tmp.zip"
	check(not Files.inside(made, theirs), "Factorio makes it in a folder of Zenith's own")
	save(made, "half", "half")
	save(half, "half", "half")
	save(path, "another program's", "another program's")  # (saved under that name meanwhile)
	fe._cancel_launch()
	check(not await real.start(small) and real.error.contains("still loading"), "no start beside it: " + real.error)
	fe._launch(small)
	check(fe.state == FrontEndScript.State.BUSY and real._starting, "Cancel holds the menu until Factorio has ended")
	await _until(in_menu)
	check(in_menu.call() and not real._starting and not Programs.running(creator), "then the menu is back, and Factorio makes no map any more")
	check(not FileAccess.file_exists(made) and not FileAccess.file_exists(half) and holds(path, "another program's"), "nothing of the new world is left, and a save that came to its name meanwhile is")
	save(made, "made", "made")
	check(not real._put_made(made, path) and holds(path, "another program's") and holds(made, "made") and real.error.contains("by now") and real.error.contains(made), "done, and the name is taken by now: both stay, and it is said where: " + real.error)
	DirAccess.remove_absolute(path)
	real.create_map(path, {}, "")
	await _until(making)
	check(holds(made, "made") and real.made_path(path) != made, "a finished one that got no place isn't thrown away or written over by the next")
	await real.cancel_start()
	DirAccess.remove_absolute(made)
	save(made, "made", "made")
	check(real._put_made(made, path) and holds(path, "made") and not FileAccess.file_exists(made), "a new world gets its place")
	DirAccess.remove_absolute(path)
	check(fe._overlays.is_empty() and fe._progress.is_empty() and real.got_to_server == 0, "nothing is said about it, and it isn't started")
	# The next world is left alone.
	real.sleeper = false
	fe._launch(small)
	await _until(in_menu)
	check(real.got_to_server == 1 and Files.same_path(real.save_target_path, small) and not fe._overlays.is_empty() and words(fe._overlays.back()).contains("no Factorio in this test"),
		"the next one gets as far as the server: %s, %s" % [real.save_target_path, real.error])
	fe._clear_overlays()
	real.sleeper = true
	if OS.get_name() == "Windows":  # (elsewhere an open file can be removed)
		await _given_up_but_held(real, path, making)
	# A save that was there before stays.
	real.create_map(small, {}, "")
	await _until(making)
	creator = real._helper_pid
	await real.cancel_start()
	check(creator > 0 and not real._starting and not Programs.running(creator) and holds(small, "started"), "a save that was there before is never removed")
	await _closed_while_cancelling(real, path, making)
	fe._clear_overlays()
	fe.launcher = server
	fe.world_save.launcher = server
	real.queue_free()
	Files.put_aside(data)
	await get_tree().process_frame


## Another program holds what was written of a cancelled world: tried again, and when it stays it goes with the next one.
func _given_up_but_held(real: Node, world: String, making: Callable) -> void:
	var path: String = real.made_path(world)
	for stays: bool in [false, true]:
		real.create_map(world, {}, "")
		await _until(making)
		var creator: int = real._helper_pid
		save(path, "held", "held")
		var holder := FileAccess.open(path, FileAccess.READ)
		real.cancel_start()
		await _until(func() -> bool: return not Programs.running(creator))
		if not stays:
			await get_tree().create_timer(0.7).timeout
			check(real._starting and FileAccess.file_exists(path), "held: Zenith goes on trying")
			holder.close()
		await _until(func() -> bool: return not real._starting)
		if not stays:
			check(not FileAccess.file_exists(path), "let go after a moment: nothing of the new world is left")
			continue
		check(not real._starting and FileAccess.file_exists(path), "held for good: Cancel comes to its end all the same")
		check(not FileAccess.file_exists(world), "and no list has it")
		holder.close()
		real.create_map(world, {}, "")
		await _until(making)
		check(not FileAccess.file_exists(path), "it goes when the next one is made")
		await real.cancel_start()


## The window closed while a cancelled world is still coming to its end: Zenith ends after it, and the menu stays away. (_quit goes
## no further than a performance test under way, which this stands in for.)
func _closed_while_cancelling(real: Node, path: String, making: Callable) -> void:
	var s := GDScript.new()
	s.source_code = "extends Node\nvar ended := false\nfunc cancel() -> void:\n\tended = true\n"
	s.reload()
	var test: Node = s.new()
	fe.add_child(test)
	fe._perf = test
	fe.state = FrontEndScript.State.BUSY
	real._stopping = true
	fe.real_quit(true)
	check(not test.ended and not fe._quitting, "a world is being saved as its server stops: closing the window waits for the player")
	fe._cancelling = true
	fe.real_quit(true)
	await get_tree().process_frame
	check(fe._quitting and not test.ended, "a cancelled one's server is being stopped: Zenith ends, once it has")
	fe._cancelling = false
	real._stopping = false
	await _until(func() -> bool: return test.ended)
	check(test.ended, "and then it does")
	# The same with a map being made.
	test.ended = false
	fe._quitting = false
	fe.state = FrontEndScript.State.MENU
	fe.real_create("Given up", path)
	await _until(making)
	var creator: int = real._helper_pid
	fe._cancel_launch()
	fe.real_quit(true)
	await _until(func() -> bool: return test.ended)
	check(test.ended and creator > 0 and not real._starting and not Programs.running(creator) and fe.state == FrontEndScript.State.BUSY, "closed while a new game is cancelled: Factorio first, and no menu in between")
	# Closed at once, without Cancel: the world that was being made isn't left behind either.
	test.ended = false
	fe._quitting = false
	fe._hide_progress()
	fe.state = FrontEndScript.State.MENU
	fe.real_create("Given up", path)
	await _until(making)
	creator = real._helper_pid
	path = real.made_path(path)
	var half := path.get_basename() + ".tmp.zip"
	save(path, "half", "half")
	save(half, "half", "half")
	fe.real_quit(true)
	check(not test.ended and fe._quitting, "closed while a map is made: Factorio ends first")
	await _until(func() -> bool: return test.ended)
	check(test.ended and creator > 0 and not real._starting and not Programs.running(creator) and fe._overlays.is_empty(), "then Zenith does, and nothing is said about a failure")
	check(not FileAccess.file_exists(path) and not FileAccess.file_exists(half), "and nothing of the new world is left")
	fe._perf = null
	fe._quitting = false
	fe._hide_progress()
	fe.state = FrontEndScript.State.MENU
	test.queue_free()


func _row_of(page: Control, name: String, beside: String) -> Button:
	for b: Button in page.find_children("*", "Button", true, false):
		if b.is_queued_for_deletion():
			continue
		var l := b.find_child("RowName", true, false) as Label
		var which := b.find_child("Beside", true, false) as Label
		if l != null and l.text == name and (which.text if which != null else "") == beside:
			return b
	return null


## Factorio's save and Zenith's copy of it under one name; a name that is too long.
func _same_names() -> void:
	fe.state = FrontEndScript.State.MENU
	fe.session = ""
	var long := "A very long name ".repeat(9).strip_edges()
	save(theirs.path_join("Twice.zip"), "started", "twice")
	save(mine.path_join("Twice.zip"), "copied", "twice")
	save(theirs.path_join("Two worlds.zip"), "started", "two a")
	save(mine.path_join("Two worlds.zip"), "started", "two b")
	save(theirs.path_join(long + ".zip"), "started", "long")
	for mode: String in ["in_place", "copy"]:
		Settings.set_value("factorio", "save_mode", mode)
		fe._show_main_menu()
		await get_tree().process_frame
		fe._show_worlds("load")
		check(_row_of(fe._page, "Twice", "Factorio's own save") != null and _row_of(fe._page, "Twice", "Zenith's copy of Factorio's save") != null, "%s: two of one name say which is which" % mode)
		check(_row_of(fe._page, "Two worlds", "Zenith's own save") != null, "%s: and one that is no copy isn't called one" % mode)
		check(_row_of(fe._page, "Alpha", "") != null, "%s: one alone needs no second line" % mode)
		var row := _row_of(fe._page, long, "")
		check(row != null and row.tooltip_text == long, "%s: a long name is whole in the tooltip" % mode)
		if row != null:
			await get_tree().process_frame
			await get_tree().process_frame
			var l := row.find_child("RowName", true, false) as Label
			check(l.text_overrun_behavior == TextServer.OVERRUN_TRIM_ELLIPSIS and l.get_minimum_size().x < 40 and l.size.x < l.get_theme_font("font").get_string_size(long).x,
				"%s: and ends with … in its row" % mode)
	fe._show_main_menu()
	await get_tree().process_frame
	fe._report_bug()
	check(words(fe._overlays.back()).contains("GitHub gets Zenith's version and the zip's name as soon as its page opens"), "Report a bug says what GitHub gets before anything is posted")
	fe._pop_overlay()
	Settings.reset_value("factorio", "save_mode")


func _key(code: Key, unicode := 0) -> void:
	for down in [true, false]:
		var ev := InputEventKey.new()
		ev.keycode = code
		ev.physical_keycode = code
		ev.unicode = unicode
		ev.pressed = down
		get_viewport().push_input(ev)
		await get_tree().process_frame


## Real key presses: Esc is Cancel in every one of the windows, Enter in Save as is Save.
func _keyboard() -> void:
	var path := theirs.path_join("Keys.zip")
	save(path, "started", "keys")
	await play(path)
	fe._save_game()
	await asked()
	await _key(KEY_ENTER)
	check(not fe._overlays.is_empty() and holds(path, "started"), "Enter alone overwrites nothing")
	await _key(KEY_ESCAPE)
	await settled()
	check(fe._overlays.is_empty() and holds(path, "started"), "Esc: Cancel")
	fe._ask_exit_to_menu()
	await asked()
	await _key(KEY_ESCAPE)
	await settled()
	check(fe._overlays.is_empty() and fe.done.is_empty() and server.running, "Esc while leaving: the game goes on")
	fe._show_save_as()
	await asked()
	for i in 5:
		await get_tree().process_frame
	var edit := fe._overlays.back().find_child("SaveName", true, false) as LineEdit
	check(edit.has_focus(), "the name can be typed at once")
	edit.text = "Keys typed"
	await _key(KEY_ENTER)
	await settled()
	check(holds(theirs.path_join("Keys typed.zip"), "played %d" % server.saves) and fe._overlays.is_empty(), "Enter saves under that name")
	fe._show_save_as()
	await asked()
	for i in 5:
		await get_tree().process_frame
	(fe._overlays.back().find_child("SaveName", true, false) as LineEdit).text = "Keys"
	await _key(KEY_ENTER)
	check(await asked() == "Overwrite" and holds(path, "started"), "Enter on a name that is taken asks, and that Enter doesn't answer it")
	await _key(KEY_ESCAPE)
	await settled()
	fe._show_save_as()
	await asked()
	await _key(KEY_ESCAPE)
	if not fe._overlays.is_empty():
		await _key(KEY_ESCAPE)  # (the first one leaves the text field)
	await settled()
	check(fe._overlays.is_empty(), "Esc leaves Save as")
	server.running = false


## Every window of saving on a small screen with a large interface.
func _large_ui() -> void:
	var was: float = Kit.scale
	var path := theirs.path_join(("Large " + "name ".repeat(24)).strip_edges() + ".zip")
	save(path, "started", "large")
	for case: Array in [[1.5, Vector2(1920, 1080)], [1.5, Vector2(1366, 768)], [2.0, Vector2(1920, 1080)]]:
		Kit.scale = case[0]
		await play(path)
		for what: String in ["_save_game", "_ask_quit", "_show_save_as", "changed", "backups"]:
			match what:
				"changed":
					save(path, "in Factorio", "large")
					fe._ask_quit()
				"backups":
					fe.world_save.show_backups(func() -> void: pass)
				_:
					fe.call(what)
			await asked()
			var o: Control = fe._overlays.back()
			var frame := (o.get_child(0) as Control).get_child(0) as Control
			for i in 3:
				await get_tree().process_frame
			var need := frame.get_combined_minimum_size()
			check(need.x <= (case[1] as Vector2).x and need.y <= (case[1] as Vector2).y, "%s fits at %d %% on %s: %s" % [what, int(float(case[0]) * 100), case[1], need])
			fe._pop_overlay()
			await settled()
		save(path, "started", "large")
	# The end of Combine: as it mostly is, and with all it can have to say.
	Kit.scale = 1.5
	var folder := "C:/Homes/A long name/AppData/Roaming/Godot/app_userdata/Zenith/saves/"
	var usual := {"done": 23, "todo": [], "kept": [folder + "Zenith moved these to Factorio"], "left": [], "twice": []}
	var all := usual.merged({"todo": [1, 2], "left": range(12).map(func(i: int) -> Array: return ["A world with a longer name %d" % i, "Factorio's folder Zenith has a world of this name already"]),
		"twice": range(6).map(func(i: int) -> String: return folder + "A world with a longer name %d.zip" % i)}, true)
	for run: Dictionary in [usual, all]:
		fe.combine._say(fe.combine.result(run))
		var o: Control = fe._overlays.back()
		for i in 3:
			await get_tree().process_frame
		var need := ((o.get_child(0) as Control).get_child(0) as Control).get_combined_minimum_size()
		check(need.x <= 1280 and need.y <= 720, "the end of Combine (%s) fits at 150 %% on 1280x720: %s" % ["usual" if run == usual else "all", need])
		fe._pop_overlay()
	Kit.scale = was
	server.running = false


## Zenith's own worlds among Factorio's saves: the window, its two buttons, closed, stopped, and what Settings has.
func _combining() -> void:
	var combine: Node = fe.combine
	combine.windowless = false
	combine.launcher = server
	server.running = false
	fe.state = FrontEndScript.State.MENU
	fe.session = ""
	fe._clear_overlays()
	var opened: Array = []
	combine.open_folder = func(dir: String) -> void: opened.append(dir)
	combine.Combine.ask_factorio = func() -> bool: return false
	var asks := func(after_world := false) -> bool:
		combine._asked = false
		await combine.at_start(after_world)
		return not fe._overlays.is_empty()
	var n: int = combine.Combine.found()["saves"].size()
	check(n > 1, "(there are worlds in Zenith's own folder: %d)" % n)
	check(not await asks.call(), "in a source checkout, and with a saves folder that isn't the usual one, it never asks by itself")
	Paths.keep_in_user_data = true
	check(combine._may_ask(false) == (Settings.arg_value("--saves-dir=") == ""), "(asked where a player has it)")
	check(await asks.call(), "asked on the first main menu")
	if fe._overlays.is_empty():
		Paths.keep_in_user_data = false
		return
	var o: Control = fe._overlays.back()
	var text := words(o)
	print("--- the window:\n%s\n---" % text)
	check(str(o.name) == "CombineSaves" and text.contains(combine.TITLE) and text.contains("%d of them" % n) and text.contains("\"Zenith\" inside Factorio's saves folder") and text.contains("Nothing is overwritten or deleted"), "it says what it is about")
	var buttons := o.find_children("*", "Button", true, false).map(func(b: Button) -> String: return b.text).filter(func(t: String) -> bool: return t != "")
	check(buttons == ["I'll do it myself", "Combine"], "two buttons: %s" % [buttons])
	fe._pop_overlay()  # X or Esc
	check(str(Settings.get_value("factorio", "saves_combined")) == "" and combine.Combine.found()["saves"].size() == n, "closed: nothing happens")
	await combine.at_start(true)
	check(fe._overlays.is_empty(), "nor is it asked twice in one run")
	check(await asks.call(true), "but at the next start, also after a world the launcher started")
	await press("Myself")
	text = words(fe._overlays.back())
	check(str(Settings.get_value("factorio", "saves_combined")) == "myself" and opened.is_empty() and text.contains(combine.Combine.native(mine)) and text.contains(combine.Combine.native(theirs)) and combine.Combine.found()["saves"].size() == n, "I'll do it myself: both folders are named, nothing is moved: " + text)
	await press("OpenFolders")
	check(opened == [mine, theirs] and fe._overlays.is_empty(), "and opened when wanted: %s" % [opened])
	check(not await asks.call(), "and never asked again")
	# From Settings, with Factorio running first.
	var from_settings := func() -> void:
		get_tree().call_group("combine_saves", "ask")
		for i in 2000:
			await get_tree().process_frame
			if not fe._overlays.is_empty():
				return
	combine.Combine.ask_factorio = func() -> bool: return true
	await from_settings.call()
	await press("Combine")
	var moved := func() -> void:
		for i in 8000:
			await get_tree().process_frame
			if not combine.busy() and not fe._overlays.is_empty():
				return
	await moved.call()
	check(words(fe._overlays.back()).contains("Factorio is running") and combine.Combine.found()["saves"].size() == n, "Factorio runs: said, with Try again")
	fe._clear_overlays()
	combine.Combine.ask_factorio = func() -> bool: return false
	# None of them can be moved: that is an answer too.
	Settings.set_value("factorio", "saves_combined", "")
	var rename: Callable = combine.Combine.rename
	combine.Combine.rename = func(_from: String, _into: String) -> String: return "Access is denied."
	await from_settings.call()
	await press("Combine")
	await moved.call()
	combine.Combine.rename = rename
	check(words(fe._overlays.back()).contains("No world was moved") and combine.Combine.found()["saves"].size() == n, "none can be moved: said")
	fe._clear_overlays()
	check(not await asks.call(), "and not asked again at each start")
	Settings.set_value("factorio", "saves_combined", "")
	# Cancel: the world on its way is ended, the others stay.
	combine.Combine.step = func(at_step: String) -> void:
		if at_step == "arrived":
			combine._stop = true
	await from_settings.call()
	await press("Combine")
	await moved.call()
	combine.Combine.step = func(_at_step: String) -> void: pass
	text = words(fe._overlays.back())
	check(combine.Combine.found()["saves"].size() == n - 1 and text.contains("Stopped: ") and not FileAccess.file_exists(combine.Combine.marker_path()), "stopped: one moved, the others stay: " + text)
	fe._clear_overlays()
	await from_settings.call()
	await press("Combine")
	await moved.call()
	text = words(fe._overlays.back())
	print("--- the end:\n%s\n---" % text)
	check(combine.Combine.found()["saves"].is_empty() and text.contains("now in") and str(Settings.get_value("factorio", "saves_combined")) == "combined" and Saves.zenith_dir() == theirs.path_join("Zenith"), "Combine: moved, and said where")
	fe._clear_overlays()
	check(not await asks.call(), "nothing new: not asked again")
	await from_settings.call()
	check(words(fe._overlays.back()).contains("no worlds in Zenith's own folder"), "from Settings it says that there is nothing: " + words(fe._overlays.back()))
	fe._clear_overlays()
	save(mine.path_join("Played in 0.3.3.zip"), "since", "of 0.3.3")
	check(await asks.call() and words(fe._overlays.back()).contains("older Zenith"), "an older Zenith saved in the old folder: asked again")
	fe._clear_overlays()
	DirAccess.remove_absolute(mine.path_join("Played in 0.3.3.zip"))
	combine.windowless = true
	Paths.keep_in_user_data = false
	# A moved world is Zenith's as before; an old shortcut finds it; its name is taken.
	var one := ""
	for e: Dictionary in Saves.worlds():
		if not e.get("folder", false) and str(e["path"]).get_base_dir() == theirs.path_join("Zenith"):
			one = str(e["path"])
	check(one != "" and not fe._is_factorios(one) and fe._is_factorios(theirs.path_join("x.zip")), "they are in the list, as Zenith's: " + one)
	var called := one.get_file().get_basename()
	check(fe._name_problem("Not there yet", "") == "" and fe._name_problem(called, Files.new_world_path(called)) != "" and fe._named_world(called) == one and fe._named_world(mine.path_join(one.get_file())) == one, "its name is taken, and an old shortcut finds it: " + fe._named_world(called))
	# While worlds are moved, none is started.
	var real: Node = load("res://scripts/menu/server_launcher.gd").new()
	fe.add_child(real)
	check(not real.moved_meanwhile([one]) and real.moved_meanwhile([one, mine.path_join("Gone.zip")]), "a save that was moved while its copy was made isn't played")
	combine.Combine._claim()
	check(not await real.start(one) and real.error == real.MOVING and not await real.create_map(mine.path_join("Now.zip"), "default", ""), "no world while saves are moved: " + real.error)
	check(real.moved_meanwhile([one]), "nor when that began while the copy was made")
	combine.Combine._release()
	real.queue_free()
	# Closed while worlds are moved: that waits for the one on its way.
	combine._moving = true
	check(combine.closing() and combine._stop and combine._close, "the window closes after the world on its way")
	combine._moving = false
	combine._stop = false
	combine._close = false
	check(not combine.closing(), "(and at once otherwise)")
	# Zenith ended between two steps of moving the world played last: Continue is that world all the same.
	var at := mine.path_join("Played last.zip")
	save(at, "played", "played last")
	Files.note_last(at)
	var there := theirs.path_join("Zenith/Played last.zip")
	combine.Combine._note({"from": at, "to": there, "size": FileAccess.get_size(at), "is": Files.fingerprint(at), "mark": Files.world_mark(at), "state": "moving"}, combine.Combine.load_list()["moves"])
	Files._write(combine.Combine.marker_path(), {"pid": 0, "at": 0})
	DirAccess.rename_absolute(at, there)
	await fe.open_menu()
	for i in 200:
		if fe._page != null and fe._page.name == "MainMenu" and fe._progress.is_empty():
			break
		await get_tree().process_frame
	var goes_on := fe._page.find_child("Continue", true, false) as Button
	check(goes_on != null and goes_on.tooltip_text.contains("Played last") and Files.last_played() == there and not FileAccess.file_exists(combine.Combine.marker_path()), "after a crash the move is ended before the menu is there: " + (goes_on.tooltip_text if goes_on != null else "no Continue"))
	fe._clear_overlays()


## An older Zenith left no record of the worlds it played. They are Zenith's own all the same: the first save asks nothing and keeps one
## backup, in Zenith's folder, combined, and combined by a run that broke off. One the player moved there by hand is asked about, once.
func _of_an_older_zenith() -> void:
	var C: GDScript = fe.combine.Combine
	var asks: Callable = C.ask_factorio
	var server_asks: Callable = C.ask_server
	var when := str(Settings.get_value("factorio", "backup_when"))
	Settings.set_value("factorio", "backup_when", "first")
	C.ask_factorio = func() -> bool: return false
	C.ask_server = func() -> bool: return false
	var old := base.path_join("older/saves")
	var there := theirs.path_join("Zenith")
	Settings.set_value("factorio", "saves", old)
	server.running = false
	DirAccess.remove_absolute(Files.choices_path())  # (it had none)
	save(old.path_join("Old moved.zip"), "started", "old moved")
	save(old.path_join("Old bare.zip"), "started", "")  # (without a level-init.dat, as Factorio writes some)
	save(old.path_join("Old bare on.zip"), "started", "")
	var run: Dictionary = C.go()
	save(there.path_join("Old bare on.zip"), "started", "")
	check(run["done"] == 3 and FileAccess.file_exists(there.path_join("Old moved.zip")), "(combined: %s)" % [run])
	# The other one got its new name, and nothing that follows.
	for broken: Array in [["Old broken off", "old broken off"], ["Old bare broken off", ""]]:
		var from := old.path_join(broken[0] + ".zip")
		var into := there.path_join(broken[0] + ".zip")
		save(from, "started", broken[1])
		C._note({"from": from, "to": into, "size": FileAccess.get_size(from), "is": Files.fingerprint(from), "mark": Files.world_mark(from), "state": "moving", "at": Time.get_unix_time_from_system()}, C.load_list()["moves"])
		Files._write(C.marker_path(), {"pid": 0, "at": 0})
		DirAccess.rename_absolute(from, into)
		C.resume()
	# Without that file another save under the name can't be told but by what is in it.
	save(there.path_join("Old bare on.zip"), "from Factorio", "")
	save(old.path_join("Old here.zip"), "started", "old here")
	save(there.path_join("Moved by hand.zip"), "started", "moved by hand")
	save(old.path_join("Old bare here.zip"), "started", "")
	for row: Array in [[old, "Old here", 0], [there, "Old moved", 0], [there, "Old broken off", 0], [there, "Moved by hand", 1],
			[old, "Old bare here", 0], [there, "Old bare", 0], [there, "Old bare broken off", 0], [there, "Old bare on", 1]]:
		var name := str(row[1])
		var path := str(row[0]).path_join(name + ".zip")
		var note: String = fe.WorldSave.source_note({"path": path, "name": name, "source": "server"})
		check(note.contains("asks before it first overwrites it") == (row[2] == 1), "%s: what the list says: %s" % [name, note])
		await play(path)
		var windows := 0
		var kept: Array = []
		for i in 3:
			fe._save_game()
			for frame in 3000:
				await get_tree().process_frame
				if not fe._overlays.is_empty() or (not fe.world_save.busy() and fe._progress.is_empty()):
					break
			if not fe._overlays.is_empty():
				windows += 1
				await press("backup")
			await settled()
			check(holds(path, "played %d" % server.saves), "%s: saved, time %d: %s" % [name, i + 1, fe.world_save.said])
			kept.append(backups_of(name).size())
		check(windows == row[2] and kept == [1, 1, 1] and text_of(str(backups_of(name)[0]["path"])) == ("from Factorio" if name == "Old bare on" else "started"), "%s: %d questions, backups after each save %s" % [name, windows, kept])
		server.running = false
	# Zenith's saves folder is set to a second Factorio's own (unpacked from a zip): those are Factorio's saves, and asked about.
	var other := base.path_join("second Factorio")
	var theirs_too := other.path_join("saves/Of the second.zip")
	save(theirs_too, "started", "of the second")
	Settings.set_value("factorio", "saves", other.path_join("saves"))
	check(not fe.WorldSave._first_time(theirs_too, {}), "(any folder)")
	FileAccess.open(other.path_join("player-data.json"), FileAccess.WRITE).store_string("{}")
	await play(theirs_too)
	fe._save_game()
	var second: String = await asked()
	check(second == "Overwrite" and holds(theirs_too, "started"), "another Factorio's saves folder set as Zenith's: asked: " + second)
	fe._clear_overlays()
	await settled()
	server.running = false
	Settings.set_value("factorio", "saves", old)
	# The quiet backup can't be made: said, and nothing is written.
	var last := old.path_join("Old no room.zip")
	save(last, "started", "old no room")
	await play(last)
	Files._space_for_test = 1000
	fe._save_game()
	var window: String = await asked()
	Files._space_for_test = -1
	check(window != "" and words(fe._overlays.back()).contains("nothing was overwritten") and holds(last, "started") and backups_of("Old no room").is_empty(), "no backup, nothing written: " + words(fe._overlays.back()))
	fe._clear_overlays()
	await settled()
	# Every time: as it was.
	Settings.set_value("factorio", "backup_when", "every")
	fe._save_game()
	check(await asked() == "Overwrite", "Every time asks about them too")
	fe._clear_overlays()
	await settled()
	Settings.set_value("factorio", "backup_when", when)
	server.running = false
	Settings.set_value("factorio", "saves", mine)
	C.ask_factorio = asks
	C.ask_server = server_asks
	DirAccess.remove_absolute(C.list_path())
	for file in DirAccess.get_files_at(there):
		DirAccess.remove_absolute(there.path_join(file))
	DirAccess.remove_absolute(there)


## Always play a copy: as before.
func _as_a_copy() -> void:
	Settings.set_value("factorio", "save_mode", "copy")
	var path := theirs.path_join("Alpha.zip")
	var before := FileAccess.get_sha256(path)
	fe.state = FrontEndScript.State.MENU
	fe.session = ""
	fe._show_worlds("load")
	var page := words(fe._page)
	check(page.contains("Factorio's saves (loaded as a copy)") and page.contains("Server saves (server/saves)") and fe._page.find_child("BackupsButton", true, false) == null, "a copy: the two lists again: " + page)
	for i in fe._saves.size():
		if fe._saves[i]["name"] == "Alpha" and fe._saves[i]["source"] == "factorio":
			fe._selected = i
	fe._worlds_mode = "host"
	await fe._load_selected()
	check(FileAccess.file_exists(mine.path_join("Alpha.zip")) and FileAccess.get_sha256(mine.path_join("Alpha.zip")) == before, "a copy: Factorio's save is copied to Zenith's saves")
	fe._clear_overlays()
	await play(mine.path_join("Alpha.zip"))
	check(server.world_save == null and server.save_path == mine.path_join("Alpha.zip") and not fe._playing_in_place(), "a copy: the server runs on that")
	fe._ask_exit_to_menu()
	await asked()
	await press("SaveConfirm")
	check(fe.done == [["leave", true]] and FileAccess.get_sha256(path) == before, "a copy: the server saves as it stops, no question, Factorio's save untouched")
	await _closing_a_copy(mine.path_join("Alpha.zip"))
	check(FileAccess.get_sha256(path) == before, "a copy: closing during a save leaves Factorio's save untouched")
	await _own_worlds_as_a_copy()
	Settings.reset_value("factorio", "save_mode")


## A save the player put into the folder Zenith by hand was never written by Zenith: its state is kept once before the first write, however
## it is played. One that was moved there by the combining, or made in Zenith, isn't.
func _put_there_by_hand() -> void:
	var there := theirs.path_join("Zenith")
	var backups := func(name: String) -> Array: return Files.backups().filter(func(b: Dictionary) -> bool: return b["name"] == name).map(func(b: Dictionary) -> String: return text_of(b["path"]))
	# Played in place: the one question, and a backup.
	Settings.set_value("factorio", "save_mode", "in_place")
	var one := there.path_join("By hand.zip")
	save(one, "from Factorio", "by hand")
	await play(one)
	fe._save_game()
	var window: String = await asked()
	if window != "":
		await press("plain")
	await settled()
	check(window != "" and backups.call("By hand") == ["from Factorio"] and not holds(one, "from Factorio"), "in place, put there by hand: asked once and kept: %s %s" % [window, backups.call("By hand")])
	server.running = false
	# As a copy: nothing is asked, and it is kept all the same.
	Settings.set_value("factorio", "save_mode", "copy")
	var two := there.path_join("By hand too.zip")
	save(two, "from Factorio", "by hand too")
	for i in 2:
		await play(two)
		check(backups.call("By hand too") == ["from Factorio"] and holds(two, "from Factorio"), "always a copy: kept before anything is written, once: %s" % [backups.call("By hand too")])
		server.running = false
	# Played on in Factorio before Zenith ever wrote it: that state counts.
	save(two, "played on in Factorio", "by hand too")
	for i in 2:
		await play(two)
		OS.delay_msec(1100)
		check(await server.save(), "(saved)")
		server.running = false
	check(backups.call("By hand too").size() == 2 and backups.call("By hand too").has("played on in Factorio") and fe._overlays.is_empty(), "the state before the first write, and from then on none: %s" % [backups.call("By hand too")])
	# Save as over one that Zenith never wrote.
	var three := there.path_join("Over it.zip")
	save(three, "from Factorio", "over it")
	await play(two)
	check(await server.save_as("Over it", three) and not holds(three, "from Factorio") and backups.call("Over it") == ["from Factorio"], "Save as over such a one keeps it too: %s" % [backups.call("Over it")])
	server.running = false
	# Zenith's own: moved by the combining, or made in Zenith.
	var moved := there.path_join("Moved there.zip")
	var made := there.path_join("Made here.zip")
	save(moved, "mine", "moved there")
	save(made, "mine", "made here")
	Files.remember(made, Files.world_mark(made), {"made": true})
	var C: GDScript = fe.combine.Combine
	C._note({"from": mine.path_join("Moved there.zip"), "to": moved, "size": 1, "is": "", "mark": Files.world_mark(moved), "state": "done", "at": 0}, C.load_list()["moves"])
	var own := mine.path_join("In Zenith's.zip")  # (as an older Zenith left it)
	save(own, "mine", "in zenith's")
	var source := theirs.path_join("Copied only.zip")
	save(source, "from Factorio", "copied only")
	var a_copy := Files.copy_to_zenith(source)
	for path: String in [moved, own]:
		var name := path.get_file().get_basename()
		var kept: Array = []
		for i in 3:
			await play(path)
			OS.delay_msec(1100)
			check(await server.save(), "(saved)")
			server.running = false
			kept.append(backups.call(name))
		check(kept == [["mine"], ["mine"], ["mine"]] and fe._overlays.is_empty(), "%s: one backup before 0.3.4's first write, nothing asked: %s" % [name, kept])
	for path: String in [made, a_copy]:
		await play(path)
		server.running = false
	check(backups.call("Made here").is_empty() and backups.call("Copied only").is_empty(), "none of one made in Zenith, nor of a copy whose save is there")
	for f: String in [own, source, a_copy]:
		DirAccess.remove_absolute(f)
	save(moved, "mine", "moved there")
	DirAccess.remove_absolute(str(Files.backups().filter(func(b: Dictionary) -> bool: return b["name"] == "Moved there")[0]["path"]))
	# Another world under the name of one that was moved.
	save(moved, "from Factorio", "quite another")
	await play(moved)
	server.running = false
	check(backups.call("Moved there") == ["from Factorio"], "another world under that name is kept")
	# Without a mark: known while it is as Zenith wrote it, and another one under its name is kept.
	var bare := there.path_join("No mark.zip")
	save(bare, "from Factorio", "")
	server.write = func(to: String, text: String) -> void: save(to, text, "")
	for i in 3:
		server.running = false
		fe.launcher.world_save = null
		check(await server.start(bare), "(played: %s)" % server.error)
		server.write = func(to: String, text: String) -> void: save(to, text, "")
		for k in 2:
			OS.delay_msec(1100)
			check(await server.save(), "(saved: %s)" % server.error)
	server.running = false
	check(backups.call("No mark") == ["from Factorio"], "no mark: kept once: %s" % [backups.call("No mark")])
	DirAccess.remove_absolute(bare)
	save(bare, "another from Factorio", "")
	check(await server.start(bare), "(played)")
	server.running = false
	check(backups.call("No mark").has("another from Factorio"), "no mark: another one under that name is kept too: %s" % [backups.call("No mark")])
	DirAccess.remove_absolute(bare)
	# The world played last is Continue's, also when the player goes back to playing in place.
	Files.note_last(one)
	var real := _launcher_without_factorio()
	fe.add_child(real)
	await real.start(two)
	check(real.got_to_server == 1 and Files.last_played() == two, "played as a copy, it is the world played last: " + Files.last_played())
	# A copy of one of Factorio's that was only opened: back in place, Continue is Factorio's save. One that was played on is itself.
	var its := theirs.path_join("Only opened.zip")
	save(its, "from Factorio", "only opened")
	var copied := Files.copy_to_zenith(its)
	await real.start(copied)
	Settings.set_value("factorio", "save_mode", "in_place")
	check(copied != its and Files.last_played() == its and fe._latest_server_save() == its, "a copy that was only opened: Continue is the save it is of: " + Files.last_played())
	save(copied, "played on", "only opened")
	check(Files.last_played() == copied, "one that was played on is itself: " + Files.last_played())
	Settings.set_value("factorio", "save_mode", "copy")
	DirAccess.remove_absolute(copied)
	DirAccess.remove_absolute(its)
	real.queue_free()
	# It can't be kept: not started, so nothing is written over.
	var four := there.path_join("No room.zip")
	save(four, "from Factorio", "no room")
	Files._space_for_test = 1000
	fe.launcher.world_save = null
	var started: bool = await server.start(four)
	Files._space_for_test = -1
	check(not started and holds(four, "from Factorio") and str(server.error).contains("backup"), "no backup, no start: %s" % server.error)
	server.running = false
	DirAccess.remove_absolute(C.list_path())
	for f: String in [one, two, three, four, moved, made]:
		DirAccess.remove_absolute(f)


## Combined and then set to "Always play a copy": the worlds in the folder Zenith are Zenith's own, played themselves and not copied
## from their old state at each start.
func _own_worlds_as_a_copy() -> void:
	var there := theirs.path_join("Zenith")
	var own := there.path_join("Combined.zip")
	var deep := there.path_join("Old/Deep one.zip")
	save(own, "started", "combined")
	save(deep, "started", "deep")
	var had := DirAccess.get_files_at(mine)
	var load_it := func(name: String) -> String:
		fe.state = FrontEndScript.State.MENU
		fe.session = ""
		fe.done = []
		fe._clear_overlays()
		fe._show_worlds("load")
		fe._selected = -1
		for i in fe._saves.size():
			if fe._saves[i].get("name") == name and not fe._saves[i].get("folder", false):
				fe._selected = i
		if fe._selected < 0:
			return "not listed"
		fe._fill_details()
		fe._worlds_in_game = true
		await fe._load_selected()
		fe._worlds_in_game = false
		for b: Button in fe._overlays.back().find_children("*", "Button", true, false) if not fe._overlays.is_empty() else []:
			if b.text == "Load":
				b.pressed.emit()
		return str(fe.done[0][1]) if not fe.done.is_empty() else "nothing loaded: " + words(fe._page)
	var first: String = await load_it.call("Combined")
	check(first == own, "a combined world is played itself: " + first)
	check(fe._saves.filter(func(e: Dictionary) -> bool: return e["name"] == "Combined").size() == 1 and not fe._saves.any(func(e: Dictionary) -> bool: return e.get("folder", false) and e["name"] == "Zenith"),
		"it is there once, and not behind a folder too: %s" % [fe._saves])
	check(words(fe._worlds_root).contains("In the folder Zenith among Factorio's saves") and fe._may_delete(fe._saves[fe._selected]), "and is said to be the save itself: " + words(fe._worlds_root))
	await play(first if first == own else own)
	OS.delay_msec(1100)
	await server.save()
	fe._ask_exit_to_menu()
	await asked()
	await press("SaveConfirm")
	var played := FileAccess.get_sha256(own)
	check(not holds(own, "started"), "(played and saved)")
	check(fe._latest_server_save() == own, "Continue goes on with it: " + fe._latest_server_save())
	var second: String = await load_it.call("Combined")
	check(second == own and FileAccess.get_sha256(own) == played and DirAccess.get_files_at(mine) == had, "loaded again it goes on where it ended, and nothing was copied: %s %s" % [second, DirAccess.get_files_at(mine)])
	check(fe._named_world("Combined") == own, "an old shortcut finds it: " + fe._named_world("Combined"))
	# Save as under its own name is that world, not a second one in the old folder.
	check(fe._save_as_path("Combined") == own and fe._save_as_path("Quite new") == mine.path_join("Quite new.zip"), "Save as knows its name: " + fe._save_as_path("Combined"))
	await play(deep)
	check(fe._save_as_path("Deep one") == deep, "also of the one that is played, in a folder of it: " + fe._save_as_path("Deep one"))
	# Its autosave, which the server writes beside it, is saved into it.
	server.running = false
	check(Files.same_path(server._safe_target_path("Combined", own), own) and server._safe_target_path("Alpha", theirs.path_join("Alpha.zip")) == "", "an autosave of it is saved into it, never into one of Factorio's")
	fe._clear_overlays()
	await _put_there_by_hand()
	fe._show_main_menu()
	for f: String in [own, deep]:
		DirAccess.remove_absolute(f)
	DirAccess.remove_absolute(deep.get_base_dir())
	DirAccess.remove_absolute(there)


## Played as a copy: the file Factorio replaces can be missing for a moment, and the window closed during a save.
func _closing_a_copy(copy: String) -> void:
	await play(copy)
	await get_tree().create_timer(1.1).timeout  # (a file's time is in whole seconds)
	server.away = 0.6
	fe._save_game()
	await _until(func() -> bool: return not fe._copy_saving)
	check(holds(copy, "played %d" % server.saves), "a copy: saved only once the file is there again, not while it is missing")
	await get_tree().create_timer(1.1).timeout
	# Save as, and the window closed while it writes: closes as it always does in a copy, saving the server's own save too.
	await play(copy)
	var other := mine.path_join("Alpha as.zip")
	fe._show_save_as()
	(fe._overlays.back().find_child("SaveName", true, false) as LineEdit).text = "Alpha as"
	await press("SaveAsConfirm")
	check(fe._copy_saving, "a copy: Save as is under way")
	fe._notification(NOTIFICATION_WM_CLOSE_REQUEST)
	fe._notification(NOTIFICATION_WM_CLOSE_REQUEST)
	await get_tree().process_frame
	check(fe.done.is_empty(), "a copy: closing during Save as waits for it")
	await _until(func() -> bool: return not fe._copy_saving)
	await get_tree().process_frame
	check(holds(other, "played %d" % server.saves), "a copy: the save under the new name is written")
	check(fe.done == [["quit", true]], "a copy: then Zenith closes, with the server's save written too as on any close: %s" % [fe.done])
	server.away = 0.0
	await _older_autosave_of_a_copy()


## Played as a copy, an autosave from before the world's last save: that save stays, whoever asks to save.
func _older_autosave_of_a_copy() -> void:
	var world := mine.path_join("Newer.zip")
	var auto := mine.path_join("_autosave9.zip")
	save(auto, "autosaved", "newer")
	Saves.record_autosave_origin(auto, "Newer", world, data)
	await get_tree().create_timer(1.1).timeout  # (a file's time is in whole seconds)
	save(world, "newest", "newer")
	await play(auto)
	check(await server.save(), "a copy: the older autosave is saved: " + server.error)
	var beside := mine.path_join("Newer (from autosave).zip")
	check(holds(world, "newest") and holds(beside, "played %d" % server.saves), "a copy: the newer save stays, what was played is beside it")
	check(str(server.get("unsaid")).contains("Newer (from autosave)"), "and the player is told: %s" % server.get("unsaid"))
	server.set("unsaid", "")
	# One made after the save goes into it, as before.
	await get_tree().create_timer(1.1).timeout
	var later := mine.path_join("_autosave8.zip")
	save(later, "autosaved later", "newer")
	Saves.record_autosave_origin(later, "Newer", world, data)
	await play(later)
	check(await server.save() and holds(world, "played %d" % server.saves), "a copy: a later autosave goes into its world")


## What world_facts.gd is told of the world that is played, and its file when the world is deleted. (The rest: world_facts_test.gd.)
func _facts() -> void:
	var path := mine.path_join("Facts.zip")
	save(path, "started", "facts")
	await play(path)
	var now: Dictionary = fe.played_world()
	check(now["mark"] == Files.world_mark(path) and now["name"] == "Facts" and now["path"] == path and now["in_place"] and not now["pending"], "the world played: %s" % now)
	fe._save_game()
	if await asked() != "":
		await press("plain")
	await settled()
	var after: Dictionary = fe.played_world()
	check(is_same(after["ref"], now["ref"]) and after["saved"] != now["saved"] and not after["pending"], "saved: the same world, and it can be told: %s" % after)
	fe.session = "connected"
	check(fe.played_world().is_empty(), "somebody else's game isn't ours to write about")
	fe.session = "launched"
	fe.state = FrontEndScript.State.MENU
	check(fe.played_world().is_empty(), "nor is the menu a world")
	server.running = false
	fe.session = ""
	var trash := Files._trash
	Files._trash = func(p: String) -> bool: return DirAccess.remove_absolute(p) == OK
	var id := str(now["mark"])
	for file: String in [WorldFacts.file_of(id), WorldFacts.file_of("0a1b2c3d")]:
		Files._write(file, {"format": 1})
	fe._worlds_dir = {}
	fe._list_worlds()
	for i in fe._saves.size():
		if Files.same_path(str(fe._saves[i]["path"]), path):
			fe._selected = i
	fe._confirm_delete()
	if fe._overlays.is_empty():
		check(false, "the world can be deleted in the list")
		return
	var o: Control = fe._overlays.back()
	for b: Button in o.find_children("*", "Button", true, false):
		if b.text == "Delete":
			b.pressed.emit()
	for i in 600:
		await get_tree().process_frame
		if not FileAccess.file_exists(WorldFacts.file_of(id)):
			break
	check(not FileAccess.file_exists(path) and not FileAccess.file_exists(WorldFacts.file_of(id)) and FileAccess.file_exists(WorldFacts.file_of("0a1b2c3d")),
		"a world deleted in the list takes its facts along, and no other's: %s" % [DirAccess.get_files_at(WorldFacts.dir())])
	# Settings → Factorio: switched off there, and the files deleted by the button alone.
	var w: Node = load("res://scripts/menu/settings_window.gd").new()
	add_child(w)
	w.open_tab("Factorio")
	await get_tree().process_frame
	var tick := w.find_child("factorio-world_facts", true, false) as CheckBox
	var gone := w.find_child("DeleteWorldFacts", true, false) as Button
	check(tick != null and tick.button_pressed and gone != null and gone.text == "Delete them (1)", "Settings has the switch, on, and says how many there are")
	if tick != null and gone != null:
		tick.button_pressed = false
		check(not WorldFacts.on() and WorldFacts.count() == 1, "switched off: those there stay")
		gone.pressed.emit()
		for i in 120:
			await get_tree().process_frame
			if gone.text == "1 deleted":
				break
		check(gone.text == "1 deleted" and WorldFacts.count() == 0, "until the player deletes them: " + gone.text)
	Settings.reset_value("factorio", "world_facts")
	w.queue_free()
	Files._trash = trash
