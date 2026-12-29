extends RefCounted
## Moves Zenith's own worlds into a folder "Zenith" among Factorio's saves (docs/SAVES-IN-PLACE.md, "Combining the worlds"). Files
## only, no windows (combine_window.gd): begin(), then move_next() until it says so, then finish(). go() does all of it at once.
##
## No world is ever deleted here, nor written over:
## - On one drive a save is renamed, in one step (file_move). There is never a second one.
## - On two drives it is copied, read again and compared; then the original is renamed into the folder OLD_FOLDER beside it, where
##   Zenith never touches it again.
## - A half-made copy goes only while the original is there. A whole one never does: when it can't be used, it goes to the backups.
## - When anything is unclear the save stays where it is, in the list and playable, and the player is told why.
##
## Each save is written into the list (LIST_FILE) before it is touched and after everything of it has arrived. After a crash resume()
## ends the one that was on its way, or leaves it where it is.
##
## Renamed by the native library alone: Godot's own rename copies to another drive without a word and then deletes, and it deletes
## a file that has the new name. Without the library nothing is moved.

const Files := preload("res://scripts/menu/save_files.gd")
const Saves := preload("res://scripts/menu/saves.gd")
const Paths := preload("res://scripts/menu/paths.gd")
const Programs := preload("res://scripts/menu/programs.gd")
const WorldMods := preload("res://scripts/menu/world_mods.gd")

const LIST_FILE := "saves-moved.json"  # in Zenith's user folder: where each save was and is
const MARKER_FILE := "saves-moving.json"  # there too, while saves are moved: nobody plays meanwhile
const NOTE_FILE := "Where your worlds are.txt"  # in the folder they were in
const NOTE_HEAD := "Zenith moved your worlds from this folder."
const OLD_FOLDER := Saves.MOVED_ORIGINALS
const DEEPEST := 8  # folders in folders
const MARKER_S := 2 * 3600  # (longer than any one save takes: it is written anew at each)
const LOOK_AGAIN_MSEC := 3000  # how old the last look for a running Factorio may be before the next save
const JUST_ENDED_MSEC := 1500
const WAIT_MSEC := 3000  # for another program (a virus scanner, a sync) to let go of one of Zenith's own notes

const NO_LIBRARY := "Zenith moves worlds only with its own library, and that is missing here or too old. Unpack the download again."
const PLAYED := "Factorio is running, or another Zenith is playing. Close it and try again."
const CHANGED := "it was saved again meanwhile"
const OPEN := "another program has it open, or Zenith isn't allowed to write to it"
const LIST_FULL := "Zenith can't write down where it goes (is the disk full?)"

# A test's own instead.
static var step := func(_name: String) -> void: pass
static var ask_factorio := func() -> bool: return factorio_runs()
static var ask_server := func() -> bool: return false  # whether a world is played or started in Zenith's server folder (combine_window.gd)
static var other_drive := false
static var rename := func(from: String, to: String) -> String: return Files.SafeFile.place(from, to)
static var in_cloud := func(path: String) -> bool: return bool(system().call("file_in_cloud", path))


## The native library with what moving a save needs, null without.
static func system() -> RefCounted:
	var nat := Files._native()
	return nat if nat != null and nat.has_method("file_in_cloud") else null


# --- what there is ---------------------------------------------------------------------------

## The folder the saves go to, "" without Factorio's saves folder.
static func target() -> String:
	var own := Paths.factorio_saves_dir()
	return own.path_join(Saves.COMBINED) if own != "" else ""


## The worlds in Zenith's own folder: {"saves": [{"path", "folder" (below that folder, "" in it), "size", "modified"}], "bytes"}. None
## when the two folders lie in one another, when it is the saves folder of a Factorio (one from a zip) or Zenith's backups, or in a
## copy mode, where Zenith writes to its own folder only. Autosaves, files that aren't whole saves, whatever lies behind a link, and
## Zenith's other folders stay where they are.
static func found() -> Dictionary:
	var out := {"saves": [], "bytes": 0}
	var from := Paths.saves_dir()
	var own := Paths.factorio_saves_dir()
	if own == "" or not Files.in_place() or not DirAccess.dir_exists_absolute(from):
		return out
	if within(from, own) or within(own, from) or _is_a_factorios(from):
		return out
	var data := Paths.server_data_dir()
	for dir: String in [Files.backups_dir(), Files.playing_dir(data)]:
		if within(from, dir):
			return out
	var skip := {}
	for dir: String in [data, data.path_join("mods"), data.path_join("saves"), Files.playing_dir(data), Files.backups_dir(), Paths.user_data_dir,
			Paths.default_server_data_dir(), from.path_join(OLD_FOLDER)]:
		skip[Files.norm(Files.real(dir))] = true
	_scan(from, "", out["saves"], 0, skip)
	var copies := Files.copies()
	if not copies.is_empty():  # (nothing of its own is in it: moved, there would be two of one)
		out["saves"] = (out["saves"] as Array).filter(func(s: Dictionary) -> bool: return not Files.is_plain_copy(str(s["path"]), copies))
	for s: Dictionary in out["saves"]:
		out["bytes"] += int(s["size"])
	return out


## Whether `saves` is where a Factorio keeps its own: that one wouldn't find them any more.
static func _is_a_factorios(saves: String) -> bool:
	for dir: String in Paths.factorio_write_dirs():
		if within(saves, dir.path_join("saves")):
			return true
	for dir: String in Paths.factorio_other_saves_dirs():
		if within(saves, dir):
			return true
	var home := Files.real(saves).get_base_dir()
	if saves.get_file().to_lower() != "saves" or Files.same_path(home, Paths.user_data_dir):
		return false
	return ["player-data.json", "config-path.cfg", "config/config.ini"].any(func(f: String) -> bool: return FileAccess.file_exists(home.path_join(f)))


## Whether the folder `dir` is `other` or lies in it, whatever names lead there: letters in another case on a Mac, a folder mounted
## twice, a link.
static func within(dir: String, other: String) -> bool:
	if Files.norm(Files.real(dir)) == Files.norm(Files.real(other)) or Files.inside(dir, other):
		return true
	var id := str(system().call("file_id", other)) if system() != null else ""
	var at := Files.real(dir)
	while id != "" and at != at.get_base_dir() and at != "":
		if str(system().call("file_id", at)) == id:
			return true
		at = at.get_base_dir()
	return false


static func _scan(dir: String, folder: String, out: Array, depth: int, skip: Dictionary) -> void:
	var d := DirAccess.open(dir)
	if d == null:
		return
	d.include_hidden = true
	for file in d.get_files():
		var path := dir.path_join(file)
		if not file.to_lower().ends_with(".zip") or Saves.is_autosave_name(file) or d.is_link(path):
			continue
		# (One in a cloud isn't opened to see whether it is a save: that would fetch it. It counts, and stays: _why_not.)
		if not _cloud(path) and (Saves.leftover(path) or _no_save(path)):
			continue
		out.append({"path": path, "folder": folder, "size": FileAccess.get_size(path), "modified": FileAccess.get_modified_time(path)})
	for sub in d.get_directories():
		if depth < DEEPEST and not sub.begins_with(".") and not d.is_link(dir.path_join(sub)) and not skip.has(Files.norm(Files.real(dir.path_join(sub)))):
			_scan(dir.path_join(sub), folder.path_join(sub), out, depth + 1, skip)


static func _cloud(path: String) -> bool:
	return system() != null and bool(in_cloud.call(path))


## A zip that is no world. (One that can't be opened now, or not be judged, counts: the player is told that it stays.)
static func _no_save(path: String) -> bool:
	var why := str(Files.contents(path)["why"])
	return FileAccess.get_size(path) == 0 or (why == "" and Files.problem(path) == "there is no map in it")


## Whether there are worlds in Zenith's own folder that the player hasn't been told of: an older Zenith was played meanwhile. Not
## those that stayed when the others were moved, nor the copies that "Always play a copy" makes: the player goes on in them there.
static func newer_ones() -> bool:
	var stayed := {}
	for m: Dictionary in load_list(200)["moves"]:
		if str(m.get("state", "")) == "left":
			stayed[Files.norm(str(m["from"]))] = true
		else:
			stayed.erase(Files.norm(str(m["from"])))
	var copies := Files.copies()
	return (found()["saves"] as Array).any(func(s: Dictionary) -> bool: return not stayed.has(Files.norm(str(s["path"]))) and not copies.has(Files.norm(str(s["path"]))))


## Where the save is that was at `path` before Zenith moved it (an old shortcut's), or `path`.
static func now_at(path: String) -> String:
	if not FileAccess.file_exists(path):
		var moves: Array = load_list(200)["moves"]
		for i in range(moves.size() - 1, -1, -1):
			var m: Dictionary = moves[i]
			if str(m.get("state", "")) == "done" and Files.same_path(str(m["from"]), path) and _is_whole(str(m["to"]), m, false):
				return str(m["to"])
	return path


## For the room that is needed and what the player is told; whether a save can be renamed is the system's to say (_move).
static func same_drive(a: String, b: String) -> bool:
	if other_drive or system() == null:
		return false
	var x := str(system().call("file_id", _there(a))).get_slice(":", 0)
	return x != "" and x == str(system().call("file_id", _there(b))).get_slice(":", 0)


# --- nobody plays meanwhile ------------------------------------------------------------------

## Also when the system gives no answer: when in doubt nothing is moved.
static func factorio_runs() -> bool:
	var out: Array = []
	if OS.get_name() == "Windows":
		var said := Programs.run("tasklist.exe", ["/FI", "IMAGENAME eq factorio.exe", "/NH", "/FO", "CSV"], out)
		return said != 0 or "".join(out).to_lower().contains("factorio.exe")
	if Programs.run("/bin/ps", ["-A", "-o", "comm="], out) != 0:
		return true
	for line in "".join(out).split("\n"):
		if line.strip_edges().get_file().to_lower() == "factorio":
			return true
	return false


static func marker_path() -> String:
	return Paths.user_data_dir.path_join(MARKER_FILE)


static var _ours := false  # this Zenith is at it: its own number in a marker says nothing, that may be one from before a restart


## Whether a Zenith, this one too, is moving saves now. One that crashed doesn't count, nor another program that has its number now.
static func moving() -> bool:
	return _ours or _is_alive(_read_soon(marker_path(), 200)["data"])


static func _is_alive(marker: Dictionary) -> bool:
	var pid := int(marker.get("pid", 0))
	if pid <= 0 or pid == OS.get_process_id() or absf(Time.get_unix_time_from_system() - float(marker.get("at", 0.0))) > MARKER_S:
		return false
	var name := str(marker.get("program", ""))
	var out: Array = []
	if OS.get_name() == "Windows":
		var said := Programs.run("tasklist.exe", ["/FI", "PID eq %d" % pid, "/NH", "/FO", "CSV"], out)
		var line := "".join(out).to_lower()
		return said != 0 or (line.contains("\"%d\"" % pid) and (name == "" or line.contains("\"%s\"" % name.to_lower())))
	Programs.run("/bin/ps", ["-p", str(pid), "-o", "comm="], out)
	var runs := "".join(out).strip_edges().get_file()
	return runs != "" and (name == "" or runs.left(15) == name.left(15))  # (Linux knows 15 letters of it)


static func _marker() -> Dictionary:
	return {"about": "Zenith is moving worlds: none may be started, moved or deleted until this file is gone, or that program is.",
		"pid": OS.get_process_id(), "program": OS.get_executable_path().get_file(), "at": Time.get_unix_time_from_system()}


## The marker is this Zenith's from now on, and nobody else's: "" or why not. One that a crash left goes first; both in a step that
## only one of two can do.
static func _claim() -> String:
	const OTHER := "Another Zenith is moving worlds now. Try again when it is done."
	const NO_WRITING := "Nothing can be written to Zenith's folder %s. Is the disk full?"
	if _ours:
		return OTHER
	var mine := "%s.%d" % [marker_path(), OS.get_process_id()]
	var old := mine + ".old"
	for i in 5:
		if FileAccess.file_exists(marker_path()):
			if moving():
				return OTHER
			Files._remove(old)
			if Files.SafeFile.place(marker_path(), old) == "" and _is_alive(Files._read(old)):
				Files.SafeFile.place(old, marker_path())  # (another Zenith's, written just now)
				return OTHER
			Files._remove(old)
		if not Files._write(mine, _marker()):
			return NO_WRITING % Paths.user_data_dir
		var said: String = Files.SafeFile.place(mine, marker_path())
		if said == "":
			_ours = true
			return ""
		Files._remove(mine)
		if said != "there":
			return NO_WRITING % Paths.user_data_dir
	return OTHER


static func _release() -> void:
	if not _ours:
		return
	var until := Time.get_ticks_msec() + WAIT_MSEC
	Files._remove(marker_path())
	while FileAccess.file_exists(marker_path()) and Time.get_ticks_msec() < until:
		OS.delay_msec(25)  # (a virus scanner has it open: left there, no other Zenith could start a world until this one ends)
		Files._remove(marker_path())
	_ours = false


# --- moving ----------------------------------------------------------------------------------

## Makes ready: {"why": "" or what is in the way, "again" (worth another try), "todo": [], "done": 0, "left": [[name, why]], "kept": [the
## folders with the originals of what was copied], "twice": [originals that couldn't be put there]}. No world may be played, and
## nothing of one that was may be waiting (save_files.gd put_aside). The marker comes before every look: a world another Zenith
## starts sees it either before it starts, or is seen here.
static func begin() -> Dictionary:
	var out := {"why": "", "again": false, "todo": [], "left": [], "done": 0, "from": [], "kept": [], "twice": [], "open": [], "moves": [], "looked": 0}
	if target() == "" or system() == null:
		out["why"] = "Factorio's saves folder wasn't found." if target() == "" else NO_LIBRARY
		return out
	var why := _claim()
	if why != "":
		out.merge({"why": why, "again": true}, true)
		return out
	step.call("claimed")
	_make_ready(out)
	if out["why"] != "":
		_release()
	return out


static func _make_ready(out: Dictionary) -> void:
	var to := target()
	if bool(ask_factorio.call()) or bool(ask_server.call()):
		out.merge({"why": PLAYED, "again": true}, true)
		return
	out["looked"] = Time.get_ticks_msec()
	var list := load_list()
	if list["why"] != "":
		out.merge({"why": list["why"], "again": true}, true)
		return
	out["moves"] = list["moves"]
	_end_last(out["moves"])
	var stuck := Files.put_aside(Paths.server_data_dir())
	if stuck != "":
		out["why"] = stuck
		return
	Files.mend_all([Paths.saves_dir(), to])
	var d := DirAccess.open(to.get_base_dir())
	if d == null or FileAccess.file_exists(to) or d.is_link(to):
		out["why"] = "The folder %s can't be used: it is a file or a link." % native(to)
		return
	_clear_tries(to)
	var cannot := _try_out(_there(to))
	if cannot != "":
		out.merge({"why": cannot, "again": true}, true)
		return
	var need := 0
	for s: Dictionary in found()["saves"]:
		s["to"] = (to if str(s["folder"]) == "" else to.path_join(str(s["folder"]))).path_join(str(s["path"]).get_file())
		out["todo"].append(s)
		if not same_drive(str(s["path"]), str(s["to"]).get_base_dir()):
			need += int(s["size"])
	var room := Files.space_left(_there(to))
	if need > 0 and room >= 0 and room < need + 64 * 1048576:
		out.merge({"why": "The disk is too full: %s more are needed for %s." % [size_text(need + 64 * 1048576 - room), native(to)], "again": true, "todo": []}, true)
		return
	step.call("begun")


const TRY := ".zenith-try-"
const TRIED := "Zenith tries whether it can move worlds here."


## The small files of a try (_try_out) that Zenith ended in, by a program that runs no more; only what it wrote itself.
static func _clear_tries(to: String) -> void:
	for dir: String in [to, to.get_base_dir()] if to != "" else []:
		var d := DirAccess.open(dir) if DirAccess.dir_exists_absolute(dir) else null
		if d == null:
			continue
		d.include_hidden = true
		for file in d.get_files():
			var number := file.trim_prefix(TRY).trim_suffix("-2")
			var path := dir.path_join(file)
			if not file.begins_with(TRY) or not number.is_valid_int() or d.is_link(path) or FileAccess.get_size(path) > TRIED.length():
				continue
			if FileAccess.get_file_as_string(path) in ["", TRIED] and FileAccess.get_open_error() == OK \
					and not _is_alive({"pid": int(number), "program": OS.get_executable_path().get_file(), "at": Time.get_unix_time_from_system()}):
				DirAccess.remove_absolute(path)


## Whether a file can be written and get its name in `dir`, tried with a small one before anything is copied: "" or why not.
static func _try_out(dir: String) -> String:
	var one := dir.path_join("%s%d" % [TRY, OS.get_process_id()])
	var two := one + "-2"
	var f := FileAccess.open(one, FileAccess.WRITE)
	var why := "" if f != null else error_string(FileAccess.get_open_error())
	if f != null:
		f.store_string(TRIED)
		f.close()
		why = Files.SafeFile.place(one, two)
	Files._remove(one)
	Files._remove(two)
	return "" if why == "" else "Nothing was moved: Zenith can't put files into %s (%s)." % [native(dir), why.strip_edges().trim_suffix(".")]


## The next save of begin()'s; false when there is none any more. What couldn't be moved is in "left", with why.
static func move_next(run: Dictionary) -> bool:
	if (run["todo"] as Array).is_empty():
		return false
	var t: Dictionary = (run["todo"] as Array).pop_front()
	Files._write(marker_path(), _marker())  # ("at", for who looks at it)
	if Time.get_ticks_msec() - int(run["looked"]) > LOOK_AGAIN_MSEC:
		if bool(ask_factorio.call()) or bool(ask_server.call()):
			for other: Dictionary in [t] + run["todo"]:
				run["left"].append([Files.world_name(str(other["path"])), "Factorio was started meanwhile"])
			(run["todo"] as Array).clear()
			return true
		run["looked"] = Time.get_ticks_msec()
	var why := _move(t, run)
	if why == "":
		run["done"] += 1
		run["from"].append(str(t["path"]))
	else:
		run["left"].append([Files.world_name(str(t["path"])), why])
		print("combine: %s stays: %s" % [t["path"], why])
		if FileAccess.file_exists(str(t["path"])) and not (run["moves"] as Array).any(func(m: Dictionary) -> bool: return str(m.get("state", "")) in ["moving", "left"] and Files.same_path(str(m["from"]), str(t["path"]))):
			_note({"from": str(t["path"]), "to": str(t["to"]), "size": int(t["size"]), "is": "", "mark": "", "state": "left", "at": Time.get_unix_time_from_system()}, run["moves"])
	return true


## The last thing: what couldn't be noted yet, the note in the old folder, and the marker gone.
static func finish(run: Dictionary) -> void:
	for m: Dictionary in run["open"]:
		_end(m, run["moves"])
	if int(run["done"]) > 0:
		_put_note(Paths.saves_dir())
	_empty_folders(run["from"])
	step.call("noted")
	_release()
	print("combine: %d saves moved to %s, %d left" % [run["done"], target(), (run["left"] as Array).size()])


## All of it at once (--combine-saves=now, tests).
static func go() -> Dictionary:
	var run := begin()
	if run["why"] == "":
		while move_next(run):
			pass
		finish(run)
	return run


static func _put_note(dir: String) -> void:
	var text := "%s\r\n\r\nThey are here now, in Factorio's saves folder, so Factorio lists them too:\r\n%s\r\n\r\nWhere each of them was and is stands in\r\n%s\r\n\r\nWorlds that had to be copied to another drive have their old files in the folder \"%s\". Zenith doesn't use them any more and never deletes them; you can.\r\n\r\nTo have a world back here, close Zenith and Factorio and move its .zip file.\r\n" % [
		NOTE_HEAD, native(target()), native(list_path()), OLD_FOLDER]
	if DirAccess.dir_exists_absolute(dir) and Files.SafeFile.write_text(dir.path_join(NOTE_FILE), text) != "":
		print("combine: %s can't be written" % dir.path_join(NOTE_FILE))


## The folders the saves were in go when nothing is left in them (the system refuses to remove any other).
static func _empty_folders(from: Array) -> void:
	for path: String in from:
		var dir := path.get_base_dir()
		while Files.inside(dir, Paths.saves_dir()):
			var d := DirAccess.open(dir.get_base_dir())
			if d == null or d.is_link(dir) or not _is_empty(dir) or d.remove(dir) != OK:
				break
			dir = dir.get_base_dir()


static func _is_empty(dir: String) -> bool:
	var d := DirAccess.open(dir)
	if d == null:
		return false
	d.include_hidden = true
	return d.get_files().is_empty() and d.get_directories().is_empty()


## Why this save is better left alone, "" when nothing speaks against moving it. `look`: gets {"is", "mark"} of it, from the one look
## that found it whole.
static func _why_not(t: Dictionary, look: Dictionary) -> String:
	var from := str(t["path"])
	if not FileAccess.file_exists(from):
		return "it isn't there any more"
	if _cloud(from):
		return "it is only in the cloud (OneDrive, iCloud). Download it first"
	if FileAccess.get_size(from) != int(t["size"]) or FileAccess.get_modified_time(from) != int(t["modified"]):
		return "something is writing to it now"
	if Files.read_only(from):
		return "it is marked read-only"
	var open := FileAccess.open(from, FileAccess.READ_WRITE)
	if open == null:
		return OPEN
	open.close()
	var bad := Files.problem(from)
	if bad != "":
		return "it isn't a save Zenith can check (%s)" % bad
	step.call("looked")
	var zip := Files.contents(from)
	if str(zip["why"]) != "":
		return OPEN
	look.merge({"is": Files.fingerprint_of(zip), "mark": Files.mark_of(zip)}, true)
	return ""


## "" or why the save stays where it is.
static func _move(t: Dictionary, run: Dictionary) -> String:
	var from := str(t["path"])
	var to := str(t["to"])
	var moves: Array = run["moves"]
	var look := {}
	var why := _why_not(t, look)
	if why != "":
		return why
	var dir := to.get_base_dir()
	DirAccess.make_dir_recursive_absolute(dir)
	if not DirAccess.dir_exists_absolute(dir):
		return "the folder %s can't be made" % native(dir)
	if one_file(from.get_base_dir(), dir):
		return "both folders are one and the same now"
	var entry := {"from": from, "to": to, "size": int(t["size"]), "is": look["is"], "mark": look["mark"], "state": "moving", "at": Time.get_unix_time_from_system()}
	var known := Files.remembered(from, look["mark"])  # (it may stand under the name it had before the player renamed it)
	if str(known.get("path", "")) != "" and not Files.same_path(str(known["path"]), from):
		entry["known_as"] = str(known["path"])
	# (The very same file there: an earlier try got as far as the copy, and the original couldn't be put by.)
	if Files.taken(to) and not _same_contents(from, to):
		return "Factorio's folder Zenith has a world of this name already"
	if not _note(entry, moves):
		moves.erase(entry)
		return LIST_FULL
	step.call("listed")
	var copied := FileAccess.file_exists(to)
	if not copied:
		why = "drive" if other_drive else str(rename.call(from, to))
		copied = why == "drive"
		why = _copy(t, entry) if copied else _said(why)
		if why != "" and not FileAccess.file_exists(from) and _is_whole(to, entry, true):
			why = ""  # (it did arrive, whatever the system said)
		if why != "":
			entry["state"] = "left" if FileAccess.file_exists(from) else "moving"
			_note(entry, moves)
			return why if FileAccess.file_exists(from) else "it can't be found now. Zenith looks for it again at its next start"
	step.call("arrived")
	if copied and FileAccess.file_exists(from):
		why = _put_by(entry, t)
		if why == CHANGED:
			entry["state"] = "left"
			_note(entry, moves)
			return "%s, and is still there. The one from before that is %s" % [CHANGED, native(to)]
		if why != "":
			run["twice"].append(from)
			print("combine: %s was copied, and is still there too: %s" % [from, why])
		else:
			var root := Paths.saves_dir().path_join(OLD_FOLDER)
			if not (run["kept"] as Array).has(root):
				run["kept"].append(root)
	step.call("moved")
	if not _end(entry, moves):
		run["open"].append(entry)
	step.call("done")
	return ""


## What belongs to a save that has arrived follows it, and the list says that it is done. False when a note can't be read or written
## now: then the entry stays "moving", and finish() or the next start does it again. (Again does no harm.)
static func _end(entry: Dictionary, moves: Array) -> bool:
	var all := _follow(entry)
	step.call("followed")
	if all:
		entry["state"] = "done"
	return _note(entry, moves) and all


## What file_move answered, for the player.
static func _said(answer: String) -> String:
	if answer == "there":
		return "there is a file with this name already"
	return "the system says: " + answer.strip_edges().trim_suffix(".") if answer != "" else ""


## "" while `path` is still the save begin() found and `sum` was taken of, CHANGED, or OPEN when it can't be read now to tell.
static func _not_as_it_was(path: String, t: Dictionary, sum: String) -> String:
	if not FileAccess.file_exists(path) or FileAccess.get_size(path) != int(t["size"]) or FileAccess.get_modified_time(path) != int(t["modified"]):
		return CHANGED
	var its := Files.fingerprint(path)
	return "" if its == sum else OPEN if its == "" else CHANGED


static func _part(to: String) -> String:
	return to + Files.PART


## To another drive: under a name nobody lists, on the disk, all of it compared, with its old time. It gets its own name only while that
## is free. "" or why not.
static func _copy(t: Dictionary, entry: Dictionary) -> String:
	var from := str(t["path"])
	var to := str(entry["to"])
	var part := _part(to)
	if FileAccess.file_exists(part):
		_clear_part(from, entry)
		if FileAccess.file_exists(part):
			return "a file is in the way: %s" % native(part)
	var why := ""
	var room := Files.space_left(to.get_base_dir())
	if room >= 0 and room < int(t["size"]) + 16 * 1048576:
		return "the disk is full: %s more needed in %s" % [size_text(int(t["size"]) + 16 * 1048576 - room), native(to.get_base_dir())]
	if DirAccess.copy_absolute(from, part) != OK:
		why = "the copy can't be written in %s" % native(to.get_base_dir())
	step.call("copying")
	if why == "":
		why = Files.SafeFile.arrived(part, int(t["size"]), func() -> bool:
			var sum := FileAccess.get_sha256(from)
			return sum != "" and sum == FileAccess.get_sha256(part))
	step.call("copied")
	if not FileAccess.file_exists(part):
		return why if why != "" else "the copy is gone again"
	if not FileAccess.file_exists(from):
		# Deleted from outside meanwhile. The copy may be all there is of this world.
		if not _is_whole(part, entry, true):
			return "it was deleted while Zenith copied it"
		return _said(Files.SafeFile.place(part, to))
	if why == "":
		system().call("file_times", from, part)
		why = _said(str(system().call("file_flush", part)))
	if why == "":
		why = _not_as_it_was(from, t, str(entry["is"]))
	if why == "":
		why = _said(Files.SafeFile.place(part, to))
	if why != "" and FileAccess.file_exists(part):
		_clear_part(from, entry, part)
	return why


## A copy beside `to` that isn't used: an unfinished one of a save that is there goes. A whole one is somebody's world, whatever else is
## there, and goes to the backups; so does nothing that may be the last of a world.
static func _clear_part(from: String, entry: Dictionary, part := "") -> void:
	if part == "":
		part = _part(str(entry["to"]))
	if _same_contents(part, from):
		DirAccess.remove_absolute(part)  # (nothing of its own is in it)
		return
	if Files.problem(part) != "":
		if FileAccess.file_exists(from) and Files.problem(from) == "":
			DirAccess.remove_absolute(part)
		return
	DirAccess.make_dir_recursive_absolute(Files.backups_dir())
	var name := "%s %s" % [Files.world_name(str(entry["to"])), Files.stamp_now()]
	for i in 50:
		var into := Files.backups_dir().path_join(name + ("" if i == 0 else " (%d)" % (i + 1)) + ".zip")
		var said: String = Files.SafeFile.place(part, into)
		if said == "drive":
			said = "there" if Files.taken(into) else Files.copy(part, into)
			if said == "":
				DirAccess.remove_absolute(part)  # (copied, read again and the same)
		if said == "":
			print("combine: %s put into the backups as %s" % [part, into.get_file()])
			return
		if said != "there" and not FileAccess.file_exists(into):
			print("combine: %s stays: %s" % [part, said])
			return


## The original of a save that was copied, renamed into OLD_FOLDER beside it, never deleted. "" once it is there (entry "kept"),
## CHANGED when something saved it meanwhile (it is where it was), or why it couldn't be put there.
static func _put_by(entry: Dictionary, t: Dictionary) -> String:
	var from := str(entry["from"])
	if one_file(from, str(entry["to"])):
		return "both names are one file"
	var not_now := _not_as_it_was(from, t, str(entry["is"]))
	if not_now != "":
		return not_now
	var root := Paths.saves_dir()
	if not Files.inside(from, root):
		root = from.get_base_dir()
	var below := from.get_base_dir().replace("\\", "/").trim_prefix(root.replace("\\", "/")).trim_prefix("/")
	var dir := root.path_join(OLD_FOLDER).path_join(below).simplify_path()
	DirAccess.make_dir_recursive_absolute(dir)
	for i in 1000:
		var into := dir.path_join(Files.world_name(from) + ("" if i == 0 else " (%d)" % (i + 1)) + ".zip")
		var said: String = Files.SafeFile.place(from, into)
		if said == "there":
			continue
		if said != "":
			return _said(said)
		if _not_as_it_was(into, t, str(entry["is"])) == CHANGED and Files.SafeFile.place(into, from) == "":
			return CHANGED  # (saved in the moment between: it is no old file)
		entry["kept"] = into
		step.call("kept")
		return ""
	return "no name is free in %s" % native(dir)


static func _same_contents(a: String, b: String) -> bool:
	if not FileAccess.file_exists(a) or not FileAccess.file_exists(b) or FileAccess.get_size(a) != FileAccess.get_size(b) or one_file(a, b):
		return false
	var sum := FileAccess.get_sha256(a)
	return sum != "" and sum == FileAccess.get_sha256(b)


# --- what belongs to a save ------------------------------------------------------------------

## What Zenith remembers of the save goes with it: its tick, its first backup, its other backups, what was kept of it, its autosaves,
## the mods chosen for its next start, and that it was played last. False when a note couldn't be read or written now.
## When that was only possible later, another world can have the old name by then: what is that one's stays with it.
static func _follow(entry: Dictionary) -> bool:
	var from := str(entry["from"])
	var to := str(entry["to"])
	var mark := str(entry.get("mark", ""))
	var before := float(entry.get("at", INF)) + 1.0
	var ok := _change(Files.choices_path(), func(file: Dictionary) -> bool: return _follow_choices(file, entry), true)
	ok = _change(Files.backups_dir().path_join(Files.BACKUPS_FILE), func(file: Dictionary) -> bool:
		var changed := false
		var made: Dictionary = file["made"] if file.get("made") is Dictionary else {}
		for name: String in made:
			if made[name] is Dictionary and str(made[name].get("world", "")) in [Files.world_key(from, mark), Files.world_key(str(entry.get("known_as", from)), mark)]:
				made[name]["world"] = Files.world_key(to, mark)
				changed = true
		return changed) and ok
	var data := Paths.server_data_dir()
	var kept := Files.kept_dir(data)
	for name in DirAccess.get_files_at(kept) if DirAccess.dir_exists_absolute(kept) else PackedStringArray():
		if name.get_extension().to_lower() == "json":
			ok = _change(kept.path_join(name), func(note: Dictionary) -> bool:
				if not Files.same_path(str(note.get("path", "")), from) or Files.other_world(kept.path_join(name.get_basename() + ".zip"), mark):
					return false
				note["path"] = to
				return true) and ok
	ok = _change(Saves._origins_path(data), func(file: Dictionary) -> bool: return Saves.move_origins(file, from, to, before)) and ok
	if mark != "":
		ok = _change(WorldMods.file_of(mark), func(note: Dictionary) -> bool:
			var change: Variant = note.get("change")
			var changed := false
			for s: Variant in change["saves"] if change is Dictionary and change.get("saves") is Array else []:
				if s is Dictionary and Files.same_path(str(s.get("path", "")), from):
					s["path"] = to
					changed = true
			return changed) and ok
	return ok


static func _follow_choices(file: Dictionary, entry: Dictionary) -> bool:
	var from := str(entry["from"])
	var to := str(entry["to"])
	var mark := str(entry.get("mark", ""))
	var worlds: Dictionary = file["worlds"] if file.get("worlds") is Dictionary else {}
	var changed := false
	var out_of := Paths.saves_dir()
	for was: String in [from, str(entry.get("known_as", ""))]:
		var key := Files.world_key(was, mark)
		if was == "" or not worlds.get(key) is Dictionary:
			continue
		var its: Dictionary = worlds[key]
		worlds.erase(key)
		for other: String in worlds.keys():  # (of another world that had the new name once)
			if worlds[other] is Dictionary and Files.same_path(str(worlds[other].get("path", "")), to):
				worlds.erase(other)
		its.merge({"path": to.replace("\\", "/"), "name": Files.world_name(to), "mark": mark}, true)
		worlds[Files.world_key(to, mark)] = its
		changed = true
		break
	# From Zenith's own folder: Zenith's, also when nothing was known of it (an older Zenith's world; world_save.gd _zeniths).
	var its_key := Files.world_key(to, mark)
	if Files.inside(from, out_of) and not (worlds.get(its_key) is Dictionary and bool(worlds[its_key].get("own", false))):
		var now: Dictionary = worlds[its_key] if worlds.get(its_key) is Dictionary else {"path": to.replace("\\", "/"), "name": Files.world_name(to), "mark": mark}
		now["own"] = true
		if mark == "":
			now["own_is"] = str(entry.get("is", ""))  # (known by what is in it, save_files.gd _remembered)
		worlds[its_key] = now
		file["worlds"] = worlds
		if not file.has("about"):
			file["about"] = Files.CHOICES_ABOUT
		changed = true
	if Files.same_path(str(file.get("last", "")), from) and not Files.other_world(from, mark):
		if not file.has("last_at"):  # (this very file's time was when; the launcher takes it for that)
			file["last_at"] = FileAccess.get_modified_time(Files.choices_path())
		file["last"] = to
		changed = true
	return changed


## Reads one of Zenith's own notes, has `edit` change it (true when it did) and writes it. A file that another program holds is waited
## for and never taken for an empty one; false when it can't be read or written all the same. `make`: also when there is none yet.
static func _change(path: String, edit: Callable, make := false) -> bool:
	if not FileAccess.file_exists(path) and not FileAccess.file_exists(path + Files.OLD):
		var fresh := {}
		return not make or not bool(edit.call(fresh)) or _write_soon(path, fresh)
	var got := _read_soon(path, WAIT_MSEC)
	if got["why"] != "":
		print("combine: %s: %s" % [path, got["why"]])
		return false
	if (got["data"] as Dictionary).is_empty() or not bool(edit.call(got["data"])):
		return true
	return _write_soon(path, got["data"])


static func _read_soon(path: String, wait_msec: int) -> Dictionary:
	return Files.SafeFile.read_note(path, wait_msec)


static func _write_soon(path: String, data: Dictionary) -> bool:
	var until := Time.get_ticks_msec() + WAIT_MSEC
	while not Files._write(path, data):
		if Time.get_ticks_msec() > until:
			return false
		OS.delay_msec(50)
	return true


# --- after a crash ---------------------------------------------------------------------------

## After a crash while saves were moved: the one on its way is ended, or stays as it was. Nothing else goes on by itself. What the player
## has to know: {"left": [[name, why]], "gone": [[name, where it was, where it was to be]]}.
static func resume() -> Dictionary:
	var out := {"left": [], "gone": []}
	var ended := FileAccess.file_exists(marker_path())
	var until := Time.get_ticks_msec() + JUST_ENDED_MSEC
	while ended and moving() and Time.get_ticks_msec() < until:
		OS.delay_msec(100)  # (started again at once after a crash: the system still lists the one that ended)
		ended = FileAccess.file_exists(marker_path())
	if not unfinished() or _claim() != "":
		return out
	var moves: Array = load_list()["moves"]  # (none when it can't be read now: the next start does it)
	out = _end_last(moves)
	if ended:  # (and what finish() would have done)
		var done := moves.filter(func(m: Dictionary) -> bool: return str(m.get("state", "")) == "done").map(func(m: Dictionary) -> String: return str(m["from"]))
		if not done.is_empty():
			_put_note(Paths.saves_dir())
		_empty_folders(done)
		_clear_tries(target())
	_release()
	return out


## Whether the last move came to no end, or its new name never got to the disk. Not for a save that is nowhere now, on a drive that isn't
## plugged in say: there is nothing to end at each start.
static func unfinished() -> bool:
	if system() == null:
		return false
	if FileAccess.file_exists(marker_path()):
		return not moving()
	return (load_list(200)["moves"] as Array).any(_wants_end)


static func _wants_end(m: Dictionary) -> bool:
	if str(m.get("state", "")) == "moving":
		return _places(m).any(func(p: String) -> bool: return p != "" and FileAccess.file_exists(p)) or _is_gone(m)
	return str(m.get("state", "")) == "done" and _went_back(m)


static func _places(m: Dictionary) -> Array:
	return [str(m["from"]), str(m["to"]), _part(str(m["to"])), str(m.get("kept", "")), _kept_guess(m)]


## Where the original of a copied save is when the list couldn't be told so any more.
static func _kept_guess(m: Dictionary) -> String:
	var from := str(m["from"])
	var root := Paths.saves_dir()
	if not Files.inside(from, root):
		root = from.get_base_dir()
	var guess := root.path_join(OLD_FOLDER).path_join(from.replace("\\", "/").trim_prefix(root.replace("\\", "/")).trim_prefix("/"))
	return guess if FileAccess.file_exists(guess) and _is_whole(guess, m, true) else ""


## Whether none of a save's places has it, though both folders can be looked into. (Another world can have one of the names by now.)
static func _is_gone(m: Dictionary) -> bool:
	return DirAccess.dir_exists_absolute(str(m["from"]).get_base_dir()) and DirAccess.dir_exists_absolute(str(m["to"]).get_base_dir()) \
		and not _places(m).any(func(p: String) -> bool: return p != "" and FileAccess.file_exists(p) and not Files.other_world(p, str(m.get("mark", ""))))


static func _end_last(moves: Array) -> Dictionary:
	var out := {"left": [], "gone": []}
	for m: Dictionary in moves.duplicate():
		var state := str(m.get("state", ""))
		var name := Files.world_name(str(m["from"]))
		if state == "done" and _went_back(m):
			_follow({"from": m["to"], "to": m["from"], "mark": m.get("mark", "")})
			m["state"] = "back"
			_note(m, moves)
			continue
		if state != "moving":
			continue
		if _is_gone(m):
			m["state"] = "gone"
			_note(m, moves)
			out["gone"].append([name, str(m["from"]), str(m["to"])])
			continue
		var stays := []
		var now := _where(m, stays)
		print("combine: %s was on its way to %s when Zenith ended: %s" % [m["from"], m["to"], "it is there" if now == "to" else "it stays" if now == "from" else "it can't be told now which it is"])
		if now == "to":
			_end(m, moves)
		elif now == "from":
			m["state"] = "left"
			_note(m, moves)
			if not stays.is_empty():
				out["left"].append([name, stays[0]])
		elif _places(m).any(func(p: String) -> bool: return p != "" and FileAccess.file_exists(p)):
			out["left"].append([name, "it can't be read now. Zenith looks again at its next start"])
	return out


## Whether both names lead to one file. (By links and by the system's number for it; two unreadable ones aren't.)
static func one_file(a: String, b: String) -> bool:
	var id := str(system().call("file_id", a)) if system() != null else ""
	return Files.same_path(a, b) or (id != "" and id == str(system().call("file_id", b)))


## Where the save of an entry is that says "moving": "to" (what else is of it is put right), "from" (`stays`: why, when there is
## something the player should know), or "" when it can't be told now.
static func _where(m: Dictionary, stays: Array) -> String:
	var from := str(m["from"])
	var to := str(m["to"])
	var part := _part(to)
	var was := {"path": from, "size": m.get("size", -1), "modified": FileAccess.get_modified_time(from)}
	if FileAccess.file_exists(from) and FileAccess.file_exists(to) and one_file(from, to):
		_drop_second_name(from, to)
		return "to"  # (the old folder is a link to the new one by now, or see there)
	if not FileAccess.file_exists(to) and FileAccess.file_exists(part) and _is_whole(part, m, true) and (not FileAccess.file_exists(from) or _same_contents(part, from)):
		if FileAccess.file_exists(from):
			system().call("file_times", from, part)  # (else it would be the newest world, and Continue's)
		Files.SafeFile.place(part, to)  # (only its name was missing)
	if FileAccess.file_exists(from) and Files.other_world(from, str(m.get("mark", ""))):
		# An older Zenith has made a new world under the old name since. It stays, and this one is where it was going, or beside it.
		if _is_whole(to, m, false):
			if _kept_guess(m) != "":
				m["kept"] = _kept_guess(m)
			return "to"
		for it: String in [part, str(m.get("kept", "")), _kept_guess(m)]:
			if it != "" and FileAccess.file_exists(it) and _is_whole(it, m, true):
				var put := Files._move_free(it, to.get_base_dir(), Files.world_name(to))
				if put["why"] == "":
					m["to"] = put["path"]
					m.erase("kept")
					return "to"
		return ""
	if not FileAccess.file_exists(from):
		# The world, not the file: it may have been played in Factorio by now.
		if _is_whole(to, m, false):
			if _kept_guess(m) != "":
				m["kept"] = _kept_guess(m)
			return "to"
		# Not there. What else there is of it goes where it is seen again.
		if FileAccess.file_exists(part) and _is_whole(part, m, true):
			var free := Files.free_path(to.get_base_dir(), Files.world_name(to))  # (another world has the name by now)
			if Files.SafeFile.place(part, free) == "":
				m["to"] = free
				return "to"
		for kept: String in [str(m.get("kept", "")), _kept_guess(m)]:
			if kept != "" and FileAccess.file_exists(kept) and Files.SafeFile.place(kept, from) == "":
				m.erase("kept")
				return "from"
		return ""
	if FileAccess.file_exists(part):
		_clear_part(from, m)
	if not FileAccess.file_exists(to):
		return "from"
	if FileAccess.get_sha256(from) == "" or FileAccess.get_sha256(to) == "":
		return ""  # (another program has one of them open)
	if not _same_contents(from, to):
		stays.append("there are two of it now, and Zenith can't tell which you want: %s and %s" % [native(from), native(to)])  # (one was played on)
		return "from"
	var why := _put_by(m, was)
	return "from" if why == CHANGED else "" if why == OPEN else "to"


## Where the system knows no rename that replaces nothing, file_move gives the file a second name and then takes the first away. Ended
## in between, one file has both, and would stand in the list twice. The old name goes only once it is seen that the new one stays
## without it: two ways to one folder (a link, a drive mounted twice) look the same until then.
static func _drop_second_name(from: String, to: String) -> void:
	var aside := from + Files.OLD
	if one_file(from.get_base_dir(), to.get_base_dir()) or FileAccess.file_exists(aside) or Files.SafeFile.place(from, aside) != "":
		return
	if FileAccess.file_exists(to) and one_file(aside, to):
		DirAccess.remove_absolute(aside)
	else:
		Files.SafeFile.place(aside, from)


## Whether `path` is the save of this entry: that very state of it (`exactly`), or its world.
static func _is_whole(path: String, m: Dictionary, exactly: bool) -> bool:
	if path == "" or not FileAccess.file_exists(path) or Files.problem(path) != "":
		return false
	var same := FileAccess.get_size(path) == int(m.get("size", -1)) and Files.fingerprint(path) == str(m.get("is", ""))
	return same or (not exactly and Files.world_mark(path) == str(m.get("mark", "")))  # (both "": an old save, known by its place only)


## A save that was moved and is back as it was: by hand, or because the power went before the disk had its new name.
static func _went_back(m: Dictionary) -> bool:
	var from := str(m["from"])
	var to := str(m["to"])
	return not FileAccess.file_exists(to) and DirAccess.dir_exists_absolute(to.get_base_dir()) and FileAccess.file_exists(from) and _is_whole(from, m, true)


# --- the list --------------------------------------------------------------------------------

## `dir`, or the nearest folder above it that is there.
static func _there(dir: String) -> String:
	while not DirAccess.dir_exists_absolute(dir) and dir.get_base_dir() != dir:
		dir = dir.get_base_dir()
	return dir


static func list_path() -> String:
	return Paths.user_data_dir.path_join(LIST_FILE)


## What was moved: {"why": "" or why nobody can tell now, "moves"}. A list that is there and that another program holds is waited for,
## and never taken for an empty one: written anew, it would forget where the other worlds were.
static func load_list(wait_msec := WAIT_MSEC) -> Dictionary:
	var out := {"why": "", "moves": []}
	var got := _read_soon(list_path(), wait_msec)
	if got["why"] != "":
		out["why"] = "The list of moved worlds can't be read now (%s): %s." % [native(list_path()), got["why"]]
	elif got["data"].has("moves") and not got["data"]["moves"] is Array:
		out["why"] = "The list of moved worlds can't be understood (%s)." % native(list_path())
	elif got["data"].has("moves"):
		out["moves"] = (got["data"]["moves"] as Array).filter(func(m: Variant) -> bool: return m is Dictionary and m.has("from") and m.has("to"))
	return out


## Writes this entry into the list, over the last ones for the same place. `moves`: the list as it was read; it stays in memory while
## saves are moved, so nothing that looks at the file meanwhile can cost an entry.
static func _note(entry: Dictionary, moves: Array) -> bool:
	for i in range(moves.size() - 1, -1, -1):
		var m: Dictionary = moves[i]
		if is_same(m, entry) or (str(m["from"]) == str(entry["from"]) and (str(m["to"]) == str(entry["to"]) or str(m.get("state", "")) in ["left", "back", "gone"])):
			moves.remove_at(i)
	moves.append(entry)
	return _write_soon(list_path(), {"about": "Worlds Zenith moved from its own folder into Factorio's. state: done, left (it stayed), moving (on its way), back (it is in the old folder again), gone (nowhere to be found). kept: the original of one that was copied to another drive.",
		"folder": target(), "moves": moves})


static func native(path: String) -> String:
	return path.replace("/", "\\") if OS.get_name() == "Windows" else path


static func size_text(bytes: int) -> String:
	return "%.1f GB" % (bytes / 1073741824.0) if bytes >= 1073741824 else "%d MB" % maxi(1, roundi(bytes / 1048576.0))
