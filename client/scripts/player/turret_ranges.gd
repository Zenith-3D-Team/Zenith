extends MeshInstance3D
## Factorio's turret range visualization (B2): while a turret (its item or its ghost) is held, its
## range is tinted on the ground at the cursor, with the ranges of the turrets of the same kind round
## it; a held blueprint shows the ranges of the turrets in it (Factorio's interface setting "Show turret
## radius when blueprinting", Zenith's `interface/turret_radius`), and the turret under the mouse shows its
## own range alone (hover). Alt-mode alone shows none, as in Factorio (`--turret-ranges-alt=on` = every
## turret's round the cursor in Alt-mode, with that setting on, as before). One tint wherever any of them covers (overlaps don't
## stack, as the pole supply areas, pole_coverage.gd), with the hole a turret can't shoot into
## (`min_range`) left out and a turret that aims over less than a full turn (`turn_range`: the
## flamethrower turret) drawn as its sector, facing its direction. The ranges come from `eprops`
## (`tr`, `tmr`, `ttr`, ui_actions.lua).
##
## Cheap: update() is called every frame but only hashes what it draws from (no allocations); the
## mesh is laid again only when that changes, as rows of trapezoids whose spans are merged across the
## rings (union_rows). At most MAX_RINGS rings, the nearest kept. Off with --turret-ranges=off.

const GroundHeight := preload("res://scripts/world/ground_height.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const Switches := preload("res://scripts/switches.gd")
const Wire := preload("res://scripts/util/wire.gd")

const TURRET_TYPES := {"ammo-turret": true, "electric-turret": true, "fluid-turret": true, "artillery-turret": true}
## Factorio's turret-range-visualization's red, see-through.
const FILL := Color(0.92, 0.22, 0.12, 0.2)
const MAX_RINGS := 48
## Chunks either side of the cursor's whose turrets are shown (more for a long range, up to MAX_CHUNKS).
const RADIUS := 2
const MAX_CHUNKS := 4
const LIFT := 0.02
const HILL_LIFT := 0.04
const FAR := 1.0e9
const CHUNK := 32.0

static var enabled := Switches.on("--turret-ranges")
## `--turret-ranges-alt=on`: Alt-mode (with the setting on) shows every turret's range round the cursor, as before.
static var alt_all := Switches.on("--turret-ranges-alt", false)
static var _highlight_native: Object = null

## The world (world.gd), untyped so the tests can load this without the autoloads world.gd needs.
var world
## What is drawn: [[centre Vector2, range, min range, turn range (1 all round), direction], ...] (tests).
var rings: Array = []
## Times the mesh was laid (tests: a still cursor lays it once).
var builds := 0

var _mesh := ArrayMesh.new()
var _sig := 0
var _chunks := {}  # Vector2i -> [ChunkView's instance id, content_rev, [[proto id, pos, dir], ...]]: its turrets


static func _native() -> Object:
	if _highlight_native == null and NativeLibrary.ensure() and ClassDB.class_exists(&"HighlightNative"):
		_highlight_native = ClassDB.instantiate(&"HighlightNative")
	return _highlight_native


func _init() -> void:
	mesh = _mesh
	cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	material_override = GroundHeight.mark_material(Color.WHITE, true, GroundHeight.AREA_PRIORITY)
	visible = false


static func is_turret(type: String) -> bool:
	return TURRET_TYPES.has(type)


## A turret prototype's [range, min range, turn range] from its `eprops` overlay; range 0 when none.
static func reach_of(proto_id: int, eprops: Dictionary) -> Vector3:
	var e: Dictionary = eprops.get(proto_id, {})
	var x: Dictionary = e.get("x", {})
	var r := float(x.get("tr", 0.0))
	var turn := float(x.get("ttr", 1.0))
	return Vector3(r, clampf(float(x.get("tmr", 0.0)), 0.0, r), turn if turn > 0.0 and turn < 1.0 else 1.0)


static func ring(at: Vector2, reach: Vector3, dir: int) -> Array:
	return [at, reach.x, reach.y, reach.z, dir]


## Draws the ranges for this frame. `held_id`: the turret prototype held (-1 none) at `held_pos`
## facing `held_dir`; `bp`: a held blueprint's turrets ([[proto id, offset, dir], ...], may be empty)
## round `bp_at`, `bp_version` changing when they do; `alt`: Alt-mode with the setting on, every
## turret's round `at` (only with `--turret-ranges-alt=on`); `hover_id`/`hover_pos`/`hover_dir`: the
## turret under the mouse (-1 none), its own range alone, when nothing else shows. Lays the mesh again
## only when any of it changed.
func update(held_id: int, held_pos: Vector2, held_dir: int, bp: Array, bp_at: Vector2, bp_version: int,
		alt: bool, at: Vector2, has_at: bool, eprops: Dictionary, hover_id := -1, hover_pos := Vector2.ZERO,
		hover_dir := 0) -> void:
	alt = alt and alt_all
	if hover_id >= 0 and (held_id >= 0 or not bp.is_empty() or (alt and has_at) or reach_of(hover_id, eprops).x <= 0.0):
		hover_id = -1
	if not enabled or world == null or (held_id < 0 and bp.is_empty() and hover_id < 0 and not (alt and has_at)):
		if visible or not rings.is_empty():
			_clear()
		return
	if hover_id >= 0:
		var hr := reach_of(hover_id, eprops)
		var hh := hash(hover_id) * 31 + hash(hover_pos) * 7 + hover_dir
		hh = hh * 31 + (GroundHeight.version() if GroundHeight.is_on() else -1)
		if hh == _sig and visible:
			return
		_sig = hh
		rings = [ring(hover_pos, hr, hover_dir)]
		_lay()
		return
	var held_r := reach_of(held_id, eprops).x if held_id >= 0 else 0.0
	var centre := held_pos if held_id >= 0 else (bp_at if not bp.is_empty() else at)
	var reach_chunks := window_of(held_r)
	var c := Vector2i(floori(centre.x / CHUNK), floori(centre.y / CHUNK))
	var h := hash(held_id)
	h = h * 31 + hash(held_pos) if held_id >= 0 else h
	h = h * 31 + held_dir
	h = h * 31 + (bp_version if not bp.is_empty() else -7)
	h = h * 31 + (hash(bp_at) if not bp.is_empty() else 0)
	h = h * 31 + (1 if alt and has_at else 0)
	h = h * 31 + hash(c)
	h = h * 31 + eprops.size()
	h = h * 31 + (GroundHeight.version() if GroundHeight.is_on() else -1)
	for dy in range(-reach_chunks, reach_chunks + 1):
		for dx in range(-reach_chunks, reach_chunks + 1):
			var cv = world.chunks.get(c + Vector2i(dx, dy))
			h = h * 31 + (int(cv.content_rev) * 7 + cv.get_instance_id() if cv != null else -1)
	if h == _sig and (visible or rings.is_empty()):
		return
	_sig = h
	# What changed: the rings again (allocations only here, not every frame).
	var kinds := {}
	var own: Array = []
	if held_id >= 0:
		var reach := reach_of(held_id, eprops)
		if reach.x > 0.0:
			own.append(ring(held_pos, reach, held_dir))
			kinds[held_id] = true
	for s: Array in bp:
		var reach := reach_of(int(s[0]), eprops)
		if reach.x > 0.0:
			own.append(ring(bp_at + (s[1] as Vector2), reach, int(s[2])))
			kinds[int(s[0])] = true
	var near := turrets_near(c, reach_chunks, eprops)
	rings = pick(own, near, kinds if not (alt and has_at and held_id < 0 and bp.is_empty()) else {}, centre, eprops, MAX_RINGS)
	_lay()


## How many chunks round the cursor's a turret of range `r` sees its fellows in.
static func window_of(r: float) -> int:
	return clampi(int(ceilf(r / 32.0)) + 1, RADIUS, MAX_CHUNKS)


## The built turrets (and turret ghosts) in the chunks round chunk `c`: [[proto id, pos, dir], ...].
## Read per chunk only when it changed (content_rev).
func turrets_near(c: Vector2i, radius: int, eprops: Dictionary) -> Array:
	var out: Array = []
	var kept := {}
	for dy in range(-radius, radius + 1):
		for dx in range(-radius, radius + 1):
			var at_c := c + Vector2i(dx, dy)
			var cv = world.chunks.get(at_c)
			if cv == null:
				continue
			var seen: Array = _chunks.get(at_c, [])
			if seen.is_empty() or int(seen[0]) != cv.get_instance_id() or int(seen[1]) != int(cv.content_rev):
				var found: Array = []
				for r in cv.entities.values():
					var id := _turret_id(r, eprops)
					if id >= 0:
						found.append([id, r.pos as Vector2, int(r.dir)])
				seen = [cv.get_instance_id(), cv.content_rev, found]
			kept[at_c] = seen
			out.append_array(seen[2])
	_chunks = kept
	return out


## The turret prototype a record is (its ghost's for a ghost), or -1.
func _turret_id(r, eprops: Dictionary) -> int:
	var proto = world.protos.entity(r.proto_id)
	if proto == null or r.extra.has("hid"):
		return -1
	var id := int(r.proto_id)
	if proto.type == "entity-ghost":
		if not r.extra.has("gh"):
			return -1
		id = int(r.extra["gh"])
		proto = world.protos.entity(id)
		if proto == null:
			return -1
	return id if is_turret(str(proto.type)) and reach_of(id, eprops).x > 0.0 else -1


## `own` (the held turret's and a blueprint's rings) and the rings of the turrets `near` of the
## `kinds` (proto id -> true; {}: every kind), the nearest to `centre` first, `cap` in all. A turret
## standing where an own ring is (the held one over a built one) isn't drawn twice.
static func pick(own: Array, near: Array, kinds: Dictionary, centre: Vector2, eprops: Dictionary, cap: int) -> Array:
	var out: Array = own.slice(0, cap)
	if out.size() >= cap:
		return out
	var cand: Array = []
	for t: Array in near:
		if not kinds.is_empty() and not kinds.has(int(t[0])):
			continue
		var p: Vector2 = t[1]
		var dup := false
		for o: Array in own:
			if (o[0] as Vector2).distance_squared_to(p) < 0.01:
				dup = true
				break
		if not dup:
			cand.append([p.distance_squared_to(centre), t])
	cand.sort_custom(func(a: Array, b: Array) -> bool: return float(a[0]) < float(b[0]))
	for e: Array in cand:
		if out.size() >= cap:
			break
		var t: Array = e[1]
		out.append(ring(t[1], reach_of(int(t[0]), eprops), int(t[2])))
	return out


func _clear() -> void:
	rings = []
	_sig = 0
	_mesh.clear_surfaces()
	visible = false


func _lay() -> void:
	_mesh.clear_surfaces()
	builds += 1
	if rings.is_empty():
		visible = false
		return
	var hills_on := GroundHeight.is_on()
	var step := clampf(GroundHeight.tile_step(), 1.0, 2.0) if hills_on else FAR
	var quads := union_rows(rings, minf(step, 2.0))
	if quads.is_empty():
		visible = false
		return
	var lift := HILL_LIFT if hills_on else LIFT
	var arrays: Array = _native().call("build_trapezoid_mesh", quads, lift, step, FILL)
	if arrays.is_empty():
		visible = false
		return
	_mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	visible = true


## The union of the rings as trapezoids that don't overlap (HighlightNative).
static func union_rows(list: Array, band_max := 2.0) -> PackedVector2Array:
	return _native().call("union_rows", list, band_max)


## The area the trapezoids cover (tests).
static func area_of(quads: PackedVector2Array) -> float:
	var a := 0.0
	for i in range(0, quads.size(), 4):
		var top := quads[i + 1].x - quads[i].x
		var bot := quads[i + 2].x - quads[i + 3].x
		a += (top + bot) * 0.5 * (quads[i + 3].y - quads[i].y)
	return a
