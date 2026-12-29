extends RefCounted
## Mods' planes, drawn at a height while they fly.
##
## Factorio has no height for a car. A mod's plane is a car nothing solid stops, and most are two: with the mod
## AircraftRealism a plane on the ground is one car, which collides, and past its take-off speed the mod puts
## another in its place, which doesn't, until it is slower than that again. The bridge finds them by their collision
## masks (flight.lua, `eprops` `air`: take-off speed, the speed the mod's shadow has gone at, a height of its own,
## its twin on the ground); the rest is worked out here from where the plane is sent to be (`mv`):
##
##   up      while it is the one that flies: at once to CLEAR, over trees and buildings, and on to HIGH as it nears
##           the mod's second speed (as the mod moves its shadow away: by the square of the way there)
##   down    by the time left until it is as slow as the mod lands it at, as it brakes now: it touches the ground as
##           Factorio lets it collide again
##   twins   the one that takes over goes on from the other's places, so neither stands still nor jumps meanwhile
##
## A plane that flies without a twin (the mod Aircraft alone, nothing ever stops it) is up as soon as it moves; a
## legged one (Lex's Aircraft) never lower than its prototype's own height. Its node is moved, as helicopters.gd does,
## so its lights, turrets, bars, name, selection, shots and shadow come along, and the camera of who rides it
## (avatar.gd ride_lift). Only what is drawn changes.
##
## GDScript, not the native library: a world has a few planes (tests/planes_test.gd times 50), and without one step()
## isn't called. --plane-height=off: along the ground, as before.

const Helicopters := preload("res://scripts/world/helicopters.gd")
const Switches := preload("res://scripts/switches.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")

static var enabled := Switches.on("--plane-height")

const CLEAR := 8.0  # tiles: over the models of trees, big poles and buildings
const HIGH := 12.0
const ROLLS := 0.05  # tiles a tick a plane without a take-off speed is up from
const CLIMB := 9.0  # tiles a second at most, and how soon it climbs so fast
const CLIMB_GAIN := 18.0
const LANDING := 120.0  # ticks before touching the ground it starts down
const SPAN := 4.0  # ticks each way its speed is measured over
const NOSE_UP := 0.3  # radians at most
const NOSE_DOWN := 0.1
const BANK := 0.5
const BANK_GAIN := 0.3  # radians of bank for a radian a second of turn
const TILT_EASE := 5.0
const TWIN_REACH := 14.0  # tiles its twin was last at from it, at most
const TWIN_WAIT := 12.0  # ticks

class Flight:
	var unit := 0
	var proto := 0
	var flies := false  # false: the twin on the ground, kept only until it stands on it
	var lift_off := 0.0  # tiles a tick
	var full := 0.0
	var any_way := false  # no take-off speed known: nothing to land by, and it may fly backwards
	var least := 0.0  # tiles
	var born := 0.0  # the tick it was first sent at
	var looking := true  # for the twin it took over from
	var placed := false  # its height is known
	var h := 0.0
	var climb := 0.0  # tiles a second
	var speed := 0.0  # tiles a tick, as drawn now
	var gain := 0.0  # of it a tick
	var yaw := 0.0
	var pitch := 0.0
	var roll := 0.0

var _planes := {}  # unit -> Flight
var _air := {}  # prototype id -> [take-off speed, full speed, height]
var _twin := {}  # prototype id -> its twin's, both ways
var _known := 0  # how many `eprops` _air and _twin are from
var _was_now := -1.0
var _heirs := {}  # the unit a twin took over from -> its own, the last few
var _rode := Vector3.ZERO  # ride_lift's last


## Whether the bridge's properties came (or grew) since they were last read: read() then.
func due(eprops: Dictionary) -> bool:
	return enabled and eprops.size() != _known


## The properties were sent again (a map setting changed a take-off speed).
func sent_again() -> void:
	_known = -1


func read(eprops: Dictionary) -> void:
	_known = eprops.size()
	_air.clear()
	_twin.clear()
	for id: int in eprops:
		var a: Variant = (eprops[id] as Dictionary).get("x", {}).get("air")
		if not (a is Array and (a as Array).size() >= 4):
			continue
		_air[id] = [float(a[0]), float(a[1]), float(a[2])]
		var twin := int(a[3])
		if twin != 0:
			_twin[id] = twin
			_twin[twin] = id


## A mover movers.gd made, sent first at `tick`.
func met(unit: int, proto: ProtoDB.EntityProto, tick: float) -> void:
	if _air.is_empty() or not (_air.has(proto.id) or _twin.has(proto.id)):
		return
	if Helicopters.part_of(proto.name) != "":
		return  # (a helicopter's cars: helicopters.gd)
	var p: Flight = _planes.get(unit)
	if p == null:
		p = Flight.new()
		p.unit = unit
		p.proto = proto.id
		p.born = tick
		p.looking = _twin.has(proto.id)
	if _air.has(proto.id):
		var a: Array = _air[proto.id]
		p.flies = true
		p.any_way = a[0] <= 0.0
		p.lift_off = maxf(a[0], ROLLS)
		p.full = a[1]
		p.least = a[2]
	_planes[unit] = p


func gone(unit: int) -> void:
	_planes.erase(unit)


func clear() -> void:
	_planes.clear()
	_air.clear()
	_twin.clear()
	_known = 0
	_was_now = -1.0
	_heirs.clear()
	_rode = Vector3.ZERO


func is_empty() -> bool:
	return _planes.is_empty()


## How high over its own spot a plane is drawn, zero for anything else.
func offset_of(unit: int) -> Vector3:
	var p: Flight = _planes.get(unit)
	return Vector3(0.0, p.h, 0.0) if p != null else Vector3.ZERO


## The same for the vehicle `unit` the player rides (0: none). The twins change places a moment before or after the
## player's own state names the new one: neither may drop the camera to the ground in between.
func ride_lift(unit: int, layer: Node) -> Vector3:
	if unit == 0:
		_rode = Vector3.ZERO
		return _rode
	if _heirs.has(unit) and not layer._movers.has(unit):
		unit = _heirs[unit]
	if layer._movers.has(unit):
		_rode = offset_of(unit)
	return _rode


## How high the plane flies that something was just shot from at `spot` (tiles), 0 with none there. Drawn a few ticks
## behind the game, a fast one is still short of it.
func height_near(layer: Node, spot: Vector2) -> float:
	var up := 0.0
	for p: Flight in _planes.values():
		var m = layer._movers.get(p.unit)
		if m != null and p.h > up and spot.distance_to(Vector2(m.target.x, m.target.z)) < 3.0 + p.speed * 4.0:
			up = p.h
	return up


## After the movers' own move, each frame. `now`: the clock's tick; `layer`: movers.gd.
func step(layer: Node, now: float, delta: float) -> void:
	var ticks := clampf(now - _was_now, 0.0, 60.0) if _was_now >= 0.0 else 0.0
	_was_now = now
	for p: Flight in _planes.values():
		if not _planes.has(p.unit):
			continue  # (a twin just taken over from)
		var m = layer._movers.get(p.unit)
		if m == null or not is_instance_valid(m.node):
			continue
		if p.looking:
			_take_over(p, m, layer)
		if m.lag < 0.0:
			continue
		if p.flies:
			_fly(p, m, now - m.lag, ticks, delta)
		else:
			p.h = move_toward(p.h * exp(-delta * 12.0), 0.0, delta)
		_tilt(p, m, delta)
		m.node.position.y = p.h
		m.node.rotation.x = p.pitch
		m.node.rotation.z = p.roll
		if not p.flies and p.h == 0.0 and not p.looking:
			m.node.rotation.x = 0.0
			m.node.rotation.z = 0.0
			_planes.erase(p.unit)  # (on the ground: a car like any other)


## The twin a plane took over from: one that was sent until just before this one was and isn't any more, nearest to
## it. Its last places come before this one's, so what is drawn (a few ticks behind) flies on over the change.
func _take_over(p: Flight, m: Variant, layer: Node) -> void:
	var other := int(_twin[p.proto])
	var best = null
	var nearest := TWIN_REACH
	for o in layer._node_movers.values():
		if o.proto_id != other or o.to_tick >= p.born or p.born - o.to_tick > TWIN_WAIT:
			continue
		var d: float = o.target.distance_to(m.spots[0] if not m.spots.is_empty() else m.target)
		if d < nearest:
			nearest = d
			best = o
	if best == null:
		# (Parked ones nobody took over from stop looking too.)
		p.looking = m.to_tick - p.born < TWIN_WAIT
		return
	p.looking = false
	var ticks: Array[float] = best.ticks
	var spots: Array[Vector3] = best.spots
	if best.to_tick > ticks[-1]:
		ticks.append(best.to_tick)  # (it stood there until then)
		spots.append(best.target)
	ticks.append_array(m.ticks)
	spots.append_array(m.spots)
	m.ticks = ticks
	m.spots = spots
	m.lag = best.lag
	m.node.rotation.y = best.node.rotation.y
	m.node.position = best.node.position
	var was: Flight = _planes.get(best.unit)
	if was != null:
		p.h = was.h
		p.climb = was.climb
		p.pitch = was.pitch
		p.roll = was.roll
		p.gain = was.gain
	p.speed = _speed(m, _was_now - m.lag, p.any_way)
	p.yaw = m.node.rotation.y
	p.placed = true
	if _heirs.size() > 32:
		_heirs.clear()
	_heirs[best.unit] = p.unit
	layer.remove(best.unit, false)


## Its height at the drawn tick `at`.
func _fly(p: Flight, m: Variant, at: float, ticks: float, delta: float) -> void:
	var v := _speed(m, at, p.any_way)
	if not p.placed:
		p.speed = v
		p.gain = 0.0
	elif ticks > 0.0:
		p.gain = lerpf(p.gain, (v - p.speed) / ticks, 1.0 - exp(-delta * 8.0))
	p.speed = v
	var goal := p.least
	var over := v - p.lift_off
	var left := INF  # ticks until it lands, as it brakes now
	if over > 0.0:
		goal = CLEAR
		if p.full > p.lift_off:
			var way := clampf(over / (p.full - p.lift_off), 0.0, 1.0)
			goal += (HIGH - CLEAR) * way * way
		if p.gain < 0.0:
			left = over / -p.gain
			goal *= smoothstep(0.0, LANDING, left)
		goal = maxf(goal, p.least)
	else:
		left = 0.0
	if not p.placed:
		p.placed = true  # first seen flying: where it would be by now
		p.h = goal
		p.climb = 0.0
	elif goal > p.h:
		p.climb = minf(minf(maxf(p.climb, 0.0) + CLIMB_GAIN * delta, CLIMB), (goal - p.h) * 4.0)
		p.h = minf(p.h + p.climb * delta, goal)
	else:
		# The nearer the ground the closer to its way down, so none of it is left over at the end.
		var was := p.h
		p.h = lerpf(p.h, goal, 1.0 - exp(-delta * (6.0 + 180.0 / maxf(left, 0.5))))
		if p.any_way:
			p.h = maxf(p.h, was - CLIMB * delta)  # (never stopped by anything: no moment to be down by)
		p.climb = (p.h - was) / delta if delta > 0.0 else 0.0


## The nose up while it climbs, and into its turns: only a model, never a mod's picture on a card.
func _tilt(p: Flight, m: Variant, delta: float) -> void:
	var yaw: float = m.node.rotation.y
	if m.card != null or delta <= 0.0:
		p.yaw = yaw
		return
	var up := clampf(p.h / 3.0, 0.0, 1.0)
	var pitch := clampf(atan2(p.climb, maxf(p.speed * 60.0, 1.0)), -NOSE_DOWN, NOSE_UP) * up if p.flies else 0.0
	var roll := clampf(angle_difference(p.yaw, yaw) / delta * BANK_GAIN, -BANK, BANK) * up
	p.yaw = yaw
	var t := 1.0 - exp(-delta * (TILT_EASE if up >= 1.0 else TILT_EASE * 3.0))
	p.pitch = lerpf(p.pitch, pitch, t)
	p.roll = lerpf(p.roll, roll, t)


## Its speed forwards (tiles a tick) round the drawn tick `at`; 0 backwards, as AircraftRealism counts, but for
## a plane that flies `any_way` (Lex's Aircraft turns its body long after it has set off).
static func _speed(m: Variant, at: float, any_way: bool) -> float:
	var ticks: Array[float] = m.ticks
	var spots: Array[Vector3] = m.spots
	if ticks.size() < 2:
		return 0.0
	var from := maxf(at - SPAN, ticks[0])
	var to := minf(at + SPAN, m.to_tick)
	if to <= from:
		to = m.to_tick
		from = maxf(to - SPAN, ticks[0])
		if to <= from:
			return 0.0
	var moved := _at(ticks, spots, to) - _at(ticks, spots, from)
	var way := Vector2(moved.x, moved.z)
	var yaw: float = m.yaw_goal
	if not any_way and m.oriented and way.dot(Vector2(-sin(yaw), -cos(yaw))) < 0.0:
		return 0.0
	return way.length() / (to - from)


static func _at(ticks: Array[float], spots: Array[Vector3], t: float) -> Vector3:
	var n := ticks.size()
	if t >= ticks[n - 1]:
		return spots[n - 1]
	for i in range(n - 1, 0, -1):
		if t >= ticks[i - 1]:
			return spots[i - 1].lerp(spots[i], (t - ticks[i - 1]) / (ticks[i] - ticks[i - 1]))
	return spots[0]
