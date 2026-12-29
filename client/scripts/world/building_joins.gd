extends RefCounted
## What joins what between buildings where the game's data or the rails' geometry tells (world.gd keeps one):
## - Heat: heat pipes join reactors, heat exchangers and whatever else has a heat connection leading back at them
##   (`eprops` hc, the prototypes' heat buffers), and neighbouring reactors join each other. A heat pipe's sides go
##   into its record's `pc`, as every pipe's; a reactor gets a short heat pipe on each joined connection.
##   `--heat-joints=old`: heat pipes join only heat pipes, as before.
## - Rails: an end no other rail joins gets Factorio's buffer stop. Never while a chunk that could hold the rail
##   joining it is still missing. `--rail-ends=old`: none, as before.
## Both are kept in the record's `covers` past its fluid connections (HEAT_SHIFT, RAIL_SHIFT), so chunk_view.gd
## draws them as it draws the pipe covers. The joining itself is BuildingJoinsNative; without it (an older library)
## all is as before. Main thread only.

const ProtoDB := preload("res://scripts/world/protos.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const Switches := preload("res://scripts/switches.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

static var _planner: GDScript = null
static var heat_on := not Switches.has("--heat-joints=old")
static var rails_on := not Switches.has("--rail-ends=old")

## Record.covers: its fluid connections below, then joined heat connections (a bit each, by index), then open rail
## ends (1 the first of ends_of, 2 the second).
const HEAT_SHIFT := 32
const RAIL_SHIFT := 48
const FLUID_MASK := (1 << HEAT_SHIFT) - 1
const HEAT_MASK := 0xffff << HEAT_SHIFT
const RAIL_MASK := 3 << RAIL_SHIFT

const NOTHING := -1
const HEAT := -2
const PUMP := -3
const PUMP_CELL := 4.0  # tiles
const RAIL_KINDS := ["straight-rail", "half-diagonal-rail", "curved-rail-a", "curved-rail-b", "legacy-straight-rail",
	"legacy-curved-rail", "elevated-straight-rail", "elevated-half-diagonal-rail", "elevated-curved-rail-a",
	"elevated-curved-rail-b", "rail-ramp"]
## Factorio 1.1's rails (saves from before 2.0), which rail_extensions.json leaves out: [x, y, heading] of their
## ends facing north and north-east (tools/model_art/rails_ground.py PIECES), the other directions quarter turns of these.
const LEGACY_ENDS := {
	"legacy-straight-rail": [[[0, 1, 8], [0, -1, 0]], [[0, -1, 14], [1, 0, 6]]],
	"legacy-curved-rail": [[[1, 4, 8], [-2, -3, 14]], [[-1, 4, 8], [2, -3, 2]]],
}
## A heat pipe's own connections, in `pc`'s order.
const PIPE_PORTS := [[0.0, 0.0, 0], [0.0, 0.0, 4], [0.0, 0.0, 8], [0.0, 0.0, 12]]
const WAIT_SECONDS := 0.25  # between looks at whether a missing chunk has come
const STEPS := [Vector2(0, -1), Vector2(1, 0), Vector2(0, 1), Vector2(-1, 0)]
const RAIL_ENDING := "rail-ending"
const ELEVATED_ENDING := "elevated-rail-ending"

var world  # world.gd
var _nat: Object = null
var _kinds := {}  # proto id -> its RAIL_KINDS index, HEAT or NOTHING
var _kinds_for := -1  # protos.version _kinds was made for
var _heat_ports := {}  # proto id -> [[x, y, way], ...] facing north
var _static_ids := {}  # id made for a record without a unit number -> its key
## Pumps by cell of PUMP_CELL tiles (wagon_arms.gd): Vector2i -> {key -> record}.
var pumps := {}
var _touched := false
var _wait := 0.0


func _init(for_world) -> void:
	world = for_world
	if (heat_on or rails_on) and NativeLibrary.ensure() and ClassDB.class_exists(&"BuildingJoinsNative"):
		_nat = ClassDB.instantiate(&"BuildingJoinsNative")
	if _nat != null and rails_on:
		for k in RAIL_KINDS.size():
			for dir in 16:
				var row := PackedInt32Array()
				for e: Array in ends_of(RAIL_KINDS[k], dir):
					row.append_array([(e[0] as Vector2i).x, (e[0] as Vector2i).y, int(e[1]), int(e[2])])
				if row.size() == 8:
					_nat.call(&"set_rail_shape", k, dir, row)


## Whether heat pipes' sides are worked out here (else by the entity store, among heat pipes alone).
func heat() -> bool:
	return _nat != null and heat_on


## A rail's two ends from its middle: [[offset, heading (16-way), layer], ...], [] for a direction it hasn't.
static func ends_of(kind: String, dir: int) -> Array:
	if not LEGACY_ENDS.has(kind):
		if kind == "rail-ramp" and dir % 4 != 0:
			return []
		if _planner == null:
			_planner = load("res://scripts/player/rail_planner.gd")  # (it knows world.gd, which knows this)
		return _planner.ends_of(kind, Vector2i.ZERO, dir)
	if dir % 2 != 0:
		return []
	var out: Array = []
	for e: Array in LEGACY_ENDS[kind][(dir % 4) / 2]:
		var at := Vector2i(int(e[0]), int(e[1]))
		for _t in dir / 4:
			at = Vector2i(-at.y, at.x)
		out.append([at, posmod(int(e[2]) + dir - dir % 4, 16), 0])
	return out


func reset(keep_protos := false) -> void:
	if _nat != null:
		_nat.call(&"clear")
	_static_ids.clear()
	pumps.clear()
	_touched = false
	if not keep_protos:
		_kinds.clear()
		_heat_ports.clear()
		if _nat != null:
			_nat.call(&"clear_heat")


## The prototypes' heat connections from the UI's `eprops`; every record's joints worked out again.
func eprops(list: Dictionary) -> void:
	if not heat():
		return
	_nat.call(&"clear_heat")
	_heat_ports.clear()
	_kinds.clear()
	for id in list:
		var x: Variant = (list[id] as Dictionary).get("x") if list[id] is Dictionary else null
		var hc: Variant = (x as Dictionary).get("hc") if x is Dictionary else null
		if hc is Array and not (hc as Array).is_empty():
			_heat_ports[int(id)] = hc
	for r in world.entities.values():
		if _kind(r.proto_id) == HEAT:
			add(r)
		elif r.covers & HEAT_MASK != 0:
			_set_bits(r, HEAT_MASK, 0)  # its connections went with the new list
	flush()


func _kind(proto_id: int) -> int:
	if _kinds_for != world.protos.version:
		_kinds_for = world.protos.version
		_kinds.clear()
	var got: Variant = _kinds.get(proto_id)
	if got != null:
		return got
	var proto: ProtoDB.EntityProto = world.protos.entity(proto_id)
	var kind := NOTHING
	if proto != null:
		if proto.type == "pump":
			kind = PUMP
		elif _nat != null and rails_on and RAIL_KINDS.has(proto.type):
			kind = RAIL_KINDS.find(proto.type)
		elif heat() and (proto.type == "heat-pipe" or _heat_ports.has(proto_id)):
			kind = HEAT
			var shape := PackedFloat32Array()
			for p in (PIPE_PORTS if proto.type == "heat-pipe" else _heat_ports[proto_id]):
				if p is Array and (p as Array).size() >= 3:
					shape.append_array([float(p[0]), float(p[1]), float(p[2])])
			_nat.call(&"set_heat_shape", proto_id, shape)
	_kinds[proto_id] = kind
	return kind


func _id(r) -> int:
	if r.unit > 0:
		return r.unit
	var id := -1 - hash(r.key)
	_static_ids[id] = r.key
	return id


func _rec(id: int):
	return world.entities.get(id if id > 0 else _static_ids.get(id, 0))


## A record just added (not a ghost). The bridge sends heat pipes without `pc`.
func add(r) -> void:
	var kind := _kind(r.proto_id)
	if kind == NOTHING:
		return
	if kind == PUMP:
		var cell := pump_cell(r.pos)
		if not pumps.has(cell):
			pumps[cell] = {}
		pumps[cell][r.key] = r
	elif kind == HEAT:
		_nat.call(&"add_heat", _id(r), r.proto_id, r.dir, r.extra.has("mi"), r.pos)
		_touched = true
	else:
		_nat.call(&"add_rail", _id(r), kind, r.dir, roundi(r.pos.x), roundi(r.pos.y))


## A record leaving, by itself or with its chunk.
func remove(r) -> void:
	var kind := _kind(r.proto_id)
	if kind == NOTHING or r.extra.has("gh"):
		return
	if kind == PUMP:
		var cell := pump_cell(r.pos)
		if pumps.has(cell):
			(pumps[cell] as Dictionary).erase(r.key)
			if (pumps[cell] as Dictionary).is_empty():
				pumps.erase(cell)
		return
	var id := _id(r)
	if kind == HEAT:
		if bool(_nat.call(&"remove_heat", id)):
			_touched = true
	else:
		_nat.call(&"remove_rail", id)
	_static_ids.erase(id)


static func pump_cell(pos: Vector2) -> Vector2i:
	return Vector2i(floori(pos.x / PUMP_CELL), floori(pos.y / PUMP_CELL))


## The sides (as `pc`) a heat pipe planned on `tile` would join of what stands round it.
func heat_sides(tile: Vector2i) -> int:
	var out := 0
	if heat():
		for i in 4:
			var next := tile + Vector2i(STEPS[i])
			if bool(_nat.call(&"heat_leads", next, tile)):
				out |= 1 << i
	return out


## The heat joints that changed since the last call, into the records (world.gd, with the other joins).
func flush() -> void:
	if not _touched:
		return
	_touched = false
	var out: PackedInt64Array = _nat.call(&"take_heat")
	for i in range(0, out.size(), 2):
		var r = _rec(out[i])
		if r == null:
			continue
		var proto: ProtoDB.EntityProto = world.protos.entity(r.proto_id)
		if proto != null and proto.type == "heat-pipe":
			if int(r.extra.get("pc", -1)) != out[i + 1]:
				r.extra["pc"] = int(out[i + 1])
				r.cache_gen = -1
				world._mark_dirty(r.chunk)
		else:
			_set_bits(r, HEAT_MASK, int(out[i + 1]) << HEAT_SHIFT)


## The rails' open ends, once a frame: those that changed, and now and then those by a chunk that wasn't there.
func step(delta: float) -> void:
	if _nat == null or not rails_on:
		return
	_wait += delta
	if not bool(_nat.call(&"rails_pending")) and (_wait < WAIT_SECONDS or not bool(_nat.call(&"rails_waiting"))):
		return
	_wait = 0.0
	var ask: PackedInt32Array = _nat.call(&"ask_chunks")
	var ready := PackedByteArray()
	ready.resize(ask.size() / 2)
	for i in ready.size():
		ready[i] = 1 if world.chunk_whole(Vector2i(ask[i * 2], ask[i * 2 + 1])) else 0
	var out: PackedInt64Array = _nat.call(&"settle_rails", ask, ready)
	for i in range(0, out.size(), 2):
		var r = _rec(out[i])
		if r != null:
			_set_bits(r, RAIL_MASK, int(out[i + 1]) << RAIL_SHIFT)


func _set_bits(r, mask: int, bits: int) -> void:
	var now: int = (r.covers & ~mask) | bits
	if r.covers != now:
		r.covers = now
		r.cache_gen = -1
		world._mark_dirty(r.chunk)


static var _missing := {}


## A model one of these needs that no pack has (its file wasn't put in): said once, as nothing would be drawn.
static func say_missing(name: String) -> void:
	if not _missing.has(name) and ModelLibrary.source_of(name) == "":
		_missing[name] = true
		push_warning("no model %s in any model pack: it isn't drawn (client/assets/models/packs/placeholders)" % name)


# --- What chunk_view.gd draws ---------------------------------------------------------------------

## The way a rail runs on at an end heading `dir` (16-way): between the eight compass ways it is one tile across
## for two along, not 22.5 degrees.
static func heading(dir: int) -> Vector2:
	var v := Vector2(0, -1)
	match dir % 4:
		1: v = Vector2(1, -2)
		2: v = Vector2(1, -1)
		3: v = Vector2(2, -1)
	for _t in posmod(dir, 16) / 4:
		v = Vector2(-v.y, v.x)
	return v.normalized()


## The models of a record's joints: [[model name, Transform3D, the type its state goes by], ...].
func pieces(r, proto: ProtoDB.EntityProto) -> Array:
	var out: Array = []
	var open: int = (r.covers & RAIL_MASK) >> RAIL_SHIFT
	if open != 0:
		var ends := ends_of(proto.type, r.dir)
		for i in ends.size():
			if open & (1 << i) == 0:
				continue
			var way := heading(int(ends[i][1]))
			var at: Vector2 = Vector2(roundf(r.pos.x), roundf(r.pos.y)) + Vector2(ends[i][0])
			out.append([ELEVATED_ENDING if int(ends[i][2]) == 1 else RAIL_ENDING,
				Transform3D(Basis(Vector3.UP, atan2(-way.x, -way.y)), Vector3(at.x, 0.0, at.y)),
				"elevated-straight-rail" if int(ends[i][2]) == 1 else "straight-rail"])
	var joined: int = (r.covers & HEAT_MASK) >> HEAT_SHIFT
	if joined != 0 and proto.type == "reactor":
		var tiles := heat_tiles(_heat_ports.get(r.proto_id, []), joined, r.dir)
		for t: Vector2 in tiles:
			out.append(["heat-pipe-" + str(ModelLibrary.PIPE_SHAPES[int(tiles[t])]),
				Transform3D(Basis.IDENTITY, Vector3(r.pos.x + t.x, 0.0, r.pos.y + t.y)), "heat-pipe"])
	return out


## The heat pipes a reactor's joined connections show: offset from its middle -> the sides that pipe joins, straight
## through the connection's own tile to its edge (the models' own fittings end a quarter tile short of it).
static func heat_tiles(ports: Array, joined: int, dir: int) -> Dictionary:
	var out := {}
	var turns := ((dir + 2) >> 2) & 3
	for i in ports.size():
		if joined & (1 << i) == 0:
			continue
		var at := Vector2(float(ports[i][0]), float(ports[i][1]))
		for _t in turns:
			at = Vector2(-at.y, at.x)
		var way := ((int(ports[i][2]) >> 2) + turns) & 3
		var sides := (1 << way) | (1 << ((way + 2) & 3))
		out[at] = int(out.get(at, 0)) | sides
	return out
