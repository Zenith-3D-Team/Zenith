extends RefCounted
## Nauvis's trees and rocks varied as Factorio varies them (res://data/nature_looks.json, measured
## from Factorio's own sprites by tools/models/nature/tree_looks.py):
##
## - Variations. Each tree prototype has 8 to 12 pictures, the first its tallest, the last ones
##   younger and, for six types, two fallen over; Factorio picks one per tree by the prototype's
##   variation_weights. A tree here takes the one the game drew (the record's `tv`, below), and its one
##   model (variation a's shape) is scaled to that picture, or tipped over and laid on the ground
##   for a fallen one. Rocks take one of their pictures' sizes, evenly.
## - Colours. Factorio tints each tree's leaves with one of the prototype's `colors`: the leaf
##   materials get them all (over their mean, which the models' leaves are already), and the shader
##   picks one per tree (factorio_material.gdshaderinc `leaf_tints`).
## - Leaves. The leaf cards wear patches of the tree's own leaves picture, read from the player's
##   Factorio install on a worker thread: an atlas of ATLAS_CELLS^2 patches whose centres the data
##   lists, each cut to a spray whose edge follows the leaves, coloured as its leaves' light and
##   shade over the crown's (`leaf_atlas`). Without an install the shader cuts leaves itself.
##
## `tv` in a tree's record (the bridge's tree_looks.lua) is its picture, its colour, how many of its
## leaves it has lost and how grey it is; tree_burns.gd adds whether it burnt here (bit 21). stamp()
## carries it to the shaders in its transform. Without it (an older bridge, --tree-state=old) picture and colour are picked by a hash
## of where the tree stands, in the same mix, and pollution.gd's levels take the leaves.
## A tree whose picture is known and whose model is ours stands as that picture shows it (`pictures`, fitted by
## tools/models/nature/tree_pictures.py: turn, width, height, depth, lean, and how the fallen ones lie), but for a
## small turn and size of its own. --tree-shapes=old: scaled to the picture's crown and turned at random, as a tree
## whose picture isn't known. A pack with several models of a kind (tree-01-1.glb, -2...) has them drawn by the
## picture's number, as they are.
## --nature-looks=off draws every tree and rock as before (one shape, +-10%); --leaf-atlas=off keeps
## the shader's own leaves.

const RtMarks := preload("res://scripts/debug/rt_marks.gd")
const JobPool := preload("res://scripts/world/job_pool.gd")
const ItemIcons := preload("res://scripts/world/item_icons.gd")
const ModFiles := preload("res://scripts/world/mod_files.gd")
const MaterialRows := preload("res://scripts/world/material_rows.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const LeafShader := preload("res://shaders/factorio_material_leaf.gdshader")
const Switches := preload("res://scripts/switches.gd")
const DATA := "res://data/nature_looks.json"
const CACHE_DIR := "user://tex-cache"
const CACHE_VERSION := 1
## The atlas: patches a side (tools/models/nature/tree_sprites.py ATLAS_CELLS).
const ATLAS_CELLS := 4
## A pixel of the leaves picture counts as a leaf when it is at least this opaque (the picture also
## holds the trunk's shadow on the crown, dark and half see-through).
const LEAF_ALPHA := 0.85
## The patch's light at a few leaves' scale is taken out (a box blur of BLUR texels either way, twice):
## the crown's broad light is the model's own. EDGE: how far bright leaves reach past the spray's
## round edge, and dark gaps fall short of it, in its radius. CONTRAST: the picture's light and shade
## at this power of its linear contrast (1: all of it; the model is lit again on top).
const BLUR := 3
const EDGE := 0.8
const CONTRAST := 0.8
## The grain's own light is taken out the same way, over GRAIN_BLUR texels either way (twice).
const GRAIN_BLUR := 4

## Each tree's own turn either way of its picture's, in 65536ths of a circle (8 degrees), and its own size.
const OWN_TURN := 1456
const OWN_SIZE := 0.02
## Whose model a tree kind is drawn with (note_model).
enum Model { OTHER, OURS, SEVERAL }

static var enabled := true
static var own_shapes := Switches.value("--tree-shapes") != "old"
static var _models := {}  # proto name -> Model
static var atlas_enabled := true
static var grain_enabled := true
static var disk_cache := Switches.on("--tex-cache")
static var cache_hits := 0
static var _cache_stamp := ""
static var _cache_mutex := Mutex.new()
static var _cache_dir_made := false
static var _read := false
static var _trees := {}
static var _rocks := {}
## file -> Texture2D once made; -> [task id, holder] while its Image is made on a worker.
static var _atlases := {}
static var _jobs := {}
## file -> the leaf card materials waiting for its atlas.
static var _waiting := {}
static var _dressed: Array[ShaderMaterial] = []
## proto name -> [cumulative weights 0-1, shapes: [scale] standing or [basis, back] fallen], or
## false for one without an entry (placed()).
static var _shapes := {}
## The data's "grain": {size, layers: [{file, rect}], materials: {name: [layer, strength]}}.
static var _grain := {}
static var _grain_texture: Texture2DArray = null
static var _grain_job: Array = []  # [task id, holder] while the layers are made
static var _grain_failed := false
static var _tex_gen_native: RefCounted = null
static var _tex_gen_mutex := Mutex.new()


static func _tex_gen() -> RefCounted:
	_tex_gen_mutex.lock()
	if _tex_gen_native == null:
		if OS.get_thread_caller_id() == OS.get_main_thread_id():
			NativeLibrary.ensure()
		if ClassDB.class_exists(&"TerrainTexGenNative"):
			_tex_gen_native = ClassDB.instantiate(&"TerrainTexGenNative")
	_tex_gen_mutex.unlock()
	return _tex_gen_native


static func _load() -> void:
	if _read:
		return
	_read = true
	NativeLibrary.ensure()
	for a in Switches.args():
		if a == "--nature-looks=off":
			enabled = false
		elif a == "--leaf-atlas=off":
			atlas_enabled = false
		elif a == "--nature-grain=off":
			grain_enabled = false
	var text := FileAccess.get_file_as_string(DATA)
	var data_dir := ItemIcons.factorio_data_dir()
	if data_dir != "" and text != "":
		var info := data_dir.path_join("base/info.json")
		var fi := FileAccess.open(info, FileAccess.READ)
		var info_sz := fi.get_length() if fi != null else 0
		if fi != null:
			fi.close()
		_cache_stamp = "%s|%s|%d|%d" % [text.sha256_text().substr(0, 16), info, info_sz, FileAccess.get_modified_time(info)]
	var parsed = JSON.parse_string(text) if text != "" else null
	if parsed is Dictionary:
		var trees = parsed.get("trees")
		var rocks = parsed.get("rocks")
		var grain = parsed.get("grain")
		_trees = trees if trees is Dictionary else {}
		_rocks = rocks if rocks is Dictionary else {}
		_grain = grain if grain is Dictionary else {}


## A tree prototype's entry ({} if it has none).
static func tree(name: String) -> Dictionary:
	_load()
	var e = _trees.get(name)
	return e if e is Dictionary else {}


## The variation a tree grows as: `pick` (0-1) through the prototype's weights.
static func variation(entry: Dictionary, pick: float) -> int:
	var weights: Array = entry.get("weights", [])
	var total := 0.0
	for w in weights:
		total += float(w)
	var at := pick * total
	for i in weights.size():
		at -= float(weights[i])
		if at < 0.0:
			return i
	return maxi(weights.size() - 1, 0)


## `tv` for the shaders (tree_state.gdshaderinc), in what is 0 in any tree's transform: the y of the basis'
## z axis, and for a charred tree its height over the ground too. ChunkBuildNative's stamp_tree does the same.
static func stamp(t: Transform3D, tv: int) -> Transform3D:
	if tv < 0:
		return t
	var code := float(1 | ((tv >> 5) & 0xffff) << 1) / 1073741824.0
	if ((tv >> 21) & 1) == 1:
		t.origin.y = code
	t.basis.z.y = code
	return t


## Where a tree's or rock's model goes, or null for anything without an entry. `h` is the hash of
## its position chunk_view.gd turns it by, `tv` how the game draws it (-1: not known). Runs for every tree in a chunk being built: each
## prototype's weights and shapes are made ready once (_ready_shapes).
static func placed(proto_name: String, h: int, at: Vector3, tv := -1) -> Variant:
	var ready: Variant = _shapes.get(proto_name)
	if ready == null:
		ready = _ready_shapes(proto_name)
	if not ready is Array:
		return null
	var cum: PackedFloat32Array = (ready as Array)[0]
	var shapes: Array = (ready as Array)[1]
	var yaw := float(h & 0xffff) / 65536.0 * TAU
	# A little size of its own on top of its picture's (Factorio's pictures of one variation are one
	# size; here every tree of a variation is one model).
	var jitter := 0.95 + 0.1 * float((h >> 16) & 0xff) / 255.0
	if tv >= 0 and (ready as Array).size() > 2:
		var own: Array = (ready as Array)[2]
		var o: Array = own[mini(tv & 31, own.size() - 1)]
		var small := Basis(Vector3.UP, float(posmod(((h & 0xffff) * 2 * OWN_TURN >> 16) - OWN_TURN, 65536)) / 65536.0 * TAU)
		var size := 1.0 - OWN_SIZE + 2.0 * OWN_SIZE * float((h >> 16) & 0xff) / 255.0
		return stamp(Transform3D(small * (o[0] as Basis) * size, at - small * (o[1] as Vector3)), tv)
	var pick := float(hash(h ^ 0x5bd1e995) & 0xffffff) / 16777216.0
	var s: Array = shapes[mini(cum.bsearch(pick) if tv < 0 else tv & 31, shapes.size() - 1)]
	var turn := Basis(Vector3.UP, yaw)
	if s.size() == 1:
		return stamp(Transform3D(turn * Basis.from_scale((s[0] as Vector3) * jitter), at), tv)
	# Fallen: tipped over about its foot (falling along +x before the turn), squashed onto the ground,
	# its root end `back` tiles behind the entity.
	return stamp(Transform3D(turn * (s[0] as Basis) * jitter, at - turn * (s[1] as Vector3)), tv)


## Which model `name` (`tree-01`, or a pack's `tree-01-3`, `@pack` after either) is: ours, the only one the fitted
## `pictures` are for, or another pack's.
static func note_model(name: String, ours: bool) -> void:
	_load()
	var kind := name.get_slice("@", 0)
	var model := Model.OURS if ours else Model.OTHER
	if not _trees.has(kind):
		var dash := kind.rfind("-")
		if dash <= 0 or not kind.substr(dash + 1).is_valid_int() or not _trees.has(kind.substr(0, dash)):
			return
		kind = kind.substr(0, dash)
		model = Model.SEVERAL
	if int(_models.get(kind, Model.OTHER)) != model:
		_models[kind] = model
		_shapes.erase(kind)


## The seed that picks a pack's model by the picture's number (ModelPacks.variant_pick), or `seed` when it isn't known.
static func picture_seed(extra: Dictionary, seed: int) -> int:
	return (int(extra["tv"]) & 31) << 4 if own_shapes and extra.has("tv") else seed


## A kind's pictures as [basis, back] each, for placed(); [] when they aren't to be used.
static func _own_pictures(entry: Dictionary, model: int) -> Array:
	var out: Array = []
	if not own_shapes or model == Model.OTHER:
		return out
	if model == Model.SEVERAL:
		return [[Basis.IDENTITY, Vector3.ZERO]]
	for p: Array in entry.get("pictures", []):
		if p.size() < 11:
			return []
		# (Rows in the file, columns here.)
		out.append([Basis(Vector3(p[0], p[3], p[6]), Vector3(p[1], p[4], p[7]), Vector3(p[2], p[5], p[8])), Vector3(p[9], 0.0, p[10])])
	return out


## A prototype's [cum, shapes, own pictures?] as placed() uses them, or null when it has none (placed() returns null):
## chunk_view.gd's tree templates (--tree-shape), from which ChunkBuildNative makes placed()'s transforms.
static func ready_shapes(proto_name: String) -> Variant:
	var ready: Variant = _shapes.get(proto_name)
	if ready == null:
		ready = _ready_shapes(proto_name)
	return ready if ready is Array else null


## Its entry in _shapes, made now; returns it.

static func _ready_shapes(proto_name: String) -> Variant:
	_load()
	var e = _trees.get(proto_name) if enabled else null
	var rock := false
	if not e is Dictionary and enabled:
		e = _rocks.get(proto_name)
		rock = true
	var raw: Array = (e as Dictionary).get("shapes", []) if e is Dictionary else []
	if raw.is_empty():
		_shapes[proto_name] = false
		return false
	var weights: Array = [] if rock else (e as Dictionary).get("weights", [])
	var total := 0.0
	for i in raw.size():
		total += float(weights[i]) if i < weights.size() else 1.0
	var cum := PackedFloat32Array()
	var run := 0.0
	var shapes: Array = []
	for i in raw.size():
		run += float(weights[i]) if i < weights.size() else 1.0
		cum.append(run / total)
		var s: Array = raw[i]
		if rock or s.size() < 5 or float(s[2]) == 0.0:
			shapes.append([Vector3(float(s[0]), float(s[1]), float(s[0]))])
		else:
			var k := float(s[0])
			var tipped := Basis.from_scale(Vector3(1.0, float(s[3]), 1.0)) * Basis(Vector3.BACK, -deg_to_rad(float(s[2])))
			shapes.append([tipped * Basis.from_scale(Vector3(k, k, k)), Vector3(float(s[4]), 0.0, 0.0)])
	cum[cum.size() - 1] = 1.0
	var ready := [cum, shapes]
	var own := [] if rock else _own_pictures(e, int(_models.get(proto_name, Model.OTHER)))
	if not own.is_empty():
		ready.append(own)
	_shapes[proto_name] = ready
	return ready


## Called by model_library.gd on a freshly made model: a tree's or rock's bark and stone get their
## grain, a tree's leaf materials its prototype's colours, and its leaf cards the atlas of its leaves
## (now if made, else once it is). `ours`: it is the built-in pack's.
static func prepare(mesh: Mesh, name: String, ours := false) -> void:
	_load()
	note_model(name, ours)
	if not enabled or not mesh is ArrayMesh:
		return
	var e := tree(name)
	if e.is_empty() and not _rocks.has(name):
		return
	_give_grain(mesh as ArrayMesh)
	if e.is_empty():
		return
	var tints := PackedVector3Array()
	for t in e.get("tints", []):
		if t is Array and (t as Array).size() >= 3 and tints.size() < 16:
			tints.append(Vector3(float(t[0]), float(t[1]), float(t[2])))
	var is_leaf := func(m: ShaderMaterial) -> bool: return m.shader == LeafShader
	var colour := func(m: ShaderMaterial) -> void:
		m.set_shader_parameter("leaf_tints", tints)
		m.set_shader_parameter("leaf_tint_count", tints.size())
	# Copies of its own (as ModelLibrary.edit_materials): another prototype of the same tree
	# (tree-08-brown) has other colours.
	var am := mesh as ArrayMesh
	for i in am.get_surface_count():
		var material := am.surface_get_material(i)
		var edited := MaterialRows.edit(material, is_leaf, colour)
		if edited != material:
			am.surface_set_material(i, edited)
	var leaves = e.get("leaves")
	if not atlas_enabled or not leaves is Dictionary:
		return
	var cards: Array[ShaderMaterial] = []
	for i in am.get_surface_count():
		var m := am.surface_get_material(i) as ShaderMaterial
		if m != null and m.shader == LeafShader and m.get_shader_parameter("leaf_core") != true:
			cards.append(m)
	if cards.is_empty():
		return
	var file := str((leaves as Dictionary).get("file", ""))
	var made = _atlases.get(file)
	if made is Texture2D:
		_dress(cards, made, leaves)
		return
	if made is bool:
		return  # not in this install
	if made == null and not _jobs.has(file):
		# Where the mods and Factorio's data are, found here first (as decoratives.gd does): workers
		# only read what the main thread found.
		ModFiles.prepare()
		var holder: Array = [null]
		var job := func() -> void: holder[0] = atlas(leaves)
		_jobs[file] = [JobPool.task(job, JobPool.FAR, "leaf atlas " + file.get_file(), null, "tex"), holder, leaves]
	var list: Array = _waiting.get(file, [])
	list.append_array(cards)
	_waiting[file] = list


## Makes the atlases finished on their workers and gives them to the leaf cards waiting
## (model_library.gd's poll, every frame).
static func poll() -> void:
	_poll_grain()
	if _jobs.is_empty():
		return
	for file: String in _jobs.keys():
		var job: Array = _jobs[file]
		if not JobPool.task_done(job[0], "tex"):
			continue
		JobPool.task_finish(job[0], "tex")
		_jobs.erase(file)
		var image: Image = (job[1] as Array)[0]
		if image == null:
			_atlases[file] = false  # not in this install (a mod's own trees): the shader's leaves
			_waiting.erase(file)
			continue
		var tex := ImageTexture.create_from_image(image)
		_atlases[file] = tex
		_dress(_waiting.get(file, []), tex, job[2])
		_waiting.erase(file)


## Waits for the atlases still being made (a world leaving the tree, or the game quitting).
static func finish_all() -> void:
	for file: String in _jobs.keys():
		JobPool.let_go((_jobs[file] as Array)[0])
	_jobs.clear()
	_waiting.clear()
	if not _grain_job.is_empty():
		JobPool.let_go(_grain_job[0])
		_grain_job = []


## The bark's and rock's materials (rows) take their layer of the grain (factorio_material.gdshaderinc
## `nature_grain`: layer + 1 + strength), set now so every copy made of them later (levels of detail)
## has it; the layers themselves are made once, on a worker, and switched on for all (f3d_nature_grain).
static func _give_grain(mesh: ArrayMesh) -> void:
	if not grain_enabled or _grain_failed:
		return
	var grain = _grain.get("materials")
	if not grain is Dictionary or (grain as Dictionary).is_empty():
		return
	var pick := func(m: ShaderMaterial) -> bool: return (grain as Dictionary).has(m.resource_name)
	var give := func(m: ShaderMaterial) -> void:
		var g: Array = grain[m.resource_name]
		m.set_shader_parameter("nature_grain", float(int(g[0]) + 1) + clampf(float(g[1]), 0.0, 0.999))
	var any := false
	for i in mesh.get_surface_count():
		var material := mesh.surface_get_material(i)
		var edited := MaterialRows.edit(material, pick, give)
		if edited != material:
			mesh.surface_set_material(i, edited)
			any = true
	if any and _grain_texture == null and _grain_job.is_empty():
		ModFiles.prepare()
		var holder: Array = [null]
		var layers: Array = _grain.get("layers", [])
		var size := int(_grain.get("size", 64))
		var job := func() -> void: holder[0] = grain_layers(layers, size)
		_grain_job = [JobPool.task(job, JobPool.FAR, "nature grain", null, "tex"), holder]


static func _poll_grain() -> void:
	if _grain_job.is_empty() or not JobPool.task_done(_grain_job[0], "tex"):
		return
	JobPool.task_finish(_grain_job[0], "tex")
	var made = (_grain_job[1] as Array)[0]
	_grain_job = []
	if not made is Array or (made as Array).is_empty():
		_grain_failed = true  # no install: the plain materials, as before
		return
	var list: Array[Image] = []
	for im: Image in made:
		list.append(im)
	var tex := Texture2DArray.new()
	if tex.create_from_images(list) != OK:
		_grain_failed = true
		return
	_grain_texture = tex
	RenderingServer.global_shader_parameter_set("f3d_nature_grain", tex)
	RenderingServer.global_shader_parameter_set("f3d_nature_grain_on", 1.0)


static func _image_cache_path(kind: String, key_hash: String) -> String:
	return CACHE_DIR.path_join("%s-%s.bin" % [kind, key_hash.substr(0, 16)])


static func _read_image_cache(path: String, key_hash: String) -> Array:
	if not disk_cache or key_hash == "" or not FileAccess.file_exists(path):
		return []
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return []
	var raw: Variant = f.get_var(false)
	f.close()
	if not (raw is Dictionary):
		return []
	var d := raw as Dictionary
	if int(d.get("v", 0)) != CACHE_VERSION or str(d.get("k", "")) != key_hash:
		return []
	var raw_imgs: Variant = d.get("imgs")
	if not (raw_imgs is Array) or (raw_imgs as Array).is_empty():
		return []
	var out: Array = []
	for item in raw_imgs as Array:
		if not (item is Dictionary):
			return []
		var idict := item as Dictionary
		var w := int(idict.get("w", 0))
		var h := int(idict.get("h", 0))
		var fmt := int(idict.get("fmt", -1))
		var raw_data: Variant = idict.get("data")
		if w <= 0 or h <= 0 or fmt < 0 or not (raw_data is PackedByteArray):
			return []
		var bytes: PackedByteArray = raw_data
		var img := Image.create_from_data(w, h, bool(idict.get("mip", true)), fmt as Image.Format, bytes)
		if img == null or img.is_empty():
			return []
		out.append(img)
	_cache_mutex.lock()
	cache_hits += 1
	_cache_mutex.unlock()
	return out


static func _write_image_cache(path: String, key_hash: String, imgs: Array) -> void:
	if not disk_cache or key_hash == "" or imgs.is_empty():
		return
	var encoded: Array = []
	for item in imgs:
		if not (item is Image) or (item as Image).is_empty():
			return
		var im := item as Image
		encoded.append({
			"w": im.get_width(), "h": im.get_height(), "fmt": int(im.get_format()),
			"mip": im.has_mipmaps(), "data": im.get_data(),
		})
	_cache_mutex.lock()
	if not _cache_dir_made:
		DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(CACHE_DIR))
		_cache_dir_made = true
	_cache_mutex.unlock()
	var tmp := path + ".tmp." + str(OS.get_thread_caller_id())
	var f := FileAccess.open(tmp, FileAccess.WRITE)
	if f == null:
		return
	f.store_var({"v": CACHE_VERSION, "k": key_hash, "imgs": encoded}, false)
	var ok := f.get_error() == OK
	f.close()
	var abs_tmp := ProjectSettings.globalize_path(tmp)
	var abs_path := ProjectSettings.globalize_path(path)
	if not ok or DirAccess.rename_absolute(abs_tmp, abs_path) != OK:
		if FileAccess.file_exists(tmp):
			DirAccess.remove_absolute(abs_tmp)


## The grain layers, `size` square each (tree_sprites.py detail_layer does the same in numpy): each
## layer's region of its picture, its colour over its own light a few texels round (only the grain:
## the model is shaded on its own) at CONTRAST, mirrored out to the layer's size, scaled to a mean of
## 1 and halved. All of them or none ([] when a picture is missing). Runs on a worker thread.
## `pictures`: file -> Image instead of reading the files (the tests).
static func grain_layers(layers: Array, size: int, pictures := {}) -> Array:
	var cache_hash := ""
	var cache_path := ""
	if pictures.is_empty() and disk_cache and _cache_stamp != "" and not layers.is_empty():
		cache_hash = ("%d|grain|%d|%s|%s" % [CACHE_VERSION, size, _cache_stamp, JSON.stringify(layers)]).sha256_text()
		cache_path = _image_cache_path("nature-grain", cache_hash)
		var cached := _read_image_cache(cache_path, cache_hash)
		if cached.size() == layers.size() and not cached.is_empty():
			return cached
	var tg := _tex_gen()
	if tg == null:
		return []
	var out: Array = []
	for layer: Dictionary in layers:
		var file := str(layer.get("file", ""))
		var src: Image = pictures.get(file)
		if src == null:
			src = ModFiles.load_image(file)
		if src == null:
			return []
		var rect: Array = layer.get("rect", [0, 0, 1, 1])
		var x0 := int(rect[0])
		var y0 := int(rect[1])
		var w := maxi(int(rect[2]), 1)
		var h := maxi(int(rect[3]), 1)
		var im: Image = tg.call(&"build_grain_layer", src, x0, y0, w, h, size, GRAIN_BLUR, CONTRAST) as Image
		if im == null or im.is_empty():
			return []
		out.append(im)
	if cache_hash != "" and out.size() == layers.size() and not out.is_empty():
		_write_image_cache(cache_path, cache_hash, out)
	return out


static func _dress(cards: Array, tex: Texture2D, leaves: Dictionary) -> void:
	for m: ShaderMaterial in cards:
		m.set_shader_parameter("leaf_atlas", tex)
		m.set_shader_parameter("leaf_atlas_texels", float(int(leaves.get("patch", 36))))
		m.set_shader_parameter("leaf_atlas_cells", float(ATLAS_CELLS))
		_dressed.append(m)


## Every dressed leaf card wearing its atlas, or the shader's own leaves (the stutter probe's
## "leaf atlas off" variant).
static func show_atlas(on: bool) -> void:
	for m: ShaderMaterial in _dressed:
		m.set_shader_parameter("leaf_atlas_cells", float(ATLAS_CELLS) if on else 0.0)


## The leaf atlas for an entry's leaves picture (tree_sprites.py leaf_atlas does the same in numpy,
## for the model tools' previews), or null without the picture. Runs on a worker thread.
static func atlas(leaves: Dictionary, picture: Image = null) -> Image:
	var cache_hash := ""
	var cache_path := ""
	if picture == null and disk_cache and _cache_stamp != "":
		cache_hash = ("%d|atlas|%d|%s|%s" % [CACHE_VERSION, ATLAS_CELLS, _cache_stamp, JSON.stringify(leaves)]).sha256_text()
		cache_path = _image_cache_path("nature-atlas", cache_hash)
		var cached := _read_image_cache(cache_path, cache_hash)
		if cached.size() == 1:
			return cached[0]
	var tg := _tex_gen()
	if tg == null:
		return null
	var src := picture if picture != null else ModFiles.load_image(str(leaves.get("file", "")))
	if src == null:
		return null
	var patch := int(leaves.get("patch", 36))
	var mean_a: Array = leaves.get("mean", [1.0, 1.0, 1.0])
	var mean := Vector3(maxf(float(mean_a[0]), 1e-4), maxf(float(mean_a[1]), 1e-4), maxf(float(mean_a[2]), 1e-4))
	var centres: Array = leaves.get("patches", [])
	if centres.is_empty():
		return null
	var centres_xy := PackedInt32Array()
	centres_xy.resize(centres.size() * 2)
	for i in centres.size():
		var c: Array = centres[i]
		centres_xy[i * 2] = int(c[0])
		centres_xy[i * 2 + 1] = int(c[1])
	var out: Image = tg.call(&"build_leaf_atlas", src, patch, ATLAS_CELLS, centres_xy, mean, LEAF_ALPHA, BLUR, EDGE, CONTRAST) as Image
	if cache_hash != "" and out != null and not out.is_empty():
		_write_image_cache(cache_path, cache_hash, [out])
	return out
