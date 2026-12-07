extends SceneTree
## Side joins put right (split-desync, the owner's video: items stuck at a splitter after a T junction, then gone and
## back ahead). Measured on Factorio 2.1 (a real headless server, every tick recorded; art-src/alt/runs/split-desync):
## which of a side-load's two lines the game updates first changes as its lines sleep and wake, so the same join lands
## a step further one time and not the next, and a side item onto a line not updated yet cuts in ahead of the main
## lane's items behind the point (they stand till 64 behind it). The simulation can't know that order, so a join can be
## off; before, nothing put it right until the next splitter: a straight run is checked a lane at a time and its items
## leave a lane before the read of it comes, and a read at a side-load set an item the simulation had behind no further
## than the read's own (old) place. Checked here, both twins:
##   - a side join tells its lane and the next (take_changes' `side_ask`), which the client asks for (`bre`);
##   - a late read of a flowing lane of the line side-loaded onto puts an item the simulation has behind where it
##     flowed to since the read (the game's place now), not the read's own place (that many ticks behind);
##   - with --belt-sim-side-ask=off both as before (the read leaves it behind: the test fails the old way).
## (The cut-in itself, --belt-sim-side-cut, needs the game's update order, which only a loop gives the simulation: measured
## on the real capture's replay, PROGRESS.md#split-desync.)
##
##   godot --headless --audio-driver Dummy --path client -s res://tests/belt_side_join_test.gd   (exit 1 on failure)

const BeltSim := preload("res://scripts/world/belt_sim.gd")
const BeltItems := preload("res://scripts/world/belt_items.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

const MAIN_UNITS := 6  # west-going main belt, unit 1 at x 0..256 (its front)
const SIDE_UNITS := [11, 12, 13]  # north-going, unit 11 just south of unit 3

var fails := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _sims() -> Array:
	var out: Array = [["BeltSim.gd", func() -> Object: return BeltSim.new()]]
	if ClassDB.class_exists("BeltSimNative"):
		out.append(["BeltSimNative", func() -> Object: return ClassDB.instantiate("BeltSimNative")])
	return out


func _initialize() -> void:
	NativeLibrary.ensure()
	var sims := _sims()
	for pair: Array in sims:
		for on in [true, false]:
			_join_asks(pair[0], pair[1], on)
			for behind in [16, 40, 72]:
				_late_read_behind(pair[0], pair[1], on, behind)
	BeltSim.side_ask = true
	print("belt_side_join_test (%d twins): FAILS: %d" % [sims.size(), fails])
	quit(1 if fails > 0 else 0)


## belt_tjunction_test's scene: a west-going main belt of 6 tiles (line 1 the south lane at y 192) and a north-going
## belt of 3 tiles side-loading onto its 3rd tile from the south. Keys unit x 8 + line, as the bridge's.
func _scene(ctor: Callable, on: bool) -> Object:
	BeltSim.side_ask = on
	var sim: Object = ctor.call()
	if not (sim is BeltSim):
		sim.set("side_ask", on)
	sim.edge_mode = BeltSim.EDGE_RUN_OFF
	sim.head_move = BeltItems.State.head_move
	sim.read_bound = BeltItems.Job.read_apply
	sim.read_conserve = BeltItems.Job.read_conserve
	sim.read_forward = BeltItems.Job.read_forward
	sim.shift_keep = BeltItems.Job.shift_keep
	sim.read_skip_same = BeltItems.Job.read_skip_same
	sim.set("read_age", true)
	sim.set("side_read", true)
	for u in range(1, MAIN_UNITS + 1):
		var x1 := u * 256
		var x0 := x1 - 256
		for line in [1, 2]:
			var y: int = 192 if line == 1 else 64
			var nxt: int = (u - 1) * 8 + line if u > 1 else 0
			sim.set_lane(u * 8 + line, BeltSim.STRAIGHT, 256, 8, Vector2i(x0, y), Vector2i(x0 + 128, y), Vector2i(x1, y), 0, nxt)
	for k in SIDE_UNITS.size():
		var u: int = SIDE_UNITS[k]
		var y0 := 256 + k * 256
		for line in [1, 2]:
			var x: int = 576 if line == 1 else 704
			var nxt: int = 0 if k == 0 else int(SIDE_UNITS[k - 1]) * 8 + line
			sim.set_lane(u * 8 + line, BeltSim.STRAIGHT, 256, 8, Vector2i(x, y0), Vector2i(x, y0 + 128), Vector2i(x, y0 + 256), 0, nxt)
	return sim


func _at(sim: Object) -> Dictionary:
	var st: Array = sim.items_state()
	var d := {}
	for i in (st[0] as PackedInt64Array).size():
		d[int(st[0][i])] = [int(st[1][i]), int(st[2][i])]
	return d


## One side item onto an empty main lane: the tick it joins, take_changes' side_ask names unit 3's near lane and unit
## 2's (the lane it goes on into); none before. Off: never.
func _join_asks(name: String, ctor: Callable, on: bool) -> void:
	var tag := "%s side-ask %s" % [name, "on" if on else "off"]
	var sim: Object = _scene(ctor, on)
	sim.load_lane(SIDE_UNITS[0] * 8 + 1, 100, PackedInt64Array([1, 2, 26, 1]))
	sim.step_to(100)
	sim.take_changes()
	var joined_t := -1
	var asked_t := -1
	var asked := PackedInt64Array()
	for t in range(101, 121):
		sim.step_to(t)
		var ch: Dictionary = sim.take_changes()
		var sa: PackedInt64Array = ch.get("side_ask", PackedInt64Array())
		if not sa.is_empty() and asked_t < 0:
			asked_t = t
			asked = sa
		var e: Array = _at(sim).get(1, [])
		if joined_t < 0 and not e.is_empty() and int(e[0]) / 8 <= MAIN_UNITS:
			joined_t = t
	check(joined_t > 0, "%s: the side item never joined" % tag)
	if on:
		check(asked_t == joined_t, "%s: asked at tick %d, joined at %d" % [tag, asked_t, joined_t])
		check(asked == PackedInt64Array([3 * 8 + 1, 2 * 8 + 1]), "%s: asked for %s, want unit 3's and unit 2's near lanes [25, 17]" % [tag, asked])
	else:
		check(asked_t < 0, "%s: asked for %s with the switch off" % [tag, asked])


## The game and the client both run the scene with a main lane flowing (an item every 128) and a side item joining; in
## the client the item 3 is `behind` (1/256) further back than the game's (a join a step or more off). A read of the
## near lane it is on, as of 4 ticks ago (the bridge's answer to the ask) comes: with side_ask the client's items there are where
## the game's are now; off, item 3 stays at the read's own place, 4 ticks behind (and stayed so until a splitter).
func _late_read_behind(name: String, ctor: Callable, on: bool, behind: int) -> void:
	var tag := "%s side-ask %s, %d behind" % [name, "on" if on else "off", behind]
	var game: Object = _scene(ctor, on)
	var client: Object = _scene(ctor, on)
	for w in 2:
		var sim: Object = game if w == 0 else client
		var per := {}
		var uid := 1
		var p := 2 * 256 + 40
		while p < MAIN_UNITS * 256:
			var pp := p + (behind if w == 1 and uid == 3 else 0)
			var u: int = pp / 256 + 1
			var arr: PackedInt64Array = per.get(u, PackedInt64Array())
			arr.append_array([uid, 1, pp % 256, 1])
			per[u] = arr
			uid += 1
			p += 128
		for u: int in per:
			sim.load_lane(u * 8 + 1, 100, per[u])
		sim.step_to(100)
	var read_t := 130
	var read := PackedInt64Array()
	var key := -1
	var t := 101
	while t <= 140:
		game.step_to(t)
		client.step_to(t)
		if t == read_t:
			key = int(_at(game)[3][0])  # (the near lane item 3 is on then)
			var st: Array = game.items_state()
			var l: Array = []
			for i in (st[0] as PackedInt64Array).size():
				if int(st[1][i]) == key:
					l.append([int(st[2][i]), int(st[0][i])])
			l.sort()
			for e: Array in l:
				read.append_array([e[1], 1, e[0], 1])
		if t == read_t + 4:
			client.load_lane(key, read_t, read)
		t += 1
	var g := _at(game)
	var c := _at(client)
	var in_read := false
	for i in range(0, read.size(), 4):
		if read[i] == 3:
			in_read = true
	check(in_read, "%s: item 3 not in the read (scene)" % tag)
	if not g.has(3) or not c.has(3):
		check(false, "%s: item 3 gone" % tag)
		return
	var gp: int = (int(g[3][0]) / 8 - 1) * 256 + int(g[3][1])
	var cp: int = (int(c[3][0]) / 8 - 1) * 256 + int(c[3][1])
	if on:
		check(cp == gp, "%s: after the read item 3 at %d, the game's at %d" % [tag, cp, gp])
	else:
		check(cp != gp, "%s: the old read should leave item 3 behind (at %d, the game's %d)" % [tag, cp, gp])
