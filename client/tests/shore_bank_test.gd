extends SceneTree
## Q4 regression test: continuous shore bank geometry, 1-tile peninsulas/bridges,
## shared-edge continuity, and Terrain Elevation ground_lift masking on vkind 0 & 1.
##   godot --headless --audio-driver Dummy --path client -s res://tests/shore_bank_test.gd

const NativeLibrary := preload("res://scripts/native_library.gd")
const TerrainMesher := preload("res://scripts/world/terrain_mesher.gd")
const TerrainTextures := preload("res://scripts/world/terrain_textures.gd")

const SIZE := 32
const NB: Array[Vector2i] = [
	Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1),
	Vector2i(1, 1), Vector2i(-1, 1), Vector2i(1, -1), Vector2i(-1, -1),
]

var fails := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


# --- Exact GDScript twins of noise.gdshaderinc + terrain_common.gdshaderinc ---

static func _fractf(x: float) -> float:
	return x - floorf(x)


static func _fract2(v: Vector2) -> Vector2:
	return Vector2(v.x - floorf(v.x), v.y - floorf(v.y))


static func _fract3(v: Vector3) -> Vector3:
	return Vector3(v.x - floorf(v.x), v.y - floorf(v.y), v.z - floorf(v.z))


static func _hash12(p: Vector2) -> float:
	var pm := Vector2(fposmod(p.x, 4096.0), fposmod(p.y, 4096.0))
	var p3 := _fract3(Vector3(pm.x, pm.y, pm.x) * 0.1031)
	var d := p3.dot(Vector3(p3.y, p3.z, p3.x) + Vector3(33.33, 33.33, 33.33))
	p3 += Vector3(d, d, d)
	return _fractf((p3.x + p3.y) * p3.z)


static func _vnoise(x: Vector2) -> float:
	var i := Vector2(floorf(x.x), floorf(x.y))
	var f := Vector2(x.x - i.x, x.y - i.y)
	var u := Vector2(f.x * f.x * (3.0 - 2.0 * f.x), f.y * f.y * (3.0 - 2.0 * f.y))
	var a := _hash12(i)
	var b := _hash12(i + Vector2(1.0, 0.0))
	var c := _hash12(i + Vector2(0.0, 1.0))
	var d := _hash12(i + Vector2(1.0, 1.0))
	var k1 := b - a
	var k2 := c - a
	var k4 := a - b - c + d
	return a + k1 * u.x + k2 * u.y + k4 * u.x * u.y


static func _fbm3(p_in: Vector2) -> float:
	var p := p_in
	var v := 0.5 * _vnoise(p)
	p = Vector2(0.8 * p.x - 0.6 * p.y, 0.6 * p.x + 0.8 * p.y) * 2.03
	v += 0.3 * _vnoise(p)
	p = Vector2(0.8 * p.x - 0.6 * p.y, 0.6 * p.x + 0.8 * p.y) * 2.01
	v += 0.2 * _vnoise(p)
	return v


static func _coast(w: Vector2, coast_wander := 0.55) -> float:
	return coast_wander * (2.0 * _fbm3(w * 0.45 + Vector2(11.3, 11.3)) - 1.0) + 0.1 * (_vnoise(w * 3.1 + Vector2(2.9, 2.9)) - 0.5)


static func _smin(a: float, b: float, k: float) -> float:
	var h := clampf(0.5 + 0.5 * (b - a) / k, 0.0, 1.0)
	return lerpf(b, a, h) - k * h * (1.0 - h)


static func _smooth_distance(mask: int, f: Vector2) -> float:
	var d := 9.0
	var k := 0.45
	if (mask & 1) != 0: d = _smin(d, 1.0 - f.x, k)
	if (mask & 2) != 0: d = _smin(d, f.x, k)
	if (mask & 4) != 0: d = _smin(d, 1.0 - f.y, k)
	if (mask & 8) != 0: d = _smin(d, f.y, k)
	if (mask & 16) != 0 and (mask & 5) == 0: d = _smin(d, (Vector2.ONE - f).length(), k)
	if (mask & 32) != 0 and (mask & 6) == 0: d = _smin(d, Vector2(f.x, 1.0 - f.y).length(), k)
	if (mask & 64) != 0 and (mask & 9) == 0: d = _smin(d, Vector2(1.0 - f.x, f.y).length(), k)
	if (mask & 128) != 0 and (mask & 10) == 0: d = _smin(d, f.length(), k)
	return d


static func _smin_bank(a: float, b: float, k: float) -> float:
	var ke := k * clampf((0.98 - maxf(a, b)) / 0.2, 0.0, 1.0)
	if ke <= 0.0001:
		return minf(a, b)
	return _smin(a, b, ke)


static func _smooth_distance_bank(mask: int, f: Vector2) -> float:
	var d := 9.0
	var k := 0.45
	if (mask & 1) != 0: d = _smin_bank(d, 1.0 - f.x, k)
	if (mask & 2) != 0: d = _smin_bank(d, f.x, k)
	if (mask & 4) != 0: d = _smin_bank(d, 1.0 - f.y, k)
	if (mask & 8) != 0: d = _smin_bank(d, f.y, k)
	if (mask & 16) != 0 and (mask & 5) == 0: d = _smin_bank(d, (Vector2.ONE - f).length(), k)
	if (mask & 32) != 0 and (mask & 6) == 0: d = _smin_bank(d, Vector2(f.x, 1.0 - f.y).length(), k)
	if (mask & 64) != 0 and (mask & 9) == 0: d = _smin_bank(d, Vector2(1.0 - f.x, f.y).length(), k)
	if (mask & 128) != 0 and (mask & 10) == 0: d = _smin_bank(d, f.length(), k)
	return d


static func _smoothstep(edge0: float, edge1: float, x: float) -> float:
	var t := clampf((x - edge0) / (edge1 - edge0), 0.0, 1.0)
	return t * t * (3.0 - 2.0 * t)


## Evaluates vertex shader output Y for a vertex in terrain_common.gdshaderinc.
static func _vertex_y(v: Vector3, tile_origin: Vector2, wet_mask: int, vkind: int, te_h: float, old_mode: bool) -> float:
	if not old_mode and vkind == 2:
		return v.y
	if not old_mode and wet_mask != 0 and (vkind == 0 or vkind == 1):
		var f_v := Vector2(clampf(v.x - tile_origin.x, 0.0, 1.0), clampf(v.z - tile_origin.y, 0.0, 1.0))
		var c_v := _coast(Vector2(v.x, v.z))
		var t_v := -_smooth_distance_bank(wet_mask, f_v)
		var bank_margin := 0.255 + 0.145 * clampf(-c_v / 0.15, 0.0, 1.0)
		var bank_end := maxf(minf(c_v, 0.0) - bank_margin, -0.94)
		var bank_start := maxf(bank_end - 0.125, -0.99)
		var bank_s := _smoothstep(bank_start, bank_end, t_v)
		var y_shore := lerpf(0.0, -0.19, bank_s)
		var base_y := (y_shore - 0.002 * (1.0 - _smoothstep(-0.01, 0.0, t_v))) if vkind == 1 else y_shore
		var lift_w := 1.0 - bank_s
		return lerpf(base_y, base_y + te_h, lift_w)
	return v.y + te_h


static func _make_tile_gfx(tname: String, layer: int, prio: int, spills: bool, is_water: bool) -> TerrainTextures.TileGfx:
	var g := TerrainTextures.TileGfx.new()
	g.name = tname
	g.name_hash = tname.hash()
	g.layer = layer
	g.priority = prio
	g.spills = spills
	g.water = is_water
	g.surface = TerrainTextures.NATURAL_CODE
	return g


## Pre-indexes triangles by tile_origin + kind so sampling takes < 1s.
func _index_tris(surf: TerrainMesher.TerrainSurface) -> Dictionary:
	var out: Dictionary = {}
	for ti in range(0, surf.indices.size(), 3):
		var ia: int = surf.indices[ti]
		var orig: Vector2 = surf.origins[ia]
		var kind: int = int(roundf(surf.custom1[ia * 4 + 1]))
		var key := Vector3i(int(roundf(orig.x)), int(roundf(orig.y)), kind)
		if not out.has(key):
			out[key] = []
		(out[key] as Array).append(ti)
	return out


## Evaluates triangulated height of a specific surface kind (0 or 1) at world XZ inside a tile.
func _sample_mesh_y(surf: TerrainMesher.TerrainSurface, tri_idx: Dictionary, tile_x: int, tile_z: int, target_kind: int, p: Vector2, te_fn: Callable, old_mode: bool) -> float:
	var orig := Vector2(float(tile_x), float(tile_z))
	var key := Vector3i(tile_x, tile_z, target_kind)
	var list: Array = tri_idx.get(key, [])
	for ti_v: Variant in list:
		var ti: int = int(ti_v)
		var ia: int = surf.indices[ti]
		var ib: int = surf.indices[ti + 1]
		var ic: int = surf.indices[ti + 2]
		var va := surf.verts[ia]
		var vb := surf.verts[ib]
		var vc := surf.verts[ic]
		var pa := Vector2(va.x, va.z)
		var pb := Vector2(vb.x, vb.z)
		var pc := Vector2(vc.x, vc.z)
		var denom := (pb.y - pc.y) * (pa.x - pc.x) + (pc.x - pb.x) * (pa.y - pc.y)
		if absf(denom) < 1e-8:
			continue
		var w1 := ((pb.y - pc.y) * (p.x - pc.x) + (pc.x - pb.x) * (p.y - pc.y)) / denom
		var w2 := ((pc.y - pa.y) * (p.x - pc.x) + (pa.x - pc.x) * (p.y - pc.y)) / denom
		var w3 := 1.0 - w1 - w2
		if w1 >= -1e-4 and w2 >= -1e-4 and w3 >= -1e-4:
			var wet_mask := int(roundf(surf.custom1[ia * 4]))
			var ya := _vertex_y(va, orig, wet_mask, target_kind, float(te_fn.call(pa)), old_mode)
			var yb := _vertex_y(vb, orig, wet_mask, target_kind, float(te_fn.call(pb)), old_mode)
			var yc := _vertex_y(vc, orig, wet_mask, target_kind, float(te_fn.call(pc)), old_mode)
			return w1 * ya + w2 * yb + w3 * yc
	return NAN


func _build_chunk(ids: PackedInt32Array, old_mode: bool) -> TerrainMesher:
	var was_old := TerrainMesher.shore_bank_old
	var was_split := TerrainMesher.shore_split
	TerrainMesher.shore_bank_old = old_mode
	TerrainMesher.shore_split = true
	var job := TerrainMesher.new()
	job.tile_ids = ids
	for _i in 9:
		job.around.append(ids)
	job.colors = PackedColorArray([Color.DARK_GREEN, Color.DARK_BLUE])
	job.kind_of = PackedByteArray([0, 1])
	job.gfx_of = [_make_tile_gfx("grass", 0, 5, true, false), _make_tile_gfx("water", 1, 0, false, true)]
	job.textured = true
	job.run()
	TerrainMesher.shore_bank_old = was_old
	TerrainMesher.shore_split = was_split
	return job


func _test_south_shore_and_bays() -> void:
	# Rows 0..15 land (0), rows 16..31 water (1) -> south-facing shore along row 15.
	var ids := PackedInt32Array()
	ids.resize(SIZE * SIZE)
	for y in SIZE:
		for x in SIZE:
			ids[y * SIZE + x] = 1 if y >= 16 else 0
	var job := _build_chunk(ids, false)
	var old_job := _build_chunk(ids, true)
	var shore_idx := _index_tris(job.shore)
	var old_idx := _index_tris(old_job.shore)
	var flat_te := func(_p: Vector2) -> float: return 0.0

	var max_top_shelf_gap := 0.0
	var max_water_rim_gap := 0.0
	var max_inland_err := 0.0
	var max_south_edge_err := 0.0
	var old_gap := 0.0
	var saw_pos_c := false
	var saw_neg_c := false

	for tx in range(1, 31):
		var mask := 4  # S water
		for si in 17:
			var fx := 0.05 + 0.9 * (float(si) / 16.0)
			for sj in 39:
				var fy := 0.02 + 0.96 * (float(sj) / 38.0)
				var p := Vector2(float(tx) + fx, 15.0 + fy)
				var c := _coast(p)
				if c > 0.15:
					saw_pos_c = true
				if c < -0.25:
					saw_neg_c = true
				var t := -_smooth_distance(mask, Vector2(fx, fy))
				var top_c := minf(c - 0.14, -0.02)
				var y0 := _sample_mesh_y(job.shore, shore_idx, tx, 15, 0, p, flat_te, false)
				var y1 := _sample_mesh_y(job.shore, shore_idx, tx, 15, 1, p, flat_te, false)
				if is_nan(y0) or is_nan(y1):
					check(false, "missing triangle at %s" % p)
					return
				# Anywhere top land is drawn (especially near the cut top_c), shelf underneath matches within 0.0021.
				if t <= top_c:
					max_top_shelf_gap = maxf(max_top_shelf_gap, absf(y0 - y1))
				# Near the water cut (t in [c - 0.02, c]) when c < 0, shelf is already down at SHELF_Y (-0.19).
				if c < 0.0 and t >= c - 0.02 and t <= c:
					max_water_rim_gap = maxf(max_water_rim_gap, absf(y1 - TerrainMesher.SHELF_Y))
					var y1_old := _sample_mesh_y(old_job.shore, old_idx, tx, 15, 1, p, flat_te, true)
					var y0_old := _sample_mesh_y(old_job.shore, old_idx, tx, 15, 0, p, flat_te, true)
					old_gap = maxf(old_gap, absf(y0_old - y1_old))
			# Exact edges: north (inland) must be 0.0, south (water) must be SHELF_Y (-0.19).
			var p_n := Vector2(float(tx) + fx, 15.0)
			var p_s := Vector2(float(tx) + fx, 16.0)
			max_inland_err = maxf(max_inland_err, absf(_sample_mesh_y(job.shore, shore_idx, tx, 15, 0, p_n, flat_te, false)))
			max_south_edge_err = maxf(max_south_edge_err, absf(_sample_mesh_y(job.shore, shore_idx, tx, 15, 1, p_s, flat_te, false) - TerrainMesher.SHELF_Y))
			max_south_edge_err = maxf(max_south_edge_err, absf(_sample_mesh_y(job.shore, shore_idx, tx, 15, 0, p_s, flat_te, false) - TerrainMesher.SHELF_Y))

	check(saw_pos_c and saw_neg_c, "south shore test sampled both positive-c (%.1f) and negative-c bays" % 1.0)
	check(old_gap > 0.18, "old shore-bank had ~0.19 gap between top land and shelf (%.3f)" % old_gap)
	check(max_top_shelf_gap <= 0.0025, "south shore top-to-shelf gap eliminated (max %.5f)" % max_top_shelf_gap)
	check(max_water_rim_gap <= 0.0025, "south shore negative-c bay rim meets SHELF_Y (max diff %.5f)" % max_water_rim_gap)
	check(max_inland_err < 1e-5, "north inland edge stays flush at y=0 (max %.6f)" % max_inland_err)
	check(max_south_edge_err < 1e-5, "south water edge meets SHELF_Y=-0.19 (max %.6f)" % max_south_edge_err)


func _test_peninsula_bridge_and_island() -> void:
	# Water everywhere except:
	# - 1-tile E-W bridge at y=10, x=6..14 (all 4 corners wet on x=7..13, mask = 12 = N|S)
	# - 1-tile peninsula tip at (15, 10) (mask = 13 = E|S|N)
	# - 1-tile island at (22, 22) (mask = 15 = E|W|S|N)
	var ids := PackedInt32Array()
	ids.resize(SIZE * SIZE)
	ids.fill(1)
	for bx in range(6, 16):
		ids[10 * SIZE + bx] = 0
	ids[22 * SIZE + 22] = 0
	var job := _build_chunk(ids, false)
	var shore_idx := _index_tris(job.shore)
	var flat_te := func(_p: Vector2) -> float: return 0.0

	var max_gap := 0.0
	var max_edge_err := 0.0
	var spine_dry_ok := false
	for tx: int in [8, 10, 12, 15, 22]:
		var tz: int = 22 if tx == 22 else 10
		var mask: int = 15 if tx == 22 else (13 if tx == 15 else 12)
		for si in 9:
			var fx := float(si) / 8.0
			for sj in 9:
				var fy := float(sj) / 8.0
				var p := Vector2(float(tx) + fx, float(tz) + fy)
				var y0 := _sample_mesh_y(job.shore, shore_idx, tx, tz, 0, p, flat_te, false)
				var y1 := _sample_mesh_y(job.shore, shore_idx, tx, tz, 1, p, flat_te, false)
				max_gap = maxf(max_gap, absf(y0 - y1))
				if fy == 0.0 or fy == 1.0 or (mask == 15 and (fx == 0.0 or fx == 1.0)) or (mask == 13 and fx == 1.0):
					max_edge_err = maxf(max_edge_err, absf(y1 - TerrainMesher.SHELF_Y))
					max_edge_err = maxf(max_edge_err, absf(y0 - TerrainMesher.SHELF_Y))
				if mask == 12 and is_equal_approx(fy, 0.5) and _coast(p) >= 0.0:
					spine_dry_ok = spine_dry_ok or y0 > -0.02
	check(spine_dry_ok, "1-tile bridge center spine stays near ground level y=0 (not sunk to -0.19)")
	check(max_gap <= 0.0025, "all-4-corners-wet peninsula/bridge/island keeps zero top-to-shelf gap (max %.5f)" % max_gap)
	check(max_edge_err < 1e-5, "all-4-corners-wet water edges stay locked at SHELF_Y=-0.19 (max %.6f)" % max_edge_err)


func _test_shared_edge_continuity() -> void:
	# Random 12x12 lake grid inside chunk: verify every shared edge between adjacent land tiles
	# (including wet==0 <-> wet!=0 and mixed wet masks) has identical vertex heights.
	var ids := PackedInt32Array()
	ids.resize(SIZE * SIZE)
	ids.fill(0)
	var rng := RandomNumberGenerator.new()
	rng.seed = 9001
	for y in range(8, 22):
		for x in range(8, 22):
			if rng.randf() < 0.42:
				ids[y * SIZE + x] = 1
	var job := _build_chunk(ids, false)
	var shore_idx := _index_tris(job.shore)
	var land_idx := _index_tris(job.land)
	var te_slope := func(p: Vector2) -> float: return 0.4 + 0.12 * (p.x - 10.0) + 0.08 * (p.y - 10.0)

	var max_seam_diff := 0.0
	for y in range(7, 23):
		for x in range(7, 23):
			if ids[y * SIZE + x] != 0:
				continue
			for step: Vector2i in [Vector2i(1, 0), Vector2i(0, 1)]:
				var nx: int = x + step.x
				var ny: int = y + step.y
				if ids[ny * SIZE + nx] != 0:
					continue
				for k in 9:
					var s := float(k) / 8.0
					var p := Vector2(float(nx), float(ny)) + (Vector2(0.0, s) if step.x == 1 else Vector2(s, 0.0))
					var ya := _sample_mesh_y(job.shore, shore_idx, x, y, 0, p, te_slope, false)
					if is_nan(ya):
						ya = _sample_mesh_y(job.land, land_idx, x, y, 0, p, te_slope, false)
					var yb := _sample_mesh_y(job.shore, shore_idx, nx, ny, 0, p, te_slope, false)
					if is_nan(yb):
						yb = _sample_mesh_y(job.land, land_idx, nx, ny, 0, p, te_slope, false)
					if not is_nan(ya) and not is_nan(yb):
						max_seam_diff = maxf(max_seam_diff, absf(ya - yb))
	check(max_seam_diff < 1e-4, "shared edges between all land/shore tile combinations match seamlessly (max %.6f)" % max_seam_diff)


func _test_te_ground_lift_masking() -> void:
	# High TE pad (+2.5 tiles) right over a south-facing shore and a 1-tile peninsula.
	var ids := PackedInt32Array()
	ids.resize(SIZE * SIZE)
	for y in SIZE:
		for x in SIZE:
			ids[y * SIZE + x] = 1 if y >= 16 else 0
	var job := _build_chunk(ids, false)
	var old_job := _build_chunk(ids, true)
	var shore_idx := _index_tris(job.shore)
	var old_idx := _index_tris(old_job.shore)
	var te_pad := func(_p: Vector2) -> float: return 2.5

	var max_inland_lift_err := 0.0
	var max_water_edge_lift_err := 0.0
	var max_te_top_shelf_gap := 0.0
	var old_te_tear := 0.0

	for tx in range(2, 30):
		var pn := Vector2(float(tx) + 0.5, 15.0)
		var ps := Vector2(float(tx) + 0.5, 16.0)
		var y0_n := _sample_mesh_y(job.shore, shore_idx, tx, 15, 0, pn, te_pad, false)
		var y0_s := _sample_mesh_y(job.shore, shore_idx, tx, 15, 0, ps, te_pad, false)
		var y1_s := _sample_mesh_y(job.shore, shore_idx, tx, 15, 1, ps, te_pad, false)
		max_inland_lift_err = maxf(max_inland_lift_err, absf(y0_n - 2.5))
		max_water_edge_lift_err = maxf(max_water_edge_lift_err, absf(y0_s - TerrainMesher.SHELF_Y))
		max_water_edge_lift_err = maxf(max_water_edge_lift_err, absf(y1_s - TerrainMesher.SHELF_Y))
		for sj in 9:
			var p := Vector2(float(tx) + 0.5, 15.0 + float(sj) / 8.0)
			var yt := _sample_mesh_y(job.shore, shore_idx, tx, 15, 0, p, te_pad, false)
			var ys := _sample_mesh_y(job.shore, shore_idx, tx, 15, 1, p, te_pad, false)
			max_te_top_shelf_gap = maxf(max_te_top_shelf_gap, absf(yt - ys))
		var old_y0_s := _sample_mesh_y(old_job.shore, old_idx, tx, 15, 0, ps, te_pad, true)
		var old_y1_s := _sample_mesh_y(old_job.shore, old_idx, tx, 15, 1, ps, te_pad, true)
		old_te_tear = maxf(old_te_tear, absf(old_y0_s - TerrainMesher.SHELF_Y))
		old_te_tear = maxf(old_te_tear, absf(old_y1_s - TerrainMesher.SHELF_Y))

	check(old_te_tear > 2.4, "old unmasked ground_lift lifted shore land +2.5 tiles off SHELF_OVER_WATER (%.2f)" % old_te_tear)
	check(max_inland_lift_err < 1e-5, "TE ground_lift preserves full +2.5 pad height on inland shore edge (err %.6f)" % max_inland_lift_err)
	check(max_water_edge_lift_err < 1e-5, "TE ground_lift masked to 0 at water edge for both vkind 0 & 1 (err %.6f)" % max_water_edge_lift_err)
	check(max_te_top_shelf_gap <= 0.0025, "TE-lifted shore land and shelf stay welded together (max gap %.5f)" % max_te_top_shelf_gap)


func _test_shader_and_switches_wiring() -> void:
	var ter := (FileAccess.get_file_as_string("res://shaders/terrain_common.gdshaderinc")
		+ FileAccess.get_file_as_string("res://shaders/shore_bank.gdshaderinc")).replace("\r", "")
	check(ter.contains("uniform bool shore_bank_old = false;"), "terrain_common: shore_bank_old uniform present")
	check(ter.contains("float smooth_distance_bank(int mask, vec2 f)"), "terrain_common: smooth_distance_bank defined")
	check(ter.contains("else if (!shore_bank_old && wet_mask != 0 && (vkind == 0 || vkind == 1))"),
		"terrain_common: vertex() applies continuous shore bank + masked ground_lift to both vkind 0 and 1")
	check(ter.contains("if (!shore_bank_old && kind == 1)"), "terrain_common: fragment() clips hidden inland kind 1 overlap")
	check((load("res://shaders/terrain.gdshader") as Shader) is Shader, "terrain.gdshader loads as Shader")
	check((load("res://shaders/terrain_shore.gdshader") as Shader) is Shader, "terrain_shore.gdshader loads as Shader")
	var sw := FileAccess.get_file_as_string("res://scripts/switches.gd")
	var main := FileAccess.get_file_as_string("res://scripts/main.gd").replace("\r", "")
	check(sw.contains("\"--shore-bank\": true,"), "switches.gd registers --shore-bank")
	check(main.contains("if Switches.value(\"--shore-bank\") == \"old\":\n\t\tVisuals.set_terrain_param(&\"shore_bank_old\", true)"),
		"main.gd wires --shore-bank=old to shore_bank_old")


func _initialize() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_exists(&"TerrainMesherNative"):
		print("FAIL: TerrainMesherNative not loaded")
		quit(1)
		return
	TerrainMesher.shore_fill = false  # --shore-line=old: the coast in the land tiles (shore_line_test.gd has the new one)
	_test_south_shore_and_bays()
	_test_peninsula_bridge_and_island()
	_test_shared_edge_continuity()
	_test_te_ground_lift_masking()
	_test_shader_and_switches_wiring()
	print("SHORE BANK FAILS: %d" % fails)
	quit(1 if fails > 0 else 0)
