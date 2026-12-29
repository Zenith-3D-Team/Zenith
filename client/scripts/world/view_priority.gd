extends RefCounted
## What is drawn nearest first, up to a cap or a range (belt items' models, 3D grass), goes by the
## camera that is drawing when it isn't Zenith's own view round the character: an add-on's camera
## (the Cinematic camera's F8), first person, and the remote view. There the camera can be far from
## the character, or facing away from most of what is round it, so the models and raised grass go
## to what is in front of the camera, nearest it first. In the normal angled view the character
## (or the bridge's square round it) stays the centre, as before.

const GroundHeight := preload("res://scripts/world/ground_height.gd")
const Switches := preload("res://scripts/switches.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

static var _dh_nat: Object = null


static func _nat() -> Object:
	NativeLibrary.ensure()
	if _dh_nat == null and ClassDB.class_exists(&"DistantHorizonNative"):
		_dh_nat = ClassDB.instantiate(&"DistantHorizonNative")
	return _dh_nat

## Tiles outside the view's edges a thing still counts as in view: no pop at the screen's edge.
const MARGIN := 3.0

## Camera-origin chunk cone for add-on / Cinematic cameras (`--camera-cone=off` restores the old
## ground-hit square).
static var camera_cone := Switches.on("--camera-cone")
## Aggressive ground-slab frustum & zoom-in culling (`--tight-cull=off` restores legacy culling).
static var tight_cull := Switches.on("--tight-cull")
## Anchor LODs, contact shadows, far merging and distant horizon around the character during normal play
## (`--lod-anchor=camera` restores legacy camera-anchored LODs and contact fades).
static var char_lod_anchor := not (Switches.has("--lod-anchor=camera"))
## The cone's chunk streaming itself (the world subscribing only to the chunks the add-on camera sees)
## is off by default: it never ran in play. `--camera-cone=on` tries it; `--camera-cone=off` also turns the
## cone's other users (add-on focus point, decoratives, behind-cull) off.
static var cone_streaming := camera_cone and (Switches.has("--camera-cone=on"))
## Scale character-anchored LODs and far-chunk merging with camera zoom distance
## (`--char-lod-zoom=off` restores flat character-anchored LODs).
static var char_lod_zoom := Switches.on("--char-lod-zoom")
const CONE_REACH_MULT := 1.6
const CONE_FOV_PAD_DEG := 12.0
const CONE_MARGIN_TILES := 32.0
const CONE_COLLAR_CHUNKS := 2
const CONE_CHUNK_BOTTOM := -32.0
const CONE_CHUNK_TOP := 64.0
const CONE_MAX_RADIUS := 50


## True when the camera itself should decide (see above). `rig` is camera_rig.gd (untyped: no
## class_name); VR keeps the headset's own rules.
static func camera_led(rig) -> bool:
	if rig == null or not is_instance_valid(rig) or not rig.has_method("taken") or rig.get("vr_view") != null:
		return false  # (tests' stand-ins for the rig have no add-on camera)
	return rig.taken() or bool(rig.first_person) or bool(rig.in_remote)


## True when LODs, contact shadows, far merging and distant horizon should follow the camera rather
## than the character (add-on/free camera, first person, remote view, or --lod-anchor=camera).
static func lod_by_camera(rig) -> bool:
	return not char_lod_anchor or camera_led(rig)


## Distance from the camera to the ground focus point (Vector3(focus.x, 0.0, focus.y)), or 0.0 if invalid.
static func camera_zoom_distance(cam: Camera3D, focus: Vector2) -> float:
	if cam == null or not is_instance_valid(cam):
		return 0.0
	return cam.global_position.distance_to(Vector3(focus.x, 0.0, focus.y))


## The camera's frustum without its far plane (Camera3D.get_frustum(): near, far, left, top, right,
## bottom, normals out), for in_view() on another thread.
static func planes(cam: Camera3D) -> Array[Plane]:
	var out: Array[Plane] = []
	if cam == null or not cam.is_inside_tree():
		return out
	var all := cam.get_frustum()
	for i in all.size():
		if i != 1:
			out.append(all[i])
	return out


## The squared distance from the camera to `p` when `p` is within `margin` tiles of its view (in
## front of the near plane, inside the sides), INF otherwise.
static func view_distance_sq(p: Vector3, cam_pos: Vector3, frustum: Array[Plane], margin: float) -> float:
	for pl in frustum:
		if pl.distance_to(p) > margin:
			return INF
	return cam_pos.distance_squared_to(p)


## The cap nearest first: for each distance (squared; INF never counts), whether it gets a model.
## Those that have one (`models`, 1) keep it within `slack` tiles past the cap's edge, so things at
## the edge don't flip back and forth. Under the cap every counted one does.
static func choose(dists: PackedFloat32Array, models: PackedByteArray, cap: int, slack: float) -> PackedByteArray:
	return _nat().call("view_choose", dists, models, cap, slack)


## Where 3D grass is centred: the character in the normal view; in front of the camera when it
## leads, the range's middle half a range ahead of the nearest ground it sees, so what is close in
## front stands up first and little is spent behind it.
static func grass_centre(rig, cam: Camera3D, character: Vector2, grass_range: float) -> Vector2:
	if not camera_led(rig) or cam == null or not cam.is_inside_tree():
		return character
	var t := cam.global_transform
	var forward := -t.basis.z
	var flat := Vector2(forward.x, forward.z)
	flat = flat.normalized() if flat.length() > 0.01 else Vector2(t.basis.y.x, t.basis.y.z).normalized()
	# The nearest ground in view: under the bottom middle of the screen, or under the camera.
	var near := Vector2(t.origin.x, t.origin.z)
	var size := cam.get_viewport().get_visible_rect().size
	var o := cam.project_ray_origin(Vector2(size.x * 0.5, size.y))
	var d := cam.project_ray_normal(Vector2(size.x * 0.5, size.y))
	if d.y < -0.01 and o.y > 0.0:
		var hit := o + d * (-o.y / d.y)
		near = Vector2(hit.x, hit.z)
	return near + flat * grass_range * 0.5


## Cone reach radius in chunks (~1.6x view_radius, capped at min(50, max_sub_radius)).
static func cone_radius(view_radius: int, max_sub_radius: int) -> int:
	var cap: int = mini(CONE_MAX_RADIUS, max_sub_radius) if max_sub_radius > 0 else CONE_MAX_RADIUS
	return clampi(roundi(float(view_radius) * CONE_REACH_MULT), mini(view_radius, cap), cap)


## Outward-facing frustum planes for `cam` padded wider than the player's FOV (`pad_deg`, `margin`).
static func cone_planes(cam: Camera3D, vp_size: Vector2, far_tiles: float, pad_deg := CONE_FOV_PAD_DEG, margin := CONE_MARGIN_TILES) -> Array[Plane]:
	var out: Array[Plane] = []
	if cam == null:
		return out
	var raw: Array = _nat().call("cone_planes", cam, vp_size, far_tiles, pad_deg, margin)
	out.assign(raw)
	return out


## Whether the AABB `[lo, hi]` intersects the cone bounded by outward-facing `planes`.
static func cone_box_in_view(planes: Array[Plane], lo: Vector3, hi: Vector3) -> bool:
	for p: Plane in planes:
		var n := p.normal
		var nearest := Vector3(lo.x if n.x > 0.0 else hi.x, lo.y if n.y > 0.0 else hi.y, lo.z if n.z > 0.0 else hi.z)
		if p.distance_to(nearest) > 0.0:
			return false
	return true


## Height range (tiles) a chunk's box spans for the cone test: the fixed room for buildings and trees, grown by
## what the Terrain Elevation add-on's hills lift or sink the ground (GroundHeight's range; flat: unchanged).
static func cone_chunk_range() -> Vector2:
	var lift := GroundHeight.lift_range()
	return Vector2(CONE_CHUNK_BOTTOM + minf(lift.x, 0.0), CONE_CHUNK_TOP + maxf(lift.y, 0.0))


## cone_chunk_range() for chunk `c` alone: grown by the hills under it (GroundHeight.lift_range_in; the field's
## range with --hill-bounds=field).
static func cone_chunk_range_at(c: Vector2i) -> Vector2:
	var lift := GroundHeight.lift_range_in(Rect2(c.x * 32.0, c.y * 32.0, 32.0, 32.0))
	return Vector2(CONE_CHUNK_BOTTOM + lift.x, CONE_CHUNK_TOP + lift.y)


## Chunks in `ring_offsets` (sorted nearest first) within `cone_r` that overlap the padded camera cone,
## its `±CONE_COLLAR_CHUNKS` lens collar, or (when `lead` is non-zero) the ±1 neighborhood of `lead`.
static func cone_chunks(cam: Camera3D, vp_size: Vector2, ring_offsets: Array, cone_r: int, max_subs: int, lead := Vector2i.ZERO) -> Array:
	if cam == null or cone_r < 0 or max_subs <= 0:
		return []
	var collar := mini(CONE_COLLAR_CHUNKS, cone_r)
	var y_range := cone_chunk_range()
	var per_chunk := GroundHeight.is_on() and GroundHeight.hill_blocks and GroundHeight._blocks() != null and GroundHeight._on
	return _nat().call("cone_chunks", cam, vp_size, ring_offsets, cone_r, max_subs, collar, y_range, per_chunk,
		GroundHeight._g_b0, GroundHeight._g_n, GroundHeight._g_range,
		GroundHeight._fading, GroundHeight._p_on, GroundHeight._p_b0, GroundHeight._p_n, GroundHeight._p_range, lead)


## Live-entity focus anchored smoothly in the near cone ahead of the camera without horizon snaps.
static func addon_focus_point(cam_xf: Transform3D, entity_radius: float) -> Vector2:
	var o := cam_xf.origin
	var cam_xz := Vector2(o.x, o.z)
	var d := -cam_xf.basis.z
	var flat := Vector2(d.x, d.z)
	var flat_len := flat.length()
	if flat_len <= 1e-4:
		return cam_xz
	var max_ahead := clampf(entity_radius * 0.75, 48.0, 160.0)
	var ahead: float
	if d.y < -1e-4 and o.y > 0.0:
		var ground_ahead := (o.y / -d.y) * flat_len
		ahead = minf(ground_ahead, max_ahead)
	else:
		ahead = max_ahead * flat_len
	return cam_xz + (flat / flat_len) * ahead


## Returns [Vector2(x, z), depth_t] pairs where camera frustum corner and top/bottom edge rays
## pass through the ground vertical slab [y_lo, y_hi], clamped to [cam.near, max_far].
static func ground_slab_points(cam: Camera3D, max_far: float, y_pad_lo := -4.0, y_pad_hi := 20.0) -> Array:
	if cam == null:
		return []
	var hr: Vector2 = GroundHeight.lift_range()
	return _nat().call("ground_slab_points", cam, max_far, hr.x + y_pad_lo, hr.y + y_pad_hi)


## Tight 2D XZ ground rectangle enclosing the camera's ground-slab intersection, expanded by `pad`.
static func ground_view_rect(cam: Camera3D, max_far: float, pad := 0.0, y_pad_lo := -4.0, y_pad_hi := 16.0) -> Rect2:
	if cam == null:
		return Rect2()
	var hr: Vector2 = GroundHeight.lift_range()
	return _nat().call("ground_view_rect", cam, max_far, pad, hr.x + y_pad_lo, hr.y + y_pad_hi)


## The live inserter radius a view wants (focus `ir`, world.gd --live-inserter-radius=view): margin, step,
## bounds (tiles), and how far from the camera its ground is looked for (past the furthest zoom, 400; the
## result is cut to LIVE_IR_MAX: 64, 0.3.1's old fixed square, so zoomed out and first person never track more).
const LIVE_IR_MARGIN := 8.0
const LIVE_IR_STEP := 8
const LIVE_IR_MIN := 16
const LIVE_IR_MAX := 64
const LIVE_IR_FAR := 1000.0
## Seconds a smaller `ir` must stay wanted before it is sent (a larger one goes at once), so first person
## turning its head doesn't flip the bridge's square back and forth (GONE/SYNC churn).
const LIVE_IR_SHRINK_HOLD := 1.0


## `ir` for `cam` round `focus`: live_ir_for_rect of its visible ground; -1 with no camera or no ground.
static func live_ir(cam: Camera3D, focus: Vector2) -> int:
	if cam == null:
		return -1
	return live_ir_for_rect(focus, ground_view_rect(cam, LIVE_IR_FAR, 0.0, -4.0, 16.0))


## `ir` for a view showing `rect` (ground, tiles) round `focus`: the square (Chebyshev) distance to its
## farthest corner, as the bridge's live square is one, plus the margin, a step up, clamped; -1 for no rect.
static func live_ir_for_rect(focus: Vector2, rect: Rect2) -> int:
	if rect.size.x <= 0.0 and rect.size.y <= 0.0:
		return -1
	var d := maxf(maxf(absf(rect.position.x - focus.x), absf(rect.end.x - focus.x)),
		maxf(absf(rect.position.y - focus.y), absf(rect.end.y - focus.y)))
	var stepped := int(ceilf((d + LIVE_IR_MARGIN) / float(LIVE_IR_STEP))) * LIVE_IR_STEP
	return clampi(stepped, LIVE_IR_MIN, LIVE_IR_MAX)


## Hysteresis on the `ir` sent: `sent` the last sent, `want` the view's now, `low_for` how long a smaller one
## has been wanted, `dt` the time since the last call. Returns [ir to send, new low_for]: a larger (or the
## first, or none) at once; a smaller only once it has been wanted LIVE_IR_SHRINK_HOLD in a row.
static func live_ir_settle(sent: int, want: int, low_for: float, dt: float) -> Array:
	if sent < 0 or want < 0 or want >= sent:
		return [want, 0.0]
	var t := low_for + dt
	if t >= LIVE_IR_SHRINK_HOLD - 1e-4:
		return [want, 0.0]
	return [sent, t]


## View-driven belt simulation/icon radius (`--belt-radius=view`, belt_lanes.gd): margin, step, floor,
## first-person cap (tiles), far ray limit, and shrink hold (seconds).
const BELT_VIEW_MARGIN := 12.0
const BELT_VIEW_STEP := 16
const BELT_VIEW_MIN := 32
const BELT_VIEW_FIRST_PERSON_MAX := 128
const BELT_VIEW_FAR := 1000.0
const BELT_VIEW_SHRINK_HOLD := 1.5


## Belt radius for `rect` (ground, tiles) round `focus`, clamped to [BELT_VIEW_MIN, max_r]; -1 for no rect.
static func belt_radius_for_rect(focus: Vector2, rect: Rect2, max_r: int) -> int:
	if rect.size.x <= 0.0 and rect.size.y <= 0.0:
		return -1
	var d := maxf(maxf(absf(rect.position.x - focus.x), absf(rect.end.x - focus.x)),
		maxf(absf(rect.position.y - focus.y), absf(rect.end.y - focus.y)))
	var stepped := int(ceilf((d + BELT_VIEW_MARGIN) / float(BELT_VIEW_STEP))) * BELT_VIEW_STEP
	return clampi(stepped, BELT_VIEW_MIN, maxi(BELT_VIEW_MIN, max_r))


## Belt radius for `cam` round `focus`: calls ground_view_rect() directly (never belt_items._view_rect());
## -1 with no valid camera or no ground. First person caps to BELT_VIEW_FIRST_PERSON_MAX.
static func belt_radius(cam: Camera3D, focus: Vector2, max_r: int, first_person := false) -> int:
	if cam == null or not is_instance_valid(cam) or not cam.is_inside_tree():
		return -1
	var cap := mini(max_r, BELT_VIEW_FIRST_PERSON_MAX) if first_person else max_r
	return belt_radius_for_rect(focus, ground_view_rect(cam, BELT_VIEW_FAR, 0.0, -4.0, 16.0), cap)


## Hysteresis on the view-driven belt radius: grows immediately (and snaps on first valid reading), holds
## `current` while `want` stays smaller for BELT_VIEW_SHRINK_HOLD seconds, keeps `current` if `want < 0`.
static func belt_radius_settle(current: int, want: int, low_for: float, dt: float) -> Array:
	if want < 0:
		return [current, 0.0]
	if current < 0 or want >= current:
		return [want, 0.0]
	var t := low_for + dt
	if t >= BELT_VIEW_SHRINK_HOLD - 1e-4:
		return [want, 0.0]
	return [current, t]
