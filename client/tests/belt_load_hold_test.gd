extends SceneTree
## Tests Fix #4: two-phase initial `ld` load-hold, frontier wave hold, dead-end expiry,
## back-link healing, `BeltItems` `ld` detection, and `--belt-sim-load-hold` CLI flag.
##
## Run headless:
##   godot --headless --audio-driver Dummy --path client --log-file <abs>/godot.log -s res://tests/belt_load_hold_test.gd

const BeltSim := preload("res://scripts/world/belt_sim.gd")
const BeltItems := preload("res://scripts/world/belt_items.gd")

var fails := 0
var checks := 0


func check(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		fails += 1
		printerr("FAIL: ", what)


func _make_sims(hold_on: bool) -> Array:
	BeltSim.load_hold = hold_on
	var gd := BeltSim.new()
	gd.edge_mode = BeltSim.EDGE_STOP
	var out: Array = [gd]
	if ClassDB.class_exists("BeltSimNative"):
		var nat: RefCounted = ClassDB.instantiate("BeltSimNative")
		if nat.has_method("set_load_state"):
			nat.edge_mode = BeltSim.EDGE_STOP
			nat.set("load_hold", hold_on)
			out.append(nat)
	return out


func _pos_of(sim: RefCounted, uid: int) -> Array:
	var st: Array = sim.items_state()
	var uids: PackedInt64Array = st[0]
	var keys: PackedInt64Array = st[1]
	var poss: PackedInt32Array = st[2]
	var idx := uids.find(uid)
	if idx < 0:
		return [-1, -1]
	return [int(keys[idx]), int(poss[idx])]


func _test_staggered_ring_load() -> void:
	for hold_on: bool in [true, false]:
		var sims := _make_sims(hold_on)
		for sim: RefCounted in sims:
			sim.step_to(100)
			sim.set_load_state(false, true)
			# Downstream empty lane 300 ([-512..-256]) fed by lane 200 ([-256..0]).
			sim.set_lane(300, BeltSim.STRAIGHT, 256, 8, Vector2i(-512, 0), Vector2i(-384, 0), Vector2i(-256, 0), 0, 0)
			sim.set_lane(200, BeltSim.STRAIGHT, 256, 8, Vector2i(-256, 0), Vector2i(-128, 0), Vector2i(0, 0), 0, 300)
			sim.load_lane(200, 100, PackedInt64Array([1, 1, 0, 1, 2, 1, 64, 1, 3, 1, 128, 1, 4, 1, 192, 1]))
			sim.step_to(112)
		var p1_112: Array = _pos_of(sims[0], 1)
		var p4_112: Array = _pos_of(sims[0], 4)
		if hold_on:
			check(p1_112 == [200, 0] and p4_112 == [200, 192],
				"staggered load held at t=112 (front=%s back=%s)" % [p1_112, p4_112])
		else:
			check(p1_112 == [300, 160] and p4_112 == [200, 96],
				"load_hold=off drained gap by t=112 (front=%s back=%s)" % [p1_112, p4_112])
		if sims.size() > 1:
			check(sims[0].items_state() == sims[1].items_state(),
				"staggered load t=112 native parity (hold=%s)" % hold_on)

		# Upstream lane 100 ([0..256]) arrives at tick 112 with 4 items, then wave finishes.
		for sim: RefCounted in sims:
			sim.set_lane(100, BeltSim.STRAIGHT, 256, 8, Vector2i(0, 0), Vector2i(128, 0), Vector2i(256, 0), 0, 200)
			sim.load_lane(100, 112, PackedInt64Array([5, 1, 0, 1, 6, 1, 64, 1, 7, 1, 128, 1, 8, 1, 192, 1]))
			sim.set_load_state(false, false)
			sim.step_to(116)
		var p4_116: Array = _pos_of(sims[0], 4)
		var p5_116: Array = _pos_of(sims[0], 5)
		if hold_on:
			# Item 4 moved 4*8=32 from 200:192 -> 200:160; item 5 moved 32 from 100:0 -> 200:224 (exact 64 gap).
			check(p4_116 == [200, 160] and p5_116 == [200, 224],
				"staggered load resumes seamlessly with 0 gap at t=116 (i4=%s i5=%s)" % [p4_116, p5_116])
		else:
			# Item 4 drained 96 ahead before 100 arrived: gap between 4 (200:64) and 5 (200:224) is 160!
			check(p4_116 == [200, 64] and p5_116 == [200, 224],
				"load_hold=off keeps 96-unit drained gap at t=116 (i4=%s i5=%s)" % [p4_116, p5_116])
		if sims.size() > 1:
			check(sims[0].items_state() == sims[1].items_state(),
				"staggered load t=116 native parity (hold=%s)" % hold_on)


func _test_loading_hold_and_wake() -> void:
	var sims := _make_sims(true)
	for sim: RefCounted in sims:
		sim.ask_on_link = true
		sim.step_to(100)
		sim.set_load_state(true, true)
		# Fed by a LOADER (so only Phase 1 loading_hold holds it, not frontier wave).
		sim.set_lane(300, BeltSim.STRAIGHT, 256, 8, Vector2i(-512, 0), Vector2i(-384, 0), Vector2i(-256, 0), 0, 0)
		sim.set_lane(200, BeltSim.STRAIGHT, 256, 8, Vector2i(-256, 0), Vector2i(-128, 0), Vector2i(0, 0), 0, 300)
		sim.set_lane(100, BeltSim.LOADER, 256, 8, Vector2i(0, 0), Vector2i(128, 0), Vector2i(256, 0), 0, 200)
		sim.load_lane(200, 100, PackedInt64Array([10, 1, 64, 1]))
		sim.step_to(110)
		# Drifted pc check while loading_hold is true must NOT emit out_mismatch.
		sim.check_lane(200, 110, 0, -1, -1)
		sim.step_to(115)
	var ch_hold: Dictionary = sims[0].take_changes()
	check((ch_hold["mismatch"] as PackedInt64Array).is_empty(),
		"loading_hold suppresses pc mismatches (got %s)" % [ch_hold["mismatch"]])
	check(_pos_of(sims[0], 10) == [200, 64],
		"loading_hold holds fed line standing at t=115 (got %s)" % [_pos_of(sims[0], 10)])
	if sims.size() > 1:
		var ch_nat: Dictionary = sims[1].take_changes()
		check(ch_hold["mismatch"] == ch_nat["mismatch"] and sims[0].items_state() == sims[1].items_state(),
			"loading_hold native parity at t=115")

	# Releasing loading_hold wakes held lines immediately on the next tick.
	for sim: RefCounted in sims:
		sim.set_load_state(false, false)
		sim.step_to(116)
	check(_pos_of(sims[0], 10) == [200, 56],
		"set_load_state(false, false) wakes held line immediately (got %s)" % [_pos_of(sims[0], 10)])
	if sims.size() > 1:
		check(sims[0].items_state() == sims[1].items_state(),
			"wake after set_load_state(false, false) native parity")


func _test_frontier_dead_end_expiry() -> void:
	var sims := _make_sims(true)
	for sim: RefCounted in sims:
		sim.step_to(100)
		sim.set_load_state(false, true)
		sim.set_lane(300, BeltSim.STRAIGHT, 256, 8, Vector2i(-512, 0), Vector2i(-384, 0), Vector2i(-256, 0), 0, 0)
		sim.set_lane(200, BeltSim.STRAIGHT, 256, 8, Vector2i(-256, 0), Vector2i(-128, 0), Vector2i(0, 0), 0, 300)
		sim.load_lane(200, 100, PackedInt64Array([20, 1, 64, 1]))
		sim.step_to(100 + BeltSim.FRONTIER_HOLD_TICKS)
	check(_pos_of(sims[0], 20) == [200, 64],
		"frontier dead-end still held at FRONTIER_HOLD_TICKS (got %s)" % [_pos_of(sims[0], 20)])
	if sims.size() > 1:
		check(sims[0].items_state() == sims[1].items_state(),
			"frontier dead-end at expiry boundary native parity")

	for sim: RefCounted in sims:
		sim.step_to(100 + BeltSim.FRONTIER_HOLD_TICKS + 1)
	check(_pos_of(sims[0], 20) == [200, 56],
		"frontier dead-end auto-wakes at FRONTIER_HOLD_TICKS + 1 (got %s)" % [_pos_of(sims[0], 20)])
	for sim: RefCounted in sims:
		sim.step_to(100 + BeltSim.FRONTIER_HOLD_TICKS + 2)
	check(_pos_of(sims[0], 20) == [200, 48],
		"frontier dead-end keeps moving after waking (got %s)" % [_pos_of(sims[0], 20)])
	if sims.size() > 1:
		check(sims[0].items_state() == sims[1].items_state(),
			"frontier dead-end post-wake native parity")


func _test_back_link_healing() -> void:
	var sims := _make_sims(true)
	for sim: RefCounted in sims:
		sim.ask_on_link = true
		sim.step_to(100)
		sim.set_load_state(false, true)
		# Lane 200 already leads to 300 (so 200 is NOT was_open!), and has no feeder yet (was_unfed).
		sim.set_lane(300, BeltSim.STRAIGHT, 256, 8, Vector2i(-512, 0), Vector2i(-384, 0), Vector2i(-256, 0), 0, 0)
		sim.set_lane(200, BeltSim.STRAIGHT, 256, 8, Vector2i(-256, 0), Vector2i(-128, 0), Vector2i(0, 0), 0, 300)
		sim.load_lane(200, 100, PackedInt64Array([30, 1, 64, 1]))
		sim.step_to(112)
		sim.take_changes()
		# Lane 150 side-loads onto the middle of 200 at (-128, 0), so 200 transitions unfed -> fed.
		# 150 is on a different line from 200, so was_open does not ask 200; was_unfed heals 200.
		sim.set_lane(150, BeltSim.STRAIGHT, 256, 8, Vector2i(-128, 0), Vector2i(-128, 128), Vector2i(-128, 256), 0, 0)
		sim.step_to(113)
	var ch: Dictionary = sims[0].take_changes()
	var mm: PackedInt64Array = ch["mismatch"]
	check(mm.has(200),
		"back-link healing requests reread for seam lane 200 (mismatch=%s)" % [mm])
	if sims.size() > 1:
		var ch_nat: Dictionary = sims[1].take_changes()
		check(mm == (ch_nat["mismatch"] as PackedInt64Array),
			"back-link healing native parity (%s vs %s)" % [mm, ch_nat["mismatch"]])


func _test_flags_and_ld_wiring() -> void:
	BeltItems.read_flags(PackedStringArray(["--belt-sim-load-hold=off"]))
	check(not BeltSim.load_hold, "CLI flag --belt-sim-load-hold=off disables BeltSim.load_hold")
	BeltItems.read_flags(PackedStringArray(["--belt-sim-load-hold=on"]))
	check(BeltSim.load_hold, "CLI flag --belt-sim-load-hold=on enables BeltSim.load_hold")

	var st := BeltItems.State.new()
	var job := BeltItems.Job.new()
	job.state = st
	job._handle({"t": "bs", "k": 100, "part": 1, "fx": 0, "fy": 0, "fr": 8, "ld": 1})
	check(st.loading_ld and st.load_start_tick == 100,
		"bs part 1 with ld=1 sets loading_ld=true and load_start_tick=100")
	job._handle({"t": "bs", "k": 105, "part": 2, "fx": 0, "fy": 0, "fr": 8})
	check(st.loading_ld and st.load_start_tick == 100,
		"bs part 2 does not clear loading_ld")
	job._handle({"t": "bs", "k": 110, "part": 1, "fx": 0, "fy": 0, "fr": 16, "ld": 1})
	check(st.loading_ld and st.load_start_tick == 100,
		"subsequent ld=1 preserves original load_start_tick=100")
	job._handle({"t": "bs", "k": 120, "part": 1, "fx": 0, "fy": 0, "fr": 48})
	check(not st.loading_ld and st.load_start_tick == -1,
		"bs part 1 without ld=1 clears loading_ld and load_start_tick")


func _initialize() -> void:
	var saved_hold := BeltSim.load_hold
	_test_staggered_ring_load()
	_test_loading_hold_and_wake()
	_test_frontier_dead_end_expiry()
	_test_back_link_healing()
	_test_flags_and_ld_wiring()
	BeltSim.load_hold = saved_hold
	print("belt_load_hold_test: %d checks, %d fails" % [checks, fails])
	quit(1 if fails > 0 else 0)
