extends SceneTree
## The raised border stones along paving's edges (Visuals.set_paving_borders; paving_border_native.cpp): where they
## stand, what they leave alone, and that chunks agree on them.
##   godot --headless --audio-driver Dummy --path client --log-file <abs>/godot.log -s res://tests/paving_borders_test.gd

const NativeLibrary := preload("res://scripts/native_library.gd")
const TerrainMesher := preload("res://scripts/world/terrain_mesher.gd")
const TerrainTextures := preload("res://scripts/world/terrain_textures.gd")
const Shore := preload("res://tests/shore_bank_test.gd")  # (its copies of the shaders' coast and bank)
const Visuals := preload("res://scripts/world/visuals.gd")

const SIZE := 32
const NAMES: Array[String] = ["grass-1", "stone-path", "concrete", "refined-concrete", "water",
	"refined-hazard-concrete-left", "hazard-concrete-right", "frozen-refined-concrete", "red-refined-concrete",
	"frozen-hazard-concrete-left", "landfill"]
const RANKS: Array[int] = [0, 2, 3, 4, 0, 4, 3, 4, 4, 3, 0]
const WATER_ID := 4
const DIRS: Array[Vector2i] = [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)]

var fails := 0
var _gfx: Array = []
var _colors := PackedColorArray()
var _kinds := PackedByteArray()
var _ranks := PackedByteArray()


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_exists(&"TerrainMesherNative"):
		print("FAIL: TerrainMesherNative not loaded")
		quit(1)
		return
	# --shore-line=old: the coast in the land tiles, where the stones have to follow the bank. shore_line_test.gd
	# has them by the shore in the water tiles, on whole, level ground.
	TerrainMesher.shore_fill = false
	for i in NAMES.size():
		var g := TerrainTextures.TileGfx.new()
		g.name = NAMES[i]
		g.name_hash = NAMES[i].hash()
		g.layer = i
		g.priority = i
		g.spills = NAMES[i] in ["grass-1", "landfill"]
		g.water = i == WATER_ID
		g.surface = 95.05 if RANKS[i] == 0 else 90.0 + RANKS[i] - 1.0
		g.sizes = [[1, 1.0, PackedFloat32Array([1.0, 2.0, 3.0, 4.0]), 4]]
		_gfx.append(g)
		_colors.append(Color(0.1 * i, 0.5, 0.3))
		_kinds.append(1 if i == WATER_ID else 0)
	if ClassDB.class_has_method(&"TerrainMesherNative", &"border_ranks"):
		_ranks = ClassDB.class_call_static(&"TerrainMesherNative", &"border_ranks", PackedStringArray(NAMES))
		_run()
	elif not "--off-hash" in OS.get_cmdline_user_args():
		check(false, "the library makes no borders")
	# The ground without borders, to hold against another build's.
	var hashes: Array = []
	for world: Callable in [_mixed, _scatter, _shore]:
		for c: Vector2i in [Vector2i(0, 0), Vector2i(-1, 0), Vector2i(3, -2)]:
			hashes.append(_ground_hash(_mesh(world, c, false)))
	print("off hash %d" % hashes.hash())
	print("PAVING BORDERS FAILS: %d" % fails)
	quit(1 if fails > 0 else 0)


func _run() -> void:
	check(Array(_ranks) == RANKS, "each tile's kind by its name: %s" % [_ranks])
	_test_places("mixed", _mixed, [Vector2i(0, 0), Vector2i(-1, 0), Vector2i(0, -1), Vector2i(-1, -1)])
	_test_places("scattered", _scatter, [Vector2i(0, 0), Vector2i(-3, 5)])
	_test_pairs()
	_test_seams()
	_test_short_ends()
	_test_shore()
	_test_bank()
	_test_leaves_alone()
	_test_far_away()
	_test_switch()
	_test_lamp_sides()
	_test_cost()
	_test_tint()


# --- worlds: a tile's id by its place ---------------------------------------------------------

## Everything over the chunk corner at 0, 0: L shapes, holes, hazard beside its base, single tiles.
func _mixed(x: int, z: int) -> int:
	if x >= -6 and x < 5 and z >= -5 and z < 7:
		if x >= -1 and x < 2 and z >= -1 and z < 1:
			return 0  # a hole over the corner of four chunks
		return 5 if z == 4 else 3
	if x >= -12 and x < 11 and z >= -11 and z < 12:
		return 6 if x == 8 else 2
	if x >= -20 and x < 20 and z >= -20 and z < 15:
		return 0 if x > 12 and z > 8 else 1
	return 3 if posmod(x, 9) == 0 and posmod(z, 7) == 0 else 0


func _scatter(x: int, z: int) -> int:
	return [0, 1, 2, 3, 3, 2, 1, 10][absi(hash(Vector2i(x >> 1, z >> 1))) % 8]


func _shore(x: int, z: int) -> int:
	if z >= 20:
		return WATER_ID
	return 0 if x < 6 or x >= 40 or z < 10 else (1 if x < 14 else (2 if x < 22 else 3))


## Strips of each kind down to straight shores on two sides, and rows that end at a corner of the water.
func _strips(x: int, z: int) -> int:
	if z >= 25 or z < -20 or (x >= 40 and z >= 12):
		return WATER_ID
	return [1, 1, 0, 2, 2, 0, 3, 3, 0, 1, 3, 2, 0][posmod(x, 13)] if posmod(z, 9) != 4 else 0


## A coloured floor beside a grey one, grass round both.
func _two_colours(x: int, z: int) -> int:
	return 0 if z < 8 or z >= 16 or x < 4 or x >= 28 else (8 if x < 14 else (0 if x < 18 else 3))


## A tile's part of a stone shorter than the joint's gap: nothing is laid back to front.
func _test_short_ends() -> void:
	var worst := 0.0
	var corners := 0
	for world: Callable in [_mixed, _scatter, _shore, _strips, _two_colours, _plain]:
		for cz in range(-1, 2):
			for cx in range(-2, 3):
				var job := _mesh(world, Vector2i(cx, cz), true)
				if job.borders.is_empty():
					continue
				for e: Vector2 in job.borders[Mesh.ARRAY_TEX_UV]:
					corners += 1
					worst = minf(worst, minf(e.x, e.y))
	check(corners > 0 and worst > -0.0005, "no stone runs backwards: %f of %d corners" % [worst, corners])


## The stones of a coloured floor carry its tint, the others white.
func _test_tint() -> void:
	(_gfx[8] as TerrainTextures.TileGfx).edge_tint = Color(1.0, 0.266, 0.241)
	_gfx = _gfx.duplicate()  # (another table, as in the world when a tile's pictures came: the packed one is kept by it)
	var job := _mesh(_two_colours, Vector2i.ZERO, true)
	var verts: PackedVector3Array = job.borders[Mesh.ARRAY_VERTEX]
	var colours: Variant = job.borders[Mesh.ARRAY_COLOR]
	check(colours is PackedColorArray and (colours as PackedColorArray).size() == verts.size(), "a colour to every corner of the stones")
	if colours is PackedColorArray and (colours as PackedColorArray).size() == verts.size():
		var red := 0
		var white := 0
		var wrong := 0
		for i in verts.size():
			var c := (colours as PackedColorArray)[i]
			if verts[i].x < 16.0 and c.is_equal_approx(Color(1.0, 0.266, 0.241)):
				red += 1
			elif verts[i].x > 16.0 and c.is_equal_approx(Color.WHITE):
				white += 1
			else:
				wrong += 1
		check(red > 0 and white > 0 and wrong == 0, "red stones round the red floor, plain round the grey: %d %d, wrong %d" % [red, white, wrong])
	(_gfx[8] as TerrainTextures.TileGfx).edge_tint = Color.WHITE


func _plain(_x: int, _z: int) -> int:
	return 3


# --- meshes -----------------------------------------------------------------------------------

func _tiles(world: Callable, coord: Vector2i) -> PackedInt32Array:
	var ids := PackedInt32Array()
	ids.resize(SIZE * SIZE)
	for z in SIZE:
		for x in SIZE:
			ids[z * SIZE + x] = world.call(coord.x * SIZE + x, coord.y * SIZE + z)
	return ids


func _mesh(world: Callable, coord: Vector2i, on: bool, coarse := false) -> TerrainMesher:
	var job := TerrainMesher.new()
	job.coord = coord
	job.tile_ids = _tiles(world, coord)
	var around: Array[PackedInt32Array] = []
	for dz in range(-1, 2):
		for dx in range(-1, 2):
			around.append(_tiles(world, coord + Vector2i(dx, dz)))
	job.around = around
	job.colors = _colors
	job.kind_of = _kinds
	job.gfx_of = _gfx
	job.textured = true
	job.coarse = coarse
	if on:
		job.border_ranks = _ranks
	job.run()
	return job


func _surface_parts(s: Object) -> Array:
	return [s.get("verts"), s.get("uvs"), s.get("colors"), s.get("custom0"), s.get("custom1"), s.get("indices")]


func _ground_hash(job: TerrainMesher) -> int:
	return [_surface_parts(job.land), _surface_parts(job.shore), _surface_parts(job.water), job.slots].hash()


func _verts(job: TerrainMesher) -> PackedVector3Array:
	return job.borders[Mesh.ARRAY_VERTEX] if not job.borders.is_empty() else PackedVector3Array()


func _rank(world: Callable, x: int, z: int) -> int:
	return RANKS[int(world.call(x, z))]


## Whether tile (x, z) has a border along `dir`: the ground there is of a lower kind, and no water.
func _bare(world: Callable, x: int, z: int, dir: Vector2i) -> bool:
	var own := _rank(world, x, z)
	return own > _rank(world, x + dir.x, z + dir.y) and int(world.call(x + dir.x, z + dir.y)) != WATER_ID


## The upward faces, by the chunk's tiles they are over: [a, b, c, ...] in the chunk's space.
func _tops(job: TerrainMesher) -> Dictionary:
	var out := {}
	if job.borders.is_empty():
		return out
	var v := _verts(job)
	var n: PackedVector3Array = job.borders[Mesh.ARRAY_NORMAL]
	var idx: PackedInt32Array = job.borders[Mesh.ARRAY_INDEX]
	for i in range(0, idx.size(), 3):
		if n[idx[i]].y < 0.8:
			continue
		var t: Array[Vector2] = []
		for k in 3:
			t.append(Vector2(v[idx[i + k]].x, v[idx[i + k]].z))
		var box := Rect2(t[0], Vector2.ZERO).expand(t[1]).expand(t[2])
		for z in range(floori(box.position.y), floori(box.end.y) + 1):
			for x in range(floori(box.position.x), floori(box.end.x) + 1):
				var key := Vector2i(x, z)
				if not out.has(key):
					out[key] = []
				(out[key] as Array).append(t)
	return out


func _hits(tops: Dictionary, at: Vector2) -> int:
	var n := 0
	for t: Array in tops.get(Vector2i(floori(at.x), floori(at.y)), []):
		if Geometry2D.point_is_inside_triangle(at, t[0], t[1], t[2]):
			n += 1
	return n


# --- tests ------------------------------------------------------------------------------------

## Stones along every edge to a lower kind and nowhere else, all of them inside the higher tile.
func _test_places(what: String, world: Callable, chunks: Array) -> void:
	for c: Vector2i in chunks:
		var job := _mesh(world, c, true)
		var base := c * SIZE
		var tops := _tops(job)
		var bad_covered := 0
		var bad_empty := 0
		var twice := 0
		var probes := 0
		for z in SIZE:
			for x in SIZE:
				var wx := base.x + x
				var wz := base.y + z
				for dir in DIRS:
					var along := Vector2(absi(dir.y), absi(dir.x))
					var got := 0
					for k in 9:
						var at := Vector2(x + 0.5, z + 0.5) + Vector2(dir) * 0.40 + along * (k - 4) * 0.1
						# (Near a corner another side's stones are met: only this edge's own middle counts there.)
						var hits := _hits(tops, at)
						got += 1 if hits > 0 else 0
						if _bare(world, wx, wz, dir):
							probes += 1
							twice += 1 if hits > 1 else 0
					if _bare(world, wx, wz, dir):
						bad_empty += 1 if got < 5 else 0  # (a narrow, crooked stone may miss a place)
					else:
						var mid := 0
						for k in 5:
							mid += _hits(tops, Vector2(x + 0.5, z + 0.5) + Vector2(dir) * 0.40 + along * (k - 2) * 0.1)
						bad_covered += 1 if mid > 0 else 0
		check(bad_empty == 0, "%s %s: %d edge(s) to a lower kind without stones" % [what, c, bad_empty])
		check(bad_covered == 0, "%s %s: stones along %d edge(s) that should have none" % [what, c, bad_covered])
		check(twice <= probes / 50, "%s %s: stones through each other at %d of %d places" % [what, c, twice, probes])
		var out_of := 0
		var high := 0.0
		for v in _verts(job):
			# (A hair inwards at the tiles' own lines.)
			var inside := false
			for e: Vector2 in [Vector2(-0.001, -0.001), Vector2(0.001, -0.001), Vector2(-0.001, 0.001), Vector2(0.001, 0.001)]:
				var x := base.x + floori(v.x + e.x)
				var z := base.y + floori(v.z + e.y)
				if _rank(world, x, z) >= 2 and _near_lower(world, x, z):
					inside = true
			out_of += 0 if inside else 1
			high = maxf(high, v.y)
		check(out_of == 0, "%s %s: %d corner(s) outside the higher tiles" % [what, c, out_of])
		check(high <= 1.301, "%s %s: no stone over 1.3 times the height (%.2f)" % [what, c, high])


func _near_lower(world: Callable, x: int, z: int) -> bool:
	for dz in range(-1, 2):
		for dx in range(-1, 2):
			if _rank(world, x + dx, z + dz) < _rank(world, x, z):
				return true
	return false


## Every two kinds beside each other: the border is the higher one's, in its own style; none between equals.
func _test_pairs() -> void:
	for a in RANKS.size():
		for b in RANKS.size():
			if a == WATER_ID or b == WATER_ID:
				continue
			var world := func(x: int, _z: int) -> int: return a if x < 10 else b
			var job := _mesh(world, Vector2i.ZERO, true)
			var kinds := {}
			if not job.borders.is_empty():
				var tags: PackedFloat32Array = job.borders[Mesh.ARRAY_CUSTOM0]
				for i in range(1, tags.size(), 4):
					kinds[int(tags[i]) & 7] = true
			var want := [] if RANKS[a] == RANKS[b] else [maxi(RANKS[a], RANKS[b])]
			check(kinds.keys() == want, "%s beside %s: borders of kind %s, not %s" % [NAMES[a], NAMES[b], kinds.keys(), want])


## A stone over the line between two chunks is cut there, the same from either side.
func _test_seams() -> void:
	for world: Callable in [_mixed, _scatter]:
		var cut := [{}, {}]
		for z in 4:
			for side in 2:
				for v in _verts(_mesh(world, Vector2i(side - 1, z - 2), true)):
					if is_equal_approx(v.x, SIZE if side == 0 else 0):
						cut[side][Vector3i(z, roundi(v.y * 1000.0), roundi(v.z * 1000.0))] = true
		check(cut[0].size() >= 8, "stones go on over the chunks' line (%d corners)" % cut[0].size())
		check(cut[0] == cut[1], "and meet there: %d and %d corners" % [cut[0].size(), cut[1].size()])
	var first := [_mesh(_mixed, Vector2i(0, 0), true).borders, _mesh(_mixed, Vector2i(-1, 0), true).borders]
	var second := [_mesh(_mixed, Vector2i(-1, 0), true).borders, _mesh(_mixed, Vector2i(0, 0), true).borders]
	check(first[0] == second[1] and first[1] == second[0], "the same stones whichever chunk is made first")


func _test_shore() -> void:
	var job := _mesh(_shore, Vector2i.ZERO, true)
	var tops := _tops(job)
	var on_water := 0
	var by_water := 0
	for v in _verts(job):
		on_water += 1 if v.z > 20.0 else 0
	for x in SIZE:
		for k in 9:
			# (0.3 off the line between two kinds of paving, whose own border runs down to the water.)
			if x not in [13, 14, 21, 22, 6]:
				by_water += _hits(tops, Vector2(x + 0.1 + k * 0.1, 19.9))
	check(on_water == 0 and by_water == 0, "no stones along the water (%d, %d)" % [on_water, by_water])
	check(_hits(tops, Vector2(14.1, 15.3)) + _hits(tops, Vector2(14.1, 15.5)) > 0, "but between two kinds beside it")


func _water_mask(world: Callable, x: int, z: int) -> int:
	var mask := 0
	for i in TerrainMesher.NEIGHBOURS.size():
		var d := TerrainMesher.NEIGHBOURS[i]
		mask |= (1 << i) if int(world.call(x + d.x, z + d.y)) == WATER_ID else 0
	return mask


var _heights := {}


## The ground's height as drawn at a place of tile (x, z): by the water the 4 x 4 grid's own triangles.
func _ground_at(mask: int, x: int, z: int, f: Vector2) -> float:
	if mask == 0:
		return 0.0
	var cell := (f * 4.0).floor().clamp(Vector2.ZERO, Vector2(3, 3))
	var g := f * 4.0 - cell
	var corners := [cell, cell + (Vector2(1, 0) if g.x >= g.y else Vector2(0, 1)), cell + Vector2.ONE]
	var h: Array[float] = []
	for c: Vector2 in corners:
		var key := Vector4i(x * 4 + int(c.x), z * 4 + int(c.y), mask, int(c.x) + int(c.y) * 8)
		if not _heights.has(key):
			_heights[key] = Shore._vertex_y(Vector3(x + c.x * 0.25, 0, z + c.y * 0.25), Vector2(x, z), mask, 0, 0.0, false)
		h.append(_heights[key])
	var a := maxf(g.x, g.y)
	var b := minf(g.x, g.y)
	return h[0] + (h[1] - h[0]) * a + (h[2] - h[1]) * b


## How the shader stands a whole stone on the bank: its own functions (between the "whole stones" marks in
## paving_border.gdshader), turned into GDScript, so that this test follows the shader and can't drift from it.
var _stones: Object
var _lifts := {}  # a whole stone -> how far it is lifted off its plane
var _rows: Array[Vector2] = []  # a kind's row: from the tile's edge, its width
var _joints := 0
var _worst_step := 0.0


func _shader_stones() -> Object:
	var code := FileAccess.get_file_as_string("res://shaders/paving_border.gdshader").replace("\r", "")
	var from := code.find("// whole stones {")
	var to := code.find("// } whole stones")
	if from < 0 or to < 0:
		return null
	for m in RegEx.create_from_string("vec4\\([0-9.]+, [0-9.]+, ([0-9.]+), ([0-9.]+)\\)").search_all(
			FileAccess.get_file_as_string("res://shaders/paving_border.gdshaderinc").get_slice("BORDER_STYLE[3] = ", 1).get_slice(";", 0)):
		_rows.append(Vector2(float(m.get_string(1)), float(m.get_string(2))))
	check(_rows.size() == 3, "the shader's three styles")
	var out := """extends RefCounted
const Shore := preload("res://tests/shore_bank_test.gd")
var hill := Callable()
func ground_h(w): return float(hill.call(w)) if hill.is_valid() else 0.0
func mix(a, b, k): return a + (b - a) * k
func fract(x): return x - floorf(x)
func step(edge, x): return 1.0 if x >= edge else 0.0
func dot(a, b): return a.dot(b)
func vec2(a, b): return Vector2(a, b)
func vec3(a, b, c): return Vector3(a, b, c)
func vec4(a, b, c, d): return Vector4(a, b, c, d)
func shore_bank(mask, w, f):
	var y := Shore._vertex_y(Vector3(w.x, 0, w.y), w - f, mask, 0, 0.0, false)
	return Vector3(y, Shore._vertex_y(Vector3(w.x, 0, w.y), w - f, mask, 0, 1.0, false) - y, 0)
"""
	var head := RegEx.create_from_string("^(float|vec2|vec3|vec4) (\\w+)\\((.*)\\) \\{$")
	var local := RegEx.create_from_string("^\t(float|vec2|vec3|vec4) (\\w+ = .*);")
	var types := RegEx.create_from_string("(int|float|vec2|vec3|vec4) (\\w+)")
	for line in code.substr(from, to - from).split("\n"):
		var m := head.search(line)
		if m != null:
			out += "func %s(%s):\n" % [m.get_string(2), types.sub(m.get_string(3), "$2", true)]
			continue
		m = local.search(line)
		if m != null:
			out += "\tvar %s\n" % m.get_string(2)
		elif line.begins_with("\treturn "):
			out += line.get_slice(";", 0) + "\n"
		elif not (line.begins_with("//") or line.begins_with("\t//") or line in ["", "}"]):
			check(false, "a shader line this test can't follow: " + line)
	var script := GDScript.new()
	script.source_code = out
	var runs := script.reload() == OK
	check(runs, "the shader's own arithmetic, as GDScript")
	return script.new() if runs else null


## Where the shader puts corner `i` of the borders (tiles, `tall` high borders).
func _placed(job: TerrainMesher, i: int, world: Callable, tall: float) -> float:
	var v := _verts(job)[i]
	var tag: PackedFloat32Array = job.borders[Mesh.ARRAY_CUSTOM0]
	var code := int(tag[i * 4 + 1])
	var base := job.coord * SIZE
	if code < 2048 or _stones == null:
		var x := floori(v.x)
		var z := floori(v.z)
		var y := _ground_at(_water_mask(world, base.x + x, base.y + z), base.x + x, base.y + z, Vector2(v.x - x, v.z - z))
		return y + v.y * tall
	var ends: Vector2 = job.borders[Mesh.ARRAY_TEX_UV][i]
	var sides: Vector2 = job.borders[Mesh.ARRAY_TEX_UV2][i]
	var at := Vector2(v.x, v.z)
	var rect: Vector4 = _stones.stone_rect(at, ends, sides, Vector2(tag[i * 4 + 2], tag[i * 4 + 3]))
	var middle := Vector2(rect.x, rect.y)
	var corner := middle.floor()
	var mask := (code >> 3) & 255
	var ground: Vector4 = _stones.stone_ground(mask, Vector2(base) + corner, middle - corner)
	var fold: float = _stones.off_fold(middle - corner)
	var size := Vector2(rect.z, rect.w)
	var out := Vector2(tag[i * 4 + 2], tag[i * 4 + 3])
	var row: Vector2 = _rows[(code & 7) - 2]
	var way := Vector2(absf(out.y), absf(out.x))
	var plane: Vector3 = _stones.stone_plane(ground, fold, way, way.dot(size), _stones.row_side(middle - corner, out, row.x),
			_stones.row_side(middle - corner, out, row.x + row.y))
	var rest: Vector2 = _stones.stone_rest(ground, fold, plane, size, 0.78 * tall)
	_lifts[Vector3(middle.x + base.x, middle.y + base.y, tag[i * 4])] = rest.x
	return float(_stones.stone_height(plane, rest, at - middle, v.y, tall, 1.0))


## Single tiles of each at random, with lone water: every mix of neighbours.
func _wet_single(x: int, z: int) -> int:
	return [0, 1, 2, 3, 1, 2, 3, 2, 3, WATER_ID, WATER_ID, 1][absi(hash(Vector2i(x, z))) % 12]


## Water, grass and all three kinds in blocks of two tiles.
func _wet_scatter(x: int, z: int) -> int:
	return [0, 1, 2, 3, WATER_ID, 1, 2, 3, WATER_ID, 0][absi(hash(Vector2i(x >> 1, z >> 1))) % 10]


## A strip or a block of one kind at the corners of ponds, as in the pictures (paving_border_shots.gd).
func _ponds(x: int, z: int) -> int:
	var px := posmod(x, 12)
	var pz := posmod(z, 12)
	if px >= 4 and px < 8 and pz >= 4 and pz < 8:
		return WATER_ID
	var paving := posmod(floori(x / 12.0) + floori(z / 12.0) * 2, 3) + 1
	match posmod(floori(z / 12.0), 3):
		0: return paving if pz in [3, 8] else 0
		1: return paving if px in [3, 8] else 0
	return paving if px in [2, 3, 8, 9] and pz in [2, 3, 8, 9] else 0


## By the water: every stone is one flat-topped piece, none bent; its foot is in the ground, the paving doesn't show through
## it; the rows reach the paving's ragged cut and nothing is past it.
func _test_bank() -> void:
	_stones = _shader_stones()
	check(_stones != null, "the shader stands whole stones on the bank")
	var worlds := {"shore": _shore, "strips": _strips, "ponds": _ponds, "scattered water": _wet_scatter, "single tiles": _wet_single}
	var masks := {}
	for what: String in worlds:
		var world: Callable = worlds[what]
		for c: Vector2i in [Vector2i(0, 0), Vector2i(1, 0), Vector2i(-1, 0), Vector2i(-2, -1), Vector2i(5, 0), Vector2i(-7, 3)]:
			if world == _wet_scatter and c.x > 0 or world == _wet_single and c != Vector2i.ZERO:
				continue  # (busy ones)
			var job := _mesh(world, c, true)
			var v := _verts(job)
			if v.is_empty():
				continue
			_check_stones(what, world, job, masks)
			if what == "strips" and c.y == 0:
				_check_reach(world, c * SIZE, v)
	for bit in [16, 32, 64, 128]:
		for tier in [2, 3, 4]:
			check(masks.has(Vector2i(bit, tier)), "met: water only at corner %d of paving %d" % [bit, tier])
	var lifted := 0
	var most := 0.0
	for up: float in _lifts.values():
		lifted += 1 if up > 0.0001 else 0
		most = maxf(most, up)
	print("bank: %d mixes of water and paving; %d joints, the largest step %.4f tile; %d of %d stones lifted, %.4f tile at most" % [
			masks.size(), _joints, _worst_step, lifted, _lifts.size(), most])
	check(masks.size() > 100, "most mixes of water neighbours met (%d)" % masks.size())


func _check_stones(what: String, world: Callable, job: TerrainMesher, masks: Dictionary) -> void:
	const TALL := 0.045
	var base := job.coord * SIZE
	var v := _verts(job)
	var n: PackedVector3Array = job.borders[Mesh.ARRAY_NORMAL]
	var ends: PackedVector2Array = job.borders[Mesh.ARRAY_TEX_UV]
	var sides: PackedVector2Array = job.borders[Mesh.ARRAY_TEX_UV2]
	var tags: PackedFloat32Array = job.borders[Mesh.ARRAY_CUSTOM0]
	var idx: PackedInt32Array = job.borders[Mesh.ARRAY_INDEX]
	var past := 0
	var marks := 0
	var tall := {}  # a stone -> its top's corners without its own height, and whether it is laid whole
	var tops := {}  # a stone (its number, its middle) -> its top's corners
	var y := PackedFloat32Array()
	for i in v.size():
		var x := floori(v[i].x)
		var z := floori(v[i].z)
		var mask := _water_mask(world, base.x + x, base.y + z)
		var code := int(tags[i * 4 + 1])
		marks += 1 if (code >> 3) & 255 != mask else 0
		y.append(_placed(job, i, world, TALL))
		var f := Vector2(v[i].x - x, v[i].z - z)
		if mask == 0:
			past += 1 if int(world.call(base.x + x, base.y + z)) == WATER_ID else 0
			continue
		masks[Vector2i(mask, code & 7)] = true
		var cut := minf(Shore._coast(Vector2(base) + Vector2(v[i].x, v[i].z)) - 0.14, -0.02)
		past += 1 if -Shore._smooth_distance(mask, f) > cut else 0
		if n[i].y > 0.97:
			var out := Vector2(tags[i * 4 + 2], tags[i * 4 + 3])
			var middle := Vector2(v[i].x, v[i].z) + Vector2(absf(out.y), absf(out.x)) * (ends[i].y - ends[i].x) * 0.5
			# (Along the row only: across it a stone of the usual kind may lie askew.)
			var line := roundi((middle.x if out.x != 0.0 else middle.y))
			var key := [roundi(tags[i * 4] * 65536.0), roundi((middle.y if out.x != 0.0 else middle.x) * 200.0), line, out]
			if not tops.has(key):
				tops[key] = [] as Array[Vector3]
				tall[key] = [[] as Array[Vector3], code >= 2048, code & 7]
			(tall[key][0] as Array[Vector3]).append(Vector3(v[i].x, y[i] - v[i].y * TALL, v[i].z))
			# (The usual stones, on level ground, have tops hewn a little uneven: for them what they stand on.)
			(tops[key] as Array[Vector3]).append(Vector3(v[i].x, y[i] - (0.0 if code >= 2048 else v[i].y * TALL), v[i].z))
	var bent := 0
	var worst := 0.0
	for key: Array in tops:
		var off := _bend(tops[key])
		worst = maxf(worst, off)
		bent += 1 if off > 0.002 else 0
	var bare := 0  # places where the ground shows under a foot
	var through := 0  # and through a top
	for i in range(0, idx.size(), 3):
		var foot := v[idx[i]].y < 0.0 or v[idx[i + 1]].y < 0.0 or v[idx[i + 2]].y < 0.0
		var top := n[idx[i]].y > 0.97
		if not foot and not top:
			continue
		for w: Vector3 in [Vector3(0.5, 0.5, 0), Vector3(0, 0.5, 0.5), Vector3(0.5, 0, 0.5), Vector3(1, 0, 0), Vector3(0, 1, 0),
				Vector3(0, 0, 1), Vector3(0.75, 0.25, 0), Vector3(0, 0.75, 0.25), Vector3(0.25, 0, 0.75)]:
			var p := v[idx[i]] * w.x + v[idx[i + 1]] * w.y + v[idx[i + 2]] * w.z
			var x := floori(p.x)
			var z := floori(p.z)
			var mask := _water_mask(world, base.x + x, base.y + z)
			if mask == 0 or (foot and p.y > -0.249):
				continue
			var ground := _ground_at(mask, base.x + x, base.y + z, Vector2(p.x - x, p.z - z))
			var here := y[idx[i]] * w.x + y[idx[i + 1]] * w.y + y[idx[i + 2]] * w.z
			bare += 1 if foot and here > ground - 0.001 else 0
			through += 1 if top and here < ground + 0.005 else 0
	var where := "%s %s" % [what, job.coord]
	check(marks == 0, "%s: %d corner(s) without their tile's water" % [where, marks])
	check(past == 0, "%s: %d corner(s) past the paving's cut" % [where, past])
	check(bent == 0, "%s: %d of %d stones bent, by %.3f tile at worst" % [where, bent, tops.size(), worst])
	check(bare == 0, "%s: daylight under a foot at %d places" % [where, bare])
	check(through == 0, "%s: the paving through a top at %d places" % [where, through])
	_check_joints(where, tall)


## Where two stones of a row meet and one is laid on a bank, both stand as high there, but for their own heights: from
## side to side, within 0.012 tile (they aren't equally wide, and there is a gap between them), or 0.016 on stone path: its
## narrow row can't always hide a ridge in the ground, and its usual stones differ by 0.022 in height anyway. `stones`: see _check_stones.
func _check_joints(where: String, stones: Dictionary) -> void:
	var places := {}  # a tile -> its stones: [box, a corner, its plane's normal, laid whole, which way is out]
	var all := []
	for key: Array in stones:
		var p: Array[Vector3] = stones[key][0]
		var box := Rect2(p[0].x, p[0].z, 0, 0)
		var normal := Vector3.ZERO
		for i in p.size():
			box = box.expand(Vector2(p[i].x, p[i].z))
			for k in range(i + 1, p.size()):
				var c := (p[i] - p[0]).cross(p[k] - p[0])
				normal = c if c.length_squared() > normal.length_squared() else normal
		if normal.length() < 1e-6:
			continue
		var s := [box, p[0], normal, stones[key][1], key[3], stones[key][2]]
		all.append(s)
		var tile := Vector2i(box.get_center().floor())
		if not places.has(tile):
			places[tile] = []
		(places[tile] as Array).append(s)
	var high := func(s: Array, at: Vector2) -> float:
		var q: Vector3 = s[1]
		var normal: Vector3 = s[2]
		return q.y - (normal.x * (at.x - q.x) + normal.z * (at.y - q.z)) / normal.y
	var steps := 0
	var worst := 0.0
	for s: Array in all:
		var a: Rect2 = s[0]
		var out: Vector2 = s[4]
		var axis := 0 if out.x == 0.0 else 1
		var tile := Vector2i(a.get_center().floor())
		for dz in range(-1, 2):
			for dx in range(-1, 2):
				for t: Array in places.get(tile + Vector2i(dx, dz), []):
					var b: Rect2 = t[0]
					var gap := b.position[axis] - a.end[axis]
					# (Bevels and corners cut off make the gap between two tops wider than the stones'.)
					if (not s[3] and not t[3]) or gap < -0.02 or gap > 0.07:
						continue
					var o := 1 - axis
					var lo := maxf(a.position[o], b.position[o])
					var hi := minf(a.end[o], b.end[o])
					if hi - lo < 0.6 * minf(a.size[o], b.size[o]) or t[4] != out:
						continue
					var at := Vector2.ZERO
					at[axis] = a.end[axis] + gap * 0.5
					var off := 0.0
					for side: float in [lo, (lo + hi) * 0.5, hi]:
						at[o] = side
						off = maxf(off, absf(float(high.call(s, at)) - float(high.call(t, at))))
					_joints += 1
					worst = maxf(worst, off)
					steps += 1 if off > (0.016 if s[5] == 2 else 0.012) else 0
	_worst_step = maxf(_worst_step, worst)
	check(steps == 0, "%s: a step at %d joints of a row, %.3f tile at worst" % [where, steps, worst])


## How far a stone's top is from lying in one plane.
func _bend(p: Array[Vector3]) -> float:
	var best := Vector3.ZERO
	for i in p.size():
		for k in range(i + 1, p.size()):
			var normal := (p[i] - p[0]).cross(p[k] - p[0])
			if normal.length_squared() > best.length_squared():
				best = normal
	if best.length() < 1e-5:
		return 0.0
	best = best.normalized()
	var worst := 0.0
	for q in p:
		worst = maxf(worst, absf((q - p[0]).dot(best)))
	return worst


## Every strip's border goes on to the cut, 0.13 tile short of it at the most (a crumb left out, a slanting cut).
func _check_reach(world: Callable, base: Vector2i, v: PackedVector3Array) -> void:
	for x in range(1, SIZE - 1):
		var z := 11 if base.x + x >= 40 else 24
		var wx := base.x + x
		if int(world.call(wx, base.y + z)) == WATER_ID or not _bare(world, wx, base.y + z, Vector2i(1, 0)):
			continue
		var mask := _water_mask(world, wx, base.y + z)
		var cut := 1.0
		while cut > 0.0:
			var f := Vector2(0.86, cut)
			if -Shore._smooth_distance(mask, f) < minf(Shore._coast(Vector2(wx, base.y + z) + f) - 0.14, -0.02):
				break
			cut -= 0.01
		var got := 0.0
		for p in v:
			if p.x > x + 0.7 and p.x < x + 1 and p.z > z and p.z < z + 1:
				got = maxf(got, p.z - z)
		check(cut < 0.1 or got > cut - 0.13, "tile %d, %d: the border ends at %.2f, the paving at %.2f" % [wx, z, got, cut])


func _test_leaves_alone() -> void:
	for world: Callable in [_mixed, _shore]:
		var off := _mesh(world, Vector2i.ZERO, false)
		var on := _mesh(world, Vector2i.ZERO, true)
		check(off.borders.is_empty(), "none when off")
		check(off.land.verts == on.land.verts and off.shore.verts == on.shore.verts and off.land.uvs == on.land.uvs
			and off.land.indices == on.land.indices, "the paving itself stays where it is")
	var coarse := _mesh(_mixed, Vector2i.ZERO, true, true)
	check(coarse.borders.is_empty(), "none on coarse chunks")
	check(_ground_hash(coarse) == _ground_hash(_mesh(_mixed, Vector2i.ZERO, false, true)), "whose ground is as ever")
	var grass := func(_x: int, _z: int) -> int: return 0
	check(_ground_hash(_mesh(grass, Vector2i.ZERO, true)) == _ground_hash(_mesh(grass, Vector2i.ZERO, false)),
		"and so is ground without paving")
	var shaft := TerrainMesher.new()
	var with := _mesh(_mixed, Vector2i.ZERO, true)
	shaft.coord = with.coord
	shaft.tile_ids = with.tile_ids
	shaft.around = with.around
	shaft.colors = _colors
	shaft.kind_of = _kinds
	shaft.gfx_of = _gfx
	shaft.textured = true
	shaft.border_ranks = _ranks
	shaft.silo_holes = PackedVector3Array([Vector3(5, 3, 1.5)])
	shaft.run()
	var over := 0
	for v in _verts(shaft):
		over += 1 if Vector2(v.x, v.z).distance_to(Vector2(5, 3)) < 1.5 else 0
	check(over == 0, "none over a launch shaft (%d)" % over)


## Far from the world's middle the stones keep their shape.
func _test_far_away() -> void:
	var far := Vector2i(30000, -30000)
	var world := func(x: int, z: int) -> int: return _mixed(x - far.x * SIZE, z - far.y * SIZE)
	var job := _mesh(world, far, true)
	var least := 9.0
	var v := _verts(job)
	var n: PackedVector3Array = job.borders[Mesh.ARRAY_NORMAL]
	for i in n.size():
		least = minf(least, n[i].length())
	check(v.size() > 100 and least > 0.99, "a million tiles off every face has its normal (%.2f)" % least)


## Under a lamp the stones' sides get their own day, without the fill light, which leaves them out.
func _test_lamp_sides() -> void:
	var Looks: Script = load("res://scripts/world/looks.gd")
	var pitch := deg_to_rad(float(Looks.get_script_constant_map()["FILL_PITCH"]))
	var yaw := deg_to_rad(float(Looks.get_script_constant_map()["FILL_YAW"]))
	var m := RegEx.create_from_string("FILL_ON_SIDE = ([0-9.]+);").search(FileAccess.get_file_as_string("res://shaders/paving_border.gdshader"))
	check(m != null and absf(float(m.get_string(1)) - cos(pitch) * cos(yaw) / sin(pitch)) < 0.001, "the stones' shader knows how the fill light falls (looks.gd)")


func _test_switch() -> void:
	Visuals.set_paving_borders(0.5)
	check(is_equal_approx(Visuals.paving_borders, Visuals.PAVING_BORDER_MAX), "no higher than the limit")
	Visuals.set_paving_borders(-1.0)
	check(Visuals.paving_borders == 0.0, "and never below the ground")


func _test_cost() -> void:
	var checks := func(x: int, z: int) -> int: return 3 if (x / 2 + z / 2) % 2 == 0 else 2
	for spec: Array in [["fully paved", _plain], ["scattered 2x2 tiles", _scatter], ["checkered 2x2 tiles", checks], ["ponds", _ponds]]:
		var world: Callable = spec[1]
		var best := [1 << 30, 1 << 30]
		var job: TerrainMesher
		for _i in 30:
			for on in 2:
				job = _mesh(world, Vector2i(1, 1), on == 1)
				best[on] = mini(best[on], job.usec)
			if spec[0] != "fully paved" and _i >= 9:
				break
		var edges := 0
		for z in SIZE:
			for x in SIZE:
				for dir in DIRS:
					edges += 1 if _bare(world, SIZE + x, SIZE + z, dir) else 0
		var tris := 0 if job.borders.is_empty() else (job.borders[Mesh.ARRAY_INDEX] as PackedInt32Array).size() / 3
		print("%s: %d us off, %d us on; %d edges, %d triangles (%.1f an edge), %d corners" % [spec[0], best[0], best[1], edges, tris,
			float(tris) / maxi(edges, 1), _verts(job).size()])
		check(spec[0] == "ponds" or tris <= edges * 48, "%s: at most 48 triangles an edge, corners and posts with it" % spec[0])
