extends RefCounted
## How long a fire on the ground (fire-flame, a flamethrower's) shows flames. The game lists the fire, but tells mods
## neither how long it still burns nor when it is given fuel (LuaEntity.time_to_live isn't there for a fire), so it is
## reckoned from the prototype: a new one burns initial_lifetime, each load of fuel adds lifetime_increase_by, one every
## lifetime_increase_cooldown at most, never more than maximum_lifetime from now; the last fade_out_duration ticks it dies
## down. Fuel is what a stream lands on it: weapon_fx.gd knows where each one lands.
##
## Where something isn't known it is reckoned long, not short (a fire the game lists and we show without flames would be
## worse than one that burns a little on): every landing near counts as fuel, a fire come upon has its longest life, and
## one that no stream lit may have been made with many flames. In Factorio's own pictures of a fire made with twenty
## (window3 `fire-1`, `fire-2`) its flames are full after 120 ticks and gone after 480: 120 + 20 x 10 fits.
## --tree-state=old: flames for as long as the game lists the fire.

const TICKS := 60.0
const REACH := 3.0  # tiles from where a stream lands that it feeds a fire (flamethrower streams: a radius of 2.5)
const FLAMES := 20  # it may have been made with, when no stream was near
const FLAMES_LIT := 2  # that Factorio's own streams ask for at most (initial_ground_flame_count)
const EVERY := 0.1  # seconds between two looks at what the streams feed


## When its flames are out, in seconds from now. `life`: weapon_fx.json `fi` [initial_lifetime, lifetime_increase_by,
## lifetime_increase_cooldown, maximum_lifetime, delay_between_initial_flames]. `met`: come upon, not seen starting.
static func starts(life: Array, streamed: bool, met: bool) -> float:
	if life.size() < 5:
		return INF
	if met:
		return maxf(float(life[3]), float(life[0])) / TICKS
	return (float(life[0]) + (FLAMES_LIT if streamed else FLAMES) * float(life[4])) / TICKS


## The same for a fire with `left` seconds to go that has been fed for `seconds`.
static func fed(life: Array, left: float, seconds: float) -> float:
	if life.size() < 5:
		return INF
	var loads := seconds * TICKS / maxf(float(life[2]), 1.0)
	var most := maxf(float(life[3]) / TICKS, left)
	return minf(maxf(left, 0.0) + loads * float(life[1]) / TICKS, most)


## How strong the flames are (0 to 1) with `left` seconds to go.
static func strength(left: float, fade_out: float) -> float:
	return clampf(left / maxf(fade_out, 0.01), 0.0, 1.0)


## Whether a stream landing at one of `landings` feeds a fire at `at`.
static func feeds(landings: PackedVector2Array, at: Vector3) -> bool:
	for p in landings:
		if p.distance_squared_to(Vector2(at.x, at.z)) <= REACH * REACH:
			return true
	return false
