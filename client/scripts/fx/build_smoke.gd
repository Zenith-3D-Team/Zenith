extends RefCounted
## The puff of smoke Factorio shows round an entity as it is built. The docs: an entity's `created_smoke` is
## "the smoke that is shown when the entity is placed", smoke-building unless the prototype names another (none in
## the base game or Space Age does), and the flag `player-creation` "enables smoke to be created automatically
## when building the entity". So what players build has it, rails too; ghosts, tiles, trees, plants, ore,
## remnants, enemies and nests have none.
## smoke-building (base smoke.lua): smoke-fast.png in its own grey, no tint, 50 px at scale 0.5, animation speed 0.5,
## 45 ticks, the last 20 fading, movement_slow_down_factor 0.96, no wind.
## Where the puffs stand and how many there are is not in the data; the docs say "around the new entity". Here: one
## a tile along the edge of its box, drifting outwards. The box is its collision box: rails have one only because
## "the prototype needs something that is used to generate building smokes" (trains.lua). The client knows other
## entities' selection boxes, a fraction of a tile larger.
## Cars, trains and spidertrons come as movers, not as an `add`: for them the bridge says when one was placed
## (`esnd` `bt`).
## `--build-smoke=off`: the few brown puffs over what is built within 16 tiles of the character, as before.

const Switches := preload("res://scripts/switches.gd")
const SpriteFx := preload("res://scripts/fx/sprite_fx.gd")

static var on := Switches.on("--build-smoke")

const SHEET := "build-smoke"
const WIDTH := 50.0 * 0.5 / 32.0
const LIFE := 45.0 / 60.0
## The speed the data gives smoke-building where it does (`speed_from_center` 0.03 tiles a tick under a
## spidertron's foot).
const SPEED := 0.03 * 60.0
## 0.96 a tick, as sprite_fx.gd's drag a second.
const DRAG := (1.0 - 0.96) * 60.0
const HEIGHT := 0.25
## How far from the point looked at a build shows its puff.
const RANGE := 45.0
const MIN_PUFFS := 4
const MAX_PUFFS := 24
## Cards a frame at most: a blueprint many robots build at once.
const MAX_FRAME := 192

## Entity types without `player-creation` that the bridge can send an `add` for.
const NO_SMOKE := {
	"entity-ghost": true, "tile-ghost": true, "item-entity": true, "item-request-proxy": true,
	"resource": true, "tree": true, "plant": true, "fish": true, "cliff": true, "simple-entity": true,
	"corpse": true, "rail-remnants": true, "character-corpse": true, "character": true,
	"unit": true, "unit-spawner": true, "turret": true, "spider-unit": true, "segmented-unit": true, "segment": true,
	"asteroid": true,
}

## Rails' collision boxes (half sizes; trains.lua, elevated-rails.lua): their selection boxes are far smaller.
const RAIL_HALF := {
	"straight-rail": Vector2(1.0, 1.0), "half-diagonal-rail": Vector2(0.75, 2.236),
	"curved-rail-a": Vector2(0.75, 2.516), "curved-rail-b": Vector2(0.75, 2.441), "rail-ramp": Vector2(1.8, 7.8),
}

static var _frame := -1
static var _spent := 0


static func has_smoke(type: String) -> bool:
	return not NO_SMOKE.has(type)


## An entity's box, from the middle: [least, most] corner, facing north.
static func box_of(type: String, box_min: Vector2, box_max: Vector2) -> Array:
	var half: Variant = RAIL_HALF.get(type.trim_prefix("elevated-"))
	if half == null:
		return [box_min, box_max]
	return [-half, half]


static func puffs_for(size: Vector2) -> int:
	return clampi(roundi(2.0 * (size.x + size.y)), MIN_PUFFS, MAX_PUFFS)


## The point `t` (0 to 1) of the way round a box's edge.
static func edge_point(box: Rect2, t: float) -> Vector2:
	var d := t * 2.0 * (box.size.x + box.size.y)
	if d < box.size.x:
		return box.position + Vector2(d, 0.0)
	d -= box.size.x
	if d < box.size.y:
		return box.position + Vector2(box.size.x, d)
	d -= box.size.y
	if d < box.size.x:
		return box.end - Vector2(d, 0.0)
	return Vector2(box.position.x, box.end.y - (d - box.size.x))


## The puff round what was built on `box` (tiles), its foot at height `y`, the box turned clockwise round its
## middle by `turn` (radians). Returns how many cards it got.
static func puff(sprites: SpriteFx, box: Rect2, y := 0.0, turn := 0.0) -> int:
	var frame := Engine.get_process_frames()
	if frame != _frame:
		_frame = frame
		_spent = 0
	var n := puffs_for(box.size)
	if _spent + n > MAX_FRAME:
		return 0
	_spent += n
	var centre := box.get_center()
	var made := 0
	for i in n:
		var at := centre + (edge_point(box, (float(i) + randf_range(0.2, 0.8)) / float(n)) - centre).rotated(turn)
		var c := sprites.emit(SHEET, Vector3(at.x, y + HEIGHT, at.y), WIDTH, LIFE)
		if c == null:
			break
		var out := (at - centre).normalized() * SPEED * randf_range(0.5, 1.0)
		c.vel = Vector3(out.x, 0.0, out.y)
		c.drag = DRAG
		made += 1
	return made
