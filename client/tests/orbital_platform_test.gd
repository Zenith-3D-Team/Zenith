extends SceneTree
## Exercise both model sources (model-packs/foundry and Placeholders) and the platform's deck, stock and
## Placeholders' own (Settings > Ground textures from model packs), in isolation.
const TestEnv := preload("res://tests/test_env.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const JobPool := preload("res://scripts/world/job_pool.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const ModelPacks := preload("res://scripts/world/model_packs.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const ModelLods := preload("res://scripts/world/model_lods.gd")
const FarChunks := preload("res://scripts/world/far_chunks.gd")
const Anim := preload("res://scripts/world/anim.gd")
const TerrainTextures := preload("res://scripts/world/terrain_textures.gd")
const TerrainMesher := preload("res://scripts/world/terrain_mesher.gd")
const Visuals := preload("res://scripts/world/visuals.gd")
const FOUNDATION := "space-platform-foundation"
var failures := 0
var checks := 0
var fx: GDScript


func _check(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		print("FAIL ", what)
		failures += 1


func _initialize() -> void:
	TestEnv.isolate("orbital-platform")
	_run.call_deferred()


func _run() -> void:
	NativeLibrary.ensure()
	fx = load("res://scripts/fx/fx.gd")  # Bridge is available after autoload initialization.
	Settings.set_value("graphics", "look_packs", true, false)
	ModelPacks.configure(ProjectSettings.globalize_path("res://../model-packs").simplify_path(), [], [])
	ModelPacks.wait()
	_check(ModelPacks.tile_source(FOUNDATION).is_empty(), "ground textures off: the stock foundation")
	if not preload("res://scripts/world/item_icons.gd").factorio_data_dir().is_empty():
		TerrainTextures.lookup(FOUNDATION)
		TerrainTextures.finish_all()
		var original := TerrainTextures.peek(FOUNDATION)
		if original != null and original.layer >= 0:
			var stock: PackedVector4Array = Visuals.terrain_material().get_shader_parameter(&"tile_depth_src")
			_check(stock[original.layer].w == -2.0, "stock steel keeps its original image with a mechanical rim")
			_rim(original)
	ModelPacks.set_tiles_on(true)
	_check(ModelPacks.tile_pack(FOUNDATION).get("id") == ModelPacks.LAST_ID, "ground textures on: Placeholders' deck")
	_deck()
	_check(not fx._model_emits("thruster", {}), "cold FX scan keeps fallback without loading a model")
	_check(Anim.state_source("thruster") == Anim.STATE_REPORTED, "uses reported working state")
	for pack: String in ["", "builtin:placeholders"]:
		var extra := {} if pack == "" else {ModelLibrary.PACK_KEY: pack}
		for proto: String in ["thruster", "space-platform-hub", "cargo-bay"]:
			var mesh := ModelLibrary.mesh_for_entity(proto, proto, extra) as ArrayMesh
			for i in 180:
				if mesh != null:
					break
				await process_frame
				ModelLibrary.poll()
				mesh = ModelLibrary.mesh_for_entity(proto, proto, extra) as ArrayMesh
			_check(mesh != null, proto + " loads from " + pack)
			if mesh == null:
				continue
			var parts := ModelLibrary.parts_for_entity(proto, proto, extra)
			if proto == "thruster":
				_engine(mesh, parts, extra)
			else:
				# (the hub: the upper lid and the two lower lids; the Placeholders hub also folds the front half of its
				# collar away, which another pack's hub, the default where one is installed, need not)
				var collar := parts.any(func(p) -> bool: return p.kind == "lid_hub_front")
				var want := (4 if collar else 3) if proto == "space-platform-hub" else 1
				_check(parts.size() == want and (collar or pack == "" or proto != "space-platform-hub"), proto + " doors")
	JobPool.quit()
	TestEnv.clean()
	print("ORBITAL PLATFORM: %d checks, %d failed" % [checks, failures])
	quit(1 if failures else 0)


func _deck() -> void:
	var source := ModelPacks.tile_source(FOUNDATION)
	var maps: Dictionary = source.get("maps", {})
	_check(maps.has_all(["normal", "roughness", "height"]), "deck material maps")
	TerrainTextures.lookup(FOUNDATION)
	TerrainTextures.finish_all()
	var tile := TerrainTextures.peek(FOUNDATION)
	_check(tile != null and tile.layer >= 0, "deck uploaded")
	if tile != null and tile.layer >= 0:
		var mat := Visuals.terrain_material()
		_check(not mat.shader.get_shader_uniform_list().is_empty(), "terrain shader compiled")
		var depth: PackedVector4Array = mat.get_shader_parameter(&"tile_depth")
		var params: PackedVector4Array = mat.get_shader_parameter(&"tile_depth_src")
		_check(is_equal_approx(depth[tile.layer].x, -0.035), "deck uses continuous height")
		_check(params[tile.layer].w == -2.0, "exposed void edges have girders")
		_rim(tile)


func _rim(tile: TerrainTextures.TileGfx) -> void:
	# All four neighbours are in the chunk, then move one across its east seam.
	for edge in [false, true]:
		var job := TerrainMesher.new()
		job.gfx_of = [tile, null]
		job.kind_of = PackedByteArray([0, 2])
		job.colors = PackedColorArray([Color.WHITE, Color.BLACK])
		job.textured = true
		job.coord = Vector2i(-3, 1)
		job.tile_ids.resize(1024)
		job.tile_ids.fill(1)
		var x := 31 if edge else 15
		job.tile_ids[16 * 32 + x] = 0
		for i in 9:
			var neighbour := job.tile_ids.duplicate()
			if edge and i == 5:
				neighbour[16 * 32] = 0
			job.around.append(neighbour)
		job.run()
		var arrays := job.land.arrays()
		var points: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		var normals: PackedVector3Array = arrays[Mesh.ARRAY_NORMAL]
		var kinds: PackedFloat32Array = arrays[Mesh.ARRAY_CUSTOM0]
		var exposed := 3 if edge else 4
		var seen := {}
		var fits := true
		var clockwise := true
		for i in points.size():
			if kinds[i * 4] != -2.0:
				continue
			var p := points[i] - Vector3(32 * job.coord.x + x + 0.5, 0.0, 32 * job.coord.y + 16.5)
			fits = fits and p.y < 0.0 and p.y >= -1.5
			if i % 4 == 0:
				var face := (points[i + 1] - points[i]).cross(points[i + 2] - points[i])
				clockwise = clockwise and face.dot(normals[i]) < 0.0
			if absf(p.x) > 0.501 or absf(p.z) > 0.501:
				seen[Vector2i(roundi(p.x), roundi(p.z))] = true
		_check(fits, "machinery stays below the deck")
		_check(clockwise, "rim quad winding agrees with its lighting normal")
		_check(seen.size() == exposed and seen.has(Vector2i.RIGHT) != edge, "hardware only faces exposed void")
		_check(points.size() <= 4 + exposed * 52, "rim vertex budget")


func _level_exhaust(mesh: ArrayMesh, index: int) -> void:
	# Each ring duplicates its UV seam. Use opposite bounds to find its centre.
	var points: PackedVector3Array = mesh.surface_get_arrays(index)[Mesh.ARRAY_VERTEX]
	var rings := {}
	for point in points:
		var station := roundi(point.z * 1000.0)
		var bounds: AABB = rings.get(station, AABB(point, Vector3.ZERO))
		rings[station] = bounds.expand(point)
	var level := true
	for ring: AABB in rings.values():
		var centre := ring.get_center()
		level = level and Vector2(centre.x, centre.y + 0.25).length() < 0.001
	_check(rings.size() > 2 and level, "all exhaust rings stay centred on the horizontal nozzle axis")


func _engine(mesh: ArrayMesh, parts: Array, extra: Dictionary) -> void:
	for part: ModelLibrary.AnimPart in parts:
		Anim.setup_part(part)
	_check(fx._model_emits("thruster", extra) and ModelLibrary.glows(mesh), "no duplicate sparks")
	_check(parts.size() == 2 and parts[0].rate * parts[1].rate < 0.0, "counter-rotating pumps")
	_check(mesh.get_aabb().end.z > 17.0 and ModelLibrary._model_top(mesh, parts, {}) < 2.0,
		"culling includes exhaust but HUD stays over engine")
	_check(ModelLibrary.body_box(mesh).size.z < 8.2, "preview frames the machinery")
	var job := ModelLods._job_for(mesh)
	_check(job != null and job.exhaust.size() == 1, "one dedicated exhaust surface")
	if job == null or job.exhaust.is_empty():
		return
	var index := int(job.exhaust.keys()[0])
	_level_exhaust(mesh, index)
	var mat := mesh.surface_get_material(index) as ShaderMaterial
	_check(not mat.shader.get_shader_uniform_list().is_empty(), "plume shader compiled")
	var smoke := mat.next_pass as ShaderMaterial
	_check(smoke != null and smoke.shader == ModelLibrary.ThrusterSmokeShader
		and not smoke.shader.get_shader_uniform_list().is_empty(), "smoke shares the animated exhaust surface")
	_check(mesh.custom_aabb.end.z >= 35.0 and mesh.custom_aabb.encloses(mesh.get_aabb()),
		"renderer keeps the full smoke trail visible beyond the flame")
	_check(FarChunks._surface_params(mat).is_empty(), "far chunks never bake a solid plume")
	job.view_lods = true
	job.run()
	var end_z := -INF
	for v: Vector3 in job.vertices:
		end_z = maxf(end_z, v.z)
	_check(end_z > 4.0 and end_z < 6.0, "shadow ends at the bell")
	_check(job.surface_lods.size() == mesh.get_surface_count() and job.surface_lods[index].is_empty(),
		"LOD preserves the plume profile")
