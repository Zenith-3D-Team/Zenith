extends SceneTree
## The character's footprints and step effects (step_marks.gd, fx.gd _update_steps): which tiles take
## prints, sides, life and ring, none in the air, in a vehicle or switched off, wet ground and puddles
## from a stand-in WeatherState, reset, and what a step costs.
##   godot --headless --audio-driver Dummy --path client -s res://tests/step_marks_test.gd

const StepMarks := preload("res://scripts/fx/step_marks.gd")
const WeatherState := preload("res://scripts/world/weather_state.gd")
const GroundHeight := preload("res://scripts/world/ground_height.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const FxSettings := preload("res://scripts/fx/fx_settings.gd")
const TestEnv := preload("res://tests/test_env.gd")
const SoundBank := preload("res://scripts/fx/sound_bank.gd")

const TILES := ["sand-1", "dirt-4", "grass-1", "concrete", "water-shallow", "dry-dirt", "red-desert-0", "volcanic-ash-flats"]
const TINT := Color(0.5, 0.4, 0.3)


## What step_marks.gd asks of avatar.gd.
class Walker extends Node3D:
	var air := false
	var lift := Vector3.ZERO
	var right := true
	var foot: Variant = null
	var tells := false

	func tells_lifts() -> bool: return tells
	func in_air() -> bool: return air
	func lifted() -> Vector3: return lift
	func stand_lift() -> float: return 0.0
	func foot_right() -> bool: return right
	func stride_length() -> float: return 4.0
	func frame_of(_name: String) -> Variant: return foot


## Writes down what the rings are given (the headless renderer keeps no instances to read back).
class Marks extends StepMarks:
	var prints: Array = []  # [at, right, wet, kind, strength, life, size]
	var bits: Array = []  # kinds

	func _print(at: Vector2, yaw: float, is_right: bool, strength: float, wet: float, kind := PRESSED,
			life := PRINT_LIFE, size := 1.0) -> void:
		prints.append([at, is_right, wet, kind, strength, life, size])
		super(at, yaw, is_right, strength, wet, kind, life, size)

	func _bit(from: Vector3, vel: Vector3, size: float, life: float, kind: int, color: Color) -> void:
		bits.append(kind)
		super(from, vel, size, life, kind, color)


const PUDDLE_NOISE := [
	[Vector2(5.25, 9.5), 0.49821],  # 64 bits: 0.58230
	[Vector2(431.5, -7.5), 0.52124],  # 64 bits: 0.51850
	[Vector2(-30.5, -12.25), 0.35351],  # 64 bits: 0.32010
	[Vector2(-210.75, 44.5), 0.61498],  # 64 bits: 0.47923
	[Vector2(12.5, -77.75), 0.66037],  # 64 bits: 0.69802
	[Vector2(-1200.25, -900.5), 0.51633],  # 64 bits: 0.79795
	[Vector2(1500.5, 2100.25), 0.67082],  # 64 bits: 0.65001
	[Vector2(-3.5, -3.5), 0.57893],  # 64 bits: 0.60935
]

var fails := 0
var _fx_done := false
var marks: Marks
var walker: Walker


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	TestEnv.isolate("step-marks-test")
	_run.call_deferred()


func _run() -> void:
	StepMarks.enabled = true
	Settings.set_value("graphics", "step_marks", true, false)
	marks = Marks.new()
	root.add_child(marks)
	walker = Walker.new()
	root.add_child(walker)
	StepMarks.as_factorio = false
	_check_anywhere()
	StepMarks.as_factorio = true  # the rest: Factorio's own rule, and what both share
	_check_tiles()
	_check_feet()
	_check_rings()
	_check_wet()
	_check_puddle_noise()
	_check_late_clock()
	_check_cost()
	StepMarks.as_factorio = false
	_check_cost()
	marks.free()
	walker.free()
	_check_fx()
	check(_fx_done, "the fx.gd part ran to its end")
	WeatherState.clear()
	print("step_marks_test: %s" % ("PASS" if fails == 0 else "%d FAILED" % fails))
	quit(0 if fails == 0 else 1)


## One step at `at` on `tile`; [flags, prints made, bits made].
func _step(tile: String, at := Vector2(0.5, 0.5), falls := 1, travel := Vector2(0, -2), space := false, draw := true) -> Array:
	marks.prints.clear()
	marks.bits.clear()
	walker.position = Vector3(at.x, 0.0, at.y)
	var here := ["", TINT, null, true, tile, "water" in tile]
	var flags := marks.step(walker, falls, travel, here, func(_p: Vector2) -> Array: return here, space, draw)
	return [flags, marks.prints.duplicate(), marks.bits.duplicate()]


## The default: a print and dust wherever the character walks, not only where Factorio's leaves them.
func _check_anywhere() -> void:
	for tile: String in ["concrete", "refined-hazard-concrete-left", "stone-path", "grass-1", "grass-3", "landfill", "sand-1", "dirt-4", "volcanic-ash-flats"]:
		var r := _step(tile)
		var kind := StepMarks.DIRT if StepMarks.is_floor(tile) else StepMarks.PRESSED
		check(r[1].size() == 1 and r[1][0][3] == kind and float(r[1][0][5]) == StepMarks.LONG_LIFE and float(r[1][0][6]) > 1.0
			and r[2].count(StepMarks.DUST) >= 6 and int(r[0]) == StepMarks.NO_PUFF, "%s, dry: a print and dust: %s" % [tile, r])
	check(_step("")[1].is_empty() and _step("")[2].is_empty() and int(_step("")[0]) == 0, "on a belt or rails: nothing")
	var hub := _step("space-platform-foundation", Vector2(0.5, 0.5), 1, Vector2.UP, true)
	check(hub[1].is_empty() and hub[2].is_empty() and int(hub[0]) == 0, "on a platform: nothing, the old puff kept: %s" % [hub])
	WeatherState.set_state("step-test", {"ground_wetness": 0.9})
	for tile: String in ["concrete", "stone-path", "grass-1", "sand-1"]:
		var r := _step(tile)
		var paved := StepMarks.is_floor(tile)
		check(r[1].size() == 1 and r[1][0][3] == (StepMarks.WATER if paved else StepMarks.PRESSED) and r[2].count(StepMarks.DUST) == 0
			and r[2].count(StepMarks.DROP) >= 15 and r[2].count(StepMarks.RING) == (1 if paved else 0), "%s in rain: a wet print and a splash: %s" % [tile, r])
	WeatherState.set_state("step-test", {"ground_wetness": 0.02, "rain_ripples": 0.6})
	for tile: String in ["concrete", "grass-1"]:
		var r := _step(tile)
		check(r[1].size() == 1 and float(r[1][0][2]) > 0.3 and r[2].count(StepMarks.DUST) == 0 and r[2].count(StepMarks.DROP) >= 10,
			"%s as rain starts: a splash, no dust: %s" % [tile, r])
	WeatherState.splashes_disabled = true
	var still := _step("concrete")
	check(still[1].size() == 1 and still[2].is_empty(), "--puddle-splashes=off: the wet print, no splash")
	WeatherState.splashes_disabled = false
	WeatherState.clear()
	marks.clear()
	_step("concrete")
	marks.tick(StepMarks.LONG_LIFE - 0.5, Vector2.ZERO)
	check(marks._prints_node.visible, "the print stays 20 s")
	marks.tick(0.6, Vector2.ZERO)
	check(not marks._prints_node.visible, "and is gone after")


func _check_tiles() -> void:
	for tile: String in ["dry-dirt", "dirt-1", "dirt-7", "sand-1", "sand-3", "nuclear-ground", "red-desert-0", "red-desert-3"]:
		var r := _step(tile)
		check(r[1].size() == 1 and r[2].size() > 0 and int(r[0]) == StepMarks.NO_PUFF, "%s takes a print and is kicked up: %s" % [tile, r])
	for tile: String in ["grass-1", "grass-3", "landfill"]:
		var r := _step(tile)
		check(r[1].is_empty() and r[2].size() > 0 and int(r[0]) == StepMarks.NO_PUFF, "%s: kicked up, no print" % tile)
	for tile: String in ["grass-1", "dirt-4", "sand-1"]:
		var tint := Color(0.045, 0.10, 0.013) if tile == "grass-1" else Color(0.156, 0.080, 0.032)
		var dust: Color = StepMarks._dust_colour(tile, tint)
		check(dust.r > dust.g and dust.g > dust.b * 2.0, "%s dust is soil brown, not grey or green: %s" % [tile, dust])
	check(_step("grass-1")[2].count(StepMarks.LEAF) == 5 and _step("grass-3")[2].count(StepMarks.LEAF) == 10
		and _step("sand-1")[2].count(StepMarks.LEAF) == 0, "leaf flecks as Factorio's: 5 on grass, 10 on grass-3, none on sand")
	for tile: String in ["concrete", "stone-path", "volcanic-ash-flats", ""]:
		var r := _step(tile)
		check(r[1].is_empty() and r[2].is_empty() and int(r[0]) == 0, "%s: nothing, the old puff kept" % tile)
	var shallow := _step("water-shallow")
	check(shallow[1].is_empty() and shallow[2] == [StepMarks.DROP, StepMarks.DROP, StepMarks.DROP] and marks._soles_wet == 0,
		"shallow water: Factorio's 3 drops, no wet soles without weather: %s" % [shallow])


func _check_feet() -> void:
	walker.rotation.y = 0.0  # north: right is +x
	walker.right = true
	var r: Array = _step("sand-1")[1]
	walker.right = false
	var l: Array = _step("sand-1")[1]
	check((r[0][0] as Vector2).is_equal_approx(Vector2(0.6, 0.5)) and r[0][1] == true
		and (l[0][0] as Vector2).is_equal_approx(Vector2(0.4, 0.5)) and l[0][1] == false, "0.1 tile right and left: %s %s" % [r, l])
	walker.rotation.y = -PI / 2.0  # east: right is south
	walker.right = true
	r = _step("sand-1")[1]
	check((r[0][0] as Vector2).is_equal_approx(Vector2(0.5, 0.6)), "turned with the character: %s" % [r])
	walker.rotation.y = 0.0
	walker.foot = Transform3D(Basis.IDENTITY, Vector3(0.62, 0.1, 0.1))
	r = _step("sand-1")[1]
	check((r[0][0] as Vector2).is_equal_approx(Vector2(0.62, 0.1)), "under the drawn foot: %s" % [r])
	r = _step("sand-1", Vector2(0.5, 0.5), 2)[1]
	check(r.size() == 2 and r[0][1] == false and (r[0][0] as Vector2).is_equal_approx(Vector2(0.38, -1.9 + 4.0))
		and r[1][1] == true, "two footfalls in a frame: the other foot half a loop back, then this one: %s" % [r])
	check(_step("sand-1", Vector2(0.5, 0.5), -7)[1].is_empty(), "a count that went back (a new body): nothing")
	walker.foot = null
	walker.air = true
	check(_step("sand-1")[1].is_empty() and marks.bits.is_empty(), "nothing in the air")
	walker.air = false
	walker.lift = Vector3(0.0, 0.6, 0.0)
	check(_step("sand-1")[1].is_empty(), "nothing while an add-on holds the body up")
	walker.lift = Vector3(1.0, 0.0, 0.0)
	r = _step("sand-1")[1]
	check((r[0][0] as Vector2).is_equal_approx(Vector2(1.6, 0.5)), "an add-on's lift across moves the print: %s" % [r])
	walker.lift = Vector3.ZERO
	# A foot over the next tile asks for that tile's ground.
	walker.foot = Transform3D(Basis.IDENTITY, Vector3(0.6, 0.0, -0.3))
	walker.position = Vector3(0.5, 0.0, 0.5)
	marks.prints.clear()
	var asked: Array = []
	marks.step(walker, 1, Vector2.UP, ["", TINT, null, true, "sand-1", false],
		func(p: Vector2) -> Array: asked.append(p); return ["", null, null, true, "concrete", false], false, true)
	check(asked.size() == 1 and marks.prints.is_empty(), "the ground under the foot counts, not under the body")
	walker.foot = null
	check(_step("sand-1", Vector2(0.5, 0.5), 1, Vector2.UP, false, false)[1].is_empty(), "effects off: nothing drawn")
	_check_lifts()


## The owner's play-test: prints and dust didn't line up with the walk. The run's feet slide while they are down, so
## with a rig that says when they leave the ground the print and the dust come then, there; the splash as they land.
func _check_lifts() -> void:
	walker.tells = true
	marks.stand()
	var fall := _step("sand-1")
	check((fall[1] as Array).is_empty() and (fall[2] as Array).is_empty() and int(fall[0]) == StepMarks.NO_PUFF,
		"a foot coming down leaves nothing yet: %s" % [fall])
	var ground := func(_p: Vector2) -> Array: return ["", TINT, null, true, "sand-1", false]
	# Half a tile walked north in this frame, the foot off the ground halfway through it, 0.1 right of and 0.4 behind the body.
	marks.lift_off(walker, [[true, 0.5, Vector2(0.1, -0.4)]], Vector2(0.0, -0.5), ground, false)
	check(marks.prints.size() == 1 and (marks.prints[0][0] as Vector2).is_equal_approx(Vector2(0.6, 1.15)) and marks.prints[0][1] == true
		and StepMarks.DUST in marks.bits, "the print and its dust where the boot left the ground: %s" % [marks.prints])
	walker.rotation.y = -PI / 2.0  # east: right is south
	marks.prints.clear()
	marks.lift_off(walker, [[false, 0.0, Vector2(-0.1, -0.4)]], Vector2(0.5, 0.0), ground, false)
	check(marks.prints.is_empty(), "nothing where a foot never came down, as in a walk's first step: %s" % [marks.prints])
	walker.right = false
	_step("sand-1")
	marks.lift_off(walker, [[false, 0.0, Vector2(-0.1, -0.4)]], Vector2(0.5, 0.0), ground, false)
	check((marks.prints[0][0] as Vector2).is_equal_approx(Vector2(0.1, 0.4)) and marks.prints[0][1] == false,
		"turned with the character: %s" % [marks.prints])
	walker.rotation.y = 0.0
	walker.right = true
	_step("sand-1")
	marks.prints.clear()
	walker.air = true
	marks.lift_off(walker, [[true, 0.0, Vector2.ZERO]], Vector2.ZERO, ground, false)
	walker.air = false
	check(marks.prints.is_empty(), "nothing as a jump takes off")
	marks.stand()
	marks.lift_off(walker, [[true, 0.0, Vector2.ZERO]], Vector2.ZERO, ground, false)
	check(marks.prints.is_empty(), "nothing from a foot that stood still since")
	walker.tells = false


func _check_rings() -> void:
	marks.clear()
	check(not marks._prints_node.visible and not marks._bits_node.visible, "hidden once cleared")
	_step("sand-1")
	check(marks._prints_node.visible and marks._prints.visible_instance_count == 1 and marks._bits_node.visible, "shown on a step")
	marks.tick(9.0, Vector2.ZERO)
	check(marks._prints_node.visible and not marks._bits_node.visible, "after 9 s: the bits gone, the print there")
	marks.tick(1.1, Vector2.ZERO)
	check(not marks._prints_node.visible and marks._prints.visible_instance_count == 0 and marks._print_next == 0, "after 10 s the print is gone")
	for i in StepMarks.MAX_PRINTS + 5:
		_step("sand-1")
	check(marks._prints_used == StepMarks.MAX_PRINTS and marks._print_next == 5 and marks._bits_used <= StepMarks.MAX_BITS,
		"the rings wrap: %d used, next %d" % [marks._prints_used, marks._print_next])
	Settings.set_value("graphics", "step_marks", false, false)
	marks.tick(0.01, Vector2.ZERO)
	check(not StepMarks.on() and not marks._prints_node.visible, "the setting turned off clears what was drawn")
	Settings.set_value("graphics", "step_marks", true, false)


func _check_wet() -> void:
	WeatherState.set_state("step-test", {"ground_wetness": 0.8})
	var sand := _step("sand-1")
	check(sand[1].size() == 1 and float(sand[1][0][2]) > 0.7 and sand[2].count(StepMarks.DUST) == 0 and sand[2].count(StepMarks.DROP) >= 5,
		"wet sand: a wet print, drops, no dust: %s" % [sand])
	var grass := _step("grass-1")
	check(grass[1].size() == 1 and grass[2].count(StepMarks.LEAF) == 0, "wet grass takes prints: mud")
	var floor_step := _step("concrete")
	check(floor_step[1].is_empty() and floor_step[2].count(StepMarks.DROP) >= 5 and int(floor_step[0]) == StepMarks.NO_PUFF, "wet concrete: drops")
	check(_step("sand-1", Vector2(0.5, 0.5), 1, Vector2.UP, true)[2].count(StepMarks.DUST) == 5, "on a platform the weather is off")
	WeatherState.set_state("step-test", {"ground_wetness": 0.3})
	var damp := _step("sand-1")
	check(damp[1].size() == 1 and damp[2].is_empty() and int(damp[0]) == StepMarks.NO_PUFF, "damp: a print, no dust, no drops")
	WeatherState.set_state("step-test", {"ground_wetness": 0.5, "puddle_amount": 1.0})
	var wet_at := Vector2.INF
	var dry_at := Vector2.INF
	for i in 4000:
		var p := Vector2(i % 80 + 0.5, floori(i / 80.0) + 0.5)
		var deep := StepMarks._puddle_at(p + Vector2(0.1, 0.0), StepMarks.SOIL_LOW)
		if deep > 0.9 and wet_at == Vector2.INF:
			wet_at = p
		elif StepMarks._puddle_at(p + Vector2(0.1, 0.0), StepMarks.FLOOR_LOW) == 0.0 and dry_at == Vector2.INF:
			dry_at = p
	check(wet_at.is_finite() and dry_at.is_finite(), "a puddle and dry ground found")
	walker.right = true
	WeatherState.clear_impulses()
	var pud := _step("dirt-4", wet_at)
	check(int(pud[0]) & StepMarks.IN_PUDDLE and pud[1].is_empty() and pud[2].count(StepMarks.RING) == 1 and pud[2].count(StepMarks.DROP) > 10
		and WeatherState.active_impulse_count() == 1, "a puddle: ring, crown and ripple, no print: %s" % [pud])
	var films: Array = []
	for i in 10:
		for p: Array in _step("concrete", dry_at)[1]:
			films.append(p)
	check(films.size() == StepMarks.WET_STEPS and films.all(func(p: Array) -> bool: return p[3] == StepMarks.WATER) and float(films[0][4]) > float(films[7][4]),
		"%d fading wet prints on concrete after a puddle: %d" % [StepMarks.WET_STEPS, films.size()])
	WeatherState.splashes_disabled = true
	WeatherState.clear_impulses()
	pud = _step("dirt-4", wet_at)
	check(int(pud[0]) & StepMarks.IN_PUDDLE and pud[2].is_empty() and WeatherState.active_impulse_count() == 0, "--puddle-splashes=off: no splash or ripple")
	WeatherState.splashes_disabled = false
	_step("water-shallow", dry_at)
	check(marks._soles_wet == StepMarks.WET_STEPS, "shallow water wets the soles while there is weather")
	marks.clear()
	check(marks._soles_wet == 0 and not marks._prints_node.visible, "clear() dries the soles and hides the prints")
	WeatherState.clear()


## The puddles' noise is the terrain shader's: the values are from a separate calculation in NumPy's float32
## (noise.gdshaderinc and weather_apply_ground written out there); in 64 bits these points differ by up to 0.2.
func _check_puddle_noise() -> void:
	for want: Array in PUDDLE_NOISE:
		var got := StepMarks._puddle_noise(want[0], 0.12)
		check(absf(got - float(want[1])) < 0.002, "puddle noise at %s: %.5f, want %.5f" % [want[0], got, want[1]])


## Late in a session a mark must still know to the millisecond when it was made: custom data is a half
## float in Compatibility (2 s apart at 3000 s), so the time is in the transform.
func _check_late_clock() -> void:
	# The headless renderer keeps no instances; step_marks_shots.gd reads the real buffers back.
	var print_at: Transform3D = StepMarks._print_transform(Vector2(5.5, -7.25), 1.0, 3000.125)
	var bit_at: Transform3D = StepMarks._bit_transform(Vector3(1.0, 2.0, 3.0), Vector3(0.5, 1.5, -0.5), 3000.125)
	check(absf(print_at.origin.y - 3000.125) < 0.001 and print_at.origin.x == 5.5 and print_at.origin.z == -7.25,
		"a print made at 3000.125 s says so: %s" % print_at)
	check(absf(bit_at.basis.y.x - 3000.125) < 0.001 and bit_at.basis.x == Vector3(0.5, 1.5, -0.5) and bit_at.origin == Vector3(1.0, 2.0, 3.0),
		"a bit made at 3000.125 s says so: %s" % bit_at)
	for path: String in ["res://shaders/step_prints.gdshader", "res://shaders/step_bits.gdshader"]:
		var code := FileAccess.get_file_as_string(path)
		check(not "c.x" in code and "now - MODEL_MATRIX" in code, "%s reads the time from the transform" % path)


func _check_cost() -> void:
	for tile: String in ["sand-3", "grass-3", "dirt-1"]:
		var t := Time.get_ticks_usec()
		for i in 500:
			_step(tile)
		print("step_marks: a step on %s%s costs %.1f us" % [tile, " (factorio)" if StepMarks.as_factorio else "", (Time.get_ticks_usec() - t) / 500.0])
	marks.clear()


## Through fx.gd: a footfall marks the ground, in place of the puff; none in a vehicle; reset clears.
func _check_fx() -> void:
	# Loaded here: these name the Bridge autoload, not there yet when this script compiles.
	var fx: Node3D = (load("res://scripts/fx/fx.gd") as GDScript).new()
	fx.set_process(false)
	root.add_child(fx)
	FxSettings.effects_enabled = true
	var world: Node3D = (load("res://scripts/world/world.gd") as GDScript).new()
	world.protos.add_tiles([[1, "sand-1", 200, 160, 90, 0], [2, "volcanic-ash-flats", 60, 60, 60, 0]])
	var cv: Object = (load("res://scripts/world/chunk_view.gd") as GDScript).new()
	var ids := PackedInt32Array()
	ids.resize(32 * 32)
	ids.fill(1)
	for x in 32:
		ids[20 * 32 + x] = 2
	cv.tile_ids = ids
	world.chunks[Vector2i.ZERO] = cv
	fx.world = world
	var avatar: Node3D = (load("res://scripts/player/avatar.gd") as GDScript).new()
	avatar.set_process(false)
	root.add_child(avatar)
	fx.avatar = avatar
	var puffs: Array = [0]
	var fall := func(at: Vector2) -> void:
		avatar.position = Vector3(at.x, 0.0, at.y)
		if avatar._gltf != null:
			avatar._gltf.footfalls += 1
		else:
			avatar._anim.footfalls += 1
		var before := _live_puffs(fx)
		fx._update_steps(0.02)
		puffs[0] = _live_puffs(fx) - before
	avatar.walking = true
	# A ground's first steps raise nothing while its sounds are decoded: wait for the old puff, so that none
	# further down means none.
	StepMarks.enabled = false
	# fx.gd raises the old puff with a step's sound, and the sounds are the install's.
	var sounds: bool = SoundBank.available()
	if not sounds:
		print("skip: no Factorio install: the old puff (raised with the install's step sounds) not checked")
	var limit := Time.get_ticks_msec() + 20000
	while sounds and int(puffs[0]) == 0 and Time.get_ticks_msec() < limit:
		fall.call(Vector2(8.5, 8.5))
		OS.delay_msec(10)
	check(not sounds or int(puffs[0]) == 1, "fx: the sand's sounds are ready")
	StepMarks.enabled = true
	fall.call(Vector2(8.5, 8.5))
	check(fx.step_marks._prints_used == 1 and int(puffs[0]) == 0, "fx: a footfall on sand prints, no old puff (%d, %d)" % [fx.step_marks._prints_used, puffs[0]])
	fx._update_steps(1.0)
	check(fx.step_marks._prints_used == 1, "fx: the fallback timer's step doesn't print")
	var was := _live_puffs(fx)
	fx._step_timer = 1.0
	fx._update_steps(0.02)
	check(_live_puffs(fx) == was, "fx: nor does it raise the old puff")
	fall.call(Vector2(8.5, 20.5))
	check(fx.step_marks._prints_used == 2 and int(puffs[0]) == 0, "fx: volcanic ash: a print too, no old puff")
	avatar.vehicle = 7
	fall.call(Vector2(8.5, 8.5))
	check(fx.step_marks._prints_used == 2, "fx: nothing in a vehicle")
	avatar.vehicle = 0
	fx.reset()
	check(fx.step_marks._prints_used == 0 and not fx.step_marks._prints_node.visible, "fx: reset clears the prints")
	StepMarks.enabled = false
	fall.call(Vector2(8.5, 8.5))
	check(fx.step_marks._prints_used == 0 and (not sounds or int(puffs[0]) == 1), "fx: --step-marks=off: no print, the old puff (%d)" % puffs[0])
	was = _live_puffs(fx)
	if avatar._gltf != null:
		avatar._gltf.stride += 0.1
	else:
		avatar._anim._run_phase += 0.6
	fx._step_timer = 1.0
	fx._update_steps(0.02)
	check(_live_puffs(fx) == was, "fx: no timer's step between slow footfalls, while the legs run")
	fx._step_timer = 1.0
	fx._update_steps(0.02)
	check(not sounds or _live_puffs(fx) == was + 1, "fx: --step-marks=off: the timer's step puffs with the legs still, as before")
	StepMarks.enabled = true
	avatar.free()
	fx.free()
	world.free()
	_fx_done = true


func _live_puffs(fx: Node) -> int:
	return int(fx.sprites.count())
