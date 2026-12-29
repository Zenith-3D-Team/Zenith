extends SceneTree
## render_reads.gd (perf-w3-render, R1): a mesh's arrays, triangle counts and a texture's picture come from
## the CPU copies the loaders keep, not the renderer (which waits for the render thread when it runs on its
## own); without a copy, or with `--render-reads=old`, from the renderer as before. Also the LOD cross-fade's
## kept paint (chunk_view.gd LodState) and the stage reader's answer headless (render_stats.gd).
##   godot --headless --audio-driver Dummy --path client -s res://tests/render_reads_test.gd

const RenderReads := preload("res://scripts/world/render_reads.gd")
const RenderStats := preload("res://scripts/debug/render_stats.gd")
const ChunkView := preload("res://scripts/world/chunk_view.gd")
const Visuals := preload("res://scripts/world/visuals.gd")
const CliffWall := preload("res://scripts/world/cliff_wall.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const ItemModels := preload("res://scripts/world/item_models.gd")

var fails := 0


func check(ok: bool, what: String) -> void:
	print(("PASS: " if ok else "FAIL: ") + what)
	if not ok:
		fails += 1


func _surface(indexed: bool) -> Array:
	var arrays: Array = []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3(0, 0, 0), Vector3(1, 0, 0), Vector3(0, 1, 0),
		Vector3(1, 1, 0), Vector3(0, 2, 0), Vector3(1, 3, 0), Vector3(2, 0, 0), Vector3(2, 1, 0), Vector3(2, 2, 0)])
	if indexed:
		arrays[Mesh.ARRAY_INDEX] = PackedInt32Array([0, 1, 2, 1, 3, 2])
	return arrays


func _initialize() -> void:
	var kept_mesh := ArrayMesh.new()
	var a0 := _surface(true)
	kept_mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, a0)
	kept_mesh.set_meta(RenderReads.ARRAYS_META, [a0])
	var bare := ArrayMesh.new()
	bare.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, _surface(false))

	var before := int(RenderReads.fallbacks["arrays"])
	check(is_same(RenderReads.arrays(kept_mesh, 0), a0), "arrays: the kept CPU copy itself, not the renderer's")
	check(int(RenderReads.fallbacks["arrays"]) == before, "arrays: no fallback with a CPU copy")
	var got := RenderReads.arrays(bare, 0)
	check((got[Mesh.ARRAY_VERTEX] as PackedVector3Array).size() == 9 and int(RenderReads.fallbacks["arrays"]) == before + 1,
		"arrays: without a copy, the renderer's (counted)")
	check(RenderReads.vertices(kept_mesh, 0).size() == 9, "vertices from the copy")

	var n := int(RenderReads.fallbacks["arrays"])
	check(RenderReads.triangles(kept_mesh, 0) == 2, "triangles: an indexed ArrayMesh, from its own counts")
	check(RenderReads.triangles(bare, 0) == 3, "triangles: an unindexed ArrayMesh, from its vertex count")
	check(int(RenderReads.fallbacks["arrays"]) == n, "triangles: no array read for an ArrayMesh")
	var box := BoxMesh.new()
	var box_arrays := box.surface_get_arrays(0)
	check(RenderReads.triangles(box, 0) == (box_arrays[Mesh.ARRAY_INDEX] as PackedInt32Array).size() / 3,
		"triangles: a PrimitiveMesh by its arrays, as before")

	var img := Image.create(4, 4, false, Image.FORMAT_RGBA8)
	img.fill(Color.RED)
	var tex := ImageTexture.create_from_image(img)
	tex.set_meta(RenderReads.IMAGE_META, img)
	var bi := int(RenderReads.fallbacks["image"])
	check(is_same(RenderReads.image(tex), img) and int(RenderReads.fallbacks["image"]) == bi, "image: the kept picture")
	var tex2 := ImageTexture.create_from_image(img)
	RenderReads.image(tex2)
	check(int(RenderReads.fallbacks["image"]) == bi + 1, "image: without a copy, the renderer's (counted)")
	check(RenderReads.image(null) == null, "image: none for no texture")

	RenderReads.old = true  # --render-reads=old
	check(not is_same(RenderReads.arrays(kept_mesh, 0), a0), "--render-reads=old: arrays read from the renderer")
	check(RenderReads.triangles(kept_mesh, 0) == 2, "--render-reads=old: the same triangle count")
	RenderReads.old = false

	var st := ChunkView.LodState.new()
	check(st.paint == Color(1.0, 1.0, 1.0, 0.0) and st.paint_from == -1000.0 and st.paint.a == 0.0,
		"LodState keeps the paint for the cross-fade (none at first)")
	st.paint = Color(1.0, 1.0, 1.0, 1.0)
	check(st.paint.a > 0.0, "LodState painted alpha > 0 distinguishes white paint from unpainted")
	check(ChunkView.lod_no_readback, "the cross-fade copies the kept paint by default")

	check(RenderStats.steps().is_empty(), "render stages: none headless")

	_materials()
	_primitives()
	_item_triangles()
	print("render_reads_test: %s" % ("PASS" if fails == 0 else "%d FAIL" % fails))
	quit(1 if fails > 0 else 0)


## What differs between `copy` and `dup` (duplicate()'s): every stored property (shader, render priority,
## next pass, each set uniform as `shader_parameter/<name>`, metadata) and each uniform of the shader read
## directly. Empty when the same.
func _material_diff(copy: ShaderMaterial, dup: ShaderMaterial) -> String:
	var out := PackedStringArray()
	if copy.shader != dup.shader:
		out.append("shader")
	if copy.render_priority != dup.render_priority:
		out.append("render_priority")
	if copy.next_pass != dup.next_pass:
		out.append("next_pass")
	if copy.resource_name != dup.resource_name:
		out.append("resource_name")
	if dup.shader != null:
		for u: Dictionary in dup.shader.get_shader_uniform_list():
			var name := str(u["name"])
			if copy.get_shader_parameter(name) != dup.get_shader_parameter(name):
				out.append("uniform " + name)
	for pair: Array in [[dup, copy], [copy, dup]]:
		var a: Object = pair[0]
		var b: Object = pair[1]
		for p: Dictionary in a.get_property_list():
			if not (int(p["usage"]) & PROPERTY_USAGE_STORAGE):
				continue
			var key := str(p["name"])
			if key in ["resource_path", "resource_scene_unique_id"]:
				continue
			if a.get(key) != b.get(key) and not out.has(key):
				out.append(key)
	var metas_a := copy.get_meta_list()
	var metas_b := dup.get_meta_list()
	if metas_a.size() != metas_b.size():
		out.append("meta count %d vs %d" % [metas_a.size(), metas_b.size()])
	for key: StringName in metas_b:
		if not copy.has_meta(key) or copy.get_meta(key) != dup.get_meta(key):
			out.append("meta " + str(key))
	return ", ".join(out)


func _uniform_count(m: ShaderMaterial) -> int:
	return m.shader.get_shader_uniform_list().size() if m.shader != null else 0


## walk-t2: the streaming paths' material copies render the same as duplicate()'s (headless, on the dummy
## renderer with no uniform defaults, every set value equal; on D3D12/Vulkan duplicate() also writes unset
## uniforms' defaults onto its copy, copy_material leaves them unset) and ask the renderer nothing after
## their shader's first copy (RenderReads.copy_material: the chunk sheet materials, the cliff wall).
func _materials() -> void:
	var tex := ImageTexture.create_from_image(Image.create(2, 2, false, Image.FORMAT_RGBA8))
	var terrain := Visuals.terrain_material()
	var shore := Visuals.terrain_shore_material()
	check(_uniform_count(terrain) > 0 and _uniform_count(shore) > 0,
		"the terrain shaders list their uniforms headless (%d, %d), so the comparison means something" % [_uniform_count(terrain), _uniform_count(shore)])
	for base: ShaderMaterial in [terrain, shore]:
		var diff := _material_diff(RenderReads.copy_material(base), base.duplicate() as ShaderMaterial)
		check(diff.is_empty(), "copy_material renders the same as duplicate() for %s (%s)" % [base.shader.resource_path.get_file(), diff])

	# A material with everything set: uniforms of several types (one left at its default), a texture,
	# a next pass, a priority, metadata of each kind.
	var shader := Shader.new()
	shader.code = "shader_type spatial;\nuniform float f = 1.0;\nuniform vec3 v;\nuniform bool b;\n" \
		+ "uniform int i_left = 3;\nuniform sampler2D t;\nuniform float arr[3];\nvoid fragment() { ALBEDO = v * f; }\n"
	var full := ShaderMaterial.new()
	full.shader = shader
	full.resource_name = "full"
	full.render_priority = 3
	full.next_pass = StandardMaterial3D.new()
	full.set_shader_parameter("f", 2.5)
	full.set_shader_parameter("v", Vector3(1, 2, 3))
	full.set_shader_parameter("b", true)
	full.set_shader_parameter("t", tex)
	full.set_shader_parameter("arr", PackedFloat32Array([1.0, 2.0, 3.0]))
	full.set_meta(&"plain", 7)
	full.set_meta(&"list", [1, 2])
	full.set_meta(&"dict", {"a": 1})
	var u0 := int(RenderReads.fallbacks["uniforms"])
	var copy := RenderReads.copy_material(full)
	var dup := full.duplicate() as ShaderMaterial
	var diff := _material_diff(copy, dup)
	check(_uniform_count(full) >= 6 and diff.is_empty(), "copy_material renders the same as duplicate() with every kind of setting (%s)" % diff)
	check(copy.get_shader_parameter("i_left") == null, "a uniform never set stays unset (the shader's default), as duplicate()")
	check(int(RenderReads.fallbacks["uniforms"]) == u0 + 1, "a new shader's uniform names asked once")
	(copy.get_meta(&"list") as Array).append(3)
	check((full.get_meta(&"list") as Array).size() == 2, "metadata arrays copied (more independent than duplicate()'s, which shares them)")
	copy.set_shader_parameter("f", 9.0)
	check(full.get_shader_parameter("f") == 2.5, "the copy's uniforms are its own")

	# The chunk sheet materials and the cliff wall: no renderer read after the shader's first copy.
	RenderReads.copy_material(terrain)
	var u1 := int(RenderReads.fallbacks["uniforms"])
	for i in 20:
		Visuals.make_chunk_terrain_material(terrain if i % 2 == 0 else shore)
		RenderReads.copy_material(full)
	check(int(RenderReads.fallbacks["uniforms"]) <= u1 + 1, "20 chunk materials and copies: no renderer read after each shader's first (%d)" % (int(RenderReads.fallbacks["uniforms"]) - u1))
	var u2 := int(RenderReads.fallbacks["uniforms"])
	for i in 5:
		Visuals.make_chunk_terrain_material(shore)
	check(int(RenderReads.fallbacks["uniforms"]) == u2, "chunk materials of known shaders: none at all")

	var wall := CliffWall.material()
	var src := ModelLibrary._factorio(CliffWall._base, true, true, false)
	if src is ShaderMaterial and wall is ShaderMaterial:
		var wall_dup := (src as ShaderMaterial).duplicate() as ShaderMaterial
		# What the wall sets for itself (CliffWall.material): these may differ from its source, nothing else.
		for own: String in ["cliff_wall", "dust", "dust_color", "grime", "grime_color", "edge_wear", "edge_color", "grain"]:
			check(wall.get_shader_parameter(own) != null, "cliff wall material sets its own %s" % own)
			wall_dup.set_shader_parameter(own, wall.get_shader_parameter(own))
		diff = _material_diff(wall as ShaderMaterial, wall_dup)
		check(_uniform_count(wall_dup) > 10 and diff.is_empty(), "cliff wall material renders the same as duplicate()'s (%d uniforms; %s)" % [_uniform_count(wall_dup), diff])
		check(wall.get_shader_parameter("cliff_wall") == true, "cliff wall material keeps its own flag")
		check(src.get_shader_parameter("cliff_wall") != true, "and leaves the material it was copied from alone")
	else:
		check(false, "cliff wall material is a ShaderMaterial headless")

	RenderReads.old = true  # --render-reads=old
	var u3 := int(RenderReads.fallbacks["uniforms"])
	var old_copy := RenderReads.copy_material(full)
	check(_material_diff(old_copy, dup).is_empty() and int(RenderReads.fallbacks["uniforms"]) == u3,
		"--render-reads=old: duplicate() as before")
	RenderReads.old = false


## walk-t2: a PrimitiveMesh's arrays (item_cards.gd _with_contact's card and block) read once, then kept,
## dropped when the mesh changes.
func _primitives() -> void:
	var plane := PlaneMesh.new()
	plane.size = Vector2(0.5, 0.5)
	var direct := plane.get_mesh_arrays()
	var n0 := int(RenderReads.fallbacks["arrays"])
	var first := RenderReads.primitive_arrays(plane)
	check(first == direct and int(RenderReads.fallbacks["arrays"]) == n0 + 1, "primitive_arrays: the mesh's arrays, read once")
	var again := RenderReads.primitive_arrays(plane)
	check(is_same(again, first) and int(RenderReads.fallbacks["arrays"]) == n0 + 1, "primitive_arrays: kept, no second read")
	plane.size = Vector2(2.0, 2.0)
	var resized := RenderReads.primitive_arrays(plane)
	check(resized == plane.get_mesh_arrays() and resized != first, "primitive_arrays: a changed mesh is read again")
	var copy := plane.duplicate() as PlaneMesh
	copy.size = Vector2(3.0, 3.0)
	check(RenderReads.primitive_arrays(copy) == copy.get_mesh_arrays(), "primitive_arrays: a duplicate's copied metadata is not taken for its own")
	var box := BoxMesh.new()
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, RenderReads.primitive_arrays(box))
	var want := ArrayMesh.new()
	want.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, box.get_mesh_arrays())
	check(mesh.surface_get_array_len(0) == want.surface_get_array_len(0) and mesh.get_aabb() == want.get_aabb(),
		"a box built from the kept arrays is the same box")
	RenderReads.old = true
	var n1 := int(RenderReads.fallbacks["arrays"])
	check(RenderReads.primitive_arrays(plane) == plane.get_mesh_arrays() and int(RenderReads.fallbacks["arrays"]) == n1,
		"--render-reads=old: read each time, as before")
	RenderReads.old = false


## walk-t2: item_models.gd's triangle count (lod_mesh) of an ArrayMesh with no CPU copy reads no arrays
## (it kept a copy read from the renderer before) and counts the same.
func _item_triangles() -> void:
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, _surface(true))
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, _surface(false))
	var count := int(ItemModels._mesh_tri_count(mesh))
	check(count == 5 and not mesh.has_meta(ItemModels.ARRAYS_META), "item triangle count from the mesh's counts, no arrays read (%d)" % count)
	ItemModels.cpu_arrays = false  # --render-reads=old
	check(int(ItemModels._mesh_tri_count(mesh)) == count, "--render-reads=old: the same count from the arrays")
	ItemModels.cpu_arrays = true
