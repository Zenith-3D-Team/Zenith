extends RefCounted
## api.creatures (1.9): client-only enemy damage/death hooks, ragdoll node, per-limb & split-body
## shader helpers (rig_mode 5, blood/bullet wounds), blood puddle decals, live creature animation
## overrides, transient pack overrides, and terrain/solid collision queries. Cleared automatically
## on addon_stop() and game_ended().

const ModelLibrary := preload("res://scripts/world/model_library.gd")
const JobPool := preload("res://scripts/world/job_pool.gd")
const CorpsePictures := preload("res://scripts/world/corpse_pictures.gd")
const ModelLods := preload("res://scripts/world/model_lods.gd")
const CreatureModels := preload("res://scripts/world/creature_models.gd")
const GroundHeight := preload("res://scripts/world/ground_height.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")
const WorldMirror := preload("res://scripts/world/world.gd")
const RagdollShader := preload("res://shaders/factorio_material_ragdoll.gdshader")
const NativeLibrary := preload("res://scripts/native_library.gd")

static var _native_mutex := Mutex.new()
static var _native: RefCounted = null


static func _nat() -> RefCounted:
	if _native == null:
		_native_mutex.lock()
		if _native == null:
			NativeLibrary.ensure()
			if ClassDB.class_exists("CreatureMeshSliceNative"):
				_native = ClassDB.instantiate("CreatureMeshSliceNative")
		_native_mutex.unlock()
	return _native

## Fired when a combat hit/burn effect (`afx`) arrives for a unit.
## Keys: unit (int), name (String), pos (Vector3), cause_pos (Vector3 or null),
## damage_type (String), fx (String), dmg (int), hp (int), src (String).
signal damaged(info: Dictionary)

## Fired when a creature dies (`died`).
## Keys: unit (int), name (String), pos (Vector3), yaw (float), vel (Vector3), scale (float),
## phase (float), cause_pos (Vector3 or null), damage_type (String), dmg (int), src (String),
## handled (bool). Setting info["handled"] = true skips Zenith's default collapse and corpse.
signal died(info: Dictionary)

## Fired when a flying stream effect (`pj` stream, such as acid spit) starts, ends, or resets.
## For `"start"`, keys: event, id, name, pos, from, to, hs, va, pst, psi, handled.
## Setting info["handled"] = true lets an add-on render the 3D stream instead of WeaponFx cards.
signal stream_event(info: Dictionary)

## Fired when a ground fire/acid pool (`gf`) starts, ends, or resets.
## For `"start"`, keys: event, id, name, pos, fade_in, fade_out, handled.
## Setting info["handled"] = true lets an add-on render the 3D pool instead of WeaponFx cards.
signal ground_fx(info: Dictionary)

const NON_SOLID_TYPES := {
	"resource": true,
	"transport-belt": true,
	"underground-belt": true,
	"splitter": true,
	"straight-rail": true,
	"curved-rail-a": true,
	"curved-rail-b": true,
	"half-diagonal-rail": true,
	"elevated-straight-rail": true,
	"elevated-curved-rail-a": true,
	"elevated-curved-rail-b": true,
	"elevated-half-diagonal-rail": true,
	"item-entity": true,
	"fish": true,
	"corpse": true,
	"entity-ghost": true,
	"tile-ghost": true,
	"rail-signal": true,
	"rail-chain-signal": true,
	"land-mine": true,
}

const PART_IDS := {"head": 0, "thorax": 1, "abdomen": 2}
const SPLIT_HEAD_Z := -0.42
const SPLIT_ABDOMEN_Z := 0.36
const WORM_HEAD_Y := 2.55
const WORM_ABDOMEN_Y := 1.25
const NAUVIS_BLOOD_COLOR := Vector3(0.135, 0.014, 0.095)
const GLEBA_BLOOD_COLOR := Vector3(0.065, 0.145, 0.018)


static func _is_gleba_proto(proto: String) -> bool:
	return (
		proto.contains("pentapod")
		or proto.begins_with("gleba-spawner")
		or proto.contains("stomper")
		or proto.contains("strafer")
		or proto.contains("wriggler")
	)

var _host
var _api
var _anim_enabled := false
var _wounded_units := {}  # unit -> true (live wounds set by this add-on)
var _pack_overrides := {}  # family -> pack_id (transient overrides set by this add-on)
## "proto:limb" or "proto:part:<part>" -> {"mesh", "mats", "centroid", "src"} or {"none", "src"}. An entry
## stays good while ModelLibrary still gives `src` for the proto. (Before, the whole cache went whenever
## ModelLibrary.generation rose, which is each time any model finishes loading, so the next explosive
## kill re-cut every tier's legs and parts in one frame: ~30 ms per tier.) --enemies-burst=old: as before.
static var _leg_cache := {}
static var _leg_gen := -1
static var _precut_jobs := {}  # proto -> [task id, its model's mesh, key -> plan]


func _init(host, api) -> void:
	_host = host
	_api = api


## Creates an unparented MeshInstance3D for `proto` with cloned ShaderMaterials set to
## rig_mode = 5 (per-limb ragdoll posing) and the ragdoll/decay/wounds shader, keeping all rig_*
## and skin tint uniforms. Returns null if the model is not ready.
func make_ragdoll_node(proto: String) -> MeshInstance3D:
	if proto == "" or not ModelLibrary.ready(proto):
		return null
	var picture := CorpsePictures.node(proto)  # (Gleba's dead spawners: Factorio's picture, as Zenith's own)
	if picture != null:
		return picture
	var mesh := ModelLibrary.mesh_for(proto)
	if mesh == null:
		return null
	var node := MeshInstance3D.new()
	node.mesh = mesh
	var zeros: Array[Vector4] = []
	zeros.resize(12)
	zeros.fill(Vector4.ZERO)
	var zero_holes := _zero_holes()
	var blood_col := GLEBA_BLOOD_COLOR if _is_gleba_proto(proto) else NAUVIS_BLOOD_COLOR
	for i in mesh.get_surface_count():
		var mat := mesh.surface_get_material(i) as ShaderMaterial
		if mat == null:
			continue
		var copy := ModelLods.copy_material(mat)
		copy.shader = RagdollShader
		copy.set_shader_parameter("rig_mode", 5)
		copy.set_shader_parameter("rig_ragdoll", zeros)
		copy.set_shader_parameter("rig_decay", 0.0)
		copy.set_shader_parameter("rig_decay_floor", 0.0)
		copy.set_shader_parameter("rig_blood", 0.0)
		copy.set_shader_parameter("rig_blood_color", blood_col)
		copy.set_shader_parameter("rig_burn", 0.0)
		copy.set_shader_parameter("rig_holes", zero_holes)
		node.set_surface_override_material(i, copy)
	return node


## Extracts and caches an unparented single-limb MeshInstance3D for limb index `limb_idx` of
## `proto`, centred around its bounding centroid so it can fly/spin independently with rig_decay
## and rig_blood support. Returns null if the model isn't ready or has no vertices for `limb_idx`.
func make_ragdoll_leg_node(proto: String, limb_idx: int) -> MeshInstance3D:
	if proto == "" or limb_idx < 0 or limb_idx >= 12 or not ModelLibrary.ready(proto):
		return null
	var key := "%s:%d" % [proto, limb_idx]
	var cached: Variant = _slice_cached(key, proto, _extract_leg_entry.bind(proto, limb_idx))
	if cached == null:
		return null
	var entry: Dictionary = cached
	var leg_mesh := entry["mesh"] as ArrayMesh
	var mats: Array = entry["mats"] as Array
	var node := MeshInstance3D.new()
	node.mesh = leg_mesh
	node.set_meta(&"leg_centroid", entry.get("centroid", Vector3.ZERO))
	var zero_holes := _zero_holes()
	var blood_col := GLEBA_BLOOD_COLOR if _is_gleba_proto(proto) else NAUVIS_BLOOD_COLOR
	for i in mats.size():
		var mat := mats[i] as ShaderMaterial
		if mat != null:
			var copy := ModelLods.copy_material(mat)
			copy.set_shader_parameter("rig_decay", 0.0)
			copy.set_shader_parameter("rig_decay_floor", 0.0)
			copy.set_shader_parameter("rig_blood", 0.0)
			copy.set_shader_parameter("rig_blood_color", blood_col)
			copy.set_shader_parameter("rig_burn", 0.0)
			copy.set_shader_parameter("rig_holes", zero_holes)
			node.set_surface_override_material(i, copy)
	return node


## Extracts and caches an unparented solid body-chunk MeshInstance3D for `part` ("head", "thorax",
## or "abdomen") of `proto`, partitioned along Z relative to tier scale with a closed bloody
## inner-meat cross-section cap fan along cut boundaries. Sets `"part_centroid"`
## metadata. Returns null if the model isn't ready or has no triangles for `part`.
func make_ragdoll_part_node(proto: String, part: String) -> MeshInstance3D:
	if proto == "" or not PART_IDS.has(part) or not ModelLibrary.ready(proto):
		return null
	var key := "%s:part:%s" % [proto, part]
	var cached: Variant = _slice_cached(key, proto, _extract_part_entry.bind(proto, part))
	if cached == null:
		return null
	var entry: Dictionary = cached
	var part_mesh := entry["mesh"] as ArrayMesh
	var mats: Array = entry["mats"] as Array
	var node := MeshInstance3D.new()
	node.mesh = part_mesh
	node.set_meta(&"part_centroid", entry.get("centroid", Vector3.ZERO))
	var zero_holes := _zero_holes()
	var blood_col := GLEBA_BLOOD_COLOR if _is_gleba_proto(proto) else NAUVIS_BLOOD_COLOR
	for i in mats.size():
		var mat := mats[i] as ShaderMaterial
		if mat != null:
			var copy := ModelLods.copy_material(mat)
			copy.set_shader_parameter("rig_decay", 0.0)
			copy.set_shader_parameter("rig_decay_floor", 0.0)
			copy.set_shader_parameter("rig_blood", 0.0)
			copy.set_shader_parameter("rig_blood_color", blood_col)
			copy.set_shader_parameter("rig_burn", 0.0)
			copy.set_shader_parameter("rig_holes", zero_holes)
			node.set_surface_override_material(i, copy)
	return node


## (API 1.95) Extracts and caches unparented MeshInstance3Ds for animated sub-parts (`ModelLibrary.parts_for`,
## e.g. strafer/stomper upper and lower leg segments), each centred around its bounding centroid
## with cloned RagdollShader materials (`rig_mode = 0`). Returns [{kind, centroid, node}, ...].
func make_ragdoll_part_nodes(proto: String) -> Array:
	if proto == "" or not ModelLibrary.ready(proto):
		return []
	var key := "%s:anim_parts" % proto
	var cached: Variant = _slice_cached(key, proto, _extract_anim_parts_entry.bind(proto))
	if cached == null:
		return []
	var entry: Dictionary = cached
	var built: Array = entry.get("parts", []) as Array
	var zero_holes := _zero_holes()
	var blood_col := GLEBA_BLOOD_COLOR if _is_gleba_proto(proto) else NAUVIS_BLOOD_COLOR
	var out: Array = []
	for p_obj in built:
		var pd: Dictionary = p_obj as Dictionary
		var pmesh := pd["mesh"] as ArrayMesh
		var mats: Array = pd["mats"] as Array
		var node := MeshInstance3D.new()
		node.mesh = pmesh
		var centroid: Vector3 = pd.get("centroid", Vector3.ZERO) as Vector3
		node.set_meta(&"leg_centroid", centroid)
		for i in mats.size():
			var mat := mats[i] as ShaderMaterial
			if mat != null:
				var copy := ModelLods.copy_material(mat)
				copy.set_shader_parameter("rig_decay", 0.0)
				copy.set_shader_parameter("rig_decay_floor", 0.0)
				copy.set_shader_parameter("rig_blood", 0.0)
				copy.set_shader_parameter("rig_blood_color", blood_col)
				copy.set_shader_parameter("rig_burn", 0.0)
				copy.set_shader_parameter("rig_holes", zero_holes)
				node.set_surface_override_material(i, copy)
		out.append({"kind": str(pd.get("kind", "")), "centroid": centroid, "node": node})
	return out


## Sets the per-limb ragdoll pose uniform array `rig_ragdoll[12]` on all ShaderMaterial surfaces
## of `node`. Each Vector3 is (swing, lift, knee) in radians; optional `twists` sets `.w` per limb
## (pass > 50.0 to collapse a severed leg into its hip socket).
func set_ragdoll_limbs(node: MeshInstance3D, limbs: PackedVector3Array, twists := PackedFloat32Array()) -> void:
	if node == null or not is_instance_valid(node) or node.mesh == null:
		return
	var arr: Array[Vector4] = []
	arr.resize(12)
	var n := mini(limbs.size(), 12)
	for i in n:
		var v := limbs[i]
		var tw: float = float(twists[i]) if i < twists.size() else 0.0
		arr[i] = Vector4(v.x, v.y, v.z, tw)
	for i in range(n, 12):
		arr[i] = Vector4.ZERO
	for i in node.mesh.get_surface_count():
		var mat := node.get_surface_override_material(i) as ShaderMaterial
		if mat != null:
			mat.set_shader_parameter("rig_ragdoll", arr)


## Sets `rig_decay` (0..1) and optional world `rig_decay_floor` on all ShaderMaterial surfaces of `node`.
func set_ragdoll_decay(node: MeshInstance3D, decay: float, floor_y := NAN) -> void:
	if node == null or not is_instance_valid(node) or node.mesh == null:
		return
	var d := clampf(decay, 0.0, 1.0)
	var has_floor := not is_nan(floor_y)
	for i in node.mesh.get_surface_count():
		var mat := node.get_surface_override_material(i) as ShaderMaterial
		if mat != null:
			mat.set_shader_parameter("rig_decay", d)
			if has_floor:
				mat.set_shader_parameter("rig_decay_floor", floor_y)


## Sets bloodiness `rig_blood` (0..1) and up to 6 model-space bullet/shrapnel holes `rig_holes[6]`
## (`Vector4(x, y, z, radius)` in the node's local mesh space) on all ShaderMaterial surfaces of `node`.
func set_ragdoll_wounds(node: MeshInstance3D, blood: float, holes: Array) -> void:
	if node == null or not is_instance_valid(node) or node.mesh == null:
		return
	var b := clampf(blood, 0.0, 1.0)
	var h_arr := _zero_holes()
	var n := mini(holes.size(), 6)
	for i in n:
		var item: Variant = holes[i]
		if item is Vector4:
			h_arr[i] = item as Vector4
	for i in node.mesh.get_surface_count():
		var mat := node.get_surface_override_material(i) as ShaderMaterial
		if mat != null:
			mat.set_shader_parameter("rig_blood", b)
			mat.set_shader_parameter("rig_holes", h_arr)


## Sets `rig_burn` (0..1) charring & glowing ember state on all ShaderMaterial surfaces of `node`.
func set_ragdoll_burn(node: MeshInstance3D, burn: float) -> void:
	if node == null or not is_instance_valid(node) or node.mesh == null:
		return
	var b := clampf(burn, 0.0, 1.0)
	for i in node.mesh.get_surface_count():
		var mat := node.get_surface_override_material(i) as ShaderMaterial
		if mat != null:
			mat.set_shader_parameter("rig_burn", b)


## Sets live bloodiness (0..1) and bullet-hit count (0..8) on a living creature `unit` (walker in
## Creatures or static worm/spawner in Anim), promoting walkers out of GPU-walker mode while
## wounded; pass 0.0, 0 to clear. Cleared on death and teardown.
func set_unit_wounds(unit: int, blood: float, hits: int) -> void:
	var b := clampf(blood, 0.0, 1.0)
	var h := clampi(hits, 0, 8)
	if b <= 0.001 and h <= 0:
		_wounded_units.erase(unit)
	else:
		_wounded_units[unit] = true
	var c = _creatures()
	if c != null:
		c.set_unit_wounds(unit, b, h)
	var anim = _animator()
	if anim != null and anim.has_method("set_unit_wounds"):
		anim.set_unit_wounds(unit, b, h)


## Sets a transient runtime model-pack override for `family` (e.g. "big-biter" ->
## "builtin:placeholders"). Applies only when the player has no explicit pack choice for `family` and
## the look in use has no pack of its own with that model (Cozy's biters stay with the Cozy look), and never modifies settings.cfg. Pass `""` to clear; automatically cleared on clear()/stop.
func set_pack_override(family: String, pack_id: String) -> void:
	var fam := family.strip_edges().to_lower()
	if fam == "":
		return
	var pid := pack_id.strip_edges()
	if pid == "":
		_pack_overrides.erase(fam)
	else:
		_pack_overrides[fam] = pid
	if _host != null and _host.has_method("_sync_creature_pack_overrides"):
		_host._sync_creature_pack_overrides([fam])
	else:
		var prev := str(ModelLibrary.addon_pack_overrides.get(fam, ""))
		if pid == "":
			ModelLibrary.addon_pack_overrides.erase(fam)
		else:
			ModelLibrary.addon_pack_overrides[fam] = pid
		if prev != pid:
			ModelLibrary.choices_changed([fam])


## Returns the scaled rig dictionary from CreatureModels.rig for `proto`, plus `"scale": float`.
func rig_info(proto: String) -> Dictionary:
	var alias: Variant = CreatureModels.ALIASES.get(proto)
	var base := str(alias[0]) if alias is Array else CreatureModels.base_model(proto)
	var model := base if base != "" else proto
	var scale := float(alias[1]) if alias is Array else 1.0
	var raw := CreatureModels.rig(model)
	if raw.is_empty():
		return {}
	var out: Dictionary = raw.duplicate(true)
	out["scale"] = scale
	if out.has("limbs") and out["limbs"] is Array:
		var limbs: Array = out["limbs"]
		for limb in limbs:
			if not (limb is Dictionary):
				continue
			var ld: Dictionary = limb
			if ld.has("joint") and ld["joint"] is Array:
				var j: Array = ld["joint"]
				if j.size() >= 3:
					ld["joint"] = [float(j[0]) * scale, float(j[1]) * scale, float(j[2]) * scale]
			if ld.has("knee") and ld["knee"] is Array:
				var k: Array = ld["knee"]
				if k.size() >= 3:
					ld["knee"] = [float(k[0]) * scale, float(k[1]) * scale, float(k[2]) * scale]
			if ld.has("reach"):
				ld["reach"] = float(ld["reach"]) * scale
	if out.has("body") and out["body"] is Array:
		var b: Array = out["body"]
		if b.size() >= 3:
			out["body"] = [float(b[0]) * scale, float(b[1]), float(b[2]) * scale]
	return out


## Places a Factorio blood puddle decal at `pos` via Creatures.
func add_blood_puddle(pos: Vector3, scale := 1.0) -> void:
	var c = _creatures()
	if c != null:
		c.add_blood_puddle(pos, scale)


## Enables or disables live creature animation overrides for this add-on.
func set_anim_enabled(on: bool) -> void:
	_anim_enabled = on
	if _host != null:
		_host._update_creatures_anim()


## Sets a temporary animation override for a live creature `unit`.
## Keys: pitch, roll, yaw_offset, offset (Vector3), gait_mul, bite_mul, ttl (float).
func set_unit_override(unit: int, data: Dictionary) -> void:
	var c = _creatures()
	if c != null:
		c.set_unit_override(unit, data)


## Lists live creatures whose prototype name contains `prefix` (or all when `prefix == ""`).
## Each item: {unit, name, pos, yaw, speed, attacking, scale}.
func list_live(prefix := "") -> Array:
	var c = _creatures()
	if c == null:
		return []
	return c.list_live(prefix)


## Ground elevation (tiles) at world (x, z), from GroundHeight.at.
func ground_height(x: float, z: float) -> float:
	return GroundHeight.at(x, z)


## Upward ground surface normal at world (x, z); Vector3.UP when flat.
func ground_normal(x: float, z: float) -> Vector3:
	if not GroundHeight.is_on():
		return Vector3.UP
	const STEP := 0.5
	var dx := GroundHeight.at(x + STEP, z) - GroundHeight.at(x - STEP, z)
	var dz := GroundHeight.at(x, z + STEP) - GroundHeight.at(x, z - STEP)
	return Vector3(-dx, 2.0 * STEP, -dz).normalized()


## True when a solid static entity (wall, turret, building, rock, cliff, tree, spawner) occupies
## tile (floor(x), floor(z)).
func solid_at(x: float, z: float) -> bool:
	if _host == null:
		return false
	var world = _host.game_node("world")
	if world == null or not world.has_method("pick") or world.get("protos") == null:
		return false
	var rec: WorldMirror.Rec = world.pick(Vector2(floorf(x) + 0.5, floorf(z) + 0.5))
	if rec == null or rec.extra.has("gh"):
		return false
	var proto: ProtoDB.EntityProto = world.protos.entity(rec.proto_id)
	if proto == null:
		return false
	return not NON_SOLID_TYPES.has(proto.type)


## Clears this add-on's creature animation state, live wounds, and transient pack overrides.
func clear() -> void:
	clear_precut_jobs()
	_anim_enabled = false
	var c = _creatures()
	var anim = _animator()
	if not _wounded_units.is_empty():
		for unit in _wounded_units.keys():
			if c != null:
				c.set_unit_wounds(int(unit), 0.0, 0)
			if anim != null and anim.has_method("set_unit_wounds"):
				anim.set_unit_wounds(int(unit), 0.0, 0)
	_wounded_units.clear()
	var fams: Array = _pack_overrides.keys()
	_pack_overrides.clear()
	if _host != null:
		_host._update_creatures_anim()
		if not fams.is_empty() and _host.has_method("_sync_creature_pack_overrides"):
			_host._sync_creature_pack_overrides(fams)
	elif not fams.is_empty():
		for fam: String in fams:
			ModelLibrary.addon_pack_overrides.erase(fam)
		ModelLibrary.choices_changed(fams)


func _creatures():
	return _host.creatures_node() if _host != null else null


func _animator():
	if _host == null:
		return null
	var w = _host.game_node("world") if _host.has_method("game_node") else null
	if w == null and not _host.has_method("game_node"):
		var main_node = _host.get("main")
		if main_node is Object and is_instance_valid(main_node):
			w = main_node.get("world")
	if not (w is Object) or not is_instance_valid(w):
		return null
	var anim = w.get("animator")
	return anim if anim is Object and is_instance_valid(anim) else null


static func _zero_holes() -> Array[Vector4]:
	var arr: Array[Vector4] = []
	arr.resize(6)
	arr.fill(Vector4.ZERO)
	return arr


## Cancels/waits any in-flight creature precut worker jobs.
static func clear_precut_jobs() -> void:
	for proto: String in _precut_jobs.keys():
		var job: Array = _precut_jobs[proto]
		var task_id := int(job[0])
		if task_id >= 0:
			if not JobPool.task_done(task_id, "addons") and JobPool.cancel(task_id):
				continue
			JobPool.task_finish(task_id, "addons")
	_precut_jobs.clear()


## Clears cached leg/part slice meshes (all when `mesh` is null, else entries sourced from `mesh`).
static func clear_leg_cache(mesh: Mesh = null) -> void:
	if mesh == null:
		_leg_cache.clear()
		return
	for key: Variant in _leg_cache.keys():
		var rec: Variant = _leg_cache[key]
		if rec is Dictionary and (rec as Dictionary).get("src") == mesh:
			_leg_cache.erase(key)


## (Zenith 0.3.0; optional, check has_method) Cuts `proto`'s three split parts and its first `limbs`
## legs (0-12) on a worker thread, ahead of its first explosive death (each cut is 7-25 ms of GDScript;
## a horde's first grenade cut a few tiers' worth in one frame). Call it again later: true once they
## are cut (or the model has none), false while the model loads or the cutting runs.
func precut(proto: String, limbs := 0) -> bool:
	if proto == "" or not ModelLibrary.ready(proto):
		return false
	if CorpsePictures.wanted(proto + "-corpse"):
		CorpsePictures.coming()  # its corpse's picture too, before its death
	_nat()
	var mesh := ModelLibrary.mesh_for(proto)
	if mesh == null:
		return true
	if _precut_jobs.has(proto):
		if not JobPool.task_done(int((_precut_jobs[proto] as Array)[0]), "addons"):
			return false
		_finish_precut(proto)
		return true
	var wanted: Array = []  # [key, part name / limb index / "anim_parts", ...]
	for part: String in PART_IDS:
		wanted.append(["%s:part:%s" % [proto, part], part])
	for li in clampi(limbs, 0, 12):
		wanted.append(["%s:%d" % [proto, li], li])
	var anim_parts: Array = ModelLibrary.parts_for(proto)
	var anim_key := "%s:anim_parts" % proto
	var todo: Array = []
	for w: Array in wanted:
		var rec: Variant = _leg_cache.get(str(w[0]))
		if not (rec is Dictionary) or (rec as Dictionary).get("src") != mesh:
			todo.append(w)
	if not anim_parts.is_empty():
		var anim_rec: Variant = _leg_cache.get(anim_key)
		if not (anim_rec is Dictionary) or (anim_rec as Dictionary).get("src") != mesh:
			var specs := _collect_anim_parts_specs(anim_parts)
			if not specs.is_empty():
				todo.append([anim_key, "anim_parts", specs])
	if todo.is_empty():
		return true
	var plans := {}
	var task := JobPool.task(_precut_plans.bind(_surfaces_info(mesh), todo, _split_scale(proto),
		proto.contains("worm"), plans), JobPool.FAR, "ragdoll cuts " + proto, plans, "addons")
	_precut_jobs[proto] = [task, mesh, plans, anim_parts]
	return false


## The worker's part of precut(): every wanted cut as arrays (pure arithmetic).
static func _precut_plans(surfaces: Array, todo: Array, scale: float, is_worm: bool, out: Dictionary) -> void:
	var nat := _nat()
	if nat == null:
		return
	for w: Array in todo:
		if w[1] is String and str(w[1]) == "anim_parts":
			out[w[0]] = _anim_parts_plan(w[2] as Array, nat)
		elif w[1] is String:
			out[w[0]] = nat.part_plan(surfaces, int(PART_IDS[w[1]]), scale, is_worm)
		else:
			out[w[0]] = nat.leg_plan(surfaces, int(w[1]))


## Waits for `proto`'s precut job and turns its plans into cached meshes (main thread).
static func _finish_precut(proto: String) -> void:
	var job: Array = _precut_jobs[proto]
	_precut_jobs.erase(proto)
	JobPool.task_finish(int(job[0]), "addons")
	var mesh: Mesh = job[1]
	if ModelLibrary.mesh_for(proto) != mesh:
		return  # the model changed meanwhile: these cuts are of the old one
	var plans: Dictionary = job[2]
	var anim_parts: Array = job[3] if job.size() > 3 else []
	var anim_key := "%s:anim_parts" % proto
	var is_gleba := _is_gleba_proto(proto)
	for key: String in plans:
		if key == anim_key:
			var built: Array = _assemble_anim_parts(plans[key], anim_parts, is_gleba)
			var anim_rec: Dictionary = {"parts": built} if not built.is_empty() else {"none": true}
			anim_rec["src"] = mesh
			_leg_cache[key] = anim_rec
			continue
		var made: Variant = _assemble(mesh, plans[key], is_gleba)
		var rec: Dictionary = made if made is Dictionary else {"none": true}
		rec["src"] = mesh
		_leg_cache[key] = rec


## A cut leg/part of `proto` from the cache, cut again (by `maker`) only when the proto's model changed;
## null when the model has none.
func _slice_cached(key: String, proto: String, maker: Callable) -> Variant:
	if "--enemies-burst=old" in OS.get_cmdline_user_args():
		if _leg_gen != ModelLibrary.generation:
			_leg_cache.clear()
			_leg_gen = ModelLibrary.generation
		if not _leg_cache.has(key):
			var made_old: Variant = maker.call()
			_leg_cache[key] = made_old if made_old is Dictionary else {"none": true}
		var old_rec: Dictionary = _leg_cache[key]
		return null if old_rec.has("none") else old_rec
	var src: Mesh = ModelLibrary.mesh_for(proto)
	var rec: Variant = _leg_cache.get(key)
	if _precut_jobs.has(proto) and (not (rec is Dictionary) or (rec as Dictionary).get("src") != src):
		_finish_precut(proto)  # being cut on a worker: wait for it rather than cut it twice
		rec = _leg_cache.get(key)
	if not (rec is Dictionary) or (rec as Dictionary).get("src") != src:
		var made: Variant = maker.call()
		var fresh: Dictionary = made if made is Dictionary else {"none": true}
		fresh["src"] = src
		_leg_cache[key] = fresh
		rec = fresh
	var d: Dictionary = rec
	return null if d.has("none") else d


func _extract_leg_entry(proto: String, limb_idx: int) -> Variant:
	var mesh := ModelLibrary.mesh_for(proto)
	if mesh == null:
		return null
	return _assemble(mesh, _nat().leg_plan(_surfaces_info(mesh), limb_idx), _is_gleba_proto(proto))


static func _collect_anim_parts_specs(anim_parts: Array) -> Array:
	var specs: Array = []
	for idx in anim_parts.size():
		var ap: ModelLibrary.AnimPart = anim_parts[idx] as ModelLibrary.AnimPart
		if ap == null or ap.mesh == null:
			continue
		var surfaces := _surfaces_info(ap.mesh)
		if surfaces.is_empty():
			continue
		specs.append({"idx": idx, "kind": ap.kind, "surfaces": surfaces})
	return specs


static func _anim_parts_plan(specs: Array, nat: RefCounted) -> Array:
	if nat == null:
		return []
	var plans: Array = []
	for spec_obj in specs:
		var spec: Dictionary = spec_obj
		var surfaces: Array = spec["surfaces"] as Array
		var vmin := Vector3(INF, INF, INF)
		var vmax := Vector3(-INF, -INF, -INF)
		var total_verts := 0
		var per_surface := []
		for info_obj in surfaces:
			var info: Dictionary = info_obj
			var src: Array = info["src"]
			var verts: Variant = src[Mesh.ARRAY_VERTEX]
			if not (verts is PackedVector3Array):
				continue
			var v_arr: PackedVector3Array = verts
			var uv_arr: Variant = src[Mesh.ARRAY_TEX_UV]
			var raw_idx: Variant = src[Mesh.ARRAY_INDEX]
			var idx_arr: PackedInt32Array = raw_idx if raw_idx is PackedInt32Array else PackedInt32Array()
			var n_idx: int = idx_arr.size() if not idx_arr.is_empty() else v_arr.size()
			var picked := PackedInt32Array()
			picked.resize(n_idx)
			for k in n_idx:
				var vi: int = idx_arr[k] if not idx_arr.is_empty() else k
				picked[k] = vi
				var p := v_arr[vi]
				vmin = vmin.min(p)
				vmax = vmax.max(p)
			total_verts += n_idx
			if not picked.is_empty():
				per_surface.append({"s": info["s"], "fmt": info["fmt"], "src": src, "v": v_arr, "uv": uv_arr, "picked": picked})
		if total_verts == 0 or per_surface.is_empty():
			continue
		var centroid := (vmin + vmax) * 0.5
		var pieces: Array = nat.sliced_arrays(per_surface, centroid)
		plans.append({"idx": int(spec["idx"]), "kind": str(spec["kind"]), "centroid": centroid, "pieces": pieces})
	return plans


static func _assemble_anim_parts(plans: Variant, anim_parts: Array, is_gleba: bool) -> Array:
	if not (plans is Array):
		return []
	var blood_col := GLEBA_BLOOD_COLOR if is_gleba else NAUVIS_BLOOD_COLOR
	var zero_holes := _zero_holes()
	var built: Array = []
	for plan_obj in plans:
		var pd: Dictionary = plan_obj
		var ap_idx: int = int(pd["idx"])
		if ap_idx < 0 or ap_idx >= anim_parts.size():
			continue
		var ap: ModelLibrary.AnimPart = anim_parts[ap_idx] as ModelLibrary.AnimPart
		if ap == null or ap.mesh == null:
			continue
		var out_mesh := ArrayMesh.new()
		var mats: Array = []
		for piece_obj in pd["pieces"]:
			var piece: Dictionary = piece_obj
			var s: int = int(piece["s"])
			out_mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, piece["arrays"], [], {}, int(piece["fmt"]))
			var mat := ap.mesh.surface_get_material(s) as ShaderMaterial
			var m_copy: ShaderMaterial = null
			if mat != null:
				m_copy = ModelLods.copy_material(mat)
				m_copy.shader = RagdollShader
				m_copy.set_shader_parameter("rig_mode", 0)
				m_copy.set_shader_parameter("rig_decay", 0.0)
				m_copy.set_shader_parameter("rig_decay_floor", 0.0)
				m_copy.set_shader_parameter("rig_blood", 0.0)
				m_copy.set_shader_parameter("rig_blood_color", blood_col)
				m_copy.set_shader_parameter("rig_burn", 0.0)
				m_copy.set_shader_parameter("rig_holes", zero_holes)
				out_mesh.surface_set_material(out_mesh.get_surface_count() - 1, m_copy)
			mats.append(m_copy)
		if out_mesh.get_surface_count() > 0:
			built.append({"kind": str(pd["kind"]), "mesh": out_mesh, "mats": mats, "centroid": pd["centroid"]})
	return built


func _extract_anim_parts_entry(proto: String) -> Variant:
	var nat := _nat()
	if nat == null:
		return null
	var anim_parts: Array = ModelLibrary.parts_for(proto)
	if anim_parts.is_empty():
		return null
	var specs := _collect_anim_parts_specs(anim_parts)
	if specs.is_empty():
		return null
	var built := _assemble_anim_parts(_anim_parts_plan(specs, nat), anim_parts, _is_gleba_proto(proto))
	if built.is_empty():
		return null
	return {"parts": built}


## The model's triangle surfaces' arrays, read once (main thread): [{s, fmt, src}].
static func _surfaces_info(mesh: Mesh) -> Array:
	var out: Array = []
	for s in mesh.get_surface_count():
		if mesh.surface_get_primitive_type(s) != Mesh.PRIMITIVE_TRIANGLES:
			continue
		var src := ModelLods.arrays_of(mesh, s)
		if src.is_empty():
			continue
		out.append({"s": s, "fmt": mesh.surface_get_format(s), "src": src})
	return out


func _extract_part_entry(proto: String, part: String) -> Variant:
	var mesh := ModelLibrary.mesh_for(proto)
	if mesh == null:
		return null
	var target_part := int(PART_IDS.get(part, -1))
	if target_part < 0:
		return null
	return _assemble(mesh, _nat().part_plan(_surfaces_info(mesh), target_part, _split_scale(proto), proto.contains("worm")), _is_gleba_proto(proto))


static func _split_scale(proto: String) -> float:
	var alias: Variant = CreatureModels.ALIASES.get(proto)
	if alias is Array:
		return float(alias[1])
	if proto.ends_with("-strafer-pentapod") or proto.ends_with("-stomper-pentapod"):
		if proto.begins_with("small-"):
			return 0.5625
		if proto.begins_with("medium-"):
			return 0.75
	if proto == "gleba-spawner-small":
		return 0.5
	return 1.0


## A cut's mesh and material copies from its plan (main thread); null when it has no surfaces.
static func _assemble(mesh: Mesh, plan: Variant, is_gleba := false) -> Variant:
	if not (plan is Dictionary):
		return null
	var pd: Dictionary = plan
	var out_mesh := ArrayMesh.new()
	var mats: Array = []
	var zero_holes := _zero_holes()
	var blood_col := GLEBA_BLOOD_COLOR if is_gleba else NAUVIS_BLOOD_COLOR
	for piece_obj in pd["pieces"]:
		var piece: Dictionary = piece_obj
		var s: int = int(piece["s"])
		out_mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, piece["arrays"], [], {}, int(piece["fmt"]))
		var mat := mesh.surface_get_material(s) as ShaderMaterial
		var m_copy: ShaderMaterial = null
		if mat != null:
			m_copy = ModelLods.copy_material(mat)
			m_copy.shader = RagdollShader
			m_copy.set_shader_parameter("rig_mode", 0)
			m_copy.set_shader_parameter("rig_decay", 0.0)
			m_copy.set_shader_parameter("rig_decay_floor", 0.0)
			m_copy.set_shader_parameter("rig_blood", 0.0)
			m_copy.set_shader_parameter("rig_blood_color", blood_col)
			m_copy.set_shader_parameter("rig_burn", 0.0)
			m_copy.set_shader_parameter("rig_holes", zero_holes)
			out_mesh.surface_set_material(out_mesh.get_surface_count() - 1, m_copy)
		mats.append(m_copy)
	var cap: Variant = pd.get("cap")
	if cap is Array:
		out_mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, cap)
		var meat_mat := _make_meat_cap_material(is_gleba)
		out_mesh.surface_set_material(out_mesh.get_surface_count() - 1, meat_mat)
		mats.append(meat_mat)
	if out_mesh.get_surface_count() == 0:
		return null
	return {"mesh": out_mesh, "mats": mats, "centroid": pd["centroid"]}


static func _make_meat_cap_material(is_gleba := false) -> ShaderMaterial:
	var mat := ShaderMaterial.new()
	mat.resource_name = "gleba_inner_meat" if is_gleba else "biter_inner_meat"
	mat.shader = RagdollShader
	mat.set_shader_parameter("albedo", Color(0.10, 0.22, 0.045, 1.0) if is_gleba else Color(0.24, 0.035, 0.19, 1.0))
	mat.set_shader_parameter("roughness", 0.22)
	mat.set_shader_parameter("metallic", 0.0)
	mat.set_shader_parameter("vertex_data", 1.0)
	mat.set_shader_parameter("edge_data", 0.0)
	mat.set_shader_parameter("view_data", 0.0)
	mat.set_shader_parameter("part_data", 0.0)
	mat.set_shader_parameter("part_colors", false)
	mat.set_shader_parameter("skin_mode", 0)
	mat.set_shader_parameter("rust", 0.0)
	mat.set_shader_parameter("streaks", 0.0)
	mat.set_shader_parameter("edge_wear", 0.0)
	mat.set_shader_parameter("grime", 0.25)
	mat.set_shader_parameter("dust", 0.0)
	mat.set_shader_parameter("desaturate", 0.0)
	mat.set_shader_parameter("value", 1.0)
	mat.set_shader_parameter("grain", 0.25)
	mat.set_shader_parameter("rig_mode", 0)
	mat.set_shader_parameter("rig_decay", 0.0)
	mat.set_shader_parameter("rig_decay_floor", 0.0)
	mat.set_shader_parameter("rig_blood", 0.0)
	mat.set_shader_parameter("rig_blood_color", GLEBA_BLOOD_COLOR if is_gleba else NAUVIS_BLOOD_COLOR)
	mat.set_shader_parameter("rig_burn", 0.0)
	mat.set_shader_parameter("rig_holes", _zero_holes())
	return mat
