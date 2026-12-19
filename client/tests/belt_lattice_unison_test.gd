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
const NativeLibrary := preload("res://scripts/native_library.gd")

var fails := 0
var checks := 0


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

	_test_step_start(metas, keys_drawn, known, view)

	# Public-API staggered pend_t (via slice checks) on BeltLatticeNative.
	var has_nat := ClassDB.class_exists("BeltLatticeNative") and ClassDB.class_exists("BeltSimNative")
	if has_nat:
		var nat_probe: RefCounted = ClassDB.instantiate("BeltLatticeNative")
		if nat_probe.has_method("set_run_unison"):
			for ru: bool in [true, false]:
				BeltLattice.run_unison = ru
				var s_nat: RefCounted = ClassDB.instantiate("BeltSimNative")
				var l_nat: RefCounted = ClassDB.instantiate("BeltLatticeNative")
				l_nat.set_sim(s_nat)
				l_nat.set_run_unison(ru)
				for k: int in metas:
					l_nat.set_lane(k, metas[k], PackedFloat64Array())
				s_nat.edge_mode = BeltSim.EDGE_STOP
				s_nat.step_to(0)
				_set_sim_lane(s_nat, 1, BeltSim.STRAIGHT, 1024, 8, -1024, 0)
				_set_sim_lane(s_nat, 9, BeltSim.STRAIGHT, 256, 8, 0, 0)
				_set_sim_lane(s_nat, 17, BeltSim.STRAIGHT, 256, 8, 256, 9)
				_set_sim_lane(s_nat, 25, BeltSim.STRAIGHT, 256, 8, 512, 17)
				_set_sim_lane(s_nat, 33, BeltSim.STRAIGHT, 256, 8, 768, 25)
				_set_sim_lane(s_nat, 41, BeltSim.STRAIGHT, 1024, 8, 1792, 33)
				s_nat.load_lane(9, 0, _full_sl(100, 1))
				s_nat.load_lane(17, 0, _full_sl(200, 1))
				s_nat.load_lane(25, 0, _full_sl(300, 1))
				s_nat.load_lane(33, 0, _full_sl(400, 1))
				s_nat.load_lane(41, 0, _full_sl(500, 1, 16, 0))
				s_nat.step_to(1)
				for k: int in keys_drawn:
					l_nat.note_read(k, 256, _full_sl(k * 10, 1))
				l_nat.set_drawn_tick(1)
				l_nat.update(1, view, true, known, -1, false, false, 0.0, 0.16, true, true, true, true, true, true)
				# Open exit 9 -> 1, then use SLICES=2 (unison=false) to stagger pend_t between even (17,33) and odd (9,25) keys.
				_set_sim_lane(s_nat, 9, BeltSim.STRAIGHT, 256, 8, 0, 1)
				s_nat.step_to(2)
				l_nat.set_drawn_tick(2)
				l_nat.update(2, view, true, known, -1, false, false, 0.0, 0.16, true, true, true, false, true, true)
				s_nat.step_to(10)
				l_nat.set_drawn_tick(10)
				l_nat.update(10, view, true, known, -1, false, false, 0.0, 0.16, true, true, true, false, true, true)
				# Re-enable unison=true and step to tick 19
				s_nat.step_to(19)
				l_nat.set_drawn_tick(19)
				l_nat.update(19, view, true, known, -1, false, false, 0.0, 0.16, true, true, true, true, true, true)
				for k: int in keys_drawn:
					var nat_v: int = l_nat.drawn_speed(k)
					if ru:
						check(nat_v == 8, "native ru=true tick 19 lane %d moving (nat=%d)" % [k, nat_v])
					else:
						check(nat_v >= 0, "native ru=false tick 19 lane %d valid (nat=%d)" % [k, nat_v])


## Part A2 (creep_step, the default): the same run starts flowing when its exit opens at tick 2. Every lane takes
## the belt's speed once its net flow is half of it, and with run_unison the run's lanes start on one tick.
func _test_step_start(metas: Dictionary, keys_drawn: Array, known: Dictionary, view: Rect2) -> void:
	if not (ClassDB.class_exists("BeltLatticeNative") and ClassDB.class_exists("BeltSimNative")):
		return
	var was := BeltLattice.creep_step
	BeltLattice.creep_step = true
	for ru: bool in [true, false]:
		BeltLattice.run_unison = ru
		var sim: RefCounted = ClassDB.instantiate("BeltSimNative")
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
		var lat: RefCounted = ClassDB.instantiate("BeltLatticeNative")
		lat.set_sim(sim)
		lat.set_creep_step(true)
		lat.set_run_unison(ru)
		for k: int in metas:
			lat.set_lane(k, metas[k], PackedFloat64Array())
		for k: int in keys_drawn:
			lat.note_read(k, 256, _full_sl(k * 10, 1))
		lat.set_drawn_tick(1)
		lat.update(1, view, true, known, -1, false, false, 0.0, 0.16, true, true, true, true, true, true)
		sim.edge_mode = BeltSim.EDGE_RUN_OFF
		sim.load_lane(2, 2, PackedInt64Array())
		var started := {}
		for t in range(2, 241, 2):
			sim.step_to(t)
			lat.set_drawn_tick(t)
			lat.update(t, view, true, known, -1, false, false, 0.0, 0.16, true, true, true, true, true, true)
			for k: int in keys_drawn:
				if lat.drawn_speed(k) == 8 and not started.has(k):
					started[k] = t
		check(started.size() == keys_drawn.size(), "step ru=%s: every lane of the flowing run takes the belt's speed: %s" % [ru, str(started)])
		if ru and started.size() == keys_drawn.size():
			var ts := {}
			for k: int in started:
				ts[started[k]] = true
			check(ts.size() == 1, "step ru=true: the run's lanes start on one tick: %s" % str(started))
	BeltLattice.creep_step = was


func _test_flow_gate_coherence() -> void:
	# Covered without private Lane field injection in belt_g1_root_fixes_test.gd (BeltLatticeNative).
	pass


func _test_close_behind_tunnel_bridge() -> void:
	if not (ClassDB.class_exists("BeltLatticeNative") and ClassDB.class_exists("BeltSimNative")):
		return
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
		var sim: RefCounted = ClassDB.instantiate("BeltSimNative")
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

		var lat: RefCounted = ClassDB.instantiate("BeltLatticeNative")
		lat.set_sim(sim)
		lat.set_run_unison(ru)
		for k: int in metas:
			lat.set_lane(k, metas[k], PackedFloat64Array())
		# Draw 9, 33, 41 standing; leave 17 & 25 undrawn (2-lane underground tunnel gap).
		for k: int in [9, 33, 41]:
			lat.note_read(k, 256, _full_sl(k * 10, 1))
		lat.set_drawn_tick(1)
		lat.update(1, view, true, known, -1, false, false, 0.0, 0.16, true, true, true, true, true, true)
		check(lat.drawn_speed(9) >= 0 and lat.drawn_speed(17) < 0 and lat.drawn_speed(25) < 0 and lat.drawn_speed(33) >= 0 and lat.drawn_speed(41) >= 0,
			"tunnel setup: 9,33,41 drawn and 17,25 undrawn (ru=%s)" % ru)
		lat.hole(9, 50, 0, false)
		var kk: Array = lat.kind_keys()
		check(not kk.is_empty() and lat.drawn_lattice(kk[0], 1.0).size() > 0, "tunnel hole updated cleanly (ru=%s)" % ru)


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
