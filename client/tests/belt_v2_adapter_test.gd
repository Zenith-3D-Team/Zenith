extends SceneTree
## Belt v2's v1-wire adapter and router (belt_v2_adapter.gd, --belt-engine=v2), headless, on made-up `bs` updates:
##
##   godot --headless --audio-driver Dummy --path client -s res://tests/belt_v2_adapter_test.gd
##
## 1. The switch: v2 by default from 0.3.3 (read_flags with nothing: engine_v2 on, wanted() and v2_active_for([]) true), v1 with --belt-engine=v1, v2 with --belt-engine=v2.
## 2. Router: a plain run of belts goes to v2 whole; a network with a splitter, a side-load or a circuit-switched belt
##    stays on v1 whole; v1 gets the update without the v2 lanes' records (lm, sl, pc, ew, dl) and with its own.
## 3. A network on v2 that gains a splitter moves back to v1 in that update: v1 gets its lanes' `lm` and their items as
##    the engine has them (an `sl`), nothing of it stays on v2, and it stays on v1 after.
## 4. Reads compared, not applied: a read the engine agrees with is SAME (nothing written), an item new behind the line
##    is one PORT event, a read whose items are all off by one amount is a SHIFT of their block, anything else is the
##    WHOLE line; after each the piece holds the read's items; the ledger never breaks.
## 5. The draw window's lines and the readout's counters.
## 6. (--belt-v2-predict-takes) an inserter's pick (`ie` kind 1) off a packed standing line takes the hindmost item of its
##    kind on the lane its hand is over on the pick's tick: the line behind closes up on the game's ticks, and the read
##    after agrees (SAME); off (before): the line stands till the read, which corrects it.
## (Every section but the last runs with --belt-v2-async=off, its counters read right after each update; the last shows
## the worker leaves the same engine and counters.)
## Skips (exit 0) without the native library. Exit 1 at the first failure.

const NativeLibrary := preload("res://scripts/native_library.gd")
const BeltV2 := preload("res://scripts/world/belt_v2_adapter.gd")
const BeltItems := preload("res://scripts/world/belt_items.gd")
const BeltLinesDraw := preload("res://scripts/world/belt_lines_draw.gd")
const Probing := preload("res://scripts/debug/probing.gd")
const Switches := preload("res://scripts/switches.gd")

const Y := 10820
const SPEED := 8

var fails := 0
var checks := 0


func _initialize() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_exists("BeltLinesNative"):
		print("belt_v2_adapter_test: SKIP (no native library with BeltLinesNative)")
		quit(0)
		return
	_switch()
	# (M1's router: splitter and side-load networks on v1; with the junction rules in the engine M2's router is the default,
	# tested in belt_v2_router_m2_test)
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off", "--belt-v2-junctions=off", "--belt-v2-stopped=v1"]))
	_router()
	_demote()
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off"]))
	_compare()
	_drawing()
	_snap_ticks()
	_sink_stand()
	_shift_keep()
	_fill()
	_drain()
	_stand_hold()
	_sink_first()
	_set_live()
	_sink_first_held()
	_drill_puts()
	_drain_tier()
	_stand_early()
	_quiet_redo()
	_put_backdate()
	_drill_named_ahead()
	_drill_sched_order_async()
	_drill_spot()
	_quiet_at()
	_shift_run()
	_track_round_flags()
	_async_same()
	_fresh_reads()
	_nonblock_large_world()
	_count_native_parity()
	_count_fallback_budget()
	_flags_and_parts()
	_predict_takes()
	_predict_takes_within()
	_m5_spaceage_adapter()
	_sink_keep_defaults()
	_row_flow_adaptive()
	_zdrop_non_expiry_slow_speed()
	await _v2_position_of()
	BeltV2.read_flags(PackedStringArray())
	print("belt_v2_adapter_test: %d checks, %d failures" % [checks, fails])
	print("belt_v2_adapter_test: %s" % ("PASS" if fails == 0 else "FAIL"))
	quit(1 if fails > 0 else 0)


func _check(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		fails += 1
		print("FAIL: " + what)


## An east-going belt lane on tile column i: [key, kind, length, step, x0, y0 (exit), xm, ym, x1, y1 (entry), extra, next].
static func lane(unit: int, line: int, i: int, y: int = Y, kind: int = 1, nxt: int = 0, speed: int = SPEED) -> Array:
	var ex := (i + 1) * 256
	return [unit * 8 + line, kind, 256, speed, ex, y, ex - 128, y, ex - 255, y, 0, nxt]


static func flat(recs: Array) -> PackedInt64Array:
	var out := PackedInt64Array()
	for r: Array in recs:
		for v in r:
			out.append(int(v))
	return out


## An `sl` record: key, tick, items [uid, item, pos, stack]...
static func sl(key: int, tick: int, items: Array) -> Array:
	var r := [key, tick, items.size()]
	for it: Array in items:
		r.append_array(it)
	return r


static func keys_of(list: Variant, stride: int) -> Array:
	var out: Array = []
	if list == null:
		return out
	for i in range(0, list.size(), stride):
		out.append(int(list[i]))
	return out


static func sl_keys(list: Variant) -> Array:
	var out: Array = []
	if list == null:
		return out
	var i := 0
	while i + 2 < list.size():
		out.append(int(list[i]))
		i += 3 + 4 * int(list[i + 2])
	return out


func _switch() -> void:
	var fresh_eng: RefCounted = ClassDB.instantiate("BeltLinesNative")
	_check(bool(fresh_eng.call("get_det_split")), "fresh BeltLinesNative starts with det_split=true")
	BeltV2.read_flags(PackedStringArray())
	_check(BeltV2.engine_v2 and BeltV2.wanted(), "v2 by default from 0.3.3 (v1 is the --belt-engine=v1 fallback)")
	_check(BeltV2.v2_active_for(PackedStringArray()), "v2_active_for: v2 by default")
	_check(BeltV2.v2_active_for(PackedStringArray(["--belt-engine=v2"])), "v2_active_for: --belt-engine=v2")
	_check(not BeltV2.v2_active_for(PackedStringArray(["--belt-engine=v1"])), "v2_active_for: --belt-engine=v1 opts out")
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2"]))
	_check(BeltV2.det_split, "BeltV2.det_split defaults to true")
	var ad_def: RefCounted = BeltV2.new()
	_check(bool(ad_def.eng.call("get_det_split")), "BeltV2 default engine keeps det_split=true")
	BeltV2.read_flags(PackedStringArray(["--belt-v2-det-split=off"]))
	_check(not BeltV2.det_split, "--belt-v2-det-split=off Master Fallback sets BeltV2.det_split=false")
	var ad_off: RefCounted = BeltV2.new()
	_check(not bool(ad_off.eng.call("get_det_split")), "--belt-v2-det-split=off disables det_split on BeltV2 engine")
	BeltV2.read_flags(PackedStringArray())
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v1"]))
	_check(not BeltV2.engine_v2 and not BeltV2.wanted(), "--belt-engine=v1")
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2"]))
	_check(BeltV2.engine_v2 and BeltV2.wanted(), "--belt-engine=v2")
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v1", "--belt-engine=v2"]))
	_check(BeltV2.engine_v2 and BeltV2.wanted(), "last flag wins: v1 then v2")
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-engine=v1"]))
	_check(not BeltV2.engine_v2 and not BeltV2.wanted(), "last flag wins: v2 then v1")


# A packet marker must die with the input and output dictionaries. A leaked
# reference to the unfiltered packet keeps its payload alive after routing.
func _filtered_packet_marker(ad: RefCounted, key: int) -> WeakRef:
	var marker := RefCounted.new()
	var packet := {"t": "bs", "k": 100, "marker": marker, "sl": PackedInt64Array([key, 100, 0])}
	var filtered: Array = ad.eng.call("parts_for_v1", [packet], ad.get("_rt"), false)
	_check(filtered.size() == 1 and filtered[0]["sl"].is_empty(), "filtered out the v2 read")
	_check(packet["sl"].size() == 3, "filter left the input packet intact")
	return weakref(marker)


func _router() -> void:
	var ad: RefCounted = BeltV2.new()
	# network A: units 10-13, a plain run east on row Y (one lane each)
	var a_lanes: Array = []
	for i in 4:
		a_lanes.append(lane(10 + i, 1, i))
	# network B: units 20-22 on row Y + 2048, a splitter input lane in it (kind 5)
	var b_lanes: Array = [lane(20, 1, 0, Y + 2048), lane(21, 1, 1, Y + 2048), lane(22, 1, 2, Y + 2048, 5)]
	# network C: units 30-31 on row Y + 4096, unit 32 side-loads into unit 31 (a south-going lane ending at its middle)
	var c_lanes: Array = [lane(30, 1, 0, Y + 4096), lane(31, 1, 1, Y + 4096)]
	var sx := 1 * 256 + 128
	c_lanes.append([32 * 8 + 1, 1, 256, SPEED, sx, Y + 4096 - 100, sx, Y + 4096 - 228, sx, Y + 4096 - 355, 0, 0])
	# network D: units 40-41 on row Y + 6144, unit 41 circuit-connected (`of`)
	var d_lanes: Array = [lane(40, 1, 0, Y + 6144), lane(41, 1, 1, Y + 6144)]
	var all: Array = a_lanes + b_lanes + c_lanes + d_lanes
	var reads: Array = []
	for r: Array in all:
		reads.append(sl(int(r[0]), 100, [[int(r[0]) * 100, 7, 128, 1]]))
	var sl_flat := PackedInt64Array()
	for r: Array in reads:
		for v in r:
			sl_flat.append(int(v))
	var msg := {"t": "bs", "k": 100, "lm": flat(all), "sl": sl_flat, "of": PackedInt64Array([41, 1]),
		"pc": flat([[a_lanes[0][0], 100, 1, 128, 128], [b_lanes[0][0], 100, 1, 128, 128]])}
	var out: Array = ad.route([msg])
	var v1: Dictionary = out[0]
	var marker := _filtered_packet_marker(ad, int(a_lanes[0][0]))
	_check(marker.get_ref() == null, "parts_for_v1 released the original packet")
	for r: Array in a_lanes:
		_check(ad.has_v2(int(r[0])), "plain run on v2: %d" % int(r[0]))
	for r: Array in b_lanes + c_lanes + d_lanes:
		_check(ad.has_v1(int(r[0])), "network with splitter / side-load / circuit on v1: %d" % int(r[0]))
	var v1_lm := keys_of(v1.get("lm"), 12)
	var v1_sl := sl_keys(v1.get("sl"))
	var v1_pc := keys_of(v1.get("pc"), 5)
	for r: Array in a_lanes:
		_check(not (int(r[0]) in v1_lm) and not (int(r[0]) in v1_sl), "v2 lane's lm and sl not given to v1: %d" % int(r[0]))
	_check(not (int(a_lanes[0][0]) in v1_pc), "v2 lane's pc not given to v1")
	for r: Array in b_lanes + c_lanes + d_lanes:
		_check(int(r[0]) in v1_lm and int(r[0]) in v1_sl, "v1 lane's lm and sl kept: %d" % int(r[0]))
	_check(int(b_lanes[0][0]) in v1_pc, "v1 lane's pc kept")
	_check(int(ad.counters["lanes_v2"]) == 4 and int(ad.counters["lanes_v1"]) == 8, "lanes counted: %s" % ad.counters)
	_check(int(ad.eng.call("line_count")) == 1, "the plain run is one line: %d" % int(ad.eng.call("line_count")))
	var li := int(ad.eng.call("line_of", int(a_lanes[0][0])))
	_check(int(ad.eng.call("line_info", li)[5]) == 4, "its 4 items")
	# dl: a v2 lane's drop isn't v1's
	out = ad.route([{"t": "bs", "k": 106, "dl": PackedInt64Array([a_lanes[3][0], b_lanes[0][0]])}])
	var dl1 := keys_of(out[0].get("dl"), 1)
	_check(not (int(a_lanes[3][0]) in dl1) and int(b_lanes[0][0]) in dl1, "dl: v2 lane left out, v1 lane kept: %s" % [dl1])
	_check(not ad.has_v2(int(a_lanes[3][0])) and int(ad.eng.call("line_of", int(a_lanes[3][0]))) < 0, "dropped v2 lane gone from the engine")
	# draw window: the bridge's square
	ad.route([{"t": "bs", "k": 112, "fx": 512, "fy": Y, "fr": 8}])
	_check(ad.lines_drawn().size() == 1, "the line in the square is drawn: %s" % ad.lines_drawn())
	ad.route([{"t": "bs", "k": 118, "fx": 512, "fy": Y + 100000, "fr": 8}])
	_check(ad.lines_drawn().is_empty(), "none out of the square")
	# (--belt-v2-lines-cache) the table is the engine's after the last rebuild/patch, and the C++ cached filter equals asking
	# every lane again, for squares in, out and at the edge
	_check(ad.get("_lc_gen") == [ad.generation, ad.patch_gen] and ad.line_cache_size() == ad.v2_count(),
		"lines cache written with the engine: %s" % [ad.get("_lc_gen")])
	for sq: Vector3 in [Vector3(2.0, Y / 256.0, 8.0), Vector3(2.0, Y / 256.0 + 9.0, 8.0), Vector3(40.0, Y / 256.0, 1.0), Vector3(0.0, 0.0, -1.0)]:
		ad.square = sq
		BeltV2.lines_cache = true
		var cached_native: PackedInt64Array = ad.lines_drawn()
		ad.set("_drawn_key", [])
		BeltV2.lines_cache = false
		var asked: PackedInt64Array = ad.lines_drawn()
		ad.set("_drawn_key", [])
		ad.set("_lc_gen", [])
		BeltV2.lines_cache = true
		_check(cached_native == asked, "lines cache (C++ lines_in_router) = asking each lane at %s: %s vs %s" % [sq, cached_native, asked])
	_check(bool(ad.eng.call("ledger_ok")) and int(ad.counters["ledger_breaks"]) == 0, "ledger")


func _demote() -> void:
	var ad: RefCounted = BeltV2.new()
	var run: Array = []
	for i in 3:
		run.append(lane(50 + i, 1, i))
	var reads := PackedInt64Array()
	for r: Array in run:
		for v in sl(int(r[0]), 200, [[int(r[0]) * 10, 7, 64, 1]]):
			reads.append(int(v))
	ad.route([{"t": "bs", "k": 200, "lm": flat(run), "sl": reads}])
	_check(ad.v2_count() == 3, "run on v2")
	# a splitter input loads at the run's front (tile 3): the network moves back to v1
	var spl := lane(53, 1, 3, Y, 5)
	var out: Array = ad.route([{"t": "bs", "k": 206, "lm": flat([spl])}])
	var v1: Dictionary = out[0]
	var lm_keys := keys_of(v1.get("lm"), 12)
	var sl_k := sl_keys(v1.get("sl"))
	for r: Array in run:
		_check(int(r[0]) in lm_keys and int(r[0]) in sl_k, "moved back: v1 gets lm and sl of %d" % int(r[0]))
		_check(ad.has_v1(int(r[0])) and not ad.has_v2(int(r[0])), "moved back: on v1 %d" % int(r[0]))
	_check(int(spl[0]) in lm_keys, "the splitter lane itself to v1")
	_check(int(ad.counters["demoted"]) == 3, "3 lanes moved back: %d" % int(ad.counters["demoted"]))
	_check(int(ad.eng.call("line_count")) == 0, "nothing left on v2")
	# the items v1 gets are the engine's, moved on 6 ticks at speed 8 (64 -> 16)
	var sl_v: Variant = v1.get("sl")
	var total := 0
	var ticks_ok := true
	var front_pos := -1
	var i := 0
	while i + 2 < sl_v.size():
		ticks_ok = ticks_ok and int(sl_v[i + 1]) == 206
		total += int(sl_v[i + 2])
		if int(sl_v[i]) == int(run[2][0]) and int(sl_v[i + 2]) == 1:
			front_pos = int(sl_v[i + 5])
		i += 3 + 4 * int(sl_v[i + 2])
	_check(ticks_ok and total == 3 and front_pos == 16, "moved-back reads are the engine's at the update's tick: %s" % [sl_v])
	# the splitter leaves: the network stays on v1 (one way in M1)
	ad.route([{"t": "bs", "k": 212, "dl": PackedInt64Array([spl[0]])}])
	_check(ad.has_v1(int(run[0][0])) and ad.v2_count() == 0, "stays on v1 once moved")


## A read built from the engine's own items on `key` now (as the bridge would read the game if the engine is right).
static func engine_read(ad: RefCounted, key: int, tick: int) -> Array:
	var have: PackedInt64Array = ad.eng.call("piece_items", key)  # [uid, kind, stack, pos]
	var items: Array = []
	for q in range(0, have.size(), 4):
		items.append([have[q], have[q + 1], have[q + 3], have[q + 2]])
	return sl(key, tick, items)


func _compare() -> void:
	for cpa_on: bool in [true]:
		var cpa_flag := "--belt-v2-cross-piece-ask=%s" % ("on" if cpa_on else "off")
		BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off", cpa_flag]))
		var ad: RefCounted = BeltV2.new()
		var run: Array = []
		for i in 4:
			run.append(lane(60 + i, 1, i))
		var back := int(run[0][0])
		var mid := int(run[2][0])
		var front := int(run[3][0])
		# items spaced 80 apart on the two front lanes, nothing at the back (a dead end at the front)
		var reads := PackedInt64Array()
		for v in sl(front, 300, [[1, 7, 40, 1], [2, 7, 120, 1], [3, 7, 200, 1]]):
			reads.append(int(v))
		for v in sl(mid, 300, [[4, 7, 24, 1], [5, 7, 104, 1], [6, 7, 184, 1]]):
			reads.append(int(v))
		for v in sl(back, 300, []) + sl(int(run[1][0]), 300, []):
			reads.append(int(v))
		ad.route([{"t": "bs", "k": 300, "lm": flat(run), "sl": reads}])
		ad.route([{"t": "bs", "k": 306}])
		# SAME: the engine's own items read at 306, handed over in the update of 312
		var r_same := engine_read(ad, mid, 306)
		ad.route([{"t": "bs", "k": 312, "sl": flat([r_same])}])
		_check(int(ad.counters["same"]) == 1 and int(ad.counters["compared"]) == 1, "an agreeing read is SAME (cpa=%s): %s" % [cpa_on, ad.counters])
		# PORT: an item new behind the line (on its back piece)
		var r_port := engine_read(ad, back, 312)
		(r_port as Array).append_array([100, 7, 200, 1])
		r_port[2] = int(r_port[2]) + 1
		ad.route([{"t": "bs", "k": 318, "sl": flat([r_port])}])
		_check(int(ad.counters["port"]) == 1, "an item new at the back is one PORT event (cpa=%s): %s" % [cpa_on, ad.counters])
		var have: PackedInt64Array = ad.eng.call("piece_items", back)
		_check(have.size() >= 4 and 100 in Array(have), "the put item is on the back piece (cpa=%s)" % cpa_on)
		# SHIFT: every item of the middle piece 8 further on than the engine has them
		ad.route([{"t": "bs", "k": 324}])
		var r_shift := engine_read(ad, mid, 324)
		var n := int(r_shift[2])
		_check(n > 0, "items on the middle piece to shift (cpa=%s)" % cpa_on)
		for q in n:
			r_shift[3 + q * 4 + 2] = int(r_shift[3 + q * 4 + 2]) - 8
		ad.route([{"t": "bs", "k": 330, "sl": flat([r_shift])}])
		_check(int(ad.counters["shift"]) == 1, "all items off by one amount is a SHIFT (cpa=%s): %s" % [cpa_on, ad.counters])
		# WHOLE: items in another order and places
		ad.route([{"t": "bs", "k": 336}])
		var r_whole := sl(mid, 336, [[4, 7, 10, 1], [77, 9, 60, 1], [5, 7, 200, 1], [78, 9, 240, 1]])
		ad.route([{"t": "bs", "k": 342, "sl": flat([r_whole])}])
		_check(int(ad.counters["whole"]) == 1, "anything else is the WHOLE line (cpa=%s): %s" % [cpa_on, ad.counters])
		# a read older than the engine's tick (within the window) is compared at its own tick: the engine goes back to it
		var r_old := engine_read(ad, mid, 342)
		ad.route([{"t": "bs", "k": 348}])
		ad.route([{"t": "bs", "k": 354, "sl": flat([r_old])}])
		_check(int(ad.counters["same"]) == 2, "a late read compared at its tick (cpa=%s): %s" % [cpa_on, ad.counters])
		_check(int(ad.counters["stale"]) == 0, "nothing stale (cpa=%s)" % cpa_on)
		# a read older than the window: stale, nothing written
		var r_stale := sl(mid, 200, [[999, 7, 10, 1]])
		ad.route([{"t": "bs", "k": 360, "sl": flat([r_stale])}])
		_check(int(ad.counters["stale"]) == 1, "older than the window: stale (cpa=%s)" % cpa_on)
		# checks: a pc that agrees, one that differs (asked for again, once)
		var hv: PackedInt64Array = ad.eng.call("piece_items", mid)
		var cnt := hv.size() / 4
		var pc_ok := [mid, 360, cnt, hv[3] if cnt > 0 else -1, hv[hv.size() - 1] if cnt > 0 else -1]
		ad.route([{"t": "bs", "k": 366, "pc": flat([pc_ok])}])
		_check(int(ad.counters["checks"]) == 1 and int(ad.counters["checks_differ"]) == 0, "an agreeing check (cpa=%s): %s" % [cpa_on, ad.counters])
		ad.route([{"t": "bs", "k": 372, "pc": flat([[mid, 372, cnt + 3, 0, 250]])}])
		var asks_got: PackedInt64Array = ad.take_asks()
		# Unconditional drops_unread_front -> queue_same_line_ask (lines_v2_wire.cpp:5665) also queues `front`
		# during the earlier r_shift on `mid`, so both cross_piece_ask=off and =on return [mid, front].
		_check(int(ad.counters["checks_differ"]) == 1 and asks_got == PackedInt64Array([mid, front]),
			"a differing check asks for the lane + unread emptied neighbor (cross_piece_ask=%s, got %s)" % [cpa_on, asks_got])
		ad.route([{"t": "bs", "k": 378, "pc": flat([[mid, 378, cnt + 3, 0, 250]])}])
		_check(ad.take_asks().is_empty(), "asked at most once in 60 ticks (cpa=%s)" % cpa_on)
		_check(bool(ad.eng.call("ledger_ok")) and int(ad.counters["ledger_breaks"]) == 0, "ledger never breaks (cpa=%s)" % cpa_on)
		_check(bool(ad.eng.call("check_blocks")), "blocks as stored (cpa=%s)" % cpa_on)
		_check(ad.log_line().begins_with("[belt-v2] lines 1 "), "log line (cpa=%s): %s" % [cpa_on, ad.log_line()])
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off"]))


## (belt/v2-m1) belt_items.gd's v2 drawing path: the lanes on v2 as pieces with the pack's lane offset (v1's
## belt_lane_inset.gd), the node attached to the adapter's engine, the items of the lines in the square placed there.
func _drawing() -> void:
	var ad: RefCounted = BeltV2.new()
	var run: Array = []
	for i in 4:
		run.append(lane(70 + i, 1, i))
	var sl_flat := PackedInt64Array()
	for r: Array in run:
		sl_flat.append_array(PackedInt64Array(sl(int(r[0]), 200, [[int(r[0]) * 100, 7, 128, 1]])))
	ad.route([{"t": "bs", "k": 200, "lm": flat(run), "sl": sl_flat, "fx": 512, "fy": Y, "fr": 16}])
	var meta := BeltItems.v2_pieces_meta(ad, 0.16)
	_check(meta.size() == 40, "pieces: one a lane on v2, 10 numbers each (%d)" % meta.size())
	# Factorio's lane 0.234 from the belt's middle moved to 0.16: y 10820 -> 10839 (towards 10880, the tile's middle)
	var ys := {}
	for i in range(0, meta.size(), 10):
		ys[int(meta[i + 5])] = true
	_check(ys.keys() == [10839], "pieces moved to the pack's lane offset: %s" % [ys.keys()])
	var node: Node3D = BeltLinesDraw.new()
	root.add_child(node)
	if not node.call("available"):
		_check(false, "BeltLinesDrawNative in the native library")
		return
	node.call("attach", ad.eng)
	node.call("set_pieces", meta)
	node.call("set_height", 0.2)
	ad.process(0)
	node.call("frame", ad.lines_drawn(), float(ad.eng.call("tick")), null)
	var pts: Array = node.call("truth_points", PackedFloat32Array([-1.0e6, -1.0e6, 1.0e6, 1.0e6]))
	var n := 0
	var on_lane := true
	for k: Array in pts:
		var xz: PackedInt32Array = k[1]  # (x, z pairs in 1/256 tile)
		n += xz.size() / 2
		for q in range(1, xz.size(), 2):
			on_lane = on_lane and absi(xz[q] - 10839) <= 1
	_check(n == 4, "the line's 4 items drawn (%d)" % n)
	_check(on_lane, "drawn on the moved lane")
	# (round 3, --belt-v2-cull) a view rect away from the line: nothing evaluated or drawn; over it: all 4 again
	var t := float(ad.eng.call("tick"))
	node.call("frame", ad.lines_drawn(), t, null, Vector4(100.0, 100.0, 120.0, 120.0))
	var far_pts: Array = node.call("truth_points", PackedFloat32Array([-1.0e6, -1.0e6, 1.0e6, 1.0e6]))
	_check(far_pts.is_empty(), "cull: a view rect away from the line draws none of it (%d kinds)" % far_pts.size())
	node.call("frame", ad.lines_drawn(), t, null, Vector4(0.0, 40.0, 4.0, 44.0))
	var near_n := 0
	for k: Array in node.call("truth_points", PackedFloat32Array([-1.0e6, -1.0e6, 1.0e6, 1.0e6])):
		near_n += (k[1] as PackedInt32Array).size() / 2
	_check(near_n == 4, "cull: a view rect over the line draws its 4 items (%d)" % near_n)
	node.queue_free()


## (belt/v2-m1 round 2, --belt-v2-snap) Lanes new to v2 read on different ticks of one update are made where each
## read was on its own tick: a lane read 5 ticks before the update has its item 5 steps on by the update's tick.
## (bus round 2, --belt-v2-fresh-reads) Two new lanes in one update, the back one read twice: on 298 with an item near its
## exit and on 300 without it (it crossed), the front one only on 298 (before it came). Made from each lane's newest read
## the item is in neither (lost); made from the oldest with the newer compared after it, it is on the front lane.
func _fresh_reads() -> void:
	for mode in ["old", "all"]:
		BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off",
			"--belt-v2-fresh-reads=" + mode]))
		var ad: RefCounted = BeltV2.new()
		var run: Array = []
		for i in 3:
			run.append(lane(90 + i, 1, i, Y + 12288))
		var sl_flat := PackedInt64Array()
		sl_flat.append_array(PackedInt64Array(sl(int(run[0][0]), 298, [])))
		sl_flat.append_array(PackedInt64Array(sl(int(run[1][0]), 298, [[9101, 7, 4, 1]])))
		sl_flat.append_array(PackedInt64Array(sl(int(run[2][0]), 298, [])))
		sl_flat.append_array(PackedInt64Array(sl(int(run[1][0]), 300, [])))
		ad.route([{"t": "bs", "k": 300, "lm": flat(run), "sl": sl_flat}])
		var where := int(ad.eng.call("find_uid", 9101))
		var front := int(ad.eng.call("line_of", int(run[2][0])))
		var have: PackedInt64Array = ad.eng.call("piece_items", int(run[2][0]))
		if mode == "all":
			_check(where >= 0 and where == front and have.size() == 4 and int(have[0]) == 9101,
				"fresh-reads=all: the item read on 298 at the back lane's exit is on the front lane at 300 (%s)" % [have])
		else:
			_check(where < 0, "fresh-reads=old: as before, only each lane's newest read is kept and the item is lost (%d)" % where)
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off"]))


func _snap_ticks() -> void:
	for mode in ["tick", "now"]:
		BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off", "--belt-v2-snap=" + mode]))
		var ad: RefCounted = BeltV2.new()
		var run: Array = []
		for i in 3:
			run.append(lane(80 + i, 1, i, Y + 8192))
		var sl_flat := PackedInt64Array()
		# the back lane read on tick 295 with its item at 200, the others on tick 300 (empty)
		sl_flat.append_array(PackedInt64Array(sl(int(run[0][0]), 295, [[9001, 7, 200, 1]])))
		sl_flat.append_array(PackedInt64Array(sl(int(run[1][0]), 300, [])))
		sl_flat.append_array(PackedInt64Array(sl(int(run[2][0]), 300, [])))
		ad.route([{"t": "bs", "k": 300, "lm": flat(run), "sl": sl_flat}])
		var have: PackedInt64Array = ad.eng.call("piece_items", int(run[0][0]))
		var pos := int(have[3]) if have.size() >= 4 else -1
		if mode == "tick":
			_check(int(ad.eng.call("tick")) == 300 and pos == 200 - 5 * SPEED, "snap=tick: read on 295 at 200, at 300 it is at %d (%d)" % [200 - 5 * SPEED, pos])
		else:
			_check(pos == 200, "snap=now: as before, the read's place on the update's tick (%d)" % pos)
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off"]))



## (round 3, --belt-v2-sink-stand) A draining loader that stops: the game's front item stands at the lane's end (a
## running drain takes an item the tick after it is seen at 40 or less, so one never stands there). One read with the
## front at 0 holds the line from the tick the item reached the end: the engine keeps it there (it had taken it 4 ticks
## before the read) and its line stays held with no read after. Off: one read is not enough, the item comes back as a
## port put and the free sink takes it again.
func _sink_stand() -> void:
	for mode in ["on", "off"]:
		BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off", "--belt-v2-sink-stand=" + mode]))
		var ad: RefCounted = BeltV2.new()
		var yy := Y + 10240
		var run: Array = []
		for i in 3:
			run.append(lane(90 + i, 1, i, yy))
		var ex := 3 * 256 + 128
		var ldr := [93 * 8 + 1, 7, 128, SPEED, ex, yy, ex - 64, yy, ex - 127, yy, 0, 0]
		run.append(ldr)
		var sl_flat := PackedInt64Array()
		sl_flat.append_array(PackedInt64Array(sl(int(ldr[0]), 100, [[5001, 7, 40, 1]])))
		for r: Array in run.slice(0, 3):
			sl_flat.append_array(PackedInt64Array(sl(int(r[0]), 100, [])))
		ad.route([{"t": "bs", "k": 100, "lm": flat(run), "sl": sl_flat}])
		# the loader stopped: on tick 110 the item stands at its lane's end (it got there on tick 105)
		ad.route([{"t": "bs", "k": 110, "sl": PackedInt64Array(sl(int(ldr[0]), 110, [[5001, 7, 0, 1]]))}])
		ad.route([{"t": "bs", "k": 116}])
		var have: PackedInt64Array = ad.eng.call("piece_items", int(ldr[0]))
		var li := int(ad.eng.call("line_of", int(ldr[0])))
		var info: Array = Array(ad.eng.call("line_info", li))
		var free := int(info[7])  # 7: sink free (8, appended later, is the front's place)
		var kept := have.size() >= 4 and int(have[0]) == 5001 and int(have[3]) == 0
		if mode == "on":
			_check(kept and free == 0, "sink-stand: one read at the end holds the line, the item kept at 0 (%s, sink free %d)" % [have, free])
		else:
			_check(not kept and free == 1, "sink-stand=off: as before, one read is not a stop (%s, sink free %d)" % [have, free])
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off"]))


## (round 5) Three belts east into a loader draining into a chest (the loader is the line's front), `items` the reads of
## tick 100 as [lane index (3 the loader), [[uid, kind, pos, stack], ...]] a lane; returns [adapter, loader key, keys].
func _drain_line(ad: RefCounted, yy: int, unit0: int, items: Array, speed: int = SPEED) -> Array:
	var run: Array = []
	for i in 3:
		run.append(lane(unit0 + i, 1, i, yy, 1, 0, speed))
	var ex := 3 * 256 + 128
	var ldr := [(unit0 + 3) * 8 + 1, 7, 128, speed, ex, yy, ex - 64, yy, ex - 127, yy, 0, 0]
	run.append(ldr)
	var sl_flat := PackedInt64Array()
	for i in 4:
		var its: Array = []
		for e: Array in items:
			if int(e[0]) == i:
				its = e[1]
		sl_flat.append_array(PackedInt64Array(sl(int(run[i][0]), 100, its)))
	ad.route([{"t": "bs", "k": 100, "lm": flat(run), "sl": sl_flat}])
	var keys: Array = []
	for r: Array in run:
		keys.append(int(r[0]))
	return keys


func _sink_free(ad: RefCounted, key: int) -> int:
	var info: Array = Array(ad.eng.call("line_info", int(ad.eng.call("line_of", key))))
	return int(info[7])  # 7: sink free (8, appended later, is the front's place)


## (round 5, --belt-v2-drain) A draining loader takes its front item the tick after it is at 40 or less from the end (the
## game's rule): read at 40 on tick 100, gone on 101. end (before): still there, at 32.
func _drain() -> void:
	for mode in ["game", "end"]:
		BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off", "--belt-v2-drain=" + mode,
			"--belt-v2-drain-tier=off"]))
		var ad: RefCounted = BeltV2.new()
		var keys := _drain_line(ad, Y + 14336, 110, [[3, [[5101, 7, 40, 1]]]])
		ad.route([{"t": "bs", "k": 101}])
		var have: PackedInt64Array = ad.eng.call("piece_items", int(keys[3]))
		if mode == "game":
			_check(have.is_empty(), "drain=game: the front item at 40 taken the next tick (%s)" % have)
		else:
			_check(have.size() == 4 and int(have[3]) == 32, "drain=end: as before, the item still on the loader at 32 (%s)" % have)
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off"]))


## (round 5, --belt-v2-stand-hold) The loader stops (a read at the end holds the line), takes one more and stops again: a
## read on tick 140 with the next item standing at the end. on: still held. off (before): the other item read as the
## front moving, the line let go.
func _stand_hold() -> void:
	for mode in ["on", "off"]:
		BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off", "--belt-v2-stand-hold=" + mode]))
		var ad: RefCounted = BeltV2.new()
		var keys := _drain_line(ad, Y + 16384, 120, [[3, [[5201, 7, 40, 1]]], [2, [[5202, 7, 40, 1]]]])
		var ldr := int(keys[3])
		ad.route([{"t": "bs", "k": 110, "sl": PackedInt64Array(sl(ldr, 110, [[5201, 7, 0, 1]]))}])
		var held := _sink_free(ad, ldr) == 0
		ad.route([{"t": "bs", "k": 140, "sl": PackedInt64Array(sl(ldr, 140, [[5202, 7, 0, 1]]))}])
		var free := _sink_free(ad, ldr)
		if mode == "on":
			_check(held and free == 0, "stand-hold: another item standing at the end keeps the line held (sink free %d)" % free)
		else:
			_check(held and free == 1, "stand-hold=off: as before, the line let go (sink free %d)" % free)
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off"]))


## (round 5, --belt-v2-sink-first, off by default) Four packed items run into the loader, which stops on tick 110 (its front item at 40
## then, not taken); the queue closes up behind it. One update brings a read of the belt behind (tick 119) and the
## loader's read (tick 120) showing the stop. on: the
## stop is decided first, so both reads are the same as the engine (no correction, the four items kept). off (before):
## the belt's read was compared with the line still running and corrected.
func _sink_first() -> void:
	for mode in ["on", "off"]:
		BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off", "--belt-v2-sink-first=" + mode]))
		var ad: RefCounted = BeltV2.new()
		var keys := _drain_line(ad, Y + 18432, 130, [[3, [[5301, 7, 120, 1]]], [2, [[5302, 7, 56, 1], [5303, 7, 120, 1], [5304, 7, 184, 1]]]])
		# (the loader's front read running on tick 105: the stop's search in the engine's history starts there)
		ad.route([{"t": "bs", "k": 106, "sl": PackedInt64Array(sl(int(keys[3]), 105, [[5301, 7, 80, 1]]))}])
		var c0: int = ad.counters["port"] + ad.counters["shift"] + ad.counters["whole"]
		var sl_flat := PackedInt64Array(sl(int(keys[2]), 119, [[5303, 7, 0, 1], [5304, 7, 64, 1]]))
		sl_flat.append_array(PackedInt64Array(sl(int(keys[3]), 120, [[5301, 7, 0, 1], [5302, 7, 64, 1]])))
		ad.route([{"t": "bs", "k": 122, "sl": sl_flat}])
		var corr: int = ad.counters["port"] + ad.counters["shift"] + ad.counters["whole"] - c0
		var n := int(Array(ad.eng.call("line_info", int(ad.eng.call("line_of", int(keys[3])))))[5])
		if mode == "on":
			_check(corr == 0 and n == 4, "sink-first: both reads the same as the engine, 4 items kept (corrections %d, items %d)" % [corr, n])
		else:
			_check(corr > 0, "sink-first=off: as before, the belt's read corrected against the running line (corrections %d)" % corr)
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off"]))


## (round 7, --belt-v2-sink-first=held, the default) the modes: held by default (sink-first only for lines held now,
## lines_v2_wire.cpp sink_first_held), off neither, on every line as round 5's on.
func _sink_first_held() -> void:
	BeltV2.read_flags(PackedStringArray())
	_check(BeltV2.sink_first and BeltV2.sink_first_held, "sink-first: held by default")
	BeltV2.read_flags(PackedStringArray(["--belt-v2-sink-first=off"]))
	_check(not BeltV2.sink_first and not BeltV2.sink_first_held, "sink-first=off: neither")
	BeltV2.read_flags(PackedStringArray(["--belt-v2-sink-first=on"]))
	_check(BeltV2.sink_first and not BeltV2.sink_first_held, "sink-first=on: every line, as round 5's on")
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off"]))


## (round 7, belt_truth.py --toggle "<t>:client:v2_sink_first=on") set_live turns a switch on a running adapter: the
## sink-first case above with the adapter made with it off, then turned on before the reads; the reads are then the
## same as the engine (without set_live they are corrected, as sink-first=off above).
func _set_live() -> void:
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off", "--belt-v2-sink-first=off"]))
	var ad: RefCounted = BeltV2.new()
	var keys := _drain_line(ad, Y + 30720, 330, [[3, [[5321, 7, 120, 1]]], [2, [[5322, 7, 56, 1], [5323, 7, 120, 1], [5324, 7, 184, 1]]]])
	ad.route([{"t": "bs", "k": 106, "sl": PackedInt64Array(sl(int(keys[3]), 105, [[5321, 7, 80, 1]]))}])
	var said: String = ad.set_live("sink_first", true)
	var c0: int = ad.counters["port"] + ad.counters["shift"] + ad.counters["whole"]
	var sl_flat := PackedInt64Array(sl(int(keys[2]), 119, [[5323, 7, 0, 1], [5324, 7, 64, 1]]))
	sl_flat.append_array(PackedInt64Array(sl(int(keys[3]), 120, [[5321, 7, 0, 1], [5322, 7, 64, 1]])))
	ad.route([{"t": "bs", "k": 122, "sl": sl_flat}])
	var corr: int = ad.counters["port"] + ad.counters["shift"] + ad.counters["whole"] - c0
	_check(corr == 0 and said == "v2 sink_first on" and BeltV2.sink_first,
		"set_live: sink-first turned on while running, the reads the same as the engine (%s; corrections %d)" % [said, corr])
	_check(ad.set_live("nonesuch", true).begins_with("unknown"), "set_live: an unknown name is refused")
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off"]))


## (round 6, --belt-v2-drain-tier) The take as measured on every tier: yellow (8 a tick) last seen at 8, so an item read at
## 40 on tick 100 is still on the loader on 101 (at 32) and one read at 8 is gone. off (round 5): 40 or less taken on
## every tier, so the yellow item at 40 went at once.
func _drain_tier() -> void:
	for mode in ["on", "off"]:
		BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off", "--belt-v2-drain-tier=" + mode]))
		var ad: RefCounted = BeltV2.new()
		var keys := _drain_line(ad, Y + 22528, 160, [[3, [[5401, 7, 40, 1]]]])
		ad.route([{"t": "bs", "k": 101}])
		var have: PackedInt64Array = ad.eng.call("piece_items", int(keys[3]))
		var ad2: RefCounted = BeltV2.new()
		var keys2 := _drain_line(ad2, Y + 23552, 170, [[3, [[5402, 7, 8, 1]]]])
		ad2.route([{"t": "bs", "k": 101}])
		var have2: PackedInt64Array = ad2.eng.call("piece_items", int(keys2[3]))
		if mode == "on":
			_check(have.size() == 4 and int(have[3]) == 32 and have2.is_empty(),
				"drain-tier: yellow at 40 still there at 32, at 8 taken (%s / %s)" % [have, have2])
		else:
			_check(have.is_empty(), "drain-tier=off: as round 5, the yellow item at 40 taken at once (%s)" % have)
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off"]))


## (round 6, --belt-v2-stand-early) A blue (24 a tick) draining loader's line running; the bridge reads its front on
## tick 106 with the front item at 16 (at 40 a tick before and not taken: the loader stopped). on: held at once. off
## (round 5): only a front at 0 holds it, so the line still runs.
func _stand_early() -> void:
	for mode in ["on", "off"]:
		BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off", "--belt-v2-stand-early=" + mode]))
		var ad: RefCounted = BeltV2.new()
		var keys := _drain_line(ad, Y + 24576, 180, [[3, [[5501, 7, 112, 1]]], [2, [[5502, 7, 0, 1], [5503, 7, 64, 1]]]], 24)
		var ldr := int(keys[3])
		ad.route([{"t": "bs", "k": 104, "sl": PackedInt64Array(sl(ldr, 103, [[5501, 7, 40, 1]]))}])
		ad.route([{"t": "bs", "k": 105, "sl": PackedInt64Array(sl(ldr, 104, [[5501, 7, 16, 1]]))}])
		var free := _sink_free(ad, ldr)
		if mode == "on":
			_check(free == 0, "stand-early: a blue front read at 16 (not taken) holds the line (sink free %d)" % free)
		else:
			_check(free == 1, "stand-early=off: as round 5, the line still runs (sink free %d)" % free)
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off"]))


## (round 6, --belt-v2-quiet-redo) A packed yellow queue into a draining loader; its front read last on tick 101 (5601 at
## 16), then nothing for 30 ticks, so the engine holds it from quiet time at tick 101 (5601 kept). The game took 5601
## and stopped with 5602 at the end: the front read on tick 131 says so. on: the guess is taken back and the line held
## where the engine had 5602 reach the end, so the read is the same as the engine (no correction). off (round 5): the
## hold stays at 100 and the read is a correction.
func _quiet_redo() -> void:
	for mode in ["on", "off"]:
		BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off", "--belt-v2-quiet-redo=" + mode]))
		var ad: RefCounted = BeltV2.new()
		var keys := _drain_line(ad, Y + 25600, 190, [[3, [[5601, 7, 24, 1], [5602, 7, 88, 1]]], [2, [[5603, 7, 24, 1], [5604, 7, 88, 1]]]])
		var ldr := int(keys[3])
		ad.route([{"t": "bs", "k": 102, "sl": PackedInt64Array(sl(ldr, 101, [[5601, 7, 16, 1], [5602, 7, 80, 1]]))}])
		for k in range(107, 131, 6):
			ad.route([{"t": "bs", "k": k}])
		var c0: int = ad.counters["port"] + ad.counters["shift"] + ad.counters["whole"]
		ad.route([{"t": "bs", "k": 132, "sl": PackedInt64Array(sl(ldr, 131, [[5602, 7, 0, 1], [5603, 7, 64, 1]]))}])
		var corr: int = ad.counters["port"] + ad.counters["shift"] + ad.counters["whole"] - c0
		var ws: Dictionary = ad.eng.call("wire_stats")
		var have: PackedInt64Array = ad.eng.call("piece_items", ldr)
		if mode == "on":
			_check(int(ws.get("quiet_redos", 0)) == 1 and corr == 0 and _sink_free(ad, ldr) == 0 and have.size() == 8 and int(have[0]) == 5602,
				"quiet-redo: the quiet hold taken back, held at 5602, the read the same (redos %d, corrections %d, %s)" % [int(ws.get("quiet_redos", 0)), corr, have])
		else:
			_check(int(ws.get("quiet_redos", 0)) == 0 and corr > 0, "quiet-redo=off: as round 5, the read corrected (corrections %d)" % corr)
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off"]))


## (round 6, --belt-v2-put-backdate) A drill drops onto a lane at 200 on tick 110, 48 in front of an item it slows. A
## twin engine told the put on its tick gives the game's lane on tick 116; the engine under test, not told, gets that
## read. on: the put back-dated to 110 (the walk slows the item behind as the twin's), the read the same as the engine
## (one port event, no shift). off (round 5): the put on the read's tick and the item behind shifted back.
func _put_backdate() -> void:
	var yy := Y + 26624
	var run: Array = []
	for i in 3:
		run.append(lane(200 + i, 1, i, yy))
	var key := int(run[1][0])
	var twin: RefCounted = BeltV2.new()
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off"]))
	var sl0 := PackedInt64Array()
	for r: Array in run:
		sl0.append_array(PackedInt64Array(sl(int(r[0]), 100, [[5701, 7, 248, 1]] if int(r[0]) == key else [])))
	twin.route([{"t": "bs", "k": 100, "lm": flat(run), "sl": sl0}])
	twin.eng.call("schedule", PackedInt64Array([0, 110, key, 200, 5702, 7, 1, 0]))
	twin.route([{"t": "bs", "k": 116}])
	var game: PackedInt64Array = twin.eng.call("piece_items", key)
	var items: Array = []
	for q in range(0, game.size(), 4):
		items.append([int(game[q]), 7, int(game[q + 3]), 1])
	for mode in ["on", "off"]:
		BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off", "--belt-v2-put-backdate=" + mode]))
		var ad: RefCounted = BeltV2.new()
		ad.route([{"t": "bs", "k": 100, "lm": flat(run), "sl": sl0}])
		ad.eng.call("set_put_spots", PackedInt64Array([key, 200]))
		var c0: int = ad.counters["shift"] + ad.counters["whole"]
		ad.route([{"t": "bs", "k": 117, "sl": PackedInt64Array(sl(key, 116, items))}])
		var sh: int = ad.counters["shift"] + ad.counters["whole"] - c0
		var ws: Dictionary = ad.eng.call("wire_stats")
		if mode == "on":
			_check(items.size() == 2 and int(ws.get("puts_backdated", 0)) == 1 and sh == 0,
				"put-backdate: the drill's put back-dated, no shift (game %s, back-dated %d, shifts %d)" % [game, int(ws.get("puts_backdated", 0)), sh])
		else:
			_check(int(ws.get("puts_backdated", 0)) == 0, "put-backdate=off: as round 5, nothing back-dated (shifts %d)" % sh)
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off"]))


## (round 5, --belt-v2-drill-puts) A drill on a plain line (no reads of it): its source (`ss`) and a check (`sv`) saying
## its next put goes unread; the engine puts ours on that tick at the source's place, and the put's check renames it to
## the game's item in place. reads (before): nothing is put.
func _drill_puts() -> void:
	for mode in ["unread", "reads"]:
		BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off", "--belt-v2-drill-puts=" + mode]))
		var ad: RefCounted = BeltV2.new()
		var yy := Y + 20480
		var run: Array = []
		for i in 3:
			run.append(lane(140 + i, 1, i, yy))
		var sl_flat := PackedInt64Array()
		for r: Array in run:
			sl_flat.append_array(PackedInt64Array(sl(int(r[0]), 100, [])))
		ad.route([{"t": "bs", "k": 100, "lm": flat(run), "sl": sl_flat}])
		var key := int(run[0][0])  # the back lane
		var sid := 777 * 8 + 1
		var rq := 16777216 / 20  # a put every 20 ticks
		# ss: [id, kind, lane, pos, item, stack, rq, p0q, t0, seq, state]; t0 100, progress 0: puts on ticks 122, 142, ...
		var ss := PackedInt64Array([sid, 1, key, 200, 7, 1, rq, 0, 100, 1, 0])
		# sv of put 1 (tick 122, the game's 6001 at 200), saying the next (142) goes unread: [id, seq, tick, hit + 4,
		# count, front, new uid, its pos, state, p0q, t0, rq]
		var sv := PackedInt64Array([sid, 1, 122, 1 + 4, 1, 200, 6001, 200, 0, 0, 100, rq])
		ad.route([{"t": "bs", "k": 124, "ss": ss, "sv": sv}])
		ad.route([{"t": "bs", "k": 143}])
		var have: PackedInt64Array = ad.eng.call("piece_items", key)
		var ours := -1
		for q in range(0, have.size(), 4):
			if int(have[q]) >= (1 << 50):
				ours = q
		if mode == "unread":
			_check(ours >= 0 and int(have[ours + 3]) == 200 - SPEED, "drill-puts: our put on tick 142 at 200, moved one step by 143 (%s)" % have)
			var sv2 := PackedInt64Array([sid, 2, 142, 1, 1, 200, 6002, 200, 0, 0, 100, rq])
			ad.route([{"t": "bs", "k": 148, "sv": sv2}])
			var after: PackedInt64Array = ad.eng.call("piece_items", key)
			var named := false
			var left := false
			for q in range(0, after.size(), 4):
				named = named or (int(after[q]) == 6002 and int(after[q + 3]) == 200 - 6 * SPEED)
				left = left or int(after[q]) >= (1 << 50)
			_check(named and not left, "drill-puts: the check renamed ours to the game's 6002 in place (%s)" % after)
		else:
			_check(ours < 0, "drill-puts=reads: as before, nothing put from the schedule (%s)" % have)
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off"]))


## Three east lanes and a drill on the back one: ss (drop place `lp`, a put every 20 ticks from 122) and the check of put
## 122 (the game's 6001 at `gpos0`, the next unread). Returns [adapter, back lane key, drill id, rq].
func _drill_setup(yy: int, unit0: int, lp: int, gpos0: int) -> Array:
	var ad: RefCounted = BeltV2.new()
	var run: Array = []
	for i in 3:
		run.append(lane(unit0 + i, 1, i, yy))
	var sl_flat := PackedInt64Array()
	for r: Array in run:
		sl_flat.append_array(PackedInt64Array(sl(int(r[0]), 100, [])))
	ad.route([{"t": "bs", "k": 100, "lm": flat(run), "sl": sl_flat}])
	var key := int(run[0][0])
	var sid := unit0 * 8 + 1
	var rq := 16777216 / 20
	var ss := PackedInt64Array([sid, 1, key, lp, 7, 1, rq, 0, 100, 1, 0])
	var sv := PackedInt64Array([sid, 1, 122, 1 + 4, 1, gpos0, 6001, gpos0, 0, 0, 100, rq])
	ad.route([{"t": "bs", "k": 124, "ss": ss, "sv": sv}])
	return [ad, key, sid, rq]


## (round 8, --belt-v2-drill-fix; --belt-v2-sched-order) The check of put 142 comes in the update that also plans it,
## with the engine still before 142 (it observes after the plan: live, every check is ahead of the engine), naming the
## game's 6002 at 192, 8 behind our put's place.
## - drill-fix=place: on tick 142 ours is replaced by 6002 at 192.
## - drill-fix=rename + sched-order=on: EV_RENAME queues on tick 142 after EV_PUT, renaming ours to 6002 at 200.
## - drill-fix=rename + sched-order=off (round 7): renamed on the engine's tick (136), where ours isn't put yet.
func _drill_named_ahead() -> void:
	var cases := [
		["place", "on"],
		["rename", "on"],
		["rename", "off"],
	]
	for c: Array in cases:
		var mode: String = str(c[0])
		var ord: String = str(c[1])
		BeltV2.read_flags(PackedStringArray([
			"--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off",
			"--belt-v2-drill-fix=" + mode, "--belt-v2-drill-spot=bridge",
			"--belt-v2-sched-order=" + ord,
		]))
		var su := _drill_setup(Y + 30720, 300, 200, 200)
		var ad: RefCounted = su[0]
		var key: int = su[1]
		ad.route([{"t": "bs", "k": 136}])
		var sv2 := PackedInt64Array([su[2], 2, 142, 1, 1, 192, 6002, 192, 0, 0, 100, su[3]])
		ad.route([{"t": "bs", "k": 148, "sv": sv2}])
		var have: PackedInt64Array = ad.eng.call("piece_items", key)
		var at := {}
		for q in range(0, have.size(), 4):
			at[int(have[q])] = int(have[q + 3])
		var ours := false
		for u: int in at:
			ours = ours or u >= (1 << 50)
		if mode == "place":
			_check(at.get(6002, -1) == 192 - 6 * SPEED and not ours, "drill-fix=place: the check ahead of the engine named 6002 at its place (%s)" % have)
		elif ord == "on":
			_check(at.get(6002, -1) == 200 - 6 * SPEED and not ours, "drill-fix=rename sched-order=on: queued rename named 6002 at 200 (%s)" % have)
		else:
			_check(not at.has(6002) and ours, "drill-fix=rename sched-order=off: as round 7, the early check renamed nothing (%s)" % have)
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off"]))


## (--belt-v2-sched-order with --belt-v2-async=on --belt-v2-sched-async=on) Same-update sv checks (on-time flags=5,
## held flags=6, missed flags=0) against a planned drill put: sched-order=on flushes batched puts before EV_NAMED /
## EV_RENAME / EV_TAKE and queues future rename/take on their tick, leaving 0 surviving provisional IDs; sched-order=off
## reproduces the old deferred-put / early-apply_now phantom.
func _drill_sched_order_async() -> void:
	var cases := [
		["ontime", 5, 6102, 192],
		["held", 6, 6103, 200],
		["missed", 0, 0, -1],
	]
	for ord: String in ["on", "off"]:
		for idx in cases.size():
			var c: Array = cases[idx]
			var label: String = str(c[0])
			var flags: int = int(c[1])
			var guid: int = int(c[2])
			var gpos: int = int(c[3])
			BeltV2.read_flags(PackedStringArray([
				"--belt-engine=v2", "--belt-v2-log=off",
				"--belt-v2-async=on", "--belt-v2-sched-async=on",
				"--belt-v2-drill-fix=place", "--belt-v2-drill-spot=bridge",
				"--belt-v2-sched-order=" + ord,
			]))
			var su := _drill_setup(Y + 31232 + idx * 512, 304 + idx * 4, 200, 200)
			var ad: RefCounted = su[0]
			var key: int = su[1]
			ad.kick()
			ad.eng.call("wait")
			ad.route([{"t": "bs", "k": 136}])
			ad.kick()
			ad.eng.call("wait")
			var sv2 := PackedInt64Array([su[2], 2, 142, flags, 1 if guid > 0 else 0, gpos, guid, gpos, 0, 0, 100, su[3]])
			ad.route([{"t": "bs", "k": 148, "sv": sv2}])
			ad.kick()
			ad.eng.call("wait")
			var have: PackedInt64Array = ad.eng.call("piece_items", key)
			var at := {}
			var prov_n := 0
			for q in range(0, have.size(), 4):
				var uid := int(have[q])
				at[uid] = int(have[q + 3])
				if uid >= (1 << 50):
					prov_n += 1
			if ord == "on":
				if label == "ontime":
					_check(prov_n == 0 and at.get(guid, -1) == gpos - 6 * SPEED,
						"sched-order=on async %s: 0 provisionals and %d at %d (%s)" % [label, guid, gpos - 6 * SPEED, have])
				elif label == "held":
					_check(prov_n == 0 and at.get(guid, -1) == 200 - 6 * SPEED,
						"sched-order=on async %s: 0 provisionals and %d renamed (%s)" % [label, guid, have])
				else:
					_check(prov_n == 0 and at.is_empty(),
						"sched-order=on async %s: 0 provisionals and empty (%s)" % [label, have])
			else:
				_check(prov_n > 0, "sched-order=off async %s: reproduces provisional phantom (%s)" % [label, have])
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off"]))


## (round 8, --belt-v2-drill-spot) The bridge says the drill drops at 200; its on-time check had the game's item at 176.
## learn: the next planned put (142) at 176. bridge (round 7): at 200.
func _drill_spot() -> void:
	for mode in ["learn", "bridge"]:
		BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off", "--belt-v2-drill-spot=" + mode]))
		var su := _drill_setup(Y + 32768, 310, 200, 176)
		var ad: RefCounted = su[0]
		ad.route([{"t": "bs", "k": 142}])
		var have: PackedInt64Array = ad.eng.call("piece_items", int(su[1]))
		var pos := -1
		for q in range(0, have.size(), 4):
			if int(have[q]) >= (1 << 50):
				pos = int(have[q + 3])
		var want := 176 if mode == "learn" else 200
		_check(pos == want, "drill-spot=%s: the put of 142 planned at %d (%s)" % [mode, want, have])
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off"]))


## (round 8, --belt-v2-quiet-at) A draining loader's front read last on tick 100 (an item at 40) and never again: the
## quiet hold. 12: held on tick 112, so the item, taken on 104 as the game's drain does, is gone. last (round 7): held on
## tick 100, the item kept.
func _quiet_at() -> void:
	for mode in ["12", "last"]:
		BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off", "--belt-v2-quiet-at=" + mode,
			"--belt-v2-quiet-redo=off"]))
		var ad: RefCounted = BeltV2.new()
		var keys := _drain_line(ad, Y + 34816, 320, [[3, [[5701, 7, 48, 1]]], [2, [[5702, 7, 200, 1]]]])
		ad.route([{"t": "bs", "k": 101, "sl": PackedInt64Array(sl(int(keys[3]), 101, [[5701, 7, 40, 1]]))}])
		for k in range(107, 138, 6):
			ad.route([{"t": "bs", "k": k}])
		var have: PackedInt64Array = ad.eng.call("piece_items", int(keys[3]))
		var held := _sink_free(ad, int(keys[3])) == 0
		var ids := {}
		for kk: int in keys:
			var p: PackedInt64Array = ad.eng.call("piece_items", kk)
			for q in range(0, p.size(), 4):
				ids[int(p[q])] = true
		if mode == "12":
			_check(held and not ids.has(5701) and ids.has(5702), "quiet-at=12: held 12 ticks after the last read, the front item drained first (%s)" % [ids.keys()])
		else:
			_check(held and have.size() >= 4 and int(have[0]) == 5701, "quiet-at=last: as round 7, held at the last read, the item kept (%s)" % have)
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off"]))


## (round 8, --belt-v2-shift-run) A sparse moving line (one block): A on the back lane, B three lanes on. A read on tick
## 106 has A 16 further back than the engine. on: only A moves. off (round 7): B moves 16 back with it.
func _shift_run() -> void:
	for mode in ["on", "off"]:
		BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off", "--belt-v2-shift-run=" + mode, "--belt-v2-shift-front=" + ("fill" if mode == "on" else "off")]))
		var ad: RefCounted = BeltV2.new()
		var yy := Y + 36864
		var run: Array = []
		for i in 4:
			run.append(lane(330 + i, 1, i, yy))
		var sl_flat := PackedInt64Array()
		for i in 4:
			var its: Array = []
			if i == 0:
				its = [[5801, 7, 100, 1]]
			elif i == 3:
				its = [[5802, 7, 100, 1]]
			sl_flat.append_array(PackedInt64Array(sl(int(run[i][0]), 100, its)))
		ad.route([{"t": "bs", "k": 100, "lm": flat(run), "sl": sl_flat}])
		ad.route([{"t": "bs", "k": 106, "sl": PackedInt64Array(sl(int(run[0][0]), 106, [[5801, 7, 100 - 6 * SPEED + 16, 1]]))}])
		var b: PackedInt64Array = ad.eng.call("piece_items", int(run[3][0]))
		var bpos := int(b[3]) if b.size() >= 4 else -1
		if mode == "on":
			_check(bpos == 100 - 6 * SPEED, "shift-run: the far item stays where it was (%d)" % bpos)
		else:
			_check(bpos == 100 - 6 * SPEED + 16, "shift-run=off: as round 7, the far item shifted with it (%d)" % bpos)
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off"]))


## (round 3, --belt-v2-shift-keep) A standing packed queue at a dead end, read on one tick at its front (the same as the
## engine) and at its back (everything there one slot further back: an item the engine never had). The back read's
## shift moves only what lies behind the front read's items: the front piece keeps its items where the read had them.
## Off (before): the whole queue's block moved one slot back, the front's items too.
func _shift_keep() -> void:
	for mode in ["on", "off"]:
		BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off", "--belt-v2-shift-keep=" + mode, "--belt-v2-shift-front=" + ("fill" if mode == "on" else "off"), "--belt-v2-shift-packed=" + mode]))
		var ad: RefCounted = BeltV2.new()
		var yy := Y + 12288
		var run: Array = []
		for i in 4:
			run.append(lane(100 + i, 1, i, yy))
		var sl_flat := PackedInt64Array()
		var items_of := {}
		for i in 4:
			var its: Array = []
			for q in 4:
				its.append([7000 + i * 10 + q, 7, q * 64, 1])
			items_of[i] = its
			sl_flat.append_array(PackedInt64Array(sl(int(run[i][0]), 200, its)))
		ad.route([{"t": "bs", "k": 200, "lm": flat(run), "sl": sl_flat}])
		# (lane 3 is the front: the east-most; lane 0 the back)
		var back: Array = []
		for q in 3:
			back.append([7000 + q, 7, (q + 1) * 64, 1])
		var reads := PackedInt64Array()
		reads.append_array(PackedInt64Array(sl(int(run[3][0]), 210, items_of[3])))
		reads.append_array(PackedInt64Array(sl(int(run[0][0]), 210, back)))
		ad.route([{"t": "bs", "k": 210, "sl": reads}])
		var front: PackedInt64Array = ad.eng.call("piece_items", int(run[3][0]))
		var places := []
		for q in range(3, front.size(), 4):
			places.append(int(front[q]))
		if mode == "on":
			_check(places == [0, 64, 128, 192], "shift-keep: the front read's items stay where it had them (%s)" % [places])
		else:
			_check(places != [0, 64, 128, 192], "shift-keep=off: as before, the back read's shift moved the front too (%s)" % [places])
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off"]))


## (round 4, --belt-v2-fill) A row fed by a loader at its back (the loader lane is the line's back piece): after a read
## shows its newest item, the engine puts the loader's next items by the game's rule (the newest at 56 or less of its
## lane: one at that + 64, at most 120) with ids of its own; a read with the game's ids at those places renames them in
## place (SAME, no correction, nothing logged as a rewrite). Off (before): nothing put, the read is a correction.
func _fill() -> void:
	for mode in ["on", "off"]:
		BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off", "--belt-v2-fill=" + mode]))
		var ad: RefCounted = BeltV2.new()
		ad.eng.call("set_rewrite_log_on", true)
		var yy := Y + 14336
		# the loader's lane at the back (west), 128 long, its front into belt 0; belts 0..2 east, a dead end
		var ex := 0
		var ldr := [109 * 8 + 1, 7, 128, SPEED, ex, yy, ex - 64, yy, ex - 127, yy, 0, 110 * 8 + 1]
		var run: Array = [ldr]
		for i in 3:
			run.append(lane(110 + i, 1, i, yy))
		var sl_flat := PackedInt64Array()
		# the loader put one at 120 on tick 300 (it is at 120 - 8 = 112 on its read's tick 301)
		sl_flat.append_array(PackedInt64Array(sl(int(ldr[0]), 301, [[8001, 7, 112, 1]])))
		for r: Array in run.slice(1):
			sl_flat.append_array(PackedInt64Array(sl(int(r[0]), 301, [])))
		ad.route([{"t": "bs", "k": 301, "lm": flat(run), "sl": sl_flat}])
		# on tick 308 the newest is at 56: the loader puts one at 120 (yellow: every 8 ticks at 120), at 112 on 309
		ad.route([{"t": "bs", "k": 309}])
		var have: PackedInt64Array = ad.eng.call("piece_items", int(ldr[0]))  # [uid, kind, stack, pos]
		var mine := -1
		for q in range(0, have.size(), 4):
			if int(have[q]) != 8001:
				mine = q
		if mode == "on":
			_check(mine >= 0 and int(have[mine + 1]) == 7 and int(have[mine + 3]) == 120 - SPEED,
				"fill: the loader's next item put by the rule, at 120 on tick 308, 112 on 309 (%s)" % [have])
		else:
			_check(mine < 0, "fill=off: as before, nothing put between reads (%s)" % [have])
		# the game's read on 309: the first item at 48, the loader's next with its own id at 112
		var before := int(ad.counters["port"]) + int(ad.counters["shift"]) + int(ad.counters["whole"])
		ad.route([{"t": "bs", "k": 310, "sl": PackedInt64Array(sl(int(ldr[0]), 309, [[8001, 7, 48, 1], [8002, 7, 112, 1]]))}])
		var after := int(ad.counters["port"]) + int(ad.counters["shift"]) + int(ad.counters["whole"])
		var rw: PackedInt64Array = ad.eng.call("take_rewrites")
		var now: PackedInt64Array = ad.eng.call("piece_items", int(ldr[0]))
		var named := false
		for q in range(0, now.size(), 4):
			named = named or int(now[q]) == 8002
		if mode == "on":
			_check(after == before and rw.is_empty() and named,
				"fill: the read's id taken in place, no correction (%d -> %d corrections, rewrites %d, %s)" % [before, after, rw.size(), now])
		else:
			_check(after > before and named, "fill=off: as before, the read is a correction (%d -> %d)" % [before, after])
		_check(bool(ad.eng.call("ledger_ok")), "fill %s: ledger" % mode)
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off"]))


## (round 4, --belt-v2-async) The same updates with the engine on its worker and on the main thread leave the same
## engine (state hash, items) and the same counters once the worker's results are in.
func _async_same() -> void:
	var hashes := []
	var counts := []
	var drawn := []
	for mode in ["on", "off"]:
		BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=" + mode]))
		var ad: RefCounted = BeltV2.new()
		var yy := Y + 16384
		var run: Array = []
		for i in 4:
			run.append(lane(120 + i, 1, i, yy))
		var sl_flat := PackedInt64Array()
		for i in 4:
			sl_flat.append_array(PackedInt64Array(sl(int(run[i][0]), 400, [[9000 + i, 7, 32, 1], [9100 + i, 7, 160, 1]])))
		ad.route([{"t": "bs", "k": 400, "lm": flat(run), "sl": sl_flat}])
		# the drawing: with async the engine's worker captures into it (set_capture) and its own capture skips while the
		# worker runs; without, it captures itself after each update
		var dn: RefCounted = ClassDB.instantiate("BeltLinesDrawNative") if ClassDB.class_exists("BeltLinesDrawNative") else null
		if dn != null:
			dn.call("attach", ad.eng)
			if mode == "on":
				dn.call("set_async_skip", true)
				ad.eng.call("set_capture", dn)
		for k in range(406, 460, 6):
			# reads that agree, then disagree (one item gone, one new at the back)
			var reads := PackedInt64Array()
			reads.append_array(PackedInt64Array(sl(int(run[0][0]), k - 1, [[9500 + k, 7, 200, 1]])))
			ad.route([{"t": "bs", "k": k, "sl": reads}])
			ad.kick()
			ad.process(0)
			if dn != null:
				dn.call("capture")
		ad.eng.call("wait")
		ad.process(0)
		if dn != null:
			dn.call("capture")
			drawn.append(dn.call("items_at", 450.0, PackedInt64Array()))
		hashes.append(int(ad.eng.call("state_hash")))
		counts.append([int(ad.counters["compared"]), int(ad.counters["same"]), int(ad.counters["port"]), int(ad.counters["shift"]),
			int(ad.counters["whole"])])
		if mode == "on":
			_check(int(ad.counters["async"]) > 0, "async: updates went to the worker (%d)" % int(ad.counters["async"]))
	_check(hashes[0] == hashes[1], "async: the same engine as on the main thread (%s)" % [hashes])
	_check(counts[0] == counts[1], "async: the same counters (%s)" % [counts])
	if drawn.size() == 2:
		_check(drawn[0] == drawn[1] and (drawn[0] as PackedFloat64Array).size() > 0,
			"async: the worker's captures draw the same items (%d / %d numbers)" % [drawn[0].size(), drawn[1].size()])
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off"]))


## (track round) defaults: hands' puts on v2 (ie all) made once, ring shifts by run; the switches give the old ones
func _track_round_flags() -> void:
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2"]))
	_check(BeltV2.ie_mode == "all" and BeltV2.hand_once and BeltV2.ring_shift == 3, "track round defaults: ie all, hand puts once, ring shift both")
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-ie=zdrop", "--belt-v2-hand-puts=plain", "--belt-v2-ring-shift=tail"]))
	_check(BeltV2.ie_mode == "zdrop" and not BeltV2.hand_once and BeltV2.ring_shift == 0, "track round switches give the old behaviour")
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-ring-shift=own"]))
	_check(BeltV2.ring_shift == 2, "--belt-v2-ring-shift=own")
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2"]))
	_check(BeltV2.join_speed and BeltV2.replay_sync and BeltV2.new_backdate == 12, "track round 3-4 defaults: join speed on, new backdate 12, replay sync on")
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-join-speed=off", "--belt-v2-new-backdate=off", "--belt-v2-replay-sync=off"]))
	_check(not BeltV2.join_speed and BeltV2.new_backdate == 0 and not BeltV2.replay_sync, "track round 3 switches give the old behaviour")
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2"]))
	_check(BeltV2.lines_cache, "track round 6 default: lines cache on")
	_check(BeltV2.row_holds and (BeltV2.bus_fix_mask() & 4096) != 0, "round 22 default: row_holds front (bit 4096)")
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-row-holds=off"]))
	_check(not BeltV2.row_holds and (BeltV2.bus_fix_mask() & 4096) == 0, "--belt-v2-row-holds=off clears bit 4096")
	for f in ["row-hint-fronts", "row-teach", "wall-rename", "read-slip", "shift-far", "shift-touch"]:
		var bit := int(BeltV2.BUS_FIX_NAMES[f])
		BeltV2.read_flags(PackedStringArray(["--belt-engine=v2"]))
		_check((BeltV2.bus_fix_mask() & bit) != 0, "%s is on by default" % f)
	_check((BeltV2.bus_fix_mask() & int(BeltV2.BUS_FIX_NAMES["ring-far"])) != 0, "ring-far is on by default")
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-ring-far=off"]))
	_check((BeltV2.bus_fix_mask() & int(BeltV2.BUS_FIX_NAMES["ring-far"])) == 0, "--belt-v2-ring-far=off takes its bit away")
	for f in ["names-leave", "shift-room", "stand-fill"]:
		var bit := int(BeltV2.BUS_FIX_NAMES[f])
		BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-%s=on" % f]))
		_check((BeltV2.bus_fix_mask() & bit) != 0, "--belt-v2-%s=on sets its bit" % f)
		BeltV2.read_flags(PackedStringArray(["--belt-engine=v2"]))
		_check((BeltV2.bus_fix_mask() & bit) == 0, "%s is off by default" % f)
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-lines-cache=off"]))
	_check(not BeltV2.lines_cache, "--belt-v2-lines-cache=off")
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off"]))


## Large-world non-blocking main-thread guarantee: while a heavy worker job runs on 600 rings (2,400 lanes) with pending
## schedule_async puts and a held update, process() (20x), lines_drawn() with empty _drawn_key (frame 0), pump(), and
## route_pku() never wait on or apply to the engine on the main thread; route_pku()'s EV_TAKE removes the item on the worker.
func _nonblock_large_world() -> void:
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=on"]))
	var ad: RefCounted = BeltV2.new()
	var rings := 600
	var lm_flat := PackedInt64Array()
	var sl_flat := PackedInt64Array()
	var uid := 100000
	var target_key := -1
	var target_uid := -1
	for r in rings:
		var u0 := 10000 + r * 4
		var yy := Y + (r + 1) * 1024
		for i in 4:
			var key := (u0 + i) * 8 + 1
			var nxt := (u0 + ((i + 1) % 4)) * 8 + 1
			var ex := (i + 1) * 256
			lm_flat.append_array(PackedInt64Array([key, 1, 256, SPEED, ex, yy, ex - 128, yy, ex - 255, yy, 0, nxt]))
			var its: Array = []
			for q in 3:
				its.append([uid, 7, 16 + q * 64, 1])
				if r == 0 and i == 0 and q == 1:
					target_key = key
					target_uid = uid
				uid += 1
			sl_flat.append_array(PackedInt64Array(sl(key, 100, its)))
	ad.route([{"t": "bs", "k": 100, "lm": lm_flat, "sl": sl_flat, "fx": 512, "fy": Y + 4096, "fr": 64}])
	ad.kick()
	ad.wait_worker()
	ad.process(0)
	_check(ad.v2_count() == rings * 4 and int(ad.eng.call("line_count")) == rings,
		"nonblock_large_world: built %d lanes / %d rings" % [ad.v2_count(), int(ad.eng.call("line_count"))])
	_check(int(ad.eng.call("find_uid", target_uid)) >= 0, "nonblock_large_world: target item %d present before route_pku" % target_uid)
	# Queue a heavy worker job (6,400 ticks = 50 full laps of 128 ticks) + pending schedule_async puts
	var until_t := 100 + 6400
	ad.eng.call("observe_wire_async", [], until_t)
	ad.kick()
	var puts := PackedInt64Array()
	for i in 10:
		puts.append_array(PackedInt64Array([0, until_t, (10000 + i * 4) * 8 + 1, 200, 990000 + i, 7, 1, 0]))
	ad.eng.call("schedule_async", puts, PackedInt64Array(), false)
	# Also stage a held update needing idle so pump() exercises the hold path without waiting
	ad.route([{"t": "bs", "k": until_t, "lm": flat([lane(95000, 1, 0, Y - 2048)])}])
	var st0: Dictionary = ad.eng.call("async_stats")
	var w0 := int(st0.get("waits", 0))
	var a0 := int(st0.get("applies", 0))
	var busy_hits := 0
	var max_proc_us := 0
	for i in 20:
		if bool(ad.eng.call("busy")):
			busy_hits += 1
		var t0 := Time.get_ticks_usec()
		ad.process(i * 16)
		max_proc_us = maxi(max_proc_us, Time.get_ticks_usec() - t0)
	# Frame-0 lines_drawn() with empty _drawn_key while worker is busy
	ad.set("_drawn_key", [])
	ad.set("_lc_gen", [])
	var td0 := Time.get_ticks_usec()
	ad.lines_drawn()
	var ld_us := Time.get_ticks_usec() - td0
	var tp0 := Time.get_ticks_usec()
	ad.pump()
	var pump_us := Time.get_ticks_usec() - tp0
	var tr0 := Time.get_ticks_usec()
	var taken: int = int(ad.route_pku({"k": until_t, "l": [[0, 0, 7, 1, target_key, target_uid, 0, 80]]}))
	var pku_us := Time.get_ticks_usec() - tr0
	var st1: Dictionary = ad.eng.call("async_stats")
	var dw := int(st1.get("waits", 0)) - w0
	var da := int(st1.get("applies", 0)) - a0
	print("  nonblock_large_world: busy=%d/20, max_proc=%d us, lines_drawn=%d us, pump=%d us, route_pku=%d us, dw=%d, da=%d" % [
		busy_hits, max_proc_us, ld_us, pump_us, pku_us, dw, da])
	_check(busy_hits > 0, "nonblock_large_world: worker was busy during main-thread calls (%d/20)" % busy_hits)
	_check(dw == 0 and da == 0, "nonblock_large_world: zero waits (%d) and zero applies (%d) while busy" % [dw, da])
	_check(max_proc_us < 15000, "nonblock_large_world: max ad.process() %d us (< 15 ms)" % max_proc_us)
	_check(ld_us < 15000 and pump_us < 15000 and pku_us < 15000,
		"nonblock_large_world: lines_drawn (%d us), pump (%d us), route_pku (%d us) all < 15 ms" % [ld_us, pump_us, pku_us])
	_check(taken == 1, "nonblock_large_world: route_pku queued 1 take (%d)" % taken)
	ad.wait_worker()
	ad.process(1000)
	_check(int(ad.eng.call("find_uid", target_uid)) < 0,
		"nonblock_large_world: route_pku EV_TAKE removed item %d on the worker (find_uid=%d)" % [target_uid, int(ad.eng.call("find_uid", target_uid))])
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off"]))


## Worker-side native counting invariants: rich observation batch covering events, checks (same + differ),
## stale, port, shift, whole, and ask dedup matches identically across worker tally (debug_key < 0) and debug_key >= 0.
func _count_native_parity() -> void:
	var run: Array = []
	for i in 4:
		run.append(lane(600 + i, 1, i, Y + 40960))
	var back := int(run[0][0])
	var mid := int(run[2][0])
	var front := int(run[3][0])
	var keys_to_cmp := ["compared", "same", "port", "shift", "whole", "stale", "fate", "hold", "relabel", "back",
		"unknown", "checks", "checks_differ", "asked", "events", "ledger_breaks"]
	for cpa_on: bool in [true]:
		var cpa_flag := "--belt-v2-cross-piece-ask=%s" % ("on" if cpa_on else "off")
		var results := []
		var all_asks := []
		var modes := [
			["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=on", cpa_flag],
			["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=on", "--belt-v2-debug-key=%d" % mid, cpa_flag],
		]
		for flags: Array in modes:
			BeltV2.read_flags(PackedStringArray(flags))
			var ad: RefCounted = BeltV2.new()
			var asks_got := PackedInt64Array()
			var drain := func() -> void:
				ad.kick()
				ad.wait_worker()
				ad.process(0)
				var guard := 0
				while not (ad.get("_count_q") as Array).is_empty() and guard < 100:
					ad.process(0)
					guard += 1
				asks_got.append_array(ad.take_asks())
			var reads := PackedInt64Array()
			for v in sl(front, 300, [[1, 7, 40, 1], [2, 7, 120, 1], [3, 7, 200, 1]]):
				reads.append(int(v))
			for v in sl(mid, 300, [[4, 7, 24, 1], [5, 7, 104, 1], [6, 7, 184, 1]]):
				reads.append(int(v))
			for v in sl(back, 300, []) + sl(int(run[1][0]), 300, []):
				reads.append(int(v))
			ad.route([{"t": "bs", "k": 300, "lm": flat(run), "sl": reads}])
			drain.call()
			ad.route([{"t": "bs", "k": 306}])
			drain.call()
			# SAME
			var r_same := engine_read(ad, mid, 306)
			ad.route([{"t": "bs", "k": 312, "sl": flat([r_same])}])
			drain.call()
			# PORT (new item on back piece -> events > 0)
			var r_port := engine_read(ad, back, 312)
			(r_port as Array).append_array([100, 7, 200, 1])
			r_port[2] = int(r_port[2]) + 1
			ad.route([{"t": "bs", "k": 318, "sl": flat([r_port])}])
			drain.call()
			# SHIFT
			ad.route([{"t": "bs", "k": 324}])
			drain.call()
			var r_shift := engine_read(ad, mid, 324)
			for q in int(r_shift[2]):
				r_shift[3 + q * 4 + 2] = int(r_shift[3 + q * 4 + 2]) - 8
			ad.route([{"t": "bs", "k": 330, "sl": flat([r_shift])}])
			drain.call()
			# WHOLE
			ad.route([{"t": "bs", "k": 336}])
			drain.call()
			var r_whole := sl(mid, 336, [[4, 7, 10, 1], [77, 9, 60, 1], [5, 7, 200, 1], [78, 9, 240, 1]])
			ad.route([{"t": "bs", "k": 342, "sl": flat([r_whole])}])
			drain.call()
			# STALE (older than 32-tick window)
			var r_stale := sl(mid, 200, [[999, 7, 10, 1]])
			ad.route([{"t": "bs", "k": 360, "sl": flat([r_stale])}])
			drain.call()
			# Agreeing check
			var hv: PackedInt64Array = ad.eng.call("piece_items", mid)
			var cnt := hv.size() / 4
			var pc_ok := [mid, 360, cnt, hv[3] if cnt > 0 else -1, hv[hv.size() - 1] if cnt > 0 else -1]
			ad.route([{"t": "bs", "k": 366, "pc": flat([pc_ok])}])
			drain.call()
			# Differing check + duplicate within 60 ticks + another > 60 ticks later
			ad.route([{"t": "bs", "k": 372, "pc": flat([[mid, 372, cnt + 3, 0, 250]])}])
			drain.call()
			ad.route([{"t": "bs", "k": 378, "pc": flat([[mid, 378, cnt + 3, 0, 250]])}])
			drain.call()
			ad.route([{"t": "bs", "k": 440, "pc": flat([[mid, 440, cnt + 3, 0, 250]])}])
			drain.call()
			var snap := {}
			for ck: String in keys_to_cmp:
				snap[ck] = int(ad.counters[ck])
			results.append(snap)
			all_asks.append(asks_got)
		var base_r: Dictionary = results[0]
		# Unconditional drops_unread_front -> queue_same_line_ask (lines_v2_wire.cpp:5665) queues `front` (4825)
		# on the tick 330 r_shift and _inflight_asks retries unanswered lvl=5 asks at ticks 360 and 440,
		# so both cross_piece_ask=off and =on emit [front, mid, front, mid, front] (5 asks) in parity.
		var exp_asks := PackedInt64Array([front, mid, front, mid, front])
		var exp_asked := exp_asks.size()
		_check(int(base_r["same"]) >= 1 and int(base_r["port"]) >= 1 and int(base_r["shift"]) >= 1 and int(base_r["whole"]) >= 1
			and int(base_r["stale"]) >= 1 and int(base_r["checks"]) == 4 and int(base_r["checks_differ"]) == 3
			and int(base_r["asked"]) == exp_asked and int(base_r["events"]) > 0,
			"count_native_parity (cpa=%s): rich batch exercised all outcomes (%s)" % [cpa_on, base_r])
		_check(results[0] == results[1], "count_native_parity (cpa=%s): worker tally vs debug_key>=0 counters match (%s vs %s)" % [cpa_on, results[0], results[1]])
		_check(all_asks[0] == all_asks[1] and all_asks[0] == exp_asks,
			"count_native_parity (cpa=%s): take_asks() identical across modes (%s / %s)" % [cpa_on, all_asks[0], all_asks[1]])
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off"]))


## Debug count_drain budget & _asked prune: 40,000 5-int records + 10,000 recent _asked keys with count_budget_us=3000
## stays bounded per process() call (< 20 ms) and totals match exactly.
func _count_fallback_budget() -> void:
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=on",
		"--belt-v2-count-slice=3"]))
	var ad: RefCounted = BeltV2.new()
	var k := 5000
	var asked: Dictionary = ad.get("_asked")
	for i in 10000:
		asked[100000 + i] = k - 10  # recent: none expired, size > 8192
	var n_recs := 40000
	var res := PackedInt64Array()
	res.resize(n_recs * 5)
	var exp_same := 0
	var exp_port := 0
	var exp_shift := 0
	var exp_whole := 0
	var exp_stale := 0
	var exp_checks := 0
	var exp_diff := 0
	var exp_events := 0
	for i in n_recs:
		var o := i * 5
		var m := i % 8
		res[o + 1] = 100000 + (i % 10000)
		res[o + 2] = k
		res[o + 4] = 2
		exp_events += 2
		if m < 3:
			res[o] = 0
			res[o + 3] = 0  # OUT_SAME
			exp_same += 1
		elif m == 3:
			res[o] = 0
			res[o + 3] = 1  # OUT_PORT
			exp_port += 1
		elif m == 4:
			res[o] = 0
			res[o + 3] = 2  # OUT_SHIFT
			exp_shift += 1
		elif m == 5:
			res[o] = 0
			res[o + 3] = 3  # OUT_WHOLE
			exp_whole += 1
		elif m == 6:
			res[o] = 0
			res[o + 3] = 4  # OUT_STALE
			exp_stale += 1
		else:
			res[o] = 2  # OBS_CHECK
			res[o + 3] = 6  # OUT_DIFFER (already in _asked as recent, so asked stays 0)
			exp_checks += 1
			exp_diff += 1
	var cq: Array = ad.get("_count_q")
	cq.append([res, k, 0])
	var calls := 0
	var max_us := 0
	while not cq.is_empty() and calls < 500:
		var t0 := Time.get_ticks_usec()
		ad.process(calls * 16)
		var dt := Time.get_ticks_usec() - t0
		max_us = maxi(max_us, dt)
		calls += 1
	print("  count_fallback_budget: 40k recs + 10k _asked drained in %d process() calls, max %d us" % [calls, max_us])
	_check(cq.is_empty(), "count_fallback_budget: queue drained completely (%d calls)" % calls)
	_check(max_us < 20000, "count_fallback_budget: max single process() %d us (< 20 ms)" % max_us)
	_check(int(ad.counters["same"]) == exp_same and int(ad.counters["port"]) == exp_port
		and int(ad.counters["shift"]) == exp_shift and int(ad.counters["whole"]) == exp_whole
		and int(ad.counters["compared"]) == exp_same + exp_port + exp_shift + exp_whole
		and int(ad.counters["stale"]) == exp_stale and int(ad.counters["checks"]) == exp_checks
		and int(ad.counters["checks_differ"]) == exp_diff and int(ad.counters["events"]) == exp_events,
		"count_fallback_budget: final counters match exact totals (%s)" % [ad.counters])
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off"]))


## read_flags() reset for new switches + take_parts() gated on Probing.on.
func _flags_and_parts() -> void:
	var prev_probing: bool = Probing.on
	BeltV2.read_flags(PackedStringArray([
		"--belt-v2-step-async=off",
		"--belt-v2-count-slice=off",
		"--belt-v2-lockfree-status=off",
		"--belt-v2-log-periodic=on",
	]))
	_check(not BeltV2.step_async and BeltV2.count_budget_us == 0 and not BeltV2.lockfree_status and BeltV2.log_periodic,
		"flags_and_parts: all four switches applied")
	BeltV2.read_flags(PackedStringArray())
	_check(BeltV2.step_async and BeltV2.count_budget_us == 3000 and BeltV2.lockfree_status and not BeltV2.log_periodic,
		"flags_and_parts: read_flags([]) restored all four defaults (log_periodic=false)")
	# log_summary_once(): false when empty, true once after activity, false on second call
	var ad_sum: RefCounted = BeltV2.new()
	_check(not ad_sum.log_summary_once(), "log_summary_once: silent when no updates ran")
	ad_sum.counters["updates"] = 1
	_check(ad_sum.log_summary_once(), "log_summary_once: emits once after updates")
	_check(not ad_sum.log_summary_once(), "log_summary_once: second call is a no-op")
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=on"]))
	var ad: RefCounted = BeltV2.new()
	Probing.on = false
	ad.take_parts()
	ad.process(0)
	var p_off: Dictionary = ad.take_parts()
	_check(p_off.is_empty(), "flags_and_parts: take_parts() empty when Probing.on == false (%s)" % [p_off])
	Probing.on = true
	ad.process(0)
	var p_on: Dictionary = ad.take_parts()
	_check(p_on.has("busy") and p_on.has("total"),
		"flags_and_parts: take_parts() populated (busy, total) when Probing.on == true (%s)" % [p_on])
	Probing.on = prev_probing
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off"]))


## (--belt-v2-predict-takes, task lt-v2stopgo) Four belts east, a dead end at the front, the two front pieces packed with
## items of kind 7 (64 apart, standing). On tick 103 an inserter picks one item off the front belt (`ie` kind 1, its hand
## over the lane). The game: the hindmost item on that belt goes, the four items behind walk up 64 (8 ticks at speed 8).
## on: by tick 112 the engine has the line as the game, and the read of tick 112 is SAME; off (before): the item is still
## there and the line stood, so the read corrects it. Both with the worker (async) and without.
func _predict_takes() -> void:
	for asy in ["off", "on"]:
		for mode in ["on", "off"]:
			BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=" + asy,
				"--belt-v2-predict-takes=" + mode]))
			var ad: RefCounted = BeltV2.new()
			var yy := Y + 20480
			var run: Array = []
			for i in 4:
				run.append(lane(400 + i, 1, i, yy))
			var front := int(run[3][0])
			var second := int(run[2][0])
			var sl_flat := PackedInt64Array()
			sl_flat.append_array(PackedInt64Array(sl(front, 100, [[7001, 7, 0, 1], [7002, 7, 64, 1], [7003, 7, 128, 1], [7004, 7, 192, 1]])))
			sl_flat.append_array(PackedInt64Array(sl(second, 100, [[7005, 7, 0, 1], [7006, 7, 64, 1], [7007, 7, 128, 1], [7008, 7, 192, 1]])))
			sl_flat.append_array(PackedInt64Array(sl(int(run[0][0]), 100, [])))
			sl_flat.append_array(PackedInt64Array(sl(int(run[1][0]), 100, [])))
			ad.route([{"t": "bs", "k": 100, "lm": flat(run), "sl": sl_flat}])
			ad.route([{"t": "bs", "k": 102}])
			# the hand over the front belt's lane (its middle), the pick on tick 103: [kind, unit, tick, count, item, ticks, hx, hy,
			# belt]; a sync record first (hand empty), each record three times as the bridge sends them
			var recs := [4, 9001, 101, 0, 0, 0, 3 * 256 + 128, yy - 200, 0, 1, 9001, 103, 1, 7, 0, 3 * 256 + 140, yy, 403]
			for rep in 3:
				ad.route_ie({"t": "ie", "l": recs})
			ad.route([{"t": "bs", "k": 106}])
			ad.route([{"t": "bs", "k": 112}])
			if asy == "on":
				ad.kick()
				ad.process(0)
				ad.eng.call("wait")
				ad.process(0)
			var have: PackedInt64Array = ad.eng.call("piece_items", front)
			var uids: Array = []
			var pos: Array = []
			for q in range(0, have.size(), 4):
				uids.append(int(have[q]))
				pos.append(int(have[q + 3]))
			var game := sl(front, 112, [[7001, 7, 0, 1], [7002, 7, 64, 1], [7003, 7, 128, 1], [7005, 7, 192, 1]])
			game.append_array(sl(second, 112, [[7006, 7, 0, 1], [7007, 7, 64, 1], [7008, 7, 128, 1]]))
			var same0 := int(ad.counters["same"])
			ad.route([{"t": "bs", "k": 118, "sl": flat([game])}])
			if asy == "on":
				ad.kick()
				ad.process(0)
				ad.eng.call("wait")
				ad.process(0)
			var same := int(ad.counters["same"]) - same0
			var tag := "predict-takes=%s async=%s" % [mode, asy]
			if mode == "on":
				_check(int(ad.counters["ie_takes"]) == 1, "%s: one pick routed (%s)" % [tag, ad.counters["ie_takes"]])
				_check(not (7004 in uids) and uids == [7001, 7002, 7003, 7005] and pos == [0, 64, 128, 192],
					"%s: the hindmost item taken on tick 103, the line behind walked up 64 by 112 (%s at %s)" % [tag, uids, pos])
				_check(same == 2, "%s: the game's read of tick 112 agrees with both pieces (%d SAME)" % [tag, same])
			else:
				_check(int(ad.counters["ie_takes"]) == 0, "%s: no pick routed" % tag)
				_check(7004 in uids, "%s: as before, the picked item stays till a read (%s)" % [tag, uids])
				_check(same < 2, "%s: as before, the read corrects the line (%d SAME)" % [tag, same])
			_check(bool(ad.eng.call("ledger_ok")), "%s: ledger kept" % tag)
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off"]))


## A pick told to within 2 ticks is taken (a hand that waited over 2 s is looked at every 3), one known less closely is left to
## the lane's next read.
func _predict_takes_within() -> void:
	for c in [0, 1, 2, 3, 15]:
		BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off", "--belt-v2-predict-takes=on"]))
		var ad: RefCounted = BeltV2.new()
		var yy := Y + 24576
		var one := lane(440, 1, 0, yy)
		ad.route([{"t": "bs", "k": 100, "lm": flat([one]), "sl": flat([sl(int(one[0]), 100, [[7101, 7, 0, 1], [7102, 7, 64, 1]])])}])
		ad.route([{"t": "bs", "k": 102}])
		ad.route_ie({"t": "ie", "l": [4, 9101, 101, 0, 0, 0, 128, yy - 200, 0, 1, 9101, 105, 1, 7, c, 128, yy, 440]})
		ad.route([{"t": "bs", "k": 110}])
		var left := int((ad.eng.call("piece_items", int(one[0])) as PackedInt64Array).size() / 4)
		if c <= 2:
			_check(int(ad.counters["ie_takes"]) == 1 and left == 1, "pick within %d ticks: taken (%d left)" % [c, left])
		else:
			_check(int(ad.counters["ie_takes"]) == 0 and int(ad.counters.get("ie_takes_late", 0)) == 1 and left == 2,
				"pick within %d ticks: left to the next read (%d left)" % [c, left])
	# (the belt read a tick before the pick's record says, the item off it already: the record takes no second one)
	for asy in ["off", "on"]:
		for c in [1, 0]:
			BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=" + asy, "--belt-v2-predict-takes=on"]))
			var ad: RefCounted = BeltV2.new()
			var yy := Y + 24576
			var one := lane(440, 1, 0, yy)
			ad.route([{"t": "bs", "k": 100, "lm": flat([one]), "sl": flat([sl(int(one[0]), 100, [[7101, 7, 0, 1], [7102, 7, 64, 1], [7103, 7, 128, 1]])])}])
			# (reads are kept once a hand has picked at a tick not known exactly: another hand, an item this belt has none of)
			ad.route_ie({"t": "ie", "l": [4, 9101, 101, 0, 0, 0, 128, yy - 200, 0, 1, 9102, 101, 1, 8, 1, 128, yy, 440]})
			ad.route([{"t": "bs", "k": 104, "sl": flat([sl(int(one[0]), 104, [[7101, 7, 0, 1], [7102, 7, 64, 1]])])}])
			ad.route_ie({"t": "ie", "l": [1, 9101, 105, 1, 7, c, 128, yy, 440]})
			ad.route([{"t": "bs", "k": 110}])
			if asy == "on":
				ad.kick()
				ad.process(0)
				ad.eng.call("wait")
				ad.process(0)
			var left := int((ad.eng.call("piece_items", int(one[0])) as PackedInt64Array).size() / 4)
			var stats: Dictionary = ad.eng.call("stats")
			_check(left == (2 if c == 1 else 1) and int(stats.get("hand_takes_read", -1)) == c,
				"pick within %d, belt read the tick before, async=%s: %s (%d left, %s)" % [c, asy, "left to that read" if c == 1 else "taken, told as certain", left, stats.get("hand_takes_read")])
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off"]))


func _m5_spaceage_adapter() -> void:
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off"]))
	var ad: RefCounted = BeltV2.new()
	ad.set_spoil_protos({1: [2, 0, 0], 3: [0, 1, 0]})
	var run := [lane(450, 1, 0, Y + 24576), lane(451, 1, 1, Y + 24576)]
	run[0][11] = run[1][0]
	var k0 := int(run[0][0])
	ad.route([{"t": "bs", "k": 100, "lm": flat(run), "sl": PackedInt64Array(sl(k0, 100, [[9901, 1, 200, 1]])),
		"sp": PackedInt64Array([9901, 105])}])
	_check(ad.has_v2(k0), "M5 adapter: belt on v2")
	# ie with optional sp places spoiling item 9902 onto k0
	var ie_msg := {"t": "ie", "l": [6, 12, 102, k0, 180, 9902, 3, 1, 0], "sp": [9902, 108]}
	_check(ad.route_ie(ie_msg) == 1, "M5 adapter: route_ie accepts spoiling item with optional sp")
	ad.route([{"t": "bs", "k": 106}])
	var pi := ad.eng.call("piece_items", k0) as PackedInt64Array
	var kind_9901 := -1
	for q in range(0, pi.size(), 4):
		if int(pi[q]) == 9901:
			kind_9901 = int(pi[q + 1])
	_check(kind_9901 == 2, "M5 adapter: bs.sp transforms item 9901 -> kind 2 by tick 106 (got %d)" % kind_9901)
	ad.route([{"t": "bs", "k": 110}])
	_check(int(ad.eng.call("find_uid", 9902)) < 0, "M5 adapter: ie.sp trigger item 9902 vanishes by tick 110")
	_check(bool(ad.eng.call("ledger_ok")), "M5 adapter: ledger balanced after spoilage")


func _sink_keep_defaults() -> void:
	# Default v2 flags enable sink_keep and sink_guess_backdate while keeping sink_start_free off.
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off"]))
	_check(BeltV2.sink_keep == true, "sink defaults: sink_keep defaults to true")
	_check(BeltV2.sink_guess_backdate == true, "sink defaults: sink_guess_backdate defaults to true")
	_check(BeltV2.sink_start_free == false, "sink defaults: sink_start_free defaults to false")
	_check(BeltV2.take_order_game == false, "sink defaults: take_order defaults to old")
	_check(BeltV2.sink_hold_rebuild == true, "sink defaults: sink_hold_rebuild defaults to true")
	var sink_bit := int(BeltV2.BUS_FIX_NAMES["sink-keep"])
	_check((BeltV2.bus_fix_mask() & sink_bit) != 0, "sink defaults: bus_fix_mask sets BUS_SINK_KEEP by default")

	# Rollback switches =off cleanly disable both and clear BUS_SINK_KEEP.
	BeltV2.read_flags(PackedStringArray([
		"--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off",
		"--belt-v2-sink-keep=off", "--belt-v2-sink-guess-backdate=off",
	]))
	_check(BeltV2.sink_keep == false, "sink defaults: --belt-v2-sink-keep=off disables sink_keep")
	_check(BeltV2.sink_guess_backdate == false, "sink defaults: --belt-v2-sink-guess-backdate=off disables sink_guess_backdate")
	_check((BeltV2.bus_fix_mask() & sink_bit) == 0, "sink defaults: bus_fix_mask clears BUS_SINK_KEEP with =off")

	# Stale sink_guess older than held() (32 ticks) expires on free without incrementing sink_guess_frees,
	# whereas a fresh guess freed within <= 32 ticks increments sink_guess_frees. (A lane is only held as a guess with
	# --belt-v2-sink-hold-rebuild=on, the default, or --belt-v2-sink-guess-new=on.)
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off", "--belt-v2-sink-hold-rebuild=on"]))
	var ad: RefCounted = BeltV2.new()
	var k_fresh := 9101 * 8 + 1
	var k_stale := 9102 * 8 + 1
	var yy_f := Y + 28672
	var yy_s := Y + 32768
	# Seed an initial line so adding k_fresh and k_stale uses rebuild_keep -> sink_state_after (guess at k=100).
	ad.route([{"t": "bs", "k": 98, "lm": flat([lane(9100, 1, 0, yy_f - 512)])}])
	var lm_both := PackedInt64Array([
		9100 * 8 + 1, 1, 256, SPEED, 256, yy_f - 512, 128, yy_f - 512, 1, yy_f - 512, 0, 0,
		k_fresh, 1, 256, SPEED, 256, yy_f, 128, yy_f, 1, yy_f, 0, -1,
		k_stale, 1, 256, SPEED, 256, yy_s, 128, yy_s, 1, yy_s, 0, -1,
	])
	var sl_init := PackedInt64Array()
	sl_init.append_array(PackedInt64Array(sl(k_fresh, 100, [[81001, 7, 10, 1], [81002, 7, 100, 1]])))
	sl_init.append_array(PackedInt64Array(sl(k_stale, 100, [[81003, 7, 10, 1], [81004, 7, 100, 1]])))
	ad.route([{"t": "bs", "k": 100, "lm": lm_both, "sl": sl_init}])
	# First observe read sets front_seen while lines are still guessed at k=100.
	var sl_seen := PackedInt64Array()
	sl_seen.append_array(PackedInt64Array(sl(k_fresh, 101, [[81001, 7, 10, 1], [81002, 7, 100, 1]])))
	sl_seen.append_array(PackedInt64Array(sl(k_stale, 101, [[81003, 7, 10, 1], [81004, 7, 100, 1]])))
	ad.route([{"t": "bs", "k": 101, "sl": sl_seen}])
	var ws0: Dictionary = ad.eng.call("wire_stats")
	var held_lim := int(BeltV2.window)
	# Free k_fresh within window (tick 105, dt=5 <= 32) by moving item 81001 out
	ad.route([{"t": "bs", "k": 105, "sl": PackedInt64Array(sl(k_fresh, 105, [[81002, 7, 60, 1]]))}])
	var ws1: Dictionary = ad.eng.call("wire_stats")
	_check(int(ws1.get("sink_guess_frees", 0)) - int(ws0.get("sink_guess_frees", 0)) == 1,
		"sink_guess_backdate: fresh guess (dt=5 <= %d) increments sink_guess_frees (got %d)" % [held_lim, int(ws1.get("sink_guess_frees", 0)) - int(ws0.get("sink_guess_frees", 0))])
	# Advance past window (32 ticks) without touching k_stale, then free it at tick 145 (dt=45 > 32)
	ad.route([{"t": "bs", "k": 145, "sl": PackedInt64Array(sl(k_stale, 145, [[81004, 7, 60, 1]]))}])
	var ws2: Dictionary = ad.eng.call("wire_stats")
	_check(int(ws2.get("sink_guess_frees", 0)) - int(ws1.get("sink_guess_frees", 0)) == 0,
		"sink_guess_backdate: stale guess (dt=45 > %d) expires without incrementing sink_guess_frees (got %d)" % [held_lim, int(ws2.get("sink_guess_frees", 0)) - int(ws1.get("sink_guess_frees", 0))])

	# Unfreeze guessed END_SINK on rebuild/patch when a newly streamed downstream piece carries a crossed UID.
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off", "--belt-v2-sink-hold-rebuild=on"]))
	var ad_u: RefCounted = BeltV2.new()
	var yy_u := Y + 36864
	ad_u.route([{"t": "bs", "k": 98, "lm": flat([lane(9200, 1, 0, yy_u - 512)])}])
	var k_u1 := 9201 * 8 + 1
	var k_u2 := 9202 * 8 + 1
	var k_u3 := 9203 * 8 + 1
	var lm_u0 := PackedInt64Array([
		9200 * 8 + 1, 1, 256, SPEED, 256, yy_u - 512, 128, yy_u - 512, 1, yy_u - 512, 0, 0,
		k_u1, 1, 256, 32, 256, yy_u, 128, yy_u, 1, yy_u, 0, k_u2,
		k_u2, 1, 256, 32, 512, yy_u, 384, yy_u, 257, yy_u, 0, -1,
	])
	var sl_u0 := PackedInt64Array()
	sl_u0.append_array(PackedInt64Array(sl(k_u1, 100, [])))
	sl_u0.append_array(PackedInt64Array(sl(k_u2, 100, [[82001, 7, 0, 1], [82002, 7, 64, 1]])))
	ad_u.route([{"t": "bs", "k": 100, "lm": lm_u0, "sl": sl_u0}])
	var wsu0: Dictionary = ad_u.eng.call("wire_stats")
	# At k=102 (dt=2 <= 32, speed=32), newly stitched downstream piece k_u3 carries 82001 at pos=192; 82002 moves 64->0 on k_u2.
	var lm_u1 := PackedInt64Array([
		9200 * 8 + 1, 1, 256, SPEED, 256, yy_u - 512, 128, yy_u - 512, 1, yy_u - 512, 0, 0,
		k_u1, 1, 256, 32, 256, yy_u, 128, yy_u, 1, yy_u, 0, k_u2,
		k_u2, 1, 256, 32, 512, yy_u, 384, yy_u, 257, yy_u, 0, k_u3,
		k_u3, 1, 256, 32, 768, yy_u, 640, yy_u, 513, yy_u, 0, -1,
	])
	ad_u.route([{"t": "bs", "k": 102, "lm": lm_u1, "sl": PackedInt64Array(sl(k_u3, 102, [[82001, 7, 192, 1]]))}])
	var wsu1: Dictionary = ad_u.eng.call("wire_stats")
	var pi_u2: PackedInt64Array = ad_u.eng.call("piece_items", k_u2)
	var pos_82002 := -1
	for q in range(0, pi_u2.size(), 4):
		if int(pi_u2[q]) == 82002:
			pos_82002 = int(pi_u2[q + 3])
	_check(int(wsu1.get("sink_guess_frees", 0)) - int(wsu0.get("sink_guess_frees", 0)) == 1,
		"unfreeze_guessed_sinks: downstream fresh uid increments sink_guess_frees (got %d)" % (int(wsu1.get("sink_guess_frees", 0)) - int(wsu0.get("sink_guess_frees", 0))))
	_check(pos_82002 >= 0 and pos_82002 < 64,
		"unfreeze_guessed_sinks: trailing item 82002 caught up from 64 to %d on stitch" % pos_82002)
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off"]))


func _v2_position_of() -> void:
	var prev_args: PackedStringArray = Switches.args().duplicate()
	Switches.set_test_args(PackedStringArray([
		"--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off",
		"--belt-v2-draw=cpu", "--belt-v2-frame-thread=off",
	]))
	var items := BeltItems.new()
	items._sync = true
	root.add_child(items)
	await process_frame
	var lm := PackedInt64Array([
		9, 1, 256, 8, 256, 10 * 256, 128, 10 * 256, 0, 10 * 256, 0, 0,
		17, 4, 256, 8, 2 * 256, 10 * 256, 384, 10 * 256, 256, 10 * 256, 0, 0,
	])
	var sl_data := PackedInt64Array([
		9, 200, 1, 5001, 7, 128, 1,
		17, 200, 1, 5002, 7, 128, 1,
	])
	items.handle({"t": "bs", "k": 200, "p": 1, "part": 1, "parts": 1, "fx": 256, "fy": 10 * 256, "fr": 16, "lm": lm, "sl": sl_data})
	for k in range(201, 220):
		items.handle({"t": "bs", "k": k, "p": 1, "part": 1, "parts": 1, "fx": 256, "fy": 10 * 256, "fr": 16})
		items._process(0.016)
	var pos_v: Variant = items.position_of(5001)
	var hid_v: Variant = items.position_of(5002)
	var none_v: Variant = items.position_of(5999)
	_check(pos_v is Vector3, "BeltItems.position_of(uid) returns Vector3 on v2 (%s)" % [pos_v])
	if pos_v is Vector3:
		var pv := pos_v as Vector3
		_check(pv.x >= 0.0 and pv.x <= 1.05 and absf(pv.z - 10.0) < 0.3,
			"BeltItems.position_of(uid) places item on lane on v2: %s" % pv)
	_check(hid_v == null, "BeltItems.position_of(uid) returns null for underground hidden item on v2 (%s)" % [hid_v])
	_check(none_v == null, "BeltItems.position_of(uid) returns null for unknown item on v2 (%s)" % [none_v])
	root.remove_child(items)
	items.free()
	Switches.set_test_args(prev_args)
	Switches.reset_cache()


func _row_flow_adaptive() -> void:
	# Issue #2 regression (--belt-v2-row-flow=adaptive|on):
	# 1. --belt-v2-row-flow=adaptive parses row_flow_adaptive=true (the default is on); --belt-v2-row-flow=on sets row_flow_adaptive=false (Wave 1 legacy).
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off"]))
	_check(BeltV2.row_flow and not BeltV2.row_flow_adaptive, "row_flow: the default is on, not adaptive")
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off", "--belt-v2-row-flow=adaptive"]))
	_check(BeltV2.row_flow and BeltV2.row_flow_adaptive and not BeltV2.row_flow_free and not BeltV2.row_flow_stand,
		"row_flow_adaptive: =adaptive sets adaptive=true")
	_check((BeltV2.bus_fix_mask() & 262144) != 0, "row_flow_adaptive: bus_fix_mask includes BUS_ROW_FLOW_ADAPTIVE (262144)")
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off", "--belt-v2-row-flow=on"]))
	_check(BeltV2.row_flow and not BeltV2.row_flow_adaptive, "row_flow_adaptive: --belt-v2-row-flow=on disables adaptive (Wave 1)")
	_check((BeltV2.bus_fix_mask() & 262144) == 0, "row_flow_adaptive: --belt-v2-row-flow=on clears BUS_ROW_FLOW_ADAPTIVE")
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off", "--belt-v2-row-flow=adaptive"]))

	# 2. On a 2-input/2-output splitter side with open outputs:
	# - Initial OBS_ROW with o.tick - since < 24 MUST NOT open HOLD_OPEN (no blind stall/hole after load/entry);
	#   outputs must begin flowing immediately (`open_holds == 0`).
	# - Alternating OBS_ROW front changes and temporary f == 0 gaps must stay unlocked (`open_holds == 0`).
	var eng: RefCounted = ClassDB.instantiate("BeltLinesNative")
	eng.call("set_window", 32)
	eng.call("set_bus_fix", BeltV2.bus_fix_mask())
	# Piece tuple (6 int64s): [key, len, speed, next_key (-1 none), end (4=END_SPLIT, 0=END_DEAD), shape (3=SPLITTER)]
	var pieces := PackedInt64Array([
		101, 256, 24, -1, 4, 3,
		102, 256, 24, -1, 4, 3,
		103, 512, 24, -1, 0, 3,
		104, 512, 24, -1, 0, 3,
	])
	var items := PackedInt64Array([
		101, 0, 9001, 1, 1,
		101, 64, 9002, 1, 1,
		101, 128, 9003, 1, 1,
		101, 192, 9004, 1, 1,
		102, 0, 9101, 1, 1,
		102, 64, 9102, 1, 1,
		102, 128, 9103, 1, 1,
		102, 192, 9104, 1, 1,
	])
	eng.call("build", pieces, items, 100)
	# Junction tuple: [1=splitter, unit=500, side=0, in0, in1, out0, out1, prio_in=-1, prio_out=-1, filter=0, mode=0]
	eng.call("set_junctions", PackedInt64Array([1, 500, 0, 101, 102, 103, 104, -1, -1, 0, 0]))
	# Initial OBS_ROW at tick 100 with since=100 (o.tick - since == 0 < 24): must NOT open HOLD_OPEN, must flow!
	eng.call("observe", PackedInt64Array([4, 1000, 100, 100, 9001, 9101]), 105)
	var ws_init: Dictionary = eng.call("wire_stats")
	var snap_init: PackedInt64Array = eng.call("snapshot")
	var out_cnt_init := 0
	for i in range(0, snap_init.size(), 5):
		if snap_init[i] == 103 or snap_init[i] == 104:
			out_cnt_init += 1
	_check(int(ws_init.get("open_holds", -1)) == 0 and out_cnt_init >= 2,
		"row_flow_adaptive: initial OBS_ROW (since==tick) does not lock HOLD_OPEN and flows (open_holds=%s, out=%d)" % [
			ws_init.get("open_holds", -1), out_cnt_init])
	# Alternating front changes every 6 ticks + temporary f==0 gap then new front stay unlocked and flow continuously.
	eng.call("observe", PackedInt64Array([4, 1000, 106, 100, 9002, 9101]), 111)
	eng.call("observe", PackedInt64Array([4, 1000, 112, 106, 0, 9102]), 117)
	eng.call("observe", PackedInt64Array([4, 1000, 118, 118, 9003, 9103]), 130)
	var ws_flow: Dictionary = eng.call("wire_stats")
	var snap_flow: PackedInt64Array = eng.call("snapshot")
	var out_cnt_flow := 0
	for i in range(0, snap_flow.size(), 5):
		if snap_flow[i] == 103 or snap_flow[i] == 104:
			out_cnt_flow += 1
	_check(int(ws_flow.get("open_holds", -1)) == 0 and out_cnt_flow >= 6,
		"row_flow_adaptive: alternating + gap OBS_ROW stays unlocked and flows (open_holds=%s, out=%d)" % [
			ws_flow.get("open_holds", -1), out_cnt_flow])

	# 3. Confirmed standing splitters DO open HOLD_OPEN:
	# (a) Initial sighting already standing >= 24 ticks (o.tick - since >= 24)
	var eng_s1: RefCounted = ClassDB.instantiate("BeltLinesNative")
	eng_s1.call("set_window", 32)
	eng_s1.call("set_bus_fix", BeltV2.bus_fix_mask())
	eng_s1.call("build", pieces, items, 100)
	eng_s1.call("set_junctions", PackedInt64Array([1, 500, 0, 101, 102, 103, 104, -1, -1, 0, 0]))
	eng_s1.call("observe", PackedInt64Array([4, 1000, 124, 100, 9001, 9101]), 130)
	var snap_s1: PackedInt64Array = eng_s1.call("snapshot")
	var out_cnt_s1 := 0
	for i in range(0, snap_s1.size(), 5):
		if snap_s1[i] == 103 or snap_s1[i] == 104:
			out_cnt_s1 += 1
	_check(int(eng_s1.call("wire_stats").get("open_holds", -1)) == 2 and out_cnt_s1 == 0,
		"row_flow_adaptive: confirmed standing (o.tick - since >= 24) opens HOLD_OPEN (open_holds=%s, out=%d)" % [
			eng_s1.call("wire_stats").get("open_holds", -1), out_cnt_s1])
	# (b) Repeated unchanged front >= 24 ticks after initial sighting (t=100 -> t=124)
	var eng_s2: RefCounted = ClassDB.instantiate("BeltLinesNative")
	eng_s2.call("set_window", 32)
	eng_s2.call("set_bus_fix", BeltV2.bus_fix_mask())
	eng_s2.call("build", pieces, items, 100)
	eng_s2.call("set_junctions", PackedInt64Array([1, 500, 0, 101, 102, 103, 104, -1, -1, 0, 0]))
	eng_s2.call("observe", PackedInt64Array([4, 1000, 100, 100, 9001, 9101]), 105)
	_check(int(eng_s2.call("wire_stats").get("open_holds", -1)) == 0,
		"row_flow_adaptive: t=100 initial row stays open before 24t confirmation")
	eng_s2.call("observe", PackedInt64Array([4, 1000, 124, 100, 9001, 9101]), 130)
	_check(int(eng_s2.call("wire_stats").get("open_holds", -1)) == 2,
		"row_flow_adaptive: unchanged front at t=124 (>= 24t) opens HOLD_OPEN (open_holds=%s)" % [
			eng_s2.call("wire_stats").get("open_holds", -1)])


func _zdrop_non_expiry_slow_speed() -> void:
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off"]))
	var ad: RefCounted = BeltV2.new()
	var z1 := lane(71, 1, 1)
	var z0 := lane(70, 1, 0, Y, 1, int(z1[0]))
	var z_key := int(z0[0])
	ad.route([{"t": "bs", "k": 100, "lm": flat([z0, z1]), "sl": flat([sl(z_key, 100, []), sl(int(z1[0]), 100, [])])}])
	ad.route([{"t": "bs", "k": 106}])
	var uid: int = ad.drop_standin(7, z_key, 128.0, 103)
	_check(uid != 0 and ad.drop_standins.size() == 1, "zdrop non-expiry setup: standin placed on tick 103")
	# Simulate 1/60x game speed: > DROP_STANDIN_MSEC wall clock elapsed while engine only moved 30 ticks (<= 60).
	ad.eng.call("step_to", 133)
	var expired_early: int = ad.expire_standins(Time.get_ticks_msec() + BeltV2.DROP_STANDIN_MSEC + 2000)
	_check(expired_early == 0 and ad.drop_standins.size() == 1,
		"zdrop 1/60x slow-speed: standin does NOT expire while tick_nowait() - sd[3] <= 60 (expired=%d left=%d)" % [expired_early, ad.drop_standins.size()])
	# Once > 60 game ticks have elapsed, standin expires cleanly.
	ad.eng.call("step_to", 164)
	var expired_late: int = ad.expire_standins(Time.get_ticks_msec() + BeltV2.DROP_STANDIN_MSEC + 2000)
	_check(expired_late == 1 and ad.drop_standins.is_empty(),
		"zdrop: standin expires once tick_nowait() - sd[3] > 60 (expired=%d left=%d)" % [expired_late, ad.drop_standins.size()])
