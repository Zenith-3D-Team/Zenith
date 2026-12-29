extends SceneTree
## Exercise a real pack.json through the active models, native silo controller
## and rocket renderer. Also run with -- --rocket-vfx=old for the sprite path.
const Rockets := preload("res://scripts/world/rockets.gd")
const Anim := preload("res://scripts/world/anim.gd")
const Library := preload("res://scripts/world/model_library.gd")
const Packs := preload("res://scripts/world/model_packs.gd")
const Visuals := preload("res://scripts/world/visuals.gd")
const Effects := preload("res://scripts/fx/fx_settings.gd")
const TestEnv := preload("res://tests/test_env.gd")
const AT := Vector2(16.5, 16.5)
const PAD := "rocket-silo"
const CARGO := "rocket-silo-rocket"
const BUILTIN_SINK := 7.0
const SETTINGS := {
	"door_time": 3.0, "rise_time": 2.0, "blink_time": 1.0,
	"elevator_return_time": 0.75, "clamp_engage_time": 0.6, "clamp_release_time": 0.4,
	"ignite_after": 0.2, "engine_start": 1.5, "lift_after": 2.0, "climb_scale": 0.5,
	"climb_power": 2, "sink": 12, "rise_depth": 8, "clearance": 1.5,
	"clamp_count": 4, "clamp_angle": 0, "clamp_radius": 0.9, "clamp_height": -0.7,
	"clamp_open_pitch": -1.2, "clamp_closed_pitch": 0, "clamp_open_scale": 0.7,
	"clamp_closed_scale": 1.5, "smoke_intensity": 0, "plume_scale": 0.7, "shake_scale": 0,
}

var failures := 0
var checks := 0
var folder: String
var layer := Rockets.new()
var movers := Movers.new()


class Site extends RefCounted:
	var working := {77: Rockets.SILO_OPENING}
	var silo_positions := {77: AT}
	var entities := {}

	func unit_near(_kind: String, at: Vector2, reach: float) -> int:
		return 77 if at.distance_to(AT) < reach else 0

	func has_near(kind: String, at: Vector2, reach: float) -> bool:
		return unit_near(kind, at, reach) != 0


class Movers extends Node:
	var world := Site.new()
	var rocket := Node3D.new()

	func units_of_type(kind: String) -> Array:
		return [[80, rocket]] if kind == CARGO else []

	func is_fogged(_unit: int) -> bool:
		return false


class Camera extends RefCounted:
	var target: Node3D

	func cinematic(_distance: float, _pitch: float) -> void:
		pass


func _initialize() -> void:
	_run.call_deferred()


func _check(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		printerr("FAIL ", what)
		failures += 1


func _configure(values: Dictionary, mesh_sink := -1.0) -> void:
	var f := FileAccess.open(folder.path_join("pack.json"), FileAccess.WRITE)
	var manifest := {"name": "Launch fixture", "animations": {PAD: {"launch": values}}}
	if mesh_sink >= 0:
		manifest["rocket_sink"] = mesh_sink
	f.store_string(JSON.stringify(manifest))
	f.close()
	Packs.configure("", [], [], folder, true)
	Packs.wait()
	Packs.set_choices({PAD: "arg"})
	Library.choices_changed([], "*")


func _step(phase: int, seconds: float) -> void:
	movers.world.working[77] = phase
	for i in roundi(seconds * 60):
		layer._process(1.0 / 60.0)


func _load_models() -> void:
	var deadline := Time.get_ticks_msec() + 10000
	while Time.get_ticks_msec() < deadline and (not Library.ready(PAD) or not Library.ready(CARGO)):
		Library.poll()
		await process_frame
	_check(Library.ready(PAD) and Library.ready(CARGO), "asynchronous GLB loads completed")
	var doors := 0
	for part: Library.AnimPart in Library.parts_for(PAD):
		if part.kind.begins_with("door_silo"):
			doors += 1
			Anim.setup_part(part)
			var seconds := 3.0 if Packs.pack_animations else Rockets.DOOR_TIME
			_check(is_equal_approx(part.rate, 1.0 / seconds), "door timing matches active launch")
	_check(doors == 2, "both door parts found")


func _launch_during_rise() -> void:
	_step(Rockets.SILO_OPENING, 0.25)
	_step(Rockets.SILO_RISING, 1.0)
	var waiting_y := movers.rocket.position.y
	var flight := layer._start_launch(AT, "nauvis", 77)
	var rocket: Node3D = flight.node
	_check(not movers.rocket.visible, "waiting vehicle hidden in the launch frame")
	_check(is_equal_approx(rocket.position.y, waiting_y), "launch inherits partial elevator position")
	layer._on_launch(77, AT, "nauvis")
	_step(Rockets.SILO_UP, 0.1)
	_check(layer._launches.size() == 1 and rocket.position.y > waiting_y and rocket.position.y < -12.0,
		"repeated event preserves a continuous lift")
	# The elevator starts 0.15 tiles above the shaft floor to avoid z-fighting.
	var lift := inverse_lerp(-20.0, -12.0, rocket.position.y)
	var cradle_y := layer._vfx.get_shaft(77).elevator.position.y
	_check(is_equal_approx(lerpf(-19.85, -12.0, lift), cradle_y), "vehicle and cradle finish rising together")
	_step(Rockets.SILO_UP, 1.9)
	_check(is_equal_approx(rocket.position.y, -12.0), "partial rise completes on time for ignition")
	layer.reset()
	movers.rocket.visible = true
	movers.rocket.position = Vector3(AT.x, 0.0, AT.y)


func _rise() -> void:
	_step(Rockets.SILO_OPENING, 0.25)
	_check(is_equal_approx(movers.rocket.position.y, -20.0), "mover waits at configured depth")
	_step(Rockets.SILO_RISING, 1.0)
	_check(is_equal_approx(movers.rocket.position.y, -16.0), "half rise on the configured clock")
	_step(Rockets.SILO_RISING, 1.0)
	_step(Rockets.SILO_UP, 0.3)
	_check(is_equal_approx(movers.rocket.position.y, -12.0), "mover arrives at configured sink")
	_check(is_equal_approx(float(layer._silos[77].clamps), 0.5), "half of configured engage time")
	if layer._vfx != null:
		var shaft := layer._vfx.get_shaft(77)
		_check(is_equal_approx(shaft.shaft.mesh.get_aabb().position.y, -20.0),
			"custom shaft mesh has no deeper folded rings")
		_check(is_equal_approx(shaft.elevator.position.y, -12.0), "raised elevator follows the model")
		_check(shaft.clamp_arms.size() == 4, "pack arm count")
		if not shaft.clamp_arms.is_empty():
			var arm := shaft.clamp_arms[0]
			_check(arm.position.is_equal_approx(Vector3(shaft.radius * 0.9, -0.7, 0.0)), "pack arm pivot")
			_check(is_equal_approx(arm.rotation.x, -0.6) and is_equal_approx(arm.scale.z, 1.1),
				"clamp pitch and extension share one eased phase")
	_step(Rockets.SILO_UP, 0.3)


func _launch() -> void:
	layer.surface = "nauvis"
	layer._on_launch(77, AT, "vulcanus")
	_check(layer._launches.is_empty(), "a different surface cannot trigger this launch")
	layer._on_launch(77, AT, "nauvis")
	_check(layer._launches.size() == 1, "launch event creates exactly one model")
	if layer._launches.is_empty():
		return
	var launch: Dictionary = layer._launches[0]
	var vehicle: Node3D = launch.node
	_check((vehicle.get_child(0) as MeshInstance3D).mesh == Library.mesh_for(CARGO), "selected rocket GLB used")
	_step(Rockets.SILO_UP, 0.2)
	_check(not movers.rocket.visible and is_equal_approx(float(layer._silos[77].clamps), 0.5),
		"single rocket on release and configured unclamp time")
	_step(Rockets.SILO_UP, 1.8)
	_check(is_equal_approx(vehicle.position.y, -12.0), "configured engine delay keeps vehicle grounded")
	_step(Rockets.SILO_UP, 1.0)
	_check(is_equal_approx(vehicle.position.y, -11.5), "native climb uses pack scale and power")
	var hole := layer._hole_pos(AT)
	_check(Vector2(vehicle.position.x, vehicle.position.z).is_equal_approx(hole), "zero shake")
	if layer._vfx != null:
		_check(layer._vfx.smoke_count() == 0 and layer._vfx.spark_count() > 0, "zero smoke preserves sparks")
		_check(launch.plume.root.visible, "normal plume is active")
		_check(is_equal_approx(launch.plume.core_mat.get_shader_parameter("launch_time"), launch.t)
			and is_equal_approx(launch.plume.mantle_mat.get_shader_parameter("launch_time"), launch.t),
			"plume and engine share the launch clock")
		_check(launch.plume.throat.scale.x < 0.85, "combustion glow stays inside the central bell")
		for jet: Dictionary in launch.plume.side_plumes:
			_check(is_equal_approx(jet.core_mat.get_shader_parameter("launch_time"),
				jet.mantle_mat.get_shader_parameter("launch_time")), "side jet shells are synchronized")
	_step(Rockets.SILO_UP, 4.0)
	_check(layer.in_shaft(AT), "door held while engine bells are below clearance")
	_step(Rockets.SILO_UP, 0.5)
	_check(not layer.in_shaft(AT), "door released above clearance")
	_step(Rockets.SILO_CLOSING, 0.75)
	_check(is_zero_approx(float(layer._silos[77].lift)), "configured elevator return time")
	var ride = load("res://scripts/world/ride.gd").new()  # after the Bridge autoload
	ride.rockets = layer
	ride.rig = Camera.new()
	root.add_child(ride)
	ride.set_process(false)
	var me := {"pod": 91, "ps": "awaiting_launch", "gx": 4224, "gy": 4224, "x": 4224, "y": 4224, "up": 1}
	ride.handle_me(me)
	ride._process(0.95)
	_check(launch.driven and is_equal_approx(launch.ign, 0.5), "rider uses pack ignition")
	me.ps = "ascending"
	me.y -= 25 * 256
	ride.handle_me(me)
	ride._process(2.0)
	layer._process(1.0 / 60.0)
	_check(is_equal_approx(vehicle.position.y, 13.0), "ridden height follows the simulation minus sink")
	_check(is_equal_approx(ride.rig.target.position.y, 18.0), "ridden camera tracks the same origin")
	layer._on_launch(77, AT, "nauvis")
	_check(layer._launches.size() == 1 and layer._launches[0].node == vehicle,
		"late launch event reuses the ridden rocket even above door clearance")
	ride.queue_free()


func _reload() -> void:
	_configure({"sink": 14, "clamp_count": 0, "plume_scale": 0, "climb_scale": -4}, 11.0)
	layer._process(1.0 / 60.0)
	_check(layer._applied == Rockets.launch_profile() and layer._applied.sink == 14.0,
		"explicit launch depth overrides mesh placement on a live revision")
	if not layer._launches.is_empty():
		_check(is_equal_approx(layer._launches[0].node.position.y, 11.0), "live flight uses new origin")
	_check(is_equal_approx(Visuals.flying_height(CARGO), -14.0), "reload updates initial mover pose")
	_check(is_equal_approx(Rockets.climb_at(1.0), Rockets.CLIMB_SCALE), "invalid field retains default")
	if layer._vfx != null:
		_check(layer._vfx.get_shaft(77).clamp_arms.is_empty(), "reload replaces arms with none")
		if not layer._launches.is_empty():
			_check(not layer._launches[0].plume.root.visible, "pack can disable a live plume")


func _switch_to_builtin() -> void:
	Packs.set_choices({PAD: "builtin:placeholders"})
	Library.choices_changed([PAD])
	layer._process(1.0 / 60.0)
	var profile := Rockets.launch_profile()
	_check(profile.overrides.is_empty() and profile.sink == BUILTIN_SINK and profile.launch[0] == BUILTIN_SINK
		and is_equal_approx(Visuals.flying_height(CARGO), -BUILTIN_SINK),
		"switching to placeholders restores the vehicle's own seat and drops motion overrides")
	var depth := Rockets.RISE_DEPTH_3D if Library.rocket_vfx_enhanced else Rockets.RISE_DEPTH
	_check(profile.depth == depth and profile.rise_time == Rockets.RISE_TIME, "renderer defaults restored")
	if layer._vfx != null:
		var shaft := layer._vfx.get_shaft(77)
		_check(shaft.clamp_arms.size() == 3 and is_equal_approx(shaft.shaft.mesh.get_aabb().position.y, -BUILTIN_SINK - depth),
			"stock arms and shaft restored")
		# Emulate the older library's five-argument entry point.
		var vfx := layer._vfx
		var supported := vfx._rig_supported
		vfx._rig_supported = false
		vfx.update_shaft(shaft, 0.0, 0.0, 0.0, 0.0, 0.0, Color.WHITE, 0.0, 1.0, 1.0)
		_check(is_equal_approx(shaft.elevator.position.y, -BUILTIN_SINK)
			and is_equal_approx(shaft.clamp_arms[0].rotation.x, 0.42), "five-argument stock rig")
		vfx._rig_supported = supported


func _individual_sites() -> void:
	layer.reset()
	var site := movers.world
	site.entities[77] = {"extra": {Library.PACK_KEY: "arg"}}
	site.silo_positions[78] = AT + Vector2(12, 0)
	site.working[78] = Rockets.SILO_UP
	movers.rocket.visible = true
	var original := MeshInstance3D.new()
	original.mesh = BoxMesh.new()
	movers.rocket.add_child(original)
	_step(Rockets.SILO_UP, 0.1)
	var selected := layer.profile_at(AT)
	_check(selected.sink == 14 and layer._site_profile(78).sink == BUILTIN_SINK,
		"per-building profile and default coexist")
	_check(is_equal_approx(movers.rocket.position.y, -14.0), "held custom model uses its own origin")
	if layer._vfx != null:
		_check(layer._vfx.get_shaft(77).clamp_arms.is_empty() and layer._vfx.get_shaft(78).clamp_arms.size() == 3,
			"individual shaft rigs coexist in one world")
	var deadline := Time.get_ticks_msec() + 10000
	while Time.get_ticks_msec() < deadline and not Library.ready(CARGO + "@arg"):
		Library.poll()
		await process_frame
	_step(Rockets.SILO_UP, 0.1)
	# ModelLibrary.poll() can advance layout_generation when packs arrive.
	selected = layer.profile_at(AT)
	_step(Rockets.SILO_UP, 0.1)
	_check(layer.profile_at(AT) == selected, "same-building profile remains cached")
	var mesh := Library.mesh_for(CARGO + "@arg")
	_check(mesh != null and layer._held_models.has(80) and not original.visible
		and layer._held_models[80].proxy.mesh == mesh, "late mesh replaces the held model")
	site.entities[77].extra.clear()
	_step(Rockets.SILO_UP, 0.1)
	_check(original.visible and layer._held_models.is_empty() and is_equal_approx(movers.rocket.position.y, -BUILTIN_SINK),
		"removing the override restores the original mover")
	site.entities[77].extra[Library.PACK_KEY] = "arg"
	layer._on_launch(77, AT, "nauvis")
	_step(Rockets.SILO_UP, 0.1)
	var launch: Dictionary = layer._launches[0]
	_check(launch.profile == selected and launch.node.get_child(0).mesh == mesh
		and is_equal_approx(launch.node.position.y, -14.0), "launch uses the same override as the held rocket")
	site.entities[77].extra.clear()
	_step(Rockets.SILO_UP, 0.1)
	_check(launch.profile == Rockets.launch_profile() and is_equal_approx(launch.node.position.y, -BUILTIN_SINK),
		"changing a single building updates the active flight")
	site.entities[77].extra[Library.PACK_KEY] = "arg"
	_step(Rockets.SILO_UP, 0.1)
	_check(launch.profile == selected and launch.node.get_child(0).mesh == mesh,
		"reselecting the held GLB supersedes any pending load")


func _run() -> void:
	TestEnv.isolate("pack-launch-test")
	_check(Packs._parse_info('{"rocket_sink":0}').get("rocket_sink", -1) == 0,
		"a zero depth places the rocket at deck level")
	for invalid: Variant in [-1, 65, "7", true]:
		_check(not Packs._parse_info(JSON.stringify({"rocket_sink": invalid})).has("rocket_sink"),
			"invalid geometry depth ignored " + str(invalid))
	folder = ProjectSettings.globalize_path("user://launch-fixture")
	DirAccess.make_dir_recursive_absolute(folder)
	for name: String in [PAD, CARGO]:
		var src := "res://assets/models/packs/placeholders/%s.glb" % name
		_check(DirAccess.copy_absolute(ProjectSettings.globalize_path(src), folder.path_join(name + ".glb")) == OK,
			"local placeholder fixture " + name)
	_configure(SETTINGS)
	var previous := Effects.effects_enabled
	Effects.effects_enabled = true
	movers.rocket.position = Vector3(AT.x, 0.0, AT.y)
	movers.add_child(movers.rocket)
	root.add_child(movers)
	layer.movers = movers
	root.add_child(layer)
	layer.set_process(false)
	_check(Rockets.launch_profile() == Rockets.launch_profile(), "same revision reuses resolved profile")
	if "--rocket-vfx=old" in OS.get_cmdline_user_args():
		_check(layer._vfx == null, "old renderer selected")
	var sink := 12.0 if Packs.pack_animations else Visuals.ROCKET_SINK
	_check(is_equal_approx(Visuals.flying_height(CARGO), -sink), "_ready sets initial pose before mesh delivery")
	await _load_models()
	if Packs.pack_animations:
		_check(is_equal_approx(Rockets.ignition_at(0.95), 0.5), "ridden ignition uses pack settings")
		if layer._vfx != null:
			_launch_during_rise()
		_rise()
		_launch()
		_reload()
		_switch_to_builtin()
		await _individual_sites()
	else:
		_check(Rockets.launch_profile().overrides.is_empty(), "disabled profiles have no launch data")
		_step(Rockets.SILO_UP, 1.0)
		_check(is_equal_approx(movers.rocket.position.y, -Visuals.ROCKET_SINK), "disabled mover uses default sink")
		if layer._vfx != null:
			_check(layer._vfx.get_shaft(77).clamp_arms.size() == 3, "disabled profiles retain stock clamps")
		_switch_to_builtin()
		_check(is_equal_approx(movers.rocket.position.y, -BUILTIN_SINK), "motion disabled keeps the builtin mesh seated")
		movers.world.entities[77] = {"extra": {Library.PACK_KEY: "arg"}}
		_step(Rockets.SILO_UP, 0.1)
		_check(layer.profile_at(AT).overrides.is_empty() and layer.profile_at(AT).sink == Visuals.ROCKET_SINK,
			"an individual legacy pack retains its original geometry with motion disabled")
	layer.reset()
	layer.queue_free()
	movers.queue_free()
	Effects.effects_enabled = previous
	Packs.configure("", [], [])
	Packs.wait()
	await process_frame
	TestEnv.clean()
	print("PACK_LAUNCH checks ", checks, " failures ", failures)
	quit(int(failures > 0))
