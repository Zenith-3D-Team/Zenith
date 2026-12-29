extends SceneTree
## BridgeQueueNative (C++, client/native/belt_sim) tests: classification/priority/delta_chunk parity
## against BridgeScript constants, _coalesce_skips parity against GDScript reference logic (including
## barriers, reliable messages, incomplete multi-part ticks, >64 parts, by_kind vs full), and benchmarks.
##   godot --headless --audio-driver Dummy --path client -s res://tests/bridge_queue_native_test.gd

const BridgeScript := preload("res://scripts/net/bridge.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

var fails := 0
var checked := 0


func _check(cond: bool, what: String) -> void:
	checked += 1
	if not cond:
		fails += 1
		if fails <= 24:
			print("FAIL: ", what)


func _initialize() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_exists("BridgeQueueNative"):
		print("bridge_queue_native_test: BridgeQueueNative not loaded, skipped")
		quit(0)
		return
	var qnat: RefCounted = ClassDB.instantiate("BridgeQueueNative")
	_test_constants_and_classification(qnat)
	_test_delta_chunk(qnat)
	_test_coalesce_parity(qnat)
	_bench_queue(qnat)
	print("bridge_queue_native_test: %d checked, %d failures" % [checked, fails])
	quit(1 if fails > 0 else 0)


func _test_constants_and_classification(qnat: RefCounted) -> void:
	# Priority commands parity
	for cmd: String in BridgeScript.PRIORITY_COMMANDS:
		_check(bool(qnat.is_priority_command(cmd)), "is_priority_command(%s) == true" % cmd)
	for non_prio: String in ["", "hello", "map", "lod_sub", "resync", "bye", "budget", "altc", "rate"]:
		_check(not bool(qnat.is_priority_command(non_prio)), "is_priority_command(%s) == false" % non_prio)

	# Message types & flags parity
	var all_types := [
		"me", "gui", "slots", "inv", "qb", "cq", "mnd", "pku", "msg", "shot", "guns", "bp_ok",
		"clip", "eq", "hist", "craftable", "cmdr", "spks", "ie", "mv", "rb", "pj", "afx", "hp",
		"al", "sky", "ih", "gi", "en", "add", "upd", "del", "welcome", "ready", "surface",
		"bs", "hsw", "chunk", "ents", "lod", "dg", "unknown_type"
	]
	for t: String in all_types:
		for has_r in [false, true]:
			var m := {"t": t}
			if has_r:
				m["r"] = 5
			var cls := int(qnat.classify_message(m))
			var wk := cls & BridgeScript.QN_WK_MASK
			var lane := (cls & BridgeScript.QN_LANE_MASK) >> BridgeScript.QN_LANE_SHIFT
			var want_wk := BridgeScript.WK_PLAIN
			if BridgeScript.PRIO_BARRIERS.has(t):
				want_wk = BridgeScript.WK_BARRIER
			elif not has_r and (BridgeScript.SINGLE_SNAPSHOT_MESSAGES.has(t) or BridgeScript.MULTI_SNAPSHOT_MESSAGES.has(t)):
				want_wk = BridgeScript.WK_SNAPSHOT
			_check(wk == want_wk and int(qnat.waiting_kind(m)) == want_wk,
				"waiting_kind(%s, r=%s) == %d" % [t, str(has_r), want_wk])

			var want_lane := BridgeScript.QN_LANE_BULK
			if BridgeScript.ME_MESSAGES.has(t):
				want_lane = BridgeScript.QN_LANE_ME
			elif BridgeScript.PRIO_MESSAGES.has(t):
				want_lane = BridgeScript.QN_LANE_PRIO
			elif BridgeScript.CHUNK_DELTA_MESSAGES.has(t):
				want_lane = BridgeScript.QN_LANE_CHUNK_DELTA
			elif BridgeScript.LIVE_FAST_MESSAGES.has(t):
				want_lane = BridgeScript.QN_LANE_LIVE
			elif t == "lod":
				want_lane = BridgeScript.QN_LANE_LOD
			elif BridgeScript.BELT_MESSAGES.has(t):
				want_lane = BridgeScript.QN_LANE_BELT
			_check(lane == want_lane, "lane(%s) == %d" % [t, want_lane])

			_check(((cls & BridgeScript.QN_FLAG_IS_DICT) != 0), "FLAG_IS_DICT set")
			_check(((cls & BridgeScript.QN_FLAG_HAS_R) != 0) == has_r, "FLAG_HAS_R matches")
			_check(((cls & BridgeScript.QN_FLAG_PRIO_BARRIER) != 0) == BridgeScript.PRIO_BARRIERS.has(t), "FLAG_PRIO_BARRIER matches")
			_check(((cls & BridgeScript.QN_FLAG_BELT_BARRIER) != 0) == BridgeScript.BELT_BARRIERS.has(t), "FLAG_BELT_BARRIER matches")
			_check(((cls & BridgeScript.QN_FLAG_CHUNK_OR_ENTS) != 0) == (t == "chunk" or t == "ents"), "FLAG_CHUNK_OR_ENTS matches")
			_check(((cls & BridgeScript.QN_FLAG_IS_IE) != 0) == (t == "ie"), "FLAG_IS_IE matches")
			_check(((cls & BridgeScript.QN_FLAG_IS_DG) != 0) == (t == "dg"), "FLAG_IS_DG matches")

	# Non-dictionary & classify_batch parity
	var batch: Array = [{"t": "me"}, "raw_string", {"t": "bs", "r": 1}, {"t": "mv", "k": 5}]
	var bcls: PackedInt32Array = qnat.classify_batch(batch)
	_check(bcls.size() == 4 and bcls[1] == 0, "classify_batch handles non-Dictionary entry")
	for i in batch.size():
		_check(bcls[i] == int(qnat.classify_message(batch[i])), "classify_batch[%d] matches classify_message" % i)


func _test_delta_chunk(qnat: RefCounted) -> void:
	var cases := [
		{"t": "del", "x": 128, "y": -1},
		{"t": "del", "x": 8192, "y": -8193},
		{"t": "del"},
		{"t": "add", "e": [1, 2, 0, 8192, 0]},
		{"t": "upd", "e": [1, 2, -256, -8192, 0]},
		{"t": "add", "e": [1, 2]},
	]
	for m: Dictionary in cases:
		var t := str(m.get("t", ""))
		var ref_v: Variant = _ref_delta_chunk(m, t)
		var nat_v: Variant = qnat.delta_chunk(m)
		_check(ref_v == nat_v, "delta_chunk parity for %s (%s vs %s)" % [str(m), str(ref_v), str(nat_v)])


static func _int_or(v: Variant, default: int) -> int:
	if v is int:
		return v
	if v is float and is_finite(v) and absf(v) < 9.0e18:
		return int(v)
	return default


static func _ref_delta_chunk(msg: Dictionary, t: String) -> Variant:
	if t == "del":
		if msg.has("x") and msg.has("y"):
			return Vector2i(floori(float(_int_or(msg["x"], 0)) / 256.0 / 32.0), floori(float(_int_or(msg["y"], 0)) / 256.0 / 32.0))
		return null
	var e: Variant = msg.get("e")
	if e is Array:
		var arr: Array = e
		if arr.size() >= 4:
			return Vector2i(floori(float(_int_or(arr[2], 0)) / 256.0 / 32.0), floori(float(_int_or(arr[3], 0)) / 256.0 / 32.0))
	return null


func _ref_coalesce_skips(queue: Array, from_idx: int, stop_at_barrier: bool) -> Dictionary:
	var skips := {}
	if queue.size() - from_idx <= 1:
		return skips
	var single_last := {}
	var multi_ticks := {}
	for i in range(maxi(0, from_idx), queue.size()):
		var item: Variant = queue[i]
		if not (item is Dictionary):
			continue
		var msg: Dictionary = item
		var t := str(msg.get("t", ""))
		if stop_at_barrier and BridgeScript.PRIO_BARRIERS.has(t):
			break
		if msg.has("r"):
			continue
		if BridgeScript.SINGLE_SNAPSHOT_MESSAGES.has(t):
			single_last[t] = i
		elif BridgeScript.MULTI_SNAPSHOT_MESSAGES.has(t):
			var k := _int_or(msg.get("k"), -1)
			if k < 0:
				continue
			var part := _int_or(msg.get("part"), 1)
			var parts := maxi(1, _int_or(msg.get("parts"), 1))
			if not multi_ticks.has(t):
				multi_ticks[t] = {}
			var by_tick: Dictionary = multi_ticks[t]
			if not by_tick.has(k):
				by_tick[k] = {"parts": parts, "seen": {}}
			var entry: Dictionary = by_tick[k]
			entry["parts"] = maxi(int(entry["parts"]), parts)
			(entry["seen"] as Dictionary)[part] = true
	var multi_best := {}
	for t_key in multi_ticks:
		var t_str := str(t_key)
		var by_tick: Dictionary = multi_ticks[t_str]
		var best_k := -1
		for k_val in by_tick:
			var k_int := int(k_val)
			var entry: Dictionary = by_tick[k_int]
			if int(entry["parts"]) <= 1 or (entry["seen"] as Dictionary).size() >= int(entry["parts"]):
				if k_int > best_k:
					best_k = k_int
		if best_k >= 0:
			multi_best[t_str] = best_k
	if single_last.is_empty() and multi_best.is_empty():
		return skips
	for i in range(maxi(0, from_idx), queue.size()):
		var item: Variant = queue[i]
		if not (item is Dictionary):
			continue
		var msg: Dictionary = item
		var t := str(msg.get("t", ""))
		if stop_at_barrier and BridgeScript.PRIO_BARRIERS.has(t):
			break
		if msg.has("r"):
			continue
		if single_last.has(t):
			if i < int(single_last[t]):
				skips[i] = true
		elif multi_best.has(t):
			var k := _int_or(msg.get("k"), -1)
			if k >= 0 and k < int(multi_best[t]):
				skips[i] = true
	return skips


func _build_mixed_queue(n_reliable: int, n_snaps: int) -> Array:
	var q: Array = []
	var every := maxi(1, n_reliable / maxi(1, n_snaps))
	var tick := 100
	for i in n_reliable:
		if i == n_reliable / 3:
			q.append("non_dict_noise")
		if i == (n_reliable * 2) / 3:
			q.append({"t": "surface", "r": i + 1, "k": tick})
		q.append({"t": "al", "r": i + 1, "k": tick})
		if i % every == 0:
			tick += 1
			var w := (i / every) % 5
			if w == 0:
				q.append({"t": "al", "k": tick})
			elif w == 1:
				q.append({"t": "sky", "k": tick})
			elif w == 2:
				q.append({"t": "ih", "k": tick, "part": 1, "parts": 2})
				q.append({"t": "ih", "k": tick, "part": 2, "parts": 2})
			elif w == 3:
				# Duplicate part 1 must NOT count as 2 distinct parts!
				q.append({"t": "mv", "k": tick, "part": 1, "parts": 2})
				q.append({"t": "mv", "k": tick, "part": 1, "parts": 2})
			else:
				q.append({"t": "cq", "k": tick})
	return q


func _test_coalesce_parity(qnat: RefCounted) -> void:
	var q := _build_mixed_queue(300, 60)
	# Also test >64 parts fallback for multi-part snapshot
	for p in range(1, 71):
		q.append({"t": "en", "k": 5000, "part": p, "parts": 70})
	for p in range(1, 71):
		q.append({"t": "en", "k": 5001, "part": p, "parts": 70})
	q.append({"t": "en", "k": 5002, "part": 1, "parts": 70}) # incomplete newest

	var wk := PackedByteArray()
	for item: Variant in q:
		wk.append(int(qnat.waiting_kind(item)))

	for stop_at_barrier in [true, false]:
		for from_idx in [0, 11, q.size() / 2, q.size() - 1, q.size() + 5]:
			var ref: Dictionary = _ref_coalesce_skips(q, from_idx, stop_at_barrier)
			var nat_full: Dictionary = qnat.coalesce_skips(q, from_idx, stop_at_barrier)
			var nat_kind: Dictionary = qnat.coalesce_skips(q, from_idx, stop_at_barrier, wk)
			_check(nat_full == ref, "coalesce_skips(full) == ref (from=%d, bar=%s): %d vs %d" % [from_idx, str(stop_at_barrier), nat_full.size(), ref.size()])
			_check(nat_kind == ref, "coalesce_skips(by_kind) == ref (from=%d, bar=%s): %d vs %d" % [from_idx, str(stop_at_barrier), nat_kind.size(), ref.size()])

	_check(qnat.coalesce_skips([], 0, true).is_empty(), "empty queue -> {}")
	_check(qnat.coalesce_skips([{"t": "al", "k": 1}], 0, true).is_empty(), "1-element queue -> {}")


func _bench_queue(qnat: RefCounted) -> void:
	var q := _build_mixed_queue(4000, 400)
	var wk := PackedByteArray()
	for item: Variant in q:
		wk.append(int(qnat.waiting_kind(item)))

	var t0 := Time.get_ticks_usec()
	for _r in 10:
		_ref_coalesce_skips(q, 0, true)
	var t_gd := (Time.get_ticks_usec() - t0) / 10

	var t1 := Time.get_ticks_usec()
	for _r in 10:
		qnat.coalesce_skips(q, 0, true)
	var t_nat_full := (Time.get_ticks_usec() - t1) / 10

	var t2 := Time.get_ticks_usec()
	for _r in 10:
		qnat.coalesce_skips(q, 0, true, wk)
	var t_nat_kind := (Time.get_ticks_usec() - t2) / 10

	print("coalesce_skips (%d msgs): gd %d us | native full %d us (%.2fx) | native by_kind %d us (%.2fx)" % [
		q.size(), t_gd, t_nat_full, float(t_gd) / maxf(1.0, float(t_nat_full)),
		t_nat_kind, float(t_gd) / maxf(1.0, float(t_nat_kind))])

	var t3 := Time.get_ticks_usec()
	for _r in 10:
		qnat.classify_batch(q)
	var t_cls := (Time.get_ticks_usec() - t3) / 10
	print("classify_batch (%d msgs): %d us" % [q.size(), t_cls])
