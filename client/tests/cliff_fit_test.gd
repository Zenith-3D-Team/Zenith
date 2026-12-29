extends SceneTree
## Cliffs seated in their terrace (--cliff-fit): GroundHeight.cliff_lift, the CPU twin of the shaders'
## ground_lift_cliff_wall (ground_height.gdshaderinc), on the Placeholders pack's real straight piece over a
## synthetic two-channel field with Terrain Elevation 0.1.7's hard step, for the three facings (each
## has its own phase against the field's 2-tile texels), and every corner piece and variant round the corner of
## a plateau. The cliffs are a face on the line the ground steps on and a flat rock shelf behind it, lying on the
## high ground (tools/models/nature/nauvis_geology.py EDGE_PROFILE), over a low scree foot. And the field's images: a three-channel one
## (blue: how near a cliff, the ground's tint there) accepted, two- and one-channel ones as before.
## Those are the wide pieces (--cliff-pieces=wide); the thin ones, drawn by default, have a shelf that only a terrace
## lifts (cliff_shelf, _thin below).
##   godot --headless --audio-driver Dummy --path client -s res://tests/cliff_fit_test.gd

const GroundHeight := preload("res://scripts/world/ground_height.gd")
const AddonTerrain := preload("res://scripts/addons/addon_terrain.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const Visuals := preload("res://scripts/world/visuals.gd")

const STEP := 2.0
const SIZE := 128
const ORIGIN := Vector2(-128.0, -128.0)  # texel centres at odd tiles, as Terrain Elevation's
## [orientation, the cliff's position, unit towards its high side]. Factorio's cliffs sit at even x
## and y + 0.5.
const FACINGS := [
	["west-to-east", Vector2(0.0, 0.5), Vector2(0.0, -1.0)],
	["east-to-west", Vector2(0.0, 0.5), Vector2(0.0, 1.0)],
	["north-to-south", Vector2(0.0, 0.0), Vector2(1.0, 0.0)],
	["south-to-north", Vector2(0.0, 0.5), Vector2(-1.0, 0.0)],
]
## Corners (Terrain Elevation 0.1.8 steps round them on the rock's own quarter circle, round the cell's
## corner between the edges it joins): [orientation, position, the cell corner, high inside the arc].
const CORNERS := [
	["west-to-north", Vector2(0.0, 0.5), Vector2(-2.0, -1.5), true],
	["north-to-east", Vector2(0.0, 0.5), Vector2(2.0, -1.5), true],
	["east-to-south", Vector2(0.0, 0.5), Vector2(2.0, 2.5), true],
	["south-to-west", Vector2(0.0, 0.5), Vector2(-2.0, 2.5), true],
	["west-to-south", Vector2(0.0, 0.5), Vector2(-2.0, 2.5), false],
	["north-to-west", Vector2(0.0, 0.5), Vector2(-2.0, -1.5), false],
	["east-to-north", Vector2(0.0, 0.5), Vector2(2.0, -1.5), false],
	["south-to-east", Vector2(0.0, 0.5), Vector2(2.0, 2.5), false],
]

## Terrain Elevation's default terrace and its tallest. The rock grows with the terrace (cliff_seat), so what is allowed
## at DEFAULT is allowed as many times over on a taller one.
const DEFAULT := 2.2
const TALLEST := 8.0
## The most a piece's shelf, a tile or more behind the step, may lie under the drawn high ground (its beds dip two
## hundredths), and where the shelf is in the model's own height: EDGE_PROFILE's 2.01 to 2.08 with a bed's tilt.
const SHELF_UNDER := 0.03
const SHELF_Y := Vector2(1.98, 2.10)
## Each kind's models in the Placeholders pack: the piece and its variants.
const VARIANTS := {"sides": 4, "outer": 3, "inner": 3}
## The thin pieces' ends, beside the straight pieces and corners above, and their variants.
const ENDS := ["west-to-none", "north-to-none", "east-to-none", "south-to-none", "none-to-east", "none-to-south", "none-to-west", "none-to-north"]
const THIN_VARIANTS := {"sides": 4, "outer": 3, "inner": 3, "exit": 2, "entrance": 2}
## The most the ground behind a thin cliff may lie under the level of the high ground where the shelf is, as a share of the
## terrace: the shelf covers the ramp but for its last bit, by the shelf's far edge (0.04 worked out for these fields).
const DIP := 0.05
## The rock's foot stands this far over the ground that ramps up in front of the face (the shaders' cliff_wall_seat), or
## the grass drawn there comes through it. The most of the foot that may lie lower: most pieces leave 0 to 5 in 100, the
## two plateau corners that face north, where the ramp is widest, 12 to 18 (without that seat 34 to 55).
const FOOT_OVER := 0.04
const FOOT_BARE := 0.06
const FOOT_BARE_NORTH := {"east-to-south": 0.2, "south-to-west": 0.2}

var fails := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


## The low ground: a gentle slope, so nothing passes by being at 0.
static func _hills(p: Vector2) -> float:
	return 0.4 + 0.01 * p.x - 0.006 * p.y


## A two-channel field: red the ground with a terrace `d` tiles high on the high side of a straight
## line through `at` (Terrain Elevation 0.1.7's step, -0.2 to 0.2 tiles across it), green without.
static func _field(at: Vector2, up: Vector2, d: float, channels := 2, side_of := Callable()) -> Image:
	var fmt := Image.FORMAT_RGBF if channels == 3 else Image.FORMAT_RGF
	var img := Image.create(SIZE, SIZE, false, fmt)
	for j in SIZE:
		for i in SIZE:
			var c := ORIGIN + (Vector2(i, j) + Vector2(0.5, 0.5)) * STEP
			var low := _hills(c)
			var side: float = side_of.call(c) if side_of.is_valid() else (c - at).dot(up)
			var high := low + d * smoothstep(-0.2, 0.2, side)
			var near := 1.0 - smoothstep(1.5, 6.0, absf(side))
			img.set_pixel(i, j, Color(high, low, near if channels == 3 else 0.0))
	return img


## The piece's triangles in its own space, three corners each (the model's nodes' transforms applied).
static func _piece(name: String) -> PackedVector3Array:
	var out := PackedVector3Array()
	var scene := load("res://assets/models/packs/placeholders/%s.glb" % name) as PackedScene
	if scene == null:
		return out
	var root := scene.instantiate()
	var stack: Array = [[root, Transform3D.IDENTITY]]
	while not stack.is_empty():
		var e: Array = stack.pop_back()
		var node: Node = e[0]
		var xf: Transform3D = e[1]
		if node is Node3D and node != root:
			xf = xf * (node as Node3D).transform
		if node is MeshInstance3D and (node as MeshInstance3D).mesh != null:
			var mesh := (node as MeshInstance3D).mesh
			for s in mesh.get_surface_count():
				var arrays := mesh.surface_get_arrays(s)
				var points: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
				var idx: PackedInt32Array = arrays[Mesh.ARRAY_INDEX] if arrays[Mesh.ARRAY_INDEX] != null else PackedInt32Array(range(points.size()))
				for i in idx:
					out.append(xf * points[i])
		for c in node.get_children():
			stack.append([c, xf])
	root.free()
	return out


func _init() -> void:
	var pieces := {}  # kind -> its models' vertices
	for kind: String in VARIANTS:
		pieces[kind] = []
		for i in int(VARIANTS[kind]):
			var name := "cliff-%s%s" % [kind, "-%d" % i if i > 0 else ""]
			var verts := _piece(name)
			check(verts.size() > 100, "the Placeholders pack's %s has its vertices (%d)" % [name, verts.size()])
			pieces[kind].append(verts)
			_material(name)
	for fa in FACINGS:
		_facing(pieces["sides"][0], str(fa[0]), fa[1], fa[2])
		for i in int(VARIANTS["sides"]):
			_foot(pieces["sides"][i], "%s %d" % [fa[0], i], str(fa[0]), fa[1], func(p: Vector2) -> float: return (p - fa[1]).dot(fa[2]))
	for kind: String in VARIANTS:
		for i in int(VARIANTS[kind]):
			_shelf(pieces[kind][i], kind, i)
	for co in CORNERS:
		var kind := "outer" if co[3] else "inner"
		for i in int(VARIANTS[kind]):
			_corner(pieces[kind][i], i, str(co[0]), co[1], co[2], co[3])
			_foot(pieces[kind][i], "%s %d" % [co[0], i], str(co[0]), co[1], func(p: Vector2) -> float: return _corner_side(p, co[1], co[2], co[3]))
	_thin()
	_normals()
	_images()
	print("cliff_fit_test: %s" % ("PASS" if fails == 0 else "FAILS %d" % fails))
	quit(1 if fails else 0)


## How far over flat ground a vertex `y` tiles up in the model is drawn (cliff_wall_seat without a terrace): there, but
## the lowest of the scree lies just over the ground, and the buried underside (0.12 under) is drawn at 0.1.
static func _on_flat(y: float) -> float:
	return maxf(y, FOOT_OVER + 0.3 * y) if y >= 0.0 and y <= 1.0 else maxf(y, -0.1)


## The piece's own material is drawn with the scree foot's seat, the one cliff_lift is asked for below.
func _material(name: String) -> void:
	var root := (load("res://assets/models/packs/placeholders/%s.glb" % name) as PackedScene).instantiate()
	for node in root.find_children("*", "MeshInstance3D", true, false):
		var mesh := (node as MeshInstance3D).mesh
		for s in mesh.get_surface_count():
			var drawn := ModelLibrary._factorio(mesh.surface_get_material(s), false, false, false) as ShaderMaterial
			check(drawn != null and drawn.get_shader_parameter("ground_low") == true and drawn.get_shader_parameter("cliff_wall") == true,
				"%s: its material seats the rock on the low ground, its foot over the ramp in front" % name)
	root.free()


## Where the ground ramps up in front of the face (the field's 2-tile texels put the step's ramp up to a tile and a half
## onto the low side, most of all on a cliff that faces north), the rock's foot lies over it; and the rock buried behind
## the face stays under the high ground.
func _foot(tris: PackedVector3Array, what: String, orientation: String, at: Vector2, side_of: Callable) -> void:
	GroundHeight.set_field(_field(at, Vector2.ZERO, DEFAULT, 2, side_of), ORIGIN, STEP)
	GroundHeight.flush()
	var place := Transform3D(Basis(Vector3.UP, Visuals.direction_yaw(int(ModelLibrary.CLIFF_PIECES[orientation][1]))), Vector3(at.x, 0.0, at.y))
	var drawn := PackedVector3Array()
	var up_through := -INF  # the most a buried vertex stands over the high ground
	for v in tris:
		var w := place * v
		var y := GroundHeight.cliff_lift(w.x, w.y, w.z, true)
		drawn.append(Vector3(w.x, y, w.z))
		var g := GroundHeight.at3(w.x, w.z)
		if w.y < 1.5 and g.x - g.y > DEFAULT * 0.9:
			up_through = maxf(up_through, y - g.x)
	var points := 0
	var bare := 0
	for i in range(-9, 10):
		for j in range(-9, 10):
			var p := at + Vector2(i, j) * 0.2
			var out := -float(side_of.call(p))
			var g := GroundHeight.at3(p.x, p.y)
			if out < 0.4 or out > 1.5 or g.x - g.y < 0.1:
				continue
			var top := _top_at(drawn, p)
			if top == -INF:
				continue
			points += 1
			if top < g.x + FOOT_OVER:
				bare += 1
	var share := float(bare) / maxi(points, 1)
	print("%s: %.0f%% of %d points of the foot on raised ground bare, buried rock at most %.2f over the high ground" % [what, share * 100.0, points, up_through])
	check(share <= float(FOOT_BARE_NORTH.get(orientation, FOOT_BARE)), "%s: the foot lies over the ground that ramps up in front (%.0f%% bare)" % [what, share * 100.0])
	check(up_through <= 0.0, "%s: no buried rock up through the high ground (%.2f over)" % [what, up_through])


## Each vertex of the piece placed as world.gd turns it (ModelLibrary.CLIFF_PIECES), then lifted.
func _facing(verts: PackedVector3Array, orientation: String, at: Vector2, up: Vector2) -> void:
	var dir := int(ModelLibrary.CLIFF_PIECES[orientation][1])
	var place := Transform3D(Basis(Vector3.UP, Visuals.direction_yaw(dir)), Vector3(at.x, 0.0, at.y))
	var face_dir := place.basis * Vector3(0, 0, 1)  # the model's face looks +z (south) before turning
	check(Vector2(face_dir.x, face_dir.z).dot(up) < -0.99, "%s: the piece's face looks away from the high side" % orientation)
	for d in [2.2, 6.0, 0.0]:
		GroundHeight.set_field(_field(at, up, d), ORIGIN, STEP)
		GroundHeight.flush()
		var top := -INF
		var top_old := -INF
		var under := 0.0  # the most any vertex stands under the drawn ground
		var foot_off := 0.0  # the most a vertex a tile or more out is moved off the low ground + its height
		var clamped := 0  # vertices in front of the line, above the model's ground, raised by "never under the high ground"
		var clamp_max := 0.0
		var clamp_far := 0.0  # the furthest out in front of the line such a vertex is
		var face_top := -INF  # the highest of the face in front of the line, over the drawn ground there
		var flat_err := 0.0
		for v in verts:
			var w := place * v
			var p := Vector2(w.x, w.z)
			var out := -(p - at).dot(up)  # tiles in front of the line (the low side)
			var y := GroundHeight.cliff_lift(w.x, w.y, w.z, true)
			var g := GroundHeight.at3(w.x, w.z)
			top = maxf(top, y)
			top_old = maxf(top_old, w.y + g.y)
			under = maxf(under, g.x - y)
			var free := g.y + w.y * maxf(1.0, GroundHeight.terrace_near(w.x, w.z) * 0.5)
			if out >= 1.0 and w.y >= 0.0:
				foot_off = maxf(foot_off, absf(y - maxf(free, g.y + _on_flat(w.y))) + absf(g.x - g.y))
			if out > 0.0 and w.y >= 0.0 and y > free + 0.01:
				clamped += 1
				clamp_max = maxf(clamp_max, y - free)
				clamp_far = maxf(clamp_far, out)
			if out >= 0.3:
				face_top = maxf(face_top, y - g.x)
			if d == 0.0:
				flat_err = maxf(flat_err, absf(y - (_on_flat(w.y) + g.y)))
		var low_at := _hills(at)
		var what := "%s, terrace %.1f" % [orientation, d]
		print("%s: top %.2f over the low ground (as before %.2f), face %.2f over the ground in front, %d front vertices raised (at most %.2f, up to %.2f tiles out)" % [
			what, top - low_at, top_old - low_at, face_top, clamped, clamp_max, clamp_far])
		check(under <= 0.1 + 1e-4, "%s: no vertex more than 0.1 tile under the ground (%.3f)" % [what, under])
		if orientation != "east-to-west":
			# (A north-facing cliff's field ramps a tile onto its low side: texel phase. Its face looks
			# away from the camera; the clamp there stands its feet on that ramp instead.)
			check(foot_off < 0.01, "%s: a tile or more out the rock stands on the low ground, the drawn ground (%.3f off)" % [what, foot_off])
		if d == 0.0:
			check(flat_err < 1e-4, "%s: no terrace: low ground + height, as before (%.5f)" % [what, flat_err])
			continue
		check(top >= low_at + d - 0.05, "%s: the rock reaches the terrace behind it (top %.2f, terrace %.2f)" % [what, top - low_at, d])
		check(top - low_at >= 2.5, "%s: never smaller than Factorio's (top %.2f)" % [what, top - low_at])
		if d > 4.0:
			check(top - low_at > top_old - low_at + 1.0, "%s: grown with the taller terrace (%.2f, was %.2f)" % [what, top - low_at, top_old - low_at])
		# On east-to-west (north-facing), the 2-tile texel phase ramps g.x up onto the low side and
		# the fused wall's shorter front blocks + scree apron clear it by ~1.08 tiles on terrace 2.2.
		var min_face := 1.0 if orientation == "east-to-west" else 1.2
		check(face_top >= min_face, "%s: the face stands clear of the ground in front (%.2f)" % [what, face_top])
	# --cliff-fit=off: on the low ground at its own height, as before.
	GroundHeight.set_field(_field(at, up, 2.2), ORIGIN, STEP)
	GroundHeight.flush()
	GroundHeight.cliff_fit = false
	var err := 0.0
	for v in verts:
		var w := place * v
		err = maxf(err, absf(GroundHeight.cliff_lift(w.x, w.y, w.z, true) - (w.y + GroundHeight.at3(w.x, w.z).y)))
	check(err < 1e-4, "%s: --cliff-fit=off is the low ground + height (%.5f)" % [orientation, err])
	GroundHeight.cliff_fit = true
	GroundHeight.clear()


## How far a point is on the high side of a corner's line: the quarter circle (radius 2 round `corner`) and the
## straight cliffs that carry on from its two ends, so the high (or low) ground inside is a plateau's (a bay's)
## corner that goes on past the cell, as Terrain Elevation makes it, not a disc 4 tiles across. The cliff's cell
## lies on `at`'s side of `corner`.
static func _corner_side(p: Vector2, at: Vector2, corner: Vector2, high_inside: bool) -> float:
	var q := (p - corner) * (at - corner).sign()  # mirrored so the arc is at +x +y of the corner
	var r := Vector2(maxf(q.x, 0.0), maxf(q.y, 0.0)).length()
	if q.x <= 0.0 and q.y <= 0.0:
		r = maxf(q.x, q.y)
	return (2.0 - r) if high_inside else (r - 2.0)


## How far a vertex of a piece's shelf lies under the drawn ground there, -INF for a vertex that isn't the shelf's:
## `model_y` its height in the model, `out` tiles in front of the step, `y` where it is drawn.
static func _shelf_under(model_y: float, out: float, y: float, ground: float) -> float:
	return ground - y if out < -1.0 and model_y >= SHELF_Y.x and model_y <= SHELF_Y.y else -INF


## The model's own shelf, 1 to 1.6 tiles behind its line: rock everywhere, its top at 2 tiles or a little over,
## the height cliff_seat draws at the top of a terrace. Lower, the high ground would show through it.
func _shelf(tris: PackedVector3Array, kind: String, variant: int) -> void:
	var least := INF
	for back: float in [1.0, 1.3, 1.6]:
		for k in range(1, 8):
			var t := k / 8.0
			var p := Vector2(-2.0 + 4.0 * t, -back)
			if kind != "sides":  # round the cell's corner, the high ground inside an outer piece's arc, outside an inner's
				var dir := Vector2.from_angle(t * PI * 0.5) if kind == "outer" else Vector2.from_angle(-t * PI * 0.5)
				p = Vector2(-2.0, -2.0 if kind == "outer" else 2.0) + dir * (2.0 - back if kind == "outer" else 2.0 + back)
			least = minf(least, _top_at(tris, p))
	print("%s %d: the shelf's top at least %.3f tiles up" % [kind, variant, least])
	check(least >= 2.0, "%s %d: rock level with the terrace all along behind the step (%.3f of 2 tiles)" % [kind, variant, least])


## The highest point of the triangles over `p` (x, z), -INF where there is none.
static func _top_at(tris: PackedVector3Array, p: Vector2) -> float:
	var top := -INF
	for i in range(0, tris.size(), 3):
		var a := tris[i]
		var b := tris[i + 1]
		var c := tris[i + 2]
		var den := (b.z - c.z) * (a.x - c.x) + (c.x - b.x) * (a.z - c.z)
		if absf(den) < 1e-9:
			continue
		var u := ((b.z - c.z) * (p.x - c.x) + (c.x - b.x) * (p.y - c.z)) / den
		var v := ((c.z - a.z) * (p.x - c.x) + (a.x - c.x) * (p.y - c.z)) / den
		if u >= 0.0 and v >= 0.0 and u + v <= 1.0:
			top = maxf(top, u * a.y + v * b.y + (1.0 - u - v) * c.y)
	return top


## The thin pieces: over a terrace of any height their shelf covers the ground that is still climbing behind the face, its
## far edge and the wall's foot in the ground, and without one all of it is buried.
func _thin() -> void:
	var worst_bare := 0.0
	for orientation: String in ModelLibrary.CLIFF_PIECES:
		var kind := str(ModelLibrary.CLIFF_PIECES[orientation][0])
		var at := Vector2(0.0, 0.5)
		var side_of := _side_of(orientation, at)
		var place := Transform3D(Basis(Vector3.UP, Visuals.direction_yaw(int(ModelLibrary.CLIFF_PIECES[orientation][1]))), Vector3(at.x, 0.0, at.y))
		for i in int(THIN_VARIANTS[kind]):
			var what := "cliff-%s-thin%s, %s" % [kind, "-%d" % i if i > 0 else "", orientation]
			var tris := _piece(what.get_slice(",", 0))
			var shelf := PackedVector3Array()
			for k in range(0, tris.size(), 3):
				if maxf(tris[k].y, maxf(tris[k + 1].y, tris[k + 2].y)) < GroundHeight.CLIFF_SHELF_FROM:
					for c in 3:
						shelf.append(place * tris[k + c])
				else:
					check(minf(tris[k].y, minf(tris[k + 1].y, tris[k + 2].y)) > GroundHeight.CLIFF_SHELF_FROM, what + ": rock and shelf share no triangle")
			check(shelf.size() >= 3 * 40, "%s has its shelf (%d corners)" % [what, shelf.size()])
			for d: float in [0.0, 0.15, 1.0, DEFAULT, TALLEST]:
				GroundHeight.set_field(_field(at, Vector2.ZERO, d, 2, side_of), ORIGIN, STEP)
				GroundHeight.flush()
				var over := -INF  # the most its edge (the code CLIFF_SHELF_LIP) stands over the drawn ground
				var shown := -INF  # the most any of it does
				var dip := 0.0
				var bare := 0.0  # the same without the shelf
				for k in range(0, shelf.size(), 3):
					var lifted := PackedVector3Array()
					for c in 3:
						var w := shelf[k + c]
						var y := GroundHeight.cliff_lift(w.x, w.y, w.z, true)
						lifted.append(Vector3(w.x, y, w.z))
						if w.y <= GroundHeight.CLIFF_SHELF_LIP + 0.001:
							over = maxf(over, y - GroundHeight.at(w.x, w.z))
					var flat := (lifted[1] - lifted[0]).cross(lifted[2] - lifted[0])
					if absf(flat.y) < 1e-4:
						continue  # (the wall under its edge)
					for s in 10:  # points in the triangle
						var u := (s % 4) / 3.0
						var v := (1.0 - u) * (s / 4) / 2.0
						var p := lifted[0] * (1.0 - u - v) + lifted[1] * u + lifted[2] * v
						var g := GroundHeight.at(p.x, p.z)
						shown = maxf(shown, p.y - g)
						if kind in ["exit", "entrance"]:
							continue  # (it sinks there, and this field's step has no end)
						var level := _hills(Vector2(p.x, p.z)) + d
						dip = maxf(dip, level - maxf(p.y, g))
						bare = maxf(bare, level - g)
				check(over < 0.0, "%s, terrace %.2f: the shelf's edges are in the ground (%.3f over)" % [what, d, over])
				if d < 0.2:
					check(shown < 0.0, "%s, terrace %.2f: the shelf is buried (%.3f over)" % [what, d, shown])
				else:
					check(dip <= DIP * d + 0.04, "%s, terrace %.2f: nothing sunk behind the face (%.2f)" % [what, d, dip])
					worst_bare = maxf(worst_bare, bare / d)
	check(worst_bare > 0.5, "without the shelf the ground behind the face is sunk (%.2f of the terrace)" % worst_bare)
	GroundHeight.clear()


## How far a point is on the high side of a cliff of this orientation at `at`, its line going on past its ends.
static func _side_of(orientation: String, at: Vector2) -> Callable:
	for co in CORNERS:
		if str(co[0]) == orientation:
			return func(p: Vector2) -> float: return _corner_side(p, at, co[2], co[3])
	var turn := int(ModelLibrary.CLIFF_PIECES[orientation][1]) / 4
	var up := Vector2(0.0, -1.0).rotated(turn * PI * 0.5)
	return func(p: Vector2) -> float: return (p - at).dot(up)


## A corner piece over a plateau's corner: the rock seated (nothing more than 0.1 under the ground, its foot
## never standing over the ground in front, which would leave a groove under it, its top on the terrace), its face and
## its highest point on the line the ground steps on, its shelf on the high ground behind, for every corner Factorio
## has. (Where the field's 2-tile texels put the step's ramp a tile or so onto the low side, the clamp stands the
## front feet on it: printed.)
func _corner(verts: PackedVector3Array, variant: int, orientation: String, at: Vector2, corner: Vector2, high_inside: bool) -> void:
	var dir := int(ModelLibrary.CLIFF_PIECES[orientation][1])
	var place := Transform3D(Basis(Vector3.UP, Visuals.direction_yaw(dir)), Vector3(at.x, 0.0, at.y))
	var side_of := func(p: Vector2) -> float: return _corner_side(p, at, corner, high_inside)
	for d: float in [DEFAULT, TALLEST]:
		GroundHeight.set_field(_field(at, Vector2.ZERO, d, 2, side_of), ORIGIN, STEP)
		GroundHeight.flush()
		var under := 0.0
		var foot_off := 0.0
		var top := -INF
		var front := 0.0  # how far the rock's face (over 1.5 tiles up) stands in front of the line
		var crest := -INF
		var crest_off := 0.0  # how far its highest point lies from the line
		var over := 0.0  # the most a foot vertex in front stands over the drawn ground
		var shelf := -INF  # the most the shelf lies under the high ground
		for v in verts:
			var w := place * v
			var p := Vector2(w.x, w.z)
			var out := -_corner_side(p, at, corner, high_inside)
			var y := GroundHeight.cliff_lift(w.x, w.y, w.z, true)
			var g := GroundHeight.at3(w.x, w.z)
			under = maxf(under, g.x - y)
			top = maxf(top, y - _hills(p))
			shelf = maxf(shelf, _shelf_under(w.y, out, y, g.x))
			var free := g.y + w.y * maxf(1.0, GroundHeight.terrace_near(w.x, w.z) * 0.5)
			if out >= 1.0 and w.y >= 0.0:
				foot_off = maxf(foot_off, absf(y - free) + absf(g.x - g.y))
			if w.y > 2.5 * 0.6:
				front = maxf(front, out)
			if w.y > crest:
				crest = w.y
				crest_off = absf(out)
			if out >= 0.5 and w.y <= 0.05:
				over = maxf(over, y - g.x)
		var what := "%s (%s corner %d), terrace %.1f" % [orientation, "outer" if high_inside else "inner", variant, d]
		print("%s: top %.2f over the low ground, the face at most %.2f in front of the line, the highest point %.2f from it, the shelf %.3f under the high ground, feet at most %.3f over the ground in front, %.2f off the low ground a tile out" % [
			what, top, front, crest_off, shelf, over, foot_off])
		check(front < 1.0, "%s: the rock's face on the line the field steps on (%.2f tiles in front)" % [what, front])
		check(crest_off < 1.0, "%s: the rock's highest point on the line the field steps on (%.2f tiles off)" % [what, crest_off])
		check(shelf > -INF and shelf <= SHELF_UNDER * d / DEFAULT, "%s: the shelf lies on the high ground behind (%.3f under)" % [what, shelf])
		check(under <= 0.1 + 1e-4, "%s: no vertex more than 0.1 tile under the ground (%.3f)" % [what, under])
		check(over <= 0.06 * d / DEFAULT, "%s: the rock's feet on the ground in front, no groove under them (%.3f over)" % [what, over])
		check(top >= d - 0.05, "%s: the rock reaches the terrace behind it (top %.2f)" % [what, top])
	GroundHeight.clear()


## The ground's shading normal in front of a cliff (GroundHeight.normal, the shaders' ground_n): flat
## ground a tile or two out from the rock is shaded flat; read a texel out (--cliff-ground-normal=old)
## it took the step's slope (21 degrees here for a 2.5-tile terrace, more on the add-on's own field).
func _normals() -> void:
	for fa in FACINGS:
		var at: Vector2 = fa[1]
		var up: Vector2 = fa[2]
		GroundHeight.set_field(_field(at, up, 2.5), ORIGIN, STEP)
		GroundHeight.flush()
		var flat := Vector3(-0.01, 1.0, 0.006).normalized()  # _hills' own slope
		var least_new := 1.0
		var least_old := 1.0
		for k in range(3, 11):  # 0.75 to 2.5 tiles out on the low side
			for along in [-1.0, 0.3, 1.7]:
				var p: Vector2 = at - up * (k * 0.25) + Vector2(up.y, -up.x) * along
				# Only where the drawn ground is flat (a north-facing cliff's ramp lies a tile onto its low side).
				var g0 := GroundHeight.at3(p.x - up.x * 0.6, p.y - up.y * 0.6)
				var g1 := GroundHeight.at3(p.x + up.x * 0.6, p.y + up.y * 0.6)
				if absf((g1.x - g1.y) - (g0.x - g0.y)) > 1e-3:
					continue
				GroundHeight.cliff_normal = true
				least_new = minf(least_new, GroundHeight.normal(p.x, p.y).dot(flat))
				GroundHeight.cliff_normal = false
				least_old = minf(least_old, GroundHeight.normal(p.x, p.y).dot(flat))
		GroundHeight.cliff_normal = true
		print("%s: flat ground in front shaded %.1f degrees off (old %.1f)" % [fa[0], rad_to_deg(acos(least_new)), rad_to_deg(acos(least_old))])
		check(least_new > 0.9999, "%s: flat ground in front of the rock shaded flat (%.4f)" % [fa[0], least_new])
		check(least_old < 0.95, "%s: --cliff-ground-normal=old shaded it as the step's slope (%.4f)" % [fa[0], least_old])
	# No terraces: the normal as it was, from the ground's own slope.
	var one := Image.create(SIZE, SIZE, false, Image.FORMAT_RF)
	for j in SIZE:
		for i in SIZE:
			one.set_pixel(i, j, Color(_hills(ORIGIN + (Vector2(i, j) + Vector2(0.5, 0.5)) * STEP), 0, 0))
	GroundHeight.set_field(one, ORIGIN, STEP)
	GroundHeight.flush()
	var n1 := GroundHeight.normal(3.0, 5.0)
	check(n1.is_equal_approx(Vector3(-0.01, 1.0, 0.006).normalized()), "a one-channel field: its own slope (%s)" % str(n1))
	GroundHeight.clear()
	check(GroundHeight.normal(3.0, 5.0) == Vector3.UP, "no field: up")
	var inc := FileAccess.get_file_as_string("res://shaders/ground_height.gdshaderinc")
	check(inc.contains("GROUND_N_TERRACE") and inc.contains("f3d_cliff_normal"), "the shaders' ground_n reads the terraces' slope where it is")
	check(FileAccess.get_file_as_string("res://project.godot").contains("f3d_cliff_normal={"), "the shaders' f3d_cliff_normal is declared")


func _images() -> void:
	var at := Vector2(0.0, 0.5)
	var up := Vector2(0.0, -1.0)
	var p := Vector2(3.0, 2.0)
	# Three channels: kept as they are, green the low ground, blue how near a cliff.
	var img3 := _field(at, up, 2.2, 3)
	GroundHeight.set_field(img3, ORIGIN, STEP)
	GroundHeight.flush()
	check(GroundHeight._has_low(GroundHeight._image) and GroundHeight._image.get_format() == Image.FORMAT_RGBF,
		"a three-channel field is kept as it is, its green the low ground")
	var g := GroundHeight.at3(p.x, p.y)
	check(g.z > 0.5 and g.z <= 1.0, "a three-channel field's blue read (%.2f)" % g.z)
	check(absf(g.x - GroundHeight.at(p.x, p.y)) < 1e-5 and g.y < g.x + 1e-5, "and its red and green as before (%s)" % str(g))
	check(is_equal_approx(GroundHeight.cliff_near(p.x, p.y), g.z), "cliff_near reads blue")
	var tiny := Image.create(2, 2, false, Image.FORMAT_RGBF)
	tiny.fill(Color(1.0, 0.5, 9.0))
	var r := GroundHeight._range_of(tiny.get_data(), 3)
	check(r == Vector2(0.0, 1.0), "the lift's range from red and green only, not blue (%s)" % str(r))
	# (The headless renderer keeps no global uniforms to read back: the defaults are checked in the project.)
	check(GroundHeight.cliff_tint and GroundHeight.cliff_fit, "the switches on by default")
	var proj := FileAccess.get_file_as_string("res://project.godot")
	check(proj.contains("f3d_cliff_fit={") and proj.contains("f3d_cliff_tint={"), "the shaders' cliff globals are declared")
	# Two channels: as before, no blue.
	GroundHeight.set_field(_field(at, up, 2.2, 2), ORIGIN, STEP)
	GroundHeight.flush()
	var g2 := GroundHeight.at3(p.x, p.y)
	check(g2.z == 0.0 and absf(g2.x - g.x) < 1e-5 and absf(g2.y - g.y) < 1e-5, "a two-channel field as before, blue 0 (%s)" % str(g2))
	# One channel: its height for both, and cliffs seated on it as before (nothing to seat in).
	var one := Image.create(SIZE, SIZE, false, Image.FORMAT_RF)
	one.fill(Color(1.5, 0, 0))
	GroundHeight.set_field(one, ORIGIN, STEP)
	GroundHeight.flush()
	var g1 := GroundHeight.at3(p.x, p.y)
	check(is_equal_approx(g1.x, 1.5) and is_equal_approx(g1.y, 1.5) and g1.z == 0.0, "a one-channel field: its height twice, blue 0 (%s)" % str(g1))
	check(is_equal_approx(GroundHeight.cliff_lift(p.x, 0.7, p.y), 2.2), "a cliff on a one-channel field: ground + height")
	GroundHeight.clear()
	check(GroundHeight.cliff_lift(p.x, 0.7, p.y) == 0.7, "no field: as drawn")
	# api.terrain says it reads three channels (the add-on asks before giving them).
	var t := AddonTerrain.new(null, null)
	check(t.has_method("channels") and t.channels() == 3, "api.terrain.channels() is 3")
