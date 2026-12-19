extends SceneTree
## Pack manifests, selected assets, glTF clips and shared rendering adapters.
const Packs := preload("res://scripts/world/model_packs.gd")
const Motion := preload("res://scripts/world/model_motion.gd")
const Library := preload("res://scripts/world/model_library.gd")
const ModelSkin := preload("res://scripts/world/model_skin.gd")
const Swarm := preload("res://scripts/world/robot_swarm.gd")
const TestEnv := preload("res://tests/test_env.gd")
const GLB := "res://tests/fixtures/baked_box.glb"
const NAME := "transport-belt"
var failures := 0
var checks := 0


func _initialize() -> void:
	_run.call_deferred()


func _check(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		printerr("FAIL ", what)
		failures += 1


func _schema() -> void:
	var invalid := Motion.parse({"dummy": {"launch": {"clamp_count": 1.5, "lift_after": NAN},
		"belt": {"speed": "fast"}, "parts": {"x": {"mode": "script", "axis": [0,0,0],
			"slide": [INF,0,0], "speed": 99}}, "actions": [], "clips": [false]}})
	_check(invalid.is_empty(), "discard unsafe and malformed fields")
	var profile: Dictionary = Motion.parse({"Test": {"parts": {"anim_gear*": {"speed": -2},
		"gear.001": {"enabled": false}, "foo": {"axis": [3,4,0]}},
		"clips": ["A", "A", "B"], "launch": {"door_time": 5, "clamp_count": 0}}})["test"]
	_check(profile.clips == ["A", "B"], "distinct clips")
	_check(Motion.part_for(profile, "gear", "anim_gear.001").mode == "still", "specific Blender suffix")
	_check(Motion.part_for(profile, "gear", "anim_gear").speed == -2, "wildcard part")
	_check(profile.parts.foo.axis.is_equal_approx(Vector3(0.6,0.8,0)), "normalize axes")
	_check(Motion.part_for(profile, "door_silo_w", "").time == 5, "door defaults")
	_check(profile.launch.clamp_count == 0, "zero clamps")
	var doc := {"animations": [{"name":"A"}, {"name":"B"}, {"name":"C"}]}
	_check(ModelSkin._select_clips(doc, ["B","A"]).animations == [doc.animations[1],doc.animations[0]], "named layers")
	_check(ModelSkin._select_clips(doc, ["B","unknown"]).animations.size() == 3, "fallback to full set")
	_check(doc.animations.size() == 3, "shared document unchanged")
	_check(ModelSkin.bake(GLB, {}, ["Spin"]).get("animated", false), "native clip bake")
	_check(ModelSkin.bake(GLB, {}, ["none"]).get("animated", false), "missing clip fallback")


func _nodes() -> void:
	var profile: Dictionary = Motion.parse({"pad": {"nodes": {"anim_fan_silo": "spin_cooler",
		"fake": "baked", "unsafe": "res://a.gd"}, "parts": {"spin_cooler": {"period": 3}}}}).pad
	_check(profile.nodes == {"anim_fan_silo": "anim_spin_cooler"}, "rigid names only")
	var job := Library.Load.new()
	job.path = "res://assets/models/packs/placeholders/rocket-silo.glb"
	job.profile = profile
	job.run()
	var renamed := false
	for entry: Array in job.parts:
		if entry[0] == "anim_spin_cooler":
			renamed = true
	_check(job.ok and renamed, "node mapped during normal GLB read")
	var scene := Node3D.new()
	for label in ["Base", "Flywheel"]:
		var child := MeshInstance3D.new()
		child.name = label
		var body := ArrayMesh.new()
		body.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, BoxMesh.new().get_mesh_arrays())
		child.mesh = body
		scene.add_child(child)
	var parts := []
	var mesh := Library._flatten(scene, parts, false, {"Flywheel": "anim_spin_cooler"})
	_check(mesh != null and parts.size() == 1 and parts[0].kind == "spin_cooler",
		"bind artist name on imported scene")
	scene.free()


func _packs() -> void:
	var dir := ProjectSettings.globalize_path("user://model-motion")
	var folder := dir.path_join("folder")
	DirAccess.make_dir_recursive_absolute(folder)
	var asset := FileAccess.get_file_as_bytes(GLB)
	var f := FileAccess.open(folder.path_join(NAME + ".glb"), FileAccess.WRITE)
	f.store_buffer(asset)
	f.close()
	f = FileAccess.open(folder.path_join("pack.json"), FileAccess.WRITE)
	f.store_string(JSON.stringify({"animations": {"*": {"belt": {"speed": -4}},
		NAME: {"belt": {"speed": 0.5}, "clip": "Spin"}}}))
	f.close()
	var z := ZIPPacker.new()
	z.open(dir.path_join("motion.zip"))
	z.start_file("root/" + NAME + ".glb")
	z.write_file(asset)
	z.close_file()
	z.start_file("root/pack.json")
	z.write_file(JSON.stringify({"animations":{"transport-*":{"belt":{"speed":1.25}}}}).to_utf8_buffer())
	z.close_file()
	z.close()
	var order := ["dir:folder", "zip:motion.zip"]
	Packs.configure(dir, order, [])
	Packs.wait()
	Packs.set_choices({NAME: order[0]})
	Library.choices_changed([], "*")
	var profile := Library.animation_profile(NAME)
	_check(profile.get("belt", {}).get("speed") == 0.5, "exact folder entry over wildcard")
	_check(Library.animation_profile("fast-transport-belt@dir:folder").get("belt", {}).get("speed") == 0.5,
		"tier inherits pack settings through the base mesh")
	_check(profile.get("clips", []) == ["Spin"], "clip shorthand")
	_check(Library.animation_profile(NAME + "@" + order[1]).get("belt", {}).get("speed") == 1.25,
		"explicit ZIP selection independent of folder")
	Packs.set_choices({NAME: order[1]})
	Library.choices_changed([NAME])
	_check(Library.animation_profile(NAME).get("belt", {}).get("speed") == 1.25, "changed active pack")
	_check(profile.get("belt", {}).get("speed") == 0.5, "original load snapshot remains intact")
	var enabled := Packs.pack_animations
	Packs.pack_animations = false
	_check(Library.animation_profile(NAME).is_empty(), "global opt-out")
	Packs.pack_animations = enabled


func _adapters() -> void:
	var rig := {"parts": [], "data": {"angles": [0.5,null], "grip_angles": [0.25,null],
		"lengths": [1,1], "turn": 0, "shoulder": Vector3.ZERO, "elbow": Vector3.UP, "grip": Vector3.UP * 2}}
	var adapted := Library._commit_rig(rig, "motion", {"close_scale": 2, "grip_scale": 0.5})
	_check(adapted.angles == [1.0,null] and adapted.grip_angles == [0.125,null], "pincer poses")
	_check(rig.data.angles[0] == 0.5 and rig.data.grip_angles[0] == 0.25, "source rig unchanged")
	var box := ArrayMesh.new()
	box.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, BoxMesh.new().get_mesh_arrays())
	var mesh := Swarm._robot_mesh(box, 1, Transform3D.IDENTITY, true, 0.33, 0.28, {"bob": 0, "bob_rate": 2})
	var robot := mesh.surface_get_material(0) as ShaderMaterial
	_check(robot.get_shader_parameter("robot_bob") == 0 and robot.get_shader_parameter("robot_bob_rate") == 2,
		"robot bob uniforms")
	_check(is_equal_approx(float(robot.get_shader_parameter("robot_grip")), 0.33), "cargo grip")
	var belt := ArrayMesh.new()
	belt.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, BoxMesh.new().get_mesh_arrays())
	var surface := ShaderMaterial.new()
	surface.shader = Library.FactorioShader
	surface.resource_name = Library.BELT_MATERIAL
	belt.surface_set_material(0, surface)
	Library._setup_belt(belt, NAME, {"speed": -0.5, "chevron_period": 2})
	var adjusted := belt.surface_get_material(0) as ShaderMaterial
	_check(float(adjusted.get_shader_parameter("belt_speed")) < 0.0, "reverse visual scroll")
	_check(adjusted.get_shader_parameter("belt_chevron_period") == 2, "chevron spacing")


func _terrain() -> void:
	if not Library.rocket_vfx_enhanced:
		return
	var world_script := load("res://scripts/world/world.gd") as GDScript
	var world = world_script.new()
	var site = world_script.Rec.new()
	site.extra = {Library.PACK_KEY: "dir:other"}
	world.silo_positions[100] = Vector2(6,6)
	world.silo_positions[200] = Vector2(20,20)
	world.entities[200] = site
	Library._silo_holes["rocket-silo"] = Vector3(0,0,2.6)
	Library._silo_holes["rocket-silo@dir:other"] = Vector3(1,-1,3)
	var holes: PackedVector3Array = world._silo_holes_for_chunk(Vector2i.ZERO)
	_check(holes.size() == 2 and holes[0].is_equal_approx(Vector3(6,6,2.66))
		and holes[1].is_equal_approx(Vector3(21,19,3.06)), "two terrain cutouts from different packs")
	Library._silo_holes.clear()
	world.free()


func _run() -> void:
	TestEnv.isolate("pack-motion")
	_schema()
	_nodes()
	_packs()
	_adapters()
	_terrain()
	Packs.configure("", [], [])
	Packs.wait()
	await process_frame
	TestEnv.clean()
	print("PACK_MOTION checks ", checks, " failures ", failures)
	quit(int(failures > 0))
