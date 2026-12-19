extends RefCounted
## The saves the world selection lists: the server's (server/saves/*.zip), in a checkout also those
## of Zenith's downloads in the user folder (Paths.download_saves_dir()), and Factorio's own
## (%APPDATA%\Factorio\saves). Saves from outside the server's folder are loaded as a copy, so the
## original is never touched. Factorio's saves carry a preview.jpg inside the zip; the headless
## server's don't.

const Paths := preload("res://scripts/menu/paths.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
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
## checkout), then Factorio's own.
static func roots() -> Array:
	var out: Array = [["server", Paths.saves_dir()]]
	var downloads := Paths.download_saves_dir()
	if downloads != "":
		out.append(["zenith", downloads])
	var own := Paths.factorio_saves_dir()
	if own != "":
		out.append(["factorio", own])
	return out


## One folder of a root as the load screen shows it, as Factorio's does (issue #3): its folders
## first, by name, each {"folder": true, "path", "name", "source"}, then its saves, newest first.
static func entries(source: String, dir: String) -> Array:
	var folders: Array = []
	if DirAccess.dir_exists_absolute(dir):
		for sub in DirAccess.get_directories_at(dir):
			if not sub.begins_with("."):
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
	var target := free_path(path.get_file().get_basename())
	return target if DirAccess.copy_absolute(path, target) == OK else ""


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
	if not FileAccess.file_exists(p):
		return empty
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(p))
	if not (parsed is Dictionary):
		return empty
	var d: Dictionary = parsed
	if not (d.get("by_path") is Dictionary):
		d["by_path"] = {}
	if not (d.get("by_name") is Dictionary):
		d["by_name"] = {}
	return d


static func _write_origins(data: Dictionary, data_dir := "") -> void:
	var p := _origins_path(data_dir)
	DirAccess.make_dir_recursive_absolute(p.get_base_dir())
	var f := FileAccess.open(p, FileAccess.WRITE)
	if f != null:
		f.store_string(JSON.stringify(data, "  "))
		f.close()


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
## unrelated autosave from another playthrough.
static func record_autosave_origin(autosave_path: String, origin_name: String, origin_path := "", data_dir := "") -> void:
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
	var data := _read_origins(data_dir)
	var by_path: Dictionary = data["by_path"]
	var by_name: Dictionary = data["by_name"]
	by_path[norm_path] = entry
	by_name[base_key] = entry
	_prune_origins(by_path)
	_prune_origins(by_name)
	_write_origins(data, data_dir)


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
		var origin := str(e.get("origin", ""))
		var esize := int(e.get("size", 0))
		if origin != "" and not is_autosave_name(origin) and (size == 0 or esize == 0 or esize == size):
			return {"name": origin, "path": str(e.get("origin_path", ""))}
	var by_name: Dictionary = data["by_name"]
	var base := autosave_path.get_file().get_basename().to_lower()
	var stripped := _strip_copy_suffix(base)
	for key in ([base] if base == stripped else [base, stripped]):
		if by_name.has(key) and by_name[key] is Dictionary:
			var e: Dictionary = by_name[key]
			var origin := str(e.get("origin", ""))
			var esize := int(e.get("size", 0))
			if origin != "" and not is_autosave_name(origin) and size > 0 and esize == size:
				return {"name": origin, "path": str(e.get("origin_path", ""))}
	return {}
