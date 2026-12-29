extends SceneTree
## Model packs and saved backdrops are read as data (model_file.gd, backdrop_list.gd _index):
## - a model that keeps its pictures and buffers in files of its own gives the same mesh and pictures as one with
##   everything inside, .glb and .gltf, through every reader (the buildings' with both its switches, the items',
##   the character's), whatever a picture's name ends in;
## - only the bytes of a file beside the model or below it are used, and only as a picture or a buffer: a resource
##   in the pack is never loaded (each one here would write ran.txt), the rest of the model loads, and the log has
##   one line with the pack, the model and the file;
## - the same for a zipped pack, whose files stay in its own folder;
## - the backdrops' index keeps its names and times, and takes nothing else.
##   godot --headless --audio-driver Dummy --path client -s res://tests/files_as_data_test.gd

const ModelTextures := preload("res://scripts/world/model_textures.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const ModelPacks := preload("res://scripts/world/model_packs.gd")
const ItemModels := preload("res://scripts/world/item_models.gd")
const CharacterGltf := preload("res://scripts/player/character_gltf.gd")
const SafeDelete := preload("res://scripts/safe_delete.gd")
const TestEnv := preload("res://tests/test_env.gd")

const VERTS := [0, 0, 0, 1, 0, 0, 0, 0, 1, 1, 0, 1]
const READERS := ["building", "building, plain", "item", "character"]

var fails := 0
var root_dir := ""  # the test's folder
var models := ""  # root_dir/folder/My pack/entities: the models of a pack in a models folder
var marker := ""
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


func check(ok: bool, what: String) -> void:
	print(("ok   " if ok else "FAIL ") + what)
	if not ok:
		fails += 1


func _initialize() -> void:
	TestEnv.isolate("files-as-data-test")
	OS.add_logger(lines)
	ModelTextures.disk_cache = false
	ModelTextures.compress_textures = false
	root_dir = ProjectSettings.globalize_path("user://files-as-data")
	marker = root_dir.path_join("ran.txt")
	models = root_dir.path_join("folder/My pack/entities")
	for dir: String in ["", "folder", "folder/My pack", "folder/My pack/entities", "folder/My pack/entities/sub"]:
		_fill(root_dir.path_join(dir))
	_model(models.path_join("wooden-chest.glb"), "bump.png", "bump.png")
	ModelPacks.configure(root_dir.path_join("folder"), [], [])
	ModelPacks.wait()
	for ext: String in ["glb", "gltf"]:
		_same_as_inside(ext)
		_names(ext)
		_buffers(ext)
	_odd_models()
	_links()
	_on_a_worker()
	_zipped()
	_backdrops()
	_would_run()
	OS.remove_logger(lines)
	print("FILES AS DATA FAILS: %d" % fails)
	TestEnv.clean()
	quit(1 if fails > 0 else 0)


func _pattern(w: int, h: int) -> Image:
	var img := Image.create_empty(w, h, false, Image.FORMAT_RGBA8)
	for y in h:
		for x in w:
			img.set_pixel(x, y, Color8((x * 30) % 256, (y * 50) % 256, 90, 255))
	return img


func _write(path: String, bytes: PackedByteArray) -> void:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_buffer(bytes)
	f.close()


func _write_text(path: String, text: String) -> void:
	_write(path, text.to_utf8_buffer())


## The files a model here can name, in one folder.
func _fill(dir: String) -> void:
	var png := _pattern(8, 4).save_png_to_buffer()
	_write(dir.path_join("base colour.png"), png)
	_write(dir.path_join("photo.png"), _pattern(8, 4).save_jpg_to_buffer(1.0))
	_write(dir.path_join("web.dat"), _pattern(8, 4).save_webp_to_buffer(false))
	_write(dir.path_join("bump.png"), _pattern(4, 4).save_png_to_buffer())
	_write_text(dir.path_join("words.png"), "not a picture")
	_write(dir.path_join("empty.png"), PackedByteArray())
	_write_text(dir.path_join("look.tres"), _resource())
	for name: String in ["imported.png", "remapped.png"]:
		_write(dir.path_join(name), png)
	_write_text(dir.path_join("imported.png.import"), "[remap]\n\nimporter=\"texture\"\ntype=\"ImageTexture\"\npath=\"%s\"\n" % dir.path_join("look.tres"))
	_write_text(dir.path_join("remapped.png.remap"), "[remap]\n\npath=\"%s\"\n" % dir.path_join("look.tres"))


## A resource that writes ran.txt when it is loaded.
func _resource() -> String:
	return "[gd_resource type=\"ImageTexture\" load_steps=2 format=3]\n\n[sub_resource type=\"GDScript\" id=\"1\"]\n" \
		+ "script/source = \"extends ImageTexture\nfunc _init() -> void:\n\tFileAccess.open(\\\"%s\\\", FileAccess.WRITE).store_string(\\\"ran\\\")\n\"\n\n" % marker \
		+ "[resource]\nscript = SubResource(\"1\")\n"


func _ran() -> bool:
	var ran := FileAccess.file_exists(marker)
	DirAccess.remove_absolute(marker)
	return ran


## A quad with a base colour and a normal picture, as a .glb or a .gltf at `path`. `base`, `bump`: a file's name,
## or the picture's bytes (PNG) to keep inside; `buffer`: the mesh's file's name, "" to keep it inside.
func _model(path: String, base: Variant, bump: Variant, buffer := "") -> String:
	var glb := path.ends_with(".glb")
	var mesh := PackedByteArray()
	var views: Array = []
	for part: PackedByteArray in [PackedFloat32Array(VERTS).to_byte_array(), PackedFloat32Array([0, 1, 0, 0, 1, 0, 0, 1, 0, 0, 1, 0]).to_byte_array(),
			PackedFloat32Array([0, 0, 1, 0, 0, 1, 1, 1]).to_byte_array(), PackedInt32Array([0, 2, 1, 1, 2, 3]).to_byte_array()]:
		views.append({"buffer": 0, "byteOffset": mesh.size(), "byteLength": part.size()})
		mesh.append_array(part)
	var buffers: Array = [{"byteLength": mesh.size()}]
	var chunk := PackedByteArray()
	if buffer != "":
		_write(path.get_base_dir().path_join("mesh.bin"), mesh)
		buffers[0]["uri"] = buffer
	elif glb:
		chunk = mesh
	else:
		buffers[0]["uri"] = "data:application/octet-stream;base64," + Marshalls.raw_to_base64(mesh)
	var images: Array = []
	for pic: Variant in [base, bump]:
		if pic is String:
			images.append({"uri": pic})
		elif glb and buffer == "":
			while chunk.size() % 4 != 0:
				chunk.append(0)
			views.append({"buffer": 0, "byteOffset": chunk.size(), "byteLength": (pic as PackedByteArray).size()})
			chunk.append_array(pic)
			images.append({"bufferView": views.size() - 1, "mimeType": "image/png"})
			buffers[0]["byteLength"] = chunk.size()
		else:
			images.append({"uri": "data:image/png;base64," + Marshalls.raw_to_base64(pic)})
	var doc := {"asset": {"version": "2.0"}, "scene": 0, "scenes": [{"nodes": [0]}], "nodes": [{"name": "body", "mesh": 0}],
		"meshes": [{"primitives": [{"attributes": {"POSITION": 0, "NORMAL": 1, "TEXCOORD_0": 2}, "indices": 3, "material": 0}]}],
		"materials": [{"pbrMetallicRoughness": {"baseColorTexture": {"index": 0}}, "normalTexture": {"index": 1}}],
		"textures": [{"source": 0}, {"source": 1}], "images": images, "buffers": buffers, "bufferViews": views,
		"accessors": [{"bufferView": 0, "componentType": 5126, "count": 4, "type": "VEC3", "min": [0, 0, 0], "max": [1, 0, 1]},
			{"bufferView": 1, "componentType": 5126, "count": 4, "type": "VEC3"}, {"bufferView": 2, "componentType": 5126, "count": 4, "type": "VEC2"},
			{"bufferView": 3, "componentType": 5125, "count": 6, "type": "SCALAR"}]}
	var text := JSON.stringify(doc).to_utf8_buffer()
	if not glb:
		_write(path, text)
		return path
	while text.size() % 4 != 0:
		text.append(0x20)
	while chunk.size() % 4 != 0:
		chunk.append(0)
	var out := PackedByteArray()
	out.resize(20)
	out.encode_u32(0, 0x46546C67)
	out.encode_u32(4, 2)
	out.encode_u32(8, 20 + text.size() + (8 + chunk.size() if not chunk.is_empty() else 0))
	out.encode_u32(12, text.size())
	out.encode_u32(16, 0x4E4F534A)
	out.append_array(text)
	if not chunk.is_empty():
		var head := PackedByteArray()
		head.resize(8)
		head.encode_u32(0, chunk.size())
		head.encode_u32(4, 0x004E4942)
		out.append_array(head)
		out.append_array(chunk)
	_write(path, out)
	return path


## What a reader makes of the model: {} when it can't read it, else {"verts", "base", "bump"} (an item's
## pictures are in its material's place, so only its vertices are given).
func _read(reader: String, path: String) -> Dictionary:
	if reader == "item":
		var mesh := ItemModels._read_gltf(path, false, true)
		return {"verts": mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX]} if mesh != null else {}
	if reader == "character":
		var scene := CharacterGltf._load_gltf_scene(path)
		if scene == null:
			return {}
		var node: MeshInstance3D = scene.find_children("*", "MeshInstance3D", true, false)[0]
		var out := _look(node.mesh.surface_get_arrays(0), node.mesh.surface_get_material(0))
		scene.free()
		return out
	var plain := reader == "building, plain"
	ModelTextures.own_pictures = not plain
	ModelLibrary.Load.read_once = not plain
	var state: GLTFState = ModelLibrary.Load.read_model(path, true)["state"]
	ModelTextures.own_pictures = true
	ModelLibrary.Load.read_once = true
	if state == null:
		return {}
	var importer: ImporterMesh = state.get_meshes()[0].mesh
	return _look(importer.get_surface_arrays(0), state.get_materials()[0])


func _look(arrays: Array, material: Material) -> Dictionary:
	var base := material as BaseMaterial3D
	return {"verts": arrays[Mesh.ARRAY_VERTEX], "base": base.albedo_texture, "bump": base.normal_texture}


func _is_quad(got: Dictionary) -> bool:
	return not got.is_empty() and (got["verts"] as PackedVector3Array).size() == 4 \
			and (got["verts"] as PackedVector3Array)[3].is_equal_approx(Vector3(1, 0, 1))


## Whether two textures show the same picture (`loose`: as far as a JPEG keeps it).
func _same(a: Texture2D, b: Image, loose := false) -> bool:
	if a == null or a.get_width() != b.get_width() or a.get_height() != b.get_height():
		return false
	var img := a.get_image()
	for y in b.get_height():
		for x in b.get_width():
			var p := img.get_pixel(x, y)
			var q := b.get_pixel(x, y)
			if maxf(absf(p.r - q.r), maxf(absf(p.g - q.g), absf(p.b - q.b))) > (0.2 if loose else 0.001):
				return false
	return true


## A model with files of its own gives what the same one with everything inside gives.
func _same_as_inside(ext: String) -> void:
	var dir := models
	var base := _pattern(8, 4)
	var bump := _pattern(4, 4)
	var inside := _model(dir.path_join("inside." + ext), base.save_png_to_buffer(), bump.save_png_to_buffer())
	var cases := {
		"all inside": inside,
		"pictures beside it": _model(dir.path_join("pictures." + ext), "base%20colour.png", "sub/bump.png"),
		"a JPEG named .png": _model(dir.path_join("photo." + ext), "photo.png", "./bump.png"),
		"a WebP of any name": _model(dir.path_join("web." + ext), "web.dat", "sub\\bump.png"),
		"its mesh beside it too": _model(dir.path_join("apart." + ext), "base%20colour.png", "bump.png", "mesh.bin"),
		"its mesh beside it, pictures inside": _model(dir.path_join("half." + ext), base.save_png_to_buffer(), bump.save_png_to_buffer(), "mesh.bin"),
	}
	lines.take()
	for what: String in cases:
		for reader: String in READERS:
			var got := _read(reader, cases[what])
			var ok := _is_quad(got)
			if ok and got.has("base"):
				ok = _same(got["base"], base, what.contains("JPEG")) and _same(got["bump"], bump)
			check(ok, ".%s, %s (%s): the mesh and both pictures" % [ext, what, reader])
	var said := lines.take()
	check(said.is_empty(), ".%s: nothing to say about any of them: %s" % [ext, said])


## Names of a picture: the file's own bytes or nothing, and the rest of the model.
func _names(ext: String) -> void:
	var dir := models
	var shown := {"imported.png": true, "remapped.png": true}
	var names: Array = shown.keys() + ["look.tres", "./look.tres", "sub/look.tres", "sub\\look.tres", "look%2Etres", "../look.tres", "..\\look.tres",
		"%2e%2e/look.tres", "sub/../look.tres", dir.path_join("look.tres"), "file://" + dir.path_join("look.tres"),
		"user://files-as-data/look.tres", "res://icon.svg", "uid://b", "https://example.invalid/a.png", "/look.tres", "words.png",
		"empty.png", "missing.png", "sub", "", 7, {"a": 1}]
	for i in names.size():
		var path := _model(dir.path_join("named-%d.%s" % [i, ext]), names[i] if names[i] is String else "", "bump.png")
		if not names[i] is String:
			_put_uri(path, names[i])
		for reader: String in READERS:
			_ran()
			lines.take()
			var got := _read(reader, path)
			var ran := _ran()
			var said := lines.take()
			var ok := _is_quad(got) and not ran
			if ok and got.has("base"):
				ok = _same(got["bump"], _pattern(4, 4)) and (_same(got["base"], _pattern(8, 4)) if shown.has(names[i]) else got["base"] == null)
			var quiet: bool = shown.has(names[i])
			ok = ok and (said.is_empty() if quiet else said.size() == 1 and said[0].contains(path.get_file()) and said[0].contains("My pack/"))
			check(ok, ".%s, a picture named %s (%s): %s, the rest loads%s" % [ext, JSON.stringify(names[i]).replace(root_dir, "..."), reader,
				"its own bytes" if quiet else "left out with one line", "" if ok else " | ran %s, said %s, got %s" % [ran, said, got]])


## The first picture's uri in the model at `path` as `value` (not a text).
func _put_uri(path: String, value: Variant) -> void:
	var bytes := FileAccess.get_file_as_bytes(path)
	var was := "\"uri\":\"\""
	var now := "\"uri\":" + JSON.stringify(value)
	if path.ends_with(".gltf"):
		_write_text(path, bytes.get_string_from_utf8().replace(was, now))
		return
	var glb := ModelTextures.parse_glb(bytes)
	(glb["doc"] as Dictionary)["images"][0]["uri"] = value
	var text := JSON.stringify(glb["doc"]).to_utf8_buffer()
	while text.size() % 4 != 0:
		text.append(0x20)
	var out := bytes.slice(0, 12)
	out.resize(20)
	out.encode_u32(12, text.size())
	out.encode_u32(16, 0x4E4F534A)
	out.append_array(text)
	out.append_array(bytes.slice(int(glb["bin_at"]) - 8))
	out.encode_u32(8, out.size())
	_write(path, out)


## A mesh's file by the same rule; a model without it can't be read, which is no crash.
func _buffers(ext: String) -> void:
	var dir := models
	_write(dir.get_base_dir().path_join("mesh.bin"), PackedByteArray([1, 2, 3, 4]))
	for name: String in ["../mesh.bin", dir.path_join("mesh.bin"), "missing.bin", "sub/empty.png", "words.png"]:
		var path := _model(dir.path_join("buffer." + ext), "bump.png", "bump.png", name)
		for reader: String in READERS:
			lines.take()
			var got := _read(reader, path)
			var said := Array(lines.take()).filter(func(line: String) -> bool: return line.contains(" left out: "))
			check(got.is_empty() and said.size() == 1, ".%s, its mesh in %s (%s): can't be read, one line why: %s" % [ext, name.replace(root_dir, "..."), reader, said])


## Models that are put together a little differently.
func _odd_models() -> void:
	var big := _pattern(256, 256)
	_write(models.path_join("big.png"), big.save_png_to_buffer())
	var one: Dictionary = ModelLibrary.Load.read_model(_model(models.path_join("one.glb"), "big.png", "bump.png"), true)
	var two: Dictionary = ModelLibrary.Load.read_model(_model(models.path_join("two.glb"), "big.png", "./big.png"), true)
	check(two["state"] != null and (two["read"]["bytes"] as PackedByteArray).size() <= (one["read"]["bytes"] as PackedByteArray).size(),
		"a file named twice is held once")
	# A name with a vertical tab, and one with a backslash before a v.
	var path := _model(models.path_join("tab.gltf"), "base%20colour.png", "bump.png")
	_write_text(path, FileAccess.get_file_as_string(path).replace("\"body\"", "\"bo\\u000bdy\\\\v\""))
	var state: GLTFState = ModelLibrary.Load.read_model(path, true)["state"]
	check(state != null and state.get_nodes()[0].original_name == "bo\u000bdy\\v", "a name with a vertical tab is kept")
	# A picture that is a file and a part of the buffer in one, without its type: the file, as Godot takes it.
	path = _model(models.path_join("both.gltf"), "base%20colour.png", "bump.png")
	_write_text(path, FileAccess.get_file_as_string(path).replace("{\"uri\":\"base%20colour.png\"}", "{\"bufferView\":0,\"uri\":\"base%20colour.png\"}"))
	for reader: String in READERS:
		var got := _read(reader, path)
		check(_is_quad(got) and (not got.has("base") or _same(got["base"], _pattern(8, 4))), "a picture given in two ways (%s): its file" % reader)


## A link in a pack leads out of it, so what is behind it isn't read; a models folder may be one itself.
func _links() -> void:
	var other := root_dir.path_join("other")
	_fill(other)
	var inner := models.path_join("linked")
	var outer := root_dir.path_join("folder link")
	if not (_make_link(inner, other) and _make_link(outer, root_dir.path_join("folder"))):
		check(false, "the test's links are made")
		return
	var path := _model(models.path_join("link.glb"), "linked/base%20colour.png", "bump.png")
	for reader: String in READERS:
		lines.take()
		var got := _read(reader, path)
		var said := lines.take()
		check(_is_quad(got) and got.get("base") == null and said.size() == 1 and said[0].contains("link"), "a picture behind a link (%s): left out with one line: %s" % [reader, said])
	path = _model(models.path_join("linked-folder.glb"), "base%20colour.png", "sub/bump.png")
	for reader: String in READERS:
		var got := _read(reader, path.replace(root_dir.path_join("folder"), outer))
		check(_is_quad(got) and (not got.has("base") or _same(got["base"], _pattern(8, 4)) and _same(got["bump"], _pattern(4, 4))) and lines.take().is_empty(),
			"a models folder that is a link (%s): its models are whole" % reader)
	for link: String in [inner, outer]:
		DirAccess.remove_absolute(link)  # (the link alone)
	check(FileAccess.file_exists(other.path_join("bump.png")) and FileAccess.file_exists(path), "the links are gone, not what they led to")


func _make_link(at: String, to: String) -> bool:
	var out: Array = []
	if OS.get_name() == "Windows":
		OS.execute("cmd", ["/c", "mklink", "/J", at.replace("/", "\\"), to.replace("/", "\\")], out, true)
	else:
		OS.execute("ln", ["-s", to, at], out, true)
	return SafeDelete.is_link(at)


## Models are read on worker threads.
func _on_a_worker() -> void:
	var path := _model(models.path_join("worker.glb"), "look.tres", "bump.png")
	var got: Array = [null]
	_ran()
	lines.take()
	var task := WorkerThreadPool.add_task(func() -> void: got[0] = ModelLibrary.Load.read_model(path, true)["state"])
	WorkerThreadPool.wait_for_task_completion(task)
	check(got[0] != null and not _ran() and lines.take().size() == 1, "on a worker thread: the same")


## A zipped pack, as a player puts it in the models folder.
func _zipped() -> void:
	var made := _model(root_dir.path_join("made/wooden-chest.glb"), "look.tres", "bump.png")
	var folder := root_dir.path_join("zips")
	DirAccess.make_dir_recursive_absolute(folder)
	var zip := ZIPPacker.new()
	zip.open(folder.path_join("Boxes.zip"))
	var files := {"Boxes/wooden-chest.glb": FileAccess.get_file_as_bytes(made), "Boxes/look.tres": _resource().to_utf8_buffer(),
		"Boxes/bump.png": _pattern(4, 4).save_png_to_buffer(), "../out-1.txt": "x".to_utf8_buffer(), "Boxes/../../out-2.txt": "x".to_utf8_buffer(),
		"Boxes\\..\\..\\out-3.txt": "x".to_utf8_buffer(), "/out-4.txt": "x".to_utf8_buffer()}
	for name: String in files:
		zip.start_file(name)
		zip.write_file(files[name])
		zip.close_file()
	zip.close()
	for when: String in ["just unpacked", "unpacked before"]:
		ModelPacks.configure("", [], [])
		ModelPacks.wait()
		ModelPacks.configure(folder, [], [])
		ModelPacks.wait()
		var path := ModelPacks.find("wooden-chest", true)
		check(ModelPacks.where(ModelPacks.pack_of(path)) == "Boxes.zip", "the zipped pack's model is in use, %s: %s" % [when, path.get_file()])
		for reader: String in READERS:
			_ran()
			lines.take()
			var got := _read(reader, path)
			var ran := _ran()
			var said := lines.take()
			check(_is_quad(got) and not ran and got.get("base") == null and said.size() == 1 and said[0].contains("Boxes.zip") and said[0].contains("wooden-chest.glb")
				and said[0].contains("look.tres"), "a zipped pack %s (%s): the rest loads, one line names the zip, the model and the file: %s" % [when, reader, said])
	var out := _find_out(ProjectSettings.globalize_path("user://"))
	check(out.is_empty(), "a zip's files stay in the pack's own folder: %s" % [out])
	ModelPacks.configure("", [], [])
	ModelPacks.wait()


## Last, as Godot keeps what it loaded: the test's resources do write ran.txt when Godot loads them.
func _would_run() -> void:
	for name: String in ["look.tres", "imported.png", "remapped.png"]:
		_ran()
		var res: Resource = ResourceLoader.load(models.path_join(name), "", ResourceLoader.CACHE_MODE_IGNORE_DEEP)
		check(res != null and _ran(), "%s would have been noticed" % name)


func _find_out(dir: String) -> Array:
	var out: Array = []
	for f in DirAccess.get_files_at(dir):
		if f.begins_with("out-"):
			out.append(dir.path_join(f))
	for d in DirAccess.get_directories_at(dir):
		out.append_array(_find_out(dir.path_join(d)))
	return out


## The backdrops' index: the names and times ConfigFile wrote (every Zenith so far) are read as they were, a
## renamed one is written so that ConfigFile reads it, and other values are passed over.
func _backdrops() -> void:
	var BackdropList: GDScript = load("res://scripts/menu/backdrop_list.gd")  # (it needs the autoloads, there by now)
	var was := [BackdropList.dir, BackdropList.old_path]
	BackdropList.dir = root_dir.path_join("backdrops")
	BackdropList.old_path = root_dir.path_join("no-old-backdrop")
	var index: String = BackdropList.dir.path_join(BackdropList.INDEX)
	var name := "Bäse \"3\" [x]=y \\ 100% \t; end"
	var cfg := ConfigFile.new()
	for id: String in ["backdrop-1", "backdrop-2"]:
		_write(BackdropList.path_of(id), PackedByteArray([0]))
		cfg.set_value(id, "name", name if id == "backdrop-1" else "Second")
		cfg.set_value(id, "taken", 1700000000 if id == "backdrop-1" else 5)
	cfg.set_value(BackdropList.MIGRATED, "stamp", "12:34")
	DirAccess.make_dir_recursive_absolute(BackdropList.dir)
	cfg.save(index)
	var listed: Array = BackdropList.entries()
	check(listed.size() == 2 and listed[0]["id"] == "backdrop-1" and listed[0]["name"] == name and listed[0]["taken"] == 1700000000
		and listed[1]["name"] == "Second" and listed[1]["taken"] == 5, "the backdrops' names and times: %s" % [listed.map(func(e: Dictionary) -> Array: return [e["name"], e["taken"]])])
	check(BackdropList._index().encode_to_text() == cfg.encode_to_text(), "the index is read as ConfigFile reads it")
	BackdropList.rename("backdrop-2", "Third")
	var again := ConfigFile.new()
	check(again.load(index) == OK and again.get_value("backdrop-2", "name") == "Third" and again.get_value("backdrop-1", "name") == name
		and again.get_value("backdrop-1", "taken") is int, "a renamed one is written as before")
	_write_text(index, "[backdrop-1]\n\nname = \"First\"\nmore text=1\nmore=Resource(\"%s\")\ntaken=7\n\n[backdrop-2]\n\nname=Object(Node,\"name\",\"n\")\ntaken=[1]\n\n[other/]\n\na=1\n"
		% root_dir.path_join("look.tres"))
	_ran()
	listed = BackdropList.entries()
	# (the second's file is newer than the first's time)
	check(not _ran() and listed.size() == 2 and listed[1]["name"] == "First" and listed[1]["taken"] == 7 and listed[0]["name"] == BackdropList.OLD_NAME,
		"values other than texts and numbers are passed over: %s" % [listed.map(func(e: Dictionary) -> Array: return [e["name"], e["taken"]])])
	for i in 3:
		BackdropList.rename("backdrop-1", "Again")
	check(FileAccess.get_file_as_string(index).begins_with("[backdrop-1]\n\nname=\"Again\"\ntaken=7\n\n[backdrop-2]\n\nname=\"%s\"\ntaken=" % BackdropList.OLD_NAME)
		and BackdropList._index().get_sections().size() == 2, "and are gone from the next one written: %s" % FileAccess.get_file_as_string(index).left(300).c_escape())
	BackdropList.dir = was[0]
	BackdropList.old_path = was[1]
