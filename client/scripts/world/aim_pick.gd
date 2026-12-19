extends RefCounted
## What a view ray meets first among the world's entities (K7, owner: "first person should target
## the object and not have to look at the ground"). The angled view picks what is under the mouse's
## ground point (world.gd pick()), as Factorio does from above; in first person that meant looking
## down at a machine's foot to act on it, and a belt behind a chest was picked through the chest.
## Here each entity is its Factorio selection box raised from the ground under it to the height its
## model is drawn, and the nearest box the ray enters wins, as a shooter picks.
##
## No physics bodies: models are MultiMesh instances. The ray walks world.gd's pick index (the
## PICK_CELL squares each selection box touches) square by square, nearest first, and stops once
## the next square starts past the best hit, so a frame tests only the entities along the ray.

const WorldMirror := preload("res://scripts/world/world.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")
const ChunkView := preload("res://scripts/world/chunk_view.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const Visuals := preload("res://scripts/world/visuals.gd")
const GroundHeight := preload("res://scripts/world/ground_height.gd")
const Switches := preload("res://scripts/switches.gd")

## Reusable physics raycast objects for Godot 4.8's zero-alloc `intersect_ray_into`.
static var _ray_query: PhysicsRayQueryParameters3D = null
static var _ray_result: RefCounted = null

## Things that lie under everything else (ore, tile ghosts) are this high, so what stands on them is
## met first; a remnant is the building flattened (model_library.gd REMNANT_SQUASH).
const FLAT := 0.05
const REMNANT := 0.3
## Hits this close (tiles along the ray) count as one place: the smaller box wins, as in pick().
const TIE := 0.01

## Prototype name -> its model's top (tiles), once its model is in.
static var _heights := {}
static var _synced_store_id := 0
static var _synced_cache_n := -1
static var _synced_proto_ver := -1


## Mirrors any newly cached model heights into WorldStoreNative so C++ pick_ray and stand_height_at
## use exact model AABB tops.
static func sync_heights(world: WorldMirror) -> void:
	if world == null or world._store == null:
		return
	world._sync_protos()
	var sid: int = world._store.get_instance_id()
	var cache_n: int = ModelLibrary._cache.size()
	var pver: int = world.protos.version
	if sid == _synced_store_id and cache_n == _synced_cache_n and pver == _synced_proto_ver:
		return
	_synced_store_id = sid
	_synced_cache_n = cache_n
	_synced_proto_ver = pver
	for p: ProtoDB.EntityProto in world.protos.entities.values():
		if p == null or ModelLibrary.hidden(p.name):
			continue
		if p.type == "resource" or p.type == "tile-ghost" or ModelLibrary.REMNANT_TYPES.has(p.type):
			continue
		var h := -1.0
		var known: Variant = _heights.get(p.name)
		if known != null:
			h = float(known)
		else:
			var mesh: Mesh = ModelLibrary._cache.get(p.name)
			if mesh != null:
				h = maxf(mesh.get_aabb().end.y, FLAT)
				_heights[p.name] = h
		if h >= 0.0:
			world._store.set_proto_height(p.id, h)


## The entity the ray from `from` along `dir` meets first within `limit` tiles of it:
## [Rec, distance along the ray, the point hit (Vector3), the face's outward normal (Vector3), its
## selection rect (Rect2)], or []. A box the ray starts in is passed over (the eye in a tree's box,
## standing by its trunk).
static func pick(world: WorldMirror, from: Vector3, dir: Vector3, limit: float) -> Array:
	if world == null or limit <= 0.0:
		return []
	if world._store != null and world._store.entity_count() > 0:
		sync_heights(world)
		var gh_cb := Callable(GroundHeight, &"at") if GroundHeight.is_on() else Callable()
		var hit: Array = world._store.pick_ray(from, dir, limit, gh_cb)
		if hit.is_empty():
			return []
		var rec: WorldMirror.Rec = world._rec_from_store_id(int(hit[0]))
		if rec == null:
			return []
		return [rec, hit[1], hit[2], hit[3], hit[4]]
	return []


## How tall an entity is drawn (tiles above the ground under it): its model's top once the model is
## in (a ghost: what it will build), else the placeholder's (visuals.gd); 0 for what isn't drawn.
static func height_of(world: WorldMirror, r: WorldMirror.Rec) -> float:
	var proto: ProtoDB.EntityProto = world.protos.entity(r.proto_id)
	if proto == null or ModelLibrary.hidden(proto.name):
		return 0.0
	if proto.type == "entity-ghost" and r.extra.has("gh"):
		var inner: ProtoDB.EntityProto = world.protos.entity(int(r.extra["gh"]))
		if inner != null:
			proto = inner
	if proto.type == "resource" or proto.type == "tile-ghost":
		return FLAT
	if ModelLibrary.REMNANT_TYPES.has(proto.type):
		return REMNANT
	var known = _heights.get(proto.name)
	if known != null:
		return float(known)
	# Only a model already read: asking for one here could read it on the main thread.
	var mesh: Mesh = ModelLibrary._cache.get(proto.name)
	if mesh == null:
		return Visuals.height_for(proto)
	var h := maxf(mesh.get_aabb().end.y, FLAT)
	_heights[proto.name] = h
	return h


## A ray against a box (lo, hi corners): [distance along `dir` where it enters, the outward normal
## of the face it enters through], or [] when it misses, the box is behind or the ray starts in it.
static func ray_box(from: Vector3, dir: Vector3, lo: Vector3, hi: Vector3) -> Array:
	var t0 := -INF
	var t1 := INF
	var normal := Vector3.ZERO
	for axis in 3:
		var o: float = from[axis]
		var d: float = dir[axis]
		if absf(d) < 1e-9:
			if o < lo[axis] or o > hi[axis]:
				return []
			continue
		var a: float = (lo[axis] - o) / d
		var b: float = (hi[axis] - o) / d
		var n := -1.0  # going up the axis it comes in through the low face
		if a > b:
			var swap := a
			a = b
			b = swap
			n = 1.0
		if a > t0:
			t0 = a
			normal = Vector3.ZERO
			normal[axis] = n
		t1 = minf(t1, b)
		if t0 > t1:
			return []
	if t0 < 0.0:
		return []
	return [t0, normal]


## True when Godot 4.8's zero-alloc `intersect_ray_into` is used (`--raycast-into`, not `=off`).
static func raycast_into_active() -> bool:
	return Switches.on("--raycast-into")


static func _ensure_ray_query() -> PhysicsRayQueryParameters3D:
	if _ray_query == null:
		_ray_query = PhysicsRayQueryParameters3D.new()
	return _ray_query


static func _ensure_ray_result() -> RefCounted:
	if _ray_result == null:
		_ray_result = ClassDB.instantiate(&"PhysicsIntersectRayResult3D") as RefCounted
	return _ray_result


## Zero-allocation physics raycast into caller-owned `out` Dictionary (Godot 4.8's `intersect_ray_into`),
## or `intersect_ray` as before with `--raycast-into=off`.
static func physics_raycast_into(space_state: Object, from: Vector3, to: Vector3, out: Dictionary, collision_mask: int = 0xFFFFFFFF, exclude: Array[RID] = []) -> bool:
	out.clear()
	if space_state == null:
		return false
	var q := _ensure_ray_query()
	q.from = from
	q.to = to
	q.collision_mask = collision_mask
	q.exclude = exclude
	if raycast_into_active():
		var res := _ensure_ray_result()
		var hit: bool = bool(space_state.call(&"intersect_ray_into", q, res))
		if not hit:
			return false
		out["position"] = res.get(&"position")
		out["normal"] = res.get(&"normal")
		out["collider_id"] = int(res.get(&"collider_id"))
		out["collider"] = res.get(&"collider")
		out["rid"] = res.get(&"collider_rid")
		out["shape"] = int(res.get(&"collider_shape"))
		out["face_index"] = int(res.get(&"collider_face_index"))
		return true
	var fallback_res: Variant = space_state.call(&"intersect_ray", q)
	if fallback_res is Dictionary and not (fallback_res as Dictionary).is_empty():
		out.merge(fallback_res as Dictionary, true)
		return true
	return false


## Convenience physics raycast returning a Dictionary (or `{}` on miss).
static func physics_raycast(space_state: Object, from: Vector3, to: Vector3, collision_mask: int = 0xFFFFFFFF, exclude: Array[RID] = []) -> Dictionary:
	var out: Dictionary = {}
	physics_raycast_into(space_state, from, to, out, collision_mask, exclude)
	return out
