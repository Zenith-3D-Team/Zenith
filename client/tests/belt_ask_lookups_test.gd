extends SceneTree
## A round of asks (belt_v2_adapter.gd _collect_asks) looks each lane up once, and what is asked for is what it was: the
## answers of 400 rounds from a fixed seed are added up and held against the number they gave before. The same for rounds
## with the bridge's answers between them (_clear_inflight_from_parts), as the script gave before it went into C++
## (belt_asks_native.h).
##   godot --headless --audio-driver Dummy --path client -s res://tests/belt_ask_lookups_test.gd

const BeltV2 := preload("res://scripts/world/belt_v2_adapter.gd")
const TestEnv := preload("res://tests/test_env.gd")
const ROUNDS_HASH := 1400352985
const ANSWERED_HASH := 3440950690

var _fails := 0
var _passes := 0


## The lanes' table, counting who is looked up.
class CountingLanes extends RefCounted:
	var lanes := {}
	var looked := {}
	var looks := 0

	func has_v2(key: int) -> bool:
		looks += 1
		looked[key] = true
		return lanes.has(key)

	func lane_point(key: int, _pos: float) -> Vector2:
		return Vector2(float(key % 40), 1.0)


class AskingEngine extends RefCounted:
	var leveled := PackedInt64Array()
	var plain := PackedInt64Array()

	func take_wire_asks_leveled() -> PackedInt64Array:
		return leveled

	func take_wire_asks() -> PackedInt64Array:
		return plain


func _check(ok: bool, what: String) -> void:
	if ok:
		_passes += 1
	else:
		_fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	TestEnv.isolate("belt-ask-lookups-test")
	await process_frame
	BeltV2.det_split = true
	BeltV2.fullread_ask_suppress = true
	BeltV2.asks_each_job = true
	var ad: RefCounted = BeltV2.new()
	var lanes := CountingLanes.new()
	var eng := AskingEngine.new()
	ad._rt = lanes
	ad.eng = eng
	ad._jn = true
	ad.ask_view = Rect2(0, 0, 30, 10)
	var rng := RandomNumberGenerator.new()
	rng.seed = 34
	for k in range(1, 400):
		if rng.randf() < 0.8:
			lanes.lanes[k] = true
	var sum := 0
	var most := 0.0
	var asked := 0
	for r in 400:
		ad.newest = 100 + r * 6
		ad.asks = _some(rng, 6, 1)
		eng.leveled = _some(rng, 90, 2)
		eng.plain = _some(rng, 20, 1)
		if r % 37 == 0:
			ad._bump_ask_topo()
		if r % 5 == 0:
			ad._reask[rng.randi_range(1, 400)] = ad.newest + rng.randi_range(-6, 20)
		if r % 11 == 0:
			lanes.lanes.erase(rng.randi_range(1, 400))
		lanes.looks = 0
		lanes.looked.clear()
		var got: Dictionary = ad.take_asks_leveled()
		asked += (got["l"] as PackedInt64Array).size()
		sum = hash([sum, got["l"], got["lv"], ad._inflight_asks, ad.reask_sent])
		most = maxf(most, float(lanes.looks) / maxi(1, lanes.looked.size()))
	print("asked %d, rounds hash %d, at most %.2f looks a lane" % [asked, sum, most])
	_check(asked > 1000, "the rounds ask for lanes")
	_check(sum == ROUNDS_HASH, "the same asks in the same order as before (%d)" % sum)
	_check(most <= 1.25, "about one look a lane a round (%.2f)" % most)
	_answered(ad, eng)
	_odd_counts(ad, eng)
	_check("BeltAsksNative" in BeltV2.NATIVE_NEEDS and BeltV2.missing_native() == "" and BeltV2.missing_native(["BeltLinesNative", "NoSuchNative"]) == "NoSuchNative",
		"v2 runs only with a library that has the asks")
	print("BELT_ASK_LOOKUPS_TEST: %d passed, %d failed" % [_passes, _fails])
	TestEnv.clean()
	quit(1 if _fails > 0 else 0)


func _answered(ad: RefCounted, eng: AskingEngine) -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 35
	var sum := 0
	var gone := 0
	var noted := 0
	for r in 600:
		BeltV2.pc_escalate = r < 300
		ad.newest = 5000 + r * 6
		ad.asks = _some(rng, 6, 1)
		eng.leveled = _some(rng, 90, 2)
		eng.plain = _some(rng, 20, 1)
		ad.take_asks_leveled()
		var before: int = ad._inflight_asks.size()
		ad._clear_inflight_from_parts(_answers(rng, ad.newest))
		gone += before - ad._inflight_asks.size()
		for key: int in ad._inflight_asks:
			noted += int((ad._inflight_asks[key] as Dictionary).has("pc_tick"))
		sum = hash([sum, ad._inflight_asks])
	BeltV2.pc_escalate = true
	print("answered %d, noted %d, answers hash %d" % [gone, noted, sum])
	_check(gone > 1000 and noted > 100, "the answers take lanes out, and counts are noted")
	_check(sum == ANSWERED_HASH, "the same lanes answered and noted as before (%d)" % sum)


## A read whose number of items can't be true (a broken packet): it answers nothing, and nothing is asked for it.
func _odd_counts(ad: RefCounted, eng: AskingEngine) -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 36
	eng.leveled = _some(rng, 90, 2)
	ad.take_asks_leveled()
	var before: Dictionary = ad._inflight_asks.duplicate(true)
	for count: int in [-1, -9223372036854775807, 1 << 62, 1 << 61, 9223372036854775807, 2]:
		var parts: Array = []
		for key: int in before:
			parts.append({"t": "bs", "k": ad.newest, "sl": PackedInt64Array([key, ad.newest + 9, count, 0, 0, 0])})
			parts.append({"t": "bs", "k": ad.newest, "gr": PackedInt64Array([7, ad.newest + 9, 0, 0, key, count, 0, 0, 0])})
		ad._clear_inflight_from_parts(parts)
		_check(before.size() > 10 and ad._inflight_asks == before, "a read said to hold %d items answers nothing" % count)
	eng.leveled = PackedInt64Array()
	eng.plain = PackedInt64Array()
	ad.asks = PackedInt64Array()
	_check((ad.take_asks_leveled()["l"] as PackedInt64Array).is_empty(), "nothing is asked for them")


## An update's messages: reads (`sl`, `gr`), counts (`pc`, `pu`) and lanes gone (`dl`), some on ticks before the asks,
## as packed numbers or, from an older bridge, as lists; now and then one that ends too early.
func _answers(rng: RandomNumberGenerator, now: int) -> Array:
	var parts: Array = []
	for m in rng.randi_range(0, 3):
		var msg := {"t": "bs", "k": now}
		for name: String in ["sl", "gr", "pc", "pu", "dl"]:
			if rng.randf() < 0.3:
				continue
			var list := PackedInt64Array()
			for i in rng.randi_range(0, 12):
				var key := rng.randi_range(1, 400)
				var tick := now + rng.randi_range(-8, 4)
				var items := rng.randi_range(0, 4)
				match name:
					"sl":
						list.append_array(PackedInt64Array([key, tick, items]))
					"gr":
						list.append_array(PackedInt64Array([7, tick, 0, 0, key, items]))
					"pc":
						list.append_array(PackedInt64Array([key, tick, 3, 0, 9]))
					"pu":
						list.append_array(PackedInt64Array([key, 1, 2]))
					"dl":
						if i < 2:
							list.append(key)
				if name == "sl" or name == "gr":
					for x in items * 4:
						list.append(rng.randi_range(0, 255))
			if rng.randf() < 0.1:
				list.resize(maxi(0, list.size() - 1))
			msg[name] = list if rng.randf() < 0.7 else Array(list)
		parts.append(msg)
	return parts


func _some(rng: RandomNumberGenerator, n: int, step: int) -> PackedInt64Array:
	var out := PackedInt64Array()
	for i in rng.randi_range(0, n):
		out.append(rng.randi_range(-1, 400))
		if step == 2:
			out.append(rng.randi_range(1, 5))
	return out
