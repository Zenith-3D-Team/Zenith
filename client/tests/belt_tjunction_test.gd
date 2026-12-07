extends SceneTree
## T junctions (owner's video, `belt-tjunction`): a belt side-loading onto the side of another feeds only the
## near lane, and that lane's own items always have priority (docs/BELT-RULES.md section 5): a full straight
## lane, standing or moving packed, blocks the side lane completely and it stays still; a free one takes the
## side items in Factorio's order. Both twins (belt_sim.gd and BeltSimNative).
##
##   godot --headless --audio-driver Dummy --path client -s res://tests/belt_tjunction_test.gd   (exit 1 on failure)

const BeltSim := preload("res://scripts/world/belt_sim.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const BeltItems := preload("res://scripts/world/belt_items.gd")

const MAIN_UNITS := 6  # main belt units 1..6, west-going, unit 1 at x 0..256 (its front)
const JOIN_UNIT := 3  # the side belt feeds into unit 3 (x 512..768)
const SIDE_UNITS := [11, 12, 13]  # north-going, unit 11 just south of unit 3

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
		_full_standing(name, ctor)
		_full_moving(name, ctor)
		_free_lane(name, ctor)
		_gapped_lane(name, ctor, 128)
		_gapped_lane(name, ctor, 96)
		_gapped_lane(name, ctor, 160)
		for delay in [0, 2, 4, 6]:
			for main_too in [false, true]:
				_late_reads(name, ctor, 128, delay, main_too, true)
		_late_reads(name, ctor, 128, 4, true, false)
		# (side-slide2, the owner's second video) Its loop's two side-loads in one scene.
		_video_rules(name, ctor)
		for delay in [0, 2, 4, 6]:
			_video_late(name, ctor, delay, 6)
		_video_late(name, ctor, 4, 1)
		_video_late(name, ctor, 4, 6, true)
		_first_tile(name, ctor)
	print("belt_tjunction_test (%d twins): FAILS: %d" % [sims.size(), fails])
	quit(1 if fails > 0 else 0)


## The scene: a west-going main belt of 6 tiles (line 1 the south lane at y 192, line 2 the north at y 64) and a
## north-going belt of 3 tiles side-loading onto its 3rd tile from the south (line 1 west at x 576, line 2 east at
## x 704). Keys unit x 8 + line, as the bridge's.
func _scene(ctor: Callable, edge: int) -> Object:
	var sim: Object = ctor.call()
	sim.edge_mode = edge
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


## Packs each of the given lanes (4 items a tile: 0, 64, 128, 192), uids from `uid`; returns the next uid.
func _pack(sim: Object, keys: Array, uid: int, item: int, at_tick: int) -> int:
	for key: int in keys:
		var items := PackedInt64Array()
		for p in [0, 64, 128, 192]:
			items.append_array([uid, item, p, 1])
			uid += 1
		sim.load_lane(key, at_tick, items)
	return uid


func _side_keys() -> Array:
	var out: Array = []
	for u: int in SIDE_UNITS:
		out.append(u * 8 + 1)
		out.append(u * 8 + 2)
	return out


func _main_keys(line: int) -> Array:
	var out: Array = []
	for u in range(1, MAIN_UNITS + 1):
		out.append(u * 8 + line)
	return out


## A full main lane standing still (backed up to its end): the side belt never moves and drops nothing.
func _full_standing(name: String, ctor: Callable) -> void:
	var sim: Object = _scene(ctor, BeltSim.EDGE_STOP)
	var uid := _pack(sim, _main_keys(1), 1, 1, 100)
	var first_side := uid
	uid = _pack(sim, _side_keys(), uid, 2, 100)
	sim.step_to(100)
	var before := _at(sim)
	var moved := 0
	var joined := 0
	for t in range(101, 401):
		sim.step_to(t)
		var now := _at(sim)
		for u in range(first_side, uid):
			if not now.has(u) or now[u] != before[u]:
				moved += 1
				if now.has(u) and _unit(int(now[u][0])) <= MAIN_UNITS:
					joined += 1
	check(moved == 0, "%s: full standing main lane: side items moved %d item-ticks (%d on the main belt)" % [name, moved, joined])


## A packed main lane moving on (running off its end): while its packed run passes the junction no side item
## joins and the side belt stands; once the run's back has passed, the side items go in.
func _full_moving(name: String, ctor: Callable) -> void:
	var sim: Object = _scene(ctor, BeltSim.EDGE_RUN_OFF)
	var uid := _pack(sim, _main_keys(1), 1, 1, 100)
	var first_side := uid
	uid = _pack(sim, _side_keys(), uid, 2, 100)
	sim.step_to(100)
	var before := _at(sim)
	# The run's back (unit 6's 192, line position 5 x 256 + 192 = 1472) passes the join's far point (unit 3's 255,
	# line position 767) after (1472 - 767) / 8 = 88 ticks; the near side lane's point (unit 3's ~68) later.
	var moved := 0
	for t in range(101, 181):
		sim.step_to(t)
		var now := _at(sim)
		for u in range(first_side, uid):
			if not now.has(u) or now[u] != before[u]:
				moved += 1
	check(moved == 0, "%s: packed moving main lane: side items moved %d item-ticks while the run passed" % [name, moved])
	sim.step_to(400)
	var after := _at(sim)
	var on_main := 0
	for u in range(first_side, uid):
		if not after.has(u) or _unit(int(after[u][0])) <= MAIN_UNITS:
			on_main += 1
	check(on_main > 0, "%s: packed moving main lane: side items joined after the run passed: %d" % [name, on_main])


## A free main lane: the side items join the near lane only (line 1), never the far one; the upstream side lane
## (line 2, east, joining at ~188) fills it packed and the downstream lane (line 1, joining at ~68) gets in only
## at the start (Factorio: twice in 360 ticks, docs/BELT-RULES.md section 5), never while the upstream lane has items.
func _free_lane(name: String, ctor: Callable) -> void:
	var sim: Object = _scene(ctor, BeltSim.EDGE_RUN_OFF)
	var first_side := 1
	var uid := _pack(sim, _side_keys(), first_side, 2, 100)
	sim.step_to(100)
	var on_far := 0
	var joined := {}
	var seq: Array = []
	for t in range(101, 401):
		sim.step_to(t)
		var now := _at(sim)
		for u in range(first_side, uid):
			if not now.has(u) or joined.has(u):
				continue
			var key: int = now[u][0]
			if _unit(key) <= MAIN_UNITS:
				if key % 8 == 2:
					on_far += 1
				joined[u] = t
				seq.append("%s%d@%d" % ["U" if ((u - first_side) / 4) % 2 == 1 else "D", u, t])
	check(on_far == 0, "%s: free main lane: %d items on the far lane" % [name, on_far])
	var last_up := 0
	for u in joined:
		if ((int(u) - first_side) / 4) % 2 == 1:
			last_up = maxi(last_up, int(joined[u]))
	var down_early := 0
	for u in joined:
		if ((int(u) - first_side) / 4) % 2 == 0 and int(joined[u]) < last_up:
			down_early += 1
	if OS.has_environment("TJ_DEBUG"):
		print("%s: joins %s" % [name, " ".join(seq)])
	check(down_early <= 2, "%s: free main lane: downstream side lane got in %d times while the upstream lane had items" % [name, down_early])


## A main lane carrying its own items with gaps (one every `gap`): the side belt's upstream lane fills the gaps;
## the downstream lane never gets in (the outer row has priority).
func _gapped_lane(name: String, ctor: Callable, gap: int) -> void:
	var sim: Object = _scene(ctor, BeltSim.EDGE_RUN_OFF)
	var uid := 1
	var p := 0
	var per: Dictionary = {}
	while p < MAIN_UNITS * 256:
		var u: int = p / 256 + 1
		if not per.has(u):
			per[u] = PackedInt64Array()
		var arr: PackedInt64Array = per[u]
		arr.append_array([uid, 1, p % 256, 1])
		per[u] = arr
		uid += 1
		p += gap
	for u: int in per:
		sim.load_lane(u * 8 + 1, 100, per[u])
	var first_side := uid
	uid = _pack(sim, _side_keys(), first_side, 2, 100)
	sim.step_to(100)
	var joined := {}
	var seq: Array = []
	for t in range(101, 401):
		sim.step_to(t)
		var now := _at(sim)
		if OS.has_environment("TJ_DEBUG") and gap == 128 and t in [101, 110, 120]:
			var s := ""
			for u in now:
				if _unit(int(now[u][0])) <= MAIN_UNITS:
					s += " %d:%d/%d" % [u, now[u][0], now[u][1]]
			print("DBG ", t, s)
		for u in range(first_side, uid):
			if not now.has(u) or joined.has(u):
				continue
			if _unit(int(now[u][0])) <= MAIN_UNITS:
				joined[u] = t
				seq.append("%s%d@%d" % ["U" if ((u - first_side) / 4) % 2 == 1 else "D", u, t])
	var last_up := 0
	for u in joined:
		if ((int(u) - first_side) / 4) % 2 == 1:
			last_up = maxi(last_up, int(joined[u]))
	var down := 0
	for u in joined:
		if ((int(u) - first_side) / 4) % 2 == 0 and int(joined[u]) < last_up:
			down += 1
	if OS.has_environment("TJ_DEBUG"):
		print("%s: gap %d joins %s" % [name, gap, " ".join(seq)])
	check(down <= 1, "%s: main lane with a gap of %d: downstream side lane got in %d times while the upstream lane had items" % [name, gap, down])


## The bridge's reads against the simulation: one sim stands in for the game, a second for the client, which
## gets the side belt's lanes as `sl` reads (taken every 6 ticks when they changed, as the watched inserter drop belts
## they are in the owner's base) `delay` ticks late. The client's downstream side lane must stand as the game's.
func _late_reads(name: String, ctor: Callable, gap: int, delay: int, main_too: bool, side_read: bool) -> void:
	var sims: Array = []
	var first_side := 0
	var uid_end := 0
	for w in 2:
		var sim: Object = _scene(ctor, BeltSim.EDGE_RUN_OFF)
		_live(sim)
		sim.set("side_read", side_read)
		var uid := 1
		var per: Dictionary = {}
		var p := 0
		while p < MAIN_UNITS * 256:
			var u: int = p / 256 + 1
			var arr: PackedInt64Array = per.get(u, PackedInt64Array())
			arr.append_array([uid, 1, p % 256, 1])
			per[u] = arr
			uid += 1
			p += gap
		for u: int in per:
			sim.load_lane(u * 8 + 1, 100, per[u])
		first_side = uid
		uid_end = _pack(sim, _side_keys(), first_side, 2, 100)
		sim.step_to(100)
		sims.append(sim)
	var game: Object = sims[0]
	var client: Object = sims[1]
	var queue: Array = []  # [due tick, key, read tick, items]
	var last_sent := {}
	var game_down := 0
	var client_down := 0
	var differ := 0
	for t in range(101, 301):
		game.step_to(t)
		if t % 6 == 1:
			var st: Array = game.items_state()
			var by_key := {}
			for i in (st[0] as PackedInt64Array).size():
				var key := int(st[1][i])
				if true:
					var l: Array = by_key.get(key, [])
					l.append([int(st[2][i]), int(st[0][i])])
					by_key[key] = l
			var keys: Array = _side_keys()
			if main_too:
				# (Not the front belt's: it runs off into nothing here, which no belt in the game does.)
				keys.append_array(_main_keys(1).slice(1))
			for key: int in keys:
				var l: Array = by_key.get(key, [])
				l.sort()
				var items := PackedInt64Array()
				for e: Array in l:
					items.append_array([e[1], 1 if e[1] < first_side else 2, e[0], 1])
				if last_sent.get(key, PackedInt64Array()) != items:
					last_sent[key] = items
					queue.append([t + delay, key, t, items])
		while not queue.is_empty() and int(queue[0][0]) <= t:
			var q: Array = queue.pop_front()
			client.load_lane(q[1], q[2], q[3])
		client.step_to(t)
		var g := _at(game)
		var c := _at(client)
		for u in g:
			if not c.has(u) or c[u] != g[u]:
				differ += 1
				if differ <= 1 and OS.has_environment("TJ_DEBUG"):
					print("DIFF t%d uid %d game %s client %s" % [t, u, g[u], c.get(u)])
		for u in range(first_side, uid_end):
			var down := ((u - first_side) / 4) % 2 == 0
			if not down:
				continue
			if g.has(u) and _unit(int(g[u][0])) <= MAIN_UNITS:
				game_down += 1
			if c.has(u) and _unit(int(c[u][0])) <= MAIN_UNITS:
				client_down += 1
	if OS.has_environment("TJ_DEBUG"):
		print("COUNTERS kept %s clamped %s aged %s shifted %s same %s" % [client.get("n_side_kept"), client.get("n_side_clamped"), client.get("n_aged"), client.get("n_shifted"), client.get("n_same")])
	var what := "%s: late reads (gap %d, delay %d, %s, side_read %s)" % [name, gap, delay, "side and main lanes" if main_too else "side lanes", side_read]
	if not side_read:
		print("%s: downstream item-ticks on the main lane, game %d client %d; item-ticks placed otherwise %d (the old way)" % [what, game_down, client_down, differ])
		return
	check(differ == 0, "%s: %d item-ticks where the client has an item otherwise than the game" % [what, differ])
	check(client_down == game_down, "%s: the client's downstream side lane got in otherwise than the game's (%d vs %d item-ticks)" % [what, client_down, game_down])


## (side-slide2, the owner's second video) Its loop opened out (east-going here; yellow belts, Factorio's lane offsets):
## a side belt V (column 3, rows 0-4, going south) of two lanes of mixed items side-loads onto tile 3 of a main belt
## M (row 5, tiles 0-5) that is empty behind the junction; M feeds a splitter's half 0 (x 6, rows 5-6); its output on
## half 0 goes on along M (tiles 7-10, running off the end), its output on half 1 into a left curve (tile 7, row 6)
## whose exit side-loads onto tile 7 of M, the first belt after the splitter's other output. Keys unit x 8 + line.
## Without the splitter (`split` false), M's tile 6 is a belt and the curve is fed by a belt W (row 6, tiles 4-6) of
## mixed items: the late reads' check, as this harness sends no splitter crossing hints (`bs` `sx`) as the bridge does.
const VID_V := 40  # V's units 40..44 (row 0..4)
const VID_M := 60  # M's units 60 + x
const VID_SPL := 80
const VID_CURVE := 90
const VID_W := 70  # W's units 70 + x


static func _vmeta(tile: Vector2i, din: Vector2i, dout: Vector2i, line: int) -> PackedInt32Array:
	var c := Vector2(tile.x * 256 + 128, tile.y * 256 + 128)
	var side := 1.0 if line == 1 else -1.0
	var e := c - Vector2(din) * 128.0
	var x := c + Vector2(dout) * 128.0
	var o_in := Vector2(din.y, -din.x) * 60.0 * side
	var o_out := Vector2(dout.y, -dout.x) * 60.0 * side
	if din == dout:
		return PackedInt32Array([BeltSim.STRAIGHT, 256, 8, roundi(x.x + o_out.x), roundi(x.y + o_out.y), roundi(c.x + o_out.x),
			roundi(c.y + o_out.y), roundi(e.x + o_in.x), roundi(e.y + o_in.y)])
	var pivot := e + Vector2(dout) * 128.0
	var pe := e + o_in
	var px := x + o_out
	var r := (pe - pivot).length()
	var pm := pivot + ((pe - pivot) + (px - pivot)).normalized() * r
	return PackedInt32Array([BeltSim.CURVE, 106 if r < 128.0 else 295, 8, roundi(px.x), roundi(px.y), roundi(pm.x), roundi(pm.y),
		roundi(pe.x), roundi(pe.y)])


func _vset(sim: Object, key: int, m: PackedInt32Array, nxt: int) -> void:
	sim.set_lane(key, m[0], m[1], m[2], Vector2i(m[3], m[4]), Vector2i(m[5], m[6]), Vector2i(m[7], m[8]), 0, nxt)


func _video_scene(ctor: Callable, split := true) -> Object:
	var sim: Object = ctor.call()
	sim.edge_mode = BeltSim.EDGE_RUN_OFF
	var e := Vector2i(1, 0)
	var s := Vector2i(0, 1)
	var n := Vector2i(0, -1)
	for line in [1, 2]:
		for r in 5:
			_vset(sim, (VID_V + r) * 8 + line, _vmeta(Vector2i(3, r), s, s, line), (VID_V + r + 1) * 8 + line if r < 4 else 0)
		for x in range(0, 11):
			if x == 6 and split:
				continue
			var nx := 0
			if x == 5 and split:
				nx = VID_SPL * 8 + line
			elif x < 10:
				nx = (VID_M + x + 1) * 8 + line
			_vset(sim, (VID_M + x) * 8 + line, _vmeta(Vector2i(x, 5), e, e, line), nx)
		_vset(sim, VID_CURVE * 8 + line, _vmeta(Vector2i(7, 6), e, n, line), 0)
		if not split:
			for x in range(4, 7):
				_vset(sim, (VID_W + x) * 8 + line, _vmeta(Vector2i(x, 6), e, e, line), (VID_W + x + 1) * 8 + line if x < 6 else VID_CURVE * 8 + line)
	if not split:
		return sim
	# The splitter (docs/BELT-RULES.md section 3): inputs 1-4 (179 long, exit 51 past its centre), outputs 5-8 (128).
	var sx := 6 * 256 + 128
	var sy := 6 * 256
	var ys := [-188, -68, 68, 188]
	for line in range(1, 9):
		var y: int = sy + int(ys[(line - 1) % 4])
		if line <= 4:
			sim.set_lane(VID_SPL * 8 + line, BeltSim.SPLIT_IN, 179, 8, Vector2i(sx + 51, y), Vector2i(sx + 51 - 90, y), Vector2i(sx - 127, y), 0, 0)
		else:
			var nx := (VID_M + 7) * 8 + (line - 4) if line <= 6 else VID_CURVE * 8 + (line - 6)
			sim.set_lane(VID_SPL * 8 + line, BeltSim.SPLIT_OUT, 128, 8, Vector2i(sx + 128, y), Vector2i(sx + 64, y), Vector2i(sx + 1, y), 0, nx)
	return sim


## V's lanes full of mixed items (kinds 2 and 3, by uid), 64 apart (packed), uids from 1; returns the next uid.
func _video_fill(sim: Object, split := true) -> int:
	var uid := 1
	for r in range(4, -1, -1):
		for line in [1, 2]:
			var items := PackedInt64Array()
			for p in [0, 64, 128, 192]:
				items.append_array([uid, 2 + uid % 2, p, 1])
				uid += 1
			sim.load_lane((VID_V + r) * 8 + line, 100, items)
	if not split:
		# W: both lanes, an item every 96 (gapped), so the curve's items join M's south lane now and then wait.
		for x in range(6, 3, -1):
			for line in [1, 2]:
				var items := PackedInt64Array()
				for p in [16, 112, 208]:
					items.append_array([uid, 2 + uid % 2, p, 1])
					uid += 1
				sim.load_lane((VID_W + x) * 8 + line, 100, items)
	return uid


func _video_keys(split: bool) -> Array:
	var keys: Array = []
	for line in [1, 2]:
		for r in 5:
			keys.append((VID_V + r) * 8 + line)
		for x in range(0, 10):
			if x != 6 or not split:
				keys.append((VID_M + x) * 8 + line)
		keys.append(VID_CURVE * 8 + line)
		if not split:
			for x in range(4, 7):
				keys.append((VID_W + x) * 8 + line)
	return keys


## Factorio's rules on the scene (docs/BELT-RULES.md section 5), in the simulation itself: side items join only the
## near lane (V's onto M's north lane, line 1; the curve's onto tile 7's south lane, line 2); on M's empty lane V's
## upstream lane (line 2, the west one) goes first; a side item lands a step past the point level with its side lane's
## exit; no two items closer than a squashed one on a lane; nothing lost.
func _video_rules(name: String, ctor: Callable) -> void:
	var sim := _video_scene(ctor)
	var uid_end := _video_fill(sim)
	sim.step_to(100)
	var prev := _at(sim)
	var wrong_lane := 0
	var first_land := -1
	var first_from := 0
	var joins := [0, 0]
	var early := [0, 0]
	var curve_joins := 0
	var close := 0
	var lost := 0
	var gone := 0
	for t in range(101, 461):
		sim.step_to(t)
		var now := _at(sim)
		for u: int in prev:
			var was: Array = prev[u]
			if not now.has(u):
				# (Off the end of M's tile 10, running off; anywhere else it is lost.)
				if _unit(int(was[0])) == VID_M + 10:
					gone += 1
				else:
					lost += 1
				continue
			var at: Array = now[u]
			var wu := _unit(int(was[0]))
			var nu := _unit(int(at[0]))
			if wu == VID_V + 4 and nu != wu:
				if nu != VID_M + 3 or int(at[0]) % 8 != 1:
					wrong_lane += 1
				else:
					joins[int(was[0]) % 8 - 1] += 1
					if joins[0] + joins[1] <= 14:
						early[int(was[0]) % 8 - 1] += 1
					if OS.has_environment("TJ_DEBUG") and joins[0] + joins[1] <= 14:
						print("  join t%d uid %d from line %d (was at %d) lands %d" % [t, u, int(was[0]) % 8, int(was[1]), int(at[1])])
					if int(was[0]) % 8 == 2 and first_land < 0:
						first_land = int(at[1])
						first_from = 2
			if wu == VID_CURVE and nu != wu:
				if nu != VID_M + 7 or int(at[0]) % 8 != 2:
					wrong_lane += 1
				else:
					curve_joins += 1
		var by_key := {}
		for u: int in now:
			var l: Array = by_key.get(int(now[u][0]), [])
			l.append(int(now[u][1]))
			by_key[int(now[u][0])] = l
		for key: int in by_key:
			var l: Array = by_key[key]
			l.sort()
			for i in range(1, l.size()):
				if int(l[i]) - int(l[i - 1]) < 32:
					close += 1
		prev = now
	if OS.has_environment("TJ_DEBUG"):
		print("%s video rules: joins down %d up %d, curve %d, first lands %d from line %d, off the end %d" % [name, joins[0], joins[1], curve_joins, first_land, first_from, gone])
	check(wrong_lane == 0, "%s: video scene: %d side items went onto a lane other than the near one" % [name, wrong_lane])
	check(lost == 0, "%s: video scene: %d items lost" % [name, lost])
	check(close == 0, "%s: video scene: %d item pairs closer than a squashed item on a lane" % [name, close])
	# V's line 2 (west, upstream for an east-going M) exits at x 3 * 256 + 68: the point 187, a step past it 179.
	check(first_from == 2 and first_land >= 187 - 1 - 8 and first_land <= 187, "%s: video scene: V's upstream lane's first join landed at %d (want 178-187: a step past its point 187)" % [name, first_land])
	check(early[1] >= 12 and early[0] <= 2, "%s: video scene: on an empty main lane the upstream side lane fills it (first 14 joins: upstream %d, downstream %d; Factorio 23 of 25)" % [name, early[1], early[0]])
	check(curve_joins > 0, "%s: video scene: the splitter's half-1 curve side-loaded %d items" % [name, curve_joins])
	check(gone + _at(sim).size() == uid_end - 1, "%s: video scene: items kept (%d gone off the end + %d on belts vs %d)" % [name, gone, _at(sim).size(), uid_end - 1])


## The scene's game and a client getting the game's reads of every lane `delay` ticks late, every `period` ticks
## (lanes that changed, as the bridge sends them, mixed kinds): the client must have every item where the game has it.
func _video_late(name: String, ctor: Callable, delay: int, period: int, split := false) -> void:
	var game := _video_scene(ctor, split)
	var client := _video_scene(ctor, split)
	_live(client)
	client.set("side_read", OS.get_environment("VID_SR") != "off")
	_video_fill(game, split)
	_video_fill(client, split)
	game.step_to(100)
	client.step_to(100)
	var queue: Array = []
	var last_sent := {}
	var differ := 0
	var by_lane := {}
	var first := ""
	var keys := _video_keys(split)
	if OS.has_environment("VID_SPLIT"):
		for line in range(1, 9):
			keys.append(VID_SPL * 8 + line)
	var watch := int(OS.get_environment("VID_UID")) if OS.has_environment("VID_UID") else -1
	for t in range(101, 461):
		game.step_to(t)
		if (t - 101) % period == 0:
			var st: Array = game.items_state()
			var by_key := {}
			for i in (st[0] as PackedInt64Array).size():
				var l: Array = by_key.get(int(st[1][i]), [])
				l.append([int(st[2][i]), int(st[0][i])])
				by_key[int(st[1][i])] = l
			for key: int in keys:
				var l: Array = by_key.get(key, [])
				l.sort()
				var items := PackedInt64Array()
				for e: Array in l:
					items.append_array([e[1], 2 + int(e[1]) % 2, e[0], 1])
				if last_sent.get(key, PackedInt64Array()) != items:
					last_sent[key] = items
					queue.append([t + delay, key, t, items])
		while not queue.is_empty() and int(queue[0][0]) <= t:
			var q: Array = queue.pop_front()
			client.load_lane(q[1], q[2], q[3])
			if watch >= 0 and t >= 215 and t <= 240 and (q[3] as PackedInt64Array).has(watch):
				print("   t%d read of %d from t%d: %s" % [t, q[1], q[2], q[3]])
		client.step_to(t)
		var g := _at(game)
		var c := _at(client)
		if watch >= 0 and t >= 215 and t <= 240:
			print("   t%d uid %d game %s client %s" % [t, watch, g.get(watch), c.get(watch)])
		for u: int in g:
			if not c.has(u) or c[u] != g[u]:
				differ += 1
				var bk := int(g[u][0]) if c.has(u) and int(c[u][0]) == int(g[u][0]) else -1
				by_lane[bk] = int(by_lane.get(bk, 0)) + 1
				if first == "":
					first = "t%d uid %d game %s client %s" % [t, u, g[u], c.get(u)]
		for u: int in c:
			if not g.has(u):
				differ += 1
				if first == "":
					first = "t%d uid %d gone in the game, client %s" % [t, u, c[u]]
	if OS.has_environment("TJ_DEBUG") or split:
		print("%s video late %d/%d%s: differ %d first %s by lane %s" % [name, delay, period, " (with the splitter, no crossing hints: diagnostic)" if split else "", differ, first, by_lane])
	if split:
		return
	check(differ == 0, "%s: video scene, reads %d ticks late every %d: %d item-ticks the client has otherwise than the game (first %s)" % [name, delay, period, differ, first])


## A belt coming onto the first tile of another from the side, nothing behind that tile: Factorio makes the tile a
## curve and the side belt feeds it, both its lanes on into their own lanes (not a side-load onto the near lane). The
## bridge sends the game's shape; the simulation must link the side belt's lanes to the curve by geometry (next 0) and
## keep each lane's items on its own lane.
func _first_tile(name: String, ctor: Callable) -> void:
	var sim: Object = ctor.call()
	sim.edge_mode = BeltSim.EDGE_RUN_OFF
	var e := Vector2i(1, 0)
	var s := Vector2i(0, 1)
	for line in [1, 2]:
		for r in 3:
			_vset(sim, (VID_V + r) * 8 + line, _vmeta(Vector2i(3, r), s, s, line), 0)
		_vset(sim, (VID_M + 3) * 8 + line, _vmeta(Vector2i(3, 3), s, e, line), 0)
		for x in range(4, 8):
			_vset(sim, (VID_M + x) * 8 + line, _vmeta(Vector2i(x, 3), e, e, line), 0)
	var uid := 1
	var line_of := {}
	for r in range(2, -1, -1):
		for line in [1, 2]:
			var items := PackedInt64Array()
			for p in [0, 64, 128, 192]:
				items.append_array([uid, 2 + uid % 2, p, 1])
				line_of[uid] = line
				uid += 1
			sim.load_lane((VID_V + r) * 8 + line, 100, items)
	var wrong := 0
	var on_m := 0
	for t in range(101, 241):
		sim.step_to(t)
		var now := _at(sim)
		for u: int in now:
			var key := int(now[u][0])
			var unit := _unit(key)
			if unit >= VID_M + 3 and unit <= VID_M + 7:
				on_m += 1
				if key % 8 != int(line_of[u]):
					wrong += 1
	check(on_m > 0 and wrong == 0, "%s: side belt onto a first tile (a curve): %d of %d item-ticks on the other lane than they came on" % [name, wrong, on_m])


## The client's settings for its simulation (belt_items.gd's Job), so the reads go through what they go through live.
func _live(sim: Object) -> void:
	sim.head_move = BeltItems.State.head_move
	sim.read_bound = BeltItems.Job.read_apply
	sim.read_conserve = BeltItems.Job.read_conserve
	sim.read_forward = BeltItems.Job.read_forward
	sim.shift_keep = BeltItems.Job.shift_keep
	sim.read_skip_same = BeltItems.Job.read_skip_same
	sim.take_first = BeltItems.Job.take_first
	sim.set("take_line", BeltItems.Job.take_line)
	sim.set("take_edge", BeltItems.Job.take_edge)
	sim.set("rescue_seen", BeltItems.Job.rescue_seen)
	sim.set("read_age", BeltItems.Job.read_age)


static func _unit(key: int) -> int:
	return (key - 1) >> 3
