extends RefCounted
## A mesh's arrays and a texture's picture from the CPU copies the loaders keep, without asking the
## RenderingServer: `Mesh.surface_get_arrays` and `Texture2D.get_image` read them back from the renderer,
## and with "Render on a separate thread" every such read makes the main thread wait for the render thread's
## whole frame (10-15 ms, perf-rd-render). Falls back to the renderer's copy when no CPU copy was kept.
## `--render-reads=old`: always read from the renderer, as before.

const Switches := preload("res://scripts/switches.gd")
const ModelLods := preload("res://scripts/world/model_lods.gd")
## Meta on an ArrayMesh with its surfaces' arrays (ModelLods.ARRAYS_META, item_models.gd's too).
const ARRAYS_META := &"f3d_arrays"
## Meta on a texture with its picture (ItemIcons.CPU_IMAGE_META, item_models.gd's IMAGE_META).
const IMAGE_META := &"f3d_cpu_image"
## Meta on a PrimitiveMesh with its one surface's arrays (primitive_arrays; its own key, not ARRAYS_META).
const PRIM_ARRAYS_META := &"f3d_prim_arrays"
## Meta on a PrimitiveMesh whose `changed` drops its kept arrays (primitive_arrays).
const WATCH_META := &"f3d_arrays_watch"

static var old := Switches.has("--render-reads=old")
## How often each fell back to the renderer (tests; counted only when not `old`). `uniforms`: a shader's
## uniform list asked of the renderer by copy_material (once per shader).
static var fallbacks := {"arrays": 0, "image": 0, "uniforms": 0}


## A copy of a ShaderMaterial that renders the same as `duplicate()`'s (shader, render priority, next pass,
## every set uniform, metadata) without its renderer reads: duplicate() asks the RenderingServer for the
## shader's parameter list and each unset uniform's default (a terrain chunk's sheet material 3 reads, the
## cliff wall's 87), each a wait for the render thread when it runs on its own. ModelLods.copy_material asks
## for the names once per shader. One difference: on D3D12/Vulkan duplicate() writes each unset uniform's
## default onto the copy (material.cpp's property list), this leaves them unset, so the shader's own default
## draws, the same value (headless runs the dummy renderer, which has no defaults, so both leave them unset).
## `--render-reads=old`: duplicate() as before.
static func copy_material(source: ShaderMaterial) -> ShaderMaterial:
	if old:
		return source.duplicate() as ShaderMaterial
	if source.shader != null and not ModelLods._uniforms.has(source.shader):
		fallbacks["uniforms"] = int(fallbacks["uniforms"]) + 1
	var out := ModelLods.copy_material(source)
	out.resource_local_to_scene = source.resource_local_to_scene
	# The rest of the metadata. Arrays and dictionaries are copied one level deep, so the copy is more
	# independent than duplicate()'s (a shallow duplicate() in 4.7 shares them with the source).
	for key: StringName in source.get_meta_list():
		if not out.has_meta(key):
			var value: Variant = source.get_meta(key)
			if value is Array:
				value = (value as Array).duplicate()
			elif value is Dictionary:
				value = (value as Dictionary).duplicate()
			out.set_meta(key, value)
	return out


## A PrimitiveMesh's arrays (PlaneMesh, BoxMesh...): `get_mesh_arrays()` reads them back from the renderer, so
## they are kept on the mesh the first time (PRIM_ARRAYS_META, dropped when the mesh changes) and read from
## there after. Read-only (shared). `--render-reads=old`: read each time, as before.
static func primitive_arrays(mesh: PrimitiveMesh) -> Array:
	if old:
		return mesh.get_mesh_arrays()
	# The watch holds the mesh's own id: a duplicate() carries the metadata but not the connection.
	var watched := int(mesh.get_meta(WATCH_META, 0)) == mesh.get_instance_id()
	if watched and mesh.has_meta(PRIM_ARRAYS_META):
		var kept: Variant = mesh.get_meta(PRIM_ARRAYS_META)
		if kept is Array and (kept as Array).size() == 1 and (kept as Array)[0] is Array:
			return (kept as Array)[0]
	fallbacks["arrays"] = int(fallbacks["arrays"]) + 1
	var arrays := mesh.get_mesh_arrays()
	if not watched:
		mesh.set_meta(WATCH_META, mesh.get_instance_id())
		mesh.changed.connect(_drop_kept.bind(mesh.get_instance_id()))
	mesh.set_meta(PRIM_ARRAYS_META, [arrays])
	return arrays


## A kept PrimitiveMesh copy goes when its mesh changes (size, segments...).
static func _drop_kept(id: int) -> void:
	var mesh := instance_from_id(id) as Resource
	if mesh != null and mesh.has_meta(PRIM_ARRAYS_META):
		mesh.remove_meta(PRIM_ARRAYS_META)


## Surface `i`'s arrays, read-only: shared with the mesh's CPU copy (duplicate what you change, the
## packed arrays inside too).
static func arrays(mesh: Mesh, i: int) -> Array:
	if not old and mesh.has_meta(ARRAYS_META):
		var kept: Variant = mesh.get_meta(ARRAYS_META)
		if kept is Array and i < (kept as Array).size() and (kept as Array)[i] is Array:
			return (kept as Array)[i]
	if not old:
		fallbacks["arrays"] = int(fallbacks["arrays"]) + 1
	return mesh.surface_get_arrays(i)


## Surface `i`'s vertex positions (read-only, shared like arrays()).
static func vertices(mesh: Mesh, i: int) -> PackedVector3Array:
	var a := arrays(mesh, i)
	return a[Mesh.ARRAY_VERTEX] if a.size() > Mesh.ARRAY_VERTEX and a[Mesh.ARRAY_VERTEX] is PackedVector3Array else PackedVector3Array()


## Surface `i`'s triangle count. An ArrayMesh knows its index and vertex counts on the scene side (no
## renderer read); other meshes read their arrays.
static func triangles(mesh: Mesh, i: int) -> int:
	if not old and mesh is ArrayMesh:
		var am := mesh as ArrayMesh
		if am.surface_get_primitive_type(i) == Mesh.PRIMITIVE_TRIANGLES:
			var n := am.surface_get_array_index_len(i)
			return (n if n > 0 else am.surface_get_array_len(i)) / 3
	var a := arrays(mesh, i)
	var idx: Variant = a[Mesh.ARRAY_INDEX]
	if idx is PackedInt32Array and not (idx as PackedInt32Array).is_empty():
		return (idx as PackedInt32Array).size() / 3
	if a[Mesh.ARRAY_VERTEX] is PackedVector3Array:
		return (a[Mesh.ARRAY_VERTEX] as PackedVector3Array).size() / 3
	return 0


## A texture's picture: its kept CPU copy (shared: duplicate before changing it), else the renderer's.
static func image(tex: Texture2D) -> Image:
	if tex == null:
		return null
	if not old and tex.has_meta(IMAGE_META):
		var kept: Variant = tex.get_meta(IMAGE_META)
		if kept is Image:
			return kept
	if not old:
		fallbacks["image"] = int(fallbacks["image"]) + 1
	return tex.get_image()
