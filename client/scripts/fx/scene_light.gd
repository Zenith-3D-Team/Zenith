extends RefCounted
## The night and the wind for whatever smokes: the one place all of Zenith's smoke takes them from.
##   smoke_light(night)     how much of noon's light is left, linear, a channel at a time (0 to 1)
##   smoke_wind(otherwise)  how fast and which way smoke drifts, tiles a second (x east, y 0, z south)
## With --smoke-data=old both answer as before: a grey 0.3 of the light at midnight, and `otherwise`.
##
## Factorio draws its smoke like everything else and darkens the whole picture by night, so a white puff is dark at
## midnight; unlit smoke stayed grey, and white over the steam engines. What lamps bring back is added in the shaders
## (smoke_light.gdshaderinc). main.gd sets the light each frame, after the sky and the look; fx.gd the wind.

const SmokeStore := preload("res://scripts/world/smoke_store.gd")
const WeatherState := preload("res://scripts/world/weather_state.gd")

static var left := Vector3.ONE  # linear, a channel at a time

static var _wind := Vector2.ZERO  # Factorio's wind, turned towards slowly; ZERO: the bridge hasn't said it
static var _wind_speed := 1.2  # tiles a second (Factorio's 0.02 a tick)


static func smoke_light(night: float) -> Vector3:
	return left if SmokeStore.enabled else Vector3.ONE * lerpf(1.0, 0.3, clampf(night, 0.0, 1.0))


## `otherwise`: the way it drifts while neither the game nor a weather add-on says a wind; only its direction counts, but
## with --smoke-data=old it is the answer.
static func smoke_wind(otherwise: Vector3) -> Vector3:
	if not SmokeStore.enabled:
		return otherwise
	var way := wind_way()
	if way == Vector2.ZERO:
		way = Vector2(otherwise.x, otherwise.z).normalized()
	return Vector3(way.x, 0.0, way.y) * _wind_speed


## The direction alone, one long: a weather add-on's wind, else the game's; ZERO when nobody says one.
static func wind_way() -> Vector2:
	if WeatherState.active and bool(WeatherState.state.get("has_wind", false)):
		var ww: Variant = WeatherState.state.get("wind")
		if ww is Vector2 and (ww as Vector2).length_squared() > 1e-6:
			return (ww as Vector2).normalized()
	return _wind if SmokeStore.enabled else Vector2.ZERO


## Once a frame (fx.gd): follows the wind the bridge says, easing over a few seconds, for it comes in steps.
static func blow(store: SmokeStore, delta: float) -> void:
	if store == null or store.wind == Vector2.ZERO:
		_wind = Vector2.ZERO
		_wind_speed = 1.2
		return
	_wind = store.wind if _wind == Vector2.ZERO else _wind.slerp(store.wind, clampf(delta * 0.5, 0.0, 1.0)).normalized()
	_wind_speed = store.wind_speed


## `planet`: the planet's colours (sky.gd PLANETS); `state`: sky.gd's, whose `table_gain` is what Factorio's own night
## table leaves, a lightning flash with it (the picture's lookup does the rest). Without it: the sun and sky of now over
## those of noon. `on_ground`: what the look measured of noon on the ground (looks.gd lamp_day_put), which has in it
## whatever else lights the scene, night vision above all.
static func update(planet: Dictionary, state: Dictionary, night: float, space: bool, on_ground := Vector4.ZERO) -> void:
	if space:
		left = Vector3.ONE
		return
	var table: Variant = state.get("table_gain")
	left = table if table is Vector3 and table != Vector3.ZERO else of(planet, night)
	left = left.max(Vector3(on_ground.x, on_ground.y, on_ground.z)).clamp(Vector3.ZERO, Vector3.ONE)


static func of(planet: Dictionary, night: float) -> Vector3:
	if not (planet.has("sun") and planet.has("ambient")):
		return Vector3.ONE * lerpf(1.0, 0.05, clampf(night, 0.0, 1.0))
	if night == _of_night and is_same(planet, _of_planet):
		return _of  # (asked every frame; a planet's colours are constants)
	_of_night = night
	_of_planet = planet
	var noon := _light(planet, 0.0)
	var now := _light(planet, clampf(night, 0.0, 1.0))
	_of = Vector3(now.x / maxf(noon.x, 1e-4), now.y / maxf(noon.y, 1e-4), now.z / maxf(noon.z, 1e-4)).clamp(Vector3.ZERO, Vector3.ONE)
	return _of


static var _of := Vector3.ONE  # of()'s last answer, for this night of this planet
static var _of_night := NAN
static var _of_planet := {}


static func _light(planet: Dictionary, night: float) -> Vector3:
	var out := Vector3.ZERO
	for key: String in ["sun", "ambient"]:
		var c: Color = (planet[key][0] as Color).lerp(planet[key][1] as Color, night).srgb_to_linear()
		var e: Array = planet[key + "_energy"]
		out += Vector3(c.r, c.g, c.b) * lerpf(float(e[0]), float(e[1]), night)
	return out
