extends RefCounted
## Working machines' turning parts in FSR 2.2's reactive mask (--machine-reactive-mask, on): shaders/machine_reactive.gdshader
## drawn once more over each such part, as a material_overlay of its MultiMeshInstance3D. Only while FSR 2.2 itself draws
## (Settings.machine_reactive_mask_active), only on chunks within RANGE of the camera and only on a chunk's part of which at
## least one instance works, so a machine that stands or is far off costs no draw. One chunk is looked at a frame.

const Reactive := preload("res://shaders/machine_reactive.gdshader")
const ModelLods := preload("res://scripts/world/model_lods.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const Anim := preload("res://scripts/world/anim.gd")

const RANGE := 48.0  # tiles from the camera to the chunk's nearest edge
const PRIORITY := -95  # as belt_reactive.gdshader's
const OVERLAY_META := &"f3d_machine_reactive"

static var active := false  # Settings.sync_temporal_uniforms
var _worn := {}  # MultiMeshInstance3D's instance id -> the round it was last found working in
var _queue: Array[Vector2i] = []
var _round := 0


## A frame's share: called by anim.gd.
func step(chunks: Dictionary, camera: Vector3) -> void:
	if not active:
		if not _worn.is_empty():
			clear()
		return
	if _queue.is_empty():
		_end_round()
		_queue = near(camera)
	var c: Vector2i = _queue.pop_back()
	var cv: Object = chunks.get(c)
	if cv != null and not cv.anim_groups.is_empty():
		_look(cv)


## The chunks within RANGE of the camera.
static func near(camera: Vector3) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	var at := Vector2(camera.x, camera.z)
	for cy in range(floori((at.y - RANGE) / 32.0), floori((at.y + RANGE) / 32.0) + 1):
		for cx in range(floori((at.x - RANGE) / 32.0), floori((at.x + RANGE) / 32.0) + 1):
			var lo := Vector2(cx, cy) * 32.0
			if at.clamp(lo, lo + Vector2(32.0, 32.0)).distance_to(at) <= RANGE:
				out.append(Vector2i(cx, cy))
	return out


func _look(cv: Object) -> void:
	var by_mm := {}
	for group: Anim.Group in cv.anim_groups:
		if wants(group):
			by_mm[group.mm] = group
	if by_mm.is_empty():
		return
	for mmi: MultiMeshInstance3D in cv._nodes.values():
		var group: Anim.Group = by_mm.get(mmi.multimesh)
		if group == null:
			continue
		if mmi.material_overlay == null:
			mmi.material_overlay = overlay(group.part)
		_worn[mmi.get_instance_id()] = _round


## Whether a group is a machine's turning part (not a belt's or loader's always turning rollers) with an instance that works.
static func wants(group: Anim.Group) -> bool:
	if group.kind != Anim.KIND_TIMED or group.part == null or Anim._always_baked(group.part):
		return false
	for c in group.customs:
		if c.b < -0.5 and int(-c.b - 1.0) & 1 == 1:  # the shader's flag 1: moving
			return true
	return false


## The part's overlay: its material's numbers (its pivot, axis, rate, bones) in the mask's shader, made once.
static func overlay(part: ModelLibrary.AnimPart) -> ShaderMaterial:
	var mesh := part.mesh
	if mesh.has_meta(OVERLAY_META):
		return mesh.get_meta(OVERLAY_META) as ShaderMaterial
	var out: ShaderMaterial = null
	for i in mesh.get_surface_count():
		var m := mesh.surface_get_material(i) as ShaderMaterial
		if m != null:
			out = ModelLods.copy_material(m)
			out.shader = Reactive
			out.render_priority = PRIORITY
			out.remove_meta(ModelLibrary.BELT_REACTIVE_META)  # else sync_belt_reactive hangs the belts' mask on it again
			out.next_pass = null
			break
	mesh.set_meta(OVERLAY_META, out)
	return out


## Those not found working in the round that ends lose their overlay.
func _end_round() -> void:
	for id: int in _worn.keys():
		if int(_worn[id]) != _round:
			_undress(id)
	_round += 1


func _undress(id: int) -> void:
	var mmi := instance_from_id(id) as MultiMeshInstance3D
	if mmi != null:
		mmi.material_overlay = null
	_worn.erase(id)


func clear() -> void:
	for id: int in _worn.keys():
		_undress(id)
	_queue.clear()


func count() -> int:
	return _worn.size()
