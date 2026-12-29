extends SkeletonModifier3D
## Firing the pack's submachine gun on the run (character_gltf.gd): the legs and hips stay the running clip's, the
## spine, head, arms and gun are the standing clips' (AIM, FIRE), turned at the waist to the target. Works on what the
## AnimationPlayer has just posed, eases in and out, and is off (`active`) otherwise.

const AIM := "SMG_Aim"
const FIRE := "SMG_Fire"
const FADE_IN := 0.12
const FADE_OUT := 0.25
const HOLD := 0.5  # seconds the gun stays on the target after the last shot
const TURN_RATE := 14.0
const MAX_TURN := 1.75  # a little over what the body leaves to the waist (avatar.gd _body_yaw())
const FIRE_KEYS := 6
const WAIST := {"Spine.001": 0.35, "Spine.002": 0.7, "Spine.003": 1.0}  # each one's share of the turn
const CHEST := "Spine.003"
const GUN := "Weapon"

var weight := 0.0
var _bones := PackedInt32Array()  # the spine and all on it, parents first
var _shares := PackedFloat32Array()  # WAIST's for the bone, or -1
var _poses: Array = []  # AIM's, then FIRE's keys: [turns by _bones, the gun in the chest's frame]
var _fire_seconds := 0.1
var _chest := -1
var _gun := -1
var _up := Vector3.UP  # in the skeleton's frame
var _held := 0.0
var _shot_at := 0.0
var _shooting := false
var _turn := 0.0


## Reads the clips. False when the skeleton or a clip isn't the pack's: the run clip then plays as it is.
func setup(skeleton: Skeleton3D, player: AnimationPlayer, up: Vector3) -> bool:
	active = false
	var spine := skeleton.find_bone("Spine.001")
	_chest = skeleton.find_bone(CHEST)
	_gun = skeleton.find_bone(GUN)
	if spine < 0 or _chest < 0 or _gun < 0 or skeleton.get_bone_parent(spine) < 0 or skeleton.get_bone_parent(_gun) >= 0 \
			or not player.has_animation(AIM) or not player.has_animation(FIRE):
		return false
	_up = up.normalized()
	var todo: Array[int] = [spine]
	while not todo.is_empty():
		var bone: int = todo.pop_front()
		_bones.append(bone)
		_shares.append(float(WAIST.get(skeleton.get_bone_name(bone), -1.0)))
		todo.append_array(skeleton.get_bone_children(bone))
	var fire := player.get_animation(FIRE)
	_fire_seconds = maxf(fire.length, 0.01)
	_poses.append(_read(skeleton, player.get_animation(AIM), 0.0))
	for k in FIRE_KEYS:
		_poses.append(_read(skeleton, fire, _fire_seconds * k / FIRE_KEYS))
	return true


## A clip at `at`: the waist's turns in the skeleton's frame, the others' in their parent's, and the gun in the chest's.
func _read(skeleton: Skeleton3D, clip: Animation, at: float) -> Array:
	var tracks := {}
	for i in clip.get_track_count():
		var path := clip.track_get_path(i)
		if path.get_subname_count() > 0:
			tracks["%s:%d" % [path.get_subname(0), clip.track_get_type(i)]] = i
	var local := func(bone: int) -> Transform3D:
		var bone_name := skeleton.get_bone_name(bone)
		var rest := skeleton.get_bone_rest(bone)
		var p: int = tracks.get("%s:%d" % [bone_name, Animation.TYPE_POSITION_3D], -1)
		var r: int = tracks.get("%s:%d" % [bone_name, Animation.TYPE_ROTATION_3D], -1)
		return Transform3D(Basis(clip.rotation_track_interpolate(r, at) if r >= 0 else rest.basis.get_rotation_quaternion()),
			clip.position_track_interpolate(p, at) if p >= 0 else rest.origin)
	var whole := func(bone: int) -> Transform3D:
		var frame := Transform3D.IDENTITY
		while bone >= 0:
			frame = (local.call(bone) as Transform3D) * frame
			bone = skeleton.get_bone_parent(bone)
		return frame
	var turns: Array[Quaternion] = []
	for i in _bones.size():
		var frame: Transform3D = whole.call(_bones[i]) if _shares[i] >= 0.0 else local.call(_bones[i])
		turns.append(frame.basis.get_rotation_quaternion())
	return [turns, (whole.call(_chest) as Transform3D).affine_inverse() * (whole.call(_gun) as Transform3D)]


## Each frame before the skeleton is posed. `running`: with this gun drawn; `turn`: from where the legs face to the
## target, + to the left.
func update(delta: float, running: bool, firing: bool, shot: bool, turn: float) -> void:
	_held = HOLD if firing else maxf(0.0, _held - delta)
	var on := running and _held > 0.0
	if on and weight <= 0.0:
		_turn = clampf(turn, -MAX_TURN, MAX_TURN)
	weight = move_toward(weight, 1.0 if on else 0.0, delta / (FADE_IN if on else FADE_OUT))
	if firing:  # (after it the gun keeps where it pointed)
		_turn += clampf(clampf(turn, -MAX_TURN, MAX_TURN) - _turn, -PI, PI) * (1.0 - exp(-delta * TURN_RATE))
	_shot_at = fmod(_shot_at + delta, _fire_seconds) if shot and _shooting else 0.0
	_shooting = shot
	active = weight > 0.0


func _process_modification_with_delta(_delta: float) -> void:
	var skeleton := get_skeleton()
	if skeleton == null or weight <= 0.0 or _poses.is_empty():
		return
	var pose: Array = _poses[1 + int(_shot_at / _fire_seconds * FIRE_KEYS) % FIRE_KEYS if _shooting else 0]
	var turns: Array[Quaternion] = pose[0]
	var w := weight * weight * (3.0 - 2.0 * weight)
	var gun := skeleton.get_bone_global_pose(_chest).affine_inverse() * skeleton.get_bone_global_pose(_gun)
	var hips := skeleton.get_bone_global_pose(skeleton.get_bone_parent(_bones[0])).basis.get_rotation_quaternion()
	var under := hips  # the waist's turn so far, as it is without easing
	for i in _bones.size():
		var to := turns[i]
		if _shares[i] >= 0.0:
			var whole := Quaternion(_up, _turn * _shares[i]) * to
			to = under.inverse() * whole
			under = whole
		skeleton.set_bone_pose_rotation(_bones[i], skeleton.get_bone_pose_rotation(_bones[i]).slerp(to.normalized(), w))
	gun = skeleton.get_bone_global_pose(_chest) * gun.interpolate_with(pose[1], w)
	skeleton.set_bone_pose_position(_gun, gun.origin)
	skeleton.set_bone_pose_rotation(_gun, gun.basis.get_rotation_quaternion())
