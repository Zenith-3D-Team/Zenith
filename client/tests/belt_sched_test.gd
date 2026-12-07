extends SceneTree
## belt_sched.gd (belt-predict P2): the bridge's sources' schedule (`bs` ss / sv / sb) kept by the client: an ss sets a
## source, its puts' ticks by the client's formula, an sv's put tick against the table's prediction (jitter), a miss's
## new parameters taken, a beat with another seq counted stale, state 4 forgets the source. Exits 1 on a failure.
##   godot --headless --audio-driver Dummy --path client -s res://tests/belt_sched_test.gd

const BeltSched := preload("res://scripts/world/belt_sched.gd")

var fails := 0


func _check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL " + what)


func _initialize() -> void:
	var s := BeltSched.new()
	var rq := 16777216 / 120  # one put every 120 ticks
	var sid := 116 * 8 + 1
	# Progress 1/60 read on tick 1000: the wrap reads 119 ticks on, the item at the read after (put tick 1000 + 120).
	s.take({"ss": [sid, 1, 929, 120, 3, 1, rq, 279620, 1000, 2, 0]})
	_check(s.sources.has(sid), "ss sets the source")
	var t1 := BeltSched.put_tick(rq, 279620, 1000, 1)
	_check(t1 == 1000 + 119 + 1, "put 1 on tick %d (want 1120)" % t1)
	_check(BeltSched.put_tick(rq, 279620, 1000, 2) == t1 + 120, "put 2 a cycle later")
	# A hit on the predicted tick: jitter 0.
	s.take({"sv": [sid, 2, t1, 1, 1, 120, 503, 120, 0, 279620, 1000, rq]})
	_check(s.sv_hits == 1 and s.jitter_worst == 0, "a hit on time: jitter 0 (%d)" % s.jitter_worst)
	# A miss two ticks late: jitter 2, the new parameters taken with its seq.
	s.take({"sv": [sid, 3, t1 + 122, 0, 1, 120, 504, 120, 0, 100, t1 + 122, rq + 5]})
	var rec: PackedInt64Array = s.sources[sid]
	_check(s.sv_misses == 1 and s.jitter_worst == 2, "a miss 2 ticks late: jitter 2 (%d)" % s.jitter_worst)
	_check(int(rec[8]) == 3 and int(rec[7]) == t1 + 122 and int(rec[5]) == rq + 5, "a miss's new parameters taken: %s" % rec)
	# A held put (hit 2): counted apart, no jitter, its new parameters taken.
	s.take({"sv": [sid, 4, t1 + 300, 2, 2, 120, 505, 184, 0, 200, t1 + 300, rq + 5]})
	_check(s.sv_held == 1 and s.jitter_worst == 2 and int((s.sources[sid] as PackedInt64Array)[8]) == 4, "a held put: counted, no jitter")
	s.take({"sb": [sid, 3]})
	# Beats: the same seq fine, another counted stale.
	s.take({"sb": [sid, 3, sid, 2, 7 * 8 + 6, 1]})
	_check(s.beats == 4 and s.stale_beats == 4, "beats: each with an older seq (the held put raised it) or an unknown source stale (%d)" % s.stale_beats)
	var c := s.summary()
	_check(int(c["running"]) == 1 and absf(float(c["puts_s"]) - 0.5) < 0.01, "summary: one running, 0.5 puts a second: %s" % c)
	# Machine chains (kinds 4 and 5, sched_mach): kept and counted by kind.
	var put_id := 300 * 8 + 4
	var take_id := 301 * 8 + 5
	s.take({"ss": [put_id, 4, 2402, 120, 3, 1, 16777216 / 24, 0, 4998, 1, 0, take_id, 5, 2410, 208, 3, 1, 174762, 1000, 2000, 1, 0]})
	s.take({"sv": [put_id, 1, 5024, 1, 1, 120, 901, 120, 0, 0, 4998, 16777216 / 24, take_id, 1, 2097, 1, 3, 77, 902, 208, 0, 1000, 2000, 174762]})
	var ck := s.summary()
	var bk: Dictionary = ck["by_kind"]
	_check(int(bk.get(4, 0)) == 1 and int(bk.get(5, 0)) == 1 and int(s.kind_hits.get(4, 0)) == 1 and int(s.kind_hits.get(5, 0)) == 1,
		"machine chains: sources and hits counted by kind: %s %s" % [bk, s.kind_hits])
	_check(BeltSched.put_tick(16777216 / 24, 0, 4998, 1) == 5024, "a hand-paced chain's put 1 a period (24) after its t0 + 2")
	# Loaders (kinds 2 fill and 3 drain, sched_loader): kept and counted by kind; a check's sv tick is no put's, so no jitter.
	var fill_id := 400 * 8 + 2
	var drain_id := 401 * 8 + 3
	var jw := s.jitter_worst
	var jn := s.jitter_n
	s.take({"ss": [fill_id, 2, 3201, 120, 3, 1, 24 * 262144, 262144, 6000, 1, 0, drain_id, 3, 3209, 0, 0, 1, 24 * 262144, 0, 5998, 1, 0]})
	s.take({"sv": [fill_id, 1, 6013, 1, 2, 40, 990, 112, 0, 262144, 6000, 24 * 262144, drain_id, 1, 6008, 1, 1, 24, 0, -1, 0, 0, 5998, 24 * 262144]})
	var lk: Dictionary = s.summary()["by_kind"]
	_check(int(lk.get(2, 0)) == 1 and int(lk.get(3, 0)) == 1 and int(s.kind_hits.get(2, 0)) == 1 and int(s.kind_hits.get(3, 0)) == 1,
		"loaders: sources and hits counted by kind: %s %s" % [lk, s.kind_hits])
	_check(s.jitter_worst == jw and s.jitter_n == jn, "loaders: a check's sv adds no jitter (%d, %d)" % [s.jitter_worst, s.jitter_n])
	_check(BeltSched.put_tick(24 * 262144, 262144, 6000, 1) == 6002 + 2, "a blue loader's put 1: A0 0 -> 3 ticks after t0 + 1")
	# State 4: gone.
	s.take({"ss": [sid, 1, 0, -1, 0, 1, 0, 0, 0, 4, 4]})
	_check(not s.sources.has(sid), "state 4 forgets the source")
	print("belt_sched_test: %s" % ("PASS" if fails == 0 else "%d FAIL" % fails))
	quit(1 if fails else 0)
