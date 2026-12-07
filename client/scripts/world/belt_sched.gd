extends RefCounted
## The sources' schedule the bridge sends (`bs` ss / sv / sb, belt_sim_sched.lua, `/f3d-bs sched` + `sched_send`;
## belt-predict P1 + P2, P5): per source (a drill (kind 1), its productivity bar (6), an inserter putting a machine's
## products on a belt (4) or taking from a belt into a machine (5), `/f3d-bs sched_mach`; a loader filling its belt (2) or
## draining it (3), `/f3d-bs sched_loader`) the parameters its puts follow, the bridge's
## checks of them, and the beat. Kept and logged only: nothing in the simulation uses them yet (P3, the client's
## predictor). With --belt-verify-sched-log a line once a second says the sources known, the puts a second they
## predict, the checks' hits and misses, and the mean and worst ticks between a check's put and the put this table
## predicted for it; the line ends with the sources, hits and misses by kind (drills d, puts p, takes t, loaders' fills f
## and drains r). A loader's check covers the ticks since its last (its `sv` tick is the check's, not a put's): it has no
## jitter.
##
## A source's put k after t0 (k = 1, 2, ...) is first on its belt at the read of tick
## t0 + floor((k * 2^24 - p0q) / rq) + 2 (p0q its progress read on t0 and rq its progress a tick, both x 2^24). A machine
## chain's (4, 5) t0 is shifted by the chain's lag so the same formula gives its puts' or takes' ticks.

const Switches := preload("res://scripts/switches.gd")
const BeltVerifyStats := preload("res://scripts/world/belt_verify_stats.gd")

static var log_on := Switches.on("--belt-verify-sched-log", false)

const SCALE := 16777216
const SS_STRIDE := 11
const SV_STRIDE := 12
const SB_STRIDE := 2
const STATE_GONE := 4
const LOG_MSEC := 1000

## id (unit * 8 + kind) -> PackedInt64Array [kind, lane key, line pos, item id, stack, rq, p0q, t0, seq, state]
var sources := {}
var ss_taken := 0
var sv_hits := 0
var sv_misses := 0
var sv_held := 0  # puts held by their spot taken: the cycle goes on from the put (the hold rule)
var beats := 0
var stale_beats := 0  # a beat whose seq the table hasn't: an ss or sv lost (P3 asks again)
var jitter_sum := 0
var jitter_n := 0
var jitter_worst := 0
var _log_at := 0
var _rep_at := 0
## Hits and misses by source kind (id % 8): kind -> count.
var kind_hits := {}
var kind_misses := {}


static func put_tick(rq: int, p0q: int, t0: int, k: int) -> int:
	if rq <= 0:
		return -1
	return t0 + floori(float(k * SCALE - p0q) / float(rq)) + 2


## The put of source `s` nearest `tick` by its parameters (or -1).
static func nearest_put(s: PackedInt64Array, tick: int) -> int:
	var rq := int(s[5])
	var p0q := int(s[6])
	var t0 := int(s[7])
	if rq <= 0 or tick < t0:
		return -1
	var k := maxi(1, int(round(float(tick - t0) * float(rq) / float(SCALE))))
	var best := -1
	for kk in [k - 1, k, k + 1]:
		if kk < 1:
			continue
		var t := put_tick(rq, p0q, t0, kk)
		if best < 0 or absi(t - tick) < absi(best - tick):
			best = t
	return best


## A `bs` part's ss (sources set or forgotten), sv (checks: hits and misses, a miss's new parameters) and sb (beats).
func take(msg: Dictionary) -> void:
	var ss: Variant = msg.get("ss")
	if ss is Array or ss is PackedInt64Array:
		var n: int = ss.size()
		for i in range(0, n - SS_STRIDE + 1, SS_STRIDE):
			var id := int(ss[i])
			var rec := PackedInt64Array()
			for j in range(1, SS_STRIDE):
				rec.append(int(ss[i + j]))
			ss_taken += 1
			if int(rec[9]) == STATE_GONE:
				sources.erase(id)
			else:
				sources[id] = rec
	var sv: Variant = msg.get("sv")
	if sv is Array or sv is PackedInt64Array:
		var n: int = sv.size()
		for i in range(0, n - SV_STRIDE + 1, SV_STRIDE):
			var id := int(sv[i])
			var seq := int(sv[i + 1])
			var tick := int(sv[i + 2])
			var hit := (int(sv[i + 3]) & 3) == 1  # (+ 4: the next put goes unread, sched_noread)
			var held := (int(sv[i + 3]) & 3) == 2
			var s: Variant = sources.get(id)
			var kind := id % 8
			if s is PackedInt64Array and int(sv[i + 6]) > 0 and not held and kind != 2 and kind != 3:
				var want := nearest_put(s, tick)
				if want >= 0:
					var j := absi(tick - want)
					jitter_sum += j
					jitter_n += 1
					jitter_worst = maxi(jitter_worst, j)
			if hit:
				sv_hits += 1
				kind_hits[kind] = int(kind_hits.get(kind, 0)) + 1
			elif held:
				sv_held += 1
			else:
				sv_misses += 1
				kind_misses[kind] = int(kind_misses.get(kind, 0)) + 1
			if s is PackedInt64Array:
				var rec: PackedInt64Array = s
				if seq >= int(rec[8]):
					rec[8] = seq
					rec[9] = int(sv[i + 8])
					rec[6] = int(sv[i + 9])
					rec[7] = int(sv[i + 10])
					rec[5] = int(sv[i + 11])
					sources[id] = rec
	var sb: Variant = msg.get("sb")
	if sb is Array or sb is PackedInt64Array:
		var n: int = sb.size()
		for i in range(0, n - SB_STRIDE + 1, SB_STRIDE):
			beats += 1
			var s: Variant = sources.get(int(sb[i]))
			if not (s is PackedInt64Array) or int(s[8]) != int(sb[i + 1]):
				stale_beats += 1


func clear() -> void:
	sources.clear()


## {sources, running, blocked, off, puts_s, hits, misses, jitter_mean, jitter_worst, by_kind: {kind: sources}}.
func summary() -> Dictionary:
	var by_kind := {}
	var running := 0
	var blocked := 0
	var off := 0
	var puts := 0.0
	for id in sources:
		var s: PackedInt64Array = sources[id]
		by_kind[int(s[0])] = int(by_kind.get(int(s[0]), 0)) + 1
		var st := int(s[9])
		if st == 0:
			running += 1
			puts += float(s[5]) / float(SCALE) * 60.0
		elif st == 1:
			blocked += 1
		else:
			off += 1
	return {"sources": sources.size(), "running": running, "blocked": blocked, "off": off, "puts_s": puts,
		"hits": sv_hits, "misses": sv_misses, "jitter_mean": float(jitter_sum) / float(maxi(1, jitter_n)),
		"jitter_worst": jitter_worst, "by_kind": by_kind}


## (--belt-verify-hud) Once a second: the table's figures into belt_verify_stats.gd (totals and levels).
func report(now_msec: int) -> void:
	if now_msec < _rep_at:
		return
	_rep_at = now_msec + LOG_MSEC
	var c := summary()
	BeltVerifyStats.set_value("sched.sources", float(c["sources"]))
	BeltVerifyStats.set_value("sched.running", float(c["running"]))
	BeltVerifyStats.set_total("sched.hits", float(sv_hits))
	BeltVerifyStats.set_total("sched.held", float(sv_held))
	BeltVerifyStats.set_total("sched.misses", float(sv_misses))
	BeltVerifyStats.set_total("sched.beats", float(beats))
	BeltVerifyStats.set_total("sched.stale", float(stale_beats))


## (--belt-verify-sched-log) Once a second.
func maybe_log(now_msec: int) -> void:
	if not log_on or now_msec < _log_at:
		return
	_log_at = now_msec + LOG_MSEC
	var c := summary()
	var bk: Dictionary = c["by_kind"]
	print("[belt-sched] sources %d running %d blocked %d off %d puts/s %.1f sv hits %d held %d misses %d jitter mean %.2f worst %d ss %d beats %d stale %d; by kind d/p/t/f/r: sources %d/%d/%d/%d/%d hits %d/%d/%d/%d/%d misses %d/%d/%d/%d/%d" % [
		int(c["sources"]), int(c["running"]), int(c["blocked"]), int(c["off"]), float(c["puts_s"]), sv_hits, sv_held, sv_misses,
		float(c["jitter_mean"]), jitter_worst, ss_taken, beats, stale_beats,
		int(bk.get(1, 0)) + int(bk.get(6, 0)), int(bk.get(4, 0)), int(bk.get(5, 0)), int(bk.get(2, 0)), int(bk.get(3, 0)),
		_by(kind_hits, 1) + _by(kind_hits, 6), _by(kind_hits, 4), _by(kind_hits, 5), _by(kind_hits, 2), _by(kind_hits, 3),
		_by(kind_misses, 1) + _by(kind_misses, 6), _by(kind_misses, 4), _by(kind_misses, 5), _by(kind_misses, 2), _by(kind_misses, 3)])


static func _by(d: Dictionary, kind: int) -> int:
	return int(d.get(kind, 0))
