extends Node3D
## Lamps at night. A lamp is lit when the mod reports it working (it has power) and it is dark
## enough, like Factorio's lamps; one the mod reports without power (`pw`) stays dark even if its
## working state is stale, and at low power it glows dimmer. Every lit lamp's glass glows as
## Factorio draws a lit lamp: its light picture (picture_on, small-lamp/lamp-light.png from the
## install) over the lamp, a glow on a card facing the camera (K5: the white ball 0.8 tiles up sat
## over the model's 0.6-tile head, which stayed dark); only the ones nearest the camera get a real
## light, just over the head, so it lights the lamp itself and the ground round it, since each light
## costs rendering time. On an add-on's hills (ground_height.gd) the glows and lights are lifted with
## the ground, as the lamps' models are in their shader. K10: a lamp its circuit network or its window
## colours (the bridge's `st` `lc`, world.lamp_colors) glows and lights in that colour, as Factorio
## tints its picture_on and light; a white one keeps the warm look. K20: a lamp set to Always on (`st`
## `ao`, world.lamp_always) is lit by day too while the game says it works. By day Factorio draws it
## with its picture_on as it is, and its light shows little against the daylight, so the glow is
## dimmer (it is added over a sunlit lamp) and the light faint; from dusk both are as at night. Plain
## lamps keep waiting for the dark: the game turns them off by day, and one whose state isn't heard
## any more (out of the bridge's square) must not stay lit into the day.

const ProtoDB := preload("res://scripts/world/protos.gd")
const FluidsPower := preload("res://scripts/world/fluids_power.gd")
const GroundHeight := preload("res://scripts/world/ground_height.gd")
const ItemIcons := preload("res://scripts/world/item_icons.gd")
const ViewPriority := preload("res://scripts/world/view_priority.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

static var _shared_native: Variant = null

## Factorio's lamps come on spread between these two (the lamp prototype's
## darkness_for_all_lamps_off and _on): each at its own point.
const ON_DARKNESS := 0.3
const ALL_ON_DARKNESS := 0.5
const MAX_LIGHTS := 48
const MAX_BULBS := 8192
## Full detail (full_detail.gd, a screenshot): every lit lamp up to these, with a real light each.
## FULL_LIGHTS stays under Godot's clustered limit (rendering/limits/cluster_builder/max_clustered_elements,
## 1024 lights, decals and probes in view) with room for the rest.
const FULL_LIGHTS := 448
const FULL_BULBS := 65536
const SPLAT_SHADER := preload("res://shaders/lamp_lightmap_splat.gdshader")
const Switches := preload("res://scripts/switches.gd")
const GROUND_SPLAT_SHADER := preload("res://shaders/lamp_ground_splat.gdshader")
const Visuals := preload("res://scripts/world/visuals.gd")
const LampColor := preload("res://scripts/world/lamp_color.gd")
const GLOBAL_TEX := &"f3d_lamp_light"
const GLOBAL_GROUND := &"f3d_lamp_ground"
const GLOBAL_TINT := &"f3d_lamp_tint"
const GLOBAL_RECT := &"f3d_lamp_light_rect"
const LIGHTMAP_SIZE := 512
const LIGHTMAP_RECENTRE := 64.0
const LIGHTMAP_GAIN := 0.95
const LIGHT_ENERGY := 0.9
const DIM_LIGHT_ENERGY := 0.4
const FAR_LIGHT_RANGE := 22.0
const FAR_COLORED_RANGE := 12.0
const NEAR_GROUND_GAIN := 0.55
## Detail light budget & reach scaled from far_chunks.detail_distance() by Settings > Graphics > Level of detail.
const LOD_TIERS := {"low": [0.65, 64], "medium": [1.0, 128], "high": [1.35, 224], "ultra": [1.65, 288]}
const DETAIL_DIST_MIN := 32.0
const DETAIL_DIST_MAX := 280.0
const FADE_FRAC := 0.25
## The ground under lamps as Factorio lights it (row lamp-light; `--lamp-circle=old`: each lamp's real light on the ground,
## brightest at its foot and fading from there). Factorio lays one round picture for every lamp (core/graphics/
## light-medium.png, even in its middle and soft at its edge) into a map of light, adds them up, and stops at full day; the
## ground takes that much of its day back. So the ground gets a map of its own here, in shares of the day
## (lamp_ground_splat.gdshader, lamp_light.gdshaderinc), and the lamps' real lights leave it out (Visuals.GROUND_LAYER).
## What stands on it reads the same map and shows its day as the ground does, sides and tops as by day; the real lights,
## which gave it light before, stay at REAL_SHARE of their strength, for a highlight towards the lamp and for the odd
## thing drawn with a plain material. A quarter: beside a lamp that adds a tenth to a belt's top (it was a third of a day).
## Only in a look that asks for it ("lamp_circle", the Factorio look): the others keep their lamps as they are.
## GROUND_INTENSITY and GROUND_SIZE: the small lamp's `light` {intensity 0.9, size 40}. GROUND_REACH: tiles of radius for
## one of `size`, measured in Factorio at midnight (tools/look pictures `lamps-night` against `lamps-noon`, sixteen
## lamps: the sum of these circles stands within 3 hundredths of the picture everywhere, with 16 to 17 tiles for 40; the
## docs call it "the radius" and say it looks smaller). A coloured lamp shines as far as a white one, in its colour.
const GROUND_INTENSITY := 0.9
const GROUND_SIZE := 40.0
const GROUND_REACH := 0.42
const REAL_SHARE := 0.25
static var old_circle := Switches.value("--lamp-circle") == "old"
## `--far-lights=old`: keep the fixed 48 real lights around focus with no LOD scaling or far lightmap.
static var legacy_lights := Switches.has("--far-lights=old")
static var _black_tex: ImageTexture
## The layer whose map the ground's shader reads: the last one that set it. The menu's backdrop has one too, and goes
## only after the joined game's is there (and the other way round).
static var map_owner := 0
## The lamp's glass (its models' heads reach 0.6 tiles), where the glow is centred, and the light
## just over the head: the head's top and the ground round the lamp face it.
const GLASS_HEIGHT := 0.45
const LIGHT_HEIGHT := 0.9
## Factorio's lamp-light.png: 90 x 78 pixels at scale 0.5 (1.4 x 1.2 tiles), its glow 9 pixels below
## the picture's middle: the card is raised that much, so the glow is centred on the glass.
const GLOW_SIZE := Vector2(90.0, 78.0) / 64.0
const GLOW_RAISE := 9.0 / 64.0
## The card is drawn this far towards the camera, in front of the lamp's own head, which would hide
## the glow's middle (Factorio draws the picture over the sprite); buildings in front still hide it.
const GLOW_FORWARD := 0.45
## Additive, slightly warm: the glass reads lit without excessive glare.
const GLOW_COLOR := Color(1.05, 0.98, 0.82)
## A lamp at low power, as its light (0.7 of 1.6).
const DIM_GLOW := Color(0.45, 0.45, 0.45)
## An always-on lamp in full daylight (K20): its glow's share (the card adds to the sunlit lamp, where
## Factorio lays its white picture over it: the glass reads lit without blooming) and its light's (it
## shows little by day in Factorio). Both rise to 1 as the darkness reaches ON_DARKNESS.
const DAY_GLOW := 0.3
const DAY_LIGHT := 0.15
const REFRESH := 0.5
## A white lamp's light with `--lamp-light=warm`, as before.
const LIGHT_COLOR := Color(1.0, 0.86, 0.6)
## The usual one: Factorio's own, plain white (the lamp prototypes' light colour, 1, 1, 1; measured beside a lamp
## at midnight the ground is its noon picture to the digit). As strong as the warm one's red, which already lit the
## ground as bright as by day; the glow as bright as the warm one.
const WHITE_GLOW := Color(0.98, 0.98, 0.98)
## N6 (owner: "a larger radius of light, maybe double"): range 18 with a gentler fall-off
## (attenuation 0.42) lights the ground wider around every lamp, and the 2D lightmap extends the
## outer ground pool out to 22 tiles like Factorio's 40-tile lamp pool. `--lamp-radius=old`: 7 and 1.0.
const LIGHT_RANGE := 18.0
const LIGHT_ATTENUATION := 0.42
const OLD_LIGHT_RANGE := 7.0
const OLD_ATTENUATION := 1.0
## A coloured lamp's light reaches less far: Factorio draws it with light_when_colored (no light in the
## small lamp's prototype) and a coloured glow 6 tiles across, where the white light is 40. The same
## share of the white light's range as before (4 of 7).
const COLORED_RANGE := LIGHT_RANGE * 4.0 / 7.0
const OLD_COLORED_RANGE := 4.0

var protos: ProtoDB
## The world mirror: entities and machine working states.
var world: Node3D
## 0 in daylight, ~0.85 at night. Set by main from the `sky` messages.
var darkness := 0.0
var focus := Vector2.ZERO
## fluids_power.gd, for machines short of power (optional).
var power: Node
## The remote view's fog (remote_fog.gd): lamps no radar sees stay dark under it (G18).
var fog: Node
## Who says how much of the day is left (looks.gd lamp_day_put); without it the fires' share is reckoned in full dark.
var day_source: Node
## LOD detail distance source (world.far_chunks), WorkingGlow layer, and SignalLights layer.
var far_chunks: Node
var working_glow: Node
var signal_lights: Node
var far_lights_enabled := not legacy_lights

var _lights: Array[OmniLight3D] = []
## The lights' reach (N6, or the old one with `--lamp-radius=old`).
var light_range := LIGHT_RANGE
## A white lamp's light and glow: set white in _ready, but with `--lamp-light=warm`.
var light_color := LIGHT_COLOR
var glow_color := GLOW_COLOR
var colored_range := COLORED_RANGE
var attenuation := LIGHT_ATTENUATION
## Lamps given real lights, and glows ("bulbs") drawn (full_detail.gd raises both, then puts them back).
var max_lights := MAX_LIGHTS
var max_bulbs := MAX_BULBS
## Refreshed since full detail came on or off (full_detail.gd's settle check).
var refreshed := true
var _lod_quality := ""
var _custom_lod_distance := 0.0
var _base_max_lights := MAX_LIGHTS
var _full_detail := false
var _detail_distance := DETAIL_DIST_MIN
var _bulbs: MultiMeshInstance3D
## Where each glow drawn is centred (the lamp's glass), nearest the focus first, and its instance
## colour (white, dimmer at low power, or the lamp's own colour).
var _spots := PackedVector3Array()
var _tints := PackedColorArray()
var _real_weights := PackedFloat32Array()
var _height_cache := {}  # Vector2 -> Vector3(height, GroundHeight.version_at() and version() it was read at)
var _height_ver := -1
var _bulb_buf := PackedFloat32Array()
var _timer := 0.0
var _lit := 0
## The lamps in each chunk (unit numbers), found again when a chunk's entities change: going
## through every machine's working state for the lamps among them took ~4 ms twice a second at night
## on the owner's save.
var _lamps := {}  # chunk -> Array of units
var _is_lamp := {}  # proto id -> bool
var _hint_always := {}  # unit -> true for loaded distant lamps carrying `(extra.lp & 2) != 0`
var _chunk_always := {}  # chunk -> Array of units in `_hint_always`
var _map_vp: SubViewport
var _map_splats: MultiMeshInstance2D
var _map_origin := Vector2.ZERO
var _map_step := 2.0
var _map_active := false
var _map_splat_count := 0
var _map_tex_bound := false
var _ground_vp: SubViewport
var _ground_splats: MultiMeshInstance2D
var _ground_count := 0
var _even := false  # even_ground() as the lights and the shaders were last told
var _native: Variant = null


static func _ensure_shared_native() -> Variant:
	if _shared_native == null and NativeLibrary.ensure() and ClassDB.class_exists(&"LightCullNative"):
		_shared_native = ClassDB.instantiate(&"LightCullNative")
	return _shared_native


func _ensure_native() -> Variant:
	if _native == null and NativeLibrary.ensure() and ClassDB.class_exists(&"LightCullNative"):
		_native = ClassDB.instantiate(&"LightCullNative")
	return _native


func _ready() -> void:
	if old_radius():
		light_range = OLD_LIGHT_RANGE
		colored_range = OLD_COLORED_RANGE
		attenuation = OLD_ATTENUATION
	if white_light():
		light_color = Color.WHITE
		glow_color = WHITE_GLOW
	var quad := QuadMesh.new()
	quad.size = GLOW_SIZE
	quad.center_offset = Vector3(0.0, GLOW_RAISE, 0.0)
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	m.depth_draw_mode = BaseMaterial3D.DEPTH_DRAW_DISABLED
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	m.billboard_mode = BaseMaterial3D.BILLBOARD_ENABLED
	# The quad's normal faces the camera once it is a billboard: growing along it brings it forward.
	m.grow = true
	m.grow_amount = GLOW_FORWARD
	m.albedo_color = glow_color
	m.albedo_texture = glow_texture()
	m.vertex_color_use_as_albedo = true  # each lamp's instance colour: dimmer at low power
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.mesh = quad
	mm.instance_count = 0
	_bulbs = MultiMeshInstance3D.new()
	_bulbs.name = "LampGlows"
	_bulbs.multimesh = mm
	_bulbs.material_override = m
	_bulbs.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_bulbs)
	_setup_lightmap()
	_add_lights(MAX_LIGHTS)
	if world != null and world.has_signal("entities_changed"):
		world.entities_changed.connect(_on_entities_changed)
	if world != null and world.has_signal("world_reset"):
		world.connect("world_reset", _on_world_reset)


## The world was forgotten: its lamps with it (prototype ids too may be another game's), looked at again in
## the next frame.
func _on_world_reset() -> void:
	_lamps.clear()
	_is_lamp.clear()
	_hint_always.clear()
	_chunk_always.clear()
	_timer = REFRESH


func _exit_tree() -> void:
	_height_cache.clear()
	if map_owner == get_instance_id():
		_clear_lightmap_global()
		RenderingServer.global_shader_parameter_set(GLOBAL_TEX, _ensure_black_tex())
		RenderingServer.global_shader_parameter_set(GLOBAL_GROUND, _ensure_black_tex())
		RenderingServer.global_shader_parameter_set(GLOBAL_TINT, Vector4(1.0, 1.0, 1.0, 0.0))
		map_owner = 0
	_map_tex_bound = false


static func _ensure_black_tex() -> ImageTexture:
	if _black_tex == null:
		var img := Image.create(1, 1, false, Image.FORMAT_RGBA8)
		img.fill(Color(0.0, 0.0, 0.0, 0.0))  # (alpha is white lamps' light in the circles' map)
		_black_tex = ImageTexture.create_from_image(img)
	return _black_tex


## A picture of light over the ground round the camera, drawn when a refresh asks for it.
func _new_map(title: String) -> SubViewport:
	var vp := SubViewport.new()
	vp.name = title
	vp.disable_3d = true
	vp.transparent_bg = true
	vp.use_hdr_2d = true
	vp.size = Vector2i(LIGHTMAP_SIZE, LIGHTMAP_SIZE)
	vp.render_target_clear_mode = SubViewport.CLEAR_MODE_ALWAYS
	vp.render_target_update_mode = SubViewport.UPDATE_DISABLED
	add_child(vp)
	return vp


func _setup_lightmap() -> void:
	_map_vp = _new_map("FarLightmap")
	var quad := QuadMesh.new()
	quad.size = Vector2(2.0, 2.0)
	var mat := ShaderMaterial.new()
	mat.shader = SPLAT_SHADER
	mat.set_shader_parameter("atten_power", attenuation)
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_2D
	mm.use_custom_data = true
	mm.mesh = quad
	mm.instance_count = 0
	_map_splats = MultiMeshInstance2D.new()
	_map_splats.name = "FarSplats"
	_map_splats.multimesh = mm
	_map_splats.material = mat
	_map_vp.add_child(_map_splats)
	_setup_ground_map()
	_bind_map()
	_clear_lightmap_global()


## The map of the ground's light: as the far lamps' map in size, place and pace (they share the rect).
func _setup_ground_map() -> void:
	var nat: Variant = _ensure_native()
	if old_circle or legacy_lights or nat == null or not nat.has_method("pack_lamp_ground"):
		return
	_ground_vp = _new_map("GroundLightmap")
	var quad := QuadMesh.new()
	quad.size = Vector2(2.0, 2.0)
	var mat := ShaderMaterial.new()
	mat.shader = GROUND_SPLAT_SHADER
	mat.set_shader_parameter("light_picture", light_picture())
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_2D
	mm.use_custom_data = true
	mm.mesh = quad
	_ground_splats = MultiMeshInstance2D.new()
	_ground_splats.name = "GroundSplats"
	_ground_splats.multimesh = mm
	_ground_splats.material = mat
	_ground_vp.add_child(_ground_splats)


## Factorio's round light, its strength in alpha; without an install the same shape by formula (within two hundredths of it).
static func light_picture() -> Texture2D:
	var dir := ItemIcons.factorio_data_dir()
	var path := dir.path_join("core/graphics/light-medium.png")
	var image: Image = null
	if dir != "" and FileAccess.file_exists(path):
		image = Image.load_from_file(path)
	if image == null or image.is_empty():
		image = Image.create(150, 150, false, Image.FORMAT_RGBA8)
		for y in 150:
			for x in 150:
				var d := Vector2(x + 0.5 - 75.0, y + 0.5 - 75.0).length() / 75.0
				image.set_pixel(x, y, Color(1.0, 1.0, 1.0, exp(-4.83 * pow(d, 3.24)) if d < 1.0 else 0.0))
	image.convert(Image.FORMAT_RGBA8)
	return ImageTexture.create_from_image(image)


## Whether lamps light by Factorio's circles now: the map is there and the look in use asks for them.
func even_ground() -> bool:
	return _ground_vp != null and far_lights_enabled and not legacy_lights and is_instance_valid(day_source) \
		and day_source.has_method("lamp_circle") and bool(day_source.call("lamp_circle"))


## Tells the lights and the shaders when that has changed (another look, the far lights' setting).
func _follow_look() -> void:
	if even_ground() == _even:
		return
	_even = not _even
	for light in _lights:
		light.light_cull_mask = _light_mask()
	if map_owner == get_instance_id():
		_put_tint()


## The lamps' real lights leave the ground to the map, when it is there.
func _light_mask() -> int:
	return 0xFFFFFFFF & ~Visuals.GROUND_LAYER if even_ground() else 0xFFFFFFFF


func _bind_map() -> void:
	RenderingServer.global_shader_parameter_set(GLOBAL_TEX, _map_vp.get_texture())
	if _ground_vp != null:
		RenderingServer.global_shader_parameter_set(GLOBAL_GROUND, _ground_vp.get_texture())
	_map_tex_bound = true
	map_owner = get_instance_id()


func _clear_lightmap_global() -> void:
	_map_active = false
	_map_splat_count = 0
	if _map_splats != null and _map_splats.multimesh != null:
		_map_splats.multimesh.visible_instance_count = 0
	_ground_count = 0
	if _ground_splats != null:
		_ground_splats.multimesh.visible_instance_count = 0
	# (w stays while the lamps' lights leave the ground out: it has no lamp on it then, not the other map's light.)
	_put_tint()
	RenderingServer.global_shader_parameter_set(GLOBAL_RECT, Vector4(_map_origin.x, _map_origin.y, _map_step, 0.0))


func _put_tint() -> void:
	var c := light_color.srgb_to_linear()
	if is_instance_valid(day_source) and day_source.get("lamp_noon_put") is Vector3:
		var noon: Vector3 = day_source.get("lamp_noon_put")
		c = Color(c.r * noon.x, c.g * noon.y, c.b * noon.z)
	RenderingServer.global_shader_parameter_set(GLOBAL_TINT, Vector4(c.r, c.g, c.b, 1.0 if even_ground() else 0.0))


## `--lamp-radius=old`: the lights' reach before N6.
static func old_radius() -> bool:
	for arg in Switches.args():
		if arg == "--lamp-radius=old":
			return true
	return false


## `--lamp-light=white` or `=warm` (lamp_color.gd has the default).
static func white_light() -> bool:
	return LampColor.white()


## Factorio's lit lamp's picture (its light in alpha), or without an install a soft round glow of
## its size, brightest on the glass.
static func glow_texture() -> Texture2D:
	var dir := ItemIcons.factorio_data_dir()
	var path := dir.path_join("base/graphics/entity/small-lamp/lamp-light.png")
	var image: Image = null
	if dir != "" and FileAccess.file_exists(path):
		image = Image.load_from_file(path)
	if image == null or image.is_empty():
		image = Image.create(90, 78, false, Image.FORMAT_LA8)
		for y in 78:
			for x in 90:
				var d := Vector2((x - 45.0) / 30.0, (y - 48.0) / 22.0).length()
				var a := clampf(1.0 - d, 0.0, 1.0)
				image.set_pixel(x, y, Color(1.0, 1.0, 1.0, a * a))
	image.convert(Image.FORMAT_RGBA8)
	image.generate_mipmaps()
	return ImageTexture.create_from_image(image)


## 0xRRGGBB (the bridge's `lc`) as a colour.
static func rgb_color(rgb: int) -> Color:
	return Color8((rgb >> 16) & 255, (rgb >> 8) & 255, rgb & 255)


## The glow card's instance colour for a lamp showing `c`: the card's albedo (GLOW_COLOR) multiplies it
## in linear light, so each channel's share of it is taken out again, and the coloured glow is as bright
## as the white one's brightest channel.
static func glow_tint(c: Color) -> Color:
	var nat: Variant = _ensure_shared_native()
	return nat.glow_tint(c, GLOW_COLOR)


func _add_lights(n: int) -> void:
	while _lights.size() < n:
		var light := OmniLight3D.new()
		light.light_color = light_color
		light.light_energy = LIGHT_ENERGY
		light.omni_range = light_range
		light.omni_attenuation = attenuation
		light.light_cull_mask = _light_mask()
		light.visible = false
		add_child(light)
		_lights.append(light)


## Smooth 1->0 cross-fade between `lo` and `hi` tiles without edge discontinuities.
static func smooth_fade(lo: float, hi: float, d: float) -> float:
	var nat: Variant = _ensure_shared_native()
	return float(nat.smooth_fade(lo, hi, d))


## Camera frustum planes oriented so `(sign * p.distance_to(pt)) <= margin` holds inside view.
static func frustum_context(cam: Camera3D) -> Dictionary:
	if cam == null or not cam.is_inside_tree():
		return {}
	var raw: Array[Plane] = cam.get_frustum()
	if raw.size() != 6:
		return {}
	var depth := clampf(cam.near + 2.0, 0.5, maxf(cam.far * 0.5, 1.0))
	var xf := cam.global_transform
	var ahead := xf.origin - xf.basis.z * depth
	var nat: Variant = _ensure_shared_native()
	var packed: PackedFloat32Array = nat.build_frustum(raw, ahead)
	return {"packed": packed}


static func in_frustum(ctx: Dictionary, pt: Vector3, margin: float) -> bool:
	if ctx.is_empty():
		return true
	var packed: PackedFloat32Array = ctx.get("packed", PackedFloat32Array())
	if packed.is_empty():
		return true
	var nat: Variant = _ensure_shared_native()
	return bool(nat.point_in_frustum(packed, pt, margin))


func apply_lod_quality(quality: String, custom_distance := 0.0) -> void:
	_lod_quality = quality
	_custom_lod_distance = maxf(custom_distance, 0.0)
	if legacy_lights:
		_base_max_lights = MAX_LIGHTS
	else:
		var tier: Array = LOD_TIERS.get(quality, LOD_TIERS["medium"])
		_base_max_lights = int(tier[1])
	if not _full_detail:
		max_lights = _base_max_lights
		_add_lights(max_lights)
		_timer = REFRESH


func set_far_lights_enabled(on: bool) -> void:
	far_lights_enabled = on and not legacy_lights
	_follow_look()
	if not far_lights_enabled:
		_clear_lightmap_global()
	_timer = REFRESH


func _compute_detail_distance() -> float:
	if _full_detail or legacy_lights or _lod_quality == "":
		return DETAIL_DIST_MIN if _lod_quality == "" and not _full_detail and not legacy_lights else INF
	var ref_d := 128.0 * clampf(_custom_lod_distance / 48.0, 0.25, 3.0) if _custom_lod_distance > 0.0 else 128.0
	if far_chunks != null and far_chunks.has_method("detail_distance"):
		var fd := float(far_chunks.call("detail_distance"))
		if fd > 0.0:
			ref_d = fd
	var scale := 1.0
	if _custom_lod_distance <= 0.0:
		var tier: Array = LOD_TIERS.get(_lod_quality, LOD_TIERS["medium"])
		scale = float(tier[0])
	return clampf(ref_d * scale, DETAIL_DIST_MIN, DETAIL_DIST_MAX)


## Every lit lamp lit and with a light (a screenshot), or back to the nearest LOD cap. Refreshed
## on the next frame; the lights made for it stay, hidden, for the next shot.
func set_full_detail(on: bool) -> void:
	_full_detail = on
	max_lights = FULL_LIGHTS if on else _base_max_lights
	max_bulbs = FULL_BULBS if on else MAX_BULBS
	_add_lights(max_lights)
	_timer = REFRESH
	refreshed = false


func _on_entities_changed(c: Vector2i) -> void:
	var old_always: Variant = _chunk_always.get(c)
	if old_always is Array:
		for u in old_always as Array:
			_hint_always.erase(int(u))
	_chunk_always.erase(c)
	var cv = world.chunks.get(c)
	if cv == null:
		_lamps.erase(c)
		return
	var units: Array = []
	var always_units: Array = []
	for rec in cv.entities.values():
		var lamp = _is_lamp.get(rec.proto_id)
		if lamp == null:
			var proto: ProtoDB.EntityProto = protos.entity(rec.proto_id) if protos != null else null
			lamp = proto != null and proto.type == "lamp"
			_is_lamp[rec.proto_id] = lamp
		if lamp:
			units.append(rec.unit)
			if (int(rec.extra.get("lp", 0)) & 2) != 0:
				always_units.append(rec.unit)
				_hint_always[rec.unit] = true
	if units.is_empty():
		_lamps.erase(c)
	else:
		_lamps[c] = units
	if not always_units.is_empty():
		_chunk_always[c] = always_units


func lit_count() -> int:
	return _lit


## How dark it must be before this lamp comes on: a point of its own between ON_DARKNESS and
## ALL_ON_DARKNESS, the same every time (unit numbers run in order; the golden ratio scatters them).
static func on_at(unit: int) -> float:
	return lerpf(ON_DARKNESS, ALL_ON_DARKNESS, fposmod(float(unit) * 0.6180339887, 1.0))


## Adds the lamp to those lit this refresh when the game says it works (or its snapshot hint says
## powered outside `focus.r`), it has power, it is in view of the remote view's radars, and its
## colour isn't black.
func _light_up(unit: int, cand_pos: PackedVector2Array, cand_col: PackedColorArray,
		cand_flags: PackedByteArray, night_ok: bool, check_fog := false) -> void:
	var rec = world.entities.get(unit)
	if rec == null or (check_fog and not fog.seen(rec.pos)):
		return
	if power != null and power.has_no_power(unit):
		return
	var rgb := -1
	if world.working.has(unit):
		if int(world.working[unit]) != 1:
			return
		rgb = int(world.lamp_colors.get(unit, -1))
	else:
		var lp := int(rec.extra.get("lp", 0))
		if lp <= 0 or (not night_ok and (lp & 2) == 0):
			return
		rgb = int(rec.extra.get("lc", -1))
	if rgb == 0:
		return  # black: Factorio's lamp shows nothing
	cand_pos.append(rec.pos)
	var fl := 0
	if power != null and power.power_state(unit) == FluidsPower.LOW_POWER:
		fl |= 1
	if rgb > 0:
		fl |= 2
		cand_col.append(rgb_color(rgb))
	else:
		cand_col.append(Color.WHITE)
	cand_flags.append(fl)


func _process(delta: float) -> void:
	_timer += delta
	if _timer < REFRESH:
		return
	_timer = 0.0
	_follow_look()
	var cand_pos := PackedVector2Array()
	var cand_col := PackedColorArray()
	var cand_flags := PackedByteArray()
	var want_far_map := far_lights_enabled and not legacy_lights and darkness > 0.01
	if world != null and protos != null:
		var always: Dictionary = world.lamp_always
		var fogging: bool = fog != null and fog.hiding()
		var work_map: Dictionary = world.working
		if darkness >= ON_DARKNESS:
			var near_only := not _full_detail and (not far_lights_enabled or legacy_lights)
			var near_chunk_d := LIGHT_RANGE + 48.0 + 22.63
			var near_chunk_d2 := near_chunk_d * near_chunk_d
			var all_on := darkness >= ALL_ON_DARKNESS
			for c in _lamps.keys():
				if not world.chunks.has(c):
					_lamps.erase(c)
					var dead_always: Variant = _chunk_always.get(c)
					if dead_always is Array:
						for u in dead_always as Array:
							_hint_always.erase(int(u))
					_chunk_always.erase(c)
					continue
				if near_only or fogging:
					var cc := Vector2(c) * 32.0 + Vector2(16.0, 16.0)
					if near_only and cc.distance_squared_to(focus) > near_chunk_d2:
						continue
					if fogging and not fog.seen(cc):
						continue
				for unit_var in _lamps[c]:
					var unit := int(unit_var)
					var night_ok := all_on or darkness >= on_at(unit)
					if night_ok or always.has(unit) or (not work_map.has(unit) and _hint_always.has(unit)):
						_light_up(unit, cand_pos, cand_col, cand_flags, night_ok, false)
		else:
			# By day only lamps set to Always on can be lit (K20): live `ao` plus distant snapshot hints.
			var seen_always := {}
			for unit_var in always.keys():
				var u := int(unit_var)
				seen_always[u] = true
				_light_up(u, cand_pos, cand_col, cand_flags, false, fogging)
			for unit_var in _hint_always.keys():
				var u := int(unit_var)
				if seen_always.has(u) or work_map.has(u):
					continue
				if world.entities.get(u) == null:
					_hint_always.erase(u)
					continue
				_light_up(u, cand_pos, cand_col, cand_flags, false, fogging)
	# Full from dusk on; an always-on lamp in daylight glows dimmer, its light faint (K20).
	var night := clampf(darkness / ON_DARKNESS, 0.0, 1.0)
	var glow_share := lerpf(DAY_GLOW, 1.0, night)
	var light_share := lerpf(DAY_LIGHT, 1.0, night)
	_detail_distance = _compute_detail_distance()
	var cam := get_viewport().get_camera_3d() if is_inside_tree() and get_viewport() != null else null
	var use_frustum := not legacy_lights and not _full_detail and cam != null
	var fctx := frustum_context(cam) if use_frustum else {}
	var fpacked: PackedFloat32Array = fctx.get("packed", PackedFloat32Array()) if not fctx.is_empty() else PackedFloat32Array()
	var hr := GroundHeight.lift_range()
	var margin := LIGHT_RANGE + absf(hr.y - hr.x) + 4.0
	var near2 := 36.0 if ViewPriority.tight_cull else LIGHT_RANGE * LIGHT_RANGE * 4.0
	var nat: Variant = _ensure_native()
	_lit = int(nat.cull_lamps(cand_pos, focus, _detail_distance, near2, margin, LIGHT_HEIGHT, max_bulbs,
		use_frustum and not fpacked.is_empty(), fpacked))
	var ord: PackedInt32Array = nat.get_order()
	var mm := _bulbs.multimesh
	var hills := GroundHeight.version()
	var region_ver := GroundHeight.version_blocks
	if (hills != _height_ver and not region_ver) or _height_cache.size() > 16384:
		_height_cache.clear()
	_height_ver = hills
	# The glow and the light are placed here, on the CPU, so the hills' lift (done in the shaders for
	# the lamp's model and the ground) is added here, once: at the flat height they sat inside the
	# raised ground, every lamp on a hill dark at night (J19). Heights read again each refresh when
	# GroundHeight.version() changes (0 at once while the ground is flat), and then only where
	# GroundHeight.version_at() under the lamp moved (--ground-version=field: every lamp, as before).
	var heights := PackedFloat32Array()
	heights.resize(_lit)
	for i in _lit:
		var pos := cand_pos[ord[i]]
		var gh := NAN
		var hc: Variant = _height_cache.get(pos)
		if hc != null:
			var e: Vector3 = hc
			if int(e.z) == hills:
				gh = e.x
			elif GroundHeight.version_at(pos.x, pos.y) == int(e.y):
				gh = e.x
				_height_cache[pos] = Vector3(e.x, e.y, hills)
		if is_nan(gh):
			gh = GroundHeight.at(pos.x, pos.y)
			_height_cache[pos] = Vector3(gh, GroundHeight.version_at(pos.x, pos.y), hills)
		heights[i] = gh
	if _lit > 0 and mm.instance_count < _lit:
		mm.instance_count = maxi(_lit, mm.instance_count * 2)
	var use_old := old_radius()
	var far_white_rng := light_range if use_old else FAR_LIGHT_RANGE
	var far_col_rng := colored_range if use_old else FAR_COLORED_RANGE
	var params := PackedFloat64Array([
		glow_share, light_share, _detail_distance, GLASS_HEIGHT, LIGHT_HEIGHT,
		light_range, colored_range, far_white_rng, far_col_rng,
		glow_color.r, glow_color.g, glow_color.b, DIM_GLOW.r,
		light_color.r, light_color.g, light_color.b, LIGHT_ENERGY, DIM_LIGHT_ENERGY,
		FADE_FRAC, NEAR_GROUND_GAIN, LIGHTMAP_GAIN,
		float(max_lights), float(mm.instance_count),
		1.0 if _full_detail else 0.0,
		1.0 if legacy_lights else 0.0,
		1.0 if far_lights_enabled else 0.0,
		1.0 if ViewPriority.tight_cull else 0.0,
		1.0 if use_old else 0.0,
	])
	nat.pack_lamps(cand_pos, cand_col, cand_flags, heights, params)
	_bulb_buf = nat.get_bulb_buf()
	_spots = nat.get_spots()
	_tints = nat.get_tints()
	_real_weights = nat.get_real_weights()
	if _lit > 0:
		mm.buffer = _bulb_buf
		mm.custom_aabb = nat.get_bulb_aabb()
	else:
		mm.custom_aabb = AABB()
	mm.visible_instance_count = _lit
	refreshed = true
	var lv: PackedByteArray = nat.get_light_visible()
	var lp_arr: PackedVector3Array = nat.get_light_pos()
	var lc_arr: PackedColorArray = nat.get_light_col()
	var le_arr: PackedFloat32Array = nat.get_light_energy()
	var lr_arr: PackedFloat32Array = nat.get_light_range()
	var slot_n := mini(_lights.size(), lv.size())
	for i in slot_n:
		var light := _lights[i]
		if lv[i] == 0:
			light.visible = false
			continue
		light.visible = true
		light.position = lp_arr[i]
		light.light_energy = le_arr[i] * (REAL_SHARE if _even else 1.0)
		light.light_color = lc_arr[i]
		light.omni_range = lr_arr[i]
	for i in range(slot_n, _lights.size()):
		_lights[i].visible = false
	if want_far_map:
		_update_lightmap(nat, cand_pos, cand_col, cand_flags)
	elif _map_active or _map_splat_count != 0:
		_clear_lightmap_global()


func _update_lightmap(nat: Variant, cand_pos: PackedVector2Array, cand_col: PackedColorArray, cand_flags: PackedByteArray) -> void:
	if _map_vp == null or _map_splats == null or not far_lights_enabled or legacy_lights or darkness <= 0.01:
		if _map_active or _map_splat_count != 0:
			_clear_lightmap_global()
		return
	var extra_pos := PackedVector2Array()
	var extra_col := PackedColorArray()
	var extra_energy := PackedFloat32Array()
	var extra_rng := PackedFloat32Array()
	for src: Node in [working_glow, signal_lights]:
		if src == null or not src.has_method("far_glows"):
			continue
		var extra_glows: Variant = src.call("far_glows")
		if extra_glows is Array:
			for g_var in extra_glows as Array:
				if not (g_var is Array):
					continue
				var g: Array = g_var
				if g.size() < 4:
					continue
				extra_pos.append(g[0] as Vector2)
				extra_col.append(g[1] as Color)
				extra_energy.append(float(g[2]))
				extra_rng.append(float(g[3]))
	var vr := int(world.get("view_radius")) if world != null and world.get("view_radius") != null else 10
	var want_step := 2.0 if vr <= 14 else (4.0 if vr <= 30 else 7.0)
	var half := float(LIGHTMAP_SIZE) * want_step * 0.5
	var center := _map_origin + Vector2(half, half)
	if not _map_active or not is_equal_approx(_map_step, want_step) or focus.distance_to(center) > LIGHTMAP_RECENTRE:
		_map_step = want_step
		half = float(LIGHTMAP_SIZE) * _map_step * 0.5
		_map_origin = Vector2(
			floorf((focus.x - half) / 32.0) * 32.0,
			floorf((focus.y - half) / 32.0) * 32.0)
	var count: int = int(nat.pack_lightmap_splats(extra_pos, extra_col, extra_energy, extra_rng,
		_map_origin, _map_step, LIGHTMAP_SIZE, LIGHTMAP_GAIN))
	_update_ground(nat, cand_pos, cand_col, cand_flags, extra_pos, extra_col, extra_energy, extra_rng)
	if count == 0 and _ground_count == 0:
		_clear_lightmap_global()
		return
	var sm := _map_splats.multimesh
	if sm.instance_count < count:
		sm.instance_count = maxi(count, sm.instance_count * 2)
	_put_tint()
	sm.visible_instance_count = count
	var kept_cpx: PackedVector2Array = nat.get_kept_cpx()
	var kept_rpx: PackedFloat32Array = nat.get_kept_rpx()
	var kept_custom: PackedColorArray = nat.get_kept_custom()
	for i in count:
		var cpx := kept_cpx[i]
		var rpx := kept_rpx[i]
		sm.set_instance_transform_2d(i, Transform2D(Vector2(rpx, 0.0), Vector2(0.0, rpx), cpx))
		sm.set_instance_custom_data(i, kept_custom[i])
	var mat := _map_splats.material as ShaderMaterial
	if mat != null:
		mat.set_shader_parameter("atten_power", attenuation)
	_map_vp.render_target_update_mode = SubViewport.UPDATE_ONCE
	if not _map_tex_bound:
		_bind_map()
	RenderingServer.global_shader_parameter_set(GLOBAL_RECT, Vector4(_map_origin.x, _map_origin.y, _map_step, 1.0))
	_map_active = true
	_map_splat_count = count

## Every lit lamp's circle, and the fires' and glows' (`extra_*`, as the far map takes them), into the circles' map.
func _update_ground(nat: Variant, cand_pos: PackedVector2Array, cand_col: PackedColorArray, cand_flags: PackedByteArray,
		extra_pos: PackedVector2Array, extra_col: PackedColorArray, extra_energy: PackedFloat32Array, extra_rng: PackedFloat32Array) -> void:
	_ground_count = 0
	if not even_ground():
		return
	var left := Vector3.ZERO
	var noon := 1.0
	if is_instance_valid(day_source) and day_source.get("lamp_day_put") is Vector4:
		var day: Vector4 = day_source.get("lamp_day_put")
		left = Vector3(day.x, day.y, day.z)
		noon = day.w
	var buffer: PackedFloat32Array = nat.pack_lamp_ground(cand_pos, cand_col, cand_flags, GROUND_INTENSITY,
		GROUND_INTENSITY * DIM_LIGHT_ENERGY / LIGHT_ENERGY, GROUND_SIZE * GROUND_REACH, extra_pos, extra_col, extra_energy, extra_rng,
		left, noon, _map_origin, _map_step, LIGHTMAP_SIZE)
	_ground_count = buffer.size() / 12
	var mm := _ground_splats.multimesh
	if _ground_count > 0:
		if mm.instance_count != _ground_count:
			mm.instance_count = _ground_count
		mm.buffer = buffer
	mm.visible_instance_count = _ground_count
	_ground_vp.render_target_update_mode = SubViewport.UPDATE_ONCE
