extends SceneTree
## (--belt-blend-limit) A frame between two ticks blends an item along its line only over a step belt motion explains.
## Headless; the CPU evaluator, the C++ twin of the shader and belt_v2_gpu_decode.gd (the shader line for line, on the
## tables as uploaded) each:
##
##   godot --headless --audio-driver Dummy --path client -s res://tests/belt_blend_limit_test.gd
##
## 1. A full standing lane whose records change places by 1 or 2 slots at one tick: every frame between the ticks is the
##    picture of both (red with the switch off, which is the rule before: checked too). Pairs swapping (hop 0) as well.
## 1b. Part of a moving lane read a little further on (12, 24, 31) or back, on red, blue and turbo: caught up between the
##    ticks as with the switch off.
## 2. Items at yellow, red, blue, turbo and mod speeds, round a corner, through a tunnel, a ring's seam, onto a faster belt and
##    through a splitter: drawn as with the switch off, to the last bit, and moving evenly between the ticks.
## 3. The shader's text and its C++ twin take the limit from the lines table; the table is written from one function.
## Skips (exit 0) when the native library isn't there. Exit 1 on a failure.

const NativeLibrary := preload("res://scripts/native_library.gd")
const GpuDecode := preload("res://tests/belt_v2_gpu_decode.gd")
const GAP := 64
const END_DEAD := 0
const END_SINK := 1
const END_SPLIT := 4
const K_STRAIGHT := 1
const K_CURVE := 2
const K_UG_HIDDEN := 4
const NO_LINES_PACKED: PackedInt64Array = []

var fails := 0
var checks := 0


func _init() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_exists("BeltLinesDrawNative"):
		print("belt_blend_limit_test: SKIP (no native library with BeltLinesDrawNative)")
		quit(0)
		return
	for hop: int in [0, 1, 2]:
		for speed: int in [0, 8, 32]:
			_standing_hop(hop, speed, true)
			_standing_hop(hop, speed, false)
	for speed: int in [8, 16, 24, 32]:
		for by: int in [-31, -24, -12, 12, 31]:
			_corrected(speed, by)
	for speed: int in [8, 16, 24, 32, 60, 100]:
		_motion(speed)
	_ring_and_tiers()
	_splitter()
	_one_limit()
	print("belt_blend_limit_test: %d checks, %d failed" % [checks, fails])
	quit(1 if fails > 0 else 0)


func _ok(cond: bool, what: String) -> bool:
	checks += 1
	if not cond:
		fails += 1
		push_error("belt_blend_limit_test: " + what)
		print("FAIL: " + what)
	return cond


# --- building -------------------------------------------------------------------------------------------------------

func _chain(keys: Array, lengths: Array, speed: int, end: int, shapes: Array = []) -> PackedInt64Array:
	var p := PackedInt64Array()
	for i in keys.size():
		p.append_array([int(keys[i]), int(lengths[i]), speed, -1 if i == 0 else int(keys[i - 1]), end if i == 0 else END_DEAD,
			int(shapes[i]) if i < shapes.size() else 0])
	return p


func _metas(keys: Array, lengths: Array, x0: float, z: float, kinds: Array = []) -> PackedInt64Array:
	var out := PackedInt64Array()
	var x := x0 * 256.0
	var zz := z * 256.0
	for i in keys.size():
		var k: int = int(kinds[i]) if i < kinds.size() else K_STRAIGHT
		var l := int(lengths[i])
		if k == K_CURVE:
			var r := l / PI
			out.append_array([int(keys[i]), k, l, 8, roundi(x), roundi(zz), roundi(x - r), roundi(zz + r), roundi(x - 2.0 * r), roundi(zz)])
			x -= 2.0 * r
		else:
			out.append_array([int(keys[i]), k, l, 8, roundi(x), roundi(zz), roundi(x - l * 0.5), roundi(zz), roundi(x - l), roundi(zz)])
			x -= l
	return out


func _items(places: Array, uid0: int, keys: Array, lengths: Array) -> PackedInt64Array:
	var out := PackedInt64Array()
	for i in places.size():
		var off := 0
		for k in keys.size():
			if int(places[i]) < off + int(lengths[k]):
				out.append_array([int(keys[k]), int(places[i]) - off, uid0 + i, 1, 1])
				break
			off += int(lengths[k])
	return out


## [CPU drawing, GPU drawing] of the engine, as the game sets them up.
func _pair(e: RefCounted, metas: PackedInt64Array) -> Array:
	var out := []
	for gpu: bool in [false, true]:
		var d: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
		d.call("set_smooth_mode", "strict")
		d.call("set_draw_snap", true)
		if gpu:
			d.call("set_gpu_snap", true)
			d.call("set_gpu_smooth_exact", true)
			d.call("set_gpu_mode", true)
		d.call("attach", e)
		d.call("set_pieces", metas)
		d.call("set_height", 0.1)
		out.append(d)
	return out


## uid -> [line, place, x, z] of the shown items.
func _by_uid(a: PackedFloat64Array) -> Dictionary:
	var out := {}
	for i in range(0, a.size(), 7):
		if a[i + 6] > 0.5:
			out[int(a[i])] = [int(a[i + 1]), a[i + 2], a[i + 3], a[i + 5]]
	return out


## The picture: every shown item's point, whoever it is, in 1/1024 tile.
func _points(rows: Dictionary) -> Array:
	var out := []
	for r: Array in rows.values():
		out.append([roundi(float(r[2]) * 1024.0), roundi(float(r[3]) * 1024.0)])
	out.sort()
	return out


func _decoded(dec: RefCounted) -> Array:
	var out := []
	for r: Array in dec.call("drawn_rows"):
		out.append([roundi(float(r[3]) * 1024.0), roundi(float(r[5]) * 1024.0)])
	out.sort()
	return out


# --- 1. records changing places on a standing lane --------------------------------------------------------------------

func _standing_hop(hop: int, speed: int, on: bool) -> void:
	var what := "%s, speed %d, limit %s" % ["hop of %d slots" % hop if hop > 0 else "pairs swapping", speed, "on" if on else "off"]
	var keys := [500]
	var lens := [2048]
	var n := 32
	var places := []
	for i in n:
		places.append(i * GAP)
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e.call("set_window", 32)
	e.call("build", _chain(keys, lens, speed, END_DEAD), _items(places, 1000, keys, lens), 100)
	e.call("set_relabel", false)
	var d := _pair(e, _metas(keys, lens, 0.0, 0.0))
	var cpu: RefCounted = d[0]
	var gpu: RefCounted = d[1]
	e.call("step_to", 101)
	cpu.call("capture")
	gpu.call("capture")
	# tick 102: the lane read again, the same places, each item's name `hop` slots further on (0: two neighbours' swapped)
	var obs := PackedInt64Array([0, 500, 102, n])
	for i in n:
		obs.append_array([1000 + ((i + hop) % n if hop > 0 else i ^ 1), 1, i * GAP, 1])
	e.call("observe", obs, 104)
	cpu.call("capture")
	gpu.call("capture")
	cpu.call("set_blend_limit", on)
	var dec := GpuDecode.new()
	var stand := []
	var was := 0.0
	for t: float in [101.0, 101.25, 101.5, 101.9, 102.0, 102.5]:
		dec.apply(gpu.call("gpu_frame", NO_LINES_PACKED, t, false, 0))
		var by_uid := _by_uid(cpu.call("items_at", t, NO_LINES_PACKED))
		var pics := [_points(by_uid), _points(_by_uid(gpu.call("gpu_eval_items_at", t, NO_LINES_PACKED))), _decoded(dec)]
		if t == 101.0:
			stand = pics[0]
			was = float((by_uid[1010] as Array)[1])
			_ok(stand.size() == n, "%s: all %d items drawn (%d)" % [what, n, stand.size()])
		if t == 102.0:
			_ok(was - float((by_uid[1010] as Array)[1]) == float((hop if hop > 0 else -1) * GAP), "%s: the records did change places" % what)
		var between := t > 101.0 and t < 102.0
		if not on and t > 101.0 and not between:
			continue  # (before, the smoothing took the half-way places for the item's own and eased them on for some ticks)
		for i in 3:
			_ok((pics[i] == stand) == (on or not between), "%s, tick %s, %s: %s" % [what, t,
				["CPU", "C++ twin", "shader's steps"][i], "the lane moved" if on or not between else "the fault isn't shown"])
	cpu.call("set_blend_limit", true)


## A moving lane, its items from the tenth on read at tick 102 `by` further back (under 0: further on): [the pictures at each
## moment by the CPU, the C++ twin and the shader's steps, the tenth item's place at each moment].
func _corrected_run(speed: int, by: int, on: bool) -> Array:
	var keys := [500]
	var lens := [8192]
	var n := 30
	var places := []
	for i in n:
		places.append(1000 + i * 160)
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e.call("set_window", 32)
	e.call("build", _chain(keys, lens, speed, END_SINK), _items(places, 1000, keys, lens), 100)
	e.call("set_relabel", false)
	var d := _pair(e, _metas(keys, lens, 0.0, 0.0))
	var cpu: RefCounted = d[0]
	var gpu: RefCounted = d[1]
	cpu.call("set_blend_limit", on)
	e.call("step_to", 101)
	cpu.call("capture")
	gpu.call("capture")
	var dec := GpuDecode.new()
	dec.apply(gpu.call("gpu_frame", NO_LINES_PACKED, 101.0, false, 0))
	var obs := PackedInt64Array([0, 500, 102, n])
	for i in n:
		obs.append_array([1000 + i, 1, int(places[i]) - 2 * speed + (by if i >= 10 else 0), 1])
	e.call("observe", obs, 104)
	cpu.call("capture")
	gpu.call("capture")
	var pics := []
	var at := []
	for t: float in [101.0, 101.25, 101.5, 101.9, 102.0, 102.5, 103.0]:
		dec.apply(gpu.call("gpu_frame", NO_LINES_PACKED, t, false, 0))
		var by_uid := _by_uid(cpu.call("items_at", t, NO_LINES_PACKED))
		pics.append([_points(by_uid), _points(_by_uid(gpu.call("gpu_eval_items_at", t, NO_LINES_PACKED))), _decoded(dec)])
		at.append(float((by_uid[1010] as Array)[1]) if by_uid.has(1010) else NAN)
	cpu.call("set_blend_limit", true)
	return [pics, at]


func _corrected(speed: int, by: int) -> void:
	var what := "speed %d, read %d %s" % [speed, absi(by), "further on" if by < 0 else "further back"]
	var off := _corrected_run(speed, by, false)
	var on := _corrected_run(speed, by, true)
	var at: Array = on[1]
	_ok((on[0][0][0] as Array).size() == 30, "%s: all items drawn" % what)
	_ok(on[1] == off[1], "%s: the tenth item as before (%s, before %s)" % [what, on[1], off[1]])
	for i in 3:
		var bad := 0
		for k in at.size():
			bad += int(on[0][k][i] != off[0][k][i])
		_ok(bad == 0, "%s, %s: as before (%d of %d moments differ)" % [what, ["CPU", "C++ twin", "shader's steps"][i], bad, at.size()])
	if by < 0:
		_ok(float(at[0]) - float(at[4]) == float(speed - by), "%s: one step of %d (%s)" % [what, speed - by, at])
		_ok(is_equal_approx(float(at[2]), lerpf(float(at[0]), float(at[4]), 0.5)), "%s: half of it half-way (%s)" % [what, at])


# --- 2. motion as before ----------------------------------------------------------------------------------------------

## Runs the engine a tick at a time and compares what is drawn between the ticks with the switch on and off; the number of
## blended steps (same line, moved) and the largest of them.
func _as_before(e: RefCounted, metas: PackedInt64Array, ticks: int, what: String) -> Array:
	var d := _pair(e, metas)
	var cpu: RefCounted = d[0]
	var gpu: RefCounted = d[1]
	var bad := 0
	var uneven := 0
	var steps := 0
	var top := 0.0
	var compared := 0
	for t in range(2, ticks, 2):
		e.call("step_to", t)
		cpu.call("capture")
		gpu.call("capture")
		var at := {}
		for f: float in [0.0, 0.25, 0.5, 0.875, 1.0]:
			var clk := float(t) - 1.0 + f
			var got := {}
			for on: bool in [false, true]:
				cpu.call("set_blend_limit", on)
				gpu.call("gpu_frame", NO_LINES_PACKED, clk, false, 0)
				got[on] = [cpu.call("items_at", clk, NO_LINES_PACKED), gpu.call("gpu_eval_items_at", clk, NO_LINES_PACKED)]
			compared += (got[true][0] as PackedFloat64Array).size() / 7
			for i in 2:
				if got[true][i] != got[false][i]:
					bad += 1
			at[f] = _by_uid(got[true][0])
		for uid: int in at[0.0]:
			if not (at[1.0] as Dictionary).has(uid) or not (at[0.5] as Dictionary).has(uid):
				continue
			var a: Array = at[0.0][uid]
			var b: Array = at[1.0][uid]
			if int(a[0]) != int(b[0]) or float(a[1]) == float(b[1]) or absf(float(b[1]) - float(a[1])) > 128.0:
				continue
			steps += 1
			top = maxf(top, float(a[1]) - float(b[1]))
			for f: float in [0.25, 0.5, 0.875]:
				if not (at[f] as Dictionary).has(uid) or absf(float((at[f][uid] as Array)[1]) - lerpf(float(a[1]), float(b[1]), f)) > 1e-3:
					uneven += 1
	cpu.call("set_blend_limit", true)
	_ok(compared > 100, "%s: items compared (%d)" % [what, compared])
	_ok(bad == 0, "%s: drawn as before (%d pictures differ)" % [what, bad])
	_ok(uneven == 0 and steps > 20, "%s: moving evenly between the ticks (%d of %d steps not)" % [what, uneven, steps])
	return [steps, top]


func _motion(speed: int) -> void:
	# sparse items through a tunnel and round a corner into a dead end, where they queue up
	var keys := [100, 101, 102, 103, 104]
	var lens := [1024, 295, 512, 106, 2048]
	var places := []
	for i in 14:
		places.append(700 + i * 160 + (i % 3) * 7)
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e.call("set_window", 32)
	e.call("build", _chain(keys, lens, speed, END_DEAD, [0, 1, 2, 1, 0]), _items(places, 1000, keys, lens), 0)
	var r := _as_before(e, _metas(keys, lens, 0.0, 0.0, [K_STRAIGHT, K_CURVE, K_UG_HIDDEN, K_CURVE, K_STRAIGHT]), 120, "speed %d" % speed)
	_ok(is_equal_approx(float(r[1]), float(speed)), "speed %d: the belt's full step is blended (longest %s)" % [speed, r[1]])


func _ring_and_tiers() -> void:
	var pieces := PackedInt64Array()
	var ring := [400, 401, 402, 403]
	for i in 4:
		pieces.append_array([ring[i], 1024, 32, ring[(i + 3) % 4], END_DEAD, 0])
	var lens := [1024, 1024, 1024, 1024]
	var places := []
	for i in 30:
		places.append(10 + i * GAP)
	var items := _items(places, 4000, ring, lens)
	# the ring closed in the world: back and forth, so its seam is one point
	var metas := PackedInt64Array([400, K_STRAIGHT, 1024, 8, 0, 4608, -512, 4608, -1024, 4608, 401, K_STRAIGHT, 1024, 8, -1024, 4608, -1024, 5120, -1024, 5632,
		402, K_STRAIGHT, 1024, 8, -1024, 5632, -512, 5632, 0, 5632, 403, K_STRAIGHT, 1024, 8, 0, 5632, 0, 5120, 0, 4608])
	# a yellow line into a red one
	var red := [300, 301]
	var yellow := [310, 311]
	pieces.append_array(_chain(red, [2048, 2048], 16, END_SINK))
	var y := _chain(yellow, [2048, 2048], 8, END_DEAD)
	y[3] = 301
	pieces.append_array(y)
	var py := []
	for i in 40:
		py.append(100 + i * GAP)
	items.append_array(_items(py, 3000, yellow, [2048, 2048]))
	metas.append_array(_metas(red, [2048, 2048], 0.0, 0.0))
	metas.append_array(_metas(yellow, [2048, 2048], -16.0, 0.0))
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e.call("set_window", 32)
	e.call("build", pieces, items, 0)
	_as_before(e, metas, 160, "ring and a faster belt")


func _splitter() -> void:
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e.call("set_window", 32)
	var keys := [11, 12, 13]
	var pieces := _chain(keys, [256, 256, 256], 8, END_SPLIT)
	pieces.append_array(_chain([21, 22], [256, 256], 8, END_SPLIT))
	pieces.append_array(_chain([31, 32], [256, 256], 8, END_SINK))
	pieces.append_array(_chain([41, 42], [256, 256], 8, END_SINK))
	var places := []
	for i in 12:
		places.append(i * GAP)
	e.call("set_junctions", PackedInt64Array([1, 7, 0, 11, 21, 32, 42, -1, -1, 0, 0]))
	e.call("build", pieces, _items(places, 100, keys, [256, 256, 256]), 0)
	var metas := _metas(keys, [256, 256, 256], 0.0, 0.0)
	metas.append_array(_metas([21, 22], [256, 256], 0.0, 1.0))
	metas.append_array(_metas([31, 32], [256, 256], 2.0, 0.0))
	metas.append_array(_metas([41, 42], [256, 256], 2.0, 1.0))
	_as_before(e, metas, 120, "splitter")
	var out := {}
	for k: int in [31, 41]:
		out[k] = int(e.call("line_of", k))
	_ok(int(out[31]) != int(out[41]), "splitter: two outputs")


# --- 3. one limit ---------------------------------------------------------------------------------------------------------

func _text(path: String) -> String:
	return FileAccess.get_file_as_string(ProjectSettings.globalize_path(path)).replace("\r\n", "\n")


func _one_limit() -> void:
	var sh := _text("res://shaders/belt_lines_v2.gdshaderinc")
	_ok(sh.count("if (line1 == line0 && gap <= blend_reach) {") == 2, "shader: both ways to place an item blend up to the line's limit")
	_ok(sh.count("float limit = L0.w < 2.0 ? 128.0 : L0.w;") == 2, "shader: an older library's 1 is the limit before")
	_ok(sh.count("float blend_reach = p1 > p0 && limit < 128.0 ? min(limit, 40.0) : limit;") == 2, "shader: backward, corrections only")
	_ok(sh.count("} else if (line1 == line0 && gap <= 128.0) {") == 2, "shader: a longer step on the line stands")
	_ok(sh.count("if (line1 == line0 && limit < 128.0) {") == 2, "shader: nor does one slide through the world")
	_ok(sh.count("p0 + (p1 - p0) * frac") == 2, "shader: no other blend along a line")
	var src := "res://native/belt_sim/src/"
	var gpu := _text(src + "belt_lines_draw_gpu.cpp")
	_ok(gpu.contains("if (line1 == line0 && step <= reach) {") and gpu.contains("L0[3] < 2.0f ? 128.0f : L0[3];")
		and gpu.contains("p1 > p0 && limit < 128.0f ? std::min(limit, 40.0f) : limit;") and gpu.contains("} else if (line1 == line0 && step <= 128.0f) {")
		and gpu.contains("if (line1 == line0 && limit < 128.0f) {"), "C++ twin: the same three steps")
	_ok(gpu.count("dr ? float(blend_limit_for(") == 2, "the lines table is written from blend_limit_for(), whole and in part")
	_ok(gpu.count(", snap_blend_limit(*snap, ") == 5 and gpu.count("snap_blend_limit(") == 5, "the smoothing takes the same limit")
	_ok(gpu.contains("lo[3] = dr ? float(BLEND_FAR) : 0.0f;"), "the analytic tables keep the limit before")
	var h := _text(src + "belt_lines_draw_native.h")
	_ok(h.contains("BLEND_FAR = 128;") and h.contains("BLEND_EASED = 32;") and h.contains("BLEND_MARGIN = 8;")
		and h.contains("BLEND_SLOT = 63;") and h.contains("BLEND_BACK = BLEND_EASED + BLEND_MARGIN;"), "limit: the numbers of this test")
