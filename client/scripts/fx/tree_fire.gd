extends RefCounted
## Fire on a tree (fire-flame-on-tree) as Factorio shows it: flames for a few seconds, then none, but black smoke
## lying over the burnt wood as a blanket for much longer. The numbers and one puff; tree_burns.gd keeps the fires,
## TreeSmokeNative says when each lets one go.
##
## From the prototype: flames in over fade_in_duration, initial_lifetime (300 ticks, the default) and out over
## fade_out_duration; fire-smoke-without-glow, in over smoke_fade_in_duration and out over smoke_fade_out_duration, 300
## ticks a puff, from half its size to three quarters (spread_duration 600). What of a fire outlives its flames lasts
## burnt_patch_lifetime (1800, the default). Seen in Factorio's own pictures of a burning wood (the review's `fire-3`,
## `burnt-1`): no smoke over fresh flames, none of the flames left in the middle of the wood while the smoke lies
## there, trunks bare by then, and how dense the smoke lies, which gives PUFFS a second and fire.
## --tree-state=old: flames until the fire is gone and three thin puffs in two seconds, as before.

const Switches := preload("res://scripts/switches.gd")
const SmokeStore := preload("res://scripts/world/smoke_store.gd")
const FIRE := "fire-flame-on-tree"
const SMOKE := "fire-smoke-without-glow"
const TICKS := 60.0
const FLAMES_IN := 120.0 / TICKS
const FLAMES := 300.0 / TICKS
const FLAMES_OUT := 100.0 / TICKS
const SMOKE_IN := 100.0 / TICKS
const SMOKE_OUT := 130.0 / TICKS
const SMOULDERS := 1800.0 / TICKS
const LIFE := 300.0 / TICKS
## The blanket over the burnt wood covers seven tenths of the ground (84 of 255 becomes 36, the smoke's own colour
## being 15). A fire on every 2.5 x 2.5 tiles does that with about five puffs in the air, each living five seconds:
## one a second. (The prototype's frequency, 0.125, read as puffs a tick would lay it on seven times as thick.)
const PUFFS := 1.0
const SIZE0 := 0.5
const SIZE1 := 0.75
const MOST := 1500  # puffs in the air: 300 fires' (as many as `gf` lists); more fires puff less often each
## Its colour (0.25 at 0.25 see-through) is the picture's own at a quarter: Factorio's tints are already multiplied by
## their alpha. A quarter laid over in screen brightness, as Factorio does, is this much in the linear light Godot
## blends in, for something near black: 1 - 0.75 ^ 2.2.
const OPACITY := 0.469
const WIND := Vector3(0.35, 0.0, 0.12)  # tiles a second: for a bridge that doesn't say the wind, and --smoke-data=old

static var _layer: Array = []
static var _wind := Vector2.ZERO  # Factorio's, turned towards slowly
static var old := Switches.value("--tree-state") == "old"


## How strong the flames are (0-1) on a tree that has burnt `age` seconds, `left` of them when the fire was taken away
## (-1: it is still there).
static func flames(age: float, left := -1.0) -> float:
	var out := FLAMES if left < 0.0 else minf(FLAMES, left)
	return clampf(age / FLAMES_IN, 0.0, 1.0) * clampf(1.0 - (age - out) / FLAMES_OUT, 0.0, 1.0)


## How much of its light a fire throws by day (`night` 0) and in the dark (1). Factorio's lights only take the
## darkness away: at noon there is none, and the ground under a fire is as bright as beside it.
static func light(night: float) -> float:
	return 1.0 if old else clampf(night, 0.0, 1.0)


## One puff over the fire at `at`, drawn by weapon_fx.gd `fx`.
static func puff(fx: Node, at: Vector3) -> void:
	var variations: Array = (fx.data.get("ts", {}) as Dictionary).get(SMOKE, {}).get("a", [])
	if variations.is_empty() or not variations[0] is Array or (variations[0] as Array).is_empty():
		return
	var layer: Array = variations[0][0]
	if _layer.is_empty():
		_layer = layer.duplicate(true)
		if not SmokeStore.enabled:
			_layer[11] = 1  # "glows": sprite_fx.gd doesn't dim it by night, its colour below does
	# (Cards of its own: whoever asks for a picture first sets how many there are.)
	var pool: String = fx._pool(_layer, true, false, MOST, 0.2, 0.3, "tree fire")
	if pool == "":
		return
	var wide: float = fx._width(layer)
	var pos := at + Vector3(randf_range(-0.5, 0.5), 1.2, randf_range(-0.5, 0.5))
	var card: Variant = fx.sprites.emit(pool, pos, wide * SIZE0, LIFE, shade(fx.sprites.night))
	if card == null:
		return
	card.size1 = wide * SIZE1
	card.fps = maxf(float(layer[5]), 0.05) * TICKS
	# starting_vertical_speed 0.008 tiles a tick, 0.05 either way, dying down by 0.035 of it a tick: the way it goes in
	# all, spread over its life. Not down into the ground.
	card.vel = drift(smoke_store(fx.world)) + Vector3(0.0, maxf(0.008 + randf_range(-0.05, 0.05), -0.01) / 0.035 / LIFE, 0.0)


## What the bridge says of smoke and wind (world.protos.smoke), or null.
static func smoke_store(world: Node) -> SmokeStore:
	var protos: Variant = world.get(&"protos") if world != null else null
	return protos.smoke if protos != null else null


## A frame of the wind, eased as machine_plumes.gd eases it.
static func blow(store: SmokeStore, delta: float) -> void:
	if store == null or store.wind == Vector2.ZERO:
		_wind = Vector2.ZERO
	else:
		_wind = store.wind if _wind == Vector2.ZERO else _wind.slerp(store.wind, clampf(delta * 0.5, 0.0, 1.0)).normalized()


## How fast and which way it drifts, tiles a second (the prototype's affected_by_wind).
static func drift(store: SmokeStore) -> Vector3:
	if store == null or not SmokeStore.enabled or _wind == Vector2.ZERO:
		return WIND
	return Vector3(_wind.x, 0.0, _wind.y) * store.wind_speed


## A puff's colour: the picture's own. Night and lamps are the shader's, as on all smoke (sprite_fx.gd _dim); with
## --smoke-data=old it is as dark as the moment it rises in.
static func shade(night: float) -> Color:
	if not SmokeStore.enabled:
		var dim := lerpf(1.0, 0.3, clampf(night, 0.0, 1.0))
		return Color(dim, dim, dim, OPACITY)
	return Color(1.0, 1.0, 1.0, OPACITY)
