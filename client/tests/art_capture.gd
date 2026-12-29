extends SceneTree
## Capture the actual Zenith pack preview, lighting and animation in a deterministic sequence.
const Anim := preload("res://scripts/world/anim.gd")
const Looks := preload("res://scripts/world/looks.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const Preview := preload("res://scripts/ui/factorio/model_preview.gd")
const Settings := preload("res://scripts/menu/settings.gd")

var pv: Preview
var _rim: DirectionalLight3D = null
var out: String
var failed := false
var fps := 60
var names: PackedStringArray
var shots: PackedStringArray
var proto := ""
var base := ""
var target := Vector3.ZERO
var span := 4.8


func arg(key: String) -> String:
	for a: String in OS.get_cmdline_user_args():
		if a.begins_with("--" + key + "="):
			return a.trim_prefix("--" + key + "=")
	return ""


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	RenderingServer.set_debug_generate_wireframes(true)
	out = arg("out")
	fps = int(arg("fps"))
	names = arg("models-set").split(",")
	shots = arg("shots").split(",")
	var pack := arg("pack")
	var mp = ModelLibrary.ModelPacks
	mp.configure(OS.get_user_data_dir().path_join("no-packs"), [], [],
		pack if DirAccess.dir_exists_absolute(pack) else "", true)
	mp.wait()
	ModelLibrary.choices_changed([])
	pv = Preview.new()
	pv.size = Vector2(1920, 1080)
	pv.turning = false
	pv.viewport.scaling_3d_scale = 1.0
	root.add_child(pv)
	await process_frame
	print("GPU: ", RenderingServer.get_video_adapter_name(), " / ", RenderingServer.get_current_rendering_driver_name())
	for name: String in names:
		proto = name
		base = out.path_join(proto)
		DirAccess.make_dir_recursive_absolute(base)
		if shots.has("before") or shots.has("original"):
			if await _load_model("@" + _baseline_pack()):
				_report("before")
				if shots.has("before"):
					await _snapshot("before")
					await _wire("before-wire")
				if shots.has("original"):
					await _film("before")
		if shots.has("after") or shots.has("clips"):
			if await _load_model("@arg"):
				_report("after")
				if shots.has("after"):
					await _snapshot("after")
					await _wire("wire")
					_camera(_yaw() + 180, 32, span)
					await _snapshot("rear")
					_camera(0, 54, span * 1.16)
					await _snapshot("top")
					_camera(_yaw(), 42, 14)
					await _snapshot("gameplay")
					_camera(_yaw() + 8, 32, span * 0.48)
					await _snapshot("detail")
					_mechanism()
					await _snapshot("mechanism")
				if shots.has("clips"):
					await _film("working")
					await _film("turntable")
					await _film("mechanism")
	pv.show_model("")
	pv.queue_free()
	await process_frame
	quit(1 if failed else 0)


func _baseline_pack() -> String:
	var ph := "res://assets/models/packs/placeholders/%s.glb" % proto
	if ResourceLoader.exists(ph) or FileAccess.file_exists(ph):
		return "builtin:placeholders"
	var w3 := "res://assets/models/packs/wube3dp/%s.glb" % proto
	if ResourceLoader.exists(w3) or FileAccess.file_exists(w3):
		return "builtin:wube3dp"
	return "builtin:placeholders"


func _load_model(suffix: String) -> bool:
	pv.show_model("")
	await process_frame
	pv.show_model(proto + suffix)
	for k in 6000:
		ModelLibrary.poll()
		if pv.settled():
			break
		await process_frame
	if pv.shown_mesh == null:
		printerr("Failed to load ", proto, suffix)
		failed = true
		return false
	pv._drive(0)
	pv.set_playing(true)
	pv.set_process(false)
	pv.viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	print("Loaded ", pv.model, " box ", pv.model_box(), " plays ", pv.can_play(), " path ", ModelLibrary.source_of(pv.model))
	span = float({"steam-engine": 7.08, "pumpjack": 5.5, "centrifuge": 5.1, "oil-refinery": 7.8,
		"foundry": 7.6, "electromagnetic-plant": 6.2, "chemical-plant": 5.4,
		"nuclear-reactor": 7.4, "accumulator": 4.0, "solar-panel": 5.2,
		"medium-electric-pole": 6.4, "big-electric-pole": 7.4,
		"substation": 5.8, "beacon": 4.8, "roboport": 7.2,
		"storage-tank": 5.2, "offshore-pump": 3.8,
		"arithmetic-combinator": 2.4, "decider-combinator": 2.6, "constant-combinator": 2.2,
		"small-lamp": 2.0, "programmable-speaker": 4.8,
		"crusher": 5.0, "recycler": 5.8, "big-mining-drill": 8.0,
		"cryogenic-plant": 8.0, "biochamber": 5.2,
		"asteroid-collector": 6.4, "thruster": 13.0, "agricultural-tower": 7.4,
		"biolab": 7.8, "train-stop": 7.2,
		"space-platform-hub": 11.8, "cargo-bay": 5.8,
		"rail-signal": 2.4, "rail-chain-signal": 2.2, "heat-pipe": 2.0,
		"cargo-pod": 4.4, "cargo-pod-container": 5.4, "landing-pad-unloading-bay": 6.8,
		"rail-ramp": 20.5, "rail-support": 7.6,
		"loader": 3.4, "loader-1x1": 2.4, "lane-splitter": 2.4,
		"captive-biter-spawner": 8.6, "market": 6.6,
		"one-way-valve": 2.2, "overflow-valve": 2.2, "top-up-valve": 2.2,
		"crash-site-chest-1": 2.6, "crash-site-chest-2": 2.6,
		"fulgoran-ruin-vault": 18.5, "fulgoran-ruin-attractor": 7.8,
		"fulgoran-ruin-stonehenge": 8.8, "fulgoran-ruin-colossal": 15.2,
		"fulgoran-ruin-huge": 9.4,
		"cliff-sides": 6.4, "cliff-sides-1": 6.4, "cliff-sides-2": 6.4, "cliff-sides-3": 6.4,
		"cliff-outer": 6.4, "cliff-outer-1": 6.4, "cliff-outer-2": 6.4,
		"cliff-inner": 6.4, "cliff-inner-1": 6.4, "cliff-inner-2": 6.4,
		"cliff-exit": 6.0, "cliff-exit-1": 6.0,
		"cliff-entrance": 6.0, "cliff-entrance-1": 6.0,
		"straight-rail": 3.4, "half-diagonal-rail": 6.4, "curved-rail-a": 6.8, "curved-rail-b": 6.8,
		"legacy-straight-rail": 3.4, "legacy-curved-rail": 8.8,
		"elevated-straight-rail": 3.6, "elevated-half-diagonal-rail": 6.8, "elevated-curved-rail-a": 7.2, "elevated-curved-rail-b": 7.2,
		"cliff-vulcanus-sides": 6.4, "cliff-vulcanus-outer": 6.4, "cliff-vulcanus-inner": 6.4, "cliff-vulcanus-exit": 6.0, "cliff-vulcanus-entrance": 6.0,
		"cliff-gleba-sides": 6.4, "cliff-gleba-outer": 6.4, "cliff-gleba-inner": 6.4, "cliff-gleba-exit": 6.0, "cliff-gleba-entrance": 6.0,
		"cliff-fulgora-sides": 6.4, "cliff-fulgora-outer": 6.4, "cliff-fulgora-inner": 6.4, "cliff-fulgora-exit": 6.0, "cliff-fulgora-entrance": 6.0,
		"crash-site-spaceship": 18.5, "crash-site-spaceship-wreck-big-1": 6.2, "crash-site-spaceship-wreck-big-2": 5.2,
		"crash-site-spaceship-wreck-medium-1": 3.4, "crash-site-spaceship-wreck-medium-2": 3.6,
		"fulgoran-ruin-big": 6.4, "fulgoran-ruin-medium": 5.2, "fulgoran-ruin-small": 3.2, "fulgoran-ruin-tiny": 1.6, "fulgurite": 5.6,
		"vulcanus-chimney": 5.8, "vulcanus-chimney-cold": 5.8, "vulcanus-chimney-short": 3.2, "vulcanus-chimney-truncated": 4.4, "huge-volcanic-rock": 5.8,
		"big-rock": 3.4, "huge-rock": 4.6, "big-sand-rock": 3.8, "sulfuric-acid-geyser": 3.8, "fluorine-vent": 3.4,
		"iron-stromatolite": 3.0, "copper-stromatolite": 2.8, "lithium-iceberg-big": 4.2, "lithium-iceberg-huge": 8.6, "crude-oil": 3.2}.get(proto, 4.7))
	target = Vector3(0, float({"pumpjack": 1.22, "steam-engine": 1.3, "centrifuge": 1.22,
		"foundry": 1.45, "electromagnetic-plant": 1.25,
		"oil-refinery": 1.65, "chemical-plant": 1.20, "lab": 0.90,
		"nuclear-reactor": 1.40, "accumulator": 0.90, "solar-panel": 0.65,
		"medium-electric-pole": 2.35, "big-electric-pole": 2.85,
		"substation": 2.15, "beacon": 1.15, "roboport": 1.25,
		"storage-tank": 0.85, "offshore-pump": 0.55,
		"arithmetic-combinator": 0.35, "decider-combinator": 0.42, "constant-combinator": 0.40,
		"small-lamp": 0.30, "programmable-speaker": 1.75,
		"crusher": 0.70, "recycler": 1.15, "big-mining-drill": 1.75,
		"cryogenic-plant": 1.65, "biochamber": 1.35,
		"asteroid-collector": 0.95, "thruster": -0.25, "agricultural-tower": 2.10,
		"biolab": 1.25, "train-stop": 2.20,
		"space-platform-hub": 2.20, "cargo-bay": 1.05,
		"rail-signal": 0.55, "rail-chain-signal": 0.35, "heat-pipe": 0.12,
		"cargo-pod": 1.55, "cargo-pod-container": 1.20, "landing-pad-unloading-bay": 1.00,
		"rail-ramp": 2.25, "rail-support": 2.25,
		"loader": 0.22, "loader-1x1": 0.22, "lane-splitter": 0.28,
		"captive-biter-spawner": 1.15, "market": 1.95,
		"one-way-valve": 0.38, "overflow-valve": 0.38, "top-up-valve": 0.38,
		"crash-site-chest-1": 0.45, "crash-site-chest-2": 0.45,
		"fulgoran-ruin-vault": 2.30, "fulgoran-ruin-attractor": 2.75,
		"fulgoran-ruin-stonehenge": 2.25, "fulgoran-ruin-colossal": 1.15,
		"fulgoran-ruin-huge": 1.55,
		"cliff-sides": 1.15, "cliff-sides-1": 1.15, "cliff-sides-2": 1.15, "cliff-sides-3": 1.15,
		"cliff-outer": 1.15, "cliff-outer-1": 1.15, "cliff-outer-2": 1.15,
		"cliff-inner": 1.15, "cliff-inner-1": 1.15, "cliff-inner-2": 1.15,
		"cliff-exit": 1.10, "cliff-exit-1": 1.10,
		"cliff-entrance": 1.10, "cliff-entrance-1": 1.10,
		"straight-rail": 0.12, "half-diagonal-rail": 0.12, "curved-rail-a": 0.12, "curved-rail-b": 0.12,
		"legacy-straight-rail": 0.12, "legacy-curved-rail": 0.12,
		"elevated-straight-rail": 4.55, "elevated-half-diagonal-rail": 4.55, "elevated-curved-rail-a": 4.55, "elevated-curved-rail-b": 4.55,
		"cliff-vulcanus-sides": 1.15, "cliff-vulcanus-outer": 1.15, "cliff-vulcanus-inner": 1.15, "cliff-vulcanus-exit": 1.10, "cliff-vulcanus-entrance": 1.10,
		"cliff-gleba-sides": 1.15, "cliff-gleba-outer": 1.15, "cliff-gleba-inner": 1.15, "cliff-gleba-exit": 1.10, "cliff-gleba-entrance": 1.10,
		"cliff-fulgora-sides": 1.15, "cliff-fulgora-outer": 1.15, "cliff-fulgora-inner": 1.15, "cliff-fulgora-exit": 1.10, "cliff-fulgora-entrance": 1.10,
		"crash-site-spaceship": 1.85, "crash-site-spaceship-wreck-big-1": 2.05, "crash-site-spaceship-wreck-big-2": 1.05,
		"crash-site-spaceship-wreck-medium-1": 0.30, "crash-site-spaceship-wreck-medium-2": 0.72,
		"fulgoran-ruin-big": 1.25, "fulgoran-ruin-medium": 0.42, "fulgoran-ruin-small": 0.55, "fulgoran-ruin-tiny": 0.22, "fulgurite": 1.75,
		"vulcanus-chimney": 1.75, "vulcanus-chimney-cold": 1.65, "vulcanus-chimney-short": 0.68, "vulcanus-chimney-truncated": 0.76, "huge-volcanic-rock": 1.00,
		"big-rock": 0.62, "huge-rock": 1.05, "big-sand-rock": 0.58, "sulfuric-acid-geyser": 0.28, "fluorine-vent": 0.08,
		"iron-stromatolite": 0.55, "copper-stromatolite": 0.38, "lithium-iceberg-big": 1.00, "lithium-iceberg-huge": 2.25, "crude-oil": 0.06}.get(proto, 0.92)), 0)
	_apply_showcase_lighting(22.0, true)
	_camera(_yaw(), 32, span)
	pv._drive(0.0)
	for i in 4:
		await RenderingServer.frame_post_draw
	return true


func _apply_showcase_lighting(shadow_dist := 22.0, with_ssao := true) -> void:
	Looks.put_idle_globals({})
	var bg := Color(0.11, 0.115, 0.12)
	var env := pv._env
	var sky_mat := ProceduralSkyMaterial.new()
	sky_mat.sky_top_color = Color(0.42, 0.44, 0.46)
	sky_mat.sky_horizon_color = Color(0.68, 0.66, 0.61)
	sky_mat.ground_horizon_color = Color(0.32, 0.27, 0.22)
	sky_mat.ground_bottom_color = Color(0.14, 0.12, 0.10)
	var sky := Sky.new()
	sky.sky_material = sky_mat
	sky.radiance_size = Sky.RADIANCE_SIZE_128
	env.sky = sky
	env.background_mode = Environment.BG_COLOR
	env.background_color = bg
	var gmat := pv._ground.material_override as ShaderMaterial
	if gmat != null:
		gmat.set_shader_parameter("backdrop", bg)
	env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	env.ambient_light_sky_contribution = 0.72
	env.ambient_light_color = Color(0.80, 0.78, 0.74)
	env.ambient_light_energy = 0.48
	env.reflected_light_source = Environment.REFLECTION_SOURCE_SKY
	pv._sun.rotation_degrees = Vector3(-46.0, -34.0, 0.0)
	pv._sun.light_color = Color(1.0, 0.96, 0.89)
	pv._sun.light_energy = 1.80
	pv._sun.light_specular = 0.78
	pv._sun.shadow_enabled = true
	pv._sun.shadow_bias = 0.025
	pv._sun.shadow_normal_bias = 0.9
	pv._sun.shadow_blur = 0.9
	pv._sun.directional_shadow_max_distance = shadow_dist
	pv._fill.visible = true
	pv._fill.light_color = Color(0.82, 0.82, 0.80)
	pv._fill.light_energy = 0.28
	pv._fill.light_specular = 0.12
	pv._fill.rotation_degrees = Vector3(-24.0, 142.0, 0.0)
	if _rim == null:
		_rim = DirectionalLight3D.new()
		_rim.name = "Rim"
		_rim.shadow_enabled = false
		_rim.light_cull_mask = 0xFFFFF & ~Preview.FLOOR_LAYER
		pv.viewport.add_child(_rim)
	_rim.visible = true
	_rim.light_color = Color(1.0, 0.88, 0.72)
	_rim.light_energy = 0.32
	_rim.light_specular = 0.40
	_rim.rotation_degrees = Vector3(-22.0, -148.0, 0.0)
	Settings.apply_ssao(env, with_ssao)
	if with_ssao:
		env.ssao_intensity = 1.8
		env.ssao_light_affect = 0.65
	env.glow_enabled = true
	env.glow_normalized = false
	env.glow_intensity = 0.48
	env.glow_strength = 0.85
	env.glow_bloom = 0.12
	env.glow_hdr_threshold = 0.95
	env.glow_blend_mode = Environment.GLOW_BLEND_MODE_SOFTLIGHT
	env.tonemap_mode = Environment.TONE_MAPPER_ACES
	env.tonemap_exposure = 1.08
	env.tonemap_white = 1.0
	env.adjustment_enabled = true
	env.adjustment_contrast = 1.06
	env.adjustment_saturation = 1.02


func _yaw() -> float:
	return 50.0 if proto in ["steam-engine", "steam-turbine"] else -36.0


func _camera(yaw: float, pitch: float, extent: float) -> void:
	var cam := pv._camera
	pv._spin.rotation.y = deg_to_rad(yaw)
	pv._holder.position = -target
	pv._ground.position.y = -target.y - 0.012
	cam.projection = Camera3D.PROJECTION_ORTHOGONAL
	cam.size = extent
	cam.position = Vector3(0, sin(deg_to_rad(pitch)), cos(deg_to_rad(pitch))) * 32
	cam.look_at(pv._world.global_position, Vector3.UP)
	cam.near = 0.1
	cam.far = 60
	pv._sun.directional_shadow_max_distance = 22.0
	pv._pin_seeds()


func _snapshot(key: String) -> void:
	await RenderingServer.frame_post_draw
	var im := pv.viewport.get_texture().get_image()
	var path := base.path_join(key + ".png")
	if im == null or im.save_png(path) != OK:
		failed = true
		printerr("Capture failed ", path)
	else:
		print("Saved ", path, " ", im.get_size())


func _wire(key: String) -> void:
	pv._ground.visible = false
	pv.viewport.debug_draw = Viewport.DEBUG_DRAW_WIREFRAME
	await _snapshot(key)
	pv.viewport.debug_draw = Viewport.DEBUG_DRAW_DISABLED
	pv._ground.visible = true


func _mechanism() -> void:
	var config: Array = {
		"pumpjack": [Vector3(0.49, 1.73, 0.02), -16, 7, 3.63],
		"steam-engine": [Vector3(-1.2, 0.8, 0.40), 75, 10, 2.48],
		"assembling-machine-1": [Vector3(-0.01, 1.13, 0), -12, 61, 1.95],
		"assembling-machine-2": [Vector3(0.05, 0.72, 0.85), -18, 22, 1.85],
		"assembling-machine-3": [Vector3(0.05, 0.72, 0.85), -18, 22, 1.95],
		"chemical-plant": [Vector3(0.32, 1.32, 0.14), -24, 34, 1.95],
		"oil-refinery": [Vector3(-0.20, 0.92, 1.24), -20, 24, 2.40],
		"foundry": [Vector3(0.45, 1.15, 1.45), -18, 28, 2.75],
		"electromagnetic-plant": [Vector3(0.0, 0.95, 0.24), -20, 32, 2.45],
		"lab": [Vector3(0.0, 0.75, 0.0), -22, 28, 2.15],
		"electric-furnace": [Vector3(-0.32, 1.39, -0.47), -24, 62, 1.51],
		"centrifuge": [Vector3(0, 1.7, 0), -16, 53, 2.50],
		"boiler": [Vector3(-0.38, 0.56, 0.72), -14, 24, 1.85],
		"heat-exchanger": [Vector3(0.0, 0.78, 0.72), -12, 26, 1.95],
		"steam-turbine": [Vector3(-0.78, 1.48, -0.68), 64, 24, 2.85],
		"pump": [Vector3(0.0, 0.72, 0.0), -28, 32, 1.55],
		"radar": [Vector3(0.0, 1.45, 0.0), -24, 26, 2.65],
		"nuclear-reactor": [Vector3(-0.08, 0.45, 2.15), -18, 22, 1.85],
		"accumulator": [Vector3(0.0, 1.40, 0.0), -22, 26, 1.65],
		"solar-panel": [Vector3(0.45, 0.35, 0.55), -24, 28, 2.30],
		"medium-electric-pole": [Vector3(0.20, 4.35, 0.0), -24, 22, 1.50],
		"big-electric-pole": [Vector3(0.0, 4.82, 0.0), -24, 22, 2.10],
		"substation": [Vector3(0.0, 3.85, 0.0), -22, 24, 2.10],
		"beacon": [Vector3(0.0, 1.35, 0.0), -24, 30, 2.10],
		"roboport": [Vector3(0.0, 1.85, 0.05), -20, 36, 2.30],
		"storage-tank": [Vector3(0.0, 1.45, 0.0), -28, 32, 2.40],
		"offshore-pump": [Vector3(0.0, 0.65, -0.58), -54, 24, 1.55],
		"arithmetic-combinator": [Vector3(0.0, 0.42, 0.0), -28, 34, 1.50],
		"decider-combinator": [Vector3(0.0, 0.48, 0.0), -28, 34, 1.55],
		"constant-combinator": [Vector3(0.0, 0.44, 0.0), -28, 34, 1.35],
		"small-lamp": [Vector3(0.0, 0.32, 0.0), -28, 32, 1.20],
		"programmable-speaker": [Vector3(0.0, 2.95, 0.0), -24, 22, 1.90],
		"crusher": [Vector3(0.0, 0.72, 0.0), -22, 36, 2.40],
		"recycler": [Vector3(0.0, 1.35, 0.0), -26, 28, 2.80],
		"big-mining-drill": [Vector3(0.0, 1.65, 0.0), -24, 30, 3.60],
		"cryogenic-plant": [Vector3(0.0, 1.55, 0.25), -24, 30, 3.40],
		"biochamber": [Vector3(0.0, 1.55, 0.0), -24, 32, 2.50],
		"asteroid-collector": [Vector3(0.0, 1.05, -1.2), -24, 32, 2.60],
		"thruster": [Vector3(0.0, 0.35, 3.6), -36, 26, 4.80],
		"agricultural-tower": [Vector3(0.0, 2.55, 0.4), -24, 26, 3.20],
		"biolab": [Vector3(0.0, 1.25, 0.0), -24, 32, 3.40],
		"train-stop": [Vector3(-1.2, 3.15, 0.0), -22, 22, 3.40],
		"space-platform-hub": [Vector3(0.0, 2.25, 0.0), -28, 34, 5.20],
		"cargo-bay": [Vector3(0.0, 1.15, 0.0), -28, 34, 2.80],
		"rail-signal": [Vector3(0.0, 0.65, 0.0), -28, 26, 1.40],
		"rail-chain-signal": [Vector3(0.0, 0.40, 0.0), -28, 28, 1.30],
		"heat-pipe": [Vector3(0.0, 0.14, 0.0), -28, 38, 1.25],
		"wooden-chest": [Vector3(0.0, 0.32, 0.0), -28, 32, 1.35],
		"iron-chest": [Vector3(0.0, 0.34, 0.0), -28, 32, 1.35],
		"steel-chest": [Vector3(0.0, 0.38, 0.0), -28, 32, 1.40],
		"small-electric-pole": [Vector3(0.0, 3.70, 0.0), -22, 22, 1.75],
		"stone-furnace": [Vector3(0.0, 0.42, 0.55), -18, 24, 1.85],
		"active-provider-chest": [Vector3(0.0, 0.46, 0.0), -28, 36, 1.40],
		"passive-provider-chest": [Vector3(0.0, 0.46, 0.0), -28, 36, 1.40],
		"storage-chest": [Vector3(0.0, 0.46, 0.0), -28, 36, 1.40],
		"buffer-chest": [Vector3(0.0, 0.46, 0.0), -28, 36, 1.40],
		"requester-chest": [Vector3(0.0, 0.46, 0.0), -28, 36, 1.40],
		"steel-furnace": [Vector3(0.0, 0.65, 0.55), -18, 26, 2.15],
		"heating-tower": [Vector3(0.0, 0.90, 0.85), -24, 28, 2.85],
		"lightning-rod": [Vector3(0.0, 6.20, 0.0), -24, 20, 2.10],
		"lightning-collector": [Vector3(0.0, 6.90, 0.0), -24, 22, 2.80],
		"fusion-reactor": [Vector3(-0.6, 1.65, 0.6), -26, 30, 3.90],
		"fusion-generator": [Vector3(0.0, 1.05, -0.4), -28, 30, 3.20],
		"cargo-landing-pad": [Vector3(0.0, 1.85, 0.0), -28, 34, 5.20],
		"selector-combinator": [Vector3(0.0, 0.46, 0.0), -28, 34, 1.55],
		"display-panel": [Vector3(0.0, 0.58, 0.0), -20, 26, 1.35],
		"power-switch": [Vector3(0.0, 0.68, 0.0), -22, 28, 1.95],
		"laser-turret": [Vector3(0.0, 1.10, 0.0), -28, 30, 2.25],
		"flamethrower-turret": [Vector3(0.0, 0.72, 0.25), -32, 30, 2.55],
		"artillery-turret": [Vector3(0.0, 1.65, -0.45), -36, 26, 4.30],
		"land-mine": [Vector3(0.0, 0.14, 0.0), -28, 36, 1.15],
		"rocket-turret": [Vector3(0.0, 1.25, 0.0), -28, 30, 2.85],
		"tesla-turret": [Vector3(0.0, 2.15, 0.0), -28, 26, 4.10],
		"railgun-turret": [Vector3(0.0, 1.05, -0.35), -38, 24, 4.20],
		"defender": [Vector3(0.0, 0.32, 0.0), -28, 28, 1.15],
		"distractor": [Vector3(0.0, 0.28, 0.0), -28, 30, 1.25],
		"destroyer": [Vector3(0.0, 0.42, 0.0), -28, 30, 1.45],
		"capture-robot": [Vector3(0.0, 0.40, 0.0), -28, 26, 2.75],
		"car": [Vector3(0.0, 0.72, 0.0), -34, 28, 2.60],
		"tank": [Vector3(0.0, 1.05, -0.10), -34, 26, 3.05],
		"spidertron": [Vector3(0.0, 2.05, 0.0), -30, 28, 5.20],
		"artillery-wagon": [Vector3(0.0, 1.85, -0.35), -42, 24, 5.90],
		"infinity-cargo-wagon": [Vector3(0.0, 1.15, 0.0), -44, 24, 5.40],
		"cargo-pod": [Vector3(0.0, 1.55, 0.0), -26, 26, 2.20],
		"cargo-pod-container": [Vector3(0.0, 1.20, 0.0), -26, 28, 2.60],
		"landing-pad-unloading-bay": [Vector3(0.0, 1.05, 0.0), -28, 34, 3.40],
		"rail-ramp": [Vector3(0.0, 2.25, 0.0), -34, 24, 9.20],
		"rail-support": [Vector3(0.0, 2.25, 0.0), -26, 24, 3.60],
		"loader": [Vector3(0.0, 0.24, 0.0), -28, 36, 1.65],
		"loader-1x1": [Vector3(0.0, 0.24, 0.0), -28, 36, 1.25],
		"lane-splitter": [Vector3(0.0, 0.30, 0.0), -28, 36, 1.30],
		"captive-biter-spawner": [Vector3(0.0, 1.15, 0.0), -26, 30, 4.20],
		"market": [Vector3(0.0, 1.95, 0.0), -26, 28, 3.30],
		"one-way-valve": [Vector3(0.0, 0.40, 0.0), -28, 34, 1.20],
		"overflow-valve": [Vector3(0.0, 0.40, 0.0), -28, 34, 1.20],
		"top-up-valve": [Vector3(0.0, 0.40, 0.0), -28, 34, 1.20],
		"crash-site-chest-1": [Vector3(0.0, 0.48, 0.0), -28, 30, 1.40],
		"crash-site-chest-2": [Vector3(0.0, 0.48, 0.0), -28, 30, 1.40],
		"fulgoran-ruin-vault": [Vector3(0.0, 2.30, 0.0), -28, 30, 8.80],
		"fulgoran-ruin-attractor": [Vector3(0.0, 2.75, 0.0), -26, 24, 3.80],
		"fulgoran-ruin-stonehenge": [Vector3(0.0, 2.25, 0.0), -26, 26, 4.20],
		"fulgoran-ruin-colossal": [Vector3(0.0, 1.15, 0.0), -28, 32, 7.20],
		"fulgoran-ruin-huge": [Vector3(0.0, 1.55, 0.0), -28, 32, 4.60],
		"cliff-sides": [Vector3(0.0, 1.25, 0.25), -14, 24, 3.40],
		"cliff-outer": [Vector3(0.0, 1.25, 0.0), -24, 26, 3.60],
		"cliff-inner": [Vector3(0.0, 1.25, 0.0), -24, 26, 3.60],
		"cliff-exit": [Vector3(-0.3, 1.20, 0.2), -18, 26, 3.20],
		"cliff-entrance": [Vector3(0.3, 1.20, 0.2), -18, 26, 3.20],
		"straight-rail": [Vector3(0.0, 0.12, 0.0), -20, 42, 1.80],
		"half-diagonal-rail": [Vector3(0.0, 0.12, 0.0), -20, 42, 3.20],
		"curved-rail-a": [Vector3(0.0, 0.12, 0.0), -20, 42, 3.40],
		"curved-rail-b": [Vector3(0.0, 0.12, 0.0), -20, 42, 3.40],
		"legacy-straight-rail": [Vector3(0.0, 0.12, 0.0), -20, 42, 1.80],
		"legacy-curved-rail": [Vector3(0.0, 0.12, 0.0), -20, 42, 4.40],
		"elevated-straight-rail": [Vector3(0.0, 4.55, 0.0), -28, 28, 2.00],
		"elevated-half-diagonal-rail": [Vector3(0.0, 4.55, 0.0), -28, 28, 3.40],
		"elevated-curved-rail-a": [Vector3(0.0, 4.55, 0.0), -28, 28, 3.60],
		"elevated-curved-rail-b": [Vector3(0.0, 4.55, 0.0), -28, 28, 3.60],
	}.get(proto, [target, -28, 32, 2.40])
	var center := target
	target = config[0]
	_camera(float(config[1]), float(config[2]), float(config[3]))
	target = center


func _tcp_send_all(tcp: StreamPeerTCP, data: PackedByteArray) -> bool:
	var offset := 0
	var total := data.size()
	while offset < total:
		var chunk: PackedByteArray = data if offset == 0 else data.slice(offset, total)
		var res: Array = tcp.put_partial_data(chunk)
		var err := int(res[0])
		var sent := int(res[1])
		if err == OK:
			offset += sent
			if sent == 0:
				OS.delay_msec(1)
		elif err == ERR_BUSY:
			tcp.poll()
			OS.delay_msec(1)
		else:
			return false
	return true


func _film(key: String) -> void:
	var path := base.path_join(key + ".mp4")
	var video_port_str: String = arg("video-port")
	var count := fps * 10
	var start := Time.get_ticks_msec()
	var tcp: StreamPeerTCP = null
	var ff := {}
	var pipe: FileAccess = null
	var pid := -1
	if not video_port_str.is_empty():
		tcp = StreamPeerTCP.new()
		if tcp.connect_to_host("127.0.0.1", int(video_port_str)) != OK:
			printerr("Error connecting to video server for ", path)
			failed = true
			return
		var connected := false
		for _w in 200:
			tcp.poll()
			if tcp.get_status() == StreamPeerTCP.STATUS_CONNECTED:
				connected = true
				break
			if tcp.get_status() == StreamPeerTCP.STATUS_ERROR:
				break
			OS.delay_msec(10)
		if not connected:
			printerr("Timeout connecting to video server for ", path)
			tcp.disconnect_from_host()
			failed = true
			return
		tcp.set_no_delay(true)
		var header: PackedByteArray = ("%d %d %s\n" % [fps, count, path]).to_utf8_buffer()
		if not _tcp_send_all(tcp, header):
			printerr("Error sending video header for ", path)
			tcp.disconnect_from_host()
			failed = true
			return
	else:
		var ff_bin: String = arg("ffmpeg")
		if ff_bin.is_empty():
			ff_bin = "ffmpeg.exe"
		var ff_args := PackedStringArray([
			"-hide_banner", "-loglevel", "error", "-y", "-f", "rawvideo", "-pixel_format", "rgba",
			"-video_size", "1920x1080", "-framerate", str(fps), "-i", "pipe:0",
			"-c:v", "h264_nvenc", "-preset", "p5", "-cq", "17", "-b:v", "0",
			"-pix_fmt", "yuv420p", "-movflags", "+faststart", path])
		for _attempt in 40:
			ff = OS.execute_with_pipe(ff_bin, ff_args, true)
			if not ff.is_empty():
				break
			OS.delay_msec(250)
		if ff.is_empty():
			printerr("Error launching ffmpeg for ", path)
			failed = true
			return
		pipe = ff["stdio"]
		pid = int(ff["pid"])
	print("Recording ", path, " ...")
	if key == "mechanism":
		_mechanism()
	else:
		_camera(_yaw(), 32, span)
	var lead := fps if key in ["before", "working"] else 0
	pv.set_playing(false)
	pv.set_playing(true)
	pv.set_process(false)
	pv.viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	if lead > 0:
		_working(false)
	for i in count:
		if lead > 0 and i == lead:
			_working(true)
		if key == "turntable":
			pv._spin.rotation.y = deg_to_rad(_yaw()) + TAU * float(i) / count
		pv._drive((0.4 if key == "mechanism" else 1.0) / fps)
		await RenderingServer.frame_post_draw
		var im := pv.viewport.get_texture().get_image()
		if im.get_format() != Image.FORMAT_RGBA8:
			im.convert(Image.FORMAT_RGBA8)
		if tcp != null:
			if not _tcp_send_all(tcp, im.get_data()):
				printerr("Video TCP error ", path, " frame ", i)
				failed = true
				break
		elif not pipe.store_buffer(im.get_data()):
			printerr("Video pipe error ", path, " frame ", i, " ", ff["stderr"].get_line())
			failed = true
			break
	if tcp != null:
		var ack := ""
		for _w in 1200:
			tcp.poll()
			var avail := tcp.get_available_bytes()
			if avail >= 2:
				var got: Array = tcp.get_data(avail)
				if int(got[0]) == OK:
					var raw: PackedByteArray = got[1]
					ack = raw.get_string_from_utf8().strip_edges()
				break
			if tcp.get_status() != StreamPeerTCP.STATUS_CONNECTED:
				break
			OS.delay_msec(10)
		tcp.disconnect_from_host()
		if not ack.begins_with("OK"):
			printerr("Video server encode failed for ", path, " ack=", ack)
			failed = true
	else:
		pipe.close()
		var err_pipe: FileAccess = ff.get("stderr")
		if err_pipe != null:
			err_pipe.close()
		while OS.is_process_running(pid):
			await process_frame
	print("Encoded ", key, ", ", count, " frames in ", Time.get_ticks_msec() - start, "ms")


## Report a working state through the same per-instance shader data as an in-world state change.
func _working(on: bool) -> void:
	var playback := pv.play_state()
	if playback._anim == null:
		return
	if not on:
		playback._anim.reset()
	playback._working[playback.UNIT] = 1 if on else 0
	for group in playback.groups:
		Anim.place(group, playback._anim, playback._working)


## Record actual shader bindings and material splits after ModelLibrary import and native baking.
func _report(label: String) -> void:
	var meshes := [pv.shown_mesh]
	var rows := []
	var clips := []
	for part: ModelLibrary.AnimPart in ModelLibrary.parts_for(pv.model):
		if part.mesh != null:
			meshes.append(part.mesh)
			clips.append({"kind": part.kind, "frames": int(part.bake.get("frames", 0)),
				"duration": float(part.bake.get("duration", 0)), "motion": part.motion})
	for mesh: Mesh in meshes:
		for i in mesh.get_surface_count():
			var m := mesh.surface_get_material(i) as ShaderMaterial
			if m == null:
				continue
			var row := {}
			for key in ["modeller_tex", "use_albedo_tex", "use_orm_tex", "occlusion_mode",
					"use_normal_tex", "normal_scale", "activity_glow", "metallic", "roughness"]:
				row[key] = m.get_shader_parameter(key)
			if mesh is ArrayMesh:
				var am := mesh as ArrayMesh
				row["vertices"] = am.surface_get_array_len(i)
				row["triangles"] = am.surface_get_array_index_len(i) / 3
				row["tangent"] = bool(am.surface_get_format(i) & Mesh.ARRAY_FORMAT_TANGENT)
			rows.append(row)
	var meta := {"source": pv.model, "renderer": RenderingServer.get_current_rendering_driver_name(),
		"gpu": RenderingServer.get_video_adapter_name(), "playing": pv.can_play(), "surfaces": rows, "parts": clips}
	var file := FileAccess.open(base.path_join(label + "-import.json"), FileAccess.WRITE)
	if file != null:
		file.store_string(JSON.stringify(meta, "  "))
