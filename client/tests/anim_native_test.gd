extends SceneTree
## AnimNative (C++) & anim.gd / turrets.gd / collectors.gd / vehicle_anim.gd verification & benchmarks:
##   godot --headless --audio-driver Dummy --path client -s res://tests/anim_native_test.gd

const Anim := preload("res://scripts/world/anim.gd")
const Turrets := preload("res://scripts/world/turrets.gd")
const Collectors := preload("res://scripts/world/collectors.gd")
const VehicleAnim := preload("res://scripts/world/vehicle_anim.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const Movers := preload("res://scripts/world/movers.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const TestEnv := preload("res://tests/test_env.gd")

var _fails := 0
var _checks := 0


func _check(ok: bool, what: String) -> void:
	_checks += 1
	if not ok:
		_fails += 1
		if _fails <= 25:
			print("FAIL: ", what)


func _initialize() -> void:
	TestEnv.isolate("anim-native-test")
	_run.call_deferred()


func _run() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_exists(&"AnimNative"):
		print("anim_native_test: AnimNative missing (DLL not rebuilt)")
		quit(1)
		return

	var mp = ModelLibrary.ModelPacks
	mp.configure(OS.get_user_data_dir().path_join("no-packs"), [], [])
	mp.wait()
	ModelLibrary.choices_changed([])
	for mname: String in ["gun-turret", "laser-turret", "asteroid-collector", "tank", "car", "spidertron", "electric-mining-drill", "burner-mining-drill", "gate", "splitter"]:
		var mesh := ModelLibrary.mesh_for(mname)
		for _i in 1200:
			if mesh != null:
				break
			await process_frame
			mesh = ModelLibrary.mesh_for(mname)
		_check(mesh != null, "model loaded: %s" % mname)

	_test_anim_state_and_buffer_pack()
	_test_machine_speed()
	_test_worms_told()
	_test_anim_sweep_and_old_switch()
	_test_gone_units_forgotten()
	_test_turrets_aim_and_batch()
	_test_placeholders_baked_models()
	_test_turret_mask()
	_test_action_clip()
	await _test_collectors_bezier_and_pack()
	_test_vehicle_cleats_and_spider_ik()
	_run_benchmarks()

	TestEnv.clean()
	print("anim_native_test: %d checks, %d failures" % [_checks, _fails])
	quit(1 if _fails > 0 else 0)


## The inserters and powered combinators noted for their glow: the cleanup drops the gone ones only.
class _World:
	extends Node
	var entities := {}
	var chunks := {}

	func focus() -> Vector2:
		return Vector2.ZERO


func _test_gone_units_forgotten() -> void:
	var anim := Anim.new()
	var world := _World.new()
	anim.world = world
	world.entities = {1: true, 3: true}
	anim._arm_units = {1: true, 2: true}
	anim._note_power(3)
	anim._note_power(4)
	anim._cleanup_timer = Anim.CLEANUP_INTERVAL
	for _i in 4:
		anim._process(0.01)
	_check(anim._arm_units.keys() == [1] and anim._power_units.keys() == [3] and anim.heat_working.keys() == [3],
		"the cleanup forgets gone inserters and powered units, and keeps the rest (%s, %s, %s)" % [anim._arm_units.keys(), anim._power_units.keys(), anim.heat_working.keys()])
	anim.free()
	world.free()


func _make_group(part: ModelLibrary.AnimPart, units: Array, bases: Array, mesh: Mesh = null) -> Anim.Group:
	var g := Anim.Group.new()
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_custom_data = true
	mm.mesh = part.mesh if part != null else mesh
	mm.instance_count = units.size()
	g.mm = mm
	g.part = part
	for i in units.size():
		var u := int(units[i])
		var b: Transform3D = bases[i]
		mm.set_instance_transform(i, b)
		g.keys.append(u)
		g.units.append(u)
		g.bases.append(b)
		g.stateful.append(Anim.STATE_REPORTED)
		g.customs.append(Color(b.origin.x, b.origin.z, 0.0, 1.0))
	return g


func _part_of(model_name: String, kind: String) -> ModelLibrary.AnimPart:
	for p: ModelLibrary.AnimPart in ModelLibrary.parts_for(model_name):
		if p.kind == kind:
			return p
	return null


func _test_anim_state_and_buffer_pack() -> void:
	var holder := Node3D.new()
	root.add_child(holder)
	var anim := Anim.new()
	holder.add_child(anim)

	var drill_part := _part_of("electric-mining-drill", "spin_drill")
	_check(drill_part != null, "electric-mining-drill has spin_drill part")
	if drill_part == null:
		holder.queue_free()
		return

	# 1. Buffer packing with 16-float stride (place_into_buffer) + upright basis write.
	var upright_part := ModelLibrary.AnimPart.new()
	upright_part.kind = "spin_drill"
	upright_part.model = "electric-mining-drill"
	upright_part.upright = true
	upright_part.rate = -0.9
	upright_part.motion = Anim.MOTION_SPIN
	var b0 := Transform3D(Basis.IDENTITY, Vector3(3.5, 0.0, 7.5))
	var b1 := Transform3D(Basis.IDENTITY, Vector3(8.5, 0.0, 12.5))
	var g_buf := _make_group(upright_part, [101, 102], [b0, b1], drill_part.mesh)
	var working := {101: 1, 102: 0}
	var raw_buf := PackedFloat32Array()
	raw_buf.resize(2 * 16)
	var packed: PackedFloat32Array = Anim.place_into_buffer(g_buf, anim, working, raw_buf, 16, 12)
	_check(packed.size() == 32, "place_into_buffer keeps 16-float stride (size=%d)" % packed.size())
	_check(is_equal_approx(packed[3], 3.5) and is_equal_approx(packed[11], 7.5)
		and is_equal_approx(packed[19], 8.5) and is_equal_approx(packed[27], 12.5),
		"place_into_buffer writes upright origins into transform slots")
	var c0: Color = g_buf.customs[0]
	var c1: Color = g_buf.customs[1]
	_check(is_equal_approx(packed[12], c0.r) and is_equal_approx(packed[13], c0.g)
		and is_equal_approx(packed[14], c0.b) and is_equal_approx(packed[15], c0.a)
		and is_equal_approx(packed[28], c1.r) and is_equal_approx(packed[31], c1.a),
		"place_into_buffer packs 4 custom floats matching Group.customs")
	_check(c0.a > 0.99 and is_zero_approx(c1.a), "working unit 101 glows=1, idle unit 102 glows=0")

	# 2. Direct MultiMesh custom-data packing + state stepping + epoch migration.
	var real_gpu := DisplayServer.get_name() != "headless"
	var g_mm := _make_group(drill_part, [201, 202], [b0, b1])
	Anim.place(g_mm, anim, {201: 1, 202: 0})
	var mm_c0: Color = g_mm.mm.get_instance_custom_data(0) if real_gpu else g_mm.customs[0]
	_check(mm_c0.is_equal_approx(g_mm.customs[0]) and mm_c0.a > 0.99,
		"Anim.place writes custom data via AnimNative")

	# Advance 1.0 s, toggle 201 off, verify speed eases and dist increases.
	anim._process(1.0)
	anim._write(g_mm, 0, {201: 0, 202: 0})
	var after_off: Color = g_mm.mm.get_instance_custom_data(0) if real_gpu else g_mm.customs[0]
	var flags_off := floori(-after_off.b - 1.0)
	_check((flags_off & 1) == 0 and after_off.g > 0.0,
		"state toggle off clears ON flag and preserves accumulated loop phase (g=%.4f)" % after_off.g)

	# Epoch migration check.
	anim.set_time(Anim.EPOCH + 0.5, true)
	Anim.place(g_mm, anim, {201: 0, 202: 0})
	var mig_c: Color = g_mm.mm.get_instance_custom_data(0) if real_gpu else g_mm.customs[0]
	var parity := floori((-mig_c.b - 1.0) / 2.0) % 2
	_check(parity == 1 and g_mm.epoch == 1, "epoch migration updates odd-clock parity bit")

	# 3. Lit signals & lightning strike.
	var lit_part := ModelLibrary.AnimPart.new()
	lit_part.kind = "lit_green"
	lit_part.lit = true
	lit_part.motion = Anim.MOTION_LIT
	var g_lit := _make_group(lit_part, [301, 302], [b0, b1], drill_part.mesh)
	Anim.place(g_lit, anim, {301: 1, 302: 3})
	var lf0 := floori(-g_lit.customs[0].b - 1.0)
	var lf1 := floori(-g_lit.customs[1].b - 1.0)
	_check((lf0 & 1) == 1 and (lf1 & 1) == 0, "lit_green lights on state=1, dark on state=3")

	# 4. Gates & wounds batch stepping.
	var gate_part := ModelLibrary.AnimPart.new()
	gate_part.kind = "gate_door"
	gate_part.rate = Anim.GATE_SPEED
	gate_part.phase = 1.0
	gate_part.motion = Anim.MOTION_LINEAR
	var g_gate := _make_group(gate_part, [401], [Transform3D(Basis.IDENTITY, Vector3(10.0, 0.0, 10.0))], drill_part.mesh)
	Anim.place(g_gate, anim, {})
	anim.character_at = Vector2(10.5, 10.0)
	anim._gates(g_gate, Vector2(999.0, 999.0), 1.0 / 60.0)
	var gl: Array = anim._linear(anim._state(401), gate_part, false, false)
	_check(bool(gl[2]) == true, "anim._gates opens gate when character is within GATE_REACH")
	anim.set_unit_wounds(401, 0.5, 2)
	_check(anim._wounds.has(401) and float(anim._wounds[401]) < -4.0, "set_unit_wounds records packed negative wound value")

	holder.queue_free()


## Loops a part has gone and its speed, by its custom data `c` at the clock's `now`: factorio_material.gdshaderinc's
## anim_flags(), anim_factor() and anim_loops() written out (headless has no GPU to ask).
func _shader_loops(c: Color, rate: float, now: float) -> Vector2:
	var code := -c.b - 1.0
	var flags := floorf(code)
	var s0 := (code - flags) * (16.0 if flags >= 16.0 else 1.0)
	var factor := floorf(flags / 16.0) / 16.0 if flags >= 16.0 else 1.0
	var on := fmod(flags, 2.0) > 0.5
	var goal := factor if on else 0.0
	var tau := 0.35 if on else 0.9
	var dt := maxf(now - c.r, 0.0)
	var e := exp(-dt / tau)
	return Vector2(c.g + rate * (goal * dt + (s0 - goal) * tau * (1.0 - e)), goal + (s0 - goal) * e)


## A machine's own speed (`mst`): twice the speed goes twice as far, a change moves nothing at once, the shader's sum is
## the library's, and a machine at 1.0x has the custom data it always had.
func _test_machine_speed() -> void:
	var holder := Node3D.new()
	root.add_child(holder)
	var anim := Anim.new()
	holder.add_child(anim)
	var nat: RefCounted = anim._ensure_native()
	var part := ModelLibrary.AnimPart.new()
	part.kind = "spin_drill"
	part.model = "electric-mining-drill"
	part.rate = 0.45
	part.motion = Anim.MOTION_SPIN
	var g := _make_group(part, [501, 502], [Transform3D(), Transform3D()], BoxMesh.new())
	var working := {501: 1, 502: 1}
	anim.set_speed(502, 32)
	Anim.place(g, anim, working)
	_check(-g.customs[0].b - 1.0 < 16.0 and -g.customs[1].b - 1.0 >= 16.0 * 32.0,
		"a machine at 1.0x has no factor, one at 2x has 32: %s" % [g.customs])
	anim.set_time(60.0, false)
	var one: float = nat.anim_dist_at(501, anim._time)
	var two: float = nat.anim_dist_at(502, anim._time)
	_check(one > 59.0 and absf(two / one - 2.0) < 0.001, "at 2x a part goes twice as far: %.3f and %.3f" % [one, two])

	# Faster, slower, stopped: each write goes on from where the part was, by the library and by the shader.
	var worst_jump := 0.0
	var worst_shader := 0.0
	for step: Array in [[8, 1], [16, 1], [16, 0], [255, 1], [255, 0], [255, 1], [16, 1]]:
		var before: float = nat.anim_dist_at(502, anim._time)
		var drawn := _shader_loops(g.customs[1], part.rate, anim._time)
		anim.set_speed(502, int(step[0]))
		working[502] = int(step[1])
		anim._write(g, 1, working)
		var after: float = nat.anim_dist_at(502, anim._time)
		var now := _shader_loops(g.customs[1], part.rate, anim._time)
		worst_jump = maxf(worst_jump, maxf(absf(after - before), absf(wrapf(now.x - drawn.x, -0.5, 0.5))))
		_check(absf(now.y - drawn.y) < 0.03, "its speed goes on too at %s: %.3f after %.3f" % [step, now.y, drawn.y])
		for k in 5:
			anim.set_time(anim._time + 0.13, false)
			var lib: float = nat.anim_dist_at(502, anim._time)
			var gpu := _shader_loops(g.customs[1], part.rate, anim._time)
			worst_shader = maxf(worst_shader, absf(wrapf(gpu.x - part.rate * lib, -0.5, 0.5)))
	_check(worst_jump < 0.01, "no jump as the speed changes: %.4f loops" % worst_jump)
	_check(worst_shader < 0.01, "the shader's sum is the library's: %.4f loops apart" % worst_shader)
	for on in [0, 1]:
		anim.set_time(anim._time + 20.0, false)
		working[502] = on
		anim._write(g, 1, working)
	_check(-g.customs[1].b - 1.0 < 16.0, "back at 1.0x from rest the custom data is as it always was: %s" % g.customs[1])

	# A part that always moves keeps its own speed.
	var always := ModelLibrary.AnimPart.new()
	always.kind = "tail_fish"
	always.model = "fish"
	always.rate = 1.0
	var ga := _make_group(always, [503], [Transform3D()], BoxMesh.new())
	ga.kind = Anim.KIND_TIMED
	anim.set_speed(503, 32)
	Anim.place(ga, anim, {})
	_check(-ga.customs[0].b - 1.0 < 16.0, "an always-moving part has no factor: %s" % ga.customs[0])

	# Godot's OpenGL renderer has no room for it in an instance's data (half floats): the model's own speed there.
	var half := Anim.half_data
	Anim.half_data = true
	anim.set_speed(501, 32)
	anim._write(g, 0, working)
	_check(-g.customs[0].b - 1.0 < 16.0, "with OpenGL a machine keeps its models' speed: %s" % g.customs[0])
	Anim.half_data = half
	holder.queue_free()


## Worms told of by `mst`: raised while their own number says so, whoever is near; not told, by the character's distance.
func _test_worms_told() -> void:
	var holder := Node3D.new()
	root.add_child(holder)
	var anim := Anim.new()
	holder.add_child(anim)
	var nat: RefCounted = anim._ensure_native()
	if not nat.has_method(&"anim_worm_states"):
		_check(false, "the native library can be told which worms are raised")
		holder.queue_free()
		return
	var keys := [601, 602, 603, 604]
	var bases := [Transform3D(), Transform3D(), Transform3D(), Transform3D()]
	var pose := func(states: Dictionary, focus: Vector2, seconds: float) -> Array:
		var customs := PackedColorArray()
		customs.resize(4)
		nat.anim_worm_states(states)
		for i in int(seconds * 60.0):
			customs = nat.anim_step_worms(keys, PackedInt64Array(keys), bases, [], customs, null, focus, 25.0, 33.0, -1.0,
				1.0 / 60.0, true, {}, {})
		return [customs[0].a, customs[1].a, customs[2].a, customs[3].a]
	var told := {601: 12, 602: 1, 603: 255}
	var far: Array = pose.call(told, Vector2(100.0, 0.0), 2.0)
	_check(far == [1.0, 0.0, 0.0, 0.0], "told: one with an enemy near is up, the character far off: %s" % [far])
	var near: Array = pose.call(told, Vector2(10.0, 0.0), 2.0)
	_check(near == [1.0, 0.0, 1.0, 1.0], "one told it has none near stays down, those not told go by the character: %s" % [near])
	var old: Array = pose.call({}, Vector2(10.0, 0.0), 2.0)
	_check(old == [1.0, 1.0, 1.0, 1.0], "told nothing (--worm-rise=old): all by the character: %s" % [old])
	holder.queue_free()


func _test_anim_sweep_and_old_switch() -> void:
	var holder := Node3D.new()
	root.add_child(holder)
	var anim := Anim.new()
	holder.add_child(anim)
	var fake_world := Node.new()
	var ents := {}
	for k in range(1, 2001):
		ents[k] = true
		anim._state(k)
	fake_world.set_script(null)
	# Use a minimal world-like object with `entities` dict.
	var wscript := GDScript.new()
	wscript.source_code = "extends Node\nvar entities := {}\nvar working := {}\n"
	wscript.reload()
	var w: Node = wscript.new()
	w.entities = ents
	holder.add_child(w)
	anim.world = w
	fake_world.free()

	for k in range(1, 2001, 2):
		ents.erase(k)
	anim._sweep_at = 0
	anim._sweep_stage = 0
	var iters := 0
	while anim.sweep_some(100) and iters < 500:
		iters += 1
	_check(anim._states.size() == 1000 and anim._state_keys.size() == 1000,
		"sliced sweep_some forgets 1000 missing states and keeps 1000 (%d/%d in %d slices)" % [
			anim._states.size(), anim._state_keys.size(), iters])

	# --anim-sweep=old path (_cleanup_all)
	for k in range(2, 2001, 4):
		ents.erase(k)
	anim._cleanup_all()
	_check(anim._states.size() == 500 and anim._state_keys.size() == 500,
		"--anim-sweep=old _cleanup_all forgets remaining 500 missing states (%d)" % anim._states.size())

	holder.queue_free()


func _test_turrets_aim_and_batch() -> void:
	var holder := Node3D.new()
	root.add_child(holder)
	var turrets := Turrets.new()
	holder.add_child(turrets)
	var head := _part_of("laser-turret", "turret_head")
	_check(head != null, "laser-turret head part present")
	if head == null:
		holder.queue_free()
		return

	var bases := [
		Transform3D(Basis.IDENTITY, Vector3(10.0, 0.0, 10.0)),
		Transform3D(Basis.IDENTITY, Vector3(20.0, 0.0, 10.0)),
		Transform3D(Basis.IDENTITY, Vector3(30.0, 0.0, 10.0)),
	]
	var g := _make_group(head, [501, 502, 0], bases)
	g.kind = Anim.KIND_TURRET
	turrets.handle_states({"t": "ts", "l": [
		[501, 250, 2, 0, 20 * 256, 10 * 256],
		[502, 500, 0, 0, 20 * 256, 20 * 256],
	]})

	var dt := 1.0 / 60.0
	for _i in 20:
		turrets._process(dt)
		turrets.step_group(g, dt)

	var st1 := turrets.state_of(501)
	var st2 := turrets.state_of(502)
	_check(st1 != null and is_equal_approx(st1.fold, 1.0) and st1.fired >= 1,
		"batch step_group raises turret 501 and fires (%s, fired=%d)" % [st1.fold if st1 else -1.0, st1.fired if st1 else -1])
	_check(st1.forward.distance_to(Vector3.RIGHT) < 0.08,
		"turret 501 aims east (%s)" % st1.forward)
	_check(st2 != null and absf(st2.yaw - 0.5) < 0.05,
		"turret 502 aims south (yaw=%.3f)" % (st2.yaw if st2 else -1.0))

	var real_gpu := DisplayServer.get_name() != "headless"
	var xf_ok: bool = (not real_gpu) or (g.mm.get_instance_transform(0).is_equal_approx(g.drawn[0])
		and g.mm.get_instance_transform(2).is_equal_approx(g.drawn[2]))
	_check(xf_ok and not (g.drawn[0] as Transform3D).is_equal_approx(bases[0])
		and not (g.drawn[2] as Transform3D).is_equal_approx(Transform3D()),
		"batch step_group packs Group.drawn and MultiMesh transforms")

	holder.queue_free()


func _load_placeholder_parts(model_name: String) -> Array:
	var path := "res://assets/models/packs/placeholders/%s.glb" % model_name
	var ld := ModelLibrary.Load.new()
	ld.path = path
	ld.pbr = ModelLibrary.ModelPacks.pbr(path)
	ld.run()
	if not ld.ok:
		return []
	var parts: Array = []
	ModelLibrary._commit_load(ld, parts)
	for p: ModelLibrary.AnimPart in parts:
		p.model = model_name
	return parts


func _first_baked_part(parts: Array) -> ModelLibrary.AnimPart:
	for p: ModelLibrary.AnimPart in parts:
		if p.kind == "baked":
			return p
	return null


func _test_placeholders_baked_models() -> void:
	var gt_part := _first_baked_part(_load_placeholder_parts("gun-turret"))
	_check(gt_part != null, "placeholders/gun-turret loads as kind == baked")
	if gt_part != null:
		_check(gt_part.bake.has("action_clip") and gt_part.bake["action_clip"] is Vector3,
			"placeholders/gun-turret exposes action_clip")
		_check(int(gt_part.bake.get("fixed_joints", 0)) != 0,
			"placeholders/gun-turret sets non-zero fixed_joints")
		_check(gt_part.bake.has("action_anchor") and gt_part.bake["action_anchor"] is Vector3,
			"placeholders/gun-turret caches action_anchor")

	var gate_part := _first_baked_part(_load_placeholder_parts("gate"))
	_check(gate_part != null, "placeholders/gate loads as kind == baked")
	if gate_part != null:
		var gate_group := _make_group(gate_part, [701], [Transform3D.IDENTITY])
		_check(Anim.kind_of(gate_group) == Anim.KIND_GATE,
			"placeholders/gate resolves to Anim.KIND_GATE")

	var split_part := _first_baked_part(_load_placeholder_parts("splitter"))
	_check(split_part != null, "placeholders/splitter loads as kind == baked")

	var bmd_part := _first_baked_part(_load_placeholder_parts("burner-mining-drill"))
	_check(bmd_part != null, "placeholders/burner-mining-drill loads as kind == baked")
	if bmd_part != null:
		var dd: Variant = bmd_part.bake.get("drill_down", PackedFloat32Array())
		_check(dd is PackedFloat32Array and not (dd as PackedFloat32Array).is_empty(),
			"placeholders/burner-mining-drill produces non-empty drill_down_frames")


func _test_turret_mask() -> void:
	var mask := ImageTexture.create_from_image(Image.create_empty(4, 4, false, Image.FORMAT_L8))
	for surface: String in ["Gun_Turret", "Belt", "Muzzle_Flash"]:
		var mat := ShaderMaterial.new()
		mat.shader = ModelLibrary.FactorioShader
		mat.resource_name = surface
		var mesh := BoxMesh.new()
		mesh.material = mat
		ModelLibrary._turret_surfaces(mesh, null)
		_check(not mat.get_shader_parameter("use_turret_mask"), surface + " keeps unmasked pack fallback")
		ModelLibrary._turret_surfaces(mesh, mask)
		_check(mat.get_shader_parameter("use_turret_mask") == true, surface + " skips inferred paint")
		var expected: Texture2D = mask if surface == "Gun_Turret" else null
		_check(mat.get_shader_parameter("turret_mask") == expected, surface + " uses its own UV layout")


func _test_action_clip() -> void:
	var node := Turrets.new()
	root.add_child(node)
	var part := ModelLibrary.AnimPart.new()
	part.kind = "baked"
	part.model = "gun-turret"
	part.mesh = BoxMesh.new()
	part.bake = {"action_clip": Vector3(1.0, 1.1, 1.666667), "frames": 101, "tex": null}
	var group := _make_group(part, [801, 0], [Transform3D.IDENTITY, Transform3D.IDENTITY])
	# World groups start with x, z and direction. A zero-filled synthetic group
	# can hide a missing conversion to the shader's timed-instance layout.
	group.customs[0] = Color(18, -7, 3, 1)
	var anim := Anim.new()
	root.add_child(anim)
	var buf := PackedFloat32Array()
	buf.resize(32)
	buf = Anim.place_into_buffer(group, anim, {}, buf, 16, 12)
	_check(buf[14] == -1.0 and buf[13] == 0.0 and buf[30] == -1.0,
		"first world draw uses baked frame zero on both instances")
	_check(Anim.kind_of(group) == Anim.KIND_TURRET and part.motion == Anim.MOTION_BAKED_LINEAR,
		"single clip uses explicit frames")
	var lift_seen := false
	var skin_enabled := true
	var loops := 0
	var previous := 0.0
	var peak := 0.0
	var dt := 1.0 / 60.0
	for frame in 65:
		if frame in [0, 20, 26, 32]:
			node.handle_states({"t": "ts", "l": [[801, 125, 1, 0, 256, -256]]})
		node._process(dt)
		node.step_group(group, dt)
		if group.clip_colors.size() != 2:
			_check(false, "missing clip state")
			break
		var phase: float = group.clip_colors[0].g
		skin_enabled = skin_enabled and group.clip_colors[0].b < -0.5 and group.clip_colors[1].b < -0.5
		lift_seen = lift_seen or (phase > 0.05 and phase < 0.55)
		if phase > 0.601 and (previous <= 0.601 or phase < previous - 0.005):
			loops += 1
		peak = maxf(phase, peak)
		previous = phase
	_check(group.clip_colors.size() == 2 and absf(group.clip_colors[0].r) > 0.5 and
		(group.drawn[0].basis * Basis(Vector3.UP, -group.clip_colors[0].r)).is_equal_approx(Basis.IDENTITY),
		"supports cancel the head turn and keep the base orientation")
	var skin := preload("res://scripts/world/model_skin.gd")
	_check(skin._fixed_joints(PackedStringArray(["Lift", "Rotation_Plate", "Child", "Leg", "End"]),
		PackedInt32Array([-1, 0, 1, 0, 2])) == 9, "only the turntable subtree follows yaw")
	_check(skin_enabled and lift_seen, "world instances stay skinned through deployment and looping")
	_check(loops == 4 and peak > 0.63 and peak <= 0.661, "isolated and consecutive action cycles (%d, %.3f)" % [loops, peak])
	_check(is_equal_approx(previous, 0.6), "holds ready pose between actions")
	for frame in 240:
		node._process(dt)
		node.step_group(group, dt)
	_check(group.clip_colors.size() == 2 and is_zero_approx(group.clip_colors[0].g)
		and is_zero_approx(group.clip_colors[1].g), "both instances idle after the clip")
	anim.queue_free()
	node.queue_free()


func _test_collectors_bezier_and_pack() -> void:
	var holder := Node3D.new()
	root.add_child(holder)
	var col := Collectors.new()
	holder.add_child(col)

	var parts := {}
	for p: ModelLibrary.AnimPart in ModelLibrary.parts_for("asteroid-collector"):
		parts[p.kind] = p
	_check(parts.has("reach_collector_head") and parts.has("reach_collector_link_a"),
		"asteroid-collector parts available")
	if not parts.has("reach_collector_head"):
		holder.queue_free()
		return

	var base := Transform3D(Basis.IDENTITY, Vector3(12.0, 0.0, 20.0))
	var head_part: ModelLibrary.AnimPart = parts["reach_collector_head"]
	var link_a: ModelLibrary.AnimPart = parts["reach_collector_link_a"]
	var g_head := _make_group(head_part, [601], [base])
	var g_link := _make_group(link_a, [601], [base])
	var dt := 1.0 / 60.0
	# Register collector and create its arms on frame 0 before sending caught chunk `g`.
	col.handle({"t": "acol", "l": [[601, 2, 250, 1, []]]})
	col.step_group(g_head, dt)
	col.handle({"t": "acol", "g": [[601, "metallic-asteroid-chunk", 9 * 256, 13 * 256]]})
	for _i in 12:
		await process_frame
		col._process(dt)
		col.step_group(g_head, dt)
		col.step_group(g_link, dt)

	var head_pos := col.head_of(601, 0)
	var real_gpu := DisplayServer.get_name() != "headless"
	_check(col.arm_state(601, 0)[0] == "reach" and head_pos.distance_to(base * Collectors.HEAD_REST) > 0.5,
		"collector arm 0 reaches towards caught chunk (%s)" % head_pos)
	_check((not real_gpu or g_head.mm.get_instance_transform(0).is_equal_approx(g_head.drawn[0]))
		and not (g_head.drawn[0] as Transform3D).is_equal_approx(base),
		"collector step_group packs moved head transform")
	_check((not real_gpu or not g_link.mm.get_instance_transform(0).is_equal_approx(base))
		and not (g_link.drawn[0] as Transform3D).is_equal_approx(base),
		"collector step_group packs stretched Bezier link transform")

	# (Every part against the script's own sums, --collector-cache on and off: collector_arms_native_test.gd.)

	holder.queue_free()


func _test_vehicle_cleats_and_spider_ik() -> void:
	var holder := Node3D.new()
	root.add_child(holder)
	var protos := ProtoDB.new()
	protos.add_entities([
		[9, "tank", "car", -0.9, -1.3, 0.9, 1.3, 1, 1, 1, 2, 3],
		[10, "spidertron", "spider-vehicle", -1.5, -1.5, 1.5, 1.5, 1, 1, 1, 2, 3],
	])
	var movers := Movers.new()
	movers.protos = protos
	holder.add_child(movers)
	var vanim: VehicleAnim = movers.vehicles

	# 1. Tank cleats MultiMesh buffer packing + --vehicle-anim=old switch.
	VehicleAnim.enhanced = true
	var tank_node := movers._make_node(protos.entity(9))
	holder.add_child(tank_node)
	vanim.attach(801, tank_node, "tank")
	var tr: VehicleAnim.Rig = vanim._rigs.get(801)
	_check(tr != null and tr.track_l_mm != null and tr.track_r_mm != null, "tank cleats attached")
	if tr != null and tr.track_l_mm != null:
		var mm := tr.track_l_mm.multimesh
		var buf_before := RenderingServer.multimesh_get_buffer(mm.get_rid())
		var orig_before := Vector3(buf_before[3], buf_before[7], buf_before[11]) if buf_before.size() >= 12 else Vector3.INF
		VehicleAnim.update_track_mm(tr.track_l_mm, tr.track_l_x, 0.5)
		var buf_after := RenderingServer.multimesh_get_buffer(mm.get_rid())
		var orig_after := Vector3(buf_after[3], buf_after[7], buf_after[11]) if buf_after.size() >= 12 else Vector3.ZERO
		_check(buf_after.size() == VehicleAnim.TANK_CLEATS * 12 and not orig_before.is_equal_approx(orig_after)
			and orig_after.is_equal_approx(tr.track_l_mm.get_meta("cleat0_origin")),
			"AnimNative track_pack_mm updates MultiMesh buffer transforms and cleat0_origin")

	VehicleAnim.enhanced = false
	var old_tank_node := movers._make_node(protos.entity(9))
	holder.add_child(old_tank_node)
	vanim.attach(802, old_tank_node, "tank")
	var old_tr: VehicleAnim.Rig = vanim._rigs.get(802)
	_check(old_tr != null and old_tr.track_l_mm == null, "--vehicle-anim=old skips cleat MultiMesh")
	VehicleAnim.enhanced = true

	# 2. Spidertron leg stepping & knee IK.
	var sp_node := movers._make_node(protos.entity(10))
	holder.add_child(sp_node)
	vanim.attach(803, sp_node, "spidertron")
	var sp_rig: VehicleAnim.Rig = vanim._rigs.get(803)
	_check(sp_rig != null and sp_rig.legs.size() == 8 and sp_rig.native_spider_id >= 0,
		"spidertron rigged with 8 native IK legs (id=%d)" % (sp_rig.native_spider_id if sp_rig else -1))
	if sp_rig != null and not sp_rig.legs.is_empty():
		var upper0 := sp_rig.legs[0].upper.transform
		sp_node.position = Vector3(3.0, 0.0, 0.0)
		for _i in 15:
			vanim._animate(0.05)
		var stepped := false
		for leg in sp_rig.legs:
			if leg.foot.x > 0.5:
				stepped = true
				break
		_check(stepped and not upper0.is_equal_approx(sp_rig.legs[0].upper.transform),
			"spidertron native stepping & IK moves feet and updates leg transforms")

	holder.queue_free()


func _run_benchmarks() -> void:
	# Bench 1: 4,096 timed entities anim_place_group 16-float buffer packing.
	var holder := Node3D.new()
	root.add_child(holder)
	var anim := Anim.new()
	holder.add_child(anim)
	var drill_part := _part_of("electric-mining-drill", "spin_drill")
	if drill_part != null:
		var n := 4096
		var units := []
		var bases := []
		var working := {}
		units.resize(n)
		bases.resize(n)
		for i in n:
			units[i] = 10000 + i
			bases[i] = Transform3D(Basis.IDENTITY, Vector3(float(i % 64), 0.0, float(i / 64)))
			working[10000 + i] = i % 2
		var g := _make_group(drill_part, units, bases)
		var buf := PackedFloat32Array()
		buf.resize(n * 16)
		# Warm once so states exist.
		Anim.place_into_buffer(g, anim, working, buf, 16, 12)
		var reps := 20
		var t0 := Time.get_ticks_usec()
		for _r in reps:
			Anim.place_into_buffer(g, anim, working, buf, 16, 12)
		var avg_us := float(Time.get_ticks_usec() - t0) / float(reps)
		print("BENCH AnimNative place_into_buffer (4096 timed, 16-float stride): %.2f ms" % (avg_us / 1000.0))
		_check(avg_us < 10000.0, "4096 timed buffer pack under 10 ms (%.2f ms)" % (avg_us / 1000.0))

	# Bench 2: 256 turrets batch step_group.
	var turrets := Turrets.new()
	holder.add_child(turrets)
	var head := _part_of("laser-turret", "turret_head")
	if head != null:
		var tn := 256
		var tunits := []
		var tbases := []
		var ts_list := []
		tunits.resize(tn)
		tbases.resize(tn)
		for i in tn:
			var u := 20000 + i
			tunits[i] = u
			tbases[i] = Transform3D(Basis.IDENTITY, Vector3(float(i % 16) * 2.0, 0.0, float(i / 16) * 2.0))
			ts_list.append([u, (i * 37) % 1000, 0, 0, 100 * 256, 100 * 256])
		var tg := _make_group(head, tunits, tbases)
		tg.kind = Anim.KIND_TURRET
		turrets.handle_states({"t": "ts", "l": ts_list})
		turrets.step_group(tg, 1.0 / 60.0)
		var treps := 60
		var t1 := Time.get_ticks_usec()
		for _r in treps:
			turrets._clock += 1.0 / 60.0
			turrets.step_group(tg, 1.0 / 60.0)
		var t_avg_us := float(Time.get_ticks_usec() - t1) / float(treps)
		print("BENCH AnimNative turrets_step_group (256 turning turrets): %.3f ms" % (t_avg_us / 1000.0))
		_check(t_avg_us < 2000.0, "256 turrets batch step under 2 ms (%.3f ms)" % (t_avg_us / 1000.0))

	# Bench 3: 64 collectors × 27 parts Bezier kinematics & pack.
	var col := Collectors.new()
	holder.add_child(col)
	var col_parts: Array = []
	for p: ModelLibrary.AnimPart in ModelLibrary.parts_for("asteroid-collector"):
		if p.kind.begins_with(Anim.COLLECTOR_PREFIX):
			col_parts.append(p)
	if not col_parts.is_empty():
		var cn := 64
		var cunits := []
		var cbases := []
		var clist := []
		cunits.resize(cn)
		cbases.resize(cn)
		for i in cn:
			var u := 30000 + i
			cunits[i] = u
			cbases[i] = Transform3D(Basis.IDENTITY, Vector3(float(i % 8) * 10.0, 0.0, float(i / 8) * 10.0))
			clist.append([u, 1, 250, 1, []])
		col.handle({"t": "acol", "l": clist})
		var cgroups := []
		for p: ModelLibrary.AnimPart in col_parts:
			var cg := _make_group(p, cunits, cbases)
			cg.kind = Anim.KIND_COLLECTOR
			cgroups.append(cg)
		for cg in cgroups:
			col.step_group(cg, 1.0 / 60.0)
		var creps := 30
		var t2 := Time.get_ticks_usec()
		for _r in creps:
			col._process(1.0 / 60.0)
			col.step_groups(cgroups, 1.0 / 60.0)
		var c_avg_us := float(Time.get_ticks_usec() - t2) / float(creps)
		print("BENCH CollectorArmsNative step_groups (64 collectors x %d parts): %.3f ms" % [col_parts.size(), c_avg_us / 1000.0])
		_check(c_avg_us < 1000.0, "64 collectors x 27 parts under 1 ms (%.3f ms)" % (c_avg_us / 1000.0))

	# Bench 4: 50 tank track packs + 20 spidertrons (160 legs) IK.
	var protos := ProtoDB.new()
	protos.add_entities([
		[9, "tank", "car", -0.9, -1.3, 0.9, 1.3, 1, 1, 1, 2, 3],
		[10, "spidertron", "spider-vehicle", -1.5, -1.5, 1.5, 1.5, 1, 1, 1, 2, 3],
	])
	var movers := Movers.new()
	movers.protos = protos
	holder.add_child(movers)
	var vanim: VehicleAnim = movers.vehicles
	var tread_l := _part_of("tank", "tread_l")
	if tread_l != null:
		var tmm := VehicleAnim.build_track_mm(tread_l)
		holder.add_child(tmm)
		var t3 := Time.get_ticks_usec()
		for i in 100:
			VehicleAnim.update_track_mm(tmm, -0.66, float(i) * 0.05)
		var track_us := float(Time.get_ticks_usec() - t3) / 100.0
		print("BENCH AnimNative track_pack_mm (32 cleats): %.1f us" % track_us)
		_check(track_us < 200.0, "track_pack_mm under 200 us (%.1f us)" % track_us)

	var sp_rigs := []
	for i in 20:
		var sn := movers._make_node(protos.entity(10))
		sn.position = Vector3(float(i) * 5.0, 0.0, 0.0)
		holder.add_child(sn)
		vanim.attach(40000 + i, sn, "spidertron")
		sp_rigs.append(sn)
	vanim._animate(1.0 / 60.0)
	var vreps := 60
	var t4 := Time.get_ticks_usec()
	for _r in vreps:
		for sn in sp_rigs:
			(sn as Node3D).position.x += 0.05
		vanim._animate(1.0 / 60.0)
	var sp_avg_us := float(Time.get_ticks_usec() - t4) / float(vreps)
	print("BENCH AnimNative spider_step_and_ik (20 spidertrons / 160 legs): %.3f ms" % (sp_avg_us / 1000.0))
	_check(sp_avg_us < 3000.0, "20 spidertrons IK under 3 ms (%.3f ms)" % (sp_avg_us / 1000.0))

	holder.queue_free()
