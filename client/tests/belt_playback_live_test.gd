extends SceneTree
## Belt playback drawn live (--belt-playback=live, group belt-playback): made-up `pb` messages beside a real Belt v2 engine
## through the real drawing (belt_lines_draw.gd, belt_lines_draw_live.cpp), headless:
##
##   godot --headless --audio-driver Dummy --path client -s res://tests/belt_playback_live_test.gd
##
## A row of LANES lanes of 256 along x, lane 0's front at x 0, so an item's x is lane * 256 + place and goes down by SPEED a
## tick; the bridge reads lanes FIRST..LAST, each on its own tick of six. The game's items are known (`game`), Belt v2's
## are the same ones OFF 1/256 tile away. Every frame of every case: no item drawn twice, every item of the game drawn, none
## that isn't, no step over a quarter tile past the belt's own, and playback's items where the game has them, from the first
## tick on. Where v2 is so far off that its item lies nearer the one beside it (77 of 95), no eye can say which is which:
## there it is judged by place, and by name with the items 200 apart. A second row
## (z 1) holds a standing item, on a lane not listed again for ten readings.

const NativeLibrary := preload("res://scripts/native_library.gd")
const BeltLinesDraw := preload("res://scripts/world/belt_lines_draw.gd")
const BeltPlayback := preload("res://scripts/net/belt_playback.gd")
const LANES := 24
const FIRST := 4
const LAST := 7
const SPEED := 8
const EVERY := 6
const MARGIN := 12
const FIELDS := 7  # a trace row: uid, kind, x, z, who (1 playback, 2 and 3 v2), lane key, place
const STANDING := 900

var fails := 0


func _init() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_exists("BeltPlaybackLive"):
		print("belt_playback_live_test: SKIP (no native library with BeltPlaybackLive)")
		quit(0)
		return
	Run.tree_root = root
	for off: int in [0, 77, -77]:
		for gap: int in [200, 95, 68]:
			_ok_run(Run.new(off, gap), "v2 %+d/256 off" % off)
		_wrong_ids(off, 95)
		_wrong_ids(off, 68)  # (a full belt)
	_log_line()
	_lost()
	_late()
	_parts()
	_stop_and_start(77)
	_stop_and_start(-77)
	_new_phase()
	_lane_leaves()
	_lane_whole()
	_comes_back()
	_taken_at_end()
	_silence()
	_no_kind()
	_nothing_read()
	_splitter()
	print("belt_playback_live_test: %s" % ("PASS" if fails == 0 else "%d FAILED" % fails))
	quit(1 if fails > 0 else 0)


## The log's line says what came and what was drawn, also when a counter isn't there yet.
func _log_line() -> void:
	var line: String = BeltPlayback.summary({"pb_msgs": 1201, "pb_missing": 2, "pb_lanes_covered": 900, "pb_drawn": 3000, "pb_drawn_v2": 9000})
	_check(line.begins_with("[belt-playback] 1201 messages (2 ticks missed, 0 late") and line.contains("900 lanes covered, 3000 items by readings and 9000 by Belt v2"),
			"the log's line: %s" % line)


func _check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
	print("  %s %s" % ["ok  " if ok else "FAIL", what])


## The rules every case keeps; `near` how far playback's items may be from the game's.
func _ok_run(r: Run, what: String, near := 4.0) -> void:
	r.go()
	what += ", items %d apart%s" % [r.gap, ", by place" if r.by_place else ""]
	_check(r.twice == 0 and r.lacking == 0 and r.extra == 0 and r.jump <= 64.0 and r.worst <= near,
		"%s: twice %d, not drawn %d, not the game's %d, worst step %.1f/256, playback worst %.1f/256 off, by playback %d by v2 %d %s" % [
		what, r.twice, r.lacking, r.extra, r.jump, r.worst, r.by[1], r.by[2], r.first_bad])
	_check(r.by[1] > 0 and r.by[2] > 0, "%s: both draw" % what)
	var st := r.counts()
	_check(int(st["pb_swaps"]) > 0 and int(st["pb_over_tile"]) == 0 and int(st["pb_no_way"]) == 0, "%s: change-overs %s, largest %.2f tile, not slid %s, no way %s" % [what,
		st["pb_swaps"], st["pb_offset_max"], st["pb_over_tile"], st["pb_no_way"]])
	_start(r, what)
	r.done()


## Belt v2's ids one item on from the game's, as when a queue it holds is one short: right by place, wrong by id.
func _wrong_ids(v2_off: int, gap: int) -> void:
	var r := Run.new(v2_off, gap)
	r.ids_on = 1
	r.go()
	_check(r.lacking == 0 and r.extra == 0 and r.by[1] > 0 and r.by[2] > 0,
		"v2's ids one item on, %+d/256 off, items %d apart: places with no item %d, items with no place %d, by playback %d by v2 %d %s" % [
		v2_off, gap, r.lacking, r.extra, r.by[1], r.by[2], r.first_bad])
	_start(r, "v2's ids one item on, %+d/256 off, items %d apart" % [v2_off, gap])
	r.done()


## What the first ticks of playback cost, on their own: lanes come and go as the player walks.
func _start(r: Run, what: String, most := 0) -> void:
	_check(r.start[0] + r.start[1] <= most, "%s: at the start %.1f item-ticks hidden, %.1f doubled, over at tick %.0f of %.0f (at most %d item-frames)" % [
		what, r.start[0] / 3.0, r.start[1] / 3.0, r.start_over, r.settle, most])


func _lost() -> void:
	for every: int in [7, 23]:
		for gap: int in [200, 95]:
			var r := Run.new(77, gap)
			r.lose = func(k: int) -> bool: return k % every == 0
			_ok_run(r, "every %dth message lost" % every, 24.0)


func _late() -> void:
	for gap: int in [200, 95]:
		var r := Run.new(-77, gap)
		r.delay = func(k: int) -> int: return 5 if k % 11 == 0 else 0
		_ok_run(r, "every 11th message 5 ticks late", 8.0)


func _parts() -> void:
	for gap: int in [200, 95]:
		var r := Run.new(77, gap)
		r.parts = 2
		_ok_run(r, "messages in two parts")
		r = Run.new(77, gap)
		r.parts = 2
		r.lose_part = func(k: int) -> bool: return k % 13 == 0
		_ok_run(r, "a part lost now and then", 24.0)


## `on` 0 in the middle: v2 draws everything from there, slid; then the bridge starts again.
func _stop_and_start(v2_off: int) -> void:
	for gap: int in [200, 95]:
		var r := Run.new(v2_off, gap)
		r.off_from = 150
		r.off_to = 220
		_ok_run(r, "stopped and started again, v2 %+d/256 off" % v2_off)
		_check(r.who_at.get(200, [])[1] == 0 and r.who_at.get(300, [])[1] > 0, "stopped: v2 alone; started: playback again")


## The start's stop was lost: the lanes come on other ticks than before.
func _new_phase() -> void:
	var r := Run.new(77)
	r.phase_from = 170
	_ok_run(r, "lanes on another tick of six", 8.0)
	_check(int(r.stats.get("pb_forgot", 0)) == 1, "a new phase: everything forgotten once")


func _lane_leaves() -> void:
	var r := Run.new(-77)
	r.gone_lane = 5
	r.gone_from = 160
	_ok_run(r, "a lane leaves the ones read")
	_check(not r.play_lanes_after.has(5) and r.play_lanes_after.has(6), "the lane that left is v2's (%s)" % [r.play_lanes_after.keys()])


## A lane that leaves, and later comes in again, changes hands whole: in that frame each item on it is where the one that
## draws it from now on has it. Nothing is carried on, nothing slides.
func _lane_whole() -> void:
	for v2_off: int in [-40, 20]:
		var r := Run.new(v2_off, 95)
		r.gone_lane = 5
		r.gone_from = 160
		r.gone_to = 230
		_ok_run(r, "a lane leaves and comes in again, v2 %+d/256 off" % v2_off)
		var to := {1: [], 2: []}  # who draws from now on -> how far each item is from its place there, in the first frame
		var was := 1
		for f: Array in r.on_gone:  # [drawn tick, {uid: [who, how far from the game's]}]
			var whos := {}
			for e: Array in f[1].values():
				whos[e[0]] = true
			if whos.size() == 1 and not whos.has(was):
				was = whos.keys()[0]
				if f[0] > 100.0:
					for e: Array in f[1].values():
						to[was].append(absf(e[1] - (v2_off if was == 2 else 0)))
		_check(to[1].size() >= 2 and to[2].size() >= 2 and to[1].max() < 1.0 and to[2].max() < 1.0,
			"the whole row at once, v2 %+d/256 off: to v2 %s, to playback %s" % [v2_off, to[2], to[1]])


## An item taken off the belt and put back on the same lane, further up, and one on its way out of its lane.
func _comes_back() -> void:
	var r := Run.new(77)
	r.took = {13: [180, 214, 7 * 256 + 100]}  # (off lane 5, back on 7)
	r.go()
	var t := 180
	_check(r.seen_when(13, 187, 205).is_empty(), "taken off: not drawn while it is off (%s)" % [r.seen_when(13, 187, 205)])
	_check(not r.seen_when(13, t - 6, t - 1).is_empty() and not r.seen_when(13, 222, 240).is_empty(), "drawn before and after")
	# (v2 is not told here, so it still has the item where it was; past the lanes read that is v2's own to draw)
	_check(r.twice_near == 0, "never twice at one place (%d) %s" % [r.twice_near, r.first_bad])
	r.done()


## An item taken off just before its lane's end: the lane ahead is read without it, so it isn't carried on over it.
func _taken_at_end() -> void:
	var r := Run.new(0)
	r.took = {13: [182, 1 << 30, 0]}  # (at 1348 then, 68 before lane 5's end)
	r.go()
	var on := r.seen_when(13, 170, 181)
	var after := r.seen_when(13, 188, 220)  # (then it would be past the lanes read, where v2, not told here, has it still)
	_check(not on.is_empty() and after.is_empty(), "taken off near a lane's end: not carried on (%s)" % [after.slice(0, 6)])
	r.done()


## The bridge says no more (no stop either): played on for two readings, then v2's, with no jump.
func _silence() -> void:
	var r := Run.new(77)
	r.lose = func(k: int) -> bool: return k >= 180
	_ok_run(r, "the messages end", 24.0)
	_check(r.who_at.get(180 + 20, [0, 0])[1] == 0, "then v2 draws every item")


## An item the bridge never told a kind for is v2's, everywhere.
func _no_kind() -> void:
	var r := Run.new(20)
	r.unnamed = 15  # (it goes over all the lanes read)
	r.go()
	_check(r.twice == 0 and r.lacking == 0 and r.who_of.get(15, {}).keys() == [2], "no kind known: v2 draws it, once (%s)" % [r.who_of.get(15)])
	_check(int(r.counts()["pb_no_kind"]) > 0, "counted")
	r.done()


## Attached and nothing read: v2's own frames, to the byte.
func _nothing_read() -> void:
	var a := Run.new(0)
	var b := Run.new(0)
	a.lose = func(_k: int) -> bool: return true
	b.live = false
	a.go()
	b.go()
	_check(a.hash_text == b.hash_text and a.hash_text != "", "nothing read: the buffers are v2's own")
	a.done()
	b.done()


## A queue at a splitter whose output goes on in steps: an item waits at the input's front and comes on once the one before
## it is a spacing past the output's start, right behind it. Read every six ticks, the lanes before and after on ticks of
## their own: which side playback draws each item on, against the game's, tick by tick. Belt v2 has no items here. When an
## item went over is known to within five ticks, so less than two ticks an item is the game's rule at work: the move spread
## evenly between its two readings is 2.1 to 2.7 ticks off here, up to five for one item.
func _splitter() -> void:
	for apart: int in [1, 3, 5]:
		for wait: int in [13, 17, 22]:
			var r := _through_splitter(apart, wait)
			_check(r[0] >= 7 and r[1] < 2 * int(r[0]) and r[2] <= 4 and r[3] == 0,
				"a splitter, outputs read %d ticks after inputs, a step every %d: %d items over, %d item-ticks on the wrong side (at most %d of one), nearer than 32/256 to another there %d" % [
				apart, wait, r[0], r[1], r[2], r[3]])


func _through_splitter(apart: int, wait: int) -> Array:
	const BACK := [18 * 8 + 1, 256, 512]  # key, length, its front's x: a belt, the splitter's input, an output, a belt
	const IN := [17 * 8 + 1, 128, 384]
	const OUT := [17 * 8 + 5, 128, 256]
	const FRONT := [16 * 8 + 1, 256, 0]
	const OUT_2 := [17 * 8 + 7, 128, 256]
	var way := [BACK, IN, OUT, FRONT]
	var pieces := PackedInt64Array()
	var meta := PackedInt64Array()
	for lane: Array in way + [OUT_2]:
		var next: Array = {BACK: IN, OUT: FRONT}.get(lane, [-1])
		pieces.append_array(PackedInt64Array([lane[0], lane[1], SPEED, next[0], {IN: 4, FRONT: 1, OUT_2: 1}.get(lane, 0), 0]))
		var z := 256 if lane == OUT_2 else 0
		meta.append_array(PackedInt64Array([lane[0], 1, 256, 0, lane[2], z, lane[2] + lane[1] / 2, z, lane[2] + lane[1], z]))
	var eng: RefCounted = ClassDB.instantiate("BeltLinesNative")
	eng.call("set_junctions", PackedInt64Array([1, 7, 0, IN[0], -1, OUT[0], OUT_2[0], -1, -1, 0, 0]))
	eng.call("build", pieces, PackedInt64Array(), 0)
	var draw: Node = BeltLinesDraw.new()
	draw.set("mode", "cpu")
	root.add_child(draw)
	var pb: RefCounted = BeltPlayback.new()
	draw.call("play_live", pb.get("source"))
	draw.call("attach", eng)
	draw.call("set_pieces", meta)
	draw.call("set_height", 0.2)
	draw.get("native").call("set_live_trace", true)
	var xs: Array[int] = []  # the queue, front first
	for i in 24:
		xs.append(i * 64 if i < 6 else 384 + (i - 6) * 64)
	var first := 0  # items gone at the front
	var were := []  # tick -> {uid: x}
	var stats := {}
	var over := {}
	var wrong := {}
	var close := 0
	for t in 200:
		if t % wait == 0:
			first += 1
		for i in range(first, xs.size()):
			var before := xs[i - 1] if i > first else -64
			if xs[i] >= 384 and before < 384:  # (at the splitter: up to its front, then on right behind the one before)
				xs[i] = before + 64 if xs[i] == 384 and before <= 320 else maxi(384, xs[i] - SPEED)
			else:
				xs[i] = maxi(before + 64, xs[i] - SPEED)
		var now := {}
		for i in range(first, xs.size()):
			now[i + 1] = xs[i]
		were.append(now)
		eng.call("step_to", t + 1)
		var l := PackedInt64Array()
		var n := PackedInt64Array()
		for lane: Array in way:
			if t % EVERY == (0 if lane in [BACK, IN] else apart):
				var has: Array = now.keys().filter(func(u: int) -> bool: return now[u] >= lane[2] and now[u] < lane[2] + lane[1])
				l.append_array(PackedInt64Array([lane[0], has.size()]))
				for u: int in has:
					l.append_array(PackedInt64Array([u, now[u] - lane[2]]))
					n.append_array(PackedInt64Array([u, 7, 1]))
		pb.call("take", {"t": "pb", "k": t, "e": EVERY, "on": 1, "part": 1, "parts": 1, "n": n, "l": l, "d": []}, stats)
		var at := t - MARGIN
		if at < 0:
			continue
		draw.call("frame", PackedInt64Array(), float(at), null)
		var rows: PackedFloat64Array = draw.get("native").call("live_trace")
		var drawn := {}
		for i in range(0, rows.size(), FIELDS):
			drawn[int(rows[i])] = rows[i + 2] * 256.0
		if at < 24:
			continue
		for u: int in drawn:
			for o: int in drawn:
				# (within a tile of the splitter: at the front the test takes items off by itself)
				close += 1 if u < o and drawn[u] > 128.0 and (drawn[u] < 384.0) == (drawn[o] < 384.0) and absf(drawn[u] - drawn[o]) < 32.0 else 0
			var game: int = were[at].get(u, -1)
			if game >= 0 and int(were[at - 1].get(u, -1)) >= 384 and game < 384:
				over[u] = true
			if game >= 0 and (game < 384) != (drawn[u] < 384.0):
				wrong[u] = int(wrong.get(u, 0)) + 1
	draw.free()
	return [over.size(), wrong.values().reduce(func(a: int, b: int) -> int: return a + b, 0), wrong.values().max() if not wrong.is_empty() else 0, close]


class Run:
	static var tree_root: Node = null  # the tree's root
	var off := 0
	var live := true
	var lose := func(_k: int) -> bool: return false
	var lose_part := func(_k: int) -> bool: return false
	var delay := func(_k: int) -> int: return 0
	var parts := 1
	var off_from := -1
	var off_to := -1
	var phase_from := 1 << 30
	var gone_lane := -1
	var gone_from := 1 << 30
	var gone_to := 1 << 30
	var on_gone := []  # a frame: [drawn tick, {uid: [who, its place less the game's]}], the moving items both have on that lane
	var took := {}  # uid -> [the tick it is off from, the one it is back on, its x then]
	var unnamed := -1
	var gap := 200
	var by_place := false  # v2's item nearer the one beside it than its own, or under another's id
	var settle := 24.0  # drawn ticks counted in `start`
	var start := [0, 0]  # item-frames hidden, doubled in them
	var start_over := 0.0
	var ids_on := 0  # v2 has each item under the id of the one this many further on

	var stats := {}
	var twice := 0
	var twice_near := 0  # one of `took`, within a tile
	var lacking := 0
	var extra := 0
	var jump := 0.0  # the largest step past the belt's own, 1/256
	var worst := 0.0  # playback's farthest from the game, slides left out
	var by := [0, 0, 0]
	var first_bad := ""
	var who_at := {}  # drawn tick -> [_, by playback, by v2] on the moving row
	var who_of := {}  # uid -> {who: true}
	var play_lanes_after := {}  # lanes playback drew on well after gone_from
	var hash_text := ""

	var _eng: RefCounted
	var _draw: Node
	var _pb: RefCounted = BeltPlayback.new()
	var _starts := {}  # uid -> x at tick 0
	var _was := {}  # lane -> [what it had, how often told since it changed, readings since it was listed]
	var _named := {}
	var _held := []  # [the tick to give it on, message]
	var _last := {}  # uid -> [drawn tick, x, who, since when]
	var _drawn := {}  # uid -> [drawn ticks]
	const END := 360
	const MIDDLE := [500.0, 2700.0]

	func _init(v2_off: int, items_apart := 200) -> void:
		off = v2_off
		gap = items_apart

	static func key(lane: int, row := 0) -> int:
		return (100 * row + lane + 1) * 8 + 1

	## Where the game has an item, or -1.
	func game(uid: int, t: float) -> float:
		if uid == STANDING:
			return 5 * 256.0
		var x := float(_starts[uid]) - SPEED * t
		if took.has(uid) and t >= float(took[uid][0]):
			x = -1.0 if t < float(took[uid][1]) else float(took[uid][2]) - SPEED * (t - float(took[uid][1]))
		return x if x >= 0.0 else -1.0

	func go() -> void:
		by_place = ids_on > 0 or absi(off) * 2 > gap
		var pieces := PackedInt64Array()
		var meta := PackedInt64Array()
		for row in 2:
			for lane in LANES:
				pieces.append_array(PackedInt64Array([key(lane, row), 256, SPEED, key(lane - 1, row) if lane > 0 else -1,
					1 if row == 0 else 0, 0]))
				meta.append_array(PackedInt64Array([key(lane, row), 1, 256, 0, lane * 256, row * 256, lane * 256 + 128, row * 256,
					lane * 256 + 256, row * 256]))
		var items := PackedInt64Array()
		for i in 5510 / gap:  # (uneven gaps: over the lanes' ends at every point of the six ticks)
			_starts[i + 1] = 400 + i * gap + (i % 2) * 4
		_starts[STANDING] = 0
		for uid: int in _starts:
			var x: int = _starts[uid] + off
			if uid != STANDING and x < LANES * 256:
				var named := uid if uid == STANDING else uid + ids_on
				items.append_array(PackedInt64Array([key(x / 256), x % 256, named, 7, 1]))
		_eng = ClassDB.instantiate("BeltLinesNative")
		_eng.call("build", pieces, items, 0)
		_draw = BeltLinesDraw.new()
		_draw.set("mode", "cpu")
		tree_root.add_child(_draw)
		if live:
			_draw.call("play_live", _pb.get("source"))
		_draw.call("attach", _eng)
		_draw.call("set_pieces", meta)
		_draw.call("set_height", 0.2)
		var native: RefCounted = _draw.get("native")
		native.call("set_live_trace", true)
		for t in range(1, END):
			_eng.call("step_to", t)
			_read(t)
			if t < 2 * MARGIN:
				_draw.call("frame", PackedInt64Array(), 0.0, null)  # (v2's tables start with the first frame)
				continue
			for part: float in [0.0, 0.35, 0.7]:
				var drawn := t - MARGIN + part
				_draw.call("frame", PackedInt64Array(), drawn, null)
				if live:
					if by_place:
						_look_places(native.call("live_trace"), drawn)
					else:
						_look(native.call("live_trace"), drawn)
				if t % 10 == 0:
					hash_text = (hash_text + _buffers(native)).md5_text()

	func done() -> void:
		_draw.free()

	func counts() -> Dictionary:
		return (_pb.get("source") as RefCounted).call("drawn_stats")

	func seen_when(uid: int, from: int, to: int) -> Array:
		return (_drawn.get(uid, []) as Array).filter(func(t: float) -> bool: return t >= from and t <= to)

	func _buffers(native: RefCounted) -> String:
		return Marshalls.raw_to_base64((native.call("buf", 7) as PackedFloat32Array).to_byte_array()).md5_text()

	## The bridge at tick t: the lanes due, those listed that changed, once more, and every tenth reading.
	func _read(t: int) -> void:
		for h: Array in _held.duplicate():
			if int(h[0]) <= t:
				_held.erase(h)
				_pb.call("take", h[1], stats)
		if off_from >= 0 and t >= off_from and t < off_to:
			_was.clear()
			_named.clear()
			if t < off_from + 3:
				_pb.call("take", {"t": "pb", "k": t, "e": EVERY, "on": 0, "part": 1, "parts": 1, "n": [], "l": [], "d": []}, stats)
			return
		if t == phase_from:
			_was.clear()
			_named.clear()
		var rows: Array = []
		for lane in range(FIRST, LAST + 1):
			if (lane * 5 + (2 if t >= phase_from else 0)) % EVERY == t % EVERY and not (lane == gone_lane and t >= gone_from and t < gone_to):
				rows.append([key(lane), _on_lane(lane, t)])
		if t % EVERY == 5 * 5 % EVERY:  # (with lane 5: a message of two lanes, so two parts of one)
			rows.append([key(5, 1), [[STANDING, 0]]])
		var msgs: Array = []
		for p in parts:
			var l := PackedInt64Array()
			var n := PackedInt64Array()
			for i in range(p, rows.size(), parts):
				var lane_key: int = rows[i][0]
				var has: Array = rows[i][1]
				var w: Array = _was.get(lane_key, [null, 0, 0])
				w[2] += 1
				w[1] = 0 if w[0] == null or w[0] != has else int(w[1]) + 1
				w[0] = has
				if int(w[1]) <= 1 or int(w[2]) >= 10:
					w[2] = 0
					l.append_array(PackedInt64Array([lane_key, has.size()]))
					for it: Array in has:
						l.append_array(PackedInt64Array(it))
						if not _named.has(it[0]) and it[0] != unnamed:
							n.append_array(PackedInt64Array([it[0], 7, 1]))
							_named[it[0]] = true
				_was[lane_key] = w
			var gone: Array = [key(gone_lane)] if gone_lane >= 0 and t >= gone_from and t < gone_from + 12 and t % EVERY == gone_lane * 5 % EVERY else []
			msgs.append({"t": "pb", "k": t, "e": EVERY, "on": 1, "part": p + 1, "parts": parts, "n": n, "l": l, "d": gone})
		if bool(lose.call(t)):
			_was_lost(msgs)
			return
		for m: Dictionary in msgs:
			if int(m["part"]) == 1 and bool(lose_part.call(t)):
				_was_lost([m])
				continue
			var late: int = delay.call(t)
			if late > 0:
				_held.append([t + late, m])
			else:
				_pb.call("take", m, stats)

	## (a kind told in a lost message is told again: the bridge names an item each time its lane is listed after a gap)
	func _was_lost(msgs: Array) -> void:
		for m: Dictionary in msgs:
			for i in range(0, (m["n"] as PackedInt64Array).size(), 3):
				_named.erase(int(m["n"][i]))

	func _on_lane(lane: int, t: int) -> Array:
		var out: Array = []
		for uid: int in _starts:
			var x := game(uid, t)
			if uid != STANDING and x >= 0.0 and int(x) / 256 == lane:
				out.append([uid, int(x) % 256])
		out.sort_custom(func(a: Array, b: Array) -> bool: return a[1] < b[1])
		return out

	func _lacks(drawn: float) -> void:
		if off != 0 and drawn < settle:
			start[0] += 1
			start_over = drawn
		else:
			lacking += 1

	func _spare(drawn: float) -> void:
		if off != 0 and drawn < settle:
			start[1] += 1
			start_over = drawn
		else:
			extra += 1

	func _bad(what: String) -> void:
		if first_bad.length() < 300:
			first_bad += " | " + what

	## By place alone: the row's drawn items one to one with the game's in order, each within 90/256, as many as can be;
	## those left over counted two tiles and more round the lanes read (at the row's ends v2's come and go by its offset).
	func _look_places(rows: PackedFloat64Array, drawn: float) -> void:
		var has: Array[float] = []
		var games: Array[float] = []
		var who_n := [0, 0, 0]
		for i in range(0, rows.size(), FIELDS):
			if int(rows[i]) != STANDING:
				has.append(rows[i + 2] * 256.0)
				who_n[mini(int(rows[i + 4]), 2)] += 1
		for who in 3:
			by[who] += who_n[who]
		who_at[int(drawn)] = who_n
		for uid: int in _starts:
			if uid != STANDING and game(uid, drawn) >= 0.0:
				games.append(game(uid, drawn))
		has.sort()
		games.sort()
		# (the cheapest way through both lists, at most four items apart: a pair costs its distance, one left over a tile)
		const FAR := 1.0e9
		var cost: Array[PackedFloat64Array] = []
		for g in games.size() + 1:
			var row := PackedFloat64Array()
			row.resize(has.size() + 1)
			row.fill(FAR)
			for h in range(maxi(0, g - 4), mini(has.size(), g + 4) + 1):
				var least := 0.0 if g == 0 and h == 0 else FAR
				if g > 0:
					least = minf(least, cost[g - 1][h] + 256.0)
				if h > 0:
					least = minf(least, row[h - 1] + 256.0)
				if g > 0 and h > 0 and absf(games[g - 1] - has[h - 1]) <= 90.0:
					least = minf(least, cost[g - 1][h - 1] + absf(games[g - 1] - has[h - 1]))
				row[h] = least
			cost.append(row)
		var g := games.size()
		var h := has.size()
		while g > 0 or h > 0:
			if g > 0 and h > 0 and absf(games[g - 1] - has[h - 1]) <= 90.0 \
					and is_equal_approx(cost[g][h], cost[g - 1][h - 1] + absf(games[g - 1] - has[h - 1])):
				g -= 1
				h -= 1
			elif h == 0 or (g > 0 and is_equal_approx(cost[g][h], cost[g - 1][h] + 256.0)):
				g -= 1
				if games[g] > MIDDLE[0] and games[g] < MIDDLE[1]:
					_lacks(drawn)
					_bad("nothing at %.1f, %.2f" % [games[g], drawn])
			else:
				h -= 1
				if has[h] > MIDDLE[0] and has[h] < MIDDLE[1]:
					_spare(drawn)
					_bad("at %.1f nothing of the game's, %.2f" % [has[h], drawn])

	func _look(rows: PackedFloat64Array, drawn: float) -> void:
		var here := {}
		var on := {}
		var who_n := [0, 0, 0]
		for i in range(0, rows.size(), FIELDS):
			var uid := int(rows[i])
			var x := rows[i + 2] * 256.0
			var who := mini(int(rows[i + 4]), 2)
			if here.has(uid):
				twice += 1
				twice_near += 1 if took.has(uid) and absf(x - float(_last[uid][1])) < 256.0 else 0
				_bad("%d twice at %.2f" % [uid, drawn])
			here[uid] = true
			by[who] += 1
			if uid != STANDING:
				who_n[who] += 1
			if not who_of.has(uid):
				who_of[uid] = {}
			who_of[uid][who] = true
			(_drawn.get_or_add(uid, []) as Array).append(drawn)
			var at := game(uid, drawn)
			if uid != STANDING and at >= 0.0 and int(at) / 256 == gone_lane and int(at + off) / 256 == gone_lane:
				on[uid] = [who, x - at]
			if at < 0.0 and x > 100.0 and x < LANES * 256 - 100.0 and not took.has(uid):
				extra += 1
				_bad("%d drawn at %.1f, the game has it not, %.2f" % [uid, x, drawn])
			var since := drawn
			if _last.has(uid) and drawn - float(_last[uid][0]) < 0.6:
				var own := 0.0 if uid == STANDING else SPEED * (drawn - float(_last[uid][0]))
				var step := absf(float(_last[uid][1]) - own - x)
				if step > jump and not took.has(uid) and x > 1.0:
					jump = step
					if step > 64.0:
						_bad("%d went %.1f at %.2f" % [uid, step, drawn])
				since = float(_last[uid][3]) if int(_last[uid][2]) == who else drawn
			if who == 1 and drawn - since > 16.0 and at >= 0.0 and not took.has(uid):
				if absf(at - x) > worst:
					worst = absf(at - x)
					if worst > 64.0:
						_bad("%d by playback at %.1f, the game's %.1f, %.2f" % [uid, x, at, drawn])
				if drawn > gone_from + 30 and uid != STANDING:
					play_lanes_after[int(x) / 256] = true
			_last[uid] = [drawn, x, who, since]
		who_at[int(drawn)] = who_n
		if not on.is_empty():
			on_gone.append([drawn, on])
		for uid: int in _starts:
			var at := game(uid, drawn)
			# (away from the row's own ends, where v2's items come and go OFF from the game's; the standing one is playback's alone)
			if uid == STANDING:
				lacking += 0 if here.has(uid) or drawn < 30.0 or off_from >= 0 or bool(lose.call(END)) or int(drawn) >= phase_from - 20 else 1
			elif at > 100.0 and float(_starts[uid]) + off < LANES * 256 and not here.has(uid) and not took.has(uid):
				_lacks(drawn)
				_bad("%d not drawn at %.2f (%.1f)" % [uid, drawn, at])
