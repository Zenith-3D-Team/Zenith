extends Node
## Zenith itself (the main scene, no window) driven by tools/saves_in_place_check.py against real Factorio: does what a player
## does in the menu. A command is a JSON file in --drive=<folder>, `<n>.do`: [name, arguments...]; its answer is `<n>.done`.

const FrontEndScript := preload("res://scripts/menu/front_end.gd")
const Files := preload("res://scripts/menu/save_files.gd")
const Saves := preload("res://scripts/menu/saves.gd")

var dir := ""
var n := 1
var fe: Node = null
var working := false


func _ready() -> void:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--drive="):
			dir = a.get_slice("=", 1)
	Files._trash = _to_bin
	preload("res://scripts/menu/settings.gd").set_value("factorio", "backup_when", "every")  # (this check goes through every question)
	var main: Node = load("res://scenes/main.tscn").instantiate()
	get_tree().root.add_child.call_deferred(main)


## A recycle bin of the case's own, never the one of whose PC it is.
func _to_bin(path: String) -> bool:
	var bin := dir.path_join("bin")
	DirAccess.make_dir_recursive_absolute(bin)
	return DirAccess.rename_absolute(path, bin.path_join("%d %s" % [DirAccess.get_files_at(bin).size(), path.get_file()])) == OK


func _process(_delta: float) -> void:
	if fe == null:
		var found := get_tree().root.find_children("*", "", true, false).filter(func(x: Node) -> bool: return x.get_script() == FrontEndScript)
		if not found.is_empty():
			fe = found[0]
		return
	var file := dir.path_join("%d.do" % n)
	if working or not FileAccess.file_exists(file):
		return
	working = true
	var command: Array = JSON.parse_string(FileAccess.get_file_as_string(file))
	var answer: Variant = await callv("do_" + str(command[0]), command.slice(1))
	var f := FileAccess.open(dir.path_join("%d.part" % n), FileAccess.WRITE)
	f.store_string(JSON.stringify(answer))
	f.close()
	DirAccess.rename_absolute(dir.path_join("%d.part" % n), dir.path_join("%d.done" % n))
	n += 1
	working = false


## Settings -> Factorio -> Back up before saving: "first" (the default) or "every" (this check's, but for what is about the first).
func do_backup_when(when: String) -> bool:
	preload("res://scripts/menu/settings.gd").set_value("factorio", "backup_when", when)
	return true


func _wait(until: Callable, seconds: float) -> bool:
	var end := Time.get_ticks_msec() + int(seconds * 1000.0)
	while Time.get_ticks_msec() < end:
		if until.call():
			return true
		await get_tree().process_frame
	return false


func _top() -> Control:
	return fe._overlays.back() if not fe._overlays.is_empty() else null


func _words(o: Node) -> String:
	return " | ".join(o.find_children("*", "Label", true, false).map(func(l: Label) -> String: return l.text)) if o != null else ""


func _playing() -> Dictionary:
	var ok := await _wait(func() -> bool: return fe.state == FrontEndScript.State.PLAYING or (fe.state == FrontEndScript.State.MENU and _top() != null), 150.0)
	return {"ok": ok and fe.state == FrontEndScript.State.PLAYING, "said": _words(_top()), "working": fe.launcher.save_path, "world": fe.launcher.world_path(),
		"rcon": fe.launcher.rcon_port, "pid": fe.launcher.pid, "me": OS.get_process_id()}


func do_play(path: String) -> Dictionary:
	fe._launch(path)
	return await _playing()


## Continue, or a start with the save's path, on a Zenith with somebody there to answer: the window that asks, if one does.
func do_go_on(path: String) -> Dictionary:
	if not fe.has_method("_go_on"):
		fe._launch(path)
		return await do_asked()
	fe.world_save.windowless = false
	fe._go_on(path)
	await _wait(func() -> bool: return _top() != null or not fe.world_save._choosing, 300.0)  # (looked for in a worker first)
	return await do_asked()


func do_create(called: String, into: String) -> Dictionary:
	fe._create_and_launch(called, "default", "77", "", {}, into)
	await get_tree().process_frame
	return await _playing()


## A new game given up `seconds` after Factorio began with its map: Cancel. Answered when the menu is back.
func do_give_up(called: String, into: String, seconds: float) -> Dictionary:
	fe._create_and_launch(called, "default", "77", "", {}, into)
	await _wait(func() -> bool: return fe.launcher._helper_pid > 0, 60.0)
	var creator: int = fe.launcher._helper_pid
	await get_tree().create_timer(seconds).timeout
	var making: bool = fe.launcher.making_map
	await fe._cancel_launch()
	return {"making": making, "creator": creator, "menu": fe.state == FrontEndScript.State.MENU, "said": _words(_top())}


func do_rcon(line: String) -> String:
	return str(await fe.launcher.rcon.run(get_tree(), line))


## The game's menu open or closed with Esc, `times` presses `gap` seconds apart; then what became of the game (menu_pause.gd).
## `lose`: the first answer to the pause gets lost on the way.
func do_esc(times := 1, gap := 0.0, lose := false) -> Dictionary:
	for i in int(times):
		fe._toggle_esc_menu()
		if gap > 0.0:
			await get_tree().create_timer(gap).timeout
	if lose:
		await _wait(func() -> bool: return fe.menu_pause._asking, 40.0)
		fe.launcher.rcon.close()
	return await do_pause_settled()


## Once the game is as the menu wants it.
func do_pause_settled() -> Dictionary:
	var p: Node = fe.menu_pause
	await _wait(func() -> bool: return (not p._asking and not (p.paused and not p._wanted())
		and (p.paused or p._refused or not p._wanted())), 40.0)
	return {"paused": p.paused, "refused": p._refused, "open": fe._esc_menu != null, "connected": Bridge.connected, "ready": Bridge.world_ready}


## A message to the bridge, as Zenith's own input sends it.
func do_send(msg: Dictionary) -> bool:
	Bridge.send(msg)
	return true


## A train driven from the remote view, as from its window or with Enter over it.
func do_drive_remotely(unit: float, x: float, y: float) -> int:
	fe.main.hud.ui.start_remote_drive(int(unit), Vector2(x, y))
	return fe.main.hud.ui.remote_drive_unit


func do_driving() -> int:
	return fe.main.hud.ui.remote_drive_unit


## What the player does: save, save_as, exit, quit, close (the window).
func do_begin(what: String) -> Dictionary:
	match what:
		"save":
			fe._save_game()
		"save_as":
			fe._show_save_as()
		"exit":
			fe._ask_exit_to_menu()
		"quit":
			fe._ask_quit()
		"close":
			fe._notification(NOTIFICATION_WM_CLOSE_REQUEST)
	return await do_asked()


## A save begun (`how`: save, save_as under `called`, or a button of the window that asks) and the window closed while it is
## being written: {"saving": it still was}. Zenith then ends by itself.
func do_close_while_saving(how: String, called := "") -> Dictionary:
	match how:
		"save":
			fe._save_game()
		"save_as":
			fe._show_save_as()
			(_top().find_child("SaveName", true, false) as LineEdit).text = called
			do_press_only("SaveAsConfirm")
		_:
			do_press_only(how)
	var writing := func() -> bool: return fe.world_save.busy() or bool(fe.get("_copy_saving"))
	await _wait(writing, 30.0)
	var saving: bool = writing.call()
	fe._notification(NOTIFICATION_WM_CLOSE_REQUEST)
	return {"saving": saving}


## The window that asks: {"window", "text"}, "" when the save went on without one.
func do_asked() -> Dictionary:
	await get_tree().process_frame
	await _wait(func() -> bool: return not fe._asking_leave, 120.0)
	await _wait(func() -> bool: return not fe.world_save.busy() and (_top() != null or fe._progress.is_empty()), 120.0)
	return {"window": str(_top().name) if _top() != null else "", "text": _words(_top())}


func do_press(button: String, tick := false, text := "") -> Dictionary:
	var o := _top()
	if tick:
		(o.find_child("DontAskAgain", true, false) as CheckBox).button_pressed = true
	if text != "":
		(o.find_child("SaveName", true, false) as LineEdit).text = text
	var b := o.find_child(button, true, false) as BaseButton if o != null else null
	if b == null:
		return {"window": "no button " + button, "text": _words(o)}
	b.pressed.emit()
	await get_tree().process_frame
	return await do_asked()


## Pressed, and not waited for: the check does something to the save meanwhile.
func do_press_only(button: String) -> bool:
	(_top().find_child(button, true, false) as BaseButton).pressed.emit()
	return true


func do_settled(seconds := 120.0) -> Dictionary:
	var ok := await _wait(func() -> bool: return not fe.world_save._busy and fe._progress.is_empty() and fe.state != FrontEndScript.State.BUSY, seconds)
	return {"ok": ok, "said": fe.world_save.said, "state": int(fe.state), "window": str(_top().name) if _top() != null else "", "text": _words(_top()), "unit": int(fe.main.avatar.unit) if fe.main.get("avatar") != null else 0,
		"errors": Bridge.get("bind_error")}


## Load game in the game (or in the menu): the save `path` picked in the list, and Load. The window that asks, if one does.
func do_load(path: String) -> Dictionary:
	fe._show_worlds("load", fe.state == FrontEndScript.State.PLAYING)
	if fe._worlds_dir.is_empty() and path.get_base_dir() != Files.new_world_path("x").get_base_dir():
		for e: Dictionary in fe._saves:
			if e.get("folder", false) and Files.same_path(str(e["path"]), path.get_base_dir()):
				fe._open_worlds_folder(e)
				break
	var at := -1
	for i in fe._saves.size():
		if Files.same_path(str(fe._saves[i]["path"]), path):
			at = i
	if at < 0:
		return {"window": "not in the list", "text": str(fe._saves.map(func(e: Dictionary) -> String: return e["name"]))}
	fe._selected = at
	fe._load_selected()
	return await do_asked()


## Until a game started by do_load or do_press is on.
func do_playing() -> Dictionary:
	await _wait(func() -> bool: return fe.state == FrontEndScript.State.BUSY or fe.state == FrontEndScript.State.CONNECTING, 20.0)
	return await _playing()


## A button of the save's window pressed, and at once Save game and Save as again, and the game's menu.
func do_press_hasty(button: String) -> Dictionary:
	do_press_only(button)
	fe._save_game()
	fe._show_save_as()
	return await do_settled()


## What Continue would load: its path, and the name on it.
func do_latest() -> Array:
	var path: String = fe._latest_server_save()
	return [path, fe._world_called(path)]


func do_worlds() -> Array:
	return Saves.worlds().map(func(e: Dictionary) -> Array: return [e["source"], e["name"], e["path"]])


func do_backups() -> Array:
	return Files.backups()


## Zenith's own worlds into the folder Zenith among Factorio's saves. Other Factorios on this PC don't count.
func do_combine() -> Dictionary:
	fe.combine.Combine.ask_factorio = func() -> bool: return false
	return fe.combine.Combine.go()


func do_end() -> bool:
	get_tree().quit.call_deferred()
	return true
