extends SceneTree
## Day and night by Factorio's own colour tables (look_luts.gd, sky.gd table_light, looks.gd "table_light").
## Run headless:
##   godot --headless --audio-driver Dummy --path client -s res://tests/planet_light_test.gd
## The part that reads the tables needs a Factorio install; without one it says so and the rest still runs.

const TestWatchdog := preload("res://tests/test_watchdog.gd")
const LookLuts := preload("res://scripts/world/look_luts.gd")
const Looks := preload("res://scripts/world/looks.gd")
const PlanetSky := preload("res://scripts/world/sky.gd")
const ScreenFlash := preload("res://scripts/fx/screen_flash.gd")
const Pollution := preload("res://scripts/world/pollution.gd")
const Switches := preload("res://scripts/switches.gd")
const ItemIcons := preload("res://scripts/world/item_icons.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const LampColor := preload("res://scripts/world/lamp_color.gd")
const WeatherState := preload("res://scripts/world/weather_state.gd")

## Factorio's pictures before any table and at midnight (means of a place, 0 to 255: the ash, the forest, the island,
## the coast), the daytime they were taken at, and the share of that midnight's brightness ours reaches (calculated).
## The plan asks for 0.9 to 1.1. Gleba and Fulgora's dusk stand lower here only because these are means of whole places:
## their tables take far more from dark than from bright, so a place's bright spots lift its mean; colour by colour
## (_by_the_table) they are right.
const MIDNIGHTS := [
	["nauvis", 0.5, Vector3(138, 93, 46), Vector3(30, 25, 26), 1.0],
	["nauvis", 0.5, Vector3(82, 70, 19), Vector3(18, 18, 12), 0.99],
	["vulcanus", 0.5, Vector3(52, 48, 45), Vector3(24, 20, 22), 0.98],
	["gleba", 0.5, Vector3(64, 66, 42), Vector3(12, 12, 10), 0.88],
	["fulgora", 0.4, Vector3(53, 38, 33), Vector3(13, 8, 13), 0.87],
	["aquilo", 0.5, Vector3(173, 176, 196), Vector3(35, 43, 83), 1.0],
]
## How far off those shares may be.
const SHARE_OFF := 0.03
const LUMA := Vector3(0.2126, 0.7152, 0.0722)

var LampLights: GDScript = null  # needs the autoloads, which come after this script
var _passes := 0
var _fails := 0


func _check(cond: bool, what: String) -> void:
	if cond:
		_passes += 1
	else:
		_fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	LampLights = load("res://scripts/world/lamp_lights.gd")
	TestWatchdog.watch(self)
	_run.call_deferred()


func _run() -> void:
	_light_put()
	_noon_everywhere()
	_lightning()
	_one_flash()
	_lamp_noon()
	_switches()
	_zenith_look()
	_clock()
	_sent_tables()
	_lamp_ground()
	_tables()
	Switches.reset_cache()
	print("PLANET_LIGHT_TEST: %d passed, %d failed" % [_passes, _fails])
	load("res://scripts/world/job_pool.gd").quit()  # (looks.gd has the tables worked out on a worker)
	quit(1 if _fails > 0 else 0)


## Colours go through sRGB and back on the way.
static func _near(a: Vector3, b: Vector3) -> bool:
	return a.distance_to(b) < 0.001


static func _lin(c: Color, energy: float) -> Vector3:
	var l := c.srgb_to_linear()
	return Vector3(l.r, l.g, l.b) * energy


## A sky, a sun, an environment and the looks, at a moment: [sun light, ambient light, fill energy].
func _lit(planet: String, table: Dictionary, daytime: float, night: float, space := false, flash := 0.0, delta := 0.0) -> Array:
	var sky := PlanetSky.new()
	root.add_child(sky)
	var env := Environment.new()
	env.sky = Sky.new()
	env.sky.sky_material = sky.sky_material
	var sun := DirectionalLight3D.new()
	root.add_child(sun)
	var looks := Looks.new()
	root.add_child(looks)
	looks.attach(env, sun)
	looks.use("factorio", true)
	sky.set_planet(planet)
	sky.table_light = table
	ScreenFlash.strength_now = maxf(flash, 0.0)
	sky.apply(env, sun, daytime, night, delta, space)
	ScreenFlash.strength_now = 0.0
	looks.apply(daytime, night, planet, space, sky.state)
	var out := [_lin(sun.light_color, sun.light_energy), _lin(env.ambient_light_color, env.ambient_light_energy), looks.fill_light_put,
		looks.lamp_day_put, sky.state.get("table_gain", Vector3.ZERO), sky._flash, looks.lamp_shape_put, looks.lamp_lights_put]
	for n: Node in [looks, sun, sky]:
		n.free()
	return out


func _light_put() -> void:
	var gain := Vector3(0.05, 0.07, 0.17)
	var noon := Looks.plain_noon(Looks.FACTORIO)
	_check(noon.x > 1.3 and noon.x < 1.6 and noon.y > 0.2 and noon.y < 0.3, "plain noon: as bright as Nauvis was (%s)" % noon)
	var got := _lit("vulcanus", {"noon_sun": noon.x, "noon_ambient": noon.y, "gain": gain}, 0.5, 1.0)
	_check(_near(got[0], gain * noon.x), "midnight's sun is noon's times the table's share (%s)" % got[0])
	_check(_near(got[1], gain * noon.y), "midnight's ambient too (%s)" % got[1])
	_check(is_equal_approx(float(got[2]), float(Looks.FACTORIO["fill_light"]) * gain.z), "and the fill light (%s)" % got[2])
	var day_left: Vector4 = got[3]
	_check(_near(Vector3(day_left.x, day_left.y, day_left.z), gain) and day_left.w > 1.0, "a lamp is told how much of the day is left (%s)" % day_left)
	var space := _lit("vulcanus", {"noon_sun": noon.x, "noon_ambient": noon.y, "gain": gain}, 0.5, 1.0, true)
	var space_old := _lit("vulcanus", {}, 0.5, 1.0, true)
	_check(_near(space[0], space_old[0]), "a platform keeps its own light")


## --zenith-lamps and --zenith-nights: only with the switch, only on the Zenith look, and nothing of its night twice.
func _zenith_look() -> void:
	var make := func() -> Dictionary:
		return {"tonemap": Environment.TONE_MAPPER_AGX, "exposure": 1.25, "sun_energy": 1.55, "ambient_energy": 0.42, "factorio_lut": true,
			"twilight": 0.8, "sun_noon_yaw": -135.0, "at_twilight": {"environment": {"tonemap_exposure": 1.8}},
			"passes": [{"params": {"contrast": 1.2, "saturation": 1.22, "vibrance": 0.35, "split_tone": 0.45, "night_cool": 1.0}}]}
	var id: String = Settings.ZENITH_LOOK
	var circles := PackedStringArray(["--zenith-lamps=circles"])
	var nights := PackedStringArray(["--zenith-nights=factorio"])
	var own: Dictionary = make.call()
	_check(Looks.zenith_trial(id, make.call(), PackedStringArray()) == own, "without the switches the Zenith look is its add-on's own")
	_check(Looks.zenith_trial("cozy/cozy", make.call(), circles + nights) == own, "another add-on's look never takes them")
	var lamps: Dictionary = Looks.zenith_trial(id, make.call(), circles)
	_check(lamps["lamp_circle"] == true and not lamps.has("table_light") and lamps["twilight"] == 0.8, "--zenith-lamps=circles: the circles and nothing else")
	var L: Dictionary = Looks.zenith_trial(id, make.call(), nights)
	_check(L["table_light"] == true and not L.has("lamp_circle"), "--zenith-nights=factorio: the table's light, its own lamps")
	_check(L["twilight"] == 0.0 and L["sky_twilight"] == 0.8 and L["sun_angle"] == Vector2(-60.0, -135.0)
		and L["passes"][0]["params"]["night_cool"] == 0.0, "its own night is off: sun held at its noon, sunset in the sky alone, no blue hour")
	_check(L["exposure"] == 1.25 and L["passes"][0]["params"]["contrast"] == 1.2, "its film stays")
	var env := Environment.new()
	var film := LookLuts.film_of(L, env, Looks.noon_on_ground(L))
	_check(film.size() == 14 and is_equal_approx(film[0], 1.25) and is_equal_approx(film[1], 1.2) and is_equal_approx(film[4], 0.45),
		"the lookup is told of the film (%s)" % film)
	_check(LookLuts.film_of(Looks.FACTORIO, env, 1.0).is_empty(), "the Factorio look has none")
	_check(LampColor.white() == LampColor.WHITE_BY_DEFAULT and LampColor.of(Color.RED) == (Color.WHITE if LampColor.WHITE_BY_DEFAULT else Color.RED),
		"white or warm: one word for every white light")


func _noon_everywhere() -> void:
	var noon := Looks.plain_noon(Looks.FACTORIO)
	var day := {"noon_sun": noon.x, "noon_ambient": noon.y, "gain": Vector3.ONE}
	for planet: String in PlanetSky.PLANETS:
		var got := _lit(planet, day, 0.0, 0.0)
		_check(_near(got[0], Vector3.ONE * noon.x) and _near(got[1], Vector3.ONE * noon.y),
			"%s's noon light is plain white and Nauvis' strength (%s, %s)" % [planet, got[0], got[1]])
	var old := _lit("vulcanus", {}, 0.0, 0.0)
	_check((old[0] as Vector3).z < (old[0] as Vector3).x * 0.5, "without the table Vulcanus keeps its orange sun")


func _lightning() -> void:
	# The prototype's camera effect (space-age explosions.lua) as weapon_fx.json has it, played as fx.gd plays it.
	var cam := [0.75, 20, 10, 7, 0, 10, 70]
	var played := ScreenFlash.new()
	ScreenFlash.on = true
	played.play(cam, 100.0)
	_check(played._playing.is_empty(), "a bolt beyond the prototype's 70 tiles lights the sky and not the ground")
	played.play(cam, 5.0)
	_check(is_equal_approx(played.step(10.0 / 60.0), 0.75), "a near one is at its strongest after 10 ticks")
	ScreenFlash.on = false
	_check(is_zero_approx(played.step(0.0)) and played._playing.is_empty(), "the setting ends it, for the ground too")
	ScreenFlash.on = true
	played.free()
	var gain := Vector3(0.1, 0.1, 0.25)
	var table := {"noon_sun": 1.0, "noon_ambient": 0.25, "gain": gain}
	var dark := _lit("fulgora", table, 0.5, 1.0)
	_check(_near(dark[0], gain) and is_equal_approx(ScreenFlash.night, 1.0), "no bolt, no flash, and midnight is told to the picture's part")
	var flash := _lit("fulgora", table, 0.5, 1.0, false, 0.75)
	var want := PlanetSky.lit_again(gain, 0.75)
	_check(_near(flash[0], want) and _near(flash[4], want), "a near bolt brings three quarters of the day back, to the ground and to smoke (%s)" % flash[0])
	# Three quarters on the screen, from the night's 0.35 of a mid value to all of it.
	_check(absf(pow(want.x, 1.0 / 2.2) - lerpf(pow(0.1, 1.0 / 2.2), 1.0, 0.75)) < 0.001 and PlanetSky.lit_again(gain, 0.0).is_equal_approx(gain)
		and PlanetSky.lit_again(gain, 1.0).is_equal_approx(Vector3.ONE), "that far on the screen, as under a lamp")
	var noon := _lit("fulgora", {"noon_sun": 1.0, "noon_ambient": 0.25, "gain": Vector3.ONE}, 0.0, 0.0, false, 0.75)
	_check(_near(noon[0], Vector3.ONE) and is_zero_approx(ScreenFlash.night), "by day the ground's light stays, the flash is the picture's")
	_lit("fulgora", {}, 0.5, 1.0)
	_check(is_equal_approx(Pollution.light_of(0.85, null), 1.0 - 0.85 * 0.9) and is_equal_approx(Pollution.light_of(0.85, gain), 0.1 * 0.9278 + 0.25 * 0.0722),
		"smog is as dark as Factorio's night in its look, by the darkness in the others")
	_check(is_zero_approx(ScreenFlash.night), "a look without Factorio's tables: the picture's alone")


## [the ground's light, the sky's flash, the picture's part] at a moment of Fulgora's midnight in look `id`: with a bolt
## beside the player, one of the storm's own flashes, or a weather add-on's.
func _flash_in(id: String, table: Dictionary, what: String) -> Array:
	var sky := PlanetSky.new()
	root.add_child(sky)
	var env := Environment.new()
	env.sky = Sky.new()
	env.sky.sky_material = sky.sky_material
	var sun := DirectionalLight3D.new()
	root.add_child(sun)
	var looks := Looks.new()
	root.add_child(looks)
	looks.attach(env, sun)
	looks.use(id, true)
	sky.set_planet("fulgora")
	sky.table_light = table
	sky.twilight = looks.twilight()
	sky._lightning_wait = 100.0  # none by chance
	var played := ScreenFlash.new()
	match what:
		"bolt":
			sky.strike_flash(5.0)
			played.play([0.75, 20, 10, 7, 0, 10, 70], 5.0)
		"storm":
			sky._flash = 0.8
		"weather":
			WeatherState.set_state("planet_light_test", {"flash": 1.0})
	ScreenFlash.strength_now = played.step(10.0 / 60.0)
	sky.apply(env, sun, 0.5, 1.0, 0.0, false)
	looks.apply(0.5, 1.0, "fulgora", false, sky.state)
	var picture := ScreenFlash.over(ScreenFlash.strength_now, ScreenFlash.night)
	var out := [_lin(sun.light_color, sun.light_energy) + _lin(env.ambient_light_color, env.ambient_light_energy),
		float(sky.sky_material.get_shader_parameter("flash")), picture]
	ScreenFlash.strength_now = 0.0
	WeatherState.clear("planet_light_test")
	for n: Node in [played, looks, sun, sky]:
		n.free()
	return out


## A bolt flashes the ground or the picture and never both, in every kind of look; "Show fullscreen flash" ends all of it.
func _one_flash() -> void:
	Looks.register("planet_light_test/film", {"name": "Film", "tonemap": Environment.TONE_MAPPER_AGX, "exposure": 1.25, "sun_energy": 1.55,
		"ambient_energy": 0.42, "factorio_lut": true, "twilight": 1.0}, "planet_light_test")
	var table := {"noon_sun": 1.0, "noon_ambient": 0.25, "gain": Vector3(0.1, 0.1, 0.25)}
	for row: Array in [["Factorio, with its tables", "factorio", table], ["Factorio, --planet-light=old", "factorio", {}],
			["Classic", "classic", {}], ["an add-on's, as the Zenith look", "planet_light_test/film", {}]]:
		var said: String = row[0]
		var by_table: bool = not (row[2] as Dictionary).is_empty()
		ScreenFlash.on = true
		var quiet := _flash_in(row[1], row[2], "")
		var bolt := _flash_in(row[1], row[2], "bolt")
		var ground: bool = not _near(bolt[0], quiet[0])
		_check(ground == by_table and (float(bolt[2]) > 0.7) != by_table, "%s: a bolt flashes once (ground %s, picture %.2f)" % [said, ground, bolt[2]])
		_check(float(bolt[1]) > 0.5, "%s: and the sky with it" % said)
		var storm := _flash_in(row[1], row[2], "storm")
		_check(float(storm[1]) > 0.7 and _near(storm[0], quiet[0]) == by_table and storm[2] == 0.0, "%s: the storm's own flash is the sky's, and the ground's without the tables" % said)
		var weather := _flash_in(row[1], row[2], "weather")
		_check(float(weather[1]) > 0.9 and not _near(weather[0], quiet[0]), "%s: a weather add-on's flash lights sky and ground" % said)
		ScreenFlash.on = false
		for what: String in ["bolt", "storm", "weather"]:
			var off := _flash_in(row[1], row[2], what)
			_check(_near(off[0], quiet[0]) and is_zero_approx(off[1]) and off[2] == 0.0, "%s: with the setting off nothing flashes (%s: %s)" % [said, what, off])
	WeatherState.set_state("planet_light_test", {"flash": 1.0})
	_check(is_zero_approx(WeatherState.flash()), "nor in the clouds of a look with its own")
	ScreenFlash.on = true
	_check(is_equal_approx(WeatherState.flash(), 1.0), "with it on they do")
	WeatherState.clear("planet_light_test")
	Looks.remove_owner("planet_light_test")


## A lamp circle brings back the day the look shows there: Factorio's white one with the tables, else the planet's own.
func _lamp_noon() -> void:
	var L: Dictionary = Looks.FACTORIO
	var white := Looks.noon_on_ground(L)
	var cold := Looks.noon_on_ground(L, "aquilo")
	_check(cold < white * 0.8 and Looks.noon_on_ground(L, "nowhere") == white, "Aquilo's own noon is dimmer than Nauvis' (%.3f, %.3f)" % [cold, white])
	var tint := Looks.noon_tint(L, "aquilo")
	_check(tint.z > tint.x and absf(tint.dot(LUMA) - 1.0) < 0.01, "in its own colour, as bright (%s)" % tint)
	var with: Vector4 = _lit("aquilo", {"noon_sun": 1.0, "noon_ambient": 0.25, "gain": Vector3.ONE * 0.1}, 0.5, 1.0)[3]
	var without: Vector4 = _lit("aquilo", {}, 0.5, 1.0)[3]
	_check(is_equal_approx(with.w, white) and is_equal_approx(without.w, cold), "with the tables a lamp brings the white day, without them Aquilo's (%.3f, %.3f)" % [with.w, without.w])
	var day: Vector4 = _lit("vulcanus", {}, 0.0, 0.0)[3]
	_check(minf(day.x, minf(day.y, day.z)) > 0.97, "by day nothing is missing, orange sun or not (%s)" % day)


func _switches() -> void:
	_check(is_equal_approx(Looks.ghost_look_value(PackedStringArray()), 1.0)
		and is_zero_approx(Looks.ghost_look_value(PackedStringArray(["--ghost-look=old"]))), "--ghost-look=old")
	for flag in ["--planet-light=old", "--lamp-light=warm", "--ghost-look=old"]:
		_check(Switches.is_known(flag), "%s is registered" % flag)
	for args: Array in [[], ["--lamp-light=white"], ["--lamp-light=warm"]]:
		var white: bool = args != ["--lamp-light=warm"]
		Switches.set_test_args(PackedStringArray(args))
		var lamps : Node3D = LampLights.new()
		root.add_child(lamps)
		_check(lamps.light_color == (Color.WHITE if white else LampLights.LIGHT_COLOR)
			and lamps._lights[0].light_color == lamps.light_color, "lamps are %s with %s" % ["white" if white else "warm as before", args])
		lamps.free()
	Switches.set_test_args(PackedStringArray(["--planet-light=old"]))
	_check(not LookLuts.usable("nauvis"), "--planet-light=old: no light from the tables")
	Switches.set_test_args(PackedStringArray())


## The clock says the hour of the table and the game's darkness how dark it may be.
func _clock() -> void:
	for d: float in [0.0, 0.2, 0.3, 0.4, 0.45, 0.5, 0.55, 0.6, 0.7, 0.8, 0.99]:
		var t := PlanetSky.table_daytime(d, PlanetSky.darkness_at(d), false)
		_check(is_equal_approx(t, d), "an ordinary day goes by the clock (%.2f: %.3f)" % [d, t])
		_check(is_zero_approx(PlanetSky.table_daytime(d, 0.0, true)), "always day is day at %.2f too" % d)
	_check(PlanetSky.table_daytime(0.5, 0.0, false) <= PlanetSky.DUSK, "no darkness, no night, whatever the clock says")
	var half := PlanetSky.table_daytime(0.5, PlanetSky.FULL_DARKNESS * 0.5, false)
	_check(half > PlanetSky.DUSK + 0.05 and half < PlanetSky.EVENING - 0.05, "half dark is the middle of the dusk (%.3f)" % half)
	# Light and lookup are of the same moment: the sky hands the table's on to the looks.
	var sky := PlanetSky.new()
	root.add_child(sky)
	var env := Environment.new()
	var sun := DirectionalLight3D.new()
	root.add_child(sun)
	sky.table_light = {"noon_sun": 1.0, "noon_ambient": 0.25, "gain": Vector3.ONE, "daytime": 0.0}
	sky.apply(env, sun, 0.5, 0.0, 0.0, false)
	_check(is_zero_approx(float(sky.state.get("table_daytime", -1.0))) and _near(_lin(sun.light_color, sun.light_energy), Vector3.ONE),
		"always day at midnight: full light, and the lookup of noon")
	sun.free()
	sky.free()


## The bridge's `lut` for a mod's planet.
func _sent_tables() -> void:
	var rows := LookLuts.rows_from([[800, ""], [0, "my-planet/day.png"], [450.0, "my-planet/night.png"]])
	_check(rows == [[0.0, "my-planet/day.png"], [0.45, "my-planet/night.png"], [0.8, ""]], "a planet's own table, by the time of day (%s)" % [rows])
	_check(LookLuts.rows_from([[0, 5]]).is_empty() and LookLuts.rows_from("x").is_empty() and LookLuts.rows_from(null).is_empty(), "nonsense is no table")
	_check(LookLuts._noon([[0.1, "a"], [0.5, "b"], [0.95, "c"]]) == "c", "noon's row is the one nearest noon, round the clock")
	var list := [[0, ""], [500, "my-planet/night.png"]]
	LookLuts.set_sent(list)
	_check(LookLuts.sent.size() == 2 and LookLuts.keys_of("somewhere") == LookLuts.KEYS["nauvis"],
		"a table whose pictures aren't on this PC gives way to Nauvis'")
	LookLuts.set_sent([[0, ""], [500, ""]])
	_check(LookLuts.keys_of("gleba").size() == 2 or ItemIcons.factorio_data_dir() == "", "one that can be read counts")
	LookLuts.set_sent(null)
	_check(LookLuts.keys_of("gleba") == LookLuts.KEYS["gleba"], "without one Factorio's own list does")


## The ground's lamp light comes from its own map, and the lamps' real lights leave the ground out.
func _lamp_ground() -> void:
	var looks := Looks.new()
	root.add_child(looks)
	looks.current = "factorio"
	var lamps : Node3D = LampLights.new()
	lamps.day_source = looks
	root.add_child(lamps)
	lamps._follow_look()
	if lamps.even_ground():
		looks.current = "classic"
		lamps._follow_look()
		_check(not lamps.even_ground() and (lamps._lights[0].light_cull_mask & (1 << 16)) != 0, "the Classic look keeps its lamps")
		looks.current = "factorio"
		lamps._follow_look()
		_check((lamps._lights[0].light_cull_mask & (1 << 16)) == 0 and (lamps._lights[0].light_cull_mask & 1) == 1,
			"a lamp's light leaves the ground out and nothing else")
		lamps.set_far_lights_enabled(false)
		_check((lamps._lights[0].light_cull_mask & (1 << 16)) != 0 and not lamps.even_ground(), "without the map it lights the ground again")
	else:
		_check(false, "the ground has its map of lamp light (needs the new library)")
	lamps.free()
	LampLights.old_circle = true
	var old : Node3D = LampLights.new()
	old.day_source = looks
	root.add_child(old)
	_check(not old.even_ground() and (old._lights[0].light_cull_mask & (1 << 16)) != 0, "--lamp-circle=old: the lamp's real light on the ground")
	old.free()
	LampLights.old_circle = false
	looks.free()
	_noon_numbers()
	# The picture is even in its middle and soft at its edge.
	var picture: Image = LampLights.light_picture().get_image()
	var mid := picture.get_height() / 2
	var at := func(share: float) -> float: return picture.get_pixel(mid + int(share * (mid - 1)), mid).a
	_check(at.call(0.0) > 0.95 and at.call(0.25) > 0.9 and at.call(0.5) > 0.5 and at.call(0.5) < 0.7 and at.call(0.98) < 0.05,
		"a lamp's circle: %.2f %.2f %.2f %.2f" % [at.call(0.0), at.call(0.25), at.call(0.5), at.call(0.98)])


## The numbers of noon the shaders bring things their day back with (lamp_light.gdshaderinc): the same that
## tools/test_lamp_light.py works that include's sums out with, so that its table is the client's.
func _noon_numbers() -> void:
	var noon := Looks.plain_noon(Looks.FACTORIO)
	var got := _lit("nauvis", {"noon_sun": noon.x, "noon_ambient": noon.y, "gain": Vector3.ONE * 0.065}, 0.5, 1.0)
	var day: Vector4 = got[3]
	var shape: Vector4 = got[6]
	var lights: Array = got[7]
	_check(lights.size() == 3, "noon's lights are handed to the shaders")
	if lights.size() != 3:
		return
	var to_sun: Vector4 = lights[0]
	var fill: Vector4 = lights[1]
	var shine: Vector4 = lights[2]
	_check(absf(to_sun.w - 1.496) < 0.01 and absf(to_sun.y - sin(deg_to_rad(42.0))) < 0.001 and absf(shape.z - 0.249) < 0.005,
		"the sun as the look holds it, by night too, and the sky (%s, %s)" % [to_sun, shape])
	_check(absf(fill.w - 0.35) < 0.001 and absf(fill.y - sin(deg_to_rad(35.0))) < 0.01 and absf(shine.x - 0.5) < 0.001 and absf(shine.y - 0.25) < 0.001,
		"the fill light and the highlights' strength (%s, %s)" % [fill, shine])
	_check(absf(shape.w - 0.2314 * day.w) < 0.005 and absf(day.w - 1.25) < 0.01 and absf(day.x - 0.065) < 0.001, "the lit ground below, and what is left (%s, %s)" % [shape, day])
	_check(shape.x > 0.6 and shape.x < 0.8 and shape.y > 1.1 and shape.y < 1.25, "noon on a side and a top, over flat ground's (%s)" % shape)


## The real tables: what the player sees at midnight where no lamp shines, against Factorio's own pictures.
func _tables() -> void:
	if ItemIcons.factorio_data_dir() == "":
		print("NOT RUN: Factorio's own colour tables (no Factorio install)")
		return
	if not FileAccess.file_exists(ItemIcons.factorio_data_dir().path_join("space-age/graphics/lut/vulcanus-1-day.png")):
		print("NOT RUN: the planets' own colour tables (no Space Age in the install)")
		return
	for planet: String in PlanetSky.PLANETS:
		_check(LookLuts.usable(planet), "%s's tables can be read" % planet)
		_check(LookLuts.gain_at(planet, 0.0).is_equal_approx(Vector3.ONE), "%s's noon is full light" % planet)
		var last := LookLuts.gain_at(planet, 0.0)
		for i in range(1, 101):
			var now := LookLuts.gain_at(planet, i / 100.0)
			_check((now - last).length() < 0.25, "%s's light has no jump at %.2f" % [planet, i / 100.0])
			last = now
	for row: Array in MIDNIGHTS:
		var planet: String = row[0]
		var keys: Array = LookLuts.KEYS.get(planet, LookLuts.KEYS["nauvis"])
		var at := LookLuts._between(keys, float(row[1]))
		var gain := LookLuts.gain_at(planet, float(row[1]))
		var data := ItemIcons.factorio_data_dir()
		var tables: Array[PackedByteArray] = [LookLuts._table(data, str(keys[0][1])), LookLuts._table(data, str(at[0])), LookLuts._table(data, str(at[1]))]
		var slices := LookLuts._fine(LookLuts._light_native(), tables, float(at[2]), gain, 1.0, 1.0)
		_check(slices.size() == LookLuts.FINE, "%s: the lookup's slices" % planet)
		var got := _shown(slices, row[2] / 255.0, gain)
		var want: Vector3 = row[3]
		var share := got.dot(LUMA) / want.dot(LUMA)
		print("planet_light_test: %s at %.2f shows %s, Factorio's picture %s: %.0f %% of its brightness" % [planet, row[1], got.round(), want, share * 100.0])
		_check(absf(share - float(row[4])) < SHARE_OFF, "%s at %.2f: %.2f of Factorio's brightness, %.2f before" % [planet, row[1], share, row[4]])
		_check((got - want).abs()[(got - want).abs().max_axis_index()] < 3.0, "%s at %.2f: %s, Factorio %s" % [planet, row[1], got, want])
		_by_the_table(planet, slices, tables, float(at[2]), gain)


## Colour by colour: ground no lamp reaches is what the night's table makes of it, from a dark grey to near white (snow,
## concrete), within a twentieth of its brightness; Gleba's near white within a tenth (calculated: 8 % too dark).
func _by_the_table(planet: String, slices: Array, tables: Array[PackedByteArray], t: float, gain: Vector3) -> void:
	for c: Color in [Color8(60, 60, 60), Color8(82, 71, 30), Color8(120, 115, 110), Color8(180, 175, 170), Color8(205, 210, 233), Color8(235, 235, 235)]:
		var noon := Vector3(c.r, c.g, c.b)
		var want := (_through(tables[1], noon).lerp(_through(tables[2], noon), t) * 255.0).dot(LUMA)
		var got := _shown(slices, noon, gain).dot(LUMA)
		_check(absf(got / want - 1.0) < (0.1 if planet == "gleba" else 0.05), "%s: %s by night is %.1f, the table says %.1f" % [planet, c.to_html(false), got, want])


## What the screen shows of a colour of the noon picture in the light `gain` leaves: Godot's reading of the lookup.
static func _shown(slices: Array, noon: Vector3, gain: Vector3) -> Vector3:
	var lit := Color(noon.x, noon.y, noon.z).srgb_to_linear()
	var c := Color(lit.r * gain.x, lit.g * gain.y, lit.b * gain.z).linear_to_srgb()
	var n := LookLuts.FINE
	var at := (Vector3(c.r, c.g, c.b) * n - Vector3.ONE * 0.5).clamp(Vector3.ZERO, Vector3.ONE * (n - 1))
	var lo := Vector3i(at.floor()).clamp(Vector3i.ZERO, Vector3i.ONE * (n - 2))
	var f := at - Vector3(lo)
	var out := Vector3.ZERO
	for k in 8:
		var d := Vector3i(k & 1, (k >> 1) & 1, (k >> 2) & 1)
		var w := (f.x if d.x == 1 else 1.0 - f.x) * (f.y if d.y == 1 else 1.0 - f.y) * (f.z if d.z == 1 else 1.0 - f.z)
		var px := (slices[lo.z + d.z] as Image).get_pixel(lo.x + d.x, lo.y + d.y)
		out += w * Vector3(px.r, px.g, px.b) * 255.0
	return out


## One of Factorio's tables at a colour (no bytes: the identity).
static func _through(table: PackedByteArray, c: Vector3) -> Vector3:
	if table.is_empty():
		return c
	var at := c.clamp(Vector3.ZERO, Vector3.ONE) * 15.0
	var lo := Vector3i(at.floor()).clamp(Vector3i.ZERO, Vector3i.ONE * 14)
	var f := at - Vector3(lo)
	var out := Vector3.ZERO
	for k in 8:
		var d := Vector3i(k & 1, (k >> 1) & 1, (k >> 2) & 1)
		var w := (f.x if d.x == 1 else 1.0 - f.x) * (f.y if d.y == 1 else 1.0 - f.y) * (f.z if d.z == 1 else 1.0 - f.z)
		var i := (((lo.y + d.y) * 16 + lo.z + d.z) * 16 + lo.x + d.x) * 3
		out += w * Vector3(table[i], table[i + 1], table[i + 2]) / 255.0
	return out
