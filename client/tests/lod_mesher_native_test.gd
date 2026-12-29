extends SceneTree
## Tests LodMesherNative (build, merge, sample_grid, downsample) via LodMesher, FarChunks.Merge, and
## LodData.LodChunk, plus timing benchmarks for each operation.
##   godot --headless --audio-driver Dummy --path client --log-file <abs>/godot.log -s res://tests/lod_mesher_native_test.gd

const NativeLibrary := preload("res://scripts/native_library.gd")
const LodMesher := preload("res://scripts/world/lod_mesher.gd")
const LodData := preload("res://scripts/world/lod_data.gd")
const FarChunks := preload("res://scripts/world/far_chunks.gd")

class Pal extends RefCounted:
	var tile_colors := PackedColorArray()
	var tile_kind := PackedByteArray()
	var tile_rough := PackedFloat32Array()
	var ent_top_colors := PackedColorArray()
	var ent_side_colors := PackedColorArray()
	var ent_heights := PackedFloat32Array()
	var ent_metal := PackedFloat32Array()
	var ent_rough := PackedFloat32Array()
	var ent_cat := PackedByteArray()
	var ent_glow := PackedByteArray()
	var ent_seat := PackedByteArray()
	var ent_foot := PackedFloat32Array()

var fails := 0


func _check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _init() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_exists("LodMesherNative"):
		print("FAIL: LodMesherNative not loaded")
		quit(1)
		return
	var rng := RandomNumberGenerator.new()
	rng.seed = 12345
	var pal := Pal.new()
	for i in 8:
		pal.tile_colors.append(Color(rng.randf(), rng.randf(), rng.randf()))
		pal.tile_rough.append(rng.randf())
	pal.tile_kind = PackedByteArray([0, 0, 0, 1, 2, 3, 0, 0])
	var np := 40
	for i in np:
		pal.ent_top_colors.append(Color(rng.randf(), rng.randf(), rng.randf()))
		pal.ent_side_colors.append(Color(rng.randf(), rng.randf(), rng.randf()))
		pal.ent_heights.append(rng.randf_range(0.3, 6.0))
		pal.ent_metal.append(rng.randf())
		pal.ent_rough.append(rng.randf())
		pal.ent_cat.append(i % 7 if i > 0 else 0)
		pal.ent_glow.append(rng.randi() % 4)
		pal.ent_seat.append(1 if i % 11 == 3 else 0)

	var total_nat := 0
	var cases := 0
	for tier in 4:
		for trial in 3:
			var n: int = [24, 64, 128][trial]
			var m := LodMesher.new()
			m.palette = pal
			m.grid_n = n
			m.cell_tiles = [4.0, 8.0, 16.0][trial]
			m.section_origin = Vector2(rng.randf_range(-3000, 3000), rng.randf_range(-3000, 3000))
			m.detail_tier = tier
			m.max_quad_tiles = INF if trial != 1 else 5.0 * m.cell_tiles
			m.keep_arrays = true
			var tiles := PackedInt32Array()
			var protos := PackedInt32Array()
			var flags := PackedByteArray()
			tiles.resize(n * n)
			protos.resize(n * n)
			flags.resize(n * n)
			for i in n * n:
				var t: int = (i / 5 + (i / n) / 3) % 9
				tiles[i] = -1 if t == 8 else t
				var r := rng.randf()
				protos[i] = 0 if r < 0.5 else (((i / 3 + (i / n) / 2) % (np - 1)) + 1 if r < 0.9 else rng.randi() % (np + 3))
				flags[i] = rng.randi() % 256
			m.tiles = tiles
			m.protos = protos
			m.flags = flags
			m.run()
			_check(m.used_native == 1, "build used native (tier %d n %d)" % [tier, n])
			_check(m.tri_count > 0, "build produced triangles (tier %d n %d)" % [tier, n])
			_check(m.mesh != null and m.aabb.size != Vector3.ZERO and m.aabb.is_equal_approx(m.mesh.get_aabb()),
				"build worker aabb matches mesh.get_aabb() (tier %d n %d)" % [tier, n])
			var sa0 := m.solid_arrays.duplicate()
			var wa0 := m.water_arrays.duplicate()
			var tris0 := m.tri_count
			var t_nat := m.usec
			m.run()
			_check(m.tri_count == tris0 and _cmp(sa0, m.solid_arrays) == 0.0 and _cmp(wa0, m.water_arrays) == 0.0,
				"build deterministic (tier %d n %d)" % [tier, n])
			total_nat += t_nat
			cases += 1
			print("build tier %d n %3d tris %6d  native %6d us" % [tier, n, tris0, t_nat])

	_test_worker_aabb_edge_cases(pal)
	_test_apart()
	_test_sample_grid(pal, rng)
	_test_downsample()
	_far_merge(rng)
	print("TOTAL %d build cases: native %d us (avg %.1f us/case)" % [cases, total_nat, float(total_nat) / maxf(1.0, cases)])
	print("lod_mesher_native_test: %s" % ("OK" if fails == 0 else "%d FAILED" % fails))
	quit(1 if fails > 0 else 0)


func _test_worker_aabb_edge_cases(pal: Pal) -> void:
	# 1. Empty / all-void grid -> 0 tris, empty AABB(), null mesh
	var m_empty := LodMesher.new()
	m_empty.palette = pal
	m_empty.grid_n = 8
	m_empty.cell_tiles = 4.0
	m_empty.section_origin = Vector2(0.0, 0.0)
	m_empty.tiles = PackedInt32Array()
	m_empty.tiles.resize(64)
	m_empty.tiles.fill(-1)
	m_empty.protos = PackedInt32Array()
	m_empty.protos.resize(64)
	m_empty.protos.fill(0)
	m_empty.flags = PackedByteArray()
	m_empty.flags.resize(64)
	m_empty.flags.fill(0)
	m_empty.run()
	_check(m_empty.used_native == 1 and m_empty.tri_count == 0 and m_empty.mesh == null and m_empty.aabb == AABB(),
		"worker aabb empty/void grid returns AABB() (%s)" % [m_empty.aabb])

	# 2. Flat land-only grid (size.y == 0, size != Vector3.ZERO) matches mesh.get_aabb()
	var m_flat := LodMesher.new()
	m_flat.palette = pal
	m_flat.grid_n = 8
	m_flat.cell_tiles = 4.0
	m_flat.section_origin = Vector2(64.0, -128.0)
	m_flat.tiles = PackedInt32Array()
	m_flat.tiles.resize(64)
	m_flat.tiles.fill(0)  # pal.tile_kind[0] == 0 (land)
	m_flat.protos = PackedInt32Array()
	m_flat.protos.resize(64)
	m_flat.protos.fill(0)
	m_flat.flags = PackedByteArray()
	m_flat.flags.resize(64)
	m_flat.flags.fill(0)
	m_flat.run()
	_check(m_flat.used_native == 1 and m_flat.solid_tris > 0 and m_flat.water_tris == 0 and m_flat.mesh != null
		and m_flat.aabb.size != Vector3.ZERO and m_flat.aabb.size.y <= 0.001
		and m_flat.aabb.is_equal_approx(m_flat.mesh.get_aabb()),
		"worker aabb flat land-only matches mesh.get_aabb() (%s vs %s)" % [m_flat.aabb, m_flat.mesh.get_aabb() if m_flat.mesh != null else AABB()])

	# 3. Water-only grid (solid_tris == 0, water_tris > 0) matches mesh.get_aabb()
	var m_water := LodMesher.new()
	m_water.palette = pal
	m_water.grid_n = 8
	m_water.cell_tiles = 4.0
	m_water.section_origin = Vector2(-512.0, -768.0)
	m_water.tiles = PackedInt32Array()
	m_water.tiles.resize(64)
	m_water.tiles.fill(3)  # pal.tile_kind[3] == 1 (water)
	m_water.protos = PackedInt32Array()
	m_water.protos.resize(64)
	m_water.protos.fill(0)
	m_water.flags = PackedByteArray()
	m_water.flags.resize(64)
	m_water.flags.fill(0)
	m_water.run()
	_check(m_water.used_native == 1 and m_water.solid_tris == 0 and m_water.water_tris > 0 and m_water.mesh != null
		and m_water.aabb.size != Vector3.ZERO and m_water.aabb.is_equal_approx(m_water.mesh.get_aabb()),
		"worker aabb water-only with negative origin matches mesh.get_aabb() (%s vs %s)" % [m_water.aabb, m_water.mesh.get_aabb() if m_water.mesh != null else AABB()])

	# 4. Mixed solid + water + building at negative origin matches mesh.get_aabb()
	var m_mix := LodMesher.new()
	m_mix.palette = pal
	m_mix.grid_n = 8
	m_mix.cell_tiles = 4.0
	m_mix.section_origin = Vector2(-256.0, -384.0)
	m_mix.tiles = PackedInt32Array()
	m_mix.tiles.resize(64)
	for i in 64:
		m_mix.tiles[i] = 3 if i < 16 else 0
	m_mix.protos = PackedInt32Array()
	m_mix.protos.resize(64)
	m_mix.protos.fill(0)
	m_mix.protos[40] = 1  # building
	m_mix.flags = PackedByteArray()
	m_mix.flags.resize(64)
	m_mix.flags.fill(15)
	m_mix.run()
	_check(m_mix.used_native == 1 and m_mix.solid_tris > 0 and m_mix.water_tris > 0 and m_mix.mesh != null
		and m_mix.aabb.is_equal_approx(m_mix.mesh.get_aabb()),
		"worker aabb mixed solid+water+building matches mesh.get_aabb() (%s vs %s)" % [m_mix.aabb, m_mix.mesh.get_aabb() if m_mix.mesh != null else AABB()])


## (--dh-buildings) One grid of 4-tile cells, `cells` = {cell: [entity id, density]}: 1 a 3 x 3 machine, 2 a
## 4 x 4 one, 3 a belt, 4 a cliff.
func _apart_run(cells: Dictionary, apart: bool, tier := 0) -> LodMesher:
	var p := Pal.new()
	p.tile_colors = PackedColorArray([Color.BLACK, Color(0.3, 0.3, 0.3)])
	p.tile_kind = PackedByteArray([0, 0])
	p.tile_rough = PackedFloat32Array([0.9, 0.9])
	for i in 5:
		p.ent_top_colors.append(Color(0.5, 0.5, 0.5))
		p.ent_side_colors.append(Color(0.4, 0.4, 0.4))
		p.ent_metal.append(0.2)
		p.ent_rough.append(0.7)
		p.ent_glow.append(0)
		p.ent_seat.append(1 if i == 4 else 0)
	p.ent_cat = PackedByteArray([0, LodMesher.CAT_BUILDING, LodMesher.CAT_BUILDING, LodMesher.CAT_LOW, LodMesher.CAT_CLIFF])
	p.ent_heights = PackedFloat32Array([0.0, 2.0, 2.6, 0.15, 2.0])
	p.ent_foot = PackedFloat32Array([0, 0, 0, 3, 3, 6.25, 4, 4, 12.25, 1, 1, 0.25, 4, 4, 12.25])
	var m := LodMesher.new()
	m.palette = p
	m.grid_n = 16
	m.cell_tiles = 4.0
	m.detail_tier = tier
	m.keep_arrays = true
	m.apart = apart
	m.tiles.resize(256)
	m.tiles.fill(1)
	m.protos.resize(256)
	m.flags.resize(256)
	for c: Vector2i in cells:
		m.protos[c.y * 16 + c.x] = int(cells[c][0])
		m.flags[c.y * 16 + c.x] = int(cells[c][1])
	m.run()
	return m


## The flat tops over the ground: Rect2 each, in the section's tiles.
func _tops(m: LodMesher) -> Array[Rect2]:
	var out: Array[Rect2] = []
	var v: PackedVector3Array = m.solid_arrays[Mesh.ARRAY_VERTEX]
	for i in range(0, v.size() - 3, 4):
		if v[i].y > 0.1 and v[i + 1].y == v[i].y and v[i + 2].y == v[i].y and v[i + 3].y == v[i].y:
			out.append(Rect2(v[i].x, v[i].z, v[i + 2].x - v[i].x, v[i + 2].z - v[i].z).abs())
	return out


func _test_apart() -> void:
	# A full field of 3 x 3 machines, 12 x 12 cells = 48 x 48 tiles: 16 x 16 of them (15 allowed for: a run's
	# end cells are seldom full), each its own size, none over another, inside the field.
	var field := {}
	for y in range(2, 14):
		for x in range(2, 14):
			field[Vector2i(x, y)] = [1, 15]
	var tops := _tops(_apart_run(field, true))
	_check(tops.size() >= 15 * 15 and tops.size() <= 16 * 16, "apart: a full field holds as many machines as fit (%d)" % tops.size())
	var inside := true
	var over := 0
	for i in tops.size():
		inside = inside and Rect2(8, 8, 48, 48).encloses(tops[i]) and tops[i].size.x > 1.5 and tops[i].size.x < 3.0
		for j in range(i + 1, tops.size()):
			over += int(tops[i].intersects(tops[j]))
	_check(inside and over == 0, "apart: each machine its own size, inside the field, none over another (%d)" % over)
	_check(_tops(_apart_run(field, false)).size() == 1, "apart off: the field is one slab")
	# Half as dense: about half as many.
	for c: Vector2i in field:
		field[c] = [1, 6]
	var thin := _tops(_apart_run(field, true)).size()
	_check(thin > 100 and thin < 160, "apart: a third full, about 131 machines (%d)" % thin)
	# One 4 x 4 machine over four cells, a pole and rails beside it counted in with them: still one.
	var lone := {Vector2i(5, 5): [2, 9], Vector2i(6, 5): [2, 7], Vector2i(5, 6): [2, 7], Vector2i(6, 6): [2, 6]}
	_check(_tops(_apart_run(lone, true)).size() == 1, "apart: a lone machine over four cells is one box")
	# A single line of belts with a corner: 1 tile wide in its 4-tile cells, and whole at the corner.
	var line := {}
	for x in range(3, 9):
		line[Vector2i(x, 4)] = [3, 4]
	for y in range(5, 9):
		line[Vector2i(8, y)] = [3, 4]
	var strip := _tops(_apart_run(line, true))
	var area := 0.0
	for r in strip:
		area += r.get_area()
	_check(strip.size() >= 10 and area > 25.0 and area < 45.0, "apart: a line of belts is as narrow as it is (%d pieces, %.1f tiles)" % [strip.size(), area])
	# A line right across the section reaches both its edges, where the next section's goes on.
	var across := {}
	for x in 16:
		across[Vector2i(x, 4)] = [3, 4]
		across[Vector2i(4, x)] = [3, 4] if x != 4 else [3, 5]
	for x in range(3, 6):
		across.erase(Vector2i(4, x))
	across[Vector2i(4, 4)] = [3, 4]
	var reach := Rect2(32, 18, 0, 0)
	for r in _tops(_apart_run(across, true)):
		reach = reach.merge(r)
	_check(reach.is_equal_approx(Rect2(0, 0, 64, 64)), "apart: lines go on to the section's edges (%s)" % reach)
	# The bounds the ground and the culling use are the mesh's own.
	var boxed := _apart_run(field, true)
	_check(boxed.aabb.is_equal_approx(boxed.mesh.get_aabb()), "apart: worker aabb is the mesh's")
	# A belt bus (a field of them), a cliff, and any tier past the first: as before.
	var bus := {}
	for y in range(4, 8):
		for x in range(2, 14):
			bus[Vector2i(x, y)] = [3, 8]
	bus[Vector2i(2, 12)] = [4, 5]
	var on := _apart_run(bus, true)
	var off := _apart_run(bus, false)
	_check(_cmp(on.solid_arrays, off.solid_arrays) == 0.0 and on.tri_count == off.tri_count, "apart: a belt bus and a cliff stay as they were")
	_check(_cmp(_apart_run(field, true, 1).solid_arrays, _apart_run(field, false, 1).solid_arrays) == 0.0, "apart: only in the nearest ring's detail")


func _test_sample_grid(pal: Pal, rng: RandomNumberGenerator) -> void:
	# 1. cell_tiles <= 32 upsample (src_side=4 -> cells_per_chunk=8), level 0 chunk_mask
	var ct := PackedInt32Array()
	var cp := PackedInt32Array()
	var cf := PackedByteArray()
	ct.resize(16)
	cp.resize(16)
	cf.resize(16)
	for i in 16:
		ct[i] = 1 + (i % 3)
	cp[0] = 1
	cf[0] = 9
	var src: Array = [[ct, cp, cf], null, null, [ct, cp, cf]]
	var g := LodMesher.sample_grid(16, 2, 4.0, 0, pal.ent_cat, src, 2)
	_check(g[0].size() == 256 and g[1].size() == 256 and g[2].size() == 256, "sample_grid upsample output sizes")
	_check(int(g[3]) == (1 | (1 << 5)), "sample_grid level 0 chunk_mask (%d)" % int(g[3]))
	_check(g[0][0] == 1 and g[1][0] == 1 and g[2][0] == 9, "sample_grid upsample cell 0")
	_check(g[0][8] == -1 and g[1][8] == 0, "sample_grid missing chunk stays -1/0")

	# 2. cell_tiles <= 32 downsample (src_side=16 -> cells_per_chunk=4, block=4), majority tile + entity cat_priority
	var ct2 := PackedInt32Array()
	var cp2 := PackedInt32Array()
	var cf2 := PackedByteArray()
	ct2.resize(256)
	cp2.resize(256)
	cf2.resize(256)
	ct2.fill(5)
	# In top-left 4x4 block: 8 of tile 4, 8 of tile 2 -> tile 2 wins tie (smallest positive)
	for by in 4:
		for bx in 4:
			ct2[by * 16 + bx] = 4 if (bx + by) % 2 == 0 else 2
	# Entities in top-left 4x4 block: ore (cat 5 -> prio 1), low (cat 4 -> prio 2), tree (cat 2 -> prio 3), building (cat 1 -> prio 4)
	cp2[0] = 5  # cat 5 (ore)
	cf2[0] = 11
	cp2[1] = 4  # cat 4 (low)
	cf2[1] = 12
	cp2[2] = 2  # cat 2 (tree)
	cf2[2] = 13
	cp2[17] = 1  # cat 1 (building)
	cf2[17] = 7
	var g2 := LodMesher.sample_grid(4, 1, 8.0, 1, pal.ent_cat, [[ct2, cp2, cf2]], 1)
	_check(int(g2[3]) == 0, "sample_grid level > 0 chunk_mask is 0")
	_check(g2[0][0] == 2, "sample_grid tie-breaks smallest positive tile (got %d)" % g2[0][0])
	_check(g2[1][0] == 1 and g2[2][0] == 7, "sample_grid picks highest cat_priority entity and its flag")

	# 3. cell_tiles > 32 (chunks_per_cell = 2) + benchmark
	var side := 16
	var big_src: Array = []
	big_src.resize(side * side)
	for i in side * side:
		if rng.randf() < 0.85:
			var bct := PackedInt32Array()
			var bcp := PackedInt32Array()
			var bcf := PackedByteArray()
			bct.resize(256)
			bcp.resize(256)
			bcf.resize(256)
			for k in 256:
				bct[k] = rng.randi_range(0, 6)
				if rng.randf() < 0.2:
					bcp[k] = rng.randi_range(1, 39)
					bcf[k] = rng.randi_range(1, 15)
			big_src[i] = [bct, bcp, bcf]
	var t0 := Time.get_ticks_usec()
	for _rep in 10:
		LodMesher.sample_grid(32, 16, 16.0, 0, pal.ent_cat, big_src, side)
	var us_fine := (Time.get_ticks_usec() - t0) / 10.0
	t0 = Time.get_ticks_usec()
	var g3 := LodMesher.sample_grid(8, 16, 64.0, 3, pal.ent_cat, big_src, side)
	var us_coarse := Time.get_ticks_usec() - t0
	_check(g3[0].size() == 64 and g3[0][0] >= 0, "sample_grid cell_tiles > 32 populated")
	print("sample_grid bench: 32x32(16x16 chunks) %.1f us, 8x8(cell=64) %d us" % [us_fine, us_coarse])


func _test_downsample() -> void:
	var nat: Object = ClassDB.instantiate("LodMesherNative")
	var c2 := LodData.LodChunk.new()
	c2.res = 2
	c2.tiles.resize(256)
	c2.protos.resize(256)
	c2.flags.resize(256)
	for i in 256:
		c2.tiles[i] = 1 + (i % 4)
		if i % 5 == 0:
			c2.protos[i] = 1 + (i % 6)
			c2.flags[i] = (1 + (i % 15)) | ((i % 4) << 4) | ((i % 4) << 6)
	_check((nat.call("downsample", c2.tiles, c2.protos, c2.flags, 2, 2, PackedByteArray(), PackedByteArray()) as Array).is_empty(),
		"downsample same res returns empty")
	var t0 := Time.get_ticks_usec()
	for _rep in 100:
		c2.downsample_to(4)
	var us_ds := (Time.get_ticks_usec() - t0) / 100.0
	var c4 := c2.downsample_to(4)
	var c8 := c4.downsample_to(8) if c4 != null else null
	var c16 := c8.downsample_to(16) if c8 != null else null
	var c32 := c16.downsample_to(32) if c16 != null else null
	_check(c4 != null and c8 != null and c16 != null and c32 != null and c32.tiles.size() == 1,
		"downsample chain 2->4->8->16->32 succeeds")
	print("downsample bench: 2->4 %.1f us/chunk" % us_ds)


func _cmp(a: Array, b: Array) -> float:
	var worst := 0.0
	for slot in [Mesh.ARRAY_VERTEX, Mesh.ARRAY_COLOR, Mesh.ARRAY_TEX_UV, Mesh.ARRAY_INDEX]:
		if a.size() <= slot or b.size() <= slot:
			continue
		var x: Variant = a[slot]
		var y: Variant = b[slot]
		if x == null and y == null:
			continue
		if x == null or y == null or x.size() != y.size():
			return INF
		for i in x.size():
			var d := 0.0
			match slot:
				Mesh.ARRAY_VERTEX:
					d = maxf(maxf(absf(x[i].x - y[i].x), absf(x[i].y - y[i].y)), absf(x[i].z - y[i].z))
				Mesh.ARRAY_COLOR:
					d = maxf(maxf(absf(x[i].r - y[i].r), absf(x[i].g - y[i].g)), maxf(absf(x[i].b - y[i].b), absf(x[i].a - y[i].a)))
				Mesh.ARRAY_TEX_UV:
					d = maxf(absf(x[i].x - y[i].x), absf(x[i].y - y[i].y))
				_:
					d = absf(float(x[i] - y[i]))
			worst = maxf(worst, d)
	return worst


func _rand_bake(rng: RandomNumberGenerator, with_crown: bool, with_coarse: bool) -> Object:
	var b: Object = FarChunks.Bake.new()
	var nv := 30 + rng.randi() % 200
	for i in nv:
		b.verts.append(Vector3(rng.randf_range(-2, 2), rng.randf_range(0, 5), rng.randf_range(-2, 2)))
		b.colors.append(Color(rng.randf(), rng.randf(), rng.randf(), rng.randf()))
	for i in (nv / 3) * 3:
		b.indices.append(rng.randi() % nv)
	if with_coarse:
		var cn := nv / 2
		for i in cn:
			b.coarse_verts.append(Vector3(rng.randf_range(-2, 2), rng.randf_range(0, 5), rng.randf_range(-2, 2)))
			b.coarse_colors.append(Color(rng.randf(), rng.randf(), rng.randf(), 1.0))
		for i in (cn / 3) * 3:
			b.coarse_indices.append(rng.randi() % cn)
	if with_crown:
		var cn := 20 + rng.randi() % 60
		for i in cn:
			b.crown_verts.append(Vector3(rng.randf_range(-3, 3), rng.randf_range(2, 7), rng.randf_range(-3, 3)))
			b.crown_colors.append(Color(rng.randf(), rng.randf(), rng.randf(), rng.randf()))
		for i in (cn / 3) * 3:
			b.crown_indices.append(rng.randi() % cn)
		if rng.randf() < 0.7:
			for i in 4:
				b.leaf_tints.append(Vector3(rng.randf(), rng.randf(), rng.randf()))
	return b


## FarChunks.Merge (the far chunks' merged meshes): native merge builds valid deterministic arrays.
func _far_merge(rng: RandomNumberGenerator) -> void:
	var nat_us := 0
	for trial in 6:
		var groups: Array = []
		for gi in 12:
			var bake := _rand_bake(rng, gi % 3 == 0, gi % 4 == 1)
			var xs: Array = []
			for k in 1 + rng.randi() % 40:
				var bas := Basis(Vector3.UP, rng.randf() * TAU).scaled(Vector3.ONE * rng.randf_range(0.5, 1.5))
				xs.append(Transform3D(bas, Vector3(rng.randf_range(-3000, 3000), rng.randf_range(0, 3), rng.randf_range(-3000, 3000))))
			groups.append([bake, xs, null, gi % 5 == 2, gi % 7 == 3])
		var tinted: Array = []
		for k in 5:
			tinted.append([_rand_bake(rng, false, k % 2 == 0), Transform3D(Basis(Vector3.UP, rng.randf()), Vector3(rng.randf() * 100, 0, rng.randf() * 100)),
				Color(rng.randf(), rng.randf(), rng.randf())])
		var m0: Object = FarChunks.Merge.new()
		m0.coarse = trial % 2 == 1
		m0.groups = groups.duplicate()
		m0.tinted = tinted.duplicate()
		m0.keep_arrays = true
		m0.run()
		_check(m0.used_native == 1 and m0.triangles > 0, "far merge trial %d used native (%d tris)" % [trial, m0.triangles])
		nat_us += m0.usec
		var m1: Object = FarChunks.Merge.new()
		m1.coarse = m0.coarse
		m1.groups = groups.duplicate()
		m1.tinted = tinted.duplicate()
		m1.keep_arrays = true
		m1.run()
		_check(var_to_bytes(m0.arrays) == var_to_bytes(m1.arrays), "far merge trial %d deterministic" % trial)
		print("far merge trial %d: tris %d, %d us" % [trial, m0.triangles, m0.usec])
	print("FAR MERGE: native %d us" % nat_us)
