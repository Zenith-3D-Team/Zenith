extends Node
## Asks once, on the first main menu of a Zenith with worlds in a folder of its own, whether they are to go among Factorio's saves, and
## again whenever the player wants (Settings > Factorio). The files are combine_saves.gd's; front_end.gd owns the windows.
## Nothing is ever moved without the button.

const Combine := preload("res://scripts/menu/combine_saves.gd")
const Files := preload("res://scripts/menu/save_files.gd")
const Paths := preload("res://scripts/menu/paths.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const Switches := preload("res://scripts/switches.gd")
const Kit := preload("res://scripts/ui/factorio/kit.gd")
const MenuKit := preload("res://scripts/menu/menu_kit.gd")
const Sfx := preload("res://scripts/fx/sfx.gd")

const GROUP := &"combine_saves"
const TITLE := "Factorio's and Zenith's worlds are in one list now"
const THERE := "All your worlds are in it, whatever you choose here. %s in Zenith's own folder (%s)."
const WHAT := "Combine moves %s into a folder named \"Zenith\" inside Factorio's saves folder, so that Factorio lists %s too. Nothing is overwritten or deleted."
const COPIED := "That folder is on another drive, so each world is copied and compared. The old files stay in Zenith's folder, under \"%s\", until you delete them." % Combine.OLD_FOLDER
const AGAIN := "There are worlds in Zenith's own folder again, for example because you played an older Zenith. If two have the same name, look which one you played last."
const STEAM := "If Steam Cloud is on for Factorio, Steam may upload them too."
const LATER := "You can do this later as well: Settings, Factorio."
const MYSELF := "Nothing was moved. Your Zenith worlds are in\n%s\n\nFactorio's saves are in\n%s\n\nTo combine them yourself, close Zenith and Factorio and move the .zip files. If you don't, you can go on playing them as before. The Combine button stays in Settings, Factorio."
## Zenith started for something else than the menu: a tool, a test, the launcher's world.
const NOT_WITH := ["--menu", "--play-in-place", "--perf-test", "--no-menu", "--factorio-port"]
const NEVER_WITH := ["--perf-test", "--settings-file", "--no-menu", "--menu-quit-after-exit"]

var fe: Node = null
var launcher: Node = null
var world_save: Node = null
var windowless := DisplayServer.get_name() == "headless"
var open_folder := func(dir: String) -> void: OS.shell_open(dir)
var _moving := false
var _asked := false  # in this run: closed without an answer, it comes again at the next start
var _stop := false  # Cancel: the save on its way is ended, the others stay
var _close := false  # the window was closed meanwhile


func _ready() -> void:
	add_to_group(GROUP)


## Before the first main menu, whose Continue may be one of these worlds: whether the last move came to no end.
func unfinished() -> bool:
	return Combine.unfinished() or (Combine.system() != null and FileAccess.file_exists(Combine.marker_path()))  # (resume() tells whose it is)


## Where a save is that an old shortcut names.
func now_at(path: String) -> String:
	return Combine.now_at(path)


## Ends it. (In a worker: with two drives a save of gigabytes is read twice.)
func finish_last() -> void:
	_moving = true
	fe._show_progress("Moving your worlds", "Zenith was closed while it moved your worlds. Looking where each of them is…", 0.3, false, Callable(), false)
	Files._native()  # (loaded here, not first in the worker)
	var out: Dictionary = await world_save._job(func() -> Dictionary: return Combine.resume())
	fe._hide_progress()
	_moving = false
	if str(Settings.get_value("factorio", "saves_combined")) == "" and _some_moved():
		Settings.set_value("factorio", "saves_combined", "combined")  # (what is still in the old folder is asked about: newer_ones)
	var text := ""
	for l: Array in out["left"]:
		text += "\n\n%s: %s." % l
	for l: Array in out["gone"]:
		text += "\n\n%s can't be found any more. It was in\n%s\nand was on its way to\n%s" % [l[0], Combine.native(l[1]), Combine.native(l[2])]
	if text != "":
		_say("Zenith was closed while it moved your worlds. All others are in the list." + text)
	if _close:
		_close = false
		fe.notification(NOTIFICATION_WM_CLOSE_REQUEST)


func _some_moved() -> bool:
	return (Combine.load_list()["moves"] as Array).any(func(m: Dictionary) -> bool: return str(m.get("state", "")) == "done")


## On a main menu: the first, or (`after_world`) the one after a world that was started from outside. --combine-saves=ask|now|off for
## one run.
func at_start(after_world := false) -> void:
	var said := Switches.value("--combine-saves")
	if said == "now" and not after_world:
		_ask_server_too()
		var run := Combine.go()
		print("combine: %s" % JSON.stringify({"done": run["done"], "left": run["left"], "why": run["why"]}))
		if int(run["done"]) > 0:
			Settings.set_value("factorio", "saves_combined", "combined")
			fe.saves_moved()
		return
	if _asked or _moving or said in ["off", "now"] or (said != "ask" and not _may_ask(after_world)) or Combine.system() == null:
		return
	var answer := str(Settings.get_value("factorio", "saves_combined"))
	if answer == "myself" and said != "ask":
		return
	_asked = true
	var again: bool = answer == "combined" and await world_save._job(func() -> bool: return Combine.newer_ones())
	if answer == "combined" and not again and said != "ask":
		return
	# (Anything else that is said at a start comes first.)
	while is_inside_tree() and fe.state == fe.State.MENU and not (fe._overlays.is_empty() and fe._progress.is_empty() and fe._settings == null):
		await get_tree().process_frame
	if not is_inside_tree() or fe.state != fe.State.MENU:
		_asked = false
		return
	await ask(said == "ask", again)


func _may_ask(after_world: bool) -> bool:
	var args := Array(OS.get_cmdline_user_args())
	if windowless or args.any(func(a: String) -> bool: return (NEVER_WITH if after_world else NOT_WITH + NEVER_WITH).any(func(n: String) -> bool: return a.begins_with(n))):
		return false
	# In a source checkout, or with a saves folder named on the command line, the folder may be anybody's: only the button there.
	var given := Settings.arg_value("--saves-dir=")
	return Paths.keep_in_user_data and (given == "" or Files.same_path(given, Paths.default_saves_dir()) or Files.same_path(given, str(Settings.get_value("factorio", "saves"))))


## Whether a world is played or started in Zenith's server folder, for combine_saves.gd. (The launcher alone: the look may come when
## this window is gone.)
func _ask_server_too() -> void:
	var server := launcher
	Combine.ask_server = func() -> bool: return is_instance_valid(server) and server.folder_in_use()


## The window was asked to close: true while worlds are moved. The one on its way is ended, then Zenith closes.
func closing() -> bool:
	if _moving:
		_stop = true
		_close = true
	return _moving


func busy() -> bool:
	return _moving


static func _count(n: int) -> String:
	return "1 world" if n == 1 else "%d worlds" % n


## The window. `wanted`: by the player, who is then told when there is nothing to move.
func ask(wanted := true, again := false) -> void:
	if _moving:
		return
	if launcher != null and launcher.is_running():
		_say("Leave the world you are playing first.")
		return
	if Combine.system() == null:
		_say(Combine.NO_LIBRARY)
		return
	Files._native()
	var there: Dictionary = await world_save._job(func() -> Dictionary: return Combine.found())
	if not is_inside_tree():
		return
	var n := (there["saves"] as Array).size()
	if n == 0:
		if wanted:
			_say("Factorio's saves folder wasn't found. Start Factorio once, then try again." if Combine.target() == "" else "There are no worlds in Zenith's own folder that could be moved.")
		return
	var o := MenuKit.overlay(0.35)
	o.name = "CombineSaves"
	var parts := MenuKit.window(TITLE, true)
	MenuKit.overlay_center(o).add_child(parts[0])
	var box: VBoxContainer = parts[1]
	var texts := [[THERE % ["1 of them is" if n == 1 else "%d of them are" % n, Combine.size_text(int(there["bytes"]))], false],
		[WHAT % (["it", "it"] if n == 1 else ["them", "them"]), false]]
	if again:
		texts.insert(1, [AGAIN, false])
	if not Combine.same_drive(Paths.saves_dir(), Paths.factorio_saves_dir()):
		texts.append([COPIED, false])
	if Paths.factorio_exe().to_lower().contains("steamapps"):
		texts.append([STEAM, false])
	texts.append([LATER, true])
	for t: Array in texts:
		var l := MenuKit.paragraph(t[0], 620)
		if t[1]:
			l.add_theme_color_override("font_color", Kit.DISABLED_TEXT)
		box.add_child(l)
	var row: Array = MenuKit.dialog_buttons("", "Combine")
	var myself := MenuKit.button("I'll do it myself")
	myself.name = "Myself"
	myself.custom_minimum_size.y = Kit.px(32)
	(row[0] as HBoxContainer).add_child(myself)
	(row[0] as HBoxContainer).move_child(myself, 0)
	(row[2] as Button).name = "Combine"
	(parts[2] as Button).pressed.connect(func() -> void:
		Sfx.play_ui("gui-back")
		fe._pop_overlay())
	myself.pressed.connect(func() -> void:
		Sfx.play_ui("gui-click")
		fe._pop_overlay()
		Settings.set_value("factorio", "saves_combined", "myself")
		_myself())
	(row[2] as Button).pressed.connect(func() -> void:
		Sfx.play_ui("gui-green-confirm")
		fe._pop_overlay()
		_move())
	box.add_child(row[0])
	fe._push_overlay(o)


func _myself() -> void:
	var o := MenuKit.overlay(0.35)
	o.name = "CombineMyself"
	var parts := MenuKit.window("Combine them yourself")
	MenuKit.overlay_center(o).add_child(parts[0])
	var box: VBoxContainer = parts[1]
	box.add_child(MenuKit.paragraph(MYSELF % [Combine.native(Paths.saves_dir()), Combine.native(Paths.factorio_saves_dir())], 620))
	var row: Array = MenuKit.dialog_buttons("Close", "Open both folders")
	(row[2] as Button).name = "OpenFolders"
	box.add_child(row[0])
	(row[1] as Button).pressed.connect(func() -> void:
		Sfx.play_ui("gui-back")
		fe._pop_overlay())
	(row[2] as Button).pressed.connect(func() -> void:
		Sfx.play_ui("gui-click")
		fe._pop_overlay()
		open_folder.call(Paths.saves_dir())
		open_folder.call(Paths.factorio_saves_dir()))
	fe._push_overlay(o)


func _move() -> void:
	if _moving:
		return
	_moving = true
	_stop = false
	_ask_server_too()
	const NOW := "Moving your worlds"
	fe._show_progress(NOW, "Looking whether nothing uses them…", 0.02, false, func() -> void:
		_stop = true
		if fe._progress.get("cancel") is Button:
			(fe._progress["cancel"] as Button).disabled = true)
	Files._native()  # (loaded here, not first in the worker)
	var run: Dictionary = await world_save._job(func() -> Dictionary: return Combine.begin())
	if run["why"] != "":
		_ended()
		if run["again"]:
			fe._show_confirm(NOW, str(run["why"]), "Try again", _move)
		else:
			_say(str(run["why"]))
		return
	var all := (run["todo"] as Array).size()
	while not (run["todo"] as Array).is_empty() and not _stop:
		var at := all - (run["todo"] as Array).size()
		fe._set_progress("%s (%d of %d)" % [Files.world_name(str(run["todo"][0]["path"])), at + 1, all], 0.05 + 0.9 * at / all)
		await world_save._job(func() -> bool: return Combine.move_next(run))
	await world_save._job(func() -> void: Combine.finish(run))
	if int(run["done"]) > 0 or (run["todo"] as Array).is_empty():  # (also when each had a reason to stay: asked again only about new ones)
		Settings.set_value("factorio", "saves_combined", "combined")
	_ended()
	_say(result(run))
	fe.saves_moved()


func _ended() -> void:
	fe._hide_progress()
	_moving = false
	if _close:
		_close = false
		fe.notification(NOTIFICATION_WM_CLOSE_REQUEST)


## What the player is told at the end.
static func result(run: Dictionary) -> String:
	var done := int(run["done"])
	var stopped := (run["todo"] as Array).size()
	var text := "No world was moved."
	if done > 0:
		text = "%s now in\n%s\nFactorio lists %s there too." % [_count(done) + (" is" if done == 1 else " are"), Combine.native(Combine.target()), "it" if done == 1 else "them"]
		text += "\nAn older Zenith shows %s under Factorio's saves, in the folder Zenith." % ("it" if done == 1 else "them")
	if not (run["kept"] as Array).is_empty():
		text += "\n\nThe old files are in\n%s\nZenith doesn't use them any more. You can delete them." % Combine.native(str(run["kept"][0]))
	var left: Array = run["left"]
	if not left.is_empty():
		text += "\n\n%s where %s, and can be played as before:" % [_count(left.size()) + (" stays" if left.size() == 1 else " stay"), "it is" if left.size() == 1 else "they are"]
		for l: Array in left.slice(0, 8):
			text += "\n%s: %s." % l
		if left.size() > 8:
			text += "\nand %d more." % (left.size() - 8)
	if stopped > 0:
		text += "\n\nStopped: %s not moved." % (_count(stopped) + (" was" if stopped == 1 else " were"))
	if stopped > 0 or not left.is_empty():
		text += "\nTo try again: Settings, Factorio, Combine."
	var twice: Array = run["twice"]
	if not twice.is_empty():
		text += "\n\nThe old file of %s couldn't be put away, so it is in the list twice for now. Combine again later tidies that up:\n%s" % [_count(twice.size()), "\n".join(twice.slice(0, 5).map(Combine.native))]
	return text


func _say(text: String) -> void:
	fe._show_message("Your worlds", text)
	if text.count("\n") > 14:  # (a small screen hasn't room for all of it: it scrolls)
		var words := (fe._overlays.back() as Control).find_children("*", "Label", true, false).filter(func(l: Label) -> bool: return l.text == text)[0] as Label
		var pad := words.get_parent()
		var box := ScrollContainer.new()
		box.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
		box.custom_minimum_size = Kit.pxv(540, 300)
		pad.remove_child(words)
		box.add_child(words)
		pad.add_child(box)
