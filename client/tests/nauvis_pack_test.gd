extends SceneTree
## Exercises Placeholders' Nauvis Wilds models (trees, rocks, cliffs, stumps) through Zenith's real pack and
## mesh loaders: drawn by default, in every look, the cliffs' models before the generated wall.
## Run headless with the client GDExtension. No save, user settings or Factorio process needed.

const TestEnv := preload("res://tests/test_env.gd")
const ModelPacks := preload("res://scripts/world/model_packs.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const ModelLods := preload("res://scripts/world/model_lods.gd")
const NatureLooks := preload("res://scripts/world/nature_looks.gd")
const FarChunks := preload("res://scripts/world/far_chunks.gd")
const CliffWall := preload("res://scripts/world/cliff_wall.gd")
const Settings := preload("res://scripts/menu/settings.gd")

const Decoratives := preload("res://scripts/world/decoratives.gd")
const SCATTER := ["medium-rock", "small-rock", "tiny-rock", "medium-sand-rock", "small-sand-rock"]
const ROCKS := ["big-rock", "big-sand-rock", "huge-rock"]
const DEAD := ["dead-dry-hairy-tree", "dead-grey-trunk", "dead-tree-desert", "dry-hairy-tree", "dry-tree"]
const COLOURS := ["tree-02-red", "tree-06-brown", "tree-08-brown", "tree-08-red", "tree-09-brown", "tree-09-red"]
const PIECES := {"sides": 4, "outer": 3, "inner": 3, "exit": 2, "entrance": 2}

var _fails := 0
var _models := 0
var _joints := 0
var _canonical := {}
var _textures := {}
var _scatter_count := 0


func _check(ok: bool, message: String) -> void:
	if not ok:
		_fails += 1
		print("FAIL ", message)


func _initialize() -> void:
	TestEnv.isolate("nauvis-pack")
	var pack := _placeholders()
	_check(not pack.is_empty(), "Placeholders pack found")
	if not pack.is_empty():
		_exercise(pack)
		_every_look()
	NatureLooks.finish_all()
	ModelLibrary.wait_prune()
	print("Nauvis Wilds: %d models, %d decorative rocks, %d cliff joints, %d shared textures" % [
		_models, _scatter_count, _joints, _textures.size()])
	print("NAUVIS PACK FAILS: %d" % _fails)
	TestEnv.clean()
	quit(1 if _fails else 0)


## The Placeholders pack, as Zenith finds it.
func _placeholders() -> Dictionary:
	for candidate: Dictionary in ModelPacks.builtin_packs():
		if candidate["id"] == ModelPacks.LAST_ID:
			return candidate
	return {}


## Built in, the scenery belongs to no look: a change of look leaves it.
func _every_look() -> void:
	var dir := ProjectSettings.globalize_path("user://no-packs")
	DirAccess.make_dir_recursive_absolute(dir)
	ModelPacks.configure(dir, Settings.DEFAULT_PACK_ORDER, [])
	ModelPacks.wait()
	ModelPacks.set_tiles_on(true)
	for look: String in ["factorio", "cinematic-shaders/cinematic", "factorio"]:
		ModelLibrary.sync_look_packs(look, {})
		ModelPacks.wait()
		for name: String in ["tree-01", "big-rock", "cliff-sides"]:
			_check(ModelPacks.find(name, true) == ModelPacks.find_in(ModelPacks.LAST_ID, name), look + " draws Placeholders' " + name)
		for name: String in ["muddy-stump", "green-hairy-grass"]:
			_check(ModelPacks.decor_pack(name).get("id") == ModelPacks.LAST_ID, look + " draws Placeholders' " + name)
		for tile: String in ["grass-1", "stone-path", "volcanic-cracks-hot", "space-platform-foundation"]:
			_check(ModelPacks.tile_pack(tile).get("id") == ModelPacks.LAST_ID, look + " draws the ground asked for: " + tile)
	ModelPacks.set_tiles_on(false)


func _exercise(pack: Dictionary) -> void:
	var id := str(pack["id"])
	var found := ModelPacks.builtin_packs()
	ModelPacks.use(ModelPacks.ordered(found, Settings.DEFAULT_PACK_ORDER, []))
	_check(ModelPacks.shading(pack) == "pbr", "pack defaults to PBR")
	_check(not (pack["info"] as Dictionary).has("look"), "scenery belongs to every look")
	for n in range(1, 10):
		_model("tree-%02d" % n, id)
	for name: String in COLOURS + DEAD + ["tree-plant"]:
		_model(name, id)
	_check(_textures.size() == 6, "trees share the bark and leaf PBR maps")
	for name: String in ROCKS:
		_model(name, id)
	_check(_textures.size() == 9, "all three outcrops share one sediment PBR set")
	for piece: String in PIECES:
		var expected: Array = []
		for i in int(PIECES[piece]):
			var name := "cliff-" + piece + ("" if i == 0 else "-%d" % i)
			expected.append(name)
			_model(name, id, piece)
		_check(ModelPacks.variants_in(pack["models"], "cliff-" + piece) == expected, piece + " variants")
	_check(_models == 38 and _joints == 24, "all 38 meshes loaded and all 24 connecting edges checked")
	_check(not CliffWall.on and not Settings.DEFAULTS["graphics"]["cliff_wall"], "the cliff models are the default")
	_routes(id, false)
	CliffWall.set_on(true)
	_routes(id, true)
	CliffWall.set_on(false)
	_check(_textures.size() == 12, "all cliff variants share a fourth PBR set")
	ModelPacks.set_decor_models_on(false)
	for name: String in SCATTER + ["muddy-stump"]:
		_check(ModelPacks.decor_source(name).get("models", []).is_empty(), name + " honours 2D setting")
	ModelPacks.set_decor_models_on(true)
	_scatter(id)
	_stumps(id)
	_check(_scatter_count == SCATTER.size(), "all decorative rocks loaded")
	ModelPacks.use(ModelPacks.ordered(found, [id], [id]))
	ModelLibrary.choices_changed([], "*")
	for name: String in ["tree-01", "dead-grey-trunk", "cliff-sides"] + ROCKS:
		_check(ModelPacks.find(name, true) == "", name + " comes from no other built-in pack")
	for name: String in SCATTER + ["muddy-stump"]:
		_check(ModelPacks.decor_pack(name).get("id") != id, name + " returns to its original supplier")


func _scatter(id: String) -> void:
	for name: String in SCATTER:
		_check(ModelPacks.decor_pack(name).get("id") == id, name + " resolves to Placeholders")
		var data := Decoratives._load_kind_data(name, null)
		_check(data != null and data.model_rigid and data.model_paths.size() == 1, name + " uses rigid geometry")
		if data != null and not data.model_paths.is_empty():
			var mesh := Decoratives._read_decor_mesh(data.model_paths[0])
			if mesh != null:
				_scatter_count += 1
			_check(mesh != null and mesh.has_meta(Decoratives.ItemModels.PICTURE_META)
				and Decoratives._mesh_tris(mesh) <= 100, name + " loads its low-cost textured mesh")


func _stumps(id: String) -> void:
	var name := "muddy-stump"
	_check(ModelPacks.decor_pack(name).get("id") == id, "stumps resolve to Placeholders")
	var data := Decoratives._load_kind_data(name, Decoratives.index().get(name))
	_check(data != null and data.upright and data.model_rigid and data.model_paths.size() == 4,
		"three stumps and a log replace the upright picture")
	if data == null:
		return
	var kind := Decoratives._kind(name, data)
	_check(kind.is_model and kind.mesh == null and data.model_shadows, "only volumetric stump meshes cast shadows")
	for material: ShaderMaterial in kind.model_materials:
		_check(material.get_shader_parameter("pbr") == true and material.get_shader_parameter("normal_picture") is Texture2D
			and material.get_shader_parameter("orm_picture") is Texture2D,
			"bark and split end grain use the pack's normal and roughness maps")
	for mesh: Mesh in kind.model_meshes:
		_check(mesh != null and mesh.get_surface_count() == 1 and Decoratives._mesh_tris(mesh) <= 145
			and mesh.has_meta(Decoratives.ItemModels.PICTURE_META), "single-surface bark and end grain")


func _routes(id: String, procedural: bool) -> void:
	for orientation: String in ModelLibrary.CLIFF_PIECES:
		var extra := {"co": orientation}
		var supplier := ModelLibrary.drawing_pack("cliff", "cliff", extra)
		_check(supplier.get("id") == id and CliffWall.covers("cliff", extra) == procedural,
			"%s selects the expected cliff renderer for %s" % [id, orientation])
	for name: String in ["tree-01", "tree-09-red", "dead-grey-trunk", "tree-plant"] + ROCKS:
		var kind := "simple-entity" if name in ROCKS else ("plant" if name == "tree-plant" else "tree")
		_check(ModelLibrary.drawing_pack(name, kind, {}).get("id") == id, name + " follows pack selection")
	for name: String in ["ashland-lichen-tree", "yumako-tree", "big-volcanic-rock",
			"cliff-vulcanus-sides", "cliff-gleba-inner", "cliff-fulgora-exit"]:
		_check(ModelPacks.pack_of(ModelPacks.find(name, true)).get("id") == ModelPacks.LAST_ID,
			name + " keeps its original supplier")


func _model(name: String, id: String, piece := "") -> void:
	var path := ModelPacks.find_in(id, name)
	_check(path != "" and ModelLibrary._source(name) == ModelLibrary.GLTF_SOURCE + path
		and ModelPacks.pbr(path), name + " resolves to the pack's PBR mesh")
	if path == "":
		return
	var mesh := ModelLibrary.mesh_for(name) as ArrayMesh
	_check(mesh != null and mesh.get_surface_count() > 0, name + " loads")
	if mesh == null:
		return
	_models += 1
	_check(FarChunks.bakeable(mesh), name + " can merge in distant chunks")
	var tris := 0
	var cards := false
	var points := PackedVector3Array()
	for i in mesh.get_surface_count():
		var arrays := ModelLods.arrays_of(mesh, i)
		tris += _triangles(arrays)
		if piece != "":
			points.append_array(arrays[Mesh.ARRAY_VERTEX])
			_shelf(name, piece, arrays)
		var mat := mesh.surface_get_material(i) as ShaderMaterial
		_check(mat != null, name + " uses a Zenith material")
		if mat == null:
			continue
		_check_material(mat, name)
		if mat.shader == ModelLods.LeafShader and mat.resource_name.begins_with("leafcard"):
			cards = true
			_check(_seeded(arrays), name + " has varied leaf-card seeds")
	_check(tris > 0 and tris <= 3000, "%s has %d triangles" % [name, tris])
	var leafy := name.begins_with("tree-")
	_check(mesh.get_surface_count() == (2 if leafy else 1), name + " stays within its surface budget")
	if leafy:
		_check(cards, name + " uses the pollution-aware leaf shader")
		_lods(mesh, name, tris)
	if piece != "":
		_check(ModelLods.sits_low(mesh), name + " follows the lower terrain")
		_seams(name, piece, points)


func _check_material(mat: ShaderMaterial, name: String) -> void:
	var label := name + "/" + mat.resource_name
	_check(mat.get_shader_parameter("modeller_tex") == true, label + " uses pack shading")
	for key: String in ["albedo_tex", "normal_tex", "orm_tex"]:
		var texture := mat.get_shader_parameter(key) as Texture2D
		if texture != null:
			_textures[texture] = true
		_check(mat.get_shader_parameter("use_" + key) == true and texture != null,
			label + " binds " + key)
	_check(mat.get_shader_parameter("occlusion_mode") == 1, label + " uses packed occlusion")
	if name in ROCKS:
		# The older rocks' sprite grain, laid over a material of this name, would dull their own maps.
		_check(float(mat.get_shader_parameter("nature_grain") if mat.get_shader_parameter("nature_grain") != null else 0.0) == 0.0,
			label + " keeps its own surface, no sprite grain")
	if name in ROCKS or name.begins_with("cliff-"):
		_check(mat.get_shader_parameter("wet_rock") == true, label + " responds to rain")


func _seeded(arrays: Array) -> bool:
	if not arrays[Mesh.ARRAY_TEX_UV2] is PackedVector2Array or not arrays[Mesh.ARRAY_TEX_UV] is PackedVector2Array:
		return false
	var uv: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV]
	var uv2: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV2]
	var seeds := {}
	for i in mini(uv.size(), uv2.size()):
		if uv[i].x >= -0.5:
			seeds[uv2[i].y] = true
	return seeds.size() > 1


func _triangles(arrays: Array) -> int:
	var indices: Variant = arrays[Mesh.ARRAY_INDEX]
	return (indices as PackedInt32Array).size() / 3 if indices is PackedInt32Array else (arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array).size() / 3


## Negative UVs bypass the leaf cutout and draw a solid surface. In Wilds
## only the separate crown sent to the far forest batch may contain them.
func _cutouts_only(arrays: Array) -> bool:
	var uv: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV]
	if uv.is_empty():
		return false
	for point: Vector2 in uv:
		if point.x < -0.5:
			return false
	return true


func _lods(mesh: ArrayMesh, name: String, tris: int) -> void:
	var job := ModelLods._job_for(mesh)
	_check(job != null and job.tree_cards and not job.crown.is_empty(), name + " creates a tree LOD job")
	if job == null or not job.tree_cards:
		return
	if not ClassDB.class_exists(&"ModelLodNative"):
		_check(false, "ModelLodNative required to generate levels")
		return
	job.run()
	job.run_levels()
	_check(job.levels.size() == 4, name + " has all four distance levels")
	if job.levels.is_empty():
		return
	var counts := [tris]
	for level: Array in job.levels:
		var count := 0
		for arrays: Array in level[1]:
			count += _triangles(arrays)
		_check(count > 0 and count < int(counts.back()), name + " cuts triangles at each level")
		counts.append(count)
	var shadow := (job.indices.size() + job.crown_vertices.size()) / 3
	_check(not job.indices.is_empty() and not job.crown_vertices.is_empty() and shadow < tris,
		name + " has a cheaper wood and crown shadow")
	_check(job.hull_level.is_empty(), name + " keeps shadow geometry out of the visible levels")
	for i: int in job.crown:
		_check(_cutouts_only(ModelLods.arrays_of(mesh, i)), name + " hides the far crown at full detail")
		for k in job.levels.size():
			_check(_cutouts_only(job.levels[k][1][i]), "%s hides the far crown at level %d" % [name, k + 1])
		_check(_seeded(job.levels.back()[1][i]), name + " retains cut-out leaves at the last view level")
	_far_crown(mesh, name)
	print("%s triangles by view level %s, shadow %d" % [name, counts, shadow])


func _far_crown(mesh: ArrayMesh, name: String) -> void:
	var chunks := FarChunks.new()
	chunks._bake_for(mesh)
	var bake: FarChunks.Bake = FarChunks._bakes[mesh]
	chunks.free()
	FarChunks._bakes.erase(mesh)
	_check(bake.crown_surfaces.size() == 1, name + " supplies a single indexed canopy")
	if bake.crown_surfaces.is_empty():
		return
	var src: Array = bake.crown_surfaces[0]
	var uv: PackedVector2Array = src[7]
	var card := false
	var bounds := AABB()
	var first := true
	for index: int in src[4]:
		card = card or uv[index].x >= -0.5
		var vertex: Vector3 = src[0][index]
		bounds = AABB(vertex, Vector3.ZERO) if first else bounds.expand(vertex)
		first = false
	_check(not card and not first, name + " uses solid canopy geometry for distant batches")
	bake.run()
	_trunk(name, bake.verts, bake.indices, bounds)
	if not bake.coarse_indices.is_empty():
		_trunk(name + " coarse", bake.coarse_verts, bake.coarse_indices, bounds)
	var faces := bake.crown_indices.size() / 3
	_check(faces > 0 and faces <= 200, "%s far canopy has %d faces" % [name, faces])
	var colours := {}
	var merged := AABB()
	for k in bake.crown_verts.size():
		var v := bake.crown_verts[k]
		merged = AABB(v, Vector3.ZERO) if k == 0 else merged.expand(v)
		colours[bake.crown_colors[k].to_rgba32()] = true
	_check(colours.size() >= 12, name + " retains varied canopy colour")
	for axis in 3:
		_check(merged.size[axis] >= bounds.size[axis] * 0.82, name + " retains its canopy extent")


func _trunk(name: String, vertices: PackedVector3Array, indices: PackedInt32Array, bounds: AABB) -> void:
	var foot := INF
	var tip := -INF
	for index: int in indices:
		foot = minf(foot, vertices[index].y)
		tip = maxf(tip, vertices[index].y)
	_check(foot < 0.1 and tip > bounds.position.y + bounds.size.y * 0.5,
		name + " keeps a grounded trunk reaching into the crown")


func _shelf(name: String, piece: String, arrays: Array) -> void:
	# At y = 2 the cliff seat reaches the high terrace. Check the actual triangle
	# coverage behind the crest, including both turns and the run into each tip.
	var vertices: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var indices: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
	var misses := 0
	for i in range(1, 10):
		var t := i / 10.0
		var line := Vector2(4.0 * t - 2.0, 0.0)
		var up := Vector2.UP
		var rise := 1.0
		if piece in ["outer", "inner"]:
			var turn := 1.0 if piece == "inner" else -1.0
			up = up.rotated(turn * t * PI * 0.5)
			line = Vector2(-2.0, 2.0 * turn) + up * (2.0 * turn)
		elif piece in ["entrance", "exit"]:
			line.x = 3.0 * t - (1.0 if piece == "entrance" else 2.0)
			rise = smoothstep(0.0, 0.72, t if piece == "entrance" else 1.0 - t)
		for depth: float in [0.45, 1.0, 1.55]:
			var p := line + up * depth * (0.24 + 0.76 * rise)
			var ray := Vector3(p.x, 3.5, p.y)
			var covered := false
			for k in range(0, indices.size(), 3):
				var hit: Variant = Geometry3D.ray_intersects_triangle(ray, Vector3.DOWN,
					vertices[indices[k]], vertices[indices[k + 1]], vertices[indices[k + 2]])
				if hit != null and (hit as Vector3).y >= 2.0 * rise - 0.035:
					covered = true
					break
			if not covered:
				misses += 1
	_check(misses == 0, "%s has %d exposed uphill shelf samples" % [name, misses])


func _seams(name: String, piece: String, points: PackedVector3Array) -> void:
	# Connected edge plane normal, then the direction pointing towards the exposed rock face.
	var edges := []
	if piece != "entrance":
		edges.append([Vector3.LEFT, Vector3.BACK])
	match piece:
		"sides", "entrance": edges.append([Vector3.RIGHT, Vector3.BACK])
		"outer": edges.append([Vector3.FORWARD, Vector3.RIGHT])
		"inner": edges.append([Vector3.BACK, Vector3.LEFT])
	for edge: Array in edges:
		var section := {}
		var overshoot := 0.0
		for point: Vector3 in points:
			var d := point.dot(edge[0]) - 2.0
			overshoot = maxf(overshoot, d)
			if absf(d) < 0.002:
				section[Vector2i(roundi(point.dot(edge[1]) * 1000), roundi(point.y * 1000))] = true
		if _canonical.is_empty():
			_canonical = section
		_check(section.size() == 15 and section == _canonical and overshoot < 0.005,
			"%s matches the common cliff profile at %s" % [name, edge[0]])
		_joints += 1
