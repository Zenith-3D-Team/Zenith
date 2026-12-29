extends SceneTree
## RenderWarm's viewport takes the window's settings (--render-warm-match) and its item/character stage
## asks for the vertex formats (--item-pipeline-warm). Run headless:
##   godot --headless --audio-driver Dummy --path client -s res://tests/render_warm_match_test.gd
##   (add `-- --render-warm-match=off --item-pipeline-warm=off` for the off paths)
## Prints "RENDER WARM MATCH FAILS: 0" when all pass.

const ModelLibrary := preload("res://scripts/world/model_library.gd")
const RenderWarm := preload("res://scripts/world/render_warm.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const PipelineWarm := preload("res://scripts/world/pipeline_warm.gd")
const ModelLods := preload("res://scripts/world/model_lods.gd")
const RenderStats := preload("res://scripts/debug/render_stats.gd")
const Switches := preload("res://scripts/switches.gd")
const FreeLater := preload("res://scripts/world/free_later.gd")
const RenderReads := preload("res://scripts/world/render_reads.gd")
const DistantHorizon := preload("res://scripts/world/distant_horizon.gd")
const Avatar := preload("res://scripts/player/avatar.gd")
const BeltV2Adapter := preload("res://scripts/world/belt_v2_adapter.gd")
const InserterArms := preload("res://scripts/world/inserter_arms.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")
const Probing := preload("res://scripts/debug/probing.gd")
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
	create_timer(90.0).timeout.connect(fail_fast)
	_run.call_deferred()


## What a first minute shows, by model name: ground, the starting machines, belts and pipes, and what walks about.
const FIRST_MINUTE: Array[String] = ["tree-01", "tree-05", "dead-grey-trunk", "big-rock", "huge-rock", "transport-belt",
	"splitter", "inserter", "burner-inserter", "pipe", "pipe-to-ground", "small-electric-pole", "stone-furnace",
	"burner-mining-drill", "electric-mining-drill", "wooden-chest", "iron-chest", "assembling-machine-1", "boiler",
	"steam-engine", "offshore-pump", "lab", "small-lamp", "small-biter", "small-spitter", "biter-spawner",
	"small-worm-turret", "fish", "construction-robot", "logistic-robot", "car", "crash-site-spaceship", "character"]
## Known not to be drawn by the warm-up (PipelineWarm still holds these back when first seen). Only shrink this.
const NOT_WARMED: Array[String] = []


## Every surface of those models, its moving parts too, is drawn by the warm-up with the same shader and vertex format:
## a new material or layout that nothing warms fails here by name.
func _check_first_minute() -> void:
	var node := RenderWarm.new()
	node._staged = true
	root.add_child(node)
	var warmed := {}
	for i in 40:
		if node._vp == null:
			break
		node._process(0.0)
		if node._vp == null:
			break
		for mmi: MultiMeshInstance3D in node._vp.find_children("*", "MultiMeshInstance3D", true, false):
			var drawn := mmi.multimesh.mesh as ArrayMesh
			if drawn == null:
				continue
			for s in drawn.get_surface_count():
				var mat := (mmi.material_override if mmi.material_override != null else drawn.surface_get_material(s)) as ShaderMaterial
				if mat != null and mat.shader != null:
					warmed[[mat.shader.get_instance_id(), drawn.surface_get_format(s)]] = true
	node.free()
	var seen := 0
	for model_name in FIRST_MINUTE:
		var mesh: Mesh = ModelLibrary.mesh_for(model_name)
		if mesh == null:
			continue
		var meshes: Array = [mesh]
		for part in ModelLibrary.parts_for(model_name):
			if part.mesh != null:
				meshes.append(part.mesh)
		var missed := {}
		for m: ArrayMesh in meshes:
			for s in m.get_surface_count():
				var mat := m.surface_get_material(s) as ShaderMaterial
				if mat == null or mat.shader == null:
					continue
				seen += 1
				if not warmed.has([mat.shader.get_instance_id(), m.surface_get_format(s)]):
					missed[m.surface_get_format(s)] = true
		if model_name not in NOT_WARMED:
			_check(missed.is_empty(), "the warm-up draws %s (formats not drawn: %s)" % [model_name, missed.keys()])
	_check(seen >= 30, "the first-minute models were made (%d surfaces)" % seen)


## The warm-up draws the grass carpet in its own vertex layout, under the carpet's shader.
func _check_ground_cover() -> void:
	var node := RenderWarm.new()
	node._staged = true
	root.add_child(node)
	for i in 3:  # post effects, hover marks, then Alt-mode's icons and the ground cover
		node._process(0.0)
	var carpet: ArrayMesh = load("res://scripts/world/decoratives.gd")._carpet_mesh(1)
	var found := false
	for mmi: MultiMeshInstance3D in node._vp.find_children("*", "MultiMeshInstance3D", false, false):
		var mesh := mmi.multimesh.mesh as ArrayMesh
		var mat := mmi.material_override as ShaderMaterial
		if mesh != null and mat != null and mat.shader.resource_path.begins_with("res://shaders/decorative_carpet"):
			found = mesh.surface_get_format(0) == carpet.surface_get_format(0) \
				and mmi.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_check(found, "the warm-up draws the grass carpet in its vertex format")
	node.free()


func _run() -> void:
	_check_ground_cover()
	_check_first_minute()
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
	_check_timed_shaders(holder)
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
	await _test_pipe_warm_complete()
	FreeLater.flush()

	print("RENDER WARM MATCH FAILS: ", _fails)
	quit(1 if _fails > 0 else 0)


## Worms and idle spawners sway by TIME: the warm-up draws the variant they are drawn with and the one a cross-fade
## gives them, and nothing more is built ahead in the game unless --timed-shaders-ahead=on.
func _check_timed_shaders(holder: SubViewport) -> void:
	var looks: GDScript = load("res://scripts/world/looks.gd")
	var switches: GDScript = load("res://scripts/switches.gd")
	var drawn := {}
	for child in holder.get_children():
		var mesh := (child as MultiMeshInstance3D).multimesh.mesh
		for si in mesh.get_surface_count():
			var mat := mesh.surface_get_material(si) as ShaderMaterial
			if mat != null:
				drawn[mat.shader] = true
	var worm := ShaderMaterial.new()
	worm.shader = looks.timed_shader(looks.shader_for(RenderWarm.OpaqueFade.opaque(RenderWarm.FactorioShader)))
	_check(drawn.has(worm.shader), "the warm-up draws the swaying creatures' shader")
	var twin: ShaderMaterial = RenderWarm.OpaqueFade.twin(worm)
	_check(twin == null or drawn.has(twin.shader), "the warm-up draws its cross-fade shader too")

	for c: Array in [[[], false], [["--timed-shaders-ahead=off"], false], [["--timed-shaders-ahead=on"], true]]:
		switches.set_test_args(PackedStringArray(c[0]))
		looks.set("_ahead_asked", false)
		looks.timed_ahead()
		var started := int(looks.get("_ahead_job")) >= 0
		_check(started == c[1], "%s: built ahead in the game %s" % [str(c[0]), str(started)])
		if started:
			looks._adopt_ahead()
	switches.reset_cache()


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
	var p_start: Variant = probe.get("_start")
	if p_start is Node and is_instance_valid(p_start):
		(p_start as Node).free()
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


func _test_pipe_warm_complete() -> void:
	# 1. Switch default and on/off behaviour.
	Switches.set_test_args(PackedStringArray())
	_check(Switches.is_known("--pipe-warm-complete"), "--pipe-warm-complete is registered in Switches")
	_check(Switches.pipe_warm_complete() and RenderWarm.complete_on(), "--pipe-warm-complete defaults to on")
	var specs_on: Array[Dictionary] = RenderWarm.complete_warm_specs()
	_check(specs_on.size() >= 35, "complete_warm_specs lists full FX/world coverage when on (%d)" % specs_on.size())

	Switches.set_test_args(PackedStringArray(["--pipe-warm-complete=off"]))
	_check(not Switches.pipe_warm_complete() and not RenderWarm.complete_on(), "--pipe-warm-complete=off disables complete warm-up")
	_check(RenderWarm.complete_warm_specs().is_empty(), "complete_warm_specs is empty when --pipe-warm-complete=off")
	Switches.set_test_args(PackedStringArray(["--pipe-warm-complete=on"]))
	_check(Switches.pipe_warm_complete(), "Switches.pipe_warm_complete cache invalidates immediately on set_test_args")
	Switches.set_test_args(PackedStringArray(["--pipe-warm-complete=off"]))
	_check(not Switches.pipe_warm_complete(), "Switches.pipe_warm_complete cache invalidates back to off")

	# 2. PipelineWarm._key() distinguishes use_colors, mi vs mm vs mmc, and cast_shadow when on; legacy aliasing when off.
	var key_mesh := ArrayMesh.new()
	var key_mat := ShaderMaterial.new()
	key_mat.shader = RenderWarm.FactorioShader
	var key_fmts := {}
	RenderWarm._add_fmt_surface(key_mesh, RenderWarm.FORMAT_COLOR, key_mat, key_fmts, false)
	var sh_on := GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	var sh_off := GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var sh_only := GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY
	var sh_dbl := GeometryInstance3D.SHADOW_CASTING_SETTING_DOUBLE_SIDED

	# Legacy off path: aliases use_colors, mi, and sh0 with sh1.
	var leg_mm := PipelineWarm._key(key_mesh, 0, null, sh_on, false, false)
	var leg_mmc := PipelineWarm._key(key_mesh, 0, null, sh_on, true, false)
	var leg_sh0 := PipelineWarm._key(key_mesh, 0, null, sh_off, false, false)
	var leg_mi := PipelineWarm._key(key_mesh, 0, null, sh_on, false, true)
	var leg_sho := PipelineWarm._key(key_mesh, 0, null, sh_only, false, false)
	_check(leg_mm == leg_mmc and leg_mm == leg_sh0 and leg_mm == leg_mi and leg_sho.begins_with("s:"),
		"legacy PipelineWarm._key preserves exact off-mode behaviour")

	# Complete on path: every (cast_shadow, mode) combination has a distinct key (including sh2).
	Switches.set_test_args(PackedStringArray(["--pipe-warm-complete=on"]))
	var k_sh1_mm := PipelineWarm._key(key_mesh, 0, null, sh_on, false, false)
	var k_sh1_mmc := PipelineWarm._key(key_mesh, 0, null, sh_on, true, false)
	var k_sh0_mm := PipelineWarm._key(key_mesh, 0, null, sh_off, false, false)
	var k_sh0_mmc := PipelineWarm._key(key_mesh, 0, null, sh_off, true, false)
	var k_sh1_mi := PipelineWarm._key(key_mesh, 0, null, sh_on, false, true)
	var k_sh0_mi := PipelineWarm._key(key_mesh, 0, null, sh_off, false, true)
	var k_sho_mm := PipelineWarm._key(key_mesh, 0, null, sh_only, false, false)
	var k_sh2_mm := PipelineWarm._key(key_mesh, 0, null, sh_dbl, false, false)
	var distinct := {}
	for k: String in [k_sh1_mm, k_sh1_mmc, k_sh0_mm, k_sh0_mmc, k_sh1_mi, k_sh0_mi, k_sho_mm, k_sh2_mm]:
		distinct[k] = true
	_check(distinct.size() == 8, "PipelineWarm._key differentiates sh0/sh1/sh2/shO and mi/mm/mmc (%d/8 distinct)" % distinct.size())

	# 3. PipelineWarm warms MeshInstance3D, use_colors=true, deduplicates without dropping variants, respects enabled=false, and routes finished nodes through FreeLater.
	var was_en := PipelineWarm.enabled
	var was_hold := PipelineWarm.hold_msec
	var known_was := PipelineWarm._known.duplicate()
	var ready_was := PipelineWarm._ready.duplicate()
	var rv_was := PipelineWarm._ready_variants.duplicate()
	var seen_was := PipelineWarm._seen_mesh.duplicate()
	var whole_was := PipelineWarm._whole_done.duplicate()
	var fl_was := FreeLater.on
	FreeLater.flush()
	FreeLater.on = true
	var pw_holder := Node3D.new()
	root.add_child(pw_holder)
	PipelineWarm._known.clear()
	PipelineWarm._ready.clear()
	PipelineWarm._ready_variants.clear()
	PipelineWarm._seen_mesh.clear()
	PipelineWarm._whole_done.clear()
	PipelineWarm.enabled = true
	PipelineWarm.hold_msec = 0
	PipelineWarm.attach(pw_holder)

	# Distinct mesh with identical shader & vertex format (must deduplicate, never double-warm).
	var key_mesh_dup := ArrayMesh.new()
	RenderWarm._add_fmt_surface(key_mesh_dup, RenderWarm.FORMAT_COLOR, key_mat, key_fmts, false)
	var was_of_pw: bool = RenderWarm.OpaqueFade.enabled()
	RenderWarm.OpaqueFade.set_enabled(false)

	var inst0 := PipelineWarm.instances_made
	_check(not PipelineWarm.mesh_ready(key_mesh, false, false, sh_on), "mesh_ready(mm, sh1) queues default warming node")
	_check(not PipelineWarm.mesh_ready(key_mesh_dup, false, false, sh_on) and PipelineWarm.instances_made == inst0 + 1,
		"mesh_ready(mm, sh1) deduplicates identical shader/format without double-warming")
	_check(not PipelineWarm.mesh_ready(key_mesh, true, false, sh_on) and PipelineWarm.instances_made == inst0 + 2,
		"mesh_ready(use_colors=true) queues distinct mmc warming node")
	_check(not PipelineWarm.mesh_ready(key_mesh_dup, true, false, sh_on) and PipelineWarm.instances_made == inst0 + 2,
		"mesh_ready(use_colors=true) deduplicates mmc without double-warming")
	_check(not PipelineWarm.mesh_ready(key_mesh, false, true, sh_off) and PipelineWarm.instances_made == inst0 + 3,
		"mesh_ready(as_mesh_instance=true, sh0) queues distinct mi warming node")
	_check(not PipelineWarm.mesh_ready(key_mesh_dup, false, true, sh_off) and PipelineWarm.instances_made == inst0 + 3,
		"mesh_ready(as_mesh_instance=true, sh0) deduplicates mi without double-warming")
	_check(not PipelineWarm.mesh_ready(key_mesh, false, false, sh_only) and PipelineWarm.instances_made == inst0 + 4,
		"mesh_ready(SHADOWS_ONLY) queues distinct shO warming node")
	_check(not PipelineWarm.mesh_ready(key_mesh_dup, false, false, sh_only) and PipelineWarm.instances_made == inst0 + 4,
		"mesh_ready(SHADOWS_ONLY) deduplicates shO without double-warming")
	_check(not PipelineWarm.mesh_ready(key_mesh, false, false, sh_off) and PipelineWarm.instances_made == inst0 + 5,
		"mesh_ready(SHADOW_CASTING_SETTING_OFF) queues distinct sh0 warming node")
	var saw_mmc_node := false
	var saw_mi_sh0_node := false
	var saw_sho_node := false
	for ch: Node in PipelineWarm._root.get_children():
		if ch is MultiMeshInstance3D:
			var mmi := ch as MultiMeshInstance3D
			var mm := mmi.multimesh
			if mm != null and mm.use_colors:
				saw_mmc_node = true
			if mmi.cast_shadow == sh_only:
				saw_sho_node = true
		elif ch is MeshInstance3D and (ch as MeshInstance3D).cast_shadow == sh_off:
			saw_mi_sh0_node = true
	_check(saw_mmc_node, "PipelineWarm._instance builds MultiMeshInstance3D with use_colors=true")
	_check(saw_mi_sh0_node, "PipelineWarm._instance builds MeshInstance3D with cast_shadow=OFF")
	_check(saw_sho_node, "PipelineWarm._instance builds MultiMeshInstance3D with cast_shadow=SHADOWS_ONLY")

	# Age entries past safety ceiling so poll() retires them into FreeLater.
	for k: String in PipelineWarm._pending.keys():
		var e: Array = PipelineWarm._pending[k]
		e[1] = Engine.get_process_frames() - 10
		e[2] = Time.get_ticks_msec() - (PipelineWarm.MAX_HOLD_MSEC + 50)
	var fl_before := FreeLater.waiting()
	_check(PipelineWarm.poll() and PipelineWarm.pending_count() == 0, "PipelineWarm.poll retires mm, mmc, mi, sh0, shO entries")
	_check(FreeLater.waiting() >= fl_before + 5, "PipelineWarm.poll routes finished in-tree warming nodes through FreeLater (%d -> %d)" % [fl_before, FreeLater.waiting()])
	# Once warmed, every variant passes immediately with 0 extra warming nodes.
	var inst_warm := PipelineWarm.instances_made
	_check(PipelineWarm.mesh_ready(key_mesh, false, false, sh_on)
		and PipelineWarm.mesh_ready(key_mesh, true, false, sh_on)
		and PipelineWarm.mesh_ready(key_mesh, false, true, sh_off)
		and PipelineWarm.mesh_ready(key_mesh, false, false, sh_only)
		and PipelineWarm.mesh_ready(key_mesh, false, false, sh_off)
		and PipelineWarm.instances_made == inst_warm,
		"warmed mesh_ready variants return true with 0 extra warming instances")
	# Replacing PipelineWarm._root BEFORE FreeLater.step() frees queued children cleanly with 0 orphans or errors.
	PipelineWarm.attach(pw_holder)
	await process_frame
	var drain_guard := 0
	while FreeLater.waiting() > 0 and drain_guard < 64:
		FreeLater.step()
		drain_guard += 1
	_check(FreeLater.waiting() == 0, "FreeLater.step drains cleanly after PipelineWarm.attach freed _root before step")

	# Warming mmc variant first must NOT drop default mm variant on the same mesh.
	var v_mesh := ArrayMesh.new()
	RenderWarm._add_fmt_surface(v_mesh, RenderWarm.FORMAT_PICTURE, key_mat, key_fmts, false)
	_check(not PipelineWarm.mesh_ready(v_mesh, true, false, sh_on), "fresh mesh held for mmc first")
	for k: String in PipelineWarm._pending.keys():
		var e: Array = PipelineWarm._pending[k]
		e[2] = Time.get_ticks_msec() - (PipelineWarm.MAX_HOLD_MSEC + 50)
	PipelineWarm.poll()
	_check(PipelineWarm.mesh_ready(v_mesh, true, false, sh_on), "mmc variant now ready")
	_check(not PipelineWarm.mesh_ready(v_mesh, false, false, sh_on), "warming mmc first does NOT drop default mm variant")
	for k: String in PipelineWarm._pending.keys():
		var e: Array = PipelineWarm._pending[k]
		e[2] = Time.get_ticks_msec() - (PipelineWarm.MAX_HOLD_MSEC + 50)
	PipelineWarm.poll()
	FreeLater.flush()

	# PipelineWarm.enabled == false (--pipeline-warm=off) passes immediately with 0 pending & 0 instances.
	var off_mesh := ArrayMesh.new()
	RenderWarm._add_fmt_surface(off_mesh, RenderWarm.FORMAT_ENTITY_UV2, key_mat, key_fmts, true)
	PipelineWarm.enabled = false
	var inst_dis := PipelineWarm.instances_made
	_check(PipelineWarm.mesh_ready(off_mesh, true, false, sh_on)
		and PipelineWarm.mesh_ready(off_mesh, false, true, sh_off)
		and PipelineWarm.model_ready(off_mesh, "zz-disabled-test", "turret", {"col": [255, 0, 0]}, 0)
		and PipelineWarm.pending_count() == 0 and PipelineWarm.instances_made == inst_dis,
		"PipelineWarm.enabled=false returns true immediately for all variants with 0 instances")
	PipelineWarm.enabled = true

	# Painted entity models use f3d_paint (mm.use_colors = false), so model_ready() must not trigger a bogus mmc warm pass.
	var p_mesh := ArrayMesh.new()
	RenderWarm._add_fmt_surface(p_mesh, RenderWarm.FORMAT_PBR, key_mat, key_fmts, false)
	PipelineWarm._ready[p_mesh] = true
	PipelineWarm._seen_mesh[p_mesh] = true
	var inst_before_painted := PipelineWarm.instances_made
	_check(PipelineWarm.model_ready(p_mesh, "zz-painted-test", "turret", {"col": [255, 80, 0]}, 0)
		and PipelineWarm.instances_made == inst_before_painted,
		"model_ready does not queue bogus mmc pass for f3d_paint entity with extra.col")
	# Genuine use_colors=true callers (e.g. sprite cards via mesh_ready) still warm mmc cleanly.
	_check(not PipelineWarm.mesh_ready(p_mesh, true, false, sh_on),
		"mesh_ready(use_colors=true) queues mmc pass for sprite-card callers")
	var mmc_key := PipelineWarm._key(p_mesh, 0, null, sh_on, true, false)
	_check(PipelineWarm._pending.has(mmc_key), "mesh_ready(use_colors=true) queued under mmc pipeline key")

	# Legacy off mode uses queue_free (not FreeLater) and warms legacy MultiMeshInstance3D.
	Switches.set_test_args(PackedStringArray(["--pipe-warm-complete=off"]))
	for k: String in PipelineWarm._pending.keys():
		var e: Array = PipelineWarm._pending[k]
		e[2] = Time.get_ticks_msec() - (PipelineWarm.MAX_HOLD_MSEC + 50)
	var fl_off_before := FreeLater.waiting()
	PipelineWarm.poll()
	_check(FreeLater.waiting() == fl_off_before, "--pipe-warm-complete=off uses legacy queue_free instead of FreeLater")
	_check(PipelineWarm.model_ready(p_mesh, "zz-painted-test", "turret", {"col": [255, 80, 0]}, 0),
		"--pipe-warm-complete=off returns true for already-seen model")
	var leg_mesh := ArrayMesh.new()
	RenderWarm._add_fmt_surface(leg_mesh, RenderWarm.FORMAT_PBR, key_mat, key_fmts, true)
	_check(not PipelineWarm.mesh_ready(leg_mesh, true, true, sh_off), "--pipe-warm-complete=off queues legacy warming node")
	var leg_mmi_ok := false
	for ch: Node in PipelineWarm._root.get_children():
		if ch is MultiMeshInstance3D and not ch.is_queued_for_deletion():
			var lmm := (ch as MultiMeshInstance3D).multimesh
			if lmm != null and not lmm.use_colors and (ch as MultiMeshInstance3D).cast_shadow == sh_on:
				leg_mmi_ok = true
	_check(leg_mmi_ok, "--pipe-warm-complete=off builds legacy MultiMeshInstance3D (use_colors=false, sh1)")
	for k: String in PipelineWarm._pending.keys():
		var e: Array = PipelineWarm._pending[k]
		e[2] = Time.get_ticks_msec() - (PipelineWarm.MAX_HOLD_MSEC + 50)
	PipelineWarm.poll()
	await process_frame

	RenderWarm.OpaqueFade.set_enabled(was_of_pw)
	PipelineWarm.attach(pw_holder)
	pw_holder.free()
	FreeLater.flush()
	PipelineWarm._known = known_was
	PipelineWarm._ready = ready_was
	PipelineWarm._ready_variants = rv_was
	PipelineWarm._seen_mesh = seen_was
	PipelineWarm._whole_done = whole_was
	PipelineWarm.enabled = was_en
	PipelineWarm.hold_msec = was_hold

	# 4. DistantHorizon._clear_sections/reset_surface and Avatar._rebuild_body route in-tree frees through FreeLater when on, skip when exiting or off, with 0 orphans.
	Switches.set_test_args(PackedStringArray(["--pipe-warm-complete=on"]))
	var dh := DistantHorizon.new()
	root.add_child(dh)
	var sec_mi := MeshInstance3D.new()
	dh.add_child(sec_mi)
	var st := DistantHorizon.SectionState.new()
	st.key = Vector3i.ZERO
	st.node = sec_mi
	dh._sections[Vector3i.ZERO] = st
	var ret_mi := MeshInstance3D.new()
	dh.add_child(ret_mi)
	dh._retiring.append({"node": ret_mi, "key": Vector3i(1, 0, 0)})
	FreeLater.flush()
	dh._clear_sections(false)
	_check(FreeLater.waiting() == 2 and not sec_mi.visible and not ret_mi.visible,
		"DistantHorizon._clear_sections(false) routes in-tree section & retiring nodes through FreeLater (%d)" % FreeLater.waiting())
	FreeLater.flush()
	# reset_surface() routes through FreeLater; parent exit before FreeLater.step() must free cleanly with 0 orphans.
	var rst_mi := MeshInstance3D.new()
	dh.add_child(rst_mi)
	var st_r := DistantHorizon.SectionState.new()
	st_r.key = Vector3i(3, 0, 0)
	st_r.node = rst_mi
	dh._sections[Vector3i(3, 0, 0)] = st_r
	dh.reset_surface(2)
	_check(FreeLater.waiting() == 1 and not rst_mi.visible,
		"DistantHorizon.reset_surface() routes in-tree section through FreeLater")
	# Legacy off path uses queue_free instead of FreeLater.
	Switches.set_test_args(PackedStringArray(["--pipe-warm-complete=off"]))
	var off_mi := MeshInstance3D.new()
	dh.add_child(off_mi)
	var st_o := DistantHorizon.SectionState.new()
	st_o.key = Vector3i(4, 0, 0)
	st_o.node = off_mi
	dh._sections[Vector3i(4, 0, 0)] = st_o
	var fl_dh_off := FreeLater.waiting()
	dh._clear_sections(false)
	_check(FreeLater.waiting() == fl_dh_off, "DistantHorizon._clear_sections(false) with complete=off uses queue_free")
	Switches.set_test_args(PackedStringArray(["--pipe-warm-complete=on"]))
	var exit_mi := MeshInstance3D.new()
	dh.add_child(exit_mi)
	var st2 := DistantHorizon.SectionState.new()
	st2.key = Vector3i(2, 0, 0)
	st2.node = exit_mi
	dh._sections[Vector3i(2, 0, 0)] = st2
	var fl_pre_exit := FreeLater.waiting()
	dh.queue_free()
	await process_frame
	_check(FreeLater.waiting() == fl_pre_exit and not is_instance_valid(rst_mi) and not is_instance_valid(exit_mi),
		"DistantHorizon._exit_tree() uses queue_free and frees FreeLater-queued children cleanly with 0 orphans")
	FreeLater.step()
	_check(FreeLater.waiting() == 0, "FreeLater.step() skips already-freed DistantHorizon children cleanly")

	var av := Avatar.new()
	root.add_child(av)
	FreeLater.flush()
	var av_before := FreeLater.waiting()
	av._rebuild_body()
	_check(FreeLater.waiting() > av_before, "Avatar._rebuild_body routes in-tree old body nodes through FreeLater (%d -> %d)" % [av_before, FreeLater.waiting()])
	# Legacy off path uses queue_free instead of FreeLater.
	Switches.set_test_args(PackedStringArray(["--pipe-warm-complete=off"]))
	var av_off_before := FreeLater.waiting()
	av._rebuild_body()
	_check(FreeLater.waiting() == av_off_before, "Avatar._rebuild_body with complete=off uses queue_free")
	Switches.set_test_args(PackedStringArray(["--pipe-warm-complete=on"]))
	# Removing Avatar from tree sets _exiting=true; rebuilding while exiting or queued_for_deletion must not queue into FreeLater.
	root.remove_child(av)
	var av_ex_before := FreeLater.waiting()
	av._rebuild_body()
	_check(FreeLater.waiting() == av_ex_before, "Avatar._rebuild_body after _exit_tree() does not queue into FreeLater")
	root.add_child(av)
	av.queue_free()
	var av_qf_before := FreeLater.waiting()
	av._rebuild_body()
	_check(FreeLater.waiting() == av_qf_before, "Avatar._rebuild_body while is_queued_for_deletion() does not queue into FreeLater")
	await process_frame
	FreeLater.step()
	_check(FreeLater.waiting() == 0, "FreeLater.step() drains Avatar children cleanly after Avatar.queue_free()")
	FreeLater.on = fl_was

	# 5. RenderWarm complete FX/UI/rocket + world/terrain passes build exact live PSO signatures with 0 RenderReads fallbacks.
	Switches.set_test_args(PackedStringArray(["--pipe-warm-complete=on"]))
	var fb_arr_before := int(RenderReads.fallbacks.get("arrays", 0))
	var fb_img_before := int(RenderReads.fallbacks.get("image", 0))
	var fb_uni_before := int(RenderReads.fallbacks.get("uniforms", 0))
	var full_vp := SubViewport.new()
	var full_ctx := RenderWarm._new_item_ctx()
	var fx_n := RenderWarm._setup_complete_fx_ui_rocket(full_vp, full_ctx)
	var world_n := RenderWarm._setup_complete_world_terrain(full_vp, full_ctx)
	_check(fx_n >= 20 and world_n >= 18, "RenderWarm complete passes built FX (%d) and world (%d) surfaces" % [fx_n, world_n])
	_check(int(RenderReads.fallbacks.get("arrays", 0)) == fb_arr_before
		and int(RenderReads.fallbacks.get("image", 0)) == fb_img_before
		and int(RenderReads.fallbacks.get("uniforms", 0)) == fb_uni_before,
		"RenderWarm complete passes trigger 0 RenderReads sync fallbacks")
	var has_skel := false
	for ch: Node in full_vp.get_children():
		if ch is Skeleton3D:
			has_skel = true
	_check(has_skel, "RenderWarm complete world pass warms skinned Skeleton3D character_rig")

	# Scan the warmed SubViewport with StutterProbe._pipeline_spike_diag to prove every captured outback new_sig is present.
	if StutterProbe != null:
		var sp_probe: Node = StutterProbe.new()
		var sp_phases := {"pl_draw": 1}
		sp_probe.call("_pipeline_spike_diag", 1, sp_phases, full_vp)
		var seen_sigs: Dictionary = sp_probe.get("_seen_pipe_sigs") as Dictionary
		var required_sigs: Array[String] = [
			"billboard_icon_cut.gdshader|fmt0|sh0|mm",
			"billboard_icon_depth.gdshader|fmt0|sh0|mi",
			"machine_plumes.gdshader|fmt0|sh0|mmc",
			"fx_sprite_add.gdshader|fmt0|sh0|mmc",
			"fx_sprite.gdshader|fmt0|sh0|mmc",
			"StandardMaterial3D|fmt0|sh0|mmc",
			"rocket_sparks.gdshader|fmt0|sh0|mmc",
			"rocket_smoke.gdshader|fmt0|sh0|mmc",
			"plain_lit.gdshader|VNT|sh0|mi",
			"silo_shaft.gdshader|VNT|sh0|mi",
			"contact_shade.gdshader|VU+I|sh0|mmc",
			"contact_shade.gdshader|V+I|sh0|mmc",
			"robot_shadow.gdshader|VNTCUU2+CS+I+COMP|sh0|mm",
			"robot_shadow.gdshader|VNTCUU2+CS+I|sh0|mm",
			"robot_shadow.gdshader|VNTCU+I+COMP|sh0|mm",
			"robot_shadow.gdshader|VNTCU+I|sh0|mm",
			"robot_shadow.gdshader|VNTC+I|sh0|mm",
			"far_merged.gdshader|VC+I+COMP|sh1|mi",
			"far_merged.gdshader|VC+I+COMP|sh0|mi",
			"far_tree_crown.gdshader|VCU+I|sh1|mi",
			"far_tree_crown.gdshader|VCU+I|sh0|mi",
			"lod_solid.gdshader|VCU+I+COMP|sh0|mi",
			"lod_solid_masked.gdshader|VCU+I+COMP|sh0|mi",
			"lod_water.gdshader|VC+I+COMP|sh0|mi",
			"lod_water_masked.gdshader|VC+I+COMP|sh0|mi",
			"wire.gdshader|VNTC+I|sh1|mi",
		]
		for req: String in required_sigs:
			_check(seen_sigs.has(req), "RenderWarm complete SubViewport warms exact signature: %s" % req)
		var required_shaders: Array[String] = [
			"character_rig.gdshader",
			"terrain.gdshader",
			"terrain_shore.gdshader",
			"water.gdshader",
			"decorative.gdshader",
			"decorative_flat.gdshader",
			"decorative_sheet.gdshader",
			"decorative_grass.gdshader",
			"decorative_carpet.gdshader",
			"decorative_model.gdshader",
		]
		var all_sig_keys := "\n".join(PackedStringArray(seen_sigs.keys()))
		for rsh: String in required_shaders:
			_check(all_sig_keys.contains(rsh), "RenderWarm complete SubViewport warms omitted world shader: %s" % rsh)
		var sp_start: Variant = sp_probe.get("_start")
		if sp_start is Node and is_instance_valid(sp_start):
			(sp_start as Node).free()
		sp_probe.free()
	full_vp.free()

	# 6. Hot-path diagnostic & Probing counters stay accurate while suppressing mid-walk prints under --pipe-warm-complete=on;
	# legacy prints are restored when --pipe-warm-complete=off (exercised when --verify-legacy-prints is passed).
	var probe_was := Probing.on
	var ef_msgs_before := int(Probing.counts.get("v2_ef_msgs", 0))
	var dh_pal_before := int(Probing.counts.get("dh_palette", 0))
	Probing.on = true
	var ad := BeltV2Adapter.new()
	ad._ef_wait_note(250)
	ad._ef_wait_print = Time.get_ticks_msec() - 20000
	ad._ef_wait_note(350)
	_check(ad._ef_wait_n == 2 and ad.ef_wait_line().begins_with("[v2-efwait]")
		and int(Probing.counts.get("v2_ef_msgs", 0)) == ef_msgs_before + 2
		and int(Probing.prof.get("v2_ef_wait", 0)) >= 0,
		"BeltV2Adapter._ef_wait_note still records stats & Probing counters quietly when complete=on")
	# Exercise log_summary_once() shutdown summary path (quiet while empty; emits once when updates > 0).
	var ad_sum := BeltV2Adapter.new()
	ad_sum._ef_wait_note(180)
	ad_sum.counters["updates"] = 1
	_check(ad_sum.log_summary_once() and not ad_sum.log_summary_once(),
		"BeltV2Adapter.log_summary_once emits shutdown summary (including deferred [v2-efwait]) exactly once")
	var ia := InserterArms.new()
	ia._say_stretched("zz-test-ins", {"lengths": [0.5, 0.5]}, 1.25)
	_check(ia._stretched.has("zz-test-ins"), "InserterArms._say_stretched still tracks stretched prototype quietly when complete=on")
	ModelLibrary._note_step("zz-test.glb", "stage", Time.get_ticks_usec() - 25000)
	var dh_pal := DistantHorizon.new()
	var pal_protos := ProtoDB.new()
	dh_pal.enabled = true
	dh_pal.radius_chunks = 16
	dh_pal.palette_old = true
	dh_pal._build_palette(pal_protos, {})
	dh_pal._pal_timer = 99.0
	dh_pal._pal_tex_gen = -999
	dh_pal.refresh_palette_if_needed(pal_protos, {}, 1.0)
	_check(int(dh_pal.palette_stats[0]) == 1 and int(Probing.counts.get("dh_palette", 0)) == dh_pal_before + 1,
		"DistantHorizon.refresh_palette_if_needed still rebuilds palette & updates stats/Probing quietly when complete=on")

	if "--verify-legacy-prints" in OS.get_cmdline_user_args():
		Switches.set_test_args(PackedStringArray(["--pipe-warm-complete=off"]))
		ad._ef_wait_print = Time.get_ticks_msec() - 20000
		ad._ef_wait_note(450)
		ia._say_stretched("zz-test-ins-off", {"lengths": [0.5, 0.5]}, 1.35)
		ModelLibrary._note_step("zz-test-off.glb", "stage", Time.get_ticks_usec() - 25000)
		dh_pal._pal_timer = 99.0
		dh_pal._pal_tex_gen = -998
		dh_pal.refresh_palette_if_needed(pal_protos, {}, 1.0)
		_check(ad._ef_wait_n == 3 and ia._stretched.has("zz-test-ins-off") and int(dh_pal.palette_stats[0]) == 2,
			"legacy complete=off path records stats AND restores legacy prints")

	if ia._cards != null and is_instance_valid(ia._cards):
		ia._cards.free()
	ia.free()
	dh_pal.free()
	Probing.on = probe_was
	Switches.reset_cache()
