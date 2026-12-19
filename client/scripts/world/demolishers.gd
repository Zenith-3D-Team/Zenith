extends Node3D
## Vulcanus' demolishers: a head, about forty segments and a tail, which Factorio moves as one
## segmented unit; the mod sends every segment's place and turn every two ticks (`seg`, ui_model.gd's
## demolishers). Each part is drawn with its model (vulcanus.py: head, segment, tail, lofted from
## Factorio's 128-direction sprites) at the scale its prototype name carries
## (`big-demolisher-segment-x1_52`, model_library.gd mover_model), and glides from where it was
## to where it is over the time between two messages, so the body follows the head along its path.

const ModelLibrary := preload("res://scripts/world/model_library.gd")
const MoverRecords := preload("res://scripts/world/mover_records.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")
const Visuals := preload("res://scripts/world/visuals.gd")

## Without a `seg` for this long (left Vulcanus, out of range) the demolishers are taken away.
const STALE := 2.0
## A part that jumps further than this (tiles) between two messages is placed, not glided.
const TELEPORT := 16.0
## Factorio draws the head over the first segment, which stands half a tile behind it and whose
## picture reaches further forward than the head's back: in 3D the segment would swallow the head.
## The head is drawn this far ahead along its heading (tiles at the big demolisher's scale).
const HEAD_LEAD := 2.2
const BOUNDS := AABB(Vector3(-100000.0, -100.0, -100000.0), Vector3(200000.0, 400.0, 200000.0))


class Part:
	var node: MeshInstance3D
	var proto := 0
	var model := ""
	var from := Vector3.ZERO
	var to := Vector3.ZERO
	var from_yaw := 0.0
	var to_yaw := 0.0


var model  # ui_model.gd
var protos: ProtoDB

var _nat: RefCounted = null
var _units := {}  # fallback when native missing
var _mmis: Array[MultiMeshInstance3D] = []
var _model_names: Array[String] = []
var _model_to_idx := {}
var _model_gen := -1
var _serial := -1
var _since := 0.0  # seconds since the latest `seg`
var _gap := 2.0 / 60.0  # seconds between two `seg`s, smoothed


func _init() -> void:
	_nat = MoverRecords.new_store()


func count() -> int:
	if _nat != null:
		return int(_nat.demolisher_count())
	return _units.size()


## The drawn parts of a demolisher (for tests): [[model name, position, yaw], ...], head first.
func parts_of(unit: int) -> Array:
	if _nat != null:
		var out := []
		var rows: Array = _nat.demolisher_parts_of(unit)
		for row_v in rows:
			var row: Array = row_v
			var midx := int(row[0])
			var mname := _model_names[midx] if midx >= 0 and midx < _model_names.size() else ""
			out.append([mname, row[1], float(row[2])])
		return out
	var out := []
	for part: Part in _units.get(unit, []):
		out.append([part.model, part.node.position, part.node.rotation.y])
	return out


func _process(delta: float) -> void:
	_since += delta
	if _model_gen != ModelLibrary.generation:
		_model_gen = ModelLibrary.generation
		for i in _model_names.size():
			var mesh := ModelLibrary.mesh_for(_model_names[i])
			if mesh != null and _mmis[i] != null:
				_mmis[i].multimesh.mesh = mesh
	if model != null and int(model.demolishers_serial) != _serial:
		_serial = int(model.demolishers_serial)
		if _since > 0.0 and _since < 0.5:
			_gap = lerpf(_gap, _since, 0.2)
		_since = 0.0
		_update(model.demolishers)
	if _since > STALE and count() > 0:
		_clear()
		return
	var t := clampf(_since / maxf(_gap, 0.001), 0.0, 1.0)
	if _nat != null:
		if int(_nat.demolisher_count()) <= 0:
			return
		var bufs: Array = _nat.demolisher_step_and_pack(t, _model_names.size())
		for i in _model_names.size():
			var mmi := _mmis[i]
			if mmi == null:
				continue
			var mm := mmi.multimesh
			var buf: PackedFloat32Array = bufs[i]
			var vis := buf.size() / 12
			if vis == 0:
				if mm.visible_instance_count != 0:
					mm.visible_instance_count = 0
					mmi.visible = false
				continue
			if mm.instance_count < vis:
				mm.instance_count = maxi(vis * 2, 16)
			var full := buf
			if mm.instance_count > vis:
				full = _nat.pad_mm_buffer(buf, mm.instance_count, 12)
			RenderingServer.multimesh_set_buffer(mm.get_rid(), full)
			mm.visible_instance_count = vis
			mmi.visible = true
		return
	for parts: Array in _units.values():
		for part: Part in parts:
			part.node.position = part.from.lerp(part.to, t)
			part.node.rotation.y = lerp_angle(part.from_yaw, part.to_yaw, t)


func _ensure_model_idx(proto_id: int) -> Array:
	if protos == null:
		return [-1, 1.0]
	var proto: ProtoDB.EntityProto = protos.entity(proto_id)
	if proto == null:
		return [-1, 1.0]
	var shared := ModelLibrary.mover_model(proto.name)
	if shared.is_empty():
		return [-1, 1.0]
	var mname := str(shared[0])
	var sc := float(shared[1])
	var existing: Variant = _model_to_idx.get(mname)
	if existing != null:
		var idx := int(existing)
		if _mmis[idx] == null:
			var mesh_late := ModelLibrary.mesh_for(mname)
			if mesh_late != null:
				_mmis[idx] = _make_mmi(mesh_late)
		return [idx if _mmis[idx] != null else -1, sc]
	var mesh := ModelLibrary.mesh_for(mname)
	if mesh == null:
		return [-1, sc]
	var idx := _model_names.size()
	_model_names.append(mname)
	_model_to_idx[mname] = idx
	_mmis.append(_make_mmi(mesh))
	return [idx, sc]


func _make_mmi(mesh: Mesh) -> MultiMeshInstance3D:
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_custom_data = false
	mm.mesh = mesh
	mm.custom_aabb = BOUNDS
	var mmi := MultiMeshInstance3D.new()
	mmi.multimesh = mm
	mmi.custom_aabb = BOUNDS
	mmi.set_instance_shader_parameter("f3d_glow", 1.0)
	add_child(mmi)
	return mmi


func _update(list: Dictionary) -> void:
	if _nat != null:
		var active := PackedInt32Array()
		for unit_v in list:
			active.push_back(int(unit_v))
		_nat.demolisher_retain_units(active)
		for unit_v in list:
			var unit := int(unit_v)
			var segs: Array = list[unit_v].get("segments", [])
			var n := segs.size()
			var p_arr := PackedInt32Array()
			var pos_arr := PackedVector2Array()
			var ori_arr := PackedFloat32Array()
			var midx_arr := PackedInt32Array()
			var sc_arr := PackedFloat32Array()
			p_arr.resize(n)
			pos_arr.resize(n)
			ori_arr.resize(n)
			midx_arr.resize(n)
			sc_arr.resize(n)
			for i in n:
				var seg: Dictionary = segs[i]
				var pid := int(seg["proto"])
				var info := _ensure_model_idx(pid)
				p_arr[i] = pid
				pos_arr[i] = seg["position"] as Vector2
				ori_arr[i] = float(seg["orientation"])
				midx_arr[i] = int(info[0])
				sc_arr[i] = float(info[1])
			_nat.demolisher_sync_unit(unit, p_arr, pos_arr, ori_arr, midx_arr, sc_arr, HEAD_LEAD, TELEPORT)
		return
	for unit in _units.keys():
		if not list.has(unit):
			for part: Part in _units[unit]:
				part.node.queue_free()
			_units.erase(unit)
	for unit in list:
		var segs: Array = list[unit].get("segments", [])
		var parts: Array = _units.get(unit, [])
		while parts.size() > segs.size():
			(parts.pop_back() as Part).node.queue_free()
		for i in segs.size():
			var seg: Dictionary = segs[i]
			var at := Vector3((seg["position"] as Vector2).x, 0.0, (seg["position"] as Vector2).y)
			var yaw := Visuals.orientation_yaw(float(seg["orientation"]))
			if i == 0:
				at += Basis(Vector3.UP, yaw) * Vector3(0.0, 0.0, -HEAD_LEAD * _scale_of(int(seg["proto"])))
			var part: Part = parts[i] if i < parts.size() else null
			if part == null or part.proto != int(seg["proto"]):
				if part != null:
					part.node.queue_free()
				part = _make(int(seg["proto"]))
				if part == null:
					part = Part.new()  # a part without a model: kept in line, drawn as nothing
					part.node = MeshInstance3D.new()
					add_child(part.node)
				part.proto = int(seg["proto"])
				part.from = at
				part.from_yaw = yaw
				if i < parts.size():
					parts[i] = part
				else:
					parts.append(part)
			else:
				part.from = part.node.position
				part.from_yaw = part.node.rotation.y
				if part.from.distance_to(at) > TELEPORT:
					part.from = at
					part.from_yaw = yaw
			part.to = at
			part.to_yaw = yaw
		_units[unit] = parts


func _scale_of(proto_id: int) -> float:
	var proto: ProtoDB.EntityProto = protos.entity(proto_id) if protos != null else null
	var shared := ModelLibrary.mover_model(proto.name) if proto != null else []
	return float(shared[1]) if not shared.is_empty() else 1.0


func _make(proto_id: int) -> Part:
	if protos == null:
		return null
	var proto: ProtoDB.EntityProto = protos.entity(proto_id)
	if proto == null:
		return null
	var shared := ModelLibrary.mover_model(proto.name)
	if shared.is_empty():
		return null
	var mesh := ModelLibrary.mesh_for(str(shared[0]))
	if mesh == null:
		return null
	var part := Part.new()
	part.model = str(shared[0])
	part.node = MeshInstance3D.new()
	part.node.mesh = mesh
	part.node.scale = Vector3.ONE * float(shared[1])
	# The lava glows (a lone MeshInstance3D has no INSTANCE_CUSTOM for the buildings' glow).
	part.node.set_instance_shader_parameter("f3d_glow", 1.0)
	add_child(part.node)
	return part


func _clear() -> void:
	if _nat != null:
		_nat.demolisher_clear()
		for mmi in _mmis:
			if mmi != null:
				mmi.multimesh.visible_instance_count = 0
				mmi.visible = false
	for parts: Array in _units.values():
		for part: Part in parts:
			part.node.queue_free()
	_units.clear()
