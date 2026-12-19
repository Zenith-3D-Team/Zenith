extends SceneTree
## GroundHeight.set_field without the main thread waiting for the block grid (perf audit S4, --gh-async-grid): a
## 768 x 768 three-channel field as Terrain Elevation's. Checks the previous field stays shown until the job is
## done, then heights, versions and block grid swap together and equal the synchronous result bit for bit, that
## the swap comes within a few frames, that a field set meanwhile waits (newest only), that clear() drops a
## pending field, and prints the main thread's set_field time both ways (headless).
##   godot --headless --audio-driver Dummy --path client -s res://tests/ground_async_test.gd

const GroundHeight := preload("res://scripts/world/ground_height.gd")

const SIZE := 768
const STEP := 1.0
const MAX_FRAMES := 20

var fails := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)
	else:
		print("ok: ", what)


static func _h(x: float, z: float, k: float) -> Vector3:
	var h := 4.0 + k + 3.0 * sin(x / 61.0) * cos(z / 47.0) + 1.2 * sin((x + z) / 23.0)
	return Vector3(h, h - 0.5, 0.2)


static func _field(origin: Vector2, k: float, fade: float) -> Image:
	var f := PackedFloat32Array()
	f.resize(SIZE * SIZE * 3)
	var lo := 0.0
	var hi := 0.0
	var n := 0
	for j in SIZE:
		var z := origin.y + (j + 0.5) * STEP
		for i in SIZE:
			var g := _h(origin.x + (i + 0.5) * STEP, z, k)
			f[n] = g.x
			f[n + 1] = g.y
			f[n + 2] = g.z
			n += 3
			hi = maxf(hi, g.x)
	var img := Image.create_from_data(SIZE, SIZE, false, Image.FORMAT_RGBF, f.to_byte_array())
	img.set_meta(&"lift_range", Vector2(lo, hi))
	if fade > 0.0:
		img.set_meta(&"fade_in", fade)
	return img


static func _sample(origin: Vector2) -> PackedByteArray:
	var out := PackedFloat32Array()
	var rng := RandomNumberGenerator.new()
	rng.seed = 11
	for n in 3000:
		var x := origin.x + rng.randf_range(-8.0, SIZE * STEP + 8.0)
		var z := origin.y + rng.randf_range(-8.0, SIZE * STEP + 8.0)
		var g := GroundHeight.at3(x, z)
		out.append(GroundHeight.at(x, z))
		out.append(g.x)
		out.append(g.y)
		out.append(g.z)
	return out.to_byte_array()


func _initialize() -> void:
	_run.call_deferred()


## Frames until nothing is pending.
func _settle() -> int:
	var n := 0
	while GroundHeight.grid_pending() and n < 200:
		await process_frame
		n += 1
	return n


func _run() -> void:
	var o0 := Vector2(-384.0, -384.0)
	var o1 := Vector2(-128.0, -384.0)
	var o2 := Vector2(128.0, -128.0)
	var f0 := _field(o0, 0.0, 0.0)
	var f1 := _field(o1, 1.0, 0.0)
	var f2 := _field(o2, 2.0, 0.0)

	# Reference: the waiting way.
	GroundHeight.async_grid = false
	GroundHeight.clear()
	GroundHeight.set_field(f0, o0, STEP)
	var ref0 := _sample(o0)
	GroundHeight.set_field(f1, o1, STEP)
	var ref1 := _sample(o1)
	var ref_grid: Dictionary = GroundHeight._g_grid.duplicate(true)
	var ref_ver := GroundHeight.version()
	var sync_us := PackedInt64Array()
	for n in 6:
		var t := Time.get_ticks_usec()
		GroundHeight.set_field(f1 if n % 2 == 0 else f2, o1 if n % 2 == 0 else o2, STEP)
		sync_us.append(Time.get_ticks_usec() - t)
	sync_us.sort()
	GroundHeight.clear()
	GroundHeight.set_field(f2, o2, STEP)
	var ref2 := _sample(o2)
	GroundHeight.clear()

	# Asynchronous.
	GroundHeight.async_grid = true
	GroundHeight.set_field(f0, o0, STEP)
	check(GroundHeight.grid_pending(), "set_field returns with the grid pending")
	check(not GroundHeight.is_on(), "nothing shown before the first field is applied")
	var frames := await _settle()
	check(frames <= MAX_FRAMES, "the first field applied within %d frames (%d)" % [MAX_FRAMES, frames])
	check(GroundHeight.is_on(), "first field shown")
	check(_sample(o0) == ref0, "first field's heights equal the waiting way, bit for bit")
	var shown_before := _sample(o0)
	var tw := Time.get_ticks_usec()
	GroundHeight.set_field(f1, o1, STEP)
	var async_set_us := Time.get_ticks_usec() - tw
	if GroundHeight.grid_pending():
		check(_sample(o0) == shown_before, "the previous field stays shown while the grid is built")
	frames = await _settle()
	check(frames <= MAX_FRAMES, "second field applied within %d frames (%d)" % [MAX_FRAMES, frames])
	check(_sample(o1) == ref1, "second field's heights equal the waiting way, bit for bit")
	check(GroundHeight._g_grid == ref_grid, "block grid equal the waiting way's")
	check(GroundHeight.version() > 0 and ref_ver > 0, "versions step")

	# Newest wins: three fields in a row, the middle one skipped or applied, the last always shown.
	GroundHeight.set_field(f2, o2, STEP)
	GroundHeight.set_field(f0, o0, STEP)
	GroundHeight.set_field(f2, o2, STEP)
	await _settle()
	check(_sample(o2) == ref2, "the newest of several fields is the one shown")

	# flush(): the pending field applied at once (staged or not).
	GroundHeight.set_field(f1, o1, STEP)
	GroundHeight.flush()
	check(not GroundHeight.grid_pending() and _sample(o1) == ref1, "flush applies the pending field at once")
	GroundHeight.set_field(f2, o2, STEP)
	await process_frame
	await process_frame
	var staged_seen := GroundHeight.grid_pending() and GroundHeight._pend.has("staged")
	GroundHeight.flush()
	check(_sample(o2) == ref2, "flush after the texture was sent (staged: %s) applies the field" % staged_seen)
	GroundHeight.set_field(f1, o1, STEP)
	GroundHeight.set_field(f2, o2, STEP)  # (waits behind the first)
	GroundHeight.flush()
	check(not GroundHeight.grid_pending() and _sample(o2) == ref2, "flush applies a waiting field too")
	GroundHeight.pre_upload = false
	GroundHeight.set_field(f1, o1, STEP)
	frames = await _settle()
	check(_sample(o1) == ref1, "pre_upload off: same heights")
	GroundHeight.pre_upload = true

	# clear() drops a pending field.
	GroundHeight.set_field(f1, o1, STEP)
	GroundHeight.clear()
	check(not GroundHeight.grid_pending(), "clear drops the pending field")
	for i in 30:
		await process_frame
	check(not GroundHeight.is_on(), "a dropped field is never applied")

	# Switch off: the old behaviour (applied inside the call).
	GroundHeight.async_grid = false
	GroundHeight.set_field(f1, o1, STEP)
	check(GroundHeight.is_on() and not GroundHeight.grid_pending(), "--gh-async-grid=off applies inside set_field")
	check(_sample(o1) == ref1, "off: heights equal")
	GroundHeight.clear()

	print("[headless] set_field main thread: waiting way median %.2f ms, async %.2f ms (768 x 768 x 3)" % [
		float(sync_us[sync_us.size() / 2]) / 1000.0, float(async_set_us) / 1000.0])
	print("ground_async_test: ", "PASS" if fails == 0 else "%d FAIL" % fails)
	quit(1 if fails > 0 else 0)
