extends SceneTree
## Belt consistency round bends (the owner's loop: "the jitters around the bends"): a closed loop of yellow
## belts with four right-hand curves, fed as the bridge feeds a `bs` client (lane meta and reads at the first
## tick, then an update every PERIOD ticks), run through belt_items.gd's own job (the C++ simulation, drawing
## and lattice when loaded) a job a tick, and what the GPU draws worked out at 4 frames a tick: each drawn item
## must go on round the loop (never back), at the belt's speed (no spikes or stalls) and keep its spacing,
## through the curves as on the straights. Cases: sparse lanes (items' own records) and packed lanes (the
## lattice), each at Factorio's lane offset and a pack's narrower one (pack.json belt_lane_offset 0.16).
##
##   godot --headless --audio-driver Dummy --path client --log-file <abs>/godot.log -s res://tests/belt_bends_test.gd
##       [-- --verbose] [--only=<case>] [--old: run_phase, lone_full and split_glide as before, which fails] [--curve=old]
##       [--old-yaw: items' per-item turn as before (--belt-item-yaw=old), which fails the facing checks]
## Facings (--belt-item-yaw, the owner's "a lot of twisting"): every drawn item's turn is the same on straights,
## curves, the splitter and across the simulation/lattice hand-over, and a drawn item's turn never changes
## between frames by more than YAW_STEP (items matched frame to frame by place).

const BeltItems := preload("res://scripts/world/belt_items.gd")
const BeltSim := preload("res://scripts/world/belt_sim.gd")
const BeltLattice := preload("res://scripts/world/belt_lattice.gd")
const LaneInset := preload("res://scripts/world/belt_lane_inset.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const ItemCards := preload("res://scripts/world/item_cards.gd")

const STEP := 8  # yellow belt: 1/256 tile a tick
const PERIOD := 6  # ticks between the bridge's updates
const LAG := PERIOD + 3  # the drawn clock behind the newest update (the client's)
const FRAMES := 4  # drawn frames a tick
## Ticks before frames are scored: the drawn clock reaches the first read (LAG), and the lattice has drawn the lanes
## that loaded moving (it waits while they move a few gaps first: belt_lattice.gd settle), a load's own transient.
const WARM := LAG + 2 * PERIOD + 25
const W := 7  # the loop's tiles
const H := 5
const ORIGIN := Vector2i(10, 20)  # its top-left tile
const ITEM_A := 11
const ITEM_B := 12
const YAW_STEP := 3.0  # degrees: the most a drawn item's facing may change from one frame to the next
const YAW_MATCH := 0.06  # tiles: a drawn place within this of one a frame before is that item

var fails := 0
var checks := 0
var verbose := false
var vfrom := 0  # (--vfrom=N) verbose moves from frame N on
var vfrom_n := 16
var trace := PackedStringArray()  # (--trace=line,s0,s1,f0,f1) drawn places on a line's stretch, frame by frame
var _facings: Array = []  # per scored frame: [PackedVector2Array places, PackedFloat32Array cosines of their turns]


func check(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		fails += 1
		printerr("FAIL: ", what)


## The loop's belts clockwise from its top-left corner: [tile, direction in, direction out] (Factorio x east,
## y south).
static func loop_tiles() -> Array:
	var path: Array = []
	for x in W:
		path.append(Vector2i(x, 0))
	for y in range(1, H):
		path.append(Vector2i(W - 1, y))
	for x in range(W - 2, -1, -1):
		path.append(Vector2i(x, H - 1))
	for y in range(H - 2, 0, -1):
		path.append(Vector2i(0, y))
	var out: Array = []
	var n := path.size()
	for i in n:
		var a: Vector2i = path[(i - 1 + n) % n]
		var b: Vector2i = path[i]
		var c: Vector2i = path[(i + 1) % n]
		out.append([b + ORIGIN, b - a, c - b])
	return out


static func _left(d: Vector2i) -> Vector2i:
	return Vector2i(d.y, -d.x)


## Lane meta as belt_sim_read.lua writes it ([kind, length, step, x0, y0, xm, ym, x1, y1] in 1/256 tile, position
## 0 at the exit end) for line `line` (1 left, 2 right) of a belt.
static func lane_meta(tile: Vector2i, din: Vector2i, dout: Vector2i, line: int) -> PackedInt32Array:
	var c := Vector2(tile.x * 256 + 128, tile.y * 256 + 128)
	var side := 1.0 if line == 1 else -1.0
	var e := c - Vector2(din) * 128.0
	var x := c + Vector2(dout) * 128.0
	var o_in := Vector2(_left(din)) * 60.0 * side
	var o_out := Vector2(_left(dout)) * 60.0 * side
	if din == dout:
		var p0 := x + o_out
		var pm := c + o_out
		var p1 := e + o_in
		return PackedInt32Array([BeltSim.STRAIGHT, 256, STEP, roundi(p0.x), roundi(p0.y), roundi(pm.x), roundi(pm.y),
			roundi(p1.x), roundi(p1.y)])
	var pivot := e + Vector2(dout) * 128.0
	var pe := e + o_in
	var px := x + o_out
	var r := (pe - pivot).length()
	var pm2 := pivot + ((pe - pivot) + (px - pivot)).normalized() * r
	var length := 106 if r < 128.0 else 295  # Factorio's (docs/BELT-RULES.md section 3)
	return PackedInt32Array([BeltSim.CURVE, length, STEP, roundi(px.x), roundi(px.y), roundi(pm2.x), roundi(pm2.y),
		roundi(pe.x), roundi(pe.y)])


static func lane_key(i: int, line: int) -> int:
	return (100 + i) * 8 + line


## The first update: every lane's meta and its items at tick k, one every `spacing` along each line of the loop
## (front first on each lane), kinds A and B in turn.
static func welcome(k: int, spacing: int) -> Dictionary:
	var tiles := loop_tiles()
	var n := tiles.size()
	var lm: Array = []
	var sl: Array = []
	var uid := 1
	for line in [1, 2]:
		var metas: Array = []
		var total := 0
		for i in n:
			var m := lane_meta(tiles[i][0], tiles[i][1], tiles[i][2], line)
			metas.append(m)
			total += m[1]
		var count := total / spacing
		# Item j at distance j * spacing from lane 0's exit end backwards round the loop.
		var per: Array = []
		for i in n:
			per.append([])
		for j in count:
			var d := j * spacing
			var i := 0
			while d >= int(metas[(n - i) % n][1]):
				d -= int(metas[(n - i) % n][1])
				i = (i + 1) % n
			# (Lanes run against the loop's order: lane i's exit leads into lane i + 1, so going back from lane 0
			# is going to lane n - 1. Distances here count from lane 0's exit backwards: lane index from the back.)
			(per[(n - i) % n] as Array).append([uid, ITEM_A if j % 2 == 0 else ITEM_B, d])
			uid += 1
		for i in n:
			var m: PackedInt32Array = metas[i]
			lm.append_array([lane_key(i, line), m[0], m[1], m[2], m[3], m[4], m[5], m[6], m[7], m[8], 0,
				lane_key((i + 1) % n, line)])
			var its: Array = per[i]
			its.sort_custom(func(a: Array, b: Array) -> bool: return int(a[2]) < int(b[2]))
			sl.append_array([lane_key(i, line), k, its.size()])
			for it: Array in its:
				sl.append_array([it[0], it[1], it[2], 1])
	return {"t": "bs", "k": k, "p": PERIOD, "part": 1, "parts": 1, "lm": lm, "sl": sl}


## The splitter case: belts east, a right and a left curve, belts, a splitter (half 0 fed on both lanes), its two outputs
## three belts each, running off their ends (the simulation's EDGE_RUN_OFF). The first belt is fed from outside: read
## every update, as the bridge reads a lane fed from outside what it sends.
const SPL_UNIT := 500
const SPL_X := 6
const SPL_ROW := 1  # half 0's row; half 1 the row below


static func feed_tiles() -> Array:
	var e := Vector2i(1, 0)
	var sth := Vector2i(0, 1)
	var t: Array = [[Vector2i(0, 0), e, e], [Vector2i(1, 0), e, e], [Vector2i(2, 0), e, sth], [Vector2i(2, 1), sth, e],
		[Vector2i(3, 1), e, e], [Vector2i(4, 1), e, e], [Vector2i(5, 1), e, e]]
	for r: Array in t:
		r[0] = (r[0] as Vector2i) + ORIGIN
	return t


## Splitter lane meta (east-facing; docs/BELT-RULES.md section 3): inputs 1-4 (179, 51 past the centre), outputs 5-8.
static func splitter_meta(line: int) -> PackedInt32Array:
	var sx := (ORIGIN.x + SPL_X) * 256 + 128
	var sy := (ORIGIN.y + SPL_ROW + 1) * 256
	var ys := [-188, -68, 68, 188]
	var y: int = sy + int(ys[(line - 1) % 4])
	if line <= 4:
		return PackedInt32Array([BeltSim.SPLIT_IN, 179, STEP, sx + 51, y, sx + 51 - 90, y, sx - 127, y])
	return PackedInt32Array([BeltSim.SPLIT_OUT, 128, STEP, sx + 128, y, sx + 64, y, sx + 1, y])


## [key, raw meta, next] of every lane of the splitter case.
static func splitter_lanes() -> Array:
	var out: Array = []
	var ft := feed_tiles()
	var n := ft.size()
	for i in n:
		for line in [1, 2]:
			var nx: int = lane_key(i + 1, line) if i + 1 < n else SPL_UNIT * 8 + line
			out.append([lane_key(i, line), lane_meta(ft[i][0], ft[i][1], ft[i][2], line), nx])
	for line in range(1, 9):
		var nx := 0
		if line >= 5:
			nx = lane_key(200 + (0 if line <= 6 else 10), 1 if line % 2 == 1 else 2)
		out.append([SPL_UNIT * 8 + line, splitter_meta(line), nx])
	var e := Vector2i(1, 0)
	for half in [0, 1]:
		for j in 3:
			for line in [1, 2]:
				var tile := ORIGIN + Vector2i(SPL_X + 1 + j, SPL_ROW + half)
				var nx2: int = lane_key(200 + half * 10 + j + 1, line) if j < 2 else 0
				out.append([lane_key(200 + half * 10 + j, line), lane_meta(tile, e, e, line), nx2])
	return out


## The feed's items at tick k: item j at line distance moved + acc - j * spacing from the first belt's entry (acc: the
## feed's length to the inputs' exits), kinds A and B in turn (or A alone), on the lanes up to the splitter's inputs
## (or the first belt's alone): {lane key: [[uid, item, pos], ...]}.
static func feed_items(k: int, t0: int, spacing: int, kinds: int, only_first: bool) -> Dictionary:
	var ft := feed_tiles()
	var out := {}
	for line in [1, 2]:
		var lanes: Array = []  # [key, s from, length]
		var acc := 0
		for i in ft.size():
			var m := lane_meta(ft[i][0], ft[i][1], ft[i][2], line)
			lanes.append([lane_key(i, line), acc, int(m[1])])
			acc += int(m[1])
		lanes.append([SPL_UNIT * 8 + line, acc, 179])
		acc += 179
		var moved := (k - t0) * STEP
		var j := maxi(0, ceili(float(moved) / spacing))  # (the first still short of the inputs' exits)
		while true:
			var sj := moved + acc - j * spacing
			if sj < 0:
				break
			if sj < acc:
				for ln: Array in lanes:
					if sj >= int(ln[1]) and sj < int(ln[1]) + int(ln[2]):
						if not only_first or int(ln[1]) == 0:
							if not out.has(ln[0]):
								out[ln[0]] = []
							var item: int = ITEM_A if (kinds == 1 or j % 2 == 0) else ITEM_B
							(out[ln[0]] as Array).append([100000 * line + j, item, int(ln[1]) + int(ln[2]) - sj])
						break
			j += 1
	return out


static func sl_of(k: int, items: Dictionary, keys: Array) -> Array:
	var sl: Array = []
	for key in keys:
		var its: Array = items.get(key, [])
		its.sort_custom(func(a: Array, b: Array) -> bool: return int(a[2]) < int(b[2]))
		sl.append_array([key, k, its.size()])
		for it: Array in its:
			sl.append_array([it[0], it[1], it[2], 1])
	return sl


func run_splitter_case(name: String, spacing: int, kinds: int, inset: float, ticks: int) -> Dictionary:
	var state := BeltItems.State.new()
	state.lane_inset = inset
	state.sim.edge_mode = BeltSim.EDGE_RUN_OFF
	var lanes := splitter_lanes()
	var by_key := {}
	for e: Array in lanes:
		by_key[int(e[0])] = e
	# (Scored lines: 1, 2 the feed, half 0's input, its output and belts; 3, 4 half 1's output and belts; an output
	# scored from 77 on, where items come onto it.)
	_ring = false
	_score_from = 256.0
	_score_lanes.clear()
	var ft := feed_tiles()
	for line in [1, 2]:
		for i in ft.size():
			_score_lanes.append([line, (by_key[lane_key(i, line)] as Array)[1], 1 << 20])
		_score_lanes.append([line, (by_key[SPL_UNIT * 8 + line] as Array)[1], 1 << 20])
		_score_lanes.append([line, (by_key[SPL_UNIT * 8 + 4 + line] as Array)[1], 77])
		for j in 3:
			_score_lanes.append([line, (by_key[lane_key(200 + j, line)] as Array)[1], 1 << 20])
		_score_lanes.append([line + 2, (by_key[SPL_UNIT * 8 + 6 + line] as Array)[1], 77])
		for j in 3:
			_score_lanes.append([line + 2, (by_key[lane_key(210 + j, line)] as Array)[1], 1 << 20])
	var known := {}
	var full := false
	var t0 := 1000
	var frames: Array = []
	mask_tiles.clear()
	mask_tiles.resize(16)
	var first_keys := [lane_key(0, 1), lane_key(0, 2)]
	for t in range(t0, t0 + ticks):
		var job := BeltItems.Job.new()
		job.state = state
		job.known = known.duplicate()
		job.full = full
		if t == t0:
			var lm: Array = []
			var all_keys: Array = []
			for e: Array in lanes:
				var m: PackedInt32Array = e[1]
				lm.append_array([e[0], m[0], m[1], m[2], m[3], m[4], m[5], m[6], m[7], m[8], 0, e[2]])
				all_keys.append(e[0])
			job.msgs.append({"t": "bs", "k": t, "p": PERIOD, "part": 1, "parts": 1, "lm": lm,
				"sl": sl_of(t, feed_items(t, t0, spacing, kinds, false), all_keys)})
		elif (t - t0) % PERIOD == 0:
			job.msgs.append({"t": "bs", "k": t, "p": PERIOD, "part": 1, "parts": 1,
				"sl": sl_of(t, feed_items(t, t0, spacing, kinds, true), first_keys)})
		job.fold_tick = float(t - LAG)
		job.lead = 2.0
		job.now_msec = t * 16
		job.run()
		full = not job.unknown.is_empty()
		for id in job.unknown:
			known[id] = [Vector3.ZERO, true, 0.07]
		for e2: Array in job.lat_mask_tiles:
			mask_tiles[int(e2[0])] = e2[1]
		mask_on = job.lat_lanes > 0
		if t - t0 < WARM:
			continue
		for f in FRAMES:
			frames.append(_drawn_at(state, job, float(t - LAG) + float(f) / FRAMES))
	return _score(name, frames, inset)


## The loop's centre (tiles, Godot x/z).
static func centre() -> Vector2:
	return Vector2(ORIGIN.x + W * 0.5, ORIGIN.y + H * 0.5)


## Runs one case; returns its stats.
func run_case(name: String, spacing: int, inset: float, ticks: int) -> Dictionary:
	var state := BeltItems.State.new()
	state.lane_inset = inset
	_ring = true
	_score_from = 0.0
	_score_lanes.clear()
	var tl := loop_tiles()
	for line in [1, 2]:
		for i in tl.size():
			_score_lanes.append([line, lane_meta(tl[i][0], tl[i][1], tl[i][2], line), 1 << 20])
	var known := {}
	var full := false
	var t0 := 1000
	var frames: Array = []  # per frame: PackedVector2Array of drawn places (x, z)
	mask_tiles.clear()
	mask_tiles.resize(16)
	for t in range(t0, t0 + ticks):
		var job := BeltItems.Job.new()
		job.state = state
		job.known = known.duplicate()
		job.full = full
		if t == t0:
			job.msgs.append(welcome(t, spacing))
		elif (t - t0) % PERIOD == 0:
			job.msgs.append({"t": "bs", "k": t, "p": PERIOD, "part": 1, "parts": 1})
		job.fold_tick = float(t - LAG)
		job.lead = 2.0
		job.now_msec = t * 16
		job.run()
		full = not job.unknown.is_empty()
		for e: Array in job.lat_mask_tiles:
			mask_tiles[int(e[0])] = e[1]
		mask_on = job.lat_lanes > 0
		for id in job.unknown:
			known[id] = [Vector3.ZERO, true, 0.07]
		if t - t0 < WARM:
			continue  # (settling: the drawn clock reaches the first read)
		if verbose and (t - t0) % 60 == 0:
			var ni := 0
			var nm := 0
			var nl := 0
			var rel0 := float(t - LAG) - job.clock_base
			for id in [ITEM_A, ITEM_B]:
				for e in state.draw.drawn(id, rel0):
					if e != null:
						ni += 1
						if _masked(e[0]):
							nm += 1
				for e in state.lattice.drawn_lattice(id, rel0):
					if e != null:
						nl += 1
			var lk := PackedStringArray()
			for key in state.lanes:
				var sp: int = state.lattice.drawn_speed(key)
				if sp >= 0:
					lk.append("%d:%d(%d)" % [key, sp, (state.lanes[key] as PackedInt32Array)[0]])
			print("  %s tick %d: item records drawn %d (masked %d), lattice slots %d, lattice lanes %d %s, sim items %d" % [
				name, t, ni, nm, nl, job.lat_lanes, lk, (state.sim.items_state()[0] as PackedInt64Array).size()])
		for f in FRAMES:
			var dt := float(t - LAG) + float(f) / FRAMES
			frames.append(_drawn_at(state, job, dt))
	return _score(name, frames, inset)


func _drawn_at(state: BeltItems.State, job: BeltItems.Job, t: float) -> PackedVector2Array:
	var out := PackedVector2Array()
	var places := PackedVector2Array()
	var cosines := PackedFloat32Array()
	var rel := t - job.clock_base
	for id in [ITEM_A, ITEM_B]:
		if state.draw != null:
			for e in state.draw.drawn(id, rel):
				if e != null:
					var p: Vector3 = e[0]
					if not _masked(p):
						out.append(Vector2(p.x, p.z))
						places.append(Vector2(p.x, p.z))
						cosines.append(float(e[1]))
		if state.lattice != null and state.lattice.has_method("drawn_lattice"):
			for e in state.lattice.drawn_lattice(id, rel):
				if e != null:
					var p: Vector3 = e[0]
					out.append(Vector2(p.x, p.z))
					lat_marks[Vector2(p.x, p.z)] = true
					places.append(Vector2(p.x, p.z))
					cosines.append(float(e[1]))
	_facings.append([places, cosines])
	return out


## (--belt-item-yaw) The scored frames' facings: [distinct turns (degrees, to 0.1), frame-to-frame changes over
## YAW_STEP of an item matched by place, the largest such change (degrees), items matched].
func _score_yaw(name: String) -> Dictionary:
	var distinct := {}
	var jumps := 0
	var worst := 0.0
	var matched := 0
	var prev_p := PackedVector2Array()
	var prev_a := PackedFloat32Array()
	for fr: Array in _facings:
		var pl: PackedVector2Array = fr[0]
		var cs: PackedFloat32Array = fr[1]
		var ang := PackedFloat32Array()
		ang.resize(cs.size())
		for i in cs.size():
			ang[i] = rad_to_deg(acos(clampf(cs[i], -1.0, 1.0)))
			distinct[snappedf(ang[i], 0.1)] = true
			var best := YAW_MATCH
			var bj := -1
			for j in prev_p.size():
				var dd := prev_p[j].distance_to(pl[i])
				if dd < best:
					best = dd
					bj = j
			if bj >= 0:
				matched += 1
				var dj := absf(ang[i] - prev_a[bj])
				worst = maxf(worst, dj)
				if dj > YAW_STEP:
					jumps += 1
		prev_p = pl
		prev_a = ang
	_facings.clear()
	var res := {"distinct": distinct.size(), "jumps": jumps, "worst": worst, "matched": matched}
	print("belt_bends %s facings: %d distinct turn(s) %s, %d of %d matched frame steps turned over %.0f deg (worst %.1f deg)" % [
		name, distinct.size(), distinct.keys().slice(0, 6), jumps, matched, YAW_STEP, worst])
	return res


## Where on the loop a drawn place is: each line's lanes sampled every SAMPLE steps of line position as the
## drawing places them (the meta moved to the lane offset, a curve's position mapped round its circle by angle:
## belt_items.gd Job._point_m), [line, logical distance from lane 0's exit backwards... as a line's distance
## forwards], the nearest sample's.
const SAMPLE := 2
var _grid := {}  # Vector2i cell (1/8 tile) -> PackedInt32Array of sample indices
var _samples_p := PackedVector2Array()
var _samples_s := PackedFloat32Array()
var _samples_line := PackedInt32Array()
var _samples_curve := PackedByteArray()
var _line_total := {}
var _score_lanes: Array = []  # [line, raw meta, the position it is scored from (its entry, or where items come on)]
var _ring := true  # the lines close on themselves (the loop)
var _score_from := 0.0  # moves scored from this far along each line (the splitter case: past its fed first belt)


func _build_samples(inset: float) -> void:
	_grid.clear()
	_samples_p = PackedVector2Array()
	_samples_s = PackedFloat32Array()
	_samples_line = PackedInt32Array()
	_samples_curve = PackedByteArray()
	var s0_of := {}  # line -> distance so far: forwards along it from its first lane's entry
	for e: Array in _score_lanes:
		var line: int = e[0]
		var raw: PackedInt32Array = e[1]
		var from_pos: int = e[2]
		var first := not s0_of.has(line)
		var s0: float = s0_of.get(line, 0.0)
		var m := LaneInset.shifted(raw, inset)
		var arc := BeltItems.Job._arc(m) if m[0] == BeltSim.CURVE else PackedFloat64Array()
		var top := mini(from_pos, int(m[1]))
		for pos in range(top - (0 if first else SAMPLE), -1, -SAMPLE):  # (a lane's entry is the lane before's exit)
			var w := _point_m(m, arc, float(pos))
			var idx := _samples_p.size()
			_samples_p.append(w)
			_samples_s.append(s0 + float(top - pos))
			_samples_line.append(line)
			_samples_curve.append(1 if m[0] == BeltSim.CURVE else 0)
			var cell := Vector2i(floori(w.x * 8.0), floori(w.y * 8.0))
			if not _grid.has(cell):
				_grid[cell] = PackedInt32Array()
			var arr: PackedInt32Array = _grid[cell]
			arr.append(idx)
			_grid[cell] = arr
		s0_of[line] = s0 + float(top)
	for line in s0_of:
		_line_total[line] = float(s0_of[line]) if _ring else 1.0e9


## belt_items.gd Job._point_m's place (x, z tiles).
static func _point_m(m: PackedInt32Array, arc: PackedFloat64Array, pos: float) -> Vector2:
	var fr := clampf(pos / maxf(m[1], 1.0), 0.0, 1.0)
	if m[0] == BeltSim.CURVE and arc.size() >= 5:
		return LaneInset.curve_xy(arc, fr) / 256.0  # (with --belt-curve-speed's profile, as the drawing)
	return Vector2(lerpf(m[3], m[7], fr) / 256.0, lerpf(m[4], m[8], fr) / 256.0)


## The nearest sample to a drawn place: its index, or -1 (none within an eighth of a tile).
func _nearest(p: Vector2) -> int:
	var cx := floori(p.x * 8.0)
	var cy := floori(p.y * 8.0)
	var best := 1.0 / 64.0
	var bi := -1
	for dx in range(-1, 2):
		for dy in range(-1, 2):
			var arr = _grid.get(Vector2i(cx + dx, cy + dy))
			if arr == null:
				continue
			for idx in (arr as PackedInt32Array):
				var d2 := p.distance_squared_to(_samples_p[idx])
				if d2 < best:
					best = d2
					bi = idx
	return bi


## The distance along its line of a drawn place near sample idx: projected on the segment to the sample before
## or after it (on the same line), whichever it lies along.
func _s_at(idx: int, p: Vector2) -> float:
	var best_s := float(_samples_s[idx])
	var best_d := INF
	for j in [idx - 1, idx + 1]:
		if j < 0 or j >= _samples_p.size() or _samples_line[j] != _samples_line[idx]:
			continue
		if absf(_samples_s[j] - _samples_s[idx]) > SAMPLE * 1.5:
			continue
		var a := _samples_p[idx]
		var b := _samples_p[j]
		var ab := b - a
		var l2 := ab.length_squared()
		if l2 <= 0.0:
			continue
		var u := clampf((p - a).dot(ab) / l2, 0.0, 1.0)
		var d := p.distance_squared_to(a + ab * u)
		if d < best_d:
			best_d = d
			best_s = lerpf(_samples_s[idx], _samples_s[j], u)
	return best_s


## The lattice's mask (f3d_belt_mask) as belt_path.gdshaderinc reads it: an item record (not a lattice slot) whose
## place falls in a marked cell isn't drawn.
var mask_tiles: Array = []
var mask_on := false
var lat_marks := {}  # (--trace) drawn places that are lattice slots


func _masked(p: Vector3) -> bool:
	if not mask_on:
		return false
	var side := 2048
	var cx := posmod(floori(p.x * 4.0), side)
	var cz := posmod(floori(p.z * 4.0), side)
	var img = mask_tiles[(cz >> 9) * 4 + (cx >> 9)]
	if img == null:
		return false
	return (img as Image).get_pixel(cx & 511, cz & 511).r > 0.5


## Frame to frame: each drawn place as [line, distance along it]; its nearest on the same line the frame before
## (within half a gap behind or ahead); its move against the belt's travel in a frame (logical, 1/256 tile).
func _score(name: String, frames: Array, inset: float) -> Dictionary:
	_build_samples(inset)
	var expect := float(STEP) / FRAMES
	var backs := 0
	var fast := 0
	var slow := 0
	var moves := 0
	var off_lane := 0
	var off10 := 0  # moves more than 20% off the belt's speed
	var buckets := {}  # (verbose) back, fast and slow moves by 100 frames
	var worst_hi := 0.0
	var worst_lo := INF
	var counts := {}
	var drawn_speed := {0: [0.0, 0], 1: [0.0, 0]}  # straight / curve: drawn tiles moved per logical step
	var prev: Array = []  # [line, s, place]
	for fi in frames.size():
		var b: PackedVector2Array = frames[fi]
		counts[b.size()] = int(counts.get(b.size(), 0)) + 1
		var cur: Array = []
		for p in b:
			var idx := _nearest(p)
			if idx < 0:
				off_lane += 1
				if verbose and off_lane < 6:
					print("  %s off its lane: frame %d at (%.3f, %.3f)" % [name, fi, p.x, p.y])
				continue
			var s_at := _s_at(idx, p)
			if s_at < _score_from:
				continue  # (the fed first belt: read every update, not this test's)
			cur.append([_samples_line[idx], s_at, p, _samples_curve[idx]])
		if not trace.is_empty() and fi >= int(trace[3]) and fi <= int(trace[4]):
			var ss := PackedStringArray()
			for e: Array in cur:
				if int(e[0]) == int(trace[0]) and float(e[1]) >= float(trace[1]) and float(e[1]) <= float(trace[2]):
					ss.append("%.2f%s" % [float(e[1]), "L" if lat_marks.has(e[2]) else ""])
			print("  trace %s frame %d: %s" % [name, fi, " ".join(ss)])
		if fi > 0:
			for e: Array in cur:
				var total: float = _line_total[int(e[0])]
				var best := 32.0
				var bd := 0.0
				var bq := Vector2.ZERO
				var found := false
				for o: Array in prev:
					if int(o[0]) != int(e[0]):
						continue
					var d := fposmod(float(e[1]) - float(o[1]) + total * 0.5, total) - total * 0.5
					if absf(d) < absf(best):
						best = d
						bd = d
						bq = o[2]
						found = true
				if not found:
					continue
				var ratio := bd / expect
				moves += 1
				if ratio < -0.3 or ratio > 1.6 or ratio < 0.4:
					var bk := fi / 100 * 100
					buckets[bk] = int(buckets.get(bk, 0)) + 1
				if ratio < -0.3:
					backs += 1
					if verbose and fi >= vfrom and backs < vfrom_n:
						print("  %s back: frame %d line %d s %.1f moved %.2f (%.2fx) at (%.3f, %.3f)" % [name, fi, e[0], e[1], bd, ratio, (e[2] as Vector2).x, (e[2] as Vector2).y])
				elif ratio > 1.6:
					fast += 1
					if verbose and fi >= vfrom and fast < vfrom_n:
						print("  %s fast: frame %d line %d s %.1f moved %.2f (%.2fx)" % [name, fi, e[0], e[1], bd, ratio])
				elif ratio < 0.4:
					slow += 1
					if verbose and fi >= vfrom and slow < vfrom_n:
						print("  %s slow: frame %d line %d s %.1f moved %.2f (%.2fx)" % [name, fi, e[0], e[1], bd, ratio])
				worst_hi = maxf(worst_hi, ratio)
				worst_lo = minf(worst_lo, ratio)
				if ratio < 0.8 or ratio > 1.2:
					off10 += 1
					if verbose and fi >= vfrom and off10 < (8 if vfrom == 0 else 400):
						print("  %s off 20%%: frame %d line %d s %.2f moved %.2f (%.2fx)" % [name, fi, e[0], e[1], bd, ratio])
				if ratio > 0.4 and ratio < 1.6:
					var ds: Array = drawn_speed[int(e[3])]
					ds[0] = float(ds[0]) + (e[2] as Vector2).distance_to(bq) * 256.0 / bd
					ds[1] = int(ds[1]) + 1
		prev = cur
	if verbose:
		print("  %s back/fast/slow by 100 frames: %s" % [name, buckets])
	var sp_s: Array = drawn_speed[0]
	var sp_c: Array = drawn_speed[1]
	var res := {"name": name, "frames": frames.size(), "moves": moves, "backs": backs, "fast": fast, "slow": slow,
		"hi": worst_hi, "lo": worst_lo, "counts": counts, "off_lane": off_lane, "off10": off10,
		"curve_speed": float(sp_c[0]) / maxi(int(sp_c[1]), 1), "straight_speed": float(sp_s[0]) / maxi(int(sp_s[1]), 1)}
	print("belt_bends %s (lane offset %.3f): %d frames, %d moves: back %d, fast %d, slow %d (ratio %.2f..%.2f, %d over 20%% off), off lane %d, drawn tiles per step curves %.3f straights %.3f, counts %s" % [
		name, inset, res["frames"], moves, backs, fast, slow, worst_lo, worst_hi, off10, off_lane,
		res["curve_speed"], res["straight_speed"], counts])
	return res


## Whether a place is on one of the loop's corner tiles.
static func _on_curve(p: Vector2) -> bool:
	var tx := floori(p.x) - ORIGIN.x
	var ty := floori(p.y) - ORIGIN.y
	return (tx == 0 or tx == W - 1) and (ty == 0 or ty == H - 1)


func _initialize() -> void:
	for a in OS.get_cmdline_user_args():
		if a == "--verbose":
			verbose = true
		if a == "--old-yaw":
			ItemCards.max_yaw = ItemCards.MAX_YAW
		if a == "--old":
			# (Every switch of this fix as before: the test must fail.)
			BeltLattice.run_phase = false
			BeltLattice.lone_full = true
			BeltItems.Job.split_glide = false
		if a == "--gd-lattice":
			BeltItems.State.lattice_native = false  # (the GDScript twin, to compare)
		if a == "--step=off":
			BeltLattice.creep_step = false  # (--belt-draw-lattice-creep=off: standing lanes as before step)
		if a == "--curve=old":
			LaneInset.curve_speed = false  # (--belt-curve-speed=old: plain arcs at a pack's offset)
		if a == "--lattice=map":
			BeltLattice.run_phase = false
		if a == "--lattice=sim":
			BeltLattice.world = false
		if a == "--lattice=straight":
			BeltLattice.world_all = false
		if a.begins_with("--vfrom="):
			vfrom = a.substr(8).to_int()
			vfrom_n = 1 << 30
		if a.begins_with("--trace="):
			trace = a.substr(8).split(",")
	var only := ""
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--only="):
			only = a.substr(7)
	if not NativeLibrary.ensure():
		print("belt_bends: native library not loaded (GDScript paths)")
	if ClassDB.class_exists("BeltLatticeNative"):
		print("belt_bends: lattice run phase %s (switch %s)" % [ClassDB.class_has_method("BeltLatticeNative", "set_run_phase"), BeltLattice.run_phase])
	var cases := [
		["sparse", 96, LaneInset.DEFAULT],
		["sparse-inset", 96, 0.16],
		["packed", 64, LaneInset.DEFAULT],
		["packed-inset", 64, 0.16],
		["splitter", 64, LaneInset.DEFAULT, 2],
		["splitter-one-kind", 64, LaneInset.DEFAULT, 1],
		["splitter-inset", 64, 0.16, 2],
	]
	for cs: Array in cases:
		if not only.is_empty() and only != cs[0]:
			continue
		var name: String = cs[0]
		var splitter := cs.size() > 3
		_facings.clear()
		var r := run_splitter_case(name, cs[1], cs[3], cs[2], 420) if splitter else run_case(name, cs[1], cs[2], 420)
		var y := _score_yaw(name)
		check(int(y["matched"]) > 1000, "%s: drawn items matched frame to frame (%d)" % [name, y["matched"]])
		check(int(y["distinct"]) == 1, "%s: identical items share one facing (%d distinct)" % [name, y["distinct"]])
		check(int(y["jumps"]) == 0, "%s: no item's facing changes over %.0f deg a frame (%d, worst %.1f deg)" % [
			name, YAW_STEP, y["jumps"], y["worst"]])
		var exact := is_equal_approx(float(cs[2]), LaneInset.DEFAULT)
		check(int(r["moves"]) > 1000, "%s: items drawn and moving (%d moves)" % [name, r["moves"]])
		check(int(r["backs"]) == 0, "%s: no drawn item steps back (%d)" % [name, r["backs"]])
		check(int(r["off_lane"]) == 0, "%s: every drawn item on its lane (%d off)" % [name, r["off_lane"]])
		if not splitter:
			check((r["counts"] as Dictionary).size() == 1, "%s: the same number drawn every frame (%s)" % [name, r["counts"]])
		if exact and splitter:
			# (No stall and no jump. Not yet within 20%: a lattice slot crosses a curve on a straight chord a gap long, so
			# on an inner curve it pulses about 25-50% about the belt's speed and cuts 0.03 tile in; the crossing into a
			# splitter's output lags a third of a step once. Reported, not this fix's.)
			check(int(r["fast"]) == 0 and int(r["slow"]) == 0, "%s: no stall or jump (fast %d, slow %d; %d over 20%% off)" % [
				name, r["fast"], r["slow"], r["off10"]])
		elif exact:
			# (Factorio's lane offset: a curve's lane is as long drawn as its line, so the speed is the belt's all along.)
			check(int(r["fast"]) == 0 and int(r["slow"]) == 0 and int(r["off10"]) == 0,
				"%s: drawn speed the belt's within 20%% (fast %d, slow %d, %d over 20%% off)" % [name, r["fast"], r["slow"], r["off10"]])
		else:
			# (A pack's narrower lanes: a curve's inner lane is longer drawn than its line (136 vs 106 at 0.16), its outer
			# shorter; --belt-curve-speed eases the drawn path to the line's length (belt_curve_speed_test), so no move is
			# over 1.6x on the line. Left: ~0.003-tile projection noise at curve ends (slowest ~0.4x a frame). With
			# --curve=old: 124 fast moves on the sparse loop.)
			check(float(r["hi"]) < 2.5, "%s: no jump forwards (worst %.2fx the belt's speed)" % [name, r["hi"]])
			if not splitter or LaneInset.curve_speed:
				check(int(r["fast"]) == 0, "%s: no move over 1.6x along the line round curves (%d)" % [name, r["fast"]])
	print("belt_bends_test: %d checks, %s" % [checks, "PASS" if fails == 0 else "%d FAIL" % fails])
	quit(1 if fails > 0 else 0)
