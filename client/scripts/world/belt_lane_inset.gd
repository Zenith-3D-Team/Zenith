extends RefCounted
## A pack's belt may be narrower than Factorio's: pack.json "belt_lane_offset" is the distance (tiles) of an
## item lane from the belt's centre line (absent: Factorio's own, DEFAULT). Drawing only: belt_items.gd keeps
## the simulation's lane geometry as the bridge sent it and gives the drawing (the records, the lattice, the C++
## draw) the lane moved in to this offset, so no item's position along its lane changes.
## --belt-lane-offset=<tiles> overrides the pack (a test, a try-out); 0 or less is the key absent.

## Factorio's lane distance (belt_lanes.gd LANE, measured in 2.1.23).
const DEFAULT := 0.234
const TILE := 256.0  # lane meta's units a tile
const CURVE := 2  # BeltSim.CURVE (lane meta kind)

## The offset the packs in use ask for the belt (or DEFAULT), from the pack the belt model comes from.
static func wanted(pack: Dictionary) -> float:
	var v := _arg()
	if v <= 0.0:
		v = float((pack.get("info", {}) as Dictionary).get("belt_lane_offset", 0.0))
	return clampf(v, 0.05, DEFAULT) if v > 0.0 else DEFAULT


static func _arg() -> float:
	return _flag("--belt-lane-offset=")


## The height (tiles) of the belt surface the items rest on, from pack.json "belt_item_height" (a modeller's
## belt top, measured from the model's Belt_Surface); `top` + `lift` (Zenith's own: the model's top and a
## little over it) when the pack doesn't say. --belt-item-height=<tiles> overrides the pack (0 or less: not).
static func item_height(pack: Dictionary, top: float, lift: float) -> float:
	var v := _flag("--belt-item-height=")
	if v <= 0.0:
		v = float((pack.get("info", {}) as Dictionary).get("belt_item_height", 0.0))
	return v if v > 0.0 else top + lift


static func _flag(prefix: String) -> float:
	for a in OS.get_cmdline_args():
		if a.begins_with(prefix):
			return a.substr(len(prefix)).to_float()
	return 0.0


## Lane meta [kind, length, step, x0, y0, xm, ym, x1, y1] (1/256 tile) with the lane moved from DEFAULT to
## `offset` from its belt's centre line: a straight lane across its way towards the middle of its tile (a
## splitter's halves too: each lane lies inside one tile), a curve's about its corner towards the middle radius.
static func shifted(meta: PackedInt32Array, offset: float) -> PackedInt32Array:
	var d := (DEFAULT - offset) * TILE
	if d <= 0.0 or meta.size() < 9:
		return meta
	var out := meta.duplicate()
	if meta[0] == CURVE:
		var arc := _circle(meta)
		if arc.is_empty():
			return meta
		var k := 1.0 - signf(arc[2] - TILE * 0.5) * d / arc[2]
		for i in [3, 5, 7]:
			out[i] = roundi(arc[0] + (meta[i] - arc[0]) * k)
			out[i + 1] = roundi(arc[1] + (meta[i + 1] - arc[1]) * k)
		return out
	var dx := absi(meta[7] - meta[3])
	var dy := absi(meta[8] - meta[4])
	if dx == 0 and dy == 0:
		return meta
	# (Along x the lane's y is across the belt, and the other way about.)
	var across := 4 if dx >= dy else 3
	for i in [across, across + 2, across + 4]:
		var c := (floorf(meta[i] / TILE) + 0.5) * TILE
		out[i] = roundi(meta[i] + signf(c - meta[i]) * minf(d, absf(c - meta[i])))
	return out


## The circle through a curve lane's three points: [centre x, centre y, radius].
static func _circle(m: PackedInt32Array) -> PackedFloat64Array:
	var ax := float(m[3])
	var ay := float(m[4])
	var bx := float(m[5])
	var by := float(m[6])
	var cx := float(m[7])
	var cy := float(m[8])
	var d := 2.0 * (ax * (by - cy) + bx * (cy - ay) + cx * (ay - by))
	if absf(d) < 1e-6:
		return PackedFloat64Array()
	var a2 := ax * ax + ay * ay
	var b2 := bx * bx + by * by
	var c2 := cx * cx + cy * cy
	var ux := (a2 * (by - cy) + b2 * (cy - ay) + c2 * (ay - by)) / d
	var uy := (a2 * (cx - bx) + b2 * (ax - cx) + c2 * (bx - ax)) / d
	return PackedFloat64Array([ux, uy, Vector2(ax - ux, ay - uy).length()])

## --belt-curve-speed=old: a curve drawn as a plain arc at the pack's offset (before). On (the default): items keep
## their speed round curves (belt_curve_map.h, the C++ twin, the same steps): with a narrower pack lane a curve's
## inner lane was drawn 136 steps long against the game's 106 and its outer 266 against 295, so items ran ~29%
## faster round inner curves and ~10% slower round outer ones, jumping at the ends. Drawing only: the lane's radius
## blends from the pack's at the curve's ends towards the one its real length asks for in its middle
## (--belt-curve-blend=<0..1>, sin^2: no kink), and the length left over is eased along the curve (a plateau with
## smoothstep ramps), so at both ends each item is where the game has it and at the straight belts' speed.
static var curve_speed := true
static var curve_blend_set := 0.75
const CURVE_N := 64  # belt_curve_map.h N
const CURVE_EASE_Q := 0.2  # EASE_Q
const CURVE_SAME := 2.0  # SAME (1/256 tile)
## Where a curve arc's profile starts (curve_arc: [cx, cy, r, a0, sweep] then [r0, dr, sweep, length, drawn, lengths,
## speeds]).
const CURVE_AT := 5


## The blend in use: 0 (plain arcs) with --belt-curve-speed=old.
static func curve_blend() -> float:
	return clampf(curve_blend_set, 0.0, 1.0) if curve_speed else 0.0


## Reads --belt-curve-speed and --belt-curve-blend from `args`.
static func read_flags(args: PackedStringArray) -> void:
	for a in args:
		if a.begins_with("--belt-curve-speed="):
			curve_speed = a.substr(19) != "old"
		elif a.begins_with("--belt-curve-blend="):
			curve_blend_set = clampf(a.substr(19).to_float(), 0.0, 1.0)


## A curve's profile (belt_curve_map.h build): [r0, dr, sweep, length, drawn, length at u = i / CURVE_N ..., |dP/du|
## there ...]; empty
## (a plain arc) where blend <= 0 or the radius already fits its length.
static func curve_profile(r0: float, sweep: float, length: float, blend: float) -> PackedFloat64Array:
	var a := absf(sweep)
	if blend <= 0.0 or a < 1e-6 or r0 <= 0.0 or length <= 0.0:
		return PackedFloat64Array()
	var rt := length / a
	if absf(rt - r0) < CURVE_SAME:
		return PackedFloat64Array()
	var dr := minf(blend, 1.0) * (rt - r0)
	var p := PackedFloat64Array([r0, dr, sweep, length, 0.0])
	p.resize(5 + 2 * (CURVE_N + 1))
	p[5] = 0.0
	var h := 1.0 / CURVE_N
	var o := 6 + CURVE_N  # (the speeds)
	for i in CURVE_N + 1:
		p[o + i] = _curve_speed(r0, dr, sweep, i * h)
	for i in CURVE_N:
		var u0 := i * h
		p[6 + i] = p[5 + i] + h / 6.0 * (p[o + i] + 4.0 * _curve_speed(r0, dr, sweep, u0 + 0.5 * h) + p[o + i + 1])
	p[4] = p[5 + CURVE_N]
	return p


static func _curve_bump(u: float) -> float:
	var s := sin(PI * u)
	return s * s


static func _curve_speed(r0: float, dr: float, sweep: float, u: float) -> float:
	var r := r0 + dr * _curve_bump(u)
	var rd := dr * PI * sin(2.0 * PI * u)
	return sqrt(rd * rd + r * r * sweep * sweep)


## belt_curve_map.h ease: the leftover length's share at `fr`, flat at both ends.
static func curve_ease(fr: float) -> float:
	var q := CURVE_EASE_Q
	if fr <= 0.0:
		return 0.0
	if fr >= 1.0:
		return 1.0
	var s: float
	if fr < q:
		var t := fr / q
		s = q * (t * t * t - 0.5 * t * t * t * t)
	elif fr <= 1.0 - q:
		s = 0.5 * q + (fr - q)
	else:
		var t := (1.0 - fr) / q
		s = (1.0 - q) - q * (t * t * t - 0.5 * t * t * t * t)
	return s / (1.0 - q)


## Where line share `fr` is drawn on a profile starting at `o` in `p`: (u, 0..1 of the sweep; r, from the centre).
static func curve_at(p: PackedFloat64Array, o: int, fr: float) -> Vector2:
	fr = clampf(fr, 0.0, 1.0)
	var s := p[o + 3] * fr + (p[o + 4] - p[o + 3]) * curve_ease(fr)
	var b := o + 5
	# (upper bound: the first length past s.)
	var lo := 0
	var hi := CURVE_N + 1
	while lo < hi:
		var mid := (lo + hi) >> 1
		if p[b + mid] > s:
			hi = mid
		else:
			lo = mid + 1
	var i := clampi(lo - 1, 0, CURVE_N - 1)
	var w := p[b + i + 1] - p[b + i]
	var t := clampf((s - p[b + i]) / w, 0.0, 1.0) if w > 0.0 else 0.0
	# (u over the piece by cubic Hermite: u's slope du/ds = 1 / |dP/du| at both knots.)
	var t2 := t * t
	var t3 := t2 * t
	var du := (-2.0 * t3 + 3.0 * t2) / CURVE_N
	var v0 := p[b + CURVE_N + 1 + i]
	var v1 := p[b + CURVE_N + 2 + i]
	if w > 0.0 and v0 > 0.0 and v1 > 0.0:
		du += (t3 - 2.0 * t2 + t) * w / v0 + (t3 - t2) * w / v1
	var u := clampf(float(i) / CURVE_N + du, 0.0, 1.0)
	return Vector2(u, p[o] + p[o + 1] * _curve_bump(u))


## A curve's arc [cx, cy, r, a0, sweep] (belt_items.gd _arc) with its profile for a lane `length` long (CURVE_AT on),
## or as it was where the curve keeps a plain arc.
static func curve_arc(arc: PackedFloat64Array, length: int) -> PackedFloat64Array:
	if arc.size() < 5:
		return arc
	var p := curve_profile(arc[2], arc[4], float(length), curve_blend())
	if p.is_empty():
		return arc
	var out := arc.duplicate()
	out.append_array(p)
	return out


## Where line share `f` of a curve lane is drawn (1/256 tile), from its arc (curve_arc).
static func curve_xy(arc: PackedFloat64Array, f: float) -> Vector2:
	var u := f
	var r := arc[2]
	if arc.size() > CURVE_AT + 5:
		var ur := curve_at(arc, CURVE_AT, f)
		u = ur.x
		r = ur.y
	var a := arc[3] + arc[4] * u
	return Vector2(arc[0] + cos(a) * r, arc[1] + sin(a) * r)
