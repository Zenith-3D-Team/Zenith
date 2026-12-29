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
	_test_lookahead_rollback_parity(hot)
	_test_warm_evictions_parity(hot)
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

	# compute_lookahead_lead: legacy (walk_mode=false) parity vs walk_mode=true + hysteresis + collar invariant
	_check(hot.compute_lookahead_lead(Vector2(0.0, 0.0), 10, false, false) == Vector2i.ZERO,
		"compute_lookahead_lead legacy 0 tiles/s -> ZERO")
	_check(hot.compute_lookahead_lead(Vector2(9.0, 0.0), 10, false, false) == Vector2i.ZERO,
		"compute_lookahead_lead legacy 9 tiles/s -> ZERO")
	_check(hot.compute_lookahead_lead(Vector2(9.0, 0.0), 10, false, true) == Vector2i.ZERO,
		"compute_lookahead_lead legacy 9 tiles/s ignores prev_active=true -> ZERO")
	_check(hot.compute_lookahead_lead(Vector2(12.0, 0.0), 10, false, true) == Vector2i.ZERO,
		"compute_lookahead_lead legacy 12 tiles/s ignores prev_active=true -> ZERO")
	_check(hot.compute_lookahead_lead(Vector2(12.1, 0.0), 10, false, false) == Vector2i(3, 0),
		"compute_lookahead_lead legacy 12.1 tiles/s -> (3, 0)")
	_check(hot.compute_lookahead_lead(Vector2(15.0, 0.0), 10, false, false) == Vector2i(3, 0),
		"compute_lookahead_lead legacy 15 tiles/s -> (3, 0)")
	_check(hot.compute_lookahead_lead(Vector2(40.0, 0.0), 4, false, false) == Vector2i(2, 0),
		"compute_lookahead_lead legacy radius=4 clamps to radius/2=(2, 0)")
	_check(hot.compute_lookahead_lead(Vector2(40.0, 0.0), 2, false, false) == Vector2i.ZERO,
		"compute_lookahead_lead legacy radius<3 -> ZERO")
	# Exact legacy formula parity across radii and directions for speed > 12
	var leg_lead_ok := true
	for r: int in [0, 1, 2, 3, 4, 8, 12, 16]:
		for s in 8:
			var sv_l: Vector2i = hot.sector_vector(s, 8)
			var dir_l := Vector2(float(sv_l.x), float(sv_l.y)).normalized()
			var got_l: Vector2i = hot.compute_lookahead_lead(dir_l * 15.0, r, false, true)
			var exp_l := Vector2i.ZERO
			if r >= 3:
				var steps_l: int = mini(3, maxi(1, r / 2))
				exp_l = Vector2i(roundi(dir_l.x * float(steps_l)), roundi(dir_l.y * float(steps_l)))
			if got_l != exp_l:
				leg_lead_ok = false
				break
	_check(leg_lead_ok, "compute_lookahead_lead legacy matches main formula across radii 0..16 & 8 directions")

	_check(hot.compute_lookahead_lead(Vector2(0.0, 0.0), 10, true, false) == Vector2i.ZERO,
		"compute_lookahead_lead walk 0 tiles/s -> ZERO")
	_check(hot.compute_lookahead_lead(Vector2(4.0, 0.0), 10, true, false) == Vector2i.ZERO,
		"compute_lookahead_lead walk 4.0 tiles/s (inactive) -> ZERO")
	_check(hot.compute_lookahead_lead(Vector2(4.0, 0.0), 10, true, true) == Vector2i.ZERO,
		"compute_lookahead_lead walk 4.0 tiles/s (active) disengages below 4.5 -> ZERO")
	_check(hot.compute_lookahead_lead(Vector2(4.4, 0.0), 10, true, true) == Vector2i.ZERO,
		"compute_lookahead_lead walk 4.4 tiles/s (active) disengages below 4.5 -> ZERO")
	_check(hot.compute_lookahead_lead(Vector2(5.0, 0.0), 10, true, false) == Vector2i.ZERO,
		"compute_lookahead_lead walk 5.0 tiles/s hysteresis stays off when prev_active=false")
	_check(hot.compute_lookahead_lead(Vector2(5.0, 0.0), 10, true, true) == Vector2i(1, 0),
		"compute_lookahead_lead walk 5.0 tiles/s hysteresis stays on when prev_active=true")
	_check(hot.compute_lookahead_lead(Vector2(4.5, 0.0), 10, true, true) == Vector2i(1, 0),
		"compute_lookahead_lead walk 4.5 tiles/s hysteresis holds at floor")
	_check(hot.compute_lookahead_lead(Vector2(5.5, 0.0), 10, true, false) == Vector2i(1, 0),
		"compute_lookahead_lead walk 5.5 tiles/s engages -> (1, 0)")
	var walk9: Vector2i = hot.compute_lookahead_lead(Vector2(9.0, 0.0), 10, true, true)
	_check(walk9.x >= 1 and walk9.x <= 2 and walk9.y == 0,
		"compute_lookahead_lead walk 9.0 tiles/s -> 1..2 chunks east (%s)" % [walk9])
	_check(hot.compute_lookahead_lead(Vector2(9.0, 0.0), 3, true, true) == Vector2i(1, 0),
		"compute_lookahead_lead walk 9.0 tiles/s radius=3 clamps to min(2, radius/2)=(1, 0)")
	_check(hot.compute_lookahead_lead(Vector2(9.0, 0.0), 2, true, true) == Vector2i.ZERO
		and hot.compute_lookahead_lead(Vector2(9.0, 0.0), 1, true, true) == Vector2i.ZERO
		and hot.compute_lookahead_lead(Vector2(9.0, 0.0), 0, true, true) == Vector2i.ZERO
		and hot.compute_lookahead_lead(Vector2(9.0, 0.0), -3, true, true) == Vector2i.ZERO,
		"compute_lookahead_lead walk radius<3 (-3,0,1,2) -> ZERO")
	var fast15: Vector2i = hot.compute_lookahead_lead(Vector2(15.0, 0.0), 10, true, true)
	var fast40: Vector2i = hot.compute_lookahead_lead(Vector2(40.0, 0.0), 10, true, true)
	_check(fast15.x >= 2 and fast15.x <= 3 and fast15.y == 0 and fast40 == Vector2i(3, 0),
		"compute_lookahead_lead walk ramps to flight: 15=%s, 40=%s" % [fast15, fast40])
	# Diagonal running at walk & flight speeds
	var diag_se9: Vector2i = hot.compute_lookahead_lead(Vector2(1.0, 1.0).normalized() * 9.0, 10, true, true)
	var diag_nw9: Vector2i = hot.compute_lookahead_lead(Vector2(-1.0, -1.0).normalized() * 9.0, 10, true, true)
	var diag_se40: Vector2i = hot.compute_lookahead_lead(Vector2(1.0, 1.0).normalized() * 40.0, 10, true, true)
	_check(diag_se9 == Vector2i(1, 1) and diag_nw9 == Vector2i(-1, -1) and diag_se40 == Vector2i(2, 2),
		"compute_lookahead_lead diagonal: se9=%s nw9=%s se40=%s" % [diag_se9, diag_nw9, diag_se40])

	# compute_sector_bias: legacy vs walk_mode + hysteresis + lookahead_on=false
	var b_leg_still: Vector2 = hot.compute_sector_bias(Vector2(3.0, 0.0), true, false, true, 3.0)
	var b_leg9: Vector2 = hot.compute_sector_bias(Vector2(9.0, 0.0), true, false, true, 3.0)
	var b_leg12: Vector2 = hot.compute_sector_bias(Vector2(12.0, 0.0), true, false, true, 3.0)
	var b_leg15: Vector2 = hot.compute_sector_bias(Vector2(15.0, 0.0), true, false, false, 3.0)
	var b_off20: Vector2 = hot.compute_sector_bias(Vector2(20.0, 0.0), false, true, true, 3.0)
	var b_walk9: Vector2 = hot.compute_sector_bias(Vector2(9.0, 0.0), true, true, true, 3.0)
	var b_walk55: Vector2 = hot.compute_sector_bias(Vector2(5.5, 0.0), true, true, false, 3.0)
	var b_walk50_on: Vector2 = hot.compute_sector_bias(Vector2(5.0, 0.0), true, true, true, 3.0)
	var b_walk50_off: Vector2 = hot.compute_sector_bias(Vector2(5.0, 0.0), true, true, false, 3.0)
	var b_walk44_on: Vector2 = hot.compute_sector_bias(Vector2(4.4, 0.0), true, true, true, 3.0)
	_check(b_leg_still == Vector2.ZERO and is_equal_approx(b_leg9.length(), 1.0)
		and is_equal_approx(b_leg12.length(), 1.0) and is_equal_approx(b_leg15.length(), 2.5)
		and is_equal_approx(b_off20.length(), 1.0),
		"compute_sector_bias legacy/off weights: 3->%.2f, 9->%.2f, 12->%.2f, 15->%.2f, off20->%.2f" % [
			b_leg_still.length(), b_leg9.length(), b_leg12.length(), b_leg15.length(), b_off20.length()])
	_check(b_walk55.length() >= 1.79 and is_equal_approx(b_walk9.length(), 2.5)
		and b_walk50_on.length() >= 1.79 and is_equal_approx(b_walk50_off.length(), 1.0)
		and is_equal_approx(b_walk44_on.length(), 1.0),
		"compute_sector_bias walk hysteresis: 5.5->%.2f, 5.0(on)->%.2f, 4.4(on)->%.2f, 5.0(off)->%.2f, 9.0->%.2f" % [
			b_walk55.length(), b_walk50_on.length(), b_walk44_on.length(), b_walk50_off.length(), b_walk9.length()])

	# JOIN_RINGS (=2) collar safety invariant & exact full-array parity between
	# WorldBridgeHotNative::prio_order_packed and WorldStoreNative::sub_prio_order across
	# ALL radii (0, 1, 2, 3, 4, 8, 12, 16), ALL directions (-1 + 8 compass/diagonal), and ALL speeds (0..100, NaN, INF).
	var store_nat: Object = ClassDB.instantiate(&"WorldStoreNative") if ClassDB.class_exists(&"WorldStoreNative") else null
	var collar_ok := true
	var focus_first_ok := true
	var store_full_parity_ok := true
	var parity_fail_msg := ""
	var collar_fail_msg := ""
	var test_radii: Array[int] = [0, 1, 2, 3, 4, 8, 12, 16]
	var test_speeds: Array[float] = [0.0, 4.4, 5.5, 9.0, 12.0, 15.0, 40.0, 100.0, NAN, INF, -INF]
	for r: int in test_radii:
		var side_r: int = r * 2 + 1
		var expected_len: int = side_r * side_r * 2
		var collar_side: int = mini(side_r, 5)
		var collar_expected: int = collar_side * collar_side
		for s: int in [-1, 0, 1, 2, 3, 4, 5, 6, 7]:
			var sv: Vector2i = hot.sector_vector(s, 8) if s >= 0 else Vector2i(256, 0)
			var lead_dir := Vector2(float(sv.x), float(sv.y)).normalized()
			for spd: float in test_speeds:
				var vel_s := Vector2(spd, 0.0) if (is_nan(spd) or is_inf(spd)) else (lead_dir * spd)
				var lv: Vector2i = hot.compute_lookahead_lead(vel_s, r, true, false)
				var po: PackedInt32Array = hot.prio_order_packed(r, s, lv, 8, 3)
				if po.size() != expected_len or po[0] != 0 or po[1] != 0:
					focus_first_ok = false
					collar_fail_msg = "r=%d s=%d spd=%s lv=%s size=%d first=(%d,%d)" % [r, s, str(spd), str(lv), po.size(), po[0] if po.size() >= 2 else -99, po[1] if po.size() >= 2 else -99]
					break
				# Whenever lookahead is active (lv != ZERO), or r <= 2, or s == -1, ALL JOIN_RINGS chunks MUST precede every outer chunk.
				if lv != Vector2i.ZERO or r <= 2 or s < 0:
					var collar_seen := 0
					for k in collar_expected:
						var ox: int = po[k * 2]
						var oy: int = po[k * 2 + 1]
						if maxi(absi(ox), absi(oy)) <= 2:
							collar_seen += 1
					if collar_seen != collar_expected:
						collar_ok = false
						collar_fail_msg = "r=%d s=%d spd=%s lv=%s collar=%d/%d" % [r, s, str(spd), str(lv), collar_seen, collar_expected]
						break
				if store_nat != null:
					var sp: PackedInt32Array = store_nat.call("sub_prio_order", r, s, lv)
					if sp != po:
						store_full_parity_ok = false
						parity_fail_msg = "r=%d s=%d lv=%s po.size=%d sp.size=%d" % [r, s, str(lv), po.size(), sp.size()]
						break
			if not focus_first_ok or not collar_ok or not store_full_parity_ok:
				break
		if not focus_first_ok or not collar_ok or not store_full_parity_ok:
			break
	_check(focus_first_ok, "prio_order_packed keeps focus (0,0) rank 0 across all radii 0..16, sectors -1..7 & speeds 0..100/NaN/INF (%s)" % collar_fail_msg)
	_check(collar_ok, "prio_order_packed keeps all JOIN_RINGS collar chunks strictly ahead of outer chunks across all radii 0..16, directions & active speeds (%s)" % collar_fail_msg)
	_check(store_full_parity_ok, "WorldStoreNative::sub_prio_order has 100%% full-array parity with WorldBridgeHotNative::prio_order_packed (%s)" % parity_fail_msg)

	var r_ahead: int = int(hot.distance_along_lead(Vector2i(3, 0), Vector2i(256, 0), Vector2i(2, 0), 3))
	var r_side: int = int(hot.distance_along_lead(Vector2i(0, 3), Vector2i(256, 0), Vector2i(2, 0), 3))
	var r_behind: int = int(hot.distance_along_lead(Vector2i(-3, 0), Vector2i(256, 0), Vector2i(2, 0), 3))
	var r_collar_back: int = int(hot.distance_along_lead(Vector2i(-2, -2), Vector2i(256, 0), Vector2i(2, 0), 3))
	_check(r_collar_back < r_ahead and r_ahead < r_side and r_side < r_behind,
		"distance_along_lead keeps collar (%d) < ahead (%d) < side (%d) < behind (%d)" % [r_collar_back, r_ahead, r_side, r_behind])

	var cs_lead := [Vector2i(-3, 0), Vector2i(0, 3), Vector2i(3, 0), Vector2i(-2, -2), Vector2i(0, 0)]
	var ranked_lead: Array = hot.rank_order_chunks(cs_lead, Vector2i.ZERO, Vector2i(256, 0), {}, {}, {}, false, 3, Vector2i(2, 0))
	_check(ranked_lead == [Vector2i(0, 0), Vector2i(-2, -2), Vector2i(3, 0), Vector2i(0, 3), Vector2i(-3, 0)],
		"rank_order_chunks with lead orders focus, collar, ahead, side, behind: %s" % [ranked_lead])

	# Hidden chunk inside immediate lead pocket (±1 around lead) skips behind-cull deferral,
	# while immediate out-of-pocket neighbors and distant hidden chunks stay deferred (south & east).
	var hid_lead := {Vector2i(3, 0): true, Vector2i(-5, 0): true}
	var br_hid_ahead: int = int(hot.chunk_build_rank(Vector2i(3, 0), Vector2i(256, 0), Vector2i(2, 0), true, 3))
	var br_hid_far: int = int(hot.chunk_build_rank(Vector2i(-5, 0), Vector2i(256, 0), Vector2i(2, 0), true, 3))
	var br_hid_legacy: int = int(hot.chunk_build_rank(Vector2i(3, 0), Vector2i(256, 0), Vector2i.ZERO, true, 3))
	_check(br_hid_ahead < (1 << 30) and br_hid_far >= (1 << 30) and br_hid_legacy >= (1 << 30),
		"chunk_build_rank builds hidden lead-pocket chunk (%d) ahead while deferring distant hidden (%d) and legacy hidden (%d)" % [
			br_hid_ahead, br_hid_far, br_hid_legacy])
	var south_pocket_ok := true
	for dy_p in range(-1, 6):
		for dx_p in range(-3, 4):
			var d_p := Vector2i(dx_p, dy_p)
			var rk_p: int = int(hot.chunk_build_rank(d_p, Vector2i(0, 256), Vector2i(0, 2), true, 3))
			var in_p := maxi(absi(dx_p - 0), absi(dy_p - 2)) <= 1
			if in_p and rk_p >= (1 << 30):
				south_pocket_ok = false
			elif not in_p and rk_p < (1 << 30):
				south_pocket_ok = false
	_check(south_pocket_ok, "chunk_build_rank exempts exact ±1 south lead pocket (0,2) from behind-cull deferral and keeps every other hidden chunk deferred")
	var ranked_hid: Array = hot.rank_order_chunks([Vector2i(-5, 0), Vector2i(0, 3), Vector2i(3, 0)],
		Vector2i.ZERO, Vector2i(256, 0), {}, {}, hid_lead, false, 3, Vector2i(2, 0))
	_check(ranked_hid == [Vector2i(3, 0), Vector2i(0, 3), Vector2i(-5, 0)],
		"rank_order_chunks builds hidden lead-pocket (3,0) ahead of side (0,3) and defers hidden (-5,0): %s" % [ranked_hid])


static func _unpack_v2i(packed: PackedInt32Array) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	out.resize(packed.size() / 2)
	for i in range(0, packed.size(), 2):
		out[i / 2] = Vector2i(packed[i], packed[i + 1])
	return out


static func _legacy_warm_evictions(warm: Dictionary, sq_center: Vector2i, sq_radius: int,
		max_rings: int, limit: int, hidden_maps: Array, chunks_map: Variant, shrink_low_mem: bool) -> Array[Vector2i]:
	var evicted: Array[Vector2i] = []
	var survivors := {}
	var has_chunks := chunks_map is Dictionary
	var cmap: Dictionary = chunks_map if has_chunks else {}
	for kv: Variant in warm.keys():
		if not (kv is Vector2i):
			continue
		var c: Vector2i = kv
		var past := maxi(absi(c.x - sq_center.x), absi(c.y - sq_center.y)) - sq_radius
		if (max_rings >= 0 and past > max_rings) or (has_chunks and not cmap.has(c)):
			evicted.append(c)
		else:
			survivors[c] = int(warm[c])
	var eff_limit := maxi(0, limit)
	if shrink_low_mem:
		eff_limit = mini(eff_limit, int(survivors.size() * 0.75))
	if survivors.size() <= eff_limit:
		return evicted
	var is_hidden := func(c: Vector2i) -> bool:
		for m: Variant in hidden_maps:
			if m is Dictionary and (m as Dictionary).has(c):
				return true
		return false
	var order: Array = survivors.keys()
	var first_out := func(a: Vector2i, b: Vector2i) -> bool:
		var ha: bool = is_hidden.call(a)
		var hb: bool = is_hidden.call(b)
		if ha != hb:
			return ha
		var ta := int(survivors[a])
		var tb := int(survivors[b])
		if ta != tb:
			return ta < tb
		if a.x != b.x:
			return a.x < b.x
		return a.y < b.y
	order.sort_custom(first_out)
	for i in survivors.size() - eff_limit:
		evicted.append(order[i] as Vector2i)
	return evicted


func _base_legacy_lead_order(radius: int, sector: int, lead: Vector2i, hot: RefCounted) -> Array:
	var fv: Vector2i = hot.sector_vector(sector, 8) if sector >= 0 else Vector2i.ZERO
	var items: Array = []
	var idx := 0
	for dy in range(-radius, radius + 1):
		for dx in range(-radius, radius + 1):
			var rk: int
			if lead != Vector2i.ZERO:
				var lsq := dx * dx + dy * dy
				rk = lsq if lsq <= 4 else (4 + int(hot.distance_along(Vector2i(dx - lead.x, dy - lead.y), fv, 3)))
			else:
				rk = int(hot.distance_along(Vector2i(dx, dy), fv, 3))
			items.append([rk, idx, Vector2i(dx, dy)])
			idx += 1
	items.sort()
	var out: Array = []
	for it: Array in items:
		out.append(it[2])
	return out


func _test_lookahead_rollback_parity(hot: RefCounted) -> void:
	# Exact base (3359b6087) rollback parity for --stream-lookahead-walk=off:
	# radius=6, sector=0, fast velocity > 12 tiles/s -> lead=(3,0).
	var lead: Vector2i = hot.compute_lookahead_lead(Vector2(20.0, 0.0), 6, false, false)
	_check(lead == Vector2i(3, 0), "walk_mode=false fast >12 tiles/s gives lead (3,0), got %s" % [lead])
	var ref_ord := _base_legacy_lead_order(6, 0, lead, hot)
	var hot_off: PackedInt32Array = hot.prio_order_packed(6, 0, lead, 8, 3, false)
	var hot_on: PackedInt32Array = hot.prio_order_packed(6, 0, lead, 8, 3, true)
	var full_ok := hot_off.size() / 2 == ref_ord.size()
	var first_batch_ok := full_ok
	for i in ref_ord.size():
		var e: Vector2i = ref_ord[i]
		if hot_off[i * 2] != e.x or hot_off[i * 2 + 1] != e.y:
			full_ok = false
			if i < 20:
				first_batch_ok = false
			break
	_check(first_batch_ok, "prio_order_packed(walk_mode=false) matches base 3359b6087 first limited batch (20 chunks) for r=6, sector=0, lead=(3,0)")
	_check(full_ok, "prio_order_packed(walk_mode=false) matches base 3359b6087 full ordered list for r=6, sector=0, lead=(3,0)")
	_check(hot_off != hot_on, "prio_order_packed walk_mode=false and walk_mode=true produce distinct orders for r=6, sector=0, lead=(3,0)")

	var store_ok := false
	var store_cache_ok := false
	if ClassDB.class_exists(&"WorldStoreNative"):
		var store_nat: RefCounted = ClassDB.instantiate(&"WorldStoreNative")
		var sp_on_1: PackedInt32Array = store_nat.sub_prio_order(6, 0, lead, true)
		var sp_off: PackedInt32Array = store_nat.sub_prio_order(6, 0, lead, false)
		var sp_on_2: PackedInt32Array = store_nat.sub_prio_order(6, 0, lead, true)
		store_ok = (sp_off == hot_off)
		store_cache_ok = (sp_on_1 == hot_on and sp_on_2 == hot_on and sp_off != sp_on_1)
	_check(store_ok, "WorldStoreNative.sub_prio_order(walk_mode=false) matches base 3359b6087 full ordered list & first batch")
	_check(store_cache_ok, "WorldStoreNative.prio_cache_ isolates walk_mode=true vs walk_mode=false cache keys")

	var orig_walk: bool = bool(WorldMirror.get("stream_lookahead_walk"))
	var gd_on_1: Array = WorldMirror.prio_order_lead(6, 0, lead, true)
	var gd_off: Array = WorldMirror.prio_order_lead(6, 0, lead, false)
	var gd_on_2: Array = WorldMirror.prio_order_lead(6, 0, lead, true)
	WorldMirror.stream_lookahead_walk = false
	var gd_default_off: Array = WorldMirror.prio_order_lead(6, 0, lead)
	WorldMirror.stream_lookahead_walk = orig_walk
	_check(gd_off == ref_ord and gd_default_off == ref_ord and gd_on_1 == gd_on_2 and gd_off != gd_on_1,
		"WorldMirror.prio_order_lead isolates walk_mode cache keys and matches base 3359b6087 when walk_mode=false")


func _test_warm_evictions_parity(hot: RefCounted) -> void:
	# 1. Empty warm dictionary
	var empty_res: PackedInt32Array = hot.select_warm_evictions({}, Vector2i.ZERO, 6, 6, 1000, [])
	_check(empty_res.is_empty(), "select_warm_evictions: empty input returns empty")

	# 2. Under cap and within rings -> 0 evictions
	var under := {
		Vector2i(7, 0): 100,
		Vector2i(12, 0): 200,  # past == 6 == max_rings (boundary kept)
		Vector2i(-12, 5): 300,
	}
	var under_res: PackedInt32Array = hot.select_warm_evictions(under, Vector2i.ZERO, 6, 6, 10, [])
	_check(under_res.is_empty(), "select_warm_evictions: under-cap and <= max_rings evicts nothing")

	# 3. Over-ring & missing-from-chunks evicted first, before excess limit
	var over := {
		Vector2i(13, 0): 999,   # past == 7 > 6 (over ring)
		Vector2i(8, 0): 100,    # missing from chunks_map
		Vector2i(9, 0): 200,    # survivor, older
		Vector2i(10, 0): 300,   # survivor, newer
	}
	var chunks_map := {
		Vector2i(13, 0): true,
		Vector2i(9, 0): true,
		Vector2i(10, 0): true,
	}
	var got_over := _unpack_v2i(hot.select_warm_evictions(over, Vector2i.ZERO, 6, 6, 1, [], chunks_map, false))
	var exp_over := _legacy_warm_evictions(over, Vector2i.ZERO, 6, 6, 1, [], chunks_map, false)
	_check(got_over == exp_over and got_over == [Vector2i(13, 0), Vector2i(8, 0), Vector2i(9, 0)],
		"select_warm_evictions: over-ring & missing chunks evicted first, then oldest survivor: %s" % [got_over])

	# 4. Hidden across all 3 behind_cull maps (_hidden, _to_hide, _to_show) evicted before visible, oldest first
	var mixed := {
		Vector2i(7, 0): 10,   # visible, oldest
		Vector2i(7, 1): 500,  # in _hidden, newest
		Vector2i(7, 2): 200,  # in _to_hide
		Vector2i(7, 3): 300,  # in _to_show
		Vector2i(7, 4): 20,   # visible
	}
	var h_maps := [{Vector2i(7, 1): true}, {Vector2i(7, 2): true}, {Vector2i(7, 3): true}]
	var got_mixed := _unpack_v2i(hot.select_warm_evictions(mixed, Vector2i.ZERO, 6, 6, 1, h_maps))
	var exp_mixed := _legacy_warm_evictions(mixed, Vector2i.ZERO, 6, 6, 1, h_maps, null, false)
	_check(got_mixed == exp_mixed and got_mixed == [Vector2i(7, 2), Vector2i(7, 3), Vector2i(7, 1), Vector2i(7, 0)],
		"select_warm_evictions: hidden (_hidden/_to_hide/_to_show) before visible, oldest first: %s" % [got_mixed])

	# 5. Deterministic (c.x, c.y) tie-break on equal (hidden, leave_msec)
	var ties := {
		Vector2i(8, 3): 400,
		Vector2i(7, 5): 400,
		Vector2i(7, 2): 400,
		Vector2i(9, -1): 400,
		Vector2i(7, -4): 400,
	}
	var got_ties := _unpack_v2i(hot.select_warm_evictions(ties, Vector2i.ZERO, 6, 6, 2, []))
	_check(got_ties == [Vector2i(7, -4), Vector2i(7, 2), Vector2i(7, 5)],
		"select_warm_evictions: deterministic (c.x, c.y) tie-break on equal timestamp: %s" % [got_ties])

	# 6. shrink_low_mem applies int(survivors.size() * 0.75) AFTER over-ring/missing removal
	var mem_warm := {}
	var mem_chunks := {}
	for i in 12:
		var c := Vector2i(7, i - 6)  # past <= 6
		mem_warm[c] = 1000 + i * 10
		mem_chunks[c] = true
	for i in 4:
		var c := Vector2i(20, i)  # past == 14 > 6 (over ring)
		mem_warm[c] = 500 + i
		mem_chunks[c] = true
	# 12 survivors -> int(12 * 0.75) == 9 kept -> 3 excess evicted + 4 over-ring = 7 total evicted
	var got_mem := _unpack_v2i(hot.select_warm_evictions(mem_warm, Vector2i.ZERO, 6, 6, 1000, [], mem_chunks, true))
	var exp_mem := _legacy_warm_evictions(mem_warm, Vector2i.ZERO, 6, 6, 1000, [], mem_chunks, true)
	_check(got_mem == exp_mem and got_mem.size() == 7,
		"select_warm_evictions: low_mem shrinks to 75%% of post-ring survivors (%d == 7)" % got_mem.size())

	# 7. Large warm set (1,500 chunks) parity against legacy GDScript reference
	var rng := RandomNumberGenerator.new()
	rng.seed = 20260206
	var big_warm := {}
	var big_chunks := {}
	var big_h0 := {}
	var big_h1 := {}
	var big_h2 := {}
	var big_center := Vector2i(40, -25)
	for i in 1500:
		var rx := rng.randi_range(-20, 20)
		var ry := rng.randi_range(-20, 20)
		var c := big_center + Vector2i(rx, ry)
		if big_warm.has(c):
			continue
		# Include deliberate timestamp ties (~20% buckets)
		big_warm[c] = rng.randi_range(0, 600) * 5
		if rng.randf() > 0.04:
			big_chunks[c] = true
		var hr := rng.randf()
		if hr < 0.25:
			big_h0[c] = true
		elif hr < 0.30:
			big_h1[c] = true
		elif hr < 0.35:
			big_h2[c] = true
	var got_big := _unpack_v2i(hot.select_warm_evictions(big_warm, big_center, 10, 6, 400, [big_h0, big_h1, big_h2], big_chunks, false))
	var exp_big := _legacy_warm_evictions(big_warm, big_center, 10, 6, 400, [big_h0, big_h1, big_h2], big_chunks, false)
	_check(got_big == exp_big and got_big.size() > 100,
		"select_warm_evictions: large warm set (%d entries, %d evicted) matches legacy reference bit-for-bit" % [big_warm.size(), got_big.size()])

	# 8. Edge cases: limit <= 0 evicts all, empty chunks_map evicts all, negative max_rings skips ring cutoff
	var got_zero := _unpack_v2i(hot.select_warm_evictions(ties, Vector2i.ZERO, 6, 6, 0, []))
	_check(got_zero.size() == ties.size() and got_zero[0] == Vector2i(7, -4),
		"select_warm_evictions: limit=0 evicts all survivors in deterministic order")
	var got_empty_chunks := _unpack_v2i(hot.select_warm_evictions(under, Vector2i.ZERO, 6, 6, 10, [], {}, false))
	_check(got_empty_chunks.size() == under.size(),
		"select_warm_evictions: empty chunks_map evicts all entries")
	var got_unbounded := _unpack_v2i(hot.select_warm_evictions({Vector2i(500, 0): 10}, Vector2i.ZERO, 6, -1, 10, []))
	_check(got_unbounded.is_empty(),
		"select_warm_evictions: negative max_rings disables ring distance cutoff")

	# 9. End-to-end WorldMirror._cap_warm() integration with behind_cull._hidden/_to_hide/_to_show
	var w: Node = WorldMirror.new()
	w.set_process(false)
	root.add_child(w)
	w.hold_min_free = 0
	w._sq_center = Vector2i.ZERO
	w._sq_radius = 6
	w.view_radius = 6
	var ChunkViewScript: Script = load("res://scripts/world/chunk_view.gd")
	for cc: Vector2i in [Vector2i(14, 0), Vector2i(7, 0), Vector2i(7, 1), Vector2i(7, 2)]:
		var cv: Node = ChunkViewScript.new()
		cv.coord = cc
		cv.loaded = true
		w.chunks[cc] = cv
		w.add_child(cv)
	w._warm[Vector2i(14, 0)] = 900  # over ring (past=8 > 6)
	w._warm[Vector2i(7, 0)] = 100   # visible, older
	w._warm[Vector2i(7, 1)] = 500   # hidden (_to_hide), newer
	w._warm[Vector2i(7, 2)] = 200   # visible, newer
	w.behind_cull._to_hide[Vector2i(7, 1)] = w.chunks[Vector2i(7, 1)]
	# Force warm cap to 1 via _held occupying HOLD_TOTAL - _wanted_size() - 1
	var pad_held: int = int(WorldMirror.HOLD_TOTAL) - int(w._wanted_size()) - 1
	for hi in pad_held:
		w._held[Vector2i(10000 + hi, 0)] = true
	w._cap_warm()
	_check(w._warm.size() == 1 and w._warm.has(Vector2i(7, 2)) and w.chunks.has(Vector2i(7, 2))
		and not w.chunks.has(Vector2i(14, 0)) and not w.chunks.has(Vector2i(7, 1)) and not w.chunks.has(Vector2i(7, 0)),
		"WorldMirror._cap_warm: evicts over-ring, behind_cull._to_hide, and oldest visible via C++")
	w.free()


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
	_check(hot.compute_lookahead_lead(Vector2(NAN, 0.0), 10, true, false) == Vector2i.ZERO, "compute_lookahead_lead guards NaN")
	_check(hot.compute_lookahead_lead(Vector2(INF, 0.0), 10, false, false) == Vector2i.ZERO, "compute_lookahead_lead guards INF")
	_check(hot.compute_sector_bias(Vector2(NAN, 1.0), true, true, false, 3.0) == Vector2.ZERO, "compute_sector_bias guards NaN vel")
	_check(hot.compute_sector_bias(Vector2(9.0, 0.0), true, true, false, NAN) == Vector2.ZERO, "compute_sector_bias guards NaN moving_speed")
