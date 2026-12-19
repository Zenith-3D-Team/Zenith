extends SceneTree
## The actual pack loader, materials, posed walk and persistent GPU records.
const TestEnv := preload("res://tests/test_env.gd")
const Library := preload("res://scripts/world/model_library.gd")
const Packs := preload("res://scripts/world/model_packs.gd")
const Movers := preload("res://scripts/world/movers.gd")
const Creatures := preload("res://scripts/world/creatures.gd")
const Rigs := preload("res://scripts/world/creature_models.gd")
const Protos := preload("res://scripts/world/protos.gd")
const WALK := "big-biter"
const IDLE := "biter-spawner"
var failures := 0


func _check(ok: bool, message: String) -> void:
	if not ok:
		failures += 1
		print("FAIL: ", message)


func _initialize() -> void:
	TestEnv.isolate("pack-gait")
	_run.call_deferred()


func _run() -> void:
	var folder := OS.get_user_data_dir().path_join("models")
	var pack := folder.path_join("walk")
	DirAccess.make_dir_recursive_absolute(pack)
	for key in [WALK, IDLE]:
		var file: String = key + ".glb"
		var src := "res://assets/models/packs/placeholders/" + file
		var out := FileAccess.open(pack.path_join(file), FileAccess.WRITE)
		out.store_buffer(FileAccess.get_file_as_bytes(src))
		out.close()
	var manifest := FileAccess.open(pack.path_join("pack.json"), FileAccess.WRITE)
	manifest.store_string(JSON.stringify({"animations": {
		WALK: {"gait": {"stride": 3.25, "swing": 0.5, "lift": 1.25}},
		IDLE: {"gait": {"idle_rate": 0.375}},
		"small-biter": {"gait": {"stride": 1.5}}
	}}))
	manifest.close()
	Packs.configure(folder, ["dir:walk"], [])
	Packs.wait()
	Library.choices_changed([])
	var bad := Packs.Motion.parse({WALK: {"gait": {"stride": 0, "idle_rate": "fast", "swing": -1, "lift": INF}}})
	_check(bad.is_empty(), "out-of-range, non-finite and nonnumeric controls are ignored")
	_check_materials()
	_check_walkers()
	TestEnv.clean()
	print("pack_gait_test: %s" % ("PASS" if failures == 0 else "%d FAILED" % failures))
	quit(0 if failures == 0 else 1)


func _check_materials() -> void:
	var mesh := Library.mesh_for(WALK)
	var idle := Library.mesh_for(IDLE)
	_check(mesh != null and idle != null, "the test pack loads")
	if mesh == null or idle == null:
		return
	var m := mesh.surface_get_material(0) as ShaderMaterial
	var table: Dictionary = Rigs.rig(WALK)["limbs"][0]
	var step: Vector4 = m.get_shader_parameter("rig_gait")[0]
	var bend: Vector4 = m.get_shader_parameter("rig_bend")[0]
	_check(is_equal_approx(step.y, table["gait"][1] * 0.5) and is_equal_approx(step.z, table["gait"][2] * 1.25),
		"swing and lift scale the loaded walk")
	_check(is_equal_approx(bend.x, table["bend"][0]) and is_equal_approx(bend.y, table["bend"][1] * 1.25),
		"lift affects dynamic knee flexion only")
	_check(is_equal_approx((idle.surface_get_material(0) as ShaderMaterial).get_shader_parameter("rig_rate"), 0.375),
		"idle rig reads loops per second")
	var small := Library.mesh_for("small-biter")
	_check(small != null and float(small.get_meta(Rigs.STRIDE_META, 0.0)) == 1.5, "tier override on a scaled mesh")
	var base := Library.mesh_for(WALK + "@builtin:placeholders")
	_check(base != null and not base.has_meta(Rigs.STRIDE_META), "pinned stock mesh retains its gait")


func _check_walkers() -> void:
	var movers := Movers.new()
	var db := Protos.new()
	db.add_entities([[11, WALK, "unit", -0.2, -0.2, 0.2, 0.2, 1, 1, 1, 1, 1]])
	movers.protos = db
	root.add_child(movers)
	var herd := movers.creatures
	var body := Node3D.new()
	herd.add(10, WALK, body)
	var actor: Creatures.Creature = herd._creatures[10]
	actor.phase = 0.0
	body.position.x = 0.8125
	herd._step(actor, 0.0, Vector3.ZERO, true)
	_check(is_equal_approx(actor.phase, TAU * 0.25), "posed walker covers a quarter cycle")
	for i in 10:
		movers.handle({"t":"mv", "k":1 + i * 4, "l":[[11, 11, (10 + i) * 256, 12 * 256]]})
		movers._process(1.0 / 60.0)
	var walker: Movers.Mover = movers._movers.get(11)
	_check(walker != null and walker.slot >= 0 and walker.recorded, "GPU walker registered")
	if walker != null and walker.slot >= 0 and walker.recorded:
		_check_reload(movers, walker)
	movers.reset()
	body.free()
	movers.free()


func _check_reload(movers: Movers, walker: Movers.Mover) -> void:
	var old := movers.records.state(walker.slot)
	_check(is_equal_approx(walker.walked, 9.0), "fixture spans more than two complete pack cycles")
	_check(is_equal_approx((old["kind"] as Vector4).y, TAU / 3.25), "GPU rate matches the pack")
	var phase := movers.records.creature_gait(old).x
	Packs.pack_animations = false
	Library.choices_changed([])
	var original := Library.mesh_for(WALK)
	_check(original != null and not original.has_meta(Rigs.STRIDE_META), "compatibility mode loads default rig")
	movers.creatures._refresh_models()
	var now := movers.records.state(walker.slot)
	var rate := TAU / float(Creatures.LOOP_DISTANCE[WALK])
	_check(is_equal_approx((now["kind"] as Vector4).y, rate), "already spawned walker changes stride")
	_check(absf(angle_difference(phase, movers.records.creature_gait(now).x)) < 0.0001, "no rebind phase jump")
	_check((old["pos"] as Vector3).is_equal_approx(now["pos"]), "rebind preserves the rendered position")
	movers.handle({"t":"mv", "k":41, "l":[[11, 11, 20 * 256, 12 * 256]]})
	_check(is_equal_approx(walker.walked, 10.0), "next movement update retains the full travel history")
	_check(is_equal_approx((movers.records.state(walker.slot)["kind"] as Vector4).y, rate), "future records keep the new gait")
