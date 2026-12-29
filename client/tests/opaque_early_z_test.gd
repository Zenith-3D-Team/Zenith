extends SceneTree
## Perf audit P1 + P5, headless (no shader is compiled here, so this is what can be checked without a GPU):
## 1. P1 --opaque-early-z: the shaders' discard-free variant (`#define F3D_NO_DISCARD`) is what the material
##    picker gives a solid model; cut-out, see-through, leaf, movers' and robots' pick what they must; the
##    switch off is the old single shader; a node that starts a fade gets a per-instance override (a whole twin of
##    each opaque material, parameters kept) and loses it when the fade ends, the shared material never changes;
##    the silo door's hole is pinned whole.
## 2. The shader sources: every fade/clip discard is inside `#ifndef F3D_NO_DISCARD`.
## 3. P5 --material-alu-opt, --ground-hw-filter: their globals exist; the noise sits behind `noise_needed`; the hardware
##    filter is for one- and two-channel float fields only.
##
##   godot --headless --audio-driver Dummy --path client -s res://tests/opaque_early_z_test.gd

const TestEnv := preload("res://tests/test_env.gd")
const OpaqueFade := preload("res://scripts/world/opaque_fade.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const ShaderWarmup := preload("res://scripts/world/shader_warmup.gd")
const FarChunks := preload("res://scripts/world/far_chunks.gd")
const GroundHeight := preload("res://scripts/world/ground_height.gd")
const Switches := preload("res://scripts/switches.gd")
const Looks := preload("res://scripts/world/looks.gd")

const SOLID := "res://shaders/factorio_material.gdshader"
const MOVER := "res://shaders/factorio_material_mover.gdshader"
const ROBOT := "res://shaders/factorio_material_robot.gdshader"

var passes := 0
var fails := 0


func check(ok: bool, what: String) -> void:
	if ok:
		passes += 1
	else:
		fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	OpaqueFade.set_enabled(true)
	_sources()
	_variants()
	_picker()
	await _fade_overrides()
	_whole_reuses_looks()
	_far_and_warm()
	_alu_and_ground()
	await process_frame
	print("opaque_early_z_test: %d passed, %d failed (%s)" % [passes, fails, "PASS" if fails == 0 else "FAIL"])
	TestEnv.clean()
	quit(1 if fails > 0 else 0)


## The index of each `discard;` and whether an `#ifndef F3D_NO_DISCARD` is open there.
static func _discards_guarded(code: String, first_only := false) -> Array:
	var out := []
	var open := false
	var depth := 0
	var guard_depth := -1
	for line in code.split("\n"):
		var t := line.strip_edges()
		if t.begins_with("#if"):
			depth += 1
			if t.begins_with("#ifndef F3D_NO_DISCARD"):
				guard_depth = depth
				open = true
		elif t.begins_with("#endif"):
			if depth == guard_depth:
				open = false
				guard_depth = -1
			depth -= 1
		elif t == "discard;":
			out.append(open)
			if first_only:
				break
	return out


func _sources() -> void:
	var inc := FileAccess.get_file_as_string("res://shaders/factorio_material.gdshaderinc")
	var d := _discards_guarded(inc)
	# The fade's and the clip's discards are the first two in fragment() (the leaf and clip helpers come before
	# them in the file, so find them by their text).
	var at_fade := inc.find("if (f3d_lod_fade != 1.0 && !IN_SHADOW_PASS)")
	var at_guard := inc.rfind("#ifndef F3D_NO_DISCARD", at_fade)
	var at_end := inc.find("#endif", at_fade)
	var at_clip := inc.find("anim_clip_center.z > 0.0", maxi(at_fade, 0))  # after the fade: the door's easing in vertex() asks the same
	check(at_fade > 0 and at_guard > 0 and at_guard < at_fade and at_clip > at_fade and at_end > at_clip,
		"the cross-fade's and the silo hole's discards are inside #ifndef F3D_NO_DISCARD (factorio_material.gdshaderinc)")
	check(d.size() >= 6, "factorio_material.gdshaderinc still has its leaf, clip and ragdoll discards (%d)" % d.size())
	for path in ["res://shaders/far_merged.gdshader", "res://shaders/far_tree_crown.gdshader"]:
		var g := _discards_guarded(FileAccess.get_file_as_string(path))
		check(g.size() == 1 and g[0] == true, "%s: its one discard (the fade's) is inside #ifndef F3D_NO_DISCARD" % path.get_file())
	# What the variant leaves out is only those: the other materials' shaders (clip, leaf, ragdoll) never get the define.
	for path in ["res://shaders/factorio_material_clip.gdshader", "res://shaders/factorio_material_leaf.gdshader",
			"res://shaders/factorio_material_ragdoll.gdshader", "res://shaders/factorio_material_alpha.gdshader"]:
		check(not OpaqueFade.VARIANT_PATHS.has(path), "%s has no opaque variant" % path.get_file())


func _variants() -> void:
	var base := load(SOLID) as Shader
	var op := OpaqueFade.opaque(base)
	check(op != base and OpaqueFade.has_define(op) and not OpaqueFade.has_define(base), "the solid shader's variant holds the define, the original doesn't")
	check(op.code.find("#define F3D_NO_DISCARD") >= 0 and op.code.find("#define F3D_NO_DISCARD") < op.code.find("#include "),
		"the define comes before the include")
	check(OpaqueFade.opaque(base) == op, "one variant per shader (cached)")
	check(OpaqueFade.opaque(op) == op, "a variant is its own variant")
	check(OpaqueFade.whole(op) == base and OpaqueFade.base_of(op) == base, "whole() and base_of() give the shader it came from")
	var timed := Looks.timed_shader(op)
	check(timed != op and OpaqueFade.has_define(timed) and timed.code.contains(Looks.TIMED_DEFINE), "a timed variant of the variant keeps the define")
	var timed_whole := OpaqueFade.whole(timed)
	check(not OpaqueFade.has_define(timed_whole) and timed_whole.code.contains(Looks.TIMED_DEFINE), "its whole one keeps the timed define, not the opaque one")
	OpaqueFade.set_enabled(false)
	check(OpaqueFade.opaque(base) == base, "--opaque-early-z=off: the shader as it is")
	OpaqueFade.set_enabled(true)
	check(Switches.REGISTRY.has("--opaque-early-z") and Switches.REGISTRY.has("--material-alu-opt") and Switches.REGISTRY.has("--ground-hw-filter"),
		"the three switches are registered")


func _material(color: Color, mode := 0) -> BaseMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = color
	if mode == 1:
		m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
	elif mode == 2:
		m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	return m


func _picker() -> void:
	var solid := ModelLibrary._factorio(_material(Color(0.4, 0.5, 0.6)), false, false, false) as ShaderMaterial
	check(solid != null and OpaqueFade.has_define(solid.shader) and OpaqueFade.base_of(solid.shader) == ModelLibrary.FactorioShader,
		"a solid model material wears the opaque variant of FactorioShader")
	var clip := ModelLibrary._factorio(_material(Color(0.4, 0.5, 0.2), 1), false, false, false) as ShaderMaterial
	check(clip != null and clip.shader == ModelLibrary.FactorioClipShader, "a cut-out one keeps the clip shader (it discards for its own reasons)")
	var alpha := ModelLibrary._factorio(_material(Color(0.4, 0.2, 0.6), 2), false, false, false) as ShaderMaterial
	check(alpha != null and alpha.shader == ModelLibrary.FactorioAlphaShader, "a see-through one keeps the alpha shader")
	OpaqueFade.set_enabled(false)
	var old := ModelLibrary._factorio(_material(Color(0.9, 0.5, 0.1)), false, false, false) as ShaderMaterial
	check(old != null and old.shader == ModelLibrary.FactorioShader, "--opaque-early-z=off: the solid model has FactorioShader as before")
	OpaqueFade.set_enabled(true)
	# Movers and robots (their shaders never fade).
	var mover := load(MOVER) as Shader
	var robot := load(ROBOT) as Shader
	check(OpaqueFade.has_define(OpaqueFade.opaque(mover)) and OpaqueFade.has_define(OpaqueFade.opaque(robot)), "movers' and robots' shaders have variants for good")


func _mesh_with(mat: ShaderMaterial) -> ArrayMesh:
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3.ZERO, Vector3.RIGHT, Vector3.UP])
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	mesh.surface_set_material(0, mat)
	return mesh


func _opaque_material() -> ShaderMaterial:
	var m := ShaderMaterial.new()
	m.shader = OpaqueFade.opaque(load(SOLID) as Shader)
	m.set_shader_parameter("roughness", 0.37)
	return m


func _mm_node(mesh: Mesh) -> MultiMeshInstance3D:
	var mmi := MultiMeshInstance3D.new()
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = mesh
	mm.instance_count = 1
	mmi.multimesh = mm
	return mmi


func _second_surface(mesh: Mesh, mat: Material) -> void:
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3.ZERO, Vector3.RIGHT, Vector3.UP])
	(mesh as ArrayMesh).add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	mesh.surface_set_material(mesh.get_surface_count() - 1, mat)


func _fade_overrides() -> void:
	var mat := _opaque_material()
	var opaque_shader := mat.shader
	var mmi := _mm_node(_mesh_with(mat))
	check(not OpaqueFade.fading(mmi), "no override before a fade")
	OpaqueFade.begin(mmi)
	var t := mmi.material_override as ShaderMaterial
	check(t != null and OpaqueFade.is_twin(t) and t.shader == ModelLibrary.FactorioShader and not OpaqueFade.has_define(t.shader),
		"a MultiMesh that starts to fade gets the whole shader as its own override")
	check(mat.shader == opaque_shader and OpaqueFade.has_define(mat.shader), "the shared material stays opaque during the fade")
	check(is_equal_approx(float(t.get_shader_parameter("roughness")), 0.37), "the twin has its parameters")
	mat.set_shader_parameter("roughness", 0.5)
	var again := OpaqueFade.twin(mat)
	check(again == t and is_equal_approx(float(t.get_shader_parameter("roughness")), 0.5), "the twin is cached and follows the base's change")
	mat.set_shader_parameter("roughness", 0.37)
	OpaqueFade.begin(mmi)
	check(mmi.material_override == t, "a second begin (a joining fade) changes nothing")
	OpaqueFade.end(mmi)
	check(mmi.material_override == null and not OpaqueFade.fading(mmi), "the override is cleared when the fade ends")
	check(mat.shader == opaque_shader, "and the shared material is still opaque")
	OpaqueFade.begin(mmi)
	var other := ShaderMaterial.new()
	other.shader = ModelLibrary.FactorioClipShader
	mmi.material_override = other
	OpaqueFade.end(mmi)
	check(mmi.material_override == other, "end() takes off only its own twin")
	# A MultiMesh of two surfaces: the renderer-side mesh is a twin built from the kept arrays (a job), swapped back at the end.
	var m2 := _opaque_material()
	var mesh2 := _mesh_with(mat)
	_second_surface(mesh2, m2)
	var arr2 := []
	arr2.resize(Mesh.ARRAY_MAX)
	arr2[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3.ZERO, Vector3.RIGHT, Vector3.UP])
	mesh2.set_meta(&"f3d_arrays", [arr2, arr2])
	var mmi3 := _mm_node(mesh2)
	mmi3.multimesh.custom_aabb = AABB(Vector3(-1, -1, -1), Vector3(2, 2, 2))
	var buf := mmi3.multimesh.buffer
	var touched := [0]
	var touch := func(_n: Node, _to: Mesh) -> bool:
		touched[0] += 1
		return true
	var fb := OpaqueFade.fade_fallbacks
	OpaqueFade.begin(mmi3, touch)
	check(not OpaqueFade.fading(mmi3) and OpaqueFade.fade_fallbacks == fb + 1, "no twin ready yet: this fade falls back to the opaque shader, counted")
	var until := Time.get_ticks_msec() + 5000
	while Time.get_ticks_msec() < until and OpaqueFade.twins_built == 0:
		await process_frame
		OpaqueFade._twin_mesh_ready(mesh2, 2)
	check(OpaqueFade.twins_built == 1 and OpaqueFade.twin_surfaces == 2 and OpaqueFade.twin_bytes == 2 * 36, "the twin is built on a job from the kept arrays (%d meshes, %d surfaces, %d bytes)" % [OpaqueFade.twins_built, OpaqueFade.twin_surfaces, OpaqueFade.twin_bytes])
	var hits := OpaqueFade.fade_twin_hits
	OpaqueFade.begin(mmi3, touch)
	var tw := OpaqueFade.twin_of(mesh2)
	check(OpaqueFade.fading(mmi3) and OpaqueFade.fade_twin_hits == hits + 1 and touched[0] == 1, "mid fade: the twin is in use (touch called)")
	check(tw.get_surface_count() == 2 and OpaqueFade.is_twin(tw.surface_get_material(0)) and OpaqueFade.is_twin(tw.surface_get_material(1))
		and not OpaqueFade.has_define((tw.surface_get_material(0) as ShaderMaterial).shader), "the twin's surfaces wear whole twins of the materials")
	check(mmi3.multimesh.mesh == mesh2 and mmi3.multimesh.instance_count == 1 and mmi3.multimesh.custom_aabb == AABB(Vector3(-1, -1, -1), Vector3(2, 2, 2))
		and mmi3.multimesh.buffer == buf, "the MultiMesh object, its count, AABB and buffer are unchanged")
	check(mat.shader == opaque_shader and m2.shader == opaque_shader and mesh2.surface_get_material(0) == mat, "shared materials stay opaque")
	OpaqueFade.end(mmi3)
	check(not OpaqueFade.fading(mmi3) and touched[0] == 2 and mmi3.multimesh.mesh == mesh2 and mmi3.multimesh.buffer == buf,
		"after the fade: the renderer's mesh is put back (touch called), data unchanged")
	# A mesh placed (want_mesh), faded a few frames later: its twin is ready, no fallback.
	var m5 := _opaque_material()
	var mesh5 := _mesh_with(m5)
	_second_surface(mesh5, _opaque_material())
	mesh5.set_meta(&"f3d_arrays", [arr2, arr2])
	OpaqueFade.want_mesh(mesh5)
	check(OpaqueFade.has_job(mesh5) or OpaqueFade.has_twin(mesh5), "placing a multi-surface mesh starts its twin job at once")
	for _f in 20:
		await process_frame
	var fb5 := OpaqueFade.fade_fallbacks
	var hits5 := OpaqueFade.fade_twin_hits
	var mmi5 := _mm_node(mesh5)
	OpaqueFade.begin(mmi5, touch)
	check(OpaqueFade.fading(mmi5) and OpaqueFade.fade_fallbacks == fb5 and OpaqueFade.fade_twin_hits == hits5 + 1,
		"a mesh placed then faded a few frames later uses its twin, no fallback")
	OpaqueFade.end(mmi5)
	mmi5.free()
	check(OpaqueFade.stats().has("of_fallbacks") and int(OpaqueFade.stats()["of_twins"]) >= 2, "the probe's census has the twin and fallback counts")
	var nokept := _mesh_with(mat)
	_second_surface(nokept, m2)
	var mmi4 := _mm_node(nokept)
	OpaqueFade.begin(mmi4, touch)
	check(not OpaqueFade.fading(mmi4) and OpaqueFade.has_none(nokept), "a mesh with no kept arrays gets no twin (never read back), fallback")
	mmi4.free()
	# A far-style mesh node.
	var far := FarChunks.material()
	var crown := FarChunks.crown_material()
	var fm := _mesh_with(far)
	_second_surface(fm, crown)
	var mi := MeshInstance3D.new()
	mi.mesh = fm
	var fsh := far.shader
	var csh := crown.shader
	OpaqueFade.begin(mi)
	var s0 := mi.get_surface_override_material(0)
	var s1 := mi.get_surface_override_material(1)
	check(OpaqueFade.is_twin(s0) and OpaqueFade.is_twin(s1) and not OpaqueFade.has_define((s0 as ShaderMaterial).shader)
		and not OpaqueFade.has_define((s1 as ShaderMaterial).shader), "a far node that fades: both surfaces overridden with whole twins")
	check(far.shader == fsh and crown.shader == csh, "the shared far materials are untouched")
	OpaqueFade.end(mi)
	check(mi.get_surface_override_material(0) == null and mi.get_surface_override_material(1) == null, "far node's overrides cleared at the end")
	var own := _opaque_material()
	mi.set_surface_override_material(0, own)
	OpaqueFade.begin(mi)
	check(OpaqueFade.is_twin(mi.get_surface_override_material(0)), "an opaque surface override of its own gets a twin too")
	OpaqueFade.end(mi)
	check(mi.get_surface_override_material(0) == own, "and comes back")
	mi.free()
	var clip := ShaderMaterial.new()
	clip.shader = ModelLibrary.FactorioClipShader
	var mmi2 := _mm_node(_mesh_with(clip))
	OpaqueFade.begin(mmi2)
	check(mmi2.material_override == null and not OpaqueFade.fading(mmi2) and clip.shader == ModelLibrary.FactorioClipShader, "a clip material is not touched")
	OpaqueFade.set_enabled(false)
	var off_mmi := _mm_node(_mesh_with(_opaque_material()))
	OpaqueFade.begin(off_mmi)
	check(off_mmi.material_override == null and not OpaqueFade.fading(off_mmi), "--opaque-early-z=off: begin() does nothing")
	OpaqueFade.set_enabled(true)
	var door := _opaque_material()
	OpaqueFade.pin(door)
	check(door.shader == ModelLibrary.FactorioShader, "pin(): the silo door's material has the whole shader")
	for n: Node in [mmi, mmi2, mmi3, off_mmi]:
		n.free()
	check(OpaqueFade._looks_done, "looks.gd's --static-mv=old step runs before any variant is made")
	_edge_clamp()
	await _chunk_swap()


## The shader's two paths, worked on a small field in GDScript: manual = texelFetch at floor(g) and +1, indices
## clamped, mixed; hardware = the unit's bilinear at uv = (clamp(g, 0, size - 1) + 0.5) / size over clamp-to-edge texels.
## chunk_view.twin_swap: a buffer-filled MultiMesh with a CPU copy swaps with no readback and no instance writes; one
## with no CPU copy takes the opaque fallback; the byte cap drops the least recently used twins.
func _chunk_swap() -> void:
	var ChunkView := load("res://scripts/world/chunk_view.gd")
	var Probing := load("res://scripts/debug/probing.gd")
	var was_on: bool = Probing.on
	Probing.on = true
	ChunkView.counters.clear()
	var mat := _opaque_material()
	var mesh := _mesh_with(mat)
	_second_surface(mesh, _opaque_material())
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3.ZERO, Vector3.RIGHT, Vector3.UP])
	mesh.set_meta(&"f3d_arrays", [arr, arr])
	OpaqueFade.want_mesh(mesh)
	for _f in 20:
		await process_frame
	var cv: Node3D = ChunkView.new()
	var mmi := _mm_node(mesh)
	mmi.multimesh.instance_count = 0
	mmi.multimesh.use_custom_data = true
	mmi.multimesh.instance_count = 3
	mmi.multimesh.set_meta(&"f3d_fill", 1)
	var st: Object = ChunkView.LodState.new()
	st.buffer = PackedFloat32Array()
	st.buffer.resize(3 * (12 + 4))
	cv._lods[mmi] = st
	var fb := OpaqueFade.fade_fallbacks
	OpaqueFade.begin(mmi, Callable(cv, &"twin_swap"))
	check(OpaqueFade.fading(mmi) and OpaqueFade.fade_fallbacks == fb and int(ChunkView.counters.get("fade_twin_buffer_swaps", 0)) == 1,
		"a buffer-filled MultiMesh with a CPU copy: swapped with the kept buffer")
	OpaqueFade.end(mmi)
	check(not OpaqueFade.fading(mmi) and int(ChunkView.counters.get("fade_twin_buffer_swaps", 0)) == 2, "and put back the same way")
	check(int(ChunkView.counters.get("mm_buf_mesh_readbacks", 0)) == 0 and int(ChunkView.counters.get("mm_buf_instance_writes", 0)) == 0,
		"no buffer readback and no instance write across the twin fade")
	# No CPU copy: opaque fallback, never a swap.
	cv._lods.erase(mmi)
	OpaqueFade.begin(mmi, Callable(cv, &"twin_swap"))
	check(not OpaqueFade.fading(mmi) and OpaqueFade.fade_fallbacks == fb + 1, "no CPU copy of the buffer: the opaque fallback, counted")
	# An instance-filled MultiMesh that still keeps a packed buffer (pack_lod_buf): the set-mesh + touch path, no buffer swap.
	mmi.multimesh.set_meta(&"f3d_fill", 0)
	cv._lods[mmi] = st
	var swaps := int(ChunkView.counters.get("fade_twin_buffer_swaps", 0))
	var fb2 := OpaqueFade.fade_fallbacks
	OpaqueFade.begin(mmi, Callable(cv, &"twin_swap"))
	check(OpaqueFade.fading(mmi) and OpaqueFade.fade_fallbacks == fb2 and int(ChunkView.counters.get("fade_twin_buffer_swaps", 0)) == swaps,
		"instance-filled with a kept buffer: set-mesh path, fade_twin_buffer_swaps stays")
	OpaqueFade.end(mmi)
	check(int(ChunkView.counters.get("fade_twin_buffer_swaps", 0)) == swaps and int(ChunkView.counters.get("mm_buf_mesh_readbacks", 0)) == 0
		and int(ChunkView.counters.get("mm_buf_instance_writes", 0)) == 0, "and no readback or buffer write after the fade")
	cv._lods.erase(mmi)
	# The byte cap: a second twin over a tiny cap drops the first (not one in use).
	var cap := OpaqueFade.cap_bytes
	var ev := OpaqueFade.evicted
	OpaqueFade.cap_bytes = 40
	var mesh_b := _mesh_with(_opaque_material())
	_second_surface(mesh_b, _opaque_material())
	mesh_b.set_meta(&"f3d_arrays", [arr, arr])
	OpaqueFade.want_mesh(mesh_b)
	for _f in 20:
		await process_frame
	OpaqueFade._twin_mesh_ready(mesh_b, 2)
	check(OpaqueFade.has_twin(mesh_b) and not OpaqueFade.has_twin(mesh) and OpaqueFade.evicted > ev, "over the byte cap the least recently used twin is dropped")
	OpaqueFade.cap_bytes = cap
	# A freed mesh's entries are pruned.
	var gone := _mesh_with(_opaque_material())
	_second_surface(gone, _opaque_material())
	OpaqueFade.want_mesh(gone)
	check(OpaqueFade.has_none(gone) or OpaqueFade.has_job(gone) or OpaqueFade.has_twin(gone), "a mesh is tracked")
	var before := OpaqueFade._mesh_none.size()
	gone = null
	OpaqueFade.prune()
	check(OpaqueFade._mesh_none.size() < before, "pruned once its source mesh is gone")
	cv.free()
	mmi.free()
	Probing.on = was_on


func _edge_clamp() -> void:
	var size := 6
	var f := PackedFloat32Array()
	for i in size * size:
		f.append(float((i * 7) % 11) + 0.25 * (i % 5))
	var worst := 0.0
	var samples := 0
	for gx in [-0.5, -0.25, 0.0, 0.7, 2.5, 4.9, 5.0, 5.2, 5.4999]:
		for gy in [-0.5, -0.1, 0.0, 3.3, 5.0, 5.4]:
			worst = maxf(worst, absf(_manual(f, size, Vector2(gx, gy)) - _hw(f, size, Vector2(gx, gy))))
			samples += 1
	check(worst < 1e-4, "the hardware path with the clamp equals the manual one at the edges (%d samples, worst %.6f)" % [samples, worst])
	var src := FileAccess.get_file_as_string("res://shaders/ground_height.gdshaderinc")
	check(src.count("clamp(g, vec2(0.0), vec2(size) - 1.0)") == 2, "both hardware reads clamp the point to the field")


func _texel(f: PackedFloat32Array, size: int, x: int, y: int) -> float:
	return f[clampi(y, 0, size - 1) * size + clampi(x, 0, size - 1)]


func _manual(f: PackedFloat32Array, size: int, g: Vector2) -> float:
	var ix := int(floor(g.x))
	var iy := int(floor(g.y))
	var fx := g.x - ix
	var fy := g.y - iy
	var a := lerpf(_texel(f, size, ix, iy), _texel(f, size, ix + 1, iy), fx)
	var b := lerpf(_texel(f, size, ix, iy + 1), _texel(f, size, ix + 1, iy + 1), fx)
	return lerpf(a, b, fy)


func _hw(f: PackedFloat32Array, size: int, g: Vector2) -> float:
	var c := Vector2(clampf(g.x, 0.0, size - 1.0), clampf(g.y, 0.0, size - 1.0))
	var uv := (c + Vector2(0.5, 0.5)) / float(size)
	return _manual(f, size, uv * float(size) - Vector2(0.5, 0.5))


## whole() of a Looks variant is Looks' own whole-shader variant: no extra shader compiled.
func _whole_reuses_looks() -> void:
	var base := load(SOLID) as Shader
	var op := OpaqueFade.opaque(base)
	var timed := Looks.timed_shader(op)
	check(timed != op and OpaqueFade.has_define(timed), "the timed variant of the opaque shader keeps the define")
	check(OpaqueFade.whole(timed) == Looks.timed_shader(base), "its whole shader is Looks' existing timed variant of the original")
	var env := Looks.shader_for(op)
	if env != op:
		check(OpaqueFade.whole(env) == Looks.shader_for(base), "an env variant's whole shader is Looks' own too")


func _far_and_warm() -> void:
	var far := FarChunks.material()
	check(OpaqueFade.has_define(far.shader) and OpaqueFade.base_of(far.shader).resource_path.get_file() == "far_merged.gdshader",
		"the far merged material is the opaque variant of far_merged")
	check(OpaqueFade.has_define(FarChunks.crown_material().shader), "so is the crown's")
	# The boot warm-up makes both.
	var s := load(SOLID) as Shader
	var warm := ShaderWarmup.warm_variants(s)
	check(warm.size() == 2 and OpaqueFade.has_define(warm[0]) and warm[1] == s, "warm-up: the solid shader's variant and the whole one")
	var wm := ShaderWarmup.warm_variants(load(MOVER) as Shader)
	check(wm.size() == 1 and OpaqueFade.has_define(wm[0]), "warm-up: a mover shader's variant only")
	var plain := ShaderWarmup.warm_variants(load("res://shaders/factorio_material_clip.gdshader") as Shader)
	check(plain.size() == 1 and not OpaqueFade.has_define(plain[0]), "warm-up: a shader without a variant as it is")
	OpaqueFade.set_enabled(false)
	check(ShaderWarmup.warm_variants(s).size() == 1 and ShaderWarmup.warm_variants(s)[0] == s, "warm-up with the switch off: the shader alone")
	OpaqueFade.set_enabled(true)


func _alu_and_ground() -> void:
	var inc := FileAccess.get_file_as_string("res://shaders/factorio_material.gdshaderinc")
	var at_need := inc.find("bool noise_needed")
	var at_fbm := inc.find("patches = fbm3d(p * 2.3, pixel * 2.3);")
	check(at_need > 0 and at_fbm > at_need and inc.count("fbm3d(p * 2.3") == 1, "the weathering noise is worked out once, after noise_needed")
	for needle in ["m_grain != 0.0", "org_detail", "belt_chevron.a > 0.0", "m_rust.a != 0.0", "m_edge.a != 0.0", "m_grime.a != 0.0", "m_dust.a != 0.0", "f3d_alu_opt < 0.5"]:
		check(inc.find(needle, at_need) > 0 and inc.find(needle, at_need) < at_fbm, "noise_needed reads " + needle)
	check(ProjectSettings.has_setting("shader_globals/f3d_alu_opt") and ProjectSettings.has_setting("shader_globals/f3d_ground_hw"),
		"the two globals are declared in project.godot")
	var ground := FileAccess.get_file_as_string("res://shaders/ground_height.gdshaderinc")
	check(ground.count("f3d_ground_hw > 0.5") == 4 and ground.count("textureLod(f3d_ground") == 4, "the four field reads have a hardware path (%d)" % ground.count("f3d_ground_hw > 0.5"))
	# The hardware filter only for one- and two-channel float fields.
	for case in [[Image.FORMAT_RF, true], [Image.FORMAT_RGF, true], [Image.FORMAT_RGBF, false]]:
		var img := Image.create(8, 8, false, case[0])
		GroundHeight.set_field(img, Vector2.ZERO, 2.0)
		GroundHeight.flush()
		check(GroundHeight.hw_filter_ok() == case[1], "hw filter for format %d: %s" % [case[0], case[1]])
	var was := GroundHeight.hw_filter
	GroundHeight.hw_filter = false
	check(not GroundHeight.hw_filter_ok(), "--ground-hw-filter=off: never")
	GroundHeight.hw_filter = was
	GroundHeight.clear()
