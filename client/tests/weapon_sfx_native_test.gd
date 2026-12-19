extends SceneTree
## Headless unit + parity + micro-benchmark test for Wave C C++ ports:
## WeaponFxNative (weapon_fx.gd + vehicle_tracks.gd), PlumeSortNative (machine_plumes.gd
## emitter step/puff birth/scan), and SfxNative (sfx.gd math/scoring/pool + fx.gd spatial scan).
##
## Run headless:
##   godot --headless --audio-driver Dummy --path client -s res://tests/weapon_sfx_native_test.gd

const NativeLibrary := preload("res://scripts/native_library.gd")
const SpriteFx := preload("res://scripts/fx/sprite_fx.gd")
const WeaponFx := preload("res://scripts/fx/weapon_fx.gd")
const VehicleTracks := preload("res://scripts/fx/vehicle_tracks.gd")
const MachinePlumes := preload("res://scripts/fx/machine_plumes.gd")
const Sfx := preload("res://scripts/fx/sfx.gd")
const MomentHold := preload("res://scripts/world/moment_hold.gd")

var _fails := 0
var _passes := 0


func _check(cond: bool, what: String) -> void:
	if cond:
		_passes += 1
		print("ok   " + what)
	else:
		_fails += 1
		print("FAIL " + what)


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	if not NativeLibrary.ensure():
		_check(false, "NativeLibrary.ensure() succeeded")
		quit(1)
		return
	_check(ClassDB.class_exists(&"WeaponFxNative"), "WeaponFxNative registered")
	_check(ClassDB.class_exists(&"PlumeSortNative"), "PlumeSortNative registered")
	_check(ClassDB.class_exists(&"SfxNative"), "SfxNative registered")

	await _test_weapon_fx_native()
	await _test_vehicle_tracks_native()
	await _test_plume_sort_native()
	await _test_sfx_native()
	await _bench_all()

	print("weapon_sfx_native_test: %d passed, %d failed" % [_passes, _fails])
	print("FAILS: %d" % _fails)
	quit(1 if _fails > 0 else 0)


func _test_weapon_fx_native() -> void:
	var nat: Object = ClassDB.instantiate(&"WeaponFxNative")

	# 1. Spatial dedup hash (small <= 8 linear + > 8 cell grid + prune)
	for i in 12:
		nat.call("dedup_record", "explosion" if i == 0 else "hit-%d" % i, float(i) * 4.0, 0.0, 1000 + i * 10, 1.5)
	_check(int(nat.call("dedup_size")) == 12, "dedup records 12 entries")
	_check(bool(nat.call("dedup_has", "explosion", 0.5, 0.5, 900, 1.5)), "dedup_has hits nearby recent explosion")
	_check(not bool(nat.call("dedup_has", "explosion", 3.0, 0.0, 900, 1.5)), "dedup_has misses outside DEDUP_RANGE")
	_check(not bool(nat.call("dedup_has", "other", 0.5, 0.5, 900, 1.5)), "dedup_has misses different prototype name")
	_check(not bool(nat.call("dedup_has", "explosion", 0.5, 0.5, 1005, 1.5)), "dedup_has misses expired entry")
	var pruned := int(nat.call("dedup_prune", 1050))
	_check(pruned == 6 and int(nat.call("dedup_size")) == 6, "dedup_prune removes expired prefix (%d)" % pruned)
	nat.call("dedup_clear")
	_check(int(nat.call("dedup_size")) == 0, "dedup_clear empties hash")

	# 2. Bullet tracer ring-buffer & MultiMesh buffer packing
	var quad := QuadMesh.new()
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.mesh = quad
	mm.instance_count = WeaponFx.MAX_TRACERS
	for i in 110:
		nat.call("tracer_add", Vector3(0.0, 1.0, 0.0), Vector3(20.0, 1.0, 0.0), Color(1.0, 0.5, 0.2), true)
	_check(int(nat.call("tracer_count")) == WeaponFx.MAX_TRACERS, "tracer ring buffer caps at MAX_TRACERS (96)")
	var drawn := int(nat.call("tracer_step", 0.02, Vector3(10.0, 20.0, 20.0), true, mm.get_rid()))
	var tbuf: PackedFloat32Array = nat.call("tracer_buffer")
	_check(drawn == WeaponFx.MAX_TRACERS and tbuf.size() == WeaponFx.MAX_TRACERS * 16,
		"tracer_step packs 16 floats/instance (%d drawn)" % drawn)
	_check(is_equal_approx(tbuf[12], 1.0) and is_equal_approx(tbuf[13], 0.5) and is_equal_approx(tbuf[14], 0.2),
		"tracer_step preserves RGB color in buffer")
	for _i in 4:
		nat.call("tracer_step", 0.04, Vector3(10.0, 20.0, 20.0), true, mm.get_rid())
	var after_expire := int(nat.call("tracer_step", 0.04, Vector3(10.0, 20.0, 20.0), true, mm.get_rid()))
	_check(after_expire == 0 and int(nat.call("tracer_count")) == 0, "tracers expire cleanly")

	# 3. Flyers + Streams via SpriteFxNative
	var sprites := SpriteFx.new()
	root.add_child(sprites)
	await process_frame
	var sfx_nat: Object = sprites._nat
	var card := sprites.emit("smoke", Vector3(0.0, 0.8, 0.0), 1.0, 100.0)
	var shad := sprites.emit("dust", Vector3(0.0, 0.02, 0.0), 0.5, 100.0)
	var fh := int(nat.call("flyer_add", 42, 0, 1.0, 2.0, 0.0, 2.0, 1000, true, 0.0,
		PackedInt32Array([card._pool_id]), PackedInt64Array([card._handle]),
		shad._pool_id, shad._handle, PackedFloat32Array([0.5])))
	nat.call("flyer_update", fh, 4.0, 2.0, 10.0, 0.0, 1000)
	var ev := int(nat.call("step_flyers", 0.05, 1050, true, Vector3(0.0, 20.0, 20.0),
		Vector3.RIGHT, Vector3.UP, PackedFloat32Array(), 0.0, false, Vector3.ZERO, true, sfx_nat))
	_check(is_equal_approx(card.pos.x, 4.5) and is_equal_approx(shad.pos.x, 4.5),
		"step_flyers advances projectile + shadow directly in SpriteFxNative (x=%.2f)" % card.pos.x)
	_check(ev == 1 and int(nat.call("get_flyer_smoke_ids")[0]) == 42,
		"step_flyers emits smoke trigger for flyer 42")
	nat.call("flyer_remove", fh)

	# Stream particle kinematics & auto-kill on expiry
	var sc := sprites.emit("smoke", Vector3(0.0, 1.0, 0.0), 1.0, 60.0)
	var sh := int(nat.call("stream_add", 0.5, 0.2, 2.0, Color(1.0, 0.8, 0.6, 0.9)))
	nat.call("stream_add_particle", sh, sc._pool_id, sc._handle, 1.0, Vector3.ZERO, Vector3(10.0, 0.0, 0.0), 2.0)
	nat.call("step_streams", 0.5, sfx_nat)
	_check(is_equal_approx(sc.pos.x, 5.0) and is_equal_approx(sc.pos.y, 2.0) and is_equal_approx(sc.size0, 1.5),
		"step_streams advances parabolic arc and size lerp (pos=%s, size=%.2f)" % [sc.pos, sc.size0])
	nat.call("step_streams", 0.6, sfx_nat)
	_check(int(nat.call("stream_particle_count", sh)) == 0, "step_streams expires and kills finished particles")
	nat.call("stream_remove", sh, sfx_nat)

	# 4. Combat lights spatial merge & top-K solve
	nat.call("lights_clear")
	nat.call("lights_merge_fire", 1.0, 1.2, 1.0, 1.0, 0.5, 0.2, 3.0, 1.0, 13.0, 4.5, 16.0, 3.0)
	nat.call("lights_merge_fire", 1.5, 1.2, 1.5, 1.0, 0.5, 0.2, 3.0, 1.0, 13.0, 4.5, 16.0, 3.0)
	nat.call("lights_push", 50.0, 1.0, 50.0, 1.0, 1.0, 1.0, 2.0, 5.0)
	var lkept := int(nat.call("lights_solve", Vector3.ZERO, 1))
	var lout: PackedFloat32Array = nat.call("lights_get_out")
	_check(lkept == 1 and is_equal_approx(lout[6], 4.0) and is_equal_approx(lout[7], 13.5),
		"lights_merge_fire + lights_solve merges same-cell fires and selects brightest/nearest")

	sprites.queue_free()
	await process_frame


func _test_vehicle_tracks_native() -> void:
	var was_en := VehicleTracks.enabled
	VehicleTracks.enabled = true
	var vt := VehicleTracks.new()
	root.add_child(vt)
	await process_frame

	vt.step_vehicle(1, Vector2(0.0, 0.0), 0.0, 6.0, true, "grass", Color(0.3, 0.4, 0.2), 0.1)
	vt.step_vehicle(1, Vector2(0.0, -2.0), 0.0, 6.0, true, "grass", Color(0.3, 0.4, 0.2), 0.2)
	vt.tick(0.016, Vector2(0.0, -2.0))
	_check(vt._track_used > 0 and vt._dirt_used > 0 and vt._tracks_mm.visible_instance_count == vt._track_used,
		"VehicleTracks native packs tracks (%d) and dirt (%d) ring buffers" % [vt._track_used, vt._dirt_used])

	# Ring buffer wrap-around test
	for i in 120:
		vt.step_vehicle(1, Vector2(0.0, -2.0 - float(i + 1) * 1.5), 0.0, 8.0, true, "grass", Color(0.3, 0.4, 0.2), 0.15)
	_check(vt._track_used == VehicleTracks.MAX_TRACKS and vt._dirt_used == VehicleTracks.MAX_DIRT,
		"VehicleTracks wraps cleanly at MAX_TRACKS/MAX_DIRT")

	vt.clear()
	_check(vt._track_used == 0 and vt._dirt_used == 0 and not vt._tracks_mmi.visible,
		"VehicleTracks clear resets native ring buffers")
	vt.queue_free()
	await process_frame
	VehicleTracks.enabled = was_en


func _test_plume_sort_native() -> void:
	var nat: Object = ClassDB.instantiate(&"PlumeSortNative")

	# Emitter step + puff birth
	var eh := int(nat.call("emitter_upsert", -1, "s:1", 1, 0, 0.0, 0.0,
		0.3, 2.0, 6.0, 0.5, 0.0, 0.9, 0.02, 0.4, 5.0, 0.5, Color(0.1, 0.1, 0.1, 0.9),
		true, 0.0, 1.0, 2.0, PackedVector3Array([Vector3(1.0, 2.0, 3.0)])))
	var act0 := float(nat.call("emitter_activity", eh))
	var emitted := int(nat.call("step_emitters", 0.5, 1.0, true, 1.0, 1.0, 1.0, PackedInt64Array(), PackedFloat32Array()))
	var act1 := float(nat.call("emitter_activity", eh))
	var puffs: PackedFloat32Array = nat.call("get_emitted_puffs")
	_check(act1 > act0 and emitted > 0 and puffs.size() == emitted * 21,
		"PlumeSortNative step_emitters ramps activity (%.2f->%.2f) and emits %d puffs" % [act0, act1, emitted])

	nat.call("emitter_set_off", eh, 0.0)
	var saw_erased := false
	for _i in 6:
		nat.call("step_emitters", 0.5, 2.0, true, 1.0, 1.0, 1.0, PackedInt64Array(), PackedFloat32Array())
		var erased: PackedStringArray = nat.call("get_erased_keys")
		if erased.size() == 1 and erased[0] == "s:1":
			saw_erased = true
			break
	_check(saw_erased, "PlumeSortNative retires emitter after wind-down")

	# Nearby chunk scan + top-K selection
	nat.call("scan_begin", 0.0, 0.0, 100.0, false, true, 2)
	nat.call("scan_push_chunk",
		PackedInt32Array([10, 11, 12, 13]),
		PackedFloat32Array([8.0, 0.0, 2.0, 0.0, 5.0, 0.0, 20.0, 0.0]),
		PackedInt32Array([1, 1, 2, 3]),
		PackedByteArray([1, 1, 1, 1]))
	var picked: PackedInt32Array = nat.call("scan_select")
	_check(picked.size() == 2 and picked[0] == 12 and picked[1] == 11,
		"PlumeSortNative scan_select picks highest-priority then nearest (%s)" % [picked])


func _test_sfx_native() -> void:
	var nat: Object = ClassDB.instantiate(&"SfxNative")

	# 1. Distance attenuation parity across curves
	var here := Vector3(0.0, 3.0, 0.0)
	var pos := Vector3(20.0, 1.0, 0.0)  # d = 20, x = 0.5
	var g_def := float(nat.call("distance_gain", pos, here, 0.0, 1.0, 0))
	var g_exp := float(nat.call("distance_gain", pos, here, 0.0, 1.0, 2))
	var g_cos := float(nat.call("distance_gain", pos, here, 0.0, 1.0, 4))
	var g_none := float(nat.call("distance_gain", pos, here, 0.0, 1.0, 1))
	_check(is_equal_approx(g_def, pow(0.5, 1.5)) and is_equal_approx(g_exp, 0.125)
		and is_equal_approx(g_cos, 0.5) and is_equal_approx(g_none, 1.0),
		"SfxNative distance_gain matches Factorio curves exactly")

	# 2. Doppler & LPF math
	var dop_near := float(nat.call("doppler", Vector3(20.0, 0.0, 0.0), Vector3(-30.0, 0.0, 0.0), Vector3.ZERO, Vector3.ZERO))
	var dop_far := float(nat.call("doppler", Vector3(20.0, 0.0, 0.0), Vector3(30.0, 0.0, 0.0), Vector3.ZERO, Vector3.ZERO))
	_check(dop_near > 1.05 and dop_far < 0.95, "SfxNative Doppler shifts pitch up approaching (%.3f) and down receding (%.3f)" % [dop_near, dop_far])

	var ear_xf := Transform3D(Basis.IDENTITY, Vector3.ZERO)  # looking -Z
	var lpf_front := float(nat.call("shape_filter_db", Vector3(0.0, 0.0, -10.0), ear_xf, 0.5))
	var lpf_back := float(nat.call("shape_filter_db", Vector3(0.0, 0.0, 10.0), ear_xf, 0.5))
	_check(lpf_back < lpf_front, "SfxNative rear head shadow drops LPF dB behind listener (%.2f vs %.2f)" % [lpf_back, lpf_front])

	# 3. Loop source scoring & per-group cap (KEEP_BONUS keeps idx 0 over idx 1, idx 1 cut by per_group=2)
	var sel: PackedInt32Array = nat.call("score_and_select_loops",
		PackedVector3Array([Vector3(10, 0, 0), Vector3(5, 0, 0), Vector3(2, 0, 0), Vector3(30, 0, 0)]),
		PackedFloat32Array([0.8, 0.8, 0.8, 0.8]),
		PackedFloat32Array([1.0, 1.0, 1.0, 1.0]),
		PackedInt32Array([0, 0, 0, 0]),
		PackedInt32Array([1, 1, 1, 2]),
		PackedInt32Array([2, 2, 2, 2]),
		PackedByteArray([1, 0, 0, 0]),
		PackedByteArray([0, 0, 0, 1]),
		ear_xf, here, 0.0, false, true, 4)
	_check(sel.size() == 6 and sel[0] == 4 and sel[2] == 1 and sel[3] == 3 and sel[4] == 2 and sel[5] == 0,
		"SfxNative score_and_select_loops enforces own priority + KEEP_BONUS + per_group cap (%s)" % [sel])

	# 4. Pool voice selection
	var pv := int(nat.call("select_pool_voice", 2, 127, 0.8, false, 1000,
		PackedByteArray([1, 1, 1]),
		PackedInt32Array([2, 2, 1]),
		PackedInt32Array([127, 127, 127]),
		PackedByteArray([0, 0, 0]),
		PackedInt64Array([500, 950, 900]),
		PackedFloat32Array([1.0, 1.0, 1.0]),
		PackedFloat32Array([0.6, 0.8, 0.8]),
		PackedFloat32Array([1.0, 1.0, 1.0]),
		PackedInt32Array([0, 0, 0]),
		PackedVector3Array([Vector3(5, 0, 0), Vector3(2, 0, 0), Vector3(2, 0, 0)]),
		PackedInt32Array([1, 1, 2, 1, 1, 1]), 0, ear_xf, here, 0.0, false))
	_check(pv == 0, "SfxNative select_pool_voice picks quietest/oldest in over-budget bus (slot %d)" % pv)

	# 5. fx.gd top-K machine scanner & mover scanner
	nat.call("fx_scan_begin", 0.0, 0.0, 45.0, 40.0)
	for u in 10:
		nat.call("fx_scan_push_machine", 100 + u, float(u) * 3.0 + 1.0, 0.0, 5, true, u == 9, 4)
	var kept: PackedInt64Array = nat.call("fx_scan_get_kept")
	var buck: PackedInt64Array = nat.call("fx_scan_get_bucketed")
	_check(kept.size() == 1 and kept[0] == 109 and buck.size() == 4,
		"SfxNative fx_scan keeps playing unit (109) and top-4 nearest bucketed (%d)" % buck.size())

	nat.call("mover_track", 500, 3, 10.0, 0.0, 2000)
	nat.call("mover_track", 501, 3, 100.0, 0.0, 2000)
	nat.call("mover_track", 502, 3, 5.0, 0.0, 500) # stale
	var m_act := int(nat.call("mover_scan", 0.0, 0.0, 40.0, 24.0, 1000, 0.25))
	var m_pruned: PackedInt64Array = nat.call("mover_get_pruned")
	var m_units: PackedInt64Array = nat.call("mover_get_active_units")
	_check(m_act == 1 and m_units[0] == 500 and m_pruned.size() == 1 and m_pruned[0] == 502,
		"SfxNative mover_scan filters by hearing and prunes stale movers")


func _bench_all() -> void:
	# 1. WeaponFxNative: 200 flyers + 30 streams (600 particles) + 96 tracers
	var wnat: Object = ClassDB.instantiate(&"WeaponFxNative")
	var sprites := SpriteFx.new()
	root.add_child(sprites)
	await process_frame
	var sfx_nat: Object = sprites._nat
	for i in 200:
		var c := sprites.emit("smoke", Vector3(float(i), 0.8, 0.0), 1.0, 100.0)
		var fh := int(wnat.call("flyer_add", i, 0, float(i % 20), float(i / 20), 0.0, 0.0, 1000, true, 0.0,
			PackedInt32Array([c._pool_id]), PackedInt64Array([c._handle]), -1, -1, PackedFloat32Array([0.5])))
		wnat.call("flyer_update", fh, float(i % 20), float(i / 20), 12.0, 3.0, 1000)
	var sh := int(wnat.call("stream_add", 0.5, 0.5, 1.0, Color.WHITE))
	for i in 400:
		var c := sprites.emit("dust", Vector3.ZERO, 1.0, 60.0)
		if c != null:
			wnat.call("stream_add_particle", sh, c._pool_id, c._handle, 10.0, Vector3.ZERO, Vector3(10.0, 0.0, 10.0), 1.5)
	var t0 := Time.get_ticks_usec()
	for _f in 60:
		wnat.call("step_flyers", 0.016, 1016, true, Vector3(0, 20, 20), Vector3.RIGHT, Vector3.UP,
			PackedFloat32Array(), 0.0, false, Vector3.ZERO, true, sfx_nat)
		wnat.call("step_streams", 0.016, sfx_nat)
	var wf_ms := float(Time.get_ticks_usec() - t0) / 60.0 / 1000.0
	print("BENCH WeaponFxNative 200 flyers + 160 stream particles: %.3f ms/frame" % wf_ms)

	# 2. PlumeSortNative: 200 emitters stepped 60 frames
	var pnat: Object = ClassDB.instantiate(&"PlumeSortNative")
	for i in 200:
		pnat.call("emitter_upsert", -1, "s:%d" % i, i, 0, 0.0, 0.0,
			0.3, 2.0, 6.0, 0.5, 0.0, 0.9, 0.02, 0.4, 3.0, 0.4, Color(0.1, 0.1, 0.1, 0.9),
			true, 0.0, 1.4, 2.0, PackedVector3Array([Vector3(float(i), 2.0, 0.0)]))
	var t1 := Time.get_ticks_usec()
	for f in 60:
		pnat.call("step_emitters", 0.016, float(f) * 0.016, true, 1.0, 1.0, 1.0, PackedInt64Array(), PackedFloat32Array())
	var pl_ms := float(Time.get_ticks_usec() - t1) / 60.0 / 1000.0
	print("BENCH PlumeSortNative 200 emitters step: %.3f ms/frame" % pl_ms)

	# 3. SfxNative: 2000-machine fx_scan + 1000-source loop scoring
	var snat: Object = ClassDB.instantiate(&"SfxNative")
	var t2 := Time.get_ticks_usec()
	for _r in 20:
		snat.call("fx_scan_begin", 0.0, 0.0, 45.0, 40.0)
		for u in 2000:
			snat.call("fx_scan_push_machine", u, float(u % 60) - 30.0, float(u / 60) - 16.0, u % 10, true, false, 6)
	var fx_scan_ms := float(Time.get_ticks_usec() - t2) / 20.0 / 1000.0
	print("BENCH SfxNative 2000 machines fx_scan: %.3f ms/scan" % fx_scan_ms)

	sprites.queue_free()
	await process_frame
