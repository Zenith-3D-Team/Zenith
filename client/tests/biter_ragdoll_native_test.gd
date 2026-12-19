extends SceneTree
## Deterministic C++ behavior & speed checks for BiterRagdollNative through the Immersive Enemies add-on.
## Run: godot --headless --audio-driver Dummy --path client --log-file <abs> --script res://tests/biter_ragdoll_native_test.gd

const NativeLibrary := preload("res://scripts/native_library.gd")
const AddonSources := preload("res://tests/addon_sources.gd")

var Ragdoll: GDScript

const BODIES := 32
const STEPS := 240
const TOL := 1e-5

var passes := 0
var fails := 0


func check(cond: bool, msg: String) -> void:
	if cond:
		passes += 1
	else:
		fails += 1
		print("FAIL: %s" % msg)


func _initialize() -> void:
	print("--- Running biter_ragdoll_native_test ---")
	if not NativeLibrary.ensure() or not ClassDB.class_exists("BiterRagdollNative"):
		print("biter_ragdoll_native_test: BiterRagdollNative not built, skipped")
		quit(0)
		return
	var ragdoll_path: String = AddonSources.file("immersive-enemies", "scripts/biter_ragdoll.gd")
	if ragdoll_path == "":
		print("biter_ragdoll_native_test: " + AddonSources.skip_note("immersive-enemies"))
		quit(1 if AddonSources.required() else 0)
		return
	var src := FileAccess.get_file_as_string(ragdoll_path)
	Ragdoll = GDScript.new()
	Ragdoll.source_code = src
	check(Ragdoll.reload() == OK, "add-on script compiles")
	_test_limbs()
	_test_separate()
	print("biter_ragdoll_native_test: %d passed, %d failed" % [passes, fails])
	quit(1 if fails > 0 else 0)


func _body(rng: RandomNumberGenerator, limb_count: int) -> Dictionary:
	var b := {"limb_count": limb_count}
	for k in ["swing", "swing_v", "lift", "lift_v", "knee", "knee_v", "twists", "twists_v"]:
		var a := PackedFloat32Array()
		a.resize(limb_count)
		for i in limb_count:
			a[i] = rng.randf_range(-0.4, 0.4) * (6.0 if k.ends_with("_v") else 1.0)
		b[k] = a
	var sev := PackedByteArray()
	sev.resize(limb_count)
	for i in limb_count:
		sev[i] = 1 if rng.randf() < 0.15 else 0
		if sev[i] != 0:
			b["twists"][i] = 100.0
	b["severed"] = sev
	var limbs := PackedVector3Array()
	limbs.resize(limb_count)
	for i in limb_count:
		limbs[i] = Vector3(b["swing"][i], b["lift"][i], b["knee"][i])
	b["limbs"] = limbs
	return b


func _copy_body(b: Dictionary) -> Dictionary:
	return b.duplicate(true)


func _test_limbs() -> void:
	var nat_a: Object = ClassDB.instantiate("BiterRagdollNative")
	var nat_b: Object = ClassDB.instantiate("BiterRagdollNative")
	var rng := RandomNumberGenerator.new()
	rng.seed = 1234
	var r_root := Node3D.new()
	get_root().add_child(r_root)
	var ra = Ragdoll.new(null, r_root)
	var rb = Ragdoll.new(null, r_root)
	ra.set_native(nat_a)
	rb.set_native(nat_b)
	var bodies_a: Array = []
	var bodies_b: Array = []
	var inputs: Array = []
	for n in BODIES:
		var b := _body(rng, 6 if n % 2 == 0 else 12)
		bodies_a.append(_copy_body(b))
		bodies_b.append(_copy_body(b))
	for s in STEPS:
		var q := Quaternion(Vector3(rng.randf_range(-1, 1), rng.randf_range(-1, 1), rng.randf_range(-1, 1)).normalized(), rng.randf_range(0.0, 3.0))
		inputs.append([
			Vector3(rng.randf_range(-8, 8), rng.randf_range(-8, 8), rng.randf_range(-8, 8)),
			Vector3(rng.randf_range(-6, 6), rng.randf_range(-6, 6), rng.randf_range(-6, 6)),
			q,
			Vector3(rng.randf_range(-0.3, 0.3), 1.0, rng.randf_range(-0.3, 0.3)).normalized(),
			rng.randf() < 0.5,
			rng.randf_range(0.0, 6.0) if rng.randf() < 0.2 else 0.0,
		])
	var dt := 1.0 / 60.0
	var t0 := Time.get_ticks_usec()
	for s in STEPS:
		var inp: Array = inputs[s]
		for b in bodies_a:
			ra._step_limbs(b, dt, inp[0], inp[1], inp[2], inp[3], inp[4], inp[5])
	var t_native := Time.get_ticks_usec() - t0
	for s in STEPS:
		var inp: Array = inputs[s]
		for b in bodies_b:
			rb._step_limbs(b, dt, inp[0], inp[1], inp[2], inp[3], inp[4], inp[5])
	var max_d := 0.0
	var bounded := true
	var severed_ok := true
	for n in BODIES:
		var al: PackedVector3Array = bodies_a[n]["limbs"]
		var bl: PackedVector3Array = bodies_b[n]["limbs"]
		var at: PackedFloat32Array = bodies_a[n]["twists"]
		var bt: PackedFloat32Array = bodies_b[n]["twists"]
		var sev: PackedByteArray = bodies_a[n]["severed"]
		check(al.size() == bl.size() and at.size() == bt.size(), "sizes body %d" % n)
		for i in al.size():
			max_d = maxf(max_d, (al[i] - bl[i]).length())
			max_d = maxf(max_d, absf(at[i] - bt[i]))
			if not al[i].is_finite() or absf(al[i].x) > 2.31 or absf(al[i].y) > 2.01 or absf(al[i].z) > 2.11:
				bounded = false
			if sev[i] != 0 and not is_equal_approx(at[i], 100.0):
				severed_ok = false
			elif sev[i] == 0 and absf(at[i]) > 1.81:
				bounded = false
	print("limbs native: %d bodies x %d steps, determinism diff %.6f, %.2f ms" % [BODIES, STEPS, max_d, t_native / 1000.0])
	check(max_d < TOL and bounded and severed_ok, "limb springs deterministic, bounded, and preserve severed sentinel")
	ra.dispose()
	rb.dispose()
	r_root.free()


func _test_separate() -> void:
	var nat: Object = ClassDB.instantiate("BiterRagdollNative")
	var rng := RandomNumberGenerator.new()
	rng.seed = 99
	var r_root := Node3D.new()
	get_root().add_child(r_root)
	var rb = Ragdoll.new(null, r_root)
	rb.set_native(nat)
	var b_bodies: Array = []
	for n in BODIES:
		b_bodies.append({
			"pos": Vector3(rng.randf_range(0, 3), rng.randf_range(0, 1), rng.randf_range(0, 3)),
			"vel": Vector3.ZERO,
			"radius": 0.9,
		})
	rb._active = b_bodies
	var initial_overlaps := 0
	for i in BODIES:
		for j in range(i + 1, BODIES):
			var d2: float = Vector2((b_bodies[i]["pos"] as Vector3).x - (b_bodies[j]["pos"] as Vector3).x,
				(b_bodies[i]["pos"] as Vector3).z - (b_bodies[j]["pos"] as Vector3).z).length_squared()
			if d2 < 1.8 * 1.8:
				initial_overlaps += 1
	var dt := 1.0 / 60.0
	var t0 := Time.get_ticks_usec()
	for s in 60:
		rb._separate_native(nat, BODIES, dt)
	var t_native := Time.get_ticks_usec() - t0
	var final_overlaps := 0
	var all_finite := true
	for n in BODIES:
		var p: Vector3 = b_bodies[n]["pos"]
		var v: Vector3 = b_bodies[n]["vel"]
		if not p.is_finite() or not v.is_finite():
			all_finite = false
		for j in range(n + 1, BODIES):
			var p2: Vector3 = b_bodies[j]["pos"]
			if Vector2(p.x - p2.x, p.z - p2.z).length_squared() < 1.8 * 1.8:
				final_overlaps += 1
	print("separate native: %d bodies x 60 steps, overlaps %d -> %d, %.2f ms" % [BODIES, initial_overlaps, final_overlaps, t_native / 1000.0])
	check(all_finite and final_overlaps < initial_overlaps, "separation finite and reduces overlap (%d -> %d)" % [initial_overlaps, final_overlaps])
	rb.dispose()
	r_root.free()
