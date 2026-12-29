extends SceneTree
## Belt v2 GPU drawing (`--belt-v2-draw=gpu`, belt_lines_draw_gpu.cpp, belt_lines_v2_gpu.gd,
## belt_lines_v2.gdshaderinc): headless verification of CPU vs GPU parity, 4-entry history,
## >4-keyframe blocks, 0-byte steady uploads, dirty-page locality, high-tick auto-rebase,
## native sliced LOD re-banding, BeltLinesDraw/ItemCards/BeltTruthLog/MV toggle, and
## deferred setters / frame_skip / clear / re-attach.
##
##   godot --headless --audio-driver Dummy --path client -s res://tests/belt_lines_v2_gpu_test.gd

const NativeLibrary := preload("res://scripts/native_library.gd")
const BeltLinesDraw := preload("res://scripts/world/belt_lines_draw.gd")
const BeltLinesV2Gpu := preload("res://scripts/world/belt_lines_v2_gpu.gd")
const BeltMv := preload("res://scripts/world/belt_mv.gd")
const BeltTruthLog := preload("res://scripts/world/belt_truth_log.gd")
const ItemCards := preload("res://scripts/world/item_cards.gd")
const Switches := preload("res://scripts/switches.gd")
const GpuDecode := preload("res://tests/belt_v2_gpu_decode.gd")
const BeltItems := preload("res://scripts/world/belt_items.gd")

const GAP := 64
const END_DEAD := 0
const END_SINK := 1
const SH_STRAIGHT := 0
const SH_CURVE := 1
const SH_HIDDEN := 2
const K_STRAIGHT := 1
const K_CURVE := 2
const K_UG_HIDDEN := 4
const VARIANT_STEP := ItemCards.VARIANT_STEP
const BAND_STEP := ItemCards.BAND_STEP

var fails := 0
var checks := 0


func _init() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_exists("BeltLinesDrawNative"):
		print("belt_lines_v2_gpu_test: SKIP (no native library with BeltLinesDrawNative)")
		quit(0)
		return
	_test_cpu_gpu_parity()
	_test_hist4_and_kf6_and_prebirth()
	_test_steady_zero_upload()
	_test_dirty_page_locality()
	_test_high_tick_and_rebase()
	_test_sliced_lod_rebanding()
	_test_lod_edge_hyst_and_ready_guard()
	_test_node_truth_and_mv_toggle()
	_test_gpu_handover_requires_applied_frame()
	_test_defer_skip_clear_reattach()
	_test_item_yaw_and_underground_and_pile_compaction()
	_test_view_line_scoping_and_layer_sizes()
	_test_analytical_back_hold_and_ease()
	_test_review_regressions()
	_test_v2_gpu_back_regression()
	_test_gpu_thread_parity()
	_test_gpu_snap_exact_parity_regressions()
	_test_layer_cap()
	_test_wave2a_tight_bounds()
	_test_wave2a_variant_collapse_and_shadows()
	_test_wave2a_param_dedup()
	_test_wave2a_compact_tight()
	_test_wave2a_fast_fetch_parity()
	_test_busfix_regressions()
	_test_gpu_fastpath()
	_test_jump_hold_no_packed_hole()
	_test_packed_back_hold()
	_test_delayed_intervals(false)
	_test_delayed_intervals(true)
	_test_packed_ease()
	_test_staged_pages_released()
	_test_concurrent_gpu_stage_and_zoom_reband_safety()
	_test_mv_scoped_block_bump_and_parity()
	_test_band_ready_frame0_and_budgeted_pending()
	_test_gpu_headroom_and_clear_readiness()
	_test_swarm_lifecycle_and_recycled_pool_top()
	_test_swarm_staged_requeue_and_upload_refused()
	_test_swarm_itemcards_reset_and_attach_no_flash()
	_test_swarm_material_change_g5_parity()
	_test_swarm_patch_seq_guard_b1()
	_test_swarm_turn_ghost_default_on_b2()
	_test_swarm_lod_bands_and_shadow_audit()
	_test_incremental_walk_patch()
	_test_packed_hold_back_strict_guard()
	_test_nonblocking_attach()
	_test_gpu_worker_shadow_mv_release_and_snap_delta()
	_test_pipe1_truth_uses_presented_gen()
	_test_pipe1_draw_sq_per_job_snapshot()
	_test_presented_radius_shrink_seam_ownership()
	_test_pipe1_delayed_worker_dt0()
	_test_gpu_mv_uid_reorder_and_prev_buf()
	_test_seam_hold_vis_cache()
	print("belt_lines_v2_gpu_test: %d checks, %d failures" % [checks, fails])
	print("belt_lines_v2_gpu_test: %s" % ("PASS" if fails == 0 else "FAIL"))
	quit(1 if fails > 0 else 0)


func _test_wave2a_tight_bounds() -> void:
	# Two distant lines with separate item kinds verify per-kind tight AABBs vs whole-square bounds
	var pieces := PackedInt64Array()
	var metas := PackedInt64Array()
	var items := PackedInt64Array()
	var ka := [8100, 8101]
	var la := [2048, 2048]
	pieces.append_array(_chain(ka, la, 8, END_DEAD))
	metas.append_array(_metas(ka, la, 0.0, 0.0))
	var pka := _packed(10, 6, 81000)
	items.append_array(_items_at_places(pka[0], pka[1], ka, la, 1, 1))
	var kb := [8200, 8201]
	var lb := [2048, 2048]
	pieces.append_array(_chain(kb, lb, 8, END_DEAD))
	metas.append_array(_metas(kb, lb, 200.0, 200.0))
	var pkb := _packed(10, 6, 82000)
	items.append_array(_items_at_places(pkb[0], pkb[1], kb, lb, 2, 1))
	var e := _build_engine(pieces, items, 100)
	var pair := _make_snap_pair(e, metas)
	var gpu: RefCounted = pair[1]
	_ok(bool(gpu.call("get_gpu_tight_bounds")), "w2a1. gpu_tight_bounds defaults on")
	gpu.call("capture")
	e.call("step_to", 105)
	gpu.call("capture")
	gpu.call("set_view", -20.0, -20.0, 240.0, 240.0)
	var res_on: Dictionary = gpu.call("gpu_frame", PackedInt64Array(), 102.0, false, 0)
	var b1 := AABB()
	var b2 := AABB()
	var found_b1 := false
	var found_b2 := false
	for k_v in (res_on.get("kinds", []) as Array):
		var k: Array = k_v
		if k.size() < 5:
			continue
		var iid := ItemCards.item_of(int(k[0]))
		if iid == 1 and not found_b1:
			b1 = k[4]
			found_b1 = true
		elif iid == 2 and not found_b2:
			b2 = k[4]
			found_b2 = true
	_ok(found_b1 and found_b2, "w2a1. tight bounds entries emitted for both kinds (b1=%s b2=%s)" % [found_b1, found_b2])
	_ok(b1.end.x < 40.0 and b2.position.x > 180.0 and b2.position.z > 180.0 and not b1.intersects(b2),
		"w2a1. tight bounds separate distant kinds (b1=%s b2=%s)" % [b1, b2])
	gpu.call("set_gpu_tight_bounds", false)
	_ok(not bool(gpu.call("get_gpu_tight_bounds")), "w2a1. set_gpu_tight_bounds(false) toggles off")
	var res_off: Dictionary = gpu.call("gpu_frame", PackedInt64Array(), 102.5, false, 0)
	var b1_off := AABB()
	var b2_off := AABB()
	for k_v in (res_off.get("kinds", []) as Array):
		var k: Array = k_v
		if k.size() < 5:
			continue
		var iid := ItemCards.item_of(int(k[0]))
		if iid == 1:
			b1_off = k[4]
		elif iid == 2:
			b2_off = k[4]
	_ok(b1_off.intersects(b2_off) and b1_off == b2_off and b1_off.end.x >= 210.0,
		"w2a1. gpu_tight_bounds=false uses whole-square bounds (b1=%s b2=%s)" % [b1_off, b2_off])
	var draw_cli := BeltLinesDraw.new()
	draw_cli.gpu_tight_bounds = false
	_ok(not draw_cli.gpu_tight_bounds and not bool(draw_cli.native.call("get_gpu_tight_bounds")),
		"w2a1. gpu_tight_bounds=false disables tight bounds on BeltLinesDraw")
	draw_cli.free()


func _test_wave2a_variant_collapse_and_shadows() -> void:
	# Part A: Band 1 variant collapse when gpu_vars_all == false (default) vs true
	var pieces := PackedInt64Array()
	var metas := PackedInt64Array()
	var items := PackedInt64Array()
	var kc := [8300, 8301]
	var lc := [2048, 2048]
	pieces.append_array(_chain(kc, lc, 8, END_DEAD))
	metas.append_array(_metas(kc, lc, 24.0, 0.0))
	var pkc := _packed(10, 8, 83000)
	items.append_array(_items_at_places(pkc[0], pkc[1], kc, lc, 1, 1))
	var e := _build_engine(pieces, items, 100)
	var pair := _make_snap_pair(e, metas)
	var gpu: RefCounted = pair[1]
	gpu.call("set_kind_full", 1, 3, 0.04, 0.08, true)
	gpu.call("capture")
	e.call("step_to", 105)
	gpu.call("capture")
	gpu.call("set_view", -20.0, -20.0, 100.0, 40.0)
	gpu.call("set_lod_bands", true, Vector3(0.0, 0.1, 0.0), 10.0, 80.0, Vector2.ZERO)
	_ok(not bool(gpu.call("get_gpu_vars_all")), "w2a2. gpu_vars_all defaults false (close)")
	var res_close: Dictionary = gpu.call("gpu_frame", PackedInt64Array(), 102.0, false, 0)
	var b1_vars_close := []
	for k_v in (res_close.get("kinds", []) as Array):
		var k: Array = k_v
		var key := int(k[0])
		if ItemCards.item_of(key) == 1 and ItemCards.band_of(key) == 1 and int(k[2]) > 0:
			b1_vars_close.append(ItemCards.variant_of(key))
	_ok(b1_vars_close.size() == 1 and int(b1_vars_close[0]) == 0,
		"w2a2. Band 1 collapses variants to 0 under gpu_vars_all=false (vars=%s)" % [b1_vars_close])
	gpu.call("set_gpu_vars_all", true)
	var res_all: Dictionary = gpu.call("gpu_frame", PackedInt64Array(), 102.5, false, 0)
	var b1_vars_all := {}
	for k_v in (res_all.get("kinds", []) as Array):
		var k: Array = k_v
		var key := int(k[0])
		if ItemCards.item_of(key) == 1 and ItemCards.band_of(key) == 1 and int(k[2]) > 0:
			b1_vars_all[ItemCards.variant_of(key)] = true
	_ok(b1_vars_all.size() >= 2,
		"w2a2. gpu_vars_all=true restores multi-variant Band 1 records (vars=%s)" % [b1_vars_all.keys()])

	# Part B: ItemCards _suppress_variant_shadow only suppresses record_tex == 1 (v1 lattice), NOT record_tex == 2 (v2 GPU)
	var CardsScript := preload("res://scripts/world/item_cards.gd")
	var cards := CardsScript.new()
	cards.gpu_vars_all = false
	cards.record_tex = 2
	var v1_key := 1 + ItemCards.VARIANT_STEP
	_ok(not bool(cards.call("_suppress_variant_shadow", v1_key)) and not bool(cards.call("_suppress_variant_shadow", 1)),
		"w2a2. record_tex=2 keeps variant shadows when gpu_vars_all=false")
	cards.gpu_vars_all = true
	_ok(not bool(cards.call("_suppress_variant_shadow", v1_key)),
		"w2a2. record_tex=2 allows variant shadows when gpu_vars_all=true")
	cards.record_tex = 1
	_ok(bool(cards.call("_suppress_variant_shadow", v1_key)) and not bool(cards.call("_suppress_variant_shadow", 1)),
		"w2a2. record_tex=1 suppresses extra variant shadows")
	cards.free()


func _test_wave2a_param_dedup() -> void:
	var native: Variant = ClassDB.instantiate("BeltItemsNative")
	_ok(native != null and bool(native.call("get_param_dedup")), "w2a3. BeltItemsNative param_dedup defaults true")
	var mmi := MultiMeshInstance3D.new()
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_custom_data = true
	mmi.multimesh = mm
	var b := AABB(Vector3(-5, -1, -5), Vector3(10, 4, 10))
	native.call("reset_param_writes")
	native.call("sync_records_mmi", mmi, 0, 8, 64, b, 2)
	var w1 := int(native.call("get_param_writes"))
	native.call("sync_records_mmi", mmi, 0, 8, 64, b, 2)
	var w2 := int(native.call("get_param_writes"))
	_ok(w1 > 0 and w2 == w1, "w2a3. identical sync_records_mmi skips redundant parameter writes (w1=%d w2=%d)" % [w1, w2])
	native.call("sync_records_mmi", mmi, 128, 8, 64, b, 2)
	var w3 := int(native.call("get_param_writes"))
	_ok(w3 > w2, "w2a3. changed belt_base triggers parameter write (w2=%d w3=%d)" % [w2, w3])
	native.call("mark_needs_identity", mmi.get_instance_id())
	native.call("sync_records_mmi", mmi, 128, 8, 64, b, 2)
	var w4 := int(native.call("get_param_writes"))
	_ok(w4 > w3, "w2a3. mark_needs_identity invalidates param dedup cache (w3=%d w4=%d)" % [w3, w4])
	native.call("set_param_dedup", false)
	native.call("sync_records_mmi", mmi, 128, 8, 64, b, 2)
	var w5 := int(native.call("get_param_writes"))
	_ok(w5 > w4, "w2a3. param_dedup=false writes params on repeated identical sync (w4=%d w5=%d)" % [w4, w5])
	mmi.free()


func _test_wave2a_compact_tight() -> void:
	# 100 items -> drop to 60 items: top~100 > 64 and > 60 + 60/4 (75), but < 256 (legacy threshold).
	# Tight mode compacts after 30 frames; legacy mode does not.
	var p := _chain([8400], [8192], 8, END_SINK)
	var m := _metas([8400], [8192], 0.0, 0.0)
	var pk := _packed(500, 100, 84000)
	var it := _items_at_places(pk[0], pk[1], [8400], [8192], 1, 1)
	var e := _build_engine(p, it, 100, 64)
	var pair_t := _make_snap_pair(e, m)
	var gpu_t: RefCounted = pair_t[1]
	_ok(bool(gpu_t.call("get_gpu_compact_tight")), "w2a4. gpu_compact_tight defaults true")
	var pair_l := _make_snap_pair(e, m)
	var gpu_l: RefCounted = pair_l[1]
	gpu_l.call("set_gpu_compact_tight", false)
	gpu_t.call("capture")
	gpu_l.call("capture")
	e.call("step_to", 105)
	gpu_t.call("capture")
	gpu_l.call("capture")
	gpu_t.call("gpu_frame", PackedInt64Array(), 102.0, false, 0)
	gpu_l.call("gpu_frame", PackedInt64Array(), 102.0, false, 0)
	var st_t0: Dictionary = gpu_t.call("stats")
	_ok(int(st_t0.get("gpu_items_top", 0)) >= 100,
		"w2a4. initial 100 items allocated (top=%d)" % int(st_t0.get("gpu_items_top", 0)))
	# Drop the FRONT 40 items (keep slots 40..99 occupied -> gk.top stays 100 while gk.used drops to 60)
	var rd := PackedInt64Array()
	for i in range(40, 100):
		rd.append_array([8400, 500 + i * GAP, 84000 + i, 1, 1])
	e.call("rebuild", 104, 8400, rd)
	e.call("step_to", 112)
	gpu_t.call("capture")
	gpu_l.call("capture")
	var kind_top_t := 0
	var legacy_shrunk := false
	for f_i in 35:
		var ft := 105.0 + float(f_i) * 0.1
		var rt: Dictionary = gpu_t.call("gpu_frame", PackedInt64Array(), ft, false, 0)
		var rl: Dictionary = gpu_l.call("gpu_frame", PackedInt64Array(), ft, false, 0)
		for k_v in (rt.get("kinds", []) as Array):
			kind_top_t = int((k_v as Array)[2])
		if f_i > 0:
			for k_v in (rl.get("kinds", []) as Array):
				if int((k_v as Array)[2]) < 100:
					legacy_shrunk = true
	_ok(kind_top_t > 0 and kind_top_t <= 64,
		"w2a4. tight compaction compacts 100->60 within 35 frames (kind_top=%d)" % kind_top_t)
	_ok(not legacy_shrunk,
		"w2a4. legacy compaction skips 100->60 before 256/120 threshold (legacy_shrunk=%s)" % legacy_shrunk)


func _test_wave2a_fast_fetch_parity() -> void:
	var SwitchesScript := preload("res://scripts/switches.gd")
	for sw in ["--belt-v2-gpu-fast-fetch", "--belt-v2-gpu-variants", "--belt-v2-gpu-tight-bounds",
			"--belt-v2-gpu-param-dedup", "--belt-v2-gpu-compact"]:
		_ok(SwitchesScript.is_known(sw), "w2a5. %s registered in switches.gd" % sw)
	var sg: Dictionary = ProjectSettings.get_setting("shader_globals/f3d_v2_fast_fetch", {})
	_ok(not sg.is_empty() and is_equal_approx(float(sg.get("value", 0.0)), 1.0),
		"w2a5. project.godot shader_globals/f3d_v2_fast_fetch defaults 1.0")
	var draw_on := BeltLinesDraw.new()
	_ok(draw_on.gpu_fast_fetch, "w2a5. gpu_fast_fetch defaults true")
	draw_on.gpu_fast_fetch = false
	_ok(not draw_on.gpu_fast_fetch, "w2a5. gpu_fast_fetch setter toggles cleanly")
	draw_on.gpu_fast_fetch = true
	draw_on.free()
	var contact_sh := ResourceLoader.load("res://shaders/item_contact.gdshader")
	var card_sh := ResourceLoader.load("res://shaders/item_card.gdshader")
	_ok(contact_sh != null and card_sh != null, "w2a5. shaders using belt_lines_v2.gdshaderinc load cleanly")
	var inc := FileAccess.get_file_as_string("res://shaders/belt_lines_v2.gdshaderinc")
	_ok(inc.contains("v2_place_slot_fast") and inc.contains("f3d_v2_fast_fetch"),
		"w2a5. belt_lines_v2.gdshaderinc provides f3d_v2_fast_fetch fast path")


func _ok(cond: bool, what: String) -> bool:
	checks += 1
	if not cond:
		fails += 1
		push_error("belt_lines_v2_gpu_test: " + what)
		print("FAIL: " + what)
	return cond


# --- helpers ---------------------------------------------------------------------------------------------

func _chain(keys: Array, lengths: Array, speed: int, end: int, shapes: Array = []) -> PackedInt64Array:
	var p := PackedInt64Array()
	for i in keys.size():
		var nxt: int = -1 if i == 0 else int(keys[i - 1])
		p.append_array([int(keys[i]), int(lengths[i]), speed, nxt, end if i == 0 else END_DEAD,
			int(shapes[i]) if i < shapes.size() else SH_STRAIGHT])
	return p


func _metas(keys: Array, lengths: Array, x0: float, z: float, kinds: Array = []) -> PackedInt64Array:
	var out := PackedInt64Array()
	var x := x0 * 256.0
	var zz := z * 256.0
	for i in keys.size():
		var k: int = int(kinds[i]) if i < kinds.size() else K_STRAIGHT
		var l: int = int(lengths[i])
		if k == K_CURVE:
			var r := l / PI
			out.append_array([int(keys[i]), k, l, 8, roundi(x), roundi(zz), roundi(x - r), roundi(zz + r), roundi(x - 2.0 * r), roundi(zz)])
			x -= 2.0 * r
		else:
			out.append_array([int(keys[i]), k, l, 8, roundi(x), roundi(zz), roundi(x - l * 0.5), roundi(zz), roundi(x - l), roundi(zz)])
			x -= l
	return out


func _items_at_places(places: Array, uids: Array, keys: Array, lengths: Array, kind := 1, stack := 1) -> PackedInt64Array:
	var out := PackedInt64Array()
	for i in places.size():
		var d: int = int(places[i])
		var off := 0
		for k in keys.size():
			var kl: int = int(lengths[k])
			if d < off + kl:
				out.append_array([int(keys[k]), d - off, int(uids[i]), kind, stack])
				break
			off += kl
	return out


func _packed(first: int, n: int, uid0: int) -> Array:
	var pl: Array = []
	var u: Array = []
	for i in n:
		pl.append(first + i * GAP)
		u.append(uid0 + i)
	return [pl, u]


func _build_engine(pieces: PackedInt64Array, items: PackedInt64Array, tick: int, window := 32) -> RefCounted:
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e.call("set_window", window)
	e.call("build", pieces, items, tick)
	return e


func _make_draw_pair(e: RefCounted, metas: PackedInt64Array, height := 0.1) -> Array:
	var cpu: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	cpu.call("set_back_hold", false)
	cpu.call("set_ease", false)
	cpu.call("attach", e)
	cpu.call("set_pieces", metas)
	cpu.call("set_height", height)

	var gpu: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	gpu.call("set_gpu_mode", true)
	gpu.call("attach", e)
	gpu.call("set_pieces", metas)
	gpu.call("set_height", height)
	return [cpu, gpu]


func _parse_items_at(a: PackedFloat64Array) -> Dictionary:
	var out := {}
	for i in range(0, a.size(), 7):
		out[int(a[i])] = [int(a[i + 1]), float(a[i + 2]), float(a[i + 3]), float(a[i + 4]), float(a[i + 5]), float(a[i + 6])]
	return out


func _compare_items_at(cpu: RefCounted, gpu: RefCounted, t: float, what: String, tol := 1e-4) -> bool:
	var ca: PackedFloat64Array = cpu.call("items_at", t, PackedInt64Array())
	var ga: PackedFloat64Array = gpu.call("gpu_eval_items_at", t, PackedInt64Array())
	var cm := _parse_items_at(ca)
	var gm := _parse_items_at(ga)
	if not _ok(ga.size() / 7 == gm.size(), "%s: t=%s GPU duplicate uids (%d rows, %d unique)" % [what, t, ga.size() / 7, gm.size()]):
		return false
	if not _ok(gm.size() == cm.size(), "%s: t=%s count mismatch gpu=%d cpu=%d" % [what, t, gm.size(), cm.size()]):
		return false
	for uid_v in cm:
		var uid := int(uid_v)
		if not gm.has(uid):
			return _ok(false, "%s: t=%s missing uid %d in gpu" % [what, t, uid])
		var c: Array = cm[uid]
		var g: Array = gm[uid]
		if int(c[0]) != int(g[0]):
			return _ok(false, "%s: t=%s uid %d line gpu=%d cpu=%d" % [what, t, uid, g[0], c[0]])
		if absf(float(c[1]) - float(g[1])) > 1e-3:
			return _ok(false, "%s: t=%s uid %d place gpu=%s cpu=%s" % [what, t, uid, g[1], c[1]])
		if absf(float(c[2]) - float(g[2])) > tol or absf(float(c[3]) - float(g[3])) > tol or absf(float(c[4]) - float(g[4])) > tol:
			return _ok(false, "%s: t=%s uid %d pos gpu=(%s,%s,%s) cpu=(%s,%s,%s)" % [what, t, uid, g[2], g[3], g[4], c[2], c[3], c[4]])
		if absf(float(c[5]) - float(g[5])) > 0.01:
			return _ok(false, "%s: t=%s uid %d shown gpu=%s cpu=%s" % [what, t, uid, g[5], c[5]])
	return true


func _truth_point_set(tp: Array) -> Dictionary:
	# item_id (base kind) -> sorted array of "x,z"
	var by_item := {}
	for entry_v in tp:
		var entry := entry_v as Array
		var key := int(entry[0])
		var base_id := ItemCards.item_of(key)
		var pts: PackedInt32Array = entry[1]
		var arr: Array = by_item.get(base_id, [])
		for i in range(0, pts.size(), 2):
			arr.append("%d,%d" % [pts[i], pts[i + 1]])
		by_item[base_id] = arr
	for k in by_item:
		(by_item[k] as Array).sort()
	return by_item


# --- 1. CPU vs GPU parity across all geometry, stacks, variants, fractional ticks ------------------------

func _test_cpu_gpu_parity() -> void:
	var pieces := PackedInt64Array()
	var items := PackedInt64Array()
	var metas := PackedInt64Array()
	# A: straight + curve + hidden underground + straight into sink (stack=1..4, multi-variant kind 1)
	var ka := [100, 101, 102, 103, 104]
	var la := [2048, 1024, 512, 1024, 2048]
	pieces.append_array(_chain(ka, la, 8, END_SINK, [SH_STRAIGHT, SH_CURVE, SH_HIDDEN, SH_STRAIGHT, SH_STRAIGHT]))
	for i in 48:
		var st := 1 + (i % 4)
		items.append_array(_items_at_places([300 + i * GAP], [1000 + i], ka, la, 1, st))
	metas.append_array(_metas(ka, la, 0.0, 0.0, [K_STRAIGHT, K_CURVE, K_UG_HIDDEN, K_STRAIGHT, K_STRAIGHT]))
	# B: sparse line into dead end (packs up and stands)
	var kb := [200, 201, 202]
	var lb := [2048, 2048, 2048]
	pieces.append_array(_chain(kb, lb, 8, END_DEAD))
	for i in 24:
		items.append_array(_items_at_places([180 + i * 140], [2000 + i], kb, lb, 2, 1 + (i % 2)))
	metas.append_array(_metas(kb, lb, 0.0, 6.0))
	# C: tier change yellow (8) -> red (16)
	var kc := [300, 301]
	var lc := [2048, 2048]
	var kc2 := [310, 311]
	pieces.append_array(_chain(kc, lc, 16, END_SINK))
	var pcs := _chain(kc2, lc, 8, END_DEAD)
	pcs[3] = 301
	pieces.append_array(pcs)
	var pc := _packed(64, 36, 3000)
	items.append_array(_items_at_places(pc[0], pc[1], kc2, lc, 3, 2))
	metas.append_array(_metas(kc, lc, 0.0, 12.0))
	metas.append_array(_metas(kc2, lc, -16.0, 12.0))
	# D: ring of 4 pieces
	var kd := [400, 401, 402, 403]
	var ld := [1024, 1024, 1024, 1024]
	for i in 4:
		pieces.append_array([kd[i], ld[i], 8, kd[(i + 3) % 4], END_DEAD, SH_STRAIGHT])
	var pd := _packed(10, 32, 4000)
	items.append_array(_items_at_places(pd[0], pd[1], kd, ld, 1, 3))
	metas.append_array(_metas(kd, ld, 0.0, 18.0))

	var e := _build_engine(pieces, items, 100)
	var pair := _make_draw_pair(e, metas)
	var cpu: RefCounted = pair[0]
	var gpu: RefCounted = pair[1]
	cpu.call("set_kind", 1, 3, 0.04, 0.08)
	gpu.call("set_kind_full", 1, 3, 0.04, 0.08, true)
	cpu.call("set_kind", 2, 1, 0.02, 0.07)
	gpu.call("set_kind_full", 2, 1, 0.02, 0.07, true)
	cpu.call("set_kind", 3, 2, 0.05, 0.09)
	gpu.call("set_kind_full", 3, 2, 0.05, 0.09, true)

	var all_ok := true
	for step_i in 60:
		e.call("step_to", 101 + step_i)
		cpu.call("capture")
		gpu.call("capture")
		var tick_now := int(e.call("tick"))
		if tick_now < 106:
			continue
		var t_base := float(tick_now - 4)
		for sub in [0.0, 0.25, 0.5, 0.75]:
			var t := t_base + float(sub)
			cpu.call("frame", PackedInt64Array(), t)
			gpu.call("gpu_frame", PackedInt64Array(), t, false, 0)
			if step_i % 5 == 0:
				if not _compare_items_at(cpu, gpu, t, "parity step %d" % step_i):
					all_ok = false
					break
				# Also compare truth_points (omits pile copies & hidden underground items)
				var ctp := _truth_point_set(cpu.call("truth_points", PackedFloat32Array()))
				var gtp := _truth_point_set(gpu.call("truth_points", PackedFloat32Array()))
				if ctp != gtp:
					_ok(false, "parity truth_points mismatch at t=%s" % t)
					all_ok = false
					break
		if not all_ok:
			break
	_ok(all_ok, "1. CPU vs GPU parity across straight, curve, hidden UG, dead-end, tier change, ring, stacks 1..4, variants, fractional ticks")

	# Verify pile copies in gpu_mv_buf (stack=1..4 -> exact copy count and lift + pile * k heights)
	var tick_mv := float(int(e.call("tick")) - 2)
	var res_mv: Dictionary = gpu.call("gpu_frame", PackedInt64Array(), tick_mv, true, 0)
	var mv_kinds: Array = res_mv.get("mv_kinds", [])
	_ok(not mv_kinds.is_empty(), "1b. gpu_frame mv_on emits moving kinds")
	var pile_copy_seen := false
	for mk_v in mv_kinds:
		var mk := mk_v as Array
		var key := int(mk[0])
		var n := int(mk[1])
		if n > 0:
			var buf: PackedFloat32Array = gpu.call("gpu_mv_buf", key)
			for i in n:
				if buf[i * 16 + 12] >= 127.5:
					pile_copy_seen = true
					break
		if pile_copy_seen:
			break
	_ok(pile_copy_seen, "1c. gpu_mv_buf emits pile copies with custom.x >= 128")


# --- 2. 4-entry Hist, >4-keyframe block, no pre-birth ghost ----------------------------------------------

func _test_hist4_and_kf6_and_prebirth() -> void:
	# 2a. 4-entry Hist: chain of 4 very short lines of alternating speeds (8, 16, 8, 16) so one item crosses
	# 3 line boundaries inside 8 ticks (4 Hist entries simultaneously live before pruning!).
	var pieces := PackedInt64Array()
	var metas := PackedInt64Array()
	# Front line 0 (speed 16, len 64), line 1 (speed 8, len 64), line 2 (speed 16, len 64), line 3 (speed 8, len 256)
	pieces.append_array([10, 64, 16, -1, END_SINK, SH_STRAIGHT])
	pieces.append_array([11, 64, 8, 10, END_DEAD, SH_STRAIGHT])
	pieces.append_array([12, 64, 16, 11, END_DEAD, SH_STRAIGHT])
	pieces.append_array([13, 256, 8, 12, END_DEAD, SH_STRAIGHT])
	metas.append_array(_metas([10, 11, 12, 13], [64, 64, 64, 256], 0.0, 0.0))
	var items := PackedInt64Array([13, 4, 9001, 1, 1]) # near front of line 3
	var e := _build_engine(pieces, items, 100, 64)
	var pair := _make_draw_pair(e, metas)
	var cpu: RefCounted = pair[0]
	var gpu: RefCounted = pair[1]
	# Capture tick 100 first so the tables record every tick 101..116 from the undo ring!
	cpu.call("capture")
	gpu.call("capture")
	# Step 16 ticks and inject a brand-new item at tick 108 to verify NO pre-birth ghost at ticks 101..107!
	e.call("step_to", 108)
	e.call("put", 108, 13, 128, 9002, 1, 1)
	e.call("step_to", 116)
	cpu.call("capture")
	gpu.call("capture")
	var dbg: Array = gpu.call("item_debug", 9001)
	_ok(dbg.size() >= 3, "2a. item 9001 accumulated >=3 history entries (%d)" % dbg.size())
	# Evaluate across ticks 101..114 (including pre-birth of 9002 at 101..107!)
	var hist_ok := true
	for tick_i in range(101, 114):
		for sub in [0.0, 0.5]:
			var t := float(tick_i) + float(sub)
			cpu.call("frame", PackedInt64Array(), t)
			gpu.call("gpu_frame", PackedInt64Array(), t, false, 0)
			if not _compare_items_at(cpu, gpu, t, "hist4"):
				hist_ok = false
				break
			if tick_i < 108:
				var gm := _parse_items_at(gpu.call("gpu_eval_items_at", t, PackedInt64Array()))
				if gm.has(9002):
					_ok(false, "2a. pre-birth ghost of uid 9002 at t=%s (born 108)" % t)
					hist_ok = false
					break
		if not hist_ok:
			break
	_ok(hist_ok, "2a. 4-entry Hist parity and no pre-birth ghost")

	# 2b. >4-keyframe block: stop-and-go a packed block at a dead end 3 times so it accumulates >= 7 keyframes!
	var p2 := _chain([500, 501], [2048, 2048], 8, END_DEAD)
	var m2 := _metas([500, 501], [2048, 2048], 0.0, 0.0)
	var pk2 := _packed(0, 20, 5000) # packed at dead end, standing at tick 200
	var it2 := _items_at_places(pk2[0], pk2[1], [500, 501], [2048, 2048], 1, 1)
	var e2 := _build_engine(p2, it2, 200, 64)
	var pair2 := _make_draw_pair(e2, m2)
	var cpu2: RefCounted = pair2[0]
	var gpu2: RefCounted = pair2[1]
	# Capture initial standing state, then take front item every 12 ticks (moves 8 ticks, stops 4 ticks -> +2 kf each)
	e2.call("step_to", 202)
	cpu2.call("capture")
	gpu2.call("capture")
	for k in 3:
		var t_take := 203 + k * 12
		e2.call("take", t_take, 5000 + k, 500)
		e2.call("step_to", t_take + 11)
		cpu2.call("capture")
		gpu2.call("capture")
	var bk: PackedInt64Array = gpu2.call("block_of", 5010)
	var n_kf := (bk.size() - 1) / 3
	_ok(n_kf >= 6, "2b. stop-and-go block accumulated >=6 keyframes (got %d)" % n_kf)
	var kf_ok := true
	for tick_i in range(201, 238):
		for sub in [0.0, 0.5]:
			var t := float(tick_i) + float(sub)
			cpu2.call("frame", PackedInt64Array(), t)
			gpu2.call("gpu_frame", PackedInt64Array(), t, false, 0)
			if not _compare_items_at(cpu2, gpu2, t, "kf6"):
				kf_ok = false
				break
		if not kf_ok:
			break
	_ok(kf_ok, "2b. >4-keyframe block exact parity across all ticks")


# --- 3. Steady flowing full line uploads 0 bytes ---------------------------------------------------------

func _test_steady_zero_upload() -> void:
	# Long straight line (length 16384 = 64 tiles) with 80 packed items starting at place 2048,
	# flowing at speed 8 for 20 ticks without any item leaving or changing block.
	var keys := [600, 601, 602, 603]
	var lens := [4096, 4096, 4096, 4096]
	var p := _chain(keys, lens, 8, END_SINK)
	var m := _metas(keys, lens, 0.0, 0.0)
	var pk := _packed(2048, 80, 6000)
	var it := _items_at_places(pk[0], pk[1], keys, lens, 1, 1)
	var e := _build_engine(p, it, 100)

	var draw := BeltLinesDraw.new()
	draw.mode = "gpu"
	root.add_child(draw)
	draw.attach(e)
	draw.set_pieces(m)
	draw.set_height(0.1)

	# Warm-up 4 ticks so the block transitions from v=0 to v=-8 and initial tables upload
	for i in 4:
		e.call("step_to", 101 + i)
		draw.frame(PackedInt64Array(), float(101 + i), null)

	# Steady flowing ticks: 0 bytes uploaded every frame!
	var zero_native_ok := true
	var zero_bytes_ok := true
	for i in 10:
		e.call("step_to", 105 + i)
		ItemCards.upload_bytes = 0
		draw.native.call("capture")
		var t := float(104 + i) + 0.5
		var res: Dictionary = draw.native.call("gpu_frame", PackedInt64Array(), t, false, 0)
		var ip: Dictionary = res["items_pages"]
		var bp: Dictionary = res["blocks_pages"]
		var ip_list: Array = ip["pages"]
		var bp_list: Array = bp["pages"]
		if not ip_list.is_empty() or bool(ip["all"]) or not bp_list.is_empty() or bool(bp["all"]) \
				or res["lines_img"] != null or res["geo_img"] != null or not (res["kinds"] as Array).is_empty():
			zero_native_ok = false
			print("steady upload leak at step %d: items=%d blocks=%d lines=%s geo=%s kinds=%d" % [
				i, ip_list.size(), bp_list.size(), res["lines_img"] != null, res["geo_img"] != null, (res["kinds"] as Array).size()])
			break
	_ok(zero_native_ok, "3a. steady flowing line returns empty items_pages, blocks_pages, null lines/geo, empty kinds")

	# Also check full BeltLinesDraw.frame() path uploads 0 bytes in ItemCards.upload_bytes
	for i in 5:
		e.call("step_to", 115 + i)
		ItemCards.upload_bytes = 0
		draw.frame(PackedInt64Array(), float(114 + i) + 0.25, null)
		if ItemCards.upload_bytes != 0:
			zero_bytes_ok = false
			print("steady ItemCards.upload_bytes=%d at step %d" % [ItemCards.upload_bytes, i])
			break
	_ok(zero_bytes_ok, "3b. steady flowing line via BeltLinesDraw(gpu) has ItemCards.upload_bytes == 0")
	draw.queue_free()


# --- 4. Dirty-page locality on 4,000-item line -----------------------------------------------------------

func _test_dirty_page_locality() -> void:
	# 4,000 items on one long straight line -> occupies 4 pages of gpu_items_ (1024 slots/page)
	var n_items := 4000
	var total_len := n_items * GAP + 4096
	var p := _chain([700], [total_len], 8, END_SINK)
	var m := _metas([700], [total_len], 0.0, 0.0)
	var pk := _packed(512, n_items, 70000)
	var it := _items_at_places(pk[0], pk[1], [700], [total_len], 1, 1)
	var e := _build_engine(p, it, 100)

	var gpu: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	gpu.call("set_gpu_mode", true)
	gpu.call("attach", e)
	gpu.call("set_pieces", m)
	gpu.call("set_height", 0.1)

	# Warm-up 3 ticks so block is steadily flowing and all 4 item pages are clean
	for i in 3:
		e.call("step_to", 101 + i)
		gpu.call("capture")
		gpu.call("gpu_frame", PackedInt64Array(), float(100 + i), false, 0)

	# Verify clean steady tick first
	e.call("step_to", 104)
	gpu.call("capture")
	var steady: Dictionary = gpu.call("gpu_frame", PackedInt64Array(), 103.0, false, 0)
	_ok((steady["items_pages"]["pages"] as Array).is_empty() and (steady["blocks_pages"]["pages"] as Array).is_empty(),
		"4a. 4,000-item steady tick dirties 0 item pages and 0 block pages")

	# Touch 1 item at the front (take uid 70000) on tick 105 without changing the rest of the block's motion
	e.call("take", 105, 70000, 700)
	e.call("step_to", 105)
	gpu.call("capture")
	var touched: Dictionary = gpu.call("gpu_frame", PackedInt64Array(), 104.0, false, 0)
	var ip_pages: Array = touched["items_pages"]["pages"]
	var bp_pages: Array = touched["blocks_pages"]["pages"]
	_ok(not bool(touched["items_pages"]["all"]) and ip_pages.size() <= 1,
		"4b. touching 1 item on 4,000-item line dirties <= 1 item page (got %d, all=%s)" % [ip_pages.size(), touched["items_pages"]["all"]])
	_ok(not bool(touched["blocks_pages"]["all"]) and bp_pages.size() == 0,
		"4c. touching 1 item on 4,000-item line dirties 0 block pages (got %d)" % bp_pages.size())


# --- 5. High-tick epoch precision & auto-rebase past gpu_base_ + 262144 ----------------------------------

func _test_high_tick_and_rebase() -> void:
	var start_tick := 50000000
	var p := _chain([800, 801], [4096, 4096], 8, END_SINK)
	var m := _metas([800, 801], [4096, 4096], 0.0, 0.0)
	var pk := _packed(2048, 20, 8000)
	var it := _items_at_places(pk[0], pk[1], [800, 801], [4096, 4096], 1, 1)
	var e := _build_engine(p, it, start_tick)
	var pair := _make_draw_pair(e, m)
	var cpu: RefCounted = pair[0]
	var gpu: RefCounted = pair[1]

	e.call("step_to", start_tick + 6)
	cpu.call("capture")
	gpu.call("capture")
	var res0: Dictionary = gpu.call("gpu_frame", PackedInt64Array(), float(start_tick + 3) + 0.25, false, 0)
	var base0 := int(res0["base"])
	_ok(abs(base0 - (start_tick + 3 - 64)) <= 1, "5a. gpu_base_ initialized near 50,000,000 (base=%d)" % base0)
	var hi_ok := true
	for sub in [0.0, 0.25, 0.5, 0.75]:
		var t := float(start_tick + 3) + float(sub)
		cpu.call("frame", PackedInt64Array(), t)
		gpu.call("gpu_frame", PackedInt64Array(), t, false, 0)
		if not _compare_items_at(cpu, gpu, t, "high-tick", 1e-4):
			hi_ok = false
			break
	_ok(hi_ok, "5b. high-tick (50,000,000) fractional precision matches CPU to < 1e-4")

	# Auto-rebase: evaluate past gpu_base_ + 262144 on a standing line (or stepped clock)
	var p_stand := _chain([810], [4096], 8, END_DEAD)
	var m_stand := _metas([810], [4096], 0.0, 0.0)
	var pk_s := _packed(0, 10, 8100)
	var it_s := _items_at_places(pk_s[0], pk_s[1], [810], [4096], 1, 1)
	var e_s := _build_engine(p_stand, it_s, start_tick)
	var pair_s := _make_draw_pair(e_s, m_stand)
	var cpu_s: RefCounted = pair_s[0]
	var gpu_s: RefCounted = pair_s[1]
	e_s.call("step_to", start_tick + 2)
	cpu_s.call("capture")
	gpu_s.call("capture")
	var r_before: Dictionary = gpu_s.call("gpu_frame", PackedInt64Array(), float(start_tick + 1), false, 0)
	var b_before := int(r_before["base"])
	# Jump drawn clock past b_before + 262144 + 1000
	var t_far := float(start_tick + 270000) + 0.5
	cpu_s.call("frame", PackedInt64Array(), t_far)
	var r_after: Dictionary = gpu_s.call("gpu_frame", PackedInt64Array(), t_far, false, 0)
	var b_after := int(r_after["base"])
	_ok(b_after > b_before + 260000, "5c. auto-rebase advanced gpu_base_ (%d -> %d)" % [b_before, b_after])
	_ok(_compare_items_at(cpu_s, gpu_s, t_far, "post-rebase", 1e-4), "5d. post-rebase parity exact")
	var r_next: Dictionary = gpu_s.call("gpu_frame", PackedInt64Array(), t_far + 0.25, false, 0)
	_ok((r_next["items_pages"]["pages"] as Array).is_empty() and (r_next["blocks_pages"]["pages"] as Array).is_empty(),
		"5e. frame after auto-rebase returns to 0 dirty pages")


# --- 6. Native sliced LOD re-banding ---------------------------------------------------------------------

func _test_sliced_lod_rebanding() -> void:
	# Straight line from x=0 to x=-100 (length 25600) with standing 3D items (kind 1, turns=true)
	# and icon-only items (kind 2, turns=false) spread across 0..90 tiles.
	var p := _chain([900], [25600], 8, END_DEAD)
	var m := _metas([900], [25600], 0.0, 0.0)
	var items := PackedInt64Array()
	# Places at x = -10 (d=2560), -24.8 (d=6348), -40 (d=10240), -75 (d=19200) for both kind 1 and kind 2
	var ds := [2560, 6348, 10240, 19200]
	for i in ds.size():
		items.append_array([900, ds[i], 9100 + i, 1, 1])
		items.append_array([900, ds[i] + 64, 9200 + i, 2, 1])
	var e := _build_engine(p, items, 100)
	var gpu: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	gpu.call("set_gpu_mode", true)
	gpu.call("attach", e)
	gpu.call("set_pieces", m)
	gpu.call("set_height", 0.1)
	gpu.call("set_kind_full", 1, 1, 0.0, 0.07, true)
	gpu.call("set_kind_full", 2, 1, 0.0, 0.07, false) # icon-only!
	gpu.call("set_lod_bands", true, Vector3(0.0, 0.1, 0.0), 25.0, 55.0, Vector2.ZERO)
	gpu.call("capture")

	var res: Dictionary = gpu.call("gpu_frame", PackedInt64Array(), 100.0, false, 0)
	var kind_keys := {}
	for k_v in (res["kinds"] as Array):
		var k_arr := k_v as Array
		kind_keys[int(k_arr[0])] = int(k_arr[2]) # key -> top
	_ok(kind_keys.has(1) and kind_keys.has(1 + BAND_STEP) and kind_keys.has(1 + 2 * BAND_STEP),
		"6a. 3D kind 1 split across Band 0, Band 1, Band 2 (keys=%s)" % str(kind_keys.keys()))
	_ok(kind_keys.has(2) and not kind_keys.has(2 + BAND_STEP) and not kind_keys.has(2 + 2 * BAND_STEP),
		"6b. icon-only kind 2 (!turns) stays strictly in Band 0 (keys=%s)" % str(kind_keys.keys()))

	# Hysteresis check: item at x=-24.8 is in Band 0; moving anchor to x=+0.8 makes dist=25.6 (< 25 + 1.5 BAND_HYST)
	gpu.call("set_lod_bands", true, Vector3(0.8, 0.1, 0.0), 25.0, 55.0, Vector2.ZERO)
	var res_hyst: Dictionary = gpu.call("gpu_frame", PackedInt64Array(), 100.0, false, 0)
	_ok(int(res_hyst["rebanded"]) == 0, "6c. hysteresis prevents flip within BAND_HYST=1.5 (rebanded=%d)" % int(res_hyst["rebanded"]))

	# Large anchor move (> 4 tiles) to x=-75 triggers fast sweep and migrates items cleanly
	gpu.call("set_lod_bands", true, Vector3(-75.0, 0.1, 0.0), 25.0, 55.0, Vector2.ZERO)
	var res_move: Dictionary = gpu.call("gpu_frame", PackedInt64Array(), 100.0, false, 0)
	_ok(int(res_move["rebanded"]) >= 2, "6d. anchor move > 4 tiles re-bands items (rebanded=%d)" % int(res_move["rebanded"]))
	# Icon-only kind 2 must still have NO band 1/2 entries
	var tp: Array = gpu.call("truth_points", PackedFloat32Array())
	var icon_only_b0 := true
	for e_v in tp:
		var earr := e_v as Array
		var key := int(earr[0])
		if ItemCards.item_of(key) == 2 and ItemCards.band_of(key) != 0:
			icon_only_b0 = false
	_ok(icon_only_b0, "6e. icon-only kind 2 remains in Band 0 after anchor move")


# --- 6b. LOD edge hysteresis (4.0 default vs 1.5 old) & undressed target band guard -----------------------

func _test_lod_edge_hyst_and_ready_guard() -> void:
	var saved_hyst := ItemCards.band_hyst
	var p := _chain([950], [25600], 8, END_DEAD)
	var m := _metas([950], [25600], 0.0, 0.0)
	# Standing 3D item at x = -24.8 (d = 6348), right inside d1 = 25.0
	var items := PackedInt64Array([950, 6348, 9501, 1, 1])
	var e := _build_engine(p, items, 100)
	var gpu: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	gpu.call("set_gpu_mode", true)
	gpu.call("attach", e)
	gpu.call("set_pieces", m)
	gpu.call("set_height", 0.1)
	gpu.call("set_kind_full", 1, 1, 0.0, 0.07, true)
	gpu.call("set_band_hyst", ItemCards.BAND_HYST_DEFAULT)
	gpu.call("set_lod_bands", true, Vector3(0.0, 0.1, 0.0), 25.0, 55.0, Vector2.ZERO)
	gpu.call("capture")
	gpu.call("gpu_frame", PackedInt64Array(), 100.0, false, 0)

	# With default BAND_HYST=4.0, dist = 28.3 (x=+3.5 -> 24.8+3.5) is < 25.0 + 4.0 -> stays Band 0!
	gpu.call("set_lod_bands", true, Vector3(3.5, 0.1, 0.0), 25.0, 55.0, Vector2.ZERO)
	var r_stay: Dictionary = gpu.call("gpu_frame", PackedInt64Array(), 100.0, false, 0)
	_ok(int(r_stay["rebanded"]) == 0,
		"6f1. wide BAND_HYST=4.0 holds Band 0 at d=28.3 (< 25+4) (rebanded=%d)" % int(r_stay["rebanded"]))

	# Moving past 25.0 + 4.0 (x=+4.5 -> dist=29.3) migrates Band 0 -> Band 1
	gpu.call("set_lod_bands", true, Vector3(4.5, 0.1, 0.0), 25.0, 55.0, Vector2.ZERO)
	var r_cross: Dictionary = gpu.call("gpu_frame", PackedInt64Array(), 100.0, false, 0)
	_ok(int(r_cross["rebanded"]) == 1,
		"6f2. wide BAND_HYST=4.0 flips Band 0 -> Band 1 past d=29.3 (>= 25+4) (rebanded=%d)" % int(r_cross["rebanded"]))

	# Old hysteresis (--item-lod-band-hyst=old -> 1.5): reset to Band 0 (d=4.8 < 25-4), then x=+2.5 (dist=27.3 >= 25+1.5) flips!
	gpu.call("set_lod_bands", true, Vector3(-20.0, 0.1, 0.0), 25.0, 55.0, Vector2.ZERO)
	gpu.call("gpu_frame", PackedInt64Array(), 100.0, false, 0)
	gpu.call("set_band_hyst", ItemCards.BAND_HYST_OLD)
	gpu.call("set_lod_bands", true, Vector3(2.5, 0.1, 0.0), 25.0, 55.0, Vector2.ZERO)
	var r_old: Dictionary = gpu.call("gpu_frame", PackedInt64Array(), 100.0, false, 0)
	_ok(int(r_old["rebanded"]) == 1,
		"6f3. old BAND_HYST=1.5 flips Band 0 -> Band 1 at d=27.3 (>= 25+1.5) (rebanded=%d)" % int(r_old["rebanded"]))
	gpu.call("set_band_hyst", saved_hyst)

	# Undressed target band guard via BeltLinesDraw + ItemCards (simulating async-loading Band 1)
	var p2 := _chain([951], [25600], 8, END_DEAD)
	var m2 := _metas([951], [25600], 0.0, 0.0)
	var it2 := PackedInt64Array([951, 2560, 9511, 1, 1])  # x = -10.0
	var e2 := _build_engine(p2, it2, 100)
	var draw := BeltLinesDraw.new()
	draw.mode = "gpu"
	root.add_child(draw)
	draw.frame_nowait = false
	draw.attach(e2)
	draw.set_pieces(m2)
	draw.set_height(0.1)
	# use_char=true so BeltLinesV2Gpu uses _env_anchor with character thresholds (d1~28, d2~56).
	draw.set_env(false, Vector3(0.0, 0.1, 0.0), true, false, Vector3.ZERO, 0.0)
	draw.frame(PackedInt64Array(), 100.0, null)
	# Mark kind 1 as a 3D model (turns=true) after first frame's _check_look() so split bands are active.
	draw._cards._turns[1] = true
	draw.native.call("set_kind_full", 1, 1, 0.0, 0.07, true)

	# Simulate Band 1 MultiMesh still async-loading (_loading[1 + BAND_STEP] set, mmi.visible = false)
	var b1_key := 1 + BAND_STEP
	draw._cards._kind(b1_key)
	var mmi_b1: MultiMeshInstance3D = draw._cards._kinds.get(b1_key)
	mmi_b1.visible = false
	draw._cards._loading[b1_key] = "iron-plate"
	draw.native.call("set_band_key_ready", 1, true)
	draw.native.call("set_band_key_ready", b1_key, false)

	# Move anchor so item at x=-10 is 45 tiles away (Band 1, well past d1 + 4.0) while Band 1 is undressed
	draw.set_env(false, Vector3(35.0, 0.1, 0.0), true, false, Vector3.ZERO, 0.0)
	e2.call("step_to", 101)
	draw.frame(PackedInt64Array(), 100.5, null)
	var tp_hold: Array = draw.native.call("truth_points", PackedFloat32Array())
	var stayed_b0 := not tp_hold.is_empty() and int((tp_hold[0] as Array)[0]) == 1
	var mmi_b0: MultiMeshInstance3D = draw._cards._kinds.get(1)
	_ok(stayed_b0 and mmi_b0 != null and mmi_b0.visible and not mmi_b1.visible,
		"6g1. undressed Band 1 keeps item in ready Band 0 (visible, no blink-out)")

	# Now finish async dress of Band 1: next frames migrate cleanly to Band 1
	draw._cards._loading.erase(b1_key)
	e2.call("step_to", 102)
	draw.frame(PackedInt64Array(), 101.5, null)
	e2.call("step_to", 103)
	draw.frame(PackedInt64Array(), 102.5, null)
	var tp_done: Array = draw.native.call("truth_points", PackedFloat32Array())
	var moved_b1 := not tp_done.is_empty() and int((tp_done[0] as Array)[0]) == b1_key
	_ok(moved_b1 and mmi_b1.visible,
		"6g2. once Band 1 finishes dressing, item migrates cleanly to Band 1 and is visible (tp=%s vis=%s)" % [str(tp_done), str(mmi_b1.visible)])

	# Guard off (--item-lod-band-ready-guard=off): migrates immediately even when target is undressed
	var b2_key := 1 + 2 * BAND_STEP
	draw._cards._kind(b2_key)
	var mmi_b2: MultiMeshInstance3D = draw._cards._kinds.get(b2_key)
	mmi_b2.visible = false
	draw._cards._loading[b2_key] = "iron-plate"
	draw.native.call("set_band_key_ready", b2_key, false)
	draw.native.call("set_band_ready_guard", false)
	draw.set_env(false, Vector3(90.0, 0.1, 0.0), true, false, Vector3.ZERO, 0.0)
	e2.call("step_to", 104)
	draw.frame(PackedInt64Array(), 103.5, null)
	var tp_off: Array = draw.native.call("truth_points", PackedFloat32Array())
	var moved_b2 := not tp_off.is_empty() and int((tp_off[0] as Array)[0]) == b2_key
	_ok(moved_b2, "6g3. band_ready_guard=false restores immediate migration even if target undressed (tp=%s)" % [str(tp_off)])
	draw.native.call("set_band_ready_guard", true)
	draw.queue_free()


# --- 7. BeltLinesDraw(gpu) + BeltTruthLog + ItemCards.upload_bytes + mv_on toggle ------------------------

func _test_node_truth_and_mv_toggle() -> void:
	var p := _chain([1000, 1001], [10240, 10240], 8, END_SINK)
	var m := _metas([1000, 1001], [10240, 10240], 0.0, 0.0)
	# Near item at d=1024 (x=-4, Band 0 < d1=36) and far item at d=12800 (x=-50, Band 1 in [36, 72))
	var items := PackedInt64Array([1000, 1024, 10001, 1, 1, 1001, 2560, 10002, 1, 1])
	var e := _build_engine(p, items, 100)

	var draw := BeltLinesDraw.new()
	draw.mode = "gpu"
	root.add_child(draw)
	_ok(draw._cards.record_tex == 2, "7a. BeltLinesDraw(gpu) sets ItemCards.record_tex = 2")
	_ok(draw.frame_thread == draw.gpu_thread, "7b. BeltLinesDraw(gpu) enables frame_thread when gpu_thread is on")
	draw.gpu_thread = false
	_ok(not draw.frame_thread, "7b2. BeltLinesDraw(gpu) disables frame_thread when gpu_thread is off")
	draw.gpu_thread = true
	_ok(draw.frame_thread, "7b3. BeltLinesDraw(gpu) re-enables frame_thread when gpu_thread is on")
	draw.frame_nowait = false  # deterministic frame_end() in test
	draw.set_pipe_depth(0)

	# Mark kind 1 as a 3D model so _kind_info sends turns=true (enabling split LOD bands)
	draw._cards.begin()
	draw._cards.prepare(1)
	draw._cards._turns[1] = true

	draw.attach(e)
	draw.set_pieces(m)
	draw.set_height(0.1)
	draw.set_env(false, Vector3(0.0, 0.1, 0.0), false, false, Vector3.ZERO, 0.0)
	# Capture tick 100 first, then step 3 ticks via frame() AND frame_begin()/frame_end()
	draw.frame(PackedInt64Array(), 100.0, null)
	for i in 3:
		e.call("step_to", 101 + i)
		if i < 2:
			draw.frame(PackedInt64Array(), float(100 + i) + 0.5, null)
		else:
			draw.frame_begin(PackedInt64Array(), float(100 + i) + 0.5, null)
			draw.frame_end()

	# Check ItemCards MultiMeshes use belt_base >= 0, belt_tex == 2
	var mmi_b0: MultiMeshInstance3D = draw._cards._kinds.get(1)
	var mmi_b1: MultiMeshInstance3D = draw._cards._kinds.get(1 + BAND_STEP)
	_ok(mmi_b0 != null and int(mmi_b0.get_instance_shader_parameter("belt_base")) >= 0 and int(mmi_b0.get_instance_shader_parameter("belt_tex")) == 2,
		"7c. Band 0 MultiMesh uses belt_base >= 0, belt_tex == 2")
	_ok(mmi_b1 != null and int(mmi_b1.get_instance_shader_parameter("belt_base")) >= 0 and int(mmi_b1.get_instance_shader_parameter("belt_tex")) == 2,
		"7d. Band 1 MultiMesh uses belt_base >= 0, belt_tex == 2")

	# Check BeltTruthLog integration
	var log_path := OS.get_user_data_dir().path_join("belt_lines_v2_gpu_truth_test.jsonl")
	var tl: RefCounted = BeltTruthLog.new(log_path, "", "")
	tl.set("v2_draw", draw)
	tl.call("frame", 102.5, 2.5, Vector4(-1000.0, -1000.0, 1000.0, 1000.0), AABB(), null, null)
	tl.call("close")
	var txt := FileAccess.get_file_as_string(log_path)
	DirAccess.remove_absolute(log_path)
	_ok(txt.find("\"k\":") >= 0 and txt.find("\"1\"") >= 0, "7e. BeltTruthLog records v2 GPU truth points")

	# Toggle mv_on = true (with max_band = 0): Band 0 moving uses put_mv (belt_base == -2), Band 1 stays belt_tex == 2
	var saved_max_band := BeltMv.max_band
	var saved_mv_mode := BeltLinesV2Gpu.mv_mode
	BeltMv.max_band = 0
	BeltLinesV2Gpu.mv_mode = "auto"
	draw.set_env(true, Vector3(0.0, 0.1, 0.0), true, false, Vector3.ZERO, 0.0)
	e.call("step_to", 104)
	draw.frame(PackedInt64Array(), 103.5, null)
	_ok(int(mmi_b0.get_instance_shader_parameter("belt_base")) == -2,
		"7f. mv_on switches moving Band 0 to put_mv (belt_base == -2, got %s)" % str(mmi_b0.get_instance_shader_parameter("belt_base")))
	_ok(int(mmi_b1.get_instance_shader_parameter("belt_base")) >= 0 and int(mmi_b1.get_instance_shader_parameter("belt_tex")) == 2,
		"7g. mv_on keeps Band 1 on GPU records (belt_base >= 0, belt_tex == 2)")

	# Toggle mv_on = false: Band 0 cleanly restores back to GPU records (belt_base >= 0, belt_tex == 2)
	draw.set_env(false, Vector3(0.0, 0.1, 0.0), true, false, Vector3.ZERO, 0.0)
	e.call("step_to", 105)
	draw.frame(PackedInt64Array(), 104.5, null)
	_ok(int(mmi_b0.get_instance_shader_parameter("belt_base")) >= 0 and int(mmi_b0.get_instance_shader_parameter("belt_tex")) == 2,
		"7h. mv_on -> false restores Band 0 to GPU records (belt_base >= 0, belt_tex == 2)")
	BeltMv.max_band = saved_max_band
	BeltLinesV2Gpu.mv_mode = saved_mv_mode
	draw.queue_free()


func _test_gpu_handover_requires_applied_frame() -> void:
	var draw := BeltLinesDraw.new()
	draw.mode = "gpu"
	draw.draw_snap = true
	draw.gpu_snap = true
	root.add_child(draw)
	var lines := PackedInt64Array()
	var first := Vector3(4.0, 0.0, 24.0)
	# Before a first capture, native staging succeeds but has no snapshot to apply.
	draw._sample_square = first
	draw.last_drawn = 100.0
	var applied := draw._run_gpu_frame(lines, 100.0, null)
	_ok(not applied and draw.presented_square.z < 0.0 and draw.presented_tick < 0.0,
		"GPU handover: missing snapshot leaves far icons visible before first presentation")

	# An actual snapshot with zero items is authoritative, even with zero dirty pages.
	var e := _build_engine(_chain([1100], [1024], 8, END_DEAD), PackedInt64Array(), 100)
	draw.attach(e)
	draw.set_pieces(_metas([1100], [1024], 0.0, 0.0))
	draw.native.call("capture")
	applied = draw._run_gpu_frame(lines, 100.0, null)
	_ok(applied and draw.presented_square == first and draw.presented_tick == 100.0,
		"GPU handover: applied zero-item snapshot still owns its square")

	# Simulate a threaded completion with no remaining staged data to consume.
	draw._sample_square = Vector3(20.0, 0.0, 24.0)
	draw.last_drawn = 101.0
	draw._pend_gpu = true
	draw._pend_gpu_ok = true
	applied = draw._finish()
	_ok(not applied and draw.presented_square == first and draw.presented_tick == 100.0,
		"GPU handover: invalid staged result retains the last applied square and tick")
	draw.queue_free()


# --- 8. Deferred setters, frame_skip, clear(), and re-attach() -------------------------------------------

func _test_defer_skip_clear_reattach() -> void:
	var p := _chain([1100], [4096], 8, END_SINK)
	var m := _metas([1100], [4096], 0.0, 0.0)
	var pk := _packed(512, 10, 11000)
	var it := _items_at_places(pk[0], pk[1], [1100], [4096], 1, 1)
	var e := _build_engine(p, it, 100)

	var draw := BeltLinesDraw.new()
	draw.gpu_snap = false
	draw.mode = "gpu"
	root.add_child(draw)
	draw.native.call("set_defer_setters", true)
	draw.native.call("set_frame_skip", true)
	draw.attach(e)
	draw.set_pieces(m)
	draw.set_height(0.1)
	draw.frame(PackedInt64Array(), 100.0, null)
	e.call("step_to", 102)
	draw.frame(PackedInt64Array(), 101.0, null)
	var tp_before: Array = draw.truth_points(PackedFloat32Array())
	_ok(not tp_before.is_empty(), "8a. initial truth_points populated")

	# Hold tables lock on background thread (legacy --belt-v2-gpu-snap=off path)
	draw.native.call("debug_hold_tables", 120)
	var t0 := Time.get_ticks_usec()
	draw.native.call("set_lod_bands", true, Vector3(0.0, 0.1, 0.0), 30.0, 60.0, Vector2.ZERO)
	draw.native.call("set_kind_full", 1, 2, 0.03, 0.08, true)
	var res_skip: Dictionary = draw.native.call("gpu_frame", PackedInt64Array(), 101.5, false, 0)
	var tp_skip: Array = draw.native.call("truth_points", PackedFloat32Array())
	# Also verify BeltLinesDraw._finish() sets _last_uploaded=false when gpu_frame skips
	draw.frame_nowait = false
	draw._pend_gpu = true
	draw._pend_gpu_ok = false
	draw._pend_gpu_prep = {}
	draw._pending = true
	draw._last_uploaded = true
	var fin_ok: bool = draw._finish()
	var last_up_after_skip: bool = draw._last_uploaded
	draw._last_uploaded = true
	var elapsed_ms := float(Time.get_ticks_usec() - t0) / 1000.0
	draw.native.call("debug_hold_wait")

	_ok(elapsed_ms < 50.0, "8b. deferred setters + frame_skip did not block (%.1f ms)" % elapsed_ms)
	_ok(bool(res_skip.get("skipped", false)), "8c. legacy gpu_snap=off gpu_frame returns skipped=true while tables held")
	_ok(not fin_ok and not last_up_after_skip, "8c2. BeltLinesDraw._finish() returns false and sets _last_uploaded=false on skipped=true")
	_ok(tp_skip == tp_before, "8d. legacy gpu_snap=off truth_points returns cached last_truth_ while tables held")
	var st: Dictionary = draw.native.call("stats")
	_ok(int(st.get("setters_deferred", 0)) >= 2, "8e. legacy gpu_snap=off deferred setters queued (count=%d)" % int(st.get("setters_deferred", 0)))
	_ok(int(st.get("gpu_truth_skips", 0)) >= 1, "8e2. legacy gpu_snap=off increments gpu_truth_skips (%d)" % int(st.get("gpu_truth_skips", 0)))

	# Next frame applies deferred setters (variants=2 should split items across variant 0 and 1!)
	var res_post: Dictionary = draw.native.call("gpu_frame", PackedInt64Array(), 101.5, false, 0)
	var has_var1 := false
	for k_v in (res_post["kinds"] as Array):
		var k_arr := k_v as Array
		if ItemCards.variant_of(int(k_arr[0])) == 1:
			has_var1 = true
	_ok(has_var1, "8f. deferred set_kind_full(variants=2) applied on next gpu_frame")

	# clear() hides active kinds and empties tables; re-attach() works cleanly
	draw.clear()
	var tp_cleared: Array = draw.truth_points(PackedFloat32Array())
	_ok(tp_cleared.is_empty(), "8g. clear() empties truth_points")
	var mmi_old: MultiMeshInstance3D = draw._cards._kinds.get(1)
	_ok(mmi_old == null or not mmi_old.visible or mmi_old.multimesh.visible_instance_count == 0,
		"8h. clear() hides active MultiMesh")

	var e2 := _build_engine(p, it, 500)
	draw.attach(e2)
	draw.set_pieces(m)
	draw.set_height(0.1)
	draw.frame(PackedInt64Array(), 500.0, null)
	e2.call("step_to", 502)
	draw.frame(PackedInt64Array(), 501.0, null)
	var tp_re: Array = draw.truth_points(PackedFloat32Array())
	_ok(not tp_re.is_empty(), "8i. re-attach() after clear() draws cleanly")
	draw.queue_free()


# --- 9. Item yaw (aligned vs old), exact UG transitions, pile resize + compaction, view cull -------------

func _test_item_yaw_and_underground_and_pile_compaction() -> void:
	# 9a. --belt-item-yaw aligned (0.0) vs old (0.35): verify gpu_mv_buf basis (cos, sin) matches CPU exactly
	var py := _chain([1200], [4096], 8, END_SINK)
	var my := _metas([1200], [4096], 0.0, 0.0)
	var iy := PackedInt64Array([1200, 512, 12001, 1, 3, 1200, 640, 12002, 1, 1])
	var ey := _build_engine(py, iy, 100)
	var py_pair := _make_draw_pair(ey, my)
	var cpu_y: RefCounted = py_pair[0]
	var gpu_y: RefCounted = py_pair[1]
	cpu_y.call("set_kind", 1, 1, 0.04, 0.08)
	gpu_y.call("set_kind_full", 1, 1, 0.04, 0.08, true)
	cpu_y.call("capture")
	gpu_y.call("capture")
	ey.call("step_to", 104)
	cpu_y.call("capture")
	gpu_y.call("capture")

	var bd_helper: RefCounted = ClassDB.instantiate("BeltDrawNative")
	var saved_yaw := ItemCards.max_yaw
	for yaw_val in [0.0, ItemCards.MAX_YAW]:
		ItemCards.set_max_yaw(yaw_val, bd_helper)
		var c_kinds: Array = cpu_y.call("frame", PackedInt64Array(), 102.5)
		gpu_y.call("gpu_frame", PackedInt64Array(), 102.5, true, 0)
		var cbuf: PackedFloat32Array = cpu_y.call("buf", 1)
		var gbuf: PackedFloat32Array = gpu_y.call("gpu_mv_buf", 1)
		var cn := 0
		for ck_v in c_kinds:
			var ck := ck_v as Array
			if int(ck[0]) == 1:
				cn = int(ck[1])
		# Map by (round(x*1000), round(y*1000)) -> (cos, sin)
		var c_ang := {}
		for i in cn:
			var o := i * 16
			c_ang["%d,%d" % [roundi(cbuf[o + 3] * 1000.0), roundi(cbuf[o + 7] * 1000.0)]] = Vector2(cbuf[o + 0], cbuf[o + 2])
		var matched := 0
		var yaw_ok := true
		for i in gbuf.size() / 16:
			var o := i * 16
			if gbuf[o + 15] == 0.0:
				continue
			var k := "%d,%d" % [roundi(gbuf[o + 3] * 1000.0), roundi(gbuf[o + 7] * 1000.0)]
			if not c_ang.has(k):
				yaw_ok = false
				break
			var cv: Vector2 = c_ang[k]
			if absf(cv.x - gbuf[o + 0]) > 1e-4 or absf(cv.y - gbuf[o + 2]) > 1e-4:
				yaw_ok = false
				break
			matched += 1
		_ok(yaw_ok and matched == 4, "9a. item_max_yaw=%.2f CPU vs GPU MV basis parity (matched=%d)" % [yaw_val, matched])
	ItemCards.set_max_yaw(saved_yaw, bd_helper)

	# 9b. Underground entry & exit every tick + sub-tick (0.0, 0.25, 0.5, 0.75)
	var ku := [1300, 1301, 1302]
	var lu := [256, 256, 256]
	var pu := _chain(ku, lu, 16, END_SINK, [SH_STRAIGHT, SH_HIDDEN, SH_STRAIGHT])
	var mu := _metas(ku, lu, 0.0, 0.0, [K_STRAIGHT, K_UG_HIDDEN, K_STRAIGHT])
	var iu := PackedInt64Array([1302, 200, 13001, 1, 2]) # starts in visible back piece, crosses hidden middle into visible front
	var eu := _build_engine(pu, iu, 100, 64)
	var upair := _make_draw_pair(eu, mu)
	var cpu_u: RefCounted = upair[0]
	var gpu_u: RefCounted = upair[1]
	cpu_u.call("capture")
	gpu_u.call("capture")
	eu.call("step_to", 142)
	cpu_u.call("capture")
	gpu_u.call("capture")
	var ug_ok := true
	var saw_vis_before := false
	var saw_hidden := false
	var saw_vis_after := false
	for tick_i in range(100, 140):
		for sub in [0.0, 0.25, 0.5, 0.75]:
			var t := float(tick_i) + float(sub)
			cpu_u.call("frame", PackedInt64Array(), t)
			gpu_u.call("gpu_frame", PackedInt64Array(), t, false, 0)
			if not _compare_items_at(cpu_u, gpu_u, t, "ug-trans"):
				ug_ok = false
				break
			var gm := _parse_items_at(gpu_u.call("gpu_eval_items_at", t, PackedInt64Array()))
			if gm.has(13001):
				var sh := float((gm[13001] as Array)[5])
				if sh > 0.5 and not saw_hidden:
					saw_vis_before = true
				elif sh < 0.5 and saw_vis_before:
					saw_hidden = true
				elif sh > 0.5 and saw_hidden:
					saw_vis_after = true
		if not ug_ok:
			break
	_ok(ug_ok and saw_vis_before and saw_hidden and saw_vis_after,
		"9b. underground entry/exit exact parity across all ticks & sub-ticks (vis_before=%s hidden=%s vis_after=%s)" % [
			saw_vis_before, saw_hidden, saw_vis_after])

	# 9c. Pile stack compaction: spawn 40 stack=4 items (160 slots), then remove 30 -> triggers gpu_compact_kind
	# moving both primary slots and pile copy slots; verify remaining 10 items x 4 copies match CPU!
	var kp := [1400]
	var lp := [8192]
	var pp := _chain(kp, lp, 8, END_SINK)
	var mp := _metas(kp, lp, 0.0, 0.0)
	var ip := PackedInt64Array()
	for i in 40:
		ip.append_array([1400, 1024 + i * GAP, 14000 + i, 1, 4])
	var ep := _build_engine(pp, ip, 100, 64)
	var ppair := _make_draw_pair(ep, mp)
	var cpu_p: RefCounted = ppair[0]
	var gpu_p: RefCounted = ppair[1]
	cpu_p.call("set_kind", 1, 1, 0.04, 0.08)
	gpu_p.call("set_kind_full", 1, 1, 0.04, 0.08, true)
	ep.call("step_to", 102)
	cpu_p.call("capture")
	gpu_p.call("capture")
	gpu_p.call("gpu_frame", PackedInt64Array(), 101.0, false, 0)
	# Remove first 30 items at tick 103
	for i in 30:
		ep.call("take", 103, 14000 + i, 1400)
	ep.call("step_to", 108)
	cpu_p.call("capture")
	gpu_p.call("capture")
	# Advance drawn clock past tick 105 so dead items prune; compaction waits for 120-frame cooldown!
	cpu_p.call("frame", PackedInt64Array(), 106.5)
	var res_pre: Dictionary = gpu_p.call("gpu_frame", PackedInt64Array(), 106.5, true, 0)
	var cap_before := -1
	for k_v in (res_pre.get("kinds", []) as Array):
		var ka := k_v as Array
		if int(ka[0]) == 1:
			cap_before = int(ka[3])
	# Step 119 more frames at 106.5 so shrink_frames reaches 120 and compaction fires on frame 120!
	var compacted_cap := -1
	var res_cmp: Dictionary = res_pre
	for _cf in 120:
		res_cmp = gpu_p.call("gpu_frame", PackedInt64Array(), 106.5, true, 0)
		for k_v in (res_cmp.get("kinds", []) as Array):
			var ka := k_v as Array
			if int(ka[0]) == 1 and int(ka[3]) < 256:
				compacted_cap = int(ka[3])
	_ok(cap_before == -1 or cap_before >= 256, "9c0. compaction waits for 120-frame cooldown (cap on frame 1=%d)" % cap_before)
	_ok(compacted_cap > 0 and compacted_cap < 256, "9c1. compaction shrinks sparse kind after 120 frames (cap=%d)" % compacted_cap)
	_ok(_compare_items_at(cpu_p, gpu_p, 106.5, "pile-compact"), "9c. post-compaction primary items match CPU")
	var mv_n := 0
	for mk_v in (res_cmp.get("mv_kinds", []) as Array):
		var mk := mk_v as Array
		if int(mk[0]) == 1:
			mv_n = int(mk[1])
	_ok(mv_n == 40, "9d. post-compaction 10 x stack=4 items emit exactly 40 MV instances (got %d)" % mv_n)

	# 9e. View rect culling in GPU mode: two lines at z=0 and z=50; cull to z in [-5, 5], then restore
	var pv := PackedInt64Array()
	pv.append_array(_chain([1500], [2048], 8, END_DEAD))
	pv.append_array(_chain([1501], [2048], 8, END_DEAD))
	var mv_m := PackedInt64Array()
	mv_m.append_array(_metas([1500], [2048], 0.0, 0.0))
	mv_m.append_array(_metas([1501], [2048], 0.0, 50.0))
	var iv := PackedInt64Array([1500, 128, 15001, 1, 1, 1501, 128, 15002, 1, 1])
	var ev := _build_engine(pv, iv, 100)
	var gpu_v: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	gpu_v.call("set_gpu_mode", true)
	gpu_v.call("attach", ev)
	gpu_v.call("set_pieces", mv_m)
	gpu_v.call("set_height", 0.1)
	gpu_v.call("capture")
	gpu_v.call("set_view", -20.0, -5.0, 20.0, 5.0)
	gpu_v.call("gpu_frame", PackedInt64Array(), 100.0, false, 0)
	var tp_culled := _truth_point_set(gpu_v.call("truth_points", PackedFloat32Array()))
	_ok((tp_culled.get(1, []) as Array).size() == 1, "9e. set_view culls off-view line from GPU truth_points (got %d)" % (tp_culled.get(1, []) as Array).size())
	gpu_v.call("clear_view")
	gpu_v.call("gpu_frame", PackedInt64Array(), 100.0, false, 0)
	var tp_all := _truth_point_set(gpu_v.call("truth_points", PackedFloat32Array()))
	_ok((tp_all.get(1, []) as Array).size() == 2, "9f. clear_view restores both lines in GPU truth_points (got %d)" % (tp_all.get(1, []) as Array).size())


# --- 10. View-line scoping & small layer sizes (512x2 items, 256x1 blocks) -------------------------------

func _test_view_line_scoping_and_layer_sizes() -> void:
	# Two long straight lines: line A at z=0 (in view) and line B at z=100 (off-screen), 500 items each!
	var n_per := 500
	var line_len := n_per * GAP + 4096
	var p := PackedInt64Array()
	p.append_array(_chain([2000], [line_len], 8, END_SINK))
	p.append_array(_chain([2001], [line_len], 8, END_SINK))
	var m := PackedInt64Array()
	m.append_array(_metas([2000], [line_len], 0.0, 0.0))
	m.append_array(_metas([2001], [line_len], 0.0, 100.0))
	var pk_a := _packed(512, n_per, 20000)
	var pk_b := _packed(512, n_per, 21000)
	var it := PackedInt64Array()
	it.append_array(_items_at_places(pk_a[0], pk_a[1], [2000], [line_len], 1, 1))
	it.append_array(_items_at_places(pk_b[0], pk_b[1], [2001], [line_len], 1, 1))
	var e := _build_engine(p, it, 100, 32)

	var gpu: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	gpu.call("set_gpu_mode", true)
	gpu.call("attach", e)
	gpu.call("set_pieces", m)
	gpu.call("set_height", 0.1)
	# Scope view strictly to line A (z in [-5, 5])
	gpu.call("set_view", -200.0, -5.0, 10.0, 5.0)
	gpu.call("capture")

	var res0: Dictionary = gpu.call("gpu_frame", PackedInt64Array(), 100.0, false, 0)
	var ip0: Array = res0["items_pages"]["pages"]
	var bp0: Array = res0["blocks_pages"]["pages"]
	var item_img: Image = (ip0[0] as Array)[1] as Image
	var blk_img: Image = (bp0[0] as Array)[1] as Image
	_ok(item_img.get_width() == 512 and item_img.get_height() == 2 and item_img.get_data_size() == 16384,
		"10a. gpu_items_ uses 512x2 (16 KB/layer), got %dx%d (%d B)" % [item_img.get_width(), item_img.get_height(), item_img.get_data_size()])
	_ok(blk_img.get_width() == 256 and blk_img.get_height() == 1 and blk_img.get_data_size() == 4096,
		"10b. gpu_blocks_ uses 256x1 (4 KB/layer), got %dx%d (%d B)" % [blk_img.get_width(), blk_img.get_height(), blk_img.get_data_size()])
	_ok(int(res0["drawn_items"]) == n_per, "10c. view-scoped GPU items count == only in-view line (%d, expected %d)" % [int(res0["drawn_items"]), n_per])
	var st0: Dictionary = gpu.call("stats")
	_ok(int(st0.get("items_drawn", -1)) == n_per and st0.has("gpu_items_pages_dirty") and st0.has("gpu_blocks_pages_dirty"),
		"10d. stats() reports scoped items_drawn=%d and gpu_*_pages_dirty" % int(st0.get("items_drawn", -1)))

	# Warm up 3 ticks so line A is steadily flowing
	for i in 3:
		e.call("step_to", 101 + i)
		gpu.call("capture")
		gpu.call("gpu_frame", PackedInt64Array(), float(100 + i), false, 0)

	# Heavy churn ONLY on off-screen line B (take 25 items, put 10 new items, step across 10 ticks):
	# MUST upload 0 bytes to gpu_items_ and gpu_blocks_!
	var offscreen_zero_ok := true
	for step_i in 10:
		var tk := 104 + step_i
		e.call("take", tk, 21000 + step_i * 2, 2001)
		e.call("take", tk, 21001 + step_i * 2, 2001)
		e.call("put", tk, 2001, 200 + step_i * 64, 29000 + step_i, 1, 1)
		e.call("step_to", tk)
		gpu.call("capture")
		var res_ch: Dictionary = gpu.call("gpu_frame", PackedInt64Array(), float(tk - 1) + 0.5, false, 0)
		var ip_c: Array = res_ch["items_pages"]["pages"]
		var bp_c: Array = res_ch["blocks_pages"]["pages"]
		if not ip_c.is_empty() or not bp_c.is_empty() or res_ch["lines_img"] != null or res_ch["geo_img"] != null or int(res_ch["drawn_items"]) != n_per:
			offscreen_zero_ok = false
			print("10e off-screen churn leak at step %d: items=%d blocks=%d drawn=%d" % [step_i, ip_c.size(), bp_c.size(), int(res_ch["drawn_items"])])
			break
	_ok(offscreen_zero_ok, "10e. off-screen line churn (take/put/blocks) uploads 0 item pages & 0 block pages")

	# Pan view to include BOTH line A and line B -> line B appears cleanly!
	gpu.call("set_view", -200.0, -5.0, 10.0, 110.0)
	var res_both: Dictionary = gpu.call("gpu_frame", PackedInt64Array(), 113.0, false, 0)
	var tp_both := _truth_point_set(gpu.call("truth_points", PackedFloat32Array()))
	var expected_both := n_per + (n_per - 20 + 10)
	_ok(int(res_both["drawn_items"]) == expected_both and (tp_both.get(1, []) as Array).size() == expected_both,
		"10f. panning view to include line B brings in all items (drawn=%d tp=%d expected=%d)" % [
			int(res_both["drawn_items"]), (tp_both.get(1, []) as Array).size(), expected_both])

	# Pan view away from line B -> line B slots freed back to n_per!
	gpu.call("set_view", -200.0, -5.0, 10.0, 5.0)
	var res_back: Dictionary = gpu.call("gpu_frame", PackedInt64Array(), 113.5, false, 0)
	_ok(int(res_back["drawn_items"]) == n_per,
		"10g. panning away from line B frees off-screen slots (drawn=%d expected=%d)" % [int(res_back["drawn_items"]), n_per])


# --- 11. Analytical back_hold & ease on GPU (0 backward steps, 0 post-correction uploads) ----------------

func _test_analytical_back_hold_and_ease() -> void:
	# 11a. Moving block backward correction (+40 units behind): 0 backward steps across 20 ticks,
	# 0 bytes uploaded on all frames after correction, exact convergence after t_catch!
	var keys := [3001, 3002, 3003, 3004]
	var lens := [1024, 1024, 1024, 1024]
	var p := _chain(keys, lens, 8, END_SINK)
	var m := _metas(keys, lens, 0.0, 0.0)
	var pk := _packed(1024, 10, 30000) # 10 moving items as one block (also exercises B_old -> B_new!)
	var it := _items_at_places(pk[0], pk[1], keys, lens, 1, 1)
	var e := _build_engine(p, it, 100, 64)

	var gpu: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	gpu.call("set_smooth_mode", "legacy")
	gpu.call("set_gpu_mode", true)
	gpu.call("set_back_hold", true)
	gpu.call("set_ease", true)
	gpu.call("attach", e)
	gpu.call("set_pieces", m)
	gpu.call("set_height", 0.1)
	gpu.call("capture")

	# Raw reference (back_hold=false, ease=false) to check exact convergence after t_catch
	var raw_cpu: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	raw_cpu.call("set_back_hold", false)
	raw_cpu.call("set_ease", false)
	raw_cpu.call("attach", e)
	raw_cpu.call("set_pieces", m)
	raw_cpu.call("set_height", 0.1)
	raw_cpu.call("capture")

	var last_pl := {} # uid -> last drawn place
	var worst_back := 0.0
	var post_corr_pages := 0
	for tk in range(101, 132):
		e.call("step_to", tk)
		if tk == 110:
			# Shift all 10 items +40 behind (causes B_old -> B_new + backward correction!)
			var li: int = e.call("line_of", 3001)
			var a: PackedInt64Array = e.call("line_items", li)
			var old_places := []
			var old_uids := []
			for i in range(0, a.size(), 3):
				old_uids.append(int(a[i]))
				old_places.append(int(a[i + 1]))
			for u_v in old_uids:
				e.call("take", tk, int(u_v), 3001)
			for i in old_uids.size():
				var np: int = int(old_places[i]) + 40
				e.call("put", tk, keys[np / 1024], np % 1024, int(old_uids[i]), 1, 1)
		gpu.call("capture")
		raw_cpu.call("capture")
		for f in 4:
			var clk := float(tk - 1) + float(f) * 0.25
			var res: Dictionary = gpu.call("gpu_frame", PackedInt64Array(), clk, false, 0)
			if tk > 111:
				post_corr_pages += (res["items_pages"]["pages"] as Array).size() + (res["blocks_pages"]["pages"] as Array).size()
			var gm := _parse_items_at(gpu.call("gpu_eval_items_at", clk, PackedInt64Array()))
			for uid_v in gm:
				var pl := float((gm[uid_v] as Array)[1])
				if last_pl.has(uid_v):
					worst_back = maxf(worst_back, pl - float(last_pl[uid_v]))
				last_pl[uid_v] = pl
	_ok(worst_back <= 1e-3, "11a. moving block +40 backward correction: 0 backward steps (worst_back=%.4f)" % worst_back)
	_ok(post_corr_pages == 0, "11b. moving block back_hold: 0 GPU pages uploaded on all frames after correction (got %d)" % post_corr_pages)
	# Verify exact convergence to raw true trajectory at tick 130 (well past t_catch = 110 + 40/8 = 115)
	raw_cpu.call("frame", PackedInt64Array(), 130.5)
	gpu.call("gpu_frame", PackedInt64Array(), 130.5, false, 0)
	_ok(_compare_items_at(raw_cpu, gpu, 130.5, "11c-converge", 1e-3),
		"11c. moving block back_hold converges exactly to true trajectory after t_catch")

	# 11d. Stopped block backward correction (+64 units behind, truly stopped v==0!):
	# Initially 31001 at 0 and 31002 at 64 (stopped at dead end). At tick 105, insert 31003 at 64 and push
	# 31002 back to 128 (now packed behind 31001@0 and 31003@64, so 31002 stays STOPPED at 128 forever!).
	# Must hold at 64 for 8 ticks, glide +4/tick for 16 ticks (t=113..129), arrive at 128, with 0 uploads during hold+glide!
	var ps := _chain([3100], [4096], 8, END_DEAD)
	var ms := _metas([3100], [4096], 0.0, 0.0)
	var its := PackedInt64Array([3100, 0, 31001, 1, 1, 3100, 64, 31002, 1, 1]) # packed at dead end, standing!
	var es := _build_engine(ps, its, 100, 64)
	var gpus: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	gpus.call("set_smooth_mode", "legacy")
	gpus.call("set_gpu_mode", true)
	gpus.call("set_back_hold", true)
	gpus.call("set_back_cap", 256.0)
	gpus.call("set_back_params", 8.0, 4.0, 0.0) # hold 8 ticks (to t=112), glide +4/tick for 16 ticks -> arrives at 128 at t=128
	gpus.call("attach", es)
	gpus.call("set_pieces", ms)
	gpus.call("set_height", 0.1)
	gpus.call("capture")
	var cpus: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	cpus.call("set_back_hold", false)
	cpus.call("set_ease", false)
	cpus.call("attach", es)
	cpus.call("set_pieces", ms)
	cpus.call("set_height", 0.1)
	cpus.call("capture")
	es.call("step_to", 104)
	gpus.call("capture")
	cpus.call("capture")
	gpus.call("gpu_frame", PackedInt64Array(), 102.0, false, 0)
	gpus.call("gpu_frame", PackedInt64Array(), 104.0, false, 0)
	# Push 31002 backwards from 64 to 128 behind a newly inserted blocker 31003 at 64 (truly stopped v==0!)
	es.call("take", 105, 31002, 3100)
	es.call("put", 105, 3100, 64, 31003, 1, 1)
	es.call("put", 105, 3100, 128, 31002, 1, 1)
	es.call("step_to", 135)
	gpus.call("capture")
	cpus.call("capture")
	gpus.call("gpu_frame", PackedInt64Array(), 105.0, false, 0)
	var gm_hold := _parse_items_at(gpus.call("gpu_eval_items_at", 105.0, PackedInt64Array()))
	_ok(absf(float((gm_hold[31002] as Array)[1]) - 64.0) < 0.5,
		"11d. stopped block back_hold holds at 64 on correction tick (got %.2f)" % float((gm_hold[31002] as Array)[1]))
	var stop_pages := 0
	var held_at_110 := -1.0
	var glided_at_120 := -1.0
	for tk in range(106, 132):
		var rs: Dictionary = gpus.call("gpu_frame", PackedInt64Array(), float(tk), false, 0)
		var dp := (rs["items_pages"]["pages"] as Array).size() + (rs["blocks_pages"]["pages"] as Array).size()
		if tk > 107 and tk < 128:
			stop_pages += dp
			if dp > 0:
				print("11f upload at tk=%d: items=%d blocks=%d" % [tk, (rs["items_pages"]["pages"] as Array).size(), (rs["blocks_pages"]["pages"] as Array).size()])
		var g_tk := _parse_items_at(gpus.call("gpu_eval_items_at", float(tk), PackedInt64Array()))
		if tk == 110:
			held_at_110 = float((g_tk[31002] as Array)[1])
		elif tk == 120:
			glided_at_120 = float((g_tk[31002] as Array)[1])
	_ok(absf(held_at_110 - 64.0) < 0.5, "11e. stopped block still held at 64 during hold window (t=110, got %.2f)" % held_at_110)
	_ok(glided_at_120 > 68.0 and glided_at_120 < 124.0,
		"11e2. stopped block smoothly gliding after hold window (t=120, got %.2f)" % glided_at_120)
	_ok(stop_pages == 0, "11f. stopped block hold+glide uploads 0 pages across entire hold+glide window (got %d)" % stop_pages)
	cpus.call("frame", PackedInt64Array(), 131.0)
	_ok(_compare_items_at(cpus, gpus, 131.0, "11g-stopped-arrive", 1e-2),
		"11g. stopped block arrives at exact true position (128) after hold+glide")

	# 11h. Forward snap easing (-48 units ahead) + disabled mode (back_hold=false, ease=false)
	for ease_enabled in [true, false]:
		var ke := [3201, 3202, 3203, 3204]
		var le := [256, 256, 256, 256]
		var pe := _chain(ke, le, 8, END_DEAD)
		var me := _metas(ke, le, 0.0, 0.0)
		var ite := _items_at_places([700], [32077], ke, le, 1, 1)
		var ee := _build_engine(pe, ite, 0, 64)
		var ge: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
		ge.call("set_smooth_mode", "legacy")
		ge.call("set_gpu_mode", true)
		ge.call("set_back_hold", ease_enabled)
		ge.call("set_ease", ease_enabled)
		ge.call("attach", ee)
		ge.call("set_pieces", me)
		ge.call("set_height", 0.1)
		ge.call("capture")
		var prev_e := -1.0
		var worst_fwd_e := 0.0
		var worst_back_e := 0.0
		var ease_post_pages := 0
		for tk in range(1, 36):
			ee.call("step_to", tk)
			if tk == 15:
				var li: int = ee.call("line_of", 3201)
				var a: PackedInt64Array = ee.call("line_items", li)
				var np := int(a[1]) - 48
				ee.call("take", tk, 32077, 3201)
				ee.call("put", tk, ke[np / 256], np % 256, 32077, 1, 1)
			ge.call("capture")
			for f in 4:
				var clk := float(tk - 1) + float(f) * 0.25
				var re: Dictionary = ge.call("gpu_frame", PackedInt64Array(), clk, false, 0)
				if ease_enabled and tk > 16 and tk < 21:
					ease_post_pages += (re["items_pages"]["pages"] as Array).size() + (re["blocks_pages"]["pages"] as Array).size()
				var gme := _parse_items_at(ge.call("gpu_eval_items_at", clk, PackedInt64Array()))
				if gme.has(32077):
					var pl := float((gme[32077] as Array)[1])
					if prev_e >= 0.0:
						worst_fwd_e = maxf(worst_fwd_e, prev_e - pl)
						worst_back_e = maxf(worst_back_e, pl - prev_e)
					prev_e = pl
		var ste: Dictionary = ge.call("stats")
		if ease_enabled:
			_ok(worst_back_e <= 1e-3, "11h. GPU ease on: 0 backward steps (worst=%.4f)" % worst_back_e)
			_ok(worst_fwd_e <= 4.05, "11i. GPU ease on: -48 snap eased at <= 2x speed (worst_fwd=%.2f/qtick)" % worst_fwd_e)
			_ok(int(ste.get("eased", 0)) > 0, "11j. GPU ease on: stats eased=%d > 0" % int(ste.get("eased", 0)))
			_ok(ease_post_pages == 0, "11k. GPU ease on: 0 pages uploaded during ease catch-up (got %d)" % ease_post_pages)
		else:
			_ok(worst_fwd_e >= 10.0, "11l. GPU ease off: -48 correction snaps as raw jump (worst_fwd=%.2f)" % worst_fwd_e)
			_ok(int(ste.get("eased", 0)) == 0 and int(ste.get("back_held", 0)) == 0,
				"11m. GPU back_hold=off ease=off: eased=0 back_held=0")

	# 11n. Disabled back_hold=false allows raw backward jump (matches --belt-v2-draw-back=old)
	var kb := [3301, 3302, 3303, 3304]
	var lb := [256, 256, 256, 256]
	var pb := _chain(kb, lb, 8, END_DEAD)
	var mb := _metas(kb, lb, 0.0, 0.0)
	var itb := _items_at_places([700], [33077], kb, lb, 1, 1)
	var eb := _build_engine(pb, itb, 0, 64)
	var gb: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	gb.call("set_gpu_mode", true)
	gb.call("set_back_hold", false)
	gb.call("set_ease", false)
	gb.call("attach", eb)
	gb.call("set_pieces", mb)
	gb.call("set_height", 0.1)
	gb.call("capture")
	var prev_b := -1.0
	var worst_back_off := 0.0
	for tk in range(1, 25):
		eb.call("step_to", tk)
		if tk == 15:
			var li: int = eb.call("line_of", 3301)
			var a: PackedInt64Array = eb.call("line_items", li)
			var np := int(a[1]) + 48
			eb.call("take", tk, 33077, 3301)
			eb.call("put", tk, kb[np / 256], np % 256, 33077, 1, 1)
		gb.call("capture")
		for f in 4:
			var clk := float(tk - 1) + float(f) * 0.25
			gb.call("gpu_frame", PackedInt64Array(), clk, false, 0)
			var gmb := _parse_items_at(gb.call("gpu_eval_items_at", clk, PackedInt64Array()))
			if gmb.has(33077):
				var pl := float((gmb[33077] as Array)[1])
				if prev_b >= 0.0:
					worst_back_off = maxf(worst_back_off, pl - prev_b)
				prev_b = pl
	_ok(worst_back_off >= 8.0, "11n. GPU back_hold=false draws raw backward step (worst_back=%.2f)" % worst_back_off)


# --- 12. Review regressions: band migration during synth, rebase after stale synth, rebuild reset_gen ---

func _test_review_regressions() -> void:
	# 12a. Band migration during an active synthetic smooth block: item must stay visible & valid (never -1 blk!)
	var p1 := _chain([4100], [4096], 8, END_DEAD)
	var m1 := _metas([4100], [4096], 0.0, 0.0)
	var it1 := PackedInt64Array([4100, 0, 41001, 1, 1, 4100, 64, 41002, 1, 1])
	var e1 := _build_engine(p1, it1, 100, 64)
	var g1: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	g1.call("set_smooth_mode", "legacy")
	g1.call("set_gpu_mode", true)
	g1.call("set_back_hold", true)
	g1.call("set_back_cap", 256.0)
	g1.call("set_back_params", 16.0, 4.0, 0.0)
	g1.call("attach", e1)
	g1.call("set_pieces", m1)
	g1.call("set_height", 0.1)
	g1.call("set_kind_full", 1, 1, 0.0, 0.07, true)
	g1.call("set_lod_bands", true, Vector3(0.0, 0.1, 0.0), 20.0, 50.0, Vector2.ZERO)
	g1.call("capture")
	e1.call("step_to", 104)
	g1.call("capture")
	g1.call("gpu_frame", PackedInt64Array(), 102.0, false, 0)
	g1.call("gpu_frame", PackedInt64Array(), 104.0, false, 0)
	# Push 41002 backwards from 64 to 128 behind blocker 41003 at 64 -> allocates synthetic smooth block for 41002
	e1.call("take", 105, 41002, 4100)
	e1.call("put", 105, 4100, 64, 41003, 1, 1)
	e1.call("put", 105, 4100, 128, 41002, 1, 1)
	e1.call("step_to", 145)
	g1.call("capture")
	g1.call("gpu_frame", PackedInt64Array(), 105.0, false, 0)
	var gm1_pre := _parse_items_at(g1.call("gpu_eval_items_at", 105.0, PackedInt64Array()))
	_ok(gm1_pre.has(41002) and absf(float((gm1_pre[41002] as Array)[1]) - 64.0) < 0.5,
		"12a0. 41002 held at 64 on synthetic smooth block before band migration")
	# Move LOD anchor 35 tiles away so 41002 migrates Band 0 -> Band 1 WHILE synthetic smooth block is still active!
	g1.call("set_lod_bands", true, Vector3(35.0, 0.1, 0.0), 20.0, 50.0, Vector2.ZERO)
	var r1_mig: Dictionary = g1.call("gpu_frame", PackedInt64Array(), 106.0, false, 0)
	var gm1_post := _parse_items_at(g1.call("gpu_eval_items_at", 106.0, PackedInt64Array()))
	_ok(int(r1_mig.get("rebanded", 0)) >= 1, "12a1. band migration triggered during active synthetic block (rebanded=%d)" % int(r1_mig.get("rebanded", 0)))
	_ok(gm1_post.has(41002) and absf(float((gm1_post[41002] as Array)[1]) - 64.0) < 0.5,
		"12a2. 41002 stays visible and smoothly held at 64 after Band 0 -> Band 1 migration (has=%s)" % str(gm1_post.has(41002)))
	var tp1: Array = g1.call("truth_points", PackedFloat32Array())
	var saw_b1 := false
	for e_v in tp1:
		if int((e_v as Array)[0]) == 1 + BAND_STEP:
			saw_b1 = true
	_ok(saw_b1, "12a3. migrated item appears in Band 1 truth_points")
	# Step past hold+glide to verify clean convergence to 128 without vanishing
	for tk in range(107, 142):
		g1.call("gpu_frame", PackedInt64Array(), float(tk), false, 0)
	var gm1_end := _parse_items_at(g1.call("gpu_eval_items_at", 141.0, PackedInt64Array()))
	_ok(gm1_end.has(41002) and absf(float((gm1_end[41002] as Array)[1]) - 128.0) < 0.5,
		"12a4. migrated item converges cleanly to 128 (got %s)" % (str((gm1_end[41002] as Array)[1]) if gm1_end.has(41002) else "missing"))

	# 12b. gpu_rebase after replaced/expired synthetic block: NO double-free / slot aliasing!
	var p2 := PackedInt64Array()
	p2.append_array(_chain([4200], [4096], 8, END_DEAD))
	p2.append_array(_chain([4201], [4096], 8, END_DEAD))
	p2.append_array(_chain([4202], [4096], 8, END_DEAD))
	var m2 := PackedInt64Array()
	m2.append_array(_metas([4200], [4096], 0.0, 0.0))
	m2.append_array(_metas([4201], [4096], 0.0, 10.0))
	m2.append_array(_metas([4202], [4096], 0.0, 20.0))
	var it2 := PackedInt64Array([
		4200, 0, 42001, 1, 1, 4200, 64, 42002, 1, 1,
		4201, 0, 42011, 1, 1,
		4202, 0, 42021, 1, 1,
	])
	var e2 := _build_engine(p2, it2, 100, 64)
	var g2: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	g2.call("set_smooth_mode", "legacy")
	g2.call("set_gpu_mode", true)
	g2.call("set_back_hold", true)
	g2.call("set_back_params", 20.0, 4.0, 0.0)
	g2.call("attach", e2)
	g2.call("set_pieces", m2)
	g2.call("set_height", 0.1)
	g2.call("set_kind_full", 1, 1, 0.0, 0.07, true)
	g2.call("set_lod_bands", true, Vector3(0.0, 0.1, 0.0), 20.0, 50.0, Vector2.ZERO)
	g2.call("capture")
	e2.call("step_to", 104)
	g2.call("capture")
	g2.call("gpu_frame", PackedInt64Array(), 102.0, false, 0)
	g2.call("gpu_frame", PackedInt64Array(), 104.0, false, 0)
	# Allocate a synthetic block on 42002
	e2.call("take", 105, 42002, 4200)
	e2.call("put", 105, 4200, 64, 42003, 1, 1)
	e2.call("put", 105, 4200, 128, 42002, 1, 1)
	e2.call("step_to", 110)
	g2.call("capture")
	g2.call("gpu_frame", PackedInt64Array(), 105.0, false, 0)
	# Force band migration on 42002 so its original synth slot is released into gpu_blk_free_,
	# leaving a STALE entry in gpu_synth_blks_!
	g2.call("set_lod_bands", true, Vector3(35.0, 0.1, 0.0), 20.0, 50.0, Vector2.ZERO)
	g2.call("gpu_frame", PackedInt64Array(), 106.0, false, 0)
	# Now trigger gpu_rebase by jumping drawn clock past REBASE_SPAN (262144)
	var t_reb := 270000.0
	g2.call("gpu_frame", PackedInt64Array(), t_reb, false, 0)
	# Now add brand-new items (creating fresh blocks that pop from gpu_blk_free_!) on lines 4201 and 4202
	e2.call("put", 110, 4201, 512, 42012, 1, 1)
	e2.call("put", 110, 4202, 768, 42022, 1, 1)
	g2.call("capture")
	g2.call("gpu_frame", PackedInt64Array(), t_reb + 1.0, false, 0)
	var gm2 := _parse_items_at(g2.call("gpu_eval_items_at", t_reb + 1.0, PackedInt64Array()))
	var alias_ok: bool = gm2.has(42002) and gm2.has(42012) and gm2.has(42022) \
			and int((gm2[42002] as Array)[0]) != int((gm2[42012] as Array)[0]) \
			and int((gm2[42012] as Array)[0]) != int((gm2[42022] as Array)[0]) \
			and absf(float((gm2[42002] as Array)[1]) - 128.0) < 0.5 \
			and absf(float((gm2[42012] as Array)[1]) - 512.0) < 0.5 \
			and absf(float((gm2[42022] as Array)[1]) - 768.0) < 0.5
	_ok(alias_ok, "12b. gpu_rebase after stale synth entry causes zero double-free / block slot aliasing")

	# 12c. Engine rebuild (reset_tables() without attach()) increments reset_gen & BeltLinesV2Gpu clears orphaned kinds
	var p3 := _chain([4300], [4096], 8, END_DEAD)
	var m3 := _metas([4300], [4096], 0.0, 0.0)
	var it3_old := PackedInt64Array([4300, 0, 43001, 1, 1, 4300, 64, 43002, 2, 1])
	var e3 := _build_engine(p3, it3_old, 100, 32)
	var draw3 := BeltLinesDraw.new()
	draw3.mode = "gpu"
	root.add_child(draw3)
	draw3.attach(e3)
	draw3.set_pieces(m3)
	draw3.set_height(0.1)
	e3.call("step_to", 105)
	draw3.frame(PackedInt64Array(), 105.0, null)
	var gen_before: int = int(draw3._v2_gpu.get("_reset_gen_sent"))
	var mmi1: MultiMeshInstance3D = draw3._cards._kinds.get(1)
	var mmi2: MultiMeshInstance3D = draw3._cards._kinds.get(2)
	_ok(mmi1 != null and mmi1.multimesh.visible_instance_count > 0 and mmi2 != null and mmi2.multimesh.visible_instance_count > 0,
		"12c0. initial engine shows kinds 1 and 2 in ItemCards")
	# Rebuild the SAME BeltLinesNative engine with ONLY kind 3 (triggers reset_tables() -> gpu_reset() without attach()!)
	var it3_new := PackedInt64Array([4300, 0, 43003, 3, 1])
	e3.call("build", p3, it3_new, 200)
	draw3.frame(PackedInt64Array(), 200.0, null)
	var gen_after: int = int(draw3._v2_gpu.get("_reset_gen_sent"))
	_ok(gen_after > gen_before, "12c1. engine rebuild without attach() incremented reset_gen (%d -> %d)" % [gen_before, gen_after])
	var mmi3: MultiMeshInstance3D = draw3._cards._kinds.get(3)
	_ok(mmi1.multimesh.visible_instance_count == 0 and mmi2.multimesh.visible_instance_count == 0,
		"12c2. orphaned kinds 1 and 2 cleared in ItemCards after engine rebuild (c1=%d c2=%d)" % [
			mmi1.multimesh.visible_instance_count, mmi2.multimesh.visible_instance_count])
	_ok(mmi3 != null and mmi3.multimesh.visible_instance_count > 0,
		"12c3. new kind 3 shown in ItemCards after engine rebuild")
	# 12c4. Runtime mode toggle gpu -> cpu clears _v2_gpu cleanly
	draw3.mode = "cpu"
	_ok(mmi3.multimesh.visible_instance_count == 0 and (draw3._v2_gpu.get("_active_keys") as Dictionary).is_empty(),
		"12c4. runtime mode toggle gpu -> cpu clears _v2_gpu and hides active GPU kinds")
	draw3.queue_free()


# --- 13. Regressions: multi-tick +speed gap-opening ramp & 2*GAP forward-ease cutoff ---------------------

func _test_v2_gpu_back_regression() -> void:
	# 13a. Multi-tick backward gap-opening (+16/tick for 4 ticks on stopped red belt):
	# Insert an overlapping item (gap = 0) behind a dead-end blocker so lines_v2 opens the gap
	# backward at +16/tick over 4 ticks, creating a multi-tick cur.v = +16 KF in b.kf.
	for back_enabled in [true, false]:
		var p := _chain([5100], [4096], 16, END_DEAD)
		var m := _metas([5100], [4096], 0.0, 0.0)
		var it := PackedInt64Array([
			5100, 0, 51001, 1, 1,
			5100, 64, 51002, 1, 1,
			5100, 128, 51003, 1, 1,
		])
		var e := _build_engine(p, it, 100, 64)
		var gpu: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
		gpu.call("set_smooth_mode", "legacy")
		gpu.call("set_gpu_mode", true)
		gpu.call("set_back_hold", back_enabled)
		gpu.call("set_back_cap", 256.0)
		gpu.call("set_ease", true)
		gpu.call("set_back_params", 16.0, 4.0, 0.0)
		gpu.call("attach", e)
		gpu.call("set_pieces", m)
		gpu.call("set_height", 0.1)
		gpu.call("capture")

		var cpu: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
		cpu.call("set_smooth_mode", "legacy")
		cpu.call("set_back_hold", back_enabled)
		cpu.call("set_back_cap", 256.0)
		cpu.call("set_ease", true)
		cpu.call("set_back_params", 16.0, 4.0, 0.0)
		cpu.call("attach", e)
		cpu.call("set_pieces", m)
		cpu.call("set_height", 0.1)
		cpu.call("capture")

		e.call("step_to", 104)
		gpu.call("capture")
		cpu.call("capture")
		for pre_tk in range(101, 105):
			cpu.call("frame", PackedInt64Array(), float(pre_tk))
			gpu.call("gpu_frame", PackedInt64Array(), float(pre_tk), false, 0)

		# Inject overlapping item 51004 at place 64 (gap = 0 before 51002) at tick 105 -> +16/tick ramp over ticks 105..108!
		e.call("put", 105, 5100, 64, 51004, 1, 1)
		e.call("step_to", 145)
		gpu.call("capture")
		cpu.call("capture")

		# Verify b.kf of 51003 actually contains a multi-tick positive-velocity (+16) keyframe
		if back_enabled:
			var bk: PackedInt64Array = gpu.call("block_of", 51003)
			var has_multi_pos := false
			for k in range(1, bk.size(), 3):
				var kt := int(bk[k])
				var kv := int(bk[k + 2])
				if kv == 16:
					var next_t := int(bk[k + 3]) if (k + 3 < bk.size()) else (kt + 4)
					if next_t - kt >= 3:
						has_multi_pos = true
						break
			_ok(has_multi_pos, "13a0. overlapping put created multi-tick +16/tick backward KF in b.kf (bk=%s)" % str(bk))

		var last_pl := {}
		var worst_back_hold := 0.0
		var worst_back_all := 0.0
		var mid_ramp_pages := 0
		var hold_match_ok := true
		for tk in range(104, 142):
			for f in 4:
				var clk := float(tk) + float(f) * 0.25
				if clk <= 104.0:
					continue
				cpu.call("frame", PackedInt64Array(), clk)
				var res: Dictionary = gpu.call("gpu_frame", PackedInt64Array(), clk, false, 0)
				# During the multi-tick ramp (ticks 106..108 while held), 0 GPU pages should upload
				if back_enabled and clk >= 106.0 and clk < 108.0:
					mid_ramp_pages += (res["items_pages"]["pages"] as Array).size() + (res["blocks_pages"]["pages"] as Array).size()
				var gm := _parse_items_at(gpu.call("gpu_eval_items_at", clk, PackedInt64Array()))
				var cm := _parse_items_at(cpu.call("items_at", clk, PackedInt64Array()))
				for uid_v in [51002, 51003]:
					var uid := int(uid_v)
					if gm.has(uid):
						var pl := float((gm[uid] as Array)[1])
						if last_pl.has(uid):
							var db := pl - float(last_pl[uid])
							worst_back_all = maxf(worst_back_all, db)
							if clk < 120.0:
								worst_back_hold = maxf(worst_back_hold, db)
						last_pl[uid] = pl
						if back_enabled and cm.has(uid) and clk < 119.5:
							var cpl := float((cm[uid] as Array)[1])
							if absf(pl - cpl) > 0.5:
								hold_match_ok = false
		if back_enabled:
			_ok(worst_back_hold <= 1e-3, "13a1. multi-tick +16/tick ramp with back_hold=true: 0 backward steps during hold (worst=%.4f)" % worst_back_hold)
			_ok(mid_ramp_pages == 0, "13a2. multi-tick +16/tick ramp: 0 mid-ramp GPU page uploads while held (got %d)" % mid_ramp_pages)
			_ok(hold_match_ok, "13a3. multi-tick +16/tick ramp: GPU held positions match CPU hold_back()")
			_ok(_compare_items_at(cpu, gpu, 141.75, "13a4-arrive", 1e-2),
				"13a4. multi-tick +16/tick ramp: GPU arrives at exact true position matching CPU after hold+glide")
		else:
			_ok(worst_back_all >= 3.5, "13a5. multi-tick +16/tick ramp with back_hold=false emits raw backward motion (worst=%.2f/qtick)" % worst_back_all)

	# 13b & 13c. Forward shift > 2*GAP (-176) snaps in 1 tick matching CPU eval_item(),
	# while forward shift <= 2*GAP (-96) eases smoothly matching CPU on both speed=16 and speed=24 belts.
	for spd_v in [16, 24]:
		var spd := int(spd_v)
		# 13b. Large shift (-176 > 128) on packed stopped belt -> must SNAP in 1 tick, 0 easing, 0 backs!
		var p_big := _chain([5200], [4096], spd, END_DEAD)
		var m_big := _metas([5200], [4096], 0.0, 0.0)
		var pk_big := _packed(0, 8, 52000) # 0, 64, 128, 192, 256, 320, 384, 448 standing at dead end
		var it_big := _items_at_places(pk_big[0], pk_big[1], [5200], [4096], 1, 1)
		var e_big := _build_engine(p_big, it_big, 100, 64)
		var gpu_b: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
		gpu_b.call("set_smooth_mode", "legacy")
		gpu_b.call("set_gpu_mode", true)
		gpu_b.call("set_back_hold", true)
		gpu_b.call("set_ease", true)
		gpu_b.call("attach", e_big)
		gpu_b.call("set_pieces", m_big)
		gpu_b.call("set_height", 0.1)
		gpu_b.call("capture")
		var cpu_b: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
		cpu_b.call("set_smooth_mode", "legacy")
		cpu_b.call("set_back_hold", true)
		cpu_b.call("set_ease", true)
		cpu_b.call("attach", e_big)
		cpu_b.call("set_pieces", m_big)
		cpu_b.call("set_height", 0.1)
		cpu_b.call("capture")
		for tk in range(101, 105):
			e_big.call("step_to", tk)
			gpu_b.call("capture")
			cpu_b.call("capture")
			cpu_b.call("frame", PackedInt64Array(), float(tk))
			gpu_b.call("gpu_frame", PackedInt64Array(), float(tk), false, 0)
		# Shift remaining 5 items forward by -176 (> 2*GAP = 128) at tick 105
		e_big.call("step_to", 105)
		for i in 8:
			e_big.call("take", 105, 52000 + i, 5200)
		for i in range(3, 8):
			var new_p := i * GAP - 176 # 16, 80, 144, 208, 272
			e_big.call("put", 105, 5200, new_p, 52000 + i, 1, 1)
		e_big.call("step_to", 112)
		gpu_b.call("capture")
		cpu_b.call("capture")
		var prev_big := {}
		var worst_back_big := 0.0
		var snapped_at_105 := true
		for tk in range(104, 111):
			for f in 4:
				var clk := float(tk) + float(f) * 0.25
				if clk <= 104.0:
					continue
				cpu_b.call("frame", PackedInt64Array(), clk)
				gpu_b.call("gpu_frame", PackedInt64Array(), clk, false, 0)
				var gm := _parse_items_at(gpu_b.call("gpu_eval_items_at", clk, PackedInt64Array()))
				var cm := _parse_items_at(cpu_b.call("items_at", clk, PackedInt64Array()))
				for i in range(3, 8):
					var uid := 52000 + i
					if gm.has(uid):
						var pl := float((gm[uid] as Array)[1])
						if pl >= 0.0:
							if prev_big.has(uid):
								worst_back_big = maxf(worst_back_big, pl - float(prev_big[uid]))
							prev_big[uid] = pl
						if absf(clk - 105.0) < 1e-4 and cm.has(uid):
							var cpl := float((cm[uid] as Array)[1])
							if absf(pl - cpl) > 0.5:
								snapped_at_105 = false
		var st_big: Dictionary = gpu_b.call("stats")
		_ok(snapped_at_105, "13b1. speed=%d -176 (>2*GAP) forward shift snaps in 1 tick matching CPU eval_item()" % spd)
		_ok(int(st_big.get("eased", 0)) == 0, "13b2. speed=%d -176 (>2*GAP) forward shift does not ease (eased=%d)" % [spd, int(st_big.get("eased", 0))])
		_ok(worst_back_big <= 1e-3, "13b3. speed=%d -176 (>2*GAP) forward shift produces 0 backward steps (worst=%.4f)" % [spd, worst_back_big])

		# 13c. Smaller shift (-96 <= 128) on packed belt -> must EASE smoothly at <= 2*speed matching CPU!
		var p_sm := _chain([5300], [4096], spd, END_DEAD)
		var m_sm := _metas([5300], [4096], 0.0, 0.0)
		var pk_sm := _packed(0, 8, 53000) # 0, 64, 128, 192, 256, 320, 384, 448
		var it_sm := _items_at_places(pk_sm[0], pk_sm[1], [5300], [4096], 1, 1)
		var e_sm := _build_engine(p_sm, it_sm, 100, 64)
		var gpu_s: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
		gpu_s.call("set_smooth_mode", "legacy")
		gpu_s.call("set_gpu_mode", true)
		gpu_s.call("set_back_hold", true)
		gpu_s.call("set_ease", true)
		gpu_s.call("attach", e_sm)
		gpu_s.call("set_pieces", m_sm)
		gpu_s.call("set_height", 0.1)
		gpu_s.call("capture")
		var cpu_s: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
		cpu_s.call("set_smooth_mode", "legacy")
		cpu_s.call("set_back_hold", true)
		cpu_s.call("set_ease", true)
		cpu_s.call("attach", e_sm)
		cpu_s.call("set_pieces", m_sm)
		cpu_s.call("set_height", 0.1)
		cpu_s.call("capture")
		for tk in range(101, 105):
			e_sm.call("step_to", tk)
			gpu_s.call("capture")
			cpu_s.call("capture")
			cpu_s.call("frame", PackedInt64Array(), float(tk))
			gpu_s.call("gpu_frame", PackedInt64Array(), float(tk), false, 0)
		# Shift remaining 5 items forward by -96 (<= 2*GAP = 128) at tick 105 behind blocker at 0
		e_sm.call("step_to", 105)
		for i in range(1, 8):
			e_sm.call("take", 105, 53000 + i, 5300)
		for i in range(3, 8):
			var new_p := i * GAP - 96 # 96, 160, 224, 288, 352
			e_sm.call("put", 105, 5300, new_p, 53000 + i, 1, 1)
		e_sm.call("step_to", 115)
		gpu_s.call("capture")
		cpu_s.call("capture")
		var prev_sm := {}
		var worst_fwd_sm := 0.0
		var worst_back_sm := 0.0
		for tk in range(104, 114):
			for f in 4:
				var clk := float(tk) + float(f) * 0.25
				if clk <= 104.0:
					continue
				cpu_s.call("frame", PackedInt64Array(), clk)
				gpu_s.call("gpu_frame", PackedInt64Array(), clk, false, 0)
				var gm := _parse_items_at(gpu_s.call("gpu_eval_items_at", clk, PackedInt64Array()))
				for i in range(3, 8):
					var uid := 53000 + i
					if gm.has(uid):
						var pl := float((gm[uid] as Array)[1])
						if prev_sm.has(uid):
							worst_fwd_sm = maxf(worst_fwd_sm, float(prev_sm[uid]) - pl)
							worst_back_sm = maxf(worst_back_sm, pl - float(prev_sm[uid]))
						prev_sm[uid] = pl
		var st_sm: Dictionary = gpu_s.call("stats")
		var max_qstep := 2.0 * float(spd) * 0.25 + 0.15
		_ok(int(st_sm.get("eased", 0)) > 0, "13c1. speed=%d -96 (<=2*GAP) forward shift eases (eased=%d)" % [spd, int(st_sm.get("eased", 0))])
		_ok(worst_fwd_sm <= max_qstep, "13c2. speed=%d -96 (<=2*GAP) forward shift eased at <= 2x speed (worst=%.2f, max=%.2f)" % [spd, worst_fwd_sm, max_qstep])
		_ok(worst_back_sm <= 1e-3, "13c3. speed=%d -96 (<=2*GAP) forward shift has 0 backward steps (worst=%.4f)" % [spd, worst_back_sm])
		_ok(_compare_items_at(cpu_s, gpu_s, 113.75, "13c4-arrive-spd%d" % spd, 1e-2),
			"13c4. speed=%d -96 (<=2*GAP) forward shift converges to exact CPU position" % spd)


# --- 14. --belt-v2-gpu-thread=on|off pooled vs sync parity & lifecycle safety ---------------------------

func _test_gpu_thread_parity() -> void:
	var p := _chain([6000, 6001], [5120, 5120], 8, END_SINK)
	var m := _metas([6000, 6001], [5120, 5120], 0.0, 0.0)
	var packed := _packed(256, 12, 60001)
	var items := _items_at_places(packed[0], packed[1], [6000, 6001], [5120, 5120], 1, 2)
	var e := _build_engine(p, items, 200)

	var d_sync := BeltLinesDraw.new()
	d_sync.gpu_thread = false
	d_sync.mode = "gpu"
	root.add_child(d_sync)
	_ok(not d_sync.frame_thread, "14a. gpu_thread=false keeps frame_thread=false")

	var d_pool := BeltLinesDraw.new()
	d_pool.gpu_thread = true
	d_pool.frame_nowait = false
	d_pool.set_pipe_depth(0)
	d_pool.mode = "gpu"
	root.add_child(d_pool)
	_ok(d_pool.frame_thread, "14b. gpu_thread=true enables frame_thread=true in gpu mode")

	# Respects --belt-v2-frame-thread=off even when gpu_thread=true
	var d_ftoff := BeltLinesDraw.new()
	d_ftoff._frame_thread_flag = false
	d_ftoff.gpu_thread = true
	d_ftoff.mode = "gpu"
	root.add_child(d_ftoff)
	_ok(not d_ftoff.frame_thread, "14c. _frame_thread_flag=false overrides gpu_thread=true")
	d_ftoff.queue_free()

	for d: Node3D in [d_sync, d_pool]:
		d._cards.prepare(1)
		d._cards._turns[1] = true
		d.attach(e)
		d.set_pieces(m)
		d.set_height(0.1)
		d.set_env(false, Vector3(0.0, 0.1, 0.0), false, false, Vector3.ZERO, 0.0)

	# Run 12 stepped frames with LOD anchor updates mid-stream; compare pooled vs sync results
	for step in 12:
		var tk := 200 + step
		if step > 0:
			e.call("step_to", tk)
		var clk := float(tk) + 0.25
		if step == 5:
			for d: Node3D in [d_sync, d_pool]:
				d.set_env(false, Vector3(-20.0, 0.1, 0.0), false, false, Vector3.ZERO, 0.0)
		d_sync.frame(PackedInt64Array(), clk, null)
		d_pool.frame_begin(PackedInt64Array(), clk, null)
		var finished := d_pool.frame_end()
		if step == 0 or step == 6 or step == 11:
			_ok(finished, "14d. step=%d pooled gpu frame_end() completed" % step)
			var a_sync := _parse_items_at(d_sync.native.call("gpu_eval_items_at", clk, PackedInt64Array()))
			var a_pool := _parse_items_at(d_pool.native.call("gpu_eval_items_at", clk, PackedInt64Array()))
			_ok(a_sync.size() == a_pool.size() and a_sync.size() > 0,
				"14e. step=%d pooled vs sync item count matches (%d vs %d)" % [step, a_pool.size(), a_sync.size()])
			var max_err := 0.0
			for uid in a_sync:
				if a_pool.has(uid):
					var sa: Array = a_sync[uid]
					var pa: Array = a_pool[uid]
					max_err = maxf(max_err, absf(float(sa[2]) - float(pa[2])) + absf(float(sa[4]) - float(pa[4])))
				else:
					max_err = 999.0
			_ok(max_err < 1e-4, "14f. step=%d pooled vs sync positions bit-equal (err=%.5f)" % [step, max_err])
			var tp_sync := d_sync.truth_points(PackedFloat32Array())
			var tp_pool := d_pool.truth_points(PackedFloat32Array())
			_ok(tp_sync == tp_pool, "14g. step=%d pooled vs sync truth_points match" % step)

	# Lifecycle safety: attach / apply_debug_item_settings / clear while a pooled GPU task is in flight
	d_pool.frame_nowait = true
	e.call("step_to", 213)
	d_pool.frame_begin(PackedInt64Array(), 213.0, null)
	# Immediately call apply_debug_item_settings, re-attach, and clear without calling frame_end()
	d_pool.apply_debug_item_settings(true)
	_ok(not d_pool._pending and d_pool._task < 0, "14h. apply_debug_item_settings joins pooled gpu task")
	d_pool.frame_begin(PackedInt64Array(), 213.0, null)
	d_pool.attach(e)
	_ok(not d_pool._pending and d_pool._task < 0, "14i. attach joins pooled gpu task")
	d_pool.set_pieces(m)
	d_pool.frame_begin(PackedInt64Array(), 213.0, null)
	d_pool.clear()
	_ok(not d_pool._pending and d_pool._task < 0, "14j. clear joins pooled gpu task")

	d_sync.clear()
	d_sync.queue_free()
	d_pool.queue_free()


# --- 15. Lock-free gpu_snap + exact SmoothState active smoothing regressions & lockstep fuzz -------------

func _make_snap_pair(e: RefCounted, metas: PackedInt64Array, height := 0.1, smooth_mode := "legacy") -> Array:
	var cpu: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	cpu.call("set_smooth_mode", smooth_mode)
	cpu.call("set_draw_snap", true)
	cpu.call("set_back_hold", true)
	cpu.call("set_ease", true)
	cpu.call("attach", e)
	cpu.call("set_pieces", metas)
	cpu.call("set_height", height)

	var gpu: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	gpu.call("set_smooth_mode", smooth_mode)
	gpu.call("set_draw_snap", true)
	gpu.call("set_gpu_snap", true)
	gpu.call("set_gpu_smooth_exact", true)
	gpu.call("set_gpu_mode", true)
	gpu.call("set_back_hold", true)
	gpu.call("set_ease", true)
	gpu.call("attach", e)
	gpu.call("set_pieces", metas)
	gpu.call("set_height", height)
	return [cpu, gpu]


func _max_parity_diff(cpu: RefCounted, gpu: RefCounted, clk: float) -> Array:
	# Returns [count_ok: bool, max_place_diff: float, max_xz_diff: float, gpu_n: int, cpu_n: int]
	var cm := _parse_items_at(cpu.call("items_at", clk, PackedInt64Array()))
	var gm := _parse_items_at(gpu.call("gpu_eval_items_at", clk, PackedInt64Array()))
	if cm.size() != gm.size():
		return [false, 9999.0, 9999.0, gm.size(), cm.size()]
	var max_p := 0.0
	var max_xz := 0.0
	for uid_v in cm:
		var uid := int(uid_v)
		if not gm.has(uid):
			return [false, 9999.0, 9999.0, gm.size(), cm.size()]
		var c: Array = cm[uid]
		var g: Array = gm[uid]
		var cp := float(c[1])
		var gp := float(g[1])
		if cp >= 0.0 and gp >= 0.0:
			max_p = maxf(max_p, absf(cp - gp))
		var dx := absf(float(c[2]) - float(g[2]))
		var dz := absf(float(c[4]) - float(g[4]))
		max_xz = maxf(max_xz, maxf(dx, dz))
	return [true, max_p, max_xz, gm.size(), cm.size()]


func _test_gpu_snap_exact_parity_regressions() -> void:
	# 15a. Fractional-tick t0+1 backward correction on moving express block (speed=24, t0+0.75 -> t0+0.90)
	var p_a := _chain([7000], [8192], 24, END_SINK)
	var m_a := _metas([7000], [8192], 0.0, 0.0)
	var pk_a := _packed(2000, 12, 70000)
	var it_a := _items_at_places(pk_a[0], pk_a[1], [7000], [8192], 1, 1)
	var e_a := _build_engine(p_a, it_a, 100, 64)
	var pair_a := _make_snap_pair(e_a, m_a)
	var cpu_a: RefCounted = pair_a[0]
	var gpu_a: RefCounted = pair_a[1]
	e_a.call("step_to", 104)
	cpu_a.call("capture")
	gpu_a.call("capture")
	var last_a := {}
	var worst_back_a := 0.0
	var worst_diff_a := 0.0
	var ok_a := true
	# Advance to 101.75 cleanly
	for clk_v in [100.5, 101.0, 101.25, 101.5, 101.75]:
		var clk := float(clk_v)
		cpu_a.call("frame", PackedInt64Array(), clk)
		gpu_a.call("gpu_frame", PackedInt64Array(), clk, false, 0)
		var gm := _parse_items_at(gpu_a.call("gpu_eval_items_at", clk, PackedInt64Array()))
		for uid_v in gm:
			last_a[int(uid_v)] = float((gm[uid_v] as Array)[1])
	# Now rewind & shift block backward by +43 at tick 102 (t0+1 while drawn is 101.75 -> 101.90!)
	for i in 12:
		e_a.call("take", 102, 70000 + i, 7000)
	for i in 12:
		e_a.call("put", 102, 7000, 2000 - 48 + i * GAP + 43, 70000 + i, 1, 1)
	e_a.call("step_to", 108)
	cpu_a.call("capture")
	gpu_a.call("capture")
	for clk_v in [101.90, 102.0, 102.25, 102.5, 102.75, 103.0, 103.5, 104.0, 105.0, 106.0]:
		var clk := float(clk_v)
		cpu_a.call("frame", PackedInt64Array(), clk)
		gpu_a.call("gpu_frame", PackedInt64Array(), clk, false, 0)
		var diff := _max_parity_diff(cpu_a, gpu_a, clk)
		if not bool(diff[0]):
			ok_a = false
		worst_diff_a = maxf(worst_diff_a, float(diff[2]))
		var gm := _parse_items_at(gpu_a.call("gpu_eval_items_at", clk, PackedInt64Array()))
		for uid_v in gm:
			var uid := int(uid_v)
			var pl := float((gm[uid] as Array)[1])
			if last_a.has(uid) and pl >= 0.0:
				worst_back_a = maxf(worst_back_a, pl - float(last_a[uid]))
			last_a[uid] = pl
	_ok(ok_a and worst_back_a <= 1e-3 and worst_diff_a < 1e-4,
		"15a. fractional-tick t0+1 backward shift (speed=24): 0 backs (%.4f) & exact CPU parity (diff=%.6f)" % [worst_back_a, worst_diff_a])

	# 15b. stop-go synthetic block stop & start across t0+2 (no overshoot on stop, no freeze on start)
	var p_b := _chain([7100], [8192], 16, END_DEAD)
	var m_b := _metas([7100], [8192], 0.0, 0.0)
	# Item 0 is blocker at place 0; item 1 at 112 moves 16/tick and stops at place 64 at tick 103 (t0+2 from t0=101)!
	var it_b := PackedInt64Array([7100, 0, 71000, 1, 1, 7100, 112, 71001, 1, 1])
	var e_b := _build_engine(p_b, it_b, 100, 64)
	var pair_b := _make_snap_pair(e_b, m_b)
	var cpu_b: RefCounted = pair_b[0]
	var gpu_b: RefCounted = pair_b[1]
	e_b.call("step_to", 101)
	cpu_b.call("capture")
	gpu_b.call("capture")
	cpu_b.call("frame", PackedInt64Array(), 100.5)
	gpu_b.call("gpu_frame", PackedInt64Array(), 100.5, false, 0)
	# Shift item 1 backward by +16 at tick 101 (so it enters smoothing/synth), then it reaches dead stop at 64 by tick 104,
	# then blocker is removed at tick 107 so it starts moving again!
	e_b.call("take", 101, 71001, 7100)
	e_b.call("put", 101, 7100, 112, 71001, 1, 1)
	e_b.call("step_to", 107)
	e_b.call("take", 107, 71000, 7100)
	e_b.call("step_to", 114)
	cpu_b.call("capture")
	gpu_b.call("capture")
	var ok_b := true
	var worst_diff_b := 0.0
	var worst_back_b := 0.0
	var last_b := -1.0
	var min_place_during_stop := 9999.0
	var moved_after_start := false
	for tk in range(101, 112):
		for f in 4:
			var clk := float(tk) + float(f) * 0.25
			cpu_b.call("frame", PackedInt64Array(), clk)
			gpu_b.call("gpu_frame", PackedInt64Array(), clk, false, 0)
			var diff := _max_parity_diff(cpu_b, gpu_b, clk)
			if not bool(diff[0]):
				ok_b = false
			worst_diff_b = maxf(worst_diff_b, float(diff[2]))
			var gm := _parse_items_at(gpu_b.call("gpu_eval_items_at", clk, PackedInt64Array()))
			if gm.has(71001):
				var pl := float((gm[71001] as Array)[1])
				if last_b >= 0.0:
					worst_back_b = maxf(worst_back_b, pl - last_b)
				last_b = pl
				if clk >= 103.5 and clk <= 106.75:
					min_place_during_stop = minf(min_place_during_stop, pl)
				if clk >= 109.0 and pl < 48.0:
					moved_after_start = true
	_ok(ok_b and worst_diff_b < 1e-4 and worst_back_b <= 1e-3 and min_place_during_stop >= 63.9 and moved_after_start,
		"15b. stop-go across t0+2: no overshoot (min_stop=%.2f), moves after start (%s), 0 backs (%.4f), exact CPU parity (diff=%.6f)" % [
			min_place_during_stop, moved_after_start, worst_back_b, worst_diff_b])

	# 15c. Future B_new (born >= t0+2) & partial-shift block (20 items: 19 shifted +16, 1 outlier shifted 0)
	var p_c := _chain([7200], [8192], 8, END_DEAD)
	var m_c := _metas([7200], [8192], 0.0, 0.0)
	# Blocker at 0, then 20 items packed at 200..200+19*64
	var pl_c: Array = [0]
	var u_c: Array = [72000]
	for i in 20:
		pl_c.append(256 + i * GAP)
		u_c.append(72001 + i)
	var it_c := _items_at_places(pl_c, u_c, [7200], [8192], 1, 1)
	var e_c := _build_engine(p_c, it_c, 100, 64)
	var pair_c := _make_snap_pair(e_c, m_c)
	var cpu_c: RefCounted = pair_c[0]
	var gpu_c: RefCounted = pair_c[1]
	e_c.call("step_to", 101)
	cpu_c.call("capture")
	gpu_c.call("capture")
	cpu_c.call("frame", PackedInt64Array(), 100.0)
	gpu_c.call("gpu_frame", PackedInt64Array(), 100.0, false, 0)
	# At tick 102 (t0+2 from t0=100!): create a new block B_new where 19 items shift +16 and 1 outlier (item 19) stays unshifted (0)
	e_c.call("step_to", 102)
	for i in 20:
		e_c.call("take", 102, 72001 + i, 7200)
	# 19 items shifted backward by +16 (so place at 102 is 256 - 16 + i*64 + 16 = 256 + i*64),
	# 1 outlier (i=19) at unshifted place 256 - 16 + 19*64 + 32 (shifted by +32, different shift -> outlier!)
	for i in 19:
		e_c.call("put", 102, 7200, 256 + i * GAP, 72001 + i, 1, 1)
	e_c.call("put", 102, 7200, 256 + 19 * GAP + 16, 72020, 1, 1)
	e_c.call("step_to", 110)
	cpu_c.call("capture")
	gpu_c.call("capture")
	var ok_c := true
	var worst_diff_c := 0.0
	var saw_blk_smooth_and_outlier := false
	var hold_dirty_pages := 0
	for tk in range(100, 109):
		for f in 4:
			var clk := float(tk) + float(f) * 0.25
			if clk <= 100.0:
				continue
			cpu_c.call("frame", PackedInt64Array(), clk)
			var res_c: Dictionary = gpu_c.call("gpu_frame", PackedInt64Array(), clk, false, 0)
			var diff := _max_parity_diff(cpu_c, gpu_c, clk)
			if not bool(diff[0]):
				ok_c = false
			worst_diff_c = maxf(worst_diff_c, float(diff[2]))
			if absf(clk - 102.25) < 1e-4:
				var stc: Dictionary = gpu_c.call("stats")
				if int(stc.get("gpu_active_smooth_blks", 0)) >= 1 and int(stc.get("gpu_active_smooth_recs", 0)) == 1:
					saw_blk_smooth_and_outlier = true
			if clk >= 102.25 and clk <= 102.75:
				hold_dirty_pages += ((res_c.get("items_pages", {}) as Dictionary).get("pages", []) as Array).size()
				hold_dirty_pages += ((res_c.get("blocks_pages", {}) as Dictionary).get("pages", []) as Array).size()
	_ok(ok_c and worst_diff_c < 1e-4, "15c1. future B_new + partial shift (19+1): exact CPU parity for all 20 items (diff=%.6f)" % worst_diff_c)
	_ok(saw_blk_smooth_and_outlier and hold_dirty_pages == 0,
		"15c2. future B_new + partial shift: majority 19 use 1 smoothed block, 1 outlier uses synth slot, 0 dirty pages while holding (got %d)" % hold_dirty_pages)

	# 15d. Clamped clock (drawn == prev_drawn) with update + consolidate() into held block
	var p_d := _chain([7300], [8192], 8, END_DEAD)
	var m_d := _metas([7300], [8192], 0.0, 0.0)
	# Two groups that will join and consolidate: front group (0, 64) standing at dead end, back group (160, 224) catching up
	var it_d := _items_at_places([0, 64, 160, 224], [73000, 73001, 73002, 73003], [7300], [8192], 1, 1)
	var e_d := _build_engine(p_d, it_d, 100, 64)
	var pair_d := _make_snap_pair(e_d, m_d)
	var cpu_d: RefCounted = pair_d[0]
	var gpu_d: RefCounted = pair_d[1]
	e_d.call("step_to", 106) # back group catches up at tick 104 (160 - 4*8 = 128) -> multi-seg group!
	cpu_d.call("capture")
	gpu_d.call("capture")
	# Draw at 105.5
	cpu_d.call("frame", PackedInt64Array(), 105.5)
	gpu_d.call("gpu_frame", PackedInt64Array(), 105.5, false, 0)
	# Now perturb back group backward by +16 at tick 105 and capture while clock stays CLAMPED at 105.5!
	e_d.call("take", 105, 73002, 7300)
	e_d.call("take", 105, 73003, 7300)
	e_d.call("put", 105, 7300, 144, 73002, 1, 1)
	e_d.call("put", 105, 7300, 208, 73003, 1, 1)
	e_d.call("step_to", 112) # back group re-joins and consolidates as drawn advances!
	cpu_d.call("capture")
	gpu_d.call("capture")
	var ok_d := true
	var worst_diff_d := 0.0
	# Two clamped frames at 105.5, then advance through join & consolidate up to 111.5
	for clk_v in [105.5, 105.5, 106.0, 106.5, 107.0, 107.5, 108.0, 108.5, 109.0, 110.0, 111.0]:
		var clk := float(clk_v)
		if absf(clk - 108.0) < 1e-4 or absf(clk - 110.0) < 1e-4:
			# Trigger capture_impl -> snap_prune_locked -> consolidate(t0)!
			e_d.call("step_to", int(clk) + 2)
			cpu_d.call("capture")
			gpu_d.call("capture")
		cpu_d.call("frame", PackedInt64Array(), clk)
		gpu_d.call("gpu_frame", PackedInt64Array(), clk, false, 0)
		var diff := _max_parity_diff(cpu_d, gpu_d, clk)
		if not bool(diff[0]):
			ok_d = false
		worst_diff_d = maxf(worst_diff_d, float(diff[2]))
	_ok(ok_d and worst_diff_d < 1e-4, "15d. clamped clock + consolidate() into held block: exact CPU parity (diff=%.6f)" % worst_diff_d)

	# 15e. Lock-free gpu_snap under debug_hold_tables(): 0 skipped frames, exact fresh truth_points, non-blocking gpu_mv_buf & setters
	var p_e := _chain([7400], [4096], 8, END_SINK)
	var m_e := _metas([7400], [4096], 0.0, 0.0)
	var pk_e := _packed(512, 10, 74000)
	var it_e := _items_at_places(pk_e[0], pk_e[1], [7400], [4096], 1, 1)
	var e_e := _build_engine(p_e, it_e, 100, 64)
	var draw_e := BeltLinesDraw.new()
	draw_e.draw_snap = true
	draw_e.gpu_snap = true
	draw_e.gpu_smooth_exact = true
	draw_e.mode = "gpu"
	root.add_child(draw_e)
	draw_e.attach(e_e)
	draw_e.set_pieces(m_e)
	draw_e.set_height(0.1)
	draw_e.frame(PackedInt64Array(), 100.0, null)
	e_e.call("step_to", 104)
	draw_e.frame(PackedInt64Array(), 101.0, null)
	var tp_e0: Array = draw_e.truth_points(PackedFloat32Array())
	draw_e.native.call("debug_hold_tables", 150)
	var te0 := Time.get_ticks_usec()
	draw_e.native.call("set_lod_bands", true, Vector3(0.0, 0.1, 0.0), 30.0, 60.0, Vector2.ZERO)
	draw_e.native.call("set_kind_full", 1, 2, 0.03, 0.08, true)
	var res_e: Dictionary = draw_e.native.call("gpu_frame", PackedInt64Array(), 102.5, true, 0)
	var tp_e1: Array = draw_e.native.call("truth_points", PackedFloat32Array())
	var mv_e1: PackedFloat32Array = draw_e.native.call("gpu_mv_buf", 1)
	var elapsed_e_ms := float(Time.get_ticks_usec() - te0) / 1000.0
	draw_e.native.call("debug_hold_wait")
	var st_e: Dictionary = draw_e.native.call("stats")
	var var1_e := false
	for k_v in (res_e.get("kinds", []) as Array):
		var ka := k_v as Array
		if ItemCards.variant_of(int(ka[0])) == 1:
			var1_e = true
	_ok(elapsed_e_ms < 50.0, "15e1. gpu_snap under debug_hold_tables did not block (%.1f ms)" % elapsed_e_ms)
	_ok(not bool(res_e.get("skipped", true)), "15e2. gpu_snap gpu_frame returned skipped=false while tables_mx_ held")
	_ok(tp_e1 != tp_e0 and not tp_e1.is_empty(), "15e3. gpu_snap truth_points returned fresh 102.5 positions while tables_mx_ held")
	_ok(mv_e1.size() > 0, "15e4. gpu_snap gpu_mv_buf returned non-empty MV buffer without blocking")
	_ok(var1_e and bool(st_e.get("gpu_snap_on", false)) and int(st_e.get("gpu_truth_skips", 0)) == 0 and int(st_e.get("index_builds", 0)) == 0,
		"15e5. gpu_snap applied set_kind_full immediately, 0 truth_skips, 0 index_builds")
	draw_e.clear()
	draw_e.queue_free()

	# 15f. Whole-tick bit-equality & fractional-tick parity lockstep fuzz (60 frames + steady 0-byte check)
	var p_f := PackedInt64Array()
	# Line 0: straight + curve + straight (speed 16, dead end); Line 1: straight -> Line 0 handover (speed 8)
	p_f.append_array(_chain([7500, 7501, 7502], [1024, 512, 1024], 16, END_DEAD, [SH_STRAIGHT, SH_CURVE, SH_STRAIGHT]))
	p_f.append_array([7503, 2048, 8, 7502, END_DEAD, SH_STRAIGHT])
	var m_f := PackedInt64Array()
	m_f.append_array(_metas([7500, 7501, 7502], [1024, 512, 1024], 0.0, 0.0, [K_STRAIGHT, K_CURVE, K_STRAIGHT]))
	m_f.append_array(_metas([7503], [2048], -16.0, 2.0, [K_STRAIGHT]))
	var it_f := PackedInt64Array()
	for i in 10:
		it_f.append_array([7500, 64 + i * GAP, 75000 + i, 1, 1 + (i % 3)])
	for i in 8:
		it_f.append_array([7503, 128 + i * GAP, 75100 + i, 2, 1])
	var e_f := _build_engine(p_f, it_f, 100, 64)
	var pair_f := _make_snap_pair(e_f, m_f, 0.1, "strict")
	var cpu_f: RefCounted = pair_f[0]
	var gpu_f: RefCounted = pair_f[1]
	cpu_f.call("set_kind_full", 1, 2, 0.04, 0.08, true)
	gpu_f.call("set_kind_full", 1, 2, 0.04, 0.08, true)
	cpu_f.call("set_kind_full", 2, 1, 0.02, 0.05, true)
	gpu_f.call("set_kind_full", 2, 1, 0.02, 0.05, true)
	e_f.call("step_to", 104)
	cpu_f.call("capture")
	gpu_f.call("capture")
	var ok_f := true
	var worst_xz_f := 0.0
	var worst_whole_p_f := 0.0
	var total_frames_f := 0
	var steady_zero_ok := true
	for step in 60:
		var clk := 100.0 + float(step) * 0.5
		var tk := int(floor(clk))
		# Inject periodic stops, starts, rewinds, shifts, and relabels
		if step == 10:
			e_f.call("take", tk, 75000, 7500)
			e_f.call("step_to", tk + 4)
			cpu_f.call("capture")
			gpu_f.call("capture")
		elif step == 20:
			# Shift a run backward by +24
			e_f.call("take", tk, 75002, 7500)
			e_f.call("put", tk, 7500, 240, 75002, 1, 2)
			e_f.call("step_to", tk + 4)
			cpu_f.call("capture")
			gpu_f.call("capture")
		elif step == 30:
			# Relabel swap
			cpu_f.call("relabel", 75003, 75004)
			gpu_f.call("relabel", 75003, 75004)
		elif step == 40:
			# Step engine ahead smoothly for 15 ticks so steps 42..58 are steady frames with 0 captures!
			e_f.call("step_to", tk + 16)
			cpu_f.call("capture")
			gpu_f.call("capture")
		elif step < 40 and (step % 4 == 0):
			e_f.call("step_to", tk + 4)
			cpu_f.call("capture")
			gpu_f.call("capture")
		cpu_f.call("frame", PackedInt64Array(), clk)
		var res_f: Dictionary = gpu_f.call("gpu_frame", PackedInt64Array(), clk, false, 0)
		total_frames_f += 1
		var diff := _max_parity_diff(cpu_f, gpu_f, clk)
		if not bool(diff[0]):
			ok_f = false
		worst_xz_f = maxf(worst_xz_f, float(diff[2]))
		if absf(clk - floor(clk)) < 1e-6:
			worst_whole_p_f = maxf(worst_whole_p_f, float(diff[1]))
		# On steady frames without handovers (steps 55..58), verify 0 GPU pages uploaded!
		if step >= 55 and step <= 58:
			var stf: Dictionary = gpu_f.call("stats")
			if int(stf.get("gpu_active_smooth_blks", 0)) == 0 and int(stf.get("gpu_active_smooth_recs", 0)) == 0:
				var ip_n := ((res_f.get("items_pages", {}) as Dictionary).get("pages", []) as Array).size()
				var bp_n := ((res_f.get("blocks_pages", {}) as Dictionary).get("pages", []) as Array).size()
				if ip_n != 0 or bp_n != 0:
					steady_zero_ok = false
	_ok(ok_f and worst_xz_f < 1e-4 and worst_whole_p_f < 1e-3,
		"15f1. 60-frame lockstep fuzz (stops/starts/shifts/curves/piles/relabels): exact CPU parity (frames=%d, worst_xz=%.6f, worst_whole_p=%.4f)" % [
			total_frames_f, worst_xz_f, worst_whole_p_f])

	# Also verify 20 consecutive steady-flowing frames on a multi-item gpu_snap belt upload 0 bytes total!
	var p_st := _chain([7550], [8192], 16, END_SINK)
	var m_st := _metas([7550], [8192], 0.0, 0.0)
	var pk_st := _packed(2048, 24, 75500)
	var it_st := _items_at_places(pk_st[0], pk_st[1], [7550], [8192], 1, 2)
	var e_st := _build_engine(p_st, it_st, 100, 64)
	var pair_st := _make_snap_pair(e_st, m_st)
	var gpu_st: RefCounted = pair_st[1]
	e_st.call("step_to", 130)
	gpu_st.call("capture")
	gpu_st.call("gpu_frame", PackedInt64Array(), 100.0, false, 0)
	var steady_dirty_pages := 0
	for k in range(1, 21):
		var res_st: Dictionary = gpu_st.call("gpu_frame", PackedInt64Array(), 100.0 + float(k) * 0.5, false, 0)
		steady_dirty_pages += ((res_st.get("items_pages", {}) as Dictionary).get("pages", []) as Array).size()
		steady_dirty_pages += ((res_st.get("blocks_pages", {}) as Dictionary).get("pages", []) as Array).size()
	_ok(steady_zero_ok and steady_dirty_pages == 0,
		"15f2. steady frames in gpu_snap upload 0 bytes (0 dirty item/block pages, got %d)" % steady_dirty_pages)

	# 15g. --belt-v2-gpu-smooth=analytic fallback cleanly toggles off/on
	var d_an := BeltLinesDraw.new()
	d_an.gpu_smooth_exact = false
	d_an.mode = "gpu"
	root.add_child(d_an)
	d_an.attach(e_f)
	d_an.set_pieces(m_f)
	d_an.set_height(0.1)
	d_an.frame(PackedInt64Array(), 105.0, null)
	var st_an: Dictionary = d_an.native.call("stats")
	_ok(not bool(st_an.get("gpu_smooth_exact", true)) and not bool(st_an.get("gpu_snap_on", true)),
		"15g1. gpu_smooth=analytic routes cleanly to legacy analytical path")
	d_an.gpu_smooth_exact = true
	d_an.frame(PackedInt64Array(), 105.5, null)
	var st_ex: Dictionary = d_an.native.call("stats")
	_ok(bool(st_ex.get("gpu_smooth_exact", false)) and bool(st_ex.get("gpu_snap_on", false)),
		"15g2. toggling gpu_smooth_exact back to true re-enables lock-free gpu_snap cleanly")
	d_an.clear()
	d_an.queue_free()

	# 15h1. Block-level hold preserved when a rewind kills & replaces the holding block (prev_blk_gen regression)
	var p_h := _chain([7600], [8192], 8, END_SINK)
	var m_h := _metas([7600], [8192], 0.0, 0.0)
	var pk_h := _packed(2048, 12, 76000)
	var it_h := _items_at_places(pk_h[0], pk_h[1], [7600], [8192], 1, 1)
	var e_h := _build_engine(p_h, it_h, 100, 64)
	var pair_h := _make_snap_pair(e_h, m_h)
	var cpu_h: RefCounted = pair_h[0]
	var gpu_h: RefCounted = pair_h[1]
	e_h.call("step_to", 112)
	cpu_h.call("capture")
	gpu_h.call("capture")
	# Draw up to 108.667 while moving smoothly (starting at 105.0 so history before tick 108 is preserved)
	for s_i in 12:
		var c_t := 105.0 + float(s_i) / 3.0
		cpu_h.call("frame", PackedInt64Array(), c_t)
		gpu_h.call("gpu_frame", PackedInt64Array(), c_t, false, 0)
	# Rewind #1 at tick 108 via piece rebuild: shift entire 12-item train back +32 -> single block enters block-level hold
	var rd1 := PackedInt64Array()
	for i in 12:
		rd1.append_array([7600, 2048 - 8 * 8 + 32 + i * GAP, 76000 + i, 1, 1])
	e_h.call("rebuild", 108, 7600, rd1)
	e_h.call("step_to", 114)
	cpu_h.call("capture")
	gpu_h.call("capture")
	var h_ok := true
	var saw_blk_hold := false
	for s_i in 3:
		var c_t := 109.0 + float(s_i) / 3.0
		cpu_h.call("frame", PackedInt64Array(), c_t)
		gpu_h.call("gpu_frame", PackedInt64Array(), c_t, false, 0)
		var sth: Dictionary = gpu_h.call("stats")
		if int(sth.get("gpu_active_smooth_blks", 0)) > 0:
			saw_blk_hold = true
		var dh := _max_parity_diff(cpu_h, gpu_h, c_t)
		if not bool(dh[0]) or float(dh[2]) > 1e-4:
			h_ok = false
	# Rewind #2 while block is STILL holding: shift further back +48 AND replace the holding block with a new blk_gen
	# (by rebuilding with a fresh front item 76099 at tick 109 so the old holding block is killed & replaced)
	var rd2 := PackedInt64Array([7600, 2048 - 9 * 8 + 48 - GAP, 76099, 1, 1])
	for i in 12:
		rd2.append_array([7600, 2048 - 9 * 8 + 48 + i * GAP, 76000 + i, 1, 1])
	e_h.call("rebuild", 109, 7600, rd2)
	e_h.call("step_to", 122)
	cpu_h.call("capture")
	gpu_h.call("capture")
	for s_i in 30:
		var c_t := 110.0 + float(s_i) / 3.0
		cpu_h.call("frame", PackedInt64Array(), c_t)
		gpu_h.call("gpu_frame", PackedInt64Array(), c_t, false, 0)
		var sth2: Dictionary = gpu_h.call("stats")
		if int(sth2.get("gpu_active_smooth_blks", 0)) > 0:
			saw_blk_hold = true
		var dh := _max_parity_diff(cpu_h, gpu_h, c_t)
		if not bool(dh[0]) or float(dh[2]) > 1e-4:
			h_ok = false
			break
	var sth_end: Dictionary = gpu_h.call("stats")
	_ok(h_ok and saw_blk_hold, "15h1. block-level hold preserved across rewind block replacement (prev_blk_gen, saw_blk_hold=%s, bh=%d)" % [
		saw_blk_hold, int(sth_end.get("back_held", 0))])

	# 15h2. Future-KF block update uploads 0 item pages (only block slot updated)
	var p_fk := _chain([7610], [8192], 8, END_DEAD)
	var m_fk := _metas([7610], [8192], 0.0, 0.0)
	var pk_fk := _packed(512, 32, 76100)
	var it_fk := _items_at_places(pk_fk[0], pk_fk[1], [7610], [8192], 1, 1)
	var e_fk := _build_engine(p_fk, it_fk, 100, 64)
	var pair_fk := _make_snap_pair(e_fk, m_fk)
	var cpu_fk: RefCounted = pair_fk[0]
	var gpu_fk: RefCounted = pair_fk[1]
	e_fk.call("step_to", 110)
	cpu_fk.call("capture")
	gpu_fk.call("capture")
	cpu_fk.call("frame", PackedInt64Array(), 102.0)
	gpu_fk.call("gpu_frame", PackedInt64Array(), 102.0, false, 0)
	# Step to 180 so the block acquires its future stop keyframe at the dead end (well past t0=103)
	e_fk.call("step_to", 180)
	cpu_fk.call("capture")
	gpu_fk.call("capture")
	cpu_fk.call("frame", PackedInt64Array(), 103.0)
	var res_fk: Dictionary = gpu_fk.call("gpu_frame", PackedInt64Array(), 103.0, false, 0)
	var fk_ip := ((res_fk.get("items_pages", {}) as Dictionary).get("pages", []) as Array).size()
	var fk_diff := _max_parity_diff(cpu_fk, gpu_fk, 103.0)
	_ok(fk_ip == 0 and bool(fk_diff[0]) and float(fk_diff[2]) < 1e-4,
		"15h2. future-KF block update uploads 0 item pages & matches CPU (item_pages=%d, worst_xz=%.6f)" % [fk_ip, float(fk_diff[2])])

	# 15h3. Pre-capture !snap (when worker holds tables_mx_ before first snap publish) returns empty=true, skipped=false
	var gpu_emp: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	gpu_emp.call("set_draw_snap", true)
	gpu_emp.call("set_gpu_mode", true)
	gpu_emp.call("set_gpu_snap", true)
	gpu_emp.call("set_gpu_smooth_exact", true)
	gpu_emp.call("set_async_skip", true)
	gpu_emp.call("attach", e_fk)
	gpu_emp.call("debug_hold_tables", 60)
	var res_emp: Dictionary = gpu_emp.call("gpu_frame", PackedInt64Array(), 100.0, false, 0)
	gpu_emp.call("debug_hold_wait")
	_ok(not bool(res_emp.get("skipped", true)) and bool(res_emp.get("empty", false)),
		"15h3. pre-capture !snap returns skipped=false, empty=true (res=%s)" % [res_emp])

	# 15h4. Item hidden via blk=-1 for 5 ticks then reappearing +40 back preserves st.sm hold with 0-byte steady hide
	var p_hd := _chain([7620], [8192], 8, END_SINK)
	var m_hd := _metas([7620], [8192], 0.0, 0.0)
	var it_hd := PackedInt64Array([7620, 512, 76200, 1, 1])
	var e_hd := _build_engine(p_hd, it_hd, 100, 64)
	var pair_hd := _make_snap_pair(e_hd, m_hd)
	var cpu_hd: RefCounted = pair_hd[0]
	var gpu_hd: RefCounted = pair_hd[1]
	# Take item at tick 104, re-put at tick 109 shifted back +40 -> steady crossing of blk=-1 then reappear!
	e_hd.call("take", 104, 76200, 7620)
	e_hd.call("put", 109, 7620, 512 - 3 * 8 + 40, 76200, 1, 1)
	e_hd.call("step_to", 118)
	cpu_hd.call("capture")
	gpu_hd.call("capture")
	var hd_ok := true
	var hide_dirty := 0
	for s_i in 45:
		var c_t := 102.0 + float(s_i) / 3.0
		cpu_hd.call("frame", PackedInt64Array(), c_t)
		var r_hd: Dictionary = gpu_hd.call("gpu_frame", PackedInt64Array(), c_t, false, 0)
		if absf(c_t - 104.0) < 0.01:
			hide_dirty += ((r_hd.get("items_pages", {}) as Dictionary).get("pages", []) as Array).size()
		var d_hd := _max_parity_diff(cpu_hd, gpu_hd, c_t)
		if not bool(d_hd[0]) or float(d_hd[2]) > 1e-4:
			hd_ok = false
			break
	_ok(hd_ok and hide_dirty == 0, "15h4. item hidden via blk=-1 then reappearing preserves CPU hold parity & 0 dirty item pages on steady hide (hide_dirty=%d)" % hide_dirty)

	# 15i. BeltLinesDraw defaults to GPU mode for v2 and cleanly switches to CPU mode
	var d_def := BeltLinesDraw.new()
	_ok(d_def.mode == "gpu" and d_def.gpu_snap and d_def.gpu_smooth_exact and d_def._cards.record_tex == 2,
		"15i1. BeltLinesDraw defaults to mode=gpu, gpu_snap=true, gpu_smooth_exact=true, record_tex=2")
	d_def.mode = "cpu"
	_ok(d_def.mode == "cpu" and d_def._cards.record_tex == 0,
		"15i2. setting mode=cpu cleanly restores CPU MultiMesh mode (record_tex=0)")
	d_def.clear()
	d_def.queue_free()

	# 15j. Mid-run toggling of gpu_snap, gpu_smooth_exact, and mode on a live attached BeltLinesDraw
	var p_tog := _chain([7650], [8192], 16, END_SINK)
	var m_tog := _metas([7650], [8192], 0.0, 0.0)
	var pk_tog := _packed(2048, 12, 76500)
	var it_tog := _items_at_places(pk_tog[0], pk_tog[1], [7650], [8192], 1, 1)
	var e_tog := _build_engine(p_tog, it_tog, 100, 64)
	var cpu_ref: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	cpu_ref.call("set_draw_snap", true)
	cpu_ref.call("set_back_hold", true)
	cpu_ref.call("set_ease", true)
	cpu_ref.call("attach", e_tog)
	cpu_ref.call("set_pieces", m_tog)
	cpu_ref.call("set_height", 0.1)

	var d_tog := BeltLinesDraw.new()
	d_tog.first_capture_worker = false
	d_tog.draw_snap = true
	d_tog.gpu_snap = true
	d_tog.gpu_smooth_exact = true
	d_tog.mode = "gpu"
	root.add_child(d_tog)
	d_tog.attach(e_tog)
	d_tog.set_pieces(m_tog)
	d_tog.set_height(0.1)

	cpu_ref.call("capture")
	d_tog.frame(PackedInt64Array(), 100.0, null)
	e_tog.call("step_to", 130)
	cpu_ref.call("capture")

	var tog_ok := true
	var tog_steps: Array = [
		[102.0, "gpu", true, true, true, 2],
		[103.5, "gpu", false, true, false, 2],
		[105.0, "gpu", true, true, true, 2],
		[106.5, "gpu", true, false, false, 2],
		[108.0, "gpu", true, true, true, 2],
		[109.5, "cpu", true, true, false, 0],
		[111.0, "gpu", true, true, true, 2],
	]
	for step_v in tog_steps:
		var stp := step_v as Array
		var clk := float(stp[0])
		d_tog.mode = str(stp[1])
		d_tog.gpu_snap = bool(stp[2])
		d_tog.gpu_smooth_exact = bool(stp[3])
		cpu_ref.call("frame", PackedInt64Array(), clk)
		d_tog.frame(PackedInt64Array(), clk, null)
		var st_t: Dictionary = d_tog.native.call("stats")
		var tp_c := _truth_point_set(cpu_ref.call("truth_points", PackedFloat32Array()))
		var tp_d := _truth_point_set(d_tog.truth_points(PackedFloat32Array()))
		if bool(st_t.get("gpu_snap_on", false)) != bool(stp[4]) or d_tog._cards.record_tex != int(stp[5]) or tp_d != tp_c or tp_d.is_empty():
			tog_ok = false
			print("  15j mismatch at clk=%.1f mode=%s snap=%s exact=%s: gpu_snap_on=%s rec_tex=%d tp_match=%s empty=%s" % [
				clk, stp[1], stp[2], stp[3], st_t.get("gpu_snap_on", false), d_tog._cards.record_tex, tp_d == tp_c, tp_d.is_empty()])
			break
	_ok(tog_ok, "15j. mid-run toggling of gpu_snap, gpu_smooth_exact, and mode preserves exact truth_points parity")
	d_tog.clear()
	d_tog.queue_free()

	# 15k. synth_slot2 cross-line handover onto smoothed b1 (b0 un-smoothed & BOTH b0+b1 smoothed)
	for both_smooth_i in 2:
		var both_smooth := (both_smooth_i == 1)
		var p_k := PackedInt64Array()
		# Piece 7700 (speed 16, len 1024) feeds piece 7701 (speed 8, len 1024, END_SINK) -> 2 distinct lines
		p_k.append_array([7700, 1024, 16, 7701, END_DEAD, SH_STRAIGHT])
		p_k.append_array([7701, 1024, 8, -1, END_SINK, SH_STRAIGHT])
		var m_k := PackedInt64Array()
		m_k.append_array(_metas([7700], [1024], 4.0, 0.0, [K_STRAIGHT]))
		m_k.append_array(_metas([7701], [1024], 0.0, 0.0, [K_STRAIGHT]))
		var it_k := PackedInt64Array()
		var lead0 := 18 if both_smooth else 24
		var b1_lead0 := 638 if both_smooth else 640
		for i in 6:
			it_k.append_array([7700, lead0 + i * GAP, 77000 + i, 1, 1])
		for i in 6:
			it_k.append_array([7701, b1_lead0 + i * GAP, 77100 + i, 1, 1])
		var e_k := _build_engine(p_k, it_k, 100, 64)
		var pair_k := _make_snap_pair(e_k, m_k)
		var cpu_k: RefCounted = pair_k[0]
		var gpu_k: RefCounted = pair_k[1]
		cpu_k.call("capture")
		gpu_k.call("capture")
		e_k.call("step_to", 104)
		cpu_k.call("capture")
		gpu_k.call("capture")
		for clk_v in [100.0, 100.5, 101.0]:
			var clk := float(clk_v)
			cpu_k.call("frame", PackedInt64Array(), clk)
			gpu_k.call("gpu_frame", PackedInt64Array(), clk, false, 0)
		# Shift downstream train (7701) backward +16 at tick 101 so b1 enters block-level hold
		var rd_b1 := PackedInt64Array()
		for i in 6:
			rd_b1.append_array([7701, b1_lead0 - 8 + 16 + i * GAP, 77100 + i, 1, 1])
		e_k.call("rebuild", 101, 7701, rd_b1)
		if both_smooth:
			# Also shift upstream train (7700) backward +12 at tick 101 (lead0=18 -> 2 -> 14) so BOTH b0 and b1 are
			# block-smoothed at 101.25..101.5 right while item 77000 hands over from b0 to b1 -> exercises synth_slot2!
			var rd_b0 := PackedInt64Array()
			for i in 6:
				rd_b0.append_array([7700, lead0 - 16 + 12 + i * GAP, 77000 + i, 1, 1])
			e_k.call("rebuild", 101, 7700, rd_b0)
		e_k.call("step_to", 130)
		cpu_k.call("capture")
		gpu_k.call("capture")
		var k_ok := true
		var worst_k := 0.0
		var max_sm_blks := 0
		var saw_handover_on_smooth := false
		for tk in range(101, 118):
			for f in 4:
				var clk := float(tk) + float(f) * 0.25
				if clk <= 101.0:
					continue
				cpu_k.call("frame", PackedInt64Array(), clk)
				gpu_k.call("gpu_frame", PackedInt64Array(), clk, false, 0)
				var stk: Dictionary = gpu_k.call("stats")
				var sb_n := int(stk.get("gpu_active_smooth_blks", 0))
				max_sm_blks = maxi(max_sm_blks, sb_n)
				var dk := _max_parity_diff(cpu_k, gpu_k, clk)
				if not bool(dk[0]):
					k_ok = false
				worst_k = maxf(worst_k, float(dk[2]))
				if sb_n >= (2 if both_smooth else 1) and f > 0:
					var gm_k := _parse_items_at(gpu_k.call("gpu_eval_items_at", clk, PackedInt64Array()))
					if gm_k.has(77000) and float((gm_k[77000] as Array)[1]) < 0.0:
						saw_handover_on_smooth = true
		# Verify settled steady frames upload 0 bytes (synth_slot / synth_slot2 cleanly released)
		var settle_dirty := 0
		for s_i in 4:
			var clk := 120.0 + float(s_i) * 0.25
			cpu_k.call("frame", PackedInt64Array(), clk)
			var r_st: Dictionary = gpu_k.call("gpu_frame", PackedInt64Array(), clk, false, 0)
			var dk := _max_parity_diff(cpu_k, gpu_k, clk)
			if not bool(dk[0]) or float(dk[2]) > 1e-4:
				k_ok = false
			if s_i >= 1:
				settle_dirty += ((r_st.get("items_pages", {}) as Dictionary).get("pages", []) as Array).size()
				settle_dirty += ((r_st.get("blocks_pages", {}) as Dictionary).get("pages", []) as Array).size()
		var want_blks := 2 if both_smooth else 1
		var tag := "15k2. synth_slot2 (both b0+b1 smoothed)" if both_smooth else "15k1. cross-line handover onto smoothed b1"
		_ok(k_ok and worst_k < 1e-4 and max_sm_blks >= want_blks and saw_handover_on_smooth and settle_dirty == 0,
			"%s: parity diff=%.6f, max_sm_blks=%d, saw_handover=%s, settle_dirty=%d" % [
				tag, worst_k, max_sm_blks, saw_handover_on_smooth, settle_dirty])

	# 15l. gpu_snap mv_on=true + gpu_mv_buf exact count/position check & mv_on=false cleanup under tables_mx_ hold
	var p_mv := _chain([7800], [4096], 8, END_SINK)
	var m_mv := _metas([7800], [4096], 0.0, 0.0)
	var pk_mv := _packed(512, 10, 78000)
	var it_mv := _items_at_places(pk_mv[0], pk_mv[1], [7800], [4096], 1, 1)
	var e_mv := _build_engine(p_mv, it_mv, 100, 64)
	var gpu_mv: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	gpu_mv.call("set_draw_snap", true)
	gpu_mv.call("set_gpu_snap", true)
	gpu_mv.call("set_gpu_smooth_exact", true)
	gpu_mv.call("set_gpu_mode", true)
	gpu_mv.call("attach", e_mv)
	gpu_mv.call("set_pieces", m_mv)
	gpu_mv.call("set_height", 0.1)
	gpu_mv.call("capture")
	e_mv.call("step_to", 106)
	gpu_mv.call("capture")
	gpu_mv.call("gpu_frame", PackedInt64Array(), 101.0, false, 0)
	gpu_mv.call("debug_hold_tables", 150)
	var tmv0 := Time.get_ticks_usec()
	var res_mv1: Dictionary = gpu_mv.call("gpu_frame", PackedInt64Array(), 102.5, true, 0)
	var mv_buf1: PackedFloat32Array = gpu_mv.call("gpu_mv_buf", 1)
	var ev_mv := _parse_items_at(gpu_mv.call("gpu_eval_items_at", 102.5, PackedInt64Array()))
	var res_mv2: Dictionary = gpu_mv.call("gpu_frame", PackedInt64Array(), 103.0, false, 0)
	var mv_elapsed_ms := float(Time.get_ticks_usec() - tmv0) / 1000.0
	gpu_mv.call("debug_hold_wait")
	var mv_n := 0
	var mv_cap := 0
	for mv_e in (res_mv1.get("mv_kinds", []) as Array):
		var arr := mv_e as Array
		if int(arr[0]) == 1:
			mv_n = int(arr[1])
			mv_cap = int(arr[2])
	var mv_xs: Array = []
	for i in mv_n:
		mv_xs.append(snappedf(mv_buf1[i * 16 + 3], 0.001))
	mv_xs.sort()
	var ev_xs: Array = []
	for uid_v in ev_mv:
		ev_xs.append(snappedf(float((ev_mv[uid_v] as Array)[2]), 0.001))
	ev_xs.sort()
	var mv_off_empty := (res_mv2.get("mv_kinds", []) as Array).is_empty()
	_ok(mv_elapsed_ms < 50.0 and not bool(res_mv1.get("skipped", true)) and mv_n == 10 and mv_cap == 256 and mv_buf1.size() == 256 * 16 and mv_xs == ev_xs and mv_off_empty,
		"15l. gpu_snap mv_on=true/false under tables_mx_ hold: %.1f ms, n=%d, cap=%d, pos_match=%s, off_empty=%s" % [
			mv_elapsed_ms, mv_n, mv_cap, mv_xs == ev_xs, mv_off_empty])


# --- (--belt-v2-gpu-layer-cap) the tables within a device's most texture array layers -------------------

## The pages' bytes in order (a full upload's), the pages' count and the first page's height.
func _pages_bytes(d: Dictionary) -> Array:
	var out := PackedByteArray()
	var list: Array = d["pages"]
	var h := 0
	for e: Array in list:
		var img := e[1] as Image
		h = img.get_height()
		out.append_array(img.get_data())
	return [out, list.size(), h]


func _test_layer_cap() -> void:
	if not ClassDB.instantiate("BeltLinesDrawNative").has_method("set_gpu_max_layers"):
		_ok(false, "11. BeltLinesDrawNative.set_gpu_max_layers missing (rebuild belt_sim)")
		return
	var n_items := 6000
	var total_len := n_items * GAP + 4096
	var p := _chain([900], [total_len], 8, END_SINK)
	var m := _metas([900], [total_len], 0.0, 0.0)
	var pk := _packed(512, n_items, 90000)
	var it := _items_at_places(pk[0], pk[1], [900], [total_len], 1, 1)
	var res: Array = []
	for cap in [0, 8]:
		var e := _build_engine(p, it, 100)
		var gpu: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
		gpu.call("set_gpu_mode", true)
		gpu.call("set_gpu_max_layers", cap)
		gpu.call("attach", e)
		gpu.call("set_pieces", m)
		gpu.call("set_height", 0.1)
		e.call("step_to", 101)
		gpu.call("capture")
		var r: Dictionary = gpu.call("gpu_frame", PackedInt64Array(), 100.5, false, 0)
		var items := _pages_bytes(r["items_pages"])
		var blocks := _pages_bytes(r["blocks_pages"])
		for i in 3:
			e.call("step_to", 102 + i)
			gpu.call("capture")
			gpu.call("gpu_frame", PackedInt64Array(), float(101 + i), false, 0)
		var drawn := _parse_items_at(gpu.call("gpu_eval_items_at", 103.0, PackedInt64Array()))
		var st: Dictionary = gpu.call("stats")
		res.append([items, blocks, drawn, st])
	var a: Array = res[0]
	var b: Array = res[1]
	_ok(int(a[0][1]) > 8, "11a. uncapped: the items' table needs more than 8 layers (%d)" % a[0][1])
	_ok(int(b[0][1]) <= 8 and int(b[1][1]) <= 8, "11b. capped at 8: items %d, blocks %d layers" % [b[0][1], b[1][1]])
	_ok(int(b[0][2]) > int(a[0][2]) and int(a[0][2]) == 2, "11c. capped pages are taller (%d rows vs %d)" % [b[0][2], a[0][2]])
	var ab: PackedByteArray = a[0][0]
	var bb: PackedByteArray = b[0][0]
	var n := mini(ab.size(), bb.size())
	var same := n > 0 and ab.slice(0, n) == bb.slice(0, n)
	for i in range(n, bb.size()):
		if bb[i] != 0:
			same = false
			break
	_ok(same, "11d. capped items' table holds the same slots byte for byte (%d vs %d bytes)" % [ab.size(), bb.size()])
	var ad: Dictionary = a[2]
	var bd: Dictionary = b[2]
	_ok(ad.size() > 0 and ad == bd, "11e. same items drawn capped and uncapped (%d, %d)" % [ad.size(), bd.size()])
	_ok(int((b[3] as Dictionary).get("gpu_relayouts", 0)) > 0, "11f. stats count the relayout")


# --- P0 #1/#2 Regressions: set_draw_square culling & relabel_resync across resync truncation ---------

func _test_busfix_regressions() -> void:
	# 1. set_draw_square / clear_draw_square culls lines in gpu_frame when lines_drawn is empty (snapshot path).
	var pieces_sq := PackedInt64Array()
	var metas_sq := PackedInt64Array()
	var items_sq := PackedInt64Array()
	for i in 2:
		var k: int = 9300 + i
		var oz: float = 0.0 if i == 0 else 100.0
		pieces_sq.append_array(_chain([k], [512], 8, END_DEAD))
		metas_sq.append_array(_metas([k], [512], 0.0, oz))
		items_sq.append_array(PackedInt64Array([k, 64, 93000 + i, 1 + i, 1]))
	var esq := _build_engine(pieces_sq, items_sq, 100)
	var gsq: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	gsq.call("set_draw_snap", true)
	gsq.call("set_gpu_mode", true)
	gsq.call("attach", esq)
	gsq.call("set_pieces", metas_sq)
	gsq.call("set_height", 0.1)
	esq.call("step_to", 101)
	gsq.call("capture")
	gsq.call("set_draw_square", 0.0, 0.0, 8.0)
	gsq.call("gpu_frame", PackedInt64Array(), 101.0, false, 0)
	var tp_sq := _truth_point_set(gsq.call("truth_points", PackedFloat32Array()))
	_ok((tp_sq.get(1, []) as Array).size() == 1 and not tp_sq.has(2),
		"busfix: set_draw_square draws in-square line (kind 1) and culls (100,100) line (kind 2): %s" % [tp_sq])
	gsq.call("clear_draw_square")
	gsq.call("gpu_frame", PackedInt64Array([0, 1]), 101.0, false, 0)
	var tp_clr := _truth_point_set(gsq.call("truth_points", PackedFloat32Array()))
	_ok((tp_clr.get(1, []) as Array).size() == 1 and (tp_clr.get(2, []) as Array).size() == 1,
		"busfix: clear_draw_square restores caller lines_drawn filtering: %s" % [tp_clr])

	# 2. relabel_resync defaults false; opt-in relabel_resync=on undoes rl_done_ entries after R on rewind.
	var d_def: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	_ok(not bool(d_def.call("get_relabel_resync")), "busfix: get_relabel_resync() defaults false")
	for rr_on in [true, false]:
		var p := _chain([9400], [512], 0, END_DEAD)
		var m := _metas([9400], [512], 0.0, 0.0)
		var it := PackedInt64Array([
			9400, 64, 94001, 1, 1,
			9400, 128, 94002, 1, 1,
			9400, 192, 94003, 1, 1,
			9400, 256, 94004, 1, 1,
		])
		var e := _build_engine(p, it, 100, 32)
		var d: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
		d.call("set_draw_snap", true)
		d.call("set_relabel_resync", rr_on)
		_ok(bool(d.call("get_relabel_resync")) == rr_on, "busfix: set_relabel_resync(%s) toggles" % rr_on)
		d.call("set_gpu_mode", true)
		d.call("attach", e)
		d.call("set_pieces", m)
		d.call("set_height", 0.1)
		d.call("capture")
		e.call("step_to", 102)
		e.call("relabel", 94001, 94004)
		e.call("step_to", 104)
		d.call("capture")
		# Trigger rewind & resync to tick 101 (< relabel tick 102), then replay forward through 104.
		e.call("put", 101, 9400, 320, 94005, 1, 1, 0)
		e.call("step_to", 104)
		d.call("capture")
		d.call("gpu_frame", PackedInt64Array(), 101.6, false, 0)
		var st: Dictionary = d.call("stats")
		var eval_items := _parse_items_at(d.call("gpu_eval_items_at", 101.6, PackedInt64Array()))
		if rr_on:
			_ok(int(st.get("relabel_undone", 0)) >= 1 and eval_items.size() == 5,
				"busfix: relabel_resync=on undoes relabel and draws all 5 items smoothly at 101.6 (undone=%s, n=%d)" % [
					st.get("relabel_undone"), eval_items.size()])
		else:
			_ok(int(st.get("relabel_undone", 0)) == 0,
				"busfix: relabel_resync=off leaves relabels un-rewound (undone=%s)" % [st.get("relabel_undone")])


# --- 16. --belt-v2-gpu-fastpath: drawn_changed delta, Step 7 mv cache, parity & ~40k bench --------

func _set_gpu_fastpath(g: RefCounted, on: bool) -> void:
	g.set_meta(&"gpu_fastpath", on)
	g.call("set_gpu_compact_tight", true)


func _compare_gpu_eval_exact(g_off: RefCounted, g_on: RefCounted, clk: float) -> Array:
	var mo := _parse_items_at(g_off.call("gpu_eval_items_at", clk, PackedInt64Array()))
	var mn := _parse_items_at(g_on.call("gpu_eval_items_at", clk, PackedInt64Array()))
	if mo.size() != mn.size():
		return [false, 9999.0, 9999.0, mn.size(), mo.size()]
	var max_p := 0.0
	var max_xz := 0.0
	for uid_v in mo:
		var uid := int(uid_v)
		if not mn.has(uid):
			return [false, 9999.0, 9999.0, mn.size(), mo.size()]
		var eo: Array = mo[uid]
		var en: Array = mn[uid]
		if int(eo[0]) != int(en[0]):
			return [false, 9999.0, 9999.0, mn.size(), mo.size()]
		var po := float(eo[1])
		var pn := float(en[1])
		if po >= 0.0 and pn >= 0.0:
			max_p = maxf(max_p, absf(po - pn))
		var dx := absf(float(eo[2]) - float(en[2]))
		var dy := absf(float(eo[3]) - float(en[3]))
		var dz := absf(float(eo[4]) - float(en[4]))
		max_xz = maxf(max_xz, maxf(dx, maxf(dy, dz)))
	return [true, max_p, max_xz, mn.size(), mo.size()]


func _compare_gpu_mv_exact(g_off: RefCounted, res_off: Dictionary, g_on: RefCounted, res_on: Dictionary, label: String) -> Array:
	var m_off: Array = res_off.get("mv_kinds", [])
	var m_on: Array = res_on.get("mv_kinds", [])
	var by_key_off := {}
	for e_v in m_off:
		var e: Array = e_v
		by_key_off[int(e[0])] = e
	var by_key_on := {}
	for e_v in m_on:
		var e: Array = e_v
		by_key_on[int(e[0])] = e
	if by_key_off.size() != by_key_on.size():
		return [false, "mv_kinds size off=%d on=%d @ %s" % [by_key_off.size(), by_key_on.size(), label]]
	for k_v in by_key_off:
		var k := int(k_v)
		if not by_key_on.has(k):
			return [false, "missing key %d @ %s" % [k, label]]
		var eo: Array = by_key_off[k]
		var en: Array = by_key_on[k]
		if int(eo[1]) != int(en[1]) or int(eo[2]) != int(en[2]) or int(eo[3]) != int(en[3]):
			return [false, "meta mismatch key=%d off=%s on=%s @ %s" % [k, str(eo), str(en), label]]
		if int(eo[1]) >= 0:
			var bo: AABB = eo[4]
			var bn: AABB = en[4]
			if not bo.is_equal_approx(bn):
				return [false, "mv_bounds mismatch key=%d off=%s on=%s @ %s" % [k, str(bo), str(bn), label]]
			var pbo: PackedFloat32Array = g_off.call("gpu_mv_buf", k)
			var pbn: PackedFloat32Array = g_on.call("gpu_mv_buf", k)
			if pbo.size() != pbn.size():
				return [false, "buf size mismatch key=%d off=%d on=%d @ %s" % [k, pbo.size(), pbn.size(), label]]
			var n_floats := int(eo[1]) * 16
			for fi in n_floats:
				if absf(pbo[fi] - pbn[fi]) > 1e-5:
					return [false, "buf float diff key=%d idx=%d off=%f on=%f @ %s" % [k, fi, pbo[fi], pbn[fi], label]]
	return [true, "ok"]


func _test_gpu_fastpath() -> void:
	_ok(Switches.on("--belt-v2-gpu-fastpath"), "16a. --belt-v2-gpu-fastpath switch defaults on")
	var d_chk := BeltLinesDraw.new()
	d_chk.mode = "gpu"
	get_root().add_child(d_chk)
	_ok(d_chk.native != null and bool(d_chk.native.get_meta(&"gpu_fastpath", false)),
		"16b. BeltLinesDraw propagates gpu_fastpath=true meta to native on init")
	d_chk.gpu_fastpath = false
	_ok(not bool(d_chk.native.get_meta(&"gpu_fastpath", true)),
		"16c. BeltLinesDraw gpu_fastpath setter updates native meta")
	d_chk.free()

	# 16d. Exact parity across drawn_changed view-panning + smooth correction + static->moving KF wake + stack=4 copies
	var pieces := PackedInt64Array()
	var metas := PackedInt64Array()
	var items := PackedInt64Array()
	var n_lanes := 24
	var key_base := 16000
	var uid := 160000
	var smooth_blocker_key := 0
	for li in n_lanes:
		var k1 := key_base + li * 2
		var k2 := key_base + li * 2 + 1
		var ks := [k1, k2]
		var ls := [2048, 2048]
		var is_dead := (li % 3) != 0
		var spd := 8 if (li % 2 == 0) else 16
		pieces.append_array(_chain(ks, ls, spd, END_DEAD if is_dead else END_SINK))
		metas.append_array(_metas(ks, ls, 0.0, float(li) * 2.0))
		var it_kind := 1 + (li % 3)
		var stk := 4 if (li % 4 == 0) else 1
		if li == 2:
			smooth_blocker_key = k1
		if li % 3 == 0:
			# Flowing line: starts behind mid-line so moves for many ticks
			var pk := _packed(512, 16, uid)
			items.append_array(_items_at_places(pk[0], pk[1], ks, ls, it_kind, stk))
			uid += 16
		elif li % 3 == 1:
			# Stationary dead-end packed items, plus wakeable tail gap: items sit at 0..960,
			# and for li == 1 / li == 7 an upstream item wakes later or meets the pack
			var pk2 := _packed(0, 12, uid)
			items.append_array(_items_at_places(pk2[0], pk2[1], ks, ls, it_kind, stk))
			uid += 12
		else:
			# Mixed: 6 stationary backed-up items at front + moving tail starting at 1200 (runs until t~115 then stops!)
			var pk_front := _packed(0, 6, uid)
			items.append_array(_items_at_places(pk_front[0], pk_front[1], ks, ls, it_kind, stk))
			uid += 6
			var pk_back := _packed(1024, 6, uid)
			items.append_array(_items_at_places(pk_back[0], pk_back[1], ks, ls, it_kind, stk))
			uid += 6

	var e := _build_engine(pieces, items, 100, 64)
	var pair_off := _make_snap_pair(e, metas)
	var g_off: RefCounted = pair_off[1]
	_set_gpu_fastpath(g_off, false)
	var g_on: RefCounted = (_make_snap_pair(e, metas))[1]
	_set_gpu_fastpath(g_on, true)
	for g_inst in [g_off, g_on]:
		g_inst.call("set_kind_full", 1, 2, 0.05, 0.07, true)
		g_inst.call("set_kind_full", 2, 1, 0.08, 0.09, true)
		g_inst.call("set_kind_full", 3, 1, 0.04, 0.06, false)
	g_off.call("capture")
	g_on.call("capture")
	e.call("step_to", 104)
	g_off.call("capture")
	g_on.call("capture")

	var parity_ok := true
	var parity_msg := "ok"
	var step_idx := 0
	for tk in range(101, 126):
		e.call("step_to", tk + 4)
		# Trigger smooth back-hold on line 2 at tick 110 + remove front blocker on stationary line 1 at tick 114 (static->moving wake!)
		if tk == 110:
			var bl := int(e.call("line_of", smooth_blocker_key))
			var la: PackedInt64Array = e.call("line_items", bl)
			if la.size() >= 6:
				var move_uid := int(la[4])
				e.call("take", tk, move_uid, smooth_blocker_key)
				e.call("put", tk, smooth_blocker_key, 256, move_uid, 3, 1)
		elif tk == 114:
			var w_key := key_base + 2
			var w_li := int(e.call("line_of", w_key))
			var wa: PackedInt64Array = e.call("line_items", w_li)
			if wa.size() >= 2:
				e.call("take", tk, int(wa[0]), w_key)
		g_off.call("capture")
		g_on.call("capture")
		for sub in 4:
			var clk := float(tk) + 0.25 * float(sub)
			# Pan view across z window to exercise drawn_changed (0->1 and 1->0) on nearly every step!
			var z_lo := -2.0 + float((step_idx * 3) % 18)
			var z_hi := z_lo + 22.0
			g_off.call("set_view", -25.0, z_lo, 5.0, z_hi)
			g_on.call("set_view", -25.0, z_lo, 5.0, z_hi)
			var use_mv := (step_idx % 7) != 6
			var roff: Dictionary = g_off.call("gpu_frame", PackedInt64Array(), clk, use_mv, 0)
			var ron: Dictionary = g_on.call("gpu_frame", PackedInt64Array(), clk, use_mv, 0)
			if bool(roff.get("skipped", true)) or bool(ron.get("skipped", true)):
				parity_ok = false
				parity_msg = "skipped frame at clk=%.2f" % clk
				break
			var pm := _compare_gpu_eval_exact(g_off, g_on, clk)
			if not bool(pm[0]) or float(pm[1]) > 1e-4 or float(pm[2]) > 1e-4:
				parity_ok = false
				parity_msg = "item diff clk=%.2f: %s" % [clk, str(pm)]
				break
			var goff_b: AABB = roff["bounds"]
			var gon_b: AABB = ron["bounds"]
			if not goff_b.is_equal_approx(gon_b) or int(roff["drawn_items"]) != int(ron["drawn_items"]):
				parity_ok = false
				parity_msg = "bounds/drawn_items diff clk=%.2f off=%s on=%s (%d vs %d)" % [
					clk, str(goff_b), str(gon_b), int(roff["drawn_items"]), int(ron["drawn_items"])]
				break
			if bool(roff.get("lines_img") != null) != bool(ron.get("lines_img") != null):
				parity_ok = false
				parity_msg = "lines_img presence diff clk=%.2f" % clk
				break
			if roff.get("lines_img") != null:
				var lo_bytes: PackedByteArray = (roff["lines_img"] as Image).get_data()
				var ln_bytes: PackedByteArray = (ron["lines_img"] as Image).get_data()
				if lo_bytes != ln_bytes:
					parity_ok = false
					parity_msg = "lines_img bytes diff clk=%.2f" % clk
					break
			var ko: Array = roff.get("kinds", [])
			var kn: Array = ron.get("kinds", [])
			if ko.size() != kn.size():
				parity_ok = false
				parity_msg = "kinds delta count diff clk=%.2f (%d vs %d)" % [clk, ko.size(), kn.size()]
				break
			var ko_map := {}
			for kv_v in ko:
				var kv: Array = kv_v
				ko_map[int(kv[0])] = kv
			for kv_v in kn:
				var kv: Array = kv_v
				var kk := int(kv[0])
				if not ko_map.has(kk):
					parity_ok = false
					parity_msg = "extra kind delta %d clk=%.2f" % [kk, clk]
					break
				var k_old: Array = ko_map[kk]
				if int(k_old[1]) != int(kv[1]) or int(k_old[2]) != int(kv[2]) or int(k_old[3]) != int(kv[3]) or not (k_old[4] as AABB).is_equal_approx(kv[4] as AABB):
					parity_ok = false
					parity_msg = "kind delta diff k=%d clk=%.2f off=%s on=%s" % [kk, clk, str(k_old), str(kv)]
					break
			if not parity_ok:
				break
			var mv_cmp := _compare_gpu_mv_exact(g_off, roff, g_on, ron, "clk=%.2f" % clk)
			if not bool(mv_cmp[0]):
				parity_ok = false
				parity_msg = str(mv_cmp[1])
				break
			step_idx += 1
		if not parity_ok:
			break
	_ok(parity_ok, "16d. gpu_fastpath bit-exact parity across drawn_changed pan, smooth, static->moving wake, and stack=4 (%s)" % parity_msg)

	# 16e. Headless ~40k-item GPU frame benchmark (off vs on): drawn_changed + mv_on stationary & mixed + combined
	var bp := PackedInt64Array()
	var bm := PackedInt64Array()
	var bi := PackedInt64Array()
	var b_lines := 360 # 11,520 records * mixed stack (1 or 4) -> ~40,320 rendered items
	var b_uid := 500000
	var b_recs := 0
	var b_items := 0
	for li in b_lines:
		var k1 := 20000 + li * 2
		var k2 := k1 + 1
		var ks := [k1, k2]
		var ls := [2048, 2048]
		# Kinds 1 & 2 are 100% stationary (~20k items); kinds 3 & 4 are mixed ~40% moving / ~60% stationary (~20k items)
		var it_kind := 1 + (li % 4)
		var moving_line := (it_kind >= 3) and ((li % 5) == 2 or (li % 5) == 3)
		bp.append_array(_chain(ks, ls, 16, END_SINK if moving_line else END_DEAD))
		bm.append_array(_metas(ks, ls, 0.0, float(li)))
		var stk := 1 if (li % 6) == 0 else 4
		var pk := _packed(512 if moving_line else 0, 32, b_uid)
		bi.append_array(_items_at_places(pk[0], pk[1], ks, ls, it_kind, stk))
		b_uid += 32
		b_recs += 32
		b_items += 32 * stk
	var be := _build_engine(bp, bi, 100, 32)
	var b_off: RefCounted = (_make_snap_pair(be, bm))[1]
	_set_gpu_fastpath(b_off, false)
	var b_on: RefCounted = (_make_snap_pair(be, bm))[1]
	_set_gpu_fastpath(b_on, true)
	for bg in [b_off, b_on]:
		bg.call("set_kind_full", 1, 1, 0.05, 0.07, true)
		bg.call("set_kind_full", 2, 1, 0.05, 0.07, true)
		bg.call("set_kind_full", 3, 1, 0.05, 0.07, true)
		bg.call("set_kind_full", 4, 1, 0.05, 0.07, true)
		bg.call("capture")
	be.call("step_to", 120)
	for bg in [b_off, b_on]:
		bg.call("capture")
		bg.call("set_view", -25.0, -5.0, 5.0, float(b_lines) + 5.0)
		bg.call("gpu_frame", PackedInt64Array(), 100.0, true, 0)

	# Scenario A: drawn_changed frames (mv_on=false), 16 pan steps
	var t_pan_off0 := Time.get_ticks_usec()
	for i in 16:
		var z0 := float((i % 2) * 3)
		b_off.call("set_view", -25.0, z0, 5.0, float(b_lines) + 5.0)
		b_off.call("gpu_frame", PackedInt64Array(), 101.0 + 0.25 * float(i), false, 0)
	var pan_off_ms := float(Time.get_ticks_usec() - t_pan_off0) / 1000.0 / 16.0

	var t_pan_on0 := Time.get_ticks_usec()
	for i in 16:
		var z0 := float((i % 2) * 3)
		b_on.call("set_view", -25.0, z0, 5.0, float(b_lines) + 5.0)
		b_on.call("gpu_frame", PackedInt64Array(), 101.0 + 0.25 * float(i), false, 0)
	var pan_on_ms := float(Time.get_ticks_usec() - t_pan_on0) / 1000.0 / 16.0

	# Scenario B: Step 7 mv_on=true frames over all ~40k items (stationary + moving), 24 frames
	b_off.call("set_view", -25.0, -5.0, 5.0, float(b_lines) + 5.0)
	b_on.call("set_view", -25.0, -5.0, 5.0, float(b_lines) + 5.0)
	b_off.call("gpu_frame", PackedInt64Array(), 105.0, true, 0)
	b_on.call("gpu_frame", PackedInt64Array(), 105.0, true, 0)

	var t_mv_off0 := Time.get_ticks_usec()
	for i in 24:
		b_off.call("gpu_frame", PackedInt64Array(), 106.0 + 0.25 * float(i), true, 0)
	var mv_off_ms := float(Time.get_ticks_usec() - t_mv_off0) / 1000.0 / 24.0

	var t_mv_on0 := Time.get_ticks_usec()
	for i in 24:
		b_on.call("gpu_frame", PackedInt64Array(), 106.0 + 0.25 * float(i), true, 0)
	var mv_on_ms := float(Time.get_ticks_usec() - t_mv_on0) / 1000.0 / 24.0

	# Scenario C: drawn_changed + mv_on=true combined, 16 pan steps
	var t_both_off0 := Time.get_ticks_usec()
	for i in 16:
		var z0 := float((i % 2) * 3)
		b_off.call("set_view", -25.0, z0, 5.0, float(b_lines) + 5.0)
		b_off.call("gpu_frame", PackedInt64Array(), 112.0 + 0.25 * float(i), true, 0)
	var both_off_ms := float(Time.get_ticks_usec() - t_both_off0) / 1000.0 / 16.0

	var t_both_on0 := Time.get_ticks_usec()
	for i in 16:
		var z0 := float((i % 2) * 3)
		b_on.call("set_view", -25.0, z0, 5.0, float(b_lines) + 5.0)
		b_on.call("gpu_frame", PackedInt64Array(), 112.0 + 0.25 * float(i), true, 0)
	var both_on_ms := float(Time.get_ticks_usec() - t_both_on0) / 1000.0 / 16.0

	# Check benchmark end parity too (full view)
	b_off.call("set_view", -25.0, -5.0, 5.0, float(b_lines) + 5.0)
	b_on.call("set_view", -25.0, -5.0, 5.0, float(b_lines) + 5.0)
	var res_end_off: Dictionary = b_off.call("gpu_frame", PackedInt64Array(), 116.5, true, 0)
	var res_end_on: Dictionary = b_on.call("gpu_frame", PackedInt64Array(), 116.5, true, 0)
	var bend_eval := _compare_gpu_eval_exact(b_off, b_on, 116.5)
	var bend_cmp := _compare_gpu_mv_exact(b_off, res_end_off, b_on, res_end_on, "bench-end")
	print("  [16e bench ~%d recs / %d items] drawn_changed(mv=off): off=%.3f ms/f vs on=%.3f ms/f (%.2fx) | mv_on: off=%.3f ms/f vs on=%.3f ms/f (%.2fx) | both: off=%.3f ms/f vs on=%.3f ms/f (%.2fx)" % [
		b_recs, b_items, pan_off_ms, pan_on_ms, pan_off_ms / maxf(pan_on_ms, 0.001),
		mv_off_ms, mv_on_ms, mv_off_ms / maxf(mv_on_ms, 0.001),
		both_off_ms, both_on_ms, both_off_ms / maxf(both_on_ms, 0.001)])
	_ok(bool(bend_eval[0]) and float(bend_eval[1]) <= 1e-4 and float(bend_eval[2]) <= 1e-4 and bool(bend_cmp[0]) and int(res_end_on.get("drawn_items", 0)) == b_items,
		"16e. 40k-item benchmark end parity OK (drawn=%d/%d, eval=%s, mv=%s)" % [
			int(res_end_on.get("drawn_items", 0)), b_items, str(bend_eval), str(bend_cmp[1])])

	# 16f. Dropping mv_max_band below a band and restoring it later must invalidate mv_states
	var mp := _chain([30001], [512], 16, END_DEAD)
	var mm := _metas([30001], [512], 0.0, 0.0)
	var mi := _items_at_places([0, 256], [300001, 300002], [30001], [512], 1, 1)
	var me := _build_engine(mp, mi, 100, 32)
	var m_off: RefCounted = (_make_snap_pair(me, mm))[1]
	_set_gpu_fastpath(m_off, false)
	var m_on: RefCounted = (_make_snap_pair(me, mm))[1]
	_set_gpu_fastpath(m_on, true)
	for mg in [m_off, m_on]:
		mg.call("set_kind_full", 1, 1, 0.05, 0.07, true)
		mg.call("set_view", -5.0, -5.0, 15.0, 5.0)
	me.call("step_to", 104)
	for mg in [m_off, m_on]:
		mg.call("capture")
		mg.call("gpu_frame", PackedInt64Array(), 101.0, true, 0)
		mg.call("gpu_frame", PackedInt64Array(), 102.0, true, -1)
	me.call("step_to", 120)
	for mg in [m_off, m_on]:
		mg.call("capture")
		mg.call("gpu_frame", PackedInt64Array(), 115.0, true, -1)
	var mv_r_off: Dictionary = m_off.call("gpu_frame", PackedInt64Array(), 116.0, true, 0)
	var mv_r_on: Dictionary = m_on.call("gpu_frame", PackedInt64Array(), 116.0, true, 0)
	var mv_cmp := _compare_gpu_mv_exact(m_off, mv_r_off, m_on, mv_r_on, "mv_max_band-restore")
	_ok(bool(mv_cmp[0]), "16f. mv_max_band drop and restore parity OK (%s)" % [str(mv_cmp[1])])


func _test_jump_hold_no_packed_hole() -> void:
	# Issue #3 regression (--belt-v2-jump-hold=on|off): when an OUT_SHIFT/OUT_WHOLE moves packed items
	# by > draw_jump (0.5 tiles = 128) on tick T+1 and spawns replacement items at T+1, drawing at T + 0.75
	# with jump_hold=true must hold the old items at their T positions (matching new items hidden until T+1),
	# leaving 0 holes; jump_hold=false reproduces the legacy early snap to T+1 at frac >= 0.5.
	var ks := [95001, 95002]
	var ls := [256, 256]
	var pieces := _chain(ks, ls, 0, END_DEAD)
	var metas := _metas(ks, ls, 0.0, 0.0)
	# 4 packed items at places 13, 77, 141, 205 on piece 95001
	var init_items := _items_at_places([13, 77, 141, 205], [950001, 950002, 950003, 950004], ks, ls, 1, 1)
	var e := _build_engine(pieces, init_items, 100, 32)
	e.call("set_relabel", false)
	var pair := _make_snap_pair(e, metas)
	var cpu: RefCounted = pair[0]
	var gpu: RefCounted = pair[1]
	_ok(bool(gpu.call("get_draw_jump_hold")), "17a. draw_jump_hold defaults true")
	gpu.call("set_view", -10.0, -5.0, 10.0, 5.0)
	cpu.call("set_view", -10.0, -5.0, 10.0, 5.0)
	e.call("step_to", 101)
	cpu.call("capture")
	gpu.call("capture")
	# At tick 102, rewrite piece 95002 then 95001: items 950002..950004 jump +192 (0.75 tiles > 0.5 draw_jump)
	# onto piece 95002 and 3 replacement items 950012..950014 are born at places 77, 141, 205 on tick 102.
	var snap_obs := PackedInt64Array([
		0, 95002, 102, 3,
		950002, 1, 13, 1,
		950003, 1, 77, 1,
		950004, 1, 141, 1,
		0, 95001, 102, 4,
		950001, 1, 13, 1,
		950012, 1, 77, 1,
		950013, 1, 141, 1,
		950014, 1, 205, 1,
	])
	e.call("observe", snap_obs, 104)
	cpu.call("capture")
	gpu.call("capture")
	# Evaluate at 101.75 (t0=101, frac=0.75 >= 0.5) with jump_hold=true:
	# all 4 items on piece 95001 (x in [-0.95, 0.05]) must still be present (0 holes), and CPU == GPU.
	gpu.call("set_draw_jump_hold", true)
	gpu.call("gpu_frame", PackedInt64Array(), 101.75, false, 0)
	_compare_items_at(cpu, gpu, 101.75, "17b-parity-on")
	var ev_on := _parse_items_at(gpu.call("gpu_eval_items_at", 101.75, PackedInt64Array()))
	var on_p0 := 0
	for v_v in ev_on.values():
		var v: Array = v_v
		var x: float = float(v[2])
		if x >= -0.95 and x <= 0.05:
			on_p0 += 1
	_ok(on_p0 == 4, "17b. jump_hold=true keeps all 4 packed items on piece 0 at t=101.75 (got %d)" % on_p0)
	# With jump_hold=false (legacy), the 3 shifted items snap early to piece 1 at frac=0.75 while the 3 new
	# items are hidden until t=102, leaving only 1 item on piece 0 (CPU == GPU).
	gpu.call("set_draw_jump_hold", false)
	gpu.call("gpu_frame", PackedInt64Array(), 101.75, false, 0)
	_compare_items_at(cpu, gpu, 101.75, "17c-parity-off")
	var ev_off := _parse_items_at(gpu.call("gpu_eval_items_at", 101.75, PackedInt64Array()))
	var off_p0 := 0
	for v_v in ev_off.values():
		var v: Array = v_v
		var x: float = float(v[2])
		if x >= -0.95 and x <= 0.05:
			off_p0 += 1
	_ok(off_p0 == 1, "17c. jump_hold=false reproduces legacy 3-item early snap at t=101.75 (got %d)" % off_p0)
	# Restore default
	gpu.call("set_draw_jump_hold", true)


## Exercise both replacing an unconsumed frame and draining it without cards.
## Dirty pages contain Ref<Image>s and must be released on both paths.
func _stage_and_drop_pages(consume: bool) -> void:
	var ks := [9801]
	var ls := [1024]
	var e := _build_engine(_chain(ks, ls, 8, END_DEAD),
			_items_at_places(PackedInt64Array([128]), PackedInt64Array([98001]), ks, ls, 1, 1), 100, 64)
	var pair := _make_snap_pair(e, _metas(ks, ls, 0.0, 1.0))
	var gpu: RefCounted = pair[1]
	_set_gpu_fastpath(gpu, true)
	gpu.call("set_kind_full", 1, 2, 0.05, 0.07, true)
	gpu.call("set_view", -8.0, -4.0, 8.0, 4.0)
	gpu.call("capture")
	e.call("step_to", 106)
	gpu.call("capture")
	_ok(gpu.call("gpu_stage_frame", PackedInt64Array(), 105.0, false, 0), "stage a dirty GPU page")
	var st: Dictionary = gpu.call("stats")
	_ok(st["gpu_items_pages_dirty"] > 0 and st["items_drawn"] > 0, "test requires uploaded pages %d, items %d" % [st["gpu_items_pages_dirty"], st["items_drawn"]])
	if consume:
		gpu.call("gpu_apply_staged", null, false, 0, 0.0, 0.0)
	else:
		gpu.call("gpu_stage_frame", PackedInt64Array(), 106.0, false, 0)



## A correction changes a middle plate's slot by 48 units, inside the usual
## backward hold. The full row has no room for the hold. The sparse one does.
func _test_packed_back_hold() -> void:
	for full in [true, false]:
		# A feeder reaches the sparse line at tick 109, adding a fourth
		# item without moving the first three. Both captures finish full.
		var keys := [7891, 7892]
		var lengths := [256, 256]
		var pieces := _chain(keys, lengths, 8, END_DEAD)
		pieces[2] = 64
		var seed := _items_at_places([80], [78901], keys, lengths)
		if not full:
			seed.append_array([7892, 64, 78904, 1, 1])
		var e := _build_engine(pieces, seed, 100)
		var pair := _make_snap_pair(e, _metas(keys, lengths, 0.0, 0.0))
		var cpu: RefCounted = pair[0]
		var gpu: RefCounted = pair[1]
		cpu.call("capture")
		gpu.call("capture")
		var all_lines := PackedInt64Array()
		cpu.call("frame", all_lines, 100.0)
		gpu.call("gpu_frame", all_lines, 100.0, false, 0)
		var places := [0, 64, 128, 192] if full else [0, 64, 128]
		var ids := [78902, 78903, 78901, 78904] if full else [78902, 78903, 78901]
		e.call("rebuild", 101, 7891, _items_at_places(places, ids, keys, lengths))
		e.call("step_to", 110)
		# An unrelated rewind clears line undo timestamps. The delayed
		# renderer must still recognize a stationary row from its history.
		_ok(bool(e.call("rewind", 2)), "rewind before the feeder crosses")
		e.call("step_to", 110)
		var end_items: PackedInt64Array = e.call("piece_items", 7891)
		_ok(end_items.size() == 16 and end_items[12] == 78904, "tail is present at capture")
		cpu.call("capture")
		gpu.call("capture")
		for clk in [105.0, 106.5, 110.0]:
			cpu.call("frame", all_lines, clk)
			gpu.call("gpu_frame", all_lines, clk, false, 0)
			var got := _parse_items_at(gpu.call("gpu_eval_items_at", clk, all_lines))
			var expected := 128.0 if full or clk >= 109.0 else 80.0
			_ok(got.has(78901) and absf(float(got[78901][1]) - expected) < 0.01,
					"back hold respects a full row (full=%s, t=%s): %s" % [full, clk, got])
			var left: Array = cpu.call("truth_points", PackedFloat32Array([-2.0, -2.0, 2.0, 2.0]))
			var right: Array = gpu.call("truth_points", PackedFloat32Array([-2.0, -2.0, 2.0, 2.0]))
			_ok(not left.is_empty() and left == right, "packed hold CPU and GPU agree")
	for sm_pk: String in ["strict", "off"]:
		var k_pk := [7893, 7894]
		var l_pk := [256, 256]
		var p_pk := _chain(k_pk, l_pk, 8, END_DEAD)
		p_pk[2] = 64
		var s_pk := _items_at_places([80], [78911], k_pk, l_pk)
		var e_pk := _build_engine(p_pk, s_pk, 100)
		var pair_pk := _make_snap_pair(e_pk, _metas(k_pk, l_pk, 0.0, 0.0), 0.1, sm_pk)
		var c_pk: RefCounted = pair_pk[0]
		var g_pk: RefCounted = pair_pk[1]
		var all_pk := PackedInt64Array()
		c_pk.call("capture")
		g_pk.call("capture")
		c_pk.call("frame", all_pk, 100.0)
		g_pk.call("gpu_frame", all_pk, 100.0, false, 0)
		e_pk.call("rebuild", 101, 7893, _items_at_places([0, 64, 128], [78912, 78913, 78911], k_pk, l_pk))
		e_pk.call("step_to", 110)
		c_pk.call("capture")
		g_pk.call("capture")
		c_pk.call("frame", all_pk, 105.0)
		g_pk.call("gpu_frame", all_pk, 105.0, false, 0)
		var got_pk := _parse_items_at(g_pk.call("gpu_eval_items_at", 105.0, all_pk))
		var st_pk: Dictionary = g_pk.call("stats")
		_ok(got_pk.has(78911) and absf(float(got_pk[78911][1]) - 128.0) < 0.01 and int(st_pk.get("back_held", 0)) == 0,
			"packed back hold (%s) rejects packed +48 overlap (held=%d got=%s)" % [sm_pk, int(st_pk.get("back_held", 0)), str(got_pk.get(78911, []))])
		_ok(c_pk.call("truth_points", PackedFloat32Array([-2.0, -2.0, 2.0, 2.0])) == g_pk.call("truth_points", PackedFloat32Array([-2.0, -2.0, 2.0, 2.0])),
			"packed hold (%s) CPU and GPU agree" % sm_pk)


func _test_staged_pages_released() -> void:
	for consume in [true, false]:
		_stage_and_drop_pages(consume)
		var before := int(Performance.get_monitor(Performance.OBJECT_COUNT))
		var mem := OS.get_static_memory_usage()
		for i in 12:
			_stage_and_drop_pages(consume)
		var retained := int(Performance.get_monitor(Performance.OBJECT_COUNT)) - before
		print("staged pages consume=%s retained=%d bytes=%d" % [consume, retained, OS.get_static_memory_usage() - mem])
		_ok(retained <= 2, "no accumulating staged page images (consume=%s, retained=%d)" % [consume, retained])


func _test_concurrent_gpu_stage_and_zoom_reband_safety() -> void:
	# Regression: WorkerThreadPool gpu_stage_frame() running concurrently with main-thread stats(),
	# gpu_mv_buf(), gpu_eval_items_at(), truth_points(), and rapid zoom-in set_lod_bands() rebanding.
	var pieces := PackedInt64Array()
	var metas := PackedInt64Array()
	var items := PackedInt64Array()
	var uid := 910000
	for li in 16:
		var ks := [40000 + li * 4, 40001 + li * 4, 40002 + li * 4, 40003 + li * 4]
		var ls := [1024, 1024, 1024, 1024]
		pieces.append_array(_chain(ks, ls, 8, END_DEAD))
		metas.append_array(_metas(ks, ls, 0.0, float(li) * 2.0))
		var pl := PackedInt64Array()
		var us := PackedInt64Array()
		for k in 32:
			pl.append(k * GAP)
			us.append(uid)
			uid += 1
		items.append_array(_items_at_places(pl, us, ks, ls, 1 + (li % 3), 1 + (li % 2)))
	var e := _build_engine(pieces, items, 100, 64)
	var pair := _make_snap_pair(e, metas)
	var gpu: RefCounted = pair[1]
	_set_gpu_fastpath(gpu, true)
	for kind_id in [1, 2, 3]:
		gpu.call("set_kind_full", kind_id, 2, 0.05, 0.07, true)
	gpu.call("set_view", -32.0, -4.0, 16.0, 40.0)
	e.call("step_to", 130)
	gpu.call("capture")
	gpu.call("gpu_stage_frame", PackedInt64Array(), 105.0, true, 1)

	var ok_all := true
	var rects := PackedFloat32Array([-32.0, -4.0, 16.0, 40.0])
	for step in 24:
		var drawn := 105.5 + float(step) * 0.5
		# Rapidly sweep LOD thresholds (simulating zoom-in rebanding across bands 0/1/2).
		var d1 := 4.0 + float(step % 6) * 6.0
		var d2 := d1 + 12.0
		gpu.call("set_lod_bands", true, Vector3(0.0, 0.0, float(step % 8) * 3.0), d1, d2, Vector2(0.5, 0.5))
		var task := WorkerThreadPool.add_task(func() -> void:
			gpu.call("gpu_stage_frame", PackedInt64Array(), drawn, true, 1),
			true, "belt_v2_gpu_concurrent_test")
		# Hammer main-thread readers while worker mutates gpu_items_/gpu_kinds_/mv_* tables.
		for _q in 4:
			var st: Dictionary = gpu.call("stats")
			if not st.has("gpu_items_pages") or int(st["gpu_items_pages"]) < 0:
				ok_all = false
			var _mv: PackedFloat32Array = gpu.call("gpu_mv_buf", 1)
			var _ev: PackedFloat64Array = gpu.call("gpu_eval_items_at", drawn, PackedInt64Array())
			var _tp: Array = gpu.call("truth_points", rects)
		WorkerThreadPool.wait_for_task_completion(task)
	var final_st: Dictionary = gpu.call("stats")
	_ok(ok_all and int(final_st.get("frames", 0)) >= 25,
		"18. concurrent gpu_stage_frame + zoom reband + stats/mv/eval/truth_points race-free (frames=%d)" % [
			int(final_st.get("frames", 0))])


func _test_mv_scoped_block_bump_and_parity() -> void:
	# Multi-kind mv_on=true test: bumping ONLY kind 1's block must only scan/re-eval kind 1's
	# affected slots while leaving unaffected kinds (2, 3) and unbumped static blocks untouched,
	# preserving exact parity with fastpath=false.
	var pieces := PackedInt64Array()
	var metas := PackedInt64Array()
	var items := PackedInt64Array()
	var uid := 920000
	var bump_key := 50003

	for k_idx in 3:
		var it_kind := k_idx + 1
		var z_base := float(k_idx) * 10.0
		# Static dead-end belt (32 stationary items on its own block)
		var dead_k := 50000 + k_idx * 10
		pieces.append_array(_chain([dead_k], [4096], 8, END_DEAD))
		metas.append_array(_metas([dead_k], [4096], 0.0, z_base))
		var pk_stat := _packed(0, 32, uid)
		items.append_array(_items_at_places(pk_stat[0], pk_stat[1], [dead_k], [4096], it_kind, 1))
		uid += 32

		# Steady flowing belt (4 moving items)
		var mv_k := 50001 + k_idx * 10
		pieces.append_array(_chain([mv_k], [4096], 8, END_SINK))
		metas.append_array(_metas([mv_k], [4096], 0.0, z_base + 2.0))
		var pk_mv := _packed(1024, 4, uid)
		items.append_array(_items_at_places(pk_mv[0], pk_mv[1], [mv_k], [4096], it_kind, 1))
		uid += 4

	# Separate bump-target line carrying ONLY kind 1 items (short dead-end block to smooth-bump)
	pieces.append_array(_chain([bump_key], [2048], 8, END_DEAD))
	metas.append_array(_metas([bump_key], [2048], 0.0, 40.0))
	var pk_bump := _packed(0, 4, uid)
	items.append_array(_items_at_places(pk_bump[0], pk_bump[1], [bump_key], [2048], 1, 1))

	var e := _build_engine(pieces, items, 100, 64)
	var g_off: RefCounted = (_make_snap_pair(e, metas))[1]
	_set_gpu_fastpath(g_off, false)
	var g_on: RefCounted = (_make_snap_pair(e, metas))[1]
	_set_gpu_fastpath(g_on, true)
	for g_inst in [g_off, g_on]:
		for k_id in [1, 2, 3]:
			g_inst.call("set_kind_full", k_id, 1, 0.05, 0.07, true)
		g_inst.call("set_view", -40.0, -4.0, 10.0, 50.0)
	e.call("step_to", 104)
	g_off.call("capture")
	g_on.call("capture")

	# Initial frame classifies all 3 kinds, then steady moving frame must do 0 kind scans.
	var r0_off: Dictionary = g_off.call("gpu_frame", PackedInt64Array(), 100.0, true, 2)
	var r0_on: Dictionary = g_on.call("gpu_frame", PackedInt64Array(), 100.0, true, 2)
	var cmp0 := _compare_gpu_mv_exact(g_off, r0_off, g_on, r0_on, "19.init")
	_ok(bool(cmp0[0]), "19a. multi-kind mv_on initial frame parity (%s)" % str(cmp0[1]))

	g_on.call("reset_stats")
	var r1_off: Dictionary = g_off.call("gpu_frame", PackedInt64Array(), 100.25, true, 2)
	var r1_on: Dictionary = g_on.call("gpu_frame", PackedInt64Array(), 100.25, true, 2)
	var st_steady: Dictionary = g_on.call("stats")
	var cmp1 := _compare_gpu_mv_exact(g_off, r1_off, g_on, r1_on, "19.steady")
	_ok(int(st_steady.get("gpu_mv_kind_scans", -1)) == 0 and int(st_steady.get("gpu_mv_slot_evals", -1)) == 0,
		"19b. steady mv_on frame skips static scans (kind_scans=%d, slot_evals=%d)" % [
			int(st_steady.get("gpu_mv_kind_scans", -1)), int(st_steady.get("gpu_mv_slot_evals", -1))])
	_ok(bool(cmp1[0]), "19c. steady mv_on frame exact parity (%s)" % str(cmp1[1]))

	# Bump ONLY bump_key (kind 1): take front blocker so bump_key block shifts/repacks while kinds 2 & 3 keep flowing.
	var bump_li := int(e.call("line_of", bump_key))
	var bump_items: PackedInt64Array = e.call("line_items", bump_li)
	if bump_items.size() >= 2:
		e.call("take", 102, int(bump_items[0]), bump_key)
	e.call("step_to", 106)
	g_off.call("capture")
	g_on.call("capture")

	g_on.call("reset_stats")
	var r2_off: Dictionary = g_off.call("gpu_frame", PackedInt64Array(), 102.0, true, 2)
	var r2_on: Dictionary = g_on.call("gpu_frame", PackedInt64Array(), 102.0, true, 2)
	var st_bump: Dictionary = g_on.call("stats")
	var kind_scans := int(st_bump.get("gpu_mv_kind_scans", -1))
	var slot_evals := int(st_bump.get("gpu_mv_slot_evals", -1))
	_ok(kind_scans == 1,
		"19d. single-block bump on kind 1 scans only kind 1, skipping kinds 2 & 3 (kind_scans=%d)" % kind_scans)
	_ok(slot_evals > 0 and slot_evals <= 12,
		"19e. single-block bump skips unbumped static blocks inside kind 1 (slot_evals=%d <= 12 of 40)" % slot_evals)
	var cmp2 := _compare_gpu_mv_exact(g_off, r2_off, g_on, r2_on, "19.post_bump")
	_ok(bool(cmp2[0]), "19f. post-bump mv_on exact parity (%s)" % str(cmp2[1]))

	# Subsequent sub-tick frame stays steady with 0 kind scans and exact incremental hash parity
	g_on.call("reset_stats")
	var r3_off: Dictionary = g_off.call("gpu_frame", PackedInt64Array(), 102.5, true, 2)
	var r3_on: Dictionary = g_on.call("gpu_frame", PackedInt64Array(), 102.5, true, 2)
	var st_post: Dictionary = g_on.call("stats")
	var cmp3 := _compare_gpu_mv_exact(g_off, r3_off, g_on, r3_on, "19.subtick")
	_ok(int(st_post.get("gpu_mv_kind_scans", -1)) == 0 and bool(cmp3[0]),
		"19g. post-bump steady frame 0 scans + parity (scans=%d, %s)" % [
			int(st_post.get("gpu_mv_kind_scans", -1)), str(cmp3[1])])


func _test_band_ready_frame0_and_budgeted_pending() -> void:
	# 20a. Frame 0 readiness: item past d2 falls back to already-ready Band 1 when Band 2 is loading,
	# instead of spawning invisible in Band 2 or dropping to Band 0.
	var p := _chain([51000], [25600], 8, END_DEAD)
	var m := _metas([51000], [25600], 0.0, 0.0)
	var items := PackedInt64Array([51000, 1024, 930001, 1, 1, 51000, 21760, 930002, 1, 1])  # x=-4 (B0), x=-85 (B2)
	var e := _build_engine(p, items, 100)
	var draw := BeltLinesDraw.new()
	draw.mode = "gpu"
	root.add_child(draw)
	draw.frame_nowait = false
	draw._cards.begin()
	draw._cards.prepare(1)
	draw._cards._turns[1] = true
	var b1_key := 1 + BAND_STEP
	var b2_key := 1 + 2 * BAND_STEP
	draw._cards._kind(b1_key)
	draw._cards._kind(b2_key)
	var mmi_b1: MultiMeshInstance3D = draw._cards._kinds.get(b1_key)
	var mmi_b2: MultiMeshInstance3D = draw._cards._kinds.get(b2_key)
	mmi_b2.visible = false
	draw._cards._loading[b2_key] = "iron-plate"
	draw.attach(e)
	draw.native.call("set_kind_full", 1, 1, 0.0, 0.07, true)
	draw.native.call("set_band_key_ready", 1, true)
	draw.native.call("set_band_key_ready", b1_key, true)
	draw.native.call("set_band_key_ready", b2_key, false)
	draw.set_pieces(m)
	draw.set_height(0.1)
	draw.set_env(false, Vector3(0.0, 0.1, 0.0), false, false, Vector3.ZERO, 0.0)
	draw.frame(PackedInt64Array(), 100.0, null)

	var tp0: Array = draw.native.call("truth_points", PackedFloat32Array())
	var got_b0 := false
	var got_b1 := false
	for ent_v in tp0:
		var ent: Array = ent_v
		if int(ent[0]) == 1 and (ent[1] as PackedInt32Array).size() == 2:
			got_b0 = true
		elif int(ent[0]) == b1_key and (ent[1] as PackedInt32Array).size() == 2:
			got_b1 = true
	_ok(got_b0 and got_b1 and mmi_b1.visible and not mmi_b2.visible,
		"20a1. Frame 0 falls back Band 2 -> ready Band 1 visibly when Band 2 is loading (tp=%s)" % str(tp0))

	draw._cards._loading.erase(b2_key)
	e.call("step_to", 101)
	draw.frame(PackedInt64Array(), 100.5, null)
	e.call("step_to", 102)
	draw.frame(PackedInt64Array(), 101.5, null)
	var tp_b2: Array = draw.native.call("truth_points", PackedFloat32Array())
	var moved_b2 := false
	for ent_v in tp_b2:
		var ent: Array = ent_v
		if int(ent[0]) == b2_key and (ent[1] as PackedInt32Array).size() == 2:
			moved_b2 = true
	_ok(moved_b2 and mmi_b2.visible,
		"20a2. once Band 2 finishes loading, item promotes from Band 1 to Band 2 visibly (tp=%s)" % str(tp_b2))
	draw.queue_free()

	# 20b. Frame 0 deferred item within [d1, d1 + hyst] must not get trapped in Band 0 by band_hyst
	var saved_blend := ItemCards.lod_blend
	ItemCards.lod_blend = 0.0
	var p_h := _chain([51100], [16384], 8, END_DEAD)
	var m_h := _metas([51100], [16384], 0.0, 0.0)
	# Character d1 is ~28t and band_hyst is 4.0 -> d1 + 1.5 lies strictly inside [d1, d1 + hyst] with jit=0
	var th_char := ItemCards.character_thresholds()
	var place_hyst := int((th_char.x + 1.5) * 256.0)
	var it_h := PackedInt64Array([51100, place_hyst, 930101, 2, 1])
	var e_h := _build_engine(p_h, it_h, 100)
	var draw_h := BeltLinesDraw.new()
	draw_h.mode = "gpu"
	root.add_child(draw_h)
	draw_h.frame_nowait = false
	draw_h._cards.begin()
	draw_h._cards.prepare(2)
	draw_h._cards._turns[2] = true
	var b1_k2 := 2 + BAND_STEP
	draw_h._cards._kind(b1_k2)
	var mmi_h1: MultiMeshInstance3D = draw_h._cards._kinds.get(b1_k2)
	mmi_h1.visible = false
	draw_h._cards._loading[b1_k2] = "copper-plate"
	draw_h.attach(e_h)
	draw_h.native.call("set_kind_full", 2, 1, 0.0, 0.07, true)
	draw_h.native.call("set_band_key_ready", 2, true)
	draw_h.native.call("set_band_key_ready", b1_k2, false)
	draw_h.set_pieces(m_h)
	draw_h.set_height(0.1)
	draw_h.set_env(false, Vector3(0.0, 0.1, 0.0), true, false, Vector3.ZERO, 0.0)
	draw_h.frame(PackedInt64Array(), 100.0, null)
	var tp_h0: Array = draw_h.native.call("truth_points", PackedFloat32Array())
	_ok(not tp_h0.is_empty() and int((tp_h0[0] as Array)[0]) == 2,
		"20b1. Frame 0 Band 1 item in hysteresis zone parks in visible Band 0 while loading (tp=%s)" % str(tp_h0))

	draw_h._cards._loading.erase(b1_k2)
	e_h.call("step_to", 101)
	draw_h.frame(PackedInt64Array(), 100.5, null)
	e_h.call("step_to", 102)
	draw_h.frame(PackedInt64Array(), 101.5, null)
	var tp_h1: Array = draw_h.native.call("truth_points", PackedFloat32Array())
	_ok(not tp_h1.is_empty() and int((tp_h1[0] as Array)[0]) == b1_k2 and mmi_h1.visible,
		"20b2. deferred item in [d1, d1+hyst] escapes Band 0 to Band 1 once ready (tp=%s)" % str(tp_h1))
	draw_h.queue_free()
	ItemCards.lod_blend = saved_blend

	# 20c. Budgeted pending band key preparation (<= 2 new band keys kicked per frame, 0 items invisible)
	var p_b := _chain([51200], [20480], 8, END_DEAD)
	var m_b := _metas([51200], [20480], 0.0, 0.0)
	var it_b := PackedInt64Array()
	for idx in 6:
		it_b.append_array([51200, 12800 + idx * 256, 930200 + idx, 10 + idx, 1])
	var e_b := _build_engine(p_b, it_b, 100)
	var draw_b := BeltLinesDraw.new()
	draw_b.mode = "gpu"
	root.add_child(draw_b)
	draw_b.frame_nowait = false
	draw_b._cards.begin()
	for idx in 6:
		draw_b._cards.prepare(10 + idx)
		draw_b._cards._turns[10 + idx] = true
	draw_b.attach(e_b)
	for idx in 6:
		draw_b.native.call("set_kind_full", 10 + idx, 1, 0.0, 0.07, true)
	draw_b.set_pieces(m_b)
	draw_b.set_height(0.1)
	draw_b.set_env(false, Vector3(0.0, 0.1, 0.0), false, false, Vector3.ZERO, 0.0)

	# Frame 0 defers all 6 Band-1 keys to Band 0 and kicks at most 2 new prepare_band_key() calls
	draw_b.frame(PackedInt64Array(), 100.0, null)
	var kicked_f0 := 0
	for idx in 6:
		if draw_b._cards._kinds.has((10 + idx) + BAND_STEP):
			kicked_f0 += 1
	var tp_bf0: Array = draw_b.native.call("truth_points", PackedFloat32Array())
	var vis_f0 := 0
	for ent_v in tp_bf0:
		vis_f0 += ((ent_v as Array)[1] as PackedInt32Array).size() / 2
	_ok(kicked_f0 <= 2 and vis_f0 == 6,
		"20c1. gpu_apply_staged budgets Frame 0 band prep (kicked=%d <= 2) with all %d items drawn in Band 0" % [kicked_f0, vis_f0])

	# Step 5 frames: budgeted queue drains cleanly and all 6 kinds promote to Band 1
	for s_i in 5:
		e_b.call("step_to", 101 + s_i)
		draw_b.frame(PackedInt64Array(), float(100 + s_i) + 0.5, null)
	var moved_b1_cnt := 0
	var tp_bf_end: Array = draw_b.native.call("truth_points", PackedFloat32Array())
	for ent_v in tp_bf_end:
		var ent: Array = ent_v
		if int(ent[0]) >= BAND_STEP:
			moved_b1_cnt += (ent[1] as PackedInt32Array).size() / 2
	_ok(moved_b1_cnt == 6,
		"20c2. budgeted pending band keys drain cleanly over frames (migrated=%d/6)" % moved_b1_cnt)
	draw_b.queue_free()


func _test_gpu_headroom_and_clear_readiness() -> void:
	# 21a. gpu_apply_start_headroom(): max_layers >= 512 pre-allocates initial layer headroom,
	# trailing unused pages share zero images cleanly, and gpu_reset() preserves headroom.
	var p := _chain([51300], [4096], 8, END_DEAD)
	var m := _metas([51300], [4096], 0.0, 0.0)
	var it := PackedInt64Array([51300, 1024, 931001, 1, 1])
	var e := _build_engine(p, it, 100)
	var g_ref: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	g_ref.call("set_gpu_mode", true)
	g_ref.call("attach", e)
	g_ref.call("set_pieces", m)
	g_ref.call("set_height", 0.1)
	e.call("step_to", 101)
	g_ref.call("capture")
	g_ref.call("gpu_frame", PackedInt64Array(), 100.0, false, 0)
	var ev_ref := _parse_items_at(g_ref.call("gpu_eval_items_at", 100.0, PackedInt64Array()))

	var g1024: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	g1024.call("set_gpu_mode", true)
	g1024.call("set_gpu_max_layers", 1024)
	g1024.call("attach", e)
	g1024.call("set_pieces", m)
	g1024.call("set_height", 0.1)
	g1024.call("capture")
	var r1024: Dictionary = g1024.call("gpu_frame", PackedInt64Array(), 100.0, false, 0)
	var st1024: Dictionary = g1024.call("stats")
	var ip1024: Array = ((r1024.get("items_pages", {}) as Dictionary).get("pages", []) as Array)
	var ev1024 := _parse_items_at(g1024.call("gpu_eval_items_at", 100.0, PackedInt64Array()))
	_ok(int(st1024.get("gpu_items_pages", -1)) == 1024 and int(st1024.get("gpu_blocks_pages", -1)) == 256
		and ip1024.size() == 1024 and ev1024 == ev_ref,
		"21a1. max_layers=1024 pre-allocates 1024/256 headroom with zero-padded pages & eval parity (items=%s, blocks=%s, pages=%d)" % [
			st1024.get("gpu_items_pages", -1), st1024.get("gpu_blocks_pages", -1), ip1024.size()])

	g1024.call("set_gpu_mode", false)
	g1024.call("set_gpu_mode", true)
	g1024.call("attach", e)
	g1024.call("set_pieces", m)
	g1024.call("set_height", 0.1)
	g1024.call("capture")
	g1024.call("gpu_frame", PackedInt64Array(), 100.0, false, 0)
	var st_rst: Dictionary = g1024.call("stats")
	_ok(int(st_rst.get("gpu_items_pages", -1)) == 1024 and int(st_rst.get("gpu_blocks_pages", -1)) == 256,
		"21a2. gpu_reset preserves 1024/256 layer headroom (items=%s, blocks=%s)" % [
			st_rst.get("gpu_items_pages", -1), st_rst.get("gpu_blocks_pages", -1)])

	var g512: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	g512.call("set_gpu_mode", true)
	g512.call("set_gpu_max_layers", 512)
	g512.call("attach", e)
	g512.call("set_pieces", m)
	g512.call("set_height", 0.1)
	g512.call("capture")
	g512.call("gpu_frame", PackedInt64Array(), 100.0, false, 0)
	var st512: Dictionary = g512.call("stats")
	var g256: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	g256.call("set_gpu_mode", true)
	g256.call("set_gpu_max_layers", 256)
	g256.call("attach", e)
	g256.call("set_pieces", m)
	g256.call("set_height", 0.1)
	g256.call("capture")
	g256.call("gpu_frame", PackedInt64Array(), 100.0, false, 0)
	var st256: Dictionary = g256.call("stats")
	_ok(int(st512.get("gpu_items_pages", -1)) == 512 and int(st512.get("gpu_blocks_pages", -1)) == 256
		and int(st256.get("gpu_items_pages", -1)) > 0 and int(st256.get("gpu_items_pages", -1)) < 256
		and int(st256.get("gpu_blocks_pages", -1)) > 0 and int(st256.get("gpu_blocks_pages", -1)) < 256,
		"21a3. max_layers=512 -> 512/256 headroom while <512 keeps compact pages (512=%s/%s, 256=%s/%s)" % [
			st512.get("gpu_items_pages", -1), st512.get("gpu_blocks_pages", -1),
			st256.get("gpu_items_pages", -1), st256.get("gpu_blocks_pages", -1)])

	# 21b. BeltLinesV2Gpu clear() / on_attach() re-arms set_band_readiness_active on Frame 0 before _kind_info.
	var p_r := _chain([51400], [20480], 8, END_DEAD)
	var m_r := _metas([51400], [20480], 0.0, 0.0)
	var it_r := PackedInt64Array([51400, 15360, 931101, 3, 1])  # x=-60 (Band 1)
	var e_r := _build_engine(p_r, it_r, 100)
	var draw_r := BeltLinesDraw.new()
	draw_r.mode = "gpu"
	root.add_child(draw_r)
	draw_r.frame_nowait = false
	draw_r.clear()
	draw_r._cards.begin()
	draw_r._cards.prepare(3)
	draw_r._cards._turns[3] = true
	var b1_k3 := 3 + BAND_STEP
	draw_r._cards._kind(b1_k3)
	var mmi_r1: MultiMeshInstance3D = draw_r._cards._kinds.get(b1_k3)
	mmi_r1.visible = false
	draw_r._cards._loading[b1_k3] = "steel-plate"
	draw_r.attach(e_r)
	draw_r.native.call("set_kind_full", 3, 1, 0.0, 0.07, true)
	draw_r.native.call("set_band_key_ready", 3, true)
	draw_r.native.call("set_band_key_ready", b1_k3, false)
	draw_r.set_pieces(m_r)
	draw_r.set_height(0.1)
	draw_r.set_env(false, Vector3(0.0, 0.1, 0.0), false, false, Vector3.ZERO, 0.0)
	draw_r.frame(PackedInt64Array(), 100.0, null)
	var tp_r: Array = draw_r.native.call("truth_points", PackedFloat32Array())
	_ok(not tp_r.is_empty() and int((tp_r[0] as Array)[0]) == 3,
		"21b. after clear() + attach(), Frame 0 readiness guard protects undressed Band 1 into Band 0 (tp=%s)" % str(tp_r))
	draw_r.queue_free()



# Capture runs ahead of the clock at a splitter. The four shader entries
# must slide over every interval, including frames when the item is absent.
func _test_delayed_intervals(start_full: bool) -> void:
	var keys := [9721]
	var lengths := [256]
	var initial := _items_at_places([128], [97201], keys, lengths) if start_full else PackedInt64Array()
	var e := _build_engine(_chain(keys, lengths, 8, END_DEAD), initial, 100, 32)
	var pair := _make_snap_pair(e, _metas(keys, lengths, 0.0, 0.0))
	var cpu: RefCounted = pair[0]
	var gpu: RefCounted = pair[1]
	var lines := PackedInt64Array()
	cpu.call("capture")
	gpu.call("capture")
	cpu.call("frame", lines, 100.0)
	gpu.call("gpu_frame", lines, 100.0, false, 0)
	for t in range(101, 111):
		if (t % 2 == 1) != start_full:
			e.call("put", t, 9721, 128, 97201, 7, 1)
		else:
			e.call("take", t, 97201, 9721)
		e.call("step_to", t)
		cpu.call("capture")
		gpu.call("capture")
		if start_full and t == 102:
			cpu.call("frame", lines, 102.0)
			gpu.call("gpu_frame", lines, 102.0, false, 0)
	for t in range(103 if start_full else 101, 111):
		cpu.call("frame", lines, float(t))
		gpu.call("gpu_frame", lines, float(t), false, 0)
		var got := _parse_items_at(gpu.call("gpu_eval_items_at", float(t), lines))
		_ok(got.has(97201) == ((t % 2 == 1) != start_full), "delayed GPU interval at %s: %s" % [t, got])
		_compare_items_at(cpu, gpu, float(t), "delayed interval %s" % t)


# A forward correction can put a plate behind its new neighbour while easing.
func _test_packed_ease() -> void:
	for full in [true, false]:
		var keys := [9722]
		var lengths := [256]
		var e := _build_engine(_chain(keys, lengths, 8, END_DEAD),
				_items_at_places([240], [97221], keys, lengths), 100)
		var pair := _make_snap_pair(e, _metas(keys, lengths, 0.0, 0.0))
		var cpu: RefCounted = pair[0]
		var gpu: RefCounted = pair[1]
		var lines := PackedInt64Array()
		cpu.call("capture")
		gpu.call("capture")
		cpu.call("frame", lines, 100.0)
		gpu.call("gpu_frame", lines, 100.0, false, 0)
		var places := [0, 64, 128, 192] if full else [0, 64]
		var ids := [97220, 97221, 97222, 97223] if full else [97220, 97221]
		e.call("rebuild", 101, 9722, _items_at_places(places, ids, keys, lengths))
		e.call("step_to", 110)
		cpu.call("capture")
		gpu.call("capture")
		cpu.call("frame", lines, 105.0)
		gpu.call("gpu_frame", lines, 105.0, false, 0)
		var got := _parse_items_at(gpu.call("gpu_eval_items_at", 105.0, lines))
		var expected := 64.0 if full else 160.0
		_ok(got.has(97221) and absf(float(got[97221][1]) - expected) < 0.01,
				"packed ease full=%s: %s" % [full, got])
		_ok(cpu.call("truth_points", PackedFloat32Array()) == gpu.call("truth_points", PackedFloat32Array()),
				"packed ease CPU and GPU agree")
	for sm_pe: String in ["strict", "off"]:
		var keys_pe := [9723]
		var lengths_pe := [256]
		var e_pe := _build_engine(_chain(keys_pe, lengths_pe, 8, END_DEAD),
				_items_at_places([240], [97231], keys_pe, lengths_pe), 100)
		var pair_pe := _make_snap_pair(e_pe, _metas(keys_pe, lengths_pe, 0.0, 0.0), 0.1, sm_pe)
		var cpu_pe: RefCounted = pair_pe[0]
		var gpu_pe: RefCounted = pair_pe[1]
		var lines_pe := PackedInt64Array()
		cpu_pe.call("capture")
		gpu_pe.call("capture")
		cpu_pe.call("frame", lines_pe, 100.0)
		gpu_pe.call("gpu_frame", lines_pe, 100.0, false, 0)
		e_pe.call("rebuild", 101, 9723, _items_at_places([0, 64], [97230, 97231], keys_pe, lengths_pe))
		e_pe.call("step_to", 110)
		cpu_pe.call("capture")
		gpu_pe.call("capture")
		cpu_pe.call("frame", lines_pe, 105.0)
		gpu_pe.call("gpu_frame", lines_pe, 105.0, false, 0)
		var got_pe := _parse_items_at(gpu_pe.call("gpu_eval_items_at", 105.0, lines_pe))
		_ok(got_pe.has(97231) and absf(float(got_pe[97231][1]) - 64.0) < 0.01,
			"packed ease (%s) snaps >32 jump without surging (got=%s)" % [sm_pe, str(got_pe.get(97231, []))])
		_ok(cpu_pe.call("truth_points", PackedFloat32Array()) == gpu_pe.call("truth_points", PackedFloat32Array()),
			"packed ease (%s) CPU and GPU agree" % sm_pe)


# --- Swarm GPU Rendering Correctness Regressions --------------------------------------------------------

func _assert_audit_clean(audit: Dictionary, label: String, allow_refused: bool = false) -> void:
	var keys := ["items_slot_mismatch", "blocks_slot_mismatch",
		"lines_mismatch", "geo_mismatch", "missing_in_upload", "extra_in_upload",
		"kind_mismatch", "hidden_by_mmi"]
	if not allow_refused:
		keys.append("upload_refused_layers")
	var bad := []
	for k in keys:
		var v: int = int(audit.get(k, -1))
		if v != 0:
			bad.append("%s=%d" % [k, v])
	var perr: float = float(audit.get("pos_err_max", 99.0))
	if perr > 1e-3:
		bad.append("pos_err_max=%.5f" % perr)
	_ok(bad.is_empty(), "%s: GPU audit clean (%s)" % [label, ", ".join(bad) if not bad.is_empty() else "ok"])


func _setup_cards_kind(draw: Node, base_id: int, variants: int = 1, turns: bool = true) -> void:
	draw._cards.prepare(base_id)
	draw._cards._turns[base_id] = turns
	draw.native.call("set_kind_full", base_id, variants, 0.0, 0.07, turns)
	for band in [0, 1, 2]:
		for v in variants:
			var k: int = base_id + int(v) * VARIANT_STEP + int(band) * BAND_STEP
			draw._cards._kind(k)
			draw._cards._loading.erase(k)
			draw.native.call("set_band_key_ready", k, true)


func _test_swarm_lifecycle_and_recycled_pool_top() -> void:
	# Lifecycle 2 -> 270 lines + clear() + re-attach + recycled slots:
	# ensures gpu_blocks_.top & Records::ensure_top/take_pages never zero-out populated block pages.
	var draw := BeltLinesDraw.new()
	draw.mode = "gpu"
	draw.frame_nowait = false
	root.add_child(draw)
	draw.native.call("set_gpu_audit_mode", "strict")
	draw._cards.begin()
	_setup_cards_kind(draw, 1, 1, false)

	# Stage A: 2 lines
	var k2 := [61000, 61001]
	var l2 := [512, 512]
	var p2 := PackedInt64Array()
	p2.append_array(_chain([k2[0]], [l2[0]], 8, END_DEAD))
	p2.append_array(_chain([k2[1]], [l2[1]], 8, END_DEAD))
	var m2 := PackedInt64Array()
	m2.append_array(_metas([k2[0]], [l2[0]], 0.0, 0.0))
	m2.append_array(_metas([k2[1]], [l2[1]], 0.0, 1.0))
	var it2 := PackedInt64Array([k2[0], 128, 6100001, 1, 1, k2[1], 128, 6100002, 1, 1])
	var e2 := _build_engine(p2, it2, 100)
	draw.attach(e2)
	draw.set_pieces(m2)
	draw.set_height(0.1)
	draw.frame(PackedInt64Array(), 100.0, null)
	var a2: Dictionary = draw.native.call("gpu_audit_uploaded", 100.0)
	_assert_audit_clean(a2, "swarm-lifecycle-2lines")

	# Stage B: grow to 270 lines (> 260 lines, spanning multiple GPU block pages)
	var n_big := 270
	var p_big := PackedInt64Array()
	var m_big := PackedInt64Array()
	var it_big := PackedInt64Array()
	for i in n_big:
		var kid := 62000 + i
		p_big.append_array(_chain([kid], [512], 8, END_DEAD))
		m_big.append_array(_metas([kid], [512], 0.0, float(i)))
		it_big.append_array([kid, 128 + (i % 4) * 32, 6200000 + i, 1, 1])
	var e_big := _build_engine(p_big, it_big, 100)
	draw.attach(e_big)
	draw.set_pieces(m_big)
	draw.frame(PackedInt64Array(), 100.0, null)
	e_big.call("step_to", 102)
	draw.native.call("capture")
	draw.frame(PackedInt64Array(), 101.0, null)
	var got_big := _parse_items_at(draw.native.call("gpu_eval_items_at", 101.0, PackedInt64Array()))
	var a_big: Dictionary = draw.native.call("gpu_audit_uploaded", 101.0)
	_ok(got_big.size() == n_big, "swarm-lifecycle-270lines: all %d items decoded (got %d)" % [n_big, got_big.size()])
	_assert_audit_clean(a_big, "swarm-lifecycle-270lines")

	# Stage C: explicit clear() then attach smaller recycled scene (resets last_skipped & cleanly recycles slots)
	draw.clear()
	_ok(not draw._v2_gpu.last_skipped, "swarm-lifecycle-clear: clear() resets last_skipped=false")
	var e_rec := _build_engine(_chain([63000], [1024], 8, END_DEAD),
		PackedInt64Array([63000, 256, 6300001, 1, 1, 63000, 384, 6300002, 1, 1]), 200)
	draw.attach(e_rec)
	draw.set_pieces(_metas([63000], [1024], 0.0, 0.0))
	draw.frame(PackedInt64Array(), 200.0, null)
	var got_rec := _parse_items_at(draw.native.call("gpu_eval_items_at", 200.0, PackedInt64Array()))
	var a_rec: Dictionary = draw.native.call("gpu_audit_uploaded", 200.0)
	_ok(got_rec.size() == 2 and not got_rec.has(6200000),
		"swarm-lifecycle-recycled: new items drawn cleanly and stale 270-line items gone (got=%d)" % got_rec.size())
	_assert_audit_clean(a_rec, "swarm-lifecycle-recycled")
	draw.clear()
	draw.queue_free()


func _test_swarm_staged_requeue_and_upload_refused() -> void:
	# G1/G2/G3: overwriting an unapplied staged frame or popping when cards_obj==null must requeue dirty
	# pages losslessly so the next apply recovers cleanly with 0 missing items/audit mismatches.
	var draw := BeltLinesDraw.new()
	draw.mode = "gpu"
	draw.frame_nowait = false
	draw.set_pipe_depth(0)
	root.add_child(draw)
	draw.native.call("set_gpu_audit_mode", "strict")
	draw._cards.begin()
	_setup_cards_kind(draw, 1, 1, false)
	var e := _build_engine(_chain([64000], [2048], 8, END_DEAD),
		_items_at_places([64, 128, 192, 256], [640001, 640002, 640003, 640004], [64000], [2048], 1, 1), 100)
	draw.attach(e)
	draw.set_pieces(_metas([64000], [2048], 0.0, 0.0))
	draw.set_height(0.1)

	# 1) Capture snapshot, stage tick 100 cleanly (all=true, tex=null), overwrite with delta tick 101 (all=false);
	# apply refuses incomplete delta (G2), marks all_dirty into gpu_requeue_, then next frame recovers cleanly (G1+G2)!
	draw.native.call("capture")
	var st1: bool = bool(draw.native.call("gpu_stage_frame", PackedInt64Array(), 100.0, false, 0))
	e.call("step_to", 102)
	draw.native.call("capture")
	var st2: bool = bool(draw.native.call("gpu_stage_frame", PackedInt64Array(), 101.0, false, 0))
	var stats_ow: Dictionary = draw.native.call("stats")
	var req_after_ow: int = int(stats_ow.get("gpu_requeues", 0))
	var ap_refused: Dictionary = draw.native.call("gpu_apply_staged", draw._cards, false, 0, -1.0, 1.0)
	var st2_rec: bool = bool(draw.native.call("gpu_stage_frame", PackedInt64Array(), 101.0, false, 0))
	var ap_after_ow: Dictionary = draw.native.call("gpu_apply_staged", draw._cards, false, 0, -1.0, 1.0)
	var a_ow: Dictionary = draw.native.call("gpu_audit_uploaded", 101.0)
	_ok(st1 and st2 and req_after_ow >= 1 and bool(ap_refused.get("upload_refused", false)) and st2_rec and bool(ap_after_ow.get("ok", false)) and int(a_ow.get("upload_refused_layers", 0)) == 1,
		"swarm-requeue-overwrite: dropped staged frame requeued (%d), refused partial delta, and recovered" % req_after_ow)
	_assert_audit_clean(a_ow, "swarm-requeue-overwrite", true)

	# 2) Spawn a brand-new item on tick 102, stage it, pop gpu_apply_staged with null cards_obj -> requeues dirty page,
	# then stage & apply with valid cards_obj -> full recovery!
	e.call("put", 102, 64000, 512, 640005, 1, 1)
	e.call("step_to", 103)
	draw.native.call("capture")
	var st3: bool = bool(draw.native.call("gpu_stage_frame", PackedInt64Array(), 102.0, false, 0))
	var ap_null: Dictionary = draw.native.call("gpu_apply_staged", null, false, 0, -1.0, 1.0)
	var stats_null: Dictionary = draw.native.call("stats")
	var req_after_null: int = int(stats_null.get("gpu_requeues", 0))
	var st4: bool = bool(draw.native.call("gpu_stage_frame", PackedInt64Array(), 102.5, false, 0))
	var ap_rec: Dictionary = draw.native.call("gpu_apply_staged", draw._cards, false, 0, -1.0, 1.0)
	var a_rec: Dictionary = draw.native.call("gpu_audit_uploaded", 102.5)
	_ok(st3 and not bool(ap_null.get("ok", true)) and req_after_null > req_after_ow and st4 and bool(ap_rec.get("ok", false)),
		"swarm-requeue-null-cards: apply(null) requeued dirty pages (%d -> %d) and recovered on next frame" % [
			req_after_ow, req_after_null])
	_assert_audit_clean(a_rec, "swarm-requeue-null-cards", true)
	draw.clear()
	draw.queue_free()


func _test_swarm_itemcards_reset_and_attach_no_flash() -> void:
	# G4 + attach flash fix:
	# - on_attach() does NOT wipe old uploaded buffers before first post-attach non-empty frame
	# - ItemCards.reset() restores steady kinds & gpu_ready_band_keys_ even with 0 new deltas
	# - undressed_items() exposes pending undressed kinds
	var draw := BeltLinesDraw.new()
	draw.mode = "gpu"
	draw.frame_nowait = false
	root.add_child(draw)
	draw.native.call("set_gpu_audit_mode", "strict")
	draw._cards.begin()
	_setup_cards_kind(draw, 1, 1, true)
	# Kind 2 held in _loading initially to simulate async model load and verify undressed_items() tracking
	draw._cards.prepare(2)
	draw._cards._turns[2] = false
	draw._cards._loading[2] = "copper-plate"
	draw.native.call("set_kind_full", 2, 1, 0.0, 0.07, false)

	var p := _chain([65000], [4096], 8, END_DEAD)
	var it := PackedInt64Array([65000, 128, 650001, 1, 1, 65000, 512, 650002, 2, 1])
	var e := _build_engine(p, it, 100)
	draw.attach(e)
	draw.set_pieces(_metas([65000], [4096], 0.0, 0.0))
	draw.set_height(0.1)
	draw.frame(PackedInt64Array(), 100.0, null)
	var undr: PackedInt64Array = draw._v2_gpu.undressed_items()
	_ok(undr.has(2), "swarm-cards-undressed: undressed_items() tracks undressed kind 2 (%s)" % str(undr))

	draw._cards._loading.erase(2)
	_setup_cards_kind(draw, 2, 1, false)
	e.call("step_to", 102)
	draw.frame(PackedInt64Array(), 101.0, null)
	var had_k1: bool = draw._cards._record_params.has(1)
	var had_k2: bool = draw._cards._record_params.has(2)

	# Re-attach to a fresh empty-snapshot engine must NOT eagerly wipe _cards._record_params until post-attach frame
	var e_next := _build_engine(_chain([65100], [1024], 8, END_DEAD), PackedInt64Array([65100, 128, 651001, 1, 1]), 200)
	draw.attach(e_next)
	draw.set_pieces(_metas([65100], [1024], 0.0, 0.0))
	var preserved_across_attach: bool = draw._cards._record_params.has(1) and draw._cards._record_params.has(2)
	_ok(had_k1 and had_k2 and preserved_across_attach,
		"swarm-attach-no-flash: old GPU records preserved across on_attach() prior to first post-attach upload")

	# Render frame 200.0 cleanly, then wipe _cards with reset() on steady frames!
	draw.frame(PackedInt64Array(), 200.0, null)
	_setup_cards_kind(draw, 1, 1, true)
	draw.frame(PackedInt64Array(), 200.0, null)
	draw._cards.reset()
	_setup_cards_kind(draw, 1, 1, true)
	draw._cards._record_params.clear()
	e_next.call("step_to", 204)
	draw.native.call("capture")
	draw.frame(PackedInt64Array(), 201.0, null)
	var restored_k1: bool = draw._cards._record_params.has(1) and draw._v2_gpu._active_keys.has(1)
	var audit_rst: Dictionary = draw.native.call("gpu_audit_uploaded", 201.0)
	_ok(restored_k1, "swarm-cards-reset: ItemCards.reset() restored steady kind 1 & active_keys on next frame")
	_assert_audit_clean(audit_rst, "swarm-cards-reset")
	draw.clear()
	draw.queue_free()


func _test_swarm_material_change_g5_parity() -> void:
	# a884ba410 + G5: material (kind 1->2) and stack (1->2) transitions within the same EvalSnap must not
	# bleed early on fractional/skipped ticks (must hold wa when blk1 < 0) and must migrate at ek.from.
	var p := _chain([66000], [4096], 16, END_DEAD)
	var m := _metas([66000], [4096], 0.0, 0.0)
	var it := PackedInt64Array([66000, 1024, 660001, 1, 1])
	var e := _build_engine(p, it, 100, 64)
	var pair := _make_snap_pair(e, m)
	var cpu: RefCounted = pair[0]
	var gpu: RefCounted = pair[1]
	cpu.call("set_kind_full", 1, 1, 0.0, 0.07, false)
	gpu.call("set_kind_full", 1, 1, 0.0, 0.07, false)
	cpu.call("set_kind_full", 2, 1, 0.05, 0.07, false)
	gpu.call("set_kind_full", 2, 1, 0.05, 0.07, false)
	cpu.call("capture")
	gpu.call("capture")
	e.call("step_to", 104)
	e.call("take", 104, 660001, 66000)
	e.call("put", 104, 66000, 960, 660001, 2, 2)
	e.call("step_to", 108)
	cpu.call("capture")
	gpu.call("capture")

	var dec := GpuDecode.new()
	dec.set("jump", -0.5)
	var ok_mat := true
	var pre_early_bad := false
	var post_late_bad := false
	# Evaluate including fractional ticks 103.5 (crosses ek.from=104) and post-change whole/frac ticks 104.0..105.0
	for clk_v in [100.0, 101.5, 102.0, 103.0, 103.5, 103.75, 104.0, 104.5, 105.0]:
		var clk := float(clk_v)
		cpu.call("frame", PackedInt64Array(), clk)
		var gd: Dictionary = gpu.call("gpu_frame", PackedInt64Array(), clk, false, 0)
		dec.call("apply", gd)
		var tp: Array = gpu.call("truth_points", PackedFloat32Array())
		var kinds_seen := []
		for ent_v in tp:
			var ent: Array = ent_v
			var pts: PackedInt32Array = ent[1]
			var cnt: int = pts.size() / 2
			if cnt > 0:
				kinds_seen.append([int(ent[0]), cnt])
		var dec_rows := _parse_items_at(gpu.call("gpu_eval_items_at", clk, PackedInt64Array()))
		var drows: Array = dec.call("drawn_rows")
		if clk < 104.0:
			# Before 104.0: must ONLY show under kind 1 with 1 copy (no kind 2 bleed)
			if kinds_seen != [[1, 1]] or int(gd.get("drawn_items", 0)) != 1:
				pre_early_bad = true
			if dec_rows.size() != 1:
				ok_mat = false
			else:
				# On 103.5 / 103.75, G5 hide sentinel holds wa (place at 103 = 1024 - 48 = 976), not sliding to 960
				var pl_gpu: float = float((dec_rows[660001] as Array)[1])
				if clk >= 103.5 and absf(pl_gpu - 976.0) > 1e-2:
					pre_early_bad = true
				# Decoder must match gpu_eval_items_at position and kind 1 lift (y=0.1) on held wa!
				if drows.size() != 1 or absf(float((drows[0] as Array)[3]) - float((dec_rows[660001] as Array)[2])) > 1e-3 or absf(float((drows[0] as Array)[4]) - 0.1) > 1e-3:
					pre_early_bad = true
		else:
			# At >= 104.0: must have migrated to kind 2 with 2 stack copies and ZERO leftovers in kind 1
			if kinds_seen != [[2, 1]] or int(gd.get("drawn_items", 0)) != 2:
				post_late_bad = true
			if drows.is_empty() or absf(float((drows[0] as Array)[4]) - 0.15) > 1e-3:
				post_late_bad = true
			var diff := _max_parity_diff(cpu, gpu, clk)
			if not bool(diff[0]) or float(diff[2]) > 1e-3:
				ok_mat = false
	_ok(ok_mat and not pre_early_bad and not post_late_bad,
		"swarm-g5-material-change: clean migration kind 1/stack 1 -> kind 2/stack 2 (ok=%s early_bad=%s late_bad=%s)" % [
			ok_mat, pre_early_bad, post_late_bad])


func _test_swarm_patch_seq_guard_b1() -> void:
	# B1: Post-patch pre-capture lines_drawn() must be held back until capture() updates snap->patch_seq.
	var p := PackedInt64Array()
	p.append_array(_chain([67000], [1024], 8, END_DEAD))
	p.append_array(_chain([67001], [1024], 8, END_DEAD))
	var m := PackedInt64Array()
	m.append_array(_metas([67000], [1024], 0.0, 0.0))
	m.append_array(_metas([67001], [1024], 0.0, 1.0))
	var it := PackedInt64Array([67000, 128, 6700001, 1, 1, 67001, 128, 6700002, 1, 1])
	var e := _build_engine(p, it, 100, 32)
	var gpu: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	_ok(bool(gpu.call("get_lines_seq_guard")), "swarm-b1-default: lines_seq_guard defaults true")
	gpu.call("set_draw_snap", true)
	gpu.call("set_gpu_snap", true)
	gpu.call("set_gpu_mode", true)
	gpu.call("attach", e)
	gpu.call("set_pieces", m)
	gpu.call("set_height", 0.1)
	gpu.call("capture")
	# Engine line indices: 0 for 67000, 1 for 67001
	gpu.call("gpu_frame", PackedInt64Array([0, 1]), 100.0, false, 0)
	var gm0 := _parse_items_at(gpu.call("gpu_eval_items_at", 100.0, PackedInt64Array()))
	_ok(gm0.size() == 2, "swarm-b1-before: both lines drawn pre-patch (n=%d)" % gm0.size())

	# Patch engine (removing 67001) BEFORE draw.capture(): post-patch lines_drawn=[0] must NOT prematurely hide line 1!
	var p_after := _chain([67000], [1024], 8, END_DEAD)
	e.call("patch", p_after, PackedInt64Array([67001]), PackedInt64Array(), PackedInt64Array(), 101)
	gpu.call("gpu_frame", PackedInt64Array([0]), 100.5, false, 0)
	var gm_pre := _parse_items_at(gpu.call("gpu_eval_items_at", 100.5, PackedInt64Array()))
	_ok(gm_pre.size() == 2,
		"swarm-b1-guarded: pre-capture post-patch lines_drawn preserves previous valid snap_drawn_ (n=%d)" % gm_pre.size())

	# After capture(), snap->patch_seq matches cur_patch_seq and new drawn list takes effect
	gpu.call("set_pieces", _metas([67000], [1024], 0.0, 0.0))
	gpu.call("capture")
	gpu.call("gpu_frame", PackedInt64Array([0]), 101.0, false, 0)
	var gm_post := _parse_items_at(gpu.call("gpu_eval_items_at", 101.0, PackedInt64Array()))
	_ok(gm_post.size() == 1 and gm_post.has(6700001),
		"swarm-b1-synced: post-capture patch_seq syncs and draws remaining line (n=%d)" % gm_post.size())


func _test_swarm_turn_ghost_default_on_b2() -> void:
	# B2: --belt-v2-turn-ghost defaults on, preserving pre-turn orientation before the turn tick (vs off).
	var res_z := {}
	for on in [true, false]:
		var p := PackedInt64Array()
		p.append_array(_chain([68000, 68001], [1024, 1024], 8, END_DEAD))
		var m_horiz := _metas([68000, 68001], [1024, 1024], 0.0, 0.0)
		var it := PackedInt64Array([68000, 512, 6800001, 1, 1])
		var e := _build_engine(p, it, 100, 32)
		var gpu: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
		if on:
			_ok(bool(gpu.call("get_turn_ghost")), "swarm-b2-default: turn_ghost defaults true")
		else:
			gpu.call("set_turn_ghost", false)
		gpu.call("set_draw_snap", true)
		gpu.call("set_gpu_snap", true)
		gpu.call("set_gpu_mode", true)
		gpu.call("attach", e)
		gpu.call("set_pieces", m_horiz)
		gpu.call("set_height", 0.1)
		e.call("step_to", 101)
		gpu.call("capture")
		gpu.call("gpu_frame", PackedInt64Array(), 100.0, false, 0)
		# Rotate piece 68000 to +Z orientation at tick 102
		e.call("step_to", 102)
		var m_vert := PackedInt64Array([
			68000, K_STRAIGHT, 1024, 8, 0, 0, 0, 512, 0, 1024,
			68001, K_STRAIGHT, 1024, 8, -1024, 0, -1536, 0, -2048, 0,
		])
		gpu.call("update_pieces", m_vert)
		var p_turn := PackedInt64Array([
			68000, 1024, 8, -1, END_DEAD, SH_STRAIGHT,
			68001, 1024, 8, -1, END_DEAD, SH_STRAIGHT,
		])
		e.call("patch", p_turn, PackedInt64Array(), PackedInt64Array(), PackedInt64Array(), 102)
		gpu.call("capture")
		gpu.call("gpu_frame", PackedInt64Array(), 101.0, false, 0)
		var pre_turn_pt := _parse_items_at(gpu.call("gpu_eval_items_at", 101.0, PackedInt64Array()))
		gpu.call("gpu_frame", PackedInt64Array(), 102.0, false, 0)
		var post_turn_pt := _parse_items_at(gpu.call("gpu_eval_items_at", 102.0, PackedInt64Array()))
		var pre_z: float = float((pre_turn_pt.get(6800001, [0, 0, 0, 0, 99.0]) as Array)[4])
		var post_z: float = float((post_turn_pt.get(6800001, [0, 0, 0, 0, 0.0]) as Array)[4])
		res_z[on] = [pre_z, post_z]
	var on_pre: float = float((res_z[true] as Array)[0])
	var on_post: float = float((res_z[true] as Array)[1])
	var off_pre: float = float((res_z[false] as Array)[0])
	_ok(absf(on_pre) < 0.05 and absf(on_post) > 1.0 and absf(off_pre) > 1.0,
		"swarm-b2-turn-ghost: on pre_z=%.3f post_z=%.3f vs off pre_z=%.3f" % [on_pre, on_post, off_pre])


func _test_swarm_lod_bands_and_shadow_audit() -> void:
	# 4-stage zero-readback GPU upload validator across LOD band transitions & anchor moves.
	var draw := BeltLinesDraw.new()
	draw.mode = "gpu"
	draw.frame_nowait = false
	root.add_child(draw)
	_ok(draw._cards.contact and draw._cards.belt_footprints, "V2 GPU belt batches enable contact footprints")
	draw.native.call("set_gpu_audit_mode", "strict")
	draw._cards.begin()
	_setup_cards_kind(draw, 1, 2, true)

	var p := _chain([69000], [32768], 8, END_DEAD)  # 128 tiles long along -X
	var m := _metas([69000], [32768], 0.0, 0.0)
	var places: Array = []
	var uids: Array = []
	for i in 16:
		places.append(512 + i * 1920)
		uids.append(690000 + i)
	var e := _build_engine(p, _items_at_places(places, uids, [69000], [32768], 1, 1), 100)
	draw.attach(e)
	draw.set_pieces(m)
	draw.set_height(0.1)
	draw.native.call("set_band_readiness_active", true)
	draw.native.call("set_lod_bands", true, Vector3(0.0, 0.1, 0.0), 20.0, 50.0, Vector2.ZERO)

	e.call("step_to", 104)
	draw.frame(PackedInt64Array(), 100.0, null)
	var a0: Dictionary = draw.native.call("gpu_audit_uploaded", 100.0)
	_assert_audit_clean(a0, "swarm-lod-audit-b0")

	# Move LOD anchor across belt to trigger band re-banding and verify strict audit
	draw.native.call("set_lod_bands", true, Vector3(-120.0, 0.1, 0.0), 20.0, 50.0, Vector2.ZERO)
	draw.frame(PackedInt64Array(), 101.0, null)
	var a1: Dictionary = draw.native.call("gpu_audit_uploaded", 101.0)
	var st_aud: Dictionary = draw.native.call("stats")
	_ok(int(st_aud.get("gpu_audit_runs", 0)) >= 2 and int(st_aud.get("gpu_audit_mismatches", -1)) == 0,
		"swarm-lod-audit-stats: audit_runs=%s mismatches=%s" % [
			str(st_aud.get("gpu_audit_runs", 0)), str(st_aud.get("gpu_audit_mismatches", -1))])
	_assert_audit_clean(a1, "swarm-lod-audit-reband")
	draw.clear()
	draw.queue_free()


func _test_incremental_walk_patch() -> void:
	# Walk view hysteresis (4-tile grid + 6-tile margin) + incremental struct_key patch diff (zero force_full, scoped MV).
	var p := PackedInt64Array()
	p.append_array(_chain([91000], [4096], 8, END_DEAD))
	p.append_array(_chain([91001], [4096], 8, END_DEAD))
	var metas := PackedInt64Array()
	metas.append_array(_metas([91000], [4096], 0.0, 0.0))
	metas.append_array(_metas([91001], [4096], 0.0, 4.0))
	var items := PackedInt64Array()
	items.append_array(_items_at_places([256, 512, 768], [910001, 910002, 910003], [91000], [4096], 1, 1))
	items.append_array(_items_at_places([256, 512], [910011, 910012], [91001], [4096], 2, 1))
	var e := _build_engine(p, items, 100)

	var g_off: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	var g_on: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	for g in [g_off, g_on]:
		g.call("set_draw_snap", true)
		g.call("set_gpu_snap", true)
		g.call("set_gpu_mode", true)
		g.call("set_gpu_vars_all", true)
		g.call("set_pipe_depth", 0)
		g.call("set_height", 0.1)
		g.call("set_pieces", metas)
		g.call("attach", e)
	_set_gpu_fastpath(g_off, false)
	_set_gpu_fastpath(g_on, true)
	e.call("step_to", 104)
	g_off.call("capture")
	g_on.call("capture")

	# Frame 0 sets quantized view (4-tile grid + 6-tile hysteresis)
	g_off.call("set_view", -20.0, -6.0, 2.0, 10.0)
	g_on.call("set_view", -20.0, -6.0, 2.0, 10.0)
	var r0_off: Dictionary = g_off.call("gpu_frame", PackedInt64Array(), 100.0, true, 0)
	var r0_on: Dictionary = g_on.call("gpu_frame", PackedInt64Array(), 100.0, true, 0)
	var mv0: Array = _compare_gpu_mv_exact(g_off, r0_off, g_on, r0_on, "walk_frame0")
	_ok(bool(mv0[0]), "walk-hyst-f0: bit-exact initial mv parity (%s)" % str(mv0[1]))

	# 1-tile view slide stays inside hysteresis margin -> no drawn_changed, force_full stays false
	for g in [g_off, g_on]:
		g.call("set_view", -21.0, -6.0, 1.0, 10.0)
	var r1_off: Dictionary = g_off.call("gpu_frame", PackedInt64Array(), 100.25, true, 0)
	var r1_on: Dictionary = g_on.call("gpu_frame", PackedInt64Array(), 100.25, true, 0)
	_ok(not bool(g_on.call("get_last_force_full")), "walk-hyst-1tile: 1-tile pan keeps last_force_full=false")
	var st1_on: Dictionary = g_on.call("stats")
	_ok(int(st1_on.get("snap_force_full", -1)) == 1,
		"walk-hyst-no-rebuild: snap_force_full stays 1 across 1-tile view slide (got %s)" % str(st1_on.get("snap_force_full")))
	var ev1: Array = _compare_gpu_eval_exact(g_off, g_on, 100.25)
	var mv1: Array = _compare_gpu_mv_exact(g_off, r1_off, g_on, r1_on, "walk_1tile")
	_ok(bool(ev1[0]) and bool(mv1[0]), "walk-hyst-1tile-parity: eval=%s mv=%s" % [str(ev1), str(mv1[1])])

	# Patch ONLY line 91000 (kind 1) while leaving line 91001 (kind 2) untouched, and nudge view outside old window
	var scan_pre := int(st1_on.get("gpu_mv_kind_scans", 0))
	var p_patch := _chain([91000], [4096], 8, END_SINK)
	e.call("patch", p_patch, PackedInt64Array(), PackedInt64Array(), PackedInt64Array(), 101)
	e.call("step_to", 106)
	g_off.call("capture")
	g_on.call("capture")
	for g in [g_off, g_on]:
		g.call("set_view", -28.0, -6.0, -6.0, 10.0)
	var r2_off: Dictionary = g_off.call("gpu_frame", PackedInt64Array(), 101.0, true, 0)
	var r2_on: Dictionary = g_on.call("gpu_frame", PackedInt64Array(), 101.0, true, 0)
	_ok(not bool(g_on.call("get_last_force_full")), "walk-patch-struct: struct_key patch keeps last_force_full=false")
	var st2_on: Dictionary = g_on.call("stats")
	var scans_delta := int(st2_on.get("gpu_mv_kind_scans", 0)) - scan_pre
	_ok(scans_delta <= 2,
		"walk-patch-scoped-mv: mv_dirty_slots updates incrementally without full-scan flood (scans_delta=%d)" % scans_delta)
	var ev2: Array = _compare_gpu_eval_exact(g_off, g_on, 101.0)
	var mv2: Array = _compare_gpu_mv_exact(g_off, r2_off, g_on, r2_on, "walk_struct_patch")
	_ok(bool(ev2[0]) and float(ev2[2]) < 1e-5 and bool(mv2[0]),
		"walk-patch-bit-exact: eval=%s mv=%s" % [str(ev2), str(mv2[1])])


func _test_packed_hold_back_strict_guard() -> void:
	# Packed +48 backward shift, <= 6-tick hold cap under strict, and < GAP neighbor conflict guard across all 4 lane shapes.
	var configs := [
		["moving_multi", 8, true],
		["stopped_multi", 0, true],
		["moving_single", 8, false],
		["stopped_single", 0, false],
	]
	for cfg_v in configs:
		var cfg: Array = cfg_v
		var label := str(cfg[0])
		var spd := int(cfg[1])
		var multi := bool(cfg[2])
		var res_by_mode := {}
		var raw_u4 := {}
		for mname in ["off", "strict", "legacy"]:
			var ks := [92000, 92001] if multi else [92000]
			var ls := [2048, 2048] if multi else [4096]
			var pieces := _chain(ks, ls, spd, END_DEAD)
			var metas := _metas(ks, ls, 0.0, 0.0)
			var init_items := _items_at_places([64, 128, 192, 320], [920001, 920002, 920003, 920004], ks, ls)
			var e := _build_engine(pieces, init_items, 100, 32)
			var pair := _make_snap_pair(e, metas, 0.1, mname)
			var cpu: RefCounted = pair[0]
			var gpu: RefCounted = pair[1]
			cpu.call("capture")
			gpu.call("capture")
			cpu.call("frame", PackedInt64Array(), 100.0)
			gpu.call("gpu_frame", PackedInt64Array(), 100.0, false, 0)

			# At tick 101: u1, u2, u3 ALL shift backward -12 (staying GAP=64 apart: [52+spd, 116+spd, 180+spd];
			# holding u2 back at 128+spd would shrink u3-u2 to 52 < GAP, so neighbor guard must refuse),
			# while unblocked u4(920004) shifts backward -48 (> strict 16 back_cap -> zero freeze in strict, holds in legacy).
			var p_u1 := 64 + spd - 12
			var p_u2 := 128 + spd - 12
			var p_u3 := 192 + spd - 12
			var p_u4 := 320 + spd - 48
			e.call("rebuild", 101, ks[0], _items_at_places([p_u1, p_u2, p_u3, p_u4], [920001, 920002, 920003, 920004], ks, ls))
			e.call("step_to", 112)
			cpu.call("capture")
			gpu.call("capture")

			var hold48_ticks := 0
			var min_gap := 9999.0
			var worst_xz := 0.0
			var parity_all := true
			for step in 40:
				var clk := 101.0 + float(step) * 0.25
				cpu.call("frame", PackedInt64Array(), clk)
				gpu.call("gpu_frame", PackedInt64Array(), clk, false, 0)
				var cm := _parse_items_at(cpu.call("items_at", clk, PackedInt64Array()))
				if cm.has(920001) and cm.has(920002) and cm.has(920003):
					var q1 := float(cm[920001][1])
					var q2 := float(cm[920002][1])
					var q3 := float(cm[920003][1])
					min_gap = minf(min_gap, q2 - q1)
					min_gap = minf(min_gap, q3 - q2)
				if cm.has(920004):
					var p4 := float(cm[920004][1])
					if mname == "off":
						raw_u4[step] = p4
					elif step >= 1 and raw_u4.has(step):
						if absf(p4 - float(raw_u4[step])) > 1.0:
							hold48_ticks += 1
				var diff := _max_parity_diff(cpu, gpu, clk)
				if not bool(diff[0]):
					parity_all = false
				worst_xz = maxf(worst_xz, float(diff[2]))
			var st_c: Dictionary = cpu.call("stats")
			res_by_mode[mname] = {
				"min_gap": min_gap,
				"hold48": hold48_ticks,
				"parity": parity_all,
				"worst_xz": worst_xz,
				"back_held": int(st_c.get("back_held", 0)),
				"eased": int(st_c.get("eased", 0)),
			}

		# Unblocked -12 shift verifies strict back_hold_ticks <= 6 release (0 freeze) vs off ground truth
		var ks_s := [92100, 92101] if multi else [92100]
		var ls_s := [2048, 2048] if multi else [4096]
		var raw_s := {}
		var strict_held_late := false
		for sm_s in ["off", "strict"]:
			var e_s := _build_engine(_chain(ks_s, ls_s, spd, END_DEAD), _items_at_places([256], [921001], ks_s, ls_s), 100, 32)
			var pair_s := _make_snap_pair(e_s, _metas(ks_s, ls_s, 0.0, 0.0), 0.1, sm_s)
			var cs: RefCounted = pair_s[0]
			var gs: RefCounted = pair_s[1]
			cs.call("capture")
			gs.call("capture")
			cs.call("frame", PackedInt64Array(), 100.0)
			gs.call("gpu_frame", PackedInt64Array(), 100.0, false, 0)
			e_s.call("rebuild", 101, ks_s[0], _items_at_places([256 + spd - 12], [921001], ks_s, ls_s))
			e_s.call("step_to", 112)
			cs.call("capture")
			gs.call("capture")
			for tk in 10:
				var clks := 101.0 + float(tk)
				cs.call("frame", PackedInt64Array(), clks)
				gs.call("gpu_frame", PackedInt64Array(), clks, false, 0)
				var cms := _parse_items_at(cs.call("items_at", clks, PackedInt64Array()))
				if cms.has(921001):
					if sm_s == "off":
						raw_s[tk] = float(cms[921001][1])
					elif tk >= 7 and absf(float(cms[921001][1]) - float(raw_s.get(tk, -1.0))) > 0.5:
						strict_held_late = true

		var rs: Dictionary = res_by_mode["strict"]
		var ro: Dictionary = res_by_mode["off"]
		var rl: Dictionary = res_by_mode["legacy"]
		_ok(bool(rs["parity"]) and float(rs["worst_xz"]) < 1e-4,
			"packed-strict-parity(%s): worst_xz=%.6f" % [label, float(rs["worst_xz"])])
		_ok(int(rs["hold48"]) == 0 and not strict_held_late,
			"packed-strict-no-freeze(%s): +48 hold_frames=%d strict_held_after_6ticks=%s" % [label, int(rs["hold48"]), str(strict_held_late)])
		_ok(float(rs["min_gap"]) >= 64.0 - 1e-3,
			"packed-strict-no-overlap(%s): min_gap=%.2f >= GAP" % [label, float(rs["min_gap"])])
		_ok(bool(ro["parity"]) and float(ro["worst_xz"]) < 1e-4 and int(ro["back_held"]) == 0 and int(ro["eased"]) == 0,
			"packed-off-raw(%s): back_held=%d eased=%d worst_xz=%.6f" % [
				label, int(ro["back_held"]), int(ro["eased"]), float(ro["worst_xz"])])
		var legacy_hold_ok: bool = (int(rl["hold48"]) > 0) if spd > 0 else (int(rl["hold48"]) == 0)
		_ok(float(rl["min_gap"]) >= 64.0 - 1e-3 and legacy_hold_ok and bool(rl["parity"]) and float(rl["worst_xz"]) < 1e-4,
			"packed-legacy-guard(%s): min_gap=%.2f hold48=%d worst_xz=%.6f" % [
				label, float(rl["min_gap"]), int(rl["hold48"]), float(rl["worst_xz"])])


func _test_nonblocking_attach() -> void:
	# Re-attaching while worker holds tables_mx_ must never block main thread (> 2 ms), keeping previous EvalSnap until ready.
	var p1 := _chain([93000], [4096], 8, END_DEAD)
	var m1 := _metas([93000], [4096], 0.0, 0.0)
	var it1 := _items_at_places([512], [930001], [93000], [4096], 1, 1)
	var e1 := _build_engine(p1, it1, 100)

	var p2 := _chain([94000], [4096], 8, END_DEAD)
	var m2 := _metas([94000], [4096], 0.0, 6.0)
	var it2 := _items_at_places([1024], [940001], [94000], [4096], 2, 1)
	var e2 := _build_engine(p2, it2, 100)

	var nat: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	nat.call("set_draw_snap", true)
	nat.call("set_gpu_snap", true)
	nat.call("set_gpu_mode", true)
	nat.call("set_pipe_depth", 0)
	nat.call("set_height", 0.1)
	nat.call("attach", e1)
	nat.call("set_pieces", m1)
	nat.call("capture")
	e1.call("step_to", 104)
	nat.call("capture")
	nat.call("gpu_frame", PackedInt64Array(), 100.0, false, 0)
	var pts1 := _parse_items_at(nat.call("gpu_eval_items_at", 100.0, PackedInt64Array()))
	_ok(pts1.has(930001) and not bool(nat.call("is_attach_pending")),
		"nonblock-attach-pre: initial generation draws e1 cleanly (n=%d)" % pts1.size())

	# Hold tables_mx_ on background thread (45 ms), then attach e2 and render frame on main thread
	nat.call("debug_hold_tables", 45)
	var t0_us := Time.get_ticks_usec()
	nat.call("attach", e2)
	nat.call("gpu_frame", PackedInt64Array(), 100.5, false, 0)
	var elapsed_ms := float(Time.get_ticks_usec() - t0_us) * 0.001
	var pend_mid := bool(nat.call("is_attach_pending"))
	var pts_mid := _parse_items_at(nat.call("gpu_eval_items_at", 100.0, PackedInt64Array()))
	_ok(elapsed_ms < 5.0 and pend_mid,
		"nonblock-attach-fast: attach+gpu_frame returned non-blocking in %.2f ms (pending=%s)" % [elapsed_ms, str(pend_mid)])
	_ok(pts_mid.has(930001),
		"nonblock-attach-fallback: keeps serving valid prior EvalSnap while attach pending (n=%d)" % pts_mid.size())

	# Wait for lock release, complete pending attach, set e2 pieces, capture, and verify atomic swap
	nat.call("debug_hold_wait")
	nat.call("capture")
	nat.call("set_pieces", m2)
	nat.call("capture")
	e2.call("step_to", 104)
	nat.call("capture")
	nat.call("gpu_frame", PackedInt64Array(), 100.5, false, 0)
	var pend_post := bool(nat.call("is_attach_pending"))
	var pts2 := _parse_items_at(nat.call("gpu_eval_items_at", 100.5, PackedInt64Array()))
	_ok(not pend_post and pts2.has(940001) and not pts2.has(930001),
		"nonblock-attach-swap: atomic swap to e2 complete (pending=%s, has_940001=%s)" % [str(pend_post), str(pts2.has(940001))])


func _test_gpu_worker_shadow_mv_release_and_snap_delta() -> void:
	# 1. set_gpu_shadow_on(false) default & toggle + gpu_audit_uploaded behavior
	var p := _chain([95000], [4096], 8, END_DEAD)
	var m := _metas([95000], [4096], 0.0, 0.0)
	var pk := _packed(64, 6, 950000)
	var it := _items_at_places(pk[0], pk[1], [95000], [4096], 1, 1)
	var e := _build_engine(p, it, 100)
	var sh_draw := BeltLinesDraw.new()
	sh_draw.mode = "gpu"
	root.add_child(sh_draw)
	sh_draw.frame_nowait = false
	sh_draw.set_pipe_depth(0)
	_ok(not bool(sh_draw.native.call("get_gpu_shadow_on")), "gpu_shadow_on defaults false")
	sh_draw.native.call("set_gpu_shadow_on", false)
	sh_draw.attach(e)
	sh_draw.set_pieces(m)
	sh_draw.set_height(0.1)
	sh_draw.set_env(false, Vector3(0.0, 0.1, 0.0), false, false, Vector3.ZERO, 0.0)
	sh_draw.frame(PackedInt64Array(), 100.0, null)
	var aud_off: Dictionary = sh_draw.native.call("gpu_audit_uploaded", 100.0)
	_ok(not bool(aud_off.get("shadow_valid", true)), "set_gpu_shadow_on(false) skips GPU shadow copy (shadow_valid=false)")
	sh_draw.native.call("set_gpu_shadow_on", true)
	e.call("step_to", 101)
	sh_draw.frame(PackedInt64Array(), 100.5, null)
	var aud_on: Dictionary = sh_draw.native.call("gpu_audit_uploaded", 100.5)
	_ok(bool(sh_draw.native.call("get_gpu_shadow_on")) and bool(aud_on.get("shadow_valid", false)),
		"set_gpu_shadow_on(true) populates GPU shadow (shadow_valid=true)")
	sh_draw.native.call("set_gpu_shadow_on", false)
	var aud_off2: Dictionary = sh_draw.native.call("gpu_audit_uploaded", 100.5)
	_ok(not bool(aud_off2.get("shadow_valid", true)),
		"set_gpu_shadow_on(false) invalidates cached GPU shadow cleanly")
	sh_draw.queue_free()

	# 2. mv_buf_getter + gpu_mv_buf + set_gpu_mv_fast parity
	var e_mv := _build_engine(p, it, 100)
	var mv_draw := BeltLinesDraw.new()
	mv_draw.mode = "gpu"
	root.add_child(mv_draw)
	_ok(mv_draw._cards.mv_buf_getter.is_valid(), "BeltLinesDraw wires ItemCards.mv_buf_getter to gpu_mv_buf")
	_ok(bool(mv_draw.native.call("get_gpu_mv_fast")), "BeltLinesDrawNative.gpu_mv_fast defaults true")
	mv_draw.frame_nowait = false
	mv_draw.set_pipe_depth(0)
	mv_draw._cards.begin()
	mv_draw._cards.prepare(1)
	mv_draw.attach(e_mv)
	mv_draw.set_pieces(m)
	mv_draw.set_height(0.1)
	mv_draw.set_env(true, Vector3(0.0, 0.1, 0.0), false, false, Vector3.ZERO, 0.0)
	mv_draw.frame(PackedInt64Array(), 100.0, null)
	e_mv.call("step_to", 101)
	mv_draw.frame(PackedInt64Array(), 100.5, null)
	var mv_key := 1
	var mv_fast: PackedFloat32Array = mv_draw.native.call("gpu_mv_buf", mv_key)
	var mv_via_getter: PackedFloat32Array = mv_draw._cards.mv_buf_getter.call(mv_key) as PackedFloat32Array
	_ok(mv_fast.size() >= 16 and mv_fast == mv_via_getter,
		"mv_buf_getter matches native.gpu_mv_buf(%d) (floats=%d)" % [mv_key, mv_fast.size()])
	mv_draw.native.call("set_gpu_mv_fast", false)
	_ok(not bool(mv_draw.native.call("get_gpu_mv_fast")), "set_gpu_mv_fast(false) toggles off")
	e_mv.call("step_to", 102)
	mv_draw.frame(PackedInt64Array(), 101.0, null)
	var mv_slow: PackedFloat32Array = mv_draw.native.call("gpu_mv_buf", mv_key)
	mv_draw.native.call("set_gpu_mv_fast", true)
	e_mv.call("step_to", 103)
	mv_draw.frame(PackedInt64Array(), 101.0, null)
	var mv_fast_again: PackedFloat32Array = mv_draw.native.call("gpu_mv_buf", mv_key)
	_ok(mv_slow.size() >= 16 and mv_slow == mv_fast_again,
		"set_gpu_mv_fast true/false produces identical gpu_mv_buf (%d vs %d floats)" % [mv_slow.size(), mv_fast_again.size()])
	mv_draw.queue_free()

	# 3. Records::release block reuse without growing gpu_items_pages
	var rel_p := _chain([96000], [4096], 8, END_DEAD)
	var rel_m := _metas([96000], [4096], 0.0, 0.0)
	var rel_pk := _packed(64, 16, 960000)
	var rel_it := _items_at_places(rel_pk[0], rel_pk[1], [96000], [4096], 1, 1)
	var rel_e := _build_engine(rel_p, rel_it, 100)
	var rel_gpu: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	rel_gpu.call("set_gpu_mode", true)
	rel_gpu.call("attach", rel_e)
	rel_gpu.call("set_pieces", rel_m)
	rel_gpu.call("set_height", 0.1)
	rel_gpu.call("capture")
	var rel_r0: Dictionary = rel_gpu.call("gpu_frame", PackedInt64Array(), 100.0, false, 0)
	var rel_layers0 := int((rel_gpu.call("stats") as Dictionary).get("gpu_items_pages", -1))
	_ok(int(rel_r0["drawn_items"]) == 16 and rel_layers0 >= 1, "Records::release setup: 16 kind-1 items across %d pages" % rel_layers0)
	for j in 16:
		rel_e.call("take", 101, 960000 + j, 96000)
	rel_e.call("step_to", 101)
	rel_gpu.call("capture")
	var rel_r1: Dictionary = rel_gpu.call("gpu_frame", PackedInt64Array(), 101.0, false, 0)
	_ok(int(rel_r1["drawn_items"]) == 0, "Records::release: removing all items triggers block release (drawn=0)")
	for j in 16:
		rel_e.call("put", 102, 96000, 64 + j * 64, 961000 + j, 2, 1)
	rel_e.call("step_to", 102)
	rel_gpu.call("capture")
	var rel_r2: Dictionary = rel_gpu.call("gpu_frame", PackedInt64Array(), 102.0, false, 0)
	var rel_layers2 := int((rel_gpu.call("stats") as Dictionary).get("gpu_items_pages", -1))
	_ok(int(rel_r2["drawn_items"]) == 16 and rel_layers2 == rel_layers0,
		"Records::release reuses released block for kind-2 without growing pages (%d -> %d)" % [rel_layers0, rel_layers2])

	# 4. Dedicated C++ GPU worker: gpu_worker_submit / ready / wait / stop
	var wk_cards := ItemCards.new()
	root.add_child(wk_cards)
	wk_cards.begin()
	wk_cards.prepare(1)
	var wk_gpu: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	wk_gpu.call("set_draw_snap", true)
	wk_gpu.call("set_gpu_snap", true)
	wk_gpu.call("set_gpu_mode", true)
	wk_gpu.call("set_pipe_depth", 1)
	wk_gpu.call("attach", e)
	wk_gpu.call("set_pieces", m)
	wk_gpu.call("set_height", 0.1)
	wk_gpu.call("capture")
	_ok(bool(wk_gpu.call("gpu_worker_ready")), "gpu_worker_ready starts true before submit")
	var sub_ok := bool(wk_gpu.call("gpu_worker_submit", PackedInt64Array(), 100.0, true, 1, Vector3(0.0, 0.0, 64.0)))
	wk_gpu.call("gpu_worker_wait")
	var ready_after := bool(wk_gpu.call("gpu_worker_ready"))
	var staged_after := bool(wk_gpu.call("get_staged_queued"))
	var apply_res: Dictionary = wk_gpu.call("gpu_apply_staged", wk_cards, true, 1, 0.0, 1000.0)
	wk_gpu.call("gpu_worker_stop")
	wk_gpu.call("gpu_worker_wait")
	wk_cards.queue_free()
	_ok(sub_ok and ready_after and staged_after and bool(apply_res.get("ok", false)),
		"C++ GPU worker submit/ready/wait/apply_staged/stop cycle succeeds (sub=%s ready=%s staged=%s ok=%s)" % [
			sub_ok, ready_after, staged_after, apply_res.get("ok", false)])

	# 5. TopoSnap / EvalSnap delta updates (set_snap_delta true vs false parity across move & patch)
	var sd_p := _chain([97000], [1024], 8, END_DEAD)
	var sd_m := _metas([97000], [1024], 0.0, 0.0)
	var sd_it := PackedInt64Array([97000, 128, 970001, 1, 1, 97000, 256, 970002, 1, 1])
	var sd_e1 := _build_engine(sd_p, sd_it, 100)
	var sd_e2 := _build_engine(sd_p, sd_it, 100)
	var g_on: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	var g_off: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	_ok(bool(g_on.call("get_snap_delta")), "BeltLinesDrawNative.snap_delta defaults true")
	g_on.call("set_draw_snap", true)
	g_on.call("set_gpu_snap", true)
	g_on.call("set_gpu_mode", true)
	g_on.call("set_snap_delta", true)
	g_on.call("attach", sd_e1)
	g_on.call("set_pieces", sd_m)
	g_on.call("set_height", 0.1)
	g_off.call("set_draw_snap", true)
	g_off.call("set_gpu_snap", true)
	g_off.call("set_gpu_mode", true)
	g_off.call("set_snap_delta", false)
	_ok(not bool(g_off.call("get_snap_delta")), "set_snap_delta(false) disables incremental snap delta")
	g_off.call("attach", sd_e2)
	g_off.call("set_pieces", sd_m)
	g_off.call("set_height", 0.1)
	g_on.call("capture")
	g_off.call("capture")
	g_on.call("gpu_frame", PackedInt64Array(), 100.0, false, 0)
	g_off.call("gpu_frame", PackedInt64Array(), 100.0, false, 0)
	for sd_eng in [sd_e1, sd_e2]:
		sd_eng.call("step_to", 104)
		sd_eng.call("patch", PackedInt64Array([97001, 1024, 8, 97000, END_DEAD, SH_STRAIGHT]),
			PackedInt64Array(), PackedInt64Array([97001, 128, 970003, 1, 1]), PackedInt64Array(), 104)
		sd_eng.call("step_to", 108)
	var sd_m2 := _metas([97000, 97001], [1024, 1024], 0.0, 0.0)
	g_on.call("set_pieces", sd_m2)
	g_off.call("set_pieces", sd_m2)
	g_on.call("capture")
	g_off.call("capture")
	g_on.call("gpu_frame", PackedInt64Array(), 108.0, false, 0)
	g_off.call("gpu_frame", PackedInt64Array(), 108.0, false, 0)
	var pts_on := _parse_items_at(g_on.call("gpu_eval_items_at", 108.0, PackedInt64Array()))
	var pts_off := _parse_items_at(g_off.call("gpu_eval_items_at", 108.0, PackedInt64Array()))
	var tp_on := _truth_point_set(g_on.call("truth_points", PackedFloat32Array()))
	var tp_off := _truth_point_set(g_off.call("truth_points", PackedFloat32Array()))
	_ok(pts_on.size() == 3 and pts_on == pts_off and tp_on == tp_off,
		"TopoSnap/EvalSnap delta (snap_delta=true) matches full rebuild (snap_delta=false) across step+patch (n=%d)" % pts_on.size())


func _count_truth_pts_in_x(tp: Array, x_lo: float, x_hi: float) -> int:
	var n := 0
	for entry_v: Variant in tp:
		var entry: Array = entry_v as Array
		if entry.size() < 2:
			continue
		var pts: PackedInt32Array = entry[1]
		for i in range(0, pts.size(), 2):
			var wx := float(pts[i]) / 256.0
			if wx >= x_lo and wx <= x_hi:
				n += 1
	return n


func _v2_far_owns_cpu(mask: PackedByteArray, cov: Vector3, reach: float, tx: int, ty: int) -> bool:
	if reach <= 0.0 or mask.is_empty():
		return false
	var size_px := int(round(sqrt(float(mask.size()))))
	if size_px < 32 or size_px * size_px != mask.size():
		return false
	var cx_c := int(floor(cov.x / 32.0)) * 32
	var cy_c := int(floor(cov.y / 32.0)) * 32
	var px := (tx - cx_c) + size_px / 2
	var py := (ty - cy_c) + size_px / 2
	if px < 0 or py < 0 or px >= size_px or py >= size_px:
		return false
	var m := float(mask[py * size_px + px]) / 255.0
	if m < 0.25:
		return false
	if m > 0.75:
		return true
	var dx := absf(float(tx) + 0.5 - cov.x)
	var dy := absf(float(ty) + 0.5 - cov.y)
	return maxf(dx, dy) >= cov.z and (dx * dx + dy * dy) <= reach * reach


func _test_pipe1_truth_uses_presented_gen() -> void:
	# Wave 2A: pipe_depth=1, gpu_shadow_on=false.
	# Apply J_1(t=100, sq_A), submit & finish J_2(t=101, sq_B) WITHOUT applying J_2.
	# Line A (x=-10..-2, z=0) exits sq_B; Line B (x=7.5..13.5, z=4, static) gets rebuilt at t=101.
	# truth_points() MUST stay coherent with presented J_1 (never drop A early or wipe B for 1 frame).
	var pieces := PackedInt64Array()
	var metas := PackedInt64Array()
	var items := PackedInt64Array()
	pieces.append_array(_chain([98000], [2048], 0, END_DEAD))
	metas.append_array(_metas([98000], [2048], -2.0, 0.0))
	var pka := _packed(10, 6, 980000)
	items.append_array(_items_at_places(pka[0], pka[1], [98000], [2048], 1, 1))
	pieces.append_array(_chain([98100], [1536], 0, END_DEAD))
	metas.append_array(_metas([98100], [1536], 13.5, 4.0))
	var pkb := _packed(10, 6, 981000)
	items.append_array(_items_at_places(pkb[0], pkb[1], [98100], [1536], 1, 1))

	var e := _build_engine(pieces, items, 100, 64)
	var cards := ItemCards.new()
	root.add_child(cards)
	cards.begin()
	cards.prepare(1)
	var nat: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	nat.call("set_draw_snap", true)
	nat.call("set_gpu_snap", true)
	nat.call("set_gpu_mode", true)
	nat.call("set_pipe_depth", 1)
	nat.call("set_gpu_shadow_on", false)
	nat.call("set_back_hold", false)
	nat.call("set_ease", false)
	nat.call("attach", e)
	nat.call("set_pieces", metas)
	nat.call("set_height", 0.1)
	nat.call("capture")

	var sq_a := Vector3(2.0, 0.0, 14.0)
	var sq_b := Vector3(20.0, 0.0, 14.0)
	var sq_c := Vector3(44.0, 0.0, 10.0)
	var empty_lines := PackedInt64Array()
	var empty_rects := PackedFloat32Array()

	nat.call("set_draw_square", sq_a.x, sq_a.y, sq_a.z)
	var sub1 := bool(nat.call("gpu_worker_submit", empty_lines, 100.0, false, 0, sq_a))
	nat.call("gpu_worker_wait")
	var ap1: Dictionary = nat.call("gpu_apply_staged", cards, false, 0, 0.0, 1000.0)
	_ok(sub1 and bool(ap1.get("ok", false)), "pipe1-truth: J_1 applied cleanly")
	_ok(is_equal_approx(float(nat.call("get_presented_tick")), 100.0) and (nat.call("get_presented_square") as Vector3) == sq_a,
		"pipe1-truth: J_1 presented meta matches (t=100, sq_A)")

	# Trigger a block rewrite at t=101 on static Line B (stack 1 -> 1 via rebuild with new block gen)
	var rd_b := PackedInt64Array()
	for i in 6:
		rd_b.append_array([98100, 10 + i * GAP, 981000 + i, 1, 1])
	e.call("step_to", 101)
	e.call("rebuild", 101, 98100, rd_b)
	e.call("step_to", 103)
	nat.call("capture")

	# Submit & finish J_2(t=101, sq_B) WITHOUT applying J_2 (simulates in-flight/completed worker during frame N).
	nat.call("set_draw_square", sq_b.x, sq_b.y, sq_b.z)
	var sub2 := bool(nat.call("gpu_worker_submit", empty_lines, 101.0, false, 0, sq_b))
	nat.call("gpu_worker_wait")
	_ok(sub2, "pipe1-truth: J_2 completed unapplied")
	var tp1: Array = nat.call("truth_points", empty_rects)
	var na1 := _count_truth_pts_in_x(tp1, -12.0, 0.0)
	var nb1 := _count_truth_pts_in_x(tp1, 6.0, 15.0)
	_ok(na1 == 6 and nb1 == 6,
		"pipe1-truth: unapplied J_2(sq_B, t=101) does not drop A or wipe B from presented J_1 (na=%d nb=%d, want 6,6)" % [na1, nb1])

	# Apply J_2 -> presented is now (t=101, sq_B): A=0, B=6.
	var ap2: Dictionary = nat.call("gpu_apply_staged", cards, false, 0, 0.0, 1000.0)
	_ok(bool(ap2.get("ok", false)) and (nat.call("get_presented_square") as Vector3) == sq_b,
		"pipe1-truth: J_2 applied cleanly")
	var tp_j2: Array = nat.call("truth_points", empty_rects)
	_ok(_count_truth_pts_in_x(tp_j2, -12.0, 0.0) == 0 and _count_truth_pts_in_x(tp_j2, 6.0, 15.0) == 6,
		"pipe1-truth: applied J_2 shows B only")

	# Submit & finish J_3(t=102, sq_C) where neither A nor B is inside sq_C (tests armed presented-table path too).
	nat.call("set_draw_square", sq_c.x, sq_c.y, sq_c.z)
	nat.call("gpu_worker_submit", empty_lines, 102.0, false, 0, sq_c)
	nat.call("gpu_worker_wait")
	var tp2: Array = nat.call("truth_points", empty_rects)
	var na2 := _count_truth_pts_in_x(tp2, -12.0, 0.0)
	var nb2 := _count_truth_pts_in_x(tp2, 6.0, 15.0)
	_ok(na2 == 0 and nb2 == 6,
		"pipe1-truth: unapplied J_3(sq_C, t=102) does not leak into presented J_2 (na=%d nb=%d, want 0,6)" % [na2, nb2])

	# Also verify a 4th generation once truth_delta has definitely seeded gpu_presented_tbl_.
	var ap3: Dictionary = nat.call("gpu_apply_staged", cards, false, 0, 0.0, 1000.0)
	_ok(bool(ap3.get("ok", false)), "pipe1-truth: J_3 applied")
	nat.call("set_draw_square", sq_b.x, sq_b.y, sq_b.z)
	nat.call("gpu_worker_submit", empty_lines, 103.0, false, 0, sq_b)
	nat.call("gpu_worker_wait")
	var tp3: Array = nat.call("truth_points", empty_rects)
	var nb3 := _count_truth_pts_in_x(tp3, 6.0, 15.0)
	_ok(nb3 == 0,
		"pipe1-truth: unapplied J_4(sq_B, t=103) does not leak into presented J_3(sq_C) (nb=%d, want 0)" % nb3)

	# Verify rebuild-rewrite interior-wipe scenario when J_1 is already seeded in gpu_presented_tbl_.
	var ap4: Dictionary = nat.call("gpu_apply_staged", cards, false, 0, 0.0, 1000.0)
	_ok(bool(ap4.get("ok", false)), "pipe1-truth: J_4 applied")
	var rd_b2 := PackedInt64Array()
	for i in 6:
		rd_b2.append_array([98100, 10 + i * GAP, 981000 + i, 1, 1])
	e.call("rebuild", 104, 98100, rd_b2)
	e.call("step_to", 106)
	nat.call("capture")
	nat.call("set_draw_square", sq_c.x, sq_c.y, sq_c.z)
	nat.call("gpu_worker_submit", empty_lines, 104.0, false, 0, sq_c)
	nat.call("gpu_worker_wait")
	var tp4: Array = nat.call("truth_points", empty_rects)
	var nb4 := _count_truth_pts_in_x(tp4, 6.0, 15.0)
	_ok(nb4 == 6,
		"pipe1-truth: seeded tbl keeps presented J_4 B=6 across unapplied J_5(sq_C, rebuild@104) (nb=%d, want 6)" % nb4)

	nat.call("gpu_worker_stop")
	cards.queue_free()


func _test_pipe1_draw_sq_per_job_snapshot() -> void:
	# Wave 2A: submit J_1 with sq_A, immediately call set_draw_square(sq_B) before worker executes.
	# Test both east->west and west->east crossings + clear_view() safety.
	var pieces := PackedInt64Array()
	var metas := PackedInt64Array()
	var items := PackedInt64Array()
	pieces.append_array(_chain([98200], [2048], 0, END_DEAD))
	metas.append_array(_metas([98200], [2048], -16.0, 0.0))
	var pkw := _packed(10, 4, 982000)
	items.append_array(_items_at_places(pkw[0], pkw[1], [98200], [2048], 1, 1))
	pieces.append_array(_chain([98300], [2048], 0, END_DEAD))
	metas.append_array(_metas([98300], [2048], 24.0, 0.0))
	var pke := _packed(10, 4, 983000)
	items.append_array(_items_at_places(pke[0], pke[1], [98300], [2048], 1, 1))

	var e := _build_engine(pieces, items, 100, 64)
	var cards := ItemCards.new()
	root.add_child(cards)
	cards.begin()
	cards.prepare(1)
	var nat: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	nat.call("set_draw_snap", true)
	nat.call("set_gpu_snap", true)
	nat.call("set_gpu_mode", true)
	nat.call("set_pipe_depth", 1)
	nat.call("set_gpu_shadow_on", true)
	nat.call("set_back_hold", false)
	nat.call("set_ease", false)
	nat.call("attach", e)
	nat.call("set_pieces", metas)
	nat.call("set_height", 0.1)
	nat.call("capture")

	var sq_west := Vector3(-20.0, 0.0, 10.0)
	var sq_east := Vector3(20.0, 0.0, 10.0)
	var empty_lines := PackedInt64Array()
	var empty_rects := PackedFloat32Array()
	var mismatches := 0
	var first_bad := ""

	for it in 40:
		var ew := (it % 2) == 0
		var sq_a := sq_east if ew else sq_west
		var sq_b := sq_west if ew else sq_east
		nat.call("set_draw_square", sq_a.x, sq_a.y, sq_a.z)
		if it % 5 == 0:
			nat.call("set_view", -40.0, -20.0, 40.0, 20.0)
		var sub := bool(nat.call("gpu_worker_submit", empty_lines, 100.0, false, 0, sq_a))
		# Race right after submit before worker wakes and reads view_cfg_
		nat.call("set_draw_square", sq_b.x, sq_b.y, sq_b.z)
		if it % 5 == 0:
			nat.call("clear_view")
		nat.call("gpu_worker_wait")
		var ap: Dictionary = nat.call("gpu_apply_staged", cards, false, 0, 0.0, 1000.0)
		if not sub or not bool(ap.get("ok", false)):
			mismatches += 1
			if first_bad == "":
				first_bad = "iter=%d sub=%s ok=%s" % [it, sub, ap.get("ok", false)]
			continue
		var psq := nat.call("get_presented_square") as Vector3
		var tp: Array = nat.call("truth_points", empty_rects)
		var nw := _count_truth_pts_in_x(tp, -30.0, -10.0)
		var ne := _count_truth_pts_in_x(tp, 10.0, 30.0)
		var want_w := 0 if ew else 4
		var want_e := 4 if ew else 0
		if psq != sq_a or nw != want_w or ne != want_e:
			mismatches += 1
			if first_bad == "":
				first_bad = "iter=%d ew=%s psq=%s want_sq=%s nw=%d/%d ne=%d/%d" % [it, ew, psq, sq_a, nw, want_w, ne, want_e]

	_ok(mismatches == 0,
		"pipe1-job-cfg: per-job req_square matches drawn_mask/lines_img across 40 E<->W races (mismatches=%d %s)" % [mismatches, first_bad])

	nat.call("gpu_worker_stop")
	cards.queue_free()


func _make_chunk_mask(tiles: Array) -> PackedByteArray:
	var cm := PackedByteArray()
	cm.resize(1024)
	cm.fill(0)
	for tv: Variant in tiles:
		var t: Vector2i = tv as Vector2i
		if t.x >= 0 and t.x < 32 and t.y >= 0 and t.y < 32:
			cm[t.y * 32 + t.x] = 128
	return cm


func _test_presented_radius_shrink_seam_ownership() -> void:
	# Wave 2A Blast Radius proof: loaded r=32, presented shrinks 32->21->32 (plus shifted walk centers).
	# Evaluates WiresNative.compose_far_mask + v2_far_owns + belt_lane_icon discard + BeltLinesDrawNative culling.
	if not ClassDB.class_exists("WiresNative"):
		_ok(false, "seam-ownership: WiresNative required")
		return
	var wires: RefCounted = ClassDB.instantiate("WiresNative")
	var pieces := PackedInt64Array()
	var metas := PackedInt64Array()
	var items := PackedInt64Array()
	# Line 1: east seam inside [21, 32) at x=24..28, z=0.5 (chunk (0,0))
	pieces.append_array(_chain([98400], [1024], 0, END_DEAD))
	metas.append_array(_metas([98400], [1024], 28.0, 0.5))
	items.append_array(_items_at_places([128, 384, 640, 896], [984001, 984002, 984003, 984004], [98400], [1024], 1, 1))
	# Line 2: west seam inside [-32, -21) at x=-28..-24, z=0.5 (chunk (-1,0))
	pieces.append_array(_chain([98410], [1024], 0, END_DEAD))
	metas.append_array(_metas([98410], [1024], -24.0, 0.5))
	items.append_array(_items_at_places([128, 384, 640, 896], [984101, 984102, 984103, 984104], [98410], [1024], 1, 1))
	# Line 3: straddling r=21 east boundary at x=18..25, z=0.5 (chunk (0,0))
	pieces.append_array(_chain([98420], [1792], 0, END_DEAD))
	metas.append_array(_metas([98420], [1792], 25.0, 0.5))
	items.append_array(_items_at_places([128, 640, 1152, 1664], [984201, 984202, 984203, 984204], [98420], [1792], 1, 1))

	var e := _build_engine(pieces, items, 100, 64)
	var nat: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	nat.call("set_draw_snap", true)
	nat.call("set_gpu_snap", true)
	nat.call("set_gpu_mode", true)
	nat.call("set_pipe_depth", 0)
	nat.call("attach", e)
	nat.call("set_pieces", metas)
	nat.call("set_height", 0.1)
	nat.call("capture")

	var n_east := Node3D.new()
	n_east.visible = true
	var n_west := Node3D.new()
	n_west.visible = true
	var c_east := Vector2i(0, 0)
	var c_west := Vector2i(-1, 0)
	var east_tiles: Array = []
	for tx in range(18, 28):
		east_tiles.append(Vector2i(tx, 0))
	var west_tiles: Array = []
	for tx in range(4, 8): # local x=4..7 => world x=-28..-25
		west_tiles.append(Vector2i(tx, 0))
	var east_mask := _make_chunk_mask(east_tiles)
	var west_mask := _make_chunk_mask(west_tiles)
	var splitters := { c_east: PackedInt32Array([21 * 256, 128]) }
	var loaded_sq := Vector3(0.0, 0.0, 32.0)
	var reach := 100.0
	var empty_lines := PackedInt64Array()
	var empty_rects := PackedFloat32Array()

	var scenarios := [
		{"name": "built_r32", "cov": Vector3(0.0, 0.0, 32.0), "east_mode": "built", "west_mode": "built"},
		{"name": "built_r21", "cov": Vector3(0.0, 0.0, 21.0), "east_mode": "built", "west_mode": "built"},
		{"name": "built_r32_regrow", "cov": Vector3(0.0, 0.0, 32.0), "east_mode": "built", "west_mode": "built"},
		{"name": "east_held_r21", "cov": Vector3(0.0, 0.0, 21.0), "east_mode": "held", "west_mode": "built"},
		{"name": "east_unbuilt_r21", "cov": Vector3(0.0, 0.0, 21.0), "east_mode": "unbuilt", "west_mode": "built"},
		{"name": "west_held_r21", "cov": Vector3(0.0, 0.0, 21.0), "east_mode": "built", "west_mode": "held"},
		{"name": "west_unbuilt_r21", "cov": Vector3(0.0, 0.0, 21.0), "east_mode": "built", "west_mode": "unbuilt"},
		{"name": "walk_east_unbuilt", "cov": Vector3(-6.0, 0.0, 21.0), "east_mode": "unbuilt", "west_mode": "built"},
		{"name": "walk_west_held", "cov": Vector3(6.0, 0.0, 21.0), "east_mode": "built", "west_mode": "held"},
	]

	var seam_bad := 0
	var first_seam_msg := ""
	var has_seam_api := nat.has_method("set_seam_hold_state")
	for sc_v: Variant in scenarios:
		var sc: Dictionary = sc_v as Dictionary
		var sname: String = str(sc["name"])
		var cov: Vector3 = sc["cov"] as Vector3
		var emode: String = str(sc["east_mode"])
		var wmode: String = str(sc["west_mode"])

		var tile_masks := {}
		var chunk_nodes := {}
		var held := {}
		var ready_arr := PackedInt32Array()
		if emode != "unbuilt":
			tile_masks[c_east] = east_mask
			chunk_nodes[c_east] = n_east
			if emode == "held":
				held[c_east] = true
			else:
				ready_arr.append_array([c_east.x, c_east.y])
		if wmode != "unbuilt":
			tile_masks[c_west] = west_mask
			chunk_nodes[c_west] = n_west
			if wmode == "held":
				held[c_west] = true
			else:
				ready_arr.append_array([c_west.x, c_west.y])

		var fmask: PackedByteArray = wires.call("compose_far_mask", tile_masks, splitters, chunk_nodes, held, cov, reach)
		nat.call("set_draw_square", cov.x, cov.y, cov.z)
		if has_seam_api:
			nat.call("set_seam_hold_state", loaded_sq, ready_arr)
		nat.call("gpu_frame", empty_lines, 100.0, false, 0)
		var tp: Array = nat.call("truth_points", empty_rects)

		var east_line_drawn := _count_truth_pts_in_x(tp, 25.2, 28.0) > 0
		var west_line_drawn := _count_truth_pts_in_x(tp, -28.0, -24.0) > 0
		var straddle_drawn := _count_truth_pts_in_x(tp, 18.0, 24.9) > 0

		# Check tile ownership across Line 1 (x=25..27), Line 2 (x=-28..-25), Line 3 (x=18..24)
		for tx in [25, 26, 27]:
			var in_loaded := absf(float(tx) + 0.5 - loaded_sq.x) <= loaded_sq.z
			if not in_loaded:
				continue
			var adx := absf(float(tx) + 0.5 - cov.x)
			var ady := absf(0.5 - cov.y)
			var far_own := (emode == "built") and maxf(adx, ady) >= cov.z and sqrt(adx * adx + ady * ady) <= reach
			var near_own := east_line_drawn and not _v2_far_owns_cpu(fmask, cov, reach, tx, 0)
			if int(near_own) + int(far_own) != 1:
				seam_bad += 1
				if first_seam_msg == "":
					first_seam_msg = "%s east tx=%d near=%s(drawn=%s) far=%s" % [sname, tx, near_own, east_line_drawn, far_own]
		for tx in [-28, -27, -26, -25]:
			var adx := absf(float(tx) + 0.5 - cov.x)
			var ady := absf(0.5 - cov.y)
			var far_own := (wmode == "built") and maxf(adx, ady) >= cov.z and sqrt(adx * adx + ady * ady) <= reach
			var near_own := west_line_drawn and not _v2_far_owns_cpu(fmask, cov, reach, tx, 0)
			if int(near_own) + int(far_own) != 1:
				seam_bad += 1
				if first_seam_msg == "":
					first_seam_msg = "%s west tx=%d near=%s(drawn=%s) far=%s" % [sname, tx, near_own, west_line_drawn, far_own]
		# Splitter at (21.0, 0.5) straddling r=21: verify uniform binary ownership across tx=20 and tx=21
		var sp_adx := absf(21.0 - cov.x)
		var sp_ady := absf(0.5 - cov.y)
		var sp_far := (emode == "built") and maxf(sp_adx, sp_ady) >= cov.z and sqrt(sp_adx * sp_adx + sp_ady * sp_ady) <= reach
		for tx in [20, 21]:
			var near_own := straddle_drawn and not _v2_far_owns_cpu(fmask, cov, reach, tx, 0)
			if int(near_own) + int(sp_far) != 1:
				seam_bad += 1
				if first_seam_msg == "":
					first_seam_msg = "%s splitter tx=%d near=%s far=%s" % [sname, tx, near_own, sp_far]

	n_east.free()
	n_west.free()
	_ok(seam_bad == 0,
		"seam-ownership: single owner (count==1) across built/held/unbuilt [21,32) shrink+grow (bad=%d %s)" % [seam_bad, first_seam_msg])


func _test_pipe1_delayed_worker_dt0() -> void:
	# Wave 2A: mirrors 06_bus_walk_v2 dt0=27 repeated-tick frames while a worker job stalls/stays unapplied.
	var pieces := PackedInt64Array()
	var metas := PackedInt64Array()
	var items := PackedInt64Array()
	pieces.append_array(_chain([98500], [2048], 0, END_DEAD))
	metas.append_array(_metas([98500], [2048], -2.0, 0.0))
	var pka := _packed(10, 6, 985000)
	items.append_array(_items_at_places(pka[0], pka[1], [98500], [2048], 1, 1))
	pieces.append_array(_chain([98600], [2048], 0, END_DEAD))
	metas.append_array(_metas([98600], [2048], 26.0, 0.0))
	var pkb := _packed(10, 6, 986000)
	items.append_array(_items_at_places(pkb[0], pkb[1], [98600], [2048], 1, 1))

	var e := _build_engine(pieces, items, 100, 64)
	var draw_node := BeltLinesDraw.new()
	draw_node.mode = "gpu"
	draw_node.frame_thread = true
	draw_node.frame_nowait = true
	draw_node.set_pipe_depth(1)
	root.add_child(draw_node)
	draw_node.native.call("set_gpu_shadow_on", false)
	draw_node.native.call("set_back_hold", false)
	draw_node.native.call("set_ease", false)
	draw_node.attach(e)
	draw_node.set_pieces(metas)
	draw_node.set_height(0.1)
	draw_node.set_env(false, Vector3(0.0, 0.1, 0.0), false, false, Vector3.ZERO, 0.0)
	draw_node._cards.begin()
	draw_node._cards.prepare(1)

	var sq_a := Vector3(-4.0, 0.0, 12.0)
	var sq_b := Vector3(22.0, 0.0, 12.0)
	var empty_lines := PackedInt64Array()
	var empty_rects := PackedFloat32Array()

	draw_node.native.call("capture")
	draw_node.native.call("set_draw_square", sq_a.x, sq_a.y, sq_a.z)
	draw_node.native.call("gpu_worker_submit", empty_lines, 100.0, false, 0, sq_a)
	draw_node.native.call("gpu_worker_wait")
	draw_node._apply_staged_gpu(true, null, {"want_mv": false, "mv_band": 0}, 0, 100.0, sq_a)
	_ok((draw_node.get_presented_square()) == sq_a and is_equal_approx(draw_node.get_presented_tick(), 100.0),
		"pipe1-dt0: initial generation presented cleanly (t=100, sq_A)")

	# Submit J_2 at identical tick t=100.0 (dt=0) with sq_B, let worker complete without applying.
	draw_node.native.call("set_draw_square", sq_b.x, sq_b.y, sq_b.z)
	draw_node.native.call("gpu_worker_submit", empty_lines, 100.0, false, 0, sq_b)
	draw_node.native.call("gpu_worker_wait")
	var dt0_bad := 0
	var dt0_msg := ""
	for f in 27:
		var psq := draw_node.get_presented_square()
		var pt := draw_node.get_presented_tick()
		var tp := draw_node.truth_points(empty_rects)
		var na := _count_truth_pts_in_x(tp, -12.0, 0.0)
		var nb := _count_truth_pts_in_x(tp, 16.0, 28.0)
		if psq != sq_a or not is_equal_approx(pt, 100.0) or na != 6 or nb != 0:
			dt0_bad += 1
			if dt0_msg == "":
				dt0_msg = "f=%d psq=%s pt=%s na=%d nb=%d" % [f, psq, pt, na, nb]
	_ok(dt0_bad == 0,
		"pipe1-dt0: 27 repeated t=100 frames remain strictly coherent with presented J_1 (bad=%d %s)" % [dt0_bad, dt0_msg])

	# Apply J_2 and confirm clean recovery to sq_B with zero drops/duplicates
	draw_node._apply_staged_gpu(true, null, {"want_mv": false, "mv_band": 0}, 0, 100.0, sq_b)
	var tp_after := draw_node.truth_points(empty_rects)
	var na_after := _count_truth_pts_in_x(tp_after, -12.0, 0.0)
	var nb_after := _count_truth_pts_in_x(tp_after, 16.0, 28.0)
	_ok(draw_node.get_presented_square() == sq_b and na_after == 0 and nb_after == 6,
		"pipe1-dt0: clean recovery after J_2 applied (na=%d nb=%d, want 0,6)" % [na_after, nb_after])

	draw_node.queue_free()


func _mv_uid_extract_instances(gpu: RefCounted, res: Dictionary, want_item: int) -> Dictionary:
	var out := {}
	for mk_v: Variant in (res.get("mv_kinds", []) as Array):
		var mk: Array = mk_v as Array
		var key: int = int(mk[0])
		var n: int = int(mk[1])
		if n <= 0 or (key % 100000) != want_item:
			continue
		var buf: PackedFloat32Array = gpu.call("gpu_mv_buf", key)
		if buf.size() < n * 16:
			continue
		for oi in n:
			var b: int = oi * 16
			out[oi] = [float(buf[b + 3]), float(buf[b + 7]), float(buf[b + 11]), float(buf[b + 15])]
	return out


func _mv_uid_eval_pos(gpu: RefCounted, clk: float) -> Dictionary:
	var a: PackedFloat64Array = gpu.call("gpu_eval_items_at", clk, PackedInt64Array())
	var out := {}
	for i in range(0, a.size(), 7):
		if int(a[i + 6]) != 0:
			out[int(a[i])] = Vector3(float(a[i + 3]), float(a[i + 4]), float(a[i + 5]))
	return out


func _mv_uid_match(mv_map: Dictionary, uid_pos: Dictionary) -> Dictionary:
	var oi_to_uid := {}
	for oi_v: Variant in mv_map:
		var oi: int = int(oi_v)
		var arr: Array = mv_map[oi] as Array
		if float(arr[3]) > 0.0:
			continue
		var mp := Vector3(float(arr[0]), float(arr[1]), float(arr[2]))
		var best_uid := -1
		var best_d := 0.05
		for uid_v: Variant in uid_pos:
			var p: Vector3 = uid_pos[uid_v] as Vector3
			var d: float = p.distance_to(mp)
			if d < best_d:
				best_d = d
				best_uid = int(uid_v)
		if best_uid >= 0:
			oi_to_uid[oi] = best_uid
	return oi_to_uid


func _run_mv_uid_reorder_case(n_items: int, free_front_n: int, want_compact: bool, ug_mid: bool, mv_uid_on: bool, mv_fast_on: bool) -> Dictionary:
	var pk0 := 91000
	var length := maxi(4096, n_items * GAP + 1024)
	var pieces := PackedInt64Array()
	var metas := PackedInt64Array()
	if ug_mid:
		pieces.append_array([
			91000, 2048, 8, -1, END_DEAD, SH_STRAIGHT,
			91001, 512, 8, 91000, END_DEAD, SH_HIDDEN,
			91002, 2048, 8, 91001, END_DEAD, SH_STRAIGHT,
		])
		metas.append_array([
			91000, K_STRAIGHT, 2048, 8, 0, 0, -1024, 0, -2048, 0,
			91001, K_UG_HIDDEN, 512, 8, -2048, 0, -2304, 0, -2560, 0,
			91002, K_STRAIGHT, 2048, 8, -2560, 0, -3584, 0, -4608, 0,
		])
	else:
		pieces.append_array([pk0, length, 8, -1, END_DEAD, SH_STRAIGHT])
		metas.append_array([pk0, K_STRAIGHT, length, 8, 0, 0, roundi(-length * 0.5), 0, roundi(-length), 0])

	var items := PackedInt64Array()
	var uids: Array = []
	if ug_mid:
		for i in 6:
			uids.append(60000 + i)
			items.append_array([91000, 1024 + i * GAP, 60000 + i, 1, 1])
		for j in 10:
			uids.append(60006 + j)
			items.append_array([91002, 16 + j * GAP, 60006 + j, 1, 1])
	else:
		for i in n_items:
			uids.append(60000 + i)
			items.append_array([pk0, 256 + i * GAP, 60000 + i, 1, 1])

	var e: RefCounted = _build_engine(pieces, items, 100)
	var gpu: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	gpu.call("set_draw_snap", true)
	gpu.call("set_gpu_snap", true)
	gpu.call("set_gpu_smooth_exact", true)
	gpu.call("set_gpu_mode", true)
	gpu.call("set_gpu_mv_fast", mv_fast_on)
	gpu.call("set_gpu_mv_uid", mv_uid_on)
	gpu.call("set_gpu_compact_tight", want_compact)
	gpu.call("set_back_hold", false)
	gpu.call("set_ease", false)
	gpu.call("attach", e)
	gpu.call("set_pieces", metas)
	gpu.call("set_height", 0.1)
	gpu.call("set_view", -200.0, -50.0, 200.0, 50.0)
	gpu.call("capture")
	e.call("step_to", 104)
	gpu.call("capture")

	var res_prev: Dictionary = gpu.call("gpu_frame", PackedInt64Array(), 102.0, true, 0)
	var mv_prev: Dictionary = _mv_uid_extract_instances(gpu, res_prev, 1)
	var prev_oi_uid: Dictionary = _mv_uid_match(mv_prev, _mv_uid_eval_pos(gpu, 102.0))
	var prev_uid_oi := {}
	for oi_v: Variant in prev_oi_uid:
		prev_uid_oi[int(prev_oi_uid[oi_v])] = int(oi_v)

	var cur_tick := 104
	if free_front_n > 0:
		for k in free_front_n:
			e.call("take", cur_tick, int(uids[k]), pk0)
		cur_tick += 2
		e.call("step_to", cur_tick)
		gpu.call("capture")

	var max_frames := 35 if want_compact else (40 if ug_mid else 12)
	var res_cur: Dictionary = {}
	var mv_cur := {}
	var eval_clk := 103.0
	for fi in max_frames:
		var t_step := 104 + fi + 1
		if t_step > cur_tick:
			e.call("step_to", t_step)
			gpu.call("capture")
		eval_clk = float(t_step - 2)
		res_cur = gpu.call("gpu_frame", PackedInt64Array(), eval_clk, true, 0)
		mv_cur = _mv_uid_extract_instances(gpu, res_cur, 1)
		if want_compact and fi >= 32:
			break
		if not want_compact and not ug_mid and fi >= 1:
			break
		if ug_mid:
			var live_cur := 0
			for oi_v: Variant in mv_cur:
				if float((mv_cur[oi_v] as Array)[3]) < 0.0:
					live_cur += 1
			var live_prev := 0
			for oi_v: Variant in mv_prev:
				if float((mv_prev[oi_v] as Array)[3]) < 0.0:
					live_prev += 1
			if live_cur < live_prev:
				break
			mv_prev = mv_cur
			prev_oi_uid = _mv_uid_match(mv_prev, _mv_uid_eval_pos(gpu, eval_clk))
			prev_uid_oi.clear()
			for oi_v: Variant in prev_oi_uid:
				prev_uid_oi[int(prev_oi_uid[oi_v])] = int(oi_v)

	var cur_oi_uid: Dictionary = _mv_uid_match(mv_cur, _mv_uid_eval_pos(gpu, eval_clk))
	var surviving := 0
	var mismatch := 0
	var max_err := 0.0
	var tombstones := 0
	for oi_v: Variant in mv_cur:
		if float((mv_cur[oi_v] as Array)[3]) > 0.0:
			tombstones += 1
	for oi_v: Variant in cur_oi_uid:
		var oi: int = int(oi_v)
		var uid: int = int(cur_oi_uid[oi])
		if not prev_uid_oi.has(uid):
			continue
		var poi: int = int(prev_uid_oi[uid])
		surviving += 1
		if mv_prev.has(oi) and mv_prev.has(poi):
			var a: Array = mv_prev[oi] as Array
			var b: Array = mv_prev[poi] as Array
			var err := Vector3(float(a[0]) - float(b[0]), float(a[1]) - float(b[1]), float(a[2]) - float(b[2])).length()
			max_err = maxf(max_err, err)
			if poi != oi and err > 1e-4:
				mismatch += 1
	var cur_buf: PackedFloat32Array = gpu.call("gpu_mv_buf", 1)
	var prev_buf: PackedFloat32Array = gpu.call("gpu_mv_prev_buf", 1)
	return {
		"surviving": surviving,
		"mismatch": mismatch,
		"max_err": max_err,
		"tombstones": tombstones,
		"cur_buf": cur_buf,
		"prev_buf": prev_buf,
		"mv_n": mv_cur.size(),
		"gpu": gpu,
		"eng": e,
		"eval_clk": eval_clk,
		"cur_tick": max_frames,
	}


func _test_gpu_mv_uid_reorder_and_prev_buf() -> void:
	var probe: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	_ok(probe.has_method("get_gpu_mv_uid") and bool(probe.call("get_gpu_mv_uid")),
		"mv-uid: BeltLinesDrawNative.gpu_mv_uid defaults true")
	_ok(probe.has_method("gpu_mv_prev_buf"),
		"mv-uid: BeltLinesDrawNative exposes gpu_mv_prev_buf")

	for mv_fast_on: bool in [true, false]:
		var tag := "fast" if mv_fast_on else "slow"
		var r1 := _run_mv_uid_reorder_case(16, 1, false, false, true, mv_fast_on)
		_ok(int(r1["surviving"]) == 15 and int(r1["mismatch"]) == 0 and float(r1["max_err"]) <= 1e-4 and int(r1["tombstones"]) == 1,
			"mv-uid [%s] R1 free: surviving=%d mismatch=%d max_err=%.4f tombstones=%d" % [
				tag, int(r1["surviving"]), int(r1["mismatch"]), float(r1["max_err"]), int(r1["tombstones"])])
		var r2 := _run_mv_uid_reorder_case(100, 40, true, false, true, mv_fast_on)
		_ok(int(r2["surviving"]) == 60 and int(r2["mismatch"]) == 0 and float(r2["max_err"]) <= 1e-4 and int(r2["tombstones"]) == 40,
			"mv-uid [%s] R2 compact: surviving=%d mismatch=%d max_err=%.4f tombstones=%d" % [
				tag, int(r2["surviving"]), int(r2["mismatch"]), float(r2["max_err"]), int(r2["tombstones"])])
		var r3 := _run_mv_uid_reorder_case(16, 0, false, true, true, mv_fast_on)
		_ok(int(r3["surviving"]) == 15 and int(r3["mismatch"]) == 0 and float(r3["max_err"]) <= 1e-4 and int(r3["tombstones"]) >= 1,
			"mv-uid [%s] R3 ug-hide: surviving=%d mismatch=%d max_err=%.4f tombstones=%d" % [
				tag, int(r3["surviving"]), int(r3["mismatch"]), float(r3["max_err"]), int(r3["tombstones"])])

	# Verify =off still reproduces old dense-shift behavior
	var r1_off := _run_mv_uid_reorder_case(16, 1, false, false, false, true)
	_ok(int(r1_off["mismatch"]) == 15 and int(r1_off["tombstones"]) == 0,
		"mv-uid=off R1 reproduces dense-shift mismatch=%d tombstones=%d" % [int(r1_off["mismatch"]), int(r1_off["tombstones"])])

	# Verify newly spawned UID gets prev == curr (0 velocity) in gpu_mv_prev_buf while surviving UIDs retain old prev
	var p_sp := _chain([91500], [4096], 8, END_DEAD)
	var m_sp := _metas([91500], [4096], 0.0, 0.0)
	var pk_sp := _packed(256, 8, 65000)
	var e_sp: RefCounted = _build_engine(p_sp, _items_at_places(pk_sp[0], pk_sp[1], [91500], [4096], 1, 1), 100)
	var g_sp: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	g_sp.call("set_draw_snap", true)
	g_sp.call("set_gpu_snap", true)
	g_sp.call("set_gpu_smooth_exact", true)
	g_sp.call("set_gpu_mode", true)
	g_sp.call("set_gpu_mv_uid", true)
	g_sp.call("set_back_hold", false)
	g_sp.call("set_ease", false)
	g_sp.call("attach", e_sp)
	g_sp.call("set_pieces", m_sp)
	g_sp.call("set_height", 0.1)
	g_sp.call("capture")
	e_sp.call("step_to", 104)
	g_sp.call("capture")
	g_sp.call("gpu_frame", PackedInt64Array(), 101.0, true, 0)
	var f1_cur: PackedFloat32Array = g_sp.call("gpu_mv_buf", 1)
	# Take front item (65000, oi=0) and put a new item far away (65100) on tick 104
	e_sp.call("take", 104, 65000, 91500)
	e_sp.call("step_to", 106)
	g_sp.call("capture")
	g_sp.call("gpu_frame", PackedInt64Array(), 104.5, true, 0) # frame F: oi=0 tombstoned
	var f2_cur: PackedFloat32Array = g_sp.call("gpu_mv_buf", 1)
	var f2_oi0_hidden := float(f2_cur[15]) > 0.0
	e_sp.call("put", 106, 91500, 2048, 65100, 1, 1)
	e_sp.call("step_to", 108)
	g_sp.call("capture")
	g_sp.call("gpu_frame", PackedInt64Array(), 106.5, true, 0) # frame F+1: new item 65100 reuses ready oi=0
	var f3_cur: PackedFloat32Array = g_sp.call("gpu_mv_buf", 1)
	var f3_prev: PackedFloat32Array = g_sp.call("gpu_mv_prev_buf", 1)
	var new_prev_eq_curr := is_equal_approx(f3_cur[3], f3_prev[3]) and is_equal_approx(f3_cur[11], f3_prev[11]) and float(f3_cur[15]) < 0.0
	var surv_prev_matches_f2 := is_equal_approx(f3_prev[16 + 3], f2_cur[16 + 3]) and not is_equal_approx(f3_cur[16 + 3], f3_prev[16 + 3])
	_ok(f1_cur.size() > 0 and f2_oi0_hidden and new_prev_eq_curr and surv_prev_matches_f2,
		"mv-uid: spawn gets prev==curr (zero MV) & survivor keeps f2 prev (tomb=%s new0=%s surv=%s)" % [
			f2_oi0_hidden, new_prev_eq_curr, surv_prev_matches_f2])


class _MockSeamLanes extends Node:
	var _held := {}
	var _chunks := {}
	func built_chunks() -> Dictionary:
		var out := {}
		for ck: Variant in _chunks:
			out[ck] = true
		return out


class _MockSeamDraw extends Node:
	var seam_hold := true
	var calls := 0
	var last_ready := PackedInt32Array()
	func set_seam_hold_state(_outer_sq: Vector3, ready: PackedInt32Array) -> void:
		calls += 1
		last_ready = ready.duplicate()
	func clear_seam_hold_state() -> void:
		calls += 1
		last_ready = PackedInt32Array()


func _test_seam_hold_vis_cache() -> void:
	var bi := BeltItems.new()
	var lanes := _MockSeamLanes.new()
	var c0 := Node3D.new()
	var c1 := Node3D.new()
	c0.visible = true
	c1.visible = false
	lanes._chunks[Vector2i(0, 0)] = c0
	lanes._chunks[Vector2i(1, 0)] = c1
	var draw := _MockSeamDraw.new()
	bi.lanes = lanes
	bi.set("_v2_draw", draw)
	var sq := Vector3(0.0, 0.0, 32.0)

	bi.call("_v2_sync_seam_hold", sq)
	var r1 := draw.last_ready.duplicate()
	var c_1 := draw.calls
	# Flip c0 true->false and c1 false->true simultaneously (same visible count=1!)
	c0.visible = false
	c1.visible = true
	bi.call("_v2_sync_seam_hold", sq)
	var r2 := draw.last_ready.duplicate()
	var c_2 := draw.calls
	# Steady frame with no change must hit cache (no extra set_seam_hold_state call)
	bi.call("_v2_sync_seam_hold", sq)
	var c_3 := draw.calls
	# Hide c1 as well -> ready drops to empty
	c1.visible = false
	bi.call("_v2_sync_seam_hold", sq)
	var r4 := draw.last_ready.duplicate()
	var c_4 := draw.calls

	c0.free()
	c1.free()
	lanes.free()
	draw.free()
	bi.free()
	_ok(r1 == PackedInt32Array([0, 0]) and r2 == PackedInt32Array([1, 0]) and r4.is_empty()
			and c_1 == 1 and c_2 == 2 and c_3 == 2 and c_4 == 3,
		"seam-hold vis-cache: r1=%s r2=%s r4=%s calls=%d,%d,%d,%d" % [r1, r2, r4, c_1, c_2, c_3, c_4])
