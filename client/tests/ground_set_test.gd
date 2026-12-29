extends SceneTree
## GroundHeight.set_field's cost and result (plan F7, --ground-set): a 768 x 768 three-channel field as
## Terrain Elevation's, set again and again moved 256 tiles, fading in. Times each step (Probing's gh_*
## parts) and the main thread's whole call; checks the new way gives the same heights bit for bit as the
## old (at() and the block grid at every texel centre and between, through a fade and after it), and that
## a fade sends one texture upload, not two.
##   godot --headless --audio-driver Dummy --path client -s res://tests/ground_set_test.gd

const GroundHeight := preload("res://scripts/world/ground_height.gd")
const Probing := preload("res://scripts/debug/probing.gd")

const SIZE := 768
const STEP := 1.0
const ROUNDS := 12

var fails := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)
	else:
		print("ok: ", what)


static func _h(x: float, z: float) -> Vector3:
	var h := 4.0 + 3.0 * sin(x / 61.0) * cos(z / 47.0) + 1.2 * sin((x + z) / 23.0)
	var band := absf(fmod(absf(z), 200.0) - 40.0) < 6.0
	return Vector3(h, h - (1.5 if band else 0.0), 0.3 if band else 0.0)


static func _field(origin: Vector2, fade: float) -> Image:
	var f := PackedFloat32Array()
	f.resize(SIZE * SIZE * 3)
	var lo := 0.0
	var hi := 0.0
	var k := 0
	for j in SIZE:
		var z := origin.y + (j + 0.5) * STEP
		for i in SIZE:
			var g := _h(origin.x + (i + 0.5) * STEP, z)
			f[k] = g.x
			f[k + 1] = g.y
			f[k + 2] = g.z
			k += 3
			lo = minf(lo, minf(g.x, g.y))
			hi = maxf(hi, maxf(g.x, g.y))
	var img := Image.create_from_data(SIZE, SIZE, false, Image.FORMAT_RGBF, f.to_byte_array())
	img.set_meta(&"lift_range", Vector2(lo, hi))
	if fade > 0.0:
		img.set_meta(&"fade_in", fade)
	return img


func _initialize() -> void:
	_run.call_deferred()


## Heights at a few thousand points of the field shown (both channels), as raw bits.
static func _sample(origin: Vector2) -> PackedByteArray:
	var out := PackedFloat32Array()
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	for n in 4000:
		var x := origin.x + rng.randf_range(-8.0, SIZE * STEP + 8.0)
		var z := origin.y + rng.randf_range(-8.0, SIZE * STEP + 8.0)
		var g := GroundHeight.at3(x, z)
		out.append(GroundHeight.at(x, z))
		out.append(g.x)
		out.append(g.y)
		out.append(g.z)
	return out.to_byte_array()


## Sets `fields` one after the other (`mid` checks between: half-way through each fade); returns the
## samples taken after each set, after each fade's middle, and at the end; times in `times`.
func _play(fields: Array, origins: Array, times: Dictionary) -> Array:
	GroundHeight.clear()
	var samples: Array = []
	Probing.on = true
	Probing.prof = {}
	var walls := PackedInt64Array()
	var v0 := GroundHeight.version()
	for n in fields.size():
		var t0 := Time.get_ticks_usec()
		GroundHeight.set_field(fields[n], origins[n], STEP)
		walls.append(Time.get_ticks_usec() - t0)
		samples.append(_sample(origins[n]))
		samples.append(GroundHeight.version() - v0)  # (a counter for the whole run: its steps compared)
		# Half-way through the fade: the mix set by hand so both ways mix the same amount.
		if GroundHeight.fading():
			var was := GroundHeight._mix
			GroundHeight._mix = 0.5
			samples.append(_sample(origins[n]))
			GroundHeight._mix = was
		await process_frame
	if GroundHeight.fading():
		GroundHeight._end_fade()
	samples.append(_sample(origins[-1]))
	samples.append(GroundHeight._g_grid.duplicate(true))
	Probing.on = false
	walls.sort()
	times["median"] = walls[walls.size() / 2]
	times["max"] = walls[walls.size() - 1]
	for k: String in Probing.prof.keys():
		if k.begins_with("gh_"):
			times[k] = int(Probing.prof[k]) / fields.size()
	return samples


func _run() -> void:
	GroundHeight.async_grid = false  # (this test times and compares the waiting way; ground_async_test the other)
	print("building fields...")
	var fields: Array = []
	var origins: Array = []
	for n in ROUNDS:
		var o := Vector2(-384.0 + 256.0 * (n % 3), -384.0 + 256.0 * ((n / 3) % 2))
		origins.append(o)
		fields.append(_field(o, 1.0 if n % 4 != 3 else 0.0))  # most fade in, every fourth at once
	var modes := ["old", "new"]
	var results := {}
	for mode: String in modes:
		GroundHeight.set_mode = mode
		var times := {}
		await _play(fields, origins, times)  # warm-up
		times = {}
		var samples: Array = await _play(fields, origins, times)
		results[mode] = samples
		var parts: Array = []
		for k in ["gh_grid", "gh_fade", "gh_tex", "gh_glob", "gh_blocks", "gh_range", "gh_wait"]:
			if times.has(k):
				parts.append("%s %.2f" % [k, float(times[k]) / 1000.0])
		print("[ground-set=%s] set_field median %.2f ms, max %.2f ms; per call: %s; uploads %d" % [mode,
			float(times["median"]) / 1000.0, float(times["max"]) / 1000.0, ", ".join(parts), GroundHeight.uploads])
	var a: Array = results["old"]
	var b: Array = results["new"]
	check(a.size() == b.size(), "same number of samples (%d / %d)" % [a.size(), b.size()])
	var same := true
	for i in mini(a.size(), b.size()):
		if typeof(a[i]) != typeof(b[i]) or a[i] != b[i]:
			same = false
			print("  differs at sample ", i)
			break
	check(same, "heights, versions and block grid the same bit for bit, old and new")
	# Uploads: one a set in the new way (the field shown never copied into the faded-from texture).
	GroundHeight.set_mode = "new"
	GroundHeight.clear()
	GroundHeight.set_field(fields[0], origins[0], STEP)
	var before := GroundHeight.uploads
	GroundHeight.set_field(fields[1], origins[1], STEP)
	check(GroundHeight.uploads - before == 1, "a fade in the new way uploads one texture (%d)" % (GroundHeight.uploads - before))
	check(GroundHeight.fading(), "it fades")
	GroundHeight.set_mode = "old"
	GroundHeight.clear()
	GroundHeight.set_field(fields[0], origins[0], STEP)
	before = GroundHeight.uploads
	GroundHeight.set_field(fields[1], origins[1], STEP)
	check(GroundHeight.uploads - before == 2, "a fade in the old way uploads two (%d)" % (GroundHeight.uploads - before))
	# --gh-native-apply parity: skips GDScript _floats copy while matching at()/at3() bit-for-bit (including fades).
	var was_native_apply := GroundHeight.native_apply
	GroundHeight.set_mode = "new"
	var na_res := {}
	for na_on: bool in [false, true]:
		GroundHeight.native_apply = na_on
		var na_times := {}
		var na_samples: Array = await _play(fields.slice(0, 4), origins.slice(0, 4), na_times)
		na_res[na_on] = [na_samples, GroundHeight._floats.is_empty()]
	GroundHeight.native_apply = was_native_apply
	var na_off_samples: Array = na_res[false][0]
	var na_on_samples: Array = na_res[true][0]
	var na_same := na_off_samples.size() == na_on_samples.size()
	for i in mini(na_off_samples.size(), na_on_samples.size()):
		if typeof(na_off_samples[i]) != typeof(na_on_samples[i]) or na_off_samples[i] != na_on_samples[i]:
			na_same = false
			break
	check(na_same, "--gh-native-apply on vs off: at()/at3() & block grid bit-for-bit identical across fades")
	check(bool(na_res[true][1]) and not bool(na_res[false][1]),
		"--gh-native-apply=on skips GDScript _floats copy (empty=%s vs off empty=%s)" % [na_res[true][1], na_res[false][1]])
	# Boundary cases for --gh-native-apply on vs off: before apply, RF/RGF/RGBF, OOB, empty image, _prev_raw_data blend (new & old set_mode).
	var was_na_b := GroundHeight.native_apply
	var was_sm_b := GroundHeight.set_mode
	var img_rf := Image.create(8, 8, false, Image.FORMAT_RF)
	var img_rgf := Image.create(8, 8, false, Image.FORMAT_RGF)
	var img_rgbf := Image.create(8, 8, false, Image.FORMAT_RGBF)
	for j in 8:
		for i in 8:
			img_rf.set_pixel(i, j, Color(float(i) * 0.5 - float(j) * 0.25, 0.0, 0.0, 1.0))
			img_rgf.set_pixel(i, j, Color(float(i + j) * 0.4, float(i) * 0.2, 0.0, 1.0))
			img_rgbf.set_pixel(i, j, Color(float(i * 2 + j) * 0.3, float(j) * 0.4, clampf(float(i) / 7.0, 0.0, 1.0), 1.0))
	img_rf.set_meta(&"lift_range", Vector2(-2.0, 4.0))
	img_rgf.set_meta(&"lift_range", Vector2(0.0, 6.0))
	img_rgbf.set_meta(&"lift_range", Vector2(0.0, 8.0))
	img_rgbf.set_meta(&"fade_in", 1.0)
	var probe_pts: Array[Vector2] = [
		Vector2(-10000.0, -10000.0),  # far OOB negative
		Vector2(-16.0, -16.0),        # exact origin corner
		Vector2(-15.0, -15.0),        # first texel center
		Vector2(-8.3, -4.7),          # interior fractional
		Vector2(0.0, 0.0),            # exact far corner
		Vector2(10000.0, 10000.0),    # far OOB positive
	]
	for sm: String in ["new", "old"]:
		GroundHeight.set_mode = sm
		var edge_res := {}
		for na_on: bool in [false, true]:
			GroundHeight.native_apply = na_on
			var rec: Array = []
			GroundHeight.clear()
			GroundHeight._prev_origin = Vector2.ZERO
			GroundHeight._prev_size = Vector2i.ZERO
			for pt: Vector2 in probe_pts:
				rec.append(GroundHeight.at(pt.x, pt.y))
				rec.append(GroundHeight.at3(pt.x, pt.y))
			for f_img: Image in [img_rf, img_rgf]:
				GroundHeight.set_field(f_img, Vector2(-16.0, -16.0), 2.0)
				rec.append(GroundHeight.sample_state())
				for pt: Vector2 in probe_pts:
					rec.append(GroundHeight.at(pt.x, pt.y))
					rec.append(GroundHeight.at3(pt.x, pt.y))
			# Fade from img_rgf -> img_rgbf and probe _prev_raw_data blend at multiple _mix values
			GroundHeight.set_field(img_rgbf, Vector2(-16.0, -16.0), 2.0)
			rec.append(GroundHeight.sample_state())
			for mix_v: float in [0.0, 0.25, 0.5, 0.75, 1.0]:
				GroundHeight._mix = mix_v
				for pt: Vector2 in probe_pts:
					rec.append(GroundHeight.at(pt.x, pt.y))
					rec.append(GroundHeight.at3(pt.x, pt.y))
			# Empty image clears cleanly
			GroundHeight.set_field(Image.new(), Vector2.ZERO, 2.0)
			rec.append(GroundHeight.is_on())
			for pt: Vector2 in probe_pts:
				rec.append(GroundHeight.at(pt.x, pt.y))
				rec.append(GroundHeight.at3(pt.x, pt.y))
			edge_res[na_on] = rec
		var r_off: Array = edge_res[false]
		var r_on: Array = edge_res[true]
		var edge_same := r_off.size() == r_on.size()
		for i in mini(r_off.size(), r_on.size()):
			if typeof(r_off[i]) != typeof(r_on[i]) or r_off[i] != r_on[i]:
				edge_same = false
				print("  boundary diff (set_mode=%s) at %d: off=%s on=%s" % [sm, i, str(r_off[i]).left(80), str(r_on[i]).left(80)])
				break
		check(edge_same, "--gh-native-apply boundary parity (set_mode=%s: before/RF/RGF/RGBF/OOB/blend/empty)" % sm)
	GroundHeight.native_apply = was_na_b
	GroundHeight.set_mode = was_sm_b
	GroundHeight.clear()
	print("ground_set_test: ", "PASS" if fails == 0 else "%d FAIL" % fails)
	quit(1 if fails > 0 else 0)
