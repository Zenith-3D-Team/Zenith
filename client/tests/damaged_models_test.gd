extends SceneTree
## Damaged model files (.glb) are refused before Godot's glTF reader gets them (model_file.gd whole(), the native
## library's gltf_check), with one line in the log, and the next pack's model is drawn:
## - each kind of damage through each reader: the buildings', the items' and the character's, and through a folder
##   pack, a zip pack, an add-on's pack and a built-in one, and a decorative's;
## - without the native library models are read unchecked, which the log says once;
## - a sound file of each shape the check knows (bones, clips, sparse and strided data, shapes that move) is read;
## - every model of Zenith's own packs passes, and with `-- --models-zip=<zip>` every one of that pack.
##   godot --headless --audio-driver Dummy --path client -s res://tests/damaged_models_test.gd
## One case alone, in a process of its own: -- --one=<kind> --reader=building|item|character
## --pack=folder|zip|addon|builtin (its line starts with RESULT). `--list` prints the kinds.

const ModelFile := preload("res://scripts/world/model_file.gd")
const ModelTextures := preload("res://scripts/world/model_textures.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const ModelPacks := preload("res://scripts/world/model_packs.gd")
const ItemModels := preload("res://scripts/world/item_models.gd")
const Decoratives := preload("res://scripts/world/decoratives.gd")
const CharacterGltf := preload("res://scripts/player/character_gltf.gd")
const Avatar := preload("res://scripts/player/avatar.gd")
const TestEnv := preload("res://tests/test_env.gd")

const READERS := ["building", "item", "character"]
const PACKS := ["folder", "zip", "addon", "builtin"]
const BUILDING := "beacon"
const ITEM := "iron-plate"
## In front of the pack below it by name; `model packs` are read top first.
const TOP := "A damaged"
const BELOW := "B sound"
const RES_FILE := "res://tests/damaged-model.glb"  # a built-in pack's model, while its case runs
const CHARACTER := "character"
const DECORATIVE := "sample-rock"
## What the reader takes in its stride: a picture left out alone, data it doesn't read, a corner that is no number.
const DRAWN := ["no-such-picture", "no-such-texture", "picture-damaged", "view-longer-than-data", "places-not-numbers",
	"bones-past-the-skin", "only-joints_0-weights_0-joints_2-weights_2"]
## Kind -> what the line in the log says of it, for those a rule or limit of their own is for.
const WHY := {
	"tower-of-nodes": "too many deep", "thousands-of-clips": "animations, at most", "long-clips": "more keys than", "sparse-by-thousands": "more numbers than",
	"pictures-too-large": "more than 16 pictures of 4096 x 4096", "picture-drawn-over": "more than 16 pictures", "picture-view-outside": "picture 0 is outside",
	"picture-of-another-kind": "picture 2 isn't a PNG", "picture-of-no-kind": "picture 2 isn't a PNG", "picture-without-its-frame": "picture 2 isn't a PNG",
	"picture-without-its-frame-or-losses": "picture 2 isn't a PNG", "picture-in-an-unknown-frame": "picture 2 isn't a PNG",
	"picture-without-its-frame-by-an-extension": "picture 2 isn't a PNG", "picture-without-data": "picture 0 has no data",
	"pictures-made-anew-after-one-without-data": "picture 0 has no data", "picture-that-unpacks-to-more": "more than 16 pictures",
	"small-picture-fetched-for-each-material": "pbrSpecularGlossiness have more pixels", "picture-fetched-for-each-material": "pbrSpecularGlossiness have more pixels", "pictures-made-anew": "pbrSpecularGlossiness have more pixels", "pictures-made-anew-of-half-a-place": "pbrSpecularGlossiness have more pixels", "parts-by-thousands": "more than 2500 parts",
	"materials-by-thousands": "more keys than", "weights-between-keys-by-thousands": "more keys than", "weights-of-many-keys": "more keys than",
	"draws-by-thousands": "it draws more than", "bones-by-thousands": "more bones than", "shapes-by-thousands": "shapes have more corners",
	"single-root-on-bones": "single root is a mesh", "bones-beside-a-single-root": "isn't under the single root", "bone-twice": "in it twice", "skin-without-bones": "it has no bones",
	"no-such-skeleton": "it has no bones", "scene-of-a-child": "is in it already", "scene-of-one-twice": "is in it already", "parts-of-other-shapes": "different numbers of shapes",
	"shape-of-a-list-it-lacks": "shape 0 doesn't fit", "clip-times-written-over": "keys that aren't there", "stride-not-of-four": "outside the data",
	"no-such-light": "node 1 has a part", "extension-without-rules": "OMI_collider",
	"weights-short": "don't fit their times", "weights-short-by-pointer": "don't fit their times", "weights-past-32-bits": "don't fit their times",
	"weights-of-three-numbers": "don't fit their times", "weights-of-no-shapes": "something that isn't there", "weights-of-no-mesh": "something that isn't there",
	"places-short-by-pointer": "don't fit their times", "turns-of-three-numbers-by-pointer": "don't fit their times", "matrix-of-four-numbers-by-pointer": "don't fit their times",
}
## What a clip may point at in the box with two shapes -> the kind of its values.
const POINTERS := {
	"/nodes/1/translation": "VEC3", "/nodes/1/scale": "VEC3", "/nodes/0/rotation": "VEC4", "/nodes/0/matrix": "MAT4", "/nodes/1/weights/1": "SCALAR",
	"/nodes/1/extensions/KHR_node_visibility/visible": "SCALAR",
	"/materials/0/alphaCutoff": "SCALAR", "/materials/0/emissiveFactor": "VEC3", "/materials/0/extensions/KHR_materials_emissive_strength/emissiveStrength": "SCALAR",
	"/materials/0/normalTexture/scale": "SCALAR", "/materials/0/occlusionTexture/strength": "SCALAR", "/materials/0/pbrMetallicRoughness/baseColorFactor": "VEC4",
	"/materials/0/pbrMetallicRoughness/metallicFactor": "SCALAR", "/materials/0/pbrMetallicRoughness/roughnessFactor": "SCALAR",
	"/materials/0/pbrMetallicRoughness/baseColorTexture/extensions/KHR_texture_transform/offset": "VEC2",
	"/materials/0/pbrMetallicRoughness/baseColorTexture/extensions/KHR_texture_transform/scale": "VEC2",
}
## What is there and isn't shown: that part of the clip is left out.
const UNSHOWN := ["/cameras/0/perspective/yfov", "/cameras/0/perspective/znear", "/cameras/0/perspective", "/extensions/KHR_lights_punctual/lights/0/intensity",
	"/extensions/KHR_lights_punctual/lights/0/color", "/extensions/KHR_lights_punctual/lights/0/spot/outerConeAngle", "/extensions/KHR_lights_punctual/lights/0/spot",
	"/nodes/1/mesh", "/nodes/1/extensions/KHR_node_visibility", "/meshes/0/weights/0", "/materials/0/doubleSided",
	"/materials/0/pbrMetallicRoughness/baseColorTexture/extensions/KHR_texture_transform", "/materials/0/pbrMetallicRoughness/baseColorTexture/extensions/KHR_texture_transform/rotation",
	"/materials/0/occlusionTexture/extensions/KHR_texture_transform", "/materials/0/occlusionTexture/extensions/KHR_texture_transform/offset",
	"/materials/0/emissiveTexture/extensions/KHR_texture_transform", "/materials/0/emissiveTexture/extensions/KHR_texture_transform/scale",
	"/materials/0/normalTexture/extensions/KHR_texture_transform/offset"]
## And at nothing.
const NOWHERE := ["/nodes/900/translation", "/nodes/+0/translation", "/nodes/00/translation", "/nodes/-1/translation", "nodes/1/translation", "/nodes//1/translation",
	"/nodes/1", "/nodes/1/", "/nodes/1/weights/2", "/nodes/0/weights/0", "/nodes/900/extensions/KHR_node_visibility/visible", "/meshes/1/weights/0", "/cameras/0/perspective/yfov",
	"/materials/4/alphaCutoff", "/materials/4/occlusionTexture/extensions/KHR_texture_transform/offset", "/materials/0", "/", ""]
## The extensions Godot's reader acts on: those the check has rules for or that need none, and those it refuses.
const EXTENSIONS := ["EXT_texture_webp", "GODOT_single_root", "KHR_animation_pointer", "KHR_lights_punctual", "KHR_materials_emissive_strength",
	"KHR_materials_pbrSpecularGlossiness", "KHR_materials_unlit", "KHR_node_visibility", "KHR_texture_basisu", "KHR_texture_transform",
	"OMI_collider", "OMI_physics_body", "OMI_physics_shape"]

var fails := 0
var root_dir := ""
var lines := Lines.new()


## The warnings about models, as they are logged.
class Lines extends Logger:
	var _lock := Mutex.new()
	var _seen := PackedStringArray()

	func _log_error(_function: String, _file: String, _line: int, code: String, rationale: String,
			_editor_notify: bool, _error_type: int, _script_backtrace: Array[ScriptBacktrace]) -> void:
		var text := rationale if rationale != "" else code
		if text.begins_with("[models]"):
			_lock.lock()
			_seen.append(text)
			_lock.unlock()

	func take() -> PackedStringArray:
		_lock.lock()
		var out := _seen
		_seen = PackedStringArray()
		_lock.unlock()
		return out


## A model being put together: its JSON and its data.
class Made:
	var doc := {}
	var data := PackedByteArray()

	## Adds `bytes` as a view and an accessor on it; its number.
	func add(bytes: PackedByteArray, component: int, type: String, count: int, stride := 0) -> int:
		while data.size() % 4 != 0:
			data.append(0)
		doc["bufferViews"].append({"buffer": 0, "byteOffset": data.size(), "byteLength": bytes.size()})
		if stride > 0:
			doc["bufferViews"][-1]["byteStride"] = stride
		data.append_array(bytes)
		doc["accessors"].append({"bufferView": doc["bufferViews"].size() - 1, "componentType": component, "type": type, "count": count})
		return doc["accessors"].size() - 1

	func floats(values: Array, type: String, count: int) -> int:
		return add(PackedFloat32Array(values).to_byte_array(), 5126, type, count)

	func zeros(type: String, count: int, component := 5126) -> int:
		doc["accessors"].append({"componentType": component, "type": type, "count": count})
		return doc["accessors"].size() - 1

	func prim() -> Dictionary:
		return doc["meshes"][0]["primitives"][0]

	func accessor(name: String) -> Dictionary:
		return doc["accessors"][int(prim()["attributes"][name])]

	func glb() -> PackedByteArray:
		if doc["buffers"].size() == 1 and not doc["buffers"][0].has("uri"):
			doc["buffers"][0]["byteLength"] = data.size()
		return bytes_of(doc, data)

	static func bytes_of(d: Dictionary, chunk: PackedByteArray) -> PackedByteArray:
		var head := PackedByteArray()
		head.resize(8)
		var body := chunk.duplicate()
		while body.size() % 4 != 0:
			body.append(0)
		head.encode_u32(0, body.size())
		head.encode_u32(4, 0x004E4942)
		return ModelTextures.glb_bytes(d, head + body)


## A box `size` wide of 24 corners and 36 indices, a normal and a picture coordinate each, with a colour and a normal
## picture, on an object under another.
static func box(size := 0.5) -> Made:
	var m := Made.new()
	m.doc = {"asset": {"version": "2.0"}, "scene": 0, "scenes": [{"nodes": [0]}], "nodes": [{"name": "top", "children": [1]}, {"name": "body", "mesh": 0}],
		"meshes": [], "accessors": [], "bufferViews": [], "buffers": [{"byteLength": 0}], "samplers": [{"magFilter": 9729}],
		"materials": [{"name": "paint", "pbrMetallicRoughness": {"baseColorTexture": {"index": 0}}, "normalTexture": {"index": 1}}],
		"textures": [{"source": 0, "sampler": 0}, {"source": 1}], "images": []}
	var a := (BoxMesh.new()).get_mesh_arrays()
	var spots: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
	for i in spots.size():
		spots[i] = (spots[i] + Vector3(0, 0.5, 0)) * size
	var at := {"POSITION": m.add(spots.to_byte_array(), 5126, "VEC3", spots.size()),
		"NORMAL": m.add((a[Mesh.ARRAY_NORMAL] as PackedVector3Array).to_byte_array(), 5126, "VEC3", spots.size()),
		"TEXCOORD_0": m.add((a[Mesh.ARRAY_TEX_UV] as PackedVector2Array).to_byte_array(), 5126, "VEC2", spots.size())}
	m.doc["accessors"][0].merge({"min": [-size / 2, 0, -size / 2], "max": [size / 2, size, size / 2]})
	var index: PackedInt32Array = a[Mesh.ARRAY_INDEX]
	m.doc["meshes"] = [{"primitives": [{"attributes": at, "indices": m.add(index.to_byte_array(), 5125, "SCALAR", index.size()), "material": 0}]}]
	for color: Color in [Color.ORANGE, Color(0.5, 0.5, 1.0)]:
		var img := Image.create_empty(4, 4, false, Image.FORMAT_RGBA8)
		img.fill(color)
		picture(m, img.save_png_to_buffer(), "image/png")
	return m


## Adds a picture; with `used`, the normal map's texture shows it.
static func picture(m: Made, bytes: PackedByteArray, mime: String, used := false) -> void:
	m.add(bytes, 5121, "SCALAR", 0)
	m.doc["accessors"].pop_back()
	m.doc["images"].append({"bufferView": m.doc["bufferViews"].size() - 1, "mimeType": mime})
	if used:
		m.doc["textures"][1] = {"source": m.doc["images"].size() - 1}


# --- shapes that are sound ----------------------------------------------------------------------------------------------

## `sets` of bones on the box's corners, all on bone `bone` of a skin of two.
static func with_bones(sets: Array, component := 5121, bone := 1, binds := 2, size := 0.5) -> Made:
	var m := box(size)
	for name: String in sets:
		var rows: Array = []
		for i in 24:
			rows.append_array([bone, 0, 0, 0] if name.begins_with("JOINTS") else [1.0, 0.0, 0.0, 0.0])
		if not name.begins_with("JOINTS") or component == 5126:
			m.prim()["attributes"][name] = m.floats(rows, "VEC4", 24)
		elif component == 5123:
			m.prim()["attributes"][name] = m.add(_shorts(rows), component, "VEC4", 24)
		else:
			m.prim()["attributes"][name] = m.add(PackedByteArray(rows), component, "VEC4", 24)
	var one: Array = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]
	var all: Array = []
	for i in binds:
		all.append_array(one)
	m.doc["nodes"].append_array([{"name": "hip", "children": [3]}, {"name": "knee"}])
	m.doc["scenes"][0]["nodes"] = [0, 2]
	m.doc["skins"] = [{"joints": [2, 3], "inverseBindMatrices": m.floats(all, "MAT4", binds)}]
	m.doc["nodes"][1]["skin"] = 0
	return m


static func _shorts(values: Array) -> PackedByteArray:
	var out := PackedByteArray()
	out.resize(values.size() * 2)
	for i in values.size():
		out.encode_u16(i * 2, int(values[i]))
	return out


## The box moved by `clips` clips with keys at `times`; `short` keys fewer in it than times.
static func with_clip(times: Array, clips := 1, short := 0) -> Made:
	var m := box()
	var spots: Array = []
	for i in (times.size() - short) * 3:
		spots.append(0.01 * i)
	var clip := {"samplers": [{"input": m.floats(times, "SCALAR", times.size()), "output": m.floats(spots, "VEC3", times.size() - short)}],
		"channels": [{"sampler": 0, "target": {"node": 1, "path": "translation"}}]}
	m.doc["animations"] = range(clips).map(func(_i: int) -> Dictionary: return clip)
	return m


## The box with corner `which` of its places written over it (sparse), its places' own data left out if `alone`.
static func with_sparse(which: int, alone := false) -> Made:
	var m := box()
	var values := m.add(PackedFloat32Array([0.1, 0.2, 0.1]).to_byte_array(), 5126, "VEC3", 1)
	var index := m.add(PackedInt32Array([which]).to_byte_array(), 5125, "SCALAR", 1)
	var a := m.accessor("POSITION")
	a["sparse"] = {"count": 1, "indices": {"bufferView": m.doc["accessors"][index]["bufferView"], "componentType": 5125},
		"values": {"bufferView": m.doc["accessors"][values]["bufferView"]}}
	if alone:
		a.erase("bufferView")
	return m


## The box able to change into a taller one; the taller one's list `short` corners short.
static func with_target(short := 0) -> Made:
	var m := box()
	var up: Array = []
	for i in 24 - short:
		up.append_array([0.0, 0.1, 0.0])
	m.prim()["targets"] = [{"POSITION": m.floats(up, "VEC3", 24 - short)}]
	m.doc["meshes"][0]["weights"] = [0.0]
	return m


## The box's places and normals in one view, a corner after the other.
static func with_strides() -> Made:
	var m := box()
	var p: Dictionary = m.accessor("POSITION")
	var spots := m.data.slice(0, 24 * 12).to_float32_array()
	var mixed := PackedFloat32Array()
	for i in 24:
		mixed.append_array([spots[i * 3], spots[i * 3 + 1], spots[i * 3 + 2], 0.0, 1.0, 0.0])
	m.prim()["attributes"]["POSITION"] = m.add(mixed.to_byte_array(), 5126, "VEC3", 24, 24)
	m.accessor("POSITION").merge({"min": p["min"], "max": p["max"]})
	m.prim()["attributes"]["NORMAL"] = m.doc["accessors"].size()
	m.doc["accessors"].append({"bufferView": m.doc["bufferViews"].size() - 1, "byteOffset": 12, "componentType": 5126, "type": "VEC3", "count": 24})
	return m


## The box with `shapes` shapes to change into, and a clip of `values` numbers of kind `type` with keys at `times`
## (a list, or how many) for `target`.
static func with_moves(target: Dictionary, times: Variant, values: int, type := "SCALAR", shapes := 2) -> Made:
	var m := box()
	if shapes > 0:
		m.prim()["targets"] = range(shapes).map(func(_i: int) -> Dictionary: return {"POSITION": m.prim()["attributes"]["NORMAL"]})
	add_clip(m, target, times, values, type)
	return m


static func add_clip(m: Made, target: Dictionary, times: Variant, values: int, type: String) -> void:
	var keys: int = m.floats(times, "SCALAR", (times as Array).size()) if times is Array else m.zeros("SCALAR", int(times))
	var row: Array = {"VEC4": [0, 0, 0, 1], "MAT4": [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]}.get(type, [])
	var rows: Array = []
	for i in values if not row.is_empty() else 0:
		rows.append_array(row)
	var clip := {"name": "moves", "samplers": [{"input": keys, "output": m.zeros(type, values) if row.is_empty() else m.floats(rows, type, values)}], "channels": [{"sampler": 0, "target": target}]}
	m.doc["animations"] = m.doc.get("animations", []) + [clip]


static func at_pointer(pointer: String) -> Dictionary:
	return {"path": "pointer", "extensions": {"KHR_animation_pointer": {"pointer": pointer}}}


## A mesh of `corners` corners without data, `shapes` shapes to change into.
static func with_zeros(corners: int, shapes := 0) -> Made:
	var m := box()
	var at := m.zeros("VEC3", corners)
	m.doc["meshes"][0]["primitives"] = [{"attributes": {"POSITION": at, "NORMAL": at}}]
	if shapes > 0:
		m.prim()["targets"] = range(shapes).map(func(_i: int) -> Dictionary: return {"POSITION": at})
	return m


## `parts` small boxes, all their lists in one view of `megabytes`.
static func with_one_view(parts: int, megabytes: int) -> Made:
	var m := box()
	var lists: Array = m.doc["accessors"].duplicate(true)
	m.data.resize(megabytes << 20)
	m.doc["bufferViews"].append({"buffer": 0, "byteOffset": 0, "byteLength": m.data.size()})
	var first: Dictionary = m.prim()
	m.doc["meshes"][0]["primitives"] = []
	for i in parts:
		var at := m.doc["accessors"].size() as int
		for a: Dictionary in lists:
			var one: Dictionary = a.duplicate()
			one["byteOffset"] = m.doc["bufferViews"][a["bufferView"]]["byteOffset"]
			one["bufferView"] = m.doc["bufferViews"].size() - 1
			m.doc["accessors"].append(one)
		m.doc["meshes"][0]["primitives"].append({"attributes": {"POSITION": at, "NORMAL": at + 1, "TEXCOORD_0": at + 2}, "indices": at + 3, "material": first["material"]})
	return m


static func sound() -> Dictionary:
	var pointing := with_moves({"node": 1, "path": "weights"}, [0.0, 1.0], 4)
	for pointer: String in POINTERS:
		add_clip(pointing, at_pointer(pointer), [0.0, 1.0], 2, POINTERS[pointer])
	add_clip(pointing, at_pointer("/nodes/1/weights"), [0.0, 1.0, 2.0], 6, "SCALAR")
	add_clip(pointing, {"node": 1, "path": "weights"}, [0.0, 1.0], 12, "SCALAR")
	pointing.doc["animations"][-1]["samplers"][0]["interpolation"] = "CUBICSPLINE"
	pointing.doc["extensionsUsed"] = ["KHR_animation_pointer"]
	var lamp := box()
	lamp.doc["extensions"] = {"KHR_lights_punctual": {"lights": [{"type": "point"}]}}
	lamp.doc["nodes"].append({"extensions": {"KHR_lights_punctual": {"light": 0}}})
	lamp.doc["scenes"][0]["nodes"] = [0, 2]
	var shorts := box()
	var index := PackedByteArray()
	for i in 36:
		index.append(i % 24)
	shorts.prim()["indices"] = shorts.add(index, 5121, "SCALAR", 36)
	var inside := box()
	inside.doc["buffers"][0] = {"byteLength": inside.data.size(), "uri": "data:application/octet-stream;base64," + Marshalls.raw_to_base64(inside.data)}
	var loose := box()
	loose.prim().erase("indices")
	var many := box()
	many.doc["nodes"].append_array(_twins(2000))
	var old := box()
	old.doc["materials"][0]["extensions"] = _old_paint()
	var under := with_bones(["JOINTS_0", "WEIGHTS_0"])
	under.doc["extensionsUsed"] = ["GODOT_single_root"]
	under.doc["scenes"][0]["nodes"] = [0]
	under.doc["nodes"][0]["children"] = [1, 2]
	var one := box()
	one.doc["materials"] = range(100).map(func(_i: int) -> Dictionary: return {"extensions": _old_paint()})
	for material: Dictionary in one.doc["materials"]:
		material["extensions"]["KHR_materials_pbrSpecularGlossiness"].erase("specularGlossinessTexture")
	picture(one, Image.create_empty(1024, 1024, false, Image.FORMAT_RGBA8).save_png_to_buffer(), "image/png")
	one.doc["textures"][0] = {"source": 2}
	return {"a box": box(), "a hundred materials of one picture": one, "a DDS beside": with_beside("MSFT_texture_dds"), "a WebP nothing uses": with_beside(""), "bones under a single root": under, "thousands of nodes": many, "one set of bones": with_bones(["JOINTS_0", "WEIGHTS_0"]), "bones as 16 bits": with_bones(["JOINTS_0", "WEIGHTS_0"], 5123),
		"two sets of bones": with_bones(["JOINTS_0", "WEIGHTS_0", "JOINTS_1", "WEIGHTS_1"]), "a clip": with_clip([0.0, 1.0, 35.0]),
		"a clip that starts late": with_clip([0.5, 0.5, 2.0]), "a corner written over": with_sparse(23), "only one corner written": with_sparse(3, true),
		"a shape to change into": with_target(), "places and normals mixed": with_strides(), "indices of a byte": shorts, "its data in its text": inside,
		"no indices": loose, "clips of shapes, and by pointers": pointing, "a light": lamp, "a material of the old kind": old, "clips of what isn't shown": with_unshown(), "a face of 52 shapes": with_zeros(48000, 52),
		"a thousand parts in one view": with_one_view(1000, 20)}


## The box with a picture of a kind the reader doesn't know before its own two, named by its first texture's `extension` or
## ("") by none.
static func with_beside(extension: String) -> Made:
	var m := box()
	picture(m, _bare_webp() if extension == "" else ("DDS |" + " ".repeat(120)).to_utf8_buffer(), "image/webp" if extension == "" else "image/vnd-ms.dds")
	m.doc["images"].push_front(m.doc["images"].pop_back())
	m.doc["textures"][0]["source"] = 1
	m.doc["textures"][1]["source"] = 2
	m.doc["extensionsUsed"] = ["EXT_texture_webp"]
	if extension != "":
		m.doc["textures"][0]["extensions"] = {extension: {"source": 0}}
		m.doc["extensionsUsed"].append(extension)
	return m


## The box with a camera and a lamp, a clip that moves it, and clips of the camera, the lamp and what else isn't shown.
static func with_unshown() -> Made:
	var m := with_clip([0.0, 1.0])
	m.doc["cameras"] = [{"type": "perspective", "perspective": {"yfov": 1.0, "znear": 0.1}}]
	m.doc["extensions"] = {"KHR_lights_punctual": {"lights": [{"type": "spot"}]}}
	m.doc["nodes"].append({"name": "eye", "camera": 0, "extensions": {"KHR_lights_punctual": {"light": 0}}})
	m.doc["scenes"][0]["nodes"] = [0, 2]
	m.doc["materials"][0]["occlusionTexture"] = {"index": 0, "texCoord": 1}
	m.doc["materials"][0]["emissiveTexture"] = {"index": 0, "texCoord": 1}
	var clip: Dictionary = m.doc["animations"][0]
	for pointer: String in UNSHOWN:
		clip["channels"].append({"sampler": 0, "target": at_pointer(pointer)})
	clip["channels"].append({"sampler": 0, "target": {"node": 0, "path": "scale"}})
	return m


static func _old_paint() -> Dictionary:
	return {"KHR_materials_pbrSpecularGlossiness": {"diffuseTexture": {"index": 0}, "specularGlossinessTexture": {"index": 1}}}


# --- damage -------------------------------------------------------------------------------------------------------------

## A WebP's frame without what comes before it.
static func _bare_webp() -> PackedByteArray:
	return Image.create_empty(64, 64, false, Image.FORMAT_RGB8).save_webp_to_buffer(false).slice(20)


## Kind -> what makes the damaged file.
static func damage() -> Dictionary:
	var out := {
		"cut-file": func() -> PackedByteArray:
			var b := box().glb()
			return b.slice(0, b.size() - 300),
		"cut-in-text": func() -> PackedByteArray: return box().glb().slice(0, 200),
		"text-longer-than-file": func() -> PackedByteArray:
			var b := box().glb()
			b.encode_u32(12, 0x7FFFFFF0)
			return b,
		"data-longer-than-file": func() -> PackedByteArray:
			var b := box().glb()
			b.encode_u32(20 + b.decode_u32(12), 0xFFFFFFF0)
			return b.slice(0, b.size() - 300),
		"empty": func() -> PackedByteArray: return PackedByteArray(),
		"not-a-model": func() -> PackedByteArray: return "not a model at all, only words".to_utf8_buffer(),
		"count-of-billions": _with(func(m: Made) -> void: m.accessor("POSITION")["count"] = 4000000000),
		"count-below-zero": _with(func(m: Made) -> void: m.accessor("POSITION")["count"] = -1),
		"index-count-too-large": _with(func(m: Made) -> void: m.doc["accessors"][m.prim()["indices"]]["count"] = 36000),
		"index-count-odd": _with(func(m: Made) -> void: m.doc["accessors"][m.prim()["indices"]]["count"] = 35),
		"offset-outside": _with(func(m: Made) -> void: m.doc["bufferViews"][0]["byteOffset"] = 9999999),
		"offset-below-zero": _with(func(m: Made) -> void: m.doc["bufferViews"][0]["byteOffset"] = -400),
		"accessor-offset-outside": _with(func(m: Made) -> void: m.accessor("POSITION")["byteOffset"] = 2000000000),
		"view-longer-than-data": _with(func(m: Made) -> void: m.doc["bufferViews"][0]["byteLength"] = 2000000000),
		"stride-of-gigabytes": _with(func(m: Made) -> void: m.doc["bufferViews"][0]["byteStride"] = 200000000),
		"no-such-view": _with(func(m: Made) -> void: m.accessor("NORMAL")["bufferView"] = 99),
		"no-such-buffer": _with(func(m: Made) -> void: m.doc["bufferViews"][0]["buffer"] = 5),
		"no-such-mesh": _with(func(m: Made) -> void: m.doc["nodes"][1]["mesh"] = 7),
		"no-such-accessor": _with(func(m: Made) -> void: m.prim()["attributes"]["POSITION"] = 90),
		"no-such-child": _with(func(m: Made) -> void: m.doc["nodes"][0]["children"] = [55, 1]),
		"no-such-material": _with(func(m: Made) -> void: m.prim()["material"] = 9),
		"no-such-skin": _with(func(m: Made) -> void: m.doc["nodes"][1]["skin"] = 0),
		"no-such-scene": _with(func(m: Made) -> void: m.doc["scene"] = 3),
		"scene-of-no-such-nodes": _with(func(m: Made) -> void: m.doc["scenes"] = [{"nodes": [77]}]),
		"no-such-picture": _with(func(m: Made) -> void: m.doc["textures"][0]["source"] = 12),
		"no-such-texture": _with(func(m: Made) -> void: m.doc["materials"][0]["normalTexture"]["index"] = 12),
		"picture-view-outside": _with(func(m: Made) -> void: m.doc["images"][0]["bufferView"] = 60),
		"unknown-number-kind": _with(func(m: Made) -> void: m.accessor("NORMAL")["componentType"] = 9999),
		"unknown-row-kind": _with(func(m: Made) -> void: m.accessor("NORMAL")["type"] = "VEC9"),
		"normals-of-two-numbers": _with(func(m: Made) -> void: m.accessor("NORMAL")["type"] = "VEC2"),
		"fewer-corners-than-indices": _with(func(m: Made) -> void: m.prim()["attributes"] = {"POSITION": m.floats([0, 0, 0], "VEC3", 1)}),
		"fewer-normals-than-corners": _with(func(m: Made) -> void: m.prim()["attributes"]["NORMAL"] = m.floats([0, 1, 0], "VEC3", 1)),
		"index-past-the-corners": _with(func(m: Made) -> void: m.data.encode_u32(int(m.doc["bufferViews"][3]["byteOffset"]) + 8, 5000000)),
		"index-below-zero": _with(func(m: Made) -> void: m.data.encode_u32(int(m.doc["bufferViews"][3]["byteOffset"]) + 8, 0xFFFFFFF0)),
		"places-not-numbers": _with(func(m: Made) -> void: m.data.encode_float(4, NAN)),
		"indices-as-floats": _with(func(m: Made) -> void: m.doc["accessors"][m.prim()["indices"]]["componentType"] = 5126),
		"zeros-for-gigabytes": _with(func(m: Made) -> void:
			m.prim()["attributes"] = {"POSITION": m.zeros("VEC3", 30000000)}
			m.prim().erase("indices")),
		"one-shape-by-many": _with(func(m: Made) -> void:
			var at := m.zeros("VEC3", 900000)
			m.doc["meshes"][0]["primitives"] = range(400).map(func(_i: int) -> Dictionary: return {"attributes": {"POSITION": at}})),
		"tower-of-nodes": _with(func(m: Made) -> void:
			m.doc["nodes"] = range(300).map(func(i: int) -> Dictionary: return {"mesh": 0, "children": [i + 1]} if i < 299 else {"mesh": 0})),
		"node-under-itself": _with(func(m: Made) -> void: m.doc["nodes"] = [{"mesh": 0}, {"children": [2]}, {"children": [1]}]),
		"scene-of-a-node-under-itself": _with(func(m: Made) -> void: m.doc["nodes"] = [{"mesh": 0, "children": [1]}, {"children": [0]}]),
		"node-under-two": _with(func(m: Made) -> void: m.doc["nodes"] = [{"children": [1, 2]}, {"children": [2]}, {"mesh": 0}]),
		"sparse-past-the-end": func() -> PackedByteArray: return with_sparse(50000000).glb(),
		"sparse-below-zero": func() -> PackedByteArray: return with_sparse(-50000000).glb(),
		"sparse-view-outside": func() -> PackedByteArray:
			var m := with_sparse(3)
			m.accessor("POSITION")["sparse"]["values"]["bufferView"] = 77
			return m.glb(),
		"shape-to-change-into-short": func() -> PackedByteArray: return with_target(20).glb(),
		"skin-of-no-such-bones": func() -> PackedByteArray:
			var m := with_bones(["JOINTS_0", "WEIGHTS_0"])
			m.doc["skins"][0]["joints"] = [2, 300]
			return m.glb(),
		"bones-past-the-skin": func() -> PackedByteArray: return with_bones(["JOINTS_0", "WEIGHTS_0"], 5123, 60000).glb(),
		"skin-with-fewer-binds": func() -> PackedByteArray: return with_bones(["JOINTS_0", "WEIGHTS_0"], 5121, 1, 1).glb(),
		"bones-as-floats": func() -> PackedByteArray: return with_bones(["JOINTS_0", "WEIGHTS_0"], 5126).glb(),
		"clip-short": func() -> PackedByteArray: return with_clip([0.0, 1.0, 2.0, 3.0, 4.0], 1, 3).glb(),
		"clip-of-no-such-node": func() -> PackedByteArray:
			var m := with_clip([0.0, 1.0])
			m.doc["animations"][0]["channels"][0]["target"]["node"] = 90
			return m.glb(),
		"thousands-of-clips": _with(func(m: Made) -> void: m.doc["animations"] = range(10000).map(func(_i: int) -> Dictionary: return {"name": "one"})),
		"long-clips": func() -> PackedByteArray: return with_clip(range(4000).map(func(i: int) -> float: return i * 0.9), 10).glb(),
		"lists-as-words": _with(func(m: Made) -> void: m.doc["accessors"] = "none"),
		"nodes-as-numbers": _with(func(m: Made) -> void: m.doc["nodes"] = [1, 2]),
		"picture-damaged": _with(func(m: Made) -> void:
			var at := int(m.doc["bufferViews"][4]["byteOffset"])
			for i in range(24, 60):
				m.data[at + i] = 0x5A),
	}
	out["no-such-camera"] = _with(func(m: Made) -> void: m.doc["nodes"][1] = {"name": "eye", "camera": 4})
	out["fewer-normals-without-indices"] = _with(func(m: Made) -> void:
		m.prim().erase("indices")
		m.prim()["attributes"]["NORMAL"] = m.floats([0, 1, 0], "VEC3", 1))
	out["fewer-colours-without-indices"] = _with(func(m: Made) -> void:
		m.prim().erase("indices")
		m.prim()["attributes"]["COLOR_0"] = m.floats([0, 1, 0, 1], "VEC4", 1))
	out["tangents-of-three-numbers"] = _with(func(m: Made) -> void:
		m.prim().erase("indices")
		m.prim()["attributes"]["TANGENT"] = m.prim()["attributes"]["NORMAL"])
	out["clip-between-four-keys"] = func() -> PackedByteArray:
		var m := with_clip([0.0, 1.0, 2.0])
		m.doc["animations"][0]["samplers"][0]["interpolation"] = "CATMULLROMSPLINE"
		return m.glb()
	out["clip-pointing-nowhere"] = func() -> PackedByteArray:
		var m := with_clip([0.0, 1.0, 2.0])
		m.doc["animations"][0]["channels"][0]["target"] = {"path": "pointer", "extensions": {"KHR_animation_pointer": {"pointer": "/nodes/900/translation"}}}
		return m.glb()
	for i in NOWHERE.size():
		out["clip-pointing-nowhere-%d" % i] = func() -> PackedByteArray:
			var type := "VEC3" if (NOWHERE[i] as String).ends_with("translation") else "VEC2" if (NOWHERE[i] as String).contains("KHR_texture_transform") else "SCALAR"
			return with_moves(at_pointer(NOWHERE[i]), [0.0, 1.0], 2, type).glb()
	var hundred: Array = range(100).map(func(i: int) -> float: return i * 0.1)
	out["weights-short"] = func() -> PackedByteArray: return with_moves({"node": 1, "path": "weights"}, hundred, 1, "SCALAR", 1).glb()
	out["weights-short-by-pointer"] = func() -> PackedByteArray: return with_moves(at_pointer("/nodes/1/weights"), hundred, 1, "SCALAR", 1).glb()
	out["weights-past-32-bits"] = func() -> PackedByteArray: return with_moves({"node": 1, "path": "weights"}, 214749, 214749 * 20000 - (1 << 32), "SCALAR", 20000).glb()
	out["weights-of-three-numbers"] = func() -> PackedByteArray: return with_moves({"node": 1, "path": "weights"}, [0.0, 1.0], 4, "VEC3").glb()
	out["weights-of-no-shapes"] = func() -> PackedByteArray: return with_moves({"node": 1, "path": "weights"}, [0.0, 1.0], 2, "SCALAR", 0).glb()
	out["weights-of-no-mesh"] = func() -> PackedByteArray: return with_moves({"node": 0, "path": "weights"}, [0.0, 1.0], 4).glb()
	out["places-short-by-pointer"] = func() -> PackedByteArray: return with_moves(at_pointer("/nodes/1/translation"), hundred, 1, "VEC3").glb()
	out["turns-of-three-numbers-by-pointer"] = func() -> PackedByteArray: return with_moves(at_pointer("/nodes/1/rotation"), [0.0, 1.0], 2, "VEC3").glb()
	out["matrix-of-four-numbers-by-pointer"] = func() -> PackedByteArray: return with_moves(at_pointer("/nodes/1/matrix"), [0.0, 1.0], 2, "VEC4").glb()
	out["clip-times-written-over"] = func() -> PackedByteArray:
		var m := with_clip([0.0, 1.0])
		var view: int = m.doc["accessors"][m.doc["animations"][0]["samplers"][0]["input"]]["bufferView"]
		m.doc["accessors"][m.doc["animations"][0]["samplers"][0]["input"]]["sparse"] = {"count": 1, "indices": {"bufferView": view, "componentType": 5121}, "values": {"bufferView": view}}
		return m.glb()
	out["sparse-by-thousands"] = _with(func(m: Made) -> void:
		var bytes := PackedByteArray()
		bytes.resize(4000000)
		var at := m.add(bytes, 5121, "SCALAR", 4000000)
		var view: int = m.doc["accessors"][at]["bufferView"]
		m.doc["accessors"][at]["sparse"] = {"count": 4000000, "indices": {"bufferView": view, "componentType": 5121}, "values": {"bufferView": view}}
		for i in 5000:
			m.doc["accessors"].append(m.doc["accessors"][at]))
	out["pictures-too-large"] = _with(func(m: Made) -> void:
		for i in 2:
			picture(m, _claims("89504e470d0a1a0a0000000d49484452", 12000, 4) + "0806000000".hex_decode(), "image/png"))
	out["picture-drawn-over"] = _with(func(m: Made) -> void:
		picture(m, _claims("ffd8ffc0001108", 8000, 2) + "ffda".repeat(80).hex_decode(), "image/jpeg"))
	out["picture-of-another-kind"] = _with(func(m: Made) -> void:
		picture(m, "ab4b5458203131bb0d0a1a0a01020304".hex_decode(), "image/ktx2", true))
	out["picture-of-no-kind"] = _with(func(m: Made) -> void: picture(m, "GIF89a and what comes after it, long enough for any header".to_utf8_buffer(), "image/png", true))
	for frame: String in ["picture-without-its-frame", "picture-without-its-frame-or-losses", "picture-in-an-unknown-frame"]:
		out[frame] = _with(func(m: Made) -> void:
			var webp := Image.create_empty(64, 64, false, Image.FORMAT_RGB8).save_webp_to_buffer(not frame.ends_with("losses"))
			for i in 4 if frame.ends_with("unknown-frame") else 0:
				webp[12 + i] = "JUNK".unicode_at(i)
			picture(m, webp if frame.ends_with("unknown-frame") else webp.slice(20), "image/webp", true))
	out["picture-without-its-frame-by-an-extension"] = _with(func(m: Made) -> void:
		picture(m, _bare_webp(), "image/webp")
		m.doc["textures"][1]["extensions"] = {"EXT_texture_webp": {"source": 2}})
	out["picture-without-data"] = _with(func(m: Made) -> void:
		m.doc["images"].push_front({"name": "none"}))
	out["pictures-made-anew-after-one-without-data"] = _with(func(m: Made) -> void:
		picture(m, Image.create_empty(1024, 1024, false, Image.FORMAT_RGBA8).save_png_to_buffer(), "image/png")
		m.doc["images"][0] = {}
		m.doc["textures"] = [{"source": 1}, {"source": 1}]
		m.doc["materials"] = range(100).map(func(_i: int) -> Dictionary: return {"extensions": _old_paint()}))
	out["picture-that-unpacks-to-more"] = _with(func(m: Made) -> void:
		var ktx := "ab4b5458203230bb0d0a1a0a".hex_decode()
		ktx.resize(200)
		for at: Array in [[20, 4], [24, 4], [36, 1], [40, 1], [44, 2], [100, 2]]:  # width, height, faces, levels, packed, gigabytes * 4 of its level
			ktx.encode_u32(at[0], at[1])
		picture(m, ktx, "image/ktx2"))
	out["pictures-made-anew"] = _with(func(m: Made) -> void:
		var large := Image.create_empty(1024, 1024, false, Image.FORMAT_RGBA8).save_png_to_buffer()
		picture(m, large, "image/png")
		m.doc["textures"] = [{"source": 0}, {"extensions": {"EXT_texture_webp": {"source": 2}}}]
		m.doc["materials"] = range(100).map(func(_i: int) -> Dictionary: return {"extensions": _old_paint()}))
	out["picture-fetched-for-each-material"] = _with(func(m: Made) -> void:
		picture(m, _claims("89504e470d0a1a0a0000000d49484452", 4096, 4) + "0806000000".hex_decode(), "image/png", true)
		var paint := _old_paint()
		paint["KHR_materials_pbrSpecularGlossiness"].erase("diffuseTexture")
		m.doc["materials"] = range(2500).map(func(_i: int) -> Dictionary: return {"extensions": paint}))
	out["small-picture-fetched-for-each-material"] = _with(func(m: Made) -> void:
		var paint := _old_paint()
		paint["KHR_materials_pbrSpecularGlossiness"].erase("diffuseTexture")
		m.doc["materials"] = range(2500).map(func(_i: int) -> Dictionary: return {"extensions": paint}))
	out["pictures-made-anew-of-half-a-place"] = _with(func(m: Made) -> void:
		var large := Image.create_empty(1024, 1024, false, Image.FORMAT_RGBA8).save_png_to_buffer()
		picture(m, large, "image/png")
		m.doc["textures"] = [{"source": 2.5}, {"source": 0}]
		var paint := _old_paint()
		paint["KHR_materials_pbrSpecularGlossiness"]["diffuseTexture"]["index"] = 0.5
		m.doc["materials"] = range(100).map(func(_i: int) -> Dictionary: return {"extensions": paint}))
	out["parts-by-thousands"] = _with(func(m: Made) -> void:
		var part: Dictionary = m.prim()
		part.erase("material")
		m.doc["meshes"] = range(130).map(func(_i: int) -> Dictionary: return {"name": "a", "primitives": range(20).map(func(_j: int) -> Dictionary: return part)}))
	out["weights-between-keys-by-thousands"] = func() -> PackedByteArray:
		var m := with_moves({"node": 1, "path": "weights"}, [0.0, 1200.0], 2 * 3 * 4000, "SCALAR", 4000)
		m.doc["animations"][0]["samplers"][0]["interpolation"] = "CUBICSPLINE"
		return m.glb()
	out["weights-of-many-keys"] = func() -> PackedByteArray: return with_moves({"node": 1, "path": "weights"}, 9000, 9000 * 1000, "SCALAR", 1000).glb()
	out["materials-by-thousands"] = _with(func(m: Made) -> void:
		m.doc["nodes"].append_array(_twins(2400))
		add_clip(m, at_pointer("/materials/0/alphaCutoff"), [0.0, 1.0], 2, "SCALAR")
		m.doc["animations"][0]["channels"] = range(10000).map(func(_i: int) -> Dictionary: return m.doc["animations"][0]["channels"][0]))
	out["draws-by-thousands"] = func() -> PackedByteArray:
		var m := with_zeros(3000)
		m.doc["nodes"] = range(2000).map(func(_i: int) -> Dictionary: return {"mesh": 0})
		return m.glb()
	out["shapes-by-thousands"] = func() -> PackedByteArray: return with_zeros(5000, 1001).glb()
	out["parts-of-other-shapes"] = func() -> PackedByteArray:
		var m := with_target()
		m.doc["meshes"][0]["primitives"].append({"attributes": m.prim()["attributes"]})
		return m.glb()
	out["shape-of-a-list-it-lacks"] = func() -> PackedByteArray:
		var m := with_target()
		m.prim()["targets"][0]["TANGENT"] = m.prim()["targets"][0]["POSITION"]
		return m.glb()
	out["stride-not-of-four"] = _with(func(m: Made) -> void:
		m.doc["bufferViews"][0]["byteStride"] = 14
		m.accessor("POSITION")["count"] = 4)
	out["scene-of-a-child"] = _with(func(m: Made) -> void: m.doc["scenes"][0]["nodes"] = [0, 1])
	out["scene-of-one-twice"] = _with(func(m: Made) -> void: m.doc["scenes"][0]["nodes"] = [0, 0])
	out["no-such-light"] = _with(func(m: Made) -> void:
		m.doc["extensions"] = {"KHR_lights_punctual": {"lights": [{"type": "point"}]}}
		m.doc["nodes"][1]["extensions"] = {"KHR_lights_punctual": {"light": 1}})
	out["extensions-as-a-word"] = _with(func(m: Made) -> void: m.doc["extensionsUsed"] = "EXT_texture_webp")
	out["extension-without-rules"] = _with(func(m: Made) -> void: m.doc["extensionsUsed"] = ["OMI_collider"])
	var of_skins := {
		"single-root-on-bones": func(m: Made) -> void:
			m.doc["extensionsUsed"] = ["GODOT_single_root"]
			m.doc["nodes"][0]["skin"] = 0,
		"bone-twice": func(m: Made) -> void: m.doc["skins"][0]["joints"] = [2, 2],
		"skin-without-bones": func(m: Made) -> void: m.doc["skins"][0] = {"joints": []},
		"no-such-skeleton": func(m: Made) -> void: m.doc["skins"][0]["skeleton"] = 40,
		"bones-by-thousands": func(m: Made) -> void:
			m.doc["skins"][0].erase("inverseBindMatrices")
			for i in 20:
				m.doc["nodes"].append({})
				m.doc["skins"][0]["joints"].append(4 + i)
			for i in 500:
				m.doc["nodes"].append({"mesh": 0, "skin": 0}),
	}
	for kind: String in of_skins:
		out[kind] = func() -> PackedByteArray:
			var m := with_bones(["JOINTS_0", "WEIGHTS_0"])
			of_skins[kind].call(m)
			return m.glb()
	out["bones-beside-a-single-root"] = func() -> PackedByteArray:
		var m := with_bones(["JOINTS_0", "WEIGHTS_0"])
		m.doc["extensionsUsed"] = ["GODOT_single_root"]
		return m.glb()
	for sets: Array in [["JOINTS_0", "WEIGHTS_0", "JOINTS_1"], ["JOINTS_0", "WEIGHTS_0", "WEIGHTS_1"], ["JOINTS_0"], ["WEIGHTS_0"], ["JOINTS_1", "WEIGHTS_1"],
			["JOINTS_0", "WEIGHTS_0", "JOINTS_2", "WEIGHTS_2"]]:
		out["only-" + "-".join(sets).to_lower()] = func() -> PackedByteArray: return with_bones(sets).glb()
	var times := {"clip-too-long": [0.0, 1.0, 1e12], "clip-of-a-day": [0.0, 1.0, 100000.0], "clip-backwards": [0.0, 2.0, 1.0], "clip-before-zero": [-1.0, 0.0, 1.0],
		"clip-not-a-number": [0.0, NAN, 1.0], "clip-without-end": [0.0, 1.0, INF]}
	for kind: String in times:
		out[kind] = func() -> PackedByteArray: return with_clip(times[kind]).glb()
	return out


## The start of a picture that says it is `size` by `size`, each in `bytes` bytes.
static func _claims(start: String, size: int, bytes: int) -> PackedByteArray:
	var side := ("%0" + str(bytes * 2) + "x") % size
	return (start + side + side).hex_decode()


static func _twins(count: int) -> Array:
	return range(count).map(func(_i: int) -> Dictionary: return {"name": "twin"})


static func _with(change: Callable) -> Callable:
	return func() -> PackedByteArray:
		var m := box()
		change.call(m)
		return m.glb()


# --- the packs ----------------------------------------------------------------------------------------------------------

func _write(path: String, bytes: PackedByteArray) -> void:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_buffer(bytes)
	f.close()


## Two packs in a new folder: the damaged file as a building and an item in a pack of kind `pack`, over a folder pack
## with sound ones a little wider (0.75). Its models folder.
func _packs(bytes: PackedByteArray, pack: String, tag: String) -> void:
	var folder := root_dir.path_join(tag)
	_write(folder.path_join(BELOW + "/%s.glb" % BUILDING), box(0.75).glb())
	_write(folder.path_join(BELOW + "/items/%s.glb" % ITEM), box(0.75).glb())
	var at := folder.path_join(TOP)
	ModelPacks.set_addon_packs({})
	if pack == "zip":
		var zip := ZIPPacker.new()
		zip.open(at + ".zip")
		for name: String in ["%s.glb" % BUILDING, "items/%s.glb" % ITEM]:
			zip.start_file(name)
			zip.write_file(bytes)
			zip.close_file()
		zip.close()
	elif pack != "builtin":
		if pack == "addon":
			at = root_dir.path_join(tag + "-addon/models")
			ModelPacks.set_addon_packs({"damaged": {"dir": at, "title": "Damaged"}})
		_write(at.path_join(BUILDING + ".glb"), bytes)
		_write(at.path_join("items/%s.glb" % ITEM), bytes)
	else:
		_write(ProjectSettings.globalize_path(RES_FILE), bytes)
	var order: Array = [{"folder": "dir:" + TOP, "zip": "zip:%s.zip" % TOP, "addon": "addon:damaged", "builtin": ModelPacks.LAST_ID}[pack], "dir:" + BELOW]
	ModelPacks.configure(folder, order, [])
	ModelPacks.wait()
	ModelPacks.is_ready()
	if pack == "builtin":
		var p := ModelPacks.pack(ModelPacks.LAST_ID)
		p["root"] = RES_FILE.get_base_dir()
		for key: String in ["found_models", "found_items"]:
			var with: Dictionary = (p[key] as Dictionary).duplicate()
			with[BUILDING if key == "found_models" else ITEM] = RES_FILE
			p[key] = with
		ModelPacks._apply_aliases(p)
		ModelPacks.version += 1
	ModelLibrary.choices_changed([], "*")
	ItemModels._cache.clear()


## What a reader draws: [width, corners], [] for nothing.
func _drawn(reader: String) -> Array:
	var mesh: Mesh = null
	if reader == "character":
		var scene := CharacterGltf._load_gltf_scene(ModelPacks.find(BUILDING, true))
		if scene == null:
			return []
		var found := scene.find_children("*", "MeshInstance3D", true, false)
		mesh = (found[0] as MeshInstance3D).mesh if not found.is_empty() else null
		scene.free()
	else:
		mesh = ModelLibrary.mesh_for(BUILDING) if reader == "building" else ItemModels.mesh_for(ITEM)
	return [snappedf(mesh.get_aabb().size.x, 0.01), mesh.get_surface_count()] if mesh != null else []


func _one(kind: String, reader: String, pack: String) -> void:
	var bytes: PackedByteArray = damage()[kind].call() if kind != "sound" else box().glb()
	_packs(bytes, pack, "one")
	print("READY")
	var t0 := Time.get_ticks_msec()
	var got := _drawn(reader)
	var said := "nothing" if got.is_empty() else "next pack" if got[0] == 0.75 else "itself %s" % [got]
	print("RESULT %s %s %s: %s | %d ms, %d MB | %s" % [kind, reader, pack, said, Time.get_ticks_msec() - t0, OS.get_static_memory_peak_usage() >> 20, " / ".join(lines.take())])


func check(ok: bool, what: String) -> void:
	print(("ok   " if ok else "FAIL ") + what)
	if not ok:
		fails += 1


func _arg(name: String, other := "") -> String:
	for a in OS.get_cmdline_user_args():
		if a.begins_with(name + "="):
			return a.substr(name.length() + 1)
	return other


func _initialize() -> void:
	if "--list" in OS.get_cmdline_user_args():
		print("KINDS " + " ".join(damage().keys()))
		quit()
		return
	TestEnv.isolate("damaged-models-test")
	OS.add_logger(lines)
	ModelTextures.disk_cache = false
	ModelTextures.compress_textures = false
	root_dir = ProjectSettings.globalize_path("user://damaged")
	var one := _arg("--one")
	if one != "":
		_one(one, _arg("--reader", "building"), _arg("--pack", "folder"))
	else:
		_all()
		print("DAMAGED MODELS FAILS: %d" % fails)
	if FileAccess.file_exists(RES_FILE):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(RES_FILE))
	OS.remove_logger(lines)
	TestEnv.clean()
	quit(1 if fails > 0 else 0)


func _all() -> void:
	_kinds()
	_places()
	_worker()
	_character()
	_decorative()
	_unchecked()
	_sound()
	_unshown()
	_beside()
	_ground()
	_views()
	_own_models()


func _bytes(kind: String) -> PackedByteArray:
	return damage()[kind].call()


## Each kind of damage through each reader.
func _kinds() -> void:
	var wrong := PackedStringArray()
	var kinds := damage()
	for kind: String in kinds:
		_packs(kinds[kind].call(), "folder", "kinds")
		for reader: String in ["character", "building", "item"]:  # (the buildings' takes the file out of its pack)
			lines.take()
			var got := _drawn(reader)
			var said := lines.take()
			var ok := got.size() == 2
			if kind in DRAWN:
				ok = ok and float(got[0]) == 0.5
			elif reader == "character":  # (its next pack: _character)
				ok = got.is_empty() and said.size() == 1 and said[0].contains(".glb left out: ")
			else:
				ok = ok and float(got[0]) == 0.75 and said.size() == 1 and said[0].contains(".glb left out: ") \
						and said[0].begins_with("[models] %s" % TOP)
			ok = ok and (not WHY.has(kind) or said[0].contains(WHY[kind])) and (not kind.begins_with("clip-pointing-nowhere") or said[0].contains("something that isn't there"))
			if not ok:
				wrong.append("%s, %s: %s %s" % [kind, reader, got, said])
	for w in wrong:
		print("  " + w)
	check(WHY.keys().all(func(k: String) -> bool: return kinds.has(k)), "each reason has its kind")
	check(wrong.is_empty(), "%d kinds of damage: %d readers leave the model out with one line, and the next pack's is drawn" % [
		kinds.size(), READERS.size()])


## The same from every kind of pack.
func _places() -> void:
	for pack: String in PACKS:
		_packs(_bytes("unknown-number-kind"), pack, "from-" + pack)
		# (A built-in item is its imported scene: no file is read.)
		for reader: String in ["building", "item"] if pack != "builtin" else ["building"]:
			lines.take()
			var got := _drawn(reader)
			var said := lines.take()
			check(got.size() == 2 and float(got[0]) == 0.75 and said.size() == 1, "%s pack, %s: the next pack's model, one line %s %s" % [pack, reader, got, said])


## The buildings' and items' models are read on worker threads in the game: the next pack's too.
func _worker() -> void:
	_packs(_bytes("node-under-itself"), "folder", "worker")
	lines.take()
	var before := ModelLibrary.generation
	var until := Time.get_ticks_msec() + 60000
	while not (ModelLibrary.ready(BUILDING) and ItemModels.ready(ITEM)) and Time.get_ticks_msec() < until:
		ModelLibrary.poll()
		RenderingServer.force_sync()
		OS.delay_msec(2)
	ModelLibrary.poll()
	check(ModelLibrary._cache.has(BUILDING) and ItemModels._cache.has(ITEM), "read on workers, the next pack's models come in")
	check(_drawn("building")[0] == 0.75 and _drawn("item")[0] == 0.75 and lines.take().size() == 2, "and are the ones drawn, one line each")
	check(ModelLibrary.generation > before, "what was drawn meanwhile is made again")
	check(not ModelLibrary.busy(), "no read is left waiting")


## The character: its next pack's body when its file can't be read.
func _character() -> void:
	var folder := root_dir.path_join("character")
	_write(folder.path_join(TOP + "/%s.glb" % CHARACTER), _rigged(0.5, true).glb())
	_write(folder.path_join(BELOW + "/%s.glb" % CHARACTER), _rigged(0.75, false).glb())
	ModelPacks.set_addon_packs({})
	ModelPacks.configure(folder, ["dir:" + TOP, "dir:" + BELOW], [])
	ModelPacks.wait()
	ModelPacks.is_ready()
	ModelLibrary.choices_changed([], "*")
	lines.take()
	var avatar := Avatar.new()
	var body: CharacterGltf = avatar._make_gltf()
	check(body != null and avatar._body_source.contains(BELOW), "the character: the next pack's body %s" % avatar._body_source.get_base_dir().get_file())
	check(lines.take().size() == 1, "and one line")
	if body != null:
		body.free()
	# A sound body with a damaged pickaxe and pistol: the next pack's pickaxe, and no pistol as no other pack has one.
	_write(folder.path_join(TOP + "/%s.glb" % CHARACTER), _rigged(0.5, false).glb())
	_write(folder.path_join(TOP + "/character-pickaxe.glb"), _bytes("unknown-number-kind"))
	_write(folder.path_join(TOP + "/character-pistol.glb"), _bytes("unknown-number-kind"))
	_write(folder.path_join(BELOW + "/character-pickaxe.glb"), box(0.75).glb())
	ModelPacks.configure(folder, ["dir:" + TOP, "dir:" + BELOW], [])
	ModelPacks.wait()
	ModelPacks.is_ready()
	ModelLibrary.choices_changed([], "*")
	ModelLibrary.poll()
	lines.take()
	var before := ModelPacks.version
	var pistol := Avatar.rig_gun_pistol
	Avatar.rig_gun_pistol = true
	body = avatar._make_gltf()
	var pick: Array = body._pickaxe_node.find_children("*", "MeshInstance3D", true, false) if body != null and body._pickaxe_node != null else []
	check(avatar._body_source.contains(TOP) and pick.size() == 1 and snappedf((pick[0] as MeshInstance3D).mesh.get_aabb().size.x, 0.01) == 0.75,
			"a damaged pickaxe: the next pack's")
	check(body != null and body._pistol_node == null and lines.take().size() == 2, "a damaged pistol without another: none, one line each")
	if body != null:
		body.free()
	body = avatar._make_gltf()
	check(body != null and lines.take().is_empty(), "and no line when the character is made again")
	if body != null:
		body.free()
	Avatar.rig_gun_pistol = pistol
	check(ModelPacks.version == before, "the packs' version stays until the next poll")
	ModelLibrary.poll()
	check(ModelPacks.version == before + 1, "and goes up once for both files")
	avatar.free()


## A decorative's model: the next pack's too, and none when no pack has a sound one.
func _decorative() -> void:
	var folder := root_dir.path_join("decorative")
	var file := "/decoratives/%s.glb" % DECORATIVE
	_write(folder.path_join(TOP + file), _bytes("unknown-number-kind"))
	_write(folder.path_join(BELOW + file), box(0.75).glb())
	_write(folder.path_join(BELOW + "/decoratives/other-rock.glb"), box(0.75).glb())
	ModelPacks.set_addon_packs({})
	ModelPacks.configure(folder, ["dir:" + TOP, "dir:" + BELOW], [])
	ModelPacks.wait()
	ModelPacks.is_ready()
	Decoratives._sync_packs()
	lines.take()
	var before := ModelPacks.decor_version
	var first := _decor_width()
	var said := lines.take()
	ModelPacks.left_poll()
	check(first == 0.0 and said.size() == 1 and said[0].begins_with("[models] %s" % TOP), "a decorative: its model is left out, one line %s" % [said])
	check(ModelPacks.decor_version > before, "and the decoratives are made again")
	Decoratives._sync_packs()
	check(_decor_width() == 0.75 and lines.take().is_empty(), "with the next pack's model")
	_write(folder.path_join(BELOW + file), PackedByteArray())
	Decoratives._model_mesh_cache.clear()
	check(_decor_width() == 0.75, "a model drawn already stays")
	Decoratives._read_decor_mesh(folder.path_join(BELOW + file))
	check(ModelPacks.decor_source(DECORATIVE, true).is_empty() and not ModelPacks.decor_source("other-rock", true).is_empty(),
			"no pack left with it: none, and the pack's others stay")
	ModelPacks.configure(folder, ["dir:" + BELOW], ["dir:" + TOP])
	ModelPacks.wait()
	ModelPacks.is_ready()
	var again := not ModelPacks.decor_source(DECORATIVE, true).is_empty()
	Decoratives._read_decor_mesh(folder.path_join(BELOW + file))
	check(again and ModelPacks.decor_source(DECORATIVE, true).is_empty(), "nor when the folder was looked at again and the file is the same")
	lines.take()


## The width of the decorative's model as the world makes it, 0 for none.
func _decor_width() -> float:
	var data := Decoratives._kind_data_for(DECORATIVE)
	var kind := Decoratives._kind(DECORATIVE, data)
	if kind == null or kind.model_meshes.is_empty() or kind.model_meshes[0] == null:
		return 0.0
	return snappedf((kind.model_meshes[0] as Mesh).get_aabb().size.x, 0.01)


## A native library without the check, as none at all.
func _unchecked() -> void:
	var native: RefCounted = ModelTextures._nat()
	var made := ModelTextures.parse_glb(box().glb())
	ModelTextures._native_inst = RefCounted.new()
	lines.take()
	var ok := ModelFile._sound("a.glb", made) and ModelFile._sound("b.glb", made)
	ModelTextures._native_inst = native
	var said := lines.take()
	check(ok and said.size() == 1 and said[0].contains("aren't checked"), "without the native library's check models are read, and the log says so once %s" % [said])
	check(ModelFile._sound("a.glb", made) and lines.take().is_empty(), "with it nothing is said")


## A box on a bone that turns.
static func _rigged(size: float, bad: bool) -> Made:
	var m := with_bones(["JOINTS_0", "WEIGHTS_0"], 5121, 1, 2, size)
	var spots: Array = [0.0, 0.0, 0.0, 0.0, 0.5, 0.0]
	m.doc["animations"] = [{"name": "Idle1", "samplers": [{"input": m.floats([0.0, 1.0], "SCALAR", 2), "output": m.floats(spots, "VEC3", 2)}],
		"channels": [{"sampler": 0, "target": {"node": m.doc["skins"][0]["joints"][0], "path": "translation"}}]}]
	if bad:
		m.accessor("NORMAL")["componentType"] = 5120 + 100
	return m


## Sound files of every shape the check knows are read by each reader, without a line.
func _sound() -> void:
	var known := Array(GLTFDocument.get_supported_gltf_extensions())
	known.sort()
	check(known == EXTENSIONS, "the check knows each extension Godot's reader acts on %s" % [known if known != EXTENSIONS else []])
	var wrong := PackedStringArray()
	var shapes := sound()
	var at := root_dir.path_join("sound/a.glb")
	lines.take()
	for shape: String in shapes:
		_write(at, (shapes[shape] as Made).glb())
		var t0 := Time.get_ticks_msec()
		var load := ModelLibrary.Load.new()
		load.path = at
		load.run()
		var scene := CharacterGltf._load_gltf_scene(at)
		if not load.ok or scene == null or ItemModels.read(at) == null:
			wrong.append(shape)
		if Time.get_ticks_msec() - t0 > 1000:
			print("  %s: %d ms" % [shape, Time.get_ticks_msec() - t0])
		if scene != null:
			scene.free()
	var said := lines.take()
	check(wrong.is_empty() and said.is_empty(), "sound files are read (%d shapes) %s %s" % [shapes.size(), wrong, said])


## Clips of what isn't shown: the model is read and what else its clip moves stays.
func _unshown() -> void:
	var at := root_dir.path_join("sound/unshown.glb")
	_write(at, with_unshown().glb())
	lines.take()
	var scene := CharacterGltf._load_gltf_scene(at)
	var tracks: Array = []
	for p: AnimationPlayer in scene.find_children("*", "AnimationPlayer", true, false) if scene != null else []:
		for name in p.get_animation_list():
			var clip := p.get_animation(name)
			for t in clip.get_track_count():
				tracks.append("%s %d" % [clip.track_get_path(t), clip.track_get_key_count(t)])
	if scene != null:
		scene.free()
	check(tracks == ["top/body 31", "top 31"] and lines.take().is_empty(), "%d parts of a clip that aren't shown are left out, its others stay %s" % [UNSHOWN.size(), tracks])


## A picture that nothing shows and the reader doesn't know: its bytes don't reach the reader, and those after it keep
## their numbers.
func _beside() -> void:
	for extension: String in ["MSFT_texture_dds", "EXT_texture_avif", ""]:
		var at := root_dir.path_join("sound/beside.glb")
		_write(at, with_beside(extension).glb())
		lines.take()
		var state := GLTFState.new()
		var err := ModelFile.append(GLTFDocument.new(), state, at)
		var made := state.get_images()
		var names := [state.get_textures()[0].src_image, state.get_textures()[1].src_image] if err == OK else []
		var first: Dictionary = state.json.get("images", [{}])[0]
		check(err == OK and made.size() == 3 and made[0] == null and names == [1, 2] and not first.has("bufferView") and first.get("uri", "") == ModelFile.NO_PICTURE
				and made[1].get_image().get_pixel(0, 0).is_equal_approx(Color.ORANGE) and lines.take().is_empty(),
				"an unused picture of another kind (%s) isn't read, and the others keep their places" % (extension if extension != "" else "a bare WebP"))


## A model whose edges on the ground are thousands of tiles long gets no feet (contact_shade_native.cpp feet_of).
func _ground() -> void:
	var feet: Array = []
	var t0 := 0
	for size: float in [1.0, 1000000.0]:
		var load := ModelLibrary.Load.new()
		load.path = root_dir.path_join("sound/ground-%d.glb" % int(size))
		_write(load.path, box(size).glb())
		t0 = Time.get_ticks_msec()
		load.run()
		feet.append([load.ok, load.contact.size()])
	check(feet == [[true, 1], [true, 0]] and Time.get_ticks_msec() - t0 < 1000, "a ground edge a million tiles long: no feet, and quickly %s" % [feet])


## A model whose lists share large views is read with a view of its own for each, and is the same.
func _views() -> void:
	var wrong := PackedStringArray()
	var shapes := sound()
	for shape: String in ["a box", "one set of bones", "a clip", "a corner written over", "only one corner written", "a shape to change into",
			"places and normals mixed", "indices of a byte", "clips of shapes, and by pointers"]:
		var m: Made = shapes[shape]
		for i in 7:
			m.doc["meshes"][0]["primitives"].append(m.prim())
		m.data.resize(m.data.size() + (3 << 20))
		for view: Dictionary in m.doc["bufferViews"]:
			view["byteLength"] = m.data.size() - int(view["byteOffset"])
		var glb := ModelTextures.parse_glb(m.glb())
		var before := _arrays(glb["bytes"])
		var views: int = glb["doc"]["bufferViews"].size()
		if not ModelFile.whole(shape, glb) or glb["doc"]["bufferViews"].size() <= views or before.is_empty() or _arrays(glb["bytes"]) != before:
			wrong.append(shape)
	check(wrong.is_empty(), "lists that share large views get their own, and the model is the same %s" % wrong)
	var small := ModelTextures.parse_glb(with_one_view(1, 1).glb())
	var bytes: PackedByteArray = small["bytes"]
	check(ModelFile.whole("small.glb", small) and small["bytes"] == bytes, "a file with little to copy goes as it is")


## What Godot's reader makes of a model: each surface's arrays and shapes.
static func _arrays(bytes: PackedByteArray) -> Array:
	var state := GLTFState.new()
	GLTFDocument.new().append_from_buffer(bytes, "", state)
	var surfaces: Array = []
	for g: GLTFMesh in state.meshes:
		for s in g.mesh.get_surface_count():
			surfaces.append([g.mesh.get_surface_arrays(s), range(g.mesh.get_blend_shape_count()).map(func(b: int) -> Array: return g.mesh.get_surface_blend_shape_arrays(s, b))])
	return surfaces


## Every model of Zenith's own packs passes, and of the zip `--models-zip` names.
func _own_models() -> void:
	var files := PackedStringArray()
	_find(ModelPacks.BUILTIN_DIR.trim_suffix("/"), files)
	var refused := PackedStringArray()
	var t0 := Time.get_ticks_usec()
	var spent := 0
	for file in files:
		var read := ModelTextures.read_glb(file)
		t0 = Time.get_ticks_usec()
		if read.is_empty() or not ModelFile.whole(file, read):
			refused.append(file)
		spent += Time.get_ticks_usec() - t0
	check(files.size() > 100 and refused.is_empty(), "the built-in packs' %d models pass (%.1f ms) %s" % [files.size(), spent / 1000.0, refused])
	var zip := _arg("--models-zip")
	if zip == "":
		return
	var reader := ZIPReader.new()
	var count := 0
	refused.clear()
	spent = 0
	if reader.open(zip) == OK:
		for file in reader.get_files():
			if file.get_extension().to_lower() == "glb":
				count += 1
				var read := ModelTextures.parse_glb(reader.read_file(file))
				t0 = Time.get_ticks_usec()
				if read.is_empty() or not ModelFile.whole(file, read):
					refused.append(file)
				spent += Time.get_ticks_usec() - t0
	check(count > 0 and refused.is_empty(), "%s: its %d models pass (%.1f ms) %s" % [zip.get_file(), count, spent / 1000.0, refused])


func _find(dir: String, into: PackedStringArray) -> void:
	for file in DirAccess.get_files_at(dir):
		if file.get_extension().to_lower() == "glb":
			into.append(dir.path_join(file))
	for sub in DirAccess.get_directories_at(dir):
		_find(dir.path_join(sub), into)
