extends Node
## Pipelines for things that show up only on a click, a hover or a setting change, built once while the
## client starts instead of in the frame they first draw (the stutter-live report: Alt-mode switched
## on 20-77 ms, 55-62 pipelines built while drawing on a render setting change, hover 18-42 ms in
## `in_highlights`). Godot builds a pipeline when something using it first enters a view; here a tiny
## 64x64 SubViewport (own world, rendered a few frames, then freed) holds:
##   - the hover marks as they are drawn (an ImmediateMesh of vertex colours with ground_overlay's and
##     ground_mark's materials, and the picture variant the fluid icons use),
##   - Alt-mode's card shader (alt_icons.gdshader) on a 2D MultiMesh,
##   - a lit box under an Environment with SSAO, SSIL, glow, colour adjustments, fog and a shadowed sun,
##     so the effects' own pipelines are made too (the settings turn these on and off).
## The renderer's pipelines depend on the viewport's formats (MSAA, screen-space AA, TAA, HDR 2D, the
## 3D scaling mode and scale, debanding), so the warm viewport takes them from the game's window at
## warm time (`viewport_spec` / `apply_spec`; an upscaler of the custom kind, AMD FSR 3.1/4.1 or DLSS,
## is warmed as FSR 2.2, the mode a sub-viewport can run): `--render-warm-match=off` = a plain default
## viewport as before. A fourth stage draws the item models' and the character's vertex formats
## (vertex+normal+colour, +tangent+UV) with their shaders: `--item-pipeline-warm=off` = left out.
## `--pipe-warm-extra=off`: nothing (as before). Not in a headless run.

const HoverShaderWarm := preload("res://scripts/world/ground_height.gd")
const OwnWorld := preload("res://scripts/world/own_world.gd")
const AltShader := preload("res://shaders/alt_icons.gdshader")
const Switches := preload("res://scripts/switches.gd")
const ItemShader := preload("res://shaders/item.gdshader")
const ItemOwnShader := preload("res://shaders/item_own.gdshader")
const ItemOwnCutShader := preload("res://shaders/item_own_cut.gdshader")
const ItemOwnBlendShader := preload("res://shaders/item_own_blend.gdshader")
const ItemCardShader := preload("res://shaders/item_card.gdshader")
const LaneModelShader := preload("res://shaders/belt_lane_model.gdshader")
const LaneModelCutShader := preload("res://shaders/belt_lane_model_cut.gdshader")
const LaneModelBlendShader := preload("res://shaders/belt_lane_model_blend.gdshader")
const LaneIconShader := preload("res://shaders/belt_lane_icon.gdshader")
const ItemShadowShader := preload("res://shaders/item_shadow.gdshader")
const FactorioShader := preload("res://shaders/factorio_material.gdshader")
const FactorioAlphaShader := preload("res://shaders/factorio_material_alpha.gdshader")
const FactorioClipShader := preload("res://shaders/factorio_material_clip.gdshader")
const FactorioOreShader := preload("res://shaders/factorio_material_ore.gdshader")
const FactorioLeafShader := preload("res://shaders/factorio_material_leaf.gdshader")
const FactorioMoverShader := preload("res://shaders/factorio_material_mover.gdshader")
const FactorioRobotShader := preload("res://shaders/factorio_material_robot.gdshader")
const ShadowStandInShader := preload("res://shaders/shadow_stand_in.gdshader")
const ShadowStandInLeafShader := preload("res://shaders/shadow_stand_in_leaf.gdshader")
const OpaqueFade := preload("res://scripts/world/opaque_fade.gd")
const ShaderWarmup := preload("res://scripts/world/shader_warmup.gd")
const PlainLit := preload("res://scripts/world/plain_lit.gd")

const Settings := preload("res://scripts/menu/settings.gd")
const RenderReads := preload("res://scripts/world/render_reads.gd")
const PlanetSkyShader := preload("res://shaders/planet_sky.gdshader")
const ItemContactShader := preload("res://shaders/item_contact.gdshader")
const TerrainMesher := preload("res://scripts/world/terrain_mesher.gd")
const Visuals := preload("res://scripts/world/visuals.gd")
## Glow pictures over machines and ore (glow_layers.gd): as they are drawn there, a box with instance colours and one without.
const GlowLayerShader := preload("res://shaders/glow_layer.gdshader")
const GlowOreShader := preload("res://shaders/glow_ore.gdshader")

const WARM_FRAMES := 4
## The vertex formats the item models, Belt V2 proxies, shadow stand-ins and entities come in.
const FORMAT_COLOR := 0  # vertex, normal, colour: Placeholders' items
const FORMAT_PBR := 1  # vertex, normal, tangent, colour, UV: modellers' items, the character
const FORMAT_PICTURE := 2  # vertex, normal, UV: a picture without vertex colours
const FORMAT_ENTITY_UV2 := 3  # vertex, normal, tangent, colour, UV, UV2, CUSTOM0, CUSTOM1: Factorio entity models
const FORMAT_SHADOW_POS := 4  # vertex + index: ItemModels.shadow_box_mesh
const FORMAT_SHADOW_STANDIN := 5  # vertex + normal + index: ModelLods shadow stand-in body
const FORMAT_SHADOW_LEAF := 6  # vertex + UV (unindexed): ModelLods shadow stand-in crown leaves
# A made model's own layouts (mesh_for): uncompressed, and without the rig channels the entity layout above has.
const FORMAT_MODEL := 7  # vertex, normal, tangent, colour, UV, UV2
const FORMAT_MODEL_PLAIN := 8  # vertex, normal, tangent, UV (belts, inserters, pipes, cars)
const FORMAT_MODEL_BELT := 9  # as FORMAT_MODEL_PLAIN plus CUSTOM3 (the belt's return run)
const ITEM_SHADERS: Array[Shader] = [ItemShader, ItemOwnShader, ItemOwnCutShader, ItemOwnBlendShader,
	LaneModelShader, LaneModelCutShader, LaneModelBlendShader, ItemCardShader, LaneIconShader]
const ENTITY_SHADERS: Array[Shader] = [FactorioShader, FactorioAlphaShader, FactorioClipShader,
	FactorioOreShader, FactorioLeafShader, FactorioMoverShader, FactorioRobotShader]
const ENTITY_CHUNK_SIZE := 3

static var done := false
## True once a staged warm-up really finished (`done` is also set by the boot screen's hand-off).
static var finished := false

var done_count := 0
var total_count := 4
## What the last item/character stage asked for: surfaces made, and the formats among them.
static var last_item_surfaces := 0
static var last_item_formats := {}
static var last_real_formats := 0
static var last_warm_stats := {}
static var _kept_shaders: Array[Shader] = []
const REAL_FORMATS_MAX := 6
var current_label := ""

var _frames := 0
var _staged := false
var _staged_done := false
var _phase := 0
var _hold_frames := 0
var _vp: SubViewport
var _entity_chunk_idx := 0
var _split_ctx := {}


## Puts the warm-up under `parent`; nothing when off, headless or done already.
static func start(parent: Node) -> Node:
	if done or DisplayServer.get_name() == "headless" or not Switches.on("--pipe-warm-extra"):
		return null
	done = true
	var node := new()
	node.name = "RenderWarm"
	parent.add_child(node)
	return node


## Starts 3-phase staged pipeline warm-up under `parent`; returns null when off, headless or done already.
## `again`: the menu's resume after the boot screen's Skip (menu_warmup.gd), which set `done` unfinished.
static func begin_staged(parent: Node, again := false) -> Node:
	if (done and not again) or finished or DisplayServer.get_name() == "headless" or "--pipe-warm-extra=off" in OS.get_cmdline_user_args():
		return null
	var node := new()
	node.name = "RenderWarm"
	node._staged = true
	parent.add_child(node)
	return node


func _compute_total_count() -> int:
	var base := (3 + 2 + _entity_chunks() if split_on() else 4) if item_warm_on() else 3
	return base + _extra_complete_steps()


static func _extra_complete_steps() -> int:
	if not complete_on():
		return 0
	return 2 if split_on() else 1


func _init() -> void:
	total_count = _compute_total_count()


func is_done() -> bool:
	return _staged_done if _staged else _frames > WARM_FRAMES


func _ready() -> void:
	total_count = _compute_total_count()
	_vp = _create_viewport(get_tree().root)
	add_child(_vp)
	if _staged:
		return
	_setup_post_effects(_vp)
	_setup_hover_and_fluid(_vp)
	_setup_alt_icons(_vp)
	_setup_ground_cover(_vp)
	if item_warm_on():
		_setup_items(_vp)
	if complete_on():
		var cctx := _new_item_ctx()
		cctx["complete_fx_surfaces"] = _setup_complete_fx_ui_rocket(_vp, cctx)
		cctx["complete_world_surfaces"] = _setup_complete_world_terrain(_vp, cctx)
		if item_warm_on():
			_merge_complete_stats(_vp, cctx)
		else:
			_finish_item_stats(_vp, cctx)
	print("Render warm-up: hover marks, Alt-mode card shader, post effects set up")


static func match_on() -> bool:
	return Switches.on("--render-warm-match")


static func item_warm_on() -> bool:
	return Switches.on("--item-pipeline-warm")


static func env_match_on() -> bool:
	return Switches.on("--render-warm-env")


static func split_on() -> bool:
	return Switches.on("--render-warm-split", true)


static func complete_on() -> bool:
	return Switches.pipe_warm_complete()


static func _entity_chunks() -> int:
	return ceili(float(ENTITY_SHADERS.size()) / float(ENTITY_CHUNK_SIZE))


## The environment the game draws with, for the warm viewport: the live WorldEnvironment's copy when the
## game is up (menu warm-up resumed in a running client), else main.gd `_build_environment`'s own values
## (the planet sky in a Sky with radiance 32 and incremental updates, colour ambient 0.6, Filmic, the
## settings' SSAO / SSIL and grade), all post effects on so a setting switched in play is warm.
## `--render-warm-env=off` = the plain colour-background one as before.
static func warm_environment(tree: SceneTree, vp: Node = null) -> Environment:
	var env: Environment = null
	if tree != null and env_match_on():
		env = _live_environment(tree.root, vp)
	if env != null:
		env = env.duplicate() as Environment
	else:
		env = Environment.new()
		if env_match_on():
			var mat := ShaderMaterial.new()
			mat.shader = PlanetSkyShader
			var sky := Sky.new()
			sky.sky_material = mat
			sky.radiance_size = Sky.RADIANCE_SIZE_32
			sky.process_mode = Sky.PROCESS_MODE_INCREMENTAL
			env.background_mode = Environment.BG_SKY
			env.sky = sky
			env.background_color = Color(0.55, 0.62, 0.68)
			env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
			env.ambient_light_color = Color(0.75, 0.78, 0.82)
			env.ambient_light_energy = 0.6
		else:
			env.background_mode = Environment.BG_COLOR
	env.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	env.ssao_enabled = true
	env.ssil_enabled = true
	env.glow_enabled = true
	env.adjustment_enabled = true
	env.fog_enabled = true
	if env_match_on():
		Settings.apply_environment(env)
		env.adjustment_enabled = true
		env.fog_density = maxf(env.fog_density, 0.001)
	else:
		env.adjustment_saturation = 1.1
		env.fog_density = 0.001
	return env


static func _live_environment(root: Node, skip: Node) -> Environment:
	for node in root.find_children("*", "WorldEnvironment", true, false):
		var we := node as WorldEnvironment
		if we.environment != null and (skip == null or not skip.is_ancestor_of(we)):
			return we.environment
	return null


## The viewport settings the renderer's pipelines depend on, as the game's window has them now.
## An upscaler of the custom kind (scaling mode 6: AMD FSR 3.1/4.1, DLSS, drawn through a hook only
## the window has) is warmed as FSR 2.2, which a sub-viewport can run, with the same buffers (motion
## vectors, reactive mask).
static func viewport_spec(root: Viewport) -> Dictionary:
	if root == null:
		return {}
	var mode := int(root.scaling_3d_mode)
	if mode != int(Viewport.SCALING_3D_MODE_BILINEAR) and mode != int(Viewport.SCALING_3D_MODE_FSR) \
			and mode != int(Viewport.SCALING_3D_MODE_FSR2):
		mode = int(Viewport.SCALING_3D_MODE_FSR2)
	return {
		"msaa_3d": int(root.msaa_3d),
		"msaa_2d": int(root.msaa_2d),
		"screen_space_aa": int(root.screen_space_aa),
		"use_taa": root.use_taa,
		"use_debanding": root.use_debanding,
		"use_hdr_2d": root.use_hdr_2d,
		"scaling_3d_mode": mode,
		"scaling_3d_scale": root.scaling_3d_scale,
		"fsr_sharpness": root.fsr_sharpness,
	}


static func apply_spec(vp: Viewport, spec: Dictionary) -> void:
	if vp == null or spec.is_empty():
		return
	vp.msaa_3d = int(spec["msaa_3d"]) as Viewport.MSAA
	vp.msaa_2d = int(spec["msaa_2d"]) as Viewport.MSAA
	vp.screen_space_aa = int(spec["screen_space_aa"]) as Viewport.ScreenSpaceAA
	vp.use_taa = bool(spec["use_taa"])
	vp.use_debanding = bool(spec["use_debanding"])
	vp.use_hdr_2d = bool(spec["use_hdr_2d"])
	vp.scaling_3d_mode = int(spec["scaling_3d_mode"]) as Viewport.Scaling3DMode
	vp.scaling_3d_scale = float(spec["scaling_3d_scale"])
	vp.fsr_sharpness = float(spec["fsr_sharpness"])
	if vp is SubViewport and vp.scaling_3d_mode == Viewport.SCALING_3D_MODE_FSR2:
		var side: int = clampi(ceili(128.0 / maxf(vp.scaling_3d_scale, 0.25)), 128, 512)
		(vp as SubViewport).size = Vector2i(side, side)


static func _create_viewport(root: Viewport = null) -> SubViewport:
	var vp := SubViewport.new()
	vp.size = Vector2i(64, 64)
	OwnWorld.give(vp)
	vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	if root != null and match_on():
		apply_spec(vp, viewport_spec(root))
	return vp


static func _setup_post_effects(vp: SubViewport) -> void:
	# 3D: a lit, shadowed box under every post effect the settings switch.
	var env := warm_environment(vp.get_tree() if vp.is_inside_tree() else null, vp)
	var world_env := WorldEnvironment.new()
	world_env.environment = env
	vp.add_child(world_env)
	var cam := Camera3D.new()
	cam.position = Vector3(0, 2, 4)
	cam.rotation_degrees = Vector3(-25, 0, 0)
	vp.add_child(cam)
	var sun := DirectionalLight3D.new()
	sun.shadow_enabled = true
	sun.rotation_degrees = Vector3(-50, 30, 0)
	vp.add_child(sun)
	if env_match_on():
		# The lights of night: lamps and the lantern (omni) and the flashlight (spot), with shadows, whose
		# specialisations (light counts, shadow kinds) the scene's draws are built for.
		var omni := OmniLight3D.new()
		omni.shadow_enabled = true
		omni.position = Vector3(1.5, 1.5, 0)
		vp.add_child(omni)
		var spot := SpotLight3D.new()
		spot.shadow_enabled = true
		spot.position = Vector3(-1.5, 2.5, 1)
		spot.rotation_degrees = Vector3(-60, 0, 0)
		vp.add_child(spot)
	var box := MeshInstance3D.new()
	box.mesh = BoxMesh.new()
	vp.add_child(box)
	var floor_mi := MeshInstance3D.new()
	var plane := PlaneMesh.new()
	plane.size = Vector2(8, 8)
	floor_mi.mesh = plane
	floor_mi.position = Vector3(0, -0.5, 0)
	vp.add_child(floor_mi)
	for sh: Shader in [GlowLayerShader, GlowOreShader]:
		var glow := ShaderMaterial.new()
		glow.shader = sh
		glow.render_priority = -1
		_add_mm_node(vp, BoxMesh.new(), GeometryInstance3D.SHADOW_CASTING_SETTING_OFF, sh == GlowLayerShader, -1, 0, glow)


static func _setup_hover_and_fluid(vp: SubViewport) -> void:
	# The hover marks' vertex-colour surface with the three materials they use.
	var white := Image.create(2, 2, false, Image.FORMAT_RGBA8)
	white.fill(Color.WHITE)
	var materials: Array[Material] = [
		HoverShaderWarm.overlay_material(10),
		HoverShaderWarm.overlay_material(10, ImageTexture.create_from_image(white)),
		HoverShaderWarm.mark_material(Color.WHITE, true, HoverShaderWarm.AREA_PRIORITY),
	]
	for m in materials:
		var im := ImmediateMesh.new()
		im.surface_begin(Mesh.PRIMITIVE_TRIANGLES)
		for p in [Vector3(-0.5, 0, 0), Vector3(0.5, 0, 0), Vector3(0, 0, 0.5)]:
			im.surface_set_color(Color(1, 1, 1, 0.5))
			im.surface_set_uv(Vector2(p.x, p.z))
			im.surface_add_vertex(p)
		im.surface_end()
		var mi := MeshInstance3D.new()
		mi.mesh = im
		mi.material_override = m
		mi.position = Vector3(0, 0.6, 0)
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		vp.add_child(mi)
	# The quad the fluid icons use (a QuadMesh lying flat with the overlay shader and a picture).
	var quad := MeshInstance3D.new()
	var qm := QuadMesh.new()
	qm.orientation = PlaneMesh.FACE_Y
	quad.mesh = qm
	quad.material_override = materials[1]
	quad.position = Vector3(0, 0.6, 0)
	vp.add_child(quad)


## The meadow's grass, as decoratives.gd draws it: no shadow, its own vertex layout.
static func _setup_ground_cover(vp: SubViewport) -> void:
	var cover: Array = load("res://scripts/world/decoratives.gd").warm_surface()
	var mat := ShaderMaterial.new()
	mat.shader = cover[1]
	_add_mm_node(vp, cover[0], GeometryInstance3D.SHADOW_CASTING_SETTING_OFF, false, -1, 0, mat)
	# A plant drawn from a model pack's GLB has a model's own layout.
	var plant := ShaderMaterial.new()
	plant.shader = load("res://scripts/world/decoratives.gd").SHADER_MODEL
	var mesh := ArrayMesh.new()
	_add_fmt_surface(mesh, FORMAT_MODEL, plant, {}, false)
	_add_mm_node(vp, mesh, GeometryInstance3D.SHADOW_CASTING_SETTING_ON, false, -1, 0)


static func _setup_alt_icons(vp: SubViewport) -> void:
	# Alt-mode's icons: one quad an icon in a 2D MultiMesh, with the card shader (alt_overlay.gd _gpu_setup).
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = PackedVector2Array([Vector2(-1, -1), Vector2(1, -1), Vector2(1, 1), Vector2(-1, 1)])
	arrays[Mesh.ARRAY_TEX_UV] = PackedVector2Array([Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1)])
	arrays[Mesh.ARRAY_INDEX] = PackedInt32Array([0, 1, 2, 0, 2, 3])
	var amesh := ArrayMesh.new()
	amesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays, [], {}, Mesh.ARRAY_FLAG_USE_2D_VERTICES)
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_2D
	mm.use_colors = true
	mm.use_custom_data = true
	mm.mesh = amesh
	mm.instance_count = 1
	mm.set_instance_transform_2d(0, Transform2D(0.0, Vector2(32, 32)))
	var mmi := MultiMeshInstance2D.new()
	mmi.multimesh = mm
	var amat := ShaderMaterial.new()
	amat.shader = AltShader
	mmi.material = amat
	vp.add_child(mmi)


## The (shader, format) surfaces the item models and the character are drawn with, one instance in a
## MultiMesh with custom data (item_cards.gd, avatar.gd). pipeline_warm.gd warms a model only once it
## exists in a world; these are the ones the first items and the character meet at join.
static func item_surface_plan() -> Array:
	var plan := []
	for sh in ITEM_SHADERS:
		for fmt in [FORMAT_COLOR, FORMAT_PBR, FORMAT_PICTURE]:
			plan.append([sh, fmt])
	plan.append([OpaqueFade.opaque(FactorioShader), FORMAT_PBR])  # the character: tangent+colour+UV (its models' opaque variant)
	return plan


static func _item_arrays(fmt: int) -> Array:
	var a := []
	a.resize(Mesh.ARRAY_MAX)
	a[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3(0, 0, 0), Vector3(0.01, 0, 0), Vector3(0, 0, 0.01)])
	if fmt == FORMAT_SHADOW_POS:
		a[Mesh.ARRAY_INDEX] = PackedInt32Array([0, 1, 2])
		return a
	if fmt == FORMAT_SHADOW_LEAF:
		a[Mesh.ARRAY_TEX_UV] = PackedVector2Array([Vector2(0, 0), Vector2(1, 0), Vector2(0, 1)])
		return a
	a[Mesh.ARRAY_NORMAL] = PackedVector3Array([Vector3.UP, Vector3.UP, Vector3.UP])
	if fmt >= FORMAT_MODEL:
		a[Mesh.ARRAY_TANGENT] = PackedFloat32Array([1, 0, 0, 1, 1, 0, 0, 1, 1, 0, 0, 1])
		a[Mesh.ARRAY_TEX_UV] = PackedVector2Array([Vector2(0, 0), Vector2(1, 0), Vector2(0, 1)])
		if fmt == FORMAT_MODEL:
			a[Mesh.ARRAY_COLOR] = PackedColorArray([Color.WHITE, Color.WHITE, Color.WHITE])
			a[Mesh.ARRAY_TEX_UV2] = PackedVector2Array([Vector2(0, 0), Vector2(0, 0), Vector2(0, 0)])
		if fmt == FORMAT_MODEL_BELT:
			var custom3 := PackedFloat32Array()
			custom3.resize(12)
			a[Mesh.ARRAY_CUSTOM3] = custom3
		a[Mesh.ARRAY_INDEX] = PackedInt32Array([0, 1, 2])
		return a
	if fmt == FORMAT_SHADOW_STANDIN:
		a[Mesh.ARRAY_INDEX] = PackedInt32Array([0, 1, 2])
		return a
	if fmt == FORMAT_PBR or fmt == FORMAT_ENTITY_UV2:
		a[Mesh.ARRAY_TANGENT] = PackedFloat32Array([1, 0, 0, 1, 1, 0, 0, 1, 1, 0, 0, 1])
	if fmt != FORMAT_PICTURE:
		a[Mesh.ARRAY_COLOR] = PackedColorArray([Color.WHITE, Color.WHITE, Color.WHITE])
	if fmt != FORMAT_COLOR:
		a[Mesh.ARRAY_TEX_UV] = PackedVector2Array([Vector2(0, 0), Vector2(1, 0), Vector2(0, 1)])
	if fmt == FORMAT_ENTITY_UV2:
		a[Mesh.ARRAY_TEX_UV2] = PackedVector2Array([Vector2(0, 0), Vector2(0, 0), Vector2(0, 0)])
		var custom0 := PackedFloat32Array([1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1])
		var custom1 := PackedFloat32Array([1, 1, 1, 0, 1, 1, 1, 0, 1, 1, 1, 0])
		a[Mesh.ARRAY_CUSTOM0] = custom0
		a[Mesh.ARRAY_CUSTOM1] = custom1
	a[Mesh.ARRAY_INDEX] = PackedInt32Array([0, 1, 2])
	return a


static func _surface_flags(fmt: int, compressed: bool) -> int:
	var flags := 0
	if fmt == FORMAT_ENTITY_UV2:
		flags |= (Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT)
		flags |= (Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM1_SHIFT)
	if fmt == FORMAT_MODEL_BELT:
		flags |= (Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM3_SHIFT)
	if compressed and fmt != FORMAT_SHADOW_POS and fmt != FORMAT_SHADOW_LEAF:
		flags |= Mesh.ARRAY_FLAG_COMPRESS_ATTRIBUTES
	return flags


static func _add_surface(mesh: ArrayMesh, arrays: Array, flags: int, mat: Material, formats: Dictionary) -> void:
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays, [], {}, flags)
	var idx := mesh.get_surface_count() - 1
	mesh.surface_set_material(idx, mat)
	formats[mesh.surface_get_format(idx)] = true


static func _add_fmt_surface(mesh: ArrayMesh, fmt: int, mat: Material, formats: Dictionary, compressed := false) -> void:
	_add_surface(mesh, _item_arrays(fmt), _surface_flags(fmt, compressed), mat, formats)


static func _resolve_shader(looks_script, base: Shader) -> Shader:
	if looks_script != null and base != null:
		return looks_script.shader_for(base) as Shader
	return base


static func _contact_material(cards, paths_tex: Texture2D) -> ShaderMaterial:
	var cmat := ShaderMaterial.new()
	cmat.shader = ItemContactShader
	cmat.render_priority = -1
	cmat.set_shader_parameter("on", true)
	cmat.set_shader_parameter("belt_paths", paths_tex)
	if cards != null:
		cmat.set_shader_parameter("fade_from", cards.CONTACT_FADE_FROM)
		cmat.set_shader_parameter("fade_to", cards.CONTACT_FADE_TO)
		cmat.set_shader_parameter("reach", cards.CONTACT_REACH)
		cmat.set_shader_parameter("gap_gone", cards.CONTACT_DROP)
		cmat.set_shader_parameter("tilt_invariant", cards.contact_decal_tilt_invariant())
	return cmat


static func _add_mm_node(vp: Viewport, mesh: Mesh, cast_shadow: GeometryInstance3D.ShadowCastingSetting,
		use_colors: bool, belt_base: int, belt_tex: int, override: Material = null,
		use_custom_data := true) -> MultiMeshInstance3D:
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = use_colors
	mm.use_custom_data = use_custom_data
	mm.custom_aabb = AABB(Vector3(-1.0, -1.0, -1.0), Vector3(2.0, 2.0, 2.0))
	mm.mesh = mesh
	mm.instance_count = 1
	mm.set_instance_transform(0, Transform3D(Basis.IDENTITY, Vector3(0, 0.6, 0)))
	if use_colors:
		mm.set_instance_color(0, Color.WHITE)
	if use_custom_data:
		mm.set_instance_custom_data(0, Color(0, 0, 0, 0))
	var mmi := MultiMeshInstance3D.new()
	mmi.multimesh = mm
	mmi.cast_shadow = cast_shadow
	if override != null:
		mmi.material_override = override
	if belt_base != -1 or belt_tex != 0:
		mmi.set_instance_shader_parameter("belt_base", belt_base)
		if belt_tex != 0:
			mmi.set_instance_shader_parameter("belt_tex", belt_tex)
	vp.add_child(mmi)
	return mmi


static func _add_mi_node(vp: Viewport, mesh: Mesh, cast_shadow: GeometryInstance3D.ShadowCastingSetting,
		override: Material = null) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.position = Vector3(0, 0.6, 0)
	mi.cast_shadow = cast_shadow
	mi.custom_aabb = AABB(Vector3(-1.0, -1.0, -1.0), Vector3(2.0, 2.0, 2.0))
	if override != null:
		mi.material_override = override
	vp.add_child(mi)
	return mi


static func _load_kept_shader(path: String) -> Shader:
	var sh := load(path) as Shader
	if sh != null and not _kept_shaders.has(sh):
		_kept_shaders.append(sh)
	return sh


## As rocket_vfx.gd draws its clamps.
static func _silo_clamp_material() -> ShaderMaterial:
	return PlainLit.make(Color(0.32, 0.30, 0.26), 0.45, 0.58)


## Declarative warm-up spec list for `--pipe-warm-complete` covering all captured mid-walk
## `new_sigs` plus world/terrain/horizon/character/decorative/wire shaders in the matched SubViewport.
## Returns an empty array when `--pipe-warm-complete=off`.
static func complete_warm_specs() -> Array[Dictionary]:
	if not complete_on():
		return []
	var specs: Array[Dictionary] = [
		{"shader": "res://shaders/billboard_icon_cut.gdshader", "mesh": "quad", "mode": "mm", "shadow": "sh0", "group": "fx"},
		{"shader": "res://shaders/billboard_icon.gdshader", "mesh": "quad", "mode": "mm", "shadow": "sh0", "group": "fx"},
		{"shader": "res://shaders/billboard_icon_depth.gdshader", "mesh": "quad", "mode": "mi", "shadow": "sh0", "group": "fx"},
		{"shader": "res://shaders/machine_plumes.gdshader", "mesh": "quad", "mode": "mmc", "shadow": "sh0", "group": "fx"},
		{"shader": "res://shaders/fx_sprite.gdshader", "mesh": "quad", "mode": "mmc", "shadow": "sh0", "group": "fx"},
		{"shader": "res://shaders/fx_sprite_add.gdshader", "mesh": "quad", "mode": "mmc", "shadow": "sh0", "group": "fx"},
		{"shader": "StandardMaterial3D:SiloBeacons", "mesh": "sphere", "mode": "mmc", "shadow": "sh0", "group": "fx"},
		{"shader": "res://shaders/rocket_sparks.gdshader", "mesh": "quad", "mode": "mmc", "shadow": "sh0", "group": "fx"},
		{"shader": "res://shaders/rocket_smoke.gdshader", "mesh": "quad", "mode": "mmc", "shadow": "sh0", "group": "fx"},
		{"shader": "res://shaders/plain_lit.gdshader", "mesh": "vnt", "mode": "mi", "shadow": "sh0", "group": "fx"},
		{"shader": "res://shaders/silo_shaft.gdshader", "mesh": "vnt", "mode": "mi", "shadow": "sh0", "group": "fx"},
		{"shader": "res://shaders/rocket_ring.gdshader", "mesh": "vnt", "mode": "mi", "shadow": "sh0", "group": "fx"},
		{"shader": "res://shaders/rocket_plume.gdshader", "mesh": "vntu", "mode": "mi", "shadow": "sh0", "group": "fx"},
		{"shader": "res://shaders/signal_glow.gdshader", "mesh": "quad", "mode": "mmc", "shadow": "sh0", "group": "fx"},
		{"shader": "res://shaders/pipe_fluid.gdshader", "mesh": "vnt_i", "mode": "mmc", "shadow": "sh0", "group": "fx"},
		{"shader": "res://shaders/contact_shade.gdshader", "mesh": "vu_i+v_i", "mode": "mmc", "shadow": "sh0", "group": "fx"},
		{"shader": "res://shaders/robot_shadow.gdshader", "mesh": "robot_entity", "mode": "mm", "shadow": "sh0", "group": "fx"},
		{"shader": "res://shaders/vehicle_tracks.gdshader", "mesh": "quad", "mode": "mmc", "shadow": "sh0", "group": "fx"},
		{"shader": "res://shaders/vehicle_dirt.gdshader", "mesh": "quad", "mode": "mmc", "shadow": "sh0", "group": "fx"},
		{"shader": "res://shaders/fx_tracer.gdshader", "mesh": "quad", "mode": "mmc", "shadow": "sh0", "group": "fx"},
		{"shader": "res://shaders/fx_beam.gdshader", "mesh": "quad", "mode": "mi", "shadow": "sh0", "group": "fx"},
		{"shader": "res://shaders/sprite_card.gdshader", "mesh": "quad", "mode": "mmc", "shadow": "sh1", "group": "fx"},
		{"shader": "res://shaders/sprite_card_unlit.gdshader", "mesh": "quad", "mode": "mmc", "shadow": "sh0", "group": "fx"},
		{"shader": "res://shaders/character_rig.gdshader", "mesh": "skinned_pbr", "mode": "mi", "shadow": "sh1", "group": "world"},
		{"shader": "res://shaders/far_merged.gdshader", "mesh": "vc_i_comp", "mode": "mi", "shadow": "sh1+sh0", "group": "world"},
		{"shader": "res://shaders/far_tree_crown.gdshader", "mesh": "vcu_i", "mode": "mi", "shadow": "sh1+sh0", "group": "world"},
		{"shader": "res://shaders/lod_solid.gdshader", "mesh": "vcu_i_comp", "mode": "mi", "shadow": "sh0", "group": "world"},
		{"shader": "res://shaders/lod_solid_masked.gdshader", "mesh": "vcu_i_comp", "mode": "mi", "shadow": "sh0", "group": "world"},
		{"shader": "res://shaders/lod_water.gdshader", "mesh": "vc_i_comp", "mode": "mi", "shadow": "sh0", "group": "world"},
		{"shader": "res://shaders/lod_water_masked.gdshader", "mesh": "vc_i_comp", "mode": "mi", "shadow": "sh0", "group": "world"},
		{"shader": "res://shaders/terrain.gdshader", "mesh": "terrain", "mode": "mi", "shadow": "sh0", "group": "world"},
		{"shader": "res://shaders/terrain_shore.gdshader", "mesh": "terrain", "mode": "mi", "shadow": "sh0", "group": "world"},
		{"shader": "res://shaders/water.gdshader", "mesh": "terrain", "mode": "mi", "shadow": "sh0", "group": "world"},
		{"shader": "res://shaders/decorative.gdshader", "mesh": "quad", "mode": "mm", "shadow": "sh0", "group": "world"},
		{"shader": "res://shaders/decorative_flat.gdshader", "mesh": "plane", "mode": "mm", "shadow": "sh0", "group": "world"},
		{"shader": "res://shaders/decorative_sheet.gdshader", "mesh": "plane", "mode": "mi", "shadow": "sh0", "group": "world"},
		{"shader": "res://shaders/decorative_grass.gdshader", "mesh": "plane", "mode": "mm", "shadow": "sh0", "group": "world"},
		{"shader": "res://shaders/decorative_carpet.gdshader", "mesh": "vu_i", "mode": "mm", "shadow": "sh0", "group": "world"},
		{"shader": "res://shaders/decorative_model.gdshader", "mesh": "decor_model", "mode": "mm", "shadow": "sh0", "group": "world"},
		{"shader": "res://shaders/wire.gdshader", "mesh": "vntc_i", "mode": "mi", "shadow": "sh1", "group": "world"},
	]
	return specs


static func _vn_arrays(with_uv := false) -> Array:
	var a := []
	a.resize(Mesh.ARRAY_MAX)
	a[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3(0, 0, 0), Vector3(0.01, 0, 0), Vector3(0, 0, 0.01)])
	a[Mesh.ARRAY_NORMAL] = PackedVector3Array([Vector3.UP, Vector3.UP, Vector3.UP])
	if with_uv:
		a[Mesh.ARRAY_TEX_UV] = PackedVector2Array([Vector2(0, 0), Vector2(1, 0), Vector2(0, 1)])
	return a


static func _vu_indexed_arrays() -> Array:
	var a := []
	a.resize(Mesh.ARRAY_MAX)
	a[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3(0, 0, 0), Vector3(0.01, 0, 0), Vector3(0, 0, 0.01)])
	a[Mesh.ARRAY_TEX_UV] = PackedVector2Array([Vector2(0, 0), Vector2(1, 0), Vector2(0, 1)])
	a[Mesh.ARRAY_INDEX] = PackedInt32Array([0, 1, 2])
	return a


static func _vc_indexed_arrays(with_uv := false) -> Array:
	var a := []
	a.resize(Mesh.ARRAY_MAX)
	a[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3(0, 0, 0), Vector3(0.01, 0, 0), Vector3(0, 0, 0.01)])
	a[Mesh.ARRAY_COLOR] = PackedColorArray([Color.WHITE, Color.WHITE, Color.WHITE])
	if with_uv:
		a[Mesh.ARRAY_TEX_UV] = PackedVector2Array([Vector2(0, 0), Vector2(1, 0), Vector2(0, 1)])
	a[Mesh.ARRAY_INDEX] = PackedInt32Array([0, 1, 2])
	return a


static func _add_skinned_character_node(vp: Viewport, sh: Shader, formats: Dictionary) -> int:
	var skel := Skeleton3D.new()
	skel.position = Vector3(0, 0.6, 0)
	skel.add_bone("root")
	skel.set_bone_rest(0, Transform3D.IDENTITY)
	vp.add_child(skel)
	var skin := Skin.new()
	skin.add_bind(0, Transform3D.IDENTITY)
	var mesh := ArrayMesh.new()
	var mat := ShaderMaterial.new()
	mat.shader = sh
	for compressed: bool in [false, true]:
		var a := []
		a.resize(Mesh.ARRAY_MAX)
		a[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3(0, 0, 0), Vector3(0.01, 0, 0), Vector3(0, 0, 0.01)])
		a[Mesh.ARRAY_NORMAL] = PackedVector3Array([Vector3.UP, Vector3.UP, Vector3.UP])
		a[Mesh.ARRAY_TANGENT] = PackedFloat32Array([1, 0, 0, 1, 1, 0, 0, 1, 1, 0, 0, 1])
		a[Mesh.ARRAY_TEX_UV] = PackedVector2Array([Vector2(0, 0), Vector2(1, 0), Vector2(0, 1)])
		a[Mesh.ARRAY_BONES] = PackedInt32Array([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
		a[Mesh.ARRAY_WEIGHTS] = PackedFloat32Array([1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0])
		a[Mesh.ARRAY_INDEX] = PackedInt32Array([0, 1, 2])
		var flags: int = Mesh.ARRAY_FLAG_COMPRESS_ATTRIBUTES if compressed else 0
		_add_surface(mesh, a, flags, mat, formats)
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.skin = skin
	mi.skeleton = NodePath("..")
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	mi.custom_aabb = AABB(Vector3(-1.0, -1.0, -1.0), Vector3(2.0, 2.0, 2.0))
	skel.add_child(mi)
	return mesh.get_surface_count()


## Phase 7 (`--pipe-warm-complete`): warms all FX, UI billboard, rocket VFX, fluid, contact-shade,
## and sprite-card pipelines with their exact mesh types, `use_colors`/`use_custom_data`, and shadow modes.
static func _setup_complete_fx_ui_rocket(vp: Viewport, ctx: Dictionary) -> int:
	var formats: Dictionary = ctx["formats"]
	var looks_script: Variant = ctx["looks_script"]
	var white_tex: Texture2D = ctx["white_tex"]
	var quad := QuadMesh.new()
	quad.size = Vector2.ONE
	var sphere := SphereMesh.new()
	sphere.radius = 0.24
	sphere.height = 0.48
	sphere.radial_segments = 8
	sphere.rings = 4
	var sh_off := GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var sh_on := GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	var surfaces := 0

	# Billboard icons: AlertIcons, FluidsPower, QualityMarks (cut, mm), Ghosts (plain, mm), AltOverlay (depth, mi).
	for icon_path: String in [
		"res://shaders/billboard_icon_cut.gdshader",
		"res://shaders/billboard_icon.gdshader",
	]:
		var sh := _load_kept_shader(icon_path)
		if sh != null:
			var mat := ShaderMaterial.new()
			mat.shader = sh
			mat.set_shader_parameter("icon", white_tex)
			_add_mm_node(vp, quad, sh_off, false, -1, 0, mat, false)
			surfaces += 1
	var depth_icon_sh := _load_kept_shader("res://shaders/billboard_icon_depth.gdshader")
	if depth_icon_sh != null:
		var dmat := ShaderMaterial.new()
		dmat.shader = depth_icon_sh
		dmat.set_shader_parameter("icon", white_tex)
		_add_mi_node(vp, quad, sh_off, dmat)
		surfaces += 1

	# Quad MultiMesh FX with colors + custom data (MachinePlumes, SpriteFx, WorkingGlow, RocketVfx, VehicleTracks, Tracers).
	for fx_path: String in [
		"res://shaders/machine_plumes.gdshader",
		"res://shaders/fx_sprite.gdshader",
		"res://shaders/fx_sprite_add.gdshader",
		"res://shaders/rocket_sparks.gdshader",
		"res://shaders/rocket_smoke.gdshader",
		"res://shaders/vehicle_tracks.gdshader",
		"res://shaders/vehicle_dirt.gdshader",
		"res://shaders/fx_tracer.gdshader",
	]:
		var sh := _load_kept_shader(fx_path)
		if sh != null:
			var mat := ShaderMaterial.new()
			mat.shader = sh
			if fx_path.ends_with("fx_sprite.gdshader") or fx_path.ends_with("fx_sprite_add.gdshader"):
				mat.set_shader_parameter("atlas", white_tex)
				mat.set_shader_parameter("grid", Vector2.ONE)
				mat.set_shader_parameter("billboard", true)
			_add_mm_node(vp, quad, sh_off, true, -1, 0, mat, true)
			surfaces += 1

	# SiloBeacons (SphereMesh, mmc, sh0, unshaded additive StandardMaterial3D) & SignalGlow (QuadMesh, mmc, sh0).
	_add_mm_node(vp, sphere, sh_off, true, -1, 0, ShaderWarmup.silo_beacon_material(), false)
	surfaces += 1
	var sig_sh := _load_kept_shader("res://shaders/signal_glow.gdshader")
	if sig_sh != null:
		var sig_mat := ShaderMaterial.new()
		sig_mat.shader = sig_sh
		_add_mm_node(vp, quad, sh_off, true, -1, 0, sig_mat, false)
		surfaces += 1

	# RocketVfx MeshInstance3D VNT/VNTU/Sphere surfaces (Clamps, elevator, silo_shaft, rocket_ring, rocket_plume).
	var silo_mesh := ArrayMesh.new()
	_add_surface(silo_mesh, _vn_arrays(false), 0, _silo_clamp_material(), formats)
	for vnt_path: String in ["res://shaders/silo_shaft.gdshader", "res://shaders/rocket_ring.gdshader"]:
		var sh := _load_kept_shader(vnt_path)
		if sh != null:
			var mat := ShaderMaterial.new()
			mat.shader = sh
			_add_surface(silo_mesh, _vn_arrays(false), 0, mat, formats)
	var plume_sh := _load_kept_shader("res://shaders/rocket_plume.gdshader")
	if plume_sh != null:
		var pmat := ShaderMaterial.new()
		pmat.shader = plume_sh
		_add_surface(silo_mesh, _vn_arrays(true), 0, pmat, formats)
		_add_mi_node(vp, sphere, sh_off, pmat)
		surfaces += 1
	_add_mi_node(vp, silo_mesh, sh_off)
	surfaces += silo_mesh.get_surface_count()

	# Pipe fluid (VNT+I, mmc, sh0) and contact shade (VU+I, mmc, sh0).
	var mmc_arr_mesh := ArrayMesh.new()
	var pf_sh := _load_kept_shader("res://shaders/pipe_fluid.gdshader")
	if pf_sh != null:
		var pf_res := _resolve_shader(looks_script, pf_sh)
		var pf_seen: Array[Shader] = [pf_sh]
		if pf_res != null and pf_res != pf_sh:
			pf_seen.append(pf_res)
		for sh: Shader in pf_seen:
			var pf_mat := ShaderMaterial.new()
			pf_mat.shader = sh
			_add_fmt_surface(mmc_arr_mesh, FORMAT_SHADOW_STANDIN, pf_mat, formats, false)
	var cs_sh := _load_kept_shader("res://shaders/contact_shade.gdshader")
	if cs_sh != null:
		var cs_mat := ShaderMaterial.new()
		cs_mat.shader = cs_sh
		_add_surface(mmc_arr_mesh, _vu_indexed_arrays(), 0, cs_mat, formats)
		_add_fmt_surface(mmc_arr_mesh, FORMAT_SHADOW_POS, cs_mat, formats, false)
	if mmc_arr_mesh.get_surface_count() > 0:
		_add_mm_node(vp, mmc_arr_mesh, sh_off, true, -1, 0, null, true)
		surfaces += mmc_arr_mesh.get_surface_count()

	# Robot shadow (actual robot model ArrayMesh formats with material_override, mm, sh0), FX beam, and sprite stand-in cards.
	var rs_sh := _load_kept_shader("res://shaders/robot_shadow.gdshader")
	if rs_sh != null:
		var rs_mat := ShaderMaterial.new()
		rs_mat.shader = rs_sh
		var rs_mesh := ArrayMesh.new()
		_add_fmt_surface(rs_mesh, FORMAT_ENTITY_UV2, rs_mat, formats, false)
		_add_fmt_surface(rs_mesh, FORMAT_ENTITY_UV2, rs_mat, formats, true)
		_add_fmt_surface(rs_mesh, FORMAT_PBR, rs_mat, formats, false)
		_add_fmt_surface(rs_mesh, FORMAT_PBR, rs_mat, formats, true)
		_add_fmt_surface(rs_mesh, FORMAT_COLOR, rs_mat, formats, false)
		_add_mm_node(vp, rs_mesh, sh_off, false, -1, 0, rs_mat, true)
		surfaces += rs_mesh.get_surface_count()
	var beam_sh := _load_kept_shader("res://shaders/fx_beam.gdshader")
	if beam_sh != null:
		var beam_mat := ShaderMaterial.new()
		beam_mat.shader = beam_sh
		_add_mi_node(vp, quad, sh_off, beam_mat)
		surfaces += 1
	var sc_sh := _load_kept_shader("res://shaders/sprite_card.gdshader")
	if sc_sh != null:
		var sc_mat := ShaderMaterial.new()
		sc_mat.shader = sc_sh
		sc_mat.set_shader_parameter("picture", white_tex)
		_add_mm_node(vp, quad, sh_on, true, -1, 0, sc_mat, false)
		surfaces += 1
	var scu_sh := _load_kept_shader("res://shaders/sprite_card_unlit.gdshader")
	if scu_sh != null:
		var scu_mat := ShaderMaterial.new()
		scu_mat.shader = scu_sh
		scu_mat.set_shader_parameter("picture", white_tex)
		_add_mm_node(vp, quad, sh_off, true, -1, 0, scu_mat, false)
		surfaces += 1
	return surfaces


## Phase 8 (`--pipe-warm-complete`): warms world terrain, Distant Horizon LOD, far merged chunks,
## decoratives, skinned character rig, and wire pipelines in the matched SubViewport.
static func _setup_complete_world_terrain(vp: Viewport, ctx: Dictionary) -> int:
	var formats: Dictionary = ctx["formats"]
	var looks_script: Variant = ctx["looks_script"]
	var white_tex: Texture2D = ctx["white_tex"]
	var sh_off := GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var sh_on := GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	var surfaces := 0

	# 1. Skinned + unskinned character rig.
	var char_sh := _load_kept_shader("res://shaders/character_rig.gdshader")
	if char_sh != null:
		surfaces += _add_skinned_character_node(vp, char_sh, formats)
		var char_static := ArrayMesh.new()
		var cmat := ShaderMaterial.new()
		cmat.shader = char_sh
		_add_fmt_surface(char_static, FORMAT_PBR, cmat, formats, true)
		_add_mi_node(vp, char_static, sh_on)
		surfaces += char_static.get_surface_count()

	# 2. Far merged chunks & tree crowns (opaque + whole + Looks variants, sh1 + sh0).
	var far_mesh := ArrayMesh.new()
	var fm_sh := _load_kept_shader("res://shaders/far_merged.gdshader")
	if fm_sh != null:
		for v_sh: Shader in _entity_variants(looks_script, fm_sh):
			if v_sh != null:
				var fmat := ShaderMaterial.new()
				fmat.shader = v_sh
				_add_surface(far_mesh, _vc_indexed_arrays(false), Mesh.ARRAY_FLAG_COMPRESS_ATTRIBUTES, fmat, formats)
	var fc_sh := _load_kept_shader("res://shaders/far_tree_crown.gdshader")
	if fc_sh != null:
		for v_sh: Shader in _entity_variants(looks_script, fc_sh):
			if v_sh != null:
				var fcmat := ShaderMaterial.new()
				fcmat.shader = v_sh
				_add_surface(far_mesh, _vc_indexed_arrays(true), 0, fcmat, formats)
	if far_mesh.get_surface_count() > 0:
		_add_mi_node(vp, far_mesh, sh_on)
		_add_mi_node(vp, far_mesh, sh_off)
		surfaces += far_mesh.get_surface_count()

	# 3. Distant Horizon (lod_solid*, lod_water*) compressed MeshInstance3D, cast_shadow = OFF.
	var dh_mesh := ShaderWarmup.dh_lod_mesh(formats, _kept_shaders)
	if dh_mesh.get_surface_count() > 0:
		_add_mi_node(vp, dh_mesh, sh_off)
		surfaces += dh_mesh.get_surface_count()

	# 4. Terrain, shore, and water with exact TerrainSurface.FORMAT, cast_shadow = OFF.
	var ground_mesh := ArrayMesh.new()
	var g_arr := ShaderWarmup.terrain_warm_arrays()
	var g_paths: Array[String] = [
		"res://shaders/terrain.gdshader",
		"res://shaders/terrain_shore.gdshader",
		"res://shaders/water.gdshader",
	]
	if Visuals.terrain_opt_old:
		g_paths.append("res://shaders/terrain_old.gdshader")
	var g_seen := {}
	for gp: String in g_paths:
		var base_sh := _load_kept_shader(gp)
		if base_sh == null:
			continue
		var g_list: Array[Shader] = [base_sh]
		var res_sh := _resolve_shader(looks_script, base_sh)
		if res_sh != null and res_sh != base_sh:
			g_list.append(res_sh)
		for sh: Shader in g_list:
			if g_seen.has(sh):
				continue
			g_seen[sh] = true
			var gmat := ShaderMaterial.new()
			gmat.shader = sh
			_add_surface(ground_mesh, g_arr, TerrainMesher.TerrainSurface.FORMAT, gmat, formats)
	if ground_mesh.get_surface_count() > 0:
		_add_mi_node(vp, ground_mesh, sh_off)
		surfaces += ground_mesh.get_surface_count()

	# 5. Decoratives (upright quad, flat/grass/sheet plane, carpet VU+I, model PBR/COLOR/PICTURE), cast_shadow = OFF.
	var quad := QuadMesh.new()
	quad.size = Vector2.ONE
	var plane := PlaneMesh.new()
	plane.size = Vector2.ONE
	var dec_sh := _load_kept_shader("res://shaders/decorative.gdshader")
	if dec_sh != null:
		var mat := ShaderMaterial.new()
		mat.shader = dec_sh
		mat.set_shader_parameter("atlas", white_tex)
		mat.set_shader_parameter("upright", true)
		_add_mm_node(vp, quad, sh_off, false, -1, 0, mat, true)
		surfaces += 1
	for p_path: String in ["res://shaders/decorative_flat.gdshader", "res://shaders/decorative_grass.gdshader"]:
		var sh := _load_kept_shader(p_path)
		if sh != null:
			var mat := ShaderMaterial.new()
			mat.shader = sh
			mat.set_shader_parameter("atlas", white_tex)
			_add_mm_node(vp, plane, sh_off, false, -1, 0, mat, true)
			surfaces += 1
	var sheet_sh := _load_kept_shader("res://shaders/decorative_sheet.gdshader")
	if sheet_sh != null:
		var smat := ShaderMaterial.new()
		smat.shader = sheet_sh
		smat.set_shader_parameter("sheet", white_tex)
		_add_mi_node(vp, plane, sh_off, smat)
		surfaces += 1
	var carp_sh := _load_kept_shader("res://shaders/decorative_carpet.gdshader")
	if carp_sh != null:
		var carp_mesh := ArrayMesh.new()
		var cmat := ShaderMaterial.new()
		cmat.shader = carp_sh
		cmat.set_shader_parameter("atlas", white_tex)
		cmat.set_shader_parameter("cells", white_tex)
		_add_surface(carp_mesh, _vu_indexed_arrays(), 0, cmat, formats)
		_add_mm_node(vp, carp_mesh, sh_off, false, -1, 0, null, true)
		surfaces += 1
	var dmod_sh := _load_kept_shader("res://shaders/decorative_model.gdshader")
	if dmod_sh != null:
		var dmod_mesh := ArrayMesh.new()
		var dmat := ShaderMaterial.new()
		dmat.shader = dmod_sh
		_add_fmt_surface(dmod_mesh, FORMAT_COLOR, dmat, formats, false)
		_add_fmt_surface(dmod_mesh, FORMAT_PBR, dmat, formats, false)
		_add_fmt_surface(dmod_mesh, FORMAT_PBR, dmat, formats, true)
		_add_fmt_surface(dmod_mesh, FORMAT_PICTURE, dmat, formats, true)
		_add_mm_node(vp, dmod_mesh, sh_off, false, -1, 0, null, true)
		surfaces += dmod_mesh.get_surface_count()

	# 6. Power & circuit wires (VNTC+I, MeshInstance3D, cast_shadow = ON).
	var wire_sh := _load_kept_shader("res://shaders/wire.gdshader")
	if wire_sh != null:
		var wire_mesh := ArrayMesh.new()
		var wmat := ShaderMaterial.new()
		wmat.shader = wire_sh
		_add_fmt_surface(wire_mesh, FORMAT_COLOR, wmat, formats, false)
		_add_mi_node(vp, wire_mesh, sh_on)
		surfaces += wire_mesh.get_surface_count()

	return surfaces


static func _merge_complete_stats(vp: Viewport, ctx: Dictionary) -> void:
	var formats: Dictionary = ctx["formats"]
	for fk: Variant in formats:
		last_item_formats[fk] = true
	last_warm_stats["complete_fx_surfaces"] = int(ctx.get("complete_fx_surfaces", 0))
	last_warm_stats["complete_world_surfaces"] = int(ctx.get("complete_world_surfaces", 0))
	last_warm_stats["formats"] = last_item_formats.size()
	last_warm_stats["nodes"] = vp.get_child_count()


static func _make_warm_shader_mat(sh: Shader, white_tex: Texture2D, paths_tex: Texture2D) -> ShaderMaterial:
	var mat := ShaderMaterial.new()
	mat.shader = sh
	if sh == ItemCardShader or sh == LaneIconShader:
		mat.set_shader_parameter("icon", white_tex)
	if sh == ItemCardShader or sh == ItemShadowShader:
		mat.set_shader_parameter("belt_paths", paths_tex)
	return mat


static func _setup_belt_v2_items(vp: Viewport, cards, looks_script, white_tex: Texture2D, paths_tex: Texture2D, formats: Dictionary) -> Dictionary:
	var v2_mesh := ArrayMesh.new()
	var item_sh := _resolve_shader(looks_script, ItemShader)
	var v2_shaders: Array[Shader] = [item_sh]
	if item_sh != ItemShader:
		v2_shaders.append(ItemShader)
	for extra_sh: Shader in [ItemOwnShader, ItemOwnCutShader, ItemOwnBlendShader]:
		v2_shaders.append(extra_sh)
	var contact_count := 0
	for sh: Shader in v2_shaders:
		for fmt: int in [FORMAT_COLOR, FORMAT_PBR, FORMAT_PICTURE]:
			_add_fmt_surface(v2_mesh, fmt, _make_warm_shader_mat(sh, white_tex, paths_tex), formats, false)
		for fmt: int in [FORMAT_PBR, FORMAT_PICTURE]:
			_add_fmt_surface(v2_mesh, fmt, _make_warm_shader_mat(sh, white_tex, paths_tex), formats, true)
	for fmt: int in [FORMAT_PICTURE, FORMAT_COLOR]:
		_add_fmt_surface(v2_mesh, fmt, _make_warm_shader_mat(ItemCardShader, white_tex, paths_tex), formats, false)
	_add_fmt_surface(v2_mesh, FORMAT_PICTURE, _make_warm_shader_mat(ItemCardShader, white_tex, paths_tex), formats, true)
	if cards != null:
		var contact_arr: Array = cards.contact_box(Vector2.ZERO, Vector2(0.1, 0.1), 0.0)
		if not contact_arr.is_empty():
			_add_surface(v2_mesh, contact_arr, Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT,
				_contact_material(cards, paths_tex), formats)
			contact_count += 1
	# Warm belt_tex=2 / belt_base=0 (unshadowed cards/proxies and shadowed items); belt_base=-2 shares the
	# exact same (shader, vertex_format, cast_shadow, use_colors) pipelines and is deduplicated.
	_add_mm_node(vp, v2_mesh, GeometryInstance3D.SHADOW_CASTING_SETTING_OFF, false, 0, 2)
	_add_mm_node(vp, v2_mesh, GeometryInstance3D.SHADOW_CASTING_SETTING_ON, false, 0, 2)
	var card_mesh := PlaneMesh.new()
	card_mesh.size = Vector2(0.32, 0.32)
	var card_mat := _make_warm_shader_mat(ItemCardShader, white_tex, paths_tex)
	_add_mm_node(vp, card_mesh, GeometryInstance3D.SHADOW_CASTING_SETTING_OFF, false, 0, 2, card_mat)
	return {"belt_v2_surfaces": v2_mesh.get_surface_count(), "belt_v2_contact": contact_count}


static func _setup_shadow_passes(vp: Viewport, looks_script, paths_tex: Texture2D, formats: Dictionary) -> int:
	var shadow_mesh := ArrayMesh.new()
	var item_sh_res := _resolve_shader(looks_script, ItemShadowShader)
	var sh_shaders: Array[Shader] = [item_sh_res]
	if item_sh_res != ItemShadowShader:
		sh_shaders.append(ItemShadowShader)
	for sh: Shader in sh_shaders:
		var smat := ShaderMaterial.new()
		smat.shader = sh
		smat.set_shader_parameter("belt_paths", paths_tex)
		smat.set_shader_parameter("shadow_cam", Vector3.ZERO)
		smat.set_shader_parameter("shadow_max_sq", 0.0)
		_add_fmt_surface(shadow_mesh, FORMAT_SHADOW_POS, smat, formats, false)
		_add_fmt_surface(shadow_mesh, FORMAT_SHADOW_LEAF, smat, formats, false)
	var standin_mat := ShaderMaterial.new()
	standin_mat.shader = ShadowStandInShader
	standin_mat.set_shader_parameter("ground_low", false)
	_add_fmt_surface(shadow_mesh, FORMAT_SHADOW_STANDIN, standin_mat, formats, false)
	_add_fmt_surface(shadow_mesh, FORMAT_SHADOW_STANDIN, standin_mat, formats, true)
	var leaf_mat := ShaderMaterial.new()
	leaf_mat.shader = ShadowStandInLeafShader
	_add_fmt_surface(shadow_mesh, FORMAT_SHADOW_LEAF, leaf_mat, formats, false)
	# Warm shadows-only render passes: stand-ins & unplaced items, plus one Belt V2 shadow proxy MMI
	# (belt_base=-2 shares identical (shader, vertex_format, cast_shadow, use_colors) and is deduplicated).
	_add_mm_node(vp, shadow_mesh, GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY, false, -1, 0)
	var v2_shadow_mesh := ArrayMesh.new()
	for sh: Shader in sh_shaders:
		var v2_smat := ShaderMaterial.new()
		v2_smat.shader = sh
		v2_smat.set_shader_parameter("belt_paths", paths_tex)
		v2_smat.set_shader_parameter("shadow_cam", Vector3.ZERO)
		v2_smat.set_shader_parameter("shadow_max_sq", 0.0)
		_add_fmt_surface(v2_shadow_mesh, FORMAT_SHADOW_POS, v2_smat, formats, false)
		_add_fmt_surface(v2_shadow_mesh, FORMAT_SHADOW_LEAF, v2_smat, formats, false)
	_add_mm_node(vp, v2_shadow_mesh, GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY, false, 0, 2)
	return shadow_mesh.get_surface_count() + v2_shadow_mesh.get_surface_count()


static func _entity_variants(looks_script, base_sh: Shader) -> Array[Shader]:
	var out: Array[Shader] = ShaderWarmup.warm_variants(base_sh)
	var resolved := _resolve_shader(looks_script, base_sh)
	if resolved != null and resolved != base_sh:
		var mover_or_robot := base_sh == FactorioMoverShader or base_sh == FactorioRobotShader
		if mover_or_robot:
			var op := OpaqueFade.opaque(resolved)
			if not out.has(op):
				out.append(op)
		else:
			if OpaqueFade.enabled() and OpaqueFade.supports(resolved):
				var op := OpaqueFade.opaque(resolved)
				if not out.has(op):
					out.append(op)
			if not out.has(resolved):
				out.append(resolved)
	return out


static func _setup_entity_chunk(vp: Viewport, looks_script, formats: Dictionary, shaders_slice: Array[Shader], seen_shaders: Dictionary) -> int:
	var entity_mesh := ArrayMesh.new()
	for base_sh: Shader in shaders_slice:
		for u_sh: Shader in _entity_variants(looks_script, base_sh):
			if u_sh == null or seen_shaders.has(u_sh):
				continue
			seen_shaders[u_sh] = true
			var mat := ShaderMaterial.new()
			mat.shader = u_sh
			_add_fmt_surface(entity_mesh, FORMAT_ENTITY_UV2, mat, formats, false)
			_add_fmt_surface(entity_mesh, FORMAT_ENTITY_UV2, mat, formats, true)
			_add_fmt_surface(entity_mesh, FORMAT_PBR, mat, formats, true)
			if base_sh == FactorioShader or base_sh == FactorioAlphaShader or base_sh == FactorioClipShader:
				_add_fmt_surface(entity_mesh, FORMAT_PICTURE, mat, formats, true)
				_add_fmt_surface(entity_mesh, FORMAT_MODEL_PLAIN, mat, formats, false)
				_add_fmt_surface(entity_mesh, FORMAT_MODEL_BELT, mat, formats, false)
			if base_sh != FactorioMoverShader and base_sh != FactorioOreShader:
				_add_fmt_surface(entity_mesh, FORMAT_MODEL, mat, formats, false)
	# Spawners and worms sway by TIME (creature_models.gd): the model shader's timed variant, on a rigged body, both
	# the opaque one they are drawn with and the whole one a cross-fade gives them (opaque_fade.gd). Drawn here, so
	# Godot saves them at once and nothing has to build them in the game.
	if looks_script != null and shaders_slice.has(FactorioShader):
		for base: Shader in [OpaqueFade.opaque(FactorioShader), FactorioShader]:
			var sway: Shader = looks_script.timed_shader(looks_script.shader_for(base))
			if seen_shaders.has(sway):
				continue
			seen_shaders[sway] = true
			var timed := ShaderMaterial.new()
			timed.shader = sway
			_add_fmt_surface(entity_mesh, FORMAT_ENTITY_UV2, timed, formats, false)
	if entity_mesh.get_surface_count() == 0:
		return 0
	# Warm both MultiMesh color modes (plain and painted/varied entities).
	_add_mm_node(vp, entity_mesh, GeometryInstance3D.SHADOW_CASTING_SETTING_ON, false, -1, 0)
	_add_mm_node(vp, entity_mesh, GeometryInstance3D.SHADOW_CASTING_SETTING_ON, true, -1, 0)
	return entity_mesh.get_surface_count()


static func _setup_entity_formats(vp: Viewport, looks_script, formats: Dictionary) -> int:
	var seen_shaders := {}
	if not split_on():
		return _setup_entity_chunk(vp, looks_script, formats, ENTITY_SHADERS, seen_shaders)
	var total := 0
	var idx := 0
	while idx < ENTITY_SHADERS.size():
		var chunk: Array[Shader] = []
		chunk.assign(ENTITY_SHADERS.slice(idx, mini(idx + ENTITY_CHUNK_SIZE, ENTITY_SHADERS.size())))
		total += _setup_entity_chunk(vp, looks_script, formats, chunk, seen_shaders)
		idx += ENTITY_CHUNK_SIZE
	return total


static func _new_item_ctx() -> Dictionary:
	var white_img := Image.create(2, 2, false, Image.FORMAT_RGBA8)
	white_img.fill(Color.WHITE)
	var paths_img := Image.create(4, 1, false, Image.FORMAT_RGBAF)
	paths_img.fill(Color(0.0, 0.0, 0.0, 0.0))
	return {
		"formats": {},
		"cards": load("res://scripts/world/item_cards.gd"),
		"looks_script": load("res://scripts/world/looks.gd"),
		"white_tex": ImageTexture.create_from_image(white_img),
		"paths_tex": ImageTexture.create_from_image(paths_img),
		"seen_entity_shaders": {},
		"primary_surfaces": 0,
		"belt_v2_surfaces": 0,
		"belt_v2_contact": 0,
		"shadow_surfaces": 0,
		"entity_surfaces": 0,
		"contact_surfaces": 0,
		"complete_fx_surfaces": 0,
		"complete_world_surfaces": 0,
	}


static func _setup_primary_items(vp: Viewport, ctx: Dictionary) -> void:
	var mesh := ArrayMesh.new()
	var formats: Dictionary = ctx["formats"]
	var cards = ctx["cards"]
	var looks_script = ctx["looks_script"]
	var white_tex: Texture2D = ctx["white_tex"]
	var paths_tex: Texture2D = ctx["paths_tex"]
	last_real_formats = 0
	for entry in item_surface_plan():
		var sh: Shader = entry[0] as Shader
		if sh == ItemCardShader or sh == ItemShadowShader:
			continue
		var fmt := int(entry[1])
		var mat := _make_warm_shader_mat(sh, white_tex, paths_tex)
		_add_fmt_surface(mesh, fmt, mat, formats, false)
		var res_sh := _resolve_shader(looks_script, sh)
		if res_sh != sh and (fmt == FORMAT_PBR or fmt == FORMAT_PICTURE):
			_add_fmt_surface(mesh, fmt, _make_warm_shader_mat(res_sh, white_tex, paths_tex), formats, true)
		elif fmt == FORMAT_PBR or fmt == FORMAT_PICTURE:
			_add_fmt_surface(mesh, fmt, mat, formats, true)
	# The item cards' contact surface (vertex + UV + CUSTOM0 float RGBA) with its shader.
	var contact_surfaces := 0
	if cards != null:
		var contact_arr: Array = cards.contact_box(Vector2.ZERO, Vector2(0.1, 0.1), 0.0)
		if not contact_arr.is_empty():
			_add_surface(mesh, contact_arr, Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT,
				_contact_material(cards, paths_tex), formats)
			contact_surfaces += 1
	_add_real_formats(mesh, formats)
	last_item_surfaces = mesh.get_surface_count()
	ctx["primary_surfaces"] = last_item_surfaces
	ctx["contact_surfaces"] = contact_surfaces
	_add_mm_node(vp, mesh, GeometryInstance3D.SHADOW_CASTING_SETTING_ON, false, -1, 0)


static func _finish_item_stats(vp: Viewport, ctx: Dictionary) -> void:
	var formats: Dictionary = ctx["formats"]
	last_item_formats = formats
	last_warm_stats = {
		"primary_surfaces": int(ctx["primary_surfaces"]),
		"belt_v2_surfaces": int(ctx["belt_v2_surfaces"]),
		"shadow_surfaces": int(ctx["shadow_surfaces"]),
		"entity_surfaces": int(ctx["entity_surfaces"]),
		"contact_surfaces": int(ctx["contact_surfaces"]) + int(ctx["belt_v2_contact"]),
		"complete_fx_surfaces": int(ctx.get("complete_fx_surfaces", 0)),
		"complete_world_surfaces": int(ctx.get("complete_world_surfaces", 0)),
		"formats": formats.size(),
		"nodes": vp.get_child_count(),
	}


static func _setup_items(vp: Viewport) -> void:
	var ctx := _new_item_ctx()
	_setup_primary_items(vp, ctx)
	var v2_stats := _setup_belt_v2_items(vp, ctx["cards"], ctx["looks_script"], ctx["white_tex"], ctx["paths_tex"], ctx["formats"])
	ctx["belt_v2_surfaces"] = int(v2_stats["belt_v2_surfaces"])
	ctx["belt_v2_contact"] = int(v2_stats["belt_v2_contact"])
	ctx["shadow_surfaces"] = _setup_shadow_passes(vp, ctx["looks_script"], ctx["paths_tex"], ctx["formats"])
	ctx["entity_surfaces"] = _setup_entity_formats(vp, ctx["looks_script"], ctx["formats"])
	_finish_item_stats(vp, ctx)


## One surface of each other vertex format (with its compression flags and its own material) among the item
## models already read (ItemModels' cache; empty at the first boot), so the formats the models really have are
## asked for as they are, not as the hand-written ones above guess them.
static func _add_real_formats(mesh: ArrayMesh, formats: Dictionary) -> void:
	var models = load("res://scripts/world/item_models.gd")
	if models == null:
		return
	var cache: Dictionary = models._cache
	var added := 0
	for item in cache:
		var m: Mesh = cache[item]
		if m == null or not (m is ArrayMesh) or added >= REAL_FORMATS_MAX:
			continue
		for i in m.get_surface_count():
			var fmt: int = (m as ArrayMesh).surface_get_format(i)
			if formats.has(fmt) or added >= REAL_FORMATS_MAX:
				continue
			var flags: int = fmt & (Mesh.ARRAY_FLAG_COMPRESS_ATTRIBUTES | Mesh.ARRAY_FLAG_USE_DYNAMIC_UPDATE)
			mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, RenderReads.arrays(m, i), [], {}, flags)
			mesh.surface_set_material(mesh.get_surface_count() - 1, m.surface_get_material(i))
			formats[fmt] = true
			last_real_formats += 1
			added += 1


func _process(_delta: float) -> void:
	if not _staged:
		_frames += 1
		if _frames > WARM_FRAMES:
			queue_free()
		return
	if _staged_done:
		return
	match _phase:
		0:
			current_label = "Post-processing effects"
			_setup_post_effects(_vp)
			_phase = 1
			done_count = 1
		1:
			current_label = "Hover & fluid overlays"
			_setup_hover_and_fluid(_vp)
			_phase = 2
			done_count = 2
		2:
			current_label = "Alt-mode GPU icons"
			_setup_alt_icons(_vp)
			_setup_ground_cover(_vp)
			done_count = 3
			_hold_frames = 0
			if item_warm_on():
				_phase = 3
			elif complete_on():
				_split_ctx = _new_item_ctx()
				_phase = 7
			else:
				_phase = 4
		3:
			if not split_on():
				current_label = "Item & character pipelines"
				_setup_items(_vp)
				done_count = 4
				if complete_on():
					_split_ctx = _new_item_ctx()
					_phase = 7
				else:
					_phase = 4
					_hold_frames = 0
			else:
				current_label = "Item & character pipelines"
				_split_ctx = _new_item_ctx()
				_setup_primary_items(_vp, _split_ctx)
				var v2_stats := _setup_belt_v2_items(_vp, _split_ctx["cards"], _split_ctx["looks_script"],
					_split_ctx["white_tex"], _split_ctx["paths_tex"], _split_ctx["formats"])
				_split_ctx["belt_v2_surfaces"] = int(v2_stats["belt_v2_surfaces"])
				_split_ctx["belt_v2_contact"] = int(v2_stats["belt_v2_contact"])
				done_count = 4
				_phase = 5
		5:
			current_label = "Shadow-only pipelines"
			_split_ctx["shadow_surfaces"] = _setup_shadow_passes(_vp, _split_ctx["looks_script"],
				_split_ctx["paths_tex"], _split_ctx["formats"])
			done_count += 1
			_entity_chunk_idx = 0
			_phase = 6
		6:
			var start := _entity_chunk_idx * ENTITY_CHUNK_SIZE
			var end := mini(start + ENTITY_CHUNK_SIZE, ENTITY_SHADERS.size())
			current_label = "Entity pipelines (%d/%d)" % [_entity_chunk_idx + 1, _entity_chunks()]
			var chunk: Array[Shader] = []
			chunk.assign(ENTITY_SHADERS.slice(start, end))
			_split_ctx["entity_surfaces"] = int(_split_ctx["entity_surfaces"]) + _setup_entity_chunk(
				_vp, _split_ctx["looks_script"], _split_ctx["formats"], chunk, _split_ctx["seen_entity_shaders"])
			done_count += 1
			_entity_chunk_idx += 1
			if _entity_chunk_idx * ENTITY_CHUNK_SIZE >= ENTITY_SHADERS.size():
				if complete_on():
					_phase = 7
				else:
					_finish_item_stats(_vp, _split_ctx)
					_split_ctx = {}
					_hold_frames = 0
					_phase = 4
		7:
			if _split_ctx.is_empty():
				_split_ctx = _new_item_ctx()
			if not split_on():
				current_label = "World, FX & rocket pipelines"
				_split_ctx["complete_fx_surfaces"] = _setup_complete_fx_ui_rocket(_vp, _split_ctx)
				_split_ctx["complete_world_surfaces"] = _setup_complete_world_terrain(_vp, _split_ctx)
				done_count += 1
				if item_warm_on():
					_merge_complete_stats(_vp, _split_ctx)
				else:
					_finish_item_stats(_vp, _split_ctx)
				_split_ctx = {}
				_hold_frames = 0
				_phase = 4
			else:
				current_label = "FX, UI & rocket pipelines"
				_split_ctx["complete_fx_surfaces"] = _setup_complete_fx_ui_rocket(_vp, _split_ctx)
				done_count += 1
				_phase = 8
		8:
			current_label = "Terrain, horizon & character pipelines"
			_split_ctx["complete_world_surfaces"] = _setup_complete_world_terrain(_vp, _split_ctx)
			done_count += 1
			_finish_item_stats(_vp, _split_ctx)
			_split_ctx = {}
			_hold_frames = 0
			_phase = 4
		4:
			_hold_frames += 1
			if _hold_frames >= WARM_FRAMES:
				done = true
				finished = true
				_staged_done = true
				if _vp != null and is_instance_valid(_vp):
					if _vp.get_parent() == self:
						remove_child(_vp)
					_vp.queue_free()
					_vp = null
				print("Render warm-up (staged): hover marks, Alt-mode card shader, post effects set up")
				set_process(false)
