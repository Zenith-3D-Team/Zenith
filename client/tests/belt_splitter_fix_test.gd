extends SceneTree
## Tests all 4 phases of splitter & full-lane anti-blink fixes across GDScript and C++ twins:
##   1. _in_holds 16-tick TTL
##   2. _split_timing count mismatch guard
##   3. lane_tails not hopping onto SPLIT_OUT
##   4. _rescue SPLIT_IN non-deletion + _dead_end SPLIT_OUT exclusion + _split_put hint toggle latch
##   5. BeltLattice note_check K=2 hysteresis & held-mask !has hysteresis
##   6. Count-collapse urgent bre wake (GDScript Job & BeltDrawNative) & skip_to priority ordering
##
## Run headless:
##   godot --headless --audio-driver Dummy --path client --log-file <abs>/godot.log -s res://tests/belt_splitter_fix_test.gd

const BeltSim := preload("res://scripts/world/belt_sim.gd")
const BeltLattice := preload("res://scripts/world/belt_lattice.gd")
const BeltItems := preload("res://scripts/world/belt_items.gd")
const BeltRecords := preload("res://scripts/world/belt_records.gd")
const Switches := preload("res://scripts/switches.gd")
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


func _make_sims(fix_on: bool) -> Array:
	BeltSim.splitter_fix = fix_on
	BeltSim.same_line_swap = true
	BeltSim.pc_splitter_only = true
	var gd := BeltSim.new()
	gd.edge_mode = BeltSim.EDGE_STOP
	var out: Array = [gd]
	if ClassDB.class_exists("BeltSimNative"):
		var nat: RefCounted = ClassDB.instantiate("BeltSimNative")
		nat.edge_mode = BeltSim.EDGE_STOP
		nat.set("splitter_fix", fix_on)
		if nat.has_method("set_same_line_swap"):
			nat.set("same_line_swap", true)
		if nat.has_method("set_pc_splitter_only"):
			nat.set("pc_splitter_only", true)
		out.append(nat)
	return out


func _make_sims_v2(fix_on: bool, same_line: bool, pc_split_only: bool) -> Array:
	BeltSim.splitter_fix = fix_on
	BeltSim.same_line_swap = same_line
	BeltSim.pc_splitter_only = pc_split_only
	var gd := BeltSim.new()
	gd.edge_mode = BeltSim.EDGE_STOP
	var out: Array = [gd]
	if ClassDB.class_exists("BeltSimNative"):
		var nat: RefCounted = ClassDB.instantiate("BeltSimNative")
		if nat.has_method("set_same_line_swap") and nat.has_method("set_pc_splitter_only"):
			nat.edge_mode = BeltSim.EDGE_STOP
			nat.set("splitter_fix", fix_on)
			nat.set("same_line_swap", same_line)
			nat.set("pc_splitter_only", pc_split_only)
			out.append(nat)
	return out


func _setup_splitter(sims: Array) -> void:
	# Splitter unit 10: half 0 side 0 (in=81, out=85), half 1 side 0 (in=83, out=87).
	# Upstream feeder 97 -> 81; downstream 85 -> 105, 87 -> 107.
	for sim: RefCounted in sims:
		sim.step_to(0)
		sim.set_lane(97, BeltSim.STRAIGHT, 256, 8, Vector2i(256, 256), Vector2i(384, 256), Vector2i(512, 256), 0, 81)
		sim.set_lane(81, BeltSim.SPLIT_IN, 128, 8, Vector2i(128, 256), Vector2i(192, 256), Vector2i(256, 256), 0, 0)
		sim.set_lane(83, BeltSim.SPLIT_IN, 128, 8, Vector2i(128, 512), Vector2i(192, 512), Vector2i(256, 512), 0, 0)
		sim.set_lane(85, BeltSim.SPLIT_OUT, 128, 8, Vector2i(0, 256), Vector2i(64, 256), Vector2i(128, 256), 0, 105)
		sim.set_lane(87, BeltSim.SPLIT_OUT, 128, 8, Vector2i(0, 512), Vector2i(64, 512), Vector2i(128, 512), 0, 107)
		sim.set_lane(105, BeltSim.STRAIGHT, 256, 8, Vector2i(-256, 256), Vector2i(-128, 256), Vector2i(0, 256), 0, 0)
		sim.set_lane(107, BeltSim.STRAIGHT, 256, 8, Vector2i(-256, 512), Vector2i(-128, 512), Vector2i(0, 512), 0, 0)


func _test_in_holds_ttl() -> void:
	for fix_on: bool in [true, false]:
		var sims := _make_sims(fix_on)
		_setup_splitter(sims)
		for sim: RefCounted in sims:
			sim.step_to(100)
			sim.hold_input(81, 100, PackedInt64Array([10, 1, 8, 1]))
			sim.step_to(115)
		var gd_st15: Array = sims[0].items_state()
		check((gd_st15[0] as PackedInt64Array).has(10) and int(gd_st15[1][0]) == 81,
			"in_holds TTL t=115 (<16): item 10 held on SPLIT_IN (fix=%s)" % fix_on)
		if sims.size() > 1:
			check(gd_st15 == sims[1].items_state() and sims[0].n_held == sims[1].n_held,
				"in_holds TTL t=115 parity (fix=%s)" % fix_on)
		for sim: RefCounted in sims:
			sim.step_to(116)
		var gd_st16: Array = sims[0].items_state()
		var lane_at_16 := int(gd_st16[1][0])
		if fix_on:
			check(lane_at_16 == 85 or lane_at_16 == 87,
				"in_holds TTL t=116 (>=16): hold expired and item 10 crossed to %d" % lane_at_16)
		else:
			check(lane_at_16 == 81,
				"in_holds TTL=off t=116: item 10 remained frozen on SPLIT_IN (%d)" % lane_at_16)
		if sims.size() > 1:
			check(gd_st16 == sims[1].items_state() and sims[0].n_held == sims[1].n_held,
				"in_holds TTL t=116 parity (fix=%s)" % fix_on)


func _test_split_timing_count_guard() -> void:
	for fix_on: bool in [true, false]:
		var sims := _make_sims(fix_on)
		_setup_splitter(sims)
		for sim: RefCounted in sims:
			sim.step_to(10)
			# Simulation has items 201, 202 on SPLIT_IN (81) and feeder (97), while SPLIT_OUT (85) is starved (0 items).
			sim.load_lane(81, 10, PackedInt64Array([201, 1, 32, 1]))
			sim.load_lane(97, 10, PackedInt64Array([202, 1, 64, 1]))
			sim.step_to(11)
			# Read of SPLIT_OUT (85) reports 2 items that sim has on 81 & 97 (or same splitter / next).
			# Put 201 on 81 (same splitter) and 202 on 105 (next of 85) so old _split_timing matches all!
			sim.load_lane(105, 11, PackedInt64Array([202, 1, 200, 1]))
			sim.step_to(11)
			sim.load_lane(85, 12, PackedInt64Array([202, 1, 16, 1, 201, 1, 80, 1]))
			sim.step_to(12)
		var gd_st: Array = sims[0].items_state()
		var uids: PackedInt64Array = gd_st[0]
		var keys: PackedInt64Array = gd_st[1]
		var on_85 := 0
		for j in uids.size():
			if int(keys[j]) == 85:
				on_85 += 1
		if fix_on:
			check(on_85 == 2 and sims[0].n_reconciled == 0,
				"split_timing count guard: starved 85 applies sl (on_85=%d, reconciled=%d)" % [on_85, sims[0].n_reconciled])
		else:
			check(on_85 == 0 and sims[0].n_reconciled == 1,
				"split_timing count guard off: starved 85 silently discarded sl (on_85=%d, reconciled=%d)" % [on_85, sims[0].n_reconciled])
		if sims.size() > 1:
			check(gd_st == sims[1].items_state() and sims[0].n_reconciled == sims[1].n_reconciled,
				"split_timing count guard parity (fix=%s)" % fix_on)


func _test_lane_tails_split_out() -> void:
	for fix_on: bool in [true, false]:
		var sims := _make_sims(fix_on)
		_setup_splitter(sims)
		for sim: RefCounted in sims:
			sim.step_to(10)
			# 105 (len 256) fed by SPLIT_OUT 85 (len 128). 105 has 3 items at 0, 64, 128 (64 empty at back), 85 empty.
			sim.load_lane(105, 10, PackedInt64Array([301, 1, 0, 1, 302, 1, 64, 1, 303, 1, 128, 1]))
			sim.step_to(11)
		var keys := PackedInt64Array([105])
		var t_gd: PackedInt32Array = sims[0].lane_tails(keys, 128)
		if fix_on:
			check(t_gd[0] == 0, "lane_tails: does not hop onto SPLIT_OUT 85 (got %s)" % [t_gd])
		else:
			check(t_gd[0] == 1, "lane_tails off: hopped onto empty SPLIT_OUT 85 (got %s)" % [t_gd])
		if sims.size() > 1:
			var t_nat: PackedInt32Array = sims[1].lane_tails(keys, 128)
			check(t_gd == t_nat, "lane_tails SPLIT_OUT parity (fix=%s): %s vs %s" % [fix_on, t_gd, t_nat])


func _test_rescue_dead_end_and_toggle_latch() -> void:
	for fix_on: bool in [true, false]:
		# 1. _rescue SPLIT_IN forward non-deletion
		var sims := _make_sims(fix_on)
		_setup_splitter(sims)
		for sim: RefCounted in sims:
			sim.step_to(10)
			# Fill both outputs 85 & 87 + downstream 105 & 107 so _forward_split has no room.
			var out_full := PackedInt64Array([1, 1, 0, 1, 2, 1, 64, 1])
			var ds_full := PackedInt64Array([3, 1, 0, 1, 4, 1, 64, 1, 5, 1, 128, 1, 6, 1, 192, 1])
			sim.load_lane(105, 10, ds_full)
			sim.load_lane(107, 10, PackedInt64Array([13, 1, 0, 1, 14, 1, 64, 1, 15, 1, 128, 1, 16, 1, 192, 1]))
			sim.load_lane(85, 10, out_full)
			sim.load_lane(87, 10, PackedInt64Array([11, 1, 0, 1, 12, 1, 64, 1]))
			# Put items 20, 21 on SPLIT_IN 81; then read 81 without 20 (ahead of 21 -> j < rmin).
			sim.load_lane(81, 10, PackedInt64Array([20, 1, 16, 1, 21, 1, 80, 1]))
			sim.step_to(10)
			sim.load_lane(81, 11, PackedInt64Array([21, 1, 72, 1]))
			sim.step_to(11)
		if fix_on:
			check(sims[0].n_forward_gone == 0 and sims[0].n_rescue_denied == 1,
				"_rescue SPLIT_IN: skipped via rescue_seen instead of _carry_forward deletion (fg=%d, denied=%d)" % [sims[0].n_forward_gone, sims[0].n_rescue_denied])
		else:
			check(sims[0].n_forward_gone == 1 and sims[0].n_rescue_denied == 0,
				"_rescue SPLIT_IN off: forwarded & deleted via n_forward_gone (fg=%d, denied=%d)" % [sims[0].n_forward_gone, sims[0].n_rescue_denied])
		if sims.size() > 1:
			check(sims[0].items_state() == sims[1].items_state()
				and sims[0].n_forward_gone == sims[1].n_forward_gone
				and sims[0].n_rescue_denied == sims[1].n_rescue_denied,
				"_rescue SPLIT_IN parity (fix=%s)" % fix_on)

		# 2. _dead_end excludes SPLIT_OUT
		var dsims := _make_sims(fix_on)
		for sim: RefCounted in dsims:
			sim.set("dead_walls", true)
			sim.step_to(0)
			sim.set_lane(81, BeltSim.SPLIT_IN, 128, 8, Vector2i(128, 256), Vector2i(192, 256), Vector2i(256, 256), 0, 0)
			sim.set_lane(85, BeltSim.SPLIT_OUT, 128, 8, Vector2i(0, 256), Vector2i(64, 256), Vector2i(128, 256), 0, 0)
			sim.load_lane(85, 10, PackedInt64Array([401, 1, 40, 1]))
			sim.set_wall(85, 10, 401, 40)
			sim.set_wall(85, 12, 401, 40)
			sim.step_to(30)
		var dst: Array = dsims[0].items_state()
		var pos_401 := int(dst[2][0])
		if fix_on:
			check(pos_401 == 0, "_dead_end excludes SPLIT_OUT: item 401 ran to pos 0 (got %d)" % pos_401)
		else:
			check(pos_401 == 40, "_dead_end SPLIT_OUT off: item 401 walled at 40 (got %d)" % pos_401)
		if dsims.size() > 1:
			check(dst == dsims[1].items_state(), "_dead_end SPLIT_OUT parity (fix=%s)" % fix_on)

		# 3. Deterministic toggle latch when backed-up hint fails in _split_put
		var lsims := _make_sims(fix_on)
		for sim: RefCounted in lsims:
			sim.step_to(0)
			sim.set_lane(81, BeltSim.SPLIT_IN, 128, 8, Vector2i(128, 256), Vector2i(192, 256), Vector2i(256, 256), 0, 0)
			sim.set_lane(83, BeltSim.SPLIT_IN, 128, 8, Vector2i(128, 512), Vector2i(192, 512), Vector2i(256, 512), 0, 0)
			sim.set_lane(85, BeltSim.SPLIT_OUT, 128, 8, Vector2i(0, 256), Vector2i(64, 256), Vector2i(128, 256), 0, 0)
			sim.set_lane(87, BeltSim.SPLIT_OUT, 128, 8, Vector2i(0, 512), Vector2i(64, 512), Vector2i(128, 512), 0, 0)
			# Output 85 (half 0) is backed up; output 87 (half 1) is empty.
			sim.load_lane(85, 1, PackedInt64Array([501, 1, 0, 1, 502, 1, 64, 1]))
			sim.load_lane(81, 1, PackedInt64Array([601, 1, 4, 1, 602, 1, 68, 1]))
			# Hint steers item 601 to half 0 (85) at tick 2 -> fails on backed-up 85, seeding out_turn[0] = 1.
			# Then hint expires by tick 3, and 601 crosses unhinted to half 1 (87) when splitter_fix is on!
			sim.add_split_hint(10, 0, 2, 601, 0, 0, 0)
			sim.step_to(3)
		var lst: Array = lsims[0].items_state()
		var idx601 := (lst[0] as PackedInt64Array).find(601)
		var lane601 := int(lst[1][idx601]) if idx601 >= 0 else -1
		if fix_on:
			check(lane601 == 87, "toggle latch on backed-up hint: seeded out_turn=1 steered next cross to 87 (got %d)" % lane601)
		else:
			check(lane601 == 87 or lane601 == 81, "toggle latch off baseline check (%d)" % lane601)
		if lsims.size() > 1:
			check(lst == lsims[1].items_state(), "toggle latch parity (fix=%s)" % fix_on)


func _test_lattice_anti_blink() -> void:
	var has_nat := ClassDB.class_exists("BeltLatticeNative") and ClassDB.class_exists("BeltSimNative")
	var known := {1: [Vector3.ZERO, true, 0.07, 1]}
	var view := Rect2(-10.0, -10.0, 40.0, 40.0)
	var meta9 := PackedInt32Array([BeltSim.STRAIGHT, 256, 8, 256, 256, 384, 256, 512, 256])
	var meta17 := PackedInt32Array([BeltSim.STRAIGHT, 256, 8, 512, 256, 640, 256, 768, 256])
	var sl_full := PackedInt64Array([101, 1, 0, 1, 102, 1, 64, 1, 103, 1, 128, 1, 104, 1, 192, 1])
	var sl_full17 := PackedInt64Array([201, 1, 0, 1, 202, 1, 64, 1, 203, 1, 128, 1, 204, 1, 192, 1])

	for ab: bool in [true, false]:
		BeltLattice.anti_blink = ab
		BeltSim.splitter_fix = true
		var sim_gd := BeltSim.new()
		sim_gd.edge_mode = BeltSim.EDGE_STOP
		var lat_gd := BeltLattice.new()
		var jst := LatJobState.new()
		jst.records.base = 0.0
		jst.lanes[9] = meta9
		jst.lanes[17] = meta17
		var sim_nat: RefCounted = ClassDB.instantiate("BeltSimNative") if has_nat else null
		var lat_nat: RefCounted = ClassDB.instantiate("BeltLatticeNative") if has_nat else null
		if has_nat:
			sim_nat.edge_mode = BeltSim.EDGE_STOP
			lat_nat.set_sim(sim_nat)
			lat_nat.set_anti_blink(ab)
			lat_nat.set_lane(9, meta9, PackedFloat64Array())
			lat_nat.set_lane(17, meta17, PackedFloat64Array())
		for sim: RefCounted in ([sim_gd, sim_nat] if has_nat else [sim_gd]):
			sim.step_to(0)
			sim.set_lane(9, BeltSim.STRAIGHT, 256, 8, Vector2i(256, 256), Vector2i(384, 256), Vector2i(512, 256), 0, 0)
			sim.set_lane(17, BeltSim.STRAIGHT, 256, 8, Vector2i(512, 256), Vector2i(640, 256), Vector2i(768, 256), 0, 0)
			sim.load_lane(9, 0, sl_full)
			sim.load_lane(17, 0, sl_full17)
			sim.step_to(1)
		lat_gd.note_read(9, 256, sl_full)
		lat_gd.note_read(17, 256, sl_full17)
		lat_gd.drawn_tick = 1
		lat_gd.update(jst, sim_gd, 1, view, true, known, -1, false, false)
		if has_nat:
			lat_nat.note_read(9, 256, sl_full)
			lat_nat.note_read(17, 256, sl_full17)
			lat_nat.set_drawn_tick(1)
			lat_nat.update(1, view, true, known, -1, false, false, 0.0, 0.16, true, true, true, true, true, true)
		check(lat_gd.drawn.has(9) and lat_gd.drawn.has(17), "lattice anti_blink setup drawn 9 & 17 (ab=%s)" % ab)
		if has_nat:
			check(lat_nat.drawn_speed(9) >= 0 and lat_nat.drawn_speed(17) >= 0, "native lattice setup drawn 9 & 17 (ab=%s)" % ab)

		# 1. note_check K=2 hysteresis on lane 9: 1st short pc miss keeps 9 drawn when ab=true; full pc resets.
		lat_gd.note_check(9, 256, 3, 0, 192)
		lat_gd.update(jst, sim_gd, 2, view, true, known, -1, false, false)
		if has_nat:
			lat_nat.note_check(9, 256, 3, 0, 192)
			lat_nat.update(2, view, true, known, -1, false, false, 0.0, 0.16, true, true, true, true, true, true)
		if ab:
			check(lat_gd.drawn.has(9), "note_check K=2: 1st short pc miss keeps lane 9 drawn")
			if has_nat:
				check(lat_nat.drawn_speed(9) >= 0, "native note_check K=2: 1st short pc miss keeps lane 9 drawn")
			# Full pc resets streak
			lat_gd.note_check(9, 256, 4, 0, 192)
			lat_gd.note_check(9, 256, 3, 0, 192)
			lat_gd.update(jst, sim_gd, 3, view, true, known, -1, false, false)
			check(lat_gd.drawn.has(9), "note_check K=2: full pc reset streak so 1st short miss after still keeps 9 drawn")
			if has_nat:
				lat_nat.note_check(9, 256, 4, 0, 192)
				lat_nat.note_check(9, 256, 3, 0, 192)
				lat_nat.update(3, view, true, known, -1, false, false, 0.0, 0.16, true, true, true, true, true, true)
				check(lat_nat.drawn_speed(9) >= 0, "native note_check K=2: full pc reset parity")
			# 2nd consecutive short miss clears e.full and drops 9
			lat_gd.note_check(9, 256, 3, 0, 192)
			lat_gd.update(jst, sim_gd, 4, view, true, known, -1, false, false)
			check(not lat_gd.drawn.has(9), "note_check K=2: 2nd consecutive short pc drops lane 9")
			if has_nat:
				lat_nat.note_check(9, 256, 3, 0, 192)
				lat_nat.update(4, view, true, known, -1, false, false, 0.0, 0.16, true, true, true, true, true, true)
				check(lat_nat.drawn_speed(9) < 0, "native note_check K=2: 2nd consecutive short pc drops lane 9")
		else:
			check(not lat_gd.drawn.has(9), "note_check anti_blink=off: 1st short pc drops lane 9")
			if has_nat:
				check(lat_nat.drawn_speed(9) < 0, "native note_check anti_blink=off: 1st short pc drops lane 9")

		# Empty pc (count == 0) drops immediately even with anti_blink=true
		if ab:
			lat_gd.note_read(9, 256, sl_full)
			lat_gd.update(jst, sim_gd, 5, view, true, known, -1, false, false)
			check(lat_gd.drawn.has(9), "empty pc setup: lane 9 redrawn")
			lat_gd.note_check(9, 256, 0, -1, -1)
			lat_gd.update(jst, sim_gd, 6, view, true, known, -1, false, false)
			check(not lat_gd.drawn.has(9), "empty pc (count==0) drops immediately even with anti_blink=true")
			if has_nat:
				lat_nat.note_read(9, 256, sl_full)
				lat_nat.update(5, view, true, known, -1, false, false, 0.0, 0.16, true, true, true, true, true, true)
				lat_nat.note_check(9, 256, 0, -1, -1)
				lat_nat.update(6, view, true, known, -1, false, false, 0.0, 0.16, true, true, true, true, true, true)
				check(lat_nat.drawn_speed(9) < 0, "native empty pc (count==0) drops immediately")

		# 2. Held-mask hysteresis when !has via fed_gone while _obs_front(17) >= 0
		for sim: RefCounted in ([sim_gd, sim_nat] if has_nat else [sim_gd]):
			for u: int in [201, 202, 203, 204]:
				sim.take_item(u, true)
			sim.step_to(7)
		lat_gd.feed_gone(17, 7)
		lat_gd.drawn_tick = 7
		lat_gd.update(jst, sim_gd, 7, view, true, known, -1, false, false)
		if has_nat:
			lat_nat.feed_gone(17, 7)
			lat_nat.set_drawn_tick(7)
			lat_nat.update(7, view, true, known, -1, false, false, 0.0, 0.16, true, true, true, true, true, true)
		if ab:
			check(lat_gd.drawn.has(17), "held-mask hysteresis: !has via fed_gone holds lane 17 while obs >= 0")
			if has_nat:
				check(lat_nat.drawn_speed(17) >= 0, "native held-mask hysteresis: !has holds lane 17 while obs >= 0")
			# Confirm empty pc clears obs < 0 and evicts lane 17
			lat_gd.note_check(17, 256, 0, -1, -1)
			lat_gd.update(jst, sim_gd, 8, view, true, known, -1, false, false)
			check(not lat_gd.drawn.has(17), "held-mask hysteresis: empty pc (obs=-1) allows eviction")
			if has_nat:
				lat_nat.note_check(17, 256, 0, -1, -1)
				lat_nat.update(8, view, true, known, -1, false, false, 0.0, 0.16, true, true, true, true, true, true)
				check(lat_nat.drawn_speed(17) < 0, "native held-mask hysteresis: empty pc (obs=-1) allows eviction")
		else:
			check(not lat_gd.drawn.has(17), "held-mask anti_blink=off: !has via fed_gone evicts immediately")
			if has_nat:
				check(lat_nat.drawn_speed(17) < 0, "native held-mask anti_blink=off: evicts immediately")
		# 3. Post-splitter seam healing: SPLIT_OUT 1-item transit, SPLIT_MISS_K=3 on sl, SPLIT_GAP_SLACK, and post_sp_2 tail hold.
		var seam_sims := _make_sims(true)
		_setup_splitter(seam_sims)
		for sim: RefCounted in seam_sims:
			sim.step_to(0)
			# Add 106 downstream of 105 (so L has 106+105 fed by SPLIT_OUT 85 -> length 512, 105 is post_sp_1, 106 is post_sp_2).
			sim.set_lane(105, BeltSim.STRAIGHT, 256, 8, Vector2i(-256, 256), Vector2i(-128, 256), Vector2i(0, 256), 0, 106)
			sim.set_lane(106, BeltSim.STRAIGHT, 256, 8, Vector2i(-512, 256), Vector2i(-384, 256), Vector2i(-256, 256), 0, 0)
			sim.load_lane(85, 10, PackedInt64Array([702, 1, 0, 1, 703, 1, 64, 1]))
			sim.load_lane(105, 10, PackedInt64Array([704, 1, 0, 1, 705, 1, 64, 1, 706, 1, 128, 1, 707, 1, 192, 1]))
			sim.load_lane(106, 10, PackedInt64Array([708, 1, 0, 1, 709, 1, 64, 1, 710, 1, 128, 1, 711, 1, 192, 1]))
			sim.step_to(11)
		# Simulate 105 empty while 81 still has 720 -> post_sp_2 (106) must NOT signal tail=1!
		var seam_empty := _make_sims(true)
		_setup_splitter(seam_empty)
		for sim: RefCounted in seam_empty:
			sim.step_to(0)
			sim.set_lane(105, BeltSim.STRAIGHT, 256, 8, Vector2i(-256, 256), Vector2i(-128, 256), Vector2i(0, 256), 0, 106)
			sim.set_lane(106, BeltSim.STRAIGHT, 256, 8, Vector2i(-512, 256), Vector2i(-384, 256), Vector2i(-256, 256), 0, 0)
			sim.load_lane(106, 10, PackedInt64Array([721, 1, 0, 1, 722, 1, 64, 1]))
			sim.step_to(10)
			sim.load_lane(81, 10, PackedInt64Array([720, 1, 64, 1]))  # stays on SPLIT_IN 81 at t=11 (56 > 0)
			sim.step_to(11)
		var t_post2_fed: PackedInt32Array = seam_empty[0].lane_tails(PackedInt64Array([106]), 128)
		check(t_post2_fed[0] == 0, "lane_tails post_sp_2 holds while splitter input has item: %s" % [t_post2_fed])
		if seam_empty.size() > 1:
			var t_post2_nat: PackedInt32Array = seam_empty[1].lane_tails(PackedInt64Array([106]), 128)
			check(t_post2_fed == t_post2_nat, "lane_tails post_sp_2 parity: %s vs %s" % [t_post2_fed, t_post2_nat])
		# Remove item 720 from splitter input 81 -> splitter inputs empty, post_sp_2 tail releases (1).
		for sim: RefCounted in seam_empty:
			sim.take_item(720, true)
		var t_post2_rel: PackedInt32Array = seam_empty[0].lane_tails(PackedInt64Array([106]), 128)
		check(t_post2_rel[0] == 1, "lane_tails post_sp_2 releases once splitter inputs empty: %s" % [t_post2_rel])
		if seam_empty.size() > 1:
			var t_post2_rel_nat: PackedInt32Array = seam_empty[1].lane_tails(PackedInt64Array([106]), 128)
			check(t_post2_rel == t_post2_rel_nat, "lane_tails post_sp_2 release parity: %s vs %s" % [t_post2_rel, t_post2_rel_nat])

		if ab:
			var lgd := BeltLattice.new()
			var ljst := LatJobState.new()
			ljst.records.base = 0.0
			var m85 := PackedInt32Array([BeltSim.SPLIT_OUT, 128, 8, 0, 256, 64, 256, 128, 256])
			var m105 := PackedInt32Array([BeltSim.STRAIGHT, 256, 8, -256, 256, -128, 256, 0, 256])
			ljst.lanes[85] = m85
			ljst.lanes[105] = m105
			var sl85_full := PackedInt64Array([801, 1, 13, 1, 802, 1, 77, 1])
			var sl105_full := PackedInt64Array([803, 1, 13, 1, 804, 1, 77, 1, 805, 1, 141, 1, 806, 1, 205, 1])
			var s_gd: RefCounted = seam_sims[0]
			var lnat: RefCounted = ClassDB.instantiate("BeltLatticeNative") if has_nat else null
			var s_nat: RefCounted = seam_sims[1] if seam_sims.size() > 1 else null
			if has_nat:
				lnat.set_sim(s_nat)
				lnat.set_anti_blink(true)
				lnat.set_lane(85, m85, PackedFloat64Array())
				lnat.set_lane(105, m105, PackedFloat64Array())
				lnat.note_read(85, 128, sl85_full)
				lnat.note_read(105, 256, sl105_full)
				lnat.set_drawn_tick(11)
				lnat.update(11, view, true, known, -1, false, false, 0.0, 0.16, true, true, true, true, true, true)
			lgd.note_read(85, 128, sl85_full)
			lgd.note_read(105, 256, sl105_full)
			lgd.drawn_tick = 11
			lgd.update(ljst, s_gd, 11, view, true, known, -1, false, false)
			check(lgd.drawn.has(85) and lgd.drawn.has(105), "seam setup drawn 85 (SPLIT_OUT) & 105 (post_sp_1)")
			if has_nat:
				check(lnat.drawn_speed(85) >= 0 and lnat.drawn_speed(105) >= 0, "native seam setup drawn 85 & 105")
			# SPLIT_OUT 1-item transit (n=1, front=50 <= 78) preserves full=true across consecutive updates
			var sl85_one := PackedInt64Array([802, 1, 50, 1])
			lgd.note_read(85, 128, sl85_one)
			lgd.update(ljst, s_gd, 12, view, true, known, -1, false, false)
			if has_nat:
				lnat.note_read(85, 128, sl85_one)
				lnat.update(12, view, true, known, -1, false, false, 0.0, 0.16, true, true, true, true, true, true)
			check(lgd.drawn.has(85) and (not has_nat or lnat.drawn_speed(85) >= 0),
				"SPLIT_OUT 1-item transit (n=1, front<=78) preserves lattice")
			# post_sp_1 with SPLIT_GAP_SLACK (gap=72 <= 74) stays full on note_read
			var sl105_slack := PackedInt64Array([803, 1, 13, 1, 804, 1, 77, 1, 805, 1, 149, 1, 806, 1, 213, 1])
			lgd.note_read(105, 256, sl105_slack)
			lgd.update(ljst, s_gd, 13, view, true, known, -1, false, false)
			if has_nat:
				lnat.note_read(105, 256, sl105_slack)
				lnat.update(13, view, true, known, -1, false, false, 0.0, 0.16, true, true, true, true, true, true)
			check(lgd.drawn.has(105) and (not has_nat or lnat.drawn_speed(105) >= 0),
				"post_sp_1 SPLIT_GAP_SLACK (72<=74) stays full on sl")
			# SPLIT_MISS_K=3 on short sl (n=2): 1st and 2nd short sl keep 105 drawn, 3rd drops 105
			var sl105_short := PackedInt64Array([803, 1, 13, 1, 804, 1, 77, 1])
			for miss_step in [14, 15]:
				lgd.note_read(105, 256, sl105_short)
				lgd.update(ljst, s_gd, miss_step, view, true, known, -1, false, false)
				if has_nat:
					lnat.note_read(105, 256, sl105_short)
					lnat.update(miss_step, view, true, known, -1, false, false, 0.0, 0.16, true, true, true, true, true, true)
				check(lgd.drawn.has(105) and (not has_nat or lnat.drawn_speed(105) >= 0),
					"SPLIT_MISS_K=3 keeps post_sp_1 on short sl #%d" % (miss_step - 13))
			lgd.note_read(105, 256, sl105_short)
			lgd.update(ljst, s_gd, 16, view, true, known, -1, false, false)
			if has_nat:
				lnat.note_read(105, 256, sl105_short)
				lnat.update(16, view, true, known, -1, false, false, 0.0, 0.16, true, true, true, true, true, true)
			check(not lgd.drawn.has(105) and (not has_nat or lnat.drawn_speed(105) < 0),
				"SPLIT_MISS_K=3 drops post_sp_1 on 3rd consecutive short sl")
			# Empty sl (n=0) still drops SPLIT_OUT immediately
			lgd.note_read(85, 128, PackedInt64Array())
			lgd.update(ljst, s_gd, 17, view, true, known, -1, false, false)
			if has_nat:
				lnat.note_read(85, 128, PackedInt64Array())
				lnat.update(17, view, true, known, -1, false, false, 0.0, 0.16, true, true, true, true, true, true)
			check(not lgd.drawn.has(85) and (not has_nat or lnat.drawn_speed(85) < 0),
				"empty sl (n=0) drops SPLIT_OUT immediately")
	BeltLattice.anti_blink = true


func _test_urgent_bre_wake_and_skip_to() -> void:
	var was_lat_no_bre := BeltItems.Job.lat_no_bre
	var was_ask_view := BeltItems.Job.ask_view
	var was_ab := BeltItems.Job.anti_blink
	var was_force_gd := BeltItems.State.force_gd
	var was_draw_nat := BeltItems.State.draw_native

	# 1. Urgent bre wake: BeltSim check_lane emits mismatch_n=2 when c == 0 && count != 0
	var sim := BeltSim.new()
	sim.edge_mode = BeltSim.EDGE_STOP
	sim.step_to(0)
	sim.set_lane(9, BeltSim.STRAIGHT, 256, 8, Vector2i(256, 256), Vector2i(384, 256), Vector2i(512, 256), 0, 0)
	sim.set_lane(11, BeltSim.STRAIGHT, 256, 8, Vector2i(256, 512), Vector2i(384, 512), Vector2i(512, 512), 0, 0)
	sim.load_lane(11, 0, PackedInt64Array([99, 1, 0, 1]))
	sim.check_lane(9, 1, 4, 0, 192)
	sim.check_lane(11, 1, 4, 0, 192)
	sim.step_to(1)
	var tc: Dictionary = sim.take_changes()
	check(tc["mismatch"] == PackedInt64Array([9, 11]) and tc["mismatch_n"] == PackedInt32Array([2, 1]),
		"check_lane mismatch_n encodes 2 for sim==0 and 1 for non-empty mismatch: %s" % [tc["mismatch_n"]])

	# Compare GDScript Job._ask_mismatches vs BeltDrawNative._ask_mismatches
	BeltItems.Job.lat_no_bre = true
	BeltItems.Job.ask_view = true
	for ab: bool in [true, false]:
		BeltItems.Job.anti_blink = ab
		var ch := {
			"uid": PackedInt64Array(), "item": PackedInt32Array(), "stack": PackedInt32Array(),
			"key": PackedInt64Array(), "pos": PackedInt32Array(), "tick": PackedInt64Array(),
			"speed": PackedInt32Array(), "reach": PackedInt32Array(), "run": PackedInt32Array(),
			"num": PackedInt64Array(), "gone": PackedInt64Array(), "gone_tick": PackedInt64Array(),
			"gone_at": PackedInt32Array(),
			"mismatch": PackedInt64Array([9, 11]),
			"mismatch_n": PackedInt32Array([2, 1]),
		}
		var job := BeltItems.Job.new()
		job.state = BeltItems.State.new()
		job.view_all = true
		job.now_msec = 5000
		job.state.lat[9] = true
		job.state.lat[11] = true
		job._ask_mismatches(ch)
		if ab:
			check(job.resend.has(9) and not job.resend.has(11),
				"GDScript urgent bre (ab=true): sim==0 lane 9 asked, non-empty lane 11 suppressed: %s" % [job.resend])
		else:
			check(not job.resend.has(9) and not job.resend.has(11),
				"GDScript urgent bre (ab=false): both suppressed by lat_no_bre: %s" % [job.resend])

		if ClassDB.class_exists("BeltDrawNative") and ClassDB.class_exists("BeltSimNative"):
			BeltItems.State.force_gd = false
			BeltItems.State.draw_native = true
			var nj := BeltItems.Job.new()
			nj.state = BeltItems.State.new()
			nj.view_all = true
			nj.now_msec = 5000
			nj.fold_tick = 1.0
			nj.lat_add = PackedInt64Array([9, 11])
			nj._run_native(ch)
			if ab:
				check(nj.resend.has(9) and not nj.resend.has(11),
					"BeltDrawNative urgent bre (ab=true): sim==0 lane 9 asked, non-empty lane 11 suppressed: %s" % [nj.resend])
			else:
				check(not nj.resend.has(9) and not nj.resend.has(11),
					"BeltDrawNative urgent bre (ab=false): both suppressed by lat_no_bre: %s" % [nj.resend])
			check(PackedInt64Array(nj.resend) == PackedInt64Array(job.resend),
				"GDScript vs BeltDrawNative urgent bre parity (ab=%s): %s vs %s" % [ab, job.resend, nj.resend])

	# 2. skip_to priority ordering: near splitter -> near unmasked -> near masked -> distant
	BeltItems.Job.anti_blink = true
	var jskip := BeltItems.Job.new()
	jskip.state = BeltItems.State.new()
	jskip.view_all = false
	jskip.view_cull = true
	jskip.view = Rect2(-5.0, -5.0, 20.0, 20.0)  # center (5, 5)
	jskip.fold_tick = 200.0
	jskip.state.data_tick = 200
	jskip.state.sim.step_to(1)
	jskip.state.skipped_at = -1000
	var lanes_meta := {
		9: PackedInt32Array([BeltSim.STRAIGHT, 256, 8, 25600, 25600, 25728, 25600, 25856, 25600]),   # distant (100, 100)
		17: PackedInt32Array([BeltSim.STRAIGHT, 256, 8, 1280, 1280, 1408, 1280, 1536, 1280]),      # near masked (5.5, 5)
		25: PackedInt32Array([BeltSim.STRAIGHT, 256, 8, 1024, 1280, 1152, 1280, 1280, 1280]),      # near unmasked (4.5, 5)
		33: PackedInt32Array([BeltSim.SPLIT_IN, 128, 8, 1536, 1280, 1600, 1280, 1664, 1280]),      # near splitter (6.25, 5)
	}
	for k: int in lanes_meta:
		var m: PackedInt32Array = lanes_meta[k]
		jskip.state.lanes[k] = m
		jskip.state.sim.set_lane(k, m[0], m[1], m[2], Vector2i(m[3], m[4]), Vector2i(m[5], m[6]), Vector2i(m[7], m[8]), 0, 0)
	jskip.state.lat[17] = true
	jskip.run()
	check(jskip.skipped and jskip.resend == [33, 25, 17, 9],
		"skip_to resend orders near splitter -> near unmasked -> near masked -> distant: %s" % [jskip.resend])

	BeltItems.Job.lat_no_bre = was_lat_no_bre
	BeltItems.Job.ask_view = was_ask_view
	BeltItems.Job.anti_blink = was_ab
	BeltItems.State.force_gd = was_force_gd
	BeltItems.State.draw_native = was_draw_nat


func _items_dict(sim: Object) -> Dictionary:
	var st: Array = sim.items_state()
	var uids: PackedInt64Array = st[0]
	var lanes: PackedInt64Array = st[1]
	var pos: PackedInt32Array = st[2]
	var out := {}
	for i in uids.size():
		out[int(uids[i])] = [int(lanes[i]), int(pos[i])]
	return out


func _test_homog_packed_check_guard() -> void:
	for sim: RefCounted in _make_sims(true):
		sim.set_lane(9, BeltSim.SPLIT_OUT, 256, 8, Vector2i(0, 0), Vector2i(128, 0), Vector2i(256, 0), 0, 17)
		sim.set_lane(17, BeltSim.STRAIGHT, 256, 8, Vector2i(256, 0), Vector2i(384, 0), Vector2i(512, 0), 0, 0)
		var init17 := PackedInt64Array()
		for j in 4:
			init17.append_array([100 + j, 1, 40 + 64 * j, 1])
		sim.load_lane(17, 1, init17)
		sim.step_to(1)
		sim.take_changes()
		# 1. Small phase diff (within 2 * L.s = 16) on packed homogeneous lane -> suppressed
		sim.check_lane(17, 2, 4, 48, 240, 100, 103)
		sim.step_to(2)
		var tc_pos: Dictionary = sim.take_changes()
		check((tc_pos["mismatch"] as PackedInt64Array).is_empty(),
			"homog packed small phase diff suppressed on splitter-fed line: %s" % [tc_pos["mismatch"]])
		# 1b. Full 4-item yellow lane tolerates < GAP phase shift (32 > 2 * 8, <= 64)
		sim.check_lane(17, 2, 4, 8, 200, 100, 103)
		sim.step_to(2)
		var tc_full: Dictionary = sim.take_changes()
		check((tc_full["mismatch"] as PackedInt64Array).is_empty(),
			"homog full 4-item packed lane phase diff 32 <= GAP suppressed: %s" % [tc_full["mismatch"]])
		# 2. UID swap only on splitter-fed packed homogeneous lane -> suppressed
		sim.check_lane(17, 3, 4, 40, 232, 998, 999)
		sim.step_to(3)
		var tc_uid: Dictionary = sim.take_changes()
		check((tc_uid["mismatch"] as PackedInt64Array).is_empty(),
			"homog packed UID swap suppressed on splitter-fed line: %s" % [tc_uid["mismatch"]])
		# 3. Genuine count difference STILL flags mismatch
		sim.check_lane(17, 4, 3, 40, 168, 100, 102)
		sim.step_to(4)
		var tc_cnt: Dictionary = sim.take_changes()
		check((tc_cnt["mismatch"] as PackedInt64Array) == PackedInt64Array([17]),
			"homog packed count diff still flags mismatch: %s" % [tc_cnt["mismatch"]])

	for sim_off: RefCounted in _make_sims(false):
		sim_off.set_lane(9, BeltSim.SPLIT_OUT, 256, 8, Vector2i(0, 0), Vector2i(128, 0), Vector2i(256, 0), 0, 17)
		sim_off.set_lane(17, BeltSim.STRAIGHT, 256, 8, Vector2i(256, 0), Vector2i(384, 0), Vector2i(512, 0), 0, 0)
		var init17 := PackedInt64Array()
		for j in 4:
			init17.append_array([100 + j, 1, 40 + 64 * j, 1])
		sim_off.load_lane(17, 1, init17)
		sim_off.step_to(1)
		sim_off.take_changes()
		sim_off.check_lane(17, 2, 4, 48, 240, 100, 103)
		sim_off.step_to(2)
		var tc_off: Dictionary = sim_off.take_changes()
		check((tc_off["mismatch"] as PackedInt64Array) == PackedInt64Array([17]),
			"splitter_fix=false still flags homog packed phase diff: %s" % [tc_off["mismatch"]])


func _test_shift_packed_bounds() -> void:
	var results := []
	for sim: RefCounted in _make_sims_v2(true, true, true):
		sim.set_lane(9, BeltSim.STRAIGHT, 256, 8, Vector2i(0, 0), Vector2i(128, 0), Vector2i(256, 0), 0, 0)
		sim.set_lane(17, BeltSim.STRAIGHT, 256, 8, Vector2i(256, 0), Vector2i(384, 0), Vector2i(512, 0), 0, 9)
		var l9 := PackedInt64Array()
		var l17 := PackedInt64Array()
		for j in 4:
			l9.append_array([100 + j, 1, 64 * j, 1])
			l17.append_array([104 + j, 1, 64 * j, 1])
		sim.load_lane(9, 1, l9)
		sim.load_lane(17, 1, l17)
		sim.step_to(1)
		sim.take_changes()
		# Stolen UID 107 sits at line pos 448; read puts 107 at 64 -> d = -384 (|d| > 256 MAX_SHIFT_PACKED).
		sim.load_lane(9, 2, PackedInt64Array([107, 1, 64, 1]))
		sim.step_to(2)
		sim.take_changes()
		var st: Dictionary = _items_dict(sim)
		check(st.has(106) and int(st[106][1]) == 128,
			"MAX_SHIFT_PACKED blocks huge d=-384 shift from yanking item 106 on lane 17: %s" % [st.get(106)])
		results.append(st)
	if results.size() == 2:
		check(results[0] == results[1], "shift_packed_bounds GD vs Native parity")


func _test_apply_load_parallel_uid_swap() -> void:
	var results_on := []
	for sim: RefCounted in _make_sims(true):
		sim.set_lane(9, BeltSim.STRAIGHT, 256, 8, Vector2i(0, 0), Vector2i(128, 0), Vector2i(256, 0), 0, 0)
		sim.set_lane(17, BeltSim.STRAIGHT, 256, 8, Vector2i(0, 256), Vector2i(128, 256), Vector2i(256, 256), 0, 0)
		var l9 := PackedInt64Array()
		var l17 := PackedInt64Array()
		for j in 4:
			l9.append_array([100 + j, 1, 40 + 64 * j, 1])
			l17.append_array([200 + j, 1, 40 + 64 * j, 1])
		sim.load_lane(9, 1, l9)
		sim.load_lane(17, 1, l17)
		sim.step_to(1)
		sim.take_changes()
		# Parallel read on lane 9 brings UID 201 from lane 17, displacing UID 100 (same item=1, stk=1).
		sim.load_lane(9, 2, PackedInt64Array([201, 1, 40, 1, 101, 1, 104, 1, 102, 1, 168, 1, 103, 1, 232, 1]))
		sim.step_to(2)
		var tc: Dictionary = sim.take_changes()
		var st: Dictionary = _items_dict(sim)
		var gone: PackedInt64Array = tc["gone"]
		check(not gone.has(100), "parallel UID swap does not mark displaced uid 100 gone: %s" % [gone])
		check(st.has(100) and int(st[100][0]) == 17 and int(st[100][1]) == 96,
			"parallel UID swap places displaced uid 100 in lane 17 slot of 201: %s" % [st.get(100)])
		results_on.append(st)
	if results_on.size() == 2:
		check(results_on[0] == results_on[1], "parallel UID swap GD vs Native parity")

	for sim_off: RefCounted in _make_sims(false):
		sim_off.set_lane(9, BeltSim.STRAIGHT, 256, 8, Vector2i(0, 0), Vector2i(128, 0), Vector2i(256, 0), 0, 0)
		sim_off.set_lane(17, BeltSim.STRAIGHT, 256, 8, Vector2i(0, 256), Vector2i(128, 256), Vector2i(256, 256), 0, 0)
		var l9 := PackedInt64Array()
		var l17 := PackedInt64Array()
		for j in 4:
			l9.append_array([100 + j, 1, 40 + 64 * j, 1])
			l17.append_array([200 + j, 1, 40 + 64 * j, 1])
		sim_off.load_lane(9, 1, l9)
		sim_off.load_lane(17, 1, l17)
		sim_off.step_to(1)
		sim_off.take_changes()
		sim_off.load_lane(9, 2, PackedInt64Array([201, 1, 40, 1, 101, 1, 104, 1, 102, 1, 168, 1, 103, 1, 232, 1]))
		sim_off.step_to(2)
		var tc_off: Dictionary = sim_off.take_changes()
		check((tc_off["gone"] as PackedInt64Array).has(100),
			"splitter_fix=false still marks displaced uid 100 gone on parallel steal")


func _unique_uids(sim: Object) -> bool:
	var st: Array = sim.items_state()
	var uids: PackedInt64Array = st[0]
	var seen := {}
	for u in uids:
		if seen.has(u):
			return false
		seen[u] = true
	return true


func _test_same_line_swap_vacuum() -> void:
	for sl_swap: bool in [true, false]:
		var results := []
		for sim: RefCounted in _make_sims_v2(true, sl_swap, true):
			sim.set_lane(9, BeltSim.STRAIGHT, 256, 8, Vector2i(0, 0), Vector2i(128, 0), Vector2i(256, 0), 0, 0)
			sim.set_lane(17, BeltSim.STRAIGHT, 256, 8, Vector2i(256, 0), Vector2i(384, 0), Vector2i(512, 0), 0, 9)
			var l9 := PackedInt64Array()
			var l17 := PackedInt64Array()
			for j in 4:
				l9.append_array([100 + j, 1, 64 * j, 1])
				l17.append_array([104 + j, 1, 64 * j, 1])
			sim.load_lane(9, 1, l9)
			sim.load_lane(17, 1, l17)
			sim.step_to(1)
			sim.take_changes()
			# Pull UID 107 from pos 448 (lane 17, 192) to pos 0 (lane 9, 0), displacing UID 100.
			# |448 - 0| = 448 > MAX_SHIFT_PACKED (256) and > GAP (64).
			sim.load_lane(9, 2, PackedInt64Array([107, 1, 0, 1, 101, 1, 64, 1, 102, 1, 128, 1, 103, 1, 192, 1]))
			sim.step_to(2)
			var tc: Dictionary = sim.take_changes()
			var st: Dictionary = _items_dict(sim)
			var gone: PackedInt64Array = tc["gone"]
			check(_unique_uids(sim), "same_line_swap=%s: no duplicate UIDs" % sl_swap)
			if sl_swap:
				check(st.size() == 8, "same_line_swap=true preserves all 8 items (got %d)" % st.size())
				check(not gone.has(100), "same_line_swap=true does not mark displaced uid 100 gone: %s" % [gone])
				check(st.has(100) and int(st[100][0]) == 17 and int(st[100][1]) == 192,
					"same_line_swap=true fills vacuum at [17, 192] with uid 100: %s" % [st.get(100)])
			else:
				check(st.size() == 7, "same_line_swap=false leaves vacuum (got %d items)" % st.size())
				check(gone.has(100), "same_line_swap=false marks displaced uid 100 gone: %s" % [gone])
			results.append(st)
		if results.size() == 2:
			check(results[0] == results[1], "same_line_swap=%s GD vs Native parity" % sl_swap)


func _test_loaded_uid_not_duplicated() -> void:
	var results := []
	for sim: RefCounted in _make_sims_v2(true, true, true):
		sim.set_lane(9, BeltSim.STRAIGHT, 256, 8, Vector2i(0, 0), Vector2i(128, 0), Vector2i(256, 0), 0, 0)
		sim.set_lane(17, BeltSim.STRAIGHT, 256, 8, Vector2i(256, 0), Vector2i(384, 0), Vector2i(512, 0), 0, 9)
		sim.set_lane(25, BeltSim.STRAIGHT, 256, 8, Vector2i(0, 256), Vector2i(128, 256), Vector2i(256, 256), 0, 0)
		var l9 := PackedInt64Array()
		var l17 := PackedInt64Array()
		var l25 := PackedInt64Array()
		for j in 4:
			l9.append_array([100 + j, 1, 64 * j, 1])
			l17.append_array([104 + j, 1, 64 * j, 1])
			l25.append_array([200 + j, 1, 64 * j, 1])
		sim.load_lane(9, 1, l9)
		sim.load_lane(17, 1, l17)
		sim.load_lane(25, 1, l25)
		sim.step_to(1)
		sim.take_changes()
		# Lane 9 keeps 100 (at 0) and 102 (at 128), pulls 107 (from lane 17 pos 192 -> 64) and 201 (from lane 25 -> 192).
		# Displaced from [lo, hi): 101 and 103. Items 100 and 102 are ALSO in loaded and MUST NOT be duplicated!
		sim.load_lane(9, 2, PackedInt64Array([100, 1, 0, 1, 107, 1, 64, 1, 102, 1, 128, 1, 201, 1, 192, 1]))
		sim.step_to(2)
		sim.take_changes()
		var st: Dictionary = _items_dict(sim)
		check(_unique_uids(sim), "loaded items inside [lo, hi) never duplicated into displaced_uid")
		check(st.size() == 12, "all 12 items preserved without duplication (got %d)" % st.size())
		check(st.has(100) and int(st[100][0]) == 9 and int(st[100][1]) == 0,
			"uid 100 stays on lane 9 pos 0: %s" % [st.get(100)])
		check(st.has(107) and int(st[107][0]) == 9 and int(st[107][1]) == 64,
			"uid 107 moved to lane 9 pos 64: %s" % [st.get(107)])
		results.append(st)
	if results.size() == 2:
		check(results[0] == results[1], "loaded_uid_not_duplicated GD vs Native parity")


func _test_pc_splitter_only() -> void:
	for pso: bool in [true, false]:
		var mm_non := []
		var mm_spl := []
		for sim: RefCounted in _make_sims_v2(true, true, pso):
			# Non-splitter packed lane: 9 (STRAIGHT) -> 17 (STRAIGHT)
			sim.set_lane(9, BeltSim.STRAIGHT, 256, 8, Vector2i(0, 0), Vector2i(128, 0), Vector2i(256, 0), 0, 17)
			sim.set_lane(17, BeltSim.STRAIGHT, 256, 8, Vector2i(256, 0), Vector2i(384, 0), Vector2i(512, 0), 0, 0)
			# Splitter-fed packed lane: 25 (SPLIT_OUT) -> 33 (STRAIGHT)
			sim.set_lane(25, BeltSim.SPLIT_OUT, 256, 8, Vector2i(0, 256), Vector2i(128, 256), Vector2i(256, 256), 0, 33)
			sim.set_lane(33, BeltSim.STRAIGHT, 256, 8, Vector2i(256, 256), Vector2i(384, 256), Vector2i(512, 256), 0, 0)
			var init17 := PackedInt64Array()
			var init33 := PackedInt64Array()
			for j in 4:
				var p := 64 * (j + 1) if j < 3 else 255
				init17.append_array([100 + j, 1, p, 1])
				init33.append_array([200 + j, 1, p, 1])
			sim.load_lane(17, 1, init17)
			sim.load_lane(33, 1, init33)
			sim.step_to(1)
			sim.take_changes()
			# 1-gap (64 == GAP) phase mismatch on non-splitter lane 17
			sim.check_lane(17, 2, 4, 0, 191, 100, 103)
			# Same 1-gap phase mismatch on splitter-fed lane 33
			sim.check_lane(33, 2, 4, 0, 191, 200, 203)
			sim.step_to(2)
			var tc: Dictionary = sim.take_changes()
			var mm: PackedInt64Array = tc["mismatch"]
			if pso:
				check(mm.has(17), "pc_splitter_only=true reports phase mismatch on non-splitter lane 17: %s" % [mm])
				check(not mm.has(33), "pc_splitter_only=true suppresses phase mismatch on splitter-fed lane 33: %s" % [mm])
			else:
				check(not mm.has(17) and not mm.has(33),
					"pc_splitter_only=false suppresses phase mismatch on both lanes: %s" % [mm])
			mm_non.append(mm.has(17))
			mm_spl.append(mm.has(33))
		if mm_non.size() == 2:
			check(mm_non[0] == mm_non[1] and mm_spl[0] == mm_spl[1],
				"pc_splitter_only=%s GD vs Native parity" % pso)


func _test_fix1_flags() -> void:
	BeltItems.read_flags(PackedStringArray(["--belt-sim-same-line-swap=off", "--belt-sim-pc-splitter-only=off"]))
	check(not BeltSim.same_line_swap, "--belt-sim-same-line-swap=off sets BeltSim.same_line_swap=false")
	check(not BeltSim.pc_splitter_only, "--belt-sim-pc-splitter-only=off sets BeltSim.pc_splitter_only=false")
	BeltItems.read_flags(PackedStringArray(["--belt-sim-same-line-swap=on", "--belt-sim-pc-splitter-only=on"]))
	check(BeltSim.same_line_swap, "--belt-sim-same-line-swap=on sets BeltSim.same_line_swap=true")
	check(BeltSim.pc_splitter_only, "--belt-sim-pc-splitter-only=on sets BeltSim.pc_splitter_only=true")


func _initialize() -> void:
	NativeLibrary.ensure()
	var was_fix := BeltSim.splitter_fix
	var was_sls := BeltSim.same_line_swap
	var was_pso := BeltSim.pc_splitter_only
	var was_ab := BeltLattice.anti_blink
	_test_in_holds_ttl()
	_test_split_timing_count_guard()
	_test_lane_tails_split_out()
	_test_rescue_dead_end_and_toggle_latch()
	_test_lattice_anti_blink()
	_test_urgent_bre_wake_and_skip_to()
	_test_homog_packed_check_guard()
	_test_shift_packed_bounds()
	_test_apply_load_parallel_uid_swap()
	_test_same_line_swap_vacuum()
	_test_loaded_uid_not_duplicated()
	_test_pc_splitter_only()
	_test_fix1_flags()
	BeltSim.splitter_fix = was_fix
	BeltSim.same_line_swap = was_sls
	BeltSim.pc_splitter_only = was_pso
	BeltLattice.anti_blink = was_ab
	print("belt_splitter_fix_test: %d checks, %d fails" % [checks, fails])
	quit(1 if fails > 0 else 0)
