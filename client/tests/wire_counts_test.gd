extends SceneTree
## Lengths inside a message's lists: a record that says how many items follow it is read only when that many are there,
## whatever the number (its product may not fit 64 bits, or may lead back to records already read). Through the whole way
## (WireDecodeNative.parse_json_datagram, then BeltLinesNative.observe_wire_async on the worker) and at each other reader.
##
##   godot --headless --audio-driver Dummy --path client -s res://tests/wire_counts_test.gd [-- --case=<name>]
##
## A reader that never ends is stopped after LIMIT_MS, with the case's name (exit not 0). Needs the native library.

const NativeLibrary := preload("res://scripts/native_library.gd")
const BeltV2 := preload("res://scripts/world/belt_v2_adapter.gd")
const BeltGroups := preload("res://scripts/world/belt_groups.gd")

const LIMIT_MS := 5000
## (x 4 is 2^64: nothing left of it in 64 bits)
const WRAPS := 1 << 62
## (x 4 is 2^64 - 4096: a step of 4096 numbers back, onto a record already read. JSON's numbers are doubles, so a message
## can't bring one nearer to WRAPS than this.)
const BACK := WRAPS - 1024
const MOST := 9223372036854775807
const LANE := 11
const UNKNOWN := 999

var fails := 0
var checks := 0
var only := ""
var name := ""  # the running case
var watch_mutex := Mutex.new()
var watch_name := ""
var watch_from := 0
var watch_end := false


## Stands in for the simulation in belt_groups.gd: keeps what it is given.
class Taker:
	extends RefCounted
	var got: Array = []

	func load_group(t: int, gid: int, lanes: PackedInt64Array) -> void:
		got.append([t, gid, lanes])


func _init() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_exists("BeltLinesNative"):
		print("wire_counts_test: FAIL (no native library)")
		quit(1)
		return
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--case="):
			only = a.trim_prefix("--case=")
	var watch := Thread.new()
	watch.start(_watch)
	_run("wire_sl_wrap", _wire.bind("sl", [LANE, 101, WRAPS]))
	_run("wire_gr_wrap", _wire.bind("gr", [7, 101, 1, 0, LANE, WRAPS]))
	_run("wire_sl_back", _wire.bind("sl", _sl_back(UNKNOWN)))
	_run("wire_gr_back", _wire.bind("gr", _gr_back(UNKNOWN)))
	_run("wire_valid", _wire_valid)
	_run("observe_read_wrap", _observe.bind([0, LANE, 101, WRAPS]))
	_run("observe_read_back", _observe.bind(_filled([0, UNKNOWN, 100, 1022]) + [0, UNKNOWN, 101, BACK]))
	_run("observe_spoil", _observe.bind([6, WRAPS, 0]))
	_run("observe_run", _observe.bind([8, 7, 101, 0, 1, 1, 5, 0, 0, MOST, LANE]))
	_run("v1_sl_wrap", _for_v1.bind("sl", [LANE, 101, WRAPS]))
	_run("v1_sl_back", _for_v1.bind("sl", _sl_back(UNKNOWN)))
	_run("v1_gr_back", _for_v1.bind("gr", _gr_back(UNKNOWN)))
	_run("v1_valid", _for_v1_valid)
	for unread: bool in [true, false]:
		var way := "unread" if unread else "read"
		_run("collect_sl_wrap_" + way, _collect.bind("sl", WRAPS, unread))
		_run("collect_sl_back_" + way, _collect.bind("sl", BACK, unread))
	_run("collect_gr_wrap", _collect.bind("gr", WRAPS, false))
	_run("collect_gr_back", _collect.bind("gr", BACK, false))
	_run("needs_idle_back", _needs_idle)
	for way: String in ["plain", "exact", "hand"]:
		_run("group_wrap_" + way, _group.bind(way, [400, WRAPS]))
		_run("group_back_" + way, _group.bind(way, _filled([300, 1023]) + [400, BACK]))
	_run("groups_gd", _groups_gd)
	watch_mutex.lock()
	watch_end = true
	watch_mutex.unlock()
	watch.wait_to_finish()
	if checks == 0:
		fails += 1
		print("FAIL: no case named %s" % only)
	print("wire_counts_test: %d checks, %d failures" % [checks, fails])
	print("wire_counts_test: %s" % ("PASS" if fails == 0 else "FAIL"))
	quit(1 if fails > 0 else 0)


func _check(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _run(case: String, body: Callable) -> void:
	if only != "" and only != case:
		return
	name = case
	print("case ", name)
	watch_mutex.lock()
	watch_name = name
	watch_from = Time.get_ticks_msec()
	watch_mutex.unlock()
	body.call()
	watch_mutex.lock()
	watch_name = ""
	watch_mutex.unlock()


## (a thread) Ends the program when a case takes too long: a reader on the main thread or the worker that never ends.
func _watch() -> void:
	while true:
		OS.delay_msec(50)
		watch_mutex.lock()
		var case := watch_name
		var late := case != "" and Time.get_ticks_msec() - watch_from > LIMIT_MS
		var end := watch_end
		watch_mutex.unlock()
		if end:
			return
		if late:
			OS.crash("wire_counts_test: FAIL: %s never ends" % case)


## A record's head (its last number says how many items follow) with that many items, of ids no lane has.
func _filled(head: Array) -> Array:
	var out := head.duplicate()
	for i in int(head[-1]):
		out.append_array([500000 + i, 1, i * 64, 1])
	return out


## Whole records (4093 and 4090 numbers), then one whose count leads back to the first: without end if followed.
func _sl_back(key: int) -> Array:
	return [key, 100, 0, key, 100, 0] + _filled([key, 100, 1021]) + [key, 101, BACK]


func _gr_back(key: int) -> Array:
	return _filled([7, 100, 1, 0, key, 1021]) + [7, 101, 1, 0, key, BACK]


## An engine with a splitter (so both ways through the evidence are read): lane 11 leads into it, two items on it.
func _engine() -> RefCounted:
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e.call("set_window", 32)
	var pieces := PackedInt64Array()
	for p: Array in [[11, 4], [21, 4], [31, 1], [41, 1]]:  # (key, end: splitter / leads out)
		pieces.append_array([p[0], 256, 8, -1, p[1], 0])
	e.call("set_junctions", PackedInt64Array([1, 7, 0, 11, 21, 31, 41, -1, -1, 0, 0]))
	e.call("build", pieces, PackedInt64Array([11, 0, 100, 1, 1, 11, 64, 101, 1, 1]), 100)
	return e


## The parts of a datagram as the bridge sends one.
func _parts(msg: Dictionary) -> Array:
	var read: Array = ClassDB.instantiate("WireDecodeNative").call("parse_json_datagram", JSON.stringify(msg).to_utf8_buffer())
	return read[0]


func _wire(field: String, list: Array) -> void:
	var e := _engine()
	var parts := _parts({"t": "bs", "k": 101, field: list})
	_check(parts.size() == 1 and int((parts[0] as Dictionary)[field][list.size() - 1]) == int(list[-1]),
		"%s: the message arrives with its number" % name)
	e.call("observe_wire_async", parts, 101)
	e.call("wait")
	_check((e.call("piece_items", LANE) as PackedInt64Array).size() > 0, "%s: a record that isn't whole changes nothing" % name)


## Two whole reads (the second fills the list to its last number) are both taken.
func _wire_valid() -> void:
	var e := _engine()
	e.call("observe_wire_async", _parts({"t": "bs", "k": 101, "sl": [21, 101, 1, 200, 1, 0, 1, 31, 101, 2, 300, 1, 0, 1, 301, 1, 64, 1]}), 101)
	e.call("wait")
	_check((e.call("piece_items", 21) as PackedInt64Array).size() == 4, "%s: the first record's item is on its lane" % name)
	_check((e.call("piece_items", 31) as PackedInt64Array).size() == 8, "%s: so are the last one's two" % name)
	# (one number short of its three items: left out)
	e.call("observe_wire_async", _parts({"t": "bs", "k": 101, "sl": [41, 101, 3, 400, 1, 0, 1, 401, 1, 64, 1, 402, 1, 128]}), 101)
	e.call("wait")
	_check(not (e.call("piece_items", 41) as PackedInt64Array).has(400), "%s: a list cut short isn't read" % name)


func _observe(list: Array) -> void:
	for junctions: bool in [true, false]:
		var e := _engine()
		if not junctions:
			e.call("set_hints", false)
		var out: PackedInt64Array = e.call("observe", PackedInt64Array(list), 101)
		_check(out.size() <= 5, "%s: nothing read from a record that isn't whole: %s" % [name, out])


func _for_v1(field: String, list: Array) -> void:
	var out: Array = _engine().call("parts_for_v1", _parts({"t": "bs", "k": 101, field: list}), null, false)
	_check(out.size() == 1, "%s: the message goes on" % name)


func _for_v1_valid() -> void:
	var list := [UNKNOWN, 101, 1, 5, 1, 0, 1, LANE, 101, 1, 6, 1, 0, 1, UNKNOWN, 102, 0]
	var out: Array = _engine().call("parts_for_v1", _parts({"t": "bs", "k": 101, "sl": list}), null, false)
	_check(PackedInt64Array((out[0] as Dictionary)["sl"]) == PackedInt64Array([UNKNOWN, 101, 1, 5, 1, 0, 1, UNKNOWN, 102, 0]),
		"%s: only the engine's own lane is taken out: %s" % [name, out])


## The adapter with a belt of one lane on tick 100: [adapter, the lane's key].
func _adapter() -> Array:
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off"]))
	var ad: RefCounted = BeltV2.new()
	var key := 9000 * 8 + 1
	ad.route([{"t": "bs", "k": 100, "lm": PackedInt64Array([key, 1, 256, 8, 256, 0, 128, 0, 1, 0, 0, 0]),
		"sl": PackedInt64Array([key, 100, 1, 90001, 7, 0, 1])}])
	return [ad, key]


## A record of the adapter's own lane (WRAPS) or records of a lane it hasn't (BACK).
func _collect(field: String, count: int, unread: bool) -> void:
	var su := _adapter()
	var ad: RefCounted = su[0]
	var own := int(su[1])
	_check(bool(ad._rt.call("has_v2", own)), "%s: the lane is on Belt v2" % name)
	if unread:
		ad._rt.call("mark_unread", own)
	var list := [own, 101, count] if field == "sl" else [7, 101, 1, 0, own, count]
	if count == BACK:
		list = _sl_back(UNKNOWN) if field == "sl" else _gr_back(UNKNOWN)
	ad.eng.call("collect_parts", _parts({"t": "bs", "k": 101, field: list}), ad._rt, true, true)
	ad.eng.call("observe_collected", 101, false)
	_check((ad.eng.call("piece_items", own) as PackedInt64Array).size() == 4, "%s: the lane's item stays" % name)


func _needs_idle() -> void:
	var su := _adapter()
	var rt: RefCounted = su[0]._rt
	rt.call("mark_unread", int(su[1]))
	var parts := _parts({"t": "bs", "k": 101, "sl": _sl_back(UNKNOWN)})
	_check(not bool(rt.call("needs_idle", parts)), "%s: no lane of it waits for a read" % name)
	parts = _parts({"t": "bs", "k": 101, "sl": [UNKNOWN, 101, 1, 5, 1, 0, 1, int(su[1]), 101, 0]})
	_check(bool(rt.call("needs_idle", parts)), "%s: the record after a whole one is seen" % name)


func _group(way: String, list: Array) -> void:
	var sim: RefCounted = ClassDB.instantiate("BeltSimNative")
	sim.set("verify_exact", way == "exact")
	sim.set("verify_hand", way == "hand")
	sim.call("step_to", 100)
	sim.call("set_lane", 400, 1, 256, 8, Vector2i(-768, 0), Vector2i(-640, 0), Vector2i(-512, 0), 0, 0)
	sim.call("set_lane", 300, 1, 256, 8, Vector2i(-512, 0), Vector2i(-384, 0), Vector2i(-256, 0), 0, 400)
	sim.call("load_lane", 400, 100, PackedInt64Array([11, 1, 0, 1]))
	if way == "hand":
		sim.call("hsw_swing", 100, 78, 1, 1, 0, 1, 37, 4, 120, 0)  # (lane 37 * 8 + 4 = 300)
	sim.call("step_to", 102)
	sim.call("load_group", 103, 400, PackedInt64Array(list))
	sim.call("step_to", 104)
	var on: PackedInt64Array = sim.call("lane_items", 400)
	_check(on.size() > 0, "%s: the lanes are there" % name)
	if way == "hand":
		_check(int((sim.call("hsw_stats") as Dictionary).get("hsw_swings", 0)) > 0, "%s: a hand's put is under way" % name)


func _groups_gd() -> void:
	for n: int in [WRAPS, BACK, MOST, -1]:
		var sim := Taker.new()
		BeltGroups.new().take_gr({"gr": PackedInt64Array([7, 10, 1, 0, 101, n])}, sim)
		_check(sim.got.is_empty(), "%s: %d items of none aren't given to the simulation: %s" % [name, n, sim.got])
		var groups := BeltGroups.new()
		groups.take({"lg": PackedInt64Array([7, 0, n, 101])}, 10)
		_check(groups.members.is_empty(), "%s: no group of %d lanes" % [name, n])
	var whole := Taker.new()
	BeltGroups.new().take_gr({"gr": PackedInt64Array([7, 10, 2, 0, 101, 1, 5, 1, 0, 1, 7, 10, 2, 1, 102, 0])}, whole)
	_check(whole.got == [[10, 7, PackedInt64Array([101, 1, 5, 1, 0, 1, 102, 0])]], "%s: a whole read goes on: %s" % [name, whole.got])
	var known := BeltGroups.new()
	known.take({"lg": PackedInt64Array([7, 0, 2, 101, 102])}, 10)
	_check(known.members.get(7) == PackedInt64Array([101, 102]), "%s: a whole group is kept: %s" % [name, known.members])
