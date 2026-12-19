extends SceneTree
## Unit and micro-benchmark tests for LightCullNative and EnvironmentNative.
## Run headless:
##   godot --headless --audio-driver Dummy --path client -s res://tests/lights_env_native_test.gd

const NativeLibrary := preload("res://scripts/native_library.gd")

var _passes := 0
var _fails := 0


func _check(cond: bool, what: String) -> void:
	if cond:
		_passes += 1
	else:
		_fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	if not NativeLibrary.ensure():
		print("FAIL: NativeLibrary.ensure() failed")
		quit(1)
		return
	_check(ClassDB.class_exists(&"LightCullNative"), "LightCullNative registered")
	_check(ClassDB.class_exists(&"EnvironmentNative"), "EnvironmentNative registered")
	if _fails > 0:
		quit(1)
		return

	_test_light_cull_native()
	_test_sun_shadows_math()
	_test_environment_fluids_ghosts_fog()
	_test_environment_pollution()
	_test_environment_rockets_vfx()

	print("LIGHTS_ENV_NATIVE_TEST: %d passed, %d failed" % [_passes, _fails])
	quit(1 if _fails > 0 else 0)


func _test_light_cull_native() -> void:
	var nat: Variant = ClassDB.instantiate(&"LightCullNative")

	# Frustum + smooth_fade + glow_tint
	var planes: Array[Plane] = [
		Plane(Vector3(1, 0, 0), 10.0),
		Plane(Vector3(-1, 0, 0), 10.0),
		Plane(Vector3(0, 0, 1), 10.0),
		Plane(Vector3(0, 0, -1), 10.0),
	]
	var fpacked: PackedFloat32Array = nat.build_frustum(planes, Vector3.ZERO)
	_check(fpacked.size() == 16, "build_frustum packs 4 valid planes")
	_check(bool(nat.point_in_frustum(fpacked, Vector3(0, 0, 0), 0.5)), "origin inside frustum")
	_check(not bool(nat.point_in_frustum(fpacked, Vector3(20, 0, 0), 1.0)), "far point outside frustum")
	_check(is_equal_approx(float(nat.smooth_fade(10.0, 20.0, 10.0)), 1.0), "smooth_fade lo=1")
	_check(is_equal_approx(float(nat.smooth_fade(10.0, 20.0, 20.0)), 0.0), "smooth_fade hi=0")
	_check(is_equal_approx(float(nat.smooth_fade(10.0, 20.0, 15.0)), 0.5), "smooth_fade mid=0.5")

	var gt: Color = nat.glow_tint(Color(1.0, 0.2, 0.1), Color(1.05, 0.98, 0.82))
	_check(gt.r > gt.g and gt.g > gt.b and is_equal_approx(gt.a, 1.0), "glow_tint preserves warm red tint")

	# Lamp culling & packing
	var n_lamps := 4096
	var pos := PackedVector2Array()
	var cols := PackedColorArray()
	var flgs := PackedByteArray()
	pos.resize(n_lamps)
	cols.resize(n_lamps)
	flgs.resize(n_lamps)
	for i in n_lamps:
		var ang := float(i) * 0.13
		var rad := 2.0 + float(i % 120) * 1.5
		pos[i] = Vector2(cos(ang) * rad, sin(ang) * rad)
		cols[i] = Color(0.2, 0.9, 0.3) if (i % 5 == 0) else Color.WHITE
		flgs[i] = (2 if (i % 5 == 0) else 0) | (1 if (i % 7 == 0) else 0)

	var t0 := Time.get_ticks_usec()
	var lit: int = int(nat.cull_lamps(pos, Vector2.ZERO, 96.0, 36.0, 18.0, 0.9, 2048, true, fpacked))
	var cull_us := Time.get_ticks_usec() - t0
	_check(lit == 2048, "cull_lamps respects max_bulbs cap (got %d)" % lit)
	var ord: PackedInt32Array = nat.get_order()
	var buckets: PackedInt32Array = nat.get_buckets()
	_check(ord.size() == lit and buckets.size() == lit, "cull_lamps order/buckets match lit")
	_check(buckets[0] == 0, "nearest in-frustum lamp has bucket 0")

	var heights := PackedFloat32Array()
	heights.resize(lit)
	heights.fill(0.25)
	var lamp_params := PackedFloat64Array([
		1.0, 1.0, 96.0, 0.45, 0.9,
		18.0, 10.2857, 22.0, 12.0,
		1.05, 0.98, 0.82, 0.45,
		1.0, 0.86, 0.6, 0.9, 0.4,
		0.25, 0.55, 0.95,
		48.0, 2048.0, 0.0, 0.0, 1.0, 0.0, 0.0,
	])
	var t1 := Time.get_ticks_usec()
	var packed_n: int = int(nat.pack_lamps(pos, cols, flgs, heights, lamp_params))
	var pack_us := Time.get_ticks_usec() - t1
	_check(packed_n == lit, "pack_lamps packed %d lamps" % packed_n)
	var bbuf: PackedFloat32Array = nat.get_bulb_buf()
	_check(bbuf.size() == 2048 * 16, "lamp bulb_buf 16 floats/instance")
	var tints: PackedColorArray = nat.get_tints()
	var dim_alpha_ok := true
	for i in lit:
		if not is_equal_approx(tints[i].a, 1.0):
			dim_alpha_ok = false
			break
	_check(dim_alpha_ok, "pack_lamps preserves alpha=1.0 even on dim lamps")
	var lv: PackedByteArray = nat.get_light_visible()
	_check(lv.size() == 48 and lv[0] == 1, "pack_lamps populates 48 omni light slots")

	var extra_pos := PackedVector2Array([Vector2(4.0, 4.0), Vector2(9999.0, 9999.0)])
	var extra_col := PackedColorArray([Color(1.0, 0.5, 0.2), Color.WHITE])
	var extra_en := PackedFloat32Array([1.2, 1.0])
	var extra_rng := PackedFloat32Array([4.5, 4.5])
	var kept_n: int = int(nat.pack_lightmap_splats(extra_pos, extra_col, extra_en, extra_rng,
		Vector2(-512.0, -512.0), 2.0, 512, 0.95))
	_check(kept_n > 0 and kept_n < 4096, "pack_lightmap_splats culls out-of-bounds splats (kept %d)" % kept_n)

	# Signal lights culling & packing
	var sig_pos := PackedVector3Array()
	var sig_st := PackedInt32Array()
	sig_pos.resize(n_lamps)
	sig_st.resize(n_lamps)
	for i in n_lamps:
		sig_pos[i] = Vector3(pos[i].x, 0.34, pos[i].y)
		sig_st[i] = (i % 4) + 1
	var clin := PackedColorArray([Color.BLACK, Color(0.04, 1.0, 0.05), Color(1.0, 0.48, 0.01), Color(1.0, 0.02, 0.01), Color(0.05, 0.23, 1.0)])
	var csrgb := PackedColorArray([Color.BLACK, Color(0.22, 1.0, 0.25), Color(1.0, 0.72, 0.12), Color(1.0, 0.16, 0.12), Color(0.26, 0.52, 1.0)])
	var sig_params := PackedFloat64Array([
		0.0, 0.0, 64.0, 36.0, 6.2,
		0.55, 1.0, 0.85, 0.15, 0.25,
		2048.0, 48.0, 2048.0, 0.0, 0.0, 0.0, 1.0, float(n_lamps),
	])
	var t2 := Time.get_ticks_usec()
	var sig_lit: int = int(nat.cull_and_pack_signals(sig_pos, sig_st, clin, csrgb, sig_params, fpacked))
	var sig_us := Time.get_ticks_usec() - t2
	_check(sig_lit == 2048, "cull_and_pack_signals caps at max_glows (got %d)" % sig_lit)
	_check(nat.get_light_visible().size() == 48 and nat.get_light_visible()[0] == 1, "signal omni lights activated")

	# Working glow stepper + 20-float sheet packer
	var wn := 1000
	var wg_on := PackedByteArray()
	var wg_hid := PackedByteArray()
	var wg_dirs := PackedInt32Array()
	var wg_pos := PackedVector2Array()
	var wg_off := PackedVector3Array()
	var wg_sidx := PackedInt32Array()
	var wg_cw := PackedFloat32Array()
	var wg_col := PackedColorArray()
	var wg_en := PackedFloat32Array()
	var wg_fl := PackedFloat32Array()
	var wg_sd := PackedFloat32Array()
	var wg_lv := PackedFloat32Array()
	var wg_gh := PackedFloat32Array()
	wg_on.resize(wn)
	wg_hid.resize(wn)
	wg_dirs.resize(wn)
	wg_pos.resize(wn)
	wg_off.resize(wn)
	wg_sidx.resize(wn)
	wg_cw.resize(wn)
	wg_col.resize(wn)
	wg_en.resize(wn)
	wg_fl.resize(wn)
	wg_sd.resize(wn)
	wg_lv.resize(wn)
	wg_gh.resize(wn)
	for i in wn:
		wg_on[i] = 0 if i == 0 else 1  # index 0 dies immediately (level 0, on=0)
		wg_hid[i] = 0
		wg_dirs[i] = (i % 4) * 4
		wg_pos[i] = Vector2(float(i % 40) * 2.0, float(i / 40) * 2.0)
		wg_off[i] = Vector3(0.0, 0.3, 0.74)
		wg_sidx[i] = -1 if (i % 4 == 3) else (i % 3)
		wg_cw[i] = 0.4
		wg_col[i] = Color(1.0, 0.55, 0.2)
		wg_en[i] = 1.2
		wg_fl[i] = 0.35
		wg_sd[i] = float(i) * 0.13
		wg_lv[i] = 0.0 if i == 0 else 0.5
		wg_gh[i] = 0.0
	var wg_params := PackedFloat64Array([
		0.1, 1.5, 20.0, 20.0, 88.0, 256.0,
		0.4, 1.2, 1.65, 0.25, 4.5, 32.0,
		0.0, 0.0, 0.0, 1.0,
	])
	var t3 := Time.get_ticks_usec()
	var wg_lit: int = int(nat.step_working_glow(
		wg_on, wg_hid, wg_dirs, wg_pos, wg_off, wg_sidx, wg_cw, wg_col, wg_en, wg_fl, wg_sd, wg_lv, wg_gh,
		PackedFloat32Array([2.439, 1.421, 1.0]), PackedInt32Array([48, 48, 64]),
		PackedFloat32Array([60.0, 60.0, 30.0]), PackedInt32Array([16, 16, 16]), wg_params, fpacked))
	var wg_us := Time.get_ticks_usec() - t3
	_check(wg_lit == wn - 1, "step_working_glow drops dead slot 0 and keeps %d" % wg_lit)
	_check(nat.get_wg_alive_indices().size() == wn - 1, "alive indices compacted")
	_check(int(nat.get_wg_sheet_count(0)) > 0 and nat.get_wg_sheet_buf(0).size() >= int(nat.get_wg_sheet_count(0)) * 20,
		"working glow sheet 0 packed 20 floats/instance")
	_check(nat.get_wg_far_pos().size() > 0, "working glow emits far_glows past light cap")

	print("BENCH LightCullNative: cull_lamps(4096)=%d us, pack_lamps(2048)=%d us, signals(4096->2048)=%d us, working_glow(1000)=%d us" % [
		cull_us, pack_us, sig_us, wg_us])


func _test_sun_shadows_math() -> void:
	var nat: Variant = ClassDB.instantiate(&"LightCullNative")

	var origins := PackedVector3Array([Vector3(0, 30, 20), Vector3(0, 30, 20)])
	var rays := PackedVector3Array([Vector3(0, -0.7, -0.7).normalized(), Vector3(0, -0.5, -0.866).normalized()])
	var fwd := Vector3(0, -0.6, -0.8).normalized()
	var depths: Vector2 = nat.shadow_ground_depths(origins, rays, Vector3(0, 30, 20), fwd, 0.5, 0.0, 1.5)
	_check(depths.x > 30.0 and depths.y > depths.x and is_finite(depths.y), "shadow_ground_depths valid range: %s" % depths)

	var horizon_rays := PackedVector3Array([Vector3(0, 0.1, -0.99).normalized()])
	var h_depths: Vector2 = nat.shadow_ground_depths(PackedVector3Array([Vector3(0, 30, 20)]), horizon_rays,
		Vector3(0, 30, 20), fwd, 0.5, 0.0, 0.0)
	_check(is_inf(h_depths.y), "shadow_ground_depths returns INF on horizon")

	var d_step: float = float(nat.shadow_distance_for(35.0, 150.0, -1.0, 0.8, false))
	_check(d_step >= 43.0 and d_step <= 150.0, "shadow_distance_for steps above need/fade: %.1f" % d_step)
	var d_hyst: float = float(nat.shadow_distance_for(d_step * 0.78, 150.0, d_step, 0.8, false))
	_check(is_equal_approx(d_hyst, d_step), "shadow_distance_for hysteresis holds current step")

	_check(bool(nat.shadow_reaches_far(Vector2(10.0, 50.0), 45.0, false)), "reaches_far triggers above 4x")
	_check(bool(nat.shadow_reaches_far(Vector2(10.0, 50.0), 37.0, true)), "reaches_far hysteresis holds above 3.5x")
	_check(not bool(nat.shadow_reaches_far(Vector2(10.0, 50.0), 34.0, true)), "reaches_far drops below 3.5x")

	var splits: Vector3 = nat.shadow_split_fractions(Vector2(10.0, 50.0), 60.0, 4, 0.5)
	_check(splits.x < splits.y and splits.y < splits.z, "shadow_split_fractions monotonic: %s" % splits)

	var o_ends: Vector3 = nat.shadow_ortho_split_ends(Vector2(12.0, 40.0), 50.0, 0.5, 4)
	var o_frac: Vector3 = nat.shadow_ortho_fractions(o_ends, 0.5, 2000.0)
	_check(o_frac.x > 0.0 and o_frac.x < o_frac.y and o_frac.y < o_frac.z and o_frac.z <= 1.0, "ortho fractions valid")

	var tpt: float = float(nat.shadow_texels_per_tile(Vector3(0, 30, 20), Basis.IDENTITY, false,
		35.0, 20.0, 0.5, 2000.0, 16.0 / 9.0, 60.0, 0, 0.1, 0.5, 4096, false))
	_check(tpt > 10.0 and tpt < 500.0, "shadow_texels_per_tile sane: %.2f" % tpt)

	var blur: float = float(nat.shadow_blur_for(0.02, 50.0, 3))
	_check(is_equal_approx(blur, 0.5), "shadow_blur_for fits 1 texel / radius 2 = 0.5")


func _test_environment_fluids_ghosts_fog() -> void:
	var env: Variant = ClassDB.instantiate(&"EnvironmentNative")

	# Pipe fluid mesh + cavity + icons + tank windows + fl_windows_changed
	var mesh_parts: Array = env.fp_build_pipe_fluid_mesh()
	_check(mesh_parts.size() == 3 and (mesh_parts[0] as PackedVector3Array).size() == 100, "pipe fluid mesh 100 verts")
	var glass_v := PackedVector3Array([Vector3(-0.2, 0.2, -0.3), Vector3(0.2, 0.6, 0.3)])
	var cav: Dictionary = env.fp_compute_pipe_cavity([glass_v], false, AABB(Vector3(-0.5, 0, -0.5), Vector3(1, 1, 1)))
	_check(float(cav["r"]) >= 0.08 and float(cav["half_len"]) >= 0.25, "fp_compute_pipe_cavity valid")
	var icon_buf: PackedFloat32Array = env.fp_pack_no_power_icons(
		PackedVector2Array([Vector2(3.5, 4.5)]), PackedFloat32Array([1.2]), 1.0)
	_check(icon_buf.size() == 12 and is_equal_approx(icon_buf[3], 3.5) and is_equal_approx(icon_buf[7], 1.95),
		"fp_pack_no_power_icons packs 12 floats")
	var tank_res: Array = env.fp_pack_tank_windows(
		PackedVector2Array([Vector2(10, 20)]), PackedFloat32Array([2.5]),
		PackedFloat32Array([21.5]), PackedFloat32Array([0.0]),
		PackedFloat32Array([5000.0]), PackedFloat32Array([25000.0]),
		PackedColorArray([Color(0.2, 0.6, 0.9)]), 0.42, 1.1, 0.5)
	_check((tank_res[0] as Array).size() == 2 and (tank_res[1] as PackedColorArray).size() == 2,
		"fp_pack_tank_windows emits backing + fluid bar")
	var before_d := {10: [{"amount": 100, "capacity": 200, "fluid": "water"}]}
	var after_same := {10: [{"amount": 100, "capacity": 200, "fluid": "water"}]}
	var after_diff := {10: [{"amount": 150, "capacity": 200, "fluid": "water"}]}
	_check(not bool(env.fp_fl_windows_changed(PackedInt32Array([10]), before_d, after_same)), "fp_fl_windows_changed false on same")
	_check(bool(env.fp_fl_windows_changed(PackedInt32Array([10]), before_d, after_diff)), "fp_fl_windows_changed true on diff")

	# Ghosts skin + xforms + pipe mask
	var img := Image.create(3, 1, false, Image.FORMAT_RGBAF)
	img.set_pixel(0, 0, Color(1, 0, 0, 2))
	img.set_pixel(1, 0, Color(0, 1, 0, 3))
	img.set_pixel(2, 0, Color(0, 0, 1, 4))
	var skinned: Array = env.ghost_skin_surface(
		PackedVector3Array([Vector3(1, 1, 1)]),
		PackedVector3Array([Vector3(0, 1, 0)]),
		PackedFloat32Array([1, 0, 0, 1]),
		PackedFloat32Array([0.999, 0, 0, 0]), img)
	var sv: Vector3 = (skinned[0] as PackedVector3Array)[0]
	_check(sv.is_equal_approx(Vector3(3, 4, 5)), "ghost_skin_surface translates bone 0: %s" % sv)
	var xbuf: PackedFloat32Array = env.ghost_pack_xforms([Transform3D(Basis.IDENTITY, Vector3(7, 8, 9))])
	_check(xbuf.size() == 12 and is_equal_approx(xbuf[3], 7.0) and is_equal_approx(xbuf[7], 8.0) and is_equal_approx(xbuf[11], 9.0),
		"ghost_pack_xforms packs 12 floats")
	var pmask: int = int(env.ghost_pipe_mask(Vector2(5.5, 5.5), false,
		PackedInt32Array([5, 4, 5, 6]),
		PackedInt32Array([0, 0]), PackedInt32Array([0, 0])))
	_check(pmask == 5, "ghost_pipe_mask N+S bitmask=5 (got %d)" % pmask)

	# RemoteFog
	var radars := PackedInt32Array([-2, -2, 5, 5])
	_check(bool(env.fog_chunk_seen(Vector2i(0, 0), Vector2(9999, 9999), -1.0, radars, false)), "fog_chunk_seen inside radar")
	_check(not bool(env.fog_chunk_seen(Vector2i(10, 10), Vector2(9999, 9999), -1.0, radars, false)), "fog_chunk_seen outside radar")
	var fn := 2000
	var fchunks := PackedInt32Array()
	var fground := PackedByteArray()
	var frobo := PackedByteArray()
	fchunks.resize(fn * 2)
	fground.resize(fn)
	frobo.resize(fn)
	for i in fn:
		fchunks[i * 2] = (i % 50) - 25
		fchunks[i * 2 + 1] = (i / 50) - 20
		fground[i] = 1
		frobo[i] = 0
	var t0 := Time.get_ticks_usec()
	var mask: PackedByteArray = env.fog_build_mask_from_chunks(fchunks, fground, frobo, Vector2i(-128, -128), 256,
		Vector2.ZERO, 64.0, radars)
	var fog_us := Time.get_ticks_usec() - t0
	_check(mask.size() == 256 * 256 and mask[128 * 256 + 128] == 255, "fog_build_mask_from_chunks marks seen center")
	var eval_res: Dictionary = env.fog_eval_chunks(fchunks, fground, frobo, Vector2.ZERO, 64.0, radars)
	_check(int(eval_res["drawn"]) > 0 and (eval_res["hide_flags"] as PackedByteArray).size() == fn, "fog_eval_chunks returns drawn + flags")
	print("BENCH RemoteFog(2000)=%d us" % fog_us)


func _test_environment_pollution() -> void:
	var env: Variant = ClassDB.instantiate(&"EnvironmentNative")
	var lv: Vector2 = env.pol_levels(60.0 * 15.0, 60.0)
	_check(is_equal_approx(lv.x, 1.0) and lv.y > 0.5, "pol_levels bare at 15x damage")

	var vals := []
	for i in 25 * 25:
		vals.append(500.0 if (i % 3 == 0) else 0.0)
	env.pol_handle(-12, -12, 25, vals, 60.0, true, Rect2i(-12, -12, 25, 25), Vector2i.ZERO, 8)
	_check(int(env.pol_target_count()) > 200, "pol_handle ingests live square")

	# Add extra chunks for realistic grid write benchmark
	for cx in range(-30, 30):
		for cy in range(-30, 30):
			env.pol_set_chunk(Vector2i(cx, cy), 800.0, 60.0, false, Rect2i())

	var far_prev := PackedByteArray()
	far_prev.resize(256 * 256)
	far_prev.fill(0)
	var t0 := Time.get_ticks_usec()
	var wres: Dictionary = env.pol_write_grid(Vector2i(-64, -64), Vector2i(-512, -512), 128, 256, 4, 2, 0.5 / 255.0, true, far_prev)
	var pol_us := Time.get_ticks_usec() - t0
	var rgba: PackedByteArray = wres["rgba"]
	_check(rgba.size() == 128 * 128 * 4, "pol_write_grid outputs 128x128 RGBA8")
	_check(bool(wres["far_changed"]) and bool(wres["smog_changed"]), "pol_write_grid updates far and smog")
	_check(bool(env.pol_smog_in_view(Rect2i(-5, -5, 10, 10))), "pol_smog_in_view detects center smog")

	var samp: Dictionary = env.pol_sample_at(Vector2(16.0, 16.0))
	_check(float(samp["raw"]) > 100.0 and float(samp["aloft"]) > 0.0, "pol_sample_at returns interpolated values")

	var ser: PackedByteArray = env.pol_serialize_raw(60.0)
	_check(ser.size() > 16, "pol_serialize_raw encodes ZPOL")
	env.pol_clear()
	_check(int(env.pol_target_count()) == 0, "pol_clear empties grid")
	var loaded_dmg: float = float(env.pol_deserialize_raw(ser, 60.0))
	_check(is_equal_approx(loaded_dmg, 60.0) and int(env.pol_target_count()) > 3000, "pol_deserialize_raw restores chunks")

	print("BENCH Pollution write_grid(3600 chunks + blur)=%d us" % pol_us)


func _test_environment_rockets_vfx() -> void:
	var env: Variant = ClassDB.instantiate(&"EnvironmentNative")

	_check(is_equal_approx(float(env.rkt_ignition_at(0.8, 0.8, 5.5)), 0.0), "rkt_ignition_at start=0")
	_check(is_equal_approx(float(env.rkt_ignition_at(6.3, 0.8, 5.5)), 1.0), "rkt_ignition_at full=1")
	_check(float(env.rkt_climb_at(5.0, 0.143, 2.42)) > 5.0, "rkt_climb_at climbs smoothly")

	var lres: PackedFloat64Array = env.rkt_step_launch(9.0, 0.1, false, 0.0, 0.0,
		PackedFloat64Array([1.0, 0.8, 5.5, 8.0, 0.143, 2.42, 0.9, 1.0]))
	_check(lres.size() == 10 and is_equal_approx(float(lres[0]), 1.0) and float(lres[1]) > 0.0, "rkt_step_launch climbs")

	var sres: PackedFloat64Array = env.rkt_step_silo(4, 3, 0.0, 4.75, 0.0, 0.0, 0.0, 0.98, 0.0, 0.0, 1.0, false, 0.1,
		PackedFloat64Array([4.25, 7.0, 3.0, 3.5, 1.1, 0.55, 2.0]))
	_check(sres.size() == 15 and float(sres[3]) > 0.98 and float(sres[4]) > 0.0, "rkt_step_silo engages clamps at SILO_UP")

	# Asteroid chunks pack benchmark
	var an := 2000
	var apos := PackedVector2Array()
	var avel := PackedVector2Array()
	var aoff := PackedVector2Array()
	var aphs := PackedFloat32Array()
	var ahld := PackedByteArray()
	apos.resize(an)
	avel.resize(an)
	aoff.resize(an)
	aphs.resize(an)
	ahld.resize(an)
	for i in an:
		apos[i] = Vector2(float(i), float(i) * 0.5)
		avel[i] = Vector2(0.0, 1.5)
		aoff[i] = Vector2(0.1, -0.1)
		aphs[i] = float(i) * 0.1
		ahld[i] = 1 if (i == 0) else 0
	var t0 := Time.get_ticks_usec()
	var abuf: PackedFloat32Array = env.rkt_pack_asteroid_chunks(apos, avel, aoff, aphs, ahld, 0.1, 10.0, 0.45, 0.6, 6.0, an)
	var ast_us := Time.get_ticks_usec() - t0
	_check(abuf.size() == an * 12 and is_equal_approx(abuf[0], 0.0001), "rkt_pack_asteroid_chunks shrinks held chunk")

	# RocketVfx smoke/spark/beacon/meshes
	env.rvfx_reset()
	for i in 480:
		env.rvfx_emit_smoke(Vector3(float(i) * 0.1, 1.0, 0.0), Vector3(0.1, 2.0, 0.0),
			1.0, 4.0, 2.0, Color(0.8, 0.8, 0.8, 0.7), 0.9, 1.0, 0.5, 0.4, 0.5, 0.2, 0.1, 480)
	for i in 320:
		env.rvfx_emit_spark(Vector3(0.0, 0.5, 0.0), Vector3(2.0, 5.0, -1.0), 1.0, Color(1, 0.7, 0.2, 1), 0.14, 0.65, 320)
	_check(int(env.rvfx_smoke_count()) == 480 and int(env.rvfx_spark_count()) == 320, "rvfx emits full smoke/spark pools")

	var t1 := Time.get_ticks_usec()
	var sm_n: int = int(env.rvfx_step_smoke(0.016, 480))
	var sp_n: int = int(env.rvfx_step_sparks(0.016, 320))
	var vfx_us := Time.get_ticks_usec() - t1
	_check(sm_n == 480 and sp_n == 320, "rvfx steps all live smoke/sparks")
	_check(env.get_rvfx_smoke_buf().size() == 480 * 20 and env.get_rvfx_spark_buf().size() == 320 * 20, "rvfx 20-float buffers")

	var bn: int = int(env.rvfx_pack_beacons(
		PackedVector3Array([Vector3(1, 1, 2)]), PackedColorArray([Color(2.6, 0.14, 0.06, 0.8)]),
		PackedFloat32Array([0.5]), 176))
	_check(bn == 1 and is_equal_approx(env.get_rvfx_beacon_buf()[7], 1.5), "rvfx_pack_beacons adds ground height")

	var pp: PackedFloat64Array = env.rvfx_plume_params(1.0, 18.0, 0.95)
	_check(float(pp[0]) > 0.5 and is_equal_approx(float(pp[3]), 22.0), "rvfx_plume_params full length=22")

	_check((env.rvfx_build_shaft_mesh(26.0)[0] as PackedVector3Array).size() > 100, "rvfx_build_shaft_mesh builds geometry")
	_check((env.rvfx_build_elevator_mesh()[0] as PackedVector3Array).size() > 50, "rvfx_build_elevator_mesh builds geometry")
	_check((env.rvfx_build_clamp_arm_mesh()[0] as PackedVector3Array).size() == 72, "rvfx_build_clamp_arm_mesh builds 2 boxes (72 verts)")
	_check((env.rvfx_build_plume_mesh(0.95, 0.32).size()) == 3, "rvfx_build_plume_mesh returns verts+norms+uvs")
	_check((env.rvfx_build_ring_mesh()[0] as PackedVector3Array).size() == 4 * 36 * 6, "rvfx_build_ring_mesh builds 4x36 quads")

	print("BENCH Rockets/Vfx: asteroid_chunks(2000)=%d us, step_smoke(480)+sparks(320)=%d us" % [ast_us, vfx_us])
