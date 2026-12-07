extends SceneTree
## split_packed (T6): a splitter side the bridge sends packed rows for (`bs.sx` with out0 -1, /f3d-bs sx_packed)
## lets an input's item cross only once a row no longer has it at the front, as the game does on a backed-up
## balancer (one input crossing every few hundred ticks while the client's outputs have room).
##
## Splitter unit 10, side 0: input halves 81 (fed by 97, item A) and 83 (fed by 99, item B), outputs 85 -> 105 and
## 87 -> 107 (long, empty). Free, both cross as soon as they reach the end. With a row holding A and B, neither
## crosses; a later row naming another front for half 0 lets A go from its since + 1 while B stays; rows stop for
## SXP_TTL ticks: the rules again; the switch off: rows left out; an `sh` hold gives way to a row's release.
## Both twins (GDScript belt_sim.gd and C++ BeltSimNative).
##
## Run headless:
##   godot --headless --audio-driver Dummy --path client --log-file <abs>/godot.log -s res://tests/belt_split_packed_test.gd

const BeltSim := preload("res://scripts/world/belt_sim.gd")
const BeltItems := preload("res://scripts/world/belt_items.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

const A := 701
const B := 702
const OUTS := [85, 87, 105, 107]

var fails := 0
var checks := 0
var names: Array = []


func check(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		fails += 1
		printerr("FAIL: ", what)


func _make_sims(packed_on: bool) -> Array:
	BeltSim.splitter_fix = true
	BeltSim.split_wake_held = true
	var gd := BeltSim.new()
	gd.edge_mode = BeltSim.EDGE_STOP
	gd.split_packed = packed_on
	var out: Array = [gd]
	names = ["gd"]
	if ClassDB.class_exists("BeltSimNative"):
		var nat: RefCounted = ClassDB.instantiate("BeltSimNative")
		nat.edge_mode = BeltSim.EDGE_STOP
		nat.set("splitter_fix", true)
		nat.set("split_hints", true)
		nat.set("split_wake_held", true)
		nat.set("split_packed", packed_on)
		out.append(nat)
		names.append("native")
	return out


func _setup(sim: RefCounted) -> void:
	sim.step_to(0)
	sim.set_lane(97, BeltSim.STRAIGHT, 256, 8, Vector2i(256, 256), Vector2i(384, 256), Vector2i(512, 256), 0, 81)
	sim.set_lane(99, BeltSim.STRAIGHT, 256, 8, Vector2i(256, 512), Vector2i(384, 512), Vector2i(512, 512), 0, 83)
	sim.set_lane(81, BeltSim.SPLIT_IN, 128, 8, Vector2i(128, 256), Vector2i(192, 256), Vector2i(256, 256), 0, 0)
	sim.set_lane(83, BeltSim.SPLIT_IN, 128, 8, Vector2i(128, 512), Vector2i(192, 512), Vector2i(256, 512), 0, 0)
	sim.set_lane(85, BeltSim.SPLIT_OUT, 128, 8, Vector2i(0, 256), Vector2i(64, 256), Vector2i(128, 256), 0, 105)
	sim.set_lane(87, BeltSim.SPLIT_OUT, 128, 8, Vector2i(0, 512), Vector2i(64, 512), Vector2i(128, 512), 0, 107)
	sim.set_lane(105, BeltSim.STRAIGHT, 2048, 8, Vector2i(-2048, 256), Vector2i(-1024, 256), Vector2i(0, 256), 0, 0)
	sim.set_lane(107, BeltSim.STRAIGHT, 2048, 8, Vector2i(-2048, 512), Vector2i(-1024, 512), Vector2i(0, 512), 0, 0)
	sim.load_lane(97, 1, PackedInt64Array([A, 1, 200, 1]))
	sim.load_lane(99, 1, PackedInt64Array([B, 1, 200, 1]))


func _lane_of(sim: RefCounted, uid: int) -> int:
	var st: Array = sim.items_state()
	var j := (st[0] as PackedInt64Array).find(uid)
	return int(st[1][j]) if j >= 0 else -1


## Steps one tick at a time to `last`, `before` on each tick first; [A's crossing tick, B's] (-1: never).
func _run(sim: RefCounted, last: int, before: Callable) -> Array:
	var got := [-1, -1]
	var uids := [A, B]
	for t in range(1, last + 1):
		before.call(sim, t)
		sim.step_to(t)
		for h in 2:
			if int(got[h]) < 0 and _lane_of(sim, uids[h]) in OUTS:
				got[h] = t
	return got


func _test_free_and_held() -> void:
	var none := func(_s: RefCounted, _t: int) -> void:
		pass
	var free: Array = []
	for sim: RefCounted in _make_sims(true):
		_setup(sim)
		free.append(_run(sim, 200, none))
	var fa := int(free[0][0])
	check(fa > 0 and int(free[0][1]) > 0, "free: both cross by the rules (gd %s)" % str(free[0]))
	if free.size() > 1:
		check(str(free[0]) == str(free[1]), "free parity: gd %s native %s" % [str(free[0]), str(free[1])])
	# Held from the start, A let go at since = fa + 40 (a row at fa + 46, read on its tick), B held all along.
	var since := fa + 40
	var row_at := fa + 46
	var got: Array = []
	for sim: RefCounted in _make_sims(true):
		_setup(sim)
		var rows := func(s: RefCounted, t: int) -> void:
			if t == 2:
				s.add_split_packed(10, 0, 2, 2, A, B)
			elif t == row_at:
				s.add_split_packed(10, 0, row_at, since, 9999, B)
		got.append(_run(sim, 900, rows))
	for k in got.size():
		var ca := int(got[k][0])
		var cb := int(got[k][1])
		check(ca >= row_at and ca <= row_at + 2,
			"%s: A held at its front till the row that moved it off (at %d; since %d), crossed %d" % [names[k], row_at, since, ca])
		check(cb < 0, "%s: B, still at its front in every row, never crosses (crossed %d)" % [names[k], cb])
	if got.size() > 1:
		check(str(got[0]) == str(got[1]), "held parity: gd %s native %s" % [str(got[0]), str(got[1])])
	# The row comes ahead of the simulation (it is behind the game): A held to since, then crosses at since + 1.
	var ahead: Array = []
	for sim: RefCounted in _make_sims(true):
		_setup(sim)
		var rows2 := func(s: RefCounted, t: int) -> void:
			if t == 2:
				s.add_split_packed(10, 0, 2, 2, A, B)
			elif t == fa + 5:
				s.add_split_packed(10, 0, since + 6, since, 9999, B)
		ahead.append(_run(sim, 900, rows2))
	for k in ahead.size():
		var ca2 := int(ahead[k][0])
		check(ca2 > since and ca2 <= since + 2, "%s: a row ahead lets A go from since + 1 (%d), crossed %d" % [names[k], since + 1, ca2])
	# A row with no fronts (the side left rows): both go by the rules again from since + 1.
	var left: Array = []
	for sim: RefCounted in _make_sims(true):
		_setup(sim)
		var rows3 := func(s: RefCounted, t: int) -> void:
			if t == 2:
				s.add_split_packed(10, 0, 2, 2, A, B)
			elif t == row_at:
				s.add_split_packed(10, 0, row_at, since, 0, 0)
		left.append(_run(sim, 900, rows3))
	for k in left.size():
		check(int(left[k][0]) >= row_at and int(left[k][0]) <= row_at + 2 and int(left[k][1]) >= row_at and int(left[k][1]) <= row_at + 2,
			"%s: a row of no fronts lets both go (%s)" % [names[k], str(left[k])])


func _test_ttl_and_off() -> void:
	var rows := func(s: RefCounted, t: int) -> void:
		if t == 2:
			s.add_split_packed(10, 0, 2, 2, A, B)
	var ttl := int(BeltSim.SXP_TTL)
	for sim: RefCounted in _make_sims(true):
		_setup(sim)
		var got: Array = _run(sim, ttl + 200, rows)
		check(int(got[0]) > ttl and int(got[0]) <= ttl + 2 + int(BeltSim.SXP_RETRY),
			"TTL: a side not heard from for %d ticks goes by the rules again (crossed %s)" % [ttl, str(got)])
	var off: Array = []
	for sim: RefCounted in _make_sims(false):
		_setup(sim)
		off.append(_run(sim, 200, rows))
	check(int(off[0][0]) > 0 and int(off[0][0]) < 200 and int(off[0][1]) > 0, "switch off: rows left out, both cross free (%s)" % str(off[0]))
	if off.size() > 1:
		check(str(off[0]) == str(off[1]), "off parity: gd %s native %s" % [str(off[0]), str(off[1])])
	# Turned off with a hold in place and on again: no stale hold left.
	for sim: RefCounted in _make_sims(true):
		_setup(sim)
		var flip := func(s: RefCounted, t: int) -> void:
			if t == 2:
				s.add_split_packed(10, 0, 2, 2, A, B)
			elif t == 10:
				s.set("split_packed", false)
				s.set("split_packed", true)
		var got2: Array = _run(sim, 200, flip)
		check(int(got2[0]) > 0 and int(got2[0]) < 200, "off and on again: the holds went with it (crossed %s)" % str(got2))


func _test_sh_gives_way() -> void:
	var none := func(_s: RefCounted, _t: int) -> void:
		pass
	var free: Array = []
	for sim: RefCounted in _make_sims(true):
		_setup(sim)
		free.append(_run(sim, 200, none))
	var fa := int(free[0][0])
	# An `sh` hold on A's input just before its row lets it go: the row wins (not the hold's 16 ticks).
	var got: Array = []
	for sim: RefCounted in _make_sims(true):
		_setup(sim)
		var rows := func(s: RefCounted, t: int) -> void:
			if t == 2:
				s.add_split_packed(10, 0, 2, 2, A, B)
			elif t == fa + 20:
				s.hold_input(81, fa + 20, PackedInt64Array([A, 1, 0, 1]))
				s.add_split_packed(10, 0, fa + 20, fa + 19, 9999, B)
		got.append(_run(sim, 400, rows))
	for k in got.size():
		var ca := int(got[k][0])
		check(ca >= fa + 20 and ca <= fa + 22, "%s: the row's release wins over an sh hold (crossed %d, row at %d)" % [names[k], ca, fa + 20])
	if got.size() > 1:
		check(str(got[0]) == str(got[1]), "sh parity: gd %s native %s" % [str(got[0]), str(got[1])])


func _test_flag() -> void:
	BeltItems.read_flags(PackedStringArray(["--belt-sim-split-packed=off"]))
	check(not BeltItems.Job.split_packed, "--belt-sim-split-packed=off sets Job.split_packed=false")
	BeltItems.read_flags(PackedStringArray(["--belt-sim-split-packed=on"]))
	check(BeltItems.Job.split_packed, "--belt-sim-split-packed=on sets it back")
	var ids: Array = []
	for l: Array in BeltItems.LIVE_VERIFY:
		ids.append(str(l[0]))
	check("split_packed" in ids, "split_packed is a live switch in the Belt verification list: %s" % str(ids))
	check("lattice_step" in ids, "lattice_step (--belt-draw-lattice-creep=step) is live there too: %s" % str(ids))
	BeltItems.set_live("split_packed", false)
	check(not BeltItems.live_on("split_packed"), "set_live split_packed off is waiting for the next job")
	BeltItems.set_live("split_packed", true)


func _initialize() -> void:
	NativeLibrary.ensure()
	var was_fix := BeltSim.splitter_fix
	var was_wh := BeltSim.split_wake_held
	_test_free_and_held()
	_test_ttl_and_off()
	_test_sh_gives_way()
	_test_flag()
	BeltSim.splitter_fix = was_fix
	BeltSim.split_wake_held = was_wh
	print("belt_split_packed_test: %d checks, %d fails" % [checks, fails])
	quit(1 if fails > 0 else 0)
