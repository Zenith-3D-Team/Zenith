extends SceneTree
## Native unit, parity, and benchmark tests for HighlightNative (cursor_overlay.gd, turret_ranges.gd)
## and RailPlannerNative (rail_planner.gd, rail_obstacles.gd).
##
##   godot --headless --audio-driver Dummy --path client --log-file <abs> -s res://tests/highlight_rail_native_test.gd

const NativeLibrary := preload("res://scripts/native_library.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")
const TestEnv := preload("res://tests/test_env.gd")

var CursorOverlay: Script
var TurretRanges: Script
var RailPlanner: Script
var RailObstacles: Script
var WorldMirror: Script

var fails := 0


class FakeChunk:
	var entities := {}
	var content_rev := 0
	var tile_ids := PackedInt32Array()


class FakeWorld:
	var chunks := {}
	var protos := ProtoDB.new()
	var rec_class: Variant
	var _next := 1

	func chunk(c: Vector2i) -> FakeChunk:
		if not chunks.has(c):
			var cv := FakeChunk.new()
			cv.tile_ids.resize(32 * 32)
			cv.tile_ids.fill(1)
			chunks[c] = cv
		return chunks[c]

	func add(name: String, pos: Vector2, dir := 0) -> Object:
		var r: Object = rec_class.new()
		r.unit = _next
		r.key = _next
		_next += 1
		r.proto_id = protos.entities_by_name[name].id
		r.pos = pos
		r.dir = dir
		var c := Vector2i(floori(pos.x / 32.0), floori(pos.y / 32.0))
		r.chunk = c
		var cv := chunk(c)
		cv.entities[r.key] = r
		cv.content_rev += 1
		return r

	func water(t: Vector2i) -> void:
		var c := Vector2i(floori(t.x / 32.0), floori(t.y / 32.0))
		var cv := chunk(c)
		cv.tile_ids[(t.y - c.y * 32) * 32 + (t.x - c.x * 32)] = 2
		cv.content_rev += 1


class MockAvoid:
	var blocked_calls := 0
	var piece_calls := 0
	var wall_rect: Rect2i

	func _init(rect: Rect2i) -> void:
		wall_rect = rect

	func blocked(t: Vector2i) -> bool:
		blocked_calls += 1
		return wall_rect.has_point(t)

	func piece_blocked(from: Vector2i, dir: int, _index: int, e: Array) -> bool:
		piece_calls += 1
		var end_pos := from + Vector2i(int(e[5]), int(e[6]))
		var mid := Vector2i(roundi((from.x + end_pos.x) * 0.5), roundi((from.y + end_pos.y) * 0.5))
		return wall_rect.has_point(end_pos) or wall_rect.has_point(mid)


func _check(ok: bool, what: String) -> void:
	if ok:
		print("PASS ", what)
	else:
		fails += 1
		print("FAIL ", what)


func _near(a: float, b: float, tol: float) -> bool:
	return absf(a - b) <= tol * maxf(1.0, absf(b))


func _rect_area(rects: Array) -> float:
	var a := 0.0
	for r: Rect2 in rects:
		a += r.size.x * r.size.y
	return a


func _rect_overlaps(rects: Array) -> int:
	var n := 0
	for i in rects.size():
		var ri: Rect2 = rects[i]
		for j in range(i + 1, rects.size()):
			var rj: Rect2 = rects[j]
			if ri.intersection(rj).get_area() > 0.0001:
				n += 1
	return n


func _initialize() -> void:
	TestEnv.isolate("highlight_rail_native_test")
	_run.call_deferred()


func _run() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_exists(&"HighlightNative") or not ClassDB.class_exists(&"RailPlannerNative"):
		print("highlight_rail_native_test: native classes not loaded, skipped")
		TestEnv.clean()
		quit(0)
		return

	CursorOverlay = load("res://scripts/player/cursor_overlay.gd")
	TurretRanges = load("res://scripts/player/turret_ranges.gd")
	RailPlanner = load("res://scripts/player/rail_planner.gd")
	RailObstacles = load("res://scripts/player/rail_obstacles.gd")
	WorldMirror = load("res://scripts/world/world.gd")

	_test_union_rects()
	_test_area_mesh()
	_test_turret_ranges()
	_test_rail_planner()

	print("HIGHLIGHT RAIL NATIVE FAILS: ", fails)
	TestEnv.clean()
	quit(1 if fails > 0 else 0)


func _test_union_rects() -> void:
	_check(CursorOverlay.union_rects([]).is_empty(), "union_rects: empty input returns []")

	var disjoint: Array = CursorOverlay.union_rects([Rect2(0, 0, 4, 4), Rect2(10, -5, 3, 6)])
	_check(disjoint.size() == 2 and _rect_overlaps(disjoint) == 0 and is_equal_approx(_rect_area(disjoint), 34.0),
		"union_rects: disjoint rectangles preserved without overlap")

	# Touching vertical spans with matching x-bounds merge into one rect.
	var merged_span: Array = CursorOverlay.union_rects([Rect2(-2, 0, 5, 3), Rect2(-2, 3, 5, 4)])
	_check(merged_span.size() == 1 and (merged_span[0] as Rect2) == Rect2(-2, 0, 5, 7),
		"union_rects: touching vertical spans with identical x merge into one (%s)" % [merged_span])

	# Overlapping cross + nested box: 6x2 + 2x6 - 2x2 = 20, nested inside adds 0.
	var cross: Array = CursorOverlay.union_rects([
		Rect2(-3, -1, 6, 2),
		Rect2(-1, -3, 2, 6),
		Rect2(-1, -1, 2, 2),
	])
	_check(_rect_overlaps(cross) == 0 and is_equal_approx(_rect_area(cross), 20.0),
		"union_rects: overlapping cross + nested rect gives area 20 with 0 overlaps (got %.3f in %d rects)" % [_rect_area(cross), cross.size()])

	# Benchmark: 200 overlapping pole supply rectangles.
	var poles: Array = []
	for py in 10:
		for px in 20:
			poles.append(Rect2(px * 6.0 - 4.5, py * 6.0 - 4.5, 9.0, 9.0))
	var t0 := Time.get_ticks_usec()
	var u: Array = CursorOverlay.union_rects(poles)
	var us := Time.get_ticks_usec() - t0
	var expect_area := (20.0 * 6.0 + 3.0) * (10.0 * 6.0 + 3.0)
	_check(_rect_overlaps(u) == 0 and is_equal_approx(_rect_area(u), expect_area),
		"union_rects: 200 overlapping 9x9 poles unioned in %.2f ms (%d rects, area %.1f)" % [us / 1000.0, u.size(), _rect_area(u)])


func _test_area_mesh() -> void:
	var nat: Object = ClassDB.instantiate(&"HighlightNative")
	var marks := [
		CursorOverlay.area(Rect2(-5, -5, 10, 10), Color(0.5, 0.8, 1.0, 0.2), Color(0.5, 0.8, 1.0, 0.7)),
		CursorOverlay.cover([Rect2(10, 10, 4, 4)]),
	]
	var flat_arr: Array = nat.call("build_area_mesh", marks, 0.02, false, 1.0)
	var flat_verts: PackedVector3Array = flat_arr[Mesh.ARRAY_VERTEX]
	var flat_cols: PackedColorArray = flat_arr[Mesh.ARRAY_COLOR]
	_check(flat_arr.size() == Mesh.ARRAY_MAX and flat_verts.size() == 36 and flat_cols.size() == 36
		and is_equal_approx(flat_verts[0].y, 0.02),
		"build_area_mesh: flat area+cover produces 36 vertices & colors at y=0.02")

	var hill_arr: Array = nat.call("build_area_mesh", [CursorOverlay.area(Rect2(-40, -40, 80, 80), Color.WHITE, Color.RED)], 0.04, true, 2.0)
	var hill_verts: PackedVector3Array = hill_arr[Mesh.ARRAY_VERTEX]
	_check(hill_verts.size() > 30 and is_equal_approx(hill_verts[0].y, 0.04),
		"build_area_mesh: hills_on subdivides large area (%d vertices at y=0.04)" % hill_verts.size())

	# build_area_mesh_capped: exact parity on small areas, strict quad cap on giant roboport networks
	var small_capped: Array = nat.call("build_area_mesh_capped", [CursorOverlay.area(Rect2(-40, -40, 80, 80), Color.WHITE, Color.RED)], 0.04, true, 2.0, 4096)
	_check((small_capped[Mesh.ARRAY_VERTEX] as PackedVector3Array) == hill_verts
		and (small_capped[Mesh.ARRAY_COLOR] as PackedColorArray) == (hill_arr[Mesh.ARRAY_COLOR] as PackedColorArray),
		"build_area_mesh_capped: small area bit-for-bit identical (verts & colors) to build_area_mesh")
	# hills_on=false and max_quads=0 parity
	var flat_capped: Array = nat.call("build_area_mesh_capped", marks, 0.02, false, 1.0, 2)
	_check((flat_capped[Mesh.ARRAY_VERTEX] as PackedVector3Array) == flat_verts
		and (flat_capped[Mesh.ARRAY_COLOR] as PackedColorArray) == flat_cols,
		"build_area_mesh_capped: hills_on=false bit-for-bit identical even when rects > max_quads")
	var zero_cap: Array = nat.call("build_area_mesh_capped", [CursorOverlay.area(Rect2(-40, -40, 80, 80), Color.WHITE, Color.RED)], 0.04, true, 2.0, 0)
	_check((zero_cap[Mesh.ARRAY_VERTEX] as PackedVector3Array) == hill_verts,
		"build_area_mesh_capped: max_quads=0 bit-for-bit identical to build_area_mesh")
	var big_rects: Array = []
	for ry in 10:
		for rx in 10:
			big_rects.append(Rect2(rx * 50.0, ry * 50.0, 48.0, 48.0))
	var big_marks := [CursorOverlay.cover(big_rects, Color.ORANGE)]
	var big_uncapped: Array = nat.call("build_area_mesh", big_marks, 0.04, true, 1.0)
	var big_capped: Array = nat.call("build_area_mesh_capped", big_marks, 0.04, true, 1.0, 4096)
	var uncapped_v: PackedVector3Array = big_uncapped[Mesh.ARRAY_VERTEX]
	var capped_v: PackedVector3Array = big_capped[Mesh.ARRAY_VERTEX]
	_check(uncapped_v.size() > 100000 and capped_v.size() >= big_rects.size() * 6 and capped_v.size() <= 4096 * 6,
		"build_area_mesh_capped: 100 large hill rects capped (%d -> %d verts, <= %d)" % [uncapped_v.size(), capped_v.size(), 4096 * 6])
	# Verify ZERO rects dropped on capped 100-rect mesh: every input rect's (x0, z0) corner must appear in output verts
	var corner_seen := {}
	for v: Vector3 in capped_v:
		corner_seen[Vector2i(roundi(v.x), roundi(v.z))] = true
	var covered_rects := 0
	for r: Rect2 in big_rects:
		if corner_seen.has(Vector2i(roundi(r.position.x), roundi(r.position.y))):
			covered_rects += 1
	_check(covered_rects == big_rects.size(),
		"build_area_mesh_capped: 0 rects dropped across 100 huge hill rects (%d/%d covered)" % [covered_rects, big_rects.size()])
	# Extreme rect count (jobs.size() > max_quads) + degenerate/zero-size rects safely skipped, 0 valid rects dropped
	var many_rects: Array = []
	for i in 200:
		many_rects.append(Rect2(float(i) * 10.0, 0.0, 8.0, 8.0))
	many_rects.append(Rect2(0.0, 0.0, 0.0, 5.0))
	many_rects.append(Rect2(0.0, 0.0, 5.0, -2.0))
	var extreme_arr: Array = nat.call("build_area_mesh_capped", [CursorOverlay.cover(many_rects, Color.ORANGE)], 0.04, true, 1.0, 50)
	var extreme_v: PackedVector3Array = extreme_arr[Mesh.ARRAY_VERTEX]
	_check(extreme_v.size() == 200 * 6,
		"build_area_mesh_capped: jobs > max_quads falls back to 1 quad/valid-rect without dropping rects (%d verts)" % extreme_v.size())

	# CursorOverlay rollback (--highlight-spike-cap on vs off) & async icon polling (poll_pending_icons)
	var GroundHeight: Script = load("res://scripts/world/ground_height.gd")
	var Kit: Script = load("res://scripts/ui/factorio/kit.gd")
	var ItemIcons: Script = load("res://scripts/world/item_icons.gd")
	var was_sc: bool = CursorOverlay.spike_cap
	var was_gh_async: bool = GroundHeight.async_grid
	GroundHeight.async_grid = false
	var h_img := Image.create(8, 8, false, Image.FORMAT_RF)
	h_img.fill(Color(1.0, 0.0, 0.0))
	h_img.set_meta(&"lift_range", Vector2(0.0, 1.0))
	GroundHeight.set_field(h_img, Vector2(-10.0, -10.0), 1.0)
	var ov: Node3D = CursorOverlay.new()
	var big_ck_marks := [CursorOverlay.cover(big_rects, Color.ORANGE, false, "test_giant_net")]
	CursorOverlay.spike_cap = true
	ov.show_marks(big_ck_marks)
	var capped_surf_verts: int = ((ov._areas_mesh as ArrayMesh).surface_get_arrays(0)[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()
	CursorOverlay.spike_cap = false
	ov._last_area_ck = ""
	ov.show_marks(big_ck_marks)
	var legacy_surf_verts: int = ((ov._areas_mesh as ArrayMesh).surface_get_arrays(0)[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()
	_check(capped_surf_verts <= 4096 * 6 and legacy_surf_verts > 100000,
		"CursorOverlay (--highlight-spike-cap on vs off): area mesh cap toggled cleanly (%d vs %d verts)" % [capped_surf_verts, legacy_surf_verts])
	GroundHeight.clear()
	GroundHeight.async_grid = was_gh_async

	# Async icon polling: cache miss defers, poll_pending_icons resolves standalone (pumping Kit.poll_icons), cache hit immediate, cancel on clear
	var cold_name := "__hl_test_cold_icon_alpha__"
	var cancel_name := "__hl_test_cancel_icon_beta__"
	var legacy_name := "__hl_test_legacy_icon_gamma__"
	for nm: String in [cold_name, cancel_name, legacy_name]:
		ItemIcons._any.erase(nm)
		ItemIcons._textures.erase(nm)
		ov._icon_materials.erase(nm)
	CursorOverlay.spike_cap = true
	ov.show_marks([CursorOverlay.icon(Vector2(1.0, 2.0), cold_name)])
	var deferred_ok: bool = ov._pending_icon_names.has(cold_name) and ov._icon_quads.is_empty()
	var standalone_guard := 0
	while not ov._pending_icon_marks.is_empty() and standalone_guard < 100:
		OS.delay_msec(2)
		ov.poll_pending_icons()
		standalone_guard += 1
	var standalone_ok: bool = ov._pending_icon_marks.is_empty() and ov._icon_quads.size() == 1 and ov._icon_quads[0].visible
	_check(standalone_ok,
		"CursorOverlay.poll_pending_icons: standalone poll drains Kit.poll_icons() and materializes quad without external caller")
	var guard_i := 0
	while not ov._pending_icon_marks.is_empty() and guard_i < 250:
		OS.delay_msec(2)
		Kit.poll_icons()
		ov.poll_pending_icons()
		guard_i += 1
	var resolved_ok: bool = ov._pending_icon_marks.is_empty() and ov._icon_quads.size() == 1 and ov._icon_quads[0].visible
	# Second call on same icon is an immediate cache hit (no pending icons)
	ov.show_marks([CursorOverlay.icon(Vector2(3.0, 4.0), cold_name)])
	var hit_ok: bool = ov._pending_icon_marks.is_empty() and ov._icon_quads.size() == 1 and ov._icon_quads[0].visible
	# Clearing with show_marks([]) cancels pending icons so later poll_pending_icons() does not resurrect hidden quads
	ov.show_marks([CursorOverlay.icon(Vector2(5.0, 6.0), cancel_name)])
	var queued_cancel: bool = ov._pending_icon_names.has(cancel_name)
	ov.show_marks([])
	var cleared_pending: bool = ov._pending_icon_marks.is_empty() and ov._pending_icon_names.is_empty()
	for _k in 50:
		OS.delay_msec(2)
		Kit.poll_icons()
		ov.poll_pending_icons()
		if ItemIcons.any_ready(cancel_name):
			break
	var stayed_hidden: bool = not ov._icon_quads.any(func(q: MeshInstance3D) -> bool: return q.visible)
	# Rollback: --highlight-spike-cap=off draws icon synchronously without queueing pending marks
	CursorOverlay.spike_cap = false
	ov.show_marks([CursorOverlay.icon(Vector2(7.0, 8.0), legacy_name)])
	var legacy_icon_ok: bool = ov._pending_icon_marks.is_empty() and ov._icon_quads.size() >= 1 and ov._icon_quads[0].visible
	ov.free()
	_check(deferred_ok and resolved_ok and hit_ok,
		"CursorOverlay.poll_pending_icons: async miss -> poll -> visible quad -> immediate hit (%s, %s, %s)" % [deferred_ok, resolved_ok, hit_ok])
	_check(queued_cancel and cleared_pending and stayed_hidden,
		"CursorOverlay.poll_pending_icons: show_marks([]) cancels pending icons without resurrecting quads (%s, %s, %s)" % [queued_cancel, cleared_pending, stayed_hidden])
	_check(legacy_icon_ok,
		"CursorOverlay (--highlight-spike-cap=off): synchronous legacy icon draw leaves pending queue empty")

	# RoboportLinks lifecycle & rollback under --highlight-spike-cap on vs off
	var RoboportLinks: Script = load("res://scripts/world/roboport_links.gd")
	var ChunkView: Script = load("res://scripts/world/chunk_view.gd")
	var rw: Object = WorldMirror.new()
	rw.pick_build_usec = 1 << 40
	rw.protos.add_entities([
		[10, "roboport", "roboport", -2, -2, 2, 2, 200, 140, 60, 4, 4],
		[12, "roboport-mk2", "roboport", -2, -2, 2, 2, 220, 160, 80, 4, 4],
		[11, "transport-belt", "transport-belt", -0.5, -0.5, 0.5, 0.5, 200, 180, 0, 1, 1],
	])
	rw.chunks[Vector2i.ZERO] = ChunkView.new()
	rw._add([101, 10, int(8.0 * 256), int(8.0 * 256), 0])
	var rl: RefCounted = RoboportLinks.new(rw)
	CursorOverlay.spike_cap = true
	var v_before := int(rl.version)
	rw._add([102, 11, int(2.5 * 256), int(2.5 * 256), 0])
	rl._on_entities_changed(Vector2i.ZERO)
	_check(int(rl.version) == v_before,
		"RoboportLinks (--highlight-spike-cap): unrelated entity change in roboport chunk does not bump version")
	rw._add([103, 10, int(16.0 * 256), int(8.0 * 256), 0])
	rl._on_entities_changed(Vector2i.ZERO)
	_check(int(rl.version) == v_before + 1,
		"RoboportLinks (--highlight-spike-cap): adding a roboport bumps version")
	# Reordering chunk entities dictionary with 2 roboports does not spuriously bump version (canonical sort)
	var cv0: Object = rw.chunks[Vector2i.ZERO]
	var orig_ents: Dictionary = cv0.entities
	var rev_ents := {}
	var rev_keys: Array = orig_ents.keys()
	rev_keys.reverse()
	for rk: Variant in rev_keys:
		rev_ents[rk] = orig_ents[rk]
	cv0.entities = rev_ents
	var v_reord := int(rl.version)
	rl._on_entities_changed(Vector2i.ZERO)
	_check(int(rl.version) == v_reord,
		"RoboportLinks (--highlight-spike-cap): chunk entity dict reorder with 2 roboports does not bump version")
	# Moving a roboport bumps version
	var rec103: Object = rw.entities[103]
	rec103.pos = Vector2(18.0, 8.0)
	var v_move := int(rl.version)
	rl._on_entities_changed(Vector2i.ZERO)
	_check(int(rl.version) == v_move + 1,
		"RoboportLinks (--highlight-spike-cap): moving a roboport bumps version")
	# Upgrading a roboport's proto_id bumps version
	rec103.proto_id = 12
	var v_upg := int(rl.version)
	rl._on_entities_changed(Vector2i.ZERO)
	_check(int(rl.version) == v_upg + 1,
		"RoboportLinks (--highlight-spike-cap): changing roboport proto_id bumps version")
	# Removing one of two roboports bumps version
	var v_rem1 := int(rl.version)
	rw._remove(103)
	rl._on_entities_changed(Vector2i.ZERO)
	_check(int(rl.version) == v_rem1 + 1,
		"RoboportLinks (--highlight-spike-cap): removing one of two roboports bumps version")
	# Removing the last roboport in a chunk bumps version
	var v_rem2 := int(rl.version)
	rw._remove(101)
	rl._on_entities_changed(Vector2i.ZERO)
	_check(int(rl.version) == v_rem2 + 1,
		"RoboportLinks (--highlight-spike-cap): removing last roboport in chunk bumps version")
	# Unloading a chunk holding a roboport bumps version
	rw._add([104, 10, int(4.0 * 256), int(4.0 * 256), 0])
	rl._on_entities_changed(Vector2i.ZERO)
	var v_unl := int(rl.version)
	var old_cv0: Object = rw.chunks[Vector2i.ZERO]
	rw.chunks.erase(Vector2i.ZERO)
	rl._on_entities_changed(Vector2i.ZERO)
	_check(int(rl.version) == v_unl + 1,
		"RoboportLinks (--highlight-spike-cap): unloading roboport chunk bumps version")
	# Rollback: --highlight-spike-cap=off restores legacy bump-on-any-change behavior cleanly
	rw.chunks[Vector2i.ZERO] = old_cv0
	rl._on_entities_changed(Vector2i.ZERO)
	CursorOverlay.spike_cap = false
	var v_leg := int(rl.version)
	rw._add([105, 11, int(3.5 * 256), int(2.5 * 256), 0])
	rl._on_entities_changed(Vector2i.ZERO)
	_check(int(rl.version) == v_leg + 1,
		"RoboportLinks (--highlight-spike-cap=off): legacy path bumps version on chunk update cleanly")
	CursorOverlay.spike_cap = was_sc
	for cv_r in rw.chunks.values():
		(cv_r as Object).free()
	rw.free()


func _test_turret_ranges() -> void:
	var nat: Object = ClassDB.instantiate(&"HighlightNative")
	var disc_q: PackedVector2Array = TurretRanges.union_rows([TurretRanges.ring(Vector2(5, 5), Vector3(18, 0, 1), 0)])
	var disc_area := PI * 18.0 * 18.0
	_check(_near(TurretRanges.area_of(disc_q), disc_area, 0.01),
		"turret_ranges union_rows: 360-deg disc area parity (%.2f vs %.2f)" % [TurretRanges.area_of(disc_q), disc_area])

	var ann_q: PackedVector2Array = TurretRanges.union_rows([TurretRanges.ring(Vector2.ZERO, Vector3(30, 6, 1), 0)])
	var ann_area := PI * (900.0 - 36.0)
	_check(_near(TurretRanges.area_of(ann_q), ann_area, 0.015),
		"turret_ranges union_rows: 360-deg annulus parity (%.2f vs %.2f)" % [TurretRanges.area_of(ann_q), ann_area])

	for dir in [0, 4, 8, 12]:
		var sec_q: PackedVector2Array = TurretRanges.union_rows([TurretRanges.ring(Vector2(3, -2), Vector3(24, 5, 0.25), dir)])
		var sec_expect := PI * (576.0 - 25.0) * 0.25
		_check(_near(TurretRanges.area_of(sec_q), sec_expect, 0.02),
			"turret_ranges union_rows: directional dir=%d quarter-turn parity (%.2f vs %.2f)" % [dir, TurretRanges.area_of(sec_q), sec_expect])

	var wide_q: PackedVector2Array = TurretRanges.union_rows([TurretRanges.ring(Vector2.ZERO, Vector3(20, 0, 0.75), 0)])
	_check(_near(TurretRanges.area_of(wide_q), PI * 300.0, 0.02),
		"turret_ranges union_rows: wide 3/4 turn parity (%.2f vs %.2f)" % [TurretRanges.area_of(wide_q), PI * 300.0])

	var mesh_flat: Array = nat.call("build_trapezoid_mesh", disc_q, 0.02, TurretRanges.FAR, TurretRanges.FILL)
	var mesh_hills: Array = nat.call("build_trapezoid_mesh", disc_q, 0.04, 2.0, TurretRanges.FILL)
	var vf: PackedVector3Array = mesh_flat[Mesh.ARRAY_VERTEX]
	var vh: PackedVector3Array = mesh_hills[Mesh.ARRAY_VERTEX]
	_check(vf.size() == (disc_q.size() / 4) * 6 and vh.size() > vf.size() and is_equal_approx(vh[0].y, 0.04),
		"build_trapezoid_mesh: flat (%d verts) and hill-subdivided (%d verts) valid" % [vf.size(), vh.size()])

	# Benchmark: 48 overlapping rings (mix of 360-deg and directional).
	var rings_48: Array = []
	for i in 48:
		var c := Vector2((i % 8) * 7.0, (i / 8) * 7.0)
		var turn := 1.0 if i % 3 != 0 else 1.0 / 3.0
		rings_48.append(TurretRanges.ring(c, Vector3(22, 4 if i % 3 == 0 else 0, turn), (i * 2) % 16))
	var t0 := Time.get_ticks_usec()
	var u48: PackedVector2Array = TurretRanges.union_rows(rings_48, 2.0)
	var m48: Array = nat.call("build_trapezoid_mesh", u48, 0.02, 2.0, TurretRanges.FILL)
	var us := Time.get_ticks_usec() - t0
	var overlap := 0
	for i in range(0, u48.size(), 4):
		for j in range(i + 4, u48.size(), 4):
			if is_equal_approx(u48[i].y, u48[j].y) and u48[i].x < u48[j + 1].x - 0.001 and u48[j].x < u48[i + 1].x - 0.001:
				overlap += 1
	_check(overlap == 0 and not u48.is_empty() and not m48.is_empty(),
		"turret_ranges 48-ring union + mesh built in %.2f ms (%d trapezoids, %d verts, %d overlaps)" % [us / 1000.0, u48.size() / 4, (m48[Mesh.ARRAY_VERTEX] as PackedVector3Array).size(), overlap])


func _test_rail_planner() -> void:
	# Straight & curved & elevated paths.
	var straight: Array = RailPlanner.find_path(Vector2i(1, 0), 0, 0, Vector2(1, -16))
	_check(straight.size() == 8 and straight.all(func(p): return str(p["name"]) == "straight-rail" and p.has("pos") and p.has("dir")),
		"RailPlannerNative: straight path (%d pieces)" % straight.size())

	var curved: Array = RailPlanner.find_path(Vector2i(1, 0), 0, 0, Vector2(17, -20))
	_check(not curved.is_empty() and curved.any(func(p): return str(p["name"]).begins_with("curved"))
		and Vector2(curved[-1]["end"][0]).distance_to(Vector2(17, -20)) <= 1.2,
		"RailPlannerNative: curved path reaches goal (%d pieces)" % curved.size())

	var elev: Array = RailPlanner.find_path(Vector2i(1, 0), 0, 1, Vector2(1, -16))
	_check(elev.size() == 8 and elev.all(func(p): return str(p["name"]) == "elevated-straight-rail"),
		"RailPlannerNative: elevated path uses elevated-* names")

	# Obstacle avoidance via RailObstacles + set_obstacles.
	var w := FakeWorld.new()
	w.rec_class = WorldMirror.get("Rec")
	w.protos.add_entities([
		[1, "straight-rail", "straight-rail", -1, -1, 1, 1, 0, 0, 0, 2, 2],
		[2, "tree-01", "tree", -0.9, -2.2, 0.9, 0.6, 0, 0, 0, 1, 1],
		[3, "stone-furnace", "furnace", -1, -1, 1, 1, 0, 0, 0, 2, 2],
	])
	w.protos.add_tiles([[1, "grass-1", 60, 90, 30], [2, "water", 50, 80, 120]])
	for cy in range(-3, 1):
		for cx in range(-1, 2):
			w.chunk(Vector2i(cx, cy))
	w.add("tree-01", Vector2(1.5, -9.5))
	w.add("stone-furnace", Vector2(1, -22))
	w.water(Vector2i(0, -34))
	w.water(Vector2i(1, -34))
	var ob: RefCounted = RailObstacles.new(w)
	ob.begin()

	var t0 := Time.get_ticks_usec()
	var avoid_path: Array = RailPlanner.find_path(Vector2i(1, 0), 0, 0, Vector2(1, -44), ob)
	var avoid_ms := (Time.get_ticks_usec() - t0) / 1000.0
	var hits := 0
	for p: Dictionary in avoid_path:
		var at: Array = p["ext"]
		for off: Vector2i in RailObstacles.tiles_of(int(at[1]), int(at[2]), RailPlanner.data()["ext"][str(at[1])][int(at[2])]):
			if ob.blocked(Vector2i(at[0]) + off):
				hits += 1
	_check(not avoid_path.is_empty() and hits == 0 and Vector2(avoid_path[-1]["end"][0]).distance_to(Vector2(1, -44)) <= 1.2,
		"RailPlannerNative: RailObstacles path avoids tree+furnace+water (%d pieces, %d hits, %.2f ms)" % [avoid_path.size(), hits, avoid_ms])

	_check(RailPlanner.find_path(Vector2i(1, 0), 0, 0, Vector2(1.0, -22.0), ob).is_empty(),
		"RailPlannerNative: goal on blocked furnace returns []")

	# Elevated ignores ground obstacles.
	var elev_ob: Array = RailPlanner.find_path(Vector2i(1, 0), 0, 1, Vector2(1, -44), ob)
	_check(elev_ob.size() == 22 and elev_ob.all(func(p): return str(p["name"]) == "elevated-straight-rail"),
		"RailPlannerNative: elevated ignores ground obstacles")

	# Mock avoid object callback fallback.
	var mock := MockAvoid.new(Rect2i(-1, -12, 4, 4))
	var mock_path: Array = RailPlanner.find_path(Vector2i(1, 0), 0, 0, Vector2(1, -24), mock)
	_check(not mock_path.is_empty() and mock.blocked_calls > 0 and mock.piece_calls > 0,
		"RailPlannerNative: custom mock avoid uses callback fallback (%d blocked, %d piece_blocked calls)" % [mock.blocked_calls, mock.piece_calls])

	# Benchmark: 100-tile curved plain path + warm-cache avoidance search.
	var t_plain := Time.get_ticks_usec()
	var long_plain: Array = RailPlanner.find_path(Vector2i(1, 0), 0, 0, Vector2(65, -75))
	var plain_ms := (Time.get_ticks_usec() - t_plain) / 1000.0
	var t_warm := Time.get_ticks_usec()
	var warm_path: Array = RailPlanner.find_path(Vector2i(1, 0), 0, 0, Vector2(2, -44), ob)
	var warm_ms := (Time.get_ticks_usec() - t_warm) / 1000.0
	_check(not long_plain.is_empty() and not warm_path.is_empty(),
		"RailPlannerNative bench: 100-tile curved %.2f ms (%d pcs), avoid cold %.2f ms, warm %.2f ms" % [plain_ms, long_plain.size(), avoid_ms, warm_ms])
