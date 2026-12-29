extends SceneTree
## The shore in the water tiles (TerrainMesher.shore_fill; shaders/shore_bank.gdshaderinc, "the filled shore") and the
## soft edges between grounds. The shader's own shore_line runs here as GDScript, so the test can't drift from it: strips
## of land one, two and three tiles wide in both slants stay whole however far the shore strays, water in a diagonal
## stays apart but visible, channels stay open, a slanting shore is straight; then the mesh, the paving's stones at a
## corner of water, the far blocks, and (with an install) both lines against Factorio's own masks.
## Failed before: Zenith cut the shore out of the land tiles, so slanting strips broke into islets.
##   godot --headless --audio-driver Dummy --path client --log-file <abs>/godot.log -s res://tests/shore_line_test.gd

const TestWatchdog := preload("res://tests/test_watchdog.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const TerrainMesher := preload("res://scripts/world/terrain_mesher.gd")
const TerrainTextures := preload("res://scripts/world/terrain_textures.gd")
const ItemIcons := preload("res://scripts/world/item_icons.gd")
const LodData := preload("res://scripts/world/lod_data.gd")
const Shore := preload("res://tests/shore_bank_test.gd")  # (its copies of the shaders' noise and of the old coast)

const SIZE := 32
const FILL := 256
const RIM := 0.14
const MOST := 0.25  # how far shore_wander goes
const NARROW := 0.4
const GRASS := 0
const SAND := 1
const CONCRETE := 2
const WATER := 3
const NAMES: Array[String] = ["grass-1", "sand-1", "concrete", "water"]
const LAYERS: Array[int] = [2026, 2008, 3013, 0]  # the grounds' order
const WINDOW := 16  # tiles a side of the shapes' map
const FINE := 8  # its points a tile

var fails := 0
var _line: Object
var _gfx: Array = []


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	TestWatchdog.watch(self)
	if not NativeLibrary.ensure() or not ClassDB.class_exists(&"TerrainMesherNative"):
		print("FAIL: TerrainMesherNative not loaded")
		quit(1)
		return
	for i in NAMES.size():
		var g := TerrainTextures.TileGfx.new()
		g.name = NAMES[i]
		g.name_hash = NAMES[i].hash()
		g.layer = i
		g.priority = LAYERS[i]
		g.spills = i in [GRASS, SAND]
		g.water = i == WATER
		g.surface = 95.05
		g.sizes = [[1, 1.0, PackedFloat32Array([1.0, 2.0, 3.0, 4.0]), 4]]
		_gfx.append(g)
	_line = _shader_line()
	if _line != null:
		_test_one_line()
		_test_strips()
		_test_water()
		_test_straight()
		_test_bank()
		_test_squares()
	_test_mesh()
	_test_mixed_grounds()
	_test_paving_corner()
	_test_far()
	_test_horizon_chunk()
	_test_horizon_rings()
	_test_cost()
	_test_soft_edges()
	_test_factorio_masks()
	_test_wiring()
	print("SHORE LINE FAILS: %d" % fails)
	quit(1 if fails > 0 else 0)


func _source(path: String) -> String:
	return FileAccess.get_file_as_string(path).replace("\r", "")


## shore_line, between the "shore line" marks of the shader, turned into GDScript.
func _shader_line() -> Object:
	var code := _source("res://shaders/shore_bank.gdshaderinc")
	var from := code.find("// shore line {")
	var to := code.find("// } shore line")
	check(from >= 0 and to > from, "the shader's shore_line is marked")
	if from < 0 or to < 0:
		return null
	var narrow := RegEx.create_from_string("SHORE_NARROW = ([0-9.]+);").search(code)
	var out := "extends RefCounted\nconst SHORE_NARROW := %s\nfunc mix(a: float, b: float, k: float) -> float: return a + (b - a) * k\n" % (
		narrow.get_string(1) if narrow != null else "0.0")
	var local := RegEx.create_from_string("^\t(bool|float) (\\w+) = (.*);$")
	var when := RegEx.create_from_string("^\tif \\((.*)\\) (\\w+ = [-\\w.]+);$")
	for line in code.substr(from, to - from).split("\n"):
		var m := local.search(line)
		var c := when.search(line)
		if line.begins_with("float shore_line("):
			out += "func shore_line(land: int, f: Vector2) -> float:\n"
		elif m != null:
			out += "\tvar %s: %s = %s\n" % [m.get_string(2), m.get_string(1), m.get_string(3)]
		elif c != null:
			out += "\tif %s: %s\n" % [c.get_string(1), c.get_string(2)]
		elif line.begins_with("\treturn "):
			out += line.trim_suffix(";") + "\n"
		elif not (line.begins_with("//") or line in ["", "}"]):
			check(false, "a shader line this test can't follow: " + line)
	var script := GDScript.new()
	script.source_code = out
	var runs := script.reload() == OK
	check(runs, "the shader's shore_line, as GDScript")
	return script.new() if runs else null


func _land_mask(land: Callable, x: int, z: int) -> int:
	var mask := 0
	for i in TerrainMesher.NEIGHBOURS.size():
		var d: Vector2i = TerrainMesher.NEIGHBOURS[i]
		if bool(land.call(x + d.x, z + d.y)):
			mask |= 1 << i
	return mask


## How far a place is past the shore, the shore straying by nothing: -0.5 on the land, 0.5 in open water.
func _past(land: Callable, x: int, z: int, f: Vector2) -> float:
	if bool(land.call(x, z)):
		return -0.5
	var mask := _land_mask(land, x, z)
	return float(_line.shore_line(mask, f)) if mask != 0 else 0.5


# --- the line -------------------------------------------------------------------------------------------------------

func _test_one_line() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 77
	var worst := 0.0
	var land_edge := 0.0
	for round_i in 10:
		var cells := {}
		for z in range(-2, 14):
			for x in range(-2, 14):
				cells[Vector2i(x, z)] = rng.randf() < 0.2 + 0.06 * round_i
		var land := func(x: int, z: int) -> bool: return cells.get(Vector2i(x, z), false)
		for z in 12:
			for x in 12:
				for side: Vector2i in [Vector2i(1, 0), Vector2i(0, 1)]:
					var wet_a := not bool(land.call(x, z))
					var wet_b := not bool(land.call(x + side.x, z + side.y))
					for i in 9:
						var along := i / 8.0
						var fa := Vector2(1.0, along) if side.x == 1 else Vector2(along, 1.0)
						var a := _past(land, x, z, fa)
						var b := _past(land, x + side.x, z + side.y, fa - Vector2(side))
						if wet_a and wet_b:
							worst = maxf(worst, absf(a - b))
						elif wet_a or wet_b:
							land_edge = maxf(land_edge, absf((a if wet_a else b) + 0.5))
	check(worst < 0.0001, "two water tiles see the same line on the edge they share (%.5f)" % worst)
	check(land_edge < 0.0001, "a water tile starts whole and level at the land's edge (%.5f)" % land_edge)
	var far := 0.0
	for i in 4000:
		far = maxf(far, absf(_wander(Vector2(rng.randf_range(-900, 900), rng.randf_range(-900, 900)))))
	check(far <= MOST and far > 0.1, "the shore strays, but no farther than %.2f (%.3f)" % [MOST, far])


func _wander(w: Vector2) -> float:
	return Shore._coast(w, 0.2)


# --- shapes ---------------------------------------------------------------------------------------------------------

## The map of a world as points: 1 where `drawn` (tile x, tile z, place in it) is true.
func _map(drawn: Callable) -> PackedByteArray:
	var side := WINDOW * FINE
	var out := PackedByteArray()
	out.resize(side * side)
	for pz in side:
		for px in side:
			var f := Vector2(((px % FINE) + 0.5) / FINE, ((pz % FINE) + 0.5) / FINE)
			out[pz * side + px] = 1 if bool(drawn.call(floori(px / float(FINE)), floori(pz / float(FINE)), f)) else 0
	return out


## Whether two tiles' middles hang together over points of value 1 (side by side, not corner to corner).
func _joined(map: PackedByteArray, a: Vector2i, b: Vector2i) -> bool:
	var side := WINDOW * FINE
	var start := (a.y * FINE + FINE / 2) * side + a.x * FINE + FINE / 2
	var goal := (b.y * FINE + FINE / 2) * side + b.x * FINE + FINE / 2
	if map[start] == 0 or map[goal] == 0:
		return false
	var seen := PackedByteArray()
	seen.resize(map.size())
	var todo := PackedInt32Array([start])
	seen[start] = 1
	while not todo.is_empty():
		var at := todo[-1]
		todo.remove_at(todo.size() - 1)
		if at == goal:
			return true
		var x := at % side
		for next: int in [at + 1 if x < side - 1 else -1, at - 1 if x > 0 else -1, at + side, at - side]:
			if next >= 0 and next < map.size() and map[next] == 1 and seen[next] == 0:
				seen[next] = 1
				todo.append(next)
	return false


## A strip `wide` tiles across from one corner of the window to the other, down or up.
func _strip(wide: int, up: bool) -> Callable:
	return func(x: int, z: int) -> bool:
		var over := x - (WINDOW - 1 - z if up else z)
		return over >= 0 and over < wide


## The ground as it was drawn before: cut out of the land tiles.
func _old_ground(land: Callable, origin: Vector2) -> Callable:
	return func(x: int, z: int, f: Vector2) -> bool:
		if not bool(land.call(x, z)):
			return false
		var wet := 255 & ~_land_mask(land, x, z)
		return wet == 0 or -Shore._smooth_distance(wet, f) <= minf(Shore._coast(origin + Vector2(x, z) + f) - RIM, -0.02)


func _test_strips() -> void:
	for wide in [1, 2, 3]:
		for up in [false, true]:
			var land := _strip(wide, up)
			var from := Vector2i(0, WINDOW - 1 if up else 0)
			var to := Vector2i(WINDOW - 1, 0 if up else WINDOW - 1)
			var least := func(x: int, z: int, f: Vector2) -> bool: return _past(land, x, z, f) <= -MOST - RIM
			var map := _map(least)
			check(_joined(map, from, to), "a slanting strip %d wide (%s) is whole with the shore cut as deep as it can be" % [wide, "up" if up else "down"])
			var ground := 0
			var tiles := 0
			for v in map:
				ground += v
			for z in WINDOW:
				for x in WINDOW:
					tiles += 1 if bool(land.call(x, z)) else 0
			check(ground >= tiles * FINE * FINE, "and covers its tiles at the least (%d points, %d tiles)" % [ground, tiles])
	var broken := 0
	for origin: Vector2 in [Vector2(0, 0), Vector2(130, 40), Vector2(-77, 260)]:
		var two := _strip(2, false)
		broken += 0 if _joined(_map(_old_ground(two, origin)), Vector2i.ZERO, Vector2i(WINDOW - 1, WINDOW - 1)) else 1
	check(broken > 0, "before, a slanting strip two wide broke (%d of 3 places)" % broken)
	print("before: a slanting strip two tiles wide broke at %d of 3 places" % broken)


func _test_water() -> void:
	var wettest := func(land: Callable) -> PackedByteArray:
		return _map(func(x: int, z: int, f: Vector2) -> bool: return _past(land, x, z, f) > MOST)
	# One tile of water alone, and two that touch at a corner: seen, however far the land strays over them.
	var ponds := func(x: int, z: int) -> bool: return Vector2i(x, z) not in [Vector2i(3, 3), Vector2i(8, 8), Vector2i(9, 9), Vector2i(13, 8), Vector2i(12, 9)]
	var map: PackedByteArray = wettest.call(ponds)
	var side := WINDOW * FINE
	for at: Vector2i in [Vector2i(3, 3), Vector2i(8, 8), Vector2i(9, 9), Vector2i(13, 8), Vector2i(12, 9)]:
		var wet := 0
		for i in FINE * FINE:
			wet += map[(at.y * FINE + i / FINE) * side + at.x * FINE + i % FINE]
		check(wet >= 2, "a lone water tile %s still shows water (%d of %d points)" % [at, wet, FINE * FINE])
	var ground := _map(func(x: int, z: int, f: Vector2) -> bool: return _past(ponds, x, z, f) <= -MOST - RIM)
	check(_joined(ground, Vector2i(9, 8), Vector2i(8, 9)), "the land between two of them in a diagonal is joined")
	check(_joined(ground, Vector2i(12, 8), Vector2i(13, 9)), "and in the other one")
	check(not _joined(map, Vector2i(8, 8), Vector2i(9, 9)), "their water isn't")
	# Channels one wide, straight, with a bend, and in steps.
	var straight := func(_x: int, z: int) -> bool: return z != 7
	check(_joined(wettest.call(straight), Vector2i(0, 7), Vector2i(WINDOW - 1, 7)), "a channel one wide stays open")
	var bend := func(x: int, z: int) -> bool: return not (z == 5 and x <= 9 or x == 9 and z >= 5)
	check(_joined(wettest.call(bend), Vector2i(0, 5), Vector2i(9, WINDOW - 1)), "round a corner too")
	var stairs := func(x: int, z: int) -> bool: return not bool(_strip(2, false).call(x, z))
	check(_joined(wettest.call(stairs), Vector2i(0, 0), Vector2i(WINDOW - 1, WINDOW - 1)), "and in steps")


func _test_straight() -> void:
	# Land where x <= z. The line between its steps: x - z = 1.5, all along; the land's half before it, water after.
	var land := func(x: int, z: int) -> bool: return x <= z
	var worst := 0.0
	var beside := 0.0
	for i in 97:
		var p := Vector2(3.0 + i / 32.0 + 1.5, 3.0 + i / 32.0)
		for off: float in [-0.25, 0.0, 0.25]:
			var q := p + Vector2(off, -off)
			var tile := Vector2i(q.floor())
			var away := absf(_past(land, tile.x, tile.y, q - Vector2(tile)) - 2.0 * off)
			if off == 0.0:
				worst = maxf(worst, away)
			else:
				beside = maxf(beside, away)
	check(worst < 0.001, "a slanting shore is one straight line (%.4f off)" % worst)
	# (Straight between the quarters' corners, so off the line it bulges by an eighth where four of them meet.)
	check(beside < 0.126, "and nearly so where the shore strays (%.4f off)" % beside)


func _bank(mask: int, w: Vector2, f: Vector2) -> Vector2:
	var c := _wander(w)
	var dip := Shore._smoothstep(maxf(minf(c - 0.3, -0.2), -0.5), c - 0.1, float(_line.shore_line(mask, f)))
	return Vector2(-0.19 * dip, 1.0 - dip)


func _test_bank() -> void:
	# A straight shore, then a channel one wide: the bank leaves the land level, and where the water starts it is down.
	var top := 0.0
	var lip := 0.0
	for x in 200:
		for quarter in 8:
			var mask := 8 if quarter < 4 else 12
			var fx := (quarter % 4) * 0.25
			var at := Vector2(x, 0) + Vector2(fx, 0)
			var heights := PackedFloat32Array()
			for k in 5:
				heights.append(_bank(mask, at + Vector2(0, k * 0.25), Vector2(fx, k * 0.25)).x)
			top = maxf(top, absf(heights[0]))
			for k in 100:
				var fz := k / 100.0
				if float(_line.shore_line(mask, Vector2(fx, fz))) >= _wander(at + Vector2(0, fz)):
					var cell := floori(fz * 4.0)
					lip = maxf(lip, lerpf(heights[cell], heights[cell + 1], fz * 4.0 - cell) + 0.19)
					break
	check(top < 0.0001, "level with the land at its edge (%.4f)" % top)
	check(lip < 0.06, "down to the shelf where the water starts (%.3f over it at the most)" % lip)
	print("bank: %.3f tile over the shelf at the most where the water starts" % lip)


# --- the mesh -------------------------------------------------------------------------------------------------------

func _tiles(world: Callable, coord: Vector2i) -> PackedInt32Array:
	var ids := PackedInt32Array()
	ids.resize(SIZE * SIZE)
	for z in SIZE:
		for x in SIZE:
			ids[z * SIZE + x] = world.call(coord.x * SIZE + x, coord.y * SIZE + z)
	return ids


func _mesh(world: Callable, coord: Vector2i, fill := true, borders := false, coarse := false) -> TerrainMesher:
	var job := TerrainMesher.new()
	job.coord = coord
	job.tile_ids = _tiles(world, coord)
	var around: Array[PackedInt32Array] = []
	for dz in range(-1, 2):
		for dx in range(-1, 2):
			around.append(_tiles(world, coord + Vector2i(dx, dz)))
	job.around = around
	job.colors = PackedColorArray([Color.GREEN, Color.YELLOW, Color.GRAY, Color.BLUE])
	job.kind_of = PackedByteArray([0, 0, 0, 1])
	job.gfx_of = _gfx
	job.textured = true
	job.coarse = coarse
	if borders:
		job.border_ranks = ClassDB.class_call_static(&"TerrainMesherNative", &"border_ranks", PackedStringArray(NAMES))
	var was := TerrainMesher.shore_fill
	TerrainMesher.shore_fill = fill
	job.run()
	TerrainMesher.shore_fill = was
	return job


## (tile, kind) -> which of its 4 x 4 squares the coast surface has.
func _squares_of(job: TerrainMesher) -> Dictionary:
	var out := {}
	var s := job.shore
	for t in range(0, s.indices.size(), 3):
		var i := s.indices[t]
		var mid := (s.verts[i] + s.verts[s.indices[t + 1]] + s.verts[s.indices[t + 2]]) / 3.0
		var o := s.origins[i]
		var key := Vector3i(int(o.x), int(o.y), int(s.custom1[i * 4 + 1]))
		var sq := floori((mid.x - o.x) * 4.0) + 4 * floori((mid.z - o.y) * 4.0)
		out[key] = int(out.get(key, 0)) | (1 << sq)
	return out


## Every mix of the eight neighbours: the mesh keeps each square the shader can leave something of, and few others.
func _test_squares() -> void:
	var world := func(x: int, z: int) -> int:
		var cell := Vector2i(floori(x / 4.0), floori(z / 4.0))
		var at := Vector2i(posmod(x, 4), posmod(z, 4)) - Vector2i(1, 1)
		var bit: int = TerrainMesher.NEIGHBOURS.find(at)
		if bit < 0 or cell.x < 0 or cell.x >= 32 or cell.y < 0 or cell.y >= 8:
			return WATER
		return GRASS if (cell.x + cell.y * 32) & (1 << bit) else WATER
	var lost := 0
	var idle := 0
	for chunk in 4:
		var got := _squares_of(_mesh(world, Vector2i(chunk, 0)))
		for cy in 8:
			for cx in 8:
				var mask := chunk * 8 + cx + cy * 32
				var tile := Vector2i(chunk * SIZE + cx * 4 + 1, cy * 4 + 1)
				var top := int(got.get(Vector3i(tile.x, tile.y, 0), 0))
				var shelf := int(got.get(Vector3i(tile.x, tile.y, 1), 0))
				if mask == 0:
					check(top == 0 and shelf == 0, "open water has no ground over it")
					continue
				for sq in 16:
					var least := 9.0
					var most := -9.0
					for k in 4:
						var t: float = _line.shore_line(mask, Vector2(sq % 4 + k % 2, sq / 4 + k / 2) * 0.25)
						least = minf(least, t)
						most = maxf(most, t)
					var need_top := least < MOST - RIM - 0.001
					var need_shelf := least < MOST - 0.001 and most > -MOST - RIM + 0.001
					lost += int(need_top and not top & (1 << sq)) + int(need_shelf and not shelf & (1 << sq))
					idle += int(least > MOST + 0.001 and (top | shelf) & (1 << sq) != 0)
	check(lost == 0, "no square of ground missing in any of the 256 mixes (%d)" % lost)
	check(idle == 0, "none drawn that is all water (%d)" % idle)


func _lakes(x: int, z: int) -> int:
	var h := absi(hash(Vector2i(floori(x / 3.0), floori(z / 3.0)))) % 10
	return WATER if h < 4 or posmod(x - z, 11) == 0 else (GRASS if h < 7 else SAND)


func _test_mesh() -> void:
	var world := _lakes
	var land := func(x: int, z: int) -> bool: return _lakes(x, z) != WATER
	var job := _mesh(world, Vector2i.ZERO)
	var whole := {}
	var level := true
	for i in range(0, job.land.verts.size(), 4):
		if job.land.normals[i].y < 0.5:
			continue
		var o := job.land.origins[i]
		whole[Vector2i(int(o.x), int(o.y))] = true
		level = level and is_zero_approx(job.land.custom1[i * 4])
	var missing := 0
	for z in SIZE:
		for x in SIZE:
			missing += 1 if bool(land.call(x, z)) != whole.has(Vector2i(x, z)) else 0
	check(missing == 0 and level, "every land tile is whole, one level quad, and no water tile is (%d wrong)" % missing)
	var wrong := 0
	var seen := {}
	for i in job.shore.verts.size():
		var o := Vector2i(int(job.shore.origins[i].x), int(job.shore.origins[i].y))
		seen[o] = true
		if bool(land.call(o.x, o.y)) or int(job.shore.custom1[i * 4]) != (_land_mask(land, o.x, o.y) | FILL):
			wrong += 1
	check(wrong == 0, "the coast lies on water tiles, with their land neighbours (%d wrong)" % wrong)
	var bare := 0
	for z in SIZE:
		for x in SIZE:
			bare += 1 if not bool(land.call(x, z)) and _land_mask(land, x, z) != 0 and not seen.has(Vector2i(x, z)) else 0
	check(bare == 0, "each water tile by the land has some (%d without)" % bare)
	check(job.water.verts.size() / 4 == _tiles(world, Vector2i.ZERO).count(WATER), "every water tile has its water, no land tile")
	var old := _mesh(world, Vector2i.ZERO, false)
	check(old.shore.custom1.size() > 0 and int(old.shore.custom1[0]) & FILL == 0, "--shore-line=old: the coast on the land tiles")


func _shore_code(job: TerrainMesher, tile: Vector2i, kind := 0) -> Vector4:
	for i in job.shore.verts.size():
		if Vector2i(int(job.shore.origins[i].x), int(job.shore.origins[i].y)) == tile and int(job.shore.custom1[i * 4 + 1]) == kind:
			var c := job.shore.custom0
			return Vector4(c[i * 4], c[i * 4 + 1], c[i * 4 + 2], c[i * 4 + 3])
	return Vector4(-9, -9, -9, -9)


func _test_mixed_grounds() -> void:
	# Water tiles at (5, 5): grass north, sand west; (12, 5): concrete west, grass north; (20, 5): sand all round.
	var world := func(x: int, z: int) -> int:
		if z == 5 and x in [5, 12, 20]:
			return WATER
		if x < 5 or x > 15:
			return SAND
		return CONCRETE if x > 8 and x < 12 else GRASS
	var job := _mesh(world, Vector2i.ZERO)
	var a := _shore_code(job, Vector2i(5, 5))
	check(int(a.x) == SAND and int(a.y) == GRASS and int(a.w) & 8 != 0, "over water the lower ground lies under the higher one (%s)" % a)
	check(int(a.w) & 2 == 0, "which starts from its own tiles only")
	# Paving goes on over the water before its own tiles only, on the natural ground's.
	var under := _shore_code(job, Vector2i(12, 5))
	check(int(under.x) == GRASS and under.y < 0.0, "natural ground lies under the paving (%s)" % under)
	var laid := 0
	for i in job.shore.verts.size():
		if Vector2i(int(job.shore.origins[i].x), int(job.shore.origins[i].y)) == Vector2i(12, 5) and int(job.shore.custom0[i * 4]) == CONCRETE:
			laid += 1
			check(int(job.shore.custom1[i * 4]) == (255 | FILL | (2 | 32 | 128) << 9), "cut by the shore of its own tiles")
	check(laid == 25, "one sheet of it (%d corners)" % laid)
	var c := _shore_code(job, Vector2i(20, 5))
	check(int(c.x) == SAND and c.y < 0.0, "one ground alone has nothing over it (%s)" % c)
	# Two grounds side by side along a shore: over the water they fade into each other as on land. The lower one's tile
	# has the other from the whole edge they share, so there is no line across the shore; its wet foot too.
	var side_by_side := func(x: int, z: int) -> int: return WATER if z >= 5 else (GRASS if x < 10 else SAND)
	var both := _mesh(side_by_side, Vector2i.ZERO)
	var left := _shore_code(both, Vector2i(9, 5))
	var right := _shore_code(both, Vector2i(10, 5))
	check(int(left.x) == GRASS and left.y < 0.0, "the higher ground's shore is all its own (%s)" % left)
	check(int(right.x) == SAND and int(right.y) == GRASS and int(right.w) & 255 == 2 | 128, "the lower one's has it from their shared edge (%s)" % right)
	check(_shore_code(both, Vector2i(10, 5), 1) == right, "and its wet foot has the same")
	# The same over the line between two chunks, the water tile there filled by land two tiles past it.
	var apart := func(x: int, z: int) -> int: return GRASS if Vector2i(x, z) == Vector2i(30, 5) else (SAND if Vector2i(x, z) == Vector2i(32, 4) else WATER)
	var over := _shore_code(_mesh(apart, Vector2i(1, 0)), Vector2i(32, 5))
	check(int(over.x) == SAND and int(over.y) == GRASS and int(over.w) & 2 != 0, "over a chunk's edge too (%s)" % over)


## Paving whose edges run into water, straight and at a corner of two water tiles in a diagonal.
func _test_paving_corner() -> void:
	var world := func(x: int, z: int) -> int:
		if z >= 20 or Vector2i(x, z) in [Vector2i(9, 9), Vector2i(10, 10)]:
			return WATER
		return CONCRETE if x >= 8 and x < 12 and z >= 6 else GRASS
	var job := _mesh(world, Vector2i.ZERO, true, true)
	check(not job.borders.is_empty(), "there are stones")
	if job.borders.is_empty():
		return
	var verts: PackedVector3Array = job.borders[Mesh.ARRAY_VERTEX]
	var tags: PackedFloat32Array = job.borders[Mesh.ARRAY_CUSTOM0]
	var off := 0
	var bank := 0
	var reach := 0.0
	for i in verts.size():
		var v := verts[i]
		var on := false
		for dx: float in [-0.001, 0.001]:
			for dz: float in [-0.001, 0.001]:
				on = on or int(world.call(floori(v.x + dx), floori(v.z + dz))) == CONCRETE
		off += 0 if on else 1
		bank += 1 if tags[i * 4 + 1] >= 8.0 else 0
		reach = maxf(reach, v.z)
	check(off == 0, "every stone stands on its paving, none on the water or its shore (%d corners off)" % off)
	check(bank == 0, "on level ground: none is laid on a bank (%d)" % bank)
	check(reach > 19.9 and reach < 20.001, "the border runs right to the paving's last tile (%.2f)" % reach)
	# The four tiles where the two water tiles meet: both paved ones whole.
	var whole := 0
	for i in range(0, job.land.verts.size(), 4):
		if job.land.normals[i].y > 0.5 and Vector2i(int(job.land.origins[i].x), int(job.land.origins[i].y)) in [Vector2i(10, 9), Vector2i(9, 10)]:
			whole += 1
	check(whole == 2, "the paving between two water tiles in a diagonal is whole (%d of 2)" % whole)
	for tile: Vector2i in [Vector2i(9, 9), Vector2i(10, 10)]:
		check(int(_shore_code(job, tile).x) == CONCRETE, "and laps over the water at %s" % tile)


func _far_land(job: TerrainMesher) -> Dictionary:
	var out := {}
	for i in range(0, job.land.verts.size(), 4):
		if job.land.normals[i].y > 0.5:
			out[Vector2i(int(job.land.verts[i].x), int(job.land.verts[i].z)) / 4] = true
	return out


## Strips of land in water and rivers in land, `wide` tiles across, in every place on the cells' grid.
func _band(shape: String, inside: int, wide: int, off: int) -> Callable:
	var outside := WATER if inside != WATER else GRASS
	return func(x: int, z: int) -> int:
		var over := z - 12
		match shape:
			"standing": over = x - 12
			"slant": over = x - z
			"slant up": over = x + z - 31
			"gentle": over = x - floori(z / 2.0) - 6
		over -= off
		return inside if over >= 0 and over < wide else outside


## Whether a band is there from far off: every row (column) of cells it crosses has one, and they hang together, at the
## corners at least. `cells`: Vector2i -> true for those of its kind, `n` a side.
func _held(cells: Dictionary, shape: String, n: int) -> bool:
	var lines := {}
	for c: Vector2i in cells:
		lines[c.x if shape == "lying" else c.y] = true
	for i in range(0, n) if shape in ["lying", "standing"] else range(1, n - 2):
		if not lines.has(i):
			return false
	var todo: Array = [cells.keys()[0]]
	var seen := {todo[0]: true}
	while not todo.is_empty():
		var at: Vector2i = todo.pop_back()
		for d: Vector2i in TerrainMesher.NEIGHBOURS:
			if cells.has(at + d) and not seen.has(at + d):
				seen[at + d] = true
				todo.append(at + d)
	return seen.size() == cells.size()


func _cells_of(found: Dictionary, inside: int, n: int) -> Dictionary:
	if inside != WATER:
		return found
	var out := {}
	for z in n:
		for x in n:
			if not found.has(Vector2i(x, z)):
				out[Vector2i(x, z)] = true
	return out


## A chunk's cells in the distant horizon: those that are land.
func _horizon_land(world: Callable, res: int) -> Dictionary:
	var around: Array = []
	for dz in range(-1, 2):
		for dx in range(-1, 2):
			around.append(_tiles(world, Vector2i(dx, dz)))
	var native: Object = ClassDB.instantiate(&"DistantHorizonNative")
	var got: PackedInt32Array = native.call(&"bake_tiles", res, around, PackedByteArray([0, 0, 0, 1]))
	var n := SIZE / res
	var out := {}
	check(got.size() == n * n, "the horizon's %d x %d cells (%d)" % [n, n, got.size()])
	for i in got.size():
		if got[i] != WATER:
			out[Vector2i(i % n, i / n)] = true
	return out


func _test_far() -> void:
	var lost: Array[String] = []
	var lost_before := 0
	var tried := 0
	var differ := 0
	for shape: String in ["lying", "standing", "slant", "slant up", "gentle"]:
		for inside: int in [GRASS, WATER]:
			for wide in range(1, 9):
				for off in 4:
					var world := _band(shape, inside, wide, off)
					var land := _far_land(_mesh(world, Vector2i.ZERO, true, false, true))
					tried += 1
					if not _held(_cells_of(land, inside, 8), shape, 8):
						lost.append("%s of %s, %d wide, at %d" % [shape, NAMES[inside], wide, off])
					differ += 1 if _horizon_land(world, 4) != land else 0
					if wide <= 3 and shape in ["lying", "slant"]:
						lost_before += 0 if _held(_cells_of(_far_land(_mesh(world, Vector2i.ZERO, false, false, true)), inside, 8), shape, 8) else 1
						if not _held(_cells_of(_horizon_land(world, 2), inside, 16), shape, 16):
							lost.append("(cells of 2) %s of %s, %d wide, at %d" % [shape, NAMES[inside], wide, off])
	check(lost.is_empty(), "narrow land and rivers stay from far off, %d of %d lost: %s" % [lost.size(), tried, lost.slice(0, 6)])
	check(lost_before > 0, "before, some went (%d)" % lost_before)
	check(differ == 0, "the distant horizon's cells are the far chunks' blocks (%d differ)" % differ)
	# Several grounds together against one water.
	var two := func(x: int, z: int) -> int: return (GRASS if posmod(x, 2) == 0 else SAND) if z in [7, 8] else WATER
	check(_far_land(_mesh(two, Vector2i.ZERO, true, false, true)).size() == 8, "a strip of two grounds is one strip")
	# Neither a rock in a lake nor a puddle turns its block.
	var rock := func(x: int, z: int) -> int: return GRASS if Vector2i(x, z) == Vector2i(17, 21) else WATER
	check(_far_land(_mesh(rock, Vector2i.ZERO, true, false, true)).is_empty(), "a single tile in a lake doesn't turn its block to land")
	var puddle := func(x: int, z: int) -> int: return WATER if Vector2i(x, z) == Vector2i(17, 21) else GRASS
	check(_far_land(_mesh(puddle, Vector2i.ZERO, true, false, true)).size() == 64, "nor one of water in a field")
	# An ordinary coast stays where it is drawn close by, half a tile past the land.
	var moved := 0.0
	for off in 4:
		var coast := func(_x: int, z: int) -> int: return GRASS if z < 14 + off else WATER
		var by := _far_land(_mesh(coast, Vector2i.ZERO, true, false, true)).size() / 8.0 * 4.0 - (14.5 + off)
		check(absf(by) <= 2.0, "a coast is within half a block of its place (%.1f)" % by)
		moved += by
	check(is_zero_approx(moved), "and in it on average (%.2f)" % (moved / 4.0))
	# A strip on the line between two chunks: both know which of them draws it.
	var edge := func(_x: int, z: int) -> int: return GRASS if z in [31, 32] else WATER
	var north := _far_land(_mesh(edge, Vector2i.ZERO, true, false, true))
	var south := _far_land(_mesh(edge, Vector2i(0, 1), true, false, true))
	check(north.size() + south.size() == 8, "a strip on the line between two chunks is drawn once (%d and %d blocks)" % [north.size(), south.size()])


## The horizon's chunks take the kept shores (LodData), and stay as they were without neighbours or kinds.
func _test_horizon_chunk() -> void:
	var world := _band("lying", GRASS, 2, 3)
	var chunk: Object = LodData.LodChunk.new()
	chunk.set("res", 4)
	var plain := PackedInt32Array()
	plain.resize(64)
	plain.fill(WATER)
	chunk.set("tiles", plain)
	var around: Array = []
	for dz in range(-1, 2):
		for dx in range(-1, 2):
			around.append(_tiles(world, Vector2i(dx, dz)))
	chunk.call("keep_shores", around, null)
	check(chunk.get("tiles") == plain, "without the tiles' kinds a chunk stays as it was")
	chunk.call("keep_shores", around, FakeProtos.new())
	check((chunk.get("tiles") as PackedInt32Array).count(GRASS) == 8, "with them its strip of land is there")


## The coarser rings put the chunks' cells together again (LodMesherNative.sample_grid): the strips stay there too, for
## cells of 8 to 64 tiles made of cells of 4, with the chunks round the section.
func _test_horizon_rings() -> void:
	var kinds := PackedByteArray([0, 0, 0, 1])
	var mesher: Object = ClassDB.instantiate(&"LodMesherNative")
	for cell: int in [8, 16, 32, 64]:
		var block := cell / 4
		var sec := cell / 4  # chunks a side: 8 cells
		var margin := maxi(1, cell / SIZE)
		var lost: Array[String] = []
		var lost_before := 0
		var tried := 0
		for shape: String in ["lying", "standing", "slant", "slant up", "gentle"]:
			for inside: int in [GRASS, WATER]:
				for wide: int in ([1, 2, 3, block + 1] if block < 8 else [1, 2]):
					for off in range(0, block, maxi(1, block / 4)):
						tried += 1
						var src := _cell_rows(shape, inside, wide, off, sec, margin, block * 8)
						var side := sec + margin * 2
						var what := "%s of %s, %d wide, at %d" % [shape, NAMES[inside], wide, off]
						for keep: bool in [true, false]:
							var got: Array = mesher.call(&"sample_grid", 8, sec, float(cell), 1, PackedByteArray(), src, side,
								kinds if keep else PackedByteArray(), margin)
							var tiles: PackedInt32Array = got[0]
							var held := {}
							for i in tiles.size():
								if tiles[i] == inside:
									held[Vector2i(i % 8, i / 8)] = true
							var whole := not held.is_empty() and _held(held, shape, 8)
							if keep and not whole:
								lost.append(what)
							lost_before += 0 if keep or whole else 1
		check(lost.is_empty(), "narrow land and rivers stay in cells of %d, %d of %d lost: %s" % [cell, lost.size(), tried, lost.slice(0, 6)])
		check(lost_before > 0, "before, some went (cells of %d: %d)" % [cell, lost_before])
	# On the line between two sections: the two halves of the strip are drawn once.
	var rows := func(top: int) -> Array: return _cell_rows("lying", GRASS, 2, 19 - top, 4, 1, 32)  # (the finer cells 31 and 32)
	var drawn := 0
	for top: int in [0, 32]:
		var got: Array = mesher.call(&"sample_grid", 8, 4, 16.0, 1, PackedByteArray(), rows.call(top), 6, kinds, 1)
		drawn += (got[0] as PackedInt32Array).count(GRASS)
	check(drawn == 8, "a strip on the line between two sections is drawn once (%d cells of 8)" % drawn)
	# In cells of 64 tiles the chunks round a section reach just one cell past its edge (16 finer cells), and a strip may be
	# 19 wide: seeing twice as far changes nothing, wherever a wide strip lies on the edge.
	var other: Array[String] = []
	for shape: String in ["lying", "standing", "slant"]:
		for inside: int in [GRASS, WATER]:
			for wide: int in [9, 14, 16, 19]:
				for off: int in ([-28, -24, -20, -16, 4, 9, 14, 19] if shape != "slant" else [-24, -16, -8, 0, 8, 16]):
					var near: Array = mesher.call(&"sample_grid", 2, 4, 64.0, 1, PackedByteArray(), _cell_rows(shape, inside, wide, off, 4, 2, 32), 8, kinds, 2)
					var far: Array = mesher.call(&"sample_grid", 2, 4, 64.0, 1, PackedByteArray(), _cell_rows(shape, inside, wide, off, 4, 4, 32), 12, kinds, 4)
					if near[0] != far[0]:
						other.append("%s of %s, %d wide, at %d" % [shape, NAMES[inside], wide, off])
	check(other.is_empty(), "a section sees far enough past its edge for the widest strips: %s" % [other.slice(0, 6)])
	# A section with no water, and one with nothing round it.
	var none: Array = mesher.call(&"sample_grid", 8, 2, 8.0, 1, PackedByteArray(), _cell_rows("lying", GRASS, 99, -50, 2, 1, 16), 4, kinds, 1)
	check((none[0] as PackedInt32Array).count(GRASS) == 64, "land alone stays land")
	var alone: Array = mesher.call(&"sample_grid", 8, 2, 8.0, 1, PackedByteArray(), _cell_rows("standing", WATER, 1, 1, 2, 0, 16), 2, kinds, 0)
	check((alone[0] as PackedInt32Array).count(WATER) == 8, "a river inside a section with no neighbours stays")


## The chunks of a section and `margin` round it, each 8 x 8 cells of 4 tiles, with a strip `wide` cells across.
func _cell_rows(shape: String, inside: int, wide: int, off: int, sec: int, margin: int, cells: int) -> Array:
	var outside := WATER if inside != WATER else GRASS
	var out: Array = []
	var protos := PackedInt32Array()
	protos.resize(64)
	var flags := PackedByteArray()
	flags.resize(64)
	for cz in range(-margin, sec + margin):
		for cx in range(-margin, sec + margin):
			var tiles := PackedInt32Array()
			tiles.resize(64)
			for i in 64:
				var x := cx * 8 + i % 8
				var z := cz * 8 + i / 8
				var over := z - 12
				match shape:
					"standing": over = x - 12
					"slant": over = x - z
					"slant up": over = x + z - (cells - 1)
					"gentle": over = x - floori(z / 2.0) - 6
				over -= off
				tiles[i] = inside if over >= 0 and over < wide else outside
			out.append([tiles, protos, flags])
	return out


class FakeProtos:
	var tile_is_water := PackedByteArray([0, 0, 0, 1])


func _test_cost() -> void:
	var took := [0, 0]
	var corners := [0, 0]
	var faces := [0, 0]
	for round_i in 12:
		for k in 2:
			var job := _mesh(_lakes, Vector2i(round_i, 3), k == 1)
			if round_i >= 2:
				took[k] += job.usec
				corners[k] += job.shore.verts.size() + job.land.verts.size() + job.water.verts.size()
				faces[k] += job.shore.indices.size() / 3
	print("cost of a chunk that is nearly all coast: %.2f ms before, %.2f ms now; %d and %d corners; %d and %d coast triangles" % [
		took[0] / 10000.0, took[1] / 10000.0, corners[0] / 10, corners[1] / 10, faces[0] / 10, faces[1] / 10])
	check(corners[1] <= corners[0] * 1.2, "about as many corners as before (%d, %d)" % [corners[0], corners[1]])


# --- the edges between grounds --------------------------------------------------------------------------------------

func _number(code: String, name: String) -> float:
	var m := RegEx.create_from_string("\\b%s = ([0-9.]+);" % name).search(code)
	check(m != null, "the shader has " + name)
	return float(m.get_string(1)) if m != null else 0.0


## spread_weight at `d` tiles from the higher ground, averaged over the ragged offset at many places.
func _weight(d: float, soft: bool) -> float:
	var code := _source("res://shaders/terrain_common.gdshaderinc")
	var full := _number(code, "SOFT_FULL")
	var gone := _number(code, "SOFT_GONE")
	var ragged := _number(code, "SOFT_RAGGED")
	var sum := 0.0
	for i in 200:
		var w := Vector2(i * 3.37, i * 1.91)
		var n := 0.65 * Shore._vnoise(w * 1.5 + Vector2(3.7, 3.7)) + 0.35 * Shore._vnoise(w * 4.2 + Vector2(9.2, 9.2)) - 0.5
		var v := 1.0 - (Shore._smoothstep(full, gone, d + ragged * n) if soft else Shore._smoothstep(0.33, 0.47, d + n))
		v = maxf(v, 1.0 - Shore._smoothstep(0.0, 0.08, d))
		sum += v * (1.0 - Shore._smoothstep(0.85, 0.98, d))
	return sum / 200.0


func _test_soft_edges() -> void:
	var code := _source("res://shaders/terrain_common.gdshaderinc")
	check(_number(code, "SOFT_GONE") - _number(code, "SOFT_FULL") > 0.5, "an edge fades over more than half a tile")
	check(is_equal_approx(_weight(0.0, true), 1.0) and is_zero_approx(_weight(0.99, true)), "all there at the shared edge, gone a tile on")
	check(code.contains("soft_edges && is_floor < 0.5"), "a floor's edge stays as it was")


## Against the player's own install (nothing of it is kept): the masks Factorio lays its grounds over each other with.
func _test_factorio_masks() -> void:
	var data: String = ItemIcons.factorio_data_dir()
	if data == "":
		print("NOT RUN: Factorio's own masks beside ours (no Factorio install)")
		return
	var mine := PackedFloat32Array()
	var before := PackedFloat32Array()
	for k in 16:
		mine.append(_weight((k + 0.5) / 16.0, true))
		before.append(_weight((k + 0.5) / 16.0, false))
	for name: String in ["transition-1", "transition-3", "transition-4"]:
		var im := Image.load_from_file(data.path_join("base/graphics/terrain/masks/%s.png" % name))
		if im == null:
			check(false, "can't read " + name)
			continue
		# The sides, eight of each: north, then south turned about.
		var got := PackedFloat32Array()
		var off := 0.0
		for k in 16:
			var sum := 0.0
			for x in range(0, 512, 4):
				for r in 4:
					var up := im.get_pixel(1152 + x, k * 4 + r)
					var down := im.get_pixel(1152 + x, 128 + 63 - k * 4 - r)
					sum += up.r * up.a + down.r * down.a
			got.append(sum / 1024.0)
			off += (got[k] - mine[k]) ** 2
		print("%s: %s\n  Zenith now %s\n  before     %s" % [name, got, mine, before])
		check(sqrt(off / 16.0) < 0.11, "%s fades like Zenith's edge (%.3f off on average)" % [name, sqrt(off / 16.0)])
	for name: String in ["grass", "dry-dirt", "sand"]:
		var im := Image.load_from_file(data.path_join("base/graphics/terrain/water-transitions/%s.png" % name))
		if im == null:
			check(false, "can't read the shore of " + name)
			continue
		var across: int = {"dry-dirt": 512}.get(name, 1024)  # (its sheet has 8 variants a row, the others 16)
		var shares := PackedFloat32Array()
		for row in 4:
			var sum := 0.0
			for z in range(0, 64, 2):
				for x in range(0, across, 2):
					var c := im.get_pixel(2176 + x, 1152 + row * 64 + z)
					sum += c.r * c.a
			shares.append(sum / (16.0 * across))
		var mean := (shares[0] + shares[1] + shares[2] + shares[3]) / 4.0
		print("%s: its shore lies %s of a tile into the water (N E S W rows), %.2f on average; Zenith's ground ends at %.2f, the water starts at 0.50" % [
			name, shares, mean, 0.5 - RIM])
		check(absf(mean - (0.5 - RIM)) < 0.13, "%s: its ground ends where Factorio's does (%.2f)" % [name, mean])


func _test_wiring() -> void:
	var sw := _source("res://scripts/switches.gd")
	check(sw.contains("\"--shore-line\": true,") and sw.contains("\"--ground-edges\": true,"), "both switches are known")
	check(_source("res://scripts/main.gd").contains("if Switches.value(\"--ground-edges\") == \"old\":\n\t\tVisuals.set_terrain_param(&\"soft_edges\", false)"),
		"--ground-edges=old reaches the ground")
	check(TerrainMesher.shore_fill, "the new shore is the default")
	var ter := _source("res://shaders/terrain_common.gdshaderinc")
	check(ter.contains("const int SHORE_FILL = %d;" % FILL) and TerrainMesher.SHORE_FILL == FILL, "mesh and shader agree on the mark")
	var bank := _source("res://shaders/shore_bank.gdshaderinc")
	check(bank.contains("return 0.2 * (2.0 * fbm3(w * 0.45 + 11.3) - 1.0) + 0.1 * (vnoise(w * 3.1 + 2.9) - 0.5);"), "shore_wander as here")
	check(bank.contains("smoothstep(max(min(c - 0.3, -0.2), -0.5), c - 0.1, t)"), "the bank as here")
	check(is_equal_approx(_number(bank, "SHORE_NARROW"), NARROW), "the channel as in the mesher")
	for name: String in ["terrain", "terrain_shore", "paving_border"]:
		var shader := load("res://shaders/%s.gdshader" % name) as Shader
		check(shader != null and not shader.get_shader_uniform_list().is_empty(), name + " loads")
