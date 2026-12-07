extends SceneTree
## split-stall: an item at a splitter's input crosses on the game's tick, not at the next read.
##
## A quiet splitter (nothing else on its belts): an item runs up its input; the bridge's crossing hint
## (`bs.sx`) says the item stood at the input's front at tick T (the game hadn't moved it across yet),
## so the simulation holds it there until T. At T + 1 the game moves it across; with both outputs
## empty and still, the input's line went to sleep while held and nothing woke it until the next read
## of the splitter (the owner's "stuck for a second until the next check"). Same for an `sh` hold
## (hold_inputs) with no read after it: the hold's 16 ticks, then across at once.
## Both twins (GDScript belt_sim.gd and C++ BeltSimNative), the old way under --belt-sim-split-wake-held=off.
##
## Run headless:
##   godot --headless --audio-driver Dummy --path client --log-file <abs>/godot.log -s res://tests/belt_split_stall_test.gd

const BeltSim := preload("res://scripts/world/belt_sim.gd")
const BeltItems := preload("res://scripts/world/belt_items.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

const ITEM := 700
const WAIT_MAX := 2

var fails := 0
var checks := 0


func check(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		fails += 1
		printerr("FAIL: ", what)


func _make_sims(wake_held: bool) -> Array:
	BeltSim.splitter_fix = true
	BeltSim.split_wake_held = wake_held
	var gd := BeltSim.new()
	gd.edge_mode = BeltSim.EDGE_STOP
	var out: Array = [gd]
	if ClassDB.class_exists("BeltSimNative"):
		var nat: RefCounted = ClassDB.instantiate("BeltSimNative")
		nat.edge_mode = BeltSim.EDGE_STOP
		nat.set("splitter_fix", true)
		nat.set("split_hints", true)
		nat.set("split_wake_held", wake_held)
		out.append(nat)
	return out


# Splitter unit 10: half 0 side 0 (in 81, out 85), half 1 side 0 (in 83, out 87); feeder 97 -> 81;
# outputs 85 -> 105, 87 -> 107 (long, empty).
func _setup(sim: RefCounted) -> void:
	sim.step_to(0)
	sim.set_lane(97, BeltSim.STRAIGHT, 256, 8, Vector2i(256, 256), Vector2i(384, 256), Vector2i(512, 256), 0, 81)
	sim.set_lane(81, BeltSim.SPLIT_IN, 128, 8, Vector2i(128, 256), Vector2i(192, 256), Vector2i(256, 256), 0, 0)
	sim.set_lane(83, BeltSim.SPLIT_IN, 128, 8, Vector2i(128, 512), Vector2i(192, 512), Vector2i(256, 512), 0, 0)
	sim.set_lane(85, BeltSim.SPLIT_OUT, 128, 8, Vector2i(0, 256), Vector2i(64, 256), Vector2i(128, 256), 0, 105)
	sim.set_lane(87, BeltSim.SPLIT_OUT, 128, 8, Vector2i(0, 512), Vector2i(64, 512), Vector2i(128, 512), 0, 107)
	sim.set_lane(105, BeltSim.STRAIGHT, 2048, 8, Vector2i(-2048, 256), Vector2i(-1024, 256), Vector2i(0, 256), 0, 0)
	sim.set_lane(107, BeltSim.STRAIGHT, 2048, 8, Vector2i(-2048, 512), Vector2i(-1024, 512), Vector2i(0, 512), 0, 0)
	sim.load_lane(97, 1, PackedInt64Array([ITEM, 1, 200, 1]))


func _lane_of(sim: RefCounted, uid: int) -> int:
	var st: Array = sim.items_state()
	var j := (st[0] as PackedInt64Array).find(uid)
	return int(st[1][j]) if j >= 0 else -1


## The tick the item first stands on an output (85 or 87), stepping one tick at a time to `last`;
## `before` runs on each tick first (hints, holds); -1 if never.
func _cross_tick(sim: RefCounted, first: int, last: int, before: Callable) -> int:
	for t in range(first, last + 1):
		before.call(sim, t)
		sim.step_to(t)
		var ln := _lane_of(sim, ITEM)
		if ln == 85 or ln == 87:
			return t
	return -1


## The tick the item reaches its input's end with nothing holding it (the free crossing).
func _free_cross(wake_held: bool) -> Array:
	var r: Array = []
	for sim: RefCounted in _make_sims(wake_held):
		_setup(sim)
		var none := func(_s: RefCounted, _t: int) -> void:
			pass
		r.append(_cross_tick(sim, 2, 200, none))
	return r


func _test_hint_hold(wake_held: bool) -> void:
	var free: Array = _free_cross(wake_held)
	check(int(free[0]) > 0, "free crossing happens (gd %d)" % int(free[0]))
	if free.size() > 1:
		check(free[0] == free[1], "free crossing parity (gd %d, native %d)" % [int(free[0]), int(free[1])])
	# The game held it 30 ticks past where the client would cross (its hint at T says it is still at the input's front).
	var hold_t := int(free[0]) + 30
	var sims := _make_sims(wake_held)
	var got: Array = []
	for sim: RefCounted in sims:
		_setup(sim)
		var hint := func(s: RefCounted, t: int) -> void:
			if t == 3:
				s.add_split_hint(10, 0, hold_t, 0, 0, ITEM, 0)
		got.append(_cross_tick(sim, 2, hold_t + 400, hint))
	var names := ["gd", "native"]
	for k in got.size():
		var c := int(got[k])
		if wake_held:
			check(c > hold_t and c <= hold_t + WAIT_MAX,
				"%s hint hold: crossed at %d, the game's tick %d (+%d at most)" % [names[k], c, hold_t + 1, WAIT_MAX - 1])
		else:
			check(c < 0 or c > hold_t + WAIT_MAX,
				"%s hint hold old way: still stalled past %d (crossed %d)" % [names[k], hold_t + WAIT_MAX, c])
	if got.size() > 1:
		check(got[0] == got[1], "hint hold parity (gd %d, native %d, wake_held %s)" % [int(got[0]), int(got[1]), wake_held])


func _test_sh_hold(wake_held: bool) -> void:
	var free: Array = _free_cross(wake_held)
	# The bridge's check found the input as its last read left it (item standing short of the end) at a
	# tick just before the item gets there: held until the next read or 16 ticks.
	var hold_at := int(free[0]) - 2
	var sims := _make_sims(wake_held)
	var got: Array = []
	for sim: RefCounted in sims:
		_setup(sim)
		var sh := func(s: RefCounted, t: int) -> void:
			if t == hold_at:
				s.hold_input(81, hold_at, PackedInt64Array([ITEM, 1, 16, 1]))
		got.append(_cross_tick(sim, 2, hold_at + 400, sh))
	var names := ["gd", "native"]
	for k in got.size():
		var c := int(got[k])
		check(c > 0 and c <= hold_at + 16 + WAIT_MAX,
			"%s sh hold: crossed at %d, by the hold's end %d (wake_held %s)" % [names[k], c, hold_at + 16, wake_held])
	if got.size() > 1:
		check(got[0] == got[1], "sh hold parity (gd %d, native %d)" % [int(got[0]), int(got[1])])


func _test_flag() -> void:
	BeltItems.read_flags(PackedStringArray(["--belt-sim-split-wake-held=off"]))
	check(not BeltSim.split_wake_held, "--belt-sim-split-wake-held=off sets BeltSim.split_wake_held=false")
	BeltItems.read_flags(PackedStringArray(["--belt-sim-split-wake-held=on"]))
	check(BeltSim.split_wake_held, "--belt-sim-split-wake-held=on sets it back")


func _initialize() -> void:
	NativeLibrary.ensure()
	var was_fix := BeltSim.splitter_fix
	var was_wh := BeltSim.split_wake_held
	for wh: bool in [true, false]:
		_test_hint_hold(wh)
		_test_sh_hold(wh)
	_test_flag()
	BeltSim.splitter_fix = was_fix
	BeltSim.split_wake_held = was_wh
	print("belt_split_stall_test: %d checks, %d fails" % [checks, fails])
	quit(1 if fails > 0 else 0)
