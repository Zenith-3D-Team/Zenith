extends SceneTree
## Exercise the real pack loader, drift batches and per-composition debris models.
## Run with -- --space-debris=old to check the scaled small-body path too.
const TestEnv := preload("res://tests/test_env.gd")
const Library := preload("res://scripts/world/model_library.gd")
const Packs := preload("res://scripts/world/model_packs.gd")
const Rockets := preload("res://scripts/world/rockets.gd")
const KINDS := ["metallic", "carbonic", "oxide", "promethium"]
const SIZES := ["small", "medium", "big", "huge"]
var failures := 0


class Feed extends RefCounted:
	signal rocket_launched
	signal asteroid_chunks_changed
	var asteroid_chunks := []


func _initialize() -> void:
	_run.call_deferred()


func _check(ok: bool, description: String) -> void:
	if not ok:
		failures += 1
		printerr("FAIL ", description)


func _planet_surfaces() -> void:
	# Travel reuses the same sky material. Exercise the transition from storms
	# and reflective terrain to lava, ice and a destination without a planet.
	# Tiny stand-ins keep this test independent of an installed expansion.
	var main = load("res://scripts/world/space_sky.gd")
	var scene = main.new()
	var sky: ShaderMaterial = scene.material
	var tex := ImageTexture.create_from_image(Image.create_empty(2, 1, false, Image.FORMAT_RGBA8))
	var saved: Dictionary = main._maps
	main._maps = {}
	for location: String in ["nauvis", "fulgora", "vulcanus", "gleba", "aquilo", ""]:
		var maps := {}
		if not location.is_empty():
			maps = {"map": tex, "clouds": tex}
			if location in ["nauvis", "fulgora"]:
				maps.normal = tex
			if location != "vulcanus":
				maps.reflectivity = tex
			else:
				maps.emission = tex
		main._maps[location] = maps
		scene.show_planet(location)
		var detailed: bool = main.planet_models and not location.is_empty()
		_check(sky.get_shader_parameter("planet_model_on") == float(detailed), location + " surface")
		_check(sky.get_shader_parameter("planet_storm") == float(detailed and location == "fulgora"), location + " storm")
		for channel: String in ["normal", "reflectivity", "emission"]:
			var enabled := maps.has(channel) and (detailed or channel == "emission")
			var key := "planet_" + channel
			_check(sky.get_shader_parameter(key + "_on") == float(enabled), location + " " + key)
			if enabled:
				_check(sky.get_shader_parameter(key) == tex, location + " bound " + key)
	main._maps = saved


func _run() -> void:
	TestEnv.isolate("space-geology")
	Packs.configure("", [], [])
	Packs.wait()
	var layer := Rockets.new()
	layer.model = Feed.new()
	root.add_child(layer)
	layer.set_process(false)
	var pending := []
	for kind: String in KINDS:
		for size: String in SIZES:
			pending.append(size + "-" + kind + "-asteroid")
		var piece := kind + "-asteroid-chunk"
		pending.append(piece)
		layer.model.asteroid_chunks.append({"name": piece, "position": Vector2(2, 4), "velocity": Vector2.ZERO})
	layer._on_chunks()
	var until := Time.get_ticks_msec() + 20000
	while not pending.is_empty() and Time.get_ticks_msec() < until:
		for name: String in pending.duplicate():
			if not Library.ready(name):
				continue
			pending.erase(name)
			var mesh := Library.mesh_for(name)
			_check(mesh != null and mesh.get_surface_count() == 1, name + " single surface")
			if mesh == null:
				continue
			var material := mesh.surface_get_material(0) as ShaderMaterial
			for channel: String in ["albedo_tex", "normal_tex", "orm_tex"]:
				_check(material != null and material.get_shader_parameter(channel) is Texture2D, name + " " + channel)
			if name.ends_with("-chunk"):
				_check(mesh.get_aabb().get_center().length() < 0.005, name + " centres its tumble")
		Library.poll()
		await process_frame
	_check(pending.is_empty(), "models still pending %s" % [pending])
	# Leave the bridge list alone. Completing a load must replace the temporary
	# sphere on the existing MultiMesh even when no fresh position has arrived.
	layer._place_chunks()
	for kind: String in KINDS:
		var piece := kind + "-asteroid-chunk"
		var key := piece if Rockets.separate_debris else "small-" + kind + "-asteroid"
		var batch: MultiMesh = layer._chunk_meshes[piece].multimesh
		_check(batch.visible_instance_count == 1 and batch.mesh == Library.mesh_for(key)
			and batch.mesh == Rockets.chunk_visual(piece), piece + " drift and claw use " + key)
	_check(Rockets.chunk_model("modded-asteroid-chunk") == "small-modded-asteroid", "modded fallback")
	layer.free()
	Library.wait_prune()
	_planet_surfaces()
	TestEnv.clean()
	print("SPACE GEOLOGY FAILS: ", failures)
	quit(int(failures != 0))
