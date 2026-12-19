extends SceneTree
## Deterministic C++ behavior, cap, fadeout & splash checks for AcidGooNative via Immersive Enemies' acid_goo.gd.
##
##   godot --headless --audio-driver Dummy --path client --log-file <abs> -s res://tests/acid_goo_native_test.gd

const NativeLibrary := preload("res://scripts/native_library.gd")
const AddonSources := preload("res://tests/addon_sources.gd")

var fails := 0


class Creatures:
	extends RefCounted

	func ground_height(_x: float, _z: float) -> float:
		return 0.0

	func ground_normal(_x: float, _z: float) -> Vector3:
		return Vector3.UP


class Api:
	extends RefCounted
	var creatures := Creatures.new()


func _initialize() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_exists(&"AcidGooNative"):
		print("acid_goo_native_test: AcidGooNative not loaded, skipped")
		quit(0)
		return
	var goo_path: String = AddonSources.file("immersive-enemies", "scripts/acid_goo.gd")
	if goo_path == "":
		print("acid_goo_native_test: " + AddonSources.skip_note("immersive-enemies"))
		quit(1 if AddonSources.required() else 0)
		return
	var AcidGoo: GDScript = load(goo_path)
	var root := Node3D.new()
	get_root().add_child(root)
	var api := Api.new()
	var nt_a = AcidGoo.new(api, root)
	var nt_b = AcidGoo.new(api, root)
	nt_a.set_native(ClassDB.instantiate(&"AcidGooNative"))
	nt_b.set_native(ClassDB.instantiate(&"AcidGooNative"))
	_fill(nt_a, 40, 100, 6, 30, 20, false)
	_fill(nt_b, 40, 100, 6, 30, 20, false)
	for _f in 20:
		nt_a.step(0.016)
		nt_b.step(0.016)
	var ca: PackedInt32Array = nt_a._n.call("counts")
	var cb: PackedInt32Array = nt_b._n.call("counts")
	var max_d := 0.0
	var finite_ok := true
	var counts_match := true
	for g in 5:
		if ca[g] != cb[g]:
			counts_match = false
		var ba: PackedFloat32Array = nt_a._n.call("buffer", g)
		var bb: PackedFloat32Array = nt_b._n.call("buffer", g)
		if ba.size() < ca[g] * 16 or ba.size() != bb.size():
			finite_ok = false
		for i in ca[g] * 16:
			if not is_finite(ba[i]):
				finite_ok = false
			max_d = maxf(max_d, absf(ba[i] - bb[i]))
	_check(counts_match and ca[0] > 0 and ca[4] == 20, "counts deterministic & populated: %s" % [ca])
	_check(finite_ok and max_d < 1e-5, "buffers finite & deterministic (max diff %s)" % max_d)

	# Ended pool fades out; short rings and mist die after 80 frames.
	for _f in 80:
		nt_a.step(0.016)
	var sz2: PackedInt32Array = nt_a._n.call("sizes")
	_check(sz2[2] == 0 and sz2[3] == 0 and not bool(nt_a._n.call("has_pool", 1)) and sz2[4] == 19,
		"short rings/mist die and ended pool removed: %s" % [sz2])

	# Landing a glob emits drops/ring/mist splash through acid_goo.gd.
	nt_a.clear()
	nt_a._n.call("add_glob", Vector3(0, 1, 0), Vector3(3, 0, 0), 0.2, 0.0, 1.0, 1.0, 1.0, true, 0.5, 0.01, Color(0.3, 0.8, 0.1, 1))
	for _f in 40:
		nt_a.step(0.016)
	var sz: PackedInt32Array = nt_a._n.call("sizes")
	_check(sz[0] == 0 and (sz[1] > 0 or sz[3] > 0 or sz[2] > 0), "a landed glob spawned its splash %s" % [sz])

	# Timing at the caps.
	nt_a.clear()
	_fill(nt_a, 160, 320, 32, 96, 96, true)
	var t_nt := _time(nt_a)
	var cap_sz: PackedInt32Array = nt_a._n.call("sizes")
	print("acid_goo native step at caps: %.3f ms, sizes=%s" % [t_nt, cap_sz])
	_check(cap_sz[0] == 160 and cap_sz[1] == 320 and cap_sz[2] == 32 and cap_sz[3] == 96 and cap_sz[4] == 96,
		"caps honored in native store")

	print("acid_goo_native_test: %d fails" % fails)
	quit(1 if fails > 0 else 0)


func _time(o) -> float:
	for _i in 5:
		o.step(0.016)
	var t0 := Time.get_ticks_usec()
	for _i in 60:
		o.step(0.016)
	return float(Time.get_ticks_usec() - t0) / 60000.0


func _fill(nt, n_g: int, n_d: int, n_r: int, n_m: int, n_p: int, long_lived: bool) -> void:
	var r := RandomNumberGenerator.new()
	r.seed = 11
	var hi := 100000.0 if long_lived else 0.0
	for i in n_g:
		var from := Vector3(r.randf_range(-20, 20), r.randf_range(0.5, 3), r.randf_range(-20, 20))
		var to := Vector3(r.randf_range(-20, 20), 0.0, r.randf_range(-20, 20))
		var dur := 3.0 + (1000.0 if long_lived else 0.0)
		var age := r.randf_range(-0.1, 0.5)
		var arc := r.randf_range(1.0, 3.0)
		var sc := r.randf_range(0.5, 1.6)
		var prim := i % 3 == 0
		var sd := r.randf_range(0.0, TAU)
		var col := Color(r.randf(), r.randf(), r.randf(), r.randf_range(0.6, 1.0))
		nt._n.call("add_glob", from, to, dur, age, arc, sc, 1.0, prim, sd, 1000.0, col)
	for i in n_d:
		var p := Vector3(r.randf_range(-20, 20), r.randf_range(4, 8) + hi, r.randf_range(-20, 20))
		var v := Vector3(r.randf_range(-3, 3), r.randf_range(-2, 6), r.randf_range(-3, 3))
		var s := r.randf_range(0.05, 0.2)
		var life := 2.0 + hi
		var col := Color(r.randf(), r.randf(), r.randf(), r.randf_range(0.6, 1.0))
		nt._n.call("add_drop", p, v, s, life, col, false)
	for i in n_r:
		var p := Vector3(r.randf_range(-20, 20), 0.04, r.randf_range(-20, 20))
		var b: Basis = nt._pool_basis(Vector3.UP, r.randf_range(0, TAU), 1.0, 1.0)
		var s := r.randf_range(0.4, 1.1)
		var life := 0.6 + hi
		var col := Color(r.randf(), r.randf(), r.randf(), 1.0)
		nt._n.call("add_ring", p, b, s, life, col)
	for i in n_m:
		var p := Vector3(r.randf_range(-20, 20), r.randf_range(0, 2), r.randf_range(-20, 20))
		var v := Vector3(r.randf_range(-0.2, 0.2), r.randf_range(0.3, 0.7), r.randf_range(-0.2, 0.2))
		var s := r.randf_range(0.2, 0.8)
		var life := 1.0 + hi
		var col := Color(r.randf(), r.randf(), r.randf(), r.randf_range(0.2, 0.5))
		var yaw := r.randf_range(0, TAU)
		var spin := r.randf_range(-1.2, 1.2)
		nt._n.call("add_mist", p, v, s, life, col, yaw, spin)
	for i in n_p:
		var p := Vector3(r.randf_range(-20, 20), 0.03, r.randf_range(-20, 20))
		var b: Basis = nt._pool_basis(Vector3.UP, r.randf_range(0, TAU), 1.5, 1.2)
		var rad := r.randf_range(0.8, 2.5)
		var sd := r.randf_range(1, 97)
		var pulse := r.randf_range(0.85, 1.25)
		nt._n.call("set_pool", i + 1, p, b, rad, 0.25, 0.5, sd, pulse, 1000.0, 1000.0)
	if not long_lived and n_p > 2:
		nt._n.call("end_pool", 1)


func _check(ok: bool, what: String) -> void:
	if ok:
		print("ok   ", what)
	else:
		print("FAIL ", what)
		fails += 1
