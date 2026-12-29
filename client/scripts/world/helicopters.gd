extends RefCounted
## The mod HelicopterRevival's helicopters (and those other mods add through it), drawn as they fly.
##
## The mod keeps no altitude Factorio knows of: it moves the ridden car north by the altitude, and shows the
## helicopter with more cars it teleports each tick (body and rotor, 5 tiles south of the ridden one so their
## pictures sort over the world, and a shadow). In 3D that slid the helicopter north along the ground. The bridge
## already sends every one of those cars (`mv`), and together they say where it is, exactly:
##
##   altitude = shadow.x - body.x, the spot on the ground under it = (body.x, shadow.y)
##
## (heliBase.lua updateEntityPositions; checked against Factorio 2.1 with the mod, climbing, flying and landing.)
## So nothing is asked of the mod or the game: the ridden car's node is put over that spot, at that altitude, its
## `anim_heli_rotor*` / `anim_heli_tail*` parts turn as fast as the mod turns its rotor car, and the camera of
## whoever rides it goes along (avatar.gd ride_lift). Only what is drawn changes.
##
## A helicopter without a model is a card with the mod's own picture, already drawn for Factorio's view: left alone.
## GDScript, not the native library: a world has a few helicopters, and without one step() isn't called.
## --mod-helicopters=off: drawn where the mod's cars are, rotors still, as before.

const ModelLibrary := preload("res://scripts/world/model_library.gd")
const Switches := preload("res://scripts/switches.gd")

static var enabled := Switches.on("--mod-helicopters")

## The mod's names are <prefix><one of these>; the prefix is "" or a helicopter's name and "-".
const BASE := "heli-entity-_-"
const BODY := "heli-body-entity-_-"
const SHADOW := "heli-shadow-entity-_-"
const ROTOR := "rotor-entity-_-"
const OTHERS := ["rotor-shadow-entity-_-", "heli-burner-entity-_-", "heli-floodlight-entity-_-",
	"heli-flying-collision-entity-_-", "heli-landed-collision-end-entity-_-", "heli-landed-collision-side-entity-_-"]

const BODY_SOUTH := 5.0  # heliAttack.bodyOffset
const MAX_ALTITUDE := 21.0  # maxHeightUperLimit, and the bobbing
const FIT := 0.3  # tiles the parts may be off each other's places to be one helicopter
const FULL_SPIN := 240.0 / 3600.0  # rotorMaxRPF: turns a tick
const MEASURE_TICKS := 14.0  # updates further apart than this could hide a whole turn
const SPIN_EASE := 5.0
const TAIL_GEAR := 1.7  # the tail rotor's turns to the main one's: fast, but not so fast it looks to stand still

class Heli:
	var unit := 0
	var prefix := ""
	var body := 0
	var shadow := 0
	var rotor := 0
	var over := Vector3.ZERO  # from the ridden car's own spot to where it is drawn
	var spin := 0.0  # the rotor's turns a tick, as drawn
	var spin_goal := 0.0
	var angle := 0.0  # turns
	var rotor_tick := -1.0
	var rotor_orient := 0

var _helis := {}  # the ridden car's unit -> Heli
var _parts := {BODY: {}, SHADOW: {}, ROTOR: {}}  # suffix -> {unit: prefix}
var _was_now := -1.0


## The suffix of one of the mod's cars' names, "" for anything else.
static func part_of(proto_name: String) -> String:
	if not proto_name.ends_with("-entity-_-"):
		return ""
	for s: String in [BASE, BODY, SHADOW, ROTOR] + OTHERS:
		if proto_name.ends_with(s):
			return s
	return ""


## One of the cars that only make up a helicopter's picture: no headlights of its own.
static func is_helper(proto_name: String) -> bool:
	if not enabled:
		return false
	var s := part_of(proto_name)
	return s != "" and s != BASE


## A mover movers.gd made.
func met(unit: int, proto_name: String) -> void:
	if not enabled:
		return
	var s := part_of(proto_name)
	if s == BASE:
		var h := Heli.new()
		h.unit = unit
		h.prefix = proto_name.trim_suffix(BASE)
		_helis[unit] = h
	elif _parts.has(s):
		_parts[s][unit] = proto_name.trim_suffix(s)


func gone(unit: int) -> void:
	_helis.erase(unit)
	for s: String in _parts:
		_parts[s].erase(unit)


func clear() -> void:
	_helis.clear()
	for s: String in _parts:
		_parts[s].clear()
	_was_now = -1.0


func is_empty() -> bool:
	return _helis.is_empty()


## How far from its car's own spot a helicopter is drawn (up: its altitude), zero for anything else.
func offset_of(unit: int) -> Vector3:
	var h: Heli = _helis.get(unit)
	return h.over if h != null else Vector3.ZERO


## After the movers' own move, each frame. `now`: the clock's tick; `layer`: movers.gd.
func step(layer: Node, now: float, delta: float) -> void:
	var ticks := clampf(now - _was_now, 0.0, 60.0) if _was_now >= 0.0 else 0.0
	_was_now = now
	for h: Heli in _helis.values():
		var m = layer._movers.get(h.unit)
		if m == null or m.card != null or m.lag < 0.0 or not is_instance_valid(m.node):
			h.over = Vector3.ZERO
			continue
		var at: float = now - m.lag
		if not (layer._movers.has(h.body) and layer._movers.has(h.shadow)):
			_pair(h, layer._movers)
		var base: Vector3 = layer._drawn_at(m, at)
		if h.body != 0:
			# All three at one tick, whatever each one's own lag has eased to.
			var body: Vector3 = layer._drawn_at(layer._movers[h.body], at)
			var shadow: Vector3 = layer._drawn_at(layer._movers[h.shadow], at)
			h.over = Vector3(body.x, maxf(shadow.x - body.x, 0.0), shadow.z) - base
		# (Past the edge of what is sent its parts go before it, or after: it stays as high as it was.)
		var pos := base + h.over
		if m.node.position != pos:
			m.node.position = pos
			layer._lift_at(m)
		_turn(h, m, layer._movers.get(h.rotor), ticks, delta)


## Finds a helicopter's body, shadow and rotor among the cars: the ones whose places fit it, the first made
## after it (the mod makes all of a helicopter's cars at once, so their numbers follow its own).
func _pair(h: Heli, movers: Dictionary) -> void:
	h.body = 0
	h.shadow = 0
	h.rotor = 0
	var base: Vector3 = movers[h.unit].target
	for b: int in _following(BODY, h):
		if not movers.has(b):
			continue
		var body: Vector3 = movers[b].target
		# The body stands ahead of the car by its speed a tick.
		if Vector2(body.x - base.x, body.z - base.z - BODY_SOUTH).length() > 2.0:
			continue
		for s: int in _following(SHADOW, h):
			if not movers.has(s):
				continue
			var shadow: Vector3 = movers[s].target
			var altitude := shadow.x - body.x
			if altitude > -FIT and altitude < MAX_ALTITUDE and absf(shadow.z - body.z + BODY_SOUTH - altitude) < FIT:
				h.body = b
				h.shadow = s
				for r: int in _following(ROTOR, h):
					if movers.has(r) and Vector2(movers[r].target.x - body.x, movers[r].target.z - body.z).length() < 0.5:
						h.rotor = r
						h.rotor_tick = -1.0
						return
				return


## The cars of one kind and helicopter type, those made after it first, in order.
func _following(suffix: String, h: Heli) -> Array:
	var out: Array = []
	for u: int in _parts[suffix]:
		if _parts[suffix][u] == h.prefix:
			out.append(u)
	out.sort_custom(func(a: int, b: int) -> bool:
		return (a < h.unit) == (b < h.unit) and a < b or (a > h.unit and b < h.unit))
	return out


## Turns the rotors: at the speed the mod turns its rotor car (starting, flying, running down), measured
## between updates, since the updates themselves (a fifth of a turn apart and in 64ths) would jerk.
func _turn(h: Heli, m: Variant, rotor: Variant, ticks: float, delta: float) -> void:
	if rotor != null and rotor.oriented:
		var tick: float = rotor.to_tick
		var gap := tick - h.rotor_tick
		if h.rotor_tick < 0.0:
			h.spin_goal = FULL_SPIN if h.over.y > 0.05 else 0.0
			h.spin = h.spin_goal
		elif gap > 0.0:
			var turned := posmod(rotor.last_orient - h.rotor_orient, 1000) / 1000.0  # it only ever goes clockwise
			if gap <= MEASURE_TICKS:
				h.spin_goal = minf(turned / gap, FULL_SPIN)
			elif h.over.y > 0.05:
				h.spin_goal = FULL_SPIN
			elif turned == 0.0:
				h.spin_goal = 0.0
		if gap != 0.0:
			h.rotor_tick = tick
			h.rotor_orient = rotor.last_orient
	elif h.over.y <= 0.05:
		h.spin_goal = 0.0
	h.spin = lerpf(h.spin, h.spin_goal, 1.0 - exp(-delta * SPIN_EASE))
	if h.spin < 0.0002 and h.spin_goal == 0.0:
		h.spin = 0.0
	if h.spin == 0.0 or ticks <= 0.0:
		return
	# Kept over whole turns of both rotors (10 of the main one are 17 of the tail's).
	h.angle = fposmod(h.angle + h.spin * ticks, 10.0)
	for child in m.node.get_children():
		if not child.has_meta("part"):
			continue
		var part: ModelLibrary.AnimPart = child.get_meta("part")
		if not part.animation.is_empty():
			continue  # its pack moves it (vehicle_anim.gd)
		if part.kind.begins_with("heli_rotor"):
			_place(child, part, Vector3.UP, -h.angle * TAU)  # clockwise from above
		elif part.kind.begins_with("heli_tail"):
			_place(child, part, Vector3.RIGHT, -h.angle * TAIL_GEAR * TAU)


static func _place(mi: Node3D, part: ModelLibrary.AnimPart, axis: Vector3, angle: float) -> void:
	mi.transform = part.pivot * Transform3D(Basis(axis, angle), Vector3.ZERO) * part.pivot.affine_inverse()
