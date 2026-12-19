extends RefCounted
## Early-Z for opaque materials (--opaque-early-z, perf audit P1). A shader that can `discard` loses the
## depth pre-pass, early-Z and the shadow fast paths for every surface it draws, and factorio_material's
## shaders (and the far chunks' merged mesh) carried the cross-fade's screen door and the silo door's hole
## in all of them. So the shader every material is made with is a variant without them
## (`#define F3D_NO_DISCARD`, put in front of the first #include as looks.gd does for the timed and light
## variants), and a material wears the original, whole shader only while something it draws fades:
##
##   begin(node)  a node starts a cross-fade (f3d_lod_fade != 1): only THAT instance draws with the whole shader,
##                through a per-instance override (a cached whole twin of each of its opaque materials: the node's
##                material_override, a mesh instance's surface override, or the renderer's per-instance surface
##                override for a MultiMesh). The shared material is never changed, so nothing is rebuilt for the
##                other users and the rest of the world keeps early-Z.
##   end(node)    the fade is over: the override is cleared (only if it is still our twin).
##   pin(material) the silo door's hole (anim_clip_center) is kept for good: its own material is the whole one.
##
## The look doesn't change: the whole shader with f3d_lod_fade 1 discards nothing, and a fade's pixels are
## the same Bayer screen door. `--opaque-early-z=off`: every material has the whole shader, as before.
## Pipelines: the whole shader's are the ones that were always made (boot warm-up, pipeline_warm);
## the opaque variants are the new ones (shader_warmup.gd makes them with the others, VARIANT_PATHS).

const Switches := preload("res://scripts/switches.gd")
const JobPool := preload("res://scripts/world/job_pool.gd")

const DEFINE := "#define F3D_NO_DISCARD\n"
## The shaders that have an opaque variant. The first four fade (models', far chunks'); movers' and robots'
## never do, so their materials have the variant for good.
const VARIANT_PATHS: Array[String] = [
	"res://shaders/factorio_material.gdshader",
	"res://shaders/factorio_material_ore.gdshader",
	"res://shaders/far_merged.gdshader",
	"res://shaders/far_tree_crown.gdshader",
	"res://shaders/factorio_material_mover.gdshader",
	"res://shaders/factorio_material_robot.gdshader",
]

static var _on_checked := false
static var _on := true
static var _opaque := {}  # whole Shader -> its opaque variant
static var _whole := {}  # a variant (or another shader holding the define) -> the shader without it
static var _checked := {}  # Shader -> true when its code holds the define (looked up once: the code is 100 KB)
## Model jobs on worker threads ask for variants too: the caches are behind this (Godot's Mutex is recursive).
static var _mu := Mutex.new()
static var _twins := {}  # an opaque ShaderMaterial's instance id -> [WeakRef(it), its whole twin] (main thread only)
static var _twin_ids := {}  # instance id of a twin -> WeakRef(twin)
static var _names := {}  # Shader -> its uniform names
static var _kind := {}  # a Looks variant of an opaque shader -> [its parent shader, &"env" or &"timed"]
const FADE_META := &"f3d_ofade"
## For tests and probes.
static var begins := 0
## Twin meshes (a multi-surface MultiMesh can't take a per-instance surface override in 4.7.2): a copy of the mesh
## built from its kept CPU arrays (never read back from the renderer) on a job thread, asked for by the first fade of
## that mesh (that fade falls back to the opaque shader, counted) and used by every later one. During a fade the
## MultiMesh's renderer-side mesh is the twin (RenderingServer.multimesh_set_mesh: the MultiMesh object, its buffer,
## count and custom AABB are not touched), put back by end().
const ARRAYS_META := &"f3d_arrays"
const CUSTOM_FORMATS := 0xFFF << Mesh.ARRAY_FORMAT_CUSTOM_BASE
## Keyed by the source mesh's instance id; each entry holds a WeakRef of the source, so a freed mesh's twin is dropped
## by prune(). _mesh_twin is in least-recently-used order (a use moves it last); the byte cap evicts from the front.
static var _mesh_twin := {}  # id -> [WeakRef(source), twin ArrayMesh, bytes]
static var _mesh_job := {}  # id -> [job id, result Array, WeakRef(source)]
static var _mesh_none := {}  # id -> WeakRef(source): no kept arrays (or one surface), no twin
static var _in_use := {}  # twin ArrayMesh instance id -> fades using it (never evicted meanwhile)
static var _calls := 0
## Total twin bytes kept (--opaque-fade-twin-mb, default 48): the least recently used go first. The twins have no
## surface LODs and use the source's computed bounds, for the 0.4 s of a fade.
static var cap_bytes := int(Switches.value("--opaque-fade-twin-mb", "48")) * 1048576
static var evicted := 0
static var twins_built := 0
static var twin_surfaces := 0
static var twin_bytes := 0  # live (built minus evicted)
static var fade_twin_hits := 0
static var fade_fallbacks := 0  # a fade of a multi-surface MultiMesh with no twin ready: drawn with the opaque shader
static var ends := 0


## Whether the opaque variants are used (--opaque-early-z, on by default).
static func enabled() -> bool:
	if not _on_checked:
		_on_checked = true
		_on = Switches.on("--opaque-early-z", true)
	return _on


## Tests: the switch's state without a restart (caches kept: variants are per shader).
static func set_enabled(on: bool) -> void:
	_on_checked = true
	_on = on


## True when `base` can safely use the discard-free `#define F3D_NO_DISCARD` variant.
static func supports(base: Shader) -> bool:
	if base == null:
		return false
	if base.resource_path != "":
		return VARIANT_PATHS.has(base.resource_path)
	var code := base.code
	return not code.contains("#define BLEND_ALPHA") and not code.contains("#define ALPHA_CLIP") and not code.contains("#define LEAF_CUT")


## `base`'s variant without the cross-fade's and the clip's discard; `base` itself with the switch off,
## for a shader that has none to leave out or one that is the variant already.
static func opaque(base: Shader) -> Shader:
	if base == null or not enabled() or not supports(base):
		return base
	_looks_first()
	_mu.lock()
	var out: Shader = base
	if not has_define(base):
		if _opaque.has(base):
			out = _opaque[base]
		else:
			var s := Shader.new()
			var idx := base.code.find("#include ")
			s.code = (base.code.substr(0, idx) + DEFINE + base.code.substr(idx)) if idx >= 0 else (DEFINE + base.code)
			_opaque[base] = s
			_whole[s] = base
			_checked[s] = true
			out = s
	_mu.unlock()
	return out


## Every variant made now, with its uniform list asked for (so the render thread has the shader before a
## material of it is used): looks.gd's worker job after the join does it, off the main thread.
static func make_all() -> void:
	if not enabled():
		return
	for path in VARIANT_PATHS:
		var sh := load(path) as Shader
		if sh == null:
			continue
		var o := opaque(sh)
		if o != sh:
			o.get_shader_uniform_list()


## looks.gd's `--static-mv=old` rewrites the model shaders in place: it has to be done before any variant is
## made from their code (also the boot warm-up's). Looks is loaded here, not preloaded (it preloads this file).
static var _looks_done := false
static var _looks: GDScript


static func _looks_script() -> GDScript:
	if _looks == null:
		_looks = load("res://scripts/world/looks.gd")
	return _looks


static func _looks_first() -> void:
	if _looks_done:
		return
	_looks_done = true
	var l := _looks_script()
	if l != null:
		l.call(&"_static_mv_old_once")


## looks.gd tells which shader a light-environment (`env`) or timed variant was made from, so whole() can
## ask Looks for the whole shader's own variant (the one that always existed) instead of compiling a new one.
static func note_variant(variant: Shader, parent: Shader, kind: StringName) -> void:
	if variant == null or parent == null or variant == parent or not has_define(parent):
		return
	_mu.lock()
	_kind[variant] = [parent, kind]
	_mu.unlock()


## The shader whole (with the discard): `s` without the define. A pair made here is looked up; a Looks variant of
## an opaque shader is the whole parent's Looks variant (looks.gd's own caches: no new compile); anything
## else is rebuilt from the code. `s` itself when it holds no define.
static func whole(s: Shader) -> Shader:
	if s == null or not has_define(s):
		return s
	_mu.lock()
	var out: Shader = _whole.get(s)
	var kind: Variant = _kind.get(s)
	_mu.unlock()
	if out != null:
		return out
	if kind != null:
		var parent_whole := whole((kind as Array)[0] as Shader)
		var l := _looks_script()
		if l != null and parent_whole != null:
			out = l.call(&"shader_for" if (kind as Array)[1] == &"env" else &"timed_shader", parent_whole) as Shader
	if out == null:
		out = Shader.new()
		out.code = s.code.replace(DEFINE, "")
	_mu.lock()
	_whole[s] = out
	if not _opaque.has(out):
		_opaque[out] = s
	_checked[out] = false
	_mu.unlock()
	return out


## `s` as the shader it was made from (for the places that tell a model's materials by their shader: the opaque
## variant of FactorioShader is FactorioShader again).
static func base_of(s: Shader) -> Shader:
	var cur: Shader = s
	_mu.lock()
	while cur != null and _whole.has(cur):
		cur = _whole[cur]
	_mu.unlock()
	return cur


static func has_define(s: Shader) -> bool:
	if s == null:
		return false
	_mu.lock()
	var has: bool
	if _checked.has(s):
		has = _checked[s]
	else:
		has = s.code.contains(DEFINE)
		_checked[s] = has
	_mu.unlock()
	return has


## The whole twin of an opaque material: the same parameters (copied again on every call, so the base's
## changes since reach it), the whole shader. null for a material that isn't an opaque variant's (alpha, clip,
## leaf, a pinned or whole one, none).
static func twin(m: Material) -> ShaderMaterial:
	var base := m as ShaderMaterial
	if base == null or base.shader == null or not has_define(base.shader):
		return null
	var id := base.get_instance_id()
	var entry: Variant = _twins.get(id)
	var t: ShaderMaterial = (entry as Array)[1] if entry != null else null
	var sh := whole(base.shader)
	if t == null:
		t = ShaderMaterial.new()
		_twins[id] = [weakref(base), t]
		_twin_ids[t.get_instance_id()] = weakref(t)
	if t.shader != sh:
		t.shader = sh
	t.render_priority = base.render_priority
	t.next_pass = base.next_pass
	if not _names.has(base.shader):
		var names := PackedStringArray()
		for u: Dictionary in base.shader.get_shader_uniform_list():
			names.append(str(u["name"]))
		_names[base.shader] = names
	for n: String in _names[base.shader]:
		t.set_shader_parameter(n, base.get_shader_parameter(n))
	return t


static func is_twin(m: Material) -> bool:
	return m != null and _twin_ids.has(m.get_instance_id())


## A node begins a cross-fade: it alone draws with the whole shader until end(node). Shared materials stay as
## they are. A second begin (a fade joining another) does nothing.
static func begin(node: Node, swap := Callable()) -> void:
	var gi := node as GeometryInstance3D
	if gi == null or not enabled() or gi.has_meta(FADE_META):
		return
	var done: Array = []  # [surface or -1, what was there before]
	var mo := gi.material_override
	if mo != null:
		var t := twin(mo)
		if t != null:
			gi.material_override = t
			done.append([-1, mo])
	else:
		var mesh: Mesh = null
		if node is MultiMeshInstance3D:
			var mm := (node as MultiMeshInstance3D).multimesh
			if mm != null:
				mesh = mm.mesh
		elif node is MeshInstance3D:
			mesh = (node as MeshInstance3D).mesh
		if mesh != null:
			var count := mesh.get_surface_count()
			for i in count:
				if node is MeshInstance3D:
					var own := (node as MeshInstance3D).get_surface_override_material(i)
					var t := twin(own if own != null else mesh.surface_get_material(i))
					if t != null:
						(node as MeshInstance3D).set_surface_override_material(i, t)
						done.append([i, own])
				else:
					var t := twin(mesh.surface_get_material(i))
					if t == null:
						continue
					if count == 1:
						gi.material_override = t
						done.append([-1, null])
					else:
						var tw := _twin_mesh_ready(mesh, count)
						# swap(node, twin mesh) -> bool: the owner of the buffers does the swap with no readback
						# (chunk_view.twin_swap); false when it has no CPU copy of the instances: the opaque fallback.
						if tw == null or not swap.is_valid() or not bool(swap.call(node, tw)):
							fade_fallbacks += 1
							break
						for k in count:
							var src := mesh.surface_get_material(k)
							var tk := t if k == i else twin(src)
							tw.surface_set_material(k, tk if tk != null else src)
						_in_use[tw.get_instance_id()] = int(_in_use.get(tw.get_instance_id(), 0)) + 1
						fade_twin_hits += 1
						done.append([-2, swap, tw])
						break
	if done.is_empty():
		return
	gi.set_meta(FADE_META, done)
	begins += 1


## The fade is over: what begin() put on the node is taken off again, if it is still ours (a material another
## system set meanwhile stays).
static func end(node: Node, restore := true) -> void:
	var gi := node as GeometryInstance3D
	if gi == null or not gi.has_meta(FADE_META):
		return
	var done: Array = gi.get_meta(FADE_META)
	gi.remove_meta(FADE_META)
	for rec: Array in done:
		var i := int(rec[0])
		if i == -2:
			var tid := (rec[2] as Mesh).get_instance_id()
			_in_use[tid] = maxi(int(_in_use.get(tid, 1)) - 1, 0)
			# (restore false: a node about to be freed, the level fade's copy)
			if restore and (rec[1] as Callable).is_valid():
				(rec[1] as Callable).call(node, null)
		elif i < 0:
			if is_twin(gi.material_override):
				gi.material_override = rec[1] as Material
		elif node is MeshInstance3D:
			if i < (node as MeshInstance3D).get_surface_override_material_count() and is_twin((node as MeshInstance3D).get_surface_override_material(i)):
				(node as MeshInstance3D).set_surface_override_material(i, rec[1] as Material)
	ends += 1


## Whether a node is fading with the whole shader now (tests, probes).
static func fading(node: Node) -> bool:
	return node != null and node.has_meta(FADE_META)


## A material that always needs the whole shader (the silo door's hole): swapped now, never put back. It is the
## part's own material, not a shared one.
static func pin(m: ShaderMaterial) -> void:
	if m == null or m.shader == null:
		return
	if has_define(m.shader):
		m.shader = whole(m.shader)


## `mesh`'s twin when it is built (and then the most recently used); otherwise starts its job once and returns
## null. Main thread.
static func _twin_mesh_ready(mesh: Mesh, surfaces: int) -> Mesh:
	var id := mesh.get_instance_id()
	var ready: Variant = _mesh_twin.get(id)
	if ready != null:
		_mesh_twin.erase(id)
		_mesh_twin[id] = ready  # (last: the byte cap evicts from the front)
		return (ready as Array)[1] as Mesh
	if _mesh_none.has(id):
		return null
	var pend: Variant = _mesh_job.get(id)
	if pend != null:
		if not JobPool.is_done(int((pend as Array)[0])):
			return null
		JobPool.finish(int((pend as Array)[0]))
		_mesh_job.erase(id)
		var res: Array = (pend as Array)[1]
		if res.size() < 2:
			_mesh_none[id] = weakref(mesh)
			return null
		_mesh_twin[id] = [weakref(mesh), res[0], int(res[1])]
		twins_built += 1
		twin_surfaces += surfaces
		twin_bytes += int(res[1])
		_evict(id)
		return res[0] as Mesh
	var kept: Variant = mesh.get_meta(ARRAYS_META) if mesh.has_meta(ARRAYS_META) else null
	if not (mesh is ArrayMesh) or kept == null or (kept as Array).size() != surfaces:
		_mesh_none[id] = weakref(mesh)
		return null
	var fmts := PackedInt32Array()
	for i in surfaces:
		fmts.append(mesh.surface_get_format(i) & CUSTOM_FORMATS)
	var out: Array = []
	var job := JobPool.submit(_build_twin.bind(kept as Array, fmts, mesh.get_aabb(), mesh.resource_name, out), JobPool.FAR, "fade twin mesh")
	_mesh_job[id] = [job, out, weakref(mesh)]
	return null


## Over the byte cap: the least recently used twins (not the one just made, none in use by a fade) are dropped.
static func _evict(keep_id: int) -> void:
	if twin_bytes <= cap_bytes:
		return
	for id: int in _mesh_twin.keys():
		if twin_bytes <= cap_bytes:
			break
		var entry: Array = _mesh_twin[id]
		if id == keep_id or int(_in_use.get((entry[1] as Mesh).get_instance_id(), 0)) > 0:
			continue
		twin_bytes -= int(entry[2])
		_in_use.erase((entry[1] as Mesh).get_instance_id())
		_mesh_twin.erase(id)
		evicted += 1


## Entries whose source mesh or material is gone are dropped (every few hundred placements).
static func prune() -> void:
	for id: int in _mesh_twin.keys():
		var entry: Array = _mesh_twin[id]
		if (entry[0] as WeakRef).get_ref() == null and int(_in_use.get((entry[1] as Mesh).get_instance_id(), 0)) == 0:
			twin_bytes -= int(entry[2])
			_in_use.erase((entry[1] as Mesh).get_instance_id())
			_mesh_twin.erase(id)
	for id: int in _mesh_none.keys():
		if (_mesh_none[id] as WeakRef).get_ref() == null:
			_mesh_none.erase(id)
	for id: int in _twins.keys():
		var entry: Array = _twins[id]
		if (entry[0] as WeakRef).get_ref() == null:
			_twin_ids.erase((entry[1] as ShaderMaterial).get_instance_id())
			_twins.erase(id)


## On a job thread: the twin's surfaces from the kept arrays (materials are put on by the main thread).
static func _build_twin(kept: Array, fmts: PackedInt32Array, aabb: AABB, mesh_name: String, out: Array) -> void:
	var m := ArrayMesh.new()
	var bytes := 0
	for i in kept.size():
		var arrays: Array = kept[i]
		m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays, [], {}, fmts[i])
		for a: Variant in arrays:
			if a is PackedVector3Array:
				bytes += (a as PackedVector3Array).size() * 12
			elif a is PackedVector2Array:
				bytes += (a as PackedVector2Array).size() * 8
			elif a is PackedColorArray:
				bytes += (a as PackedColorArray).size() * 16
			elif a is PackedFloat32Array:
				bytes += (a as PackedFloat32Array).size() * 4
			elif a is PackedInt32Array:
				bytes += (a as PackedInt32Array).size() * 4
			elif a is PackedByteArray:
				bytes += (a as PackedByteArray).size()
	m.custom_aabb = aabb
	m.resource_name = mesh_name
	out.append(m)
	out.append(bytes)


## A level-0 mesh is first placed in a chunk: if it has several surfaces with an opaque material, its twin is
## started now (a job), so its first fade finds it ready. LOD levels are not (memory: their twin is made by their
## first fade, which falls back). Cheap when already known (a few lookups).
static func want_mesh(mesh: Mesh) -> void:
	if mesh == null or not enabled():
		return
	var id := mesh.get_instance_id()
	if _mesh_twin.has(id) or _mesh_none.has(id) or _mesh_job.has(id):
		return
	_calls += 1
	if _calls % 512 == 0:
		prune()
	var n := mesh.get_surface_count()
	if n < 2:
		_mesh_none[id] = weakref(mesh)  # (one surface: material_override, no twin needed)
		return
	var any := false
	for i in n:
		var m := mesh.surface_get_material(i) as ShaderMaterial
		if m != null and m.shader != null and has_define(m.shader):
			any = true
			break
	if any:
		_twin_mesh_ready(mesh, n)


## Test helpers.
static func has_twin(mesh: Mesh) -> bool:
	return _mesh_twin.has(mesh.get_instance_id())


static func has_job(mesh: Mesh) -> bool:
	return _mesh_job.has(mesh.get_instance_id())


static func has_none(mesh: Mesh) -> bool:
	return _mesh_none.has(mesh.get_instance_id())


static func twin_of(mesh: Mesh) -> Mesh:
	var e: Variant = _mesh_twin.get(mesh.get_instance_id())
	return (e as Array)[1] as Mesh if e != null else null


## For the stutter probe's census: twins and how often a fade found none.
static func stats() -> Dictionary:
	return {"of_twins": twins_built, "of_twin_bytes": twin_bytes, "of_fallbacks": fade_fallbacks, "of_hits": fade_twin_hits, "of_evicted": evicted}
