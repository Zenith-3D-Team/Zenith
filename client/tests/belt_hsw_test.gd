extends SceneTree
## (G4a) Tests for --belt-verify-hand (`hsw` + `hello.hp` + Rules 1-7 + `hand_stream.json` replay).
## Verifies switch/bridge/dispatch/stats wiring, zero-overhead when off, 100% C++/GDScript parity
## across all 7 rules and across all 1,100 records of tools/belt_live/fixtures/hand_stream.json.
##   godot --headless --audio-driver Dummy --path client -s res://tests/belt_hsw_test.gd

const BeltSim := preload("res://scripts/world/belt_sim.gd")
const BeltItems := preload("res://scripts/world/belt_items.gd")
const BeltPredict := preload("res://scripts/world/belt_predict.gd")
const BeltGroups := preload("res://scripts/world/belt_groups.gd")
const BeltVerifyStats := preload("res://scripts/world/belt_verify_stats.gd")
const Switches := preload("res://scripts/switches.gd")
const BridgeScript := preload("res://scripts/net/bridge.gd")
const BeltV2 := preload("res://scripts/world/belt_v2_adapter.gd")
const Wire := preload("res://scripts/util/wire.gd")

const CHANGE_KEYS := ["uid", "item", "stack", "key", "pos", "tick", "gone", "gone_tick", "gone_at", "gone_why",
	"hand_uid", "hand_tick", "hand_ins", "hand_key", "hand_pos", "hand_why"]

var fails := 0
var checks := 0


func check(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		fails += 1
		printerr("FAIL: ", what)


func _new_sims() -> Array:
	var gd: RefCounted = BeltSim.new()
	var sims: Array = [gd]
	if ClassDB.class_exists(&"BeltSimNative"):
		sims.append(ClassDB.instantiate("BeltSimNative"))
	return sims


func _lane_has_uid(s: RefCounted, keys: PackedInt64Array, uid: int) -> bool:
	for k: int in keys:
		var li: PackedInt64Array = s.lane_items(k)
		var n := int(li[0]) if not li.is_empty() else 0
		for i: int in range(n):
			if int(li[1 + i * 3]) == uid:
				return true
	return false


func _lane_snapshot(sim: RefCounted, keys: PackedInt64Array) -> Array:
	var out: Array = []
	for k: int in keys:
		out.append([k, sim.lane_items(k)])
	return out


func _check_parity(gd: RefCounted, nat: RefCounted, keys: PackedInt64Array, tag: String) -> void:
	if nat == null:
		return
	var cg: Dictionary = gd.take_changes()
	var cn: Dictionary = nat.take_changes()
	for k: String in CHANGE_KEYS:
		if cg[k] != cn[k]:
			check(false, "%s parity mismatch in changes[%s]: gd=%s nat=%s" % [tag, k, cg[k], cn[k]])
			return
	var nh_g: PackedInt64Array = gd.get("n_hand")
	var nh_n: PackedInt64Array = nat.get("n_hand")
	if nh_g != nh_n:
		check(false, "%s parity mismatch in n_hand: gd=%s nat=%s" % [tag, nh_g, nh_n])
		return
	var hs_g: Dictionary = gd.hsw_stats()
	var hs_n: Dictionary = nat.hsw_stats()
	if hs_g != hs_n:
		check(false, "%s parity mismatch in hsw_stats: gd=%s nat=%s" % [tag, hs_g, hs_n])
		return
	var sg := _lane_snapshot(gd, keys)
	var sn := _lane_snapshot(nat, keys)
	if sg != sn:
		check(false, "%s parity mismatch in lane_items" % tag)
		return
	check(true, "%s parity ok" % tag)


func _setup_straight_e(sim: RefCounted, unit: int, tx: int, ty: int, step := 8) -> void:
	var bx := tx * 256
	var by := ty * 256
	sim.set_lane(unit * 8 + 1, BeltSim.STRAIGHT, 256, step,
		Vector2i(bx + 256, by + 64), Vector2i(bx + 128, by + 64), Vector2i(bx, by + 64), 0, 0)
	sim.set_lane(unit * 8 + 2, BeltSim.STRAIGHT, 256, step,
		Vector2i(bx + 256, by + 192), Vector2i(bx + 128, by + 192), Vector2i(bx, by + 192), 0, 0)


func _test_wiring_and_off() -> void:
	var prev_args: PackedStringArray = Switches.args().duplicate()
	check(Switches.REGISTRY.has("--belt-verify-hand"), "Switches.REGISTRY has --belt-verify-hand")
	var v2_def: bool = BeltV2.effective_verify_hand()
	check(BeltItems.Job.verify_hand == v2_def, "BeltItems.Job.verify_hand matches default V2 capability (%s)" % v2_def)
	check("verify_hand" in BeltItems.LIVE_SIM, "LIVE_SIM includes verify_hand")
	check(not ("verify_hand" in BeltItems.NATIVE_ONLY), "verify_hand is NOT in NATIVE_ONLY")
	var live_ids := {}
	for l: Array in BeltItems.LIVE_VERIFY:
		live_ids[str(l[0])] = true
	check(live_ids.has("verify_hand"), "LIVE_VERIFY includes verify_hand")

	var br: Node = BridgeScript.new()
	check(br.get("belt_verify_hand") == v2_def, "Bridge.belt_verify_hand matches default V2 capability (%s)" % v2_def)
	Switches.set_test_args(PackedStringArray(["--belt-engine=v1"]))
	BeltV2.read_flags(Switches.args())
	BeltItems.read_flags(Switches.args())
	check(BeltItems.Job.verify_hand == false and br.get("belt_verify_hand") == false,
		"V1 default disables both Job.verify_hand and Bridge.belt_verify_hand")
	Switches.set_test_args(prev_args)
	Switches.reset_cache()
	BeltV2.read_flags(Switches.args())
	BeltItems.read_flags(Switches.args())
	check(BridgeScript.BELT_MESSAGES.get("hsw", false) == true, "BELT_MESSAGES includes hsw")
	check(not BridgeScript.LIVE_FAST_MESSAGES.has("hsw"), "LIVE_FAST_MESSAGES does not include hsw")
	check(not BridgeScript.MULTI_SNAPSHOT_MESSAGES.has("hsw"), "MULTI_SNAPSHOT_MESSAGES does not include hsw")
	br.free()

	# Read flags + _hsw_prepend main-thread lookup + z==1 delta decode round-trip + zero-overhead off.
	var prev_vh := BeltItems.Job.verify_hand
	BeltItems.read_flags(PackedStringArray(["--belt-verify-hand"]))
	check(BeltItems.Job.verify_hand == true, "read_flags bare --belt-verify-hand enables")
	BeltItems.read_flags(PackedStringArray(["--belt-verify-hand=off"]))
	check(BeltItems.Job.verify_hand == false, "read_flags --belt-verify-hand=off disables")
	BeltItems.read_flags(PackedStringArray(["--belt-verify-hand=on"]))
	check(BeltItems.Job.verify_hand == true, "read_flags --belt-verify-hand=on enables")

	# Mock Job._handle_hsw with z==1 delta encoding, both off (ignored) and on (applied).
	var st := BeltItems.State.new()
	st.sim = BeltSim.new()
	st.sim.set("edge_mode", BeltSim.EDGE_STOP)
	_setup_straight_e(st.sim, 10, 5, 5, 8)
	st.sim.step_to(0)
	var job := BeltItems.Job.new()
	job.state = st
	# Two z==1 delta records:
	# rec0: [1, 100, 10, 141, 1, 0, 5, 10, 2, 120, 1] (SWING -> lands at 15, line 2, pos 120)
	# rec1 (delta): [1-1=0 -> 1, +100->200, ... actually test kind 1 then kind 4(LANDED)=3 delta, unit 100->100(0), tick 10->20(+10), ...]
	var d_msg := {
		"t": "hsw",
		"k": 12,
		"z": 1,
		"l": [
			1, 100, 10, 141, 1, 0, 5, 10, 2, 120, 1,
			0, 0, 10, 0, 0, 0, 2, 0, 0, -40, 0, # second SWING on same unit at tick 20, ticks 7, place 80
		],
	}
	BeltItems.Job.verify_hand = false
	st.sim.set("verify_hand", false)
	job._handle(d_msg)
	st.sim.step_to(30)
	var hs_off: Dictionary = st.sim.hsw_stats()
	check(int(hs_off["hsw_swings"]) == 0 and int(st.sim.lane_items(82)[0]) == 0,
		"off: hsw ignored with zero overhead/state (%s)" % str(hs_off))

	BeltItems.Job.verify_hand = true
	st.sim.set("verify_hand", true)
	job._handle({"t": "_hsw_ins", "u": 100, "px": 5 * 256 + 128, "py": 4 * 256 + 128, "dx": 5 * 256 + 128, "dy": 5 * 256 + 179, "bs": 1})
	job._handle(d_msg)
	st.sim.step_to(28)
	var hs_on: Dictionary = st.sim.hsw_stats()
	var li82: PackedInt64Array = st.sim.lane_items(82)
	check(int(hs_on["hsw_swings"]) == 2 and int(li82[0]) == 2,
		"z==1 delta decode applies both swings cleanly: stats=%s li=%s" % [hs_on, li82])
	# EV_DROPPED (kind == 2) in _handle_ie cancels unlanded swing via hsw_note_ie
	job._handle({"t": "_hsw_ins", "u": 101, "px": 5 * 256 + 128, "py": 4 * 256 + 128, "dx": 5 * 256 + 128, "dy": 5 * 256 + 179, "bs": 1})
	job._handle({"t": "hsw", "k": 29, "z": 0, "l": [1, 101, 28, 141, 1, 0, 10, 10, 2, 120, 1]})
	st.sim.step_to(29)
	job._handle({"t": "ie", "l": [2, 101, 29, 0, 0, 0, 0, 0, 0]})
	st.sim.step_to(40)
	var hs_ie2: Dictionary = st.sim.hsw_stats()
	check(int(hs_ie2["hsw_ie_dropped"]) == 1 and int((st.sim.lane_items(82) as PackedInt64Array)[0]) == 2,
		"EV_DROPPED (kind == 2) forwards to hsw_note_ie and drops unlanded swing: %s li=%s" % [str(hs_ie2), str(st.sim.lane_items(82))])
	st.sim.set("verify_hand", false)
	check(st.sim.get("verify_hand") == false, "verify_hand toggled off")
	BeltItems.Job.verify_hand = prev_vh

	# Also verify off state explicitly: count == 0
	var st_off := BeltItems.State.new()
	st_off.sim = BeltSim.new()
	st_off.sim.set("edge_mode", BeltSim.EDGE_STOP)
	_setup_straight_e(st_off.sim, 10, 5, 5, 8)
	st_off.sim.step_to(0)
	var job_off := BeltItems.Job.new()
	job_off.state = st_off
	BeltItems.Job.verify_hand = false
	st_off.sim.set("verify_hand", false)
	job_off._handle(d_msg)
	st_off.sim.step_to(30)
	check(int(st_off.sim.lane_items(82)[0]) == 0, "off: lane 82 remains empty")


func _test_all_7_rules_parity() -> void:
	var sims := _new_sims()
	var gd: RefCounted = sims[0]
	var nat: RefCounted = sims[1] if sims.size() > 1 else null
	var keys := PackedInt64Array([81, 82, 91, 92, 101, 102, 103, 104, 111, 112])

	for s: RefCounted in sims:
		s.set("edge_mode", BeltSim.EDGE_RUN_OFF)
		s.set("verify_hand", true)
		s.set("verify_lane", true)
		s.set("hand_dedup", true)
		# Yellow E belt 10 at (5,5) feeding belt 15 at (6,5) so bulk items stay on belts across ticks 1..30
		_setup_straight_e(s, 10, 5, 5, 8)
		_setup_straight_e(s, 15, 6, 5, 8)
		# Red E belt 11 at (5,8) feeding belt 16 at (6,8)
		_setup_straight_e(s, 11, 5, 8, 16)
		_setup_straight_e(s, 16, 6, 8, 16)
		# Underground entrance E belt 12 at (5,11): lines 1-2 UG_VISIBLE len 128 -> lines 3-4 UG_HIDDEN len 768 -> exit belt 14
		s.set_lane(12 * 8 + 1, BeltSim.UG_VISIBLE, 128, 8, Vector2i(1408, 2880), Vector2i(1344, 2880), Vector2i(1280, 2880), 0, 12 * 8 + 3)
		s.set_lane(12 * 8 + 2, BeltSim.UG_VISIBLE, 128, 8, Vector2i(1408, 3008), Vector2i(1344, 3008), Vector2i(1280, 3008), 0, 12 * 8 + 4)
		s.set_lane(12 * 8 + 3, BeltSim.UG_HIDDEN, 768, 8, Vector2i(2176, 2880), Vector2i(1792, 2880), Vector2i(1408, 2880), 0, 14 * 8 + 1)
		s.set_lane(12 * 8 + 4, BeltSim.UG_HIDDEN, 768, 8, Vector2i(2176, 3008), Vector2i(1792, 3008), Vector2i(1408, 3008), 0, 14 * 8 + 2)
		s.set_lane(14 * 8 + 1, BeltSim.UG_VISIBLE, 128, 8, Vector2i(2304, 2880), Vector2i(2240, 2880), Vector2i(2176, 2880), 0, 0)
		s.set_lane(14 * 8 + 2, BeltSim.UG_VISIBLE, 128, 8, Vector2i(2304, 3008), Vector2i(2240, 3008), Vector2i(2176, 3008), 0, 0)
		# Stack inserter 113 at yellow belt 13
		_setup_straight_e(s, 13, 5, 14, 8)
		# Inserters: 100 (yellow bulk=4, drop at y+0.699), 101 (red bulk=3), 102 (ug_in), 103 (stack bs=4), 104 (rule 2..6 test)
		s.set_inserter(100, 1408, 1152, 1408, 1459, 1)
		s.set_inserter(101, 1408, 1920, 1408, 2227, 1)
		s.set_inserter(102, 1408, 2688, 1408, 2995, 1)
		s.set_inserter(103, 1408, 3456, 1408, 3763, 1) # later set_inserter updates bs=4
		s.set_inserter(103, 1408, 3456, 1408, 3763, 4)
		s.set_inserter(104, 1408, 1152, 1408, 1459, 1)
		s.step_to(0)
	_check_parity(gd, nat, keys, "init")

	# Rule 1a: bulk hand count=4 on yellow belt (spot 120) -> drops at +0 (10), +1 (11), +8 (18), +16 (26)
	# Also Rule 1b: bulk hand count=4 on red belt (spot 120) -> drops at +0 (10), +1 (11), +4 (14), +8 (18)
	# Also Rule 1c: stack inserter count=4, bs=4 drops 1 item with stack=4 at tick 10
	# Also Rule 1d: UG_IN projection skips UG_HIDDEN and drops on UG_VISIBLE line 2 pos 0 at tick 10, flows onto line 4 pos 760 at tick 11
	for s: RefCounted in sims:
		s.hsw_swing(5, 100, 141, 4, 0, 5, 10, 2, 120, 2)
		s.hsw_swing(5, 101, 141, 4, 0, 5, 11, 2, 120, 2)
		s.hsw_swing(5, 102, 141, 1, 0, 5, 12, 0, -1, 2)
		s.hsw_swing(5, 103, 141, 4, 0, 5, 13, 2, 120, 2)
	var y_put_ticks: Array = []
	var r_put_ticks: Array = []
	for t: int in range(1, 30):
		for s: RefCounted in sims:
			s.step_to(t)
		var cg: Dictionary = gd.take_changes()
		if nat != null:
			var cn: Dictionary = nat.take_changes()
			for ck: String in CHANGE_KEYS:
				check(cg[ck] == cn[ck], "r1_t%d parity %s" % [t, ck])
		var hi: PackedInt64Array = cg["hand_ins"]
		var ht: PackedInt64Array = cg["hand_tick"]
		var hw: PackedInt32Array = cg["hand_why"]
		for idx: int in range(hw.size()):
			if hw[idx] == BeltSim.HAND_PUT:
				if hi[idx] == 100:
					y_put_ticks.append(int(ht[idx]))
				elif hi[idx] == 101:
					r_put_ticks.append(int(ht[idx]))
		if t == 10:
			var l12_2: PackedInt64Array = gd.lane_items(12 * 8 + 2)
			var l13_2: PackedInt64Array = gd.lane_items(13 * 8 + 2)
			check(int(l12_2[0]) == 1 and int(l12_2[3]) == 0, "Rule 1 ug_in drops on UG_VISIBLE line 2 pos 0: %s" % str(l12_2))
			check(int(l13_2[0]) == 1 and int(l13_2[2]) == 4, "Rule 1 stack-inserter puts stack=4 in 1 tick: %s" % str(l13_2))
		if t == 11:
			var l12_4: PackedInt64Array = gd.lane_items(12 * 8 + 4)
			check(int(l12_4[0]) == 1 and int(l12_4[3]) == 760, "Rule 1 ug_in flows onto UG_HIDDEN line 4 pos 760: %s" % str(l12_4))

	check(y_put_ticks == [10, 11, 18, 26], "Rule 1 yellow bulk=4 exact +0,+1,+8,+16 ticks (%s)" % str(y_put_ticks))
	check(r_put_ticks == [10, 11, 14, 18], "Rule 1 red bulk=4 exact +0,+1,+4,+8 ticks (%s)" % str(r_put_ticks))

	# Rule 1d: Immediate late execution when sim.tick >= land_tick + read adoption (put_tick > read_t keeps vs read_t >= put_tick swaps)
	var k17 := 17 * 8 + 2
	for s: RefCounted in sims:
		_setup_straight_e(s, 17, 8, 5, 8)
		s.set_lane_group(17 * 8 + 1, 17 * 8 + 1, 0)
		s.set_lane_group(k17, k17, 0)
		s.set_inserter(104, 8 * 256 + 128, 4 * 256 + 128, 8 * 256 + 128, 5 * 256 + 179, 1)
		s.hsw_swing(27, 104, 141, 1, 0, 1, 17, 2, 160, 1)  # land_tick=28, current tick=29 -> late=1, pos=152
	_check_parity(gd, nat, PackedInt64Array([17 * 8 + 1, k17]), "r1_late_exec")
	var items_after_late: PackedInt64Array = gd.lane_items(k17)
	var late_uid := 0
	for k: int in range(int(items_after_late[0])):
		if int(items_after_late[1 + k * 3]) >= BeltSim.HSW_UID0:
			late_uid = int(items_after_late[1 + k * 3])
	check(late_uid >= BeltSim.HSW_UID0, "Rule 1 immediate late execution placed provisional UID (%s)" % str(items_after_late))

	# Older read (t = 27 < put_tick = 28) preserves provisional item at t=30!
	for s: RefCounted in sims:
		s.load_lane(k17, 27, PackedInt64Array())
		s.step_to(30)
	var k17_arr := PackedInt64Array([k17])
	_check_parity(gd, nat, PackedInt64Array([17 * 8 + 1, k17]), "r_read_keep_older")
	check(_lane_has_uid(gd, k17_arr, late_uid) and _lane_has_uid(nat, k17_arr, late_uid), "Older read (t < put_tick) preserved provisional item %d" % late_uid)

	# Newer read (t = 30 >= put_tick = 28) swaps provisional UID to game UID 777001!
	var items_t30: PackedInt64Array = gd.lane_items(k17)
	var new_items := PackedInt64Array()
	for k: int in range(int(items_t30[0])):
		var u := int(items_t30[1 + k * 3])
		var gu := 777001 if u == late_uid else u
		new_items.append_array(PackedInt64Array([gu, 141, int(items_t30[3 + k * 3]), int(items_t30[2 + k * 3])]))
	for s: RefCounted in sims:
		s.load_lane(k17, 30, new_items)
		s.step_to(31)
	_check_parity(gd, nat, PackedInt64Array([17 * 8 + 1, k17]), "r_read_swap_newer")
	check(not _lane_has_uid(gd, k17_arr, late_uid) and _lane_has_uid(gd, k17_arr, 777001) and _lane_has_uid(nat, k17_arr, 777001), "Newer read swapped HSW_UID0 -> 777001")
	check(int(gd.hsw_stats()["hsw_swaps"]) >= 1, "hsw_swaps incremented on read adoption")

	# Rule 2 (blocked retry) + Rule 3 (BLOCKED revokes) + Rule 4 (LANDED clears)
	for s: RefCounted in sims:
		s.put_item(11 * 8 + 1, 9001, 141, 1, 100)
		s.put_item(11 * 8 + 1, 9002, 141, 1, 164)  # blocks p=120..184 on line 1 of belt 11
		s.set_inserter(105, 1408, 1920, 1408, 2227, 1)
		s.hsw_swing(31, 105, 141, 1, 0, 2, 11, 1, 120, 1)  # land_tick=33, will retry and increment hsw_held
		s.step_to(35)
	_check_parity(gd, nat, keys, "r2_held")
	check(int(gd.hsw_stats()["hsw_held"]) >= 1, "Rule 2 increments hsw_held when spot blocked")
	for s: RefCounted in sims:
		s.hsw_blocked(36, 105)
		s.step_to(37)
	_check_parity(gd, nat, keys, "r3_blocked")
	check(int(gd.hsw_stats()["hsw_blocked"]) == 1, "Rule 3 increments hsw_blocked and voids swing")
	for s: RefCounted in sims:
		s.hsw_swing(38, 105, 141, 1, 0, 5, 11, 2, 200, 1)  # pending until 43
		s.hsw_landed(40, 105, 141, 1, 11)  # early landed clears swing before tick 43!
		s.step_to(45)
	_check_parity(gd, nat, keys, "r4_landed")
	check(int(gd.hsw_stats()["hsw_landed"]) == 1, "Rule 4 clears pending swing cleanly")

	# Rule 2b: HAND_HOLD_MAX=600 & skip_to() expiry
	for s: RefCounted in sims:
		s.hsw_swing(45, 105, 141, 1, 0, 2, 11, 1, 120, 1)
		s.skip_to(700)
	_check_parity(gd, nat, keys, "r2_skip_expire")

	# Rule 5 (TAKE: line > 0 uses take_uid_at; line == 0 uses spatial take_at + unc > 4 expansion)
	var b20_keys := PackedInt64Array([20 * 8 + 1, 20 * 8 + 2])
	for s: RefCounted in sims:
		s.set_lane(20 * 8 + 1, BeltSim.STRAIGHT, 256, 8, Vector2i(256, 64), Vector2i(128, 64), Vector2i(0, 64), 0, 0)
		s.set_lane(20 * 8 + 2, BeltSim.STRAIGHT, 256, 8, Vector2i(256, 192), Vector2i(128, 192), Vector2i(0, 192), 0, 0)
		s.put_item(20 * 8 + 1, 9101, 141, 1, 120)
		s.put_item(20 * 8 + 2, 9102, 141, 1, 120)
		s.put_item(20 * 8 + 2, 9103, 141, 1, 220)
		s.set_inserter(106, 128, 64, 128, 384, 1)
		s.hsw_take(701, 106, 141, 1, 20, 9101, 0, 6)  # line > 0 -> take_uid_at(9101)
		s.step_to(701)
		check(not _lane_has_uid(s, b20_keys, 9101), "Rule 5 line > 0 uses take_uid_at to remove 9101")
		# Spatial take with unc = 10 (> 4) on 9102
		s.hsw_take(702, 106, 141, 1, 20, 0, -1, 10)
		# Also rapid hsw_take poll on next tick (detail_interval = 1) must NOT false-dedup 9103!
		s.hsw_take(703, 106, 141, 1, 20, 0, -1, 1)
		s.step_to(704)
		check(not _lane_has_uid(s, b20_keys, 9102) and not _lane_has_uid(s, b20_keys, 9103), "Rule 5/6 rapid hsw_take at detail_interval=1 not false-deduped")
	_check_parity(gd, nat, PackedInt64Array([20 * 8 + 1, 20 * 8 + 2]), "r5_take_and_rapid_hsw")

	# Rule 6: ie <-> hsw boundary + hsw_note_ie cancels unlanded, adopts EV_PLACED within +-2 without doubling, releases on EV_GONE
	for s: RefCounted in sims:
		s.put_item(20 * 8 + 1, 9201, 141, 1, 120)
		s.put_item(20 * 8 + 1, 9202, 141, 1, 184)
		s.hsw_take(705, 106, 141, 1, 20, 0, -1, 6)
		s.step_to(705)
		s.take_at(706, 20, 141, 1, 128, 64, 106, 1)  # ie within +-1 tick of hsw_take -> deduped!
		s.step_to(706)
		check(not _lane_has_uid(s, b20_keys, 9201) and _lane_has_uid(s, b20_keys, 9202), "Rule 6 hsw -> ie hand_dedup suppresses duplicate take: 9201=%s 9202=%s li=%s" % [str(_lane_has_uid(s, b20_keys, 9201)), str(_lane_has_uid(s, b20_keys, 9202)), str(s.lane_items(20 * 8 + 1))])
		# Unlanded swing cancelled by hsw_note_ie
		s.hsw_swing(707, 106, 141, 1, 0, 5, 20, 1, 100, 1)
		s.hsw_note_ie(106, 708, false, 0, 0, 0)  # EV_STATUS takes over
		s.step_to(715)
		check(int(s.hsw_stats()["hsw_ie_dropped"]) >= 1, "Rule 6 hsw_note_ie cancelled unlanded swing")
		# EV_GONE releases 106 -> new swing works, then EV_PLACED adopts within +-2 without doubling
		s.hsw_note_ie(106, 716, true, 0, 0, 0)
		s.hsw_swing(717, 106, 141, 1, 0, 3, 20, 1, 120, 1)  # lands at 720
		s.step_to(720)
		s.hsw_note_ie(106, 721, false, 20 * 8 + 1, 888001, 141)
		s.put_at(721, 20 * 8 + 1, 888001, 141, 1, 112, 106)
		s.step_to(722)
		var li20: PackedInt64Array = s.lane_items(20 * 8 + 1)
		var count_888 := 0
		var count_hsw := 0
		for j: int in range(int(li20[0])):
			var u := int(li20[1 + j * 3])
			if u == 888001:
				count_888 += 1
			if u >= BeltSim.HSW_UID0:
				count_hsw += 1
		check(count_888 == 1 and count_hsw == 0, "Rule 6 EV_PLACED adopted without doubling: %s" % str(li20))
	_check_parity(gd, nat, PackedInt64Array([20 * 8 + 1, 20 * 8 + 2]), "r6_ie_takeover")

	# Reviewer fix 1: _take_one (hsw_take) erases provisional UID from _hsw_prov
	var prov_take_uid := 0
	for s: RefCounted in sims:
		s.set_lane(21 * 8 + 1, BeltSim.STRAIGHT, 256, 8, Vector2i(11 * 256, 5 * 256 + 64), Vector2i(10 * 256 + 128, 5 * 256 + 64), Vector2i(10 * 256, 5 * 256 + 64), 0, 0)
		s.set_lane(21 * 8 + 2, BeltSim.STRAIGHT, 256, 8, Vector2i(11 * 256, 5 * 256 + 192), Vector2i(10 * 256 + 128, 5 * 256 + 192), Vector2i(10 * 256, 5 * 256 + 192), 0, 0)
		s.set_inserter(107, 10 * 256 + 128, 5 * 256 - 128, 10 * 256 + 128, 5 * 256 + 64, 1)
		s.hsw_swing(730, 107, 141, 1, 0, 2, 21, 1, 200, 1)  # lands at 732
		s.step_to(732)
	var li_732: PackedInt64Array = gd.lane_items(21 * 8 + 1)
	if int(li_732[0]) == 1:
		prov_take_uid = int(li_732[1])
	for s: RefCounted in sims:
		s.hsw_take(733, 107, 141, 1, 21, 0, -1, 6)  # _take_one removes the provisional item
		s.step_to(733)
		s.hsw_blocked(734, 107)
		s.step_to(734)
	_check_parity(gd, nat, PackedInt64Array([21 * 8 + 1, 21 * 8 + 2]), "r_prov_take_erased")
	check(prov_take_uid >= BeltSim.HSW_UID0
		and int((gd.lane_items(21 * 8 + 1) as PackedInt64Array)[0]) == 0,
		"Fix 1 _take_one erases provisional UID %d from lane" % prov_take_uid)

	# Reviewer fix 2: M.idle reforecast at at_tick >= prev.land_tick & prev.rem > 0 multi-item hold revokes phantom item
	# Case A: at_tick > prev.land_tick within return-travel allowance (805 + max(1, (5+1)/2) = 808; 806-1=805 < 808)
	for s: RefCounted in sims:
		s.set_inserter(108, 10 * 256 + 128, 5 * 256 + 320, 10 * 256 + 128, 5 * 256 + 192, 1)
		s.hsw_swing(800, 108, 141, 1, 0, 5, 21, 1, 200, 0)
		s.step_to(805)
	var uid_case_a := int((gd.lane_items(21 * 8 + 1) as PackedInt64Array)[1])
	for s: RefCounted in sims:
		s.hsw_swing(806, 108, 141, 1, 0, 5, 21, 1, 200, 1)  # revokes uid_case_a, replaces at 811
		s.step_to(812)
	_check_parity(gd, nat, PackedInt64Array([21 * 8 + 1, 21 * 8 + 2]), "r_reforecast_case_a")
	var k21_1 := PackedInt64Array([21 * 8 + 1])
	check(not _lane_has_uid(gd, k21_1, uid_case_a)
		and (nat == null or not _lane_has_uid(nat, k21_1, uid_case_a))
		and int((gd.lane_items(21 * 8 + 1) as PackedInt64Array)[0]) == 1,
		"Fix 2 Case A M.idle reforecast at at_tick > prev.land_tick revokes uid=%d on both twins" % uid_case_a)

	# Case B: at_tick == prev.land_tick
	for s: RefCounted in sims:
		s.hsw_swing(820, 108, 141, 1, 0, 4, 21, 2, 200, 0)
		s.step_to(824)
	var uid_case_b := int((gd.lane_items(21 * 8 + 2) as PackedInt64Array)[1])
	for s: RefCounted in sims:
		s.hsw_swing(824, 108, 141, 1, 0, 4, 21, 2, 200, 0)  # revokes uid_case_b at == prev.land_tick, puts new at 828
		s.step_to(829)
	_check_parity(gd, nat, PackedInt64Array([21 * 8 + 1, 21 * 8 + 2]), "r_reforecast_case_b")
	var k21_2 := PackedInt64Array([21 * 8 + 2])
	check(not _lane_has_uid(gd, k21_2, uid_case_b)
		and (nat == null or not _lane_has_uid(nat, k21_2, uid_case_b))
		and int((gd.lane_items(21 * 8 + 2) as PackedInt64Array)[0]) == 1,
		"Fix 2 Case B at_tick == prev.land_tick revokes uid=%d on both twins" % uid_case_b)

	# Case C: prev.rem > 0 multi-item hold reforecast past return-travel (848 >= 834 + max(1, (2+0)/2) = 835)
	for s: RefCounted in sims:
		s.step_to(831)  # let Case A's 811 item (pos 200 -> 25 ticks) run off cleanly before 832
		s.hsw_swing(832, 108, 141, 3, 0, 2, 21, 1, 240, 0)  # lands 1 at 834, 1 at 842, still keeps rem=1 held!
		s.step_to(842)
	var li_c: PackedInt64Array = gd.lane_items(21 * 8 + 1)
	var uid_case_c1 := int(li_c[1])
	var uid_case_c2 := int(li_c[4]) if int(li_c[0]) >= 2 else 0
	for s: RefCounted in sims:
		s.hsw_swing(848, 108, 141, 1, 0, 2, 21, 1, 240, 0)  # prev.rem == 1 > 0 forces revoke!
		s.step_to(851)
	_check_parity(gd, nat, PackedInt64Array([21 * 8 + 1, 21 * 8 + 2]), "r_rem_gt_0_revoke")
	check(not _lane_has_uid(gd, k21_1, uid_case_c1) and not _lane_has_uid(gd, k21_1, uid_case_c2)
		and (nat == null or (not _lane_has_uid(nat, k21_1, uid_case_c1) and not _lane_has_uid(nat, k21_1, uid_case_c2)))
		and int((gd.lane_items(21 * 8 + 1) as PackedInt64Array)[0]) == 1,
		"Fix 2 Case C prev.rem > 0 revokes partial hold items %d,%d on both twins" % [uid_case_c1, uid_case_c2])

	# Reviewer fix 3: hsw_note_ie backlog race (at_tick < sw.start_tick must NOT drop newer swing)
	for s: RefCounted in sims:
		s.step_to(859)
	var ie_drop_before := int(gd.hsw_stats()["hsw_ie_dropped"])
	var l2_before := int((gd.lane_items(21 * 8 + 2) as PackedInt64Array)[0])
	for s: RefCounted in sims:
		s.set_inserter(109, 10 * 256 + 128, 5 * 256 + 320, 10 * 256 + 128, 5 * 256 + 192, 1)
		s.hsw_swing(860, 109, 141, 1, 0, 5, 21, 2, 200, 0)  # start_tick=860, lands at 865
		s.hsw_note_ie(109, 859, false, 0, 0, 0)  # stale pre-swing ie must not drop swing 860
		s.step_to(866)
	_check_parity(gd, nat, PackedInt64Array([21 * 8 + 1, 21 * 8 + 2]), "r_note_ie_backlog")
	check(int(gd.hsw_stats()["hsw_ie_dropped"]) == ie_drop_before
		and int((gd.lane_items(21 * 8 + 2) as PackedInt64Array)[0]) == l2_before + 1,
		"Fix 3 stale hsw_note_ie does not drop newer swing (ie_dropped=%d l2=%d->%d)" % [int(gd.hsw_stats()["hsw_ie_dropped"]), l2_before, int((gd.lane_items(21 * 8 + 2) as PackedInt64Array)[0])])

	# Reviewer fix 4: set_verify_hand(false) clears _hsw_ins on both twins
	for s: RefCounted in sims:
		s.step_to(881)
		s.set_inserter(110, 10 * 256 + 128, 5 * 256 + 64, 10 * 256 + 128, 5 * 256 + 320, 1)
		s.verify_hand = false
		s.verify_hand = true
		s.put_item(21 * 8 + 1, 9302, 141, 1, 128)
		s.hsw_take(882, 110, 141, 1, 21, 0, -1, 6)  # no _hsw_ins entry -> must not take 9302
		s.step_to(882)
	_check_parity(gd, nat, PackedInt64Array([21 * 8 + 1, 21 * 8 + 2]), "r_ins_cleared_off")
	check(_lane_has_uid(gd, PackedInt64Array([21 * 8 + 1]), 9302) and _lane_has_uid(nat, PackedInt64Array([21 * 8 + 1]), 9302),
		"Fix 4 set_verify_hand(false) clears _hsw_ins")


func _setup_fixture_belts(s: RefCounted, inserters: Dictionary) -> PackedInt64Array:
	var belt_keys: Array = []
	for u_str: String in inserters.keys():
		var info: Dictionary = inserters[u_str]
		var unit := int(u_str)
		var row := str(info["row"])
		var ins_name := str(info["name"])
		var pk: Array = info["pickup"]
		var dr: Array = info["drop"]
		var px := roundi(float(pk[0]) * 256.0)
		var py := roundi(float(pk[1]) * 256.0)
		var dx := roundi(float(dr[0]) * 256.0)
		var dy := roundi(float(dr[1]) * 256.0)
		var bs := 4 if ins_name == "stack-inserter" else 1
		s.set_inserter(unit, px, py, dx, dy, bs)

		var db := int(info["drop_belt"])
		if db > 0:
			var step := 16 if row == "p_fastbelt" else 8
			var tx := floori(float(dr[0]))
			var ty := floori(float(dr[1]))
			var bx := tx * 256
			var by := ty * 256
			if row in ["p_w", "p_dense_w"]:
				s.set_lane(db * 8 + 1, BeltSim.STRAIGHT, 256, step,
					Vector2i(bx, by + 192), Vector2i(bx + 128, by + 192), Vector2i(bx + 256, by + 192), 0, 0)
				s.set_lane(db * 8 + 2, BeltSim.STRAIGHT, 256, step,
					Vector2i(bx, by + 64), Vector2i(bx + 128, by + 64), Vector2i(bx + 256, by + 64), 0, 0)
			elif row in ["p_s", "p_dir_e", "p_dir_w"]:
				s.set_lane(db * 8 + 1, BeltSim.STRAIGHT, 256, step,
					Vector2i(bx + 192, by + 256), Vector2i(bx + 192, by + 128), Vector2i(bx + 192, by), 0, 0)
				s.set_lane(db * 8 + 2, BeltSim.STRAIGHT, 256, step,
					Vector2i(bx + 64, by + 256), Vector2i(bx + 64, by + 128), Vector2i(bx + 64, by), 0, 0)
			elif row == "p_curve":
				s.set_lane(db * 8 + 1, BeltSim.CURVE, 94, step,
					Vector2i(bx + 64, by + 256), Vector2i(bx + 44, by + 212), Vector2i(bx, by + 192), 0, 0)
				s.set_lane(db * 8 + 2, BeltSim.CURVE, 217, step,
					Vector2i(bx + 192, by + 256), Vector2i(bx + 140, by + 120), Vector2i(bx, by + 64), 0, 0)
			elif row == "p_ugin":
				s.set_lane(db * 8 + 1, BeltSim.UG_VISIBLE, 128, step,
					Vector2i(bx + 128, by + 64), Vector2i(bx + 64, by + 64), Vector2i(bx, by + 64), 0, db * 8 + 3)
				s.set_lane(db * 8 + 2, BeltSim.UG_VISIBLE, 128, step,
					Vector2i(bx + 128, by + 192), Vector2i(bx + 64, by + 192), Vector2i(bx, by + 192), 0, db * 8 + 4)
				s.set_lane(db * 8 + 3, BeltSim.UG_HIDDEN, 768, step,
					Vector2i(bx + 896, by + 64), Vector2i(bx + 512, by + 64), Vector2i(bx + 128, by + 64), 0, db * 8 + 5)
				s.set_lane(db * 8 + 4, BeltSim.UG_HIDDEN, 768, step,
					Vector2i(bx + 896, by + 192), Vector2i(bx + 512, by + 192), Vector2i(bx + 128, by + 192), 0, db * 8 + 6)
				s.set_lane(db * 8 + 5, BeltSim.UG_VISIBLE, 128, step,
					Vector2i(bx + 1024, by + 64), Vector2i(bx + 960, by + 64), Vector2i(bx + 896, by + 64), 0, 0)
				s.set_lane(db * 8 + 6, BeltSim.UG_VISIBLE, 128, step,
					Vector2i(bx + 1024, by + 192), Vector2i(bx + 960, by + 192), Vector2i(bx + 896, by + 192), 0, 0)
				belt_keys.append(db * 8 + 3)
				belt_keys.append(db * 8 + 4)
				belt_keys.append(db * 8 + 5)
				belt_keys.append(db * 8 + 6)
			elif row == "p_ugout":
				s.set_lane(db * 8 + 1, BeltSim.UG_VISIBLE, 128, step,
					Vector2i(bx + 256, by + 64), Vector2i(bx + 192, by + 64), Vector2i(bx + 128, by + 64), 0, 0)
				s.set_lane(db * 8 + 2, BeltSim.UG_VISIBLE, 128, step,
					Vector2i(bx + 256, by + 192), Vector2i(bx + 192, by + 192), Vector2i(bx + 128, by + 192), 0, 0)
			elif row == "p_split":
				s.set_lane(db * 8 + 1, BeltSim.SPLIT_IN, 128, step,
					Vector2i(bx + 128, by + 64), Vector2i(bx + 64, by + 64), Vector2i(bx, by + 64), 0, 0)
				s.set_lane(db * 8 + 2, BeltSim.SPLIT_IN, 128, step,
					Vector2i(bx + 128, by + 192), Vector2i(bx + 64, by + 192), Vector2i(bx, by + 192), 0, 0)
				s.set_lane(db * 8 + 5, BeltSim.SPLIT_OUT, 128, step,
					Vector2i(bx + 256, by + 64), Vector2i(bx + 192, by + 64), Vector2i(bx + 128, by + 64), 0, 0)
				s.set_lane(db * 8 + 6, BeltSim.SPLIT_OUT, 128, step,
					Vector2i(bx + 256, by + 192), Vector2i(bx + 192, by + 192), Vector2i(bx + 128, by + 192), 0, 0)
				belt_keys.append(db * 8 + 5)
				belt_keys.append(db * 8 + 6)
			else:
				_setup_straight_e(s, db, tx, ty, step)
			belt_keys.append(db * 8 + 1)
			belt_keys.append(db * 8 + 2)

		var pb := int(info["pickup_belt"])
		if pb > 0:
			var pstep := 16 if row == "t_fastbelt" else 8
			var ptx := floori(float(pk[0]))
			var pty := floori(float(pk[1]))
			_setup_straight_e(s, pb, ptx, pty, pstep)
			belt_keys.append(pb * 8 + 1)
			belt_keys.append(pb * 8 + 2)
	return PackedInt64Array(belt_keys)


func _test_hand_stream_replay() -> void:
	var path := ProjectSettings.globalize_path("res://").path_join("../tools/belt_live/fixtures/hand_stream.json")
	var f := FileAccess.open(path, FileAccess.READ)
	check(f != null, "open hand_stream.json: %s" % path)
	if f == null:
		return
	var text := f.get_as_text()
	f.close()
	if text.begins_with("\ufeff"):
		text = text.substr(1)
	var parsed: Variant = JSON.parse_string(text)
	check(parsed is Dictionary, "parsed hand_stream.json")
	if not (parsed is Dictionary):
		return
	var fx: Dictionary = parsed
	var inserters: Dictionary = fx["inserters"]
	var records: Array = fx["records"]
	var exp_puts: Array = fx["puts"]
	var exp_takes: Array = fx["takes"]
	check(records.size() == 1100, "hand_stream.json has 1,100 records (%d)" % records.size())

	var sims := _new_sims()
	var gd: RefCounted = sims[0]
	var nat: RefCounted = sims[1] if sims.size() > 1 else null
	var keys := PackedInt64Array()
	for s: RefCounted in sims:
		s.set("edge_mode", BeltSim.EDGE_RUN_OFF)
		s.set("verify_hand", true)
		s.set("hand_dedup", true)
		keys = _setup_fixture_belts(s, inserters)
		s.step_to(60)

	# Group records by sent_tick
	var by_sent := {}
	var max_t := 0
	for rec_v in records:
		var rec: Array = rec_v
		var st_t := int(rec[0])
		if st_t > max_t:
			max_t = st_t
		if not by_sent.has(st_t):
			by_sent[st_t] = []
		(by_sent[st_t] as Array).append(rec)
	var max_sent_tick := max_t
	max_t = maxi(max_t, 1030)

	# Track pickup belts for regular iron-plate feeding so TAKES find real items across ticks 60..max_t
	var pb_units: Array = []
	for u_str: String in inserters.keys():
		var pb := int((inserters[u_str] as Dictionary)["pickup_belt"])
		if pb > 0:
			pb_units.append(pb)

	var feed_uid := 500000
	var gd_puts: Array = []  # [ins, tick, line, pos]
	var gd_takes: Dictionary = {}  # ins -> count
	for t: int in range(61, max_t + 1):
		if t % 8 == 0:
			for pb: int in pb_units:
				feed_uid += 1
				for s: RefCounted in sims:
					s.put_item(pb * 8 + 1, feed_uid, 141, 1, 128)
					s.put_item(pb * 8 + 2, feed_uid + 100000, 141, 1, 128)
		if by_sent.has(t):
			var list: Array = by_sent[t]
			for rec: Array in list:
				var kind := int(rec[1])
				var unit := int(rec[2])
				var rtick := int(rec[3])
				var item := int(rec[4])
				var cnt := int(rec[5])
				var qual := int(rec[6])
				var ticks := int(rec[7])
				var belt := int(rec[8])
				var line := int(rec[9])
				var place := int(rec[10])
				var since := int(rec[11])
				for s: RefCounted in sims:
					if kind == 1:
						s.hsw_swing(rtick, unit, item, cnt, qual, ticks, belt, line, place, since)
					elif kind == 2:
						s.hsw_take(rtick, unit, item, cnt, belt, line, place, ticks)
					elif kind == 3:
						s.hsw_blocked(rtick, unit)
					elif kind == 4:
						s.hsw_landed(rtick, unit, item, cnt, belt)
					elif kind == 5:
						s.hsw_gone(rtick, unit)
		for s: RefCounted in sims:
			s.step_to(t)
		var cg: Dictionary = gd.take_changes()
		if nat != null:
			var cn: Dictionary = nat.take_changes()
			for k: String in CHANGE_KEYS:
				if cg[k] != cn[k]:
					check(false, "hand_stream tick %d parity mismatch in %s" % [t, k])
					return
		var hu: PackedInt64Array = cg["hand_tick"]
		var hi: PackedInt64Array = cg["hand_ins"]
		var hk: PackedInt64Array = cg["hand_key"]
		var hp: PackedInt32Array = cg["hand_pos"]
		var hw: PackedInt32Array = cg["hand_why"]
		for idx: int in range(hw.size()):
			if hw[idx] == BeltSim.HAND_PUT:
				gd_puts.append([int(hi[idx]), int(hu[idx]), int(hk[idx]) % 8, int(hp[idx]), t])
			elif hw[idx] == BeltSim.HAND_TAKEN:
				var iu := int(hi[idx])
				gd_takes[iu] = int(gd_takes.get(iu, 0)) + 1

	var hs_gd: Dictionary = gd.hsw_stats()
	if nat != null:
		check(hs_gd == nat.hsw_stats(), "hand_stream final hsw_stats 100%% parity: %s" % str(hs_gd))
		var ng: PackedInt64Array = gd.get("n_hand")
		var nn: PackedInt64Array = nat.get("n_hand")
		check(ng == nn, "hand_stream final n_hand 100%% parity: %s" % str(ng))
		check(_lane_snapshot(gd, keys) == _lane_snapshot(nat, keys), "hand_stream final lane_items 100%% parity")

	check(int(hs_gd["hsw_swings"]) == 770 and int(hs_gd["hsw_blocked"]) == 12 and int(hs_gd["hsw_landed"]) == 9,
		"hand_stream record totals (770 swings, 12 blocked, 9 landed): %s" % [str(hs_gd)])

	# Verify simulated free-lane puts covered by records (sent <= 967 and swung before check) against fx["puts"]
	# allowing for late execution offset (late * step when sent > land) and ug_in drop line 2->4 transition.
	var busy_rows := {"p_sparse": true, "p_dense": true, "p_dense_basic": true, "p_dense_w": true}
	var sim_puts_by_unit := {}
	for gp: Array in gd_puts:
		var u := int(gp[0])
		if not sim_puts_by_unit.has(u):
			sim_puts_by_unit[u] = []
		(sim_puts_by_unit[u] as Array).append(gp)
	var swings_by_unit := {}
	for rec_v in records:
		var rec: Array = rec_v
		if int(rec[1]) == 1:
			var su := int(rec[2])
			if not swings_by_unit.has(su):
				swings_by_unit[su] = []
			(swings_by_unit[su] as Array).append(int(rec[3]) + int(rec[7]))

	var free_exp := 0
	var free_hit := 0
	var miss_rows := {}
	for ep_v in exp_puts:
		var ep: Array = ep_v
		var u := int(ep[0])
		var row := str((inserters[str(u)] as Dictionary)["row"])
		if busy_rows.has(row):
			continue
		var et := int(ep[1])
		if et > max_sent_tick:
			continue
		var had_sw := false
		for lt: int in swings_by_unit.get(u, []):
			if absi(lt - et) <= 1:
				had_sw = true
				break
		if not had_sw:
			continue
		free_exp += 1
		var el := int(ep[2])
		var epos := int(ep[3])
		var step := 16 if row == "p_fastbelt" else 8
		var matched := false
		for gp: Array in sim_puts_by_unit.get(u, []):
			if absi(int(gp[1]) - et) > 1:
				continue
			var late := maxi(0, int(gp[4]) - int(gp[1]))
			var ok_ugin := (row == "p_ugin" and el == 4 and int(gp[2]) == 2 and int(gp[3]) == 0)
			if ok_ugin or (int(gp[2]) == el and absi(int(gp[3]) - maxi(0, epos - late * step)) <= 16):
				matched = true
				break
		if matched:
			free_hit += 1
		else:
			miss_rows[row] = int(miss_rows.get(row, 0)) + 1
	check(free_hit == free_exp, "hand_stream all %d covered free puts matched fx['puts']: %d / %d (misses=%s)" % [free_exp, free_hit, free_exp, str(miss_rows)])

	var take_ins_seen := 0
	var exp_take_ins := {}
	for et_v in exp_takes:
		exp_take_ins[int((et_v as Array)[0])] = int(exp_take_ins.get(int((et_v as Array)[0]), 0)) + 1
	for u: int in exp_take_ins.keys():
		if int(gd_takes.get(u, 0)) > 0:
			take_ins_seen += 1
	check(take_ins_seen == exp_take_ins.size(),
		"hand_stream all %d take inserters executed HAND_TAKEN (%d)" % [exp_take_ins.size(), take_ins_seen])
	print("HAND_STREAM_STATS swings=%d puts=%d free_hit=%d/%d takes_units=%d/%d stats=%s" % [
		int(hs_gd["hsw_swings"]), gd_puts.size(), free_hit, free_exp, take_ins_seen, exp_take_ins.size(), hs_gd])


## (g2-fix) A take whose tick uncertainty is over 4 (the bridge's hand check ran late) widens its window and reach
## only with --belt-verify-hand; off, it is origin/main's: reach TAKE_REACH_SYNC + 4 * 128 (2.75 tiles) at most.
## An item 3.1 tiles from the hand: left on the belt with the switch off, taken with it on; both twins alike.
func _test_unc_widen_guard() -> void:
	for vh: bool in [false, true]:
		var sims := _new_sims()
		var taken: Array = []
		for s: RefCounted in sims:
			s.set("verify_hand", vh)
			s.set_lane(30 * 8 + 1, BeltSim.STRAIGHT, 1024, 8, Vector2i(1024, 64), Vector2i(512, 64), Vector2i(0, 64), 0, 0)
			s.set_lane(30 * 8 + 2, BeltSim.STRAIGHT, 1024, 8, Vector2i(1024, 192), Vector2i(512, 192), Vector2i(0, 192), 0, 0)
			s.step_to(10)
			s.put_item(30 * 8 + 1, 93001, 141, 1, 800)
			s.take_at(11, 30, 141, 1, 1024, 64, 301, 8)
			s.step_to(12)
			taken.append(not _lane_has_uid(s, PackedInt64Array([30 * 8 + 1, 30 * 8 + 2]), 93001))
		var tag := "verify_hand %s" % ("on" if vh else "off")
		check(bool(taken[0]) == vh, "unc 8 take, %s: item 3.1 tiles away %s (GDScript)" % [tag, "taken" if vh else "left"])
		check(sims.size() > 1, "unc 8 take: the C++ twin is loaded")
		if sims.size() > 1:
			check(taken[1] == taken[0], "unc 8 take, %s: C++ twin the same (%s vs %s)" % [tag, taken[1], taken[0]])
			_check_parity(sims[0], sims[1], PackedInt64Array([30 * 8 + 1, 30 * 8 + 2]), "unc_widen_%s" % tag)


func _initialize() -> void:
	_test_wiring_and_off()
	_test_all_7_rules_parity()
	_test_unc_widen_guard()
	_test_hand_stream_replay()
	print("belt_hsw_test: %d checks, %d fail(s)" % [checks, fails])
	quit(1 if fails > 0 else 0)
