extends SceneTree
## belt-predict P4, client half (--belt-verify-loader): loaders run inside the simulation's step (BeltSim.loader_set,
## from the bridge's `ss` kinds 2 and 3), against both twins (GDScript belt_sim.gd and C++ BeltSimNative), each case run
## on both and their items compared (parity):
##   1. a fill puts on both lanes on one tick, 64/256 behind the newest item, on each tier's rhythm: yellow every 8 ticks,
##      red every 4, blue 3, 3, 2 (at 112, 104, 120, as measured on Factorio 2.1);
##   2. backed up (its belt in front standing full): no put; a gap opening: one put each time, on that lane only;
##   3. not running (an empty chest: the schedule's state 2): no put; running again: puts from the next tick;
##   4. a drain takes each item the tick after it is within 40/256 of its lane's end; not running (a full chest): the
##      items stand at its end, packed behind; running again: taken;
##   5. the bridge's unread check (`sv`, loader_sv_at) with our count gives each lane's newest put the game's id where it
##      is (nothing moves); with another count: a miss, its lanes and the lanes in front asked for (take_changes'
##      mismatch); a read naming items of the kind at our items' places adopts them in place; a drift check naming the
##      front / back items there adopts them;
##   6. a belt in front of another speed: no puts (left to the reads);
##   7. the predictor: an `ss` kind 2 running sets the source, its state 1-3 stops it, gone clears it; an unread `sv`
##      (hit 9) goes to the simulation's check; the switch off (the default): loaders left alone.
## Exits 1 on a failure.
##   godot --headless --audio-driver Dummy --path client --log-file <abs>/godot.log -s res://tests/belt_loader_predict_test.gd

const BeltSim := preload("res://scripts/world/belt_sim.gd")
const BeltSched := preload("res://scripts/world/belt_sched.gd")
const BeltPredict := preload("res://scripts/world/belt_predict.gd")
const BeltItems := preload("res://scripts/world/belt_items.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

const ITEM := 120
const LU := 50  # the loader's unit: lanes 401, 402
const L1 := LU * 8 + 1
const L2 := LU * 8 + 2
const BU := 51  # the belt in front: lanes 409, 410
const B1 := BU * 8 + 1
const B2 := BU * 8 + 2
const U0 := BeltSim.LDR_UID0

var fails := 0
var checks := 0
var native_ok := false


func check(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		fails += 1
		printerr("FAIL: ", what)


func _sims() -> Array:
	var gd := BeltSim.new()
	gd.edge_mode = BeltSim.EDGE_STOP
	var out: Array = [gd]
	if ClassDB.class_exists("BeltSimNative"):
		var nat: RefCounted = ClassDB.instantiate("BeltSimNative")
		if nat.has_method("loader_set"):
			nat.edge_mode = BeltSim.EDGE_STOP
			out.append(nat)
			native_ok = true
	return out


## A filling loader (128 long, step s) onto a belt `blen` long (step `bs`, leading nowhere: its items stand at its end).
func _fill_setup(sim: RefCounted, s: int, blen := 4096, bs := -1) -> void:
	sim.step_to(0)
	var st := s if bs < 0 else bs
	for ln in 2:
		sim.set_lane(L1 + ln, BeltSim.LOADER, 128, s, Vector2i(0, ln * 64), Vector2i(64, ln * 64), Vector2i(128, ln * 64), 0, B1 + ln)
		sim.set_lane(B1 + ln, BeltSim.STRAIGHT, blen, st, Vector2i(-blen, ln * 64), Vector2i(-blen / 2, ln * 64), Vector2i(0, ln * 64), 0, 0)
	for k in [L1, L2, B1, B2]:
		sim.load_lane(k, 1, PackedInt64Array())
	sim.step_to(2)


## A draining loader's lanes (128 long, step s, leading nowhere) with items (uids from 11) at these positions.
func _drain_setup(sim: RefCounted, s: int, pos: Array) -> void:
	sim.step_to(0)
	for ln in 2:
		sim.set_lane(L1 + ln, BeltSim.LOADER, 128, s, Vector2i(0, ln * 64), Vector2i(64, ln * 64), Vector2i(128, ln * 64), 0, 0)
	var a := PackedInt64Array()
	for k in pos.size():
		a.append_array(PackedInt64Array([11 + k, ITEM, int(pos[k]), 1]))
	sim.load_lane(L1, 1, a)
	var b := PackedInt64Array()
	for k in pos.size():
		b.append_array(PackedInt64Array([31 + k, ITEM, int(pos[k]), 1]))
	sim.load_lane(L2, 1, b)
	sim.step_to(2)


## [uid, lane, pos] of every item, sorted by uid.
func _items(sim: RefCounted) -> Array:
	var st: Array = sim.items_state()
	var out: Array = []
	for j in (st[0] as PackedInt64Array).size():
		out.append([int(st[0][j]), int(st[1][j]), int(st[2][j])])
	out.sort_custom(func(a: Array, b: Array) -> bool: return a[0] < b[0])
	return out


func _find(sim: RefCounted, uid: int) -> Array:
	for it: Array in _items(sim):
		if int(it[0]) == uid:
			return it
	return []


## Steps tick by tick to `to`; per new loader item [tick, lane, pos].
func _run(sim: RefCounted, to: int, seen: Dictionary) -> Array:
	var out: Array = []
	while int(sim.tick) < to:
		sim.step_to(int(sim.tick) + 1)
		for it: Array in _items(sim):
			if int(it[0]) >= U0 and not seen.has(int(it[0])):
				seen[int(it[0])] = true
				out.append([int(sim.tick), int(it[1]), int(it[2])])
	return out


func _both(name: String, case: Callable) -> void:
	var res: Array = []
	for sim: RefCounted in _sims():
		var tw := "gd" if sim is BeltSim else "native"
		res.append(case.call(sim, "%s (%s)" % [name, tw]))
	if res.size() == 2:
		check(str(res[0]) == str(res[1]), "%s: twins agree\n  gd     %s\n  native %s" % [name, res[0], res[1]])


# ------------------------------------------------------------------------------------------------- the simulation

func _rhythm(sim: RefCounted, nm: String, s: int, want_gaps: Array, want_pos: Array) -> Array:
	_fill_setup(sim, s)
	sim.loader_set(L1, 2, ITEM, true)
	var seen := {}
	var puts := _run(sim, 60, seen)
	var l1: Array = []
	var l2: Array = []
	for p: Array in puts:
		(l1 if int(p[1]) == L1 else l2).append(p)
	check(l1.size() == l2.size() and l1.size() >= 6, nm + ": both lanes: %d / %d puts" % [l1.size(), l2.size()])
	var same := true
	for k in mini(l1.size(), l2.size()):
		same = same and int(l1[k][0]) == int(l2[k][0]) and int(l1[k][2]) == int(l2[k][2])
	check(same, nm + ": both lanes on the same ticks at the same spot")
	var gaps: Array = []
	var pos: Array = []
	for k in range(1, mini(l1.size(), 7)):
		gaps.append(int(l1[k][0]) - int(l1[k - 1][0]))
		pos.append(int(l1[k][2]))
	check(gaps == want_gaps, nm + ": every %s ticks: %s" % [want_gaps, gaps])
	check(pos == want_pos, nm + ": at %s: %s" % [want_pos, pos])
	check(int(l1[0][2]) == 120, nm + ": the first at 120 (nothing near): %s" % [l1[0]])
	var st: PackedInt64Array = sim.loader_stats()
	check(st[0] == puts.size(), nm + ": loader_stats puts %d = %d" % [st[0], puts.size()])
	return [puts]


func _case_yellow(sim: RefCounted, nm: String) -> Array:
	return _rhythm(sim, nm, 8, [8, 8, 8, 8, 8, 8], [120, 120, 120, 120, 120, 120])


func _case_red(sim: RefCounted, nm: String) -> Array:
	return _rhythm(sim, nm, 16, [4, 4, 4, 4, 4, 4], [120, 120, 120, 120, 120, 120])


func _case_blue(sim: RefCounted, nm: String) -> Array:
	return _rhythm(sim, nm, 24, [3, 3, 2, 3, 3, 2], [112, 104, 120, 112, 104, 120])


func _case_backed_up(sim: RefCounted, nm: String) -> Array:
	_fill_setup(sim, 8, 256)
	sim.loader_set(L1, 2, ITEM, true)
	var seen := {}
	_run(sim, 300, seen)
	var n0 := _items(sim).size()
	var more := _run(sim, 360, seen)
	check(more.is_empty() and n0 >= 8, nm + ": backed up: no put (%d items, %d more)" % [n0, more.size()])
	# (The front of lane 1's belt taken: room opens on lane 1 alone, one put there.)
	var front := -1
	var fp := 1 << 30
	for it: Array in _items(sim):
		if int(it[1]) == B1 and int(it[2]) < fp:
			fp = int(it[2])
			front = int(it[0])
	sim.take_item(front, true)
	var after := _run(sim, 420, seen)
	check(after.size() == 1 and int(after[0][1]) == L1, nm + ": a gap: one put, on that lane only: %s" % [after])
	return [after, _items(sim).size()]


func _case_stop_resume(sim: RefCounted, nm: String) -> Array:
	_fill_setup(sim, 8)
	sim.loader_set(L1, 2, ITEM, true)
	var seen := {}
	_run(sim, 40, seen)
	sim.loader_set(L1, 2, ITEM, false)
	var none := _run(sim, 100, seen)
	check(none.is_empty(), nm + ": not running (empty chest): no put: %s" % [none])
	sim.loader_set(L1, 2, ITEM, true)
	var again := _run(sim, 101, seen)
	check(again.size() == 2 and int(again[0][0]) == 101 and int(again[0][2]) == 120, nm + ": running again: puts from the next tick at 120: %s" % [again])
	return [again]


func _case_drain(sim: RefCounted, nm: String) -> Array:
	_drain_setup(sim, 8, [100, 164])
	sim.loader_set(L1, 3, 0, true)
	var gone_at := {}
	for t in range(3, 40):
		sim.step_to(t)
		var have := {}
		for it: Array in _items(sim):
			have[int(it[0])] = true
		for u in [11, 12, 31, 32]:
			if not have.has(u) and not gone_at.has(u):
				gone_at[u] = t
	# (100 at tick 1: within 40 at tick 9 (36 then at 10 28 <= 32): taken at 10; 164: 8 ticks behind)
	check(int(gone_at.get(11, -1)) == 10 and int(gone_at.get(31, -1)) == 10, nm + ": taken the tick after within 40: %s" % [gone_at])
	check(int(gone_at.get(12, -1)) == 18 and int(gone_at.get(32, -1)) == 18, nm + ": the next 8 ticks on: %s" % [gone_at])
	check(sim.loader_stats()[1] == 4, nm + ": loader_stats takes 4: %s" % [sim.loader_stats()])
	return [gone_at]


func _case_drain_full(sim: RefCounted, nm: String) -> Array:
	_drain_setup(sim, 8, [100, 164])
	sim.loader_set(L1, 3, 0, false)
	sim.step_to(80)
	var pos: Array = []
	for it: Array in _items(sim):
		if int(it[1]) == L1:
			pos.append(int(it[2]))
	check(_items(sim).size() == 4 and pos == [0, 64], nm + ": not running (full chest): items stand at its end, 0 and 64: %s" % [_items(sim)])
	sim.loader_set(L1, 3, 0, true)
	sim.step_to(81)
	check(_items(sim).size() == 2, nm + ": running again: the front ones taken: %s" % [_items(sim)])
	return [_items(sim)]


func _case_sv_adopt(sim: RefCounted, nm: String) -> Array:
	_fill_setup(sim, 8)
	sim.loader_set(L1, 2, ITEM, true)
	var seen := {}
	_run(sim, 20, seen)
	sim.loader_sv_at(20, L1, 0, 0, 0)  # (the first check: nothing to compare, the mark set)
	_run(sim, 44, seen)
	var before := _items(sim)
	var newest := [-1, -1]
	var np := [0, 0]
	for it: Array in before:
		var ln := 0 if int(it[1]) == L1 or int(it[1]) == B1 else 1
		if int(it[0]) >= U0 and int(it[0]) > int(newest[ln]):
			newest[ln] = int(it[0])
			np[ln] = int(it[2])
	sim.loader_sv_at(44, L1, 3, 5001, 5002)
	sim.step_to(45)
	var a := _find(sim, 5001)
	var b := _find(sim, 5002)
	check(not a.is_empty() and not b.is_empty() and _find(sim, int(newest[0])).is_empty() and _find(sim, int(newest[1])).is_empty(),
		nm + ": the check's ids on each lane's newest put: %s" % [_items(sim)])
	check(not a.is_empty() and int(a[2]) == int(np[0]) - 8 and not b.is_empty() and int(b[2]) == int(np[1]) - 8, nm + ": in place (moved on a tick as the rest): %s %s" % [a, b])
	check(sim.loader_stats()[2] == 2 and sim.loader_stats()[3] == 0, nm + ": counted adopted 2, no miss: %s" % [sim.loader_stats()])
	# (A wrong count: a miss, the lanes asked for.)
	sim.take_changes()
	_run(sim, 68, seen)
	sim.loader_sv_at(68, L1, 2, 6001, 6002)
	sim.step_to(69)
	var ch: Dictionary = sim.take_changes()
	var mm: Array = Array(ch.get("mismatch", PackedInt64Array()))
	check(sim.loader_stats()[3] == 1 and mm.has(L1) and mm.has(L2) and mm.has(B1), nm + ": another count: a miss, lanes asked for: %s %s" % [sim.loader_stats(), mm])
	check(_find(sim, 6001).is_empty(), nm + ": a miss adopts nothing")
	return [_items(sim)]


func _case_read_adopt(sim: RefCounted, nm: String) -> Array:
	_fill_setup(sim, 8)
	sim.loader_set(L1, 2, ITEM, true)
	var seen := {}
	_run(sim, 30, seen)
	# (A read of the belt in front, lane 1, as it stands now: game ids at our items' places.)
	var a := PackedInt64Array()
	var ours: Array = []
	var k := 0
	for it: Array in _items(sim):
		if int(it[1]) == B1:
			a.append_array(PackedInt64Array([7000 + k, ITEM, int(it[2]), 1]))
			ours.append(int(it[0]))
			k += 1
	sim.load_lane(B1, 30, a)
	sim.step_to(30)
	var left := 0
	for u: int in ours:
		if not _find(sim, u).is_empty():
			left += 1
	check(k > 0 and left == 0 and not _find(sim, 7000).is_empty(), nm + ": a read adopts ours in place (%d of %d)" % [k - left, k])
	# (A drift check naming lane 2's front and back where ours are.)
	var f := [1 << 30, 0]
	var bk := [-1, 0]
	var c := 0
	for it: Array in _items(sim):
		if int(it[1]) == B2:
			c += 1
			if int(it[2]) < int(f[0]):
				f = [int(it[2]), int(it[0])]
			if int(it[2]) > int(bk[0]):
				bk = [int(it[2]), int(it[0])]
	sim.check_lane(B2, 30, c, int(f[0]), int(bk[0]), 8001, 8002)
	sim.step_to(31)
	var ch: Dictionary = sim.take_changes()
	check(not _find(sim, 8001).is_empty() and not _find(sim, 8002).is_empty() and not Array(ch.get("mismatch", PackedInt64Array())).has(B2),
		nm + ": a drift check names front and back: adopted, no mismatch: %s" % [ch.get("mismatch")])
	return [_items(sim)]


func _case_other_speed(sim: RefCounted, nm: String) -> Array:
	_fill_setup(sim, 24, 4096, 32)
	sim.loader_set(L1, 2, ITEM, true)
	var seen := {}
	var puts := _run(sim, 60, seen)
	check(puts.is_empty(), nm + ": a belt in front of another speed: no puts: %s" % [puts])
	return [puts]


# ------------------------------------------------------------------------------------------------- the predictor

func _ss(kind: int, state := 0, seq := 1) -> Array:
	return [LU * 8 + kind, kind, L1, 120 if kind == 2 else 0, ITEM if kind == 2 else 0, 1, 8 * 262144, 0, 1, seq, state]


func _case_pred(sim: RefCounted, nm: String) -> Array:
	_fill_setup(sim, 8)
	BeltPredict.loader = true
	var pred := BeltPredict.new()
	var sched := BeltSched.new()
	sched.take({"ss": _ss(2)})
	pred.plan(sim, sched, 3)
	check(sim.loader_count() == 1, nm + ": ss kind 2 running: a source")
	var seen := {}
	var puts := _run(sim, 40, seen)
	check(puts.size() >= 8, nm + ": its puts: %d" % puts.size())
	# (An unread sv, hit 9: our count (3 a lane in 24 ticks) checked, the newest given the game's ids.)
	pred.take({"sv": [LU * 8 + 2, 1, 40, 9, 0, 0, 0, 120, 0, 0, 1, 8 * 262144]}, sim)
	sim.step_to(41)
	_run(sim, 64, seen)
	sched.take({"sv": [LU * 8 + 2, 1, 64, 9, 3, 9002, 9001, 120, 0, 0, 1, 8 * 262144]})
	pred.take({"sv": [LU * 8 + 2, 1, 64, 9, 3, 9002, 9001, 120, 0, 0, 1, 8 * 262144]}, sim)
	sim.step_to(65)
	check(not _find(sim, 9001).is_empty() and not _find(sim, 9002).is_empty(), nm + ": an unread sv to the simulation's check: adopted")
	# (A miss to state 2, empty: stopped.)
	sched.take({"sv": [LU * 8 + 2, 2, 70, 0, 0, -1, 0, -1, 2, 0, 1, 8 * 262144]})
	pred.plan(sim, sched, 70)
	var none := _run(sim, 120, seen)
	check(none.size() <= 2, nm + ": state 2: stopped: %s" % [none])
	sched.take({"ss": _ss(2, 4, 3)})
	pred.plan(sim, sched, 121)
	check(sim.loader_count() == 0, nm + ": gone: cleared")
	pred.loader_report(sim)
	BeltPredict.loader = false
	return [none.size(), pred.ldr_sv]


func _case_off(sim: RefCounted, nm: String) -> Array:
	_fill_setup(sim, 8)
	BeltPredict.loader = false
	var pred := BeltPredict.new()
	var sched := BeltSched.new()
	sched.take({"ss": _ss(2) + _ss(3)})
	for t in range(3, 60):
		pred.plan(sim, sched, t)
		sim.step_to(t)
	check(sim.loader_count() == 0 and _items(sim).is_empty() and pred.summary()["predicted"] == 0, nm + ": switch off: loaders left alone")
	return [_items(sim)]


func _initialize() -> void:
	NativeLibrary.ensure()
	_both("fill yellow", _case_yellow)
	_both("fill red", _case_red)
	_both("fill blue", _case_blue)
	_both("fill backed up", _case_backed_up)
	_both("fill stop and resume", _case_stop_resume)
	_both("drain", _case_drain)
	_both("drain full", _case_drain_full)
	_both("sv adoption and miss", _case_sv_adopt)
	_both("read and check adoption", _case_read_adopt)
	_both("other speed in front", _case_other_speed)
	_both("predictor", _case_pred)
	_both("switch off", _case_off)
	check(BeltItems.Job.loader == false, "--belt-verify-loader is off by default")
	if not native_ok:
		printerr("NOTE: BeltSimNative without loader_set (DLL not rebuilt?): GDScript twin only")
	print("belt_loader_predict_test: %d checks, %s%s" % [checks, "PASS" if fails == 0 else "%d FAIL" % fails, "" if native_ok else " (GDScript only)"])
	quit(1 if fails else 0)
