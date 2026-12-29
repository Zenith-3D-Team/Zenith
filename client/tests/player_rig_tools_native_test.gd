extends SceneTree
## Unit and benchmark checks for CharacterRigNative and PlayerToolsNative.
##   godot --headless --audio-driver Dummy --path client -s res://tests/player_rig_tools_native_test.gd
## Prints "PLAYER RIG TOOLS NATIVE FAILS: 0" when all pass; quits with 1 otherwise.

const CharacterPose := preload("res://scripts/player/character_pose.gd")
const CharacterAnim := preload("res://scripts/player/character_anim.gd")
const Avatar := preload("res://scripts/player/avatar.gd")
const CameraRig := preload("res://scripts/player/camera_rig.gd")
const CharacterGltf := preload("res://scripts/player/character_gltf.gd")
const DropLane := preload("res://scripts/player/drop_lane.gd")
const CursorOverlay := preload("res://scripts/player/cursor_overlay.gd")
const TestEnv := preload("res://tests/test_env.gd")

var passes := 0
var fails := 0


func check(ok: bool, what: String) -> void:
	if ok:
		passes += 1
	else:
		fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	TestEnv.isolate("player_rig_tools_native_test")
	_run.call_deferred()


func _run() -> void:
	check(ClassDB.class_exists(&"CharacterRigNative"), "CharacterRigNative is registered in ClassDB")
	check(ClassDB.class_exists(&"PlayerToolsNative"), "PlayerToolsNative is registered in ClassDB")
	if not ClassDB.class_exists(&"CharacterRigNative") or not ClassDB.class_exists(&"PlayerToolsNative"):
		_finish()
		return

	_test_character_pose_fk()
	_test_character_anim_state_machine()
	_test_avatar_math()
	_test_drawn_tick()
	_test_camera_rig_math()
	_test_camera_map_view()
	_test_player_tools_math()
	_test_benchmarks()
	_finish()


func _test_character_pose_fk() -> void:
	var nat: RefCounted = ClassDB.instantiate(&"CharacterRigNative")
	var pose := CharacterPose.new()
	var loaded := pose.load_rig("character")
	check(loaded, "CharacterPose.load_rig('character') succeeds")
	if not loaded:
		return
	pose.clear()
	pose.add("spine", Vector3(0.2, -0.3, 0.1), 1.0)
	pose.add("head", Vector3(-0.1, 0.4, 0.0), 0.5)
	pose.root_offset = Vector3(0.0, 0.25, 0.0)
	pose.compute()
	var rows := pose.rows()
	check(rows.size() == 48, "CharacterPose.rows returns 48 Vector4 rows (%d)" % rows.size())
	var p := pose.point("head", pose.tail_of("head"))
	check(p.is_finite() and p.y > 1.4, "CharacterPose.point('head', tail) finite and elevated (%s)" % p)

	# Direct native FK check + clamped array guard
	var ok_setup: bool = bool(nat.call(&"pose_setup", PackedStringArray(["root", "child"]),
		PackedInt32Array([-1, 0, 999]), PackedVector3Array([Vector3.ZERO, Vector3(0, 1, 0)]),
		PackedVector3Array([Vector3(0, 1, 0), Vector3(0, 2, 0)])))
	check(ok_setup and int(nat.call(&"pose_bone_count")) == 2, "pose_setup clamps mismatched array lengths")
	nat.call(&"pose_add", 0, Vector3(0.0, 0.0, PI * 0.5), 1.0)
	nat.call(&"pose_add", 99, Vector3(1, 1, 1), 1.0)  # out-of-bounds ignored safely
	nat.call(&"pose_compute")
	var tip: Vector3 = nat.call(&"pose_point", 1, Vector3(0, 2, 0))
	check(tip.is_equal_approx(Vector3(-2, 0, 0)), "2-bone FK rotates child tail around root head: %s" % tip)


func _test_character_anim_state_machine() -> void:
	var pose := CharacterPose.new()
	if not pose.load_rig("character"):
		return
	var anim := CharacterAnim.new()
	var dt := 1.0 / 60.0
	anim.running = true
	for _i in 60:
		anim.step(pose, dt, 9.0 * dt)
	check(anim.footfalls >= 2, "Running 1s at 9 t/s advances footfalls (%d)" % anim.footfalls)
	check(anim.air_state == CharacterAnim.Air.GROUND, "Starts on ground")

	anim.running = false
	anim.mining = true
	var saw_strike := false
	for _i in 45:
		anim.step(pose, dt, 0.0)
		if anim.mine_strike_hit:
			saw_strike = true
	check(saw_strike and anim.pickaxe_shown, "Mining swing triggers mine_strike_hit and shows pickaxe")

	anim.mining = false
	anim.aiming = true
	anim.firing = true
	anim.aim_twist = 0.7
	anim.kick(1.2)
	for _i in 15:
		anim.step(pose, dt, 0.0)
	check(anim.gun_shown and not anim.pickaxe_shown, "Aiming/firing shows gun and hides pickaxe")

	# Add-on pose layer clamping
	var head_idx: int = pose.index["head"]
	anim.layer = [[head_idx, Vector3(5.0, 0.0, 0.0), 1.0, false]]
	anim.step(pose, dt, 0.0)
	var clamped_x: float = pose.turns[head_idx].x
	check(clamped_x <= CharacterAnim.JOINTS["head"][1].x + 0.001,
		"Pose layer clamped to JOINTS max (%.3f <= %.3f)" % [clamped_x, CharacterAnim.JOINTS["head"][1].x])
	anim.layer = []

	# Static IK & Hermite curve
	var ik: Vector2 = CharacterAnim.leg_ik(0.35, 0.39, 0.1, -0.65)
	check(ik.is_finite() and ik.x > ik.y, "CharacterAnim.leg_ik returns valid thigh/shin angles (%s)" % ik)
	var cval: float = CharacterAnim.curve([[0.0, 0.0], [0.5, 1.0], [1.0, 0.0]], 0.5)
	check(is_equal_approx(cval, 1.0), "CharacterAnim.curve hits midpoint key (%.3f)" % cval)


## Commands whose reach the bridge measures say which of the game's ticks the player saw the character at.
func _test_drawn_tick() -> void:
	var a := Avatar.new()
	check(a.drawn_tick() == -1 and not a.with_tick({"t": "build"}).has("dk"), "nothing heard of the character: no tick")
	a._clock.tick = 100.0
	a._clock.gap = 2.0
	check(a.drawn_tick() == 96 and a.with_tick({"t": "build"})["dk"] == 96, "drawn two sends behind the game's clock: %d" % a.drawn_tick())
	a.free()


func _test_avatar_math() -> void:
	var nat: RefCounted = ClassDB.instantiate(&"CharacterRigNative")
	var capped := Avatar.cap_lift(Vector3(3.0, 25.0, -4.0))
	check(is_equal_approx(capped.y, Avatar.LIFT_MAX) and Vector2(capped.x, capped.z).length() <= Avatar.OFFSET_MAX + 0.001,
		"Avatar.cap_lift clamps height and horizontal offset (%s)" % capped)
	var nan_capped := Avatar.cap_lift(Vector3(NAN, NAN, NAN))
	check(nan_capped == Vector3.ZERO, "Avatar.cap_lift converts NaN to ZERO")

	var uv := Avatar.beam_uv(Vector3(0.0, 0.0, -10.0))
	check(uv.x > 0.49 and uv.x < 0.51 and uv.y > 0.0 and uv.y < 1.0, "Avatar.beam_uv ahead on ground (%s)" % uv)
	var spot := Avatar.beam_spot_light(Vector3(0.0, 0.0, -8.0), Vector3.UP)
	check(spot > 0.1 and spot <= 1.0, "Avatar.beam_spot_light positive in cone (%.3f)" % spot)
	var cone_px: PackedByteArray = nat.call(&"avatar_cone_picture_pixels", 200)
	check(cone_px.size() == 200 * 200 * 2, "avatar_cone_picture_pixels generates LA8 200x200 (%d)" % cone_px.size())
	var mask_res: Dictionary = nat.call(&"avatar_beam_mask_pixels", cone_px, 200, Avatar.BEAM_MASK_SIZE)
	check((mask_res["data"] as PackedByteArray).size() == Avatar.BEAM_MASK_SIZE * Avatar.BEAM_MASK_SIZE * 3 and float(mask_res["gain"]) > 0.1,
		"avatar_beam_mask_pixels generates 96x96 RGB8 + gain (%.3f)" % float(mask_res["gain"]))

	# Sample ring + zig-zag smoothing
	check(int(nat.call(&"avatar_sample", 10.0, Vector3(0, 0, 0), 0.125)) == 1, "avatar_sample appends sample 1")
	check(int(nat.call(&"avatar_sample", 12.0, Vector3(0.3, 0, -0.3), 0.125)) == 1, "avatar_sample appends sample 2")
	var step_v: PackedFloat64Array = nat.call(&"avatar_follow_step", Vector3.ZERO, 0.0, 1.0 / 60.0, 11.0,
		Vector3(0.3, 0, -0.3), false, false, Vector3.ZERO, true, -PI * 0.25)
	check(step_v.size() == 4 and is_finite(step_v[0]) and step_v[0] > 0.0 and step_v[2] < 0.0,
		"avatar_follow_step interpolates along angled walk (%s)" % [step_v])


func _test_camera_rig_math() -> void:
	var nat: RefCounted = ClassDB.instantiate(&"CharacterRigNative")
	# Set a 10m hill at (0, 0) via GroundHeight-format sample_state
	var img := Image.create(8, 8, false, Image.FORMAT_RF)
	img.fill(Color(10.0, 0.0, 0.0))
	var state := [true, img.get_data(), Image.FORMAT_RF, Vector2(-16.0, -16.0), 4.0, Vector2i(8, 8),
		PackedByteArray(), Image.FORMAT_RF, Vector2.ZERO, 1.0, Vector2i.ZERO]
	nat.call(&"set_field", state)
	check(is_equal_approx(float(nat.call(&"ground_at", 0.0, 0.0)), 10.0), "CharacterRigNative.ground_at samples height field (10.0)")
	check(is_equal_approx(float(nat.call(&"ground_at", 100.0, 100.0)), 0.0), "CharacterRigNative.ground_at returns 0 outside field")

	# Low pitch (10 deg) at y=10 over a 10m hill should raise ground_pitch to keep camera above CLEARANCE
	nat.call(&"camera_step", 0.05, true, Vector3.ZERO, Vector3.ZERO, 0.0, true,
		false, false, false, false, true, false,
		true, false, true, 1.0, 45.0, 45.0, 10.0, 50.0,
		0.0, false, 20.0, 20.0, 0.0, 10.0, Vector2(1280, 720), 0.5,
		false, false, Vector3.ZERO, Vector3.ZERO, 0.0, false, true, Vector3(0, 10.85, 0))
	check(float(nat.call(&"get_cam_shown_pitch")) >= 10.0, "camera_step computes valid shown_pitch (%.2f)" % float(nat.call(&"get_cam_shown_pitch")))
	var gf: Vector3 = nat.call(&"camera_ground_forward", Basis.IDENTITY)
	var gr: Vector3 = nat.call(&"camera_ground_right", Basis.IDENTITY)
	check(gf.is_equal_approx(Vector3(0, 0, -1)) and gr.is_equal_approx(Vector3(1, 0, 0)),
		"camera_ground_forward/right flatten basis onto XZ")


## The map's remote view and the player's own view under it: turned since F6, it comes back also when the map
## zoomed in a second time while the remote view stayed open.
func _test_camera_map_view() -> void:
	var rig := CameraRig.new()
	root.add_child(rig)
	rig.set_ortho_view(true)
	rig._yaw_goal = 90.0
	rig._distance_goal = 33.0
	var own := [rig._yaw_goal, rig._distance_goal]
	rig.enter_map_view()
	rig._yaw_goal = 180.0  # turned and zoomed out in the remote view
	rig._distance_goal = 120.0
	rig.enter_map_view()
	rig.leave_map_view()
	var back := [rig._yaw_goal, rig._distance_goal]
	check(back == own, "camera: the player's view is back after two zooms in from the map (%s, was %s)" % [back, own])
	rig._yaw_goal = 45.0
	rig.enter_map_view()
	rig._yaw_goal = 180.0
	rig.leave_map_view()
	check(rig._yaw_goal == 45.0, "camera: the next remote view keeps the view it was opened from (yaw %s)" % rig._yaw_goal)
	rig.set_orthographic(false)
	var settings: Script = load("res://scripts/menu/settings.gd")
	var writes: int = settings.disk_saves
	rig.set_ortho_view(true)
	var file := ConfigFile.new()
	file.load(settings.path)
	var saved: Array = ["orthographic", "map_orthographic", "first_person_orthographic"].map(func(k: String) -> bool: return bool(file.get_value("camera", k, false)))
	check(settings.disk_saves - writes == 1 and saved == [true, true, true],
		"camera: F6 writes the settings once, all three projections in them (%d writes, %s)" % [settings.disk_saves - writes, saved])
	rig.set_orthographic(false)
	root.remove_child(rig)
	rig.queue_free()


func _test_player_tools_math() -> void:
	var nat: RefCounted = ClassDB.instantiate(&"PlayerToolsNative")
	# Highlight hash determinism + invalidation
	nat.call(&"highlight_hash_reset")
	nat.call(&"highlight_hash_int", 42)
	nat.call(&"highlight_hash_vec2", Vector2(1.5, -2.5))
	nat.call(&"highlight_hash_str", "transport-belt")
	check(not bool(nat.call(&"highlight_hash_commit")), "First highlight hash commit is a miss")
	nat.call(&"highlight_hash_reset")
	nat.call(&"highlight_hash_int", 42)
	nat.call(&"highlight_hash_vec2", Vector2(1.5, -2.5))
	nat.call(&"highlight_hash_str", "transport-belt")
	check(bool(nat.call(&"highlight_hash_commit")), "Identical highlight hash commit is a hit")
	nat.call(&"highlight_hash_reset")
	nat.call(&"highlight_hash_int", 43)
	nat.call(&"highlight_hash_vec2", Vector2(1.5, -2.5))
	nat.call(&"highlight_hash_str", "transport-belt")
	check(not bool(nat.call(&"highlight_hash_commit")), "Changed highlight hash commit invalidates")

	# Rects & picking
	var area: Rect2 = nat.call(&"held_build_area", Vector2(2.5, 3.5), Vector2i(1, 1), Vector2i(1, 1), false, Vector2.ZERO, Vector2.ZERO)
	var hit: bool = bool(nat.call(&"check_rects_intersect", area, PackedVector2Array([Vector2(2.5, 3.5)]),
		PackedInt32Array([0]), PackedByteArray([0]), PackedVector2Array([Vector2.ZERO]),
		PackedVector2Array([Vector2.ZERO]), PackedVector2Array([Vector2(-0.5, -0.5)]),
		PackedVector2Array([Vector2(0.5, 0.5)])))
	check(hit, "check_rects_intersect detects overlapping footprint")

	# Nearest poles (max 5)
	var poles := PackedVector2Array([Vector2(1, 0), Vector2(4, 0), Vector2(2, 0), Vector2(10, 0), Vector2(3, 0), Vector2(5, 0), Vector2(6, 0)])
	var wires := PackedFloat32Array([7.5, 7.5, 7.5, 7.5, 7.5, 7.5, 7.5])
	var near5: PackedVector2Array = nat.call(&"nearest_poles", poles, wires, Vector2.ZERO, 7.5, 5)
	check(near5.size() == 5 and near5[0] == Vector2(1, 0) and near5[4] == Vector2(5, 0),
		"nearest_poles returns closest 5 within reach (%s)" % [near5])

	# WireTool geometry
	var span_verts: PackedVector3Array = nat.call(&"wire_span_tris", Vector3(0, 2, 0), Vector3(5, 2, 0), 0.045, 0.035)
	var ring_verts: PackedVector3Array = nat.call(&"wire_ring_tris", Vector3(0, 0.05, 0), 7.5, 0.06, 64)
	check(span_verts.size() == 144 and ring_verts.size() == 384,
		"WireTool tris counts exact (%d, %d)" % [span_verts.size(), ring_verts.size()])

	# TileBrush coords & eval
	var coords: Array = nat.call(&"tile_brush_coords", Vector2(2.3, 4.7), 3)
	check(coords.size() == 9 and coords[4] == Vector2i(2, 4), "tile_brush_coords 3x3 centred on tile")
	var eval_codes: PackedInt32Array = nat.call(&"tile_brush_eval", Vector2(2.3, 4.7), 3,
		PackedInt32Array([1, 2, 2, 2, 2, 2, 2, 2, 2]),
		PackedByteArray([1, 0, 0, 0, 0, 0, 0, 0, 0]),
		PackedByteArray([1, 1, 0, 1, 1, 1, 1, 1, 1]),
		Vector2(2.5, 4.5), 10.0, false)
	check(eval_codes.size() == 9 and eval_codes[0] == 0 and eval_codes[1] == 1 and eval_codes[2] == 2,
		"tile_brush_eval assigns already/ok/bad codes (%s)" % [eval_codes])

	# CapsuleAim ring
	var cap_verts: PackedVector3Array = nat.call(&"capsule_ring_verts", Vector2(1, 2), 5.0, 0.02, 64)
	check(cap_verts.size() == 128, "capsule_ring_verts emits 64 segments = 128 vertices")

	# DropLane
	var d_at := DropLane.drop_at("inserter", {"id": [0.0, -1.0]}, Vector2(5.5, 5.5), 4, false)
	check(d_at.is_equal_approx(Vector2(6.5, 5.5)), "DropLane.drop_at turns east cleanly (%s)" % d_at)

	# PoleCoverage / CursorOverlay union_rects & minus_rects
	var u_rects := CursorOverlay.union_rects([Rect2(0, 0, 4, 4), Rect2(2, 0, 4, 4)])
	check(u_rects.size() == 1 and (u_rects[0] as Rect2).is_equal_approx(Rect2(0, 0, 6, 4)),
		"CursorOverlay.union_rects merges abutting/overlapping bands (%s)" % [u_rects])
	var m_rects := CursorOverlay.minus(Rect2(0, 0, 6, 4), [Rect2(2, 0, 2, 4)])
	check(m_rects.size() == 2, "CursorOverlay.minus splits center hole into 2 rects (%s)" % [m_rects])

	# CharacterGltf separable math
	var gltf_st: Dictionary = nat.call(&"gltf_step_math", 1.0 / 60.0, 0.15, true, false, false, false, false,
		0.0, 0.0, 0.0, 0.0, 0.0, 0, true)
	check(int(gltf_st["anim_choice"]) == 3 and not bool(gltf_st["hold_pistol"]),
		"gltf_step_math selects Movement_Forwards while running without combat")


func _test_benchmarks() -> void:
	var pose := CharacterPose.new()
	if not pose.load_rig("character"):
		return
	var anim := CharacterAnim.new()
	anim.running = true
	var t0 := Time.get_ticks_usec()
	for _i in 1000:
		anim.step(pose, 1.0 / 60.0, 0.15)
	var anim_us := Time.get_ticks_usec() - t0

	var nat_tools: RefCounted = ClassDB.instantiate(&"PlayerToolsNative")
	var rects := []
	for i in 40:
		rects.append(Rect2(float(i * 2), float((i % 5) * 2), 5.0, 5.0))
	t0 = Time.get_ticks_usec()
	for _i in 200:
		nat_tools.call(&"union_rects", rects)
	var union_us := Time.get_ticks_usec() - t0

	var nat_rig: RefCounted = ClassDB.instantiate(&"CharacterRigNative")
	var img := Image.create(32, 32, false, Image.FORMAT_RF)
	img.fill(Color(5.0, 0.0, 0.0))
	nat_rig.call(&"set_field", [true, img.get_data(), Image.FORMAT_RF, Vector2(-64, -64), 4.0, Vector2i(32, 32),
		PackedByteArray(), Image.FORMAT_RF, Vector2.ZERO, 1.0, Vector2i.ZERO])
	t0 = Time.get_ticks_usec()
	for _i in 1000:
		nat_rig.call(&"camera_step", 1.0 / 60.0, true, Vector3.ZERO, Vector3.ZERO, 0.0, true,
			false, false, false, false, true, false,
			true, false, true, 1.0, 45.0, 45.0, 12.0, 50.0,
			0.0, false, 30.0, 30.0, 0.0, 10.0, Vector2(1280, 720), 0.5,
			false, false, Vector3.ZERO, Vector3.ZERO, 0.0, false, true, Vector3(0, 5.85, 0))
	var cam_us := Time.get_ticks_usec() - t0

	print("BENCH: anim_step x1000 = %d us (%.2f us/call), union_rects(40) x200 = %d us, camera_step x1000 = %d us (%.2f us/call)" % [
		anim_us, float(anim_us) / 1000.0, union_us, cam_us, float(cam_us) / 1000.0])
	check(anim_us < 250000 and cam_us < 250000 and union_us < 250000, "Native benchmarks complete well within budget")


func _finish() -> void:
	TestEnv.clean()
	print("PLAYER RIG TOOLS NATIVE PASS: %d  FAILS: %d" % [passes, fails])
	quit(1 if fails > 0 else 0)
