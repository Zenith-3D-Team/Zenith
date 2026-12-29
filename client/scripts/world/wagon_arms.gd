extends Node3D
## The arm a pump reaches out to a fluid wagon standing at one of its ends, as Factorio draws it (PumpPrototype
## `wagon_connection_graphics`, pump-wagon-connector-graphics.lua): the post rises on the pump's end, the hose
## runs out to the wagon's nearest valve, the claw comes down on it, over fluid_wagon_connector_speed's 64 ticks;
## back the same way once the wagon moves. Factorio's numbers: a wagon has three valves two tiles apart
## (FluidWagonPrototype `tank_count`, `tank_spacing`) and the arm reaches one within 2.22 tiles of where it starts
## (`fluid_wagon_tank_valve_max_distance`), both measured in its picture's plane, heights drawn as distance north
## (`top_pivot_shift`, `base_valve_z_offset_projected_*`, `valve_to_valve_offset_*`). The game says nothing of the arm itself; pumps (building_joins.gd) and
## standing wagons (movers.gd) are both known here. Whether a pump reaches a wagon up on elevated rails isn't in anything
## published: there the game is asked (the pump's `er`, world_chunk.lua), and the hose rises to the wagon.
## `--wagon-arm=old`: none, as before.

const Switches := preload("res://scripts/switches.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const BuildingJoins := preload("res://scripts/world/building_joins.gd")
const Wire := preload("res://scripts/util/wire.gd")
const MomentHold := preload("res://scripts/world/moment_hold.gd")

static var enabled := not Switches.has("--wagon-arm=old")

const LOOK := 0.2  # seconds between looks for wagons
const STANDS := 0.4  # seconds without moving
const STILL := 0.02  # tiles
const REACH := 2.22
const UP_FROM := 0.5  # a wagon's rails this high are elevated ones
const UP_SIDE := 1.2  # there: how far along the track a valve may be from the pump's line, and how far off the track
const UP_FAR := 4.0
const START := 1.0  # the arm starts this far from the pump's middle, over its end
const VALVES := [0.0, -1.0, 1.0]
const VALVE_GAP := 2.0  # tiles along the wagon
## In the picture's plane: where the arm starts from the pump's middle, by the way it reaches out (north, east, south,
## west: pump-wagon-connector-graphics.lua), and a wagon's valves (the prototype's defaults: height drawn as so far
## north, and the gap between them, for a wagon standing east to west (x) and north to south (y)).
const PIVOTS := [Vector2(0.0, -2.4), Vector2(1.185, -1.4), Vector2(0.0, -0.8), Vector2(-1.2, -1.4)]
const VALVE_UP := Vector2(1.375, 0.65)
const VALVE_GAPS := Vector2(2.0, 1.775)
const SECONDS := 64.0 / 60.0  # 1 / fluid_wagon_connector_speed
## Of the way: the post is up (`base_animation_finished_at_progress`), the claw starts down
## (`clamp_animation_starts_at_progress`).
const POST_UP := 0.5
const CLAW_FROM := 0.75
const HINGE_Y := 2.80  # the post model's hinge; the valve's top 0.36 below the claw's
const POST_RISE := 1.55
const CLAW_FOLD := 0.30
const MODELS := ["pump-wagon-arm-mast", "pump-wagon-arm-boom", "pump-wagon-arm-clamp"]

var world  # world.gd
var movers  # movers.gd

var _next := 0.0
var _stood := {}  # wagon unit -> [place, seconds it has been there]
var _arms := {}  # [pump key, end] -> {node, parts, at, valve, t, on}


func _process(delta: float) -> void:
	if not enabled or world == null or movers == null or MomentHold.on:
		return
	_next -= delta
	if _next <= 0.0:
		_next = LOOK
		_look()
	for key: Array in _arms.keys():
		var arm: Dictionary = _arms[key]
		var goal := 1.0 if arm["on"] else 0.0
		if arm["t"] == goal and goal == 1.0:
			continue
		arm["t"] = move_toward(float(arm["t"]), goal, delta / SECONDS)
		if arm["t"] == 0.0:
			(arm["node"] as Node3D).queue_free()
			_arms.erase(key)
		else:
			_pose(arm)


func reset() -> void:
	for arm: Dictionary in _arms.values():
		(arm["node"] as Node3D).queue_free()
	_arms.clear()
	_stood.clear()


## Which pumps' ends a standing wagon is at, now.
func _look() -> void:
	var wanted := {}
	if not (world.joins.pumps as Dictionary).is_empty():
		var seen := {}
		for w: Array in movers.fluid_wagons():
			var unit: int = w[0]
			var at: Vector2 = w[1]
			seen[unit] = true
			var was: Array = _stood.get(unit, [Vector2.INF, 0.0])
			if (was[0] as Vector2).distance_to(at) > STILL:
				_stood[unit] = [at, 0.0]
				continue
			was[1] = float(was[1]) + LOOK
			if float(was[1]) >= STANDS:
				for reach: Array in _pumps_at(at, w[2], float(w[3]) if w.size() > 3 else 0.0):
					var key := [reach[0].key, reach[1]]
					if not wanted.has(key) or _far(reach) < _far(wanted[key]):
						wanted[key] = reach
		for unit in _stood.keys():
			if not seen.has(unit):
				_stood.erase(unit)
	for key: Array in _arms:
		(_arms[key] as Dictionary)["on"] = wanted.has(key) and (_arms[key]["valve"] as Vector2).distance_to(wanted[key][3]) < 0.1
	for key: Array in wanted:
		if not _arms.has(key):
			_make(key, wanted[key])


static func _far(reach: Array) -> float:
	return (reach[2] as Vector2).distance_to(reach[3])


## The pump ends in reach of a wagon at `at` running along `way`: [[record, end (1 its front, -1 its back), where
## the arm starts, the valve, how high the wagon's rails are], ...].
func _pumps_at(at: Vector2, way: Vector2, high := 0.0) -> Array:
	var out: Array = []
	var near := BuildingJoins.pump_cell(at)
	for dy in range(-1, 2):
		for dx in range(-1, 2):
			var list: Variant = world.joins.pumps.get(near + Vector2i(dx, dy))
			if list == null:
				continue
			for r in (list as Dictionary).values():
				var got := reach_of(r.pos, r.dir, at, way) if high < UP_FROM else reach_up(r.pos, r.dir, at, way, int(r.extra.get("er", 0)))
				if not got.is_empty():
					out.append([r, got[0], got[1], got[2], high if high >= UP_FROM else 0.0])
	return out


## How far a valve (`k`: -1, 0, 1 along the wagon) is from the arm's start, as Factorio measures it.
static func drawn_gap(pos: Vector2, out_way: int, wagon: Vector2, way: Vector2, k: float) -> float:
	var up := Vector2(VALVE_UP.x * way.x, VALVE_UP.y * way.y).length()
	var valve := wagon + Vector2(way.x * VALVE_GAPS.x, way.y * VALVE_GAPS.y) * k - Vector2(0.0, up)
	return valve.distance_to(pos + (PIVOTS[out_way] as Vector2))


## [end, where the arm starts, the valve it takes] of a pump at `pos` facing `dir` for a wagon, or [].
static func reach_of(pos: Vector2, dir: int, wagon: Vector2, way: Vector2) -> Array:
	var ahead := Vector2(0, -1).rotated(-Wire.direction_yaw(dir)).round()
	if absf(ahead.dot(way)) > 0.7:
		return []  # it lies along the track: no rail in front of either end
	for end: int in [1, -1]:
		var out := ahead * float(end)
		var from := pos + out * START
		var best := Vector2.INF
		var least := REACH
		var out_way := ((dir >> 2) + (0 if end == 1 else 2)) & 3
		for k: float in VALVES:
			var valve := wagon + way * VALVE_GAP * k
			# In front of that end, across a rail's half width and no further (a pump takes only a track it stands at).
			var ahead_by := (valve - from).dot(out)
			var gap := drawn_gap(pos, out_way, wagon, way, k)
			if ahead_by > 0.3 and ahead_by < 1.8 and gap <= least:
				least = gap
				best = valve
		if best != Vector2.INF:
			return [end, from, best]
	return []


## The same for a wagon up on elevated rails, for the ends (`er`: 1 front, 2 back) the game has joined to them: the
## nearest valve in front of that end.
static func reach_up(pos: Vector2, dir: int, wagon: Vector2, way: Vector2, er: int) -> Array:
	var ahead := Vector2(0, -1).rotated(-Wire.direction_yaw(dir)).round()
	for end: int in [1, -1]:
		if er & (1 if end == 1 else 2) == 0:
			continue
		var out := ahead * float(end)
		var from := pos + out * START
		var best := Vector2.INF
		var least := INF
		for k: float in VALVES:
			var valve := wagon + way * VALVE_GAP * k
			var gap := valve - from
			if gap.dot(out) > 0.0 and gap.dot(out) < UP_FAR and absf(gap.cross(out)) <= UP_SIDE and gap.length() < least:
				least = gap.length()
				best = valve
		if best != Vector2.INF:
			return [end, from, best]
	return []


func _make(key: Array, reach: Array) -> void:
	for name: String in MODELS:
		if not ModelLibrary.ready(name):
			return  # being read: the next look
		if ModelLibrary.mesh_for(name) == null:
			BuildingJoins.say_missing(name)
			return
	var node := Node3D.new()
	var parts: Array[MeshInstance3D] = []
	for name: String in MODELS:
		var mi := MeshInstance3D.new()
		mi.mesh = ModelLibrary.mesh_for(name)
		node.add_child(mi)
		parts.append(mi)
	add_child(node)
	var arm := {"node": node, "parts": parts, "at": reach[2], "valve": reach[3], "high": reach[4], "t": 0.0, "on": true}
	_arms[key] = arm
	_pose(arm)


func _pose(arm: Dictionary) -> void:
	var at: Vector2 = arm["at"]
	var to: Vector2 = arm["valve"]
	var parts: Array[MeshInstance3D] = arm["parts"]
	var poses := pose_at(at, to, float(arm["t"]), float(arm["high"]))
	for i in 3:
		parts[i].transform = poses[i]


## The post's, hose's and claw's places at `t` of the way (0 folded away, 1 on the valve). `high`: how much higher the
## valve is than on a track on the ground; the hose climbs there.
static func pose_at(at: Vector2, to: Vector2, t: float, high := 0.0) -> Array[Transform3D]:
	var gap := to - at
	var turn := Basis(Vector3.UP, atan2(-gap.x, -gap.y))
	var up := smoothstep(0.0, POST_UP, t)
	var run := smoothstep(POST_UP * 0.6, 1.0, t)
	var foot := Vector3(at.x, (up - 1.0) * POST_RISE, at.y)
	var climb := atan2(high, gap.length())
	var length := maxf(Vector2(gap.length(), high).length() * run, 0.02)
	var hinge := foot + Vector3(0.0, HINGE_Y, 0.0)
	var hose := Basis(Vector3.RIGHT, climb)
	var claw := hinge + turn * (hose * Vector3(0.0, 0.0, -length) + Vector3(0.0, (1.0 - smoothstep(CLAW_FROM, 1.0, t)) * CLAW_FOLD, 0.0))
	return [Transform3D(turn, foot), Transform3D(turn * hose * Basis.from_scale(Vector3(1.0, 1.0, length)), hinge),
		Transform3D(turn, claw)]
