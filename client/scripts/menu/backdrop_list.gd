extends RefCounted
## The player's saved menu backdrops: each "Use this view as the menu backdrop" (Esc menu) writes a new
## snapshot (backdrop_recorder.gd's file) into user://backdrops/, and the Menu backdrop window lists them.
## A file is named by when it was taken (backdrop-YYYYMMDD-HHMMSS.json.gz: nothing the player typed goes
## into a file name); the name shown (its save and the date and time, which the player can change) is
## in the snapshot itself and in backdrops.cfg beside the files, so the window lists them without
## reading each one (a file dropped into the folder by hand is read once and named from its own
## `name`, else its `save`). Settings interface/backdrop holds the id in use: "default" is Zenith's
## built-in backdrop; "snapshot" (before 0.2.2) the one file user://menu-backdrop.json.gz, which
## migrate() moves into the folder once.
##
## --menu-backdrop-save=overwrite: a new recording replaces the one in use instead of adding one (one
## file, overwritten, as before 0.2.2; with Default in use it still adds one).

const Settings := preload("res://scripts/menu/settings.gd")
const BackdropRecorder := preload("res://scripts/menu/backdrop_recorder.gd")
const SafeFile := preload("res://scripts/util/safe_file.gd")
const BackdropPrivate := preload("res://scripts/menu/backdrop_private.gd")
const Workers := preload("res://scripts/world/workers.gd")

const EXT := ".json.gz"
const INDEX := "backdrops.cfg"
const DEFAULT := "default"
## Zenith's own, in the game's data: id -> [its file, its name in the window]. The first is the default; the other was till 0.3.4.
const BUILT_IN := {
	DEFAULT: ["res://data/menu_world.json", "Default: Zenith's own space platform"],
	"default-aquilo": ["res://data/menu_world_aquilo.json", "The platform over Aquilo (the default before 0.3.4)"],
}
const OLD_SETTING := "snapshot"
const OLD_NAME := "Saved backdrop"
const NAME_MAX := 80
## The index's own section (a space: never an id).
const MIGRATED := "old file"

## The folder (the tests use their own).
static var dir := "user://backdrops"
## The one file before 0.2.2, moved into the folder by migrate() (the tests use their own).
static var old_path := BackdropRecorder.PATH
## --menu-backdrop-save=overwrite (see above).
static var overwrite := Settings.arg_value("--menu-backdrop-save=") == "overwrite"
## How Open folder opens it (the tests put a stand-in here).
static var shell_open := Callable(OS, "shell_open")


## An id is a file's name without EXT: letters, digits, - and _ only (nothing else reaches a path).
static func valid_id(id: String) -> bool:
	if id == "" or BUILT_IN.has(id) or id == OLD_SETTING:
		return false
	for c in id:
		if not (c == "-" or c == "_" or (c >= "0" and c <= "9") or (c >= "a" and c <= "z") or (c >= "A" and c <= "Z")):
			return false
	return true


static func path_of(id: String) -> String:
	return dir.path_join(id + EXT) if valid_id(id) else ""


## The setting's choice: "default", "snapshot" (the old file, not moved yet) or an id.
static func in_use() -> String:
	var v := str(Settings.get_value("interface", "backdrop"))
	return DEFAULT if v == "" else v


static func use(id: String) -> void:
	Settings.set_value("interface", "backdrop", id if BUILT_IN.has(id) or valid_id(id) else DEFAULT)


## A new id from the time (local), with -2, -3... when one of that second is there already.
static func new_id(unix := -1) -> String:
	var t := unix if unix >= 0 else int(Time.get_unix_time_from_system())
	var d := Time.get_datetime_dict_from_unix_time(t + _bias_seconds())
	var base := "backdrop-%04d%02d%02d-%02d%02d%02d" % [d["year"], d["month"], d["day"], d["hour"], d["minute"], d["second"]]
	var id := base
	var n := 1
	while FileAccess.file_exists(path_of(id)):
		n += 1
		id = "%s-%d" % [base, n]
	return id


## What a recording says about the game it came from: the save's name. A joined game is known by its server's
## address only, and that isn't kept: whoever gets the file could read it.
static func game_name(game: String) -> String:
	var port_at := game.rfind(":")
	var address := port_at > 0 and not game.contains(" ") and game.substr(port_at + 1).is_valid_int()
	return "Multiplayer" if address else game


## The name a new recording gets: the save it came from and when (local time).
static func default_name(save: String, unix: int) -> String:
	var when := Time.get_datetime_string_from_unix_time(unix + _bias_seconds(), true).substr(0, 16) if unix > 0 else ""
	var s := game_name(save.strip_edges())
	if s == "":
		return OLD_NAME + (", " + when if when != "" else "")
	return s + (", " + when if when != "" else "")


static func _bias_seconds() -> int:
	return int(Time.get_time_zone_from_system().get("bias", 0)) * 60


## The index, read line by line with its values as JSON: a backdrop's name (a quoted text) and when it was
## taken (a whole number), and the old file's stamp, all that _save_index ever writes. It lies in the folder
## recordings from anywhere are put in, so anything else in it is passed over.
static func _index() -> ConfigFile:
	var cfg := ConfigFile.new()
	var file := dir.path_join(INDEX)
	var section := ""
	# (Any text will do here: each line is looked at by itself.)
	for line in SafeFile.read(file, func(text: String) -> bool: return text.strip_edges() != "", "the list of your backdrops", true).split("\n"):
		line = line.strip_edges()
		if line.begins_with("[") and line.ends_with("]"):
			section = line.substr(1, line.length() - 2)
			continue
		var at := line.find("=")
		var json := JSON.new()
		if at < 1 or not (section == MIGRATED or valid_id(section)) or json.parse(line.substr(at + 1)) != OK:
			continue
		var key := line.left(at).strip_edges()
		if json.data is String and key == ("stamp" if section == MIGRATED else "name"):
			cfg.set_value(section, key, json.data)
		elif json.data is float and key == "taken" and section != MIGRATED:
			cfg.set_value(section, key, int(json.data))
	return cfg


static func _save_index(cfg: ConfigFile) -> void:
	DirAccess.make_dir_recursive_absolute(dir)
	SafeFile.write_cfg(dir.path_join(INDEX), cfg, "the list of your backdrops")


## A finished recording into the list (its file is at path_of(id) already).
static func add(id: String, name: String, unix: int) -> void:
	if not valid_id(id):
		return
	var cfg := _index()
	cfg.set_value(id, "name", _clean_name(name, OLD_NAME))
	cfg.set_value(id, "taken", unix)
	_save_index(cfg)


static func _clean_name(name: String, fallback: String) -> String:
	var s := name.strip_edges().replace("\n", " ").replace("\r", " ").left(NAME_MAX)
	return s if s != "" else fallback


## The saved backdrops, newest first: [{"id", "name", "path", "taken"}]. Files the index doesn't know
## yet are read once for their names; names of files gone are dropped from it.
static func entries() -> Array:
	migrate()
	var cfg := _index()
	var changed := false
	var out: Array = []
	var seen := {}
	var d := DirAccess.open(dir)
	if d != null:
		for f in d.get_files():
			if not f.ends_with(EXT):
				continue
			var id := f.trim_suffix(EXT)
			if not valid_id(id):
				continue
			seen[id] = true
			if not cfg.has_section(id):
				var snap := BackdropRecorder.head(path_of(id))
				var taken := int(snap["taken"])
				var name := str(snap["name"])
				if name == "":
					name = default_name(str(snap["save"]), taken) if str(snap["save"]) != "" else OLD_NAME
				cfg.set_value(id, "name", _clean_name(name, OLD_NAME))
				cfg.set_value(id, "taken", taken if taken > 0 else int(FileAccess.get_modified_time(path_of(id))))
				changed = true
			out.append({"id": id, "name": str(cfg.get_value(id, "name", OLD_NAME)), "path": path_of(id), "taken": int(cfg.get_value(id, "taken", 0))})
	for id in cfg.get_sections():
		if valid_id(id) and not seen.has(id):
			cfg.erase_section(id)
			changed = true
	if changed:
		_save_index(cfg)
	out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return int(a["taken"]) > int(b["taken"]) or (int(a["taken"]) == int(b["taken"]) and str(a["id"]) > str(b["id"])))
	return out


static func name_of(id: String) -> String:
	for e: Dictionary in entries():
		if e["id"] == id:
			return str(e["name"])
	return ""


## A new name (empty: kept as it was). Only the index changes: the snapshot keeps the name it was
## recorded with, which is used only if the index is lost.
static func rename(id: String, name: String) -> bool:
	if not valid_id(id) or not FileAccess.file_exists(path_of(id)):
		return false
	var cfg := _index()
	cfg.set_value(id, "name", _clean_name(name, str(cfg.get_value(id, "name", OLD_NAME))))
	_save_index(cfg)
	return true


## Deletes the file (for good) and its name; the one in use goes back to Default.
static func delete(id: String) -> bool:
	if not valid_id(id):
		return false
	var path := path_of(id)
	BackdropRecorder.forget(path)
	if FileAccess.file_exists(path) and DirAccess.remove_absolute(path) != OK:
		return false
	var cfg := _index()
	if cfg.has_section(id):
		cfg.erase_section(id)
		_save_index(cfg)
	if in_use() == id:
		use(DEFAULT)
	return true


## Opens the folder in the file manager (made first, so there is one to open).
static func open_folder() -> void:
	DirAccess.make_dir_recursive_absolute(dir)
	shell_open.call(ProjectSettings.globalize_path(dir))
	# (The folder is where a file is taken from to be shared: those of an older Zenith are cleaned now.)
	if BackdropPrivate.on and (_cleaning < 0 or WorkerThreadPool.is_task_completed(_cleaning)):
		wait_cleaned()
		_cleaning = Workers.add(clean.bind(dir), false, "backdrop cleaning")


static var _cleaning := -1  # open_folder()'s WorkerThreadPool task


## Till the cleaning is over (open_folder() before the next one; the tests).
static func wait_cleaned() -> void:
	if _cleaning >= 0:
		WorkerThreadPool.wait_for_task_completion(_cleaning)
		_cleaning = -1


## Every backdrop in `folder` not yet cut to its picture (backdrop_private.gd) written anew; one that can't be read is
## left as it is.
static func clean(folder: String) -> void:
	for file: String in DirAccess.get_files_at(folder):
		if not file.ends_with(EXT):
			continue
		var at := folder.path_join(file)
		var snap := BackdropRecorder.read(at)
		if snap.is_empty() or snap.has(BackdropPrivate.MARK):
			continue
		var cut := BackdropPrivate.cut(snap)
		if cut.has(BackdropPrivate.MARK) and FileAccess.file_exists(at):  # (deleted meanwhile: stays deleted)
			BackdropRecorder.write(at, cut)


## The one file before 0.2.2 (old_path) moved into the folder, once: named from its `save` (with when it
## was taken), "Saved backdrop" without one; in use if it was ("snapshot"). Moved, so it is gone after;
## when it could only be copied (the old file held open), its time and size are noted and that file
## isn't copied again. Returns the new id, or "".
static func migrate() -> String:
	if not FileAccess.file_exists(old_path):
		return ""
	var mtime := int(FileAccess.get_modified_time(old_path))
	var cfg := _index()
	if str(cfg.get_value(MIGRATED, "stamp", "")) == _stamp(old_path):
		return ""
	var snap := BackdropRecorder.head(old_path)
	var taken := int(snap["taken"])
	var id := new_id(taken if taken > 0 else mtime)
	DirAccess.make_dir_recursive_absolute(dir)
	var path := path_of(id)
	if DirAccess.rename_absolute(old_path, path) != OK:
		if SafeFile.copy(old_path, path, false, "your backdrop from the older Zenith") != "":
			return ""
		DirAccess.remove_absolute(old_path)
	var save := str(snap["save"])
	cfg.set_value(id, "name", _clean_name(default_name(save, taken) if save != "" else "", OLD_NAME))
	cfg.set_value(id, "taken", taken if taken > 0 else mtime)
	if FileAccess.file_exists(old_path):
		cfg.set_value(MIGRATED, "stamp", _stamp(old_path))
	elif cfg.has_section(MIGRATED):
		cfg.erase_section(MIGRATED)
	_save_index(cfg)
	if in_use() == OLD_SETTING:
		use(id)
	print("backdrop: the old snapshot moved into %s as %s" % [dir, id])
	return id


## A file's time and size, which say it is the same file as before.
static func _stamp(path: String) -> String:
	var f := FileAccess.open(path, FileAccess.READ)
	return "%d:%d" % [FileAccess.get_modified_time(path), f.get_length() if f != null else -1]
