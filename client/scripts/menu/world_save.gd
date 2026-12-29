extends Node
## Saving the world that is played back into the player's own save, and the questions before that
## (docs/SAVES-IN-PLACE.md). The files are save_files.gd's; the running game is server_launcher.gd's, which
## asks this node for the copy to play (open) and tells it nothing else. front_end.gd owns the windows.
##
## A save goes: ask (unless ticked for this world) → Factorio writes the played copy, the character given back
## to its player (save_back.lua) → a backup of the player's save → the new one written over it. If any step
## fails the player's save is as it was, and what was played stays in Zenith's copy.

const Workers := preload("res://scripts/world/workers.gd")
const Files := preload("res://scripts/menu/save_files.gd")
const Saves := preload("res://scripts/menu/saves.gd")
const Combine := preload("res://scripts/menu/combine_saves.gd")
const Paths := preload("res://scripts/menu/paths.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const Kit := preload("res://scripts/ui/factorio/kit.gd")
const MenuKit := preload("res://scripts/menu/menu_kit.gd")
const Sfx := preload("res://scripts/fx/sfx.gd")

const EARLY := "Zenith is still early in development. Saving will overwrite your world \"%s\". Make a backup first, so that you can go back."
const FIRST := "Zenith is still early in development. \"%s\" as it is now is kept under Backups before it is written over."
const AWAY := "Time played in Zenith counts as time away for Factorio's achievements."
const CHANGED := "\"%s\" was changed outside Zenith after you loaded it, for example by playing it in Factorio. Overwriting it now would throw those changes away."
const NEWER := "\"%s\" has been saved since the autosave you loaded. Overwriting it now would throw away what was played after that autosave."
const NEWER_KEPT := "\"%s\" has been saved since the state you loaded. Overwriting it now would throw away what was played after that."
const CRASHED := "%s ended unexpectedly while you played \"%s\"."
const NOT_IN := "What you last played in \"%s\" isn't in its save yet."
const WHICH := "Go on from %s (%s), or from the save of %s?"
const CHANGED_TOO := "The save was changed outside Zenith since, for example by playing it in Factorio."
const OTHER_STAYS := "The one you don't choose stays. What Zenith kept is under Load game, marked Kept."
const KEEPS := "If you overwrite it, Zenith keeps the changed save as a backup."
const WIDTH := 640

## front_end.gd (or a stand-in): _push_overlay, _pop_overlay, _show_message, _show_confirm, _show_progress, _hide_progress.
var fe: Node = null
var launcher: Node = null
## The world being played (save_files.gd open); {} when none is.
var world := {}
var error := ""
## What the last save() did, for the message in the game.
var said := ""
## The player chose to leave the world without saving it (save() with `leaving`).
var left := false
var _data := ""
var _busy := false
var _asking := false
var _choosing := false
## Nobody is there to answer (a test, a script): the newer one is gone on with, and the log says so.
var windowless := DisplayServer.get_name() == "headless"
var _restoring := false
var _leaving := ""  # what is left with, while save() asks for it
var _next := ""  # the save that is loaded after that
var _backed_up := {}  # norm(path) -> {"path", "sum", "world", "saved"}
var _tasks: Array[int] = []


## A save under way: nothing may end the program now.
func busy() -> bool:
	return _busy and not _asking


func asking() -> bool:
	return _asking


# --- the copy --------------------------------------------------------------------------------

## The copy to play of the save `path` ("" with `error`); no server runs. `wanted`: asked when the copy is there, false when the
## player has cancelled meanwhile. Then it is as if the save had never been opened.
func open(path: String, data_dir: String, wanted := Callable()) -> String:
	_data = data_dir
	_backed_up = {}
	Files._native()  # (loaded here, not first in the worker)
	var opened: Dictionary = await _job(func() -> Dictionary: return Files.open(path, data_dir))
	error = str(opened["why"])
	if wanted.is_valid() and not wanted.call():
		await _unopen(error == "", data_dir)
		return ""
	world = opened if error == "" else {}
	if error == "" and str(world["path"]) != "":
		Files.note_last(str(world["path"]))
	return str(opened.get("working", "")) if error == "" else ""


## The copy just made isn't to be played after all: it goes, with the note about it. (A new one, nothing was played in it.)
func _unopen(made: bool, data_dir: String) -> void:
	world = {}
	error = "Cancelled."
	if made:
		var why: String = await _job(func() -> String: return Files.put_aside(data_dir))
		if why != "":
			print("world: ", why)


## What to play when the world `path` is to be played: what was played of it and never got into the save, else the save itself. The
## player is asked after a crash and when the save was changed meanwhile; "" when they cancel. `picked`: that very save, on the load
## screen: only asked after a crash.
func progress(path: String, data_dir: String, picked := false) -> String:
	if _choosing:
		return ""
	if not DirAccess.dir_exists_absolute(Files.kept_dir(data_dir)):
		return path
	_choosing = true
	var kept: Dictionary = await _job(func() -> Dictionary: return Files.progress_of(path, data_dir))
	var to := path
	if not kept.is_empty() and (kept["crash"] or not picked):
		to = str(kept["path"])
		if kept["crash"] or kept["changed"]:
			to = await _which(path, kept)
			if to == path:
				await _job(func() -> void: Files.decline(path, data_dir))
	_choosing = false
	return to


## The save, or what Zenith kept of it (save_files.gd progress_of): the newer one is the green button.
func _which(path: String, kept: Dictionary) -> String:
	var name := Files.world_name(path)
	var saved := FileAccess.get_modified_time(path)
	var newer := int(kept["modified"]) >= saved
	var auto := str(kept["what"]) == "autosave"
	var by := str(kept["by"]) if str(kept["by"]) != "" else "Zenith"
	var first := CRASHED % [by, name] if kept["crash"] else NOT_IN % name
	var which := WHICH % [Saves.when(int(kept["modified"])), "an autosave" if auto else "kept by Zenith", Saves.when(saved)]
	if windowless:
		print("world: %s: %s %s Nobody is there to ask: goes on from the %s." % [name, first, which, "newer, " + ("the autosave" if auto else "what Zenith kept") if newer else "save, which is newer"])
		return str(kept["path"]) if newer else path
	var texts := [[first + " " + which, false], [OTHER_STAYS, true]]
	if kept["changed"]:
		texts.insert(1, [CHANGED_TOO, false])
	var its := ["kept", "Go on from the autosave" if auto else "Go on from what was kept"]
	var save := ["save", "Go on from the save"]
	var answer: Dictionary = await _ask("GoOnFrom", "Which one?", texts, "", [(save if newer else its) + [""]], its if newer else save)
	print("world: %s: %s %s Answer: %s" % [name, first, which, answer["answer"] if answer["answer"] != "" else "cancelled"])
	return path if answer["answer"] == "save" else str(kept["path"]) if answer["answer"] == "kept" else ""


## The session came to an end of its own, so nothing is offered as rescued. `discarded`: without saving, so what its autosaves hold
## beyond the save was left behind on purpose.
func ended(discarded := false) -> void:
	if not world.is_empty():
		world["ended"] = true
		world["discarded"] = discarded
		Files.note_playing(world, _data)


## Factorio stopped by itself.
func server_died() -> void:
	if not world.is_empty():
		world["by"] = "Factorio"
		Files.note_playing(world, _data)


## Whether saving needs a name first: an autosave nobody knows the world of.
func needs_name() -> bool:
	return not world.is_empty() and str(world["path"]) == ""


## What is played, written into Zenith's copy and kept there: the program ends and the player can't be asked. It is listed
## on the load screen, and goes into the player's save from there.
func keep() -> bool:
	if world.is_empty():
		return false
	_pending(world, true)
	var written: Dictionary = await launcher.save_working()
	if not written["ok"] and launcher.is_running():
		# The character can't be given back now (it is in a rocket, say): saved as it is. Loaded in Zenith again it goes on so,
		# and saving it then gives it back.
		written = await launcher.save_working(true)
	print("world: %s: %s" % [world["name"], "kept in Zenith's copy" if written["ok"] else "not kept: " + str(written["why"])])
	if not written["ok"]:
		if not Files.note_unsaved(str(world["name"]), str(world["path"]), str(written["why"])):
			launcher.unsaid = Files.not_noted(str(world["name"]), str(written["why"]))
	return written["ok"]


## The server that plays the copy: another Zenith leaves it alone then.
func note_server(pid: int) -> void:
	world["server"] = pid
	Files.note_playing(world, _data)


## Whether the copy of `played` holds something its save doesn't.
func _pending(played: Dictionary, on: bool) -> void:
	played["pending"] = on
	if is_same(played, world):
		Files.note_playing(played, _data)


# --- saving ----------------------------------------------------------------------------------

## Saves into the world's own save. True once it is there; false when it isn't: cancelled, or refused and said so. `leaving`: what
## the player does ("Quit game"): the same window then asks both whether to save and about the overwriting, and has Don't
## save (`left`). `next`: the save the player leaves for. What Zenith kept is not taken away then when it is that very one.
func save(leaving := "", next := "") -> bool:
	left = false
	if _busy or world.is_empty():
		return false
	_busy = true
	_leaving = leaving
	_next = next
	said = ""
	var done := false
	if needs_name():
		done = await _save_as()
	else:
		done = await _save_to(world)
	_busy = false
	_leaving = ""
	_next = ""
	return done


## Save as: under a new name, or over another world. The game goes on in that one.
func save_as() -> bool:
	if _busy or world.is_empty():
		return false
	_busy = true
	said = ""
	var done: bool = await _save_as()
	_busy = false
	return done


## Whether save() would ask nothing.
func asks_nothing() -> bool:
	if world.is_empty() or str(world["path"]) == "" or bool(world["autosave"]):
		return false
	var path := str(world["path"])
	var known := Files.remembered(path, str(world["mark"]))
	if _every_time():
		return str(known.get("choice", "")) != ""
	return not FileAccess.file_exists(path) or not _first_time(path, known)


## Settings -> Factorio -> Back up before saving: "every" asks each time, as before; else only the first time.
static func _every_time() -> bool:
	return str(Settings.get_value("factorio", "backup_when")) == "every"


const SAME_TICKS := 120  # the game runs a moment for the save itself


## Whether the save still holds what is played: saved just now, and the game hasn't gone on since. Then leaving asks nothing.
func nothing_unsaved() -> bool:
	if world.is_empty() or not world.has("saved_tick"):
		return false
	var since: int = int(Bridge.newest_tick) - int(world["saved_tick"])
	if since < 0 or since > SAME_TICKS:
		return false
	var played := world
	return await _job(func() -> String: return _state(played)) == "same"


## Whether save(leaving) has a question to ask in which the player can leave without saving too. Else front_end.gd asks that.
func asks_on_leaving() -> bool:
	if world.is_empty() or needs_name():
		return false
	var played := world
	var state: String = await _job(func() -> String: return _state(played))
	return state == "changed" or (state == "same" and not asks_nothing())


func _state(t: Dictionary) -> String:
	var path := str(t["path"])
	if not FileAccess.file_exists(path):
		return "gone"
	if Files.read_only(path):
		return "read_only"
	return "same" if Files.still(path, t["identity"], true) else "changed"


func _save_to(t: Dictionary) -> bool:
	var state: String = await _job(func() -> String: return _state(t))
	var known := Files.remembered(str(t["path"]), str(t["mark"]))
	var backup := false
	var tick := ""
	if state == "read_only":
		return await _refused(t, "the save is marked read-only")
	if state == "changed":
		var answer: Dictionary = await _ask_changed(t)
		if answer["answer"] == "new":
			return await _save_as()
		if answer["answer"] != "over":
			return false
		backup = true
		t["identity"] = await _job(func() -> Dictionary: return Files.identity(str(t["path"])))
	elif state == "same" and not _every_time():
		# Once, before Zenith's first write to a save; and whenever something else would be lost: an autosave, another world.
		if bool(t.get("autosave", false)) or not is_same(t, world) or _first_time(str(t["path"]), known):
			var answer: Dictionary = await _ask_overwrite(t)
			if answer["answer"] == "new":
				return await _save_as()
			if answer["answer"] != "backup":
				return false
			backup = true
		elif _never_written(known):
			backup = true  # (one of Zenith's own, from an older one: kept once as it was, without a word)
	elif state == "same":
		var choice := str(known.get("choice", ""))
		# The tick is for this world's own progress: another world over it (Save as), or an autosave, is always asked about.
		if choice == "" or bool(t.get("autosave", false)) or not is_same(t, world):
			var answer: Dictionary = await _ask_overwrite(t)
			choice = str(answer["answer"])
			if choice == "new":
				return await _save_as()
			if choice == "" or choice == "DontSave":
				return false
			tick = choice if answer["tick"] else ""
			backup = choice == "backup"
		else:
			var prev: Variant = _backed_up.get(Files.norm(str(t["path"])))
			backup = choice == "backup" and not (prev is Dictionary and bool((prev as Dictionary).get("saved", false)))
	return await _write(t, backup, tick)


## A save of the player's own that Zenith has never written: asked about, and a copy is kept whatever the player chose. (Backing up only
## the first time: any save it didn't make and has never written, wherever it is, but not Zenith's own.)
static func _first_time(path: String, known: Dictionary) -> bool:
	if not _every_time():  # (every folder, a zip install's too: whatever Zenith didn't make and has never written)
		return _never_written(known) and not _zeniths(path, known)
	if bool(known.get("made", false)) or str(known.get("kept", "")) != "":
		return false
	return _factorios(path)


## Backing up only the first time: nothing says that Zenith made it or wrote it. (0.3.3 and older left no record of that.)
static func _never_written(known: Dictionary) -> bool:
	return not bool(known.get("made", false)) and ["kept", "sum", "choice"].all(func(k: String) -> bool: return str(known.get(k, "")) == "")


## Zenith's own, whatever is known of it: in its own saves folder (not when that is set to one where a Factorio keeps its saves), or moved out of that by combining (combine_saves.gd _follow_choices).
static func _zeniths(path: String, known: Dictionary) -> bool:
	return bool(known.get("own", false)) or (Files.inside(path, Paths.saves_dir()) and not _factorios(path) and not Combine._is_a_factorios(Paths.saves_dir()))


## In a saves folder that Factorio's own list shows: the system's, or a zip install's listed beside it.
static func _factorios(path: String) -> bool:
	var dirs: Array[String] = [Paths.factorio_saves_dir()]
	dirs.append_array(Paths.factorio_other_saves_dirs())
	return dirs.any(func(dir: String) -> bool: return Files.inside(path, dir))


## One backup of one state is enough; never none: reuses an intact identical backup if present, else makes one.
static func _ensure_backup(path: String, untouched: bool, prev: Dictionary) -> Dictionary:
	var bak := str(prev.get("path", ""))
	if bak != "" and FileAccess.file_exists(bak):
		var sum := FileAccess.get_sha256(path)
		if sum != "" and sum == str(prev.get("sum", "")) and FileAccess.get_sha256(bak) == sum:
			return {"ok": true, "path": bak, "why": "", "world": str(prev.get("world", "")), "reused": true, "sum": sum}
	var found := Files.existing_backup(path)
	if not found.is_empty():
		return found
	var made := Files.backup(path, untouched)
	if made["ok"]:
		made["reused"] = false
		made["sum"] = FileAccess.get_sha256(str(made["path"]))
	return made


## What is played, into the save `t`: `world` itself, or for Save as another one, in which the game then goes on. `tick`: what
## to do from now on without asking.
func _write(t: Dictionary, backup: bool, tick := "") -> bool:
	var played := world
	var path := str(t["path"])
	var name := str(t["name"])
	var known := Files.remembered(path, str(t["mark"])).duplicate()  # (of the save as it is now: a renamed one is known by that)
	var was_pending := bool(played.get("pending", false))
	fe._show_progress("Save game", "Saving %s…" % name, 0.2, false, Callable(), false)  # (no Cancel: a save isn't left half done)
	_pending(played, true)
	var written: Dictionary = await launcher.save_working()
	if not written["ok"]:
		_pending(played, was_pending)
		return await _refused(t, str(written["why"]))
	var working := str(played["working"])
	var own: Dictionary = written["own"]
	var lines: String = await _job(func() -> String: return Files.first_player(working, own))
	if lines != "":
		print("world: %s: its first player in Factorio starts anew: %s" % [name, lines])
	var first := false
	var backed_up := ""
	if FileAccess.file_exists(path) and not bool(t.get("new", false)):
		first = _first_time(path, known)
		if backup or first:
			fe._set_progress("Backing up %s…" % name, 0.5)
			var untouched := str(known.get("kept", "")) == ""
			var key := Files.norm(path)
			var prev: Dictionary = _backed_up[key] if _backed_up.get(key) is Dictionary else {}
			var kept: Dictionary = await _job(func() -> Dictionary: return _ensure_backup(path, untouched, prev))
			if not kept["ok"]:
				return await _refused(t, "the backup couldn't be made, so nothing was overwritten: " + str(kept["why"]))
			_backed_up[key] = {"path": str(kept["path"]), "sum": str(kept.get("sum", "")), "world": str(kept["world"]), "saved": bool(prev.get("saved", false))}
			var file := str(kept["path"]).get_file()
			if not bool(kept.get("reused", false)):
				backed_up = str(kept["world"])
				print("world: %s: backed up as %s" % [name, file])
			if untouched:
				known["kept"] = file
	fe._set_progress("Saving %s…" % name, 0.8)
	var was: Dictionary = t["identity"]
	var done: Dictionary = await _job(func() -> Dictionary: return Files.write_over(working, path, was))
	if not done["ok"]:
		if str(done["code"]) != "changed":
			return await _refused(t, str(done["why"]))
		# Something wrote it just now, or it is there though the name was free: asked about as any save that has changed.
		fe._hide_progress()
		t["new"] = false
		return await _save_to(t)
	fe._hide_progress()
	if tick != "" or not is_same(t, played):
		known["choice"] = tick  # (another world from now on: what was ticked for the one before isn't for this)
	if bool(t.get("new", false)):
		known["made"] = true
	var binned: bool = await _saved(t, played, done["identity"], known)
	if backed_up != "":
		var gone: Array = await _job(func() -> Array: return Files.thin_backups(backed_up))
		if not gone.is_empty():
			print("world: %s: %d older backups put in the recycle bin, the newest %d and the first one kept: %s" % [name, gone.size(), Files.KEEP_BACKUPS, ", ".join(gone)])
	said = "Saved " + name + _where(path) + (". The save as it was is in Backups" if first and not backup else "") \
		+ (". Its first player in Factorio starts with a new character" if lines != "" else "") \
		+ (". The kept state it came from is in the recycle bin" if binned else "")
	print("world: %s: saved into %s" % [name, path.get_file()])
	return true


## Where the save is when Factorio's own list doesn't have it.
func _where(path: String) -> String:
	if _factorios(path):
		return ""
	var folder := "Zenith's folder" if Files.inside(path, Paths.saves_dir()) else path.get_base_dir()
	return " in %s. Factorio's own list doesn't show it" % folder


## `t` holds what is played now: the game goes on in it, with `known` remembered for it. Whether the kept state that was played
## went to the recycle bin.
func _saved(t: Dictionary, played: Dictionary, now: Dictionary, known: Dictionary) -> bool:
	var path := str(t["path"])
	var working := str(played["working"])
	var mark: String = await _job(func() -> String: return Files.world_mark(path))
	known.merge({"sum": now["sum"], "size": now["size"], "at": int(Time.get_unix_time_from_system())}, true)
	Files.remember(path, mark, known)
	played.merge({"path": path, "name": t["name"], "identity": now, "mark": mark, "autosave": false, "saved_at": int(Time.get_unix_time_from_system())}, true)
	var key := Files.norm(path)
	if _backed_up.get(key) is Dictionary:
		(_backed_up[key] as Dictionary)["saved"] = true
	launcher.adopt_world(played)
	Files.note_last(path)
	var kept := str(played.get("kept", ""))
	var binned := false
	if kept != "" and not Files.same_path(kept, _next):
		binned = await _job(func() -> bool: return Files.forget_kept(kept))
	played.erase("kept")
	played["saved_tick"] = int(Bridge.newest_tick)
	played["clean"] = await _job(func() -> String: return Files.fingerprint(working))
	_pending(played, false)
	return binned


# --- the questions ---------------------------------------------------------------------------

func _ask_overwrite(t: Dictionary) -> Dictionary:
	var every := _every_time()
	var texts := [[(EARLY if every else FIRST) % t["name"], false], [AWAY, true]]
	if _leaving != "":
		texts.push_front(["Save \"%s\" first?" % t["name"], false])
	if not launcher.added_mods.is_empty():
		texts.append(["Added to it from the Mods window: %s." % ", ".join(launcher.added_mods), true])
	if not every:
		return await _ask("Overwrite", _leaving if _leaving != "" else "Save game", texts, "", [["new", "Save as a new world", ""]], ["backup", "Save"])
	return await _ask("Overwrite", _leaving if _leaving != "" else "Save game", texts, "Don't ask again for this world",
		[["new", "Save as a new world", ""], ["plain", "Save without a backup", ""]], ["backup", "Back up and save"])


func _ask_changed(t: Dictionary) -> Dictionary:
	var text := CHANGED
	if bool(t.get("autosave", false)):
		text = NEWER
	elif is_same(t, world) and str(t.get("kept", "")) != "":
		text = NEWER_KEPT  # (mostly by Zenith itself, after that state was kept)
	text = text % t["name"]
	return await _ask("Changed", "This save has changed", [[text, false], [KEEPS, true]], "", [["over", "Overwrite it", "FRedButton"]], ["new", "Save as a new world"])


## It couldn't be saved: why, and what can be done.
func _refused(t: Dictionary, why: String) -> bool:
	fe._hide_progress()
	print("world: %s: not saved: %s" % [t["name"], why])
	if not launcher.is_running():
		return false  # Factorio has stopped: front_end.gd says so, and there is nothing to try again with
	var texts := [["\"%s\" wasn't saved: %s." % [t["name"], why.trim_suffix(".")], false],
		["The save is as it was. What you played goes on here; save it as a new world to be sure of it.", true]]
	var answer: Dictionary = await _ask("Refused", "Save game", texts, "", [["again", "Try again", ""]], ["new", "Save as a new world"])
	match answer["answer"]:
		"again":
			return await _save_to(t)
		"new":
			return await _save_as()
	return false


## A window with Cancel on the left, the `middle` buttons and the green one: [id, text(, style)]. {"answer": the id, "" for
## Cancel and Esc, "tick"}. While the player is leaving there is Don't save too: `left`, and nothing is written.
func _ask(called: String, title: String, texts: Array, tick: String, middle: Array, confirm: Array) -> Dictionary:
	var out := {"answer": "", "tick": false}
	var o := MenuKit.overlay(0.35)
	o.name = called
	if _leaving != "":
		middle = [["DontSave", "Don't save", "FRedButton"]] + middle
	var parts := MenuKit.window(title)
	MenuKit.overlay_center(o).add_child(parts[0])
	var box: VBoxContainer = parts[1]
	for t: Array in texts:
		var l := MenuKit.paragraph(t[0], WIDTH)
		if t[1]:
			l.add_theme_color_override("font_color", Kit.DISABLED_TEXT)
		box.add_child(l)
	var again: CheckBox = null
	if tick != "":
		again = MenuKit.checkbox(tick, false)
		again.name = "DontAskAgain"
		again.toggled.connect(func(_on: bool) -> void: Sfx.play_ui("gui-checkbox-click"))
		box.add_child(again)
	var row: Array = MenuKit.dialog_buttons("Cancel", confirm[1])
	var answer := func(id: String, sound: String) -> void:
		Sfx.play_ui(sound)
		out["answer"] = id
		out["tick"] = again != null and again.button_pressed
		fe._pop_overlay()
	var at := 2
	for m: Array in middle:
		var b := MenuKit.button(m[1], m[2])
		b.name = str(m[0])
		b.custom_minimum_size.y = Kit.px(32)
		b.pressed.connect(answer.bind(m[0], "gui-click"))
		row[0].add_child(b)
		row[0].move_child(b, at)
		at += 1
	(row[1] as Button).name = "cancel"
	(row[1] as Button).pressed.connect(answer.bind("", "gui-back"))
	(row[2] as Button).name = str(confirm[0])
	(row[2] as Button).pressed.connect(answer.bind(confirm[0], "gui-green-confirm"))
	box.add_child(row[0])
	await _until_closed(o)
	left = str(out["answer"]) == "DontSave"
	return out


func _until_closed(o: Control) -> void:
	_asking = true
	fe._push_overlay(o)
	while is_instance_valid(o) and not o.is_queued_for_deletion() and is_inside_tree():
		await get_tree().process_frame
	_asking = false


## Save as: the worlds there are, a click for its name, and a name of one's own. {} when cancelled, else {"path", "name", "new"}.
func _ask_name() -> Dictionary:
	var out := {}
	var o := MenuKit.overlay(0.35)
	o.name = "SaveAs"
	var parts := MenuKit.window("Save as")
	MenuKit.overlay_center(o).add_child(parts[0])
	var box: VBoxContainer = parts[1]
	var deep: Array = Kit.deep_scroll(Kit.pxv(520, 260))
	box.add_child(deep[0])
	var list := VBoxContainer.new()
	list.add_theme_constant_override("separation", 0)
	list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	deep[1].add_child(list)
	var fresh := Files.new_world_path("x").get_base_dir()
	# (In the folder Zenith among Factorio's saves, a name Factorio's own list has is that world's all the same.)
	var others := Paths.factorio_saves_dir() if fresh == Saves.zenith_dir() else ""
	var first := Files.world_name(Files.free_path(fresh, str(world["name"])))
	for n in range(2, 1000):
		if others == "" or not Files.taken(others.path_join(first + ".zip")):
			break
		first = Files.world_name(Files.free_path(fresh, "%s (%d)" % [world["name"], n]))
	var name_edit := MenuKit.textbox(first, "Save name")
	name_edit.name = "SaveName"
	name_edit.custom_minimum_size.x = Kit.px(520)
	var picked := {}
	var there := Saves.worlds(_data)
	tell_apart(there)
	for s: Dictionary in there:
		if s.get("folder", false) or s["source"] in ["autosave", "kept"] or Saves.is_autosave_name(str(s["name"])):
			continue
		var b := save_row(s, false)
		var entry := s
		b.pressed.connect(func() -> void:
			Sfx.play_ui("gui-click")
			picked.merge(entry, true)
			name_edit.text = str(entry["name"]))
		list.add_child(b)
	box.add_child(name_edit)
	var row: Array = MenuKit.dialog_buttons("Cancel", "Save")
	box.add_child(row[0])
	(row[1] as Button).pressed.connect(func() -> void:
		Sfx.play_ui("gui-back")
		fe._pop_overlay())
	var go := func() -> void:
		var clicked := str(picked.get("name", "")) != "" and name_edit.text == str(picked["name"])
		var name := name_edit.text if clicked else Files.file_name(name_edit.text)
		var path := str(picked["path"]) if clicked else fresh.path_join(name + ".zip")
		if not clicked and others != "" and not Files.taken(path) and Files.taken(others.path_join(name + ".zip")):
			path = others.path_join(name + ".zip")
		var no := Files.name_problem(name) if not clicked else ""
		if no != "":
			fe._show_message("Save game", no)
			return
		Files.mend_all([path.get_base_dir()])  # (one of this name that a crash caught: it is there again, and asked about)
		if Files.taken(path) and not FileAccess.file_exists(path):
			fe._show_message("Save game", "There is already a save called \"%s\"." % name)
			return
		Sfx.play_ui("gui-green-confirm")
		out.merge({"path": path, "name": name, "new": not FileAccess.file_exists(path)}, true)
		fe._pop_overlay()
	(row[2] as Button).name = "SaveAsConfirm"
	(row[2] as Button).pressed.connect(go)
	name_edit.text_submitted.connect(func(_t: String) -> void: go.call())
	name_edit.grab_focus.call_deferred()
	await _until_closed(o)
	return out


func _save_as() -> bool:
	var to: Dictionary = await _ask_name()
	if to.is_empty():
		return false
	var path := str(to["path"])
	if Files.same_path(path, str(world["path"])):
		return await _save_to(world)
	var t := {"path": path, "name": to["name"], "identity": {}, "mark": "", "autosave": false, "new": to["new"]}
	if to["new"]:
		return await _write(t, false)
	t["identity"] = await _job(func() -> Dictionary: return Files.identity(path))
	t["mark"] = await _job(func() -> String: return Files.world_mark(path))
	return await _save_to(t)


# --- the lists -------------------------------------------------------------------------------

## Saves in `list` with the same name (Factorio's own and Zenith's copy of it, say) say which is which: "beside", a second line
## in their rows.
static func tell_apart(list: Array) -> void:
	var named := {}
	for s: Dictionary in list:
		if not s.get("folder", false):
			var name := str(s["name"]).to_lower()
			if not named.has(name):
				named[name] = []
			(named[name] as Array).append(s)
	for name: String in named:
		var same: Array = named[name]
		if same.size() < 2:
			continue
		var theirs := {}  # the worlds of Factorio's among them
		for s: Dictionary in same:
			if s["source"] == "factorio":
				theirs[Files.world_mark(str(s["path"]))] = true
		theirs.erase("")
		for s: Dictionary in same:
			var auto := Saves.is_autosave_name(str(s["name"]))
			match str(s["source"]):
				"factorio":
					s["beside"] = "Factorio's own autosave" if auto else "Factorio's own save"
				"autosave":
					s["beside"] = "Zenith's autosave"
				"kept":
					s["beside"] = "Played in Zenith, not in its save yet"
				_:
					s["beside"] = "Zenith's copy of Factorio's save" if theirs.has(Files.world_mark(str(s["path"]))) else "Zenith's own save"


## A name that ends with "…" where its row does; `tip`: what shows it whole.
static func cut_label(text: String, tip: Control = null) -> Label:
	var l := Kit.label(text)
	l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	l.clip_text = true
	l.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	if tip == null:
		l.mouse_filter = Control.MOUSE_FILTER_PASS
		tip = l
	tip.tooltip_text = text
	return l


## The name in a save's row, and under it which one it is when another has the same (tell_apart).
static func name_cell(s: Dictionary, selected: bool, row: Button) -> Control:
	var name_label := cut_label(str(s["name"]), row)
	name_label.name = "RowName"
	var beside := str(s.get("beside", ""))
	if beside == "":
		if selected:
			name_label.add_theme_color_override("font_color", Kit.BLACK)
		return name_label
	row.custom_minimum_size.y = Kit.px(46)
	row.tooltip_text += "\n" + beside
	var cell := VBoxContainer.new()
	cell.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	cell.alignment = BoxContainer.ALIGNMENT_CENTER
	cell.mouse_filter = Control.MOUSE_FILTER_IGNORE
	cell.add_theme_constant_override("separation", 0)
	var which := Kit.label(beside)
	which.name = "Beside"
	which.clip_text = true
	which.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	which.add_theme_color_override("font_color", Kit.BLACK if selected else Kit.DISABLED_TEXT)
	if selected:
		name_label.add_theme_color_override("font_color", Kit.BLACK)
	cell.add_child(name_label)
	cell.add_child(which)
	return cell


## A save's row in a list: its name, where it is from (with `tagged`), when it was played.
static func save_row(s: Dictionary, selected: bool, tagged := true) -> Button:
	var b := Button.new()
	b.theme_type_variation = "FListItemSelected" if selected else "FListItem"
	b.focus_mode = Control.FOCUS_NONE
	b.custom_minimum_size.y = Kit.px(28)
	b.clip_text = true
	var row := HBoxContainer.new()
	row.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	row.offset_left = Kit.px(8)
	row.offset_right = -Kit.px(8)
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_child(name_cell(s, selected, b))
	var from := Kit.label(source_tag(str(s["source"])))
	from.name = "From"
	from.custom_minimum_size.x = Kit.px(74)
	from.add_theme_color_override("font_color", Kit.DISABLED_TEXT)
	var date := Kit.label(Saves.when(int(s["modified"])))
	date.custom_minimum_size.x = Kit.px(118)
	date.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	from.visible = tagged
	for l: Label in [from, date]:
		l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		if selected:
			l.add_theme_color_override("font_color", Kit.BLACK)
		row.add_child(l)
	b.add_child(row)
	return b


static func source_tag(source: String) -> String:
	match source:
		"factorio":
			return "Factorio"
		"kept":
			return "Kept"
	return "Zenith"


## Whether Zenith asks the next time it saves over this save, for what the load screen says under it. (Not for one it made or has
## written before: Save just saves.)
static func _will_ask(path: String) -> String:
	var known := Files.remembered(path, Files.world_mark(path))
	if _every_time():
		return "" if str(known.get("choice", "")) != "" else " Zenith asks before it overwrites it."
	return " Zenith asks before it first overwrites it." if _first_time(path, known) else ""


## What the load screen says under a save.
static func source_note(s: Dictionary) -> String:
	match str(s["source"]):
		"factorio":
			if Saves.is_autosave_name(str(s["name"])):
				return "One of Factorio's autosaves. Saving in Zenith asks for a name; the autosave isn't touched."
			return "In Factorio's saves folder. Saving in Zenith updates this save, so your progress is there in Factorio too." + _will_ask(str(s["path"]))
		"autosave":
			var of := str(s.get("of", ""))
			return "Zenith's autosave" + (" of \"%s\". Saving updates that world. Zenith always asks before that." % of if of != "" else ".")
		"kept" when str(s.get("of", "")) == "":
			return "Played in Zenith and never saved. Saving it asks for a name."
		"kept":
			return "What you played in \"%s\" that never got into its save, for example because Zenith was closed. Load it and save to put it there." % s["name"]
	if Files.inside(str(s.get("path", "")), Saves.zenith_dir()):
		return "In the folder Zenith among Factorio's saves. Saving updates this save, so your progress is there in Factorio too." + _will_ask(str(s["path"]))
	return "In Zenith's saves folder. Saving updates this save." + _will_ask(str(s["path"]))


## The backups, to put one back as a world of its own or to delete it.
func show_backups(changed: Callable) -> void:
	var o := MenuKit.overlay(0.35)
	o.name = "Backups"
	var parts := MenuKit.window("Backups")
	MenuKit.overlay_center(o).add_child(parts[0])
	var box: VBoxContainer = parts[1]
	var note := MenuKit.paragraph("Restoring makes a new world and leaves the backup and your save as they are. Zenith keeps the newest %d of its backups of each world, and the first one, from before it wrote to that save. Older ones go to the recycle bin." % Files.KEEP_BACKUPS, 640)
	note.add_theme_color_override("font_color", Kit.DISABLED_TEXT)
	box.add_child(note)
	var total := Kit.label("")
	total.name = "BackupsTotal"
	box.add_child(total)
	var deep: Array = Kit.deep_scroll(Kit.pxv(640, 320))
	box.add_child(deep[0])
	var list := VBoxContainer.new()
	list.name = "BackupList"
	list.add_theme_constant_override("separation", Kit.px(4))
	list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	deep[1].add_child(list)
	var fill := {}
	fill["f"] = func() -> void:
		for c in list.get_children():
			c.queue_free()
		var all := Files.backups()
		var room := 0
		for b: Dictionary in all:
			room += int(b["size"])
		total.text = "%d %s, %.1f MB together" % [all.size(), "backup" if all.size() == 1 else "backups", room / 1048576.0]
		total.visible = not all.is_empty()
		if all.is_empty():
			var none := Kit.label("  No backups yet")
			none.add_theme_color_override("font_color", Kit.DISABLED_TEXT)
			list.add_child(none)
		for b: Dictionary in all:
			list.add_child(_backup_row(b, changed, fill))
	(fill["f"] as Callable).call()
	var row: Array = MenuKit.dialog_buttons("Back", "")
	var folder := MenuKit.button("Open folder")
	folder.custom_minimum_size.y = Kit.px(32)
	folder.pressed.connect(func() -> void:
		Sfx.play_ui("gui-click")
		DirAccess.make_dir_recursive_absolute(Files.backups_dir())
		OS.shell_open(Files.backups_dir()))
	row[0].add_child(folder)
	box.add_child(row[0])
	(row[1] as Button).pressed.connect(func() -> void:
		Sfx.play_ui("gui-back")
		fe._pop_overlay())
	fe._push_overlay(o)


func _backup_row(b: Dictionary, changed: Callable, fill: Dictionary) -> Control:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", Kit.px(8))
	row.add_child(Kit.label(" "))
	row.add_child(cut_label(str(b["name"])))
	row.add_child(Kit.label(Saves.when(int(b["made"]))))
	var size := Kit.label("%.1f MB" % (int(b["size"]) / 1048576.0))
	size.custom_minimum_size.x = Kit.px(80)
	size.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	row.add_child(size)
	var restore := MenuKit.button("Restore")
	restore.name = "Restore"
	restore.pressed.connect(func() -> void:
		if _restoring:
			return  # (two of one world at once would take the same name)
		_restoring = true
		Sfx.play_ui("gui-click")
		var dir := Files.new_world_path("x").get_base_dir()
		var put: Dictionary = await _job(func() -> Dictionary: return Files.copy_free(str(b["path"]), dir, str(b["name"])))
		fe._show_message("Backups", "Restored as the world \"%s\"." % Files.world_name(str(put["path"])) if put["why"] == "" else "This backup couldn't be restored: %s." % put["why"])
		_restoring = false
		changed.call())
	row.add_child(restore)
	var delete := MenuKit.button("Delete", "FRedButton")
	delete.name = "Delete"
	var gone := func() -> void:
		if not Saves.delete(str(b["path"])):
			fe._show_message("Backups", "Couldn't delete %s." % b["path"])
		(fill["f"] as Callable).call()
	delete.pressed.connect(func() -> void:
		Sfx.play_ui("gui-click")
		fe._show_confirm("Delete backup", "Delete this backup of \"%s\"? It goes to the recycle bin." % b["name"], "Delete", gone, true))
	row.add_child(delete)
	return row


# --- off the main thread ---------------------------------------------------------------------

func _job(work: Callable) -> Variant:
	var out := [null]
	var run := func() -> void: out[0] = work.call()
	# High priority: Godot 4.8 holds the others back when few threads are there, and the player waits for this one.
	var task := Workers.add(run, true, "world files")
	_tasks.append(task)
	while not WorkerThreadPool.is_task_completed(task):
		await get_tree().process_frame
		if not is_inside_tree():
			return out[0]  # (_exit_tree waited for it)
	WorkerThreadPool.wait_for_task_completion(task)
	_tasks.erase(task)
	return out[0]


## The program ends with a file being written: that is finished first. (What waits for it above never goes on.)
func _exit_tree() -> void:
	for task in _tasks:
		WorkerThreadPool.wait_for_task_completion(task)
	_tasks.clear()
