extends SceneTree
## Terrain Elevation's heights by 32-tile block (ground_height.gd, GroundBlocksNative; --hill-bounds,
## --ground-version, --terrain-threads): every chunk node's box holds the heights under it at random points
## (both channels, and through a fade), and is much shorter than the field's range; a field moved with the
## character, its overlap's heights the same, steps no version in the overlap and holds no node there again;
## a change in one chunk steps that chunk alone (each fade step and its end too); the old ways with the switches.
##   godot --headless --audio-driver Dummy --path client -s res://tests/ground_blocks_test.gd

const GroundHeight := preload("res://scripts/world/ground_height.gd")

const STEP := 2.0
const SIZE := 384  # 768 tiles, as Terrain Elevation's
const ORIGIN := Vector2(-384.0, -384.0)  # a multiple of 64 tiles, as its fields' origins

var fails := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)
	else:
		print("ok: ", what)


## Rolling hills from the world's position alone (so a moved field has the same heights where it overlaps),
## with a terrace (green lower) in a band, and `bump` tiles more round (bump_at) within 12 tiles.
static func _h(x: float, z: float, bump := 0.0, bump_at := Vector2.ZERO) -> Vector3:
	var h := 4.0 + 3.0 * sin(x / 61.0) * cos(z / 47.0) + 1.2 * sin((x + z) / 23.0)
	var low := h - (1.5 if absf(z - 40.0) < 6.0 else 0.0)
	if bump != 0.0 and Vector2(x, z).distance_to(bump_at) < 12.0:
		h += bump
		low += bump
	return Vector3(h, low, 0.3 if absf(z - 40.0) < 6.0 else 0.0)


static func _field(origin: Vector2, bump := 0.0, bump_at := Vector2.ZERO) -> Image:
	var img := Image.create(SIZE, SIZE, false, Image.FORMAT_RGBF)
	var lo := 0.0
	var hi := 0.0
	for j in SIZE:
		for i in SIZE:
			var g := _h(origin.x + (i + 0.5) * STEP, origin.y + (j + 0.5) * STEP, bump, bump_at)
			img.set_pixel(i, j, Color(g.x, g.y, g.z))
			lo = minf(lo, minf(g.x, g.y))
			hi = maxf(hi, maxf(g.x, g.y))
	img.set_meta(&"lift_range", Vector2(lo, hi))
	return img


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	if not ClassDB.class_exists(&"GroundBlocksNative"):
		print("FAIL: GroundBlocksNative missing from the native library")
		quit(1)
		return
	var lib: Object = ClassDB.instantiate(&"GroundBlocksNative")
	var cores := OS.get_processor_count()
	check(int(lib.call(&"get_hill_threads")) == clampi(cores - 2, 1, 8),
		"--terrain-threads: the hills use the cores less 2 (%d of %d)" % [int(lib.call(&"get_hill_threads")), cores])
	lib.call(&"set_hill_threads", 3)
	check(int(lib.call(&"get_hill_threads")) == 3, "--terrain-threads=3 caps them at 3")
	lib.call(&"set_hill_threads", -1)

	GroundHeight.walk_usec = 0
	# Chunk nodes: a 1-tile-tall flat box over each chunk, placed by position, in the tree.
	var holder := Node3D.new()
	root.add_child(holder)
	var nodes := {}
	for cz in range(-10, 10):
		for cx in range(-10, 10):
			var n := MeshInstance3D.new()
			n.position = Vector3(cx * 32.0, 0.0, cz * 32.0)
			holder.add_child(n)
			GroundHeight.cull_box(n, AABB(Vector3(0.0, 0.0, 0.0), Vector3(32.0, 1.0, 32.0)))
			nodes[Vector2i(cx, cz)] = n
	var field0 := _field(ORIGIN)
	var t0 := Time.get_ticks_usec()
	var grid: Dictionary = lib.call(&"build", field0.get_data(), 3, Vector2i(SIZE, SIZE), ORIGIN, STEP, 32.0)
	var build_us := Time.get_ticks_usec() - t0
	t0 = Time.get_ticks_usec()
	lib.call(&"diff", grid, grid)
	var diff_us := Time.get_ticks_usec() - t0
	t0 = Time.get_ticks_usec()
	GroundHeight.set_field(field0, ORIGIN, STEP)
	GroundHeight.flush()
	var set_us := Time.get_ticks_usec() - t0
	print("block grid: build %.2f ms, diff %.3f ms (%d blocks)" % [build_us / 1000.0, diff_us / 1000.0, (grid["hash"] as PackedInt64Array).size()])
	await process_frame
	await process_frame
	var span := GroundHeight.lift_range().y - GroundHeight.lift_range().x
	var holds := _holds(nodes, 64)
	check(holds[0] == 0, "every chunk's box holds the heights (both channels) at 64 random points: %d misses" % holds[0])
	check(float(holds[1]) < span * 0.5,
		"a chunk's box grows by %.2f tiles on average (p50 %.2f, max %.2f), the field's range %.2f" % [holds[1], holds[2], holds[3], span])
	print("set_field with the grid: %.2f ms (768x768 texels, three channels)" % (set_us / 1000.0))

	# A node made before it is in the tree, placed after: the field's room first, its own a frame later.
	var late := MeshInstance3D.new()
	GroundHeight.cull_box(late, AABB(Vector3.ZERO, Vector3(32.0, 1.0, 32.0)))
	holder.add_child(late)
	late.position = Vector3(64.0, 0.0, 64.0)
	var first := late.custom_aabb
	await process_frame
	await process_frame
	var own := GroundHeight.lift_range_in(Rect2(64.0, 64.0, 32.0, 32.0))
	check(first.size.y >= span and is_equal_approx(late.custom_aabb.position.y, own.x) and is_equal_approx(late.custom_aabb.end.y, own.y + 1.0),
		"a node placed after it joined the tree: the field's room at once (%.1f), its own blocks' next frame (%s)" % [first.size.y, late.custom_aabb])

	# The field moved 64 tiles east with the character: the same heights where the fields overlap.
	var mid := Rect2(0.0, 0.0, 32.0, 32.0)
	var west := Rect2(-384.0, 0.0, 32.0, 32.0)  # leaves the field
	var east := Rect2(384.0, 0.0, 32.0, 32.0)  # comes into it (was past its edge)
	var v_mid := GroundHeight.version_in(mid)
	var v_west := GroundHeight.version_in(west)
	var v_east := GroundHeight.version_in(east)
	var v_all := GroundHeight.version()
	var reholds := GroundHeight.block_reholds
	var moved := ORIGIN + Vector2(64.0, 0.0)
	GroundHeight.set_field(_field(moved), moved, STEP)
	GroundHeight.flush()
	await process_frame
	await process_frame
	check(GroundHeight.version() != v_all and GroundHeight.version_in(mid) == v_mid,
		"a moved field steps version() but not the overlap's version_in (%d -> %d)" % [v_mid, GroundHeight.version_in(mid)])
	check(GroundHeight.version_in(west) != v_west and GroundHeight.version_in(east) != v_east,
		"the chunks it left and came to step theirs")
	var moved_reholds := GroundHeight.block_reholds - reholds
	check(moved_reholds > 0 and moved_reholds <= 40,
		"only nodes at the fields' edges are held again: %d of %d" % [moved_reholds, nodes.size()])
	holds = _holds(nodes, 32)
	check(holds[0] == 0, "after the move every box still holds its heights: %d misses" % holds[0])

	# A building's pad in one chunk, faded in: that chunk's version steps with the fade, the others don't.
	var bump_at := Vector2(80.0, 80.0)
	var bumped := Rect2(64.0, 64.0, 32.0, 32.0)
	var far := Rect2(-160.0, -160.0, 32.0, 32.0)
	var v_b := GroundHeight.version_in(bumped)
	var v_far := GroundHeight.version_in(far)
	var img := _field(moved, 3.0, bump_at)
	img.set_meta(&"fade_in", 0.3)
	GroundHeight.set_field(img, moved, STEP)
	GroundHeight.flush()
	var seen := {}
	var fade_misses := 0
	var frames := 0
	while GroundHeight.fading() and frames < 120:
		seen[GroundHeight.version_in(bumped)] = true
		fade_misses += _holds({0: nodes[Vector2i(2, 2)], 1: late}, 16)[0]
		await process_frame
		frames += 1
	await process_frame
	seen[GroundHeight.version_in(bumped)] = true
	check(seen.size() >= 4 and not seen.has(v_b), "the bumped chunk's version steps through the fade: %d values" % seen.size())
	check(GroundHeight.version_in(far) == v_far, "a chunk far from it keeps its version through the fade")
	check(fade_misses == 0, "boxes over the bump hold the heights at every frame of the fade (%d misses)" % fade_misses)
	var after := late.custom_aabb
	var want := GroundHeight.lift_range_in(bumped)
	check(is_equal_approx(after.end.y, want.y + 1.0) and want.y >= own.y + 2.5,
		"after the fade the bumped chunk's box is the new heights' (%s, lift %s)" % [after, want])

	await _slice_parity(nodes, moved)

	# --ground-version=field and --hill-bounds=field: as before.
	GroundHeight.version_blocks = false
	check(GroundHeight.version_in(mid) == GroundHeight.version() and GroundHeight.version_at(1.0, 1.0) == GroundHeight.version(),
		"--ground-version=field: version_in() is version()")
	GroundHeight.version_blocks = true
	GroundHeight.hill_blocks = false
	var n0: MeshInstance3D = nodes[Vector2i(0, 0)]
	GroundHeight.cull_box(n0, AABB(Vector3.ZERO, Vector3(32.0, 1.0, 32.0)))
	check(n0.custom_aabb == GroundHeight.grow(AABB(Vector3.ZERO, Vector3(32.0, 1.0, 32.0)))
		and GroundHeight.lift_range_in(mid) == GroundHeight.lift_range(), "--hill-bounds=field: boxes by the field's whole range")
	GroundHeight.hill_blocks = true

	# A cliff at a chunk's east edge, a terrace 8 tiles tall in the next block (3 tiles out): its rock is
	# stretched fourfold (cliff_seat) and stays inside its node's box; a plain node there keeps its tight box.
	var mat := ShaderMaterial.new()
	mat.shader = Shader.new()
	mat.shader.code = "shader_type spatial; uniform bool ground_low = false;"
	mat.set_shader_parameter("ground_low", true)
	var cliff := MeshInstance3D.new()
	cliff.material_override = mat
	var plain := MeshInstance3D.new()
	holder.add_child(cliff)
	holder.add_child(plain)
	var cliff_box := AABB(Vector3.ZERO, Vector3(32.0, 4.0, 32.0))
	GroundHeight.cull_box(cliff, cliff_box)
	GroundHeight.cull_box(plain, cliff_box)
	GroundHeight.set_field(_terrace_field(), ORIGIN, STEP)
	GroundHeight.flush()
	for i in 4:
		await process_frame
	var cliff_misses := _cliff_misses(cliff)
	check(cliff_misses == 0, "a cliff on an 8-tile terrace at its chunk's edge stays inside its box %s (%d misses)" % [cliff.custom_aabb, cliff_misses])
	var tight := GroundHeight.lift_range_in(Rect2(0.0, 0.0, 32.0, 32.0))
	check(is_equal_approx(plain.custom_aabb.end.y, tight.y + 4.0) and plain.custom_aabb.end.y < cliff.custom_aabb.end.y,
		"a plain node there keeps its own blocks' box (%s)" % plain.custom_aabb)
	GroundHeight.hill_cliff_room = false
	GroundHeight.cull_box(cliff, cliff_box)
	check(_cliff_misses(cliff) > 0, "--hill-bounds-cliffs=own: the stretched rock leaves its box, as the first block boxes")
	GroundHeight.hill_cliff_room = true
	GroundHeight.cull_box(cliff, cliff_box)
	cliff.queue_free()
	plain.queue_free()

	# Versions of blocks far off the field are dropped past BLOCK_VER_MAX, none going back.
	var v_near := GroundHeight.version_in(mid)
	for i in GroundHeight.BLOCK_VER_MAX + 1:
		GroundHeight._block_ver[Vector2i(1000 + i, 1000)] = GroundHeight._ver_count
	var v_gone := GroundHeight.version_at(1000.0 * 32.0, 1000.0 * 32.0)
	GroundHeight._bump_blocks([Vector2i(0, 0)])
	check(GroundHeight._block_ver.size() < 1000 and GroundHeight.version_at(1000.0 * 32.0, 1000.0 * 32.0) >= v_gone
		and GroundHeight.version_in(mid) > v_near, "far blocks' versions pruned (%d kept), none goes back" % GroundHeight._block_ver.size())

	# Flat again: every block that had heights steps, the boxes are the nodes' own.
	var v_end := GroundHeight.version_in(mid)
	GroundHeight.clear()
	await process_frame
	check(GroundHeight.version_in(mid) != v_end and n0.custom_aabb == AABB(Vector3.ZERO, Vector3(32.0, 1.0, 32.0)),
		"flat again: versions step, boxes back to flat")
	await _test_native_apply_prune(holder)
	_test_sampler(lib, field0)
	holder.queue_free()
	await process_frame
	print("ground_blocks_test: %d failures" % fails)
	quit(1 if fails else 0)


## --gh-native-apply: default-on blocks_slice, known_low=0 skip, and sliced _prune_blocks across frames.
func _test_native_apply_prune(holder: Node3D) -> void:
	check(GroundHeight.native_apply and GroundHeight.blocks_slice,
		"--gh-native-apply and default --gh-blocks-slice are on by default")
	var live := MeshInstance3D.new()
	holder.add_child(live)
	GroundHeight.cull_box(live, AABB(Vector3.ZERO, Vector3(4.0, 2.0, 4.0)), 0)
	check(bool(live.get_meta(GroundHeight.META_LOW, true)) == false,
		"cull_box(..., known_low=0) records META_LOW=false without scanning materials")
	# Populate 64 blocks with freed + live nodes and verify _prune_blocks slices under native_apply=true.
	var was_na := GroundHeight.native_apply
	GroundHeight.native_apply = true
	var temp_live: Array = []
	for i in 64:
		var k := Vector2i(500 + i, 500)
		var dead := MeshInstance3D.new()
		var keep := MeshInstance3D.new()
		keep.set_meta(GroundHeight.META_BLOCKS, Rect2i(k, Vector2i.ONE))
		dead.free()
		GroundHeight._block_nodes[k] = [dead, keep, keep]
		temp_live.append(keep)
	GroundHeight._block_adds = GroundHeight._block_prune_at + 1
	GroundHeight._prune_blocks()
	check(GroundHeight.pruning_blocks(), "--gh-native-apply: _prune_blocks starts sliced pass across frames")
	var steps := 0
	while GroundHeight.pruning_blocks() and steps < 64:
		GroundHeight._prune_blocks_step(0)
		steps += 1
	check(not GroundHeight.pruning_blocks() and steps > 1,
		"--gh-native-apply: sliced _prune_blocks drained across %d slices" % steps)
	var clean_ok := true
	for i in 64:
		var k := Vector2i(500 + i, 500)
		var list: Array = GroundHeight._block_nodes.get(k, [])
		if list.size() != 1 or list[0] != temp_live[i]:
			clean_ok = false
		GroundHeight._block_nodes.erase(k)
	for n: Variant in temp_live:
		(n as Node).free()
	live.queue_free()
	check(clean_ok, "--gh-native-apply: sliced _prune_blocks dropped freed & duplicate nodes, kept live ones")
	# Rollback: --gh-native-apply=off runs legacy unsliced _prune_blocks immediately in one call.
	GroundHeight.native_apply = false
	var off_live: Array = []
	for i in 32:
		var k := Vector2i(600 + i, 600)
		var dead := MeshInstance3D.new()
		var keep := MeshInstance3D.new()
		keep.set_meta(GroundHeight.META_BLOCKS, Rect2i(k, Vector2i.ONE))
		dead.free()
		GroundHeight._block_nodes[k] = [dead, keep, keep]
		off_live.append(keep)
	GroundHeight._prune_blocks()
	var off_clean := not GroundHeight.pruning_blocks()
	for i in 32:
		var k := Vector2i(600 + i, 600)
		var list: Array = GroundHeight._block_nodes.get(k, [])
		if list.size() != 1 or list[0] != off_live[i]:
			off_clean = false
		GroundHeight._block_nodes.erase(k)
	for n: Variant in off_live:
		(n as Node).free()
	check(off_clean, "--gh-native-apply=off: legacy _prune_blocks completes synchronously without slicing")
	# GroundHeight.clear() cancels an in-progress sliced prune pass cleanly.
	GroundHeight.native_apply = true
	var cancel_live := MeshInstance3D.new()
	var ck := Vector2i(700, 700)
	cancel_live.set_meta(GroundHeight.META_BLOCKS, Rect2i(ck, Vector2i.ONE))
	GroundHeight._block_nodes[ck] = [cancel_live]
	GroundHeight._prune_blocks()
	var started_c := GroundHeight.pruning_blocks()
	GroundHeight.clear()
	var stopped_c := not GroundHeight.pruning_blocks()
	GroundHeight._block_nodes.erase(ck)
	cancel_live.free()
	GroundHeight.native_apply = was_na
	check(started_c and stopped_c, "--gh-native-apply: GroundHeight.clear() cleanly stops an active sliced prune pass")


## --gh-blocks-slice: the same field after the same field gives every node the same box and every block the same
## version both ways; sliced, set_field's frame walks no block and holds no node again (they follow from the next
## frame), off holds them in that frame as before.
func _slice_parity(nodes: Dictionary, origin: Vector2) -> void:
	var was := GroundHeight.blocks_slice
	var results := {}
	var in_frame := {}
	for sliced: bool in [false, true]:
		GroundHeight.blocks_slice = sliced
		GroundHeight.set_field(_field(origin), origin, STEP)
		GroundHeight.flush()
		await _drain()
		var reholds := GroundHeight.block_reholds
		var v0 := GroundHeight._ver_count
		# Two pads, one taller than the field's range so far (the nodes' room grows).
		var img := _field(origin, 6.0, Vector2(-100.0, 20.0))
		GroundHeight.set_field(img, origin, STEP)
		GroundHeight.flush()
		in_frame[sliced] = [GroundHeight.block_reholds - reholds, GroundHeight.reholding()]
		await _drain()
		var boxes := {}
		for k in nodes:
			boxes[k] = (nodes[k] as MeshInstance3D).custom_aabb
		var vers := {}
		for k in nodes:
			vers[k] = GroundHeight.version_in(Rect2((k as Vector2i).x * 32.0, (k as Vector2i).y * 32.0, 32.0, 32.0)) > v0
		results[sliced] = [boxes, vers, GroundHeight.block_reholds - reholds]
	GroundHeight.blocks_slice = was
	var differ := 0
	for k in nodes:
		if results[false][0][k] != results[true][0][k] or results[false][1][k] != results[true][1][k]:
			differ += 1
	check(differ == 0 and int(results[false][2]) > 0 and int(results[false][2]) == int(results[true][2]),
		"--gh-blocks-slice: same boxes and versions both ways (%d of %d differ; %d / %d nodes held again)" % [
			differ, nodes.size(), int(results[false][2]), int(results[true][2])])
	check(int(in_frame[true][0]) == 0 and bool(in_frame[true][1]) and int(in_frame[false][0]) > 0,
		"--gh-blocks-slice: set_field's frame holds no node again (%d, then from the next frame), =off holds %d in it" % [
			int(in_frame[true][0]), int(in_frame[false][0])])
	var holds := _holds(nodes, 16)
	check(holds[0] == 0, "after the sliced field every box holds its heights: %d misses" % holds[0])


## Frames until no node is waiting to be held again (at most 120).
func _drain() -> void:
	var frames := 0
	while (GroundHeight.reholding() or GroundHeight.walking()) and frames < 120:
		await process_frame
		frames += 1
	await process_frame


## Flat 2 tiles, but east of x = 32 the ground 10 tiles over its low ground's 2 (a terrace 8 tall).
static func _terrace_field() -> Image:
	var img := Image.create(SIZE, SIZE, false, Image.FORMAT_RGBF)
	for j in SIZE:
		for i in SIZE:
			var x := ORIGIN.x + (i + 0.5) * STEP
			img.set_pixel(i, j, Color(10.0 if x >= 32.0 and x < 64.0 else 2.0, 2.0, 0.0))
	img.set_meta(&"lift_range", Vector2(0.0, 10.0))
	return img


## Cliff vertices (0-4 tiles over its ground) along its east edge drawn outside its node's box.
func _cliff_misses(n: MeshInstance3D) -> int:
	var box := n.custom_aabb
	var misses := 0
	for xi in 9:
		for zi in 5:
			for y: float in [0.0, 2.0, 4.0]:
				var x := 24.0 + xi * 0.99
				var z := 2.0 + zi * 7.0
				var h := GroundHeight.cliff_lift(x, y, z)
				if h > box.end.y + 0.001 or h < box.position.y - 0.001:
					misses += 1
	return misses


## Parity + benchmark for GroundBlocksNative.set_field/clear_field/sample_at/sample_at3/sample_batch
## across RF (1-ch), RGF (2-ch), and RGBF (3-ch), inside/edge/outside, and fade mixes.
func _test_sampler(lib: Object, field_rgbf: Image) -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 9001
	var sz := Vector2i(32, 32)
	var origin := Vector2(-32.0, -32.0)
	var step := 2.0
	var prev_origin := Vector2(-28.0, -36.0)
	var prev_step := 2.0
	var img_rf := Image.create(sz.x, sz.y, false, Image.FORMAT_RF)
	var img_rgf := Image.create(sz.x, sz.y, false, Image.FORMAT_RGF)
	var img_rgbf := Image.create(sz.x, sz.y, false, Image.FORMAT_RGBF)
	var prev_img := Image.create(sz.x, sz.y, false, Image.FORMAT_RGBF)
	for j in sz.y:
		for i in sz.x:
			var g := _h(origin.x + (i + 0.5) * step, origin.y + (j + 0.5) * step)
			var pg := _h(prev_origin.x + (i + 0.5) * prev_step, prev_origin.y + (j + 0.5) * prev_step, 1.5, Vector2.ZERO)
			img_rf.set_pixel(i, j, Color(g.x, 0.0, 0.0))
			img_rgf.set_pixel(i, j, Color(g.x, g.y, 0.0))
			img_rgbf.set_pixel(i, j, Color(g.x, g.y, g.z))
			prev_img.set_pixel(i, j, Color(pg.x, pg.y, pg.z))

	var pts := PackedFloat32Array()
	for _k in 400:
		pts.append(origin.x + rng.randf_range(-4.0, sz.x * step + 4.0))
		pts.append(origin.y + rng.randf_range(-4.0, sz.y * step + 4.0))
	# Exact boundary points (gx = -0.5, gx = size.x - 0.5, just outside)
	pts.append_array(PackedFloat32Array([
		origin.x, origin.y,
		origin.x + sz.x * step, origin.y + sz.y * step,
		origin.x - 0.001, origin.y,
		origin.x + sz.x * step + 0.001, origin.y,
	]))

	var n_pts := pts.size() / 2
	var parity_fails := 0
	for ch_idx in 3:
		var img: Image = [img_rf, img_rgf, img_rgbf][ch_idx]
		var ch := ch_idx + 1
		for use_prev in [false, true]:
			lib.call(&"set_field", true, img.get_data(), ch, origin, step, sz,
				prev_img.get_data() if use_prev else PackedByteArray(), 3 if use_prev else 1,
				prev_origin, prev_step, sz if use_prev else Vector2i.ZERO)
			for mix: float in [0.0, 0.35, 1.0]:
				var batch: PackedFloat32Array = lib.call(&"sample_batch", pts, mix)
				if batch.size() != n_pts:
					parity_fails += 1
					continue
				for pi in n_pts:
					var x := pts[pi * 2]
					var z := pts[pi * 2 + 1]
					var ref_h := GroundHeight._at_in(img, origin, step, sz, x, z, 0)
					var ref_g := Vector3(
						ref_h,
						GroundHeight._at_in(img, origin, step, sz, x, z, 1),
						GroundHeight._at_in(img, origin, step, sz, x, z, 2))
					if mix < 1.0:
						var p_h := GroundHeight._at_in(prev_img, prev_origin, prev_step, sz, x, z, 0) if use_prev else 0.0
						ref_h = lerpf(p_h, ref_h, mix)
						var p_g := Vector3(
							GroundHeight._at_in(prev_img, prev_origin, prev_step, sz, x, z, 0),
							GroundHeight._at_in(prev_img, prev_origin, prev_step, sz, x, z, 1),
							GroundHeight._at_in(prev_img, prev_origin, prev_step, sz, x, z, 2)) if use_prev else Vector3.ZERO
						ref_g = p_g.lerp(ref_g, mix)
					var got_h := float(lib.call(&"sample_at", x, z, mix))
					var got_g: Vector3 = lib.call(&"sample_at3", x, z, mix)
					var ref_f32 := PackedFloat32Array([ref_h])[0]
					if var_to_bytes(got_h) != var_to_bytes(ref_h) or var_to_bytes(got_g) != var_to_bytes(ref_g) \
							or var_to_bytes(batch[pi]) != var_to_bytes(ref_f32):
						parity_fails += 1
	check(parity_fails == 0, "GroundBlocksNative sample_at/sample_at3/sample_batch bit-equal to _at_in across RF/RGF/RGBF & fades (%d diffs)" % parity_fails)

	# clear_field resets to 0
	lib.call(&"clear_field")
	check(float(lib.call(&"sample_at", 0.0, 0.0, 1.0)) == 0.0 and (lib.call(&"sample_at3", 0.0, 0.0, 1.0) as Vector3) == Vector3.ZERO,
		"GroundBlocksNative clear_field resets sample_at/sample_at3 to 0")

	# Benchmark: 10,000 samples (GDScript _at_in vs GroundHeight.at / sample_at vs sample_batch)
	var b_pts := PackedFloat32Array()
	b_pts.resize(20000)
	for i in 10000:
		b_pts[i * 2] = ORIGIN.x + rng.randf() * (SIZE * STEP)
		b_pts[i * 2 + 1] = ORIGIN.y + rng.randf() * (SIZE * STEP)
	lib.call(&"set_field", true, field_rgbf.get_data(), 3, ORIGIN, STEP, Vector2i(SIZE, SIZE),
		PackedByteArray(), 1, Vector2.ZERO, 1.0, Vector2i.ZERO)
	var t0 := Time.get_ticks_usec()
	for i in 10000:
		GroundHeight._at_in(field_rgbf, ORIGIN, STEP, Vector2i(SIZE, SIZE), b_pts[i * 2], b_pts[i * 2 + 1])
	var us_gd := Time.get_ticks_usec() - t0
	t0 = Time.get_ticks_usec()
	for i in 10000:
		lib.call(&"sample_at", b_pts[i * 2], b_pts[i * 2 + 1], 1.0)
	var us_nat := Time.get_ticks_usec() - t0
	t0 = Time.get_ticks_usec()
	lib.call(&"sample_batch", b_pts, 1.0)
	var us_batch := Time.get_ticks_usec() - t0
	lib.call(&"clear_field")
	print("GroundBlocksNative sampler bench (10k pts): GD _at_in %d us, native sample_at %d us, sample_batch %d us" % [
		us_gd, us_nat, us_batch])



## [misses, mean growth, p50 growth, max growth] over `nodes`, `per` random points each.
func _holds(nodes: Dictionary, per: int) -> Array:
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	var misses := 0
	var grows: Array = []
	for k in nodes:
		var n: MeshInstance3D = nodes[k]
		var box := n.custom_aabb
		var lo := box.position.y
		var hi := box.end.y - 1.0
		grows.append(hi - lo)
		for i in per:
			var x := n.position.x + rng.randf() * 32.0
			var z := n.position.z + rng.randf() * 32.0
			var g := GroundHeight.at3(x, z)
			if g.x < lo - 0.001 or g.x > hi + 0.001 or g.y < lo - 0.001 or g.y > hi + 0.001:
				misses += 1
	grows.sort()
	var total := 0.0
	for v: float in grows:
		total += v
	return [misses, total / maxf(grows.size(), 1.0), grows[grows.size() / 2], grows[grows.size() - 1]]
