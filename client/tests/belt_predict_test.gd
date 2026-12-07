extends SceneTree
## belt-predict P3 (--belt-verify-predict): the client's own drills' puts from the bridge's schedule (`bs` ss / sv),
## recorded-shape sequences against both twins (GDScript belt_sim.gd and C++ BeltSimNative), each case run on both
## and their items and events compared (parity):
##   1. a predicted item appears on its tick at its place, under an id of our own;
##   2. a read naming the game's item: the item takes its id in place (no move, one item);
##   3. a read of that tick first: no prediction made (late), no double;
##   4. a taken spot: 64 behind the item in front; no room (packed lane): no put, the put the first tick with room;
##   5. a check's miss alone removes nothing (ours kept, the game's untouched); with a read too ours goes;
##   6. a read older than the put arriving late neither deletes nor doubles it;
##   7. the check (sv) naming the game's item adopts it in place;
##   8. the predictor (belt_predict.gd): a drill and its productivity bar wrapping on one read put on that tick and
##      the next (64 behind), both later puts a tick on; a held put moves the cycle; a miss's new parameters taken;
##   9. switch off: BeltItems.Job.predict is off by default and nothing is predicted;
##  10. (P8, the bridge's sched_noread: no read of the drop lane) a check (sv) that comes before the simulation reached
##      its put waits with its source and adopts the put in place as it is made, with no lane read; a miss's check
##      alone keeps the drawn item; a put nothing names for UNVERIFIED_TICKS has its lane asked for once (bre);
##  11. (P8 fix round) the check naming the game's item puts it at the game's place; one saying nothing was put removes
##      ours at once; once the bridge says which puts go unread (sv hit + 4), only those are predicted.
## Exits 1 on a failure.
##   godot --headless --audio-driver Dummy --path client --log-file <abs>/godot.log -s res://tests/belt_predict_test.gd

const BeltSim := preload("res://scripts/world/belt_sim.gd")
const BeltSched := preload("res://scripts/world/belt_sched.gd")
const BeltPredict := preload("res://scripts/world/belt_predict.gd")
const BeltItems := preload("res://scripts/world/belt_items.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

const ITEM := 120
const DROP := 929  # unit 116 line 1: the drill's drop lane (256 long, step 8)
const NEXT := 921  # unit 115 line 1: the lane it goes on into (long)
const P0 := BeltSim.PRED_UID0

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
		if nat.has_method("pred_put_at"):
			nat.edge_mode = BeltSim.EDGE_STOP
			out.append(nat)
			native_ok = true
	return out


## The drop lane feeding a long lane; `next_len` 0: the drop lane leads nowhere (its items stand at its exit).
func _setup(sim: RefCounted, next_len := 4096) -> void:
	sim.step_to(0)
	sim.set_lane(DROP, BeltSim.STRAIGHT, 256, 8, Vector2i(0, 0), Vector2i(128, 0), Vector2i(256, 0), 0, NEXT if next_len > 0 else 0)
	if next_len > 0:
		sim.set_lane(NEXT, BeltSim.STRAIGHT, next_len, 8, Vector2i(-next_len, 0), Vector2i(-next_len / 2, 0), Vector2i(0, 0), 0, 0)


## [uid, lane, pos] of every item, sorted by uid.
func _items(sim: RefCounted) -> Array:
	var st: Array = sim.items_state()
	var out: Array = []
	for j in (st[0] as PackedInt64Array).size():
		out.append([int(st[0][j]), int(st[1][j]), int(st[2][j])])
	out.sort_custom(func(a: Array, b: Array) -> bool: return a[0] < b[0])
	return out


func _find(items: Array, uid: int) -> Array:
	for it: Array in items:
		if int(it[0]) == uid:
			return it
	return []


func _events(sim: RefCounted) -> Array:
	var ev: PackedInt64Array = sim.pred_take_events()
	var out: Array = []
	for i in range(0, ev.size() - 4, 5):
		out.append([int(ev[i]), int(ev[i + 1]), int(ev[i + 2]), int(ev[i + 3]), int(ev[i + 4])])
	return out


func _has_ev(evs: Array, uid: int, kind: int) -> Array:
	for e: Array in evs:
		if int(e[0]) == uid and int(e[1]) == kind:
			return e
	return []


## Runs `case` (sim, name) -> Array of results on each twin and checks both give the same.
func _both(name: String, case: Callable) -> void:
	var res: Array = []
	for sim: RefCounted in _sims():
		var tw := "gd" if sim is BeltSim else "native"
		res.append(case.call(sim, "%s (%s)" % [name, tw]))
	if res.size() == 2:
		check(str(res[0]) == str(res[1]), "%s: twins agree\n  gd     %s\n  native %s" % [name, res[0], res[1]])


func _case_appears(sim: RefCounted, nm: String) -> Array:
	_setup(sim)
	sim.load_lane(DROP, 1, PackedInt64Array())
	sim.step_to(2)
	var u := P0 + 1
	sim.pred_put_at(100, DROP, u, ITEM, 1, 120)
	sim.step_to(99)
	check(_find(_items(sim), u).is_empty(), nm + ": not on the belt before its tick")
	sim.step_to(100)
	var it := _find(_items(sim), u)
	check(not it.is_empty() and int(it[1]) == DROP and int(it[2]) == 120, nm + ": on its lane at 120 on tick 100: %s" % [it])
	var ev := _events(sim)
	var pe := _has_ev(ev, u, BeltSim.PE_PUT)
	check(not pe.is_empty() and int(pe[2]) == 100 and int(pe[4]) == 0, nm + ": put event on time: %s" % [ev])
	sim.step_to(110)
	it = _find(_items(sim), u)
	check(not it.is_empty() and int(it[2]) == 40, nm + ": runs with its lane (40 at 110): %s" % [it])
	return [_items(sim), ev]


func _case_adopt_read(sim: RefCounted, nm: String) -> Array:
	_setup(sim)
	sim.load_lane(DROP, 1, PackedInt64Array())
	sim.step_to(2)
	var u := P0 + 1
	sim.pred_put_at(100, DROP, u, ITEM, 1, 120)
	sim.step_to(100)
	_events(sim)
	# The game's read of tick 100 comes a tick late: its item 5001 where ours is (120 at 100, 112 now).
	sim.load_lane(DROP, 100, PackedInt64Array([5001, ITEM, 120, 1]))
	sim.step_to(101)
	var its := _items(sim)
	var g := _find(its, 5001)
	check(_find(its, u).is_empty() and not g.is_empty() and int(g[2]) == 112 and its.size() == 1,
		nm + ": the game's item took its id in place, one item: %s" % [its])
	var ev := _events(sim)
	var se := _has_ev(ev, u, BeltSim.PE_SAME)
	check(not se.is_empty() and int(se[3]) == 5001 and int(se[4]) == 0, nm + ": adopted in place, 0 apart: %s" % [ev])
	return [its, ev]


func _case_late(sim: RefCounted, nm: String) -> Array:
	_setup(sim)
	sim.load_lane(DROP, 1, PackedInt64Array())
	sim.step_to(2)
	sim.load_lane(DROP, 100, PackedInt64Array([5001, ITEM, 120, 1]))
	var u := P0 + 1
	sim.pred_put_at(100, DROP, u, ITEM, 1, 120)
	sim.step_to(100)
	var its := _items(sim)
	check(its.size() == 1 and int(its[0][0]) == 5001, nm + ": the read came first: the game's item only: %s" % [its])
	var ev := _events(sim)
	check(not _has_ev(ev, u, BeltSim.PE_LATE).is_empty(), nm + ": counted late: %s" % [ev])
	check(sim.pred_count() == 0, nm + ": nothing waiting")
	return [its, ev]


func _case_taken(sim: RefCounted, nm: String) -> Array:
	_setup(sim)
	# An item 32 in front of the spot on the put's tick (at 88 then): ours goes 64 behind it.
	sim.load_lane(DROP, 90, PackedInt64Array([5001, ITEM, 104, 1]))
	sim.step_to(92)
	var u := P0 + 1
	sim.pred_put_at(94, DROP, u, ITEM, 1, 120)
	sim.step_to(94)
	var its := _items(sim)
	var it := _find(its, u)
	var g := _find(its, 5001)
	check(not it.is_empty() and not g.is_empty() and int(it[2]) == int(g[2]) + 64, nm + ": 64 behind the item in front: %s" % [its])
	var ev := _events(sim)
	return [its, ev]


func _case_no_room(sim: RefCounted, nm: String) -> Array:
	_setup(sim, 0)
	# A packed lane standing at its exit (it leads nowhere): no room for the put.
	sim.load_lane(DROP, 1, PackedInt64Array([5001, ITEM, 0, 1, 5002, ITEM, 64, 1, 5003, ITEM, 128, 1, 5004, ITEM, 192, 1]))
	sim.step_to(2)
	var u := P0 + 1
	sim.pred_put_at(50, DROP, u, ITEM, 1, 120)
	sim.step_to(80)
	check(_find(_items(sim), u).is_empty(), nm + ": no room: not put")
	var ev := _events(sim)
	check(_has_ev(ev, u, BeltSim.PE_PUT).is_empty() and sim.pred_count() == 1, nm + ": still waiting: %s" % [ev])
	# The front item taken on 81: the others close up, room comes at the back.
	sim.take_uid_at(81, 5001)
	var put_t := -1
	var put_pos := -1
	var back := -1
	for t in range(81, 140):
		sim.step_to(t)
		var its := _items(sim)
		var it := _find(its, u)
		if not it.is_empty():
			put_t = t
			put_pos = int(it[2])
			for x: Array in its:
				if int(x[0]) != u:
					back = maxi(back, int(x[2]))
			break
	ev = _events(sim)
	var pe := _has_ev(ev, u, BeltSim.PE_PUT)
	check(put_t > 81 and put_pos == back + 64, nm + ": put the first tick with room, 64 behind the last item (tick %d at %d, back %d)" % [put_t, put_pos, back])
	check(not pe.is_empty() and int(pe[4]) == put_t - 50, nm + ": event says it waited %d ticks: %s" % [put_t - 50, [pe]])
	return [_items(sim), ev]


func _case_miss_alone(sim: RefCounted, nm: String) -> Array:
	_setup(sim)
	sim.load_lane(DROP, 1, PackedInt64Array([5001, ITEM, 200, 1]))
	sim.step_to(2)
	var u := P0 + 1
	sim.pred_put_at(10, DROP, u, ITEM, 1, 250)
	sim.step_to(10)
	# The check says nothing was put (a miss, no id).
	sim.pred_sv_at(10, u, 0, -1)
	sim.step_to(12)
	var its := _items(sim)
	check(not _find(its, u).is_empty() and not _find(its, 5001).is_empty(), nm + ": a miss alone removes nothing: %s" % [its])
	# A read of tick 12 without ours (the game's item only): now the game said it twice.
	sim.load_lane(DROP, 12, PackedInt64Array([5001, ITEM, 120, 1]))
	sim.step_to(13)
	its = _items(sim)
	check(_find(its, u).is_empty() and not _find(its, 5001).is_empty(), nm + ": miss + read: ours gone, the game's kept: %s" % [its])
	var ev := _events(sim)
	var ge := _has_ev(ev, u, BeltSim.PE_GONE)
	check(not ge.is_empty() and int(ge[3]) == BeltSim.PG_ABSENT, nm + ": removed as absent: %s" % [ev])
	return [its, ev]


func _case_old_read(sim: RefCounted, nm: String) -> Array:
	_setup(sim)
	sim.load_lane(DROP, 1, PackedInt64Array([5001, ITEM, 40, 1]))
	sim.step_to(2)
	var u := P0 + 1
	sim.pred_put_at(20, DROP, u, ITEM, 1, 200)
	sim.step_to(22)
	# A read of tick 19 (before the put) arrives late: the game's item 5001 only (ours wasn't put yet then).
	sim.load_lane(DROP, 19, PackedInt64Array([5001, ITEM, 0, 1]))
	sim.step_to(23)
	var its := _items(sim)
	var it := _find(its, u)
	check(not it.is_empty() and its.size() == 2 and int(it[2]) == 176, nm + ": an older read neither deletes nor doubles it (ours at 176): %s" % [its])
	var ev := _events(sim)
	check(_has_ev(ev, u, BeltSim.PE_ABSENT).is_empty() and _has_ev(ev, u, BeltSim.PE_GONE).is_empty(), nm + ": not counted absent: %s" % [ev])
	return [its, ev]


func _case_sv_adopt(sim: RefCounted, nm: String) -> Array:
	_setup(sim)
	sim.load_lane(DROP, 1, PackedInt64Array())
	sim.step_to(2)
	var u := P0 + 1
	sim.pred_put_at(30, DROP, u, ITEM, 1, 120)
	sim.step_to(30)
	sim.pred_sv_at(30, u, 7001, 120)
	sim.step_to(31)
	var its := _items(sim)
	var g := _find(its, 7001)
	check(_find(its, u).is_empty() and not g.is_empty() and int(g[2]) == 112, nm + ": the check's item took its id in place: %s" % [its])
	return [its, _events(sim)]


## The predictor (belt_predict.gd) against the GDScript twin: pairs, holds, new parameters.
func _case_predictor(sim: RefCounted, nm: String) -> Array:
	_setup(sim)
	sim.load_lane(DROP, 1, PackedInt64Array())
	sim.step_to(2)
	var sched := BeltSched.new()
	var pred := BeltPredict.new()
	var rq := 16777216 / 120
	var unit := 116
	var drill := unit * 8 + 1
	var bonus := unit * 8 + 6
	# Both bars read on tick 0 so that they wrap on one read: the drill's put on 120 (k = 1), the bar's too.
	var p0 := 0
	sched.take({"ss": [drill, 1, DROP, 120, ITEM, 1, rq, p0, 0, 1, 0, bonus, 6, DROP, 120, ITEM, 1, rq, p0, 0, 1, 0]})
	var t1 := BeltSched.put_tick(rq, p0, 0, 1)
	var seen := {}
	for t in range(3, t1 + 3):
		pred.plan(sim, sched, t)
		sim.step_to(t)
		pred.collect(sim)
		for it: Array in _items(sim):
			if not seen.has(int(it[0])):
				seen[int(it[0])] = [t, int(it[2])]
	var firsts: Array = seen.values()
	firsts.sort()
	check(firsts.size() == 2 and int(firsts[0][0]) == t1 and int(firsts[1][0]) == t1 + 1, nm + ": pair: on %d and %d: %s" % [t1, t1 + 1, firsts])
	if firsts.size() == 2:
		check(int(firsts[1][1]) == int(firsts[0][1]) - 8 + 64, nm + ": the second 64 behind the first: %s" % [firsts])
	var sd: BeltPredict.Src = pred.src[drill]
	var sb: BeltPredict.Src = pred.src[bonus]
	check(sd.shift == 1 and sb.shift == 1, nm + ": both bars' later puts a tick on (%d, %d)" % [sd.shift, sb.shift])
	# A miss (new parameters, seq 2) for the drill: its next puts by them, the old ones not predicted twice.
	var t0b := t1 + 10
	sched.take({"sv": [drill, 2, t1, 0, 1, 112, 0, -1, 0, 0, t0b, rq]})
	pred.take({"sv": [drill, 2, t1, 0, 1, 112, 0, -1, 0, 0, t0b, rq]}, sim)
	pred.plan(sim, sched, t0b + 200)
	check(sd.seq == 2 and sd.last_t == BeltSched.put_tick(rq, 0, t0b, 1), nm + ": a miss's parameters taken: next put %d (want %d)" % [sd.last_t, BeltSched.put_tick(rq, 0, t0b, 1)])
	var c := pred.summary()
	check(int(c["predicted"]) >= 3, nm + ": counted: %s" % c)
	return [firsts]


## (P8) The sv of a put the simulation hasn't reached (the update that carries it lets the simulation step there):
## kept with its source, given to the put as it is planned, adopted in place; no lane read anywhere.
func _case_sv_before_put(sim: RefCounted, nm: String) -> Array:
	_setup(sim)
	sim.load_lane(DROP, 1, PackedInt64Array())
	sim.step_to(2)
	var sched := BeltSched.new()
	var pred := BeltPredict.new()
	var rq := 16777216 / 120
	var drill := 116 * 8 + 1
	sched.take({"ss": [drill, 1, DROP, 120, ITEM, 1, rq, 0, 0, 1, 0]})
	var t1 := BeltSched.put_tick(rq, 0, 0, 1)
	pred.plan(sim, sched, 10)
	sim.step_to(10)
	pred.collect(sim)
	var msg := {"sv": [drill, 1, t1, 1, 1, 120, 7001, 120, 0, 0, 0, rq]}
	sched.take(msg)
	pred.take(msg, sim)
	var sd: BeltPredict.Src = pred.src[drill]
	check(sd.pend.size() == 1, nm + ": an sv before its put is kept with its source (%d)" % sd.pend.size())
	for t in range(11, t1 + 3):
		pred.plan(sim, sched, t)
		sim.step_to(t)
		pred.collect(sim)
	var its := _items(sim)
	var g := _find(its, 7001)
	var ours := 0
	for it: Array in its:
		if int(it[0]) >= P0:
			ours += 1
	check(not g.is_empty() and ours == 0 and int(g[2]) == 120 - 2 * 8, nm + ": the sv alone adopted the put in place: %s" % [its])
	var c := pred.summary()
	check(int(c["sv_pend"]) == 1 and int(c["sv_same"]) == 1 and int(c["late"]) == 0, nm + ": counted as adopted by sv, waited for its put: %s" % c)
	# A miss's check (nothing put) before the next put: ours goes at once (pred_sv_place: the bridge saw nothing put).
	var t2 := BeltSched.put_tick(rq, 0, 0, 2)
	var miss := {"sv": [drill, 2, t2, 0, 2, 104, 0, -1, 0, 0, 0, rq]}
	sched.take(miss)
	pred.take(miss, sim)
	for t in range(t1 + 3, t2 + 3):
		pred.plan(sim, sched, t)
		sim.step_to(t)
		pred.collect(sim)
	var kept := 0
	for it: Array in _items(sim):
		if int(it[0]) >= P0:
			kept += 1
	check(kept == 0 and int(pred.summary()["removed"]) == 1, nm + ": a miss's check (nothing put) removes ours at once (%d)" % kept)
	var asks: Array = []
	pred.unverified(t2 + BeltPredict.UNVERIFIED_TICKS + 5, asks)
	check(asks.is_empty(), nm + ": a put its check named isn't asked for: %s" % [asks])
	return [_items(sim), c]


## (P8 fix round) The check naming the game's item 40 behind ours: the item goes to the game's place.
func _case_sv_place(sim: RefCounted, nm: String) -> Array:
	_setup(sim)
	sim.load_lane(DROP, 1, PackedInt64Array())
	sim.step_to(2)
	var u := P0 + 1
	sim.pred_put_at(30, DROP, u, ITEM, 1, 120)
	sim.step_to(30)
	sim.pred_sv_at(30, u, 7001, 160)
	sim.step_to(31)
	var its := _items(sim)
	var g := _find(its, 7001)
	check(_find(its, u).is_empty() and not g.is_empty() and int(g[2]) == 160 - 8, nm + ": at the game's place: %s" % [its])
	var ev := _events(sim)
	var mv := _has_ev(ev, u, BeltSim.PE_MOVED)
	check(not mv.is_empty() and int(mv[4]) == 40, nm + ": moved, signed +40: %s" % [ev])
	return [its, ev]


## (P8 fix round) The check comes before our put (ours waits, or is predicted later): the game's item goes in at its
## place on the check's tick, ours never; a check that reaches the simulation after its tick is moved on to now.
func _case_sv_first(sim: RefCounted, nm: String) -> Array:
	_setup(sim)
	sim.load_lane(DROP, 1, PackedInt64Array())
	sim.step_to(2)
	var u := P0 + 1
	sim.pred_put_at(40, DROP, u, ITEM, 1, 120)
	sim.pred_sv_at(30, u, 7001, 120)
	sim.step_to(31)
	var its := _items(sim)
	var g := _find(its, 7001)
	check(not g.is_empty() and int(g[2]) == 112, nm + ": the game's item put on the check's tick at its place: %s" % [its])
	sim.step_to(45)
	check(_find(_items(sim), u).is_empty() and sim.pred_count() == 0, nm + ": ours never put: %s" % [_items(sim)])
	var ev := _events(sim)
	var le := _has_ev(ev, u, BeltSim.PE_LATE)
	check(not le.is_empty() and int(le[3]) == -1 and int(le[4]) == 1, nm + ": counted as the check first, placed: %s" % [ev])
	# A check reaching the simulation 5 ticks after its tick: the game's place moved on before comparing.
	var u2 := P0 + 2
	sim.pred_put_at(60, DROP, u2, ITEM, 1, 120)
	sim.step_to(65)
	sim.pred_sv_at(60, u2, 7002, 160)
	sim.step_to(66)
	its = _items(sim)
	var g2 := _find(its, 7002)
	check(not g2.is_empty() and int(g2[2]) == 160 - 6 * 8, nm + ": a late check's place moved on (at 112 on 66): %s" % [its])
	return [its]


## (P8 fix round) Once the bridge says which puts go unread (sv hit + 4), a put it didn't announce isn't predicted (its read
## brings it); an announced one is.
func _case_gate(sim: RefCounted, nm: String) -> Array:
	_setup(sim)
	sim.load_lane(DROP, 1, PackedInt64Array())
	sim.step_to(2)
	var sched := BeltSched.new()
	var pred := BeltPredict.new()
	var rq := 16777216 / 120
	var drill := 116 * 8 + 1
	# (A second source, off, so the predictor knows it: the bridge's noread is shown by its sv.)
	sched.take({"ss": [drill, 1, DROP, 120, ITEM, 1, rq, 0, 0, 1, 0, 99 * 8 + 1, 1, DROP, 120, ITEM, 1, rq, 0, 0, 1, 3]})
	var t1 := BeltSched.put_tick(rq, 0, 0, 1)
	var t2 := BeltSched.put_tick(rq, 0, 0, 2)
	var t3 := BeltSched.put_tick(rq, 0, 0, 3)
	pred.plan(sim, sched, 10)
	# Put 0's check (tick 2) says put 1 goes unread (hit 5); put 1's (a hit, before the simulation reached it) says put 2
	# is read (hit 1, no + 4).
	pred.take({"sv": [drill, 1, 2, 5, 0, -1, 7000, 120, 0, 0, 0, rq]}, sim)
	pred.take({"sv": [drill, 1, t1, 1, 1, 120, 7001, 120, 0, 0, 0, rq]}, sim)
	for t in range(11, t2 + 3):
		pred.plan(sim, sched, t)
		sim.step_to(t)
		pred.collect(sim)
	check(int(pred.summary()["predicted"]) == 1 and pred.gated == 1 and not _find(_items(sim), 7001).is_empty(),
		nm + ": put 1 (announced) predicted and adopted, put 2 (to be read) not: %s, not predicted %d" % [pred.summary(), pred.gated])
	# Put 2's check says put 3 goes unread: predicted.
	pred.take({"sv": [drill, 1, t2, 5, 1, 120, 7002, 120, 0, 0, 0, rq]}, sim)
	for t in range(t2 + 3, t3 + 3):
		pred.plan(sim, sched, t)
		sim.step_to(t)
		pred.collect(sim)
	check(int(pred.summary()["predicted"]) == 2 and pred.gated == 1, nm + ": put 3 (announced unread) predicted: %s" % [pred.summary()])
	return [int(pred.summary()["predicted"]), pred.gated]


## (P8) A put nothing names (no sv, no read) for UNVERIFIED_TICKS: its lane asked for once; the item kept.
func _case_unverified(sim: RefCounted, nm: String) -> Array:
	_setup(sim)
	sim.load_lane(DROP, 1, PackedInt64Array())
	sim.step_to(2)
	var sched := BeltSched.new()
	var pred := BeltPredict.new()
	var rq := 16777216 / 120
	var drill := 116 * 8 + 1
	sched.take({"ss": [drill, 1, DROP, 120, ITEM, 1, rq, 0, 0, 1, 0]})
	var t1 := BeltSched.put_tick(rq, 0, 0, 1)
	var asks: Array = []
	for t in range(3, t1 + BeltPredict.UNVERIFIED_TICKS + 2):
		pred.plan(sim, sched, mini(t, t1 + 1))
		sim.step_to(t)
		pred.collect(sim)
		pred.unverified(t, asks)
	check(asks == [DROP], nm + ": the unverified put's lane asked for once: %s" % [asks])
	var ours := 0
	for it: Array in _items(sim):
		if int(it[0]) >= P0:
			ours += 1
	check(ours == 1, nm + ": never removed on silence alone (%d)" % ours)
	pred.unverified(t1 + 3 * BeltPredict.UNVERIFIED_TICKS, asks)
	check(asks.size() == 1 and int(pred.summary()["asks"]) == 1, nm + ": asked once only: %s" % [asks])
	return [asks, ours]


func _case_hold_cycle() -> void:
	# The predictor's held put: the put the sim made late restarts the source's cycle from it.
	var sim := BeltSim.new()
	sim.edge_mode = BeltSim.EDGE_STOP
	_setup(sim, 0)
	sim.load_lane(DROP, 1, PackedInt64Array([5001, ITEM, 0, 1, 5002, ITEM, 64, 1, 5003, ITEM, 128, 1, 5004, ITEM, 192, 1]))
	sim.step_to(2)
	var sched := BeltSched.new()
	var pred := BeltPredict.new()
	var rq := 16777216 / 120
	var drill := 116 * 8 + 1
	sched.take({"ss": [drill, 1, DROP, 120, ITEM, 1, rq, 0, -60, 1, 0]})
	var t1 := BeltSched.put_tick(rq, 0, -60, 1)
	var put_t := -1
	for t in range(3, 200):
		if t == 90:
			sim.take_uid_at(90, 5001)
		pred.plan(sim, sched, t)
		sim.step_to(t)
		pred.collect(sim)
		if put_t < 0 and _items(sim).size() == 4 and _find(_items(sim), 5001).is_empty():
			for it: Array in _items(sim):
				if int(it[0]) >= P0:
					put_t = t
	var s: BeltPredict.Src = pred.src[drill]
	check(put_t > t1 and int(pred.n[0][BeltPredict.C_HELD]) == 1, "held: put on %d after its tick %d, counted held" % [put_t, t1])
	check(s.last_t == put_t + 120 or s.last_t == put_t, "held: the cycle goes on from the put (next %d, put %d)" % [s.last_t, put_t])
	pred.plan(sim, sched, put_t + 130)
	check(s.last_t == put_t + 120, "held: next put one period after it (%d vs %d)" % [s.last_t, put_t + 120])


func _initialize() -> void:
	NativeLibrary.ensure()
	_both("appears", _case_appears)
	_both("adopt by read", _case_adopt_read)
	_both("late", _case_late)
	_both("spot taken", _case_taken)
	_both("no room", _case_no_room)
	_both("miss alone", _case_miss_alone)
	_both("old read", _case_old_read)
	_both("sv adopt", _case_sv_adopt)
	_both("predictor", _case_predictor)
	_both("sv before put (noread)", _case_sv_before_put)
	_both("unverified ask (noread)", _case_unverified)
	_both("sv puts at the game's place", _case_sv_place)
	_both("gate: only announced puts", _case_gate)
	_both("check before our put", _case_sv_first)
	_case_hold_cycle()
	# Switch off: the default, and nothing predicted without it (belt_items calls the predictor only when on).
	check(BeltItems.Job.predict == false, "--belt-verify-predict is off by default")
	check(BeltSim.new().pred_count() == 0, "a new simulation has no predictions")
	if not native_ok:
		printerr("NOTE: BeltSimNative without pred_put_at (DLL not rebuilt?): GDScript twin only")
	print("belt_predict_test: %d checks, %s%s" % [checks, "PASS" if fails == 0 else "%d FAIL" % fails, "" if native_ok else " (GDScript only)"])
	quit(1 if fails else 0)
