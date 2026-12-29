extends SceneTree
## Verify the pack, terrain materials and native mesh agree on exposed paving edges.
## No save is needed. Temporary swatches stand in for paving if Factorio isn't installed.

const TestEnv := preload("res://tests/test_env.gd")
const TerrainTextures := preload("res://scripts/world/terrain_textures.gd")
const TerrainMesher := preload("res://scripts/world/terrain_mesher.gd")
const Visuals := preload("res://scripts/world/visuals.gd")
const ModelPacks := preload("res://scripts/world/model_packs.gd")
const ItemIcons := preload("res://scripts/world/item_icons.gd")
const JobPool := preload("res://scripts/world/job_pool.gd")
const SIZE := TerrainMesher.SIZE
const TILES := ["stone-path", "concrete", "refined-concrete", "hazard-concrete-left",
	"refined-hazard-concrete-right", "grass-1", "dirt-2", "sand-1"]

var _fails := 0
var _checks := 0


func _check(ok: bool, what: String) -> void:
	_checks += 1
	if not ok:
		_fails += 1
		print("FAIL ", what)


func _initialize() -> void:
	TestEnv.isolate("paving-relief")
	var packs := _test_pack()
	# Placeholders off: the rest of the paving is the install's, or the swatches here.
	ModelPacks.use(packs + ModelPacks.ordered(ModelPacks.builtin_packs(), [], [ModelPacks.LAST_ID]))
	ModelPacks.set_tiles_on(true)  # off by default
	TerrainTextures.disabled = false
	var gfx := _load_tiles()
	if gfx.size() == TILES.size():
		_check_materials(gfx)
		_check_masks(gfx)
	TerrainTextures.finish_all()
	TerrainTextures._reload_all()
	JobPool.quit()
	TestEnv.clean()
	print("PAVING RELIEF: %d checks, %d failed" % [_checks, _fails])
	quit(1 if _fails else 0)


func _test_pack() -> Array:
	var root_dir := ProjectSettings.globalize_path("user://paving-test")
	var folder := root_dir.path_join("Ground")
	DirAccess.make_dir_recursive_absolute(folder.path_join("tiles"))
	var spec := {"grass-1": {"paving_edge": true}, "dirt-2": {"paving_edge": true}}
	var manifest := FileAccess.open(folder.path_join("pack.json"), FileAccess.WRITE)
	manifest.store_string(JSON.stringify({"name": "Ground", "tiles": spec}))
	manifest.close()
	var use_install := ItemIcons.factorio_data_dir() != ""
	var image := Image.create_empty(64, 64, false, Image.FORMAT_RGBA8)
	image.fill(Color(0.3, 0.4, 0.2))
	for tile: String in TILES:
		if use_install and TerrainTextures.PAVING_RISE.has(tile):
			continue
		_check(image.save_png(folder.path_join("tiles/%s.png" % tile)) == OK, tile + " swatch")
	print("Paving from ", "local install" if use_install else "temporary swatches")
	return ModelPacks.scan(root_dir)


func _load_tiles() -> Array:
	for tile: String in TILES:
		TerrainTextures.lookup(tile)
	TerrainTextures.finish_all()
	var gfx := []
	for tile: String in TILES:
		var g := TerrainTextures.peek(tile)
		_check(g != null and g.layer >= 0, tile + " has a texture layer")
		if g != null and g.layer >= 0:
			gfx.append(g)
	return gfx


func _check_materials(gfx: Array) -> void:
	var params: PackedVector4Array = Visuals.terrain_material().get_shader_parameter(&"tile_depth_src")
	var shore: PackedVector4Array = Visuals.terrain_shore_material().get_shader_parameter(&"tile_depth_src")
	_check(params == shore, "same edge rules on coasts and interior tiles")
	for id in TILES.size():
		var g: TerrainTextures.TileGfx = gfx[id]
		var v := params[g.layer]
		_check((v.w > 0.5) == (id == 5 or id == 6), TILES[id] + " opt-in flag")
		_check((v.z > 0.0) == (id < 5), TILES[id] + " side thickness")
	_check(params[gfx[3].layer].z == params[gfx[1].layer].z and params[gfx[4].layer].z == params[gfx[2].layer].z,
		"painted and ordinary slabs have equal thickness")
	_check(int(params[gfx[3].layer].x) == gfx[1].layer + 1 and int(params[gfx[4].layer].x) == gfx[2].layer + 1,
		"painted slabs use unpainted height and edge textures")


func _neighbours(mesh: TerrainMesher.TerrainSurface, x: int, y: int) -> int:
	var index := (y * SIZE + x) * 16
	var both := int(mesh.custom0[index + 3])
	return (both | (both >> 8)) & 255


func _border(mesh: TerrainMesher.TerrainSurface, x: int, y: int) -> int:
	return int(mesh.custom0[(y * SIZE + x) * 16 + 3]) >> 16


func _check_masks(gfx: Array) -> void:
	var job := TerrainMesher.new()
	job.coord = Vector2i(-2, -1)
	job.textured = true
	job.gfx_of = gfx
	job.colors.resize(gfx.size())
	job.colors.fill(Color.WHITE)
	job.kind_of.resize(gfx.size())
	job.tile_ids.resize(SIZE * SIZE)
	job.tile_ids.fill(0)
	job.tile_ids[16 * SIZE + 16] = 1
	job.tile_ids[16 * SIZE + 17] = 5
	job.tile_ids[17 * SIZE + 16] = 6
	job.tile_ids[15 * SIZE + 16] = 2
	job.tile_ids[16 * SIZE + 15] = 3
	job.tile_ids[9 * SIZE + 9] = 5
	job.tile_ids[3 * SIZE + 3] = 2
	job.tile_ids[3 * SIZE + 4] = 4
	job.tile_ids[4 * SIZE + 3] = 1
	job.tile_ids[4 * SIZE + 4] = 3
	job.tile_ids[0] = 1
	for i in 9:
		var chunk := PackedInt32Array()
		chunk.resize(SIZE * SIZE)
		chunk.fill(5)
		job.around.append(job.tile_ids if i == 4 else chunk)
	job.run()
	_check(job.land.verts.size() == SIZE * SIZE * 4 and job.land.indices.size() == SIZE * SIZE * 6,
		"no extra geometry")
	if job.land.custom0.size() < SIZE * SIZE * 16:
		_check(false, "native textured tile masks missing")
		return
	_check(_neighbours(job.land, 16, 16) == 5, "two soil types expose east and south only")
	_check((_border(job.land, 16, 16) & 15) == 5, "no curb to paint or the higher floor")
	_check((_border(job.land, 3, 3) & 15) == 14 and (_border(job.land, 4, 3) & 15) == 13,
		"only refined owns the shared curb and its paint stays flush")
	_check((_border(job.land, 3, 4) & 15) == 6 and (_border(job.land, 4, 4) & 15) == 5,
		"concrete borders the path without soil spread")
	_check(_border(job.land, 0, 0) == 255 and _border(job.land, 1, 0) == (8 | 64 | 128),
		"brick borders soil across the north chunk edge without duplicating the concrete curb")
	_check(_border(job.land, 31, 31) == (1 | 4 | 16 | 32 | 64),
		"brick corner reads east, south and diagonal padding across chunk seams")
	_check(_border(job.land, 3, 5) == 0 and _border(job.land, 8, 7) == 0,
		"no brick curb against higher concrete or other bricks")
	_check(_border(job.land, 8, 8) == 16 and _border(job.land, 10, 8) == 32
		and _border(job.land, 8, 10) == 64 and _border(job.land, 10, 10) == 128,
		"exposed brick corners around one soil tile")
	_check((_neighbours(job.land, 15, 16) & 15) == 0, "no step between path, concrete and hazard paint")
	_check((_neighbours(job.land, 0, 0) & 15) == 10 and (_neighbours(job.land, 31, 31) & 15) == 5,
		"all four chunk boundaries")
	_check(_neighbours(job.land, 8, 8) == 16 and _neighbours(job.land, 10, 8) == 32
		and _neighbours(job.land, 8, 10) == 64 and _neighbours(job.land, 10, 10) == 128,
		"diagonal-only soil for all four inside corners")
	_check(_neighbours(job.land, 9, 9) == 0, "paving cannot spread over soil")
	_check(job.land.custom1[(16 * SIZE + 16) * 16 + 2] == 1.0, "native floor flag intact")
	var no_edges := TerrainMesher._pack_gfx([gfx[0], gfx[1], gfx[7]])
	_check(no_edges.gfx_priority[0] == gfx[0].priority and no_edges.gfx_priority[1] == gfx[1].priority,
		"no opted-in soil preserves the original native priorities")
	# An authored cobble height field can finish a row of stones on the concrete
	# side of the joint. It must never spread onto soil, or between two slabs.
	gfx[0].relief_depth = 0.043
	gfx[1].relief_depth = 0.036
	gfx[3].relief_depth = 0.036
	var joint := TerrainMesher._pack_gfx(gfx)
	_check(joint.gfx_path_layer == gfx[0].layer and joint.gfx_spills[0] == 0 and joint.gfx_spills[1] == 0,
		"path and concrete keep the native floor classification")
	_check(joint.gfx_priority[1] < joint.gfx_priority[0] and joint.gfx_priority[0] < joint.gfx_priority[5],
		"cobbles stop at soil")
	var joined := TerrainMesher.new()
	joined.coord = job.coord
	joined.textured = true
	joined.gfx_of = gfx
	joined.colors = job.colors
	joined.kind_of = job.kind_of
	joined.tile_ids = job.tile_ids
	joined.around = job.around
	joined.run()
	_check((_neighbours(joined.land, 15, 16) & 15) == 14, "slab sees path to west, south and north")
	_check(_neighbours(joined.land, 9, 9) == 0, "no floor layer on soil with path relief")
	_check(_neighbours(joined.land, 13, 16) == 0, "no artificial seams across the path")
	_check(joined.land.custom1[(16 * SIZE + 13) * 16 + 2] == 1.0, "no grass over the path at a paving joint")
	gfx[0].relief_depth = 0.0
	gfx[1].relief_depth = 0.0
	gfx[3].relief_depth = 0.0
	# Read the first top quad only. Banks against void change subsequent vertex offsets.
	var rim := TerrainMesher.new()
	rim.textured = true
	rim.gfx_of = gfx
	rim.colors = job.colors
	rim.kind_of = job.kind_of.duplicate()
	rim.kind_of[7] = 2  # stand-in for void
	rim.tile_ids.resize(SIZE * SIZE)
	for i in 9:
		var pad := rim.tile_ids.duplicate()
		pad.fill(7 if i == 3 or i == 0 else 0)
		rim.around.append(pad)
	rim.around[1][(SIZE - 1) * SIZE] = 5
	rim.run()
	_check(_border(rim.land, 0, 0) == 8, "brick borders north soil but never adjacent void")
