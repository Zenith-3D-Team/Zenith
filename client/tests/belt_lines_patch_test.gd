extends SceneTree
## Engine::patch (belt v2 stage 2, step 6: PROGRESS.md#belt-v2-m2-patch), headless:
##
##   godot --headless --audio-driver Dummy --path client -s res://tests/belt_lines_patch_test.gd
##
## A random lane table (chains of pieces, tier changes, rings of one speed, sinks, items), a random change to it (pieces
## removed, re-linked, re-sped, lengthened, added, fresh items on some pieces, some with an id the engine has elsewhere), made
## two ways on two engines in the same state: BeltLinesNative.patch (A) and rebuild_keep of the whole new table (B, what
## M1 did). Equal canon_hash right after (same lines by front piece, same items and places), after more ticks, and A's
## ledger and blocks sound; every line A did not have to touch keeps its id and born tick; a second patch of the same
## change touches nothing. Skips (exit 0) when the native library isn't there. Exit 1 at a failure.

const NativeLibrary := preload("res://scripts/native_library.gd")
const END_DEAD := 0
const END_SINK := 1
const END_SPLIT := 4
const SH_STRAIGHT := 0
const SH_CURVE := 1

var fails := 0
var checks := 0


func _init() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_exists("BeltLinesNative"):
		print("belt_lines_patch_test: SKIP (no native library with BeltLinesNative)")
		quit(0)
		return
	if not ClassDB.class_has_method("BeltLinesNative", "patch"):
		print("belt_lines_patch_test: SKIP (the library has no patch)")
		quit(0)
		return
	if OS.get_cmdline_user_args().has("--diff-probe"):
		_run_diff_probe()
		return
	_fuzz(200)
	_patch_async_equal(60)
	_untouched_kept()
	_draw_kept()
	_switch_off()
	_patch_stale_event_sanitizer()
	print("belt_lines_patch_test: %d checks, %d failures" % [checks, fails])
	print("belt_lines_patch_test: %s" % ("PASS" if fails == 0 else "FAIL"))
	quit(1 if fails > 0 else 0)


func _ok(cond: bool, what: String) -> bool:
	checks += 1
	if not cond:
		fails += 1
		push_error("belt_lines_patch_test: " + what)
		print("FAIL: " + what)
	return cond


func _new() -> RefCounted:
	return ClassDB.instantiate("BeltLinesNative")


## table: key -> [length, speed, next, end, shape]
static func _preds(table: Dictionary) -> Dictionary:
	var d := {}
	for k: int in table:
		if int(table[k][2]) >= 0:
			d[int(table[k][2])] = true
	return d


static func _flat(table: Dictionary, keys: Array = []) -> PackedInt64Array:
	var out := PackedInt64Array()
	var ks: Array = keys if not keys.is_empty() else table.keys()
	ks.sort()
	for k: int in ks:
		var r: Array = table[k]
		out.append_array([k, r[0], r[1], r[2], r[3], r[4]])
	return out


## A random table: chains (front piece first; later pieces run into the one before), some chains' fronts running into another
## chain's back, speed changes inside chains, rings of one speed.
func _table(rng: RandomNumberGenerator, n_chains: int, base: int) -> Dictionary:
	var t := {}
	var backs: Array = []
	var key := base
	for c in n_chains:
		var n_len := rng.randi_range(1, 6)
		var speed: int = [8, 16, 24][rng.randi_range(0, 2)]
		var ring := n_len >= 3 and rng.randf() < 0.1
		var first := key
		for i in n_len:
			if rng.randf() < 0.12:
				speed = [8, 16, 24][rng.randi_range(0, 2)]
			var nxt := -1
			if i > 0:
				nxt = key - 1
			var end := END_DEAD
			if i == 0:
				end = END_SINK if rng.randf() < 0.5 else END_DEAD
			t[key] = [rng.randi_range(64, 700), speed, nxt, end, SH_CURVE if rng.randf() < 0.15 else SH_STRAIGHT]
			key += 1
		if ring:
			var sp: int = t[first][1]
			for k in range(first, key):
				t[k][1] = sp
			t[first][2] = key - 1
			t[first][3] = END_DEAD
		elif not backs.is_empty() and rng.randf() < 0.35:
			var bi := rng.randi_range(0, backs.size() - 1)
			t[first][2] = backs[bi]
			t[first][3] = END_DEAD
			backs.remove_at(bi) # (one piece runs into a piece: a second one would be a side-load, not this test's)
		if not ring:
			backs.append(key - 1)
	return t


func _items(rng: RandomNumberGenerator, table: Dictionary, uid0: int) -> PackedInt64Array:
	var items := PackedInt64Array()
	var uid := uid0
	for k: int in table:
		if rng.randf() < 0.2:
			continue
		var pos := rng.randi_range(0, 60)
		while pos < int(table[k][0]):
			items.append_array([k, pos, uid, rng.randi_range(1, 3), 1])
			uid += 1
			pos += 64 if rng.randf() < 0.5 else rng.randi_range(64, 200)
	return items


func _same(a: RefCounted, b: RefCounted, what: String) -> bool:
	var same: bool = a.call("canon_hash") == b.call("canon_hash")
	if not same and debug:
		_dump_diff(a, b)
	return _ok(same, what)


var debug := OS.get_cmdline_user_args().has("--debug")


func _dump_diff(a: RefCounted, b: RefCounted) -> void:
	var sa := _snap(a)
	var sb := _snap(b)
	for k in sa:
		if not sb.has(k):
			print("  only patched: ", k)
		elif sb[k] != sa[k]:
			print("  differ: ", k, " patched ", sa[k], " rebuilt ", sb[k])
	for k in sb:
		if not sa.has(k):
			print("  only rebuilt: ", k)
	print("  lines: patched %d rebuilt %d" % [a.call("line_count"), b.call("line_count")])


func _snap(e: RefCounted) -> Dictionary:
	var d := {}
	var s: PackedInt64Array = e.call("snapshot")
	for i in range(0, s.size(), 5):
		d[s[i + 2]] = [s[i], s[i + 1], s[i + 3], s[i + 4]]
	return d


func _fuzz(rounds: int) -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 20260511
	var patched := 0
	var fell_back := 0
	for r in rounds:
		var table := _table(rng, rng.randi_range(4, 16), 1000)
		var items := _items(rng, table, 5000)
		var a := _new()
		var b := _new()
		for e: RefCounted in [a, b]:
			e.call("build", _flat(table), items, 100)
			e.call("step_to", 125)
		_same(a, b, "round %d: same before the change" % r)
		# the change
		var after := table.duplicate(true)
		var chg := {}
		var rem: Array = []
		var keys: Array = after.keys()
		for i in rng.randi_range(1, 4):
			var k: int = keys[rng.randi_range(0, keys.size() - 1)]
			if not after.has(k):
				continue
			var what := rng.randi_range(0, 4)
			if what == 0:
				after.erase(k)
				chg.erase(k)
				rem.append(k)
			elif what == 1:
				after[k][1] = [8, 16, 24][rng.randi_range(0, 2)]
				chg[k] = true
			elif what == 2:
				var other: int = keys[rng.randi_range(0, keys.size() - 1)]
				var taken := _preds(after)
				if other != k and after.has(other) and not taken.has(other):
					after[k][2] = other
					chg[k] = true
			elif what == 3:
				after[k][0] = rng.randi_range(64, 700)
				chg[k] = true
			else:
				after[k][3] = END_SINK if after[k][3] == END_DEAD else END_DEAD
				chg[k] = true
		var added := 0
		if rng.randf() < 0.6:
			var base := 5000 + r * 10
			for i in rng.randi_range(1, 3):
				var nk := base + i
				var tgt: int = keys[rng.randi_range(0, keys.size() - 1)]
				var taken2 := _preds(after)
				after[nk] = [rng.randi_range(64, 500), 8, tgt if after.has(tgt) and not taken2.has(tgt) else -1, END_DEAD, SH_STRAIGHT]
				chg[nk] = true
				added += 1
		# a piece whose next is gone dangles: both engines read it as no next
		var fresh := PackedInt64Array()
		var fresh_pieces := PackedInt64Array()
		var fuid := 900000 + r * 100
		for k: int in after:
			if rng.randf() < 0.08:
				fresh_pieces.append(k)
				if rng.randf() < 0.7:
					fresh.append_array([k, mini(rng.randi_range(0, 30), int(after[k][0]) - 1), fuid, 2, 1])
					fuid += 1
				if rng.randf() < 0.3 and not items.is_empty():
					var q := rng.randi_range(0, items.size() / 5 - 1)
					fresh.append_array([k, mini(40 + 64, int(after[k][0]) - 1), int(items[q * 5 + 2]), 1, 1]) # an id held elsewhere
		var chg_keys: Array = chg.keys()
		if debug and (r == 39 or r == 15):
			print("round %d: changed " % r, chg_keys, " removed ", rem, " fresh_pieces ", fresh_pieces)
			for k: int in chg_keys:
				print("  ", k, " old ", table.get(k), " new ", after[k])
			for k: int in []:
				print("  piece ", k, table.get(k), " -> ", after.get(k))
		var res: int = a.call("patch", _flat(after, chg_keys), PackedInt64Array(rem), fresh, fresh_pieces, 125)
		b.call("rebuild_keep", _flat(after), fresh, fresh_pieces, 125)
		if res == 0:
			patched += 1
		else:
			fell_back += 1
		_same(a, b, "round %d: patch = rebuild right after (result %d)" % [r, res])
		_ok(bool(a.call("ledger_ok")), "round %d: ledger after patch" % r)
		_ok(bool(a.call("check_blocks")), "round %d: blocks after patch" % r)
		for t in range(130, 190, 10):
			a.call("step_to", t)
			b.call("step_to", t)
			if not _same(a, b, "round %d: same at tick %d" % [r, t]):
				break
		_ok(bool(a.call("ledger_ok")), "round %d: ledger after steps" % r)
		_ok(bool(a.call("check_blocks")), "round %d: blocks after steps" % r)
	print("belt_lines_patch_test: fuzz %d rounds, patched %d, whole %d" % [rounds, patched, fell_back])
	_ok(patched > rounds / 2, "most rounds patch in place (%d of %d)" % [patched, rounds])


## A change at one end of a network leaves a distant line alone: same id, items, born tick.
func _untouched_kept() -> void:
	var t := {}
	# line A: 1 <- 2 <- 3 (front first), line B apart: 10 <- 11
	t[1] = [256, 8, -1, END_SINK, SH_STRAIGHT]
	t[2] = [256, 8, 1, END_DEAD, SH_STRAIGHT]
	t[3] = [256, 8, 2, END_DEAD, SH_STRAIGHT]
	t[10] = [256, 8, -1, END_SINK, SH_STRAIGHT]
	t[11] = [256, 8, 10, END_DEAD, SH_STRAIGHT]
	var items := PackedInt64Array([1, 10, 11, 1, 1, 2, 30, 12, 1, 1, 10, 20, 21, 1, 1, 11, 60, 22, 1, 1])
	var e := _new()
	e.call("build", _flat(t), items, 50)
	e.call("step_to", 70)
	var lb: int = e.call("line_of", 10)
	var hb: int = e.call("state_hash")
	var born_b := int((e.call("line_junction", lb) as PackedInt64Array)[3])
	# change line A only (piece 3 longer)
	t[3] = [512, 8, 2, END_DEAD, SH_STRAIGHT]
	var res: int = e.call("patch", _flat({3: t[3]}), PackedInt64Array(), PackedInt64Array(), PackedInt64Array(), 70)
	_ok(res == 0, "a one-piece change patches")
	_ok(int(e.call("line_of", 10)) == lb, "the other line keeps its id")
	_ok(int((e.call("line_junction", lb) as PackedInt64Array)[3]) == born_b, "the other line keeps its born tick")
	var st: Dictionary = e.call("patch_stats")
	_ok(int(st["made"]) == 1 and int(st["kept"]) == 1, "one line made again, one kept (%s)" % str(st))
	if debug:
		print("items 10: ", e.call("piece_items", 10), " 11: ", e.call("piece_items", 11), " snap ", e.call("snapshot"))
	_ok((e.call("snapshot") as PackedInt64Array).size() == 10, "both items are still there")
	# the same change again: pieces equal, nothing made again
	res = e.call("patch", _flat({3: t[3]}), PackedInt64Array(), PackedInt64Array(), PackedInt64Array(), 70)
	st = e.call("patch_stats")
	_ok(res == 0 and int(st["made"]) == 1, "the same change again makes no line (%s)" % str(st))
	_ok(hb != 0, "hash read")


func _switch_off() -> void:
	var t := {1: [256, 8, -1, END_SINK, SH_STRAIGHT], 2: [256, 8, 1, END_DEAD, SH_STRAIGHT]}
	var e := _new()
	e.call("build", _flat(t), PackedInt64Array([2, 10, 5, 1, 1]), 10)
	e.call("set_patch", false)
	t[2] = [300, 8, 1, END_DEAD, SH_STRAIGHT]
	var res: int = e.call("patch", _flat({2: t[2]}), PackedInt64Array(), PackedInt64Array(), PackedInt64Array(), 10)
	e.call("set_patch", true)
	_ok(res == 1, "with the switch off the engine is made again")
	_ok((e.call("piece_items", 2) as PackedInt64Array).size() == 4, "and its items kept")


## The drawing keeps the records of lines a patch did not touch: 40 separate lines of 3 spaced items each, one line's piece
## longer, the drawing's records written afterwards are that line's items, not all 120; every untouched line's drawn
## items are where the engine has them, and the same patch told again writes nothing.
func _draw_kept() -> void:
	if not ClassDB.class_exists("BeltLinesDrawNative"):
		return
	var n_lines := 40
	var t := {}
	var items := PackedInt64Array()
	var metas := PackedInt64Array()
	for i in n_lines:
		var key := 100 + i
		t[key] = [256 * 16, 8, -1, END_SINK, SH_STRAIGHT]
		for j in 3:
			items.append_array([key, 800 + j * 900, key * 10 + j, 1, 1])
		metas.append_array(_meta(key, 4096, 20.0, float(i) * 2.0))
	var e := _new()
	e.call("set_window", 32)
	e.call("build", _flat(t), items, 50)
	var d: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	d.call("attach", e)
	d.call("set_pieces", metas)
	d.call("set_height", 0.1)
	d.call("capture")
	e.call("step_to", 80)
	d.call("capture")
	var w0: int = int((d.call("stats") as Dictionary)["records_written"])
	_ok(w0 >= n_lines * 3, "drawing: the first records written for all items (%d)" % w0)
	# line 100 gets longer
	t[100] = [256 * 16 + 512, 8, -1, END_SINK, SH_STRAIGHT]
	d.call("update_pieces", _meta(100, 4096 + 512, 20.0, 0.0))
	var res: int = e.call("patch", _flat({100: t[100]}), PackedInt64Array(), PackedInt64Array(), PackedInt64Array(), 80)
	_ok(res == 0, "drawing: the change patches")
	e.call("step_to", 100)
	d.call("capture")
	var w1: int = int((d.call("stats") as Dictionary)["records_written"])
	_ok(w1 - w0 <= 3, "drawing: only the patched line's 3 items written again (%d records)" % (w1 - w0))
	# untouched lines' items drawn where the engine has them
	var a: PackedFloat64Array = d.call("items_at", 100.0, PackedInt64Array())
	var drawn := {}
	for i in range(0, a.size(), 7):
		drawn[int(a[i])] = true
	_ok(drawn.size() == n_lines * 3, "drawing: all %d items drawn once (%d)" % [n_lines * 3, drawn.size()])
	# the same patch again writes nothing
	res = e.call("patch", _flat({100: t[100]}), PackedInt64Array(), PackedInt64Array(), PackedInt64Array(), 100)
	e.call("step_to", 110)
	d.call("capture")
	var w2: int = int((d.call("stats") as Dictionary)["records_written"])
	_ok(w2 - w1 == 0, "drawing: the same change again writes no record (%d)" % (w2 - w1))


static func _meta(key: int, length: int, x0: float, z: float) -> PackedInt64Array:
	var x := int(x0 * 256.0)
	var zz := int(z * 256.0)
	return PackedInt64Array([key, 0, length, 8, x, zz, x - length / 2, zz, x - length, zz])


## (round 13, --belt-v2-sync-async) BeltLinesNative.patch_async (the adapter's sync update on the worker) leaves the
## engine as the main-thread sequence did: observe, the fresh reads' rewind (_prep_fresh), the new pieces with no read
## (line_of < 0 before the patch), patch, the later reads observed; same lines, items, unread pieces and tick.
func _patch_async_equal(rounds: int) -> void:
	if not ClassDB.class_has_method("BeltLinesNative", "patch_async"):
		_ok(false, "BeltLinesNative has patch_async")
		return
	var rng := RandomNumberGenerator.new()
	rng.seed = 13013
	var fell := 0
	var later_n := 0
	for r in rounds:
		var table := _table(rng, rng.randi_range(4, 14), 1000)
		var items := _items(rng, table, 5000)
		var a := _new()
		var b := _new()
		for e: RefCounted in [a, b]:
			e.call("set_window", 32)
			e.call("build", _flat(table), items, 100)
			e.call("step_to", 125)
		# the change: a piece's speed, a new piece or two (some with reads, some without)
		var after := table.duplicate(true)
		var chg := {}
		var keys: Array = after.keys()
		var k0: int = keys[rng.randi_range(0, keys.size() - 1)]
		after[k0][1] = [8, 16, 24][rng.randi_range(0, 2)]
		chg[k0] = true
		for i in rng.randi_range(1, 3):
			var nk := 7000 + r * 10 + i
			after[nk] = [rng.randi_range(64, 500), 8, -1, END_DEAD, SH_STRAIGHT]
			chg[nk] = true
		var k := 130
		# fresh reads by piece: [key, tick, n, n x (key, pos, uid, kind, stack)], ticks around the engine's
		var fresh := {}
		var fuid := 950000 + r * 100
		for key: int in chg:
			if rng.randf() < 0.6:
				var t := rng.randi_range(110, 133)
				var its := PackedInt64Array()
				for q in rng.randi_range(0, 3):
					its.append_array([key, mini(20 + q * 64, int(after[key][0]) - 1), fuid, 2, 1])
					fuid += 1
				fresh[key] = [t, its]
		var ff := PackedInt64Array()
		var cand := PackedInt64Array()
		var fkeys := PackedInt64Array()
		for key: int in chg:
			if fresh.has(key):
				var fi: PackedInt64Array = fresh[key][1]
				ff.append_array([key, int(fresh[key][0]), fi.size() / 5])
				ff.append_array(fi)
				fkeys.append(key)
			else:
				cand.append(key)
		var chg_flat := _flat(after, chg.keys())
		# a: the main-thread sequence
		a.call("observe", PackedInt64Array(), k)
		var et: int = a.call("tick")
		var oldest := k
		for key: int in fresh:
			oldest = mini(oldest, int(fresh[key][0]))
		if int(a.call("line_count")) > 0 and oldest < et:
			oldest = maxi(oldest, et - int(a.call("held")))
			if oldest < et:
				a.call("rewind", et - oldest)
		var tick := maxi(oldest, int(a.call("tick")))
		var its_now := PackedInt64Array()
		var later := PackedInt64Array()
		for key: int in fresh:
			var t := int(fresh[key][0])
			var fi: PackedInt64Array = fresh[key][1]
			if t <= tick:
				its_now.append_array(fi)
			else:
				later.append_array([0, key, t, fi.size() / 5])
				for q in range(0, fi.size(), 5):
					later.append_array([fi[q + 2], fi[q + 3], fi[q + 1], fi[q + 4]])
		var unread_a := []
		for key: int in cand:
			if int(a.call("line_of", key)) < 0:
				unread_a.append(key)
		var ra: int = a.call("patch", chg_flat, PackedInt64Array(), its_now, fkeys, tick)
		if not later.is_empty():
			later_n += 1
			a.call("observe", later, k)
		elif int(a.call("tick")) < k:
			a.call("step_to", k)
		# b: the worker
		b.call("patch_async", PackedInt64Array(), k, chg_flat, PackedInt64Array(), ff, PackedInt64Array(), cand,
				PackedInt64Array(), false, true)
		b.call("wait")
		var res: PackedInt64Array = b.call("take_sync_results")
		var unread_b := []
		if res.size() >= 3:
			for q in int(res[2]):
				unread_b.append(int(res[3 + q]))
		fell += 1 if ra != 0 else 0
		_ok(res.size() >= 3 and int(res[0]) == ra and int(res[1]) == int(a.call("line_count")),
				"round %d: patch_async's result and line count as patch's (%s vs %d, %d)" % [r, str(res), ra, int(a.call("line_count"))])
		_ok(unread_b == unread_a, "round %d: the same pieces new with no read (%s vs %s)" % [r, str(unread_b), str(unread_a)])
		_same(a, b, "round %d: patch_async = the main-thread sequence" % r)
		for t2 in range(140, 170, 10):
			a.call("step_to", t2)
			b.call("step_to", t2)
			if not _same(a, b, "round %d: same at tick %d" % [r, t2]):
				break
	print("belt_lines_patch_test: patch_async %d rounds (%d fell back, %d with later reads)" % [rounds, fell, later_n])


func _run_stale_sanitizer_case(prune_on: bool) -> Dictionary:
	var e: RefCounted = _new()
	var prev_prune: bool = bool(e.call("get_patch_prune"))
	e.call("set_patch_prune", prune_on)
	var lines := PackedInt64Array([
		10, 256, 8, -1, END_SINK, SH_STRAIGHT,
		20, 256, 8, -1, END_DEAD, SH_STRAIGHT,
		30, 256, 8, -1, END_SINK, SH_STRAIGHT,
		40, 256, 8, -1, END_SINK, SH_STRAIGHT,
	])
	e.call("build", lines, PackedInt64Array([10, 64, 51001, 1, 1]), 0)
	# Wire reads at t=2 and t=8 populate EVF_WIRE events at t=8 on piece 10 (END_SINK).
	e.call("observe", PackedInt64Array([
		0, 10, 2, 1, 64, 51001, 1, 1,
		0, 10, 8, 2, 64, 51002, 1, 1, 128, 51001, 1, 1,
	]), 8)
	e.call("step_to", 9)
	e.call("rewind", 5)  # back to t=4 while t=8 wire events remain in events_
	# External non-wire future events on kept piece 20 at t=11..12
	e.call("put", 5, 20, 128, 77002, 1, 1, 0)
	e.call("put", 12, 20, 0, 77001, 1, 1, 0)
	e.call("set_piece_stopped", 11, 20, true)
	# Patch at t=4: convert piece 10 END_SINK -> END_DEAD (and extend onto piece 15) and inject fresh item 55001
	var chg := PackedInt64Array([
		10, 256, 8, 15, END_DEAD, SH_STRAIGHT,
		15, 256, 8, -1, END_DEAD, SH_STRAIGHT,
	])
	var rc: int = int(e.call("patch", chg, PackedInt64Array(), PackedInt64Array([10, 128, 55001, 1, 1]), PackedInt64Array([10]), 4))
	var ps: Dictionary = e.call("patch_stats")
	e.call("step_to", 13)
	var items_20: PackedInt64Array = e.call("piece_items", 20)
	var pos_77002 := -1
	for i in range(0, items_20.size(), 4):
		if int(items_20[i]) == 77002:
			pos_77002 = int(items_20[i + 3])
	var has_51002: bool = int(e.call("find_uid", 51002)) >= 0
	var has_55001: bool = int(e.call("find_uid", 55001)) >= 0
	var has_77001: bool = int(e.call("find_uid", 77001)) >= 0
	var ledger_ok: bool = bool(e.call("ledger_ok"))
	var blocks_ok: bool = bool(e.call("check_blocks"))
	var inv_counts: Array = e.call("invariant_counts")
	e.call("set_patch_prune", prev_prune)
	return {
		"rc": rc,
		"events_pruned": int(ps.get("events_pruned", 0)),
		"has_51002": has_51002,
		"has_55001": has_55001,
		"has_77001": has_77001,
		"pos_77002": pos_77002,
		"ledger_ok": ledger_ok,
		"blocks_ok": blocks_ok,
		"dup_invariants": int(inv_counts[0]) if inv_counts.size() > 0 else -1,
	}


func _run_side_reorder_case() -> Dictionary:
	var e: RefCounted = _new()
	e.call("set_window", 32)
	var lines := PackedInt64Array([
		11, 256, 8, -1, END_SPLIT, SH_STRAIGHT, 21, 256, 8, -1, END_SPLIT, SH_STRAIGHT,
		31, 256, 8, -1, END_SINK, SH_STRAIGHT, 41, 256, 8, -1, END_SINK, SH_STRAIGHT,
		111, 256, 8, -1, END_SPLIT, SH_STRAIGHT, 121, 256, 8, -1, END_SPLIT, SH_STRAIGHT,
		131, 256, 8, -1, END_SINK, SH_STRAIGHT, 141, 256, 8, -1, END_SINK, SH_STRAIGHT,
	])
	e.call("set_junctions", PackedInt64Array([
		1, 10, 0, 11, 21, 31, 41, -1, -1, 0, 0,
		1, 20, 0, 111, 121, 131, 141, -1, -1, 0, 0,
	]))
	e.call("build", lines, PackedInt64Array(), 0)
	e.call("step_to", 6)
	var si20_before: int = int(e.call("side_index", 20, 0))
	e.call("set_side_bits", si20_before, 1, 1, true)
	e.call("step_to", 8)
	e.call("rewind", 3)  # back to t=5; EV_SIDE_BITS at t=6 is still pending
	# Patch removing unit 10 so unit 20 shifts from index 1 to index 0.
	e.call("set_junctions", PackedInt64Array([1, 20, 0, 111, 121, 131, 141, -1, -1, 0, 0]))
	e.call("patch", PackedInt64Array(), PackedInt64Array([11, 21, 31, 41]), PackedInt64Array(), PackedInt64Array(), 5)
	e.call("step_to", 8)
	var si20_after: int = int(e.call("side_index", 20, 0))
	var info20: PackedInt64Array = e.call("side_info", si20_after)
	var side_bits_ok: bool = si20_after == 0 and info20.size() >= 13 and int(info20[10]) == 1 and int(info20[11]) == 1 and int(info20[12]) == 1
	return {
		"si20_before": si20_before,
		"si20_after": si20_after,
		"side_bits_ok": side_bits_ok,
		"ledger_ok": bool(e.call("ledger_ok")),
		"blocks_ok": bool(e.call("check_blocks")),
	}


func _run_single_owner_transfer_case() -> Dictionary:
	var e: RefCounted = _new()
	var prev_strict: bool = bool(e.call("get_strict_owner"))
	e.call("set_strict_owner", true)
	var lines := PackedInt64Array([
		10, 256, 8, -1, END_SINK, SH_STRAIGHT,
		20, 256, 8, -1, END_SINK, SH_STRAIGHT,
	])
	e.call("build", lines, PackedInt64Array([10, 64, 888001, 1, 1]), 0)
	var dup_ok: bool = e.call("put_once", 1, 20, 64, 888001, 1, 1, 0)
	e.call("step_to", 2)
	var c_before := 0
	for pk: int in [10, 20]:
		var pit: PackedInt64Array = e.call("piece_items", pk)
		for i in range(0, pit.size(), 4):
			if int(pit[i]) == 888001:
				c_before += 1
	# Atomic take from line 10 + put onto line 20 preserves single-owner UID.
	e.call("take", 3, 888001, 10)
	e.call("put_once", 3, 20, 64, 888001, 1, 1, 0)
	e.call("step_to", 4)
	var at_line: int = int(e.call("find_uid", 888001))
	var c_after := 0
	for pk: int in [10, 20]:
		var pit: PackedInt64Array = e.call("piece_items", pk)
		for i in range(0, pit.size(), 4):
			if int(pit[i]) == 888001:
				c_after += 1
	var inv_counts: Array = e.call("invariant_counts")
	e.call("set_strict_owner", prev_strict)
	return {
		"dup_put_ret": dup_ok,
		"copies_before": c_before,
		"copies_after": c_after,
		"line_after": at_line,
		"line20": int(e.call("line_of", 20)),
		"dup_invariants": int(inv_counts[0]) if inv_counts.size() > 0 else -1,
		"ledger_ok": bool(e.call("ledger_ok")),
		"blocks_ok": bool(e.call("check_blocks")),
	}


func _patch_stale_event_sanitizer() -> void:
	var on_res: Dictionary = _run_stale_sanitizer_case(true)
	_ok(int(on_res["events_pruned"]) > 0, "patch_prune=on pruned stale wire events (%s)" % [on_res])
	_ok(not bool(on_res["has_51002"]) and bool(on_res["has_55001"]), "patch_prune=on rejects stale wire UID 51002 and keeps fresh 55001 (%s)" % [on_res])
	_ok(bool(on_res["has_77001"]) and int(on_res["pos_77002"]) == 80, "patch_prune=on keeps external EV_PUT and EV_STOP on kept piece 20 (%s)" % [on_res])
	_ok(bool(on_res["ledger_ok"]) and bool(on_res["blocks_ok"]), "patch_prune=on ledger & blocks ok")

	var off_res: Dictionary = _run_stale_sanitizer_case(false)
	_ok(int(off_res["events_pruned"]) == 0 and (bool(off_res["has_51002"]) or not bool(off_res["has_55001"])),
		"patch_prune=off leaves stale wire event active (%s)" % [off_res])

	var sr: Dictionary = _run_side_reorder_case()
	_ok(bool(sr["side_bits_ok"]) and bool(sr["ledger_ok"]) and bool(sr["blocks_ok"]), "EV_SIDE_BITS stable side_key survives splitter reorder patch (%s)" % [sr])

	var so: Dictionary = _run_single_owner_transfer_case()
	_ok(int(so["copies_before"]) == 1 and int(so["copies_after"]) == 1 and int(so["line_after"]) == int(so["line20"]),
		"single-owner UID transfer keeps exactly 1 live copy (%s)" % [so])
	_ok(int(so["dup_invariants"]) == 0 and bool(so["ledger_ok"]) and bool(so["blocks_ok"]), "single-owner transfer invariants/ledger ok (%s)" % [so])


func _run_diff_probe() -> void:
	var mutate_no_prune: bool = OS.get_cmdline_user_args().has("--mutate-no-patch-prune")
	var prune_res: Dictionary = _run_stale_sanitizer_case(not mutate_no_prune)
	var side_res: Dictionary = _run_side_reorder_case()
	var owner_res: Dictionary = _run_single_owner_transfer_case()
	print("DIFF_PROBE_JSON:" + JSON.stringify({
		"mutate_no_patch_prune": mutate_no_prune,
		"patch_domain": prune_res,
		"side_reorder": side_res,
		"single_owner": owner_res,
	}))
	quit(0)
