extends SceneTree
## The date of a splitter's crossing told by a read of its input: how many items are missing behind the splitter in the
## drawn picture, against a planted truth.
##
## Two engines from the same start: the truth, whose splitter is gated (a hold outside each burst), and the client, set up
## by the v2 adapter with its defaults, which hears only words made from the truth: a read of the input every 8 to 11 ticks
## (and, in the cases that say so, rows of standing fronts and reads behind the splitter). The picture is drawn 15 ticks
## behind the words: tick p is judged once the words up to p + 15 are in.
##
## Found with it (the client unchanged; the test gives its engine the better evidence by hand, through add_fate):
## a client that lets items over by words alone is cured by dates worked out from two reads. One that also runs the
## splitter's rule (the default) is not: it lets items over by itself that the next read still shows on the input, and
## such a read is no evidence to it (a hint's front is): the item stays on the output, the row behind it moves up early
## and the turns go on from there. "kept" says so to the engine: an item a read shows on the input has not crossed by
## that read. Both together leave next to nothing missing. The engine does both itself with --belt-v2-cross-kept ("switch")
## and --belt-v2-cross-date ("dates"; "both": the two).
##
## Run: <godot> --headless --path client --script res://tests/belt_v2_cross_date_test.gd   (about half a minute)

const NativeLibrary := preload("res://scripts/native_library.gd")
const Adapter := preload("res://scripts/world/belt_v2_adapter.gd")

const OBS_READ := 0
const OBS_ROW := 4
const END_DEAD := 0
const END_SPLIT := 4
const STRAIGHT := 0
const SPLITTER := 3
const IN0 := 801
const IN1 := 803
const OUT0 := 805
const OUT1 := 807
const UNIT := 100
const UNIT_SIDE := UNIT * 2
const DELAY := 15
const START := 100
const TICKS := 420
const READ_GAPS := [8, 11, 9, 10, 8, 10, 11, 9]

var fails := 0
var verbose := OS.get_cmdline_user_args().has("--verbose-cases")
var checks := 0


func _init() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_exists("BeltLinesNative"):
		print("belt_v2_cross_date_test: SKIP (no native library with BeltLinesNative)")
		quit(0)
		return
	_ahead()
	_kinds()
	_mined()
	_table()
	print("belt_v2_cross_date_test: %d checks, %d failures" % [checks, fails])
	print("belt_v2_cross_date_test: %s" % ("PASS" if fails == 0 else "FAIL"))
	quit(1 if fails > 0 else 0)


func _check(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		fails += 1
		print("FAIL: " + what)


## The pieces: `up` belts into each input, `down` belts behind each output, one speed.
static func _pieces(speed: int, up: int, down: int, feeder := 0, after := 0) -> PackedInt64Array:
	var p := PackedInt64Array()
	for h in 2:
		var ik: int = [IN0, IN1][h]
		p.append_array([ik, 179, speed, -1, END_SPLIT, SPLITTER])
		var nx := ik
		for i in up:
			var k := 10001 + h * 1000 + i * 2
			p.append_array([k, 256, feeder if feeder > 0 else speed, nx, END_DEAD, STRAIGHT])
			nx = k
	for h in 2:
		p.append_array([[OUT0, OUT1][h], 128, speed, 20001 + h * 1000, END_DEAD, SPLITTER])
		for i in down:
			p.append_array([20001 + h * 1000 + i * 2, 256, after if after > 0 else speed, (20001 + h * 1000 + i * 2 + 2) if i < down - 1 else -1, END_DEAD, STRAIGHT])
	return p


## `n` items on input 0's belts, `gap` apart from `at`.
static func _supply(n: int, gap: int, at: int, up: int) -> PackedInt64Array:
	var out := PackedInt64Array()
	for q in n:
		var x := at + q * gap
		if x < 179:
			out.append_array([IN0, x, 1001 + q, 7, 1])
		elif (x - 179) / 256 < up:
			out.append_array([10001 + ((x - 179) / 256) * 2, (x - 179) % 256, 1001 + q, 7, 1])
	return out


static func _on(e: RefCounted, key: int, tick: int, uids: Array) -> Dictionary:
	var li := int(e.call("line_of", key))
	var out := {}
	for u: int in uids:
		var at := int(e.call("place_at", li, u, tick))
		if at >= 0:
			out[u] = at
	return out


## Every id on a line now, with its place.
static func _line(e: RefCounted, key: int) -> Dictionary:
	var li: PackedInt64Array = e.call("line_items", int(e.call("line_of", key)))
	var out := {}
	for q in range(0, li.size(), 3):
		out[int(li[q])] = int(li[q + 1])
	return out


static func _obs_read(e: RefCounted, key: int, tick: int) -> PackedInt64Array:
	var its: PackedInt64Array = e.call("piece_items", key)
	var r := PackedInt64Array([OBS_READ, key, tick, its.size() / 4])
	for q in range(0, its.size(), 4):
		r.append_array([its[q], its[q + 1], its[q + 3], its[q + 2]])
	return r


## The tick of each of `gone` (in order), by the two reads alone: the latest one both allow. The read's front, stopped a
## slot behind the item ahead, has walked (64 - its place) since that crossed (its first step on the crossing's own tick);
## those ahead of that one a slot's walk earlier each; none before it can have walked to the end from the read before.
static func _calc(gone: Array, prev: PackedInt64Array, prev_tick: int, rd: PackedInt64Array, tick: int, speed: int) -> Array:
	var was := {}
	for q in range(4, prev.size(), 4):
		was[int(prev[q])] = int(prev[q + 2])
	var out := []
	out.resize(gone.size())
	var slot := 64 / speed
	var hi := tick
	if rd.size() > 4:
		hi = tick + 1 - ceili(float(64 - mini(64, int(rd[6]))) / speed)
	for q in range(gone.size() - 1, -1, -1):
		var lo := prev_tick + 1
		if was.has(gone[q]):
			lo = prev_tick + int(was[gone[q]]) / speed + 1
		out[q] = clampi(hi, mini(lo, tick), tick)
		hi = int(out[q]) - slot
	return out


## o: every (ticks an item), burst, gap (between the supply's items), rows, out_reads (0 none, else every n ticks),
## mode (the client's junction mode: 0 the splitter's rule, 2 words alone), how ("read" as it is, "back" gone-backdate,
## "all" gone-all, "late" each crossing given with its read's tick (names complete, dates late), "calc" with the tick
## worked out from two reads, "true" with its own), kept (what a read still shows on the input has not crossed by then).
static func _case(o: Dictionary) -> Dictionary:
	var speed := int(o.get("speed", 8))
	var up := 20
	var down := 14
	var pieces := _pieces(speed, up, down)
	var its := _supply(80, int(o.get("gap", 64)), 0, up)
	var how := str(o.get("how", "read"))
	var t: RefCounted = ClassDB.instantiate("BeltLinesNative")
	var ad: RefCounted = Adapter.new()
	var c: RefCounted = ad.eng
	c.call("set_gone_all", how == "all" or how == "all_back")
	c.call("set_gone_backdate", how == "back" or how == "all_back")
	if c.has_method("set_cross_kept"):
		c.call("set_cross_kept", how == "switch" or how == "both")
		c.call("set_cross_date", how == "dates" or how == "both")
	t.call("set_window", 32)
	t.call("set_det_split", false)
	for e: RefCounted in [t, c]:
		e.call("build", pieces, its, START)
	t.call("set_junctions", PackedInt64Array([1, UNIT, 0, IN0, IN1, OUT0, OUT1, -1, -1, 0, 0]))
	c.call("set_junctions", PackedInt64Array([1, UNIT, 0, IN0, IN1, OUT0, OUT1, -1, -1, 0, int(o.get("mode", 0))]))
	# the gate: `burst` items at the belt's own pace, then shut until burst * every ticks are over
	var walk := 64 / speed
	var burst := int(o.burst)
	var period := burst * int(o.every)
	var shut_from := walk * (burst - 1) + 1
	if period > shut_from:
		var s := START + 1
		while s < START + TICKS + 100:
			t.call("add_hold", 0, 0, s + shut_from, s + period - 1)
			s += period
	var hist := {}  # tick -> [out0, out1]
	var crossed := {}  # uid -> tick
	var fresh: Array = []
	var next_read := START + 4
	var ri := 0
	var last_front := 0
	var stood := 0
	var told := 0
	var miss := 0
	var miss_place := 0
	var truth := 0
	var extra := 0
	var late_sum := 0
	var worst := 0
	var prev := PackedInt64Array()
	var prev_tick := -1
	var date_err := 0
	var early := 0
	var net_miss := 0
	for tick in range(START + 1, START + TICKS + 1):
		t.call("step_to", tick)
		var now := [_line(t, OUT0), _line(t, OUT1)]
		hist[tick] = now
		for h in 2:
			for u: int in now[h]:
				if not crossed.has(u):
					crossed[u] = tick
					fresh.append(u)
		if c.has_method("set_drawn_tick"):
			c.call("set_drawn_tick", tick - DELAY)
		var obs := PackedInt64Array()
		if bool(o.get("rows", false)) and (tick - START) % 6 == 0:
			var q: PackedInt64Array = t.call("piece_items", IN0)
			var front := int(q[0]) if q.size() > 0 and int(q[3]) == 0 else 0
			stood = stood + 1 if front != 0 and front == last_front else 0
			last_front = front
			var say := front if stood >= 1 else 0
			if say != told:
				told = say
				obs.append_array([OBS_ROW, UNIT_SIDE, tick, tick - 6, say, 0])
		var outs := int(o.get("out_reads", 0))
		if outs > 0 and (tick - START) % outs == 0:
			obs.append_array(_obs_read(t, OUT0, tick))
			obs.append_array(_obs_read(t, OUT1, tick))
		if tick == next_read:
			next_read += READ_GAPS[ri % READ_GAPS.size()]
			ri += 1
			if how == "calc":
				var rd := _obs_read(t, IN0, tick)
				var dates := _calc(fresh, prev, prev_tick, rd, tick, speed)
				c.call("step_to", tick)
				for q in fresh.size():
					date_err += absi(int(dates[q]) - int(crossed[fresh[q]]))
					early += 1 if int(dates[q]) < int(crossed[fresh[q]]) else 0
					c.call("add_fate", 0, false, fresh[q], -1, 0, dates[q], tick + 64)
				prev = rd
				prev_tick = tick
			if how == "true" or how == "late":
				c.call("step_to", tick)
				for u: int in fresh:
					c.call("add_fate", 0, false, u, -1, 0, crossed[u] if how == "true" else tick, tick + 64)
			if bool(o.get("kept", false)):
				# (the read's front is still on the input: it has not crossed by this tick)
				var rk := _obs_read(t, IN0, tick)
				c.call("step_to", tick)
				for q in range(4, rk.size(), 4):
					c.call("add_fate", 0, false, rk[q], -1, tick, -1, tick + 32)
			fresh.clear()
			obs.append_array(_obs_read(t, IN0, tick))
		if obs.size() > 0:
			c.call("observe", obs, tick)
		else:
			c.call("step_to", tick)
		var p := tick - DELAY
		if p <= START + 20:
			continue
		var n_miss := 0
		var net := 0
		for h in 2:
			var key: int = [OUT0, OUT1][h]
			var tr: Dictionary = hist[p][h]
			truth += tr.size()
			var cl := _on(c, key, p, crossed.keys())
			var have := cl.values()
			have.sort()
			net += tr.size() - cl.size()
			n_miss += maxi(0, tr.size() - cl.size())
			extra += maxi(0, cl.size() - tr.size())
			for u: int in tr:
				# (by place: no item of the picture's within half an item of where this one is)
				var x: int = tr[u]
				var i: int = have.bsearch(x)
				if not ((i < have.size() and absi(int(have[i]) - x) <= 32) or (i > 0 and absi(int(have[i - 1]) - x) <= 32)):
					miss_place += 1
				if cl.has(u):
					late_sum += absi(int(cl[u]) - x)
		miss += n_miss
		net_miss += maxi(0, net)
		worst = maxi(worst, n_miss)
	var si: PackedInt64Array = c.call("side_info", 0)
	var ws: Dictionary = c.call("wire_stats")
	var end_c := (c.call("items") as PackedInt64Array).size() / 5
	var end_t := (t.call("items") as PackedInt64Array).size() / 5
	return {"seen": ws.get("kept_seen", 0), "taken": ws.get("kept_back", 0), "drawn": ws.get("kept_drawn", 0), "kept_late": ws.get("kept_late", 0), "not_gone": ws.get("kept_not_gone", 0), "gone_in": ws.get("ev_gone_in", 0), "net": net_miss, "by_word": si[14], "own": si[13] - si[14], "holds": ws.get("holds", 0), "backs": ws.get("sendbacks", 0), "date_err": date_err, "early": early, "crossed": crossed.size(), "truth": truth, "miss": miss, "extra": extra, "miss_place": miss_place, "worst": worst,
		"off": late_sum, "have_c": _line(c, OUT0).size() + _line(c, OUT1).size(), "have_t": _line(t, OUT0).size() + _line(t, OUT1).size(),
		"items_c": end_c, "items_t": end_t}


## The client lets `k` items over that the read still shows on the input, one read (then `more` right ones, 8 ticks apart).
func _ahead() -> void:
	for speed: int in [8, 16, 24]:
		for k: int in [1, 2, 3, 4, 5]:
			for on: bool in [false, true]:
				var pieces := _pieces(speed, 8, 10)
				var t: RefCounted = ClassDB.instantiate("BeltLinesNative")
				var c: RefCounted = Adapter.new().eng
				if on and not c.has_method("set_cross_kept"):
					continue
				if c.has_method("set_cross_kept"):
					c.call("set_cross_kept", on)
				t.call("set_window", 32)
				t.call("set_det_split", false)
				t.call("build", pieces, _supply(26, 64, 8 + 64 * k, 8), START)
				c.call("build", pieces, _supply(26, 64, 8, 8), START)
				for e: RefCounted in [t, c]:
					e.call("set_junctions", PackedInt64Array([1, UNIT, 0, IN0, IN1, OUT0, OUT1, -1, -1, 0, 0]))
				var tick := START + (64 * k) / speed
				var walk_back := (64 * k) / speed  # (over the window of 32 ticks the first one stays over)
				var was := 0
				var worst := 0
				for n in 8:
					t.call("step_to", tick)
					c.call("step_to", tick)
					if n == 0:
						was = _line(c, OUT0).size() + _line(c, OUT1).size() - _line(t, OUT0).size() - _line(t, OUT1).size()
					c.call("observe", _obs_read(t, IN0, tick), tick)
					worst = maxi(worst, absi(_line(c, OUT0).size() + _line(c, OUT1).size() - _line(t, OUT0).size() - _line(t, OUT1).size()))
					tick += 8
				t.call("step_to", tick)
				c.call("step_to", tick)
				var o0 := _line(c, OUT0).size() - _line(t, OUT0).size()
				var o1 := _line(c, OUT1).size() - _line(t, OUT1).size()
				var turn := 0 if o0 == 0 and o1 == 0 and _line(c, OUT0).keys() == _line(t, OUT0).keys() else 1
				var its := (c.call("items") as PackedInt64Array).size() / 5
				if on:
					print("speed %d, %d ahead: before the read %d too many, after it at most %d; in the end %d and %d, names %s, items %d" % [speed, k, was, worst, o0, o1, "right" if turn == 0 else "WRONG", its])
					_check(worst <= (1 if walk_back > 32 else 0) and turn == 0 and its == 26, "speed %d, %d ahead: all back, the turn too" % [speed, k])
				else:
					print("speed %d, %d ahead, off: before %d, after %d, in the end %d and %d, items %d" % [speed, k, was, worst, o0, o1, its])


static func _all(e: RefCounted) -> Array:
	var its: PackedInt64Array = e.call("items")
	var out := []
	for q in range(0, its.size(), 5):
		out.append(its.slice(q, q + 5))
	return out


## Both engines from the same start; the truth's splitter stands (a hold) until `stand`, the client doesn't hear of it but
## by the reads of the inputs from `first` on. What the client let over goes back, and at the end both have the same.
func _kinds() -> void:
	var cases := [
		{"what": "one input"},
		{"what": "both inputs", "both": true},
		{"what": "both inputs, the first goes first", "both": true, "in_prio": 0},
		{"what": "both inputs, the second goes first", "both": true, "in_prio": 1},
		{"what": "one output goes first", "out_prio": 1},
		{"what": "a filter", "filter": 7, "out_prio": 0, "kinds": true},
		{"what": "both inputs and a filter", "both": true, "filter": 7, "out_prio": 1, "kinds": true},
		{"what": "slow belts before a fast splitter", "speed": 16, "feeder": 8},
		{"what": "fast belts before a slow splitter", "speed": 8, "feeder": 16},
		{"what": "slow belts after it", "speed": 16, "after": 8},
		{"what": "the first two's names swapped, one over", "swap": true, "stand": 6},
		{"what": "the first two's names swapped, two over", "swap": true, "stand": 14},
		{"what": "stands, goes, stands again", "again": true},
		{"what": "an older read after a newer one", "old": true},
		{"what": "already in the picture", "drawn": true},
	]
	for o: Dictionary in cases:
		var got := {}
		for with: int in [0, 1, 2]:  # nothing, cross-kept, cross-date too
			var on := with > 0
			var speed := int(o.get("speed", 8))
			var pieces := _pieces(speed, 8, 12, int(o.get("feeder", 0)), int(o.get("after", 0)))
			var its := _supply(20, 64, 0, 8)
			if o.has("kinds"):
				for q in range(3, its.size(), 10):
					its[q] = 8
			if o.has("both"):
				for q in range(0, 100, 5):
					its.append_array([IN1 if its[q] == IN0 else its[q] + 1000, its[q + 1], its[q + 2] + 1000, its[q + 3], 1])
			var t: RefCounted = ClassDB.instantiate("BeltLinesNative")
			var c: RefCounted = Adapter.new().eng
			if c.has_method("set_cross_kept"):
				c.call("set_cross_kept", on)
				c.call("set_cross_date", with == 2)
			elif on:
				continue
			t.call("set_window", 32)
			t.call("set_det_split", false)
			t.call("build", pieces, its, START)
			var ci := its.duplicate()
			if o.has("swap"):
				ci[2] = 1002
				ci[7] = 1001
			c.call("build", pieces, ci, START)
			for e: RefCounted in [t, c]:
				e.call("set_junctions", PackedInt64Array([1, UNIT, 0, IN0, IN1, OUT0, OUT1, int(o.get("in_prio", -1)), int(o.get("out_prio", -1)), int(o.get("filter", 0)), 0]))
			var stand := START + int(o.get("stand", 20))
			for h in 2:
				t.call("add_hold", 0, h, START + 1, stand)
				if o.has("again"):
					t.call("add_hold", 0, h, stand + 20, stand + 40)
			var before := _all(c).size()
			var tick := stand
			var over := 0
			var after := 0
			var older := PackedInt64Array()
			var jump := 0
			for n in 9:
				t.call("step_to", tick)
				c.call("step_to", tick)
				var obs := _obs_read(t, IN0, tick)
				if o.has("both"):
					obs.append_array(_obs_read(t, IN1, tick))
				if n == 0:
					over = _line(c, OUT0).size() + _line(c, OUT1).size() - _line(t, OUT0).size() - _line(t, OUT1).size()
				if o.has("drawn") and on:
					c.call("set_drawn_tick", tick)
				if o.has("old") and n == 0:
					older = obs
				else:
					var p0 := _line(c, OUT0).values() + _line(c, OUT1).values()
					c.call("observe", obs, tick)
					if o.has("old") and n == 1:
						c.call("observe", older, tick)
					if o.has("drawn"):
						var p1 := _line(c, OUT0).values() + _line(c, OUT1).values()
						for x: int in p0:
							jump += 0 if p1.has(x) else 1
				if n == 0:
					after = _line(c, OUT0).size() + _line(c, OUT1).size() - _line(t, OUT0).size() - _line(t, OUT1).size()
				if verbose:
					print("   t%d game %s | %s %s" % [tick, str(_line(t, IN0)).left(60), _line(t, OUT0), _line(t, OUT1)])
					print("      here %s | %s %s items %d" % [str(_line(c, IN0)).left(60), _line(c, OUT0), _line(c, OUT1), _all(c).size()])
				tick += 9
			var bad := 0
			for h in 2:
				var a := _line(t, [OUT0, OUT1][h])
				var b := _line(c, [OUT0, OUT1][h])
				for u: int in a:
					bad += 0 if b.has(u) and absi(int(b[u]) - int(a[u])) <= speed * (9 if o.has("again") else 1) else 1  # (stands again between two reads: no word says when)
				for u: int in b:
					bad += 0 if a.has(u) else 1
			var same := _all(c).size() == before and _all(t).size() == before
			got[on] = {"over": over, "after": after, "bad": bad, "same": same, "jump": jump}
			var ws: Dictionary = c.call("wire_stats")
			print("%s, %s: over too early %d, after the first read %d, in the end %d wrong, items %d of %d%s" % [o.what, ["off", "kept", "kept and date"][with], over, after, bad, _all(c).size(), before,
				"" if not on else " (seen %d, back %d, drawn %d, late %d, by hold %d, dated %d)" % [ws.kept_seen, ws.kept_back, ws.kept_drawn, ws.kept_late, ws.kept_far, ws.dated]])
			if on:
				_check(same, "%s: no item more or less" % o.what)
				if o.has("drawn"):
					_check(jump == 0, "%s: nothing jumps" % o.what)
				elif o.has("old"):
					# (the newer read's places are written: what crossed before it stays over)
					_check(bad < int(got[false].bad), "%s: better than without" % o.what)
				else:
					_check(bad == 0, "%s: the same as the game's in the end" % o.what)
					_check(after == 0, "%s: all back" % o.what)
		_check(not got.has(true) or int(got[false].over) > 0, "%s: the client was ahead" % o.what)


## The splitter is mined while the client is ahead; the input's read comes after that.
func _mined() -> void:
	var left := []
	for with: int in [0, 2]:
		var c: RefCounted = Adapter.new().eng
		if c.has_method("set_cross_kept"):
			c.call("set_cross_kept", with > 0)
			c.call("set_cross_date", with > 0)
		c.call("build", _pieces(8, 8, 12), _supply(20, 64, 0, 8), START)
		c.call("set_junctions", PackedInt64Array([1, UNIT, 0, IN0, IN1, OUT0, OUT1, -1, -1, 0, 0]))
		c.call("step_to", START + 5)
		c.call("observe", PackedInt64Array([OBS_READ, IN0, START + 5, 3, 1001, 7, 0, 1, 1002, 7, 64, 1, 1003, 7, 128, 1]), START + 5)
		c.call("step_to", START + 20)
		c.call("set_junctions", PackedInt64Array())
		c.call("patch", PackedInt64Array([10001, 256, 8, -1, END_DEAD, STRAIGHT, 11001, 256, 8, -1, END_DEAD, STRAIGHT]),
			PackedInt64Array([IN0, IN1, OUT0, OUT1]), PackedInt64Array(), PackedInt64Array(), START + 20)
		var n := _all(c).size()
		c.call("observe", PackedInt64Array([OBS_READ, IN0, START + 21, 3, 1001, 7, 0, 1, 1002, 7, 64, 1, 1003, 7, 128, 1]), START + 21)
		c.call("step_to", START + 60)
		_check(_all(c).size() == n, "mined between two reads, %d: no item more or less" % with)
		left.append(n)
	print("mined between two reads: items left %s" % [left])


func _table() -> void:
	for extra: Dictionary in [{"mode": 2, "rows": true}, {"mode": 0}, {"mode": 0, "rows": true}, {"mode": 0, "out_reads": 30},
			{"mode": 0, "rows": true, "out_reads": 30}]:
		var got := {}
		for how: Array in [["read", false], ["calc", false], ["true", false], ["read", true], ["calc", true], ["true", true], ["switch", false], ["dates", false], ["both", false]]:
			var sum := {}
			var each := []
			for burst: int in [1, 2, 3]:
				for every: int in [8, 12, 16, 20, 30]:
					var o := {"every": every, "burst": burst, "how": how[0], "kept": how[1]}
					o.merge(extra)
					var r := _case(o)
					for k: String in r:
						sum[k] = int(sum.get(k, 0)) + int(r[k])
					each.append("%d(%d%%)" % [r.miss, 100 * int(r.gone_in) / int(r.crossed)] if how[0] == "read" and not how[1] else str(r.miss))
			got[how[0] + ("+kept" if how[1] else "")] = sum
			print("%s %-4s%s: of %d missing %d (outputs together %d) too many %d, items %d of %d | %s" % [extra, how[0],
				" kept" if how[1] else "     ", sum.truth, sum.miss, sum.net, sum.extra, sum.items_c, sum.items_t, " ".join(each)])
		print("   the switch: ", {"seen": got["switch"].seen, "taken back": got["switch"].taken, "drawn": got["switch"].drawn, "late": got["switch"].kept_late, "not gone": got["switch"].not_gone})
		_check(int(got["both"].items_c) == int(got["both"].items_t), "%s: both switches: no item more or less" % [extra])
		_check(int(got["both"].miss) * 50 <= int(got["read"].miss), "%s: both switches leave next to nothing missing" % [extra])
		if int(extra.mode) == 0:
			_check(int(got["switch"].miss) * 2 <= int(got["read"].miss), "%s: cross-kept alone: at most half" % [extra])
			_check(int(got["switch"].items_c) >= int(got["read"].items_c), "%s: cross-kept alone loses none that were kept without it" % [extra])
			_check(int(got["both"].extra) * 20 <= int(got["read"].extra), "%s: nor too many" % [extra])
		_check(int(got["true+kept"].miss) * 50 <= int(got["read"].miss), "%s: true dates and what was kept leave next to nothing missing" % [extra])
		_check(int(got["calc"].early) == 0, "%s: a date from two reads is never before the crossing" % [extra])
		if int(extra.mode) == 2:
			_check(int(got["calc"].miss) * 4 <= int(got["read"].miss), "words alone: dates from two reads cure it")
