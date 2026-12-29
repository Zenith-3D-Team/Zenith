extends SceneTree
## PollutionNative (lt-main-trim): pollution.gd's levels, easing and texture write in C++ give the results the GDScript
## they replaced gave on the same levels (the digests below were taken with both run side by side and equal: the shown
## dictionary after 40 easing steps (keys, order and values), the 128 x 128 texture byte for byte, the far grid, the
## smoggy chunks and their bounds), also through pollution.gd itself (update() eases and writes); and the time each takes.
##
## Run headless:
##   godot --headless --audio-driver Dummy --path client -s res://tests/pollution_native_test.gd

const Pollution := preload("res://scripts/world/pollution.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

const SIZE := 128
const FAR_SIZE := 256
const FAR_CELL_CHUNKS := 4
## Each case's results with the GDScript easing and write (pollution.gd before the port), from _digest().
const EXPECTED := {
	"small": "ed9c155aa97d0fa0b474b4e34445144c",
	"base": "fc588ace0a6587ae33b72031dcbe118c",
	"far cache": "fc0368bfc10df569c87b1c5d806b551a",
	"no smog setting": "7082428479f170e7f14fe27e26c73a74",
	"all zero": "1435d702f47b4336cfbd24d87fa82a60",
	"pollution.gd": "336e207b934578d4bde18f8b73e1bdeb",
	"cache path": "7e33e89340be51db9e36357012eab6cb",
}
## The same under Godot 4.8, whose Image.set_pixel rounds a colour to the nearest of the 256 levels where 4.7 cut the
## fraction off: the texture's bytes differ by at most 1 (measured over every case), everything else is equal.
const EXPECTED_48 := {
	"small": "1edb950ba92fce3ea5aa9f45c95b312f",
	"base": "c022126c80b9cc41dcc807298855d1a1",
	"far cache": "c4f02b3eb42d16a3e6646a8f76562d71",
	"no smog setting": "f114fe554c113b064ef72ca6c3cc5a2d",
	"all zero": "f03f6ae2fedbf81e6fa1dd5643d17779",
	"pollution.gd": "ca97dd1a41baa29891302adb1fe87ebc",
	"cache path": "09f4bdc4607d066ae8d686fb8234128a",
}

var _fails := 0
var _expected: Dictionary = EXPECTED_48 if int(Engine.get_version_info()["hex"]) >= 0x040800 else EXPECTED


func _check(cond: bool, what: String) -> void:
	print(("ok   " if cond else "FAIL ") + what)
	if not cond:
		_fails += 1


# --- cases ------------------------------------------------------------------------------------------------

## Levels round `origin`: some inside the texture, some only in the far grid, some outside both; quantised so that
## some easings land exactly, with zeros and equal pairs among them.
static func _levels(rng: RandomNumberGenerator, n: int, origin: Vector2i, spread: int) -> Dictionary:
	var out := {}
	for i in n:
		var c := origin + Vector2i(rng.randi_range(-spread, SIZE + spread), rng.randi_range(-spread, SIZE + spread))
		var r := rng.randf()
		var v := Vector2.ZERO
		if r < 0.1:
			v = Vector2.ZERO
		elif r < 0.3:
			v = Vector2(snappedf(rng.randf(), 0.125), snappedf(rng.randf(), 0.125))
		elif r < 0.4:
			v = Vector2(rng.randf_range(0.0, 0.004), rng.randf_range(0.0, 0.004))  # (round SMOG_SHOWN)
		else:
			v = Vector2(rng.randf_range(-0.1, 1.2), rng.randf_range(0.0, 1.0))
		out[c] = v
	return out


## One string for a case's results: the shown levels (keys, order, values), the texture, the far grid, the smoggy
## chunks and their bounds.
static func _digest(shown: Dictionary, img: Image, r: Array) -> String:
	return var_to_bytes([shown.keys(), shown.values(), img.get_data(), r[0], Array(r[1]), r[2]]).hex_encode().md5_text()


func _case(name: String, seed: int, n_target: int, n_shown: int, spread: int, want_smog: bool) -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed
	var origin := Vector2i(rng.randi_range(-300, 300), rng.randi_range(-300, 300))
	var far_origin := origin + Vector2i(SIZE / 2, SIZE / 2) - Vector2i(FAR_SIZE * FAR_CELL_CHUNKS / 2, FAR_SIZE * FAR_CELL_CHUNKS / 2) + Vector2i(rng.randi_range(-40, 40), rng.randi_range(-40, 40))
	var target := _levels(rng, n_target, origin, spread)
	var shown_a := _levels(rng, n_shown, origin, spread)
	for c in target.keys():  # (most chunks shown already, near their target)
		if rng.randf() < 0.6:
			shown_a[c] = (target[c] as Vector2) if rng.randf() < 0.3 else (target[c] as Vector2) + Vector2(rng.randf_range(-0.2, 0.2), rng.randf_range(-0.2, 0.2))
	var nat: RefCounted = ClassDB.instantiate(&"PollutionNative")
	nat.call("set_levels", target, shown_a)
	var step := 0.016 / 4.0
	var cpp_us := 0
	var moving := 0
	for s in 40:
		var t0 := Time.get_ticks_usec()
		if nat.call("ease", step):
			moving += 1
		cpp_us += Time.get_ticks_usec() - t0
	var img_b := Image.create(SIZE, SIZE, false, Image.FORMAT_RGBA8)
	img_b.fill(Color(0.3, 0.2, 0.1, 0.5))  # (filled by write())
	var far_in := PackedByteArray()
	far_in.resize(FAR_SIZE * FAR_SIZE)
	far_in.fill(7)  # (zeroed by write())
	var t1 := Time.get_ticks_usec()
	var rb: Array = nat.call("write", img_b, far_in, origin, far_origin, want_smog)
	var shown_b: Dictionary = nat.call("levels_dict", "shown")
	var cpp_w := Time.get_ticks_usec() - t1
	_check(_digest(shown_b, img_b, rb) == _expected[name], "%s: 40 easing steps (%d moving) and the write give the GDScript's levels, texture, far grid and smoggy chunks (%d shown, %d smoggy)" % [
		name, moving, shown_b.size(), (rb[1] as Array).size()])
	print("     C++ ease %.3f ms a step, write %.3f ms" % [cpp_us / 40000.0, cpp_w / 1000.0])


## pollution.gd itself: a `pol` square, then another, and update() easing and writing over a few seconds.
func _through_pollution() -> void:
	var p := Pollution.new()
	p._cache_enabled = false
	root.add_child(p)
	var rng := RandomNumberGenerator.new()
	rng.seed = 99
	var w := 25
	var l: Array = []
	for i in w * w:
		l.append(0.0 if rng.randf() < 0.2 else rng.randf_range(0.0, 9000.0))
	p.handle({"w": w, "cx": -12, "cy": -12, "md": 60, "l": l})
	p.update(Vector2(3.0, 5.0), 0.2, 0.05)
	var l2: Array = []
	for i in w * w:  # (the next `pol`: levels move, some chunks clear, so update() eases over frames)
		l2.append(0.0 if rng.randf() < 0.3 else float(l[i]) * rng.randf_range(0.2, 3.0))
	p.handle({"w": w, "cx": -12, "cy": -12, "md": 60, "l": l2})
	var steps := 0
	for i in 30:
		if p._easing:
			steps += 1
		p.update(Vector2(3.0, 5.0), 0.2, 0.05)
	p._strength = 1.0
	p._write()
	_check(steps > 10 and _digest(_map(p, "shown"), p._image, [p._far_cur, p._smog_chunks, p._smog_bounds]) == _expected["pollution.gd"],
		"pollution.gd: %d easing frames and a write give the GDScript's levels, texture, far grid and smoggy chunks (%d)" % [steps, p._smog_chunks.size()])
	p.queue_free()


## A level map of pollution.gd's: before the port its dictionaries, after it the native's copies (keys in order).
static func _map(p: Node, which: String) -> Dictionary:
	if p.has_method("debug_levels"):
		return p.debug_levels(which)
	return p.get("_" + which)


## pollution.gd's cache path: a live square, a sparse sweep (some inside the square), chart pollution, a new tree
## damage threshold (every chunk re-levelled), the live square cleared, the disk cache's bytes, a surface switch there
## and back, sample_at, and a trim past CACHE_MAX_CHUNKS (ties in distance kept in the GDScript sort's order).
func _through_cache() -> void:
	var p := Pollution.new()
	p._cache_enabled = true
	p._save_id = "ltmaintrimtest"
	p._surface_index = 1
	root.add_child(p)
	var rng := RandomNumberGenerator.new()
	rng.seed = 77
	var w := 25
	var l: Array = []
	for i in w * w:
		l.append(0.0 if rng.randf() < 0.2 else rng.randf_range(0.0, 9000.0))
	p.handle({"w": w, "cx": -12, "cy": -12, "md": 60, "l": l})
	var sp: Array = []
	for i in 400:
		sp.append_array([rng.randi_range(-60, 60), rng.randi_range(-60, 60), 0.0 if rng.randf() < 0.15 else rng.randf_range(0.0, 6000.0)])
	p.handle_sparse({"md": 60, "l": sp})
	for i in 50:
		p.ingest_chart_pollution(Vector2i(rng.randi_range(-80, 80), rng.randi_range(-80, 80)), 0.0 if rng.randf() < 0.2 else rng.randf_range(0.0, 5000.0))
	var mp := {}
	for i in 50:
		mp[Vector2i(rng.randi_range(-80, 80), rng.randi_range(-80, 80))] = rng.randf_range(0.0, 5000.0)
	p.sync_map_pollution(mp)
	for i in 10:
		p.update(Vector2(3.0, 5.0), 0.2, 0.05)
	p.handle({"w": w, "cx": -12, "cy": -12, "md": 90, "l": l})
	for i in 10:
		p.update(Vector2(3.0, 5.0), 0.2, 0.05)
	p.handle({"w": 0})
	for i in 10:
		p.update(Vector2(40.0, -20.0), 0.2, 0.05)
	var parts: Array = []
	for which: String in ["raw", "target", "shown"]:
		var d := _map(p, which)
		parts.append_array([d.keys(), d.values()])
	var job: RefCounted = p._prepare_cache_write_job()
	parts.append(job.payload)
	var samples := []
	for i in 40:
		samples.append(p.sample_at(Vector2(rng.randf_range(-1500, 1500), rng.randf_range(-1500, 1500))))
	parts.append(samples)
	p._strength = 1.0
	p._write()
	parts.append_array([p._image.get_data(), p._far_cur, Array(p._smog_chunks), p._smog_bounds])
	p._dirty_disk = false
	p.set_surface(2)
	parts.append(_map(p, "shown").size())
	p.set_surface(1)
	for which: String in ["raw", "target", "shown"]:
		var d := _map(p, which)
		parts.append_array([d.keys(), d.values()])
	# Past CACHE_MAX_CHUNKS: the farthest from the focus dropped.
	var big: Array = []
	for i in Pollution.CACHE_MAX_CHUNKS + 500:
		big.append_array([300 + i % 260, -130 + i / 260, 100.0 + float(i % 97)])
	p.handle_sparse({"md": 90, "l": big})
	var tgt := _map(p, "target")
	parts.append_array([tgt.size(), tgt.keys().slice(0, 200), tgt.keys().slice(-200)])
	p._dirty_disk = false
	var got := var_to_bytes(parts).hex_encode().md5_text()
	print("     cache path digest %s (%d chunks after the trim)" % [got, tgt.size()])
	_check(got == _expected["cache path"], "pollution.gd's cache path: levels, disk bytes, surface switch, sample_at and trim as the GDScript")
	p.queue_free()


## A welcome that configures the same save on another surface (a reconnect there): none of the
## first surface's pollution goes with it, and it's there again on return.
func _configure_surface() -> void:
	var p := Pollution.new()
	p._cache_enabled = true
	root.add_child(p)
	var dir := "user://pollution-configure-test"
	p.configure("cfgtest", 1, dir)
	p.handle_sparse({"md": 60, "l": [3, 4, 900.0]})
	p.configure("cfgtest", 2, dir)
	var bled: bool = p.has_cached_chunk(Vector2i(3, 4))
	p.configure("cfgtest", 1, dir)
	_check(not bled and p.has_cached_chunk(Vector2i(3, 4)), "pollution.gd: configure() of the same save on another surface keeps each surface's own (bled %s)" % bled)
	p.queue_free()
	DirAccess.remove_absolute(dir.path_join("cfgtest/s1.zpol"))
	DirAccess.remove_absolute(dir.path_join("cfgtest/s2.zpol"))
	DirAccess.remove_absolute(dir.path_join("cfgtest"))
	DirAccess.remove_absolute(dir)


func _initialize() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_exists(&"PollutionNative"):
		_check(false, "PollutionNative in the native library")
		quit(1)
		return
	_case("small", 1, 300, 200, 10, true)
	_case("base", 2, 3000, 2500, 60, true)
	_case("far cache", 3, 20000, 18000, 600, true)
	_case("no smog setting", 4, 3000, 2500, 60, false)
	_case("all zero", 5, 0, 500, 10, true)
	_through_pollution()
	_through_cache()
	_configure_surface()
	print("pollution_native_test: %s (%d failures)" % ["PASS" if _fails == 0 else "FAIL", _fails])
	quit(1 if _fails > 0 else 0)
