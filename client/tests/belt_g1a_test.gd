extends SceneTree
## Headless tests for G1a Sim Holes & Draw Guard (Track A + Track B):
##   1. read_age_safe (--belt-sim-read-age-safe)
##   2. pull_fill (--belt-sim-pull-fill): cut-edge front guard only (no unread suffix vacuum-close / MAX_SHIFT_PACKED bypass)
##   3. split_balance (--belt-sim-split-balance): BeltDrawNative.ask_starving_splitters (simulation guesses removed)
##   4. cut_guard (--belt-draw-cut-guard)
##
## Run headless:
##   godot --headless --audio-driver Dummy --path client --log-file <abs>/godot.log -s res://tests/belt_g1a_test.gd

const BeltSim := preload("res://scripts/world/belt_sim.gd")
const BeltLattice := preload("res://scripts/world/belt_lattice.gd")
const BeltItems := preload("res://scripts/world/belt_items.gd")
const Switches := preload("res://scripts/switches.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

var fails := 0
var checks := 0


func check(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		fails += 1
		printerr("FAIL: ", what)


func _new_sim() -> RefCounted:
	var sim: RefCounted = ClassDB.instantiate("BeltSimNative")
	sim.edge_mode = BeltSim.EDGE_STOP
	return sim


func _new_draw(sim: RefCounted) -> RefCounted:
	var draw: RefCounted = ClassDB.instantiate("BeltDrawNative")
	draw.set_sim(sim)
	return draw


func _lane_meta(kind: int, length: int, step: int, x0: int, y0: int, x1: int, y1: int) -> PackedInt32Array:
	return PackedInt32Array([kind, length, step, x0, y0, (x0 + x1) / 2, (y0 + y1) / 2, x1, y1])


func _items_by_uid(sim: RefCounted) -> Dictionary:
	var st: Array = sim.items_state()
	var out := {}
	var uids: PackedInt64Array = st[0]
	var keys: PackedInt64Array = st[1]
	var poss: PackedInt32Array = st[2]
	for i in uids.size():
		out[int(uids[i])] = [int(keys[i]), int(poss[i])]
	return out


func _test_defaults() -> void:
	var sim: RefCounted = _new_sim()
	var draw: RefCounted = _new_draw(sim)
	check(sim.get("read_age_safe") == false, "BeltSimNative.read_age_safe defaults false")
	check(sim.get("pull_fill") == false, "BeltSimNative.pull_fill defaults false")
	check(sim.get("split_balance") == false, "BeltSimNative.split_balance defaults false")
	check(draw.get("ask_starving_splitters") == false, "BeltDrawNative.ask_starving_splitters defaults false")
	check(draw.get("cut_guard") == false, "BeltDrawNative.cut_guard defaults false")
	check(BeltItems.Job.read_age_safe == false, "Job.read_age_safe defaults false")
	check(BeltItems.Job.pull_fill == false, "Job.pull_fill defaults false")
	check(BeltItems.Job.split_balance == false, "Job.split_balance defaults false")
	check(BeltItems.Job.cut_guard == false, "Job.cut_guard defaults false")


func _test_read_age_safe() -> void:
	# (a) Front compression guard: mode 1 flowing lane gets a 6-tick late read with packed front items.
	for safe_on: bool in [false, true]:
		var sim := _new_sim()
		sim.edge_mode = BeltSim.EDGE_RUN_OFF
		sim.set("read_age_safe", safe_on)
		sim.set_lane(9, BeltSim.STRAIGHT, 256, 8, Vector2i(0, 0), Vector2i(128, 0), Vector2i(256, 0), 0, 0)
		sim.load_lane(9, 100, PackedInt64Array([1, 1, 48, 1, 2, 1, 112, 1, 3, 1, 176, 1]))
		sim.step_to(100)
		sim.step_to(106)
		# Late read as of tick 100 arrives at 106 (aged = 48): items at [0, 64, 128].
		sim.load_lane(9, 100, PackedInt64Array([11, 1, 0, 1, 12, 1, 64, 1, 13, 1, 128, 1]))
		sim.step_to(106)
		var li: PackedInt64Array = sim.lane_items(9)
		check(li.size() >= 10 and int(li[0]) == 3, "read_age_safe=%s: 3 items present (%s)" % [safe_on, li])
		var p0 := int(li[3])
		var p1 := int(li[6])
		var p2 := int(li[9])
		if not safe_on:
			check(p1 - p0 < 64, "read_age_safe=off crushes front gap < GAP (%d, %d)" % [p0, p1])
		else:
			check(p1 - p0 >= 64 and p2 - p1 >= 64, "read_age_safe=on preserves >= GAP from 0 (%d, %d, %d)" % [p0, p1, p2])

	# (b) Downstream packed untouched by run_belts=6: downstream lane 9 packed at front (not in batch), upstream lane 17 read late.
	for safe_on: bool in [false, true]:
		var sim := _new_sim()
		sim.edge_mode = BeltSim.EDGE_RUN_OFF
		sim.set("read_age_safe", safe_on)
		sim.set_lane(9, BeltSim.STRAIGHT, 256, 8, Vector2i(0, 0), Vector2i(128, 0), Vector2i(256, 0), 0, 0)
		sim.set_lane(17, BeltSim.STRAIGHT, 256, 8, Vector2i(256, 0), Vector2i(384, 0), Vector2i(512, 0), 0, 9)
		# Start at tick 100 so after step_to(100) + step_to(104) (5 ticks = 40), lane 9 sits packed at [0, 64, 128, 192].
		sim.load_lane(9, 100, PackedInt64Array([1, 1, 40, 1, 2, 1, 104, 1, 3, 1, 168, 1, 4, 1, 232, 1]))
		sim.step_to(100)
		sim.step_to(104)
		# At tick 104, lane 9 front is at 0 and packed (not read in this batch); lane 17 gets a late read from tick 100.
		sim.load_lane(17, 100, PackedInt64Array([20, 1, 16, 1, 21, 1, 80, 1]))
		sim.step_to(104)
		var li9: PackedInt64Array = sim.lane_items(9)
		var li17: PackedInt64Array = sim.lane_items(17)
		check(li9.size() >= 13 and li17.size() >= 7, "read_age_safe(b)=%s: lanes populated (%s / %s)" % [safe_on, li9, li17])
		var pos20 := int(li17[3])
		if not safe_on:
			check(pos20 == 0, "read_age_safe(b)=off ages lane 17 to 0 (%d)" % pos20)
		else:
			check(pos20 == 16, "read_age_safe(b)=on skips aging behind untouched packed downstream (%d)" % pos20)


func _test_pull_fill() -> void:
	# (a) Regression guard (bus-stand-uncapped): partial read pulling UIDs > MAX_SHIFT_PACKED (320 > 256) with
	# empty displaced_uid must NOT bypass MAX_SHIFT_PACKED or vacuum-close unread upstream packed items forward.
	for pf_on: bool in [false, true]:
		var sim := _new_sim()
		sim.set("pull_fill", pf_on)
		for k in 5:
			var key := (k + 1) * 8 + 1
			var nx := k * 8 + 1 if k > 0 else 0
			sim.set_lane(key, BeltSim.STRAIGHT, 256, 8, Vector2i(k * 256, 0), Vector2i(k * 256 + 128, 0), Vector2i((k + 1) * 256, 0), 0, nx)
		# Lane 1 (key 9) is empty (no displaced_uid); lanes 2..4 hold packed items 1..10 at 320..896.
		sim.load_lane(17, 100, PackedInt64Array([1, 1, 64, 1, 2, 1, 128, 1, 3, 1, 192, 1]))
		sim.load_lane(25, 100, PackedInt64Array([4, 1, 0, 1, 5, 1, 64, 1, 6, 1, 128, 1, 7, 1, 192, 1]))
		sim.load_lane(33, 100, PackedInt64Array([8, 1, 0, 1, 9, 1, 64, 1, 10, 1, 128, 1]))
		sim.step_to(100)
		sim.load_lane(9, 101, PackedInt64Array([1, 1, 0, 1, 2, 1, 64, 1, 3, 1, 128, 1, 4, 1, 192, 1]))
		sim.step_to(101)
		var pos_map := _items_by_uid(sim)
		var p5: Array = pos_map.get(5, [])
		var p10: Array = pos_map.get(10, [])
		check(p5 == [25, 56] and p10 == [33, 120],
			"pull_fill=%s keeps MAX_SHIFT_PACKED and does not yank unread suffix 5..10 (p5=%s p10=%s)" % [pf_on, p5, p10])

	# (b) Regression guard: same-line backward pull (> MAX_SHIFT_PACKED on L->id) does not trigger _push_back.
	var pb_out := {}
	for pf_on: bool in [false, true]:
		var sim := _new_sim()
		sim.set("pull_fill", pf_on)
		sim.set_lane(9, BeltSim.STRAIGHT, 256, 8, Vector2i(0, 0), Vector2i(128, 0), Vector2i(256, 0), 0, 0)
		sim.set_lane(17, BeltSim.STRAIGHT, 256, 8, Vector2i(256, 0), Vector2i(384, 0), Vector2i(512, 0), 0, 9)
		sim.set_lane(25, BeltSim.STRAIGHT, 256, 8, Vector2i(512, 0), Vector2i(640, 0), Vector2i(768, 0), 0, 17)
		sim.load_lane(9, 99, PackedInt64Array([101, 1, 0, 1, 97, 1, 64, 1, 98, 1, 128, 1, 99, 1, 192, 1]))
		sim.load_lane(17, 99, PackedInt64Array([103, 1, 0, 1, 104, 1, 64, 1]))
		sim.load_lane(25, 99, PackedInt64Array())
		sim.step_to(99)
		sim.load_lane(17, 100, PackedInt64Array([101, 1, 128, 1]))
		sim.step_to(100)
		pb_out[pf_on] = _items_by_uid(sim)
		check(not (pb_out[pf_on] as Dictionary).has(104),
			"pull_fill=%s matches off on same-line L->id _push_back (%s)" % [pf_on, pb_out[pf_on]])
	check(pb_out[true] == pb_out[false], "pull_fill=on matches off on same-line pull")

	# (c) Cut-edge guard: do not pull items past the front (pos < 0) across a downstream speed-change edge.
	for pf_on: bool in [false, true]:
		var sim2 := _new_sim()
		sim2.set("pull_fill", pf_on)
		sim2.set_lane(9, BeltSim.STRAIGHT, 256, 16, Vector2i(-256, 0), Vector2i(-128, 0), Vector2i(0, 0), 0, 0)
		sim2.set_lane(17, BeltSim.STRAIGHT, 256, 8, Vector2i(0, 0), Vector2i(128, 0), Vector2i(256, 0), 0, 9)
		sim2.set_lane(25, BeltSim.STRAIGHT, 256, 8, Vector2i(256, 0), Vector2i(384, 0), Vector2i(512, 0), 0, 17)
		sim2.load_lane(9, 100, PackedInt64Array([901, 1, 0, 1, 902, 1, 64, 1, 903, 1, 128, 1, 904, 1, 192, 1]))
		sim2.load_lane(17, 100, PackedInt64Array([1, 1, 16, 1, 2, 1, 80, 1, 3, 1, 144, 1, 4, 1, 208, 1]))
		sim2.load_lane(25, 100, PackedInt64Array([5, 1, 20, 1, 6, 1, 84, 1]))
		sim2.step_to(100)
		# step_to(101) steps item 1 to 8 on 17 and item 5 to 12 on 25 (blocked by 904 at 192 on 9).
		# A forward-shifted read of 25 ([5@0, 6@64], d = -12) pulls 1 to 8 - 12 = -4 < 0 unless guarded.
		sim2.load_lane(25, 101, PackedInt64Array([5, 1, 0, 1, 6, 1, 64, 1]))
		sim2.step_to(101)
		var after_1: Array = _items_by_uid(sim2).get(1, [])
		if not pf_on:
			check(after_1.size() == 2 and after_1[0] == 17 and after_1[1] < 0,
				"pull_fill(c)=off pulls item 1 past front to pos < 0 (%s)" % [after_1])
		else:
			check(after_1.size() == 2 and after_1[0] == 17 and after_1[1] >= 0,
				"pull_fill(c)=on guards speed-cut front: item 1 stays >= 0 (%s)" % [after_1])

	# (d) Regression guard (bus-stand-uncapped unverified gap): pulling item 1 from behind an empty [256..448) gap
	# must NOT vacuum-close unread suffix items 2..3 across the gap and open a hole ahead of upstream item 10.
	var sim_d := _new_sim()
	sim_d.set("pull_fill", true)
	for k in 5:
		var key := (k + 1) * 8 + 1
		var nx := k * 8 + 1 if k > 0 else 0
		sim_d.set_lane(key, BeltSim.STRAIGHT, 256, 8, Vector2i(k * 256, 0), Vector2i(k * 256 + 128, 0), Vector2i((k + 1) * 256, 0), 0, nx)
	# Lane 9 empty; lane 17 [256..512) has gap [256..448) and item 1 at 448; lane 25 has 2@0, 3@64; lane 33 has 10@0.
	sim_d.load_lane(17, 100, PackedInt64Array([1, 1, 192, 1]))
	sim_d.load_lane(25, 100, PackedInt64Array([2, 1, 0, 1, 3, 1, 64, 1]))
	sim_d.load_lane(33, 100, PackedInt64Array([10, 1, 0, 1]))
	sim_d.step_to(100)
	sim_d.load_lane(9, 101, PackedInt64Array([1, 1, 0, 1]))
	sim_d.step_to(101)
	var pm_d := _items_by_uid(sim_d)
	var p2: Array = pm_d.get(2, [])
	var p3: Array = pm_d.get(3, [])
	check(p2 == [17, 248] and p3 == [25, 56],
		"pull_fill(d) regression guard: unread suffix 2..3 stays at normal stepped places without vacuum-closing across gap (p2=%s p3=%s)" % [p2, p3])


func _count_items(sim: RefCounted, keys: Array) -> int:
	var n := 0
	for k: int in keys:
		n += int((sim.lane_items(k) as PackedInt64Array)[0])
	return n


func _setup_splitter(sim: RefCounted) -> void:
	# Unit 10: half 0 side 0 (in=81, out=85), half 1 side 0 (in=83, out=87).
	sim.step_to(0)
	sim.set_lane(97, BeltSim.STRAIGHT, 256, 8, Vector2i(256, 256), Vector2i(384, 256), Vector2i(512, 256), 0, 81)
	sim.set_lane(81, BeltSim.SPLIT_IN, 128, 8, Vector2i(128, 256), Vector2i(192, 256), Vector2i(256, 256), 0, 0)
	sim.set_lane(83, BeltSim.SPLIT_IN, 128, 8, Vector2i(128, 512), Vector2i(192, 512), Vector2i(256, 512), 0, 0)
	sim.set_lane(85, BeltSim.SPLIT_OUT, 128, 8, Vector2i(0, 256), Vector2i(64, 256), Vector2i(128, 256), 0, 105)
	sim.set_lane(87, BeltSim.SPLIT_OUT, 128, 8, Vector2i(0, 512), Vector2i(64, 512), Vector2i(128, 512), 0, 107)
	sim.set_lane(105, BeltSim.STRAIGHT, 256, 8, Vector2i(-256, 256), Vector2i(-128, 256), Vector2i(0, 256), 0, 0)
	sim.set_lane(107, BeltSim.STRAIGHT, 256, 8, Vector2i(-256, 512), Vector2i(-128, 512), Vector2i(0, 512), 0, 0)


func _test_split_balance() -> void:
	# (a) Extra items on a splitter output read carry back onto the input with split_balance=on too (count conserved).
	var carried := {}
	var totals := {}
	for sb_on: bool in [false, true]:
		var sim := _new_sim()
		sim.set("split_balance", sb_on)
		_setup_splitter(sim)
		sim.load_lane(97, 1, PackedInt64Array())
		sim.load_lane(81, 1, PackedInt64Array())
		sim.load_lane(83, 1, PackedInt64Array())
		sim.load_lane(85, 1, PackedInt64Array([2, 1, 0, 1, 3, 1, 64, 1, 7, 1, 120, 1]))
		sim.load_lane(87, 1, PackedInt64Array())
		sim.load_lane(105, 1, PackedInt64Array([1, 1, 0, 1, 10, 1, 64, 1, 11, 1, 128, 1, 12, 1, 192, 1]))
		sim.load_lane(107, 1, PackedInt64Array())
		sim.step_to(2)
		# Read of SPLIT_OUT 85 adds item 4 at 0 and omits 7, pushing 7 past 85's back (128).
		sim.load_lane(85, 3, PackedInt64Array([4, 1, 0, 1, 2, 1, 64, 1, 3, 1, 120, 1]))
		sim.step_to(3)
		var li81: PackedInt64Array = sim.lane_items(81)
		var li83: PackedInt64Array = sim.lane_items(83)
		var carried_in := int(li81[0]) + int(li83[0])
		check(int(sim.n_carried) > 0 and carried_in > 0,
			"split_balance=%s carries extra items back onto input (carried=%d, in81=%s, in83=%s)" % [sb_on, sim.n_carried, li81, li83])
		carried[sb_on] = [int(sim.n_carried), li81, li83, sim.lane_items(85)]
		totals[sb_on] = _count_items(sim, [97, 81, 83, 85, 87, 105, 107])
	check(carried[true] == carried[false], "split_balance=on carries back exactly as off: %s vs %s" % [carried[true], carried[false]])
	check(totals[true] == totals[false] and int(totals[true]) >= 7,
		"split_balance=on conserves items at splitter (%s vs %s)" % [totals[true], totals[false]])

	# (b) Packed rows and input holds only let go on game evidence (later row/read), never on output guesses.
	var held := {}
	for sb_on: bool in [false, true]:
		var sim := _new_sim()
		sim.set("split_balance", sb_on)
		sim.set("split_packed", true)
		_setup_splitter(sim)
		sim.load_lane(97, 1, PackedInt64Array())
		sim.load_lane(81, 1, PackedInt64Array([301, 1, 0, 1]))
		sim.load_lane(83, 1, PackedInt64Array())
		sim.load_lane(85, 1, PackedInt64Array())
		sim.load_lane(87, 1, PackedInt64Array([201, 1, 0, 1, 202, 1, 40, 1]))
		sim.load_lane(105, 1, PackedInt64Array())
		sim.load_lane(107, 1, PackedInt64Array([203, 1, 0, 1, 204, 1, 64, 1, 205, 1, 128, 1, 206, 1, 192, 1]))
		sim.step_to(2)
		sim.add_split_packed(10, 0, 2, 1, 301, 0)
		sim.hold_input(81, 2, PackedInt64Array([301, 1, 0, 1]))
		sim.step_to(10)
		check(int(sim.lane_items(81)[0]) == 1 and int(sim.lane_items(85)[0]) == 0,
			"split_balance=%s: before HOLD_TTL 301 held on 81" % [sb_on])
		sim.step_to(22)
		var on85 := int(sim.lane_items(85)[0]) + int(sim.lane_items(105)[0])
		check(on85 == 0 and int(sim.lane_items(81)[0]) == 1,
			"split_balance=%s keeps 301 held while packed row holds it at front (on85=%d)" % [sb_on, on85])
		sim.add_split_packed(10, 0, 24, 23, 0, 0)
		sim.step_to(40)
		held[sb_on] = [sim.lane_items(81), sim.lane_items(85), sim.lane_items(87), sim.lane_items(105), sim.lane_items(107)]
		check(int(sim.lane_items(81)[0]) == 0, "split_balance=%s: 301 crosses once packed row lets go (%s)" % [sb_on, held[sb_on]])
	check(held[true] == held[false], "split_balance=on crosses identically to off: %s vs %s" % [held[true], held[false]])

	# (c) BeltDrawNative.ask_starving_splitters bypasses ASK_AGAIN_MSEC (3000 ms) down to ASK_STARVE_MSEC (250 ms).
	for ask_on: bool in [false, true]:
		var sim := _new_sim()
		var draw := _new_draw(sim)
		draw.set("ask_starving_splitters", ask_on)
		_setup_splitter(sim)
		for k: int in [97, 81, 83, 85, 87, 105, 107]:
			var kind := BeltSim.STRAIGHT
			var ln := 256
			if k == 81 or k == 83:
				kind = BeltSim.SPLIT_IN
				ln = 128
			elif k == 85 or k == 87:
				kind = BeltSim.SPLIT_OUT
				ln = 128
			draw.set_lane(k, _lane_meta(kind, ln, 8, 0, 0, ln, 0))
		sim.load_lane(85, 1, PackedInt64Array())
		sim.load_lane(105, 1, PackedInt64Array())
		sim.step_to(2)
		# First drift check mismatch on 85 (SPLIT_OUT) and 105 (1-hop downstream) at now_msec = 1000.
		sim.check_lane(85, 2, 2, 0, 64, 9001, 9002)
		sim.check_lane(105, 2, 2, 0, 64, 9003, 9004)
		sim.step_to(3)
		var ch1: Dictionary = sim.take_changes()
		var res1: Dictionary = draw.run_job(ch1, {"fold": 3.0, "now_msec": 1000, "ask_starving_splitters": ask_on})
		var rs1: PackedInt64Array = res1.get("resend", PackedInt64Array())
		check(rs1.has(85) and rs1.has(105), "ask_starving_splitters=%s: first ask sends 85 & 105 (%s)" % [ask_on, rs1])
		# Second mismatch 500 ms later (< ASK_AGAIN_MSEC 3000 ms, >= ASK_STARVE_MSEC 250 ms).
		sim.check_lane(85, 4, 2, 0, 64, 9001, 9002)
		sim.check_lane(105, 4, 2, 0, 64, 9003, 9004)
		sim.step_to(5)
		var ch2: Dictionary = sim.take_changes()
		var res2: Dictionary = draw.run_job(ch2, {"fold": 5.0, "now_msec": 1500, "ask_starving_splitters": ask_on})
		var rs2: PackedInt64Array = res2.get("resend", PackedInt64Array())
		if not ask_on:
			check(rs2.is_empty() and int(res2.get("ask_held", 0)) == 2,
				"ask_starving_splitters=off holds backoff for 3000 ms (rs=%s held=%s)" % [rs2, res2.get("ask_held")])
		else:
			check(rs2.has(85) and rs2.has(105) and int(res2.get("ask_held", 0)) == 0,
				"ask_starving_splitters=on bypasses 3000 ms backoff at 500 ms (%s)" % [rs2])
			# Third mismatch 100 ms later (< ASK_STARVE_MSEC 250 ms) is rate-limited.
			sim.check_lane(85, 6, 2, 0, 64, 9001, 9002)
			sim.check_lane(105, 6, 2, 0, 64, 9003, 9004)
			sim.step_to(7)
			var ch3: Dictionary = sim.take_changes()
			var res3: Dictionary = draw.run_job(ch3, {"fold": 7.0, "now_msec": 1600, "ask_starving_splitters": true})
			var rs3: PackedInt64Array = res3.get("resend", PackedInt64Array())
			check(rs3.is_empty() and int(res3.get("ask_held", 0)) == 2,
				"ask_starving_splitters=on caps re-asks at ASK_STARVE_MSEC 250 ms (rs=%s held=%s)" % [rs3, res3.get("ask_held")])


func _test_cut_guard() -> void:
	var known_map: Dictionary = {1: [Vector3.ZERO, true, 0.07, 0]}
	# (a) Premature _cut_at_stop truncation guarded when ch has a subsequent v > 0 resume.
	for cg_on: bool in [false, true]:
		var sim := _new_sim()
		sim.edge_mode = BeltSim.EDGE_RUN_OFF
		var draw := _new_draw(sim)
		draw.set("cut_guard", cg_on)
		sim.set_lane(9, BeltSim.STRAIGHT, 256, 8, Vector2i(0, 0), Vector2i(128, 0), Vector2i(256, 0), 0, 0)
		draw.set_lane(9, _lane_meta(BeltSim.STRAIGHT, 256, 8, 0, 0, 256, 0))
		sim.load_lane(9, 100, PackedInt64Array([500, 1, 200, 1]))
		sim.step_to(100)
		sim.step_to(101)
		var ch0: Dictionary = sim.take_changes()
		draw.run_job(ch0, {"fold": 101.0, "base": 0.0, "now_msec": 1000, "known": known_map, "cut_guard": cg_on})
		# Synthetic changes: transient v=0 stop at tick 103 followed by v=8 resume at tick 104.
		var ch1 := {
			"uid": PackedInt64Array([500, 500]),
			"item": PackedInt32Array([1, 1]),
			"stack": PackedInt32Array([1, 1]),
			"key": PackedInt64Array([9, 9]),
			"pos": PackedInt32Array([176, 176]),
			"tick": PackedInt64Array([103, 104]),
			"speed": PackedInt32Array([0, 8]),
			"reach": PackedInt32Array([0, 176]),
			"run": PackedInt32Array([0, 176]),
			"gone": PackedInt64Array(),
			"mismatch": PackedInt64Array(),
		}
		var res1: Dictionary = draw.run_job(ch1, {"fold": 101.0, "base": 0.0, "now_msec": 1016, "cut_guard": cg_on})
		if not cg_on:
			check(int(res1.get("early_stop", 0)) == 1, "cut_guard=off cuts at transient stop (%s)" % [res1.get("early_stop")])
		else:
			check(int(res1.get("early_stop", 0)) == 0, "cut_guard=on skips premature cut when ch resumes (%s)" % [res1.get("early_stop")])

	# (b) Spurious _hold: T <= now change following an out-of-order T > now change in coalesce.
	for cg_on: bool in [false, true]:
		var sim := _new_sim()
		var draw := _new_draw(sim)
		draw.set("cut_guard", cg_on)
		sim.set_lane(9, BeltSim.STRAIGHT, 256, 8, Vector2i(0, 0), Vector2i(128, 0), Vector2i(256, 0), 0, 0)
		draw.set_lane(9, _lane_meta(BeltSim.STRAIGHT, 256, 8, 0, 0, 256, 0))
		sim.load_lane(9, 100, PackedInt64Array([501, 1, 128, 1]))
		sim.step_to(100)
		sim.take_changes()
		var ch := {
			"uid": PackedInt64Array([501, 501]),
			"item": PackedInt32Array([1, 1]),
			"stack": PackedInt32Array([1, 1]),
			"key": PackedInt64Array([9, 9]),
			"pos": PackedInt32Array([120, 128]),
			"tick": PackedInt64Array([105, 100]),
			"speed": PackedInt32Array([8, 8]),
			"reach": PackedInt32Array([120, 128]),
			"run": PackedInt32Array([120, 128]),
			"gone": PackedInt64Array(),
			"mismatch": PackedInt64Array(),
		}
		draw.run_job(ch, {"fold": 100.0, "base": 0.0, "now_msec": 1000, "known": known_map, "cut_guard": cg_on})
		var d: Array = draw.drawn(1, 100.0)
		var drawn_n := 0
		for e in d:
			if e != null:
				drawn_n += 1
		if not cg_on:
			check(drawn_n == 0, "cut_guard=off withholds T<=now item behind out-of-order T>now (%s)" % [d])
		else:
			check(drawn_n == 1, "cut_guard=on draws T<=now live item instead of spurious hold (%s)" % [d])

	# (c) hide_at <= show_at on live active lane item while BeltSim still holds it.
	for cg_on: bool in [false, true]:
		var sim := _new_sim()
		var draw := _new_draw(sim)
		draw.set("cut_guard", cg_on)
		sim.set_lane(9, BeltSim.STRAIGHT, 256, 8, Vector2i(0, 0), Vector2i(128, 0), Vector2i(256, 0), 0, 0)
		draw.set_lane(9, _lane_meta(BeltSim.STRAIGHT, 256, 8, 0, 0, 256, 0))
		sim.load_lane(9, 100, PackedInt64Array([502, 1, 128, 1]))
		sim.step_to(100)
		sim.take_changes()
		# First job: fresh item placed via drop_handoffs (show_at = 105 > fold = 102) and now_uid (hide_at = 102 <= 105).
		var ch := {
			"uid": PackedInt64Array([502]),
			"item": PackedInt32Array([1]),
			"stack": PackedInt32Array([1]),
			"key": PackedInt64Array([9]),
			"pos": PackedInt32Array([112]),
			"tick": PackedInt64Array([102]),
			"speed": PackedInt32Array([8]),
			"reach": PackedInt32Array([112]),
			"run": PackedInt32Array([112]),
			"gone": PackedInt64Array(),
			"mismatch": PackedInt64Array(),
			"now_uid": PackedInt64Array([502]),
		}
		draw.run_job(ch, {
			"fold": 102.5,
			"base": 0.0,
			"now_msec": 1000,
			"known": known_map,
			"drop_glide": true,
			"drop_handoff_uid": PackedInt64Array([502]),
			"drop_handoff_tick": PackedInt64Array([105]),
			"cut_guard": cg_on,
		})
		var d: Array = draw.drawn(1, 102.5)
		var drawn_n := 0
		for e in d:
			if e != null:
				drawn_n += 1
		if not cg_on:
			check(drawn_n == 0, "cut_guard=off hides active item when hide_at <= show_at (%s)" % [d])
		else:
			check(drawn_n == 1, "cut_guard=on retains live active item despite hide_at <= show_at (%s)" % [d])


func _full_sl(base_uid: int, item_id: int, count: int = 4, pos0: int = 0) -> PackedInt64Array:
	var out := PackedInt64Array()
	for i in count:
		out.append_array([base_uid + i, item_id, pos0 + i * 64, 1])
	return out


func _test_lattice_unfreeze() -> void:
	if not ClassDB.class_exists("BeltLatticeNative"):
		check(false, "BeltLatticeNative loaded for lattice_unfreeze tests")
		return
	var lat_chk: RefCounted = ClassDB.instantiate("BeltLatticeNative")
	check(BeltLattice.unfreeze == false, "BeltLattice.unfreeze defaults false")
	check(lat_chk.get("unfreeze") == false, "BeltLatticeNative.unfreeze defaults false")
	check(Switches.is_known("--belt-draw-lattice-unfreeze"), "Switches.REGISTRY knows --belt-draw-lattice-unfreeze")
	var live_ids := {}
	for l: Array in BeltItems.LIVE_VERIFY:
		live_ids[str(l[0])] = true
	check(live_ids.has("lattice_unfreeze"), "LIVE_VERIFY has lattice_unfreeze")
	var prev_uf := BeltLattice.unfreeze
	BeltItems.read_flags(PackedStringArray(["--belt-draw-lattice-unfreeze"]))
	check(BeltLattice.unfreeze == true, "read_flags --belt-draw-lattice-unfreeze -> true")
	BeltItems.read_flags(PackedStringArray(["--belt-draw-lattice-unfreeze=off"]))
	check(BeltLattice.unfreeze == false, "read_flags --belt-draw-lattice-unfreeze=off -> false")
	BeltItems.read_flags(PackedStringArray(["--belt-draw-lattice-unfreeze=on"]))
	check(BeltLattice.unfreeze == true, "read_flags --belt-draw-lattice-unfreeze=on -> true")
	BeltLattice.unfreeze = prev_uf

	var known := {1: [Vector3.ZERO, true, 0.07, 1]}
	var view := Rect2(-50.0, -50.0, 120.0, 120.0)

	# 1. Hysteresis UNFREEZE_CHECKS=2 startup without SETTLE_GAPS stall, and normal stop on v == 0.
	for uf_on: bool in [false, true]:
		var sim := _new_sim()
		sim.edge_mode = BeltSim.EDGE_STOP
		sim.set_lane(1, BeltSim.STRAIGHT, 256, 8, Vector2i(-256, 0), Vector2i(-128, 0), Vector2i(0, 0), 0, 0)
		sim.set_lane(9, BeltSim.STRAIGHT, 256, 8, Vector2i(0, 0), Vector2i(128, 0), Vector2i(256, 0), 0, 1)
		sim.set_lane(17, BeltSim.STRAIGHT, 256, 8, Vector2i(256, 0), Vector2i(384, 0), Vector2i(512, 0), 0, 9)
		sim.load_lane(1, 0, _full_sl(100, 1))
		sim.load_lane(9, 0, _full_sl(200, 1))
		sim.load_lane(17, 0, _full_sl(300, 1))
		sim.step_to(1)

		var lat: RefCounted = ClassDB.instantiate("BeltLatticeNative")
		lat.set_sim(sim)
		lat.set_creep_step(false)
		lat.set_close(false)
		lat.set_unfreeze(uf_on)
		lat.set_lane(1, _lane_meta(BeltSim.STRAIGHT, 256, 8, -256, 0, 0, 0), PackedFloat64Array())
		lat.set_lane(9, _lane_meta(BeltSim.STRAIGHT, 256, 8, 0, 0, 256, 0), PackedFloat64Array())
		lat.set_lane(17, _lane_meta(BeltSim.STRAIGHT, 256, 8, 256, 0, 512, 0), PackedFloat64Array())
		lat.note_read(9, 256, _full_sl(200, 1))
		lat.note_read(17, 256, _full_sl(300, 1))
		lat.set_drawn_tick(1)
		lat.update(1, view, true, known, -1, false, false, 0.0, 0.16, true, true, true, true, true, true)
		check(lat.drawn_speed(9) == 0 and lat.drawn_speed(17) == 0,
			"unfreeze=%s: stopped lanes start at v=0" % uf_on)

		# Open exit at tick 2: 1st moving check at tick 3 stays at 0 (UNFREEZE_CHECKS=2 / SPEED_CHECKS=2).
		sim.edge_mode = BeltSim.EDGE_RUN_OFF
		sim.load_lane(1, 2, PackedInt64Array())
		sim.step_to(3)
		lat.set_drawn_tick(3)
		lat.update(3, view, true, known, -1, false, false, 0.0, 0.16, true, true, true, true, true, true)
		check(lat.drawn_speed(9) == 0, "unfreeze=%s: 1st moving check held at 0 (v=%d)" % [uf_on, lat.drawn_speed(9)])

		# 2nd moving check at tick 5 ((5-3)*8 = 16 >= GAP/4): unfreeze=on starts without SETTLE_GAPS stall; off stalls.
		sim.step_to(5)
		lat.set_drawn_tick(5)
		lat.update(5, view, true, known, -1, false, false, 0.0, 0.16, true, true, true, true, true, true)
		if not uf_on:
			check(lat.drawn_speed(9) == 0, "unfreeze=off stalls lane 9 at startup (v=%d)" % lat.drawn_speed(9))
		else:
			check(lat.drawn_speed(9) == 8 and lat.drawn_speed(17) == 8,
				"unfreeze=on unfreezes on 2nd moving check without SETTLE_GAPS stall (%d, %d)" % [lat.drawn_speed(9), lat.drawn_speed(17)])

		# Normal stop behavior when v == 0 (never fabricate motion on stopped lanes).
		if uf_on:
			sim.edge_mode = BeltSim.EDGE_STOP
			sim.load_lane(1, 6, _full_sl(150, 1))
			sim.load_lane(9, 6, _full_sl(250, 1))
			sim.load_lane(17, 6, _full_sl(350, 1))
			sim.step_to(8)
			lat.set_drawn_tick(8)
			lat.update(8, view, true, known, -1, false, false, 0.0, 0.16, true, true, true, true, true, true)
			check(lat.drawn_speed(9) == 0 and lat.drawn_speed(17) == 0,
				"unfreeze=on keeps normal stop behavior when v==0 (%d, %d)" % [lat.drawn_speed(9), lat.drawn_speed(17)])

	# 2. No FLOW_GATE freeze when unfreeze=true.
	for uf_on: bool in [false, true]:
		var sim := _new_sim()
		sim.edge_mode = BeltSim.EDGE_RUN_OFF
		sim.set_lane(9, BeltSim.STRAIGHT, 256, 8, Vector2i(0, 0), Vector2i(128, 0), Vector2i(256, 0), 0, 0)
		sim.load_lane(9, 0, _full_sl(400, 1, 4, 16))
		sim.step_to(0)
		sim.step_to(1)

		var lat: RefCounted = ClassDB.instantiate("BeltLatticeNative")
		lat.set_sim(sim)
		lat.set_creep(true)
		lat.set_creep_flow(true)
		lat.set_creep_step(false)
		lat.set_settle(false)
		lat.set_unfreeze(uf_on)
		lat.set_lane(9, _lane_meta(BeltSim.STRAIGHT, 256, 8, 0, 0, 256, 0), PackedFloat64Array())
		lat.note_read(9, 256, _full_sl(400, 1, 4, 16))
		lat.set_drawn_tick(1)
		lat.update(1, view, true, known, -1, false, false, 0.0, 0.16, true, true, true, true, true, true)
		check(lat.drawn_speed(9) == 8, "flow_gate setup uf=%s: lane 9 starts moving (%d)" % [uf_on, lat.drawn_speed(9)])

		# Keep front uid 400 repeating in sim so flow_q stays < FLOW_GATE across FLOW_GATE_TICKS (120).
		for t in range(3, 130, 2):
			sim.load_lane(9, t, _full_sl(400, 1, 4, 16))
			sim.step_to(t)
			sim.step_to(t + 1)
			lat.set_drawn_tick(t + 1)
			lat.update(t + 1, view, true, known, -1, false, false, 0.0, 0.16, true, true, true, true, true, true)
		if not uf_on:
			check(lat.drawn_speed(9) == 0, "unfreeze=off triggers FLOW_GATE freeze (%d)" % lat.drawn_speed(9))
		else:
			check(lat.drawn_speed(9) == 8, "unfreeze=on skips FLOW_GATE freeze (%d)" % lat.drawn_speed(9))

	# 3. Speed-tier m[2] isolation stays intact when unfreeze=on: red lane 9 (speed 16) <- yellow lane 17 (speed 8).
	var sim_u := _new_sim()
	sim_u.edge_mode = BeltSim.EDGE_STOP
	sim_u.set_lane(1, BeltSim.STRAIGHT, 256, 16, Vector2i(-256, 0), Vector2i(-128, 0), Vector2i(0, 0), 0, 0)
	sim_u.set_lane(9, BeltSim.STRAIGHT, 256, 16, Vector2i(0, 0), Vector2i(128, 0), Vector2i(256, 0), 0, 1)
	sim_u.set_lane(17, BeltSim.STRAIGHT, 256, 8, Vector2i(256, 0), Vector2i(384, 0), Vector2i(512, 0), 0, 9)
	sim_u.set_lane(25, BeltSim.STRAIGHT, 256, 8, Vector2i(512, 0), Vector2i(640, 0), Vector2i(768, 0), 0, 17)
	sim_u.load_lane(1, 0, _full_sl(500, 1))
	sim_u.load_lane(9, 0, _full_sl(600, 1))
	sim_u.load_lane(17, 0, _full_sl(700, 1))
	sim_u.load_lane(25, 0, _full_sl(800, 1))
	sim_u.step_to(1)

	var lat_u: RefCounted = ClassDB.instantiate("BeltLatticeNative")
	lat_u.set_sim(sim_u)
	lat_u.set_creep_step(false)
	lat_u.set_close(false)
	lat_u.set_unfreeze(true)
	lat_u.set_lane(1, _lane_meta(BeltSim.STRAIGHT, 256, 16, -256, 0, 0, 0), PackedFloat64Array())
	lat_u.set_lane(9, _lane_meta(BeltSim.STRAIGHT, 256, 16, 0, 0, 256, 0), PackedFloat64Array())
	lat_u.set_lane(17, _lane_meta(BeltSim.STRAIGHT, 256, 8, 256, 0, 512, 0), PackedFloat64Array())
	lat_u.set_lane(25, _lane_meta(BeltSim.STRAIGHT, 256, 8, 512, 0, 768, 0), PackedFloat64Array())
	lat_u.note_read(9, 256, _full_sl(600, 1))
	lat_u.note_read(17, 256, _full_sl(700, 1))
	lat_u.set_drawn_tick(1)
	lat_u.update(1, view, true, known, -1, false, false, 0.0, 0.16, true, true, true, true, true, true)
	sim_u.edge_mode = BeltSim.EDGE_RUN_OFF
	sim_u.load_lane(1, 2, PackedInt64Array())
	sim_u.step_to(3)
	lat_u.set_drawn_tick(3)
	lat_u.update(3, view, true, known, -1, false, false, 0.0, 0.16, true, true, true, true, true, true)
	sim_u.step_to(5)
	lat_u.set_drawn_tick(5)
	lat_u.update(5, view, true, known, -1, false, false, 0.0, 0.16, true, true, true, true, true, true)
	check(lat_u.drawn_speed(9) == 16 and lat_u.drawn_speed(17) <= 8,
		"unfreeze=on keeps speed-tier m[2] isolated (red=%d, yellow=%d)" % [lat_u.drawn_speed(9), lat_u.drawn_speed(17)])


func _initialize() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_exists("BeltSimNative") or not ClassDB.class_exists("BeltDrawNative"):
		printerr("FAIL: BeltSimNative / BeltDrawNative not loaded")
		quit(1)
		return
	_test_defaults()
	_test_read_age_safe()
	_test_pull_fill()
	_test_split_balance()
	_test_cut_guard()
	_test_lattice_unfreeze()
	print("belt_g1a_test: %d checks, %d failures" % [checks, fails])
	quit(1 if fails > 0 else 0)
