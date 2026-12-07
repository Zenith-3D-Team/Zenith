extends SceneTree
## Belt simulation rules ported from docs/BELT-SIM-FIXES.md and verified across both GDScript & C++ twins:
## - read_age (mode 1 flowing lines, mode 2 standing head + flowing tail, stale drop)
## - belt_off (circuit-disabled belt holds upstream line at exit, re-enabled lets items flow on)
##
##   godot --headless --path client -s res://tests/belt_fixes_test.gd     (exit 1 on failure)

const BeltSim := preload("res://scripts/world/belt_sim.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

var fails := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _at(sim: Object) -> Dictionary:
	var st: Array = sim.items_state()
	var d := {}
	for i in (st[0] as PackedInt64Array).size():
		d[int(st[0][i])] = [int(st[1][i]), int(st[2][i])]
	return d


func _sims() -> Array:
	var out: Array = [["BeltSim.gd", func() -> Object: return BeltSim.new()]]
	if ClassDB.class_exists("BeltSimNative"):
		out.append(["BeltSimNative", func() -> Object: return ClassDB.instantiate("BeltSimNative")])
	return out


func _initialize() -> void:
	NativeLibrary.ensure()
	var sims := _sims()
	for pair: Array in sims:
		var name: String = pair[0]
		var ctor: Callable = pair[1]
		_read_age(name, ctor)
		_read_age_mode2(name, ctor)
		_belt_off(name, ctor)
	print("belt_fixes_test (%d twins): FAILS: %d" % [sims.size(), fails])
	quit(1 if fails > 0 else 0)


## One straight lane (key 9, step 8) with two items flowing; a read of tick 102 reaches it at 104.
func _lane(ctor: Callable) -> Object:
	var sim: Object = ctor.call()
	sim.edge_mode = BeltSim.EDGE_STOP
	sim.set_lane(9, BeltSim.STRAIGHT, 256, 8, Vector2i(0, 0), Vector2i(128, 0), Vector2i(256, 0), 0, 0)
	sim.load_lane(9, 100, PackedInt64Array([1, 1, 136, 1, 2, 1, 200, 1]))
	sim.step_to(100)
	sim.step_to(104)
	return sim


func _read_age(name: String, ctor: Callable) -> void:
	# The game's items at 102: where the simulation has them at 104, 16 further back.
	var late := PackedInt64Array([1, 1, 120, 1, 2, 1, 184, 1])
	var on: Object = _lane(ctor)
	on.load_lane(9, 102, late)
	on.step_to(104)
	var a := _at(on)
	check(a[1] == [9, 104] and a[2] == [9, 168], "%s: late read of flowing lane moved on to sim tick: %s" % [name, a])
	check(on.n_aged == 2, "%s: two items aged: %d" % [name, on.n_aged])
	var off: Object = _lane(ctor)
	off.read_age = false
	off.load_lane(9, 102, late)
	off.step_to(104)
	var b := _at(off)
	check(b[1] == [9, 120] and b[2] == [9, 184], "%s: read_age off: applied as listed: %s" % [name, b])
	# A read older than the lane's newest applied one is dropped.
	var d: Object = _lane(ctor)
	d.load_lane(9, 103, PackedInt64Array([1, 1, 112, 1, 2, 1, 176, 1]))
	d.step_to(104)
	d.load_lane(9, 101, PackedInt64Array([1, 1, 130, 1]))
	d.step_to(105)
	check(d.n_stale_dropped == 1 and _at(d)[2] == [9, 160], "%s: older read dropped: %s drops %d" % [name, _at(d), d.n_stale_dropped])


## Mode-2 (standing head, flowing tail) extension from docs/BELT-SIM-VERIFY.md §6.1: standing head stays at 0/64,
## flowing item behind it is aged without pulling back or overlapping the standing block.
func _read_age_mode2(name: String, ctor: Callable) -> void:
	var sim: Object = ctor.call()
	sim.edge_mode = BeltSim.EDGE_STOP
	sim.set_lane(9, BeltSim.STRAIGHT, 256, 8, Vector2i(0, 0), Vector2i(128, 0), Vector2i(256, 0), 0, 0)
	sim.load_lane(9, 100, PackedInt64Array([1, 1, 0, 1, 2, 1, 64, 1, 3, 1, 250, 1]))
	sim.step_to(100)
	sim.step_to(110)
	# Game state at 110 has 1@0, 2@64, 3@170; read as of 105 has 3@210.
	sim.load_lane(9, 105, PackedInt64Array([1, 1, 0, 1, 2, 1, 64, 1, 3, 1, 210, 1]))
	sim.step_to(110)
	var a := _at(sim)
	check(a[1] == [9, 0] and a[2] == [9, 64] and a[3] == [9, 170],
		"%s: mode 2 late read preserves standing head and ages flowing tail to 170: %s" % [name, a])
	check(sim.n_aged == 1, "%s: mode 2 aged only flowing tail item (1, not 3): %d" % [name, sim.n_aged])
	# Also verify clamp at min_floor = 128 when a late read's flowing item would overshoot past 64+64=128.
	var clamp_sim: Object = ctor.call()
	clamp_sim.edge_mode = BeltSim.EDGE_STOP
	clamp_sim.set_lane(9, BeltSim.STRAIGHT, 256, 8, Vector2i(0, 0), Vector2i(128, 0), Vector2i(256, 0), 0, 0)
	clamp_sim.load_lane(9, 100, PackedInt64Array([1, 1, 0, 1, 2, 1, 64, 1, 3, 1, 250, 1]))
	clamp_sim.step_to(100)
	clamp_sim.step_to(110)
	clamp_sim.load_lane(9, 104, PackedInt64Array([1, 1, 0, 1, 2, 1, 64, 1, 3, 1, 150, 1]))
	clamp_sim.step_to(110)
	var c := _at(clamp_sim)
	check(c[3][0] == 9 and c[3][1] == 128, "%s: mode 2 aged flowing item clamps cleanly at 128 behind 64: %s" % [name, c])


## B6: a belt switched off by the circuit network (set_off, at the update's tick) holds the items of the lane before it
## at its end; switched on again they go on into it.
func _belt_off(name: String, ctor: Callable) -> void:
	var sim: Object = ctor.call()
	sim.edge_mode = BeltSim.EDGE_STOP
	# Lane 9 (unit 1) leads into lane 17 (unit 2).
	sim.set_lane(9, BeltSim.STRAIGHT, 256, 8, Vector2i(0, 0), Vector2i(128, 0), Vector2i(256, 0), 0, 17)
	sim.set_lane(17, BeltSim.STRAIGHT, 256, 8, Vector2i(-256, 0), Vector2i(-128, 0), Vector2i(0, 0), 0, 0)
	sim.load_lane(9, 100, PackedInt64Array([1, 1, 100, 1]))
	sim.step_to(100)
	sim.set_off(2, true, 104)
	sim.step_to(130)
	var a := _at(sim)
	check(a[1][0] == 9 and a[1][1] <= 8, "%s: belt_off holds upstream item at exit: %s" % [name, a])
	sim.set_off(2, false, 140)
	sim.step_to(170)
	a = _at(sim)
	check(a[1][0] == 17, "%s: belt_off lets item flow on once enabled: %s" % [name, a])
