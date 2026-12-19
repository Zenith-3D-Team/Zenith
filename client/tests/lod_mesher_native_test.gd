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

	_test_sample_grid(pal, rng)
	_test_downsample()
	_far_merge(rng)
	print("TOTAL %d build cases: native %d us (avg %.1f us/case)" % [cases, total_nat, float(total_nat) / maxf(1.0, cases)])
	print("lod_mesher_native_test: %s" % ("OK" if fails == 0 else "%d FAILED" % fails))
	quit(1 if fails > 0 else 0)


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
