extends SceneTree
## What is asked every frame and mostly unchanged is told to the renderer only when it changed: the sky's camera, what
## lamps add to the day, the standing effects' clock, the damage and night vision overlays.
##   godot --headless --audio-driver Dummy --path client -s res://tests/cost_034_test.gd

const Looks := preload("res://scripts/world/looks.gd")
const PlanetSky := preload("res://scripts/world/sky.gd")
const SceneLight := preload("res://scripts/fx/scene_light.gd")
const DamageOverlay := preload("res://scripts/ui/damage_overlay.gd")
const MachinePlumes := preload("res://scripts/fx/machine_plumes.gd")
const NightVision := preload("res://scripts/ui/night_vision_overlay.gd")
const TestEnv := preload("res://tests/test_env.gd")

# Loaded once the tree stands: it reaches the Bridge autoload, which a `-s` script does not have as it compiles.
var SpaceSky: GDScript
var _fails := 0
var _passes := 0


func _check(ok: bool, what: String) -> void:
	if ok:
		_passes += 1
	else:
		_fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	TestEnv.isolate("cost-034-test")
	await process_frame
	SpaceSky = load("res://scripts/world/space_sky.gd")
	_sky_camera()
	_lamp_day()
	_smoke_light()
	_overlays()
	_plumes()
	print("COST_034_TEST: %d passed, %d failed" % [_passes, _fails])
	load("res://scripts/world/job_pool.gd").quit()
	TestEnv.clean()
	quit(1 if _fails > 0 else 0)


func _sky_camera() -> void:
	var cam := Camera3D.new()
	root.add_child(cam)
	cam.projection = Camera3D.PROJECTION_ORTHOGONAL
	var m := ShaderMaterial.new()
	var size := Vector2(1920, 1080)
	SpaceSky.see_through(m, cam, size)
	# A number put there by hand stays while nothing changed: nothing is told again.
	m.set_shader_parameter("view_ortho", 7.0)
	for i in 10:
		SpaceSky.see_through(m, cam, size)
	_check(float(m.get_shader_parameter("view_ortho")) == 7.0, "a standing camera is told once")
	cam.position = Vector3(5, 0, 5)
	SpaceSky.see_through(m, cam, size)
	_check(float(m.get_shader_parameter("view_ortho")) == 7.0, "nor when it only moves")
	cam.rotation = Vector3(-0.5, 0.2, 0.0)
	SpaceSky.see_through(m, cam, size)
	_check(float(m.get_shader_parameter("view_ortho")) == 1.0 \
		and (m.get_shader_parameter("view_basis") as Basis).is_equal_approx(cam.global_basis.orthonormalized()), "a turned one is told")
	var tan_was: Variant = m.get_shader_parameter("view_tan")
	SpaceSky.see_through(m, cam, Vector2(1000, 1000))
	_check(m.get_shader_parameter("view_tan") != tan_was, "another picture size too")
	cam.projection = Camera3D.PROJECTION_PERSPECTIVE
	SpaceSky.see_through(m, cam, size)
	_check(float(m.get_shader_parameter("view_ortho")) == 0.0, "and the other projection")
	var other := ShaderMaterial.new()
	SpaceSky.see_through(other, cam, size)
	_check(other.get_shader_parameter("view_ortho") != null, "each sky for itself")
	cam.free()


func _lamp_day() -> void:
	var env := Environment.new()
	var sun := DirectionalLight3D.new()
	root.add_child(sun)
	sun.rotation = Vector3(-1.0, 0.3, 0.0)
	var looks := Looks.new()
	root.add_child(looks)
	looks.attach(env, sun)
	var look: Dictionary = Looks.FACTORIO.duplicate(true)
	var mark := Vector4(9, 9, 9, 9)
	looks._put_lamp_day(look)
	var first := looks.lamp_day_put
	looks.lamp_day_put = mark
	for i in 10:
		looks._put_lamp_day(look)
	_check(looks.lamp_day_put == mark, "the lamps' day is worked out once while the light stands")
	var changes := {
		"the sun's strength": func() -> void: sun.light_energy *= 0.5,
		"its colour": func() -> void: sun.light_color = Color(1.0, 0.5, 0.2),
		"its height": func() -> void: sun.rotation.x = -0.4,
		"its shine": func() -> void: sun.light_specular = 0.2,
		"the sun put out": func() -> void: sun.visible = false,
		"the ambient light": func() -> void: env.ambient_light_energy += 0.3,
		"its tint": func() -> void: env.ambient_light_color = Color(0.2, 0.3, 0.9),
		"the look's sun": func() -> void: look["sun_energy"] = 3.0,
		"the look's fill light": func() -> void: look["fill_light"] = 0.9,
		"the look's ground": func() -> void: look["env_ground"] = Color(0.9, 0.1, 0.1),
	}
	for what: String in changes:
		looks.lamp_day_put = mark
		(changes[what] as Callable).call()
		looks._put_lamp_day(look)
		_check(looks.lamp_day_put != mark, "worked out again after a change of " + what)
	var second := Looks.new()
	root.add_child(second)
	second.attach(env, sun)
	second._put_lamp_day(look)
	looks.lamp_day_put = mark
	looks._put_lamp_day(look)
	_check(looks.lamp_day_put != mark and first != mark, "two of them don't keep each other's numbers")
	for n: Node in [second, looks, sun]:
		n.free()


func _smoke_light() -> void:
	for planet: String in PlanetSky.PLANETS:
		for night: float in [0.0, 0.4, 0.4, 1.0]:
			var p: Dictionary = PlanetSky.PLANETS[planet]
			var got := SceneLight.of(p, night)
			var fresh := SceneLight.of(p.duplicate(true), night)
			_check(got == fresh and SceneLight.of(p, night) == got, "smoke's light on %s at %.1f" % [planet, night])


## The smoke's material: the clock every frame, the settings, the wind and the light when they change.
func _plumes() -> void:
	var plumes := MachinePlumes.new()
	root.add_child(plumes)
	plumes._ensure_mesh()
	plumes._sync_shader()
	var m: ShaderMaterial = plumes._mat
	var mark := 7.0
	m.set_shader_parameter("height_scale", mark)
	for i in 10:
		plumes._sim_time += 0.1
		plumes._sync_shader()
	_check(float(m.get_shader_parameter("height_scale")) == mark, "the smoke's settings are told once")
	_check(is_equal_approx(float(m.get_shader_parameter("sim_time")), plumes._sim_time), "its clock every frame")
	if "_time_base" in plumes:  # (the swirl's own clock, once the smoke has one: never under the settings' question)
		_check(is_equal_approx(float(m.get_shader_parameter("anim_time")), plumes._time_base + plumes._sim_time), "and the swirl's clock")
	for field: String in ["_cfg_height_scale", "_cfg_width_scale", "_cfg_opacity_scale", "_cfg_rise_speed", "_cfg_wind_bend",
			"_cfg_range", "night", "_cfg_coal_dark", "_cfg_coal_lit", "_cfg_ind_dark", "_cfg_ind_lit", "_cfg_steam_tint",
			"_cfg_ember_color", "_cfg_ember_strength", "_cfg_pol_dynamic", "_cfg_pol_sens", "_cfg_pol_floor", "_cfg_pol_boost"]:
		m.set_shader_parameter("height_scale", mark)
		var was: Variant = plumes.get(field)
		if was is bool:
			plumes.set(field, not was)
		elif was is float:
			plumes.set(field, 100.0 if field == "_cfg_range" else was + 0.25)
		elif was is Vector3:
			plumes.set(field, was + Vector3(0.1, 0.0, 0.0))
		else:
			plumes.set(field, Color(0.1, 0.9, 0.3))
		plumes._sync_shader()
		_check(plumes.get(field) != was and float(m.get_shader_parameter("height_scale")) != mark, "told again after a change of " + field)
	plumes.free()


func _overlays() -> void:
	var hurt := DamageOverlay.new()
	root.add_child(hurt)
	var m: ShaderMaterial = hurt.material
	hurt.set_health(250, 250)
	m.set_shader_parameter("low", 7.0)
	for i in 10:
		hurt.set_health(250, 250)
	_check(float(m.get_shader_parameter("low")) == 7.0 and not hurt.visible, "a healthy character's overlay is left alone")
	hurt.set_health(20, 250)
	_check(hurt.visible and float(m.get_shader_parameter("low")) > 0.0 and float(m.get_shader_parameter("low")) <= 1.0, "a hurt one's isn't")
	hurt.set_health(250, 250)
	hurt.flash = 0.0
	hurt.set_health(250, 250)
	_check(not hurt.visible and float(m.get_shader_parameter("low")) == 0.0, "and it goes again")
	var edge := NightVision.new()
	root.add_child(edge)
	m = edge.material
	edge.level = 0.5
	m.set_shader_parameter("level", 7.0)
	edge.level = 0.5
	_check(float(m.get_shader_parameter("level")) == 7.0, "night vision's edge is told once")
	edge.level = 0.0
	_check(not edge.visible and float(m.get_shader_parameter("level")) == 0.0, "and hidden at 0")
	hurt.free()
	edge.free()
