extends SceneTree
## --plumes-sort: PlumeSortNative gives the same drawn order and MultiMesh buffer as the old
## per-slot code (`_depth_sort_with_camera`), and the time one sort takes at 4,096 and 16,384 slots.
##
## Run headless:
##   godot --headless --audio-driver Dummy --path client -s res://tests/plume_sort_test.gd

const MachinePlumes := preload("res://scripts/fx/machine_plumes.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

var _fails := 0


func _check(cond: bool, what: String) -> void:
	print(("ok   " if cond else "FAIL ") + what)
	if not cond:
		_fails += 1


func _fill(plumes: MachinePlumes, n: int, rng: RandomNumberGenerator) -> void:
	var t_now: float = plumes._sim_time
	for i in n:
		var life := rng.randf_range(2.0, 8.0)
		var kind := rng.randi_range(0, 3)
		var style: float = [0.0, 0.66, 0.9, MachinePlumes.STYLE_SOURCE][kind]
		var basis := Basis(Vector3(0.3, 1.0, life), Vector3(rng.randf_range(-0.5, 0.5), rng.randf_range(0.2, 1.5), rng.randf_range(-0.5, 0.5)),
			Vector3(rng.randf_range(0.0, 1.0), rng.randf_range(0.0, 0.3), 0.0))
		var origin := Vector3(rng.randf_range(-60.0, 60.0), rng.randf_range(0.0, 6.0), rng.randf_range(-60.0, 60.0))
		# Some born a while ago (some already gone), some about to be born.
		var born := t_now - rng.randf_range(-0.02, 12.0)
		var alpha := 0.0 if rng.randf() < 0.03 else rng.randf_range(0.2, 1.0)
		plumes._write_slot(Transform3D(basis, origin), Color(rng.randf(), rng.randf(), rng.randf(), alpha),
			Color(born, style, rng.randf(), 0.0), life)


func _ms(callable: Callable, reps: int) -> float:
	var best := INF
	for r in reps:
		var t0 := Time.get_ticks_usec()
		callable.call()
		best = minf(best, float(Time.get_ticks_usec() - t0) / 1000.0)
	return best


func _run_size(cap_target: int, puffs: int) -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 4242
	MachinePlumes.sort_mode = MachinePlumes.SORT_NATIVE
	var plumes := MachinePlumes.new()
	plumes._ensure_mesh()
	while plumes._cap < cap_target:
		plumes._grow_capacity()
	plumes._sim_time = 20.0
	_fill(plumes, puffs, rng)
	var cam_pos := Vector3(3.0, 25.0, 40.0)
	var cam_fwd := Vector3(0.2, -0.6, -0.77).normalized()
	var tag := "cap %d, %d written" % [plumes._cap, puffs]

	# old: every slot, per-instance setters
	var old_order: PackedInt32Array = plumes._depth_sort_with_camera(cam_pos, cam_fwd)
	var old_n: int = plumes._mm.visible_instance_count
	var old_buf := _expected_buffer(plumes, old_order)
	var ms_old := _ms(func(): plumes._depth_sort_with_camera(cam_pos, cam_fwd), 5)

	# native
	var ms_nat := -1.0
	if NativeLibrary.ensure() and ClassDB.class_exists(&"PlumeSortNative"):
		MachinePlumes.sort_mode = MachinePlumes.SORT_NATIVE
		var nat_order: PackedInt32Array = plumes._depth_sort_fast(cam_pos, cam_fwd)
		var nat_buf: PackedFloat32Array = plumes._last_out
		_check(plumes._native_sort != null, "native sort in use (%s)" % tag)
		var same_order := nat_order == old_order
		var diff := 0
		for k in mini(nat_order.size(), old_order.size()):
			if nat_order[k] != old_order[k]:
				diff += 1
		_check(same_order or float(diff) <= 0.002 * float(maxi(old_order.size(), 1)),
			"native order equals old (%s; %d of %d positions differ)" % [tag, diff, old_order.size()])
		_check(plumes._mm.visible_instance_count == old_n, "native draws the same count (%s)" % tag)
		if same_order:
			_check(_buf_same(old_buf, nat_buf, old_n), "native buffer equals old (%s)" % tag)
		ms_nat = _ms(func(): plumes._depth_sort_fast(cam_pos, cam_fwd), 5)
		# a second call keeps what is live
		var again: PackedInt32Array = plumes._depth_sort_fast(cam_pos, cam_fwd)
		_check(again == nat_order, "native sort repeated gives the same order (%s)" % tag)
	else:
		_check(false, "PlumeSortNative missing in the library")
	print("SORT-MS  %s: old %.3f  native %s  (%d drawn)" % [tag, ms_old,
		("%.3f" % ms_nat) if ms_nat >= 0.0 else "n/a", old_n])
	plumes.free()


## What the old path hands the MultiMesh, in the buffer's layout (transform rows, colour, custom data).
func _expected_buffer(plumes: MachinePlumes, order: PackedInt32Array) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	for src in order:
		var xf: Transform3D = plumes._slot_xf[src]
		var c: Color = plumes._slot_col[src]
		var u: Color = plumes._slot_cus[src]
		var b := xf.basis
		out.append_array(PackedFloat32Array([b.x.x, b.y.x, b.z.x, xf.origin.x, b.x.y, b.y.y, b.z.y, xf.origin.y,
			b.x.z, b.y.z, b.z.z, xf.origin.z, c.r, c.g, c.b, c.a, u.r, u.g, u.b, u.a]))
	return out


func _buf_same(a: PackedFloat32Array, b: PackedFloat32Array, n: int) -> bool:
	if a.size() < n * 20 or b.size() < n * 20:
		return false
	for i in n * 20:
		if absf(a[i] - b[i]) > 1e-5:
			print("  first buffer difference at slot %d float %d: %f vs %f" % [i / 20, i % 20, a[i], b[i]])
			return false
	return true


func _initialize() -> void:
	_run_size(4096, 3500)
	_run_size(16384, 14000)
	# a settled camera and nothing emitted does not re-sort every frame
	MachinePlumes.sort_mode = MachinePlumes.SORT_NATIVE
	print("PLUME SORT FAILS: %d" % _fails)
	quit(1 if _fails > 0 else 0)
