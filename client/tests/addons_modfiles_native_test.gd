extends Node
## Unit, parity, security, and benchmark tests for BiterAnimNative, WeatherNative, ModFilesNative,
## and AddonLoader/AddonHost/AddonApi "native_entry" support.
## Run: godot --headless --audio-driver Dummy --path client --log-file <abs> -s res://tests/addons_modfiles_native_test.gd

const NativeLibrary := preload("res://scripts/native_library.gd")
const AddonLoader := preload("res://scripts/addons/addon_loader.gd")
const AddonSources := preload("res://tests/addon_sources.gd")
const ModFiles := preload("res://scripts/world/mod_files.gd")
const ModGraphics := preload("res://scripts/world/mod_graphics.gd")
const SpriteStandins := preload("res://scripts/world/sprite_standins.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const Controls := preload("res://scripts/player/controls.gd")
const TestEnv := preload("res://tests/test_env.gd")

const TEST_DIR := "user://addons_modfiles_native_test"

var passes := 0
var fails := 0


func check(cond: bool, msg: String) -> void:
	if cond:
		passes += 1
	else:
		fails += 1
		print("FAIL: %s" % msg)


func _ready() -> void:
	print("--- Running addons_modfiles_native_test ---")
	TestEnv.isolate("addons-modfiles-native-test")
	Settings.use_file("user://addons_modfiles_native_test.cfg")
	Controls.define()
	if not NativeLibrary.ensure():
		print("addons_modfiles_native_test: native library not built, skipped")
		get_tree().quit(0)
		return
	for cls in ["BiterAnimNative", "WeatherNative", "ModFilesNative"]:
		check(ClassDB.class_exists(cls), "%s is registered in ClassDB" % cls)
	if fails > 0:
		_done()
		return

	_test_biter_anim()
	_test_weather_native()
	_test_mod_files_native()
	_test_native_entry_and_allowlist()
	_done()


func _done() -> void:
	_rmtree(TEST_DIR)
	TestEnv.clean()
	print("addons_modfiles_native_test: %d passed, %d failed" % [passes, fails])
	get_tree().quit(1 if fails > 0 else 0)


# --- 1. BiterAnimNative ------------------------------------------------------------------------

func _test_biter_anim() -> void:
	var nat: Object = ClassDB.instantiate("BiterAnimNative")
	check(nat != null, "BiterAnimNative instantiates")
	check(bool(nat.call("is_supported", "big-biter")) and bool(nat.call("is_supported", "small-spitter"))
		and bool(nat.call("is_supported", "medium-wriggler-pentapod"))
		and not bool(nat.call("is_supported", "behemoth-worm-turret")),
		"BiterAnimNative.is_supported matches biters/spitters/wrigglers")
	check(is_equal_approx(float(nat.call("tier_gait", "behemoth-biter")), 0.80)
		and is_equal_approx(float(nat.call("tier_bite", "small-spitter")), 1.20)
		and is_equal_approx(float(nat.call("tier_flinch_scale", "small-biter")), 1.25),
		"BiterAnimNative tier lookup tables")

	# Edge cases: dt <= 0 and mismatched array lengths should never crash.
	check(int(nat.call("step_batch", 0.0, Vector2.ZERO, PackedInt64Array([1]), PackedStringArray(["small-biter"]),
		PackedVector3Array([Vector3.ZERO]), PackedFloat32Array([0.0]), PackedFloat32Array([5.0]), PackedByteArray([0]))) == 0,
		"BiterAnimNative step_batch ignores dt <= 0")
	check(int(nat.call("step_batch", 0.033, Vector2.ZERO, PackedInt64Array([1, 2]), PackedStringArray(["small-biter"]),
		PackedVector3Array([Vector3.ZERO, Vector3.ONE]), PackedFloat32Array([0.0]), PackedFloat32Array([5.0]), PackedByteArray([0]))) == 1,
		"BiterAnimNative clamps mismatched parallel array sizes safely")

	nat.call("clear")
	var damaged_ok := bool(nat.call("on_damaged", 101, "medium-biter", Vector3(4, 0, 0), true, Vector3(0, 0, 0), "explosion", 500, "rocket", 0.0))
	check(damaged_ok and bool(nat.call("has_unit", 101)), "BiterAnimNative.on_damaged tracks unit")
	var emitted := int(nat.call("step_batch", 0.04, Vector2(0, 0),
		PackedInt64Array([101, 102, 103]),
		PackedStringArray(["medium-biter", "small-biter", "big-spitter"]),
		PackedVector3Array([Vector3(4, 0, 0), Vector3(120, 0, 0), Vector3(10, 0, 10)]),
		PackedFloat32Array([0.5, 0.0, 1.2]),
		PackedFloat32Array([6.0, 5.0, 0.0]),
		PackedByteArray([0, 0, 1])))
	var u_out: PackedInt64Array = nat.call("last_units")
	var o_out: PackedFloat32Array = nat.call("last_overrides")
	var x_out: PackedFloat32Array = nat.call("last_xforms")
	check(emitted == 2 and u_out.size() == 2 and u_out[0] == 101 and u_out[1] == 103,
		"BiterAnimNative culls out-of-range unit 102 and emits 101, 103 (got %s)" % [u_out])
	check(o_out.size() == 18 and x_out.size() == 24, "BiterAnimNative override/xform buffer sizes match strides")
	check(is_equal_approx(o_out[16], 1.10) and is_equal_approx(o_out[17], 0.16), "BiterAnimNative attacking bite_mul and ttl")

	# Second step: flinch envelope sin(frac * PI) > 0 pushes offset outward and upward
	nat.call("step_batch", 0.04, Vector2(0, 0),
		PackedInt64Array([101]),
		PackedStringArray(["medium-biter"]),
		PackedVector3Array([Vector3(4, 0, 0)]),
		PackedFloat32Array([0.5]),
		PackedFloat32Array([6.0]),
		PackedByteArray([0]))
	o_out = nat.call("last_overrides")
	check(o_out[3] > 0.0 and o_out[4] > 0.0, "BiterAnimNative flinch offset pushed outward and upward")

	nat.call("on_died", 101)
	check(not bool(nat.call("has_unit", 101)), "BiterAnimNative.on_died erases unit")

	# Parity vs Immersive Enemies GDScript if sibling repo is present.
	var anim_path := AddonSources.file("immersive-enemies", "scripts/biter_anim.gd")
	if anim_path != "":
		var BiterAnimScript: GDScript = load(anim_path)
		var fake_api := _FakeAnimApi.new()
		var gd_anim = BiterAnimScript.new(fake_api)
		var nt: Object = ClassDB.instantiate("BiterAnimNative")
		nt.call("set_seed", 42)
		var units_list: Array = []
		for i in 40:
			var protos_pool := ["small-biter", "medium-biter", "big-biter", "behemoth-spitter", "medium-wriggler-pentapod"]
			units_list.append({
				"unit": 1000 + i,
				"name": protos_pool[i % protos_pool.size()],
				"pos": Vector3((i - 20) * 1.5, 0.0, (i % 7) * 2.0),
				"yaw": float(i) * 0.25,
				"speed": 4.0 + float(i % 5),
				"attacking": (i % 4 == 0),
			})
		fake_api.creatures.live = units_list
		var dmg_info := {"unit": 1005, "name": "medium-biter", "pos": Vector3(-12.5, 0.0, 10.0),
			"cause_pos": Vector3(-15.0, 0.0, 8.0), "damage_type": "impact", "dmg": 120, "src": "shell"}
		gd_anim.on_damaged(dmg_info)
		nt.call("on_damaged", 1005, "medium-biter", Vector3(-12.5, 0.0, 10.0), true,
			Vector3(-15.0, 0.0, 8.0), "impact", 120, "shell", 0.0)

		var max_diff := 0.0
		for step_i in 6:
			for u in units_list:
				u["yaw"] = float(u["yaw"]) + 0.08
				u["speed"] = 3.5 + float((step_i + int(u["unit"])) % 6)
			fake_api.creatures.overrides.clear()
			gd_anim.step(0.04)
			var n_em := int(nt.call("step_entries", 0.04, Vector2.ZERO, units_list))
			var nu: PackedInt64Array = nt.call("last_units")
			var no: PackedFloat32Array = nt.call("last_overrides")
			check(n_em == fake_api.creatures.overrides.size(),
				"BiterAnimNative parity count step %d: %d vs %d" % [step_i, n_em, fake_api.creatures.overrides.size()])
			for k in n_em:
				var uid: int = nu[k]
				var gd_ov: Dictionary = fake_api.creatures.overrides.get(uid, {})
				if gd_ov.is_empty():
					continue
				var base := k * 9
				max_diff = maxf(max_diff, absf(float(gd_ov["pitch"]) - no[base + 0]))
				max_diff = maxf(max_diff, absf(float(gd_ov["roll"]) - no[base + 1]))
				max_diff = maxf(max_diff, absf(float(gd_ov["yaw_offset"]) - no[base + 2]))
				max_diff = maxf(max_diff, (gd_ov["offset"] as Vector3 - Vector3(no[base + 3], no[base + 4], no[base + 5])).length())
				max_diff = maxf(max_diff, absf(float(gd_ov["gait_mul"]) - no[base + 6]))
				max_diff = maxf(max_diff, absf(float(gd_ov["bite_mul"]) - no[base + 7]))
		check(max_diff < 1e-4, "BiterAnimNative matches Immersive Enemies GDScript (max diff %.6f)" % max_diff)
		# Microbenchmark
		var t0 := Time.get_ticks_usec()
		for _r in 100:
			nt.call("step_entries", 0.034, Vector2.ZERO, units_list)
		var nt_us := Time.get_ticks_usec() - t0
		print("BiterAnimNative 100x40 units step_entries: %.2f ms" % [nt_us / 1000.0])


# --- 2. WeatherNative --------------------------------------------------------------------------

func _test_weather_native() -> void:
	var wn: Object = ClassDB.instantiate("WeatherNative")
	check(wn != null, "WeatherNative instantiates")

	# Audio DSP synthesis & WAV helpers
	var spray: PackedFloat32Array = wn.call("synth_spray_loop", 123, 22050, 0.5)
	check(spray.size() == 22050, "spray_loop 0.5s stereo has 22050 floats (11025 frames x 2)")
	var heavy: PackedFloat32Array = wn.call("synth_heavy_impact", 201, 0, 22050, 0.55)
	var light: PackedFloat32Array = wn.call("synth_light_impact", 401, 1, 22050, 0.40)
	var roar: PackedFloat32Array = wn.call("synth_wind_layer", 0, 1.0, 11025, 7)
	var rush: PackedFloat32Array = wn.call("synth_wind_layer", 1, 1.0, 22050, 8)
	check(heavy.size() == int(0.55 * 22050) and light.size() == int(0.40 * 22050),
		"impact sample lengths match rate * seconds")
	check(roar.size() == 11025 * 2 and rush.size() == 22050 * 2,
		"wind roar/rush stereo lengths match rate * seconds * 2")
	for pair in [["spray", spray], ["heavy", heavy], ["light", light], ["roar", roar], ["rush", rush]]:
		var arr: PackedFloat32Array = pair[1]
		var peak := 0.0
		var sum := 0.0
		for s in arr:
			peak = maxf(peak, absf(s))
			sum += s * s
		check(peak > 0.05 and peak <= 0.971 and sum > 0.0, "WeatherNative %s audio non-silent and bounded (peak %.3f)" % [pair[0], peak])

	var pcm: PackedByteArray = wn.call("float_to_pcm16", PackedFloat32Array([-1.0, 0.0, 1.0]))
	check(pcm.size() == 6 and pcm.decode_s16(0) == -32767 and pcm.decode_s16(2) == 0 and pcm.decode_s16(4) == 32767,
		"float_to_pcm16 encodes signed 16-bit LE PCM")

	var wav_spray: AudioStreamWAV = wn.call("make_spray_loop_wav", 101, 22050, 0.25)
	var wav_heavy: AudioStreamWAV = wn.call("make_heavy_impact_wav", 201, 0, 22050, 0.25)
	var wav_wind: AudioStreamWAV = wn.call("make_wind_layer_wav", 0, 0.25, 11025, 9)
	check(wav_spray != null and wav_spray.stereo and wav_spray.mix_rate == 22050
		and wav_spray.loop_mode == AudioStreamWAV.LOOP_FORWARD and wav_spray.data.size() == int(0.25 * 22050) * 4,
		"make_spray_loop_wav configures looping stereo 16-bit WAV")
	check(wav_heavy != null and not wav_heavy.stereo and wav_heavy.loop_mode == AudioStreamWAV.LOOP_DISABLED
		and wav_heavy.data.size() == int(0.25 * 22050) * 2,
		"make_heavy_impact_wav configures one-shot mono 16-bit WAV")
	check(wav_wind != null and wav_wind.stereo and wav_wind.loop_mode == AudioStreamWAV.LOOP_FORWARD,
		"make_wind_layer_wav configures looping stereo WAV")

	# FBM puddle depth + parity
	var d_flat := float(wn.call("puddle_depth_at", 3.25, -7.5, 0.65, 0.12, 1.0))
	var d_steep := float(wn.call("puddle_depth_at", 3.25, -7.5, 0.65, 0.12, 0.5))
	check(d_steep == 0.0 and d_flat >= 0.0 and d_flat <= 1.0, "puddle_depth_at masks steep hills and stays in [0,1]")
	var xz := PackedVector2Array([Vector2(1.0, 2.0), Vector2(3.25, -7.5), Vector2(12.4, 9.8)])
	var batch: PackedFloat32Array = wn.call("puddle_depth_batch", xz, 0.65, 0.12, PackedFloat32Array())
	check(batch.size() == 3 and is_equal_approx(batch[1], d_flat), "puddle_depth_batch matches puddle_depth_at")
	# [x, z, paving, depth] at puddle amount 0.75, scale 0.12: the shader's sum worked out apart from this library with
	# every step in 32 bits. In 64 bits each comes out as another puddle (0 for 1, 1 for 0).
	var worst := 0.0
	for p: Array in [[-24.25, 28.0, 0.0, 1.0], [-5.25, -15.75, 0.0, 1.0], [-44.0, 227.0, 1.0, 1.0], [8.0, -19.0, 1.0, 0.9994],
			[-1063.5, -922.5, 1.0, 0.0], [-685.5, 1356.0, 0.0, 0.0], [-1162.75, 311.25, 1.0, 0.0], [1247.0, -1360.0, 1.0, 0.0],
			[-1488.75, 990.25, 0.0, 0.4107], [1114.0, -416.25, 1.0, 0.5778], [-48.75, 189.25, 0.0, 0.4019], [-7.5, 12.75, 1.0, 0.3609]]:
		worst = maxf(worst, absf(float(wn.call("puddle_depth_at", p[0], p[1], 0.75, 0.12, 1.0, p[2])) - float(p[3])))
	check(worst < 0.002, "puddle_depth_at finds the puddles the ground shader draws (worst %.4f)" % worst)

	var pud_path := AddonSources.file("immersive-weather", "scripts/weather_puddles.gd")
	if pud_path != "":
		var PudScript: GDScript = load(pud_path)
		var max_p_diff := 0.0
		for ix in range(-5, 6):
			for iz in range(-5, 6):
				var px := float(ix) * 1.37
				var pz := float(iz) * 1.91
				var gd_d := float(PudScript.puddle_depth_at(px, pz, 0.72, 0.14, 0.96))
				var nt_d := float(wn.call("puddle_depth_at", px, pz, 0.72, 0.14, 0.96))
				var d := absf(gd_d - nt_d)
				if d > 1e-4:
					print("  puddle diff at (%s, %s): gd=%s nt=%s" % [px, pz, gd_d, nt_d])
				max_p_diff = maxf(max_p_diff, d)
		check(max_p_diff < 1e-5, "WeatherNative puddle_depth_at matches weather_puddles.gd (max diff %.7f)" % max_p_diff)

	# Puddle ring MultiMesh 20-float buffer packing
	wn.call("setup_puddle_ring", 4)
	wn.call("set_seed", 77)
	var slot0 := int(wn.call("emit_puddle_particle", Vector3(2.0, 0.5, -3.0), Vector3(12.0, 0.0, -12.0), 0.6, 0.4, 1, 0.8, 5.5))
	var buf: PackedFloat32Array = wn.call("puddle_buffer")
	check(slot0 == 0 and buf.size() == 80, "puddle ring buffer sized 4 x 20 floats")
	check(is_equal_approx(buf[3], 2.0) and is_equal_approx(buf[7], 0.5) and is_equal_approx(buf[11], -3.0)
		and is_equal_approx(buf[12], 1.0) and is_equal_approx(buf[13], 0.5) and is_equal_approx(buf[14], 0.0)
		and is_equal_approx(buf[15], 0.8) and is_equal_approx(buf[16], 5.5) and is_equal_approx(buf[17], 0.4)
		and is_equal_approx(buf[18], 0.6) and buf[19] >= 1.0 and buf[19] < 2.0,
		"puddle ring packs 20-float MultiMesh instance layout accurately")
	for _k in 5:
		wn.call("emit_puddle_particle", Vector3.ONE, Vector3.ZERO, 0.5, 0.3, 0, 0.5, 6.0)
	check(int(wn.call("puddle_head")) == 2 and int(wn.call("puddle_count")) == 4, "puddle ring wraps around capacity")

	var packed_splashes: PackedFloat32Array = wn.call("pack_puddle_splashes",
		PackedVector3Array([Vector3(1, 2, 3), Vector3(4, 5, 6)]),
		PackedVector3Array([Vector3.ZERO, Vector3(0, 6, 0)]),
		PackedFloat32Array([0.5, 0.7]),
		PackedFloat32Array([0.3, 0.4]),
		PackedInt32Array([0, 2]),
		PackedFloat32Array([0.9, 0.4]),
		10.0,
		PackedFloat32Array([0.25, 0.75]))
	check(packed_splashes.size() == 40 and is_equal_approx(packed_splashes[20 + 19], 2.75),
		"pack_puddle_splashes packs parallel arrays into 20-float MultiMesh stride")

	# Lightning bolt path + vertex/index generation
	check(is_equal_approx(float(wn.call("bolt_strength", 1.0, 0.0)), 0.0), "bolt_strength expires after LIFE")
	var jpath: PackedVector3Array = wn.call("jagged_path", Vector3(0, 80, 0), Vector3(0, 0, 0), 4, 0.3, 99)
	check(jpath.size() == 17 and jpath[0] == Vector3(0, 80, 0) and jpath[16] == Vector3(0, 0, 0),
		"jagged_path subdivides into 2^levels + 1 vertices keeping endpoints")
	var bolt_paths: Array = wn.call("build_bolt_paths", Vector3(10, 0, -5), 555, 5, 0.30)
	check(bolt_paths.size() >= 3 and bolt_paths.size() <= 5, "build_bolt_paths produces main + 2..4 forks")
	var mesh_arrays: Array = wn.call("build_bolt_mesh", bolt_paths, Vector3(0, 40, 40), 0.9)
	check(mesh_arrays.size() == Mesh.ARRAY_MAX, "build_bolt_mesh returns ARRAY_MAX arrays")
	var verts: PackedVector3Array = mesh_arrays[Mesh.ARRAY_VERTEX]
	var uvs: PackedVector2Array = mesh_arrays[Mesh.ARRAY_TEX_UV]
	var cols: PackedColorArray = mesh_arrays[Mesh.ARRAY_COLOR]
	var idxs: PackedInt32Array = mesh_arrays[Mesh.ARRAY_INDEX]
	check(verts.size() > 0 and verts.size() == uvs.size() and verts.size() == cols.size() and idxs.size() % 3 == 0,
		"bolt mesh arrays consistent (%d verts, %d indices)" % [verts.size(), idxs.size()])
	var arr_mesh := ArrayMesh.new()
	arr_mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, mesh_arrays)
	check(arr_mesh.get_surface_count() == 1, "ArrayMesh accepts WeatherNative bolt mesh surface")
	var batched_arrays: Array = wn.call("build_bolts_mesh", [bolt_paths, bolt_paths], PackedFloat32Array([0.9, 0.5]), Vector3(0, 40, 40))
	check(batched_arrays.size() == Mesh.ARRAY_MAX and (batched_arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array).size() == verts.size() * 2,
		"build_bolts_mesh batches multiple bolts cleanly")


# --- 3. ModFilesNative -------------------------------------------------------------------------

func _test_mod_files_native() -> void:
	var mn: Object = ClassDB.instantiate("ModFilesNative")
	check(mn != null, "ModFilesNative instantiates")

	check(mn.call("split_path", "__base__/graphics/x.png") == PackedStringArray(["base", "graphics/x.png"]),
		"ModFilesNative.split_path handles __mod__/ form")
	check(mn.call("split_path", "space-age/graphics/x.png") == PackedStringArray(["space-age", "graphics/x.png"]),
		"ModFilesNative.split_path handles mod/ form")
	check(mn.call("normalize_mod_path", "__base__\\\\graphics//icons/../icons/./iron.png") == "__base__/graphics/icons/iron.png",
		"ModFilesNative.normalize_mod_path cleans slashes and dot segments")
	check(int(mn.call("compare_versions", "1.10.0", "1.9.2")) == 1 and bool(mn.call("newer_version", "2.0", "1.9")),
		"ModFilesNative version comparison")

	# Zip central directory indexing + entry decompression
	_rmtree(TEST_DIR)
	var gdir := ProjectSettings.globalize_path(TEST_DIR)
	DirAccess.make_dir_recursive_absolute(gdir.path_join("sub"))
	var zip_path := gdir.path_join("sample_1.0.0.zip")
	var zp := ZIPPacker.new()
	check(zp.open(zip_path) == OK, "created test zip")
	zp.start_file("top-mod/info.json")
	zp.write_file('{"name":"sample","version":"1.0.0"}'.to_utf8_buffer())
	zp.close_file()
	zp.start_file("top-mod/locale/en/sample.cfg")
	zp.write_file("[item-name]\ngizmo=Gizmo\n".to_utf8_buffer())
	zp.close_file()
	zp.close()

	var zidx: Dictionary = mn.call("zip_index", zip_path)
	check(zidx.has("top-mod/info.json") and zidx.has("top-mod/locale/en/sample.cfg"), "ModFilesNative.zip_index finds all entries")
	check(str(mn.call("find_zip_info_root", zidx)) == "top-mod/", "ModFilesNative.find_zip_info_root finds top folder")
	var fa := FileAccess.open(zip_path, FileAccess.READ)
	var read_bytes: PackedByteArray = mn.call("zip_read_entry", fa, zidx["top-mod/info.json"])
	# A size no deflated data of this length can unpack to (over 1032 times) is refused before any room is made.
	var oversize: PackedInt64Array = (zidx["top-mod/info.json"] as PackedInt64Array).duplicate()
	oversize[3] = 256 * 1024 * 1024
	var peak := OS.get_static_memory_peak_usage()
	var none: PackedByteArray = mn.call("zip_read_entry", fa, oversize)
	var grew := OS.get_static_memory_peak_usage() - peak
	check(oversize[0] == 8 and none.is_empty() and grew < 16 * 1024 * 1024,
		"ModFilesNative.zip_read_entry checks the unpacked size first (grew %d bytes)" % grew)
	fa.close()
	check(read_bytes.get_string_from_utf8().contains('"sample"'), "ModFilesNative.zip_read_entry reads deflated/stored entry")
	var listed_locale: PackedStringArray = mn.call("files_in_zip", zidx, "sample", "top-mod/", "locale/en")
	check(listed_locale == PackedStringArray(["__sample__/locale/en/sample.cfg"]), "ModFilesNative.files_in_zip filters direct children")

	# Directory indexing
	var fa_txt := FileAccess.open(gdir.path_join("sub/a.txt"), FileAccess.WRITE)
	fa_txt.store_string("hi")
	fa_txt.close()
	var idx_rec: PackedStringArray = mn.call("index_directory", gdir, true)
	check(idx_rec.has("sample_1.0.0.zip") and idx_rec.has("sub/a.txt"), "ModFilesNative.index_directory lists recursively")

	# Graphics parts merge + prototype path merge
	var parts := [
		{"icons": {"item": {"a": [["__mod__/a.png", 64]]}}, "tiles": {"t1": {"layer": 1}},
			"looks": {"rt": {"r1": 1}, "nw": {"e1": 2}}},
		{"looks": {"rt": {"r2": 2}, "tl": {"1": ["ff0000ff", null, null, null]}}, "icons": {"item": {"b": [["__mod__/b.png", 64]]}, "fluid": {"f1": []}}, "ents": {"e1": {"n": []}}, "sprites": {"s1": []}},
	]
	var merged: Dictionary = mn.call("merge_graphics_parts", parts)
	check((merged["icons"] as Dictionary).has("item") and ((merged["icons"] as Dictionary)["item"] as Dictionary).has("a")
		and ((merged["icons"] as Dictionary)["item"] as Dictionary).has("b") and (merged["tiles"] as Dictionary).has("t1")
		and (merged["ents"] as Dictionary).has("e1") and (merged["sprites"] as Dictionary).has("s1"),
		"ModFilesNative.merge_graphics_parts merges icons and entity/tile/sprite sections")
	var looks: Dictionary = merged.get("looks", {})
	check(looks == {"rt": {"r1": 1, "r2": 2}, "nw": {"e1": 2}, "tl": {"1": ["ff0000ff", null, null, null]}},
		"ModFilesNative.merge_graphics_parts merges looks kind by kind: %s" % [looks])
	var script_merged: Dictionary = ModGraphics._merge_script(parts, {"icons": {}, "tiles": {}, "decor": {}, "ents": {}, "sprites": {}, "looks": {}})
	check(script_merged == merged, "mod_graphics.gd merges the same without the library")
	var pmerged: Dictionary = mn.call("merge_prototype_paths",
		{"a": {"icon": "__base__/a.png", "keep": 1}},
		{"a": {"icon": "__mod__\\sub//b.png"}, "extra": {"x": 2}}, true)
	check(str((pmerged["a"] as Dictionary)["icon"]) == "__mod__/sub/b.png" and int((pmerged["a"] as Dictionary)["keep"]) == 1,
		"ModFilesNative.merge_prototype_paths merges recursively and normalizes paths")

	# Sprite standin helpers: tint, density, dir_key, frame_src, plan, quad_spec, quad_uv, instances
	var rgba := PackedByteArray([200, 100, 50, 255])
	var tinted: PackedByteArray = mn.call("tint_rgba_bytes", rgba, Color(0.5, 2.0, 0.5, 1.0))
	check(tinted == PackedByteArray([100, 200, 25, 255]), "tint_rgba_bytes multiplies and clamps RGBA8")
	var img := Image.create(2, 2, false, Image.FORMAT_RGBA8)
	img.fill(Color(0.8, 0.4, 0.2, 1.0))
	check(bool(mn.call("tint_image", img, Color(0.5, 1.0, 0.5, 1.0))) and img.get_pixel(0, 0).r < 0.45,
		"tint_image updates Image in place")
	var layers := [["__mod__/crate.png", 0, 0, 128, 160, 0.5, 0.0, -0.25, null]]
	check(is_equal_approx(float(mn.call("compute_density", layers, 64.0, 128.0)), 64.0), "compute_density for 0.5 scale")
	check(str(mn.call("dir_key", {"n": [], "e": []}, 4)) == "e" and str(mn.call("dir_key", {"n": [], "e": []}, 8)) == "n",
		"dir_key maps 16-way directions")
	var fsrc: Array = mn.call("frame_src", ["__mod__/anim.png", 0, 0, 32, 32], {"f": 4, "l": 2, "x": 10, "y": 20}, 3)
	check(fsrc == ["__mod__/anim.png", 42, 52], "frame_src grid coordinates match (%s)" % [fsrc])
	var plan: Dictionary = mn.call("plan_standin_layers", layers, [], false, 2048.0, 64.0, 128.0)
	check((plan["size"] as Vector2i) == Vector2i(128, 160) and (plan["placed"] as Array).size() == 1,
		"plan_standin_layers computes canvas size and placed entries")
	var qspec: Dictionary = mn.call("pack_quad_spec", 128, 160, Vector2(64, 96), 64.0, 48.0)
	var squash := sin(deg_to_rad(48.0))
	check((qspec["size"] as Vector2).is_equal_approx(Vector2(2.0, 2.5 * squash)) and (qspec["center_offset"] as Vector3).z > 0.0,
		"pack_quad_spec computes card size, offset, and ground lift")
	var qarr: Array = mn.call("pack_quad_uv_arrays", qspec["size"], qspec["center_offset"], Rect2(0, 0, 1, 1))
	check(qarr.size() == Mesh.ARRAY_MAX and (qarr[Mesh.ARRAY_VERTEX] as PackedVector3Array).size() == 4
		and (qarr[Mesh.ARRAY_INDEX] as PackedInt32Array).size() == 6,
		"pack_quad_uv_arrays produces 4-vert 6-index quad")
	var inst_buf: PackedFloat32Array = mn.call("pack_standin_instances",
		PackedVector2Array([Vector2(3, 4), Vector2(-1, 2)]),
		PackedFloat32Array([0.0, 1.5]),
		PackedByteArray([1, 0]),
		48.0)
	check(inst_buf.size() == 32 and is_equal_approx(inst_buf[12], 1.0) and is_equal_approx(inst_buf[16 + 12], 0.0)
		and is_equal_approx(inst_buf[16 + 7], 1.5),
		"pack_standin_instances packs 16-float MultiMesh stride with phase hash")


# --- 4. "native_entry" & allowlists ------------------------------------------------------------

func _test_native_entry_and_allowlist() -> void:
	var has_bridge := get_tree().root.has_node("Bridge")
	var AddonApiScript: GDScript = load("res://scripts/addons/addon_api.gd") if has_bridge else null
	var AddonHostScript: GDScript = load("res://scripts/addons/addon_host.gd") if has_bridge else null

	# Allowlists in addon_loader.gd & addon_api.gd
	for allowed_entry in ["ImmersiveEnemiesAddon", "ImmersiveWeatherAddon", "TerrainElevationAddon", "CinematicCameraAddon", "CinematicShadersAddon"]:
		check(AddonLoader.is_allowed_native_entry(allowed_entry), "AddonLoader allowlists native_entry %s" % allowed_entry)
		if AddonApiScript != null:
			check(bool(AddonApiScript.call("is_allowed_native_entry", allowed_entry)), "AddonApi allowlists native_entry %s" % allowed_entry)
	for blocked_entry in ["Node", "Node3D", "HTTPRequest", "OS", "BiterAnimNative", "WeatherNative", "ModFilesNative", ""]:
		check(not AddonLoader.is_allowed_native_entry(blocked_entry), "AddonLoader blocks native_entry %s" % blocked_entry)
		if AddonApiScript != null:
			check(not bool(AddonApiScript.call("is_allowed_native_entry", blocked_entry)), "AddonApi blocks native_entry %s" % blocked_entry)

	# AddonLoader manifest validation for native_entry (folder & zip) and third-party .gd
	var base := ProjectSettings.globalize_path(TEST_DIR).path_join("addons")
	_rmtree(TEST_DIR + "/addons")
	var d_allowed := base.path_join("native-allowed")
	DirAccess.make_dir_recursive_absolute(d_allowed)
	_write_text(d_allowed.path_join("addon.json"),
		JSON.stringify({"id": "native-allowed", "name": "Native Allowed", "version": "1.0.0", "api": 1.97, "native_entry": "ImmersiveEnemiesAddon"}))
	var d_blocked := base.path_join("native-blocked")
	DirAccess.make_dir_recursive_absolute(d_blocked)
	_write_text(d_blocked.path_join("addon.json"),
		JSON.stringify({"id": "native-blocked", "name": "Native Blocked", "version": "1.0.0", "api": 1.97, "native_entry": "Node"}))
	var d_gd := base.path_join("gd-thirdparty")
	DirAccess.make_dir_recursive_absolute(d_gd)
	_write_text(d_gd.path_join("addon.json"),
		JSON.stringify({"id": "gd-thirdparty", "name": "Third Party", "version": "1.0.0", "api": 1.9, "entry": "main.gd"}))
	_write_text(d_gd.path_join("main.gd"),
		"extends Node\nvar started := false\nfunc addon_start(_api) -> void:\n\tstarted = true\n")

	# Zipped native_entry add-on (no .gd entry required inside zip)
	var zip_native := base.path_join("native-zip_1.0.0.zip")
	var zp := ZIPPacker.new()
	check(zp.open(zip_native) == OK, "created native_entry test zip")
	zp.start_file("native-zip/addon.json")
	zp.write_file(JSON.stringify({"id": "native-zip", "name": "Native Zip", "version": "1.0.0", "api": 1.97, "native_entry": "ImmersiveWeatherAddon"}).to_utf8_buffer())
	zp.close_file()
	zp.close()

	var m_allowed := AddonLoader.read(d_allowed, "test")
	var m_blocked := AddonLoader.read(d_blocked, "test")
	var m_gd := AddonLoader.read(d_gd, "test")
	var m_zip := AddonLoader.read_zip(zip_native, "test")
	check(bool(m_allowed["ok"]) and str(m_allowed["native_entry"]) == "ImmersiveEnemiesAddon",
		"AddonLoader accepts allowed native_entry without .gd entry: %s" % str(m_allowed.get("problem", "")))
	check(not bool(m_blocked["ok"]) and str(m_blocked["problem"]).contains("not an allowed"),
		"AddonLoader rejects disallowed native_entry: %s" % str(m_blocked.get("problem", "")))
	check(bool(m_gd["ok"]), "AddonLoader keeps third-party .gd add-on loading intact")
	check(bool(m_zip["ok"]) and str(m_zip["native_entry"]) == "ImmersiveWeatherAddon",
		"AddonLoader.read_zip accepts allowed native_entry without .gd file in zip: %s" % str(m_zip.get("problem", "")))

	if AddonApiScript == null or AddonHostScript == null:
		print("addons_modfiles_native_test: no Bridge autoload (-s mode); run addons_modfiles_native_test.tscn for AddonHost/AddonApi checks")
		return

	for allowed in ["BiterRagdollNative", "BiterGoreNative", "AcidGooNative", "BiterAnimNative", "WeatherNative"]:
		check(bool(AddonApiScript.call("is_allowed_native_class", allowed)), "AddonApi allowlists native class %s" % allowed)
	for blocked in ["ModFilesNative", "Node", "OS", "", "BeltSimNative", "ImmersiveEnemiesAddon"]:
		check(not bool(AddonApiScript.call("is_allowed_native_class", blocked)), "AddonApi blocks native class %s" % blocked)

	var host: Node = AddonHostScript.new()
	host.set("autoload", false)
	add_child(host)
	var api_obj: Object = AddonApiScript.new()
	api_obj.call("_setup", host, {"id": "probe", "name": "Probe", "version": "1.0", "dir": ""})
	var wn_obj: Object = api_obj.call("native_class", "WeatherNative")
	var ba_obj: Object = api_obj.call("native_class", "BiterAnimNative")
	check(wn_obj != null and wn_obj.get_class() == "WeatherNative", "api.native_class gives WeatherNative")
	if "--enemies-native=off" in OS.get_cmdline_user_args():
		check(ba_obj == null, "api.native_class respects --enemies-native=off")
	else:
		check(ba_obj != null and ba_obj.get_class() == "BiterAnimNative", "api.native_class gives BiterAnimNative")
	check(api_obj.call("native_class", "ModFilesNative") == null and api_obj.call("native_class", "Node") == null,
		"api.native_class refuses non-allowlisted classes")
	api_obj.call("_let_go")

	# AddonHost defense-in-depth & Node instantiation
	var forced_bad := {"id": "forced-bad", "name": "Forced", "version": "1.0", "api": 1.97,
		"entry": "", "native_entry": "Node", "dir": d_blocked, "ok": true, "problem": ""}
	check(not bool(host.call("start", forced_bad)) and str(forced_bad.get("error", "")).contains("not an allowed"),
		"AddonHost.start refuses disallowed native_entry even if manifest ok=true")

	check(not bool(host.call("start", m_allowed)) and str(m_allowed.get("error", "")).contains("not available"),
		"AddonHost.start reports unavailable native_entry cleanly when not registered yet")

	# Verify non-Node C++ class fails Node check even if test-allowed
	host.set("_test_native_entry", "BiterAnimNative")
	var non_node_m := {"id": "non-node", "name": "NonNode", "version": "1.0", "api": 1.97,
		"entry": "", "native_entry": "BiterAnimNative", "dir": d_allowed, "ok": true, "problem": ""}
	check(not bool(host.call("start", non_node_m)) and str(non_node_m.get("error", "")).contains("extend Node"),
		"AddonHost.start rejects non-Node native_entry class")

	# Verify ClassDB.instantiate succeeds for a real Node class when allowed
	host.set("_test_native_entry", "Node")
	var real_node_m := {"id": "real-node", "name": "RealNode", "version": "1.0", "api": 1.97,
		"entry": "", "native_entry": "Node", "dir": d_allowed, "ok": true, "problem": ""}
	check(bool(host.call("start", real_node_m)) and real_node_m.has("node") and (real_node_m["node"] is Node),
		"AddonHost.start instantiates C++ Node via ClassDB.instantiate and attaches it")
	host.call("stop", real_node_m)
	host.set("_test_native_entry", "")
	check(not real_node_m.has("node"), "AddonHost.stop cleans up native_entry node")

	# Third-party .gd add-on starts and runs normally
	check(bool(host.call("start", m_gd)) and m_gd.has("node") and bool((m_gd["node"] as Node).get("started")),
		"AddonHost.start runs third-party .gd add-on normally")
	host.call("stop", m_gd)
	host.queue_free()


func _write_text(path: String, text: String) -> void:
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f != null:
		f.store_string(text)
		f.close()


func _rmtree(path: String) -> void:
	var g := ProjectSettings.globalize_path(path)
	if not DirAccess.dir_exists_absolute(g):
		return
	for f in DirAccess.get_files_at(g):
		DirAccess.remove_absolute(g.path_join(f))
	for d in DirAccess.get_directories_at(g):
		_rmtree(path.path_join(d))
	DirAccess.remove_absolute(g)


class _FakeCreatures:
	extends RefCounted
	var live: Array = []
	var overrides: Dictionary = {}

	func set_anim_enabled(_on: bool) -> void:
		pass

	func list_live(prefix: String = "") -> Array:
		var out: Array = []
		for item in live:
			var e: Dictionary = item
			if prefix == "" or str(e.get("name", "")).contains(prefix):
				out.append(e)
		return out

	func set_unit_override(unit: int, data: Dictionary) -> void:
		overrides[unit] = data


class _FakeWorld:
	extends RefCounted

	func focus() -> Vector2:
		return Vector2.ZERO


class _FakeAnimApi:
	extends RefCounted
	var creatures := _FakeCreatures.new()
	var world := _FakeWorld.new()
