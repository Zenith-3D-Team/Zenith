extends SceneTree
## Tests CinematicCameraNative AVI chunking, smoothing/spring math, Catmull-Rom paths, and tracking solver.

const NativeLibrary := preload("res://scripts/native_library.gd")

var fails := 0


func check(cond: bool, msg: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: %s" % msg)
	else:
		print("PASS: %s" % msg)


func _init() -> void:
	var ok: bool = NativeLibrary.ensure()
	check(ok and ClassDB.class_exists(&"CinematicCameraNative"), "CinematicCameraNative registered")
	var api_src := FileAccess.get_file_as_string("res://scripts/addons/addon_api.gd")
	check(api_src.contains("\"CinematicCameraNative\""), "AddonApi allowlists CinematicCameraNative")
	var nat: Object = ClassDB.instantiate(&"CinematicCameraNative")
	check(nat != null, "CinematicCameraNative instantiates")

	# AVI header + frame chunk + idx1
	var hdr: PackedByteArray = nat.call(&"avi_header_bytes", 1280, 720, 60)
	check(hdr.size() == 224, "avi header exact 224 bytes")
	check(hdr.slice(0, 4).get_string_from_ascii() == "RIFF", "RIFF marker")
	check(hdr.slice(8, 12).get_string_from_ascii() == "AVI ", "AVI marker")
	check(hdr.slice(220, 224).get_string_from_ascii() == "movi", "movi marker at 220")
	var jpeg := PackedByteArray([0xFF, 0xD8, 0xFF, 0xD9, 0x01]) # odd size -> padded
	var chunk: PackedByteArray = nat.call(&"avi_frame_chunk", jpeg)
	check(chunk.size() == 8 + 5 + 1, "avi_frame_chunk pads odd JPEG bytes to even size")
	check(chunk.slice(0, 4).get_string_from_ascii() == "00dc", "00dc chunk header")
	var idx: PackedByteArray = nat.call(&"avi_idx1_bytes", PackedInt32Array([4, 5, 20, 12]))
	check(idx.size() == 8 + 32, "avi_idx1_bytes builds 16-byte entry per frame")
	check(idx.slice(0, 4).get_string_from_ascii() == "idx1", "idx1 fourcc")

	# Smoothing + spring + look_at + NaN safety
	var rm: Vector2 = nat.call(&"smooth_ramped_move", 5.0, 20.0, 10.0, 2.0)
	check(absf(rm.x - 20.0) < 0.001 and absf(rm.y - 4.0) < 0.001, "ramped_move clamps at end")
	var sp0: Array = nat.call(&"spring_step", Vector3.ZERO, Vector3.ZERO, false, Vector3(10, 0, 0), 4.0, 0.016)
	check(sp0[0] == Vector3(10, 0, 0) and bool(sp0[2]), "spring_step snaps on first sample")
	var sp1: Array = nat.call(&"spring_step", Vector3.ZERO, Vector3.ZERO, true, Vector3(NAN, 0, 0), 4.0, 0.016)
	check((sp1[0] as Vector3).is_finite(), "spring_step rejects NaN goal")
	var la: Array = nat.call(&"pose_look_at", Vector3(0, 0, 0), Vector3(0, 0, -10))
	check(la.size() == 2 and absf(float(la[0])) < 0.001 and absf(float(la[1])) < 0.001, "pose_look_at north is yaw=0 pitch=0")

	# Catmull-Rom path build & sample
	var pts := PackedVector3Array([Vector3(0, 5, 0), Vector3(10, 5, 0), Vector3(20, 5, 10), Vector3(20, 5, 20)])
	var yaws := PackedFloat32Array([0.0, -PI * 0.5, -PI, -PI * 1.5])
	var pitches := PackedFloat32Array([-0.4, -0.4, -0.4, -0.4])
	var fovs := PackedFloat32Array([60.0, 50.0, 55.0, 65.0])
	var total: float = float(nat.call(&"path_build", pts, yaws, pitches, fovs, false, 48))
	check(total > 28.0 and total < 45.0, "Catmull-Rom total arc length sensible (got %.2f)" % total)
	var smp: Dictionary = nat.call(&"path_sample_s", total * 0.5)
	check((smp["pos"] as Vector3).is_finite() and float(smp["fov"]) >= 5.0 and float(smp["fov"]) <= 120.0, "path_sample_s mid-curve valid")
	var st_end: Array = nat.call(&"path_step_distance", 100.0, 5.0, 2.0, false)
	check(bool(st_end[0]) == true, "path_step_distance detects completion")

	# Tracking clustering & goal solver
	var ni: int = int(nat.call(&"track_nearest_idx", PackedVector3Array([Vector3(50, 0, 0), Vector3(2, 0, 0)]), Vector3.ZERO, 100.0))
	check(ni == 1, "track_nearest_idx picks closest point")
	var grp: Dictionary = nat.call(&"track_group_center",
		PackedVector3Array([Vector3(0, 0, 0), Vector3(4, 0, 0), Vector3(99, 0, 99)]),
		Vector3(2, 0, 0), 10.0, Vector3(1, 0, 0), 0.0)
	check(absf((grp["pos"] as Vector3).x - 2.0) < 0.01 and absf((grp["pos"] as Vector3).y - 0.8) < 0.01, "track_group_center averages nearby biters")
	var cands: Array = nat.call(&"track_candidates_biters", PackedInt64Array([1, 2, 3]),
		PackedVector3Array([Vector3(0, 0, 0), Vector3(3, 0, 0), Vector3(80, 0, 0)]), 28.0)
	check(cands.size() == 2, "track_candidates_biters clusters into 2 groups")
	var goal: Dictionary = nat.call(&"track_solve_goal", Vector3(10, 1, 0), Vector3(0, 0, -1), Vector3(10, 1, -2),
		4.0, "behind", Vector3.ZERO, "train", Vector3(10, 1, 0), Vector3.ZERO, 0.0, 0.016)
	check((goal["goal"] as Vector3).is_finite() and absf(float(goal["stiffness"]) - 2.6) < 0.01, "track_solve_goal returns valid behind camera goal")

	print("cinematic_camera_native_test: %d failures" % fails)
	quit(1 if fails > 0 else 0)
