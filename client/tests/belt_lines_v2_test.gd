extends SceneTree
## BeltLinesNative (the Lines engine, v2: client/native/belt_sim/src/lines_v2.*), headless:
##
##   godot --headless --audio-driver Dummy --path client -s res://tests/belt_lines_v2_test.gd
##
## 1. A full line is one block and moves by one number (flowing and standing, through a curve and an
##    underground's hidden piece).
## 2. A sparse flowing line is one block; when its front stops the walk splits it, the parts pack up and join
##    into one standing block again; a standing queue released from the front moves as one; an item squeezed
##    in (gap under 64) opens its gap and re-joins.
## 3. Every step is the measured walk item for item: a random line (puts closer than 64, takes, items let go at
##    the front, rebuilds) against a plain per-item copy of tools/belt_live/model.py's step_seg.
## 4. Hand-over conserves items: tier changes and rings of lines (one ring of one line) keep their count, each
##    hand-over written out on one line's ledger and in on the next one's.
## 5. The ledger never breaks across thousands of random events on a network, blocks stay as stored, and a
##    line whose gaps are all 64 is one block.
## 6. Rewind: the same random events, some handed over up to 20 ticks late, give the same state as all on
##    time (checked at checkpoints); sleeping lines skipped give the same state as every line stepped.
## Skips (exit 0) when the native library isn't there. Exit 1 at the first failure.

const NativeLibrary := preload("res://scripts/native_library.gd")
const GAP := 64
# lines_v2.h
const END_DEAD := 0
const END_SINK := 1
const END_OBSERVED := 2
const SH_STRAIGHT := 0
const SH_CURVE := 1
const SH_HIDDEN := 2
const END_SPLIT := 4
const END_SIDE := 5
const MODE_OBSERVED := 2

var fails := 0
var checks := 0


func _init() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_exists("BeltLinesNative"):
		print("belt_lines_v2_test: SKIP (no native library with BeltLinesNative)")
		quit(0)
		return
	_full_line_one_block()
	_split_and_join()
	_walk_reference()
	_hand_over()
	_seam_and_join()
	_ledger_fuzz()
	_rewind_fuzz()
	_local_edits()
	_splitters()
	_splitter_rewind_fuzz()
	_side_loads()
	_async_schedule()
	_sched_order()
	_skip_empty()
	_uid_absent()
	_end_hold_cancel_finite()
	_junctions_then_rewind()
	_piece_stopped()
	_spoilage()
	_splitters_c4_and_b_guards()
	print("belt_lines_v2_test: %d checks, %d failures" % [checks, fails])
	print("belt_lines_v2_test: %s" % ("PASS" if fails == 0 else "FAIL"))
	quit(1 if fails > 0 else 0)


func _ok(cond: bool, what: String) -> bool:
	checks += 1
	if not cond:
		fails += 1
		push_error("belt_lines_v2_test: " + what)
		print("FAIL: " + what)
	return cond


func _new() -> RefCounted:
	return ClassDB.instantiate("BeltLinesNative")


## Pieces as [key, length, speed, next, end, shape] chained front first: keys[0] is the front piece.
func _chain(keys: Array, lengths: Array, speed: int, end: int, shapes: Array = []) -> PackedInt64Array:
	var p := PackedInt64Array()
	for i in keys.size():
		var nxt: int = -1 if i == 0 else int(keys[i - 1])
		p.append_array([int(keys[i]), int(lengths[i]), speed, nxt, end if i == 0 else END_DEAD,
			int(shapes[i]) if i < shapes.size() else SH_STRAIGHT])
	return p


## Items at line places (the line's pieces front first with their lengths) as BeltLinesNative.build takes them.
func _items_at(places: Array, uids: Array, keys: Array, lengths: Array) -> PackedInt64Array:
	var out := PackedInt64Array()
	for i in places.size():
		var d: int = places[i]
		var off := 0
		for k in keys.size():
			if d < off + int(lengths[k]) or k == keys.size() - 1:
				out.append_array([int(keys[k]), d - off, int(uids[i]), 1, 1])
				break
			off += int(lengths[k])
	return out


# ------------------------------------------------------------------ 1

func _full_line_one_block() -> void:
	var keys := [1, 2, 3, 4, 5]
	var lens := [256, 295, 1280, 256, 256]  # a curve's outer lane, an underground's hidden part
	var shapes := [SH_STRAIGHT, SH_CURVE, SH_HIDDEN, SH_STRAIGHT, SH_STRAIGHT]
	var places := []
	var uids := []
	for i in 30:
		places.append(200 + i * GAP)
		uids.append(1000 + i)
	var e := _new()
	e.build(_chain(keys, lens, 16, END_DEAD, shapes), _items_at(places, uids, keys, lens), 0)
	_ok(e.line_count() == 1, "five pieces (curve, hidden underground) make one line")
	var b: PackedInt64Array = e.blocks(0)
	_ok(b.size() == 3 and b[1] == 30, "a full line is one block (%s)" % str(b))
	var prev_items: PackedInt64Array = e.line_items(0)
	for t in range(1, 40):
		e.step_to(t)
		var nb: PackedInt64Array = e.blocks(0)
		if not _ok(nb.size() == 3 and nb[1] == 30 and nb[2] == b[2], "tick %d: still one block of 30, same extent (%s)" % [t, str(nb)]):
			return
		var want := maxi(b[0] - 16, 0)
		_ok(nb[0] == want, "tick %d: the block's place moved by the step (%d -> %d, want %d)" % [t, b[0], nb[0], want])
		# every item moved by the same amount: only the block's one number changed
		var items: PackedInt64Array = e.line_items(0)
		var d := int(prev_items[1] - items[1])
		var same := true
		for q in range(0, items.size(), 3):
			same = same and int(prev_items[q + 1] - items[q + 1]) == d
		_ok(same, "tick %d: every item of the full line moved alike" % t)
		prev_items = items
		b = nb
	_ok(b[0] == 0, "the full line reached the end and stands as one block")
	var st: Dictionary = e.stats()
	_ok(int(st["splits"]) == 0, "a full line never split (%d)" % int(st["splits"]))


# ------------------------------------------------------------------ 2

func _split_and_join() -> void:
	var keys := [1, 2, 3, 4, 5, 6, 7, 8]
	var lens := [256, 256, 256, 256, 256, 256, 256, 256]
	# sparse: gaps of 100, flowing
	var places := []
	var uids := []
	for i in 12:
		places.append(400 + i * 100)
		uids.append(1 + i)
	var e := _new()
	e.build(_chain(keys, lens, 8, END_OBSERVED), _items_at(places, uids, keys, lens), 0)
	e.step_to(1)
	_ok(e.blocks(0).size() == 3, "a sparse line flowing the full step is one block (%s)" % str(e.blocks(0)))
	var max_blocks := 0
	for t in range(2, 400):
		e.step_to(t)
		max_blocks = maxi(max_blocks, e.blocks(0).size() / 3)
	var st: Dictionary = e.stats()
	_ok(int(st["splits"]) > 0 and max_blocks > 1, "its front stopping split it (%d splits, up to %d blocks)" % [int(st["splits"]), max_blocks])
	var b: PackedInt64Array = e.blocks(0)
	_ok(b.size() == 3 and b[0] == 0 and b[1] == 12 and b[2] == 11 * GAP, "the parts packed up and joined into one standing block (%s)" % str(b))
	_ok(e.line_info(0)[6] == 0, "a standing line sleeps")
	# release from the front: the queue moves as one
	e.front_gone(400, 1, PackedInt64Array([1]))
	var splits0 := int(e.stats()["splits"])
	for t in range(400, 420):
		e.step_to(t)
		var nb: PackedInt64Array = e.blocks(0)
		_ok(nb.size() == 3 and nb[1] == 11, "tick %d: the released queue is one block (%s)" % [t, str(nb)])
	_ok(int(e.stats()["splits"]) == splits0, "releasing a packed queue splits nothing")
	_ok(e.ledger(0)[6] == 1, "the item let go is on the ledger as out at the front")
	# a squeezed item (gap 20) opens and re-joins
	for t in range(420, 500):
		e.step_to(t)
	var items: PackedInt64Array = e.line_items(0)
	var mid := int(items[1 + 3 * 5])
	e.put(501, int(e.line_pieces(0)[mid / 256]), mid % 256 + 20, 98, 1, 1)
	e.step_to(501)
	_ok(e.blocks(0).size() > 3, "an item 20 behind another makes a block of its own (%s)" % str(e.blocks(0)))
	for t in range(502, 600):
		e.step_to(t)
	b = e.blocks(0)
	_ok(b.size() == 3 and b[1] == 12, "the squeezed item opened its gap and the line is one block again (%s)" % str(b))
	_ok(e.ledger_ok() and e.check_blocks(), "ledger and blocks after split and join")


# ------------------------------------------------------------------ 3: the walk, item for item

## tools/belt_live/model.py's step_seg for a line ending nowhere (or let go at the front): items [pos, uid] front first.
func _ref_step(items: Array, speed: int, length: int, gone: Dictionary) -> Array:
	var out := []
	var rem := 0
	var grow_left := speed
	var have_prev := false
	var prev_old := 0
	for it: Array in items:
		var old: int = it[0]
		var nw := 0
		if not have_prev:
			if gone.has(it[1]):
				continue
			nw = maxi(old - speed, 0)
			rem = speed - (old - nw)
		else:
			var g := old - prev_old
			if g > GAP:
				if rem > 0:
					rem -= mini(g - GAP, rem)
			elif g < GAP:
				var grow := mini(GAP - g, grow_left)
				if grow > 0:
					rem += grow
					grow_left -= grow
			nw = old - (speed - rem)
		if nw > old and nw > length - 1:
			nw = old
		if not out.is_empty() and nw < int(out[out.size() - 1][0]):
			return []  # model.py's back-end rule let an item pass another: undefined there (BeltLinesNative holds it)
		out.append([nw, it[1]])
		prev_old = old
		have_prev = true
	# what was let go but not at the front: gone too (BeltLinesNative's FRONT_GONE)
	var kept := []
	for it: Array in out:
		if not gone.has(it[1]):
			kept.append(it)
	return kept


func _ref_insert(items: Array, d: int, uid: int) -> void:
	var at := items.size()
	for i in items.size():
		if int(items[i][0]) > d:
			at = i
			break
	items.insert(at, [d, uid])


func _walk_reference() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 1977
	var total_ticks := 0
	var undefined := 0
	for run in 6:
		var keys := [11, 12, 13, 14]
		var lens := [256, 106, 1280, 256]
		var length := 0
		for l in lens:
			length += int(l)
		var speed: int = [8, 16, 24, 32][run % 4]
		var e := _new()
		e.set_window(0)
		var ref := []
		var d := rng.randi_range(0, 200)
		var places := []
		var uids := []
		var next_uid := 1
		while d < length:
			places.append(d)
			uids.append(next_uid)
			ref.append([d, next_uid])
			next_uid += 1
			d += GAP if rng.randf() < 0.6 else rng.randi_range(GAP + 1, 400)
		e.build(_chain(keys, lens, speed, END_OBSERVED, [SH_STRAIGHT, SH_CURVE, SH_HIDDEN, SH_STRAIGHT]),
			_items_at(places, uids, keys, lens), 0)
		for t in range(1, 1500):
			var gone := {}
			if not ref.is_empty() and int(ref[0][0]) < speed and rng.randf() < 0.3:
				gone[int(ref[0][1])] = true
			if not ref.is_empty() and rng.randf() < 0.01:
				gone[int(ref[rng.randi_range(0, ref.size() - 1)][1])] = true  # mid-line: gone after the step
			if not gone.is_empty():
				e.front_gone(t, 11, PackedInt64Array(gone.keys()))
			var puts := []
			if rng.randf() < 0.08:
				puts.append(rng.randi_range(0, length - 1))  # anywhere, any gap (under 64 too)
			for p: int in puts:
				var k := 0
				var off := 0
				while k < lens.size() - 1 and p >= off + int(lens[k]):
					off += int(lens[k])
					k += 1
				e.put(t, int(keys[k]), p - off, next_uid, 1, 1)
			e.step_to(t)
			var before_n := ref.size()
			ref = _ref_step(ref, speed, length, gone)
			if ref.is_empty() and before_n > 0 and before_n > gone.size():
				undefined += 1
				break
			for p: int in puts:
				_ref_insert(ref, p, next_uid)
				next_uid += 1
			var got: PackedInt64Array = e.line_items(0)
			var same := got.size() == ref.size() * 3
			if same:
				for i in ref.size():
					if got[i * 3] != int(ref[i][1]) or got[i * 3 + 1] != int(ref[i][0]):
						same = false
						break
			total_ticks += 1
			if not _ok(same, "run %d tick %d: the line's items are the walk's (speed %d)\n  v2  %s\n  ref %s" % [run, t, speed, str(got), str(ref)]):
				return
		_ok(e.ledger_ok() and e.check_blocks(), "run %d: ledger and blocks" % run)
	_ok(total_ticks > 6000, "the walk reference ran (%d ticks, %d runs stopped where model.py's back-end rule is undefined)" % [total_ticks, undefined])
	print("belt_lines_v2_test: walk reference, %d ticks item for item (%d runs stopped at an undefined back end)" % [total_ticks, undefined])


# ------------------------------------------------------------------ 4: hand-over

func _hand_over() -> void:
	# a yellow run into a red one into a blue one (tier changes cut the line), and back round into the yellow one
	var p := PackedInt64Array()
	p.append_array([1, 1024, 8, 5, END_DEAD, SH_STRAIGHT])
	p.append_array([2, 1024, 8, 1, END_DEAD, SH_STRAIGHT])
	p.append_array([5, 1024, 16, 6, END_DEAD, SH_STRAIGHT])
	p.append_array([6, 1024, 24, 2, END_DEAD, SH_STRAIGHT])
	# a ring of one speed: one line, cut at its lowest key, handing over into its own back
	p.append_array([20, 256, 16, 21, END_DEAD, SH_STRAIGHT])
	p.append_array([21, 256, 16, 22, END_DEAD, SH_CURVE])
	p.append_array([22, 256, 16, 23, END_DEAD, SH_STRAIGHT])
	p.append_array([23, 256, 16, 20, END_DEAD, SH_CURVE])
	var items := PackedInt64Array()
	var uid := 1
	for piece in [1, 2, 5, 6]:
		for pos in range(10, 1024, 90):
			items.append_array([piece, pos, uid, 1, 1])
			uid += 1
	for piece in [20, 21, 22]:
		for pos in range(0, 256, 64):
			items.append_array([piece, pos, uid, 1, 1])
			uid += 1
	var e := _new()
	var lines: int = e.build(p, items, 0)
	_ok(lines == 4, "tier changes cut: yellow, red, blue lines, and one ring line (%d)" % lines)
	_ok(e.line_info(e.line_of(20))[3] == e.line_of(20), "a ring of one speed is one line handing over into itself")
	var n0 := 0
	for li in lines:
		n0 += int(e.line_info(li)[5])
	var ok := true
	for t in range(1, 3000):
		e.step_to(t)
		if t % 50 == 0:
			var n := 0
			for li in lines:
				n += int(e.line_info(li)[5])
			ok = ok and n == n0 and e.ledger_ok() and e.check_blocks()
	_ok(ok, "3,000 ticks of hand-overs: the count never changed, ledgers and blocks hold")
	var outs := 0
	var ins := 0
	for li in lines:
		var g: PackedInt64Array = e.ledger(li)
		outs += int(g[5])
		ins += int(g[2])
	var hand := int(e.stats()["handovers"])
	_ok(hand > 500 and outs == hand and ins == hand, "every hand-over is out on one ledger and in on another (%d, out %d, in %d)" % [hand, outs, ins])


# ------------------------------------------------------------------ 4b: a ring's cut and a join of two speeds

## Where piece `key` has item `uid` (its place on the piece), -1 if not there.
func _place_on(e: RefCounted, key: int, uid: int) -> int:
	var have: PackedInt64Array = e.piece_items(key)
	for q in range(0, have.size(), 4):
		if have[q] == uid:
			return int(have[q + 3])
	return -1


## A ring of four express pieces (cut at key 20, its back piece 23) with the items given ([piece, pos, uid] ...),
## stepped `ticks` ticks.
func _ring(items: Array, ticks: int, seam: bool) -> RefCounted:
	var p := PackedInt64Array()
	for k in [20, 21, 22, 23]:
		p.append_array([k, 256, 24, 23 if k == 20 else k - 1, END_DEAD, SH_CURVE if k % 2 == 1 else SH_STRAIGHT])
	var its := PackedInt64Array()
	for it: Array in items:
		its.append_array([int(it[0]), int(it[1]), int(it[2]), 1, 1])
	var e := _new()
	e.set_ring_seam(seam)
	e.build(p, its, 0)
	e.step_to(ticks)
	e.set_ring_seam(true)
	return e


func _seam_and_join() -> void:
	# (G1 + the belt truth track's station L + a scratch Factorio 2.1 server, 4 tiers: lines_v2.cpp ring_seam_place)
	# A ring's cut moves an item crossing it its leftover step twice: from 16 at express (24) it lands 16 past the cut,
	# not 8; from 0, 48 past (the leftover 24 twice).
	var e := _ring([[20, 40, 1]], 2, true)
	_ok(_place_on(e, 23, 1) == 240, "a ring's cut: from 16 the leftover 8 twice, at 240 on the piece after it (%d)" % _place_on(e, 23, 1))
	e = _ring([[20, 40, 1]], 2, false)
	_ok(_place_on(e, 23, 1) == 248, "--belt-v2-ring-seam=off: the plain walk, at 248 (%d)" % _place_on(e, 23, 1))
	e = _ring([[20, 24, 1]], 2, true)
	_ok(_place_on(e, 23, 1) == 208, "from 0 the leftover 24 twice, at 208 (%d)" % _place_on(e, 23, 1))
	# never closer than 64 behind the item ahead after its own step: the one past the cut at 205 moves to 181, so the
	# crossing item stops at 245 (its doubled step would reach 240, the plain walk 248)
	e = _ring([[20, 16, 1], [23, 205, 2]], 1, true)
	_ok(_place_on(e, 23, 2) == 181 and _place_on(e, 23, 1) == 245,
		"a doubled step stops 64 behind the item ahead (%d behind %d)" % [_place_on(e, 23, 1), _place_on(e, 23, 2)])
	e = _ring([[20, 16, 1], [23, 230, 2]], 1, true)
	_ok(_place_on(e, 23, 1) == 248, "never less far than the plain walk (%d)" % _place_on(e, 23, 1))
	# A join of two speeds (two lines in the engine, one segment in the game): the leftover at the new speed, floored;
	# when that floors to 0, the new speed (G1 1.2: all 16 pairs, 224 phases). Yellow (8) from 4 onto turbo (32): 16 past.
	var p := PackedInt64Array()
	p.append_array([1, 256, 32, -1, END_DEAD, SH_STRAIGHT])
	p.append_array([2, 256, 8, 1, END_DEAD, SH_STRAIGHT])
	p.append_array([11, 256, 8, -1, END_DEAD, SH_STRAIGHT])
	p.append_array([12, 256, 32, 11, END_DEAD, SH_STRAIGHT])
	var its := PackedInt64Array([2, 12, 1, 1, 1, 12, 63, 2, 1, 1])
	e = _new()
	e.build(p, its, 0)
	e.step_to(2)
	_ok(_place_on(e, 1, 1) == 240, "yellow onto turbo from 4: the leftover 4 at 4x, 16 past the join (%d)" % _place_on(e, 1, 1))
	_ok(_place_on(e, 11, 2) == 248, "turbo onto yellow from 31: 1 x 8 / 32 floors to 0, so 8 past (%d)" % _place_on(e, 11, 2))
	e = _new()
	e.set_tier_join(false)
	e.build(p, its, 0)
	e.step_to(2)
	_ok(_place_on(e, 1, 1) == 252 and _place_on(e, 11, 2) == 255, "--belt-v2-tier-join=off: the leftover as is (%d, %d)" % [
		_place_on(e, 1, 1), _place_on(e, 11, 2)])
	e.set_tier_join(true)
	# (bus round 3, G1 two_tier backup_release / packed_flow) a speed-down join with the slower line's hindmost in the
	# way: the leftover is converted from the item's free step and the hindmost + 64 limits it after, so red (16) from 0
	# onto yellow (8) whose last item steps 192 -> 184 lands at 248, exactly 64 behind (before: the place limited first
	# and converted after, 252, and the packed tail 4 behind with it).
	var q := PackedInt64Array()
	q.append_array([30, 256, 8, -1, END_DEAD, SH_STRAIGHT])
	q.append_array([31, 256, 16, 30, END_DEAD, SH_STRAIGHT])
	var its2 := PackedInt64Array([30, 192, 1, 1, 1, 31, 0, 2, 1, 1, 31, 64, 3, 1, 1])
	for limit: bool in [true, false]:
		e = _new()
		e.set_tier_join_free(limit)
		e.build(q, its2, 0)
		e.step_to(1)
		var want := 248 if limit else 252
		_ok(_place_on(e, 30, 1) == 184 and _place_on(e, 30, 2) == want and _place_on(e, 31, 3) == want - 192,
			"%s: red onto yellow behind its tail lands at %d (%d, tail %d, hindmost %d)" % [
				"--belt-v2-tier-limit=on" if limit else "=old", want, _place_on(e, 30, 2), _place_on(e, 31, 3), _place_on(e, 30, 1)])
	e.set_tier_join_free(true)


# ------------------------------------------------------------------ 5, 6: random networks

## A network: two chains with tier changes, one ending observed, one in a sink; a two-line ring; a one-line ring.
func _network() -> PackedInt64Array:
	var p := PackedInt64Array()
	p.append_array([1, 256, 8, -1, END_OBSERVED, SH_STRAIGHT])
	p.append_array([2, 295, 8, 1, END_DEAD, SH_CURVE])
	p.append_array([3, 1280, 8, 2, END_DEAD, SH_HIDDEN])
	p.append_array([4, 256, 16, 3, END_DEAD, SH_STRAIGHT])
	p.append_array([5, 256, 16, 4, END_DEAD, SH_STRAIGHT])
	p.append_array([10, 512, 32, -1, END_SINK, SH_STRAIGHT])
	p.append_array([11, 512, 24, 10, END_DEAD, SH_STRAIGHT])
	p.append_array([20, 512, 8, 21, END_DEAD, SH_STRAIGHT])
	p.append_array([21, 512, 16, 20, END_DEAD, SH_STRAIGHT])
	p.append_array([30, 256, 24, 31, END_DEAD, SH_STRAIGHT])
	p.append_array([31, 106, 24, 32, END_DEAD, SH_CURVE])
	p.append_array([32, 256, 24, 30, END_DEAD, SH_STRAIGHT])
	return p


const NET_PIECES := [1, 2, 3, 4, 5, 10, 11, 20, 21, 30, 31, 32]
const NET_LENS := {1: 256, 2: 295, 3: 1280, 4: 256, 5: 256, 10: 512, 11: 512, 20: 512, 21: 512, 30: 256, 31: 106, 32: 256}


func _net_items(rng: RandomNumberGenerator, uid0: int) -> PackedInt64Array:
	var items := PackedInt64Array()
	var uid := uid0
	for piece: int in NET_PIECES:
		var pos := rng.randi_range(0, 60)
		while pos < int(NET_LENS[piece]):
			items.append_array([piece, pos, uid, rng.randi_range(1, 3), rng.randi_range(1, 4)])
			uid += 1
			pos += GAP if rng.randf() < 0.5 else rng.randi_range(30, 300)
	return items


## Random events for ticks 1..ticks: [tick, kind, args...] as BeltLinesNative calls.
func _random_events(rng: RandomNumberGenerator, ticks: int, known: Array) -> Array:
	var evs := []
	var uid := 100000
	for t in range(1, ticks + 1):
		var r := rng.randf()
		if r < 0.25:
			var piece: int = NET_PIECES[rng.randi_range(0, NET_PIECES.size() - 1)]
			evs.append([t, "put", piece, rng.randi_range(0, int(NET_LENS[piece]) - 1), uid, rng.randi_range(1, 3), 1])
			known.append(uid)
			uid += 1
		elif r < 0.35:
			evs.append([t, "take", int(known[rng.randi_range(0, known.size() - 1)]), -1])
		elif r < 0.42:
			evs.append([t, "take_rule", NET_PIECES[rng.randi_range(0, NET_PIECES.size() - 1)]])
		elif r < 0.55:
			evs.append([t, "front_gone", 1, [int(known[rng.randi_range(0, known.size() - 1)])]])
		elif r < 0.65:
			# the sink: the game's items on its line (some of the known uids, at places)
			var data := []
			for q in rng.randi_range(0, 3):
				data.append_array([int(known[rng.randi_range(0, known.size() - 1)]), 10, rng.randi_range(0, 500)])
			evs.append([t, "front_present", 10, data])
		elif r < 0.67:
			var piece: int = NET_PIECES[rng.randi_range(0, NET_PIECES.size() - 1)]
			var snap := []
			var pos := rng.randi_range(0, 100)
			while pos < int(NET_LENS[piece]):
				snap.append_array([piece, pos, uid, 1, 1])
				known.append(uid)
				uid += 1
				pos += rng.randi_range(GAP, 200)
			evs.append([t, "rebuild", piece, snap])
		elif r < 0.70:
			# (M2 P3) a tail shift: the items from a place back move by one number
			var piece: int = NET_PIECES[rng.randi_range(0, NET_PIECES.size() - 1)]
			evs.append([t, "shift", piece, rng.randi_range(0, int(NET_LENS[piece]) - 1), rng.randi_range(-40, 40)])
		elif r < 0.72:
			# (M2 P3) one piece's items set, the rest of its line untouched
			var piece: int = NET_PIECES[rng.randi_range(0, NET_PIECES.size() - 1)]
			var its := []
			var pos := rng.randi_range(0, 100)
			while pos < int(NET_LENS[piece]):
				its.append_array([uid, 2, 1, pos])
				known.append(uid)
				uid += 1
				pos += rng.randi_range(GAP, 200)
			evs.append([t, "piece_set", piece, its])
	return evs


func _send(e: RefCounted, ev: Array) -> void:
	var t: int = ev[0]
	match String(ev[1]):
		"put":
			e.put(t, int(ev[2]), int(ev[3]), int(ev[4]), int(ev[5]), int(ev[6]))
		"take":
			e.take(t, int(ev[2]), int(ev[3]))
		"take_rule":
			e.take_rule(t, int(ev[2]))
		"front_gone":
			e.front_gone(t, int(ev[2]), PackedInt64Array(ev[3]))
		"front_present":
			e.front_present(t, int(ev[2]), PackedInt64Array(ev[3]))
		"rebuild":
			e.rebuild(t, int(ev[2]), PackedInt64Array(ev[3]))
		"shift":
			e.shift(t, int(ev[2]), int(ev[3]), int(ev[4]))
		"piece_set":
			e.piece_set(t, int(ev[2]), PackedInt64Array(ev[3]))


## (M2 P2) The uid index against a full scan: every item's line, and -1 for the known ids no line holds.
func _index_ok(e: RefCounted, known: Array) -> bool:
	var its: PackedInt64Array = e.items()
	var have := {}
	for q in range(0, its.size(), 5):
		have[int(its[q])] = int(its[q + 3])
		if int(e.find_uid(int(its[q]))) != int(its[q + 3]):
			print("  uid %d on line %d, index says %d" % [its[q], its[q + 3], e.find_uid(int(its[q]))])
			return false
	for u: int in known:
		if not have.has(u) and int(e.find_uid(u)) != -1:
			print("  uid %d on no line, index says %d" % [u, e.find_uid(u)])
			return false
	return true


func _packed_lines_one_block(e: RefCounted) -> bool:
	for li in e.line_count():
		var items: PackedInt64Array = e.line_items(li)
		if items.size() < 6:
			continue
		var full := true
		for q in range(3, items.size(), 3):
			full = full and items[q + 1] - items[q - 2] == GAP
		if full and e.blocks(li).size() != 3:
			return false
	return true


func _ledger_fuzz() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 4242
	var events := 0
	for run in 4:
		var known := []
		var items := _net_items(rng, 1)
		for q in range(2, items.size(), 5):
			known.append(int(items[q]))
		var evs := _random_events(rng, 2500, known)
		events += evs.size()
		var e := _new()
		e.set_window(0)
		e.build(_network(), items, 0)
		var by_tick := {}
		for ev: Array in evs:
			if not by_tick.has(ev[0]):
				by_tick[ev[0]] = []
			by_tick[ev[0]].append(ev)
		for t in range(1, 2501):
			for ev: Array in by_tick.get(t, []):
				_send(e, ev)
			e.step_to(t)
			if not _ok(e.ledger_ok(), "run %d tick %d: ledger" % [run, t]):
				return
			if not _ok(e.check_blocks(), "run %d tick %d: blocks" % [run, t]):
				for li in e.line_count():
					print("  line %d info %s pieces %s items %s blocks %s" % [li, str(e.line_info(li)), str(e.line_pieces(li)), str(e.line_items(li)), str(e.blocks(li))])
				print("  events this tick: ", by_tick.get(t, []))
				return
			if not _ok(_packed_lines_one_block(e), "run %d tick %d: a line whose gaps are all 64 is one block" % [run, t]):
				return
			if t % 25 == 0 and not _ok(_index_ok(e, known), "run %d tick %d: uid index = a full scan" % [run, t]):
				return
		# every count change has a cause: in - out = count, line by line (ledger_ok), and the causes are used
		var causes := PackedInt64Array([0, 0, 0, 0, 0, 0, 0, 0])
		for li in e.line_count():
			var g: PackedInt64Array = e.ledger(li)
			for c in range(1, 8):
				causes[c] += g[c]
		_ok(causes[1] > 0 and causes[2] > 0 and causes[3] > 0 and causes[4] > 0 and causes[5] > 0 and causes[6] > 0,
			"run %d: puts, hand-overs, rebuilds, takes and items let go at the front all happened (%s)" % [run, str(causes)])
	print("belt_lines_v2_test: ledger fuzz, %d random events" % events)


func _rewind_fuzz() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 777
	var late_n := 0
	for run in 4:
		var known := []
		var items := _net_items(rng, 1)
		for q in range(2, items.size(), 5):
			known.append(int(items[q]))
		var evs := _random_events(rng, 1500, known)
		var on := _new()
		var late := _new()
		var awake := _new()
		on.set_window(0)
		late.set_window(24)
		awake.set_window(0)
		awake.set_sleep(false)
		for e: RefCounted in [on, late, awake]:
			e.build(_network(), items, 0)
		var by_tick := {}
		var due := {}  # the late engine's events by the tick they are handed over
		for ev: Array in evs:
			if not by_tick.has(ev[0]):
				by_tick[ev[0]] = []
			by_tick[ev[0]].append(ev)
			var d := 0 if rng.randf() < 0.5 else rng.randi_range(1, 20)
			var at: int = int(ev[0]) + d
			if not due.has(at):
				due[at] = []
			due[at].append(ev)
			late_n += 1 if d > 0 else 0
		var pending := 0
		for t in range(1, 1501):
			for ev: Array in by_tick.get(t, []):
				_send(on, ev)
				_send(awake, ev)
			on.step_to(t)
			awake.step_to(t)
			# the late engine: events due before this tick queued (on time), then the step, then the late ones
			var now_due: Array = due.get(t, [])
			for ev: Array in now_due:
				if int(ev[0]) > t - 1:
					_send(late, ev)
			late.step_to(t)
			for ev: Array in now_due:
				if int(ev[0]) <= t - 1:
					_send(late, ev)
			if not _ok(on.state_hash() == awake.state_hash(), "run %d tick %d: lines skipped asleep give the same state as all stepped" % [run, t]):
				return
			# checkpoint: when nothing is owed to the late engine, it must be the on-time one exactly
			var owed := false
			for k in range(t + 1, t + 21):
				for ev: Array in due.get(k, []):
					owed = owed or int(ev[0]) <= t
			if not owed:
				pending += 1
				if not _ok(late.state_hash() == on.state_hash(), "run %d tick %d: late events through the rewind window, same state as on time" % [run, t]):
					return
				if pending % 10 == 0 and not _ok(_index_ok(late, known), "run %d tick %d: uid index after rewinds = a full scan" % [run, t]):
					return
		# what is still owed, handed over now (up to 20 ticks late): then the same as on time
		for k in range(1501, 1522):
			for ev: Array in due.get(k, []):
				_send(late, ev)
		_ok(late.state_hash() == on.state_hash(), "run %d: after the last late events, the same state as on time" % run)
		_ok(int(late.stats()["late_refused"]) == 0, "run %d: no late event refused" % run)
		_ok(late.ledger_ok(), "run %d: late engine's ledger" % run)
		_ok(late.check_blocks(), "run %d: late engine's blocks" % run)
		print("belt_lines_v2_test: rewind run %d, %d checkpoints equal, %d rewinds" % [run, pending, int(late.stats()["rewinds"])])
	print("belt_lines_v2_test: rewind fuzz, %d events handed over late" % late_n)


## (M2 step 1) Relabels move nothing and swap; a shift moves one block from a place back; a piece set writes one piece;
## all of them replayed by a rewind as on time.
func _local_edits() -> void:
	var keys := [3, 2, 1]
	var lens := [256, 256, 256]
	var mk := func() -> RefCounted:
		var e := _new()
		e.set_window(32)
		e.build(_chain(keys, lens, 8, END_DEAD), _items_at([0, 64, 128, 300, 364, 600], [1, 2, 3, 4, 5, 6], keys, lens), 0)
		return e
	var e: RefCounted = mk.call()
	e.step_to(5)
	var before: PackedInt64Array = e.line_items(0)
	var blocks_before: PackedInt64Array = e.blocks(0)
	_ok(e.relabel(5, 77), "relabel to a new id done")
	_ok(e.relabel(2, 3), "relabel to an id another item of the same kind carries: a swap")
	var after: PackedInt64Array = e.line_items(0)
	var same_places := true
	for q in range(0, after.size(), 3):
		same_places = same_places and after[q + 1] == before[q + 1]
	_ok(same_places and e.blocks(0) == blocks_before, "a relabel moves nothing (places and blocks as before)")
	_ok(after[3] == 3 and after[6] == 2 and after[12] == 77, "ids swapped and renamed (%s)" % str(after))
	_ok(int(e.find_uid(77)) == 0 and int(e.find_uid(5)) == -1, "the uid index follows a relabel")
	_ok(not e.relabel(999, 1000), "a relabel of an id the engine lacks is refused")
	# a late event before the relabels: the replay renames again
	e.put(3, 1, 200, 50, 1, 1)
	var on: RefCounted = mk.call()
	on.put(3, 1, 200, 50, 1, 1)
	on.step_to(5)
	on.relabel(5, 77)
	on.relabel(2, 3)
	e.step_to(20)
	on.step_to(20)
	_ok(e.state_hash() == on.state_hash(), "relabels replayed through the rewind window as on time")
	# a shift: the block from the item at 292 (piece 2's place 36) back moves 20 back, the items ahead untouched
	var s: RefCounted = mk.call()
	s.step_to(1)
	var p0: PackedInt64Array = s.line_items(0)
	s.shift(1, 2, 292 - 256, 20)
	var p1: PackedInt64Array = s.line_items(0)
	_ok(p1[1] == p0[1] and p1[4] == p0[4] and p1[7] == p0[7], "a shift leaves the items ahead of its place")
	_ok(p1[10] == p0[10] + 20 and p1[13] == p0[13] + 20 and p1[16] == p0[16] + 20, "a shift moves every item from its place back (%s -> %s)" % [str(p0), str(p1)])
	_ok(s.ledger_ok() and s.check_blocks(), "a shift keeps the ledger and blocks")
	# a piece set: piece 2 (line places 256..511) becomes one item; pieces 1 and 3 untouched
	var ps: RefCounted = mk.call()
	ps.step_to(1)
	var q0: PackedInt64Array = ps.line_items(0)
	ps.piece_set(1, 2, PackedInt64Array([90, 1, 1, 100]))
	var q1: PackedInt64Array = ps.line_items(0)
	var ids := []
	for q in range(0, q1.size(), 3):
		ids.append(int(q1[q]))
	_ok(ids == [1, 2, 3, 90, 6], "a piece set replaces that piece's items only (%s)" % str(q1))
	_ok(q1[1] == q0[1] and q1[13] == q0[16], "the other pieces' items keep their places")
	_ok(ps.ledger_ok() and ps.check_blocks() and int(ps.find_uid(4)) == -1 and int(ps.find_uid(90)) == 0, "a piece set keeps the ledger, blocks and uid index")
	# (track round) put_once: an inserter's put whose item a read placed first is not made again; a new item is
	var po: RefCounted = mk.call()
	po.step_to(1)
	var n0: int = (po.line_items(0) as PackedInt64Array).size() / 3
	po.put_once(2, 2, 100, 4, 1, 1)
	po.step_to(3)
	_ok((po.line_items(0) as PackedInt64Array).size() / 3 == n0, "put_once of an item on the line already adds nothing")
	po.put_once(4, 1, 200, 91, 1, 1)
	po.step_to(6)
	_ok((po.line_items(0) as PackedInt64Array).size() / 3 == n0 + 1 and int(po.find_uid(91)) == 0, "put_once of a new item puts it")
	_ok(po.ledger_ok() and po.check_blocks(), "put_once keeps the ledger and blocks")


# ------------------------------------------------------------------ M2 step 2: splitter sides

## A splitter side: input lines A (pieces 13, 12, 11 back to front, 11 ends at the splitter) and B (22, 21), outputs
## O0 (32 back, 31 front) and O1 (42, 41), both sinks unless `dead`. Items `a` / `b` at places on A / B.
func _split_net(a: Array, b: Array, dead: bool, in_prio := -1, out_prio := -1, flt := 0, mode := 0, out1 := 42) -> RefCounted:
	var e := _new()
	e.set_window(32)
	var p := PackedInt64Array()
	p.append_array(_chain([11, 12, 13], [256, 256, 256], 8, END_SPLIT))
	p.append_array(_chain([21, 22], [256, 256], 8, END_SPLIT))
	var oe := END_DEAD if dead else END_SINK
	p.append_array(_chain([31, 32], [256, 256], 8, oe))
	p.append_array(_chain([41, 42], [256, 256], 8, oe))
	var items := PackedInt64Array()
	var ua := []
	var ub := []
	for i in a.size():
		ua.append(100 + i)
	for i in b.size():
		ub.append(200 + i)
	items.append_array(_items_at(a, ua, [11, 12, 13], [256, 256, 256]))
	items.append_array(_items_at(b, ub, [21, 22], [256, 256]))
	e.set_junctions(PackedInt64Array([1, 7, 0, 11, 21, 32, out1, in_prio, out_prio, flt, mode]))
	e.build(p, items, 0)
	return e


func _on_line(e: RefCounted, line: int) -> Array:
	var out := []
	var li: PackedInt64Array = e.line_items(line)
	for q in range(0, li.size(), 3):
		out.append(int(li[q]))
	return out


func _splitters() -> void:
	var packed := []
	for i in 12:
		packed.append(i * GAP)
	# 1. a full input through a plain splitter: one block all the way, the items alternate, each output one block
	var e := _split_net(packed, [], false)
	var A: int = e.line_of(11)
	var O0: int = e.line_of(31)
	var O1: int = e.line_of(41)
	_ok(int(e.side_count()) == 1 and int(e.line_junction(A)[0]) == 0 and int(e.line_info(A)[2]) == END_SPLIT, "the side record made A end at side 0")
	var one_block := true
	var out_blocks := true
	var was_new := [false, false]
	for t in range(1, 121):
		e.step_to(t)
		var ba: PackedInt64Array = e.blocks(A)
		one_block = one_block and (ba.size() == 3 or ba.size() == 0)
		for h in 2:
			# the item crossed on this tick is a block of its own (held where it went in) and joins the back block in
			# the next step
			var bo: PackedInt64Array = e.blocks(O0 if h == 0 else O1)
			var fresh := bo.size() == 6 and bo[4] == 1
			out_blocks = out_blocks and (bo.size() <= 3 or (fresh and not was_new[h]))
			was_new[h] = fresh
	_ok(one_block, "a full input through a plain splitter stays one block")
	_ok(out_blocks, "each output stays one block: every crossing joins its back block a step after it went in")
	var st: Dictionary = e.stats()
	_ok(int(st["crossings"]) == 12, "every item crossed (%d)" % int(st["crossings"]))
	var lg0: PackedInt64Array = e.ledger(O0)
	var lg1: PackedInt64Array = e.ledger(O1)
	_ok(lg0[8] == 6 and lg1[8] == 6, "the outputs took turns: 6 and 6 in by crossing (%d, %d)" % [lg0[8], lg1[8]])
	_ok(e.ledger(A)[9] == 12 and e.ledger_ok() and e.check_blocks(), "12 out by crossing on A, ledgers and blocks hold")
	_ok(int(st["splits"]) == 0, "nothing split (%d)" % int(st["splits"]))
	# 2. both outputs dead: they fill, the input stands as one block
	e = _split_net(packed + [12 * GAP, 13 * GAP, 14 * GAP, 15 * GAP, 16 * GAP, 17 * GAP, 18 * GAP, 19 * GAP, 20 * GAP, 21 * GAP], [], true)
	A = e.line_of(11)
	e.step_to(400)
	var ba2: PackedInt64Array = e.blocks(A)
	var n_out: int = e.line_items(e.line_of(31)).size() / 3 + e.line_items(e.line_of(41)).size() / 3
	_ok(n_out == 16, "two dead outputs of 512 hold 8 each (%d)" % n_out)
	_ok(ba2.size() == 3 and ba2[0] == 0 and ba2[1] == 6, "the input stands at the splitter as one block (%s)" % str(ba2))
	_ok(int(e.line_info(A)[6]) == 0, "a standing input sleeps")
	_ok(e.ledger_ok() and e.check_blocks(), "ledgers and blocks with both outputs blocked")
	# 3. a hold: the input stands as one block while held and moves again on the first tick after it, as one
	e = _split_net(packed, [], false)
	A = e.line_of(11)
	var sd: int = e.side_index(7, 0)
	e.step_to(2)
	_ok(e.add_hold(sd, 0, 3, 40), "hold on input 0 for ticks 3..40")
	var c0 := int(e.stats()["crossings"])
	e.step_to(40)
	var bh: PackedInt64Array = e.blocks(A)
	_ok(int(e.stats()["crossings"]) == c0 and bh.size() == 3 and bh[0] == 0, "held: no crossing, the input packed up at its end as one block (%s)" % str(bh))
	e.step_to(41)
	_ok(int(e.stats()["crossings"]) == c0 + 1, "the held input crossed on the tick after its hold (%d)" % (int(e.stats()["crossings"]) - c0))
	e.step_to(60)
	_ok(e.blocks(A).size() == 3, "and moves on as one block")
	# an open hold ended late through the rewind window = ended on time
	var x := _split_net(packed, [], false)
	var y := _split_net(packed, [], false)
	x.step_to(2)
	y.step_to(2)
	x.add_hold(sd, 0, 3, -1)
	y.add_hold(sd, 0, 3, -1)
	x.step_to(19)
	x.end_hold(sd, 0, 19)
	y.step_to(30)
	y.end_hold(sd, 0, 19)
	x.step_to(50)
	y.step_to(50)
	_ok(x.state_hash() == y.state_hash(), "an open hold ended 11 ticks late = ended on time")
	# 4. a fate sends an item to the other output, taught bits, unsure output
	e = _split_net([0, GAP], [], false)
	sd = e.side_index(7, 0)
	O0 = e.line_of(31)
	O1 = e.line_of(41)
	var turn: int = e.side_info(sd)[10]
	_ok(e.add_fate(sd, false, 100, 1 - turn, 0, -1, 0), "fate: item 100 to output %d" % (1 - turn))
	e.step_to(20)
	_ok(_on_line(e, O1 if turn == 0 else O0).has(100), "the fate sent item 100 to the other output")
	var si: PackedInt64Array = e.side_info(sd)
	_ok(si[12] == 1 and si[14] == 1, "a fate applied teaches the side (%s)" % str(si))
	_ok(int(e.line_junction(O1 if turn == 0 else O0)[2]) > 0, "the output it went to is unsure for a while")
	_ok(_on_line(e, O0 if turn == 0 else O1).has(101), "the next item went the other way from it (%s / %s)" % [str(_on_line(e, O0)), str(_on_line(e, O1))])
	# a fate given after the item crossed (inside the window) moves it: replayed
	e = _split_net([0, GAP], [], false)
	sd = e.side_index(7, 0)
	e.step_to(20)
	var where0 := _on_line(e, O0).has(100)
	_ok(e.add_fate(sd, false, 100, 1 if where0 else 0, 0, -1, 0), "a fate after the crossing accepted")
	_ok(_on_line(e, O1 if where0 else O0).has(100), "and replayed: item 100 now on the other output")
	_ok(e.ledger_ok() and e.check_blocks(), "ledgers and blocks after the replay")
	# 5. filter and output priority
	e = _split_net([0, GAP, 2 * GAP], [], false, -1, 1, 0)
	e.step_to(40)
	_ok(_on_line(e, e.line_of(41)).size() == 3, "output priority right with room: everything right")
	e = _split_net([0], [], false, -1, -1, 1)
	e.step_to(20)
	_ok(_on_line(e, e.line_of(31)).has(100), "filter (kind 1) without a priority: to the left")
	# a quality rule (normal only) takes no item of a level past the shift's width
	var levels := PackedStringArray(["normal"])
	for i in range(1, 33):
		levels.append("q%d" % i)
	ClassDB.class_call_static(&"BeltLinesNative", &"set_quality_names", levels)
	e = _split_net([0, GAP], [], false, -1, -1, 1 << 20)
	e.observe_wire_async([{"k": 1, "qu": [100, "q32"]}], 0)
	e.wait()
	e.step_to(30)
	_ok(_on_line(e, e.line_of(41)).has(100) and _on_line(e, e.line_of(31)).has(101), "a normal-only filter: level 32 right, normal left")
	ClassDB.class_call_static(&"BeltLinesNative", &"set_quality_names", PackedStringArray())
	# 6. MODE_OBSERVED: no crossing without a fate
	e = _split_net([0, GAP], [], false, -1, -1, 0, MODE_OBSERVED)
	e.step_to(30)
	_ok(int(e.stats()["crossings"]) == 0, "an observed side never crosses on its own")
	e.add_fate(e.side_index(7, 0), false, 100, 0, 0, 31, 0)
	e.step_to(40)
	_ok(int(e.stats()["crossings"]) == 1 and _on_line(e, e.line_of(31)).has(100), "a fate lets it cross")
	# 7. bits kept across build(): set_junctions records stay, a side with the same pieces keeps its turns
	e = _split_net([0], [], false)
	sd = e.side_index(7, 0)
	e.set_side_bits(sd, 1, 1, true)
	var bits_a: PackedInt64Array = e.side_info(sd)
	var p := PackedInt64Array()
	p.append_array(_chain([11, 12, 13], [256, 256, 256], 8, END_SPLIT))
	p.append_array(_chain([21, 22], [256, 256], 8, END_SPLIT))
	p.append_array(_chain([31, 32], [256, 256], 8, END_SINK))
	p.append_array(_chain([41, 42], [256, 256], 8, END_SINK))
	e.build(p, PackedInt64Array(), 5)
	var bits_b: PackedInt64Array = e.side_info(e.side_index(7, 0))
	_ok(bits_b[10] == 1 and bits_b[11] == 1 and bits_b[12] == 1 and bits_a[10] == 1, "a rebuild keeps the side's bits (%s)" % str(bits_b))
	# 8. two inputs, no priority: they take turns (last_in)
	e = _split_net([0, GAP, 2 * GAP, 3 * GAP], [0, GAP, 2 * GAP, 3 * GAP], false)
	e.step_to(60)
	_ok(int(e.stats()["crossings"]) == 8 and e.ledger(e.line_of(11))[9] == 4 and e.ledger(e.line_of(21))[9] == 4, "two full inputs share the side 4 and 4")
	# input priority with one output (the other's piece not there): the priority input goes first every time
	e = _split_net([0, GAP, 2 * GAP, 3 * GAP], [0, GAP, 2 * GAP, 3 * GAP], false, 1, -1, 0, 0, -1)
	e.step_to(20)
	var ca: int = e.ledger(e.line_of(11))[9]
	var cb: int = e.ledger(e.line_of(21))[9]
	_ok(cb > ca, "input priority right with one output: B ahead, A only where the output has room before B's next item (%d vs %d)" % [cb, ca])
	_splitter_wakes(p)


## Crossing eligibility can change even if neither output moves. Check the exact release tick with sleep on and off.
func _splitter_wakes(pieces: PackedInt64Array) -> void:
	for sleeping in [false, true]:
		for expiry in [3, 0]:
			# Output 1 is missing. Only the fate prevents an immediate crossing to output 0.
			var routed := _split_net([0], [], false, -1, -1, 0, 0, -1)
			routed.set_sleep(sleeping)
			var last: int = expiry if expiry > 0 else 1 + 32  # at + _split_net's window
			var reason := "fate expiry %d, sleep %s" % [expiry, sleeping]
			_ok(routed.add_fate(routed.side_index(7, 0), false, 100, 1, 0, 1, expiry), reason + ": fate accepted")
			routed.step_to(last)
			_ok(_on_line(routed, routed.line_of(11)) == [100], reason + ": forced route through last tick")
			routed.step_to(last + 1)
			_ok(_on_line(routed, routed.line_of(31)) == [100], reason + ": alternate taken immediately")
		for change in ["rebuild", "patch"]:
			var e := _split_net([0], [], false)
			e.set_sleep(sleeping)
			var label := "%s, sleep %s" % [change, sleeping]
			_ok(e.add_hold(e.side_index(7, 0), 0, 1, 4), label + ": hold accepted")
			e.step_to(2)
			if change == "rebuild":
				e.build(pieces, _items_at([0], [100], [11], [256]), 2)
			else:
				# Extend A. A new, lower-keyed line takes A's old ID when the changed lines are stitched.
				var old_id: int = e.line_of(11)
				var added := PackedInt64Array([1, 256, 8, -1, END_DEAD, SH_STRAIGHT, 14, 256, 8, 13, END_DEAD, SH_STRAIGHT])
				var empty := PackedInt64Array()
				_ok(e.patch(added, empty, empty, empty, 2) == 0 and e.line_of(11) != old_id, label + ": input remapped in place")
			e.step_to(4)
			_ok(_on_line(e, e.line_of(11)) == [100], label + ": hold retained through tick 4")
			e.step_to(5)
			_ok(e.ledger(e.line_of(11))[9] == 1 and e.ledger_ok() and e.check_blocks(), label + ": exactly one crossing on tick 5")


## Rewind with fates and holds: the same puts, fates and holds handed over up to 20 ticks late give the state of all on
## time (at checkpoints where nothing is owed).
func _splitter_rewind_fuzz() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 4242
	var late_n := 0
	var equal := 0
	for run in 4:
		var on := _split_net([0, GAP, 2 * GAP], [0, GAP], false)
		var late := _split_net([0, GAP, 2 * GAP], [0, GAP], false)
		var sd: int = on.side_index(7, 0)
		var evs := []
		var uid := 1000
		var put_uids := []
		for t in range(1, 801):
			for h in 2:
				if rng.randf() < 0.12:
					evs.append(["put", t, 13 if h == 0 else 22, 255, uid])
					put_uids.append([uid, t])
					uid += 1
			if put_uids.size() > 0 and rng.randf() < 0.08:
				var pu: Array = put_uids[rng.randi_range(maxi(0, put_uids.size() - 8), put_uids.size() - 1)]
				var at := t if rng.randf() < 0.5 else -1
				evs.append(["fate", t, int(pu[0]), rng.randi_range(-1, 1), 0 if rng.randf() < 0.7 else t + rng.randi_range(0, 6), at])
			if rng.randf() < 0.02:
				evs.append(["hold", t, rng.randi_range(0, 1), t, t + rng.randi_range(2, 15)])
		var by_tick := {}
		var due := {}
		for ev: Array in evs:
			var t0: int = ev[1]
			if not by_tick.has(t0):
				by_tick[t0] = []
			by_tick[t0].append(ev)
			var d := 0 if rng.randf() < 0.4 else rng.randi_range(1, 20)
			late_n += 1 if d > 0 else 0
			if not due.has(t0 + d):
				due[t0 + d] = []
			due[t0 + d].append(ev)
		var send := func(e: RefCounted, ev: Array) -> void:
			match str(ev[0]):
				"put":
					e.put(int(ev[1]), int(ev[2]), int(ev[3]), int(ev[4]), 1, 1)
				"fate":
					e.add_fate(sd, false, int(ev[2]), int(ev[3]), int(ev[4]), int(ev[5]), 0)
				"hold":
					e.add_hold(sd, int(ev[2]), int(ev[3]), int(ev[4]))
		for t in range(1, 801):
			for ev: Array in by_tick.get(t, []):
				send.call(on, ev)
			on.step_to(t)
			var now_due: Array = due.get(t, [])
			for ev: Array in now_due:
				if int(ev[1]) > t - 1:
					send.call(late, ev)
			late.step_to(t)
			for ev: Array in now_due:
				if int(ev[1]) <= t - 1:
					send.call(late, ev)
			var owed := false
			for k in range(t + 1, t + 21):
				for ev: Array in due.get(k, []):
					owed = owed or int(ev[1]) <= t
			if not owed:
				equal += 1
				if not _ok(late.state_hash() == on.state_hash(), "splitter run %d tick %d: fates, holds and puts late = on time" % [run, t]):
					print("  on %s / %s / %s" % [str(_on_line(on, on.line_of(11))), str(_on_line(on, on.line_of(31))), str(_on_line(on, on.line_of(41)))])
					print("  late %s / %s / %s" % [str(_on_line(late, late.line_of(11))), str(_on_line(late, late.line_of(31))), str(_on_line(late, late.line_of(41)))])
					return
		_ok(late.ledger_ok() and late.check_blocks(), "splitter run %d: late engine's ledger and blocks" % run)
		_ok(int(late.stats()["fates_refused"]) == 0 and int(late.stats()["holds_refused"]) == 0, "splitter run %d: nothing refused" % run)
		_ok(int(on.stats()["crossings"]) > 50, "splitter run %d: it crossed (%d)" % [run, int(on.stats()["crossings"])])
	print("belt_lines_v2_test: splitter rewind fuzz, %d checkpoints equal, %d events late" % [equal, late_n])


# ------------------------------------------------------------------ M2 step 3: side-loads

## A main lane (pieces 3, 2, 1 back to front, a sink at 1) and side lines S (52, 51; 51 ends at the main lane's piece
## 2 at `n`) and, with `two`, T (62, 61) onto the same piece at `n2`. Items `m` on the main lane, `a` on S, `b` on T.
func _side_net(m: Array, a: Array, b: Array, n: int, two := false, n2 := 0, mode := 0, limit := 63, main_speed := 8) -> RefCounted:
	var e := _new()
	e.set_window(32)
	var p := PackedInt64Array()
	p.append_array(_chain([1, 2, 3], [256, 256, 256], main_speed, END_SINK))
	p.append_array(_chain([51, 52], [256, 256], 8, END_SIDE))
	if two:
		p.append_array(_chain([61, 62], [256, 256], 8, END_SIDE))
	var items := PackedInt64Array()
	var um := []
	var ua := []
	var ub := []
	for i in m.size():
		um.append(100 + i)
	for i in a.size():
		ua.append(500 + i)
	for i in b.size():
		ub.append(600 + i)
	items.append_array(_items_at(m, um, [1, 2, 3], [256, 256, 256]))
	items.append_array(_items_at(a, ua, [51, 52], [256, 256]))
	if two:
		items.append_array(_items_at(b, ub, [61, 62], [256, 256]))
	var j := PackedInt64Array([2, 51, 2, n, limit, mode])
	if two:
		j.append_array([2, 61, 2, n2, limit, mode])
	e.set_junctions(j)
	e.build(p, items, 0)
	return e


## The main lane's gaps (front first) as places: [place, ...].
func _places(e: RefCounted, line: int) -> Array:
	var out := []
	var li: PackedInt64Array = e.line_items(line)
	for q in range(0, li.size(), 3):
		out.append(int(li[q + 1]))
	return out


func _side_loads() -> void:
	# 1. an empty main lane: the side's items join one after the other at N, 64 apart, and flow on as one block
	var e := _side_net([], [0, GAP, 2 * GAP, 3 * GAP], [], 100)
	var M: int = e.line_of(1)
	var S: int = e.line_of(51)
	_ok(int(e.join_count()) == 1 and int(e.line_info(S)[2]) == END_SIDE and int(e.line_junction(S)[0]) == 0, "the join record made S end at the main lane")
	var ok_every := true
	for t in range(1, 80):
		e.step_to(t)
		ok_every = ok_every and e.ledger_ok() and e.check_blocks()
	_ok(ok_every, "ledger and blocks after every tick of joins")
	_ok(int(e.stats()["side_joins"]) == 4 and e.ledger(M)[10] == 4 and e.ledger(S)[11] == 4, "four joins, in and out by join on the ledgers")
	# 2. a join into a sparse main lane cuts in where model.py's join_pos puts it (64 behind the item ahead of N, 36 ahead
	# of the item behind); the walk opens the gap behind it, nothing steps back
	e = _side_net([208, 308], [0], [], 0)
	M = e.line_of(1)
	e.step_to(1)
	var pl := _places(e, M)
	var ids := _on_line(e, M)
	_ok(ids == [100, 500, 101] and pl == [200, 264, 300], "the side item cut in at 264 between 200 and 300 (%s at %s)" % [str(ids), str(pl)])
	var opened := 0
	var back_step := false
	var prev := {}
	for t in range(2, 30):
		e.step_to(t)
		var li: PackedInt64Array = e.line_items(M)
		var now := {}
		var last := -1000
		var gaps_ok := true
		for q in range(0, li.size(), 3):
			now[int(li[q])] = int(li[q + 1])
			gaps_ok = gaps_ok and int(li[q + 1]) - last >= GAP
			last = int(li[q + 1])
		if gaps_ok and opened == 0:
			opened = t
		for u in now:
			back_step = back_step or (prev.has(u) and int(now[u]) > int(prev[u]))
		prev = now
	_ok(opened > 0 and opened <= 6, "the walk opened the gap within a few ticks (tick %d)" % opened)
	_ok(not back_step, "no item stepped back while it opened")
	_ok(e.ledger_ok() and e.check_blocks(), "ledger and blocks after the cut-in")
	# 2b. (track round 4, --belt-v2-join-speed) onto a faster main lane the step left over is the main lane's: a side
	# item at its end (speed 8) joins a speed-12 lane 4 further on (N 356: 344, not 348) than by its own step (measured, G8 pairs); at one speed
	# nothing changes
	for js: bool in [true, false]:
		e = _side_net([], [0], [], 100, false, 0, 0, 63, 12)
		e.set_join_speed(js)
		e.step_to(1)
		_ok(_places(e, e.line_of(1)) == ([344] if js else [348]), "join speed %s: lands at %s" % ["on" if js else "off", str(_places(e, e.line_of(1)))])
		e = _side_net([], [0], [], 100)
		e.set_join_speed(js)
		e.step_to(1)
		_ok(_places(e, e.line_of(1)) == [348], "join speed %s at one speed: lands at 348 (%s)" % ["on" if js else "off", str(_places(e, e.line_of(1)))])
	e.set_join_speed(true)
	# 3. a packed main lane: the side waits (no room within N + limit)
	var packed := []
	for i in 12:
		packed.append(i * GAP)
	e = _side_net(packed, [0], [], 100)
	e.step_to(3)
	_ok(int(e.stats()["side_joins"]) == 0, "a full main lane at N: the side item waits")
	# 4. MODE_OBSERVED: no join until a fate says so, then on its tick
	e = _side_net([], [0, GAP], [], 100, false, 0, MODE_OBSERVED)
	e.step_to(20)
	_ok(int(e.stats()["side_joins"]) == 0, "an observed join never joins on its own")
	var ji: int = e.join_index(51)
	_ok(e.add_fate(ji, true, 500, -1, 0, 21, 0), "a fate for the side's front item")
	e.step_to(22)
	_ok(int(e.stats()["side_joins"]) == 1 and _on_line(e, e.line_of(1)).has(500), "it joined")
	# the same fate given 10 ticks late: the same state
	var x := _side_net([], [0, GAP], [], 100, false, 0, MODE_OBSERVED)
	x.step_to(31)
	x.add_fate(x.join_index(51), true, 500, -1, 0, 21, 0)
	e.step_to(31)
	_ok(x.state_hash() == e.state_hash(), "a join fate 10 ticks late = on time")
	# 5. a join hold: the side waits while held and joins on the first tick after it
	e = _side_net([], [0], [], 100)
	_ok(e.add_join_hold(e.join_index(51), 1, 9), "join hold 1..9")
	e.step_to(9)
	_ok(int(e.stats()["side_joins"]) == 0, "held: no join")
	e.step_to(10)
	_ok(int(e.stats()["side_joins"]) == 1, "joined on the tick after the hold")
	# 6. two side lines onto one main lane close by on one tick: contested, counted, the main lane unsure for a while
	e = _side_net([], [0], [0], 100, true, 120)
	e.step_to(2)
	_ok(int(e.stats()["side_joins"]) == 2, "both joined (%d)" % int(e.stats()["side_joins"]))
	_ok(int(e.stats()["join_contested"]) >= 1 and int(e.line_junction(e.line_of(1))[2]) > 0, "the contest is counted and the main lane marked unsure")
	_ok(e.ledger_ok() and e.check_blocks(), "ledger and blocks after a contested join")
	# 7. random feeds onto both sides of a main lane: ledger and blocks every tick, joins and rewinds as on time
	var rng := RandomNumberGenerator.new()
	rng.seed = 99
	var on := _side_net([], [], [], 100, true, 150)
	var late := _side_net([], [], [], 100, true, 150)
	var uid := 1000
	var pend := []
	var fine := true
	var equal := 0
	for t in range(1, 1201):
		var evs := []
		for key in [3, 52, 62]:
			if rng.randf() < (0.04 if key == 3 else 0.06):
				evs.append([t, key, uid])
				uid += 1
		for ev: Array in evs:
			on.put(int(ev[0]), int(ev[1]), 255, int(ev[2]), 1, 1)
			pend.append([t + (0 if rng.randf() < 0.5 else rng.randi_range(1, 12)), ev])
		on.step_to(t)
		var keep := []
		for pe: Array in pend:
			if int(pe[0]) <= t and int(pe[1][0]) == t:
				late.put(int(pe[1][0]), int(pe[1][1]), 255, int(pe[1][2]), 1, 1)
			elif int(pe[0]) > t or int(pe[1][0]) != t:
				keep.append(pe)
		late.step_to(t)
		pend = []
		for pe: Array in keep:
			if int(pe[0]) <= t:
				late.put(int(pe[1][0]), int(pe[1][1]), 255, int(pe[1][2]), 1, 1)
			else:
				pend.append(pe)
		fine = fine and on.ledger_ok() and on.check_blocks()
		if pend.is_empty():
			equal += 1
			if not _ok(on.state_hash() == late.state_hash(), "side-load fuzz tick %d: late puts = on time" % t):
				break
	_ok(fine, "side-load fuzz: ledger and blocks after every tick")
	_ok(int(on.stats()["side_joins"]) > 60, "side-load fuzz joined (%d, %d contested)" % [int(on.stats()["side_joins"]), int(on.stats()["join_contested"])])
	print("belt_lines_v2_test: side-load fuzz, %d joins, %d checkpoints equal" % [int(on.stats()["side_joins"]), equal])


# ------------------------------------------------------------------ round 12

## (--belt-v2-sched-async / --belt-v2-ie-async) puts given through schedule_async (types 4 put, 5 put-once; batched:
## one rewind to the oldest, one step back) leave the line exactly as the same puts through put() / put_once() one by
## one; tick_queued is the engine's tick with no update queued.
func _async_schedule() -> void:
	var keys := [1, 2, 3, 4]
	var lens := [256, 256, 256, 256]
	var places := [100, 400, 700]
	var uids := [1, 2, 3]
	var a := _new()
	var b := _new()
	if not _ok(b.has_method("schedule_async") and b.has_method("tick_queued"), "BeltLinesNative has schedule_async and tick_queued"):
		return
	for e: RefCounted in [a, b]:
		e.build(_chain(keys, lens, 8, END_DEAD), _items_at(places, uids, keys, lens), 0)
		e.step_to(30)
	_ok(int(b.tick_queued()) == int(b.tick()), "tick_queued is the engine's tick when idle (%d, %d)" % [int(b.tick_queued()), int(b.tick())])
	var puts := [[4, 12, 2, 128, 501, 7, 1], [5, 18, 3, 64, 502, 7, 1], [4, 25, 4, 200, 503, 7, 1], [5, 26, 1, 30, 504, 7, 1]]
	var flat := PackedInt64Array()
	for p: Array in puts:
		if int(p[0]) == 4:
			a.put(p[1], p[2], p[3], p[4], p[5], p[6])
		else:
			a.put_once(p[1], p[2], p[3], p[4], p[5], p[6])
		flat.append_array([int(p[0]), int(p[1]), int(p[2]), int(p[3]), int(p[4]), int(p[5]), int(p[6]), 0])
	b.schedule_async(flat, PackedInt64Array(), false)
	for e: RefCounted in [a, b]:
		e.step_to(60)
	_ok(int(a.line_count()) == int(b.line_count()), "same lines after the puts (%d, %d)" % [int(a.line_count()), int(b.line_count())])
	var same := true
	for li in int(a.line_count()):
		same = same and a.line_items(li) == b.line_items(li)
	_ok(same, "batched schedule_async puts leave every line as put()/put_once() one by one")
	var n := 0
	for li in int(b.line_count()):
		n += b.line_items(li).size() / 3
	_ok(n == 7, "all four puts are on the line (%d items, want 7)" % n)


## (--belt-v2-sched-order) Drill schedule ordering and PUT_RULE retry cancellation / rename:
## 1. schedule_async [type 0 EV_PUT, type 3 EV_NAMED] at pt > eng.tick(): on -> 0 provisional phantoms; off -> duplicate.
## 2. schedule_async & schedule [type 0, type 2 EV_TAKE] and [type 0, type 1 EV_RENAME] at t >= pt > eng.tick().
## 3. Blocked PUT_RULE retry at t=40 -> 41: EV_TAKE / EV_NAMED at 40 and pre-queued at 41 prevent resurrection;
##    EV_RENAME at 40 and pre-queued at 41 renames the waiting retry so guid lands cleanly once room opens;
##    late EV_TAKE at 40 after retries ran through 43 cancels all stale retries across the rewind window.
func _sched_order() -> void:
	var probe := _new()
	if not _ok(probe.has_method("set_sched_order"), "BeltLinesNative has set_sched_order"):
		return
	var keys := [1, 2]
	var lens := [256, 256]
	var prov := (1 << 51) | (1 << 50) | 777
	var guid := 9001

	# 1. schedule_async [type 0 (EV_PUT), type 3 (EV_NAMED)] at pt > eng.tick()
	for on: bool in [true, false]:
		probe.call("set_sched_order", on)
		var e := _new()
		e.build(_chain(keys, lens, 8, END_DEAD), PackedInt64Array(), 30)
		var ev := PackedInt64Array([
			0, 35, 2, 200, prov, 7, 1, 0,
			3, 35, 2, 192, prov, 7, 1, guid,
		])
		e.schedule_async(ev, PackedInt64Array(), false)
		e.step_to(40)
		var items: PackedInt64Array = e.line_items(0)
		var has_prov := false
		var has_guid := false
		for i in range(0, items.size(), 3):
			if int(items[i]) == prov:
				has_prov = true
			elif int(items[i]) == guid:
				has_guid = true
		if on:
			_ok(has_guid and not has_prov and items.size() == 3,
				"sched_order=on: schedule_async [PUT, NAMED] ahead leaves only guid (%s)" % [items])
		else:
			_ok(has_guid and has_prov and items.size() == 6,
				"sched_order=off: schedule_async [PUT, NAMED] ahead reproduces duplicate phantom (%s)" % [items])

	# 2. schedule_async & schedule: [type 0, type 2 EV_TAKE] and [type 0, type 1 EV_RENAME] at t >= pt > eng.tick()
	probe.call("set_sched_order", true)
	for use_async: bool in [true, false]:
		for t_check: int in [35, 37]:
			# EV_TAKE
			var et := _new()
			et.build(_chain(keys, lens, 8, END_DEAD), PackedInt64Array(), 30)
			var ev_t := PackedInt64Array([
				0, 35, 2, 200, prov, 7, 1, 0,
				2, t_check, 2, 0, prov, 0, 0, 0,
			])
			if use_async:
				et.schedule_async(ev_t, PackedInt64Array(), false)
			else:
				et.schedule(ev_t)
			et.step_to(40)
			_ok(et.line_items(0).is_empty(),
				"sched_order=on %s [PUT@35, TAKE@%d] removes prov (%s)" % ["async" if use_async else "sync", t_check, et.line_items(0)])

			# EV_RENAME
			var er := _new()
			er.build(_chain(keys, lens, 8, END_DEAD), PackedInt64Array(), 30)
			var ev_r := PackedInt64Array([
				0, 35, 2, 200, prov, 7, 1, 0,
				1, t_check, 2, 0, prov, 0, 0, guid,
			])
			if use_async:
				er.schedule_async(ev_r, PackedInt64Array(), false)
			else:
				er.schedule(ev_r)
			er.step_to(40)
			var rit: PackedInt64Array = er.line_items(0)
			_ok(rit.size() == 3 and int(rit[0]) == guid,
				"sched_order=on %s [PUT@35, RENAME@%d] renames prov->guid (%s)" % ["async" if use_async else "sync", t_check, rit])

	# 3. Blocked PUT_RULE retry at t=40 -> 41: piece 1 (length 256, END_DEAD) packed with 4 items at 0, 64, 128, 192.
	#    Any PUT_RULE at pos=200 on tick 40 is blocked (192 + 64 = 256 >= 256) and retries on 41.
	#    At tick 42 we take item 4 (at 192) to open room; any surviving retry would land on tick 42 or 43.
	var k1 := [1]
	var l1 := [256]
	var packed_pl := [0, 64, 128, 192]
	var packed_u := [11, 12, 13, 14]
	for check_t: int in [40, 41]:
		# 3a. EV_TAKE cancels retry (both at 40 and pre-queued at 41)
		var e1 := _new()
		e1.build(_chain(k1, l1, 8, END_DEAD), _items_at(packed_pl, packed_u, k1, l1), 39)
		e1.schedule_async(PackedInt64Array([
			0, 40, 1, 200, prov, 7, 1, 0,
			2, check_t, 1, 0, prov, 0, 0, 0,
		]), PackedInt64Array(), false)
		e1.take(42, 14, 1)
		e1.step_to(45)
		var has_p1 := false
		for i in range(0, e1.line_items(0).size(), 3):
			if int(e1.line_items(0)[i]) == prov:
				has_p1 = true
		_ok(not has_p1 and e1.ledger_ok(),
			"sched_order=on: blocked PUT_RULE@40 + EV_TAKE@%d never resurrects prov (%s)" % [check_t, e1.line_items(0)])

		# 3b. EV_NAMED cancels retry (both at 40 and pre-queued at 41)
		var e2 := _new()
		e2.build(_chain(k1, l1, 8, END_DEAD), _items_at(packed_pl, packed_u, k1, l1), 39)
		e2.schedule_async(PackedInt64Array([
			0, 40, 1, 200, prov, 7, 1, 0,
			3, check_t, 1, 200, prov, 7, 1, guid,
		]), PackedInt64Array(), false)
		e2.take(42, 14, 1)
		e2.step_to(45)
		var has_p2 := false
		var has_g2 := false
		for i in range(0, e2.line_items(0).size(), 3):
			var u := int(e2.line_items(0)[i])
			if u == prov:
				has_p2 = true
			elif u == guid:
				has_g2 = true
		_ok(has_g2 and not has_p2 and e2.ledger_ok(),
			"sched_order=on: blocked PUT_RULE@40 + EV_NAMED@%d places guid without resurrecting prov (%s)" % [check_t, e2.line_items(0)])

		# 3c. EV_RENAME renames waiting retry so guid lands once room opens at 42
		var e3 := _new()
		e3.build(_chain(k1, l1, 8, END_DEAD), _items_at(packed_pl, packed_u, k1, l1), 39)
		e3.schedule_async(PackedInt64Array([
			0, 40, 1, 200, prov, 7, 1, 0,
			1, check_t, 1, 0, prov, 0, 0, guid,
		]), PackedInt64Array(), false)
		e3.take(42, 14, 1)
		e3.step_to(45)
		var has_p3 := false
		var has_g3 := false
		for i in range(0, e3.line_items(0).size(), 3):
			var u := int(e3.line_items(0)[i])
			if u == prov:
				has_p3 = true
			elif u == guid:
				has_g3 = true
		_ok(has_g3 and not has_p3 and e3.ledger_ok(),
			"sched_order=on: blocked PUT_RULE@40 + EV_RENAME@%d lands guid when room opens (%s)" % [check_t, e3.line_items(0)])

	# 3d. Late EV_TAKE@40 arriving after retries were already queued across 41..44
	var e4 := _new()
	e4.build(_chain(k1, l1, 8, END_DEAD), _items_at(packed_pl, packed_u, k1, l1), 39)
	e4.schedule(PackedInt64Array([0, 40, 1, 200, prov, 7, 1, 0]))
	e4.step_to(43)
	e4.schedule(PackedInt64Array([2, 40, 1, 0, prov, 0, 0, 0]))
	e4.take(44, 14, 1)
	e4.step_to(47)
	var has_p4 := false
	for i in range(0, e4.line_items(0).size(), 3):
		if int(e4.line_items(0)[i]) == prov:
			has_p4 = true
	_ok(not has_p4 and e4.ledger_ok(),
		"sched_order=on: late EV_TAKE@40 cancels stale retries across rewind window (%s)" % [e4.line_items(0)])

	# 4. Cross-update pre_sched_ concatenation while deferred worker holds pending_ > 0:
	#    update 1 appends PUT(prov), update 2 appends NAMED(prov->guid) + PUT(prov2), update 3 appends TAKE(prov2).
	var prov2 := (1 << 51) | (1 << 50) | 778
	var e5 := _new()
	e5.build(_chain(keys, lens, 8, END_DEAD), PackedInt64Array(), 30)
	e5.call("set_defer", true)
	e5.call("observe_wire_async", [], 34)
	e5.schedule_async(PackedInt64Array([0, 35, 2, 200, prov, 7, 1, 0]), PackedInt64Array(), false)
	e5.schedule_async(PackedInt64Array([
		3, 35, 2, 192, prov, 7, 1, guid,
		0, 36, 2, 200, prov2, 7, 1, 0,
	]), PackedInt64Array(), false)
	e5.schedule_async(PackedInt64Array([2, 36, 2, 0, prov2, 0, 0, 0]), PackedInt64Array(), false)
	e5.call("observe_wire_async", [], 40)
	e5.call("kick")
	e5.call("wait")
	var it5: PackedInt64Array = e5.line_items(0)
	_ok(it5.size() == 3 and int(it5[0]) == guid and e5.ledger_ok(),
		"sched_order=on: cross-update pre_sched_ concatenation leaves only guid (%s)" % [it5])

	# 5. EV_TAKE past-tick rewind fallback (older than window_=32):
	#    5a. Item already on the line -> fallback apply_now removes prov.
	var e6 := _new()
	e6.build(_chain(keys, lens, 8, END_DEAD), PackedInt64Array(), 39)
	e6.schedule(PackedInt64Array([0, 40, 2, 200, prov, 7, 1, 0]))
	e6.step_to(75)
	e6.schedule(PackedInt64Array([2, 40, 2, 0, prov, 0, 0, 0]))
	_ok(e6.line_items(0).is_empty() and e6.ledger_ok(),
		"sched_order=on: EV_TAKE@40 older than rewind window falls back and removes prov (%s)" % [e6.line_items(0)])

	#    5b. Blocked PUT_RULE still retrying past rewind window (35 ticks > window 32, < PUT_WAIT_MAX 60) ->
	#        fallback apply_now cancels retry so opening room at 76 never resurrects prov.
	var e7 := _new()
	e7.build(_chain(k1, l1, 8, END_DEAD), _items_at(packed_pl, packed_u, k1, l1), 39)
	e7.schedule(PackedInt64Array([0, 40, 1, 200, prov, 7, 1, 0]))
	e7.step_to(75)
	e7.schedule(PackedInt64Array([2, 40, 1, 0, prov, 0, 0, 0]))
	e7.take(76, 14, 1)
	e7.step_to(80)
	var has_p7 := false
	for i in range(0, e7.line_items(0).size(), 3):
		if int(e7.line_items(0)[i]) == prov:
			has_p7 = true
	_ok(not has_p7 and e7.ledger_ok(),
		"sched_order=on: EV_TAKE@40 older than rewind window cancels surviving PUT_RULE retry (%s)" % [e7.line_items(0)])

	# 6. PUT_RULE retry + EV_RENAME@43 + rewind replay across 41..43:
	#    6a. Rewind opens room at 41 -> prov lands at 41, renamed to guid at 43, retry@44 cancelled (no duplicate).
	var e8 := _new()
	e8.build(_chain(k1, l1, 8, END_DEAD), _items_at(packed_pl, packed_u, k1, l1), 39)
	e8.schedule(PackedInt64Array([0, 40, 1, 200, prov, 7, 1, 0]))
	e8.step_to(43)
	e8.schedule(PackedInt64Array([1, 40, 1, 0, prov, 0, 0, guid]))
	e8.take(41, 14, 1)
	e8.step_to(46)
	var cnt_p8 := 0
	var cnt_g8 := 0
	for i in range(0, e8.line_items(0).size(), 3):
		var u := int(e8.line_items(0)[i])
		if u == prov:
			cnt_p8 += 1
		elif u == guid:
			cnt_g8 += 1
	_ok(cnt_p8 == 0 and cnt_g8 == 1 and e8.ledger_ok(),
		"sched_order=on: retry + EV_RENAME + rewind opening room at 41 leaves 1 guid, 0 prov (%s)" % [e8.line_items(0)])

	#    6b. Rewind keeps lane packed through 43 (re-queuing prov@44 during replay, deduplicated against guid@44),
	#        then room opens at 44 -> exactly 1 guid, 0 prov.
	var e9 := _new()
	e9.build(_chain(k1, l1, 8, END_DEAD), _items_at(packed_pl, packed_u, k1, l1), 39)
	e9.schedule(PackedInt64Array([0, 40, 1, 200, prov, 7, 1, 0]))
	e9.step_to(43)
	e9.schedule(PackedInt64Array([1, 40, 1, 0, prov, 0, 0, guid]))
	e9.take(41, 999999, 1)
	e9.take(44, 14, 1)
	e9.step_to(47)
	var cnt_p9 := 0
	var cnt_g9 := 0
	for i in range(0, e9.line_items(0).size(), 3):
		var u := int(e9.line_items(0)[i])
		if u == prov:
			cnt_p9 += 1
		elif u == guid:
			cnt_g9 += 1
	_ok(cnt_p9 == 0 and cnt_g9 == 1 and e9.ledger_ok(),
		"sched_order=on: retry + EV_RENAME + packed rewind replay deduplicates retry@44 (%s)" % [e9.line_items(0)])

	# 7. EV_NAMED edge cases: empty lane, late rewind on full lane, older-than-window fallback.
	#    7a. Empty lane (no prior PUT_RULE): places guid cleanly.
	var e10 := _new()
	e10.build(_chain(keys, lens, 8, END_DEAD), PackedInt64Array(), 30)
	e10.schedule(PackedInt64Array([3, 35, 2, 192, prov, 7, 1, guid]))
	e10.step_to(40)
	var it10: PackedInt64Array = e10.line_items(0)
	_ok(it10.size() == 3 and int(it10[0]) == guid and e10.ledger_ok(),
		"sched_order=on: EV_NAMED on empty lane places guid (%s)" % [it10])

	#    7b. Full lane with late EV_NAMED@40 arriving at tick 43 inside rewind window -> cancels retries, places guid once.
	var e11 := _new()
	e11.build(_chain(k1, l1, 8, END_DEAD), _items_at(packed_pl, packed_u, k1, l1), 39)
	e11.schedule(PackedInt64Array([0, 40, 1, 200, prov, 7, 1, 0]))
	e11.step_to(43)
	e11.schedule(PackedInt64Array([3, 40, 1, 200, prov, 7, 1, guid]))
	e11.take(44, 14, 1)
	e11.step_to(47)
	var cnt_p11 := 0
	var cnt_g11 := 0
	for i in range(0, e11.line_items(0).size(), 3):
		var u := int(e11.line_items(0)[i])
		if u == prov:
			cnt_p11 += 1
		elif u == guid:
			cnt_g11 += 1
	_ok(cnt_p11 == 0 and cnt_g11 == 1 and e11.ledger_ok(),
		"sched_order=on: late EV_NAMED@40 on full lane cancels retries and places 1 guid (%s)" % [e11.line_items(0)])

	#    7c. EV_NAMED@40 older than rewind window -> falls back to EV_RENAME and renames prov->guid cleanly.
	var e12 := _new()
	e12.build(_chain(keys, lens, 8, END_DEAD), PackedInt64Array(), 39)
	e12.schedule(PackedInt64Array([0, 40, 2, 200, prov, 7, 1, 0]))
	e12.step_to(75)
	e12.schedule(PackedInt64Array([3, 40, 2, 192, prov, 7, 1, guid]))
	var it12: PackedInt64Array = e12.line_items(0)
	_ok(it12.size() == 3 and int(it12[0]) == guid and e12.ledger_ok(),
		"sched_order=on: EV_NAMED@40 older than rewind window falls back to rename prov->guid (%s)" % [it12])

	probe.call("set_sched_order", true)


## (round 13, --belt-v2-skip-empty) An engine with no lines steps to a game's tick (millions) at once, then builds and
## runs exactly as one stepped there tick by tick; off steps every tick (slow: 2 million here, the bus 23 million).
func _skip_empty() -> void:
	var e := _new()
	if not _ok(e.has_method("set_skip_empty"), "BeltLinesNative has set_skip_empty"):
		return
	var far := 2000000
	var keys := [1, 2, 3, 4]
	var lens := [256, 256, 256, 256]
	var res := {}
	for on: bool in [true, false]:
		e.call("set_skip_empty", on)
		var n := _new()
		var t0 := Time.get_ticks_usec()
		n.step_to(far)
		var us := Time.get_ticks_usec() - t0
		_ok(int(n.tick()) == far, "skip %s: an empty engine reaches tick %d (%d)" % [str(on), far, int(n.tick())])
		if on:
			_ok(us < 20000, "skip on: 2 million empty ticks in %.1f ms (< 20)" % (float(us) / 1000.0))
		n.build(_chain(keys, lens, 8, END_DEAD), _items_at([100, 400, 700], [1, 2, 3], keys, lens), far)
		n.step_to(far + 90)
		n.rewind(20)
		n.step_to(far + 120)
		res[on] = [int(n.tick()), int(n.held()), n.items()]
	e.call("set_skip_empty", true)
	_ok(str(res[true]) == str(res[false]), "skip on and off: same tick, rewind window and items after a build (%s / %s)" % [str(res[true]), str(res[false])])

# (round 14, --belt-v2-uid-absent) skip takes an id with no index entry as on no line: the same engine as scan through
# relabels, late events (rewind and replay) and items leaving at a sink, and an absent id is never looked for on every
# line (a rewind used to leave entries for ids its replay renamed or let go, so every such lookup scanned)
func _uid_absent() -> void:
	var e := _new()
	if not _ok(e.has_method("set_uid_absent"), "BeltLinesNative has set_uid_absent"):
		return
	var keys := [1, 2, 3, 4]
	var lens := [256, 256, 256, 256]
	var res := {}
	for mode: int in [0, 1]:
		e.call("set_uid_absent", mode)
		var n := _new()
		n.set_window(32)
		n.build(_chain(keys, lens, 8, END_SINK), _items_at([0, 64, 128, 300, 364, 600], [1, 2, 3, 4, 5, 6], keys, lens), 0)
		n.step_to(5)
		n.relabel(5, 77)
		n.relabel(2, 3)
		n.step_to(20)
		n.put(8, 1, 200, 50, 1, 1)
		n.step_to(40)
		n.put(30, 2, 40, 51, 1, 1)
		n.step_to(200)
		var s0 := int(n.stats()["scans"])
		var found := []
		for uid: int in [1, 2, 3, 4, 5, 6, 50, 51, 77, 1000]:
			found.append(int(n.find_uid(uid)))
		var scans := int(n.stats()["scans"]) - s0
		res[mode] = [n.state_hash(), found]
		if mode == 1:
			_ok(scans == 0, "uid-absent skip: ids gone or renamed found absent with no scan (%d scans)" % scans)
	e.call("set_uid_absent", 0)
	_ok(str(res[0]) == str(res[1]), "uid-absent scan and skip: same engine and lookups (%s / %s)" % [str(res[0]), str(res[1])])


## (Fix 2 / BUS_ROW_FLOW) Engine::end_hold with cancel_finite=true shortens/cancels finite holds (e.g. 12-tick
## ABSENT_OUT holds) while cancel_finite=false leaves them intact.
func _end_hold_cancel_finite() -> void:
	for cancel_fin: bool in [false, true]:
		var e := _split_net([0], [], true)
		var added: bool = bool(e.call("add_hold", 0, 0, 1, 20))
		_ok(added, "end_hold cancel_finite=%s: add_hold [1,20] accepted" % [cancel_fin])
		e.call("step_to", 10)
		var out_before := _on_line(e, 2) + _on_line(e, 3)
		_ok(out_before.is_empty(), "end_hold cancel_finite=%s: finite hold [1,20] blocks crossing at tick 10 (%s)" % [cancel_fin, out_before])
		var ended: bool = bool(e.call("end_hold", 0, 0, 8, true, cancel_fin))
		e.call("step_to", 12)
		var out_after := _on_line(e, 2) + _on_line(e, 3)
		if cancel_fin:
			_ok(ended and out_after.has(100),
				"end_hold cancel_finite=true: shortens finite hold to 8 and item 100 crosses by tick 12 (ended=%s out=%s)" % [ended, out_after])
		else:
			_ok(not ended and out_after.is_empty(),
				"end_hold cancel_finite=false: finite hold [1,20] untouched (ended=%s out=%s)" % [ended, out_after])
		_ok(bool(e.call("ledger_ok")), "end_hold cancel_finite=%s: ledger ok" % [cancel_fin])


## (map-zoom crash) the junction list changing (a zoom moves many lanes and splitters in or out of the square) makes the
## sides again in another order, some gone; the rewind window's side saves named the old indices, so a rewind wrote a
## side's turn into another side, or past the end of an emptied list (the owner's crash in Engine::rewind)
func _junctions_then_rewind() -> void:
	var packed := []
	for i in 12:
		packed.append(i * GAP)
	var orig := [1, 7, 0, 11, 21, 32, 42, -1, -1, 0, 0]
	var dummy := [1, 99, 0, 911, 921, 931, 941, -1, -1, 0, 0]
	var all_same := true
	var any_moved := false
	for k in [3, 5, 7, 9, 11, 13, 15, 17, 19, 21]:
		var ref := _split_net(packed, [], false)
		var moved := _split_net(packed, [], false)
		ref.step_to(60)
		moved.step_to(60)
		var before: PackedInt64Array = ref.side_info(ref.side_index(7, 0))
		ref.set_junctions(PackedInt64Array(orig))
		moved.set_junctions(PackedInt64Array(dummy + orig))
		ref.rewind(k)
		moved.rewind(k)
		var a: PackedInt64Array = ref.side_info(ref.side_index(7, 0))
		var b: PackedInt64Array = moved.side_info(moved.side_index(7, 0))
		any_moved = any_moved or a[10] != before[10] or a[11] != before[11]
		if a[10] != b[10] or a[11] != b[11] or a[12] != b[12]:
			all_same = false
			print("  rewind %d: side turn/last_in/taught %d/%d/%d, after a reordered junction list %d/%d/%d" % [k, a[10], a[11], a[12], b[10], b[11], b[12]])
		var d: PackedInt64Array = moved.side_info(moved.side_index(99, 0))
		all_same = all_same and d[10] == 1 and d[11] == 1  # (reset bits: never touched)
	_ok(any_moved, "the rewinds took the splitter side's turns back (the test means something)")
	_ok(all_same, "a rewind after the sides were made again in another order restores each side's own turns")
	var gone := _split_net(packed, [], false)
	gone.step_to(60)
	gone.set_junctions(PackedInt64Array())
	_ok(gone.rewind(10), "a rewind after every side went (an emptied junction list) runs")
	_ok(int(gone.stats()["ssaves_dropped"]) > 0, "the gone side's saves were dropped (%d)" % int(gone.stats()["ssaves_dropped"]))


func _piece_stopped() -> void:
	# 1. Middle piece stopped: downstream drains, stopped piece holds, upstream stops at boundary.
	var e := _new()
	var pieces := _chain([1, 2, 3], [256, 256, 256], 8, END_DEAD)
	var items := _items_at([80, 320, 600], [100, 101, 102], [1, 2, 3], [256, 256, 256])
	e.build(pieces, items, 0)
	_ok(e.set_piece_stopped(1, 2, true), "piece_stopped: stop event on piece 2 accepted")
	e.step_to(1)
	_ok(bool(e.piece_stopped(2)) and not bool(e.piece_stopped(1)) and not bool(e.piece_stopped(3)),
		"piece_stopped: only piece 2 stopped on tick 1")
	e.step_to(15)
	var pi1: PackedInt64Array = e.piece_items(1)
	var pi2: PackedInt64Array = e.piece_items(2)
	var pi3: PackedInt64Array = e.piece_items(3)
	_ok(pi1.size() == 4 and int(pi1[0]) == 100 and int(pi1[3]) == 0,
		"piece_stopped: downstream item moved to front 0 (%s)" % [pi1])
	_ok(pi2.size() == 4 and int(pi2[0]) == 101 and int(pi2[3]) == 56,
		"piece_stopped: stopped piece 2 item moved 1 step before t_freeze+1 then held at 56 (%s)" % [pi2])
	_ok(pi3.size() == 4 and int(pi3[0]) == 102 and int(pi3[3]) == 0,
		"piece_stopped: upstream piece 3 item stopped at boundary 0 (%s)" % [pi3])
	_ok(bool(e.ledger_ok()) and bool(e.check_blocks()), "piece_stopped: ledger and blocks ok while stopped")
	var h_stopped := int(e.state_hash())
	# Thaw piece 2 -> items resume across piece 2 into piece 1, and rewind/replay restores state_hash
	_ok(e.set_piece_stopped(20, 2, false), "piece_stopped: unstop event on piece 2 accepted")
	e.step_to(40)
	_ok(not bool(e.piece_stopped(2)), "piece_stopped: piece 2 resumed after tick 20")
	var pi1_after: PackedInt64Array = e.piece_items(1)
	_ok(int(e.find_uid(101)) >= 0 and pi1_after.size() >= 8,
		"piece_stopped: previously stopped item 101 resumed into piece 1 (%s)" % [pi1_after])
	var h_40 := int(e.state_hash())
	_ok(e.rewind(30), "piece_stopped: rewind past unstop/stop boundary succeeds")
	e.step_to(15)
	_ok(int(e.state_hash()) == h_stopped and bool(e.piece_stopped(2)),
		"piece_stopped: rewind to tick 15 restores exact hash and stopped flag")
	e.step_to(40)
	_ok(int(e.state_hash()) == h_40 and not bool(e.piece_stopped(2)),
		"piece_stopped: replay to tick 40 matches exact hash")
	_ok(bool(e.ledger_ok()) and bool(e.check_blocks()), "piece_stopped: ledger and blocks ok after replay")
	# 2. Splitter with one output stopped: crossings route around stopped output
	var sp := _split_net([0], [], false)
	_ok(sp.set_piece_stopped(1, 31, true), "piece_stopped: splitter output 31 stopped")
	sp.step_to(25)
	_ok(_on_line(sp, sp.line_of(31)).is_empty() and _on_line(sp, sp.line_of(41)).has(100),
		"piece_stopped: splitter skips stopped output 31 and sends to open output 41")
	_ok(bool(sp.ledger_ok()) and bool(sp.check_blocks()), "piece_stopped: splitter ledger ok")


func _spoilage() -> void:
	var e := _new()
	# kind 1 -> kind 4 (chained next_spoil_ticks = 20), kind 4 -> kind 2, kind 3 -> vanish (trigger = 1)
	e.set_spoil_protos(PackedInt64Array([1, 4, 0, 20, 4, 2, 0, 0, 3, 0, 1, 0]))
	e.build(_chain([1], [256], 8, END_DEAD), PackedInt64Array(), 0)
	_ok(e.put(1, 1, 128, 101, 1, 1, 10), "spoilage: put transform item at spoil_tick 10")
	_ok(e.put(1, 1, 200, 102, 3, 1, 12), "spoilage: put trigger item at spoil_tick 12")
	e.step_to(10)
	var before: PackedInt64Array = e.piece_items(1)
	_ok(before.size() == 8 and int(before[1]) == 1 and int(before[5]) == 3,
		"spoilage: tick 10 (before T=spoil_tick+1) items untouched (%s)" % [before])
	e.step_to(11)
	var at11: PackedInt64Array = e.piece_items(1)
	_ok(at11.size() == 8 and int(at11[0]) == 101 and int(at11[1]) == 4,
		"spoilage: tick 11 transforms kind 1 -> 4 in place keeping uid 101 (%s)" % [at11])
	_ok(int(e.stats()["spoils_transformed"]) == 1, "spoilage: spoils_transformed == 1")
	e.step_to(13)
	var at13: PackedInt64Array = e.piece_items(1)
	_ok(at13.size() == 4 and int(e.find_uid(102)) < 0,
		"spoilage: tick 13 vanishes trigger item 102 (%s)" % [at13])
	_ok(int(e.stats()["spoils_vanished"]) == 1, "spoilage: spoils_vanished == 1")
	var ld: PackedInt64Array = e.ledger(0)
	_ok(ld.size() > 14 and int(ld[14]) == 1 and bool(e.ledger_ok()),
		"spoilage: ledger out_spoil == 1 and ledger balanced (%s)" % [ld])
	var h13 := int(e.state_hash())
	# Chained spoil at tick 11 + 20 + 1 = 32: kind 4 -> kind 2
	e.step_to(32)
	var at32: PackedInt64Array = e.piece_items(1)
	_ok(at32.size() == 4 and int(at32[1]) == 2 and int(e.stats()["spoils_transformed"]) == 2,
		"spoilage: chained spoil tick 32 transforms kind 4 -> 2 (%s)" % [at32])
	# Rewind past spoilage and replay to tick 13 -> exact hash parity
	_ok(e.rewind(25), "spoilage: rewind past both spoils succeeds")
	e.step_to(13)
	_ok(int(e.state_hash()) == h13 and bool(e.ledger_ok()) and bool(e.check_blocks()),
		"spoilage: rewind/replay to tick 13 matches exact hash and ledger")


func _splitters_c4_and_b_guards() -> void:
	# 1) SplitSide::packed_front + note_front_read + relabel + rewind restore
	var e := _split_net([0, GAP, 2 * GAP], [], false)
	e.add_hold(0, 0, 1, 20)
	e.note_front_read(0, 0, 100)
	_ok(int(e.side_packed_front(0, 0)) == 100, "packed_front: note_front_read sets packed_front=100")
	e.step_to(2)
	e.relabel(100, 9100)
	e.step_to(3)
	_ok(int(e.side_packed_front(0, 0)) == 9100, "packed_front: relabel updates packed_front 100->9100")
	_ok(e.rewind(2), "packed_front: rewind past relabel succeeds")
	_ok(int(e.side_packed_front(0, 0)) == 100, "packed_front: rewind restores packed_front=100 via SideSave")

	# 2) GONE_IN (must=true, fa.out < 0) does NOT bypass out_prio wait when preferred output is backed
	var eg := _new()
	eg.set_window(32)
	var eg_p := PackedInt64Array()
	eg_p.append_array(_chain([11], [256], 8, END_SPLIT))
	eg_p.append_array(_chain([21], [256], 8, END_SPLIT))
	eg_p.append_array(_chain([31], [256], 8, END_DEAD))
	eg_p.append_array(_chain([41], [256], 8, END_DEAD))
	var eg_items := PackedInt64Array([11, 8, 100, 1, 1, 11, 160, 101, 1, 1])
	for pos_i in 4:
		eg_items.append_array([31, pos_i * GAP, 500 + pos_i, 1, 1])
	eg.set_junctions(PackedInt64Array([1, 7, 0, 11, 21, 31, 41, -1, 0, 0, 0]))
	eg.build(eg_p, eg_items, 0)
	eg.set_piece_stopped(0, 31, true)
	eg.step_to(1)  # 100 advances to pos=0 on 11; 31 is completely full (4 packed items against stopped front)
	# GONE_IN (out = -1) fate on item 100 should still wait on out_prio=0 while O0 is backed.
	eg.add_fate(0, false, 100, -1, 0, 2, 20)
	eg.step_to(10)
	var o1_items: PackedInt64Array = eg.line_items(eg.line_of(41))
	_ok(int(eg.find_uid(100)) == int(eg.line_of(11)) and o1_items.is_empty() and bool(eg.ledger_ok()) and bool(eg.check_blocks()),
		"GONE_IN out_prio guard: item 100 waits instead of bypassing onto unpreferred O1 (%s)" % [o1_items])

	# 3) hold_mismatch toggle holds packed-standing diverged front when h.front never crossed
	var eh_on := _split_net([0, GAP, 2 * GAP], [], false, -1, -1, 0, 1)
	var prev_hm: bool = bool(eh_on.call("get_hold_mismatch"))
	eh_on.call("set_hold_mismatch", true)
	eh_on.set_bus_fix(4096 | 8192 | 262144)
	eh_on.observe(PackedInt64Array([4, 7 * 2 + 0, 0, -30, 100, 0]), 0)
	eh_on.piece_set(1, 11, PackedInt64Array([999, 7, 1, 0, 101, 7, 1, GAP, 102, 7, 1, 2 * GAP]))
	eh_on.step_to(10)
	var st_on: Dictionary = eh_on.stats()
	_ok(int(st_on.get("hold_uid_mismatch_held", 0)) > 0 and int(eh_on.find_uid(999)) == int(eh_on.line_of(11)),
		"hold_mismatch=true keeps packed front 999 held (%s)" % [st_on])

	var eh_off := _split_net([0, GAP, 2 * GAP], [], false, -1, -1, 0, 1)
	eh_off.call("set_hold_mismatch", false)
	eh_off.set_bus_fix(4096 | 8192 | 262144)
	eh_off.observe(PackedInt64Array([4, 7 * 2 + 0, 0, -30, 100, 0]), 0)
	eh_off.piece_set(1, 11, PackedInt64Array([999, 7, 1, 0, 101, 7, 1, GAP, 102, 7, 1, 2 * GAP]))
	eh_off.step_to(10)
	_ok(int(eh_off.find_uid(999)) != int(eh_off.line_of(11)),
		"hold_mismatch=false allows speculative drain when front diverges")
	eh_off.call("set_hold_mismatch", prev_hm)
