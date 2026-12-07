extends SceneTree
## Headless tests for G4d Client Half (--belt-verify-split-quiet):
##   1. Switch registry, read_flags, split_hints=off guard, LIVE_VERIFY/LIVE_SIM/BS_VERIFY, hello.sq & live toggle
##   2. 2-hint settling + 20-item unread stepping (plain / filter / in-prio), out_prio never settles, Hint #2 stall fix & Hint #1 fallback
##   3. Verification window ok vs mismatch bre (incl. synthetic >= PRED_UID0, late hints, sl/pc, Job.run with lat_no_bre=true)
##   4. Packed-window _sxp guard in add_split_packed
##   5. Cleanup on splitter reconfigure / drop / toggle split_quiet=off
##   6. BeltVerifyStats split.* group ordering & zero double-counting in CORRECTIONS
##
## Run headless:
##   godot --headless --audio-driver Dummy --path client --log-file <abs>/godot.log -s res://tests/belt_g4d_split_quiet_test.gd

const BeltSim := preload("res://scripts/world/belt_sim.gd")
const BeltItems := preload("res://scripts/world/belt_items.gd")
const BeltVerifyStats := preload("res://scripts/world/belt_verify_stats.gd")
const BridgeScript := preload("res://scripts/net/bridge.gd")
const Switches := preload("res://scripts/switches.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

const ITEM_A := 120
const ITEM_B := 121
const P0 := BeltSim.PRED_UID0

var fails := 0
var checks := 0


func _check(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		fails += 1
		printerr("FAIL: ", what)


func _new_sim(use_native: bool) -> RefCounted:
	var sim: RefCounted = ClassDB.instantiate("BeltSimNative") if use_native else BeltSim.new()
	sim.edge_mode = BeltSim.EDGE_STOP
	return sim


func _twin_list() -> Array:
	var out: Array = [false]
	if ClassDB.class_exists(&"BeltSimNative"):
		out.append(true)
	return out


func _lane_uids(sim: RefCounted, key: int) -> PackedInt64Array:
	var raw: PackedInt64Array = sim.lane_items(key)
	var out := PackedInt64Array()
	for j in range(1, raw.size(), 3):
		out.append(raw[j])
	return out


func _setup_splitter(sim: RefCounted, unit: int = 10, extra: int = 0) -> void:
	var base := unit * 8
	var out0_next := (unit + 100) * 8 + 1
	var out1_next := (unit + 101) * 8 + 1
	sim.set_lane(base + 1, BeltSim.SPLIT_IN, 128, 8, Vector2i(0, 0), Vector2i(-64, 0), Vector2i(-128, 0), extra, 0)
	sim.set_lane(base + 2, BeltSim.SPLIT_IN, 128, 8, Vector2i(0, 64), Vector2i(-64, 64), Vector2i(-128, 64), extra, 0)
	sim.set_lane(base + 3, BeltSim.SPLIT_IN, 128, 8, Vector2i(0, 256), Vector2i(-64, 256), Vector2i(-128, 256), extra, 0)
	sim.set_lane(base + 4, BeltSim.SPLIT_IN, 128, 8, Vector2i(0, 320), Vector2i(-64, 320), Vector2i(-128, 320), extra, 0)
	sim.set_lane(base + 5, BeltSim.SPLIT_OUT, 128, 8, Vector2i(128, 0), Vector2i(64, 0), Vector2i(0, 0), extra, out0_next)
	sim.set_lane(base + 6, BeltSim.SPLIT_OUT, 128, 8, Vector2i(128, 64), Vector2i(64, 64), Vector2i(0, 64), extra, 0)
	sim.set_lane(base + 7, BeltSim.SPLIT_OUT, 128, 8, Vector2i(128, 256), Vector2i(64, 256), Vector2i(0, 256), extra, out1_next)
	sim.set_lane(base + 8, BeltSim.SPLIT_OUT, 128, 8, Vector2i(128, 320), Vector2i(64, 320), Vector2i(0, 320), extra, 0)
	sim.set_lane(out0_next, BeltSim.STRAIGHT, 2048, 8, Vector2i(2176, 0), Vector2i(1152, 0), Vector2i(128, 0), 0, 0)
	sim.set_lane(out1_next, BeltSim.STRAIGHT, 2048, 8, Vector2i(2176, 256), Vector2i(1152, 256), Vector2i(128, 256), 0, 0)


func _drop_splitter(sim: RefCounted, unit: int = 10) -> void:
	var base := unit * 8
	for line in range(1, 9):
		sim.drop_lane(base + line)


func _test_suite1_switches_hello_and_deps() -> void:
	_check(Switches.is_known("--belt-verify-split-quiet"), "S1: Switches.REGISTRY knows --belt-verify-split-quiet")
	_check(not BeltItems.Job.split_quiet, "S1: Job.split_quiet defaults false")
	var gd := BeltSim.new()
	_check(gd.split_quiet == false, "S1: BeltSim.split_quiet defaults false")
	if ClassDB.class_exists(&"BeltSimNative"):
		var nat: RefCounted = ClassDB.instantiate("BeltSimNative")
		_check(nat.get("split_quiet") == false, "S1: BeltSimNative.split_quiet defaults false")

	var live_ids := {}
	for l: Array in BeltItems.LIVE_VERIFY:
		live_ids[str(l[0])] = true
	_check(live_ids.has("split_quiet"), "S1: LIVE_VERIFY has split_quiet")
	_check("split_quiet" in BeltItems.LIVE_SIM, "S1: LIVE_SIM has split_quiet")
	_check(not ("split_quiet" in BeltItems.NATIVE_ONLY), "S1: split_quiet NOT in NATIVE_ONLY")

	var dm_src := FileAccess.get_file_as_string("res://scripts/ui/factorio/debug_menu.gd")
	_check(dm_src.find("[\"split_quiet\", \"Quiet settled splitters\"") >= 0,
		"S1: DebugMenu.BS_VERIFY has split_quiet")

	var keep_hints := BeltItems.Job.split_hints
	var keep_quiet := BeltItems.Job.split_quiet
	var keep_gd := BeltItems.State.force_gd

	BeltItems.read_flags(PackedStringArray(["--belt-verify-split-quiet"]))
	_check(BeltItems.Job.split_quiet, "S1: bare --belt-verify-split-quiet enables split_quiet")
	BeltItems.read_flags(PackedStringArray(["--belt-verify-split-quiet=off"]))
	_check(not BeltItems.Job.split_quiet, "S1: --belt-verify-split-quiet=off disables split_quiet")
	BeltItems.read_flags(PackedStringArray(["--belt-verify-split-quiet=on"]))
	_check(BeltItems.Job.split_quiet, "S1: --belt-verify-split-quiet=on enables split_quiet")
	BeltItems.read_flags(PackedStringArray(["--belt-sim-split-hints=off", "--belt-verify-split-quiet=on"]))
	_check(not BeltItems.Job.split_hints and not BeltItems.Job.split_quiet,
		"S1: split_hints=off forces split_quiet=off")
	BeltItems.read_flags(PackedStringArray(["--belt-sim-split-hints=on", "--belt-verify-split-quiet=off"]))

	# Bridge hello.sq + State._init + _take_live (use real Bridge autoload on root)
	var br: Node = get_root().get_node_or_null("Bridge")
	_check(br != null, "S1: Bridge autoload present on root")
	var keep_br_sq := bool(br.get("belt_split_quiet"))
	var keep_br_wr := bool(br.get("world_ready"))
	var keep_br_cap: Variant = br.get("capture")
	br.set("capture", [])
	br.set("belt_split_quiet", false)
	br.call("_send_hello")
	var h0: Variant = JSON.parse_string(str((br.get("capture") as Array)[-1]))
	_check(h0 is Dictionary and not (h0 as Dictionary).has("sq"), "S1: hello omits sq when belt_split_quiet=false")

	br.set("belt_split_quiet", true)
	br.call("_send_hello")
	var h1: Variant = JSON.parse_string(str((br.get("capture") as Array)[-1]))
	_check(h1 is Dictionary and int((h1 as Dictionary).get("sq", 0)) == 1, "S1: hello sends sq=1 when belt_split_quiet=true")

	# _take_live updates Bridge + calls _send_hello immediately when world_ready is true
	var bi: Node = BeltItems.new()
	BeltItems.State.force_gd = true
	BeltItems.Job.split_hints = true
	BeltItems.Job.split_quiet = false
	br.set("belt_split_quiet", false)
	br.set("world_ready", true)
	var cap_before := (br.get("capture") as Array).size()
	bi.set("_state", BeltItems.State.new())
	var st_gd: Variant = bi.get("_state")
	_check(bool(st_gd.sim.get("split_quiet")) == false, "S1: State._init pushes split_quiet=false")
	BeltItems.set_live("split_quiet", true)
	bi.call("_take_live")
	_check(BeltItems.Job.split_quiet and bool(br.get("belt_split_quiet")) and bool(st_gd.sim.get("split_quiet")),
		"S1: _take_live enables Job=%s br=%s sim=%s" % [
			BeltItems.Job.split_quiet, br.get("belt_split_quiet"), st_gd.sim.get("split_quiet")])
	var cap_arr: Array = br.get("capture")
	var h2: Variant = JSON.parse_string(str(cap_arr[-1])) if cap_arr.size() > cap_before else {}
	_check(cap_arr.size() > cap_before and h2 is Dictionary and int((h2 as Dictionary).get("sq", 0)) == 1,
		"S1: _take_live resends hello with sq=1 while world_ready=true")

	# Guard inside _take_live too when split_hints=false
	BeltItems.Job.split_hints = false
	BeltItems.set_live("split_quiet", true)
	bi.call("_take_live")
	_check(not BeltItems.Job.split_quiet and not bool(br.get("belt_split_quiet")) and not bool(st_gd.sim.get("split_quiet")),
		"S1: _take_live forces split_quiet=off when split_hints=false")

	bi.free()
	br.set("belt_split_quiet", keep_br_sq)
	br.set("world_ready", keep_br_wr)
	br.set("capture", keep_br_cap)
	BeltItems.State.force_gd = keep_gd
	BeltItems.Job.split_hints = keep_hints
	BeltItems.Job.split_quiet = keep_quiet


func _test_suite2_settling_and_unread_stepping() -> void:
	var keep_ss := BeltSim.split_state
	BeltSim.split_state = false
	for use_native: bool in _twin_list():
		var nm := "BeltSimNative" if use_native else "BeltSim"
		# 2a) Same-tick rows count as 1 hint; Hint #1 lone-output fallback; Hint #2 stall fix; 20 unread items
		var sim := _new_sim(use_native)
		sim.set("split_state", false)
		sim.set("split_quiet", true)
		_setup_splitter(sim, 10, 0)
		sim.step_to(0)
		sim.put_item(81, 101, ITEM_A, 1, 8)
		sim.hold_input(81, 1, PackedInt64Array([101, ITEM_A, 8, 1]))
		sim.hold_input(83, 1, PackedInt64Array())
		# Hint #1 at tick 1 (two rows on tick 1 -> counts as 1 hint!) + lone fallback uid 101 on ins[0]
		sim.add_split_hint(10, 0, 1, 101, 0, 0, 0)
		sim.add_split_hint(10, 0, 1, 0, 0, 0, 0)
		var vs1: Dictionary = sim.verify_stats(false)
		_check(int(vs1["sq_hints"]) == 1 and int(vs1["sq_settled_sides"]) == 0,
			"%s S2a: 2 rows on same tick count as 1 hint: %s" % [nm, vs1])

		# Advance past tick 1 so Hint #1 group closes via _step_side -> _teach -> _lone(g.pt < 0), crossing 101
		# Wait: clear hold manually? Let's release hold via empty hold_input or put item 102 after hold expires / settle
		sim.step_to(2)
		# Step to tick 2 with 101 held by hold_input(81); unhold by hint #2 settling!
		# Hint #2 arrives at tick 5 while inputs are paused -> _step_side flushes _teach before _step_input
		sim.add_split_hint(10, 0, 5, 101, 102, 0, 0)
		var vs2: Dictionary = sim.verify_stats(false)
		_check(int(vs2["sq_hints"]) == 2 and int(vs2["sq_settled_ev"]) == 1 and int(vs2["sq_settled_sides"]) == 1,
			"%s S2a: 2nd hint settles side and emits settled_ev: %s" % [nm, vs2])

		# Clear output belts and feed 20 unread items cleanly (10 from ins[0]=81, 10 from ins[1]=83)
		sim.step_to(7)
		var o0_init := _lane_uids(sim, 85).size() + _lane_uids(sim, 110 * 8 + 1).size()
		var o1_init := _lane_uids(sim, 87).size() + _lane_uids(sim, 111 * 8 + 1).size()
		var tick_cur := 7
		for idx in 10:
			tick_cur += 10
			sim.put_item(81, 200 + idx * 2, ITEM_A, 1, 0)
			sim.put_item(83, 201 + idx * 2, ITEM_A, 1, 0)
			sim.step_to(tick_cur)
		var o0_n := _lane_uids(sim, 85).size() + _lane_uids(sim, 110 * 8 + 1).size() - o0_init
		var o1_n := _lane_uids(sim, 87).size() + _lane_uids(sim, 111 * 8 + 1).size() - o1_init
		var ch2: Dictionary = sim.take_changes()
		_check(o0_n + o1_n == 20 and o0_n == 10 and o1_n == 10,
			"%s S2a: 20 unread items alternate 10/10 (o0=%d o1=%d init=%d,%d in81=%s in83=%s)" % [
				nm, o0_n, o1_n, o0_init, o1_init, _lane_uids(sim, 81), _lane_uids(sim, 83)])
		_check((ch2["split_ask"] as PackedInt64Array).is_empty(),
			"%s S2a: zero split_ask during unread stepping" % nm)

		# 2a-bis) Hint #2 stall fix: pause input lane behind blocked output, verify _teach flushes at start of _step_side before _step_input
		var sim_st := _new_sim(use_native)
		sim_st.set("split_state", false)
		sim_st.set("split_quiet", true)
		_setup_splitter(sim_st, 11, 0)
		sim_st.step_to(0)
		sim_st.add_split_hint(11, 0, 1, 301, 0, 0, 0)
		# Hint #2 puts 302 on half 1 (so next out_turn MUST be 0, in_turn 1!)
		sim_st.add_split_hint(11, 0, 3, 301, 302, 0, 0)
		sim_st.step_to(4)
		# Put item on ins[1] (key 11*8+3 = 91) at tick 4; _step_side flushes Hint #2 -> teaches out_turn=0 BEFORE crossing!
		sim_st.put_item(11 * 8 + 3, 303, ITEM_A, 1, 0)
		sim_st.step_to(5)
		_check(_lane_uids(sim_st, 11 * 8 + 5).has(303),
			"%s S2a: Hint #2 _teach flushes before _step_input and steers 303 to half 0" % nm)

		# 2b) Filter splitter (outp=0, filter=ITEM_A -> ex = ITEM_A * 9) settles on 2 hints and filters 20 items
		var sim_f := _new_sim(use_native)
		sim_f.set("split_state", false)
		sim_f.set("split_quiet", true)
		_setup_splitter(sim_f, 12, ITEM_A * 9)
		sim_f.step_to(0)
		sim_f.add_split_hint(12, 0, 1, 401, 0, 0, 0)
		sim_f.add_split_hint(12, 0, 2, 401, 402, 0, 0)
		var vsf: Dictionary = sim_f.verify_stats(false)
		_check(int(vsf["sq_settled_sides"]) == 1, "%s S2b: filter splitter (outp=0) settles cleanly" % nm)
		var tf := 2
		for idx in 10:
			tf += 10
			sim_f.put_item(12 * 8 + 1, 500 + idx * 2, ITEM_A, 1, 0)
			sim_f.put_item(12 * 8 + 3, 501 + idx * 2, ITEM_B, 1, 0)
			sim_f.step_to(tf)
		var fa_n := _lane_uids(sim_f, 12 * 8 + 5).size() + _lane_uids(sim_f, (12 + 100) * 8 + 1).size()
		var fb_n := _lane_uids(sim_f, 12 * 8 + 7).size() + _lane_uids(sim_f, (12 + 101) * 8 + 1).size()
		_check(fa_n == 10 and fb_n == 10,
			"%s S2b: 20 unread items filtered 10/10 (fa=%d fb=%d)" % [nm, fa_n, fb_n])

		# 2c) Input priority (inp=1, outp=0 -> ex=1) settles cleanly on 2 hints & steps 20 items
		var sim_ip := _new_sim(use_native)
		sim_ip.set("split_state", false)
		sim_ip.set("split_quiet", true)
		_setup_splitter(sim_ip, 13, 1)
		sim_ip.step_to(0)
		sim_ip.add_split_hint(13, 0, 1, 601, 0, 0, 0)
		sim_ip.add_split_hint(13, 0, 2, 601, 602, 0, 0)
		_check(int(sim_ip.verify_stats(false)["sq_settled_sides"]) == 1,
			"%s S2c: in_prio (outp=0) settles cleanly" % nm)
		var tip := 2
		for idx in 20:
			tip += 10
			sim_ip.put_item(13 * 8 + 1, 700 + idx, ITEM_A, 1, 0)
			sim_ip.step_to(tip)
		var ip0 := _lane_uids(sim_ip, 13 * 8 + 5).size() + _lane_uids(sim_ip, (13 + 100) * 8 + 1).size()
		var ip1 := _lane_uids(sim_ip, 13 * 8 + 7).size() + _lane_uids(sim_ip, (13 + 101) * 8 + 1).size()
		_check(ip0 == 10 and ip1 == 10, "%s S2c: 20 unread items alternate cleanly with in_prio" % nm)

		# 2d) out_prio (ex=3) AND out_prio+filter (ex=6 + ITEM_A*9) NEVER settle, even BEFORE _relink()
		var sim_op := _new_sim(use_native)
		sim_op.set("split_state", false)
		sim_op.set("split_quiet", true)
		_setup_splitter(sim_op, 14, 3)  # outp=1 BEFORE step_to/_relink!
		for ht in range(1, 6):
			sim_op.add_split_hint(14, 0, ht, 800 + ht, 0, 0, 0)
		var vsop: Dictionary = sim_op.verify_stats(false)
		_check(int(vsop["sq_settled_ev"]) == 0 and int(vsop["sq_settled_sides"]) == 0,
			"%s S2d: out_prio (same-batch pre-_relink) never settles: %s" % [nm, vsop])
		_setup_splitter(sim_op, 15, 6 + ITEM_A * 9)  # outp=2 WITH filter > 0!
		sim_op.step_to(10)
		for ht in range(11, 16):
			sim_op.add_split_hint(15, 0, ht, 900 + ht, 0, 0, 0)
		var vsop2: Dictionary = sim_op.verify_stats(false)
		_check(int(vsop2["sq_settled_ev"]) == 0 and int(vsop2["sq_settled_sides"]) == 0,
			"%s S2d: out_prio + filter never settles: %s" % [nm, vsop2])
	BeltSim.split_state = keep_ss


func _settle_plain_at(sim: RefCounted, unit: int, settled_tick: int) -> void:
	sim.step_to(0)
	sim.add_split_hint(unit, 0, 1, 1001, 0, 0, 0)
	sim.add_split_hint(unit, 0, settled_tick, 1001, 1002, 0, 0)
	sim.step_to(settled_tick)


func _test_suite3_verify_and_bre() -> void:
	var keep_ss := BeltSim.split_state
	var keep_sq := BeltItems.Job.split_quiet
	var keep_sh := BeltItems.Job.split_hints
	var keep_lat := BeltItems.Job.lat_no_bre
	var keep_sim_no_bre := BeltItems.Job.sim_no_bre
	var keep_gd := BeltItems.State.force_gd
	BeltSim.split_state = false

	for use_native: bool in _twin_list():
		var nm := "BeltSimNative" if use_native else "BeltSim"
		# 3a) Verification window OK (back-to-front rows, exact match) + synthetic >= PRED_UID0 OK
		var sim := _new_sim(use_native)
		sim.set("split_state", false)
		sim.set("split_quiet", true)
		_setup_splitter(sim, 20, 0)
		_settle_plain_at(sim, 20, 3)
		sim.put_item(20 * 8 + 1, 2001, ITEM_A, 1, 0)
		sim.step_to(4)  # 2001 crosses to half 0 (o0)
		sim.put_item(20 * 8 + 3, 2002, ITEM_A, 1, 0)
		# Queue back-to-front verification rows for tick 5 when 2001, 2002 will be on o0 and o1 respectively:
		# Note at tick 5: o0 has [2001] (1 item), o1 has [2002] (1 item) if crossed -> test single row on tick 5!
		sim.add_split_hint(20, 0, 5, 2001, 2002, 0, 0)
		sim.step_to(5)
		var ch_ok: Dictionary = sim.take_changes()
		var vs_ok: Dictionary = sim.verify_stats(false)
		_check(int(vs_ok["sq_verified_ok"]) == 1 and int(vs_ok["sq_bre"]) == 0
			and (ch_ok["split_ask"] as PackedInt64Array).is_empty(),
			"%s S3a: queued verification window OK increments sq_verified_ok with 0 bre: %s" % [nm, vs_ok])

		# Synthetic >= PRED_UID0 on o0 matches count cleanly without false bre
		sim.put_item(20 * 8 + 1, P0 + 1, ITEM_A, 1, 0)
		sim.add_split_hint(20, 0, 10, 9901, 0, 0, 0)
		# Move 2001/2002 out of o0/o1 first by stepping to tick 25
		sim.step_to(25)
		# Clear items and re-test clean synthetic on tick 30
		var sim_p := _new_sim(use_native)
		sim_p.set("split_state", false)
		sim_p.set("split_quiet", true)
		_setup_splitter(sim_p, 21, 0)
		_settle_plain_at(sim_p, 21, 3)
		sim_p.put_item(21 * 8 + 1, P0 + 7, ITEM_A, 1, 0)
		# After 1 step (tick 4), P0+7 goes to o0 (since initial out_turn=1 -> wait: reset=1, after _teach on ticks 1,3?)
		# Check where P0+7 lands by stepping to 3 -> P0+7 crosses at tick 4 onto o1 (default out_turn=1 when lone didn't change)
		# Put another real uid 2102 on o0 and P0+7 on o1:
		sim_p.put_item(21 * 8 + 5, 2101, ITEM_A, 1, 80)  # already on o0
		# Wait for step to 4: P0+7 goes to o1 (out_turn=1 -> right output = o1)
		sim_p.add_split_hint(21, 0, 4, 2101, 9902, 0, 0)
		sim_p.step_to(4)
		var vsp: Dictionary = sim_p.verify_stats(false)
		_check(int(vsp["sq_verified_ok"]) == 1 and int(vsp["sq_bre"]) == 0,
			"%s S3a: synthetic >= PRED_UID0 passes count/placement check cleanly: %s" % [nm, vsp])

		# Wrong cross-output with PRED_UID0 (real UID 2101 in g1 when sim has it on o0!) MUST trigger bre
		sim_p.add_split_hint(21, 0, 5, 9903, 2101, 0, 0)
		sim_p.step_to(5)
		var vsp2: Dictionary = sim_p.verify_stats(false)
		_check(int(vsp2["sq_bre"]) == 1 and int(vsp2["sq_settled_sides"]) == 0,
			"%s S3a: cross-output mismatch with PRED_UID0 triggers bre: %s" % [nm, vsp2])

		# 3b) Queued verification mismatch (swapped output + in0 prematurely on o0 + cooldown 60 ticks)
		var sim_m := _new_sim(use_native)
		sim_m.set("split_state", false)
		sim_m.set("split_quiet", true)
		_setup_splitter(sim_m, 22, 0)
		_settle_plain_at(sim_m, 22, 3)
		sim_m.put_item(22 * 8 + 1, 2201, ITEM_A, 1, 0)
		# At tick 4, 2201 crosses unhinted onto o0 (since Hint #2 set out_turn=0). At tick 5, bridge verification claims o1 -> mismatch!
		sim_m.step_to(4)
		sim_m.add_split_hint(22, 0, 5, 0, 2201, 0, 0)
		sim_m.step_to(5)
		var ch_m: Dictionary = sim_m.take_changes()
		var ask_m: PackedInt64Array = ch_m["split_ask"]
		var vs_m: Dictionary = sim_m.verify_stats(false)
		_check(ask_m.size() == 1 and int(vs_m["sq_mismatch"]) == 1 and int(vs_m["sq_bre"]) == 1
			and int(vs_m["sq_settled_sides"]) == 0,
			"%s S3b: queued mismatch unsettles and emits split_ask: ask=%s vs=%s" % [nm, ask_m, vs_m])
		# Re-settle before ask_until (5 + 60 = 65): cooldown suppresses bre until tick >= 65
		sim_m.add_split_hint(22, 0, 10, 2210, 0, 0, 0)
		sim_m.add_split_hint(22, 0, 12, 2210, 2211, 0, 0)
		_check(int(sim_m.verify_stats(false)["sq_settled_sides"]) == 1, "%s S3b: re-settled at 12" % nm)
		sim_m.add_split_hint(22, 0, 20, 9999, 0, 0, 0)
		sim_m.step_to(20)
		_check(int(sim_m.verify_stats(false)["sq_bre"]) == 1,
			"%s S3b: 60-tick ask_until cooldown suppresses bre at tick 20" % nm)
		sim_m.add_split_hint(22, 0, 66, 9998, 0, 0, 0)
		sim_m.step_to(66)
		_check(int(sim_m.verify_stats(false)["sq_bre"]) == 2,
			"%s S3b: bre fires again once tick >= ask_until (66 >= 65)" % nm)

		# 3c) Late verification hint (at_tick < tick) monotonic contradiction vs valid downstream
		var sim_l := _new_sim(use_native)
		sim_l.set("split_state", false)
		sim_l.set("split_quiet", true)
		_setup_splitter(sim_l, 23, 0)
		_settle_plain_at(sim_l, 23, 3)
		sim_l.put_item(23 * 8 + 1, 2301, ITEM_A, 1, 80)  # still on ins[0]!
		sim_l.put_item(23 * 8 + 100 * 8 + 1, 2302, ITEM_A, 1, 500)  # downstream of o0
		sim_l.step_to(10)
		# Valid late hint for tick 8 with 2302 downstream -> verified_ok, no bre
		sim_l.add_split_hint(23, 0, 8, 2302, 0, 0, 0)
		_check(int(sim_l.verify_stats(false)["sq_verified_ok"]) == 1 and int(sim_l.verify_stats(false)["sq_bre"]) == 0,
			"%s S3c: valid late hint increments verified_ok" % nm)
		# Contradictory late hint for tick 9 saying 2301 (still on ins[0]!) already crossed to o0 -> bre!
		sim_l.add_split_hint(23, 0, 9, 2301, 0, 0, 0)
		_check(int(sim_l.verify_stats(false)["sq_bre"]) == 1,
			"%s S3c: late hint contradiction (out0 still on ins) triggers bre" % nm)

		# 3d) sl & pc contradiction on settled SPLIT_OUT + stale eval_tick <= settled_at ignored
		var sim_sp := _new_sim(use_native)
		sim_sp.set("split_state", false)
		sim_sp.set("split_quiet", true)
		_setup_splitter(sim_sp, 24, 0)
		_settle_plain_at(sim_sp, 24, 5)
		sim_sp.load_lane(24 * 8 + 5, 5, PackedInt64Array([2400, ITEM_A, 80, 1]))  # eval_tick == settled_at (5)
		sim_sp.step_to(5)
		_check(int(sim_sp.verify_stats(false)["sq_bre"]) == 0,
			"%s S3d: sl at eval_tick <= settled_at does not trigger bre" % nm)
		# Disagreeing sl at tick 6 (> settled_at 5) triggers bre!
		sim_sp.load_lane(24 * 8 + 5, 6, PackedInt64Array([2401, ITEM_A, 80, 1]))
		sim_sp.step_to(6)
		var ch_sl: Dictionary = sim_sp.take_changes()
		_check(int(sim_sp.verify_stats(false)["sq_bre"]) == 1 and not (ch_sl["split_ask"] as PackedInt64Array).is_empty(),
			"%s S3d: disagreeing sl triggers bre and split_ask" % nm)

		# Disagreeing pc (check_lane) on settled SPLIT_OUT triggers bre!
		var sim_pc := _new_sim(use_native)
		sim_pc.set("split_state", false)
		sim_pc.set("split_quiet", true)
		_setup_splitter(sim_pc, 25, 0)
		_settle_plain_at(sim_pc, 25, 3)
		sim_pc.check_lane(25 * 8 + 5, 5, 1, 80, 80, 2501, 2501)
		sim_pc.step_to(5)
		var ch_pc: Dictionary = sim_pc.take_changes()
		_check(int(sim_pc.verify_stats(false)["sq_bre"]) == 1 and not (ch_pc["split_ask"] as PackedInt64Array).is_empty(),
			"%s S3d: disagreeing pc triggers bre and split_ask" % nm)

		# 3e) BeltItems.Job.run() consumes split_ask directly into resend EVEN with lat_no_bre=true!
		BeltItems.State.force_gd = not use_native
		BeltItems.Job.split_hints = true
		BeltItems.Job.split_quiet = true
		BeltItems.Job.lat_no_bre = true
		BeltItems.Job.sim_no_bre = true
		var bst := BeltItems.State.new()
		_setup_splitter(bst.sim, 26, 0)
		_settle_plain_at(bst.sim, 26, 3)
		bst.sim.take_changes()
		bst.sim.put_item(26 * 8 + 1, 2601, ITEM_A, 1, 0)
		bst.sim.add_split_hint(26, 0, 5, 2601, 0, 0, 0)
		# Put disagreeing check_lane (`pc` [key, tick, count, front, back] + `pu` [key, fu, bu]) at tick 5 (> settled_at 3)
		var ask_key := 26 * 8 + 5
		var job := BeltItems.Job.new()
		job.state = bst
		job.fold_tick = 5.0
		job.msgs = [{"t": "bs", "k": 5, "pc": [ask_key, 5, 1, 64, 64], "pu": [ask_key, 9999, 9999]}]
		job.run()
		_check(ask_key in job.resend,
			"%s S3e: Job.run() routes split_ask into resend even when lat_no_bre=true (resend=%s)" % [nm, job.resend])
		# Verify deduped in resend even if split_ask + ask_unknown + _run_native/_ask_mismatches all see it
		var cnt := 0
		for rk in job.resend:
			if int(rk) == ask_key:
				cnt += 1
		var vs3e: Dictionary = bst.sim.verify_stats(false)
		_check(cnt == 1 and int(vs3e["sq_bre"]) == 1,
			"%s S3e: split_ask key deduped in job.resend (count=%d resend=%s vs=%s)" % [
				nm, cnt, job.resend, vs3e])

	BeltItems.State.force_gd = keep_gd
	BeltItems.Job.sim_no_bre = keep_sim_no_bre
	BeltItems.Job.lat_no_bre = keep_lat
	BeltItems.Job.split_hints = keep_sh
	BeltItems.Job.split_quiet = keep_sq
	BeltSim.split_state = keep_ss


func _test_suite4_packed_window_guard() -> void:
	var keep_ss := BeltSim.split_state
	BeltSim.split_state = false
	for use_native: bool in _twin_list():
		var nm := "BeltSimNative" if use_native else "BeltSim"
		var sim := _new_sim(use_native)
		sim.set("split_state", false)
		sim.set("split_packed", true)
		sim.set("split_quiet", true)
		_setup_splitter(sim, 30, 0)
		sim.step_to(0)
		# Pre-settle: add_split_packed works normally and holds input front
		sim.put_item(30 * 8 + 1, 3001, ITEM_A, 1, 0)
		sim.add_split_packed(30, 0, 1, 1, 3001, 0)
		sim.step_to(2)
		_check(int(sim.get("n_packed_held")) > 0, "%s S4: pre-settle add_split_packed holds input front" % nm)
		# Settle side 0 at tick 5
		sim.add_split_hint(30, 0, 4, 3000, 0, 0, 0)
		sim.add_split_hint(30, 0, 5, 3000, 3001, 0, 0)
		sim.step_to(5)
		var held_before := int(sim.get("n_packed_held"))
		# Post-settle verification window emits add_split_packed with at_tick >= settled_at (5): MUST NOT populate _sxp/_sxp_in!
		sim.put_item(30 * 8 + 1, 3002, ITEM_A, 1, 0)
		sim.add_split_packed(30, 0, 6, 6, 3002, 0)
		sim.step_to(10)
		var held_after := int(sim.get("n_packed_held"))
		var crossed := _lane_uids(sim, 30 * 8 + 5).has(3002) or _lane_uids(sim, 30 * 8 + 7).has(3002) \
			or _lane_uids(sim, (30 + 100) * 8 + 1).has(3002) or _lane_uids(sim, (30 + 101) * 8 + 1).has(3002)
		_check(held_after == held_before and crossed,
			"%s S4: post-settle add_split_packed does not hold settled side (held %d->%d crossed=%s)" % [
				nm, held_before, held_after, crossed])
	BeltSim.split_state = keep_ss


func _test_suite5_cleanup_reconfig_drop_off() -> void:
	var keep_ss := BeltSim.split_state
	BeltSim.split_state = false
	for use_native: bool in _twin_list():
		var nm := "BeltSimNative" if use_native else "BeltSim"
		# 5a) Reconfigure settings (extra 0 -> 1 in_prio) keeps turns, unsettles sides cleanly
		var sim := _new_sim(use_native)
		sim.set("split_state", false)
		sim.set("split_quiet", true)
		_setup_splitter(sim, 40, 0)
		_settle_plain_at(sim, 40, 3)
		_check(int(sim.verify_stats(false)["sq_settled_sides"]) == 1, "%s S5a: settled before reconfig" % nm)
		_setup_splitter(sim, 40, 1)  # in_prio=1
		sim.step_to(4)
		_check(int(sim.verify_stats(false)["sq_settled_sides"]) == 0,
			"%s S5a: reconfig (last_extra != ex) unsettles side" % nm)
		sim.add_split_hint(40, 0, 5, 4001, 0, 0, 0)
		sim.add_split_hint(40, 0, 6, 4001, 4002, 0, 0)
		_check(int(sim.verify_stats(false)["sq_settled_sides"]) == 1,
			"%s S5a: reconfig re-settles cleanly on 2 fresh hints" % nm)

		# 5b) Drop splitter cleans up _sq/_sq_chk
		_drop_splitter(sim, 40)
		sim.step_to(7)
		_check(int(sim.verify_stats(false)["sq_settled_sides"]) == 0,
			"%s S5b: dropping splitter erases _sq state" % nm)

		# 5c) Toggle split_quiet=false clears _sq, _sq_chk, out_split_ask, and _sxg/_sxq/_sxp_in when not split_state
		var sim_t := _new_sim(use_native)
		sim_t.set("split_state", false)
		sim_t.set("split_quiet", true)
		_setup_splitter(sim_t, 41, 0)
		_settle_plain_at(sim_t, 41, 3)
		sim_t.add_split_hint(41, 0, 5, 4101, 0, 0, 0)  # pending _sq_chk + _sxg
		sim_t.check_lane(41 * 8 + 5, 5, 1, 64, 64, 9999, 9999)
		sim_t.step_to(4)
		sim_t.set("split_quiet", false)
		var ch_off: Dictionary = sim_t.take_changes()
		var vs_off: Dictionary = sim_t.verify_stats(false)
		_check(int(vs_off["sq_settled_sides"]) == 0 and (ch_off["split_ask"] as PackedInt64Array).is_empty(),
			"%s S5c: setting split_quiet=false clears _sq and out_split_ask" % nm)
		# Toggling back on requires 2 fresh hints (not 1 leftover from before!)
		sim_t.set("split_quiet", true)
		sim_t.add_split_hint(41, 0, 6, 4102, 0, 0, 0)
		_check(int(sim_t.verify_stats(false)["sq_settled_sides"]) == 0,
			"%s S5c: old _sxg/_sq cleared on off -> requires 2 fresh hints when re-enabled" % nm)
	BeltSim.split_state = keep_ss


func _test_suite6_verify_stats() -> void:
	var keep_ss := BeltSim.split_state
	BeltSim.split_state = false
	_check(BeltVerifyStats.GROUPS.find("sched") < BeltVerifyStats.GROUPS.find("split"),
		"S6: BeltVerifyStats.GROUPS places split after sched")
	_check(BeltVerifyStats.GROUPS.find("split") < BeltVerifyStats.GROUPS.find("net"),
		"S6: BeltVerifyStats.GROUPS places split before net")
	_check(not ("split.bre" in BeltVerifyStats.CORRECTIONS),
		"S6: split.bre is not in BeltVerifyStats.CORRECTIONS")

	for use_native: bool in _twin_list():
		var nm := "BeltSimNative" if use_native else "BeltSim"
		BeltVerifyStats.clear()
		BeltVerifyStats.on = true
		var sim := _new_sim(use_native)
		sim.set("split_state", false)
		sim.set("split_quiet", true)
		_setup_splitter(sim, 50, 0)
		_settle_plain_at(sim, 50, 3)
		sim.put_item(50 * 8 + 1, 5001, ITEM_A, 1, 0)
		sim.add_split_hint(50, 0, 4, 0, 5001, 0, 0)
		sim.step_to(4)
		sim.add_split_hint(50, 0, 5, 5999, 0, 0, 0)
		sim.step_to(5)
		BeltVerifyStats.set_total("sched.hits", 1.0)
		BeltItems.push_verify_sim_stats(sim)
		var snap := BeltVerifyStats.snapshot(2000)
		var names: Dictionary = snap["names"]
		_check(bool((names.get("split.settled", {}) as Dictionary).get("gauge", false))
			and absf(float((names.get("split.hints", {}) as Dictionary).get("total", -1.0)) - 2.0) < 0.001
			and absf(float((names.get("split.verified_ok", {}) as Dictionary).get("total", -1.0)) - 1.0) < 0.001
			and absf(float((names.get("split.mismatch", {}) as Dictionary).get("total", -1.0)) - 1.0) < 0.001
			and absf(float((names.get("split.bre", {}) as Dictionary).get("total", -1.0)) - 1.0) < 0.001,
			"%s S6: push_verify_sim_stats pushes split.* counters cleanly: %s" % [nm, names])
		var text := BeltVerifyStats.format(snap)
		_check(text.find("[sched]") < text.find("[split]") and text.find("  bre 1") >= 0,
			"%s S6: formatted [split] appears after [sched]: %s" % [nm, text])
		BeltVerifyStats.on = false
		BeltVerifyStats.clear()
	BeltSim.split_state = keep_ss


func _test_suite7_review_edge_cases() -> void:
	var keep_ss := BeltSim.split_state
	for use_native: bool in _twin_list():
		var nm := "BeltSimNative" if use_native else "BeltSim"
		# 7a) mode == 2 _lane_uids gap advancement: sleeping creeping line at tick 5 includes creeping item inside [lo, hi)
		BeltSim.split_state = false
		var sim_m2 := _new_sim(use_native)
		sim_m2.set("split_state", false)
		sim_m2.set("split_quiet", true)
		_setup_splitter(sim_m2, 60, 0)
		# Drop downstream belt and set next_key=0 so o0 stops 6001 at pos=0 and 6002 creeps behind it in mode == 2
		sim_m2.drop_lane(160 * 8 + 1)
		sim_m2.set_lane(60 * 8 + 5, BeltSim.SPLIT_OUT, 128, 8, Vector2i(128, 0), Vector2i(64, 0), Vector2i(0, 0), 0, 0)
		_settle_plain_at(sim_m2, 60, 3)
		sim_m2.put_item(60 * 8 + 5, 6001, ITEM_A, 1, 0)
		sim_m2.put_item(60 * 8 + 5, 6002, ITEM_A, 1, 136)
		sim_m2.step_to(4)  # 6001 stands at 0; 6002 steps 136->128 and enters mode=2 sleeping past tick 5
		# Emit back-to-front verification rows for tick 5 when 6002 creeps to 120 (< 128)
		sim_m2.add_split_hint(60, 0, 5, 6002, 0, 0, 0)
		sim_m2.add_split_hint(60, 0, 5, 6001, 0, 0, 0)
		sim_m2.step_to(5)
		var lsm2: Dictionary = sim_m2.debug_item(6002)
		var vsm2: Dictionary = sim_m2.verify_stats(false)
		_check(int(lsm2.get("mode", -1)) == 2 and int(vsm2["sq_verified_ok"]) == 1 and int(vsm2["sq_bre"]) == 0,
			"%s S7a: mode == 2 _lane_uids includes creeping item at tick 5 (dbg=%s %s items=%s)" % [
				nm, lsm2, vsm2, sim_m2.lane_items(60 * 8 + 5)])

		# 7b) set_lane_at deferral + outp != 0 does not stay settled after _build_splitters
		var sim_d := _new_sim(use_native)
		sim_d.set("split_state", false)
		sim_d.set("split_quiet", true)
		sim_d.step_to(0)
		var db := 61 * 8
		sim_d.set_lane_at(5, db + 1, BeltSim.SPLIT_IN, 128, 8, Vector2i(0, 0), Vector2i(-64, 0), Vector2i(-128, 0), 3, 0, false)
		sim_d.set_lane_at(5, db + 2, BeltSim.SPLIT_IN, 128, 8, Vector2i(0, 64), Vector2i(-64, 64), Vector2i(-128, 64), 3, 0, false)
		sim_d.set_lane_at(5, db + 3, BeltSim.SPLIT_IN, 128, 8, Vector2i(0, 256), Vector2i(-64, 256), Vector2i(-128, 256), 3, 0, false)
		sim_d.set_lane_at(5, db + 4, BeltSim.SPLIT_IN, 128, 8, Vector2i(0, 320), Vector2i(-64, 320), Vector2i(-128, 320), 3, 0, false)
		sim_d.set_lane_at(5, db + 5, BeltSim.SPLIT_OUT, 128, 8, Vector2i(128, 0), Vector2i(64, 0), Vector2i(0, 0), 3, 0, false)
		sim_d.set_lane_at(5, db + 6, BeltSim.SPLIT_OUT, 128, 8, Vector2i(128, 64), Vector2i(64, 64), Vector2i(0, 64), 3, 0, false)
		sim_d.set_lane_at(5, db + 7, BeltSim.SPLIT_OUT, 128, 8, Vector2i(128, 256), Vector2i(64, 256), Vector2i(0, 256), 3, 0, false)
		sim_d.set_lane_at(5, db + 8, BeltSim.SPLIT_OUT, 128, 8, Vector2i(128, 320), Vector2i(64, 320), Vector2i(0, 320), 3, 0, false)
		# Hints arrive before deferred set_lane_at applies at tick 5
		sim_d.add_split_hint(61, 0, 1, 6101, 0, 0, 0)
		sim_d.add_split_hint(61, 0, 2, 6101, 6102, 0, 0)
		sim_d.step_to(5)
		_check(int(sim_d.verify_stats(false)["sq_settled_sides"]) == 0,
			"%s S7b: deferred set_lane_at with outp != 0 clears premature _sq settle" % nm)

		# 7c) put_at at t on splitter output with queued _sq_chk at t checks after _apply_queue(t) without false mismatch
		var sim_pa := _new_sim(use_native)
		sim_pa.set("split_state", false)
		sim_pa.set("split_quiet", true)
		_setup_splitter(sim_pa, 62, 0)
		_settle_plain_at(sim_pa, 62, 3)
		sim_pa.put_at(5, 62 * 8 + 5, 6205, ITEM_A, 1, 64, 1)
		sim_pa.add_split_hint(62, 0, 5, 6205, 0, 0, 0)
		sim_pa.step_to(5)
		var vspa: Dictionary = sim_pa.verify_stats(false)
		_check(int(vspa["sq_verified_ok"]) == 1 and int(vspa["sq_mismatch"]) == 0 and int(vspa["sq_bre"]) == 0,
			"%s S7c: put_at at t matches queued _sq_chk at t after _apply_queue (%s)" % [nm, vspa])

		# 7d) Legacy split_state with split_quiet=false leaves Hint #1 fallback & _build_splitters _sxg untouched
		BeltSim.split_state = true
		var sim_leg := _new_sim(use_native)
		sim_leg.set("split_state", true)
		sim_leg.set("split_quiet", false)
		_setup_splitter(sim_leg, 63, 0)
		sim_leg.step_to(0)
		sim_leg.put_item(63 * 8 + 1, 6301, ITEM_A, 1, 8)
		sim_leg.add_split_hint(63, 0, 1, 6301, 0, 0, 0)
		sim_leg.step_to(2)
		_check(int(sim_leg.get("n_taught")) == 0,
			"%s S7d: legacy split_state=true split_quiet=false skips Hint #1 _lone fallback" % nm)
	BeltSim.split_state = keep_ss


func _initialize() -> void:
	NativeLibrary.ensure()
	_test_suite1_switches_hello_and_deps()
	_test_suite2_settling_and_unread_stepping()
	_test_suite3_verify_and_bre()
	_test_suite4_packed_window_guard()
	_test_suite5_cleanup_reconfig_drop_off()
	_test_suite6_verify_stats()
	_test_suite7_review_edge_cases()
	print("belt_g4d_split_quiet_test: %d checks, %d failed" % [checks, fails])
	quit(1 if fails > 0 else 0)
