extends SceneTree
## Tests and benchmarks for Wave C native ports:
##   1. FarBakeNative: bake() (surface color bake, ImporterMesh simplification, clustering, crown puffs,
##      solid-leaf crown), diff_annulus_runs(), decide_slice(), sort_far_priority().
##   2. DecorNative: build_mask() (floors, rotated footprints, silo octagons, spills), cull_step() /
##      cull_one() (band shares, MultiMesh visible_instance_count, sheet dirty, behind_cull, odometer),
##      cull_grass() (distance, behind_cull, frustum planes, GroundHeight lift).
##   3. DiskCacheNative: GCPF/Zstd framing parity with FileAccess.open_compressed, ZCHK & ZLOD
##      round-trip (32/64-bit entities, JSON extras, all LOD resolutions), corrupt/truncated rejection,
##      and throughput benchmarks.
##
## Run: godot --headless --audio-driver Dummy --path client --log-file <abs> -s res://tests/farbake_diskcache_native_test.gd

const NativeLibrary := preload("res://scripts/native_library.gd")
const FarChunks := preload("res://scripts/world/far_chunks.gd")
const Decoratives := preload("res://scripts/world/decoratives.gd")
const ChunkDiskCache := preload("res://scripts/world/chunk_disk_cache.gd")
const LodCache := preload("res://scripts/world/lod_cache.gd")
const LodData := preload("res://scripts/world/lod_data.gd")

var _checks := 0
var _fails := 0


class FakeRec:
	extends RefCounted
	var proto_id := 0
	var pos := Vector2.ZERO
	var dir := 0


class FakeBehind:
	extends RefCounted
	var hide := {}
	var pending := {}

	func is_active() -> bool:
		return true

	func hidden(c: Vector2i) -> bool:
		return hide.has(c) or pending.has(c)

	func pending_hide(c: Vector2i) -> bool:
		return pending.has(c)


class FakeChunkView:
	extends RefCounted
	var coord := Vector2i.ZERO
	var far: FarChunks.State = FarChunks.State.new()


func _initialize() -> void:
	call_deferred("_run")


func check(ok: bool, msg: String) -> void:
	_checks += 1
	if not ok:
		_fails += 1
		print("FAIL: ", msg)


func _run() -> void:
	if not NativeLibrary.ensure():
		print("FAIL: NativeLibrary.ensure() returned false")
		quit(1)
		return
	for cls_name: StringName in [&"FarBakeNative", &"DecorNative", &"DiskCacheNative"]:
		if not ClassDB.class_exists(cls_name):
			print("FAIL: missing native class ", cls_name)
			quit(1)
			return

	_test_far_bake_native()
	_test_decor_native_mask_and_cull()
	_test_disk_cache_native()

	print("farbake_diskcache_native_test: %d checks, %d failed" % [_checks, _fails])
	print("FARBAKE_DISKCACHE_NATIVE_TEST %s" % ("PASS" if _fails == 0 else "FAIL"))
	quit(0 if _fails == 0 else 1)


# --- 1. FarBakeNative ----------------------------------------------------------------------------

func _make_sphere_surface(rings: int, segs: int, with_tex := false) -> Array:
	var verts := PackedVector3Array()
	var norms := PackedVector3Array()
	var cols := PackedColorArray()
	var c1 := PackedFloat32Array()
	var uvs := PackedVector2Array()
	var rows := PackedFloat32Array()
	var idx := PackedInt32Array()
	for iy in rings + 1:
		var v := float(iy) / float(rings)
		var phi := v * PI
		for ix in segs + 1:
			var u := float(ix) / float(segs)
			var theta := u * TAU
			var n := Vector3(sin(phi) * cos(theta), cos(phi), sin(phi) * sin(theta)).normalized()
			verts.append(n * 1.5 + Vector3(0.0, 1.5, 0.0))
			norms.append(n)
			cols.append(Color(0.9, 0.85, 0.8, 0.95))
			c1.append_array([0.2, 0.1, 0.05, 0.25])
			uvs.append(Vector2(u, v))
			rows.append(0.0 if (iy < rings / 2) else 1.0)
	for iy in rings:
		for ix in segs:
			var a := iy * (segs + 1) + ix
			var b := a + segs + 1
			idx.append_array([a, b, a + 1, a + 1, b, b + 1])
	var p0 := {
		"albedo": Color(0.6, 0.5, 0.4), "tint": Color.WHITE,
		"part_data": 0.5, "part_colors": true, "vertex_data": 1.0,
		"desaturate": 0.1, "value": 0.9, "ao_strength": 1.0,
		"light": 1.0, "metallic": 0.3,
	}
	if with_tex:
		var img := Image.create(8, 8, false, Image.FORMAT_RGBA8)
		img.fill(Color(0.3, 0.7, 0.4, 1.0))
		p0["tex"] = img
	var p1 := {} if not with_tex else p0  # test empty row triangle drop
	return [verts, norms, cols, c1, idx, [p0, p1], rows, uvs]


func _make_leaf_card_surface() -> Array:
	var verts := PackedVector3Array()
	var norms := PackedVector3Array()
	var cols := PackedColorArray()
	var c1 := PackedFloat32Array()
	var uvs := PackedVector2Array()
	var idx := PackedInt32Array()
	for i in 12:
		var ang := float(i) / 12.0 * TAU
		var center := Vector3(cos(ang) * 1.2, 2.5 + float(i % 3) * 0.4, sin(ang) * 1.2)
		var base := verts.size()
		verts.append_array([
			center + Vector3(-0.6, -0.6, 0.0),
			center + Vector3(0.6, -0.6, 0.0),
			center + Vector3(0.6, 0.6, 0.0),
			center + Vector3(-0.6, 0.6, 0.0),
		])
		for _k in 4:
			norms.append(Vector3.UP)
			cols.append(Color(0.25, 0.55, 0.18, 0.8))
			c1.append_array([0.0, 0.0, 0.0, 0.0])
		uvs.append_array([Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1)])
		idx.append_array([base, base + 1, base + 2, base, base + 2, base + 3])
	var p0 := {
		"albedo": Color(0.3, 0.6, 0.2), "tint": Color.WHITE,
		"part_data": 0.0, "part_colors": false, "vertex_data": 1.0,
		"desaturate": 0.0, "value": 1.0, "ao_strength": 1.0,
		"light": 1.0, "metallic": 0.0,
	}
	return [verts, norms, cols, c1, idx, [p0], null, uvs, false]


func _test_far_bake_native() -> void:
	var nat: Object = ClassDB.instantiate(&"FarBakeNative")
	var surf := _make_sphere_surface(16, 24, false)
	var surf_tex := _make_sphere_surface(8, 12, true)
	var crown_cards := _make_leaf_card_surface()

	# Determinism and Bake.run() integration
	var b1 := FarChunks.Bake.new()
	b1.surfaces = [surf]
	b1.crown_surfaces = [crown_cards]
	b1.run()
	var b2 := FarChunks.Bake.new()
	b2.surfaces = [surf]
	b2.crown_surfaces = [crown_cards]
	b2.run()

	check(not b1.verts.is_empty() and b1.colors.size() == b1.verts.size() and b1.indices.size() >= 3 and b1.indices.size() % 3 == 0,
		"FarBakeNative.bake produces valid primary clustered mesh (%d verts, %d tris)" % [b1.verts.size(), b1.indices.size() / 3])
	check(not b1.coarse_indices.is_empty() and b1.coarse_indices.size() <= b1.indices.size(),
		"FarBakeNative.bake produces coarser HLOD mesh (%d <= %d indices)" % [b1.coarse_indices.size(), b1.indices.size()])
	check(b1.crown_verts.size() > 0 and b1.crown_verts.size() % 6 == 0 and b1.crown_indices.size() == b1.crown_verts.size() * 4,
		"FarBakeNative.bake emits octahedron crown puffs (%d verts, %d indices)" % [b1.crown_verts.size(), b1.crown_indices.size()])
	check(b1.verts == b2.verts and b1.colors == b2.colors and b1.indices == b2.indices and b1.crown_verts == b2.crown_verts,
		"FarBakeNative.bake is deterministic")

	# Textured surface + solid-leaf crown fallback
	var solid_crown := _make_leaf_card_surface()
	solid_crown[8] = true  # all_core = true
	var r_tex: Dictionary = nat.call("bake", [surf_tex], [solid_crown], 0.25, 0.2, 1.5, 0.8, 200)
	var tv: PackedVector3Array = r_tex["verts"]
	var cv: PackedVector3Array = r_tex["crown_verts"]
	var cc: PackedColorArray = r_tex["crown_colors"]
	check(not tv.is_empty() and not cv.is_empty() and cc.size() == cv.size(),
		"FarBakeNative handles textured surfaces and solid-leaf crown fallback")

	# diff_annulus_runs + decide_slice + sort_far_priority
	var world_chunks := {}
	var rows := {}
	for ry in range(-8, 9):
		var row := {}
		for rx in range(-8, 9):
			var c := Vector2i(rx, ry)
			var fcv := FakeChunkView.new()
			fcv.coord = c
			world_chunks[c] = fcv
			row[rx] = fcv
		rows[ry] = row
	var prev_runs := {}
	var r0: Dictionary = nat.call("diff_annulus_runs", rows, prev_runs, Vector3(0.0, 20.0, 0.0), Vector2.ZERO,
		128.0, 104.0, 358.4, 281.6, 40.0, 12.0, true, false, false, world_chunks, [])
	prev_runs = r0["runs"]
	var r1: Dictionary = nat.call("diff_annulus_runs", rows, prev_runs, Vector3(64.0, 20.0, 32.0), Vector2(64.0, 32.0),
		128.0, 104.0, 358.4, 281.6, 40.0, 12.0, true, false, true, world_chunks, [Vector2i(8, 8)])
	var todo: Array = r1["todo"]
	check(todo.has(Vector2i(8, 8)) and todo.size() > 10,
		"diff_annulus_runs collects changed annulus span and added chunks (%d queued)" % todo.size())

	var all_coords := world_chunks.keys()
	var cfg := {
		"enabled": true, "merge_from": 0.0, "from": 128.0, "full": 104.0,
		"coarse_from": 200.0, "coarse_full": 160.0, "near_focus": 40.0, "near_slack": 12.0,
		"ortho": false, "ortho_far": false, "far_coarse": true, "incremental": false,
	}
	var ds: Dictionary = nat.call("decide_slice", all_coords, 0, all_coords.size(), world_chunks,
		Vector3(0.0, 20.0, 0.0), Vector2.ZERO, PackedVector3Array(), PackedVector2Array(), cfg, 0)
	var trans: Array = ds["transitions"]
	check(int(ds["next"]) == all_coords.size() and int(ds["far_add"]) > 0 and trans.size() == int(ds["far_add"]),
		"decide_slice transitions far chunks cleanly (%d far of %d)" % [int(ds["far_add"]), all_coords.size()])
	for tr: Array in trans:
		var st: FarChunks.State = tr[1]
		st.far = int(tr[2]) == 1
		st.coarse = bool(tr[3])
	# Verify near focus chunk (0,0) stays near, distant corner (8,8) goes far
	var cv00: FakeChunkView = world_chunks[Vector2i(0, 0)]
	var cv88: FakeChunkView = world_chunks[Vector2i(8, 8)]
	check(not cv00.far.far and cv88.far.far and cv88.far.coarse,
		"decide_slice keeps near focus chunk near and marks distant chunk far+coarse")

	# sort_far_priority: uncovered chunk beats covered chunk regardless of distance
	cv00.far.full = true
	cv88.far.full = false
	cv88.far.covers = false
	var entries := [[cv00, 1], [cv88, 2]]
	var sorted: Array = nat.call("sort_far_priority", entries, Vector2.ZERO)
	check(sorted.size() == 2 and sorted[0][0] == cv88,
		"sort_far_priority prioritizes uncovered chunks ahead of covered closer chunks")

	# Benchmark Bake.run() + decide_slice()
	var t_b0 := Time.get_ticks_usec()
	for _i in 20:
		nat.call("bake", [surf], [crown_cards], 0.25, 0.2, 1.5, 0.8, 200)
	var bake_ms := float(Time.get_ticks_usec() - t_b0) / 1000.0
	var t_d0 := Time.get_ticks_usec()
	for _i in 200:
		nat.call("decide_slice", all_coords, 0, all_coords.size(), world_chunks,
			Vector3(0.0, 20.0, 0.0), Vector2.ZERO, PackedVector3Array(), PackedVector2Array(), cfg, 0)
	var decide_ms := float(Time.get_ticks_usec() - t_d0) / 1000.0
	print("bench FarBakeNative: 20 bakes %.2f ms (%.3f ms/bake); 200x%d decide_slice %.2f ms (%.3f ms/call)" % [
		bake_ms, bake_ms / 20.0, all_coords.size(), decide_ms, decide_ms / 200.0])


# --- 2. DecorNative mask & cull ------------------------------------------------------------------

func _test_decor_native_mask_and_cull() -> void:
	var nat: Object = ClassDB.instantiate(&"DecorNative")
	var tiles := PackedInt32Array()
	tiles.resize(1024)
	tiles.fill(0)
	for x in 32:
		tiles[x] = 1  # row 0 is floor
	var floors := PackedByteArray([0, 1])

	var r_bldg := FakeRec.new()
	r_bldg.proto_id = 1
	r_bldg.pos = Vector2(31.0, 10.0)  # 2x4 rotated at dir=4 -> 4x2 spanning x=29..33 (spills east!)
	r_bldg.dir = 4
	var r_silo := FakeRec.new()
	r_silo.proto_id = 2
	r_silo.pos = Vector2(16.5, 16.5)
	r_silo.dir = 0
	var foot := {1: Vector4(2, 4, 0, 0), 2: Vector4(9, 9, 0, 0)}
	var silos := {2: true}
	var spill_in := PackedInt32Array([2, 20, 5, 22])  # x=[2..5), y=[20..22)

	var mres: Dictionary = nat.call("build_mask", 0, 0, tiles, floors, [r_bldg, r_silo], foot, silos, spill_in, true)
	var mask: PackedInt32Array = mres["mask"]
	var spill: PackedInt32Array = mres["spill"]
	check(mask.size() == 32 and mask[0] == -1, "DecorNative.build_mask sets all 32 bits of floor row 0")
	check(((int(mask[20]) >> 2) & 1) == 1 and ((int(mask[20]) >> 5) & 1) == 0,
		"DecorNative.build_mask applies spill_in rects cleanly")
	check(((int(mask[16]) >> 16) & 1) == 1 and ((int(mask[12]) >> 12) & 1) == 0,
		"DecorNative.build_mask uses octagonal rocket silo footprint")
	check(spill.size() == 4 and spill[2] > 32,
		"DecorNative.build_mask records outgoing building spill (%s)" % [spill])

	# Verify Decoratives._mask_of delegates cleanly to DecorNative
	var job := Decoratives.BuildJob.new()
	job.chunk = Vector2i.ZERO
	job.tiles = tiles
	job.floors = floors
	job.recs = [r_bldg, r_silo]
	job.foot = foot
	job.silos = silos
	job.spill_in = spill_in
	Decoratives._mask_of(job)
	check(job.mask == mask and job.spill == spill, "Decoratives._mask_of matches DecorNative.build_mask")

	# cull_step + cull_one + cull_grass
	var chunks := {}
	var sheet_size := {}
	var shares := {}
	var bake_dirty := {}
	var composited := {}
	var cull_due := {}
	var cull_buckets := {}
	var behind := FakeBehind.new()
	behind.hide[Vector2i(1, 0)] = true
	behind.pending[Vector2i(0, 1)] = true

	var host := Node3D.new()
	root.add_child(host)
	for x in range(-4, 5):
		for y in range(-4, 5):
			var c := Vector2i(x, y)
			var node := Node3D.new()
			var mm := MultiMesh.new()
			mm.transform_format = MultiMesh.TRANSFORM_3D
			mm.instance_count = 100
			var mmi := MultiMeshInstance3D.new()
			mmi.multimesh = mm
			node.add_child(mmi)
			host.add_child(node)
			chunks[c] = node
			if (x + y) % 2 == 0:
				sheet_size[c] = 1024
				composited[c] = true

	var state := {
		"at": Vector2(0.0, 0.0),
		"culled_at": Vector2.INF,
		"distance": 160.0,
		"culled_distance": -1.0,
		"cull_changed": true,
		"cull_odo": 0.0,
		"cull_next": 0,
		"cull_behind": -1,
		"behind_active": true,
		"tight_cull": true,
		"full_detail": false,
		"sheet_enabled": true,
		"sheet_compress": false,
	}
	var c0: Dictionary = nat.call("cull_step", chunks, shares, sheet_size, bake_dirty, composited,
		cull_due, cull_buckets, state, behind)
	check(int(c0["looked"]) == chunks.size(), "cull_step initial pass visits all %d chunks" % chunks.size())
	check((chunks[Vector2i(0, 0)] as Node3D).visible and not (chunks[Vector2i(1, 0)] as Node3D).visible,
		"cull_step shows near visible chunk and hides behind_cull chunk")
	check(bake_dirty.has(Vector2i(3, 1)), "cull_step flags distant sheet for resize")
	var mm44 := ((chunks[Vector2i(3, 0)] as Node3D).get_child(0) as MultiMeshInstance3D).multimesh
	check(mm44.visible_instance_count < 100 and mm44.visible_instance_count > 0,
		"cull_step scales MultiMesh visible_instance_count by band share (%d)" % mm44.visible_instance_count)

	# Incremental small step: should cull far fewer chunks, and re-visit pending_hide chunk (0, 1)
	behind.pending.erase(Vector2i(0, 1))
	state["at"] = Vector2(0.6, 0.0)
	state["culled_at"] = c0["culled_at"]
	state["culled_distance"] = c0["culled_distance"]
	state["cull_odo"] = c0["cull_odo"]
	state["cull_next"] = c0["cull_next"]
	state["cull_behind"] = c0["cull_behind"]
	var c1: Dictionary = nat.call("cull_step", chunks, shares, sheet_size, bake_dirty, composited,
		cull_due, cull_buckets, state, behind)
	check(int(c1["looked"]) < chunks.size() and (chunks[Vector2i(0, 1)] as Node3D).visible,
		"cull_step incremental pass skips far chunks (%d/%d) and restores un-pending chunk" % [int(c1["looked"]), chunks.size()])

	# cull_grass distance + behind + frustum
	var grass := {}
	for c: Vector2i in [Vector2i(0, 0), Vector2i(1, 0), Vector2i(5, 0)]:
		var gn := Node3D.new()
		host.add_child(gn)
		grass[c] = gn
	var planes: Array[Plane] = [Plane(Vector3(1.0, 0.0, 0.0), 1000.0)]  # everything x < 1000 is behind plane normal? wait: is_point_over(p): normal.dot(p) > d
	# Keep plane that rejects nothing around origin: normal = (0, -1, 0), d = 100 -> -y > 100 never true
	planes = [Plane(Vector3(0.0, -1.0, 0.0), 100.0)]
	nat.call("cull_grass", grass, Vector2(0.0, 0.0), 40.0, planes, behind, true, {"on": false})
	check((grass[Vector2i(0, 0)] as Node3D).visible and not (grass[Vector2i(1, 0)] as Node3D).visible and not (grass[Vector2i(5, 0)] as Node3D).visible,
		"cull_grass shows in-range unhidden chunk and hides behind/out-of-range chunks")

	# Benchmark build_mask & cull_step
	var t_m0 := Time.get_ticks_usec()
	for _i in 100:
		nat.call("build_mask", 0, 0, tiles, floors, [r_bldg, r_silo], foot, silos, spill_in, true)
	var mask_ms := float(Time.get_ticks_usec() - t_m0) / 1000.0
	var t_c0 := Time.get_ticks_usec()
	for i in 200:
		state["at"] = Vector2(float(i) * 0.6, 0.0)
		var cr: Dictionary = nat.call("cull_step", chunks, shares, sheet_size, bake_dirty, composited,
			cull_due, cull_buckets, state, behind)
		state["culled_at"] = cr["culled_at"]
		state["culled_distance"] = cr["culled_distance"]
		state["cull_odo"] = cr["cull_odo"]
		state["cull_next"] = cr["cull_next"]
		state["cull_behind"] = cr["cull_behind"]
	var cull_ms := float(Time.get_ticks_usec() - t_c0) / 1000.0
	print("bench DecorNative: 100 masks %.2f ms (%.3f ms/mask); 200x%d cull_step %.2f ms (%.3f ms/call)" % [
		mask_ms, mask_ms / 100.0, chunks.size(), cull_ms, cull_ms / 200.0])

	host.queue_free()


# --- 3. DiskCacheNative --------------------------------------------------------------------------

func _test_disk_cache_native() -> void:
	var nat: Object = ClassDB.instantiate(&"DiskCacheNative")

	# GCPF parity vs Godot FileAccess.open_compressed across single & multi-block sizes
	for sz: int in [64, 5000, 70000]:
		var src := PackedByteArray()
		src.resize(sz)
		for i in sz:
			src[i] = (i * 13 + 7) & 255
		var framed: PackedByteArray = nat.call("compress_gcpf", src)
		var p := OS.get_user_data_dir().path_join("wc_gcpf_probe_%d.bin" % sz)
		var fg := FileAccess.open_compressed(p, FileAccess.WRITE, FileAccess.COMPRESSION_ZSTD)
		fg.store_buffer(src)
		fg.close()
		var godot_bytes := FileAccess.get_file_as_bytes(p)
		DirAccess.remove_absolute(p)
		check(framed == godot_bytes, "GCPF framing matches FileAccess.open_compressed byte-for-byte (%d B)" % sz)
		var dec: PackedByteArray = nat.call("decompress_gcpf", framed, 0, 1024 * 1024)
		check(dec == src, "decompress_gcpf round-trips %d B payload" % sz)
		var pref: PackedByteArray = nat.call("decompress_gcpf_prefix", framed, 32, 0, 1024 * 1024)
		check(pref == src.slice(0, 32), "decompress_gcpf_prefix returns exact 32-byte prefix (%d B)" % sz)

	# Raw Zstd helper round-trip
	var zsrc := "ZSTD_RAW_ROUND_TRIP_TEST_12345".repeat(20).to_utf8_buffer()
	var zc: PackedByteArray = nat.call("compress_zstd", zsrc)
	var zd: PackedByteArray = nat.call("decompress_zstd", zc, zsrc.size())
	check(zd == zsrc, "compress_zstd / decompress_zstd round-trip")

	# Corrupt GCPF handling
	var sample_src := PackedByteArray([1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26])
	var sample_gcpf: PackedByteArray = nat.call("compress_gcpf", sample_src)
	check((nat.call("decompress_gcpf", PackedByteArray(), 0, 1024) as PackedByteArray).is_empty(), "GCPF rejects empty")
	check((nat.call("decompress_gcpf", sample_gcpf.slice(0, 18), 0, 1024) as PackedByteArray).is_empty(), "GCPF rejects <20B")
	var bad_magic := sample_gcpf.duplicate()
	bad_magic[0] = 0x58
	check((nat.call("decompress_gcpf", bad_magic, 0, 1024) as PackedByteArray).is_empty(), "GCPF rejects bad magic head")
	var bad_tail := sample_gcpf.duplicate()
	bad_tail[bad_tail.size() - 1] = 0x58
	check((nat.call("decompress_gcpf", bad_tail, 0, 1024) as PackedByteArray).is_empty(), "GCPF rejects bad magic tail")
	var bad_mode := sample_gcpf.duplicate()
	bad_mode.encode_u32(4, FileAccess.COMPRESSION_FASTLZ)
	check((nat.call("decompress_gcpf", bad_mode, 0, 1024) as PackedByteArray).is_empty(), "GCPF rejects non-ZSTD mode")
	var bad_unc := sample_gcpf.duplicate()
	bad_unc.encode_u32(12, 10000000)
	check((nat.call("decompress_gcpf", bad_unc, 0, 1024) as PackedByteArray).is_empty(), "GCPF rejects unc_len > max_unc")
	var bad_stream := sample_gcpf.duplicate()
	bad_stream[20] ^= 0xFF
	check((nat.call("decompress_gcpf", bad_stream, 0, 1024) as PackedByteArray).is_empty(), "GCPF rejects corrupted Zstd stream")

	# ZCHK round-trip (32-bit and 64-bit entities + JSON extras)
	var tiles := PackedInt32Array()
	tiles.resize(1024)
	for i in 1024:
		tiles[i] = (i * 3) % 17
	var big_unit: int = 8589934597
	var e64 := PackedInt64Array([big_unit, 1, 512, 768, 4, 42, 2, 1024, 256, 8])
	var e32 := PackedInt32Array([7, 1, 100, 200, 0])
	var xi := PackedInt32Array([0, 1])
	var xe := [{"n": "Alpha"}, {"p": [1.0, 2.0]}]
	var phash: int = -1234567890123456789
	var entries := [
		{"cx": 1, "cy": 2, "rv": 99, "n": 2, "saved": 1700000001, "tiles": tiles, "e": e64, "xi": xi, "xe": xe, "xt": ""},
		{"cx": 2, "cy": 2, "rv": 100, "n": 1, "saved": 1700000002, "tiles": tiles, "e": e32, "xi": PackedInt32Array(), "xe": [], "xt": ""},
	]
	var zchk_raw: PackedByteArray = nat.call("encode_zchk", 0, 0, phash, entries, false)
	var zchk_gz: PackedByteArray = nat.call("encode_zchk", 0, 0, phash, entries, true)
	check(not zchk_raw.is_empty() and not zchk_gz.is_empty(), "encode_zchk produces raw and GCPF payloads")
	# The library writes and checks its own number: raised in the script alone, old copies would stay valid.
	var script_version: int = load("res://scripts/world/chunk_disk_cache.gd").VERSION
	check(zchk_raw.decode_u16(4) == script_version, "kept chunks have chunk_disk_cache.gd's VERSION: %d, %d" % [zchk_raw.decode_u16(4), script_version])

	var dec_raw: Dictionary = nat.call("decode_zchk", zchk_raw, 0, 0, phash, false)
	var dec_gz: Dictionary = nat.call("decode_zchk", zchk_gz, 0, 0, phash, true)
	check(dec_raw.size() == 2 and dec_gz.size() == 2, "decode_zchk restores both chunks (raw and compressed)")
	var ch1: Dictionary = dec_gz[Vector2i(1, 2)]
	var ch2: Dictionary = dec_gz[Vector2i(2, 2)]
	check(int(ch1["rv"]) == 99 and ch1["tiles"] == tiles and ch1["e"] is PackedInt64Array
		and int(ch1["e"][0]) == big_unit and ch1["xi"] == xi and ch1["xe"] == xe,
		"ZCHK 64-bit entities and JSON extras round-trip cleanly")
	check(ch2["e"] is PackedInt32Array and ch2["e"] == e32 and (ch2["xe"] as Array).is_empty(),
		"ZCHK 32-bit entities round-trip cleanly")

	# ZCHK corrupt-header checks
	check((nat.call("decode_zchk", zchk_raw.slice(0, 10), 0, 0, phash, false) as Dictionary).is_empty(), "ZCHK rejects truncated header")
	var zbad_magic := zchk_raw.duplicate()
	zbad_magic[0] = 0x58
	check((nat.call("decode_zchk", zbad_magic, 0, 0, phash, false) as Dictionary).is_empty(), "ZCHK rejects bad magic")
	var zbad_ver := zchk_raw.duplicate()
	zbad_ver.encode_u16(4, 99)
	check((nat.call("decode_zchk", zbad_ver, 0, 0, phash, false) as Dictionary).is_empty(), "ZCHK rejects wrong version")
	check((nat.call("decode_zchk", zchk_raw, 1, 0, phash, false) as Dictionary).is_empty(), "ZCHK rejects wrong rx/ry")
	check((nat.call("decode_zchk", zchk_raw, 0, 0, phash ^ 1, false) as Dictionary).is_empty(), "ZCHK rejects wrong proto_hash")
	check((nat.call("decode_zchk", zchk_raw.slice(0, zchk_raw.size() - 5), 0, 0, phash, false) as Dictionary).is_empty(),
		"ZCHK rejects truncated chunk body")

	# ZLOD round-trip across resolutions 2, 4, 8, 16, 32
	var lod_chunks := []
	for idx_r in LodData.RESOLUTIONS.size():
		var res: int = LodData.RESOLUTIONS[idx_r]
		var n := 32 / res
		var total := n * n
		var tl := PackedInt32Array()
		var pr := PackedInt32Array()
		var fl := PackedByteArray()
		tl.resize(total)
		pr.resize(total)
		fl.resize(total)
		for k in total:
			tl[k] = (k % 5) + 1
			pr[k] = (k / 3) % 4
			fl[k] = k & 7
		var lc := LodData.LodChunk.new()
		lc.cx = idx_r
		lc.cy = -1
		lc.res = res
		lc.rev = 100 + idx_r
		lc.tiles = tl
		lc.protos = pr
		lc.flags = fl
		lod_chunks.append(lc)

	var zlod_raw: PackedByteArray = nat.call("encode_zlod", 0, -1, phash, 777, lod_chunks, false)
	var zlod_gz: PackedByteArray = nat.call("encode_zlod", 0, -1, phash, 777, lod_chunks, true)
	check(not zlod_raw.is_empty() and not zlod_gz.is_empty(), "encode_zlod produces raw and GCPF payloads")

	var hdr_raw: Array = nat.call("read_zlod_header", zlod_raw, 0, -1, phash, false)
	var hdr_gz: Array = nat.call("read_zlod_header", zlod_gz, 0, -1, phash, true)
	check(hdr_raw == [777, 5] and hdr_gz == [777, 5], "read_zlod_header returns [rrev, count] for raw and GCPF")

	var ldec: Array = nat.call("decode_zlod", zlod_gz, 0, -1, phash, true)
	check(ldec.size() == 2 and int(ldec[0]) == 777 and (ldec[1] as Array).size() == 5,
		"decode_zlod restores all 5 resolutions")
	var all_lod_ok := true
	for i in 5:
		var orig: LodData.LodChunk = lod_chunks[i]
		var got: Dictionary = ldec[1][i]
		if int(got["cx"]) != orig.cx or int(got["cy"]) != orig.cy or int(got["res"]) != orig.res \
				or int(got["rv"]) != orig.rev or got["tiles"] != orig.tiles \
				or got["protos"] != orig.protos or got["flags"] != orig.flags:
			all_lod_ok = false
	check(all_lod_ok, "ZLOD RLE round-trip preserves cx, cy, res, rev, tiles, protos, flags across all resolutions")

	# ZLOD corrupt-header checks
	check((nat.call("decode_zlod", zlod_raw.slice(0, 16), 0, -1, phash, false) as Array).is_empty(), "ZLOD rejects truncated header")
	var lbad_magic := zlod_raw.duplicate()
	lbad_magic[0] = 0x58
	check((nat.call("decode_zlod", lbad_magic, 0, -1, phash, false) as Array).is_empty(), "ZLOD rejects bad magic")
	var lbad_ver := zlod_raw.duplicate()
	lbad_ver.encode_u16(4, 99)
	check((nat.call("decode_zlod", lbad_ver, 0, -1, phash, false) as Array).is_empty(), "ZLOD rejects wrong version")
	check((nat.call("decode_zlod", zlod_raw, 1, -1, phash, false) as Array).is_empty(), "ZLOD rejects wrong rx/ry")
	check((nat.call("decode_zlod", zlod_raw, 0, -1, phash ^ 1, false) as Array).is_empty(), "ZLOD rejects wrong proto_hash")
	check((nat.call("decode_zlod", zlod_raw.slice(0, zlod_raw.size() - 4), 0, -1, phash, false) as Array).is_empty(),
		"ZLOD rejects truncated chunk RLE stream")

	# Benchmarks: ZCHK and ZLOD region encode+compress and decompress+decode
	var bench_zchk := []
	for cx in 16:
		for cy in 4:
			bench_zchk.append({"cx": cx, "cy": cy, "rv": 1, "n": 2, "saved": 1, "tiles": tiles, "e": e64, "xi": xi, "xe": xe, "xt": ""})
	var t_ze0 := Time.get_ticks_usec()
	var bz_comp: PackedByteArray
	for _i in 10:
		bz_comp = nat.call("encode_zchk", 0, 0, phash, bench_zchk, true)
	var ze_ms := float(Time.get_ticks_usec() - t_ze0) / 1000.0
	var t_zd0 := Time.get_ticks_usec()
	for _i in 10:
		nat.call("decode_zchk", bz_comp, 0, 0, phash, true)
	var zd_ms := float(Time.get_ticks_usec() - t_zd0) / 1000.0

	var bench_zlod := []
	for cx in 16:
		for cy in 4:
			var lc2 := LodData.LodChunk.new()
			lc2.cx = cx
			lc2.cy = cy
			lc2.res = 2
			lc2.rev = 10
			lc2.tiles = (lod_chunks[0] as LodData.LodChunk).tiles
			lc2.protos = (lod_chunks[0] as LodData.LodChunk).protos
			lc2.flags = (lod_chunks[0] as LodData.LodChunk).flags
			bench_zlod.append(lc2)
	var t_le0 := Time.get_ticks_usec()
	var bl_comp: PackedByteArray
	for _i in 20:
		bl_comp = nat.call("encode_zlod", 0, 0, phash, 10, bench_zlod, true)
	var le_ms := float(Time.get_ticks_usec() - t_le0) / 1000.0
	var t_ld0 := Time.get_ticks_usec()
	for _i in 20:
		nat.call("decode_zlod", bl_comp, 0, 0, phash, true)
	var ld_ms := float(Time.get_ticks_usec() - t_ld0) / 1000.0
	print("bench DiskCacheNative (64 chunks/region): ZCHK enc %.2f ms/reg dec %.2f ms/reg (%d B); ZLOD enc %.2f ms/reg dec %.2f ms/reg (%d B)" % [
		ze_ms / 10.0, zd_ms / 10.0, bz_comp.size(), le_ms / 20.0, ld_ms / 20.0, bl_comp.size()])
