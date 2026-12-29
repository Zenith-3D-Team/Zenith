extends SceneTree
## DecorNative (client/native/belt_sim/src/decor_native.cpp) via decoratives.gd's _run_job:
## synthetic chunks built through DecorNative, verifying Godot hash() parity, determinism,
## raised-grass budgets, edge-tuft ordering, model buckets, edge groups, and timing.
##
##   godot --headless --audio-driver Dummy --path client --log-file <abs> -s res://tests/decor_native_test.gd

const Decoratives := preload("res://scripts/world/decoratives.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

var fails := 0


func _initialize() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_exists(&"DecorNative"):
		print("decor_native_test: DecorNative not loaded, skipped")
		quit(0)
		return
	var nat: Object = ClassDB.instantiate(&"DecorNative")
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	# hash parity
	var bad := 0
	for i in 20000:
		var x := rng.randi_range(-100000, 100000)
		var y := rng.randi_range(-100000, 100000)
		var z := rng.randi_range(0, 40)
		if hash(Vector2i(x, y)) != int(nat.call("hash2", x, y)) or hash(Vector3i(x, y, z)) != int(nat.call("hash3", x, y, z)):
			bad += 1
	_check(bad == 0, "hash() parity (%d of 20000 differ)" % bad)

	Decoratives._sync_packs()
	Decoratives.index()
	var kinds := {}
	kinds["tuft"] = _kind(rng, 3, false, 0.6, false, 0)
	kinds["carpet"] = _kind(rng, 2, false, 0.3, true, 0)
	kinds["flat"] = _kind(rng, 4, false, 0.0, false, 0, 6.0)
	kinds["upright"] = _kind(rng, 2, true, 0.0, false, 0)
	kinds["modelled"] = _kind(rng, 3, false, 0.8, false, 3)
	kinds["modelup"] = _kind(rng, 1, true, 0.0, false, 2)
	var names := {}
	var n := 1
	for k in kinds:
		Decoratives._kind_data[k] = kinds[k]
		names[n] = k
		n += 1
	var nat_us := 0
	var instances := 0
	var det_ok := true
	var inv_ok := true
	Decoratives._decor_native = nat
	_piece_checks(nat)
	_colour_checks(nat)
	for chunk_i in 24:
		var c := Vector2i(rng.randi_range(-30, 30), rng.randi_range(-30, 30))
		var list := []
		for _i in rng.randi_range(500, 4000):
			list.append_array([rng.randi_range(1, 6), rng.randi_range(0, 31), rng.randi_range(0, 31), rng.randi_range(0, 3)])
		var density := 1.0 if chunk_i % 3 == 0 else 0.7
		var near_masks := chunk_i % 2 == 0
		var job_a := _job(rng, c, list, names, density, near_masks)
		var job_b := _job(rng, c, list, names, density, near_masks)
		var t0 := Time.get_ticks_usec()
		Decoratives._run_job(job_a)
		nat_us += Time.get_ticks_usec() - t0
		Decoratives._run_job(job_b)
		if _compare(job_a, job_b) != 0.0:
			det_ok = false
		for g: Array in job_a.groups:
			var count := int(g[2])
			var buf: PackedFloat32Array = g[1]
			var kd = g[3]
			var rising := int(g[4])
			instances += count
			if buf.size() != count * Decoratives.STRIDE or rising < 0 or rising > count:
				inv_ok = false
			if kd.grass_height <= 0.0 and rising != 0:
				inv_ok = false
			if g.size() >= 6:
				var m_total := 0
				for b: Array in g[5]:
					m_total += int(b[1])
				var expect_m := count if kd.upright else rising
				if m_total != expect_m:
					inv_ok = false
		for eg: Array in job_a.edge_groups:
			if (eg[1] as PackedFloat32Array).size() != int(eg[2]) * Decoratives.STRIDE:
				inv_ok = false
	_old_library_checks(nat, rng, names)
	Decoratives._decor_native = null
	print("decor_native_test: %d instances over 24 chunks, native %.2f ms" % [instances, nat_us / 1000.0])
	_check(instances > 0 and det_ok and inv_ok, "DecorNative builds deterministic valid buffers (%d instances, det=%s, inv=%s)" % [instances, det_ok, inv_ok])
	quit(1 if fails > 0 else 0)


## A library from before a tile had more than one piece: place without the last value, two numbers a piece, no colours.
class OldDecor extends RefCounted:
	var nat: Object

	func place(list: PackedInt32Array, cx: int, cy: int, mask: PackedInt32Array, density: float) -> Dictionary:
		var made: Dictionary = nat.call("place", list, cx, cy, mask, density, 1)
		var tiles := []
		for three: PackedInt32Array in made["tiles"]:
			var two := PackedInt32Array()
			for i in range(0, three.size(), 3):
				two.append_array([three[i], three[i + 1]])
			tiles.append(two)
		return {"ids": made["ids"], "tiles": tiles}

	func fill_group(tiles: PackedInt32Array, cfg: Dictionary, uvs: PackedFloat32Array, sizes: PackedFloat32Array, shifts: PackedFloat32Array, blocks: Array) -> Dictionary:
		var three := PackedInt32Array()
		for i in range(0, tiles.size(), 2):
			three.append_array([tiles[i], tiles[i + 1], 0])
		return nat.call("fill_group", three, cfg, uvs, sizes, shifts, blocks)

	func build_mask(cx: int, cy: int, tiles: Variant, floors: Variant, recs: Variant, foot: Variant, silos: Variant, spill: Variant, vfx: Variant) -> Dictionary:
		return nat.call("build_mask", cx, cy, tiles, floors, recs, foot, silos, spill, vfx)


## With such a library the plants are laid out as with --ground-plants=old, not left out.
func _old_library_checks(nat: Object, rng: RandomNumberGenerator, names: Dictionary) -> void:
	var was := Decoratives.plants_old
	var c := Vector2i(4, -7)
	var list := []
	for _i in 2000:
		list.append_array([rng.randi_range(1, 6), rng.randi_range(0, 31), rng.randi_range(0, 31), rng.randi_range(0, 3)])
	Decoratives.plants_old = true
	var wanted := _job(rng, c, list, names, 0.7, false)
	Decoratives._run_job(wanted)
	Decoratives.plants_old = false
	var old := OldDecor.new()
	old.nat = nat
	Decoratives._use_native(old)
	_check(Decoratives.plants_old and Decoratives._old_library, "an older library is known by what it lacks")
	var made := _job(rng, c, list, names, 0.7, false)
	Decoratives._run_job(made)
	_check(not made.groups.is_empty() and _compare(wanted, made) == 0.0, "and lays the plants out as --ground-plants=old does (%d kinds)" % made.groups.size())
	var picture := Image.create_empty(2, 2, false, Image.FORMAT_RGBA8)
	picture.fill(Color(0.5, 0.25, 0.125))
	_check(Decoratives._coloured(picture, Color.RED, false) == picture and Decoratives._plant_colours([picture]) == [Color.BLACK, Color.BLACK],
		"pictures stay as they are")
	Decoratives._use_native(nat)
	_check(not Decoratives._old_library, "one that has it all is taken as it is")
	Decoratives.plants_old = was


## Factorio's amount: that many pieces on the tile, each somewhere on it and with a picture of its own, the
## same every time; two kinds on one tile apart. Old: one in the middle.
func _piece_checks(nat: Object) -> void:
	var list := PackedInt32Array()
	for i in 1024:
		list.append_array([1, i % 32, i / 32, 1 + i % 6, 2, i % 32, i / 32, 0])
	var none := PackedInt32Array()
	var placed: Dictionary = nat.call("place", list, -2, 3, none, 1.0, 255)
	var one: PackedInt32Array = placed["tiles"][0]
	var pieces := 0
	for i in 1024:
		pieces += 1 + i % 6
	_check(one.size() == pieces * 3 and (placed["tiles"][1] as PackedInt32Array).size() == 1024 * 3, "every piece of a tile's amount is placed, a list without amounts one a tile")
	_check((nat.call("place", list, -2, 3, none, 1.0, 1)["tiles"][0] as PackedInt32Array).size() == 1024 * 3, "at most one a tile when asked (--ground-plants=old)")
	var half: PackedInt32Array = nat.call("place", list, -2, 3, none, 0.5, 255)["tiles"][0]
	_check(absf(half.size() / 3.0 / pieces - 0.5) < 0.05, "half the density keeps half the pieces: %d of %d" % [half.size() / 3, pieces])
	var cfg := {"cx": -2, "cy": 3, "upright": false, "has_flat": true, "lift": 0.0, "grass_height": 0.0, "grass_carpet": false, "rising": 0,
		"flat_near": false, "model_count": 0, "model_scale": 1.0, "model_hs": 1.0, "model_shift": Vector2.ZERO, "scatter": true, "seed": 77}
	var uvs := PackedFloat32Array()
	var sizes := PackedFloat32Array()
	var shifts := PackedFloat32Array()
	for v in 12:
		uvs.append_array([v / 12.0, 1.0 / 12.0, 1.0, 0.0])
		sizes.append_array([1.0, 1.0])
		shifts.append_array([0.0, 0.0])
	var buf: PackedFloat32Array = nat.call("fill_group", one, cfg, uvs, sizes, shifts, [])["buffer"]
	_check(buf == nat.call("fill_group", one, cfg, uvs, sizes, shifts, [])["buffer"], "a rebuild draws the same")
	var tiles := {}
	var quarters := PackedInt32Array([0, 0, 0, 0])
	var seen := PackedInt32Array()
	seen.resize(12)
	for i in pieces:
		var x := buf[i * 16 + 3]
		var y := buf[i * 16 + 11]
		var t := Vector2i(floori(x), floori(y))
		tiles[t] = int(tiles.get(t, 0)) + 1
		quarters[int(x - t.x >= 0.5) + 2 * int(y - t.y >= 0.5)] += 1
		seen[roundi(buf[i * 16 + 12] * 12.0)] += 1
	var on_tile := tiles.size() == 1024
	for i in 1024:
		on_tile = on_tile and int(tiles.get(Vector2i(-64 + i % 32, 96 + i / 32), 0)) == 1 + i % 6
	_check(on_tile, "each piece stays on its own tile")
	var even := true
	for q in quarters:
		even = even and absf(q / float(pieces) - 0.25) < 0.03
	for v in seen:
		even = even and absf(v / float(pieces) - 1.0 / 12.0) < 0.025
	_check(even, "spread evenly over the tile and the pictures: %s %s" % [quarters, seen])
	cfg["seed"] = 78
	var other: PackedFloat32Array = nat.call("fill_group", one, cfg, uvs, sizes, shifts, [])["buffer"]
	var together := 0
	for i in pieces:
		together += int(absf(buf[i * 16 + 3] - other[i * 16 + 3]) < 0.01 and absf(buf[i * 16 + 11] - other[i * 16 + 11]) < 0.01)
	_check(together < pieces / 100, "another kind on the same tile stands elsewhere: %d of %d together" % [together, pieces])
	cfg["scatter"] = false
	cfg["seed"] = 0
	var middle: PackedFloat32Array = nat.call("fill_group", one, cfg, uvs, sizes, shifts, [])["buffer"]
	var centred := true
	for i in pieces:
		centred = centred and fposmod(middle[i * 16 + 3], 1.0) == 0.5 and fposmod(middle[i * 16 + 11], 1.0) == 0.5
	_check(centred, "the old way stands in the tile's middle")
	# What stands up keeps clear of the blocked tiles beside its own: here every other column.
	var blocks := []
	for m in 9:
		var rows := PackedInt32Array()
		rows.resize(32)
		rows.fill(0x55555555)
		blocks.append(rows)
	cfg["scatter"] = true
	cfg["upright"] = true
	cfg["flat_near"] = true
	cfg["keep_off"] = 0.25
	var moved: Dictionary = nat.call("fill_group", one, cfg, uvs, sizes, shifts, blocks)
	var clear: PackedFloat32Array = moved["buffer"]
	_check((moved["edge_tiles"] as PackedInt32Array).size() > 0, "and says so, for a build that only looks for changes")
	var kept := true
	for i in pieces:
		var x := clear[i * 16 + 3]
		var inside := fposmod(x, 1.0)
		kept = kept and ((floori(x) & 1) == 0 or (inside >= 0.25 and inside <= 0.75))
	_check(kept, "an upright piece stays a quarter tile off the building beside it")
	# A mod that fills every tile to the brim: each kind stays under the limit, every tile keeps some.
	var full := PackedInt32Array()
	for i in 1024:
		full.append_array([1, i % 32, i / 32, 255, 2, i % 32, i / 32, 3])
	var many: Array = nat.call("place", full, 0, 0, none, 1.0, 255)["tiles"]
	_check((many[0] as PackedInt32Array).size() == 16 * 1024 * 3 and (many[1] as PackedInt32Array).size() == 3 * 1024 * 3,
		"255 pieces on every tile are cut to 16 each, another kind's 3 stay: %d" % ((many[0] as PackedInt32Array).size() / 3))


## The tint as the real game's pictures show it, and a picture's look.
func _colour_checks(nat: Object) -> void:
	var px := PackedByteArray([124, 117, 110, 255, 200, 200, 200, 100, 0, 0, 0, 80, 50, 60, 70, 0])
	var sulfur: PackedByteArray = nat.call("tint_pixels", px, PackedFloat32Array([0.788, 0.627, 0.167, 1.0]), true, 0, 4)
	_check(sulfur.slice(0, 4) == PackedByteArray([195, 147, 37, 255]) and sulfur[4] == 232 and sulfur[7] == 100, "tint_as_overlay: dark doubled, light screened: %s" % sulfur)
	var part: PackedByteArray = nat.call("tint_pixels", px, PackedFloat32Array([0.5, 2.0, 1.0, 0.5]), false, 1, 2)
	_check(part.slice(0, 4) == px.slice(0, 4) and part.slice(4, 8) == PackedByteArray([100, 255, 200, 50]) and part.slice(8) == px.slice(8), "multiplied within the given pixels only: %s" % part)
	var look: PackedFloat32Array = nat.call("look_of_pixels", px, 0, 4)
	var dark := Color8(124, 117, 110)
	var light := Color8(200, 200, 200)
	var numbers := dark.lerp(light, 100.0 / 355.0)
	var linear := dark.srgb_to_linear().lerp(light.srgb_to_linear(), 100.0 / 355.0)
	var right := look.size() == 6
	for c in (3 if right else 0):
		right = right and absf(look[c] - numbers[c]) < 0.001 and absf(look[c + 3] - linear[c]) < 0.001
	_check(right and look[3] > numbers.srgb_to_linear().r + 0.005, "a picture's colour without its black shadow, as numbers and in linear light: %s" % look)


func _check(ok: bool, what: String) -> void:
	if ok:
		print("PASS ", what)
	else:
		fails += 1
		print("FAIL ", what)


func _kind(rng: RandomNumberGenerator, variants: int, upright: bool, grass: float, carpet: bool, models: int, big := 1.0) -> Object:
	var d := Decoratives.KindData.new()
	d.upright = upright
	d.lift = 0.016
	d.grass_height = grass
	d.grass_carpet = carpet
	for _v in variants:
		d.uvs.append(Vector4(rng.randf(), rng.randf(), rng.randf(), rng.randf()))
		d.sizes.append(Vector2(rng.randf_range(0.5, 2.0) * big, rng.randf_range(0.5, 2.0) * big))
		d.shifts.append(Vector2(rng.randf_range(-0.5, 0.5), rng.randf_range(-0.5, 0.5)))
	for m in models:
		d.model_paths.append("m%d" % m)
	d.model_scale = 1.3
	d.model_height_scale = 0.9
	d.model_shift = Vector2(0.1, -0.2)
	d.grass_triangles = 40
	return d


func _job(rng: RandomNumberGenerator, c: Vector2i, list: Array, names: Dictionary, density: float, near_masks: bool) -> Object:
	var job := Decoratives.BuildJob.new()
	job.chunk = c
	job.list = list
	job.density = density
	job.names = names
	var s := rng.state
	var r2 := RandomNumberGenerator.new()
	r2.seed = hash(c)
	job.spill_in = PackedInt32Array([c.x * 32 + 2, c.y * 32 + 3, c.x * 32 + 9, c.y * 32 + 6])
	if near_masks:
		for dy in range(-1, 2):
			for dx in range(-1, 2):
				if dx == 0 and dy == 0:
					continue
				var m := PackedInt32Array()
				m.resize(32)
				for i in 32:
					m[i] = r2.randi() & r2.randi() & r2.randi()
				job.near[Vector2i(dx, dy)] = m
	rng.state = s
	return job


## Largest absolute difference over everything a job made; INF for a different shape.
func _compare(a: Object, b: Object) -> float:
	var worst := 0.0
	if a.groups.size() != b.groups.size() or a.edge_groups.size() != b.edge_groups.size() or a.edge != b.edge or a.edge_dirs != b.edge_dirs or a.mask != b.mask:
		print("shape differs: groups %d/%d edge_groups %d/%d edge %d/%d dirs %d/%d" % [a.groups.size(), b.groups.size(), a.edge_groups.size(), b.edge_groups.size(), a.edge.size(), b.edge.size(), a.edge_dirs, b.edge_dirs])
		return INF
	for i in a.groups.size():
		var ga: Array = a.groups[i]
		var gb: Array = b.groups[i]
		if ga[0] != gb[0] or ga[2] != gb[2] or ga[4] != gb[4] or ga.size() != gb.size():
			print("group %d header differs: %s %d %d / %s %d %d" % [i, ga[0], ga[2], ga[4], gb[0], gb[2], gb[4]])
			return INF
		worst = maxf(worst, _arr_diff(ga[1], gb[1]))
		if ga.size() >= 6:
			for k in (ga[5] as Array).size():
				var ba: Array = ga[5][k]
				var bb: Array = gb[5][k]
				if ba[1] != bb[1]:
					return INF
				worst = maxf(worst, _arr_diff(ba[0], bb[0]))
	for i in a.edge_groups.size():
		var ea: Array = a.edge_groups[i]
		var eb: Array = b.edge_groups[i]
		if ea[0] != eb[0] or ea[2] != eb[2]:
			return INF
		worst = maxf(worst, _arr_diff(ea[1], eb[1]))
	return worst


func _arr_diff(a: PackedFloat32Array, b: PackedFloat32Array) -> float:
	if a.size() != b.size():
		return INF
	var w := 0.0
	for i in a.size():
		w = maxf(w, absf(a[i] - b[i]))
	return w
