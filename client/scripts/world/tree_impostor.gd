extends RefCounted
## Tree impostors (`--tree-impostor-atlas=on`, off by default): pictures of our own tree models from
## VIEWS sides, made once per model (FarBakeNative.impostor, on the far bake's job) and kept on disk, then
## held in two texture arrays (colour and view-space normal) that far merged chunks draw as quads
## (far_chunks.gd, shaders/far_tree_impostor.gdshader). Only model meshes with a leaf surface get here:
## never a picture from Factorio's files (a card stand-in is no mergeable mesh).
## Nothing is shipped: the cache is `user://tree-impostor-cache/`, keyed by everything the picture is made
## from, so another pack, quality or colour setting makes its own.

const Switches := preload("res://scripts/switches.gd")
const SafeDelete := preload("res://scripts/safe_delete.gd")

const VERSION := 1
const VIEWS := 8
const TILE := 64
## Models the atlas holds; past it a tree keeps its puffs. 96 x 8 x 64 x 64 x 4 bytes x 2 arrays x 4/3 = 34 MB.
const SLOTS := 96
const DISK_MAX_BYTES := 64 * 1024 * 1024

static var active := Switches.value("--tree-impostor-atlas", "off") == "on"
static var cache_dir := "user://tree-impostor-cache"

static var _slots := {}  # key -> first layer
static var _color: Texture2DArray
static var _normal: Texture2DArray
static var _failed := false
static var _pruned := false
static var _prune_mutex := Mutex.new()


static func enabled() -> bool:
	return active and not _failed


## The pictures of a model from its bake surfaces (far_chunks.gd Bake): {key, color, normal, center_y, half,
## cached}, or {}. `native` is a FarBakeNative. Safe on a job thread.
static func bake(surfaces: Array, crown_surfaces: Array, native: Object) -> Dictionary:
	if native == null or not native.has_method(&"impostor_version"):
		return {}
	_prune()
	var key := key_of(surfaces, crown_surfaces, String(native.call("impostor_version")))
	var path := cache_dir.path_join(key + ".zti")
	var kept := _read(path, key)
	if not kept.is_empty():
		return kept
	var made: Dictionary = native.call("impostor", surfaces, crown_surfaces, VIEWS, TILE)
	if made.is_empty():
		return {}
	made["key"] = key
	made["cached"] = false
	_write(path, made)
	return made


## Everything the picture is made from, as a file name.
static func key_of(surfaces: Array, crown_surfaces: Array, baker: String) -> String:
	var md5 := HashingContext.new()
	md5.start(HashingContext.HASH_MD5)
	md5.update(var_to_bytes([VERSION, VIEWS, TILE, baker]))
	for list: Array in [surfaces, crown_surfaces]:
		md5.update(var_to_bytes(list.size()))
		for s: Array in list:
			var params: Array = []
			for p: Dictionary in s[5]:
				var copy := p.duplicate()
				if copy.has("tex"):
					var image: Image = copy["tex"]
					copy["tex"] = [image.get_width(), image.get_height(), image.get_data()]
				params.append(copy)
			var rest: Array = [s[0], s[1], s[2], s[3], s[4], params, s[6], s[7]]
			if s.size() > 8:
				rest.append(s[8])
			md5.update(var_to_bytes(rest))
	return md5.finish().hex_encode()


static func _read(path: String, key: String) -> Dictionary:
	if not FileAccess.file_exists(path):
		return {}
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null or f.get_length() > 4 * 1024 * 1024:
		return {}
	var data: Variant = f.get_var()
	if not (data is Array) or (data as Array).size() != 6:
		return {}
	var a: Array = data
	var full := VIEWS * TILE * TILE * 4
	if not (a[0] is int and int(a[0]) == VERSION and a[1] is String and String(a[1]) == key
			and a[2] is PackedByteArray and a[3] is PackedByteArray and a[4] is float and a[5] is float):
		return {}
	var color := (a[2] as PackedByteArray).decompress(full, FileAccess.COMPRESSION_ZSTD)
	var normal := (a[3] as PackedByteArray).decompress(full, FileAccess.COMPRESSION_ZSTD)
	if color.size() != full or normal.size() != full:
		return {}
	return {"key": key, "color": color, "normal": normal, "center_y": a[4], "half": a[5], "cached": true}


static func _write(path: String, made: Dictionary) -> void:
	var tmp := "%s.%d.tmp" % [path, OS.get_thread_caller_id()]
	var f := FileAccess.open(tmp, FileAccess.WRITE)
	if f == null:
		return
	f.store_var([VERSION, made["key"], (made["color"] as PackedByteArray).compress(FileAccess.COMPRESSION_ZSTD),
		(made["normal"] as PackedByteArray).compress(FileAccess.COMPRESSION_ZSTD), float(made["center_y"]), float(made["half"])])
	f.close()
	if DirAccess.rename_absolute(tmp, path) != OK:
		DirAccess.remove_absolute(tmp)


## Once a session, before the first read: the folder made, half-written files (.tmp) removed, and the
## oldest pictures removed past DISK_MAX_BYTES.
static func _prune() -> void:
	_prune_mutex.lock()
	if not _pruned:
		_pruned = true
		DirAccess.make_dir_recursive_absolute(cache_dir)
		var files: Array = []
		var total := 0
		for file_name in DirAccess.get_files_at(cache_dir):
			var at := cache_dir.path_join(file_name)
			if SafeDelete.is_link(ProjectSettings.globalize_path(at)):
				continue
			if file_name.ends_with(".tmp"):
				DirAccess.remove_absolute(at)
				continue
			if not file_name.ends_with(".zti"):
				continue
			var f := FileAccess.open(at, FileAccess.READ)
			if f == null:
				continue
			files.append([FileAccess.get_modified_time(at), at, f.get_length()])
			total += int(f.get_length())
			f.close()
		files.sort_custom(func(a: Array, b: Array) -> bool: return a[0] < b[0])
		for entry: Array in files:
			if total <= DISK_MAX_BYTES:
				break
			if DirAccess.remove_absolute(entry[1]) == OK:
				total -= int(entry[2])
	_prune_mutex.unlock()


## Puts a model's pictures in the atlas (main thread): its first layer, or -1 (empty, full or no arrays).
static func put(made: Dictionary) -> int:
	if made.is_empty() or _failed:
		return -1
	var key: String = made["key"]
	if _slots.has(key):
		return _slots[key]
	if _slots.size() >= SLOTS or not _ensure_arrays():
		return -1
	var first := _slots.size() * VIEWS
	var one := TILE * TILE * 4
	for v in VIEWS:
		for pair: Array in [[_color, made["color"]], [_normal, made["normal"]]]:
			var bytes: PackedByteArray = (pair[1] as PackedByteArray).slice(v * one, (v + 1) * one)
			var image := Image.create_from_data(TILE, TILE, false, Image.FORMAT_RGBA8, bytes)
			image.generate_mipmaps()
			(pair[0] as Texture2DArray).update_layer(image, first + v)
	_slots[key] = first
	return first


static func _ensure_arrays() -> bool:
	if _color != null:
		return true
	var blank := Image.create_empty(TILE, TILE, true, Image.FORMAT_RGBA8)
	var list: Array[Image] = []
	list.resize(SLOTS * VIEWS)
	list.fill(blank)
	var color := Texture2DArray.new()
	var normal := Texture2DArray.new()
	if color.create_from_images(list) != OK or normal.create_from_images(list) != OK:
		_failed = true  # (too many layers for this GPU: puffs, as with the switch off)
		return false
	_color = color
	_normal = normal
	return true


static func color_array() -> Texture2DArray:
	_ensure_arrays()
	return _color


static func normal_array() -> Texture2DArray:
	_ensure_arrays()
	return _normal
