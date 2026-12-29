extends SceneTree
## Parity and benchmark tests for WorldStoreNative:
## - Prototype mirror (protos.gd -> WorldStoreNative)
## - Spatial & chunk entity store, 2D pick_point, 3D Amanatides-Woo pick_ray (aim_pick.gd), StandHeight, rail_height
## - Neighbour-join solver compute_joins (belt_ends, pipe_mask/pw, wall_mask/wg, cargo_mask)
## - Subscription ring diff (sub_ring_diff, sub_shift_rows, sub_prio_order, sub_square_rows) and lod_band_sweep
##
##   godot --headless --audio-driver Dummy --path client -s res://tests/world_store_native_test.gd

const NativeLibrary := preload("res://scripts/native_library.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")

var WorldMirror: Script
var ChunkView: Script
var AimPick: Script
var StandHeight: Script

var passes := 0
var fails := 0


func check(cond: bool, msg: String) -> void:
	if cond:
		passes += 1
	else:
		fails += 1
		print("FAIL: %s" % msg)


func _initialize() -> void:
	_run.call_deferred()


func _make_world() -> Node:
	var w: Node = WorldMirror.new()
	w.set_process(false)
	root.add_child(w)
	return w


func _add_chunk(w: Node, c: Vector2i) -> Node:
	var cv: Node = ChunkView.new()
	cv.coord = c
	w.chunks[c] = cv
	w.add_child(cv)
	return cv


func _ref_ray_pick(w: Node, from: Vector3, dir: Vector3, limit: float) -> Array:
	dir = dir.normalized()
	var best: Array = []
	var best_t := limit
	var best_area := INF
	for r: Variant in w.entities.values():
		if r.extra.has("hid"):
			continue
		var proto: ProtoDB.EntityProto = w.protos.entity(r.proto_id)
		if proto == null or ModelLibrary.hidden(proto.name):
			continue
		var shape := proto
		if proto.type == "entity-ghost" and r.extra.has("gh"):
			var inner: ProtoDB.EntityProto = w.protos.entity(int(r.extra["gh"]))
			if inner != null:
				shape = inner
		var rect: Rect2 = WorldMirror.selection_rect(shape, r.pos, r.dir)
		if rect.size.x < 0.01 or rect.size.y < 0.01:
			continue
		var top := float(AimPick.height_of(w, r))
		if top <= 0.0:
			continue
		var area: float = rect.get_area()
		if proto.type == "resource":
			area += 1000.0
		elif proto.type == "tile-ghost":
			area += 2000.0
		elif WorldMirror.GROUND_PICK_TYPES.has(proto.type) or ModelLibrary.RAIL_TYPES.has(proto.type):
			area += 500.0
		var hit: Array = AimPick.ray_box(from, dir, Vector3(rect.position.x, 0.0, rect.position.y),
			Vector3(rect.end.x, top, rect.end.y))
		if hit.is_empty():
			continue
		var t: float = hit[0]
		var better: bool = t <= limit if best.is_empty() else (t < best_t - AimPick.TIE or (t <= best_t + AimPick.TIE and area < best_area))
		if better:
			best_t = t
			best_area = area
			best = [r, t, from + dir * t, hit[1], rect]
	return best


func _test_protos_and_store_basics() -> void:
	var store: Object = ClassDB.instantiate(&"WorldStoreNative")
	store.clear_protos()
	store.set_entity_protos([
		[1, "transport-belt", "transport-belt", -0.5, -0.5, 0.5, 0.5, 200, 180, 0, 1, 1],
		[2, "assembling-machine-1", "assembling-machine", -1.5, -1.5, 1.5, 1.5, 100, 120, 160, 3, 3],
		[3, "proxy-container", "proxy-container", -0.5, -0.5, 0.5, 0.5, 80, 80, 80, 1, 1],
		[4, "small-remnants", "corpse", -0.5, -0.5, 0.5, 0.5, 90, 90, 90, 1, 1],
	])
	check(int(store.proto_count()) == 4, "proto_count mirrors 4 prototypes")
	check(is_equal_approx(float(store.get_pick_reach()), 3.5), "pick_reach reflects max box extent + PICK_CELL (%.2f)" % float(store.get_pick_reach()))

	store.upsert_entity(10, 1, 128, 128, 4)
	store.upsert_entity(20, 3, 384, 128, 0) # hidden proto
	store.upsert_entity(30, 4, 640, 128, 0) # remnant
	check(int(store.entity_count()) == 3 and int(store.chunk_count()) == 1, "upsert_entity populates chunk bucket")
	check(is_equal_approx(float(store.entity_height(20)), 0.0), "hidden prototype has height 0")
	check(is_equal_approx(float(store.entity_height(30)), AimPick.REMNANT), "remnant prototype has REMNANT height")
	check(store.remove_entity(20) and int(store.entity_count()) == 2, "remove_entity removes entity")
	store.unload_chunk(0, 0, false)
	check(int(store.entity_count()) == 0 and int(store.chunk_count()) == 0, "unload_chunk clears chunk entities")
	# The nearest of some prototypes to a place (a fire's tree), over chunks' edges and below zero too.
	store.upsert_entity(40, 2, 8180, 100, 0)
	store.upsert_entity(41, 2, 8300, 100, 0)
	store.upsert_entity(42, 1, 8195, 100, 0)
	store.upsert_entity(43, 2, -8190, -10, 0)
	check(store.nearest_things(PackedInt32Array([8200, 100, 8290, 90, -8200, -10, 0, 0]), PackedInt32Array([2]), 192)
		== PackedInt32Array([2, 8180, 100, 2, 8300, 100, 2, -8190, -10, 0, 0, 0]), "nearest_things: each place its nearest, 0 where there is none")
	check(store.nearest_things(PackedInt32Array([8200, 100]), PackedInt32Array([2]), 20) == PackedInt32Array([0, 0, 0]), "nearest_things: less than its reach away")
	store.set_entity_hidden(40, true)
	check(store.nearest_things(PackedInt32Array([8200, 100]), PackedInt32Array([1, 2]), 192) == PackedInt32Array([1, 8195, 100])
		and store.nearest_things(PackedInt32Array([8200, 100]), PackedInt32Array([2]), 192) == PackedInt32Array([2, 8300, 100]), "nearest_things: hidden ones left out")
	for id: int in [40, 41, 42, 43]:
		store.remove_entity(id)
	# Beyond 65536 tiles float32 rounds a place 1/256 short of a chunk's edge onto the edge: the entity must still
	# be filed and unfiled under one chunk, or its freed place stays listed and takes the next entity with it.
	var edge_x := 2049 * 32 * 256 - 1
	store.upsert_entity(50, 1, edge_x, 128, 0)
	store.remove_entity(50)
	store.upsert_entity(51, 1, 128, 128, 0)
	store.unload_chunk(2048, 0, false)
	check(int(store.entity_count()) == 1, "removing an entity at a far chunk edge leaves no listing behind")
	store.remove_entity(51)
	store.clear_protos()
	check(int(store.proto_count()) == 0, "clear_protos empties table")


func _test_pick_point_and_ray_parity() -> void:
	var w := _make_world()
	w.protos.add_entities([
		[1, "transport-belt", "transport-belt", -0.45, -0.45, 0.45, 0.45, 200, 180, 0, 1, 1],
		[2, "assembling-machine-1", "assembling-machine", -1.45, -1.45, 1.45, 1.45, 100, 120, 160, 3, 3],
		[3, "iron-ore", "resource", -0.5, -0.5, 0.5, 0.5, 90, 110, 160, 1, 1],
		[4, "wooden-chest", "container", -0.4, -0.4, 0.4, 0.4, 160, 120, 60, 1, 1],
		[5, "entity-ghost", "entity-ghost", -0.1, -0.1, 0.1, 0.1, 150, 190, 255, 1, 1],
		[6, "straight-rail", "straight-rail", -0.95, -0.95, 0.95, 0.95, 120, 120, 120, 2, 2],
		[7, "small-remnants", "corpse", -0.5, -0.5, 0.5, 0.5, 90, 90, 90, 1, 1],
	])
	for cy in range(-1, 2):
		for cx in range(-1, 2):
			_add_chunk(w, Vector2i(cx, cy))

	var rng := RandomNumberGenerator.new()
	rng.seed = 42
	var unit := 100
	for gy in range(-12, 48, 3):
		for gx in range(-12, 48, 3):
			var pid := int([1, 2, 4, 6][rng.randi_range(0, 3)])
			var d := rng.randi_range(0, 3) * 4
			w._add([unit, pid, gx * 256 + 128, gy * 256 + 128, d])
			unit += 1
			# Unitless ore underneath
			w._add([0, 3, gx * 256 + 128, gy * 256 + 128, 0])
	# Ghost of assembling machine + hidden chest + remnant
	w._add([9001, 5, 5 * 256 + 128, 5 * 256 + 128, 0, {"gh": 2}])
	w._add([9002, 4, 9 * 256 + 128, 5 * 256 + 128, 0, {"hid": 1}])
	w._add([0, 7, 13 * 256 + 128, 5 * 256 + 128, 0])

	# 2D pick_point parity vs brute-force
	var brute_2d := func(pt: Vector2) -> Variant:
		var best: Variant = null
		var best_area := INF
		for r: Variant in w.entities.values():
			if r.extra.has("hid"):
				continue
			var p: ProtoDB.EntityProto = w.protos.entity(r.proto_id)
			var shape := p
			if p.type == "entity-ghost" and r.extra.has("gh"):
				shape = w.protos.entity(int(r.extra["gh"]))
			var rect: Rect2 = WorldMirror.selection_rect(shape, r.pos, r.dir)
			var a: float = rect.get_area()
			if p.type == "resource":
				a += 1000.0
			elif p.type == "tile-ghost":
				a += 2000.0
			elif WorldMirror.GROUND_PICK_TYPES.has(p.type) or ModelLibrary.RAIL_TYPES.has(p.type):
				a += 500.0
			if rect.has_point(pt) and a < best_area:
				best_area = a
				best = r
		return best

	var ok_2d := true
	for _i in 400:
		var pt := Vector2(rng.randf_range(-14.0, 48.0), rng.randf_range(-14.0, 48.0))
		if w.pick(pt) != brute_2d.call(pt):
			ok_2d = false
			break
	check(ok_2d, "2D pick_point matches brute-force selection boxes across 400 points (including static ore, ghost, hidden)")
	check(w.pick(Vector2(9.5, 5.5)) == null, "pick_point skips hid entity")
	check(w.pick(Vector2(5.5, 5.5)) != null and w.pick(Vector2(5.5, 5.5)).unit == 9001, "pick_point picks ghost by inner box")

	# 3D pick_ray parity vs brute-force slab test
	var ok_3d := true
	for _i in 150:
		var from := Vector3(rng.randf_range(-10.0, 44.0), rng.randf_range(0.5, 8.0), rng.randf_range(-10.0, 44.0))
		var target := Vector3(rng.randf_range(-10.0, 44.0), rng.randf_range(0.0, 2.0), rng.randf_range(-10.0, 44.0))
		var dir := (target - from).normalized()
		var got: Array = AimPick.pick(w, from, dir, 40.0)
		var ref := _ref_ray_pick(w, from, dir, 40.0)
		if got.is_empty() != ref.is_empty():
			ok_3d = false
			break
		if not got.is_empty():
			if got[0] != ref[0] or absf(float(got[1]) - float(ref[1])) > 1e-4:
				ok_3d = false
				break
	check(ok_3d, "3D pick_ray (Amanatides-Woo DDA) matches brute-force 3D ray-vs-AABB across 150 angled rays")

	# StandHeight parity
	w._add([9010, 1, 20 * 256 + 128, 20 * 256 + 128, 4])
	check(is_equal_approx(StandHeight.at(w, Vector2(20.5, 20.5), StandHeight.BELTS), 0.15),
		"StandHeight.at uses WorldStoreNative BELTS height (%.2f)" % StandHeight.at(w, Vector2(20.5, 20.5), StandHeight.BELTS))
	check(is_equal_approx(StandHeight.at(w, Vector2(20.5, 20.5), StandHeight.WALK_ON), 0.15),
		"StandHeight.at uses WorldStoreNative WALK_ON height")

	# Rail height parity
	w._add([9020, 6, 25 * 256 + 128, 25 * 256 + 128, 0])
	check(is_equal_approx(w.rail_height(Vector2(25.5, 25.5), 3.0), 0.0), "rail_height returns 0.0 on ground rail")

	w.queue_free()


func _test_compute_joins_parity() -> void:
	var store: Object = ClassDB.instantiate(&"WorldStoreNative")
	store.set_belt_ends_enabled(true)
	store.set_entity_protos([
		[1, "transport-belt", "transport-belt", -0.5, -0.5, 0.5, 0.5, 200, 180, 0, 1, 1],
		[2, "splitter", "splitter", -0.9, -0.4, 0.9, 0.4, 200, 180, 0, 2, 1],
		[3, "underground-belt", "underground-belt", -0.4, -0.4, 0.4, 0.4, 200, 180, 0, 1, 1],
		[4, "pipe", "pipe", -0.5, -0.5, 0.5, 0.5, 100, 140, 200, 1, 1],
		[5, "pipe-to-ground", "pipe-to-ground", -0.5, -0.5, 0.5, 0.5, 100, 140, 200, 1, 1],
		[6, "heat-pipe", "heat-pipe", -0.5, -0.5, 0.5, 0.5, 200, 80, 40, 1, 1],
		[7, "stone-wall", "wall", -0.5, -0.5, 0.5, 0.5, 180, 180, 180, 1, 1],
		[8, "gate", "gate", -0.5, -0.5, 0.5, 0.5, 160, 160, 160, 1, 1],
		[9, "cargo-bay", "cargo-bay", -2.0, -2.0, 2.0, 2.0, 130, 130, 150, 4, 4],
		[10, "cargo-landing-pad", "cargo-landing-pad", -4.0, -4.0, 4.0, 4.0, 120, 120, 140, 8, 8],
	])
	# Belts: 101 -> 102 (east), plus 103 curve right fed from west?
	store.upsert_entity(101, 1, 5 * 256 + 128, 5 * 256 + 128, 4, 0, 0)
	store.upsert_entity(102, 1, 6 * 256 + 128, 5 * 256 + 128, 4, 0, 0)
	# Pipes: plain pipes at (0,0) and (1,0), plus heat pipe at (0,1) (must not join fluid pipe!)
	store.upsert_entity(201, 4, 0 * 256 + 128, 0 * 256 + 128, 0)
	store.upsert_entity(202, 4, 1 * 256 + 128, 0 * 256 + 128, 0)
	store.upsert_entity(203, 6, 0 * 256 + 128, 1 * 256 + 128, 0)
	# Walls 2x2 block at (10,10)-(11,11) + orthogonal gate at (12,10) dir 4
	store.upsert_entity(301, 7, 10 * 256 + 128, 10 * 256 + 128, 0)
	store.upsert_entity(302, 7, 11 * 256 + 128, 10 * 256 + 128, 0)
	store.upsert_entity(303, 7, 10 * 256 + 128, 11 * 256 + 128, 0)
	store.upsert_entity(304, 7, 11 * 256 + 128, 11 * 256 + 128, 0)
	store.upsert_entity(305, 8, 12 * 256 + 128, 10 * 256 + 128, 4)
	# Cargo landing pad + bay
	store.upsert_entity(401, 10, 20 * 256, 20 * 256, 0)
	store.upsert_entity(402, 9, 26 * 256, 20 * 256, 0)

	var deltas: Array = store.compute_joins([Vector2i(0, 0)])
	var by_id := {}
	for row: Array in deltas:
		by_id[int(row[0])] = row
	check(int(by_id[101][1]) == 1 and int(by_id[102][1]) == 2,
		"compute_joins belt_ends: 101=%s, 102=%s" % [str(by_id.get(101)), str(by_id.get(102))])
	check(int(by_id[201][2]) == 2 and int(by_id[202][2]) == 8 and int(by_id[203][2]) == 0,
		"compute_joins pipe_mask isolates fluid vs heat pipes")
	check(int(by_id[301][3]) == (2 | 4 | 16) and int(by_id[302][3]) == (2 | 4 | 8),
		"compute_joins wall_mask computes 2x2 corner fill (16) and gate join")
	check(int(by_id[402][4]) > 0, "compute_joins computes cargo_mask for cargo bay next to pad")


func _test_sub_and_lod_helpers() -> void:
	var store: Object = ClassDB.instantiate(&"WorldStoreNative")
	# sub_ring_diff
	var diff: Dictionary = store.sub_ring_diff(Vector2i(0, 0), 3, Vector2i(1, 0), 3)
	var entered: PackedInt32Array = diff["entered"]
	var left: PackedInt32Array = diff["left"]
	check(entered.size() == 7 * 2 and left.size() == 7 * 2,
		"sub_ring_diff shifts 7x7 square by (1,0) yielding 7 entered and 7 left (%d, %d)" % [entered.size() / 2, left.size() / 2])

	# sub_prio_order parity vs WorldMirror.prio_order_lead
	var p_nat: PackedInt32Array = store.sub_prio_order(6, 2, Vector2i(2, 1))
	var p_gd: Array = WorldMirror.prio_order_lead(6, 2, Vector2i(2, 1))
	var prio_ok := p_nat.size() / 2 == p_gd.size()
	if prio_ok:
		for i in p_gd.size():
			var off: Vector2i = p_gd[i]
			if p_nat[i * 2] != off.x or p_nat[i * 2 + 1] != off.y:
				prio_ok = false
				break
	check(prio_ok, "sub_prio_order matches WorldMirror.prio_order_lead exactly")

	# sub_prio_order walk_mode cache isolation & rollback parity (radius=6, sector=0, lead=(3,0))
	var p_on_1: PackedInt32Array = store.sub_prio_order(6, 0, Vector2i(3, 0), true)
	var p_off: PackedInt32Array = store.sub_prio_order(6, 0, Vector2i(3, 0), false)
	var p_on_2: PackedInt32Array = store.sub_prio_order(6, 0, Vector2i(3, 0), true)
	var p_gd_off: Array = WorldMirror.prio_order_lead(6, 0, Vector2i(3, 0), false)
	var off_ok := p_off.size() / 2 == p_gd_off.size()
	if off_ok:
		for i in p_gd_off.size():
			var off2: Vector2i = p_gd_off[i]
			if p_off[i * 2] != off2.x or p_off[i * 2 + 1] != off2.y:
				off_ok = false
				break
	check(off_ok and p_on_1 == p_on_2 and p_off != p_on_1,
		"sub_prio_order isolates walk_mode cache keys and matches WorldMirror.prio_order_lead(walk_mode=false)")

	# lod_band_sweep parity vs WorldMirror._lod_ring_offset
	var sweep: Dictionary = store.lod_band_sweep(Vector2i(10, -5), 2, 4, -1, 0, 1000)
	var coords: PackedInt32Array = sweep["coords"]
	var expected_n := 8 * 2 + 8 * 3
	var sweep_ok := coords.size() / 2 == expected_n and int(sweep["ring"]) == -1
	if sweep_ok:
		var idx := 0
		for r in [2, 3]:
			for pos in 8 * r:
				var off: Vector2i = WorldMirror._lod_ring_offset(r, pos)
				if coords[idx * 2] != 10 + off.x or coords[idx * 2 + 1] != -5 + off.y:
					sweep_ok = false
					break
				idx += 1
	check(sweep_ok, "lod_band_sweep emits exact ring perimeter offsets across rings [2, 4)")


func _run_benchmarks() -> void:
	var store: Object = ClassDB.instantiate(&"WorldStoreNative")
	store.set_belt_ends_enabled(true)
	store.set_entity_protos([
		[1, "transport-belt", "transport-belt", -0.5, -0.5, 0.5, 0.5, 200, 180, 0, 1, 1],
		[2, "pipe", "pipe", -0.5, -0.5, 0.5, 0.5, 100, 140, 200, 1, 1],
		[3, "stone-wall", "wall", -0.5, -0.5, 0.5, 0.5, 180, 180, 180, 1, 1],
		[4, "assembling-machine-1", "assembling-machine", -1.5, -1.5, 1.5, 1.5, 100, 120, 160, 3, 3],
	])
	# Populate 4,000 entities across 4x4 chunks (dense base)
	var uid := 1
	var dirty_chunks: Array = []
	for cy in 4:
		for cx in 4:
			dirty_chunks.append(Vector2i(cx, cy))
			for y in 16:
				for x in 16:
					var wx := cx * 32 + x * 2
					var wy := cy * 32 + y * 2
					var pid := (uid % 4) + 1
					store.upsert_entity(uid, pid, wx * 256 + 128, wy * 256 + 128, (uid % 4) * 4)
					uid += 1

	var t0 := Time.get_ticks_usec()
	for i in 1000:
		store.pick_point(float((i * 13) % 120) + 0.5, float((i * 29) % 120) + 0.5)
	var pick_pt_us := Time.get_ticks_usec() - t0

	t0 = Time.get_ticks_usec()
	for i in 200:
		var fx := float((i * 7) % 100)
		var fz := float((i * 11) % 100)
		store.pick_ray(Vector3(fx, 4.0, fz), Vector3(0.6, -0.5, 0.6), 30.0)
	var pick_ray_us := Time.get_ticks_usec() - t0

	t0 = Time.get_ticks_usec()
	var deltas: PackedInt64Array = store.compute_joins_packed(dirty_chunks)
	var joins_us := Time.get_ticks_usec() - t0

	t0 = Time.get_ticks_usec()
	for i in 200:
		store.sub_ring_diff(Vector2i(i, 0), 30, Vector2i(i + 1, 0), 30)
		store.lod_band_sweep(Vector2i(i, 0), 2, 12, -1, 0, 2000)
	var sweep_us := Time.get_ticks_usec() - t0

	print("BENCH pick_point (1000 calls): %.2f ms (%.2f us/call)" % [pick_pt_us / 1000.0, pick_pt_us / 1000.0])
	print("BENCH pick_ray (200 rays): %.2f ms (%.2f us/ray)" % [pick_ray_us / 1000.0, pick_ray_us / 200.0])
	print("BENCH compute_joins_packed (16 chunks / 4096 ents, %d deltas): %.2f ms" % [deltas.size() / 8, joins_us / 1000.0])
	print("BENCH sub_ring_diff + lod_band_sweep (200 frames): %.2f ms (%.2f us/frame)" % [sweep_us / 1000.0, sweep_us / 200.0])


func _run() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_exists(&"WorldStoreNative"):
		print("FAIL: WorldStoreNative missing from belt_sim native library")
		quit(1)
		return
	WorldMirror = load("res://scripts/world/world.gd")
	ChunkView = load("res://scripts/world/chunk_view.gd")
	AimPick = load("res://scripts/world/aim_pick.gd")
	StandHeight = load("res://scripts/world/stand_height.gd")
	_test_protos_and_store_basics()
	_test_pick_point_and_ray_parity()
	_test_compute_joins_parity()
	_test_sub_and_lod_helpers()
	_run_benchmarks()
	print("world_store_native_test: %d passed, %d failed" % [passes, fails])
	print("FAILS: %d" % fails)
	quit(1 if fails > 0 else 0)
