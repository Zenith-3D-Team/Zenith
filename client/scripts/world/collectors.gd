extends Node3D
## Asteroid collectors' arms as Factorio moves them (F3): each arm's grabber head flies straight
## at an asteroid chunk in the collector's catch circle at the arm's speed, closes on it, and is
## pulled back in with it; the chain of links strings out behind the head, bending from the
## intake towards it.
##
## 2.1.23 shows scripts nothing of the arms (collectors.lua), so the head's target is picked here
## as Factorio does from the chunks the mod sends (`ach`, ui_model.asteroid_chunks): one its
## filters take inside the circle (collection_radius 7.5 round a point 5 tiles in front), the
## nearest; the head reaches it after distance / speed, which is when the game takes the chunk
## (measured: 0.2 tiles a tick from the collector, back to 1.5 tiles from its centre). The mod's
## `acol` gives each collector's arms, speed, filters and whether its arms move, and `g` the
## chunks really caught: an arm that went for another one turns to the caught one at double
## speed, so the picture never disagrees with the game for long.
##
## anim.gd hands every part of the model's arm (anim_reach_collector_*: head, two fingers, 24
## links) to part_transform() each frame. Collectors of better quality have more arms: the first
## is the model's own parts, the others are drawn here with the same meshes.

const ModelLibrary := preload("res://scripts/world/model_library.gd")
const Rockets := preload("res://scripts/world/rockets.gd")
const Switches := preload("res://scripts/switches.gd")
const Wire := preload("res://scripts/util/wire.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

const CATCH_RADIUS := 7.5
const CATCH_OFFSET := 5.0
const HEAD_RADIUS := 0.6     # the head grabs a chunk this close (head_collection_radius)
const DEFAULT_SPEED := 0.2   # tiles a tick, arm_speed_base
const CATCH_UP := 2.0        # how much faster an arm turns to a chunk the game says it caught
const CHUNK_HEIGHT := 0.6    # rockets.gd draws the chunks this high
const CHUNK_SCALE := 0.45
## Where the head rests and the links are stowed in the model (tools/models/space_platform.py
## HEAD_REST, LINK_REST in Blender's x, y, z).
const HEAD_REST := Vector3(0.02, 1.15, -1.5)
const LINK_PITCH := 0.45     # a link's length along the chain
const LINK_STRETCH := 1.6    # links stretch this much at most before gaps open between them
const LINKS := 24
const LINK_PREFIX := "reach_collector_link_"
const CLAW_OPEN := 0.75      # radians each finger turns out, fully open
const RELEASE_AFTER := 0.5   # seconds a chunk may stay listed after its grab before it counts as missed

## `--collector-cache=off`: every part's transform worked out from scratch each frame and every extra arm's
## instance written each frame, as before. On (the default): an arm's curve is worked out once a frame and its
## parts' transforms kept while its head, fingers and collector stand as they were (a resting or holding arm
## costs a lookup), and extra arms' instances are written only where they changed. Same transforms either way.
static var cache_on: bool = Switches.on("--collector-cache")

enum { IDLE, REACH, BACK }


class Arm:
	var arm_id := -1
	var state := IDLE
	var head := Vector3.ZERO      # world
	var target = null             # the chunk (ui_model.asteroid_chunks entry) it reaches for
	var fixed_at := Vector2.INF   # a caught chunk's place from `g` it turns to, else INF
	var fixed_name := ""
	var carry := ""               # the chunk's name while it holds one
	var carry_at := 0.0           # _time it grabbed it
	var carry_from := Vector2.ZERO  # where, and how the chunk was moving (to find it in later lists)
	var carry_vel := Vector2.ZERO
	var open := 0.0               # fingers, 0 closed to 1 open
	var tangent := Vector3.FORWARD  # the head's heading, world


class Collector:
	var unit := 0
	var arms := 1
	var speed := DEFAULT_SPEED * 60.0  # tiles a second
	var moving := true
	var folded := false            # switched off: the arms go home and stay there (G10)
	var filters: Array = []
	var known := false             # an `acol` row arrived for it
	var base := Transform3D.IDENTITY
	var frame := -1                # the frame it was last stepped in
	var list: Array = []           # Arm
	var held: Array = []           # MeshInstance3D per arm: the chunk it holds


var model   # ui_model.gd: asteroid_chunks
var world   # world.gd: working states, for collectors no `acol` has described yet

var _collectors := {}  # unit -> Collector
var _time := 0.0
var _chunk_meshes := {}  # chunk name -> Mesh
## Extra arms (quality collectors): part kind -> {"mm": MultiMesh, "xf": [Transform3D], "custom": [Color]}
var _extra := {}
var _extra_frame := -1
var _last_list_msec := 0  # when the chunk list before this one arrived
var _nat: RefCounted = null


func _init() -> void:
	_ensure_native()


func _ensure_native() -> RefCounted:
	if _nat == null and NativeLibrary.ensure() and ClassDB.class_exists(&"AnimNative"):
		_nat = ClassDB.instantiate(&"AnimNative")
	return _nat


func _ready() -> void:
	if model != null and model.has_signal("asteroid_chunks_changed"):
		model.asteroid_chunks_changed.connect(_on_chunks)


func reset() -> void:
	for c: Collector in _collectors.values():
		for h in c.held:
			(h as Node).queue_free()
	_collectors.clear()
	if _ensure_native() != null:
		_nat.collector_clear_arms()
	for e in _extra.values():
		(e["mm"] as MultiMesh).visible_instance_count = 0


## `acol`: the collectors' arms, speeds, filters and whether they move (`l`); chunks caught (`g`).
func handle(msg: Dictionary) -> void:
	if msg.has("l"):
		var seen := {}
		for r in Wire.array(msg.get("l")):
			if not (r is Array and r.size() >= 5):
				continue
			var c := _collector(int(r[0]))
			c.arms = maxi(1, int(r[1]))
			c.speed = int(r[2]) / 1000.0 * 60.0
			c.moving = int(r[3]) == 1
			c.folded = int(r[3]) == 2
			c.filters = Wire.array(r[4]).map(func(f) -> String: return str(f))
			c.known = true
			seen[c.unit] = true
		for unit in _collectors.keys():
			if not seen.has(unit) and (_collectors[unit] as Collector).known:
				_forget(unit)
	for g in Wire.array(msg.get("g")):
		if g is Array and g.size() >= 4:
			_caught(int(g[0]), str(g[1]), Vector2(int(g[2]), int(g[3])) / 256.0)


## Batch step & MultiMesh transform packing for an entire collector part group (called by anim.gd).
func step_group(group, delta: float) -> void:
	var n: int = group.keys.size()
	if n == 0:
		return
	var part: ModelLibrary.AnimPart = group.part
	var pk := _part_kind_id(part)
	var frame := Engine.get_process_frames()
	if frame != _extra_frame:
		_flush_extra()
		_extra_frame = frame
	var arm_ids := PackedInt32Array()
	arm_ids.resize(n)
	var heads := PackedVector3Array()
	heads.resize(n)
	var opens := PackedFloat64Array()
	opens.resize(n)
	var arm0_list: Array = []
	arm0_list.resize(n)
	for i in n:
		var unit := int(group.units[i])
		var base: Transform3D = group.bases[i]
		var c := _collector(unit)
		c.base = base
		if c.frame != frame:
			c.frame = frame
			_step(c, delta)
		var a0: Arm = c.list[0]
		arm0_list[i] = a0
		arm_ids[i] = a0.arm_id
		heads[i] = a0.head
		opens[i] = a0.open
		for j in range(1, mini(c.arms, c.list.size())):
			_queue_extra(part, base * _arm_transform(c, c.list[j], part), group.customs[i])
	var mm_rid: MultiMesh = group.mm
	var tans: PackedVector3Array = _ensure_native().collector_pack_group(arm_ids, group.bases, heads,
		opens, group.drawn, mm_rid, int(pk[0]), int(pk[1]), part.pivot, part.pivot.affine_inverse(), cache_on)
	for i in mini(n, tans.size()):
		(arm0_list[i] as Arm).tangent = tans[i]


## A part of a collector's arm, turned to where the first arm has it now (model space, after
## `base`). The first call for a collector in a frame moves its arms on.
func part_transform(unit: int, part: ModelLibrary.AnimPart, base: Transform3D, delta: float, custom := Color(0, 0, 0, 1)) -> Transform3D:
	var c := _collector(unit)
	c.base = base
	var frame := Engine.get_process_frames()
	if c.frame != frame:
		c.frame = frame
		_step(c, delta)
	if frame != _extra_frame:
		_flush_extra()
		_extra_frame = frame
	for i in range(1, mini(c.arms, c.list.size())):
		_queue_extra(part, base * _arm_transform(c, c.list[i], part), custom)
	return _arm_transform(c, c.list[0], part)


## Moves a collector's arms on by `delta` seconds (part_transform does this once a frame).
func advance(unit: int, base: Transform3D, delta: float) -> void:
	var c := _collector(unit)
	c.base = base
	c.frame = Engine.get_process_frames()
	_step(c, delta)


## Where an arm's head is (world), for tests and looking at.
func head_of(unit: int, arm := 0) -> Vector3:
	var c: Collector = _collectors.get(unit)
	return (c.list[arm] as Arm).head if c != null and arm < c.list.size() else Vector3.INF


## An arm's state: "idle", "reach" or "back", and what it holds ("" for nothing).
func arm_state(unit: int, arm := 0) -> Array:
	var c: Collector = _collectors.get(unit)
	if c == null or arm >= c.list.size():
		return ["", ""]
	var a: Arm = c.list[arm]
	return [["idle", "reach", "back"][a.state], a.carry]


func _process(delta: float) -> void:
	_time += delta
	# Extra arms of collectors anim.gd stopped handing over (out of range) aren't drawn stale.
	if Engine.get_process_frames() - _extra_frame > 2:
		_flush_extra()


# --- arms -------------------------------------------------------------------------------------

func _collector(unit: int) -> Collector:
	var c: Collector = _collectors.get(unit)
	if c == null:
		c = Collector.new()
		c.unit = unit
		_collectors[unit] = c
	return c


func _forget(unit: int) -> void:
	var c: Collector = _collectors.get(unit)
	if c == null:
		return
	var nat := _ensure_native()
	for a: Arm in c.list:
		_unhold(a)
		if nat != null and a.arm_id >= 0:
			nat.collector_remove_arm(a.arm_id)
	for h in c.held:
		(h as Node).queue_free()
	_collectors.erase(unit)


func _rest(c: Collector) -> Vector3:
	return c.base * HEAD_REST


func _forward(c: Collector) -> Vector3:
	return (c.base.basis * Vector3.FORWARD).normalized()


func _step(c: Collector, delta: float) -> void:
	var nat := _ensure_native()
	var rest := _rest(c)
	while c.list.size() < c.arms:
		var a := Arm.new()
		a.arm_id = nat.collector_add_arm()
		a.head = rest
		a.tangent = _forward(c)
		c.list.append(a)
	while c.held.size() < c.list.size():
		var mi := MeshInstance3D.new()
		mi.visible = false
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(mi)
		c.held.append(mi)
	var moving := c.moving if c.known else (world != null and int(world.working.get(c.unit, 0)) == 1)
	for i in c.list.size():
		var a: Arm = c.list[i]
		if i >= c.arms:
			a.head = rest
			a.state = IDLE
			continue
		if c.folded and c.known and a.state == REACH:
			a.state = BACK  # turned off on its way out: back home empty
			a.target = null
		if moving and a.state == IDLE:
			_pick(c, a)
		var goal := _goal(a) if a.state == REACH else rest
		var has_fixed := a.fixed_at != Vector2.INF
		var sr: Array = nat.collector_step_arm_motion(a.state, a.head, goal, rest, a.open,
			c.speed, delta, has_fixed, moving, c.folded and c.known, HEAD_RADIUS)
		a.state = int(sr[0])
		a.head = sr[1]
		a.open = float(sr[2])
		if bool(sr[3]):
			_grab(a, goal)
		if bool(sr[4]):
			a.carry = ""
		var held: MeshInstance3D = c.held[i]
		held.visible = a.carry != ""
		if held.visible:
			held.mesh = _chunk_mesh(a.carry)
			var spin := Basis(Vector3(0.3, 1, 0.2).normalized(), _time * 0.8 + i)
			held.global_transform = Transform3D(spin.scaled(Vector3.ONE * CHUNK_SCALE), a.head + a.tangent * 0.35)


## The nearest chunk the collector's filters take in its catch circle that no arm has yet.
func _pick(c: Collector, a: Arm) -> void:
	if model == null:
		return
	var centre3 := c.base * Vector3(0.0, 0.0, -CATCH_OFFSET)
	var centre := Vector2(centre3.x, centre3.z)
	var rest := _rest(c)
	var dt := _since_chunks()
	var best = null
	var best_d := INF
	for ch in model.asteroid_chunks:
		if ch.get("held", false) or ch.get("claimed", false):
			continue
		if not c.filters.is_empty() and not c.filters.has(str(ch["name"])):
			continue
		var p: Vector2 = ch["position"] + ch["velocity"] * dt
		if p.distance_to(centre) > CATCH_RADIUS:
			continue
		var d := Vector2(rest.x, rest.z).distance_to(p)
		if d < best_d:
			best_d = d
			best = ch
	if best != null:
		best["claimed"] = true
		a.target = best
		a.fixed_at = Vector2.INF
		a.state = REACH


func _goal(a: Arm) -> Vector3:
	if a.fixed_at != Vector2.INF:
		return Vector3(a.fixed_at.x, CHUNK_HEIGHT, a.fixed_at.y)
	var p: Vector2 = a.target["position"] + a.target["velocity"] * _since_chunks()
	return Vector3(p.x, CHUNK_HEIGHT, p.y)


func _grab(a: Arm, at: Vector3) -> void:
	if a.fixed_at != Vector2.INF:
		a.carry = a.fixed_name
		a.carry_vel = Vector2.ZERO
	else:
		a.carry = str(a.target["name"])
		a.carry_vel = a.target["velocity"]
		a.target["held"] = true
	a.carry_from = Vector2(at.x, at.z)
	a.carry_at = _time
	a.target = null
	a.fixed_at = Vector2.INF
	a.state = BACK


func _unhold(a: Arm) -> void:
	if a.target != null:
		a.target.erase("claimed")
	a.target = null


## `g`: the game took chunk `name` at `at` for this collector. An arm already there (holding it or
## about to) carries on; otherwise the nearest free arm turns to it.
func _caught(unit: int, name: String, at: Vector2) -> void:
	var c: Collector = _collectors.get(unit)
	if c == null or c.list.is_empty():
		return
	for a: Arm in c.list:
		if a.state == BACK and a.carry == name and a.carry_from.distance_to(at) < 2.0 + a.carry_vel.length() * (_time - a.carry_at):
			return
		if a.state == REACH and a.fixed_at == Vector2.INF and a.target != null and str(a.target["name"]) == name:
			var p: Vector2 = a.target["position"] + a.target["velocity"] * _since_chunks()
			if p.distance_to(at) < 2.0:
				return
	var best: Arm = null
	for a: Arm in c.list:
		if a.state == IDLE or (a.state == REACH and a.fixed_at == Vector2.INF):
			if best == null or a.head.distance_to(Vector3(at.x, CHUNK_HEIGHT, at.y)) < best.head.distance_to(Vector3(at.x, CHUNK_HEIGHT, at.y)):
				best = a
	if best == null:
		return
	_unhold(best)
	best.fixed_at = at
	best.fixed_name = name
	best.state = REACH
	# The chunk itself is gone from the game, so it is drawn in the open claw until it closes.
	_hide_near(name, at)


func _hide_near(name: String, at: Vector2) -> void:
	if model == null:
		return
	var dt := _since_chunks()
	for ch in model.asteroid_chunks:
		if str(ch["name"]) == name and (ch["position"] + ch["velocity"] * dt).distance_to(at) < 1.0:
			ch["held"] = true


## A new chunk list: arms keep their chunks (found where they drifted to); a chunk an arm went for
## that is gone was caught (by this arm if its head was close) or is lost; one held too long while
## still listed wasn't caught after all.
func _on_chunks() -> void:
	var list: Array = model.asteroid_chunks
	var msec := int(model.asteroid_chunks_msec)
	var gap := (msec - _last_list_msec) / 1000.0 if _last_list_msec > 0 else 0.0
	_last_list_msec = msec
	for c: Collector in _collectors.values():
		for a: Arm in c.list:
			if a.state == REACH and a.fixed_at == Vector2.INF and a.target != null:
				var p: Vector2 = a.target["position"] + a.target["velocity"] * gap
				var found = _find(list, str(a.target["name"]), p, 0.5)
				if found != null:
					found["claimed"] = true
					a.target = found
				elif a.head.distance_to(Vector3(p.x, CHUNK_HEIGHT, p.y)) < 3.0:
					a.fixed_at = p
					a.fixed_name = str(a.target["name"])
					a.target = null
				else:
					a.target = null
					a.state = BACK
			elif a.state == BACK and a.carry != "" and a.carry_vel != Vector2.ZERO:
				var at := a.carry_from + a.carry_vel * (_time - a.carry_at)
				for ch in list:
					if str(ch["name"]) == a.carry and ch["position"].distance_to(at) < 0.5:
						if _time - a.carry_at > RELEASE_AFTER:
							a.carry = ""  # still floating there: the game didn't take it
						else:
							ch["held"] = true
						break


## The entry of `list` that is chunk `name` drifted on to `at`, or null.
static func _find(list: Array, name: String, at: Vector2, within: float):
	for ch in list:
		if str(ch["name"]) == name and (ch["position"] as Vector2).distance_to(at) < within:
			return ch
	return null


func _since_chunks() -> float:
	if model == null:
		return 0.0
	return (Time.get_ticks_msec() - int(model.asteroid_chunks_msec)) / 1000.0


# --- drawing ----------------------------------------------------------------------------------

static func _part_kind_id(part: ModelLibrary.AnimPart) -> Array:
	var kind := part.kind
	if kind == "reach_collector_head":
		return [0, 0]
	if kind.begins_with("reach_collector_claw_"):
		return [1 if kind.ends_with("_l") else 2, 0]
	if kind.begins_with(LINK_PREFIX):
		return [3, kind.unicode_at(kind.length() - 1) - "a".unicode_at(0)]
	return [-1, 0]


## The part's transform for arm `a` (model space).
func _arm_transform(c: Collector, a: Arm, part: ModelLibrary.AnimPart) -> Transform3D:
	var nat := _ensure_native()
	var pk := _part_kind_id(part)
	a.tangent = nat.collector_arm_update_pose(a.arm_id, c.base, a.head, a.open, cache_on)
	return nat.collector_arm_part_xform(a.arm_id, c.base, a.head, a.open,
		int(pk[0]), int(pk[1]), part.pivot, part.pivot.affine_inverse(), cache_on)


func _chunk_mesh(name: String) -> Mesh:
	if _chunk_meshes.has(name):
		return _chunk_meshes[name]
	# Read on a worker thread (mesh_for alone parsed the .glb in the frame the arm caught it): the
	# ball until it is there.
	var model_name := "small-%s-asteroid" % name.trim_suffix("-asteroid-chunk")
	if not ModelLibrary.ready(model_name):
		return Rockets.chunk_ball()
	var mesh := ModelLibrary.mesh_for(model_name)
	if mesh == null:
		mesh = Rockets.chunk_ball()
	_chunk_meshes[name] = mesh
	return mesh


func _queue_extra(part: ModelLibrary.AnimPart, xf: Transform3D, custom: Color) -> void:
	var e: Dictionary = _extra.get(part.kind, {})
	if e.is_empty():
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.use_custom_data = true
		mm.mesh = part.mesh
		var mmi := MultiMeshInstance3D.new()
		mmi.multimesh = mm
		add_child(mmi)
		e = {"mm": mm, "xf": [], "custom": [], "last": [], "last_custom": []}
		_extra[part.kind] = e
	e["xf"].append(xf)
	e["custom"].append(custom)


func _flush_extra() -> void:
	var nat := _ensure_native()
	for e in _extra.values():
		var mm: MultiMesh = e["mm"]
		var xf: Array = e["xf"]
		var custom: Array = e["custom"]
		var last: Array = e["last"]
		var last_custom: Array = e["last_custom"]
		if mm.instance_count < xf.size():
			mm.instance_count = xf.size()  # (a resize drops the instances' data: all written again)
			last.clear()
			last_custom.clear()
		var n := xf.size()
		nat.collector_flush_extra(mm, xf, custom, last, last_custom, cache_on)
		if mm.visible_instance_count != n:
			mm.visible_instance_count = n
		# This frame's lists become the last ones; the old last ones are emptied for the next frame.
		e["last"] = xf
		e["last_custom"] = custom
		last.clear()
		last_custom.clear()
		e["xf"] = last
		e["custom"] = last_custom
