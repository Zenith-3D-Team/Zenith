extends RefCounted
## A model's baked (skeletal) animation, played by the model shader while the machine works.
##
## A modeller's .glb may carry one skinned mesh and an action that moves its bones (Blender: an
## armature, exported with its animation). Zenith draws models instanced and flattened, so nothing
## plays the skeleton: instead each bone's matrix at each frame of the action is worked out here
## (from the glTF itself: nodes, skin, animation samplers) into a texture, every vertex keeps its four
## bones and weights in CUSTOM3, and the shader (factorio_material.gdshaderinc, anim_mode 8) blends
## them at the frame the machine's own clock has reached: running while it works, coasting to a
## stop when it stops, as every other moving part. Triangles only on bones that never move stay in
## the model's body; the rest become one moving part, "baked" (model_library.gd Load).
## Worker-thread safe: plain arrays and an ImageTexture.

const NativeLibrary := preload("res://scripts/native_library.gd")
const Switches := preload("res://scripts/switches.gd")

static var _native_inst: RefCounted = null
static var _native_mutex := Mutex.new()


static func _nat() -> RefCounted:
	_native_mutex.lock()
	if _native_inst == null:
		if OS.get_thread_caller_id() == OS.get_main_thread_id():
			NativeLibrary.ensure()
		if ClassDB.class_exists(&"ModelAssetsNative"):
			_native_inst = ClassDB.instantiate(&"ModelAssetsNative")
	_native_mutex.unlock()
	return _native_inst

## Frames a second an action is sampled at, at least (between frames the shader blends): an action
## keyed more often is sampled at its own key rate, up to MAX_FPS, so every key is a frame.
const FPS := 30.0
const MAX_FPS := 60.0
const MAX_FRAMES := 4096
## Between two frames a bone that turns more than about 30 degrees is shown at the nearer frame, not
## mixed: a mix of two matrices far apart shrinks the bone (a fan turning 115 degrees a frame drew at
## 57% of its width). The cosine of that turn, for the shader's bake_snap; -2 always mixes.
const SNAP := 0.866
## --baked-anim=old: as before 0.2.2, every action at 30 frames a second, at most 512, always mixed.
static var old_anim := Switches.has("--baked-anim=old")
const OLD_MAX_FRAMES := 512
## Bones whose matrix changes less than this over the action count as still.
const STILL := 0.0005
const FactorioMotion := preload("res://scripts/world/factorio_motion.gd")


## What a .glb's skeleton and actions need (or {} when it has neither a skin nor animated objects):
##   rest       per skin joint, the matrix that puts a stored vertex in the skin's rest pose, before
##              the mesh object's transform (glTF skins ignore that transform; Zenith then applies it)
##   node_joints  glTF node -> joint: objects with a mesh that the actions move (a roller, a lid),
##              each played as a bone of its own after the skin's joints
##   animated   true when something moves; then also frames, duration (s), fps (frames a second),
##              tex (ImageTexture RGBAF: 3 texels a joint, a row a frame), image, moving
##              (PackedByteArray: 1 a joint that moves), snap (the shader's bake_snap)
## Every action is played at once (Blender exports one per object), each looping on its own length.
## `read`: the file read already (model_textures.gd read_glb), else it is read here.
static func bake(path: String, read := {}, clips: Array = []) -> Dictionary:
	var glb := _read(path) if read.is_empty() else _from_read(read)
	if glb.is_empty():
		return {}
	var nat := _nat()
	if nat == null:
		return {}
	var doc: Dictionary = glb["doc"]
	if not clips.is_empty():
		doc = _select_clips(doc, clips)
	var out: Dictionary = nat.call(&"skin_bake", doc, glb["bin"], old_anim)
	if bool(out.get("animated", false)) and out.get("image") is Image:
		FactorioMotion.plunge(out, path.get_file().get_basename(), doc.get("nodes", []))
		out["tex"] = ImageTexture.create_from_image(out["image"] as Image)
		# A single authored clip can opt into state-driven playback in its own GLB.
		var meta: Variant = glb["doc"].get("extras", {})
		if meta is Dictionary and path.get_file().to_lower() == "gun-turret.glb":
			var span: Variant = meta.get("zenith_action_seconds")
			if span is Array and span.size() == 2 and str(span[0]).is_valid_float() and str(span[1]).is_valid_float():
				var times := Vector3(float(span[0]), float(span[1]), float(out["duration"]))
				if times.x > 0.0 and times.x < times.y and times.y <= times.z:
					out["action_clip"] = times
					_cache_action_anchor(out, times)
					out["fixed_joints"] = _fixed_joints(out["names"], out["joint_parents"])
	return out


## On this rigid rig the turntable and its descendants yaw as a unit. The
## other bones still play the clip, but stay aligned with the static base.
static func _fixed_joints(names: PackedStringArray, parents: PackedInt32Array) -> int:
	var turn := names.find("Rotation_Plate")
	if turn < 0 or names.size() != parents.size() or names.size() > 31:
		return 0
	var fixed := 0
	for joint in names.size():
		var ancestor := joint
		for depth in names.size():
			if ancestor == turn or ancestor < 0:
				break
			ancestor = parents[ancestor]
		if ancestor != turn:
			fixed |= 1 << joint
	return fixed


## The authored flash collapses to its origin in the ready pose. Sample the
## raised pose once, so lighting and tracers follow the animated mesh.
static func _cache_action_anchor(bake: Dictionary, times: Vector3) -> void:
	var index: int = bake.get("names", []).find("Muzzle_Flash")
	if index < 0:
		return
	var image: Image = bake["image"]
	var frame := roundi((image.get_height() - 1) * times.x / times.z)
	var point := Vector3.ZERO
	for axis in 3:
		var row := image.get_pixel(index * 3 + axis, frame)
		if Vector3(row.r, row.g, row.b).length_squared() > 0.000001:
			return
		point[axis] = row.a
	bake["action_anchor"] = point


## Preserve the shared GLB read. An incomplete selection uses the original set
## so a mistyped name cannot silently remove one joint's tracks.
static func _select_clips(doc: Dictionary, clips: Array) -> Dictionary:
	var actions: Variant = doc.get("animations")
	if not actions is Array:
		return doc
	var named := {}
	for item: Variant in actions:
		if item is Dictionary and item.get("name") is String:
			named[item["name"]] = item
	var selected := []
	for key: String in clips:
		if not named.has(key):
			return doc
		selected.append(named[key])
	var result := doc.duplicate()
	result["animations"] = selected
	return result


## Frames a second for an action whose closest keys are `spacing` seconds apart: its own key rate,
## between FPS and MAX_FPS (30 with --baked-anim=old).
static func frame_rate(spacing: float) -> float:
	return float(_nat().call(&"skin_frame_rate", spacing, old_anim))


## A bone's matrix between frames a and b, u of the way (0..1), as the shader's anim_baked draws it:
## mixed, unless one of its axes turns further than acos(snap) between them; then the nearer frame.
static func shown(a: Transform3D, b: Transform3D, u: float, snap: float) -> Transform3D:
	return _nat().call(&"skin_shown", a, b, u, snap) as Transform3D


## The cosine of the largest turn of a's axes to b's (the shader's bake_turned); 1 for an axis scaled
## to nothing at either end (shrinking away is a scale, mixed as before).
static func turned(a: Transform3D, b: Transform3D) -> float:
	return float(_nat().call(&"skin_turned", a, b))


## Drawn positions and normals of a skinned surface put in the skin's rest pose (bones and weights
## per vertex, 4 each), as Blender shows the model.
static func pose(arrays: Array, rest: Array) -> void:
	_nat().call(&"skin_pose", arrays, rest)


## The box a baked part's vertices may reach: its rest box carried by every moving bone at every frame.
static func box_of(bake: Dictionary, rest: AABB) -> AABB:
	var image: Image = bake["image"]
	var moving: PackedByteArray = bake["moving"]
	return _nat().call(&"skin_box_of", image, int(bake["frames"]), moving, rest) as AABB


## Highest Y any vertex of a baked animated part reaches across its action's frames, using each
## bone's own vertex bounds (tighter than box_of(), which turns the whole model's box by each bone).
static func peak_y(bake: Dictionary, groups: Array) -> float:
	var image: Image = bake.get("image")
	var frames := int(bake.get("frames", 0))
	var joints := int(bake.get("joints", 0))
	if image == null or frames <= 0 or joints <= 0:
		return -INF
	return float(_nat().call(&"skin_peak_y", image, frames, joints, groups))


## Per-frame 0..1 "is the drill bit plunged into the ore" curve for baked mining-drill animations.
## Finds the moving joint with the largest vertical plunge near the bottom of the drill; returns an
## empty array if the model has no significant vertical plunge (e.g. spin-only drills).
static func drill_down_frames(bake: Dictionary, groups: Array) -> PackedFloat32Array:
	var image: Image = bake.get("image")
	var frames := int(bake.get("frames", 0))
	var joints := int(bake.get("joints", 0))
	if image == null or frames <= 1 or joints <= 0:
		return PackedFloat32Array()
	return _nat().call(&"skin_drill_down_frames", image, frames, joints, groups) as PackedFloat32Array


## Each vertex's four bones and weights for CUSTOM3: bone + weight * 0.999 per channel, so the shader
## reads the bone with floor() and the weight with fract() (renormalised there). Weights are bones of
## the skin's joint list, as glTF's JOINTS_0.
static func pack(bones: PackedInt32Array, weights: PackedFloat32Array, count: int) -> PackedFloat32Array:
	return _nat().call(&"skin_pack", bones, weights, count) as PackedFloat32Array


## True when any of the vertex's bones with weight moves.
static func moves(bake: Dictionary, bones: PackedInt32Array, weights: PackedFloat32Array, v: int) -> bool:
	var moving: PackedByteArray = bake["moving"]
	return bool(_nat().call(&"skin_moves", moving, bones, weights, v))


## The .glb's JSON and binary chunk, or {}.
static func _from_read(read: Dictionary) -> Dictionary:
	var bytes: PackedByteArray = read["bytes"]
	var at := int(read["bin_at"])
	return {"doc": read["doc"], "bin": bytes.slice(at, at + int(read["bin_len"])) if at >= 0 else PackedByteArray()}


static func _read(path: String) -> Dictionary:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null or f.get_length() < 20 or f.get_32() != 0x46546C67:
		return {}
	f.get_32()
	f.get_32()
	var json_len := f.get_32()
	f.get_32()
	var doc = JSON.parse_string(f.get_buffer(json_len).get_string_from_utf8())
	if not doc is Dictionary:
		return {}
	var bin := PackedByteArray()
	if f.get_position() + 8 <= f.get_length():
		var bin_len := f.get_32()
		f.get_32()
		bin = f.get_buffer(bin_len)
	return {"doc": doc, "bin": bin}
