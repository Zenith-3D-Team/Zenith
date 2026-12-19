extends SceneTree
## Models whose pictures are WebP (EXT_texture_webp, as tools/models/compress_pack.py writes a shipped
## pack) load at run time with every texture: Godot 4.8's own glTF reader (GLTFDocument, the
## --model-pictures=godot and item_models.gd path) and Zenith's wired reader (model_textures.gd: the
## pictures left out of Godot's reader, decoded with Image.load_webp_from_buffer) both give each
## material its base colour and normal textures at the picture's size, the lossless ones pixel for
## pixel; strip_pictures hands Godot's reader no WebP extension; --webp-wire=off reads such a file the
## old way (Godot's reader) and still gets the textures; a WebP with a PNG fallback (extensionsUsed only)
## loads too. With `-- --glb=<path>` (repeatable) a real converted model is checked the same way:
## every material slot its JSON names gets a texture of its picture's size in both readers.
##   godot --headless --audio-driver Dummy --path client -s res://tests/model_webp_test.gd [-- --glb=<file.glb>]

const ModelTextures := preload("res://scripts/world/model_textures.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const TestEnv := preload("res://tests/test_env.gd")

var fails := 0


func check(ok: bool, what: String) -> void:
	print(("ok   " if ok else "FAIL ") + what)
	if not ok:
		fails += 1


func _initialize() -> void:
	TestEnv.isolate("model-webp-test")
	ModelTextures.disk_cache = false
	var was_comp := ModelTextures.compress_textures
	var base := _pattern(64, 32, false)
	var normal := _pattern(32, 16, true)
	var plain := _fixture("webp", base, normal, false)
	_check_godot_reader(plain, base, normal, "WebP only")
	ModelTextures.compress_textures = false
	_check_wired(plain, base, normal, "WebP only")
	ModelTextures.compress_textures = was_comp
	_check_strip(plain)
	ModelTextures.webp_wire = false
	var old := ModelLibrary.Load.read_model(plain, true)
	check(not bool(old["wired"]), "--webp-wire=off: a WebP model is read by Godot's reader (not wired)")
	_slots_sized(old["state"], base, normal, "--webp-wire=off")
	ModelTextures.webp_wire = true
	var fallback := _fixture("fallback", base, normal, true)
	_check_godot_reader(fallback, base, normal, "WebP with a PNG fallback")
	_slots_sized(ModelLibrary.Load.read_model(fallback, true)["state"], base, normal, "WebP with a PNG fallback, Zenith's reader")
	for a: String in OS.get_cmdline_user_args():
		if a.begins_with("--glb="):
			_check_real(a.trim_prefix("--glb="))
	print("MODEL WEBP FAILS: %d" % fails)
	TestEnv.clean()
	quit(1 if fails > 0 else 0)


## A picture of w x h with a different colour every pixel (opaque); `bumpy`: normal-map-like blues.
func _pattern(w: int, h: int, bumpy: bool) -> Image:
	var img := Image.create_empty(w, h, false, Image.FORMAT_RGBA8)
	for y in h:
		for x in w:
			if bumpy:
				img.set_pixel(x, y, Color8(128 + (x * 7) % 64, 128 + (y * 11) % 64, 255, 255))
			else:
				img.set_pixel(x, y, Color8((x * 4) % 256, (y * 8) % 256, (x * y) % 256, 255))
	return img


## A one-quad .glb in user:// with a base colour and a normal picture, both lossless WebP, as
## compress_pack.py writes them (EXT_texture_webp required, no plain source); `fallback`: each texture
## also has a PNG source and the extension is only used, not required.
func _fixture(tag: String, base: Image, normal: Image, fallback: bool) -> String:
	var path := ProjectSettings.globalize_path("user://model_webp_test_%s.glb" % tag)
	var bin: Array = [PackedByteArray()]
	var views: Array = []
	var accessors: Array = []
	var floats := func(values: Array) -> PackedByteArray: return PackedFloat32Array(values).to_byte_array()
	var attrs := {
		"POSITION": _view(bin, views, accessors, floats.call([0, 0, 0, 1, 0, 0, 0, 0, 1, 1, 0, 1]), "VEC3", 5126, 4, [0, 0, 0], [1, 0, 1]),
		"NORMAL": _view(bin, views, accessors, floats.call([0, 1, 0, 0, 1, 0, 0, 1, 0, 0, 1, 0]), "VEC3", 5126, 4),
		"TEXCOORD_0": _view(bin, views, accessors, floats.call([0, 0, 1, 0, 0, 1, 1, 1]), "VEC2", 5126, 4)}
	var indices := _view(bin, views, accessors, PackedInt32Array([0, 2, 1, 1, 2, 3]).to_byte_array(), "SCALAR", 5125, 6)
	var images: Array = []
	var textures: Array = []
	for pic: Image in [base, normal]:
		images.append({"bufferView": _view(bin, views, [], pic.save_webp_to_buffer(false), "", 0, 0), "mimeType": "image/webp"})
		var tex := {"sampler": 0, "extensions": {"EXT_texture_webp": {"source": images.size() - 1}}}
		if fallback:
			images.append({"bufferView": _view(bin, views, [], pic.save_png_to_buffer(), "", 0, 0), "mimeType": "image/png"})
			tex["source"] = images.size() - 1
		textures.append(tex)
	var mat := {"name": "Webp_" + tag, "pbrMetallicRoughness": {"baseColorTexture": {"index": 0}}, "normalTexture": {"index": 1}}
	var doc := {"asset": {"version": "2.0"}, "scene": 0, "scenes": [{"nodes": [0]}],
		"nodes": [{"name": "body", "mesh": 0}], "meshes": [{"primitives": [{"attributes": attrs, "indices": indices, "material": 0}]}],
		"materials": [mat], "samplers": [{"magFilter": 9729, "minFilter": 9987}], "images": images, "textures": textures,
		"buffers": [{"byteLength": (bin[0] as PackedByteArray).size()}], "bufferViews": views, "accessors": accessors,
		"extensionsUsed": ["EXT_texture_webp"]}
	if not fallback:
		doc["extensionsRequired"] = ["EXT_texture_webp"]
	var text := JSON.stringify(doc).to_utf8_buffer()
	while text.size() % 4 != 0:
		text.append(0x20)
	var data: PackedByteArray = bin[0]
	var out := FileAccess.open(path, FileAccess.WRITE)
	out.store_32(0x46546C67)
	out.store_32(2)
	out.store_32(12 + 8 + text.size() + 8 + data.size())
	out.store_32(text.size())
	out.store_32(0x4E4F534A)
	out.store_buffer(text)
	out.store_32(data.size())
	out.store_32(0x004E4942)
	out.store_buffer(data)
	out.close()
	return path


func _view(bin: Array, views: Array, accessors: Array, bytes: PackedByteArray, type: String, component: int, count: int,
		lo: Array = [], hi: Array = []) -> int:
	var data: PackedByteArray = bin[0]
	views.append({"buffer": 0, "byteOffset": data.size(), "byteLength": bytes.size()})
	data.append_array(bytes)
	while data.size() % 4 != 0:
		data.append(0)
	bin[0] = data
	if type == "":
		return views.size() - 1
	var accessor := {"bufferView": views.size() - 1, "componentType": component, "count": count, "type": type}
	if not lo.is_empty():
		accessor["min"] = lo
		accessor["max"] = hi
	accessors.append(accessor)
	return accessors.size() - 1


## Godot's glTF reader alone (GLTFDocument + generate_scene): the scene's mesh carries the material with both textures.
func _check_godot_reader(path: String, base: Image, normal: Image, what: String) -> void:
	var doc := GLTFDocument.new()
	var state := GLTFState.new()
	check(doc.append_from_file(path, state) == OK, "%s: Godot's glTF reader reads it" % what)
	_slots_sized(state, base, normal, what + ", Godot's reader")
	var scene := doc.generate_scene(state)
	var mesh_node := _first_mesh(scene)
	check(mesh_node != null, "%s: the scene has its mesh" % what)
	if mesh_node != null:
		var mat := mesh_node.mesh.surface_get_material(0) as BaseMaterial3D
		check(mat != null and mat.albedo_texture != null and mat.normal_texture != null,
			"%s: the mesh's material is bound with its base colour and normal textures" % what)
	if scene != null:
		scene.free()


func _first_mesh(n: Node) -> MeshInstance3D:
	if n == null:
		return null
	if n is MeshInstance3D and (n as MeshInstance3D).mesh != null:
		return n
	for c in n.get_children():
		var m := _first_mesh(c)
		if m != null:
			return m
	return null


## Zenith's wired reader (model_library.gd Load.read_model): pictures decoded by Zenith, lossless ones exact.
func _check_wired(path: String, base: Image, normal: Image, what: String) -> void:
	var read := ModelLibrary.Load.read_model(path, true)
	check(bool(read["wired"]), "%s: Zenith wires a WebP model (its pictures left out of Godot's reader)" % what)
	_slots_sized(read["state"], base, normal, what + ", wired")
	var mat := (read["state"] as GLTFState).get_materials()[0] as BaseMaterial3D
	if mat != null and mat.albedo_texture != null:
		var got := mat.albedo_texture.get_image()
		if got.is_compressed():
			got.decompress()
		got.convert(Image.FORMAT_RGBA8)
		var same := got.get_width() == base.get_width() and got.get_height() == base.get_height()
		for y in (base.get_height() if same else 0):
			for x in base.get_width():
				if got.get_pixel(x, y).to_rgba32() != base.get_pixel(x, y).to_rgba32():
					same = false
		check(same, "%s: the wired base colour is the lossless picture pixel for pixel" % what)


func _slots_sized(state: GLTFState, base: Image, normal: Image, what: String) -> void:
	if state == null or state.get_materials().is_empty():
		check(false, "%s: read with a material" % what)
		return
	var mat := state.get_materials()[0] as BaseMaterial3D
	check(mat != null and mat.albedo_texture != null and mat.albedo_texture.get_size() == Vector2(base.get_size()),
		"%s: base colour texture %s" % [what, str(mat.albedo_texture.get_size()) if mat != null and mat.albedo_texture != null else "none"])
	check(mat != null and mat.normal_texture != null and mat.normal_texture.get_size() == Vector2(normal.get_size()),
		"%s: normal texture %s" % [what, str(mat.normal_texture.get_size()) if mat != null and mat.normal_texture != null else "none"])
	check(mat != null and mat.normal_enabled, "%s: normal map on" % what)


func _check_strip(path: String) -> void:
	var read := ModelTextures.read_glb(path)
	var stripped := ModelTextures.parse_glb(ModelTextures.strip_pictures(read))
	var doc: Dictionary = stripped.get("doc", {})
	check(not "EXT_texture_webp" in doc.get("extensionsUsed", []) and not doc.has("extensionsRequired"),
		"strip_pictures: the stand-in PNGs need no WebP extension")
	var ok := true
	for t: Dictionary in doc.get("textures", []):
		ok = ok and int(t.get("source", -1)) >= 0 and not (t.get("extensions", {}) as Dictionary).has("EXT_texture_webp")
	check(ok and not (doc.get("textures", []) as Array).is_empty(), "strip_pictures: each texture shows its stand-in by a plain source")


## A real converted model: every material slot its JSON names gets a texture of that picture's size, in both readers.
func _check_real(path: String) -> void:
	var read := ModelTextures.read_glb(path)
	check(not read.is_empty(), "%s: a .glb" % path.get_file())
	if read.is_empty():
		return
	var doc: Dictionary = read["doc"]
	check("EXT_texture_webp" in doc.get("extensionsRequired", []), "%s: requires EXT_texture_webp" % path.get_file())
	var sizes := {}  # image index -> Vector2i
	var bin: PackedByteArray = read["bytes"]
	for i in (doc.get("images", []) as Array).size():
		var pic: Dictionary = doc["images"][i]
		var view: Dictionary = doc["bufferViews"][int(pic["bufferView"])]
		var at := int(read["bin_at"]) + int(view.get("byteOffset", 0))
		var img := Image.new()
		var bytes := bin.slice(at, at + int(view["byteLength"]))
		var err := img.load_webp_from_buffer(bytes) if str(pic.get("mimeType")) == "image/webp" else img.load_png_from_buffer(bytes)
		check(err == OK, "%s: picture %d decodes (%s)" % [path.get_file(), i, pic.get("mimeType")])
		sizes[i] = img.get_size()
	var expect: Array = []  # [material index, param, size]
	for mi in (doc.get("materials", []) as Array).size():
		var m: Dictionary = doc["materials"][mi]
		for slot: Array in ModelTextures.SLOTS:
			var info: Variant = m
			for key: String in slot[0]:
				info = (info as Dictionary).get(key) if info is Dictionary else null
			if info is Dictionary and (info as Dictionary).has("index"):
				var src := ModelTextures.tex_source(doc["textures"][int(info["index"])])
				expect.append([mi, int(slot[1][0]), sizes.get(src, Vector2i.ZERO)])
	for wired_read in [true, false]:
		ModelTextures.own_pictures = wired_read
		var t := Time.get_ticks_usec()
		var r := ModelLibrary.Load.read_model(path, true)
		var ms := (Time.get_ticks_usec() - t) / 1000.0
		var how := "wired" if wired_read else "Godot's reader"
		check(bool(r["wired"]) == wired_read, "%s: read %s (%.0f ms)" % [path.get_file(), how, ms])
		var mats := (r["state"] as GLTFState).get_materials()
		var bad := 0
		for e: Array in expect:
			var mat := mats[int(e[0])] as BaseMaterial3D
			var tex: Texture2D = mat.get_texture(int(e[1])) if mat != null else null
			if tex == null or Vector2i(tex.get_size()) != e[2]:
				bad += 1
		check(bad == 0, "%s, %s: %d texture slots, each the picture's size (%d wrong)" % [path.get_file(), how, expect.size(), bad])
	ModelTextures.own_pictures = true
