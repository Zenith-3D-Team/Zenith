extends SceneTree
## Unit, parity, and edge-case/bounds tests for WorldBridgeHotNative and its integrations
## in world.gd, bridge.gd, and main.gd.
##   godot --headless --audio-driver Dummy --path client -s res://tests/world_bridge_hot_native_test.gd

const NativeLibrary := preload("res://scripts/native_library.gd")
const BridgeScript := preload("res://scripts/net/bridge.gd")

var WorldMirror: Script
var MainScript: Script

var checked := 0
var fails := 0


func _check(cond: bool, what: String) -> void:
	checked += 1
	if not cond:
		fails += 1
		if fails <= 32:
			print("FAIL: %s" % what)


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_exists(&"WorldBridgeHotNative"):
		print("world_bridge_hot_native_test: WorldBridgeHotNative not loaded, skipped")
		quit(0)
		return
	WorldMirror = load("res://scripts/world/world.gd")
	MainScript = load("res://scripts/main.gd")
	var hot: RefCounted = ClassDB.instantiate(&"WorldBridgeHotNative")
	_test_shadow_hull_and_runs(hot)
	_test_subscription_and_ranking(hot)
	_test_lod_and_hydration(hot)
	_test_bridge_reorder_nack_coalesce(hot)
	_test_main_routing_and_math(hot)
	_test_bounds_and_nonfinite_guards(hot)
	print("world_bridge_hot_native_test: %d checked, %d failures" % [checked, fails])
	quit(1 if fails > 0 else 0)


func _test_shadow_hull_and_runs(hot: RefCounted) -> void:
	var hull := Geometry2D.convex_hull(PackedVector2Array([
		Vector2(-10.0, 0.0), Vector2(70.0, 10.0), Vector2(40.0, 75.0), Vector2(-20.0, 45.0)
	]))
	var r0: Vector2 = hot.hull_row(hull, 0.0, 32.0)
	var r1: Vector2 = WorldMirror.hull_row(hull, 0.0, 32.0)
	_check(is_equal_approx(r0.x, r1.x) and is_equal_approx(r0.y, r1.y), "hull_row matches WorldMirror.hull_row")
	_check(bool(hot.rect_meets_hull(Rect2(0.0, 0.0, 32.0, 32.0), hull)), "rect_meets_hull inside returns true")
	_check(not bool(hot.rect_meets_hull(Rect2(200.0, 200.0, 32.0, 32.0), hull)), "rect_meets_hull outside returns false")

	var row_ys := PackedInt32Array([-2, 0, 1, 2, 3])
	var runs: PackedInt32Array = hot.hull_chunk_runs(hull, row_ys, 32)
	_check(runs.size() == row_ys.size() * 2, "hull_chunk_runs emits 2 ints per row")
	_check(runs[0] > runs[1] and runs[2] <= runs[3] and runs[8] > runs[9],
		"hull_chunk_runs marks empty rows (-2, 3) as x0 > x1 and covered rows as x0 <= x1")

	var shifted_hull := Geometry2D.convex_hull(PackedVector2Array([
		Vector2(20.0, 0.0), Vector2(100.0, 10.0), Vector2(80.0, 75.0), Vector2(10.0, 45.0)
	]))
	var diff_res: Array = hot.shadow_run_diffs(shifted_hull, row_ys, runs, 32)
	var new_runs: PackedInt32Array = diff_res[0]
	var spans: PackedInt32Array = diff_res[1]
	_check(new_runs.size() == runs.size() and spans.size() > 0 and spans.size() % 3 == 0,
		"shadow_run_diffs emits updated runs and [ry, x0, x1] diff spans")

	var expanded: PackedVector2Array = hot.expand_shadow_points(PackedVector2Array([Vector2(1.0, 2.0)]), 3.0, Vector2(4.0, 0.0))
	_check(expanded.size() == 8, "expand_shadow_points expands by 8 points when up_sun is active")


func _test_subscription_and_ranking(hot: RefCounted) -> void:
	for s in 8:
		var sv: Vector2i = WorldMirror.sector_vector(s)
		var nv: Vector2i = hot.sector_vector(s, 8)
		_check(sv == nv, "sector_vector(%d) parity" % s)
	_check(int(hot.distance_along(Vector2i(-3, 1), Vector2i(256, 0), 3)) == WorldMirror.distance_along(Vector2i(-3, 1), Vector2i(256, 0)),
		"distance_along parity behind view")

	var c := Vector2i(10, -4)
	var list := [Vector2i(9, -5), Vector2i(10, -5), Vector2i(11, -5), Vector2i(10, -4)]
	var rows: Array = hot.square_rows(c, 2, list)
	_check(rows.size() == 2 and (rows[0] as Array) == [-5, 9, 3] and (rows[1] as Array) == [-4, 10, 1],
		"square_rows packs consecutive runs cleanly")

	# sub_ring_diff_and_shift + sub_pick_from_order
	var grid: Array[PackedByteArray] = []
	for dy in 5:
		var b := PackedByteArray()
		b.resize(5)
		grid.append(b)
	grid[2][2] = 1
	grid[0][0] = 1 # will be dropped when shifting +1 in x
	var sr: Array = hot.square_rows_from_rows(c, 2, grid)
	_check(sr.size() == 2 and (sr[0] as Array) == [-6, 8, 1] and (sr[1] as Array) == [-4, 10, 1],
		"square_rows_from_rows matches byte grid")
	var sh: Dictionary = hot.sub_ring_diff_and_shift(c, c + Vector2i(1, 0), 2, grid)
	var dropped: PackedInt32Array = sh["dropped"]
	var next_rows: Array = sh["rows"]
	_check(dropped.size() == 2 and dropped[0] == 8 and dropped[1] == -6,
		"sub_ring_diff_and_shift drops shifted-out cell (8, -6)")
	_check((next_rows[2] as PackedByteArray)[1] == 1 and (next_rows[2] as PackedByteArray)[2] == 0,
		"sub_ring_diff_and_shift shifts remaining cell left by 1")

	var ord: PackedInt32Array = hot.prio_order_packed(2, 0, Vector2i(1, 0), 8, 3)
	_check(ord.size() == 25 * 2, "prio_order_packed returns full square offsets")
	var pick: Dictionary = hot.sub_pick_from_order(ord, next_rows, c + Vector2i(1, 0), 2, 0, 25, 4)
	var picked: PackedInt32Array = pick["picked"]
	_check(picked.size() == 8 and int(pick["cursor"]) >= 4, "sub_pick_from_order picks 4 unsubscribed cells")

	# rank_order_chunks: live first, then hidden last
	var cs := [Vector2i(1, 0), Vector2i(2, 0), Vector2i(8, 0)]
	var live_a := {Vector2i(8, 0): true}
	var hidden := {Vector2i(1, 0): true}
	var ranked: Array = hot.rank_order_chunks(cs, Vector2i.ZERO, Vector2i(256, 0), live_a, {}, hidden, true, 3)
	_check(ranked == [Vector2i(8, 0), Vector2i(2, 0), Vector2i(1, 0)],
		"rank_order_chunks orders live first and hidden last: %s" % [ranked])


func _test_lod_and_hydration(hot: RefCounted) -> void:
	_check(is_equal_approx(float(hot.lod_motion_speed(Vector3(0, 42, 0), Vector3(0, 40, 0), 0.01, 0.01, 0.5, 32.0)), 4.0),
		"lod_motion_speed computes 3D climb speed")
	_check(hot.lod_ring_offset(2, 0) == Vector2i(-2, -2) and hot.lod_ring_offsets(2, 0, 16).size() == 32,
		"lod_ring_offset / lod_ring_offsets emit full ring")

	var buf := PackedFloat64Array([
		2.0, -1.0, 0.0, 0.0, 0.0, 0.01, 0.0, 1.0, 0.0,
		10.0, -1.0, 0.0, 0.0, 0.0, 0.01, 0.0, 1.0, 0.0,
	])
	var due: PackedInt32Array = hot.lod_due_bands(buf, Vector3(10.0, 0.0, 0.0), 0.01, false, 1, 1000, 10.0, 5, 32, 250, 0.03)
	_check(due.size() == 1 and due[0] == 0, "lod_due_bands respects reach and movement threshold")

	var xi := PackedInt32Array([2, 63, 64, 129])
	var cursors: PackedInt32Array = hot.compute_xi_cursors(xi, 4, 192, 64)
	_check(cursors == PackedInt32Array([0, 2, 3]), "compute_xi_cursors tracks slice offsets: %s" % [cursors])

	var p0: PackedInt32Array = hot.hydrate_step_plan(1, 3, 1, 0, 0, 150, 64, true)
	_check(p0 == PackedInt32Array([2, 0, 64, 64, 1, 0]), "hydrate_step_plan slices ents_slice mid-message")
	var p_last: PackedInt32Array = hot.hydrate_step_plan(1, 2, 0, 0, 128, 150, 64, true)
	_check(p_last == PackedInt32Array([2, 128, 150, 0, 2, 1]), "hydrate_step_plan finishes last slice")

	var w: Node = WorldMirror.new()
	w.set_process(false)
	root.add_child(w)
	var ChunkViewScript: Script = load("res://scripts/world/chunk_view.gd")
	for cc: Vector2i in [Vector2i(0, 0), Vector2i(5, 0)]:
		var cv: Node = ChunkViewScript.new()
		cv.coord = cc
		cv.loaded = true
		w.chunks[cc] = cv
		w.add_child(cv)
	w.protos.add_entities([[1, "wooden-chest", "container", -0.5, -0.5, 0.5, 0.5, 100, 100, 100, 1, 1]])
	w._add([10, 1, 5 * 32 * 256 + 128, 128, 0])
	w._add([20, 1, 128, 128, 0])
	var part: Array = hot.prioritize_states([[10, 1, 20, 1]], 0, 0, Vector2i.ZERO, w.entities, 2)
	_check(part.size() == 2 and (part[0] as Array) == [20, 1] and (part[1] as Array) == [10, 1],
		"prioritize_states splits near vs outer preserving order")
	w.free()


func _test_bridge_reorder_nack_coalesce(hot: RefCounted) -> void:
	var reorder := {}
	var pend := {}
	var exp := {}
	var gap_ok := {}

	# Out-of-order r=5 arrives when expected_r=3 -> NACK [3, 4], held in reorder
	var r1: Variant = hot.reorder_step({"t": "inv", "r": 5}, "inv", 12, 100, 1000, 3, true, true, true, 0,
		true, true, 64, 4096, reorder, 0, 0, pend, exp, gap_ok)
	_check(r1 is Array and ((r1 as Array)[2] as Array) == [3, 4] and reorder.has(5) and pend.has(3) and pend.has(4),
		"reorder_step holds future packet and packs NACK [3, 4]")

	# Duplicate r=5 -> scalar 2 (dropped)
	var r_dup: Variant = hot.reorder_step({"t": "inv", "r": 5}, "inv", 12, 101, 1005, 3, true, true, true, 0,
		true, true, 64, 4096, reorder, 5, 1000, pend, exp, gap_ok)
	_check(r_dup is int and int(r_dup) == 2, "reorder_step drops duplicate held packet")

	# Fill 3 (5 still held behind 4 -> emits [3], hit=1) and 4 (flushes 4 + 5)
	var r3: Variant = hot.reorder_step({"t": "inv", "r": 3}, "inv", 12, 102, 1010, 3, true, true, true, 0,
		true, true, 64, 4096, reorder, 5, 1000, pend, exp, gap_ok)
	_check(r3 is Array and ((r3 as Array)[1] as Array).size() == 1 and int((r3 as Array)[5]) == 1 and not pend.has(3),
		"reorder_step r=3 hits NACK and emits r=3 while r=5 stays held behind r=4")
	var r4: Variant = hot.reorder_step({"t": "inv", "r": 4}, "inv", 12, 103, 1011, 4, true, true, true, 0,
		true, true, 64, 4096, reorder, 5, 1000, pend, exp, gap_ok)
	_check(r4 is Array and ((r4 as Array)[1] as Array).size() == 2 and reorder.is_empty(),
		"reorder_step r=4 flushes contiguous held packet 5 in order")

	# check_reliable_seq_step & check_nack_timeouts_step
	pend[9] = 100
	var tout: Array = hot.check_nack_timeouts_step(500, 1000, 4096, 250, 2500, reorder, 0, pend, exp)
	_check(int(tout[1]) == 1 and not pend.has(9) and exp.has(9), "check_nack_timeouts_step expires pending NACK")
	var seq_late: Variant = hot.check_reliable_seq_step({"t": "inv", "r": 9}, "inv", 600, 12,
		true, true, true, 0, true, true, 64, 2500, pend, exp, gap_ok)
	_check(seq_late is Array and not bool((seq_late as Array)[0]) and int((seq_late as Array)[8]) == 1,
		"check_reliable_seq_step drops late expired NACK without resync")

	# coalesce_compact_fast
	var q: Array = [
		{"t": "sky", "d": 1},
		{"t": "mv", "k": 10, "part": 1, "parts": 2},
		{"t": "mv", "k": 10, "part": 2, "parts": 2},
		{"t": "sky", "d": 2},
		{"t": "mv", "k": 11, "part": 1, "parts": 2}, # incomplete newer
		{"t": "mv", "k": 11, "part": 2, "parts": 2}, # now complete!
		{"t": "inv", "r": 20},
	]
	var comp: Array = hot.coalesce_compact_fast(q, true, true)
	var kept: Array = comp[0]
	_check(int(comp[1]) == 3 and kept.size() == 4, "coalesce_compact_fast drops superseded sky and mv k=10: %d" % int(comp[1]))

	# drop_stale_range
	var wq: Array = [{"t": "a"}, {"t": "b"}, {"t": "c"}]
	_check(int(hot.drop_stale_range(wq, 0, 2)) == 2 and wq[0] == null and wq[1] == null and wq[2] != null,
		"drop_stale_range clears stale entries in place")


func _test_main_routing_and_math(hot: RefCounted) -> void:
	var batch := [
		{"t": "me"},
		{"t": "mv"},
		{"t": "mnd", "g": 1, "gi": 0},
		{"t": "lod", "si": 2, "pol": 0.5},
		{"t": "add", "e": [1, 2, 256, 512, 0]},
		{"t": "del", "u": 9, "p": 3, "x": 100, "y": 200},
	]
	var codes: PackedInt64Array = hot.classify_main_batch(batch, 2)
	_check(codes.size() == batch.size(), "classify_main_batch classifies whole batch")
	_check((codes[0] & MainScript.MAIN_ROUTE_MASK) == 1 and (codes[0] & MainScript.MAIN_FLAG_FX) == 0,
		"classify_main_message routes 'me' without FX flag")
	_check((codes[1] & MainScript.MAIN_ROUTE_MASK) == 2 and (codes[1] & MainScript.MAIN_FLAG_FX) != 0,
		"classify_main_message routes 'mv' with FX flag")
	_check((codes[2] & MainScript.MAIN_FLAG_MND_BELT) != 0 and (codes[2] & MainScript.MAIN_FLAG_FX) != 0,
		"classify_main_message detects mnd belt change")
	_check((codes[3] & (MainScript.MAIN_FLAG_IS_LOD_EXACT | MainScript.MAIN_FLAG_HAS_POL | MainScript.MAIN_FLAG_SI_MATCH)) != 0,
		"classify_main_message matches lod pol & surface_index")

	var bc_del: PackedInt32Array = hot.extract_belt_change(batch[5], true)
	var bc_add: PackedInt32Array = hot.extract_belt_change(batch[4], false)
	var bc_gh: PackedInt32Array = hot.extract_belt_change({"t": "add", "e": [1, 2, 0, 0, 0, {"gh": 1}]}, false)
	_check(bc_del == PackedInt32Array([1, 9, 3, 100, 200]), "extract_belt_change parses del")
	_check(bc_add == PackedInt32Array([2, 2, 256, 512]), "extract_belt_change parses non-ghost add")
	_check(bc_gh == PackedInt32Array([0]), "extract_belt_change skips ghost add")

	var ups_res: Array = hot.ups_window_step(2.0, 120.0, PackedFloat64Array([0.5]), PackedFloat64Array([30.0]))
	_check(is_equal_approx(float(ups_res[0]), 60.0), "ups_window_step clamps UPS at 60")
	var sky_res: Vector3 = hot.sky_step(0.1, 0.2, 0.2, 0.4, 0.25, false, 0.0, 0.0)
	_check(sky_res.x > 0.1 and sky_res.y > 0.2 and sky_res.z > 0.0, "sky_step advances daytime, darkness, night")
	var pose: Array = hot.planet_pose_calc(0.0)
	_check(is_equal_approx(float(pose[0]), 0.9) and is_equal_approx(float(pose[2]), 1.0), "planet_pose_calc at u=0 matches planet radius")
	_check(int(hot.compute_view_half_radius(Rect2(0, 0, 50, 40))) == 29, "compute_view_half_radius clamps & computes")
	var vtan: Vector2 = hot.compute_ortho_view_tan(60.0, Vector2(1920.0, 1080.0), false)
	_check(vtan.x > vtan.y and is_finite(vtan.x), "compute_ortho_view_tan scales aspect")


func _test_bounds_and_nonfinite_guards(hot: RefCounted) -> void:
	_check(hot.hull_row(PackedVector2Array(), NAN, INF).x == INF, "hull_row rejects NaN/empty")
	_check(not bool(hot.rect_meets_hull(Rect2(NAN, 0, 10, 10), PackedVector2Array([Vector2.ZERO, Vector2.RIGHT, Vector2.ONE, Vector2.ZERO]))),
		"rect_meets_hull rejects NaN")
	_check((hot.square_rows(Vector2i.ZERO, 99999, []) as Array).is_empty(), "square_rows rejects oversized radius")
	_check((hot.square_rows(Vector2i.ZERO, -3, []) as Array).is_empty(), "square_rows rejects negative radius")
	_check(hot.prio_order_packed(-1, 0, Vector2i.ZERO, 8, 3).is_empty(), "prio_order_packed rejects negative radius")
	_check(is_equal_approx(float(hot.lod_motion_speed(Vector3(NAN, 0, 0), Vector3.ZERO, 1.0, 1.0, 0.016, 32.0)), 0.0),
		"lod_motion_speed guards NaN")
	_check(hot.compute_xi_cursors(PackedInt32Array([0]), 1, 100, 0).is_empty(), "compute_xi_cursors rejects 0 slice_size")
	_check((hot.planet_pose_calc(NAN)[0] as float) == 0.0, "planet_pose_calc guards NaN")
	_check(int(hot.compute_view_half_radius(Rect2(0, 0, INF, 10))) == 0, "compute_view_half_radius guards INF")
