extends SceneTree
## Invariants, shims, golden checks, and speed of InserterArmsNative (native/belt_sim/src/inserter_arms_native.cpp):
## all 4 draw modes (sprite, rig, model, basic) plus _draw_rig_arm / _draw_model_arm shims, verified for counts,
## finite transforms, wrist/grip positions, color invariants, and native batch+fill timings.
## Run: godot --headless --audio-driver Dummy --path client --log-file <abs> --script res://tests/inserter_arms_native_test.gd
## Needs the built native library (client/native/bin); skipped, with a note, without it.

const Arms := preload("res://scripts/world/inserter_arms.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const ModelRig := preload("res://scripts/world/model_rig.gd")

const N := 2000
const TOL := 2e-4

var passes := 0
var fails := 0


func check(cond: bool, msg: String) -> void:
	if cond:
		passes += 1
	else:
		fails += 1
		print("FAIL: %s" % msg)


func _initialize() -> void:
	print("--- Running inserter_arms_native_test ---")
	if not NativeLibrary.ensure() or not ClassDB.class_exists("InserterArmsNative"):
		print("inserter_arms_native_test: InserterArmsNative not built, skipped")
		quit(0)
		return
	for grip in [true, false]:
		Arms.held_grip = grip
		print("held_grip=%s" % grip)
		_test_sprite()
		_test_model()
		_test_basic()
		_test_rig()
	Arms.held_grip = true
	print("inserter_arms_native_test: %d passed, %d failed" % [passes, fails])
	quit(0 if fails == 0 else 1)


func _mm(colors := false) -> MultiMesh:
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = colors
	mm.mesh = BoxMesh.new()
	mm.instance_count = 16
	return mm


func _mmis(count: int, colors := false) -> Array:
	var out: Array = []
	for i in count:
		var mmi := MultiMeshInstance3D.new()
		mmi.multimesh = _mm(colors)
		out.append(mmi)
	return out


func _arm_list(seed_value: int, reach_max: float) -> Array:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value
	var out: Array = []
	for i in N:
		var arm := Arms.Arm.new()
		arm.proto_name = "inserter"
		arm.base = Vector2(rng.randf_range(-200.0, 200.0), rng.randf_range(-200.0, 200.0))
		arm.angle = rng.randf_range(-PI, PI)
		arm.reach = rng.randf_range(0.2, reach_max)
		arm.item_id = rng.randi_range(0, 1)
		arm.close = rng.randf()
		arm.card_lift = rng.randf_range(0.0, 0.3)
		arm.color = Color(rng.randf(), rng.randf(), rng.randf())
		arm.placed = Transform3D(Basis(Vector3.UP, rng.randf_range(-3.0, 3.0)), Vector3(arm.base.x, 0.0, arm.base.y))
		out.append(arm)
	return out


func _check_finite_xforms(label: String, mms: Array, stride: int) -> void:
	for p in mms.size():
		var mm: MultiMesh = mms[p]
		var cnt := mm.visible_instance_count
		var buf: PackedFloat32Array = mm.buffer
		if buf.size() < cnt * stride:
			check(false, "%s piece %d buffer too small (%d < %d)" % [label, p, buf.size(), cnt * stride])
			return
		for i in cnt:
			var o := i * stride
			for j in stride:
				if not is_finite(buf[o + j]):
					check(false, "%s piece %d instance %d non-finite float" % [label, p, i])
					return
			var xf := Arms._buf_xf(buf, o)
			if xf.basis.x.length() < 1e-4 or xf.basis.y.length() < 1e-4 or xf.basis.z.length() < 1e-4:
				check(false, "%s piece %d instance %d degenerate basis" % [label, p, i])
				return
	check(true, "%s: all piece buffers finite and non-degenerate" % label)


func _native_run(arms: Arms, mode: int, key: String, list: Array) -> int:
	for b: Arms.NBatch in (arms._nb[mode] as Dictionary).values():
		b.inp.clear()
		b.slots.clear()
		b.arms.clear()
	var t0 := Time.get_ticks_usec()
	for i in list.size():
		arms._nb_add(mode, key, list[i], i)
	arms._ord_arms.clear()
	arms._ord_arms.resize(list.size())
	arms._ord_wrist.resize(list.size())
	arms._ord_grip.resize(list.size())
	arms._ord_gripped.resize(list.size())
	arms._native_batches()
	arms._native_fill()
	return Time.get_ticks_usec() - t0


func _check_wrists(label: String, arms: Arms, mode: int, key: String, list: Array, expect_y: float, check_grip := false) -> void:
	var r: Array = arms._nres[3] if mode == 3 else (arms._nres[mode] as Dictionary)[key]
	var wr: PackedFloat32Array = r[2]
	var gr: PackedFloat32Array = r[3]
	var gripped := bool(r[4])
	var worst := 0.0
	for i in list.size():
		var a: Arms.Arm = list[i]
		var dir := Vector2(cos(a.angle), sin(a.angle)) * a.reach
		var target := Vector3(a.base.x + dir.x, expect_y, a.base.y + dir.y)
		var arr := gr if (check_grip and gripped) else wr
		var got := Vector3(arr[i * 3], arr[i * 3 + 1], arr[i * 3 + 2])
		worst = maxf(worst, got.distance_to(target))
	check(worst < TOL, "%s: wrists/grips match target (max err %.6f)" % [label, worst])


func _new_arms() -> Arms:
	var arms := Arms.new()
	arms._native = ClassDB.instantiate("InserterArmsNative")
	return arms


func _test_sprite() -> void:
	var arms := _new_arms()
	var pictures := {"widths": [0.55, 0.3, 0.34]}
	var list := _arm_list(1, 1.4)
	var held_n := 0
	for a: Arms.Arm in list:
		a.mode_cards = pictures
		if a.item_id > 0:
			held_n += 1
	var nat := _mmis(3)
	arms._sprite_mmis["inserter"] = nat
	var t_new := _native_run(arms, 0, "inserter", list)
	var mms := [nat[0].multimesh as MultiMesh, nat[1].multimesh as MultiMesh, nat[2].multimesh as MultiMesh]
	check(mms[0].visible_instance_count == N and mms[1].visible_instance_count == N - held_n and mms[2].visible_instance_count == held_n,
		"sprite arms counts (%d, %d, %d)" % [mms[0].visible_instance_count, mms[1].visible_instance_count, mms[2].visible_instance_count])
	_check_finite_xforms("sprite arms", mms, 12)
	_check_wrists("sprite arms", arms, 0, "inserter", list, arms._grip_height(), true)
	print("sprite arms: native %.2f ms (%d arms), first value %s" % [t_new / 1000.0, N, mms[0].buffer.slice(0, 4)])


func _test_model() -> void:
	var arms := _new_arms()
	var list := _arm_list(2, 1.4)
	var held_n := 0
	for a: Arms.Arm in list:
		if a.item_id > 0:
			held_n += 1
	for fam in ["inserter", "long-handed-inserter"]:
		for a: Arms.Arm in list:
			a.proto_name = fam
		var nat := _mmis(3)
		arms._model_parts[fam] = nat
		var t_new := _native_run(arms, 2, fam, list)
		var mms := [nat[0].multimesh as MultiMesh, nat[1].multimesh as MultiMesh, nat[2].multimesh as MultiMesh]
		check(mms[0].visible_instance_count == N and mms[1].visible_instance_count == N - held_n and mms[2].visible_instance_count == held_n,
			"model arms (%s) counts (%d, %d, %d)" % [fam, mms[0].visible_instance_count, mms[1].visible_instance_count, mms[2].visible_instance_count])
		_check_finite_xforms("model arms (%s)" % fam, mms, 12)
		_check_wrists("model arms (%s)" % fam, arms, 2, fam, list, arms._grip_height() if Arms.held_grip else Arms.HAND_HEIGHT, true)
		# Verify _draw_model_arm shim matches native batch output for first 20 arms.
		var shim_worst := 0.0
		for i in 20:
			var sl := [[], [], []]
			var w := arms._draw_model_arm(list[i], sl)
			shim_worst = maxf(shim_worst, w.distance_to(arms._ord_wrist[i]))
			check(arms._gripped == Arms.held_grip, "model shim _gripped matches")
			if not sl[0].is_empty():
				var batch_xf := Arms._buf_xf(mms[0].buffer, i * 12)
				shim_worst = maxf(shim_worst, (sl[0][0] as Transform3D).origin.distance_to(batch_xf.origin))
		check(shim_worst < TOL, "model arms (%s) shim matches batch (%.6f)" % [fam, shim_worst])
		print("model arms (%s): native %.2f ms (%d arms), first value %s" % [fam, t_new / 1000.0, N, mms[0].buffer.slice(0, 4)])


func _test_basic() -> void:
	var arms := _new_arms()
	var list := _arm_list(3, 1.4)
	var nat := _mmis(6, true)
	arms._parts.clear()
	for m in nat:
		arms._parts.append(m)
	var t_new := _native_run(arms, 3, "basic", list)
	var mms: Array = []
	for p in 6:
		mms.append((nat[p] as MultiMeshInstance3D).multimesh)
		var want := N * 2 if p == Arms.Part.FINGERS else N
		check((mms[p] as MultiMesh).visible_instance_count == want, "basic part %d count %d == %d" % [p, (mms[p] as MultiMesh).visible_instance_count, want])
	_check_finite_xforms("basic arms", mms, 16)
	_check_wrists("basic arms", arms, 3, "basic", list, Arms.HAND_HEIGHT, false)
	# Color invariants: turntable = color * 0.8, upper = color * 0.9, forearm = STEEL, shoulder/fingers = DARK_STEEL.
	var col_err := 0.0
	var b0: PackedFloat32Array = (mms[0] as MultiMesh).buffer
	var b3: PackedFloat32Array = (mms[3] as MultiMesh).buffer
	for i in 20:
		var c: Color = (list[i] as Arms.Arm).color
		col_err = maxf(col_err, absf(b0[i * 16 + 12] - c.r * 0.8))
		col_err = maxf(col_err, absf(b3[i * 16 + 12] - Arms.STEEL.r))
	check(col_err < TOL, "basic arms color invariants match (err %.6f)" % col_err)
	print("basic arms: native %.2f ms (%d arms), first value %s" % [t_new / 1000.0, N, (mms[0] as MultiMesh).buffer.slice(0, 4)])


func _rig() -> Dictionary:
	return {"hinge": Vector3(1, 0, 0), "pivot": Vector3(0, 0.3, 0), "shoulder": Vector3(0.05, 0.42, 0.0),
		"elbow": Vector3(0.0, 0.55, -0.55), "grip": Vector3(0.02, 0.4, -1.1), "lengths": [0.56, 0.58],
		"heads": [Vector3(0, 0.3, 0), null, null, Vector3(0.05, 0.4, -1.0), Vector3(-0.05, 0.4, -1.0)],
		"axes": [null, null, null, Vector3(0, 1, 0), Vector3(0, 1, 0)],
		"angles": [null, null, null, 0.5, -0.5], "grip_angles": [null, null, null, 0.3, -0.3]}


func _test_rig() -> void:
	var arms := _new_arms()
	var list := _arm_list(4, 1.9)  # past the rig's reach: stretched
	var rig := _rig()
	for a: Arms.Arm in list:
		a.mode_rig = rig
	var nat := _mmis(5)
	arms._rigs["inserter"] = {"mmis": nat}
	var t_new := _native_run(arms, 1, "inserter", list)
	var mms: Array = []
	for p in 5:
		mms.append((nat[p] as MultiMeshInstance3D).multimesh)
		check((mms[p] as MultiMesh).visible_instance_count == N, "rig part %d count == %d" % [p, N])
	_check_finite_xforms("rig arms", mms, 12)
	_check_wrists("rig arms", arms, 1, "inserter", list, arms._grip_height() if Arms.held_grip else arms._grip_height() + Arms.ITEM_DROP, true)
	var r_batch: Array = (arms._nres[1] as Dictionary)["inserter"]
	check(float(r_batch[5]) > 1.0, "rig arms stretched when reach exceeds rest length (%.3f)" % float(r_batch[5]))
	# Verify _draw_rig_arm shim matches native batch output for first 20 arms.
	var shim_worst := 0.0
	for i in 20:
		var sl := [[], [], [], [], []]
		var w := arms._draw_rig_arm(list[i], rig, sl)
		shim_worst = maxf(shim_worst, w.distance_to(arms._ord_wrist[i]))
		check(arms._gripped == Arms.held_grip, "rig shim _gripped matches")
		var batch_xf := Arms._buf_xf((mms[1] as MultiMesh).buffer, i * 12)
		shim_worst = maxf(shim_worst, (sl[1][0] as Transform3D).origin.distance_to(batch_xf.origin))
	check(shim_worst < TOL, "rig arms shim matches batch (%.6f)" % shim_worst)
	print("rig arms: native %.2f ms (%d arms), first value %s" % [t_new / 1000.0, N, (mms[0] as MultiMesh).buffer.slice(0, 4)])
