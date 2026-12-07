extends RefCounted
## (--belt-verify-predict, belt-predict P3) The client's own drills' puts: from the bridge's schedule (`bs` ss, kept by
## belt_sched.gd) each source (a drill, its productivity bar) puts a predicted item into the belt simulation on the
## tick and at the lane and place the game's item is first on its belt (BeltSim.pred_put_at, an id of our own past
## the game's), by the game's put rules there (the sim: a taken spot puts it behind the item in front, no room waits
## for room and the cycle goes on from that put). The game's item takes its id where it is when a read of the lane
## (`sl`) or the bridge's check (`sv`) names it; a predicted item goes only when the game says twice it isn't there
## (the check's miss and a read, or two reads). A miss's new parameters (in its `sv`) are taken at once; a source a
## read found wrong is not predicted again until new parameters come. Measured on Factorio 2.1.24 (PROGRESS.md
## belt-sched): the item is first on the belt at the read of t0 + floor((k * 2^24 - prog0) / rate) + 2; when a drill's
## two bars wrap on one read one item comes then, the other a tick later (64 behind) and both go on a tick later.
## With --belt-verify-predict-log a line once a second: predicted, adopted in place, adopted with a move (mean, worst
## distance), late (the game's read came first), removed, held for room, found absent, left, by kind.
## (belt-predict P8, the bridge's `/f3d-bs sched_noread` with hello `sp`) A drop lane is then no longer read at each put:
## the predicted item is the drawn one till the check's `sv` (sent for every put) names the game's: an `sv` that comes
## before the simulation reached its put waits with its source (`pend`) and goes in with the put; a put no `sv` or read
## named for UNVERIFIED_TICKS has its lane asked for once (`bre`, unverified), never removed on silence alone.
## The line then gains: sv taken, adopted by sv in place / moved, sv that waited for their put, unverified asks.
## (--belt-verify-mach, belt-predict P5 client half; off by default, needs --belt-verify-predict) Machine chains too (`ss`
## kinds 4 and 5, the bridge's `/f3d-bs sched_mach`): a put (kind 4) as a drill's (its stack from `ss`); a take (kind 5)
## takes on its tick the item the game's rule takes off the client's lane (BeltSim.pred_take_at: the hindmost of its lane
## the tick before; unsure ones left to the check), the take kept (the sim's own ring of takes, and RING here) till the check (`sv`)
## names the game's: another item, and ours goes back where it would now be and the named one goes (BeltSim.pred_untake_at:
## in place, unseen, when the named one is drawn within a slot of it and of its kind). One rule against doubling with the
## inserters' own events (`ie`, the hands' square): an inserter with an `ie` event within LIVE_PERIODS of its periods
## (LIVE_MIN ticks at least) before the planned tick, and no `ie` gone since, is the events': the predictor only checks
## its events against them (pred.ie_verified / ie_off); an `ie` event that comes after a put or take was made adopts the
## put (no second item) or cancels / puts back the take (pred.ie_conflict). Chains in states 1-3 (handed back to polling)
## are not predicted till an `ss`/`sv` says 0 again. Off: kinds 4 and 5 are left alone (before P5 the drill predictor
## took them for drills' puts when the bridge's sched_mach was on).
## (P8 fix round) The bridge says in each put's `sv` (`hit` + 4) whether the source's next put goes without a read; once
## it has said so for any source, a source's put is predicted only when announced (`--belt-verify-predict-gate`, on): a
## put the bridge reads comes with its read, and a prediction there only stood down (late) or doubled it. A check
## saying nothing was put removes the prediction at once and one naming the game's item puts it at the game's place
## (BeltSim.pred_sv_place). `sv d` in the line: the signed places (the game's minus ours, 1/256) of sv adoptions, by 8s.

const Switches := preload("res://scripts/switches.gd")
const BeltSched := preload("res://scripts/world/belt_sched.gd")
const BeltSim := preload("res://scripts/world/belt_sim.gd")
const BeltVerifyStats := preload("res://scripts/world/belt_verify_stats.gd")

static var log_on := Switches.on("--belt-verify-predict-log", false)
static var gate := Switches.on("--belt-verify-predict-gate")
## (--belt-verify-drill-drift, G4b) Compare drill `sv[4..5]` (count, front) against `sim` at `sv[2]` and ask `bre` on drift.
static var drill_drift := Switches.on("--belt-verify-drill-drift", false)
const DRIFT_ASK_TICKS := 120

const KIND_DRILL := 1
const KIND_BONUS := 6
const KIND_PUT := 4  # (P5) an inserter putting a machine's products on a belt
const KIND_TAKE := 5  # (P5) an inserter taking from a belt into a machine
const LIVE_MIN := 120  # (P5) ticks an inserter's last `ie` event keeps it the events' at least
const LIVE_PERIODS := 3  # (P5) and this many of its chain's periods
const IE_TOL := 2  # (P5) an `ie` event within this of a planned one verifies it
## Ring entries' modes (P5): made in the simulation, left to the inserter's `ie` events (verify only), a take of the
## item an sv named before it was made.
const M_MADE := 0
const M_IE := 1
const M_NAMED := 2

## (--belt-verify-mach) Machine chains predicted too: belt_items.gd sets it (command line, debug menu).
static var mach := false
## (--belt-verify-loader, belt-predict P4 client half) Loaders too (`ss` kinds 2 and 3, the bridge's `/f3d-bs
## sched_loader`): not planned put by put here but run inside the simulation's step (BeltSim.loader_set: a fill puts on
## both lanes by the game's rule, a drain takes what reaches its end), set from each source's `ss` / `sv` state (running:
## state 0) and item; an `sv` sent unread (`hit` + 8, the bridge's sched_noread for a client saying `spl`) carries the
## puts a lane since the check before (in `lane count`) and lane 2's newest item (in `front pos`), lane 1's in `new uid`:
## BeltSim.loader_sv_at checks our count and gives the newest put of each lane the game's id. belt_items.gd sets it.
static var loader := false
const KIND_FILL := 2
const KIND_DRAIN := 3
const SV_UNREAD := 8
## (P4) loader source id -> [lane key, kind, item, state] as last given to the simulation
var ldr_set := {}
## (P4) the simulation's [puts, takes, adopted, misses] at the last report, and the unread checks taken
var ldr_last := PackedInt64Array([0, 0, 0, 0])
var ldr_sv := 0
const RING := 8
const LOG_MSEC := 1000
const PLAN_MAX := 4  # puts a source is given in one plan at most
const UNVERIFIED_TICKS := 120  # (P8) a put no sv or read named this long: its lane asked for once
const PEND_MAX := 8  # (P8) sv kept per source waiting for their put

class Src:
	var id := 0
	var kind := 0
	var seq := -1
	var key := 0
	var lp := -1
	var item := 0
	var stack := 1
	var rq := 0
	var p0q := 0
	var t0 := 0
	var k := -1  # the next put's number by these parameters (-1: worked out at the next plan)
	var shift := 0  # ticks its puts come later than the parameters say (a pair's wrap together)
	var last_t := -1  # the last predicted put's tick
	var suspend := false  # a read found a prediction wrong: none till new parameters
	var ring: Array = []  # [uid (a take's tag), tick, made (0/1), checked (0/1), asked (0/1), mode (M_*), taken uid, the game's an sv named before it was made] of its last RING predictions
	var pend: Array = []  # (P8) [tick, game uid, its pos] of sv that came before their put was planned
	var go := false  # (P8 gate) the bridge said the puts after go_t go unread (predict them)
	var go_prev := false  # (P8 gate) what it said for the puts up to go_t
	var go_t := -1

	func period() -> float:
		return float(BeltSched.SCALE) / float(maxi(1, rq))

var src := {}  # id -> Src
var uid_src := {}  # predicted uid -> source id
var sv_guid := {}  # (P8) predicted uid -> the game's uid an sv gave it (adoptions counted as the sv's)
var asked_lane := {}  # (P8) lane key -> sim tick it was last asked for as unverified
var _drift_pend: Array = []  # (G4b) [key, tick, count, front] waiting for sim.tick to reach `tick`
var _drift_asked := {}  # (G4b) lane key -> sim tick last asked for drill drift
var _drift_asks: Array = []  # (G4b) lane keys queued for bre
var drift_asks_total := 0
var noread_seen := false  # (P8 gate) an sv said a next put goes unread: the bridge's sched_noread is in force
var sv_hist := {}  # (P8) signed sv adoption distance, by 8s -> count
var gated := 0  # (P8 gate) puts not predicted: the bridge reads them
var ie_at := {}  # (P5) inserter unit -> the tick of its last `ie` event (erased by its `ie` gone)
var _seq := 0
var _log_at := 0
## Counters by kind (0 drill, 1 productivity): predicted, same, moved, moved_sum, moved_max, late, removed, held,
## held_ticks, absent, left; (P8) sv taken, adopted by sv in place, by sv moved, sv waited for their put, unverified asks,
## checked before our put, the game's item put by the check;
## (P5) takes made, takes with nothing to take, takes the sv confirmed, swaps in place, swaps moved (put back + taken),
## takes of the item an sv named first, left to `ie` (verify only), `ie` events at a planned tick, `ie` events off it,
## `ie` events after a put or take was made, puts back with nothing named, takes the simulation couldn't call (unsure). By kind: 0 drill, 1 productivity, 2 put, 3 take.
const NC := 30
var n := [_zeros(), _zeros(), _zeros(), _zeros()]
const C_PRED := 0
const C_SAME := 1
const C_MOVED := 2
const C_MSUM := 3
const C_MMAX := 4
const C_LATE := 5
const C_REMOVED := 6
const C_HELD := 7
const C_HTICKS := 8
const C_ABSENT := 9
const C_LEFT := 10
const C_SV := 11
const C_SV_SAME := 12
const C_SV_MOVED := 13
const C_SV_PEND := 14
const C_ASK := 15
const C_TAKEN := 16
const C_TNONE := 17
const C_TSAME := 18
const C_SWAP_IN := 19
const C_SWAP_MOVED := 20
const C_TNAMED := 21
const C_LIVE := 22
const C_IE_OK := 23
const C_IE_OFF := 24
const C_IE_CONFLICT := 25
const C_BACK := 26
const C_UNSURE := 27  # (takes the simulation couldn't call: nothing taken till the check names the item)
const C_LATE_SV := 28  # (P8) a check came before our put was made (it waited for room the game had)
const C_SV_PLACED := 29  # (P8) ... and the game's item went in at its place instead


static func _zeros() -> PackedInt64Array:
	var a := PackedInt64Array()
	a.resize(NC)
	a.fill(0)
	return a


static func _ki(kind: int) -> int:
	match kind:
		KIND_BONUS:
			return 1
		KIND_PUT:
			return 2
		KIND_TAKE:
			return 3
	return 0


static func is_mach(kind: int) -> bool:
	return kind == KIND_PUT or kind == KIND_TAKE


func _count(kind: int, c: int, v := 1) -> void:
	var a: PackedInt64Array = n[_ki(kind)]
	a[c] += v
	n[_ki(kind)] = a


func _rebase(s: Src, r: PackedInt64Array) -> void:
	s.kind = int(r[0])
	s.key = int(r[1])
	s.lp = int(r[2])
	s.item = int(r[3])
	s.stack = maxi(1, int(r[4]))
	s.rq = int(r[5])
	s.p0q = int(r[6])
	s.t0 = int(r[7])
	s.seq = int(r[8])
	s.k = -1
	s.shift = 0
	s.suspend = false


## Before the simulation steps to `to`: the sources' puts on ticks the simulation hasn't stepped yet, up to `to`.
func plan(sim: Object, sched: BeltSched, to: int) -> void:
	var from := int(sim.tick) + 1
	for id: int in src.keys():
		if not sched.sources.has(id):
			src.erase(id)
	var order: Array = sched.sources.keys()
	order.sort()  # (a drill's bar, unit * 8 + 1, before its productivity bar, unit * 8 + 6)
	if loader or not ldr_set.is_empty():
		_loaders(sim, sched, order)
	for id: int in order:
		var r: PackedInt64Array = sched.sources[id]
		var s: Src = src.get(id)
		if s == null:
			s = Src.new()
			s.id = id
			src[id] = s
		var chain := is_mach(int(r[0]))
		if chain and not mach:
			continue  # (P5 off: the chains are not drills' puts)
		if int(r[8]) != s.seq:
			_rebase(s, r)
		# (A take's item may be 0: any kind on its lane.)
		if int(r[9]) != 0 or s.suspend or s.key <= 0 or s.lp < 0 or (s.item <= 0 and s.kind != KIND_TAKE) or s.rq <= 0:
			continue
		if not chain and s.kind != KIND_DRILL and s.kind != KIND_BONUS:
			continue  # (planned puts are drills' and, with P5, the chains': other kinds are not puts of this kind)
		if not s.ring.is_empty():
			var last: Array = s.ring[s.ring.size() - 1]
			if int(last[2]) == 0 and int(last[1]) < from:
				continue  # (its last put waits for room: the next is known only from that put)
		var per := s.period()
		if s.k < 0:
			s.k = maxi(1, floori(float((from - 2 - s.t0) * s.rq + s.p0q) / float(BeltSched.SCALE)))
		var made := 0
		var guard := 0
		while made < PLAN_MAX and guard < PLAN_MAX + 64:
			guard += 1
			var t := BeltSched.put_tick(s.rq, s.p0q, s.t0, s.k) + s.shift
			if t < from or (s.last_t >= 0 and float(t) <= float(s.last_t) + per * 0.5):
				s.k += 1
				continue
			if s.kind == KIND_BONUS:
				var d: Src = src.get(id - KIND_BONUS + KIND_DRILL)
				if d != null and d.last_t == t:
					# (Both bars wrap on one read: ours comes a tick later, and both go on a tick later.)
					t += 1
					s.shift += 1
					d.shift += 1
			if t > to:
				break
			if gate and noread_seen and not chain and not (s.go if t > s.go_t else s.go_prev):
				# (Not announced as unread: the bridge reads this put, its read brings the game's item.)
				s.last_t = t
				s.k += 1
				gated += 1
				continue
			_seq += 1
			var uid := BeltSim.PRED_UID0 + _seq
			var ent := [uid, t, 0, 0, 0, M_MADE, 0, 0]
			s.last_t = t
			s.k += 1
			if chain and _live(s, t):
				# (P5: its inserter's own `ie` events are coming: they win, ours only checks them.)
				ent[2] = 1
				ent[5] = M_IE
				_count(s.kind, C_LIVE)
			elif s.kind == KIND_TAKE:
				var named := _pending_take(s, t)
				if named > 0:
					# (The check named the game's item before the take was made: that one goes.)
					sim.take_uid_at(t, named)
					ent[2] = 1
					ent[3] = 1
					ent[5] = M_NAMED
					ent[6] = named
					_count(s.kind, C_TNAMED)
				else:
					sim.pred_take_at(t, s.key, uid, s.item)
					uid_src[uid] = id
			else:
				sim.pred_put_at(t, s.key, uid, s.item, s.stack, s.lp)
				uid_src[uid] = id
			s.ring.append(ent)
			if s.ring.size() > RING:
				uid_src.erase(int(s.ring[0][0]))
				sv_guid.erase(int(s.ring[0][0]))
				s.ring.remove_at(0)
			_count(s.kind, C_PRED)
			made += 1
			if int(ent[5]) == M_MADE and s.kind != KIND_TAKE and not s.pend.is_empty():
				_take_pending(sim, s, ent)


## (P5) Whether chain `s`'s inserter is the `ie` events' at tick `t` (the one rule against doubling).
func _live(s: Src, t: int) -> bool:
	var at: int = ie_at.get(s.id >> 3, -(1 << 40))
	return t - at <= maxi(LIVE_MIN, ceili(s.period() * LIVE_PERIODS))


## (P5) A take's sv that came before it was made (pend): the game's item it names (0 none), used up.
func _pending_take(s: Src, t: int) -> int:
	if s.pend.is_empty():
		return 0
	var win := maxi(2, floori(s.period() * 0.5))
	var keep: Array = []
	var got := 0
	for pv: PackedInt64Array in s.pend:
		var pt := int(pv[0])
		if got == 0 and absi(pt - t) <= win and int(pv[1]) > 0:
			got = int(pv[1])
		elif pt > t - win:
			keep.append(pv)
	s.pend = keep
	return got


## (P8) An sv that came before this put was planned (take): given to it now, on the later of the two ticks.
func _take_pending(sim: Object, s: Src, ent: Array) -> void:
	var t := int(ent[1])
	var win := maxi(2, floori(s.period() * 0.5))
	var keep: Array = []
	var used := false
	for pv: PackedInt64Array in s.pend:
		var pt := int(pv[0])
		if not used and absi(pt - t) <= win:
			used = true
			ent[3] = 1
			_count(s.kind, C_SV_PEND)
			if int(pv[1]) > 0:
				sv_guid[int(ent[0])] = int(pv[1])
			# (On the check's own tick: our put compared there, or the game's item put in its place if ours is later.)
			sim.pred_sv_at(pt if BeltSim.pred_sv_place else maxi(pt, t), int(ent[0]), maxi(int(pv[1]), 0), int(pv[2]))
		elif pt > t - win:
			keep.append(pv)  # (a later put's)
	s.pend = keep


## After the simulation stepped: what its predicted puts did (BeltSim.pred_take_events).
func collect(sim: Object) -> void:
	var ev: PackedInt64Array = sim.pred_take_events()
	for i in range(0, ev.size() - 4, 5):
		var uid := int(ev[i])
		var kind := int(ev[i + 1])
		var t := int(ev[i + 2])
		var a := int(ev[i + 3])
		var b := int(ev[i + 4])
		var id: int = uid_src.get(uid, -1)
		var s: Src = src.get(id) if id >= 0 else null
		var sk := s.kind if s != null else KIND_DRILL
		if s != null and kind != BeltSim.PE_ABSENT:
			for r: Array in s.ring:
				if int(r[0]) == uid:
					r[2] = 1  # (resolved: put, adopted, superseded or given up)
		match kind:
			BeltSim.PE_PUT:
				if s != null:
					if b > 0:
						# (Held for room: its cycle goes on from this put, one period on, as the game's.)
						_count(sk, C_HELD)
						_count(sk, C_HTICKS, b)
						s.t0 = t - 1
						s.p0q = s.rq
						s.k = 1
						s.shift = 0
						s.last_t = t
			BeltSim.PE_SAME:
				_count(sk, C_SAME)
				if int(sv_guid.get(uid, -1)) == a:
					_count(sk, C_SV_SAME)
					var hs := (b / 8) * 8
					sv_hist[hs] = int(sv_hist.get(hs, 0)) + 1
				sv_guid.erase(uid)
				uid_src.erase(uid)
			BeltSim.PE_MOVED:
				_count(sk, C_MOVED)
				if int(sv_guid.get(uid, -1)) == a:
					_count(sk, C_SV_MOVED)
					var hb := (b / 8) * 8
					sv_hist[hb] = int(sv_hist.get(hb, 0)) + 1
				sv_guid.erase(uid)
				_count(sk, C_MSUM, absi(b))
				var arr: PackedInt64Array = n[_ki(sk)]
				arr[C_MMAX] = maxi(int(arr[C_MMAX]), absi(b))
				n[_ki(sk)] = arr
				uid_src.erase(uid)
			BeltSim.PE_LATE:
				if a == -1:
					_count(sk, C_LATE_SV)  # (the check before our put: P8, not a read)
					if b == 1:
						_count(sk, C_SV_PLACED)
				else:
					_count(sk, C_LATE)
				uid_src.erase(uid)
				sv_guid.erase(uid)
			BeltSim.PE_GONE:
				_count(sk, C_REMOVED)
				uid_src.erase(uid)
				sv_guid.erase(uid)
				if s != null and a == BeltSim.PG_NO_ROOM:
					s.suspend = true
			BeltSim.PE_ABSENT:
				_count(sk, C_ABSENT)
				if s != null:
					s.suspend = true
			BeltSim.PE_LEFT:
				_count(sk, C_LEFT)
				uid_src.erase(uid)
				sv_guid.erase(uid)
			BeltSim.PE_TAKEN:
				_count(KIND_TAKE, C_TAKEN)
				var r: Array = _entry(s, uid)
				if not r.is_empty():
					r[6] = a
					if int(r[7]) != 0:
						# (Its check came before it was made: settled now.)
						_settle_take(sim, s, r, int(r[7]), t)
			BeltSim.PE_TAKE_NONE:
				_count(KIND_TAKE, C_UNSURE if a == BeltSim.TN_UNSURE else C_TNONE)
				var r2: Array = _entry(s, uid)
				if not r2.is_empty() and int(r2[7]) > 0 and a != BeltSim.TN_CANCEL and a != BeltSim.TN_READ:
					# (Nothing taken here, the check named the game's: that one goes.)
					sim.take_uid_at(t, int(r2[7]))
					_count(KIND_TAKE, C_TNAMED)
			BeltSim.PE_UNTAKE:
				match b:
					BeltSim.UT_IN_PLACE:
						_count(KIND_TAKE, C_SWAP_IN)
					BeltSim.UT_MOVED:
						_count(KIND_TAKE, C_SWAP_MOVED)
					BeltSim.UT_BACK:
						_count(KIND_TAKE, C_BACK)


## A `bs` part's `sv` (after belt_sched.gd took it): each check names the game's item for our prediction of that put
## (BeltSim.pred_sv_at): its id (hit, held, a put at another tick) or none (a miss with nothing put).
func take(msg: Dictionary, sim: Object, sched: BeltSched = null) -> void:
	var sv: Variant = msg.get("sv")
	if not (sv is Array or sv is PackedInt64Array):
		return
	var m: int = sv.size()
	for i in range(0, m - BeltSched.SV_STRIDE + 1, BeltSched.SV_STRIDE):
		var id := int(sv[i])
		var s: Src = src.get(id)
		var s_kind := s.kind if s != null else 0
		var s_key := s.key if s != null else 0
		if s == null and drill_drift and sched != null:
			var sr: Variant = sched.sources.get(id)
			if sr is PackedInt64Array and (sr as PackedInt64Array).size() >= 2:
				s_kind = int(sr[0])
				s_key = int(sr[1])
		var tick := int(sv[i + 2])
		if drill_drift and (s_kind == KIND_DRILL or s_kind == KIND_BONUS) and s_key > 0 and m >= i + 6 and int(sv[i + 4]) >= 0:
			var sv_cnt := int(sv[i + 4])
			var sv_front := int(sv[i + 5])
			if sim != null and tick == int(sim.tick):
				_check_lane_drift(sim, s_key, tick, sv_cnt, sv_front, _drift_asks)
			elif sim == null or tick > int(sim.tick):
				_drift_pend.append(PackedInt64Array([s_key, tick, sv_cnt, sv_front]))
		if s == null:
			continue
		var guid := int(sv[i + 6])
		var gpos := int(sv[i + 7])
		var hv := int(sv[i + 3])
		if loader and (s.kind == KIND_FILL or s.kind == KIND_DRAIN):
			_loader_sv(sim, s, sv, i)
			continue
		_count(s.kind, C_SV)
		# (P8 gate) What it says of the source's next put: for the puts after this one's tick.
		if hv & 4:
			noread_seen = true
		if tick >= s.go_t:
			if tick > s.go_t:
				s.go_prev = s.go
			s.go = (hv & 4) != 0 and (hv & 3) != 0
			s.go_t = tick
		if (hv & 3) == 0 and guid <= 0:
			gpos = BeltSim.PRED_SV_NONE  # (nothing put: the prediction goes at once, BeltSim.pred_sv_place)
		var win := maxi(2, floori(s.period() * 0.5))
		var best: Array = []
		var bd := win + 1
		for r: Array in s.ring:
			var d := absi(int(r[1]) - tick)
			if int(r[3]) == 0 and d < bd:
				bd = d
				best = r
		if best.is_empty():
			# (P8: the check of a put the simulation hasn't planned yet, the sv coming in the update that lets it step
			# there: kept for the put, given to it as it is planned.)
			if s.last_t < 0 or tick > s.last_t + win:
				s.pend.append(PackedInt64Array([tick, guid, gpos]))
				if s.pend.size() > PEND_MAX:
					s.pend.remove_at(0)
			continue
		best[3] = 1
		if best.size() > 5 and int(best[5]) != M_MADE:
			continue  # (P5: left to the inserter's `ie` events, or a named take: nothing to settle)
		if s.kind == KIND_TAKE:
			if int(best[2]) == 0:
				best[7] = guid if guid > 0 else -1  # (settled as it is made: collect)
			else:
				_settle_take(sim, s, best, guid, tick)
			continue
		if guid > 0:
			sv_guid[int(best[0])] = guid
		sim.pred_sv_at(tick if BeltSim.pred_sv_place else maxi(tick, int(best[1])), int(best[0]), maxi(guid, 0), gpos)


## (P5) A made take's check: the game's item `guid` (0: none named, the bridge reads the lane after a miss) against the
## one ours took: the same, confirmed; another, ours back and that one taken (BeltSim.pred_untake_at); ours took nothing,
## that one taken.
func _settle_take(sim: Object, s: Src, r: Array, guid: int, tick: int) -> void:
	if guid <= 0:
		return
	var at := maxi(tick, int(r[1]))
	if int(r[6]) == guid:
		_count(s.kind, C_TSAME)
		# ((belt-all) The take confirmed: the drawing may let the item go now, --belt-verify-keep.)
		if sim.has_method("pred_take_sure"):
			sim.pred_take_sure(guid)
	elif int(r[6]) > 0:
		sim.pred_untake_at(at, int(r[0]), guid)
	else:
		sim.take_uid_at(at, guid)
		_count(s.kind, C_TNAMED)


## (P5) Source s's ring entry for prediction `uid` (or []).
func _entry(s: Src, uid: int) -> Array:
	if s == null:
		return []
	for r: Array in s.ring:
		if int(r[0]) == uid:
			return r
	return []


## (P5) An inserter's own `ie` event (belt_items.gd, before it goes into the simulation): kind `take` (a pick from a belt)
## or a put (an item `guid` put on a belt at lane position `pos`) on tick `t`, or `gone` (it left the events). Keeps the
## inserter the events' (_live) and checks the chain's plan against it; a put or take of ours made before this showed
## the inserter the events' is undone: a put adopted by the game's item (no second), a take cancelled or put back.
func note_ie(sim: Object, unit: int, t: int, take: bool, guid := 0, pos := -1, gone := false) -> void:
	if unit <= 0:
		return
	if gone:
		ie_at.erase(unit)
		return
	ie_at[unit] = maxi(int(ie_at.get(unit, t)), t)
	if not mach:
		return
	var s: Src = src.get(unit * 8 + (KIND_TAKE if take else KIND_PUT))
	if s == null or s.ring.is_empty():
		return
	var win := maxi(IE_TOL, floori(s.period() * 0.5))
	var best: Array = []
	var bd := win + 1
	for r: Array in s.ring:
		var d := absi(int(r[1]) - t)
		if d < bd:
			bd = d
			best = r
	if best.is_empty():
		return
	if int(best[5]) == M_IE:
		_count(s.kind, C_IE_OK if bd <= IE_TOL else C_IE_OFF)
		return
	if int(best[5]) != M_MADE:
		return
	_count(s.kind, C_IE_CONFLICT)
	best[5] = M_IE
	best[3] = 1
	if take:
		if int(best[2]) == 0:
			sim.pred_take_cancel(int(best[0]))
		elif int(best[6]) > 0:
			sim.pred_untake_at(maxi(t, int(best[1])), int(best[0]), 0)
	elif guid > 0:
		sim.pred_sv_at(maxi(t, int(best[1])), int(best[0]), guid, pos)


## (G4a) A hand-puts `hsw` record for `unit` at tick `t` settles machine-chain conflicts identically to `ie`.
func note_hsw(unit: int, t: int) -> void:
	if unit <= 0 or not mach:
		return
	ie_at[unit] = maxi(int(ie_at.get(unit, t)), t)


## (P4, --belt-verify-loader) The loaders in the schedule given to the simulation as running sources (BeltSim.loader_set),
## again only when one's lane, kind, item or state changed; ones gone from the schedule (or all, the switch off) cleared.
func _loaders(sim: Object, sched: BeltSched, order: Array) -> void:
	if not sim.has_method("loader_set"):
		return
	for id: int in ldr_set.keys():
		var r0: Variant = sched.sources.get(id)
		if not loader or r0 == null:
			sim.loader_clear(int(ldr_set[id][0]))
			ldr_set.erase(id)
	if not loader:
		return
	for id: int in order:
		var r: PackedInt64Array = sched.sources[id]
		var kind := int(r[0])
		if kind != KIND_FILL and kind != KIND_DRAIN:
			continue
		var key := int(r[1])
		var item := int(r[3])
		var st := int(r[9])
		if key <= 0 or (kind == KIND_FILL and item <= 0):
			st = 3  # (no lane or no item known yet: not run)
		var was: Variant = ldr_set.get(id)
		if was != null:
			var w: PackedInt64Array = was
			if w[0] == key and w[1] == kind and w[2] == item and w[3] == st:
				continue
			if w[0] != key:
				sim.loader_clear(int(w[0]))
		ldr_set[id] = PackedInt64Array([key, kind, item, st])
		sim.loader_set(key, kind, item, st == 0)


## (P4) A loader's `sv`: an unread one (`hit` + 8) to the simulation's check of its puts and ids (BeltSim.loader_sv_at:
## `lane count` the puts a lane since the check before, `new uid` lane 1's newest, `front pos` lane 2's); its state, as
## every sv's, taken by the schedule (belt_sched.gd) and given to the simulation at the next plan.
func _loader_sv(sim: Object, s: Src, sv: Variant, i: int) -> void:
	var hv := int(sv[i + 3])
	if not (hv & SV_UNREAD) or (hv & 3) != 1 or not sim.has_method("loader_sv_at"):
		return
	ldr_sv += 1
	if s.kind != KIND_FILL:
		return
	sim.loader_sv_at(int(sv[i + 2]), s.key, int(sv[i + 4]), int(sv[i + 6]), int(sv[i + 5]))


## (P4) The simulation's loader counters into the readout's registry: pred.loader_put / _take / _adopted / _miss.
func loader_report(sim: Object) -> void:
	if not sim.has_method("loader_stats"):
		return
	ldr_last = sim.loader_stats()
	if not BeltVerifyStats.on:
		return
	BeltVerifyStats.set_total("pred.loader_put", float(ldr_last[0]))
	BeltVerifyStats.set_total("pred.loader_take", float(ldr_last[1]))
	BeltVerifyStats.set_total("pred.loader_adopted", float(ldr_last[2]))
	BeltVerifyStats.set_total("pred.loader_miss", float(ldr_last[3]))
	BeltVerifyStats.set_value("pred.loaders", float(ldr_set.size()))
## (P8) After the simulation stepped to `now`: puts on the belts no sv or read has named for UNVERIFIED_TICKS, their lane
## asked for once (appended to `out`, the job's `bre`), a lane at most every UNVERIFIED_TICKS. Nothing is removed.
func unverified(now: int, out: Array) -> void:
	for id: int in src:
		var s: Src = src[id]
		for r: Array in s.ring:
			if int(r[2]) == 0 or int(r[3]) != 0 or int(r[4]) != 0 or now - int(r[1]) < UNVERIFIED_TICKS:
				continue
			if not uid_src.has(int(r[0])):
				continue
			r[4] = 1
			var last: int = asked_lane.get(s.key, -UNVERIFIED_TICKS)
			if now - last < UNVERIFIED_TICKS:
				continue
			asked_lane[s.key] = now
			if not (s.key in out):
				out.append(s.key)
			_count(s.kind, C_ASK)
	flush_drift_asks(out)


## (G4b, --belt-verify-drill-drift) Whether any drill sv (count, front) checks wait for a later tick.
func has_drift_pending() -> bool:
	return not _drift_pend.is_empty()


## (G4b) Sorted unique check ticks in (from, to] for pending drill sv drift checks.
func drift_pending_ticks(from: int, to: int) -> PackedInt64Array:
	var seen := {}
	for e: PackedInt64Array in _drift_pend:
		var t := int(e[1])
		if t > from and t <= to:
			seen[t] = true
	var out := PackedInt64Array(seen.keys())
	out.sort()
	return out


## (G4b) Checks pending drill sv (count, front) entries whose check tick <= now; asks on count or >1/256 front drift.
func check_drift_due(sim: Object, now: int, out: Array) -> void:
	if not _drift_pend.is_empty():
		var rest: Array = []
		for e: PackedInt64Array in _drift_pend:
			var t := int(e[1])
			if t > now:
				rest.append(e)
			elif t == now and drill_drift:
				_check_lane_drift(sim, int(e[0]), now, int(e[2]), int(e[3]), out)
		_drift_pend = rest
	flush_drift_asks(out)


## (G4b) Flushes any drill drift asks queued during take() into `out` (the job's `bre` list).
func flush_drift_asks(out: Array) -> void:
	if _drift_asks.is_empty():
		return
	for k: int in _drift_asks:
		if not (k in out):
			out.append(k)
	_drift_asks.clear()


func _check_lane_drift(sim: Object, key: int, now: int, sv_count: int, sv_front: int, out: Array) -> void:
	if sim == null or key <= 0:
		return
	var last: int = _drift_asked.get(key, -DRIFT_ASK_TICKS)
	if now - last < DRIFT_ASK_TICKS:
		return
	var sim_count := -1
	var sim_front := -1
	if sim.has_method("lane_count_front"):
		var cf: PackedInt32Array = sim.lane_count_front(key)
		if cf.size() < 2:
			return
		sim_count = int(cf[0])
		sim_front = int(cf[1])
	elif sim.has_method("lane_items"):
		var li: PackedInt64Array = sim.lane_items(key)
		if li.is_empty():
			return
		sim_count = int(li[0])
		sim_front = int(li[3]) if sim_count > 0 and li.size() >= 4 else -1
	else:
		return
	if sim_count == sv_count and (sim_count == 0 or sv_front < 0 or absi(sim_front - sv_front) <= 1):
		return
	_drift_asked[key] = now
	drift_asks_total += 1
	BeltVerifyStats.set_total("pred.drill_drift_asked", float(drift_asks_total))
	if not (key in out):
		out.append(key)


func clear() -> void:
	ie_at.clear()
	ldr_set.clear()
	src.clear()
	uid_src.clear()
	sv_guid.clear()
	asked_lane.clear()
	_drift_pend.clear()
	_drift_asked.clear()
	_drift_asks.clear()
	noread_seen = false


## {sources, predicted, same, moved, moved_mean, moved_max, late, removed, held, absent, left} over both kinds.
func summary() -> Dictionary:
	var t := _zeros()
	for a: PackedInt64Array in n:
		for c in a.size():
			t[c] = maxi(t[c], a[c]) if c == C_MMAX else t[c] + a[c]
	return {"sources": src.size(), "predicted": t[C_PRED], "same": t[C_SAME], "moved": t[C_MOVED],
		"moved_mean": float(t[C_MSUM]) / float(maxi(1, t[C_MOVED])), "moved_max": t[C_MMAX], "late": t[C_LATE],
		"removed": t[C_REMOVED], "held": t[C_HELD], "absent": t[C_ABSENT], "left": t[C_LEFT], "sv": t[C_SV],
		"sv_same": t[C_SV_SAME], "sv_moved": t[C_SV_MOVED], "sv_pend": t[C_SV_PEND], "asks": t[C_ASK],
		"mach_put": n[2][C_PRED] - n[2][C_LIVE], "mach_take": t[C_TAKEN], "take_none": t[C_TNONE], "take_same": t[C_TSAME],
		"take_swapped": t[C_SWAP_IN] + t[C_SWAP_MOVED], "take_swap_moved": t[C_SWAP_MOVED], "take_named": t[C_TNAMED], "take_unsure": t[C_UNSURE],
		"take_back": t[C_BACK], "ie_live": t[C_LIVE], "ie_verified": t[C_IE_OK], "ie_off": t[C_IE_OFF],
		"ie_conflict": t[C_IE_CONFLICT], "late_sv": t[C_LATE_SV], "sv_placed": t[C_SV_PLACED],
		"drill_drift_asked": drift_asks_total}


static func _kind_text(a: PackedInt64Array) -> String:
	return "%d/%d/%d/%d/%d" % [a[C_PRED], a[C_SAME], a[C_MOVED], a[C_LATE], a[C_REMOVED]]


## (--belt-verify-predict-log) Once a second.
func maybe_log(now_msec: int) -> void:
	if not log_on or now_msec < _log_at:
		return
	_log_at = now_msec + LOG_MSEC
	var c := summary()
	print("[belt-predict] sources %d predicted %d adopted in place %d moved %d (mean %.1f worst %d /256) late %d removed %d held %d (%d ticks) absent %d left %d | sv %d adopted by sv in place %d moved %d waited for put %d unverified asks %d | drill %s bonus %s (pred/same/moved/late/removed)" % [
		int(c["sources"]), int(c["predicted"]), int(c["same"]), int(c["moved"]), float(c["moved_mean"]), int(c["moved_max"]),
		int(c["late"]), int(c["removed"]), int(c["held"]), int(n[0][C_HTICKS] + n[1][C_HTICKS]), int(c["absent"]), int(c["left"]),
		int(c["sv"]), int(c["sv_same"]), int(c["sv_moved"]), int(c["sv_pend"]), int(c["asks"]),
		_kind_text(n[0]), _kind_text(n[1])]
		+ ("" if not mach else " | chains put %s take %s (pred/same/moved/late/removed) takes made %d none %d unsure %d confirmed %d swapped %d (moved %d) named %d put back %d | ie live %d verified %d off %d conflict %d" % [
		_kind_text(n[2]), _kind_text(n[3]), int(c["mach_take"]), int(c["take_none"]), int(c["take_unsure"]), int(c["take_same"]), int(c["take_swapped"]),
		int(c["take_swap_moved"]), int(c["take_named"]), int(c["take_back"]), int(c["ie_live"]), int(c["ie_verified"]),
		int(c["ie_off"]), int(c["ie_conflict"])]))
	var keys: Array = sv_hist.keys()
	keys.sort()
	var parts: PackedStringArray = []
	for k: int in keys:
		parts.append("%d:%d" % [k, int(sv_hist[k])])
	print("[belt-predict] not predicted (read by the bridge) %d, checked before our put %d (the game's item put by the check %d) | sv d %s" % [
		gated, int(c["late_sv"]), int(c["sv_placed"]), " ".join(parts)])
	if loader:
		print("[belt-predict] loaders %d: puts %d takes %d adopted %d misses %d, unread checks %d" % [ldr_set.size(),
			ldr_last[0], ldr_last[1], ldr_last[2], ldr_last[3], ldr_sv])


## (--belt-verify-hud) The predictor's counters into the readout's registry (belt_verify_stats.gd), `pred.*`: totals,
## and the chains known by state as levels. Called with the schedule's report, once a second.
func report(sched: BeltSched) -> void:
	if not BeltVerifyStats.on:
		return
	var c := summary()
	for k: String in ["predicted", "late", "removed", "held", "absent", "mach_put", "mach_take", "take_same", "take_swapped",
			"take_swap_moved", "take_named", "take_unsure", "ie_live", "ie_verified", "ie_off", "ie_conflict", "drill_drift_asked"]:
		BeltVerifyStats.set_total("pred." + k, float(c[k]))
	BeltVerifyStats.set_total("pred.adopted_in_place", float(c["same"]))
	BeltVerifyStats.set_total("pred.adopted_moved", float(c["moved"]))
	if mach:
		var run := 0
		var polled := 0
		for id: int in sched.sources:
			var r: PackedInt64Array = sched.sources[id]
			if is_mach(int(r[0])):
				if int(r[9]) == 0:
					run += 1
				else:
					polled += 1
		BeltVerifyStats.set_value("pred.chains_running", float(run))
		BeltVerifyStats.set_value("pred.chains_polled", float(polled))
