extends SceneTree
## Belt v2 stage 2, track B: the adapter's junction router, the wire's evidence through it, and the Z drop / F events
## (belt_v2_adapter.gd with --belt-v2-junctions, --belt-v2-hints, --belt-v2-ie), headless, on made-up `bs` updates:
##
##   godot --headless --audio-driver Dummy --path client -s res://tests/belt_v2_router_m2_test.gd
##
## 1. Switches: defaults (junctions auto, hints on, relabel on, sink-quiet-out 7, ie zdrop) and each value parsed.
## 2. `--belt-v2-junctions=off` is M1's router (a splitter's network stays on v1); `=on`: a splitter, a side-load stay on v2
##    with the networks they join, a lane splitter and a belt switched off (`of`) still send their network to v1; a lane
##    that joins a network all on v2 takes the fast path (no walk).
## 3. Splitter sides whose four lanes are on v2 are given to the wire (`junction_sides`); `sx` / `sh` of such a side reach
##    the engine (the calls log) and are left out of v1's parts; an `sx` of a side on v1 is kept for v1.
## 4. `ie` kind 6 unit 0 on a v2 lane is a `put` on its tick (kept once for the three times a record comes), `pku` a `take`;
##    --belt-v2-ie=off none; `all` also a hand's; the puts for the flights (`take_drop_puts`).
## 5. `drop_point` finds the nearest lane on v2 within 0.6 tile (none beyond), `lane_point` its place.
## 6. (integration) with the engine's junction rules (`auto`): the adapter sends real junction records, a splitter's inputs
##    end at its side (END_SPLIT, priorities, filter and mode from `lm` extra; `--belt-v2-outprio`), its items cross into the
##    outputs by the rule; a side lane ends at its join (END_SIDE, N from the geometry, limit 63) and joins the main lane.
## 7. (--belt-v2-predict-takes) a full balancer-like stop: an inserter's pick off a splitter's output belt lets that output
##    walk up and the splitter's waiting input cross and move on the game's ticks, with no read; off: all stand.
## Skips (exit 0) without the native library. Exit 1 at the end on any failure.

const NativeLibrary := preload("res://scripts/native_library.gd")
const BeltV2 := preload("res://scripts/world/belt_v2_adapter.gd")

const Y := 10820
const SPEED := 8

var fails := 0
var checks := 0


func _init() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_exists("BeltLinesNative"):
		print("belt_v2_router_m2_test: SKIP (no native library with BeltLinesNative)")
		quit(0)
		return
	if not ClassDB.instantiate("BeltLinesNative").has_method("set_junctions"):
		print("belt_v2_router_m2_test: SKIP (library without set_junctions: rebuild belt_sim)")
		quit(0)
		return
	_switches()
	_router()
	_evidence()
	_events()
	_points()
	_rules()
	_prep_slices()
	_walk_fix()
	_predict_takes_split()
	_m5_spaceage_router()
	BeltV2.read_flags(PackedStringArray())
	print("belt_v2_router_m2_test: %d checks, %d failures" % [checks, fails])
	print("belt_v2_router_m2_test: %s" % ("PASS" if fails == 0 else "FAIL"))
	quit(1 if fails > 0 else 0)


func _check(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		fails += 1
		print("FAIL: " + what)


static func flat(recs: Array) -> PackedInt64Array:
	var out := PackedInt64Array()
	for r: Array in recs:
		for v in r:
			out.append(int(v))
	return out


## An east-going lane in tile column i of row y: [key, kind, length, step, x0, y0 (exit), xm, ym, x1, y1 (entry), extra, next].
static func lane(key: int, i: int, y: int = Y, kind: int = 1, nxt: int = 0, extra: int = 0) -> Array:
	var ex := (i + 1) * 256
	return [key, kind, 256, SPEED, ex, y, ex - 128, y, ex - 255, y, extra, nxt]


static func sl(key: int, tick: int, items: Array) -> Array:
	var r := [key, tick, items.size()]
	for it: Array in items:
		r.append_array(it)
	return r


func _start(args: Array) -> RefCounted:
	var a := PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off"])
	a.append_array(PackedStringArray(args))
	BeltV2.read_flags(a)
	return BeltV2.new()


func _switches() -> void:
	BeltV2.read_flags(PackedStringArray())
	_check(BeltV2.junctions_mode == 0 and BeltV2.hints_on and BeltV2.relabel_on and BeltV2.sink_quiet_out == 7
		and BeltV2.ie_mode == "all", "defaults")
	BeltV2.read_flags(PackedStringArray(["--belt-v2-junctions=on", "--belt-v2-hints=off", "--belt-v2-relabel=off",
		"--belt-v2-sink-quiet-out=3", "--belt-v2-ie=zdrop"]))
	_check(BeltV2.junctions_mode == 1 and not BeltV2.hints_on and not BeltV2.relabel_on and BeltV2.sink_quiet_out == 3
		and BeltV2.ie_mode == "zdrop", "values parsed")
	BeltV2.read_flags(PackedStringArray(["--belt-v2-junctions=off", "--belt-v2-ie=off"]))
	_check(BeltV2.junctions_mode == 2 and BeltV2.ie_mode == "off", "off parsed")
	BeltV2.read_flags(PackedStringArray())
	_check(BeltV2.junctions_mode == 0 and BeltV2.hints_on and BeltV2.ie_mode == "all", "a new read puts the defaults back")


func _bs(k: int, lanes: Array, extra := {}) -> Dictionary:
	var sls := PackedInt64Array()
	for r: Array in lanes:
		for v in sl(int(r[0]), k, [[int(r[0]) * 100, 7, 128, 1]]):
			sls.append(int(v))
	var m := {"t": "bs", "k": k, "lm": flat(lanes), "sl": sls}
	m.merge(extra, true)
	return m


## Feed belts F0, F1 (units 60, 61, line 1) -> a splitter (unit 62) -> outs O0, O1 (units 63, 64).
func _net() -> Array:
	var recs: Array = []
	recs.append(lane(60 * 8 + 1, 0, Y, 1, 62 * 8 + 1))
	recs.append(lane(61 * 8 + 1, 0, Y + 256, 1, 62 * 8 + 2))
	for line in range(1, 9):
		var side := (line - 1) % 2
		var row := Y + 256 * side
		var is_in := line <= 4
		var nxt := 0
		if not is_in:
			nxt = (63 + side) * 8 + 1
		var r := lane(62 * 8 + line, 1 if is_in else 2, row, 5 if is_in else 6, nxt)
		recs.append(r)
	recs.append(lane(63 * 8 + 1, 3, Y, 1))
	recs.append(lane(64 * 8 + 1, 3, Y + 256, 1))
	return recs


func _router() -> void:
	# off = M1: the splitter's network stays on v1
	var ad := _start(["--belt-v2-junctions=off"])
	var net := _net()
	ad.route([_bs(100, net)])
	_check(ad.v2_count() == 0 and ad.v1_count() == net.size(), "junctions off: the splitter's network on v1: %s" % ad.counters)
	# on: the splitter's network is on v2 whole
	ad = _start(["--belt-v2-junctions=on"])
	ad.route([_bs(100, net)])
	_check(ad.v2_count() == net.size() and ad.v1_count() == 0, "junctions on: the splitter's network on v2: v2 %d v1 %d" % [ad.v2_count(), ad.v1_count()])
	_check(int(ad.counters["junction_sides"]) == 2, "both sides given to the wire: %s" % ad.counters["junction_sides"])
	_check(int(ad.eng.call("line_count")) >= 1 and bool(ad.eng.call("ledger_ok")), "the engine holds them, ledger ok")
	# with legacy switches off/v1, a lane splitter and a circuit-switched belt send their network to v1
	ad = _start(["--belt-v2-junctions=on", "--belt-v2-lane-splitter=off", "--belt-v2-stopped=v1"])
	var lsp: Array = [lane(70 * 8 + 1, 0, Y, 5, 0), lane(70 * 8 + 2, 0, Y + 256, 5, 0), lane(70 * 8 + 3, 1, Y, 6, 0), lane(70 * 8 + 4, 1, Y + 256, 6, 0)]
	var plain: Array = [lane(80 * 8 + 1, 0, Y + 2048), lane(81 * 8 + 1, 1, Y + 2048), lane(82 * 8 + 1, 2, Y + 2048)]
	var circ: Array = [lane(90 * 8 + 1, 0, Y + 4096), lane(91 * 8 + 1, 1, Y + 4096)]
	ad.route([_bs(100, lsp + plain + circ, {"of": PackedInt64Array([91, 1])})])
	for r: Array in lsp:
		_check(ad.has_v1(int(r[0])), "a lane splitter stays on v1: %d" % int(r[0]))
	for r: Array in circ:
		_check(ad.has_v1(int(r[0])), "a circuit-switched belt's network on v1: %d" % int(r[0]))
	for r: Array in plain:
		_check(ad.has_v2(int(r[0])), "a plain run beside them on v2: %d" % int(r[0]))
	# the fast path: a lane next to lanes all on v2 joins without a walk (the network is not walked: no bad lane, no v1)
	var routes_before := int(ad.counters["routes"])
	var extra: Array = [lane(83 * 8 + 1, 3, Y + 2048)]
	ad.route([_bs(106, extra)])
	_check(ad.has_v2(int(extra[0][0])), "a lane after a plain run joins v2")
	_check(int(ad.counters["routes"]) == routes_before + 1, "one route pass")
	# a bad lane arriving later still sends its network back: demoted
	var bad: Array = [lane(84 * 8 + 1, 4, Y + 2048, 5, 0), lane(84 * 8 + 3, 4, Y + 2048, 6, 0)]
	ad.route([_bs(112, bad)])
	_check(ad.has_v1(int(extra[0][0])) and ad.has_v1(int(plain[0][0])), "a lane splitter joining the run: its network back on v1")


func _evidence() -> void:
	var ad := _start(["--belt-v2-junctions=on"])
	var net := _net()
	var reads := PackedInt64Array()
	for r: Array in net:
		for v in sl(int(r[0]), 100, [[int(r[0]) * 100, 7, 128, 1]]):
			reads.append(int(v))
	ad.route([{"t": "bs", "k": 100, "lm": flat(net), "sl": reads}])
	_check(int(ad.counters["junction_sides"]) == 2, "sides set: %s" % ad.counters["junction_sides"])
	ad.eng.call("set_calls_log", true)
	var in0 := 62 * 8 + 1
	# a hint: item 7 on output 1 at tick 104 (out0 7, out1 0 would put it on 0): [unit, side, tick, out0, out1, in0, in1]
	var sx := PackedInt64Array([62, 0, 104, 9001, 0, 0, 0, 62, 1, 104, 0, 0, 5, 6])
	var out: Array = ad.route([{"t": "bs", "k": 106, "sx": sx, "sh": PackedInt64Array([in0, 105])}])
	var v1: Dictionary = out[0]
	var kept: Variant = v1.get("sx")
	_check(kept == null or kept.size() == 0, "sx of sides on v2 left out of v1's parts: %s" % [kept])
	var ws: Dictionary = ad.eng.call("wire_stats")
	_check(int(ws["sides"]) == 2, "the wire knows both sides: %s" % [ws["sides"]])
	_check(int(ws["ev_hint"]) == 2 and int(ws["ev_row"]) == 0, "both hints reached the wire: hints %s rows %s" % [ws["ev_hint"], ws["ev_row"]])
	_check(int(ws["ev_held"]) == 1, "the sh reached the wire as a held input: %s" % [ws["ev_held"]])
	# a packed row (out0 -1) is a row
	ad.route([{"t": "bs", "k": 112, "sx": PackedInt64Array([62, 0, 110, -1, 108, 5, 6])}])
	ws = ad.eng.call("wire_stats")
	_check(int(ws["ev_row"]) == 1, "a packed row counted as a row: %s" % [ws["ev_row"]])
	# hints off: the sx is not evidence (and is still left out of v1's parts)
	ad = _start(["--belt-v2-junctions=on", "--belt-v2-hints=off"])
	ad.route([{"t": "bs", "k": 100, "lm": flat(net), "sl": reads}])
	ad.eng.call("set_calls_log", true)
	out = ad.route([{"t": "bs", "k": 106, "sx": sx}])
	_check(int(ad.eng.call("wire_stats")["ev_hint"]) == 0, "hints off: none counted")
	# sides on v1 keep their sx for v1
	ad = _start(["--belt-v2-junctions=off"])
	ad.route([{"t": "bs", "k": 100, "lm": flat(net), "sl": reads}])
	out = ad.route([{"t": "bs", "k": 106, "sx": sx}])
	_check(out[0].get("sx") != null and out[0]["sx"].size() == sx.size(), "v1's sx kept when the sides are on v1")


func _events() -> void:
	var ad := _start(["--belt-v2-junctions=on", "--belt-v2-ie=zdrop"])
	var plain: Array = [lane(80 * 8 + 1, 0), lane(81 * 8 + 1, 1, Y, 1, 0), lane(82 * 8 + 1, 2)]
	plain[0][11] = plain[1][0]
	plain[1][11] = plain[2][0]
	var key: int = plain[1][0]
	ad.route([_bs(100, plain)])
	var rec: Array = [6, 0, 104, key, 100, 777001, 7, 1, 0]  # kind, unit, tick, lane key, place, unique id, item, stack, --
	var msg := {"t": "ie", "k": 104, "l": rec}
	_check(ad.route_ie(msg) == 1, "a Z drop's put on a v2 lane")
	_check(ad.route_ie(msg) == 0, "the same record again: once")
	_check(int(ad.counters["ie_puts"]) == 1, "counted")
	var puts: Array = ad.take_drop_puts()
	_check(puts.size() == 1 and int(puts[0][0]) == 104 and int(puts[0][1]) == 7 and int(puts[0][2]) == key, "the drop's put for its flight: %s" % [puts])
	_check(ad.take_drop_puts().is_empty(), "taken once")
	ad.route([{"t": "bs", "k": 110}])
	var pi: PackedInt64Array = ad.eng.call("piece_items", key)
	var found := false
	for q in range(0, pi.size(), 4):
		found = found or pi[q] == 777001
	_check(found, "the engine has the dropped item on the lane")
	# a hand's put is not a Z drop's: not without `all`
	var hand := {"t": "ie", "k": 106, "l": [6, 12, 106, key, 40, 888001, 7, 1, 0]}
	_check(ad.route_ie(hand) == 0, "a hand's put not an event under zdrop")
	# pku takes it
	var pku := {"t": "pku", "k": 112, "l": [[0, 0, 7, 1, key, 777001, 0, 100]]}
	_check(ad.route_pku(pku) == 1, "F's take of a v2 lane's item")
	_check(ad.route_pku(pku) == 0, "once")
	ad.route([{"t": "bs", "k": 116}])
	pi = ad.eng.call("piece_items", key)
	found = false
	for q in range(0, pi.size(), 4):
		found = found or pi[q] == 777001
	_check(not found, "the item is gone from the engine after the take")
	# the ground and v1 lanes are not its: a ground pickup (r[4] 0) and a lane not on v2
	_check(ad.route_pku({"t": "pku", "k": 112, "l": [[0, 0, 7, 1, 0, 5, 0, 0], [0, 0, 7, 1, 999, 6, 0, 0]]}) == 0, "ground and v1 lanes left alone")
	# off: nothing; all: also a hand's
	ad = _start(["--belt-v2-junctions=on", "--belt-v2-ie=off"])
	ad.route([_bs(100, plain)])
	_check(ad.route_ie(msg) == 0 and ad.route_pku(pku) == 0, "ie off: no events")
	ad = _start(["--belt-v2-junctions=on", "--belt-v2-ie=all"])
	ad.route([_bs(100, plain)])
	_check(ad.route_ie(hand) == 1, "ie all: a hand's put too")
	_check(ad.take_drop_puts().is_empty(), "a hand's put is no drop's")
	# (track round) the same hand's item told again later (the item is on the line already): put once, not twice
	var again := {"t": "ie", "k": 108, "l": [6, 12, 108, key, 72, 888001, 7, 1, 0]}
	for mode in ["once", "plain"]:
		ad = _start(["--belt-v2-junctions=on", "--belt-v2-hand-puts=" + mode])
		ad.route([_bs(100, plain)])
		ad.route_ie(hand)
		ad.route_ie(again)
		ad.route([{"t": "bs", "k": 112}])
		var nh := 0
		for pk: int in [plain[0][0], plain[1][0], plain[2][0]]:
			var hp: PackedInt64Array = ad.eng.call("piece_items", pk)
			for q in range(0, hp.size(), 4):
				nh += 1 if hp[q] == 888001 else 0
		if mode == "once":
			_check(nh == 1, "hand puts once: the item on the line once (%d)" % nh)
		else:
			_check(nh == 1, "hand puts plain: single-owner uid rejects duplicate (%d)" % nh)
	# deltas (`z` 1): the second record is relative to the first
	ad = _start(["--belt-v2-junctions=on"])
	ad.route([_bs(100, plain)])
	var dm := {"t": "ie", "k": 104, "z": 1, "l": [6, 0, 104, key, 100, 700001, 7, 1, 0, 0, 0, 2, 0, 20, 1, 0, 0, 0]}
	_check(ad.route_ie(dm) == 2, "delta-coded records: %d" % int(ad.counters["ie_puts"]))


func _points() -> void:
	var ad := _start(["--belt-v2-junctions=on"])
	var plain: Array = [lane(80 * 8 + 1, 0), lane(81 * 8 + 1, 1)]
	plain[0][11] = plain[1][0]
	ad.route([_bs(100, plain)])
	# lane 81 runs x 256..511 on row Y; a point 0.3 tile (77) off the lane at x 384
	var hit: Array = ad.drop_point(384.0, float(Y) + 77.0)
	_check(not hit.is_empty() and int(hit[0]) == int(plain[1][0]), "the lane under the point: %s" % [hit])
	_check(not hit.is_empty() and absf(float(hit[1]) - 128.0) < 3.0, "its place near the middle (a lane is 256 long): %s" % [hit])
	_check(ad.drop_point(384.0, float(Y) + 400.0).is_empty(), "none beyond 0.6 tile")
	var wp: Vector2 = ad.lane_point(int(plain[1][0]), 128.0)
	_check(absf(wp.x - 384.0 / 256.0) < 0.02 and absf(wp.y - float(Y) / 256.0) < 0.02, "lane_point: %s" % [wp])


const END_SPLIT := 4
const END_SIDE := 5


## Whether the engine has `uid` on a line holding piece `key`.
static func _on_piece_line(eng: RefCounted, uid: int, key: int) -> bool:
	var li: int = eng.call("find_uid", uid)
	return li >= 0 and li == int(eng.call("line_of", key))


func _rules() -> void:
	var ad := _start([])
	_check(bool(ad.eng.call("engine_has_junctions")), "the engine has the junction rules (auto routes junctions)")
	# the splitter with input priority left (1) and output priority right (2), no filter: extra 1 + 3 * 2
	var net := _net()
	for r: Array in net:
		if int(r[1]) == 5:
			r[10] = 1 + 3 * 2
	ad.route([_bs(100, net)])
	_check(ad.v2_count() == net.size(), "auto: the splitter's network on v2")
	_check(int(ad.eng.call("side_count")) == 2, "two splitter sides in the engine: %d" % int(ad.eng.call("side_count")))
	var si: PackedInt64Array = ad.eng.call("side_info", 0)
	_check(si.size() > 9 and si[6] == 0 and si[7] == 1 and si[9] == 1, "in prio left, out prio right, unsure (no filter): %s" % [si])
	var in0 := 62 * 8 + 1
	var li := int(ad.eng.call("line_of", in0))
	_check(li >= 0 and int(ad.eng.call("line_info", li)[2]) == END_SPLIT, "the input line ends at the side (END_SPLIT)")
	# the input's item (read at 128 of 256 on lane 62*8+1... the splitter input piece) crosses by the rule
	var uid := in0 * 100
	ad.route([{"t": "bs", "k": 160}])
	_check(not _on_piece_line(ad.eng, uid, in0) and int(ad.eng.call("find_uid", uid)) >= 0, "the input's item crossed into an output by tick 160")
	var crossed := 0
	for s in 2:
		crossed += int((ad.eng.call("side_info", s) as PackedInt64Array)[13])
	_check(crossed >= 2, "crossings counted on the sides: %d" % crossed)
	_check(bool(ad.eng.call("ledger_ok")) and bool(ad.eng.call("check_blocks")), "ledger and blocks ok")
	# --belt-v2-outprio=observed: such a side is never predicted
	ad = _start(["--belt-v2-outprio=observed"])
	ad.route([_bs(100, net)])
	_check(int((ad.eng.call("side_info", 0) as PackedInt64Array)[9]) == 2, "outprio observed: the side's mode 2")
	# a side-load: unit 31's lane (x 257..512 on row Y2) and a south-going lane ending at its middle (x 384)
	ad = _start([])
	var y2 := Y + 4096
	var main: Array = [lane(30 * 8 + 1, 0, y2), lane(31 * 8 + 1, 1, y2)]
	main[0][11] = main[1][0]
	var sx := 1 * 256 + 128
	var side: Array = [32 * 8 + 1, 1, 256, SPEED, sx, y2 - 100, sx, y2 - 228, sx, y2 - 355, 0, 0]
	ad.route([_bs(100, main + [side])])
	_check(ad.v2_count() == 3, "the side-load's network on v2")
	_check(int(ad.eng.call("join_count")) == 1 and int(ad.counters["junction_joins"]) == 1, "one join record")
	var ji: PackedInt64Array = ad.eng.call("join_info", 0)
	_check(ji.size() > 6 and ji[0] == 32 * 8 + 1 and ji[1] == 31 * 8 + 1 and ji[4] == 128 and ji[5] == 63 and ji[6] == 0,
			"join: side key, main key, N 128 (512 - 384), limit 63, by rule: %s" % [ji])
	var sli := int(ad.eng.call("line_of", 32 * 8 + 1))
	_check(sli >= 0 and int(ad.eng.call("line_info", sli)[2]) == END_SIDE, "the side lane ends at its join (END_SIDE)")
	var suid := (32 * 8 + 1) * 100
	ad.route([{"t": "bs", "k": 140}])
	_check(not _on_piece_line(ad.eng, suid, 32 * 8 + 1) and int(ad.eng.call("find_uid", suid)) >= 0, "the side lane's item joined the main lane")
	_check(bool(ad.eng.call("ledger_ok")), "ledger ok after the join")


## (round 15, --belt-v2-prep-budget) A burst of lanes prepared over several pumps is routed as in one route_now: the same
## lanes on v2 and v1, the same engine lines, the same parts for v1; the next update waits behind it.
func _burst() -> Array:
	var recs: Array = []
	for row in 3:
		var y := Y + 1024 * row
		for i in 40:
			var key := (200 + row * 50 + i) * 8 + 1
			var nxt := (200 + row * 50 + i + 1) * 8 + 1 if i < 39 else 0
			recs.append(lane(key, i, y, 1, nxt))
	# a lane splitter at the end of row 2: its seed needs a walk, so it and the seeds after it are left to route_now
	recs.append(lane(400 * 8 + 1, 40, Y + 2048, 5, 0))
	recs.append(lane(400 * 8 + 3, 41, Y + 2048, 6, 0))
	return recs


func _prep_slices() -> void:
	var burst := _burst()
	var after: Array = [lane(500 * 8 + 1, 0, Y + 8192)]
	var ref := _start(["--belt-v2-junctions=on", "--belt-v2-lane-splitter=off", "--belt-v2-prep-budget=off"])
	var ref_out: Array = ref.route([_bs(100, burst)])
	ref_out.append_array(ref.route([_bs(106, after)]))
	var ad := _start(["--belt-v2-junctions=on", "--belt-v2-lane-splitter=off", "--belt-v2-prep-budget=0.001"])
	_check(BeltV2.prep_budget_us == 1, "prep budget parsed: %d" % BeltV2.prep_budget_us)
	ad._held.append([_bs(100, burst)])
	ad._held.append([_bs(106, after)])
	var out: Array = []
	var pumps := 0
	while not ad._held.is_empty() and pumps < 1000:
		out.append_array(ad.pump())
		pumps += 1
	_check(ad._held.is_empty() and pumps > 3, "the burst took several pumps: %d" % pumps)
	_check(int(ad.counters.get("prep_sliced", 0)) > 0 and int(ad.counters.get("prepped", 0)) == 1, "prepared ahead once: %s" % ad.counters)
	_check(ad.v2_keys() == ref.v2_keys() and ad.v1_keys() == ref.v1_keys(), "same lanes on v2 (%d vs %d) and v1 (%d vs %d)" % [ad.v2_count(), ref.v2_count(), ad.v1_count(), ref.v1_count()])
	_check(ad.has_v1(400 * 8 + 1) and ad.has_v2(200 * 8 + 1), "the lane splitter on v1, the plain rows on v2")
	_check(int(ad.eng.call("line_count")) == int(ref.eng.call("line_count")) and bool(ad.eng.call("ledger_ok")), "same engine lines: %d vs %d" % [int(ad.eng.call("line_count")), int(ref.eng.call("line_count"))])
	_check(str(out) == str(ref_out), "same parts for v1")
	# off: one pump routes it all
	var ad2 := _start(["--belt-v2-junctions=on", "--belt-v2-lane-splitter=off", "--belt-v2-prep-budget=off"])
	ad2._held.append([_bs(100, burst)])
	ad2.pump()
	_check(ad2._held.is_empty() and int(ad2.counters.get("prepped", 0)) == 0, "off: routed in one pump, nothing prepared")


## (round 16, --belt-v2-walk-fix) A splitter arriving in the same update as its row: the row's lanes were joined the fast
## way before the splitter's seed walked the network, and the walk stopped at them, so the row came out split between v1
## and v2. Now the whole network goes to v1 in the C++ router.
func _walk_fix() -> void:
	var burst := _burst()
	var row2: Array = []
	for i in 40:
		row2.append((300 + i) * 8 + 1)
	for fix in ["on", "off"]:
		var ad := _start(["--belt-v2-junctions=on", "--belt-v2-lane-splitter=off", "--belt-v2-prep-budget=off", "--belt-v2-walk-fix=" + fix])
		ad.route([_bs(100, burst)])
		var on_v1 := 0
		for k: int in row2:
			if ad.has_v1(k):
				on_v1 += 1
		if fix == "on":
			_check(on_v1 == 40 and ad.has_v1(400 * 8 + 1), "walk fix: the splitter's whole row on v1: %d of 40" % on_v1)
			_check(ad.has_v2(200 * 8 + 1) and ad.has_v2(250 * 8 + 1), "walk fix: the other rows stay on v2")
		else:
			_check(on_v1 > 0 and on_v1 < 40, "walk fix off: the row split as before: %d of 40 on v1" % on_v1)


## (--belt-v2-predict-takes, task lt-v2stopgo) A stop-go input into a splitter: feeders F0 -> splitter 72 side 0 (inputs
## lines 1 and 3) -> outputs (lines 5, 7) -> belts O0 (unit 73), O1 (unit 74), dead ends; every lane packed and standing
## (items of kind 7, 64 apart). On tick 103 an inserter picks one item off O0 (`ie` kind 1). on: the hindmost item on O0
## goes, O0's line walks up, the splitter's waiting input item crosses into the room (the rule's own tick) and the input's
## line behind it moves, all before any read (as the game's balancers start); off (before): nothing moves till a read.
func _predict_takes_split() -> void:
	for mode in ["on", "off"]:
		var ad := _start(["--belt-v2-predict-takes=" + mode])
		var recs: Array = []
		recs.append(lane(70 * 8 + 1, 0, Y, 1, 72 * 8 + 1))
		recs.append(lane(71 * 8 + 1, 0, Y + 256, 1, 72 * 8 + 3))
		recs.append(lane(72 * 8 + 1, 1, Y, 5))
		recs.append(lane(72 * 8 + 3, 1, Y + 256, 5))
		recs.append(lane(72 * 8 + 5, 1, Y, 6, 73 * 8 + 1))
		recs.append(lane(72 * 8 + 7, 1, Y + 256, 6, 74 * 8 + 1))
		recs.append(lane(73 * 8 + 1, 2, Y, 1))
		recs.append(lane(74 * 8 + 1, 2, Y + 256, 1))
		var sls := PackedInt64Array()
		var uid := 0
		for r: Array in recs:
			var key := int(r[0])
			var its: Array = []
			if key != 71 * 8 + 1 and key != 72 * 8 + 3:
				for q in 4:
					uid += 1
					its.append([key * 10 + q, 7, q * 64, 1])
			for v in sl(key, 100, its):
				sls.append(int(v))
		ad.route([{"t": "bs", "k": 100, "lm": flat(recs), "sl": sls}])
		ad.route([{"t": "bs", "k": 102}])
		var in_front := (72 * 8 + 1) * 10  # the input's front item
		var feed_back := (70 * 8 + 1) * 10 + 3  # the feeder's hindmost
		var o0_back := (73 * 8 + 1) * 10 + 3
		var fb0 := _place_of(ad.eng, feed_back, 70 * 8 + 1)
		var recs_ie := [4, 9002, 101, 0, 0, 0, 2 * 256 + 128, Y - 200, 0, 1, 9002, 103, 1, 7, 0, 2 * 256 + 140, Y, 73]
		for rep in 3:
			ad.route_ie({"t": "ie", "l": recs_ie})
		ad.route([{"t": "bs", "k": 130}])
		var gone := int(ad.eng.call("find_uid", o0_back)) < 0
		var crossed := not _on_piece_line(ad.eng, in_front, 72 * 8 + 1) and int(ad.eng.call("find_uid", in_front)) >= 0
		var fb1 := _place_of(ad.eng, feed_back, 70 * 8 + 1)
		var tag := "predict-takes=%s" % mode
		if mode == "on":
			_check(gone, "%s: the inserter took O0's hindmost item on its tick" % tag)
			_check(crossed, "%s: the splitter's waiting input item crossed into the room by tick 130" % tag)
			_check(fb0 >= 0 and fb1 >= 0 and fb1 < fb0, "%s: the input's line behind moved up (%d -> %d)" % [tag, fb0, fb1])
		else:
			_check(not gone and not crossed and fb1 == fb0, "%s: as before, all stand till a read (gone %s, crossed %s, %d -> %d)" % [
				tag, gone, crossed, fb0, fb1])
		_check(bool(ad.eng.call("ledger_ok")) and bool(ad.eng.call("check_blocks")), "%s: ledger and blocks ok" % tag)
	BeltV2.read_flags(PackedStringArray())


## The place (1/256 from the piece's front) of `uid` on piece `key`, -1 when not there.
static func _place_of(eng: RefCounted, uid: int, key: int) -> int:
	var have: PackedInt64Array = eng.call("piece_items", key)
	for q in range(0, have.size(), 4):
		if int(have[q]) == uid:
			return int(have[q + 3])
	return -1


## (M5) Space Age & Zero v1 Fallback defaults: circuit `of`, `lane-splitter`, `linked-belt`, and spoilage on v2.
func _m5_spaceage_router() -> void:
	# 1. Default flags: lane-splitter (1 SplitSide) + circuit-stopped + linked-belt stay on v2 (zero v1 fallback)
	var ad := _start([])
	# lane-splitter unit 500 (lines 1,2 in; 3,4 out -> lines 501*8+1, 502*8+1 out)
	var lsp: Array = [
		lane(500 * 8 + 1, 0, Y, 5, 0),
		lane(500 * 8 + 2, 0, Y + 256, 5, 0),
		lane(500 * 8 + 3, 1, Y, 6, 501 * 8 + 1),
		lane(500 * 8 + 4, 1, Y + 256, 6, 502 * 8 + 1),
		lane(501 * 8 + 1, 2, Y, 1, 0),
		lane(502 * 8 + 1, 2, Y + 256, 1, 0),
	]
	# circuit-switched belt unit 510 -> 511
	var circ: Array = [
		lane(510 * 8 + 1, 0, Y + 2048, 1, 511 * 8 + 1),
		lane(511 * 8 + 1, 1, Y + 2048, 1, 0),
	]
	# linked-belt input 520 -> loaded output 521 -> plain 522; cross-surface input 523 (-524*8+1); unlinked 525 (0)
	var lb_in := lane(520 * 8 + 1, 0, Y + 4096, 8, 521 * 8 + 1)
	lb_in[10] = 1
	var lb_out := lane(521 * 8 + 1, 10, Y + 4096, 8, 522 * 8 + 1)
	var lb_next := lane(522 * 8 + 1, 11, Y + 4096, 1, 0)
	var lb_sink := lane(523 * 8 + 1, 0, Y + 6144, 8, -(524 * 8 + 1))
	lb_sink[10] = 1
	var lb_dead := lane(525 * 8 + 1, 0, Y + 8192, 8, 0)
	lb_dead[10] = 1
	var all := lsp + circ + [lb_in, lb_out, lb_next, lb_sink, lb_dead]
	var sls := PackedInt64Array()
	sls.append_array(sl(500 * 8 + 1, 100, [[50001, 7, 0, 1], [50002, 7, 64, 1]]))
	sls.append_array(sl(500 * 8 + 2, 100, [[50003, 7, 0, 1]]))
	sls.append_array(sl(510 * 8 + 1, 100, [[51001, 7, 64, 1]]))
	sls.append_array(sl(520 * 8 + 1, 100, [[52001, 7, 128, 1]]))
	ad.route([{"t": "bs", "k": 100, "lm": flat(all), "sl": sls, "of": PackedInt64Array([510, 1])}])
	_check(ad.v1_count() == 0 and ad.v2_count() == all.size(),
		"M5 defaults: all lane-splitter, circuit, and linked-belt lanes on v2 (v2=%d, v1=%d)" % [ad.v2_count(), ad.v1_count()])
	_check(bool(ad.eng.call("piece_stopped", 510 * 8 + 1)) and not bool(ad.eng.call("piece_stopped", 511 * 8 + 1)),
		"M5 circuit of=1 stops piece 510 on build")
	# Step to 110: lane-splitter sends items to both outputs; stopped 510 holds item 51001 at 64; lb_in flows into lb_out
	ad.route([{"t": "bs", "k": 110}])
	_check(_place_of(ad.eng, 51001, 510 * 8 + 1) == 64, "M5 circuit stopped item 51001 held at 64")
	_check(int(ad.eng.call("find_uid", 52001)) >= 0, "M5 linked-belt item stays alive on engine")
	var sink_info: PackedInt64Array = ad.eng.call("line_info", int(ad.eng.call("line_of", 523 * 8 + 1)))
	var dead_info: PackedInt64Array = ad.eng.call("line_info", int(ad.eng.call("line_of", 525 * 8 + 1)))
	_check(sink_info.size() > 2 and int(sink_info[2]) == 1, "M5 cross-surface linked-belt is END_SINK (%s)" % [sink_info])
	_check(dead_info.size() > 2 and int(dead_info[2]) == 0, "M5 unlinked input linked-belt is END_DEAD (%s)" % [dead_info])
	# Toggle circuit 510 off (of=[510, 0]) -> EV_STOP resumes item 51001; sh on lane-splitter maps to side 0
	ad.eng.call("set_calls_log", true)
	ad.route([{"t": "bs", "k": 120, "of": PackedInt64Array([510, 0]), "sh": PackedInt64Array([500 * 8 + 1, 118])}])
	_check(not bool(ad.eng.call("piece_stopped", 510 * 8 + 1)), "M5 runtime of=0 unstops piece 510 via EV_STOP")
	_check(int(ad.eng.call("wire_stats")["ev_held"]) >= 1, "M5 lane-splitter sh routed to side 0 wire_held")
	_check(bool(ad.eng.call("ledger_ok")) and bool(ad.eng.call("check_blocks")), "M5 router ledger & blocks ok")
	# --belt-v2-linked-belt=off fallback check
	var ad_off := _start(["--belt-v2-linked-belt=off"])
	ad_off.route([_bs(100, [lb_dead])])
	_check(ad_off.has_v1(525 * 8 + 1) and ad_off.v2_count() == 0, "--belt-v2-linked-belt=off restores v1 fallback")
