extends SceneTree
## Bit-for-bit parity & micro-benchmark verification for Row 2.5 (--native-main-trim):
##   Target 1: ItemCards.draw / draw_flat / put_mv / put_records + InserterPoseNative.pack_held_flat / fill_native_mmis
##   Target 2: World models_poll waiting/placeholder index + _update_lod_bands / WorldBridgeHotNative.select_lod_updates
##   Target 3: Anim._process chunk grid sweep (Mode A registered & Mode B grid scan) + look-timer + behind_cull + Turrets part cache
##
## Run:
##   godot --headless --audio-driver Dummy --path client --log-file <abs> -s res://tests/main_trim_native_test.gd

const ItemCards := preload("res://scripts/world/item_cards.gd")
const Arms := preload("res://scripts/world/inserter_arms.gd")
const ChunkView := preload("res://scripts/world/chunk_view.gd")
const ModelLods := preload("res://scripts/world/model_lods.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const ViewAhead := preload("res://scripts/world/view_ahead.gd")
const ZoomLod := preload("res://scripts/world/zoom_lod.gd")
const Anim := preload("res://scripts/world/anim.gd")
const Turrets := preload("res://scripts/world/turrets.gd")
const BehindCull := preload("res://scripts/world/behind_cull.gd")
const ViewPriority := preload("res://scripts/world/view_priority.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const Switches := preload("res://scripts/switches.gd")
const FrameBudget := preload("res://scripts/world/frame_budget.gd")

var WorldMirror: Script
var _checks := 0
var _fails := 0


func _check(ok: bool, msg: String) -> void:
	_checks += 1
	if not ok:
		_fails += 1
		if _fails <= 30:
			print("FAIL: %s" % msg)


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	if not NativeLibrary.ensure():
		print("main_trim_native_test: native library missing")
		quit(1)
		return
	WorldMirror = load("res://scripts/world/world.gd")
	var orig_ic := ItemCards.native_main_trim
	var orig_arms := Arms.native_main_trim
	var orig_world: bool = bool(WorldMirror.get("native_main_trim"))
	var orig_cv := ChunkView.native_main_trim
	var orig_anim := Anim.native_main_trim
	var orig_tur := Turrets.native_main_trim
	var orig_tight := ViewPriority.tight_cull
	var orig_shared := FrameBudget.shared

	_check(Switches.REGISTRY.has("--native-main-trim") and bool(Switches.REGISTRY["--native-main-trim"]),
		"--native-main-trim registered with default on")

	_test_target1_item_cards_draw_and_flat()
	_test_target1_item_cards_edge_cases()
	_test_target1_put_mv_and_put_records()
	_test_target1_put_mv_and_records_edge_cases()
	_test_target1_inserter_flat_and_fill()
	_test_target1_inserter_edge_cases()
	_test_target2_models_poll_waiting_index()
	_test_target2_lod_bands_parity_and_bench()
	_test_target2_lod_edge_cases()
	_test_lod_after_cut_and_direct_paths()
	_test_target3_anim_sweep_and_turrets_cache()
	_test_target3_anim_and_turrets_edge_cases()
	_test_anim_look_timer_reregister()

	ItemCards.native_main_trim = orig_ic
	Arms.native_main_trim = orig_arms
	WorldMirror.native_main_trim = orig_world
	ChunkView.native_main_trim = orig_cv
	Anim.native_main_trim = orig_anim
	Turrets.native_main_trim = orig_tur
	ViewPriority.tight_cull = orig_tight
	FrameBudget.shared = orig_shared
	ChunkView.zoom_guard_on = false
	ViewAhead.reset()

	print("main_trim_native_test: %d checks, %d failures" % [_checks, _fails])
	quit(1 if _fails > 0 else 0)


func _make_cards() -> Node3D:
	var c := ItemCards.new()
	c.use_models = false
	root.add_child(c)
	return c


func _compare_cards_draw(a: Node3D, b: Node3D, kind_ids: Array, label: String) -> void:
	var bufs_a: Dictionary = a._buffers
	var bufs_b: Dictionary = b._buffers
	for kid_v in kind_ids:
		var kid := int(kid_v)
		var ma: MultiMeshInstance3D = a._kinds.get(kid)
		var mb: MultiMeshInstance3D = b._kinds.get(kid)
		if ma == null and mb == null:
			continue
		if ma == null or mb == null:
			_check(false, "%s: kind %d presence mismatch" % [label, kid])
			return
		var va := ma.multimesh.visible_instance_count
		var vb := mb.multimesh.visible_instance_count
		if va != vb:
			_check(false, "%s: kind %d vis %d vs %d" % [label, kid, va, vb])
			return
		if va > 0:
			var ba: PackedFloat32Array = bufs_a.get(kid, PackedFloat32Array())
			var bb: PackedFloat32Array = bufs_b.get(kid, PackedFloat32Array())
			var need := va * ItemCards.STRIDE
			if ba.size() < need or bb.size() < need:
				_check(false, "%s: kind %d buf size %d vs %d (need %d)" % [label, kid, ba.size(), bb.size(), need])
				return
			var max_d := 0.0
			for i in need:
				var d := absf(ba[i] - bb[i])
				if d > max_d:
					max_d = d
			if max_d != 0.0:
				_check(false, "%s: kind %d buffer diff %.8f" % [label, kid, max_d])
				return
	_check(true, "%s: bit-for-bit parity" % label)


func _test_target1_item_cards_draw_and_flat() -> void:
	var a := _make_cards()
	var b := _make_cards()
	var c_flat := _make_cards()
	var rng := RandomNumberGenerator.new()
	rng.seed = 202501
	var all_kinds: Array = []
	for i in 24:
		all_kinds.append(10 + i)

	# Pre-populate custom lifts on half the kinds to verify lift parity + set_draw_kind_lift updates.
	for kid_v in all_kinds:
		var kid := int(kid_v)
		var lift_v := Vector3(0.0, 0.04 if (kid % 2 == 0) else 0.0, 0.0)
		for cards: Node3D in [a, b, c_flat]:
			cards.prepare(kid)
			cards._lift[kid] = lift_v
			if cards._fast != null:
				cards._fast.set_draw_kind_lift(kid, lift_v)

	# Multi-frame parity across growth, shrinkage, disappearance, missing yaws, and late lift changes.
	for f in 20:
		if f == 10:
			for cards: Node3D in [a, b, c_flat]:
				cards._lift[12] = Vector3(0.0, 0.11, 0.0)
				if cards._fast != null:
					cards._fast.set_draw_kind_lift(12, Vector3(0.0, 0.11, 0.0))
		var groups := {}
		var yaws := {}
		var flat_keys := PackedInt64Array()
		var flat_counts := PackedInt32Array()
		var flat_pos := PackedVector3Array()
		var flat_yaws := PackedFloat32Array()
		for kid_v in all_kinds:
			var kid := int(kid_v)
			if (kid + f) % 5 == 0:
				continue  # absent kind -> must hide
			var cnt := 0 if ((kid + f) % 7 == 0) else (1 + ((kid * 13 + f * 7) % 35))
			var pa: Array = []
			var ya: Array = []
			pa.resize(cnt)
			ya.resize(cnt)
			flat_keys.append(kid)
			flat_counts.append(cnt)
			for j in cnt:
				var p := Vector3(rng.randf_range(-50.0, 50.0), rng.randf_range(0.0, 2.0), rng.randf_range(-50.0, 50.0))
				var y := rng.randf_range(-PI, PI) if (kid % 3 != 0) else 0.0
				pa[j] = p
				ya[j] = y
				flat_pos.append(p)
				flat_yaws.append(y)
			groups[kid] = pa
			if kid % 3 != 0:
				yaws[kid] = ya
		ItemCards.native_main_trim = true
		a.draw(groups, yaws)
		c_flat.draw_flat(flat_keys, flat_counts, flat_pos, flat_yaws)
		ItemCards.native_main_trim = false
		b.draw(groups, yaws)
		if f == 0 or f == 9 or f == 10 or f == 19:
			_compare_cards_draw(a, b, all_kinds, "ItemCards.draw frame %d" % f)
			_compare_cards_draw(c_flat, b, all_kinds, "ItemCards.draw_flat frame %d" % f)

	# Micro-benchmark: 200 steady frames x 24 kinds x 32 items.
	var bg := {}
	var by := {}
	var bfk := PackedInt64Array()
	var bfc := PackedInt32Array()
	var bfp := PackedVector3Array()
	var bfy := PackedFloat32Array()
	for kid_v in all_kinds:
		var kid := int(kid_v)
		var pa: Array = []
		var ya: Array = []
		bfk.append(kid)
		bfc.append(32)
		for j in 32:
			var p := Vector3(float(kid), 0.25, float(j))
			var y := 0.1 * float(j)
			pa.append(p)
			ya.append(y)
			bfp.append(p)
			bfy.append(y)
		bg[kid] = pa
		by[kid] = ya
	var bench_frames := 200
	ItemCards.native_main_trim = false
	var t0 := Time.get_ticks_usec()
	for _f in bench_frames:
		b.draw(bg, by)
	var us_old := Time.get_ticks_usec() - t0

	ItemCards.native_main_trim = true
	t0 = Time.get_ticks_usec()
	for _f in bench_frames:
		a.draw(bg, by)
	var us_new_draw := Time.get_ticks_usec() - t0

	t0 = Time.get_ticks_usec()
	for _f in bench_frames:
		c_flat.draw_flat(bfk, bfc, bfp, bfy)
	var us_new_flat := Time.get_ticks_usec() - t0
	print("[bench] Target 1A ItemCards (24x32 items, %d frames): legacy draw=%.3f ms (%.1f us/f), native draw=%.3f ms (%.1f us/f, %.2fx), native draw_flat=%.3f ms (%.1f us/f, %.2fx)" % [
		bench_frames, us_old / 1000.0, float(us_old) / bench_frames,
		us_new_draw / 1000.0, float(us_new_draw) / bench_frames, float(us_old) / maxf(float(us_new_draw), 1.0),
		us_new_flat / 1000.0, float(us_new_flat) / bench_frames, float(us_old) / maxf(float(us_new_flat), 1.0)])

	for cards: Node3D in [a, b, c_flat]:
		root.remove_child(cards)
		cards.free()


func _test_target1_put_mv_and_put_records() -> void:
	var a := _make_cards()
	var b := _make_cards()
	for c: Node3D in [a, b]:
		c.mv_mode = true
		c.mv_buf_getter = func(_id: int) -> PackedFloat32Array: return PackedFloat32Array()
	var bounds := AABB(Vector3(-32, -4, -32), Vector3(64, 16, 64))
	var bounds2 := AABB(Vector3(-64, -4, -64), Vector3(128, 16, 128))
	var cap := 128
	var buf1 := PackedFloat32Array()
	buf1.resize(cap * ItemCards.STRIDE)
	for i in buf1.size():
		buf1[i] = float(i % 16) * 0.5
	var buf2 := buf1.duplicate()
	buf2[3] = 99.25

	# put_records parity including steady unchanged dedup + set_bounds invalidation
	ItemCards.native_main_trim = true
	a.put_records(31, 0, 20, cap, bounds)
	a.put_records(31, 0, 20, cap, bounds)
	a.set_bounds(bounds2)
	a.put_records(31, 4, 24, cap, bounds2)
	ItemCards.native_main_trim = false
	b.put_records(31, 0, 20, cap, bounds)
	b.put_records(31, 0, 20, cap, bounds)
	b.set_bounds(bounds2)
	b.put_records(31, 4, 24, cap, bounds2)
	var ma_r: MultiMeshInstance3D = a._kinds[31]
	var mb_r: MultiMeshInstance3D = b._kinds[31]
	_check(ma_r.multimesh.visible_instance_count == mb_r.multimesh.visible_instance_count
		and ma_r.multimesh.custom_aabb == mb_r.multimesh.custom_aabb
		and a._record_params[31] == b._record_params[31],
		"put_records + set_bounds parity (on vs off)")

	# put_mv parity: changed = 1, changed = 0 (skip), changed = -1 (hash skip & dirty)
	var steps: Array = [
		[buf1, 20, 1],
		[buf1, 20, 0],
		[buf1, 18, 0],
		[buf2, 18, 1],
		[buf2, 18, -1],
		[buf2, 18, -1],
		[buf1, 22, -1],
		[buf1, 22, 0],
	]
	ItemCards.mv_hash_passes = 0
	var hp_a := 0
	var hp_b := 0
	var rets_a: Array = []
	var rets_b: Array = []
	for s_v in steps:
		var s: Array = s_v
		ItemCards.native_main_trim = true
		ItemCards.mv_hash_passes = 0
		rets_a.append(a.put_mv(31, s[0] as PackedFloat32Array, int(s[1]), cap, bounds2, false, int(s[2])))
		hp_a += ItemCards.mv_hash_passes
		ItemCards.native_main_trim = false
		ItemCards.mv_hash_passes = 0
		rets_b.append(b.put_mv(31, s[0] as PackedFloat32Array, int(s[1]), cap, bounds2, false, int(s[2])))
		hp_b += ItemCards.mv_hash_passes
	_check(a.mv_uploads == b.mv_uploads, "put_mv mv_uploads parity (%d vs %d)" % [a.mv_uploads, b.mv_uploads])
	_check(hp_a == hp_b, "put_mv mv_hash_passes parity (%d vs %d)" % [hp_a, hp_b])
	_check(rets_a == rets_b, "put_mv return values parity (%s vs %s)" % [rets_a, rets_b])
	_check((a._kinds[31] as MultiMeshInstance3D).multimesh.visible_instance_count == (b._kinds[31] as MultiMeshInstance3D).multimesh.visible_instance_count,
		"put_mv final visible_instance_count parity")

	# Micro-benchmark: 500 steady put_mv(changed=0) + put_records(unchanged) calls.
	var n_calls := 500
	ItemCards.native_main_trim = false
	var t0 := Time.get_ticks_usec()
	for _i in n_calls:
		b.put_mv(31, buf1, 22, cap, bounds2, false, 0)
	var us_mv_old := Time.get_ticks_usec() - t0
	ItemCards.native_main_trim = true
	t0 = Time.get_ticks_usec()
	for _i in n_calls:
		a.put_mv(31, buf1, 22, cap, bounds2, false, 0)
	var us_mv_new := Time.get_ticks_usec() - t0
	print("[bench] Target 1B ItemCards.put_mv clean (%d calls): legacy=%.3f ms, native=%.3f ms (%.2fx)" % [
		n_calls, us_mv_old / 1000.0, us_mv_new / 1000.0, float(us_mv_old) / maxf(float(us_mv_new), 1.0)])

	for c: Node3D in [a, b]:
		root.remove_child(c)
		c.free()


func _test_target1_inserter_flat_and_fill() -> void:
	var pn_a: RefCounted = ClassDB.instantiate(&"InserterPoseNative")
	var pn_b: RefCounted = ClassDB.instantiate(&"InserterPoseNative")
	var n_arms := 120
	var hold := PackedFloat64Array()
	hold.resize(n_arms * 12)
	for i in n_arms:
		var sa: int = pn_a.add_arm()
		var sb: int = pn_b.add_arm()
		var unit := 1000 + i
		var placed := PackedFloat32Array([1, 0, 0, 0, 1, 0, 0, 0, 1, float(i), 0, 0])
		pn_a.set_draw(sa, unit, Vector2i.ZERO, true, 3, 0, placed, Color.WHITE, 0.0)
		pn_b.set_draw(sb, unit, Vector2i.ZERO, true, 3, 0, placed, Color.WHITE, 0.0)
		var item_id := 1 + (i % 12)
		var o := i * 12
		hold[o] = float(sa)
		hold[o + 1] = float(i) * 0.13
		hold[o + 2] = float(item_id)
		hold[o + 3] = float(i % 5)
		hold[o + 4] = float(i) * 0.5
		hold[o + 5] = 0.75
		hold[o + 6] = float(i % 10) * 0.5
		hold[o + 7] = float(i) * 0.5 + 0.1
		hold[o + 8] = 0.65
		hold[o + 9] = float(i % 10) * 0.5 - 0.1
		hold[o + 10] = 1.0 if (i % 2 == 0) else 0.0
		hold[o + 11] = float(1 + (i % 4))
	for item_id in range(1, 13):
		pn_a.set_held_variant(item_id, 1)
		pn_b.set_held_variant(item_id, 1)
		pn_a.set_held_key(item_id, 0.07, item_id % 2 == 0)
		pn_b.set_held_key(item_id, 0.07, item_id % 2 == 0)

	var cards_a := _make_cards()
	var cards_b := _make_cards()
	var all_ids: Array = []
	for item_id in range(1, 13):
		all_ids.append(item_id)
		cards_a.prepare(item_id)
		cards_b.prepare(item_id)

	var held_dict := {}
	var held_yaws := {}
	pn_b.pack_held(hold, true, 4, 0.15, ItemCards.PILE_TURN, ItemCards.MAX_YAW, held_dict, held_yaws)
	ItemCards.native_main_trim = false
	cards_b.draw(held_dict, held_yaws)

	var flat_out: Array = pn_a.pack_held_flat(hold, true, 4, 0.15, ItemCards.PILE_TURN, ItemCards.MAX_YAW)
	ItemCards.native_main_trim = true
	cards_a.draw_flat(flat_out[2] as PackedInt64Array, flat_out[3] as PackedInt32Array,
		flat_out[4] as PackedVector3Array, flat_out[5] as PackedFloat32Array)
	_compare_cards_draw(cards_a, cards_b, all_ids, "Inserter pack_held_flat + draw_flat")

	# Test fill_native_mmis vs legacy loop on 24 MultiMeshes (active + untouched)
	var mms_a: Array = []
	var mms_b: Array = []
	for i in 24:
		var m1 := MultiMesh.new()
		m1.transform_format = MultiMesh.TRANSFORM_3D
		m1.use_colors = (i < 4)
		m1.instance_count = 16
		m1.visible_instance_count = 3  # pre-set so untouched ones must zero
		mms_a.append(m1)
		var m2 := MultiMesh.new()
		m2.transform_format = MultiMesh.TRANSFORM_3D
		m2.use_colors = (i < 4)
		m2.instance_count = 16
		m2.visible_instance_count = 3
		mms_b.append(m2)
	var buf_basic := PackedFloat32Array()
	buf_basic.resize(20 * 16)
	for i in buf_basic.size():
		buf_basic[i] = float(i) * 0.125
	var buf_rig := PackedFloat32Array()
	buf_rig.resize(16 * 12)
	for i in buf_rig.size():
		buf_rig[i] = float(i) * 0.25
	var results: Array = [
		[[buf_basic, buf_basic, buf_basic, buf_basic], PackedInt32Array([20, 20, 20, 20])],
		[[buf_rig, buf_rig, buf_rig], PackedInt32Array([10, 0, 10])],
		null,
	]
	var key_mmis_a: Array = [mms_a.slice(0, 4), mms_a.slice(4, 7), mms_a.slice(7, 10)]
	var key_strides := PackedInt32Array([16, 12, 12])
	var grew_a: bool = pn_a.fill_native_mmis(results, key_mmis_a, key_strides, mms_a)

	# Legacy equivalent on mms_b
	var grew_b := false
	var touched_b := {}
	for k in results.size():
		var r: Variant = results[k]
		if r == null:
			continue
		var r_arr := r as Array
		var stride := key_strides[k]
		var start_idx := 0 if k == 0 else (4 if k == 1 else 7)
		var cnt_arr: PackedInt32Array = r_arr[1]
		var buf_arr: Array = r_arr[0]
		for p in cnt_arr.size():
			var mm: MultiMesh = mms_b[start_idx + p]
			touched_b[start_idx + p] = true
			var count := cnt_arr[p]
			if mm.instance_count < count:
				mm.instance_count = maxi(count, maxi(mm.instance_count * 2, 16))
				grew_b = true
			mm.visible_instance_count = count
			if count > 0:
				var b2: PackedFloat32Array = buf_arr[p]
				var need := mm.instance_count * stride
				if b2.size() != need:
					b2.resize(need)
				RenderingServer.multimesh_set_buffer(mm.get_rid(), b2)
	for i in mms_b.size():
		if not touched_b.has(i):
			(mms_b[i] as MultiMesh).visible_instance_count = 0

	var fill_ok := (grew_a == grew_b)
	for i in mms_a.size():
		var ma: MultiMesh = mms_a[i]
		var mb: MultiMesh = mms_b[i]
		if ma.instance_count != mb.instance_count or ma.visible_instance_count != mb.visible_instance_count:
			fill_ok = false
			break
	_check(fill_ok, "InserterPoseNative.fill_native_mmis parity (resize, active counts, untouched zeroing)")

	# Micro-benchmark: 200 frames of pack_held_flat+draw_flat vs pack_held+draw.
	var bench_f := 200
	ItemCards.native_main_trim = false
	var t0 := Time.get_ticks_usec()
	for _f in bench_f:
		held_dict.clear()
		held_yaws.clear()
		pn_b.pack_held(hold, true, 4, 0.15, ItemCards.PILE_TURN, ItemCards.MAX_YAW, held_dict, held_yaws)
		cards_b.draw(held_dict, held_yaws)
	var us_old := Time.get_ticks_usec() - t0
	ItemCards.native_main_trim = true
	t0 = Time.get_ticks_usec()
	for _f in bench_f:
		var fo: Array = pn_a.pack_held_flat(hold, true, 4, 0.15, ItemCards.PILE_TURN, ItemCards.MAX_YAW)
		cards_a.draw_flat(fo[2] as PackedInt64Array, fo[3] as PackedInt32Array,
			fo[4] as PackedVector3Array, fo[5] as PackedFloat32Array)
	var us_new := Time.get_ticks_usec() - t0
	print("[bench] Target 1C Inserter held (%d arms, %d frames): legacy=%.3f ms (%.1f us/f), native=%.3f ms (%.1f us/f, %.2fx)" % [
		n_arms, bench_f, us_old / 1000.0, float(us_old) / bench_f,
		us_new / 1000.0, float(us_new) / bench_f, float(us_old) / maxf(float(us_new), 1.0)])

	for cards: Node3D in [cards_a, cards_b]:
		root.remove_child(cards)
		cards.free()


func _make_world_with_chunks(side: int) -> Node3D:
	var w: Node3D = WorldMirror.new()
	root.add_child(w)
	var half := side / 2
	var have: Array = []
	for cy in range(-half, -half + side):
		for cx in range(-half, -half + side):
			w._spawn_chunk(Vector2i(cx, cy), have)
	return w


func _run_models_poll_step(w: Node3D, models_made: bool, cards_made: bool, pipe_made: bool) -> void:
	if WorldMirror.native_main_trim:
		if models_made or cards_made or pipe_made:
			w._sync_wait_index()
			for c: Vector2i in w._waiting_chunks:
				w._dirty[c] = true
			if cards_made:
				for c: Vector2i in w._placeholder_chunks:
					w._dirty[c] = true
	else:
		if models_made or cards_made:
			for c in w.chunks:
				var cv := w.chunks[c] as ChunkView
				if cv.waiting_models or (cards_made and not cv.placeholder_keys.is_empty()):
					w._dirty[c] = true
		if pipe_made:
			for c in w.chunks:
				if (w.chunks[c] as ChunkView).waiting_models:
					w._dirty[c] = true


func _test_target2_models_poll_waiting_index() -> void:
	var wa := _make_world_with_chunks(20)  # 400 chunks
	var wb := _make_world_with_chunks(20)

	# Set waiting_models and placeholder_keys via external property assignments (like ghosts.gd / ready_mesh)
	var wait_coords: Array[Vector2i] = [Vector2i(-5, -5), Vector2i(0, 0), Vector2i(3, 4), Vector2i(8, -7), Vector2i(-2, 6)]
	var ph_coords: Array[Vector2i] = [Vector2i(-1, 2), Vector2i(0, 0), Vector2i(5, 5), Vector2i(-8, 8)]
	for c in wait_coords:
		(wa.chunks[c] as ChunkView).waiting_models = true
		(wb.chunks[c] as ChunkView).waiting_models = true
	for c in ph_coords:
		(wa.chunks[c] as ChunkView).placeholder_keys = {101: true}
		(wb.chunks[c] as ChunkView).placeholder_keys = {101: true}

	# Case 1: models_made only
	wa._dirty.clear()
	wb._dirty.clear()
	WorldMirror.native_main_trim = true
	_run_models_poll_step(wa, true, false, false)
	WorldMirror.native_main_trim = false
	_run_models_poll_step(wb, true, false, false)
	_check(wa._dirty == wb._dirty and wa._dirty.size() == 5, "models_poll(models_made) dirty set parity")

	# Case 2: cards_made (wakes waiting + placeholder)
	wa._dirty.clear()
	wb._dirty.clear()
	WorldMirror.native_main_trim = true
	_run_models_poll_step(wa, false, true, false)
	WorldMirror.native_main_trim = false
	_run_models_poll_step(wb, false, true, false)
	_check(wa._dirty == wb._dirty and wa._dirty.size() == 8, "models_poll(cards_made) dirty set parity")

	# Case 3: late model arrival clears waiting_models + chunk unload removes waiting chunk
	(wa.chunks[Vector2i(3, 4)] as ChunkView).waiting_models = false
	(wb.chunks[Vector2i(3, 4)] as ChunkView).waiting_models = false
	wa._unload(Vector2i(-5, -5))
	wb._unload(Vector2i(-5, -5))
	wa._dirty.clear()
	wb._dirty.clear()
	WorldMirror.native_main_trim = true
	_run_models_poll_step(wa, false, false, true)
	WorldMirror.native_main_trim = false
	_run_models_poll_step(wb, false, false, true)
	_check(wa._dirty == wb._dirty and wa._dirty.size() == 3 and not wa._dirty.has(Vector2i(-5, -5)),
		"models_poll(pipe_made) after clear + unload parity")

	# Case 4: direct chunk insertion bypassing _spawn_chunk (triggers _sync_wait_index)
	var extra_a := ChunkView.new()
	extra_a.coord = Vector2i(40, 40)
	extra_a.waiting_models = true
	wa.chunks[Vector2i(40, 40)] = extra_a
	var extra_b := ChunkView.new()
	extra_b.coord = Vector2i(40, 40)
	extra_b.waiting_models = true
	wb.chunks[Vector2i(40, 40)] = extra_b
	wa._dirty.clear()
	wb._dirty.clear()
	WorldMirror.native_main_trim = true
	_run_models_poll_step(wa, true, false, false)
	WorldMirror.native_main_trim = false
	_run_models_poll_step(wb, true, false, false)
	_check(wa._dirty == wb._dirty and wa._dirty.has(Vector2i(40, 40)),
		"models_poll direct chunks[] insertion sync fallback parity")
	wa.chunks.erase(Vector2i(40, 40))
	wb.chunks.erase(Vector2i(40, 40))
	extra_a.free()
	extra_b.free()

	# Micro-benchmark: 300 polls over 400 chunks with 3 waiting.
	var polls := 300
	WorldMirror.native_main_trim = false
	var t0 := Time.get_ticks_usec()
	for _p in polls:
		wb._dirty.clear()
		_run_models_poll_step(wb, true, true, true)
	var us_old := Time.get_ticks_usec() - t0
	WorldMirror.native_main_trim = true
	t0 = Time.get_ticks_usec()
	for _p in polls:
		wa._dirty.clear()
		_run_models_poll_step(wa, true, true, true)
	var us_new := Time.get_ticks_usec() - t0
	print("[bench] Target 2A World.models_poll (400 chunks, 3 waiting, %d polls): legacy=%.3f ms (%.1f us/p), native=%.3f ms (%.1f us/p, %.2fx)" % [
		polls, us_old / 1000.0, float(us_old) / polls,
		us_new / 1000.0, float(us_new) / polls, float(us_old) / maxf(float(us_new), 1.0)])

	wa.reset()
	wb.reset()
	root.remove_child(wa)
	root.remove_child(wb)
	wa.free()
	wb.free()


func _make_test_lod_mesh() -> ArrayMesh:
	var am := ArrayMesh.new()
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.add_vertex(Vector3(0, 0, 0))
	st.add_vertex(Vector3(1, 0, 0))
	st.add_vertex(Vector3(0, 1, 0))
	st.commit(am)
	return am


func _populate_lod_world(w: Node3D, models: Array) -> void:
	for c: Vector2i in w.chunks:
		var cv: ChunkView = w.chunks[c]
		var kind_cnt := (absi(c.x * 7 + c.y * 13) % 4)  # 0..3 LOD models per chunk
		for m_i in kind_cnt:
			var model: ArrayMesh = models[m_i % models.size()]
			var mm := MultiMesh.new()
			mm.transform_format = MultiMesh.TRANSFORM_3D
			mm.mesh = model
			mm.instance_count = 4
			var mmi := MultiMeshInstance3D.new()
			mmi.multimesh = mm
			cv.add_child(mmi)
			var ls := ChunkView.LodState.new()
			ls.model = model
			ls.level = 0
			cv._lods[mmi] = ls
		if (c.x + c.y) % 5 == 0:
			cv.visible = false
		cv.lod_snap = true  # avoid cross-fade GPU copies in headless parity check
		w.note_chunk_lod(cv)


func _snapshot_lods(w: Node3D) -> Dictionary:
	var out := {}
	for c: Vector2i in w.chunks:
		var cv: ChunkView = w.chunks[c]
		var lv: Array = []
		for mmi in cv._lods:
			lv.append((cv._lods[mmi] as ChunkView.LodState).level)
		out[c] = lv
	return out


## With `no_deadline` both worlds must agree every frame. Without it each stops where the real clock (the
## 2,000 us grant) cuts it, which no two runs share: then only the limits that hold on any PC are checked.
func _run_lod_walk_parity(side: int, models: Array, per_tile: float, label: String, no_deadline: bool) -> void:
	var orig_no_dl := FrameBudget.test_no_deadline
	FrameBudget.test_no_deadline = no_deadline
	var wa := _make_world_with_chunks(side)
	var wb := _make_world_with_chunks(side)
	_populate_lod_world(wa, models)
	_populate_lod_world(wb, models)

	var parity_ok := true
	var parity_err := ""
	var looked_a := 0
	var looked_b := 0
	ViewAhead.reset()
	ChunkView.zoom_guard_on = false
	ModelLods.lod_threshold = 2.0

	for f in 120:
		# Smooth walk out and back across LOD thresholds to test hysteresis + LOD_LOOK_AGAIN
		var phase := float(f) if f < 60 else float(120 - f)
		var at := Vector3(phase * 1.8 - 40.0, 18.0 + sin(float(f) * 0.15) * 6.0, phase * 1.2 - 30.0)
		var flat := -1.0
		if f == 25:
			# Toggle ZoomLod guard on
			ChunkView.zoom_guard_on = true
			ChunkView.zoom_guard_focus = Vector2(at.x, at.z)
			ChunkView.zoom_guard_at = Vector3(at.x, 0.0, at.z)
			ChunkView.zoom_guard_per_tile = 0.0012
			ChunkView.zoom_guard_flat = -1.0
		elif f == 40:
			ChunkView.zoom_guard_on = false
		if f == 50:
			# Announce a viewpoint ahead on hidden + visible chunks
			ViewAhead.prepare("cut1", Vector3(120.0, 16.0, 110.0), Vector3(120.0, 0.0, 110.0), 10.0)
		elif f == 65:
			ViewAhead.release("cut1")
		if f == 75:
			# Toggle a chunk's visibility (tests NOTIFICATION_VISIBILITY_CHANGED sync)
			(wa.chunks[Vector2i(0, 0)] as ChunkView).visible = true
			(wb.chunks[Vector2i(0, 0)] as ChunkView).visible = true
			wa.chunk_shown(Vector2i(0, 0))
			wb.chunk_shown(Vector2i(0, 0))
		if f == 85:
			# Bump ModelLods.level_generation and lod_threshold
			ModelLods.lod_threshold = 3.2
			ModelLods.level_generation += 1
		if f == 95:
			# Simulate a hard cut (_lod_settle + _cut_rest_until)
			WorldMirror.native_main_trim = true
			ChunkView.native_main_trim = true
			wa._lod_settle(at, per_tile, flat)
			WorldMirror.native_main_trim = false
			ChunkView.native_main_trim = false
			wb._lod_settle(at, per_tile, flat)
			continue

		WorldMirror.native_main_trim = true
		ChunkView.native_main_trim = true
		wa._update_lod_bands(at, per_tile, flat, 1.0 / 60.0)
		WorldMirror.native_main_trim = false
		ChunkView.native_main_trim = false
		wb._update_lod_bands(at, per_tile, flat, 1.0 / 60.0)

		if not no_deadline:
			looked_a += wa.lod_looked
			looked_b += wb.lod_looked
			if maxi(wa.lod_switches, wb.lod_switches) > WorldMirror.LOD_SWITCH_CAP + models.size():
				parity_ok = false
				parity_err = "frame %d switches=%d/%d past the cap" % [f, wa.lod_switches, wb.lod_switches]
				break
			continue
		if wa.lod_looked != wb.lod_looked or wa.lod_switches != wb.lod_switches:
			parity_ok = false
			parity_err = "frame %d looked=%d/%d switches=%d/%d" % [f, wa.lod_looked, wb.lod_looked, wa.lod_switches, wb.lod_switches]
			break
		if f % 10 == 0 or f == 51 or f == 66 or f == 76 or f == 86 or f == 119:
			var sa := _snapshot_lods(wa)
			var sb := _snapshot_lods(wb)
			if sa != sb:
				parity_ok = false
				parity_err = "frame %d lod_levels mismatch" % f
				break
			if wa._lod_ahead_chunks != wb._lod_ahead_chunks:
				parity_ok = false
				parity_err = "frame %d _lod_ahead_chunks mismatch" % f
				break

	if not no_deadline and parity_ok and mini(looked_a, looked_b) <= 0:
		parity_ok = false
		parity_err = "no chunk looked at (%d/%d)" % [looked_a, looked_b]
	_check(parity_ok, "%s%s" % [label, "" if parity_ok else (": " + parity_err)])
	FrameBudget.test_no_deadline = orig_no_dl
	wa.reset()
	wb.reset()
	root.remove_child(wa)
	root.remove_child(wb)
	wa.free()
	wb.free()


func _test_target2_lod_bands_parity_and_bench() -> void:
	var orig_thresh := ModelLods.lod_threshold
	var orig_gen := ModelLods.level_generation
	var orig_full := ModelLods.full_detail
	var orig_no_dl := FrameBudget.test_no_deadline
	ModelLods.full_detail = false
	ModelLods.lod_threshold = 2.0
	FrameBudget.shared = false

	# Create 3 synthetic models with 3 LOD levels each.
	var models: Array = []
	for m in 3:
		var base := _make_test_lod_mesh()
		var l1 := _make_test_lod_mesh()
		var l2 := _make_test_lod_mesh()
		var l3 := _make_test_lod_mesh()
		var scale_e := 1.0 + float(m) * 0.35
		ModelLods._levels[base] = [
			[l1, 0.08 * scale_e, 0.0, 1.0],
			[l2, 0.22 * scale_e, 0.0, 1.0],
			[l3, 0.50 * scale_e, 0.0, 1.0],
		]
		models.append(base)
	ModelLods.level_generation += 1

	var per_tile := 0.0025
	# 1. 11x11 on the real clock: the switch cap holds and both versions get on with the work.
	_run_lod_walk_parity(11, models, per_tile,
		"World._update_lod_bands 11x11 120-frame walk + ZoomLod + ViewAhead + cut + gen bump on the clock", false)
	# 2. Deterministic 15x15 (225 chunks) correctness parity independent of the 2,000 us wall-clock grant.
	_run_lod_walk_parity(15, models, per_tile,
		"World._update_lod_bands 15x15 deterministic 120-frame walk + ZoomLod + ViewAhead + cut + gen bump parity", true)

	# 3. Separate partial-budget check: lod_commit_safe_allowed(stop_cand) commits safe skips
	# strictly before stop_cand and leaves safe skips at/after stop_cand uncommitted.
	FrameBudget.test_no_deadline = true
	var wp := _make_world_with_chunks(3)
	var c0 := Vector2i(0, 0) # selected first (forces non-empty selected_indices)
	var c1 := Vector2i(1, 0) # pending safe skip before stop_cand (committed)
	var c2 := Vector2i(2, 0) # pending safe skip at stop_cand (uncommitted)
	wp._spawn_chunk(c2, [])
	var norm_base := _make_test_lod_mesh()
	var norm_l1 := _make_test_lod_mesh()
	ModelLods._levels[norm_base] = [[norm_l1, 1.0 / ModelLods.HYSTERESIS, 0.0, 1.0]]
	ModelLods.lod_threshold = 1.0
	ModelLods.level_generation += 1
	for cv_coord: Vector2i in [c0, c1, c2]:
		var cv_p: ChunkView = wp.chunks[cv_coord]
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.mesh = norm_base
		mm.instance_count = 1
		var mmi := MultiMeshInstance3D.new()
		mmi.multimesh = mm
		cv_p.add_child(mmi)
		var ls := ChunkView.LodState.new()
		ls.model = norm_base
		ls.level = 0
		cv_p._lods[mmi] = ls
		cv_p.lod_snap = true
		wp.note_chunk_lod(cv_p)
	WorldMirror.native_main_trim = true
	ChunkView.native_main_trim = true
	var wp_hot: RefCounted = wp._sync_lod_hot()
	var p_sig := ChunkView.current_lod_sig()
	# Put c0 at 1.20 with safe interval [1.0, 2.0) so select_lod_updates selects c0 first;
	# c1 and c2 sit at 0.99 inside safe interval [0.0, 1.0) so both defer to pending_safe_allowed_.
	wp_hot.lod_upsert_chunk(c0.x, c0.y, true, true, false, false, ModelLods.level_generation, 1.20, 1.0, 2.0, p_sig)
	wp_hot.lod_upsert_chunk(c1.x, c1.y, true, true, false, false, ModelLods.level_generation, 0.99, 0.0, 1.0, p_sig)
	wp_hot.lod_upsert_chunk(c2.x, c2.y, true, true, false, false, ModelLods.level_generation, 0.99, 0.0, 1.0, p_sig)
	wp_hot.select_lod_updates(PackedInt32Array([c0.x, c0.y, c1.x, c1.y, c2.x, c2.y]), Vector3.ZERO, 0.0, 0.80,
		PackedVector3Array(), false, Vector2.ZERO, Vector3.ZERO, 0.0, -1.0, 0.0,
		ModelLods.level_generation, p_sig, ChunkView.LOD_LOOK_AGAIN,
		ChunkView.SIZE, ChunkView.LOD_HEIGHT, false, {})
	# Commit only strictly before cand 2 -> c1 committed (0.80), c2 stays uncommitted (0.99).
	wp_hot.lod_commit_safe_allowed(2)
	var d1: float = float(wp_hot.lod_sync_diverged_allowed(c1.x, c1.y))
	var d2: float = float(wp_hot.lod_sync_diverged_allowed(c2.x, c2.y))
	_check(is_equal_approx(d1, 0.80) and d2 < 0.0,
		"Partial budget lod_commit_safe_allowed(2) commits cand 1 (%.2f) and skips cand 2 (%.2f)" % [d1, d2])
	ModelLods._levels.erase(norm_base)
	wp.reset()
	root.remove_child(wp)
	wp.free()
	FrameBudget.test_no_deadline = orig_no_dl

	# 4. Serial micro-benchmark on 15x15 (225 chunks, 300 steady walking frames).
	var wa := _make_world_with_chunks(15)
	var wb := _make_world_with_chunks(15)
	_populate_lod_world(wa, models)
	_populate_lod_world(wb, models)
	var bench_f := 300
	ViewAhead.reset()
	ChunkView.zoom_guard_on = false
	ModelLods.lod_threshold = 2.0
	WorldMirror.native_main_trim = false
	ChunkView.native_main_trim = false
	var t0 := Time.get_ticks_usec()
	for f in bench_f:
		var at := Vector3(sin(float(f) * 0.08) * 60.0, 22.0, cos(float(f) * 0.08) * 60.0)
		wb._update_lod_bands(at, per_tile, -1.0, 1.0 / 60.0)
	var us_old := Time.get_ticks_usec() - t0

	WorldMirror.native_main_trim = true
	ChunkView.native_main_trim = true
	t0 = Time.get_ticks_usec()
	for f in bench_f:
		var at := Vector3(sin(float(f) * 0.08) * 60.0, 22.0, cos(float(f) * 0.08) * 60.0)
		wa._update_lod_bands(at, per_tile, -1.0, 1.0 / 60.0)
	var us_new := Time.get_ticks_usec() - t0
	print("[bench] Target 2B World._update_lod_bands (225 chunks, %d frames): legacy=%.3f ms (%.1f us/f), native=%.3f ms (%.1f us/f, %.2fx)" % [
		bench_f, us_old / 1000.0, float(us_old) / bench_f,
		us_new / 1000.0, float(us_new) / bench_f, float(us_old) / maxf(float(us_new), 1.0)])

	for base in models:
		ModelLods._levels.erase(base)
	ModelLods.lod_threshold = orig_thresh
	ModelLods.level_generation = orig_gen
	ModelLods.full_detail = orig_full
	FrameBudget.test_no_deadline = orig_no_dl
	wa.reset()
	wb.reset()
	root.remove_child(wa)
	root.remove_child(wb)
	wa.free()
	wb.free()


func _make_anim_group(kind: int, pos: Vector3, unit: int, silo_door := false) -> Anim.Group:
	var g := Anim.Group.new()
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_custom_data = true
	mm.mesh = BoxMesh.new()
	mm.instance_count = 1
	g.mm = mm
	g.kind = kind
	g.silo_door = silo_door
	g.reach = 3.0
	g.state_key = "door_n" if kind == Anim.KIND_ROBOPORT else "silo_door"
	var part := ModelLibrary.AnimPart.new()
	part.mesh = BoxMesh.new()
	part.model = "gun-turret"
	part.kind = "turret_head" if kind == Anim.KIND_TURRET else g.state_key
	part.rate = 1.2
	part.phase = 0.5
	g.part = part
	var b := Transform3D(Basis.IDENTITY, pos)
	g.keys = [unit]
	g.units = PackedInt64Array([unit])
	g.bases = [b]
	g.stateful = PackedByteArray([Anim.STATE_REPORTED])
	g.customs = PackedColorArray([Color(pos.x, pos.z, 0.0, 1.0)])
	return g


class StubMovers extends Node:
	func robot_near(pos: Vector3, _reach: float) -> bool:
		return int(floorf(pos.x)) % 2 == 0

	func pick(_at: Vector2, _reach: float, _types: Array) -> Array:
		return []

	func friendly_near(_from: Vector3, _reach: float, _old: bool) -> bool:
		return false


func _setup_anim_world(register_chunks: bool) -> Array:
	var w: Node3D = WorldMirror.new()
	root.add_child(w)
	var anim := Anim.new()
	anim.world = w
	var mov := StubMovers.new()
	anim.movers = mov
	var tur := Turrets.new()
	tur.world = w
	anim.turrets = tur
	root.add_child(mov)
	root.add_child(tur)
	root.add_child(anim)
	w.animator = anim
	var have: Array = []
	for cy in range(-5, 6):
		for cx in range(-5, 6):
			w._spawn_chunk(Vector2i(cx, cy), have)
	# Populate 12 chunks with mixed ticked groups (near + mid turret/silo + behind_cull hidden)
	var placed_specs: Array = [
		[Vector2i(0, 0), Anim.KIND_ROBOPORT, 1001, false],
		[Vector2i(0, 0), Anim.KIND_TURRET, 1002, false],
		[Vector2i(1, 0), Anim.KIND_HATCH, 1003, false],
		[Vector2i(0, 1), Anim.KIND_GATE, 1004, false],
		[Vector2i(2, 0), Anim.KIND_TURRET, 1005, false],  # between RADIUS (40) and TURRET_RADIUS (96)
		[Vector2i(2, 0), Anim.KIND_HATCH, 1006, true],   # silo_door ticks beyond RADIUS
		[Vector2i(2, 0), Anim.KIND_ROBOPORT, 1007, false],  # beyond RADIUS -> must NOT tick
		[Vector2i(-1, 0), Anim.KIND_ROBOPORT, 1008, false], # hidden via behind_cull -> must NOT tick
		[Vector2i(-2, 0), Anim.KIND_TURRET, 1009, false],   # hidden via _to_hide -> must NOT tick
		[Vector2i(0, -1), Anim.KIND_HATCH, 1010, false],    # hidden via _to_show -> must NOT tick
	]
	var groups_by_unit := {}
	for sp_v in placed_specs:
		var sp: Array = sp_v
		var c: Vector2i = sp[0]
		var kind := int(sp[1])
		var unit := int(sp[2])
		var silo := bool(sp[3])
		var pos := Vector3(float(c.x * 32) + 16.0, 0.0, float(c.y * 32) + 16.0)
		var g := _make_anim_group(kind, pos, unit, silo)
		var cv: ChunkView = w.chunks[c]
		cv.anim_groups.append(g)
		cv.anim_tick_groups.append(g)
		groups_by_unit[unit] = g
		if kind == Anim.KIND_TURRET:
			tur.handle_states({"l": [[unit, 250, 0, 1, int((pos.x + 8.0) * 256.0), int((pos.z - 4.0) * 256.0)]]})
	if register_chunks:
		for c: Vector2i in w.chunks:
			anim.register_chunk(w.chunks[c])
	else:
		anim.clear_chunks()
	# Activate behind_cull hiding (-1,0), (-2,0), (0,-1)
	w.behind_cull._on = true
	w.behind_cull._hidden[Vector2i(-1, 0)] = w.chunks[Vector2i(-1, 0)]
	w.behind_cull._to_hide[Vector2i(-2, 0)] = w.chunks[Vector2i(-2, 0)]
	w.behind_cull._to_show[Vector2i(0, -1)] = w.chunks[Vector2i(0, -1)]
	w._focus = Vector2(16.0, 16.0)
	return [w, anim, tur, mov, groups_by_unit]


func _test_target3_anim_sweep_and_turrets_cache() -> void:
	ViewPriority.tight_cull = true
	var reg_a := _setup_anim_world(true)   # Mode A: registered chunks + C++ look-timer
	var scan_b := _setup_anim_world(false) # Mode B: C++ grid scan fallback
	var leg_c := _setup_anim_world(false)  # Legacy GDScript loop

	var anim_a: Anim = reg_a[1]
	var anim_b: Anim = scan_b[1]
	var anim_c: Anim = leg_c[1]
	var tur_a: Turrets = reg_a[2]
	var tur_b: Turrets = scan_b[2]
	var tur_c: Turrets = leg_c[2]
	var ga: Dictionary = reg_a[4]
	var gb: Dictionary = scan_b[4]
	var gc: Dictionary = leg_c[4]

	var ok_ab := true
	var ok_ac := true
	var err_msg := ""
	for f in 60:
		var dt := 1.0 / 60.0
		if f == 25:
			# Test external group.look = 0 write (like art_launch.gd) wakes registered C++ timer immediately!
			(ga[1001] as Anim.Group).look = 0.0
			(gb[1001] as Anim.Group).look = 0.0
			(gc[1001] as Anim.Group).look = 0.0
		# Same RNG seed per frame per runner so _looks() rolls identical next look timers.
		seed(9000 + f)
		Anim.native_main_trim = true
		Turrets.native_main_trim = true
		tur_a._clock += dt
		anim_a._process(dt)

		seed(9000 + f)
		Anim.native_main_trim = true
		Turrets.native_main_trim = true
		tur_b._clock += dt
		anim_b._process(dt)

		seed(9000 + f)
		Anim.native_main_trim = false
		Turrets.native_main_trim = false
		tur_c._clock += dt
		anim_c._process(dt)

		if anim_a.writes != anim_c.writes or anim_b.writes != anim_c.writes:
			ok_ac = false
			err_msg = "frame %d writes a=%d b=%d c=%d" % [f, anim_a.writes, anim_b.writes, anim_c.writes]
			break
		for u_v in ga:
			var u := int(u_v)
			var g1: Anim.Group = ga[u]
			var g2: Anim.Group = gb[u]
			var g3: Anim.Group = gc[u]
			if g1.customs != g3.customs or g1.drawn != g3.drawn:
				ok_ac = false
				err_msg = "frame %d unit %d Mode A vs legacy mismatch" % [f, u]
				break
			if g2.customs != g3.customs or g2.drawn != g3.drawn:
				ok_ab = false
				err_msg = "frame %d unit %d Mode B vs legacy mismatch" % [f, u]
				break
		if not ok_ac or not ok_ab:
			break
	# Verify hidden chunks were never touched
	_check((ga[1009] as Anim.Group).drawn.is_empty() and (gc[1009] as Anim.Group).drawn.is_empty(),
		"Anim behind_cull _to_hide skipped identically")
	_check(ok_ac, "Anim Mode A (registered + C++ look timer) + Turrets part cache parity vs legacy%s" % ("" if ok_ac else (": " + err_msg)))
	_check(ok_ab, "Anim Mode B (C++ grid scan) parity vs legacy%s" % ("" if ok_ab else (": " + err_msg)))

	# Micro-benchmark: 300 steady frames across 121 chunks
	var bench_f := 300
	Anim.native_main_trim = false
	Turrets.native_main_trim = false
	var t0 := Time.get_ticks_usec()
	for _f in bench_f:
		anim_c._process(1.0 / 60.0)
	var us_old := Time.get_ticks_usec() - t0

	Anim.native_main_trim = true
	Turrets.native_main_trim = true
	t0 = Time.get_ticks_usec()
	for _f in bench_f:
		anim_a._process(1.0 / 60.0)
	var us_new := Time.get_ticks_usec() - t0
	print("[bench] Target 3 Anim._process (121 chunks, %d frames): legacy=%.3f ms (%.1f us/f), native=%.3f ms (%.1f us/f, %.2fx)" % [
		bench_f, us_old / 1000.0, float(us_old) / bench_f,
		us_new / 1000.0, float(us_new) / bench_f, float(us_old) / maxf(float(us_new), 1.0)])

	for bundle: Array in [reg_a, scan_b, leg_c]:
		var w: Node3D = bundle[0]
		var a_n: Node = bundle[1]
		var t_n: Node = bundle[2]
		var m_n: Node = bundle[3]
		w.reset()
		for n: Node in [a_n, t_n, m_n, w]:
			root.remove_child(n)
			n.free()


func _test_target1_item_cards_edge_cases() -> void:
	# Empty / zero-item frames, unseen empty kind, free_robot_kind, reset(), take/commit interleave,
	# and draw({}) after external put() zeroing parity.
	var a := _make_cards()
	var b := _make_cards()
	var c_empty := _make_cards()

	ItemCards.native_main_trim = true
	a.draw({99: []}, {})
	c_empty.draw_flat(PackedInt64Array(), PackedInt32Array(), PackedVector3Array(), PackedFloat32Array())
	ItemCards.native_main_trim = false
	b.draw({99: []}, {})
	_check(a._kinds.has(99) and b._kinds.has(99)
		and (a._kinds[99] as MultiMeshInstance3D).multimesh.visible_instance_count == 0
		and (b._kinds[99] as MultiMeshInstance3D).multimesh.visible_instance_count == 0
		and c_empty._kinds.is_empty(),
		"ItemCards empty/zero-item draw & draw_flat parity")

	# Kind add/remove via free_robot_kind + lazy _buffers export + reset() zero-export regression
	ItemCards.native_main_trim = true
	a.draw({10: [Vector3(1, 0, 2)], 11: [Vector3(3, 0, 4)]}, {10: [0.5]})
	a.free_robot_kind(10)
	var bufs_after_free: Dictionary = a._buffers
	_check(not bufs_after_free.has(10) and bufs_after_free.has(11),
		"ItemCards free_robot_kind removes kind before lazy _buffers export")
	a.draw({12: [Vector3(7, 0, 8)]}, {})
	var exp_before_reset: int = a._draw_buffer_exports
	a.reset()
	_check(a._draw_buffer_exports == exp_before_reset and not a._draw_dirty_buffers,
		"ItemCards.reset triggers zero draw-buffer exports (delta=%d)" % (a._draw_buffer_exports - exp_before_reset))
	_check(a._kinds.is_empty() and a._buffers.is_empty(), "ItemCards reset clears kinds and draw buffers")

	# Interleaved take/commit then draw again + single-export regression on take()
	ItemCards.native_main_trim = true
	a.draw({15: [Vector3(2, 0, 3)]}, {})
	var exp_before_take: int = a._draw_buffer_exports
	var tbuf: PackedFloat32Array = a.take(15, 2)
	_check(a._draw_buffer_exports == exp_before_take + 1 and not a._draw_dirty_buffers,
		"ItemCards.take exports draw buffers exactly once (delta=%d)" % (a._draw_buffer_exports - exp_before_take))
	a.commit(15, tbuf, 2)
	a.draw({15: [Vector3(5, 0, 6)]}, {})
	ItemCards.native_main_trim = false
	b.draw({15: [Vector3(2, 0, 3)]}, {})
	var tbuf_b: PackedFloat32Array = b.take(15, 2)
	b.commit(15, tbuf_b, 2)
	b.draw({15: [Vector3(5, 0, 6)]}, {})
	_compare_cards_draw(a, b, [15], "ItemCards draw -> take/commit -> draw")

	# External put() after draw({}) must still zero on the next draw({}) (regression: stale reg.last_vis == 0)
	var pbuf := PackedFloat32Array()
	pbuf.resize(16 * ItemCards.STRIDE)
	ItemCards.native_main_trim = true
	a.draw({20: [Vector3(1, 0, 1)]}, {})
	a.draw({}, {})
	a.put(20, pbuf, 5, 16)
	a.draw({}, {})
	ItemCards.native_main_trim = false
	b.draw({20: [Vector3(1, 0, 1)]}, {})
	b.draw({}, {})
	b.put(20, pbuf, 5, 16)
	b.draw({}, {})
	var vis_a := (a._kinds[20] as MultiMeshInstance3D).multimesh.visible_instance_count
	var vis_b := (b._kinds[20] as MultiMeshInstance3D).multimesh.visible_instance_count
	_check(vis_a == vis_b and vis_a == 0,
		"ItemCards draw({}) zeroes kind updated via put() (native=%d vs legacy=%d)" % [vis_a, vis_b])

	for n: Node3D in [a, b, c_empty]:
		root.remove_child(n)
		n.free()


func _test_target1_put_mv_and_records_edge_cases() -> void:
	# 1. Shadow proxy visibility transitions, ping_pong, 0 <-> >0, mv_skip_clean=false parity
	var a := _make_cards()
	var b := _make_cards()
	for c: Node3D in [a, b]:
		c.mv_mode = true
		c.use_shadow_proxy = true
		c.allow_lod = true
		c.lod_mode = "tier"
		c.lod_tier = 0
		c.mv_buf_getter = func(_id: int) -> PackedFloat32Array: return PackedFloat32Array()
		var smmi := MultiMeshInstance3D.new()
		smmi.multimesh = MultiMesh.new()
		smmi.multimesh.transform_format = MultiMesh.TRANSFORM_3D
		c.add_child(smmi)
		c._shadow_kinds[60] = smmi
	var cap := 16
	var bounds1 := AABB(Vector3(-10, -2, -10), Vector3(20, 8, 20))
	var bounds2 := AABB(Vector3(-20, -2, -20), Vector3(40, 8, 40))
	var buf_a := PackedFloat32Array()
	buf_a.resize(cap * ItemCards.STRIDE)
	for i in buf_a.size():
		buf_a[i] = float(i) * 0.5
	var buf_b := buf_a.duplicate()
	buf_b[3] = 999.0

	var sp_ok := true
	var sp_err := ""
	var seq: Array = [
		[10, 0, 1],
		[10, 0, 0],
		[10, 1, 0],
		[10, 0, 0],
		[0, 0, 0],
		[6, 0, 1],
	]
	for si in seq.size():
		var s: Array = seq[si]
		a.lod_tier = int(s[1])
		b.lod_tier = int(s[1])
		ItemCards.native_main_trim = true
		a.put_mv(60, buf_a, int(s[0]), cap, bounds1, true, int(s[2]))
		ItemCards.native_main_trim = false
		b.put_mv(60, buf_a, int(s[0]), cap, bounds1, true, int(s[2]))
		var sa: MultiMeshInstance3D = a._shadow_kinds[60]
		var sb: MultiMeshInstance3D = b._shadow_kinds[60]
		var ma: MultiMeshInstance3D = a._kinds[60]
		var mb: MultiMeshInstance3D = b._kinds[60]
		if sa.visible != sb.visible or ma.visible != mb.visible \
				or ma.multimesh.visible_instance_count != mb.multimesh.visible_instance_count \
				or int(a._record_counts[60]) != int(b._record_counts[60]):
			sp_ok = false
			sp_err = "step %d smmi=%s/%s mmi=%s/%s vis=%d/%d" % [
				si, sa.visible, sb.visible, ma.visible, mb.visible,
				ma.multimesh.visible_instance_count, mb.multimesh.visible_instance_count]
			break
	_check(sp_ok, "put_mv shadow proxy + ping_pong + 0-transition parity%s" % ("" if sp_ok else (": " + sp_err)))

	var orig_skip := ItemCards.mv_skip_clean
	ItemCards.mv_skip_clean = false
	ItemCards.native_main_trim = true
	var ra_noskip: int = a.put_mv(60, buf_a, 6, cap, bounds1, false, -1)
	ItemCards.native_main_trim = false
	var rb_noskip: int = b.put_mv(60, buf_a, 6, cap, bounds1, false, -1)
	ItemCards.mv_skip_clean = orig_skip
	_check(ra_noskip == rb_noskip and ra_noskip == 2, "put_mv mv_skip_clean=false return parity")

	# 2. Regression: fast try_put_mv upload followed by bounds change / _fast_invalidate slow-path fallback
	# must NOT match stale _mv_last_hash and skip uploading the new GPU buffer!
	var a2 := _make_cards()
	var b2 := _make_cards()
	for c: Node3D in [a2, b2]:
		c.mv_mode = true
		c.mv_buf_getter = func(_id: int) -> PackedFloat32Array: return PackedFloat32Array()
	ItemCards.native_main_trim = true
	a2.put_mv(42, buf_a, 8, cap, bounds1, false, 1)
	a2.put_mv(42, buf_b, 8, cap, bounds1, false, 1)
	a2.put_mv(42, buf_a, 8, cap, bounds2, false, 1)
	var gpu_a := RenderingServer.multimesh_get_buffer((a2._kinds[42] as MultiMeshInstance3D).multimesh.get_rid())
	ItemCards.native_main_trim = false
	b2.put_mv(42, buf_a, 8, cap, bounds1, false, 1)
	b2.put_mv(42, buf_b, 8, cap, bounds1, false, 1)
	b2.put_mv(42, buf_a, 8, cap, bounds2, false, 1)
	var gpu_b := RenderingServer.multimesh_get_buffer((b2._kinds[42] as MultiMeshInstance3D).multimesh.get_rid())
	_check(a2.mv_uploads == b2.mv_uploads and gpu_a[3] == gpu_b[3],
		"put_mv keeps _mv_last_hash coherent after fast upload + bounds fallback (uploads %d/%d, gpu[3]=%.1f/%.1f)" % [
			a2.mv_uploads, b2.mv_uploads, gpu_a[3], gpu_b[3]])

	# 3. Regression: BeltItemsNative.try_put_records early-return must not skip smmi/variant needs_identity_,
	# smmi custom_aabb, or var_extra_lat lod_band_mask visibility updates.
	var nat: RefCounted = ClassDB.instantiate(&"BeltItemsNative")
	nat.set_param_dedup(true)
	var mmi := MultiMeshInstance3D.new()
	mmi.multimesh = MultiMesh.new()
	mmi.multimesh.transform_format = MultiMesh.TRANSFORM_3D
	mmi.multimesh.use_custom_data = true
	var smmi_r := MultiMeshInstance3D.new()
	smmi_r.multimesh = MultiMesh.new()
	smmi_r.multimesh.transform_format = MultiMesh.TRANSFORM_3D
	smmi_r.multimesh.use_custom_data = true
	var vm_r := MultiMeshInstance3D.new()
	vm_r.multimesh = MultiMesh.new()
	vm_r.multimesh.transform_format = MultiMesh.TRANSFORM_3D
	vm_r.multimesh.use_custom_data = true
	root.add_child(mmi)
	root.add_child(smmi_r)
	root.add_child(vm_r)
	nat.register_records(77, mmi.get_instance_id(), smmi_r.get_instance_id(), 0, 2,
		true, false, false, 7, true, false, true,
		PackedInt64Array([vm_r.get_instance_id()]), PackedInt32Array([1]), 1)
	nat.try_put_records(77, 0, 5, 16, bounds1, 1, true, 7, true, 1)
	nat.mark_needs_identity(smmi_r.get_instance_id())
	nat.mark_needs_identity(vm_r.get_instance_id())
	var bytes2: int = nat.try_put_records(77, 0, 5, 16, bounds1, 1, true, 6, true, 1)
	var smmi_needs: bool = nat.has_needs_identity(smmi_r.get_instance_id())
	var vm_needs: bool = nat.has_needs_identity(vm_r.get_instance_id())
	_check(bytes2 > 0 and not smmi_needs and not vm_needs and not vm_r.visible,
		"try_put_records syncs smmi/variant needs_identity and var_extra_lat mask (bytes=%d smmi_needs=%s vm_needs=%s vm_vis=%s)" % [
			bytes2, smmi_needs, vm_needs, vm_r.visible])
	smmi_r.multimesh.custom_aabb = AABB(Vector3.ZERO, Vector3.ONE)
	nat.try_put_records(77, 0, 5, 16, bounds1, 1, true, 7, true, 1)
	_check(smmi_r.multimesh.custom_aabb == bounds1,
		"try_put_records restores mismatched smmi custom_aabb")

	# 4. Regression: clear_identity_tracking() & set_param_dedup() invalidate last_synced so allow_fast_skip re-syncs shader params
	nat.try_put_records(77, 0, 5, 16, bounds1, 1, true, 7, true, 1, true)
	var pw_steady0: int = nat.get_param_writes()
	nat.try_put_records(77, 0, 5, 16, bounds1, 1, true, 7, true, 1, true)
	var pw_steady1: int = nat.get_param_writes()
	nat.clear_identity_tracking()
	var pw_after_clr0: int = nat.get_param_writes()
	nat.try_put_records(77, 0, 5, 16, bounds1, 1, true, 7, true, 1, true)
	var pw_after_clr1: int = nat.get_param_writes()
	_check(pw_steady1 == pw_steady0 and pw_after_clr1 > pw_after_clr0,
		"clear_identity_tracking invalidates last_synced so try_put_records re-syncs params (steady=%d, after_clr=%d)" % [
			pw_steady1 - pw_steady0, pw_after_clr1 - pw_after_clr0])
	nat.set_param_dedup(false)
	nat.try_put_records(77, 0, 5, 16, bounds1, 1, true, 7, true, 1, true)
	nat.set_param_dedup(true)
	var pw_after_dd0: int = nat.get_param_writes()
	nat.try_put_records(77, 0, 5, 16, bounds1, 1, true, 7, true, 1, true)
	var pw_after_dd1: int = nat.get_param_writes()
	_check(pw_after_dd1 > pw_after_dd0,
		"set_param_dedup invalidates last_synced so try_put_records re-syncs params (delta=%d)" % (pw_after_dd1 - pw_after_dd0))

	# 5. Regression: try_put_mv calls unregister_records(key) clearing mmi_params_ (not only rec_regs_.erase)
	nat.register_records(88, mmi.get_instance_id(), 0, 0, 0, true, false, false, 7, true, false, false,
		PackedInt64Array(), PackedInt32Array(), 1)
	nat.try_put_records(88, 0, 5, 16, bounds1, 1, true, 7, false, 1, true)
	nat.try_put_mv(88, buf_a, 5, cap, bounds1, 7, 1, true, false, false, 1)
	var rec_after_mv: int = nat.try_put_records(88, 0, 5, 16, bounds1, 1, true, 7, false, 1, true)
	var pw_mv0: int = nat.get_param_writes()
	nat.sync_records_mmi(mmi, 0, 5, 16, bounds1, 1)
	var pw_mv1: int = nat.get_param_writes()
	_check(rec_after_mv == -1 and pw_mv1 > pw_mv0,
		"try_put_mv unregisters records and clears mmi_params_ (rec=%d, param_writes_delta=%d)" % [
			rec_after_mv, pw_mv1 - pw_mv0])

	# 6. Regression: mv_skip_clean toggle (true -> false -> true) clears C++ has_buf_hash and GDScript _mv_last_hash
	var a3 := _make_cards()
	a3.mv_mode = true
	a3.mv_buf_getter = func(_id: int) -> PackedFloat32Array: return PackedFloat32Array()
	ItemCards.native_main_trim = true
	ItemCards.mv_skip_clean = true
	a3.put_mv(43, buf_a, 8, cap, bounds1, false, -1)
	a3.put_mv(43, buf_a, 8, cap, bounds1, false, -1)
	ItemCards.mv_skip_clean = false
	a3.put_mv(43, buf_b, 8, cap, bounds1, false, -1)
	var hash_cleared: bool = not a3._mv_last_hash.has(a3._kinds[43])
	ItemCards.mv_skip_clean = true
	var up_before_toggle: int = a3.mv_uploads
	a3.put_mv(43, buf_a, 8, cap, bounds1, false, -1)
	var gpu_after_fast := RenderingServer.multimesh_get_buffer((a3._kinds[43] as MultiMeshInstance3D).multimesh.get_rid())
	ItemCards.mv_skip_clean = false
	a3.put_mv(43, buf_b, 8, cap, bounds1, false, -1)
	ItemCards.mv_skip_clean = true
	a3.put_mv(43, buf_a, 8, cap, bounds2, false, -1)
	var gpu_after_slow := RenderingServer.multimesh_get_buffer((a3._kinds[43] as MultiMeshInstance3D).multimesh.get_rid())
	ItemCards.mv_skip_clean = orig_skip
	_check(hash_cleared and a3.mv_uploads > up_before_toggle and gpu_after_fast[3] == buf_a[3] and gpu_after_slow[3] == buf_a[3],
		"put_mv mv_skip_clean toggle clears C++ has_buf_hash and GDScript _mv_last_hash (cleared=%s fast=%.1f slow=%.1f want=%.1f)" % [
			hash_cleared, gpu_after_fast[3], gpu_after_slow[3], buf_a[3]])

	for n: Node in [mmi, smmi_r, vm_r, a, b, a2, b2, a3]:
		root.remove_child(n)
		n.free()


func _test_target1_inserter_edge_cases() -> void:
	# fill_native_mmis empty zeroing, grow -> shrink -> 0, null entries, undersized/oversized buffers
	var pn: RefCounted = ClassDB.instantiate(&"InserterPoseNative")
	var mm0 := MultiMesh.new()
	mm0.transform_format = MultiMesh.TRANSFORM_3D
	mm0.use_colors = true
	mm0.instance_count = 4
	mm0.visible_instance_count = 3
	var mm1 := MultiMesh.new()
	mm1.transform_format = MultiMesh.TRANSFORM_3D
	mm1.instance_count = 8
	mm1.visible_instance_count = 5

	var grew0: bool = pn.fill_native_mmis([], [], PackedInt32Array(), [mm0, null, mm1])
	_check(not grew0 and mm0.visible_instance_count == 0 and mm1.visible_instance_count == 0,
		"fill_native_mmis empty results zeroes all_mmis safely with nulls")

	var small_buf := PackedFloat32Array()
	small_buf.resize(20 * 16)
	var grew1: bool = pn.fill_native_mmis([[[small_buf], PackedInt32Array([20])]], [[mm0]], PackedInt32Array([16]), [mm0, mm1])
	var big_buf := PackedFloat32Array()
	big_buf.resize(40 * 16)
	var grew2: bool = pn.fill_native_mmis([[[big_buf], PackedInt32Array([3])]], [[mm0]], PackedInt32Array([16]), [mm0, mm1])
	var vis_after_shrink := mm0.visible_instance_count
	var grew3: bool = pn.fill_native_mmis([[[big_buf], PackedInt32Array([0])]], [[mm0]], PackedInt32Array([16]), [mm0, mm1])
	_check(grew1 and not grew2 and not grew3 and mm0.instance_count == 20 and vis_after_shrink == 3 and mm0.visible_instance_count == 0,
		"fill_native_mmis grow -> shrink -> zero parity")

	# InserterArms._scratch_held / _scratch_held_yaws lazy getter + multi-frame _process() / reset() zero-sync regression
	var arms := Arms.new()
	root.add_child(arms)
	var p_pos := PackedVector3Array([Vector3(1, 2, 3), Vector3(4, 5, 6)])
	var p_yaw := PackedFloat32Array([0.5, -0.5])
	var sample_flat: Array = [PackedInt32Array(), PackedInt32Array(), PackedInt64Array([10]), PackedInt32Array([2]), p_pos, p_yaw]

	# Multi-frame _process() with active flat-held items must NOT invoke _sync_scratch_held() via getter
	var syncs_proc0: int = arms._scratch_held_syncs
	for _f in 4:
		arms._last_flat_held = sample_flat
		arms._scratch_held_dirty = true
		arms._process(1.0 / 60.0)
	_check(arms._scratch_held_syncs == syncs_proc0,
		"InserterArms._process multi-frame incurs zero _sync_scratch_held calls (delta=%d)" % (arms._scratch_held_syncs - syncs_proc0))

	# reset() with dirty flat-held items must NOT invoke _sync_scratch_held() via getter
	arms._last_flat_held = sample_flat
	arms._scratch_held_dirty = true
	var syncs_rst0: int = arms._scratch_held_syncs
	arms.reset()
	_check(arms._scratch_held_syncs == syncs_rst0 and arms._scratch_held.is_empty() and arms._scratch_held_yaws.is_empty(),
		"InserterArms.reset incurs zero _sync_scratch_held calls and clears lazy held scratch (delta=%d)" % (arms._scratch_held_syncs - syncs_rst0))

	# Explicit getter read unpacks once and populates both dicts; second read does not re-sync
	arms._last_flat_held = sample_flat
	arms._scratch_held_dirty = true
	var syncs_rd0: int = arms._scratch_held_syncs
	var h: Dictionary = arms._scratch_held
	var hy: Dictionary = arms._scratch_held_yaws
	_check(arms._scratch_held_syncs == syncs_rd0 + 1 and h.has(10) and (h[10] as Array).size() == 2
		and (h[10] as Array)[1] == Vector3(4, 5, 6)
		and absf(float((hy[10] as Array)[0]) - 0.5) < 1e-5 and not arms._scratch_held_dirty,
		"InserterArms._scratch_held lazy getter unpacks once on demand (syncs=%d)" % (arms._scratch_held_syncs - syncs_rd0))

	# sync_arms() also unpacks on demand when dirty
	arms._last_flat_held = sample_flat
	arms._scratch_held_dirty = true
	var syncs_sa0: int = arms._scratch_held_syncs
	arms.sync_arms()
	_check(arms._scratch_held_syncs == syncs_sa0 + 1 and not arms._scratch_held_dirty and arms._scratch_held.has(10),
		"InserterArms.sync_arms unpacks dirty flat held once (syncs=%d)" % (arms._scratch_held_syncs - syncs_sa0))

	root.remove_child(arms)
	arms.free()


func _test_target2_lod_edge_cases() -> void:
	# Switch-cap mid-batch stop + lod_commit_safe_allowed + _lod_far_step + ortho + full_detail +
	# distance_scale + cross-fade start/end + parent World.visible = false + unload sync.
	var orig_thresh := ModelLods.lod_threshold
	var orig_dist := ModelLods.distance_scale
	var orig_gen := ModelLods.level_generation
	var orig_full := ModelLods.full_detail
	var orig_shared := FrameBudget.shared
	var orig_no_dl := FrameBudget.test_no_deadline
	ModelLods.full_detail = false
	ModelLods.lod_threshold = 2.0
	ModelLods.distance_scale = 1.0
	FrameBudget.shared = false
	FrameBudget.test_no_deadline = true  # compared frame by frame: the clock must not cut either short

	var models: Array = []
	for m in 6:
		var base := _make_test_lod_mesh()
		ModelLods._levels[base] = [
			[_make_test_lod_mesh(), 0.05 + m * 0.01, 0.0, 1.0],
			[_make_test_lod_mesh(), 0.15 + m * 0.01, 0.0, 1.0],
		]
		models.append(base)
	ModelLods.level_generation += 1

	var wa: Node3D = WorldMirror.new()
	var wb: Node3D = WorldMirror.new()
	root.add_child(wa)
	root.add_child(wb)
	var ha: Array = []
	var hb: Array = []
	for cy in range(-2, 3):
		for cx in range(-2, 3):
			wa._spawn_chunk(Vector2i(cx, cy), ha)
			wb._spawn_chunk(Vector2i(cx, cy), hb)
	for cx in range(20, 24):
		wa._spawn_chunk(Vector2i(cx, 0), ha)
		wb._spawn_chunk(Vector2i(cx, 0), hb)
	wa._held[Vector2i(20, 0)] = true
	wb._held[Vector2i(20, 0)] = true
	for w: Node3D in [wa, wb]:
		for c: Vector2i in w.chunks:
			var cv: ChunkView = w.chunks[c]
			for m in models:
				var mm := MultiMesh.new()
				mm.transform_format = MultiMesh.TRANSFORM_3D
				mm.mesh = m
				mm.instance_count = 2
				var mmi := MultiMeshInstance3D.new()
				mmi.multimesh = mm
				cv.add_child(mmi)
				var ls := ChunkView.LodState.new()
				ls.model = m
				ls.level = 0
				cv._lods[mmi] = ls
			cv.lod_snap = true
			w.note_chunk_lod(cv)

	var ok_cap := true
	var err_cap := ""
	var cam_close := Vector3(16.0, 10.0, 16.0)
	var cam_far := Vector3(16.0, 120.0, 16.0)
	for f in 12:
		var cam := cam_close if f < 2 else cam_far
		var flat := -1.0
		if f == 8:
			flat = 0.35
		elif f == 9:
			ModelLods.full_detail = true
			flat = 0.0
		elif f == 10:
			ModelLods.full_detail = false
			ModelLods.distance_scale = 2.0
			ModelLods.level_generation += 1
			flat = 0.12
		WorldMirror.native_main_trim = true
		ChunkView.native_main_trim = true
		wa._update_lod_bands(cam, 0.0025, flat, 1.0 / 60.0)
		WorldMirror.native_main_trim = false
		ChunkView.native_main_trim = false
		wb._update_lod_bands(cam, 0.0025, flat, 1.0 / 60.0)
		if wa.lod_looked != wb.lod_looked or wa.lod_switches != wb.lod_switches or wa._lod_now != wb._lod_now:
			ok_cap = false
			err_cap = "frame %d looked=%d/%d switches=%d/%d now=%d/%d" % [
				f, wa.lod_looked, wb.lod_looked, wa.lod_switches, wb.lod_switches, wa._lod_now.size(), wb._lod_now.size()]
			break
		if _snapshot_lods(wa) != _snapshot_lods(wb):
			ok_cap = false
			err_cap = "frame %d levels mismatch" % f
			break
	_check(ok_cap, "World._update_lod_bands switch-cap + far band + ortho + full_detail + distance_scale parity%s" % (
		"" if ok_cap else (": " + err_cap)))
	FrameBudget.test_no_deadline = orig_no_dl

	# Cross-fade start -> end, visibility change, parent World.visible = false, and chunk unload sync
	ModelLods.full_detail = false
	ModelLods.distance_scale = 1.0
	ModelLods.level_generation += 1
	var cva0: ChunkView = wa.chunks[Vector2i(0, 0)]
	var cvb0: ChunkView = wb.chunks[Vector2i(0, 0)]
	cva0.lod_snap = false
	cvb0.lod_snap = false
	(wa.chunks[Vector2i(1, 0)] as ChunkView).visible = false
	(wb.chunks[Vector2i(1, 0)] as ChunkView).visible = false
	wa._unload(Vector2i(-1, 0))
	wb._unload(Vector2i(-1, 0))
	WorldMirror.native_main_trim = true
	ChunkView.native_main_trim = true
	wa._update_lod_bands(cam_close, 0.0025, 0.35, 1.0 / 60.0)
	WorldMirror.native_main_trim = false
	ChunkView.native_main_trim = false
	wb._update_lod_bands(cam_close, 0.0025, 0.35, 1.0 / 60.0)
	var fade_ok: bool = cva0.lod_fading() == cvb0.lod_fading() and wa.lod_looked == wb.lod_looked and wa.lod_switches == wb.lod_switches
	cva0.end_lod_fades()
	cvb0.end_lod_fades()
	wa.visible = false
	wb.visible = false
	WorldMirror.native_main_trim = true
	ChunkView.native_main_trim = true
	wa._update_lod_bands(cam_close, 0.0025, 0.0, 1.0 / 60.0)
	WorldMirror.native_main_trim = false
	ChunkView.native_main_trim = false
	wb._update_lod_bands(cam_close, 0.0025, 0.0, 1.0 / 60.0)
	var after_ok: bool = not cva0.lod_fading() and wa.lod_looked == wb.lod_looked and wa.lod_switches == wb.lod_switches
	_check(fade_ok and after_ok, "World._lod_hot fade start/end + visibility + unload + parent hide parity")

	for m in models:
		ModelLods._levels.erase(m)
	ModelLods.lod_threshold = orig_thresh
	ModelLods.distance_scale = orig_dist
	ModelLods.level_generation = orig_gen
	ModelLods.full_detail = orig_full
	FrameBudget.shared = orig_shared
	for w: Node3D in [wa, wb]:
		w.reset()
		root.remove_child(w)
		w.free()


func _test_target3_anim_and_turrets_edge_cases() -> void:
	# 1. Anim.Group.look setter after Anim is freed must not crash
	var anim_tmp := Anim.new()
	root.add_child(anim_tmp)
	var cv_tmp := ChunkView.new()
	cv_tmp.coord = Vector2i(0, 0)
	var g_tmp := Anim.Group.new()
	g_tmp.kind = Anim.KIND_ROBOPORT
	g_tmp.look = 0.25
	cv_tmp.anim_tick_groups.append(g_tmp)
	anim_tmp.register_chunk(cv_tmp)
	root.remove_child(anim_tmp)
	anim_tmp.free()
	g_tmp.look = 0.0
	_check(g_tmp.look == 0.0, "Anim.Group.look setter safe after Anim host is freed")
	cv_tmp.free()

	# 2. Anim Mode A chunk unload + rebuild with empty groups + dynamic behind_cull reveal
	var reg := _setup_anim_world(true)
	var leg := _setup_anim_world(false)
	var w_a: Node3D = reg[0]
	var w_b: Node3D = leg[0]
	var anim_a: Anim = reg[1]
	var anim_b: Anim = leg[1]
	# Unload (1, 0), clear (0, 0)'s groups and re-register, and reveal (-1, 0) from behind_cull
	w_a._unload(Vector2i(1, 0))
	w_b._unload(Vector2i(1, 0))
	(w_a.chunks[Vector2i(0, 0)] as ChunkView).anim_tick_groups.clear()
	(w_a.chunks[Vector2i(0, 0)] as ChunkView).anim_groups.clear()
	anim_a.register_chunk(w_a.chunks[Vector2i(0, 0)])
	(w_b.chunks[Vector2i(0, 0)] as ChunkView).anim_tick_groups.clear()
	(w_b.chunks[Vector2i(0, 0)] as ChunkView).anim_groups.clear()
	w_a.behind_cull._hidden.erase(Vector2i(-1, 0))
	w_b.behind_cull._hidden.erase(Vector2i(-1, 0))
	for f in 5:
		seed(7700 + f)
		Anim.native_main_trim = true
		anim_a._process(0.05)
		seed(7700 + f)
		Anim.native_main_trim = false
		anim_b._process(0.05)
	var ga_rev: Anim.Group = reg[4][1008]
	var gb_rev: Anim.Group = leg[4][1008]
	_check(anim_a.writes == anim_b.writes and ga_rev.customs == gb_rev.customs,
		"Anim Mode A unload + rebuild-empty + behind_cull reveal parity (writes %d vs %d)" % [anim_a.writes, anim_b.writes])
	for bundle: Array in [reg, leg]:
		var w: Node3D = bundle[0]
		w.reset()
		for n: Node in [bundle[1], bundle[2], bundle[3], w]:
			root.remove_child(n)
			n.free()

	# 3. Turrets._part_step_cache bounded eviction (>256 parts) + reset()
	var tur_ev := Turrets.new()
	root.add_child(tur_ev)
	Turrets.native_main_trim = true
	for i in 260:
		var g := _make_anim_group(Anim.KIND_TURRET, Vector3(float(i), 0, 0), 6000 + i)
		tur_ev.step_group(g, 0.016)
	_check(tur_ev._part_step_cache.size() <= 257, "Turrets._part_step_cache evicts cleanly above 256 entries")
	tur_ev.reset()
	_check(tur_ev._part_step_cache.is_empty(), "Turrets.reset clears _part_step_cache")
	root.remove_child(tur_ev)
	tur_ev.free()

	# 4. Regression: Turrets._part_step_cache must invalidate when part.mesh or part.bake changes with same part.pivot
	var tur_a := Turrets.new()
	var tur_b := Turrets.new()
	root.add_child(tur_a)
	root.add_child(tur_b)
	var g_a := _make_anim_group(Anim.KIND_TURRET, Vector3(10, 0, 10), 501)
	var g_b := _make_anim_group(Anim.KIND_TURRET, Vector3(10, 0, 10), 501)
	tur_a.handle_states({"l": [[501, 250, 0, 1, int(18.0 * 256.0), int(10.0 * 256.0)]]})
	tur_b.handle_states({"l": [[501, 250, 0, 1, int(18.0 * 256.0), int(10.0 * 256.0)]]})
	Turrets.native_main_trim = true
	tur_a.step_group(g_a, 0.05)
	Turrets.native_main_trim = false
	tur_b.step_group(g_b, 0.05)
	var bm2 := BoxMesh.new()
	bm2.size = Vector3(3.0, 2.5, 4.0)
	for g: Anim.Group in [g_a, g_b]:
		g.part.mesh = bm2
		g.part.bake["action_clip"] = Vector3(0.4, 0.2, 0.1)
		g.part.bake["action_anchor"] = Vector3(0.0, 1.5, -2.0)
	Turrets.native_main_trim = true
	tur_a.step_group(g_a, 0.05)
	Turrets.native_main_trim = false
	tur_b.step_group(g_b, 0.05)
	_check(g_a.clip_colors.size() == g_b.clip_colors.size() and g_a.drawn == g_b.drawn,
		"Turrets._part_step_cache invalidates when part.mesh or part.bake changes (clip %d/%d)" % [
			g_a.clip_colors.size(), g_b.clip_colors.size()])
	for n: Node in [tur_a, tur_b]:
		root.remove_child(n)
		n.free()


func _make_lod_cut_world(coord_list: Array, base_mesh: ArrayMesh) -> Node3D:
	var w: Node3D = WorldMirror.new()
	root.add_child(w)
	var have: Array = []
	for c: Vector2i in coord_list:
		w._spawn_chunk(c, have)
		var cv: ChunkView = w.chunks[c]
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.mesh = base_mesh
		mm.instance_count = 2
		var mmi := MultiMeshInstance3D.new()
		mmi.multimesh = mm
		cv.add_child(mmi)
		var ls := ChunkView.LodState.new()
		ls.model = base_mesh
		ls.level = 0
		cv._lods[mmi] = ls
		cv.lod_snap = true
		cv._wait_world = w
		w.note_chunk_lod(cv)
	return w


func _chunk_first_lod_level(w: Node3D, c: Vector2i) -> int:
	var cv: ChunkView = w.chunks[c]
	for mmi in cv._lods:
		return (cv._lods[mmi] as ChunkView.LodState).level
	return -1


func _test_lod_after_cut_and_direct_paths() -> void:
	# Regression: normalized threshold 1.00 (switch_error = 1.0 / HYSTERESIS).
	# Sequence: 0.99 -> native safe skip at 0.80 -> direct call (_lod_cell and _lod_settle) at 1.01.
	# Both immediate safe skip (line 2333) and committed pending safe skip (line 2226) must match legacy.
	var orig_thresh := ModelLods.lod_threshold
	var orig_dist := ModelLods.distance_scale
	var orig_gen := ModelLods.level_generation
	var orig_full := ModelLods.full_detail
	var orig_settle := ViewAhead.settle_view
	var orig_world_trim: bool = bool(WorldMirror.get("native_main_trim"))
	var orig_cv_trim := ChunkView.native_main_trim
	ModelLods.full_detail = false
	ModelLods.lod_threshold = 1.0
	ModelLods.distance_scale = 1.0
	ViewAhead.settle_view = false
	ViewAhead.reset()
	ChunkView.zoom_guard_on = false
	var base := _make_test_lod_mesh()
	ModelLods._levels[base] = [[_make_test_lod_mesh(), 1.0 / ModelLods.HYSTERESIS, 0.0, 1.0]]
	ModelLods.level_generation += 1
	var sig := ChunkView.current_lod_sig()

	for mode in ["lod_cell", "lod_settle"]:
		for skip_path in ["immediate", "pending"]:
			var c_lead := Vector2i(0, 0)
			var c_test := Vector2i(1, 0)
			var wn := _make_lod_cut_world([c_lead, c_test], base)
			var wl := _make_lod_cut_world([c_lead, c_test], base)
			var hot: RefCounted = wn._sync_lod_hot()
			# Step 1: both worlds start at allowed = 0.99 (level 0, safe interval [0.0, 1.00)).
			WorldMirror.native_main_trim = true
			ChunkView.native_main_trim = true
			(wn.chunks[c_test] as ChunkView).update_lods(Vector3.ZERO, 0.0, 0.99, 0.0)
			(wn.chunks[c_lead] as ChunkView).update_lods(Vector3.ZERO, 0.0, 0.99, 0.0)
			WorldMirror.native_main_trim = false
			ChunkView.native_main_trim = false
			(wl.chunks[c_test] as ChunkView).update_lods(Vector3.ZERO, 0.0, 0.99, 0.0)
			(wl.chunks[c_lead] as ChunkView).update_lods(Vector3.ZERO, 0.0, 0.99, 0.0)
			# Step 2: allowed = 0.80 (native safe-skips c_test; legacy updates c_test._lod_allowed to 0.80).
			if skip_path == "immediate":
				hot.select_lod_updates(PackedInt32Array([c_test.x, c_test.y]), Vector3.ZERO, 0.0, 0.80,
					PackedVector3Array(), false, Vector2.ZERO, Vector3.ZERO, 0.0, -1.0, 0.0,
					ModelLods.level_generation, sig, ChunkView.LOD_LOOK_AGAIN,
					ChunkView.SIZE, ChunkView.LOD_HEIGHT, false, {})
			else:
				# Force c_lead selected first so c_test takes the pending_safe_allowed_ + lod_commit_safe_allowed path.
				hot.lod_upsert_chunk(c_lead.x, c_lead.y, true, true, false, false, ModelLods.level_generation, 1.25, 0.0, 1.0, sig)
				hot.select_lod_updates(PackedInt32Array([c_lead.x, c_lead.y, c_test.x, c_test.y]), Vector3.ZERO, 0.0, 0.80,
					PackedVector3Array(), false, Vector2.ZERO, Vector3.ZERO, 0.0, -1.0, 0.0,
					ModelLods.level_generation, sig, ChunkView.LOD_LOOK_AGAIN,
					ChunkView.SIZE, ChunkView.LOD_HEIGHT, false, {})
				hot.lod_commit_safe_allowed(-1)
			(wl.chunks[c_test] as ChunkView).update_lods(Vector3.ZERO, 0.0, 0.80, 0.0)
			# Step 3: direct call at 1.01 (cut across normalized 1.00 threshold).
			WorldMirror.native_main_trim = true
			ChunkView.native_main_trim = true
			if mode == "lod_cell":
				wn._lod_cell(c_test, Vector3.ZERO, 0.0, 1.01, true, false)
			else:
				wn._lod_settle(Vector3.ZERO, 0.0, 1.01)
			WorldMirror.native_main_trim = false
			ChunkView.native_main_trim = false
			if mode == "lod_cell":
				wl._lod_cell(c_test, Vector3.ZERO, 0.0, 1.01, true, false)
			else:
				wl._lod_settle(Vector3.ZERO, 0.0, 1.01)
			var lv_n := _chunk_first_lod_level(wn, c_test)
			var lv_l := _chunk_first_lod_level(wl, c_test)
			_check(lv_n == lv_l and lv_n == 1,
				"LOD %s after %s safe-skip (0.99->0.80->1.01) matches legacy (native=%d legacy=%d)" % [mode, skip_path, lv_n, lv_l])
			# Negative control: 0.99 -> safe skip 0.80 -> direct call 0.81 stays skipped (matching legacy).
			var c_neg := c_test
			wn.reset()
			wl.reset()
			root.remove_child(wn)
			root.remove_child(wl)
			wn.free()
			wl.free()
			if mode == "lod_cell" and skip_path == "immediate":
				var wn2 := _make_lod_cut_world([c_neg], base)
				var wl2 := _make_lod_cut_world([c_neg], base)
				var hot2: RefCounted = wn2._sync_lod_hot()
				WorldMirror.native_main_trim = true
				ChunkView.native_main_trim = true
				(wn2.chunks[c_neg] as ChunkView).update_lods(Vector3.ZERO, 0.0, 0.99, 0.0)
				hot2.select_lod_updates(PackedInt32Array([c_neg.x, c_neg.y]), Vector3.ZERO, 0.0, 0.80,
					PackedVector3Array(), false, Vector2.ZERO, Vector3.ZERO, 0.0, -1.0, 0.0,
					ModelLods.level_generation, sig, ChunkView.LOD_LOOK_AGAIN,
					ChunkView.SIZE, ChunkView.LOD_HEIGHT, false, {})
				wn2._lod_cell(c_neg, Vector3.ZERO, 0.0, 0.81, true, false)
				WorldMirror.native_main_trim = false
				ChunkView.native_main_trim = false
				(wl2.chunks[c_neg] as ChunkView).update_lods(Vector3.ZERO, 0.0, 0.99, 0.0)
				(wl2.chunks[c_neg] as ChunkView).update_lods(Vector3.ZERO, 0.0, 0.80, 0.0)
				wl2._lod_cell(c_neg, Vector3.ZERO, 0.0, 0.81, true, false)
				var a_n: float = (wn2.chunks[c_neg] as ChunkView)._lod_allowed
				var a_l: float = (wl2.chunks[c_neg] as ChunkView)._lod_allowed
				_check(is_equal_approx(a_n, 0.80) and is_equal_approx(a_l, 0.80),
					"LOD negative control 0.99->0.80->0.81 keeps _lod_allowed=0.80 (native=%.2f legacy=%.2f)" % [a_n, a_l])
				wn2.reset()
				wl2.reset()
				root.remove_child(wn2)
				root.remove_child(wl2)
				wn2.free()
				wl2.free()

	ModelLods._levels.erase(base)
	ModelLods.lod_threshold = orig_thresh
	ModelLods.distance_scale = orig_dist
	ModelLods.level_generation = orig_gen
	ModelLods.full_detail = orig_full
	ViewAhead.settle_view = orig_settle
	WorldMirror.native_main_trim = orig_world_trim
	ChunkView.native_main_trim = orig_cv_trim


func _test_anim_look_timer_reregister() -> void:
	# Regression: re-registering a chunk (e.g. world.gd after partial add_pending) must carry forward
	# remaining C++ look_timer for retained roboport/hatch groups, honor explicit look changes,
	# discard removed groups, and load fresh timers for replacement groups.
	var anim := Anim.new()
	root.add_child(anim)
	var nat: RefCounted = anim._ensure_native()
	var cv := ChunkView.new()
	cv.coord = Vector2i(0, 0)
	var g_robo := _make_anim_group(Anim.KIND_ROBOPORT, Vector3(16, 0, 16), 9001)
	var g_hatch := _make_anim_group(Anim.KIND_HATCH, Vector3(18, 0, 16), 9002)
	cv.anim_tick_groups.append(g_robo)
	cv.anim_tick_groups.append(g_hatch)
	anim.register_chunk(cv)
	g_robo.look = 0.10
	g_hatch.look = 0.10

	# Two 0.06 s updates with register_chunk between them: must become due on the second update.
	var s1: Array = nat.anim_tick_select_registered(Vector2(16, 16), 40.0, 96.0, 0.06, false, {}, {}, {})
	_check((s1[0] as Array).is_empty(), "anim look timer not due after 0.06 s of 0.10 s")
	anim.register_chunk(cv)
	var s2: Array = nat.anim_tick_select_registered(Vector2(16, 16), 40.0, 96.0, 0.06, false, {}, {}, {})
	_check((s2[0] as Array).size() == 2,
		"anim look timer carries forward across re-register and becomes due on second 0.06 s update (got %d)" % (s2[0] as Array).size())

	# Repeated slices: 0.25 s across five 0.06 s updates with re-register after every slice.
	g_robo.look = 0.25
	g_hatch.look = 0.25
	var due_at := -1
	for i in 6:
		var sr: Array = nat.anim_tick_select_registered(Vector2(16, 16), 40.0, 96.0, 0.06, false, {}, {}, {})
		if (sr[0] as Array).size() == 2:
			due_at = i + 1
			break
		anim.register_chunk(cv)
	_check(due_at == 5, "anim look timer 0.25 s across repeated re-registered 0.06 s slices fires on slice 5 (got %d)" % due_at)

	# Explicit look change via setter (same value 0.10 resets elapsed countdown).
	g_robo.look = 0.10
	nat.anim_tick_select_registered(Vector2(16, 16), 40.0, 96.0, 0.06, false, {}, {}, {})
	g_robo.look = 0.10 # explicit reset to same value
	anim.register_chunk(cv)
	var s_rst1: Array = nat.anim_tick_select_registered(Vector2(16, 16), 40.0, 96.0, 0.06, false, {}, {}, {})
	var s_rst2: Array = nat.anim_tick_select_registered(Vector2(16, 16), 40.0, 96.0, 0.06, false, {}, {}, {})
	_check(not (s_rst1[0] as Array).has(g_robo) and (s_rst2[0] as Array).has(g_robo),
		"anim explicit setter reset to same value 0.10 reloads timer")

	# Explicit look change bypassing setter is honored on re-register.
	g_robo.look = 0.50
	var old_sl := g_robo._look_slot
	g_robo._look_slot = -1
	g_robo.look = 0.05
	g_robo._look_slot = old_sl
	anim.register_chunk(cv)
	var s_byp: Array = nat.anim_tick_select_registered(Vector2(16, 16), 40.0, 96.0, 0.06, false, {}, {}, {})
	_check((s_byp[0] as Array).has(g_robo), "anim explicit look change bypassing setter honored on re-register")

	# Replacement group at same slot gets its own timer; removed group is discarded.
	var g_repl := _make_anim_group(Anim.KIND_ROBOPORT, Vector3(16, 0, 16), 9003)
	g_repl.look = 0.20
	g_robo.look = 0.0
	cv.anim_tick_groups.clear()
	cv.anim_tick_groups.append(g_repl)
	anim.register_chunk(cv)
	var s_rep1: Array = nat.anim_tick_select_registered(Vector2(16, 16), 40.0, 96.0, 0.06, false, {}, {}, {})
	_check((s_rep1[0] as Array).is_empty() and not (s_rep1[0] as Array).has(g_robo),
		"anim replacement group loads own timer and removed group is discarded")

	# Re-adding previously removed group reloads fresh timer (old state was discarded).
	g_robo.look = 0.10
	cv.anim_tick_groups.append(g_robo)
	anim.register_chunk(cv)
	var s_readd: Array = nat.anim_tick_select_registered(Vector2(16, 16), 40.0, 96.0, 0.06, false, {}, {}, {})
	_check(not (s_readd[0] as Array).has(g_robo), "anim re-added removed group uses fresh timer")

	cv.free()
	root.remove_child(anim)
	anim.free()
