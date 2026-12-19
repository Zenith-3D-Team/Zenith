extends SceneTree
## Q4, the shore's dark notches: the coast (terrain_common.gdshaderinc, TERRAIN_SHORE) cuts the ground, the wet
## shelf under it (kind 1) and the shelf over the water beside it (kind 2) by a signed distance across the
## land/water edge, each tile from its own 8-neighbour mask. The shelf over the water used smooth_distance of the
## water tile's land neighbours, which rounds corners its own way (below 0 in a water tile's corner between two
## land sides, while a land tile's rounded tip pulls back from the water): the two sides disagreed on the shared
## edges near tile corners, so wet shelf was drawn on its own there, a dark notch at every step of a diagonal shore
## (seen in a window on a real Factorio 2.1 map). The water side now carries the land tiles' own rounded distance
## over their edge (shore_water_distance), so the coast is one line across the tiles; `--shore-corners=old` = before.
##   godot --headless --audio-driver Dummy --path client -s res://tests/shore_corners_test.gd

var fails := 0

const NB: Array[Vector2i] = [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1),
	Vector2i(1, 1), Vector2i(-1, 1), Vector2i(1, -1), Vector2i(-1, -1)]


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


# GDScript copies of the shader's functions (terrain_common.gdshaderinc), mask bits E W S N SE SW NE NW.
static func smin(a: float, b: float, k: float) -> float:
	var h := clampf(0.5 + 0.5 * (b - a) / k, 0.0, 1.0)
	return lerpf(b, a, h) - k * h * (1.0 - h)


static func smooth_distance(mask: int, f: Vector2) -> float:
	var d := 9.0
	var k := 0.45
	if (mask & 1) != 0: d = smin(d, 1.0 - f.x, k)
	if (mask & 2) != 0: d = smin(d, f.x, k)
	if (mask & 4) != 0: d = smin(d, 1.0 - f.y, k)
	if (mask & 8) != 0: d = smin(d, f.y, k)
	if (mask & 16) != 0 and (mask & 5) == 0: d = smin(d, (Vector2.ONE - f).length(), k)
	if (mask & 32) != 0 and (mask & 6) == 0: d = smin(d, Vector2(f.x, 1.0 - f.y).length(), k)
	if (mask & 64) != 0 and (mask & 9) == 0: d = smin(d, Vector2(1.0 - f.x, f.y).length(), k)
	if (mask & 128) != 0 and (mask & 10) == 0: d = smin(d, f.length(), k)
	return d


static func shore_land_distance(g: Vector2, n: bool, s: bool, w: bool, e: bool) -> float:
	var d := 9.0
	var k := 0.45
	if e: d = smin(d, 1.0 - g.x, k)
	if w: d = smin(d, g.x, k)
	if s: d = smin(d, 1.0 - g.y, k)
	if n: d = smin(d, g.y, k)
	return d


static func shore_water_distance(land: int, f: Vector2) -> float:
	var le := (land & 1) != 0
	var lw := (land & 2) != 0
	var ls := (land & 4) != 0
	var ln := (land & 8) != 0
	var lse := (land & 16) != 0
	var lsw := (land & 32) != 0
	var lne := (land & 64) != 0
	var lnw := (land & 128) != 0
	var t := 9.0
	if ls: t = minf(t, -shore_land_distance(f - Vector2(0, 1), true, false, not lsw, not lse))
	if ln: t = minf(t, -shore_land_distance(f - Vector2(0, -1), false, true, not lnw, not lne))
	if le: t = minf(t, -shore_land_distance(f - Vector2(1, 0), not lne, not lse, true, false))
	if lw: t = minf(t, -shore_land_distance(f - Vector2(-1, 0), not lnw, not lsw, false, true))
	if lse and not le and not ls: t = minf(t, -shore_land_distance(f - Vector2(1, 1), not le, false, not ls, false))
	if lsw and not lw and not ls: t = minf(t, -shore_land_distance(f - Vector2(-1, 1), not lw, false, false, not ls))
	if lne and not le and not ln: t = minf(t, -shore_land_distance(f - Vector2(1, -1), false, not le, not ln, false))
	if lnw and not lw and not ln: t = minf(t, -shore_land_distance(f - Vector2(-1, -1), false, not lw, false, not ln))
	return t


# The map: true = water. Outside it: land.
var grid: Array = []
var size := 10


func water_at(c: Vector2i) -> bool:
	if c.x < 0 or c.y < 0 or c.x >= size or c.y >= size:
		return false
	return bool(grid[c.y * size + c.x])


func mask_of(c: Vector2i, want_water: bool) -> int:
	var m := 0
	for i in 8:
		if water_at(c + NB[i]) == want_water:
			m |= 1 << i
	return m


## The signed coast distance at world point `p` as tile `c` draws it (negative on the land side), or NAN where
## the tile draws no shore there (land with no water beside it, water with no land beside it).
func t_of(c: Vector2i, p: Vector2, old: bool) -> float:
	var f := p - Vector2(c)
	if water_at(c):
		var land := mask_of(c, false)
		if land == 0:
			return NAN
		return smooth_distance(land, f) if old else shore_water_distance(land, f)
	var wet := mask_of(c, true)
	if wet == 0:
		return NAN
	return -smooth_distance(wet, f)


## The largest disagreement between two tiles on their shared edges, over the coast's range (|t| < 0.7).
func worst_gap(old: bool) -> float:
	var worst := 0.0
	for y in range(-1, size + 1):
		for x in range(-1, size + 1):
			var a := Vector2i(x, y)
			for side in [Vector2i(1, 0), Vector2i(0, 1)]:
				var b: Vector2i = a + side
				if not (water_at(a) or water_at(b)):
					continue
				for i in 21:
					var s := float(i) / 20.0
					var p := Vector2(b) + (Vector2(0.0, s) if side.x == 1 else Vector2(s, 0.0))
					var ta := t_of(a, p, old)
					var tb := t_of(b, p, old)
					if is_nan(ta) or is_nan(tb) or minf(absf(ta), absf(tb)) > 0.7:
						continue
					worst = maxf(worst, absf(ta - tb))
	return worst


func _init() -> void:
	# A diagonal shore (the steps that showed the notches), then random lakes.
	grid.resize(size * size)
	for y in size:
		for x in size:
			grid[y * size + x] = x > y
	var diag_new := worst_gap(false)
	var diag_old := worst_gap(true)
	check(diag_old > 0.05, "a diagonal shore: the old water-side distance disagrees with the land's (%.3f)" % diag_old)
	check(diag_new < 0.01, "a diagonal shore: one coast across the tiles (%.4f)" % diag_new)
	var rng := RandomNumberGenerator.new()
	rng.seed = 4242
	var worst_new := 0.0
	var worst_old := 0.0
	for round_i in 40:
		for i in size * size:
			grid[i] = rng.randf() < 0.45
		worst_new = maxf(worst_new, worst_gap(false))
		worst_old = maxf(worst_old, worst_gap(true))
	check(worst_old > 0.05, "random shores: the old rule disagrees on some edge (%.3f)" % worst_old)
	check(worst_new < 0.01, "random shores: water and land tiles agree on every shared edge (%.4f)" % worst_new)

	# The shader uses it for the shelf over the water (kind 2), the old cut behind --shore-corners=old.
	var ter := FileAccess.get_file_as_string("res://shaders/terrain_common.gdshaderinc").replace("\r", "")
	check(ter.contains("uniform bool shore_corners_old = false;"), "terrain_common: shore_corners_old uniform")
	check(ter.contains("float d = kind == 2 && !shore_corners_old ? shore_water_distance(smask, f) : smooth_distance(smask, f);"),
		"terrain_common: the shelf over the water by shore_water_distance unless shore_corners_old")
	check(ter.contains("float shore_water_distance(int land, vec2 f) {"), "terrain_common: shore_water_distance")
	var main := FileAccess.get_file_as_string("res://scripts/main.gd").replace("\r", "")
	check(main.contains("if Switches.value(\"--shore-corners\") == \"old\":\n\t\tVisuals.set_terrain_param(&\"shore_corners_old\", true)"),
		"main.gd: --shore-corners=old sets shore_corners_old")
	var sw := FileAccess.get_file_as_string("res://scripts/switches.gd")
	check(sw.contains("\"--shore-corners\": true,"), "switches.gd: --shore-corners registered")
	print("shore_corners_test: %s (diagonal %.4f vs old %.3f, random %.4f vs old %.3f)" % [
		"PASS" if fails == 0 else "FAILS %d" % fails, diag_new, diag_old, worst_new, worst_old])
	quit(1 if fails else 0)
