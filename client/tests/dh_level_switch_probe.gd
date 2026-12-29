extends SceneTree
## How far the ground moves when a Distant Horizon section changes its level (far-view plan: measure before building
## any morph; the goal is under 0.05 tile). A section lifts its vertices, a cell apart, by the far height texture, and
## the ground between them runs straight; with a cell twice as wide it runs straight over more of the hill. This
## samples that difference for each pair of cell sizes, two ways: every level reading the texture as it is, and each
## level reading the mip that fits its cell (the plan's proposal). The hills are Zenith's own maths
## (TerrainFieldNative.hills) at the far layer's 8 tiles a texel, with Terrain Elevation's default hills.
## Taken as bilinear inside a cell (the mesh's two triangles differ from that by a little); a flat face merged over
## several cells lifts only at its own corners and would move more than is counted here.
## Needs the native library. Run from the client folder:
##   godot --headless --audio-driver Dummy --path client -s res://tests/dh_level_switch_probe.gd

const NativeLibrary := preload("res://scripts/native_library.gd")

const STEP := 8.0  # tiles a texel of the far texture
const SIZE := 256  # texels a side
const ORIGIN := Vector2(-1024.0, -1024.0)
const SPAN := 768.0  # tiles either side of 0 sampled
const EVERY := 4.0  # tiles between samples
const GOAL := 0.05

var fails := 0


func check(ok: bool, what: String) -> void:
	print(("ok   " if ok else "FAIL ") + what)
	if not ok:
		fails += 1


func _initialize() -> void:
	_sampler_test()
	_measure()
	print("dh_level_switch_probe: %s" % ("PASS" if fails == 0 else "FAILS %d" % fails))
	quit(1 if fails else 0)


## The texture and its mips: [[heights, side, tiles a texel], ...], each mip the 2 x 2 averages of the one before.
static func mips(heights: PackedFloat32Array, side: int, step: float, levels: int) -> Array:
	var out: Array = [[heights, side, step]]
	for _l in levels:
		var from: PackedFloat32Array = out[-1][0]
		var n: int = out[-1][1]
		var half := n >> 1
		var to := PackedFloat32Array()
		to.resize(half * half)
		for j in half:
			for i in half:
				var at := j * 2 * n + i * 2
				to[j * half + i] = (from[at] + from[at + 1] + from[at + n] + from[at + n + 1]) * 0.25
		out.append([to, half, float(out[-1][2]) * 2.0])
	return out


## Bilinear between texel centres, the outermost held: as the shaders read the fields.
static func texel(mip: Array, p: Vector2) -> float:
	var h: PackedFloat32Array = mip[0]
	var n: int = mip[1]
	var g := (p - ORIGIN) / float(mip[2]) - Vector2(0.5, 0.5)
	g = g.clamp(Vector2.ZERO, Vector2(n - 1, n - 1))
	var i := mini(int(g.x), n - 2)
	var j := mini(int(g.y), n - 2)
	var f := g - Vector2(i, j)
	var at := j * n + i
	return lerpf(lerpf(h[at], h[at + 1], f.x), lerpf(h[at + n], h[at + n + 1], f.x), f.y)


## The ground a level of `cell`-tile cells draws at `p`: its corners read from `mip`, straight between them.
static func surface(mip: Array, cell: float, p: Vector2) -> float:
	var a := (p / cell).floor() * cell
	var f := (p - a) / cell
	var top := lerpf(texel(mip, a), texel(mip, a + Vector2(cell, 0.0)), f.x)
	var bottom := lerpf(texel(mip, a + Vector2(0.0, cell)), texel(mip, a + Vector2(cell, cell)), f.x)
	return lerpf(top, bottom, f.y)


## The mip whose texel is no wider than the cell.
static func mip_for(chain: Array, cell: float) -> Array:
	var level := clampi(int(floor(log(cell / float(chain[0][2])) / log(2.0) + 0.001)), 0, chain.size() - 1)
	return chain[level]


## [the most, the 99th in a hundred] of the ground's move between cells `fine` and twice as wide.
static func jumps(chain: Array, fine: float, by_mip: bool) -> Vector2:
	var near: Array = mip_for(chain, fine) if by_mip else chain[0]
	var far: Array = mip_for(chain, fine * 2.0) if by_mip else chain[0]
	var all := PackedFloat32Array()
	var y := -SPAN + 1.0
	while y < SPAN:
		var x := -SPAN + 1.0
		while x < SPAN:
			var p := Vector2(x, y)
			all.append(absf(surface(near, fine, p) - surface(far, fine * 2.0, p)))
			x += EVERY
		y += EVERY
	all.sort()
	return Vector2(all[-1], all[int(all.size() * 0.99)])


func _sampler_test() -> void:
	var plane := PackedFloat32Array()
	plane.resize(SIZE * SIZE)
	for j in SIZE:
		for i in SIZE:
			plane[j * SIZE + i] = 0.01 * (ORIGIN.x + (i + 0.5) * STEP)
	var chain := mips(plane, SIZE, STEP, 2)
	check(is_equal_approx(texel(chain[0], Vector2(100.0, 20.0)), 1.0), "the texture read between texel centres")
	check(is_equal_approx(texel(chain[1], Vector2(100.0, 20.0)), 1.0), "a mip of a plane: the same plane")
	check(jumps(chain, 8.0, false).x < 0.001 and jumps(chain, 16.0, true).x < 0.001, "a plane: no level switch moves it")
	check(mip_for(chain, 4.0) == chain[0] and mip_for(chain, 16.0) == chain[1] and mip_for(chain, 64.0) == chain[2],
		"the mip for a cell: none wider than it, the last one past the chain")


func _measure() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_exists(&"TerrainFieldNative"):
		print("skip the measurement (no native library)")
		return
	var native: Object = ClassDB.instantiate(&"TerrainFieldNative")
	for seed_value in [7, 1234, 99991]:
		var heights := PackedFloat32Array()
		heights.resize(SIZE * SIZE)
		heights = native.call(&"hills", heights, SIZE, ORIGIN, STEP, seed_value, 6.0, 192.0, 0.0, 0, SIZE, 0, SIZE)
		var chain := mips(heights, SIZE, STEP, 2)
		for fine: float in [4.0, 8.0, 16.0]:
			var plain := jumps(chain, fine, false)
			var mipped := jumps(chain, fine, true)
			print("     seed %d, cells %d -> %d: no mip max %.3f p99 %.3f; mip by cell max %.3f p99 %.3f%s" % [
				seed_value, int(fine), int(fine * 2.0), plain.x, plain.y, mipped.x, mipped.y,
				"" if minf(plain.x, mipped.x) < GOAL else "  (over the %.2f goal)" % GOAL])
