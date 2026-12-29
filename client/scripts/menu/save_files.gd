extends RefCounted
## The files behind playing a world in place (docs/SAVES-IN-PLACE.md): the copy Zenith plays, writing it back
## over the player's save, the backups, and what was ticked for each world. No windows here (world_save.gd);
## nothing waits, so the slow ones run in a worker thread.
##
## The rules, all for the player's own save:
## - It is only read, until write_over(): never played, never touched by an autosave or a crash.
## - write_over() puts the new file beside it under a name Factorio doesn't list, on the disk and compared,
##   and only then swaps the names in one step. Anything wrong before that leaves the save as it was.
## - A save that isn't as Zenith last saw it (played in Factorio meanwhile) isn't written over unasked.

const Paths := preload("res://scripts/menu/paths.gd")
const Saves := preload("res://scripts/menu/saves.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const Switches := preload("res://scripts/switches.gd")
const SafeFile := preload("res://scripts/util/safe_file.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const NATIVE_CLASS := &"MenuCoreNative"

## The new file beside the save while it is written, and the old one for the moment the native library is
## missing and two renames do the swap. Neither ends in .zip, so Factorio's list and Steam leave them alone.
const PART := ".zenith-part"
const OLD := ".zenith-old"
const PLAYING := "playing"
const KEPT := "kept"
const WORLD_FILE := "world.json"
const STARTING_FILE := "starting.lock"
const UNSAVED_FILE := "save-unsaved.json"
const BACKUPS := "save-backups"
const CHOICES_FILE := "save-choices.json"
## How many backups Zenith keeps of each world, beside the first one, from before it wrote to that save; older ones go to the
## recycle bin when a new one is made and the save has been written. Only those BACKUPS_FILE says Zenith made, and that are still as it made them.
const KEEP_BACKUPS := 10
## And how many states of one world that never got into its save (kept_dir), the newest ones.
const KEEP_KEPT := 10
const BACKUPS_FILE := "zenith-backups.json"
static var _trash := func(path: String) -> bool: return Saves.delete(path)  # (a test's own instead)
const FIRST_PLAYER := "res://data/first_player.lua"
const FIRST_PLAYER_BEGIN := "-- zenith:begin"
const FIRST_PLAYER_END := "-- zenith:end"
const FREEPLAY := "__base__/script/freeplay/control.lua"

static var _nat: RefCounted = null


static func _native() -> RefCounted:
	if _nat == null:
		NativeLibrary.ensure()
		if ClassDB.class_exists(NATIVE_CLASS):
			var nat: RefCounted = ClassDB.instantiate(NATIVE_CLASS)
			if nat.has_method("file_replace"):  # (an older library has the class without it)
				_nat = nat
	return _nat


## Settings → Factorio → Worlds: played in place, or (as before) always as a copy. --save-mode= for one run; the save given with
## --play-in-place= (the launcher's) is never played otherwise.
static func in_place() -> bool:
	return Saves.in_place()


# --- names and places ------------------------------------------------------------------------

static func norm(path: String) -> String:
	return Saves.norm(path)


## The same file, also when one of them is written through a link or a junction.
static func same_path(a: String, b: String) -> bool:
	if a == "" or b == "":
		return false
	return norm(a) == norm(b) or (norm(a.get_file()) == norm(b.get_file()) and norm(real(a)) == norm(real(b)))


## Whether `path` is in `dir` or in a folder of it.
static func inside(path: String, dir: String) -> bool:
	return dir != "" and (norm(path).begins_with(norm(dir) + "/") or norm(real(path)).begins_with(norm(real(dir)) + "/"))


## `path` with every link and junction on its way followed; as it is where nothing is there.
static func real(path: String) -> String:
	var p := path.replace("\\", "/").simplify_path()
	var after := ""
	for i in 64:
		var dir := p.get_base_dir()
		if dir == p or dir == "":
			break
		var d := DirAccess.open(dir)
		var to := ""
		if d != null and (d.is_link(p) or (OS.get_name() == "Windows" and (d.file_exists(p) or d.dir_exists(p)))):  # (Windows names the whole way at once)
			to = link_target(d.read_link(p))
		if to != "":
			p = (to if to.is_absolute_path() else dir.path_join(to)).simplify_path()
			if OS.get_name() == "Windows":
				break
			continue
		after = p.get_file() if after == "" else p.get_file().path_join(after)
		p = dir
	return p if after == "" else p.path_join(after)


## What DirAccess.read_link says, as a path. (Of a network share it leaves "UNC\nas\folder", which would be taken for a folder beside
## the link.)
static func link_target(said: String) -> String:
	var to := said.replace("\\", "/")
	return "/" + to.substr(3) if OS.get_name() == "Windows" and to.begins_with("UNC/") else to


static func world_name(path: String) -> String:
	return path.get_file().get_basename()


## What was typed as a save's name, without what no file name can have.
static func file_name(typed: String) -> String:
	var out := ""
	for ch in typed.strip_edges().trim_suffix(".zip"):
		if ch.unicode_at(0) >= 32 and not ch in "/\\:*?\"<>|":
			out += ch
	return out.strip_edges().rstrip(". ").left(180)


## Where a world made in Zenith is kept: with Factorio's own saves, so it is there in Factorio too; without
## Factorio's folder (never started), Zenith's own. In the folder "Zenith" there once the player's worlds are (combine_saves.gd), or
## when there are none in Zenith's own.
static func new_world_path(name: String) -> String:
	var dir := Paths.factorio_saves_dir()
	if dir == "":
		return Paths.saves_dir().path_join(name + ".zip")
	var together := Saves.zenith_dir()
	if together != "" and (str(Settings.get_value("factorio", "saves_combined")) == "combined" or not Paths._has_zip(Paths.saves_dir())):
		dir = together
	return dir.path_join(name + ".zip")


## Whether a folder whose saves stand in the one list has a save of this name.
static func name_there(name: String) -> bool:
	return [Paths.saves_dir(), Paths.factorio_saves_dir(), Saves.zenith_dir()].any(func(dir: String) -> bool: return dir != "" and taken(dir.path_join(name + ".zip")))


## Whether a new world can't be written at `path`: a save is there, or was until a crash caught it between two names (OLD; mend).
static func taken(path: String) -> bool:
	return FileAccess.file_exists(path) or FileAccess.file_exists(path + OLD)


## Why no world can be called `name`, or "". (Factorio's own names; the launcher says no to these too.)
static func name_problem(name: String) -> String:
	if name == "":
		return "Give the save a name."
	if Saves.is_autosave_name(name):
		return Saves.CANT_SAVE_OVER_AUTOSAVES
	if Saves.half_written(name + ".zip"):
		return "Factorio uses names that end in .tmp or .bak while it saves. Choose another name."
	if RegEx.create_from_string("(?i)^(con|prn|aux|nul|com\\d|lpt\\d)(\\..*)?$").search(name) != null:
		return "Windows keeps that name for itself. Choose another name."
	return ""


## "name", "name (2)", ...: the first that nothing in `dir` has.
static func free_path(dir: String, name: String) -> String:
	var path := dir.path_join(name + ".zip")
	var n := 2
	while taken(path):
		path = dir.path_join("%s (%d).zip" % [name, n])
		n += 1
	return path


static func backups_dir() -> String:
	return Paths.user_data_dir.path_join(BACKUPS)


static func playing_dir(data_dir: String) -> String:
	return data_dir.path_join(PLAYING)


static func kept_dir(data_dir: String) -> String:
	return playing_dir(data_dir).path_join(KEPT)


## "2026-10-21 18-40", local time, as in the names of the launcher's backups.
static func stamp_now() -> String:
	var t := Time.get_datetime_dict_from_system()
	return "%04d-%02d-%02d %02d-%02d" % [t["year"], t["month"], t["day"], t["hour"], t["minute"]]


# --- looking into a save ---------------------------------------------------------------------

## What a zip holds, from the list at its end: {"why": what is wrong or "", "files": [{"name", "crc", "packed",
## "at"}], "list_at", "count"}. A file cut short has no such list.
static func contents(path: String) -> Dictionary:
	var out := {"why": "", "files": [], "list_at": 0, "list_size": 0}
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		out["why"] = "it can't be read (%s)" % error_string(FileAccess.get_open_error())
		return out
	var length := f.get_length()
	var tail := mini(length, 22 + 65535)
	f.seek(length - tail)
	var end := f.get_buffer(tail)
	var at := -1
	for i in range(end.size() - 22, -1, -1):
		if end[i] == 0x50 and end.decode_u32(i) == 0x06054b50 and i + 22 + end.decode_u16(i + 20) == end.size():
			at = i
			break
	if at < 0:
		out["why"] = "it isn't a whole zip file"
		return out
	var count := end.decode_u16(at + 10)
	var list_size := end.decode_u32(at + 12)
	var list_at := end.decode_u32(at + 16)
	if count == 0xffff or list_at == 0xffffffff:
		out["why"] = "it is a kind of zip Zenith can't check"
		return out
	if list_at + list_size > length:
		out["why"] = "it isn't a whole zip file"
		return out
	f.seek(list_at)
	var list := f.get_buffer(list_size)
	var p := 0
	var files: Array = []
	for i in count:
		if p + 46 > list.size() or list.decode_u32(p) != 0x02014b50:
			out["why"] = "its list of files is damaged"
			return out
		var name_size := list.decode_u16(p + 28)
		var size := 46 + name_size + list.decode_u16(p + 30) + list.decode_u16(p + 32)
		files.append({"name": list.slice(p + 46, p + 46 + name_size).get_string_from_utf8(), "crc": list.decode_u32(p + 16),
			"packed": list.decode_u32(p + 20), "at": list.decode_u32(p + 42), "list_from": p, "list_to": p + size})
		p += size
	out["files"] = files
	out["list_at"] = list_at
	out["list_size"] = list_size
	return out


## "" when `path` is a whole save with a map in it, else what is wrong.
static func problem(path: String) -> String:
	var zip := contents(path)
	if str(zip["why"]) != "":
		return str(zip["why"])
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return "it can't be read"
	var map := false
	var level := RegEx.create_from_string("^level\\.dat\\d*$")
	for e: Dictionary in zip["files"]:
		if int(e["at"]) + 30 + int(e["packed"]) > int(zip["list_at"]):
			return "a file in it is cut short"
		f.seek(int(e["at"]))
		if f.get_32() != 0x04034b50:
			return "a file in it is damaged"
		if level.search(str(e["name"]).get_file()) != null:
			map = true
	return "" if map else "there is no map in it"


## What tells a save's contents apart without reading all of it: the checksums in its list. "" when it has none.
static func fingerprint(path: String) -> String:
	return fingerprint_of(contents(path))


static func fingerprint_of(zip: Dictionary) -> String:
	if str(zip["why"]) != "":
		return ""
	var crcs := PackedStringArray()
	for e: Dictionary in zip["files"]:
		crcs.append("%s %x" % [e["name"], e["crc"]])
	return "\n".join(crcs).md5_text()


## What stays the same in every save of one world: the checksum of level-init.dat, "" in saves without one.
static func world_mark(path: String) -> String:
	return mark_of(contents(path))


static func mark_of(zip: Dictionary) -> String:
	for e: Dictionary in zip["files"]:
		if str(e["name"]).get_file() == "level-init.dat":
			return "%08x" % int(e["crc"])
	return ""


## The save as it is now, to see later whether something else has written it: {"size", "modified", "sum"}; {} when gone.
static func identity(path: String) -> Dictionary:
	if not FileAccess.file_exists(path):
		return {}
	return {"size": FileAccess.get_size(path), "modified": FileAccess.get_modified_time(path), "sum": FileAccess.get_sha256(path)}


## Whether `path` is still as `was` says; `closely` reads all of it even when size and time are the same.
static func still(path: String, was: Dictionary, closely := false) -> bool:
	if was.is_empty() or not FileAccess.file_exists(path):
		return false
	if was.has("size") and FileAccess.get_size(path) != int(was["size"]):
		return false
	if not closely and int(was.get("modified", 0)) == FileAccess.get_modified_time(path):
		return true
	return str(was.get("sum", "")) == FileAccess.get_sha256(path)


# --- copying, backing up, writing over -------------------------------------------------------

## Copies `from` to `to` through a part file beside it, compared with the original. "" or what went wrong; then `to` is as
## before. `over`: a file of Zenith's own may be there; else one that is there stays, and that is what went wrong.
static func copy(from: String, to: String, over := false) -> String:
	const THERE := "there is a file with this name already"
	if not over and FileAccess.file_exists(to):
		return THERE
	if over:
		mend(to, true)
	var why := _to_part(from, to)
	if why == "":
		why = swap(SafeFile.part_of(to), to) if over else SafeFile.place(SafeFile.part_of(to), to)
	if why == "there":
		why = THERE
	if why != "":
		DirAccess.remove_absolute(SafeFile.part_of(to))
	return why


## Copies `from` to the first free name in `dir` (free_path); another one when that is taken before the copy is done. {"why", "path"}.
static func copy_free(from: String, dir: String, name: String) -> Dictionary:
	return _to_free(dir, name, func(to: String) -> String: return copy(from, to))


## Moves it there.
static func _move_free(from: String, dir: String, name: String) -> Dictionary:
	return _to_free(dir, name, func(to: String) -> String:
		var why := SafeFile.place(from, to)
		if why == "drive":
			why = copy(from, to)
			if why == "" and DirAccess.remove_absolute(from) != OK:
				DirAccess.remove_absolute(to)
				why = "it can't be moved to another drive"
		return why)


static func _to_free(dir: String, name: String, put: Callable) -> Dictionary:
	DirAccess.make_dir_recursive_absolute(dir)
	var to := ""
	var why := ""
	for i in 50:
		to = free_path(dir, name)
		why = str(put.call(to))
		if why == "" or not taken(to):
			break
	return {"why": why, "path": to if why == "" else ""}


## A new world, made at `from`, gets its place `to` unless another has it by now. "" or why not; then it is still at `from`.
static func put_new(from: String, to: String) -> String:
	var why := "there" if taken(to) else SafeFile.place(from, to)
	if why == "drive":
		why = copy(from, to)
		if why == "":
			DirAccess.remove_absolute(from)
	return "there is a world with this name by now" if why != "" and taken(to) else why


static func _to_part(from: String, to: String) -> String:
	var dir := to.get_base_dir()
	if DirAccess.make_dir_recursive_absolute(dir) != OK and not DirAccess.dir_exists_absolute(dir):
		return "the folder %s can't be made" % dir
	var size := FileAccess.get_size(from)
	var left := space_left(dir)
	if left >= 0 and left < size + 16 * 1048576:
		return "the disk is full: %.0f MB more needed in %s" % [(size + 16 * 1048576 - left) / 1048576.0, dir]
	var part := SafeFile.part_of(to)
	var said := DirAccess.copy_absolute(from, part)
	if said != OK:
		return "the new file can't be written in %s (%s)" % [dir, error_string(said)]
	var nat := _native()
	if nat != null:
		var flushed := str(nat.call("file_flush", part))
		if flushed != "":
			return "the new file can't be written in %s (%s)" % [dir, flushed]
	# (Godot's copy says OK on a full disk too: only reading it again tells.)
	var sum := FileAccess.get_sha256(from)
	if sum == "" or FileAccess.get_size(part) != size or FileAccess.get_sha256(part) != sum:
		return "the new file in %s isn't the same as what was written (is the disk full?)" % dir
	return ""


## Bytes free where `dir` is, -1 when it isn't known.
static func space_left(dir: String) -> int:
	if _space_for_test >= 0:
		return _space_for_test
	var d := DirAccess.open(dir)
	return d.get_space_left() if d != null else -1

static var _space_for_test := -1


## `from` takes `to`'s name and place. "" or what the system said; then both are as they were.
static func swap(from: String, to: String) -> String:
	var nat := _native()
	if nat != null:
		return str(nat.call("file_replace", from, to))
	# Without the native library two renames, the old file kept until the new one is there (mend() puts it
	# back if the program ends between them).
	var had := FileAccess.file_exists(to)
	if had:
		if FileAccess.file_exists(to + OLD):  # (Godot's rename would delete it)
			return "an older file is in the way: %s" % (to + OLD)
		var said := DirAccess.rename_absolute(to, to + OLD)
		if said != OK:
			return error_string(said)
	var said := DirAccess.rename_absolute(from, to)
	if said != OK:
		if had:
			DirAccess.rename_absolute(to + OLD, to)
		return error_string(said)
	if had:
		DirAccess.remove_absolute(to + OLD)
	return ""


## What a crash while writing `path` can have left beside it, put right: the old file back if it is missing. Beside a save that is
## there, nobody can tell whether it is really an older state of it, so whole saves go to the backups and are never deleted.
## `own`: a file of Zenith's own, whose leftovers are worth nothing.
static func mend(path: String, own := false) -> void:
	if path == "":
		return
	if FileAccess.file_exists(path + OLD) and not FileAccess.file_exists(path):
		SafeFile.place(path + OLD, path)
	for left: String in [path + OLD, path + PART, SafeFile.part_of(path)] + Array(SafeFile.old_parts(path)):
		if not FileAccess.file_exists(left):
			continue
		if own or (left.contains(PART) and problem(left) != ""):
			DirAccess.remove_absolute(left)
		else:
			_to_backups(left, world_name(path))


## A save moved to the backups under this name and the time; it stays where it is when that fails. Never thinned out.
static func _to_backups(file: String, name: String) -> bool:
	var put := _move_free(file, backups_dir(), "%s %s" % [name, stamp_now()])
	if put["why"] == "":
		print("world: %s put into the backups as %s" % [file, str(put["path"]).get_file()])
	return put["why"] == ""


## The saves in `dirs` that a crash left without their name have it again. Only those: another Zenith may be writing there.
static func mend_all(dirs: Array) -> void:
	for dir: String in dirs:
		for file in DirAccess.get_files_at(dir) if dir != "" and DirAccess.dir_exists_absolute(dir) else PackedStringArray():
			var path := dir.path_join(file.trim_suffix(OLD))
			if file.ends_with(".zip" + OLD) and not FileAccess.file_exists(path):
				SafeFile.place(path + OLD, path)


## A file of Zenith's own and what a crash left of it.
static func _remove(path: String) -> void:
	for file: String in [path + OLD, path]:  # (this order: _read takes the first when the other is gone)
		if FileAccess.file_exists(file):
			DirAccess.remove_absolute(file)


## Marked so by the player. (Windows wouldn't refuse everything, and a swap of names elsewhere refuses nothing.)
static func read_only(path: String) -> bool:
	if OS.get_name() == "Windows":
		return FileAccess.get_read_only_attribute(path)
	return (FileAccess.get_unix_permissions(path) & FileAccess.UNIX_WRITE_OWNER) == 0


## Writes `from` into the player's save `to`, which must still be as `was`, or not there at all. {"ok": true, "identity"} or
## {"ok": false, "code", "why"} with the save as it was: "changed" (or there, with `was` {}), "read_only", "damaged" (`from`),
## "failed". It is looked at last right before the names are swapped.
static func write_over(from: String, to: String, was: Dictionary) -> Dictionary:
	var no := func(code: String, why: String) -> Dictionary: return {"ok": false, "code": code, "why": why}
	var bad := problem(from)
	if bad != "":
		return no.call("damaged", "what Factorio wrote can't be used: " + bad)
	mend(to)
	var there := FileAccess.file_exists(to)
	if there and read_only(to):
		return no.call("read_only", "the save is marked read-only")
	var why := _to_part(from, to)
	if why == "":
		# (Its time is looked at around the reading: one that was replaced while it was read isn't what was read.)
		there = FileAccess.file_exists(to)
		var at := FileAccess.get_modified_time(to) if there else 0
		if there and not (still(to, was, true) and FileAccess.file_exists(to) and FileAccess.get_modified_time(to) == at):
			why = "there"
		else:
			why = swap(SafeFile.part_of(to), to) if there else SafeFile.place(SafeFile.part_of(to), to)
	if why == "there":
		DirAccess.remove_absolute(SafeFile.part_of(to))
		return no.call("changed", "the save was changed outside Zenith")
	if why != "":
		DirAccess.remove_absolute(SafeFile.part_of(to))
		return no.call("failed", why)
	return {"ok": true, "identity": identity(to)}


## A copy of `path` in save-backups under its name and the time. `first`: the untouched one, which always stays (thin_backups).
## {"ok", "path", "why", "world"}.
static func backup(path: String, first := false) -> Dictionary:
	var put := copy_free(path, backups_dir(), "%s %s" % [world_name(path), stamp_now()])
	if put["why"] != "":
		return {"ok": false, "path": "", "why": put["why"], "world": ""}
	var to := str(put["path"])
	var world := world_key(path, world_mark(to))
	SafeFile.change_note(backups_dir().path_join(BACKUPS_FILE), func(file: Dictionary) -> bool:
		var made: Dictionary = file["made"] if file.get("made") is Dictionary else {}
		made[to.get_file()] = {"world": world, "first": first, "at": Time.get_unix_time_from_system(), "size": FileAccess.get_size(to), "is": fingerprint(to)}
		file.merge({"about": "The backups Zenith made itself. It keeps the newest %d of each world and the first, puts the older ones in the recycle bin and leaves all others alone." % KEEP_BACKUPS, "made": made}, true)
		return true)  # (not written: this one always stays)
	return {"ok": true, "path": to, "why": "", "world": world}


## A backup Zenith already made of `path` in its current state, still on disk and identical to it; {} when none.
static func existing_backup(path: String) -> Dictionary:
	if not FileAccess.file_exists(path):
		return {}
	var size := FileAccess.get_size(path)
	var fp := fingerprint(path)
	var world := world_key(path, world_mark(path))
	var file := SafeFile.read_json(backups_dir().path_join(BACKUPS_FILE))
	var made: Dictionary = file["made"] if file.get("made") is Dictionary else {}
	var sum := ""
	for name: String in made:
		var info: Variant = made[name]
		if not info is Dictionary or name != name.get_file():
			continue
		if str(info.get("world", "")) != world or int(info.get("size", -1)) != size:
			continue
		if fp != "" and str(info.get("is", "")) != fp:
			continue
		var bak := backups_dir().path_join(name)
		if not FileAccess.file_exists(bak) or FileAccess.get_size(bak) != size:
			continue
		if sum == "":
			sum = FileAccess.get_sha256(path)
		if sum != "" and FileAccess.get_sha256(bak) == sum:
			return {"ok": true, "path": bak, "why": "", "world": world, "reused": true, "sum": sum}
	return {}


## Puts the oldest of the backups Zenith made of `world` (backup's answer) over KEEP_BACKUPS in the recycle bin; their names.
## One that can't be put there stays, and is tried again the next time. Never a first one, nor a file that isn't as Zenith made it.
static func thin_backups(world: String) -> Array:
	var got := SafeFile.read_note(backups_dir().path_join(BACKUPS_FILE))
	var chosen := SafeFile.read_note(choices_path())  # (it says which are a world's first)
	if got["why"] != "" or chosen["why"] != "":
		return []
	var file: Dictionary = got["data"]
	var made: Dictionary = file["made"] if file.get("made") is Dictionary else {}
	var firsts := {}
	var worlds := _worlds()
	for key: String in worlds:
		if worlds[key] is Dictionary:
			firsts[str(worlds[key].get("kept", ""))] = true
	var its: Array = []
	for name: String in made.keys():
		var path := backups_dir().path_join(name)
		if not made[name] is Dictionary or name != name.get_file() or not FileAccess.file_exists(path):
			made.erase(name)
		elif str(made[name].get("world", "")) == world and not bool(made[name].get("first", true)) and not firsts.has(name):
			its.append(name)
	var newer := func(a: String, b: String) -> bool: return float(made[a].get("at", 0.0)) > float(made[b].get("at", 0.0))
	its.sort_custom(newer)
	var gone: Array = []
	for name: String in its.slice(KEEP_BACKUPS):
		var path := backups_dir().path_join(name)
		var as_made := FileAccess.get_size(path) == int(made[name].get("size", -1)) and str(made[name].get("is", "")) != "" and fingerprint(path) == str(made[name]["is"])
		if as_made and (not bool(_trash.call(path)) or FileAccess.file_exists(path)):
			continue
		made.erase(name)  # (changed since: not Zenith's any more)
		if as_made:
			gone.append(name)
	if not file.is_empty():
		file["made"] = made
		_write(backups_dir().path_join(BACKUPS_FILE), file)
	return gone


## The backups there are, newest first: [{"path", "name" (the world's), "made" (unix), "size"}]. When one was made is in its
## name; the launcher's have the same names.
static func backups() -> Array:
	var out: Array = []
	var dir := backups_dir()
	if not DirAccess.dir_exists_absolute(dir):
		return out
	var bias := int(Time.get_time_zone_from_system().get("bias", 0)) * 60
	var name_of := RegEx.create_from_string("^(.+) (\\d{4}-\\d\\d-\\d\\d) (\\d\\d)-(\\d\\d)( \\(\\d+\\))?$")
	for file in DirAccess.get_files_at(dir):
		var m := name_of.search(file.get_basename())
		if file.get_extension().to_lower() != "zip" or m == null:
			continue
		var made := int(Time.get_unix_time_from_datetime_string("%sT%s:%s:00" % [m.get_string(2), m.get_string(3), m.get_string(4)])) - bias
		out.append({"path": dir.path_join(file), "name": m.get_string(1), "made": made, "size": FileAccess.get_size(dir.path_join(file))})
	var newer := func(a: Dictionary, b: Dictionary) -> bool:
		return int(a["made"]) > int(b["made"]) if a["made"] != b["made"] else str(a["path"]) > str(b["path"])
	out.sort_custom(newer)
	return out


# --- the copy that is played -----------------------------------------------------------------

## The copy to play of the save `path`: {"why": "" or what went wrong, "working", "path" (the save it is written back to, ""
## for one that needs a name), "name", "identity", "mark", "autosave", "pending"}. Worker thread; no server may be running
## in `data_dir`.
static func open(path: String, data_dir: String) -> Dictionary:
	var stuck := put_aside(data_dir)
	if stuck != "":
		return {"why": stuck}
	if not FileAccess.file_exists(path) and _moved.has(norm(path)):
		path = str(_moved[norm(path)])  # (an autosave, just put aside)
	var world := {"why": "", "path": path, "name": world_name(path), "identity": {}, "mark": "", "autosave": false, "pending": false}
	var kept := _read(path.get_basename() + ".json") if inside(path, kept_dir(data_dir)) else {}
	if not kept.is_empty():
		# Played, and never got back into its save: on with that save.
		world.merge({"path": str(kept.get("path", "")), "name": str(kept.get("name", world["name"])), "identity": kept.get("identity", {}),
			"autosave": bool(kept.get("autosave", false)), "kept": path}, true)
	elif inside(path, kept_dir(data_dir)):
		world.merge({"path": "", "kept": path}, true)  # the note beside it is gone: it needs a name
	elif Saves.is_autosave_name(path):
		var origin := Saves.lookup_autosave_origin(path, data_dir)
		world["autosave"] = true
		world["path"] = str(origin.get("path", ""))
		world["name"] = world_name(str(world["path"]) if world["path"] != "" else path).trim_prefix("_")
		# As Zenith last saw that save; without it, as it is now.
		if str(origin.get("sum", "")) != "":
			world["identity"] = {"sum": str(origin["sum"])}
	if world["path"] != "":
		mend(str(world["path"]))
	if not FileAccess.file_exists(path):
		world["why"] = "The save %s doesn't exist." % path
		return world
	if str(world["path"]) != path and other_world(str(world["path"]), world_mark(path)):
		world.merge({"path": "", "identity": {}}, true)  # (its save has gone, and another world has that name now: it needs a name)
	if str(world["path"]) != "" and (world["identity"] as Dictionary).is_empty():
		# An autosave of a Zenith that didn't write down which save it was of: one that is newer has gone on since.
		var older := bool(world["autosave"]) and FileAccess.file_exists(str(world["path"])) and FileAccess.get_modified_time(str(world["path"])) > FileAccess.get_modified_time(path)
		world["identity"] = {"sum": "earlier"} if older else identity(str(world["path"]))
	world["mark"] = world_mark(path)
	var working := playing_dir(data_dir).path_join(str(world["name"]) + ".zip")
	var why := copy(path, working, true)
	if why != "":
		world["why"] = "Zenith plays a copy of the save, and it couldn't be made: " + why
		return world
	world["working"] = working
	world["clean"] = fingerprint(working)
	world["began"] = int(Time.get_unix_time_from_system())
	if not note_playing(world, data_dir):
		# (Without it nobody would know whose copy this is, nor when its autosaves were made.)
		DirAccess.remove_absolute(working)
		world["why"] = "Zenith couldn't write down which save it plays, in %s. Is the disk full?" % playing_dir(data_dir)
		return world
	thin_kept(data_dir, path)
	return world


## Remembers which save the copy in `data_dir` belongs to, whether it can hold something that save doesn't ("pending"; it does
## unless it is as "clean" says), and which server plays it.
static func note_playing(world: Dictionary, data_dir: String) -> bool:
	var note := {}
	for key in ["working", "path", "name", "identity", "autosave", "pending", "clean", "server", "began", "ended", "discarded", "by"]:
		if world.has(key):
			note[key] = world[key]
	return _write(playing_dir(data_dir).path_join(WORLD_FILE), note)


static var _moved := {}  # autosaves put aside -> where they are now


## Before anything is played: what the last sessions left that is in no save goes to kept_dir, under its world's name and its time. The
## copy that was played, when it never got back into its save (a damaged one too: what is in it is nowhere else; else it is no longer
## needed), and Zenith's autosaves newer than their save, which the next session would write over. "" or why something is still where
## it was; then nothing may be played.
static func put_aside(data_dir: String) -> String:
	var file := playing_dir(data_dir).path_join(WORLD_FILE)
	if FileAccess.file_exists(file):
		SafeFile.look(file)
		if FileAccess.get_open_error() != OK:
			return "Another program has the note about what was played last open. Try again in a moment.\n(%s)" % file
	var last := _read(file)
	var why := _put_copy_aside(last, data_dir) if not last.is_empty() else ""
	if why == "":
		why = _put_unknown_aside(data_dir, not last.is_empty())
	if why == "":
		why = _put_autosaves_aside(last, data_dir)
	if why == "":
		_remove(file)
	return why


## Copies nobody knows the save of: the note about the last session is gone, empty or damaged. Kept with a name and a time.
## `noted`: that note was there. Then a whole X.bak.zip or X.tmp.zip is what Factorio left beside its copy; without it, it may be the
## copy of a world called so.
static func _put_unknown_aside(data_dir: String, noted: bool) -> String:
	var dir := playing_dir(data_dir)
	for file in DirAccess.get_files_at(dir) if DirAccess.dir_exists_absolute(dir) else PackedStringArray():
		if file.ends_with(".zip" + OLD) and not FileAccess.file_exists(dir.path_join(file.trim_suffix(OLD))):
			file = file.trim_suffix(OLD)
			mend(dir.path_join(file), true)
		if file.get_extension().to_lower() != "zip" or Saves.is_autosave_name(file):
			continue
		if Saves.leftover(dir.path_join(file)) or (noted and Saves.half_written(file)):
			continue
		var why := _keep(dir.path_join(file), {"path": "", "name": world_name(file), "what": "copy"}, data_dir)
		if why != "":
			return "What was played last couldn't be put aside: %s. It is %s." % [why, dir.path_join(file)]
	return ""


## Whether the last session came to no end of its own: Zenith or Factorio crashed, or the power went.
static func _crashed(last: Dictionary) -> bool:
	return not last.is_empty() and not bool(last.get("ended", false)) and not bool(last.get("discarded", false))


## Moves `from` to kept_dir with `note` beside it. "" or what went wrong; then it is where it was.
static func _keep(from: String, note: Dictionary, data_dir: String) -> String:
	var made := FileAccess.get_modified_time(from) + int(Time.get_time_zone_from_system().get("bias", 0)) * 60
	var stamp := Time.get_datetime_string_from_unix_time(made).substr(0, 16).replace("T", " ").replace(":", "-")
	# (Without the note beside it, nobody would know which save it is of.)
	var put := _to_free(kept_dir(data_dir), "%s %s" % [note.get("name", "World"), stamp], func(to: String) -> String:
		var why := SafeFile.place(from, to) if _write(to.get_basename() + ".json", note) else "nothing can be written there (is the disk full?)"
		if why != "" and not FileAccess.file_exists(to):
			_remove(to.get_basename() + ".json")
		return why)
	if put["why"] == "":
		_moved[norm(from)] = put["path"]
	return put["why"]


static func _put_autosaves_aside(last: Dictionary, data_dir: String) -> String:
	var dir := playing_dir(data_dir)
	if not DirAccess.dir_exists_absolute(dir):
		return ""
	var began := int(last.get("began", 0))
	var saved := {}  # each save -> when Zenith last wrote it
	for file in DirAccess.get_files_at(dir):
		var path := dir.path_join(file)
		if file.get_extension().to_lower() != "zip" or not Saves.is_autosave_name(file) or Saves.half_written(file):
			continue
		var made := FileAccess.get_modified_time(path)
		var note := {"path": "", "name": world_name(path).trim_prefix("_"), "identity": {}}
		var of_last := began > 0 and made >= began - 1
		if of_last and not Saves.autosave_recorded(path, data_dir):  # (it was the last thing that session did)
			note = {"path": str(last.get("path", "")), "name": str(last.get("name", note["name"])), "identity": last.get("identity", {})}
		else:
			var origin := Saves.lookup_autosave_origin(path, data_dir)
			if not origin.is_empty():
				note["path"] = str(origin["path"])
				note["name"] = world_name(note["path"]) if note["path"] != "" else str(origin["name"])
				if str(origin.get("sum", "")) != "":
					note["identity"] = {"sum": str(origin["sum"])}
			of_last = of_last and (same_path(note["path"], str(last.get("path", ""))) or note["path"] == str(last.get("path", "")))
		var of := str(note["path"])
		if of != "" and not saved.has(of):
			saved[of] = 0 if other_world(of, world_mark(path)) else _saved_at(of)
		if (of != "" and made <= int(saved[of])) or problem(path) != "":
			# In its save, or cut off while it was written. (Whose it is stands in WORLD_FILE only now; "earlier": of a save before that.)
			if of_last and of != "" and not Saves.autosave_recorded(path, data_dir):
				Saves.record_autosave_origin(path, str(note["name"]), of, data_dir, "earlier")
			continue
		var crash := last.is_empty() or (of_last and _crashed(last))  # (without the note nobody can tell: asked)
		note.merge({"autosave": true, "what": "autosave", "crash": crash, "offer": crash, "by": str(last.get("by", "")) if crash else "", "discarded": of_last and bool(last.get("discarded", false))})
		var why := _keep(path, note, data_dir)
		if why != "":
			return "An autosave of \"%s\" isn't in its save yet, and Zenith couldn't put it aside: %s. It is %s." % [note["name"], why, path]
	return ""


## When Zenith last wrote what it played into the save `path` (unix), 0 when it never did: older autosaves are in it.
static func _saved_at(path: String) -> int:
	var known := remembered(path, world_mark(path)) if FileAccess.file_exists(path) else {}
	if known.has("at"):
		return int(known["at"])
	if str(known.get("sum", "")) != "" and still(path, {"size": known.get("size", 0), "sum": known["sum"]}):
		return FileAccess.get_modified_time(path)
	return 0


## The oldest of a world's kept states over KEEP_KEPT go to the recycle bin; never `playing`, and never the newest.
static func thin_kept(data_dir: String, playing := "") -> void:
	var worlds := {}
	for file in DirAccess.get_files_at(kept_dir(data_dir)) if DirAccess.dir_exists_absolute(kept_dir(data_dir)) else PackedStringArray():
		var path := kept_dir(data_dir).path_join(file)
		var note := _read(path.get_basename() + ".json") if file.get_extension().to_lower() == "zip" else {}
		if note.is_empty():
			continue  # (nobody knows what it is of: it stays)
		var key := "%s|%s" % [norm(str(note["path"])) if str(note.get("path", "")) != "" else "|" + str(note.get("name", "")), world_mark(path)]
		if not worlds.has(key):
			worlds[key] = []
		(worlds[key] as Array).append([FileAccess.get_modified_time(path), path])
	for key: String in worlds:
		var its: Array = worlds[key]
		its.sort_custom(func(a: Array, b: Array) -> bool: return int(a[0]) > int(b[0]))
		for old: Array in its.slice(KEEP_KEPT):
			if not same_path(old[1], playing) and bool(_trash.call(old[1])) and not FileAccess.file_exists(old[1]):
				_remove(str(old[1]).get_basename() + ".json")
				print("world: %s put in the recycle bin: %d newer states of that world are kept" % [str(old[1]).get_file(), KEEP_KEPT])


static func _put_copy_aside(last: Dictionary, data_dir: String) -> String:
	mend(str(last.get("path", "")))
	var working := str(last.get("working", ""))
	if inside(working, playing_dir(data_dir)):
		mend(working, true)
	if inside(working, playing_dir(data_dir)) and not Saves.is_autosave_name(working) and FileAccess.file_exists(working):
		# Judged by what is in it, not by "pending": a /server-save from the console or a friend's writes it too.
		var now := fingerprint(working)
		if now != "" and now != str(last.get("clean", "")) and now == fingerprint(str(last.get("path", ""))):
			# It got into its save, and Zenith ended before it could note that: everything until then is in there.
			var into := str(last["path"])
			var is_now := identity(into)
			remember(into, world_mark(into), {"sum": is_now["sum"], "size": is_now["size"], "at": is_now["modified"]})
			DirAccess.remove_absolute(working)
		elif now == "" or now != str(last.get("clean", "")):
			var note := last.duplicate()
			note.merge({"what": "copy", "crash": _crashed(last), "offer": true}, true)
			var why := _keep(working, note, data_dir)
			if why != "":
				return "What was played last in \"%s\" isn't in its save yet, and Zenith couldn't put it aside: %s. It is in %s." % [last.get("name", ""), why, working]
		else:
			DirAccess.remove_absolute(working)
	return ""


## What was played of the save `path` and never got into it, the newest: {"path": Zenith's kept copy, "modified", "what" ("copy" or
## "autosave"), "crash" (that session ended unexpectedly), "by" (what crashed), "changed" (the save, outside Zenith since)}, {} when there
## is none to go on with. After a crash or a change only the player knows which one it is to be. (put_aside first.) Not for an autosave or a kept copy: those are meant as they are.
static func progress_of(path: String, data_dir: String) -> Dictionary:
	if Saves.is_autosave_name(path) or inside(path, kept_dir(data_dir)) or not FileAccess.file_exists(path) or not DirAccess.dir_exists_absolute(kept_dir(data_dir)):
		return {}
	var best := {}
	var its := {}
	var mark := world_mark(path)
	for file in DirAccess.get_files_at(kept_dir(data_dir)):
		var kept := kept_dir(data_dir).path_join(file)
		if file.get_extension().to_lower() != "zip":
			continue
		var note := _read(kept.get_basename() + ".json")
		var made := FileAccess.get_modified_time(kept)
		if bool(note.get("offer", true)) and same_path(str(note.get("path", "")), path) and (best.is_empty() or made > int(best["modified"])) and problem(kept) == "" and world_mark(kept) == mark:  # (or another world had this name)
			best = {"path": kept, "modified": made, "what": str(note.get("what", "copy")), "crash": bool(note.get("crash", false)), "by": str(note.get("by", "")), "changed": false}
			its = note
	if best.is_empty():
		return {}
	var was: Dictionary = its["identity"] if its.get("identity") is Dictionary else {}
	if int(best["modified"]) <= _saved_at(path):
		return {}  # Zenith itself has saved it since
	best["changed"] = not still(path, was)
	return best


## The player went on from the save instead: what is kept of it stays, and isn't offered again.
static func decline(path: String, data_dir: String) -> void:
	for file in DirAccess.get_files_at(kept_dir(data_dir)):
		var at := kept_dir(data_dir).path_join(file)
		var note := _read(at) if file.get_extension().to_lower() == "json" else {}
		if not note.is_empty() and same_path(str(note.get("path", "")), path) and world_mark(at.get_basename() + ".zip") == world_mark(path):
			note["offer"] = false
			_write(at, note)


## Whether another Zenith's server plays the copy in `data_dir`. (On Windows Factorio's own lock tells: server_launcher.gd.)
static func played_elsewhere(data_dir: String) -> bool:
	var pid := int(_read(playing_dir(data_dir).path_join(WORLD_FILE)).get("server", 0))
	if pid <= 0 or OS.get_name() == "Windows":
		return false
	var out: Array = []
	OS.execute("/bin/ps", ["-p", str(pid), "-o", "comm="], out)
	return "".join(out).to_lower().contains("factorio")


static var _starting: FileAccess = null  # this Zenith's hold of STARTING_FILE


## Holds `data_dir` for this Zenith from before it copies a save until its Factorio has the folder: another Zenith's load screen
## would take the copy away meanwhile. False when another one holds it. On Windows the open file is the hold, as Factorio's
## own .lock is, so a crash lets go of it; elsewhere the number in it, of a Zenith that still runs.
static func hold(data_dir: String) -> bool:
	if _starting != null:
		return true
	if held_elsewhere(data_dir):
		return false
	DirAccess.make_dir_recursive_absolute(playing_dir(data_dir))
	_starting = FileAccess.open(playing_dir(data_dir).path_join(STARTING_FILE), FileAccess.WRITE)
	if _starting == null:
		return not FileAccess.file_exists(playing_dir(data_dir).path_join(STARTING_FILE))  # (another one was a moment earlier; else the copy will say what is wrong with the folder)
	_starting.store_string(str(OS.get_process_id()))
	_starting.flush()
	return true


static func let_go() -> void:
	if _starting != null:
		var file := _starting.get_path_absolute()
		_starting.close()
		_starting = null
		_remove(file)


## Whether another Zenith holds `data_dir` (hold), or this one does.
static func held_elsewhere(data_dir: String) -> bool:
	if _starting != null:
		return true
	var file := playing_dir(data_dir).path_join(STARTING_FILE)
	if not FileAccess.file_exists(file):
		return false
	if OS.get_name() == "Windows":
		# Windows refuses to delete a file a program has open; one that a crash left goes.
		return DirAccess.remove_absolute(file) != OK and FileAccess.file_exists(file)
	var pid := int(FileAccess.get_file_as_string(file))
	if pid <= 0 or pid == OS.get_process_id():
		return false
	var out: Array = []
	OS.execute("/bin/ps", ["-p", str(pid), "-o", "comm="], out)
	var program := "".join(out).to_lower()
	return program.contains("zenith") or program.contains("godot")


## A kept copy that is in its save now goes to the recycle bin: that save has gone on from it. When that fails it stays in the list,
## and isn't offered by itself any more. Whether it went there now.
static func forget_kept(path: String) -> bool:
	if path != "" and path.get_base_dir().get_file() == KEPT:
		var about := path.get_basename() + ".json"
		var there := FileAccess.file_exists(path)
		if there and (not bool(_trash.call(path)) or FileAccess.file_exists(path)):
			print("world: %s stays: it couldn't be put in the recycle bin" % path.get_file())
			var note := _read(about)
			if not note.is_empty():
				note["offer"] = false
				_write(about, note)
			return false
		_remove(about)
		return there
	return false


# --- what could not be saved as Zenith ended -----------------------------------------------------

static func _unsaved_path() -> String:
	return Paths.user_data_dir.path_join(UNSAVED_FILE)


## Notes for the next start that what was played last in the world `name` (its save: `path`, "" for none) was lost, and why. On a
## full disk this can't be written either: then only the log has it.
static func note_unsaved(name: String, path: String, why: String) -> bool:
	why = " ".join(why.split("\n", false)).strip_edges().trim_suffix(".").left(400)
	return SafeFile.change_note(_unsaved_path(), func(all: Dictionary) -> bool:
		var worlds: Dictionary = all["worlds"] if all.get("worlds") is Dictionary else {}
		worlds[name] = {"why": "t" + why.substr(1) if why.begins_with("The ") else why, "saved": FileAccess.get_modified_time(path) if FileAccess.file_exists(path) else 0}
		all["worlds"] = worlds
		return true)


## What note_unsaved() has for the player, "" for nothing.
static func not_noted(name: String, why: String) -> String:
	return "The last minutes of \"%s\" could not be saved, and Zenith couldn't write that down either: %s. What you had saved before is unchanged." % [name, why.strip_edges().trim_suffix(".")]


static func unsaved() -> String:
	var worlds: Variant = _read(_unsaved_path()).get("worlds")
	var out := PackedStringArray()
	for name: String in worlds if worlds is Dictionary else {}:
		if worlds[name] is Dictionary:
			var saved := int(worlds[name].get("saved", 0))
			out.append("The last minutes of \"%s\" could not be saved: %s. %s" % [name, worlds[name].get("why", ""),
				"Your save from %s is unchanged." % Saves.when(saved) if saved > 0 else "What you had saved before is unchanged."])
	return "\n\n".join(out)


static func unsaved_told() -> void:
	_remove(_unsaved_path())


# --- a world nobody has joined ---------------------------------------------------------------

## Writes into the save's own script that Zenith's character goes to the first player Factorio makes (`own`: save_back.lua's
## answer, {"u", "x", "y", "s"}), or, with {}, takes those lines out. Only in a free play world. "" or what went wrong.
static func first_player(path: String, own: Dictionary) -> String:
	var zip := contents(path)
	if str(zip["why"]) != "":
		return str(zip["why"])
	var script := {}
	for e: Dictionary in zip["files"]:
		if str(e["name"]).get_file() == "control.lua" and str(e["name"]).count("/") <= 1:
			script = e
	if script.is_empty():
		return ""
	var reader := ZIPReader.new()
	if reader.open(path) != OK:
		return "it can't be read"
	var text := reader.read_file(str(script["name"])).get_string_from_utf8()
	reader.close()
	var now := text
	var from := now.find(FIRST_PLAYER_BEGIN)
	var to := now.find(FIRST_PLAYER_END)
	if from >= 0 and to > from:
		now = now.substr(0, from) + now.substr(to + FIRST_PLAYER_END.length()).strip_edges(true, false)
	if not own.is_empty():
		if not now.contains(FREEPLAY):
			return ""
		var lines := FileAccess.get_file_as_string(FIRST_PLAYER).replace("\r\n", "\n")
		lines = lines.replace("$UNIT", str(int(own["u"]))).replace("$X", String.num(float(own["x"]), 6)).replace("$Y", String.num(float(own["y"]), 6)) \
			.replace("$SURFACE", JSON.stringify(str(own["s"])))
		now = now.strip_edges(false, true) + "\n\n" + lines.substr(lines.find(FIRST_PLAYER_BEGIN)).strip_edges() + "\n"
	if now == text:
		return ""
	mend(path, true)
	var part := SafeFile.part_of(path)
	var why := _with_file(path, zip, script, now.to_utf8_buffer(), part)
	if why == "":
		why = problem(part)
	if why == "":
		why = swap(part, path)
	if why != "":
		DirAccess.remove_absolute(part)
	return why


## The zip `path` with other contents for one file, as `out`: everything as it is, the new file after it, and a new list.
static func _with_file(path: String, zip: Dictionary, entry: Dictionary, data: PackedByteArray, out: String) -> String:
	var said := DirAccess.copy_absolute(path, out)
	var f := FileAccess.open(out, FileAccess.READ_WRITE) if said == OK else null
	if f == null:
		return "it can't be written"
	f.seek(int(zip["list_at"]))
	var list := f.get_buffer(int(zip["list_size"]))
	var name: PackedByteArray = str(entry["name"]).to_utf8_buffer()
	var crc := crc32(data)
	var fields := PackedByteArray()  # version, flags (UTF-8 name), stored, time and date, crc, sizes, lengths
	fields.resize(26)
	fields.encode_u16(0, 20)
	fields.encode_u16(2, 0x800)
	fields.encode_u16(8, 0x21)
	fields.encode_u32(10, crc)
	fields.encode_u32(14, data.size())
	fields.encode_u32(18, data.size())
	fields.encode_u16(22, name.size())
	f.seek(int(zip["list_at"]))
	f.store_32(0x04034b50)
	f.store_buffer(fields)
	f.store_buffer(name)
	f.store_buffer(data)
	var list_at := f.get_position()
	var record := PackedByteArray()
	record.resize(46)
	record.encode_u32(0, 0x02014b50)
	record.encode_u16(4, 20)
	for i in 26:
		record[6 + i] = fields[i]
	record.encode_u32(42, int(zip["list_at"]))
	var new_list := list.slice(0, int(entry["list_from"])) + record + name + list.slice(int(entry["list_to"]))
	f.store_buffer(new_list)
	var end := PackedByteArray()
	end.resize(22)
	end.encode_u32(0, 0x06054b50)
	end.encode_u16(8, (zip["files"] as Array).size())
	end.encode_u16(10, (zip["files"] as Array).size())
	end.encode_u32(12, new_list.size())
	end.encode_u32(16, list_at)
	f.store_buffer(end)
	var whole := f.get_position()
	var wrong := f.get_error()
	f.resize(whole)
	f.close()
	var nat := _native()
	var flushed := str(nat.call("file_flush", out)) if nat != null else ""
	if flushed != "":
		return "it can't be written (%s)" % flushed
	if wrong != OK and wrong != ERR_FILE_EOF:
		return "it can't be written (%s)" % error_string(wrong)
	# Read again and compared, as a full disk isn't always said: the save as it was up to its list, and then what was added.
	var was := FileAccess.open(path, FileAccess.READ)
	var now := FileAccess.open(out, FileAccess.READ)
	const NOT_ARRIVED := "it isn't the same as what was written (is the disk full?)"
	if was == null or now == null or now.get_length() != whole:
		return NOT_ARRIVED
	var left := int(zip["list_at"])
	while left > 0:
		var size := mini(left, 1 << 20)
		if was.get_buffer(size) != now.get_buffer(size):
			return NOT_ARRIVED
		left -= size
	var added := PackedByteArray([0x50, 0x4b, 3, 4]) + fields + name + data + new_list + end
	return "" if now.get_buffer(added.size()) == added and now.get_position() == whole else NOT_ARRIVED


static func crc32(data: PackedByteArray) -> int:
	var table := PackedInt64Array()
	for n in 256:
		var c := n
		for k in 8:
			c = 0xedb88320 ^ (c >> 1) if c & 1 else c >> 1
		table.append(c)
	var crc := 0xffffffff
	for b in data:
		crc = table[(crc ^ b) & 0xff] ^ (crc >> 8)
	return crc ^ 0xffffffff


# --- what is remembered for each world -------------------------------------------------------

static func choices_path() -> String:
	return Paths.user_data_dir.path_join(CHOICES_FILE)


const CHOICES_ABOUT := "Zenith's worlds. choice: what it does before it saves over one, backup or plain, when Don't ask again was ticked; kept: its first backup; made: made in Zenith; own: moved here out of Zenith's own saves folder. last: the one played last, last_at: when (unix)."


static func _choices() -> Dictionary:
	return SafeFile.read_json(choices_path())


static func _worlds() -> Dictionary:
	var all: Variant = _choices().get("worlds", {})
	return all if all is Dictionary else {}


## Changes save-choices.json: `edit` gets its "worlds" and the whole of it. A file that can't be read now stays as it is.
static func _change_choices(edit: Callable, what := "") -> bool:
	return SafeFile.change_note(choices_path(), func(file: Dictionary) -> bool:
		if file.has("worlds") and not file["worlds"] is Dictionary:
			return false
		var worlds: Dictionary = file.get("worlds", {})
		if not bool(edit.call(worlds, file)):
			return false
		file["about"] = CHOICES_ABOUT
		if not worlds.is_empty() or file.has("worlds"):
			file["worlds"] = worlds
		return true, what)


## The save played last, for Continue; "" when it has gone. For a copy ("Always play a copy") that was only opened, the save it is of.
static func last_played() -> String:
	var path := str(_choices().get("last", ""))
	if not FileAccess.file_exists(path):
		return ""
	var its := copies()
	return str(its[norm(path)]) if is_plain_copy(path, its) else path


## Before saves are listed: those that a crash left between two names (swap, without the native library) have their own again.
static func mend_last() -> void:
	var last := str(_choices().get("last", ""))
	mend(last)
	mend_all([Paths.saves_dir(), Paths.factorio_saves_dir(), last.get_base_dir(), Saves.zenith_dir()])


static func note_last(path: String) -> void:
	_change_choices(func(_worlds: Dictionary, file: Dictionary) -> bool:
		file.merge({"last": path, "last_at": int(Time.get_unix_time_from_system())}, true)
		return true)


## "Always play a copy": the save `path` into Zenith's own folder, and written down whose copy it is. The copy's path, "" when it failed.
static func copy_to_zenith(path: String) -> String:
	var made := Saves.copy_to_server(path)
	if made != "" and not same_path(made, path):
		remember(made, world_mark(made), {"copy_of": path.replace("\\", "/")})
	return made


## Those copies whose save is still there: norm(path) -> that save's path.
static func copies() -> Dictionary:
	var out := {}
	for w: Variant in _worlds().values():
		if w is Dictionary and str(w.get("copy_of", "")) != "" and FileAccess.file_exists(str(w["copy_of"])) and FileAccess.file_exists(str(w.get("path", ""))) \
				and world_mark(str(w["path"])) == str(w.get("mark", "")):
			out[norm(str(w["path"]))] = str(w["copy_of"])
	return out


## Whether `path` is one of `copies` and still the same as its save: never played on.
static func is_plain_copy(path: String, copies: Dictionary) -> bool:
	var of := str(copies.get(norm(path), ""))
	var sum := fingerprint(path) if of != "" and FileAccess.get_size(path) == FileAccess.get_size(of) else ""
	return sum != "" and sum == fingerprint(of)


## Whether the file at `path` is a save of another world than the one with this `mark`: its name was used again. False when it can't be told.
static func other_world(path: String, mark: String) -> bool:
	if mark == "" or path == "" or not FileAccess.file_exists(path):
		return false
	var its := world_mark(path)
	return its != "" and its != mark


## A world: its file and what stays the same in all its saves, so another world under the name of one that is gone is asked about.
static func world_key(path: String, mark: String) -> String:
	return norm(path) + "|" + mark


## What is remembered for the save `path`: {"choice": "backup" or "plain" (ticked), "kept": its first backup, "made": made in Zenith,
## "sum", "size": as Zenith last wrote it}. A save renamed outside Zenith keeps it: the old name is gone and the file is the very
## one Zenith wrote. Any other save of the same world (a copy, the next of a player's numbered ones) is one of its own. Without a
## mark nothing but its name tells a save from another, so it is known only while it is as Zenith last wrote it.
static func remembered(path: String, mark: String) -> Dictionary:
	return _remembered(_worlds(), path, mark)


static func _remembered(worlds: Dictionary, path: String, mark: String) -> Dictionary:
	var key := world_key(path, mark)
	if worlds.get(key) is Dictionary:
		var its: Dictionary = worlds[key]
		if mark != "" or (str(its.get("sum", "")) != "" and still(path, {"size": its.get("size", 0), "sum": its["sum"]}, true)):
			return its
		if bool(its.get("own", false)) and str(its.get("own_is", "")) != "" and fingerprint(path) == str(its["own_is"]):
			return {"own": true}  # (as Combine moved it: Zenith's, and not written since)
	if mark == "":
		return {}
	for other: String in worlds:
		var w: Variant = worlds[other]
		if w is Dictionary and str(w.get("mark", "")) == mark and str(w.get("path", "")) != "" and not FileAccess.file_exists(str(w["path"])) \
				and str(w.get("sum", "")) != "" and still(path, {"size": w.get("size", 0), "sum": w["sum"]}, true):
			return w
	return {}


## Remembers `what` (keys as above) for a world, with what was there. What was there for another world under this name goes, and
## so does the entry `what` was taken from, when that save has another name now.
static func remember(path: String, mark: String, what: Dictionary) -> void:
	_change_choices(func(worlds: Dictionary, _file: Dictionary) -> bool:
		_remember(worlds, path, mark, what)
		return true, "what you chose for your worlds")


static func _remember(worlds: Dictionary, path: String, mark: String, what: Dictionary) -> void:
	var entry := _remembered(worlds, path, mark).duplicate()
	entry.merge(what, true)
	var from := str(entry.get("path", ""))
	for other: String in worlds.keys():
		if other == world_key(path, mark) or not worlds[other] is Dictionary:
			continue
		var its := str(worlds[other].get("path", ""))
		if same_path(its, path) or (same_path(its, from) and not FileAccess.file_exists(its)):
			worlds.erase(other)
	entry.merge({"path": path.replace("\\", "/"), "name": world_name(path), "mark": mark}, true)
	worlds[world_key(path, mark)] = entry


## Every world is asked about again; how many had been ticked.
static func ask_again() -> int:
	var n := [0]
	var done := _change_choices(func(worlds: Dictionary, _file: Dictionary) -> bool:
		for key: String in worlds:
			if worlds[key] is Dictionary and str(worlds[key].get("choice", "")) != "":
				worlds[key].erase("choice")
				n[0] += 1
		return n[0] > 0, "what you chose for your worlds")
	return n[0] if done else 0


static func _read(path: String) -> Dictionary:
	if not FileAccess.file_exists(path):
		path += OLD  # (a crash between two names; the next _write puts that right)
	if not FileAccess.file_exists(path):
		return {}
	var json := JSON.new()  # (parse_string prints an error for a broken file)
	return json.data if json.parse(FileAccess.get_file_as_string(path)) == OK and json.data is Dictionary else {}


## Written whole or not at all: on a full disk the file stays as it was, and this says false.
static func _write(path: String, data: Dictionary) -> bool:
	return SafeFile.write_text(path, JSON.stringify(data, "  ")) == ""
