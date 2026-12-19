extends SceneTree
## Verifies ported Megabase Lights & Shadows optimizations and fallback switches:
## 1. CLI switches registered & default on, `=off` restores legacy behavior.
## 2. Movers locomotive SpotLight3D pool (cap 4 nearest, `--loco-light-pool=off`).
## 3. Turrets OmniLight3D flash & flame landing pool (cap 6 nearest firing, `--turret-light-pool=off`).
## 4. World/SunShadows `ortho_stand_ins` keeps `ChunkView.no_stand_ins = false` in orthographic
##    projection (`--ortho-stand-ins=off`), and twilight `sun_step` quantization (`--sun-step-quant=off`).
## 5. ModelLods LOD1+ shadow proxy base (`--shadow-proxy-lod1=off`), tree cluster-hull impostor LOD
##    (`--tree-hull-lod=off`), and shadow_stand_in_leaf early-outs.
## 6. FarChunks 0.75*shadow_distance cull (`--far-shadow-cull=off`).
##
## Run headless:
##   godot --headless --audio-driver Dummy --path client -s res://tests/megabase_lights_shadows_test.gd

const TestEnv := preload("res://tests/test_env.gd")
const Switches := preload("res://scripts/switches.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")
const SunShadows := preload("res://scripts/world/sun_shadows.gd")
const ModelLods := preload("res://scripts/world/model_lods.gd")
const ChunkView := preload("res://scripts/world/chunk_view.gd")

var MoverLayer: Script
var TurretLayer: Script
var FarChunksScript: Script
var WorldMirror: Script

var _fails := 0
var _checks := 0


func _check(ok: bool, what: String) -> void:
	_checks += 1
	if ok:
		print("ok   ", what)
	else:
		_fails += 1
		print("FAIL ", what)


func _initialize() -> void:
	TestEnv.isolate("megabase-lights-shadows-test")
	_run.call_deferred()


func _test_switches() -> void:
	var flags := [
		"--loco-light-pool",
		"--turret-light-pool",
		"--ortho-stand-ins",
		"--sun-step-quant",
		"--shadow-proxy-lod1",
		"--tree-hull-lod",
		"--far-shadow-cull",
	]
	for f: String in flags:
		_check(Switches.is_known(f), "switch %s is registered in Switches.REGISTRY" % f)
		Switches.set_test_args(PackedStringArray([]))
		_check(Switches.on(f), "switch %s defaults to true" % f)
		Switches.set_test_args(PackedStringArray([f + "=off"]))
		_check(not Switches.on(f), "switch %s=off returns false" % f)
	Switches.reset_cache()


func _count_spot_lights(node: Node) -> int:
	var total := 0
	if node is SpotLight3D:
		total += 1
	for child in node.get_children():
		total += _count_spot_lights(child)
	return total


func _count_omni_lights(node: Node) -> int:
	var total := 0
	if node is OmniLight3D:
		total += 1
	for child in node.get_children():
		total += _count_omni_lights(child)
	return total


func _test_movers_loco_pool(holder: Node3D) -> void:
	var layer: Node3D = MoverLayer.new()
	var p := ProtoDB.new()
	p.add_entities([[6, "locomotive", "locomotive", -1.0, -3.0, 1.0, 3.0, 1, 1, 1, 2, 6]])
	layer.protos = p
	layer.loco_light_pool = true
	holder.add_child(layer)

	var list: Array = []
	for i in 20:
		list.append([100 + i, 6, (i * 10) * 256, 0, 0])
	layer.handle({"t": "mv", "k": 1, "l": list})
	layer.set_night(1.0)
	layer._process(1.0 / 60.0)

	var cap: int = MoverLayer.LOCO_LIGHT_POOL_MAX
	var spots := _count_spot_lights(layer)
	var lit_locos := 0
	var near_ok := true
	var far_empty := true
	for i in 20:
		var m = layer._movers[100 + i]
		if not m.headlights.is_empty():
			lit_locos += 1
			if i >= cap:
				near_ok = false
		elif i < cap:
			far_empty = false
	_check(cap == 4 and spots <= cap * 2 and lit_locos == cap and near_ok and far_empty,
		"movers loco pool caps SpotLight3Ds to 4 nearest trains (spots=%d, lit=%d)" % [spots, lit_locos])

	# Move far train #19 right to focus (0, 0) and verify it takes a slot from #3.
	layer.handle({"t": "mv", "k": 2, "l": [[119, 6, 0, 0, 0]]})
	for _step in 12:
		layer._process(1.0 / 60.0)
	var m19 = layer._movers[119]
	var m3 = layer._movers[103]
	_check(m19.headlights.size() == 2 and m3.headlights.is_empty(),
		"movers loco pool reassigns headlights when a far train moves nearest (m19_hl=%d m19_x=%.1f m3_hl=%d m3_x=%.1f)" % [
			m19.headlights.size(), m19.node.position.x, m3.headlights.size(), m3.node.position.x
		])

	# Rollback: --loco-light-pool=off creates unbounded 2 SpotLight3Ds per train.
	var leg_layer: Node3D = MoverLayer.new()
	leg_layer.protos = p
	leg_layer.loco_light_pool = false
	holder.add_child(leg_layer)
	leg_layer.handle({"t": "mv", "k": 1, "l": list})
	leg_layer.set_night(1.0)
	leg_layer._process(1.0 / 60.0)
	var leg_spots := _count_spot_lights(leg_layer)
	_check(leg_spots == 40, "movers --loco-light-pool=off creates unbounded 40 SpotLight3Ds for 20 trains (%d)" % leg_spots)

	layer.reset()
	leg_layer.reset()
	layer.queue_free()
	leg_layer.queue_free()


func _test_turrets_light_pool(holder: Node3D) -> void:
	var layer: Node3D = TurretLayer.new()
	layer.light_pool = true
	holder.add_child(layer)

	var cap: int = TurretLayer.LIGHT_POOL_MAX
	for i in 20:
		var st = layer._state(2000 + i)
		st.cfg = TurretLayer.TURRETS["flamethrower-turret"]
		st.muzzle = Vector3(float(i) * 5.0, 1.0, 0.0)
		st.forward = Vector3.FORWARD
		st.target = st.muzzle + Vector3(0.0, -0.5, -8.0)
		st.target_seen = layer._clock
		st.flame_left = 0.5
		layer._flash(st, Color(1.0, 0.5, 0.0), 3.0)
		layer._light_landing(st)
	layer._process(1.0 / 60.0)

	var omnis := _count_omni_lights(layer)
	var active_turrets := 0
	var nearest_ok := true
	for i in 20:
		var st = layer.state_of(2000 + i)
		var has_l: bool = st.light != null and st.light.visible
		var has_fl: bool = st.flame_light != null and st.flame_light.visible
		if has_l or has_fl:
			active_turrets += 1
			if i >= cap:
				nearest_ok = false
		elif i < cap:
			nearest_ok = false
	_check(cap == 6 and omnis <= cap * 2 and active_turrets == cap and nearest_ok,
		"turrets light pool caps 6 nearest firing turrets (omnis=%d, active=%d)" % [omnis, active_turrets])

	# Move far turret #19 to origin and verify it wins a slot from #5.
	var st19 = layer.state_of(2019)
	st19.muzzle = Vector3(0.5, 1.0, 0.0)
	layer._process(1.0 / 60.0)
	var st5 = layer.state_of(2005)
	_check(st19.light != null and st19.light.visible and st5.light == null,
		"turrets light pool reassigns when a far turret is closer")

	# Rollback: --turret-light-pool=off creates unbounded lights per turret.
	var leg_layer: Node3D = TurretLayer.new()
	leg_layer.light_pool = false
	holder.add_child(leg_layer)
	for i in 20:
		var st = leg_layer._state(3000 + i)
		st.cfg = TurretLayer.TURRETS["flamethrower-turret"]
		st.muzzle = Vector3(float(i) * 5.0, 1.0, 0.0)
		st.forward = Vector3.FORWARD
		st.target = st.muzzle + Vector3(0.0, -0.5, -8.0)
		st.target_seen = leg_layer._clock
		st.flame_left = 0.5
		leg_layer._flash(st, Color(1.0, 0.5, 0.0), 3.0)
		leg_layer._light_landing(st)
	var leg_omnis := _count_omni_lights(leg_layer)
	_check(leg_omnis == 40, "turrets --turret-light-pool=off creates unbounded 40 OmniLight3Ds for 20 flame turrets (%d)" % leg_omnis)

	layer.reset()
	leg_layer.reset()
	layer.queue_free()
	leg_layer.queue_free()


func _test_sun_shadows_and_ortho_stand_ins(holder: Node3D) -> void:
	_check(SunShadows.ortho_stand_ins == true, "SunShadows.ortho_stand_ins defaults to true")

	var was_ortho := SunShadows.ortho_stand_ins
	var was_no_si := ChunkView.no_stand_ins
	var w: Node3D = WorldMirror.new()
	holder.add_child(w)
	var cam := Camera3D.new()
	cam.projection = Camera3D.PROJECTION_ORTHOGONAL
	cam.size = 40.0
	holder.add_child(cam)
	cam.current = true
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-30.0, -30.0, 0.0)
	sun.shadow_enabled = true
	holder.add_child(sun)
	w.sun = sun

	SunShadows.ortho_stand_ins = true
	w._update_shadow_casters()
	var on_no_si := ChunkView.no_stand_ins
	SunShadows.ortho_stand_ins = false
	w._update_shadow_casters()
	var off_no_si := ChunkView.no_stand_ins
	SunShadows.ortho_stand_ins = was_ortho
	ChunkView.no_stand_ins = was_no_si
	_check(not on_no_si and off_no_si,
		"WorldMirror keeps ChunkView.no_stand_ins false in ortho unless --ortho-stand-ins=off (on=%s, off=%s)" % [str(on_no_si), str(off_no_si)])

	var ss := SunShadows.new()
	ss.sun = sun
	ss.twilight = 1.0
	holder.add_child(ss)

	var was_quant := SunShadows.sun_step_quant
	SunShadows.sun_step_quant = true
	ss._apply_sun_step()
	var held_deg := sun.rotation_degrees
	sun.rotation_degrees = held_deg + Vector3(0.1, 0.1, 0.0)
	ss._apply_sun_step()
	_check(sun.rotation_degrees.is_equal_approx(held_deg),
		"SunShadows quantizes small 0.1 deg sun steps during twilight")

	var big_want := held_deg + Vector3(0.8, 0.0, 0.0)
	sun.rotation_degrees = big_want
	ss._apply_sun_step()
	_check(sun.rotation_degrees.is_equal_approx(big_want),
		"SunShadows advances when sun moves past TWILIGHT_SUN_STEP")

	SunShadows.sun_step_quant = false
	var small_want := big_want + Vector3(0.1, 0.0, 0.0)
	sun.rotation_degrees = small_want
	ss._apply_sun_step()
	_check(sun.rotation_degrees.is_equal_approx(small_want),
		"SunShadows --sun-step-quant=off leaves sun smooth every frame")
	SunShadows.sun_step_quant = was_quant

	ss.queue_free()
	cam.queue_free()
	sun.queue_free()
	w.queue_free()


func _make_dense_mesh(segs := 20, rings := 15) -> ArrayMesh:
	var mat := ShaderMaterial.new()
	mat.shader = load("res://shaders/factorio_material.gdshader") as Shader
	var v := PackedVector3Array()
	var n := PackedVector3Array()
	var idx := PackedInt32Array()
	for r in rings + 1:
		var y := float(r) * 0.25
		for s in segs:
			var a := float(s) * TAU / float(segs)
			var d := Vector3(cos(a), 0.0, sin(a))
			v.append(Vector3(d.x * 0.8, y, d.z * 0.8))
			n.append(d)
	for r in rings:
		for s in segs:
			var s1 := (s + 1) % segs
			var a := r * segs + s
			var b := r * segs + s1
			var c := (r + 1) * segs + s1
			var d := (r + 1) * segs + s
			idx.append_array([a, b, c, a, c, d])
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = v
	arr[Mesh.ARRAY_NORMAL] = n
	arr[Mesh.ARRAY_INDEX] = idx
	var m := ArrayMesh.new()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	m.surface_set_material(0, mat)
	m.set_meta(ModelLods.ARRAYS_META, [arr])
	return m


func _make_synthetic_tree() -> ArrayMesh:
	var bark_mat := ShaderMaterial.new()
	bark_mat.resource_name = "bark-synth"
	bark_mat.shader = load("res://shaders/factorio_material.gdshader") as Shader
	var leaf_mat := ShaderMaterial.new()
	leaf_mat.resource_name = "leafcard-synth"
	leaf_mat.shader = ModelLods.LeafShader
	var bv := PackedVector3Array()
	var bn := PackedVector3Array()
	var bi := PackedInt32Array()
	for r in 11:
		var y := float(r) * 0.45
		var rad := lerpf(0.35, 0.08, float(r) / 10.0)
		for s in 12:
			var ang := float(s) * TAU / 12.0
			var dir := Vector3(cos(ang), 0.0, sin(ang))
			bv.append(Vector3(dir.x * rad, y, dir.z * rad))
			bn.append(dir)
	for r in 10:
		for s in 12:
			var s1 := (s + 1) % 12
			var a := r * 12 + s
			var b := r * 12 + s1
			var c := (r + 1) * 12 + s1
			var d := (r + 1) * 12 + s
			bi.append_array([a, b, c, a, c, d])
	var bark_arr := []
	bark_arr.resize(Mesh.ARRAY_MAX)
	bark_arr[Mesh.ARRAY_VERTEX] = bv
	bark_arr[Mesh.ARRAY_NORMAL] = bn
	bark_arr[Mesh.ARRAY_INDEX] = bi

	var lv := PackedVector3Array()
	var ln := PackedVector3Array()
	var luv := PackedVector2Array()
	var luv2 := PackedVector2Array()
	var lcol := PackedColorArray()
	var li := PackedInt32Array()
	for i in 128:
		var layer := float(i / 16)
		var ang := float(i % 16) * TAU / 16.0 + layer * 0.35
		var rad := 0.8 + 1.4 * sin((layer + 0.5) * PI / 8.0)
		var center := Vector3(cos(ang) * rad, 2.2 + layer * 0.42, sin(ang) * rad)
		var right := Vector3(-sin(ang), 0.1, cos(ang)).normalized() * 0.35
		var up := Vector3(0.0, 0.35, 0.0)
		var nrm := (center - Vector3(0.0, 2.5, 0.0)).normalized()
		var base := lv.size()
		lv.append_array([center - right - up, center + right - up, center + right + up, center - right + up])
		ln.append_array([nrm, nrm, nrm, nrm])
		luv.append_array([Vector2(0.0, 0.0), Vector2(1.0, 0.0), Vector2(1.0, 1.0), Vector2(0.0, 1.0)])
		var seed := Vector2(0.0, float((i * 37) % 97 + 1) / 100.0)
		luv2.append_array([seed, seed, seed, seed])
		lcol.append_array([Color(0.3, 0.6, 0.2, 0.9), Color(0.3, 0.6, 0.2, 0.9), Color(0.3, 0.6, 0.2, 0.9), Color(0.3, 0.6, 0.2, 0.9)])
		li.append_array([base, base + 1, base + 2, base, base + 2, base + 3])
	var leaf_arr := []
	leaf_arr.resize(Mesh.ARRAY_MAX)
	leaf_arr[Mesh.ARRAY_VERTEX] = lv
	leaf_arr[Mesh.ARRAY_NORMAL] = ln
	leaf_arr[Mesh.ARRAY_COLOR] = lcol
	leaf_arr[Mesh.ARRAY_TEX_UV] = luv
	leaf_arr[Mesh.ARRAY_TEX_UV2] = luv2
	leaf_arr[Mesh.ARRAY_INDEX] = li

	var mesh := ArrayMesh.new()
	mesh.resource_name = "tree-hull-test"
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, bark_arr)
	mesh.surface_set_material(0, bark_mat)
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, leaf_arr)
	mesh.surface_set_material(1, leaf_mat)
	mesh.set_meta(ModelLods.ARRAYS_META, [bark_arr, leaf_arr])
	return mesh


func _test_model_lods_and_shader() -> void:
	# 1. shadow_proxy_lod1
	var dense := _make_dense_mesh()
	var was_lod1 := ModelLods.shadow_proxy_lod1
	ModelLods.shadow_proxy_lod1 = true
	var j1 := ModelLods._job_for(dense)
	j1.run()
	ModelLods.shadow_proxy_lod1 = false
	var j0 := ModelLods._job_for(dense)
	j0.run()
	ModelLods.shadow_proxy_lod1 = was_lod1
	_check(j1.indices.size() > 0 and j1.indices.size() < j0.indices.size(),
		"shadow proxy base promotes LOD 1+ (%d indices vs LOD0 %d)" % [j1.indices.size(), j0.indices.size()])

	# 2. tree_hull_lod
	var was_hull := ModelLods.tree_hull_lod
	ModelLods.tree_hull_lod = true
	var tree_on := _make_synthetic_tree()
	ModelLods.proxy_for(tree_on)
	var deadline := Time.get_ticks_msec() + 15000
	while ModelLods.busy() and Time.get_ticks_msec() < deadline:
		ModelLods.poll()
		OS.delay_msec(10)
	var lvls_on := ModelLods.levels(tree_on)
	var hull_solid_ok := false
	if lvls_on.size() == 4:
		var m_far: ArrayMesh = lvls_on[3][0]
		var far_arr: Array = m_far.surface_get_arrays(1)
		var far_uv: PackedVector2Array = far_arr[Mesh.ARRAY_TEX_UV]
		var far_tris: int = (far_arr[Mesh.ARRAY_INDEX] as PackedInt32Array).size() / 3
		hull_solid_ok = far_tris > 0 and far_tris <= 72 and not far_uv.is_empty() and far_uv[0].x < -1.5
	_check(hull_solid_ok, "tree_hull_lod builds coarsest tree view LOD from solid lit crown_hull")

	ModelLods.tree_hull_lod = false
	var tree_off := _make_synthetic_tree()
	ModelLods.proxy_for(tree_off)
	deadline = Time.get_ticks_msec() + 15000
	while ModelLods.busy() and Time.get_ticks_msec() < deadline:
		ModelLods.poll()
		OS.delay_msec(10)
	var lvls_off := ModelLods.levels(tree_off)
	var cards_ok := false
	if lvls_off.size() == 4:
		var m_off: ArrayMesh = lvls_off[3][0]
		var off_arr: Array = m_off.surface_get_arrays(1)
		var off_uv: PackedVector2Array = off_arr[Mesh.ARRAY_TEX_UV]
		cards_ok = not off_uv.is_empty() and off_uv[0].x >= -0.5
	_check(cards_ok, "tree_hull_lod=off restores decimated leaf-card coarsest tree tier")
	ModelLods.tree_hull_lod = was_hull

	# 3. shadow_stand_in_leaf shader early-out & INSTANCE_CUSTOM cache
	var sh_code := (ModelLods.leaf_material().shader as Shader).code
	_check(sh_code.contains("INSTANCE_CUSTOM.w >= 1.0") and sh_code.contains("f3d_pollution_rect.w >= 0.5"),
		"shadow_stand_in_leaf.gdshader supports INSTANCE_CUSTOM health cache & clean-air early-out")


func _test_far_chunks(holder: Node3D) -> void:
	# 0.75 * shadow_distance cull
	var w: Node3D = WorldMirror.new()
	holder.add_child(w)
	var sun := DirectionalLight3D.new()
	sun.shadow_enabled = true
	sun.directional_shadow_max_distance = 100.0
	w.add_child(sun)
	w.sun = sun
	var cv_near := ChunkView.new()
	cv_near.coord = Vector2i(1, 0)  # 32..64 tiles -> <= 75
	w.add_child(cv_near)
	var cv_far := ChunkView.new()
	cv_far.coord = Vector2i(3, 0)  # 96..128 tiles -> > 75
	w.add_child(cv_far)
	var was_cull: bool = FarChunksScript.far_shadow_cull
	FarChunksScript.far_shadow_cull = true
	var c_near: int = FarChunksScript.effective_cast(cv_near, GeometryInstance3D.SHADOW_CASTING_SETTING_ON)
	var c_far: int = FarChunksScript.effective_cast(cv_far, GeometryInstance3D.SHADOW_CASTING_SETTING_ON)
	FarChunksScript.far_shadow_cull = false
	var c_far_off: int = FarChunksScript.effective_cast(cv_far, GeometryInstance3D.SHADOW_CASTING_SETTING_ON)
	FarChunksScript.far_shadow_cull = was_cull
	_check(c_near == GeometryInstance3D.SHADOW_CASTING_SETTING_ON and c_far == GeometryInstance3D.SHADOW_CASTING_SETTING_OFF and c_far_off == GeometryInstance3D.SHADOW_CASTING_SETTING_ON,
		"FarChunks culls shadows past 0.75 * shadow_distance unless --far-shadow-cull=off")
	w.queue_free()


func _run() -> void:
	MoverLayer = load("res://scripts/world/movers.gd")
	TurretLayer = load("res://scripts/world/turrets.gd")
	FarChunksScript = load("res://scripts/world/far_chunks.gd")
	WorldMirror = load("res://scripts/world/world.gd")

	var holder := Node3D.new()
	root.add_child(holder)

	_test_switches()
	_test_movers_loco_pool(holder)
	_test_turrets_light_pool(holder)
	_test_sun_shadows_and_ortho_stand_ins(holder)
	_test_model_lods_and_shader()
	_test_far_chunks(holder)

	holder.queue_free()
	await process_frame
	await process_frame
	ModelLods.finish_all()
	TestEnv.clean()
	print("megabase_lights_shadows_test: %d checks, %s" % [_checks, "PASS" if _fails == 0 else "FAILS %d" % _fails])
	quit(1 if _fails > 0 else 0)
