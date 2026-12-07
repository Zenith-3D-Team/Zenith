extends SceneTree
## Tests BeltLattice.run_unison (--belt-draw-lattice-run-unison=off) across GDScript and C++ twins:
##   0. Flag parsing (--belt-draw-lattice-run-unison=off/false/0/on)
##   1. Contiguous run start unison: staggered pend_t & moving-neighbor release start all lanes on the same tick
##   2. Unified FLOW_GATE coherence: isolated low-flow_q lane inside a flowing run stays moving
##   3. _close_behind bridging across a short non-drawn gap (2-lane underground tunnel)
##
## Run headless:
##   godot --headless --audio-driver Dummy --path client --log-file <abs>/godot.log -s res://tests/belt_lattice_unison_test.gd

const BeltSim := preload("res://scripts/world/belt_sim.gd")
const BeltLattice := preload("res://scripts/world/belt_lattice.gd")
const BeltItems := preload("res://scripts/world/belt_items.gd")
const BeltRecords := preload("res://scripts/world/belt_records.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

var fails := 0
var checks := 0


class LatJobState:
	var lanes := {}
	var arcs := {}
	var records := BeltRecords.new()
	var height := 0.16


func check(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		fails += 1
		printerr("FAIL: ", what)


func _meta(kind: int, length: int, speed: int, x_start: int) -> PackedInt32Array:
	# Moving west (-x) from x_start to x_start - length so consecutive lanes connect cleanly.
	return PackedInt32Array([kind, length, speed, x_start - length, 256, x_start - length / 2, 256, x_start, 256])


func _full_sl(base_uid: int, item_id: int, count := 4, pos0 := 0) -> PackedInt64Array:
	var out := PackedInt64Array()
	for i in count:
		out.append_array([base_uid + i, item_id, pos0 + i * 64, 1])
	return out


func _set_sim_lane(sim: RefCounted, key: int, kind: int, length: int, speed: int, x_start: int, nx: int) -> void:
	sim.set_lane(key, kind, length, speed,
		Vector2i(x_start - length, 256), Vector2i(x_start - length / 2, 256), Vector2i(x_start, 256), 0, nx)


func _test_flags() -> void:
	check(BeltLattice.run_unison == true, "BeltLattice.run_unison defaults to true")
	BeltItems.read_flags(PackedStringArray(["--belt-draw-lattice-run-unison=off"]))
	check(BeltLattice.run_unison == false, "read_flags --belt-draw-lattice-run-unison=off -> false")
	BeltItems.read_flags(PackedStringArray(["--belt-draw-lattice-run-unison=on"]))
	check(BeltLattice.run_unison == true, "read_flags --belt-draw-lattice-run-unison=on -> true")
	BeltItems.read_flags(PackedStringArray(["--belt-draw-lattice-run-unison=false"]))
	check(BeltLattice.run_unison == false, "read_flags --belt-draw-lattice-run-unison=false -> false")
	BeltItems.read_flags(PackedStringArray(["--belt-draw-lattice-run-unison=0"]))
	check(BeltLattice.run_unison == false, "read_flags --belt-draw-lattice-run-unison=0 -> false")
	BeltItems.read_flags(PackedStringArray(["--belt-draw-lattice-run-unison=1"]))
	check(BeltLattice.run_unison == true, "read_flags --belt-draw-lattice-run-unison=1 -> true")


func _test_staggered_start_unison() -> void:
	var known := {1: [Vector3.ZERO, true, 0.07, 1]}
	var view := Rect2(-50.0, -50.0, 120.0, 120.0)
	# Chain: 41 (feeder, undrawn) -> 33 -> 25 -> 17 -> 9 -> 1 (sink)
	var keys_drawn := [9, 17, 25, 33]
	var metas := {
		1: _meta(BeltSim.STRAIGHT, 1024, 8, -1024),
		9: _meta(BeltSim.STRAIGHT, 256, 8, 0),
		17: _meta(BeltSim.STRAIGHT, 256, 8, 256),
		25: _meta(BeltSim.STRAIGHT, 256, 8, 512),
		33: _meta(BeltSim.STRAIGHT, 256, 8, 768),
		41: _meta(BeltSim.STRAIGHT, 1024, 8, 1792),
	}

	# Part A: Staggered pend_t syncs to min_pend_t and transitions ALL lanes on the exact same tick.
	# Setup: 41 -> 33 -> 25 -> 17 -> 9 -> 1 -> 2 (links stay fixed; lane 2 blocks at tick 1, then opens at tick 2).
	# (settle's pend_t start rule, injected: the old standing mode, --belt-draw-lattice-creep=off. With step, the
	# default, a standing lane takes the simulation's speed by its net flow instead: Part A2 below.)
	metas[2] = _meta(BeltSim.STRAIGHT, 256, 8, -1280)
	var was_step := BeltLattice.creep_step
	BeltLattice.creep_step = false
	for ru: bool in [true, false]:
		BeltLattice.run_unison = ru
		var sim := BeltSim.new()
		sim.edge_mode = BeltSim.EDGE_STOP
		sim.step_to(0)
		_set_sim_lane(sim, 2, BeltSim.STRAIGHT, 256, 8, -1280, 0)
		_set_sim_lane(sim, 1, BeltSim.STRAIGHT, 1024, 8, -1024, 2)
		_set_sim_lane(sim, 9, BeltSim.STRAIGHT, 256, 8, 0, 1)
		_set_sim_lane(sim, 17, BeltSim.STRAIGHT, 256, 8, 256, 9)
		_set_sim_lane(sim, 25, BeltSim.STRAIGHT, 256, 8, 512, 17)
		_set_sim_lane(sim, 33, BeltSim.STRAIGHT, 256, 8, 768, 25)
		_set_sim_lane(sim, 41, BeltSim.STRAIGHT, 1024, 8, 1792, 33)
		sim.load_lane(2, 0, _full_sl(50, 1))
		sim.load_lane(1, 0, _full_sl(60, 1, 16, 0))
		sim.load_lane(9, 0, _full_sl(100, 1))
		sim.load_lane(17, 0, _full_sl(200, 1))
		sim.load_lane(25, 0, _full_sl(300, 1))
		sim.load_lane(33, 0, _full_sl(400, 1))
		sim.load_lane(41, 0, _full_sl(500, 1, 16, 0))
		sim.step_to(1)

		var lat := BeltLattice.new()
		var jst := LatJobState.new()
		jst.records.base = 0.0
		for k: int in metas:
			jst.lanes[k] = metas[k]
		for k: int in keys_drawn:
			lat.note_read(k, 256, _full_sl(k * 10, 1))
		lat.drawn_tick = 1
		lat.update(jst, sim, 1, view, true, known, -1, false, false)
		for k: int in keys_drawn:
			var ln: BeltLattice.Lane = lat.drawn.get(k)
			check(ln != null and ln.v == 0, "staggered setup lane %d drawn standing (ru=%s)" % [k, ru])

		# Drain downstream blocker lane 2 with EDGE_RUN_OFF so 9..33 start moving without changing 9's next!
		sim.edge_mode = BeltSim.EDGE_RUN_OFF
		sim.load_lane(2, 2, PackedInt64Array())
		sim.step_to(2)

		# Inject staggered pend_t across the standing run (as happens from staggered updates/wobbles).
		(lat.drawn[9] as BeltLattice.Lane).pend_v = 8
		(lat.drawn[9] as BeltLattice.Lane).pend_t = 10
		(lat.drawn[9] as BeltLattice.Lane).pend_n = 1
		(lat.drawn[17] as BeltLattice.Lane).pend_v = 8
		(lat.drawn[17] as BeltLattice.Lane).pend_t = 16
		(lat.drawn[17] as BeltLattice.Lane).pend_n = 1
		(lat.drawn[25] as BeltLattice.Lane).pend_v = 8
		(lat.drawn[25] as BeltLattice.Lane).pend_t = 20
		(lat.drawn[25] as BeltLattice.Lane).pend_n = 1
		(lat.drawn[33] as BeltLattice.Lane).pend_v = -1
		(lat.drawn[33] as BeltLattice.Lane).pend_n = 0

		# Tick 22: (22 - 10) * 8 = 96 <= 128 -> nobody crosses SETTLE_GAPS yet, pend_t syncs to 10.
		sim.step_to(22)
		lat.drawn_tick = 22
		lat.update(jst, sim, 22, view, true, known, -1, false, false)
		if ru:
			for k: int in keys_drawn:
				var ln: BeltLattice.Lane = lat.drawn[k]
				check(ln.v == 0 and ln.pend_t == 10,
					"ru=true tick 22: lane %d standing & synced to min_pend_t=10 (got v=%d, pend_t=%d)" % [k, ln.v, ln.pend_t])

		# Tick 27: (27 - 10) * 8 = 136 > 128 -> 9 crosses SETTLE_GAPS!
		sim.step_to(27)
		lat.drawn_tick = 27
		lat.update(jst, sim, 27, view, true, known, -1, false, false)
		if ru:
			for k: int in keys_drawn:
				var ln: BeltLattice.Lane = lat.drawn[k]
				check(ln.v == 8, "ru=true tick 27: ALL lanes start together (lane %d v=%d)" % [k, ln.v])
		else:
			check((lat.drawn[9] as BeltLattice.Lane).v == 8, "ru=false tick 27: lane 9 started alone")
			check((lat.drawn[17] as BeltLattice.Lane).v == 0 and (lat.drawn[25] as BeltLattice.Lane).v == 0 \
				and (lat.drawn[33] as BeltLattice.Lane).v == 0,
				"ru=false tick 27: upstream lanes 17,25,33 staggered standing (v=%d,%d,%d)" % [
					(lat.drawn[17] as BeltLattice.Lane).v,
					(lat.drawn[25] as BeltLattice.Lane).v,
					(lat.drawn[33] as BeltLattice.Lane).v])

	BeltLattice.creep_step = was_step
	_test_step_start(metas, keys_drawn, known, view)

	# Part B: Public-API staggered pend_t (via slice checks) + GD vs Native twin parity.
	var has_nat := ClassDB.class_exists("BeltLatticeNative") and ClassDB.class_exists("BeltSimNative")
	if has_nat:
		var nat_probe: RefCounted = ClassDB.instantiate("BeltLatticeNative")
		if nat_probe.has_method("set_run_unison"):
			var was_unison := BeltLattice.unison
			for ru: bool in [true, false]:
				BeltLattice.run_unison = ru
				var s_gd := BeltSim.new()
				var s_nat: RefCounted = ClassDB.instantiate("BeltSimNative")
				var l_gd := BeltLattice.new()
				var l_nat: RefCounted = ClassDB.instantiate("BeltLatticeNative")
				var jst := LatJobState.new()
				jst.records.base = 0.0
				l_nat.set_sim(s_nat)
				l_nat.set_run_unison(ru)
				for k: int in metas:
					jst.lanes[k] = metas[k]
					l_nat.set_lane(k, metas[k], PackedFloat64Array())
				for sim: RefCounted in [s_gd, s_nat]:
					sim.edge_mode = BeltSim.EDGE_STOP
					sim.step_to(0)
					_set_sim_lane(sim, 1, BeltSim.STRAIGHT, 1024, 8, -1024, 0)
					_set_sim_lane(sim, 9, BeltSim.STRAIGHT, 256, 8, 0, 0)
					_set_sim_lane(sim, 17, BeltSim.STRAIGHT, 256, 8, 256, 9)
					_set_sim_lane(sim, 25, BeltSim.STRAIGHT, 256, 8, 512, 17)
					_set_sim_lane(sim, 33, BeltSim.STRAIGHT, 256, 8, 768, 25)
					_set_sim_lane(sim, 41, BeltSim.STRAIGHT, 1024, 8, 1792, 33)
					sim.load_lane(9, 0, _full_sl(100, 1))
					sim.load_lane(17, 0, _full_sl(200, 1))
					sim.load_lane(25, 0, _full_sl(300, 1))
					sim.load_lane(33, 0, _full_sl(400, 1))
					sim.load_lane(41, 0, _full_sl(500, 1, 16, 0))
					sim.step_to(1)
				for k: int in keys_drawn:
					l_gd.note_read(k, 256, _full_sl(k * 10, 1))
					l_nat.note_read(k, 256, _full_sl(k * 10, 1))
				l_gd.drawn_tick = 1
				l_gd.update(jst, s_gd, 1, view, true, known, -1, false, false)
				l_nat.set_drawn_tick(1)
				l_nat.update(1, view, true, known, -1, false, false, 0.0, 0.16, true, true, true, true, true, true)
				# Open exit 9 -> 1, then use SLICES=2 (unison=false) to stagger pend_t between even (17,33) and odd (9,25) keys.
				for sim: RefCounted in [s_gd, s_nat]:
					_set_sim_lane(sim, 9, BeltSim.STRAIGHT, 256, 8, 0, 1)
					sim.step_to(2)
				BeltLattice.unison = false
				l_gd.drawn_tick = 2
				l_gd.update(jst, s_gd, 2, view, true, known, -1, false, false)
				l_nat.set_drawn_tick(2)
				l_nat.update(2, view, true, known, -1, false, false, 0.0, 0.16, true, true, true, false, true, true)
				for sim: RefCounted in [s_gd, s_nat]:
					sim.step_to(10)
				l_gd.drawn_tick = 10
				l_gd.update(jst, s_gd, 10, view, true, known, -1, false, false)
				l_nat.set_drawn_tick(10)
				l_nat.update(10, view, true, known, -1, false, false, 0.0, 0.16, true, true, true, false, true, true)
				# Re-enable unison=true and step to tick 19: (19 - 2)*8 = 136 > 128, (19 - 10)*8 = 72 <= 128.
				BeltLattice.unison = true
				for sim: RefCounted in [s_gd, s_nat]:
					sim.step_to(19)
				l_gd.drawn_tick = 19
				l_gd.update(jst, s_gd, 19, view, true, known, -1, false, false)
				l_nat.set_drawn_tick(19)
				l_nat.update(19, view, true, known, -1, false, false, 0.0, 0.16, true, true, true, true, true, true)
				for k: int in keys_drawn:
					var gd_v: int = (l_gd.drawn[k] as BeltLattice.Lane).v if l_gd.drawn.has(k) else -1
					var nat_v: int = l_nat.drawn_speed(k)
					if ru:
						check(gd_v == 8 and nat_v == 8,
							"native parity ru=true tick 19 lane %d moving (gd=%d, nat=%d)" % [k, gd_v, nat_v])
					else:
						check(gd_v == nat_v,
							"native parity ru=false tick 19 lane %d (gd=%d, nat=%d)" % [k, gd_v, nat_v])
			BeltLattice.unison = was_unison


## Part A2 (creep_step, the default): the same run starts flowing when its exit opens at tick 2. Every lane takes
## the belt's speed once its net flow is half of it, and with run_unison the run's lanes start on one tick.
func _test_step_start(metas: Dictionary, keys_drawn: Array, known: Dictionary, view: Rect2) -> void:
	var was := BeltLattice.creep_step
	BeltLattice.creep_step = true
	for ru: bool in [true, false]:
		BeltLattice.run_unison = ru
		var sim := BeltSim.new()
		sim.edge_mode = BeltSim.EDGE_STOP
		sim.step_to(0)
		_set_sim_lane(sim, 2, BeltSim.STRAIGHT, 256, 8, -1280, 0)
		_set_sim_lane(sim, 1, BeltSim.STRAIGHT, 1024, 8, -1024, 2)
		_set_sim_lane(sim, 9, BeltSim.STRAIGHT, 256, 8, 0, 1)
		_set_sim_lane(sim, 17, BeltSim.STRAIGHT, 256, 8, 256, 9)
		_set_sim_lane(sim, 25, BeltSim.STRAIGHT, 256, 8, 512, 17)
		_set_sim_lane(sim, 33, BeltSim.STRAIGHT, 256, 8, 768, 25)
		_set_sim_lane(sim, 41, BeltSim.STRAIGHT, 1024, 8, 1792, 33)
		sim.load_lane(2, 0, _full_sl(50, 1))
		sim.load_lane(1, 0, _full_sl(60, 1, 16, 0))
		sim.load_lane(9, 0, _full_sl(100, 1))
		sim.load_lane(17, 0, _full_sl(200, 1))
		sim.load_lane(25, 0, _full_sl(300, 1))
		sim.load_lane(33, 0, _full_sl(400, 1))
		sim.load_lane(41, 0, _full_sl(500, 1, 16, 0))
		sim.step_to(1)
		var lat := BeltLattice.new()
		var jst := LatJobState.new()
		jst.records.base = 0.0
		for k: int in metas:
			jst.lanes[k] = metas[k]
		for k: int in keys_drawn:
			lat.note_read(k, 256, _full_sl(k * 10, 1))
		lat.drawn_tick = 1
		lat.update(jst, sim, 1, view, true, known, -1, false, false)
		sim.edge_mode = BeltSim.EDGE_RUN_OFF
		sim.load_lane(2, 2, PackedInt64Array())
		var started := {}
		for t in range(2, 241, 2):
			sim.step_to(t)
			lat.drawn_tick = t
			lat.update(jst, sim, t, view, true, known, -1, false, false)
			for k: int in keys_drawn:
				var ln: BeltLattice.Lane = lat.drawn.get(k)
				if ln != null and ln.v == 8 and not started.has(k):
					started[k] = t
		check(started.size() == keys_drawn.size(), "step ru=%s: every lane of the flowing run takes the belt's speed: %s" % [ru, str(started)])
		if ru and started.size() == keys_drawn.size():
			var ts := {}
			for k: int in started:
				ts[started[k]] = true
			check(ts.size() == 1, "step ru=true: the run's lanes start on one tick: %s" % str(started))
	BeltLattice.creep_step = was


func _test_flow_gate_coherence() -> void:
	BeltLattice.creep = true
	BeltLattice.creep_flow = true
	var known := {1: [Vector3.ZERO, true, 0.07, 1]}
	var view := Rect2(-50.0, -50.0, 120.0, 120.0)
	var metas := {
		1: _meta(BeltSim.STRAIGHT, 2048, 8, -2048),
		9: _meta(BeltSim.STRAIGHT, 256, 8, 0),
		17: _meta(BeltSim.STRAIGHT, 256, 8, 256),
		25: _meta(BeltSim.STRAIGHT, 256, 8, 512),
		33: _meta(BeltSim.STRAIGHT, 2048, 8, 2560),
	}

	for ru: bool in [true, false]:
		BeltLattice.run_unison = ru
		var sim := BeltSim.new()
		sim.edge_mode = BeltSim.EDGE_RUN_OFF
		sim.step_to(0)
		_set_sim_lane(sim, 1, BeltSim.STRAIGHT, 2048, 8, -2048, 0)
		_set_sim_lane(sim, 9, BeltSim.STRAIGHT, 256, 8, 0, 1)
		_set_sim_lane(sim, 17, BeltSim.STRAIGHT, 256, 8, 256, 9)
		_set_sim_lane(sim, 25, BeltSim.STRAIGHT, 256, 8, 512, 17)
		_set_sim_lane(sim, 33, BeltSim.STRAIGHT, 2048, 8, 2560, 25)
		sim.load_lane(9, 0, _full_sl(100, 1))
		sim.load_lane(17, 0, _full_sl(200, 1))
		sim.load_lane(25, 0, _full_sl(300, 1))
		sim.load_lane(33, 0, _full_sl(400, 1, 32, 0))
		sim.step_to(20)

		var lat := BeltLattice.new()
		var jst := LatJobState.new()
		jst.records.base = 0.0
		for k: int in metas:
			jst.lanes[k] = metas[k]
		for k: int in [9, 17, 25]:
			lat.note_read(k, 256, _full_sl(k * 10, 1))
		# Let moving_since cross SETTLE_GAPS so 9, 17, 25 are all drawn moving at v=8.
		lat.drawn_tick = 20
		lat.update(jst, sim, 20, view, true, known, -1, false, false)
		sim.step_to(37)
		lat.drawn_tick = 37
		lat.update(jst, sim, 37, view, true, known, -1, false, false)
		for k: int in [9, 17, 25]:
			check(lat.drawn.has(k) and (lat.drawn[k] as BeltLattice.Lane).v == 8,
				"flow_gate setup lane %d moving v=8 (ru=%s)" % [k, ru])

		# Set lane 17's flow_q low (< FLOW_GATE=1000) while neighbors 9 and 25 are actively flowing (>= 1000).
		(lat.drawn[9] as BeltLattice.Lane).flow_q = 1500
		(lat.drawn[9] as BeltLattice.Lane).flow_t = 160
		(lat.drawn[17] as BeltLattice.Lane).flow_q = 100
		(lat.drawn[17] as BeltLattice.Lane).flow_t = 160
		(lat.drawn[25] as BeltLattice.Lane).flow_q = 1500
		(lat.drawn[25] as BeltLattice.Lane).flow_t = 160

		sim.step_to(160)
		lat.drawn_tick = 160
		lat.update(jst, sim, 160, view, true, known, -1, false, false)
		var ln17: BeltLattice.Lane = lat.drawn[17]
		if ru:
			check(ln17.v == 8 and not ln17.gated,
				"ru=true: isolated low-flow_q lane 17 stays moving with flowing chain (v=%d, gated=%s)" % [ln17.v, ln17.gated])
		else:
			check(ln17.v == 0 and ln17.gated,
				"ru=false: isolated low-flow_q lane 17 freezes alone (v=%d, gated=%s)" % [ln17.v, ln17.gated])

	# When ALL lanes in the moving run have flow_q < FLOW_GATE, run_unison=true still gates them together.
	BeltLattice.run_unison = true
	var sim_all := BeltSim.new()
	sim_all.edge_mode = BeltSim.EDGE_RUN_OFF
	sim_all.step_to(0)
	_set_sim_lane(sim_all, 1, BeltSim.STRAIGHT, 2048, 8, -2048, 0)
	_set_sim_lane(sim_all, 9, BeltSim.STRAIGHT, 256, 8, 0, 1)
	_set_sim_lane(sim_all, 17, BeltSim.STRAIGHT, 256, 8, 256, 9)
	_set_sim_lane(sim_all, 33, BeltSim.STRAIGHT, 2048, 8, 2304, 17)
	sim_all.load_lane(9, 0, _full_sl(100, 1))
	sim_all.load_lane(17, 0, _full_sl(200, 1))
	sim_all.load_lane(33, 0, _full_sl(400, 1, 32, 0))
	sim_all.step_to(20)
	var lat_all := BeltLattice.new()
	var jst_all := LatJobState.new()
	jst_all.records.base = 0.0
	for k: int in [1, 9, 17, 33]:
		jst_all.lanes[k] = metas[k]
	for k: int in [9, 17]:
		lat_all.note_read(k, 256, _full_sl(k * 10, 1))
	lat_all.drawn_tick = 20
	lat_all.update(jst_all, sim_all, 20, view, true, known, -1, false, false)
	sim_all.step_to(37)
	lat_all.drawn_tick = 37
	lat_all.update(jst_all, sim_all, 37, view, true, known, -1, false, false)
	for k: int in [9, 17]:
		(lat_all.drawn[k] as BeltLattice.Lane).flow_q = 100
		(lat_all.drawn[k] as BeltLattice.Lane).flow_t = 160
	sim_all.step_to(160)
	lat_all.drawn_tick = 160
	lat_all.update(jst_all, sim_all, 160, view, true, known, -1, false, false)
	check((lat_all.drawn[9] as BeltLattice.Lane).gated and (lat_all.drawn[17] as BeltLattice.Lane).gated,
		"ru=true: when whole chain has flow_q < FLOW_GATE, whole chain still gates")


func _test_close_behind_tunnel_bridge() -> void:
	var known := {1: [Vector3.ZERO, true, 0.07, 1], 2: [Vector3.ZERO, true, 0.07, 2]}
	var view := Rect2(-50.0, -50.0, 120.0, 120.0)
	# Chain: 41 -> 33 -> 25 (UG_HIDDEN) -> 17 (UG_VISIBLE, undrawn) -> 9 -> 0
	var metas := {
		9: _meta(BeltSim.STRAIGHT, 256, 8, 0),
		17: _meta(BeltSim.UG_VISIBLE, 256, 8, 256),
		25: _meta(BeltSim.UG_HIDDEN, 256, 8, 512),
		33: _meta(BeltSim.STRAIGHT, 256, 8, 768),
		41: _meta(BeltSim.STRAIGHT, 256, 8, 1024),
	}

	for ru: bool in [true, false]:
		BeltLattice.run_unison = ru
		var sim := BeltSim.new()
		sim.edge_mode = BeltSim.EDGE_STOP
		sim.step_to(0)
		_set_sim_lane(sim, 9, BeltSim.STRAIGHT, 256, 8, 0, 0)
		_set_sim_lane(sim, 17, BeltSim.UG_VISIBLE, 256, 8, 256, 9)
		_set_sim_lane(sim, 25, BeltSim.UG_HIDDEN, 256, 8, 512, 17)
		_set_sim_lane(sim, 33, BeltSim.STRAIGHT, 256, 8, 768, 25)
		_set_sim_lane(sim, 41, BeltSim.STRAIGHT, 256, 8, 1024, 33)
		for k: int in [9, 17, 25, 33, 41]:
			sim.load_lane(k, 0, _full_sl(k * 10, 1))
		sim.step_to(1)

		var lat := BeltLattice.new()
		var jst := LatJobState.new()
		jst.records.base = 0.0
		for k: int in metas:
			jst.lanes[k] = metas[k]
		# Draw 9, 33, 41 standing; leave 17 & 25 undrawn (2-lane underground tunnel gap).
		for k: int in [9, 33, 41]:
			lat.note_read(k, 256, _full_sl(k * 10, 1))
		lat.drawn_tick = 1
		lat.update(jst, sim, 1, view, true, known, -1, false, false)
		check(lat.drawn.has(9) and not lat.drawn.has(17) and not lat.drawn.has(25) and lat.drawn.has(33) and lat.drawn.has(41),
			"tunnel setup: 9,33,41 drawn and 17,25 undrawn (ru=%s)" % ru)
		check(int(lat.sim_feeds.get(9, 0)) == 17 and int(lat.sim_feeds.get(17, 0)) == 25 and int(lat.sim_feeds.get(25, 0)) == 33,
			"sim_feeds populated across tunnel gap (ru=%s)" % ru)

		lat.hole(9, 50, 0, false)
		var ln33: BeltLattice.Lane = lat.drawn[33]
		var ln41: BeltLattice.Lane = lat.drawn[41]
		if ru:
			check(ln33.slide_at == 50 and ln41.slide_at == 50,
				"ru=true: _close_behind bridged 2-lane tunnel gap to slide 33 & 41 (slide_at=%d,%d)" % [ln33.slide_at, ln41.slide_at])
		else:
			check(ln33.slide_at == -1 and ln41.slide_at == -1,
				"ru=false: _close_behind stopped at tunnel gap (slide_at=%d,%d)" % [ln33.slide_at, ln41.slide_at])

	# Item mismatch guard: item 2 upstream does NOT bridge from item 1 lane 9.
	BeltLattice.run_unison = true
	var sim_mix := BeltSim.new()
	sim_mix.edge_mode = BeltSim.EDGE_STOP
	sim_mix.step_to(0)
	_set_sim_lane(sim_mix, 9, BeltSim.STRAIGHT, 256, 8, 0, 0)
	_set_sim_lane(sim_mix, 17, BeltSim.UG_VISIBLE, 256, 8, 256, 9)
	_set_sim_lane(sim_mix, 25, BeltSim.UG_HIDDEN, 256, 8, 512, 17)
	_set_sim_lane(sim_mix, 33, BeltSim.STRAIGHT, 256, 8, 768, 25)
	sim_mix.load_lane(9, 0, _full_sl(90, 1))
	sim_mix.load_lane(17, 0, _full_sl(170, 1))
	sim_mix.load_lane(25, 0, _full_sl(250, 2))
	sim_mix.load_lane(33, 0, _full_sl(330, 2))
	sim_mix.step_to(1)
	var lat_mix := BeltLattice.new()
	var jst_mix := LatJobState.new()
	jst_mix.records.base = 0.0
	for k: int in [9, 17, 25, 33]:
		jst_mix.lanes[k] = metas[k]
	lat_mix.note_read(9, 256, _full_sl(90, 1))
	lat_mix.note_read(33, 256, _full_sl(330, 2))
	lat_mix.drawn_tick = 1
	lat_mix.update(jst_mix, sim_mix, 1, view, true, known, -1, false, false)
	lat_mix.hole(9, 50, 0, false)
	check((lat_mix.drawn[33] as BeltLattice.Lane).slide_at == -1,
		"ru=true: _close_behind does not bridge across item mismatch (1 vs 2)")


func _initialize() -> void:
	NativeLibrary.ensure()
	var was_ru := BeltLattice.run_unison
	var was_creep := BeltLattice.creep
	var was_creep_flow := BeltLattice.creep_flow
	var was_step := BeltLattice.creep_step
	_test_flags()
	_test_staggered_start_unison()
	_test_flow_gate_coherence()
	_test_close_behind_tunnel_bridge()
	BeltLattice.run_unison = was_ru
	BeltLattice.creep = was_creep
	BeltLattice.creep_flow = was_creep_flow
	BeltLattice.creep_step = was_step
	print("belt_lattice_unison_test: %d checks, %d fails" % [checks, fails])
	quit(1 if fails > 0 else 0)
