extends SceneTree
## Items keep their speed round curves with a pack's narrower lanes (--belt-curve-speed, belt_lane_inset.gd
## curve_profile and its C++ twin belt_curve_map.h): for a right curve's inner and outer lanes at the pack offsets
## 0.16 and 0.21 (and Factorio's 0.234, which must stay a plain arc), the drawn path's speed along the curve (world
## distance per step of the simulation's line position, 1.0 = the straight belts') before and after, no step back,
## the ends exactly where the plain arc (the game's place) has them and at the straight's speed, no kink at the
## ends (the path's direction there the straight lane's), the share of the length gap closed and the widest lane
## spacing mid-curve; the C++ draw's and lattice's points (BeltDrawNative / BeltLatticeNative lane_point) and the
## GDScript job's (Job._point: the inserter hands' pick and drop points, belt_items.gd take_hands) the same.
##
##   godot --headless --audio-driver Dummy --path client --log-file <abs>/godot.log -s res://tests/belt_curve_speed_test.gd
##       [-- --old: --belt-curve-speed=old, which fails]

const BeltItems := preload("res://scripts/world/belt_items.gd")
const BeltSim := preload("res://scripts/world/belt_sim.gd")
const LaneInset := preload("res://scripts/world/belt_lane_inset.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const Bends := preload("res://tests/belt_bends_test.gd")
const BeltLattice := preload("res://scripts/world/belt_lattice.gd")

const TILE := Vector2i(10, 20)
const SAMPLES := 4000
## Speed band the eased curve must stay in (ratio to the straight belts'), per offset: the inner lane can't be
## drawn shorter than its chord (123 steps at 0.16 vs the game's 106) without moving its ends, so its average is
## at least 1.16 there; the band is the eased peak's.
const BAND := {0.16: [0.9, 1.3], 0.21: [0.95, 1.1]}

var fails := 0
var checks := 0


func check(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		fails += 1
		printerr("FAIL: ", what)


## The plain arc of a (shifted) curve meta: belt_items.gd Job._arc with the switch off.
static func plain_arc(m: PackedInt32Array) -> PackedFloat64Array:
	var was := LaneInset.curve_speed
	LaneInset.curve_speed = false
	var a := BeltItems.Job._arc(m)
	LaneInset.curve_speed = was
	return a


## A curve's drawn place at line share `f` from its centre (1/256 tile, in doubles: Vector2 is single precision,
## too coarse at map coordinates for these small steps): belt_lane_inset.gd curve_xy's steps.
static func xyd(arc: PackedFloat64Array, f: float) -> PackedFloat64Array:
	var u := f
	var r := arc[2]
	if arc.size() > LaneInset.CURVE_AT + 5:
		u = LaneInset.curve_at(arc, LaneInset.CURVE_AT, f).x
		r = arc[LaneInset.CURVE_AT] + arc[LaneInset.CURVE_AT + 1] * LaneInset._curve_bump(u)
	var a := arc[3] + arc[4] * u
	return PackedFloat64Array([cos(a) * r, sin(a) * r])


static func dist(a: PackedFloat64Array, b: PackedFloat64Array) -> float:
	return sqrt((a[0] - b[0]) * (a[0] - b[0]) + (a[1] - b[1]) * (a[1] - b[1]))


static func ang(a: PackedFloat64Array, b: PackedFloat64Array) -> float:
	return atan2(b[1] - a[1], b[0] - a[0])


## Speed along a curve: [min, max, at the entry, at the exit, steps back, largest change between samples].
static func speeds(arc: PackedFloat64Array, length: float) -> Array:
	var lo := INF
	var hi := 0.0
	var first := 0.0
	var last := 0.0
	var backs := 0
	var dmax := 0.0
	var prev_v := -1.0
	var prev_u := -1.0
	var h := 1.0 / SAMPLES
	for i in SAMPLES:
		var f0 := i * h
		var v := dist(xyd(arc, f0), xyd(arc, f0 + h)) / (h * length)
		if arc.size() > LaneInset.CURVE_AT + 5:
			var u := LaneInset.curve_at(arc, LaneInset.CURVE_AT, f0 + h).x
			if u <= prev_u:
				backs += 1
			prev_u = u
		lo = minf(lo, v)
		hi = maxf(hi, v)
		if i == 0:
			first = v
		last = v
		if prev_v >= 0.0:
			dmax = maxf(dmax, absf(v - prev_v))
		prev_v = v
	return [lo, hi, first, last, backs, dmax]


func _initialize() -> void:
	var has_native := NativeLibrary.ensure() and ClassDB.class_exists("BeltDrawNative") \
			and ClassDB.class_has_method("BeltDrawNative", "set_curve_blend")
	if not has_native:
		print("belt_curve_speed: native draw without set_curve_blend (old library): parity checks skipped")
	LaneInset.curve_speed = not OS.get_cmdline_user_args().has("--old")  # (-- --old: plain arcs as before, which fails)
	LaneInset.curve_blend_set = 0.75
	var din := Vector2i(1, 0)
	var dout := Vector2i(0, 1)  # east, turning right to the south
	for inset in [0.16, 0.21, LaneInset.DEFAULT]:
		var mid_r := {}  # line -> radius mid-curve (tiles)
		for line in [1, 2]:
			var raw := Bends.lane_meta(TILE, din, dout, line)
			var m := LaneInset.shifted(raw, float(inset))
			var length := float(m[1])
			var old := plain_arc(m)
			var arc := BeltItems.Job._arc(m)
			var name := "%s %.3f" % ["inner" if length < 200.0 else "outer", inset]
			if is_equal_approx(inset, LaneInset.DEFAULT):
				check(arc == old, "%s: Factorio's lane keeps the plain arc" % name)
				continue
			check(arc.size() > LaneInset.CURVE_AT + 5, "%s: eased (profile made)" % name)
			if arc.size() <= LaneInset.CURVE_AT + 5:
				continue
			var d0 := absf(old[4]) * old[2]
			var dn := arc[LaneInset.CURVE_AT + 4]
			var so := speeds(old, length)
			var sn := speeds(arc, length)
			var closed := (d0 - dn) / (d0 - length)
			mid_r[line] = LaneInset.curve_at(arc, LaneInset.CURVE_AT, 0.5).y / 256.0
			print("belt_curve_speed %s: length %d, drawn %.1f -> %.1f (gap closed %.0f%%); speed before %.3f..%.3f (ends %.3f, jump %.3f), after %.3f..%.3f (ends %.3f / %.3f, largest step %.4f), backs %d" % [
				name, int(length), d0, dn, closed * 100.0, so[0], so[1], so[2], absf(so[2] - 1.0), sn[0], sn[1], sn[2], sn[3], sn[5], sn[4]])
			var band: Array = BAND[inset]
			check(float(sn[0]) >= float(band[0]) and float(sn[1]) <= float(band[1]),
				"%s: speed within %.2f..%.2f (%.3f..%.3f)" % [name, band[0], band[1], sn[0], sn[1]])
			check(absf(float(sn[1]) - 1.0) < absf(float(so[1]) - 1.0) + 0.01 and absf(float(sn[0]) - 1.0) < absf(float(so[0]) - 1.0) + 0.01,
				"%s: no wider off the straight's speed than before" % name)
			check(absf(float(sn[2]) - 1.0) < 0.01 and absf(float(sn[3]) - 1.0) < 0.01,
				"%s: the straight's speed at both ends (%.4f, %.4f), no jump" % [name, sn[2], sn[3]])
			check(float(sn[5]) < 0.005, "%s: speed changes smoothly (largest step %.4f)" % [name, sn[5]])
			check(int(sn[4]) == 0, "%s: never back along the curve (%d)" % [name, sn[4]])
			check(closed > 0.15, "%s: part of the length gap closed (%.0f%%)" % [name, closed * 100.0])
			for f in [0.0, 1.0]:
				var off := dist(xyd(arc, f), xyd(old, f))
				var off32 := LaneInset.curve_xy(arc, f).distance_to(LaneInset.curve_xy(old, f))
				check(off < 1e-9 and off32 == 0.0, "%s: at %d the game's place (%.10f off)" % [name, int(f), off])
			# (No kink: the path's direction at the ends is the plain arc's, the straight lane's.)
			for e in [[0.0, 1e-5], [1.0, 1.0 - 1e-5]]:
				var dk := absf(wrapf(ang(xyd(arc, e[0]), xyd(arc, e[1])) - ang(xyd(old, e[0]), xyd(old, e[1])), -PI, PI))
				check(dk < 0.002, "%s: no kink at %d (%.5f rad)" % [name, int(e[0]), dk])
			if has_native:
				_parity(name, m, arc)
		if mid_r.size() == 2:
			var sp := float(mid_r[2]) - float(mid_r[1])
			print("belt_curve_speed %.3f: lane spacing straight %.3f, mid-curve %.3f (Factorio's %.3f)" % [inset, 2.0 * inset, absf(sp), 2.0 * LaneInset.DEFAULT])
			check(absf(sp) > 2.0 * inset + 0.01 and absf(sp) <= 2.0 * LaneInset.DEFAULT + 0.01,
				"%.3f: mid-curve spacing %.3f between the pack's and Factorio's" % [inset, absf(sp)])
	# --belt-curve-speed=old: plain arcs.
	LaneInset.curve_speed = false
	var m0 := LaneInset.shifted(Bends.lane_meta(TILE, din, dout, 1), 0.16)
	check(BeltItems.Job._arc(m0).size() == 5, "--belt-curve-speed=old: plain arc")
	if has_native:
		var st := BeltItems.State.new()
		st.curve_blend()
		check(is_zero_approx(float(st.draw.get_curve_blend())), "--belt-curve-speed=old: the C++ draw told (blend %.2f)" % float(st.draw.get_curve_blend()))
	LaneInset.curve_speed = true
	print("belt_curve_speed_test: %d checks, %s" % [checks, "PASS" if fails == 0 else "%d FAIL" % fails])
	quit(1 if fails > 0 else 0)


## The C++ draw's, the C++ lattice's and the GDScript job's (inserter hands') points along the lane: the same.
func _parity(name: String, m: PackedInt32Array, arc: PackedFloat64Array) -> void:
	var st := BeltItems.State.new()
	st.curve_blend()
	var key := 777
	st.lanes[key] = m
	st.arcs[key] = arc
	st.draw.set_lane(key, m)
	var lat_ok := not (st.lattice is BeltLattice) and st.lattice.has_method("lane_point")
	if lat_ok:
		st.lattice.set_lane(key, m, arc)
	var job := BeltItems.Job.new()
	job.state = st
	var worst_d := 0.0
	var worst_l := 0.0
	var worst_j := 0.0
	for i in 107:
		var pos := float(m[1]) * i / 106.0
		var want := LaneInset.curve_xy(arc, pos / float(m[1])) / 256.0
		var d: Vector4 = st.draw.lane_point(key, pos)
		worst_d = maxf(worst_d, want.distance_to(Vector2(d.x, d.z)))
		var j := job._point(key, pos)
		worst_j = maxf(worst_j, Vector2(j.x, j.z).distance_to(Vector2(d.x, d.z)))
		if lat_ok:
			var l: Vector4 = st.lattice.lane_point(key, pos)
			worst_l = maxf(worst_l, want.distance_to(Vector2(l.x, l.z)))
	check(worst_d < 2e-5, "%s: C++ draw's points the GDScript profile's (%.7f tile off)" % [name, worst_d])
	check(worst_j < 2e-5, "%s: inserter hands' points (Job._point) the drawn item's (%.7f tile off)" % [name, worst_j])
	if lat_ok:
		check(worst_l < 2e-5, "%s: C++ lattice's points the same (%.7f tile off)" % [name, worst_l])
