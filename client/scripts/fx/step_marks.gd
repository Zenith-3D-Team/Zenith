extends Node3D
## The player's character marking the ground as it walks: a boot print where the foot was,
## what the step kicks up (dust, grit, leaf flecks) and, while an add-on makes weather (weather_state.gd),
## spray, puddle splashes and wet prints. fx.gd calls step() on each footfall and lift_off() as a foot leaves
## the ground: the run's feet slide on it, so the print and the dust are where the boot leaves, the splash where
## it comes down. A rig that can't say when it leaves has them all at the footfall. Every ground that can be walked
## on takes a print and gives dust, paving too: a base is mostly concrete and grass, where Factorio's own
## character leaves neither. `--step-marks=factorio`: Factorio's rule and sizes, the character's footprint
## particle on dirt, sand and red desert only, 10 s, and its movement_triggers' particles by tile.
## Two MultiMesh rings (prints, bits), aged in their shaders from `now`, hidden while nothing is left to
## show. `--step-marks=off` or Settings > Graphics "Footprints & step effects" off: none of it, only fx.gd's
## one puff a step, as before.

const Switches := preload("res://scripts/switches.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const GroundHeight := preload("res://scripts/world/ground_height.gd")
const WeatherState := preload("res://scripts/world/weather_state.gd")
const PRINT_SHADER := preload("res://shaders/step_prints.gdshader")
const BITS_SHADER := preload("res://shaders/step_bits.gdshader")

static var enabled: bool = Switches.on("--step-marks")
static var as_factorio: bool = Switches.value("--step-marks") == "factorio"

const MAX_PRINTS := 256
const MAX_BITS := 640
const CLOCK_WRAP := 10000.0
## Just above the vehicles' tracks (-28): a print in a rut shows.
const PRINT_PRIORITY := -27
## Factorio's character-footprint-particle: 600 ticks, fading over the last 125 (step_prints.gdshader).
const PRINT_LIFE := 10.0
## Prints everywhere: longer, and a little larger than the boot, to be seen from the usual height.
const LONG_LIFE := 20.0
const LONG_SIZE := 1.45
## The print's kinds (step_prints.gdshader): pressed into the ground, water or dirt left on a hard floor.
const PRESSED := 1.0
const WATER := 2.0
const DIRT := 3.0
## Factorio's right/left_footprint_offset, for a character drawn without feet to ask.
const FOOT_SIDE := 0.1

## What step() did, for fx.gd: the foot is in a puddle (Factorio's shallow water sound), and the old
## puff has no place (the new dust is there, or the ground is damp).
const IN_PUDDLE := 1
const NO_PUFF := 2

## Bits' kinds (step_bits.gdshader).
const GRIT := 0
const DUST := 1
const LEAF := 2
const DROP := 3
const RING := 4

## The tiles Factorio's character leaves prints on (character's footprint_particles).
const PRINT_TILES := {
	"dry-dirt": true, "dirt-1": true, "dirt-2": true, "dirt-3": true, "dirt-4": true, "dirt-5": true,
	"dirt-6": true, "dirt-7": true, "sand-1": true, "sand-2": true, "sand-3": true,
	"nuclear-ground": true, "red-desert-0": true, "red-desert-1": true, "red-desert-2": true, "red-desert-3": true,
}
## Factorio's movement_triggers.character: tile -> [dust, small stones, leaf flecks] a step.
const KICK := {
	"grass-1": [2, 4, 5], "grass-2": [2, 4, 5], "grass-3": [2, 5, 10], "grass-4": [2, 4, 5],
	"sand-1": [5, 1, 0], "sand-2": [10, 0, 0], "sand-3": [10, 3, 0],
	"red-desert-0": [10, 5, 4], "red-desert-1": [7, 5, 0], "red-desert-2": [7, 5, 0], "red-desert-3": [7, 5, 0],
	"dirt-1": [7, 5, 0], "dirt-2": [7, 5, 0], "dirt-3": [7, 5, 0], "dirt-4": [7, 5, 0], "dirt-5": [7, 5, 0],
	"dirt-6": [7, 5, 0], "dirt-7": [7, 5, 0], "dry-dirt": [7, 5, 0], "landfill": [7, 5, 0], "nuclear-ground": [7, 5, 0],
}

## The dust's colour (_dust_colour): the soil under grass, how much deeper the hue, and its brightness
## as LIGHT * the soil's ^ LIFT: nearly three times on dark dirt, half as much again on pale sand.
const GRASS_SOIL := Color(0.13, 0.075, 0.030)
const DUST_HUE := 1.12
const DUST_LIGHT := 1.0
const DUST_LIFT := 0.55

## Dust puffs, small stones and leaf flecks a step where KICK has no row (paving, the other planets' ground).
const KICK_FLOOR := [6, 3, 0]
const KICK_OTHER := [6, 4, 0]
const FLOOR_DUST := Color(0.42, 0.38, 0.32)
## How _kick() draws them: Factorio's particles are pixels wide, lost on busy ground from the usual height.
const KICK_SMALL := {"dust": 0.32, "dust_size": 1.0, "dust_life": 1.0, "dust_speed": 1.0, "size": 1.0, "speed": 1.0}
const KICK_LARGE := {"dust": 0.52, "dust_size": 2.8, "dust_life": 1.75, "dust_speed": 2.0, "size": 1.35, "speed": 1.15}

## Ground wetness (0 to 1) from which a step raises no dust, throws drops, and marks grass as mud.
const DAMP := 0.2
const WET := 0.4
const MUD := 0.55
const PUDDLE_DEPTH := 0.5
## What the terrain adds to the puddles' noise: is_floor * 0.05 on hard floors, on soil cavity * 0.10, the
## ground texture's hollows, which can't be asked for here: none, so that no splash comes down beside the water
## (step_marks_measure.gd).
const FLOOR_LOW := 0.05
const SOIL_LOW := 0.0
## Steps after a puddle or shallow water that leave wet prints on hard floors, each fainter.
const WET_STEPS := 8
## WeatherState's puddle ripples are 64 slots shared with vehicles: none from steps with this many live.
const RIPPLES_KEPT_FREE := 48

var _prints: MultiMesh = null
var _prints_node: MultiMeshInstance3D = null
var _prints_mat: ShaderMaterial = null
var _bits: MultiMesh = null
var _bits_node: MultiMeshInstance3D = null
var _bits_mat: ShaderMaterial = null
var _print_next := 0
var _prints_used := 0
var _prints_left := 0.0  # seconds until the newest print has faded
var _bit_next := 0
var _bits_used := 0
var _bits_left := 0.0
var _clock := 0.0
var _soles_wet := 0  # steps still to leave wet prints
var _down: Array[bool] = [false, false]  # the left and the right foot came down in this walk and are still to leave a print
var _soles_at: Array[float] = [0.0, 0.0]  # how wet the left and the right sole came down, for the print it leaves

## Which half of a step _land() draws.
enum { BOTH, FALL, LIFT }



## The switch and the setting both on.
static func on() -> bool:
	return enabled and bool(Settings.get_value("graphics", "step_marks"))


## Factorio's hard floors: a wet sole shows on them, a dry one doesn't.
static func is_floor(tile: String) -> bool:
	return "concrete" in tile or "stone-path" in tile or "foundation" in tile


func _ready() -> void:
	if enabled:
		_ensure_meshes()


func _ensure_meshes() -> void:
	if _prints != null:
		return
	_prints_mat = _material(PRINT_SHADER, PRINT_PRIORITY)
	_prints_node = _ring("StepPrints", MAX_PRINTS, _prints_mat)
	_prints = _prints_node.multimesh
	_bits_mat = _material(BITS_SHADER, 0)
	_bits_node = _ring("StepBits", MAX_BITS, _bits_mat)
	_bits = _bits_node.multimesh


static func _material(shader: Shader, priority: int) -> ShaderMaterial:
	var mat := ShaderMaterial.new()
	mat.shader = shader
	mat.render_priority = priority
	mat.set_shader_parameter("now", 0.0)
	return mat


func _ring(node_name: String, count: int, mat: ShaderMaterial) -> MultiMeshInstance3D:
	var quad := QuadMesh.new()
	quad.size = Vector2.ONE
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.use_custom_data = true
	mm.mesh = quad
	mm.instance_count = count
	mm.visible_instance_count = 0
	var node := MultiMeshInstance3D.new()
	node.name = node_name
	node.multimesh = mm
	node.material_override = mat
	node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	node.visible = false
	add_child(node)
	return node


## The footfalls since the last call (`falls`, 1 or more), `right` the last one's foot. `avatar` is the
## character (avatar.gd), `travel` which way it moved over the ground since the step before, `ground` a
## Callable(Vector2) -> fx.gd _ground_under()'s answer, `under` that answer for the character's own
## tile (asked again only for a foot on another tile), `space` on a platform. `draw` false (effects off):
## only what the sound needs. Answers IN_PUDDLE | NO_PUFF.
func step(avatar: Node3D, falls: int, travel: Vector2, under: Array, ground: Callable,
		space: bool, draw: bool) -> int:
	if falls <= 0 or not _on_ground(avatar):
		return 0
	var up: Vector3 = avatar.lifted()
	var stage := FALL if avatar.tells_lifts() else BOTH
	var yaw := avatar.rotation.y
	var forward := Vector2(-sin(yaw), -cos(yaw))
	var side := Vector2(cos(yaw), -sin(yaw))  # the character's right
	var body := Vector2(avatar.position.x + up.x, avatar.position.z + up.z)
	var home := Vector2i(floori(avatar.position.x), floori(avatar.position.z))
	var right: bool = avatar.foot_right()
	var foot := _foot_offset(avatar, body, forward, side, right)
	var flags := 0
	for back in range(mini(falls, 2) - 1, -1, -1):
		var is_right := right if back == 0 else not right
		var at := body + forward * foot.x + side * (foot.y if back == 0 else -foot.y)
		if back > 0:
			at -= travel.normalized() * float(avatar.stride_length()) * 0.5
		var here := under if Vector2i(floori(at.x), floori(at.y)) == home else ground.call(at) as Array
		flags = _land(at, yaw, is_right, here, up.y, space, draw, stage)
	return flags


## The feet that left the ground in this frame (avatar.gd's take_lifts()); `moved`: how far the body went in it.
func lift_off(avatar: Node3D, lifts: Array, moved: Vector2, ground: Callable, space: bool) -> void:
	if not _on_ground(avatar):
		return
	var up: Vector3 = avatar.lifted()
	var yaw := avatar.rotation.y
	var body := Vector2(avatar.position.x + up.x, avatar.position.z + up.z)
	for foot: Array in lifts:
		if not _down[int(foot[0])]:
			continue  # the walk's first: that foot stood elsewhere, and never came down where the run has it
		_down[int(foot[0])] = false
		var off: Vector2 = foot[2]
		var at := body - moved * float(foot[1]) + Vector2(cos(yaw), -sin(yaw)) * off.x + Vector2(-sin(yaw), -cos(yaw)) * off.y
		_land(at, yaw, foot[0], ground.call(at), up.y, space, true, LIFT)


## The character stands still (or rides): the feet have to come down again before they leave prints.
func stand() -> void:
	_down.fill(false)


## Neither jumping nor held off the ground by an add-on.
static func _on_ground(avatar: Node3D) -> bool:
	return not avatar.in_air() and (avatar.lifted() as Vector3).y - float(avatar.stand_lift()) <= 0.1


## The foot that just came down, as [ahead of, right of] the body: where the pose has it (the skeleton's
## foot, either rig), else Factorio's offset across the body.
static func _foot_offset(avatar: Node3D, body: Vector2, forward: Vector2, side: Vector2, right: bool) -> Vector2:
	var fallback := Vector2(0.0, FOOT_SIDE if right else -FOOT_SIDE)
	var frame: Variant = avatar.frame_of("right_foot" if right else "left_foot")
	if not frame is Transform3D:
		return fallback
	var o: Vector3 = (frame as Transform3D).origin
	var to := Vector2(o.x, o.z) - body
	if not to.is_finite() or to.length() > 1.5:
		return fallback
	return Vector2(to.dot(forward), to.dot(side))


## One foot down at `at`, or with `stage` LIFT leaving it.
func _land(at: Vector2, yaw: float, right: bool, here: Array, lift: float, space: bool, draw: bool, stage := BOTH) -> int:
	var tile := str(here[4])  # "": on a belt, rails or a heat pipe
	var weather := WeatherState.active and not space
	var wet := float(WeatherState.state.get("ground_wetness", 0.0)) if weather else 0.0
	var rain := float(WeatherState.state.get("rain_ripples", 0.0)) if weather and not as_factorio else 0.0
	if rain > 0.05:  # falling rain lays the dust at once, long before the ground is soaked
		wet = maxf(wet, DAMP + 0.4 * rain)
	var shallow: bool = tile != "" and bool(here[5])
	var puddle := weather and tile != "" and not shallow and _puddle_at(at, FLOOR_LOW if is_floor(tile) else SOIL_LOW) >= PUDDLE_DEPTH
	var dusty := KICK.has(tile) if as_factorio else tile != "" and not space
	var flags := (IN_PUDDLE if puddle else 0) | (NO_PUFF if puddle or wet >= DAMP or dusty else 0)
	var soles := _soles_at[int(right)] if stage == LIFT else float(_soles_wet) / WET_STEPS
	if stage != LIFT:
		_down[int(right)] = true
		_soles_at[int(right)] = soles
		if (puddle or shallow) and weather:
			_soles_wet = WET_STEPS
		elif _soles_wet > 0:
			_soles_wet -= 1
	if not draw or (stage == LIFT and (puddle or shallow)):
		return flags
	_ensure_meshes()
	var tint: Color = (here[1] as Color).srgb_to_linear() if here[1] is Color else Color(0.15, 0.11, 0.06)
	var from := Vector3(at.x, GroundHeight.at(at.x, at.y) + lift + 0.02, at.y)
	if shallow:
		_spray(from, 3, 1.0)
		return flags
	if puddle:
		if not WeatherState.splashes_disabled:
			_spray(from, 14 if as_factorio else 20, 1.5, 1.0 if as_factorio else 1.5)
			_bit(from, Vector3.UP, 0.75, 0.55, RING, Color(0.40, 0.45, 0.50, 0.16))
			if WeatherState.active_impulse_count() < RIPPLES_KEPT_FREE:
				WeatherState.add_impulse(WeatherState.owner, at, Vector2.ZERO, 1.0, 0.55, 0.8)
		return flags
	if not as_factorio:
		if tile != "" and not space:
			_land_anywhere(at, from, yaw, right, tile, tint, wet, soles, stage)
		return flags
	if stage == FALL:
		pass
	elif PRINT_TILES.has(tile):
		_print(at, yaw, right, 1.0 if tile.begins_with("sand") else lerpf(1.9, 1.35, wet), maxf(wet, soles))
	elif wet >= MUD and tile.begins_with("grass"):
		_print(at, yaw, right, 0.75 * smoothstep(MUD - 0.15, 0.85, wet), wet)
	elif soles > 0.0 and is_floor(tile):
		_print(at, yaw, right, pow(soles, 0.6) * (1.0 - 0.4 * wet), 1.0, WATER)
	if wet < DAMP:
		if stage != FALL:
			_kick(from, tile, tint)
	elif stage != LIFT and wet >= WET and not WeatherState.splashes_disabled:
		_spray(from, 3 + roundi(4.0 * wet), 0.55 + 0.45 * wet)
	return flags


## A foot down on open ground that is no puddle: a print and dust, or when the ground is wet a print and a splash.
func _land_anywhere(at: Vector2, from: Vector3, yaw: float, right: bool, tile: String, tint: Color, wet: float,
		soles: float, stage: int) -> void:
	var paved := is_floor(tile)
	if stage == FALL:
		pass
	elif paved:
		var film := maxf(soles, wet)
		if film >= DAMP:
			_print(at, yaw, right, 0.7 + 0.5 * film, 1.0, WATER, PRINT_LIFE, LONG_SIZE)
		else:
			_print(at, yaw, right, 1.0, 0.0, DIRT, LONG_LIFE, LONG_SIZE)
	else:
		_print(at, yaw, right, lerpf(1.4 if "sand" in tile or "snow" in tile else 1.9, 1.7, wet), maxf(wet, soles),
			PRESSED, LONG_LIFE, LONG_SIZE)
	if wet < DAMP:
		if stage != FALL:
			_kick(from, tile, tint)
	elif stage != LIFT and not WeatherState.splashes_disabled:
		_spray(from, 8 + roundi(12.0 * wet), 0.9 + 0.5 * wet, 1.7)
		if paved:  # soil drinks it: no ring
			_bit(from, Vector3.UP, 0.6 + 0.35 * wet, 0.5, RING, Color(0.55, 0.60, 0.65, 0.16 + 0.20 * wet))


## How deep the puddle the terrain draws at `at` is, 0 to 1: weather_surface.gdshaderinc's weather_apply_ground()
## in the shader's 32-bit numbers. The noise's hash magnifies rounding, so in 64 bits (GDScript's floats,
## WeatherNative.puddle_depth_at) the puddles lie elsewhere; Vector2 and Vector3 hold and work in 32.
static func _puddle_at(at: Vector2, low := 0.0) -> float:
	var amount := clampf(float(WeatherState.state.get("puddle_amount", 0.0)), 0.0, 1.0)
	if amount <= 0.001:
		return 0.0
	var level := GroundHeight.normal(at.x, at.y).y if GroundHeight.is_on() else 1.0
	var thresh := lerpf(0.73, 0.51, amount)
	return smoothstep(thresh, thresh + 0.045, _puddle_noise(at, float(WeatherState.state.get("puddle_scale", 0.12))) + low) \
		* smoothstep(0.92, 0.985, level) * smoothstep(0.0, 0.08, amount)


static func _puddle_noise(at: Vector2, scale: float) -> float:
	var p := at * maxf(scale, 0.02)
	var fine := _vnoise(p * 2.9 + Vector2(17.1, -9.4))
	p += Vector2(3.7, 11.3)
	var n := 0.5 * _vnoise(p)
	p = (Vector2(0.8, 0.6) * p.x + Vector2(-0.6, 0.8) * p.y) * 2.03
	n += 0.3 * _vnoise(p)
	p = (Vector2(0.8, 0.6) * p.x + Vector2(-0.6, 0.8) * p.y) * 2.01
	return n + 0.2 * _vnoise(p) + (fine - 0.5) * 0.14


static func _vnoise(x: Vector2) -> float:
	var i := x.floor()
	var f := x - i
	var u := f * f * (Vector2(3.0, 3.0) - f * 2.0)
	return lerpf(lerpf(_hash12(i), _hash12(i + Vector2(1.0, 0.0)), u.x),
		lerpf(_hash12(i + Vector2(0.0, 1.0)), _hash12(i + Vector2(1.0, 1.0)), u.x), u.y)


## noise.gdshaderinc's hash12(), each step rounded to 32 bits as there.
static func _hash12(p: Vector2) -> float:
	p = p.posmod(4096.0)
	var p3 := Vector3(p.x, p.y, p.x) * 0.1031
	p3 -= p3.floor()
	var d := p3.dot(Vector3(p3.y, p3.z, p3.x) + Vector3(33.33, 33.33, 33.33))
	p3 += Vector3(d, d, d)
	var h := (Vector2(p3.x, 0.0) + Vector2(p3.y, 0.0)) * p3.z
	return h.x - floorf(h.x)


## The dust of `tile`, a little lighter than its soil (linear). A tile's map colour (`tint`) is paler than the
## ground drawn, so its hue is deepened first; the sky's light would turn it grey. Grass throws the soil
## under it, as Factorio's brown dust does.
static func _dust_colour(tile: String, tint: Color) -> Color:
	var soil := GRASS_SOIL if tile.begins_with("grass") else tint
	var grey := maxf(soil.get_luminance(), 0.001)
	var light := DUST_LIGHT * pow(grey, DUST_LIFT) / grey
	return Color(maxf(grey + (soil.r - grey) * DUST_HUE, 0.0) * light, maxf(grey + (soil.g - grey) * DUST_HUE, 0.0) * light,
		maxf(grey + (soil.b - grey) * DUST_HUE, 0.0) * light)


## What the step throws up on a dry `tile`: with `--step-marks=factorio` as many as Factorio's particles and as
## small, nothing where it has none.
func _kick(from: Vector3, tile: String, tint: Color) -> void:
	if as_factorio and not KICK.has(tile):
		return
	var paved := is_floor(tile)
	var n: Array = KICK.get(tile, KICK_FLOOR if paved else KICK_OTHER)
	var puffs := int(n[0]) if as_factorio else clampi(int(n[0]), 6, 9)
	var look := KICK_SMALL if as_factorio else KICK_LARGE
	var size := float(look["size"])
	var speed := float(look["speed"])
	var soil := FLOOR_DUST if paved else _dust_colour(tile, tint)
	var stone := FLOOR_DUST if paved else tint
	for i in puffs:
		var shade := randf_range(0.9, 1.15)
		_bit(from + _around(0.16), _fling(0.55, 0.15, 0.6) * float(look["dust_speed"]), randf_range(0.16, 0.30) * float(look["dust_size"]),
			randf_range(0.45, 0.85) * float(look["dust_life"]), DUST, Color(soil.r * shade, soil.g * shade, soil.b * shade, float(look["dust"])))
	for i in int(n[1]):
		var shade := randf_range(0.55, 1.05)
		_bit(from + _around(0.12), _fling(0.9, 0.7, 1.7) * speed, randf_range(0.022, 0.042) * size, randf_range(0.35, 0.6) * speed, GRIT,
			Color(stone.r * shade, stone.g * shade, stone.b * shade, 1.0))
	for i in int(n[2]):
		var green := Color(0.075, 0.12, 0.012).lerp(Color(0.24, 0.20, 0.045), randf())
		_bit(from + _around(0.16), _fling(0.8, 0.8, 1.8) * speed, randf_range(0.04, 0.075) * size, randf_range(0.45, 0.8) * speed, LEAF, green)


## `count` drops thrown up and out, `force` 1 a wet step, `large` times the size.
func _spray(from: Vector3, count: int, force: float, large := 1.0) -> void:
	for i in count:
		_bit(from + _around(0.09), _fling(1.0 * force, 0.8 * force, 1.7 * force), randf_range(0.018, 0.032) * lerpf(1.0, force, 0.5) * large,
			0.7, DROP, Color(0.42, 0.47, 0.52, 0.45 if large <= 1.0 else 0.6))


static func _around(r: float) -> Vector3:
	return Vector3(randf_range(-r, r), 0.0, randf_range(-r, r))


static func _fling(out: float, up_min: float, up_max: float) -> Vector3:
	var a := randf() * TAU
	var s := out * randf_range(0.35, 1.0)
	return Vector3(cos(a) * s, randf_range(up_min, up_max), sin(a) * s)


## A print's place, `made` (when, on the clock) in the origin's y: the shader asks the ground for the height,
## and Compatibility keeps custom data in half floats, too coarse for the clock after some minutes.
static func _print_transform(at: Vector2, yaw: float, made: float) -> Transform3D:
	return Transform3D(Basis(Vector3.UP, yaw), Vector3(at.x, made, at.y))


## A bit's place. The columns aren't a turn: x the velocity (tiles a second), y's x when it was made, z's y the seed.
static func _bit_transform(from: Vector3, vel: Vector3, made: float) -> Transform3D:
	return Transform3D(Basis(vel, Vector3(made, 1.0, 0.0), Vector3(0.0, randf(), 1.0)), from)


## `kind` PRESSED, WATER or DIRT; `size` times the sole's.
func _print(at: Vector2, yaw: float, right: bool, strength: float, wet: float, kind := PRESSED,
		life := PRINT_LIFE, size := 1.0) -> void:
	var i := _print_next
	_print_next = (i + 1) % MAX_PRINTS
	_prints_used = maxi(_prints_used, i + 1)
	_prints_left = maxf(_prints_left, life)
	_prints.set_instance_transform(i, _print_transform(at, yaw, _clock))
	_prints.set_instance_color(i, Color(strength, size, 0.0))
	_prints.set_instance_custom_data(i, Color(0.0, life, kind if right else -kind, wet))
	_show(_prints_node, _prints_used)


func _bit(from: Vector3, vel: Vector3, size: float, life: float, kind: int, color: Color) -> void:
	var i := _bit_next
	_bit_next = (i + 1) % MAX_BITS
	_bits_used = maxi(_bits_used, i + 1)
	_bits_left = maxf(_bits_left, life)
	_bits.set_instance_transform(i, _bit_transform(from, vel, _clock))
	_bits.set_instance_color(i, color)
	_bits.set_instance_custom_data(i, Color(0.0, life, size, float(kind)))
	_show(_bits_node, _bits_used)


static func _show(node: MultiMeshInstance3D, used: int) -> void:
	node.multimesh.visible_instance_count = used
	node.visible = true


## Each frame, before the steps; `focus` is where the listener is.
func tick(delta: float, focus: Vector2) -> void:
	if _prints == null or (not _prints_node.visible and not _bits_node.visible):
		return
	if not on():
		clear()
		return
	_clock = fposmod(_clock + delta, CLOCK_WRAP)
	_prints_left -= delta
	_bits_left -= delta
	var y := GroundHeight.at(focus.x, focus.y)
	var box := AABB(Vector3(focus.x - 96.0, y - 32.0, focus.y - 96.0), Vector3(192.0, 64.0, 192.0))
	if _prints_node.visible:
		if _prints_left <= 0.0:
			_print_next = 0
			_prints_used = 0
			_hide(_prints_node)
		else:
			_prints_mat.set_shader_parameter("now", _clock)
			_prints_node.custom_aabb = box
	if _bits_node.visible:
		if _bits_left <= 0.0:
			_bit_next = 0
			_bits_used = 0
			_hide(_bits_node)
		else:
			_bits_mat.set_shader_parameter("now", _clock)
			_bits_node.custom_aabb = box


static func _hide(node: MultiMeshInstance3D) -> void:
	node.visible = false
	node.multimesh.visible_instance_count = 0


func clear() -> void:
	_print_next = 0
	_prints_used = 0
	_prints_left = 0.0
	_bit_next = 0
	_bits_used = 0
	_bits_left = 0.0
	_soles_wet = 0
	_soles_at.fill(0.0)
	stand()
	if _prints != null:
		_hide(_prints_node)
		_hide(_bits_node)
