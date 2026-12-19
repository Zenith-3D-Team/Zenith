extends RefCounted
## An inserter hand's swing between two samples of it, as Factorio moves it: the hand turns about its
## base at `rotation_speed` turns a tick and its reach changes at `extension_speed` tiles a tick, both
## at once, each at a constant speed until it is there, and the last step may be up to twice as long
## (a half turn takes ceil(0.5 / speed - 1) ticks: 35 for a basic inserter, 12 for a fast one, the
## counts the game shows). The hand only ever stops at its two ends, the pickup and the drop point
## (waiting for an item or for room), and the held item changes hands there. So from two samples of
## the hand (tick, angle, reach, held item) and the two end poses, where it was in between follows:
## a straight leg, a wait at an end then the leg (or the leg then the wait), or a visit to an end
## between them when the item changed. Near a belt the hand chases the item it takes and takes it
## short of the nominal pickup point, so when the samples say it couldn't have reached the end and
## come back in time, it turns round as far along the way as the time allows instead.
##
## A plan is keyframes [tick, angle, reach, item] with the hand moving straight between them (the
## angle unwrapped, so a plain lerp follows the sweep); `at` gives the pose at any tick of it.
## Pure functions: inserter_arms.gd uses them, tests/inserter_swing_test.gd checks them.

## A hand this close (tiles) to an end pose is at that end.
const END_NEAR := 0.35
## A hand that moved less than this (tiles) between two samples stood still.
const STILL := 0.02
## A turn longer than this (radians) is nearly a half circle either way: the sweep's side decides.
const AMBIGUOUS := 2.88  # 165 degrees
## A sample further than this (radians) from both end angles is on the sweep's side.
const SIDE_CLEAR := 0.44  # 25 degrees
## The base game's hand speeds by prototype name, when the bridge's `eprops` didn't say:
## [rotation, turns a tick; extension, tiles a tick] (data/base and space-age entities.lua).
const SPEEDS := {
	"burner-inserter": [0.013, 0.035], "inserter": [0.014, 0.035], "long-handed-inserter": [0.02, 0.05],
	"fast-inserter": [0.04, 0.1], "bulk-inserter": [0.04, 0.1], "stack-inserter": [0.04, 0.1],
}
const DEFAULT_SPEEDS := [0.014, 0.035]
## How much longer than the samples' gap the way to an end and back may take at the hand's speeds
## and still count as having reached it (the sampled point is the item as drawn, lifted mid-swing,
## so a turn about the base runs faster than the rotation speed): 1.6 fits; 1 is strict (tests).
static var reach_slack := 1.6
## Quality's inserter_speed_multiplier (1 + 0.3 x level; legendary is level 5).
const QUALITY_SPEED := {"uncommon": 1.3, "rare": 1.6, "epic": 1.9, "legendary": 2.5}


## The hand speeds of an inserter: `x` its prototype's `eprops` overlay (rs, es when the bridge sent
## them), `proto_name` for the table, `quality` its quality's name. [turns a tick, tiles a tick].
static func speeds(x: Dictionary, proto_name: String, quality: String) -> Array:
	var out: Array
	if x.has("rs") and x.has("es") and float(x["rs"]) > 0.0 and float(x["es"]) > 0.0:
		out = [float(x["rs"]), float(x["es"])]
	else:
		out = (SPEEDS.get(proto_name, DEFAULT_SPEEDS) as Array).duplicate()
	var q: float = QUALITY_SPEED.get(quality, 1.0)
	return [out[0] * q, out[1] * q]


static var _nat: RefCounted = null


static func _swing() -> RefCounted:
	if _nat == null:
		const NativeLibrary := preload("res://scripts/native_library.gd")
		if NativeLibrary.ensure() and ClassDB.class_exists("InserterSwingNative"):
			_nat = ClassDB.instantiate("InserterSwingNative")
	return _nat


static func _unpack_keys(flat: PackedFloat64Array) -> Array:
	var out: Array = []
	var n := flat.size()
	var i := 0
	while i + 3 < n:
		out.append([flat[i], flat[i + 1], flat[i + 2], int(flat[i + 3])])
		i += 4
	return out


## Ticks the hand takes to turn `d_angle` radians and change its reach by `d_reach` tiles, at `omega`
## turns a tick and `v` tiles a tick: both at once, the slower decides.
static func travel_ticks(d_angle: float, d_reach: float, omega: float, v: float, complete_rot := true, complete_ext := true) -> int:
	return _swing().travel_ticks(d_angle, d_reach, omega, v, complete_rot, complete_ext)


## Ticks one part (a turn or a stretch of `way`) takes at `speed` a tick; any way at all takes a tick.
static func _part_ticks(way: float, speed: float, complete: bool) -> int:
	return _swing().part_ticks(way, speed, complete)


## Where one part is `j` ticks into its way from `from` to `to` at `speed` a tick.
static func _part_at(from: float, to: float, speed: float, j: float) -> float:
	return _swing().part_at(from, to, speed, j)


## Keyframes of one leg from (k0: a0, r0) to (k1: a1, r1), the hand holding `item`.
static func leg(k0: float, a0: float, r0: float, k1: float, a1: float, r1: float, item: int, omega: float, v: float, complete: bool, end_item := -1) -> Array:
	return _unpack_keys(_swing().leg(k0, a0, r0, k1, a1, r1, item, omega, v, complete, end_item))


static func hand_pos(angle: float, reach: float) -> Vector2:
	return _swing().hand_pos(angle, reach)


## Whether the pose is within `tol` tiles of the end pose `e` ([angle, reach]; [] unknown).
static func near(angle: float, reach: float, e: Array, tol := END_NEAR) -> bool:
	return _swing().near(angle, reach, PackedFloat64Array(e), tol)


## The signed turn from `from` to `to` (radians).
static func delta(from: float, to: float, side: float, ambiguous := AMBIGUOUS) -> float:
	return _swing().delta(from, to, side, ambiguous)


## Whether a sample at this angle is clear of both end angles: on the sweep's side.
static func on_side(angle: float, pick: Array, drop: Array) -> bool:
	return _swing().on_side(angle, PackedFloat64Array(pick), PackedFloat64Array(drop))


## Keyframes [tick, angle, reach, item] from sample A to sample B.
static func plan(ka: float, aa: float, ra: float, ia: int, kb: float, ab: float, rb: float, ib: int,
		pick: Array, drop: Array, omega: float, v: float, side: float, belt_pick := false, last_item := 0) -> Array:
	var s := PackedFloat64Array([ka, aa, ra, ia, kb, ab, rb, ib])
	return _unpack_keys(_swing().plan(s, PackedFloat64Array(pick), PackedFloat64Array(drop), omega, v, side, belt_pick, last_item, reach_slack))


## The pose [angle, reach, item] a plan gives at tick `t`.
static func at(keys: Array, t: float) -> Array:
	var flat := PackedFloat64Array()
	flat.resize(keys.size() * 4)
	for i in keys.size():
		var k: Array = keys[i]
		var o := i * 4
		flat[o] = float(k[0])
		flat[o + 1] = float(k[1])
		flat[o + 2] = float(k[2])
		flat[o + 3] = float(k[3])
	var p: PackedFloat64Array = _swing().at(flat, t)
	return [p[0], p[1], int(p[2])] if p.size() >= 3 else [0.0, 0.0, 0]


## Event kinds (the bridge's `ie`, docs/PROTOCOL.md): the hand took (count rose), dropped (count
## fell), its status changed, its position was read (a resync, or a probe mid-swing), it is gone.
enum Ev { PICKED = 1, DROPPED = 2, STATUS = 3, SYNC = 4, GONE = 5 }
## Status codes (`ie` STATUS and SYNC records): working, waiting for items, for room, for more
## items (a stack inserter's hand filling), low power, no power or fuel, frozen, disabled, waiting
## for something else, other. A hand under one of SLOW doesn't move as its speeds say: it is drawn
## from its positions (the samples) instead.
enum Code { WORKING = 0, SOURCE = 1, SPACE = 2, MORE = 3, LOW = 4, NO_POWER = 5, FROZEN = 6, DISABLED = 7, WAIT = 8, OTHER = 9 }
const SLOW := {Code.LOW: true, Code.NO_POWER: true, Code.FROZEN: true, Code.DISABLED: true}


## Keyframes [tick, angle, reach, item] from event `e0` to event `e1` (or on past `e0` when `e1` is empty).
static func plan_events(e0: Array, e1: Array, pick: Array, drop: Array, omega: float, v: float, side: float) -> Array:
	return _unpack_keys(_swing().plan_events(PackedFloat64Array(e0), PackedFloat64Array(e1), PackedFloat64Array(pick), PackedFloat64Array(drop), omega, v, side))


## Where the hand is `ticks` after its newest sample (angle `an`, reach `rn`, holding `item`). [angle, reach, item].
static func extrapolate(an: float, rn: float, item: int, still: bool, pick: Array, drop: Array,
		omega: float, v: float, side: float, ticks: float) -> Array:
	var p: PackedFloat64Array = _swing().extrapolate(an, rn, item, still, PackedFloat64Array(pick), PackedFloat64Array(drop), omega, v, side, ticks)
	return [p[0], p[1], int(p[2])] if p.size() >= 3 else [an, rn, item]
