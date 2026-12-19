extends SceneTree
## MoversNative.cargo_dropped (lt-main-trim): robot_items.gd's per-frame "has this robot let its cargo go" check in
## C++ finds the robots the GDScript it replaced (_sim_leg2_dropped, a robot at a time) found, in the same order, on
## random records at clocks before, on and after their leg 2 starts (EXPECTED was taken with both run side by side
## and equal); and the time it takes for 1,500 carrying robots (robot_items.gd's MAX_ITEMS).
##
## Run headless:
##   godot --headless --audio-driver Dummy --path client -s res://tests/robot_cargo_native_test.gd

const MoverRecords := preload("res://scripts/world/mover_records.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

var _fails := 0
var _all_found := PackedInt32Array()
## The robots found over the 60 clocks by the GDScript (robot_items.gd's _sim_leg2_dropped before the port).
const EXPECTED := "9914b45df7a448e7f612265cd4982936"
const EXPECTED_COUNT := 20041


func _check(cond: bool, what: String) -> void:
	print(("ok   " if cond else "FAIL ") + what)
	if not cond:
		_fails += 1


func _records(rng: RandomNumberGenerator, n: int) -> PackedFloat32Array:
	var d := PackedFloat32Array()
	d.resize(n * MoverRecords.FLOATS)
	for s in n:
		var o := s * MoverRecords.FLOATS
		var flags := 0
		if rng.randf() < 0.9:
			flags |= MoverRecords.SIMULATED
		if rng.randf() < 0.8:
			flags |= MoverRecords.CARGO
		if rng.randf() < 0.15:
			flags |= MoverRecords.SIM_NEXT_CARGO
		if rng.randf() < 0.5:
			flags |= MoverRecords.ODD
		d[o + 12] = float(flags)
		var start := rng.randf_range(0.0, 600.0)
		d[o + 8] = start
		var r := rng.randf()
		# Leg 2 after the start, at it, a hair after it (within 1e-4) or before it.
		d[o + 9] = start + rng.randf_range(0.5, 60.0) if r < 0.8 else (start if r < 0.85 else (start + 5e-5 if r < 0.9 else start - 3.0))
	return d


func _initialize() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_exists(&"MoversNative"):
		_check(false, "MoversNative in the native library")
		quit(1)
		return
	var nat: RefCounted = ClassDB.instantiate(&"MoversNative")
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	var n := 2000
	var d := _records(rng, n)
	var slots := PackedInt32Array()
	var live := PackedByteArray()
	for i in 1500:
		var r := rng.randf()
		slots.push_back(-1 if r < 0.02 else (n + 5 if r < 0.03 else rng.randi_range(0, n - 1)))  # (no slot, past the records)
		live.push_back(0 if rng.randf() < 0.2 else 1)
	var cpp_us := 0
	for k in 60:
		var c_even := MoverRecords._f32(rng.randf_range(0.0, 700.0))
		var c_odd := MoverRecords._f32(c_even + rng.randf_range(-2.0, 2.0))
		if k % 10 == 0:  # (a clock right on some robot's leg 2 start)
			c_even = d[slots[k] * MoverRecords.FLOATS + 9] if slots[k] >= 0 and slots[k] < n else c_even
			c_odd = c_even
		var t0 := Time.get_ticks_usec()
		var b: PackedInt32Array = nat.call("cargo_dropped", d, slots, live, c_even, c_odd)
		cpp_us += Time.get_ticks_usec() - t0
		_all_found.append_array(b)
	_check(_all_found.size() == EXPECTED_COUNT and var_to_bytes(_all_found).hex_encode().md5_text() == EXPECTED,
		"60 clocks over 1,500 tracked robots: the GDScript's robots let go, in order (%d found in all)" % _all_found.size())
	var none: PackedInt32Array = nat.call("cargo_dropped", d, PackedInt32Array(), PackedByteArray(), 0.0, 0.0)
	_check(none.is_empty(), "no robots tracked: none let go")
	var short: PackedInt32Array = nat.call("cargo_dropped", PackedFloat32Array(), slots, live, 1000.0, 1000.0)
	_check(short.is_empty(), "no records: none let go")
	print("     C++ %.3f ms a frame (1,500 robots; the GDScript took about 0.27 ms here)" % (cpp_us / 60000.0))
	print("robot_cargo_native_test: %s (%d failures)" % ["PASS" if _fails == 0 else "FAIL", _fails])
	quit(1 if _fails > 0 else 0)
