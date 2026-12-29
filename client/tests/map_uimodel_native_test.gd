extends SceneTree
## Verification & benchmarks for AltIconsNative (expansions) and MapLayersNative:
##   godot --headless --audio-driver Dummy --path client -s res://tests/map_uimodel_native_test.gd

const NativeLibrary := preload("res://scripts/native_library.gd")
const TestEnv := preload("res://tests/test_env.gd")

var AltOverlay: Script
var AltArrows: Script
var QualityMarks: Script
var MapLayers: Script
var MapCache: Script
var UiModel: Script
var GroundHeight: Script

var _checks := 0
var _fails := 0


func _check(ok: bool, what: String) -> void:
	_checks += 1
	if not ok:
		_fails += 1
		if _fails <= 30:
			print("FAIL: ", what)


func _initialize() -> void:
	TestEnv.isolate("map-uimodel-native-test")
	_run.call_deferred()


func _run() -> void:
	AltOverlay = load("res://scripts/ui/factorio/alt_overlay.gd")
	AltArrows = load("res://scripts/world/alt_arrows.gd")
	QualityMarks = load("res://scripts/world/quality_marks.gd")
	MapLayers = load("res://scripts/ui/factorio/map_layers.gd")
	MapCache = load("res://scripts/ui/factorio/map_cache.gd")
	UiModel = load("res://scripts/ui/factorio/ui_model.gd")
	GroundHeight = load("res://scripts/world/ground_height.gd")
	if not NativeLibrary.ensure() or not ClassDB.class_exists(&"AltIconsNative") or not ClassDB.class_exists(&"MapLayersNative"):
		print("FAIL: AltIconsNative or MapLayersNative missing (DLL not rebuilt)")
		quit(1)
		return

	_test_alt_chunk_caches_and_layouts()
	_test_alt_movers_arrows_quality()
	_test_map_layers_overlays_and_coverage()
	_test_map_layers_territory_and_trains()
	_test_map_cache_blitting_and_stale()
	_test_ui_model_slots_and_craftable()
	_test_entity_info_hover_dirty_key()
	_run_benchmarks()

	TestEnv.clean()
	print("map_uimodel_native_test: %d checks, %d failures" % [_checks, _fails])
	quit(1 if _fails > 0 else 0)


func _test_alt_chunk_caches_and_layouts() -> void:
	var nat_a: Object = ClassDB.instantiate(&"AltIconsNative")
	var nat_b: Object = ClassDB.instantiate(&"AltIconsNative")
	var anc0 := PackedVector3Array([Vector3(4.5, 1.0, 6.5), Vector3(10.5, 1.5, 8.5)])
	var ref0 := PackedFloat32Array([1.2, 1.2])
	var st0 := PackedInt32Array([0, 1])
	var cn0 := PackedInt32Array([1, 2])
	var sk0 := PackedByteArray([0, 0])
	var off0 := PackedVector2Array([Vector2.ZERO, Vector2(-0.2, 0.0), Vector2(0.2, 0.0)])
	var sd0 := PackedFloat32Array([1.0, 0.5, 0.5])
	var pc0 := PackedFloat32Array([3.0, 5.0, 4103.0])

	var anc1 := PackedVector3Array([Vector3(12.0, 2.0, 14.0)])
	var ref1 := PackedFloat32Array([0.84])
	var st1 := PackedInt32Array([0])
	var cn1 := PackedInt32Array([1])
	var sk1 := PackedByteArray([1])
	var off1 := PackedVector2Array([Vector2(0.1, -0.1)])
	var sd1 := PackedFloat32Array([0.4])
	var pc1 := PackedFloat32Array([9.0])

	# Combined via set_chunk vs joined in C++ via set_chunk_caches
	var j_anc := PackedVector3Array()
	j_anc.append_array(anc0)
	j_anc.append_array(anc1)
	var j_ref := PackedFloat32Array()
	j_ref.append_array(ref0)
	j_ref.append_array(ref1)
	var j_st := PackedInt32Array([0, 1, 3])
	var j_cn := PackedInt32Array([1, 2, 1])
	var j_sk := PackedByteArray([0, 0, 1])
	var j_off := PackedVector2Array()
	j_off.append_array(off0)
	j_off.append_array(off1)
	var j_sd := PackedFloat32Array()
	j_sd.append_array(sd0)
	j_sd.append_array(sd1)
	var j_pc := PackedFloat32Array()
	j_pc.append_array(pc0)
	j_pc.append_array(pc1)

	nat_a.call("set_chunk", Vector2i(1, 2), j_anc, j_ref, j_st, j_cn, j_sk, j_off, j_sd, j_pc)
	var r1 := int(nat_b.call("set_chunk_caches", Vector2i(1, 2), [
		[anc0, ref0, st0, cn0, sk0, off0, sd0, pc0],
		[anc1, ref1, st1, cn1, sk1, off1, sd1, pc1],
	]))
	var r2 := int(nat_b.call("set_chunk_caches", Vector2i(1, 2), [
		[anc0, ref0, st0, cn0, sk0, off0, sd0, pc0],
		[anc1, ref1, st1, cn1, sk1, off1, sd1, pc1],
	]))
	var fwd := Vector3(0.3, -0.8, -0.5).normalized()
	var buf_a: PackedFloat32Array = nat_a.call("build", fwd)
	var buf_b: PackedFloat32Array = nat_b.call("build", fwd)
	_check(r1 == 1 and r2 == 0, "set_chunk_caches reports 1 on add and 0 when unchanged")
	_check(buf_a.to_byte_array() == buf_b.to_byte_array(), "set_chunk_caches matches set_chunk byte-for-byte")
	var r3 := int(nat_b.call("set_chunk_caches", Vector2i(1, 2), []))
	_check(r3 == -1 and int(nat_b.call("chunk_count")) == 0, "set_chunk_caches([]) erases chunk and returns -1")

	var h1 := int(nat_a.call("hash_chunk_cache", anc0, ref0, st0, cn0, sk0, off0, sd0, pc0))
	var h2 := int(nat_a.call("hash_chunk_cache", anc0, ref0, st0, cn0, sk0, off0, sd0, pc0))
	var sd0_mod := sd0.duplicate()
	sd0_mod[0] = 0.99
	var h3 := int(nat_a.call("hash_chunk_cache", anc0, ref0, st0, cn0, sk0, off0, sd0_mod, pc0))
	_check(h1 != 0 and h1 == h2 and h1 != h3, "hash_chunk_cache deterministic and sensitive to changes")

	var pics: PackedFloat32Array = nat_a.call("pack_pics", PackedInt32Array([3, 5]), PackedInt32Array([-1, 0]))
	_check(pics.size() == 2 and is_equal_approx(pics[0], 3.0) and is_equal_approx(pics[1], 4101.0),
		"pack_pics encodes tex_layer + 4096*(mark_layer+1)")

	# Grid & sequence layout parity with AltOverlay
	var grid_ok := true
	for n in [1, 2, 3, 4, 5, 7, 9]:
		var gd_grid: Array = AltOverlay.grid(n)
		var nat_grid: PackedFloat32Array = nat_a.call("grid_layout", n)
		if nat_grid.size() != n * 3:
			grid_ok = false
			break
		for i in n:
			var g_entry: Array = gd_grid[i]
			var gp: Vector2 = g_entry[0]
			var gs: float = float(g_entry[1])
			if not is_equal_approx(nat_grid[i * 3], gp.x) or not is_equal_approx(nat_grid[i * 3 + 1], gp.y) \
					or not is_equal_approx(nat_grid[i * 3 + 2], gs):
				grid_ok = false
	_check(grid_ok, "grid_layout matches AltOverlay.grid for n=1..9")

	var row := ["m", 0.0, 0.25, 0.5, 2, 2, 1.1, -0.3]
	var gd_seq: Array = AltOverlay.sequence_cells(3, row)
	var nat_seq: PackedFloat32Array = nat_a.call("sequence_layout", 3, 0.0, 0.25, 0.5, 2, 2, 1.1, -0.3)
	var seq_ok := nat_seq.size() == gd_seq.size() * 3
	if seq_ok:
		for i in gd_seq.size():
			var se: Array = gd_seq[i]
			var sp: Vector2 = se[0]
			if not is_equal_approx(nat_seq[i * 3], sp.x) or not is_equal_approx(nat_seq[i * 3 + 1], sp.y) \
					or not is_equal_approx(nat_seq[i * 3 + 2], float(se[1])):
				seq_ok = false
	_check(seq_ok, "sequence_layout matches AltOverlay.sequence_cells")


func _test_alt_movers_arrows_quality() -> void:
	var nat: Object = ClassDB.instantiate(&"AltIconsNative")
	var fwd := Vector3(0.0, -0.6, -0.8).normalized()
	var anc := PackedVector3Array([Vector3(0, 1, 0), Vector3(0, 1, -20)])
	var rf := PackedFloat32Array([1.2, 0.55])
	var st := PackedInt32Array([0, 1])
	var cn := PackedInt32Array([1, 1])
	var off := PackedVector2Array([Vector2(0.1, 0.2), Vector2.ZERO])
	var sd := PackedFloat32Array([0.6, 0.55])
	var pc := PackedFloat32Array([7.0, 4100.0])
	var mbuf: PackedFloat32Array = nat.call("pack_mover_icons", fwd, anc, rf, st, cn, off, sd, pc, false, 1.0)
	_check(mbuf.size() == 32, "pack_mover_icons outputs 2 * 16 floats")
	# Farthest along fwd=(0,-0.6,-0.8) has largest dot(fwd, at): at=(0,1,-20) -> +15.4 (farthest); at=(0,1,0) -> -0.6 (closest)
	_check(is_equal_approx(mbuf[14], -20.0) and is_equal_approx(mbuf[30], 0.0),
		"pack_mover_icons sorts farthest-first along view direction")

	# Field lift on movers
	var hill := Image.create(4, 4, false, Image.FORMAT_RF)
	hill.fill(Color(2.5, 0, 0))
	GroundHeight.set_field(hill, Vector2(-10, -25), 10.0)
	GroundHeight.flush()
	nat.call("set_field", GroundHeight.sample_state())
	var mbuf_lifted: PackedFloat32Array = nat.call("pack_mover_icons", fwd, anc, rf, st, cn, off, sd, pc, true, 1.0)
	_check(is_equal_approx(mbuf_lifted[13], 3.5), "pack_mover_icons applies ground height field lift")
	GroundHeight.clear()

	# AltArrows chunk store & packing
	var t0: Transform3D = AltArrows.transform(Vector2(2.0, 3.0), Vector2(0.0, -1.0), 1.0)
	var t1: Transform3D = AltArrows.transform(Vector2(5.0, 1.0), Vector2(1.0, 0.0), 0.5)
	var tf := Transform3D(Basis.IDENTITY, Vector3(3.0, 0.12, 4.0))
	nat.call("arrows_set_chunk", Vector2i(0, 0), 1, [[t0, t1], [], []], {"water": [tf]})
	var xy := PackedInt32Array([0, 0])
	var a_res: Array = nat.call("arrows_build_kind", 0, xy, 4)
	_check(bool(a_res[0]) and int(a_res[1]) == 2 and (a_res[2] as PackedFloat32Array).size() == 4 * 12,
		"arrows_build_kind packs 2 transforms into capacity 4 buffer")
	var gd_pack: PackedFloat32Array = nat.call("pack_xforms_3d", [t0, t1], 4)
	_check((a_res[2] as PackedFloat32Array).to_byte_array() == gd_pack.to_byte_array(),
		"arrows_build_kind matches pack_xforms_3d byte-for-byte")
	var a_same: Array = nat.call("arrows_build_kind", 0, xy, 4)
	_check(not bool(a_same[0]) and int(a_same[1]) == 2, "arrows_build_kind skips rebuild when chunk version unchanged")
	var f_res: Dictionary = nat.call("arrows_build_fluids", xy, {"water": 2, "steam": 2})
	_check(f_res.has("water") and bool((f_res["water"] as Array)[0]) and int((f_res["water"] as Array)[1]) == 1,
		"arrows_build_fluids packs active fluid layer")

	# QualityMarks point packing parity
	var qpts := PackedVector3Array([Vector3(1.5, 0.35, 2.5), Vector3(-3.0, 0.2, 4.0)])
	var qbuf: PackedFloat32Array = nat.call("pack_points_mm", qpts, 0.42, 4)
	var qbuf_arr: PackedFloat32Array = nat.call("pack_points_arr_mm", [qpts[0], qpts[1]], 0.42, 4)
	var qbuf_join: PackedFloat32Array = nat.call("join_points_mm", [PackedVector3Array([qpts[0]]), PackedVector3Array([qpts[1]])], 0.42, 4)
	_check(qbuf.size() == 48 and qbuf.to_byte_array() == qbuf_arr.to_byte_array() and qbuf.to_byte_array() == qbuf_join.to_byte_array(),
		"pack_points_mm / pack_points_arr_mm / join_points_mm match byte-for-byte")
	_check(is_equal_approx(qbuf[0], 0.42) and is_equal_approx(qbuf[3], 1.5) and is_equal_approx(qbuf[7], 0.35) and is_equal_approx(qbuf[11], 2.5),
		"pack_points_mm packs scale and origin in Transform3D 12-float layout")


func _test_map_layers_overlays_and_coverage() -> void:
	var nat: Object = ClassDB.instantiate(&"MapLayersNative")
	var ov0 := [
		["e", 10.0, 12.0, 4.5],
		["t", 14.0, 16.0, 18.0],
		["l", 20.0, 20.0, 25.0, 55.0],
		["w", 10.0, 12.0, 20.0, 20.0],
		["b", 5.0, 6.0],
		["g", 8.0, 9.0, 2, 0],
		["c", 15.0, 16.0, "iron-gear-wheel"],
		["s", 22.0, 24.0, "Iron Drop", 1],
	]
	var mask1 := int(nat.call("set_chunk_chart", Vector2i(0, 0), true, 1200, ov0))
	var mask2 := int(nat.call("set_chunk_chart", Vector2i(0, 0), true, 1200, ov0))
	var mask3 := int(nat.call("set_chunk_chart", Vector2i(0, 0), true, 1500, ov0))
	_check(mask1 == 63 and mask2 == 0 and mask3 == 1,
		"set_chunk_chart returns bitmask 63 first, 0 unchanged, 1 for pollution-only (%d/%d/%d)" % [mask1, mask2, mask3])

	var er: PackedFloat32Array = nat.call("query_electric_rects", Vector2(16, 16), Vector2(40, 40), 2.0, Vector2(200, 200))
	_check(er.size() == 4 and is_equal_approx(er[2], 18.0) and is_equal_approx(er[3], 18.0),
		"query_electric_rects transforms and batches electric supply areas")
	var tc: PackedFloat32Array = nat.call("query_turret_circles", Vector2(16, 16), Vector2(40, 40), 2.0, Vector2(200, 200))
	_check(tc.size() == 3 and is_equal_approx(tc[2], 36.0), "query_turret_circles batches turret circles")
	# An artillery turret far outside the view whose range's edge crosses it; not one that covers it all or doesn't reach.
	var ring := func(x: float, r: float) -> int:
		return int(nat.call("set_chunk_chart", Vector2i(int(x) / 32, 0), true, 0, [["a", x, 16.0, r]]))
	var far_mask: int = ring.call(576.0, 560.0)
	var same_mask: int = ring.call(576.0, 560.0)
	var wider_mask: int = ring.call(576.0, 570.0)
	ring.call(640.0, 900.0)
	ring.call(704.0, 560.0)
	var ac: PackedFloat32Array = nat.call("query_artillery_circles", Vector2(16, 16), Vector2(40, 40), 2.0, Vector2(200, 200))
	_check(far_mask == 65 and same_mask == 0 and wider_mask == 64 and ac == PackedFloat32Array([1220.0, 100.0, 1140.0]),
		"A4: artillery ranges: a bit of their own, drawn where their edge crosses the view (%d/%d/%d %s)" % [far_mask, same_mask, wider_mask, ac])
	var wl: PackedVector2Array = nat.call("query_wire_lines", Vector2(16, 16), Vector2(40, 40), 2.0, Vector2(200, 200))
	_check(wl.size() == 2, "query_wire_lines returns segment endpoints")

	# Roboport dedup against ports
	var ports := PackedInt32Array([20 * 256, 20 * 256, 25 * 256, 55 * 256, 100 * 256, 100 * 256, 25 * 256, 55 * 256])
	var rrects: PackedFloat32Array = nat.call("query_roboport_rects", ports, 2, Vector2(16, 16), Vector2(40, 40), 2.0, Vector2(200, 200), 60.0)
	_check(rrects.size() == 4, "query_roboport_rects deduplicates chart 'l' row against mrp ports")

	var marks: Array = nat.call("query_marks", Vector2(16, 16), Vector2(40, 40), 2.0, Vector2(200, 200), 15)
	_check((marks[0] as PackedVector2Array).size() == 1 and (marks[1] as PackedVector2Array).size() == 1 \
		and (marks[3] as PackedVector2Array).size() == 1 and (marks[5] as PackedVector2Array).size() == 1 \
		and (marks[4] as PackedStringArray)[0] == "iron-gear-wheel" and (marks[6] as PackedStringArray)[0] == "Iron Drop",
		"query_marks separates and packs b/g/c/s marks")

	# Unseen runs with char + radar + roboport coverage
	nat.call("clear_overlays")
	for cx in [-2, -1, 0, 1, 2]:
		nat.call("set_chunk_chart", Vector2i(cx, 2), true, 0, [])
	nat.call("set_coverage", [Rect2i(0, 2, 1, 1)], true, false, PackedInt32Array())
	var runs: PackedInt32Array = nat.call("compute_unseen_runs", Vector2i(-4, 0), Vector2i(4, 4), Vector2(900, 900), true, 112.0, true)
	# (0,2) is covered -> splits [-2..2] into [-2,-1] (len 2) and [1,2] (len 2)
	_check(runs == PackedInt32Array([-2, 2, 2, 1, 2, 2]),
		"compute_unseen_runs merges consecutive unseen chunks and splits on covered chunks (%s)" % [runs])
	# A roboport of a very wide radius (40,000 tiles) covers without a list of every chunk.
	var t_wide := Time.get_ticks_usec()
	nat.call("set_coverage", [], true, false, PackedInt32Array([0, 0, 0, 40000 * 256]))
	var wide_us := Time.get_ticks_usec() - t_wide
	var wide_runs: PackedInt32Array = nat.call("compute_unseen_runs", Vector2i(-4, 0), Vector2i(4, 4), Vector2(900, 900), false, 112.0, true)
	_check(wide_runs.is_empty() and wide_us < 200000, "a wide roboport covers in %d us (%s)" % [wide_us, wide_runs])
	# An ingredient amount over 32 bits is held at the largest one.
	var wide_recipe: Array = [{"name": "w", "hand": true, "server_craftable": -1, "ingredients": [["iron-plate", 1 << 32]]}]
	nat.call("set_recipes_table", wide_recipe)
	_check((nat.call("compute_craftable_counts", {"iron-plate": 5}, 1 << 30) as PackedInt32Array)[0] == 0,
		"an ingredient amount over 32 bits: none craftable")
	var s_near1 := int(nat.call("near_coverage_sig", Vector2(10, 10), 112.0))
	var s_near2 := int(nat.call("near_coverage_sig", Vector2(500, 500), 112.0))
	_check(s_near1 != s_near2, "near_coverage_sig changes as character moves")


func _test_map_layers_territory_and_trains() -> void:
	var nat: Object = ClassDB.instantiate(&"MapLayersNative")
	var chunks_xy := PackedInt32Array([0, 0, 1, 0])
	var edges := PackedVector2Array([Vector2(0, 0), Vector2(32, 0), Vector2(0, 0), Vector2(0, 32)])
	var mesh_arr: Array = nat.call("build_territory_mesh", chunks_xy, edges, 1.5, true)
	var verts: PackedVector2Array = mesh_arr[Mesh.ARRAY_VERTEX]
	var uvs: PackedVector2Array = mesh_arr[Mesh.ARRAY_TEX_UV]
	var idx: PackedInt32Array = mesh_arr[Mesh.ARRAY_INDEX]
	_check(verts.size() == 16 and idx.size() == 24 and is_equal_approx(uvs[0].y, 0.0) and is_equal_approx(uvs[8].y, 1.0),
		"build_territory_mesh outputs ground + border quads with expected UVs")

	var cars := PackedInt32Array([10 * 256, 10 * 256, 250, 6 * 256, 2 * 256, 0xFF8040, 999 * 256, 999 * 256, 0, 1536, 512, 0x112233])
	var tbatch: PackedFloat32Array = nat.call("batch_trains", cars, Vector2(10, 10), Vector2(20, 20), 2.0, Vector2(200, 200))
	_check(tbatch.size() == 8 and is_equal_approx(tbatch[0], 100.0) and is_equal_approx(tbatch[5], 1.0),
		"batch_trains culls off-screen cars and transforms visible cars")


func _test_map_cache_blitting_and_stale() -> void:
	var nat: Object = ClassDB.instantiate(&"MapLayersNative")
	var page_buf := PackedByteArray()
	page_buf.resize(256 * 256 * 4)
	page_buf.fill(0)
	var src_img := Image.create(4, 4, false, Image.FORMAT_RGB8)
	src_img.fill(Color(0.25, 0.5, 0.75, 1.0))
	src_img.set_pixel(3, 3, Color(1.0, 0.0, 0.0, 1.0))
	page_buf = nat.call("blit_chart_to_page", page_buf, 256, src_img.get_data(), 4, 4, Image.FORMAT_RGB8, 2, 1, 16)
	var page_img := Image.create_from_data(256, 256, false, Image.FORMAT_RGBA8, page_buf)

	var ref_src := src_img.duplicate()
	ref_src.convert(Image.FORMAT_RGBA8)
	ref_src.resize(16, 16, Image.INTERPOLATE_NEAREST)
	var ref_page := Image.create(256, 256, false, Image.FORMAT_RGBA8)
	ref_page.fill(Color(0, 0, 0, 0))
	ref_page.blit_rect(ref_src, Rect2i(0, 0, 16, 16), Vector2i(32, 16))
	_check(page_img.get_data() == ref_page.get_data(),
		"blit_chart_to_page RGB8+nearest-resize matches Godot Image.convert/resize/blit_rect byte-for-byte")

	var rgba_direct: PackedByteArray = nat.call("chart_rgb_to_rgba", 2, [[10, 20, 30], [200, 100, 50]], [0, 1, 1, 0], 16)
	_check(rgba_direct.size() == 16 * 16 * 4 and rgba_direct[0] == 10 and rgba_direct[3] == 255,
		"chart_rgb_to_rgba decodes palette and nearest-resizes to RGBA8")

	# Stale runs & trim block
	nat.call("cache_reset")
	nat.call("cache_set_charted", Vector2i(1, 1), 100.0)
	nat.call("cache_set_uncharted", Vector2i(0, 0))
	var runs: Array = nat.call("stale_runs", Rect2i(0, 0, 3, 2), 50.0)
	_check(runs == [Rect2i(1, 0, 2, 1), Rect2i(0, 1, 3, 1)],
		"stale_runs skips uncharted and joins row spans like MapCache._stale (%s)" % [runs])
	var trimmed: Rect2i = nat.call("trim_block", Rect2i(0, 0, 10, 10), 3)
	_check(trimmed == Rect2i(0, 0, 10, 10), "trim_block keeps frontier around wanted chunks")


func _test_ui_model_slots_and_craftable() -> void:
	var nat: Object = ClassDB.instantiate(&"MapLayersNative")
	var raw_slots := [["iron-plate", 50], 0, ["copper-plate", 20, "rare", 500, 800]]
	var dicts: Array = nat.call("slot_dicts_from_protocol", raw_slots, 4)
	_check(dicts.size() == 4 and (dicts[0] as Dictionary)["item"] == "iron-plate" \
		and (dicts[2] as Dictionary)["quality"] == "rare" and (dicts[3] as Dictionary).is_empty(),
		"slot_dicts_from_protocol parses stacks and pads empty slots")

	var old_slots := [{"item": "iron-plate", "count": 10}, {"item": "copper-plate", "count": 5}, {}]
	var old_hl := [0, 5000, 0]
	var new_slots := [{"item": "iron-plate", "count": 15}, {"item": "copper-plate", "count": 5}, {"item": "coal", "count": 3}]
	var diff: Array = nat.call("diff_inventory_slots", old_slots, old_hl, new_slots, true, 2000)
	var counts: Dictionary = diff[0]
	var next_hl: PackedInt64Array = diff[1]
	_check(int(counts.get("iron-plate", 0)) == 15 and int(counts.get("coal", 0)) == 3 \
		and next_hl[0] == 3000 and next_hl[1] == 5000 and next_hl[2] == 3000,
		"diff_inventory_slots computes counts and highlight expiries (%s)" % [next_hl])

	# Craftable recount parity against UiModel._update_craftable
	var m: Object = UiModel.new()
	var recs := [
		{"name": "iron-gear-wheel", "ingredients": [["iron-plate", 2]], "products": [["iron-gear-wheel", 1]], "order": "a"},
		{"name": "electronic-circuit", "ingredients": [["iron-plate", 1], ["copper-cable", 3]], "products": [["electronic-circuit", 1]], "order": "b"},
		{"name": "engine-unit", "hand": false, "ingredients": [["steel-plate", 1]], "products": [["engine-unit", 1]], "order": "c"},
	]
	m.set_recipe_details(recs)
	m.set_inventory_slots([["iron-plate", 10], ["copper-cable", 9]], 10)
	_check(int(m.recipe("iron-gear-wheel")["craftable"]) == 5 \
		and int(m.recipe("electronic-circuit")["craftable"]) == 3 \
		and int(m.recipe("engine-unit")["craftable"]) == 0,
		"UiModel craftable recount matches direct ingredient counts via MapLayersNative")


func _test_entity_info_hover_dirty_key() -> void:
	var nat: Object = ClassDB.instantiate(&"MapLayersNative")
	var e1 := {"a": 1, "b": [2, "x"]}
	var e2 := {"b": [2, "x"], "a": 1}
	var fx1 := {"pr": 100, "ps": 20, "bn": 0, "at": 500, "el": {"mx": 1000}, "inv": [["in", [["iron-plate", 3]]]]}
	var fx2 := {"pr": 999, "ps": 40, "bn": 250, "at": 900, "el": {"mx": 1000}, "inv": [["in", [["iron-plate", 3]]]]}
	var fx3 := {"pr": 999, "ps": 40, "bn": 250, "at": 900, "el": {"mx": 2000}, "inv": [["in", [["iron-plate", 3]]]]}
	var fx4 := {"el": {"mx": 1000}, "inv": [["in", [["iron-plate", 3]]]]}
	var k1 := str(nat.call("hover_dirty_key", 101, e1, 1.0, 1, ["recipe", "iron-gear-wheel"], 7, fx1, 0, 42))
	var k2 := str(nat.call("hover_dirty_key", 101, e2, 1.0, 1, ["recipe", "iron-gear-wheel"], 7, fx2, 0, 42))
	var k3 := str(nat.call("hover_dirty_key", 101, e2, 1.0, 1, ["recipe", "iron-gear-wheel"], 7, fx3, 0, 42))
	var k4 := str(nat.call("hover_dirty_key", 101, e2, 1.0, 1, ["recipe", "iron-gear-wheel"], 7, fx4, 0, 42))
	_check(k1.length() == 32 and k1 == k2, "hover_dirty_key ignores bar values (pr/ps/bn/at) and dict order")
	_check(k1 != k3 and k1 != k4, "hover_dirty_key detects changed effects and presence of pr/bn")


func _run_benchmarks() -> void:
	var alt_nat: Object = ClassDB.instantiate(&"AltIconsNative")
	var map_nat: Object = ClassDB.instantiate(&"MapLayersNative")

	# 1. AltIconsNative 60-chunk set_chunk_caches + build
	var anc := PackedVector3Array()
	var rf := PackedFloat32Array()
	var st := PackedInt32Array()
	var cn := PackedInt32Array()
	var sk := PackedByteArray()
	var off := PackedVector2Array()
	var sd := PackedFloat32Array()
	var pc := PackedFloat32Array()
	for ei in 40:
		anc.append(Vector3(float(ei % 10) * 2.0, 1.0, float(ei / 10) * 2.0))
		rf.append(1.2)
		st.append(ei * 2)
		cn.append(2)
		sk.append(0)
		off.append(Vector2(-0.25, 0.0))
		off.append(Vector2(0.25, 0.0))
		sd.append(0.5)
		sd.append(0.5)
		pc.append(1.0)
		pc.append(4100.0)
	var t0 := Time.get_ticks_usec()
	for ci in 60:
		alt_nat.call("set_chunk_caches", Vector2i(ci % 10, ci / 10), [[anc, rf, st, cn, sk, off, sd, pc]])
	var set_ms := (Time.get_ticks_usec() - t0) / 1000.0
	t0 = Time.get_ticks_usec()
	var joined: PackedFloat32Array = alt_nat.call("build", Vector3(0.3, -0.8, -0.5).normalized())
	var build_ms := (Time.get_ticks_usec() - t0) / 1000.0

	# 2. pack_mover_icons 500 movers
	var manc := PackedVector3Array()
	var mrf := PackedFloat32Array()
	var mst := PackedInt32Array()
	var mcn := PackedInt32Array()
	var moff := PackedVector2Array()
	var msd := PackedFloat32Array()
	var mpc := PackedFloat32Array()
	for i in 500:
		manc.append(Vector3(float(i % 50) * 2.0, 0.5, float(i / 50) * 2.0))
		mrf.append(0.55)
		mst.append(i)
		mcn.append(1)
		moff.append(Vector2.ZERO)
		msd.append(0.55)
		mpc.append(2.0)
	t0 = Time.get_ticks_usec()
	var mbuf: PackedFloat32Array = alt_nat.call("pack_mover_icons", Vector3(0, -0.7, -0.7).normalized(), manc, mrf, mst, mcn, moff, msd, mpc, false, 1.0)
	var movers_us := Time.get_ticks_usec() - t0

	# 3. pack_points_mm 2000 quality badges
	var qpts := PackedVector3Array()
	for i in 2000:
		qpts.append(Vector3(float(i), 0.35, float(i % 64)))
	t0 = Time.get_ticks_usec()
	var qbuf: PackedFloat32Array = alt_nat.call("pack_points_mm", qpts, 0.42, 2048)
	var q_us := Time.get_ticks_usec() - t0

	# 4. MapLayersNative 256-chunk queries & unseen runs
	var ov_sample := [["e", 5.0, 5.0, 4.5], ["t", 10.0, 10.0, 18.0], ["w", 5.0, 5.0, 12.0, 12.0], ["b", 3.0, 4.0]]
	for cy in 16:
		for cx in 16:
			map_nat.call("set_chunk_chart", Vector2i(cx, cy), true, 400, ov_sample)
	map_nat.call("set_coverage", [Rect2i(2, 2, 4, 4)], true, false, PackedInt32Array())
	t0 = Time.get_ticks_usec()
	var qer: PackedFloat32Array = map_nat.call("query_electric_rects", Vector2(256, 256), Vector2(300, 300), 1.0, Vector2(1000, 1000))
	var qun: PackedInt32Array = map_nat.call("compute_unseen_runs", Vector2i(0, 0), Vector2i(15, 15), Vector2(0, 0), true, 112.0, true)
	var map_us := Time.get_ticks_usec() - t0

	# 5. blit_chart_to_page 256 chunks
	var pbuf := PackedByteArray()
	pbuf.resize(256 * 256 * 4)
	var src_rgb := PackedByteArray()
	src_rgb.resize(8 * 8 * 3)
	t0 = Time.get_ticks_usec()
	for ci in 256:
		pbuf = map_nat.call("blit_chart_to_page", pbuf, 256, src_rgb, 8, 8, Image.FORMAT_RGB8, ci % 16, ci / 16, 16)
	var blit_ms := (Time.get_ticks_usec() - t0) / 1000.0

	# 6. diff_inventory_slots + recount_craftable (110 slots x 600 recipes)
	var items := ["iron-plate", "copper-plate", "steel-plate", "iron-gear-wheel", "copper-cable", "coal", "stone"]
	var rlist: Array = []
	for i in 600:
		rlist.append({"name": "r%d" % i, "hand": true, "server_craftable": -1,
			"ingredients": [[items[i % items.size()], 2], [items[(i + 3) % items.size()], 1]]})
	map_nat.call("set_recipes_table", rlist)
	var s1: Array = []
	var s2: Array = []
	var hl: Array = []
	for i in 110:
		s1.append({"item": items[i % items.size()], "count": 50})
		s2.append({"item": items[(i + 1) % items.size()], "count": 55})
		hl.append(0)
	t0 = Time.get_ticks_usec()
	var sd_res: Array = map_nat.call("diff_inventory_slots", s1, hl, s2, true, 1000)
	var rc_cnt := int(map_nat.call("recount_craftable", rlist, sd_res[0], 1 << 30))
	var ui_us := Time.get_ticks_usec() - t0

	# 7. hover_dirty_key x1000 vs JSON.stringify x1000
	var extra := {"r": "electronic-circuit", "d": 1}
	var fx := {"pr": 123, "ps": 20, "bn": 0, "at": 456, "el": {"mx": 150000, "mn": 5000, "e": 2200, "b": 2600},
		"io": {"i": [["item", "copper-cable", 3000]], "o": [["item", "electronic-circuit", 1000]]},
		"inv": [["input", [["iron-plate", 10], ["copper-cable", 12]]], ["output", [["electronic-circuit", 5]]]]}
	t0 = Time.get_ticks_usec()
	for _i in 1000:
		map_nat.call("hover_dirty_key", 101, extra, 1.0, 1, ["recipe", "electronic-circuit"], 7, fx, 0, 12345)
	var hk_nat_ms := (Time.get_ticks_usec() - t0) / 1000.0
	t0 = Time.get_ticks_usec()
	for _i in 1000:
		var shown := fx.duplicate()
		for k in ["pr", "ps", "bn", "at"]:
			shown.erase(k)
		var _s := "%s|%s|%s|%s|%s|%d|%s|%d|%d|%s|%s" % ["101", JSON.stringify(extra), 1.0, 1,
			JSON.stringify(["recipe", "electronic-circuit"]), 7, JSON.stringify(shown), 0, 12345, fx.has("pr"), fx.has("bn")]
	var hk_gd_ms := (Time.get_ticks_usec() - t0) / 1000.0

	print("BENCH alt_set_60chunks=%.2fms alt_build_4800inst=%.2fms movers_500=%dus(%d) qmarks_2000=%dus(%d) map_256chunks=%dus(er=%d,un=%d) blit_256=%0.2fms ui_diff_600rec=%dus(chg=%d) hover_key_1000=nat:%.2fms/gd:%.2fms"
		% [set_ms, build_ms, movers_us, mbuf.size() / 16, q_us, qbuf.size() / 12, map_us, qer.size() / 4, qun.size() / 3,
			blit_ms, ui_us, rc_cnt, hk_nat_ms, hk_gd_ms])
