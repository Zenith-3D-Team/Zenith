extends SceneTree
## Belt v2's edge flow (--belt-v2-edge-flow, task lt-v2edge): the bridge's `ef` runs of a lane leading out of the square
## let its front go that far on those ticks and hold it after (EV_SINK mode 2, belt_v2_adapter.gd route_ef), headless:
##
##   godot --headless --audio-driver Dummy --path client -s res://tests/belt_v2_edge_flow_test.gd
##
## A run of four belts east, the last leading out (a sink), four items packed standing at its end on tick 100.
## 1. Two runs inside one update (2 and 3 ticks): the front item leaves on the first run's first tick, the rest move only on
##    the runs' ticks and stand between and after them, at the places the game had them; the wire's own sink guesses are
##    left out for the lane (owned). Off (before): `ef` is not applied, the line does as the wire guesses.
## 2. A run told late (open record first, the lane let go; the closed record after the engine passed it): the engine
##    rewinds and ends where the closed run alone puts it.
## 3. A hand-back (-2) gives the lane back to the wire (not owned) and a lane not on v2 is skipped.
##    A closed run told after that hand-back (the bridge's `/f3d-bs edge_flow_end`: where the flow stopped) is read as any
##    other: the engine, run on meanwhile, goes back to the run's end and holds it there, owned again.
## 4. Delta-coded records (`z`) give the same as plain ones; async (the worker) the same as sync.
## Skips (exit 0) without the native library. Exit 1 on a failure.

const NativeLibrary := preload("res://scripts/native_library.gd")
const BeltV2 := preload("res://scripts/world/belt_v2_adapter.gd")

const Y := 30720
const SPEED := 8

var fails := 0
var checks := 0


func _init() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_exists("BeltLinesNative"):
		print("belt_v2_edge_flow_test: SKIP (no native library with BeltLinesNative)")
		quit(0)
		return
	if not ClassDB.class_has_method("BeltLinesNative", "sink_state"):
		_check(false, "BeltLinesNative has sink() / sink_state() (DLL rebuilt with edge flow)")
	else:
		for asy in ["off", "on"]:
			_two_runs(asy, false)
			_two_runs(asy, true)
			_late(asy)
			_flow_end(asy)
		_off()
		_hand_back()
	_bridge_ef_lane()
	_ef_order_held()
	_ef_no_cap()
	_ef_hold_obs_and_sync_join()
	_ef_flush_capture_bound_and_busy_needs_capture()
	_ef_handback_seed_and_relabel_defaults()
	_whole_preserve_and_switches()
	_sink_wall_and_inherit()
	_wall_quiet()
	_shift_no_overlap()
	BeltV2.read_flags(PackedStringArray())
	print("belt_v2_edge_flow_test: %d checks, %d failures" % [checks, fails])
	print("belt_v2_edge_flow_test: %s" % ("PASS" if fails == 0 else "FAIL"))
	quit(1 if fails > 0 else 0)


func _bridge_ef_lane() -> void:
	var q: Variant = ClassDB.instantiate("BridgeQueueNative")
	_check(q != null and bool(q.call("get_ef_belt_lane")), "w2b1. BridgeQueueNative ef_belt_lane defaults true")
	var cls_on := int(q.call("classify_message", {"t": "ef"}))
	var lane_on := (cls_on & int(q.LANE_MASK)) >> int(q.LANE_SHIFT)
	_check(lane_on == int(q.LANE_BELT), "w2b1. ef classified as LANE_BELT when ef_belt_lane=true (lane=%d)" % lane_on)
	q.call("set_ef_belt_lane", false)
	_check(not bool(q.call("get_ef_belt_lane")), "w2b1. set_ef_belt_lane(false) toggles off")
	var cls_off := int(q.call("classify_message", {"t": "ef"}))
	var lane_off := (cls_off & int(q.LANE_MASK)) >> int(q.LANE_SHIFT)
	_check(lane_off == int(q.LANE_BULK), "w2b1. ef falls back to LANE_BULK when ef_belt_lane=false (lane=%d)" % lane_off)
	var SwitchesScript := preload("res://scripts/switches.gd")
	for sw in ["--bridge-ef-belt-lane", "--belt-v2-ef-order-held", "--belt-v2-ef-no-cap",
			"--belt-v2-ef-hold-obs", "--belt-v2-ef-sync-join"]:
		_check(SwitchesScript.is_known(sw), "w2b1. %s registered in switches.gd" % sw)


func _ef_order_held() -> void:
	_flags("on", true)
	_check(BeltV2.ef_order_held, "w2b2. --belt-v2-ef-order-held defaults true")
	var su := _setup(9100, 1)
	var ad: RefCounted = su[0]
	ad.route([{"t": "bs", "k": 102}])
	_settle(ad, "on")
	var fake_parts: Array = [{"type": "bs", "t": 115, "lanes": []}]
	ad._held.append(fake_parts)
	ad.route_ef(_ef(108, false))
	_check(ad._held_ef.size() == 1 and int(ad.counters.get("ef_held", 0)) >= 1,
		"w2b2. route_ef queues into _held_ef when _held is non-empty (size=%d)" % ad._held_ef.size())
	ad.pump()
	ad.eng.call("wait")
	_check(ad._held.is_empty() and ad._held_ef.is_empty(),
		"w2b2. pump() flushes paired _held_ef right after _held update")
	# With ef_order_held=false, route_ef runs immediately even with _held non-empty
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-draw=cpu", "--belt-v2-edge-flow=on", "--belt-v2-async=on", "--belt-v2-ef-order-held=off"]))
	_check(not BeltV2.ef_order_held, "w2b2. --belt-v2-ef-order-held=off disables hold queueing")
	var su2 := _setup(9110, 1)
	var ad2: RefCounted = su2[0]
	ad2.route([{"t": "bs", "k": 102}])
	_settle(ad2, "on")
	ad2._held.append([{"type": "bs", "t": 115, "lanes": []}])
	ad2.route_ef(_ef(108, false))
	ad2.eng.call("wait")
	_check(ad2._held_ef.is_empty(), "w2b2. ef_order_held=off routes ef immediately without _held_ef")
	ad2._held.clear()


func _ef_no_cap() -> void:
	_flags("on", true)
	_check(BeltV2.ef_no_cap, "w2b3. --belt-v2-ef-no-cap defaults true")
	var su := _setup(9120, 1)
	var ad: RefCounted = su[0]
	var k: int = su[1]
	var draw: Variant = ClassDB.instantiate("BeltLinesDrawNative")
	draw.call("set_capture_skip", false)
	draw.call("attach", ad.eng)
	ad.eng.call("set_capture", draw)
	ad.route([{"t": "bs", "k": 102}])
	_settle(ad, "on")
	ad.eng.call("wait")
	_check(bool(ad.eng.call("get_ef_no_cap")), "w2b3. BeltLinesNative ef_no_cap defaults true")
	var c0 := int((draw.call("stats") as Dictionary).get("captures_on_worker", 0))
	ad.route_ef({"t": "ef", "k": 104, "part": 1, "parts": 1, "l": [k, 101, 16, 2]})
	ad.eng.call("wait")
	var c1 := int((draw.call("stats") as Dictionary).get("captures_on_worker", 0))
	_check(c1 == c0, "w2b3. ef_no_cap=true skips capture on standalone ef flush job (%d == %d)" % [c1, c0])
	ad.eng.call("set_ef_no_cap", false)
	_check(not bool(ad.eng.call("get_ef_no_cap")), "w2b3. set_ef_no_cap(false) toggles off")
	ad.route_ef({"t": "ef", "k": 105, "part": 1, "parts": 1, "l": [k, 103, 16, 2]})
	ad.eng.call("wait")
	var c2 := int((draw.call("stats") as Dictionary).get("captures_on_worker", 0))
	_check(c2 > c1, "w2b3. ef_no_cap=false captures on standalone ef flush job (%d -> %d)" % [c1, c2])
	ad.eng.call("set_capture", null)
	draw.call("clear")


func _ef_hold_obs_and_sync_join() -> void:
	_flags("on", true)
	_check(not BeltV2.ef_hold_obs, "w2b4. --belt-v2-ef-hold-obs defaults false")
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-ef-hold-obs=on"]))
	_check(BeltV2.ef_hold_obs, "w2b4. --belt-v2-ef-hold-obs=on toggles on")
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-ef-hold-obs=off"]))
	_check(not BeltV2.ef_hold_obs, "w2b4. --belt-v2-ef-hold-obs=off toggles off")
	# Default ef_hold_obs=false must NOT defer bs behind pending ef flush jobs
	var su_def := _setup(9125, 1)
	var ad_def: RefCounted = su_def[0]
	var k_def: int = su_def[1]
	var draw_def: Variant = ClassDB.instantiate("BeltLinesDrawNative")
	draw_def.call("set_capture_skip", false)
	draw_def.call("attach", ad_def.eng)
	ad_def.eng.call("set_capture", draw_def)
	ad_def.route([{"t": "bs", "k": 102}])
	_settle(ad_def, "on")
	ad_def.eng.call("wait")
	ad_def.eng.call("set_ef_no_cap", false)
	draw_def.call("debug_hold_tables", 150)
	ad_def.route_ef({"t": "ef", "k": 104, "part": 1, "parts": 1, "l": [k_def, 101, 16, 2]})
	_check(bool(ad_def.eng.call("has_ef_pending")), "w2b4. ef_pending > 0 while async ef flush runs")
	ad_def._held.append([{"type": "bs", "t": 126, "lanes": []}])
	ad_def.pump()
	_check(ad_def._held.is_empty() and int(ad_def.counters.get("ef_held_obs", 0)) == 0,
		"w2b4. ef_hold_obs=false does not defer bs behind pending ef flushes (held=%d obs=%d)" % [
			ad_def._held.size(), int(ad_def.counters.get("ef_held_obs", 0))])
	ad_def.eng.call("wait")
	draw_def.call("debug_hold_wait")
	ad_def.eng.call("set_capture", null)
	draw_def.call("clear")
	BeltV2.read_flags(PackedStringArray([
		"--belt-engine=v2", "--belt-v2-draw=cpu", "--belt-v2-edge-flow=on", "--belt-v2-async=on",
		"--belt-v2-ef-no-cap=on", "--belt-v2-ef-hold-obs=on", "--belt-v2-ef-sync-join=12",
	]))
	_check(BeltV2.ef_no_cap and BeltV2.ef_hold_obs and BeltV2.ef_sync_join == 12,
		"w2b4. ef Wave 2B CLI flags parse cleanly")
	# Test ef_hold_obs with ef_sync_join=0 so ef jobs run asynchronously
	BeltV2.ef_sync_join = 0
	var su := _setup(9130, 1)
	var ad: RefCounted = su[0]
	var k: int = su[1]
	var draw: Variant = ClassDB.instantiate("BeltLinesDrawNative")
	draw.call("set_capture_skip", false)
	draw.call("attach", ad.eng)
	ad.eng.call("set_capture", draw)
	ad.route([{"t": "bs", "k": 102}])
	_settle(ad, "on")
	ad.eng.call("wait")
	# Ensure worker enters capture_from so debug_hold_tables deterministically holds ef flush job pending
	ad.eng.call("set_ef_no_cap", false)
	draw.call("debug_hold_tables", 150)
	ad.route_ef({"t": "ef", "k": 104, "part": 1, "parts": 1, "l": [k, 101, 16, 2]})
	var pending_mid := int(ad.eng.call("ef_pending"))
	var has_mid := bool(ad.eng.call("has_ef_pending"))
	_check(pending_mid >= 1 and has_mid,
		"w2b4. ef_pending increments non-zero while async ef job runs (pending=%d)" % pending_mid)
	ad._held.append([{"type": "bs", "t": 126, "lanes": []}])
	var t0 := Time.get_ticks_msec()
	ad.pump()
	var dt := Time.get_ticks_msec() - t0
	_check(ad._held.size() == 1 and int(ad.counters.get("ef_held_obs", 0)) >= 1 and dt < 100,
		"w2b4. ef_hold_obs defers _held non-blockingly while ef_pending > 0 (held=%d obs=%d dt=%dms)" % [
			ad._held.size(), int(ad.counters.get("ef_held_obs", 0)), dt])
	ad.eng.call("wait")
	draw.call("debug_hold_wait")
	_check(int(ad.eng.call("ef_pending")) == 0 and not bool(ad.eng.call("has_ef_pending")),
		"w2b4. ef_pending clears to 0 when worker finishes")
	ad.pump()
	_check(ad._held.is_empty(), "w2b4. deferred _held drains once ef_pending clears")
	# Sync join window: within 12 ticks of _ef_join_tick, route_ef uses sync schedule (ef_pending == 0 even while tables held)
	BeltV2.ef_sync_join = 12
	ad._ef_join_tick = 105
	ad.newest = 108
	draw.call("debug_hold_tables", 80)
	ad.route_ef(_ef(k, false))
	_check(int(ad.eng.call("ef_pending")) == 0,
		"w2b4. ef_sync_join uses sync schedule within first N ticks after join")
	draw.call("debug_hold_wait")
	ad.eng.call("set_capture", null)
	draw.call("clear")


func _ef_flush_capture_bound_and_busy_needs_capture() -> void:
	_flags("on", true)
	_check(BeltV2.capture_coalesce == 24, "ws1. --belt-v2-capture-coalesce defaults to 24 (got %d)" % BeltV2.capture_coalesce)
	var su := _setup(9140, 1)
	var ad: RefCounted = su[0]
	var k: int = su[1]
	_check(int(ad.eng.call("get_capture_coalesce")) == 24, "ws1. BeltLinesNative cap_coalesce_ defaults to 24")
	var draw: Variant = ClassDB.instantiate("BeltLinesDrawNative")
	draw.call("set_capture_skip", false)
	draw.call("attach", ad.eng)
	ad.eng.call("set_capture", draw)
	ad.route([{"t": "bs", "k": 102}])
	_settle(ad, "on")
	ad.eng.call("wait")
	var ct0 := int(draw.call("captured_tick"))
	_check(ct0 == 102, "ws1. initial capture at tick 102 (got %d)" % ct0)
	# Under a flush chain within < 24t, ef_no_cap skips capture; once >= 24t past ct0, flush job captures (never starves).
	ad.route_ef({"t": "ef", "k": 104, "part": 1, "parts": 1, "l": [k, 103, 8, 1]})
	ad.eng.call("wait")
	var ct_mid := int(draw.call("captured_tick"))
	_check(ct_mid == ct0, "ws1. ef_no_cap skips capture when eng.tick() - ct < 24 (%d == %d)" % [ct_mid, ct0])
	ad.eng.call("step_to", ct0 + 24)
	# While engine.busy(), needs_capture() stays false so render thread isn't saturated mid-backlog.
	ad.eng.call("set_defer", true)
	ad.eng.call("observe_wire_async", [], ct0 + 25)
	_check(bool(ad.eng.call("busy")) and not bool(draw.call("needs_capture")),
		"ws1. needs_capture() returns false while engine.busy()")
	ad.eng.call("set_defer", false)
	ad.eng.call("wait")
	var ct1 := int(draw.call("captured_tick"))
	_check(ct1 >= ct0 + 25, "ws1. ct catches up cleanly once worker settles (ct=%d)" % ct1)
	# Advance engine +24t and verify standalone ef flush job captures (ef_no_cap bounded at max(coal, 24)).
	var ct_pre_flush := int(draw.call("captured_tick"))
	ad.eng.call("step_to", ct_pre_flush + 24)
	ad.route_ef({"t": "ef", "k": ct_pre_flush + 24, "part": 1, "parts": 1, "l": [k, ct_pre_flush + 20, 8, 1]})
	ad.eng.call("wait")
	var ct_post_flush := int(draw.call("captured_tick"))
	_check(ct_post_flush >= ct_pre_flush + 24,
		"ws1. ef flush chain captures once eng.tick() - ct >= 24 (pre=%d post=%d)" % [ct_pre_flush, ct_post_flush])
	ad.eng.call("set_capture", null)
	draw.call("clear")


func _ef_handback_seed_and_relabel_defaults() -> void:
	_flags("off", true)
	_check(BeltV2.open_hold and BeltV2.relabel_swap and BeltV2.temp_back and BeltV2.ef_handback_seed,
		"ws2. open_hold, relabel_swap, temp_back, ef_handback_seed all default true")

	# 1. -2 FLOW handback (ticks > 0) followed by idle END_SINK holds cleanly via sink_quiet_out=7.
	for seed_on in [true]:
		var args := PackedStringArray([
			"--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off",
			"--belt-v2-edge-flow=on", "--belt-v2-sink-guess-new=on",
			"--belt-v2-ef-handback-seed=%s" % ("on" if seed_on else "off"),
		])
		BeltV2.read_flags(args)
		_check(BeltV2.ef_handback_seed == seed_on, "ws2. ef_handback_seed=%s parsed" % str(seed_on))
		var su := _setup(9150 if seed_on else 9160, Y + (34816 if seed_on else 36864))
		var ad: RefCounted = su[0]
		var front := int(su[1])
		ad.route([{"t": "bs", "k": 102}])
		# -2 FLOW handback: open run from t=103 for 8 ticks (handback at t=111)
		ad.route_ef({"t": "ef", "k": 111, "part": 1, "parts": 1, "l": [front, 103, -2, 8]})
		# Advance idle END_SINK past sink_quiet_out = 7 (111 + 8 = 119 -> 122) with no reads on front
		ad.route([{"t": "bs", "k": 122}])
		var st_sink: PackedInt64Array = ad.eng.call("sink_state", front)
		var items_122 := _items(ad, front)
		ad.route([{"t": "bs", "k": 140}])
		var items_140 := _items(ad, front)
		if seed_on:
			_check(st_sink.size() == 3 and int(st_sink[0]) == 0 and int(st_sink[2]) == -1 and items_122.size() == 1 and items_140.size() == 1,
				"ws2. ef_handback_seed=on guards idle END_SINK via sink_quiet_out=7 (state=%s 122=%s 140=%s)" % [st_sink, items_122, items_140])
		else:
			_check(st_sink.size() == 3 and int(st_sink[0]) == 1 and items_140.is_empty(),
				"ws2. ef_handback_seed=off preserves legacy unseeded drain (state=%s 140=%s)" % [st_sink, items_140])

	# Also verify default settings + quiet-at=last hold END_SINK cleanly at handback tick 111 with 0 drain past 111
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off", "--belt-v2-quiet-at=last"]))
	var su_def := _setup(9170, Y + 38912)
	var ad_def: RefCounted = su_def[0]
	var f_def := int(su_def[1])
	ad_def.route([{"t": "bs", "k": 102}])
	ad_def.route_ef({"t": "ef", "k": 111, "part": 1, "parts": 1, "l": [f_def, 103, -2, 8]})
	ad_def.route([{"t": "bs", "k": 122}])
	var st_def: PackedInt64Array = ad_def.eng.call("sink_state", f_def)
	var it_def := _items(ad_def, f_def)
	ad_def.route([{"t": "bs", "k": 140}])
	var it_def_140 := _items(ad_def, f_def)
	_check(st_def.size() == 3 and int(st_def[0]) == 0 and it_def == [[91703, 0], [91704, 64]] and it_def_140 == it_def,
		"ws2. default flags + quiet-at=last hold END_SINK cleanly at handback with 0 extra drain (state=%s 122=%s 140=%s)" % [st_def, it_def, it_def_140])

	# 2. relabel_swap=true + temp_back=true leave 0 stranded PROVISIONAL ((1<<51)|(1<<49)) UIDs on conflicting cyclic relabels.
	var ad_rel: RefCounted = BeltV2.new()
	var p_a := lane(9180, 1, 0, Y + 40960, 0)
	var p_b := lane(9181, 1, 1, Y + 40960, 0)
	var ka := int(p_a[0])
	var kb := int(p_b[0])
	ad_rel.route([{"t": "bs", "k": 100, "lm": flat([p_a, p_b]),
		"sl": PackedInt64Array(
			sl(ka, 100, [[91801, 7, 0, 1], [91802, 7, 64, 1], [91803, 7, 128, 1]]) +
			sl(kb, 100, [[91811, 8, 0, 1]])
		)}])
	# Cyclic relabel on p_a plus conflict with kb's 91811 (different item kind 8 vs 7)
	ad_rel.route([{"t": "bs", "k": 101,
		"sl": PackedInt64Array(sl(ka, 101, [[91802, 7, 0, 1], [91811, 7, 64, 1], [91801, 7, 128, 1]]))}])
	var prov_mask: int = (1 << 51) | (1 << 49)
	var stranded_prov := 0
	var all_items: PackedInt64Array = ad_rel.eng.call("items")
	for q in range(0, all_items.size(), 5):
		var uid := int(all_items[q])
		if (uid & prov_mask) == prov_mask:
			stranded_prov += 1
	_check(stranded_prov == 0, "ws2. relabel_swap+temp_back leave 0 stranded PROVISIONAL UIDs (got %d)" % stranded_prov)


func _check(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		fails += 1
		print("FAIL: " + what)


## An east-going lane on tile column i; nxt -1: it leads out of the square (the bridge's `lm` next < 0: a sink).
static func lane(unit: int, line: int, i: int, y: int, nxt: int = 0) -> Array:
	var ex := (i + 1) * 256
	return [unit * 8 + line, 1, 256, SPEED, ex, y, ex - 128, y, ex - 255, y, 0, nxt]


static func flat(recs: Array) -> PackedInt64Array:
	var out := PackedInt64Array()
	for r: Array in recs:
		for v in r:
			out.append(int(v))
	return out


static func sl(key: int, tick: int, items: Array) -> Array:
	var r := [key, tick, items.size()]
	for it: Array in items:
		r.append_array(it)
	return r


func _flags(asy: String, on: bool) -> void:
	var a := PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=" + asy])
	a.append("--belt-v2-edge-flow" if on else "--belt-v2-edge-flow=off")  # on by default (owner): off said explicitly
	BeltV2.read_flags(a)


## The adapter with the run built on tick 100: [adapter, front lane key].
func _setup(unit0: int, yy: int) -> Array:
	var ad: RefCounted = BeltV2.new()
	var run: Array = []
	for i in 4:
		run.append(lane(unit0 + i, 1, i, yy, -1 if i == 3 else 0))
	var front := int(run[3][0])
	var sl_flat := PackedInt64Array()
	sl_flat.append_array(PackedInt64Array(sl(front, 100, [[unit0 * 10 + 1, 7, 0, 1], [unit0 * 10 + 2, 7, 64, 1],
		[unit0 * 10 + 3, 7, 128, 1], [unit0 * 10 + 4, 7, 192, 1]])))
	for i in 3:
		sl_flat.append_array(PackedInt64Array(sl(int(run[i][0]), 100, [])))
	ad.route([{"t": "bs", "k": 100, "lm": flat(run), "sl": sl_flat}])
	# (held where it stands from tick 100, as the bridge's runs leave a lane leading out between them)
	ad.eng.call("sink", 100, front, 2, 0, 0)
	return [ad, front]


func _settle(ad: RefCounted, asy: String) -> void:
	if asy == "on":
		for _i in 4:
			ad.pump()
			ad.kick()
			ad.process(0)
			ad.eng.call("wait")
			ad.pump()
			ad.process(0)
			if ad._held.is_empty() and not bool(ad.eng.call("busy")):
				break


func _items(ad: RefCounted, key: int) -> Array:
	var have: PackedInt64Array = ad.eng.call("piece_items", key)
	var out: Array = []
	for q in range(0, have.size(), 4):
		out.append([int(have[q]), int(have[q + 3])])
	return out


## The runs as the bridge measures them (belt_sim_edge.lua): the front item at 0 leaves (its place + 1, then the next one's
## advance), each tick after the front's advance. Run 1: ticks 103-104 (leave + 8, then 8): 17. Run 2: ticks 108-110: 24.
const RUNS := [[103, 17, 2], [108, 24, 3]]


func _ef(front: int, z: bool) -> Dictionary:
	var l: Array = []
	var prev := [0, 0, 0, 0]
	for r: Array in RUNS:
		var v := [front, int(r[0]), int(r[1]), int(r[2])]
		for j in 4:
			l.append(int(v[j]) - int(prev[j]) if z else int(v[j]))
		prev = v
	var m := {"t": "ef", "k": 111, "part": 1, "parts": 1, "l": l}
	if z:
		m["z"] = 1
	return m


func _two_runs(asy: String, z: bool) -> void:
	_flags(asy, true)
	var s := _setup(500, Y)
	var ad: RefCounted = s[0]
	var front := int(s[1])
	ad.route([{"t": "bs", "k": 102}])
	_settle(ad, asy)
	ad.route_ef(_ef(front, z))
	var tag := "edge flow (async %s, z %s)" % [asy, z]
	var seen := {}
	for t in [104, 106, 110, 116, 130]:
		ad.route([{"t": "bs", "k": t}])
		_settle(ad, asy)
		seen[t] = _items(ad, front)
	# 103: 5001 leaves, 5002 64 -> 56; 104: 48; stands to 107; 108-110: 40, 32, 24; stands after
	_check(seen[104] == [[5002, 48], [5003, 112], [5004, 176]], "%s: run 1 lets 17 go on ticks 103-104 (%s)" % [tag, seen[104]])
	_check(seen[106] == [[5002, 48], [5003, 112], [5004, 176]], "%s: held between the runs (%s)" % [tag, seen[106]])
	_check(seen[110] == [[5002, 24], [5003, 88], [5004, 152]], "%s: run 2 lets 24 go on ticks 108-110 (%s)" % [tag, seen[110]])
	_check(seen[130] == seen[110], "%s: held after the last run (%s)" % [tag, seen[130]])
	var st: PackedInt64Array = ad.eng.call("sink_state", front)
	_check(st.size() == 3 and int(st[2]) >= 110, "%s: the lane owned by the runs (%s)" % [tag, st])
	var ws: Dictionary = ad.eng.call("wire_stats")
	_check(int(ws.get("edge_runs", 0)) == 2, "%s: two runs given to the engine (%s)" % [tag, ws.get("edge_runs")])
	_check(int(ad.counters["ef_runs"]) == 2, "%s: the adapter counted two runs (%s)" % [tag, ad.counters["ef_runs"]])
	_check(bool(ad.eng.call("ledger_ok")), "%s: ledger kept" % tag)


## The open record first (the lane let go from 103), the engine past the run's end; then the closed record: the same end.
func _late(asy: String) -> void:
	_flags(asy, true)
	var s := _setup(520, Y + 2048)
	var ad: RefCounted = s[0]
	var front := int(s[1])
	ad.route([{"t": "bs", "k": 102}])
	_settle(ad, asy)
	ad.route_ef({"t": "ef", "k": 102, "part": 1, "parts": 1, "l": [front, 103, -1, 6]})
	ad.route([{"t": "bs", "k": 106}])
	_settle(ad, asy)
	var mid := _items(ad, front)
	ad.route_ef({"t": "ef", "k": 107, "part": 1, "parts": 1, "l": [front, 103, 17, 2]})
	ad.route([{"t": "bs", "k": 116}])
	_settle(ad, asy)
	var tag := "edge flow, told late (async %s)" % asy
	_check(mid.size() == 3 and int(mid[0][1]) < 48, "%s: the open record lets the lane go (%s)" % [tag, mid])
	var got := _items(ad, front)
	_check(got == [[5202, 48], [5203, 112], [5204, 176]], "%s: the closed record rewinds to the run's own end (%s)" % [tag, got])
	_check(bool(ad.eng.call("ledger_ok")), "%s: ledger kept" % tag)


## Off (before): the same `ef` is not applied; the line does what the wire does without it.
func _off() -> void:
	_flags("off", false)
	var s := _setup(540, Y + 4096)
	var ad: RefCounted = s[0]
	var front := int(s[1])
	ad.route([{"t": "bs", "k": 102}])
	var n := int(ad.route_ef(_ef(front, false)))
	ad.route([{"t": "bs", "k": 110}])
	var got := _items(ad, front)
	_check(n == 0, "edge flow off: nothing routed (%d)" % n)
	_check(got != [[5402, 24], [5403, 88], [5404, 152]], "edge flow off: as before, the runs not followed (%s)" % [got])
	var st: PackedInt64Array = ad.eng.call("sink_state", front)
	_check(st.size() == 3 and int(st[2]) == -1, "edge flow off: the lane not owned (%s)" % st)


## A hand-back: the ownership given back on its tick; a lane not on v2 skipped.
func _hand_back() -> void:
	_flags("off", true)
	var s := _setup(560, Y + 6144)
	var ad: RefCounted = s[0]
	var front := int(s[1])
	ad.route([{"t": "bs", "k": 102}])
	ad.route_ef({"t": "ef", "k": 105, "part": 1, "parts": 1, "l": [front, 103, 17, 2]})
	ad.route([{"t": "bs", "k": 106}])
	var st0: PackedInt64Array = ad.eng.call("sink_state", front)
	ad.route_ef({"t": "ef", "k": 107, "part": 1, "parts": 1, "l": [front, 107, -2, 0, 99999 * 8 + 1, 107, 17, 2]})
	ad.route([{"t": "bs", "k": 110}])
	var st1: PackedInt64Array = ad.eng.call("sink_state", front)
	_check(st0.size() == 3 and int(st0[2]) > 0, "hand-back: owned before (%s)" % st0)
	_check(st1.size() == 3 and int(st1[2]) == -1, "hand-back: the lane given back to the wire (%s)" % st1)
	_check(int(ad.counters["ef_backs"]) == 1 and int(ad.counters["ef_skip"]) == 1,
		"hand-back: one hand-back, the lane not on v2 skipped (%s, %s)" % [ad.counters["ef_backs"], ad.counters["ef_skip"]])
	_check(_items(ad, front) == [[5602, 48], [5603, 112], [5604, 176]], "hand-back with no run under way: still held (%s)" % [_items(ad, front)])


## (edge_flow_end) A run of 8 ticks from 103 (the front item off, the next one at the end after it) handed back under way at tick
## 107, its end told on 113, whole or as its last 4 ticks: the items stand where the game's do. Without that record: too far on.
func _flow_end(asy: String) -> void:
	var at := 570
	for told: Array in [[], [103, 65, 8], [107, 32, 4]]:
		_flags(asy, true)
		var s := _setup(at, Y + 8192 + (at - 570) * 256)
		var ad: RefCounted = s[0]
		var front := int(s[1])
		ad.route([{"t": "bs", "k": 102}])
		ad.route_ef({"t": "ef", "k": 107, "part": 1, "parts": 1, "l": [front, 103, -2, 5]})
		ad.route([{"t": "bs", "k": 112}])
		_settle(ad, asy)
		if not told.is_empty():
			ad.route_ef({"t": "ef", "k": 113, "part": 1, "parts": 1, "l": [front] + told})
		ad.route([{"t": "bs", "k": 113}])
		_settle(ad, asy)
		var got := _items(ad, front)
		var want := [[at * 10 + 2, 0], [at * 10 + 3, 64], [at * 10 + 4, 128]]
		var st: PackedInt64Array = ad.eng.call("sink_state", front)
		if told.is_empty():
			_check(got != want, "flow end not told (async %s): the lane has run on too far (%s)" % [asy, got])
		else:
			_check(got == want and int(st[2]) > 0, "flow end told as %s (async %s): stands where the game's does, owned (%s, %s)" % [told, asy, got, st])
		at += 1


func _whole_preserve_and_switches() -> void:
	# Track A & B adapter defaults, toggles, drawn_square() history, and OUT_WHOLE whole_preserve.
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off"]))
	_check(BeltV2.snap_square and BeltV2.handover_sync and not BeltV2.whole_preserve,
		"busfix: snap_square and handover_sync default true; whole_preserve defaults false")
	var SwitchesScript := preload("res://scripts/switches.gd")
	for sw in ["--belt-v2-snap-square", "--belt-v2-handover-sync", "--belt-v2-relabel-resync", "--belt-v2-whole-preserve"]:
		_check(SwitchesScript.is_known(sw), "busfix: %s registered in switches.gd" % sw)
	var ad_sq: RefCounted = BeltV2.new()
	ad_sq._sq_hist = [[10, Vector3(5.0, 6.0, 24.0)], [15, Vector3(9.0, 10.0, 24.0)]]
	_check(ad_sq.drawn_square(12.0, 20) == Vector3(5.0, 6.0, 24.0) and ad_sq.drawn_square(16.0, 20) == Vector3(9.0, 10.0, 24.0),
		"busfix: BeltV2.drawn_square() tracks historical square for drawn tick")

	for wcg_on: bool in [true]:
		for wp_on: bool in [true, false]:
			var args := PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off",
				"--belt-v2-whole-preserve=%s" % ("on" if wp_on else "off"),
				"--belt-v2-whole-carry-guard=%s" % ("on" if wcg_on else "off")])
			BeltV2.read_flags(args)
			_check(BeltV2.whole_preserve == wp_on, "busfix: whole_preserve flag=%s (wcg=%s)" % [wp_on, wcg_on])
			var ad: RefCounted = BeltV2.new()
			var k_up: int = 920 * 8 + 1
			var k_dn: int = 921 * 8 + 1
			var l_up := [k_up, 1, 256, SPEED, 256, Y + 8192, 128, Y + 8192, 1, Y + 8192, 0, 0]
			var l_dn := [k_dn, 1, 256, SPEED, 512, Y + 8192, 384, Y + 8192, 257, Y + 8192, 0, 0]
			var sl0 := PackedInt64Array()
			sl0.append_array(PackedInt64Array(sl(k_up, 100, [[9201, 7, 29, 1], [9202, 7, 93, 1], [9203, 7, 157, 1], [9204, 7, 221, 1]])))
			sl0.append_array(PackedInt64Array(sl(k_dn, 100, [[9200, 7, 0, 1]])))
			ad.route([{"t": "bs", "k": 100, "lm": flat([l_up, l_dn]), "sl": sl0}])
			# Next tick: downstream read claims 9201..9204 with mixed offsets (deltas differ -> one_delta=false -> OUT_WHOLE L3540) while upstream is unread.
			var sl1 := PackedInt64Array(sl(k_dn, 101, [[9201, 7, 0, 1], [9202, 7, 80, 1], [9203, 7, 144, 1], [9204, 7, 208, 1]]))
			ad.route([{"t": "bs", "k": 101, "sl": sl1}])
			var up_items := _items(ad, k_up)
			var ws: Dictionary = ad.eng.call("wire_stats")
			# whole_carry_guard=off carries 9200 off-piece in moved[] (hiding it from handle_same_line_case_b);
			# whole_carry_guard=on rescues real UID 9200 onto k_up at pos 21 without minting a temp_uid().
			if not wcg_on:
				if wp_on:
					_check(up_items.size() == 4 and int(ws.get("whole_preserved", 0)) == 4 and int(up_items[0][0]) != 9200,
						"busfix: whole_preserve=on (wcg=off) mints 4 temp_uids (%s, preserved=%s)" % [up_items, ws.get("whole_preserved")])
				else:
					_check(up_items.is_empty() and int(ws.get("whole_preserved", 0)) == 0,
						"busfix: whole_preserve=off (wcg=off) empties claimed upstream items (%s, preserved=%s)" % [up_items, ws.get("whole_preserved")])
			else:
				var rescued_9200: bool = up_items.size() >= 1 and up_items[0] == [9200, 21]
				if wp_on:
					_check(rescued_9200 and up_items.size() == 4 and int(ws.get("whole_preserved", 0)) == 3,
						"busfix: whole_preserve=on (wcg=on) rescues real UID 9200 without temp_uid and preserves remaining 3 slots (%s, preserved=%s)" % [up_items, ws.get("whole_preserved")])
				else:
					_check(rescued_9200 and up_items == [[9200, 21]] and int(ws.get("whole_preserved", 0)) == 0,
						"busfix: whole_preserve=off (wcg=on) rescues real UID 9200 without temp_uid (%s, preserved=%s)" % [up_items, ws.get("whole_preserved")])


func _sink_wall_and_inherit() -> void:
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off"]))
	_check(BeltV2.sink_wall_hold and BeltV2.sink_inherit,
		"busfix: sink_wall_hold and sink_inherit default true")
	var SwitchesScript := preload("res://scripts/switches.gd")
	for sw in ["--belt-v2-sink-wall", "--belt-v2-sink-inherit"]:
		_check(SwitchesScript.is_known(sw), "busfix: %s registered in switches.gd" % sw)

	# 1. Held END_SINK at pos=13 stays at 13 across 20 ticks + upstream patch, while trailing item closes gap to 77.
	for sw_wall in [true, false]:
		BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off",
			"--belt-v2-sink-keep=off", "--belt-v2-sink-wall=%s" % ("on" if sw_wall else "off")]))
		var ad: RefCounted = BeltV2.new()
		var base_u := 930 if sw_wall else 935
		var l_up := lane(base_u, 1, 0, Y + 10240, 0)
		var l_fr := lane(base_u + 1, 1, 1, Y + 10240, -1)
		var kf := int(l_fr[0])
		var ku := int(l_up[0])
		var sl0 := PackedInt64Array()
		sl0.append_array(PackedInt64Array(sl(kf, 100, [[base_u * 10 + 1, 7, 13, 1]])))
		sl0.append_array(PackedInt64Array(sl(ku, 100, [[base_u * 10 + 2, 7, 140, 1]])))
		ad.route([{"t": "bs", "k": 100, "lm": flat([l_up, l_fr]), "sl": sl0}])
		ad.route([{"t": "bs", "k": 101, "sl": PackedInt64Array(sl(kf, 101, [[base_u * 10 + 1, 7, 13, 1]]))}])
		ad.route([{"t": "bs", "k": 102, "sl": PackedInt64Array(sl(kf, 102, [[base_u * 10 + 1, 7, 13, 1]]))}])
		ad.route([{"t": "bs", "k": 146}])
		var got := _items(ad, kf)
		if sw_wall:
			_check(got == [[base_u * 10 + 1, 13], [base_u * 10 + 2, 77]],
				"sink_wall=on: front stays at 13 and trailing stops at 77 (%s)" % [got])
			# Surviving upstream patch keeps sink_wall=13
			var l_tail := lane(base_u + 2, 1, -1, Y + 10240, 0)
			ad.route([{"t": "bs", "k": 148, "lm": flat([l_tail, l_up, l_fr]),
				"sl": PackedInt64Array(sl(int(l_tail[0]), 148, []))}])
			ad.route([{"t": "bs", "k": 158}])
			var got_patch := _items(ad, kf)
			_check(got_patch == [[base_u * 10 + 1, 13], [base_u * 10 + 2, 77]],
				"sink_wall=on: survives patch without creeping to 0 (%s)" % [got_patch])
			# Freeing via moving front clears sink_wall
			ad.route([{"t": "bs", "k": 160, "sl": PackedInt64Array(sl(kf, 160, [[base_u * 10 + 1, 5, 5, 1], [base_u * 10 + 2, 7, 69, 1]]))}])
			# (one read 8 on after 58 ticks shows a creeping lane as well as one that starts: the creep rule lets it go those 8;
			# the next, 48 on in 6 ticks, shows it running)
			ad.route([{"t": "bs", "k": 166, "sl": PackedInt64Array(sl(kf, 166, [[base_u * 10 + 2, 7, 21, 1]]))}])
			ad.route([{"t": "bs", "k": 176}])
			var freed := _items(ad, kf)
			_check(freed.size() <= 1, "sink_wall=on: EV_SINK mode=1 clears wall and drains (%s)" % [freed])
		else:
			_check(got == [[base_u * 10 + 1, 0], [base_u * 10 + 2, 64]],
				"sink_wall=off: legacy creeps front to 0 (%s)" % [got])

	# 2. edge_flow budget-0 handback -> SINK_QUIET_TICKS preserves pos=13.
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off"]))
	var ad_ef: RefCounted = BeltV2.new()
	var ef_u := lane(940, 1, 0, Y + 12288, -1)
	var ef_k := int(ef_u[0])
	ad_ef.route([{"t": "bs", "k": 100, "lm": flat([ef_u]),
		"sl": PackedInt64Array(sl(ef_k, 100, [[9401, 7, 13, 1], [9402, 7, 77, 1]]))}])
	ad_ef.eng.call("sink", 100, ef_k, 2, 0, 1000)
	ad_ef.route_ef({"t": "ef", "k": 102, "part": 1, "parts": 1, "l": [ef_k, 102, -2, 0]})
	ad_ef.route([{"t": "bs", "k": 120}])
	_check(_items(ad_ef, ef_k) == [[9401, 13], [9402, 77]],
		"sink_wall=on: edge_flow handback -> SINK_QUIET_TICKS holds at 13 (%s)" % [_items(ad_ef, ef_k)])

	# 3. sink_inherit: extending a free or held END_SINK line across patch keeps its state.
	for sw_inh in [true, false]:
		BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off",
			"--belt-v2-sink-keep=off", "--belt-v2-sink-inherit=%s" % ("on" if sw_inh else "off")]))
		var ad_i: RefCounted = BeltV2.new()
		var bu := 950 if sw_inh else 960
		# Held lane extended by new front piece
		var p_old := lane(bu, 1, 0, Y + 14336, -1)
		var k_old := int(p_old[0])
		ad_i.route([{"t": "bs", "k": 100, "lm": flat([p_old]),
			"sl": PackedInt64Array(sl(k_old, 100, [[bu * 10 + 1, 7, 13, 1]]))}])
		ad_i.route([{"t": "bs", "k": 101, "sl": PackedInt64Array(sl(k_old, 101, [[bu * 10 + 1, 7, 13, 1]]))}])
		ad_i.route([{"t": "bs", "k": 102, "sl": PackedInt64Array(sl(k_old, 102, [[bu * 10 + 1, 7, 13, 1]]))}])
		var p_old_joined := lane(bu, 1, 0, Y + 14336, 0)
		var p_new := lane(bu + 1, 1, 1, Y + 14336, -1)
		var k_new := int(p_new[0])
		ad_i.route([{"t": "bs", "k": 104, "lm": flat([p_old_joined, p_new])}])
		var st_ext: PackedInt64Array = ad_i.eng.call("sink_state", k_new)
		if sw_inh:
			_check(st_ext.size() == 3 and int(st_ext[0]) == 0,
				"sink_inherit=on: extended held END_SINK stays held (%s)" % st_ext)
		else:
			_check(st_ext.size() == 3 and int(st_ext[0]) == 1,
				"sink_inherit=off: extended held END_SINK resets free (%s)" % st_ext)
		# Free moving lane shrunk back stays free (k=106 marks k_new read; k=107 empty read frees k_new via sink_seen before shrink at k=108)
		ad_i.route([{"t": "bs", "k": 106, "sl": PackedInt64Array(sl(k_new, 106, []))}])
		ad_i.route([{"t": "bs", "k": 107, "sl": PackedInt64Array(sl(k_new, 107, []))}])
		_check(int(ad_i.eng.call("sink_state", k_new)[0]) == 1,
			"sink_inherit=%s: empty front read frees END_SINK before shrink" % sw_inh)
		ad_i.route([{"t": "bs", "k": 108, "lm": flat([p_old]), "dr": PackedInt64Array([k_new])}])
		var st_shr: PackedInt64Array = ad_i.eng.call("sink_state", k_old)
		_check(st_shr.size() == 3 and int(st_shr[0]) == 1,
			"sink_inherit=%s: shrunk free END_SINK stays free (%s)" % [sw_inh, st_shr])


func _wall_quiet() -> void:
	var Sw := preload("res://scripts/switches.gd")
	_check(Sw.is_known("--belt-v2-wall-quiet"), "wall_quiet: switch registered")
	# 1. Backed-up END_CLOSED resting at wall=0: +3 backward shift suppressed by wall_quiet=4, d=5 or =off applies.
	for sw_on in [true, false]:
		var flag := "--belt-v2-wall-quiet=4" if sw_on else "--belt-v2-wall-quiet=off"
		BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off", flag]))
		_check(BeltV2.wall_quiet == (4 if sw_on else 0), "wall_quiet=%s parsed" % str(sw_on))
		var ad: RefCounted = BeltV2.new()
		var bu := 970 if sw_on else 980
		var p := lane(bu, 1, 0, Y + 16384, 0)
		var kp := int(p[0])
		ad.route([{"t": "bs", "k": 100, "lm": flat([p]),
			"sl": PackedInt64Array(sl(kp, 100, [[bu * 10 + 1, 7, 0, 1], [bu * 10 + 2, 7, 64, 1]]))}])
		# Step to 105 (front rests at 0); read at 105 claims items at [3, 67] (+3 curve-rounding phase)
		ad.route([{"t": "bs", "k": 105,
			"sl": PackedInt64Array(sl(kp, 105, [[bu * 10 + 1, 7, 3, 1], [bu * 10 + 2, 7, 67, 1]]))}])
		var ws: Dictionary = ad.eng.call("wire_stats")
		if sw_on:
			_check(int(ws.get("wall_quiet_skips", 0)) >= 1 and _items(ad, kp) == [[bu * 10 + 1, 0], [bu * 10 + 2, 64]],
				"wall_quiet=4: suppresses +3 shift on closed wall=0 (%s)" % [ws])
			# Step d=5 (> 4): NOT suppressed
			ad.route([{"t": "bs", "k": 106,
				"sl": PackedInt64Array(sl(kp, 106, [[bu * 10 + 1, 7, 5, 1], [bu * 10 + 2, 7, 69, 1]]))}])
			_check(_items(ad, kp) == [[bu * 10 + 1, 5], [bu * 10 + 2, 69]],
				"wall_quiet=4: +5 shift > threshold still applies (%s)" % [_items(ad, kp)])
		else:
			_check(int(ws.get("wall_quiet_skips", 0)) == 0 and _items(ad, kp) == [[bu * 10 + 1, 3], [bu * 10 + 2, 67]],
				"wall_quiet=off: +3 shift applies as before (%s)" % [_items(ad, kp)])

	# 2. Held END_SINK at sink_wall=13 skips +3 shift ([16, 80]); free END_SINK does NOT skip +3 shift.
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off"]))
	var ad_s: RefCounted = BeltV2.new()
	var ps := lane(985, 1, 0, Y + 18432, -1)
	var ks := int(ps[0])
	ad_s.route([{"t": "bs", "k": 100, "lm": flat([ps]),
		"sl": PackedInt64Array(sl(ks, 100, [[9851, 7, 13, 1], [9852, 7, 77, 1]]))}])
	ad_s.route([{"t": "bs", "k": 101, "sl": PackedInt64Array(sl(ks, 101, [[9851, 7, 13, 1], [9852, 7, 77, 1]]))}])
	ad_s.route([{"t": "bs", "k": 102, "sl": PackedInt64Array(sl(ks, 102, [[9851, 7, 13, 1], [9852, 7, 77, 1]]))}])
	ad_s.route([{"t": "bs", "k": 108, "sl": PackedInt64Array(sl(ks, 108, [[9851, 7, 16, 1], [9852, 7, 80, 1]]))}])
	var wss: Dictionary = ad_s.eng.call("wire_stats")
	_check(int(wss.get("wall_quiet_skips", 0)) >= 1 and _items(ad_s, ks) == [[9851, 13], [9852, 77]],
		"wall_quiet=4: held END_SINK at sink_wall=13 skips +3 shift (%s)" % [wss])

	var ad_f: RefCounted = BeltV2.new()
	var pf := lane(986, 1, 0, Y + 20480, -1)
	var kf := int(pf[0])
	ad_f.route([{"t": "bs", "k": 100, "lm": flat([pf]),
		"sl": PackedInt64Array(sl(kf, 100, [[9861, 7, 100, 1]]))}])
	ad_f.route([{"t": "bs", "k": 102, "sl": PackedInt64Array(sl(kf, 102, [[9861, 7, 87, 1]]))}])
	var wsf: Dictionary = ad_f.eng.call("wire_stats")
	_check(int(wsf.get("wall_quiet_skips", 0)) == 0 and _items(ad_f, kf) == [[9861, 87]],
		"wall_quiet=4: free END_SINK never skips +3 shift (%s)" % [wsf])


func _shift_no_overlap() -> void:
	var Sw := preload("res://scripts/switches.gd")
	_check(Sw.is_known("--belt-v2-shift-no-overlap"), "shift_no_overlap: switch registered")
	Sw.set_test_args(PackedStringArray())
	_check(Sw.belt_v2_shift_no_overlap() == true, "shift_no_overlap: defaults true in Switches")
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off"]))
	var ad0: RefCounted = BeltV2.new()
	_check(bool(ad0.eng.call("get_shift_no_overlap")) == true, "shift_no_overlap: engine defaults true")
	ad0.eng.call("set_shift_no_overlap", false)
	_check(bool(ad0.eng.call("get_shift_no_overlap")) == false, "shift_no_overlap: setter false works")
	ad0.eng.call("set_shift_no_overlap", true)
	_check(bool(ad0.eng.call("get_shift_no_overlap")) == true, "shift_no_overlap: setter true works")

	# (b) Packed 3-piece line (p0 -> p1 -> p2) with a covered non-R item on p1 (pos=13) and a -64 shift on p1.
	for sw_on in [true, false]:
		var flag := "--belt-v2-shift-no-overlap=on" if sw_on else "--belt-v2-shift-no-overlap=off"
		BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off",
			"--belt-v2-shift-packed=off", "--belt-v2-packed-quiet=off", flag]))
		_check(BeltV2.shift_no_overlap == sw_on, "shift_no_overlap=%s parsed" % str(sw_on))
		var ad: RefCounted = BeltV2.new()
		var bu := 1010 if sw_on else 1020
		var b_y := Y + (24576 if sw_on else 26624)
		var p2 := lane(bu + 2, 1, 2, b_y, 0)
		var k2 := int(p2[0])
		var p1 := lane(bu + 1, 1, 1, b_y, k2)
		var k1 := int(p1[0])
		var p0 := lane(bu, 1, 0, b_y, k1)
		var k0 := int(p0[0])
		ad.route([{"t": "bs", "k": 100, "lm": flat([p0, p1, p2]),
			"sl": PackedInt64Array(
				sl(k0, 100, [[bu * 10 + 1, 7, 13, 1], [bu * 10 + 2, 7, 77, 1], [bu * 10 + 3, 7, 141, 1], [bu * 10 + 4, 7, 205, 1]]) +
				sl(k1, 100, [[bu * 10 + 9, 7, 13, 1], [bu * 10 + 5, 7, 77, 1], [bu * 10 + 6, 7, 141, 1], [bu * 10 + 7, 7, 205, 1]]) +
				sl(k2, 100, [[bu * 10 + 11, 7, 13, 1], [bu * 10 + 12, 7, 77, 1], [bu * 10 + 13, 7, 141, 1]])
			)}])
		# Two reads on p1: t=100 puts bu*10+9 in covered; t=101 shifts rest -64 onto [13,77,141,205].
		ad.route([{"t": "bs", "k": 101,
			"sl": PackedInt64Array(
				sl(k1, 100, [[bu * 10 + 9, 7, 13, 1], [bu * 10 + 5, 7, 77, 1], [bu * 10 + 6, 7, 141, 1], [bu * 10 + 7, 7, 205, 1]]) +
				sl(k1, 101, [[bu * 10 + 5, 7, 13, 1], [bu * 10 + 6, 7, 77, 1], [bu * 10 + 7, 7, 141, 1], [bu * 10 + 1, 7, 205, 1]])
			)}])
		var got := _items(ad, k1)
		var min_gap := 999999
		for q in range(got.size() - 1):
			min_gap = mini(min_gap, int(got[q + 1][1]) - int(got[q][1]))
		if sw_on:
			_check(min_gap >= 64 and got == [[bu * 10 + 5, 13], [bu * 10 + 6, 77], [bu * 10 + 7, 141], [bu * 10 + 1, 205]],
				"shift_no_overlap=on: no stack on p1 (%s)" % [got])
		else:
			_check(min_gap < 64, "shift_no_overlap=off: reproduces stacked items (%s)" % [got])

	# (c) BUS_SHIFT_FRONT | BUS_SHIFT_FILL provisional item (temp_uid) at target of a subsequent shift.
	# Legacy behavior requires --belt-v2-sink-shift-cap=off; new default (=on) disables BUS_SHIFT_FILL on END_SINK.
	for sw_on in [true, false]:
		var sw_flag := "--belt-v2-shift-no-overlap=on" if sw_on else "--belt-v2-shift-no-overlap=off"
		BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off",
			"--belt-v2-shift-packed=off", "--belt-v2-packed-quiet=off", "--belt-v2-shift-front=fill",
			sw_flag]))
		BeltV2.sink_shift_cap = false  # the old side, kept for this case
		var ad_f: RefCounted = BeltV2.new()
		var bu := 1030 if sw_on else 1040
		var b := bu * 10
		var b_y := Y + (28672 if sw_on else 30720)
		var pf1 := lane(bu + 1, 1, 1, b_y, -1)
		var kf1 := int(pf1[0])
		var pf0 := lane(bu, 1, 0, b_y, kf1)
		var kf0 := int(pf0[0])
		ad_f.route([{"t": "bs", "k": 100, "lm": flat([pf1, pf0]),
			"sl": PackedInt64Array(
				sl(kf1, 100, [[b + 1, 7, 13, 1], [b + 2, 7, 77, 1], [b + 3, 7, 141, 1], [b + 4, 7, 205, 1]])
				+ sl(kf0, 100, []))
		}])
		ad_f.eng.call("sink", 100, kf1, 2, 0, 0)
		# +128 shift on pf0 leaves b+1@13, b+2@77, b+3@141 kept -> BUS_SHIFT_FILL inserts temp_1@205 (pf1) and temp_2@269 (pf0).
		ad_f.route([{"t": "bs", "k": 101,
			"sl": PackedInt64Array(sl(kf0, 101, [[b + 4, 7, 77, 1]]))}])
		var ws_fill: Dictionary = ad_f.eng.call("wire_stats")
		_check(int(ws_fill.get("shift_front_filled", 0)) >= 1,
			"shift_no_overlap prep (sw=%s, sink_shift_cap=off): shift_front_filled >= 1 (%s)" % [sw_on, ws_fill])
		# Read pf0 [b+4@77] only: clears temp_2@269 so b+4@333 is in Block 1 (> 64 behind temp_1@205 in Block 0).
		ad_f.route([{"t": "bs", "k": 102,
			"sl": PackedInt64Array(sl(kf0, 102, [[b + 4, 7, 77, 1]]))}])
		# -77 shift of b+4 (333->256) on Block 1 puts b+4@256 within 51 < 64 of unshifted temp_1@205 (Block 0).
		ad_f.route([{"t": "bs", "k": 103,
			"sl": PackedInt64Array(sl(kf0, 103, [[b + 4, 7, 0, 1]]))}])
		var got_f := _items(ad_f, kf1)
		for row: Array in _items(ad_f, kf0):
			got_f.append([int(row[0]), int(row[1]) + 256])
		var ws_f: Dictionary = ad_f.eng.call("wire_stats")
		var min_gap_f := 999999
		for q in range(got_f.size() - 1):
			min_gap_f = mini(min_gap_f, int(got_f[q + 1][1]) - int(got_f[q][1]))
		if sw_on:
			_check(int(ws_f.get("shift_overlap_drops", 0)) >= 1 and min_gap_f >= 64
				and got_f == [[b + 1, 13], [b + 2, 77], [b + 3, 141], [b + 4, 256]],
				"shift_no_overlap=on (sink_shift_cap=off): drops colliding provisional fill item (%s, %s)" % [got_f, ws_f])
		else:
			_check(min_gap_f < 64,
				"shift_no_overlap=off (sink_shift_cap=off): preserves legacy temp_uid stacking (%s, %s)" % [got_f, ws_f])

	# (c2) With --belt-v2-sink-shift-cap=on (new default), BUS_SHIFT_FILL is disabled on END_SINK.
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off",
		"--belt-v2-shift-packed=off", "--belt-v2-packed-quiet=off", "--belt-v2-shift-front=fill",
		"--belt-v2-sink-shift-cap=on", "--belt-v2-shift-no-overlap=on"]))
	var ad_cap: RefCounted = BeltV2.new()
	var bu_cap := 1050
	var b_cap := bu_cap * 10
	var b_y_cap := Y + 32768
	var pc1 := lane(bu_cap + 1, 1, 1, b_y_cap, -1)
	var kc1 := int(pc1[0])
	var pc0 := lane(bu_cap, 1, 0, b_y_cap, kc1)
	var kc0 := int(pc0[0])
	ad_cap.route([{"t": "bs", "k": 100, "lm": flat([pc1, pc0]),
		"sl": PackedInt64Array(
			sl(kc1, 100, [[b_cap + 1, 7, 13, 1], [b_cap + 2, 7, 77, 1], [b_cap + 3, 7, 141, 1], [b_cap + 4, 7, 205, 1]])
			+ sl(kc0, 100, []))
	}])
	ad_cap.eng.call("sink", 100, kc1, 2, 0, 0)
	ad_cap.route([{"t": "bs", "k": 101,
		"sl": PackedInt64Array(sl(kc0, 101, [[b_cap + 4, 7, 77, 1]]))}])
	var ws_cap_fill: Dictionary = ad_cap.eng.call("wire_stats")
	_check(int(ws_cap_fill.get("shift_front_filled", 0)) == 0,
		"sink_shift_cap=on: disables BUS_SHIFT_FILL on END_SINK (%s)" % [ws_cap_fill])
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off"]))
