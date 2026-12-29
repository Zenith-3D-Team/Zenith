extends SceneTree
## Unit, parity, thread-safety, and performance tests for TerrainMesher + TerrainMesherNative.
##   godot --headless --audio-driver Dummy --path client --log-file <abs>/godot.log -s res://tests/terrain_mesher_native_test.gd

const NativeLibrary := preload("res://scripts/native_library.gd")
const TerrainMesher := preload("res://scripts/world/terrain_mesher.gd")
const TerrainTextures := preload("res://scripts/world/terrain_textures.gd")

const SIZE := 32

var fails := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_exists(&"TerrainMesherNative"):
		print("FAIL: TerrainMesherNative not loaded")
		quit(1)
		return
	TerrainMesher.shore_fill = false  # --shore-line=old: the coast in the land tiles (shore_line_test.gd has the new one)
	_test_textured_chunk_and_slots_parity()
	_test_untextured_chunk_and_missing()
	_test_coast_shore_split()
	_test_shore_bank_peninsula_and_subdiv()
	_test_multi_water_blend()
	_test_void_and_unknown_banks()
	_test_spreading_transitions()
	_test_coarse()
	_test_silo_holes()
	_test_slots_caching_and_threads()
	_test_benchmark()
	_cap_tests()
	print("TERRAIN MESHER NATIVE FAILS: %d" % fails)
	quit(1 if fails > 0 else 0)


func _make_tile_gfx(tname: String, layer: int, prio: int, spills: bool, is_water: bool,
		surface: float, mat_size := Vector2i.ZERO, mat_count := 0, sizes := []) -> TerrainTextures.TileGfx:
	var g := TerrainTextures.TileGfx.new()
	g.name = tname
	g.name_hash = tname.hash()
	g.layer = layer
	g.priority = prio
	g.spills = spills
	g.water = is_water
	g.surface = surface
	g.material = mat_size
	g.material_count = mat_count
	g.sizes = sizes
	return g


func _uniform_blocks_gd(tile_ids: PackedInt32Array) -> Dictionary:
	var out := {}
	for s: int in [2, 4, 8]:
		var n := SIZE / s
		var flags := PackedByteArray()
		flags.resize(n * n)
		for by in n:
			for bx in n:
				var first := tile_ids[by * s * SIZE + bx * s]
				var same := 1
				for y in range(by * s, by * s + s):
					for x in range(bx * s, bx * s + s):
						if tile_ids[y * SIZE + x] != first:
							same = 0
							break
					if same == 0:
						break
				flags[by * n + bx] = same
		out[s] = flags
	return out


func _same_grid(ids: PackedInt32Array) -> Array[PackedInt32Array]:
	var arr: Array[PackedInt32Array] = []
	for _i in 9:
		arr.append(ids)
	return arr


func _test_textured_chunk_and_slots_parity() -> void:
	var cum4 := PackedFloat32Array([1.0, 2.0, 4.0, 5.0])
	var cum2 := PackedFloat32Array([1.0, 3.0])
	var cum1 := PackedFloat32Array([1.0, 2.0, 3.0, 4.0])
	var g_grass := _make_tile_gfx("grass-1", 2, 10, true, false, TerrainTextures.NATURAL_CODE,
		Vector2i.ZERO, 0, [[4, 0.55, cum4, 4], [2, 0.5, cum2, 2], [1, 1.0, cum1, 4]])
	var g_concrete := _make_tile_gfx("concrete", 5, 20, false, false, 90.10,
		Vector2i(8, 8), 4, [])
	var ids := PackedInt32Array()
	ids.resize(SIZE * SIZE)
	for y in SIZE:
		for x in SIZE:
			ids[y * SIZE + x] = 1 if (x >= 16 and x < 24 and y >= 8 and y < 24) else 0
	var job := TerrainMesher.new()
	job.coord = Vector2i(-2, 3)
	job.tile_ids = ids
	job.around = _same_grid(ids)
	job.colors = PackedColorArray([Color.DARK_GREEN, Color.GRAY])
	job.kind_of = PackedByteArray([0, 0])
	job.gfx_of = [g_grass, g_concrete]
	job.textured = true
	job.run()

	check(job.missing.is_empty(), "textured chunk has no missing ids")
	check(job.land.has_faces() and not job.shore.has_faces() and not job.water.has_faces(),
		"all-land textured chunk populates only land surface")
	check(job.land.verts.size() == SIZE * SIZE * 4 and job.land.indices.size() == SIZE * SIZE * 6,
		"all-land chunk emits 1024 quads (%d verts)" % job.land.verts.size())

	# Bit-for-bit slot() parity with TerrainTextures.TileGfx.slot()
	var u := _uniform_blocks_gd(ids)
	var slot_matches := true
	var uv_matches := true
	var slot_uv := TerrainTextures.slot_uv()
	for i in SIZE * SIZE:
		var tx := i % SIZE
		var ty := i / SIZE
		var g: TerrainTextures.TileGfx = job.gfx_of[ids[i]]
		var expected_v := g.slot(job.coord.x * SIZE + tx, job.coord.y * SIZE + ty, tx, ty, u)
		var expected_slot := expected_v.x + 64 * expected_v.y
		if job.slots[i] != expected_slot:
			slot_matches = false
			break
		var expected_uv := Vector2(expected_v.x, expected_v.y) * slot_uv
		if not job.land.uvs[i * 4].is_equal_approx(expected_uv):
			uv_matches = false
			break
	check(slot_matches, "C++ TileGfx.slot() matches GDScript bit-for-bit for template + material tiles")
	check(uv_matches, "land quad UVs match computed slot coordinates")
	# Check floor flag (CUSTOM1.z) and surface_code (CUSTOM1.w)
	var grass_idx := 0
	var conc_idx := 8 * SIZE + 16
	check(job.land.colors[grass_idx * 4] == Color.WHITE
		and is_zero_approx(job.land.custom1[grass_idx * 16 + 2])
		and is_equal_approx(job.land.custom1[grass_idx * 16 + 3], TerrainTextures.NATURAL_CODE),
		"natural textured tile has white color, floor=0, natural surface code")
	check(is_equal_approx(job.land.custom1[conc_idx * 16 + 2], 1.0)
		and is_equal_approx(job.land.custom1[conc_idx * 16 + 3], 90.10),
		"artificial concrete tile has floor=1 and custom surface code")


func _test_untextured_chunk_and_missing() -> void:
	var ids := PackedInt32Array()
	ids.resize(SIZE * SIZE)
	ids.fill(0)
	ids[10] = 2  # missing inside chunk
	var north := ids.duplicate()
	north[31 * SIZE + 5] = 3  # missing in border only
	var around: Array[PackedInt32Array] = []
	for i in 9:
		around.append(north if i == 1 else ids)
	var g0 := _make_tile_gfx("plain-0", -1, 0, false, false, 95.05)  # present but layer=-1 -> NOT missing
	var job := TerrainMesher.new()
	job.coord = Vector2i(1, -1)
	job.tile_ids = ids
	job.around = around
	job.colors = PackedColorArray([Color(0.4, 0.6, 0.2), Color.BLUE, Color.RED, Color.YELLOW])
	job.kind_of = PackedByteArray([0, 1, 0, 0])
	job.gfx_of = [g0, null, null]  # id 3 is past end of gfx_of
	job.textured = false
	job.run()

	check(job.missing == PackedInt32Array([3, 2]),
		"missing reports border id 3 before interior id 2 without reporting layer=-1 present id 0 (%s)" % [job.missing])
	# Check untextured per-tile shade on tile (0, 0)
	var h := hash(Vector2i(1 * SIZE, -1 * SIZE))
	var shade := 0.94 + 0.06 * float(h % 100) / 100.0
	var expected_col := Color(0.4 * shade, 0.6 * shade, 0.2 * shade)
	check(job.land.colors[0].is_equal_approx(expected_col),
		"untextured tile uses deterministic hash(Vector2i) shade")


func _test_coast_shore_split() -> void:
	var was := TerrainMesher.shore_split
	var was_old := TerrainMesher.shore_bank_old
	var g_land := _make_tile_gfx("grass", 0, 5, true, false, 95.05)
	var g_water := _make_tile_gfx("water", 1, 0, false, true, 95.05)
	var ids := PackedInt32Array()
	ids.resize(SIZE * SIZE)
	for i in SIZE * SIZE:
		ids[i] = 1 if (i % SIZE) >= 16 else 0

	TerrainMesher.shore_split = true
	TerrainMesher.shore_bank_old = false
	var split_job := TerrainMesher.new()
	split_job.tile_ids = ids
	split_job.around = _same_grid(ids)
	split_job.colors = PackedColorArray([Color.DARK_GREEN, Color.DARK_BLUE])
	split_job.kind_of = PackedByteArray([0, 1])
	split_job.gfx_of = [g_land, g_water]
	split_job.textured = true
	split_job.run()

	# Two coasts: col 15|16 and col 31|0 (wraps in _same_grid) -> per row: 81 top + 81 under + 4 over = 166 verts
	var wet_tile_verts := (TerrainMesher.SHORE_SUBDIV + 1) * (TerrainMesher.SHORE_SUBDIV + 1)
	check(split_job.shore.has_faces() and split_job.shore.verts.size() == 2 * SIZE * (wet_tile_verts * 2 + 4),
		"shore_split=true puts subdivided coast top + under + over quads in shore (%d)" % split_job.shore.verts.size())
	check(split_job.land.verts.size() == 14 * SIZE * 4,
		"shore_split=true keeps 14 interior land columns in land (%d)" % split_job.land.verts.size())
	check(split_job.water.verts.size() == (16 * SIZE + 2 * SIZE) * 4,
		"water holds water tiles plus under-coast water quads (%d)" % split_job.water.verts.size())

	TerrainMesher.shore_bank_old = true
	var old_bank_job := TerrainMesher.new()
	old_bank_job.tile_ids = ids
	old_bank_job.around = _same_grid(ids)
	old_bank_job.colors = split_job.colors
	old_bank_job.kind_of = split_job.kind_of
	old_bank_job.gfx_of = split_job.gfx_of
	old_bank_job.textured = true
	old_bank_job.run()
	check(old_bank_job.shore.verts.size() == 2 * SIZE * 3 * 4,
		"shore_bank_old=true emits 3 single quads per coast tile (%d)" % old_bank_job.shore.verts.size())
	TerrainMesher.shore_bank_old = false

	# Check shore_corners foam alpha: col 16 touches land (left corners = 1.0, right corners = 0.0), col 20 has 0.0
	var found_foam := false
	var found_deep := false
	for i in range(0, split_job.water.verts.size(), 4):
		var vx := split_job.water.verts[i].x
		if is_equal_approx(vx, 16.0):
			found_foam = found_foam or (is_equal_approx(split_job.water.colors[i].a, 1.0)
				and is_zero_approx(split_job.water.colors[i + 1].a))
		elif is_equal_approx(vx, 20.0):
			found_deep = found_deep or is_zero_approx(split_job.water.colors[i].a)
	check(found_foam and found_deep, "water shore_corners alpha is 1.0 touching land and 0.0 offshore")
	# The land beside each water tile, for the foam and shade along the shore.
	var beside := 0
	var alone := 0
	for i in range(0, split_job.water.verts.size(), 4):
		if split_job.water.custom1[i * 4] > 0.0:
			beside += 1 if is_equal_approx(split_job.water.custom1[i * 4 + 1], float(g_land.layer)) else -100000
		else:
			alone += 1
	check(beside > 0 and alone > 0, "water tiles know the land beside them and its layer: %d, %d without" % [beside, alone])

	TerrainMesher.shore_split = false
	var merged_job := TerrainMesher.new()
	merged_job.tile_ids = ids
	merged_job.around = _same_grid(ids)
	merged_job.colors = PackedColorArray([Color.DARK_GREEN, Color.DARK_BLUE])
	merged_job.kind_of = PackedByteArray([0, 1])
	merged_job.gfx_of = [g_land, g_water]
	merged_job.textured = true
	merged_job.run()

	check(not merged_job.shore.has_faces(), "shore_split=false leaves shore empty")
	check(merged_job.land.verts.size() == split_job.land.verts.size() + split_job.shore.verts.size(),
		"shore_split=false merges coast quads into land")
	TerrainMesher.shore_split = was
	TerrainMesher.shore_bank_old = was_old


func _test_shore_bank_peninsula_and_subdiv() -> void:
	var was_old := TerrainMesher.shore_bank_old
	var was_split := TerrainMesher.shore_split
	TerrainMesher.shore_bank_old = false
	TerrainMesher.shore_split = true
	var g_land := _make_tile_gfx("grass", 0, 5, true, false, 95.05)
	var g_water := _make_tile_gfx("water", 1, 0, false, true, 95.05)
	# All water except a 1-tile island at (10, 10) and a 1-tile E-W peninsula/bridge at y=20, x=1..8
	var ids := PackedInt32Array()
	ids.resize(SIZE * SIZE)
	ids.fill(1)
	ids[10 * SIZE + 10] = 0
	for bx in range(1, 9):
		ids[20 * SIZE + bx] = 0
	var job := TerrainMesher.new()
	job.tile_ids = ids
	job.around = _same_grid(ids)
	job.colors = PackedColorArray([Color.DARK_GREEN, Color.DARK_BLUE])
	job.kind_of = PackedByteArray([0, 1])
	job.gfx_of = [g_land, g_water]
	job.textured = true
	job.run()

	var grid_verts := (TerrainMesher.SHORE_SUBDIV + 1) * (TerrainMesher.SHORE_SUBDIV + 1)
	var island_top_center := false
	var island_under_center := false
	var bridge_top_center := false
	var bad_winding := 0
	for vi in job.shore.verts.size():
		var v := job.shore.verts[vi]
		var kind := job.shore.custom1[vi * 4 + 1]
		if v.is_equal_approx(Vector3(10.5, 0.0, 10.5)) and is_zero_approx(kind):
			island_top_center = true
		if Vector2(v.x, v.z).is_equal_approx(Vector2(10.5, 10.5)) and is_equal_approx(kind, TerrainMesher.SHELF_UNDER_LAND):
			island_under_center = true
		if v.is_equal_approx(Vector3(5.5, 0.0, 20.5)) and is_zero_approx(kind):
			bridge_top_center = true
	for ti in range(0, job.shore.indices.size(), 3):
		var a := job.shore.verts[job.shore.indices[ti]]
		var b := job.shore.verts[job.shore.indices[ti + 1]]
		var c := job.shore.verts[job.shore.indices[ti + 2]]
		var cross_y := (b.x - a.x) * (c.z - a.z) - (b.z - a.z) * (c.x - a.x)
		if cross_y < -1e-6:
			bad_winding += 1
	var top_count := 0
	var under_count := 0
	for vi in job.shore.verts.size():
		var kind := job.shore.custom1[vi * 4 + 1]
		if is_zero_approx(kind):
			top_count += 1
		elif is_equal_approx(kind, TerrainMesher.SHELF_UNDER_LAND):
			under_count += 1
	check(island_top_center and island_under_center and bridge_top_center,
		"all-4-corners-wet island & bridge emit center vertices on top and shelf surfaces")
	check(top_count == 9 * grid_verts and under_count == 9 * grid_verts,
		"9 wet land tiles emit %d verts each for top (%d) and shelf (%d)" % [grid_verts, top_count, under_count])
	check(bad_winding == 0, "subdivided shore grid triangles keep valid clockwise winding (%d bad)" % bad_winding)
	TerrainMesher.shore_bank_old = was_old
	TerrainMesher.shore_split = was_split


func _test_multi_water_blend() -> void:
	# Tile 0: shallow water (layer 2), Tile 1: deep water (layer 7)
	var g_shallow := _make_tile_gfx("water-shallow", 2, 0, false, true, 95.05)
	var g_deep := _make_tile_gfx("deepwater", 7, 0, false, true, 95.05)
	var ids := PackedInt32Array()
	ids.resize(SIZE * SIZE)
	for y in SIZE:
		for x in SIZE:
			ids[y * SIZE + x] = 1 if x >= 16 else 0
	var job := TerrainMesher.new()
	job.tile_ids = ids
	job.around = _same_grid(ids)
	job.colors = PackedColorArray([Color.TEAL, Color.NAVY_BLUE])
	job.kind_of = PackedByteArray([1, 1])
	job.gfx_of = [g_shallow, g_deep]
	job.textured = true
	job.run()

	# At col 15 (shallow, x=15): east neighbour is deep (layer 7).
	# Corner a(15, z) and d(15, z+1) touch 4 shallow -> share=0.0; b(16, z) and c(16, z+1) touch 2 shallow, 2 deep -> share=0.5.
	var idx := (5 * SIZE + 15) * 4
	check(is_equal_approx(job.water.custom0[idx * 4], 2.0)
		and is_equal_approx(job.water.custom0[idx * 4 + 1], 7.0)
		and is_zero_approx(job.water.custom0[idx * 4 + 2])
		and is_equal_approx(job.water.custom0[(idx + 1) * 4 + 2], 0.5)
		and is_equal_approx(job.water.custom0[(idx + 2) * 4 + 2], 0.5)
		and is_zero_approx(job.water.custom0[(idx + 3) * 4 + 2]),
		"multi-water blend carries other layer and per-corner shares")


func _test_void_and_unknown_banks() -> void:
	# Space platform tile 0 surrounded by VOID (1) in east half, plus empty east neighbour chunk (UNKNOWN)
	var ids := PackedInt32Array()
	ids.resize(SIZE * SIZE)
	for y in SIZE:
		for x in SIZE:
			ids[y * SIZE + x] = 1 if x >= 16 else 0
	var around: Array[PackedInt32Array] = []
	for i in 9:
		around.append(PackedInt32Array() if i == 3 else ids)  # west chunk (index 3) unloaded -> UNKNOWN
	var g_plat := _make_tile_gfx("space-platform-foundation", 0, 10, false, false, 85.15)
	var g_void := TerrainTextures.TileGfx.new()
	var job := TerrainMesher.new()
	job.tile_ids = ids
	job.around = around
	job.colors = PackedColorArray([Color.SLATE_GRAY, Color.BLACK])
	job.kind_of = PackedByteArray([0, 2])
	job.gfx_of = [g_plat, g_void]
	job.textured = true
	job.run()

	# 16*32 top quads + 32 west UNKNOWN banks + 32 east VOID banks = 512 + 64 = 576 quads
	check(job.land.verts.size() == (16 * SIZE + 2 * SIZE) * 4,
		"void tiles skipped and banks emitted against UNKNOWN & VOID (%d verts)" % job.land.verts.size())
	var saw_deck := false
	var saw_bank := false
	for i in job.land.verts.size():
		var vy := job.land.verts[i].y
		if is_equal_approx(vy, TerrainMesher.DECK_BOTTOM):
			saw_deck = true
		elif is_equal_approx(vy, TerrainMesher.BANK_BOTTOM):
			saw_bank = true
	check(saw_deck and saw_bank, "VOID edge uses DECK_BOTTOM (-0.6) and UNKNOWN edge uses BANK_BOTTOM (-0.45)")


func _test_spreading_transitions() -> void:
	# Tile 0: own layer 1, prio 10 (spills=true)
	# Tile 1: layer 2, prio 15 (spills=true)
	# Tile 2: layer 4, prio 25 (spills=true)
	# Tile 3: layer 6, prio 35 (spills=true)
	# Tile 4: layer 8, prio 50 (spills=false -> must not spread)
	var gfx := [
		_make_tile_gfx("base", 1, 10, true, false, 95.05),
		_make_tile_gfx("low", 2, 15, true, false, 95.05),
		_make_tile_gfx("mid", 4, 25, true, false, 95.05),
		_make_tile_gfx("hi", 6, 35, true, false, 95.05),
		_make_tile_gfx("floor", 8, 50, false, false, 90.10),
	]
	var ids := PackedInt32Array()
	ids.resize(SIZE * SIZE)
	ids.fill(0)
	# Case A: tile (5,5) has only non-spilling tile 4 to its east (bit 0) -> 0 spreading layers
	ids[5 * SIZE + 6] = 4
	# Case B: tile (10,10) has tile 2 to East (bit 0) and North-East (bit 6 -> 1|64 = 65)
	ids[10 * SIZE + 11] = 2
	ids[9 * SIZE + 11] = 2
	# Case C: tile (20,20) has tile 1 at West (bit 1), tile 2 at South (bit 2 -> mask 4), tile 3 at North (bit 3 -> mask 8)
	# Carries all three: the two highest prios (tile 2 layer 4 and tile 3 layer 6), lower first, and tile 1 above their
	# seven bits. With --terrain-opt=old, whose shader reads two, only those: (1, 4, 6, 4 + 256*8)
	ids[20 * SIZE + 19] = 1
	ids[21 * SIZE + 20] = 2
	ids[19 * SIZE + 20] = 3

	var job := TerrainMesher.new()
	job.tile_ids = ids
	job.around = _same_grid(ids)
	job.colors = PackedColorArray([Color.GREEN, Color.YELLOW, Color.ORANGE, Color.RED, Color.GRAY])
	job.kind_of = PackedByteArray([0, 0, 0, 0, 0])
	job.gfx_of = gfx
	job.textured = true
	var was_split := TerrainMesher.shore_split
	TerrainMesher.shore_split = true
	job.run()

	var c0_a := (5 * SIZE + 5) * 16
	check(is_equal_approx(job.land.custom0[c0_a], 1.0)
		and is_equal_approx(job.land.custom0[c0_a + 1], -1.0)
		and is_equal_approx(job.land.custom0[c0_a + 2], -1.0)
		and is_zero_approx(job.land.custom0[c0_a + 3]),
		"0 spreading layers ignores non-spilling higher tile")

	var c0_b := (10 * SIZE + 10) * 16
	check(is_equal_approx(job.land.custom0[c0_b], 1.0)
		and is_equal_approx(job.land.custom0[c0_b + 1], 4.0)
		and is_equal_approx(job.land.custom0[c0_b + 2], -1.0)
		and is_equal_approx(job.land.custom0[c0_b + 3], 65.0),
		"1 spreading layer packs layer and combined bitmask")

	var c0_c := (20 * SIZE + 20) * 16
	# The lowest of three left out ends in a straight line along the tile, with Factorio's own pictures as with a pack's.
	var a := int(job.land.custom0[c0_c + 1])
	var b := int(job.land.custom0[c0_c + 2])
	check((a & 127) == 4 and (b & 127) == 6 and int(job.land.custom0[c0_c + 3]) == 4 + 256 * 8
		and (a >> 7) - 1 == 2 and (b >> 7) == 2 and job.land.verts.size() == SIZE * SIZE * 4,
		"three higher grounds round a tile all spread onto it, without more triangles")
	check(job.land.custom0[c0_b + 1] == 4.0 and job.land.custom0[c0_b + 2] == -1.0,
		"single-neighbour packing stays unchanged with extended transitions")
	TerrainMesher.shore_split = false
	job.run()
	check(job.land.custom0[c0_c] == 1.0 and job.land.custom0[c0_c + 1] == 4.0 and job.land.custom0[c0_c + 2] == 6.0
		and job.land.custom0[c0_c + 3] == float(4 + 256 * 8), "--terrain-opt=old: the two highest, as its shader reads them")
	TerrainMesher.shore_split = was_split


func _test_coarse() -> void:
	var ids := PackedInt32Array()
	ids.resize(SIZE * SIZE)
	ids.fill(0)
	# Block (0, 0) (tiles 0..3 x 0..3): mostly water (1)
	for y in 4:
		for x in 4:
			ids[y * SIZE + x] = 1
	ids[0] = 0  # minority land in block (0, 0) -> water still wins
	# Block (1, 0) (tiles 4..7 x 0..3): all VOID (2) -> skipped
	for y in 4:
		for x in range(4, 8):
			ids[y * SIZE + x] = 2

	var job := TerrainMesher.new()
	job.coarse = true
	job.textured = true
	job.tile_ids = ids
	job.around = _same_grid(ids)
	job.colors = PackedColorArray([Color.GREEN, Color.BLUE, Color.BLACK])
	job.kind_of = PackedByteArray([0, 1, 2])
	job.gfx_of = [
		_make_tile_gfx("grass", 0, 10, true, false, 95.05),
		_make_tile_gfx("water", 1, 0, false, true, 95.05),
		TerrainTextures.TileGfx.new(),
	]
	var was_old := TerrainMesher.shore_bank_old
	TerrainMesher.shore_bank_old = true
	job.run()

	check(not job.shore.has_faces(), "coarse mode emits no shore surface")
	check(job.water.verts.size() == 4 and is_zero_approx(job.water.colors[0].a),
		"coarse water block emits 1 quad with zero foam alpha")
	check(job.land.verts.size() == 62 * 4,
		"coarse mode (--shore-bank=old) skips VOID block and emits 62 land blocks (%d verts)" % job.land.verts.size())

	TerrainMesher.shore_bank_old = false
	job.run()
	check(job.land.verts.size() > 62 * 4,
		"coarse mode (Q4 shore bank) emits vertical bank quads along water borders (%d verts)" % job.land.verts.size())
	TerrainMesher.shore_bank_old = was_old


func _test_silo_holes() -> void:
	var g := _make_tile_gfx("concrete", 3, 20, false, false, 90.10)
	var ids := PackedInt32Array()
	ids.resize(SIZE * SIZE)
	ids.fill(0)
	var hole := Vector3(16.0, 16.0, 2.5)
	var job := TerrainMesher.new()
	job.tile_ids = ids
	job.around = _same_grid(ids)
	job.colors = PackedColorArray([Color.GRAY])
	job.kind_of = PackedByteArray([0])
	job.gfx_of = [g]
	job.textured = true
	job.silo_holes = PackedVector3Array([hole])
	job.run()

	# Compare against no-hole quad count and verify no emitted sub-quad center falls inside radius and UVs match tile origin
	var plain := TerrainMesher.new()
	plain.tile_ids = ids
	plain.around = _same_grid(ids)
	plain.colors = job.colors
	plain.kind_of = job.kind_of
	plain.gfx_of = job.gfx_of
	plain.textured = true
	plain.run()

	check(job.land.verts.size() != plain.land.verts.size() and job.land.verts.size() > 0,
		"silo_holes subdivides touched tiles and omits hole interior (%d vs %d)" % [job.land.verts.size(), plain.land.verts.size()])
	var sub_quad_inside := false
	var uv_bad := false
	var slot_uv := TerrainTextures.slot_uv()
	for i in range(0, job.land.verts.size(), 4):
		var va := job.land.verts[i]
		var vc := job.land.verts[i + 2]
		var w := vc.x - va.x
		if w < 0.9:
			# Subdivided 0.25x0.25 quad: must not overlap hole and must carry integer tile origin in UV2
			var nx := clampf(hole.x, va.x, vc.x)
			var nz := clampf(hole.y, va.z, vc.z)
			if Vector2(nx - hole.x, nz - hole.y).length() < hole.z:
				sub_quad_inside = true
			var orig := job.land.origins[i]
			if not is_equal_approx(orig.x, floorf(va.x)) or not is_equal_approx(orig.y, floorf(va.z)):
				uv_bad = true
			var duv := job.land.uvs[i + 2] - job.land.uvs[i]
			if not duv.is_equal_approx(slot_uv * 0.25):
				uv_bad = true
	check(not sub_quad_inside, "no subdivided silo_hole sub-quad overlaps the cutout circle")
	check(not uv_bad, "subdivided silo_hole sub-quads preserve tile origin in UV2 and quarter-tile UVs")


func _test_slots_caching_and_threads() -> void:
	var cum4 := PackedFloat32Array([1.0, 2.0])
	var cum1 := PackedFloat32Array([1.0, 2.0, 3.0])
	var gfx := [
		_make_tile_gfx("grass-1", 0, 10, true, false, 95.05, Vector2i.ZERO, 0, [[4, 0.5, cum4, 2], [1, 1.0, cum1, 3]]),
		_make_tile_gfx("sand-1", 2, 15, true, false, 95.05, Vector2i.ZERO, 0, [[1, 1.0, cum1, 3]]),
	]
	var ids := PackedInt32Array()
	ids.resize(SIZE * SIZE)
	for i in SIZE * SIZE:
		ids[i] = 1 if ((i * 7 + i / SIZE) % 5 == 0) else 0

	var j1 := TerrainMesher.new()
	j1.coord = Vector2i(4, -7)
	j1.tile_ids = ids
	j1.around = _same_grid(ids)
	j1.colors = PackedColorArray([Color.GREEN, Color.TAN])
	j1.kind_of = PackedByteArray([0, 0])
	j1.gfx_of = gfx
	j1.textured = true
	j1.run()

	var j2 := TerrainMesher.new()
	j2.coord = j1.coord
	j2.tile_ids = ids
	j2.around = _same_grid(ids)
	j2.colors = j1.colors
	j2.kind_of = j1.kind_of
	j2.gfx_of = gfx
	j2.textured = true
	j2.slots = j1.slots.duplicate()
	j2.run()

	check(j1.slots.size() == SIZE * SIZE and j1.slots == j2.slots,
		"slots are cached and deterministic across rebuilds")
	check(j1.land.verts == j2.land.verts and j1.land.uvs == j2.land.uvs and j1.land.custom0 == j2.land.custom0,
		"cached slots produce identical mesh arrays")

	# Multi-threaded WorkerThreadPool test
	var jobs: Array[TerrainMesher] = []
	var tasks := PackedInt32Array()
	for k in 4:
		var jm := TerrainMesher.new()
		jm.coord = Vector2i(k, -k)
		jm.tile_ids = ids
		jm.around = _same_grid(ids)
		jm.colors = j1.colors
		jm.kind_of = j1.kind_of
		jm.gfx_of = gfx
		jm.textured = true
		jobs.append(jm)
		tasks.append(WorkerThreadPool.add_task(jm.run))
	for tid in tasks:
		WorkerThreadPool.wait_for_task_completion(tid)
	var threads_ok := true
	for jm in jobs:
		threads_ok = threads_ok and jm.land.has_faces() and jm.slots.size() == SIZE * SIZE
	check(threads_ok, "concurrent WorkerThreadPool TerrainMesher jobs succeed safely")


func _test_benchmark() -> void:
	var cum4 := PackedFloat32Array([1.0, 2.0, 3.0, 4.0])
	var cum2 := PackedFloat32Array([1.0, 2.0])
	var cum1 := PackedFloat32Array([1.0, 2.0, 3.0, 4.0])
	var gfx: Array = []
	var colors := PackedColorArray()
	var kind_of := PackedByteArray()
	for i in 64:
		var is_w := (i % 10 == 9)
		gfx.append(_make_tile_gfx("tile-%d" % i, i % 32, i, not is_w and (i % 3 != 0), is_w, 95.05,
			Vector2i.ZERO, 0, [[4, 0.5, cum4, 4], [2, 0.5, cum2, 2], [1, 1.0, cum1, 4]]))
		colors.append(Color(0.2 + 0.01 * (i % 60), 0.5, 0.3))
		kind_of.append(1 if is_w else 0)
	var ids := PackedInt32Array()
	ids.resize(SIZE * SIZE)
	for y in SIZE:
		for x in SIZE:
			if x >= 24:
				ids[y * SIZE + x] = 9  # water
			elif (x + y) % 7 == 0:
				ids[y * SIZE + x] = 12
			elif (x * 3 + y) % 11 == 0:
				ids[y * SIZE + x] = 25
			else:
				ids[y * SIZE + x] = 0
	var around := _same_grid(ids)

	# Warmup
	for _w in 5:
		var wj := TerrainMesher.new()
		wj.coord = Vector2i(0, 0)
		wj.tile_ids = ids
		wj.around = around
		wj.colors = colors
		wj.kind_of = kind_of
		wj.gfx_of = gfx
		wj.textured = true
		wj.run()

	const RUNS := 50
	var total_usec := 0
	for r in RUNS:
		var bj := TerrainMesher.new()
		bj.coord = Vector2i(r, -r)
		bj.tile_ids = ids
		bj.around = around
		bj.colors = colors
		bj.kind_of = kind_of
		bj.gfx_of = gfx
		bj.textured = true
		bj.run()
		total_usec += bj.usec
	var avg_ms := float(total_usec) / float(RUNS) / 1000.0
	var nat: Object = ClassDB.instantiate(&"TerrainMesherNative")
	var packed_gfx: Dictionary = TerrainMesher._pack_gfx(gfx)
	packed_gfx["coord"] = Vector2i(0, 0)
	packed_gfx["tile_ids"] = ids
	packed_gfx["around"] = around
	packed_gfx["colors"] = colors
	packed_gfx["kind_of"] = kind_of
	packed_gfx["slots"] = PackedInt32Array()
	packed_gfx["textured"] = true
	packed_gfx["coarse"] = false
	packed_gfx["shore_split"] = true
	packed_gfx["silo_holes"] = PackedVector3Array()
	packed_gfx["slot_uv"] = TerrainTextures.slot_uv()
	var nat_t0 := Time.get_ticks_usec()
	for r in RUNS:
		packed_gfx["coord"] = Vector2i(r, -r)
		nat.call(&"build", packed_gfx)
	var nat_avg_ms := float(Time.get_ticks_usec() - nat_t0) / float(RUNS) / 1000.0
	print("BENCH: TerrainMesher.run() avg = %.3f ms (%d usec), TerrainMesherNative.build() avg = %.3f ms" % [avg_ms, total_usec / RUNS, nat_avg_ms])
	check(avg_ms < 1.0, "benchmark average %.3f ms/chunk < 1.0 ms/chunk" % avg_ms)


## TerrainTextures.commit: one update_layer a commit, the rest queued, the newest picture written, none lost.
func _cap_tests() -> void:
	check(TerrainTextures.layer_cap == 1, "the default cap is 1")
	var saved := [TerrainTextures._images.duplicate(), TerrainTextures._infos, TerrainTextures._reflects, TerrainTextures._array,
		TerrainTextures._room, TerrainTextures._uploaded, TerrainTextures._dirty, TerrainTextures.layer_cap]
	TerrainTextures._images.clear()
	TerrainTextures._infos = PackedColorArray()
	TerrainTextures._reflects = PackedFloat32Array()
	TerrainTextures._room = 0
	TerrainTextures._uploaded = 0
	var add_layer := func(tint: int) -> void:
		var image := Image.create_empty(8, 8, true, Image.FORMAT_RGB8)
		image.fill(Color8(tint, 0, 0))
		TerrainTextures._images.append(image)
		TerrainTextures._infos.append(Color(10, 1, 1, 1))
		TerrainTextures._reflects.append(1.0)
		TerrainTextures._dirty = true
	var reset := func() -> void:
		TerrainTextures._images.clear()
		TerrainTextures._infos = PackedColorArray()
		TerrainTextures._reflects = PackedFloat32Array()
		TerrainTextures._room = 0
		TerrainTextures._uploaded = 0
		for i in 3:
			add_layer.call(i)
		TerrainTextures.commit(true)
	reset.call()
	var base := TerrainTextures._uploaded
	check(base == 3, "setup: three layers in a new array")
	var w0 := TerrainTextures.layers_written
	for i in 4:
		add_layer.call(10 + i)
	TerrainTextures.commit()
	check(TerrainTextures.layers_written == w0 + 1 and TerrainTextures._uploaded == base + 1 and TerrainTextures._dirty,
		"cap 1: one update_layer in the first commit, the rest waiting (dirty)")
	# A newer picture for a layer still waiting is the one that is uploaded.
	var newer := Image.create_empty(8, 8, true, Image.FORMAT_RGB8)
	newer.fill(Color8(99, 0, 0))
	TerrainTextures._images[base + 3] = newer
	TerrainTextures.commit()
	check(TerrainTextures.layers_written == w0 + 2 and TerrainTextures._uploaded == base + 2, "second commit: one more")
	TerrainTextures.commit()
	TerrainTextures.commit()
	check(TerrainTextures.layers_written == w0 + 4 and TerrainTextures._uploaded == TerrainTextures._images.size(),
		"after four commits all four layers are written, none lost")
	check(not TerrainTextures._dirty, "nothing left waiting")
	check(TerrainTextures._images[base + 3] == newer, "the newest picture of a queued layer stays the one in the list that was written")
	TerrainTextures.commit()
	check(TerrainTextures.layers_written == w0 + 4, "an idle commit writes nothing")
	# commit(true) writes everything at once; the cap's off value too.
	reset.call()
	for i in 3:
		add_layer.call(30 + i)
	w0 = TerrainTextures.layers_written
	TerrainTextures.commit(true)
	check(TerrainTextures.layers_written == w0 + 3, "commit(true) writes every waiting layer in one call")
	TerrainTextures.layer_cap = 0
	reset.call()
	for i in 3:
		add_layer.call(40 + i)
	w0 = TerrainTextures.layers_written
	TerrainTextures.commit()
	check(TerrainTextures.layers_written == w0 + 3, "cap off: all at once as before")
	TerrainTextures.layer_cap = 2
	reset.call()
	for i in 4:
		add_layer.call(50 + i)
	w0 = TerrainTextures.layers_written
	TerrainTextures.commit()
	check(TerrainTextures.layers_written == w0 + 2, "cap 2: two a commit")
	TerrainTextures.commit(true)
	check(TerrainTextures._uploaded == TerrainTextures._images.size(), "then the rest")
	TerrainTextures._images.assign(saved[0])
	TerrainTextures._infos = saved[1]
	TerrainTextures._reflects = saved[2]
	TerrainTextures._array = saved[3]
	TerrainTextures._room = saved[4]
	TerrainTextures._uploaded = saved[5]
	TerrainTextures._dirty = saved[6]
	TerrainTextures.layer_cap = saved[7]
