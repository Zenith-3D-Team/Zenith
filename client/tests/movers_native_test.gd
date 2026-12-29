extends SceneTree
## MoversNative (movers_native.cpp) verification on 5,000 random records of every kind
## (plain robots and creatures on the odd and even clocks, simulated robots on leg 1, leg 2, standing and
## orbiting, short and zero spans): positions against MoverRecords.position, write_xforms against
## MoverRecords.state (pos + yaw), any_active invariants, and _sim_grid_sweep against MoverRecords.position.
## Headless, no scene.
##
##   godot --headless --audio-driver Dummy --path client --log-file <abs> -s res://tests/movers_native_test.gd

const Movers := preload("res://scripts/world/movers.gd")
const MoverRecords := preload("res://scripts/world/mover_records.gd")
const RobotSwarm := preload("res://scripts/world/robot_swarm.gd")

const RECORDS := 5000
const ROBOTS := 300
const FRAMES := 600

var _fails := 0
var _rng := RandomNumberGenerator.new()


func _initialize() -> void:
	_rng.seed = 90210
	_run.call_deferred()


func _check(ok: bool, what: String) -> void:
	if not ok:
		_fails += 1
		if _fails <= 20:
			print("FAIL: ", what)


func _run() -> void:
	var nat := MoverRecords.native()
	if nat == null or not nat.has_method("positions"):
		print("movers_native_test: MoversNative.positions missing (DLL not rebuilt)")
		quit(1)
		return
	var recs := MoverRecords.new()
	recs.frame(1000.0, 60.0, 0.0)
	var slots := PackedInt32Array()
	for i in RECORDS:
		var s := recs.alloc()
		_randomize(recs, s, recs.tick)
		slots.push_back(s)
	for step in 6:
		var tick := 1000.0 + step * 37.3 + _rng.randf() * 5.0
		var rate: float = [60.0, 30.0, 0.5, 60.0, 120.0, 60.0][step]
		recs.frame(tick, rate, 0.016)
		_compare(nat, recs, slots, "step %d" % step)
	_sweep_parity()
	_test_store_and_epoch(nat)
	_test_mv_ingest()
	_test_mv_ingest_large_units()
	_test_robot_swarm_and_docking(nat)
	_test_robot_items_packing(nat)
	_test_creatures_packing(nat)
	_test_demolishers_packing()
	_test_combat_health_bars(nat)
	_test_health_pips(nat)
	_test_stickers(nat)
	print("movers_native_test: %d failures" % _fails)
	quit(1 if _fails > 0 else 0)


## Random record floats (MoverRecords' layout: A..D at 0-7, their ticks 8-11, flags 12, height 13, yaws
## 14/16/17, write tick 15, orbit 21-23, blend/lag 24-28), around `now`.
func _randomize(recs: MoverRecords, slot: int, now: float) -> void:
	var o := slot * MoverRecords.FLOATS
	var d := recs.data
	for k in MoverRecords.FLOATS:
		d[o + k] = _rng.randf_range(-50.0, 50.0)
	var kinds := [0, MoverRecords.ODD, MoverRecords.SIMULATED, MoverRecords.SIMULATED | MoverRecords.ODD,
		MoverRecords.SIMULATED | MoverRecords.SIM_ORBIT, MoverRecords.SIMULATED | MoverRecords.SIM_ORBIT | MoverRecords.ODD,
		MoverRecords.ANIMATED | MoverRecords.CARGO, MoverRecords.SIMULATED | MoverRecords.SIM_WORKING]
	var flags: int = kinds[_rng.randi() % kinds.size()]
	var cl := recs.clocks()
	var c := cl.y if (flags & MoverRecords.ODD) != 0 else cl.x
	var t0 := c + _rng.randf_range(-300.0, 100.0)
	var ticks := [t0]
	for k in 3:
		var gap: float = [0.0, 0.00005, 1.0, 5.0, 40.0][_rng.randi() % 5]
		ticks.append(float(ticks[k]) + gap)
	for k in 4:
		d[o + 8 + k] = ticks[k]
	d[o + 12] = flags
	d[o + 13] = _rng.randf_range(0.0, 4.0)
	d[o + 15] = c + _rng.randf_range(-200.0, 5.0)
	d[o + 14] = _rng.randf_range(-7.0, 7.0)
	d[o + 16] = _rng.randf_range(-7.0, 7.0)
	d[o + 17] = d[o + 14] if _rng.randf() < 0.2 else _rng.randf_range(-7.0, 7.0)
	d[o + 21] = _rng.randf_range(0.5, 4.0)
	d[o + 22] = _rng.randf_range(-0.2, 0.2)
	d[o + 23] = _rng.randf_range(0.0, 2.0) if (flags & MoverRecords.SIMULATED) == 0 else _rng.randf_range(-7.0, 7.0)
	d[o + 24] = _rng.randf_range(0.0, 8.0)
	d[o + 25] = _rng.randf_range(0.5, 6.0)
	d[o + 26] = _rng.randf_range(0.5, 6.0)
	d[o + 27] = _rng.randf_range(0.0, 4.0)
	d[o + 28] = _rng.randf_range(0.01, 1.0)
	if _rng.randf() < 0.3:
		d[o + 6] = 0.0
		d[o + 7] = 0.0
	recs.data = d


func _compare(nat: RefCounted, recs: MoverRecords, slots: PackedInt32Array, label: String) -> void:
	var cl := recs.clocks()
	var c_even := MoverRecords._f32(cl.x)
	var c_odd := MoverRecords._f32(cl.y)
	var inv_rate := 1.0 / maxf(recs.rate, 1.0)
	var n := slots.size()
	# positions (M3)
	var t0 := Time.get_ticks_usec()
	var want: Array[Vector3] = []
	for s in slots:
		want.append(recs.position(s))
	var t_gd := Time.get_ticks_usec() - t0
	t0 = Time.get_ticks_usec()
	var got: PackedVector3Array = nat.call("positions", recs.data, slots, n, cl.x, cl.y, recs.rate)
	var t_nat := Time.get_ticks_usec() - t0
	var pos_diff := 0
	for i in n:
		if want[i] != got[i]:
			pos_diff += 1
			_check(false, "%s positions: slot %d flags %d: %s vs %s" % [label, slots[i], int(recs.data[slots[i] * MoverRecords.FLOATS + 12]), want[i], got[i]])
	# any_active (M3): single-slot vs batch consistency, plus settled/invalid-slot invariants
	var any := false
	for i in n:
		var one := PackedInt32Array([slots[i]])
		if bool(nat.call("any_active", recs.data, one, 1, c_even, c_odd, inv_rate)):
			any = true
	_check(bool(nat.call("any_active", recs.data, slots, n, c_even, c_odd, inv_rate)) == any, "%s any_active over all" % label)
	_check(not bool(nat.call("any_active", recs.data, PackedInt32Array([-1, -1]), 2, c_even, c_odd, inv_rate)), "%s no records" % label)
	# write_xforms against MoverRecords.state() (pos + yaw)
	var buf := PackedFloat32Array()
	buf.resize(n * 16)
	t0 = Time.get_ticks_usec()
	var out: PackedFloat32Array = nat.call("write_xforms", recs.data, slots, n, buf, c_even, c_odd, inv_rate, 0)
	var t_xf := Time.get_ticks_usec() - t0
	var xf_diff := 0
	for i in n:
		var st := recs.state(slots[i])
		var st_pos: Vector3 = st["pos"]
		var xf_pos := Vector3(out[i * 16 + 3], out[i * 16 + 7], out[i * 16 + 11])
		var yaw := float(st["yaw"])
		if xf_pos.distance_to(st_pos) > 1e-4 or absf(out[i * 16] - cos(yaw)) > 1e-4 or absf(out[i * 16 + 2] - sin(yaw)) > 1e-4:
			xf_diff += 1
			_check(false, "%s write_xforms: slot %d pos %s vs %s, yaw (%f,%f) vs (%f,%f)" % [
				label, slots[i], xf_pos, st_pos, out[i * 16], out[i * 16 + 2], cos(yaw), sin(yaw)])
	print("%s: positions %d differ (GDScript %.2f us, native %.3f us a record), write_xforms %d differ (native %.3f us)" \
			% [label, pos_diff, float(t_gd) / n, float(t_nat) / n, xf_diff, float(t_xf) / n])


## Simulated robots swept for FRAMES frames via native _sim_grid_sweep, verified against MoverRecords.position.
func _sweep_parity() -> void:
	var a: Movers = Movers.new()
	var recs := a.records
	recs.frame(500.0, 60.0, 0.0)
	var units: Array[int] = []
	for i in ROBOTS:
		var unit := 1000 + i
		var s := recs.alloc()
		_randomize(recs, s, recs.tick)
		var m := Movers.Mover.new()
		m.unit = unit
		m.sim = true
		m.slot = s
		m.recorded = i % 17 != 0
		m.bot = RobotSwarm.Bot.new()
		m.sim_heard_tick = 1.0e9
		a._sim_put(m)
		units.append(unit)
	var t_a := 0
	var cells_diff := 0
	var swept_total := 0
	for f in FRAMES:
		recs.frame(500.0 + f * 0.9, 60.0, 0.016)
		# Every 50 frames some robots get a new flight.
		if f % 50 == 25:
			for k in 20:
				_randomize(recs, a._sim_movers[units[_rng.randi() % ROBOTS]].slot, recs.tick)
		var before := {}
		for unit in units:
			before[unit] = a._sweep.target_of(unit)
		var t0 := Time.get_ticks_usec()
		a._sim_grid_sweep()
		t_a += Time.get_ticks_usec() - t0
		# The robots swept this frame (their swept position is new): at their record's position, in its cell.
		for unit in units:
			var now_t: Variant = a._sweep.target_of(unit)
			if now_t == null or now_t == before[unit]:
				continue
			swept_total += 1
			var ma: Movers.Mover = a._sim_movers[unit]
			var want_p := recs.position(ma.slot)
			var want_c := Vector2i(floori(want_p.x / Movers.GRID), floori(want_p.z / Movers.GRID))
			if now_t != want_p or ma.cell != want_c:
				cells_diff += 1
				_check(false, "sweep frame %d unit %d: %s %s vs %s %s" % [f, unit, now_t, ma.cell, want_p, want_c])
	_check(swept_total > FRAMES * 20, "robots swept (%d)" % swept_total)
	_check(a._robot_grid.size() > 10, "robots spread over the grid (%d cells)" % a._robot_grid.size())
	print("sweep: %d frames x %d robots, %d differ; native %.1f us a frame (%d robots a sweep)" \
			% [FRAMES, ROBOTS, cells_diff, float(t_a) / FRAMES, Movers.SIM_GRID_SLICE])
	a.free()


func _test_store_and_epoch(nat: RefCounted) -> void:
	var recs := MoverRecords.new()
	var e := MoverRecords.EPOCH
	var s := recs.alloc()
	var spots: Array[Vector3] = [Vector3(0, 1, 0), Vector3(1, 1, 0), Vector3(2, 1, 0), Vector3(3, 1, 0)]
	var ticks: Array[float] = [2.0 * e - 20.0, 2.0 * e - 10.0, 2.0 * e, 2.0 * e + 10.0]
	recs.frame(2.0 * e - 15.0, 60.0, 0.016)
	recs.write(s, spots, ticks, MoverRecords.ANIMATED | MoverRecords.CARGO, 1.0, 3.0, 0.0,
		2.0 * e - 15.0, 4.0, 2.0, 2.0, 2.0, 0.25, 0.0, 0.5, 0.2, 0.8, 0.0, 0.0, 0.0, 1.0)
	var worst_err := 0.0
	for t in [2.0 * e - 15.0, 2.0 * e - 1.0, 2.0 * e + 1.0, 2.0 * e + 9.0, 3.0 * e - 2.0, 3.0 * e + 1.0, 4.0 * e + 5.0]:
		recs.frame(t, 60.0, 0.016)
		var expect := clampf((t - 4.0 - (2.0 * e - 20.0)) * 0.1, 0.0, 3.0)
		worst_err = maxf(worst_err, absf(recs.position(s).x - expect))
	_check(worst_err < 0.002, "store epoch migration error %.4f < 0.002" % worst_err)
	# store_find_sim_leg2_dropped check
	var sim_drop := recs.alloc()
	var sim_keep := recs.alloc()
	recs.frame(100.0, 60.0, 0.016)
	recs.write_sim(sim_drop, Vector2(0, 0), Vector2(4, 0), Vector2(8, 0), Vector2.ZERO,
		90.0, 105.0, 120.0, MoverRecords.SIMULATED | MoverRecords.CARGO, 2.0, 100.0, 0.0, 0.0, 0.0,
		0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 4.0, 0.0, 0.05)
	recs.write_sim(sim_keep, Vector2(0, 0), Vector2(4, 0), Vector2(8, 0), Vector2.ZERO,
		90.0, 105.0, 120.0, MoverRecords.SIMULATED | MoverRecords.CARGO | MoverRecords.SIM_NEXT_CARGO, 2.0, 100.0, 0.0, 0.0, 0.0,
		0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 4.0, 0.0, 0.05)
	recs.frame(108.0, 60.0, 0.016)
	var cl := recs.clocks()
	var dropped: PackedInt32Array = recs.store().store_find_sim_leg2_dropped(PackedInt32Array([sim_drop, sim_keep]), 2, cl.x, cl.y)
	_check(dropped.size() == 1 and dropped[0] == 0, "store_find_sim_leg2_dropped detects leg2 drop only (%s)" % [dropped])
	# Benchmark: 1500 write + 1500 query
	var t0 := Time.get_ticks_usec()
	for i in 1500:
		recs.write(s, spots, ticks, 0, 1.0, 3.0, 0.0, 108.0, 4.0, 2.0, 2.0, 4.0, 0.1, 0.0, 0.5, 0.0, 0.0, 0.0, 0.0, 0.0, 1.0)
	var w_us := Time.get_ticks_usec() - t0
	t0 = Time.get_ticks_usec()
	for i in 1500:
		recs.yaw_at(s, 108.0)
		recs.lag_at(s, 108.0)
		recs.robot_carry(s)
	var q_us := Time.get_ticks_usec() - t0
	print("BENCH MoverRecords: 1500 write = %d us, 1500 yaw+lag+carry = %d us" % [w_us, q_us])
	var _unused := nat


func _test_mv_ingest() -> void:
	var nat := MoverRecords.new_store()
	var recs := MoverRecords.new()
	recs.frame(100.0, 60.0, 0.016)
	var n := 1500
	recs.reserve(n)
	var slots := PackedInt32Array()
	slots.resize(n)
	for i in n:
		var sl := recs.alloc()
		slots[i] = sl
		var unit := 10000 + i
		var fx := (i % 40) * 256
		var fy := (i / 40) * 256
		var px := float(fx) / 256.0
		var pz := float(fy) / 256.0
		var sp: Array[Vector3] = [Vector3(px, 2.0, pz)]
		var tk: Array[float] = [100.0]
		recs.write(sl, sp, tk, MoverRecords.ANIMATED, 2.0, 0.0, 0.0, 100.0, 4.0, 2.0, 2.0, 2.0, 0.25, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 1.0)
		nat.mv_register(unit, 5, fx, fy, 0, true, sl, MoverRecords.ANIMATED, 2.0, Vector4.ZERO,
			100.0, 0.0, 2.0, 4.0, 0.0, false, true, true, false, tk, sp, Vector3(px, 2.0, pz), Vector3(px, 2.0, pz), floori(px / 8.0), floori(pz / 8.0))
	# Stationary packed packet + unknown unit (99999) + delta-encoded array packet
	var packed := PackedInt32Array()
	packed.resize(n * 5)
	for i in n:
		var o := i * 5
		packed[o + 0] = 10000 + i
		packed[o + 1] = 5
		packed[o + 2] = (i % 40) * 256
		packed[o + 3] = (i / 40) * 256
		packed[o + 4] = 0
	var t0 := Time.get_ticks_usec()
	var res_stat: Array = nat.mv_ingest(packed, false, 0, 102.0, 60.0, 102.0, 2.0, 2.0, 0.25, 2.0, 12.0, 1.6, 40.0, 8.0, false, recs.store())
	var stat_us := Time.get_ticks_usec() - t0
	_check((res_stat[0] as PackedInt32Array).is_empty() and (res_stat[1] as PackedInt32Array).is_empty(),
		"mv_ingest stationary 1500 robots produces 0 fallback & 0 grid moves")
	_check(is_equal_approx(float(nat.mv_get_to_tick(10000)), 102.0), "mv_ingest stationary advances to_tick")
	# Moving packed packet (every robot moves +9 tiles east across 8x8 cell boundary)
	for i in n:
		packed[i * 5 + 2] = (i % 40) * 256 + 9 * 256
	packed.append_array([99999, 5, 256, 256, 250])
	t0 = Time.get_ticks_usec()
	var res_move: Array = nat.mv_ingest(packed, false, 0, 104.0, 60.0, 104.0, 2.0, 2.0, 0.25, 2.0, 12.0, 1.6, 40.0, 8.0, false, recs.store())
	var move_us := Time.get_ticks_usec() - t0
	_check((res_move[0] as PackedInt32Array) == PackedInt32Array([99999, 5, 256, 256, 250]), "mv_ingest emits unknown unit to fallback")
	_check((res_move[1] as PackedInt32Array).size() == n * 3, "mv_ingest emits grid_moves on cell cross (%d)" % (res_move[1] as PackedInt32Array).size())
	_check(is_equal_approx((nat.mv_get_target(10000) as Vector3).x, 9.0), "mv_ingest updates target x")
	# Delta-encoded array ingest (z = 1)
	var delta_arr := [[10000, 5, (9) * 256, 0, 500], [1, 0, 256, 0, 500]]
	var res_delta: Array = nat.mv_ingest(delta_arr, true, 0, 106.0, 60.0, 106.0, 2.0, 2.0, 0.25, 2.0, 12.0, 1.6, 40.0, 8.0, false, recs.store())
	_check((res_delta[0] as PackedInt32Array).is_empty(), "mv_ingest delta z=1 resolves units cleanly")
	_check(nat.mv_get_last_orient(10001) == 500, "mv_ingest delta z=1 updates orient on 2nd delta record")
	# Missing frames expiry: first mv_end_frame ends the tick where all 1500 were seen,
	# then 3 frames without them expires the 1498 unseen units (while keeping 10000 and 10001).
	nat.mv_end_frame(3)
	nat.mv_ingest([[10000, 5, 9 * 256, 0, 500], [10001, 5, 10 * 256, 0, 500]], false, 0, 108.0, 60.0, 108.0, 2.0, 2.0, 0.25, 2.0, 12.0, 1.6, 40.0, 8.0, false, recs.store())
	nat.mv_end_frame(3)
	nat.mv_ingest([[10000, 5, 9 * 256, 0, 500], [10001, 5, 10 * 256, 0, 500]], false, 0, 110.0, 60.0, 110.0, 2.0, 2.0, 0.25, 2.0, 12.0, 1.6, 40.0, 8.0, false, recs.store())
	nat.mv_end_frame(3)
	nat.mv_ingest([[10000, 5, 9 * 256, 0, 500], [10001, 5, 10 * 256, 0, 500]], false, 0, 112.0, 60.0, 112.0, 2.0, 2.0, 0.25, 2.0, 12.0, 1.6, 40.0, 8.0, false, recs.store())
	var gone: PackedInt32Array = nat.mv_end_frame(3)
	_check(gone.size() == n - 2, "mv_end_frame expires unseen units after 3 frames (got %d)" % gone.size())
	print("BENCH mv_ingest (1500 movers): stationary = %d us, all_moved = %d us" % [stat_us, move_us])


## A large old save's unit numbers (above 16,777,216, where float32 no longer holds every whole number)
## come back from mv_ingest exactly, in the creatures-moved and fog lists.
func _test_mv_ingest_large_units() -> void:
	var nat := MoverRecords.new_store()
	var recs := MoverRecords.new()
	recs.frame(100.0, 60.0, 0.016)
	recs.reserve(1)
	var sl := recs.alloc()
	var unit := 16777217
	var sp: Array[Vector3] = [Vector3.ZERO]
	var tk: Array[float] = [100.0]
	recs.write(sl, sp, tk, MoverRecords.ANIMATED, 2.0, 0.0, 0.0, 100.0, 4.0, 2.0, 2.0, 2.0, 0.25, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 1.0)
	nat.mv_register(unit, 5, 0, 0, 0, true, sl, MoverRecords.ANIMATED, 2.0, Vector4.ZERO,
		100.0, 0.0, 2.0, 4.0, 0.0, false, true, false, true, tk, sp, Vector3.ZERO, Vector3.ZERO, 0, 0)
	var res: Array = nat.mv_ingest(PackedInt32Array([unit, 5, 512, 0, 0]), false, 0, 102.0, 60.0, 102.0, 2.0, 2.0, 0.25, 2.0, 12.0, 1.6, 40.0, 8.0, true, recs.store())
	_check(res[2].size() == 4 and int(res[2][0]) == unit, "mv_ingest creature list keeps unit %d (got %s)" % [unit, res[2]])
	_check(res[3].size() == 3 and int(res[3][0]) == unit, "mv_ingest fog list keeps unit %d (got %s)" % [unit, res[3]])


func _test_robot_swarm_and_docking(nat: RefCounted) -> void:
	var n := 1000
	var slots := PackedInt32Array()
	var hidden := PackedByteArray()
	var charging := PackedByteArray()
	var timers := PackedFloat32Array()
	var buf := PackedFloat32Array()
	slots.resize(n)
	hidden.resize(n)
	charging.resize(n)
	timers.resize(n)
	buf.resize(n * 16)
	var recs := MoverRecords.new()
	recs.frame(200.0, 60.0, 0.016)
	recs.reserve(n)
	for i in n:
		var sl := recs.alloc()
		slots[i] = sl
		charging[i] = 1 if i % 4 == 0 else 0
		timers[i] = 0.05 if i % 10 == 0 else 0.5
		recs.write_sim(sl, Vector2(float(i), 0.0), Vector2(float(i), 0.0), Vector2(float(i), 0.0), Vector2.ZERO,
			100.0, 100.0, 100.0, MoverRecords.SIMULATED | MoverRecords.ANIMATED | MoverRecords.BUILDER | MoverRecords.SIM_WORKING,
			2.2, 200.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 4.0, 30.0, 0.05)
	buf = nat.robot_write_identity(slots, n, buf)
	_check(is_equal_approx(buf[0], 1.0) and is_equal_approx(buf[12], float(slots[0])) and is_equal_approx(buf[13], 0.0),
		"robot_write_identity packs identity + slot")
	var verts := PackedVector3Array([Vector3(0.3, 0.4, 0.0), Vector3(-0.3, 0.4, 0.0), Vector3(0.0, 0.4, 0.3), Vector3(0.0, 0.4, -0.3)])
	var hr := float(nat.robot_hinge_radius(verts, Vector3(0.0, 0.4, 0.0)))
	_check(absf(hr - 0.3) < 0.01, "robot_hinge_radius = %.3f" % hr)
	var t0 := Time.get_ticks_usec()
	var sp_res: Array = nat.robot_step_sparks(recs.store(), PackedFloat32Array(), slots, hidden, timers, n, 0.1, 0.5, 0.3, 200.0, 1.0 / 60.0, 12345)
	var sp_us := Time.get_ticks_usec() - t0
	var sp_emitted: PackedFloat32Array = sp_res[1]
	_check(sp_emitted.size() == (n / 10) * 4, "robot_step_sparks emits for timer<=0 working bots (%d)" % (sp_emitted.size() / 4))
	t0 = Time.get_ticks_usec()
	var ch_res: Array = nat.robot_step_charge_sparks(recs.store(), PackedFloat32Array(), slots, charging, hidden, timers, n, 0.1, 0.22, 54321)
	var ch_us := Time.get_ticks_usec() - t0
	var ch_emitted: PackedFloat32Array = ch_res[1]
	_check(ch_emitted.size() > 0, "robot_step_charge_sparks emits for charging bots (%d)" % (ch_emitted.size() / 3))
	# Docking batch (48 bots)
	var dn := 48
	var din := PackedFloat32Array()
	din.resize(dn * 13)
	for i in dn:
		var o := i * 13
		din[o + 0] = 0.0 if i % 2 == 0 else 0.25 # elapsed
		din[o + 1] = 0.22 # hover_dur
		din[o + 2] = 0.28 # dive_dur
		din[o + 3] = 0.0
		din[o + 4] = 0.0; din[o + 5] = 2.0; din[o + 6] = 0.0
		din[o + 7] = 1.0; din[o + 8] = 3.0; din[o + 9] = 1.0
		din[o + 10] = 1.0; din[o + 11] = 0.9; din[o + 12] = 1.0
	t0 = Time.get_ticks_usec()
	var dout: PackedFloat32Array = nat.step_docking_batch(din, 0.1, 0.55, 0.14)
	var dk_us := Time.get_ticks_usec() - t0
	_check(dout.size() == dn * 8 and dout[0] == 0.0 and dout[5] == 1.0 and dout[8 + 5] < 1.0 and dout[8 + 5] > 0.14,
		"step_docking_batch hover keeps scale 1.0 and dive shrinks (%.3f)" % dout[8 + 5])
	print("BENCH RobotSwarm: 1000 sparks=%d us, 1000 charge=%d us, 48 docking=%d us" % [sp_us, ch_us, dk_us])


func _test_robot_items_packing(nat: RefCounted) -> void:
	var n := 1500
	var recs := MoverRecords.new()
	recs.frame(50.0, 60.0, 0.016)
	recs.reserve(n)
	var slots := PackedInt32Array()
	var yz := PackedFloat32Array()
	var kp := PackedFloat32Array()
	var buf := PackedFloat32Array()
	slots.resize(n)
	yz.resize(n)
	kp.resize(n)
	buf.resize((n + 32) * 16)
	for i in n:
		var sl := recs.alloc()
		slots[i] = sl
		yz[i] = 12345.0
		kp[i] = 67890.0
		recs.write_sim(sl, Vector2(float(i), 0.0), Vector2(float(i) + 4.0, 0.0), Vector2(float(i) + 4.0, 0.0), Vector2.ZERO,
			40.0, 60.0, 60.0, MoverRecords.SIMULATED | MoverRecords.CARGO, 2.2, 50.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 4.0, 0.0, 0.1)
	var ages := PackedFloat32Array()
	var starts := PackedVector3Array()
	var end_ys := PackedFloat32Array()
	var yaws := PackedFloat32Array()
	var scales := PackedFloat32Array()
	for d in 10:
		ages.push_back(0.14)
		starts.push_back(Vector3(float(d), 2.2, 0.0))
		end_ys.push_back(0.45)
		yaws.push_back(0.5)
		scales.push_back(1.0)
	var cl := recs.clocks()
	var t0 := Time.get_ticks_usec()
	buf = nat.pack_robot_items_batch(recs.store(), PackedFloat32Array(), slots, n, yz, kp, true, buf,
		MoverRecords._f32(cl.x), MoverRecords._f32(cl.y), 1.0 / 60.0, ages, starts, end_ys, yaws, scales, 0.28, 1.2)
	var ri_us := Time.get_ticks_usec() - t0
	_check(is_equal_approx(buf[12], float(slots[0])) and is_equal_approx(buf[14], 12345.0) and is_equal_approx(buf[15], 67890.0),
		"pack_robot_items_batch writes slot + custom yz/kp")
	_check(is_equal_approx(buf[n * 16 + 12], -2.0) and buf[n * 16 + 5] < 1.0,
		"pack_robot_items_batch appends shrinking drops with slot=-2")
	print("BENCH RobotItems: 1500 carried + 10 drops = %d us" % ri_us)


func _test_creatures_packing(nat: RefCounted) -> void:
	var n := 500
	var slots := PackedInt32Array()
	slots.resize(n)
	for i in n:
		slots[i] = i + 10
	var buf := PackedFloat32Array()
	buf.resize(n * 16)
	var t0 := Time.get_ticks_usec()
	buf = nat.pack_creature_walkers_identity(slots, n, 1, 2, 32.0, buf)
	var wk_us := Time.get_ticks_usec() - t0
	_check(is_equal_approx(buf[3], 48.0) and is_equal_approx(buf[11], 80.0) and is_equal_approx(buf[14], 11.0),
		"pack_creature_walkers_identity writes cell center and slot+1")
	var posed := PackedFloat32Array()
	posed.resize(32)
	posed[3] = 5.0
	var combined: PackedFloat32Array = nat.combine_creature_layer_buf(buf, 2, posed, 8)
	_check(combined.size() == 8 * 16 and is_equal_approx(combined[32 + 3], 5.0),
		"combine_creature_layer_buf merges walkers and posed into capacity")
	nat.register_creature_pose("test-pose", Vector3(0.0, 0.5, 0.0), Vector3(0.0, 0.1, 0.2), Quaternion.IDENTITY, 0.8)
	var xf := Transform3D(Basis.IDENTITY, Vector3(10.0, 0.0, 20.0))
	var px: Transform3D = nat.creature_posed_body(xf, "test-pose", 0.5, 1.0)
	_check(px.origin.distance_to(Vector3(10.0, -0.15, 20.1)) < 0.05, "creature_posed_body matches pose interpolation (%s)" % px.origin)
	# Corpses + puddles
	var cn := 300
	var xfs := []
	var born := PackedFloat32Array()
	var life := PackedFloat32Array()
	var midx := PackedInt32Array()
	var pidx := PackedInt32Array()
	var sizes := PackedFloat32Array()
	var lifts := PackedFloat32Array()
	for i in cn:
		xfs.append(Transform3D(Basis.IDENTITY, Vector3(float(i), 0.0, 2.0)))
		born.push_back(0.0)
		life.push_back(10.0 if i < 250 else 5.0)
		midx.push_back(i % 2)
		pidx.push_back(i % 4)
		sizes.push_back(1.0)
		lifts.push_back(0.02)
	t0 = Time.get_ticks_usec()
	var cpacked: Array = nat.creature_pack_corpses_and_puddles(xfs, born, life, midx, pidx, sizes, lifts, 2, 4, 12.0, 5.0)
	var cp_us := Time.get_ticks_usec() - t0
	var mbufs: Array = cpacked[0]
	var pbufs: Array = cpacked[1]
	_check((mbufs[0] as PackedFloat32Array).size() == 150 * 16 and (pbufs[0] as PackedFloat32Array).size() > 0,
		"creature_pack_corpses_and_puddles packs model and puddle buffers")
	print("BENCH Creatures: 500 walkers identity=%d us, 300 corpses+puddles=%d us" % [wk_us, cp_us])


func _test_demolishers_packing() -> void:
	var nat := MoverRecords.new_store()
	var units := 5
	var segs_per := 42
	for u in units:
		var pr := PackedInt32Array()
		var pos := PackedVector2Array()
		var ori := PackedFloat32Array()
		var mid := PackedInt32Array()
		var sc := PackedFloat32Array()
		for i in segs_per:
			pr.push_back(1 if i == 0 else (3 if i == segs_per - 1 else 2))
			pos.push_back(Vector2(float(u) * 20.0, float(i) * 2.0))
			ori.push_back(0.0)
			mid.push_back(0 if i == 0 else (2 if i == segs_per - 1 else 1))
			sc.push_back(1.0)
		nat.demolisher_sync_unit(100 + u, pr, pos, ori, mid, sc, 2.2, 16.0)
	nat.demolisher_step_and_pack(1.0, 3)
	for u in units:
		var pr := PackedInt32Array()
		var pos := PackedVector2Array()
		var ori := PackedFloat32Array()
		var mid := PackedInt32Array()
		var sc := PackedFloat32Array()
		for i in segs_per:
			pr.push_back(1 if i == 0 else (3 if i == segs_per - 1 else 2))
			pos.push_back(Vector2(float(u) * 20.0, float(i) * 2.0 + 4.0))
			ori.push_back(0.0)
			mid.push_back(0 if i == 0 else (2 if i == segs_per - 1 else 1))
			sc.push_back(1.0)
		nat.demolisher_sync_unit(100 + u, pr, pos, ori, mid, sc, 2.2, 16.0)
	var t0 := Time.get_ticks_usec()
	var bufs: Array = nat.demolisher_step_and_pack(0.5, 3)
	var dm_us := Time.get_ticks_usec() - t0
	var seg_buf: PackedFloat32Array = bufs[1]
	_check(nat.demolisher_count() == units and (bufs[0] as PackedFloat32Array).size() == units * 12 and seg_buf.size() == units * (segs_per - 2) * 12,
		"demolisher_step_and_pack packs heads, segments, tails")
	var parts: Array = nat.demolisher_parts_of(100)
	_check(parts.size() == segs_per and is_equal_approx((parts[0][1] as Vector3).z, 2.0 - 2.2) and is_equal_approx((parts[1][1] as Vector3).z, 4.0),
		"demolisher_parts_of returns head-lead & mid-lerp positions (%s, %s)" % [parts[0][1], parts[1][1]])
	print("BENCH Demolishers: %d units x %d segs = %d us" % [units, segs_per, dm_us])


## Factorio's bars: as many pips as fit the selection box, filled and coloured as measured in its pictures.
func _test_health_pips(nat: RefCounted) -> void:
	if not nat.has_method("pack_health_pips"):
		_check(false, "pack_health_pips missing (DLL not rebuilt)")
		return
	# Widths 5, 4, 3, 2, 1.6 and 1.8 tiles at a quarter (the tank's 0.2) of their health; then a shield, yellow, green, dead low.
	var wide := [5.0, 4.0, 3.0, 2.0, 1.6, 1.8, 0.8, 2.0, 2.0, 2.0]
	var ratios := PackedFloat32Array([0.25, 0.25, 0.25, 0.25, 0.25, 0.2, 0.82, 0.5, 0.78, 0.001])
	var kinds := PackedByteArray([0, 0, 0, 0, 0, 0, 1, 0, 0, 0])
	var want := [[22, 5, 0], [18, 4, 0], [13, 3, 0], [9, 2, 0], [7, 1, 0], [8, 1, 0], [3, 2, 3], [9, 4, 1], [9, 7, 2], [9, 1, 0]]
	var feet := PackedVector3Array()
	var dims := PackedFloat32Array()
	for i in wide.size():
		feet.append(Vector3(i * 10.0, 0.0, 7.0))
		dims.append_array(PackedFloat32Array([wide[i] * 0.5, wide[i] * 0.5, wide[i], 1.0 if kinds[i] == 1 else 0.0]))
	var pitch := Basis(Vector3.RIGHT, -PI / 2.0)  # straight down, north up
	var slots := PackedInt32Array()
	slots.resize(wide.size())
	slots.fill(-1)
	var buf: PackedFloat32Array = nat.pack_health_pips(pitch, feet, slots, dims, ratios, kinds, 20)
	_check(buf.size() == 20 * 16, "pack_health_pips fills the capacity: %d" % buf.size())
	for i in wide.size():
		var o := i * 16
		_check([int(buf[o + 12]), int(buf[o + 13]), int(buf[o + 14])] == want[i], "pips of bar %d: %s, not %s" % [i, buf.slice(o + 12, o + 15), want[i]])
		var bar := float(want[i][0]) * 7.0 / 32.0
		var row := 1.5 if kinds[i] == 1 else 0.5
		_check(absf(buf[o + 3] - (i * 10.0 - wide[i] * 0.5 + bar * 0.5)) < 1e-4 and absf(buf[o + 11] - (7.0 + wide[i] * 0.5 + row * 7.0 / 32.0)) < 1e-4,
			"bar %d hangs from the box's lower left corner: %s" % [i, [buf[o + 3], buf[o + 11]]])
		_check(absf(Vector3(buf[o], buf[o + 4], buf[o + 8]).length() - bar) < 1e-4, "bar %d is its pips wide" % i)


func _test_stickers(nat: RefCounted) -> void:
	if not nat.has_method("pack_stickers"):
		_check(false, "pack_stickers missing (DLL not rebuilt)")
		return
	# (half width, lowest, highest, seed, ticks left, towards the camera): five cards, a lone one, one gone, one run out.
	var feet := PackedVector3Array([Vector3(10.0, 0.0, 20.0), Vector3(50.0, 1.0, 60.0), Vector3.ZERO, Vector3.ZERO])
	var slots := PackedInt32Array([-1, -1, -2, -1])
	var owners := PackedFloat32Array([0.3, 0.2, 1.0, 100.0, 900.0, 0.0, 0.5, 0.0, 2.0, 101.0, 900.0, 0.0,
		0.5, 0.0, 2.0, 102.0, 900.0, 0.0, 0.5, 0.0, 2.0, 103.0, 3.0, 0.0])
	var counts := PackedInt32Array([5, 1, 1, 1])
	var eye := Vector3(10.0, 30.0, 20.0)
	var buf: PackedFloat32Array = nat.pack_stickers(feet, slots, owners, counts, eye, Vector2(1.05, 1.6), Color(2.0, 2.0, 2.0, 0.5), 90, 12.0, 5.0, 10)
	var again: PackedFloat32Array = nat.pack_stickers(feet, slots, owners, counts, eye, Vector2(1.05, 1.6), Color(2.0, 2.0, 2.0, 0.5), 90, 13.0, 6.0, 10)
	_check(buf.size() == 10 * 20, "pack_stickers fills the capacity: %d" % buf.size())
	var inside := true
	var stepped := true
	for i in 5:
		var o := i * 20
		inside = inside and Vector2(buf[o + 3] - 10.0, buf[o + 11] - 20.0).length() <= 0.3001 and buf[o + 7] >= 0.2 and buf[o + 7] <= 1.0
		stepped = stepped and int(again[o + 16]) == (int(buf[o + 16]) + 1) % 90 and buf[o + 3] == again[o + 3]
	_check(inside, "the cards lie within the owner's box")
	_check(stepped, "each plays on by one frame where it is")
	_check(buf[5 * 20 + 3] == 50.0 and is_equal_approx(buf[5 * 20 + 7], 2.0) and is_equal_approx(buf[5 * 20 + 15], 0.5), "a lone card sits in the middle, in its tint")
	_check(buf[6 * 20] == 0.0 and buf[7 * 20] == 0.0, "nothing for one that is gone or whose time is up")
	owners[5] = 2.0
	buf = nat.pack_stickers(feet, slots, owners, counts, eye, Vector2(1.05, 1.6), Color.WHITE, 90, 12.0, 5.0, 10)
	_check(buf[7] >= 2.2 - 1e-4, "pushed out of the body, towards the camera above: %.2f" % buf[7])


func _test_combat_health_bars(nat: RefCounted) -> void:
	var cam_basis := Basis(Vector3.UP, 0.35) * Basis(Vector3.RIGHT, -0.5)
	var bar_size := Vector2(0.9, 0.12)
	var n := 500
	var pos := PackedVector3Array()
	var ratios := PackedFloat32Array()
	pos.resize(n)
	ratios.resize(n)
	for i in n:
		pos[i] = Vector3(float(i % 25), 1.2, float(i / 25))
		ratios[i] = clampf(float(i % 11) / 10.0, 0.0, 1.0)
	var t0 := Time.get_ticks_usec()
	var bufs: Array = nat.pack_health_bars(cam_basis, pos, ratios, bar_size, n)
	var hb_us := Time.get_ticks_usec() - t0
	# Compare first 8 bars directly against MultiMesh.set_instance_transform + set_instance_color
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.instance_count = 8
	var face := cam_basis
	var back_shape := face * Basis.from_scale(Vector3(bar_size.x, bar_size.y, 1.0))
	var right := face.x.normalized()
	var toward := face.z.normalized() * 0.01
	var fill_mm := MultiMesh.new()
	fill_mm.transform_format = MultiMesh.TRANSFORM_3D
	fill_mm.use_colors = true
	fill_mm.instance_count = 8
	for i in 8:
		var r := clampf(ratios[i], 0.0, 1.0)
		mm.set_instance_transform(i, Transform3D(back_shape, pos[i]))
		mm.set_instance_color(i, Color(0.05, 0.05, 0.05, 0.8))
		var w := maxf(bar_size.x * r, 0.001)
		var centre := pos[i] - right * (bar_size.x - w) * 0.5 + toward
		var fill_shape := face * Basis.from_scale(Vector3(w, bar_size.y * 0.7, 1.0))
		fill_mm.set_instance_transform(i, Transform3D(fill_shape, centre))
		fill_mm.set_instance_color(i, Color(0.9, 0.2, 0.15).lerp(Color(0.3, 0.85, 0.25), r))
	var got_back: PackedFloat32Array = bufs[0]
	var got_fill: PackedFloat32Array = bufs[1]
	RenderingServer.multimesh_set_buffer(mm.get_rid(), got_back.slice(0, 8 * 16))
	RenderingServer.multimesh_set_buffer(fill_mm.get_rid(), got_fill.slice(0, 8 * 16))
	var rt_back := RenderingServer.multimesh_get_buffer(mm.get_rid())
	var rt_fill := RenderingServer.multimesh_get_buffer(fill_mm.get_rid())
	var max_diff := 0.0
	for i in 8:
		var r := clampf(ratios[i], 0.0, 1.0)
		var back_xf := Transform3D(back_shape, pos[i])
		var back_col := Color(0.05, 0.05, 0.05, 0.8)
		var w := maxf(bar_size.x * r, 0.001)
		var centre := pos[i] - right * (bar_size.x - w) * 0.5 + toward
		var fill_shape := face * Basis.from_scale(Vector3(w, bar_size.y * 0.7, 1.0))
		var fill_xf := Transform3D(fill_shape, centre)
		var fill_col := Color(0.9, 0.2, 0.15).lerp(Color(0.3, 0.85, 0.25), r)
		var ref_b := [back_xf.basis.x.x, back_xf.basis.y.x, back_xf.basis.z.x, back_xf.origin.x,
			back_xf.basis.x.y, back_xf.basis.y.y, back_xf.basis.z.y, back_xf.origin.y,
			back_xf.basis.x.z, back_xf.basis.y.z, back_xf.basis.z.z, back_xf.origin.z,
			back_col.r, back_col.g, back_col.b, back_col.a]
		var ref_f := [fill_xf.basis.x.x, fill_xf.basis.y.x, fill_xf.basis.z.x, fill_xf.origin.x,
			fill_xf.basis.x.y, fill_xf.basis.y.y, fill_xf.basis.z.y, fill_xf.origin.y,
			fill_xf.basis.x.z, fill_xf.basis.y.z, fill_xf.basis.z.z, fill_xf.origin.z,
			fill_col.r, fill_col.g, fill_col.b, fill_col.a]
		var o := i * 16
		for k in 16:
			max_diff = maxf(max_diff, absf(float(ref_b[k]) - rt_back[o + k]))
			max_diff = maxf(max_diff, absf(float(ref_f[k]) - rt_fill[o + k]))
	_check(max_diff < 1e-5, "pack_health_bars matches MultiMesh buffer layout (max_diff=%.6f)" % max_diff)
	print("BENCH Combat health bars: 500 bars = %d us" % hb_us)
