extends Node3D
## Factorio 2.x's rail planner: with rails in the cursor, Factorio's green arrows mark the free rail
## ends near the cursor, and a click on (or near) one anchors the planner there; from then on the path of straight, half-diagonal and curved pieces
## from the anchor to the cursor is drawn translucent (blue past the rails you have: those become
## ghosts, red where something is in the way), and a click (or letting go of a drag) builds it and
## moves the anchor to its end. Toggle rail layer (G) lifts the path onto elevated rails with a
## ramp, and elevated paths get their supports. Right click or Q drops the anchor.
##
## The geometry is Factorio's own (client/data/rail_extensions.json, read from the game's
## LuaRailEnd.get_rail_extensions), so every piece joins where the game says; the mod builds the
## pieces (`rails`) and makes ghosts of what the character can't pay for or reach.
##
## B5 / L1: with Ctrl held (Factorio's build-with-obstacle-avoidance, Ctrl + left mouse) the path goes
## round what the client knows stands in the way on the ground (rail_obstacles.gd: entities, cliffs,
## water) and is all ghosts, "the same as ghost build mode, but trees, rocks, and cliffs are avoided"
## (core.cfg). Where no such way is found in the search's budget the plain path shows, red where
## blocked. --rail-avoid=off: Ctrl does nothing to the path and a Ctrl+click is the fast transfer.
##
## With Shift held (ghosts; Ctrl+Shift too) and the cursor on rail of the other layer, the path joins that
## rail, with the ramp and the supports it needs (wiki, Railway: holding Shift and targeting rail on the
## other level places the ramps and supports needed to reach it). Too near for a ramp, or not on
## such a rail: the path as without it. --rail-shift-layers=off: Shift only makes ghosts.

const Switches := preload("res://scripts/switches.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const RailObstacles := preload("res://scripts/player/rail_obstacles.gd")
const WorldMirror := preload("res://scripts/world/world.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")
const Visuals := preload("res://scripts/world/visuals.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const GhostShader := preload("res://shaders/ghost.gdshader")
const ItemIcons := preload("res://scripts/world/item_icons.gd")
const GroundHeight := preload("res://scripts/world/ground_height.gd")
const Wire := preload("res://scripts/util/wire.gd")
const ActionSounds := preload("res://scripts/player/action_sounds.gd")

const DATA_PATH := "res://data/rail_extensions.json"
## Rails each piece costs (items_to_place_this, checked in 2.1.23).
const COST := {"straight-rail": 1, "half-diagonal-rail": 2, "curved-rail-a": 3, "curved-rail-b": 3}
const MAX_EXPANSIONS := 6000
## The search for a way onto a rail of the other layer. It must meet the rail's end exactly, so where there is no
## way it may use all its steps, in one frame, each time the cursor comes to another such rail: no more of them than
## the plain search has, which then follows in the same frame. (It counts in the turns and the ramp still to come, so twice as many would find hardly more.)
const LAYER_EXPANSIONS := MAX_EXPANSIONS
const LAYER_WEIGHT := 1.2
## The obstacle-avoiding search's budget and its heuristic's weight (a weighted A*: it heads for the
## cursor more eagerly, so a way round a few obstacles takes far fewer steps, and a search with no
## way round gives up sooner; each step also asks rail_obstacles.gd of every piece it tries).
const AVOID_EXPANSIONS := 2500
const AVOID_WEIGHT := 1.5
## The planner plans this far from its rail end at most (the path to a cursor further off isn't drawn).
const MAX_REACH := 120.0
const MAX_PIECES := 120
## Pieces further from the character than its build distance become ghosts, measured to the nearest edge of the two
## tiles a rail lies on, as the mod measures (rail_planner.lua).
const RAIL_TILES := Vector2i(2, 2)
## A free rail end this close to the cursor is snapped to when anchoring.
const SNAP := 2.5
## Elevated rails need a support within its range (rail-support: 11 tiles; checked in 2.1.23):
## one goes at a rail end every SUPPORT_STEP tiles of track.
const SUPPORT_STEP := 14.0
## A support of the same track standing this close to where a joining path would put one does its work.
const SUPPORT_NEAR := 4.0
## The most track between two supports when something is in the way (each holds 11 tiles either side, a piece is
## up to 5 long).
const SUPPORT_SPAN := 17.0
## Factorio's rail planner arrows (utility sprites, read from the install): 82 x 44 px at scale 0.5,
## pointing north in the picture. Free ends within ARROW_RADIUS of the cursor get one.
const ARROW_FILES := {"free": "rail-planner-indication-arrow.png", "anchored": "rail-planner-indication-arrow-anchored.png"}
const ARROW_SIZE := Vector2(82.0, 44.0) / 64.0
const ARROW_RADIUS := 16.0
const MAX_ARROWS := 24
## How high elevated rails' ends are drawn (rail-ramp's top).
const ELEVATED_Y := 3.0
const TINTS := {"ok": Color(0.85, 1.0, 0.85, 0.5), "ghost": Color(0.58, 0.68, 1.0, 0.42), "bad": Color(1.0, 0.3, 0.25, 0.5)}
## How the path is built: a click's (MODE_NORMAL), or with obstacle avoidance (MODE_AVOID, Ctrl).
const MODE_NORMAL := 0
const MODE_AVOID := 1

static var _data := {}
static var avoid_on := Switches.on("--rail-avoid")
static var shift_layers := Switches.on("--rail-shift-layers")
static var _native_planner: Object = null

## player_input (world, hud, avatar); untyped to keep the scripts apart.
var pi: Node
## The anchored rail end: {"pos": Vector2i, "dir": int, "layer": 0|1}, or {}.
var anchor := {}
## Toggle rail layer: the path ends on this layer (0 ground, 1 elevated).
var target_layer := 0
## The path to the cursor: [{"name", "pos" (Vector2i), "dir", "state": "ok"|"ghost"|"bad"}], and
## where it ends.
var path: Array = []
var path_end := {}
## The mode the path was planned in (MODE_*): a path that avoided obstacles is built as ghosts.
var path_mode := MODE_NORMAL
## What blocks the ground for obstacle avoidance (made with the world on first use).
var obstacles = null

var _pool: Array[MeshInstance3D] = []
var _arrows: Array[MeshInstance3D] = []
var _arrow_materials := {}
## The arrows shown now: [[pos (Vector2i), dir, layer, "free" | "anchored"], ...].
var arrows: Array = []
var _materials := {}
var _last_goal := Vector2i(1 << 30, 1 << 30)
var _last_anchor := {}
## The ghost mode and the rails held the path's colours were worked out for.
var _last_paying := []
## The last way looked for onto a rail of the other layer, and what was found: the cursor moves over many tiles
## round one rail end.
var _to_key := []
var _to_pieces: Array = []
var _to_chunks := {}
var _to_stamp := []
var _to_supports: Array = []


func _ready() -> void:
	for k in TINTS:
		var m := ShaderMaterial.new()
		m.shader = GhostShader
		m.set_shader_parameter("tint", TINTS[k])
		_materials[k] = m


static func data() -> Dictionary:
	if _data.is_empty():
		var f := FileAccess.open(DATA_PATH, FileAccess.READ)
		if f != null:
			var parsed = JSON.parse_string(f.get_as_text())
			if parsed is Dictionary:
				_data = parsed
	return _data


## The held item is a rail planner (`iuse` "r"): [support entity, elevated allowed] or [].
func use_of(item: String) -> Array:
	var u: Dictionary = pi.hud.ui.model.item_uses.get(item, {})
	return u.get("r", [])


static func base_name(name: String) -> String:
	return name.substr(9) if name.begins_with("elevated-") else name


static func _v(a) -> Vector2i:
	return Vector2i(int(a[0]), int(a[1]))


## The two ends of a rail piece: [[position, end direction, layer], ...].
static func ends_of(name: String, pos: Vector2i, dir: int) -> Array:
	var out: Array = []
	if name == "rail-ramp":
		# Ramps turn in quarter turns: the table has a north-facing one.
		for e in data().get("ramp", []):
			var off := Vector2(float(e[0]), float(e[1]))
			for _t in dir / 4:
				off = Vector2(-off.y, off.x)
			out.append([pos + Vector2i(roundi(off.x), roundi(off.y)), posmod(int(e[2]) + dir, 16), int(e[3])])
		return out
	var layer := 1 if name.begins_with("elevated-") else 0
	var key := "%s/%d" % [base_name(name), dir]
	for e in data().get("ends", {}).get(key, []):
		out.append([pos + _v(e), int(e[2]), layer])
	return out


## Free rail ends of existing rails (and their ghosts) near a point: [[pos, dir, layer], ...]. An
## end is free when no other rail has an end on the same spot facing back at it.
func free_ends(near: Vector2, radius: float) -> Array:
	return rail_ends(near, radius, true)


## Rail ends near a point, [[pos, dir, layer], ...]: only the free ones, or (`free_only` false)
## also the joints where two rails meet, each joint once for each way along the line.
func rail_ends(near: Vector2, radius: float, free_only: bool) -> Array:
	var seen := {}  # "x,y,dir,layer" -> count
	var list: Array = []
	var center := WorldMirror.chunk_of(near)
	for dy in range(-1, 2):
		for dx in range(-1, 2):
			var cv = pi.world.chunks.get(center + Vector2i(dx, dy))
			if cv == null:
				continue
			for r in cv.entities.values():
				var proto: ProtoDB.EntityProto = pi.world.protos.entity(r.proto_id)
				if proto == null:
					continue
				if proto.type == "entity-ghost" and r.extra.has("gh"):
					proto = pi.world.protos.entity(int(r.extra["gh"]))
					if proto == null:
						continue
				if not (ModelLibrary.RAIL_TYPES.has(proto.type) or proto.type == "rail-ramp"):
					continue
				if r.pos.distance_to(near) > radius + 8.0:
					continue
				var at := Vector2i(roundi(r.pos.x), roundi(r.pos.y))
				for e in ends_of(proto.type, at, r.dir):
					var k := "%d,%d,%d,%d" % [e[0].x, e[0].y, e[1], e[2]]
					seen[k] = int(seen.get(k, 0)) + 1
					list.append(e)
	var out: Array = []
	var taken := {}
	for e in list:
		var k := "%d,%d,%d,%d" % [e[0].x, e[0].y, e[1], e[2]]
		var back := "%d,%d,%d,%d" % [e[0].x, e[0].y, posmod(int(e[1]) + 8, 16), e[2]]
		if (free_only and seen.has(back)) or taken.has(k) or Vector2(e[0]).distance_to(near) > radius:
			continue
		taken[k] = true
		out.append(e)
	return out


## The rail end nearest the point within SNAP: a free end, or a joint of an existing line (issue
## #15: a new line forks off it there, as in Factorio). [] when there is no rail near.
func nearest_end(near: Vector2) -> Array:
	var best: Array = []
	var best_d := SNAP
	for e in rail_ends(near, SNAP, false):
		var d := Vector2(e[0]).distance_to(near)
		if d <= best_d:
			best = e
			best_d = d
	return best


## Whether a rail end has another rail's end facing back at it there (a joint, not a free end).
func is_joint(e: Array) -> bool:
	for other in rail_ends(Vector2(e[0]), 0.1, false):
		if other[0] == e[0] and int(other[1]) == posmod(int(e[1]) + 8, 16) and int(other[2]) == int(e[2]):
			return true
	return false


## The way out of the anchor towards the goal: a joint (anchor "fork") is left either way along
## its line, whichever faces the cursor; a free end only one way.
static func anchor_dir(a: Dictionary, goal: Vector2) -> int:
	var dir := int(a["dir"])
	if not a.get("fork", false):
		return dir
	var to := goal - Vector2(a["pos"])
	var ang := -Wire.direction_yaw(dir)
	return dir if Vector2(sin(ang), -cos(ang)).dot(to) >= 0.0 else posmod(dir + 8, 16)


static func _native() -> Object:
	if _native_planner == null and NativeLibrary.ensure() and ClassDB.class_exists(&"RailPlannerNative"):
		var nat: Object = ClassDB.instantiate(&"RailPlannerNative")
		var d := data()
		if not d.is_empty():
			nat.call("set_extensions", d)
		_native_planner = nat
	return _native_planner


## The cheapest path of pieces from an end (position, direction it points along, layer) to within
## a tile of the goal, by A* over Factorio's extensions (RailPlannerNative); [] if none within the search budget.
## With `avoid` (rail_obstacles.gd) a ground path takes no piece over a blocked tile (elevated rails
## pass over the ground's entities, cliffs and water).
static func find_path(start: Vector2i, dir: int, layer: int, goal: Vector2, avoid = null) -> Array:
	var nat := _native()
	if nat == null or not bool(nat.call("has_extensions")):
		return []
	if layer == 1:
		avoid = null
	var use_obstacles := avoid != null
	var budget := AVOID_EXPANSIONS if use_obstacles else MAX_EXPANSIONS
	var weight := AVOID_WEIGHT if use_obstacles else 1.0
	if use_obstacles and avoid is Object and (avoid as Object).has_method("sync_native"):
		avoid.sync_native(nat)
	return nat.call("find_path", start, dir, layer, goal, budget, weight, avoid, use_obstacles)


## The rail of the other layer than the anchor's under the cursor: {"pos", "layer", "dirs": the ways a
## path may arrive there}, or {}. `ground` is the cursor on the ground, `deck` at the height of elevated rails.
func rail_on_other_layer(ground: Vector2, deck: Vector2) -> Dictionary:
	var other := 1 - int(anchor["layer"])
	var near := deck if other == 1 else ground
	var ends := rail_ends(near, SNAP, false).filter(func(e: Array) -> bool: return int(e[2]) == other)
	var best: Array = []
	for e: Array in ends:
		if best.is_empty() or Vector2(e[0]).distance_to(near) < Vector2(best[0]).distance_to(near):
			best = e
	if best.is_empty():
		return {}
	# Arriving at a rail's end is going the opposite way to the one it points out; a joint has two.
	var dirs := PackedInt32Array()
	for e: Array in ends:
		if e[0] == best[0]:
			dirs.append(posmod(int(e[1]) + 8, 16))
	return {"pos": best[0], "layer": other, "dirs": dirs}


## The pieces from a rail end to `to` (rail_on_other_layer) on the other layer, a ramp among them; [] when
## there is no way or the library is older than the search.
static func find_path_to_layer(start: Vector2i, dir: int, layer: int, to: Dictionary) -> Array:
	var nat := _native()
	if nat == null or not nat.has_method("find_path_to_layer"):
		return []
	return nat.call("find_path_to_layer", start, dir, layer, to["pos"], to["dirs"], LAYER_EXPANSIONS, LAYER_WEIGHT)


## The supports (and their ghosts) round the last joining path: [those that carry it, standing at one of its
## elevated pieces' ends, those of other lines]. Kept until the path or one of its chunks changes.
func _supports_along(pieces: Array, support: String) -> Array:
	if _to_chunks.is_empty():
		for p: Dictionary in pieces:
			var at := Vector2(p["pos"])
			for off: Vector2 in [Vector2(-1, -1), Vector2(1, -1), Vector2(-1, 1), Vector2(1, 1)]:
				_to_chunks[WorldMirror.chunk_of(at + off * (SUPPORT_NEAR + 4.0))] = true
	var stamp: Array = [support]
	for c: Vector2i in _to_chunks:
		var held = pi.world.chunks.get(c)
		stamp.append(-1 if held == null else int(held.content_rev))
	if stamp == _to_stamp:
		return _to_supports
	_to_stamp = stamp
	var ends := PackedVector2Array()
	for p: Dictionary in pieces:
		if str(p["name"]).begins_with("elevated-"):
			ends.append(Vector2(p["end"][0]))
	var own := PackedVector2Array()
	var others := PackedVector2Array()
	for c: Vector2i in _to_chunks:
		var cv = pi.world.chunks.get(c)
		if cv == null:
			continue
		for r in cv.entities.values():
			var proto: ProtoDB.EntityProto = pi.world.protos.entity(int(r.extra["gh"]) if r.extra.has("gh") else r.proto_id)
			if proto == null or proto.name != support:
				continue
			if _near_any(r.pos, ends, 1.5):
				own.append(r.pos)
			else:
				others.append(r.pos)
	_to_supports = [own, others]
	return _to_supports


static func _near_any(at: Vector2, places: PackedVector2Array, within: float) -> bool:
	for p in places:
		if p.distance_to(at) < within:
			return true
	return false


## Whether something on the ground is where a support would go (its collision box, 1.39 each way), one of
## `others` (another line's supports) too.
func _support_blocked(at: Vector2, others: PackedVector2Array) -> bool:
	for o in others:
		if absf(o.x - at.x) < 2.78 and absf(o.y - at.y) < 2.78:
			return true
	for off: Vector2 in [Vector2.ZERO, Vector2(-1.3, -1.3), Vector2(1.3, -1.3), Vector2(-1.3, 1.3), Vector2(1.3, 1.3)]:
		var r: WorldMirror.Rec = pi.world.pick(at + off)
		if r == null:
			continue
		var proto: ProtoDB.EntityProto = pi.world.protos.entity(r.proto_id)
		if proto != null and not proto.type.begins_with("elevated-") and proto.type not in ["resource", "entity-ghost", "tile-ghost"]:
			return true
	return false


## Supports for an elevated path: one at a rail end every SUPPORT_STEP tiles, the first after
## the anchor's (a ramp's top carries its own), and one near the end. With `blocked` (a place -> whether
## something is in the way) one that can't stand there goes to the last free end before it, else to the next
## within SUPPORT_SPAN, else it is marked "bad".
static func supports_for(pieces: Array, support: String, from_ramp: bool, blocked := Callable()) -> Array:
	var out: Array = []
	if support == "":
		return out
	var run := 7.0 if from_ramp else SUPPORT_STEP
	var spare := {}
	var spare_run := 0.0
	for i in pieces.size():
		var p: Dictionary = pieces[i]
		if not str(p["name"]).begins_with("elevated-"):
			continue
		var step := Vector2(p["end"][0] - p["pos"]).length() * 2.0
		run += step
		var last := i == pieces.size() - 1
		var due := run >= SUPPORT_STEP or last and run >= SUPPORT_STEP * 0.5
		var free := not blocked.is_valid() or not bool(blocked.call(Vector2(p["end"][0])))
		var spot := {"name": support, "pos": p["end"][0], "dir": posmod(int(p["end"][1]), 8), "end": p["end"]}
		if not due:
			if free:
				spare = spot
				spare_run = run
			continue
		if not free:
			if not spare.is_empty():
				out.append(spare)
				run -= spare_run
				spare = {}
				continue
			if run < SUPPORT_SPAN and not last:
				continue
			spot["bad"] = true
		out.append(spot)
		run = 0.0
		spare = {}
	return out


## Works out the path for this frame (only when the anchor, the cursor tile, Shift (or another
## reason for ghosts), the mode (MODE_*: Ctrl avoids obstacles) or the rails held changed).
## `shift`: Shift is held; `deck`: where the cursor is at the height of elevated rails (`ground` if not given).
func update(item: String, has_ground: bool, ground: Vector2, ghost_mode: bool, mode := MODE_NORMAL,
		shift := false, deck := Vector2.INF) -> void:
	if not avoid_on:
		mode = MODE_NORMAL
	var use := use_of(item)
	if use.is_empty() or not has_ground:
		_show([])
		_show_arrows([])
		return
	if anchor.is_empty():
		path = []
		_show([])
		var free: Array = []
		for e in free_ends(ground, ARROW_RADIUS):
			free.append([e[0], e[1], e[2], "free"])
		free.sort_custom(func(a: Array, b: Array) -> bool: return Vector2(a[0]).distance_squared_to(ground) < Vector2(b[0]).distance_squared_to(ground))
		_show_arrows(free.slice(0, MAX_ARROWS))
		return
	_show_arrows([[anchor["pos"], anchor_dir(anchor, ground), anchor["layer"], "anchored"]])
	var goal := Vector2i(roundi(ground.x), roundi(ground.y))
	var have: int = pi.hud.count_of(item)
	var layers := shift and shift_layers and int(use[1]) == 1
	var deck_at := deck if deck != Vector2.INF else ground
	var paying := [ghost_mode, have, mode, Vector2i(deck_at.round()) if layers else null]
	if goal == _last_goal and anchor == _last_anchor and _last_paying == paying:
		_show(path)
		return
	_last_goal = goal
	_last_anchor = anchor.duplicate()
	_last_paying = paying
	path_mode = mode
	var pieces: Array = []
	var start: Vector2i = anchor["pos"]
	var dir: int = anchor_dir(anchor, ground)
	var layer: int = anchor["layer"]
	var ramped := false
	var to := rail_on_other_layer(ground, deck_at) if layers else {}
	if not to.is_empty():
		var key := [start, dir, layer, to]
		if key != _to_key:
			_to_key = key
			_to_chunks = {}
			_to_stamp = []
			_to_pieces = find_path_to_layer(start, dir, layer, to)
		pieces = _to_pieces.duplicate(true)
	var joins := not pieces.is_empty()
	if joins:
		layer = int(to["layer"])
		ramped = true
	elif target_layer != layer and dir % 4 == 0 and int(use[1]) == 1:
		# A ramp first: up from the ground, or down from elevated rails (it then faces back).
		var ramp_dir := dir if layer == 0 else posmod(dir + 8, 16)
		var ang := -Wire.direction_yaw(dir)
		var ahead := Vector2i(roundi(sin(ang)), -roundi(cos(ang)))
		pieces.append({"name": "rail-ramp", "pos": start + ahead * 8, "dir": ramp_dir, "end": [start + ahead * 16, dir]})
		start = start + ahead * 16
		layer = target_layer
		ramped = true
	var found: Array = []
	var avoided := false
	if mode == MODE_AVOID and not joins:
		if obstacles == null:
			obstacles = RailObstacles.new(pi.world)
		obstacles.begin()
		found = find_path(start, dir, layer, ground, obstacles)
		avoided = not found.is_empty()
	if found.is_empty() and not joins:
		found = find_path(start, dir, layer, ground)
	pieces.append_array(found)
	if not joins and pieces.size() == int(ramped):
		path = []
		path_end = {}
		_show([])
		return
	var supports: Array = []
	if joins:
		var standing := _supports_along(pieces, str(use[0]))
		var in_the_way := func(at: Vector2) -> bool: return not _near_any(at, standing[0], SUPPORT_NEAR) and _support_blocked(at, standing[1])
		supports = supports_for(pieces, str(use[0]), ramped and layer == 1, in_the_way)
		supports = supports.filter(func(s: Dictionary) -> bool: return not _near_any(Vector2(s["pos"]), standing[0], SUPPORT_NEAR))
	else:
		supports = supports_for(pieces, str(use[0]), ramped and layer == 1)
	var spent := 0
	path = []
	# Obstacle avoidance builds ghosts, as Shift does.
	var ghosts := ghost_mode or mode == MODE_AVOID
	for s in supports:
		s["state"] = "bad" if s.has("bad") else "ghost" if ghosts or pi.hud.count_of(str(s["name"])) == 0 else "ok"
		path.append(s)
	for p in pieces:
		var cost := int(COST.get(base_name(str(p["name"])), 1))
		var state := "ok"
		if ghosts or spent + cost > have or not pi._in_reach(Vector2(p["pos"]), RAIL_TILES):
			state = "ghost"
		else:
			spent += cost
		# A path found round the obstacles is clear of them (a tree's selection box, which _blocked
		# picks by, reaches past its trunk); with no way round, what is in the way shows red.
		if not (avoided and p["name"] != "rail-ramp") and _blocked(p):
			state = "bad"
		elif mode == MODE_AVOID and not avoided and _avoid_blocked(p, layer):
			state = "bad"
		p["state"] = state
		path.append(p)
	var last: Array = pieces[-1]["end"]
	path_end = {"pos": last[0], "dir": last[1], "layer": layer}
	_show(path)


## Whether a ground piece of the path runs over what obstacle avoidance goes round.
func _avoid_blocked(p: Dictionary, layer: int) -> bool:
	var at: Array = p.get("ext", [])
	if at.is_empty() or layer != 0 or obstacles == null:
		return false
	var options: Array = data().get("ext", {}).get(str(at[1]), [])
	var i := int(at[2])
	return i < options.size() and obstacles.piece_blocked(at[0], int(at[1]), i, options[i])


## Something other than rails, ore or ghosts on the piece's spot.
func _blocked(p: Dictionary) -> bool:
	if shift_layers and str(p["name"]).begins_with("elevated-"):
		return false  # it passes over what is on the ground; the mod refuses the few tall buildings
	var at := Vector2(p["pos"])
	var r: WorldMirror.Rec = pi.world.pick(at)
	if r == null:
		return false
	var proto: ProtoDB.EntityProto = pi.world.protos.entity(r.proto_id)
	if proto == null:
		return false
	return not (ModelLibrary.RAIL_TYPES.has(proto.type) or proto.type in ["resource", "entity-ghost", "rail-ramp",
		"rail-support", "rail-signal", "rail-chain-signal", "tile-ghost"])


## Whether a Ctrl+click is the planner's (build with obstacle avoidance) rather than a fast
## transfer: rails held and anchored, or a rail end near to anchor at.
func takes_ctrl_click(item: String, ground: Vector2) -> bool:
	return avoid_on and not use_of(item).is_empty() and (not anchor.is_empty() or not nearest_end(ground).is_empty())


## Click: anchors at a free end near the cursor, or builds the path and moves the anchor to its
## end. Returns true when the click was the planner's.
func click(item: String, ground: Vector2, ghost_mode: bool) -> bool:
	if use_of(item).is_empty():
		return false
	if anchor.is_empty():
		var e := nearest_end(ground)
		if e.is_empty():
			return false  # no rail end nearby: an ordinary straight rail is built
		anchor = {"pos": e[0], "dir": int(e[1]), "layer": int(e[2])}
		if is_joint(e):
			anchor["fork"] = true
		target_layer = anchor["layer"]
		ActionSounds.play("rail_plan_start")  # v032-snd-w2: the planner takes a rail end
		return true
	return build(item, ghost_mode)


func build(item: String, ghost_mode: bool) -> bool:
	if path.is_empty():
		return true
	for p in path:
		if p["state"] == "bad":
			ActionSounds.refuse(pi.hud, "Can't build the rails there", false)
			return true
	var l: Array = []
	for p in path:
		l.append([str(p["name"]), int(p["pos"].x * 256), int(p["pos"].y * 256), int(p["dir"])])
	var cmd := {"t": "rails", "item": item, "l": l}
	if ghost_mode or path_mode == MODE_AVOID:
		cmd["ghost"] = 1
	if pi.cursor_quality != "normal":
		cmd["q"] = pi.cursor_quality  # built and paid for in the cursor's quality, as Factorio's planner
	Bridge.send(pi.avatar.with_tick(cmd) if pi.avatar != null else cmd)
	anchor = path_end.duplicate()
	target_layer = int(anchor.get("layer", 0))
	path = []
	_last_goal = Vector2i(1 << 30, 1 << 30)
	return true


func clear() -> void:
	anchor = {}
	path = []
	path_end = {}
	_show([])
	_show_arrows([])


## Factorio's arrow at each rail end, flat on the rails just past the end, pointing out of it.
func _show_arrows(list: Array) -> void:
	arrows = list
	while _arrows.size() < list.size():
		var m := MeshInstance3D.new()
		var plane := PlaneMesh.new()
		plane.size = ARROW_SIZE
		m.mesh = plane
		m.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(m)
		_arrows.append(m)
	for i in _arrows.size():
		var m := _arrows[i]
		m.visible = i < list.size()
		if not m.visible:
			continue
		var e: Array = list[i]
		var a := -Wire.direction_yaw(int(e[1]))
		var out := Vector2(sin(a), -cos(a))
		var at := Vector2(e[0]) + out * (ARROW_SIZE.y / 2.0 + 0.1)
		m.transform = Transform3D(Basis(Vector3.UP, -a), Vector3(at.x, 0.15 + ELEVATED_Y * int(e[2]), at.y))
		m.material_override = _arrow_material(str(e[3]))


func _arrow_material(kind: String) -> Material:
	if _arrow_materials.has(kind):
		return _arrow_materials[kind]
	var mat := GroundHeight.overlay_material(2)  # over everything, on the hills
	var data := ItemIcons.factorio_data_dir()
	var path := data.path_join("core/graphics/arrows").path_join(ARROW_FILES.get(kind, ARROW_FILES["free"])) if data != "" else ""
	var image := Image.load_from_file(path) if path != "" and FileAccess.file_exists(path) else null
	if image != null:
		mat.set_shader_parameter(&"picture", ImageTexture.create_from_image(image))
		mat.set_shader_parameter(&"use_picture", true)
	else:
		mat.set_shader_parameter(&"tint", Color(0.2, 0.9, 0.2, 0.85) if kind == "free" else Color(0.95, 0.75, 0.2, 0.85))
	_arrow_materials[kind] = mat
	return mat


## The line under the cursor while a path is planned with `item`.
func hint(item: String) -> String:
	var use := use_of(item)
	return "%d rails · Click: build%s%s · Right click: let go%s" % [rails_needed(),
		" · Ctrl+click: avoid obstacles" if avoid_on else "",
		" · Shift: join rails on the other level" if shift_layers and not use.is_empty() and int(use[1]) == 1 else "",
		" · elevated" if target_layer == 1 else ""]


func toggle_layer() -> void:
	target_layer = 1 - target_layer
	_last_goal = Vector2i(1 << 30, 1 << 30)
	pi.hud.show_message("Rails end elevated" if target_layer == 1 else "Rails end on the ground")


## Rails needed for the path, for the cursor's label.
func rails_needed() -> int:
	var n := 0
	for p in path:
		n += int(COST.get(base_name(str(p["name"])), 0))
	return n


func _show(pieces: Array) -> void:
	while _pool.size() < pieces.size():
		var m := MeshInstance3D.new()
		m.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(m)
		_pool.append(m)
	for i in _pool.size():
		var m := _pool[i]
		m.visible = i < pieces.size()
		if not m.visible:
			continue
		var p: Dictionary = pieces[i]
		var name := str(p["name"])
		var mesh := ModelLibrary.mesh_for_entity(name, name, {}, int(p["dir"]))
		if mesh == null:
			mesh = Visuals.box_mesh()
		m.mesh = mesh
		var yaw := Visuals.direction_yaw(ModelLibrary.turn_dir(name, int(p["dir"])))
		m.transform = Transform3D(Basis(Vector3.UP, yaw), Vector3(p["pos"].x, 0.0, p["pos"].y))
		m.material_override = _materials[str(p.get("state", "ok"))]
