extends RefCounted
## The mods of one world, as the player chose them in the launcher (docs/SAVES-IN-PLACE.md "The mods of a world"):
## `world-mods/<id>.json` in the user folder, `id` the checksum of the save's level-init.dat (save_files.gd world_mark), which stays
## the same when the mods change.
##
##   {"format": 1, "id": ..., "own": true, "change": {"saves": [{"path", "size", "modified"}], "mods": {name: on}}}
##
## - `own`: the world runs with its own mods. What is turned on in the Mods window (mod_choices.gd) isn't added to it.
## - `change`: at the next start of that very save these mods are turned on or off (`saves`: it, and the copy of it a player who
##   plays copies has). Once Zenith has saved, the save itself has them; any other save of the world, and one that something else
##   has written since, is left as it is.
##
## server_launcher.gd _sync_mods reads it, so a world started from this menu runs as one started from the launcher. The launcher
## writes it while no Zenith runs; Zenith writes only `own`, for a world it makes from the launcher's --new-world-file=.

const Files := preload("res://scripts/menu/save_files.gd")
const ModChoices := preload("res://scripts/menu/mod_choices.gd")
const Paths := preload("res://scripts/menu/paths.gd")
const SafeFile := preload("res://scripts/util/safe_file.gd")
const Switches := preload("res://scripts/switches.gd")

const FORMAT := 1
const FOLDER := "world-mods"
const NOTHING := {"own": false, "change": {}}


static func on() -> bool:
	return Switches.value("--world-mods", "on") != "off"


static func file_of(id: String) -> String:
	return Paths.user_data_dir.path_join(FOLDER).path_join(id + ".json")


static func _read(id: String) -> Dictionary:
	if id == "" or not FileAccess.file_exists(file_of(id)):
		return {}
	var json := JSON.new()  # (parse_string prints an error for a broken file)
	if json.parse(FileAccess.get_file_as_string(file_of(id))) != OK or not json.data is Dictionary:
		return {}
	var note: Dictionary = json.data
	return note if note.get("format") is float and int(note["format"]) == FORMAT else {}


## What holds for the save `path`, asked before Zenith copies it: {"own", "change": {name: on}}.
static func of(path: String) -> Dictionary:
	if not on() or not DirAccess.dir_exists_absolute(Paths.user_data_dir.path_join(FOLDER)):
		return NOTHING
	var note := _read(Files.world_mark(path))
	var out := {"own": note.get("own") is bool and bool(note["own"]), "change": {}}
	var change: Variant = note.get("change")
	if not change is Dictionary or not change.get("mods") is Dictionary or not change.get("saves") is Array \
			or not (change["saves"] as Array).any(func(s: Variant) -> bool: return s is Dictionary and _is_it(s, path)):
		return out
	for name: Variant in change["mods"]:
		if str(name) != "base" and str(name) != ModChoices.BRIDGE and change["mods"][name] is bool:
			out["change"][str(name)] = change["mods"][name]
	return out


static func _is_it(save: Dictionary, path: String) -> bool:
	return Files.same_path(str(save.get("path", "")), path) and save.get("size") is float and int(save["size"]) == FileAccess.get_size(path) \
		and save.get("modified") is float and int(save["modified"]) == FileAccess.get_modified_time(path)


## What a player is told of a save whose world has its own mods, "" for any other. `exact`: played with Sync mods with save, which
## leaves a waiting change out.
static func note(path: String, exact := false) -> String:
	var it := of(path)
	var change: Dictionary = it["change"]
	if exact:
		return "" if change.is_empty() else "The change made in the launcher is left out then."
	if not bool(it["own"]) and change.is_empty():
		return ""
	var parts := PackedStringArray()
	for to: bool in [true, false]:
		var names := change.keys().filter(func(n: String) -> bool: return change[n] == to)
		if not names.is_empty():
			parts.append("turns %s %s" % ["on" if to else "off", ", ".join(names.slice(0, 6)) + (" and %d more" % (names.size() - 6) if names.size() > 6 else "")])
	return "This world has its own mods; change them in the launcher." + ("" if parts.is_empty() else " Loading it now %s." % " and ".join(parts))


## Turns mods of `list` (mod-list.json's "mods") on and off. One to be turned on that `there` hasn't is left out: the names of those.
static func apply(list: Array, change: Dictionary, there: Array) -> Array:
	var gone: Array = []
	var left := change.duplicate()
	for m: Variant in list:
		if not m is Dictionary or not left.has(str(m.get("name", ""))):
			continue
		var name := str(m["name"])
		if bool(left[name]) and not bool(m.get("enabled", true)):
			m.erase("version")  # the highest there is
		m["enabled"] = bool(left[name])
		if m["enabled"] and not there.has(name):
			m["enabled"] = false
			gone.append(name)
		left.erase(name)
	for name: String in left:
		if bool(left[name]) and there.has(name):
			list.append({"name": name, "enabled": true})
		elif bool(left[name]):
			gone.append(name)
	return gone


## A world made with a list of its own keeps to it. "" or why that couldn't be written.
static func keep_own(id: String) -> String:
	if id == "" or not on():
		return ""
	DirAccess.make_dir_recursive_absolute(file_of(id).get_base_dir())
	var there := SafeFile.read_note(file_of(id))
	if there["why"] != "":
		return "%s: %s" % [file_of(id), there["why"]]
	return SafeFile.write_text(file_of(id), JSON.stringify({"format": FORMAT, "id": id, "own": true}, "  "), "which mods a world has")


## What the launcher's New world page chose (--new-world-file=<json>, with --menu-new=): {"settings": {"gen", "map"} as map_gen.gd
## has them, "exchange": a map exchange string or "", "mods": name -> on, or null for the Mods window's}. {} without the option,
## {"problem"} when the file can't be read: then no world is made, rather than another one than was asked for.
static func new_world(path: String) -> Dictionary:
	if path == "":
		return {}
	var json := JSON.new()
	if not FileAccess.file_exists(path) or json.parse(FileAccess.get_file_as_string(path)) != OK or not json.data is Dictionary \
			or not json.data.get("settings") is Dictionary or not json.data["settings"].get("gen") is Dictionary or not json.data["settings"].get("map") is Dictionary:
		return {"problem": "The launcher's settings for the new world couldn't be read, so it wasn't made. Try again from the launcher."}
	return {"settings": json.data["settings"], "exchange": str(json.data.get("exchange", "")), "mods": json.data.get("mods") if json.data.get("mods") is Dictionary else null}
