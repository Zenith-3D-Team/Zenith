extends Node3D
## Volumetric God rays (Settings > Graphics > God rays, shaders/god_rays.gdshader): an additive
## full-screen pass at priority 4 (over volumetric Smog at 3, under RemoteFog at 5) that casts
## sunbeams through gaps in the active cloud layer (Zenith's built-in clouds or a look's
## `cloud_field`), trees, buildings, and polluted smog. Hidden with no GPU cost when turned off,
## in deep night, with zero sun strength, or on a space platform.

const Settings := preload("res://scripts/menu/settings.gd")
const OwnWorld := preload("res://scripts/world/own_world.gd")
const PlanetSky := preload("res://scripts/world/sky.gd")
const SHADER := preload("res://shaders/god_rays.gdshader")
const Switches := preload("res://scripts/switches.gd")
const PRIORITY := 4
## --volumetrics-halfres=off: renders volumetric God rays & Smog at full resolution directly in the main viewport.
static var halfres_enabled: bool = Switches.on("--volumetrics-halfres")

const _COMP_SHADER_CODE := """shader_type spatial;
render_mode unshaded, blend_premul_alpha, depth_draw_never, depth_test_disabled, cull_disabled, fog_disabled, shadows_disabled;
uniform sampler2D tex : filter_linear, repeat_disable;
void vertex() {
	POSITION = vec4(VERTEX.xy, 1.0, 1.0);
}
void fragment() {
	vec4 c = texture(tex, SCREEN_UV);
	if (max(c.r, max(c.g, c.b)) < 0.0005) {
		discard;
	}
	ALBEDO = c.rgb;
	ALPHA = 0.0;
}
"""
static var _comp_shader: Shader

var _quad := MeshInstance3D.new()
var _full_quad_mesh: QuadMesh
var _material := ShaderMaterial.new()
var _vp: SubViewport
var _vp_cam: Camera3D
var _vp_quad: MeshInstance3D
var _comp_quad: MeshInstance3D
var _comp_mat: ShaderMaterial
var _setting_strength := 0.5
var _forced_strength := -1.0
var _strength := 0.5
var _cloud_cache := {}


class HalfResDepthEffect:
	extends CompositorEffect

	const _COMPUTE_SRC := """#version 450
layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;
layout(set = 0, binding = 0) uniform sampler2D src_depth;
layout(r32f, set = 0, binding = 1) uniform writeonly image2D dst_depth;
layout(push_constant, std430) uniform Params {
	ivec2 src_size;
	ivec2 dst_size;
} p;
void main() {
	ivec2 gid = ivec2(gl_GlobalInvocationID.xy);
	if (gid.x >= p.dst_size.x || gid.y >= p.dst_size.y) {
		return;
	}
	ivec2 base = min(gid * 2, p.src_size - ivec2(1));
	float d = texelFetch(src_depth, base, 0).r;
	imageStore(dst_depth, gid, vec4(d, 0.0, 0.0, 0.0));
}
"""
	var out_tex := Texture2DRD.new()
	var _shader: RID
	var _pipeline: RID
	var _sampler: RID
	var _dst_tex: RID
	var _dst_size := Vector2i.ZERO
	var _failed := false
	var _disposed := false
	var _has_output := false

	func _init() -> void:
		effect_callback_type = CompositorEffect.EFFECT_CALLBACK_TYPE_POST_OPAQUE
		needs_motion_vectors = false
		needs_normal_roughness = false

	func has_output() -> bool:
		return _has_output and not _disposed

	func _notification(what: int) -> void:
		if what == NOTIFICATION_PREDELETE:
			_disposed = true
			_has_output = false
			if not _dst_tex.is_valid() and not _pipeline.is_valid() and not _shader.is_valid() and not _sampler.is_valid():
				return
			if RenderingServer.get_rendering_device() == null:
				return
			RenderingServer.call_on_render_thread(_free_rids_rt.bind(out_tex, _dst_tex, _pipeline, _shader, _sampler))

	static func _free_rids_rt(tex_rd: Texture2DRD, dst_tex: RID, pipeline: RID, shader: RID, sampler: RID) -> void:
		if tex_rd != null:
			tex_rd.texture_rd_rid = RID()
		var rd := RenderingServer.get_rendering_device()
		if rd == null:
			return
		if dst_tex.is_valid() and rd.texture_is_valid(dst_tex):
			rd.free_rid(dst_tex)
		if pipeline.is_valid() and rd.compute_pipeline_is_valid(pipeline):
			rd.free_rid(pipeline)
		if shader.is_valid():
			rd.free_rid(shader)
		if sampler.is_valid():
			rd.free_rid(sampler)

	## Schedules RD resource cleanup on the render thread (safe to call from the main thread).
	func request_free() -> void:
		enabled = false
		_disposed = true
		_has_output = false
		if RenderingServer.get_rendering_device() == null:
			if out_tex != null:
				out_tex.texture_rd_rid = RID()
			_dst_tex = RID()
			_pipeline = RID()
			_shader = RID()
			_sampler = RID()
			_dst_size = Vector2i.ZERO
			return
		RenderingServer.call_on_render_thread(HalfResDepthEffect._free_rd_rt.bind(self))

	## Runs on the render thread via RenderingServer.call_on_render_thread, keeping `eff` alive until freed.
	static func _free_rd_rt(eff: HalfResDepthEffect) -> void:
		if eff == null:
			return
		eff._has_output = false
		var tex_rd := eff.out_tex
		var dst_tex := eff._dst_tex
		var pipeline := eff._pipeline
		var shader := eff._shader
		var sampler := eff._sampler
		eff._dst_tex = RID()
		eff._pipeline = RID()
		eff._shader = RID()
		eff._sampler = RID()
		eff._dst_size = Vector2i.ZERO
		_free_rids_rt(tex_rd, dst_tex, pipeline, shader, sampler)

	func _ensure_pipeline(rd: RenderingDevice) -> bool:
		if _pipeline.is_valid():
			return true
		if _failed:
			return false
		var src := RDShaderSource.new()
		src.language = RenderingDevice.SHADER_LANGUAGE_GLSL
		src.source_compute = _COMPUTE_SRC
		var spirv := rd.shader_compile_spirv_from_source(src)
		if spirv == null or not spirv.compile_error_compute.is_empty():
			_failed = true
			return false
		_shader = rd.shader_create_from_spirv(spirv)
		if not _shader.is_valid():
			_failed = true
			return false
		_pipeline = rd.compute_pipeline_create(_shader)
		var ss := RDSamplerState.new()
		ss.mag_filter = RenderingDevice.SAMPLER_FILTER_NEAREST
		ss.min_filter = RenderingDevice.SAMPLER_FILTER_NEAREST
		_sampler = rd.sampler_create(ss)
		return _pipeline.is_valid()

	func _render_callback(p_type: int, p_render_data: RenderData) -> void:
		if p_type != CompositorEffect.EFFECT_CALLBACK_TYPE_POST_OPAQUE or not enabled or _disposed:
			return
		var rd := RenderingServer.get_rendering_device()
		if rd == null:
			return
		var buffers := p_render_data.get_render_scene_buffers() as RenderSceneBuffersRD
		if buffers == null:
			return
		if buffers.get_msaa_3d() != RenderingServer.VIEWPORT_MSAA_DISABLED:
			_has_output = false
			if out_tex != null:
				out_tex.texture_rd_rid = RID()
			var old_tex := _dst_tex
			_dst_tex = RID()
			_dst_size = Vector2i.ZERO
			if old_tex.is_valid() and rd.texture_is_valid(old_tex):
				rd.free_rid(old_tex)
			return
		if not _ensure_pipeline(rd):
			return
		var src_size: Vector2i = buffers.get_internal_size()
		if src_size.x <= 0 or src_size.y <= 0:
			return
		var dst_size := Vector2i(maxi(1, src_size.x >> 1), maxi(1, src_size.y >> 1))
		if dst_size != _dst_size or not _dst_tex.is_valid():
			var old_tex := _dst_tex
			var tf := RDTextureFormat.new()
			tf.width = dst_size.x
			tf.height = dst_size.y
			tf.format = RenderingDevice.DATA_FORMAT_R32_SFLOAT
			tf.usage_bits = RenderingDevice.TEXTURE_USAGE_STORAGE_BIT | RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT
			var new_tex := rd.texture_create(tf, RDTextureView.new())
			if new_tex.is_valid():
				_dst_tex = new_tex
				_dst_size = dst_size
				if out_tex != null:
					out_tex.texture_rd_rid = new_tex
					_has_output = true
				if old_tex.is_valid() and old_tex != new_tex and rd.texture_is_valid(old_tex):
					rd.free_rid(old_tex)
			else:
				_has_output = false
				if out_tex != null:
					out_tex.texture_rd_rid = RID()
				_dst_tex = RID()
				_dst_size = Vector2i.ZERO
				if old_tex.is_valid() and rd.texture_is_valid(old_tex):
					rd.free_rid(old_tex)
				return
		var src_depth: RID = buffers.get_depth_layer(0)
		if not src_depth.is_valid() or not _dst_tex.is_valid():
			return
		var u_src := RDUniform.new()
		u_src.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE
		u_src.binding = 0
		u_src.add_id(_sampler)
		u_src.add_id(src_depth)
		var u_dst := RDUniform.new()
		u_dst.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE
		u_dst.binding = 1
		u_dst.add_id(_dst_tex)
		var uset := UniformSetCacheRD.get_cache(_shader, 0, [u_src, u_dst])
		var push := PackedInt32Array([src_size.x, src_size.y, dst_size.x, dst_size.y]).to_byte_array()
		var cl := rd.compute_list_begin()
		rd.compute_list_bind_compute_pipeline(cl, _pipeline)
		rd.compute_list_bind_uniform_set(cl, uset, 0)
		rd.compute_list_set_push_constant(cl, push, push.size())
		rd.compute_list_dispatch(cl, (dst_size.x + 7) >> 3, (dst_size.y + 7) >> 3, 1)
		rd.compute_list_end()


static func sync_halfres_depth(vp: Viewport, owner_node: Node, active: bool, cam: Camera3D) -> Texture2DRD:
	if vp == null or owner_node == null or not halfres_enabled or RenderingServer.get_rendering_device() == null:
		return null
	var state: Dictionary
	if vp.has_meta(&"_f3d_halfres_depth"):
		state = vp.get_meta(&"_f3d_halfres_depth") as Dictionary
	else:
		var eff := HalfResDepthEffect.new()
		eff.enabled = false
		state = {"owners": {}, "effect": eff, "cam": null, "owned_comp": false}
		vp.set_meta(&"_f3d_halfres_depth", state)
	var owners: Dictionary = state["owners"]
	owners[owner_node.get_instance_id()] = active
	var any_active := false
	for k in owners:
		if bool(owners[k]):
			any_active = true
			break
	var eff: HalfResDepthEffect = state["effect"]
	eff.enabled = any_active
	if any_active and cam != null and is_instance_valid(cam):
		var prev_cam_wr: Variant = state["cam"]
		var prev_cam: Camera3D = (prev_cam_wr as WeakRef).get_ref() as Camera3D if prev_cam_wr is WeakRef else null
		if prev_cam != cam:
			if prev_cam != null and is_instance_valid(prev_cam) and prev_cam.compositor != null:
				var effects := prev_cam.compositor.compositor_effects
				effects.erase(eff)
				prev_cam.compositor.compositor_effects = effects
				if bool(state["owned_comp"]) and effects.is_empty():
					prev_cam.compositor = null
			var owned := false
			if cam.compositor == null:
				cam.compositor = Compositor.new()
				owned = true
			var effects2 := cam.compositor.compositor_effects
			if not effects2.has(eff):
				effects2.append(eff)
				cam.compositor.compositor_effects = effects2
			state["cam"] = weakref(cam)
			state["owned_comp"] = owned
	if eff.out_tex != null and eff.has_output():
		return eff.out_tex
	return null


static func release_halfres_depth(vp: Viewport, owner_node: Node) -> void:
	if vp == null or owner_node == null or not vp.has_meta(&"_f3d_halfres_depth"):
		return
	var state: Dictionary = vp.get_meta(&"_f3d_halfres_depth") as Dictionary
	var owners: Dictionary = state["owners"]
	owners.erase(owner_node.get_instance_id())
	if not owners.is_empty():
		var any_active := false
		for k in owners:
			if bool(owners[k]):
				any_active = true
				break
		(state["effect"] as HalfResDepthEffect).enabled = any_active
		return
	var eff: HalfResDepthEffect = state["effect"]
	eff.enabled = false
	var cam_wr: Variant = state["cam"]
	var cam: Camera3D = (cam_wr as WeakRef).get_ref() as Camera3D if cam_wr is WeakRef else null
	if cam != null and is_instance_valid(cam) and cam.compositor != null:
		var effects := cam.compositor.compositor_effects
		effects.erase(eff)
		cam.compositor.compositor_effects = effects
		if bool(state["owned_comp"]) and effects.is_empty():
			cam.compositor = null
	vp.remove_meta(&"_f3d_halfres_depth")
	eff.request_free()


static func sync_subviewport_camera(sub: SubViewport, sub_cam: Camera3D, main_vp: Viewport) -> Camera3D:
	if main_vp == null:
		return null
	var vs := main_vp.get_visible_rect().size
	var target := Vector2i(maxi(1, int(vs.x * 0.5)), maxi(1, int(vs.y * 0.5)))
	if sub.size != target:
		sub.size = target
	var main_cam := main_vp.get_camera_3d()
	if main_cam != null and sub_cam != null:
		sub_cam.projection = main_cam.projection
		sub_cam.fov = main_cam.fov
		sub_cam.size = main_cam.size
		sub_cam.near = main_cam.near
		sub_cam.far = main_cam.far
		sub_cam.global_transform = main_cam.global_transform
	return main_cam


func _ready() -> void:
	_material.shader = SHADER
	_material.render_priority = PRIORITY
	_full_quad_mesh = QuadMesh.new()
	_full_quad_mesh.size = Vector2(2.0, 2.0)
	_quad.mesh = _full_quad_mesh
	_quad.material_override = _material
	_quad.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_quad.extra_cull_margin = 16384.0
	_quad.name = "GodRays"
	_quad.visible = false
	add_child(_quad)
	if halfres_enabled:
		if _comp_shader == null:
			_comp_shader = Shader.new()
			_comp_shader.code = _COMP_SHADER_CODE
		_vp = SubViewport.new()
		_vp.name = "GodRaysHalfRes"
		OwnWorld.give(_vp)
		_vp.world_3d = OwnWorld.make()
		_vp.transparent_bg = true
		_vp.use_hdr_2d = true
		_vp.msaa_3d = Viewport.MSAA_DISABLED
		_vp.positional_shadow_atlas_size = 0
		_vp.render_target_update_mode = SubViewport.UPDATE_DISABLED
		_vp.size = Vector2i(320, 180)
		add_child(_vp)
		_vp_cam = Camera3D.new()
		_vp_cam.current = true
		_vp.add_child(_vp_cam)
		_vp_quad = MeshInstance3D.new()
		_vp_quad.mesh = _full_quad_mesh
		_vp_quad.material_override = _material
		_vp_quad.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_vp_quad.extra_cull_margin = 16384.0
		_vp.add_child(_vp_quad)
		_comp_mat = ShaderMaterial.new()
		_comp_mat.shader = _comp_shader
		_comp_mat.render_priority = PRIORITY
		_comp_mat.set_shader_parameter("tex", _vp.get_texture())
		_comp_quad = MeshInstance3D.new()
		_comp_quad.name = "GodRaysComposite"
		_comp_quad.mesh = _full_quad_mesh
		_comp_quad.material_override = _comp_mat
		_comp_quad.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_comp_quad.extra_cull_margin = 16384.0
		_comp_quad.visible = false
		add_child(_comp_quad)
	_forced_strength = _forced_arg()
	_read_setting()
	Settings.listen(_on_setting)


func _exit_tree() -> void:
	Settings.unlisten(_on_setting)
	release_halfres_depth(get_viewport(), self)
	if _comp_mat != null:
		_comp_mat.set_shader_parameter("tex", null)
	PlanetSky.clear_cloud_uniforms(_material, _cloud_cache)


func halfres_viewport() -> SubViewport:
	return _vp


static func _forced_arg() -> float:
	for arg in Switches.args():
		if arg == "--clean-shot" or arg.begins_with("--review-shots="):
			return 0.0
		if arg == "--god-rays=off":
			return 0.0
		if arg.begins_with("--god-rays="):
			return clampf(float(arg.get_slice("=", 1)), 0.0, 1.0)
	return -1.0


## Updates visibility and uniforms from the frame's atmosphere snapshot (PlanetSky.atmosphere()
## merged with Looks.cloud_source(), `space`, `ambient_color`, `scene_light`).
func update(atmo: Dictionary, smog_strength := 0.0) -> void:
	var space := bool(atmo.get("space", false))
	var sun_strength := float(atmo.get("sun_strength", 0.0))
	var raw_sun: Variant = atmo.get("sun_dir", Vector3(0.0, 0.7, -0.7))
	var sun_dir: Vector3 = raw_sun if raw_sun is Vector3 else Vector3(0.0, 0.7, -0.7)
	var raw_sky_sun: Variant = atmo.get("sky_sun_dir", sun_dir)
	var sky_sun_dir: Vector3 = raw_sky_sun if raw_sky_sun is Vector3 else sun_dir
	var raw_scene_light: Variant = atmo.get("scene_light", Vector2.ONE)
	var scene_light: Vector2 = raw_scene_light if raw_scene_light is Vector2 else Vector2.ONE
	var eff_strength := _strength * clampf(float(atmo.get("god_rays_scale", 1.0)), 0.0, 2.0)
	var want := eff_strength > 0.001 and not space and sun_strength > 0.01 and maxf(sun_dir.y, sky_sun_dir.y) > 0.02 and scene_light.y > 0.001
	if not want:
		_quad.visible = false
		if halfres_enabled and _vp != null:
			_comp_quad.visible = false
			_vp.render_target_update_mode = SubViewport.UPDATE_DISABLED
			sync_halfres_depth(get_viewport(), self, false, null)
		return
	if halfres_enabled and _vp != null:
		var main_cam := sync_subviewport_camera(_vp, _vp_cam, get_viewport())
		var dtex := sync_halfres_depth(get_viewport(), self, true, main_cam)
		if dtex != null:
			_quad.visible = false
			_comp_quad.visible = true
			_vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
			_material.set_shader_parameter("use_half_depth", true)
			_material.set_shader_parameter("half_depth_tex", dtex)
		else:
			_comp_quad.visible = false
			_vp.render_target_update_mode = SubViewport.UPDATE_DISABLED
			_quad.visible = true
			_material.set_shader_parameter("use_half_depth", false)
	else:
		_quad.visible = true
	var raw_sun_color: Variant = atmo.get("sun_color", Color.WHITE)
	var sun_color: Color = raw_sun_color if raw_sun_color is Color else Color.WHITE
	var raw_haze_color: Variant = atmo.get("haze_color", Color(1.0, 0.92, 0.78))
	var haze_color: Color = raw_haze_color if raw_haze_color is Color else Color(1.0, 0.92, 0.78)
	_material.set_shader_parameter("strength", eff_strength)
	_material.set_shader_parameter("smog_strength", clampf(smog_strength, 0.0, 1.0))
	_material.set_shader_parameter("sun_dir", sun_dir)
	_material.set_shader_parameter("sky_sun_dir", sky_sun_dir)
	_material.set_shader_parameter("sun_color", sun_color)
	_material.set_shader_parameter("sun_strength", sun_strength)
	_material.set_shader_parameter("twilight", float(atmo.get("twilight", 0.0)))
	_material.set_shader_parameter("planet_haze", float(atmo.get("haze", 0.0)))
	_material.set_shader_parameter("planet_haze_color", haze_color)
	_material.set_shader_parameter("scene_light", scene_light)
	PlanetSky.apply_cloud_uniforms(_material, atmo, _cloud_cache)


func strength() -> float:
	return _strength


## Overrides the Settings slider for tests (`v < 0.0` restores Settings' value).
func set_forced_strength(v: float) -> void:
	_forced_strength = clampf(v, 0.0, 1.0) if v >= 0.0 else -1.0
	_apply_strength()


func _on_setting(section: String, key: String) -> void:
	if section == "graphics" and key == "god_rays":
		_read_setting()


func _read_setting() -> void:
	var val: Variant = Settings.get_value("graphics", "god_rays")
	_setting_strength = clampf(float(val) if val != null else 0.5, 0.0, 1.0)
	_apply_strength()


func _apply_strength() -> void:
	_strength = _forced_strength if _forced_strength >= 0.0 else _setting_strength
	_material.set_shader_parameter("strength", _strength)
