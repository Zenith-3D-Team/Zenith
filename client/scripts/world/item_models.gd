extends RefCounted
## Small 3D models for items on belts, on the ground and in inserter hands, from the model packs
## (model_packs.gd item_model_path: a pack's items/<item>.glb, by the packs' order and the item's
## choice). Zenith's own are Placeholders' (res://assets/models/packs/placeholders/items/, made by
## tools/models/items.py): a few dozen triangles with their colours (picked once from Factorio's
## item icon) in the vertices, so every item type shares one plain material and draws as one
## MultiMesh (item_cards.gd). A modeller's item is drawn the same way: by its vertex colours, or
## where it has none by each surface's material colour; one with a base-colour picture (every surface
## the same picture, and UVs) is drawn with it: one material per item model (material_for), shared by
## all its instances in the same MultiMeshes. `--item-pictures=off`: pictures left out (plain colours).
##
## A modeller's item model whose file's materials have more than that one picture draws (own_look and not
## _picture_enough: pictures differing between surfaces, glow, see-through parts) is drawn with those materials, one per surface, as its buildings keep theirs: base colour and its picture,
## roughness and metal, normal map, emission and alpha (dressed: item_own.gdshader, and on far belts
## belt_lane_model.gdshader's `own`), whatever its pack's shading and with no pack.json. The pictures are
## made ready as a building's are (model_textures.gd prepare: mipmaps, glTF's emission, opaque Alpha Blend
## turned solid). Only one base-colour picture on every surface was drawn before, the rest plain grey
## (Vasillo's science pack); `--item-materials=old` draws them so again.

const ItemShader := preload("res://shaders/item.gdshader")
const ItemOwnShader := preload("res://shaders/item_own.gdshader")
const ItemOwnCutShader := preload("res://shaders/item_own_cut.gdshader")
## The see-through (glTF BLEND) surfaces' twins of the own-look shaders: blended in the transparent pass
## (dressed), the item's other surfaces staying opaque.
const ItemOwnBlendShader := preload("res://shaders/item_own_blend.gdshader")
const LaneModelShader := preload("res://shaders/belt_lane_model.gdshader")
const LaneModelCutShader := preload("res://shaders/belt_lane_model_cut.gdshader")
const LaneModelBlendShader := preload("res://shaders/belt_lane_model_blend.gdshader")
const ItemShadowShader := preload("res://shaders/item_shadow.gdshader")
const ContactShade := preload("res://scripts/world/contact_shade.gd")
const BLEND_TWINS := {ItemOwnShader: ItemOwnBlendShader, LaneModelShader: LaneModelBlendShader, LaneModelCutShader: LaneModelBlendShader}
const CUT_TWINS := {ItemOwnShader: ItemOwnCutShader, LaneModelShader: LaneModelCutShader, LaneModelCutShader: LaneModelCutShader}
const ModelTextures := preload("res://scripts/world/model_textures.gd")
const ModelFile := preload("res://scripts/world/model_file.gd")
const Probing := preload("res://scripts/debug/probing.gd")
const ModelPacks := preload("res://scripts/world/model_packs.gd")
const Looks := preload("res://scripts/world/looks.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const Switches := preload("res://scripts/switches.gd")
const RenderReads := preload("res://scripts/world/render_reads.gd")
const JobPool := preload("res://scripts/world/job_pool.gd")
## Placeholders' item models (the old res://assets/models/items/ moved there).
const DIR := "res://assets/models/packs/placeholders/items/"
## Item colours are picked from icons that are drawn lit already; under the sun they'd read
## brighter than the icon (compared side by side with the icon cards).
const EXPOSURE := 0.75

static var _cache := {}  # item name -> Mesh, or null when it has no model
static var _paths := {}  # item name -> the file its cached mesh was read from
static var _pbrs := {}  # item name -> whether its cached mesh was built with PBR shading
static var _packs_version := -1  # ModelPacks.version the cache was checked against
## Bumped when some item's file changed with the packs (_follow_packs): item_cards.gd's kinds (items on
## the ground, near belts, in hands) and belt_lanes.gd's far chunks are made again with the new model.
static var generation := 0
## `--item-kinds-follow=off`: items already drawn keep the model they were first drawn with until a
## restart or a surface change (as before 0.2.2).
static var kinds_follow := Switches.on("--item-kinds-follow")
static var _material: ShaderMaterial
## `--item-pictures=off`: a modeller's item model drawn by its colours alone, its picture left out.
static var pictures := Switches.on("--item-pictures")
## The mesh metadata holding an item model's base-colour picture, and the material drawing it.
const PICTURE_META := &"item_picture"
const MATERIAL_META := &"item_material"
## A pictured item model from a pack whose pack.json says "shading": "pbr" (model_packs.gd shading()): its
## file's material, whose roughness, metal and normal pictures it is drawn with too (set_pbr).
const PBR_META := &"item_pbr"
## `--item-materials=old`: a modeller's item model drawn by its colours and one shared picture alone, as
## before 0.2.2 (own_look off).
static var own_materials := not Switches.has("--item-materials=old")
## A flask (a smooth see-through surface whose picture has the glass and the liquid in it: _flask_parts) is drawn with
## its file's own material, as its maker made it, in two parts: the liquid inside in the opaque pass, the glass round
## it blended in the transparent pass. So the liquid shows through real glass without grain, and flasks that overlap
## on a belt can't paint their liquid over the glass in front (Godot sorts transparent draws per MultiMesh, not per
## instance). Other see-through surfaces are alpha-hashed in the opaque pass.
## `--item-glass=old`: the whole surface blended, as before 0.3.2 (overlapping flasks flicker).
static var glass_blend := Switches.has("--item-glass=old")
## `--item-glass=dither`: the whole flask alpha-hashed in the opaque pass, as in 0.3.2 and 0.3.3 (grainy).
static var glass_dither := Switches.has("--item-glass=dither")
## `--item-glass=lit`: the flask painted as glass on its outer shell, opaque (item_pbr.gdshaderinc item_glass): the
## liquid's colour in it as high as the liquid stands, with a light rim, and nothing seen through it.
static var glass_painted := Switches.has("--item-glass=lit")
## Alpha under which a pixel of a glass surface is the glass itself, over it what the glass holds, and the roughness up to which a see-through surface is glass.
const GLASS_ALPHA := 0.9
const GLASS_SMOOTH := 0.35
## The glass's own colour (linear), how much of it lies over the liquid, how much of the liquid's colour shows in the
## empty neck, and the liquid's share of light: it is lit through the glass from every side, not from the front alone.
const GLASS_COLOR := Color(0.30, 0.32, 0.34)
const GLASS_OVER := 0.04
const GLASS_NECK_TINT := 0.35
const GLASS_LIQUID_LIGHT := 2.2
const GLASS_META := &"item_glass_info"
## `--item-lod=off`: keep multi-surface own-material items (transparent glass, multi-pass) at all distances
## instead of switching to a merged single-surface opaque mesh at mid/far range.
static var item_lod := Switches.on("--item-lod")
## `--item-geom-lod=off`: disable automatic ImporterMesh geometric LOD1 simplification for items.
static var item_geom_lod := Switches.on("--item-geom-lod")
## `--item-lod2=icon`: use 2D Factorio icon cards at LOD2 and past --far-belt-3d-dist instead of
## 10-triangle model-matched proxy boxes (`"proxy"`, default).
static var lod2_mode := _lod2_mode_arg()
## `--item-tangents=off`: compute normal-map tangent frames from screen derivatives instead of precomputed vertex tangents.
static var item_tangents := Switches.on("--item-tangents")
## An item model drawn with its file's own materials (own_look): an Array, per surface,
## [its file's BaseMaterial3D, whether the surface's colours came with the file].
const SURFACES_META := &"item_surfaces"
## A dressed item model's copies: shader -> the mesh drawn with it (dressed).
const DRESSED_META := &"item_dressed"
## A multi-surface / see-through own-look item's merged single-surface opaque LOD mesh (simple_mesh).
const SIMPLE_META := &"item_simple"
const SIMPLE_FLAG_META := &"item_simple_mesh"
## Near+mid LOD dressed copies: [shader, lod_dist] -> Mesh (dressed_lod).
const DRESSED_LOD_META := &"item_dressed_lod"
## Precomputed MikkTSpace tangents flag, geometric LOD1, LOD1 material, LOD2 proxy, LOD stats, and AABB shadow box metadata.
const TANGENTS_META := &"item_tangents"
const LOD1_META := &"item_lod1"
const LOD1_NO_UV_META := &"item_lod1_no_uv"
const LOD1_MAT_META := &"item_lod1_mat"
const LOD2_META := &"item_lod2"
const LOD2_MAT_META := &"item_lod2_mat"
const LOD2_FLAG_META := &"item_lod2_mesh"
const LOD_STATS_META := &"item_lod_stats"
const SHADOW_BOX_META := &"item_shadow_box"
const SHADOW_SILHOUETTE_META := &"item_shadow_silhouette"
const BELT_MASKS_META := &"item_belt_masks"
## One mask covers the item plus 0.075 tiles on each side, beyond the 0.055 contact fade.
const BELT_MASK_SCALE := 4.0
const BELT_MASK_MARGIN := ContactShade.MASK_MARGIN / BELT_MASK_SCALE
const BELT_MASK_RANGE := ContactShade.MASK_RANGE / BELT_MASK_SCALE
## Meta on a mesh holding its surfaces' arrays on the CPU, the same name and meaning as ModelLods.ARRAYS_META
## (model_library.gd keeps them on buildings): Mesh.surface_get_arrays and ArrayMesh.duplicate() read a
## surface back from the RenderingServer, which waits for the render thread when it runs on its own (a frame or
## more each time). Kept when a mesh is made here or read from its file, else read once and kept (_kept).
const ARRAYS_META := &"f3d_arrays"
## A Texture2D's picture read back once (_readable_image): get_image() is a renderer read too.
const IMAGE_META := &"f3d_cpu_image"
## `--render-reads=old`: item models read their surfaces and pictures from the renderer each time, as before.
static var cpu_arrays := not Switches.has("--render-reads=old")
static var _wa_mutex := Mutex.new()
static var _wa_native: Object = null


static func _native() -> Object:
	_wa_mutex.lock()
	if _wa_native == null:
		NativeLibrary.ensure()
		if ClassDB.class_exists(&"WorldAssetsNative"):
			_wa_native = ClassDB.instantiate(&"WorldAssetsNative")
	var out: Object = _wa_native
	_wa_mutex.unlock()
	return out


## Every surface's arrays of `mesh`, from its CPU copy (ARRAYS_META), read from the renderer and kept the first
## time when it has none. Shared: read-only (use _arrays for a copy to change).
static func _kept(mesh: Mesh) -> Array:
	if mesh.has_meta(ARRAYS_META):
		var kept: Array = mesh.get_meta(ARRAYS_META)
		if kept.size() == mesh.get_surface_count():
			return kept
	var out: Array = []
	for i in mesh.get_surface_count():
		out.append(mesh.surface_get_arrays(i))
	if cpu_arrays:
		mesh.set_meta(ARRAYS_META, out)
	return out


## Surface `i`'s arrays, read-only (shared with the mesh's CPU copy).
static func _peek(mesh: Mesh, i: int) -> Array:
	if not cpu_arrays:
		return mesh.surface_get_arrays(i)
	return _kept(mesh)[i]


## Surface `i`'s arrays, a deep copy safe to change.
static func _arrays(mesh: Mesh, i: int) -> Array:
	if not cpu_arrays:
		return mesh.surface_get_arrays(i)
	return (_kept(mesh)[i] as Array).duplicate(true)


## Adds a surface to `out` and keeps its arrays with it (ARRAYS_META), so nothing reads it back later.
static func _add(out: ArrayMesh, arrays: Array, flags := -1) -> void:
	if flags < 0:
		out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	else:
		out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays, [], {}, flags)
	if not cpu_arrays:
		return
	var kept: Array = out.get_meta(ARRAYS_META, [])
	if kept.size() != out.get_surface_count() - 1:
		out.remove_meta(ARRAYS_META)
		return
	kept.append(arrays)
	out.set_meta(ARRAYS_META, kept)


## A copy of `mesh` as duplicate() makes it (surfaces, materials, names, metadata), built from its CPU copy:
## ArrayMesh.duplicate() reads every surface back from the renderer.
static func copy_mesh(mesh: Mesh) -> Mesh:
	# Only from a copy kept already (made here, or read by _read_gltf): an imported scene's mesh may carry
	# the importer's LODs, which only duplicate() keeps.
	if not cpu_arrays or not (mesh is ArrayMesh) or not mesh.has_meta(ARRAYS_META):
		return mesh.duplicate() as Mesh
	var src := mesh as ArrayMesh
	var kept := _kept(src)
	var out := ArrayMesh.new()
	out.resource_name = src.resource_name
	for key: StringName in src.get_meta_list():
		if key != ARRAYS_META:
			out.set_meta(key, src.get_meta(key))
	for i in kept.size():
		_add(out, kept[i])
		out.surface_set_material(i, src.surface_get_material(i))
		out.surface_set_name(i, src.surface_get_name(i))
	out.custom_aabb = src.custom_aabb
	return out


## Keeps the CPU arrays of a mesh made by generate_scene (_read_gltf) from its ImporterMesh, which holds them
## on the CPU already: ImporterMesh.get_mesh() hands out the mesh it made, so the one drawn is found by identity.
static func _keep_from_state(mesh: Mesh, state: GLTFState) -> void:
	if not cpu_arrays or mesh == null:
		return
	for gm: GLTFMesh in state.get_meshes():
		var im := gm.mesh
		if im == null or im.get_surface_count() != mesh.get_surface_count():
			continue
		if im.get_mesh() != mesh:
			continue
		var kept: Array = []
		for i in im.get_surface_count():
			kept.append(im.get_surface_arrays(i))
		mesh.set_meta(ARRAYS_META, kept)
		return


const LOD1_MIN_TRIS := 32
const LOD1_TARGET_TRIS := 28
const LOD1_MAX_TRIS := 64
const LOD1_UV_MAX_TRIS := 96
const LOD1_HARD_CAP_TRIS := 160
const LOD1_FLOOR_TRIS := 12


static func _lod2_mode_arg() -> String:
	var mode := "proxy"
	for arg in Switches.args():
		if arg.begins_with("--item-lod2="):
			var v := arg.get_slice("=", 1)
			if v == "icon" or v == "proxy":
				mode = v
	return mode


## The item's model, or null (the item keeps its icon card). Read on the main thread, once per item (10-40 ms
## the first time an item came into view while walking; the probe's `gi_model_load`). They were read on
## worker threads (ResourceLoader.load_threaded_request), but those reads could deadlock against the main
## thread at start: with Factorio's own folder in reach, the menu's belts asked for four item models at once,
## their four worker threads stood on a lock while the main thread waited for a worker (Zenith
## froze before the main menu on most starts; read here, 5 starts in 5 came up).
## `variant`: which of the item's variants (ModelPacks.item_variant_count; `<item>-1.glb`, ...), 0 its
## first (the plain one when the pack has it), as everything without a place of its own draws it.
static func mesh_for(item: String, variant := 0) -> Mesh:
	if _packs_version != ModelPacks.version:
		_follow_packs()
	var key := item if variant <= 0 else "%s#%d" % [item, variant]
	if _cache.has(key):
		return _cache[key]
	if _jobs.has(key):
		if JobPool.is_done(int((_jobs[key] as Array)[0])):
			_finish_job(key)
			if _cache.has(key):
				return _cache[key]
		else:
			# A read still running on a worker is not waited for: read here as before, its result dropped.
			_drop_job(_jobs[key])
			_jobs.erase(key)
	var path := ModelPacks.item_model_path(item, maxi(variant, 0)) if item != "" else ""
	var mesh: Mesh = null
	if path != "":
		var t0 := Time.get_ticks_usec()
		mesh = read(path)
		Probing.add("gi_model_load", t0)
		Probing.count("item_models")
		if mesh == null and _other_path(key, path):
			return mesh_for(item, variant)
	_cache[key] = mesh
	_paths[key] = path
	_pbrs[key] = ModelPacks.pbr(path) if path != "" else false
	lod_ahead(mesh)
	return mesh


## How many variants item `item`'s model has (0 or 1: none to pick from); 0 with --model-variants=off
## (every item its first, as before: on the ground, on belts near and far, in hands).
static func variant_count(item: String) -> int:
	return ModelPacks.item_variant_count(item) if item != "" and variants_on else 0


## --model-variants=off: items keep their first model too (model_library.gd model_variants, for entities).
static var variants_on := Switches.on("--model-variants")


## The packs' order, switches, choices or PBR overrides changed: the items whose file or PBR mode
## changed are read again when next asked for, and `generation` is bumped so what was drawn with
## the old mesh is made again.
static func _follow_packs() -> void:
	_packs_version = ModelPacks.version
	var changed := false
	for key: String in _cache.keys():
		var path := _path_of(key)
		var pbr_now := ModelPacks.pbr(path) if path != "" else false
		if path != str(_paths.get(key, "")) or pbr_now != bool(_pbrs.get(key, false)):
			_cache.erase(key)
			_paths.erase(key)
			_pbrs.erase(key)
			changed = true
	_all_ready.clear()
	if changed:
		generation += 1


## The item models' generation, the packs looked at first if they changed since (an int compare
## otherwise: called every frame by every ItemCards owner and by belt_lanes.gd, unless kinds_follow
## is off).
static func current_generation() -> int:
	poll_lods()
	if _packs_version != ModelPacks.version:
		_follow_packs()
	return generation


## An item model's mesh from its file: Zenith's own imported scene (res://) unless a built-in pack
## asks for PBR and its .glb is readable directly (so ModelTextures.prepare adds mipmaps), else the
## .glb or .gltf read as it is, its colours made vertex colours where it has none. Null when it can't be read.
static func read(path: String) -> Mesh:
	var is_pbr := ModelPacks.pbr(path)
	if _main_only(path, is_pbr):
		if not ResourceLoader.exists(path):
			return null
		var packed := _mesh_of(load(path) as PackedScene)
		return _finish_mesh(packed, path, is_pbr) if packed != null and is_pbr else packed
	return _read_gltf(path, is_pbr, ModelPacks.owns(path))


## Whether read() takes `path` through ResourceLoader (an imported scene). A PBR one is finished from its renderer
## copy (_finish_mesh reads its arrays back), so on the main thread; a plain one is read on a job thread
## (_read_scene) when scenes_later. `--item-scenes-later=old`: every res:// item through its imported scene, its
## .glb not looked at (0.3.1's exported game, which had no item .glb files).
static func _main_only(path: String, is_pbr: bool) -> bool:
	if not path.begins_with("res://"):
		return false
	if is_pbr and not scenes_old:
		return not FileAccess.file_exists(path)
	# An item's imported scene is always there, so it isn't looked for: ready() asks this on the main thread, and a look
	# at the disk costs 0.03-0.4 ms an item there.
	if not path.contains("/decoratives/"):
		return true
	# A built-in decorative is exported as its .glb alone (addons/zenith_export): no scene to take, PBR or not.
	return ResourceLoader.exists(path) or not FileAccess.file_exists(path)


## --item-scenes-later: Zenith's own imported item scenes without PBR (res://, read through ResourceLoader) are read
## on a job thread too, the item drawn without its model till then (ready()), as a .glb is; the 4K walk's frames over
## 33 ms were nearly all these reads on the main thread (12-25 ms each, walk-4k). `=off`: on the main thread as
## before; `=old`: also as before (=off) and every res:// item through its scene even with its .glb there.
static var scenes_later := Switches.value("--item-scenes-later", "on") == "on"
static var scenes_old := Switches.value("--item-scenes-later", "on") == "old"


## An imported item scene read on a job thread (_ready_key): a plain (non-PBR) one only, which needs nothing back
## from the renderer. Its own copy (CACHE_MODE_IGNORE_DEEP): never put in ResourceLoader's cache, but Godot 4.7.2
## still lists it as in progress when nothing else loads that path (resource_loader.cpp ~819-828), so a load of
## the same path on the main thread (mesh_for overtaking it, ItemModels.read) can join it and wait for the rest of
## this read (at most what the main-thread read cost before). The mesh is the first MeshInstance3D's
## in the scene's own state (_scene_mesh, as _mesh_of finds it), no node made.
static func _read_scene(path: String) -> Mesh:
	if not ResourceLoader.exists(path):
		return null
	return _scene_mesh(ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE_DEEP) as PackedScene)


## The mesh of the first MeshInstance3D (tree order) in `packed`'s state, as _mesh_of finds it by instancing it.
static func _scene_mesh(packed: PackedScene) -> Mesh:
	if packed == null:
		return null
	var state := packed.get_state()
	for i in state.get_node_count():
		var type := state.get_node_type(i)
		if type != &"MeshInstance3D" and not (type != &"" and ClassDB.is_parent_class(type, &"MeshInstance3D")):
			continue
		for p in state.get_node_property_count(i):
			if state.get_node_property_name(i, p) == &"mesh":
				return state.get_node_property_value(i, p) as Mesh
		return null  # (the first one, with no mesh: as _mesh_of)
	return null


## A .glb or .gltf read as it is (read()); touches nothing shared, so it also runs on a worker thread (ready()).
static func _read_gltf(path: String, is_pbr: bool, owns: bool) -> Mesh:
	var doc := GLTFDocument.new()
	var state := GLTFState.new()
	var read := ModelTextures.read_glb(path)
	state.filename = path.get_file().get_basename()  # (the scene's name where the file gives none)
	if ModelFile.append(doc, state, path, read) != OK:
		return null
	if own_materials and pictures:
		ModelTextures.prepare(path, state, owns, read)
	var has_file_tan := _gltf_has_tangents(state)
	var root := doc.generate_scene(state)
	if root == null:
		ModelFile.left_out(path, "Zenith can't read it")
		return null
	var mesh: Mesh = null
	for node in root.find_children("*", "MeshInstance3D", true, false):
		_keep_from_state((node as MeshInstance3D).mesh, state)
		mesh = _finish_mesh((node as MeshInstance3D).mesh, path, is_pbr, has_file_tan)
		break
	root.free()
	if mesh == null:
		ModelFile.left_out(path, "it has no mesh in its scene")
	return mesh


static func _gltf_has_tangents(state: GLTFState) -> bool:
	var meshes := state.get_meshes()
	if meshes.is_empty():
		return false
	var im := meshes[0].mesh
	if im == null or im.get_surface_count() == 0:
		return false
	for i in im.get_surface_count():
		if im.get_surface_arrays(i)[Mesh.ARRAY_TANGENT] == null:
			return false
	return true


## Attaches item-model metadata (own-look surfaces, shared picture, PBR material, tangents) onto `source`.
static func _finish_mesh(source: Mesh, path: String, is_pbr: bool, trusted_tangents := false) -> Mesh:
	var mesh := _coloured(source)
	var own := mesh != null and own_materials and pictures and own_look(source) \
			and not _picture_enough(source, is_pbr)
	var tex: Texture2D = picture_of(source) if pictures and not own else null
	var has_norm := false
	if own:
		for i in source.get_surface_count():
			var sm := source.surface_get_material(i) as BaseMaterial3D
			if sm != null and sm.normal_enabled and sm.normal_texture != null and sm.normal_texture != sm.albedo_texture:
				has_norm = true
				break
	elif tex != null and is_pbr:
		var pm := source.surface_get_material(0) as BaseMaterial3D
		has_norm = pm != null and pm.normal_enabled and pm.normal_texture != null
	mesh = _ensure_tangents(mesh, has_norm, trusted_tangents)
	if own:
		var surfaces: Array = []
		for i in source.get_surface_count():
			surfaces.append([source.surface_get_material(i), _peek(source, i)[Mesh.ARRAY_COLOR] != null])
		if mesh == source:
			mesh = copy_mesh(source)
		mesh.set_meta(SURFACES_META, surfaces)
		if is_pbr:
			mesh.set_meta(PBR_META, source.surface_get_material(0))
		return mesh
	if mesh != null and tex != null:
		if mesh == source:
			mesh = copy_mesh(source)  # its own, for the picture kept with it
		mesh.set_meta(PICTURE_META, tex)
		if is_pbr:
			mesh.set_meta(PBR_META, source.surface_get_material(0))
	return mesh


## Whether `mesh` carries precomputed vertex tangents (and --item-tangents isn't off).
static func has_tangents(mesh: Mesh) -> bool:
	return item_tangents and mesh != null and bool(mesh.get_meta(TANGENTS_META, false))


## Ensures surfaces of a normal-mapped mesh carry MikkTSpace ARRAY_TANGENT so fragment shaders can
## avoid per-pixel dFdx/dFdy cotangent construction. `trusted_tangents` is true only when the source
## (e.g. GLTFState ImporterMesh) verified real tangents were present, because ArrayMesh compressed
## surfaces synthesize dummy fallback tangents automatically.
static func _ensure_tangents(mesh: Mesh, has_normal_map: bool, trusted_tangents := false) -> Mesh:
	if mesh == null or not item_tangents or not has_normal_map:
		return mesh
	var n := mesh.get_surface_count()
	if n == 0:
		return mesh
	if trusted_tangents:
		var all_have := true
		for i in n:
			if _peek(mesh, i)[Mesh.ARRAY_TANGENT] == null:
				all_have = false
				break
		if all_have:
			var dup := copy_mesh(mesh)
			dup.set_meta(TANGENTS_META, true)
			return dup
	var out := ArrayMesh.new()
	var out_all := true
	for i in n:
		var arrays := _peek(mesh, i)
		var mat := mesh.surface_get_material(i)
		if trusted_tangents and arrays[Mesh.ARRAY_TANGENT] != null:
			_add(out, arrays)
			out.surface_set_material(i, mat)
		elif arrays[Mesh.ARRAY_VERTEX] != null and arrays[Mesh.ARRAY_NORMAL] != null \
				and arrays[Mesh.ARRAY_TEX_UV] != null:
			var st := SurfaceTool.new()
			if cpu_arrays:
				# From the CPU copy: create_from(mesh, i) reads the surface back from the renderer.
				st.create_from_arrays(arrays)
			else:
				st.create_from(mesh, i)
			st.generate_tangents()
			var tangent_arrays := st.commit_to_arrays()
			_add(out, tangent_arrays)
			out.surface_set_material(i, mat)
			if tangent_arrays[Mesh.ARRAY_TANGENT] == null:
				out_all = false
		else:
			_add(out, arrays)
			out.surface_set_material(i, mat)
			out_all = false
	if out_all:
		out.set_meta(TANGENTS_META, true)
	return out


## The base-colour picture a modeller's mesh is drawn with: the one every surface's material has
## (with UVs to read it by); null when it has none, or its surfaces have different ones or none.
static func picture_of(mesh: Mesh) -> Texture2D:
	if mesh == null or mesh.get_surface_count() == 0:
		return null
	var tex: Texture2D = null
	for i in mesh.get_surface_count():
		var mat := mesh.surface_get_material(i) as BaseMaterial3D
		if mat == null or mat.albedo_texture == null or _peek(mesh, i)[Mesh.ARRAY_TEX_UV] == null:
			return null
		if tex != null and mat.albedo_texture != tex:
			return null
		tex = mat.albedo_texture
	return tex


## Whether a modeller's mesh has more to it than its colours: some surface's material with a picture, a
## glow or see-through parts. Drawn with its file's own materials then (SURFACES_META).
static func own_look(mesh: Mesh) -> bool:
	if mesh == null:
		return false
	for i in mesh.get_surface_count():
		var mat := mesh.surface_get_material(i) as BaseMaterial3D
		if mat == null:
			continue
		if mat.albedo_texture != null or mat.normal_texture != null or mat.roughness_texture != null \
				or mat.metallic_texture != null or mat.emission_enabled \
				or mat.transparency != BaseMaterial3D.TRANSPARENCY_DISABLED:
			return true
	return false


## Whether the one shared picture (picture_of, material_for) draws all a mesh's materials have: every
## surface the same picture, nothing glowing or see-through, and roughness, metal and normal pictures only
## where a "pbr" pack's set_pbr draws them. Such an item keeps that one material (as in 0.2.2).
static func _picture_enough(mesh: Mesh, pbr_pack: bool) -> bool:
	if picture_of(mesh) == null:
		return false
	for i in mesh.get_surface_count():
		var mat := mesh.surface_get_material(i) as BaseMaterial3D
		if mat.emission_enabled or mat.transparency != BaseMaterial3D.TRANSPARENCY_DISABLED:
			return false
		if not pbr_pack and (mat.normal_texture != null or mat.roughness_texture != null or mat.metallic_texture != null):
			return false
		if i > 0 and mat != mesh.surface_get_material(0):
			return false  # (another material: its own roughness and metal, which set_pbr doesn't carry)
	return true


## Whether an item model is drawn with its file's own materials (read() found own_look).
static func has_own(mesh: Mesh) -> bool:
	return mesh != null and mesh.has_meta(SURFACES_META)


## Whether an own-look item benefits from a single-surface opaque LOD (multiple surfaces or see-through glass).
static func needs_lod(mesh: Mesh) -> bool:
	if not has_own(mesh):
		return false
	if mesh.get_surface_count() > 1:
		return true
	var surfaces: Array = mesh.get_meta(SURFACES_META)
	for s in surfaces:
		if s is Array and (s as Array).size() > 0 and is_see_through((s as Array)[0] as BaseMaterial3D):
			return true
	return false


## Whether `mesh` is a merged single-surface LOD produced by simple_mesh() (linear glTF colours: exposure 1.0).
static func is_simple(mesh: Mesh) -> bool:
	return mesh != null and mesh.has_meta(SIMPLE_FLAG_META)


## Whether `mesh` is a 10-triangle LOD2 bounding-box proxy produced by lod2_mesh().
static func is_lod2(mesh: Mesh) -> bool:
	return mesh != null and mesh.has_meta(LOD2_FLAG_META)


static func _readable_image(tex: Texture2D) -> Image:
	if tex == null:
		return null
	if tex.has_meta(ModelTextures.SMALL_META):
		var small: Variant = tex.get_meta(ModelTextures.SMALL_META)
		if small is Image and not (small as Image).is_empty():
			return small as Image
	if cpu_arrays and tex.has_meta(IMAGE_META):
		return tex.get_meta(IMAGE_META) as Image
	var img := tex.get_image()
	if img == null or img.is_empty():
		img = null
	elif img.is_compressed():
		img = img.duplicate() as Image
		if img.decompress() != OK:
			img = null
	if cpu_arrays and (img == null or img.get_width() * img.get_height() <= 512 * 512):
		tex.set_meta(IMAGE_META, img)  # read from the renderer once per picture (null kept too; big ones not kept)
	return img


static func _sample_image(img: Image, uv: Vector2) -> Color:
	var w := img.get_width()
	var h := img.get_height()
	if w <= 0 or h <= 0:
		return Color.WHITE
	var u := fposmod(uv.x, 1.0)
	var v := fposmod(uv.y, 1.0)
	var px := clampi(int(u * float(w)), 0, w - 1)
	var py := clampi(int(v * float(h)), 0, h - 1)
	return img.get_pixel(px, py)


## Average linear RGB of a texture (4x4 sample), used once per multi-surface item to tint merged opaque LOD vertices.
static func _mean_texture_color(tex: Texture2D) -> Color:
	var img := _readable_image(tex)
	if img == null:
		return Color.WHITE
	var w := img.get_width()
	var h := img.get_height()
	var sum := Color(0.0, 0.0, 0.0, 0.0)
	var weight := 0.0
	for gy in 4:
		var y := mini(h - 1, int((gy + 0.5) * h / 4.0))
		for gx in 4:
			var x := mini(w - 1, int((gx + 0.5) * w / 4.0))
			var c := img.get_pixel(x, y)
			if c.a > 0.05:
				var lin := c.srgb_to_linear()
				sum.r += lin.r * c.a
				sum.g += lin.g * c.a
				sum.b += lin.b * c.a
				weight += c.a
	if weight <= 0.0:
		return Color.WHITE
	return Color(sum.r / weight, sum.g / weight, sum.b / weight, 1.0)


## Whether glass is painted on an opaque shell (`--item-glass=lit`).
static func glass_lit() -> bool:
	return glass_painted and not glass_blend and not glass_dither


## Whether a flask is drawn as its liquid, opaque, inside its blended glass (the default).
static func glass_split() -> bool:
	return not glass_painted and not glass_blend and not glass_dither


## [whether file material `src` is glass, its metal factor]. Glass: a see-through surface (glTF BLEND) whose see-through
## pixels are smooth, and that doesn't glow. It keeps the file's metal, so it looks as its maker made it. Painted as
## glass (`--item-glass=lit`), a metal picture that marks those very pixels as metal (metal 1 all over: Vasillo's
## flasks) is left out: the paint has its own highlights. [false, src.metallic] for any other material.
static func glass_info(src: BaseMaterial3D) -> Array:
	if src == null:
		return [false, 0.0]
	if glass_blend or glass_dither or not is_see_through(src) or src.emission_enabled:
		return [false, src.metallic]
	if not src.has_meta(GLASS_META):
		src.set_meta(GLASS_META, _read_glass(src))
	var info: Array = src.get_meta(GLASS_META)
	return info if glass_lit() or not bool(info[0]) else [true, src.metallic]


## glass_info's reading of the file's pictures: [glass, the metal factor when painted as glass].
static func _read_glass(src: BaseMaterial3D) -> Array:
	var img := _readable_image(src.albedo_texture)
	var orm := _readable_image(src.metallic_texture if src.metallic_texture != null else src.roughness_texture)
	var rough := 0.0
	var metal := 0.0
	var n := 0
	for y in 16:
		for x in 16:
			var uv := Vector2(x + 0.5, y + 0.5) / 16.0
			if src.albedo_color.a * (_sample_image(img, uv).a if img != null else 1.0) >= GLASS_ALPHA:
				continue
			var rm := _sample_image(orm, uv) if orm != null else Color.WHITE
			rough += rm.g
			metal += rm.b
			n += 1
	if n > 0 and src.roughness * rough / n <= GLASS_SMOOTH:
		return [true, 0.0 if src.metallic * metal / n > 0.5 else src.metallic]
	return [false, src.metallic]


## A glass surface whose one picture has the glass and what it holds (a flask in one surface): {"held", "neck": linear
## colours of the flask where the liquid stands and above it, "top": the liquid's height, "mouth": where the glass's
## lip begins, "keep": per triangle, whether it is glass (not the liquid inside), "cols" and "tris": linear colours per
## vertex and triangle, for the far forms (opaque, the liquid's triangles left out)}. {} for any other surface.
static func _flask_parts(arrays: Array, src: BaseMaterial3D) -> Dictionary:
	if src == null or src.albedo_texture == null or not bool(glass_info(src)[0]):
		return {}
	var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var uv_v: Variant = arrays[Mesh.ARRAY_TEX_UV]
	var idx_v: Variant = arrays[Mesh.ARRAY_INDEX]
	var img := _readable_image(src.albedo_texture)
	if img == null or not (uv_v is PackedVector2Array) or (uv_v as PackedVector2Array).size() != verts.size():
		return {}
	var uvs := uv_v as PackedVector2Array
	var has_idx := idx_v is PackedInt32Array and not (idx_v as PackedInt32Array).is_empty()
	var idx := idx_v as PackedInt32Array if has_idx else PackedInt32Array(range(verts.size()))
	var tint := src.albedo_color.srgb_to_linear()
	var n := idx.size() / 3
	var is_glass := PackedByteArray()
	is_glass.resize(n)
	var tris := PackedColorArray()
	tris.resize(n)
	var held := Color(0.0, 0.0, 0.0)
	var held_area := 0.0
	var shell := Color(0.0, 0.0, 0.0, 0.0)  # the glass's own colour and alpha, area-weighted
	var shell_area := 0.0
	var inner := AABB()
	var outer := AABB()
	for t in n:
		var a := idx[t * 3]
		var b := idx[t * 3 + 1]
		var c := idx[t * 3 + 2]
		var px := _sample_image(img, (uvs[a] + uvs[b] + uvs[c]) / 3.0)
		var lin := px.srgb_to_linear() * tint
		var box := AABB(verts[a], Vector3.ZERO).expand(verts[b]).expand(verts[c])
		if px.a * src.albedo_color.a < GLASS_ALPHA:
			is_glass[t] = 1
			outer = box if not outer.has_surface() and outer.size == Vector3.ZERO else outer.merge(box)
			var glass_area := (verts[b] - verts[a]).cross(verts[c] - verts[a]).length()
			shell += Color(lin.r, lin.g, lin.b, px.a * src.albedo_color.a) * glass_area
			shell_area += glass_area
			continue
		var area := (verts[b] - verts[a]).cross(verts[c] - verts[a]).length()
		held += lin * area
		held_area += area
		inner = box if held_area == area else inner.merge(box)
		tris[t] = lin
	if held_area <= 0.0 or not outer.grow(0.002).encloses(inner):
		return {}
	var full: Color
	var neck: Color
	if glass_lit():
		held = held * (GLASS_LIQUID_LIGHT / held_area)
		held = Color(minf(held.r, 1.0), minf(held.g, 1.0), minf(held.b, 1.0))
		full = held.lerp(GLASS_COLOR, GLASS_OVER)
		neck = GLASS_COLOR.lerp(held, GLASS_NECK_TINT)
	else:
		# The file's own colours as they blend: the liquid behind the glass, and the glass alone above it.
		held = held * (1.0 / held_area)
		shell = shell * (1.0 / maxf(shell_area, 1e-9))
		neck = Color(shell.r, shell.g, shell.b, 1.0)
		full = Color(held.r, held.g, held.b, 1.0).lerp(neck, shell.a)
	var top := inner.end.y + inner.size.y * 0.15
	var cols := PackedColorArray()
	cols.resize(verts.size())
	for i in verts.size():
		cols[i] = full if verts[i].y <= top else neck
	for t in n:
		if is_glass[t] == 1:
			tris[t] = (cols[idx[t * 3]] + cols[idx[t * 3 + 1]] + cols[idx[t * 3 + 2]]) / 3.0
	return {"cols": cols, "keep": is_glass, "tris": tris, "held": full, "neck": neck, "top": top,
		"mouth": outer.end.y - outer.size.y * 0.09}


static func _surface_enclosure(mesh: Mesh) -> Dictionary:
	var surfaces: Array = mesh.get_meta(SURFACES_META)
	var n := mini(mesh.get_surface_count(), surfaces.size())
	var surf_arrays: Array = []
	var boxes: Array[AABB] = []
	var vols: Array[float] = []
	var glasses: Array[bool] = []
	var alphas: Array[float] = []
	var rep_cols: Array[Color] = []
	var vert_mults: Array[Color] = []
	var emits: Array[Color] = []
	var raw_emits: Array[Vector3] = []
	for i in n:
		var arrays := _peek(mesh, i)
		surf_arrays.append(arrays)
		var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		var box := AABB(verts[0], Vector3.ZERO) if not verts.is_empty() else AABB()
		for v in verts:
			box = box.expand(v)
		boxes.append(box)
		vols.append(box.get_volume())
		var s: Array = surfaces[i]
		var src := s[0] as BaseMaterial3D
		var file_cols := bool(s[1])
		var glass := is_see_through(src)
		glasses.append(glass)
		alphas.append(src.albedo_color.a if src != null else 1.0)
		var tex_col := _mean_texture_color(src.albedo_texture) if src != null and src.albedo_texture != null else Color.WHITE
		var mat_lin := src.albedo_color.srgb_to_linear() if src != null else Color.WHITE
		var rep := Color(mat_lin.r * tex_col.r, mat_lin.g * tex_col.g, mat_lin.b * tex_col.b, 1.0)
		rep_cols.append(rep)
		vert_mults.append(rep if file_cols else tex_col)
		var em := Color(0.0, 0.0, 0.0, 0.0)
		var raw_em := Vector3.ZERO
		if src != null and src.emission_enabled:
			var elin := src.emission.srgb_to_linear()
			var gain := minf(src.emission_energy_multiplier * 0.35, 0.75)
			em = Color(elin.r * gain, elin.g * gain, elin.b * gain, 0.0)
			raw_em = Vector3(elin.r, elin.g, elin.b) * src.emission_energy_multiplier
			if src.emission_texture != null:
				var etex := _mean_texture_color(src.emission_texture)
				raw_em = Vector3(raw_em.x * etex.r, raw_em.y * etex.g, raw_em.z * etex.b)
		emits.append(em)
		raw_emits.append(raw_em)
	var skip: Array[bool] = []
	var override_col: Array = []
	var override_albedo: Array = []
	var override_em: Array = []
	skip.resize(n)
	override_col.resize(n)
	override_albedo.resize(n)
	override_em.resize(n)
	for i in n:
		if not glasses[i]:
			continue
		var best_j := -1
		var best_vol := -1.0
		var outer := boxes[i].grow(0.015)
		for j in n:
			if j == i or skip[j]:
				continue
			if vols[j] < vols[i] * 0.95 and outer.encloses(boxes[j]) and vols[j] > best_vol:
				best_j = j
				best_vol = vols[j]
		if best_j >= 0:
			var t := clampf(alphas[i], 0.0, 0.85)
			var inner_c := Color(rep_cols[best_j].r + emits[best_j].r, rep_cols[best_j].g + emits[best_j].g,
				rep_cols[best_j].b + emits[best_j].b, 1.0)
			var outer_c := Color(rep_cols[i].r + emits[i].r, rep_cols[i].g + emits[i].g, rep_cols[i].b + emits[i].b, 1.0)
			var blended := inner_c.lerp(outer_c, t)
			blended.a = 1.0
			override_col[i] = blended
			var al_blended := rep_cols[best_j].lerp(rep_cols[i], t)
			al_blended.a = 1.0
			override_albedo[i] = al_blended
			override_em[i] = raw_emits[best_j].lerp(raw_emits[i], t)
			skip[best_j] = true
	return {
		"n": n,
		"surf_arrays": surf_arrays,
		"vert_mults": vert_mults,
		"emits": emits,
		"skip": skip,
		"override_col": override_col,
		"override_albedo": override_albedo,
		"override_em": override_em,
	}


## Area-weighted surface statistics for LOD1/LOD2 shading & box proxy colors (cached on LOD_STATS_META).
static func lod_stats(mesh: Mesh) -> Dictionary:
	if mesh == null:
		return {
			"mean_color": Color.WHITE, "top_color": Color.WHITE, "side_color": Color.WHITE,
			"tex_mean": Color.WHITE, "surf_tex_means": [], "eff_roughness": 0.8, "eff_metallic": 0.0,
			"eff_emission": Color.BLACK, "eff_emission_energy": 0.0, "has_emission": false,
		}
	if mesh.has_meta(LOD_STATS_META):
		return mesh.get_meta(LOD_STATS_META) as Dictionary
	var own := has_own(mesh)
	var surfaces: Array = mesh.get_meta(SURFACES_META) if own else []
	var enc: Dictionary = _surface_enclosure(mesh) if needs_lod(mesh) else {}
	var skip: Array = enc.get("skip", [])
	var override_albedo: Array = enc.get("override_albedo", [])
	var override_em: Array = enc.get("override_em", [])
	var enc_arrays: Array = enc.get("surf_arrays", [])
	var n := mesh.get_surface_count()
	var sum_col := Vector3.ZERO
	var sum_area := 0.0
	var sum_top := Vector3.ZERO
	var sum_top_w := 0.0
	var sum_side := Vector3.ZERO
	var sum_side_w := 0.0
	var sum_r := 0.0
	var sum_m := 0.0
	var sum_rm_w := 0.0
	var sum_tn := Vector3.ZERO
	var sum_tn_w := 0.0
	var sum_em := Vector3.ZERO
	var sum_tex := Vector3.ZERO
	var sum_tex_w := 0.0
	var surf_tex_means: Array[Color] = []
	surf_tex_means.resize(n)
	surf_tex_means.fill(Color.WHITE)
	var shared_pbr := pbr_material(mesh)
	var shared_pic := picture(mesh)
	var use_pbr_maps := own or shared_pbr != null
	for i in n:
		if i < skip.size() and bool(skip[i]):
			continue
		var arrays: Array = enc_arrays[i] if i < enc_arrays.size() else _peek(mesh, i)
		var verts: Variant = arrays[Mesh.ARRAY_VERTEX]
		if not (verts is PackedVector3Array) or (verts as PackedVector3Array).is_empty():
			continue
		var v_arr := verts as PackedVector3Array
		var norms: Variant = arrays[Mesh.ARRAY_NORMAL]
		var has_n := norms is PackedVector3Array and (norms as PackedVector3Array).size() == v_arr.size()
		var n_arr := norms as PackedVector3Array if has_n else PackedVector3Array()
		var vcols: Variant = arrays[Mesh.ARRAY_COLOR]
		var has_vc := vcols is PackedColorArray and (vcols as PackedColorArray).size() == v_arr.size()
		var vc_arr := vcols as PackedColorArray if has_vc else PackedColorArray()
		var uvs: Variant = arrays[Mesh.ARRAY_TEX_UV]
		var has_uv := uvs is PackedVector2Array and (uvs as PackedVector2Array).size() == v_arr.size()
		var uv_arr := uvs as PackedVector2Array if has_uv else PackedVector2Array()
		var idx_v: Variant = arrays[Mesh.ARRAY_INDEX]
		var has_idx := idx_v is PackedInt32Array and not (idx_v as PackedInt32Array).is_empty()
		var idx := idx_v as PackedInt32Array if has_idx else PackedInt32Array()
		var tri_count := idx.size() / 3 if has_idx else v_arr.size() / 3
		if tri_count <= 0:
			continue
		var src: BaseMaterial3D = null
		var file_cols := false
		if own and i < surfaces.size() and surfaces[i] is Array and not (surfaces[i] as Array).is_empty():
			src = (surfaces[i] as Array)[0] as BaseMaterial3D
			file_cols = (surfaces[i] as Array).size() > 1 and bool((surfaces[i] as Array)[1])
		elif shared_pbr != null:
			src = shared_pbr
		else:
			src = mesh.surface_get_material(i) as BaseMaterial3D
		var albedo_tex: Texture2D = null
		if pictures:
			if own:
				albedo_tex = src.albedo_texture if src != null else null
			else:
				albedo_tex = shared_pic if shared_pic != null else (src.albedo_texture if src != null else null)
		var fallback_tex := _mean_texture_color(albedo_tex) if albedo_tex != null else Color.WHITE
		var albedo_img := _readable_image(albedo_tex) if (albedo_tex != null and has_uv) else null
		var mat_mult := src.albedo_color.srgb_to_linear() if (own and file_cols and src != null) else Color.WHITE
		var fallback_vc := src.albedo_color.srgb_to_linear() if (not own and src != null) else Color.WHITE
		var ov_col: Variant = override_albedo[i] if i < override_albedo.size() else null
		var ov_em: Variant = override_em[i] if i < override_em.size() else null
		var base_r := src.roughness if (use_pbr_maps and src != null) else 0.8
		var base_m := float(glass_info(src)[1]) if (use_pbr_maps and src != null) else 0.0
		var flask := _flask_parts(arrays, src) if (own and pictures) else {}
		if not flask.is_empty():
			base_m = 0.0  # (the far forms: the blended colours in plain vertex colours, not metal)
		var orm_tex: Texture2D = (src.metallic_texture if src.metallic_texture != null else src.roughness_texture) if (use_pbr_maps and src != null) else null
		var orm_img := _readable_image(orm_tex) if (orm_tex != null and has_uv) else null
		var norm_tex: Texture2D = src.normal_texture if (use_pbr_maps and src != null and src.normal_enabled and src.normal_texture != null and src.normal_texture != src.albedo_texture) else null
		var norm_img := _readable_image(norm_tex) if (norm_tex != null and has_uv) else null
		var norm_scale := src.normal_scale if src != null else 1.0
		var em_enabled := src != null and src.emission_enabled
		var em_base := Vector3.ZERO
		if em_enabled:
			var elin := src.emission.srgb_to_linear()
			em_base = Vector3(elin.r, elin.g, elin.b) * src.emission_energy_multiplier
		var em_tex: Texture2D = src.emission_texture if (em_enabled and src.emission_texture != null) else null
		var em_img := _readable_image(em_tex) if (em_tex != null and has_uv) else null
		var em_tex_fallback := _mean_texture_color(em_tex) if (em_tex != null and em_img == null) else Color.WHITE
		var surf_tex_sum := Vector3.ZERO
		var surf_tex_w := 0.0
		var step := maxi(1, tri_count / 500)
		for t in range(0, tri_count, step):
			if not flask.is_empty() and flask["keep"][t] == 0:
				continue  # (the liquid inside: the glass round it has its colour)
			var ia := idx[t * 3] if has_idx else t * 3
			var ib := idx[t * 3 + 1] if has_idx else t * 3 + 1
			var ic := idx[t * 3 + 2] if has_idx else t * 3 + 2
			var p0 := v_arr[ia]
			var p1 := v_arr[ib]
			var p2 := v_arr[ic]
			var cr := (p1 - p0).cross(p2 - p0)
			var area := maxf(0.5 * cr.length(), 1e-7)
			var fn := Vector3.UP
			if has_n:
				var ns := n_arr[ia] + n_arr[ib] + n_arr[ic]
				fn = ns.normalized() if ns.length_squared() > 1e-12 else Vector3.UP
			else:
				var fc := (p2 - p0).cross(p1 - p0)
				fn = fc.normalized() if fc.length_squared() > 1e-12 else Vector3.UP
			var uv_c := (uv_arr[ia] + uv_arr[ib] + uv_arr[ic]) / 3.0 if has_uv else Vector2.ZERO
			var tex_c := fallback_tex
			if albedo_img != null:
				var px := _sample_image(albedo_img, uv_c)
				if px.a > 0.05:
					tex_c = px.srgb_to_linear()
			if not flask.is_empty():
				tex_c = flask["tris"][t]
			if albedo_tex != null:
				surf_tex_sum += Vector3(tex_c.r, tex_c.g, tex_c.b) * area
				surf_tex_w += area
			var tri_v := Vector3.ZERO
			if ov_col is Color:
				var oc := ov_col as Color
				tri_v = Vector3(oc.r, oc.g, oc.b)
			elif not flask.is_empty():
				tri_v = Vector3(tex_c.r, tex_c.g, tex_c.b)
			else:
				var vc := Color(
					(vc_arr[ia].r + vc_arr[ib].r + vc_arr[ic].r) / 3.0,
					(vc_arr[ia].g + vc_arr[ib].g + vc_arr[ic].g) / 3.0,
					(vc_arr[ia].b + vc_arr[ib].b + vc_arr[ic].b) / 3.0, 1.0
				) if has_vc else fallback_vc
				tri_v = Vector3(vc.r * mat_mult.r * tex_c.r, vc.g * mat_mult.g * tex_c.g, vc.b * mat_mult.b * tex_c.b)
			sum_col += tri_v * area
			sum_area += area
			if fn.y > 0.35:
				sum_top += tri_v * area
				sum_top_w += area
			elif absf(fn.y) <= 0.35:
				sum_side += tri_v * area
				sum_side_w += area
			var w_up := area * (0.25 + 0.75 * maxf(fn.y, 0.0))
			var tri_r := base_r
			var tri_m := base_m
			if orm_img != null:
				var orm_px := _sample_image(orm_img, uv_c)
				tri_r = clampf(base_r * orm_px.g, 0.0, 1.0)
				tri_m = clampf(base_m * orm_px.b, 0.0, 1.0)
			sum_r += tri_r * w_up
			sum_m += tri_m * w_up
			sum_rm_w += w_up
			if norm_img != null:
				var np := _sample_image(norm_img, uv_c)
				var nv := Vector3((np.r * 2.0 - 1.0) * norm_scale, (np.g * 2.0 - 1.0) * norm_scale, maxf(np.b * 2.0 - 1.0, 0.05)).normalized()
				sum_tn += nv * w_up
				sum_tn_w += w_up
			if ov_em is Vector3:
				sum_em += (ov_em as Vector3) * area
			elif em_enabled:
				var ec := em_tex_fallback
				if em_img != null:
					var ep := _sample_image(em_img, uv_c)
					ec = ep.srgb_to_linear()
				sum_em += Vector3(em_base.x * ec.r, em_base.y * ec.g, em_base.z * ec.b) * area
		if surf_tex_w > 0.0:
			var tv := surf_tex_sum / surf_tex_w
			surf_tex_means[i] = Color(tv.x, tv.y, tv.z, 1.0)
			sum_tex += tv * surf_tex_w
			sum_tex_w += surf_tex_w
		elif albedo_tex != null:
			surf_tex_means[i] = fallback_tex
			sum_tex += Vector3(fallback_tex.r, fallback_tex.g, fallback_tex.b) * 1e-4
			sum_tex_w += 1e-4
	var mean_v := sum_col / sum_area if sum_area > 0.0 else Vector3.ONE
	var top_v := sum_top / sum_top_w if sum_top_w > 0.0 else mean_v
	var side_v := sum_side / sum_side_w if sum_side_w > 0.0 else mean_v
	var tex_v := sum_tex / sum_tex_w if sum_tex_w > 0.0 else Vector3.ONE
	var eff_r := clampf(sum_r / sum_rm_w, 0.0, 1.0) if sum_rm_w > 0.0 else 0.8
	var eff_m := clampf(sum_m / sum_rm_w, 0.0, 1.0) if sum_rm_w > 0.0 else 0.0
	if sum_tn_w > 0.0:
		var avg_len := (sum_tn / sum_tn_w).length()
		var norm_var := clampf((1.0 - minf(avg_len, 1.0)) / maxf(avg_len, 0.2), 0.0, 0.35)
		eff_r = clampf(sqrt(eff_r * eff_r + norm_var * 0.5), eff_r, 1.0)
	var avg_em := sum_em / sum_area if sum_area > 0.0 else Vector3.ZERO
	var max_em := maxf(avg_em.x, maxf(avg_em.y, avg_em.z))
	var has_em := max_em > 0.001
	var eff_em := Color.BLACK
	if has_em:
		eff_em = Color(avg_em.x / max_em, avg_em.y / max_em, avg_em.z / max_em, 1.0).linear_to_srgb()
	var stats := {
		"mean_color": Color(mean_v.x, mean_v.y, mean_v.z, 1.0),
		"top_color": Color(top_v.x, top_v.y, top_v.z, 1.0),
		"side_color": Color(side_v.x, side_v.y, side_v.z, 1.0),
		"tex_mean": Color(tex_v.x, tex_v.y, tex_v.z, 1.0),
		"surf_tex_means": surf_tex_means,
		"eff_roughness": eff_r,
		"eff_metallic": eff_m,
		"eff_emission": eff_em,
		"eff_emission_energy": max_em if has_em else 0.0,
		"has_emission": has_em,
	}
	mesh.set_meta(LOD_STATS_META, stats)
	return stats


## Merges a multi-surface or see-through own-look item into a single opaque surface with baked linear vertex
## colours (outer glass shells blend the colour of any enclosed liquid and drop its occluded triangles).
static func simple_mesh(mesh: Mesh) -> Mesh:
	if not needs_lod(mesh):
		return mesh
	if mesh.has_meta(SIMPLE_META):
		return mesh.get_meta(SIMPLE_META) as Mesh
	var enc := _surface_enclosure(mesh)
	var n := int(enc["n"])
	var surf_arrays: Array = enc["surf_arrays"]
	var vert_mults: Array = enc["vert_mults"]
	var emits: Array = enc["emits"]
	var skip: Array = enc["skip"]
	var override_col: Array = enc["override_col"]
	var surfaces: Array = mesh.get_meta(SURFACES_META)
	var out_verts := PackedVector3Array()
	var out_norms := PackedVector3Array()
	var out_cols := PackedColorArray()
	var out_idx := PackedInt32Array()
	for i in n:
		if bool(skip[i]):
			continue
		var arrays: Array = surf_arrays[i]
		var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		if verts.is_empty():
			continue
		var base_v := out_verts.size()
		out_verts.append_array(verts)
		var norms: Variant = arrays[Mesh.ARRAY_NORMAL]
		if norms is PackedVector3Array and (norms as PackedVector3Array).size() == verts.size():
			out_norms.append_array(norms as PackedVector3Array)
		else:
			var up := PackedVector3Array()
			up.resize(verts.size())
			up.fill(Vector3.UP)
			out_norms.append_array(up)
		var vcols: Variant = arrays[Mesh.ARRAY_COLOR]
		var ov: Variant = override_col[i]
		var flask := _flask_parts(arrays, (surfaces[i] as Array)[0] as BaseMaterial3D) if pictures else {}
		if not flask.is_empty():
			out_cols.append_array(flask["cols"])
		elif ov is Color:
			var fill := PackedColorArray()
			fill.resize(verts.size())
			fill.fill(ov as Color)
			out_cols.append_array(fill)
		else:
			var mult: Color = vert_mults[i]
			var em: Color = emits[i]
			var has_vc := vcols is PackedColorArray and (vcols as PackedColorArray).size() == verts.size()
			var src_vc: PackedColorArray = vcols as PackedColorArray if has_vc else PackedColorArray()
			var cols := PackedColorArray()
			cols.resize(verts.size())
			for k in verts.size():
				var vc := src_vc[k] if has_vc else Color.WHITE
				cols[k] = Color(vc.r * mult.r + em.r, vc.g * mult.g + em.g, vc.b * mult.b + em.b, 1.0)
			out_cols.append_array(cols)
		var idx: Variant = arrays[Mesh.ARRAY_INDEX]
		var from := out_idx.size()
		if idx is PackedInt32Array and not (idx as PackedInt32Array).is_empty():
			for t in (idx as PackedInt32Array):
				out_idx.append(base_v + t)
		else:
			for k in verts.size():
				out_idx.append(base_v + k)
		if not flask.is_empty():
			var kept := _kept_indices(out_idx.slice(from), flask["keep"])
			out_idx = out_idx.slice(0, from)
			out_idx.append_array(kept)
	if out_verts.is_empty():
		return mesh
	var merged := []
	merged.resize(Mesh.ARRAY_MAX)
	merged[Mesh.ARRAY_VERTEX] = out_verts
	merged[Mesh.ARRAY_NORMAL] = out_norms
	merged[Mesh.ARRAY_COLOR] = out_cols
	merged[Mesh.ARRAY_INDEX] = out_idx
	var out := ArrayMesh.new()
	_add(out, merged)
	out.set_meta(SIMPLE_FLAG_META, true)
	mesh.set_meta(SIMPLE_META, out)
	return out


## A multi-surface own-look item mesh with distance-banded LOD surfaces: full own-material surfaces within
## `lod_dist` tiles of the camera, and one merged opaque simple_mesh() surface at/beyond `lod_dist`.
static func dressed_lod(mesh: Mesh, shader: Shader, lod_dist: float) -> Mesh:
	if not item_lod or not needs_lod(mesh) or lod_dist <= 0.0:
		return dressed(mesh, shader)
	var copies: Dictionary = mesh.get_meta(DRESSED_LOD_META, {})
	var key := [shader, lod_dist]
	if copies.has(key):
		return copies[key]
	var detailed := dressed(mesh, shader)
	var simple := simple_mesh(mesh)
	if simple == mesh or simple.get_surface_count() == 0:
		return detailed
	var out := ArrayMesh.new()
	var dist_sq := lod_dist * lod_dist
	for i in detailed.get_surface_count():
		_add(out, _peek(detailed, i))
		var m := detailed.surface_get_material(i) as ShaderMaterial
		if m != null:
			# (copy_material: duplicate() would ask the renderer for every uniform; --render-reads=old: duplicate())
			var dup := RenderReads.copy_material(m)
			dup.set_shader_parameter("lod_max_sq", dist_sq)
			out.surface_set_material(i, dup)
	_add(out, _peek(simple, 0))
	var smat := ShaderMaterial.new()
	smat.shader = Looks.shader_for(ItemShader)
	smat.set_shader_parameter("exposure", 1.0)
	smat.set_shader_parameter("lod_min_sq", dist_sq)
	_apply_lod_shading_params(smat, mesh, true, false)
	out.surface_set_material(out.get_surface_count() - 1, smat)
	copies[key] = out
	mesh.set_meta(DRESSED_LOD_META, copies)
	return out


## Base-colour picture used by geometric LOD1 / far lane materials for `mesh`, including single-surface
## opaque own-look items that carry an albedo_texture instead of PICTURE_META.
static func lod_picture(mesh: Mesh) -> Texture2D:
	var tex := picture(mesh)
	if tex != null:
		return tex
	if has_own(mesh) and not needs_lod(mesh) and pictures:
		var surfaces: Array = mesh.get_meta(SURFACES_META)
		if surfaces.size() == 1 and surfaces[0] is Array and (surfaces[0] as Array).size() > 0:
			var src := (surfaces[0] as Array)[0] as BaseMaterial3D
			if src != null:
				return src.albedo_texture
	return null


static func _mesh_tri_count(mesh: Mesh) -> int:
	if mesh == null:
		return 0
	var total := 0
	for i in mesh.get_surface_count():
		if cpu_arrays and mesh is ArrayMesh:
			# An ArrayMesh's count from its own index and vertex counts: no arrays (a renderer read without a
			# CPU copy) needed (--render-reads=old: from the arrays).
			total += RenderReads.triangles(mesh, i)
			continue
		var arrays := _peek(mesh, i)
		var idx: Variant = arrays[Mesh.ARRAY_INDEX]
		if idx is PackedInt32Array and not (idx as PackedInt32Array).is_empty():
			total += (idx as PackedInt32Array).size() / 3
		else:
			var verts: Variant = arrays[Mesh.ARRAY_VERTEX]
			if verts is PackedVector3Array:
				total += (verts as PackedVector3Array).size() / 3
	return total


static func _merge_for_lod(base: Mesh, orig: Mesh, tex: Texture2D) -> Array:
	var n := base.get_surface_count()
	if n == 0:
		return []
	var keep_uv := tex != null
	if keep_uv:
		for i in n:
			var a := _peek(base, i)
			var v: Variant = a[Mesh.ARRAY_VERTEX]
			var u: Variant = a[Mesh.ARRAY_TEX_UV]
			if not (v is PackedVector3Array) or not (u is PackedVector2Array) \
					or (u as PackedVector2Array).size() != (v as PackedVector3Array).size():
				keep_uv = false
				break
	if n == 1:
		var arrays := _arrays(base, 0)
		var verts: Variant = arrays[Mesh.ARRAY_VERTEX]
		if not (verts is PackedVector3Array) or (verts as PackedVector3Array).is_empty():
			return []
		var v_arr := verts as PackedVector3Array
		var out := []
		out.resize(Mesh.ARRAY_MAX)
		out[Mesh.ARRAY_VERTEX] = v_arr
		var norms: Variant = arrays[Mesh.ARRAY_NORMAL]
		if norms is PackedVector3Array and (norms as PackedVector3Array).size() == v_arr.size():
			out[Mesh.ARRAY_NORMAL] = norms as PackedVector3Array
		else:
			var up := PackedVector3Array()
			up.resize(v_arr.size())
			up.fill(Vector3.UP)
			out[Mesh.ARRAY_NORMAL] = up
		var cols: Variant = arrays[Mesh.ARRAY_COLOR]
		if cols is PackedColorArray and (cols as PackedColorArray).size() == v_arr.size():
			var c_arr := cols as PackedColorArray
			if base == orig and has_own(orig):
				var surfaces: Array = orig.get_meta(SURFACES_META)
				if surfaces.size() == 1 and surfaces[0] is Array and bool((surfaces[0] as Array)[1]):
					var src := (surfaces[0] as Array)[0] as BaseMaterial3D
					if src != null and src.albedo_color != Color.WHITE:
						var mult := src.albedo_color.srgb_to_linear()
						var tinted := PackedColorArray()
						tinted.resize(v_arr.size())
						for k in v_arr.size():
							tinted[k] = Color(c_arr[k].r * mult.r, c_arr[k].g * mult.g, c_arr[k].b * mult.b, 1.0)
						c_arr = tinted
			out[Mesh.ARRAY_COLOR] = c_arr
		if keep_uv:
			out[Mesh.ARRAY_TEX_UV] = arrays[Mesh.ARRAY_TEX_UV] as PackedVector2Array
		var idx: Variant = arrays[Mesh.ARRAY_INDEX]
		if idx is PackedInt32Array and not (idx as PackedInt32Array).is_empty():
			out[Mesh.ARRAY_INDEX] = idx as PackedInt32Array
		else:
			var gen := PackedInt32Array()
			gen.resize(v_arr.size())
			for k in v_arr.size():
				gen[k] = k
			out[Mesh.ARRAY_INDEX] = gen
		return out
	var out_verts := PackedVector3Array()
	var out_norms := PackedVector3Array()
	var out_cols := PackedColorArray()
	var out_uvs := PackedVector2Array()
	var out_idx := PackedInt32Array()
	for i in n:
		var arrays := _peek(base, i)
		var verts: Variant = arrays[Mesh.ARRAY_VERTEX]
		if not (verts is PackedVector3Array) or (verts as PackedVector3Array).is_empty():
			continue
		var v_arr := verts as PackedVector3Array
		var base_v := out_verts.size()
		out_verts.append_array(v_arr)
		var norms: Variant = arrays[Mesh.ARRAY_NORMAL]
		if norms is PackedVector3Array and (norms as PackedVector3Array).size() == v_arr.size():
			out_norms.append_array(norms as PackedVector3Array)
		else:
			var up := PackedVector3Array()
			up.resize(v_arr.size())
			up.fill(Vector3.UP)
			out_norms.append_array(up)
		var cols: Variant = arrays[Mesh.ARRAY_COLOR]
		if cols is PackedColorArray and (cols as PackedColorArray).size() == v_arr.size():
			out_cols.append_array(cols as PackedColorArray)
		else:
			var mat := base.surface_get_material(i) as BaseMaterial3D
			var c := mat.albedo_color.srgb_to_linear() if mat != null else Color.WHITE
			var fill := PackedColorArray()
			fill.resize(v_arr.size())
			fill.fill(Color(c.r, c.g, c.b, 1.0))
			out_cols.append_array(fill)
		if keep_uv:
			out_uvs.append_array(arrays[Mesh.ARRAY_TEX_UV] as PackedVector2Array)
		var idx: Variant = arrays[Mesh.ARRAY_INDEX]
		if idx is PackedInt32Array and not (idx as PackedInt32Array).is_empty():
			for t in (idx as PackedInt32Array):
				out_idx.append(base_v + t)
		else:
			for k in v_arr.size():
				out_idx.append(base_v + k)
	if out_verts.is_empty():
		return []
	var merged := []
	merged.resize(Mesh.ARRAY_MAX)
	merged[Mesh.ARRAY_VERTEX] = out_verts
	merged[Mesh.ARRAY_NORMAL] = out_norms
	merged[Mesh.ARRAY_COLOR] = out_cols
	if keep_uv:
		merged[Mesh.ARRAY_TEX_UV] = out_uvs
	merged[Mesh.ARRAY_INDEX] = out_idx
	return merged


static func _compact_lod_arrays(arrays: Array, idx: PackedInt32Array) -> Array:
	var n: Object = _native()
	if n != null:
		var res: Array = n.call(&"compact_lod_arrays", arrays, idx)
		return res
	var verts := arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array
	var count := verts.size()
	var new_of := PackedInt32Array()
	new_of.resize(count)
	new_of.fill(-1)
	var used := PackedInt32Array()
	var out_idx := PackedInt32Array()
	out_idx.resize(idx.size())
	for k in idx.size():
		var v := idx[k]
		if new_of[v] < 0:
			new_of[v] = used.size()
			used.append(v)
		out_idx[k] = new_of[v]
	var out_verts := PackedVector3Array()
	out_verts.resize(used.size())
	for k in used.size():
		out_verts[k] = verts[used[k]]
	var out := []
	out.resize(Mesh.ARRAY_MAX)
	out[Mesh.ARRAY_VERTEX] = out_verts
	var norms: Variant = arrays[Mesh.ARRAY_NORMAL]
	if norms is PackedVector3Array and (norms as PackedVector3Array).size() == count:
		var sn := norms as PackedVector3Array
		var out_norms := PackedVector3Array()
		out_norms.resize(used.size())
		for k in used.size():
			out_norms[k] = sn[used[k]]
		out[Mesh.ARRAY_NORMAL] = out_norms
	var cols: Variant = arrays[Mesh.ARRAY_COLOR]
	if cols is PackedColorArray and (cols as PackedColorArray).size() == count:
		var sc := cols as PackedColorArray
		var out_cols := PackedColorArray()
		out_cols.resize(used.size())
		for k in used.size():
			out_cols[k] = sc[used[k]]
		out[Mesh.ARRAY_COLOR] = out_cols
	var uvs: Variant = arrays[Mesh.ARRAY_TEX_UV]
	if uvs is PackedVector2Array and (uvs as PackedVector2Array).size() == count:
		var su := uvs as PackedVector2Array
		var out_uvs := PackedVector2Array()
		out_uvs.resize(used.size())
		for k in used.size():
			out_uvs[k] = su[used[k]]
		out[Mesh.ARRAY_TEX_UV] = out_uvs
	out[Mesh.ARRAY_INDEX] = out_idx
	return out


static func _bake_uv_colors(arrays: Array, tex: Texture2D, pre: Array = []) -> PackedColorArray:
	# `pre`: [Image, mean colour] read beforehand (the LOD1 search on a job thread touches no texture).
	var mean: Color = pre[1] if pre.size() == 2 else _mean_texture_color(tex)
	var img: Image = pre[0] if pre.size() == 2 else _readable_image(tex)
	var n: Object = _native()
	if n != null:
		var res: PackedColorArray = n.call(&"bake_uv_colors", arrays, img, mean)
		return res
	var v_arr := arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array
	var uv_arr := arrays[Mesh.ARRAY_TEX_UV] as PackedVector2Array
	var idx := arrays[Mesh.ARRAY_INDEX] as PackedInt32Array
	var cols: Variant = arrays[Mesh.ARRAY_COLOR]
	var verts_count := v_arr.size()
	var has_img := img != null and not img.is_empty()
	var has_cols := cols is PackedColorArray and (cols as PackedColorArray).size() == verts_count
	var src_cols := cols as PackedColorArray if has_cols else PackedColorArray()
	var sum_r := PackedFloat32Array()
	var sum_g := PackedFloat32Array()
	var sum_b := PackedFloat32Array()
	var sum_w := PackedFloat32Array()
	sum_r.resize(verts_count)
	sum_g.resize(verts_count)
	sum_b.resize(verts_count)
	sum_w.resize(verts_count)
	if has_img and idx.size() >= 3:
		for t in range(0, idx.size() - 2, 3):
			var ia := idx[t]
			var ib := idx[t + 1]
			var ic := idx[t + 2]
			var area := maxf(0.5 * (v_arr[ib] - v_arr[ia]).cross(v_arr[ic] - v_arr[ia]).length(), 1e-6)
			var uvc := (uv_arr[ia] + uv_arr[ib] + uv_arr[ic]) / 3.0
			for vi: int in [ia, ib, ic]:
				var px_c := _sample_image(img, uv_arr[vi] * 0.5 + uvc * 0.5)
				if px_c.a > 0.05:
					var tc := px_c.srgb_to_linear()
					sum_r[vi] += tc.r * area
					sum_g[vi] += tc.g * area
					sum_b[vi] += tc.b * area
					sum_w[vi] += area
	var out := PackedColorArray()
	out.resize(verts_count)
	for k in verts_count:
		var tc := mean
		if sum_w[k] > 0.0:
			var inv := 1.0 / sum_w[k]
			tc = Color(sum_r[k] * inv, sum_g[k] * inv, sum_b[k] * inv, 1.0)
		elif has_img:
			var c := _sample_image(img, uv_arr[k])
			if c.a > 0.05:
				tc = c.srgb_to_linear()
		if has_cols:
			var vc := src_cols[k]
			out[k] = Color(vc.r * tc.r, vc.g * tc.g, vc.b * tc.b, 1.0)
		else:
			out[k] = Color(tc.r, tc.g, tc.b, 1.0)
	return out


static func _weld_for_lod(arrays: Array, cols_override: PackedColorArray, split_normals := true) -> Array:
	var nat: Object = _native()
	if nat != null:
		var res: Array = nat.call(&"weld_for_lod", arrays, cols_override, split_normals)
		return res
	var verts := arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array
	var norms := arrays[Mesh.ARRAY_NORMAL] as PackedVector3Array
	var idx := arrays[Mesh.ARRAY_INDEX] as PackedInt32Array
	var has_cols := not cols_override.is_empty()
	var src_cols := cols_override
	if not has_cols:
		var c_var: Variant = arrays[Mesh.ARRAY_COLOR]
		if c_var is PackedColorArray and (c_var as PackedColorArray).size() == verts.size():
			has_cols = true
			src_cols = c_var as PackedColorArray
	var weld := {}
	var w_verts := PackedVector3Array()
	var w_norms := PackedVector3Array()
	var w_cols := PackedColorArray()
	var counts := PackedInt32Array()
	var remap := PackedInt32Array()
	remap.resize(verts.size())
	for i in verts.size():
		var p := verts[i]
		var n := norms[i]
		var sector := 0
		if split_normals:
			sector = 1 if n.y > 0.5 else (-1 if n.y < -0.5 else 0)
		var key := Vector4i(roundi(p.x * 10000.0), roundi(p.y * 10000.0), roundi(p.z * 10000.0), sector)
		var at: int = weld.get(key, -1)
		if at < 0:
			at = w_verts.size()
			weld[key] = at
			w_verts.append(p)
			w_norms.append(n)
			counts.append(1)
			if has_cols:
				var c := src_cols[i]
				w_cols.append(Color(c.r, c.g, c.b, 1.0))
		else:
			w_norms[at] += n
			counts[at] += 1
			if has_cols:
				var c := src_cols[i]
				w_cols[at] = Color(w_cols[at].r + c.r, w_cols[at].g + c.g, w_cols[at].b + c.b, 1.0)
		remap[i] = at
	for i in w_verts.size():
		w_norms[i] = w_norms[i].normalized() if w_norms[i].length_squared() > 1e-12 else Vector3.UP
		if has_cols and counts[i] > 1:
			var inv := 1.0 / float(counts[i])
			w_cols[i] = Color(w_cols[i].r * inv, w_cols[i].g * inv, w_cols[i].b * inv, 1.0)
	var w_idx := PackedInt32Array()
	for t in range(0, idx.size() - 2, 3):
		var ia := remap[idx[t]]
		var ib := remap[idx[t + 1]]
		var ic := remap[idx[t + 2]]
		if ia != ib and ib != ic and ic != ia:
			w_idx.append_array([ia, ib, ic])
	var out := []
	out.resize(Mesh.ARRAY_MAX)
	out[Mesh.ARRAY_VERTEX] = w_verts
	out[Mesh.ARRAY_NORMAL] = w_norms
	if has_cols:
		out[Mesh.ARRAY_COLOR] = w_cols
	out[Mesh.ARRAY_INDEX] = w_idx
	return out


static func _append_box_quad(p: PackedVector3Array, norms: PackedVector3Array, cols: PackedColorArray, idx: PackedInt32Array,
		p0: Vector3, p1: Vector3, p2: Vector3, p3: Vector3, n: Vector3, col: Color) -> void:
	var base := p.size()
	p.append_array([p0, p1, p2, p3])
	norms.append_array([n, n, n, n])
	cols.append_array([col, col, col, col])
	idx.append_array([base, base + 1, base + 2, base, base + 2, base + 3])


static func _build_colored_box_mesh(box: AABB, top_col: Color, side_col: Color, bottom_col: Color,
		include_bottom: bool, min_y := 0.015) -> ArrayMesh:
	var c := box.get_center()
	var hx := maxf(box.size.x, 0.01) * 0.5
	var hz := maxf(box.size.z, 0.01) * 0.5
	var lo := Vector3(c.x - hx, box.position.y, c.z - hz)
	var hi := Vector3(c.x + hx, maxf(box.end.y, box.position.y + min_y), c.z + hz)
	var p := PackedVector3Array()
	var norms := PackedVector3Array()
	var cols := PackedColorArray()
	var idx := PackedInt32Array()
	# Top (+Y)
	_append_box_quad(p, norms, cols, idx,
		Vector3(lo.x, hi.y, lo.z), Vector3(hi.x, hi.y, lo.z), Vector3(hi.x, hi.y, hi.z), Vector3(lo.x, hi.y, hi.z),
		Vector3.UP, top_col)
	# Sides (-Z, +X, +Z, -X) with outward clockwise winding
	_append_box_quad(p, norms, cols, idx,
		Vector3(lo.x, lo.y, lo.z), Vector3(hi.x, lo.y, lo.z), Vector3(hi.x, hi.y, lo.z), Vector3(lo.x, hi.y, lo.z),
		Vector3.FORWARD, side_col)
	_append_box_quad(p, norms, cols, idx,
		Vector3(hi.x, lo.y, lo.z), Vector3(hi.x, lo.y, hi.z), Vector3(hi.x, hi.y, hi.z), Vector3(hi.x, hi.y, lo.z),
		Vector3.RIGHT, side_col)
	_append_box_quad(p, norms, cols, idx,
		Vector3(hi.x, lo.y, hi.z), Vector3(lo.x, lo.y, hi.z), Vector3(lo.x, hi.y, hi.z), Vector3(hi.x, hi.y, hi.z),
		Vector3.BACK, side_col)
	_append_box_quad(p, norms, cols, idx,
		Vector3(lo.x, lo.y, hi.z), Vector3(lo.x, lo.y, lo.z), Vector3(lo.x, hi.y, lo.z), Vector3(lo.x, hi.y, hi.z),
		Vector3.LEFT, side_col)
	if include_bottom:
		_append_box_quad(p, norms, cols, idx,
			Vector3(lo.x, lo.y, lo.z), Vector3(lo.x, lo.y, hi.z), Vector3(hi.x, lo.y, hi.z), Vector3(hi.x, lo.y, lo.z),
			Vector3.DOWN, bottom_col)
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = p
	arrays[Mesh.ARRAY_NORMAL] = norms
	arrays[Mesh.ARRAY_COLOR] = cols
	arrays[Mesh.ARRAY_INDEX] = idx
	var out := ArrayMesh.new()
	_add(out, arrays)
	return out


static func _lod_box_mesh(base: Mesh, orig: Mesh) -> ArrayMesh:
	var stats := lod_stats(orig)
	var top_c: Color = stats["top_color"]
	var side_c: Color = stats["side_color"]
	var bot_c := Color(side_c.r * 0.75, side_c.g * 0.75, side_c.b * 0.75, 1.0)
	var out := _build_colored_box_mesh(base.get_aabb(), top_c, side_c, bot_c, true)
	out.set_meta(LOD1_NO_UV_META, true)
	if is_simple(base):
		out.set_meta(SIMPLE_FLAG_META, true)
	return out


static func _decimate_welded(src_arrays: Array, baked_cols: PackedColorArray, orig_tris: int,
		cap_tris: int, max_keep_tris: int, split_normals: bool) -> Array:
	var welded := _weld_for_lod(src_arrays, baked_cols, split_normals)
	var welded_idx := welded[Mesh.ARRAY_INDEX] as PackedInt32Array
	if welded_idx.size() < 3:
		return []
	var welded_tris := welded_idx.size() / 3
	var im_w := ImporterMesh.new()
	im_w.add_surface(Mesh.PRIMITIVE_TRIANGLES, welded)
	im_w.generate_lods(180.0, 180.0, [])
	var w_idx := PackedInt32Array()
	var w_tris := orig_tris
	for l in im_w.get_surface_lod_count(0):
		var li := im_w.get_surface_lod_indices(0, l)
		var t := li.size() / 3
		if t < LOD1_FLOOR_TRIS:
			continue
		if t <= cap_tris:
			if w_idx.is_empty() or w_tris > cap_tris \
					or absf(float(t - LOD1_TARGET_TRIS)) < absf(float(w_tris - LOD1_TARGET_TRIS)) \
					or (absf(float(t - LOD1_TARGET_TRIS)) == absf(float(w_tris - LOD1_TARGET_TRIS)) and t < w_tris):
				w_idx = li
				w_tris = t
		elif t <= max_keep_tris and (w_idx.is_empty() or (w_tris > cap_tris and t < w_tris)):
			w_idx = li
			w_tris = t
	if w_idx.is_empty() and welded_tris <= LOD1_MAX_TRIS and welded_tris >= LOD1_FLOOR_TRIS:
		w_idx = welded_idx
		w_tris = welded_tris
	return [w_idx, w_tris, welded] if not w_idx.is_empty() else []


## Automatic geometric LOD1 for item models (mid/far belts and cards): merges multi-surface/glass
## own-look items via simple_mesh() first, simplifies meshes over LOD1_MIN_TRIS via ImporterMesh,
## compacts vertex arrays, drops UVs into baked vertex colors if UV seams block decimation, and
## caps output at LOD1_HARD_CAP_TRIS via a 12-triangle bounding box fallback.
static func lod_mesh(mesh: Mesh) -> Mesh:
	if mesh == null:
		return null
	if not item_geom_lod:
		return simple_mesh(mesh) if needs_lod(mesh) else mesh
	if mesh.has_meta(LOD1_META):
		return mesh.get_meta(LOD1_META) as Mesh
	if _lod_jobs.has(mesh.get_instance_id()):
		var waited := _lod_wait(mesh)
		if waited != null:
			return waited
	var was_pending := _lod_queue.has(mesh)
	_lod_queue.erase(mesh)
	if _lod_wanted.erase(mesh.get_instance_id()):
		_lod_bump = true
		was_pending = true
	var ctx := _lod_prep(mesh, false)
	if ctx.has("result"):
		return ctx["result"] as Mesh
	var out := _lod_apply(mesh, ctx, _lod_search(ctx))
	if was_pending:
		_lod_landed(mesh.get_instance_id())
	return out


## --item-lod-worker=on|off (default on; off = lod_mesh() works everything out on the asking thread, as before): the
## search for an item's LOD1 (ImporterMesh.generate_lods at up to three angles, welded decimation, the baked picture
## colours: the audit's 11-40 ms main-thread frames) runs on Zenith's job threads, started by lod_ahead() when the
## model is read, its result put on the mesh by the main thread (lod_mesh / poll_lods). The preparation (merged
## arrays, picture) and the finishing (the mesh made, the box fallback) stay on the main thread.
static var lod_worker := Switches.on("--item-lod-worker")
## mesh instance id -> [job id, holder [search result], ctx, mesh] of an LOD1 search running on a job thread.
static var _lod_jobs := {}
## LOD1 searches finished on a worker so far (for tests).
static var lods_later := 0


## Meshes waiting for their search to be started (one a frame: the preparation is main-thread work).
static var _lod_queue: Array = []
static var _lod_queue_frame := -1
## An LOD1 a lod_mesh_soon() caller was waiting for landed: `generation` is bumped once at the end of poll_lods().
static var _lod_bump := false


## Queues mesh's LOD1 search for a job thread (a no-op with --item-lod-worker=off or with an LOD1 already);
## poll_lods() starts one a frame, lod_mesh(mesh) later waits for the search or finds it applied.
static func lod_ahead(mesh: Mesh) -> void:
	if not lod_worker or not item_geom_lod or mesh == null or mesh.has_meta(LOD1_META):
		return
	if not _lod_queue.has(mesh) and not _lod_jobs.has(mesh.get_instance_id()):
		_lod_queue.append(mesh)


static func _lod_start(mesh: Mesh) -> void:
	if mesh.has_meta(LOD1_META) or _lod_jobs.has(mesh.get_instance_id()):
		return
	var ctx := _lod_prep(mesh, true)
	if ctx.has("result"):
		return
	var holder := [null]
	var fn := func() -> void: holder[0] = _lod_search(ctx)
	_lod_jobs[mesh.get_instance_id()] = [JobPool.task(fn, JobPool.FAR, "item lod", [holder, ctx], "lods"), holder, ctx, mesh]


## Starts one queued search a frame and puts the finished searches' LOD1s on their meshes (main thread; cheap when
## nothing is queued or running).
static func poll_lods() -> void:
	if _lod_jobs.is_empty() and _lod_queue.is_empty() and not _lod_bump:
		return
	var frame := Engine.get_process_frames()
	if frame == _lod_queue_frame:
		return
	_lod_queue_frame = frame
	if not _lod_queue.is_empty():
		_lod_start(_lod_queue.pop_front())
	for id: int in _lod_jobs.keys():
		var job: Array = _lod_jobs[id]
		if JobPool.task_done(int(job[0]), "lods"):
			_lod_done(id)
	if _lod_bump and _lod_queue.is_empty() and _lod_jobs.is_empty():
		_lod_bump = false
		if lod_redress:
			lod_generation += 1  # (--item-lod-redress) one bump for a whole burst: users re-dress what waited for it
		else:
			generation += 1  # one rebuild for a whole burst of landed LOD1s, like a pack change


static func _lod_done(id: int) -> Mesh:
	var job: Array = _lod_jobs[id]
	_lod_jobs.erase(id)
	JobPool.task_finish(int(job[0]), "lods")
	lods_later += 1
	var mesh: Mesh = job[3]
	_lod_landed(id)
	if mesh.has_meta(LOD1_META):
		return mesh.get_meta(LOD1_META) as Mesh
	var out := _lod_apply(mesh, job[2], job[1][0])
	if _lod_wanted.erase(id):
		_lod_bump = true
	return out


## lod_mesh() asked for a mesh whose search is queued or running: a search no job thread has taken is dropped and
## worked out here (null: the caller does it inline); a running one is waited for (JobPool.task_finish, which on
## WorkerThreadPool waits for the task too, so none is left behind).
static func _lod_wait(mesh: Mesh) -> Mesh:
	var id := mesh.get_instance_id()
	var job: Array = _lod_jobs[id]
	if not JobPool.task_done(int(job[0]), "lods") and not JobPool.started(int(job[0])) and JobPool.cancel(int(job[0])):
		_lod_jobs.erase(id)
		if _lod_wanted.erase(id):
			_lod_bump = true  # the inline search below puts the LOD1 on the mesh: its soon-callers pick it up
		return null
	return _lod_done(id)


## lod_mesh() for a caller that must not stall (belt lanes, item cards): the LOD1 when it is there, else `mesh`
## itself (drawn whole for a few frames) with the search queued; the caller's caches are made again when it lands
## (`generation` bumped once a poll, only for meshes asked for here). The same answer as lod_mesh() once done.
static func lod_mesh_soon(mesh: Mesh) -> Mesh:
	if mesh == null or not lod_worker or not item_geom_lod:
		return lod_mesh(mesh)
	if mesh.has_meta(LOD1_META):
		return mesh.get_meta(LOD1_META) as Mesh
	_lod_wanted[mesh.get_instance_id()] = true
	lod_ahead(mesh)
	return mesh


## Whether mesh's LOD1 is queued or being searched for (lod_material_for then answers the plain material, uncached).
static func lod_pending(mesh: Mesh) -> bool:
	return mesh != null and not mesh.has_meta(LOD1_META) and (_lod_queue.has(mesh) or _lod_jobs.has(mesh.get_instance_id()))


## Instance ids of meshes lod_mesh_soon answered without an LOD1: their users' caches are redone when it lands.
static var _lod_wanted := {}


## --item-lod-redress=on|off (default on; off = a burst of landed LOD1s bumps `generation`, as before). Off, every
## ItemCards owner made every kind again (reset(): the MultiMeshes and their buffers dropped), so the belt job after it
## wrote every item's slot again: 0.5-1.9 s on its thread, the main thread waiting 180-580 ms for it in BeltItems
## (w_bi_wait), once a burst, a few times a minute while new items come into view (4-thread PC, shipped profile).
## On: the burst bumps `lod_generation` instead; ItemCards re-dresses in place only the kinds it dressed while their
## model's LOD1 was being searched for (lod_landed_after), keeping their buffers; belt_lanes.gd makes its chunks
## again as before (it follows both generations).
static var lod_redress := Switches.on("--item-lod-redress")
## Bumped once a burst of landed LOD1s is in (with --item-lod-redress).
static var lod_generation := 0
## [the lod_generation it lands in, mesh instance id] for each pending mesh whose LOD1 was put on it.
static var _lod_landed_log: Array = []


static func _lod_landed(mesh_id: int) -> void:
	if lod_redress:
		if _lod_landed_log.size() > 256 and (_lod_landed_log.size() & 63) == 0:
			var pruned: Array = []
			for e: Array in _lod_landed_log:
				if is_instance_id_valid(int(e[1])):
					pruned.append(e)
			if pruned.size() > 1024:
				pruned = pruned.slice(pruned.size() - 1024)
			_lod_landed_log = pruned
		_lod_landed_log.append([lod_generation + 1, mesh_id])
		_lod_bump = true  # (kinds dressed while it was pending wait for it, asked for with lod_mesh_soon or not)


## Instance ids (keys) of the meshes whose LOD1 landed in a lod_generation after `seen`, up to the current one.
static func lod_landed_after(seen: int) -> Dictionary:
	var out := {}
	for e: Array in _lod_landed_log:
		if int(e[0]) > seen and int(e[0]) <= lod_generation:
			out[int(e[1])] = true
	return out


## Everything of lod_mesh() before the search, on the asking thread. A {"result": mesh} when there is nothing to
## search (the mesh kept on `mesh` already), else the search's inputs. `worker`: the picture and its mean colour read
## here, so the search touches no texture.
static func _lod_prep(mesh: Mesh, worker: bool) -> Dictionary:
	var base := simple_mesh(mesh) if needs_lod(mesh) else mesh
	var orig_tris := _mesh_tri_count(base)
	if orig_tris <= LOD1_MIN_TRIS:
		mesh.set_meta(LOD1_META, base)
		return {"result": base}
	var tex := lod_picture(mesh) if base == mesh else null
	var src_arrays := _merge_for_lod(base, mesh, tex)
	if src_arrays.is_empty():
		mesh.set_meta(LOD1_META, base)
		return {"result": base}
	var has_uv := src_arrays[Mesh.ARRAY_TEX_UV] != null
	var ctx := {
		"base": base, "orig_tris": orig_tris, "tex": tex, "src_arrays": src_arrays, "has_uv": has_uv,
		"cap_tris": mini(LOD1_MAX_TRIS, maxi(LOD1_TARGET_TRIS, int(orig_tris * 0.35))),
		"max_keep_tris": int(orig_tris * 0.80), "pre": [],
	}
	if worker and has_uv and tex != null:
		ctx["pre"] = [_readable_image(tex), _mean_texture_color(tex)]
	return ctx


## The search itself: pure arithmetic on `ctx`'s arrays (and ImporterMesh / SurfaceTool of its own), no mesh or
## texture of the scene touched, so it can run on a job thread. {"idx", "tris", "arrays", "dropped_uv"}.
static func _lod_search(ctx: Dictionary) -> Dictionary:
	var orig_tris: int = ctx["orig_tris"]
	var src_arrays: Array = ctx["src_arrays"]
	var has_uv: bool = ctx["has_uv"]
	var tex: Texture2D = ctx["tex"]
	var cap_tris: int = ctx["cap_tris"]
	var max_keep_tris: int = ctx["max_keep_tris"]
	var target_idx := PackedInt32Array()
	var target_tris := 0
	var best_idx := PackedInt32Array()
	var best_tris := orig_tris
	for angle: float in [60.0, 120.0, 180.0]:
		var im := ImporterMesh.new()
		im.add_surface(Mesh.PRIMITIVE_TRIANGLES, src_arrays)
		im.generate_lods(angle, angle, [])
		for l in im.get_surface_lod_count(0):
			var li := im.get_surface_lod_indices(0, l)
			var t := li.size() / 3
			if t < LOD1_FLOOR_TRIS:
				continue
			if t <= cap_tris:
				if target_idx.is_empty() or absf(float(t - LOD1_TARGET_TRIS)) < absf(float(target_tris - LOD1_TARGET_TRIS)) \
						or (absf(float(t - LOD1_TARGET_TRIS)) == absf(float(target_tris - LOD1_TARGET_TRIS)) and t < target_tris):
					target_idx = li
					target_tris = t
			elif t <= max_keep_tris and (best_idx.is_empty() or t < best_tris):
				best_idx = li
				best_tris = t
		if not target_idx.is_empty():
			break
	var chosen_idx := target_idx if not target_idx.is_empty() else best_idx
	var chosen_tris := target_tris if not target_idx.is_empty() else best_tris
	var use_arrays := src_arrays
	var dropped_uv := false
	var uv_accept_cap := mini(LOD1_UV_MAX_TRIS if has_uv else LOD1_MAX_TRIS, int(orig_tris * 0.60))
	if chosen_idx.is_empty() or chosen_tris > uv_accept_cap:
		var baked_cols := PackedColorArray()
		if has_uv and tex != null:
			baked_cols = _bake_uv_colors(src_arrays, tex, ctx["pre"])
		var res := _decimate_welded(src_arrays, baked_cols, orig_tris, cap_tris, max_keep_tris, true)
		if res.is_empty() or int(res[1]) > LOD1_MAX_TRIS:
			var res_smooth := _decimate_welded(src_arrays, baked_cols, orig_tris, cap_tris, max_keep_tris, false)
			if not res_smooth.is_empty() and (res.is_empty() or int(res_smooth[1]) < int(res[1])):
				res = res_smooth
		if not res.is_empty():
			var w_idx: PackedInt32Array = res[0]
			var w_tris := int(res[1])
			var welded: Array = res[2]
			if chosen_idx.is_empty() or w_tris < chosen_tris:
				use_arrays = welded
				chosen_idx = w_idx
				chosen_tris = w_tris
				dropped_uv = has_uv
	return {"idx": chosen_idx, "tris": chosen_tris, "arrays": use_arrays, "dropped_uv": dropped_uv}


## What lod_mesh() does after the search, on the main thread: the LOD1 mesh made and kept on `mesh`.
static func _lod_apply(mesh: Mesh, ctx: Dictionary, found: Dictionary) -> Mesh:
	var base: Mesh = ctx["base"]
	var chosen_idx: PackedInt32Array = found["idx"]
	if chosen_idx.is_empty() or int(found["tris"]) > LOD1_HARD_CAP_TRIS:
		var box_mesh := _lod_box_mesh(base, mesh)
		mesh.set_meta(LOD1_META, box_mesh)
		return box_mesh
	var compacted := _compact_lod_arrays(found["arrays"], chosen_idx)
	var out := ArrayMesh.new()
	_add(out, compacted)
	if bool(found["dropped_uv"]):
		out.set_meta(LOD1_NO_UV_META, true)
		out.set_meta(SIMPLE_FLAG_META, true)
	elif is_simple(base):
		out.set_meta(SIMPLE_FLAG_META, true)
	mesh.set_meta(LOD1_META, out)
	return out


## 10-triangle model-matched proxy box (top + 4 sides, flat outward normals, distinct top/side
## vertex colors) used at far LOD2 and past --far-belt-3d-dist.
static func lod2_mesh(mesh: Mesh) -> Mesh:
	if mesh == null:
		return null
	if mesh.has_meta(LOD2_META):
		return mesh.get_meta(LOD2_META) as Mesh
	var stats := lod_stats(mesh)
	var top_c: Color = stats["top_color"]
	var side_c: Color = stats["side_color"]
	var out := _build_colored_box_mesh(mesh.get_aabb(), top_c, side_c, side_c, false)
	out.set_meta(LOD1_NO_UV_META, true)
	out.set_meta(LOD2_FLAG_META, true)
	if has_own(mesh) or picture(mesh) != null or pbr_material(mesh) != null:
		out.set_meta(SIMPLE_FLAG_META, true)
	mesh.set_meta(LOD2_META, out)
	return out


static func _lod_exposure(mesh: Mesh, drawn: Mesh) -> float:
	if is_simple(drawn) or lod_picture(mesh) != null or has_own(mesh) or pbr_material(mesh) != null:
		return 1.0
	return EXPOSURE


static func _apply_lod_shading_params(m: ShaderMaterial, mesh: Mesh, is_simple_drawn: bool, allow_emission := true) -> void:
	var stats := lod_stats(mesh)
	var src := pbr_material(mesh)
	var own := has_own(mesh)
	var has_em := allow_emission and bool(stats["has_emission"]) and not is_simple_drawn
	if src != null or own:
		if src != null:
			m.set_shader_parameter("pbr", true)
		if own or has_em:
			m.set_shader_parameter("use_own_rm", true)
		m.set_shader_parameter("pbr_roughness", float(stats["eff_roughness"]))
		m.set_shader_parameter("pbr_metallic", float(stats["eff_metallic"]))
		if has_em:
			m.set_shader_parameter("emission", stats["eff_emission"])
			m.set_shader_parameter("emission_energy", float(stats["eff_emission_energy"]))


## Lightweight opaque ShaderMaterial for geometric LOD1 (`mesh` is the original mesh): skips
## normal maps, ORM textures, and precomputed tangents; folds effective PBR roughness/metallic & emission.
static func lod_material_for(mesh: Mesh) -> ShaderMaterial:
	if mesh == null:
		return material()
	if mesh.has_meta(LOD1_MAT_META):
		return mesh.get_meta(LOD1_MAT_META) as ShaderMaterial
	if lod_pending(mesh):
		return material_for(mesh)  # not kept: made again once the LOD1 is there
	var lod := lod_mesh(mesh)
	var arrays := _peek(lod, 0) if lod != null and lod.get_surface_count() > 0 else []
	var has_uv := arrays.size() > Mesh.ARRAY_TEX_UV and arrays[Mesh.ARRAY_TEX_UV] != null \
		and not lod.has_meta(LOD1_NO_UV_META)
	var tex := lod_picture(mesh)
	var use_pic := has_uv and not is_simple(lod) and tex != null
	var src := pbr_material(mesh)
	if not use_pic and not is_simple(lod) and tex == null and not has_own(mesh) and src == null:
		var plain := material()
		mesh.set_meta(LOD1_MAT_META, plain)
		return plain
	var m := ShaderMaterial.new()
	m.shader = Looks.shader_for(ItemShader)
	if use_pic:
		m.set_shader_parameter("picture", tex)
		ModelTextures.set_nearest(m, "picture", tex)
		m.set_shader_parameter("use_picture", true)
	m.set_shader_parameter("exposure", _lod_exposure(mesh, lod))
	if lod == mesh and has_own(mesh) and not needs_lod(mesh):
		var surfaces: Array = mesh.get_meta(SURFACES_META)
		if surfaces.size() == 1 and surfaces[0] is Array and bool((surfaces[0] as Array)[1]):
			var s_mat := (surfaces[0] as Array)[0] as BaseMaterial3D
			if s_mat != null:
				m.set_shader_parameter("color", s_mat.albedo_color)
				m.set_shader_parameter("exposure", 1.0)
	_apply_lod_shading_params(m, mesh, is_simple(lod), true)
	mesh.set_meta(LOD1_MAT_META, m)
	return m


## Lightweight opaque ShaderMaterial matching `lod2_mesh(mesh)`: untextured, keeps effective PBR
## roughness/metallic and emission, or returns shared `material()` for plain Placeholders.
static func lod2_material_for(mesh: Mesh) -> ShaderMaterial:
	if mesh == null:
		return material()
	if mesh.has_meta(LOD2_MAT_META):
		return mesh.get_meta(LOD2_MAT_META) as ShaderMaterial
	var src := pbr_material(mesh)
	var own := has_own(mesh)
	if not own and src == null and picture(mesh) == null:
		var plain := material()
		mesh.set_meta(LOD2_MAT_META, plain)
		return plain
	var m := ShaderMaterial.new()
	m.shader = Looks.shader_for(ItemShader)
	m.set_shader_parameter("exposure", 1.0)
	_apply_lod_shading_params(m, mesh, false, true)
	mesh.set_meta(LOD2_MAT_META, m)
	return m


## Project the original triangles once per variant during batch setup. Flattening onto
## the native contact rasterizer's XZ plane gives all heights equal weight. In particular,
## empty space between disconnected pieces of ore stays empty. No per-instance work.
static func belt_mask(mesh: Mesh, axis := 1) -> Array:
	var masks: Dictionary = mesh.get_meta(BELT_MASKS_META, {})
	if masks.has(axis):
		return masks[axis]
	var u := Vector3.BACK if axis == 0 else Vector3.RIGHT
	var v := Vector3.BACK if axis == 1 else Vector3.UP
	var basis := Basis(u, Vector3.ZERO, v).transposed().scaled(Vector3.ONE * BELT_MASK_SCALE)
	var project := Transform3D(basis, Vector3.ZERO)
	var groups := []
	for i in mesh.get_surface_count():
		var a := _peek(mesh, i).duplicate(false)
		var vertices: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
		a[Mesh.ARRAY_VERTEX] = project * vertices
		groups.append([[], a, 0])
	var mask := ContactShade.mask_of(groups, [], false)
	var result := []
	if not mask.is_empty():
		var entry := ContactShade.commit_mask(mask)
		if not entry.is_empty():
			var area: Rect2 = entry[0]
			result = [Rect2(area.position / BELT_MASK_SCALE, area.size / BELT_MASK_SCALE), int(entry[1])]
			ContactShade.item_texture()
	masks[axis] = result
	mesh.set_meta(BELT_MASKS_META, masks)
	return result


## A horizontal silhouette and, for taller models, two vertical silhouettes. All
## projections share one surface and one shader. UVs are atlas pixels so resizing
## the atlas never changes a cached proxy. No extra passes for individual stones.
static func shadow_silhouette_mesh(mesh: Mesh) -> ArrayMesh:
	if mesh.has_meta(SHADOW_SILHOUETTE_META):
		return mesh.get_meta(SHADOW_SILHOUETTE_META) as ArrayMesh
	var box := mesh.get_aabb()
	var c := box.get_center()
	var p := PackedVector3Array()
	var uv := PackedVector2Array()
	var idx := PackedInt32Array()
	for axis: int in [1, 0, 2]:
		if axis != 1 and box.size.y < 0.35 * minf(box.size.x, box.size.z):
			break
		var mask := belt_mask(mesh, axis)
		if mask.is_empty():
			continue
		var area: Rect2 = mask[0]
		var slot: int = mask[1]
		var tile := Vector2(slot % ContactShade.MASK_COLS, floori(float(slot) / ContactShade.MASK_COLS))
		var plane := area.grow(-BELT_MASK_MARGIN)
		var start := p.size()
		for corner: Vector2 in [Vector2.ZERO, Vector2.RIGHT, Vector2.ONE, Vector2.DOWN]:
			var xy := plane.position + corner * plane.size
			if axis == 1:
				p.append(Vector3(xy.x, c.y, xy.y))
			elif axis == 0:
				p.append(Vector3(c.x, xy.y, xy.x))
			else:
				p.append(Vector3(xy.x, xy.y, c.z))
			uv.append((tile + (xy - area.position) / area.size) * ContactShade.MASK_SIZE)
		idx.append_array([start, start + 1, start + 2, start, start + 2, start + 3])
	if p.is_empty():
		return shadow_box_mesh(mesh)
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = p
	arrays[Mesh.ARRAY_TEX_UV] = uv
	arrays[Mesh.ARRAY_INDEX] = idx
	var out := ArrayMesh.new()
	_add(out, arrays, 0)
	mesh.set_meta(SHADOW_SILHOUETTE_META, out)
	return out


## Closed 8-vertex, 12-triangle AABB shadow proxy matching `mesh.get_aabb()`, clamped to >= 0.02
## on each axis so flat items don't collapse to zero thickness.
static func shadow_box_mesh(mesh: Mesh) -> ArrayMesh:
	if mesh != null and mesh.has_meta(SHADOW_BOX_META):
		return mesh.get_meta(SHADOW_BOX_META) as ArrayMesh
	var box := mesh.get_aabb() if mesh != null else AABB(Vector3(-0.16, 0.0, -0.16), Vector3(0.32, 0.02, 0.32))
	var c := box.get_center()
	var half := Vector3(maxf(box.size.x, 0.02), maxf(box.size.y, 0.02), maxf(box.size.z, 0.02)) * 0.5
	var lo := c - half
	var hi := c + half
	var p := PackedVector3Array()
	for y: float in [lo.y, hi.y]:
		p.append(Vector3(lo.x, y, lo.z))
		p.append(Vector3(hi.x, y, lo.z))
		p.append(Vector3(hi.x, y, hi.z))
		p.append(Vector3(lo.x, y, hi.z))
	var idx := PackedInt32Array([4, 5, 6, 4, 6, 7, 0, 2, 1, 0, 3, 2])
	for i in 4:
		var j := (i + 1) % 4
		idx.append_array([i, j, j + 4, i, j + 4, i + 4])
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = p
	arrays[Mesh.ARRAY_INDEX] = idx
	var out := ArrayMesh.new()
	_add(out, arrays, 0)
	if mesh != null:
		mesh.set_meta(SHADOW_BOX_META, out)
	return out


## An own-look item model (has_own) as drawn with `shader` (item_own.gdshader for the loose items,
## belt_lane_model.gdshader for far belts): a copy whose every surface has a material of `shader` with
## that surface's file material (own_material); made once per shader and kept with the mesh, so every
## instance shares it. The mesh itself for any other.
static func dressed(mesh: Mesh, shader: Shader) -> Mesh:
	if not has_own(mesh):
		return mesh
	var copies: Dictionary = mesh.get_meta(DRESSED_META, {})
	if copies.has(shader):
		return copies[shader]
	var flasks := _flasks(mesh)
	var split := glass_split()
	var surfaces: Array = mesh.get_meta(SURFACES_META)
	var glass_parts := {}  # a split flask's glass: its surface in `out` -> the surface of `mesh` it is of
	var out: ArrayMesh
	if flasks.is_empty():
		out = copy_mesh(mesh)
	elif not split:
		out = _flask_surfaces(mesh, flasks, true)  # (painted: the liquid the shell hides left out)
	else:
		# Each flask's surface keeps the liquid; its glass is a surface of its own, after the others.
		out = _flask_surfaces(mesh, flasks, false)
		surfaces = surfaces.duplicate()
		for i: int in flasks:
			_add(out, _flask_arrays(_peek(mesh, i), (flasks[i] as Dictionary)["keep"], true))
			out.surface_set_material(out.get_surface_count() - 1, mesh.surface_get_material(i))
			glass_parts[out.get_surface_count() - 1] = i
			surfaces.append(surfaces[i])
		out.set_meta(SURFACES_META, surfaces)
	var blend: Shader = BLEND_TWINS.get(shader) if glass_blend or not glass_parts.is_empty() else null
	var cut: Shader = CUT_TWINS.get(shader)
	var has_tan := has_tangents(mesh)
	var see_through: Array[int] = []
	for i in mini(out.get_surface_count(), surfaces.size()):
		var s: Array = surfaces[i]
		var src := s[0] as BaseMaterial3D
		var glass := blend != null and (glass_parts.has(i) or (glass_blend and is_see_through(src)))
		var use_cut := not glass and not flasks.has(i) and cut != null and src != null and (
			src.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
			or (is_see_through(src) and not glass_blend))
		var target_shader: Shader = blend if glass else (cut if use_cut else shader)
		var m := own_material(src, bool(s[1]), Looks.shader_for(target_shader), pbr_material(mesh) != null, has_tan)
		if flasks.has(i) or glass_parts.has(i):
			# A flask's part has flat colours of its own: no picture fade to the whole model's mean far off.
			m.set_shader_parameter("flask_part", true)
		if flasks.has(i):
			m.set_shader_parameter("alpha_mode", 0)
		if flasks.has(i) and not split:
			var flask: Dictionary = flasks[i]
			var held: Color = flask["held"]
			var neck: Color = flask["neck"]
			m.set_shader_parameter("glass_lit", true)
			m.set_shader_parameter("glass_held", Vector3(held.r, held.g, held.b))
			m.set_shader_parameter("glass_neck", Vector3(neck.r, neck.g, neck.b))
			m.set_shader_parameter("glass_y", Vector2(flask["top"], flask["mouth"]))
		out.surface_set_material(i, m)
		if glass:
			see_through.append(i)
	_order_glass(out, see_through)
	out.remove_meta(DRESSED_META)
	out.remove_meta(DRESSED_LOD_META)
	out.remove_meta(SIMPLE_META)
	out.remove_meta(LOD1_META)
	out.remove_meta(LOD1_MAT_META)
	out.remove_meta(LOD2_META)
	out.remove_meta(LOD2_MAT_META)
	out.remove_meta(LOD_STATS_META)
	out.remove_meta(SHADOW_BOX_META)
	out.remove_meta(SHADOW_SILHOUETTE_META)
	out.remove_meta(BELT_MASKS_META)
	copies[shader] = out
	mesh.set_meta(DRESSED_META, copies)
	return out


## `mesh`'s surfaces that are flasks (_flask_parts), by surface.
static func _flasks(mesh: Mesh) -> Dictionary:
	var out := {}
	if not (glass_lit() or glass_split()) or not pictures:
		return out
	var surfaces: Array = mesh.get_meta(SURFACES_META)
	for i in mini(mesh.get_surface_count(), surfaces.size()):
		var src := (surfaces[i] as Array)[0] as BaseMaterial3D
		if is_see_through(src):
			var parts := _flask_parts(_peek(mesh, i), src)
			if not parts.is_empty():
				out[i] = parts
	return out


## copy_mesh(mesh) with each of `flasks`' surfaces holding only its glass (`glass`) or only the liquid inside it.
static func _flask_surfaces(mesh: Mesh, flasks: Dictionary, glass: bool) -> ArrayMesh:
	var out := ArrayMesh.new()
	out.resource_name = mesh.resource_name
	for key: StringName in mesh.get_meta_list():
		if key != ARRAYS_META:
			out.set_meta(key, mesh.get_meta(key))
	for i in mesh.get_surface_count():
		var arrays := _peek(mesh, i)
		if flasks.has(i):
			arrays = _flask_arrays(arrays, (flasks[i] as Dictionary)["keep"], glass)
		_add(out, arrays)
		out.surface_set_material(i, mesh.surface_get_material(i))
	return out


## A flask surface's arrays with the glass's triangles only (`glass`) or the liquid's (`keep`: _flask_parts'). The
## vertices are shared; only the indices are another array.
static func _flask_arrays(arrays: Array, keep: PackedByteArray, glass: bool) -> Array:
	var out := arrays.duplicate()  # (shallow)
	var n := (arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()
	var idx_v: Variant = arrays[Mesh.ARRAY_INDEX]
	var idx := idx_v as PackedInt32Array if idx_v is PackedInt32Array and not (idx_v as PackedInt32Array).is_empty() \
		else PackedInt32Array(range(n))
	out[Mesh.ARRAY_INDEX] = _kept_indices(idx, keep, 1 if glass else 0)
	return out


static func _kept_indices(idx: PackedInt32Array, keep: PackedByteArray, which := 1) -> PackedInt32Array:
	var out := PackedInt32Array()
	for t in keep.size():
		if keep[t] == which:
			out.append_array(idx.slice(t * 3, t * 3 + 3))
	return out


## Whether a file material is see-through by blending (glTF BLEND), not opaque or cut out.
static func is_see_through(src: BaseMaterial3D) -> bool:
	return src != null and not (src.transparency in [BaseMaterial3D.TRANSPARENCY_DISABLED,
		BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR])


## The order an item's see-through surfaces blend in: the surfaces of one instance sit at the same depth in
## Godot's transparent sort, so a lower render_priority draws first. The smallest (a liquid inside a flask)
## first, the outermost (the glass) last at 0, the priority buildings' glass has; one alone stays at 0.
static func _order_glass(mesh: Mesh, surfaces: Array[int]) -> void:
	if surfaces.size() < 2:
		return
	var sizes := {}
	for i in surfaces:
		var verts: PackedVector3Array = _peek(mesh, i)[Mesh.ARRAY_VERTEX]
		var box := AABB(verts[0], Vector3.ZERO) if not verts.is_empty() else AABB()
		for v in verts:
			box = box.expand(v)
		sizes[i] = box.get_volume()
	surfaces.sort_custom(func(a: int, b: int) -> bool: return float(sizes[a]) > float(sizes[b]))
	for rank in surfaces.size():
		(mesh.surface_get_material(surfaces[rank]) as ShaderMaterial).render_priority = -mini(rank, 100)


## A dressed mesh's surface materials (to set their shader parameters).
static func surface_materials(mesh: Mesh) -> Array:
	var out: Array = []
	for i in mesh.get_surface_count():
		var m := mesh.surface_get_material(i) as ShaderMaterial
		if m != null:
			out.append(m)
	return out


## A ShaderMaterial of `shader` drawing one surface with its file material `src`: its colour (on top of
## vertex colours that came with the file; read() put it in the vertices otherwise), picture, roughness
## and metal with their picture, normal map, emission and alpha. A "pbr" pack's look on top (`pbr`).
static func own_material(src: BaseMaterial3D, file_colours: bool, shader: Shader, pbr := false, has_tan := false) -> ShaderMaterial:
	var m := ShaderMaterial.new()
	m.shader = shader
	m.set_shader_parameter("own", true)
	m.set_shader_parameter("exposure", 1.0)
	if src == null:
		return m
	# (Colour and alpha both in the vertices already when read() put them there.)
	m.set_shader_parameter("color", src.albedo_color if file_colours else Color.WHITE)
	if src.albedo_texture != null:
		m.set_shader_parameter("picture", src.albedo_texture)
		ModelTextures.set_nearest(m, "picture", src.albedo_texture)
		m.set_shader_parameter("use_picture", true)
	m.set_shader_parameter("pbr_roughness", src.roughness)
	m.set_shader_parameter("pbr_metallic", float(glass_info(src)[1]))
	# Godot's glTF reader puts the metallic-roughness picture in both slots (B metal, G roughness).
	var orm: Texture2D = src.metallic_texture if src.metallic_texture != null else src.roughness_texture
	if orm != null:
		m.set_shader_parameter("orm_picture", orm)
		ModelTextures.set_nearest(m, "orm", orm)
		m.set_shader_parameter("use_orm", true)
	if src.normal_enabled and src.normal_texture != null and src.normal_texture != src.albedo_texture:
		m.set_shader_parameter("normal_picture", src.normal_texture)
		m.set_shader_parameter("normal_scale", src.normal_scale)
		m.set_shader_parameter("use_normal", true)
		if has_tan and item_tangents:
			m.set_shader_parameter("use_tangent", true)
	if src.emission_enabled:
		m.set_shader_parameter("emission", src.emission)
		m.set_shader_parameter("emission_energy", src.emission_energy_multiplier)
		if src.emission_texture != null:
			m.set_shader_parameter("emission_picture", src.emission_texture)
			m.set_shader_parameter("use_emission_picture", true)
	match src.transparency:
		BaseMaterial3D.TRANSPARENCY_DISABLED:
			pass
		BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR:
			m.set_shader_parameter("alpha_mode", 1)
			m.set_shader_parameter("alpha_clip", src.alpha_scissor_threshold)
		_:
			m.set_shader_parameter("alpha_mode", 2)
	m.set_shader_parameter("pbr", pbr)
	return m


## An own-look item model (has_own) for one model on its own (the Model packs preview, the menu's
## inserter): a copy with its file's materials as Godot draws them, metal at the world's share
## (plain_material's "pbr" path); drawn with no material_override (plain_material gives null). The mesh
## itself for any other.
static func preview_mesh(mesh: Mesh) -> Mesh:
	if not has_own(mesh):
		return mesh
	var out := copy_mesh(mesh)
	out.remove_meta(DRESSED_META)
	out.remove_meta(DRESSED_LOD_META)
	out.remove_meta(SIMPLE_META)
	out.remove_meta(LOD1_META)
	out.remove_meta(LOD1_MAT_META)
	out.remove_meta(LOD2_META)
	out.remove_meta(LOD2_MAT_META)
	out.remove_meta(LOD_STATS_META)
	out.remove_meta(SHADOW_BOX_META)
	out.remove_meta(SHADOW_SILHOUETTE_META)
	out.remove_meta(BELT_MASKS_META)
	var surfaces: Array = mesh.get_meta(SURFACES_META)
	var share := Looks.pbr_metal_arg(Switches.args())
	for i in mini(out.get_surface_count(), surfaces.size()):
		var s: Array = surfaces[i]
		var src := s[0] as BaseMaterial3D
		if src == null:
			continue
		var own := src.duplicate() as BaseMaterial3D
		own.metallic = src.metallic * (share if share >= 0.0 else Looks.PBR_METAL)
		own.vertex_color_use_as_albedo = bool(s[1]) and src.vertex_color_use_as_albedo
		out.surface_set_material(i, own)
	return out


## An item model's picture (read() kept it), null for none.
static func picture(mesh: Mesh) -> Texture2D:
	return mesh.get_meta(PICTURE_META) as Texture2D if mesh != null and mesh.has_meta(PICTURE_META) else null


## A mesh whose surfaces all carry vertex colours (item.gdshader draws them): a surface without
## them takes its material's albedo colour.
static func _coloured(mesh: Mesh) -> Mesh:
	if mesh == null:
		return null
	var all_have := true
	for i in mesh.get_surface_count():
		if _peek(mesh, i)[Mesh.ARRAY_COLOR] == null:
			all_have = false
	if all_have:
		return mesh
	var out := ArrayMesh.new()
	for i in mesh.get_surface_count():
		var arrays := _peek(mesh, i).duplicate()  # (only the colour slot is set: a shallow copy)
		var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		if arrays[Mesh.ARRAY_COLOR] == null:
			var colour := Color.WHITE
			var mat := mesh.surface_get_material(i)
			if mat is BaseMaterial3D:
				colour = (mat as BaseMaterial3D).albedo_color
			var colours := PackedColorArray()
			colours.resize(verts.size())
			colours.fill(colour.srgb_to_linear())
			arrays[Mesh.ARRAY_COLOR] = colours
		_add(out, arrays)
		var mat := mesh.surface_get_material(i)
		if mat != null:
			out.surface_set_material(i, mat)
	return out


## Whether mesh_for(item) answers at once (its model and its variants' read, or it has none). With `later` a .glb
## or .gltf not read yet is read on a worker thread (GLTFDocument, as model_library.gd's Load reads buildings, not
## ResourceLoader's threaded loads, which deadlocked at start: see mesh_for) and this says no until it is in;
## the callers (item_cards.gd, belt_lanes.gd) draw the item meanwhile without its model and look again each frame.
## Zenith's own imported scenes (res://) are read on the job pool too (--item-scenes-later, off = here). 4-14 ms on the main thread each time a
## new item kind came into view on Zenith Test, 24-35 ms on a megabase (R&D run-spikes).
## `--item-models-later=off`: read here at once, as before.
static func ready(item: String) -> bool:
	if held_for_tests:
		return false
	if not later:
		mesh_for(item)
		return true
	if _packs_version != ModelPacks.version:
		_follow_packs()
	if not _orphans.is_empty():
		for i in range(_orphans.size() - 1, -1, -1):
			var orphan: Array = _orphans[i]
			if JobPool.is_done(int(orphan[0])):
				JobPool.finish(int(orphan[0]))
				_orphans.remove_at(i)  # (its mesh freed with `orphan` here, outside the pool's lock)
	if _all_ready.has(item):
		return true
	var all := true
	for v in maxi(variant_count(item), 1):
		if not _ready_key(item, v):
			all = false
	if all:
		_all_ready[item] = true
	return all


## --item-models-later=off: item models read on the main thread when first asked for (ready, mesh_for).
static var later := Switches.on("--item-models-later")
## Reads on Zenith's job threads (job_pool.gd, NEAR lane: the view waits for them), not WorkerThreadPool, whose
## tasks Godot's render thread picks up while it waits for commands (a read there held every draw till it
## returned); --job-pool=off: on WorkerThreadPool as before. key -> [job id, [mesh], path, is_pbr, on the native pool].
static var _jobs := {}
## Models read on a worker so far (for tests and probes).
static var reads_later := 0
## (tests) ready() says no while set: reads that haven't come yet.
static var held_for_tests := false
## Items whose model and variants are all in (ready()'s answer without asking the packs again); emptied with the cache.
static var _all_ready := {}
## Worker reads overtaken by a read on the main thread (mesh_for), on WorkerThreadPool (--job-pool=off): [task id,
## its result's holder], waited for once finished (_hold_off: the holder kept here so the mesh isn't freed inside the
## wait). The native pool's are cancelled instead (_drop_job).
static var _orphans: Array = []


## [task id, holder] of a job (_jobs' [task id, [mesh], path, is_pbr]) to wait for later. The worker's lambda holds the
## holder too: were it the last, waiting for the finished task would free the read mesh (and its resources) inside
## WorkerThreadPool's lock, where it can wait for the render thread or the resource cache while they wait for the
## pool: the test runs hung there (model_packs_test's wait_all, spikes_b_test's overtaken read). So the holder lives
## here until after the wait, and the mesh goes when it is dropped, on this thread, outside the lock.
static func _hold_off(job: Array) -> Array:
	return [int(job[0]), job[1]]


## An overtaken read let go (mesh_for). On the native pool it is cancelled: a queued one never runs, a running one
## is dropped by the pool's next drain once done (JobPool.pump, main thread; its lambda holds the holder, so the mesh
## goes there, never on a job thread or inside a wait). Till that drain the cancelled read keeps its mesh: the pump
## comes only from ModelLibrary.poll() (each game frame), else from JobPool.quit(). On WorkerThreadPool it waits in _orphans as before.
static func _drop_job(job: Array) -> void:
	if job.size() > 4 and bool(job[4]) and JobPool.native():
		JobPool.cancel(int(job[0]))
	else:
		_orphans.append(_hold_off(job))


static func _ready_key(item: String, v: int) -> bool:
	var key := item if v <= 0 else "%s#%d" % [item, v]
	if _cache.has(key):
		return true
	var path := ModelPacks.item_model_path(item, v) if item != "" else ""
	var is_pbr := ModelPacks.pbr(path) if path != "" else false
	var scene := path != "" and _main_only(path, is_pbr)
	if path == "" or (scene and (is_pbr or not scenes_later)):
		mesh_for(item, v)
		return true
	var job: Array = _jobs.get(key, [])
	if job.is_empty():
		var holder := [null]
		var owns := ModelPacks.owns(path)
		var fn := func() -> void: holder[0] = _read_gltf(path, is_pbr, owns)
		if scene:
			fn = func() -> void: holder[0] = _read_scene(path)
		var id := JobPool.submit(fn, JobPool.NEAR, "item model " + key)
		_jobs[key] = [id, holder, path, is_pbr, JobPool.native()]
		return false
	if not JobPool.is_done(int(job[0])):
		return false
	_finish_job(key)
	return _cache.has(key)


## Waits for every read still on a worker (quit: Godot crashes on its way out with a task still running,
## as main.gd's _exit_tree says of the packs' unpacking). Their results are dropped. A read's mesh calls
## wait for the main thread's rendering server to sync (a frame), so it is synced while waiting: a plain
## wait_for_task_completion here would never return.
static func wait_all() -> void:
	_lod_queue.clear()
	_lod_wanted.clear()
	for id: int in _lod_jobs.keys():
		var job: Array = _lod_jobs[id]
		var task := int(job[0])
		if JobPool.task_done(task, "lods") or JobPool.started(task) or not JobPool.cancel(task):
			JobPool.task_finish(task, "lods")
	_lod_jobs.clear()
	# Each with its result's holder (_hold_off), kept till every wait is done: dropped here, outside the pool's lock.
	var waits: Array = []
	for key: String in _jobs.keys():
		waits.append(_hold_off(_jobs[key]))
	waits.append_array(_orphans)
	_jobs.clear()
	_orphans.clear()
	var t0 := Time.get_ticks_msec()
	var native := JobPool.native()
	for w: Array in waits:
		var task := int(w[0])
		if native:
			# A finished read let go here (the usual case: never claimed). A queued one cancelled: it never runs
			# (JobPool.wait would run it here, on this thread). A running one (cancel marks it) waited for while it
			# runs, then let go. A serial the pool no longer knows (finished and freed between the two asks) is
			# not running: nothing to wait for. The holder in `w` keeps the mesh till waits.clear().
			if JobPool.is_done(task):
				JobPool.finish(task)
				continue
			if JobPool.cancel(task):
				continue
			while JobPool.running(task) and Time.get_ticks_msec() - t0 < 10000:
				RenderingServer.force_sync()
				OS.delay_msec(1)
			if JobPool.running(task):
				push_warning("[items] an item model's read still running at quit: not waited for")
			else:
				JobPool.release(task)
			continue
		while not JobPool.is_done(task) and Time.get_ticks_msec() - t0 < 10000:
			RenderingServer.force_sync()
			OS.delay_msec(1)
		if JobPool.is_done(task):
			JobPool.finish(task)
		else:
			push_warning("[items] an item model's read still running at quit: not waited for")
	waits.clear()


## The file the packs in use give for a key of the cache (`<item>`, `<item>#<variant>`).
static func _path_of(key: String) -> String:
	var at := key.rfind("#")
	return ModelPacks.item_model_path(key, 0) if at < 0 else ModelPacks.item_model_path(key.substr(0, at), int(key.substr(at + 1)))


## Whether `key`, whose file `path` can't be read, has another now: the next pack's, or none.
static func _other_path(key: String, path: String) -> bool:
	ModelPacks.leave_out(path)
	return _path_of(key) != path


## A worker's read is done: its mesh cached, unless the packs gave the item another file meanwhile (read again then,
## when next asked for) or it was read on the main thread meanwhile.
static func _finish_job(key: String) -> void:
	var job: Array = _jobs[key]
	_jobs.erase(key)
	JobPool.finish(int(job[0]))
	if _cache.has(key):
		return
	var path := _path_of(key)
	if path != str(job[2]) or (ModelPacks.pbr(path) if path != "" else false) != bool(job[3]):
		return
	if job[1][0] == null and _other_path(key, path):
		return  # read from there when next asked for
	_cache[key] = job[1][0]
	lod_ahead(job[1][0])
	_paths[key] = path
	_pbrs[key] = bool(job[3])
	reads_later += 1
	print_verbose("[items] %s read on a worker" % key)



static func _mesh_of(packed: PackedScene) -> Mesh:
	if packed == null:
		return null
	var mesh: Mesh = null
	var root := packed.instantiate()
	for node in root.find_children("*", "MeshInstance3D", true, false):
		mesh = (node as MeshInstance3D).mesh
		break
	root.free()
	return mesh


## One material for every item model: the vertex colours are the albedo (linear, as glTF
## stores them).
static func material() -> ShaderMaterial:
	if _material == null:
		_material = ShaderMaterial.new()
		_material.shader = Looks.shader_for(ItemShader)
		_material.set_shader_parameter("exposure", EXPOSURE)
	return _material


## The material an item model is drawn with: its own (one per model, kept with the mesh and shared
## by every instance of it) when it has a picture, drawn as the modeller made it (no exposure: the
## picture is a colour, not an icon lit already); else the one material every item shares.
static func material_for(mesh: Mesh) -> ShaderMaterial:
	var tex := picture(mesh)
	if tex == null:
		return material()
	if mesh.has_meta(MATERIAL_META):
		return mesh.get_meta(MATERIAL_META) as ShaderMaterial
	var m := ShaderMaterial.new()
	m.shader = Looks.shader_for(ItemShader)
	m.set_shader_parameter("exposure", 1.0)
	m.set_shader_parameter("picture", tex)
	m.set_shader_parameter("use_picture", true)
	ModelTextures.set_nearest(m, "picture", tex)
	set_pbr(m, mesh)
	mesh.set_meta(MATERIAL_META, m)
	return m


## The file's material of a "pbr" pack's pictured item (PBR_META), null for any other.
static func pbr_material(mesh: Mesh) -> BaseMaterial3D:
	return mesh.get_meta(PBR_META) as BaseMaterial3D if mesh != null and mesh.has_meta(PBR_META) else null


## A "pbr" pack's pictured item drawn by item_pbr.gdshaderinc (item.gdshader, belt_lane_model.gdshader):
## its file's roughness, metal and normal pictures and factors. Nothing for any other item.
static func set_pbr(m: ShaderMaterial, mesh: Mesh) -> void:
	var src := pbr_material(mesh)
	if src == null:
		return
	m.set_shader_parameter("pbr", true)
	m.set_shader_parameter("pbr_roughness", src.roughness)
	m.set_shader_parameter("pbr_metallic", src.metallic)
	# Godot's glTF reader puts the metallic-roughness picture in both slots (B metal, G roughness).
	var orm: Texture2D = src.metallic_texture if src.metallic_texture != null else src.roughness_texture
	if orm != null:
		m.set_shader_parameter("orm_picture", orm)
		ModelTextures.set_nearest(m, "orm", orm)
		m.set_shader_parameter("use_orm", true)
	if src.normal_enabled and src.normal_texture != null:
		m.set_shader_parameter("normal_picture", src.normal_texture)
		m.set_shader_parameter("normal_scale", src.normal_scale)
		m.set_shader_parameter("use_normal", true)
		if has_tangents(mesh):
			m.set_shader_parameter("use_tangent", true)


## A StandardMaterial3D drawing an item model as the world does, for one model on its own (the
## Model packs preview, the menu's inserter): its vertex colours, and its picture when it has one.
static func plain_material(mesh: Mesh) -> StandardMaterial3D:
	if has_own(mesh):
		return null  # preview_mesh's surfaces carry their own
	var src := pbr_material(mesh) if Looks.pack_shading() else null
	if src is StandardMaterial3D:
		# A "pbr" pack's item: its file's own material, as Godot draws it, its metal at the share the world
		# draws it at (looks.gd PBR_METAL, --pbr-metal), reflecting the preview's own sky. Its colour is that
		# material's (no vertex colours on top).
		var own := (src as StandardMaterial3D).duplicate() as StandardMaterial3D
		var share := Looks.pbr_metal_arg(Switches.args())
		own.metallic = src.metallic * (share if share >= 0.0 else Looks.PBR_METAL)
		own.vertex_color_use_as_albedo = false
		return own
	var m := StandardMaterial3D.new()
	m.vertex_color_use_as_albedo = true
	var tex := picture(mesh)
	if tex != null:
		m.albedo_texture = tex
		if tex.has_meta(ModelTextures.NEAREST_META):
			m.texture_filter = BaseMaterial3D.TEXTURE_FILTER_NEAREST_WITH_MIPMAPS
	else:
		m.albedo_color = Color(EXPOSURE, EXPOSURE, EXPOSURE)
	m.roughness = 0.8
	return m


## A plain block for an item with neither a model nor an icon.
static func block_material(color: Color) -> ShaderMaterial:
	var m := ShaderMaterial.new()
	m.shader = Looks.shader_for(ItemShader)
	m.set_shader_parameter("color", color)
	return m
