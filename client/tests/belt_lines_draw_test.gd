extends SceneTree
## BeltLinesDrawNative (the Lines engine's drawing, v2, REDESIGN 2.7: client/native/belt_sim/src/belt_lines_draw_native.*),
## headless, CPU evaluator only (the shader twin, belt_lines_v2.gdshaderinc, is not compiled headless):
##
##   godot --headless --audio-driver Dummy --path client -s res://tests/belt_lines_draw_test.gd
##   (add -- --perf for the 2,000-line / 200,000-item numbers)
##
## 1. Packed, sparse, standing, released lines, a curve, an underground's hidden piece, a tier change and a ring:
##    at every whole tick the evaluator's items are exactly the engine's (same uids, line, place), none twice,
##    none missing; the engine stepped one tick at a time or in bursts of 6 (the drawn clock behind it, every tick
##    read back from the undo ring), and with late events the engine rewinds for.
## 2. At fractional clocks a full moving line moves as one: every item the same amount each frame (zero relative
##    motion inside a block), never backwards.
## 3. Records: a full line flowing or standing writes no item record once flowing; a ring writes one per item
##    going round its cut.
## 4. Buffers: one instance an item (a pile's copies extra), the truth log's points the same items; the node
##    (belt_lines_draw.gd) puts them into ItemCards' MultiMeshes; the truth log's v2 branch writes them.
## 5. The shader twin's steps (belt_lines_v2.gdshaderinc v2_item_place, ported line for line below) on gpu_tables()
##    give the CPU evaluator's places (the GLSL itself is not compiled headless).
## Skips (exit 0) when the native library isn't there. Exit 1 on a failure.

const NativeLibrary := preload("res://scripts/native_library.gd")
const BeltLinesDraw := preload("res://scripts/world/belt_lines_draw.gd")
const BeltItems := preload("res://scripts/world/belt_items.gd")
const BeltV2 := preload("res://scripts/world/belt_v2_adapter.gd")
const BeltTruthLog := preload("res://scripts/world/belt_truth_log.gd")
const Probing := preload("res://scripts/debug/probing.gd")
const GAP := 64
const END_DEAD := 0
const END_SINK := 1
const SH_STRAIGHT := 0
const SH_CURVE := 1
const SH_HIDDEN := 2
# BeltSim lane kinds (BeltLinesDrawNative.set_pieces)
const K_STRAIGHT := 1
const K_CURVE := 2
const K_UG_HIDDEN := 4

var fails := 0
var checks := 0


func _init() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_exists("BeltLinesDrawNative"):
		print("belt_lines_draw_test: SKIP (no native library with BeltLinesDrawNative)")
		quit(0)
		return
	_exact_cases()
	_one_block_motion()
	_records_quiet()
	_buffers()
	_late_events()
	_rewind_low()
	_fuzz()
	_late_fuzz(true)
	_late_fuzz(false)
	_hist_keep(true)
	_hist_keep(false)
	_dead_line(true)
	_dead_line(false)
	_node_and_truth_log()
	_gpu_twin()
	_back_hold(true)
	_back_hold(false)
	_ease(true)
	_ease(false)
	_relabel_quiet()
	_frame_skip()
	_frame_skip_held()
	_skip_no_stale()
	_free_with_job_in_flight()
	_index_equal(false)
	_index_equal(true)
	_index_equal(true, true)
	_sweep_first(true)
	_sweep_first(false)
	_frame_nowait(true)
	_frame_nowait(false)
	_defer_setters(true)
	_defer_setters(false)
	_skip_same()
	_attach_idle()
	_first_capture(true)
	_first_capture(false)
	_busy_staged()
	_aabb_hold(true)
	_aabb_hold(false)
	_setters_and_truth_nowait()
	_capture_skip_and_idle()
	_first_capture_and_probes()
	_read_flags_reset()
	_stats_fast_parity()
	_round2_log_periodic_and_ready_strict()
	_draw_snap_parity()
	_draw_snap_lockfree_held()
	_truth_points_last_uploaded()
	_draw_snap_patch_geo_atomic()
	_draw_snap_consolidate_leave()
	_draw_snap_toggle_index_ok()
	_resync_prune()
	_retired_history()
	_warm_history()
	_draw_back_cap()
	_capture_coalesce()
	_follow_clock()
	_follow_clock_subtick()
	_draw_floor()
	_draw_catchup()
	_meta_after_patch(true)
	_meta_after_patch(false)
	_turning_belt_geo_sync()
	_staged_camera_freed()
	var ua := OS.get_cmdline_user_args()
	if ua.has("--perf"):
		_perf(1800, 200)
	if ua.has("--perf-parts"):
		_perf(1800, 0)
		_perf(0, 200)
	print("belt_lines_draw_test: %d checks, %d failures" % [checks, fails])
	print("belt_lines_draw_test: %s" % ("PASS" if fails == 0 else "FAIL"))
	quit(1 if fails > 0 else 0)


func _ok(cond: bool, what: String) -> bool:
	checks += 1
	if not cond:
		fails += 1
		push_error("belt_lines_draw_test: " + what)
		print("FAIL: " + what)
	return cond


# --- building lines --------------------------------------------------------------------------------------

## Pieces [key, length, speed, next, end, shape] chained front first (keys[0] the front piece).
func _chain(keys: Array, lengths: Array, speed: int, end: int, shapes: Array = []) -> PackedInt64Array:
	var p := PackedInt64Array()
	for i in keys.size():
		var nxt: int = -1 if i == 0 else int(keys[i - 1])
		p.append_array([int(keys[i]), int(lengths[i]), speed, nxt, end if i == 0 else END_DEAD,
			int(shapes[i]) if i < shapes.size() else SH_STRAIGHT])
	return p


## Lane metas laid along -x from x0 (the front end at x0), one row per z: a straight piece, a curve (a quarter
## arc's three points) or a hidden underground part, as BeltLinesDrawNative.set_pieces takes them.
func _metas(keys: Array, lengths: Array, x0: float, z: float, kinds: Array = []) -> PackedInt64Array:
	var out := PackedInt64Array()
	var x := x0 * 256.0
	var zz := z * 256.0
	for i in keys.size():
		var k: int = int(kinds[i]) if i < kinds.size() else K_STRAIGHT
		var l: int = lengths[i]
		if k == K_CURVE:
			# a half-circle-ish bulge sideways: front (x, z), middle, back (x - l * 0.6, z) with a bulge
			var r := l / PI
			out.append_array([int(keys[i]), k, l, 8, roundi(x), roundi(zz), roundi(x - r), roundi(zz + r), roundi(x - 2.0 * r), roundi(zz)])
			x -= 2.0 * r
		else:
			out.append_array([int(keys[i]), k, l, 8, roundi(x), roundi(zz), roundi(x - l * 0.5), roundi(zz), roundi(x - l), roundi(zz)])
			x -= l
	return out


## Items at line places as BeltLinesNative.build takes them.
func _items_at(places: Array, uids: Array, keys: Array, lengths: Array, kind := 1, stack := 1) -> PackedInt64Array:
	var out := PackedInt64Array()
	for i in places.size():
		var d: int = places[i]
		var off := 0
		for k in keys.size():
			if d < off + int(lengths[k]):
				out.append_array([int(keys[k]), d - off, int(uids[i]), kind, stack])
				break
			off += int(lengths[k])
	return out


func _packed(first: int, n: int, uid0: int) -> Array:
	var pl := []
	var u := []
	for i in n:
		pl.append(first + i * GAP)
		u.append(uid0 + i)
	return [pl, u]


## A network of the cases: [pieces, items, metas]. Line roots at z rows 0, 2, 4 ... so they never overlap.
func _network() -> Array:
	var pieces := PackedInt64Array()
	var items := PackedInt64Array()
	var metas := PackedInt64Array()
	# A: packed line into a sink (flows, front items leave), with a curve and an underground's hidden part
	var ka := [100, 101, 102, 103, 104]
	var la := [2048, 1024, 512, 1024, 2048]
	pieces.append_array(_chain(ka, la, 8, END_SINK, [SH_STRAIGHT, SH_CURVE, SH_HIDDEN, SH_STRAIGHT, SH_STRAIGHT]))
	var pa := _packed(300, 60, 1000)
	items.append_array(_items_at(pa[0], pa[1], ka, la))
	metas.append_array(_metas(ka, la, 0.0, 0.0, [K_STRAIGHT, K_CURVE, K_UG_HIDDEN, K_STRAIGHT, K_STRAIGHT]))
	# B: sparse line into a dead end: flows, packs up at the front, stands
	var kb := [200, 201, 202]
	var lb := [2048, 2048, 2048]
	pieces.append_array(_chain(kb, lb, 8, END_DEAD))
	var pb := []
	var ub := []
	for i in 30:
		pb.append(200 + i * 150 + (i % 3) * 7)
		ub.append(2000 + i)
	items.append_array(_items_at(pb, ub, kb, lb))
	metas.append_array(_metas(kb, lb, 0.0, 6.0))
	# C: a tier change: a yellow line handing over into a red one
	var kc := [300, 301]
	var lc := [2048, 2048]
	var kc2 := [310, 311]
	pieces.append_array(_chain(kc, lc, 16, END_SINK))
	var pcs := _chain(kc2, lc, 8, END_DEAD)
	pcs[3] = 301  # the yellow line's front runs into the red line's back piece
	pieces.append_array(pcs)
	var pc := _packed(100, 50, 3000)
	items.append_array(_items_at(pc[0], pc[1], kc2, lc))
	metas.append_array(_metas(kc, lc, 0.0, 12.0))
	metas.append_array(_metas(kc2, lc, -16.0, 12.0))
	# D: a ring of one line (four pieces), most of it packed, flowing round its cut
	var kd := [400, 401, 402, 403]
	var ld := [1024, 1024, 1024, 1024]
	for i in 4:
		pieces.append_array([kd[i], ld[i], 8, kd[(i + 3) % 4], END_DEAD, SH_STRAIGHT])
	var pd := _packed(10, 40, 4000)
	items.append_array(_items_at(pd[0], pd[1], kd, ld))
	metas.append_array(_metas(kd, ld, 0.0, 18.0))
	return [pieces, items, metas]


func _engine(net: Array, tick: int) -> RefCounted:
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e.call("set_window", 32)
	e.call("build", net[0], net[1], tick)
	return e


func _draw(e: RefCounted, net: Array) -> RefCounted:
	var d: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	d.call("attach", e)
	d.call("set_pieces", net[2])
	d.call("set_height", 0.1)
	return d


## uid -> [line, place] of every item the engine has now.
func _engine_places(e: RefCounted) -> Dictionary:
	var out := {}
	var n: int = e.call("line_count")
	for li in n:
		var a: PackedInt64Array = e.call("line_items", li)
		for i in range(0, a.size(), 3):
			out[a[i]] = [li, a[i + 1]]
	return out


## uid -> [line, place, x, y, z] the evaluator draws at `t`, and how many rows (to find doubles).
func _drawn(d: RefCounted, t: float) -> Array:
	var a: PackedFloat64Array = d.call("items_at", t, PackedInt64Array())
	var out := {}
	for i in range(0, a.size(), 7):
		out[int(a[i])] = [int(a[i + 1]), a[i + 2], a[i + 3], a[i + 4], a[i + 5], a[i + 6]]
	return [out, a.size() / 7]


func _same(truth: Dictionary, d: RefCounted, t: float, what: String) -> bool:
	var dr: Array = _drawn(d, t)
	var got: Dictionary = dr[0]
	if not _ok(int(dr[1]) == got.size(), "%s: tick %s an item drawn twice (%d rows, %d items)" % [what, t, dr[1], got.size()]):
		return false
	if not _ok(got.size() == truth.size(), "%s: tick %s drawn %d, engine %d" % [what, t, got.size(), truth.size()]):
		return false
	for uid: int in truth:
		var w: Array = truth[uid]
		if not got.has(uid):
			return _ok(false, "%s: tick %s item %d missing" % [what, t, uid])
		var g: Array = got[uid]
		if int(g[0]) != int(w[0]) or absf(float(g[1]) - float(w[1])) > 1e-6:
			return _ok(false, "%s: tick %s item %d at line %d place %s, engine line %d place %d" % [what, t, uid, g[0], g[1], w[0], w[1]])
	return true


# --- 1. exact at whole ticks ---------------------------------------------------------------------------------

func _exact_cases() -> void:
	var net := _network()
	# the truth: an engine stepped one tick at a time, its items kept per tick
	var truth_eng := _engine(net, 0)
	var truth := {}
	truth[0] = _engine_places(truth_eng)
	for t in range(1, 401):
		truth_eng.call("step_to", t)
		truth[t] = _engine_places(truth_eng)
	# a: stepped and captured every tick, checked at the newest tick
	var e := _engine(net, 0)
	var d := _draw(e, net)
	d.call("capture")
	var ok := _same(truth[0], d, 0.0, "every tick")
	for t in range(1, 401):
		e.call("step_to", t)
		d.call("capture")
		if not ok:
			break
		ok = _same(truth[t], d, float(t), "every tick")
	_ok(ok, "every tick: exact at every whole tick")
	# b: stepped in bursts of 6, captured once a burst, every tick of the burst checked (read back from the ring)
	var e2 := _engine(net, 0)
	var d2 := _draw(e2, net)
	d2.call("capture")
	ok = true
	for t in range(6, 401, 6):
		e2.call("step_to", t)
		d2.call("capture")
		for k in range(t - 6, t + 1):
			if ok:
				ok = _same(truth[k], d2, float(k), "bursts of 6")
	_ok(ok, "bursts of 6: exact at every whole tick of each burst")
	var st: Dictionary = d2.call("stats")
	print("  bursts: %s" % st)
	_ok(int(st["quick_paths"]) > 0 and int(st["slow_paths"]) > 0, "both the quick and the slow path were taken")


# --- 2. a full moving line moves as one ------------------------------------------------------------------------

func _one_block_motion() -> void:
	# a packed line into a sink flowing; frames at quarter ticks, the drawn clock 14 ticks behind the engine
	var keys := [10, 11, 12]
	var lens := [4096, 4096, 4096]
	# (a dead end: since belt/v2-adapter an unobserved sink lets its front go, which these cases do not want)
	var pieces := _chain(keys, lens, 8, END_DEAD)
	var p := _packed(2000, 100, 1)
	var net := [pieces, _items_at(p[0], p[1], keys, lens), _metas(keys, lens, 0.0, 0.0)]
	var e := _engine(net, 0)
	var d := _draw(e, net)
	d.call("capture")
	var prev := {}
	var bad_rel := 0
	var bad_back := 0
	var frames := 0
	for f in range(0, 4 * 300):
		var drawn := 20.0 + f * 0.25
		var want := int(ceil(drawn)) + 14
		if int(e.call("tick")) < want:
			e.call("step_to", want)
			d.call("capture")
		var got: Dictionary = _drawn(d, drawn)[0]
		if not prev.is_empty():
			var delta := NAN
			for uid: int in got:
				if not prev.has(uid):
					continue
				var dp: float = float(got[uid][1]) - float(prev[uid][1])
				if dp > 1e-6:
					bad_back += 1
				if is_nan(delta):
					delta = dp
				elif absf(dp - delta) > 1e-6:
					bad_rel += 1
			frames += 1
		prev = got
	_ok(frames > 1000, "one block: frames compared (%d)" % frames)
	_ok(bad_rel == 0, "one block: items of the full line moved by different amounts in a frame (%d)" % bad_rel)
	_ok(bad_back == 0, "one block: items stepped backwards (%d)" % bad_back)
	# stop and go: the line ends dead, packs up, stands; then a second line released by a sink
	var keys2 := [20, 21]
	var lens2 := [4096, 4096]
	var p2 := _packed(500, 80, 500)
	var net2 := [_chain(keys2, lens2, 8, END_DEAD), _items_at(p2[0], p2[1], keys2, lens2), _metas(keys2, lens2, 0.0, 0.0)]
	var e2 := _engine(net2, 0)
	var d2 := _draw(e2, net2)
	d2.call("capture")
	prev = {}
	bad_rel = 0
	bad_back = 0
	for f in range(0, 4 * 200):
		var drawn := 20.0 + f * 0.25
		var want := int(ceil(drawn)) + 14
		if int(e2.call("tick")) < want:
			e2.call("step_to", want)
			d2.call("capture")
		var got: Dictionary = _drawn(d2, drawn)[0]
		if not prev.is_empty():
			var delta := NAN
			for uid: int in got:
				var dp: float = float(got[uid][1]) - float(prev[uid][1])
				if dp > 1e-6:
					bad_back += 1
				if is_nan(delta):
					delta = dp
				elif absf(dp - delta) > 1e-6:
					bad_rel += 1
		prev = got
	_ok(bad_rel == 0, "stop: the full line stopped as one (%d)" % bad_rel)
	_ok(bad_back == 0, "stop: no step backwards (%d)" % bad_back)
	var bl: PackedInt64Array = d2.call("block_of", 500)
	_ok(bl.size() >= 4 and bl[bl.size() - 1] == 0, "stop: the block's last keyframe stands (%s)" % [bl])


# --- 3. records --------------------------------------------------------------------------------------------------

func _records_quiet() -> void:
	# a full line standing, and one flowing into a sink that never runs dry within the window (a long line)
	var keys := [30, 31, 32, 33]
	var lens := [8192, 8192, 8192, 8192]
	var p := _packed(9000, 300, 1)
	var net := [_chain(keys, lens, 8, END_DEAD), _items_at(p[0], p[1], keys, lens), _metas(keys, lens, 0.0, 0.0)]
	var e := _engine(net, 0)
	var d := _draw(e, net)
	d.call("capture")
	for t in range(1, 41):
		e.call("step_to", t)
		d.call("capture")
	var st0: Dictionary = d.call("stats")
	for t in range(41, 241):
		e.call("step_to", t)
		d.call("capture")
	var st1: Dictionary = d.call("stats")
	var rec := int(st1["records_written"]) - int(st0["records_written"])
	var kf := int(st1["keyframes_written"]) - int(st0["keyframes_written"])
	print("  flowing full line, 200 ticks: %d records, %d keyframes" % [rec, kf])
	_ok(rec == 0, "a full line flowing writes no item record (%d in 200 ticks)" % rec)
	_ok(kf <= 1, "a full line flowing writes at most one keyframe (%d)" % kf)
	# ring: one record per item round the cut
	var kd := [400, 401, 402, 403]
	var ld := [1024, 1024, 1024, 1024]
	var pieces := PackedInt64Array()
	for i in 4:
		pieces.append_array([kd[i], ld[i], 8, kd[(i + 3) % 4], END_DEAD, SH_STRAIGHT])
	var pd := _packed(10, 40, 4000)
	var net2 := [pieces, _items_at(pd[0], pd[1], kd, ld), _metas(kd, ld, 0.0, 0.0)]
	var e2 := _engine(net2, 0)
	var d2 := _draw(e2, net2)
	d2.call("capture")
	for t in range(1, 101):
		e2.call("step_to", t)
		d2.call("capture")
	var r0 := int((d2.call("stats") as Dictionary)["records_written"])
	for t in range(101, 901):
		e2.call("step_to", t)
		d2.call("capture")
	var r1 := int((d2.call("stats") as Dictionary)["records_written"])
	# 800 ticks at 8 a tick: each of the 40 items goes 6,400 round a 4,096 ring: ~62 crossings of the cut, one record each
	print("  ring, 800 ticks: %d records" % (r1 - r0))
	_ok(r1 - r0 >= 50 and r1 - r0 <= 75, "a ring writes one record an item crossing its cut (%d, ~62)" % (r1 - r0))


# --- 4. buffers ----------------------------------------------------------------------------------------------------

func _buffers() -> void:
	var keys := [50, 51]
	var lens := [4096, 4096]
	var p := _packed(100, 40, 1)
	var its := _items_at(p[0], p[1], keys, lens, 7, 1)
	var p2 := _packed(2900, 10, 500)
	its.append_array(_items_at(p2[0], p2[1], keys, lens, 9, 3))
	# (a dead end: since belt/v2-adapter an unobserved sink lets its front go, which these cases do not want)
	var net := [_chain(keys, lens, 8, END_DEAD), its, _metas(keys, lens, 0.0, 0.0)]
	var e := _engine(net, 0)
	var d := _draw(e, net)
	d.call("set_kind", 9, 1, 0.05, 0.1)
	d.call("capture")
	e.call("step_to", 30)
	d.call("capture")
	var changed: Array = d.call("frame", PackedInt64Array(), 20.5)
	var n7 := 0
	var n9 := 0
	for c: Array in changed:
		if int(c[0]) == 7:
			n7 = int(c[1])
			_ok((d.call("buf", 7) as PackedFloat32Array).size() == int(c[2]) * 16, "buffer size = cap x 16")
		elif int(c[0]) == 9:
			n9 = int(c[1])
	_ok(n7 == 40, "kind 7: one instance an item (%d)" % n7)
	_ok(n9 == 30, "kind 9: three instances a stack-of-3 item (%d)" % n9)
	var tp: Array = d.call("truth_points", PackedFloat32Array())
	var pts := 0
	for k: Array in tp:
		pts += (k[1] as PackedInt32Array).size() / 2
	_ok(pts == 50, "truth points: one an item, no pile copies (%d)" % pts)
	# the window: only line 0 drawn
	changed = d.call("frame", PackedInt64Array([5]), 21.0)
	var shown := 0
	for c: Array in changed:
		shown += int(c[1])
	_ok(shown == 0, "lines outside the window are not drawn (%d)" % shown)
	# the GPU twin's tables come out
	var g: Dictionary = d.call("gpu_tables", 21.0)
	_ok(g.has("blocks") and g.has("items") and (g["pieces"] as PackedFloat32Array).size() == 8, "gpu tables")


# --- late events: the engine rewinds, the drawing follows -------------------------------------------------------------

func _late_events() -> void:
	var net := _network()
	var truth_eng := _engine(net, 0)
	var e := _engine(net, 0)
	var d := _draw(e, net)
	d.call("capture")
	var truth := {}
	truth[0] = _engine_places(truth_eng)
	var ok := true
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	for t in range(1, 301):
		# a take from the packed line, the truth told on time, the drawn engine 5 ticks late
		if t % 37 == 0:
			var uid := 1000 + (t / 37)
			truth_eng.call("take", t, uid, 100)
			e.call("step_to", t + 4)
			d.call("capture")
			e.call("take", t, uid, 100)
		truth_eng.call("step_to", t)
		truth[t] = _engine_places(truth_eng)
		if int(e.call("tick")) < t:
			e.call("step_to", t)
		d.call("capture")
		if ok and t > 10:
			# what is drawn 8 ticks behind is what the game had then
			ok = _same(truth[t - 8], d, float(t - 8), "late events")
	_ok(ok, "late events: the drawing follows the engine's rewinds")
	var st: Dictionary = d.call("stats")
	_ok(int(st["rewinds_seen"]) > 0, "late events: rewinds seen (%d)" % int(st["rewinds_seen"]))


## (round 7, --belt-v2-yield-resync) Two late takes in one step back 4 and then 3 ticks (7 in all, the lowest tick 46):
## the capture re-lays from 46, not from 50 - 7 = 43 (off, round 6), and draws what the engine has either way.
func _rewind_low() -> void:
	for on in [true, false]:
		var net := _network()
		var truth_eng := _engine(net, 0)
		var e := _engine(net, 0)
		var d := _draw(e, net)
		d.call("set_yield_resync", on)
		d.call("set_resync_touched", false)  # (round 7's resync: from the rewind's low tick, or the summed rewinds)
		truth_eng.call("take", 47, 1030, 100)
		truth_eng.call("take", 48, 1031, 100)
		var truth := {}
		for t in range(1, 51):
			truth_eng.call("step_to", t)
			truth[t] = _engine_places(truth_eng)
		for t in range(1, 51):
			e.call("step_to", t)
			d.call("capture")
		e.call("take", 47, 1030, 100)
		e.call("take", 48, 1031, 100)
		d.call("capture")
		var st: Dictionary = d.call("stats")
		var from := int(st.get("last_resync_from", -1))
		_ok(from == (46 if on else 43), "rewind low (yield-resync %s): resync from %d (want %d)" % [on, from, 46 if on else 43])
		var same := true
		for t in [40, 46, 47, 48, 49, 50]:
			same = same and _same(truth[t], d, float(t), "rewind low %s t %d" % [on, t])
		_ok(same, "rewind low (yield-resync %s): drawn as the engine before and after the late takes" % on)


# --- the node and the truth log -----------------------------------------------------------------------------------

func _node_and_truth_log() -> void:
	var keys := [60, 61]
	var lens := [4096, 4096]
	var p := _packed(100, 30, 1)
	var net := [_chain(keys, lens, 8, END_SINK), _items_at(p[0], p[1], keys, lens, 3, 1), _metas(keys, lens, 2.0, 5.0)]
	var e := _engine(net, 0)
	var node: Node3D = BeltLinesDraw.new()
	node.mode = "cpu"
	root.add_child(node)
	_ok(node.call("available"), "node: native drawing available")
	node.call("attach", e)
	node.call("set_pieces", net[2])
	node.call("set_height", 0.2)
	node.call("frame", PackedInt64Array(), 0.0, null)  # (the tables start at the engine's tick 0)
	e.call("step_to", 20)
	node.call("frame", PackedInt64Array(), 6.5, null)
	var cards: Node = node.get_node("Cards")
	var mmi: MultiMeshInstance3D = cards.get("_kinds").get(3)
	_ok(mmi != null and mmi.multimesh.instance_count == 256, "node: ItemCards got kind 3's buffer (%s)" % [mmi.multimesh.instance_count if mmi != null else -1])
	var buf: PackedFloat32Array = mmi.multimesh.buffer if mmi != null else PackedFloat32Array()
	var placed := 0
	for i in 30:
		if buf.size() >= (i + 1) * 16 and buf[i * 16 + 5] == 1.0:
			placed += 1
	_ok(placed == 30, "node: 30 instances placed in the MultiMesh (%d)" % placed)
	_ok(buf.size() >= 16 and is_equal_approx(buf[7], 0.2 + float(cards.call("lift", 3).y)), "node: items at the given height")
	# the truth log's v2 branch
	var path := OS.get_user_data_dir().path_join("belt_lines_draw_test_truth.jsonl")
	var log: RefCounted = BeltTruthLog.new(path, "", "")
	log.set("v2_draw", node)
	log.call("frame", 6.5, 6.5, Vector4(-1e5, -1e5, 1e5, 1e5), AABB(), null, null)
	log.call("close")
	var f := FileAccess.open(path, FileAccess.READ)
	var v2_n := -1
	var k_n := 0
	while f != null and not f.eof_reached():
		var line := f.get_line()
		if line.strip_edges() == "":
			continue
		var d: Variant = JSON.parse_string(line)
		if d is Dictionary and (d as Dictionary).has("v2"):
			v2_n = int(d["v2"])
			for k: Array in d["k"]:
				k_n += (k[3] as Array).size() / 2
	_ok(v2_n == 30 and k_n == 30, "truth log: the v2 drawing's 30 items written (v2 %d, k %d)" % [v2_n, k_n])
	node.call("clear")
	node.queue_free()
	DirAccess.remove_absolute(path)


# --- the shader twin, its steps in GDScript ---------------------------------------------------------------------

func _tx(a: PackedFloat32Array, i: int) -> Vector4:
	return Vector4(a[i * 4], a[i * 4 + 1], a[i * 4 + 2], a[i * 4 + 3]) if i * 4 + 3 < a.size() else Vector4()


func _g_block_place(bl: PackedFloat32Array, b: int, t: float) -> float:
	var o := b * 16
	var n := int(bl[o + 1] + 0.5)
	var i := 0
	for k in range(1, 4):
		if k < n and bl[o + 4 + k * 3] <= t:
			i = k
	var kt := bl[o + 4 + i * 3]
	var kp := bl[o + 5 + i * 3]
	var kv := bl[o + 6 + i * 3]
	return kp if t <= kt else kp + kv * (t - kt)


func _g_point(g: Dictionary, line: int, d: float) -> Vector4:
	var L := _tx(g["lines"], line)
	var lo := 0
	var hi := int(L.y + 0.5) - 1
	var first := int(L.x + 0.5)
	var best := 0
	while lo <= hi:
		var m := (lo + hi) / 2
		if _tx(g["pieces"], first + m).x <= floorf(d):
			best = m
			lo = m + 1
		else:
			hi = m - 1
	var P := _tx(g["pieces"], first + best)
	var hidden := P.w >= 1023.5
	var n := int(P.w + 0.5) - (1024 if hidden else 0)
	if n < 2:
		return Vector4(-d / 256.0, 0.0, float(line), 1.0)
	var f := clampf((d - P.x) / maxf(P.y, 1.0), 0.0, 1.0)
	var sv := f * float(n - 1)
	var i := mini(int(sv), n - 2)
	var p0 := int(P.z + 0.5) + i
	var a := _tx(g["points"], p0)
	var b := _tx(g["points"], p0 + 1)
	var w := sv - float(i)
	return Vector4(lerpf(a.x, b.x, w), lerpf(a.y, b.y, w), lerpf(a.z, b.z, w), 0.0 if hidden else 1.0)


func _g_item(g: Dictionary, rows: PackedFloat32Array, inst: int, clock: float) -> Vector4:
	var bl: PackedFloat32Array = g["blocks"]
	var r0 := _tx(rows, inst * 2)
	var r1 := _tx(rows, inst * 2 + 1)
	var t0 := floorf(clock)
	var f := clock - t0
	var e0 := Vector2(r0.z, r0.w) if t0 >= r1.x else Vector2(r0.x, r0.y)
	var e1 := Vector2(r0.z, r0.w) if t0 + 1.0 >= r1.x else Vector2(r0.x, r0.y)
	if e0.x < -0.5:
		return Vector4()
	var b0 := int(e0.x + 0.5)
	var line0 := int(bl[b0 * 16] + 0.5)
	var p0 := _g_block_place(bl, b0, t0) + e0.y
	if f > 0.0 and e1.x > -0.5:
		var b1 := int(e1.x + 0.5)
		var line1 := int(bl[b1 * 16] + 0.5)
		var p1 := _g_block_place(bl, b1, t0 + 1.0) + e1.y
		# (--belt-blend-limit) 40 on the yellow lines, 48 on the red one, which has no step between the two
		if line1 == line0 and absf(p1 - p0) <= 40.0:
			return _g_point(g, line0, p0 + (p1 - p0) * f)
		if line1 == line0 and absf(p1 - p0) <= 128.0:
			return _g_point(g, line0, p0)
		var a := _g_point(g, line0, p0)
		var b := _g_point(g, line1, p1)
		# (v2-rebuild-frame, --belt-v2-draw-jump 0.5 + --belt-v2-jump-hold=on default) farther apart: hold t0
		var far := 40.0 / 256.0 if line1 == line0 else 0.5
		if Vector2(b.x - a.x, b.z - a.z).length_squared() > far * far:
			return a
		return Vector4(lerpf(a.x, b.x, f), lerpf(a.y, b.y, f), lerpf(a.z, b.z, f), maxf(a.w, b.w))
	return _g_point(g, line0, p0)


func _gpu_twin() -> void:
	var net := _network()
	var e := _engine(net, 0)
	var d := _draw(e, net)
	d.call("set_height", 0.0)
	d.call("capture")
	var bad := 0
	var compared := 0
	for t in range(6, 241, 6):
		e.call("step_to", t)
		d.call("capture")
		for clock: float in [float(t), float(t) - 0.5, float(t) - 3.25]:
			var want: Dictionary = _drawn(d, clock)[0]
			var g: Dictionary = d.call("gpu_tables", clock)
			var c: float = float(clock) - float(g["base"])
			var items: Dictionary = g["items"]
			for key: int in items:
				var rows: PackedFloat32Array = items[key]
				for inst in rows.size() / 8:
					if rows[inst * 8 + 5] > 0.5:
						continue  # (a pile's copy)
					var uid := int(rows[inst * 8 + 6])
					if not want.has(uid):
						continue
					var w: Array = want[uid]
					var got := _g_item(g, rows, inst, c)
					compared += 1
					if absf(got.x - float(w[2])) > 1e-3 or absf(got.z - float(w[4])) > 1e-3:
						bad += 1
	_ok(compared > 1000, "shader twin: items compared (%d)" % compared)
	_ok(bad == 0, "shader twin's steps place items as the CPU evaluator (%d of %d off)" % [bad, compared])


# --- fuzz: random puts and takes, bursts of random length -------------------------------------------------------------

func _fuzz() -> void:
	var net := _network()
	var rng := RandomNumberGenerator.new()
	rng.seed = 12345
	# the events, decided up front: [tick, kind (0 put, 1 take, 2 take by the rule), piece, pos, uid]
	var evs := []
	var next_uid := 90000
	var pieces := [100, 101, 103, 104, 200, 201, 202, 300, 301, 310, 311, 400, 401, 402, 403]
	for t in range(2, 600):
		if rng.randf() < 0.35:
			var k := rng.randi_range(0, 2)
			var pc: int = pieces[rng.randi_range(0, pieces.size() - 1)]
			if k == 0:
				evs.append([t, 0, pc, rng.randi_range(0, 1000), next_uid])
				next_uid += 1
			elif k == 1:
				evs.append([t, 1, pc, 0, rng.randi_range(1000, 4040)])
			else:
				evs.append([t, 2, pc, 0, 0])
	var truth_eng := _engine(net, 0)
	var e := _engine(net, 0)
	var d := _draw(e, net)
	d.call("capture")
	var truth := {0: _engine_places(truth_eng)}
	for ev: Array in evs:
		for eng: RefCounted in [truth_eng, e]:
			if int(ev[1]) == 0:
				eng.call("put", int(ev[0]), int(ev[2]), int(ev[3]), int(ev[4]), 1, 1)
			elif int(ev[1]) == 1:
				eng.call("take", int(ev[0]), int(ev[4]), int(ev[2]))
			else:
				eng.call("take_rule", int(ev[0]), int(ev[2]))
	for t in range(1, 601):
		truth_eng.call("step_to", t)
		truth[t] = _engine_places(truth_eng)
	var ok := true
	var t := 0
	while t < 600 and ok:
		var burst := rng.randi_range(1, 8)
		var to := mini(t + burst, 600)
		e.call("step_to", to)
		d.call("capture")
		for k in range(t, to + 1):
			if ok:
				ok = _same(truth[k], d, float(k), "fuzz")
		t = to
	_ok(ok, "fuzz: puts and takes, bursts of 1-8 ticks: exact at every whole tick")
	var st: Dictionary = d.call("stats")
	print("  fuzz: %d events, %s" % [evs.size(), st])


## (--belt-v2-resync=touched) Events learnt late, as the wire's: each arrives some ticks after its own tick (the engine
## rewinds and replays), with rewinds that change nothing between them; the drawing must be the engine's at every whole
## tick, laying again only the touched lines (on) or every line (off, round 7).
func _late_fuzz(touched: bool) -> void:
	var net := _network()
	var rng := RandomNumberGenerator.new()
	rng.seed = 777
	var evs := []
	var next_uid := 95000
	var pieces := [100, 101, 103, 104, 200, 201, 202, 300, 301, 310, 311, 400, 401, 402, 403]
	for t in range(4, 600):
		if rng.randf() < 0.12:
			var k := rng.randi_range(0, 2)
			var pc: int = pieces[rng.randi_range(0, pieces.size() - 1)]
			var late := rng.randi_range(1, 20)
			if k == 0:
				evs.append([t, 0, pc, rng.randi_range(0, 1000), next_uid, late])
				next_uid += 1
			elif k == 1:
				evs.append([t, 1, pc, 0, rng.randi_range(1000, 4040), late])
			else:
				evs.append([t, 2, pc, 0, 0, late])
	var truth_eng := _engine(net, 0)
	var e := _engine(net, 0)
	var d := _draw(e, net)
	d.call("set_resync_touched", touched)
	d.call("capture")
	var send := func(eng: RefCounted, ev: Array) -> void:
		if int(ev[1]) == 0:
			eng.call("put", int(ev[0]), int(ev[2]), int(ev[3]), int(ev[4]), 1, 1)
		elif int(ev[1]) == 1:
			eng.call("take", int(ev[0]), int(ev[4]), int(ev[2]))
		else:
			eng.call("take_rule", int(ev[0]), int(ev[2]))
	for ev: Array in evs:
		send.call(truth_eng, ev)
	var truth := {0: _engine_places(truth_eng)}
	for t in range(1, 601):
		truth_eng.call("step_to", t)
		truth[t] = _engine_places(truth_eng)
	var ok := true
	var t := 0
	var sent := 0
	var checked := 0
	while t < 600 and ok:
		var to := mini(t + rng.randi_range(1, 6), 600)
		e.call("step_to", to)
		# some updates go back first (a read older than the engine) and queue their events while rewound, as observe
		# does; the others queue them at the engine's tick, older ones through the rewind window
		var back := rng.randf() < 0.3 and to > 8
		if back:
			e.call("rewind", rng.randi_range(1, 6))
		for ev: Array in evs:
			if int(ev[0]) + int(ev[5]) <= to and int(ev[0]) + int(ev[5]) > t:
				send.call(e, ev)
				sent += 1
		if back:
			e.call("step_to", to)
		d.call("capture")
		# (a tick is final once every event of it has arrived: 20 ticks at most)
		for k in range(checked + 1, to - 20 + 1):
			if ok:
				ok = _same(truth[k], d, float(k), "late fuzz (touched %s)" % touched)
		checked = maxi(checked, to - 20)
		t = to
	var st: Dictionary = d.call("stats")
	_ok(ok, "late fuzz (resync touched %s): %d late events, exact at every whole tick" % [touched, sent])
	if touched:
		_ok(int(st.get("rewinds_unchanged", 0)) > 0, "late fuzz: rewinds that changed nothing laid nothing again (%d)" % int(st.get("rewinds_unchanged", 0)))
	print("  late fuzz (touched %s): partial %s, lines %s, unchanged %s, resyncs %s" % [touched, st.get("resyncs_partial"),
		st.get("resync_lines"), st.get("rewinds_unchanged"), st.get("resyncs")])


## (--belt-v2-hist-keep) An item's CPU history holds 12 entries; one that changes draw block every tick or two (an item at a joint
## the engine keeps correcting, as on the owner's bus: line 497's last place and line 257's first) fills it within a few ticks,
## and the oldest entry (the one the drawn clock, 12+ ticks behind the engine, still reads) used to be the one dropped: the
## item the engine had was drawn nowhere until the clock reached its first entry (about a second). on: the second-oldest
## goes instead, the item stays where it was drawn; off: it vanishes (the test shows the fault is real).
func _hist_keep(on: bool) -> void:
	var net := _network()
	var e := _engine(net, 0)
	var d := _draw(e, net)
	d.call("set_hist_keep", on)
	d.call("capture")
	e.call("step_to", 40)
	d.call("capture")
	var uid := 1000 + 10
	var before: Dictionary = _drawn(d, 30.0)[0]
	_ok(before.has(uid), "hist keep (%s): the item is drawn at tick 30 before its entries churn" % on)
	for k in 14:
		d.call("debug_push_entry", uid, 41 + k, 8 * (k + 1))
	var after: Dictionary = _drawn(d, 30.0)[0]
	var st: Dictionary = d.call("stats")
	if on:
		_ok(after.has(uid), "hist keep on: the item is still drawn at tick 30 after 14 newer entries (%d histories merged)" % int(st.get("hist_merged", 0)))
		_ok(int(st.get("hist_merged", 0)) > 0, "hist keep on: histories merged")
	else:
		_ok(not after.has(uid), "hist keep off: the oldest entry was dropped and the item is drawn nowhere at tick 30 (the old fault)")

## (--belt-v2-dead-line) An item whose history entry at the drawn tick is on a line the engine no longer has (a restitch took
## it; the clock still reads before the restitch) was drawn nowhere (at x = -place/256, z = line); hold: the next entry
## stands in. The hook gives the item a dead-line entry from tick 20 and its old block again from tick 35.
func _dead_line(on: bool) -> void:
	var net := _network()
	var e := _engine(net, 0)
	var d := _draw(e, net)
	d.call("set_dead_hold", on)
	d.call("capture")
	e.call("step_to", 40)
	d.call("capture")
	var uid := 1000 + 10
	_ok(bool(d.call("debug_dead_entry", uid, 20, 35)), "dead line (%s): the hook found the item" % on)
	var got: Dictionary = _drawn(d, 28.0)[0]
	if on:
		_ok(got.has(uid), "dead line hold: the item is drawn at tick 28 on the entry after the dead line's")
	else:
		_ok(not got.has(uid), "dead line old: the item on a dead line is drawn nowhere at tick 28 (the old fault)")
	d.call("set_dead_hold", true)

# --- perf ------------------------------------------------------------------------------------------------------------

func _perf(n_rings: int, n_dead: int) -> void:
	# 2,000 lines, 200,000 items: 1,800 rings flowing (mostly packed, a gap left), 200 lines into dead ends
	var pieces := PackedInt64Array()
	var items := PackedInt64Array()
	var uid := 1
	for r in n_rings:
		var base := 100000 + r * 10
		var ks := []
		for i in 4:
			ks.append(base + i)
		var ls := [2048, 2048, 2048, 2048]  # 32 tiles round, 100 items packed + a gap
		for i in 4:
			pieces.append_array([ks[i], ls[i], 8, ks[(i + 3) % 4], END_DEAD, SH_STRAIGHT])
		var pp := _packed(5, 100, uid)
		items.append_array(_items_at(pp[0], pp[1], ks, ls))
		uid += 100
	for r in n_dead:
		var base := 900000 + r * 10
		var ks := [base, base + 1, base + 2, base + 3]
		var ls := [4096, 4096, 4096, 4096]
		pieces.append_array(_chain(ks, ls, 8, END_DEAD))
		var pl := []
		var uu := []
		for i in 100:
			pl.append(1000 + i * 120)
			uu.append(uid + i)
		items.append_array(_items_at(pl, uu, ks, ls))
		uid += 100
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e.call("set_window", 32)
	e.call("build", pieces, items, 0)
	var d: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	d.call("attach", e)
	d.call("capture")
	# warm up 60 ticks (the dead-end lines pack up), then 300 ticks in bursts of 6, a frame each tick
	for t in range(1, 61):
		e.call("step_to", t)
		d.call("capture")
	d.call("reset_stats")
	var eng_us := 0.0
	var frame_us := 0
	var frames := 0
	var lines := PackedInt64Array()
	for t in range(66, 366, 6):
		eng_us += float(e.call("step_timed", 6))
		d.call("capture")
		for k in 6:
			var t0 := Time.get_ticks_usec()
			d.call("frame", lines, float(t - 14 + k))
			frame_us += Time.get_ticks_usec() - t0
			frames += 1
	var st: Dictionary = d.call("stats")
	var ticks := 300.0
	var n_items := (n_rings + n_dead) * 100
	print("  perf: %d rings + %d dead-end lines, %d items drawn" % [n_rings, n_dead, int(st["items_drawn"])])
	print("  perf: item records written %.1f a tick (%.3f%% of items), keyframes %.1f a tick" % [
		float(st["records_written"]) / ticks, 100.0 * float(st["records_written"]) / ticks / n_items, float(st["keyframes_written"]) / ticks])
	print("  perf: capture %.0f us a tick, engine step %.0f us a tick, frame (evaluate + buffers) %.0f us a frame (%.0f us in the evaluator)" % [
		float(st["capture_us"]) / ticks, eng_us / ticks, float(frame_us) / frames, float(st["eval_us"]) / frames])
	print("  perf: quick paths %d, slow paths %d (why: %s)" % [int(st["quick_paths"]), int(st["slow_paths"]), st["quick_fail"]])
	_ok(int(st["items_drawn"]) == n_items, "perf: every item drawn")

## (round 9, --belt-v2-draw-back=hold) A correction that puts a moving item 48 behind where it was drawn: held where it
## was drawn till the line catches it up (never more than 2/256 tile back a tick); off (round 8): drawn 48 back over one tick.
func _back_hold(on: bool) -> void:
	var keys := [9101, 9102, 9103, 9104]
	var lengths := [256, 256, 256, 256]
	var pieces := _chain(keys, lengths, 8, END_DEAD)
	var it := _items_at([700], [77], keys, lengths)
	var metas := _metas(keys, lengths, 0.0, 40.0)
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e.call("set_window", 32)
	e.call("build", pieces, it, 0)
	var d: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	_ok(str(d.call("get_smooth_mode")) == "strict" and float(d.call("get_back_cap")) <= 16.0,
		"back hold default: smooth_mode=strict (got %s) back_cap<=16 (got %.1f)" % [str(d.call("get_smooth_mode")), float(d.call("get_back_cap"))])
	d.call("set_smooth_mode", "legacy")
	d.call("attach", e)
	d.call("set_pieces", metas)
	d.call("set_height", 0.1)
	d.call("set_back_hold", on)
	d.call("capture")
	var last := -1.0
	var worst_back := 0.0
	var at_put := -1.0
	for t in range(1, 41):
		e.call("step_to", t)
		if t == 20:
			var li: int = e.call("line_of", 9101)
			var a: PackedInt64Array = e.call("line_items", li)
			var place := int(a[1]) + 48
			e.call("take", t, 77, 9101)
			e.call("put", t, keys[place / 256], place % 256, 77, 1, 1)
		d.call("capture")
		for f in 4:
			var clock := float(t - 1) + float(f) / 4.0
			d.call("frame", PackedInt64Array(), clock)
			var dr: Array = _drawn(d, clock)
			var got: Dictionary = dr[0]
			if not got.has(77):
				continue
			var pl := float((got[77] as Array)[1])
			if last >= 0.0:
				worst_back = maxf(worst_back, pl - last)
			last = pl
	if on:
		_ok(worst_back <= 2.0 / 4.0 + 1e-6, "back hold: never drawn back over 2/256 a tick (worst %.2f a frame)" % worst_back)
		for sm_name: String in ["strict", "off"]:
			for jump_sz: int in [12, 48]:
				var esm: RefCounted = ClassDB.instantiate("BeltLinesNative")
				esm.call("set_window", 32)
				esm.call("build", pieces, _items_at([700], [78], keys, lengths), 0)
				var dsm: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
				dsm.call("set_smooth_mode", sm_name)
				dsm.call("attach", esm)
				dsm.call("set_pieces", metas)
				dsm.call("set_height", 0.1)
				dsm.call("capture")
				var last_sm := -1.0
				var wb_sm := 0.0
				for tk in range(1, 30):
					esm.call("step_to", tk)
					if tk == 20:
						var li2: int = esm.call("line_of", 9101)
						var a2: PackedInt64Array = esm.call("line_items", li2)
						var np2 := int(a2[1]) + jump_sz
						esm.call("take", tk, 78, 9101)
						esm.call("put", tk, keys[np2 / 256], np2 % 256, 78, 1, 1)
					dsm.call("capture")
					for f2 in 4:
						var clk2 := float(tk - 1) + float(f2) / 4.0
						dsm.call("frame", PackedInt64Array(), clk2)
						var dr2: Array = _drawn(dsm, clk2)
						var g2: Dictionary = dr2[0]
						if g2.has(78):
							var pl2 := float((g2[78] as Array)[1])
							if last_sm >= 0.0:
								wb_sm = maxf(wb_sm, pl2 - last_sm)
							last_sm = pl2
				var st_sm: Dictionary = dsm.call("stats")
				if sm_name == "strict" and jump_sz == 12:
					_ok(wb_sm <= 2.0 / 4.0 + 1e-6 and int(st_sm.get("back_held", 0)) > 0,
						"back hold strict (+12 <= 16): holds cleanly (worst=%.2f)" % wb_sm)
				elif sm_name == "strict" and jump_sz == 48:
					_ok(wb_sm >= 8.0, "back hold strict (+48 > 16): rejects large hold (worst=%.2f)" % wb_sm)
				elif sm_name == "off" and jump_sz == 12:
					_ok(int(st_sm.get("back_held", 0)) == 0 and wb_sm >= 0.9,
						"back hold off (+12): bypasses smoothing completely (held=%d worst=%.2f)" % [int(st_sm.get("back_held", 0)), wb_sm])
				elif sm_name == "off" and jump_sz == 48:
					_ok(int(st_sm.get("back_held", 0)) == 0 and wb_sm >= 8.0,
						"back hold off (+48): bypasses smoothing completely (held=%d worst=%.2f)" % [int(st_sm.get("back_held", 0)), wb_sm])
	else:
		_ok(worst_back >= 8.0, "back hold off: the correction drawn as a step back (%.2f a frame)" % worst_back)

## (M2 plan 2.8, P6, --belt-v2-ease) A correction that puts a moving item 48 AHEAD of where it was drawn: caught up at
## no more than twice the line's step (8/256 a tick) at quarter-tick frames, never backward; off: the jump.
func _ease(on: bool) -> void:
	var keys := [9301, 9302, 9303, 9304]
	var lengths := [256, 256, 256, 256]
	var pieces := _chain(keys, lengths, 8, END_DEAD)
	var it := _items_at([700], [77], keys, lengths)
	var metas := _metas(keys, lengths, 0.0, 40.0)
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e.call("set_window", 32)
	e.call("build", pieces, it, 0)
	var d: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	d.call("attach", e)
	d.call("set_smooth_mode", "legacy")
	d.call("set_pieces", metas)
	d.call("set_height", 0.1)
	d.call("set_back_hold", true)
	d.call("set_ease", on)
	d.call("capture")
	var last := -1.0
	var worst_fwd := 0.0
	var worst_back := 0.0
	var caught := -1
	for t in range(1, 41):
		e.call("step_to", t)
		if t == 20:
			var li: int = e.call("line_of", 9301)
			var a: PackedInt64Array = e.call("line_items", li)
			var place := int(a[1]) - 48
			e.call("take", t, 77, 9301)
			e.call("put", t, keys[place / 256], place % 256, 77, 1, 1)
		d.call("capture")
		for f in 4:
			var clock := float(t - 1) + float(f) / 4.0
			d.call("frame", PackedInt64Array(), clock)
			var dr: Array = _drawn(d, clock)
			var got: Dictionary = dr[0]
			if not got.has(77):
				continue
			var pl := float((got[77] as Array)[1])
			if last >= 0.0:
				worst_fwd = maxf(worst_fwd, last - pl)
				worst_back = maxf(worst_back, pl - last)
			last = pl
	var st: Dictionary = d.call("stats")
	_ok(worst_back <= 1e-6, "ease %s: never drawn backward (worst %.2f a frame)" % [str(on), worst_back])
	if on:
		# (the line's step 8 a tick: 2 a frame by itself, at most 2 x 8 / 4 = 4 a frame while catching up)
		_ok(worst_fwd <= 4.0 + 1e-6, "ease on: a correction 48 ahead caught up at twice the step at most (worst %.2f a frame)" % worst_fwd)
		_ok(int(st.get("eased", 0)) > 0, "ease on: frames eased (%d)" % int(st.get("eased", 0)))
		for sm_e: String in ["strict", "off"]:
			for fwd_sz: int in [24, 48]:
				var ee: RefCounted = ClassDB.instantiate("BeltLinesNative")
				ee.call("set_window", 32)
				ee.call("build", pieces, _items_at([700], [79], keys, lengths), 0)
				var de: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
				de.call("set_smooth_mode", sm_e)
				de.call("attach", ee)
				de.call("set_pieces", metas)
				de.call("set_height", 0.1)
				de.call("capture")
				var le := -1.0
				var wfe := 0.0
				for tk in range(1, 30):
					ee.call("step_to", tk)
					if tk == 20:
						var lie: int = ee.call("line_of", 9301)
						var ae: PackedInt64Array = ee.call("line_items", lie)
						var npe := int(ae[1]) - fwd_sz
						ee.call("take", tk, 79, 9301)
						ee.call("put", tk, keys[npe / 256], npe % 256, 79, 1, 1)
					de.call("capture")
					for f2 in 4:
						var clke := float(tk - 1) + float(f2) / 4.0
						de.call("frame", PackedInt64Array(), clke)
						var dre: Array = _drawn(de, clke)
						var ge: Dictionary = dre[0]
						if ge.has(79):
							var ple := float((ge[79] as Array)[1])
							if le >= 0.0:
								wfe = maxf(wfe, le - ple)
							le = ple
				var ste: Dictionary = de.call("stats")
				if sm_e == "strict" and fwd_sz == 24:
					_ok(wfe <= 4.0 + 1e-6 and int(ste.get("eased", 0)) > 0,
						"ease strict (-24 <= 32): sub-step eased (worst=%.2f)" % wfe)
				elif sm_e == "strict" and fwd_sz == 48:
					_ok(int(ste.get("ease_snaps", 0)) > 0 and wfe >= 10.0,
						"ease strict (-48 > 32, subtick): snaps cleanly once lag > 32 (snaps=%d eased=%d worst=%.2f)" % [int(ste.get("ease_snaps", 0)), int(ste.get("eased", 0)), wfe])
				elif sm_e == "off" and fwd_sz == 24:
					_ok(int(ste.get("eased", 0)) == 0 and wfe >= 6.0,
						"ease off (-24): bypasses ease (eased=%d worst=%.2f)" % [int(ste.get("eased", 0)), wfe])
		# Discrete full-tick -48 forward jump under strict must bypass easing on frame 1 (48 > 32).
		var ee_full: RefCounted = ClassDB.instantiate("BeltLinesNative")
		ee_full.call("set_window", 32)
		ee_full.call("build", pieces, _items_at([700], [80], keys, lengths), 0)
		var de_full: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
		de_full.call("set_smooth_mode", "strict")
		de_full.call("attach", ee_full)
		de_full.call("set_pieces", metas)
		de_full.call("set_height", 0.1)
		de_full.call("capture")
		var le_full := -1.0
		var wfe_full := 0.0
		for tk in range(1, 25):
			ee_full.call("step_to", tk)
			if tk == 20:
				var lie_f: int = ee_full.call("line_of", 9301)
				var ae_f: PackedInt64Array = ee_full.call("line_items", lie_f)
				var npe_f := int(ae_f[1]) - 48
				ee_full.call("take", tk, 80, 9301)
				ee_full.call("put", tk, keys[npe_f / 256], npe_f % 256, 80, 1, 1)
			de_full.call("capture")
			var clk_f := float(tk)
			de_full.call("frame", PackedInt64Array(), clk_f)
			var dre_f: Array = _drawn(de_full, clk_f)
			var ge_f: Dictionary = dre_f[0]
			if ge_f.has(80):
				var ple_f := float((ge_f[80] as Array)[1])
				if le_full >= 0.0:
					wfe_full = maxf(wfe_full, le_full - ple_f)
				le_full = ple_f
		var ste_full: Dictionary = de_full.call("stats")
		_ok(int(ste_full.get("eased", 0)) == 0 and wfe_full >= 48.0,
			"ease strict (-48 > 32, full-tick): skips ease on frame 1 (eased=%d worst=%.2f)" % [int(ste_full.get("eased", 0)), wfe_full])
	else:
		_ok(worst_fwd >= 10.0, "ease off: the correction drawn as a jump (%.2f a frame)" % worst_fwd)
		_ok(int(st.get("eased", 0)) == 0, "ease off: nothing eased")


## (M2 plan 2.8, D2) Two items whose ids the engine swapped: the drawing swaps the two records' ids and writes nothing,
## no item record and no keyframe; the places drawn stay, the ids at them change.
func _relabel_quiet() -> void:
	var keys := [9401, 9402, 9403, 9404]
	var lengths := [256, 256, 256, 256]
	var pieces := _chain(keys, lengths, 8, END_DEAD)
	var it := _items_at([700, 600], [77, 78], keys, lengths)
	var metas := _metas(keys, lengths, 0.0, 40.0)
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e.call("set_window", 32)
	e.call("build", pieces, it, 0)
	var d: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	d.call("attach", e)
	d.call("set_pieces", metas)
	d.call("set_height", 0.1)
	d.call("capture")
	for t in range(1, 11):
		e.call("step_to", t)
		d.call("capture")
	var before: Dictionary = _drawn(d, 9.0)[0]
	d.call("reset_stats")
	_ok(bool(d.call("relabel", 77, 78)), "relabel: two drawn ids swapped")
	_ok(not bool(d.call("relabel", 5001, 5002)), "relabel: ids not drawn here: nothing")
	var after: Dictionary = _drawn(d, 9.0)[0]
	_ok(after.size() == before.size() and absf(float((after[77] as Array)[1]) - float((before[78] as Array)[1])) < 1e-6
			and absf(float((after[78] as Array)[1]) - float((before[77] as Array)[1])) < 1e-6,
			"relabel: the places stay, the ids at them swap")
	var st: Dictionary = d.call("stats")
	_ok(int(st["records_written"]) == 0 and int(st["keyframes_written"]) == 0 and int(st["blocks_made"]) == 0,
			"relabel writes 0 item records, 0 keyframes, 0 blocks (%d / %d / %d)" % [st["records_written"], st["keyframes_written"], st["blocks_made"]])
	_ok(int(st.get("relabels", 0)) == 1, "relabel counted")
	# (M2 integration) the engine's own relabel (an event of its tick, in the undo record): capture() swaps the records
	# before reading the tick, so nothing is written, and a resync over that tick does not swap them back
	if not e.has_method("relabel"):
		return
	e = ClassDB.instantiate("BeltLinesNative")
	e.call("set_window", 32)
	e.call("build", pieces, it, 0)
	d = ClassDB.instantiate("BeltLinesDrawNative")
	d.call("attach", e)
	d.call("set_pieces", metas)
	d.call("set_height", 0.1)
	d.call("capture")
	for t in range(1, 11):
		e.call("step_to", t)
		d.call("capture")
	var drawn0: Dictionary = _drawn(d, 10.0)[0]
	d.call("reset_stats")
	_ok(bool(e.call("relabel", 77, 5077)), "engine relabel 77 -> 5077 on its tick")
	e.call("step_to", 11)
	d.call("capture")
	var st2: Dictionary = d.call("stats")
	var drawn1: Dictionary = _drawn(d, 10.0)[0]
	_ok(drawn1.has(5077) and not drawn1.has(77) and absf(float((drawn1[5077] as Array)[1]) - float((drawn0[77] as Array)[1])) < 1e-6,
			"capture: the record took the engine's new id where it was drawn (%s / %s)" % [drawn0, drawn1])
	_ok(int(st2.get("relabels", 0)) == 1 and int(st2["records_written"]) == 0 and int(st2["blocks_made"]) == 0,
			"capture: one relabel, no item record, no block (%s)" % [st2])
	e.call("rewind", 3)
	e.call("step_to", 12)
	d.call("capture")
	var drawn2: Dictionary = _drawn(d, 11.0)[0]
	_ok(drawn2.has(5077) and not drawn2.has(77) and int((d.call("stats") as Dictionary).get("relabels", 0)) == 1,
			"a resync over the relabel's tick does not swap it back")



# (--belt-v2-sweep) a rewind and an event at the tick it went back to (schedule's take: apply_now) save the line a second
# time in that tick's undo; the resync's backward sweep must take the line's state before the tick from its first save
# (as the engine's rewind does), else the tick before is drawn a step ahead and the tick itself standing.
func _sweep_first(on: bool) -> void:
	var keys := [9201, 9202, 9203, 9204]
	var lengths := [256, 256, 256, 256]
	var pieces := _chain(keys, lengths, 8, END_DEAD)
	var it := _items_at([700, 300], [77, 78], keys, lengths)
	var metas := _metas(keys, lengths, 0.0, 44.0)
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e.call("set_window", 32)
	e.call("build", pieces, it, 0)
	var d: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	d.call("attach", e)
	d.call("set_pieces", metas)
	d.call("set_height", 0.1)
	d.call("set_sweep_first", on)
	d.call("capture")
	for t in range(1, 21):
		e.call("step_to", t)
		d.call("capture")
	# a late put at 15 (a rewind and replay: the line marked from 15), then back to 17 and a take there with no replay
	e.call("schedule", PackedInt64Array([0, 15, 9201, 40, 79, 1, 1, 0]))
	e.call("rewind", 3)
	e.call("schedule", PackedInt64Array([2, 17, 9203, 0, 77, 0, 0, 0]))
	e.call("step_to", 20)
	d.call("capture")
	var off := 0
	for t in range(12, 21):
		var got: Dictionary = _drawn(d, float(t))[0]
		var ep := int(e.call("place_at", e.call("line_of", 9203), 78, t))
		if ep < 0 or not got.has(78):
			continue
		if absf(float((got[78] as Array)[1]) - float(ep)) > 1.0e-3:
			off += 1
	var stats: Dictionary = d.call("stats")
	if on:
		_ok(off == 0, "sweep first: every tick drawn as the engine after a rewind and an event at its tick (%d off)" % off)
		_ok(int(stats.get("sweep_dup", 0)) > 0, "sweep first: the second save seen (%d)" % int(stats.get("sweep_dup", 0)))
	else:
		_ok(int(stats.get("sweep_dup", 0)) == 0, "sweep old: second saves not looked for")
	# (this small case lays the doubled tick through the slow path either way; the fixture test's --resync-check-whole
	# is where the old sweep is caught: 89 whole ticks off the engine on v2-r9-LUD, 1 with the first save)


## (round 12, --belt-v2-frame-skip) with the tables free a frame draws as with the switch off (same buffers), and the
## skips are counted in stats (a frame while the engine worker captures returns nothing changed instead of waiting).
func _frame_skip() -> void:
	var keys := [9501, 9502, 9503]
	var lengths := [256, 256, 256]
	var pieces := _chain(keys, lengths, 8, END_DEAD)
	var it := _items_at([600, 400, 200], [81, 82, 83], keys, lengths)
	var metas := _metas(keys, lengths, 0.0, 44.0)
	var bufs := []
	for on: bool in [false, true]:
		var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
		e.call("set_window", 32)
		e.call("build", pieces, it, 0)
		var d: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
		if not _ok(d.has_method("set_frame_skip"), "BeltLinesDrawNative has set_frame_skip"):
			return
		d.call("set_frame_skip", on)
		d.call("attach", e)
		d.call("set_pieces", metas)
		d.call("set_height", 0.1)
		var out := []
		for t in range(1, 6):
			e.call("step_to", t)
			d.call("capture")
			d.call("frame", PackedInt64Array([0]), float(t) - 0.5)
			for k: int in d.call("keys"):
				out.append(d.call("buf", k))
		bufs.append(out)
		var st: Dictionary = d.call("stats")
		_ok(st.has("frame_skips") and int(st["frame_skips"]) == 0, "frame_skip %s: no skip with the tables free (%s)" % [on, str(st.get("frame_skips"))])
	_ok(bufs[0] == bufs[1] and not (bufs[0] as Array).is_empty(), "frame_skip on draws the same buffers as off while the tables are free")


## (round 13, --belt-v2-frame-skip) with another thread holding the tables' lock (as the engine worker's capture does)
## a frame returns at once with nothing changed and counts a skip; with the switch off it waits for the lock.
func _frame_skip_held() -> void:
	var keys := [9501, 9502, 9503]
	var lengths := [256, 256, 256]
	for on: bool in [true, false]:
		var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
		e.call("set_window", 32)
		e.call("build", _chain(keys, lengths, 8, END_DEAD), _items_at([600, 400, 200], [81, 82, 83], keys, lengths), 0)
		var d: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
		if not _ok(d.has_method("debug_hold_tables"), "BeltLinesDrawNative has debug_hold_tables"):
			return
		d.call("set_frame_skip", on)
		d.call("attach", e)
		d.call("set_pieces", _metas(keys, lengths, 0.0, 44.0))
		d.call("set_height", 0.1)
		for t in range(1, 4):
			e.call("step_to", t)
			d.call("capture")
			d.call("frame", PackedInt64Array([0]), float(t) - 0.5)
		d.call("reset_stats")
		d.call("debug_hold_tables", 120)
		var t0 := Time.get_ticks_usec()
		var changed: Array = d.call("frame", PackedInt64Array([0]), 2.75)
		var us := Time.get_ticks_usec() - t0
		d.call("debug_hold_wait")
		var st: Dictionary = d.call("stats")
		if on:
			_ok(changed.is_empty() and us < 60000, "frame_skip on, lock held: the frame returns at once with nothing changed (%d us, %d changed)" % [us, changed.size()])
			_ok(int(st.get("frame_skips", 0)) == 1 and int(st.get("lock_waits", 0)) == 0, "frame_skip on: one skip counted, no wait (%s / %s)" % [st.get("frame_skips"), st.get("lock_waits")])
			var again: Array = d.call("frame", PackedInt64Array([0]), 2.8)
			_ok(not again.is_empty(), "frame_skip on: the next frame with the lock free draws")
		else:
			_ok(us >= 80000 and not changed.is_empty(), "frame_skip off, lock held: the frame waits for the lock and draws (%d us)" % us)
			_ok(int(st.get("lock_waits", 0)) == 1 and int(st.get("frame_skips", 0)) == 0, "frame_skip off: one wait counted, no skip")


## A skipped frame (the tables' lock held by the worker, --belt-v2-frame-skip) and a skipped truth_points never hand
## out a stale or partial buffer: every key's buffer is byte-equal to the last drawn frame's afterwards.
func _skip_no_stale() -> void:
	var keys := [9601, 9602, 9603]
	var lengths := [256, 256, 256]
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e.call("set_window", 32)
	e.call("build", _chain(keys, lengths, 8, END_DEAD), _items_at([600, 400, 200], [91, 92, 93], keys, lengths), 0)
	var d: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	if not _ok(d.has_method("debug_hold_tables"), "skip_no_stale: debug_hold_tables exists"):
		return
	d.call("set_frame_skip", true)
	d.call("attach", e)
	d.call("set_pieces", _metas(keys, lengths, 0.0, 44.0))
	d.call("set_height", 0.1)
	for t in range(1, 5):
		e.call("step_to", t)
		d.call("capture")
		d.call("frame", PackedInt64Array([0]), float(t) - 0.5)
	var before := []
	for k: int in d.call("keys"):
		before.append(d.call("buf", k))
	_ok(not before.is_empty(), "skip_no_stale: the drawn frames made buffers")
	d.call("debug_hold_tables", 100)
	var changed: Array = d.call("frame", PackedInt64Array([0]), 3.9)
	var pts: Array = d.call("truth_points", PackedFloat32Array())
	var during := []
	for k: int in d.call("keys"):
		during.append(d.call("buf", k))
	d.call("debug_hold_wait")
	_ok(changed.is_empty() and during == before, "skip_no_stale: a skipped frame returns nothing and leaves every buffer as the last frame's")
	_ok(pts.is_empty() or pts is Array, "skip_no_stale: a skipped truth_points returns (the last frame's) points without waiting")


## Freeing the drawing with the engine's jobs queued (deferred) or running must not crash: its destructor lets the
## worker finish and the engine forgets it (BeltLinesNative::detach_capture).
func _free_with_job_in_flight() -> void:
	var keys := [9701, 9702, 9703]
	var lengths := [256, 256, 256]
	for run in range(3):
		var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
		e.call("set_window", 32)
		e.call("build", _chain(keys, lengths, 8, END_DEAD), _items_at([600, 400, 200], [95, 96, 97], keys, lengths), 0)
		var d: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
		d.call("attach", e)
		d.call("set_pieces", _metas(keys, lengths, 0.0, 44.0))
		d.call("set_height", 0.1)
		e.call("set_capture", d)
		e.call("set_defer", run != 0)
		for i in range(8):
			e.call("observe_wire_async", [], 10 + i + run * 20)
		d = null # (freed here: jobs staged/queued/running hold its pointer)
		e.call("wait")
		_ok(int(e.call("tick")) >= 10, "free_in_flight %d: the engine's jobs finished after the drawing was freed (tick %d)" % [run, int(e.call("tick"))])
		e.call("observe_wire_async", [], 60 + run * 20) # (no capture target any more: still fine)
		e.call("wait")


## (round 13, --belt-v2-frame-index) frames through the index (the drawn lines' records only) give the same changed
## list and the same buffers, bit for bit, as frames walking every record: late events (rewinds, resyncs), several
## frames a tick, all lines or a subset of lines with a view rect.
## threaded (round 15, --belt-v2-frame-thread): both with the index, the second's frame() run on a pool thread
## (belt_lines_draw.gd frame_begin/frame_end) and waited for: the same lists and buffers as on the main thread.
func _index_equal(subset: bool, threaded := false) -> void:
	var net := _network()
	var rng := RandomNumberGenerator.new()
	rng.seed = 4242 if subset else 2424
	var evs := []
	var next_uid := 97000
	var pieces := [100, 101, 103, 104, 200, 201, 202, 300, 301, 310, 311, 400, 401, 402, 403]
	for t in range(4, 600):
		if rng.randf() < 0.15:
			var k := rng.randi_range(0, 2)
			var pc: int = pieces[rng.randi_range(0, pieces.size() - 1)]
			var late := rng.randi_range(1, 12)
			if k == 0:
				evs.append([t, 0, pc, rng.randi_range(0, 1000), next_uid, late])
				next_uid += 1
			elif k == 1:
				evs.append([t, 1, pc, 0, rng.randi_range(1000, 4040), late])
			else:
				evs.append([t, 2, pc, 0, 0, late])
	var es := [_engine(net, 0), _engine(net, 0)]
	var ds := [_draw(es[0], net), _draw(es[1], net)]
	if not _ok((ds[1] as RefCounted).has_method("set_frame_index"), "BeltLinesDrawNative has set_frame_index"):
		return
	ds[0].call("set_frame_index", threaded)
	ds[1].call("set_frame_index", true)
	var send := func(eng: RefCounted, ev: Array) -> void:
		if int(ev[1]) == 0:
			eng.call("put", int(ev[0]), int(ev[2]), int(ev[3]), int(ev[4]), 1, 1)
		elif int(ev[1]) == 1:
			eng.call("take", int(ev[0]), int(ev[4]), int(ev[2]))
		else:
			eng.call("take_rule", int(ev[0]), int(ev[2]))
	for d: RefCounted in ds:
		d.call("capture")
	var lines := PackedInt64Array()
	if subset:
		var nl: int = es[0].call("line_count")
		for li in range(0, nl, 2):
			lines.append(li)
		# a view rect: the left half of what all lines draw
		ds[0].call("frame", PackedInt64Array(), 0.0)
		var box := AABB()
		var first := true
		for k: int in ds[0].call("keys"):
			var bb: AABB = ds[0].call("bounds", k)
			box = bb if first else box.merge(bb)
			first = false
		var xm := box.position.x + box.size.x * 0.5
		for d: RefCounted in ds:
			d.call("set_view", box.position.x - 1.0, box.position.z - 1.0, xm, box.end.z + 1.0)
	var same := true
	var frames := 0
	var why := ""
	var t := 0
	while t < 600 and same:
		var to := mini(t + rng.randi_range(1, 5), 600)
		var back := rng.randf() < 0.3 and to > 8
		var rw := rng.randi_range(1, 6)
		for eng: RefCounted in es:
			eng.call("step_to", to)
			if back:
				eng.call("rewind", rw)
			for ev: Array in evs:
				if int(ev[0]) + int(ev[5]) <= to and int(ev[0]) + int(ev[5]) > t:
					send.call(eng, ev)
			if back:
				eng.call("step_to", to)
		for d: RefCounted in ds:
			d.call("capture")
		for q in 3:
			var clock := float(to) - 1.0 + 0.3 * float(q)
			var c0: Array = ds[0].call("frame", lines, clock)
			var c1: Array = []
			if threaded:
				var box1 := [null]
				var run1 := func() -> void:
					box1[0] = ds[1].call("frame", lines, clock)
				WorkerThreadPool.wait_for_task_completion(WorkerThreadPool.add_task(run1))
				c1 = box1[0]
			else:
				c1 = ds[1].call("frame", lines, clock)
			frames += 1
			if c0 != c1:
				same = false
				why = "changed lists differ at %.2f" % clock
				break
			var k0: PackedInt64Array = ds[0].call("keys")
			for k in k0:
				if ds[0].call("buf", k) != ds[1].call("buf", k):
					same = false
					why = "buffer of kind %d differs at %.2f" % [k, clock]
					break
			if not same:
				break
		t = to
	var st: Dictionary = ds[1].call("stats")
	_ok(same, "frame index (subset %s%s): %d frames, the same changed lists and buffers bit for bit as %s %s" % [subset,
		", on a pool thread" if threaded else "", frames, "on the main thread" if threaded else "every record walked", why])
	_ok(int(st.get("index_builds", 0)) > 0, "frame index (subset %s): the index was built (%s builds)" % [subset, st.get("index_builds")])
	print("  frame index (subset %s): %d frames, evaluated %s of %s live records last frame, %s index builds" % [subset, frames,
		st.get("eval_records"), st.get("live_items"), st.get("index_builds")])


## (round 17, --belt-v2-frame-wait) A pool frame that has not started or ended (4 threads, other jobs on them): with
## `never` frame_end() does not wait for it (the last buffers stay), frame_begin() begins no second one, and the first
## frame_end() after it ends uploads it; with `always` (before) frame_end() stood until it ended.
func _frame_nowait(nowait: bool) -> void:
	var keys := [60, 61]
	var lens := [4096, 4096]
	var p := _packed(100, 30, 1)
	var net := [_chain(keys, lens, 8, END_SINK), _items_at(p[0], p[1], keys, lens, 3, 1), _metas(keys, lens, 2.0, 5.0)]
	var e := _engine(net, 0)
	var node: Node3D = BeltLinesDraw.new()
	node.mode = "cpu"
	root.add_child(node)
	node.set("frame_nowait", nowait)
	node.call("attach", e)
	node.call("set_pieces", net[2])
	node.call("frame", PackedInt64Array(), 0.0, null)
	e.call("step_to", 20)
	var w := "never" if nowait else "always"
	# a pool frame that takes 300 ms (as one that waited that long for a thread)
	var slow := func() -> void:
		OS.delay_msec(300)
	node.set("_pending", true)
	node.set("_pend_changed", [])
	node.set("_task", WorkerThreadPool.add_task(slow, true, "test slow frame"))
	var t0 := Time.get_ticks_usec()
	var done: bool = node.call("frame_end")
	var us := Time.get_ticks_usec() - t0
	if nowait:
		_ok(not done and us < 50000, "frame-wait %s: frame_end() does not wait for a running pool frame (%d us)" % [w, us])
		var task0: int = node.get("_task")
		node.call("frame_begin", PackedInt64Array(), 6.5, null)
		_ok(int(node.get("_task")) == task0 and int(node.get("_begin_skips")) == 1, "frame-wait %s: no second pool frame begun while it runs" % w)
		var tries := 0
		while task0 >= 0 and not WorkerThreadPool.is_task_completed(task0) and tries < 400:
			OS.delay_msec(5)
			tries += 1
		_ok(bool(node.call("frame_end")) and not bool(node.get("_pending")), "frame-wait %s: uploaded at the first frame_end() after it ended" % w)
		node.call("frame_begin", PackedInt64Array(), 6.5, null)
		var tries2 := 0
		while bool(node.get("_pending")) and not bool(node.call("frame_end")) and tries2 < 2000:
			OS.delay_msec(1)
			tries2 += 1
		var mmi: MultiMeshInstance3D = node.get_node("Cards").get("_kinds").get(3)
		_ok(mmi != null and mmi.multimesh.instance_count == 256, "frame-wait %s: the next pool frame drawn" % w)
	else:
		_ok(done and us >= 250000, "frame-wait %s: frame_end() waits for the pool frame (%d us)" % [w, us])
	node.call("clear")
	node.queue_free()


## (round 18, --belt-v2-defer-setters) The main thread's setters while another thread holds the tables' lock (a pool frame
## starved of threads, the worker's lane-changing update): on they return at once and are applied, in order, by the next
## frame; off they wait for the lock. A deferred set_pieces is drawn by the next frame as if it had been set at once.
func _defer_setters(on: bool) -> void:
	var keys := [9701, 9702]
	var lengths := [256, 256]
	var w := "on" if on else "off"
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e.call("set_window", 32)
	e.call("build", _chain(keys, lengths, 8, END_DEAD), _items_at([200, 100], [71, 72], keys, lengths), 0)
	var d: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	if not _ok(d.has_method("set_defer_setters") and d.has_method("debug_hold_tables"), "defer_setters %s: BeltLinesDrawNative has set_defer_setters" % w):
		return
	d.call("set_defer_setters", on)
	d.call("attach", e)
	d.call("set_pieces", _metas(keys, lengths, 0.0, 44.0))
	d.call("set_height", 0.1)
	var base: Array = []
	for t in range(1, 4):
		e.call("step_to", t)
		d.call("capture")
		base = d.call("frame", PackedInt64Array([0]), float(t) - 0.5)
	_ok(not base.is_empty(), "defer_setters %s: a frame with the lock free draws" % w)
	var before: PackedFloat32Array = d.call("buf", (d.call("keys") as Array)[0])
	d.call("debug_hold_tables", 150)
	var t0 := Time.get_ticks_usec()
	d.call("set_height", 0.6)
	d.call("set_curve_blend", 0.5)
	d.call("set_kind", 1, 1, 0.0, 0.0)
	d.call("update_pieces", PackedInt64Array())
	d.call("set_pieces", _metas(keys, lengths, 0.0, 44.0))
	var us := Time.get_ticks_usec() - t0
	d.call("debug_hold_wait")
	var st: Dictionary = d.call("stats")
	if on:
		_ok(us < 60000, "defer_setters on: five setters with the lock held return at once (%d us)" % us)
		_ok(int(st.get("setters_deferred", 0)) == 5, "defer_setters on: five counted (%s)" % str(st.get("setters_deferred")))
		d.call("set_frame_skip", false)
		var again: Array = d.call("frame", PackedInt64Array([0]), 2.6)
		_ok(not again.is_empty(), "defer_setters on: the next frame applies them and draws")
		var after: PackedFloat32Array = d.call("buf", (d.call("keys") as Array)[0])
		_ok(after != before, "defer_setters on: the queued height (0.6) is in the next frame's buffer")
	else:
		_ok(us >= 100000, "defer_setters off: the setters wait for the lock (%d us)" % us)
		_ok(int(st.get("setters_deferred", 0)) == 0, "defer_setters off: none deferred")


## (round 18, --belt-v2-skip-same) a kind whose whole buffer is what was sent last is flagged unchanged (the 4th element
## of frame()'s list, put with ItemCards' change flag 0); a moving or changed one is flagged 1; off: always 1.
func _skip_same() -> void:
	var keys := [9801]
	var lengths := [512]
	for on: bool in [true, false]:
		var w := "on" if on else "off"
		var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
		e.call("set_window", 32)
		e.call("build", _chain(keys, lengths, 8, END_DEAD), _items_at([300, 100], [61, 62], keys, lengths), 0)
		var d: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
		if not _ok(d.has_method("set_skip_same"), "skip_same %s: BeltLinesDrawNative has set_skip_same" % w):
			return
		d.call("set_skip_same", on)
		d.call("attach", e)
		d.call("set_pieces", _metas(keys, lengths, 0.0, 44.0))
		d.call("set_height", 0.1)
		var first: Array = []
		for t in range(1, 3):
			e.call("step_to", t)
			d.call("capture")
			first = d.call("frame", PackedInt64Array([0]), float(t) - 0.5)
		var again: Array = d.call("frame", PackedInt64Array([0]), 1.5)
		var moved: Array = d.call("frame", PackedInt64Array([0]), 1.9)
		_ok(not first.is_empty() and int(first[0][3]) == 1, "skip_same %s: the first frame's buffer is flagged changed" % w)
		_ok(not again.is_empty() and int(again[0][3]) == (0 if on else 1), "skip_same %s: the same drawn tick again is flagged %s" % [w, "unchanged" if on else "changed"])
		_ok(not moved.is_empty() and int(moved[0][3]) == 1, "skip_same %s: a later tick (the items moved) is flagged changed" % w)


## (round 20, --belt-v2-attach-strict) BeltLinesNative.idle: true with nothing queued, false while a worker job is queued
## or running (so the adapter holds the attach instead of sitting in wait() on the main thread); asking costs nothing and
## the attach after wait() is quick.
func _attach_idle() -> void:
	var keys := [9901, 9902, 9903, 9904]
	var lengths := [256, 256, 256, 256]
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	if not _ok(e.has_method("idle"), "attach_idle: BeltLinesNative has idle"):
		return
	e.call("set_window", 32)
	e.call("build", _chain(keys, lengths, 8, END_DEAD), _items_at([200, 100, 50, 10], [81, 82, 83, 84], keys, lengths), 0)
	_ok(bool(e.call("idle")), "attach_idle: a fresh engine is idle")
	e.call("observe_wire_async", [], 400000)
	var t0 := Time.get_ticks_usec()
	var held := not bool(e.call("idle"))
	var check_us := Time.get_ticks_usec() - t0
	_ok(held, "attach_idle: a queued long job is not idle")
	_ok(check_us < 5000, "attach_idle: asking costs the main thread %d us" % check_us)
	var d: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	e.call("wait")
	_ok(bool(e.call("idle")), "attach_idle: idle after wait")
	var t1 := Time.get_ticks_usec()
	d.call("attach", e)
	var att_us := Time.get_ticks_usec() - t1
	_ok(att_us < 50000, "attach_idle: attach on an idle engine takes %d us" % att_us)


## (round 21, --belt-v2-first-capture) A large world's first capture after an attach: on the worker (on) the node's first
## frame() queues it and returns at once (the worst main-thread frame bounded), the frames after draw every item; off it is
## done on the main thread. Same drawn items both ways.
func _first_capture(worker: bool) -> void:
	var pieces := PackedInt64Array()
	var items := PackedInt64Array()
	var metas := PackedInt64Array()
	var uid := 1
	var rings := 600
	for r in rings:
		var ks := []
		for i in 4:
			ks.append(300000 + r * 10 + i)
		var ls := [2048, 2048, 2048, 2048]
		for i in 4:
			pieces.append_array([ks[i], ls[i], 8, ks[(i + 3) % 4], END_DEAD, SH_STRAIGHT])
		var pp := _packed(5, 100, uid)
		items.append_array(_items_at(pp[0], pp[1], ks, ls))
		metas.append_array(_metas(ks, ls, float(r % 40) * 40.0, float(r / 40) * 12.0))
		uid += 100
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e.call("set_window", 32)
	e.call("build", pieces, items, 0)
	e.call("step_to", 40)
	var node: Node3D = BeltLinesDraw.new()
	root.add_child(node)
	node.set("async_skip", true)
	node.set("first_capture_worker", worker)
	var w := "worker" if worker else "main"
	node.call("attach", e)
	node.call("set_pieces", metas)
	e.call("set_capture", node.get("native"))
	var waits0 := int((e.call("async_stats") as Dictionary).get("waits", 0))
	var t0 := Time.get_ticks_usec()
	node.call("frame", PackedInt64Array(), 40.0, null)
	var first_us := Time.get_ticks_usec() - t0
	if worker:
		_ok(bool(node.get("_first_queued")), "first_capture worker: the first frame queued the capture")
		# (while that job runs the node's frames touch nothing the worker holds: no engine wait on the main thread)
		var held := 0
		for i in 5:
			node.call("frame", PackedInt64Array(), 40.0, null)
			held += 1 if bool(e.call("busy")) else 0
		_ok(int((e.call("async_stats") as Dictionary).get("waits", 0)) == waits0, "first_capture worker: frames while it runs never waited on the engine (%d busy)" % held)
	var tries := 0
	var drawn := 0
	var worst := 0
	while tries < 400 and drawn == 0:
		e.call("wait")
		var t1 := Time.get_ticks_usec()
		node.call("frame", PackedInt64Array(), 40.0, null)
		worst = maxi(worst, Time.get_ticks_usec() - t1)
		drawn = int((node.get("native").call("stats") as Dictionary).get("items_drawn", 0))
		tries += 1
	_ok(drawn == rings * 100, "first_capture %s: every item drawn after it (%d of %d)" % [w, drawn, rings * 100])
	if worker:
		_ok(first_us < 20000, "first_capture worker: the first frame on the main thread takes %d us" % first_us)
	else:
		print("  first_capture main: first frame %d us" % first_us)
	node.call("clear")
	node.queue_free()


## (round 22) busy() counts staged jobs (sync() kicks and waits for them): a main-thread call that syncs after a "not busy"
## answer is the wait the join's process() sat in for 568-801 ms.
func _busy_staged() -> void:
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e.call("set_window", 32)
	var keys := [9951, 9952]
	var lengths := [256, 256]
	e.call("build", _chain(keys, lengths, 8, END_DEAD), _items_at([200, 100], [91, 92], keys, lengths), 0)
	e.call("set_defer", true)
	e.call("observe_wire_async", [], 300000)
	_ok(bool(e.call("busy")) and not bool(e.call("idle")), "busy_staged: a staged job is busy and not idle")
	var w0 := int((e.call("async_stats") as Dictionary).get("waits", 0))
	var w1 := int((e.call("async_stats") as Dictionary).get("waits", 0))
	var td := int(e.call("tick_done"))  # (what process() asks: never syncs)
	_ok(td >= 0 and int((e.call("async_stats") as Dictionary).get("waits", 0)) == w1, "busy_staged: tick_done does not wait")
	e.call("kick")
	_ok(bool(e.call("busy")), "busy_staged: busy once kicked")
	e.call("wait")
	_ok(not bool(e.call("busy")) and bool(e.call("idle")), "busy_staged: neither after wait")
	_ok(int((e.call("async_stats") as Dictionary).get("waits", 0)) >= w0, "busy_staged: waits counted")


## (round 24, --belt-v2-aabb-hold) Items flowing along a line change their kind's tight bounds every frame; with the hold
## the MultiMesh's custom_aabb is written once (and again only when the items leave it), off it follows them. Always a
## superset of the real bounds.
func _aabb_hold(on: bool) -> void:
	var keys := [60, 61]
	var lens := [4096, 4096]
	var p := _packed(100, 30, 1)
	var net := [_chain(keys, lens, 8, END_SINK), _items_at(p[0], p[1], keys, lens, 3, 1), _metas(keys, lens, 2.0, 5.0)]
	var e := _engine(net, 0)
	var node: Node3D = BeltLinesDraw.new()
	node.mode = "cpu"
	root.add_child(node)
	node.set("aabb_hold", on)
	node.call("attach", e)
	node.call("set_pieces", net[2])
	node.call("frame", PackedInt64Array(), 0.0, null)
	e.call("step_to", 60)
	var seen := {}
	var covered := true
	var w := "on" if on else "off"
	for k in 12:
		node.call("frame", PackedInt64Array(), 8.0 + float(k) * 3.0, null)
		var mmi: MultiMeshInstance3D = node.get_node("Cards").get("_kinds").get(3)
		if mmi == null:
			break
		var a: AABB = mmi.multimesh.custom_aabb
		seen[a] = true
		covered = covered and a.encloses(node.get("native").call("bounds", 3))
	_ok(covered, "aabb_hold %s: the MultiMesh's box encloses the items' bounds every frame" % w)
	if on:
		_ok(seen.size() <= 3, "aabb_hold on: the box was written %d times over 12 frames" % seen.size())
	else:
		_ok(seen.size() >= 4, "aabb_hold off: the box follows the items (%d boxes over 12 frames)" % seen.size())
	node.call("clear")
	node.queue_free()


## Setters & truth_points never wait on a starved WorkerThreadPool frame or held tables lock when defer_setters/frame_skip
## are on, and deferred height/pieces take effect once the pool frame + hold finish; defer_setters=off keeps old wait.
func _setters_and_truth_nowait() -> void:
	var keys := [60, 61]
	var lens := [4096, 4096]
	var p := _packed(100, 30, 1)
	var metas_a := _metas(keys, lens, 2.0, 5.0)
	var metas_b := _metas(keys, lens, 2.0, 9.0)
	for on: bool in [true, false]:
		var w := "on" if on else "off"
		var net := [_chain(keys, lens, 8, END_SINK), _items_at(p[0], p[1], keys, lens, 3, 1), metas_a]
		var e := _engine(net, 0)
		var node: Node3D = BeltLinesDraw.new()
		node.mode = "cpu"
		root.add_child(node)
		var nat: RefCounted = node.get("native")
		node.set("defer_setters", on)
		node.set("frame_skip", true)
		nat.call("set_defer_setters", on)
		nat.call("set_frame_skip", true)
		node.call("attach", e)
		node.call("set_pieces", metas_a)
		node.call("set_height", 0.1)
		node.call("frame", PackedInt64Array(), 0.0, null)
		e.call("step_to", 20)
		node.call("frame", PackedInt64Array(), 6.5, null)
		var tp0: Array = node.call("truth_points", PackedFloat32Array())
		_ok(not tp0.is_empty(), "setters_nowait %s: initial truth_points populated (%d kinds)" % [w, tp0.size()])
		var slow := func() -> void:
			OS.delay_msec(250)
		node.set("_pending", true)
		node.set("_pend_changed", [])
		node.set("_task", WorkerThreadPool.add_task(slow, true, "test starved pool frame"))
		nat.call("debug_hold_tables", 250)
		var t0 := Time.get_ticks_usec()
		node.call("set_pieces", metas_b)
		node.call("update_pieces", PackedInt64Array())
		node.call("set_height", 0.5)
		node.call("set_curve_blend", 0.4)
		var tp: Array = node.call("truth_points", PackedFloat32Array())
		var us := Time.get_ticks_usec() - t0
		if on:
			_ok(us < 30000, "setters_nowait on: 4 setters + truth_points took %d us (< 30 ms)" % us)
			_ok(not tp.is_empty() and tp == tp0, "setters_nowait on: truth_points returned cached _last_truth without waiting (%d kinds)" % tp.size())
			var task_id: int = int(node.get("_task"))
			var tries := 0
			while task_id >= 0 and not WorkerThreadPool.is_task_completed(task_id) and tries < 400:
				OS.delay_msec(5)
				tries += 1
			nat.call("debug_hold_wait")
			node.call("frame_end")
			node.call("frame", PackedInt64Array(), 7.0, null)
			var cards: Node = node.get_node("Cards")
			var mmi: MultiMeshInstance3D = cards.get("_kinds").get(3)
			var buf: PackedFloat32Array = mmi.multimesh.buffer if mmi != null else PackedFloat32Array()
			var want_y := 0.5 + float((cards.call("lift", 3) as Vector3).y)
			_ok(buf.size() >= 16 and is_equal_approx(buf[7], want_y) and absf(buf[11] - 9.0) < 0.05,
				"setters_nowait on: deferred height (%.3f vs %.3f) and pieces z (%.3f vs 9.0) applied" % [
					buf[7] if buf.size() >= 16 else -1.0, want_y, buf[11] if buf.size() >= 16 else -1.0])
		else:
			_ok(us >= 180000, "setters_nowait off: setters waited for pool frame / lock (%d us >= 180 ms)" % us)
			nat.call("debug_hold_wait")
		node.call("clear")
		node.queue_free()


## (--belt-v2-capture-skip) capture() and items_at() skip without blocking when tables_mx_ is held; capture_skip=off waits;
## idle-frame capture() on a large world (600 rings = 2,400 lanes, 60,000 items) takes O(1) (< 0.5 ms mean).
func _capture_skip_and_idle() -> void:
	var keys := [9511, 9512, 9513]
	var lengths := [256, 256, 256]
	for on: bool in [true, false]:
		var w := "on" if on else "off"
		var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
		e.call("set_window", 32)
		e.call("build", _chain(keys, lengths, 8, END_DEAD), _items_at([600, 400, 200], [81, 82, 83], keys, lengths), 0)
		var d: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
		if not _ok(d.has_method("set_capture_skip"), "capture_skip %s: BeltLinesDrawNative has set_capture_skip" % w):
			return
		d.call("set_async_skip", true)
		d.call("set_capture_skip", on)
		d.call("set_frame_skip", true)
		d.call("attach", e)
		d.call("set_pieces", _metas(keys, lengths, 0.0, 44.0))
		d.call("set_height", 0.1)
		d.call("capture")
		e.call("step_to", 3)
		d.call("capture")
		d.call("reset_stats")
		d.call("debug_hold_tables", 250)
		var t0 := Time.get_ticks_usec()
		d.call("capture")
		var cap_us := Time.get_ticks_usec() - t0
		if on:
			var t1 := Time.get_ticks_usec()
			var pts: PackedFloat64Array = d.call("items_at", 2.5, PackedInt64Array())
			var at_us := Time.get_ticks_usec() - t1
			d.call("debug_hold_wait")
			var st: Dictionary = d.call("stats")
			_ok(cap_us < 20000 and int(st.get("capture_skipped", 0)) >= 1,
				"capture_skip on: capture() skipped in %d us (skipped=%d)" % [cap_us, int(st.get("capture_skipped", 0))])
			_ok(at_us < 20000 and pts.is_empty(),
				"capture_skip on: items_at() returned empty in %d us (size=%d)" % [at_us, pts.size()])
		else:
			d.call("debug_hold_wait")
			_ok(cap_us >= 180000, "capture_skip off: capture() waited %d us (>= 180 ms)" % cap_us)
			d.call("debug_hold_tables", 250)
			var t1 := Time.get_ticks_usec()
			var pts: PackedFloat64Array = d.call("items_at", 2.5, PackedInt64Array())
			var at_us := Time.get_ticks_usec() - t1
			d.call("debug_hold_wait")
			_ok(at_us >= 180000 and not pts.is_empty(),
				"capture_skip off (frame_skip on): items_at() waited %d us (>= 180 ms, size=%d)" % [at_us, pts.size()])
	# Idle-frame O(1) capture() on a large world (600 rings = 2,400 lanes, 60,000 items)
	var pieces := PackedInt64Array()
	var items := PackedInt64Array()
	var metas := PackedInt64Array()
	var uid := 1
	var rings := 600
	for r in rings:
		var ks := []
		for i in 4:
			ks.append(400000 + r * 10 + i)
		var ls := [2048, 2048, 2048, 2048]
		for i in 4:
			pieces.append_array([ks[i], ls[i], 8, ks[(i + 3) % 4], END_DEAD, SH_STRAIGHT])
		var pp := _packed(5, 100, uid)
		items.append_array(_items_at(pp[0], pp[1], ks, ls))
		metas.append_array(_metas(ks, ls, float(r % 40) * 40.0, float(r / 40) * 12.0))
		uid += 100
	var e_big: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e_big.call("set_window", 32)
	e_big.call("build", pieces, items, 0)
	e_big.call("step_to", 40)
	var d_big: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	d_big.call("set_capture_skip", true)
	d_big.call("attach", e_big)
	d_big.call("set_pieces", metas)
	d_big.call("capture")  # populates cap_tick_ == eng.tick() and index
	var t_idle0 := Time.get_ticks_usec()
	for _i in 20:
		d_big.call("capture")
	var idle_mean_us := float(Time.get_ticks_usec() - t_idle0) / 20.0
	print("  capture_skip idle (600 rings, 60k items): %.1f us mean over 20 calls" % idle_mean_us)
	_ok(idle_mean_us < 500.0, "capture_skip idle: mean capture() on 60k items is %.1f us (< 500 us)" % idle_mean_us)


## First-capture tick_done() with pending pre_sched_ never syncs/waits (lockfree_status=on) and Probing.on gates take_parts().
func _first_capture_and_probes() -> void:
	var prev_probing: bool = Probing.on
	var pieces := PackedInt64Array()
	var items := PackedInt64Array()
	var metas := PackedInt64Array()
	var uid := 1
	var rings := 200
	for r in rings:
		var ks := []
		for i in 4:
			ks.append(500000 + r * 10 + i)
		var ls := [2048, 2048, 2048, 2048]
		for i in 4:
			pieces.append_array([ks[i], ls[i], 8, ks[(i + 3) % 4], END_DEAD, SH_STRAIGHT])
		var pp := _packed(5, 50, uid)
		items.append_array(_items_at(pp[0], pp[1], ks, ls))
		metas.append_array(_metas(ks, ls, float(r % 20) * 40.0, float(r / 20) * 12.0))
		uid += 50
	for probe_on: bool in [false, true]:
		Probing.on = probe_on
		var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
		e.call("set_window", 32)
		e.call("build", pieces, items, 0)
		e.call("step_to", 40)
		var node: Node3D = BeltLinesDraw.new()
		root.add_child(node)
		node.set("async_skip", true)
		node.set("first_capture_worker", true)
		node.set("lockfree_status", true)
		node.call("attach", e)
		node.call("set_pieces", metas)
		# Populate pre_sched_ with set_flush_jobs(false) so busy()==false while pre_sched_ is non-empty
		e.call("set_flush_jobs", false)
		e.call("set_defer", true)
		e.call("observe_wire_async", [], 40)
		var puts := PackedInt64Array()
		for i in 20:
			puts.append_array(PackedInt64Array([0, 38, 500000 + i * 10, 2000, 900000 + i, 1, 1, 0]))
		e.call("schedule_async", puts, PackedInt64Array(), false)
		e.call("kick")
		var spins := 0
		while bool(e.call("busy")) and spins < 2000:
			OS.delay_msec(1)
			spins += 1
		_ok(not bool(e.call("busy")) and not bool(e.call("idle")),
			"first_capture_and_probes (probe=%s): pre_sched_ pending with worker not busy" % str(probe_on))
		var st0: Dictionary = e.call("async_stats")
		var w0 := int(st0.get("waits", 0))
		var a0 := int(st0.get("applies", 0))
		_ok(a0 == 0, "first_capture_and_probes (probe=%s): pre_sched_ not applied before frame_begin (%d)" % [str(probe_on), a0])
		node.call("take_parts")  # clear any prior parts
		var t0 := Time.get_ticks_usec()
		node.call("frame_begin", PackedInt64Array(), 40.0, null)
		var fb_us := Time.get_ticks_usec() - t0
		var st1: Dictionary = e.call("async_stats")
		var w1 := int(st1.get("waits", 0))
		var a1 := int(st1.get("applies", 0))
		var parts: Dictionary = node.call("take_parts")
		_ok(w1 == w0 and a1 == a0 and fb_us < 20000 and bool(node.get("_first_queued")),
			"first_capture_and_probes (probe=%s): frame_begin queued without waits/applies (%d us, waits %d->%d, applies %d->%d)" % [
				str(probe_on), fb_us, w0, w1, a0, a1])
		if not probe_on:
			_ok(parts.is_empty(), "first_capture_and_probes: take_parts() empty when Probing.on == false (%s)" % [parts])
		else:
			_ok(parts.has("first_queue") and parts.has("begin_total"),
				"first_capture_and_probes: take_parts() has first_queue + begin_total when Probing.on == true (%s)" % [parts])
			# Also verify begin_skip is recorded when a pool frame is still running
			node.mode = "cpu"
			var slow := func() -> void:
				OS.delay_msec(120)
			node.set("_pending", true)
			node.set("_pend_changed", [])
			node.set("_task", WorkerThreadPool.add_task(slow, true, "test begin_skip probe"))
			node.call("frame_begin", PackedInt64Array(), 40.0, null)
			var skip_parts: Dictionary = node.call("take_parts")
			_ok(skip_parts.has("begin_skip") and skip_parts.has("begin_total"),
				"first_capture_and_probes: take_parts() has begin_skip + begin_total (%s)" % [skip_parts])
			var tid: int = int(node.get("_task"))
			var tries2 := 0
			while tid >= 0 and not WorkerThreadPool.is_task_completed(tid) and tries2 < 400:
				OS.delay_msec(5)
				tries2 += 1
			node.call("frame_end")
		e.call("wait")
		node.call("clear")
		node.queue_free()
	# Verify lockfree_status=false preserves old behaviour (frame_begin's tick() syncs and applies pre_sched_)
	Probing.on = false
	var e_old: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e_old.call("set_window", 32)
	e_old.call("build", pieces, items, 0)
	e_old.call("step_to", 40)
	var node_old: Node3D = BeltLinesDraw.new()
	root.add_child(node_old)
	node_old.set("async_skip", true)
	node_old.set("first_capture_worker", true)
	node_old.set("lockfree_status", false)
	node_old.call("attach", e_old)
	node_old.call("set_pieces", metas)
	e_old.call("set_flush_jobs", false)
	e_old.call("set_defer", true)
	e_old.call("observe_wire_async", [], 40)
	var puts_old := PackedInt64Array([0, 38, 500000, 2000, 910000, 1, 1, 0])
	e_old.call("schedule_async", puts_old, PackedInt64Array(), false)
	e_old.call("kick")
	var spins_old := 0
	while bool(e_old.call("busy")) and spins_old < 2000:
		OS.delay_msec(1)
		spins_old += 1
	var a_old0 := int((e_old.call("async_stats") as Dictionary).get("applies", 0))
	node_old.call("frame_begin", PackedInt64Array(), 40.0, null)
	var a_old1 := int((e_old.call("async_stats") as Dictionary).get("applies", 0))
	_ok(a_old0 == 0 and a_old1 > a_old0, "first_capture_and_probes: lockfree_status=false syncs pre_sched_ as before (applies %d->%d)" % [a_old0, a_old1])
	e_old.call("wait")
	node_old.call("clear")
	node_old.queue_free()
	Probing.on = prev_probing


## BeltLinesDraw.read_flags resets capture_skip cleanly.
func _read_flags_reset() -> void:
	BeltLinesDraw.read_flags(PackedStringArray(["--belt-v2-capture-skip=off"]))
	_ok(not BeltLinesDraw.capture_skip, "BeltLinesDraw.read_flags: --belt-v2-capture-skip=off sets capture_skip=false")
	BeltLinesDraw.read_flags(PackedStringArray())
	_ok(BeltLinesDraw.capture_skip, "BeltLinesDraw.read_flags: empty args restores capture_skip=true")


## (--belt-v2-stats-fast=on|off) O(1) live_items/live_blocks parity across add/prune/resync/clear in CPU & GPU modes,
## plus contended-lock retry without advancing _clamp_log_msec or resetting counters.
func _stats_fast_parity() -> void:
	var pieces := _chain([7000, 7001], [512, 512], 16, END_SINK)
	var metas := _metas([7000, 7001], [512, 512], 0.0, 0.0)
	var items := PackedInt64Array([
		7000, 32, 70001, 1, 1,
		7000, 128, 70002, 1, 1,
		7000, 256, 70003, 1, 1,
		7001, 64, 70004, 1, 1,
		7001, 256, 70005, 1, 1,
	])
	for gpu_mode: bool in [false, true]:
		var tag := "gpu" if gpu_mode else "cpu"
		var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
		e.call("set_window", 32)
		e.call("build", pieces, items, 100)
		var d: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
		d.call("set_gpu_mode", gpu_mode)
		d.call("attach", e)
		d.call("set_pieces", metas)
		d.call("capture")
		var check_eq := func(phase: String) -> void:
			d.call("set_stats_fast", true)
			var sf: Dictionary = d.call("stats")
			d.call("set_stats_fast", false)
			var so: Dictionary = d.call("stats")
			_ok(int(sf.get("live_items", -1)) == int(so.get("live_items", -2))
					and int(sf.get("live_blocks", -1)) == int(so.get("live_blocks", -2)),
				"stats_fast (%s %s): live_items %d==%d live_blocks %d==%d" % [
					tag, phase, int(sf.get("live_items", -1)), int(so.get("live_items", -2)),
					int(sf.get("live_blocks", -1)), int(so.get("live_blocks", -2))])
		check_eq.call("initial")
		# Step and drain items so frame()/gpu_frame() prunes dead records & blocks
		for tk in range(101, 145):
			e.call("step_to", tk)
			d.call("capture")
			if gpu_mode:
				d.call("gpu_frame", PackedInt64Array(), float(tk), false, 0)
			else:
				d.call("frame", PackedInt64Array(), float(tk))
		check_eq.call("after_drain_prune")
		# Rewind & resync (exercises truncate_after / truncate_lines)
		e.call("put", 130, 7001, 320, 70099, 1, 1)
		e.call("step_to", 146)
		d.call("capture")
		check_eq.call("after_resync")
		# Clear resets counts to 0
		d.call("clear")
		check_eq.call("after_clear")
		d.call("set_stats_fast", true)
		var sc: Dictionary = d.call("stats")
		_ok(int(sc.get("live_items", -1)) == 0 and int(sc.get("live_blocks", -1)) == 0,
			"stats_fast (%s after_clear): counts are 0" % tag)
		# Re-attach
		d.call("attach", e)
		d.call("capture")
		check_eq.call("after_reattach")

	# Contended tables_mx_: stats_fast=true skips log & retries next frame without advancing _clamp_log_msec
	var e2: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e2.call("set_window", 32)
	e2.call("build", pieces, items, 0)
	var node: Node3D = BeltLinesDraw.new()
	node.set("async_skip", true)
	node.set("first_capture_worker", false)
	node.set("stats_fast", true)
	node.set("log_periodic", true)
	node.set("defer_setters", false)
	root.add_child(node)
	node.call("attach", e2)
	node.call("set_pieces", metas)
	node.call("frame", PackedInt64Array(), 0.0, null)
	# Force 30 s log due and hold tables_mx_ from another thread
	var old_msec := Time.get_ticks_msec() - 40000
	node.set("_clamp_log_msec", old_msec)
	node.set("_frames_n", 42)
	node.native.call("debug_hold_tables", 150)
	var t0 := Time.get_ticks_usec()
	var empty_st: Dictionary = node.native.call("stats")
	var took_us := Time.get_ticks_usec() - t0
	_ok(empty_st.is_empty() and took_us < 50000,
		"stats_fast contended: native stats() returns {} without waiting (took %d us)" % took_us)
	# Drive _frame_pre while held: _clamp_log_msec must NOT advance and _frames_n must NOT reset to 0
	node.call("_frame_pre", PackedInt64Array(), 0.0, Vector4(-1.0e6, -1.0e6, 1.0e6, 1.0e6))
	_ok(int(node.get("_clamp_log_msec")) == old_msec and int(node.get("_frames_n")) >= 42,
		"stats_fast contended: _clamp_log_msec preserved & counters not reset on empty stats")
	node.native.call("debug_hold_wait")
	# Next frame after lock releases: _clamp_log_msec advances and _frames_n resets
	node.call("_frame_pre", PackedInt64Array(), 0.0, Vector4(-1.0e6, -1.0e6, 1.0e6, 1.0e6))
	_ok(int(node.get("_clamp_log_msec")) > old_msec and int(node.get("_frames_n")) == 0,
		"stats_fast uncontended retry: _clamp_log_msec advances & counters reset")
	node.call("clear")
	node.queue_free()


class FakeReadyWorld extends Node:
	var chunks := {}
	var _dirty := {}
	var _pending := {}
	var _partial := {}
	var _prep_jobs := {}
	var _terrain_q := 0

	func undrawn() -> int:
		return 0

	func terrain_queue_size() -> int:
		return _terrain_q


## Round-2: --belt-v2-log-periodic=off|on (default off, shutdown summary once) and --belt-truth-ready-strict=on|off
## (has_first_done() + BeltItems._truth_ready() chunk/build/v2 gating).
func _round2_log_periodic_and_ready_strict() -> void:
	var pieces := _chain([7100, 7101], [512, 512], 8, END_SINK)
	var metas := _metas([7100, 7101], [512, 512], 0.0, 0.0)
	var items := PackedInt64Array([7100, 64, 71001, 1, 1])
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e.call("set_window", 32)
	e.call("build", pieces, items, 10)

	# 1. --belt-v2-log-periodic=off (default): 30 s mid-run does NOT print or reset _frames_n; _exit_tree logs once
	var node: Node3D = BeltLinesDraw.new()
	_ok(not bool(node.get("log_periodic")), "round2: log_periodic defaults to false")
	node.set("async_skip", true)
	node.set("first_capture_worker", false)
	root.add_child(node)
	node.call("attach", e)
	_ok(not bool(node.call("has_first_done")), "round2: has_first_done false right after attach()")
	node.call("set_pieces", metas)
	node.call("frame", PackedInt64Array(), 10.0, null)
	_ok(bool(node.call("has_first_done")), "round2: has_first_done true after first frame()")
	node.set("_clamp_log_init", true)
	node.set("_clamp_log_msec", Time.get_ticks_msec() - 40000)
	node.set("_frames_n", 17)
	node.call("_frame_pre", PackedInt64Array(), 10.0, Vector4(-1.0e6, -1.0e6, 1.0e6, 1.0e6))
	_ok(int(node.get("_frames_n")) == 18 and not bool(node.get("_shutdown_logged")),
		"round2: log_periodic=false skips mid-run 30 s print & preserves _frames_n (%d)" % int(node.get("_frames_n")))
	# Shutdown emits once and resets _frames_n; second exit is a no-op
	node.call("_exit_tree")
	_ok(bool(node.get("_shutdown_logged")) and int(node.get("_frames_n")) == 0,
		"round2: _exit_tree emits summary once and resets _frames_n")
	node.set("_frames_n", 5)
	node.call("_exit_tree")
	_ok(int(node.get("_frames_n")) == 5, "round2: second _exit_tree does not re-log")
	node.call("clear")
	_ok(not bool(node.call("has_first_done")), "round2: clear() resets has_first_done to false")
	node.queue_free()

	# 2. --belt-truth-ready-strict=on|off on BeltItems._truth_ready()
	var was_strict: bool = BeltItems.truth_ready_strict
	var fake_world := FakeReadyWorld.new()
	var bi: Node3D = BeltItems.new()
	bi.world = fake_world
	bi.load_done_msec = 1234
	bi._load_seen = true
	bi._has_applied = true

	# Empty world.chunks: strict reports not ready (undrawn >= 1); off reports undrawn == 0
	BeltItems.truth_ready_strict = false
	var r_off: Dictionary = bi._truth_ready()
	_ok(bool(r_off["belts"]) and int(r_off["undrawn"]) == 0 and bool(r_off["applied"]),
		"round2: truth_ready_strict=off preserves old ready on empty chunks (%s)" % [r_off])
	BeltItems.truth_ready_strict = true
	var r_empty: Dictionary = bi._truth_ready()
	_ok(int(r_empty["undrawn"]) >= 1,
		"round2: truth_ready_strict=on rejects empty world.chunks (%s)" % [r_empty])

	# Non-empty chunks + dirty/terrain chunk still building -> not ready; once clean -> ready
	fake_world.chunks[Vector2i(0, 0)] = true
	fake_world._dirty[Vector2i(0, 0)] = true
	var r_dirty: Dictionary = bi._truth_ready()
	_ok(int(r_dirty["undrawn"]) >= 1,
		"round2: truth_ready_strict=on waits while world._dirty non-empty (%s)" % [r_dirty])
	fake_world._dirty.clear()
	fake_world._terrain_q = 2
	var r_terr: Dictionary = bi._truth_ready()
	_ok(int(r_terr["undrawn"]) >= 2,
		"round2: truth_ready_strict=on waits while terrain_queue_size > 0 (%s)" % [r_terr])
	fake_world._terrain_q = 0
	var r_clean: Dictionary = bi._truth_ready()
	_ok(bool(r_clean["belts"]) and int(r_clean["undrawn"]) == 0 and bool(r_clean["applied"]),
		"round2: truth_ready_strict=on ready once chunks loaded and build queues empty (%s)" % [r_clean])

	# With v2 active: requires _v2_draw.has_first_done() and matching generation
	var ad: RefCounted = BeltV2.new()
	var v2d: Node3D = BeltLinesDraw.new()
	root.add_child(v2d)
	bi._v2 = ad
	bi._v2_draw = v2d
	bi._v2_draw_gen = ad.generation
	v2d.call("attach", e)
	var r_v2_pre: Dictionary = bi._truth_ready()
	_ok(not bool(r_v2_pre["applied"]),
		"round2: truth_ready_strict=on waits for v2_draw.has_first_done() (%s)" % [r_v2_pre])
	v2d.call("set_pieces", metas)
	v2d.call("frame", PackedInt64Array(), 10.0, null)
	var r_v2_ok: Dictionary = bi._truth_ready()
	_ok(bool(r_v2_ok["applied"]) and int(r_v2_ok["undrawn"]) == 0 and bool(r_v2_ok["belts"]),
		"round2: truth_ready_strict=on ready after v2_draw draws first frame (%s)" % [r_v2_ok])

	# reset() clears load_done_msec and _load_seen when strict is on
	bi.reset()
	_ok(bi.load_done_msec == 0 and not bi._load_seen,
		"round2: reset() clears load_done_msec & _load_seen when truth_ready_strict=on")

	v2d.call("clear")
	v2d.queue_free()
	bi._v2 = null
	bi._v2_draw = null
	bi.free()
	fake_world.free()
	BeltItems.truth_ready_strict = was_strict


## (--belt-v2-draw-snap) Bit-identical parity between draw_snap=true and draw_snap=false across straight,
## curves, handovers, hold_back, ease, relabels, resyncs (late rewinds), view culling, and clear/re-attach.
func _draw_snap_parity() -> void:
	# Line 0 (straight -> sink) fed by line 1 (curve -> straight)
	var pieces := PackedInt64Array()
	pieces.append_array([8801, 256, 8, -1, END_SINK, SH_STRAIGHT])
	pieces.append_array([8802, 256, 8, 8801, END_DEAD, SH_STRAIGHT])
	pieces.append_array([8803, 256, 8, 8802, END_DEAD, SH_CURVE])
	var metas := PackedInt64Array()
	# Piece 8801: straight (0, 2) -> (1, 2)
	metas.append_array([8801, K_STRAIGHT, 256, 8, 0, 512, 128, 512, 256, 512])
	# Piece 8802: straight (1, 2) -> (2, 2)
	metas.append_array([8802, K_STRAIGHT, 256, 8, 256, 512, 384, 512, 512, 512])
	# Piece 8803: curve (2, 2) -> (3, 3)
	metas.append_array([8803, K_CURVE, 256, 8, 512, 512, 680, 560, 768, 768])
	var items := PackedInt64Array([
		8801, 128, 901, 1, 1,
		8802, 64, 902, 2, 2,
		8803, 100, 903, 1, 1,
	])

	var runs := []
	for snap_on: bool in [false, true]:
		var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
		e.call("set_window", 32)
		e.call("build", pieces, items, 0)
		var d: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
		if not _ok(d.has_method("set_draw_snap"), "BeltLinesDrawNative has set_draw_snap"):
			return
		d.call("set_draw_snap", snap_on)
		d.call("set_frame_index", true)
		d.call("set_back_hold", true)
		d.call("set_ease", true)
		d.call("attach", e)
		d.call("set_pieces", metas)
		d.call("set_height", 0.25)
		d.call("set_kind_full", 1, 2, 0.05, 0.07, true)
		d.call("set_kind_full", 2, 1, 0.08, 0.06, false)
		var bufs_out := []
		var pts_out := []
		# Advance through straight + curve + handover
		for t in range(1, 15):
			e.call("step_to", t)
			d.call("capture")
			d.call("frame", PackedInt64Array(), float(t) - 0.35)
			for k: int in d.call("keys"):
				bufs_out.append([k, d.call("buf", k)])
			pts_out.append(d.call("truth_points", PackedFloat32Array()))
		# Trigger a relabel
		d.call("relabel", 901, 903)
		d.call("frame", PackedInt64Array(), 14.2)
		for k: int in d.call("keys"):
			bufs_out.append([k, d.call("buf", k)])
		# Trigger a late rewind (resync) + backward shift (exercises hold_back)
		e.call("shift", 12, 8802, 64, 24)
		e.call("step_to", 16)
		d.call("capture")
		d.call("frame", PackedInt64Array(), 14.5)
		d.call("frame", PackedInt64Array(), 15.0)
		for k: int in d.call("keys"):
			bufs_out.append([k, d.call("buf", k)])
		# Trigger a forward shift (exercises ease)
		e.call("shift", 14, 8801, 32, -40)
		e.call("step_to", 18)
		d.call("capture")
		d.call("frame", PackedInt64Array(), 16.25)
		for k: int in d.call("keys"):
			bufs_out.append([k, d.call("buf", k)])
		# View culling on/off
		d.call("set_view", -10.0, -10.0, -5.0, -5.0)
		d.call("frame", PackedInt64Array(), 16.5)
		pts_out.append(d.call("truth_points", PackedFloat32Array()))
		d.call("clear_view")
		d.call("frame", PackedInt64Array(), 16.75)
		pts_out.append(d.call("truth_points", PackedFloat32Array()))
		# Clear and verify empty
		d.call("clear")
		pts_out.append(d.call("truth_points", PackedFloat32Array()))
		var st: Dictionary = d.call("stats")
		if snap_on:
			_ok(bool(st.get("draw_snap", false)), "draw_snap parity: stats().draw_snap == true")
			_ok(int(st.get("snap_publishes", 0)) >= 3, "draw_snap parity: snap_publishes >= 3 (%d)" % int(st.get("snap_publishes", 0)))
		runs.append([bufs_out, pts_out])

	_ok(runs[0][0] == runs[1][0], "draw_snap=true produces bit-identical buffers to draw_snap=false across curves/handovers/relabel/resync/hold_back/ease")
	_ok(runs[0][1] == runs[1][1], "draw_snap=true produces identical truth_points to draw_snap=false (including view cull + clear)")


## (--belt-v2-draw-snap) With tables_mx_ held for 120 ms (simulating worker capture), frame() and truth_points()
## run lock-free in < 20 ms with 0 skips, 0 lock waits, and advancing item positions.
func _draw_snap_lockfree_held() -> void:
	var keys := [8901, 8902, 8903]
	var lengths := [256, 256, 256]
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e.call("set_window", 32)
	e.call("build", _chain(keys, lengths, 8, END_SINK), _items_at([600, 400, 200], [101, 102, 103], keys, lengths), 0)
	var d: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	d.call("set_draw_snap", true)
	d.call("set_frame_skip", true)
	d.call("attach", e)
	d.call("set_pieces", _metas(keys, lengths, 0.0, 12.0))
	d.call("set_height", 0.15)
	d.call("capture")
	e.call("step_to", 10)
	d.call("capture")
	d.call("frame", PackedInt64Array([0]), 4.0)
	d.call("reset_stats")

	# Hold tables_mx_ for 120 ms on another thread, then draw 3 advancing fractional frames + truth_points()
	d.call("debug_hold_tables", 120)
	var t0 := Time.get_ticks_usec()
	var ch1: Array = d.call("frame", PackedInt64Array([0]), 4.25)
	var b1: PackedFloat32Array = d.call("buf", (d.call("keys") as Array)[0]).duplicate()
	var tp1: Array = d.call("truth_points", PackedFloat32Array())
	var ch2: Array = d.call("frame", PackedInt64Array([0]), 4.50)
	var b2: PackedFloat32Array = d.call("buf", (d.call("keys") as Array)[0]).duplicate()
	var ch3: Array = d.call("frame", PackedInt64Array([0]), 4.75)
	var b3: PackedFloat32Array = d.call("buf", (d.call("keys") as Array)[0]).duplicate()
	var tp3: Array = d.call("truth_points", PackedFloat32Array())
	var elapsed_us := Time.get_ticks_usec() - t0
	d.call("debug_hold_wait")

	var st: Dictionary = d.call("stats")
	_ok(elapsed_us < 20000, "draw_snap held(120ms): 3 frames + 2 truth_points took %d us (< 20 ms)" % elapsed_us)
	_ok(not ch1.is_empty() and not ch2.is_empty() and not ch3.is_empty(),
		"draw_snap held(120ms): all 3 frames returned non-empty buffers")
	_ok(b1 != b2 and b2 != b3, "draw_snap held(120ms): item positions advance across held frames")
	_ok(not tp1.is_empty() and not tp3.is_empty() and tp1 != tp3,
		"draw_snap held(120ms): truth_points() returns lock-free advancing positions")
	_ok(int(st.get("frame_skips", -1)) == 0 and int(st.get("lock_waits", -1)) == 0,
		"draw_snap held(120ms): 0 frame_skips (%s) and 0 lock_waits (%s)" % [str(st.get("frame_skips")), str(st.get("lock_waits"))])


## BeltLinesDraw._last_uploaded: truth_points() returns cached _last_truth whenever an async frame_begin()
## has not yet uploaded (regardless of frame_skip), and returns fresh points once frame_end() uploads.
func _truth_points_last_uploaded() -> void:
	var keys := [8951, 8952]
	var lengths := [256, 256]
	for skip_flag: bool in [false, true]:
		var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
		e.call("set_window", 32)
		e.call("build", _chain(keys, lengths, 8, END_SINK), _items_at([400, 200], [201, 202], keys, lengths), 0)
		var w := "frame_skip=%s" % str(skip_flag)
		var node: Node3D = BeltLinesDraw.new()
		root.add_child(node)
		node.set("frame_skip", skip_flag)
		node.set("frame_nowait", true)
		node.call("set_pipe_depth", 0)
		node.call("attach", e)
		node.call("set_pieces", _metas(keys, lengths, 0.0, 20.0))
		node.call("set_height", 0.1)
		node.call("frame", PackedInt64Array([0]), 0.0, null)
		e.call("step_to", 10)
		node.call("frame", PackedInt64Array([0]), 2.0, null)
		var tp_init: Array = node.call("truth_points", PackedFloat32Array())
		_ok(not tp_init.is_empty(), "truth_last_uploaded (%s): initial truth_points populated" % w)
		# Begin async frame at tick 6.0 (different positions), let pool task finish WITHOUT calling frame_end()
		node.call("frame_begin", PackedInt64Array([0]), 6.0, null)
		var tid: int = int(node.get("_task"))
		var tries := 0
		while ((tid >= 0 and not WorkerThreadPool.is_task_completed(tid))
				or (bool(node.get("_task_cpp")) and not bool(node.native.call("gpu_worker_ready")))) and tries < 200:
			OS.delay_msec(2)
			tries += 1
		# Not uploaded yet: truth_points() must still return tp_init (what is actually on screen)
		var tp_unup: Array = node.call("truth_points", PackedFloat32Array())
		_ok(tp_unup == tp_init, "truth_last_uploaded (%s): before frame_end() upload, truth_points() returns _last_truth" % w)
		# Now upload via frame_end(): truth_points() must advance
		var finished: bool = bool(node.call("frame_end"))
		var tp_after: Array = node.call("truth_points", PackedFloat32Array())
		_ok(finished and not tp_after.is_empty() and tp_after != tp_init,
			"truth_last_uploaded (%s): after frame_end() upload, truth_points() returns updated positions" % w)
		# Miss one upload deadline, then let each subsequent job finish early.
		# A late upload and the new one must never overwrite each other before display.
		node.call("frame_begin", PackedInt64Array([0]), 7.0, null)
		node.call("_join")
		for next_tick in [8.0, 9.0, 10.0]:
			node.call("frame_begin", PackedInt64Array([0]), next_tick, null)
			node.call("_join")
			_ok(bool(node.call("frame_end")), "late upload reported to the caller")
			node.call("truth_points", PackedFloat32Array())
			_ok(node.get("presented_tick") == next_tick - 1.0, "one presentation per frame at %s (%s)" % [next_tick, w])
			_ok(node.get("truth_tick") == next_tick - 1.0, "truth tracks the visible item at %s (%s)" % [next_tick, w])
		_ok(bool(node.call("frame_end")) and node.get("presented_tick") == 10.0, "last completed sample drains once")
		node.call("clear")
		node.queue_free()


## (Review regression #1) Atomic (EvalSnap, GeoSnap) across patch_keep() + sync_geo()/refresh_geo_held():
## mid-patch geo refresh must NOT publish a post-patch piece_seq GeoSnap ahead of published_snap_.
func _draw_snap_patch_geo_atomic() -> void:
	var keys := [9101, 9102]
	var lens := [256, 256]
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e.call("set_window", 32)
	e.call("build", _chain(keys, lens, 8, END_DEAD), _items_at([200], [401], keys, lens), 0)
	var d: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	d.call("set_draw_snap", true)
	d.call("set_back_hold", false)
	d.call("set_ease", false)
	d.call("attach", e)
	e.call("set_capture", d)
	d.call("set_pieces", _metas(keys, lens, 0.0, 10.0))
	d.call("set_height", 0.1)
	d.call("capture")
	e.call("step_to", 4)
	d.call("capture")
	d.call("frame", PackedInt64Array(), 2.0)
	var b0: PackedFloat32Array = d.call("buf", (d.call("keys") as Array)[0])
	_ok(b0.size() >= 16 and absf(b0[11] - 10.0) < 0.05,
		"draw_snap patch_geo_atomic: pre-patch z is 10.0 (got %.3f)" % (b0[11] if b0.size() >= 16 else -1.0))

	# Simulate patch_keep() + sync_geo()/refresh_geo_held(): changes piece_seq (adds 9103 & updates 9101 meta to z=30.0)
	# without running the post-patch capture() yet.
	var metas_z30 := _metas([9101, 9102, 9103], [256, 256, 256], 0.0, 30.0)
	d.call("update_pieces", metas_z30)
	var patch_pcs := PackedInt64Array([
		9101, 256, 8, -1, END_DEAD, SH_STRAIGHT,
		9103, 256, 8, 9102, END_DEAD, SH_STRAIGHT,
	])
	var pr: int = int(e.call("patch", patch_pcs, PackedInt64Array(), PackedInt64Array(), PackedInt64Array(), 4))
	_ok(pr == 0, "draw_snap patch_geo_atomic: patch() succeeded incrementally (res=%d)" % pr)
	# Frame BEFORE post-patch capture(): must still evaluate pre-patch EvalSnap on pre-patch GeoSnap (z=10.0)
	d.call("frame", PackedInt64Array(), 2.5)
	var b_mid: PackedFloat32Array = d.call("buf", (d.call("keys") as Array)[0])
	_ok(b_mid.size() >= 16 and absf(b_mid[11] - 10.0) < 0.05,
		"draw_snap patch_geo_atomic: mid-patch frame keeps pre-patch GeoSnap z=10.0 (got %.3f)" % (b_mid[11] if b_mid.size() >= 16 else -1.0))
	# After post-patch capture(), EvalSnap + GeoSnap publish atomically together (z=30.0)
	e.call("step_to", 6)
	d.call("capture")
	d.call("frame", PackedInt64Array(), 5.0)
	var b_post: PackedFloat32Array = d.call("buf", (d.call("keys") as Array)[0])
	_ok(b_post.size() >= 16 and absf(b_post[11] - 30.0) < 0.05,
		"draw_snap patch_geo_atomic: post-patch capture publishes new GeoSnap z=30.0 (got %.3f)" % (b_post[11] if b_post.size() >= 16 else -1.0))
	e.call("set_capture", null)


## (Review regression #2) snap_prune_locked(t0) runs consolidate(t0) LAST so a block retired by consolidation
## keeps its 2-tick grace window and an item that left that block at t0+1 does NOT vanish at t0 / t0+0.5.
func _draw_snap_consolidate_leave() -> void:
	var keys := [9201, 9202]
	var lens := [512, 512]
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e.call("set_window", 32)
	# 3 standing items at front (block A, size 3) + 2 rear items (block B, size 2) that join behind block A at tick 3
	var it := _items_at([0, 64, 128, 216, 280], [301, 302, 303, 304, 305], keys, lens)
	e.call("build", _chain(keys, lens, 8, END_DEAD), it, 0)
	var d: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	d.call("set_draw_snap", true)
	d.call("set_back_hold", false)
	d.call("set_ease", false)
	d.call("attach", e)
	d.call("set_pieces", _metas(keys, lens, 0.0, 15.0))
	d.call("capture")
	e.call("step_to", 10)
	d.call("capture")
	# Draw at t0=10 so frame_t0_ becomes 10
	d.call("frame", PackedInt64Array([0]), 10.0)
	# Remove uid 304 (from block B) at t0+1 = 11 while uid 305 remains in block B, then step to 12 and capture
	# (triggers snap_prune_locked(10): block B consolidates into block A)
	e.call("take", 11, 304, 9201)
	e.call("step_to", 12)
	d.call("capture")
	# At t=10.0 and t=10.5, uid 304 must still be drawn (not vanished by premature dead-block pruning)
	var has_uid := func(arr: PackedFloat64Array, uid: int) -> bool:
		for i in range(0, arr.size(), 7):
			if int(arr[i]) == uid:
				return true
		return false
	d.call("frame", PackedInt64Array([0]), 10.0)
	var at10: PackedFloat64Array = d.call("items_at", 10.0, PackedInt64Array([0]))
	d.call("frame", PackedInt64Array([0]), 10.5)
	var at105: PackedFloat64Array = d.call("items_at", 10.5, PackedInt64Array([0]))
	d.call("frame", PackedInt64Array([0]), 11.0)
	var at11: PackedFloat64Array = d.call("items_at", 11.0, PackedInt64Array([0]))
	_ok(at10.size() == 35 and has_uid.call(at10, 304),
		"draw_snap consolidate_leave: uid 304 still visible at t0=10.0 (count=%d)" % (at10.size() / 7))
	_ok(at105.size() == 35 and has_uid.call(at105, 304),
		"draw_snap consolidate_leave: uid 304 still visible at t0+0.5=10.5 (count=%d)" % (at105.size() / 7))
	_ok(at11.size() == 28 and not has_uid.call(at11, 304),
		"draw_snap consolidate_leave: uid 304 gone at t0+1=11.0 (count=%d)" % (at11.size() / 7))


## (Review regression #3) set_draw_snap(true) -> capture() -> set_draw_snap(false) with frame_index=true:
## toggling clears index_ok_ so legacy frame() never reads stale lr_/evm_ indices after recs_ grew.
func _draw_snap_toggle_index_ok() -> void:
	var keys := [9301, 9302]
	var lens := [512, 512]
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e.call("set_window", 32)
	e.call("build", _chain(keys, lens, 8, END_DEAD), _items_at([64, 128], [501, 502], keys, lens), 0)
	var d: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	d.call("set_frame_index", true)
	d.call("set_draw_snap", false)
	d.call("attach", e)
	d.call("set_pieces", _metas(keys, lens, 0.0, 25.0))
	d.call("capture")
	d.call("frame", PackedInt64Array([0]), 0.0)
	# Switch draw_snap on, add 3 new items and capture (skips legacy build_index())
	d.call("set_draw_snap", true)
	e.call("put", 2, 9302, 100, 503, 1, 1)
	e.call("put", 3, 9302, 200, 504, 1, 1)
	e.call("put", 4, 9302, 300, 505, 1, 1)
	e.call("step_to", 6)
	d.call("capture")
	# Switch draw_snap off and immediately call legacy frame() WITHOUT calling capture() first
	d.call("set_draw_snap", false)
	var ch: Array = d.call("frame", PackedInt64Array([0]), 5.5)
	var tp: Array = d.call("truth_points", PackedFloat32Array())
	var total_pts := 0
	for entry: Array in tp:
		total_pts += (entry[1] as PackedInt32Array).size() / 2
	_ok(not ch.is_empty() and total_pts == 5,
		"draw_snap toggle_index_ok: legacy frame() after draw_snap off draws all 5 items cleanly (got %d)" % total_pts)


## (Fix 1, --belt-v2-resync-prune=on|off) When items leave a moving line before resync tick R while trailing items keep
## their shared DBlock alive, resync_prune=on retires the zombie records at R (0 stacked at place=0, resync_zombies>0),
## whereas resync_prune=off leaves them on the surviving DBlock clamped to place=0 forever.
func _resync_prune() -> void:
	for prune_on: bool in [false, true]:
		var keys := [9401, 9402, 9403, 9404]
		var lens := [256, 256, 256, 256]
		var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
		e.call("set_window", 16)
		# 6 PACKED items in ONE moving DBlock on a sink line (speed 8): items 701..702 drain by tick 24 (before R=26),
		# while 703..706 stay on the SAME surviving DBlock at R=26!
		var it := _items_at([128, 192, 256, 320, 384, 448], [701, 702, 703, 704, 705, 706], keys, lens)
		e.call("build", _chain(keys, lens, 8, END_SINK), it, 0)
		var d: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
		d.call("set_draw_snap", true)
		d.call("set_resync_prune", prune_on)
		d.call("set_back_hold", false)
		d.call("set_ease", false)
		d.call("attach", e)
		d.call("set_pieces", _metas(keys, lens, 0.0, 35.0))
		d.call("capture")
		# Step to 4 and capture -> all 6 items live on the SAME moving DBlock
		e.call("step_to", 4)
		d.call("capture")
		# Step past the rewind window (to 42; window=16 -> R=26, resync=true).
		# Items 701 and 702 drained around ticks 16..24 (before R=26), while 703..706 are still on the SAME DBlock at R=26!
		e.call("step_to", 42)
		d.call("capture")
		d.call("frame", PackedInt64Array([0]), 30.0)
		var at30: PackedFloat64Array = d.call("items_at", 30.0, PackedInt64Array([0]))
		var uids := []
		var at_zero := 0
		for i in range(0, at30.size(), 7):
			uids.append(int(at30[i]))
			if float(at30[i + 2]) <= 0.01:
				at_zero += 1
		var st: Dictionary = d.call("stats")
		if prune_on:
			_ok(not uids.has(701) and not uids.has(702) and uids.size() == 4 and at_zero == 0,
				"resync_prune=on: zombies 701/702 pruned at R (uids=%s at_zero=%d)" % [uids, at_zero])
			_ok(int(st.get("resync_zombies", 0)) >= 2,
				"resync_prune=on: resync_zombies counted (%s)" % [st.get("resync_zombies", 0)])
		else:
			_ok((uids.has(701) or uids.has(702)) and at_zero >= 1,
				"resync_prune=off: reproduces zombie record(s) clamped at place=0 (uids=%s at_zero=%d)" % [uids, at_zero])


## (Fix 4b, --belt-v2-draw-back-cap=<n>) With default back_cap=56, a 1-slot backward jump (+64) is NOT held on top of
## place=0 (prevents freezing over an occupied slot), while sub-slot jitter (+40) IS held; back_cap=256 restores legacy hold.
func _draw_back_cap() -> void:
	for cap: float in [56.0, 256.0]:
		for snap_on: bool in [false, true]:
			var keys := [9501, 9502]
			var lens := [512, 512]
			var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
			e.call("set_window", 32)
			e.call("build", _chain(keys, lens, 8, END_DEAD), _items_at([0], [801], keys, lens), 0)
			var d: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
			d.call("set_smooth_mode", "legacy")
			d.call("set_draw_snap", snap_on)
			d.call("set_back_hold", true)
			d.call("set_back_cap", cap)
			d.call("set_ease", false)
			d.call("attach", e)
			d.call("set_pieces", _metas(keys, lens, 0.0, 45.0))
			d.call("capture")
			e.call("step_to", 5)
			d.call("capture")
			d.call("frame", PackedInt64Array([0]), 4.0)
			# Jump item 801 backward by +64 (1 full item slot) while new item 802 occupies place=0
			e.call("take", 5, 801, 9501)
			e.call("put", 5, 9501, 0, 802, 1, 1)
			e.call("put", 5, 9501, 64, 801, 1, 1)
			e.call("step_to", 8)
			d.call("capture")
			d.call("frame", PackedInt64Array([0]), 6.0)
			var dr: Array = _drawn(d, 6.0)
			var got: Dictionary = dr[0]
			var pl801 := float((got[801] as Array)[1]) if got.has(801) else -1.0
			if cap < 64.0:
				_ok(absf(pl801 - 64.0) < 0.5,
					"draw_back_cap=%.0f snap=%s: +64 jump not held on top of place=0 (pl801=%.2f)" % [cap, snap_on, pl801])
			else:
				_ok(pl801 < 10.0,
					"draw_back_cap=%.0f snap=%s: legacy 256 holds +64 jump at place=0 (pl801=%.2f)" % [cap, snap_on, pl801])
	for snap_s: bool in [false, true]:
		var ks := [9503, 9504]
		var ls := [512, 512]
		var es: RefCounted = ClassDB.instantiate("BeltLinesNative")
		es.call("set_window", 32)
		es.call("build", _chain(ks, ls, 8, END_DEAD), _items_at([0], [811], ks, ls), 0)
		var ds: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
		ds.call("set_draw_snap", snap_s)
		ds.call("attach", es)
		ds.call("set_pieces", _metas(ks, ls, 0.0, 45.0))
		ds.call("capture")
		es.call("step_to", 5)
		ds.call("capture")
		ds.call("frame", PackedInt64Array([0]), 4.0)
		es.call("take", 5, 811, 9503)
		es.call("put", 5, 9503, 0, 812, 1, 1)
		es.call("put", 5, 9503, 64, 811, 1, 1)
		es.call("step_to", 8)
		ds.call("capture")
		ds.call("frame", PackedInt64Array([0]), 6.0)
		var drs: Array = _drawn(ds, 6.0)
		var gs: Dictionary = drs[0]
		var pl811 := float((gs[811] as Array)[1]) if gs.has(811) else -1.0
		_ok(absf(pl811 - 64.0) < 0.5, "strict back_cap+neighbor guard snap=%s: refuses overlap over neighbor at 0 (pl811=%.2f)" % [snap_s, pl811])


## (v2-bus-frozen, --belt-v2-capture-coalesce) jobs queued together on the worker: with coalescing a job with another
## plain job behind it leaves the drawing's capture to that one (counted in async_stats caps_skipped), the tables end at
## the last job's tick all the same and draw the same buffers as capturing every job; with 0 (off) every job captures.
func _capture_coalesce() -> void:
	var keys := [9801, 9802, 9803]
	var lengths := [256, 256, 256]
	var bufs := []
	for coal: int in [0, 24]:
		var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
		if not _ok(e.has_method("set_capture_coalesce"), "BeltLinesNative has set_capture_coalesce"):
			return
		e.call("set_window", 32)
		e.call("build", _chain(keys, lengths, 8, END_DEAD), _items_at([600, 400, 200], [91, 92, 93], keys, lengths), 0)
		e.call("set_capture_coalesce", coal)
		var d: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
		d.call("attach", e)
		d.call("set_pieces", _metas(keys, lengths, 0.0, 46.0))
		d.call("set_height", 0.1)
		d.call("capture")
		e.call("set_capture", d)
		e.call("set_defer", true)
		for i in range(1, 13):
			e.call("observe_wire_async", [], i * 2)  # (12 updates staged, queued together by the kick)
		e.call("kick")
		e.call("wait")
		var st: Dictionary = e.call("async_stats")
		var skipped := int(st.get("caps_skipped", -1))
		if coal == 0:
			_ok(skipped == 0, "capture_coalesce off: every job captured (%d left)" % skipped)
		else:
			_ok(skipped >= 6, "capture_coalesce 24: captures left to the next queued job (%d of 12)" % skipped)
		_ok(int(d.call("captured_tick")) == 24, "capture_coalesce %d: the tables end at the last job's tick (%d)" % [coal, int(d.call("captured_tick"))])
		var out := []
		for t: float in [22.5, 23.0, 23.75]:
			d.call("frame", PackedInt64Array([0]), t)
			for k: int in d.call("keys"):
				out.append(d.call("buf", k))
		bufs.append(out)
		e.call("set_capture", null)
	_ok(bufs.size() == 2 and bufs[0] == bufs[1] and not (bufs[0] as Array).is_empty(), "capture_coalesce: the same buffers as capturing every job")


## (v2-bus-frozen, --belt-v2-draw-clock=follow) the drawn tick with the tables captured in 6-tick steps 30-40 ticks
## behind the game's clock (the bus with the worker behind): the old cut drew at the captured tick, standing 5 frames
## in 6; follow keeps a delay, so the drawn tick moves on nearly every frame, never backwards and never within
## draw_edge of the captured tick.
func _follow_clock() -> void:
	var node: Node3D = BeltLinesDraw.new()
	if not _ok(node.has_method("follow_tick"), "belt_lines_draw.gd has follow_tick"):
		node.free()
		return
	var prev := -1.0e18
	var moved := 0
	var back := 0
	var over := 0
	var old_moved := 0
	var old_prev := -1.0e18
	var n := 0
	for f in range(0, 900):
		var target := 1000.0 + float(f)
		var lag := 30.0 + 10.0 * float((f / 97) % 2)
		var ct := floorf((target - lag) / 6.0) * 6.0
		var t: float = node.call("follow_tick", target, ct)
		var t_old := minf(target, ct)
		if f >= 300:
			n += 1
			if t > prev + 0.01:
				moved += 1
			if t < prev - 1e-6:
				back += 1
			if t > ct - float(node.get("draw_edge")) + 1e-6:
				over += 1
			if t_old > old_prev + 0.01:
				old_moved += 1
		prev = t
		old_prev = t_old
	_ok(old_moved * 3 < n, "follow_clock: the old cut stood most frames (%d of %d moved)" % [old_moved, n])
	_ok(moved * 10 >= n * 9, "follow_clock: the drawn tick moves on nearly every frame (%d of %d)" % [moved, n])
	_ok(back == 0, "follow_clock: never drawn backwards (%d)" % back)
	_ok(over == 0, "follow_clock: never within draw_edge of the captured tick (%d)" % over)
	node.free()


## At 120 fps a late capture used to freeze the whole science line at the target edge, then release
## accumulated ticks at once. A prolonged outage must still stop before the newest records.
func _follow_clock_subtick() -> void:
	for align_on: bool in [false, true]:
		var node: Node3D = BeltLinesDraw.new()
		_ok(bool(node.call("get_clock_align")) == true or not align_on,
			"follow_clock_subtick: default clock_align is true")
		node.call("set_clock_align", align_on)
		node.call("follow_tick", 1000.0, 1000.0)
		var prev: float = node.call("follow_tick", 1006.0, 1018.0)
		var stalled := 0
		var stalled_reserve := 0
		var outside := 0
		var bursts := 0
		var back := 0
		var max_t := prev
		var max_step := 0.0
		for f in range(1, 301):
			var target := 1006.0 + 0.5 * float(f)
			var ct := 1018.0 if f <= 16 else target + 18.0
			var t: float = node.call("follow_tick", target, ct)
			var advance := t - prev
			max_step = maxf(max_step, advance)
			if f <= 12 and advance < 0.4375 - 1e-6:
				stalled += 1
			if f >= 13 and f <= 16:
				max_t = maxf(max_t, t)
				if advance < 0.1:
					stalled_reserve += 1
			if align_on:
				if t > ct + 1e-6 or advance < -1e-6:
					outside += 1
			else:
				if t > ct - 6.0 + 1e-6 or advance < -1e-6:
					outside += 1
				if f > 16 and absf(advance - 0.5) > 0.0625 + 1e-6:
					bursts += 1
			if advance < -1e-6:
				back += 1
			prev = t
		if not align_on:
			_ok(stalled == 0, "follow_clock(off): keep moving during a late capture (%d)" % stalled)
			_ok(outside == 0, "follow_clock(off): retain six ticks of captured history, never move back (%d)" % outside)
			_ok(bursts == 0, "follow_clock(off): recover at most 1/8 of each fractional tick step (%d)" % bursts)
			_ok(absf(prev - 1156.0) < 1e-6, "follow_clock(off): recover to the target after the stall")
		else:
			_ok(stalled == 0 and stalled_reserve == 0 and max_t > 1012.5,
				"follow_clock(align=on): advances smoothly into (ct-6, ct] without reserve stall (max_t=%.3f)" % max_t)
			_ok(outside == 0 and back == 0 and max_step <= 4.0 + 1e-6,
				"follow_clock(align=on): enforces <= ct, monotonic, and step<=4 (out=%d, back=%d, max_step=%.3f)" % [outside, back, max_step])
			_ok(absf(prev - 1156.0) < 1e-6, "follow_clock(align=on): converges cleanly to target (got %.3f)" % prev)
		node.free()


## (v2-bus-holes, --belt-v2-draw-catchup) After a join the engine's worker is far behind (the tables captured 400
## ticks back, under the old 600-tick jump), then catches up; the follow clock's delay came down a quarter tick a frame, so the drawn tick stayed
## hundreds of ticks behind the tables for about 20 s. With the catch-up it is within 40 ticks of them about 2 s after
## (the delay's 2 s peak window), small drifts still slewed (never more than a quarter tick a frame under 30 ticks).
func _draw_catchup() -> void:
	for on in [true, false]:
		var node: Node3D = BeltLinesDraw.new()
		if not on:
			node.set("draw_catchup", -1.0)
		var behind_frames := 0
		var big_step := 0
		var prev := -1.0e18
		for f in range(0, 1800):
			var target := 1000.0 + float(f)
			var lag := 400.0 if f < 200 else 30.0 + 10.0 * float((f / 97) % 2)
			var ct := floorf((target - lag) / 6.0) * 6.0
			var t: float = node.call("follow_tick", target, ct)
			if f >= 200 and t < ct - 52.0:
				behind_frames += 1
			if f >= 700 and prev > -1.0e17 and t - prev > 2.5:
				big_step += 1
			prev = t
		if on:
			_ok(behind_frames <= 150, "draw_catchup(on): within 40 ticks of the tables %d frames after the worker caught up" % behind_frames)
			_ok(big_step == 0, "draw_catchup(on): no jumps once caught up (%d)" % big_step)
		else:
			_ok(behind_frames > 1000, "draw_catchup(off): the old slew stayed far behind (%d frames)" % behind_frames)
		node.free()


## (v2-bus-holes, --belt-v2-draw-floor) Tables laid whole again (a new engine generation's attach, a capture that starts
## them over) hold every item from that capture's tick only and nothing is drawn before it; the follow clock was
## still 20-30 ticks behind, so every v2 item vanished until it got there. Native: tables_from() is that tick and
## nothing is drawn before it. Clock: with the floor the drawn tick never falls before it; without (old) it does.
func _draw_floor() -> void:
	var keys := [9501, 9502]
	var lens := [1024, 1024]
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e.call("set_window", 32)
	e.call("build", _chain(keys, lens, 8, END_DEAD), _items_at([300, 600, 900, 1500], [601, 602, 603, 604], keys, lens), 0)
	e.call("step_to", 40)
	var d: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	if not _ok(d.has_method("tables_from"), "draw_floor: BeltLinesDrawNative.tables_from"):
		return
	d.call("attach", e)
	d.call("set_pieces", _metas(keys, lens, 0.0, 10.0))
	d.call("set_height", 0.1)
	_ok(int(d.call("tables_from")) < -1000000000, "draw_floor: no tables before the first capture")
	d.call("capture")
	var tf := int(d.call("tables_from"))
	_ok(tf == 40, "draw_floor: tables laid whole at the capture's tick (%d)" % tf)
	var before: int = _drawn(d, 30.0)[1]
	var at: int = _drawn(d, 40.0)[1]
	_ok(before == 0 and at == 4, "draw_floor: nothing drawn before the tables' first tick (%d at 30, %d at 40)" % [before, at])
	e.call("step_to", 46)
	d.call("capture")
	_ok(int(d.call("tables_from")) == 40, "draw_floor: a plain capture keeps the tables' first tick")
	# the follow clock with captures 30-40 ticks behind the game's clock, then the tables laid again at ct
	for floor_on in [true, false]:
		var node: Node3D = BeltLinesDraw.new()
		var worst := 1.0e18
		for f in range(0, 400):
			var target := 1000.0 + float(f)
			var ct := floorf((target - 30.0) / 6.0) * 6.0
			var tfl := -1.0e18
			if f >= 300:
				tfl = 1266.0  # (the tables laid again at frame 300's capture tick, as tables_from gives it)
			var t: float = node.call("follow_tick", target, ct, tfl) if floor_on else node.call("follow_tick", target, ct)
			if f >= 300:
				worst = minf(worst, t - tfl)
		if floor_on:
			_ok(worst >= 0.0, "draw_floor(tables): never drawn before the tables' first tick (worst %.2f)" % worst)
		else:
			_ok(worst < -5.0, "draw_floor(old): the follow clock drew before them (every item gone; worst %.2f)" % worst)
		node.free()


## (items-move, --belt-v2-meta-relay) The C++ adapter (run_v2_sync / run_patch_async) hands a patch's keys to the
## drawing (update_pieces) only after the engine's patch laid those pieces: with the relay on they get their geometry
## when the meta arrives; off (before) they kept none and their items were drawn nowhere near the belt.
func _meta_after_patch(on: bool) -> void:
	var keys := [9401, 9402]
	var lens := [256, 256]
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e.call("set_window", 32)
	e.call("build", _chain(keys, lens, 8, END_DEAD), _items_at([200], [501], keys, lens), 0)
	var d: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	if d.has_method("set_meta_relay"):
		d.call("set_meta_relay", on)
	d.call("attach", e)
	e.call("set_capture", d)
	d.call("set_pieces", _metas(keys, lens, 0.0, 10.0))
	d.call("set_height", 0.1)
	d.call("capture")
	e.call("step_to", 4)
	d.call("capture")
	# the patch first (a new piece behind the line), its meta after, as run_v2_sync's caller does
	var pr: int = int(e.call("patch", PackedInt64Array([9403, 256, 8, 9402, END_DEAD, SH_STRAIGHT]), PackedInt64Array(),
			PackedInt64Array(), PackedInt64Array(), 4))
	_ok(pr == 0, "meta_after_patch(%s): patch() incremental (res=%d)" % [on, pr])
	d.call("capture")
	d.call("update_pieces", _metas([9401, 9402, 9403], [256, 256, 256], 0.0, 10.0))
	e.call("step_to", 6)
	d.call("capture")
	d.call("frame", PackedInt64Array(), 5.0)
	var ng := str(d.call("debug_nogeo"))
	var missing := int(ng.get_slice(" total ", 1)) if ng.contains(" total ") else -1
	if on:
		_ok(missing == 0, "meta_after_patch(on): every piece has geometry after its late meta (%s)" % ng)
	else:
		_ok(missing == 1, "meta_after_patch(off): the late piece keeps no geometry as before (%s)" % ng)
	e.call("set_capture", null)

## Replaying only the first line retires its draw block. A later record for the
## same ID belongs to the second line and must survive. The earlier interval
## cannot follow the retired slot onto a new plate.
func _retired_history() -> void:
	for snap in [false, true]:
		var pieces := _chain([9701], [256], 8, END_DEAD) + _chain([9702], [256], 8, END_DEAD)
		var meta := _metas([9701], [256], 0.0, 1.0) + _metas([9702], [256], 0.0, 2.0)
		var net := [pieces, PackedInt64Array(), meta]
		var e := _engine(net, 100)
		var d := _draw(e, net)
		d.call("set_draw_snap", snap)
		d.call("set_resync_touched", true)
		d.call("capture")
		e.call("put", 101, 9701, 192, 71, 7, 1)
		e.call("take", 102, 71, 9701)
		e.call("put", 103, 9702, 192, 71, 7, 1)
		e.call("step_to", 104)
		d.call("capture")
		e.call("take", 101, 71, 9701)
		e.call("put", 105, 9701, 128, 72, 9, 1)
		e.call("step_to", 105)
		d.call("capture")
		var old: PackedFloat64Array = d.call("items_at", 101.0, PackedInt64Array())
		_ok(old.is_empty(), "retired block cannot draw a later plate at the old tick (snap=%s)" % snap)
		_ok(_same(_engine_places(e), d, 105.0, "live items after slot reuse"), "both current lines survive (snap=%s)" % snap)

## Startup can accumulate more than a rewind window of corrections before the
## first frame. A removed item must not remain visible until its eventual return.
func _warm_history() -> void:
	var pieces := _chain([9701], [256], 8, END_DEAD) + _chain([9702], [256], 8, END_DEAD)
	var meta := _metas([9701], [256], 0.0, 1.0) + _metas([9702], [256], 0.0, 2.0)
	var net := [pieces, PackedInt64Array(), meta]
	var e := _engine(net, 100)
	var d := _draw(e, net)
	d.call("set_hist_keep", true)
	d.call("capture")
	e.call("put", 101, 9701, 192, 71, 7, 1)
	e.call("take", 102, 71, 9701)
	e.call("put", 145, 9702, 192, 71, 7, 1)
	for tick in [103, 123, 146]:
		e.call("step_to", tick)
		d.call("capture")
	for k in 12:
		_ok(d.call("debug_push_entry", 71, 147 + k, 8), "churn the new block before playback")
	var gap: PackedFloat64Array = d.call("items_at", 140.0, PackedInt64Array())
	_ok(gap.is_empty(), "expired position cannot fill the interval before return")
	_ok(_drawn(d, 150.0)[0].has(71), "latest position survives startup churn")


## (Bug 10) Existing belts turned between straight and curve, or rotated 90 deg, must follow the new geometry:
## - Late update_pieces after patch (length changed) heals geo_[pi] instead of sticking on old pre-turn geometry.
## - Pre-pushed update_pieces before patch (adapter fix) updates geo_[pi] for same-length 90 deg rotation too.
func _turning_belt_geo_sync() -> void:
	# (a) Straight WEST (len 256: (1.0, 0.25) -> (0.0, 0.25)) patched into NORTH->WEST left curve (len 295: (0.0, 0.25) -> (0.75, 1.0))
	var key := 9501
	var straight_w := PackedInt64Array([key, K_STRAIGHT, 256, 8, 0, 64, 128, 64, 256, 64])
	var curve_nw := PackedInt64Array([key, K_CURVE, 295, 8, 0, 64, 136, 120, 192, 256])
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e.call("set_window", 32)
	e.call("build", PackedInt64Array([key, 256, 8, -1, END_DEAD, SH_STRAIGHT]),
			PackedInt64Array([key, 200, 951, 7, 1]), 0)
	var d: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	d.call("set_meta_relay", true)
	d.call("attach", e)
	e.call("set_capture", d)
	d.call("set_pieces", straight_w)
	d.call("set_height", 0.1)
	d.call("capture")
	var p0_v: Variant = d.call("item_position", 951, 0.0)
	if _ok(p0_v is Vector3, "turning(a): straight item has position"):
		var p0: Vector3 = p0_v
		_ok(absf(p0.z - 0.25) < 0.03, "turning(a): straight item starts on z=0.25 (got %.3f)" % p0.z)
	# Patch FIRST, late update_pieces AFTER (simulating the race/sync bug order).
	var pr := int(e.call("patch", PackedInt64Array([key, 295, 8, -1, END_DEAD, SH_CURVE]),
			PackedInt64Array(), PackedInt64Array([key, 200, 951, 7, 1]), PackedInt64Array(), 1))
	_ok(pr == 0, "turning(a): patch straight->curve incremental (%d)" % pr)
	d.call("capture")
	d.call("update_pieces", curve_nw)
	e.call("step_to", 2)
	d.call("capture")
	var p1_v: Variant = d.call("item_position", 951, 2.0)
	if _ok(p1_v is Vector3, "turning(a): curved item has position"):
		var p1: Vector3 = p1_v
		# On the curve near d=184/295, z must bend well south of straight z=0.25 (> 0.45).
		_ok(p1.z > 0.45, "turning(a): straight->curve late meta bends south off z=0.25 (got %.3f, %.3f)" % [p1.x, p1.z])
	# (b) Curve NORTH->WEST (len 295) patched back into straight NORTH (len 256: (0.75, 0.0) -> (0.75, 1.0))
	var straight_n := PackedInt64Array([key, K_STRAIGHT, 256, 8, 192, 0, 192, 128, 192, 256])
	pr = int(e.call("patch", PackedInt64Array([key, 256, 8, -1, END_DEAD, SH_STRAIGHT]),
			PackedInt64Array(), PackedInt64Array([key, 200, 952, 7, 1]), PackedInt64Array(), 3))
	_ok(pr == 0, "turning(b): patch curve->straight incremental (%d)" % pr)
	d.call("capture")
	d.call("update_pieces", straight_n)
	e.call("step_to", 4)
	d.call("capture")
	var p2_v: Variant = d.call("item_position", 952, 4.0)
	if _ok(p2_v is Vector3, "turning(b): straight-N item has position"):
		var p2: Vector3 = p2_v
		# On straight NORTH, x stays at 0.75 (not curving west toward x < 0.6).
		_ok(absf(p2.x - 0.75) < 0.03, "turning(b): curve->straight late meta stays on x=0.75 (got %.3f, %.3f)" % [p2.x, p2.z])
	# (c) Same-length 90-deg rotation: straight NORTH (len 256) -> straight EAST (len 256: (1.0, 0.75) -> (0.0, 0.75))
	# with update_pieces pushed BEFORE patch (fixed adapter order).
	var key_r := 9502
	var straight_n2 := PackedInt64Array([key_r, K_STRAIGHT, 256, 8, 192, 0, 192, 128, 192, 256])
	var straight_e := PackedInt64Array([key_r, K_STRAIGHT, 256, 8, 256, 192, 128, 192, 0, 192])
	var e2: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e2.call("set_window", 32)
	e2.call("build", PackedInt64Array([key_r, 256, 8, -1, END_DEAD, SH_STRAIGHT]),
			PackedInt64Array([key_r, 200, 953, 7, 1]), 0)
	var d2: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	d2.call("set_meta_relay", true)
	d2.call("attach", e2)
	e2.call("set_capture", d2)
	d2.call("set_pieces", straight_n2)
	d2.call("set_height", 0.1)
	d2.call("capture")
	d2.call("update_pieces", straight_e)
	pr = int(e2.call("patch", PackedInt64Array([key_r, 256, 8, -1, END_DEAD, SH_STRAIGHT]),
			PackedInt64Array(), PackedInt64Array([key_r, 200, 953, 7, 1]), PackedInt64Array(), 1))
	_ok(pr == 0, "turning(c): patch rotate 90 deg incremental (%d)" % pr)
	d2.call("sync_geo")
	e2.call("step_to", 2)
	d2.call("capture")
	var p3_v: Variant = d2.call("item_position", 953, 2.0)
	if _ok(p3_v is Vector3, "turning(c): rotated item has position"):
		var p3: Vector3 = p3_v
		# On straight EAST near d=192, z must be 0.75 and x ~ 0.25 (not x=0.75).
		_ok(absf(p3.z - 0.75) < 0.03 and p3.x < 0.5, "turning(c): pre-pushed 90 deg rotate moves item onto east belt (got %.3f, %.3f)" % [p3.x, p3.z])
	e2.call("set_capture", null)
	e.call("set_capture", null)


## A staged frame whose camera was freed meanwhile is dropped by the drawing side, never handed on.
func _staged_camera_freed() -> void:
	var draw: Node3D = BeltLinesDraw.new()
	var cam := Camera3D.new()
	cam.free()
	var got: Variant = draw.call("_apply_staged_gpu", true, cam, {}, 0, 0.0, Vector3.ZERO)
	checks += 1
	if typeof(got) != TYPE_BOOL or got != false:
		fails += 1
		print("FAIL a staged frame with a freed camera is dropped: %s" % [got])
	draw.free()
