extends SceneTree
## B5 / L1: the rail planner's obstacle avoidance (rail_obstacles.gd, rail_planner.gd), Factorio's
## build-with-obstacle-avoidance (Ctrl + left mouse): with it the planner's path goes round the trees,
## rocks, buildings, cliffs and water the client knows of and is built as ghosts; without it the path
## is as before. Also the chunk tiles kept until the chunk changes, an entity reaching over a chunk's
## edge, elevated rails passing over, no way round (the plain path, red), and --rail-avoid=off.
## And Shift on rail of the other level: the path joins it with a ramp and supports (--rail-shift-layers).
##   godot --headless --audio-driver Dummy --path client -s res://tests/rail_avoid_test.gd
## Prints "RAIL AVOID FAILS: 0" when all pass; quits with 1 otherwise.

const ProtoDB := preload("res://scripts/world/protos.gd")
const TestEnv := preload("res://tests/test_env.gd")

## Loaded once the autoloads are up (they name Bridge).
var RailPlanner: Script
var RailObstacles: Script
var WorldMirror: Script


## What rail_obstacles.gd reads of world.gd's chunks: their records, tiles and content revision.
class FakeChunk:
	var entities := {}
	var content_rev := 0
	var tile_ids := PackedInt32Array()


class FakeWorld:
	var chunks := {}
	var protos := ProtoDB.new()
	var rec_class: Variant  # world.gd's Rec
	var _next := 1

	func chunk(c: Vector2i) -> FakeChunk:
		if not chunks.has(c):
			var cv := FakeChunk.new()
			cv.tile_ids.resize(32 * 32)
			cv.tile_ids.fill(1)
			chunks[c] = cv
		return chunks[c]

	func add(name: String, pos: Vector2, dir := 0) -> Object:
		var r: Object = rec_class.new()
		r.unit = _next
		r.key = _next
		_next += 1
		r.proto_id = protos.entities_by_name[name].id
		r.pos = pos
		r.dir = dir
		var c := Vector2i(floori(pos.x / 32.0), floori(pos.y / 32.0))
		r.chunk = c
		var cv := chunk(c)
		cv.entities[r.key] = r
		cv.content_rev += 1
		return r

	func water(t: Vector2i) -> void:
		var c := Vector2i(floori(t.x / 32.0), floori(t.y / 32.0))
		var cv := chunk(c)
		cv.tile_ids[(t.y - c.y * 32) * 32 + (t.x - c.x * 32)] = 2
		cv.content_rev += 1

	## What rail_planner.gd's _blocked asks: the entity whose selection box holds the point.
	func pick(at: Vector2) -> Object:
		for cv: FakeChunk in chunks.values():
			for r in cv.entities.values():
				var p: ProtoDB.EntityProto = protos.entity(r.proto_id)
				if Rect2(r.pos + p.box_min, p.box_max - p.box_min).has_point(at):
					return r
		return null


class FakeModel:
	var item_uses := {"rail": {"r": ["rail-support", 1]}}


class FakeUi:
	var model := FakeModel.new()

	func build_slot() -> int:
		return 0


class FakeHud:
	var ui := FakeUi.new()
	var counts := {"rail": 100, "rail-support": 5}
	var said: Array = []

	func count_of(item: String) -> int:
		return int(counts.get(item, 0))

	func show_message(text: String) -> void:
		said.append(text)


## What rail_planner.gd reads of player_input.gd.
class FakePi extends Node:
	var hud := FakeHud.new()
	var world
	var avatar = null
	var cursor_item := "rail"
	var cursor_quality := "normal"

	func _in_reach(_pos: Vector2, _size: Vector2i) -> bool:
		return true


var fails := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _world() -> FakeWorld:
	var w := FakeWorld.new()
	w.rec_class = WorldMirror.get("Rec")
	w.protos.add_entities([
		[1, "straight-rail", "straight-rail", -1, -1, 1, 1, 0, 0, 0, 2, 2],
		[2, "tree-01", "tree", -0.9, -2.2, 0.9, 0.6, 0, 0, 0, 1, 1],
		[3, "stone-furnace", "furnace", -1, -1, 1, 1, 0, 0, 0, 2, 2],
		[4, "assembling-machine-1", "assembling-machine", -1.5, -1.5, 1.5, 1.5, 0, 0, 0, 3, 3],
		[5, "cliff", "cliff", -1.5, -1.5, 1.5, 1.5, 0, 0, 0, 4, 4],
		[6, "iron-ore", "resource", -0.5, -0.5, 0.5, 0.5, 0, 0, 0, 1, 1],
		[7, "entity-ghost", "entity-ghost", -0.5, -0.5, 0.5, 0.5, 0, 0, 0, 1, 1],
		[8, "elevated-straight-rail", "elevated-straight-rail", -1, -1, 1, 1, 0, 0, 0, 2, 2],
		[9, "rail-support", "rail-support", -2, -2, 2, 2, 0, 0, 0, 4, 4],
	])
	w.protos.add_tiles([[1, "grass-1", 60, 90, 30], [2, "water", 50, 80, 120]])
	for c in [Vector2i(0, 0), Vector2i(0, -1), Vector2i(-1, -1), Vector2i(-1, 0), Vector2i(0, -2), Vector2i(-1, -2)]:
		w.chunk(c)
	return w


## Every tile a path's ground pieces cover (rail_obstacles.gd's tiles of each piece).
func _tiles(path: Array) -> Dictionary:
	var out := {}
	var ext: Dictionary = RailPlanner.data()["ext"]
	for p: Dictionary in path:
		var at: Array = p["ext"]
		for off: Vector2i in RailObstacles.tiles_of(int(at[1]), int(at[2]), ext[str(at[1])][int(at[2])]):
			out[Vector2i(at[0]) + off] = true
	return out


## Whether each piece is one of Factorio's extensions from the end before it, and where it ends.
func _joined(path: Array, start: Vector2i, dir: int) -> Array:
	var ext: Dictionary = RailPlanner.data()["ext"]
	var at := start
	var d := dir
	var ok := true
	for p: Dictionary in path:
		var found := false
		for e: Array in ext[str(d)]:
			if str(e[0]) == str(p["name"]).trim_prefix("elevated-") and int(e[1]) == int(p["dir"]) \
					and at + Vector2i(int(e[2]), int(e[3])) == p["pos"]:
				found = true
		ok = ok and found
		at = p["end"][0]
		d = p["end"][1]
	return [ok, at]


## Whether a path over a ramp hangs together from an end on `layer`, piece by piece, and where it ends:
## [joined, end, direction, layer, ramps].
func _joined_layers(path: Array, start: Vector2i, dir: int, layer: int) -> Array:
	var ext: Dictionary = RailPlanner.data()["ext"]
	var at := start
	var d := dir
	var ramps := 0
	for p: Dictionary in path:
		var name := str(p["name"])
		var ok := false
		if name == "rail-ramp":
			# One of the ramp's ends (Factorio's table) faces back at the way so far, the other is the way on.
			var ends: Array = RailPlanner.ends_of(name, p["pos"], int(p["dir"]))
			for i in 2:
				if ends[i][0] == at and int(ends[i][1]) == posmod(d + 8, 16) and int(ends[i][2]) == layer:
					ok = ends[1 - i][0] == p["end"][0] and int(ends[1 - i][1]) == int(p["end"][1])
			layer = 1 - layer
			ramps += 1
		else:
			for e: Array in ext[str(d)]:
				if name == ("elevated-" if layer == 1 else "") + str(e[0]) and int(e[1]) == int(p["dir"]) \
						and at + Vector2i(int(e[2]), int(e[3])) == p["pos"]:
					ok = true
		if not ok:
			return [false, at, d, layer, ramps]
		at = p["end"][0]
		d = p["end"][1]
	return [true, at, d, layer, ramps]


## Shift on rail of the other level.
func _layers(bridge: Node) -> void:
	var start := Vector2i(1, 0)
	var w := _world()
	# An elevated line to the east, its free end facing south at (21, -58), and a ground line to the west, its
	# end at (-19, -58).
	for i in 4:
		w.add("elevated-straight-rail", Vector2(21, -59 - i * 2))
		w.add("straight-rail", Vector2(-19, -59 - i * 2))
	var fpi := FakePi.new()
	fpi.world = w
	var planner: Node3D = RailPlanner.new()
	planner.pi = fpi
	get_root().add_child(planner)
	var rails := func() -> Array: return planner.path.filter(func(p): return str(p["name"]) != "rail-support")
	var supports := func() -> Array: return planner.path.filter(func(p): return str(p["name"]) == "rail-support")

	# Up: from the ground onto the elevated end, straight into it.
	planner.anchor = {"pos": start, "dir": 0, "layer": 0}
	var over := Vector2(21.4, -57.6)
	var t0 := Time.get_ticks_usec()
	planner.update("rail", true, over, true, RailPlanner.MODE_NORMAL, true)
	var up_ms := (Time.get_ticks_usec() - t0) / 1000.0
	var up: Array = rails.call()
	var j := _joined_layers(up, start, 0, 0)
	check(bool(j[0]) and j[1] == Vector2i(21, -58) and int(j[2]) == 0 and int(j[3]) == 1 and int(j[4]) == 1,
		"Shift on an elevated rail's end: one ramp up and onto the end, joined (%.1f ms): %s %s" % [up_ms, j, up.map(func(p): return p["name"])])
	check(planner.path.all(func(p): return str(p["state"]) == "ghost") and planner.path_end == {"pos": Vector2i(21, -58), "dir": 0, "layer": 1},
		"all ghosts, the planner goes on from the join: %s" % [planner.path_end])
	var held: Array = supports.call()
	check(held.size() >= 2, "with supports: %s" % [held.map(func(s): return s["pos"])])
	# A support standing where one would go does for it.
	if not held.is_empty():
		w.add("rail-support", Vector2(held[-1]["pos"]) + Vector2(1, 1))
	planner.anchor = {"pos": start, "dir": 0, "layer": 0, "again": 1}
	planner.update("rail", true, over, true, RailPlanner.MODE_NORMAL, true)
	check(supports.call().size() == held.size() - 1, "none where a support already stands: %s" % [supports.call().map(func(s): return s["pos"])])
	# A furnace under the deck is no matter; where a support would stand, that one goes elsewhere.
	if held.size() >= 2:
		var spot := Vector2(held[0]["pos"])
		var furnace: Object = w.add("stone-furnace", spot)
		planner.anchor = {"pos": start, "dir": 0, "layer": 0, "again": 3}
		planner.update("rail", true, over, true, RailPlanner.MODE_NORMAL, true)
		var moved: Array = supports.call()
		check(not moved.is_empty() and moved.all(func(s): return Vector2(s["pos"]).distance_to(spot) > 1.5)
			and planner.path.all(func(p): return str(p["state"]) == "ghost"),
			"a furnace in a support's place: the support beside it, nothing red: %s, furnace at %s" % [moved.map(func(s): return s["pos"]), spot])
		w.chunk(furnace.chunk).entities.erase(furnace.key)
		w.chunk(furnace.chunk).content_rev += 1
		# Another line's support beside the track doesn't hold it: the path still has its own, clear of that one.
		var side: Object = w.add("rail-support", spot + Vector2(2.5, 0))
		planner.anchor = {"pos": start, "dir": 0, "layer": 0, "again": 4}
		planner.update("rail", true, over, true, RailPlanner.MODE_NORMAL, true)
		var beside: Array = supports.call()
		check(beside.size() >= held.size() - 1
			and beside.all(func(s): return maxf(absf(s["pos"].x - side.pos.x), absf(s["pos"].y - side.pos.y)) >= 2.78),
			"another line's support beside it: its own stay, out of that one's way: %s, the other at %s" % [beside.map(func(s): return s["pos"]), side.pos])
		w.chunk(side.chunk).entities.erase(side.key)
		w.chunk(side.chunk).content_rev += 1
	# The elevated rail is drawn high: the cursor on it is over ground further off.
	planner.update("rail", true, Vector2(21, -66.5), true, RailPlanner.MODE_NORMAL, true, over)
	check(planner.path_end.get("pos") == Vector2i(21, -58) and int(planner.path_end.get("layer", 0)) == 1,
		"looked for at the deck's height: %s" % [planner.path_end])
	# The click builds it as ghosts.
	bridge.capture = []
	planner.click("rail", over, true)
	var cmds: Array = (bridge.capture as Array).map(func(s): return JSON.parse_string(s))
	bridge.capture = []
	var cmd: Dictionary = cmds[-1] if not cmds.is_empty() else {}
	check(cmd.get("t") == "rails" and int(cmd.get("ghost", 0)) == 1
		and (cmd.get("l", []) as Array).filter(func(p): return str(p[0]) == "rail-ramp").size() == 1,
		"the click sends the ramp and the rest as ghosts: %s" % [cmd])

	# Without Shift, or with Shift elsewhere, or before the force has elevated rails: on the ground as before.
	var level := func() -> bool: return planner.path.all(func(p): return not str(p["name"]).begins_with("elevated-") and str(p["name"]) != "rail-ramp")
	planner.anchor = {"pos": start, "dir": 0, "layer": 0}
	planner.target_layer = 0
	planner.update("rail", true, over, true)
	check(not planner.path.is_empty() and level.call(), "without Shift: on the ground, as before")
	planner.update("rail", true, Vector2(1, -20), true, RailPlanner.MODE_NORMAL, true)
	check(rails.call().size() == 10 and level.call(), "Shift away from such a rail: the plain path, ghosts")
	fpi.hud.ui.model.item_uses["rail"]["r"][1] = 0
	planner.update("rail", true, over, true, RailPlanner.MODE_NORMAL, true)
	check(level.call(), "no elevated rails researched: on the ground")
	planner.anchor["again"] = 1
	fpi.hud.ui.model.item_uses["rail"]["r"][1] = 1
	RailPlanner.shift_layers = false
	planner.clear()
	planner.anchor = {"pos": start, "dir": 0, "layer": 0, "again": 2}
	planner.update("rail", true, over, true, RailPlanner.MODE_NORMAL, true)
	check(level.call(), "--rail-shift-layers=off: on the ground")
	RailPlanner.shift_layers = true
	# Too near for a ramp: the plain path.
	w.add("elevated-straight-rail", Vector2(1, -9))
	t0 = Time.get_ticks_usec()
	planner.update("rail", true, Vector2(1, -8), true, RailPlanner.MODE_NORMAL, true)
	var none_ms := (Time.get_ticks_usec() - t0) / 1000.0
	check(not planner.path.is_empty() and level.call(), "nearer than a ramp is long: the plain path: %s" % [rails.call().map(func(p): return p["name"])])

	# Down: from an elevated end onto the ground line.
	planner.anchor = {"pos": start, "dir": 0, "layer": 1}
	planner.target_layer = 1
	t0 = Time.get_ticks_usec()
	planner.update("rail", true, Vector2(-19, -58), true, RailPlanner.MODE_NORMAL, true)
	var down_ms := (Time.get_ticks_usec() - t0) / 1000.0
	j = _joined_layers(rails.call(), start, 0, 1)
	check(bool(j[0]) and j[1] == Vector2i(-19, -58) and int(j[2]) == 0 and int(j[3]) == 0 and int(j[4]) == 1,
		"from elevated onto a ground rail: one ramp down, joined (%.1f ms): %s" % [down_ms, j])
	# A joint in the line may be joined either way; from the north it is met going south.
	planner.anchor = {"pos": Vector2i(-19, -110), "dir": 8, "layer": 1}
	planner.update("rail", true, Vector2(-19, -62), true, RailPlanner.MODE_NORMAL, true)
	j = _joined_layers(rails.call(), Vector2i(-19, -110), 8, 1)
	check(bool(j[0]) and j[1] == Vector2i(-19, -62) and int(j[2]) == 8, "onto a joint from the other side: %s" % [j])
	# A rail end off to the side facing the start's way: two wide turns, well within the steps a search has.
	var turning: Array = RailPlanner.find_path_to_layer(start, 0, 0, {"pos": Vector2i(61, -60), "layer": 1, "dirs": PackedInt32Array([0])})
	j = _joined_layers(turning, start, 0, 0)
	check(bool(j[0]) and j[1] == Vector2i(61, -60) and int(j[2]) == 0 and int(j[3]) == 1 and int(j[4]) == 1, "a way with turns is found: %s" % [j])
	# The longest a search can take: a rail end off the rails' grid, which no path meets.
	t0 = Time.get_ticks_usec()
	var lost: Array = RailPlanner.find_path_to_layer(start, 0, 0, {"pos": Vector2i(60, -60), "layer": 1, "dirs": PackedInt32Array([0])})
	var lost_ms := (Time.get_ticks_usec() - t0) / 1000.0
	check(lost.is_empty(), "no way there: nothing")
	print("rail layers: up %.1f ms, down %.1f ms, too near %.1f ms, given up %.1f ms" % [up_ms, down_ms, none_ms, lost_ms])
	planner.queue_free()
	fpi.free()


## The cursor's quality goes with `rails` and `throw` (`q`), none for normal.
func _hand_quality(planner: Node3D, fpi: FakePi, bridge: Node, start: Vector2i) -> void:
	var aim: Object = load("res://scripts/player/capsule_aim.gd").new()
	aim.pi = fpi
	for quality in ["rare", "normal"]:
		fpi.cursor_quality = quality
		var want: String = quality if quality != "normal" else ""
		bridge.capture = []
		planner.path = [{"name": "straight-rail", "pos": start, "dir": 0, "state": "ok"}]
		planner.path_end = {"pos": start, "dir": 0, "layer": 0}
		planner.build("rail", false)
		fpi.cursor_item = "grenade"
		aim._next_msec = 0
		aim.hold("grenade", Vector2.ZERO, 0.0)
		fpi.cursor_item = "rail"
		for sent: String in bridge.capture:
			var cmd: Dictionary = JSON.parse_string(sent)
			check(str(cmd.get("q", "")) == want, "`%s` with a %s cursor carries its quality: %s" % [cmd.get("t"), quality, cmd])
		check((bridge.capture as Array).size() == 2, "both commands went: %s" % [bridge.capture])
	bridge.capture = []
	aim.free()


func _initialize() -> void:
	TestEnv.isolate("rail_avoid_test")
	_run.call_deferred()


func _run() -> void:
	RailPlanner = load("res://scripts/player/rail_planner.gd")
	RailObstacles = load("res://scripts/player/rail_obstacles.gd")
	WorldMirror = load("res://scripts/world/world.gd")
	var start := Vector2i(1, 0)

	# A straight piece north from (1, 0) covers the 2 x 2 tiles in front of it, not those behind.
	var north: Array = RailPlanner.data()["ext"]["0"]
	var straight_i := -1
	for i in north.size():
		if str(north[i][0]) == "straight-rail":
			straight_i = i
	var cover: Array = RailObstacles.tiles_of(0, straight_i, north[straight_i])
	cover.sort()
	check(cover == [Vector2i(-1, -2), Vector2i(-1, -1), Vector2i(0, -2), Vector2i(0, -1)],
		"a straight rail north of an end covers the 2 x 2 tiles in front of it (from the end at (1, 0): x 0-1, y -2..-1): %s" % [cover])

	# A tree on the line: the plain path goes through it, the avoiding one round it.
	var w := _world()
	var ob: RefCounted = RailObstacles.new(w)
	w.add("tree-01", Vector2(1.5, -9.5))
	w.add("iron-ore", Vector2(0.5, -4.5))
	w.add("entity-ghost", Vector2(1.5, -6.5))
	ob.begin()
	check(ob.blocked(Vector2i(1, -10)) and not ob.blocked(Vector2i(1, -11)) and not ob.blocked(Vector2i(1, -12)),
		"a tree blocks its foot's tile, not the tiles its crown (selection box) reaches over")
	check(not ob.blocked(Vector2i(0, -5)) and not ob.blocked(Vector2i(1, -7)), "ore and ghosts are no obstacles")
	var plain: Array = RailPlanner.find_path(start, 0, 0, Vector2(1, -20))
	check(plain.size() == 10 and plain.all(func(p): return p["name"] == "straight-rail") and _tiles(plain).has(Vector2i(1, -10)),
		"without avoidance the path is as before: 10 straight rails, through the tree")
	var t0 := Time.get_ticks_usec()
	var round_tree: Array = RailPlanner.find_path(start, 0, 0, Vector2(1, -20), ob)
	var ms := (Time.get_ticks_usec() - t0) / 1000.0
	var j := _joined(round_tree, start, 0)
	check(not round_tree.is_empty() and not _tiles(round_tree).has(Vector2i(1, -10)) and bool(j[0])
		and Vector2(j[1]).distance_to(Vector2(1, -20)) <= 1.2 and round_tree.any(func(p): return str(p["name"]).begins_with("curved")),
		"with avoidance it bends round the tree, every piece one of Factorio's extensions, to the cursor (%.1f ms): %s"
		% [ms, round_tree.map(func(p): return p["name"])])

	# Water, a building and a cliff on the line.
	var w2 := _world()
	var ob2: RefCounted = RailObstacles.new(w2)
	for x in range(0, 2):
		w2.water(Vector2i(x, -8))
	w2.add("stone-furnace", Vector2(1, -18))
	w2.add("cliff", Vector2(-1, -28))
	ob2.begin()
	check(ob2.blocked(Vector2i(0, -8)) and ob2.blocked(Vector2i(0, -19)) and ob2.blocked(Vector2i(1, -18))
		and ob2.blocked(Vector2i(0, -29)) and not ob2.blocked(Vector2i(2, -18)),
		"water, a 2 x 2 furnace and a cliff block their tiles")
	t0 = Time.get_ticks_usec()
	var round_all: Array = RailPlanner.find_path(start, 0, 0, Vector2(1, -44), ob2)
	var all_ms := (Time.get_ticks_usec() - t0) / 1000.0
	var hit := _tiles(round_all).keys().filter(func(t): return ob2.blocked(t))
	check(not round_all.is_empty() and hit.is_empty() and Vector2(_joined(round_all, start, 0)[1]).distance_to(Vector2(1, -44)) <= 1.2,
		"round water, a building and a cliff to the cursor (%.1f ms): %d pieces, blocked tiles crossed %s" % [all_ms, round_all.size(), hit])
	check(RailPlanner.find_path(start, 0, 0, Vector2(0.5, -18.5), ob2).is_empty(), "the cursor on the furnace: no way (the search doesn't start)")

	# An assembler in chunk (0, 0) reaching over its north edge into chunk (0, -1).
	var w3 := _world()
	var ob3: RefCounted = RailObstacles.new(w3)
	w3.add("assembling-machine-1", Vector2(10.5, 0.5))
	ob3.begin()
	check(ob3.blocked(Vector2i(10, -1)) and ob3.blocked(Vector2i(9, 1)) and not ob3.blocked(Vector2i(10, -2)),
		"an entity reaching over a chunk's edge blocks the neighbour's tiles too")
	# Kept until the chunk changes: a tree added without the chunk's revision moving isn't seen.
	check(not ob3.blocked(Vector2i(20, -20)), "a free tile")
	var tree: Object = w3.add("tree-01", Vector2(20.5, -19.5))
	ob3.begin()
	check(ob3.blocked(Vector2i(20, -20)), "a tree added (content_rev moved) is seen at the next search")
	w3.chunk(Vector2i(0, -1)).entities.erase(tree.key)
	ob3.begin()
	check(ob3.blocked(Vector2i(20, -20)), "with the revision unchanged the chunk's tiles are kept")
	w3.chunk(Vector2i(0, -1)).content_rev += 1
	ob3.begin()
	check(not ob3.blocked(Vector2i(20, -20)), "and worked out again once it moves")
	# A chunk the client doesn't hold is free, until it comes.
	check(not ob3.blocked(Vector2i(100, 100)), "a chunk not held is free")
	var far := w3.chunk(Vector2i(3, 3))
	far.tile_ids.fill(2)
	ob3.begin()
	check(ob3.blocked(Vector2i(100, 100)), "and seen once it is held")

	# Elevated rails pass over: the avoiding search on the elevated layer is the plain one.
	var up_plain: Array = RailPlanner.find_path(start, 0, 1, Vector2(1, -20))
	var up_avoid: Array = RailPlanner.find_path(start, 0, 1, Vector2(1, -20), ob)
	check(up_avoid.size() == up_plain.size() and up_avoid.size() == 10 and str(up_avoid[0]["name"]) == "elevated-straight-rail",
		"elevated rails go straight over the tree with avoidance too")

	# The planner (rail_planner.gd update and build), as player_input drives it.
	var fpi := FakePi.new()
	fpi.world = w
	var planner: Node3D = RailPlanner.new()
	planner.pi = fpi
	get_root().add_child(planner)
	var bridge: Node = get_root().get_node("Bridge")
	bridge.capture = []
	planner.anchor = {"pos": start, "dir": 0, "layer": 0}
	planner.update("rail", true, Vector2(1, -20), false)
	var states_plain: Array = planner.path.map(func(p): return str(p["state"]))
	check(planner.path.size() == 10 and planner.path_mode == RailPlanner.MODE_NORMAL and states_plain.has("ok"),
		"a click's path (no Ctrl): the straight one, paid for where it can be: %s" % [states_plain])
	planner.update("rail", true, Vector2(1, -20), false, RailPlanner.MODE_AVOID)
	var avoid_path: Array = planner.path.duplicate()
	check(planner.path_mode == RailPlanner.MODE_AVOID and not _tiles(avoid_path).has(Vector2i(1, -10))
		and avoid_path.all(func(p): return str(p["state"]) == "ghost"),
		"Ctrl held: the path goes round the tree, every piece a ghost (as ghost build mode): %s"
		% [avoid_path.map(func(p): return [p["name"], p["state"]])])
	check(planner.takes_ctrl_click("rail", Vector2(1, -20)) and not planner.takes_ctrl_click("iron-plate", Vector2(1, -20)),
		"an anchored planner takes Ctrl+click (not a fast transfer); without rails in hand it doesn't")
	planner.click("rail", Vector2(1, -20), false)
	var cmds: Array = (bridge.capture as Array).map(func(s): return JSON.parse_string(s))
	bridge.capture = []
	var rails: Dictionary = cmds[-1] if not cmds.is_empty() else {}
	check(rails.get("t") == "rails" and int(rails.get("ghost", 0)) == 1 and (rails.get("l", []) as Array).size() == avoid_path.size(),
		"the click builds the avoiding path as ghosts (`rails` ghost 1): %s" % [rails])
	# No way round (the cursor in a lake): the plain path, red over the water.
	var lake := _world()
	for y in range(-46, -33):
		for x in range(-5, 8):
			lake.water(Vector2i(x, y))
	fpi.world = lake
	planner.obstacles = null
	planner.anchor = {"pos": start, "dir": 0, "layer": 0}
	planner.update("rail", true, Vector2(1, -40), false, RailPlanner.MODE_AVOID)
	var lake_states: Array = planner.path.map(func(p): return str(p["state"]))
	check(planner.path.size() == 20 and lake_states.has("bad") and lake_states.slice(0, 16).all(func(s): return s == "ghost"),
		"no way round: the plain path, red where it runs into the lake: %s" % [lake_states])
	planner.click("rail", Vector2(1, -40), false)
	check((bridge.capture as Array).is_empty() and fpi.hud.said.has("Can't build the rails there"), "a red path isn't built")
	# None in the search's budget (water across eight chunks, the cursor beyond it): given up, and
	# the next search, the cursor a tile on, reuses the pieces' answers.
	var wall := _world()
	for y in range(-40, -33):
		for x in range(-128, 128):
			wall.water(Vector2i(x, y))
	fpi.world = wall
	planner.obstacles = null
	planner.anchor = {"pos": start, "dir": 0, "layer": 0}
	t0 = Time.get_ticks_usec()
	planner.update("rail", true, Vector2(1, -50), false, RailPlanner.MODE_AVOID)
	var wall_ms := (Time.get_ticks_usec() - t0) / 1000.0
	var wall_states: Array = planner.path.map(func(p): return str(p["state"]))
	t0 = Time.get_ticks_usec()
	planner.update("rail", true, Vector2(2, -50), false, RailPlanner.MODE_AVOID)
	var again_ms := (Time.get_ticks_usec() - t0) / 1000.0
	print("rail avoid: round the tree %.1f ms, round three %.1f ms, given up %.1f ms, the next tile %.1f ms" % [ms, all_ms, wall_ms, again_ms])
	check(wall_states.has("bad") and wall_states.size() == 25, "given up: the plain path, red over the water: %s" % [wall_states])
	check(again_ms < wall_ms, "the next search reuses the pieces' answers: %.1f ms after %.1f ms" % [again_ms, wall_ms])
	# --rail-avoid=off: Ctrl changes nothing.
	fpi.world = w
	planner.anchor = {"pos": start, "dir": 0, "layer": 0}
	RailPlanner.avoid_on = false
	planner.update("rail", true, Vector2(1, -20), false, RailPlanner.MODE_AVOID)
	var off_names: Array = planner.path.map(func(p): return p["name"])
	check(planner.path_mode == RailPlanner.MODE_NORMAL and off_names.size() == 10 and not planner.takes_ctrl_click("rail", Vector2(1, -20)),
		"--rail-avoid=off: the Ctrl path is the plain one and Ctrl+click stays a fast transfer: %s" % [off_names])
	RailPlanner.avoid_on = true
	_hand_quality(planner, fpi, bridge, start)
	planner.queue_free()
	fpi.free()

	_layers(bridge)

	print("RAIL AVOID FAILS: ", fails)
	TestEnv.clean()
	quit(1 if fails > 0 else 0)
