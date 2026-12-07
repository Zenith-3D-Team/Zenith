extends SceneTree
## belt-predict P5, client half (--belt-verify-mach): the machine chains' puts and takes predicted from the bridge's
## schedule (`bs` ss kinds 4 and 5), against both twins (GDScript belt_sim.gd and C++ BeltSimNative), each case run on
## both and their items and events compared (parity):
##   1. a take on its tick takes the game's rule's item: the hindmost on its lane the tick before (one coming onto a
##      flowing lane on that tick is not it; one at the end of a standing lane is); unsure (a line partly moving, its
##      hindmost within a step of the end): nothing taken; --belt-verify-mach-rule=old: the first rule;
##   2. a take that a read of its tick came before, or that was cancelled, takes nothing;
##   3. a put back by the check (sv) naming another item: in place (the named one within a slot takes our item's id,
##      nothing seen to change), or moved (ours back where it would now be, the named one taken);
##   4. the predictor: a chain's put on its tick at its spot; with stack 4 a stack of 4; a blocked put waits for room
##      and its cycle goes on from that put;
##   5. the predictor: a take of the rule's item, an sv naming another swaps them through the ring (counted);
##   6. the one rule against doubling with the inserters' own events (`ie`): an inserter with `ie` events is left to
##      them (nothing made, only checked); one entering the square after a put was made has that put adopted by the
##      game's item (one item), after a take was made has it put back (one item gone in all), before it was made has it
##      cancelled; one leaving (`ie` gone) is predicted again at once;
##   7. a chain handed back to polling (state 1-3) is not predicted; running again (state 0), it is;
##   8. switch off (the default): kinds 4 and 5 left alone, BeltItems.Job.mach off.
## Exits 1 on a failure.
##   godot --headless --audio-driver Dummy --path client --log-file <abs>/godot.log -s res://tests/belt_mach_predict_test.gd

const BeltSim := preload("res://scripts/world/belt_sim.gd")
const BeltSched := preload("res://scripts/world/belt_sched.gd")
const BeltPredict := preload("res://scripts/world/belt_predict.gd")
const BeltItems := preload("res://scripts/world/belt_items.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

const ITEM := 120
const LANE := 929  # unit 116 line 1: 256 long, step 8, exit at (0, 0)
const NEXT := 921
const BELT_UNIT := 116
const INS := 300  # the inserter's unit: a put chain's id INS * 8 + 4, a take chain's INS * 8 + 5
const P0 := BeltSim.PRED_UID0
const S := BeltSched.SCALE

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
		if nat.has_method("pred_take_at"):
			nat.edge_mode = BeltSim.EDGE_STOP
			out.append(nat)
			native_ok = true
	return out


## The lane; `next_len` 0: it leads nowhere (its items stand at its exit).
func _setup(sim: RefCounted, next_len := 0) -> void:
	sim.step_to(0)
	sim.set_lane(LANE, BeltSim.STRAIGHT, 256, 8, Vector2i(0, 0), Vector2i(128, 0), Vector2i(256, 0), 0, NEXT if next_len > 0 else 0)
	if next_len > 0:
		sim.set_lane(NEXT, BeltSim.STRAIGHT, next_len, 8, Vector2i(-next_len, 0), Vector2i(-next_len / 2, 0), Vector2i(0, 0), 0, 0)


## Items standing at the lane's exit: uids from 11 at these positions.
func _load(sim: RefCounted, at: int, pos: Array) -> void:
	var a := PackedInt64Array()
	for k in pos.size():
		a.append_array(PackedInt64Array([11 + k, ITEM, int(pos[k]), 1]))
	sim.load_lane(LANE, at, a)


## [uid, lane, pos, stack] of every item, sorted by uid.
func _items(sim: RefCounted) -> Array:
	var st: Array = sim.items_state()
	var out: Array = []
	for j in (st[0] as PackedInt64Array).size():
		out.append([int(st[0][j]), int(st[1][j]), int(st[2][j]), int(st[4][j]) if st.size() > 4 else 1])
	out.sort_custom(func(a: Array, b: Array) -> bool: return a[0] < b[0])
	return out


func _uids(sim: RefCounted) -> Array:
	var out: Array = []
	for it: Array in _items(sim):
		out.append(int(it[0]))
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


func _both(name: String, case: Callable) -> void:
	var res: Array = []
	for sim: RefCounted in _sims():
		var tw := "gd" if sim is BeltSim else "native"
		res.append(case.call(sim, "%s (%s)" % [name, tw]))
	if res.size() == 2:
		check(str(res[0]) == str(res[1]), "%s: twins agree\n  gd     %s\n  native %s" % [name, res[0], res[1]])


# ------------------------------------------------------------------------------------------------- the simulation

func _case_take_sparse(sim: RefCounted, nm: String) -> Array:
	_setup(sim)
	_load(sim, 1, [0, 80, 160])
	sim.step_to(2)
	var tag := P0 + 1
	sim.pred_take_at(100, LANE, tag, ITEM)
	sim.step_to(99)
	check(_uids(sim) == [11, 12, 13], nm + ": nothing taken before its tick: %s" % [_uids(sim)])
	sim.step_to(100)
	check(_uids(sim) == [11, 12], nm + ": the hindmost taken on its tick: %s" % [_uids(sim)])
	var ev := _events(sim)
	var e := _has_ev(ev, tag, BeltSim.PE_TAKEN)
	check(not e.is_empty() and int(e[3]) == 13 and int(e[2]) == 100 and (int(e[4]) & 0xFFFF) == 128 and (int(e[4]) >> 20) == ITEM,
		nm + ": PE_TAKEN names it, its place and item: %s" % [ev])
	check(sim.pred_took_count() == 1, nm + ": kept for a put back")
	return [_items(sim), ev]


func _case_take_packed(sim: RefCounted, nm: String) -> Array:
	_setup(sim)
	_load(sim, 1, [0, 64, 128, 192])
	sim.step_to(2)
	var tag := P0 + 1
	sim.pred_take_at(50, LANE, tag, 0)
	sim.step_to(50)
	check(_uids(sim) == [11, 12, 13], nm + ": the hindmost (the 4th) taken on a packed lane: %s" % [_uids(sim)])
	var ev := _events(sim)
	check(int(_has_ev(ev, tag, BeltSim.PE_TAKEN)[3]) == 14, nm + ": PE_TAKEN names it: %s" % [ev])
	# Another kind asked for: none on the lane, nothing taken.
	var tag2 := P0 + 2
	sim.pred_take_at(60, LANE, tag2, ITEM + 1)
	sim.step_to(60)
	ev = _events(sim)
	check(_uids(sim) == [11, 12, 13] and int(_has_ev(ev, tag2, BeltSim.PE_TAKE_NONE)[3]) == BeltSim.TN_EMPTY,
		nm + ": no item of its kind: nothing taken: %s" % [ev])
	return [_items(sim), ev]


func _case_take_none(sim: RefCounted, nm: String) -> Array:
	_setup(sim)
	_load(sim, 1, [0, 80])
	sim.step_to(2)
	# A read of the take's tick first: it has the game's take, ours isn't made.
	var tag := P0 + 1
	sim.load_lane(LANE, 40, PackedInt64Array([12, ITEM, 80, 1]))  # (queued before the take: as a read that came first)
	sim.pred_take_at(40, LANE, tag, 0)
	sim.step_to(41)
	var ev := _events(sim)
	check(_uids(sim) == [12] and int(_has_ev(ev, tag, BeltSim.PE_TAKE_NONE)[3]) == BeltSim.TN_READ,
		nm + ": a read first: the read's items, ours not made: %s %s" % [_uids(sim), ev])
	# Cancelled before its tick: nothing taken.
	var tag2 := P0 + 2
	sim.pred_take_at(60, LANE, tag2, 0)
	sim.pred_take_cancel(tag2)
	sim.step_to(60)
	ev = _events(sim)
	check(_uids(sim) == [12] and int(_has_ev(ev, tag2, BeltSim.PE_TAKE_NONE)[3]) == BeltSim.TN_CANCEL,
		nm + ": cancelled: nothing taken: %s" % [ev])
	return [_items(sim), ev]


func _case_untake_in_place(sim: RefCounted, nm: String) -> Array:
	_setup(sim)
	_load(sim, 1, [0, 64, 128, 192])
	sim.step_to(2)
	var tag := P0 + 1
	sim.pred_take_at(50, LANE, tag, ITEM)
	sim.step_to(50)
	_events(sim)
	# The game took 13 (the 3rd), not our 14: 13 is drawn a slot from where 14 was, the same kind: 13 takes 14's id there.
	sim.pred_untake_at(52, tag, 13)
	sim.step_to(52)
	var its := _items(sim)
	var ev := _events(sim)
	check(_uids(sim) == [11, 12, 14] and int(_find(its, 14)[2]) == 128,
		nm + ": in place: 14 where 13 was drawn, 13 gone, no item moved: %s" % [its])
	check(int(_has_ev(ev, tag, BeltSim.PE_UNTAKE)[4]) == BeltSim.UT_IN_PLACE, nm + ": UT_IN_PLACE: %s" % [ev])
	check(sim.pred_took_count() == 0, nm + ": the take's record let go")
	return [its, ev]


func _case_untake_moved(sim: RefCounted, nm: String) -> Array:
	_setup(sim)
	_load(sim, 1, [0, 100, 200])
	sim.step_to(2)
	var tag := P0 + 1
	sim.pred_take_at(50, LANE, tag, ITEM)
	sim.step_to(50)
	_events(sim)
	# The game took 11 (0), ours took 13 (200): ours back at 200, 11 taken.
	sim.pred_untake_at(53, tag, 11)
	sim.step_to(53)
	var its := _items(sim)
	var ev := _events(sim)
	check(_uids(sim) == [12, 13] and int(_find(its, 13)[2]) == 128, nm + ": moved: 13 back where it stood (128), 11 gone: %s" % [its])
	check(int(_has_ev(ev, tag, BeltSim.PE_UNTAKE)[4]) == BeltSim.UT_MOVED, nm + ": UT_MOVED: %s" % [ev])
	return [its, ev]


func _case_untake_moving(sim: RefCounted, nm: String) -> Array:
	# Put back on a moving lane: where it would now be (beside the item it had in front, as far as that moved since).
	_setup(sim, 4096)
	sim.load_lane(LANE, 60, PackedInt64Array([21, ITEM, 40, 1, 22, ITEM, 120, 1]))
	sim.step_to(61)
	var tag2 := P0 + 2
	sim.pred_take_at(62, LANE, tag2, ITEM)
	sim.step_to(62)
	var gone := _events(sim)
	check(int(_has_ev(gone, tag2, BeltSim.PE_TAKEN)[3]) == 22, nm + ": took the hindmost (22): %s" % [gone])
	sim.pred_untake_at(63, tag2, 0)
	sim.step_to(63)
	var it := _find(_items(sim), 22)
	var b := _find(_items(sim), 21)
	check(not it.is_empty() and not b.is_empty() and int(it[2]) - int(b[2]) == 80,
		nm + ": put back as far as its lane moved since, 80 behind 21: %s %s" % [it, b])
	return [_items(sim)]


const UP := 937  # unit 117 line 1: feeds LANE


func _case_take_edge(sim: RefCounted, nm: String) -> Array:
	# A flowing line: an item comes onto the lane from the belt behind on the take's tick: not the one taken.
	_setup(sim, 4096)
	sim.set_lane(UP, BeltSim.STRAIGHT, 256, 8, Vector2i(256, 0), Vector2i(384, 0), Vector2i(512, 0), 0, LANE)
	sim.load_lane(LANE, 70, PackedInt64Array([41, ITEM, 100, 1]))
	sim.load_lane(UP, 70, PackedInt64Array([42, ITEM, 4, 1]))
	sim.step_to(70)
	var tag := P0 + 1
	sim.pred_take_at(71, LANE, tag, ITEM)
	sim.step_to(71)
	var ev := _events(sim)
	check(int(_has_ev(ev, tag, BeltSim.PE_TAKEN)[3]) == 41, nm + ": flowing: the one coming on this tick is not taken, the hindmost before is: %s" % [ev])
	return [_items(sim), ev]


func _case_take_standing_edge(sim: RefCounted, nm: String) -> Array:
	_setup(sim)
	sim.set_lane(LANE, BeltSim.STRAIGHT, 264, 8, Vector2i(0, 0), Vector2i(132, 0), Vector2i(264, 0), 0, 0)
	_load(sim, 1, [0, 64, 128, 192, 256])
	sim.step_to(200)
	var tag := P0 + 1
	sim.pred_take_at(201, LANE, tag, ITEM)
	sim.step_to(201)
	var ev := _events(sim)
	check(int(_has_ev(ev, tag, BeltSim.PE_TAKEN)[3]) == 15, nm + ": standing: the hindmost at the lane's end taken: %s" % [ev])
	return [_items(sim), ev]


func _setup_partly(sim: RefCounted, at: int) -> void:
	# A line partly moving: the lane's front item standing at its end (it leads nowhere), an item coming onto it from
	# the belt behind on the next tick, within a step of the lane's end.
	_setup(sim)
	sim.set_lane(UP, BeltSim.STRAIGHT, 256, 8, Vector2i(256, 0), Vector2i(384, 0), Vector2i(512, 0), 0, LANE)
	sim.load_lane(LANE, at, PackedInt64Array([51, ITEM, 0, 1]))
	sim.load_lane(UP, at, PackedInt64Array([52, ITEM, 2, 1]))


func _case_take_unsure(sim: RefCounted, nm: String) -> Array:
	_setup_partly(sim, 300)
	sim.step_to(300)
	var tag2 := P0 + 2
	sim.pred_take_at(301, LANE, tag2, ITEM)
	sim.step_to(301)
	var ev2 := _events(sim)
	var tn := _has_ev(ev2, tag2, BeltSim.PE_TAKE_NONE)
	check(not tn.is_empty() and int(tn[3]) == BeltSim.TN_UNSURE and _uids(sim) == [51, 52],
		nm + ": a line partly moving, its hindmost at the end: unsure, nothing taken: %s %s" % [ev2, _uids(sim)])
	return [_items(sim), ev2]


func _case_take_rule_old(sim: RefCounted, nm: String) -> Array:
	_setup(sim)
	sim.set("take_rule_old", true)
	_load(sim, 1, [0, 80, 160])
	sim.step_to(2)
	var tag := P0 + 1
	sim.pred_take_at(10, LANE, tag, ITEM)
	sim.step_to(10)
	check(_uids(sim) == [12, 13], nm + ": --belt-verify-mach-rule=old: the front one, as the first rule: %s" % [_uids(sim)])
	sim.set("take_rule_old", false)
	return [_items(sim)]


func _case_pred_unsure(sim: RefCounted, nm: String) -> Array:
	# The predictor: an unsure take removes nothing; the check names the item and that one goes then.
	_setup_partly(sim, 2)
	sim.step_to(2)
	var ps := _pred()
	var pred: BeltPredict = ps[0]
	var sched: BeltSched = ps[1]
	sched.take({"ss": _ss(5, 0, ITEM, 1, 96, 3)})
	_drive(sim, pred, sched, 3, 3)
	check(_uids(sim) == [51, 52] and int(pred.summary()["take_unsure"]) == 1, nm + ": unsure: nothing removed: %s %s" % [_uids(sim), pred.summary()])
	var sv := [INS * 8 + 5, 1, 3, 1, 1, 0, 52, 255, 0, 0, 2, S / 96]
	pred.take({"sv": sv}, sim)
	_drive(sim, pred, sched, 4, 5)
	check(_uids(sim) == [51] and int(pred.summary()["take_named"]) == 1, nm + ": the check names 52: it goes, a tick late: %s" % [_uids(sim)])
	return [_items(sim), pred.summary()["take_unsure"]]


# ------------------------------------------------------------------------------------------------- the predictor

## A predictor with the mach switch on, a schedule and a chain record.
func _pred() -> Array:
	BeltPredict.mach = true
	return [BeltPredict.new(), BeltSched.new()]


## ss record of a chain: kind, lane, spot, item, stack, a put every `per` ticks, first on `first`, seq, state.
func _ss(kind: int, lp: int, item: int, stack: int, per: int, first: int, seq := 1, state := 0) -> Array:
	var rq := S / per
	# put_tick(k=1) = t0 + floor((S - p0) / rq) + 2 with p0 0: t0 = first - per - 2.
	return [INS * 8 + kind, kind, LANE, lp, item, stack, rq, 0, first - per - 2, seq, state]


func _drive(sim: RefCounted, pred: Object, sched: Object, from: int, to: int, each := Callable()) -> void:
	for t in range(from, to + 1):
		if each.is_valid():
			each.call(t)
		pred.plan(sim, sched, t)
		sim.step_to(t)
		pred.collect(sim)


func _case_pred_put(sim: RefCounted, nm: String) -> Array:
	_setup(sim, 4096)
	sim.load_lane(LANE, 1, PackedInt64Array())
	sim.step_to(2)
	var ps := _pred()
	var pred: BeltPredict = ps[0]
	var sched: BeltSched = ps[1]
	sched.take({"ss": _ss(4, 120, ITEM, 4, 96, 100)})
	_drive(sim, pred, sched, 3, 99)
	check(_items(sim).is_empty(), nm + ": nothing before the put's tick")
	_drive(sim, pred, sched, 100, 100)
	var its := _items(sim)
	check(its.size() == 1 and int(its[0][0]) >= P0 and int(its[0][2]) == 120,
		nm + ": on its tick at its spot: %s" % [its])
	# (Its stack, by a take of it: PE_TAKEN's b has it.)
	sim.pred_take_at(101, LANE, P0 + 900, 0)
	sim.step_to(101)  # (not pred.collect: its events read here)
	var te: Array = []
	for e: Array in _events(sim):
		if int(e[0]) == P0 + 900:
			te = e
	check(not te.is_empty() and int(te[3]) == int(its[0][0]) and ((int(te[4]) >> 16) & 15) == 4,
		nm + ": a stack of 4 (a stack inserter's, from ss): %s" % [te])
	_drive(sim, pred, sched, 102, 196)
	check(_items(sim).size() == 1 and int(_items(sim)[0][2]) == 120, nm + ": the next one a period on: %s" % [_items(sim)])
	var c := pred.summary()
	check(int(c["mach_put"]) == 2 and int(pred.n[2][BeltPredict.C_PRED]) == 2, nm + ": counted as the chains' puts: %s" % [c])
	return [_items(sim), c["mach_put"]]


func _case_pred_blocked(sim: RefCounted, nm: String) -> Array:
	_setup(sim)
	# A packed lane standing at its exit: no room at the spot.
	_load(sim, 1, [0, 64, 128, 192])
	sim.step_to(2)
	var ps := _pred()
	var pred: BeltPredict = ps[0]
	var sched: BeltSched = ps[1]
	sched.take({"ss": _ss(4, 120, ITEM, 1, 70, 50)})
	var put_t := [-1]
	var take_front := func(t: int) -> void:
		if t == 90:
			sim.take_uid_at(90, 14)  # (room at the back: the hand puts the tick room comes)
	_drive(sim, pred, sched, 3, 100, take_front)
	for it: Array in _items(sim):
		if int(it[0]) >= P0:
			put_t[0] = 1
	var s: BeltPredict.Src = pred.src[INS * 8 + 4]
	check(put_t[0] == 1 and int(pred.n[2][BeltPredict.C_HELD]) == 1, nm + ": held for room, then put: %s" % [_items(sim)])
	var put_at := s.last_t
	check((put_at == 90 or put_at == 91) and s.t0 == put_at - 1, nm + ": put the tick room came, its cycle goes on from that put (last %d, t0 %d)" % [s.last_t, s.t0])
	pred.plan(sim, sched, put_at + 80)
	check(s.last_t == put_at + 70, nm + ": the next a period after it: %d" % s.last_t)
	return [_items(sim), s.last_t]


func _case_pred_take_swap(sim: RefCounted, nm: String) -> Array:
	_setup(sim)
	_load(sim, 1, [0, 64, 128, 192])
	sim.step_to(2)
	var ps := _pred()
	var pred: BeltPredict = ps[0]
	var sched: BeltSched = ps[1]
	sched.take({"ss": _ss(5, 0, ITEM, 1, 96, 100)})
	_drive(sim, pred, sched, 3, 100)
	check(_uids(sim) == [11, 12, 13], nm + ": the rule's item (the 4th) taken on its tick: %s" % [_uids(sim)])
	# The bridge's check: the game took 11 (the front one, 192 away): ours back, 11 taken.
	var sv := [INS * 8 + 5, 1, 100, 1, 3, 64, 11, 0, 0, 0, 2, S / 96]
	sched.take({"sv": sv})
	pred.take({"sv": sv}, sim)
	_drive(sim, pred, sched, 101, 104)
	check(_uids(sim) == [12, 13, 14], nm + ": swapped through the ring: 14 back, 11 gone: %s" % [_uids(sim)])
	var c := pred.summary()
	check(int(c["mach_take"]) == 1 and int(c["take_swapped"]) == 1 and int(c["take_swap_moved"]) == 1, nm + ": counted: %s" % [c])
	# Next take (196): the check names the 3rd from the front this time: in place.
	for u: int in _uids(sim):
		sim.take_item(u, true)
	sim.load_lane(LANE, 150, PackedInt64Array([31, ITEM, 0, 1, 32, ITEM, 64, 1, 33, ITEM, 128, 1, 34, ITEM, 192, 1]))
	_drive(sim, pred, sched, 105, 196)
	check(_uids(sim) == [31, 32, 33], nm + ": the 4th taken again: %s" % [_uids(sim)])
	var sv2 := [INS * 8 + 5, 1, 196, 1, 3, 0, 33, 128, 0, 0, 2, S / 96]
	pred.take({"sv": sv2}, sim)
	_drive(sim, pred, sched, 197, 198)
	var its := _items(sim)
	check(_uids(sim) == [31, 32, 34] and int(_find(its, 34)[2]) == 128, nm + ": in place: 34 where 33 was drawn: %s" % [its])
	c = pred.summary()
	check(int(c["take_swapped"]) == 2 and int(c["take_swap_moved"]) == 1, nm + ": one moved, one in place: %s" % [c])
	# A check naming the item ours took: confirmed.
	_drive(sim, pred, sched, 199, 292)
	var took := _uids(sim)
	var gone := -1
	for u: int in [31, 32, 34]:
		if not took.has(u):
			gone = u
	var sv3 := [INS * 8 + 5, 1, 292, 1, 2, 0, gone, 0, 0, 0, 2, S / 96]
	pred.take({"sv": sv3}, sim)
	_drive(sim, pred, sched, 293, 294)
	c = pred.summary()
	check(gone > 0 and int(c["take_same"]) == 1 and _uids(sim) == took, nm + ": the check names ours: confirmed, nothing moves: %s" % [c])
	return [_items(sim), c["take_swapped"], c["take_same"]]


func _case_ie_rule(sim: RefCounted, nm: String) -> Array:
	_setup(sim, 4096)
	sim.load_lane(LANE, 1, PackedInt64Array())
	sim.step_to(2)
	var ps := _pred()
	var pred: BeltPredict = ps[0]
	var sched: BeltSched = ps[1]
	sched.take({"ss": _ss(4, 120, ITEM, 1, 60, 100)})
	# Inside the hands' square: its `ie` events came (a pick on 80): ours left to them, nothing made.
	pred.note_ie(sim, INS, 80, true)
	_drive(sim, pred, sched, 3, 100)
	check(_items(sim).is_empty() and sim.pred_count() == 0, nm + ": an inserter with `ie` events: nothing made: %s" % [_items(sim)])
	# Its own put arrives (as belt_items.gd: the predictor told first, then the simulation's put).
	pred.note_ie(sim, INS, 100, false, 7001, 120)
	sim.put_at(100, LANE, 7001, ITEM, 1, 120, INS)
	_drive(sim, pred, sched, 101, 102)
	var c := pred.summary()
	check(_uids(sim) == [7001] and int(c["ie_live"]) == 1 and int(c["ie_verified"]) == 1,
		nm + ": its `ie` put is the one item, our plan checked against it: %s %s" % [_uids(sim), c])
	# It leaves the square (`ie` gone): predicted again at once.
	pred.note_ie(sim, INS, 110, false, 0, -1, true)
	_drive(sim, pred, sched, 103, 160)
	var made := 0
	for it: Array in _items(sim):
		if int(it[0]) >= P0:
			made += 1
	check(made == 1, nm + ": `ie` gone: the next put (160) made by the predictor: %s" % [_items(sim)])
	# It enters the square after a put was made: its `ie` put adopts ours, no second item.
	_drive(sim, pred, sched, 161, 220)
	var prov := -1
	for it: Array in _items(sim):
		if int(it[0]) >= P0 and int(it[2]) >= 100:
			prov = int(it[0])
	pred.note_ie(sim, INS, 220, false, 7002, 120)
	sim.put_at(220, LANE, 7002, ITEM, 1, 120, INS)
	_drive(sim, pred, sched, 221, 222)
	var n7002 := 0
	for it: Array in _items(sim):
		if int(it[2]) >= 90 and int(it[2]) <= 120:
			n7002 += 1
	c = pred.summary()
	check(prov > 0 and not _uids(sim).has(prov) and _uids(sim).has(7002) and n7002 == 1 and int(c["ie_conflict"]) == 1,
		nm + ": entering after a put was made: adopted by the game's item, one item there: %s %s" % [_items(sim), c])
	return [_items(sim), c["ie_live"], c["ie_conflict"]]


func _case_ie_take(sim: RefCounted, nm: String) -> Array:
	_setup(sim)
	_load(sim, 1, [0, 80, 160])
	sim.step_to(2)
	var ps := _pred()
	var pred: BeltPredict = ps[0]
	var sched: BeltSched = ps[1]
	sched.take({"ss": _ss(5, 0, ITEM, 1, 96, 100)})
	_drive(sim, pred, sched, 3, 100)
	check(_uids(sim) == [11, 12], nm + ": ours made (the hindmost): %s" % [_uids(sim)])
	# It enters the square: its own take (the hand at 80) arrives for 100: ours back, its own made: one item gone.
	pred.note_ie(sim, INS, 100, true)
	sim.take_at(100, BELT_UNIT, ITEM, 1, 80, 0, INS)
	_drive(sim, pred, sched, 101, 102)
	check(_uids(sim).size() == 2 and _uids(sim).has(13), nm + ": ours put back, the `ie` take's own: one gone in all: %s" % [_uids(sim)])
	# Its takes while it is the events' (its last event within 3 periods, 288 ticks: 196, 292, 388): none made.
	var kept := _uids(sim)
	_drive(sim, pred, sched, 103, 483)
	check(_uids(sim) == kept and int(pred.summary()["ie_live"]) == 3, nm + ": the events': its next takes not made: %s %s" % [_uids(sim), pred.summary()])
	# Past that (484) ours is made again; its `ie` told before the step: cancelled.
	var before := _uids(sim)
	pred.plan(sim, sched, 484)
	pred.note_ie(sim, INS, 482, true)
	sim.step_to(484)
	pred.collect(sim)
	var c := pred.summary()
	check(_uids(sim) == before and int(c["ie_conflict"]) == 2, nm + ": the `ie` before ours was made: cancelled: %s %s" % [_uids(sim), c])
	return [_items(sim), c["ie_conflict"], c["ie_live"]]


func _case_polled(sim: RefCounted, nm: String) -> Array:
	_setup(sim, 4096)
	sim.load_lane(LANE, 1, PackedInt64Array())
	sim.step_to(2)
	var ps := _pred()
	var pred: BeltPredict = ps[0]
	var sched: BeltSched = ps[1]
	sched.take({"ss": _ss(4, 120, ITEM, 1, 60, 100, 1, 1)})
	_drive(sim, pred, sched, 3, 200)
	check(_items(sim).is_empty(), nm + ": a chain handed back to polling (state 1): not predicted: %s" % [_items(sim)])
	sched.take({"ss": _ss(4, 120, ITEM, 1, 60, 220, 2, 0)})
	_drive(sim, pred, sched, 201, 220)
	check(_items(sim).size() == 1, nm + ": running again (state 0, new seq): predicted: %s" % [_items(sim)])
	# Handed back again by an sv (blocked): no more puts.
	var sv := [INS * 8 + 4, 3, 230, 0, 1, 0, 0, -1, 1, 0, 0, 0]
	sched.take({"sv": sv})
	_drive(sim, pred, sched, 221, 400)
	var made := 0
	for it: Array in _items(sim):
		if int(it[0]) >= P0:
			made += 1
	check(made == 1, nm + ": its sv says blocked: no prediction from then: %s" % [_items(sim)])
	return [_items(sim)]


func _case_off(sim: RefCounted, nm: String) -> Array:
	_setup(sim, 4096)
	_load(sim, 1, [0, 80])
	sim.step_to(2)
	BeltPredict.mach = false
	var pred := BeltPredict.new()
	var sched := BeltSched.new()
	sched.take({"ss": _ss(4, 120, ITEM, 1, 60, 100) + _ss(5, 0, ITEM, 1, 60, 100)})
	_drive(sim, pred, sched, 3, 300)
	check(sim.pred_count() == 0 and pred.summary()["predicted"] == 0, nm + ": switch off: chains left alone")
	return [_uids(sim)]


func _initialize() -> void:
	NativeLibrary.ensure()
	_both("take sparse", _case_take_sparse)
	_both("take packed", _case_take_packed)
	_both("take none", _case_take_none)
	_both("untake in place", _case_untake_in_place)
	_both("untake moved", _case_untake_moved)
	_both("take edge (flowing)", _case_take_edge)
	_both("take edge (standing)", _case_take_standing_edge)
	_both("take unsure", _case_take_unsure)
	_both("untake moving", _case_untake_moving)
	_both("take rule old", _case_take_rule_old)
	_both("predictor unsure", _case_pred_unsure)
	_both("predictor put", _case_pred_put)
	_both("predictor blocked", _case_pred_blocked)
	_both("predictor take swap", _case_pred_take_swap)
	_both("ie rule (puts)", _case_ie_rule)
	_both("ie rule (takes)", _case_ie_take)
	_both("polled", _case_polled)
	_both("switch off", _case_off)
	BeltPredict.mach = false
	check(BeltItems.Job.mach == false, "--belt-verify-mach is off by default")
	if not native_ok:
		printerr("NOTE: BeltSimNative without pred_take_at (DLL not rebuilt?): GDScript twin only")
	print("belt_mach_predict_test: %d checks, %s%s" % [checks, "PASS" if fails == 0 else "%d FAIL" % fails, "" if native_ok else " (GDScript only)"])
	quit(1 if fails else 0)
