extends SceneTree
## Tests and benchmarks for DistantHorizonNative across distant_horizon.gd, lod_data.gd,
## behind_cull.gd, and view_priority.gd.
## Run:
##   godot --headless --audio-driver Dummy --path client -s res://tests/distant_horizon_native_test.gd

const NativeLibrary := preload("res://scripts/native_library.gd")
const DistantHorizon := preload("res://scripts/world/distant_horizon.gd")
const LodData := preload("res://scripts/world/lod_data.gd")
const LodCache := preload("res://scripts/world/lod_cache.gd")
const BehindCull := preload("res://scripts/world/behind_cull.gd")
const ViewPriority := preload("res://scripts/world/view_priority.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")
const TestEnv := preload("res://tests/test_env.gd")


class FakeRec extends RefCounted:
	var proto_id := 0
	var pos := Vector2.ZERO
	var dir := 0
	var extra := {}

	func _init(p_id: int, p_pos: Vector2, p_dir := 0, p_extra := {}) -> void:
		proto_id = p_id
		pos = p_pos
		dir = p_dir
		extra = p_extra


class FakeChunk extends RefCounted:
	var cx := 0
	var cy := 0
	var res := 4


class FakeBehindWorld extends Node3D:
	var remote_view := false
	var hold := false
	var chunks := {}
	var dh_handoff := false
	var dh_handoff_ready := Callable()
	var _center := Vector2i.ZERO
	var _reach := 12
	var view_radius := 12
	var _sq := Rect2i(-12, -12, 25, 25)

	func has_cover() -> bool:
		return false

	func stream_center() -> Vector2i:
		return _center

	func loaded_reach() -> int:
		return _reach

	func shadow_outline() -> PackedVector2Array:
		return PackedVector2Array()

	func square_chunks() -> Rect2i:
		return _sq

	func focus() -> Vector2:
		return Vector2(_center) * 32.0 + Vector2(16.0, 16.0)

	func chunk_shown(_c: Vector2i) -> void:
		pass


var _fails := 0
var _free_nodes: Array = []


func _check(cond: bool, what: String) -> void:
	if not cond:
		_fails += 1
		print("FAIL: ", what)


func _init() -> void:
	TestEnv.isolate("dh-native-test")
	call_deferred("_run")


func _run() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_exists(&"DistantHorizonNative"):
		print("FAIL: DistantHorizonNative not loaded")
		quit(1)
		return

	_test_section_sync()
	_test_shores_beside()
	_test_lod0_visibility_and_mask()
	_test_schedule_and_want_scan()
	_test_bake_from_world_chunk()
	_test_behind_cull()
	_test_view_priority()
	_run_benchmarks()

	for n: Variant in _free_nodes:
		if is_instance_valid(n):
			(n as Node).free()
	TestEnv.clean()
	print("distant_horizon_native_test: %s" % ("PASS" if _fails == 0 else "FAILS %d" % _fails))
	quit(1 if _fails > 0 else 0)


func _make_protos() -> ProtoDB:
	var db := ProtoDB.new()
	db.add_tiles([
		[1, "grass-1", 60, 120, 40],
		[2, "water", 30, 80, 160],
		[3, "concrete", 120, 120, 125],
	])
	db.add_entities([
		[1, "assembling-machine-1", "assembling-machine", -1.5, -1.5, 1.5, 1.5, 80, 140, 180, 3, 3],
		[2, "tree-01", "tree", -0.7, -0.7, 0.7, 0.7, 40, 130, 40, 1, 1],
		[3, "transport-belt", "transport-belt", -0.5, -0.5, 0.5, 0.5, 220, 180, 40, 1, 1],
		[4, "small-lamp", "lamp", -0.4, -0.4, 0.4, 0.4, 240, 240, 200, 1, 1],
		[5, "boiler-rect", "boiler", -1.0, -2.0, 1.0, 2.0, 180, 120, 80, 2, 4],
	])
	return db


## Regions of the far cache, some of them not read yet.
class HalfReadCache extends RefCounted:
	var read := {}
	var asked: Array = []

	func is_region_loaded(rx: int, ry: int) -> bool:
		return read.has(Vector2i(rx, ry))

	func request_region(rx: int, ry: int) -> void:
		asked.append(Vector2i(rx, ry))

	func get_chunk(_cx: int, _cy: int) -> Variant:
		return null


func _coarse_section(dh: DistantHorizon, key: Vector3i) -> DistantHorizon.SectionState:
	var st := DistantHorizon.SectionState.new()
	st.key = key
	st.level = key.x
	st.sx = key.y
	st.sy = key.z
	st.sec_chunks = 8
	st.cell_tiles = 8.0
	st.grid_n = 32
	st.has_data = true
	st.dirty = false
	dh._sections[key] = st
	return st


## The coarser rings' cells depend on the chunks beside a section (far_shore.h): it waits for theirs to be read, and is
## drawn again when the tiles of one of them change, not when only a building there does.
func _test_shores_beside() -> void:
	var dh := DistantHorizon.new()
	_free_nodes.append(dh)
	dh.enabled = true
	dh.radius_chunks = 64
	dh.quality = "medium"
	var pal := LodData.LodPalette.new()
	pal.tile_kind = PackedByteArray([0, 0, 1])
	dh._palette = pal
	var left := _coarse_section(dh, Vector3i(1, 0, 0))
	var own := _coarse_section(dh, Vector3i(1, 1, 0))
	var chunk := func(tile: int, building: int) -> LodData.LodChunk:
		var c := LodData.LodChunk.new()
		c.cx = 8
		c.cy = 3
		c.res = 4
		c.tiles.resize(64)
		c.tiles.fill(1)
		c.tiles[0] = tile
		c.protos.resize(64)
		c.protos[5] = building
		c.flags.resize(64)
		return c
	dh.set_chunk(chunk.call(2, 0))
	_check(own.dirty and left.dirty, "a chunk with water on a section's edge: the section beside it is drawn again too")
	own.dirty = false
	left.dirty = false
	dh.set_chunk(chunk.call(2, 1))
	_check(own.dirty and not left.dirty, "only a building new in it: not the one beside it")
	own.dirty = false
	var other: LodData.LodChunk = chunk.call(2, 1)
	other.tiles[1] = 2
	dh.set_chunk(other)
	_check(left.dirty, "its water changed: the one beside it as well")
	# A region beside the section still on the disk: the section waits for it.
	var was := LodCache.async_io
	LodCache.async_io = true
	var cache := HalfReadCache.new()
	cache.read[Vector2i(0, 0)] = true
	dh._cache = cache
	dh._cache_configured = true
	dh._cached_region_revs = {Vector2i(0, 0): 1, Vector2i(1, 0): 1}
	_check(dh._section_has_pending_cache_reads(own) and cache.asked.has(Vector2i(1, 0)), "a section waits for the region beside it")
	_check(not dh._section_has_pending_cache_reads(left), "one away from that region doesn't")
	own.cell_tiles = 4.0
	_check(not dh._section_has_pending_cache_reads(own), "nor one with the chunks' own cells")
	own.cell_tiles = 8.0
	cache.read[Vector2i(1, 0)] = true
	_check(not dh._section_has_pending_cache_reads(own), "read: it goes on")
	LodCache.async_io = was
	dh._cache = null


func _test_section_sync() -> void:
	var dh := DistantHorizon.new()
	_free_nodes.append(dh)
	dh.enabled = true
	dh.radius_chunks = 64
	dh.quality = "medium"
	dh.dropoff = "balanced"
	dh._sync_sections(Vector2i.ZERO)
	_check(dh._sections.size() > 0, "sync_sections populates sections")
	var first_count := dh._sections.size()

	# Within hysteresis -> no change
	dh._sync_sections(Vector2i(2, 2))
	_check(dh._layout_center == Vector2i.ZERO and dh._sections.size() == first_count,
		"sync_sections respects LAYOUT_HYSTERESIS")

	# Attach a node to a section that will be removed on big move -> moves to _retiring
	var rem_key := Vector3i(0, -6, 0)
	if dh._sections.has(rem_key):
		var st: DistantHorizon.SectionState = dh._sections[rem_key]
		var mi := MeshInstance3D.new()
		_free_nodes.append(mi)
		st.node = mi
	# Mark covering level-2 section populated so the retiree is kept until replacement builds
	dh._populated_sections[Vector3i(2, -2, 0)] = true
	dh._sync_sections(Vector2i(40, 0))
	_check(dh._layout_center == Vector2i(40, 0) and not dh._sections.has(rem_key),
		"sync_sections removes out-of-range sections on move")
	_check(dh._retiring.size() >= 1, "removed section node moved to _retiring")

	# Quality change updates existing sections
	dh.quality = "high"
	dh._sync_sections(Vector2i(40, 0))
	var any_high := false
	for st_v: Variant in dh._sections.values():
		var st: DistantHorizon.SectionState = st_v
		if st.level == 0 and is_equal_approx(st.cell_tiles, 2.0):
			any_high = true
			break
	_check(any_high, "sync_sections updates cell_tiles when quality changes")


func _test_lod0_visibility_and_mask() -> void:
	var dh := DistantHorizon.new()
	_free_nodes.append(dh)
	dh.enabled = true
	dh.radius_chunks = 32
	dh._ensure_materials()
	dh._sync_sections(Vector2i.ZERO)

	var k0 := Vector3i(0, 0, 0)
	var st0: DistantHorizon.SectionState = dh._sections.get(k0)
	_check(st0 != null, "level-0 section (0,0,0) exists")
	var mi := MeshInstance3D.new()
	_free_nodes.append(mi)
	st0.node = mi

	# Load 15 of 16 chunks -> LOD0 stays visible
	for dy in 4:
		for dx in 4:
			if dx == 3 and dy == 3:
				continue
			dh.set_chunk_loaded(Vector2i(dx, dy), true, true)
	dh._update_lod0_visibility()
	_check(mi.visible, "LOD0 stays visible when 15/16 chunks loaded")

	# Load 16th chunk fading (< 0.999) -> LOD0 stays visible
	dh.set_chunk_loaded(Vector2i(3, 3), true, true)
	dh._mask_levels[Vector2i(3, 3)] = 0.5
	dh._lod0_vis_dirty = true
	dh._vis_note(Vector2i(3, 3))
	dh._update_lod0_visibility()
	_check(mi.visible, "LOD0 stays visible while chunk is fading")

	# Update mask texture & check texel fill
	dh._update_mask(Vector2i.ZERO, 0.016)
	_check(dh.mask_has_chunk(Vector2i(0, 0)), "mask texel filled for (0,0)")
	_check(dh.mask_has_chunk(Vector2i(3, 3)), "mask texel filled for fading (3,3)")
	_check(not dh.mask_has_chunk(Vector2i(-1, -1)), "mask texel empty for unloaded (-1,-1)")

	# Finish fade -> LOD0 hides incrementally
	dh._mask_levels.erase(Vector2i(3, 3))
	dh._lod0_vis_dirty = true
	dh._vis_note(Vector2i(3, 3))
	dh._update_lod0_visibility()
	_check(not mi.visible, "LOD0 hides incrementally once all 16 chunks loaded and faded")

	# Non-incremental mode parity (--dh-vis-incremental=off)
	dh.vis_incremental = false
	dh.set_chunk_loaded(Vector2i(0, 0), false)
	dh._update_lod0_visibility()
	_check(mi.visible, "LOD0 shows again in full visibility pass after chunk unload")


func _test_schedule_and_want_scan() -> void:
	var dh := DistantHorizon.new()
	_free_nodes.append(dh)
	dh.enabled = true
	dh.radius_chunks = 64
	dh._sync_sections(Vector2i.ZERO)

	# Mark 3 sections dirty with data, one urgent
	var nat: Object = DistantHorizon._nat()
	var k_near := Vector3i(0, 0, 0)
	var k_far := Vector3i(1, 4, 4)
	var k_urg := Vector3i(1, -5, -5)
	for k: Vector3i in [k_near, k_far, k_urg]:
		var st: DistantHorizon.SectionState = dh._sections[k]
		st.has_data = true
		st.dirty = true
	dh._handoff_urgent[Vector2i(-40, -40)] = Time.get_ticks_msec()

	var scan: Array = nat.call("schedule_scan", dh._sections, Vector3.ZERO, [], dh._handoff_urgent)
	var cands: Array = scan[0]
	_check(cands.size() == 3, "schedule_scan returns 3 dirty candidates")
	_check((cands[0] as DistantHorizon.SectionState).key == k_urg,
		"schedule_scan prioritizes urgent handoff section first")
	_check((cands[1] as DistantHorizon.SectionState).key == k_near,
		"schedule_scan sorts lower level / nearer second")

	# Want-scan parity: old vs new with budget=0 resume
	var st_scan: DistantHorizon.SectionState = dh._sections[k_near]
	st_scan.complete = false
	st_scan.needs_missing_scan = true
	dh._charted_known = true
	dh._charted_rows[0] = PackedInt32Array([0, 4])
	dh._charted_rows[1] = PackedInt32Array([0, 4])
	dh._charted_rows[2] = PackedInt32Array([0, 4])
	dh._charted_rows[3] = PackedInt32Array([0, 4])
	var ch := FakeChunk.new()
	ch.cx = 0
	ch.cy = 0
	ch.res = 4
	dh._mem_chunks[Vector2i(0, 0)] = ch

	var bucket := [[true, false, 0, 4, 0.0, st_scan]]
	dh.sub_scan_old = false
	dh.sub_scan_budget_usec = 1000000000
	var r_new: Array = dh._collect_want_batch(bucket, false, -1, 50000)
	var batch_new: Array = r_new[1]
	_check(int(r_new[0]) == 4 and batch_new.size() == 15,
		"want-scan collects 15 missing chunks in 4x4 section (got %d)" % batch_new.size())

	# Reset and run old mode
	st_scan.complete = false
	st_scan.needs_missing_scan = true
	st_scan.next_sub_msec = 0
	dh._requested_chunks.clear()
	dh._in_flight.clear()
	dh.sub_scan_old = true
	dh.sub_scan_old_budget_usec = 1000000000
	var r_old: Array = dh._collect_want_batch(bucket, false, -1, 50000)
	_check(r_old[0] == r_new[0] and r_old[1] == r_new[1],
		"want-scan old and new modes produce identical batch")


func _test_bake_from_world_chunk() -> void:
	var db := _make_protos()
	var tiles := PackedInt32Array()
	tiles.resize(1024)
	for y in 32:
		for x in 32:
			if x < 2 and y < 2 and not (x == 0 and y == 0):
				tiles[y * 32 + x] = 2
			elif x >= 16 and y >= 16:
				tiles[y * 32 + x] = 3
			else:
				tiles[y * 32 + x] = 1
	var ents := {
		1: FakeRec.new(1, Vector2(33.5, -30.5), 0),
		2: FakeRec.new(3, Vector2(32.5, -31.5), 0),
		3: FakeRec.new(4, Vector2(33.5, -31.5), 0),
		4: FakeRec.new(2, Vector2(39.0, -25.0), 0),
		5: FakeRec.new(1, Vector2(40.0, -20.0), 0, {"gh": 1}),
		6: FakeRec.new(5, Vector2(38.0, -28.0), 4),
	}
	var c_dict := LodData.LodChunk.bake_from_world_chunk(1, -1, 7, tiles, ents, db, 2)
	_check(c_dict != null and c_dict.tiles[0] == 2 and c_dict.protos[0] == 1,
		"bake_from_world_chunk tile mode and building priority")
	_check(((int(c_dict.flags[0]) >> 4) & 0x03) == 3,
		"bake_from_world_chunk preserves max glow from lamp")

	var packed: Array = DistantHorizon._nat().call("pack_bake_entities", ents.values())
	var c_pack := LodData.LodChunk.bake_from_world_chunk_packed(1, -1, 7, tiles,
		packed[0], packed[1], packed[2], db, 2)
	_check(c_pack != null and c_pack.tiles == c_dict.tiles and c_pack.protos == c_dict.protos and c_pack.flags == c_dict.flags,
		"bake_from_world_chunk_packed matches bake_from_world_chunk exactly")


func _test_behind_cull() -> void:
	var w := FakeBehindWorld.new()
	_free_nodes.append(w)
	root.add_child(w)

	var cam := Camera3D.new()
	_free_nodes.append(cam)
	cam.position = Vector3(0.0, 25.0, 0.0)
	cam.rotation_degrees = Vector3(-40.0, 0.0, 0.0)
	cam.far = 600.0
	w.add_child(cam)
	cam.make_current()

	var bc := BehindCull.new()
	_free_nodes.append(bc)
	bc.world = w
	w.add_child(bc)

	for cy in range(-10, 11):
		for cx in range(-10, 11):
			var c := Vector2i(cx, cy)
			var cv := Node3D.new()
			_free_nodes.append(cv)
			w.add_child(cv)
			w.chunks[c] = cv
			bc.added(c, cv)

	var was_slice_hide := BehindCull.slice_hide
	BehindCull.slice_hide = false
	bc._process(0.016)
	_check(bc.passes == 1 and bc.hidden_count() > 0,
		"BehindCull._process computes outline and hides off-view chunks (%d hidden)" % bc.hidden_count())
	# Chunk far behind camera (+Z) should be hidden; chunk ahead (-Z) should be visible
	_check(bc.hidden(Vector2i(0, 8)), "chunk far behind camera is hidden")
	_check(not bc.hidden(Vector2i(0, -4)), "chunk ahead of camera is visible")

	# Turn camera 180 degrees -> behind becomes visible
	cam.rotation_degrees = Vector3(-40.0, 180.0, 0.0)
	bc._process(0.016)
	_check(not bc.hidden(Vector2i(0, 4)), "after turning 180 deg, south chunk is visible")
	BehindCull.slice_hide = was_slice_hide


func _test_view_priority() -> void:
	var dists := PackedFloat32Array([100.0, 4.0, 25.0, INF, 9.0, 11.0])
	var models := PackedByteArray([0, 0, 0, 0, 0, 1])
	var want := ViewPriority.choose(dists, models, 2, 1.5)
	_check(Array(want) == [0, 1, 0, 0, 1, 1],
		"ViewPriority.choose picks nearest cap and keeps slack hysteresis (got %s)" % [Array(want)])

	var cam := Camera3D.new()
	_free_nodes.append(cam)
	cam.position = Vector3(0.0, 30.0, 0.0)
	cam.rotation_degrees = Vector3(-35.0, 0.0, 0.0)
	root.add_child(cam)
	var vp_sz := Vector2(1280.0, 720.0)
	var planes := ViewPriority.cone_planes(cam, vp_sz, 600.0)
	_check(planes.size() == 6, "cone_planes returns 6 planes")

	var offs: Array = []
	for r in range(0, 10):
		for dy in range(-r, r + 1):
			for dx in range(-r, r + 1):
				if maxi(absi(dx), absi(dy)) == r:
					offs.append(Vector2i(dx, dy))
	var cc := ViewPriority.cone_chunks(cam, vp_sz, offs, 8, 200)
	_check(cc.size() > 0 and cc.size() < offs.size(),
		"cone_chunks filters ring offsets by frustum cone (%d / %d)" % [cc.size(), offs.size()])

	var slab := ViewPriority.ground_slab_points(cam, 500.0)
	_check(slab.size() == 12, "ground_slab_points returns 12 pairs")
	var grect := ViewPriority.ground_view_rect(cam, 500.0, 4.0)
	_check(grect.size.x > 0.0 and grect.size.y > 0.0, "ground_view_rect returns non-empty Rect2")


func _run_benchmarks() -> void:
	# 1. bake_from_world_chunk benchmark
	var db := _make_protos()
	var tiles := PackedInt32Array()
	tiles.resize(1024)
	for i in 1024:
		tiles[i] = (i % 3) + 1
	var ents := {}
	for i in 120:
		ents[i + 1] = FakeRec.new((i % 4) + 1, Vector2(float(i % 32), float(i / 4)), (i * 4) % 16)
	var t0 := Time.get_ticks_usec()
	for r in 50:
		LodData.LodChunk.bake_from_world_chunk(0, 0, r, tiles, ents, db, 2)
	var us_bake_dict := Time.get_ticks_usec() - t0

	var packed: Array = DistantHorizon._nat().call("pack_bake_entities", ents.values())
	t0 = Time.get_ticks_usec()
	for r in 50:
		LodData.LodChunk.bake_from_world_chunk_packed(0, 0, r, tiles, packed[0], packed[1], packed[2], db, 2)
	var us_bake_packed := Time.get_ticks_usec() - t0

	# 2. DH section sync + visibility + mask + schedule benchmarks (~1000 sections)
	var dh := DistantHorizon.new()
	_free_nodes.append(dh)
	dh.enabled = true
	dh.radius_chunks = 256
	dh._ensure_materials()
	t0 = Time.get_ticks_usec()
	dh._sync_sections(Vector2i.ZERO)
	var us_sync := Time.get_ticks_usec() - t0

	for cy in range(-16, 16):
		for cx in range(-16, 16):
			dh._loaded_chunks[Vector2i(cx, cy)] = true
	dh._mask_levels[Vector2i(0, 0)] = 0.5
	t0 = Time.get_ticks_usec()
	for i in 20:
		dh._mask_dirty = true
		dh._mask_force_upload = true
		dh._update_mask(Vector2i.ZERO, 0.1)
	var us_mask := Time.get_ticks_usec() - t0

	for st_v: Variant in dh._sections.values():
		var st: DistantHorizon.SectionState = st_v
		st.has_data = true
		st.dirty = true
	var nat: Object = DistantHorizon._nat()
	t0 = Time.get_ticks_usec()
	for i in 20:
		nat.call("schedule_scan", dh._sections, Vector3.ZERO, [], dh._handoff_urgent)
	var us_sched := Time.get_ticks_usec() - t0

	t0 = Time.get_ticks_usec()
	for i in 20:
		nat.call("lod0_visibility_scan", dh._sections, dh._loaded_chunks, dh._mask_levels, [], false, true)
	var us_vis := Time.get_ticks_usec() - t0

	# 3. ViewPriority.choose benchmark (5000 items)
	var dists := PackedFloat32Array()
	var models := PackedByteArray()
	dists.resize(5000)
	models.resize(5000)
	for i in 5000:
		dists[i] = float((i * 73) % 5000)
		models[i] = i % 2
	t0 = Time.get_ticks_usec()
	for i in 50:
		ViewPriority.choose(dists, models, 1000, 1.5)
	var us_choose := Time.get_ticks_usec() - t0

	# 4. BehindCull row scan benchmark (61 rows x 61 chunks = 3721 chunks)
	var by_row := {}
	var runs := {}
	for y in range(-30, 31):
		var row := {}
		for x in range(-30, 31):
			row[x] = null
		by_row[y] = row
	var hull := PackedVector2Array([Vector2(-400, -400), Vector2(400, -400), Vector2(400, 400), Vector2(-400, 400), Vector2(-400, -400)])
	t0 = Time.get_ticks_usec()
	for i in 50:
		nat.call("cull_scan_rows", hull, by_row, runs, Rect2i(), false, false, Callable())
	var us_cull := Time.get_ticks_usec() - t0

	print("BENCH bake_dict(50x120e)=%d us (%.1f us/chunk), bake_packed(50x120e)=%d us (%.1f us/chunk)" % [
		us_bake_dict, us_bake_dict / 50.0, us_bake_packed, us_bake_packed / 50.0])
	print("BENCH dh_sync(%d secs)=%d us, mask_fill(20x1024)=%d us, sched_scan(20x%d)=%d us, vis_full(20x%d)=%d us" % [
		dh._sections.size(), us_sync, us_mask, dh._sections.size(), us_sched, dh._sections.size(), us_vis])
	print("BENCH view_choose(50x5000)=%d us, cull_scan_rows(50x3721)=%d us" % [us_choose, us_cull])
