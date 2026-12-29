extends RefCounted
## The one reader of a model's file (.glb or .gltf): the buildings' (model_library.gd Load), the items'
## (item_models.gd) and the character's (character_gltf.gd). Godot's glTF reader gets bytes only, never a
## path: what a model keeps in files of its own (.bin buffers, pictures) is read here and handed over
## inside those bytes, as data. Such a file has to be beside the model or in a folder below it (no link), by
## the rule a zip's entries go by (model_packs.gd safe_entry), and a picture has to be a PNG, JPEG, WebP or
## KTX2 by its first bytes, whatever its name ends in. A picture that isn't is left out, as a missing
## one always was: the rest of the model loads, and one line in the log names the pack, the model and
## the file. A model without its .bin can't be read at all.
##
## A model with everything inside (every one in Zenith's own packs) goes to Godot's reader byte for byte.
##
## Before that every file is checked (_sound): that reader takes a file's own word for its sizes, its numbers and
## what belongs to what. A damaged model is left out with one line in the log, and the next pack with one
## draws it (model_packs.gd leave_out).

const ModelPacks := preload("res://scripts/world/model_packs.gd")
const ModelTextures := preload("res://scripts/world/model_textures.gd")
const SafeDelete := preload("res://scripts/safe_delete.gd")  # is_link

const GLB_MAGIC := 0x46546C67
const CHUNK_BIN := 0x004E4942
const INT_MAX := 0x7FFFFFFF
## The most a model may hold with its files (the largest model in the Zenith pack is 43 MB).
const WHOLE_MAX := 512 << 20
## A picture's first bytes (hex) -> [its mime type, the extension Godot's reader needs in use for it].
const PICTURES := {
	"89504e470d0a1a0a": ["image/png", ""],
	"ffd8ff": ["image/jpeg", ""],
	"ab4b5458203230bb0d0a1a0a": ["image/ktx2", "KHR_texture_basisu"],
}
## In place of a picture left out: no bytes, which Godot's reader keeps as "no texture".
const NO_PICTURE := "data:image/png;base64,"
const NAME_SHOWN := 80


## Reads the model at `path` into `state` with `doc`, as GLTFDocument.append_from_file does. `glb`: the file as
## model_textures.gd read_glb read it (made whole here, see there); {} reads it here and names the scene
## after the file, as append_from_file does. Without `pictures`, each is a stand-in (strip_pictures) and no
## texture is made. Worker-thread safe.
static func append(doc: GLTFDocument, state: GLTFState, path: String, glb := {}, pictures := true) -> Error:
	var read: Dictionary = glb
	if read.is_empty():
		state.filename = path.get_file().get_basename()
		read = _read(path)
		if read.is_empty():
			left_out(path, "it can't be read")
	if read.is_empty() or not whole(path, read):
		return ERR_FILE_CORRUPT
	if not pictures:
		state.handle_binary_image = GLTFState.HANDLE_BINARY_DISCARD_TEXTURES
	var bytes: PackedByteArray = read["bytes"] if pictures else ModelTextures.strip_pictures(read)
	# No base path: Godot's reader opens no file without one.
	var err := doc.append_from_buffer(bytes, "", state) if not bytes.is_empty() else ERR_FILE_CORRUPT
	if err != OK:
		left_out(path, "Zenith can't read it")
	return err


## Puts what the model keeps in files of its own inside `glb` (the model as read_glb read it), in place: it is
## one .glb then, its files' bytes behind its own binary chunk, all of it buffer 0. Nothing to do for a model
## with everything inside, or for {}, unless gltf_check gives another text for it. False when a buffer can't be read,
## a part of one is outside it or the model is damaged; asked once for each `glb`.
static func whole(path: String, glb: Dictionary) -> bool:
	if glb.is_empty():
		return true
	if glb.has("sound"):
		return bool(glb["sound"])
	var ok := true
	if _names_any(glb["doc"], "buffers") or _names_any(glb["doc"], "images"):
		var bytes := _whole(path, glb)
		var made := ModelTextures.parse_glb(bytes) if not bytes.is_empty() else {}
		glb.merge(made, true)
		ok = not made.is_empty()
	glb["sound"] = ok and _sound(path, glb)
	return bool(glb["sound"])


## Whether the native library finds nothing wrong with the model (model_check_native.cpp), with a line in the log
## when it does. Without the library every model is taken as it is, which the log says once.
static func _sound(path: String, glb: Dictionary) -> bool:
	var native := ModelTextures._nat()
	if native == null or not native.has_method(&"gltf_check"):
		_say_unchecked()
		return true
	var said: Dictionary = native.call(&"gltf_check", glb["doc"], glb["bytes"], int(glb["bin_at"]), int(glb["bin_len"]))
	if said["problem"] != "":
		left_out(path, "it is damaged (%s)" % said["problem"])
		return false
	if said.has("doc"):  # the same model, quicker to read or without the parts of clips that aren't shown
		var chunk := (glb["bytes"] as PackedByteArray).slice(int(glb["bin_at"]) - 8) if int(glb["bin_at"]) >= 8 else PackedByteArray()
		glb.merge(ModelTextures.parse_glb(ModelTextures.glb_bytes(said["doc"], chunk)), true)
	return true


## The file as read_glb gives it, a .gltf too ("bin_at" -1), told apart as Godot's reader does: by the first
## bytes, not the name. {} when it is neither.
static func _read(path: String) -> Dictionary:
	var bytes := FileAccess.get_file_as_bytes(path)
	if bytes.size() >= 4 and bytes.decode_u32(0) == GLB_MAGIC:
		return ModelTextures.parse_glb(bytes)
	var json := JSON.new()
	if bytes.is_empty() or json.parse(bytes.get_string_from_utf8()) != OK or not json.data is Dictionary:
		return {}
	return {"bytes": bytes, "doc": json.data, "bin_at": -1, "bin_len": 0}


static func _names_any(doc: Dictionary, key: String) -> bool:
	for part: Variant in _list(doc, key):
		if _names(part):
			return true
	return false


## Whether a buffer or picture of the model's JSON is a file of its own.
static func _names(part: Variant) -> bool:
	return part is Dictionary and (part as Dictionary).has("uri") and not str(part["uri"]).begins_with("data:")


static func _list(doc: Dictionary, key: String) -> Array:
	var v: Variant = doc.get(key)
	return v if v is Array else []


## whole()'s .glb; empty when it can't be made.
static func _whole(path: String, glb: Dictionary) -> PackedByteArray:
	var doc: Dictionary = (glb["doc"] as Dictionary).duplicate()
	var chunk := PackedByteArray()
	if int(glb["bin_at"]) >= 0:
		chunk = (glb["bytes"] as PackedByteArray).slice(int(glb["bin_at"]), int(glb["bin_at"]) + int(glb["bin_len"]))
	var own := chunk.size()
	var held := {}  # the files in the chunk (_put)
	var buffers: Array = [{}]  # buffer 0, then those kept as they are
	var places: Array = []  # per buffer of the file: [its new index, where it starts there, its size (-1: kept)]
	for part: Variant in _list(doc, "buffers"):
		if _names(part):
			var at := _put(path, part["uri"], chunk, held, false)
			if at.is_empty():
				return PackedByteArray()
			places.append([0, at[0], at[1]])
		elif places.is_empty() and own > 0 and part is Dictionary and not (part as Dictionary).has("uri"):
			places.append([0, 0, own])
		else:
			places.append([buffers.size(), 0, -1])
			buffers.append(part)
	var views: Array = []
	for part: Variant in _list(doc, "bufferViews"):
		var view: Variant = _moved(part, places)
		if view == null:
			_note(path, "a buffer view", "is outside its buffer")
			return PackedByteArray()
		views.append(view)
	if doc.has("images"):
		doc["images"] = _pictures(path, doc, views, chunk, held)
	if chunk.is_empty():
		chunk.append(0)
	buffers[0] = {"byteLength": chunk.size()}
	doc["buffers"] = buffers
	if doc.has("bufferViews") or not views.is_empty():
		doc["bufferViews"] = views
	_pad(chunk)
	var head := PackedByteArray()
	head.resize(8)
	head.encode_u32(0, chunk.size())
	head.encode_u32(4, CHUNK_BIN)
	return ModelTextures.glb_bytes(doc, head + chunk)


## The model's pictures, each one in a file of its own now a view of `chunk` (added to `views`) or NO_PICTURE.
static func _pictures(path: String, doc: Dictionary, views: Array, chunk: PackedByteArray, held: Dictionary) -> Array:
	var out: Array = []
	for part: Variant in _list(doc, "images"):
		if not _names(part):
			out.append(part)
			continue
		var pic: Dictionary = (part as Dictionary).duplicate()
		out.append(pic)
		pic.erase("uri")
		if pic.has("bufferView") and pic.has("mimeType"):
			continue  # inside too
		pic.erase("bufferView")
		var at := _put(path, part["uri"], chunk, held, true)
		if at.is_empty():
			pic["uri"] = NO_PICTURE
			continue
		pic["bufferView"] = views.size()
		pic["mimeType"] = at[2]
		views.append({"buffer": 0, "byteOffset": at[0], "byteLength": at[1]})
		if at[3] != "" and not at[3] in _list(doc, "extensionsUsed"):
			doc["extensionsUsed"] = _list(doc, "extensionsUsed") + [at[3]]
	return out


## A buffer view for the buffers' new places; null when it is outside a buffer now in buffer 0.
static func _moved(part: Variant, places: Array) -> Variant:
	if not part is Dictionary:
		return part
	var at := _number((part as Dictionary).get("buffer"), -1)
	if at < 0 or at >= places.size():
		return null
	var place: Array = places[at]
	var view: Dictionary = (part as Dictionary).duplicate()
	view["buffer"] = place[0]
	if int(place[2]) >= 0:
		var from := _number(view.get("byteOffset", 0), -1)
		var size := _number(view.get("byteLength"), -1)
		if from < 0 or size < 0 or from + size > int(place[2]):
			return null
		view["byteOffset"] = int(place[1]) + from
	return view


## A whole number of the JSON, `other` for anything else.
static func _number(v: Variant, other: int) -> int:
	return int(v) if (v is float or v is int) and v >= 0 and v <= INT_MAX else other


static func _pad(chunk: PackedByteArray) -> void:
	while chunk.size() % 4 != 0:
		chunk.append(0)


## PICTURES' entry for a picture's first 12 bytes, [] when they are none of them.
static func _picture_kind(first: PackedByteArray) -> Array:
	var head := first.hex_encode()
	for magic: String in PICTURES:
		if head.begins_with(magic):
			return PICTURES[magic]
	# "RIFF", a size, "WEBP".
	if head.begins_with("52494646") and head.ends_with("57454250") and head.length() == 24:
		return ["image/webp", ModelTextures.WEBP_EXT]
	return []


## Puts a file the model at `path` names behind `chunk`, on a multiple of 4 and once however often it is named
## (`held`): [where it starts, its size, and of a picture its mime type and extension (PICTURES)]. [], with a
## line in the log, when it isn't a file beside the model or below it, can't be read or isn't a picture.
static func _put(path: String, uri: Variant, chunk: PackedByteArray, held: Dictionary, picture: bool) -> Array:
	var rel := ModelPacks.safe_entry((uri as String).uri_file_decode()) if uri is String else ""
	if rel == "":
		_note(path, uri, "isn't a file in the model's own folder")
		return []
	rel = rel.simplify_path()
	var key := [rel, picture]
	if held.has(key):
		return held[key]
	held[key] = []
	var at := path.get_base_dir()
	for piece in rel.split("/"):
		at = at.path_join(piece)
		if SafeDelete.is_link(at):
			_note(path, uri, "is a link or behind one")
			return []
	var f := FileAccess.open(at, FileAccess.READ)
	var size := f.get_length() if f != null else 0
	if size == 0 or size > WHOLE_MAX - chunk.size():
		_note(path, uri, "isn't there, or is empty" if size == 0 else "is too big")
		return []
	var kind := _picture_kind(f.get_buffer(12)) if picture else ["", ""]
	if kind.is_empty():
		_note(path, uri, "isn't a PNG, JPEG, WebP or KTX2 picture")
		return []
	f.seek(0)
	var data := f.get_buffer(size)
	_pad(chunk)
	held[key] = [chunk.size(), data.size(), kind[0], kind[1]]
	chunk.append_array(data)
	return held[key]


static func _note(path: String, what: Variant, why: String) -> void:
	push_warning("[models] %s: %s in %s left out: it %s" % [_shown(_pack_name(path)), _shown(str(what)), _shown(path.get_file()), why])


static var _unchecked_said := false
static var _unchecked_mutex := Mutex.new()


## Any thread.
static func _say_unchecked() -> void:
	_unchecked_mutex.lock()
	var first := not _unchecked_said
	_unchecked_said = true
	_unchecked_mutex.unlock()
	if first:
		push_warning("[models] model files aren't checked for damage: this run has no native library, or an older one")


## The line in the log for a model that isn't used.
static func left_out(path: String, why: String) -> void:
	push_warning("[models] %s: %s left out: %s" % [_shown(_pack_name(path)), _shown(path.get_file()), why])


static func _pack_name(path: String) -> String:
	var pack := ModelPacks.pack_of(path)
	return ModelPacks.where(pack) if not pack.is_empty() else path.get_base_dir().get_file()


## A name as the log shows it: its start, on one line, without characters that steer a terminal or the text's direction.
static func _shown(text: String) -> String:
	var out := ""
	for c in text.left(NAME_SHOWN):
		var u := c.unicode_at(0)
		out += "?" if u < 32 or (u >= 0x7F and u < 0xA0) or (u >= 0x200B and u < 0x2010) or (u >= 0x2028 and u < 0x202F) or (u >= 0x2060 and u < 0x2070) else c
	return out
