extends RefCounted
## The stumps felled trees leave (Factorio's `tree-01-stump` ...): no pack has a model for them, so each kind is made
## here, a sawn trunk on spreading roots, by its picture's measures: how wide the cut and the foot are and how high
## it stands (tiles, the mean of its pictures at their scale of 0.5), the cut wood's colour and the bark's.
## Named "stump:<corpse prototype>" among the corpses creatures.gd draws.

const PREFIX := "stump:"
const SIDES := 12
## kind -> [cut's width, foot's width, height, cut's colour, bark's colour]
const KINDS := {
	"tree-01-stump": [0.54, 0.91, 0.56, Color8(139, 80, 48), Color8(30, 22, 16)],
	"tree-02-stump": [0.65, 1.12, 0.69, Color8(116, 90, 59), Color8(36, 26, 18)],
	"tree-03-stump": [0.80, 1.10, 0.42, Color8(146, 106, 81), Color8(64, 41, 24)],
	"tree-04-stump": [0.89, 1.35, 0.70, Color8(170, 122, 77), Color8(50, 34, 19)],
	"tree-05-stump": [0.49, 0.92, 0.68, Color8(152, 106, 47), Color8(51, 35, 21)],
	"tree-06-stump": [0.81, 1.62, 0.93, Color8(141, 112, 77), Color8(55, 36, 20)],
	"tree-07-stump": [0.77, 1.22, 0.69, Color8(166, 116, 67), Color8(51, 36, 19)],
	"tree-08-stump": [0.59, 0.90, 0.56, Color8(151, 122, 91), Color8(49, 37, 23)],
	"tree-09-stump": [1.75, 2.09, 0.36, Color8(125, 94, 56), Color8(62, 45, 24)],
	# Vulcanus's burnt ones, all black (the ash round them in the pictures isn't drawn).
	"ashland-lichen-tree-stump": [0.50, 0.62, 0.50, Color8(38, 34, 32), Color8(20, 18, 17)],
}
const ANY := "tree-05-stump"  # another mod's or planet's

const PlainLit := preload("res://scripts/world/plain_lit.gd")

static var _meshes := {}
static var _material: ShaderMaterial


static func is_stump(model: String) -> bool:
	return model.begins_with(PREFIX)


static func mesh(model: String) -> ArrayMesh:
	var kind := model.trim_prefix(PREFIX)
	if not KINDS.has(kind):
		kind = ANY
	if not _meshes.has(kind):
		_meshes[kind] = _make(kind)
	return _meshes[kind]


static func _make(kind: String) -> ArrayMesh:
	var k: Array = KINDS[kind]
	var cut := float(k[0]) * 0.5
	var foot := float(k[1]) * 0.5
	var high := float(k[2])
	var wood: Color = (k[3] as Color).srgb_to_linear()
	var bark: Color = (k[4] as Color).srgb_to_linear()
	var rng := RandomNumberGenerator.new()
	rng.seed = hash(kind)
	# Rings from the ground up: [height, radius, how far every other side is drawn in (the roots)].
	var rings := [[-0.03, foot, 0.42], [high * 0.16, lerpf(cut, foot, 0.45), 0.24], [high * 0.45, cut * 1.06, 0.08], [high, cut, 0.03]]
	var points: Array[PackedVector3Array] = []
	var tilt := Vector3(rng.randf_range(-0.12, 0.12), 0.0, rng.randf_range(-0.12, 0.12))
	for ring: Array in rings:
		var row := PackedVector3Array()
		for i in SIDES:
			var a := TAU * i / SIDES
			var r := float(ring[1]) * (1.0 - (float(ring[2]) if i % 2 == 1 else 0.0)) * rng.randf_range(0.94, 1.04)
			var p := Vector3(cos(a) * r, float(ring[0]), sin(a) * r)
			if ring == rings[-1]:
				p.y += p.dot(tilt)  # the saw's cut, never quite level
			row.append(p)
		points.append(row)
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	for y in rings.size() - 1:
		var shade := lerpf(0.75, 1.25, float(y) / (rings.size() - 1))
		for i in SIDES:
			var j := (i + 1) % SIDES
			var quad := [points[y][i], points[y + 1][i], points[y + 1][j], points[y][i], points[y + 1][j], points[y][j]]
			_face(st, quad.slice(0, 3), Color(bark.r * shade, bark.g * shade, bark.b * shade))
			_face(st, quad.slice(3, 6), Color(bark.r * shade, bark.g * shade, bark.b * shade))
	# The cut: a darker rim of bark, then wood, a little darker again at the heart.
	var top := points[-1]
	var middle := Vector3(0.0, high, 0.0)
	for i in SIDES:
		var j := (i + 1) % SIDES
		var a := top[i].lerp(middle, 0.14)
		var b := top[j].lerp(middle, 0.14)
		_face(st, [top[i], a, b], bark * 1.6)
		_face(st, [top[i], b, top[j]], bark * 1.6)
		var c := a.lerp(middle, 0.6)
		var d := b.lerp(middle, 0.6)
		_face(st, [a, c, d], wood)
		_face(st, [a, d, b], wood)
		_face(st, [c, middle, d], wood * 0.82)
	var out := st.commit()
	if _material == null:
		_material = PlainLit.make(Color.WHITE, 0.95)
	out.surface_set_material(0, _material)
	return out


## A triangle given anticlockwise as seen from outside (Godot's front faces are clockwise).
static func _face(st: SurfaceTool, tri: Array, colour: Color) -> void:
	var normal := ((tri[1] as Vector3) - (tri[0] as Vector3)).cross((tri[2] as Vector3) - (tri[0] as Vector3)).normalized()
	for p: Vector3 in [tri[0], tri[2], tri[1]]:
		st.set_color(Color(colour.r, colour.g, colour.b))
		st.set_normal(normal)
		st.add_vertex(p)
