extends SceneTree
## Verification for Worker 2-E-Client:
##   1. Wire v10 `gh` binary round-trip decode & backward compatibility without `gh`
##   2. `GroupDef` `lg` decoding, V1 stripping in `parts_for_v1()`, `Engine::verify_hrun()` O(1) check,
##      `gre` queueing & lossless `bs.gr` recovery (sync + async worker paths)
##   3. Short-piece upstream pushback (`lines_v2.cpp`), `BeltLinesNative::hsw_batch()` + `route_hsw()`,
##      `BeltItems` live `hsw`/`gre` hooks, & `drawn_square()` pre-history
##   4. Honest `bridge.gd:_send_hello()` capability handshake flags (V2 defaults, switches, V1 fallback)
##
##   godot --headless --audio-driver Dummy --path client -s res://tests/belt_v2_hsw_and_hrun_test.gd

const NativeLibrary := preload("res://scripts/native_library.gd")
const WireDecode := preload("res://scripts/net/wire_decode.gd")
const BridgeScript := preload("res://scripts/net/bridge.gd")
const BeltV2 := preload("res://scripts/world/belt_v2_adapter.gd")
const BeltItems := preload("res://scripts/world/belt_items.gd")
const BeltGroups := preload("res://scripts/world/belt_groups.gd")
const Switches := preload("res://scripts/switches.gd")

const Y := 11200
const SPEED := 8

var fails := 0
var checks := 0


func _check(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		fails += 1
		printerr("FAIL: ", what)


func _initialize() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_exists("BeltLinesNative"):
		print("belt_v2_hsw_and_hrun_test: SKIP (no native library)")
		quit(0)
		return
	var prev_args: PackedStringArray = Switches.args().duplicate()
	_test_wire_v10_gh_decode()
	_test_hrun_lg_verify_and_gre()
	_test_short_piece_upstream_pushback()
	_test_hsw_batch_and_route_hsw()
	_test_hsw_take_side()
	_test_hsw_take_many()
	_test_hsw_take_part()
	_test_hsw_hand_lanes()
	_test_default_v2_hand_forecast_e2e()
	_test_drawn_square_prehistory()
	_test_hello_handshake()
	_test_hsw_idle_flush_no_deadlock()
	_test_hsw_stack_spacing_and_revoke_fixes()
	_test_temp_uid_disjoint_from_hsw()
	_test_obs_hrun_prescan_no_truncate()
	Switches.set_test_args(prev_args)
	Switches.reset_cache()
	BeltV2.read_flags(Switches.args())
	BeltItems.read_flags(Switches.args())
	if fails > 0:
		printerr("belt_v2_hsw_and_hrun_test: %d/%d FAILED" % [fails, checks])
		quit(1)
		return
	print("belt_v2_hsw_and_hrun_test: %d/%d passed" % [checks, checks])
	quit(0)


func _u32(out: PackedByteArray, v: int) -> void:
	var n := out.size()
	out.resize(n + 4)
	out.encode_u32(n, v)


func _s32(out: PackedByteArray, v: int) -> void:
	var n := out.size()
	out.resize(n + 4)
	out.encode_s32(n, v)


func _block(out: PackedByteArray, nums: Array, width: int = 4) -> void:
	out.append(width)
	_u32(out, nums.size())
	if width == 4:
		for x: int in nums:
			_s32(out, x)
	else:
		for x: int in nums:
			var n := out.size()
			out.resize(n + 8)
			out.encode_s64(n, x)


func _encode_v10_bs_datagram(tick: int, gh_rows: Array, width: int = 4, trailing_bad: PackedInt64Array = PackedInt64Array()) -> PackedByteArray:
	var body := PackedByteArray()
	_u32(body, tick) # k
	_u32(body, 1)    # part
	_u32(body, 1)    # parts
	_u32(body, 6)    # p
	_u32(body, 1)    # w
	_s32(body, 0)    # fx
	_s32(body, 0)    # fy
	_u32(body, 24)   # fr
	_u32(body, 0)    # ld
	# 8 BS_FIELDS (lm..of) + uids (all empty)
	for _i in 9:
		_block(body, [], width)
	_u32(body, 0) # qu text len = 0
	# sx, lg, ss, sv, sb, gs, gr, sp, pf (all empty so gh can sit cleanly at tail)
	if not gh_rows.is_empty() or not trailing_bad.is_empty():
		for _j in 9:
			_block(body, [], width)
		if not trailing_bad.is_empty():
			var bad_arr: Array = []
			for x: int in trailing_bad:
				bad_arr.append(x)
			_block(body, bad_arr, width)
		elif not gh_rows.is_empty():
			_block(body, gh_rows, width)
	var pkt := PackedByteArray([WireDecode.WIRE_MAGIC, 10, WireDecode.KIND_BS, 0])
	_u32(pkt, body.size())
	pkt.append_array(body)
	return pkt


func _test_wire_v10_gh_decode() -> void:
	_check(WireDecode.WIRE_VERSION >= 10 and WireDecode.GH_STRIDE == 8,
		"wire_decode constants read Wire v10, GH_STRIDE=8")
	var pkt_no_gh := _encode_v10_bs_datagram(100, [])
	var r0: Array = WireDecode.read(pkt_no_gh)
	_check(int(r0[3]) == 0 and (r0[0] as Array).size() == 1, "v10 bs without gh decodes cleanly")
	var m0: Dictionary = (r0[0] as Array)[0]
	_check(int(m0.get("k", -1)) == 100 and not m0.has("gh"), "v10 bs without gh omits gh key")

	var gh_rows := [
		81, 101, 1 * 8 + 3, 7, 48, 5001, 8, 248,
		89, 101, 2 * 8 + 1, 9, 16, 0, 16, 240,
	]
	var pkt_gh32 := _encode_v10_bs_datagram(101, gh_rows, 4)
	var r1: Array = WireDecode.read(pkt_gh32)
	_check(int(r1[3]) == 0 and (r1[0] as Array).size() == 1, "v10 bs with 32-bit gh block decodes cleanly")
	var m1: Dictionary = (r1[0] as Array)[0]
	_check(m1.has("gh") and (m1["gh"] as PackedInt64Array) == PackedInt64Array(gh_rows),
		"v10 bs 32-bit gh matches exact payload: %s" % [m1.get("gh")])

	# 64-bit wide gh block (> 2^31 uid / gid)
	var gh_wide := [5000000001, 205, 11, 14, 120, 9000000007, 4, 250]
	var pkt_gh64 := _encode_v10_bs_datagram(205, gh_wide, 8)
	var r2: Array = WireDecode.read(pkt_gh64)
	_check(int(r2[3]) == 0 and (r2[0] as Array).size() == 1, "v10 bs with 64-bit gh block decodes cleanly")
	var m2: Dictionary = (r2[0] as Array)[0]
	_check((m2.get("gh", PackedInt64Array()) as PackedInt64Array) == PackedInt64Array(gh_wide),
		"v10 bs 64-bit gh preserves >32-bit gid/front_uid")

	# Trailing malformed gh count (% 8 != 0) rejected cleanly
	var pkt_bad := _encode_v10_bs_datagram(206, [], 4, PackedInt64Array([1, 2, 3, 4, 5]))
	var r3: Array = WireDecode.read(pkt_bad)
	_check(int(r3[3]) == 1, "v10 bs with malformed trailing gh count%8!=0 fails cleanly")


func _flat(rows: Array) -> PackedInt64Array:
	var a := PackedInt64Array()
	for r: Array in rows:
		for x: int in r:
			a.append(x)
	return a


func _sl(key: int, t: int, items: Array) -> PackedInt64Array:
	var a := PackedInt64Array([key, t, items.size()])
	for it: Array in items:
		for x: int in it:
			a.append(x)
	return a


func _gr(gid: int, t: int, lanes_n: int, seq: int, key: int, items: Array) -> PackedInt64Array:
	var a := PackedInt64Array([gid, t, lanes_n, seq, key, items.size()])
	for it: Array in items:
		for x: int in it:
			a.append(x)
	return a


func _straight_lm(unit: int, tx: int, ty: int, nxt: int, speed: int = SPEED) -> Array:
	var k := unit * 8 + 1
	var ex := tx * 256 + 256
	var mx := tx * 256 + 128
	var sx := tx * 256
	var py := ty * 256 + 64
	return [k, 1, 256, speed, ex, py, mx, py, sx, py, 0, nxt]


func _test_hrun_lg_verify_and_gre() -> void:
	for async_flag: String in ["off", "on"]:
		BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-junctions=off", "--belt-v2-async=" + async_flag]))
		var ad: RefCounted = BeltV2.new()
		var k10 := 10 * 8 + 1
		var k11 := 11 * 8 + 1
		var k12 := 12 * 8 + 1
		var k13 := 13 * 8 + 1
		var gid_v2 := k10
		# V1 network with a splitter (unit 900 kind 5) + belt (unit 901) -> stays on V1
		var k900 := 900 * 8 + 5
		var k901 := 901 * 8 + 1
		var gid_v1 := k900
		var lm := _flat([
			_straight_lm(10, 3, 0, 0),
			_straight_lm(11, 2, 0, k10),
			_straight_lm(12, 1, 0, k11),
			_straight_lm(13, 0, 0, k12),
			[k900, 5, 128, SPEED, 5 * 256, Y + 1024, 5 * 256 - 64, Y + 1024, 5 * 256 - 128, Y + 1024, 0, 0],
			_straight_lm(901, 4, 4, k900),
		])
		# Populate standing packed bus (4 items per lane x 4 lanes = 16 stacks, each stack=3 -> total_n = 48)
		var sl_all := PackedInt64Array()
		var uid := 5000
		for idx in 4:
			var lane_k: int = [k10, k11, k12, k13][idx]
			var items: Array = []
			for slot in 4:
				uid += 1
				items.append([uid, 7, slot * 64, 3])
			sl_all.append_array(_sl(lane_k, 100, items))
		sl_all.append_array(_sl(k900, 100, []))
		sl_all.append_array(_sl(k901, 100, [[9901, 7, 0, 1]]))

		var lg := PackedInt64Array([
			gid_v2, 0, 4, k10, k11, k12, k13,
			gid_v1, 0, 2, k900, k901,
		])
		var v1_out0: Array = ad.route([{"t": "bs", "k": 100, "fx": 512, "fy": Y, "fr": 32, "lm": lm, "sl": sl_all, "lg": lg}])
		ad.wait_worker()
		_check(ad.has_v2(k10) and ad.has_v2(k13) and ad.has_v1(k900) and ad.has_v1(k901),
			"hrun[%s]: router splits V2 bus and V1 splitter network cleanly" % async_flag)
		_check(ad.eng.has_group(gid_v2) and ad.eng.group_v2_all(gid_v2, ad._rt) and not ad.eng.group_v2_all(gid_v1, ad._rt),
			"hrun[%s]: C++ GroupDef decoded and tracked v2_all accurately" % async_flag)
		# Verify parts_for_v1 stripped V2 lg while preserving V1 lg
		_check(v1_out0.size() == 1 and (v1_out0[0]["lg"] as PackedInt64Array) == PackedInt64Array([gid_v1, 0, 2, k900, k901]),
			"hrun[%s]: parts_for_v1 strips V2 lg and keeps V1 lg (%s)" % [async_flag, v1_out0])
		# Also verify direct parts_for_v1 strips V2 gs/gh while keeping V1 gs/gh
		var mix_part := {
			"t": "bs", "k": 102,
			"gs": PackedInt64Array([gid_v2, 102, 16, 1, 0, 2, gid_v1, 102, 1, 9, 0, 10]),
			"gh": PackedInt64Array([gid_v2, 102, 1 * 8 + 3, 7, 48, 5001, 0, 192, gid_v1, 102, 1 * 8 + 1, 7, 1, 9901, 0, 0]),
		}
		var v1_filtered: Array = ad.eng.parts_for_v1([mix_part], ad._rt, false)
		_check((v1_filtered[0]["gs"] as PackedInt64Array) == PackedInt64Array([gid_v1, 102, 1, 9, 0, 10])
			and (v1_filtered[0]["gh"] as PackedInt64Array) == PackedInt64Array([gid_v1, 102, 1 * 8 + 1, 7, 1, 9901, 0, 0]),
			"hrun[%s]: parts_for_v1 strips V2 gs/gh and preserves V1 gs/gh" % async_flag)

		# Matching HRUN check at tick 105: 0 gre asks, 0 rewrites, 0 relabels
		var rewrites_before := int(ad.counters["whole"]) + int(ad.counters["port"]) + int(ad.counters["shift"]) + int(ad.counters["relabel"])
		var gh_match := PackedInt64Array([gid_v2, 105, 1 * 8 + 3, 7, 48, 5001, 0, 192])
		ad.route([{"t": "bs", "k": 105, "gh": gh_match}])
		ad.wait_worker()
		var hs1: Dictionary = ad.hrun_stats()
		var gres1: PackedInt64Array = ad.take_gre_asks()
		var rewrites_after := int(ad.counters["whole"]) + int(ad.counters["port"]) + int(ad.counters["shift"]) + int(ad.counters["relabel"])
		_check(int(hs1.get("checked", 0)) >= 1 and int(hs1.get("passed", 0)) >= 1 and int(hs1.get("failed", 0)) == 0,
			"hrun[%s]: matching gh passes verify_hrun: %s" % [async_flag, hs1])
		_check(gres1.is_empty() and rewrites_after == rewrites_before,
			"hrun[%s]: matching gh produces 0 gre and 0 rewrites" % async_flag)

		# Mid-bus loss mismatch at tick 108: bridge reports total_n = 45 (1 stack missing in k11)
		var gh_mismatch := PackedInt64Array([gid_v2, 108, 1 * 8 + 3, 7, 45, 5001, 0, 192])
		ad.route([{"t": "bs", "k": 108, "gh": gh_mismatch}])
		ad.wait_worker()
		var hs2: Dictionary = ad.hrun_stats()
		var gres2: PackedInt64Array = ad.take_gre_asks()
		_check(int(hs2.get("failed", 0)) == 1 and gres2 == PackedInt64Array([gid_v2]),
			"hrun[%s]: mid-bus divergence fails O(1) verify_hrun and queues gre=[%d]: stats=%s gres=%s" % [async_flag, gid_v2, hs2, gres2])

		# Lossless gr recovery at tick 110 (removes 5007 from k11 cleanly -> 15 stacks = 45 items)
		var gr_all := PackedInt64Array()
		gr_all.append_array(_gr(gid_v2, 110, 4, 0, k10, [[5001, 7, 0, 3], [5002, 7, 64, 3], [5003, 7, 128, 3], [5004, 7, 192, 3]]))
		gr_all.append_array(_gr(gid_v2, 110, 4, 1, k11, [[5005, 7, 0, 3], [5006, 7, 64, 3], [5008, 7, 192, 3]]))
		gr_all.append_array(_gr(gid_v2, 110, 4, 2, k12, [[5009, 7, 0, 3], [5010, 7, 64, 3], [5011, 7, 128, 3], [5012, 7, 192, 3]]))
		gr_all.append_array(_gr(gid_v2, 110, 4, 3, k13, [[5013, 7, 0, 3], [5014, 7, 64, 3], [5015, 7, 128, 3], [5016, 7, 192, 3]]))
		ad.route([{"t": "bs", "k": 110, "gr": gr_all}])
		ad.wait_worker()
		var inv: PackedInt64Array = ad.eng.invariant_counts()
		_check(ad.eng.ledger_ok() and int(inv[0]) == 0 and int(inv[1]) == 0 and int(inv[6]) == 0,
			"hrun[%s]: lossless bs.gr recovery has 0 ledger breaks, 0 dup UIDs, 0 overlaps, 0 index drift (inv=%s)" % [async_flag, inv])

		# Subsequent HRUN check at tick 112 with total_n = 45 passes cleanly!
		ad.route([{"t": "bs", "k": 112, "gh": PackedInt64Array([gid_v2, 112, 1 * 8 + 3, 7, 45, 5001, 0, 192])}])
		ad.wait_worker()
		var gres3: PackedInt64Array = ad.take_gre_asks()
		_check(gres3.is_empty() and int(ad.hrun_stats().get("passed", 0)) >= 2,
			"hrun[%s]: post-gr verify_hrun matches with 0 gre" % async_flag)


func _test_short_piece_upstream_pushback() -> void:
	# Case 1: Same Line short front piece (length=128) fed by straight upstream piece (length=256)
	var e1: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e1.build(
		PackedInt64Array([
			101, 128, 8, -1, 0, 1, # SHAPE_CURVE short piece length 128
			102, 256, 8, 101, 3, 0, # upstream straight length 256
		]),
		PackedInt64Array([101, 78, 9001, 7, 1]), # steps -8 to pos=70 on tick 11 -> 70+64=134 >= 128
		10
	)
	e1.schedule(PackedInt64Array([0, 11, 101, 100, 9002, 7, 1, 0]))
	e1.step_to(11)
	var li102: PackedInt64Array = e1.piece_items(102)
	var inv1: PackedInt64Array = e1.invariant_counts()
	_check(e1.ledger_ok() and int(inv1[0]) == 0 and int(inv1[1]) == 0
		and li102.size() == 4 and int(li102[0]) == 9002 and int(li102[3]) == 6,
		"short-piece upstream pushback (same line): 9002 spills behind 9001@70+64-128=6 on upstream 102 (%s inv=%s)" % [li102, inv1])

	# Case 2: Short frontier line (length=128) at line boundary fed by unique feeder line L_feed (next_key=201)
	# Mixed speed (feeder speed 16 -> frontier speed 8) keeps them as 2 linked lines (L201.feeders = [L202]).
	var e2: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e2.build(
		PackedInt64Array([
			201, 128, 8, -1, 0, 1, # short 128 frontier piece speed 8
			202, 256, 16, 201, 3, 0, # upstream feeder speed 16 -> separate Line in L201.feeders!
		]),
		PackedInt64Array([201, 78, 9010, 7, 1]), # steps -8 to pos=70 on tick 21 -> 70+64=134 >= 128
		20
	)
	_check(e2.line_count() == 2, "short-piece feeder case creates 2 linked lines")
	e2.schedule(PackedInt64Array([0, 21, 201, 100, 9011, 7, 1, 0]))
	e2.step_to(21)
	var li202: PackedInt64Array = e2.piece_items(202)
	var inv2: PackedInt64Array = e2.invariant_counts()
	_check(e2.ledger_ok() and int(inv2[0]) == 0 and int(inv2[1]) == 0
		and li202.size() >= 4 and int(li202[0]) == 9011 and int(li202[3]) == 6,
		"short-piece upstream pushback (feeder line): 9011 spills to upstream feeder 202@6 (%s inv=%s)" % [li202, inv2])


## A hand picks up over the belt's middle, as far from one lane as from the other: the game takes off the lane on the
## inserter's side, line 2 as often as line 1, and off the other one when that has none of the kind on the belt
## (docs/BELT-DETERMINISM.md, "Which item an inserter takes"; tools/belt_live/hand_lanes.py).
func _test_hsw_take_side() -> void:
	const IRON := 7
	const COPPER := 9
	# a belt running east over tile (0,0), line 1 its north lane, line 2 its south one, with the belt behind it over (-1,0); one
	# running north over tile (4,0), line 1 its west lane; the inserter beside or before it (pickup 256 off it, drop 307 the
	# other way). What lies on the hand's side and on the other: "i"ron, "c"opper, "m" copper behind iron, "" nothing, "b" nothing but iron
	# on the belt behind. The hand takes 1 iron.
	var spots := [["south of", 50, 128, 691, 2], ["north of", 50, 128, -435, 1], ["west of", 51, 589, 128, 1], ["east of", 51, 1715, 128, 2],
		["ahead of", 51, 1152, -435, 1], ["behind", 51, 1152, 691, 1]]
	var fills := [["i", "i", "side"], ["", "i", "other"], ["c", "i", "other"], ["m", "m", "side"], ["b", "i", "none"]]
	for on: bool in [true]:
		BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off"]))
		for c: Array in spots:
			for f: Array in fills:
				if f[0] == "b" and int(c[1]) != 50:
					continue
				var ad: RefCounted = BeltV2.new()
				var lm := _flat([[401, 1, 256, SPEED, 256, 64, 128, 64, 0, 64, 0, 0], [402, 1, 256, SPEED, 256, 192, 128, 192, 0, 192, 0, 0],
					[417, 1, 256, SPEED, -1, 64, -128, 64, -256, 64, 401, 0], [418, 1, 256, SPEED, -1, 192, -128, 192, -256, 192, 402, 0],
					[409, 1, 256, SPEED, 1088, 0, 1088, 128, 1088, 256, 0, 0], [410, 1, 256, SPEED, 1216, 0, 1216, 128, 1216, 256, 0, 0]])
				var side := int(c[1]) * 8 + int(c[4])
				var other := int(c[1]) * 8 + 3 - int(c[4])
				var sl := PackedInt64Array()
				for k: int in [401, 402, 409, 410, 417, 418]:
					var what := str(f[0]) if k == side else (str(f[1]) if k == other else "")
					if what == "i":
						sl.append_array(_sl(k, 10, [[k * 10, IRON, 0, 1], [k * 10 + 1, IRON, 64, 1], [k * 10 + 2, IRON, 128, 1]]))
					elif what == "c":
						sl.append_array(_sl(k, 10, [[k * 10, COPPER, 0, 1], [k * 10 + 1, COPPER, 64, 1]]))
					elif what == "m":
						sl.append_array(_sl(k, 10, [[k * 10, IRON, 0, 1], [k * 10 + 1, IRON, 64, 1], [k * 10 + 2, COPPER, 128, 1]]))
					elif k == side + 16 and str(f[0]) == "b":
						sl.append_array(_sl(k, 10, [[k * 10, IRON, 90, 1]]))
					else:
						sl.append_array(_sl(k, 10, []))
				ad.route([{"t": "bs", "k": 10, "lm": lm, "sl": sl}])
				var had := {}
				for k: int in [401, 402, 409, 410, 417, 418]:
					for j in 3:
						if ad.eng.find_uid(k * 10 + j) >= 0:
							had[k * 10 + j] = true
				ad.route_hsw({"t": "hsw", "z": 0, "l": [2, 200, 11, IRON, 1, 0, 1, c[1], 0, 0, 0]}, [[200, 128 if int(c[1]) == 50 else 1152, 128, c[2] if int(c[1]) == 51 else 128, c[3], 1]])
				ad.route([{"t": "bs", "k": 12}])
				var lost: Array = []
				for u: int in had:
					if ad.eng.find_uid(u) < 0:
						lost.append(u)
				# (the hindmost iron of the lane)
				var lane := side if f[2] == "side" else other
				var want: Array = [] if f[2] == "none" else [lane * 10 + (1 if f[0] == "m" else 2)]
				if on:
					_check(lost == want, "take side, inserter %s the belt, its side %s, the other %s: gone %s, got %s" % [c[0], f[0], f[1], want, lost])
				elif f[0] == "i":
					var first := int(c[1]) * 8 + 1
					_check(lost == [first * 10 + 2], "take side off, inserter %s the belt: line 1 (%s)" % [c[0], lost])
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off"]))


## A hand that takes 4: the game takes them one after the other, all off its own lane, while the lane goes on; the message comes after
## the last. Its lane has only 2 of them left on the belt, the others have gone on to the next one; the other lane is full. It may take
## those 2 and never one of the full lane.
func _test_hsw_take_many() -> void:
	for on: bool in [true]:
		BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off"]))
		var ad: RefCounted = BeltV2.new()
		var lm := _flat([[401, 1, 256, SPEED, 256, 64, 128, 64, 0, 64, 0, 0], [402, 1, 256, SPEED, 256, 192, 128, 192, 0, 192, 0, 0],
			[417, 1, 256, SPEED, 0, 64, -128, 64, -256, 64, 401, 0], [418, 1, 256, SPEED, 0, 192, -128, 192, -256, 192, 402, 0]])
		var sl := PackedInt64Array()
		sl.append_array(_sl(402, 10, [[4020, 7, 0, 1], [4021, 7, 230, 1]]))
		sl.append_array(_sl(418, 10, [[4180, 7, 100, 1], [4181, 7, 164, 1]]))
		sl.append_array(_sl(401, 10, [[4010, 7, 0, 1], [4011, 7, 64, 1], [4012, 7, 128, 1], [4013, 7, 192, 1]]))
		sl.append_array(_sl(417, 10, [[4170, 7, 0, 1], [4171, 7, 64, 1], [4172, 7, 128, 1], [4173, 7, 192, 1]]))
		ad.route([{"t": "bs", "k": 10, "lm": lm, "sl": sl}])
		ad.route_hsw({"t": "hsw", "z": 0, "l": [2, 200, 11, 7, 4, 0, 7, 52, 0, 0, 0]}, [[200, -128, 128, -128, 691, 1]])
		ad.route([{"t": "bs", "k": 12}])
		var lost: Array = []
		for u: int in [4020, 4021, 4180, 4181, 4010, 4011, 4012, 4013, 4170, 4171, 4172, 4173]:
			if ad.eng.find_uid(u) < 0:
				lost.append(u)
		if on:
			_check(lost == [4180, 4181], "a take of 4: gone %s, only its own lane's [4180, 4181] may go" % [lost])
		else:
			_check(lost.has(4173), "a take of 4 as before: takes off the full lane (%s)" % [lost])
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off"]))


## A belt of stacks of 4 and a hand with room for 1 to 3 more: the game takes as many off the stack and leaves the rest where it is, under
## its own id. Also told late, after ticks that have to be stepped again.
func _test_hsw_take_part() -> void:
	var lm := _flat([[401, 1, 256, SPEED, 256, 64, 128, 64, 0, 64, 0, 0], [402, 1, 256, SPEED, 256, 192, 128, 192, 0, 192, 0, 0]])
	# (what the hand took; the stacks of the hindmost and the one before it afterwards, 0 gone)
	for c: Array in [[1, 3, 4], [3, 1, 4], [4, 0, 4], [6, 0, 2], [8, 0, 0]]:
		for late: bool in [false, true]:
			for on: bool in [true]:
				BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off"]))
				var ad: RefCounted = BeltV2.new()
				var sl := PackedInt64Array()
				sl.append_array(_sl(402, 10, [[4020, 7, 0, 4], [4021, 7, 64, 4], [4022, 7, 128, 4]]))
				sl.append_array(_sl(401, 10, [[4010, 7, 0, 4], [4011, 7, 64, 4]]))
				ad.route([{"t": "bs", "k": 10, "lm": lm, "sl": sl}])
				if late:
					ad.route([{"t": "bs", "k": 16}])
				ad.route_hsw({"t": "hsw", "z": 0, "l": [2, 200, 11, 7, c[0], 0, 1, 50, 0, 0, 0]}, [[200, 128, 128, 128, 691, 1]])
				ad.route([{"t": "bs", "k": 18}])
				var got := {}
				for k: int in [401, 402]:
					var it: PackedInt64Array = ad.eng.piece_items(k)
					for i in range(0, it.size(), 4):
						got[int(it[i])] = int(it[i + 2])
				var want: Array = [c[1], c[2]] if on else [0, 0 if int(c[0]) > 4 else 4]
				_check([got.get(4022, 0), got.get(4021, 0)] == want and got.get(4020, 0) == 4 and got.get(4010, 0) == 4 and got.get(4011, 0) == 4
					and ad.eng.ledger_ok(), "%d taken off stacks of 4%s%s: %s left, got %s" % [c[0], ", told late" if late else "", "" if on else ", as before", want, got])
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off"]))


## Every belt piece of the measured scene (fixtures/hand_lanes.json: what the game did, tools/belt_live/hand_lanes.py): a take
## with both lanes full and with one of them empty, and a put on the empty piece with no spot learned.
func _test_hsw_hand_lanes() -> void:
	var data: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://tests/fixtures/hand_lanes.json"))
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off", "--belt-v2-put-side=on"]))
	for p: Dictionary in data["pieces"]:
		var lanes: Array = p["lanes"]
		for what: String in ["take", "line1", "line2", "put"]:
			var ad: RefCounted = BeltV2.new()
			var rows: Array = []
			var sl := PackedInt64Array()
			for i in lanes.size():
				var g: Array = lanes[i]
				var kind := 1 if lanes.size() < 8 else (5 if i < 4 else 6)
				rows.append([801 + i, kind, int(g[0]), SPEED, int(g[1]) + 2560, int(g[2]) + 2560, int(g[3]) + 2560, int(g[4]) + 2560, int(g[5]) + 2560, int(g[6]) + 2560, 0, 0])
				var full := what == "take" or (what == "line1" and i % 2 == 0) or (what == "line2" and i % 2 == 1)
				sl.append_array(_sl(801 + i, 10, [[8010 + i, 7, 0, 1]] if full else []))
			ad.route([{"t": "bs", "k": 10, "lm": _flat(rows), "sl": sl}])
			var name := "hand lanes, %s, %s" % [p["name"], what]
			if what == "put":
				ad.route_hsw({"t": "hsw", "z": 0, "l": [1, 200, 11, 7, 1, 0, 1, 100, 0, -1, 0]}, [[200, 2560, 2816, 2560, 2253, 1]])
				ad.route([{"t": "bs", "k": 12}])
				var at := []
				for i in lanes.size():
					var its: PackedInt64Array = ad.eng.piece_items(801 + i)
					if its.size() > 0:
						at = [i + 1, int(its[3])]
				var want: Array = p["put"]
				_check(at.size() == 2 and at[0] == int(want[0]) and absi(int(at[1]) - int(want[1])) <= SPEED + 1, "%s: game %s, ours %s" % [name, want, at])
				continue
			ad.route_hsw({"t": "hsw", "z": 0, "l": [2, 200, 11, 7, 1, 0, 1, 100, 0, 0, 0]}, [[200, 2560, 2304, 2560, 2867, 1]])
			ad.route([{"t": "bs", "k": 12}])
			var gone := []
			for i in lanes.size():
				var full := what == "take" or (what == "line1" and i % 2 == 0) or (what == "line2" and i % 2 == 1)
				if full and ad.eng.find_uid(8010 + i) < 0:
					gone.append(i + 1)
			_check(gone == [int(p[what])], "%s: game off line %d, ours off %s" % [name, int(p[what]), gone])
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off"]))


func _test_hsw_batch_and_route_hsw() -> void:
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off"]))
	var ad: RefCounted = BeltV2.new()
	# Pickup belt unit 50 (two lanes 401/402 at tile (0,0)), Drop belt unit 51 (two lanes 409/410 at tile (2,0)).
	var k50_1 := 50 * 8 + 1
	var k50_2 := 50 * 8 + 2
	var k51_1 := 51 * 8 + 1
	var k51_2 := 51 * 8 + 2
	var lm := _flat([
		[k50_1, 1, 256, SPEED, 256, 64, 128, 64, 0, 64, 0, 0],
		[k50_2, 1, 256, SPEED, 256, 192, 128, 192, 0, 192, 0, 0],
		[k51_1, 1, 256, SPEED, 768, 64, 640, 64, 512, 64, 0, 0],
		[k51_2, 1, 256, SPEED, 768, 192, 640, 192, 512, 192, 0, 0],
	])
	var sl0 := PackedInt64Array()
	sl0.append_array(_sl(k50_1, 10, [[1001, 7, 120, 1], [1002, 7, 190, 1]]))
	sl0.append_array(_sl(k50_2, 10, []))
	sl0.append_array(_sl(k51_1, 10, []))
	sl0.append_array(_sl(k51_2, 10, []))
	ad.route([{"t": "bs", "k": 10, "lm": lm, "sl": sl0}])

	# Inserter 200 picks from tile (0,0) near k50_1 (y=64) and drops onto tile (2,0) near k51_2 (y=192)
	var ins_recs := [[200, 128, 32, 640, 224, 2]]
	# 1. TAKE at tick 11 (line=0 -> resolved geometrically to near lane k50_1, hindmost item 1002!)
	# 2. SWING at tick 11 (ticks=5, speed=8 -> slot_ticks=8 -> lands at 16 & 24, count=3, bs=2 -> drops 2 @ 16, 1 @ 24 on learned line=2 place=120)
	var hsw_msg := {
		"t": "hsw",
		"z": 0,
		"l": [
			2, 200, 11, 7, 1, 0, 1, 50, 0, 0, 0,
			1, 200, 11, 7, 3, 0, 5, 51, 2, 120, 1,
		],
	}
	var app0 := int(ad.route_hsw(hsw_msg, ins_recs))
	_check(app0 == 2, "route_hsw applied TAKE + SWING cleanly: app=%d" % app0)
	ad.route([{"t": "bs", "k": 12}])
	_check(ad.eng.find_uid(1002) < 0 and ad.eng.find_uid(1001) >= 0,
		"hsw TAKE picks hindmost item 1002 from near lane k50_1 via geometry")
	ad.route([{"t": "bs", "k": 25}])
	var drop_items: PackedInt64Array = ad.eng.piece_items(k51_2)
	var inv_h: PackedInt64Array = ad.eng.invariant_counts()
	_check(drop_items.size() == 8 and int(drop_items[2]) == 2 and int(drop_items[6]) == 1 and int(inv_h[0]) == 0 and ad.eng.ledger_ok(),
		"hsw multi-item SWING (count=3, bs=2) lands stack 2 then stack 1 cleanly: items=%s inv=%s" % [drop_items, inv_h])

	# 3. Real Factorio `sl` reconciles provisional items via OUT_RELABEL (no duplicate UIDs, 0 visual pop)
	var sl_rel := _sl(k51_2, 25, [[7001, 7, int(drop_items[3]), 2], [7002, 7, int(drop_items[7]), 1]])
	ad.route([{"t": "bs", "k": 25, "sl": sl_rel}])
	_check(ad.eng.find_uid(7001) >= 0 and ad.eng.find_uid(7002) >= 0 and int(ad.eng.invariant_counts()[0]) == 0 and ad.eng.ledger_ok(),
		"hsw provisional items reconcile cleanly to authoritative UIDs 7001/7002 with 0 dup UIDs")

	# 4. BLOCKED forecast revokes unlanded provisional item cleanly
	var hsw_blk := {
		"t": "hsw",
		"z": 1,
		"l": [
			1, 200, 26, 7, 1, 0, 4, 51, 2, 120, 1, # lands at 30
			2, 0, 1, 0, 0, 0, -3, 0, -2, -120, -1,   # delta kind 1+2=3 BLOCKED on unit 200 at tick 27
		],
	}
	ad.route_hsw(hsw_blk)
	ad.route([{"t": "bs", "k": 32}])
	var drop_after_blk: PackedInt64Array = ad.eng.piece_items(k51_2)
	_check(drop_after_blk.size() == 8 and ad.eng.ledger_ok() and int(ad.eng.invariant_counts()[0]) == 0,
		"hsw z==1 BLOCKED revokes unlanded swing cleanly without phantom items: %s" % [drop_after_blk])

	# 5. BeltItems.handle() live integration for `hsw` and `_v2_asks()` `gre` sending
	var prev_vh := BeltItems.Job.verify_hand
	BeltItems.Job.verify_hand = true
	var bi: Node = BeltItems.new()
	bi.set("_v2", ad)
	bi.handle({"t": "hsw", "z": 0, "l": [1, 201, 26, 7, 1, 0, 2, 51, 1, 100, 1]})
	ad.route([{"t": "bs", "k": 29}])
	var k51_1_items: PackedInt64Array = ad.eng.piece_items(k51_1)
	_check(k51_1_items.size() == 4 and ad.eng.ledger_ok(),
		"BeltItems.handle(hsw) routes into _v2 and lands item on lane k51_1: %s" % [k51_1_items])
	bi.free()
	BeltItems.Job.verify_hand = prev_vh


func _test_drawn_square_prehistory() -> void:
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off"]))
	var ad: RefCounted = BeltV2.new()
	# Joiner receives first square at tick k=500 -> pre-history [0, sq500] seeded automatically
	ad.route([{"t": "bs", "k": 500, "fx": 5 * 256, "fy": 6 * 256, "fr": 24}])
	_check(ad.drawn_square(10.0, -1000000000) == Vector3(5.0, 6.0, 24.0)
		and ad.drawn_square(499.0, 499) == Vector3(5.0, 6.0, 24.0),
		"drawn_square pre-history returns first valid square cleanly for early/joiner ticks")
	# Advance 15 squares, advance cap_t, and verify 8-step lag safety margin preserves lagging frame square
	for s in range(1, 16):
		ad.route([{"t": "bs", "k": 500 + s * 6, "fx": (5 + s) * 256, "fy": 6 * 256, "fr": 24}])
	_check(ad.drawn_square(590.0, 590) == Vector3(20.0, 6.0, 24.0), "drawn_square tracks latest square")
	_check(ad.drawn_square(566.0, 566) == Vector3(16.0, 6.0, 24.0),
		"drawn_square preserves 8-step lag margin behind keep_idx for delayed async captures")


func _test_hello_handshake() -> void:
	var prev_args: PackedStringArray = Switches.args().duplicate()
	var keep_sum := BeltGroups.sum_on
	var keep_atomic := BeltGroups.atomic_on
	var keep_exact := BeltGroups.exact_on
	var keep_lane := BeltGroups.lane_on
	BeltGroups.sum_on = false
	BeltGroups.atomic_on = false
	BeltGroups.exact_on = false
	BeltGroups.lane_on = false

	Switches.set_test_args(PackedStringArray(["--belt-engine=v2"]))
	BeltV2.read_flags(Switches.args())
	var br: Node = BridgeScript.new()
	br.set("belt_split_quiet", false)
	br.set("belt_verify_cert", false)
	br.set("capture", [])
	br.call("_send_hello")
	var h_def: Dictionary = JSON.parse_string(str((br.get("capture") as Array)[-1]))
	_check(int(h_def.get("gh", 0)) == 1 and int(h_def.get("gr", 0)) == 1 and int(h_def.get("lg", 0)) == 1
		and int(h_def.get("sp", 0)) == 1 and int(h_def.get("ef", 0)) == 1
		and int(h_def.get("hp", 0)) == 1 and int(h_def.get("cr", 0)) == 1
		and not h_def.has("gs") and not h_def.has("sq")
		and not h_def.has("spm") and not h_def.has("spl"),
		"v2 default hello advertises gh/gr/lg/sp/ef/hp/cr=1 without gs/sq/spm/spl: %s" % h_def)

	Switches.set_test_args(PackedStringArray(["--belt-engine=v2", "--belt-verify-hand=off", "--belt-verify-cert=off"]))
	br.set("capture", [])
	br.call("_send_hello")
	var h_off: Dictionary = JSON.parse_string(str((br.get("capture") as Array)[-1]))
	_check(not h_off.has("hp") and not h_off.has("cr") and not h_off.has("sq")
		and int(h_off.get("gh", 0)) == 1 and int(h_off.get("gr", 0)) == 1,
		"v2 explicit-off hello omits hp/cr/sq when switched off: %s" % h_off)
	Switches.set_test_args(PackedStringArray(["--belt-engine=v2"]))

	br.set("belt_verify_hand", true)
	br.set("belt_split_quiet", true)
	br.set("belt_verify_cert", true)
	br.set("capture", [])
	br.call("_send_hello")
	var h_sw: Dictionary = JSON.parse_string(str((br.get("capture") as Array)[-1]))
	_check(int(h_sw.get("hp", 0)) == 1 and int(h_sw.get("sq", 0)) == 1 and int(h_sw.get("cr", 0)) == 1
		and int(h_sw.get("gh", 0)) == 1 and int(h_sw.get("gr", 0)) == 1 and not h_sw.has("gs"),
		"v2 switch-gated hello sets hp=1, sq=1, cr=1 cleanly alongside gh/gr=1: %s" % h_sw)

	# V1 fallback omits gh and keeps legacy V1 gating (and omits hp unless --belt-verify-hand is passed)
	br.set("_belt_verify_hand_override", null)
	Switches.set_test_args(PackedStringArray(["--belt-engine=v1"]))
	BeltV2.read_flags(Switches.args())
	br.set("capture", [])
	br.call("_send_hello")
	var h_v1: Dictionary = JSON.parse_string(str((br.get("capture") as Array)[-1]))
	_check(not h_v1.has("gh") and not h_v1.has("hp") and int(h_v1.get("cr", 0)) == 1
		and int(h_v1.get("gs", 0)) == 1 and int(h_v1.get("gr", 0)) == 1 and int(h_v1.get("sq", 0)) == 1,
		"v1 fallback hello omits gh/hp by default and preserves legacy flags: %s" % h_v1)

	br.free()
	BeltGroups.sum_on = keep_sum
	BeltGroups.atomic_on = keep_atomic
	BeltGroups.exact_on = keep_exact
	BeltGroups.lane_on = keep_lane
	Switches.set_test_args(prev_args)
	Switches.reset_cache()


class _MockProto:
	var name := ""
	func _init(p_name: String) -> void:
		name = p_name


class _MockProtos:
	var _by_id := {}
	func _init(by_id: Dictionary) -> void:
		_by_id = by_id
	func entity(pid: int) -> Variant:
		return _by_id.get(pid)


class _MockEnt:
	var proto_id := 0
	var dir := 0
	var fixed := Vector2i.ZERO
	func _init(p_pid: int, p_dir: int, p_fixed: Vector2i) -> void:
		proto_id = p_pid
		dir = p_dir
		fixed = p_fixed


class _MockWorld:
	var entities := {}
	var protos: _MockProtos
	func _init(p_entities: Dictionary, p_protos: _MockProtos) -> void:
		entities = p_entities
		protos = p_protos


func _encode_json_frame_datagram(msg: Dictionary) -> PackedByteArray:
	var payload: PackedByteArray = JSON.stringify(msg).to_utf8_buffer()
	var pkt := PackedByteArray([WireDecode.WIRE_MAGIC, WireDecode.WIRE_VERSION, WireDecode.KIND_JSON, 0])
	_u32(pkt, payload.size())
	pkt.append_array(payload)
	return pkt


func _decode_wire_json(pkt: PackedByteArray) -> Dictionary:
	var res: Array = WireDecode.read(pkt)
	_check(int(res[3]) == 0 and (res[0] as Array).size() == 1, "wire_decode decodes binary JSON-frame hsw datagram cleanly")
	var parsed: Dictionary = WireDecode.parse_json_packet(str((res[0] as Array)[0]))
	_check(bool(parsed.get("ok", false)) and parsed.get("data") is Dictionary, "parse_json_packet decodes hsw payload cleanly")
	return parsed.get("data", {}) as Dictionary


func _test_default_v2_hand_forecast_e2e() -> void:
	# Proof test: NEVER manually set BeltItems.Job.verify_hand = true anywhere in this test!
	var prev_args: PackedStringArray = Switches.args().duplicate()
	# (v2 is the default from 0.3.3; --belt-engine=v2 named anyway, every other v2 switch at its default)
	Switches.set_test_args(PackedStringArray(["--belt-engine=v2"]))
	BeltV2.read_flags(Switches.args())
	BeltItems.read_flags(Switches.args())

	# 1. Belt V2 startup with its defaults: hello["hp"] == 1 AND BeltItems.Job.verify_hand == true
	var br: Node = BridgeScript.new()
	br.set("capture", [])
	br.call("_send_hello")
	var h_def: Dictionary = JSON.parse_string(str((br.get("capture") as Array)[-1]))
	_check(int(h_def.get("hp", 0)) == 1,
		"default V2 startup hello advertises hp=1: %s" % h_def)
	_check(BeltItems.Job.verify_hand == true and bool(br.get("belt_verify_hand")) == true,
		"default V2 startup aligns Job.verify_hand and Bridge.belt_verify_hand without manual override")

	# Real Factorio belt_sim_hand.lua layout from hand_stream.json (p_belt unit 371: pickup belt 348 -> drop belt 362)
	var k348_1 := 348 * 8 + 1
	var k348_2 := 348 * 8 + 2
	var k362_1 := 362 * 8 + 1
	var k362_2 := 362 * 8 + 2
	var k284_1 := 284 * 8 + 1
	var k284_2 := 284 * 8 + 2
	var lm_rows := _flat([
		_straight_lm(348, 5, 252, 0),
		[k348_2, 1, 256, SPEED, 5 * 256 + 256, 252 * 256 + 192, 5 * 256 + 128, 252 * 256 + 192, 5 * 256, 252 * 256 + 192, 0, 0],
		_straight_lm(362, 5, 254, 0),
		[k362_2, 1, 256, SPEED, 5 * 256 + 256, 254 * 256 + 192, 5 * 256 + 128, 254 * 256 + 192, 5 * 256, 254 * 256 + 192, 0, 0],
		_straight_lm(284, 5, 206, 0),
		[k284_2, 1, 256, SPEED, 5 * 256 + 256, 206 * 256 + 192, 5 * 256 + 128, 206 * 256 + 192, 5 * 256, 206 * 256 + 192, 0, 0],
	])
	var sl_init := PackedInt64Array()
	sl_init.append_array(_sl(k348_1, 180, [[5001, 141, 180, 1], [5002, 141, 90, 1]]))
	sl_init.append_array(_sl(k348_2, 180, []))
	sl_init.append_array(_sl(k362_1, 180, []))
	sl_init.append_array(_sl(k362_2, 180, []))
	sl_init.append_array(_sl(k284_1, 180, []))
	sl_init.append_array(_sl(k284_2, 180, []))

	var protos := _MockProtos.new({
		10: _MockProto.new("fast-inserter"),
		11: _MockProto.new("bulk-inserter"),
	})
	var world_stub := _MockWorld.new({
		371: _MockEnt.new(10, 0, Vector2i(5 * 256 + 128, 253 * 256 + 128)),
		293: _MockEnt.new(11, 0, Vector2i(5 * 256 + 128, 205 * 256 + 128)),
	}, protos)
	var eprops_stub := {
		10: {"x": {"ip": [0.0, -1.0], "id": [0.0, 1.2], "mbs": 1}},
		11: {"x": {"ip": [0.0, -1.0], "id": [0.0, 1.2], "mbs": 2}},
	}

	var ad: RefCounted = BeltV2.new()
	ad.route([{"t": "bs", "k": 180, "lm": lm_rows, "sl": sl_init}])
	ad.wait_worker()
	var bi: Node = BeltItems.new()
	bi.set("_bridge_node_override", br)
	bi.set("_v2", ad)
	bi.set("world", world_stub)
	bi.set("eprops", eprops_stub)

	# 2a. JSON wire path: real hand_stream.json TAKE + SWING for unit 371 (unlearned first swing: belt 362, ticks 11 -> lands 193)
	var hsw_json_raw := {
		"t": "hsw", "k": 187, "part": 1, "parts": 1, "z": 1,
		"l": [
			2, 371, 182, 141, 1, 0, 6, 348, 0, 0, 0,
			-1, 0, 0, 0, 0, 0, 5, 14, 0, -1, 1,
		],
	}
	var parsed_json: Dictionary = WireDecode.parse_json_packet(JSON.stringify(hsw_json_raw))
	_check(bool(parsed_json.get("ok", false)), "JSON parse of real belt_sim_hand hsw packet ok")
	bi.handle(parsed_json["data"] as Dictionary)
	ad.route([{"t": "bs", "k": 183}])
	ad.wait_worker()
	_check(ad.eng.find_uid(5001) < 0 and ad.eng.find_uid(5002) >= 0,
		"default V2 ingests JSON hsw TAKE (unit 371 picks item 5001 on belt 348)")
	ad.route([{"t": "bs", "k": 193}])
	ad.wait_worker()
	var drop_193: PackedInt64Array = ad.eng.piece_items(k362_2)
	_check(drop_193.size() == 4 and int(drop_193[1]) == 141 and ad.eng.ledger_ok(),
		"default V2 ingests JSON hsw SWING and lands item=141 on drop lane k362_2 at tick 193: %s" % [drop_193])

	# 2b. Binary wire path: real hand_stream.json learned SWING at tick 206, ticks=8 -> lands tick 214 on lane 2 pos 112
	var hsw_bin_raw := {
		"t": "hsw", "k": 211, "part": 1, "parts": 1, "z": 1,
		"l": [
			2, 371, 206, 141, 1, 0, 6, 348, 0, 0, 0,
			-1, 0, 0, 0, 0, 0, 2, 14, 2, 112, 4,
		],
	}
	var hsw_bin_msg: Dictionary = _decode_wire_json(_encode_json_frame_datagram(hsw_bin_raw))
	bi.handle(hsw_bin_msg)
	ad.route([{"t": "bs", "k": 207}])
	ad.wait_worker()
	_check(ad.eng.find_uid(5002) < 0,
		"default V2 ingests binary-framed hsw TAKE (unit 371 picks item 5002 at tick 206)")
	ad.route([{"t": "bs", "k": 214}])
	ad.wait_worker()
	var drop_214: PackedInt64Array = ad.eng.piece_items(k362_2)
	var found_at_112 := false
	for idx in range(0, drop_214.size(), 4):
		if int(drop_214[idx + 1]) == 141 and int(drop_214[idx + 3]) == 112:
			found_at_112 = true
	_check(found_at_112 and ad.eng.ledger_ok(),
		"default V2 ingests binary-framed hsw SWING and lands item=141 on lane k362_2 at tick 214 pos 112: %s" % [drop_214])

	# 3. Blocked hand + late LANDED + sl reconciliation + partial/multi-stack hand
	var hsw_partial := {
		"t": "hsw", "k": 220, "z": 0,
		"l": [1, 293, 219, 141, 3, 0, 5, 284, 2, 120, 1],
	}
	bi.handle(hsw_partial)
	ad.route([{"t": "bs", "k": 233}])
	ad.wait_worker()
	var drop_partial: PackedInt64Array = ad.eng.piece_items(k284_2)
	_check(drop_partial.size() == 8 and int(drop_partial[2]) == 2 and int(drop_partial[6]) == 1 and ad.eng.ledger_ok(),
		"partial/multi-stack hand (count=3, mbs=2) lands stack 2 then stack 1 on k284_2: %s" % [drop_partial])

	var hsw_blk_land := {
		"t": "hsw", "k": 254, "z": 1,
		"l": [
			1, 293, 235, 141, 1, 0, 5, 284, 2, 120, 1,
			2, 0, 3, 0, 0, 0, 0, 0, -2, -120, -1,
		],
	}
	bi.handle(hsw_blk_land)
	ad.route([{"t": "bs", "k": 241}])
	ad.wait_worker()
	_check(ad.eng.piece_items(k284_2).size() == 8 and ad.eng.ledger_ok(),
		"blocked hand revokes unlanded swing without phantom on k284_2")
	bi.handle({"t": "hsw", "k": 254, "z": 0, "l": [4, 293, 248, 141, 1, 0, 12, 284, 0, 0, 0]})
	ad.route([{"t": "bs", "k": 248, "sl": _sl(k284_2, 248, [[8801, 141, 120, 1]])}])
	ad.wait_worker()
	_check(ad.eng.find_uid(8801) >= 0 and int(ad.eng.invariant_counts()[0]) == 0 and ad.eng.ledger_ok(),
		"late LANDED + sl lands authoritative item 8801 cleanly with 0 dups")

	# 4. Late pickup / ie handover: note_ie marks unit 371 live at tick 260, so stale hsw at <= 260 is skipped cleanly
	bi.handle({"t": "ie", "l": [2, 371, 260, 0, 0, 0, 0, 0, 0]})
	ad.route([{"t": "bs", "k": 261, "sl": _sl(k348_1, 261, [[5003, 141, 180, 1]])}])
	ad.wait_worker()
	bi.handle({"t": "hsw", "k": 262, "z": 0, "l": [2, 371, 259, 141, 1, 0, 6, 348, 0, 0, 0]})
	ad.route([{"t": "bs", "k": 262}])
	ad.wait_worker()
	_check(ad.eng.find_uid(5003) >= 0 and int(ad.hsw_stats().get("hsw_skipped", 0)) >= 1,
		"late pickup after ie_live skips stale hsw TAKE without double-taking 5003: %s" % [ad.hsw_stats()])

	# 5. Explicit --belt-verify-hand=off disables BOTH hello["hp"] and BeltItems.handle() ingestion
	Switches.set_test_args(PackedStringArray(["--belt-engine=v2", "--belt-verify-hand=off"]))
	BeltV2.read_flags(Switches.args())
	BeltItems.read_flags(Switches.args())
	br.set("capture", [])
	br.call("_send_hello")
	var h_off: Dictionary = JSON.parse_string(str((br.get("capture") as Array)[-1]))
	_check(not h_off.has("hp") and BeltItems.Job.verify_hand == false and bool(br.get("belt_verify_hand")) == false,
		"--belt-verify-hand=off omits hello.hp and disables Job.verify_hand")
	var sw_before := int(ad.hsw_stats().get("hsw_swings", 0))
	bi.handle({"t": "hsw", "k": 265, "z": 0, "l": [1, 371, 265, 141, 1, 0, 3, 362, 2, 112, 1]})
	ad.route([{"t": "bs", "k": 270}])
	ad.wait_worker()
	_check(int(ad.hsw_stats().get("hsw_swings", 0)) == sw_before,
		"--belt-verify-hand=off discards incoming hsw cleanly")

	# 6. Unsupported peer (welcome with hp=0 or pre-bs `bi`) disables hp and ingestion, reconnect restores when supported
	Switches.set_test_args(PackedStringArray(["--belt-engine=v2"]))
	BeltV2.read_flags(Switches.args())
	BeltItems.read_flags(Switches.args())
	br.call("_handle", {"t": "welcome", "r": 1, "v": 1, "k": 300, "hp": 0})
	br.set("capture", [])
	br.call("_send_hello")
	var h_unsup: Dictionary = JSON.parse_string(str((br.get("capture") as Array)[-1]))
	_check(not h_unsup.has("hp") and bool(br.get("belt_verify_hand")) == false,
		"unsupported peer (welcome hp=0) disables hello.hp: %s" % h_unsup)
	bi.handle({"t": "bi", "k": 301})
	_check(bool(bi.get("old_bridge_seen")) == true, "old pre-bs peer sets old_bridge_seen")
	var sw_unsup := int(ad.hsw_stats().get("hsw_swings", 0))
	bi.handle({"t": "hsw", "k": 302, "z": 0, "l": [1, 371, 302, 141, 1, 0, 3, 362, 2, 112, 1]})
	ad.wait_worker()
	_check(int(ad.hsw_stats().get("hsw_swings", 0)) == sw_unsup,
		"unsupported peer (old_bridge_seen) discards hsw")

	# Reconnect to supported peer + BeltItems.reset() restores hp=1 and hsw ingestion
	br.call("_clear_session_state")
	br.call("_handle", {"t": "welcome", "r": 1, "v": 1, "k": 310})
	br.set("capture", [])
	br.call("_send_hello")
	var h_reconn: Dictionary = JSON.parse_string(str((br.get("capture") as Array)[-1]))
	_check(int(h_reconn.get("hp", 0)) == 1 and bool(br.get("belt_verify_hand")) == true,
		"reconnect to supported peer restores hello.hp=1: %s" % h_reconn)
	bi.reset()
	var ad2: RefCounted = bi.get("_v2")
	ad2.route([{"t": "bs", "k": 310, "lm": lm_rows, "sl": _sl(k348_1, 310, [[5010, 141, 180, 1]])}])
	ad2.wait_worker()
	bi.handle({"t": "hsw", "k": 312, "z": 0, "l": [2, 371, 311, 141, 1, 0, 6, 348, 0, 0, 0, 1, 371, 311, 141, 1, 0, 4, 362, 2, 112, 4]})
	ad2.route([{"t": "bs", "k": 316}])
	ad2.wait_worker()
	_check(ad2.eng.find_uid(5010) < 0 and ad2.eng.piece_items(k362_2).size() == 4,
		"after reconnect + BeltItems.reset(), hsw pickup and landing resume cleanly without manual Job.verify_hand")

	# Live toggle OFF on Bridge + BeltItems survives reconnect, live toggle ON restores
	br.set("belt_verify_hand", false)
	BeltItems.set_live("verify_hand", false)
	bi.call("_take_live")
	br.call("_clear_session_state")
	br.call("_handle", {"t": "welcome", "r": 1, "v": 1, "k": 320})
	br.set("capture", [])
	br.call("_send_hello")
	var h_live_off: Dictionary = JSON.parse_string(str((br.get("capture") as Array)[-1]))
	_check(not h_live_off.has("hp") and BeltItems.Job.verify_hand == false,
		"live toggle OFF omits hello.hp even after reconnect on V2: %s" % h_live_off)
	br.set("belt_verify_hand", true)
	BeltItems.set_live("verify_hand", true)
	bi.call("_take_live")
	br.set("capture", [])
	br.call("_send_hello")
	var h_live_on: Dictionary = JSON.parse_string(str((br.get("capture") as Array)[-1]))
	_check(int(h_live_on.get("hp", 0)) == 1 and BeltItems.Job.verify_hand == true,
		"live toggle ON restores hello.hp=1 and Job.verify_hand: %s" % h_live_on)

	# 7. V1 fallback: --belt-engine=v1 omits hp and discards hsw; explicit --belt-verify-hand enables V1 hsw
	br.set("_belt_verify_hand_override", null)
	Switches.set_test_args(PackedStringArray(["--belt-engine=v1"]))
	BeltV2.read_flags(Switches.args())
	BeltItems.read_flags(Switches.args())
	br.set("capture", [])
	br.call("_send_hello")
	var h_v1_def: Dictionary = JSON.parse_string(str((br.get("capture") as Array)[-1]))
	_check(not h_v1_def.has("hp") and BeltItems.Job.verify_hand == false and bool(br.get("belt_verify_hand")) == false,
		"V1 fallback default omits hello.hp and disables Job.verify_hand: %s" % h_v1_def)
	var bi_v1: Node = BeltItems.new()
	bi_v1.set("_bridge_node_override", br)
	bi_v1.handle({"t": "hsw", "k": 10, "z": 0, "l": [1, 371, 10, 141, 1, 0, 3, 362, 2, 112, 1]})
	_check((bi_v1.get("_inbox") as Array).is_empty(),
		"V1 fallback default discards incoming hsw without queueing into _inbox")

	Switches.set_test_args(PackedStringArray(["--belt-engine=v1", "--belt-verify-hand"]))
	BeltV2.read_flags(Switches.args())
	BeltItems.read_flags(Switches.args())
	br.set("capture", [])
	br.call("_send_hello")
	var h_v1_on: Dictionary = JSON.parse_string(str((br.get("capture") as Array)[-1]))
	_check(int(h_v1_on.get("hp", 0)) == 1 and BeltItems.Job.verify_hand == true,
		"V1 with explicit --belt-verify-hand advertises hp=1 and enables Job.verify_hand: %s" % h_v1_on)
	bi_v1.handle({"t": "hsw", "k": 12, "z": 0, "l": [1, 371, 12, 141, 1, 0, 3, 362, 2, 112, 1]})
	_check((bi_v1.get("_inbox") as Array).size() == 1,
		"V1 with explicit --belt-verify-hand queues hsw into _inbox")

	bi_v1.free()
	bi.free()
	br.free()
	Switches.set_test_args(prev_args)
	Switches.reset_cache()
	BeltV2.read_flags(Switches.args())
	BeltItems.read_flags(Switches.args())


func _test_hsw_idle_flush_no_deadlock() -> void:
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-junctions=off", "--belt-v2-async=on"]))
	var ad: RefCounted = BeltV2.new()
	var k10 := 10 * 8 + 1
	var k11 := 11 * 8 + 1
	ad.route([{"t": "bs", "k": 100, "lm": _flat([_straight_lm(10, 3, 0, 0)]), "sl": _sl(k10, 100, [])}])
	ad.wait_worker()
	_check(bool(ad.eng.call("idle")), "hsw_idle_flush: worker settled to idle before hsw")
	ad.route_hsw({"t": "hsw", "k": 102, "z": 0, "l": [1, 371, 101, 141, 1, 0, 4, 10, 0, 112, 1]}, [[371, 0, 0, 0, 0, 1]])
	var t0 := Time.get_ticks_msec()
	var became_idle := false
	while Time.get_ticks_msec() - t0 < 1000:
		if bool(ad.eng.call("idle")):
			became_idle = true
			break
		OS.delay_msec(1)
	_check(became_idle, "hsw_idle_flush: hsw_batch on idle async worker flushes and returns to idle without wait()")
	# Now send a lane-changing bs update through route() + pump() and ensure _held drains without calling wait().
	ad.route([{"t": "bs", "k": 105, "lm": _flat([_straight_lm(10, 3, 0, 0), _straight_lm(11, 2, 0, k10)]), "sl": _sl(k11, 105, [])}])
	var t1 := Time.get_ticks_msec()
	var drained := false
	while Time.get_ticks_msec() - t1 < 1000:
		ad.pump()
		if (ad.get("_held") as Array).is_empty() and ad.has_v2(k11):
			drained = true
			break
		OS.delay_msec(1)
	_check(drained, "hsw_idle_flush: _held drains and lane-changing bs routes after hsw_batch")
	ad.wait_worker()


func _test_hsw_stack_spacing_and_revoke_fixes() -> void:
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-junctions=off", "--belt-v2-async=off", "--belt-v2-ie=all"]))
	var ad: RefCounted = BeltV2.new()
	var k10 := 10 * 8 + 1
	var k11 := 11 * 8 + 1
	var lm := _flat([
		_straight_lm(10, 3, 0, 0, 32),   # blue speed=32 -> slot_ticks = max(1, ceil(64/32)) = 2
		_straight_lm(11, 5, 0, 0, 8),    # yellow speed=8 -> slot_ticks = max(1, ceil(64/8)) = 8
	])
	ad.route([{"t": "bs", "k": 100, "lm": lm, "sl": PackedInt64Array(Array(_sl(k10, 100, [])) + Array(_sl(k11, 100, [])))}])
	ad.wait_worker()

	# 1. hsw.bs supplies belt_stack for a far stack-inserter (unit 701, belt 10) without set_inserter / world.entities.
	ad.route_hsw({
		"t": "hsw", "k": 105, "z": 0,
		"bs": [701, 4],
		"l": [1, 701, 102, 141, 8, 0, 3, 10, 1, 128, 1],
	}, [])
	ad.route([{"t": "bs", "k": 107}])
	ad.wait_worker()
	var drops_105: PackedInt64Array = ad.eng.piece_items(k10)
	var max_stack := 0
	var total_count := 0
	for i in range(0, drops_105.size(), 4):
		var st := int(drops_105[i + 2])
		max_stack = maxi(max_stack, st)
		total_count += st
	_check(max_stack == 4 and total_count == 8 and ad.eng.ledger_ok(),
		"hsw.bs sets stack=4 cap for far stack-inserter without set_inserter: items=%s" % [drops_105])

	# 2. Consecutive SWINGs on bulk-inserter (unit 702, yellow belt 11) keep already-landed items when at_tick > prev.land_tick.
	ad.route_hsw({
		"t": "hsw", "k": 108, "z": 0,
		"l": [1, 702, 106, 141, 4, 0, 2, 11, 1, 192, 1],
	}, [])
	ad.route([{"t": "bs", "k": 120}])  # well past land_tick=108 + 1*8 = 116 -> first 2 items already landed
	ad.wait_worker()
	var before_sw2: PackedInt64Array = ad.eng.piece_items(k11)
	ad.route_hsw({
		"t": "hsw", "k": 132, "z": 0,
		"l": [1, 702, 130, 141, 4, 0, 2, 11, 1, 192, 1],
	}, [])
	ad.route([{"t": "bs", "k": 132}])
	ad.wait_worker()
	var after_sw2: PackedInt64Array = ad.eng.piece_items(k11)
	_check(before_sw2.size() == 8 and after_sw2.size() >= 12 and ad.eng.ledger_ok(),
		"consecutive bulk SWING at_tick > prev.land_tick keeps already-landed items from swing 1 (%s -> %s)" % [before_sw2, after_sw2])

	# 3. Yellow belt (speed=8) 12-item bulk swing spaces drops at slot_ticks=8 (land_tick + k * 8).
	var k12 := 12 * 8 + 1
	ad.route([{"t": "bs", "k": 200, "lm": _flat([_straight_lm(12, 7, 0, 0, 8)]), "sl": _sl(k12, 200, [])}])
	ad.route_hsw({
		"t": "hsw", "k": 205, "z": 0,
		"l": [1, 703, 203, 141, 12, 0, 2, 12, 1, 200, 1],
	}, [])
	ad.route([{"t": "bs", "k": 205}])   # only 1st drop (t=205) should have landed so far (2nd is t=213)
	ad.wait_worker()
	var at_205: PackedInt64Array = ad.eng.piece_items(k12)
	ad.route([{"t": "bs", "k": 213}])   # 2nd drop lands at 205 + 8 = 213
	ad.wait_worker()
	var at_213: PackedInt64Array = ad.eng.piece_items(k12)
	_check(at_205.size() == 4 and at_213.size() == 8 and ad.eng.ledger_ok(),
		"yellow belt speed=8 bulk drops use slot_ticks=8 spacing (t=205 n=%d, t=213 n=%d)" % [at_205.size() / 4, at_213.size() / 4])

	# 4. route_ie / EV_PUT upgrades item.stack (1 -> 4) on an existing UID.
	ad.route_ie({"t": "ie", "l": [6, 704, 214, k12, 64, 99001, 141, 1, 12]})
	ad.route([{"t": "bs", "k": 215}])
	ad.wait_worker()
	ad.route_ie({"t": "ie", "l": [6, 704, 216, k12, 64, 99001, 141, 4, 12]})
	ad.route([{"t": "bs", "k": 217}])
	ad.wait_worker()
	var at_217: PackedInt64Array = ad.eng.piece_items(k12)
	var uid_stack := 0
	for i in range(0, at_217.size(), 4):
		if int(at_217[i]) == 99001:
			uid_stack = int(at_217[i + 2])
	_check(uid_stack == 4 and ad.eng.ledger_ok(),
		"route_ie + EV_PUT upgrades existing uid=99001 stack 1 -> 4 (got %d, items=%s)" % [uid_stack, at_217])


func _test_temp_uid_disjoint_from_hsw() -> void:
	const PROV_BIT := 1 << 51
	const DRILL_BIT := 1 << 50
	const HSW_BIT := 1 << 49
	const ZDROP_BIT := 1 << 48
	const PROV_TEMP_MASK := PROV_BIT | DRILL_BIT | HSW_BIT
	const PROV_HSW_MASK := PROV_BIT | HSW_BIT
	const MAX_EXACT := 1 << 52

	# 1. Trigger real temp_uid() generation via shift-front fill (bus_fix 8|32|256|512).
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e.call("set_window", 32)
	var pieces := PackedInt64Array([
		901, 256, 8, -1, 0, 0,
		902, 256, 8, 901, 0, 0,
	])
	e.call("build", pieces, PackedInt64Array([
		901, 0, 11, 7, 1,
		901, 64, 12, 7, 1,
		901, 128, 13, 7, 1,
		901, 192, 14, 7, 1,
	]), 100)
	e.call("set_bus_fix", 8 | 32 | 256 | 512)
	e.call("step_to", 110)
	e.call("observe", PackedInt64Array([0, 902, 110, 2, 13, 7, 0, 1, 14, 7, 64, 1]), 110)
	var filled: PackedInt64Array = e.call("piece_items", 901)
	_check(filled.size() == 16 and int(filled[0]) == 11 and int(filled[4]) == 12,
		"temp_uid test: shift-front fill produced 2 temp_uid items on 901: %s" % [filled])
	var t_uid0: int = int(filled[8])
	var t_uid1: int = int(filled[12])
	for tu: int in [t_uid0, t_uid1]:
		_check((tu & PROV_BIT) != 0 and tu < MAX_EXACT,
			"temp_uid %d is provisional (bit 51) and < 2^52" % tu)
		_check((tu & PROV_TEMP_MASK) == PROV_TEMP_MASK,
			"temp_uid %d carries disjoint PROV_TEMP tag bits (51|50|49)" % tu)
		# Disjoint from PROV_HSW (bit51|49, bit50=0), PROV_DRILL (bit51|50, bits 49..46=0),
		# PROV_ZDROP (bit51|48, bit50=0), and fill_loaders (bit51, bit50=0).
		_check((tu & PROV_HSW_MASK) == PROV_HSW_MASK and (tu & DRILL_BIT) != 0,
			"temp_uid %d cannot collide with PROV_HSW or fill_loaders (bit50=1)" % tu)
		_check((tu & ZDROP_BIT) == 0,
			"temp_uid %d keeps bit 48 clear" % tu)
		_check((tu & (15 << 46)) != 0,
			"temp_uid %d cannot collide with PROV_DRILL (bits 49..46 non-zero)" % tu)
	_check(t_uid0 != t_uid1, "temp_uid counter advances strictly (%d vs %d)" % [t_uid0, t_uid1])

	# 2. Trigger real PROV_HSW generation via route_hsw on a fresh adapter and verify disjointness.
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-junctions=off", "--belt-v2-async=off"]))
	var ad: RefCounted = BeltV2.new()
	var k10 := 10 * 8 + 1
	ad.route([{"t": "bs", "k": 100, "lm": _flat([_straight_lm(10, 3, 0, 0, 8)]), "sl": _sl(k10, 100, [])}])
	ad.route_hsw({"t": "hsw", "k": 105, "z": 0, "l": [1, 801, 103, 141, 1, 0, 2, 10, 0, 128, 1]}, [])
	ad.route([{"t": "bs", "k": 105}])
	ad.wait_worker()
	var hsw_items: PackedInt64Array = ad.eng.piece_items(k10)
	_check(hsw_items.size() == 4, "temp_uid test: route_hsw landed 1 PROV_HSW item on k10: %s" % [hsw_items])
	if hsw_items.size() == 4:
		var h_uid: int = int(hsw_items[0])
		_check((h_uid & PROV_BIT) != 0 and (h_uid & HSW_BIT) != 0 and (h_uid & DRILL_BIT) == 0,
			"PROV_HSW uid %d has bit51|49 and bit50=0" % h_uid)
		_check((h_uid & PROV_TEMP_MASK) != (t_uid0 & PROV_TEMP_MASK) and h_uid != t_uid0 and h_uid != t_uid1,
			"PROV_HSW uid %d is strictly disjoint from temp_uid (%d, %d)" % [h_uid, t_uid0, t_uid1])
		_check(bool(e.call("ledger_ok")) and bool(ad.eng.ledger_ok()),
			"temp_uid/PROV_HSW test ledgers clean")


func _test_obs_hrun_prescan_no_truncate() -> void:
	const OBS_READ := 0
	const OBS_ROW := 4
	const OBS_HELD := 5
	const OBS_HRUN := 8
	const IN0 := 9101
	const IN1 := 9102
	const OUT0 := 9103
	const OUT1 := 9104
	const GID := 9101

	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e.call("set_window", 32)
	e.call("set_hints", true)
	e.call("set_det_split", false)
	e.call("set_calls_log", true)
	var pieces := PackedInt64Array([
		IN0, 256, 8, -1, 4, 3,
		IN1, 256, 8, -1, 4, 3,
		OUT0, 256, 8, -1, 0, 3,
		OUT1, 256, 8, -1, 0, 3,
	])
	e.call("build", pieces, PackedInt64Array([IN0, 180, 21, 7, 1]), 100)
	e.call("set_junctions", PackedInt64Array([1, 100, 0, IN0, IN1, OUT0, OUT1, -1, -1, 0, 0]))
	e.call("step_to", 110)

	# Prime last_in_read[IN0] with a real OBS_READ at tick 110.
	var its: PackedInt64Array = e.call("piece_items", IN0)
	_check(its.size() == 4, "hrun prescan: IN0 holds 1 item at tick 110: %s" % [its])
	if its.size() < 4:
		return
	var pos0: int = int(its[3])
	e.call("observe", PackedInt64Array([OBS_READ, IN0, 110, 1, 21, 7, pos0, 1]), 110)
	e.call("take_calls_log")

	# Send OBS_HRUN followed by OBS_HELD and OBS_ROW in ONE flat observe() buffer.
	# Before the fix, Wire::observe() pre-scan hit `else break;` on OBS_HRUN and dropped OBS_HELD/OBS_ROW!
	var flat := PackedInt64Array([
		OBS_HRUN, GID, 140, 0, 7, 1, 21, pos0, pos0, 1, IN0,
		OBS_HELD, IN0, 140,
		OBS_ROW, 100 * 2 + 0, 140, 130, 21, 0,
	])
	var res: PackedInt64Array = e.call("observe", flat, 140)
	var st: Dictionary = e.call("wire_stats")
	var types := []
	for i in range(0, res.size(), 5):
		types.append(int(res[i]))
	_check(int(st.get("replayed_sh", 0)) == 1,
		"hrun prescan: OBS_HRUN before OBS_HELD did not truncate pre-scan (replayed_sh=%s, st=%s)" % [st.get("replayed_sh"), st])
	_check(types.has(OBS_HRUN) and types.has(OBS_HELD) and types.has(OBS_ROW),
		"hrun prescan: observe returned HRUN, HELD, and ROW outcomes (types=%s, res=%s)" % [types, res])

	# Verify malformed OBS_HRUN (n_keys = 0) before OBS_HELD safely breaks instead of reading garbage.
	var bad_flat := PackedInt64Array([
		OBS_HRUN, GID, 145, 0, 7, 1, 21, pos0, pos0, 0,
		OBS_HELD, IN0, 145,
	])
	var bad_res: PackedInt64Array = e.call("observe", bad_flat, 145)
	var st_bad: Dictionary = e.call("wire_stats")
	_check(int(st_bad.get("replayed_sh", 0)) == 1 and bad_res.is_empty(),
		"hrun prescan: malformed OBS_HRUN (n=0) safely stops pre-scan and observe_impl (replayed_sh=%s, bad_res=%s)" % [st_bad.get("replayed_sh"), bad_res])
	_check(bool(e.call("ledger_ok")), "hrun prescan: ledger ok")
