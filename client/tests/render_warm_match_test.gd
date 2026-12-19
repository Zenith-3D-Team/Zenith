extends SceneTree
## RenderWarm's viewport takes the window's settings (--render-warm-match) and its item/character stage
## asks for the vertex formats (--item-pipeline-warm). Run headless:
##   godot --headless --audio-driver Dummy --path client -s res://tests/render_warm_match_test.gd
##   (add `-- --render-warm-match=off --item-pipeline-warm=off` for the off paths)
## Prints "RENDER WARM MATCH FAILS: 0" when all pass.

const RenderWarm := preload("res://scripts/world/render_warm.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const PipelineWarm := preload("res://scripts/world/pipeline_warm.gd")
const ModelLods := preload("res://scripts/world/model_lods.gd")
const RenderStats := preload("res://scripts/debug/render_stats.gd")
var StutterProbe: Script

var _fails := 0


func _check(cond: bool, what: String) -> void:
	if not cond:
		_fails += 1
		print("FAIL: ", what)


## The window as each preset / upscaler leaves it (Settings.apply_antialiasing / apply_window_scales).
func _cases() -> Array:
	var out := []
	for aa in ["off", "msaa2", "msaa4", "msaa8", "fxaa", "smaa"]:
		for taa in [false, true]:
			var ss: int = Settings.screen_space_aa_for(aa, taa)
			out.append({"msaa_3d": Settings.MSAA.get(aa, Viewport.MSAA_DISABLED), "screen_space_aa": ss, "use_taa": taa,
				"scaling_3d_mode": Viewport.SCALING_3D_MODE_BILINEAR, "scaling_3d_scale": 1.0})
	for scale in [0.5, 0.67, 0.77, 1.0]:
		out.append({"msaa_3d": Viewport.MSAA_DISABLED, "screen_space_aa": Viewport.SCREEN_SPACE_AA_DISABLED, "use_taa": false,
			"scaling_3d_mode": Viewport.SCALING_3D_MODE_FSR, "scaling_3d_scale": scale})
		out.append({"msaa_3d": Viewport.MSAA_DISABLED, "screen_space_aa": Viewport.SCREEN_SPACE_AA_DISABLED, "use_taa": false,
			"scaling_3d_mode": Viewport.SCALING_3D_MODE_FSR2, "scaling_3d_scale": scale})
		# AMD FSR 3.1/4.1 and DLSS: the engine's custom mode, warmed as FSR 2.2.
		out.append({"msaa_3d": Viewport.MSAA_DISABLED, "screen_space_aa": Viewport.SCREEN_SPACE_AA_DISABLED, "use_taa": false,
			"scaling_3d_mode": 6, "scaling_3d_scale": scale})
	return out


func _initialize() -> void:
	var fail_fast := func() -> void:
		print("FAIL: render_warm_match_test timed out")
		quit(1)
	create_timer(25.0).timeout.connect(fail_fast)
	_run.call_deferred()


func _run() -> void:
	var on := RenderWarm.match_on()
	var items_on := RenderWarm.item_warm_on()
	var n := 0
	for c: Dictionary in _cases():
		var root_vp := SubViewport.new()
		root_vp.msaa_3d = int(c["msaa_3d"]) as Viewport.MSAA
		root_vp.screen_space_aa = int(c["screen_space_aa"]) as Viewport.ScreenSpaceAA
		root_vp.use_taa = bool(c["use_taa"])
		root_vp.use_hdr_2d = n % 2 == 0
		root_vp.use_debanding = n % 3 == 0
		root_vp.scaling_3d_mode = int(c["scaling_3d_mode"]) as Viewport.Scaling3DMode
		root_vp.scaling_3d_scale = float(c["scaling_3d_scale"])
		var vp := RenderWarm._create_viewport(root_vp)
		var label := "case %d (msaa %d, ss %d, taa %s, mode %d, scale %.2f)" % [n, root_vp.msaa_3d, root_vp.screen_space_aa, root_vp.use_taa, root_vp.scaling_3d_mode, root_vp.scaling_3d_scale]
		if on:
			_check(vp.msaa_3d == root_vp.msaa_3d, label + ": msaa_3d equal")
			_check(vp.screen_space_aa == root_vp.screen_space_aa, label + ": screen_space_aa equal")
			_check(vp.use_taa == root_vp.use_taa, label + ": use_taa equal")
			_check(vp.use_hdr_2d == root_vp.use_hdr_2d and vp.use_debanding == root_vp.use_debanding, label + ": hdr 2d and debanding equal")
			var want_mode: int = root_vp.scaling_3d_mode if root_vp.scaling_3d_mode != 6 else int(Viewport.SCALING_3D_MODE_FSR2)
			_check(int(vp.scaling_3d_mode) == want_mode, label + ": scaling mode (custom as FSR 2.2)")
			_check(is_equal_approx(vp.scaling_3d_scale, root_vp.scaling_3d_scale), label + ": scale equal")
		else:
			_check(vp.msaa_3d == Viewport.MSAA_DISABLED and not vp.use_taa and vp.scaling_3d_mode == Viewport.SCALING_3D_MODE_BILINEAR,
				label + ": --render-warm-match=off keeps the defaults")
		vp.free()
		root_vp.free()
		n += 1
	_check(n >= 20, "the preset / upscaler table has %d cases" % n)
	var dvp := RenderWarm._create_viewport(null)
	_check(dvp.msaa_3d == Viewport.MSAA_DISABLED, "no window: defaults")
	dvp.free()

	# The item and character stage: every (shader, format) asked for, plus Belt V2 GPU, contact, shadow-pass & entities.
	var plan := RenderWarm.item_surface_plan()
	_check(plan.size() == RenderWarm.ITEM_SHADERS.size() * 3 + 1, "plan: every item shader in all three formats + the character's (%d)" % plan.size())
	var holder := SubViewport.new()
	RenderWarm._setup_items(holder)
	_check(RenderWarm.last_item_formats.size() >= 7, "distinct vertex formats (item uncompressed/compressed, contact, entity UV2, shadow pos/standin/leaf), got %d" % RenderWarm.last_item_formats.size())
	_check(RenderWarm.last_item_surfaces >= plan.size() + 1, "the contact surface is among the %d" % RenderWarm.last_item_surfaces)
	var tangent_seen := false
	var comp_seen := false
	var uv2_seen := false
	for f in RenderWarm.last_item_formats:
		var fi := int(f)
		if fi & Mesh.ARRAY_FORMAT_TANGENT:
			tangent_seen = true
		if fi & Mesh.ARRAY_FLAG_COMPRESS_ATTRIBUTES:
			comp_seen = true
		if fi & Mesh.ARRAY_FORMAT_TEX_UV2:
			uv2_seen = true
	_check(tangent_seen, "a tangent+colour+UV format is among them")
	_check(comp_seen, "compressed (.glb) vertex attribute flags are warmed")
	_check(uv2_seen, "entity UV2+CUSTOM vertex format is warmed")
	_check(holder.get_child_count() >= 9, "specialized warmup MultiMeshInstance3Ds (items, Belt V2 GPU, shadow-only, entities), got %d" % holder.get_child_count())
	_verify_warm_batches(holder)
	holder.free()
	_check(RenderWarm.FORMAT_COLOR != RenderWarm.FORMAT_PBR and RenderWarm.FORMAT_PBR != RenderWarm.FORMAT_PICTURE, "format ids differ")
	_check(items_on or "--item-pipeline-warm=off" in OS.get_cmdline_user_args(), "item stage switch reads")

	# The warm environment and lights are the game's (main.gd _build_environment) / the live one's.
	var env_on := RenderWarm.env_match_on()
	var env := RenderWarm.warm_environment(null)
	if env_on:
		_check(env.background_mode == Environment.BG_SKY and env.sky != null and env.sky.sky_material is ShaderMaterial,
			"warm environment: planet sky background, not a colour")
		_check(env.sky.radiance_size == Sky.RADIANCE_SIZE_32 and env.sky.process_mode == Sky.PROCESS_MODE_INCREMENTAL, "sky radiance 32, incremental as the game's")
		_check(env.ambient_light_source == Environment.AMBIENT_SOURCE_COLOR and is_equal_approx(env.ambient_light_energy, 0.6), "colour ambient 0.6")
		_check(env.tonemap_mode == Environment.TONE_MAPPER_FILMIC and env.glow_enabled and env.ssao_enabled and env.ssil_enabled and env.fog_enabled,
			"filmic, glow, SSAO, SSIL and fog on")
		var live := WorldEnvironment.new()
		var live_env := Environment.new()
		live_env.background_mode = Environment.BG_SKY
		live_env.sky = Sky.new()
		live_env.ambient_light_energy = 0.37
		live.environment = live_env
		root.add_child(live)
		var copy := RenderWarm.warm_environment(self)
		_check(is_equal_approx(copy.ambient_light_energy, 0.37) and copy != live_env, "a live WorldEnvironment is copied")
		live.free()
	else:
		_check(env.background_mode == Environment.BG_COLOR, "--render-warm-env=off: colour background")
	var wvp := SubViewport.new()
	RenderWarm._setup_post_effects(wvp)
	var omni := 0
	var spot := 0
	for c in wvp.get_children():
		if c is OmniLight3D and (c as OmniLight3D).shadow_enabled:
			omni += 1
		if c is SpotLight3D and (c as SpotLight3D).shadow_enabled:
			spot += 1
	_check((omni == 1 and spot == 1) if env_on else (omni == 0 and spot == 0), "shadowed omni and spot lights beside the sun (on: 1+1, off: none), got %d+%d" % [omni, spot])
	wvp.free()

	await _test_pipeline_warm()
	_test_stutter_probe()
	_test_fsr2_min_size_and_opaque_fade()

	print("RENDER WARM MATCH FAILS: ", _fails)
	quit(1 if _fails > 0 else 0)


func _verify_warm_batches(holder: SubViewport) -> void:
	var seen_belt_v2_card := false
	var seen_belt_v2_contact := false
	var seen_shadow_only := false
	var seen_shadow_standin := false
	var seen_shadow_leaf := false
	var seen_entity_col := false
	var seen_entity_nocol := false
	var v2_shadow_count := 0
	for child in holder.get_children():
		_check(child is MultiMeshInstance3D, "warm child is MultiMeshInstance3D")
		var mmi := child as MultiMeshInstance3D
		var mm := mmi.multimesh
		_check(mm != null and mm.mesh != null and mm.instance_count == 1, "warm MultiMeshInstance3D has valid mesh and 1 instance")
		if mm == null or mm.mesh == null:
			continue
		var bt: Variant = mmi.get_instance_shader_parameter("belt_tex")
		var bb: Variant = mmi.get_instance_shader_parameter("belt_base")
		var is_v2 := (bt != null and int(bt) == 2 and bb != null and int(bb) == 0)
		var is_sh_only := mmi.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY
		if is_sh_only:
			seen_shadow_only = true
			if is_v2:
				v2_shadow_count += 1
		for si in mm.mesh.get_surface_count():
			var mat: Material = mmi.material_override if mmi.material_override != null else mm.mesh.surface_get_material(si)
			if not (mat is ShaderMaterial):
				continue
			var sh: Shader = (mat as ShaderMaterial).shader
			if sh == RenderWarm.ItemCardShader and is_v2:
				seen_belt_v2_card = true
			if sh == RenderWarm.ItemContactShader and is_v2:
				seen_belt_v2_contact = true
				_check((mat as ShaderMaterial).render_priority == -1, "warm Belt V2 ItemContactShader has render_priority = -1")
			if sh == RenderWarm.ShadowStandInShader and is_sh_only:
				seen_shadow_standin = true
			if sh == RenderWarm.ShadowStandInLeafShader and is_sh_only:
				seen_shadow_leaf = true
			if sh == RenderWarm.FactorioShader or sh == RenderWarm.OpaqueFade.opaque(RenderWarm.FactorioShader):
				if mm.use_colors:
					seen_entity_col = true
				elif bb == null:
					seen_entity_nocol = true
	_check(seen_belt_v2_card, "Belt V2 (belt_tex=2, belt_base=0) warms ItemCardShader")
	_check(seen_belt_v2_contact, "Belt V2 (belt_tex=2, belt_base=0) warms ItemContactShader")
	_check(seen_shadow_only and seen_shadow_standin and seen_shadow_leaf, "shadow-only pass warms ItemShadow, ShadowStandIn and ShadowStandInLeaf")
	_check(v2_shadow_count == 1, "Belt V2 shadow pass is deduplicated to 1 MMI (got %d)" % v2_shadow_count)
	_check(seen_entity_col and seen_entity_nocol, "entity shaders warmed with both use_colors=false and use_colors=true")
	_check(int(RenderWarm.last_warm_stats.get("nodes", -1)) == holder.get_child_count()
		and int(RenderWarm.last_warm_stats.get("belt_v2_surfaces", 0)) > 0
		and int(RenderWarm.last_warm_stats.get("shadow_surfaces", 0)) > 0
		and int(RenderWarm.last_warm_stats.get("entity_surfaces", 0)) > 0,
		"last_warm_stats matches deduplicated warm batches (%s)" % [RenderWarm.last_warm_stats])


func _test_pipeline_warm() -> void:
	PipelineWarm._read_args()
	var was_enabled := PipelineWarm.enabled
	var was_hold := PipelineWarm.hold_msec
	var known_was := PipelineWarm._known.duplicate()
	var ready_was := PipelineWarm._ready.duplicate()
	var models_was := PipelineWarm._models.duplicate()
	var extras_was := PipelineWarm._extras.duplicate()
	var wait_was := PipelineWarm._extras_wait.duplicate()
	var seen_mesh_was := PipelineWarm._seen_mesh.duplicate()
	var holder := Node3D.new()
	root.add_child(holder)

	PipelineWarm._known.clear()
	PipelineWarm._ready.clear()
	PipelineWarm._models.clear()
	PipelineWarm._extras.clear()
	PipelineWarm._extras_wait.clear()
	PipelineWarm._seen_mesh.clear()
	PipelineWarm.enabled = true
	PipelineWarm.hold_msec = PipelineWarm.HOLD_MSEC
	PipelineWarm.attach(holder)
	_check(PipelineWarm.HOLD_MSEC >= 1000, "cold HOLD_MSEC raised past 300 ms (%d)" % PipelineWarm.HOLD_MSEC)

	# 1. Cold entry stays held past old 300 ms cutoff and under active compile / RT lag, then releases cleanly at ceiling.
	var box := BoxMesh.new()
	_check(not PipelineWarm.mesh_ready(box), "fresh mesh held in PipelineWarm")
	_check(PipelineWarm.pending_count() == 1, "one pending entry for fresh mesh")
	for k: String in PipelineWarm._pending.keys():
		var e: Array = PipelineWarm._pending[k]
		e[1] = Engine.get_process_frames() - 10
		e[2] = Time.get_ticks_msec() - 350
	_check(not PipelineWarm.poll() and PipelineWarm.pending_count() == 1, "cold hold does NOT expire prematurely at 350 ms")
	for k: String in PipelineWarm._pending.keys():
		var e: Array = PipelineWarm._pending[k]
		e[2] = Time.get_ticks_msec() - (PipelineWarm.HOLD_MSEC + 50)
	PipelineWarm._rt_mu.lock()
	var rt_sent_was := PipelineWarm._rt_seq_sent
	var rt_done_was := PipelineWarm._rt_seq_done
	var rt_in_flight_was := PipelineWarm._rt_in_flight
	PipelineWarm._rt_seq_sent += 1
	PipelineWarm._rt_in_flight = true
	PipelineWarm._rt_mu.unlock()
	PipelineWarm._last_pipe_change_msec = Time.get_ticks_msec()
	_check(not PipelineWarm.poll() and PipelineWarm.pending_count() == 1, "still held past hold_msec while RT fence & pipelines remain in flight")
	var ceil_before := PipelineWarm.ceiling_releases
	for k: String in PipelineWarm._pending.keys():
		var e: Array = PipelineWarm._pending[k]
		e[2] = Time.get_ticks_msec() - (PipelineWarm.MAX_HOLD_MSEC + 50)
	_check(PipelineWarm.poll() and PipelineWarm.pending_count() == 0, "bounded safety ceiling releases stalled/headless entry cleanly")
	_check(PipelineWarm.ceiling_releases == ceil_before + 1, "ceiling release counter incremented")
	PipelineWarm._rt_mu.lock()
	PipelineWarm._rt_seq_sent = rt_sent_was
	PipelineWarm._rt_seq_done = rt_done_was
	PipelineWarm._rt_in_flight = rt_in_flight_was
	PipelineWarm._rt_mu.unlock()

	# 2. Extras gating: ModelLods.generation bump triggers _warm_extras() and holds model_ready() until proxy finishes warming.
	PipelineWarm._known.clear()
	PipelineWarm._ready.clear()
	PipelineWarm._models.clear()
	PipelineWarm._extras.clear()
	PipelineWarm._extras_wait.clear()
	PipelineWarm._seen_mesh.clear()
	PipelineWarm.hold_msec = 40
	var base_mesh := ArrayMesh.new()
	var base_mat := ShaderMaterial.new()
	base_mat.shader = RenderWarm.FactorioShader
	var b_fmts := {}
	RenderWarm._add_fmt_surface(base_mesh, RenderWarm.FORMAT_COLOR, base_mat, b_fmts, false)
	var proxy_mesh := ArrayMesh.new()
	var p_mat := ShaderMaterial.new()
	p_mat.shader = RenderWarm.ShadowStandInShader
	RenderWarm._add_fmt_surface(proxy_mesh, RenderWarm.FORMAT_SHADOW_STANDIN, p_mat, b_fmts, false)
	ModelLods._proxies[base_mesh] = proxy_mesh
	var full_was := ModelLods.full_detail
	ModelLods.full_detail = false

	_check(not PipelineWarm.model_ready(base_mesh, "zz-pso-warm-test", "container", {}, 0), "model_ready holds base mesh first")
	_check(PipelineWarm.pending_count() == 1, "base mesh queued in pending")
	# Simulate ModelLods proxy finishing on worker (bumping only ModelLods.generation, NOT level_generation).
	ModelLods._ready[proxy_mesh] = true
	ModelLods.generation += 1
	_check(not PipelineWarm.poll() or PipelineWarm.pending_count() >= 1, "poll checks extras on ModelLods.generation change")
	_check(PipelineWarm.pending_count() == 2, "ready shadow proxy was immediately queued into _pending on ModelLods.generation change, got %d" % PipelineWarm.pending_count())
	# Let base mesh age past hold while proxy is still brand new -> model_ready MUST still wait for proxy!
	var base_key := PipelineWarm._key(base_mesh, 0, null)
	var proxy_key := PipelineWarm._key(proxy_mesh, 0, null, GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY)
	_check(PipelineWarm._pending.has(proxy_key), "proxy tracked with SHADOWS_ONLY pipeline key")
	if PipelineWarm._pending.has(base_key):
		var be: Array = PipelineWarm._pending[base_key]
		be[1] = Engine.get_process_frames() - 10
		be[2] = Time.get_ticks_msec() - 500
	await process_frame
	PipelineWarm.poll()
	_check(not PipelineWarm._pending.has(base_key), "base mesh cleared after hold")
	_check(PipelineWarm._pending.has(proxy_key) or not PipelineWarm.model_ready(base_mesh, "zz-pso-warm-test", "container", {}, 0),
		"model_ready continues holding while proxy is still compiling")
	# Now let proxy finish its short hold.
	for i in 5:
		await process_frame
	var t_lim := Time.get_ticks_msec() + 500
	while PipelineWarm.pending_count() > 0 and Time.get_ticks_msec() < t_lim:
		PipelineWarm.poll()
		await process_frame
	_check(PipelineWarm.pending_count() == 0, "proxy & base pending entries released after bounded wait (%d left)" % PipelineWarm.pending_count())
	_check(PipelineWarm.model_ready(base_mesh, "zz-pso-warm-test", "container", {}, 0), "model_ready passes once base AND shadow proxy are warm")

	ModelLods._proxies.erase(base_mesh)
	ModelLods._ready.erase(proxy_mesh)
	ModelLods.full_detail = full_was
	PipelineWarm.attach(holder)
	holder.free()
	PipelineWarm._known = known_was
	PipelineWarm._ready = ready_was
	PipelineWarm._models = models_was
	PipelineWarm._extras = extras_was
	PipelineWarm._extras_wait = wait_was
	PipelineWarm._seen_mesh = seen_mesh_was
	PipelineWarm.enabled = was_enabled
	PipelineWarm.hold_msec = was_hold


func _test_stutter_probe() -> void:
	StutterProbe = load("res://scripts/debug/stutter_probe.gd")
	_check(StutterProbe != null, "StutterProbe compiles and loads cleanly")
	if StutterProbe == null:
		return
	var probe: Node = StutterProbe.new()
	var scene := Node3D.new()
	var belt_node := Node3D.new()
	belt_node.name = "BeltItems"
	scene.add_child(belt_node)
	var msh := ArrayMesh.new()
	var fmts := {}
	var sh_mat := ShaderMaterial.new()
	sh_mat.shader = RenderWarm.ItemCardShader
	RenderWarm._add_fmt_surface(msh, RenderWarm.FORMAT_PICTURE, sh_mat, fmts, true)
	var mmi := MultiMeshInstance3D.new()
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_custom_data = true
	mm.mesh = msh
	mm.instance_count = 1
	mmi.multimesh = mm
	mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	belt_node.add_child(mmi)

	var hidden_node := MeshInstance3D.new()
	hidden_node.mesh = BoxMesh.new()
	hidden_node.visible = false
	scene.add_child(hidden_node)

	_check((probe.get("_seen_pipe_sigs") as Dictionary).is_empty(), "StutterProbe has empty signature cache before any pipelines > 0 event")
	var mr_before := int(StutterProbe.main_reads) + RenderStats.main_thread_reads
	var phases := {"pl_draw": 2, "pl_surface": 1}
	probe.call("_pipeline_spike_diag", 3, phases, scene)
	var mr_after := int(StutterProbe.main_reads) + RenderStats.main_thread_reads
	_check(mr_after == mr_before, "StutterProbe pipeline diagnostics triggers 0 main-thread RenderingServer reads")
	_check(phases.has("pso_diag"), "pso_diag dict added when pipelines > 0")
	var diag: Dictionary = phases.get("pso_diag", {})
	_check(int(diag.get("delta", 0)) == 3 and int(diag.get("pl_draw", 0)) == 2, "pso_diag records pipeline delta and monitor breakdown")
	var sigs: Array = diag.get("new_sigs", [])
	_check(sigs.size() == 1 and str(sigs[0]).contains("item_card.gdshader") and str(sigs[0]).contains("COMP") and str(sigs[0]).contains("sh0"),
		"pso_diag identifies newly active shader/format/shadow signature cleanly (%s)" % JSON.stringify(sigs))
	# Second call on unchanged scene sees no new signatures.
	var phases2 := {"pl_draw": 1}
	probe.call("_pipeline_spike_diag", 1, phases2, scene)
	var diag2: Dictionary = phases2.get("pso_diag", {})
	_check((diag2.get("new_sigs", []) as Array).is_empty(), "unchanged scene reports 0 new_sigs on repeat spike")
	scene.free()
	probe.free()


func _test_fsr2_min_size_and_opaque_fade() -> void:
	if RenderWarm.match_on():
		for mode in [int(Viewport.SCALING_3D_MODE_FSR2), 6]:
			for sc: float in [0.25, 0.33, 0.5, 0.67, 0.8, 1.0]:
				var rvp := SubViewport.new()
				rvp.scaling_3d_mode = mode as Viewport.Scaling3DMode
				rvp.scaling_3d_scale = sc
				var vp := RenderWarm._create_viewport(rvp)
				var rw: float = float(vp.size.x) * vp.scaling_3d_scale
				var rh: float = float(vp.size.y) * vp.scaling_3d_scale
				_check(rw >= 128.0 - 0.01 and rh >= 128.0 - 0.01,
					"FSR2/Custom mode %d scale %.2f keeps vp.size*scale >= 128 (size=%s, scaled=%.2fx%.2f)" % [mode, sc, vp.size, rw, rh])
				vp.free()
				rvp.free()

	# Alpha/Clip/Leaf return themselves from OpaqueFade.opaque(sh); FactorioShader returns an opaque clone.
	for skip_sh: Shader in [RenderWarm.FactorioAlphaShader, RenderWarm.FactorioClipShader, RenderWarm.FactorioLeafShader]:
		_check(RenderWarm.OpaqueFade.opaque(skip_sh) == skip_sh,
			"OpaqueFade.opaque(%s) returns shader itself (no discard-free clone)" % skip_sh.resource_path.get_file())
	var was_of: bool = RenderWarm.OpaqueFade.enabled()
	RenderWarm.OpaqueFade.set_enabled(true)
	var op_clone: Shader = RenderWarm.OpaqueFade.opaque(RenderWarm.FactorioShader)
	_check(op_clone != null and op_clone != RenderWarm.FactorioShader,
		"OpaqueFade.opaque(FactorioShader) returns distinct opaque clone")
	RenderWarm.OpaqueFade.set_enabled(was_of)
