extends SceneTree
## --belt-verify-ease / --belt-verify-keep (belt-predict P9, owner: corrections "ease into place and never remove a
## drawn item unless the game confirms"). One item on a straight run of yellow belts fed to BeltItems as `bs`
## messages; on tick 40 a read corrects it (same unique id, a new place on its lane or the next) by 20, 60, 200 or
## 500 (1/256 tile) forwards or backwards, on a moving and on a standing (circuit-off) lane, or drops it (a read
## without it: unconfirmed; take_item: the game's take, confirmed), or drops it and has it back 6 ticks later.
## Its drawn place frame by frame, against a run with no correction (ref) and one with the switches off (off):
##   - with ease no frame moves it more than 0.15 tile beyond what its belt moves it (off: the whole correction);
##   - it is on its new motion within the ticks the ease takes, the same at 30, 60 and 240 fps;
##   - backwards while it moves it never goes back over the ground (past a quarter tile it holds still);
##   - over --belt-verify-ease-max it snaps as before;
##   - keep: unconfirmed it is drawn on 12 ticks, moving with its lane, then goes; confirmed it goes at once;
##     back within the window it goes on from where it is drawn;
##   - its motion vectors' evaluator (belt_mv, the shaders' twin) places it where it is drawn every frame, so its
##     motion vectors are its drawn motion;
##   - the C++ draw and the GDScript fallback draw the same (parity);
##   - with no correction, ease on draws exactly what ease off draws.
##
##   godot --headless --audio-driver Dummy --path client -s res://tests/belt_verify_ease_test.gd   (exit 1 on failure)

const BeltItems := preload("res://scripts/world/belt_items.gd")
const BeltTruthLog := preload("res://scripts/world/belt_truth_log.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

const UID := 2101
const K0 := 1000
const TC := 40  # the correction's tick (after K0)
const BACK_AT := 46  # (reappear) the tick it comes back
const TICKS := 170
const X0 := 19 * 256 + 128  # where it starts: line position along the run, 0 at x 0 (1/256 tile)
const STEP := 8  # a yellow belt, 1/256 a tick
const UNITS := 24

var fails := 0
var rows: Array = []


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


## lm's 12 integers: exit (ex, ey) and entry (en_x, en_y) in tiles.
func _lane(key: int, ex: float, ey: float, en_x: float, en_y: float) -> Array:
	return [key, 1, 256, STEP, roundi(ex * 256.0), roundi(ey * 256.0), roundi((ex + en_x) * 128.0), roundi((ey + en_y) * 128.0),
		roundi(en_x * 256.0), roundi(en_y * 256.0), 0, 0]


## A line position along the run (1/256 tile from x 0, going west) as [lane key, position on it].
func _at(x: int) -> Array:
	var u := floori(x / 256.0) + 1
	return [u * 8 + 1, x - (u - 1) * 256]


func _read(x: int, t: int) -> Array:
	var a := _at(x)
	return [a[0], K0 + t, 1, UID, 1, a[1], 1]


## o: native, ease, keep, fps, stand, corr ("none", "shift", "remove", "confirm", "back"), delta (+ forwards), mv.
func _run(o: Dictionary) -> Dictionary:
	BeltItems.State.draw_native = bool(o.get("native", true))
	BeltItems.Job.verify_ease = bool(o.get("ease", false))
	BeltItems.Job.verify_keep = bool(o.get("keep", false))
	BeltItems.Job.keep_ticks = 12
	BeltItems.Job.ease_rate = 2.0
	BeltItems.Job.ease_max = 384.0
	var items := BeltItems.new()
	root.add_child(items)
	items._sync = true
	items.watch_all = true
	if bool(o.get("mv", false)):
		items._truth = BeltTruthLog.new(OS.get_temp_dir().path_join("belt_verify_ease_truth.jsonl"), "", "")
	var stand := bool(o.get("stand", false))
	var fps := float(o.get("fps", 60.0))
	var corr: String = o.get("corr", "none")
	var delta := int(o.get("delta", 0))
	var lm: Array = []
	for u in range(1, UNITS + 1):
		lm.append_array(_lane(u * 8 + 1, u - 1.0, 10.75, float(u), 10.75))
		lm.append_array(_lane(u * 8 + 2, u - 1.0, 10.25, float(u), 10.25))
	var first := {"t": "bs", "k": K0, "p": 1, "w": 100, "fx": 12 * 256, "fy": 10 * 256, "fr": 40, "lm": lm, "sl": _read(X0, 0)}
	if stand:
		var of: Array = []
		for u in range(1, UNITS + 1):
			of.append_array([u, 1])
		first["of"] = of
	items.handle(first)
	var out := {"t": [], "p": [], "shown": [], "ev": [], "pd": []}
	var tk := 0.0
	var last := 0
	var frames := int(TICKS * fps / 60.0)
	for f in frames:
		tk += 60.0 / fps
		var k := floori(tk + 1e-6)
		while last < k:
			last += 1
			var m := {"t": "bs", "k": K0 + last, "p": 1, "w": 100, "fx": 12 * 256, "fy": 10 * 256, "fr": 40}
			var pred := X0 if stand else X0 - STEP * last
			if last == TC:
				if corr == "shift":
					var nx := pred - delta
					var sl: Array = _read(nx, last)
					if _at(nx)[0] != _at(pred)[0]:
						sl.append_array([_at(pred)[0], K0 + last, 0])
					m["sl"] = sl
				elif corr == "remove" or corr == "back":
					# (Its lane read with an item either side of where it is and not it, and the lane behind read empty on
					# the same tick: the simulation can put it nowhere the game has it (BeltSim _may_rescue), so it goes,
					# unconfirmed.)
					var ap: Array = _at(pred)
					m["sl"] = [ap[0], K0 + last, 2, UID + 1, 1, int(ap[1]) - 40, 1, UID + 2, 1, int(ap[1]) + 40, 1,
						int(ap[0]) + 8, K0 + last, 0]
				elif corr == "confirm":
					items._state.sim.take_item(UID, true)
			elif last == BACK_AT and corr == "back":
				m["sl"] = _read(pred - delta, last)
			items.handle(m)
		items._process(1.0 / fps)
		var p: Variant = items.position_of(UID)
		var has := false
		var hide := -1.0
		if items._state.draw != null:
			has = items._state.draw.has_item(UID)
			hide = items._state.draw.hide_of(UID)
		else:
			has = items._state.items.has(UID)
			if has:
				hide = items._state.items[UID].hide_at
		var shown := has and p != null and not (hide >= 0.0 and items._drawn >= hide)
		if OS.has_environment("EASE_TRACE") and corr == OS.get_environment("EASE_TRACE") and f >= 36 and f <= 70:
			print("  %s keep %s f%d t%.2f p %s shown %s has %s hide %.1f" % [corr, o.get("keep", false), f, items._drawn - K0, p, shown, has, hide - K0])
		out.t.append(items._drawn)
		out.p.append(p)
		out.shown.append(shown)
		if items._truth != null:
			var ev: Variant = null
			for key: int in items._truth._rec:
				var buf: PackedFloat32Array = items._truth.mv.get_buf(false, key)
				var n := mini(buf.size() / 16, int(items._truth._rec[key]))
				for i in n:
					var bo := i * 16
					if buf[bo + 15] > 0.0 or (buf[bo + 3] == 0.0 and buf[bo + 11] == 0.0):
						continue
					ev = Vector2(buf[bo + 3], buf[bo + 11])
			out.ev.append(ev)
	if items._state.draw != null:
		out["stats"] = items._state.draw.stats()
	else:
		var s: Object = items._state
		out["stats"] = {"eases": s.eases, "ease_snaps": s.ease_snaps, "ease_holds": s.ease_holds, "keeps": s.keeps,
			"keeps_back": s.keeps_back, "keeps_expired": s.keeps_expired}
	if items._truth != null:
		items._truth.close()
		items._truth = null
	items.queue_free()
	return out


static func _g(v: Variant) -> Vector2:
	var q: Vector3 = v
	return Vector2(q.x, q.z)


## The largest per-frame move of `a` beyond what `ref` (no correction) moved in that frame, in tiles.
func _jump(a: Dictionary, ref: Dictionary) -> float:
	var worst := 0.0
	for f in range(1, a.p.size()):
		if a.p[f] == null or a.p[f - 1] == null or ref.p[f] == null or ref.p[f - 1] == null:
			continue
		if not a.shown[f] or not a.shown[f - 1]:
			continue
		var da := _g(a.p[f]) - _g(a.p[f - 1])
		var dr := _g(ref.p[f]) - _g(ref.p[f - 1])
		worst = maxf(worst, (da - dr).length())
	return worst


## The frame the correction shows in `off` (first frame off ref by over 0.01 tile), -1 none.
func _corr_frame(off: Dictionary, ref: Dictionary) -> int:
	for f in off.p.size():
		if off.p[f] == null or ref.p[f] == null:
			continue
		if (_g(off.p[f]) - _g(ref.p[f])).length() > 0.01:
			return f
	return -1


## Drawn ticks from the correction's frame to the frame `on` is within 0.01 tile of `off` and stays there.
func _conv(on: Dictionary, off: Dictionary, cf: int) -> float:
	var last_bad := cf
	for f in range(cf, on.p.size()):
		if on.p[f] == null or off.p[f] == null or (_g(on.p[f]) - _g(off.p[f])).length() > 0.01:
			last_bad = f
	if last_bad + 1 >= on.p.size():
		return INF
	return float(on.t[last_bad + 1]) - float(on.t[cf])


## The most it went back over the ground (east, +x) in one frame, tiles.
func _back(a: Dictionary) -> float:
	var worst := 0.0
	for f in range(1, a.p.size()):
		if a.p[f] == null or a.p[f - 1] == null or not a.shown[f] or not a.shown[f - 1]:
			continue
		worst = maxf(worst, _g(a.p[f]).x - _g(a.p[f - 1]).x)
	return worst


## Expected ease ticks: forwards / standing 1.5 d / 16; backwards moving 1.5 d / 8 up to 64, then held d / 8.
static func _expect(delta: int, stand: bool) -> float:
	var d := float(absi(delta))
	if stand or delta > 0:
		return maxf(2.0, 1.5 * d / 16.0)
	if d > 64.0:
		return d / float(STEP)
	return maxf(2.0, 1.5 * d / float(STEP))


func _case(stand: bool, delta: int, fps: float) -> Dictionary:
	var base := {"stand": stand, "fps": fps}
	var ref := _run(base.merged({"corr": "none"}))
	var off := _run(base.merged({"corr": "shift", "delta": delta}))
	var on := _run(base.merged({"corr": "shift", "delta": delta, "ease": true, "mv": true}))
	var cf := _corr_frame(off, ref)
	var r := {"ref": ref, "off": off, "on": on, "cf": cf, "jump_off": _jump(off, ref), "jump_on": _jump(on, ref),
		"conv": _conv(on, off, maxi(cf, 0)) if cf >= 0 else INF, "back": _back(on)}
	var label := "%s %+d fps %d" % ["standing" if stand else "moving", delta, int(fps)]
	rows.append("%-22s largest jump a frame: off %.3f -> ease %.3f tiles; on its motion after %.1f ticks (expected %.1f); eases %d snaps %d holds %d" % [
		label, r.jump_off, r.jump_on, r.conv, _expect(delta, stand), int(on.stats.get("eases", 0)), int(on.stats.get("ease_snaps", 0)),
		int(on.stats.get("ease_holds", 0))])
	check(cf >= 0, "%s: the correction shows in the off run" % label)
	if absi(delta) <= 384:
		check(r.jump_on <= 0.15, "%s: no jump over 0.15 tile with ease (%.3f)" % [label, r.jump_on])
		check(r.conv <= _expect(delta, stand) + 3.0, "%s: on its new motion within %.1f ticks (%.1f)" % [label, _expect(delta, stand) + 3.0, r.conv])
		check(int(on.stats.get("eases", 0)) >= 1, "%s: eased" % label)
		if not stand:
			check(r.back <= 0.002, "%s: never back over the ground (%.4f tile back in a frame)" % [label, r.back])
		if absi(delta) >= 60:
			check(r.jump_off > 0.15, "%s: off jumps as before (%.3f)" % [label, r.jump_off])
		# Motion vectors: the shaders' twin places it where it is drawn, every frame.
		var worst_ev := 0.0
		var worst_mv := 0.0
		for f in range(1, on.p.size()):
			if on.ev[f] == null or on.p[f] == null or on.ev[f - 1] == null or on.p[f - 1] == null:
				continue
			worst_ev = maxf(worst_ev, ((on.ev[f] as Vector2) - _g(on.p[f])).length())
			var mv: Vector2 = (on.ev[f] as Vector2) - (on.ev[f - 1] as Vector2)
			worst_mv = maxf(worst_mv, (mv - (_g(on.p[f]) - _g(on.p[f - 1]))).length())
		check(worst_ev < 0.002 and worst_mv < 0.002, "%s: motion vectors are the drawn motion (place %.4f, motion %.4f tile off)" % [label, worst_ev, worst_mv])
	else:
		check(int(on.stats.get("ease_snaps", 0)) >= 1, "%s: over the max it snaps" % label)
		var same := true
		for f in on.p.size():
			if (on.p[f] == null) != (off.p[f] == null) or (on.p[f] != null and (_g(on.p[f]) - _g(off.p[f])).length() > 0.002):
				same = false
		check(same, "%s: snapped as with ease off" % label)
	return r


## Frames shown from the correction's frame (in `ref`'s ticks), and whether it was shown every frame till then.
func _shown_after(a: Dictionary, t_from: float) -> float:
	var last := -1.0
	for f in a.p.size():
		if float(a.t[f]) >= t_from and a.shown[f]:
			last = float(a.t[f])
	return last - t_from if last >= 0.0 else -1.0


## The drawn tick it is first not drawn after having been drawn (INF: drawn to the end).
func _first_gone(a: Dictionary) -> float:
	var seen := false
	for f in a.p.size():
		if a.shown[f]:
			seen = true
		elif seen:
			if OS.has_environment("EASE_DEBUG"):
				print("  gone at frame %d tick %.2f" % [f, float(a.t[f]) - K0])
			return float(a.t[f])
	return INF


func _initialize() -> void:
	NativeLibrary.ensure()
	if not ClassDB.class_exists("BeltDrawNative") or not ClassDB.class_exists("BeltSimNative"):
		print("belt_verify_ease_test: no BeltDrawNative loaded: skipped")
		quit(0)
		return
	# --- ease: moving and standing, both ways, every size; 30/60/240 fps on three of them
	var conv_by: Dictionary = {}
	for stand in [false, true]:
		for delta in [20, 60, 200, 500, -20, -60, -200, -500]:
			var fpss: Array = [60.0]
			if (not stand and absi(delta) == 200) or (stand and delta == 60):
				fpss = [30.0, 60.0, 240.0]
			for fps: float in fpss:
				var r := _case(stand, delta, fps)
				if fpss.size() > 1:
					var key := "%s %d" % [stand, delta]
					var lst: Array = conv_by.get(key, [])
					lst.append(r.conv)
					conv_by[key] = lst
	for key: String in conv_by:
		var lst: Array = conv_by[key]
		check(absf(float(lst.max()) - float(lst.min())) <= 2.0, "%s: the same at 30, 60 and 240 fps (on its motion after %s ticks)" % [key, str(lst)])
	# --- no correction: ease on draws exactly what ease off draws
	var plain := _run({"corr": "none"})
	var plain_on := _run({"corr": "none", "ease": true, "keep": true})
	var equal: bool = plain.p.size() == plain_on.p.size()
	for f in mini(plain.p.size(), plain_on.p.size()):
		if (plain.p[f] == null) != (plain_on.p[f] == null) or (plain.p[f] != null and plain.p[f] != plain_on.p[f]):
			equal = false
	check(equal, "no correction: ease and keep on draw exactly as off")
	check(int(plain_on.stats.get("eases", 0)) == 0, "no correction: nothing eased (%d)" % int(plain_on.stats.get("eases", 0)))
	# --- keep until confirmed
	var ref := plain
	var gone_off := _run({"corr": "remove"})
	var gone_keep := _run({"corr": "remove", "keep": true})
	var conf_keep := _run({"corr": "confirm", "keep": true})
	var conf_off := _run({"corr": "confirm"})
	var t_off := _first_gone(gone_off)
	var t_keep := _first_gone(gone_keep)
	rows.append("removed unconfirmed: off gone at drawn tick %.1f, keep gone at %.1f (+%.1f); confirmed: off %.1f, keep %.1f; keeps %d expired %d" % [
		t_off - K0, t_keep - K0, t_keep - t_off, _first_gone(conf_off) - K0, _first_gone(conf_keep) - K0,
		int(gone_keep.stats.get("keeps", 0)), int(gone_keep.stats.get("keeps_expired", 0))])
	check(t_off < INF and t_keep - t_off >= 10.0 and t_keep - t_off <= 14.0, "unconfirmed: kept about 12 ticks (%.1f)" % (t_keep - t_off))
	check(_jump(gone_keep, ref) < 0.002, "unconfirmed: kept moving with its lane (off its motion by %.4f a frame)" % _jump(gone_keep, ref))
	check(int(gone_keep.stats.get("keeps_expired", 0)) == 1, "unconfirmed: gone after its window")
	check(absf(_first_gone(conf_keep) - _first_gone(conf_off)) < 0.01, "confirmed: gone at once with keep on (%.1f vs %.1f)" % [_first_gone(conf_keep) - K0, _first_gone(conf_off) - K0])
	check(int(conf_keep.stats.get("keeps", 0)) == 0, "confirmed: not kept")
	# --- back within the window: goes on from where it is drawn
	for delta in [30, -30]:
		var back_off := _run({"corr": "back", "delta": delta})
		var back_on := _run({"corr": "back", "delta": delta, "keep": true, "ease": true})
		var gap := 0
		for f in back_on.p.size():
			if float(back_on.t[f]) > K0 + 2.0 and not back_on.shown[f]:
				gap += 1
		var gap_off := 0
		for f in back_off.p.size():
			if float(back_off.t[f]) > K0 + 2.0 and not back_off.shown[f]:
				gap_off += 1
		rows.append("back %+d after 6 ticks: frames not drawn off %d -> keep %d; largest jump %.3f; keeps back %d" % [
			delta, gap_off, gap, _jump(back_on, ref), int(back_on.stats.get("keeps_back", 0))])
		check(gap_off > 0, "back %+d: off pops out and in (%d frames not drawn)" % [delta, gap_off])
		check(gap == 0, "back %+d: keep draws it every frame (%d frames not drawn)" % [delta, gap])
		check(_jump(back_on, ref) <= 0.15, "back %+d: no jump over 0.15 tile (%.3f)" % [delta, _jump(back_on, ref)])
		check(int(back_on.stats.get("keeps_back", 0)) == 1, "back %+d: came back to its kept item" % delta)
	# --- parity: the GDScript fallback draws what the C++ draw does
	for o: Dictionary in [{"corr": "shift", "delta": 60, "ease": true}, {"corr": "shift", "delta": -200, "ease": true},
			{"corr": "shift", "delta": 200, "ease": true, "stand": true}, {"corr": "remove", "keep": true},
			{"corr": "back", "delta": 30, "keep": true, "ease": true}, {"corr": "confirm", "keep": true}]:
		var c := _run(o)
		var g := _run(o.merged({"native": false}))
		var worst := 0.0
		var vis := true
		for f in mini(c.p.size(), g.p.size()):
			if c.shown[f] != g.shown[f]:
				vis = false
			if c.p[f] != null and g.p[f] != null and c.shown[f]:
				worst = maxf(worst, (_g(c.p[f]) - _g(g.p[f])).length())
		check(c.stats.has("items") and not g.stats.has("items"), "parity %s: the C++ draw and then the GDScript draw ran" % str(o))
		var same_n: bool = int(c.stats.get("eases", 0)) == int(g.stats.get("eases", 0)) and int(c.stats.get("keeps", 0)) == int(g.stats.get("keeps", 0))
		rows.append("parity %s: C++ vs GDScript largest difference %.5f tile, shown alike %s, counters alike %s" % [str(o), worst, vis, same_n])
		check(worst < 1.0 / 256.0 and vis and same_n, "parity %s: C++ and GDScript draw alike (%.5f tile, shown alike %s, counters alike %s)" % [str(o), worst, vis, same_n])
	BeltItems.Job.verify_ease = false
	BeltItems.Job.verify_keep = false
	BeltItems.State.draw_native = true
	for row: String in rows:
		print(row)
	print("belt_verify_ease_test: FAILS: %d" % fails)
	quit(1 if fails > 0 else 0)
