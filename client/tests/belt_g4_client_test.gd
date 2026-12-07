extends SceneTree
## Headless tests for G4a (Client Hand Put/Take Dedup) & G4b (Client Drill sv[4..5] Drift Check):
##   1. Switch defaults, Switches.REGISTRY, read_flags, LIVE_VERIFY / LIVE_SIM wiring
##   2. G4a: duplicate put_at after item left belt drops as HAND_HAD when hand_dedup=true (vs phantom when false)
##      and expires after > 600 ticks
##   3. G4a: duplicate take_at for same (inserter, tick +/- 1) does not double-take when hand_dedup=true,
##      while tick + 5 succeeds normally
##   4. G4b: BeltSimNative.lane_count_front + drill sv[4..5] drift check triggers rate-limited bre ask on
##      count/front (> 1) mismatch and stays quiet when count & front match within 1 unit
##
## Run headless:
##   godot --headless --audio-driver Dummy --path client --log-file <abs>/godot.log -s res://tests/belt_g4_client_test.gd

const BeltSim := preload("res://scripts/world/belt_sim.gd")
const BeltSched := preload("res://scripts/world/belt_sched.gd")
const BeltPredict := preload("res://scripts/world/belt_predict.gd")
const BeltItems := preload("res://scripts/world/belt_items.gd")
const BeltVerifyStats := preload("res://scripts/world/belt_verify_stats.gd")
const Switches := preload("res://scripts/switches.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

const ITEM := 120
const DROP := 929  # unit 116 line 1
const DRILL := 116 * 8 + 1

var fails := 0
var checks := 0


func check(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		fails += 1
		printerr("FAIL: ", what)


func _has_uid(sim: RefCounted, uid: int) -> bool:
	var st: Array = sim.items_state()
	var uids: PackedInt64Array = st[0]
	for u: int in uids:
		if u == uid:
			return true
	return false


func _new_sim(edge_mode: int = BeltSim.EDGE_STOP) -> RefCounted:
	var sim: RefCounted = ClassDB.instantiate("BeltSimNative")
	sim.edge_mode = edge_mode
	return sim


func _test_switches_and_defaults() -> void:
	var sim := _new_sim()
	check(sim.get("hand_dedup") == false, "BeltSimNative.hand_dedup defaults false")
	var gd := BeltSim.new()
	check(gd.get("hand_dedup") == false, "BeltSim.hand_dedup stub defaults false")
	check(BeltItems.Job.hand_dedup == false, "Job.hand_dedup defaults false")
	check(BeltItems.Job.drill_drift == false, "Job.drill_drift defaults false")
	check(BeltPredict.drill_drift == false, "BeltPredict.drill_drift defaults false")
	check(Switches.is_known("--belt-sim-hand-dedup"), "Switches.REGISTRY knows --belt-sim-hand-dedup")
	check(Switches.is_known("--belt-verify-drill-drift"), "Switches.REGISTRY knows --belt-verify-drill-drift")
	check("hand_dedup" in BeltItems.LIVE_SIM, "LIVE_SIM includes hand_dedup")
	var live_ids := {}
	for l: Array in BeltItems.LIVE_VERIFY:
		live_ids[str(l[0])] = true
	check(live_ids.has("hand_dedup"), "LIVE_VERIFY has hand_dedup")
	check(live_ids.has("drill_drift"), "LIVE_VERIFY has drill_drift")

	var prev := [BeltItems.Job.hand_dedup, BeltItems.Job.drill_drift, BeltPredict.drill_drift]
	BeltItems.read_flags(PackedStringArray(["--belt-sim-hand-dedup", "--belt-verify-drill-drift"]))
	check(BeltItems.Job.hand_dedup and BeltItems.Job.drill_drift and BeltPredict.drill_drift,
		"read_flags bare switches enable hand_dedup and drill_drift")
	BeltItems.read_flags(PackedStringArray(["--belt-sim-hand-dedup=off", "--belt-verify-drill-drift=off"]))
	check(not BeltItems.Job.hand_dedup and not BeltItems.Job.drill_drift and not BeltPredict.drill_drift,
		"read_flags =off disables hand_dedup and drill_drift")
	BeltItems.read_flags(PackedStringArray(["--belt-sim-hand-dedup=on", "--belt-verify-drill-drift=on"]))
	check(BeltItems.Job.hand_dedup and BeltItems.Job.drill_drift and BeltPredict.drill_drift,
		"read_flags =on enables hand_dedup and drill_drift")
	BeltItems.Job.hand_dedup = prev[0]
	BeltItems.Job.drill_drift = prev[1]
	BeltPredict.drill_drift = prev[2]


func _test_g4a_put_dedup() -> void:
	for dedup_on: bool in [false, true]:
		var sim := _new_sim(BeltSim.EDGE_RUN_OFF)
		sim.set("hand_dedup", dedup_on)
		sim.set_lane(9, BeltSim.STRAIGHT, 256, 8, Vector2i(0, 0), Vector2i(128, 0), Vector2i(256, 0), 0, 0)
		sim.load_lane(9, 99, PackedInt64Array())
		sim.step_to(99)
		sim.put_at(100, 9, 5001, ITEM, 1, 120, 42)
		sim.step_to(100)
		check(_has_uid(sim, 5001), "hand_dedup=%s: initial put_at places uid 5001" % dedup_on)
		# Step until uid 5001 runs off the belt (120 / 8 = 15 ticks -> gone by tick 120).
		sim.step_to(140)
		sim.take_changes()
		check(not _has_uid(sim, 5001), "hand_dedup=%s: uid 5001 has left the belt by tick 140" % dedup_on)

		# Re-send the same put_at after the item left the belt.
		sim.put_at(100, 9, 5001, ITEM, 1, 120, 42)
		sim.step_to(140)
		var ch: Dictionary = sim.take_changes()
		var hw: PackedInt32Array = ch.get("hand_why", PackedInt32Array())
		if not dedup_on:
			check(_has_uid(sim, 5001), "hand_dedup=false: re-sent put_at creates phantom uid 5001")
			check(hw.size() == 1 and hw[0] == BeltSim.HAND_PUT, "hand_dedup=false: hand_why is HAND_PUT (%s)" % [hw])
		else:
			check(not _has_uid(sim, 5001), "hand_dedup=true: re-sent put_at does NOT create phantom uid 5001")
			check(hw.size() == 1 and hw[0] == BeltSim.HAND_HAD, "hand_dedup=true: hand_why is HAND_HAD (%s)" % [hw])

	# Verify 600-tick TTL boundary and expiry (> 600 ticks).
	var sim_ttl := _new_sim(BeltSim.EDGE_RUN_OFF)
	sim_ttl.set("hand_dedup", true)
	sim_ttl.set_lane(9, BeltSim.STRAIGHT, 256, 8, Vector2i(0, 0), Vector2i(128, 0), Vector2i(256, 0), 0, 0)
	sim_ttl.load_lane(9, 99, PackedInt64Array())
	sim_ttl.step_to(99)
	sim_ttl.put_at(100, 9, 5002, ITEM, 1, 120, 42)
	sim_ttl.step_to(140)
	sim_ttl.take_changes()
	check(not _has_uid(sim_ttl, 5002), "ttl: uid 5002 left belt")

	# At tick 700 (700 - 100 == 600 <= 600): still deduped as HAND_HAD.
	sim_ttl.step_to(700)
	sim_ttl.take_changes()
	sim_ttl.put_at(700, 9, 5002, ITEM, 1, 120, 42)
	sim_ttl.step_to(700)
	var ch700: Dictionary = sim_ttl.take_changes()
	var hw700: PackedInt32Array = ch700.get("hand_why", PackedInt32Array())
	check(not _has_uid(sim_ttl, 5002) and hw700.size() == 1 and hw700[0] == BeltSim.HAND_HAD,
		"ttl=600: still deduped as HAND_HAD (%s)" % [hw700])

	# At tick 701 (701 - 100 == 601 > 600): expired, puts normally.
	sim_ttl.step_to(701)
	sim_ttl.take_changes()
	sim_ttl.put_at(701, 9, 5002, ITEM, 1, 120, 42)
	sim_ttl.step_to(701)
	var ch701: Dictionary = sim_ttl.take_changes()
	var hw701: PackedInt32Array = ch701.get("hand_why", PackedInt32Array())
	check(_has_uid(sim_ttl, 5002) and hw701.size() == 1 and hw701[0] == BeltSim.HAND_PUT,
		"ttl=601 (>600): expired and put normally as HAND_PUT (%s)" % [hw701])


func _test_g4a_take_dedup() -> void:
	for dedup_on: bool in [false, true]:
		var sim := _new_sim(BeltSim.EDGE_STOP)
		sim.set("hand_dedup", dedup_on)
		# Unit 1, lane 9 (1 * 8 + 1).
		sim.set_lane(9, BeltSim.STRAIGHT, 256, 8, Vector2i(0, 0), Vector2i(128, 0), Vector2i(256, 0), 0, 0)
		sim.load_lane(9, 99, PackedInt64Array([6001, ITEM, 100, 1, 6002, ITEM, 164, 1, 6003, ITEM, 228, 1]))
		sim.step_to(99)
		# First spatial take at tick 100, then overlapping spatial take at tick 101 (tick + 1) for same inserter 99.
		sim.take_at(100, 1, ITEM, 1, 128, 0, 99)
		sim.take_at(101, 1, ITEM, 1, 128, 0, 99)
		sim.step_to(101)
		var li: PackedInt64Array = sim.lane_items(9)
		if not dedup_on:
			check(int(li[0]) == 1, "hand_dedup=false: overlapping takes at 100 and 101 take 2 items (left=%d)" % int(li[0]))
		else:
			check(int(li[0]) == 2, "hand_dedup=true: overlapping take at 101 skipped, only 1 taken (left=%d)" % int(li[0]))
			# Take at tick 105 (100 + 5, |105 - 100| = 5 > 1) succeeds normally.
			sim.take_at(105, 1, ITEM, 1, 128, 0, 99)
			sim.step_to(105)
			var li2: PackedInt64Array = sim.lane_items(9)
			check(int(li2[0]) == 1, "hand_dedup=true: take at tick + 5 (105) succeeds normally (left=%d)" % int(li2[0]))

	# ins == 0 (non-inserter spatial take) is never suppressed.
	var sim0 := _new_sim(BeltSim.EDGE_STOP)
	sim0.set("hand_dedup", true)
	sim0.set_lane(9, BeltSim.STRAIGHT, 256, 8, Vector2i(0, 0), Vector2i(128, 0), Vector2i(256, 0), 0, 0)
	sim0.load_lane(9, 99, PackedInt64Array([6011, ITEM, 100, 1, 6012, ITEM, 164, 1]))
	sim0.step_to(99)
	sim0.take_at(100, 1, ITEM, 1, 128, 0, 0)
	sim0.take_at(101, 1, ITEM, 1, 128, 0, 0)
	sim0.step_to(101)
	check(int(sim0.lane_items(9)[0]) == 0, "hand_dedup=true: ins=0 spatial takes are not suppressed")


func _test_g4b_drill_drift() -> void:
	var prev_dd := BeltPredict.drill_drift
	var prev_stats_on := BeltVerifyStats.on
	BeltVerifyStats.clear()
	BeltVerifyStats.on = true

	var sim := _new_sim(BeltSim.EDGE_STOP)
	sim.set_lane(DROP, BeltSim.STRAIGHT, 256, 8, Vector2i(0, 0), Vector2i(128, 0), Vector2i(256, 0), 0, 0)
	check((sim.lane_count_front(99999) as PackedInt32Array).is_empty(), "lane_count_front returns empty for unknown lane")
	sim.load_lane(DROP, 1, PackedInt64Array())
	sim.step_to(1)
	check(sim.lane_count_front(DROP) == PackedInt32Array([0, -1]), "lane_count_front empty lane returns [0, -1]")

	sim.load_lane(DROP, 10, PackedInt64Array([7001, ITEM, 120, 1, 7002, ITEM, 184, 1]))
	sim.step_to(10)
	var cf: PackedInt32Array = sim.lane_count_front(DROP)
	check(cf == PackedInt32Array([2, 120]), "lane_count_front returns [2, 120] (%s)" % [cf])
	sim.step_to(12)
	var cf12: PackedInt32Array = sim.lane_count_front(DROP)
	check(cf12 == PackedInt32Array([2, 104]), "lane_count_front tracks flowing front at tick 12 (%s / %s)" % [cf12, sim.lane_items(DROP)])

	var sched := BeltSched.new()
	var pred := BeltPredict.new()
	var rq := 16777216 / 120
	sched.take({"ss": [DRILL, 1, DROP, 120, ITEM, 1, rq, 0, 0, 1, 0]})
	pred.plan(sim, sched, 12)

	# When drill_drift is false, even a mismatched sv produces no asks.
	BeltPredict.drill_drift = false
	var asks: Array = []
	pred.take({"sv": [DRILL, 1, 12, 5, 9, 200, 7001, 104, 0, 0, 0, rq]}, sim, sched)
	pred.unverified(12, asks)
	check(asks.is_empty(), "drill_drift=false: mismatched sv produces 0 asks")

	# Enable drill_drift: matching count & front within 1 unit (104 vs 105) stays quiet.
	BeltPredict.drill_drift = true
	pred.take({"sv": [DRILL, 2, 12, 5, 2, 105, 7001, 104, 0, 0, 0, rq]}, sim, sched)
	pred.unverified(12, asks)
	check(asks.is_empty() and pred.drift_asks_total == 0,
		"drill_drift=true: matching count & front within 1 unit stays quiet")

	# Front mismatch (> 1 unit: 104 vs 106) triggers bre ask + BeltVerifyStats counter.
	pred.take({"sv": [DRILL, 3, 12, 5, 2, 106, 7001, 104, 0, 0, 0, rq]}, sim, sched)
	pred.unverified(12, asks)
	check(asks == [DROP] and pred.drift_asks_total == 1,
		"drill_drift=true: front diff > 1 queues bre ask (%s, total=%d)" % [asks, pred.drift_asks_total])
	var snap: Dictionary = BeltVerifyStats.snapshot(1000)
	var names: Dictionary = snap.get("names", {})
	var stat_entry: Dictionary = names.get("pred.drill_drift_asked", {})
	check(int(stat_entry.get("total", 0)) == 1,
		"BeltVerifyStats records pred.drill_drift_asked=1 (%s)" % [stat_entry])

	# Rate-limited: another mismatch 10 ticks later does NOT spam another ask.
	asks.clear()
	sim.step_to(22)
	pred.take({"sv": [DRILL, 4, 22, 5, 3, 24, 7001, 24, 0, 0, 0, rq]}, sim, sched)
	pred.unverified(22, asks)
	check(asks.is_empty() and pred.drift_asks_total == 1,
		"drill_drift=true: rate-limited within DRIFT_ASK_TICKS (%s)" % [asks])

	# After DRIFT_ASK_TICKS (tick 12 + 120 = 132), a count mismatch queued for future tick triggers ask at sv[2].
	var future_t := 12 + BeltPredict.DRIFT_ASK_TICKS
	pred.take({"sv": [DRILL, 5, future_t, 5, 1, 0, 7001, 0, 0, 0, 0, rq]}, sim, sched)
	check(pred.has_drift_pending(), "drill_drift=true: future sv queued in _drift_pend")
	var pticks: PackedInt64Array = pred.drift_pending_ticks(22, future_t)
	check(pticks == PackedInt64Array([future_t]), "drift_pending_ticks returns [%d] (%s)" % [future_t, pticks])
	sim.step_to(future_t)
	pred.check_drift_due(sim, future_t, asks)
	check(asks == [DROP] and pred.drift_asks_total == 2,
		"drill_drift=true: count mismatch at sv[2] after cooldown triggers bre ask (%s, total=%d)" % [asks, pred.drift_asks_total])

	# sv_front == -1 sentinel (M.BLOCKED emits cnt=n, front=-1): matching count produces no false drift ask,
	# while mismatched count still asks after cooldown.
	var sentinel_t := future_t + BeltPredict.DRIFT_ASK_TICKS
	sim.step_to(sentinel_t)
	sim.load_lane(DROP, sentinel_t, PackedInt64Array([7011, ITEM, 0, 1, 7012, ITEM, 64, 1]))
	sim.step_to(sentinel_t)
	asks.clear()
	pred.take({"sv": [DRILL, 6, sentinel_t, 5, 2, -1, 7011, 0, 0, 0, 0, rq]}, sim, sched)
	pred.unverified(sentinel_t, asks)
	check(asks.is_empty() and pred.drift_asks_total == 2,
		"drill_drift=true: sv_front=-1 with matching count produces no false drift ask (%s, total=%d)" % [asks, pred.drift_asks_total])
	pred.take({"sv": [DRILL, 7, sentinel_t, 5, 3, -1, 7011, 0, 0, 0, 0, rq]}, sim, sched)
	pred.unverified(sentinel_t, asks)
	check(asks == [DROP] and pred.drift_asks_total == 3,
		"drill_drift=true: sv_front=-1 with count mismatch still queues bre ask (%s, total=%d)" % [asks, pred.drift_asks_total])

	# lane_count_front on mode == 2 (front standing, tail moving behind ck).
	var sim_m2 := _new_sim(BeltSim.EDGE_STOP)
	sim_m2.set_lane(DROP, BeltSim.STRAIGHT, 256, 8, Vector2i(0, 0), Vector2i(128, 0), Vector2i(256, 0), 0, 0)
	sim_m2.load_lane(DROP, 100, PackedInt64Array([7101, ITEM, 0, 1, 7102, ITEM, 160, 1]))
	sim_m2.step_to(100)
	sim_m2.step_to(102)
	var cf_m2: PackedInt32Array = sim_m2.lane_count_front(DROP)
	var li_m2: PackedInt64Array = sim_m2.lane_items(DROP)
	check(cf_m2 == PackedInt32Array([2, 0]) and li_m2.size() >= 7 and int(li_m2[6]) == 152,
		"lane_count_front mode==2 keeps standing front at 0 while tail closes (%s / %s)" % [cf_m2, li_m2])

	BeltPredict.drill_drift = prev_dd
	BeltVerifyStats.clear()
	BeltVerifyStats.on = prev_stats_on


func _test_g4a_review_fixes() -> void:
	# 1. _takes_first dedup: belt read at tick 99 executes pending take_at(100, ins=99) before _apply_take;
	#    overlapping take_at(101, ins=99) must not double-take when hand_dedup=true.
	for dedup_on: bool in [false, true]:
		var sim := _new_sim(BeltSim.EDGE_STOP)
		sim.set("hand_dedup", dedup_on)
		sim.take_first = true
		sim.set_lane(9, BeltSim.STRAIGHT, 256, 8, Vector2i(0, 0), Vector2i(128, 0), Vector2i(256, 0), 0, 0)
		sim.load_lane(9, 98, PackedInt64Array([6101, ITEM, 100, 1, 6102, ITEM, 164, 1, 6103, ITEM, 228, 1]))
		sim.step_to(98)
		sim.take_at(100, 1, ITEM, 1, 128, 0, 99)
		sim.take_at(101, 1, ITEM, 1, 128, 0, 99)
		# Read at tick 99 omits 6101 so _takes_first executes take_at(100).
		sim.load_lane(9, 99, PackedInt64Array([6102, ITEM, 156, 1, 6103, ITEM, 220, 1]))
		sim.step_to(101)
		var li: PackedInt64Array = sim.lane_items(9)
		if not dedup_on:
			check(int(li[0]) == 1, "takes_first hand_dedup=false: 100 + 101 double-takes (left=%d)" % int(li[0]))
		else:
			check(int(li[0]) == 2, "takes_first hand_dedup=true: _takes_first suppresses duplicate 101 take (left=%d)" % int(li[0]))

	# 2. HAND_NONE at tick `at` does NOT suppress a valid take at `at + 1`.
	var sim_miss := _new_sim(BeltSim.EDGE_STOP)
	sim_miss.set("hand_dedup", true)
	sim_miss.set_lane(9, BeltSim.STRAIGHT, 256, 8, Vector2i(0, 0), Vector2i(128, 0), Vector2i(256, 0), 0, 0)
	sim_miss.load_lane(9, 99, PackedInt64Array())
	sim_miss.step_to(99)
	sim_miss.take_at(100, 1, ITEM, 1, 128, 0, 99)
	sim_miss.step_to(100)
	var ch_miss: Dictionary = sim_miss.take_changes()
	var hw_miss: PackedInt32Array = ch_miss.get("hand_why", PackedInt32Array())
	check(hw_miss.size() == 1 and hw_miss[0] == BeltSim.HAND_NONE,
		"HAND_NONE recorded when take misses empty belt (%s)" % [hw_miss])
	sim_miss.put_at(100, 9, 6201, ITEM, 1, 128, 41)
	sim_miss.take_at(101, 1, ITEM, 1, 128, 0, 99)
	sim_miss.step_to(101)
	check(int(sim_miss.lane_items(9)[0]) == 0 and not _has_uid(sim_miss, 6201),
		"HAND_NONE at tick 100 does not suppress valid take at tick 101")

	# 3. set_hand_dedup(false) clears both _put_seen and _take_seen.
	var sim_clr := _new_sim(BeltSim.EDGE_RUN_OFF)
	sim_clr.set("hand_dedup", true)
	sim_clr.set_lane(9, BeltSim.STRAIGHT, 256, 8, Vector2i(0, 0), Vector2i(128, 0), Vector2i(256, 0), 0, 0)
	sim_clr.load_lane(9, 99, PackedInt64Array([6301, ITEM, 100, 1, 6302, ITEM, 164, 1]))
	sim_clr.step_to(99)
	sim_clr.put_at(100, 9, 5003, ITEM, 1, 120, 42)
	sim_clr.step_to(139)
	sim_clr.take_changes()
	sim_clr.edge_mode = BeltSim.EDGE_STOP
	sim_clr.load_lane(9, 139, PackedInt64Array([6301, ITEM, 100, 1, 6302, ITEM, 164, 1]))
	sim_clr.step_to(139)
	sim_clr.take_at(140, 1, ITEM, 1, 128, 0, 99)
	sim_clr.step_to(140)
	sim_clr.take_changes()
	# Toggle hand_dedup off then back on: _put_seen and _take_seen must be cleared.
	sim_clr.set("hand_dedup", false)
	sim_clr.set("hand_dedup", true)
	sim_clr.put_at(141, 9, 5003, ITEM, 1, 200, 42)
	sim_clr.take_at(141, 1, ITEM, 1, 128, 0, 99)
	sim_clr.step_to(141)
	var ch_clr: Dictionary = sim_clr.take_changes()
	var hw_clr: PackedInt32Array = ch_clr.get("hand_why", PackedInt32Array())
	check(_has_uid(sim_clr, 5003) and int(sim_clr.lane_items(9)[0]) == 1,
		"set_hand_dedup(false) clears _put_seen and _take_seen (%s)" % [hw_clr])


func _initialize() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_exists("BeltSimNative"):
		printerr("FAIL: BeltSimNative isn't loaded")
		quit(1)
		return
	_test_switches_and_defaults()
	_test_g4a_put_dedup()
	_test_g4a_take_dedup()
	_test_g4b_drill_drift()
	_test_g4a_review_fixes()
	print("belt_g4_client_test: %d checks, %d failures" % [checks, fails])
	quit(1 if fails > 0 else 0)
