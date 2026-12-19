extends SceneTree
## BeltItemsNative (ItemCards.put_mv's steady-state fast path + multi-variant try_put +
## pack_draw_batch / pack_draw_arrays) against the GDScript _sync_mv_mmi / write() paths.
##   godot --headless --audio-driver Dummy --path client --log-file <abs>/godot.log -s res://tests/belt_items_native_test.gd

const ItemCards := preload("res://scripts/world/item_cards.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")


class VarItemCards:
	extends ItemCards
	var var_counts := {}

	func variant_count(item_id: int) -> int:
		return int(var_counts.get(item_id, 0))


var fails := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _make(native: bool, var_mode := false) -> Node3D:
	var c: ItemCards = VarItemCards.new() if var_mode else ItemCards.new()
	c.mv_mode = true
	c.mv_buf_getter = func(_id: int) -> PackedFloat32Array: return PackedFloat32Array()
	if not native:
		c._fast = null
	root.add_child(c)
	return c


func _buf(cap: int, seed_v: float) -> PackedFloat32Array:
	var b := PackedFloat32Array()
	b.resize(cap * ItemCards.STRIDE)
	for i in b.size():
		b[i] = seed_v + float(i) * 0.25
	return b


func _test_single_put_mv() -> void:
	var a := _make(true)
	var b := _make(false)
	check(a._fast != null and b._fast == null, "native instance on one side only")
	var bounds := AABB(Vector3(-32.0, -4.0, -32.0), Vector3(64.0, 16.0, 64.0))
	var cap := 600
	for c: Node3D in [a, b]:
		c.put_records(21, 0, 10, cap, bounds)
	var frames := 400
	var max_diff := 0.0
	var t_native := 0
	var t_gd := 0
	for f in frames:
		var vis := 1 + (f * 7) % (cap - 1)
		if f == 150:
			vis = 0  # (a hide: the slow path)
		var buf := _buf(cap, float(f))
		var t0 := Time.get_ticks_usec()
		a.put_mv(21, buf, vis, cap, bounds)
		t_native += Time.get_ticks_usec() - t0
		t0 = Time.get_ticks_usec()
		b.put_mv(21, buf, vis, cap, bounds)
		t_gd += Time.get_ticks_usec() - t0
		var ma: MultiMesh = (a._kinds[21] as MultiMeshInstance3D).multimesh
		var mb: MultiMesh = (b._kinds[21] as MultiMeshInstance3D).multimesh
		if ma.visible_instance_count != mb.visible_instance_count:
			check(false, "frame %d visible count %d vs %d" % [f, ma.visible_instance_count, mb.visible_instance_count])
		if vis > 0 and f % 20 == 0:
			var ba := RenderingServer.multimesh_get_buffer(ma.get_rid())
			var bb := RenderingServer.multimesh_get_buffer(mb.get_rid())
			check(ba.size() == bb.size(), "buffer sizes")
			for i in mini(ba.size(), bb.size()):
				max_diff = maxf(max_diff, absf(ba[i] - bb[i]))
		check(int(a._record_counts.get(21, -1)) == int(b._record_counts.get(21, -1)), "frame %d record counts" % f)
		check(int((a._mv_buffers[21] as Array)[1]) == int((b._mv_buffers[21] as Array)[1]), "frame %d mv entry vis" % f)
		check(a.mv_uploads == b.mv_uploads, "frame %d uploads %d vs %d" % [f, a.mv_uploads, b.mv_uploads])
	# A hidden kind must not upload on the fast path (it defers), then flush as before.
	(a._kinds[21] as MultiMeshInstance3D).visible = false
	(b._kinds[21] as MultiMeshInstance3D).visible = false
	var ua: int = a.mv_uploads
	a.put_mv(21, _buf(cap, 1.0), 5, cap, bounds)
	b.put_mv(21, _buf(cap, 1.0), 5, cap, bounds)
	check(a.mv_uploads == ua and a._mv_deferred.has(21) == b._mv_deferred.has(21), "hidden kind defers on both")
	# New bounds and a new cap go the slow path and agree.
	var bounds2 := AABB(Vector3(-16.0, -4.0, -16.0), Vector3(32.0, 16.0, 32.0))
	(a._kinds[21] as MultiMeshInstance3D).visible = true
	(b._kinds[21] as MultiMeshInstance3D).visible = true
	a._mv_deferred.erase(21)
	b._mv_deferred.erase(21)
	a.put_mv(21, _buf(cap, 2.0), 7, cap, bounds2)
	b.put_mv(21, _buf(cap, 2.0), 7, cap, bounds2)
	check((a._kinds[21] as MultiMeshInstance3D).multimesh.custom_aabb == (b._kinds[21] as MultiMeshInstance3D).multimesh.custom_aabb, "bounds change agrees")
	print("belt_items_native_test: %d frames, max buffer diff %.6f, put_mv native %.3f ms total (%.1f us/call), GDScript %.3f ms total (%.1f us/call)" % [
		frames, max_diff, t_native / 1000.0, float(t_native) / frames, t_gd / 1000.0, float(t_gd) / frames])
	check(max_diff == 0.0, "buffers identical")
	a.queue_free()
	b.queue_free()


func _test_multi_variant_put_mv() -> void:
	var orig_mode := ItemCards.lattice_variants_mode
	ItemCards.lattice_variants_mode = "close"
	var a := _make(true, true) as VarItemCards
	var b := _make(false, true) as VarItemCards
	for c: VarItemCards in [a, b]:
		c.record_tex = 1
		c.var_counts[42] = 3
	var bounds := AABB(Vector3(-32.0, -4.0, -32.0), Vector3(64.0, 16.0, 64.0))
	var cap := 128
	for c: VarItemCards in [a, b]:
		c.put_records(42, 0, 12, cap, bounds)
	var step := ItemCards.VARIANT_STEP
	var max_diff := 0.0
	for f in 40:
		var vis := 0 if f == 20 else (6 + (f * 5) % (cap - 6))
		var buf := _buf(cap, float(f + 1))
		var ra := a.put_mv(42, buf, vis, cap, bounds, true, 1)
		var rb := b.put_mv(42, buf, vis, cap, bounds, true, 1)
		if f == 2:
			check(a._fast.registered_count() == 1, "multi-variant lattice kind registers with BeltItemsNative")
			check(ra == 2, "multi-variant steady put_mv returns 2 (got %d, rb=%d)" % [ra, rb])
		for v in 3:
			var key := 42 + v * step
			var ma := a._kinds[key] as MultiMeshInstance3D
			var mb := b._kinds[key] as MultiMeshInstance3D
			check(ma.visible == mb.visible, "variant %d frame %d visibility matches (%s vs %s)" % [v, f, ma.visible, mb.visible])
			check(ma.multimesh.visible_instance_count == mb.multimesh.visible_instance_count,
				"variant %d frame %d visible_instance_count matches" % [v, f])
			if vis > 0 and f % 10 == 0:
				var ba := RenderingServer.multimesh_get_buffer(ma.multimesh.get_rid())
				var bb := RenderingServer.multimesh_get_buffer(mb.multimesh.get_rid())
				for i in mini(ba.size(), bb.size()):
					max_diff = maxf(max_diff, absf(ba[i] - bb[i]))
		check(a.mv_uploads == b.mv_uploads, "multi-variant frame %d mv_uploads %d vs %d" % [f, a.mv_uploads, b.mv_uploads])

	# Toggling variants off -> registers primary only; back on -> registers all 3 again.
	a.set_lattice_variants_active(false)
	b.set_lattice_variants_active(false)
	var buf_off := _buf(cap, 99.0)
	a.put_mv(42, buf_off, 14, cap, bounds, true, 1)
	b.put_mv(42, buf_off, 14, cap, bounds, true, 1)
	check(not (a._kinds[42 + step] as MultiMeshInstance3D).visible and not (a._kinds[42 + 2 * step] as MultiMeshInstance3D).visible,
		"multi-variant active=false hides extra variants")
	var up_before := a.mv_uploads
	a.put_mv(42, _buf(cap, 100.0), 16, cap, bounds, true, 1)
	b.put_mv(42, _buf(cap, 100.0), 16, cap, bounds, true, 1)
	check(a.mv_uploads == up_before + 1 and a.mv_uploads == b.mv_uploads,
		"multi-variant active=false fast path uploads 1 MMI only (%d vs %d)" % [a.mv_uploads, b.mv_uploads])

	# extra_lat band mask rule: when (_lod_band_mask & 1) == 0, extra_lat variants stay hidden while primary updates.
	a.set_lattice_variants_active(true)
	b.set_lattice_variants_active(true)
	a._dist_lods[42 + step] = {"extra_lat": true}
	a._dist_lods[42 + 2 * step] = {"extra_lat": true}
	b._dist_lods[42 + step] = {"extra_lat": true}
	b._dist_lods[42 + 2 * step] = {"extra_lat": true}
	a._lod_band_mask = 2
	b._lod_band_mask = 2
	a._fast_invalidate()
	a.put_mv(42, _buf(cap, 101.0), 18, cap, bounds, true, 1)
	b.put_mv(42, _buf(cap, 101.0), 18, cap, bounds, true, 1)
	check(not (a._kinds[42 + step] as MultiMeshInstance3D).visible and a.mv_uploads == b.mv_uploads,
		"extra_lat with band0 bit off keeps extra variants hidden")
	a._lod_band_mask = 1
	b._lod_band_mask = 1
	a.put_mv(42, _buf(cap, 102.0), 20, cap, bounds, true, 1)
	b.put_mv(42, _buf(cap, 102.0), 20, cap, bounds, true, 1)
	check((a._kinds[42 + step] as MultiMeshInstance3D).visible and a.mv_uploads == b.mv_uploads,
		"extra_lat with band0 bit restored brings extra variants back on fast-path fallback")
	check(max_diff == 0.0, "multi-variant buffers identical (max_diff=%.6f)" % max_diff)
	ItemCards.lattice_variants_mode = orig_mode
	a.queue_free()
	b.queue_free()


func _test_pack_draw_and_bench() -> void:
	var native: Object = ClassDB.instantiate(&"BeltItemsNative")
	const N := 2000
	var pos_arr: Array = []
	var yaw_arr: Array = []
	var pos_packed := PackedVector3Array()
	var yaw_packed := PackedFloat32Array()
	pos_arr.resize(N)
	pos_packed.resize(N)
	for i in N:
		var p := Vector3(float(i % 64) * 0.5, 0.25 + float(i % 3) * 0.1, float(i / 64) * 0.5)
		pos_arr[i] = p
		pos_packed[i] = p
		if i < N - 150:
			var a := float(i % 17) * 0.19 - 1.5
			yaw_arr.append(a)
			yaw_packed.append(a)
	var lift := Vector3(0.0, 0.04, 0.0)
	var pre_cap := N + 128
	var ref := PackedFloat32Array()
	ref.resize(pre_cap * ItemCards.STRIDE)
	for i in N:
		var a: float = yaw_arr[i] if i < yaw_arr.size() else 0.0
		ItemCards.write(ref, i * ItemCards.STRIDE, pos_arr[i] + lift, cos(a), sin(a), Vector3.ZERO)

	var buf_arrays := PackedFloat32Array()
	buf_arrays.resize(pre_cap * ItemCards.STRIDE)
	buf_arrays = native.call("pack_draw_arrays", pos_arr, yaw_arr, lift, buf_arrays)
	var buf_batch := PackedFloat32Array()
	buf_batch.resize(pre_cap * ItemCards.STRIDE)
	buf_batch = native.call("pack_draw_batch", pos_packed, yaw_packed, lift, buf_batch)
	check(buf_arrays.size() == pre_cap * ItemCards.STRIDE and buf_batch.size() == pre_cap * ItemCards.STRIDE,
		"pack_draw preserves pre-allocated buffer capacity (%d, %d)" % [buf_arrays.size(), buf_batch.size()])
	var err_arr := 0.0
	var err_bat := 0.0
	for i in N * ItemCards.STRIDE:
		err_arr = maxf(err_arr, absf(buf_arrays[i] - ref[i]))
		err_bat = maxf(err_bat, absf(buf_batch[i] - ref[i]))
	check(err_arr < 1e-6 and err_bat < 1e-6, "pack_draw_arrays (%.6f) & pack_draw_batch (%.6f) match ItemCards.write()" % [err_arr, err_bat])

	# ItemCards.draw() public API verification
	var cards := ItemCards.new()
	root.add_child(cards)
	cards.draw({7: pos_arr.slice(0, 64)}, {7: yaw_arr.slice(0, 50)})
	var mmi := cards._kinds[7] as MultiMeshInstance3D
	check(mmi.multimesh.visible_instance_count == 64, "ItemCards.draw() sets visible_instance_count=64")
	var drawn := RenderingServer.multimesh_get_buffer(mmi.multimesh.get_rid())
	var up := cards.lift(7)
	var draw_err := 0.0
	var tmp := PackedFloat32Array()
	tmp.resize(64 * ItemCards.STRIDE)
	for i in 64:
		var a: float = yaw_arr[i] if i < 50 else 0.0
		ItemCards.write(tmp, i * ItemCards.STRIDE, pos_arr[i] + up, cos(a), sin(a), Vector3.ZERO)
	for i in 64 * ItemCards.STRIDE:
		draw_err = maxf(draw_err, absf(drawn[i] - tmp[i]))
	check(draw_err < 1e-6, "ItemCards.draw() MultiMesh buffer matches write() (err=%.6f)" % draw_err)
	cards.queue_free()

	# Micro-benchmark: 2,000 items x 200 calls
	const ITERS := 200
	var t0 := Time.get_ticks_usec()
	for _k in ITERS:
		buf_arrays = native.call("pack_draw_arrays", pos_arr, yaw_arr, lift, buf_arrays)
	var t_nat_arr := Time.get_ticks_usec() - t0
	t0 = Time.get_ticks_usec()
	for _k in ITERS:
		buf_batch = native.call("pack_draw_batch", pos_packed, yaw_packed, lift, buf_batch)
	var t_nat_bat := Time.get_ticks_usec() - t0
	t0 = Time.get_ticks_usec()
	for _k in ITERS:
		var o := 0
		for i in N:
			var a: float = yaw_arr[i] if i < yaw_arr.size() else 0.0
			ItemCards.write(ref, o, pos_arr[i] + lift, cos(a), sin(a), Vector3.ZERO)
			o += ItemCards.STRIDE
	var t_gd := Time.get_ticks_usec() - t0
	print("pack_draw bench (%d items x %d): native arrays %.2f ms (%.1f us/call), native batch %.2f ms (%.1f us/call), GDScript %.2f ms (%.1f us/call)" % [
		N, ITERS, t_nat_arr / 1000.0, float(t_nat_arr) / ITERS, t_nat_bat / 1000.0, float(t_nat_bat) / ITERS, t_gd / 1000.0, float(t_gd) / ITERS])


func _initialize() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_exists(&"BeltItemsNative"):
		print("SKIP: BeltItemsNative not in the loaded library")
		quit(0)
		return
	_test_single_put_mv()
	_test_multi_variant_put_mv()
	_test_pack_draw_and_bench()
	print("belt_items_native_test: %s" % ("PASS" if fails == 0 else "%d FAIL" % fails))
	quit(1 if fails > 0 else 0)
