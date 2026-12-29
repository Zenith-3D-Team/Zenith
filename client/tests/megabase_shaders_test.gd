extends SceneTree
## Verifies the 5 ported shader & volumetric optimizations and their fallback switches:
##   1. --ao-deadzone-fix=off: AoZoom disables SSAO past Settings.SSAO_FADE (140 tiles) at 1440p/4K.
##   2. --volumetrics-halfres=off: half-res GodRays & Pollution SubViewports, depth downsample, Image reuse.
##   3. remote_fog.gd / remote_fog.gdshader: tiled 256x256 seamless noise_tex LUT with ALU fbm fallback.
##   4. --contact-shade-opt=off: flat TICKS = 1 mask quads, ContactShadeNative preserved, early_discard in shader.
##   5. lod_common.gdshaderinc: hill_normal computed in vertex() while preserving LOD_MASKED Early-Z.
## Run:
##   godot --headless --audio-driver Dummy --path client -s res://tests/megabase_shaders_test.gd

const Switches := preload("res://scripts/switches.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const AoZoom := preload("res://scripts/world/ao_zoom.gd")
const ContactShade := preload("res://scripts/world/contact_shade.gd")
const GroundHeight := preload("res://scripts/world/ground_height.gd")
const GodRays := preload("res://scripts/world/god_rays.gd")
const Pollution := preload("res://scripts/world/pollution.gd")
const RemoteFog := preload("res://scripts/world/remote_fog.gd")
const MoverRecords := preload("res://scripts/world/mover_records.gd")
const ModelTextures := preload("res://scripts/world/model_textures.gd")
const TextureStream48 := preload("res://scripts/world/texture_stream_48.gd")
const TestEnv := preload("res://tests/test_env.gd")

var fails := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	TestEnv.isolate("megabase-shaders-test")
	call_deferred("_run_all")


func _run_all() -> void:
	await process_frame
	_test_switches_registered()
	_test_ao_deadzone()
	_test_volumetrics_and_remote_fog()
	_test_exploration_mask()
	_test_contact_shade()
	_test_lod_common_hill_normal()
	_test_god_rays_rd_safety_and_texture_uploads()
	print("MEGABASE SHADERS FAILS: %d" % fails)
	TestEnv.clean()
	quit(1 if fails > 0 else 0)


func _has_discard(code: String) -> bool:
	var re := RegEx.new()
	re.compile("\\bdiscard\\s*;")
	return re.search(code) != null


func _test_switches_registered() -> void:
	for flag: String in ["--ao-deadzone-fix", "--contact-shade-opt", "--volumetrics-halfres"]:
		check(Switches.REGISTRY.has(flag), "Switches.REGISTRY has %s" % flag)
		check(bool(Switches.REGISTRY[flag]) == true, "%s default is true" % flag)


func _test_ao_deadzone() -> void:
	var orig_fix := AoZoom.deadzone_fix
	var env := Environment.new()
	env.ssao_enabled = true
	env.ssao_radius = 0.65
	env.ssao_intensity = 1.6
	var we := WorldEnvironment.new()
	we.environment = env
	var vp := SubViewport.new()
	vp.size = Vector2i(3840, 2160)
	var cam := Camera3D.new()
	cam.fov = 30.0
	cam.rotation_degrees = Vector3(-55.0, 0.0, 0.0)
	vp.add_child(we)
	vp.add_child(cam)
	var ao := AoZoom.new()
	ao.env = env
	vp.add_child(ao)
	root.add_child(vp)

	# 1. Close distance (~35 tiles < SSAO_FADE.y = 140t): SSAO stays on.
	cam.global_position = Vector3(0.0, 35.0 * sin(deg_to_rad(55.0)), 0.0)
	AoZoom.deadzone_fix = true
	ao._process(0.1)
	check(ao.ssao_on and ao.ssao_share > 0.5, "AoZoom keeps SSAO on at close distance (35t)")

	# 2. 4K zoomed-out past Settings.SSAO_FADE.y (148t > 140t): clamped off.
	cam.global_position = Vector3(0.0, 148.0 * sin(deg_to_rad(55.0)), 0.0)
	ao._pushed.clear()
	ao._process(0.1)
	check(not ao.ssao_on and ao.ssao_share == 0.0,
		"AoZoom 4K clamps SSAO off past Settings.SSAO_FADE.y (148t > 140t)")

	# 3. 1440p at 142t (> 140t): also clamped off.
	vp.size = Vector2i(2560, 1440)
	cam.global_position = Vector3(0.0, 142.0 * sin(deg_to_rad(55.0)), 0.0)
	ao._pushed.clear()
	ao._process(0.1)
	check(not ao.ssao_on and ao.ssao_share == 0.0,
		"AoZoom 1440p clamps SSAO off past Settings.SSAO_FADE.y (142t > 140t)")

	# 4. --ao-deadzone-fix=off parity at 4K 148t: tiles_per_pixel < SSAO_GONE so SSAO turns back on.
	vp.size = Vector2i(3840, 2160)
	cam.global_position = Vector3(0.0, 148.0 * sin(deg_to_rad(55.0)), 0.0)
	AoZoom.deadzone_fix = false
	ao._pushed.clear()
	ao._process(0.1)
	check(ao.ssao_share > 0.0 and ao.ssao_on,
		"--ao-deadzone-fix=off restores pure viewport-ratio SSAO at 4K 148t")

	AoZoom.deadzone_fix = orig_fix
	vp.free()


func _test_volumetrics_and_remote_fog() -> void:
	var orig_halfres := GodRays.halfres_enabled
	var orig_pol_hr := Pollution.halfres_enabled
	var orig_fog_nt := RemoteFog.use_noise_tex
	var orig_short := RemoteFog.short_uncharted_fog

	# 1. GodRays half-res SubViewport + composite + fallback.
	var vp := SubViewport.new()
	vp.size = Vector2i(1280, 720)
	var cam := Camera3D.new()
	cam.current = true
	vp.add_child(cam)
	GodRays.halfres_enabled = true
	var gr := GodRays.new()
	vp.add_child(gr)
	root.add_child(vp)
	gr.set_forced_strength(0.75)
	var atmo := {
		"sun_dir": Vector3(0.3, 0.6, -0.7).normalized(),
		"sun_color": Color.WHITE,
		"ambient_color": Color(0.5, 0.5, 0.6),
		"sun_strength": 1.0,
		"twilight": 0.0,
		"scene_light": Vector2.ONE,
		"light_scale": 1.0,
	}
	gr.update(atmo, 0.016)
	var gr_node := gr.get_node_or_null("GodRays") as MeshInstance3D
	var gr_comp := gr.get_node_or_null("GodRaysComposite") as MeshInstance3D
	var gr_sub := gr.halfres_viewport()
	check(gr_node != null and gr_node.material_override != null, "GodRays node & material_override kept")
	check(gr_sub != null and gr_comp != null, "GodRays creates half-res SubViewport and composite quad")
	if gr_sub != null:
		check(gr_sub.size == Vector2i(640, 360), "GodRays SubViewport tracks half resolution (640x360)")
		var gr_mat := gr_node.material_override as ShaderMaterial
		check(gr_node.visible and not gr_comp.visible
			and gr_sub.render_target_update_mode == SubViewport.UPDATE_DISABLED
			and not bool(gr_mat.get_shader_parameter("use_half_depth")),
			"GodRays falls back cleanly to full-res quad when half-depth RD texture is unavailable")

	var gr_sh := load("res://shaders/god_rays.gdshader") as Shader
	check(gr_sh != null and gr_sh.code.contains("half_depth_tex") and gr_sh.code.contains("sample_scene_depth"),
		"god_rays.gdshader exposes half_depth_tex and sample_scene_depth")

	GodRays.halfres_enabled = false
	var gr_full := GodRays.new()
	vp.add_child(gr_full)
	check(gr_full.halfres_viewport() == null and (gr_full.get_node("GodRays") as MeshInstance3D).mesh != null,
		"--volumetrics-halfres=off restores full-res GodRays quad")

	# 2. Pollution half-res SubViewport + PollutionNative + scratch Image reuse in _write().
	Pollution.halfres_enabled = true
	var pol := Pollution.new()
	pol._cache_enabled = false
	vp.add_child(pol)
	var smog_node := pol.get_node_or_null("Smog") as MeshInstance3D
	var smog_sub := pol.get_node_or_null("SmogHalfRes") as SubViewport
	var smog_comp := pol.get_node_or_null("SmogComposite") as MeshInstance3D
	check(smog_node != null and smog_node.material_override != null, "Pollution keeps Smog node & material_override")
	check(smog_sub != null and smog_comp != null, "Pollution creates SmogHalfRes SubViewport and SmogComposite")
	check(pol._levels != null and pol._levels.get_class() == "PollutionNative",
		"Pollution preserves 0.3.3 PollutionNative instance")
	var smog_sh := load("res://shaders/smog.gdshader") as Shader
	check(smog_sh != null and smog_sh.code.contains("half_depth_tex") and smog_sh.code.contains("sample_scene_depth"),
		"smog.gdshader exposes half_depth_tex and sample_scene_depth")

	pol._strength = 0.8
	pol._volumetric = true
	pol._levels.set_levels({Vector2i.ZERO: Vector2(0.4, 0.9)}, {Vector2i.ZERO: Vector2(0.4, 0.9)})
	pol._write()
	check(pol._image != null and pol._texture != null, "Pollution allocates _image and _texture on _write()")
	var tex_img0: Image = pol._texture.get_image()
	check(tex_img0 != null and tex_img0 != pol._image,
		"Pollution._write() uploads immutable duplicate Image instead of sharing mutable _image")
	var px0: Color = pol._image.get_pixel(0, 0)
	pol._levels.set_levels(
		{Vector2i.ZERO: Vector2(0.4, 0.9), Vector2i(1, 0): Vector2(0.2, 0.5)},
		{Vector2i.ZERO: Vector2(0.4, 0.9), Vector2i(1, 0): Vector2(0.2, 0.5)}
	)
	pol._write()
	var px1: Color = pol._image.get_pixel(1, 0)
	check(px0.a > 0.5 and px0.g > 0.5 and px1.g > 0.3,
		"Pollution._write() preserves PollutionNative writes across updates")
	pol.update(Vector2.ZERO, 0.2, 0.016, atmo)
	var pol_mat := smog_node.material_override as ShaderMaterial
	check(smog_node.visible and not smog_comp.visible
		and smog_sub.render_target_update_mode == SubViewport.UPDATE_DISABLED
		and not bool(pol_mat.get_shader_parameter("use_half_depth")),
		"Pollution falls back cleanly to full-res quad when half-depth RD texture is unavailable")

	Pollution.halfres_enabled = false
	var pol_full := Pollution.new()
	vp.add_child(pol_full)
	check(pol_full.get_node_or_null("SmogHalfRes") == null and (pol_full.get_node("Smog") as MeshInstance3D).mesh != null,
		"--volumetrics-halfres=off restores full-res Smog quad")

	# 3. RemoteFog tiled noise texture + ALU fbm fallback.
	var orig_plain := RemoteFog.plain_uncharted_fog
	var orig_smooth := RemoteFog.smooth_uncharted_fog
	var orig_projected := RemoteFog.projected_uncharted_fog
	RemoteFog.smooth_uncharted_fog = false
	RemoteFog.projected_uncharted_fog = false
	RemoteFog.use_noise_tex = true
	RemoteFog.short_uncharted_fog = false
	var rf := RemoteFog.new()
	vp.add_child(rf)
	var rf_mat := (rf.get_node("RemoteFog") as MeshInstance3D).material_override as ShaderMaterial
	var nt: Variant = rf_mat.get_shader_parameter("noise_tex")
	check(nt is Texture2D and (nt as Texture2D).get_width() == 256, "RemoteFog binds 256x256 seamless noise_tex")
	check(bool(rf_mat.get_shader_parameter("use_noise_tex")) == true, "RemoteFog sets use_noise_tex = true")
	check(rf_mat.get_shader_parameter("canopy_mist") == true, "default mist uses surface height and weather drift")
	check(rf_mat.get_shader_parameter("chart_size") == float(RemoteFog.SIZE), "fog sends the chart extent")
	check(rf_mat.get_shader_parameter("full_chunk_mist") == true, "default ground fade spans one chunk")
	RemoteFog.short_uncharted_fog = true
	var compact := RemoteFog.new()
	vp.add_child(compact)
	check(compact._material.get_shader_parameter("full_chunk_mist") == false and
		compact._material.get_shader_parameter("canopy_mist") == true,
		"short retains the original ground fade and treetop response")
	RemoteFog.short_uncharted_fog = orig_short
	RemoteFog.plain_uncharted_fog = true
	var plain := RemoteFog.new()
	vp.add_child(plain)
	check(plain._groves == null and plain._material.get_shader_parameter("canopy_mist") == true,
		"plain keeps wind and terrain-aware mist without decorative treetops")
	RemoteFog.plain_uncharted_fog = false
	RemoteFog.projected_uncharted_fog = true
	var projected := RemoteFog.new()
	vp.add_child(projected)
	check(projected._groves == null and projected._material.get_shader_parameter("canopy_mist") == false and
		projected._material.get_shader_parameter("wisps") == true, "projected mode retains the ground-plane wisps")
	RemoteFog.projected_uncharted_fog = false
	var rf_sh := load("res://shaders/remote_fog.gdshader") as Shader
	check(rf_sh != null and rf_sh.code.contains("texture(noise_tex") and rf_sh.code.contains("fbm("),
		"remote_fog.gdshader provides both sampled noise_tex and fbm fallback")

	RemoteFog.use_noise_tex = false
	RemoteFog.smooth_uncharted_fog = true
	var rf_old := RemoteFog.new()
	vp.add_child(rf_old)
	var rf_old_mat := (rf_old.get_node("RemoteFog") as MeshInstance3D).material_override as ShaderMaterial
	check(bool(rf_old_mat.get_shader_parameter("use_noise_tex")) == false,
		"--volumetrics-halfres=off disables noise_tex in RemoteFog")
	check(rf_old_mat.get_shader_parameter("wisps") == false and rf_old_mat.get_shader_parameter("canopy_mist") == false,
		"smooth exploration fog keeps broad banks only")
	RemoteFog.plain_uncharted_fog = orig_plain
	RemoteFog.smooth_uncharted_fog = orig_smooth
	RemoteFog.projected_uncharted_fog = orig_projected

	GodRays.halfres_enabled = orig_halfres
	Pollution.halfres_enabled = orig_pol_hr
	RemoteFog.use_noise_tex = orig_fog_nt
	vp.free()


class FogWorld extends Node3D:
	var chunks := {}
	var surface_index := 1

	func has_ground() -> bool:
		return true


class ChartBridge extends RefCounted:
	var world_ready := false
	var lod_supported := false


class ChartModel extends RefCounted:
	var map_chart_same := false
	var map_chart_preserved := false
	var map_charts := {}
	var surface := 1
	var requests := []

	func shown_surface() -> int:
		return surface

	func request_map(lo: Vector2i, hi: Vector2i, res: int) -> void:
		requests.append([lo, hi, res])


func _test_exploration_mask() -> void:
	var dh = load("res://scripts/world/distant_horizon.gd").new()
	var world := FogWorld.new()
	var orig_plain := RemoteFog.plain_uncharted_fog
	var orig_smooth := RemoteFog.smooth_uncharted_fog
	var orig_projected := RemoteFog.projected_uncharted_fog
	var orig_old := RemoteFog.old_uncharted_fog
	var orig_black := RemoteFog.black_uncharted_fog
	RemoteFog.plain_uncharted_fog = false
	RemoteFog.smooth_uncharted_fog = false
	RemoteFog.projected_uncharted_fog = false
	RemoteFog.old_uncharted_fog = false
	RemoteFog.black_uncharted_fog = false
	var orig_muted := RemoteFog.muted_uncharted_fog
	RemoteFog.muted_uncharted_fog = true
	var muted := RemoteFog.new()
	root.add_child(muted)
	check(muted._material.get_shader_parameter("clear_crowns") == false and
		muted._grove_material.get_shader_parameter("clear_crowns") == false,
		"muted restores the previous crowns in both fog passes")
	muted.free()
	RemoteFog.muted_uncharted_fog = false
	var fog := RemoteFog.new()
	root.add_child(fog)
	check(fog._material.get_shader_parameter("clear_crowns") == true and
		fog._grove_material.get_shader_parameter("clear_crowns") == true,
		"default raises both real and decorative treetop visibility")
	RemoteFog.muted_uncharted_fog = orig_muted
	fog.distant_horizon = dh
	fog.world = world
	world.chunks[Vector2i(1, 0)] = world
	var params := RemoteFog.FOG_SHADER.get_shader_uniform_list().map(func(u: Dictionary) -> String: return str(u["name"]))
	check(params.has("previous_seen") and params.has("exploration") and params.has("horizon") and params.has("wisps"),
		"exploration and radar variants compile in Godot")
	# A uniform named size shadows ground_height.gdshaderinc's ivec2 size on Forward+.
	check(params.has("chart_size") and params.has("canopy_mist") and not params.has("size"),
		"chart extent cannot shadow the ground-height shader's texture size")
	var bridge := ChartBridge.new()
	bridge.world_ready = true
	fog.await_chart(bridge)
	fog.update(false, Vector2.ZERO)
	check(not fog.exploring() and fog.seen(Vector2.ZERO), "a bridge that sends no chart (before 0.3.0) leaves the world uncovered")
	bridge.lod_supported = true
	fog.await_chart(bridge)
	fog.update(false, Vector2.ZERO)
	check(fog.exploring() and not fog.seen(Vector2.ZERO), "awaiting chart cannot flash ground")
	var groves := fog._groves
	check(groves.visible and fog._grove_material.render_priority > fog._material.render_priority,
		"Nauvis treetops draw over the opaque mist")
	var batch := groves.multimesh
	for other in [{"planet": "vulcanus"}, {"surface": "test-lab"}, {"pf": 3}]:
		fog.reset(other)
		fog.expect_chart = true
		fog.update(false, Vector2.ZERO)
		check(not groves.visible, "Nauvis groves stay off other surfaces")
	fog.reset({"planet": "nauvis"})
	fog.expect_chart = true
	fog.update(false, Vector2.ZERO)
	check(groves.visible and groves.multimesh == batch, "returning to Nauvis reuses the same grove batch")
	for bad in [[0, 0, 1, 0, 12, 8], [0, 0, 2, 0, 1, 1], [0, 0, 1.5], [0, "0", 1], [0, 0], {}]:
		fog.reset({"si": 1, "x": 0, "y": 0, "fog": bad})
		check(fog._chart_edits.is_empty(), "reject malformed arrival chart without applying any prefix")
	fog.reset({"si": 2, "x": 0, "y": 0, "fog": [0, 0, 1]})
	check(fog._chart_edits.is_empty(), "other surfaces cannot seed visibility")
	fog.reset({"si": 1, "x": -1, "y": 0, "fog": [0.0, -16.0, 1.0, 0.0, 1.0, 1.0]})
	fog.expect_chart = true
	fog.update(false, Vector2.ZERO)
	check(not dh._charted_known and fog.seen(Vector2(32.0, 1.0)) and fog.seen(Vector2(-512.0, 1.0))
		and not fog.seen(Vector2.ZERO), "verified initial chart works before lodm and uses negative chunk floors")
	fog.reset()
	fog.expect_chart = true
	fog.update(false, Vector2.ZERO)
	check(not fog.seen(Vector2(32.0, 1.0)), "a legacy welcome does not inherit the previous chart")
	fog.reset({"si": 1, "x": 0, "y": 0, "fog": [0, 1, 1]})
	fog.expect_chart = true
	fog.update(false, Vector2.ZERO)
	var first := {"t": "lodm", "q": 1, "part": 1, "parts": 2, "w": [[0, -1, 2]]}
	dh.handle(first)
	dh.handle(first)
	fog.update(false, Vector2.ZERO)
	check(not dh._charted_known and not fog.seen(Vector2.ZERO) and fog.seen(Vector2(32.0, 1.0)),
		"duplicate chart page cannot reveal a partial map or erase the verified preview")
	dh.handle({"t": "lodm", "q": 1, "part": 2, "parts": 2, "w": [[-1, -2, 2]]})
	fog.update(false, Vector2.ZERO)
	check(fog._image.get_pixelv(Vector2i(1, 0) - fog._origin).r < 0.5,
		"streamed ground alone must never reveal an uncharted chunk")
	check(fog.seen(Vector2(-0.1, 0.0)) and not fog.seen(Vector2(32.0, 1.0)),
		"fog hides unknown objects at the exact edge of a chart run")
	check(fog._reveal < 1.0 and fog.seen(Vector2(-64.0, -32.0)), "new terrain eases out of mist")
	check(fog._grove_material.get_shader_parameter("seen_texture") == fog._texture and
		fog._grove_material.get_shader_parameter("previous_seen") == fog._previous and
		is_equal_approx(float(fog._grove_material.get_shader_parameter("reveal")), fog._reveal),
		"groves follow both chart textures and their reveal fade")
	var rev := fog.exploration_revision
	fog.update(false, Vector2.ZERO)
	check(fog.exploration_revision == rev, "stable chart does not upload again")
	var model := ChartModel.new()
	fog.model = model
	var c := Vector2i(1, 0)
	model.map_charts[c] = null
	fog.chart_changed(c)
	# (Charted: chunks -2 and -1 of row -1, -1 of row 0. The character stands in chunk -1, 0.)
	fog.refresh_frontier(Vector2(-0.5, 0.0), 0.05)
	check(model.requests.is_empty(), "the bridge gets a moment to explore the chunk just entered")
	fog.refresh_frontier(Vector2(-0.5, 0.0), 0.1)
	fog.refresh_frontier(Vector2(-0.5, 0.0), 0.1)
	check(model.requests == [[Vector2i(-3, -2), Vector2i(1, 2), 32]], "then the ground ahead is asked for once (%s)" % [model.requests])
	for i in 200:
		fog.refresh_frontier(Vector2(-0.5, 0.0), 0.1)
	check(model.requests.size() in [5, 6], "seldom while nothing comes: %d questions in 20 s" % model.requests.size())
	fog.reveal_radius = 0
	fog.refresh_frontier(Vector2(-33.0, 0.0), 0.2)
	check(model.requests[-1] == [Vector2i(-2, 0), Vector2i(-2, 0), 32], "another chunk entered: at once, only what is not explored")
	var asked: int = model.requests.size()
	fog.refresh_frontier(Vector2(-0.5, 0.0), 0.2)
	check(model.requests.size() == asked, "explored ground is not asked for")
	fog.reveal_radius = 2
	model.surface = 2
	model.map_chart_same = true
	fog.chart_changed(c)
	fog.update(false, Vector2.ZERO)
	check(not fog.seen(Vector2(33, 0)), "foreign surface and null charts cannot grant visibility")
	model.surface = 1
	fog.chart_changed(c)
	fog.update(false, Vector2.ZERO)
	check(fog.seen(Vector2(33, 0)), "same-stamp reply confirms discovery without waiting for a full chart")
	model.map_chart_same = false
	fog.chart_changed(c)
	fog.update(false, Vector2.ZERO)
	check(not fog.seen(Vector2(33, 0)), "unknown immediately replaces a formerly visible chart")
	fog.model = null
	fog.world = null
	fog.update(true, Vector2.ZERO)
	check(fog.exploring() and not fog.seen(Vector2(33, 0)), "entering remote view awaits coverage under mist")
	fog.handle({"t": "cov", "si": 1, "l": [3, 0, 0]})
	fog.update(true, Vector2.ZERO)
	check(not fog.exploring() and fog.hiding() and fog.seen(Vector2(100, 1)) and not fog.seen(Vector2.ZERO),
		"remote radar uses its own visibility")
	check(not groves.visible, "radar coverage never draws decorative treetops")
	fog.update(false, Vector2.ZERO, true)
	check(not groves.visible, "space has no treetops")
	check(not fog._quad.visible and fog.seen(Vector2.ZERO), "space skips both masks")
	fog.update(false, Vector2.ZERO)
	check(fog._reveal == 1.0 and not fog.seen(Vector2(100, 1)), "no blending from radar mask")
	dh.map_old = true
	dh._charted = {Vector2i(300, -201): true}
	fog.update(false, Vector2(9600, -6410))
	check(groves.visible and groves.multimesh == batch and
		fog._grove_material.get_shader_parameter("origin_chunk") == Vector2(fog._origin),
		"the treetop draw follows a chart recenter without rebuilding")
	check(fog.seen(Vector2(9601, -6410)) and not fog.seen(Vector2.ZERO) and fog._reveal == 1.0,
		"legacy chart and recentring cannot reuse the previous texture")
	fog.reset()
	fog.world = world
	RemoteFog.black_uncharted_fog = true
	fog.update(false, Vector2.ZERO)
	check(not fog.exploring() and fog._quad.visible and fog._image.get_pixelv(c - fog._origin).r > 0.5,
		"black compatibility still unions loaded ground")
	RemoteFog.old_uncharted_fog = true
	fog.update(false, Vector2.ZERO)
	check(not fog._quad.visible, "old compatibility leaves normal view uncovered")
	RemoteFog.plain_uncharted_fog = orig_plain
	RemoteFog.smooth_uncharted_fog = orig_smooth
	RemoteFog.projected_uncharted_fog = orig_projected
	RemoteFog.old_uncharted_fog = orig_old
	RemoteFog.black_uncharted_fog = orig_black
	fog.free()
	world.free()
	dh.free()


func _test_contact_shade() -> void:
	var orig_opt := ContactShade.opt_enabled
	var orig_gh := GroundHeight._on
	check(ContactShade.FLAT_TICKS == 1, "ContactShade.FLAT_TICKS == 1")
	check(ContactShade.TICKS == 8, "ContactShade.TICKS == 8")

	# Flat ground vs hills quad mesh subdivision.
	ContactShade.opt_enabled = true
	GroundHeight._on = false
	var q_flat := ContactShade.quad_mesh()
	check(q_flat.surface_get_array_index_len(0) == 6, "flat ground uses FLAT_TICKS = 1 quad (6 indices)")
	GroundHeight._on = true
	var q_hill := ContactShade.quad_mesh()
	check(q_hill.surface_get_array_index_len(0) == 8 * 8 * 6, "hills use TICKS = 8 quad (384 indices)")
	GroundHeight._on = false
	ContactShade.opt_enabled = false
	var q_off := ContactShade.quad_mesh()
	check(q_off.surface_get_array_index_len(0) == 8 * 8 * 6, "--contact-shade-opt=off restores TICKS = 8 quad")

	# Ring mesh stays TICKS = 8 (36 * 6 indices) for UI parity.
	var r_mesh := ContactShade.ring_mesh()
	check(r_mesh.surface_get_array_index_len(0) == 36 * 6, "ring_mesh keeps 36 * 6 indices")

	# ContactShadeNative prepare + apply_prepared preserves native path and syncs quad_mesh().
	check(ContactShade._native() != null, "ContactShadeNative preserved")
	ContactShade.opt_enabled = true
	GroundHeight._on = false
	var mask_region := Rect2(-0.8, -0.8, 1.6, 1.6)
	var entries: Array = []
	ContactShade._add_mask(entries, mask_region, 0, Transform3D.IDENTITY, [0.7, 0.4, true], true)
	var prep := ContactShade.prepare(entries)
	check(not prep.empty and prep.mask_count == 1, "ContactShade.prepare packs mask via ContactShadeNative")
	var parent := Node3D.new()
	var cs_node := ContactShade.apply_prepared(parent, null, prep)
	var mask_node := cs_node.get_node_or_null("ContactMasks") as MultiMeshInstance3D if cs_node != null else null
	check(mask_node != null and mask_node.multimesh.mesh == q_flat,
		"apply_prepared installs 1x1 flat quad_mesh on ContactMasks")
	GroundHeight._on = true
	ContactShade.apply_prepared(parent, cs_node, prep)
	check(mask_node != null and mask_node.multimesh.mesh == q_hill,
		"apply_prepared updates ContactMasks mesh when GroundHeight._on changes")
	parent.free()

	# Contact shade early discard shader flag.
	var cs_shader := load("res://shaders/contact_shade.gdshader") as Shader
	check(cs_shader != null and cs_shader.code.contains("early_discard")
		and cs_shader.code.contains("textureLod(mask_atlas") and _has_discard(cs_shader.code),
		"contact_shade.gdshader exposes early_discard and textureLod")
	ContactShade.opt_enabled = true
	var cs_mat := ContactShade.material()
	check(bool(cs_mat.get_shader_parameter("early_discard")) == true, "ContactShade.material sets early_discard = true")

	ContactShade.opt_enabled = orig_opt
	GroundHeight._on = orig_gh


func _test_lod_common_hill_normal() -> void:
	var inc := load("res://shaders/lod_common.gdshaderinc") as ShaderInclude
	check(inc != null, "loaded lod_common.gdshaderinc")
	if inc == null:
		return
	check(inc.code.contains("varying vec3 hill_normal;"), "lod_common declares hill_normal varying")
	check(inc.code.contains("hill_normal = (vkind == 3) ? ground_n(world_pre.xz)"),
		"lod_common computes hill_normal in vertex()")
	check(inc.code.contains("vec3 gn = normalize(hill_normal);"),
		"lod_common reads normalized hill_normal in fragment()")
	var frag_idx := inc.code.find("void fragment()")
	check(frag_idx >= 0 and not inc.code.substr(frag_idx).contains("ground_n("),
		"lod_common fragment() no longer calls ground_n()")
	check(inc.code.contains("#ifdef LOD_MASKED") and inc.code.contains("preserve hardware Early-Z"),
		"lod_common preserves 0.3.3 LOD_MASKED Early-Z blocks")


func _test_god_rays_rd_safety_and_texture_uploads() -> void:
	# 1. god_rays.gd: RD RIDs only freed on render thread via call_on_render_thread / _render_callback,
	#    and resize replaces out_tex.texture_rd_rid before freeing old_tex.
	var gr_src := FileAccess.get_file_as_string("res://scripts/world/god_rays.gd")
	check(gr_src.contains("RenderingServer.call_on_render_thread(HalfResDepthEffect._free_rd_rt.bind("),
		"god_rays.gd schedules RD cleanup on the render thread via call_on_render_thread")
	check(gr_src.contains("RenderingServer.call_on_render_thread(_free_rids_rt.bind("),
		"god_rays.gd NOTIFICATION_PREDELETE schedules static RD cleanup on the render thread")
	check(not gr_src.contains("eff._free_rd()"),
		"god_rays.gd release_halfres_depth no longer frees RD RIDs directly on the main thread")
	var resize_idx := gr_src.find("var new_tex := rd.texture_create(")
	var assign_idx := gr_src.find("out_tex.texture_rd_rid = new_tex", maxi(0, resize_idx))
	var free_idx := gr_src.find("rd.free_rid(old_tex)", maxi(0, assign_idx))
	check(resize_idx >= 0 and assign_idx > resize_idx and free_idx > assign_idx,
		"god_rays.gd resize creates new_tex and updates out_tex.texture_rd_rid before freeing old_tex")
	check(gr_src.contains("rd.texture_is_valid(") and gr_src.contains("rd.compute_pipeline_is_valid("),
		"god_rays.gd validates RD texture/pipeline RIDs before freeing")

	# Runtime lifecycle test for HalfResDepthEffect (headless-safe).
	var eff := GodRays.HalfResDepthEffect.new()
	check(not eff.has_output(), "HalfResDepthEffect starts with has_output() == false")
	eff.request_free()
	check(not eff.enabled and eff._disposed and not eff.has_output(),
		"HalfResDepthEffect.request_free() disables, marks disposed, and clears output")

	# 2. MoverRecords: 0-row upload safely no-ops; repeated uploads emit distinct Images & handle growth.
	var mr := MoverRecords.new()
	mr._upload()
	check(mr.texture == null, "MoverRecords._upload() with 0 rows safely skips empty ImageTexture")
	var s0 := mr.alloc()
	mr._dirty = true
	mr._upload()
	var img_a: Image = mr._image
	var tex_a: ImageTexture = mr.texture
	check(img_a != null and not img_a.is_empty() and tex_a != null,
		"MoverRecords._upload() creates valid Image and ImageTexture once allocated")
	mr._dirty = true
	mr._upload()
	var img_b: Image = mr._image
	check(img_b != null and img_b != img_a and mr.texture == tex_a,
		"MoverRecords._upload() uses a fresh Image per upload without mutating the prior render-thread Image")
	var h_before := tex_a.get_height()
	mr.reserve(MoverRecords.PER_ROW * (h_before + 2))
	mr._dirty = true
	mr._upload()
	check(mr.texture != tex_a and mr.texture != null and mr.texture.get_height() > h_before,
		"MoverRecords._upload() recreates ImageTexture cleanly when row count grows")
	mr.release(s0)

	# 3. ModelTextures & TextureStream48: null/empty Images never reach ImageTexture.create_from_image / set_image.
	check(ModelTextures._texture(null, null, [1.0, false], false) == null,
		"ModelTextures._texture(null) returns null cleanly")
	check(ModelTextures._texture(Image.new(), null, [1.0, false], false) == null,
		"ModelTextures._texture(empty Image) returns null cleanly")
	var ts := TextureStream48.new()
	var base_img := Image.create_empty(8, 8, false, Image.FORMAT_RGBA8)
	var base_tex := ImageTexture.create_from_image(base_img)
	ts.track("empty-test", base_tex, Vector2.ZERO, Image.new())
	check(not ts.evict_mip0("empty-test", 1),
		"TextureStream48.evict_mip0 ignores empty full_image instead of calling set_image")

