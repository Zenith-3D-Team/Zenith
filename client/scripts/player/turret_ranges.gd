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

## The world (world.gd), untyped so the tests can load this without the autoloads world.gd needs.
var world
## What is drawn: [[centre Vector2, range, min range, turn range (1 all round), direction], ...] (tests).
var rings: Array = []
## Times the mesh was laid (tests: a still cursor lays it once).
var builds := 0

var _mesh := ImmediateMesh.new()
var _sig := 0
var _chunks := {}  # Vector2i -> [ChunkView's instance id, content_rev, [[proto id, pos, dir], ...]]: its turrets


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
	_mesh.surface_begin(Mesh.PRIMITIVE_TRIANGLES)
	for i in range(0, quads.size(), 4):
		_quad(quads[i], quads[i + 1], quads[i + 2], quads[i + 3], lift, step)
	_mesh.surface_end()
	visible = true


## A trapezoid a (top left), b (top right), c (bottom right), d (bottom left), cut across into pieces
## no wider than `step` on hills so it rides on them.
func _quad(a: Vector2, b: Vector2, c: Vector2, d: Vector2, lift: float, step: float) -> void:
	var n := clampi(int(ceilf(maxf(b.x - a.x, c.x - d.x) / step)), 1, 64) if step < FAR else 1
	for i in n:
		var t0 := float(i) / n
		var t1 := float(i + 1) / n
		var p0 := a.lerp(b, t0)
		var p1 := a.lerp(b, t1)
		var q1 := d.lerp(c, t1)
		var q0 := d.lerp(c, t0)
		for p in [p0, p1, q1, p0, q1, q0]:
			_mesh.surface_set_color(FILL)
			_mesh.surface_add_vertex(Vector3(p.x, lift, p.y))


## The union of the rings as trapezoids that don't overlap: rows `band` high at most (finer for small
## rings), each row's spans of every ring (outer chord less the min range's, cut to the sector) merged.
## Four corners a trapezoid, as _quad takes them.
static func union_rows(list: Array, band_max := 2.0) -> PackedVector2Array:
	var out := PackedVector2Array()
	if list.is_empty():
		return out
	var top := FAR
	var bottom := -FAR
	var r_max := 0.0
	for rg: Array in list:
		var c: Vector2 = rg[0]
		var r := float(rg[1])
		top = minf(top, c.y - r)
		bottom = maxf(bottom, c.y + r)
		r_max = maxf(r_max, r)
	var band := clampf(r_max / 96.0, 0.25, maxf(band_max, 0.25))
	var y0 := top
	while y0 < bottom - 0.0001:
		var y1 := minf(y0 + band, bottom)
		var ym := (y0 + y1) * 0.5
		var spans: Array = []
		for rg: Array in list:
			_ring_spans(rg, y0, ym, y1, spans)
		if not spans.is_empty():
			spans.sort_custom(func(a: Array, b: Array) -> bool: return (a[0] as Vector3).y < (b[0] as Vector3).y)
			var left: Vector3 = spans[0][0]
			var right: Vector3 = spans[0][1]
			for i in range(1, spans.size()):
				var l: Vector3 = spans[i][0]
				var r: Vector3 = spans[i][1]
				# Touching on any of the row's three lines (two rings' edges may cross inside the row):
				# one span, each line's widest.
				if l.y <= right.y or l.x < right.x - 0.0001 or l.z < right.z - 0.0001:
					left = left.min(l)
					right = right.max(r)
				else:
					_emit(out, left, right, y0, y1)
					left = l
					right = r
			_emit(out, left, right, y0, y1)
		y0 = y1
	return out


static func _emit(out: PackedVector2Array, l: Vector3, r: Vector3, y0: float, y1: float) -> void:
	var lt := l.x
	var rt := r.x
	if lt > rt:
		lt = (lt + rt) * 0.5
		rt = lt
	var lb := l.z
	var rb := r.z
	if lb > rb:
		lb = (lb + rb) * 0.5
		rb = lb
	out.append(Vector2(lt, y0))
	out.append(Vector2(rt, y0))
	out.append(Vector2(rb, y1))
	out.append(Vector2(lb, y1))


## A ring's spans on the row through ym (y0 to y1): [[left, right], ...], each end Vector3(x at y0, at ym,
## at y1) so the row's trapezoid follows the circle.
static func _ring_spans(rg: Array, y0: float, ym: float, y1: float, spans: Array) -> void:
	var c: Vector2 = rg[0]
	var big := float(rg[1])
	var small := float(rg[2])
	var turn := float(rg[3])
	var dy := ym - c.y
	if absf(dy) >= big:
		return
	var outer := [Vector3(_chord(c, big, y0, -1.0), _chord(c, big, ym, -1.0), _chord(c, big, y1, -1.0)),
		Vector3(_chord(c, big, y0, 1.0), _chord(c, big, ym, 1.0), _chord(c, big, y1, 1.0))]
	var parts: Array = []
	if small > 0.0 and absf(dy) < small:
		var il := Vector3(_chord(c, small, y0, -1.0), _chord(c, small, ym, -1.0), _chord(c, small, y1, -1.0))
		var ir := Vector3(_chord(c, small, y0, 1.0), _chord(c, small, ym, 1.0), _chord(c, small, y1, 1.0))
		parts = [[outer[0], il], [ir, outer[1]]]
	else:
		parts = [outer]
	if turn >= 1.0:
		spans.append_array(parts)
		return
	# The sector: between the rays half the turn range either side of its facing.
	var face := Vector2(0, -1).rotated(-Wire.direction_yaw(int(rg[4])))
	var half := turn * PI
	var d0 := face.rotated(-half)
	var d1 := face.rotated(half)
	var h1 := _half_plane(c, d0, 1.0, y0, ym, y1)
	var h2 := _half_plane(c, d1, -1.0, y0, ym, y1)
	var wedge: Array = []
	if turn <= 0.5:
		var both := _cut(h1, h2)
		if not both.is_empty():
			wedge.append(both)
	else:
		for h: Array in [h1, h2]:
			if not h.is_empty():
				wedge.append(h)
	for p: Array in parts:
		for w: Array in wedge:
			var s := _cut(p, w)
			if not s.is_empty():
				spans.append(s)


## The x where a circle round c of radius r crosses row y, on the `side` (-1 left, 1 right); its middle
## past the top or bottom.
static func _chord(c: Vector2, r: float, y: float, side: float) -> float:
	var d := y - c.y
	return c.x + side * sqrt(maxf(r * r - d * d, 0.0))


## The x range on rows y0, ym, y1 of the points v (from c) with cross(u, v) * s >= 0: [left, right]
## (open ends at +-FAR), or [] when none of the middle row is.
static func _half_plane(c: Vector2, u: Vector2, s: float, y0: float, ym: float, y1: float) -> Array:
	var dy := ym - c.y
	var lo := Vector3(-FAR, -FAR, -FAR)
	var hi := Vector3(FAR, FAR, FAR)
	if absf(u.y) < 1e-6:
		return [lo, hi] if u.x * dy * s >= 0.0 else []
	var edge := Vector3(c.x + u.x * (y0 - c.y) / u.y, c.x + u.x * dy / u.y, c.x + u.x * (y1 - c.y) / u.y)
	# cross(u, v) = u.x * dy - u.y * (x - c.x): rises with x when -u.y * s > 0.
	return [edge, hi] if -u.y * s > 0.0 else [lo, edge]


## Two spans' overlap on the middle row, [] when none.
static func _cut(a: Array, b: Array) -> Array:
	if a.is_empty() or b.is_empty():
		return []
	# Row by row (top, middle, bottom): the larger left end and the smaller right one.
	var l: Vector3 = (a[0] as Vector3).max(b[0] as Vector3)
	var r: Vector3 = (a[1] as Vector3).min(b[1] as Vector3)
	return [l, r] if l.y < r.y else []


## The area the trapezoids cover (tests).
static func area_of(quads: PackedVector2Array) -> float:
	var a := 0.0
	for i in range(0, quads.size(), 4):
		var top := quads[i + 1].x - quads[i].x
		var bot := quads[i + 2].x - quads[i + 3].x
		a += (top + bot) * 0.5 * (quads[i + 3].y - quads[i].y)
	return a
