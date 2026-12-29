extends SceneTree
## WireDecodeNative (C++, client/native/belt_sim) tests: WireEncode round-trip for bs/bfar, golden
## binary vectors (mv, bs v5-v8, bfar, chunk, ents, st, ih, rb, JSON, dg), random valid & mutated
## datagrams, tiles_from_runs, chart_rgb, packet_text, and throughput benchmark.
##   godot --headless --audio-driver Dummy --path client -s res://tests/wire_decode_native_test.gd -- [--n=N]

const WireDecode := preload("res://scripts/net/wire_decode.gd")
const WireEncode := preload("res://tests/wire_encode.gd")
const MessageDecode := preload("res://scripts/net/message_decode.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const BridgeScript := preload("res://scripts/net/bridge.gd")
const Switches := preload("res://scripts/switches.gd")
const BeltPlayback := preload("res://scripts/net/belt_playback.gd")
const MachineState := preload("res://scripts/net/machine_state.gd")

var rng := RandomNumberGenerator.new()
var fails := 0
var checked := 0


func _check(cond: bool, what: String) -> void:
	checked += 1
	if not cond:
		fails += 1
		if fails <= 16:
			print("FAIL: ", what)


func _initialize() -> void:
	rng.seed = 20260422
	var n := 3000
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--n="):
			n = int(a.substr(4))
	if not NativeLibrary.ensure() or not ClassDB.class_exists("WireDecodeNative"):
		print("wire_decode_native_test: WireDecodeNative not loaded, skipped")
		quit(0)
		return
	var nat: RefCounted = ClassDB.instantiate("WireDecodeNative")
	_test_wire_encode_round_trip(nat)
	_test_golden_vectors(nat)
	_test_record_lengths(nat)
	_test_playback(nat)
	_test_machine_state(nat)
	_test_tiles_from_runs(nat)
	_test_chart_rgb(nat)
	_test_packet_text(nat)
	_test_json_parser(nat)
	_test_ents_extras(nat)
	_bench_json_parser(nat)

	var packets: Array = []
	for i in n:
		packets.append(_datagram())
	var mutated: Array = []
	for p: PackedByteArray in packets:
		for k in 3:
			mutated.append(_mutate(p))
	var valid_ok := 0
	for p: PackedByteArray in packets:
		var r: Array = WireDecode.read(p)
		if int(r[3]) == 0:
			valid_ok += 1
		checked += 1
	_check(valid_ok > n * 8 / 10, "most random datagrams decode cleanly (%d / %d)" % [valid_ok, n])
	var bad_count := 0
	for p: PackedByteArray in mutated:
		var r: Array = nat.read(p, WireDecode.WIRE_VERSION)
		if int(r[3]) == 1:
			bad_count += 1
		checked += 1
	_check(bad_count > 0, "mutated datagrams trigger bad=1 (%d / %d)" % [bad_count, mutated.size()])
	print("valid: %d/%d ok | mutated: %d/%d refused (bad)" % [valid_ok, n, bad_count, mutated.size()])

	# Timing on the valid set.
	var t0 := Time.get_ticks_usec()
	for p: PackedByteArray in packets:
		nat.read(p, WireDecode.WIRE_VERSION)
	var t_nat := Time.get_ticks_usec() - t0
	var bytes := 0
	for p: PackedByteArray in packets:
		bytes += p.size()
	print("time over %d datagrams (%d KB): native %.1f ms" % [packets.size(), bytes / 1024, t_nat / 1000.0])
	print("wire_decode_native_test: %d checked, %d failures" % [checked, fails])
	quit(1 if fails > 0 else 0)


func _test_wire_encode_round_trip(nat: RefCounted) -> void:
	# bs round-trip via WireEncode (v5 with sx and negative lane keys)
	var key_pos := 100 * WireDecode.LANE_KEYS + 2
	var key_neg := -(101 * WireDecode.LANE_KEYS + 3)
	var bs_msg := {
		"t": "bs", "k": 420, "part": 1, "parts": 2, "p": 60, "w": 12,
		"fx": -128, "fy": 256, "fr": 3, "ld": 5,
		"lm": [key_pos, 10, 20, 30, 40, 50, 60, 70, 80, 90, 100, key_neg],
		"sl": [key_neg, 5, 2, 11, 1, 2, 3, 22, 4, 5, 6],
		"ew": [key_pos, 1, 2, 3],
		"sh": [key_neg, 99],
		"pc": [key_pos, 7, 8, 9, 10],
		"pu": [key_neg, 12, 13],
		"dl": [key_pos],
		"of": [101, 4],
		"qu": [1, "iron-plate", 2, "copper-cable"],
		"sx": [50, 1, 420, 1, 2, 3, 4],
	}
	var rt_bs: Dictionary = WireEncode.round_trip(bs_msg, 5)
	_check(not rt_bs.is_empty(), "WireEncode bs round-trip succeeds")
	for k: String in ["t", "k", "part", "parts", "p", "w", "fx", "fy", "fr", "ld"]:
		_check(rt_bs.get(k) == bs_msg[k], "bs.%s round-trip" % k)
	for f: String in WireDecode.BS_FIELDS + ["sx"]:
		_check(rt_bs.get(f) == PackedInt64Array(bs_msg[f]), "bs.%s packed64 round-trip" % f)
	_check(rt_bs.get("qu") == bs_msg["qu"], "bs.qu round-trip")

	# bfar round-trip via WireEncode
	var bfar_msg := {
		"t": "bfar", "k": 77, "cx": -4, "cy": 9,
		"l": [1, 2, 3, 4, 5, 6, 7, 8, 9, 10],
		"c": [11, 12, 13, 14],
		"h": [21, 22, 23, 24],
	}
	var rt_bfar: Dictionary = WireEncode.round_trip(bfar_msg, 5)
	_check(rt_bfar.get("t") == "bfar" and rt_bfar.get("cx") == -4 and rt_bfar.get("cy") == 9, "bfar header round-trip")
	_check(rt_bfar.get("l") == PackedInt32Array(bfar_msg["l"]) and rt_bfar.get("c") == PackedInt32Array(bfar_msg["c"]) and rt_bfar.get("h") == PackedInt32Array(bfar_msg["h"]), "bfar lists round-trip")


## A record's length too large for 64-bit sums is refused like any other length that doesn't fit its block.
func _test_record_lengths(nat: RefCounted) -> void:
	var huge := 9223372036854775807
	# lg: [gid, flags, n, key x n]; gr: [gid, tick, lanes, seq, key, n, (4 numbers) x n].
	var cases := [["lg", 6, [], [17, 0, huge, 0, huge, 0, 1, 0]],
		["gr", 8, [[], [], [], [], [], []], [1, 0, 1, 0, 9, 4611686018427387904]]]
	for c: Array in cases:
		var body := PackedByteArray()
		for v in [c[1], 1, 1, 6, 0, 0, 0, 0, 0]:
			_u32(body, v)
		for f in 8:
			body.append(4)
			_u32(body, 0)
		body.append(4)
		_u32(body, 0)
		_u32(body, 0)
		var empties: Array = c[2] if not (c[2] as Array).is_empty() else [[]]
		for blk in empties:
			body.append(4)
			_u32(body, 0)
		body.append(8)
		_u32(body, (c[3] as Array).size())
		for v: int in c[3]:
			_u32(body, v & 0xFFFFFFFF)
			_u32(body, (v >> 32) & 0xFFFFFFFF)
		var part := PackedByteArray([WireDecode.WIRE_MAGIC, c[1]])
		part.append_array(_frame(WireDecode.KIND_BS, 0, body))
		var r: Array = nat.read(part, WireDecode.WIRE_VERSION)
		_check((r[0] as Array).is_empty() and int(r[3]) == 1, "bs %s record with an oversized length refused" % c[0])


func _test_golden_vectors(nat: RefCounted) -> void:
	# A v6 bs part with lane groups: decoded at v6, refused at v5.
	var part := PackedByteArray([WireDecode.WIRE_MAGIC, 6])
	var body := PackedByteArray()
	for v in [7, 1, 1, 6, 0, 0, 0, 0, 0]:
		_u32(body, v)
	for f in 8:
		body.append(4)
		_u32(body, 0)
	body.append(4)
	_u32(body, 0)
	_u32(body, 0)
	body.append(4)
	_u32(body, 0)
	body.append(4)
	_u32(body, 6)
	for v in [17, 0, 3, 17, 25, 33]:
		_u32(body, v)
	part.append_array(_frame(WireDecode.KIND_BS, 0, body))
	var want := PackedInt64Array([17, 0, 3, 17, 25, 33])
	var na: Array = nat.read(part, WireDecode.WIRE_VERSION)
	var got_nat: Variant = (na[0][0] as Dictionary).get("lg") if not (na[0] as Array).is_empty() else null
	_check(got_nat == want and int(na[3]) == 0, "golden v6 bs lg decoded")
	# Reuse the warmed packet. Losing even one empty Dictionary per read
	# accumulates hundreds of KiB here. Allow small unrelated allocations.
	var before := Performance.get_monitor(Performance.MEMORY_STATIC)
	for i in 4096:
		nat.read(part, WireDecode.WIRE_VERSION)
	var growth := Performance.get_monitor(Performance.MEMORY_STATIC) - before
	if before > 0:
		_check(growth < 65536, "native packet decode retained %.0f bytes" % growth)
	part[1] = 5
	var refused5: Array = nat.read(part, WireDecode.WIRE_VERSION)
	_check((refused5[0] as Array).is_empty() and int(refused5[3]) == 1, "golden v5 bs with block past sx refused")

	# A v7 bs part with ss / sv / sb after an empty lg: decoded at v7, refused at v6.
	var part7 := PackedByteArray([WireDecode.WIRE_MAGIC, 7])
	var body7 := PackedByteArray()
	for v in [7, 1, 1, 6, 0, 0, 0, 0, 0]:
		_u32(body7, v)
	for f in 8:
		body7.append(4)
		_u32(body7, 0)
	body7.append(4)
	_u32(body7, 0)
	_u32(body7, 0)
	var want7 := {"ss": [7433, 1, 929, 120, 3, 1, 139810, 1398, 6, 2, 0],
		"sv": [7433, 2, 128, 1, 1, 120, 503, 120, 0, 1398, 6, 139810], "sb": [7433, 2, 7438, 1]}
	for blk in [[], [], want7["ss"], want7["sv"], want7["sb"]]:
		body7.append(4)
		_u32(body7, (blk as Array).size())
		for v in blk:
			_u32(body7, int(v))
	part7.append_array(_frame(WireDecode.KIND_BS, 0, body7))
	var n7: Array = nat.read(part7, WireDecode.WIRE_VERSION)
	for field: String in ["ss", "sv", "sb"]:
		var w := PackedInt64Array(want7[field])
		var got_n: Variant = (n7[0][0] as Dictionary).get(field) if not (n7[0] as Array).is_empty() else null
		_check(got_n == w, "golden v7 bs.%s" % field)
	part7[1] = 6
	_check((nat.read(part7, WireDecode.WIRE_VERSION)[0] as Array).is_empty(), "golden v6 bs with blocks past lg refused")

	# A v8 bs part with gs: decoded at v8, refused at v7.
	var part8 := PackedByteArray([WireDecode.WIRE_MAGIC, 8])
	var body8 := PackedByteArray()
	for v in [8, 1, 1, 6, 0, 0, 0, 0, 0]:
		_u32(body8, v)
	for f in 8:
		body8.append(4)
		_u32(body8, 0)
	body8.append(4)
	_u32(body8, 0)
	_u32(body8, 0)
	var want8 := [7433, 120, -5, 501, 64, 1234567, 7441, 126, 12, 502, 0, 99]
	for blk in [[], [], [], [], [], want8]:
		body8.append(4)
		_u32(body8, (blk as Array).size())
		for v in blk:
			_u32(body8, int(v) & 0xFFFFFFFF)
	part8.append_array(_frame(WireDecode.KIND_BS, 0, body8))
	var n8: Array = nat.read(part8, WireDecode.WIRE_VERSION)
	var gn8: Variant = (n8[0][0] as Dictionary).get("gs") if not (n8[0] as Array).is_empty() else null
	_check(gn8 == PackedInt64Array(want8), "golden v8 bs.gs")
	part8[1] = 7
	_check((nat.read(part8, WireDecode.WIRE_VERSION)[0] as Array).is_empty(), "golden v7 bs with block past sb refused")

	# A v10 bs part with pf after empty gr/sp blocks: decoded at v10, refused at v9.
	var part10 := PackedByteArray([WireDecode.WIRE_MAGIC, 10])
	var body10 := PackedByteArray()
	for v in [10, 1, 1, 6, 0, 0, 0, 0, 0]:
		_u32(body10, v)
	for f in 8:
		body10.append(4)
		_u32(body10, 0)
	body10.append(4)
	_u32(body10, 0)
	_u32(body10, 0)
	var pf_bin := [929, 1, 10, 4, 128, 1234567, 929, 2, 10, 0, -1, 0]
	for blk in [[], [], [], [], [], [], [], [], pf_bin]:
		body10.append(4)
		_u32(body10, (blk as Array).size())
		for v in blk:
			_u32(body10, int(v) & 0xFFFFFFFF)
	part10.append_array(_frame(WireDecode.KIND_BS, 0, body10))
	var n10: Array = nat.read(part10, WireDecode.WIRE_VERSION)
	var want10 := PackedInt64Array([7433, 10, 4, 128, 1234567, 7434, 10, 0, -1, 0])
	var gn10: Variant = (n10[0][0] as Dictionary).get("pf") if not (n10[0] as Array).is_empty() else null
	_check(gn10 == want10, "golden v10 bs.pf")
	part10[1] = 9
	_check((nat.read(part10, WireDecode.WIRE_VERSION)[0] as Array).is_empty(), "golden v9 bs with pf block refused")


## `pb` (wire version 11): the bytes tools/mod_tests/test_binary.py has too, against its JSON form; the hello; the count.
const PB_BYTES := ("f30b18005600000040e2010006010102020000000200000002000000ffffffff2c01047111010007"
	+ "0001110000000000020000000800411f0000000002711101000000ffffffff80000240b743ba0000"
	+ "5b37303030312c2272617265225d18001400000041e2010006010101000000000000000000000000")


func _test_playback(nat: RefCounted) -> void:
	var data := PB_BYTES.hex_decode()
	var r: Array = nat.read(data, WireDecode.WIRE_VERSION)
	var got: Array = r[0]
	_check(int(r[3]) == 0 and got.size() == 2, "pb: two frames read")
	if got.size() != 2:
		return
	var text := '{"t":"pb","k":123456,"e":6,"on":1,"part":1,"parts":2,"n":[4294967295,300,4,70001,7,1],'
	text += '"l":[8001,2,70001,0,4294967295,128,800000000002,0],"d":[17,34359738370],"qu":[70001,"rare"]}'
	var want: Dictionary = (nat.parse_json_packet(text) as Dictionary)["data"]
	var plain := WireDecode.plain(got[0])
	_check(plain.size() == want.size(), "pb: the fields its JSON has")
	for key: String in want:
		var a: Variant = plain.get(key)
		if key in ["n", "l", "d"]:
			var ints: Array = []
			for v: Variant in want[key]:
				ints.append(int(v))
			_check(a == ints, "pb: %s as in JSON: %s" % [key, a])
		elif key == "qu":
			_check(int(a[0]) == 70001 and str(a[1]) == "rare" and (a as Array).size() == 2, "pb: qu: %s" % [a])
		else:
			_check(str(a) == str(want[key]) or int(a) == int(want[key]), "pb: %s as in JSON: %s" % [key, a])
	var quiet: Dictionary = got[1]
	_check(int(quiet["k"]) == 123457 and int(quiet["on"]) == 1 and quiet["l"].is_empty() and quiet["n"].is_empty()
		and quiet["d"].is_empty() and not quiet.has("qu"), "pb: a quiet tick is a message with nothing in it")
	var refused: Array = nat.read(data, 10)
	_check(int(refused[3]) == 1, "pb: version 11 refused by a reader of 10")
	var flagged := data.duplicate()
	flagged[3] = 1
	_check(int((nat.read(flagged, WireDecode.WIRE_VERSION) as Array)[3]) == 1, "pb: a frame with flags is refused, as protocol.py does")
	for cut in range(1, 86):
		var short := data.slice(0, 8 + 86 - cut)
		short.encode_u32(4, 86 - cut)
		var rs: Array = nat.read(short, WireDecode.WIRE_VERSION)
		_check(int(rs[3]) == (0 if cut == 14 else 1), "pb: cut by %d bytes" % cut)

	# A library that doesn't know pb: the hello must not say it.
	_check(BeltPlayback.reads_pb(nat), "pb: this library reads the sample")
	_check(not BeltPlayback.reads_pb(OldReader.new()), "pb: a library without pb is found out")
	_check(not BeltPlayback.reads_pb(null), "pb: so is a missing one")

	# The hello says pb only with --belt-playback=live.
	var br: Node = BridgeScript.new()
	for on: bool in [false, true]:
		Switches.set_test_args(PackedStringArray(["--belt-playback=live"]) if on else PackedStringArray([]))
		br.set("capture", [])
		br.call("_send_hello")
		var hello: Dictionary = JSON.parse_string(str((br.get("capture") as Array)[-1]))
		_check(hello.has("pb") == on, "pb in the hello: %s with the switch %s" % [hello.get("pb"), on])
	Switches.set_test_args(PackedStringArray([]))

	# The count: ticks 0..99, 40 lost, 50 with a part missing, 60 and 61 the other way round, then stopped.
	var stats: Dictionary = br.get("stats")
	var ticks := range(0, 60) + [61, 60] + range(62, 100)
	for k: int in ticks:
		if k != 40:
			br.call("_handle", {"t": "pb", "k": 1000 + k, "e": 6, "on": 1, "part": 1, "parts": 2 if k == 50 else 1,
				"n": [], "l": [9 + 8 * (k % 6), 1, 5, 0, 100 + 8 * (k % 6), 0], "d": []}, true, false)
	_check(int(stats.get("pb_missing", 0)) == 2 and int(stats.get("pb_ticks", 0)) == 70 and int(stats.get("pb_late", 0)) == 0,
		"pb: missing ticks counted: %s" % [stats])
	_check(int(stats.get("pb_msgs", 0)) == 99 and int(stats.get("pb_lanes", 0)) == 198, "pb: messages and lanes counted")
	for i in 3:
		br.call("_handle", {"t": "pb", "k": 1100 + i, "e": 6, "on": 0, "part": 1, "parts": 1, "n": [], "l": [], "d": []}, true, false)
	_check(int(stats.get("pb_stops", 0)) == 1 and int(stats.get("pb_ticks", 0)) == 100 and int(stats.get("pb_missing", 0)) == 2,
		"pb: a stop judged once: %s" % [stats])
	_check(int(stats.get("pb_forgot", 0)) == 0, "pb: lanes on their own phase: nothing forgotten")
	br.free()

	# A message from before the stop comes after it: not a new start. One from after it is, and a stop's late copy isn't one.
	var late := {}
	var pb: RefCounted = BeltPlayback.new()
	_pb(pb, late, 100, [9])
	_pb(pb, late, 102, [], [], 0)
	_pb(pb, late, 101, [17])
	_check(int(late.get("pb_late", 0)) == 1 and int(late.get("pb_lanes", 0)) == 1, "pb: older than the stop: left out: %s" % [late])
	_pb(pb, late, 105, [9])
	_pb(pb, late, 104, [], [], 0)
	_pb(pb, late, 111, [9])
	_check(int(late.get("pb_stops", 0)) == 1 and int(late.get("pb_late", 0)) == 2 and int(late.get("pb_forgot", 0)) == 0,
		"pb: a stop's copy after the new start: %s" % [late])

	# A lane on another phase: forgotten once, then known anew. Not after it left, or wasn't listed for 10 readings.
	var phase := {}
	pb = BeltPlayback.new()
	_pb(pb, phase, 200, [9, 17, 25])
	_pb(pb, phase, 206, [9])
	_check(int(phase.get("pb_forgot", 0)) == 0, "pb: the same phase")
	_pb(pb, phase, 207, [9])
	_pb(pb, phase, 208, [17])
	_pb(pb, phase, 213, [9])
	_check(int(phase.get("pb_forgot", 0)) == 1, "pb: another phase: everything forgotten, once: %s" % [phase])
	_pb(pb, phase, 219, [], [9])
	_pb(pb, phase, 221, [9])
	_pb(pb, phase, 285, [9, 17])
	_check(int(phase.get("pb_forgot", 0)) == 1, "pb: a lane that left has no phase: %s" % [phase])


## A reader as in a library from before wire version 11.
class OldReader extends RefCounted:
	func read(_packet: PackedByteArray, _version: int) -> Array:
		return [[], PackedInt32Array(), -1, 1]


func _pb(pb: RefCounted, stats: Dictionary, k: int, lanes: Array, gone: Array = [], on: int = 1) -> void:
	var l: Array = []
	for lane: int in lanes:
		l.append_array([lane, 0])
	pb.call("take", {"t": "pb", "k": k, "e": 6, "on": on, "part": 1, "parts": 1, "n": [], "l": l, "d": gone}, stats)


## `mst` (wire version 12): the bytes tools/mod_tests/test_binary.py has too; and the hello, that says it only when this
## library reads it.
const MST_BYTES := ("f30c19011e00000040e201000900000003000000ffffffff002076000000"
	+ "061007000000ff00")


func _test_machine_state(nat: RefCounted) -> void:
	var data := MST_BYTES.hex_decode()
	var r: Array = nat.read(data, WireDecode.WIRE_VERSION)
	_check(int(r[3]) == 0 and (r[0] as Array).size() == 1, "mst: one frame read")
	if (r[0] as Array).size() != 1:
		return
	var msg: Dictionary = r[0][0]
	_check(str(msg["t"]) == "mst" and int(msg["k"]) == 123456 and int(msg["r"]) == 9
		and msg["l"] == PackedInt64Array([4294967295, 32 * 256, 118, 6 + 16 * 256, 7, 255]), "mst: %s" % [msg])
	_check(int((nat.read(data, 11) as Array)[3]) == 1, "mst: version 12 refused by a reader of 11")
	var unflagged := data.duplicate()
	unflagged[3] = 0
	_check(int((nat.read(unflagged, WireDecode.WIRE_VERSION) as Array)[3]) == 1, "mst: a frame not marked reliable is refused")
	for cut in range(1, 31):
		var short := data.slice(0, 8 + 30 - cut)
		short.encode_u32(4, 30 - cut)
		_check(int((nat.read(short, WireDecode.WIRE_VERSION) as Array)[3]) == 1, "mst: cut by %d bytes" % cut)

	_check(MachineState.reads(nat), "mst: this library reads the sample")
	_check(not MachineState.reads(OldReader.new()) and not MachineState.reads(null), "mst: an older library is found out, and a missing one")
	var br: Node = BridgeScript.new()
	for old: bool in [false, true]:
		Switches.set_test_args(PackedStringArray(["--machine-state=old"]) if old else PackedStringArray([]))
		br.set("capture", [])
		br.call("_send_hello")
		var hello: Dictionary = JSON.parse_string(str((br.get("capture") as Array)[-1]))
		_check(hello.has("mst") != old, "mst in the hello: %s with --machine-state=%s" % [hello.get("mst"), "old" if old else "on"])
	Switches.set_test_args(PackedStringArray([]))
	br.free()


func _test_tiles_from_runs(nat: RefCounted) -> void:
	var out: PackedInt32Array = nat.tiles_from_runs([5, 3, 7, 2000], 32)
	_check(out.size() == 1024 and out[0] == 5 and out[2] == 5 and out[3] == 7 and out[1023] == 7,
		"tiles_from_runs clamps RLE to chunk_size^2")
	var short_out: PackedInt32Array = nat.tiles_from_runs(PackedInt32Array([9, 4]), 32)
	_check(short_out.size() == 1024 and short_out[0] == 9 and short_out[3] == 9 and short_out[4] == 0 and short_out[1023] == 0,
		"tiles_from_runs zero-pads trailing cells from PackedInt32Array")
	var empty_arr: PackedInt32Array = nat.tiles_from_runs([], 32)
	_check(empty_arr.size() == 1024 and empty_arr[0] == 0 and empty_arr[1023] == 0,
		"tiles_from_runs empty Array returns 1024 zeros")
	var p64 := PackedInt64Array([12, 2, 13, 3])
	var out64: PackedInt32Array = nat.tiles_from_runs(p64, 4)
	_check(out64.size() == 16 and out64[0] == 12 and out64[2] == 13 and out64[5] == 0,
		"tiles_from_runs supports PackedInt64Array")
	_check(nat.tiles_from_runs([5, "bad"], 32).is_empty(), "tiles_from_runs rejects non-numeric array element")
	_check(nat.tiles_from_runs([5, NAN], 32).is_empty(), "tiles_from_runs rejects NaN element")
	_check(nat.tiles_from_runs("not-an-array", 32).is_empty(), "tiles_from_runs rejects non-list")
	_check(nat.tiles_from_runs([1, 2], 0).is_empty(), "tiles_from_runs rejects chunk_size <= 0")


func _test_chart_rgb(nat: RefCounted) -> void:
	var pal := [[10, 20, 30], "bad-ignored", [200, 210, 220]]
	var px := [0, 2, 1, 99]
	var rgb: PackedByteArray = nat.chart_rgb(2, pal, px)
	_check(rgb == PackedByteArray([10, 20, 30, 200, 210, 220, 0, 0, 0, 0, 0, 0]),
		"chart_rgb maps valid indices and fills unknown/missing with black")
	_check(nat.chart_rgb(0, pal, px).is_empty(), "chart_rgb rejects n <= 0")
	_check(nat.chart_rgb(2000, pal, []).is_empty(), "chart_rgb rejects n > 1024")
	_check(nat.chart_rgb(2, pal, [0, 1, 2]).is_empty(), "chart_rgb rejects mismatched px.size()")
	_check(nat.chart_rgb(2, pal, [0, "x", 0, 0]).is_empty(), "chart_rgb rejects non-numeric pixel")
	_check(nat.chart_rgb(2, [[10, "x", 30]], [0, 0, 0, 0]).is_empty(), "chart_rgb rejects non-numeric palette channel")
	var msg := {"t": "chart", "n": 2, "pal": pal, "px": px}
	MessageDecode.prepare(msg, "chart")
	_check(msg.get("_img") is Image and not msg.has("px") and (msg["_img"] as Image).get_pixel(1, 0).r8 == 200,
		"MessageDecode.prepare(chart) uses WireDecodeNative.chart_rgb")


func _test_packet_text(nat: RefCounted) -> void:
	var named := '{"t":"msg","text":"Station ü 東 🚂"}'.to_utf8_buffer()
	_check(MessageDecode.packet_text(named) == named.get_string_from_utf8(), "packet_text preserves UTF-8")
	_check(nat.packet_text(named) == MessageDecode.packet_text(named), "MessageDecode.packet_text matches WireDecodeNative")
	var broken := PackedByteArray([0x7B, 0xC3, 0x22, 0xE2, 0x82, 0xFF, 0x7D, 0xF0, 0x9F, 0x9A])
	_check(MessageDecode.packet_text(broken) == "{?\"???}???", "packet_text replaces invalid UTF-8 bytes with ?")


func _test_json_parser(nat: RefCounted) -> void:
	# 1. Valid JSON parity with Godot's JSON.parse across types, escapes, UTF-8, surrogate pairs.
	var samples := [
		'{"t":"welcome","r":1,"k":420,"flag":true,"none":null,"neg":-12345,"f":3.14159,"exp":1.5e-4,"big":-2E+3}',
		'{"t":"msg","text":"Station ü 東 🚂","esc":"\\"\\\\\\/\\b\\f\\n\\r\\t"}',
		'{"u":"\\u00e9\\u4e2d","pair":"\\uD83D\\uDE82","arr":[1,2,3,true,false,null,{}]}',
		'[]',
		'{}',
		'{"nested":{"a":[{"b":-0},{"c":1234567890123456789}]}}',
	]
	var gd_json := JSON.new()
	for s: String in samples:
		var r: Dictionary = nat.parse_json_packet(s)
		var g_err := gd_json.parse(s)
		_check(bool(r.get("ok", false)) == (g_err == OK) and not bool(r.get("had_non_finite", true)),
			"parse_json_packet ok & finite matches JSON.parse for %s" % s.substr(0, 40))
		if g_err == OK:
			_check(_diff(r.get("data"), gd_json.data, "json") == "",
				"parse_json_packet data matches JSON.parse (%s)" % _diff(r.get("data"), gd_json.data, "json"))

	# Surrogate pair check specifically: \uD83D\uDE82 -> U+1F682 (🚂)
	var sur: Dictionary = nat.parse_json_packet('{"train":"\\uD83D\\uDE82"}')
	_check(bool(sur.get("ok", false)) and sur["data"]["train"] == "🚂",
		"parse_json_packet decodes UTF-16 surrogate pair to 🚂")
	# Unpaired surrogate does not crash or fail UTF-8
	var lone: Dictionary = nat.parse_json_packet('{"lone":"\\uD800x\\uDC00"}')
	_check(bool(lone.get("ok", false)) and lone["data"]["lone"] is String,
		"parse_json_packet handles unpaired surrogates safely")

	# 2. Non-finite Lua numbers (inf, -inf, nan, -nan)
	var nf_text := '{"t":"zz","l":[1,inf,-inf,nan,-nan],"o":{"a":inf,"b":-nan},"s":"inferno, nan"}'
	var nf: Dictionary = nat.parse_json_packet(nf_text)
	_check(bool(nf.get("ok", false)) and bool(nf.get("had_non_finite", false)),
		"parse_json_packet parses inf/-inf/nan/-nan and sets had_non_finite")
	var nfd: Dictionary = nf["data"]
	_check(nfd["l"] == [1.0, 1e18, -1e18, 0.0, 0.0] and nfd["o"]["a"] == 1e18 and nfd["o"]["b"] == 0.0
		and nfd["s"] == "inferno, nan",
		"parse_json_packet maps inf/-inf/nan/-nan to 1e18/-1e18/0.0 without touching strings")

	# 3. Malformed inputs rejected cleanly (including deep nesting without stack overflow)
	var bad_inputs := [
		"",
		"   \t\n ",
		"{nope",
		"[1,]",
		'{"a":1,}',
		'{"a":01}',
		'{"a":1.}',
		'{"a":1e}',
		'{"a":+1}',
		'{"a":infx}',
		'{"a":nancy}',
		"inf",
		"-inf",
		"nan",
		'{"a":1} trailing',
		'{"a":"unterminated',
		"{\"ctrl\":\"\n\"}",
		"[".repeat(600),
		"{\"a\":".repeat(600),
	]
	for bad_s: String in bad_inputs:
		var br: Dictionary = nat.parse_json_packet(bad_s)
		_check(not bool(br.get("ok", true)), "parse_json_packet rejects malformed input: %s" % bad_s.substr(0, 24))

	# 4. parse_json_bytes & invalid UTF-8 sanitization
	var utf8_ok := '{"t":"msg","s":"ü 東 🚂","x":-inf}'.to_utf8_buffer()
	var br_ok: Dictionary = nat.parse_json_bytes(utf8_ok)
	_check(bool(br_ok.get("ok", false)) and bool(br_ok.get("had_non_finite", false))
		and br_ok["data"]["s"] == "ü 東 🚂" and br_ok["data"]["x"] == -1e18,
		"parse_json_bytes decodes UTF-8 and non-finite numbers")
	var broken_json := PackedByteArray([0x7B, 0x22, 0x73, 0x22, 0x3A, 0x22, 0xC3, 0x22, 0x7D]) # {"s":"\xC3"}
	var br_broken: Dictionary = nat.parse_json_bytes(broken_json)
	_check(bool(br_broken.get("ok", false)) and br_broken["data"]["s"] == "?",
		"parse_json_bytes replaces invalid UTF-8 byte with ? quietly")

	# 5. parse_json_datagram (NDJSON + dg extraction + bad non-finite count)
	var dg_pkt := ('{"t":"sky","k":10}\n\n{"t":"al","k":11,"x":nan}\n{"t":"dg","n":77}\n{bad\n').to_utf8_buffer()
	var dgr: Array = nat.parse_json_datagram(dg_pkt)
	_check((dgr[0] as Array).size() == 2 and int(dgr[2]) == 1 and int(dgr[3]) == 77
		and (dgr[4] as Array).size() == 1 and dgr[0][1]["x"] == 0.0,
		"parse_json_datagram extracts dg, skips bad lines, counts non-finite")


func _test_ents_extras(nat: RefCounted) -> void:
	# Empty xi and no xt -> ok (1), xe == []
	var m1 := {"t": "ents", "xi": PackedInt32Array(), "xt": "ignored"}
	m1.erase("xt")
	_check(WireDecode.ents_extras(m1) and not m1.has("xt") and m1.get("xe") == [],
		"ents_extras: empty xi without xt succeeds with xe=[]")

	# Non-empty xi without xt -> fail (0)
	var m2 := {"t": "ents", "xi": PackedInt32Array([0, 1])}
	_check(not WireDecode.ents_extras(m2) and not m2.has("xt"),
		"ents_extras: non-empty xi without xt fails")

	# Matching xt array -> ok (1)
	var m3 := {"t": "ents", "xi": PackedInt32Array([0, 2]), "xt": '[{"a":1},{"b":"x\\u00e9"}]'}
	_check(nat.ents_extras_status(m3) == 1 and not m3.has("xt") and m3["xe"].size() == 2
		and m3["xe"][0]["a"] == 1.0 and m3["xe"][1]["b"] == "xé",
		"ents_extras_status: valid xt parsed into xe and xt erased")

	# Non-finite in xt -> status 2
	var m4 := {"t": "ents", "xi": PackedInt32Array([0]), "xt": '[{"v":inf}]'}
	_check(nat.ents_extras_status(m4) == 2 and m4["xe"][0]["v"] == 1e18,
		"ents_extras_status: non-finite xt returns 2 and repairs value")

	# Mismatched count or non-array -> fail (0)
	var m5 := {"t": "ents", "xi": PackedInt32Array([0, 1]), "xt": '[{"a":1}]'}
	var m6 := {"t": "ents", "xi": PackedInt32Array([0]), "xt": '{"a":1}'}
	var m7 := {"t": "ents", "xi": PackedInt32Array([0]), "xt": '{bad'}
	_check(not WireDecode.ents_extras(m5) and not WireDecode.ents_extras(m6) and not WireDecode.ents_extras(m7),
		"ents_extras: rejects length mismatch, non-array, and invalid JSON")


func _bench_json_parser(nat: RefCounted) -> void:
	var lines: Array = []
	var nf_lines: Array = []
	for i in 2000:
		if i % 20 == 0:
			lines.append('{"t":"sky","k":%d,"x":inf,"y":-nan,"name":"Station \\u00fc %d"}' % [i, i])
		else:
			lines.append('{"t":"upd","r":%d,"k":%d,"e":[%d,12,%d,%d,4],"s":"iron-plate"}' % [i + 1, i, 1000 + i, i * 16, -i * 8])
		nf_lines.append('{"t":"sky","k":%d,"x":inf,"y":-inf,"z":nan}' % i)
	var gd_json := JSON.new()
	var nf_re := RegEx.create_from_string(BridgeScript.NOT_FINITE)
	var blob := ("\n".join(lines)).to_utf8_buffer()

	var t0 := Time.get_ticks_usec()
	for _r in 5:
		var text := MessageDecode.packet_text(blob)
		var split_lines := text.split("\n", false)
		for s: String in split_lines:
			if gd_json.parse(s) != OK:
				var fixed := nf_re.sub(s, "$1$2NOT_FINITE_$3", true)
				fixed = fixed.replace("-NOT_FINITE_inf", "-1e18").replace("NOT_FINITE_inf", "1e18")
				fixed = fixed.replace("-NOT_FINITE_nan", "0").replace("NOT_FINITE_-nan", "0").replace("NOT_FINITE_nan", "0")
				gd_json.parse(fixed)
	var t_gd_dg := (Time.get_ticks_usec() - t0) / 5

	var t1 := Time.get_ticks_usec()
	for _r in 5:
		nat.parse_json_datagram(blob)
	var t_nat_dg := (Time.get_ticks_usec() - t1) / 5

	var t2 := Time.get_ticks_usec()
	for s: String in nf_lines:
		if gd_json.parse(s) != OK:
			var fixed := nf_re.sub(s, "$1$2NOT_FINITE_$3", true)
			fixed = fixed.replace("-NOT_FINITE_inf", "-1e18").replace("NOT_FINITE_inf", "1e18")
			fixed = fixed.replace("-NOT_FINITE_nan", "0").replace("NOT_FINITE_-nan", "0").replace("NOT_FINITE_nan", "0")
			gd_json.parse(fixed)
	var t_gd_nf := Time.get_ticks_usec() - t2

	var t3 := Time.get_ticks_usec()
	for s: String in nf_lines:
		nat.parse_json_packet(s)
	var t_nat_nf := Time.get_ticks_usec() - t3

	print("json datagram 2000 msgs: gd+RegEx %.2f ms | native datagram %.2f ms (%.2fx)" % [
		t_gd_dg / 1000.0, t_nat_dg / 1000.0, float(t_gd_dg) / maxf(1.0, float(t_nat_dg))])
	print("json non-finite 2000 msgs: gd+RegEx %.2f ms | native parse_json_packet %.2f ms (%.2fx)" % [
		t_gd_nf / 1000.0, t_nat_nf / 1000.0, float(t_gd_nf) / maxf(1.0, float(t_nat_nf))])


func _u32(out: PackedByteArray, v: int) -> void:
	out.append(v & 255)
	out.append((v >> 8) & 255)
	out.append((v >> 16) & 255)
	out.append((v >> 24) & 255)


func _block(out: PackedByteArray, count: int, signed_range := 100000) -> void:
	var wide := rng.randf() < 0.3
	out.append(8 if wide else 4)
	_u32(out, count)
	for i in count:
		var v := rng.randi_range(-signed_range, signed_range)
		if rng.randf() < 0.05:
			v = rng.randi_range(-2000000000, 2000000000)
		_u32(out, v)
		if wide:
			_u32(out, -1 if v < 0 else 0)


func _fixed(out: PackedByteArray, a: int, b: int) -> void:
	_u32(out, a)
	_u32(out, b)


func _frame(kind: int, flags: int, body: PackedByteArray) -> PackedByteArray:
	var out := PackedByteArray([kind, flags])
	_u32(out, body.size())
	out.append_array(body)
	return out


func _head(rel: bool) -> PackedByteArray:
	var b := PackedByteArray()
	_u32(b, rng.randi())
	if rel:
		_u32(b, rng.randi())
	return b


func _one_frame(version: int) -> PackedByteArray:
	var kind: int = [0, 1, 16, 17, 18, 19, 20, 21, 22, 23][rng.randi() % 10]
	var rel := rng.randf() < 0.4
	var flags := 1 if rel else 0
	var b := PackedByteArray()
	match kind:
		0:
			var s := '{"t":"x","a":%d}' % rng.randi()
			if rng.randf() < 0.3:
				s += " h\u00e9llo \u4e2d"
			b.append_array(s.to_utf8_buffer())
			flags = 0
		1:
			for i in 3:
				_u32(b, rng.randi())
			flags = 0
		16:
			b = _head(rel)
			_fixed(b, rng.randi_range(0, 3), rng.randi_range(1, 4))
			_u32(b, rng.randi_range(0, 2))
			_block(b, 5 * rng.randi_range(0, 30))
		17:
			b = _head(rel)
			for i in 4:
				_u32(b, rng.randi_range(0, 100))
			_u32(b, rng.randi_range(-1000, 1000))
			_u32(b, rng.randi_range(-1000, 1000))
			_u32(b, rng.randi_range(0, 10))
			_u32(b, rng.randi_range(0, 1))
			# lm(14 a record), sl (variable), ew 5, sh 3, pc 6, pu 4, dl 2, of 2
			_bs_block(b, 14)
			_sl_block(b)
			_bs_block(b, 5)
			_bs_block(b, 3)
			_bs_block(b, 6)
			_bs_block(b, 4)
			_bs_block(b, 2)
			_bs_block(b, 2)
			var ids := rng.randi_range(0, 5)
			_block(b, ids)
			var names := PackedStringArray()
			for i in ids:
				names.append(["iron-plate", "copper-cable", "gr\u00fcn", "x"][rng.randi() % 4])
			var text := ",".join(names).to_utf8_buffer()
			_u32(b, text.size())
			b.append_array(text)
			if version >= 6 and rng.randf() < 0.4:
				# (Wire version 6: lane groups, after sx's block, maybe empty.)
				_block(b, 7 * rng.randi_range(0, 3))
				_lg_block(b)
				if version >= 7 and rng.randf() < 0.5:
					# (Wire version 7: the sources' schedule's blocks after lg's, now and then a record cut short.)
					_block(b, 11 * rng.randi_range(0, 2) + (1 if rng.randf() < 0.05 else 0))
					_block(b, 12 * rng.randi_range(0, 2))
					_block(b, 2 * rng.randi_range(0, 3))
					if version >= 8 and rng.randf() < 0.5:
						# (Wire version 8: the groups' summaries after sb's, now and then a record cut short.)
						_block(b, 6 * rng.randi_range(0, 3) + (1 if rng.randf() < 0.05 else 0))
						if version >= 9 and rng.randf() < 0.5:
							_block(b, 0) # gr empty
							_block(b, 2 * rng.randi_range(0, 2)) # sp
							if version >= 10 and rng.randf() < 0.5:
								_block(b, 6 * rng.randi_range(0, 2)) # pf
			elif version >= 5 and rng.randf() < 0.5:
				_block(b, 7 * rng.randi_range(1, 5))
		18:
			b = PackedByteArray()
			_u32(b, rng.randi())
			_u32(b, rng.randi_range(-50, 50))
			_u32(b, rng.randi_range(-50, 50))
			var c := rng.randi_range(0, 12)
			_block(b, 5 * c)
			_block(b, 2 * c)
			if rng.randf() < 0.5:
				_block(b, 2 * c)
			else:
				_block(b, 0)
		19:
			b = _head(rel)
			for i in 6:
				_u32(b, rng.randi_range(0, 50))
			_block(b, 2 * rng.randi_range(0, 40), 1100)
		20:
			b = _head(rel)
			for i in 4:
				_u32(b, rng.randi_range(0, 9))
			var cnt := rng.randi_range(0, 20)
			_block(b, 5 * cnt)
			var nx := mini(cnt, rng.randi_range(0, 3))
			var blk := PackedByteArray()
			blk.append(4)
			_u32(blk, nx)
			for i in nx:
				_u32(blk, i)
			b.append_array(blk)
			if nx > 0:
				var arr: Array = []
				for i in nx:
					arr.append({"a": i})
				var t := JSON.stringify(arr).to_utf8_buffer()
				_u32(b, t.size())
				b.append_array(t)
			else:
				_u32(b, 0)
		21:
			b = _head(rel)
			_block(b, 2 * rng.randi_range(0, 6))
			_block(b, 2 * rng.randi_range(0, 3))
			_block(b, 2 * rng.randi_range(0, 3))
		22:
			b = _head(rel)
			_fixed(b, rng.randi_range(0, 3), rng.randi_range(1, 4))
			_u32(b, rng.randi_range(0, 2))
			_block(b, 4 * rng.randi_range(0, 10))
		23:
			b = _head(rel)
			for i in 5:
				_u32(b, rng.randi_range(0, 9))
			_block(b, 11 * rng.randi_range(0, 8))
			_block(b, rng.randi_range(0, 4))
	return _frame(kind, flags, b)


## A block of count records of `wide` numbers (the first two a unit and a line index).
func _bs_block(out: PackedByteArray, wide: int) -> void:
	var records := rng.randi_range(0, 6)
	var is64 := rng.randf() < 0.3
	out.append(8 if is64 else 4)
	_u32(out, records * wide)
	for r in records:
		for j in wide:
			var v := rng.randi_range(0, 5000)
			if j == 1 or (wide == 14 and j == 13):
				v = rng.randi_range(-3, 4)
			_u32(out, v)
			if is64:
				_u32(out, 0 if v >= 0 else -1)


## An lg block: records [gid, flags, n >= 1, key x n] (now and then one cut short or with n 0: both refuse it).
func _lg_block(out: PackedByteArray) -> void:
	var nums: Array = []
	for r in rng.randi_range(0, 4):
		var n := rng.randi_range(1, 6)
		var gid := rng.randi_range(9, 900000)
		nums.append_array([gid, rng.randi_range(0, 7), n, gid])
		for k in n - 1:
			nums.append(rng.randi_range(9, 900000))
	if rng.randf() < 0.05 and nums.size() > 0:
		nums.resize(nums.size() - 1)
	elif rng.randf() < 0.05 and nums.size() > 0:
		nums[2] = 0
	var is64 := rng.randf() < 0.3
	out.append(8 if is64 else 4)
	_u32(out, nums.size())
	for v: int in nums:
		_u32(out, v)
		if is64:
			_u32(out, 0)


func _sl_block(out: PackedByteArray) -> void:
	var records := rng.randi_range(0, 4)
	var nums: Array = []
	for r in records:
		var n := rng.randi_range(0, 3)
		nums.append_array([rng.randi_range(0, 999), rng.randi_range(-3, 4), rng.randi_range(0, 99), n])
		for k in n * 4:
			nums.append(rng.randi_range(0, 99999))
	out.append(4)
	_u32(out, nums.size())
	for v: int in nums:
		_u32(out, v)


func _datagram() -> PackedByteArray:
	var version := rng.randi_range(1, WireDecode.WIRE_VERSION)
	var out := PackedByteArray([WireDecode.WIRE_MAGIC, version])
	for i in rng.randi_range(1, 4):
		out.append_array(_one_frame(version))
	return out


func _mutate(p: PackedByteArray) -> PackedByteArray:
	var q := p.duplicate()
	var mode := rng.randi() % 4
	if mode == 0 and q.size() > 3:
		q.resize(rng.randi_range(0, q.size() - 1))
	elif mode == 1 and q.size() > 0:
		for i in rng.randi_range(1, 3):
			q[rng.randi() % q.size()] = rng.randi() % 256
	elif mode == 2 and q.size() > 8:
		q[rng.randi_range(2, 5)] = rng.randi() % 256
	elif q.size() > 0:
		q[rng.randi() % q.size()] ^= 1 << (rng.randi() % 8)
	return q


## "" when a and b are the same (types, values, Dictionary key order), else where they differ.
func _diff(a: Variant, b: Variant, path: String) -> String:
	if typeof(a) != typeof(b):
		return "%s: type %d vs %d" % [path, typeof(a), typeof(b)]
	if a is Dictionary:
		var ka: Array = (a as Dictionary).keys()
		var kb: Array = (b as Dictionary).keys()
		if ka != kb:
			return "%s: keys %s vs %s" % [path, ka, kb]
		for k: Variant in ka:
			var d := _diff(a[k], b[k], "%s.%s" % [path, k])
			if d != "":
				return d
		return ""
	if a is Array:
		if (a as Array).size() != (b as Array).size():
			return "%s: size %d vs %d" % [path, (a as Array).size(), (b as Array).size()]
		for i in (a as Array).size():
			var d := _diff(a[i], b[i], "%s[%d]" % [path, i])
			if d != "":
				return d
		return ""
	if a != b:
		return "%s: %s vs %s" % [path, str(a).substr(0, 60), str(b).substr(0, 60)]
	return ""
