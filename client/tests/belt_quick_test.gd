extends "res://tests/belt_v2_fixture_test.gd"
## The client half of tools/quick_belts.py: belt_v2_fixture_test.gd's run (its arguments), and what an eye would miss in it.
## At every EVERY'th scored tick, on every recorded lane Belt v2 draws: a game item with no engine item within NEAR of its place is
## missing, an engine item with no game item so near is extra. Items nearer than NEAR to a lane's end are left out (theirs may be the
## next lane's). Two or more missing in a row on a lane: a hole. One line at the end, "QUICK {json}": all counted, no list cut short.

const EVERY := 2
const KINDS_EVERY := 20  # ticks
const NEAR := 40  # 1/256 tile; items lie 64 apart

var q := {"ticks": 0, "lanes": 0, "lanes_v2": 0, "items": 0, "missing": 0, "extra": 0, "holes": 0, "widest": 0, "widest_at": "", "longest": 0,
	"longest_at": "", "hsw_left_out": 0}
var q_kinds := {}  # (kinds.json beside the stream: item id -> the game's kind, numbered)
var q_pairs := {}  # "<the game's kind>:<the engine's>" -> items
var q_by := {}  # lane key -> its missing items over all ticks
var q_open := {}  # lane key -> [since, last tick seen] of its missing items


func _score_tick(s: String, t: int) -> void:
	super._score_tick(s, t)
	if t % EVERY != 0 or truth_failed:
		return
	q["ticks"] += 1
	var lanes: Dictionary = tr_state[s]
	for key: int in lanes:
		q["lanes"] += 1
		if not ad.has_v2(key):
			continue
		q["lanes_v2"] += 1
		var held: PackedInt64Array = ad.eng.call("piece_items", key)
		if t % KINDS_EVERY == 0:
			_kinds(held)
		var game := _places(lanes[key], 2, 1)
		var drawn := _places(held, 4, 3)
		var end := int(ad.lane_rec(key)[2]) - NEAR
		q["extra"] += _alone(drawn, game, end)[1]
		var got := _alone(game, drawn, end)
		q["items"] += got[0]
		if got[1] == 0:
			continue
		q["missing"] += got[1]
		q_by[key] = int(q_by.get(key, 0)) + int(got[1])
		if got[2] >= 2:
			q["holes"] += 1
		if got[2] > q["widest"]:
			q["widest"] = got[2]
			q["widest_at"] = "%s lane %d tick %d" % [s, key, t]
		var o: Array = q_open.get(key, [t, -99])
		if t - int(o[1]) > EVERY:
			o = [t, t]
		o[1] = t
		q_open[key] = o
		if t - int(o[0]) + EVERY > q["longest"]:
			q["longest"] = t - int(o[0]) + EVERY
			q["longest_at"] = "%s lane %d from tick %d" % [s, key, o[0]]


func _read_truth(s: String, dir: String) -> void:
	var file := dir.path_join("kinds.json")
	if FileAccess.file_exists(file):
		q_kinds = JSON.parse_string(FileAccess.get_file_as_string(file))
	super._read_truth(s, dir)


## Which kind the engine has for each item, beside the game's: counted in pairs, judged by quick_belts.py.
func _kinds(held: PackedInt64Array) -> void:
	for i in range(0, held.size(), 4):
		var is_kind: Variant = q_kinds.get(str(held[i]))
		if is_kind != null:
			var pair := "%d:%d" % [is_kind, held[i + 1]]
			q_pairs[pair] = int(q_pairs.get(pair, 0)) + 1


## (the edge reports too, which the base leaves out: without them the belts at the view's edge are guessed)
func _messages(packet: PackedByteArray) -> Array:
	var got: Array = WireDecode.read(packet)[0] if WireDecode.is_binary(packet) else MessageDecode.packet_text(packet).split("\n", false) as Array
	for e: Variant in got:
		# (the hands' forecasts: the client hands them to the simulation (belt_items.gd handle), with each hand's place from its world,
		# which isn't here. Counted, so that quick_belts.py says of a case that it can't show what they do.)
		if e is String and (e as String).contains("\"hsw\""):
			q["hsw_left_out"] += 1
		var m: Variant = JSON.parse_string(e) if e is String and (e as String).contains("\"ef\"") else e
		if m is Dictionary and m.get("t") == "ef":
			q["ef"] = int(q.get("ef", 0)) + 1
			ad.route_ef(m)
	if WireDecode.is_binary(packet):
		return super._messages(packet)
	# (the base reads only `bs` from a text stream: the hands' and F's events, `ie` and `pku`, never reached the engine)
	var out: Array = []
	for e: Variant in got:
		var m: Variant = JSON.parse_string(e)
		if m is Dictionary and m.get("t") in ["bs", "ie", "pku"]:
			out.append(m)
	return out


static func _places(from: PackedInt64Array, stride: int, at: int) -> PackedInt64Array:
	var out := PackedInt64Array()
	for i in range(at, from.size(), stride):
		out.append(from[i])
	out.sort()
	return out


## Of `these` between the lane's ends: how many, how many with none of `those` near, the most of them in a row.
static func _alone(these: PackedInt64Array, those: PackedInt64Array, end: int) -> Array:
	var n := 0
	var alone := 0
	var row := 0
	var most := 0
	var j := 0
	for p: int in these:
		if p < NEAR or p > end:
			continue
		n += 1
		while j < those.size() and those[j] < p - NEAR:
			j += 1
		if j < those.size() and those[j] <= p + NEAR:
			row = 0
		else:
			alone += 1
			row += 1
			most = maxi(most, row)
	return [n, alone, most]


func _report(fx: Dictionary, updates: int, run_ms: int, out_path: String, min_same: float, compare_only: bool) -> void:
	var off := 0
	for s: String in res:
		off += int(res[s]["off"])
	q["off"] = off
	q["updates"] = updates
	q["ms"] = run_ms
	q["kinds"] = q_pairs
	q["breaks"] = int(ad.counters["ledger_breaks"])
	q["sliced"] = int(ad.counters.get("pump_sliced", 0)) + int(ad.counters.get("prep_sliced", 0))
	print("QUICK " + JSON.stringify(q))
	var by: Array = q_by.keys()
	by.sort_custom(func(a: int, b: int) -> bool: return q_by[a] > q_by[b])
	print("MISSING BY LANE (key: unit * 8 + line) ", JSON.stringify(by.slice(0, 40).map(func(k: int) -> Array: return [k, q_by[k]])))
	super._report(fx, updates, run_ms, out_path, min_same, compare_only)
