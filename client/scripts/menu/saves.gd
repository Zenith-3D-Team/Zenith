extends RefCounted
## The saves the world selection lists: the server's (server/saves/*.zip), in a checkout also those
## of Zenith's downloads in the user folder (Paths.download_saves_dir()), and Factorio's own
## (%APPDATA%\Factorio\saves). Saves from outside the server's folder are loaded as a copy, so the
## original is never touched. Factorio's saves carry a preview.jpg inside the zip; the headless
## server's don't.

const Paths := preload("res://scripts/menu/paths.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const Switches := preload("res://scripts/switches.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const SafeFile := preload("res://scripts/util/safe_file.gd")
const NATIVE_CLASS := &"MenuCoreNative"

static var _nat: RefCounted = null


static func _native() -> RefCounted:
	if _nat == null:
		NativeLibrary.ensure()
		if ClassDB.class_exists(NATIVE_CLASS):
			_nat = ClassDB.instantiate(NATIVE_CLASS)
	return _nat

## Factorio 2.1 core.cfg [gui-save-game] cant-save-over-autosaves (disallowed since 0.18.26).
const CANT_SAVE_OVER_AUTOSAVES := "Please choose a different save name.\nAutosave files are reserved for autosaves and will be overwritten during future autosaves."
const ORIGINS_FILE := "autosave-origins.json"
const ORIGINS_MAX := 64
## Zenith's own worlds among Factorio's (combine_saves.gd), and in Zenith's old folder the originals of those that were copied there.
const COMBINED := "Zenith"
const MOVED_ORIGINALS := "Zenith moved these to Factorio"


## save_files.gd in_place().
static func in_place() -> bool:
	if Switches.value("--play-in-place") != "":
		return true
	var mode := Switches.value("--save-mode")
	if mode == "":
		mode = str(Settings.get_value("factorio", "save_mode"))
	return mode != "copy"


## The folder of Zenith's own worlds in Factorio's saves folder, whether it is there yet or not. "" without Factorio's folder, or when
## something else has the name: a file, or a link the player made (to Zenith's own folder, say).
static func zenith_dir() -> String:
	var own := Paths.factorio_saves_dir()
	if own == "":
		return ""
	var dir := own.path_join(COMBINED)
	var d := DirAccess.open(own)
	return "" if FileAccess.file_exists(dir) or d == null or d.is_link(dir) else dir



## Each save as {"path", "name", "modified" (unix time), "size", "source": "server", "zenith"
## (a download's, from a checkout) or "factorio"}, newest first.
static func list() -> Array:
	var out: Array = []
	for root: Array in roots():
		_scan(str(root[1]), str(root[0]), out)
	var nat := _native()
	if nat != null:
		return nat.call("saves_sort_list", out)
	var newer := func(a: Dictionary, b: Dictionary) -> bool:
		return int(a["modified"]) > int(b["modified"])
	out.sort_custom(newer)
	return out


## The folders the load screen starts in, as [source, dir]: the server's saves, a download's (from a
## checkout), then Factorio's own. Zenith's folder among Factorio's is Zenith's own too, also where Factorio's saves are only copied.
static func roots() -> Array:
	var out: Array = [["server", Paths.saves_dir()]]
	var together := zenith_dir()
	if together != "" and DirAccess.dir_exists_absolute(together):
		out.append(["server", together])
	var downloads := Paths.download_saves_dir()
	if downloads != "":
		out.append(["zenith", downloads])
	var own := Paths.factorio_saves_dir()
	if own != "":
		out.append(["factorio", own])
	for other in Paths.factorio_other_saves_dirs():
		out.append(["factorio", other])
	return out


## Worlds played in place: every save in one list, folders first, then the newest first, whatever folder they are in.
## Beside the roots': Zenith's autosaves ("autosave", "of": the world) and what it kept because it never got into its
## save ("kept"), both from beside the copy it plays (save_files.gd).
static func worlds(data_dir := "") -> Array:
	var folders: Array = []
	var saves: Array = []
	var seen := {}
	var from := roots()
	var together := zenith_dir()
	if from.any(func(root: Array) -> bool: return root[0] == "server" and str(root[1]) == together):
		seen[norm(together)] = true  # (what is in it stands in the list, not behind a folder too)
	for root: Array in from:
		for e: Dictionary in entries(str(root[0]), str(root[1])):
			var key := norm(str(e["path"]))
			if seen.has(key) or leftover(str(e["path"])):
				continue
			seen[key] = true
			(folders if e.get("folder", false) else saves).append(e)
	var playing := (data_dir if data_dir != "" else Paths.server_data_dir()).path_join("playing")
	var own: Array = []
	_scan(playing, "autosave", own)
	for e: Dictionary in own:
		if is_autosave_name(str(e["name"])) and not half_written(str(e["path"])):
			var origin := lookup_autosave_origin(str(e["path"]), data_dir)
			e["of"] = str(origin.get("path", "")).get_file().get_basename() if str(origin.get("path", "")) != "" else str(origin.get("name", ""))
			saves.append(e)
	own = []
	_scan(playing.path_join("kept"), "kept", own)
	for e: Dictionary in own:
		e["of"] = ""
		var json := JSON.new()
		if json.parse(FileAccess.get_file_as_string(str(e["path"]).get_basename() + ".json")) == OK and json.data is Dictionary:
			e["name"] = str(json.data.get("name", e["name"]))
			e["of"] = str(json.data.get("path", ""))
		saves.append(e)
	var by_name := func(a: Dictionary, b: Dictionary) -> bool:
		return str(a["name"]).naturalnocasecmp_to(str(b["name"])) < 0
	folders.sort_custom(by_name)
	var newer := func(a: Dictionary, b: Dictionary) -> bool:
		return int(a["modified"]) > int(b["modified"])
	saves.sort_custom(newer)
	return folders + saves


## A path to compare with another: on Windows upper and lower case are the same file. Only letters that are each other's: Windows
## keeps "İ" and "i" apart, though the one's lower case is the other.
static func norm(path: String) -> String:
	var p := path.replace("\\", "/").simplify_path()
	if OS.get_name() != "Windows":
		return p
	var low := p.to_lower()
	for i in p.length():
		if p.unicode_at(i) > 127 and low[i] != p[i] and low[i].to_upper() != p[i]:
			low[i] = p[i]
	return low


## The names Factorio uses beside a save while it writes it.
static func half_written(path: String) -> bool:
	var file := path.get_file().to_lower()
	return file.ends_with(".tmp.zip") or file.ends_with(".bak.zip")


## Not listed: what Factorio left beside a save it was writing. A whole save is listed whatever its name: the player may have called
## a world so before Zenith refused it (save_files.gd name_problem).
static func leftover(path: String) -> bool:
	return half_written(path) and (is_autosave_name(path) or not _whole(path))


## Whether `path` is a zip with a map in it. (One that is still being written has no list of its files yet.)
static func _whole(path: String) -> bool:
	var zip := ZIPReader.new()
	if zip.open(path) != OK:
		return false
	var files := zip.get_files()
	zip.close()
	for file in files:
		if file.get_file().begins_with("level.dat"):
			return true
	return false


## One folder of a root as the load screen shows it, as Factorio's does (issue #3): its folders
## first, by name, each {"folder": true, "path", "name", "source"}, then its saves, newest first.
static func entries(source: String, dir: String) -> Array:
	var folders: Array = []
	if DirAccess.dir_exists_absolute(dir):
		for sub in DirAccess.get_directories_at(dir):
			if not sub.begins_with(".") and not (sub == MOVED_ORIGINALS and source != "factorio"):
				folders.append({"folder": true, "path": dir.path_join(sub), "name": sub, "source": source})
	var saves: Array = []
	_scan(dir, source, saves)
	var nat := _native()
	if nat != null:
		return nat.call("saves_sort_entries", folders, saves)
	var by_name := func(a: Dictionary, b: Dictionary) -> bool:
		return str(a["name"]).naturalnocasecmp_to(str(b["name"])) < 0
	folders.sort_custom(by_name)
	var newer := func(a: Dictionary, b: Dictionary) -> bool:
		return int(a["modified"]) > int(b["modified"])
	saves.sort_custom(newer)
	return folders + saves


static func _scan(dir: String, source: String, out: Array) -> void:
	if not DirAccess.dir_exists_absolute(dir):
		return
	for file in DirAccess.get_files_at(dir):
		if not file.to_lower().ends_with(".zip"):
			continue
		var path := dir.path_join(file)
		out.append({
			"path": path, "name": file.get_basename(), "source": source,
			"modified": FileAccess.get_modified_time(path),
			"size": _size(path),
		})


static func _size(path: String) -> int:
	var f := FileAccess.open(path, FileAccess.READ)
	return f.get_length() if f != null else 0


## "Today 14:05", "Yesterday 09:12" or "2026-10-21 18:40", in local time.
static func when(unix: int) -> String:
	var bias := int(Time.get_time_zone_from_system().get("bias", 0))
	var now := int(Time.get_unix_time_from_system())
	var nat := _native()
	if nat != null:
		return str(nat.call("saves_when_text", unix, now, bias))
	var offset := bias * 60
	var local := unix + offset
	var now_local := now + offset
	var day := local / 86400
	var today := now_local / 86400
	var clock := Time.get_time_string_from_unix_time(local).substr(0, 5)
	if day == today:
		return "Today " + clock
	if day == today - 1:
		return "Yesterday " + clock
	return Time.get_date_string_from_unix_time(local) + " " + clock


## The save's preview picture (Factorio's preview.jpg), or null.
static func preview(path: String) -> Texture2D:
	var zip := ZIPReader.new()
	if zip.open(path) != OK:
		return null
	var texture: Texture2D = null
	for file in zip.get_files():
		if file.get_file() == "preview.jpg" and file.count("/") <= 1:
			var image := Image.new()
			if image.load_jpg_from_buffer(zip.read_file(file)) == OK:
				texture = ImageTexture.create_from_image(image)
			break
	zip.close()
	return texture


## A name usable as a file name: Factorio's own save names allow letters, digits, spaces, - _ .
static func clean_name(name: String) -> String:
	var nat := _native()
	if nat != null:
		return str(nat.call("saves_clean_name", name))
	var out := ""
	for ch in name.strip_edges():
		if ch.is_valid_identifier() or ch.is_valid_int() or ch in " -_.()":
			out += ch
		elif ch.unicode_at(0) > 127:
			out += ch
	return out.strip_edges().trim_suffix(".zip")


## A path in the server's saves for this name that isn't taken ("name", "name (2)", ...).
static func free_path(name: String) -> String:
	var dir := Paths.saves_dir()
	var path := dir.path_join(name + ".zip")
	var n := 2
	while FileAccess.file_exists(path):
		path = dir.path_join("%s (%d).zip" % [name, n])
		n += 1
	return path


## Copies a save from outside the server's folder (Factorio's, a download's) into the server's
## saves; the copy's path, or "" on failure. A copy of the same name that is still the same file
## (not played since) is used again instead of making "name (2)".
static func copy_to_server(path: String) -> String:
	DirAccess.make_dir_recursive_absolute(Paths.saves_dir())
	var same := Paths.saves_dir().path_join(path.get_file())
	if FileAccess.file_exists(same) and _size(same) == _size(path) and FileAccess.get_md5(same) == FileAccess.get_md5(path):
		return same
	for i in 50:
		var target := free_path(path.get_file().get_basename())
		if SafeFile.copy(path, target) == "":
			return target
		if not FileAccess.file_exists(target):
			break  # (else another save has just taken that name)
	return ""


## Moves a server save to the recycle bin (so a mistaken delete can be undone there).
static func delete(path: String) -> bool:
	return OS.move_to_trash(path) == OK


## True for Factorio's reserved autosave names (_autosave1, _autosave-platform-..., _autosave1 (2),
## etc.; Factorio 0.18.26+ / 2.1 disallows saving over or creating saves beginning with "_autosave").
static func is_autosave_name(save_name: String) -> bool:
	return save_name.strip_edges().get_file().get_basename().to_lower().begins_with("_autosave")


## Strips the " (2)" copy suffix copy_to_server() adds when a name is already taken.
static func _strip_copy_suffix(base: String) -> String:
	var re := RegEx.create_from_string("^(.+) \\(\\d+\\)$")
	var m := re.search(base)
	return m.get_string(1) if m != null else base


static func _origins_path(data_dir := "") -> String:
	var dir := data_dir if data_dir != "" else Paths.server_data_dir()
	return dir.path_join(ORIGINS_FILE)


static func _read_origins(data_dir := "") -> Dictionary:
	var empty := {"by_path": {}, "by_name": {}}
	var p := _origins_path(data_dir)
	SafeFile.settle()  # (an autosave's may still be on its way: server_launcher.gd record_autosave)
	var d := SafeFile.read_json(p)
	if d.is_empty():
		return empty
	if not (d.get("by_path") is Dictionary):
		d["by_path"] = {}
	if not (d.get("by_name") is Dictionary):
		d["by_name"] = {}
	return d


static func _prune_origins(bucket: Dictionary) -> void:
	if bucket.size() <= ORIGINS_MAX:
		return
	var pairs: Array = []
	for k in bucket.keys():
		var e: Variant = bucket[k]
		var at := int(e.get("at", 0)) if e is Dictionary else 0
		pairs.append([at, str(k)])
	var oldest_first := func(a: Array, b: Array) -> bool:
		return int(a[0]) < int(b[0])
	pairs.sort_custom(oldest_first)
	var drop := bucket.size() - ORIGINS_MAX
	for i in drop:
		bucket.erase(pairs[i][1])


## Records which save `autosave_path` was made from (Q24), keyed by normalised path and by
## basename + file size so copies (copy_to_server) still recognise their origin without matching an
## unrelated autosave from another playthrough. `origin_sum`: that save as Zenith last saw it (save_files.gd).
static func record_autosave_origin(autosave_path: String, origin_name: String, origin_path := "", data_dir := "", origin_sum := "") -> void:
	if autosave_path == "" or not is_autosave_name(autosave_path):
		return
	var clean := clean_name(origin_name)
	if clean == "" or is_autosave_name(clean):
		return
	var size := _size(autosave_path) if FileAccess.file_exists(autosave_path) else 0
	var mtime := FileAccess.get_modified_time(autosave_path) if FileAccess.file_exists(autosave_path) else 0
	var norm_path := autosave_path.replace("\\", "/").simplify_path().to_lower()
	var base_key := autosave_path.get_file().get_basename().to_lower()
	var entry := {
		"origin": clean,
		"origin_path": origin_path.replace("\\", "/").simplify_path() if origin_path != "" else "",
		"size": size,
		"modified": mtime,
		"at": int(Time.get_unix_time_from_system()),
	}
	if origin_sum != "":
		entry["origin_sum"] = origin_sum
	SafeFile.change_note(_origins_path(data_dir), func(data: Dictionary) -> bool:
		for at: Array in [["by_path", norm_path], ["by_name", base_key]]:
			var bucket: Dictionary = data[at[0]] if data.get(at[0]) is Dictionary else {}
			bucket[at[1]] = entry
			_prune_origins(bucket)
			data[at[0]] = bucket
		return true, "which world your autosaves are of")


## The save `from` is `to` now, in `data` (the file's contents): its autosaves are still its own. They stand under a key of its own:
## Zenith up to 0.3.3 and a copy mode save an autosave's world under its name in Zenith's folder, where a new world may have it.
## `before` (unix): one written down later is of a world that got the old name since. Whether anything changed.
static func move_origins(data: Dictionary, from: String, to: String, before := INF) -> bool:
	var changed := false
	for bucket: String in ["by_path", "by_name"]:
		for e: Variant in data[bucket].values() if data.get(bucket) is Dictionary else []:
			if not e is Dictionary or norm(str(e.get("moved_to", e.get("origin_path", "")))) != norm(from) or float(e.get("at", 0)) > before:
				continue
			var own := norm(to).begins_with(norm(Paths.saves_dir()) + "/")
			var path := to.replace("\\", "/").simplify_path()
			var name := clean_name(to.get_file().get_basename())
			e["origin_path"] = path if own else ""
			e["origin"] = name if own else ""
			if own:
				e.erase("moved_to")
				e.erase("moved_name")
			else:
				e["moved_to"] = path
				e["moved_name"] = name
			changed = true
	return changed


## Whether this autosave is recorded as it is now. (Recorded again later, it would seem to be of a save made since.)
static func autosave_recorded(autosave_path: String, data_dir := "") -> bool:
	var by_path: Dictionary = _read_origins(data_dir)["by_path"]
	var e: Variant = by_path.get(autosave_path.replace("\\", "/").simplify_path().to_lower())
	return e is Dictionary and int(e.get("size", -1)) == _size(autosave_path) and int(e.get("modified", -1)) == FileAccess.get_modified_time(autosave_path)


## When the autosave was made (its file's time). A copy of it has a time of its own, so the record of it says.
static func autosave_made(autosave_path: String, data_dir := "") -> int:
	var data := _read_origins(data_dir)
	var size := _size(autosave_path) if FileAccess.file_exists(autosave_path) else 0
	var base := autosave_path.get_file().get_basename().to_lower()
	var known: Array = [data["by_path"].get(autosave_path.replace("\\", "/").simplify_path().to_lower()),
		data["by_name"].get(base), data["by_name"].get(_strip_copy_suffix(base))]
	for e: Variant in known:
		if e is Dictionary and int(e.get("size", -1)) == size and int(e.get("modified", 0)) > 0:
			return int(e["modified"])
	return int(FileAccess.get_modified_time(autosave_path))


static func _origin(name: String, entry: Dictionary) -> Dictionary:
	var out := {"name": name, "path": str(entry.get("moved_to", entry.get("origin_path", "")))}
	if entry.has("origin_sum"):
		out["sum"] = str(entry["origin_sum"])
	return out


## Looks up the original save an autosave was made from (Q24): {"name", "path"} when known and its
## file size still matches, else {}.
static func lookup_autosave_origin(autosave_path: String, data_dir := "") -> Dictionary:
	if autosave_path == "" or not is_autosave_name(autosave_path):
		return {}
	var data := _read_origins(data_dir)
	var size := _size(autosave_path) if FileAccess.file_exists(autosave_path) else 0
	var norm_path := autosave_path.replace("\\", "/").simplify_path().to_lower()
	var by_path: Dictionary = data["by_path"]
	if by_path.has(norm_path) and by_path[norm_path] is Dictionary:
		var e: Dictionary = by_path[norm_path]
		var origin := str(e.get("moved_name", e.get("origin", "")))
		var esize := int(e.get("size", 0))
		if origin != "" and not is_autosave_name(origin) and (size == 0 or esize == 0 or esize == size):
			return _origin(origin, e)
	var by_name: Dictionary = data["by_name"]
	var base := autosave_path.get_file().get_basename().to_lower()
	var stripped := _strip_copy_suffix(base)
	for key in ([base] if base == stripped else [base, stripped]):
		if by_name.has(key) and by_name[key] is Dictionary:
			var e: Dictionary = by_name[key]
			var origin := str(e.get("moved_name", e.get("origin", "")))
			var esize := int(e.get("size", 0))
			if origin != "" and not is_autosave_name(origin) and size > 0 and esize == size:
				return _origin(origin, e)
	return {}
