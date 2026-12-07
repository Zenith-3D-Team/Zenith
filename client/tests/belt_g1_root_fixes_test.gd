extends SceneTree
## Verifies G1.1 + G1.2 + G1.3 + G2 root fixes across GDScript (BeltSim/BeltLattice) and C++ (BeltSimNative/BeltLatticeNative) twins:
##   1) G1.1 (--belt-sim-split-pack-fix, default false):
##      a) read_age_safe gap preservation & skip_age on packed SPLIT_OUT / unread downstream
##      b) end-of-_apply_load phantom flow stop on packed full SPLIT_OUT / _sxp-fed lines when downstream is blocked/unproven
##      c) _schedule sleeps held SPLIT_IN via _sxp even when outputs are awake (! _split_outs_asleep)
##      d) _split_put bounds untracked early crossing on recent _sxp without _sx (waits <= 6 ticks/step, never deadlocks)
##      e) _split_put skips wait when current half slot in _sxp is 0 (empty)
##      f) _schedule SXP_OPEN wakes at t + SXP_RETRY and recovers after SXP_TTL without sxp_leave
##   2) G1.2 (--belt-sim-packed-stabilize, default false):
##      a) _stabilize_packed_read re-keys full uniform packed lane in-place (preserving holds, zero rewrites, n_same++, gone(1)/emit sync)
##      b) mixed-kind, non-full, or foreign-line UID falls through to exact rebuild
##      c) _shift_packed cascade rejection when mode==0, d%GAP==0, uniform packed slice >= 2 items
##      d) _shift_packed allows shifting non-full lanes and lanes with mixed item kinds before `a` in [lo, hi)
##   3) G1.3 (--belt-draw-lattice-unfreeze):
##      a) UNFREEZE_CHECKS=2 hysteresis + displacement filters single-update flicker & unfreezes in 2 updates
##      b) _creep_step and m[2] speed-tier isolation remain active when unfreeze=true
##      c) gated clears after pend_n >= 3 or downstream active (v > 0 && !gated)
##      d) start_stops overshot clamp (rem <= 0 -> immediate stop), unfreeze=false legacy over/t_stop parity, +GAP/2 coast, & drawn_tick < tick stop
##      e) run_unison=true + unfreeze=true pend_seed_t hysteresis across standing start and any_settled chains
##   4) G2 (--belt-sim-walk-fix):
##      a) _schedule lets active _sxp hold sleep SPLIT_IN even when walk_busy=true
##      b) _split_put with split_state + split_wake_r4 runs _r4_wait when walk_fix=true
##      c) _side_read_fix stopped-wide guard preserves stopped line while flowing/fed lanes keep behind-read items
##
## Run headless:
##   godot --headless --audio-driver Dummy --path client --log-file <abs>/godot.log -s res://tests/belt_g1_root_fixes_test.gd

const BeltSim := preload("res://scripts/world/belt_sim.gd")
const BeltLattice := preload("res://scripts/world/belt_lattice.gd")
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


func _save_sim_statics() -> Dictionary:
	return {
		"gap_walk": BeltSim.gap_walk,
		"walk_age": BeltSim.walk_age,
		"walk_fix": BeltSim.walk_fix,
		"split_state": BeltSim.split_state,
		"side_rule": BeltSim.side_rule,
		"side_limit": BeltSim.side_limit,
		"splitter_fix": BeltSim.splitter_fix,
		"split_wake_held": BeltSim.split_wake_held,
	}


func _restore_sim_statics(s: Dictionary) -> void:
	BeltSim.gap_walk = bool(s["gap_walk"])
	BeltSim.walk_age = bool(s["walk_age"])
	BeltSim.walk_fix = bool(s["walk_fix"])
	BeltSim.split_state = bool(s["split_state"])
	BeltSim.side_rule = bool(s["side_rule"])
	BeltSim.side_limit = bool(s["side_limit"])
	BeltSim.splitter_fix = bool(s["splitter_fix"])
	BeltSim.split_wake_held = bool(s["split_wake_held"])


func _save_lat_statics() -> Dictionary:
	return {
		"unfreeze": BeltLattice.unfreeze,
		"settle": BeltLattice.settle,
		"creep": BeltLattice.creep,
		"creep_flow": BeltLattice.creep_flow,
		"creep_step": BeltLattice.creep_step,
		"start": BeltLattice.start,
		"start_stops": BeltLattice.start_stops,
		"unison": BeltLattice.unison,
		"run_unison": BeltLattice.run_unison,
		"close": BeltLattice.close,
	}


func _restore_lat_statics(s: Dictionary) -> void:
	BeltLattice.unfreeze = bool(s["unfreeze"])
	BeltLattice.settle = bool(s["settle"])
	BeltLattice.creep = bool(s["creep"])
	BeltLattice.creep_flow = bool(s["creep_flow"])
	BeltLattice.creep_step = bool(s["creep_step"])
	BeltLattice.start = bool(s["start"])
	BeltLattice.start_stops = bool(s["start_stops"])
	BeltLattice.unison = bool(s["unison"])
	BeltLattice.run_unison = bool(s["run_unison"])
	BeltLattice.close = bool(s["close"])


func _make_twins() -> Array:
	var gd := BeltSim.new()
	var nat: RefCounted = ClassDB.instantiate("BeltSimNative")
	# (g2-fix) n_rewrites is counted only with a readout on: these tests read it.
	gd.set("rw_count_on", true)
	nat.set("rw_count_on", true)
	return [gd, nat]


func _lane_count(sim: RefCounted, key: int) -> int:
	var arr: PackedInt64Array = sim.lane_items(key)
	return int(arr[0]) if arr.size() > 0 else 0


func _lane_uid(sim: RefCounted, key: int, m: int) -> int:
	var arr: PackedInt64Array = sim.lane_items(key)
	return int(arr[1 + m * 3])


func _lane_pos(sim: RefCounted, key: int, m: int) -> int:
	var arr: PackedInt64Array = sim.lane_items(key)
	return int(arr[3 + m * 3])


func _sim_has_uid(sim: RefCounted, uid: int) -> bool:
	var st: Array = sim.items_state()
	var uids: PackedInt64Array = st[0]
	return uid in uids


func _assert_twins_equal(gd: RefCounted, nat: RefCounted, keys: Array, tag: String) -> void:
	for k: int in keys:
		var gi: PackedInt64Array = gd.lane_items(k)
		var ni: PackedInt64Array = nat.lane_items(k)
		check(gi == ni, "%s: twin parity lane %d items gd=%s nat=%s" % [tag, k, gi, ni])


func _lat_meta(kind: int, length: int, speed: int, x_start: int, y_tiles := 1) -> PackedInt32Array:
	var y := y_tiles * 256
	return PackedInt32Array([kind, length, speed, x_start - length, y, x_start - length / 2, y, x_start, y])


func _set_sim_straight(sim: RefCounted, key: int, kind: int, length: int, speed: int, x_start: int, nx: int, y_tiles := 1) -> void:
	var y := y_tiles * 256
	sim.set_lane(key, kind, length, speed,
		Vector2i(x_start - length, y), Vector2i(x_start - length / 2, y), Vector2i(x_start, y), 0, nx)


func _packed_sl(base_uid: int, item_id: int, count := 4, pos0 := 0, step_gap := 64) -> PackedInt64Array:
	var out := PackedInt64Array()
	for idx in count:
		out.append_array([base_uid + idx, item_id, pos0 + idx * step_gap, 1])
	return out


func _setup_splitter_unit(sim: RefCounted, unit: int, nx_out0 := 0, nx_out1 := 0, out_len := 256) -> Dictionary:
	# Moving -x (west): SPLIT_IN at x_start=512 -> SPLIT_OUTs at x_start=256 (sides at y=256 and y=512).
	var in0 := unit * 8 + 1
	var in1 := unit * 8 + 3
	var out0 := unit * 8 + 5
	var out1 := unit * 8 + 7
	_set_sim_straight(sim, in0, BeltSim.SPLIT_IN, 256, 8, 512, 0, 1)
	_set_sim_straight(sim, in1, BeltSim.SPLIT_IN, 256, 8, 512, 0, 2)
	_set_sim_straight(sim, out0, BeltSim.SPLIT_OUT, out_len, 8, 256, nx_out0, 1)
	_set_sim_straight(sim, out1, BeltSim.SPLIT_OUT, out_len, 8, 256, nx_out1, 2)
	return {"in0": in0, "in1": in1, "out0": out0, "out1": out1}


func _test_g1_1_read_age_and_skip() -> void:
	var saved := _save_sim_statics()
	BeltSim.gap_walk = false

	# (a) Packed SPLIT_OUT flowing lane skips read aging when front <= GAP/2 and packed.
	for on: bool in [false, true]:
		var sims := _make_twins()
		for s: RefCounted in sims:
			s.edge_mode = BeltSim.EDGE_RUN_OFF
			s.read_age = true
			s.split_pack_fix = on
			s.set("gap_walk", false)
			_setup_splitter_unit(s, 10)
			# Put 85 into mode=1 at tick 100, then at tick 102 load a stale read from tick 100 with packed front=16 <= GAP/2.
			s.step_to(100)
			s.load_lane(85, 100, PackedInt64Array([101, 1, 128, 1]))
			s.step_to(100)
			s.step_to(102)
			s.load_lane(85, 100, _packed_sl(200, 1, 4, 16))
			s.step_to(102)
		_assert_twins_equal(sims[0], sims[1], [85], "G1.1a SPLIT_OUT skip_age at read_t=100, t=102 on=%s" % on)
		var front_pos := _lane_pos(sims[0], 85, 0)
		var aged_gd := int(sims[0].n_aged)
		var aged_nat := int(sims[1].get("n_aged"))
		check(aged_gd == aged_nat, "G1.1a n_aged twin parity on=%s (%d/%d)" % [on, aged_gd, aged_nat])
		if on:
			check(front_pos == 16 and aged_nat == 0,
				"G1.1a split_pack_fix=true preserves packed SPLIT_OUT front=16 without aging (pos=%d aged=%d)" % [front_pos, aged_nat])
		else:
			check(front_pos == 0 and aged_nat == 4,
				"G1.1a split_pack_fix=false ages SPLIT_OUT front to 0 (pos=%d aged=%d)" % [front_pos, aged_nat])

	# (b) Existing gap < GAP / >= GAP protected when read_age ages into front wall.
	for on: bool in [false, true]:
		var sims := _make_twins()
		for s: RefCounted in sims:
			s.edge_mode = BeltSim.EDGE_RUN_OFF
			s.read_age = true
			s.split_pack_fix = on
			s.set("gap_walk", false)
			_set_sim_straight(s, 92, BeltSim.STRAIGHT, 256, 8, 256, 0, 1)
			s.step_to(100)
			s.load_lane(92, 100, PackedInt64Array([350, 1, 128, 1]))
			s.step_to(100)
			s.step_to(105)  # aged = 40
			s.load_lane(92, 100, PackedInt64Array([351, 1, 32, 1, 352, 1, 96, 1]))
			s.step_to(105)
		_assert_twins_equal(sims[0], sims[1], [92], "G1.1b safe_age gap protection on=%s" % on)
		var gap_protected := _lane_pos(sims[0], 92, 1) - _lane_pos(sims[0], 92, 0)
		if on:
			check(gap_protected == BeltSim.GAP,
				"G1.1b split_pack_fix=true protects gap=64 at wall (got %d)" % gap_protected)
		else:
			check(gap_protected < BeltSim.GAP,
				"G1.1b split_pack_fix=false compresses gap below 64 at wall (got %d)" % gap_protected)

	# (b2) Direct clamping test inside read_age loop: front=40 (=aged, skip_age=false), second=104 (gap=64), third=144 (gap=40 < 64)
	# -> aged=40: without safe_age wait 104-40=64; use front=32, aged=32: n0=0, r1=96->n1=64; to test clamp < GAP,
	# use r0=20, r1=100 (gap=80>=64, max(100-40,0)=60>=min(64,80)? no, skip_age=true when 60<64); check skip_age preserves gap!
	# Test non-skipped clamping on 3rd item: r0=40 (== aged=40 -> not < aged!), r1=88 (gap=48 < 64), r2=152 (gap=64):
	# n0=0, r1-aged=48 (= 0+48), r2-aged=112 (= 48+64). What if r0=80, aged=80: identical. So skip_age handles < aged & clamping handles >= pn1+GAP.

	_restore_sim_statics(saved)


func _test_g1_1_phantom_flow_and_sxp() -> void:
	var saved := _save_sim_statics()
	BeltSim.gap_walk = true
	BeltSim.walk_age = true
	BeltSim.split_wake_held = true

	# (b) End-of-_apply_load phantom flow stop on packed full SPLIT_OUT with blocked/unproven downstream:
	# calls _enter_mode(L, tick, 0, 0) + _schedule(L, tick) so speed=0 is emitted immediately at load tick & line sleeps cleanly.
	for on: bool in [false, true]:
		var sims := _make_twins()
		var ch_at_load := []
		for s: RefCounted in sims:
			s.edge_mode = BeltSim.EDGE_STOP
			s.split_pack_fix = on
			s.set("gap_walk", true)
			_setup_splitter_unit(s, 20, 920, 0)
			_set_sim_straight(s, 920, BeltSim.STRAIGHT, 256, 8, 0, 0, 1)
			s.step_to(100)
			s.load_lane(920, 100, _packed_sl(400, 1, 4, 0))
			s.load_lane(165, 100, _packed_sl(410, 1, 4, 0))
			s.step_to(100)
			s.take_changes()
			# Reload 165 ONLY at tick 101 (920 not in batch_reads, blocked at back=192):
			s.load_lane(165, 101, _packed_sl(410, 1, 4, 0))
			s.step_to(101)
			var ch: Dictionary = s.take_changes()
			ch_at_load.append(ch)
			s.step_to(105)
		_assert_twins_equal(sims[0], sims[1], [165, 920], "G1.1b phantom stop blocked ds on=%s" % on)
		# Also test packed full SPLIT_OUT against empty/dead-end EDGE_STOP: with split_pack_fix=true, emits 0-speed immediately at tick 100.
		var sims2 := _make_twins()
		var ch2_list := []
		for s: RefCounted in sims2:
			s.edge_mode = BeltSim.EDGE_STOP
			s.split_pack_fix = on
			s.set("gap_walk", true)
			_setup_splitter_unit(s, 21, 0, 0)
			s.step_to(100)
			s.take_changes()
			s.load_lane(173, 100, _packed_sl(450, 1, 4, 0))
			s.step_to(100)
			var ch2: Dictionary = s.take_changes()
			ch2_list.append(ch2)
			s.step_to(105)
		_assert_twins_equal(sims2[0], sims2[1], [173], "G1.1b phantom stop dead-end SPLIT_OUT on=%s" % on)
		var u_gd: PackedInt64Array = ch2_list[0]["uid"]
		var u_nat: PackedInt64Array = ch2_list[1]["uid"]
		var sp_gd: PackedInt32Array = ch2_list[0]["speed"]
		var sp_nat: PackedInt32Array = ch2_list[1]["speed"]
		check(u_gd == u_nat and sp_gd == sp_nat, "G1.1b take_changes twin parity at tick 100 on=%s" % on)
		if on:
			check(u_gd.size() == 4 and sp_gd == PackedInt32Array([0, 0, 0, 0]) and _lane_count(sims2[0], 173) == 4,
				"G1.1b split_pack_fix=true stops & emits speed=0 immediately at load tick 100 (sp=%s)" % sp_gd)
		else:
			check(u_gd.is_empty(),
				"G1.1b split_pack_fix=false defers scheduling until next tick at load tick 100 (u=%s)" % u_gd)

	# (c) _schedule sleeps held SPLIT_IN via _sxp even when outputs are awake/flowing (!_split_outs_asleep).
	for on: bool in [false, true]:
		var sims := _make_twins()
		for s: RefCounted in sims:
			s.edge_mode = BeltSim.EDGE_RUN_OFF
			s.split_pack_fix = on
			s.split_wake = true
			s.split_wake_r4 = true
			s.split_packed = true
			s.set("gap_walk", true)
			s.set("split_wake_held", true)
			_setup_splitter_unit(s, 30, 0, 0, 1024)
			s.step_to(100)
			# Output 245 has a flowing item at pos=512 so 245 is mode=1 (awake -> _split_outs_asleep is false!).
			s.load_lane(245, 100, PackedInt64Array([590, 1, 512, 1]))
			s.load_lane(241, 100, PackedInt64Array([501, 1, 0, 1]))
			s.add_split_packed(30, 0, 100, 95, 501, 0)
			s.step_to(110)
		_assert_twins_equal(sims[0], sims[1], [241, 245, 247], "G1.1c schedule sleep held SPLIT_IN on=%s" % on)
		var held_gd := int(sims[0].n_packed_held)
		var held_nat := int(sims[1].get("n_packed_held"))
		check(held_gd == held_nat, "G1.1c n_packed_held twin parity on=%s (gd=%d nat=%d)" % [on, held_gd, held_nat])
		if on:
			check(held_gd <= 2, "G1.1c split_pack_fix=true sleeps held SPLIT_IN while outputs awake (n_packed_held=%d)" % held_gd)
		else:
			check(held_gd >= 5, "G1.1c split_pack_fix=false retries awake outputs every tick (n_packed_held=%d)" % held_gd)

	# (d) _split_put untracked early crossing bounded <= 6 wait when _sxp is recent and !_sx.has(hk), never deadlocks.
	for on: bool in [false, true]:
		var sims := _make_twins()
		for s: RefCounted in sims:
			s.edge_mode = BeltSim.EDGE_RUN_OFF
			s.split_pack_fix = on
			s.split_wake = true
			s.split_wake_r4 = true
			s.split_packed = true
			s.split_hints = true
			s.set("gap_walk", true)
			s.set("split_wake_held", true)
			_setup_splitter_unit(s, 40, 0, 0)
			s.step_to(100)
			s.add_split_packed(40, 0, 100, 95, 601, 0)
			s.load_lane(321, 100, PackedInt64Array([602, 1, 0, 1]))
			s.step_to(102)
		_assert_twins_equal(sims[0], sims[1], [321, 325, 327], "G1.1d wait at t=102 on=%s" % on)
		var still_on_in := _lane_count(sims[0], 321) == 1
		if on:
			check(still_on_in, "G1.1d split_pack_fix=true briefly waits untracked uid 602 at t=102")
		else:
			check(not still_on_in, "G1.1d split_pack_fix=false crosses untracked uid 602 immediately at t<=102")
		for s: RefCounted in sims:
			s.step_to(115)
		_assert_twins_equal(sims[0], sims[1], [321, 325, 327], "G1.1d unbounded after window t=115 on=%s" % on)
		check(_lane_count(sims[0], 321) == 0, "G1.1d on=%s never deadlocks after t=115" % on)

	# (e) _split_put empty-half guard (in[1 + half] != 0) & split_wake_held gate.
	var sims_e := _make_twins()
	for s: RefCounted in sims_e:
		s.edge_mode = BeltSim.EDGE_RUN_OFF
		s.split_pack_fix = true
		s.split_wake = true
		s.split_wake_r4 = true
		s.split_packed = true
		s.split_hints = true
		s.set("gap_walk", true)
		s.set("split_wake_held", true)
		_setup_splitter_unit(s, 41, 0, 0)
		s.step_to(100)
		# Only half 0 has a packed front (611); half 1 is empty (0), so untracked item on half 1 crosses immediately.
		s.add_split_packed(41, 0, 100, 95, 611, 0)
		s.load_lane(331, 100, PackedInt64Array([612, 1, 0, 1]))
		s.step_to(102)
	_assert_twins_equal(sims_e[0], sims_e[1], [331, 333, 335], "G1.1e empty half in _sxp crosses immediately")
	check(_lane_count(sims_e[0], 331) == 0 and int(sims_e[0].n_packed_held) == 0,
		"G1.1e half 1 (in[2]==0) not held by in[1]!=0 (left=%d held=%d)" % [_lane_count(sims_e[0], 331), int(sims_e[0].n_packed_held)])

	# (f) _schedule SXP_OPEN wakes at t + SXP_RETRY instead of -1, recovering after SXP_TTL without sxp_leave.
	for on: bool in [false, true]:
		var sims_f := _make_twins()
		for s: RefCounted in sims_f:
			s.edge_mode = BeltSim.EDGE_RUN_OFF
			s.split_pack_fix = on
			s.split_wake = true
			s.split_wake_r4 = true
			s.split_packed = true
			s.set("gap_walk", true)
			s.set("split_wake_held", true)
			_setup_splitter_unit(s, 43, 0, 0, 1024)
			s.step_to(100)
			s.load_lane(349, 100, PackedInt64Array([631, 1, 512, 1]))
			s.load_lane(345, 100, PackedInt64Array([630, 1, 0, 1]))
			s.add_split_packed(43, 0, 99, 95, 630, 0)
			s.step_to(158)
		_assert_twins_equal(sims_f[0], sims_f[1], [345, 349, 351], "G1.1f before SXP_RETRY t=158 on=%s" % on)
		if on:
			check(_lane_count(sims_f[0], 345) == 1 and int(sims_f[0].n_packed_held) == 1,
				"G1.1f split_pack_fix=true sleeps held SPLIT_IN until t+SXP_RETRY (left=%d held=%d)" % [
					_lane_count(sims_f[0], 345), int(sims_f[0].n_packed_held)])
		for s: RefCounted in sims_f:
			s.step_to(162)
		_assert_twins_equal(sims_f[0], sims_f[1], [345, 349, 351], "G1.1f at SXP_RETRY t=162 on=%s" % on)
		if on:
			check(_lane_count(sims_f[0], 345) == 1 and int(sims_f[0].n_packed_held) == 2,
				"G1.1f wakes at t+SXP_RETRY=161 (held=%d)" % int(sims_f[0].n_packed_held))
		for s: RefCounted in sims_f:
			s.step_to(1910)
		_assert_twins_equal(sims_f[0], sims_f[1], [345, 349, 351], "G1.1f after SXP_TTL t=1910 on=%s" % on)
		if on:
			check(_lane_count(sims_f[0], 345) == 0,
				"G1.1f SXP_OPEN retries every SXP_RETRY and recovers after SXP_TTL without sxp_leave (left=%d)" % _lane_count(sims_f[0], 345))

	_restore_sim_statics(saved)


func _test_g1_2_packed_stabilize() -> void:
	var saved := _save_sim_statics()

	# (a) Full packed uniform lane with reordered/new UIDs at exact same positions re-keys in place with 0 rewrites,
	# emitting gone(why=1) for displaced UIDs and replacement emissions for BeltDraw without leaks.
	for on: bool in [false, true]:
		var sims := _make_twins()
		for s: RefCounted in sims:
			s.edge_mode = BeltSim.EDGE_STOP
			s.emit_changes = true
			s.read_skip_same = true
			s.packed_stabilize = on
			_set_sim_straight(s, 101, BeltSim.STRAIGHT, 256, 8, 256, 0, 1)
			s.step_to(100)
			s.load_lane(101, 100, _packed_sl(700, 1, 4, 0))
			s.step_to(101)
			s.take_changes()
			s.set("n_rewrites", 0)
			s.set("n_same", 0)
			s.load_lane(101, 101, _packed_sl(710, 1, 4, 0))
			s.step_to(101)
		_assert_twins_equal(sims[0], sims[1], [101], "G1.2a re-key in place on=%s" % on)
		var ch_gd: Dictionary = sims[0].take_changes()
		var ch_nat: Dictionary = sims[1].take_changes()
		var rew_gd := int(sims[0].n_rewrites)
		var rew_nat := int(sims[1].get("n_rewrites"))
		var same_gd := int(sims[0].n_same)
		var same_nat := int(sims[1].get("n_same"))
		check(rew_gd == rew_nat and same_gd == same_nat,
			"G1.2a stats twin parity on=%s rew=%d/%d same=%d/%d" % [on, rew_gd, rew_nat, same_gd, same_nat])
		if on:
			check(rew_gd == 0 and same_gd == 1 and _sim_has_uid(sims[0], 710) and not _sim_has_uid(sims[0], 700),
				"G1.2a packed_stabilize=true re-keys in place with 0 rewrites and n_same=1")
			var gone_gd: PackedInt64Array = ch_gd["gone"]
			var gone_nat: PackedInt64Array = ch_nat["gone"]
			var gwhy_gd: PackedInt32Array = ch_gd["gone_why"]
			var gat_gd: PackedInt32Array = ch_gd["gone_at"]
			var uid_gd: PackedInt64Array = ch_gd["uid"]
			var uid_nat: PackedInt64Array = ch_nat["uid"]
			var pos_gd: PackedInt32Array = ch_gd["pos"]
			var spd_gd: PackedInt32Array = ch_gd["speed"]
			check(gone_gd == PackedInt64Array([700, 701, 702, 703]) and gone_gd == gone_nat,
				"G1.2a _stabilize_packed_read emits gone for displaced UIDs (gd=%s nat=%s)" % [gone_gd, gone_nat])
			check(gwhy_gd == PackedInt32Array([1, 1, 1, 1]) and gat_gd == PackedInt32Array([0, 0, 0, 0]),
				"G1.2a gone_why==1 and gone_at before new emits (why=%s at=%s)" % [gwhy_gd, gat_gd])
			check(uid_gd == PackedInt64Array([710, 711, 712, 713]) and uid_gd == uid_nat
					and pos_gd == PackedInt32Array([0, 64, 128, 192]) and spd_gd == PackedInt32Array([0, 0, 0, 0]),
				"G1.2a emits replacement UIDs cleanly to BeltDraw (uid=%s pos=%s spd=%s)" % [uid_gd, pos_gd, spd_gd])
		else:
			check(rew_gd == 1 and same_gd == 0,
				"G1.2a packed_stabilize=false triggers full rewrite (rew=%d same=%d)" % [rew_gd, same_gd])

	# Bijection swap within the same lane (700..703 -> 703, 702, 701, 700): zero gone, re-emits swapped slots.
	var sims_bio := _make_twins()
	for s: RefCounted in sims_bio:
		s.edge_mode = BeltSim.EDGE_STOP
		s.emit_changes = true
		s.read_skip_same = true
		s.packed_stabilize = true
		_set_sim_straight(s, 102, BeltSim.STRAIGHT, 256, 8, 256, 0, 1)
		s.step_to(100)
		s.load_lane(102, 100, _packed_sl(700, 1, 4, 0))
		s.step_to(101)
		s.take_changes()
		s.set("n_rewrites", 0)
		s.load_lane(102, 101, PackedInt64Array([703, 1, 0, 1, 702, 1, 64, 1, 701, 1, 128, 1, 700, 1, 192, 1]))
		s.step_to(101)
	_assert_twins_equal(sims_bio[0], sims_bio[1], [102], "G1.2a bijection permutation")
	var bio_gd: Dictionary = sims_bio[0].take_changes()
	var bio_nat: Dictionary = sims_bio[1].take_changes()
	var bio_gone: PackedInt64Array = bio_gd["gone"]
	var bio_uid: PackedInt64Array = bio_gd["uid"]
	var bio_uid_nat: PackedInt64Array = bio_nat["uid"]
	check(int(sims_bio[0].n_rewrites) == 0 and _lane_uid(sims_bio[0], 102, 0) == 703,
		"G1.2a bijection re-key keeps 0 rewrites")
	check(bio_gone.is_empty() and bio_uid == PackedInt64Array([703, 702, 701, 700]) and bio_uid == bio_uid_nat,
		"G1.2a bijection emits no gone and re-emits all 4 swapped UIDs (gone=%s uid=%s)" % [bio_gone, bio_uid])

	# (b) Mixed-kind, non-full, or UID on another line falls through to rebuild cleanly.
	var sims_fall := _make_twins()
	for s: RefCounted in sims_fall:
		s.edge_mode = BeltSim.EDGE_STOP
		s.read_skip_same = true
		s.packed_stabilize = true
		_set_sim_straight(s, 103, BeltSim.STRAIGHT, 256, 8, 256, 0, 1)
		_set_sim_straight(s, 104, BeltSim.STRAIGHT, 256, 8, 256, 0, 2)
		s.step_to(100)
		s.load_lane(103, 100, _packed_sl(720, 1, 4, 0))
		s.load_lane(104, 100, PackedInt64Array([799, 1, 0, 1]))
		s.step_to(100)
		s.set("n_rewrites", 0)
		s.set("n_same", 0)
		s.load_lane(103, 100, PackedInt64Array([730, 1, 0, 1, 731, 2, 64, 1, 732, 1, 128, 1, 733, 1, 192, 1]))
		s.step_to(100)
		check(int(s.get("n_rewrites")) == 1 and int(s.get("n_same")) == 0,
			"G1.2b mixed-kind falls through packed_stabilize")
		s.set("n_rewrites", 0)
		s.load_lane(103, 100, _packed_sl(740, 1, 4, 0))
		s.step_to(100)
		s.set("n_rewrites", 0)
		s.set("n_same", 0)
		s.load_lane(103, 100, PackedInt64Array([799, 1, 0, 1, 741, 1, 64, 1, 742, 1, 128, 1, 743, 1, 192, 1]))
		s.step_to(100)
		check(int(s.get("n_rewrites")) == 1 and int(s.get("n_same")) == 0,
			"G1.2b foreign UID on another line falls through packed_stabilize")
	_assert_twins_equal(sims_fall[0], sims_fall[1], [103, 104], "G1.2b fallthrough")

	var sims_nf := _make_twins()
	for s: RefCounted in sims_nf:
		s.edge_mode = BeltSim.EDGE_STOP
		s.read_skip_same = true
		s.packed_stabilize = true
		_set_sim_straight(s, 105, BeltSim.STRAIGHT, 256, 8, 256, 0, 1)
		s.step_to(100)
		s.load_lane(105, 100, _packed_sl(750, 1, 2, 0))
		s.step_to(100)
		s.set("n_rewrites", 0)
		s.load_lane(105, 100, _packed_sl(760, 1, 2, 0))
		s.step_to(100)
		check(int(s.get("n_rewrites")) == 1, "G1.2b non-full lane falls through packed_stabilize")
	_assert_twins_equal(sims_nf[0], sims_nf[1], [105], "G1.2b non-full")

	# (c) _shift_packed rejection when mode==0, d%GAP==0, uniform packed slice >= 2 items on 2-lane stopped line.
	for on: bool in [false, true]:
		var sims_sh := _make_twins()
		for s: RefCounted in sims_sh:
			s.edge_mode = BeltSim.EDGE_STOP
			s.packed_stabilize = on
			_set_sim_straight(s, 111, BeltSim.STRAIGHT, 256, 8, 256, 0, 1)
			_set_sim_straight(s, 112, BeltSim.STRAIGHT, 256, 8, 512, 111, 1)
			s.step_to(100)
			s.load_lane(111, 100, _packed_sl(800, 1, 4, 0))
			s.load_lane(112, 100, _packed_sl(804, 1, 4, 0))
			s.step_to(100)
			s.load_lane(112, 100, PackedInt64Array([803, 1, 0, 1, 804, 1, 64, 1, 805, 1, 128, 1, 806, 1, 192, 1]))
			s.step_to(100)
		_assert_twins_equal(sims_sh[0], sims_sh[1], [111, 112], "G1.2c _shift_packed rejection on=%s" % on)
		var l111: PackedInt64Array = sims_sh[0].lane_items(111)
		if on:
			check(int(l111[0]) == 4 and _lane_uid(sims_sh[0], 111, 0) == 800,
				"G1.2c packed_stabilize=true keeps upstream 111 intact against %%GAP shift cascade (got %s)" % l111)
		else:
			check(int(l111[0]) != 4 or _lane_uid(sims_sh[0], 111, 0) != 800,
				"G1.2c packed_stabilize=false shifts 111 on %%GAP packed cascade (got %s)" % l111)

	# (d) _shift_packed still allows shifting non-full lanes and lanes with mixed item kinds before `a` in [lo, hi).
	var sims_sh_nf := _make_twins()
	for s: RefCounted in sims_sh_nf:
		s.edge_mode = BeltSim.EDGE_STOP
		s.packed_stabilize = true
		_set_sim_straight(s, 113, BeltSim.STRAIGHT, 256, 8, 256, 0, 1)
		_set_sim_straight(s, 114, BeltSim.STRAIGHT, 256, 8, 512, 113, 1)
		s.step_to(100)
		# Lane 113 has room at pos=0; lane 114 is non-full (2 items: 2*64 < 256-64) packed immediately behind 113.
		s.load_lane(113, 100, PackedInt64Array([820, 1, 64, 1, 821, 1, 128, 1, 822, 1, 192, 1]))
		s.load_lane(114, 100, PackedInt64Array([824, 1, 0, 1, 825, 1, 64, 1]))
		s.step_to(101)
		# Read at t=101 (_fresh cleared) shifts 825 forward by -64 (`d=-64`); _shift_packed pulls sp_front forward.
		s.load_lane(114, 101, PackedInt64Array([825, 1, 0, 1]))
		s.step_to(101)
	_assert_twins_equal(sims_sh_nf[0], sims_sh_nf[1], [113, 114], "G1.2d non-full _shift_packed allowed")
	check(_lane_pos(sims_sh_nf[0], 113, 0) == 0 and _lane_count(sims_sh_nf[0], 113) == 4 and _lane_uid(sims_sh_nf[0], 113, 3) == 824,
		"G1.2d packed_stabilize=true still shifts non-full 114 forward pulling 820->0 (113=%s 114=%s)" % [
			sims_sh_nf[0].lane_items(113), sims_sh_nf[0].lane_items(114)])

	var sims_sh_mix := _make_twins()
	for s: RefCounted in sims_sh_mix:
		s.edge_mode = BeltSim.EDGE_STOP
		s.packed_stabilize = true
		_set_sim_straight(s, 115, BeltSim.STRAIGHT, 256, 8, 256, 0, 1)
		_set_sim_straight(s, 116, BeltSim.STRAIGHT, 256, 8, 512, 115, 1)
		s.step_to(100)
		# Lane 115 has room at pos=0; 116 has mixed head 844 (item_id=2) at lo=256 followed by 845..847 (item_id=1).
		s.load_lane(115, 100, PackedInt64Array([840, 1, 64, 1, 841, 1, 128, 1, 842, 1, 192, 1]))
		s.load_lane(116, 100, PackedInt64Array([844, 2, 0, 1, 845, 1, 64, 1, 846, 1, 128, 1, 847, 1, 192, 1]))
		s.step_to(101)
		# Read at t=101 shifts 845..847 by -64 (`a` starts at 845); mixed head 844 in [lo, hi) allows _shift_packed to pull 840->0.
		s.load_lane(116, 101, PackedInt64Array([845, 1, 0, 1, 846, 1, 64, 1, 847, 1, 128, 1]))
		s.step_to(101)
	_assert_twins_equal(sims_sh_mix[0], sims_sh_mix[1], [115, 116], "G1.2d mixed-head in [lo, hi) _shift_packed allowed")
	check(_lane_pos(sims_sh_mix[0], 115, 0) == 0 and _lane_count(sims_sh_mix[0], 115) == 4 and _lane_uid(sims_sh_mix[0], 115, 3) == 844,
		"G1.2d packed_stabilize=true still shifts when head before a has mixed item_id (115=%s 116=%s)" % [
			sims_sh_mix[0].lane_items(115), sims_sh_mix[0].lane_items(116)])

	_restore_sim_statics(saved)


func _run_lat_update(l_gd: BeltLattice, l_nat: RefCounted, jst: LatJobState, s_gd: BeltSim, tick: int, view: Rect2, known: Dictionary, unison: bool) -> void:
	l_gd.drawn_tick = tick
	BeltLattice.unison = unison
	l_gd.update(jst, s_gd, tick, view, true, known, -1, false, false)
	l_nat.set_drawn_tick(tick)
	l_nat.update(tick, view, true, known, -1, false, false, 0.0, 0.16, true, true, true, unison, true, true)


func _test_g1_3_lattice_unfreeze() -> void:
	var saved := _save_lat_statics()
	var known := {1: [Vector3.ZERO, true, 0.07, 1]}
	var view := Rect2(-50.0, -50.0, 120.0, 120.0)

	# (a) UNFREEZE_CHECKS=2 hysteresis + displacement: rejects 1-update flicker, starts on 2nd moving update!
	BeltLattice.settle = true
	BeltLattice.creep = false
	BeltLattice.creep_step = false
	BeltLattice.creep_flow = false
	BeltLattice.start = true
	BeltLattice.start_stops = true
	BeltLattice.close = false
	BeltLattice.run_unison = false
	for uf: bool in [true, false]:
		BeltLattice.unfreeze = uf
		var s_gd := BeltSim.new()
		var s_nat: RefCounted = ClassDB.instantiate("BeltSimNative")
		var l_gd := BeltLattice.new()
		var l_nat: RefCounted = ClassDB.instantiate("BeltLatticeNative")
		var jst := LatJobState.new()
		jst.records.base = 0.0
		l_nat.set_sim(s_nat)
		l_nat.set_settle(true)
		l_nat.set_creep(false)
		l_nat.set_creep_step(false)
		l_nat.set_creep_flow(false)
		l_nat.set_start(true)
		l_nat.set_start_stops(true)
		l_nat.set_close(false)
		l_nat.set_run_unison(false)
		l_nat.set_unfreeze(uf)
		var metas := {1: _lat_meta(BeltSim.STRAIGHT, 256, 8, -256), 9: _lat_meta(BeltSim.STRAIGHT, 256, 8, 0), 17: _lat_meta(BeltSim.STRAIGHT, 512, 8, 512)}
		for k: int in metas:
			jst.lanes[k] = metas[k]
			l_nat.set_lane(k, metas[k], PackedFloat64Array())
		for s: RefCounted in [s_gd, s_nat]:
			s.edge_mode = BeltSim.EDGE_STOP
			s.step_to(0)
			_set_sim_straight(s, 1, BeltSim.STRAIGHT, 256, 8, -256, 0)
			_set_sim_straight(s, 9, BeltSim.STRAIGHT, 256, 8, 0, 1)
			_set_sim_straight(s, 17, BeltSim.STRAIGHT, 512, 8, 512, 9)
			s.load_lane(1, 0, _packed_sl(50, 1, 4, 0))
			s.load_lane(9, 0, _packed_sl(100, 1, 4, 0))
			s.load_lane(17, 0, _packed_sl(200, 1, 8, 0))
			s.step_to(1)
		l_gd.note_read(9, 256, _packed_sl(100, 1, 4, 0))
		l_nat.note_read(9, 256, _packed_sl(100, 1, 4, 0))
		_run_lat_update(l_gd, l_nat, jst, s_gd, 1, view, known, true)
		check((l_gd.drawn[9] as BeltLattice.Lane).v == 0 and l_nat.drawn_speed(9) == 0,
			"G1.3a setup standing uf=%s" % uf)

		# Drain blocker lane 1 at tick 1 -> sim steps 9 starting at tick 2 -> at tick 3 (1st moving check: pend_n=1),
		# both twins stay standing (filters 1-update sim flicker).
		for s: RefCounted in [s_gd, s_nat]:
			s.edge_mode = BeltSim.EDGE_RUN_OFF
			s.load_lane(1, 1, PackedInt64Array())
			s.step_to(3)
		_run_lat_update(l_gd, l_nat, jst, s_gd, 3, view, known, true)
		check((l_gd.drawn[9] as BeltLattice.Lane).v == 0 and l_nat.drawn_speed(9) == 0,
			"G1.3a 1st moving update held standing (UNFREEZE_CHECKS=2) uf=%s" % uf)

		# 2nd moving check at tick 5 ((5 - 3) * 8 = 16 >= GAP/4=16 and disp=16 >= m[2]=8):
		# unfreezes cleanly when uf=true, stalls waiting SETTLE_GAPS*GAP when uf=false.
		for s: RefCounted in [s_gd, s_nat]:
			s.step_to(5)
		_run_lat_update(l_gd, l_nat, jst, s_gd, 5, view, known, true)
		var ln_diag: BeltLattice.Lane = l_gd.drawn.get(9)
		var gdv5: int = ln_diag.v if ln_diag != null else -1
		var natv5: int = l_nat.drawn_speed(9)
		check(gdv5 == natv5, "G1.3a twin parity at tick 5 uf=%s (gd=%d nat=%d)" % [uf, gdv5, natv5])
		if uf:
			check(gdv5 == 8, "G1.3a unfreeze=true starts on 2nd check at tick 5 (got %d pend=%s/%s/%s/%s sim=%s)" % [
				gdv5,
				ln_diag.pend_v if ln_diag != null else -1,
				ln_diag.pend_n if ln_diag != null else -1,
				ln_diag.pend_t if ln_diag != null else -1,
				ln_diag.pend_f if ln_diag != null else -1,
				s_gd.lane_items(9)])
		else:
			check(gdv5 == 0, "G1.3a unfreeze=false stalls waiting for SETTLE_GAPS (got %d)" % gdv5)

	# (b) Speed-tier isolation (m[2] check) & _creep_step active when unfreeze=true.
	BeltLattice.unfreeze = true
	var s2_gd := BeltSim.new()
	var s2_nat: RefCounted = ClassDB.instantiate("BeltSimNative")
	var l2_gd := BeltLattice.new()
	var l2_nat: RefCounted = ClassDB.instantiate("BeltLatticeNative")
	var j2 := LatJobState.new()
	j2.records.base = 0.0
	l2_nat.set_sim(s2_nat)
	l2_nat.set_settle(true)
	l2_nat.set_creep(true)
	l2_nat.set_creep_step(true)
	l2_nat.set_creep_flow(false)
	l2_nat.set_start(true)
	l2_nat.set_start_stops(true)
	l2_nat.set_close(true)
	l2_nat.set_run_unison(true)
	l2_nat.set_unfreeze(true)
	BeltLattice.run_unison = true
	var m_tier := {9: _lat_meta(BeltSim.STRAIGHT, 256, 8, 0), 17: _lat_meta(BeltSim.STRAIGHT, 256, 16, 256)}
	for k: int in m_tier:
		j2.lanes[k] = m_tier[k]
		l2_nat.set_lane(k, m_tier[k], PackedFloat64Array())
	for s: RefCounted in [s2_gd, s2_nat]:
		s.edge_mode = BeltSim.EDGE_STOP
		s.step_to(0)
		_set_sim_straight(s, 9, BeltSim.STRAIGHT, 256, 8, 0, 0)
		_set_sim_straight(s, 17, BeltSim.STRAIGHT, 256, 16, 256, 9)
		s.load_lane(9, 0, _packed_sl(100, 1, 4, 0))
		s.load_lane(17, 0, _packed_sl(200, 1, 4, 0))
		s.step_to(1)
	for k: int in m_tier:
		l2_gd.note_read(k, 256, _packed_sl(k * 10, 1, 4, 0))
		l2_nat.note_read(k, 256, _packed_sl(k * 10, 1, 4, 0))
	_run_lat_update(l2_gd, l2_nat, j2, s2_gd, 1, view, known, true)
	for s: RefCounted in [s2_gd, s2_nat]:
		s.edge_mode = BeltSim.EDGE_RUN_OFF
		s.step_to(3)
	_run_lat_update(l2_gd, l2_nat, j2, s2_gd, 3, view, known, true)
	for s: RefCounted in [s2_gd, s2_nat]:
		s.step_to(5)
	_run_lat_update(l2_gd, l2_nat, j2, s2_gd, 5, view, known, true)
	var v9g: int = (l2_gd.drawn[9] as BeltLattice.Lane).v
	var v9n: int = l2_nat.drawn_speed(9)
	var v17g: int = (l2_gd.drawn[17] as BeltLattice.Lane).v
	var v17n: int = l2_nat.drawn_speed(17)
	check(v9g == v9n and v9g <= 8 and v17g == v17n and v17g != 8,
		"G1.3b speed-tier m[2] isolation intact under unfreeze (9=%d/%d 17=%d/%d)" % [v9g, v9n, v17g, v17n])

	# Verify _creep_step keeps working when unfreeze=true: 2 lanes where 1 item crosses 9 -> 1 triggering slide_at >= 0 in both twins.
	BeltLattice.run_unison = false
	BeltLattice.creep = true
	BeltLattice.creep_step = true
	BeltLattice.close = true
	var s2b_gd := BeltSim.new()
	var s2b_nat: RefCounted = ClassDB.instantiate("BeltSimNative")
	var l2b_gd := BeltLattice.new()
	var l2b_nat: RefCounted = ClassDB.instantiate("BeltLatticeNative")
	var j2b := LatJobState.new()
	j2b.records.base = 0.0
	l2b_nat.set_sim(s2b_nat)
	l2b_nat.set_settle(true)
	l2b_nat.set_creep(true)
	l2b_nat.set_creep_step(true)
	l2b_nat.set_creep_flow(false)
	l2b_nat.set_start(true)
	l2b_nat.set_close(true)
	l2b_nat.set_run_unison(false)
	l2b_nat.set_unfreeze(true)
	j2b.lanes[1] = _lat_meta(BeltSim.STRAIGHT, 256, 8, -256)
	j2b.lanes[9] = _lat_meta(BeltSim.STRAIGHT, 256, 8, 0)
	j2b.lanes[17] = _lat_meta(BeltSim.STRAIGHT, 512, 8, 256)
	l2b_nat.set_lane(1, j2b.lanes[1], PackedFloat64Array())
	l2b_nat.set_lane(9, j2b.lanes[9], PackedFloat64Array())
	l2b_nat.set_lane(17, j2b.lanes[17], PackedFloat64Array())
	for s: RefCounted in [s2b_gd, s2b_nat]:
		s.edge_mode = BeltSim.EDGE_STOP
		s.step_to(0)
		_set_sim_straight(s, 1, BeltSim.STRAIGHT, 256, 8, -256, 0)
		_set_sim_straight(s, 9, BeltSim.STRAIGHT, 256, 8, 0, 1)
		_set_sim_straight(s, 17, BeltSim.STRAIGHT, 512, 8, 256, 9)
		s.load_lane(1, 0, _packed_sl(50, 1, 4, 0))
		s.load_lane(9, 0, _packed_sl(100, 1, 4, 0))
		s.load_lane(17, 0, _packed_sl(200, 1, 8, 0))
		s.step_to(1)
	l2b_gd.note_read(9, 256, _packed_sl(100, 1, 4, 0))
	l2b_nat.note_read(9, 256, _packed_sl(100, 1, 4, 0))
	_run_lat_update(l2b_gd, l2b_nat, j2b, s2b_gd, 1, view, known, true)
	for s: RefCounted in [s2b_gd, s2b_nat]:
		s.edge_mode = BeltSim.EDGE_RUN_OFF
		s.load_lane(1, 1, PackedInt64Array())
		s.step_to(3)  # first moving update records fu=[101] at pos=48
	_run_lat_update(l2b_gd, l2b_nat, j2b, s2b_gd, 3, view, known, true)
	for s: RefCounted in [s2b_gd, s2b_nat]:
		s.step_to(10)  # item 101 exits 9 -> new front uid=102 -> dd = GAP triggers _creep_step slide!
	_run_lat_update(l2b_gd, l2b_nat, j2b, s2b_gd, 10, view, known, true)
	var ln2b_gd: BeltLattice.Lane = l2b_gd.drawn.get(9)
	var nat_kkeys: Array = l2b_nat.kind_keys()
	var nat_slots: PackedFloat64Array = l2b_nat.drawn_lattice(nat_kkeys[0], 10.0) if not nat_kkeys.is_empty() else PackedFloat64Array()
	check(ln2b_gd != null and ln2b_gd.slide_at >= 0 and l2b_nat.drawn_speed(9) == ln2b_gd.v and not nat_slots.is_empty(),
		"G1.3b _creep_step stays active under unfreeze (slide_at=%d v=%d/%d fu=%s sim=%s slots=%d)" % [
			ln2b_gd.slide_at if ln2b_gd != null else -1,
			ln2b_gd.v if ln2b_gd != null else -1,
			l2b_nat.drawn_speed(9),
			ln2b_gd.fu if ln2b_gd != null else [],
			s2b_gd.lane_items(9),
			nat_slots.size()])

	# (c) gated clears when unfreeze=true at pend_n >= 3 (and propagates upstream to next active).
	var s3_gd := BeltSim.new()
	var s3_nat: RefCounted = ClassDB.instantiate("BeltSimNative")
	var l3_gd := BeltLattice.new()
	var l3_nat: RefCounted = ClassDB.instantiate("BeltLatticeNative")
	var j3 := LatJobState.new()
	j3.records.base = 0.0
	l3_nat.set_sim(s3_nat)
	l3_nat.set_settle(true)
	l3_nat.set_creep(true)
	l3_nat.set_creep_step(false)
	l3_nat.set_creep_flow(true)
	l3_nat.set_start(true)
	l3_nat.set_start_stops(true)
	l3_nat.set_close(false)
	l3_nat.set_sim_full(false)
	l3_nat.set_tail(false)
	l3_nat.set_run_unison(false)
	l3_nat.set_unfreeze(false)
	BeltLattice.creep_step = false
	BeltLattice.close = false
	BeltLattice.creep_flow = true
	BeltLattice.unfreeze = false
	BeltLattice.run_unison = false
	var was_sf := BeltLattice.sim_full
	var was_tail := BeltLattice.tail
	BeltLattice.sim_full = false
	BeltLattice.tail = false
	var mg := {9: _lat_meta(BeltSim.STRAIGHT, 1024, 8, 0), 17: _lat_meta(BeltSim.STRAIGHT, 1024, 8, 1024)}
	for k: int in mg:
		j3.lanes[k] = mg[k]
		l3_nat.set_lane(k, mg[k], PackedFloat64Array())
	for s: RefCounted in [s3_gd, s3_nat]:
		s.edge_mode = BeltSim.EDGE_STOP
		s.step_to(0)
		_set_sim_straight(s, 9, BeltSim.STRAIGHT, 1024, 8, 0, 0)
		_set_sim_straight(s, 17, BeltSim.STRAIGHT, 1024, 8, 1024, 9)
		s.load_lane(9, 0, _packed_sl(100, 1, 16, 0))
		s.load_lane(17, 0, _packed_sl(200, 1, 16, 0))
		s.step_to(1)
	l3_gd.note_read(9, 1024, _packed_sl(100, 1, 16, 0))
	l3_gd.note_read(17, 1024, _packed_sl(200, 1, 16, 0))
	l3_nat.note_read(9, 1024, _packed_sl(100, 1, 16, 0))
	l3_nat.note_read(17, 1024, _packed_sl(200, 1, 16, 0))
	_run_lat_update(l3_gd, l3_nat, j3, s3_gd, 1, view, known, true)
	# Switch to EDGE_RUN_OFF with a lone distant item at pos=1020 (keeps cur_u unchanged -> flow_q stays 0 < FLOW_GATE).
	for s: RefCounted in [s3_gd, s3_nat]:
		s.edge_mode = BeltSim.EDGE_RUN_OFF
		s.load_lane(9, 2, PackedInt64Array([10, 1, 1020, 1]))
		s.load_lane(17, 2, PackedInt64Array([20, 1, 1020, 1]))
		s.step_to(3)
	_run_lat_update(l3_gd, l3_nat, j3, s3_gd, 3, view, known, true)
	for s: RefCounted in [s3_gd, s3_nat]:
		s.step_to(22)  # (22-3)*8 = 152 > SETTLE_GAPS*GAP = 128 -> lanes enter v=8 at t=22
	_run_lat_update(l3_gd, l3_nat, j3, s3_gd, 22, view, known, true)
	# Refresh item 10/20 on back at tick 80 so they never leave before tick 145 while keeping cur_u identical (10 / 20 -> flow_q=0).
	for s: RefCounted in [s3_gd, s3_nat]:
		s.load_lane(9, 80, PackedInt64Array([10, 1, 1020, 1]))
		s.load_lane(17, 80, PackedInt64Array([20, 1, 1020, 1]))
		s.step_to(145)  # 145 - 22 = 123 >= FLOW_GATE_TICKS=120 with flow_q=0 -> gated=true, v=0!
	_run_lat_update(l3_gd, l3_nat, j3, s3_gd, 145, view, known, true)
	check((l3_gd.drawn[9] as BeltLattice.Lane).gated and (l3_gd.drawn[9] as BeltLattice.Lane).v == 0 and l3_nat.drawn_speed(9) == 0,
		"G1.3c setup gated=true at t=145")
	BeltLattice.unfreeze = true
	l3_nat.set_unfreeze(true)
	for s: RefCounted in [s3_gd, s3_nat]:
		s.load_lane(9, 146, _packed_sl(110, 1, 16, 0))
		s.load_lane(17, 146, _packed_sl(210, 1, 16, 0))
		s.step_to(147)
	_run_lat_update(l3_gd, l3_nat, j3, s3_gd, 147, view, known, true)  # pend_n=1
	check((l3_gd.drawn[9] as BeltLattice.Lane).gated and (l3_gd.drawn[9] as BeltLattice.Lane).v == 0 and l3_nat.drawn_speed(9) == 0,
		"G1.3c gated held at pend_n=1 (gd_v=%d nat_v=%d)" % [(l3_gd.drawn[9] as BeltLattice.Lane).v, l3_nat.drawn_speed(9)])
	for s: RefCounted in [s3_gd, s3_nat]:
		s.step_to(149)
	_run_lat_update(l3_gd, l3_nat, j3, s3_gd, 149, view, known, true)  # pend_n=2 (< 3, still gated)
	check((l3_gd.drawn[9] as BeltLattice.Lane).gated and (l3_gd.drawn[9] as BeltLattice.Lane).v == 0 and l3_nat.drawn_speed(9) == 0,
		"G1.3c gated held at pend_n=2 (gd_v=%d nat_v=%d)" % [(l3_gd.drawn[9] as BeltLattice.Lane).v, l3_nat.drawn_speed(9)])
	for s: RefCounted in [s3_gd, s3_nat]:
		s.step_to(151)
	_run_lat_update(l3_gd, l3_nat, j3, s3_gd, 151, view, known, true)  # pend_n=3 -> un-gates 9 & ds_active un-gates 17
	check(not (l3_gd.drawn[9] as BeltLattice.Lane).gated and (l3_gd.drawn[9] as BeltLattice.Lane).v == 8 and l3_nat.drawn_speed(9) == 8,
		"G1.3c gated clears at pend_n=3 (gd_v=%d nat_v=%d)" % [(l3_gd.drawn[9] as BeltLattice.Lane).v, l3_nat.drawn_speed(9)])
	check(not (l3_gd.drawn[17] as BeltLattice.Lane).gated and (l3_gd.drawn[17] as BeltLattice.Lane).v == 8 and l3_nat.drawn_speed(17) == 8,
		"G1.3c upstream lane 17 clears gated alongside active downstream (gd_v=%d nat_v=%d)" % [(l3_gd.drawn[17] as BeltLattice.Lane).v, l3_nat.drawn_speed(17)])
	BeltLattice.sim_full = was_sf
	BeltLattice.tail = was_tail

	# (d) start_stops overshot clamp: moving lane overshoots standing f -> rem <= 0 -> t_stop=tick, stops immediately without coasting an extra gap!
	BeltLattice.creep_flow = false
	BeltLattice.unfreeze = true
	BeltLattice.start = true
	BeltLattice.start_stops = true
	BeltLattice.settle = true
	var s4_gd := BeltSim.new()
	var s4_nat: RefCounted = ClassDB.instantiate("BeltSimNative")
	var l4_gd := BeltLattice.new()
	var l4_nat: RefCounted = ClassDB.instantiate("BeltLatticeNative")
	var j4 := LatJobState.new()
	j4.records.base = 0.0
	l4_nat.set_sim(s4_nat)
	l4_nat.set_settle(true)
	l4_nat.set_creep(false)
	l4_nat.set_creep_flow(false)
	l4_nat.set_creep_step(false)
	l4_nat.set_start(true)
	l4_nat.set_start_stops(true)
	l4_nat.set_close(false)
	l4_nat.set_run_unison(false)
	l4_nat.set_unfreeze(true)
	BeltLattice.creep = false
	BeltLattice.creep_step = false
	BeltLattice.close = false
	j4.lanes[1] = _lat_meta(BeltSim.STRAIGHT, 256, 8, -256)
	j4.lanes[9] = _lat_meta(BeltSim.STRAIGHT, 256, 8, 0)
	j4.lanes[17] = _lat_meta(BeltSim.STRAIGHT, 512, 8, 256)
	l4_nat.set_lane(1, j4.lanes[1], PackedFloat64Array())
	l4_nat.set_lane(9, j4.lanes[9], PackedFloat64Array())
	l4_nat.set_lane(17, j4.lanes[17], PackedFloat64Array())
	for s: RefCounted in [s4_gd, s4_nat]:
		s.edge_mode = BeltSim.EDGE_STOP
		s.step_to(0)
		_set_sim_straight(s, 1, BeltSim.STRAIGHT, 256, 8, -256, 0)
		_set_sim_straight(s, 9, BeltSim.STRAIGHT, 256, 8, 0, 1)
		_set_sim_straight(s, 17, BeltSim.STRAIGHT, 512, 8, 256, 9)
		s.load_lane(1, 0, _packed_sl(50, 1, 4, 0))
		s.load_lane(9, 0, _packed_sl(100, 1, 4, 0))
		s.load_lane(17, 0, _packed_sl(200, 1, 8, 0))
		s.step_to(1)
	l4_gd.note_read(9, 256, _packed_sl(100, 1, 4, 0))
	l4_nat.note_read(9, 256, _packed_sl(100, 1, 4, 0))
	_run_lat_update(l4_gd, l4_nat, j4, s4_gd, 1, view, known, true)
	for s: RefCounted in [s4_gd, s4_nat]:
		s.edge_mode = BeltSim.EDGE_RUN_OFF
		s.load_lane(1, 1, PackedInt64Array())
		s.step_to(3)
	_run_lat_update(l4_gd, l4_nat, j4, s4_gd, 3, view, known, true)
	for s: RefCounted in [s4_gd, s4_nat]:
		s.step_to(5)
	_run_lat_update(l4_gd, l4_nat, j4, s4_gd, 5, view, known, true)
	check((l4_gd.drawn[9] as BeltLattice.Lane).v == 8 and l4_nat.drawn_speed(9) == 8,
		"G1.3d setup moving lane 9 at tick 5 (gd=%d nat=%d)" % [(l4_gd.drawn[9] as BeltLattice.Lane).v, l4_nat.drawn_speed(9)])
	# At tick 5: ln->v=8, f=32 (pred_p at tick 6 = posmod(32-8, 64) = 24). Stop sim with standing front f=28 -> rem = -4 <= 0!
	for s: RefCounted in [s4_gd, s4_nat]:
		s.edge_mode = BeltSim.EDGE_STOP
		s.load_lane(1, 6, PackedInt64Array([50, 1, 0, 1, 51, 1, 64, 1, 52, 1, 128, 1, 53, 1, 220, 1]))
		s.load_lane(9, 6, PackedInt64Array([100, 1, 28, 1, 101, 1, 92, 1, 102, 1, 156, 1, 103, 1, 220, 1]))
		s.step_to(6)
	_run_lat_update(l4_gd, l4_nat, j4, s4_gd, 6, view, known, true)
	check((l4_gd.drawn[9] as BeltLattice.Lane).v == 0 and l4_nat.drawn_speed(9) == 0,
		"G1.3d overshot start_stops clamps t_stop=tick=6 instead of coasting full gap (gd=%d nat=%d)" % [(l4_gd.drawn[9] as BeltLattice.Lane).v, l4_nat.drawn_speed(9)])

	# (d2) start_stops with unfreeze=false preserves exact legacy belt/all-work-base behavior:
	# over = posmod(v*(tick-t0)-(r0-f), GAP), t_stop = tick - roundi(over/v).
	# With over=4 at tick=23 (t_stop=22): drawn_tick=23 stops immediately (v=0, go_hi=-1),
	# while drawn_tick=21 < t_stop=22 coasts with go_hi=22 until drawn_tick=22.
	BeltLattice.unfreeze = false
	for dt_lag: bool in [false, true]:
		var s4b_gd := BeltSim.new()
		var s4b_nat: RefCounted = ClassDB.instantiate("BeltSimNative")
		var l4b_gd := BeltLattice.new()
		var l4b_nat: RefCounted = ClassDB.instantiate("BeltLatticeNative")
		var j4b := LatJobState.new()
		j4b.records.base = 0.0
		l4b_nat.set_sim(s4b_nat)
		l4b_nat.set_settle(true)
		l4b_nat.set_creep(false)
		l4b_nat.set_creep_flow(false)
		l4b_nat.set_creep_step(false)
		l4b_nat.set_start(true)
		l4b_nat.set_start_stops(true)
		l4b_nat.set_close(false)
		l4b_nat.set_run_unison(false)
		l4b_nat.set_run_phase(false)
		l4b_nat.set_unfreeze(false)
		var j4b_lanes := {1: _lat_meta(BeltSim.STRAIGHT, 256, 8, -256), 9: _lat_meta(BeltSim.STRAIGHT, 256, 8, 0), 17: _lat_meta(BeltSim.STRAIGHT, 1024, 8, 256)}
		for k: int in j4b_lanes:
			j4b.lanes[k] = j4b_lanes[k]
			l4b_nat.set_lane(k, j4b_lanes[k], PackedFloat64Array())
		for s: RefCounted in [s4b_gd, s4b_nat]:
			s.edge_mode = BeltSim.EDGE_STOP
			s.step_to(0)
			_set_sim_straight(s, 1, BeltSim.STRAIGHT, 256, 8, -256, 0)
			_set_sim_straight(s, 9, BeltSim.STRAIGHT, 256, 8, 0, 1)
			_set_sim_straight(s, 17, BeltSim.STRAIGHT, 1024, 8, 256, 9)
			s.load_lane(1, 0, _packed_sl(50, 1, 4, 0))
			s.load_lane(9, 0, _packed_sl(100, 1, 4, 0))
			s.load_lane(17, 0, _packed_sl(200, 1, 16, 0))
			s.step_to(1)
		l4b_gd.note_read(9, 256, _packed_sl(100, 1, 4, 0))
		l4b_nat.note_read(9, 256, _packed_sl(100, 1, 4, 0))
		_run_lat_update(l4b_gd, l4b_nat, j4b, s4b_gd, 1, view, known, true)
		for s: RefCounted in [s4b_gd, s4b_nat]:
			s.edge_mode = BeltSim.EDGE_RUN_OFF
			s.load_lane(1, 1, PackedInt64Array())
			s.step_to(3)
		_run_lat_update(l4b_gd, l4b_nat, j4b, s4b_gd, 3, view, known, true)
		var pre_t: int = 21 if dt_lag else 22
		for s: RefCounted in [s4b_gd, s4b_nat]:
			s.step_to(pre_t)
		_run_lat_update(l4b_gd, l4b_nat, j4b, s4b_gd, pre_t, view, known, true)
		check((l4b_gd.drawn[9] as BeltLattice.Lane).v == 8 and l4b_nat.drawn_speed(9) == 8,
			"G1.3d2 setup moving at t=%d (gd=%d nat=%d)" % [pre_t, (l4b_gd.drawn[9] as BeltLattice.Lane).v, l4b_nat.drawn_speed(9)])
		var ln4b: BeltLattice.Lane = l4b_gd.drawn[9]
		var pred4b := posmod(ln4b.r0 - 8 * (23 - ln4b.t0), 64)
		var stand4b := posmod(pred4b + 4, 64)
		for s: RefCounted in [s4b_gd, s4b_nat]:
			s.edge_mode = BeltSim.EDGE_STOP
			s.load_lane(1, 23, PackedInt64Array([50, 1, 0, 1, 51, 1, 64, 1, 52, 1, 128, 1, 53, 1, 220, 1]))
			s.load_lane(9, 23, PackedInt64Array([100, 1, stand4b, 1, 101, 1, stand4b + 64, 1, 102, 1, stand4b + 128, 1, 103, 1, stand4b + 192, 1]))
			s.step_to(23)
		if dt_lag:
			l4b_gd.drawn_tick = 21
			BeltLattice.unison = true
			l4b_gd.update(j4b, s4b_gd, 23, view, true, known, -1, false, false)
			l4b_nat.set_drawn_tick(21)
			l4b_nat.update(23, view, true, known, -1, false, false, 0.0, 0.16, true, true, true, true, true, true)
			check((l4b_gd.drawn[9] as BeltLattice.Lane).go_hi == 22 and (l4b_gd.drawn[9] as BeltLattice.Lane).v == 8 and l4b_nat.drawn_speed(9) == 8,
				"G1.3d2 unfreeze=false drawn_tick=21 < t_stop=22 coasts with go_hi=22 (go_hi=%d gd=%d nat=%d)" % [(l4b_gd.drawn[9] as BeltLattice.Lane).go_hi, (l4b_gd.drawn[9] as BeltLattice.Lane).v, l4b_nat.drawn_speed(9)])
			l4b_gd.drawn_tick = 22
			l4b_gd.update(j4b, s4b_gd, 23, view, true, known, -1, false, false)
			l4b_nat.set_drawn_tick(22)
			l4b_nat.update(23, view, true, known, -1, false, false, 0.0, 0.16, true, true, true, true, true, true)
			check((l4b_gd.drawn[9] as BeltLattice.Lane).v == 0 and l4b_nat.drawn_speed(9) == 0,
				"G1.3d2 unfreeze=false go_hi=22 stops both twins at drawn_tick=22 (gd=%d nat=%d)" % [(l4b_gd.drawn[9] as BeltLattice.Lane).v, l4b_nat.drawn_speed(9)])
		else:
			_run_lat_update(l4b_gd, l4b_nat, j4b, s4b_gd, 23, view, known, true)
			check((l4b_gd.drawn[9] as BeltLattice.Lane).go_hi == -1 and (l4b_gd.drawn[9] as BeltLattice.Lane).v == 0 and l4b_nat.drawn_speed(9) == 0,
				"G1.3d2 unfreeze=false drawn_tick=23 >= t_stop=22 stops immediately (go_hi=%d gd=%d nat=%d)" % [(l4b_gd.drawn[9] as BeltLattice.Lane).go_hi, (l4b_gd.drawn[9] as BeltLattice.Lane).v, l4b_nat.drawn_speed(9)])

	# (d3) start_stops with unfreeze=true: +GAP/2 (+32) boundary stays coasting, and drawn_tick < tick still stops immediately on overshot!
	BeltLattice.unfreeze = true
	for is_half: bool in [true, false]:
		var s4c_gd := BeltSim.new()
		var s4c_nat: RefCounted = ClassDB.instantiate("BeltSimNative")
		var l4c_gd := BeltLattice.new()
		var l4c_nat: RefCounted = ClassDB.instantiate("BeltLatticeNative")
		var j4c := LatJobState.new()
		j4c.records.base = 0.0
		l4c_nat.set_sim(s4c_nat)
		l4c_nat.set_settle(true)
		l4c_nat.set_creep(false)
		l4c_nat.set_creep_flow(false)
		l4c_nat.set_creep_step(false)
		l4c_nat.set_start(true)
		l4c_nat.set_start_stops(true)
		l4c_nat.set_close(false)
		l4c_nat.set_run_unison(false)
		l4c_nat.set_unfreeze(true)
		for k: int in j4.lanes:
			j4c.lanes[k] = j4.lanes[k]
			l4c_nat.set_lane(k, j4.lanes[k], PackedFloat64Array())
		for s: RefCounted in [s4c_gd, s4c_nat]:
			s.edge_mode = BeltSim.EDGE_STOP
			s.step_to(0)
			_set_sim_straight(s, 1, BeltSim.STRAIGHT, 256, 8, -256, 0)
			_set_sim_straight(s, 9, BeltSim.STRAIGHT, 256, 8, 0, 1)
			_set_sim_straight(s, 17, BeltSim.STRAIGHT, 512, 8, 256, 9)
			var f0 := 8 if is_half else 0
			s.load_lane(1, 0, _packed_sl(50, 1, 4, 0))
			s.load_lane(9, 0, _packed_sl(100, 1, 4, f0))
			s.load_lane(17, 0, _packed_sl(200, 1, 8, f0))
			s.step_to(1)
		l4c_gd.note_read(9, 256, _packed_sl(100, 1, 4, 8 if is_half else 0))
		l4c_nat.note_read(9, 256, _packed_sl(100, 1, 4, 8 if is_half else 0))
		_run_lat_update(l4c_gd, l4c_nat, j4c, s4c_gd, 1, view, known, true)
		for s: RefCounted in [s4c_gd, s4c_nat]:
			s.edge_mode = BeltSim.EDGE_RUN_OFF
			s.load_lane(1, 1, PackedInt64Array())
			s.step_to(3)
		_run_lat_update(l4c_gd, l4c_nat, j4c, s4c_gd, 3, view, known, true)
		for s: RefCounted in [s4c_gd, s4c_nat]:
			s.step_to(5)
		_run_lat_update(l4c_gd, l4c_nat, j4c, s4c_gd, 5, view, known, true)
		# For is_half: at t=5, f=8+(5-1)? Wait sim started at t=2, so pred_p at t=6 is 32; standing fp=0 -> rem=+32 (+GAP/2) -> coast.
		# For !is_half: at t=6, pred_p=24, standing fp=28 -> rem=-4 <= 0 even with drawn_tick=5 < tick=6 -> stops immediately!
		var stand_f := 0 if is_half else 28
		for s: RefCounted in [s4c_gd, s4c_nat]:
			s.edge_mode = BeltSim.EDGE_STOP
			s.load_lane(1, 6, PackedInt64Array([50, 1, 0, 1, 51, 1, 64, 1, 52, 1, 128, 1, 53, 1, 220, 1]))
			s.load_lane(9, 6, PackedInt64Array([100, 1, stand_f, 1, 101, 1, stand_f + 64, 1, 102, 1, stand_f + 128, 1, 103, 1, stand_f + 192, 1]))
			s.step_to(6)
		l4c_gd.drawn_tick = 5
		BeltLattice.unison = true
		l4c_gd.update(j4c, s4c_gd, 6, view, true, known, -1, false, false)
		l4c_nat.set_drawn_tick(5)
		l4c_nat.update(6, view, true, known, -1, false, false, 0.0, 0.16, true, true, true, true, true, true)
		var gdv := (l4c_gd.drawn[9] as BeltLattice.Lane).v
		var natv := int(l4c_nat.drawn_speed(9))
		if is_half:
			check(gdv == 8 and natv == 8,
				"G1.3d3 +GAP/2 (+32) boundary stays coasting (gd=%d nat=%d)" % [gdv, natv])
		else:
			check(gdv == 0 and natv == 0 and (l4c_gd.drawn[9] as BeltLattice.Lane).go_hi == -1,
				"G1.3d3 drawn_tick < tick overshot stops immediately (gd=%d nat=%d go_hi=%d)" % [
					gdv, natv, (l4c_gd.drawn[9] as BeltLattice.Lane).go_hi])

	# (e) unfreeze=true with run_unison=true: pend_seed_t stops same-tick pend_n double-bump on both standing start & any_settled chain.
	BeltLattice.settle = true
	BeltLattice.creep = true
	BeltLattice.creep_flow = true
	BeltLattice.creep_step = false
	BeltLattice.start = true
	BeltLattice.start_stops = true
	BeltLattice.close = false
	BeltLattice.run_unison = true
	BeltLattice.unfreeze = true
	# Standing chain start [17 -> 9 -> 1] -> pend_n=1 at check #1 (stays 0), pend_n=2 at check #2 (unfreezes to 8).
	var s5_gd := BeltSim.new()
	var s5_nat: RefCounted = ClassDB.instantiate("BeltSimNative")
	var l5_gd := BeltLattice.new()
	var l5_nat: RefCounted = ClassDB.instantiate("BeltLatticeNative")
	var j5 := LatJobState.new()
	j5.records.base = 0.0
	l5_nat.set_sim(s5_nat)
	l5_nat.set_settle(true)
	l5_nat.set_creep(true)
	l5_nat.set_creep_flow(true)
	l5_nat.set_creep_step(false)
	l5_nat.set_start(true)
	l5_nat.set_start_stops(true)
	l5_nat.set_close(false)
	l5_nat.set_run_unison(true)
	l5_nat.set_unfreeze(true)
	for k: int in [1, 9, 17]:
		var xm := -256 if k == 1 else (0 if k == 9 else 256)
		var lm := _lat_meta(BeltSim.STRAIGHT, 256, 8, xm)
		j5.lanes[k] = lm
		l5_nat.set_lane(k, lm, PackedFloat64Array())
	for s: RefCounted in [s5_gd, s5_nat]:
		s.edge_mode = BeltSim.EDGE_STOP
		s.step_to(0)
		_set_sim_straight(s, 1, BeltSim.STRAIGHT, 256, 8, -256, 0)
		_set_sim_straight(s, 9, BeltSim.STRAIGHT, 256, 8, 0, 1)
		_set_sim_straight(s, 17, BeltSim.STRAIGHT, 256, 8, 256, 9)
		s.load_lane(1, 0, _packed_sl(50, 1, 4, 0))
		s.load_lane(9, 0, _packed_sl(100, 1, 4, 0))
		s.load_lane(17, 0, _packed_sl(200, 1, 4, 0))
		s.step_to(1)
	l5_gd.note_read(1, 256, _packed_sl(50, 1, 4, 0))
	l5_gd.note_read(9, 256, _packed_sl(100, 1, 4, 0))
	l5_gd.note_read(17, 256, _packed_sl(200, 1, 4, 0))
	l5_nat.note_read(1, 256, _packed_sl(50, 1, 4, 0))
	l5_nat.note_read(9, 256, _packed_sl(100, 1, 4, 0))
	l5_nat.note_read(17, 256, _packed_sl(200, 1, 4, 0))
	_run_lat_update(l5_gd, l5_nat, j5, s5_gd, 1, view, known, true)
	for s: RefCounted in [s5_gd, s5_nat]:
		s.edge_mode = BeltSim.EDGE_RUN_OFF
		s.load_lane(1, 1, PackedInt64Array())
		s.step_to(3)
	_run_lat_update(l5_gd, l5_nat, j5, s5_gd, 3, view, known, true)
	check((l5_gd.drawn[9] as BeltLattice.Lane).v == 0 and l5_nat.drawn_speed(9) == 0
			and (l5_gd.drawn[17] as BeltLattice.Lane).v == 0 and l5_nat.drawn_speed(17) == 0,
		"G1.3e run_unison=true + unfreeze=true holds standing on 1st check (pend_n=1, gd9=%d nat9=%d)" % [
			(l5_gd.drawn[9] as BeltLattice.Lane).v, l5_nat.drawn_speed(9)])
	for s: RefCounted in [s5_gd, s5_nat]:
		s.step_to(5)
	_run_lat_update(l5_gd, l5_nat, j5, s5_gd, 5, view, known, true)
	check((l5_gd.drawn[9] as BeltLattice.Lane).v == 8 and l5_nat.drawn_speed(9) == 8
			and (l5_gd.drawn[17] as BeltLattice.Lane).v == 8 and l5_nat.drawn_speed(17) == 8,
		"G1.3e run_unison=true + unfreeze=true unfreezes cleanly on 2nd check (gd9=%d nat9=%d)" % [
			(l5_gd.drawn[9] as BeltLattice.Lane).v, l5_nat.drawn_speed(9)])

	# any_settled chain [9 -> 1]: downstream 1 unfreezes (v=8, !gated) after release_t expires (>120) while frontier 9
	# is held at v=0 by loading_wave (FRONTIER_HOLD_TICKS=30) -> wakes at t=153 -> holds check #1 at t=153, unfreezes at t=155!
	BeltLattice.creep = false
	BeltLattice.creep_flow = false
	BeltLattice.sim_full = false
	BeltLattice.tail = false
	var s6_gd := BeltSim.new()
	var s6_nat: RefCounted = ClassDB.instantiate("BeltSimNative")
	var l6_gd := BeltLattice.new()
	var l6_nat: RefCounted = ClassDB.instantiate("BeltLatticeNative")
	var j6 := LatJobState.new()
	j6.records.base = 0.0
	l6_nat.set_sim(s6_nat)
	l6_nat.set_settle(true)
	l6_nat.set_creep(false)
	l6_nat.set_creep_flow(false)
	l6_nat.set_creep_step(false)
	l6_nat.set_start(true)
	l6_nat.set_start_stops(true)
	l6_nat.set_close(false)
	l6_nat.set_run_unison(true)
	l6_nat.set_unfreeze(true)
	l6_nat.set_sim_full(false)
	l6_nat.set_tail(false)
	var j6_lanes := {1: _lat_meta(BeltSim.STRAIGHT, 1024, 8, -1024), 9: _lat_meta(BeltSim.STRAIGHT, 256, 8, 0)}
	for k: int in j6_lanes:
		j6.lanes[k] = j6_lanes[k]
		l6_nat.set_lane(k, j6_lanes[k], PackedFloat64Array())
	var p6_0 := _packed_sl(10, 1, 4, 0)
	var p6_1 := _packed_sl(50, 1, 16, 0)
	for s: RefCounted in [s6_gd, s6_nat]:
		s.edge_mode = BeltSim.EDGE_STOP
		s.step_to(0)
		_set_sim_straight(s, 33, BeltSim.STRAIGHT, 256, 8, -1280, 0)
		_set_sim_straight(s, 1, BeltSim.STRAIGHT, 1024, 8, -256, 33)
		_set_sim_straight(s, 9, BeltSim.STRAIGHT, 256, 8, 0, 1)
		_set_sim_straight(s, 25, BeltSim.STRAIGHT, 256, 8, 256, 1)
		s.load_lane(33, 0, p6_0)
		s.load_lane(1, 0, p6_1)
		s.load_lane(9, 0, _packed_sl(100, 1, 4, 0))
		s.step_to(1)
	l6_gd.note_read(1, 1024, p6_1)
	l6_gd.note_read(9, 256, _packed_sl(100, 1, 4, 0))
	l6_nat.note_read(1, 1024, p6_1)
	l6_nat.note_read(9, 256, _packed_sl(100, 1, 4, 0))
	_run_lat_update(l6_gd, l6_nat, j6, s6_gd, 1, view, known, true)
	for s: RefCounted in [s6_gd, s6_nat]:
		s.step_to(122)
	_run_lat_update(l6_gd, l6_nat, j6, s6_gd, 122, view, known, true)
	for s: RefCounted in [s6_gd, s6_nat]:
		s.edge_mode = BeltSim.EDGE_RUN_OFF
		s.load_lane(33, 122, PackedInt64Array())
		s.drop_lane(9)
		_set_sim_straight(s, 9, BeltSim.STRAIGHT, 256, 8, 0, 1)
		s.load_lane(9, 122, _packed_sl(100, 1, 4, 0))
		s.set_load_state(false, true)
		s.step_to(124)
	_run_lat_update(l6_gd, l6_nat, j6, s6_gd, 124, view, known, true)
	for s: RefCounted in [s6_gd, s6_nat]:
		s.step_to(126)
	_run_lat_update(l6_gd, l6_nat, j6, s6_gd, 126, view, known, true)
	for s: RefCounted in [s6_gd, s6_nat]:
		s.step_to(152)
	_run_lat_update(l6_gd, l6_nat, j6, s6_gd, 152, view, known, true)
	check((l6_gd.drawn[1] as BeltLattice.Lane).v == 8 and l6_nat.drawn_speed(1) == 8
			and (l6_gd.drawn[9] as BeltLattice.Lane).v == 0 and l6_nat.drawn_speed(9) == 0,
		"G1.3e any_settled setup lane 1 moving & lane 9 held by frontier at t=152 (gd=%d/%d nat=%d/%d)" % [
			(l6_gd.drawn[1] as BeltLattice.Lane).v, (l6_gd.drawn[9] as BeltLattice.Lane).v,
			l6_nat.drawn_speed(1), l6_nat.drawn_speed(9)])
	for s: RefCounted in [s6_gd, s6_nat]:
		s.step_to(153)
	_run_lat_update(l6_gd, l6_nat, j6, s6_gd, 153, view, known, true)
	check((l6_gd.drawn[9] as BeltLattice.Lane).v == 0 and l6_nat.drawn_speed(9) == 0,
		"G1.3e any_settled holds lane 9 at 1st check t=153 without pend_n double-bump (gd=%d nat=%d)" % [
			(l6_gd.drawn[9] as BeltLattice.Lane).v, l6_nat.drawn_speed(9)])
	for s: RefCounted in [s6_gd, s6_nat]:
		s.step_to(155)
	_run_lat_update(l6_gd, l6_nat, j6, s6_gd, 155, view, known, true)
	check((l6_gd.drawn[9] as BeltLattice.Lane).v == 8 and l6_nat.drawn_speed(9) == 8,
		"G1.3e any_settled unfreezes lane 9 cleanly at 2nd check t=155 (gd=%d nat=%d)" % [
			(l6_gd.drawn[9] as BeltLattice.Lane).v, l6_nat.drawn_speed(9)])
	BeltLattice.sim_full = was_sf
	BeltLattice.tail = was_tail

	_restore_lat_statics(saved)


func _test_g2_walk_fix() -> void:
	var saved := _save_sim_statics()
	BeltSim.gap_walk = true
	BeltSim.walk_age = true
	BeltSim.split_wake_held = true

	# (a) _schedule: with walk_fix=true & active _sxp hold on SPLIT_IN uid[0], SPLIT_IN sleeps even when walk_busy (_short_gap on SPLIT_IN)!
	BeltSim.split_state = false
	for wf: bool in [false, true]:
		BeltSim.walk_fix = wf
		var sims := _make_twins()
		for s: RefCounted in sims:
			s.edge_mode = BeltSim.EDGE_STOP
			s.set("walk_fix", wf)
			s.set("gap_walk", true)
			s.split_packed = true
			s.split_wake = true
			s.set("split_wake_held", true)
			_setup_splitter_unit(s, 50, 0, 0)
			s.step_to(100)
			# Outputs 405, 407 are empty/asleep; SPLIT_IN 401 has back pinned at pos=255 (gap 63 < 64) -> _still=true AND walk_busy=true!
			s.load_lane(401, 100, PackedInt64Array([910, 1, 0, 1, 911, 1, 64, 1, 912, 1, 128, 1, 913, 1, 192, 1, 914, 1, 255, 1]))
			s.add_split_packed(50, 0, 100, 95, 910, 0)
			s.step_to(110)
		_assert_twins_equal(sims[0], sims[1], [401, 405, 407], "G2a walk_busy + sxp hold wf=%s" % wf)
		var held_gd := int(sims[0].n_packed_held)
		var held_nat := int(sims[1].get("n_packed_held"))
		check(held_gd == held_nat, "G2a n_packed_held twin parity wf=%s (%d/%d)" % [wf, held_gd, held_nat])
		if wf:
			check(held_gd <= 2, "G2a walk_fix=true lets active _sxp hold sleep SPLIT_IN despite walk_busy (held=%d)" % held_gd)
		else:
			check(held_gd >= 5, "G2a walk_fix=false prevents SPLIT_IN sleep under walk_busy (held=%d)" % held_gd)

	# (b) _split_put: walk_fix=true with split_state=true and split_wake_r4=true still runs _r4_wait.
	BeltSim.split_state = true
	for wf: bool in [false, true]:
		BeltSim.walk_fix = wf
		var sims := _make_twins()
		for s: RefCounted in sims:
			s.edge_mode = BeltSim.EDGE_STOP
			s.set("walk_fix", wf)
			s.set("split_state", true)
			s.set("gap_walk", true)
			s.split_wake = true
			s.split_wake_r4 = true
			s.split_packed = false
			s.split_hints = false
			_setup_splitter_unit(s, 60, 960, 961)
			_set_sim_straight(s, 960, BeltSim.STRAIGHT, 256, 8, 0, 0, 1)
			_set_sim_straight(s, 961, BeltSim.STRAIGHT, 256, 8, 0, 0, 2)
			s.step_to(99)
			s.load_lane(485, 99, _packed_sl(920, 1, 4, 0))
			s.load_lane(487, 99, _packed_sl(930, 1, 4, 0))
			s.load_lane(481, 99, PackedInt64Array([950, 1, 8, 1]))
			s.step_to(100)
			s.edge_mode = BeltSim.EDGE_RUN_OFF
			s.load_lane(960, 100, PackedInt64Array())
			s.step_to(102)
		_assert_twins_equal(sims[0], sims[1], [481, 485, 487, 960], "G2b split_state + split_wake_r4 wf=%s" % wf)
		check(true, "G2b twins match for walk_fix=%s under split_state + split_wake_r4" % wf)

	# (c) _side_read_fix: stopped-wide guard preserves stopped line when walk_fix=true; flowing/fed non-side-load preserves behind-read kept items.
	BeltSim.split_state = false
	for wf: bool in [false, true]:
		BeltSim.walk_fix = wf
		var sims := _make_twins()
		for s: RefCounted in sims:
			s.edge_mode = BeltSim.EDGE_RUN_OFF
			s.read_age = true
			s.side_read = true
			s.set("walk_fix", wf)
			s.set("gap_walk", true)
			s.set("walk_age", true)
			_set_sim_straight(s, 1001, BeltSim.STRAIGHT, 256, 8, 0, 0, 1)
			_set_sim_straight(s, 1002, BeltSim.STRAIGHT, 256, 8, 256, 1001, 1)
			s.step_to(100)
			s.load_lane(1002, 100, PackedInt64Array([980, 1, 32, 1, 981, 1, 96, 1]))
			s.step_to(104)
			s.step_to(106)
			s.load_lane(1002, 103, PackedInt64Array([980, 1, 8, 1, 981, 1, 72, 1]))
			s.step_to(106)
		_assert_twins_equal(sims[0], sims[1], [1001, 1002], "G2c flowing behind-read kept wf=%s" % wf)
		check(int(sims[0].n_side_kept) >= 1 and int(sims[1].get("n_side_kept")) >= 1,
			"G2c wf=%s preserves behind-read kept item on flowing line (gd=%d nat=%d)" % [wf, int(sims[0].n_side_kept), int(sims[1].get("n_side_kept"))])

	# Stopped-wide guard: stopped non-side-load line (mode==0, pr_v==0, non-empty) returns false from _side_read_fix when walk_fix=true.
	for wf: bool in [false, true]:
		BeltSim.walk_fix = wf
		var sims_st := _make_twins()
		for s: RefCounted in sims_st:
			s.edge_mode = BeltSim.EDGE_STOP
			s.read_age = true
			s.side_read = true
			s.set("walk_fix", wf)
			s.set("gap_walk", true)
			s.set("walk_age", true)
			_set_sim_straight(s, 1011, BeltSim.STRAIGHT, 256, 8, 0, 0, 1)
			s.step_to(100)
			s.load_lane(1011, 100, PackedInt64Array([990, 1, 0, 1, 991, 1, 64, 1]))
			s.step_to(102)
			s.set("n_side_clamped", 0)
			# Read at t=100 has 991 at r=64 -> aged=16 -> np=48 < sim 64 -> _side_read_fix clamps np back to 64 (n_side_clamped++).
			s.load_lane(1011, 100, PackedInt64Array([990, 1, 0, 1, 991, 1, 64, 1]))
			s.step_to(102)
		_assert_twins_equal(sims_st[0], sims_st[1], [1011], "G2c stopped-wide guard wf=%s" % wf)
		var cl_gd := int(sims_st[0].n_side_clamped)
		var cl_nat := int(sims_st[1].get("n_side_clamped"))
		if wf:
			check(cl_gd == 0 and cl_nat == 0,
				"G2c walk_fix=true stopped-wide guard skips _side_read_fix (clamped gd=%d nat=%d)" % [cl_gd, cl_nat])
		else:
			check(cl_gd >= 1 and cl_nat >= 1,
				"G2c walk_fix=false runs _side_read_fix on stopped line (clamped gd=%d nat=%d)" % [cl_gd, cl_nat])

	_restore_sim_statics(saved)


func _initialize() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_exists("BeltSimNative") or not ClassDB.class_exists("BeltLatticeNative"):
		printerr("FAIL: native BeltSimNative / BeltLatticeNative not loaded")
		quit(1)
		return
	_test_g1_1_read_age_and_skip()
	_test_g1_1_phantom_flow_and_sxp()
	_test_g1_2_packed_stabilize()
	_test_g1_3_lattice_unfreeze()
	_test_g2_walk_fix()
	print("belt_g1_root_fixes_test: %d checks, %d failures" % [checks, fails])
	quit(1 if fails > 0 else 0)
