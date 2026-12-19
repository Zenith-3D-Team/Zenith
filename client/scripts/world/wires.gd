extends Node3D
## Wires between electric poles (and circuit wires between anything), drawn like Factorio's:
## thin copper lines sagging between the poles' insulators, red and green circuit wires beside
## them. Entity records list the unit numbers at the other ends in `extra.w` (copper), `r` and
## `g`; a wire may be listed by one end only. Each chunk gets one mesh holding the wires that
## start in it, rebuilt when the world redraws that chunk or a neighbour (the other end may be
## next door).

const WorldMirror := preload("res://scripts/world/world.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")
const Visuals := preload("res://scripts/world/visuals.gd")
const FrameBudget := preload("res://scripts/world/frame_budget.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const ViewPriority := preload("res://scripts/world/view_priority.gd")
const Wire := preload("res://scripts/util/wire.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

static var _nat: Object = _init_nat()


static func _init_nat() -> Object:
	if not ClassDB.class_exists(&"WiresNative"):
		NativeLibrary.ensure()
	return ClassDB.instantiate(&"WiresNative") if ClassDB.class_exists(&"WiresNative") else null


static func _native() -> Object:
	if _nat == null and ClassDB.class_exists(&"WiresNative"):
		_nat = ClassDB.instantiate(&"WiresNative")
	return _nat

const KINDS := ["w", "r", "g"]
const KIND_IDS := {"w": 0, "r": 1, "g": 2}
## Factorio's wire sprites: copper is a warm orange-brown, circuit wires plain red and green.
const COLORS := {"w": Color(0.72, 0.4, 0.12), "r": Color(0.78, 0.1, 0.06), "g": Color(0.12, 0.62, 0.12)}
const RADIUS := {"w": 0.022, "r": 0.016, "g": 0.016}
const SEGMENTS := 12
## The middle of a span hangs this much of its length below the straight line (a 7.5-tile span
## of small poles sags about 0.35 tiles, as in Factorio).
const SAG_PER_TILE := 0.045
const REBUILDS_PER_FRAME := 4

## Where wires attach, in tiles from the pole's position (x east, y up, z south), for poles
## facing north: Factorio's `connection_points[1].wire`, in pixels on the sprite, with heights
## turned from the sprite's foreshortened view into 3D (x sqrt 2, which puts the small pole's
## insulators on its model's crossarm).
const POLE_POINTS := {
	# The tops of the insulators on Wube's pole model (tools/models/wube_recipes.py).
	"small-electric-pole": {"w": Vector3(0.02, 3.98, -0.18), "r": Vector3(0.46, 3.98, -0.18), "g": Vector3(-0.38, 3.98, -0.18)},
	# The middles of the insulators on these models (tools/models/electric.py `wire_*`): Factorio's
	# points seen through the sprite's camera (48 degrees down, the sprite's anchor height),
	# height = anchor + up / cos 48 degrees, which is where the sprites draw the insulators.
	"medium-electric-pole": {"w": Vector3(0.234, 4.947, 0.0), "r": Vector3(0.672, 4.48, 0.0), "g": Vector3(-0.234, 4.62, 0.0)},
	"big-electric-pole": {"w": Vector3(0.0, 5.784, 0.0), "r": Vector3(0.906, 4.967, 0.0), "g": Vector3(-0.906, 4.967, 0.0)},
	"substation": {"w": Vector3(0.0, 4.316, 0.0), "r": Vector3(0.688, 4.083, 0.0), "g": Vector3(-0.656, 4.13, 0.0)},
}

var world: WorldMirror

var _meshes := {}  # Vector2i chunk -> MeshInstance3D
var _dirty := {}  # Vector2i -> true
var _material: ShaderMaterial
var _spans := 0
## The remote view's fog (remote_fog.gd): wires starting in chunks no radar sees are hidden (G18).
var fog: Node
var _fogged := false
var _behind_connected: Object = null


func _ready() -> void:
	# A shader of its own (the look StandardMaterial3D gave: vertex colour, roughness 0.55, metal
	# 0.3, both sides) so the wires ride on the hills with their poles (ground_height.gd).
	_material = ShaderMaterial.new()
	_material.shader = preload("res://shaders/wire.gdshader")
	if world != null:
		world.entities_changed.connect(_on_entities_changed)
	_watch_behind()


func _watch_behind() -> void:
	if world == null or not is_instance_valid(world):
		return
	var bc: Variant = world.get("behind_cull")
	if bc == _behind_connected or bc == null or not is_instance_valid(bc):
		return
	_behind_connected = bc
	if bc.has_signal("chunk_visibility_changed"):
		bc.chunk_visibility_changed.connect(_on_behind_visibility)


func _behind_allows(c: Vector2i) -> bool:
	if not ViewPriority.tight_cull or world == null or not is_instance_valid(world):
		return true
	var bc: Variant = world.get("behind_cull")
	if bc == null or not is_instance_valid(bc) or not bc.is_active():
		return true
	if not bc.hidden(c):
		return true
	for d: Vector2i in [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)]:
		var n := c + d
		if world.chunks.has(n) and not bc.hidden(n):
			return true
	return false


func _chunk_visible(c: Vector2i) -> bool:
	var hiding: bool = fog != null and fog.hiding()
	var fog_ok: bool = not hiding or bool(fog.seen(Vector2(c) * 32.0 + Vector2(16, 16)))
	return fog_ok and _behind_allows(c)


func _on_behind_visibility(c: Vector2i, _drawn: bool) -> void:
	for n: Vector2i in [c, c + Vector2i(1, 0), c + Vector2i(-1, 0), c + Vector2i(0, 1), c + Vector2i(0, -1)]:
		var mi: MeshInstance3D = _meshes.get(n)
		if mi != null and is_instance_valid(mi):
			mi.visible = _chunk_visible(n)


func reset() -> void:
	for mi in _meshes.values():
		mi.queue_free()
	_meshes.clear()
	_dirty.clear()
	_wired.clear()
	_spans = 0


func span_count() -> int:
	return _spans


## Chunks whose records list no wire at all (false), as their last rebuild found: a neighbour
## arriving can't give them a span to draw, so only a change of their own builds them again (while
## walking every new chunk dirtied its eight neighbours, each going through all its records).
var _wired := {}


func _on_entities_changed(c: Vector2i) -> void:
	_wired.erase(c)
	for dy in range(-1, 2):
		for dx in range(-1, 2):
			var n := c + Vector2i(dx, dy)
			if n == c or _wired.get(n, true):
				_dirty[n] = true


func _process(_delta: float) -> void:
	_apply_fog()
	if world == null or _dirty.is_empty():
		FrameBudget.waiting(&"wires", 0)
		return
	var budget := REBUILDS_PER_FRAME
	var started := Time.get_ticks_usec()
	var allow := FrameBudget.grant(&"wires")
	for c in _dirty.keys():
		# Also within its slice (frame_budget.gd `wires`, at least one): each new chunk dirties its eight neighbours, and on
		# the owner's busy save a frame of rebuilds took 4-7 ms while walking.
		# (And not one more than fits: a rebuild's typical cost counted before it, FrameBudget.item_est, --budget-predict.)
		if allow <= 0 or budget <= 0 or (budget < REBUILDS_PER_FRAME and Time.get_ticks_usec() - started > allow) \
				or not FrameBudget.fits(started, allow, REBUILDS_PER_FRAME - budget, FrameBudget.item_est(&"wires")):
			break
		_dirty.erase(c)
		var tr := Time.get_ticks_usec()
		_rebuild(c)
		FrameBudget.note_item(&"wires", Time.get_ticks_usec() - tr)
		budget -= 1
	FrameBudget.spent(&"wires", Time.get_ticks_usec() - started, _dirty.size())


## The wires listed by entities in chunk `c`. A wire listed by both ends belongs to the end with
## the lower unit number, so it is drawn once.
func _rebuild(c: Vector2i) -> void:
	var old: MeshInstance3D = _meshes.get(c)
	if old != null:
		_spans -= int(old.get_meta("spans", 0))
	var cv = world.chunks.get(c)
	if cv == null:
		_wired.erase(c)
		if old != null:
			old.queue_free()
			_meshes.erase(c)
		return
	var starts := PackedVector3Array()
	var ends := PackedVector3Array()
	var kinds := PackedInt32Array()
	var spans := 0
	var wired := false
	for rec: WorldMirror.Rec in cv.entities.values():
		if rec.unit == 0 or rec.extra.is_empty() or rec.extra.has("gh"):
			continue
		for kind: String in KINDS:
			var list = rec.extra.get(kind)
			if list is Array and not (list as Array).is_empty():
				wired = true
			var kid := int(KIND_IDS[kind])
			for other_unit in Wire.array(list):
				var other: WorldMirror.Rec = world.entities.get(int(other_unit))
				if other == null or other.extra.has("gh"):
					continue
				if other.unit < rec.unit and _lists(other, kind, rec.unit):
					continue
				starts.append(attach_point(rec, kind))
				ends.append(attach_point(other, kind))
				kinds.append(kid)
				spans += 1
	_wired[c] = wired
	if spans == 0:
		if old != null:
			old.queue_free()
			_meshes.erase(c)
		return
	var nat := _native()
	var arrays: Array = nat.call(&"build_wires", starts, ends, kinds) if nat != null else []
	if arrays.is_empty():
		if old != null:
			old.queue_free()
			_meshes.erase(c)
		return
	var wire_mesh := ArrayMesh.new()
	wire_mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	wire_mesh.surface_set_material(0, _material)
	# The chunk's node is kept and given the new mesh: freeing and making one per rebuild added to
	# the frame's deferred frees while walking.
	var mi := old
	if mi == null:
		mi = MeshInstance3D.new()
		add_child(mi)
		_meshes[c] = mi
	mi.mesh = wire_mesh
	mi.set_meta("spans", spans)
	mi.visible = _chunk_visible(c)
	_spans += spans


## Where a wire of `kind` meets the entity: the pole's insulator, or for anything else with a
## circuit connection (chests, inserters, combinators...) a point near its top.
func attach_point(rec: WorldMirror.Rec, kind: String) -> Vector3:
	var proto: ProtoDB.EntityProto = world.protos.entity(rec.proto_id)
	var base := Vector3(rec.pos.x, 0.0, rec.pos.y)
	if proto == null:
		return base + Vector3(0.0, 1.0, 0.0)
	var mesh := world.ready_mesh(proto, rec)
	var top := mesh.get_aabb().end.y if mesh != null else Visuals.height_for(proto)
	var points: Dictionary = POLE_POINTS.get(proto.name, {})
	if not points.is_empty():
		var p: Vector3 = points[kind]
		if mesh == null:
			# A placeholder box is shorter than the real pole: keep the insulators on top of it.
			var highest: Vector3 = points["w"]
			p.y *= top / highest.y
		return base + p
	var side := {"w": 0.0, "r": 0.12, "g": -0.12}
	return base + Vector3(side[kind], top * 0.85, 0.0)


static func _lists(rec: WorldMirror.Rec, kind: String, unit: int) -> bool:
	for u in Wire.array(rec.extra.get(kind)):
		if int(u) == unit:
			return true
	return false


## Thin three-sided tubes along polylines, in one surface with vertex colours (via WiresNative).
class Tube:
	var _starts := PackedVector3Array()
	var _ends := PackedVector3Array()
	var _kinds := PackedInt32Array()

	func add_line(points: PackedVector3Array, _radius: float, _color: Color) -> void:
		if points.size() >= 2:
			_starts.append(points[0])
			_ends.append(points[points.size() - 1])
			_kinds.append(0)

	func mesh(material: Material) -> ArrayMesh:
		var m := ArrayMesh.new()
		var nat: Object = ClassDB.instantiate(&"WiresNative") if ClassDB.class_exists(&"WiresNative") else null
		if nat == null or _starts.is_empty():
			return m
		var arrays: Array = nat.call(&"build_wires", _starts, _ends, _kinds)
		if not arrays.is_empty():
			m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
			m.surface_set_material(0, material)
		return m


## Under the remote view's fog, a chunk's wires show only where it is seen; out of it, all of them.
func _apply_fog() -> void:
	_watch_behind()
	var hiding: bool = fog != null and fog.hiding()
	if not hiding and not _fogged:
		return
	_fogged = hiding
	for c in _meshes:
		var mi: MeshInstance3D = _meshes[c]
		if is_instance_valid(mi):
			mi.visible = _chunk_visible(c)
