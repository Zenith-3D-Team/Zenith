extends Node3D
## Wires between electric poles (and circuit wires between anything), drawn like Factorio's:
## thin copper lines sagging between the poles' insulators, red and green circuit wires beside
## them. Entity records list the unit numbers at the other ends in `extra.w` (copper), `r` and
## `g`; a wire may be listed by one end only. Each chunk gets one mesh holding the wires that
## start in it, rebuilt when the world redraws that chunk or a neighbour (the other end may be
## next door). A combinator's output and a power switch's right side are second connectors (`extra.wn`), and
## a big pole says where a long wire ends (`extra.wf`), for while that end isn't loaded.
## Whatever has a red or green wire and isn't a pole, a combinator or a power switch also gets Factorio's small
## yellow connector box where its wires end, a second surface of the chunk's mesh (WiresNative build_connectors).

const WorldMirror := preload("res://scripts/world/world.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")
const Visuals := preload("res://scripts/world/visuals.gd")
const FrameBudget := preload("res://scripts/world/frame_budget.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const ViewPriority := preload("res://scripts/world/view_priority.gd")
const Wire := preload("res://scripts/util/wire.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const Switches := preload("res://scripts/switches.gd")
const ModGraphics := preload("res://scripts/world/mod_graphics.gd")
const SpriteStandins := preload("res://scripts/world/sprite_standins.gd")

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
## The hovered entity's wires. Factorio draws one half-transparent white picture, as thick as the wire, over all
## three colours (utility sprites `copper_wire_highlight`, `red_wire_highlight`, `green_wire_highlight`).
const HIGHLIGHT_WHITE := 0.5  # share of white in the wire's colour
const HIGHLIGHT_GROW := 0.006  # tiles added to the radius, so it covers the wire
## `--wire-hover=off`: hovering changes nothing.
static var wire_hover := Switches.on("--wire-hover")

const COMBINATORS := ["arithmetic-combinator", "decider-combinator", "selector-combinator"]
## How far a combinator's two connectors are from its middle, along the way it faces, and a power switch's from
## its middle to the west and east, as parts of its length and width (Factorio's connection points in its data).
const COMBINATOR_REACH := 0.28
const SWITCH_REACH := 0.43
## --wire-connectors=off: every wire at its entity's one point, a combinator's wire to itself without length.
static var connectors := Switches.on("--wire-connectors")
## --wire-far-ends=off: no wire whose other end isn't loaded.
static var far_ends := Switches.on("--wire-far-ends")

## --circuit-connectors=off: no connector boxes.
static var connector_boxes := Switches.on("--circuit-connectors")
## Types whose wires end on pins of their own picture, with no box (*_connection_points in their prototypes).
const NO_BOX := ["electric-pole", "power-switch", "arithmetic-combinator", "decider-combinator", "selector-combinator",
	"constant-combinator"]

## --wire-points=fixed: only POLE_POINTS and the places above, not the game's own (_listed_point).
static var listed_points := not Switches.has("--wire-points=fixed")
const PIPES := ["pipe", "infinity-pipe", "heat-pipe"]
const LOADERS := ["loader", "loader-1x1"]
## A tile up is this much of one up on Factorio's pictures, and one to the north this much on a picture card.
static var _up := cos(deg_to_rad(SpriteStandins.FACTORIO_PITCH))
static var _card_rows := sin(deg_to_rad(SpriteStandins.FACTORIO_PITCH))
var _list := 0  # ModGraphics.generation the wires were drawn with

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
var _hover: MeshInstance3D
var _hover_unit := 0
var _hover_stale := false
var _hover_spans := []  # [starts, ends, kinds] of the mesh shown
## Wires only one end lists, both loaded: Vector2i chunk of that end -> {the other end's unit -> {that end's unit: true}}.
var _one_ended := {}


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
	_one_ended.clear()
	_far.clear()
	_changed.clear()
	_spans = 0
	highlight(null)


func span_count() -> int:
	return _spans


## Chunks whose records list no wire at all (false), as their last rebuild found: a neighbour
## arriving can't give them a span to draw, so only a change of their own builds them again (while
## walking every new chunk dirtied its eight neighbours, each going through all its records).
var _wired := {}
## Chunk -> {chunk: true}, the chunks its records' `wf` wires end in: one that comes, changes or goes is drawn
## again with the chunks at those ends (they may lie beyond its neighbours), so the wire is drawn by one side.
var _far := {}
var _changed := {}  # chunks to build whose own records changed


func _on_entities_changed(c: Vector2i) -> void:
	_hover_stale = true
	_wired.erase(c)
	_changed[c] = true
	for dy in range(-1, 2):
		for dx in range(-1, 2):
			var n := c + Vector2i(dx, dy)
			if n == c or _wired.get(n, true):
				_dirty[n] = true


func _process(_delta: float) -> void:
	_apply_fog()
	if _list != ModGraphics.generation:
		_list = ModGraphics.generation
		_hover_stale = true
		for c: Vector2i in _wired:
			if _wired[c]:
				_dirty[c] = true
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


var records_read := 0  # records with a wire list that _rebuild looked through (tests)


## The wires listed by entities in chunk `c`. A wire listed by both ends belongs to the end with
## the lower unit number, so it is drawn once.
func _rebuild(c: Vector2i) -> void:
	var old: MeshInstance3D = _meshes.get(c)
	if old != null:
		_spans -= int(old.get_meta("spans", 0))
	_hover_stale = _one_ended.erase(c) or _hover_stale
	var cv = world.chunks.get(c)
	if cv == null:
		_note_far_ends(c, {})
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
	var one_ended := {}
	var far := {}
	var nat := _native()
	var boxes := PackedVector3Array()
	var boxing: bool = connector_boxes and nat != null and nat.has_method(&"build_connectors")
	for rec: WorldMirror.Rec in cv.entities.values():
		if rec.unit == 0 or rec.extra.is_empty() or rec.extra.has("gh"):
			continue
		# (Most records only carry what picks their model: no wire list, so nothing below is asked of them.)
		if not _has_lists(rec.extra):
			continue
		records_read += 1
		if far_ends and rec.extra.has("wf"):
			_far_chunks(rec, far)
		if boxing and (rec.extra.has("r") or rec.extra.has("g")) and _has_box(rec):  # (most records have neither)
			boxes.append((attach_point(rec, "r") + attach_point(rec, "g")) * 0.5)
		for kind: String in KINDS:
			var list = rec.extra.get(kind)
			if list is Array and not (list as Array).is_empty():
				wired = true
			var kid := int(KIND_IDS[kind])
			var at := -1
			for other_unit in Wire.array(list):
				at += 1
				var other: WorldMirror.Rec = world.entities.get(int(other_unit))
				if other == null:
					other = _far_end(rec, kid, at, int(other_unit))
					if other == null:
						continue
				if other.extra.has("gh") or _undrawn(rec, other, kind):
					continue
				var both := _lists(other, kind, rec.unit)
				if not both and world.entities.has(other.unit):
					(one_ended.get_or_add(other.unit, {}) as Dictionary)[rec.unit] = true
				var code := _code(rec, kid, at) if connectors else 0
				if not _draws(rec, other, code, both):
					continue
				starts.append(attach_point(rec, kind, (code & 1) != 0))
				ends.append(attach_point(other, kind, (code & 2) != 0))
				kinds.append(kid)
				spans += 1
	_wired[c] = wired
	if not one_ended.is_empty():
		_one_ended[c] = one_ended
		_hover_stale = true
	_note_far_ends(c, far)
	var wire_mesh := ArrayMesh.new()
	for arrays: Array in [nat.call(&"build_wires", starts, ends, kinds) if nat != null and spans > 0 else [],
			nat.call(&"build_connectors", boxes) if not boxes.is_empty() else []]:
		if not arrays.is_empty():
			wire_mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
			wire_mesh.surface_set_material(wire_mesh.get_surface_count() - 1, _material)
	if wire_mesh.get_surface_count() == 0:
		if old != null:
			old.queue_free()
			_meshes.erase(c)
		return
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


static func _has_lists(extra: Dictionary) -> bool:
	for kind: String in KINDS:
		if extra.has(kind):
			return true
	return extra.has("wf")


func _has_box(rec: WorldMirror.Rec) -> bool:
	if Wire.array(rec.extra.get("r")).is_empty() and Wire.array(rec.extra.get("g")).is_empty():
		return false
	var proto: ProtoDB.EntityProto = world.protos.entity(rec.proto_id)
	return proto != null and not NO_BOX.has(proto.type) and not _hides(proto, "r")


## Shows the wires of the entity under the mouse (null: none) brighter, over the chunks' meshes. Called every frame;
## works only when the entity or the world changed, and makes a mesh only when the wires did.
func highlight(rec: WorldMirror.Rec) -> void:
	var unit := rec.unit if rec != null and wire_hover and not rec.extra.has("gh") else 0
	if unit == _hover_unit and (unit == 0 or not _hover_stale):
		return
	_hover_unit = unit
	_hover_stale = false
	var starts := PackedVector3Array()
	var ends := PackedVector3Array()
	var kinds := PackedInt32Array()
	if unit != 0:
		for wire: Array in _wires_of(rec):
			var other: WorldMirror.Rec = wire[0]
			var kind: String = wire[1]
			if other.extra.has("gh") or _undrawn(rec, other, kind):
				continue
			starts.append(attach_point(rec, kind, wire[2]))
			ends.append(attach_point(other, kind, wire[3]))
			kinds.append(int(KIND_IDS[kind]))
	var spans := [starts, ends, kinds]
	if spans == _hover_spans:
		return
	_hover_spans = spans
	var nat := _native()
	var arrays: Array = nat.call(&"build_wires", starts, ends, kinds) if nat != null and not kinds.is_empty() else []
	if arrays.is_empty():
		if _hover != null:
			_hover.mesh = null
		return
	if _hover == null:
		_hover = MeshInstance3D.new()
		_hover.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		var mat := ShaderMaterial.new()
		mat.shader = preload("res://shaders/wire_highlight.gdshader")
		mat.set_shader_parameter(&"white", HIGHLIGHT_WHITE)
		mat.set_shader_parameter(&"grow", HIGHLIGHT_GROW)
		_hover.material_override = mat
		add_child(_hover)
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	_hover.mesh = mesh


## How many wires the highlight shows.
func highlight_count() -> int:
	return (_hover_spans[2] as PackedInt32Array).size() if not _hover_spans.is_empty() else 0


## [other end, kind, whether the wire is on the entity's second connector, and on the other end's] of each wire on the
## entity: those it lists, and those only the other end lists.
func _wires_of(rec: WorldMirror.Rec) -> Array:
	var out := []
	var two := _two_connectors(rec)
	for kind: String in KINDS:
		var kid := int(KIND_IDS[kind])
		var list := Wire.array(rec.extra.get(kind))
		var asked := {}
		for at in list.size():
			var unit := int(list[at])
			var other: WorldMirror.Rec = world.entities.get(unit)
			if other == null:
				other = _far_end(rec, kid, at, unit)
			if other == null:
				continue
			# Between a pole and a combinator only the combinator's record says which connector.
			if connectors and not two and _two_connectors(other) and _lists(other, kind, rec.unit):
				if not asked.has(unit):
					asked[unit] = true
					_wires_from(other, kind, rec.unit, out)
				continue
			var code := _code(rec, kid, at) if connectors else 0
			if unit != rec.unit or code == 2:  # (its wire to itself is in its list twice)
				out.append([other, kind, (code & 1) != 0, (code & 2) != 0])
	for by_unit: Dictionary in _one_ended.values():
		for lister: int in by_unit.get(rec.unit, {}):
			var other: WorldMirror.Rec = world.entities.get(lister)
			if other == null:
				continue
			for kind: String in KINDS:
				if not _lists(rec, kind, lister):
					_wires_from(other, kind, rec.unit, out)
	return out


## Adds to `out` the wires of `kind` that `other` lists to `unit`, as _wires_of has them for that unit.
static func _wires_from(other: WorldMirror.Rec, kind: String, unit: int, out: Array) -> void:
	var list := Wire.array(other.extra.get(kind))
	for at in list.size():
		if int(list[at]) == unit:
			var code := _code(other, int(KIND_IDS[kind]), at) if connectors else 0
			out.append([other, kind, (code & 2) != 0, (code & 1) != 0])


## Which end draws the wire: one only. The end that knows both connectors if the other has just one, else the
## lower unit; of a combinator's wire to itself, which its list has twice, the entry from its input. `both`: the
## other end lists it too.
func _draws(rec: WorldMirror.Rec, other: WorldMirror.Rec, code: int, both: bool) -> bool:
	if connectors:
		if other.unit == rec.unit:
			return code == 2
		var two := _two_connectors(rec)
		if two != _two_connectors(other):
			return two or not both
	return other.unit >= rec.unit or not both


func _two_connectors(rec: WorldMirror.Rec) -> bool:
	var proto: ProtoDB.EntityProto = world.protos.entity(rec.proto_id)
	return proto != null and (proto.type == "power-switch" or COMBINATORS.has(proto.type))


## Which connectors wire `at` of kind `kid` is on (`extra.wn`): bit 0 this end's second, bit 1 the other end's.
static func _code(rec: WorldMirror.Rec, kid: int, at: int) -> int:
	for n in Wire.array(rec.extra.get("wn")):
		if int(n) >> 2 == at * 3 + kid:
			return int(n) & 3
	return 0


## Whether a click at `at` (tiles) on the entity is on its second connector, as wiring.lua connector_id.
func second_side(rec: WorldMirror.Rec, kind: String, at: Vector2) -> bool:
	if not connectors or not _two_connectors(rec):
		return false
	var proto: ProtoDB.EntityProto = world.protos.entity(rec.proto_id)
	if proto.type == "power-switch":
		return kind == "w" and at.x >= rec.pos.x
	return kind != "w" and (at - rec.pos).dot(_facing(rec.dir)) > 0.0


static func _facing(dir: int) -> Vector2:
	return Vector2.UP.rotated(-Wire.direction_yaw(dir))


## The other end of wire `at` of kind `kid` from the record's `extra.wf`, as a record of its own, while its
## chunk isn't loaded; null if it is (then the entity is gone) or nothing is known of it.
func _far_end(rec: WorldMirror.Rec, kid: int, at: int, unit: int) -> WorldMirror.Rec:
	if not far_ends:
		return null
	var wf := Wire.array(rec.extra.get("wf"))
	for i in range(0, wf.size() - 3, 4):
		if int(wf[i]) != at * 3 + kid:
			continue
		var out := WorldMirror.Rec.new()
		out.pos = rec.pos + Vector2(Wire.tile(int(wf[i + 1])), Wire.tile(int(wf[i + 2])))
		out.chunk = WorldMirror.chunk_of(out.pos)
		if world.chunks.has(out.chunk):
			return null
		out.unit = unit
		out.proto_id = int(wf[i + 3])
		return out
	return null


static func _far_chunks(rec: WorldMirror.Rec, into: Dictionary) -> void:
	var wf := Wire.array(rec.extra.get("wf"))
	for i in range(0, wf.size() - 3, 4):
		into[WorldMirror.chunk_of(rec.pos + Vector2(Wire.tile(int(wf[i + 1])), Wire.tile(int(wf[i + 2]))))] = true


## Has the chunks at the far ends of `c`'s long wires, before and now (`now`), drawn again if `c`'s own records changed.
func _note_far_ends(c: Vector2i, now: Dictionary) -> void:
	if not _changed.erase(c):
		return
	for n: Vector2i in now.merged(_far.get(c, {})):
		if n != c and world.chunks.has(n):
			_dirty[n] = true
	if now.is_empty():
		_far.erase(c)
	else:
		_far[c] = now


## Where a wire of `kind` meets the entity: the pole's insulator, or for anything else with a
## circuit connection (chests, inserters, combinators...) a point near its top. `second`: its second connector.
func attach_point(rec: WorldMirror.Rec, kind: String, second := false) -> Vector3:
	var proto: ProtoDB.EntityProto = world.protos.entity(rec.proto_id)
	var base := Vector3(rec.pos.x, 0.0, rec.pos.y)
	if proto == null:
		return base + Vector3(0.0, 1.0, 0.0)
	var mesh := world.ready_mesh(proto, rec)
	if listed_points:
		var listed: Variant = _listed_point(rec, proto, kind, second, mesh)
		if listed != null:
			return listed
	var top := mesh.get_aabb().end.y if mesh != null else Visuals.height_for(proto)
	var points: Dictionary = POLE_POINTS.get(proto.name, {})
	if not points.is_empty():
		var p: Vector3 = points[kind]
		if mesh == null and world.chunks.has(rec.chunk):
			# A placeholder box is shorter than the real pole: keep the insulators on top of it. (A pole that isn't
			# loaded has no box, and nothing would draw its wire again once its model is ready.)
			var highest: Vector3 = points["w"]
			p.y *= top / highest.y
		return base + p
	var side := {"w": 0.0, "r": 0.12, "g": -0.12}
	if connectors and proto.type == "power-switch" and kind == "w":
		return base + Vector3(proto.size().x * SWITCH_REACH * (1.0 if second else -1.0), top * 0.85, 0.0)
	if connectors and COMBINATORS.has(proto.type):
		var facing := _facing(rec.dir)
		var p := facing * proto.size().y * COMBINATOR_REACH * (1.0 if second else -1.0) + facing.orthogonal() * float(side[kind])  # red on the left
		return base + Vector3(p.x, top * 0.85, p.y)
	return base + Vector3(side[kind], top * 0.85, 0.0)


## Whether Factorio draws no wire of this kind between the two (their prototypes' draw_copper_wires, draw_circuit_wires;
## the game's list, `looks` nw).
func _undrawn(a: WorldMirror.Rec, b: WorldMirror.Rec, kind: String) -> bool:
	for rec: WorldMirror.Rec in [a, b]:
		var proto: ProtoDB.EntityProto = world.protos.entity(rec.proto_id)
		if proto != null and _hides(proto, kind):
			return true
	return false


static func _hides(proto: ProtoDB.EntityProto, kind: String) -> bool:
	var hidden: Variant = ModGraphics.looks.get("nw")
	return hidden is Dictionary and int(hidden.get(proto.name, 0)) & (1 if kind == "w" else 2) != 0


## Where Factorio's picture of the entity has the wire (the game's list, `ents` cp, cp2 and, for one that stands flipped,
## cpf: 1/64 tile right and down from its middle), moved onto what Zenith draws for it, or null when the list doesn't say. The picture mixes height
## and depth: on a pole all of it is height; on anything else the point is on the top of its model, or, in front of
## that, on its front side.
func _listed_point(rec: WorldMirror.Rec, proto: ProtoDB.EntityProto, kind: String, second: bool, mesh: Mesh) -> Variant:
	var pictures: Variant = ModGraphics.ents.get(proto.name)
	if not pictures is Dictionary:
		return null
	var which := "cp2" if second else "cp"
	if not second and rec.extra.has("mi") and pictures.has("cpf") and ModelLibrary.MirroredModels.enabled:
		which = "cpf"
	var rows := Wire.array(pictures.get(which))
	if rows.is_empty() or rec.extra.has("el"):  # (a signal on elevated rails: the list has only those on the ground)
		return null
	var row := Wire.array(rows[_form(rec, proto, rows.size())])
	var at := int(KIND_IDS[kind]) * 2 - (2 if row.size() == 4 else 0)
	if at < 0 or at + 1 >= row.size() or row[at] == null or row[at + 1] == null:
		return null
	var p := Vector2(float(row[at]), float(row[at + 1])) / 64.0
	if mesh == null and ModelLibrary.entity_ready(proto.name, proto.type, rec.extra, rec.dir):  # no model, not one still loading
		var card := SpriteStandins.card(proto.name, rec.dir, proto.size(), proto.type)
		if card != null:
			return SpriteStandins.transform(rec.pos) * Vector3(p.x, -p.y * _card_rows, card.get_aabb().position.z)
	if proto.type == "electric-pole":
		if POLE_POINTS.has(proto.name):
			return null  # fitted to these models by hand
		var high := -p.y / _up
		return Vector3(rec.pos.x + p.x, minf(high, mesh.get_aabb().end.y) if mesh != null else high, rec.pos.y)
	var ground := Vector3(rec.pos.x, 0.0, rec.pos.y)
	var box: AABB
	if mesh != null:
		box = ModelLibrary.placed(proto.name, proto.type, rec.dir, rec.extra, ground) * mesh.get_aabb()
	else:
		var turned := Transform3D(Basis(Vector3.UP, Wire.direction_yaw(rec.dir)), ground)
		box = turned * AABB(Vector3(proto.box_min.x, 0.0, proto.box_min.y), Vector3(proto.size().x, Visuals.height_for(proto), proto.size().y))
	var down := rec.pos.y + p.y
	var on_top := down + box.end.y * _up
	if on_top <= box.end.z:
		return Vector3(rec.pos.x + p.x, box.end.y, maxf(on_top, box.position.z))
	return Vector3(rec.pos.x + p.x, clampf((box.end.z - down) / _up, 0.0, box.end.y), box.end.z)


## Which of the list's `n` rows is the entity's as it stands (docs/PROTOCOL.md, `cp`).
static func _form(rec: WorldMirror.Rec, proto: ProtoDB.EntityProto, n: int) -> int:
	if n == 1 or proto.type == "electric-pole":
		return 0  # (which of a pole's four pictures is shown isn't known)
	if proto.type == "transport-belt" and n == 7:
		var way := posmod(rec.dir / 4, 4)
		match str(rec.extra.get("s", "s")):
			"l":
				return [6, 5, 3, 4][way]  # from the left of the way it goes: west to north, north to east...
			"r":
				return [5, 3, 4, 6][way]
		return 1 + (way + 1) % 2
	if PIPES.has(proto.type) and n == 16:
		return int(rec.extra.get("pc", 0)) & 15
	if LOADERS.has(proto.type) and n == 8:
		return posmod(rec.dir / 4, 4)  # (the record doesn't say whether it is one that takes in)
	return posmod(rec.dir * n / 16, n)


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
