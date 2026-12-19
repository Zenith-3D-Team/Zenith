extends RefCounted
## The character's skeleton: Wube's printable character, skinned by tools/models/wube_rig.py
## (every vertex follows up to two bones, blended by position, so joints stretch instead of
## tearing). The bones are posed here on the CPU and handed to the model's own copy of its
## materials as matrices (rig_mode 3 in factorio_material.gdshaderinc).
##
## A pose is a turn per bone about its head, in the model's frame at rest (the character facing
## north, -Z; its right is +X): X swings a hanging limb forward (and tips the spine and head
## back), Z swings a right limb out to the side (a left one in), Y twists. Children turn with
## their parents. The root also moves and turns the whole body (`root_offset`, `body_turn`).

const CreatureModels := preload("res://scripts/world/creature_models.gd")

var names: Array[String] = []
var parents := PackedInt32Array()
var heads := PackedVector3Array()
var tails := PackedVector3Array()
var index := {}
## Per bone, its turn (Euler angles, radians, YXZ), set each frame by the animation.
var _turns_buf := PackedVector3Array()
var turns: PackedVector3Array:
	get:
		if _ext_valid and _ext_native != null:
			return _ext_native.call(&"pose_turns")
		if _native != null:
			return _native.call(&"pose_turns")
		return _turns_buf
	set(v):
		_turns_buf = v
		if _native != null:
			_native.call(&"pose_set_turns", v)
## Moves the whole body (tiles), after `body_turn`.
var root_offset := Vector3.ZERO
## Turns the whole body about `body_pivot` (falling over).
var body_turn := Basis.IDENTITY
var body_pivot := Vector3.ZERO
## Per bone: rest pose -> posed, in the model's frame.
var _skins_buf: Array[Transform3D] = []
var skins: Array[Transform3D]:
	get:
		if _ext_valid and _ext_native != null:
			var s: Variant = _ext_native.call(&"pose_skins")
			if s is Array:
				var out: Array[Transform3D] = []
				out.assign(s)
				return out
		if _native != null:
			var s2: Variant = _native.call(&"pose_skins")
			if s2 is Array:
				var out2: Array[Transform3D] = []
				out2.assign(s2)
				return out2
		return _skins_buf
	set(v):
		_skins_buf = v
var _native: RefCounted = null
var _ext_native: RefCounted = null
var _ext_rows: Array[Vector4] = []
var _ext_valid := false


func _ensure_native() -> RefCounted:
	if _native == null and ClassDB.class_exists(&"CharacterRigNative"):
		_native = ClassDB.instantiate(&"CharacterRigNative")
		if not names.is_empty():
			_native.call(&"pose_setup", PackedStringArray(names), parents, heads, tails)
	return _native


func load_rig(model: String) -> bool:
	var rig := CreatureModels.rig(model)
	if str(rig.get("mode", "")) != "pose":
		return false
	for b in rig.get("bones", []):
		index[str(b["name"])] = names.size()
		names.append(str(b["name"]))
		parents.append(int(b["parent"]))
		var h: Array = b["head"]
		var t: Array = b["tail"]
		heads.append(Vector3(float(h[0]), float(h[1]), float(h[2])))
		tails.append(Vector3(float(t[0]), float(t[1]), float(t[2])))
	_turns_buf.resize(names.size())
	_skins_buf.resize(names.size())
	_ext_valid = false
	_ext_native = null
	var nat := _ensure_native()
	if nat != null and not names.is_empty():
		nat.call(&"pose_setup", PackedStringArray(names), parents, heads, tails)
	return not names.is_empty()


func clear() -> void:
	_ext_valid = false
	_ext_native = null
	_turns_buf.fill(Vector3.ZERO)
	root_offset = Vector3.ZERO
	body_turn = Basis.IDENTITY
	var nat := _ensure_native()
	if nat != null:
		nat.call(&"pose_clear")


## Adds `amount` of a turn to a bone (poses are sums of weighted layers).
func add(bone: String, turn: Vector3, amount := 1.0) -> void:
	_ext_valid = false
	_ext_native = null
	var i: int = index.get(bone, -1)
	if i >= 0:
		_turns_buf[i] += turn * amount
		var nat := _ensure_native()
		if nat != null:
			nat.call(&"pose_add", i, turn, amount)


func compute() -> void:
	_ext_valid = false
	_ext_native = null
	var nat := _ensure_native()
	if nat != null:
		nat.call(&"pose_set_root", root_offset, body_turn, body_pivot)
		nat.call(&"pose_compute")
		return
	var root := Transform3D(Basis.IDENTITY, root_offset) \
		* Transform3D(body_turn, body_pivot - body_turn * body_pivot)
	for i in names.size():
		var r := Basis.from_euler(_turns_buf[i])
		var local := Transform3D(r, heads[i] - r * heads[i])
		_skins_buf[i] = (_skins_buf[parents[i]] if parents[i] >= 0 else root) * local


## Used by CharacterAnim when stepping directly inside its own CharacterRigNative instance.
func _set_external_pose(nat: RefCounted, ext_rows: Array[Vector4]) -> void:
	_ext_native = nat
	_ext_rows = ext_rows
	_ext_valid = true


## Rows of every bone's matrix for the material's rig_bone (16 bones, the rest at rest).
func rows() -> Array[Vector4]:
	if _ext_valid:
		return _ext_rows
	var nat := _ensure_native()
	if nat != null:
		var res: Variant = nat.call(&"pose_rows")
		if res is Array:
			var out: Array[Vector4] = []
			out.assign(res)
			return out
	var out: Array[Vector4] = []
	for i in 16:
		var m: Transform3D = _skins_buf[i] if i < _skins_buf.size() else Transform3D.IDENTITY
		var b := m.basis
		for r in 3:
			out.append(Vector4(b.x[r], b.y[r], b.z[r], m.origin[r]))
	return out


## Where a point of the rest pose on `bone` is now, in the model's frame.
func point(bone: String, rest: Vector3) -> Vector3:
	if _ext_valid and _ext_native != null:
		return _ext_native.call(&"pose_point", int(index[bone]), rest)
	var nat := _ensure_native()
	if nat != null:
		return nat.call(&"pose_point", int(index[bone]), rest)
	return _skins_buf[index[bone]] * rest


## A frame carried by `bone`, given in the rest pose (a tool in the hand).
func frame(bone: String, rest: Transform3D) -> Transform3D:
	if _ext_valid and _ext_native != null:
		return _ext_native.call(&"pose_frame", int(index[bone]), rest)
	var nat := _ensure_native()
	if nat != null:
		return nat.call(&"pose_frame", int(index[bone]), rest)
	return _skins_buf[index[bone]] * rest


func head_of(bone: String) -> Vector3:
	return heads[index[bone]]


func tail_of(bone: String) -> Vector3:
	return tails[index[bone]]
