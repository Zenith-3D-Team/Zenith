extends RefCounted
## Shared placeholder meshes and materials, and the shape rules for entities that don't have a
## 3D model yet. A placeholder is the entity's selection box extruded to a height that suits
## its type, tinted with its map colour.

const ProtoDB := preload("res://scripts/world/protos.gd")
const PlainLit := preload("res://scripts/world/plain_lit.gd")
const TerrainShader := preload("res://shaders/terrain.gdshader")
const TerrainShoreShader := preload("res://shaders/terrain_shore.gdshader")
const Switches := preload("res://scripts/switches.gd")
const RenderReads := preload("res://scripts/world/render_reads.gd")
## --terrain-opt=old: the original ground, one surface and shader (terrain_old.gdshader) with the coast's
## quads in it; loaded only then.
const TERRAIN_OLD_SHADER := "res://shaders/terrain_old.gdshader"
static var terrain_opt_old: bool = Switches.has("--terrain-opt=old")
const WaterShader := preload("res://shaders/water.gdshader")
## The ground's render layer: terrain and water, flat decoratives and their grass. Every
## light reaches it but a look's fill light (looks.gd fill_light), which lights what stands on the ground, as Factorio
## lights its sprites, and leaves the ground's light and shadows the sun's and the ambient's.
const GROUND_LAYER := 1 << 16

## Placeholder height in tiles, by entity type.
const HEIGHTS := {
	"transport-belt": 0.15, "underground-belt": 0.45, "splitter": 0.35, "lane-splitter": 0.35,
	"loader": 0.4, "loader-1x1": 0.4, "linked-belt": 0.4,
	"inserter": 0.3, "pipe": 0.4, "pipe-to-ground": 0.45, "pump": 0.6, "heat-pipe": 0.25, "valve": 0.5,
	"straight-rail": 0.12, "half-diagonal-rail": 0.12, "curved-rail-a": 0.12, "curved-rail-b": 0.12,
	"legacy-straight-rail": 0.12, "legacy-curved-rail": 0.12, "rail-signal": 1.6, "rail-chain-signal": 1.6,
	"train-stop": 2.2, "electric-pole": 3.0, "lamp": 0.7, "power-switch": 0.8,
	"container": 0.8, "logistic-container": 0.8, "linked-container": 0.8, "infinity-container": 0.8,
	"assembling-machine": 2.2, "furnace": 1.6, "mining-drill": 1.4, "lab": 1.6, "boiler": 1.6,
	"generator": 2.0, "burner-generator": 1.6, "offshore-pump": 0.8, "storage-tank": 2.4, "radar": 2.6,
	"roboport": 2.6, "beacon": 2.0, "solar-panel": 0.5, "accumulator": 1.6, "reactor": 2.2,
	"rocket-silo": 4.0, "ammo-turret": 1.4, "electric-turret": 1.6, "fluid-turret": 1.4,
	"artillery-turret": 2.0, "turret": 1.2, "wall": 1.4, "gate": 1.2, "land-mine": 0.1,
	"arithmetic-combinator": 0.6, "decider-combinator": 0.6, "constant-combinator": 0.6,
	"selector-combinator": 0.6, "programmable-speaker": 1.4, "display-panel": 0.6,
	"tree": 3.0, "plant": 2.0, "simple-entity": 1.2, "simple-entity-with-owner": 1.0,
	"simple-entity-with-force": 1.0, "cliff": 2.5, "fish": 0.1, "resource": 0.15,
	"unit-spawner": 2.0, "market": 1.6, "agricultural-tower": 2.5,
	"unit": 0.9, "character": 1.7, "car": 1.4, "spider-vehicle": 2.0, "locomotive": 2.2,
	"cargo-wagon": 2.0, "fluid-wagon": 2.0, "artillery-wagon": 2.2,
	"logistic-robot": 0.4, "construction-robot": 0.4, "combat-robot": 0.4, "capture-robot": 0.4,
	"asteroid": 1.0, "spider-unit": 1.5, "segmented-unit": 1.5, "segment": 1.5,
}

## Types drawn as cones (canopies) instead of boxes.
const CONE_TYPES := {"tree": true, "plant": true}
## Types that fly: drawn this high above the ground.
## Logistic and construction robots: their model's middle (about 0.3 up) at the 1.5 tiles that
## lifts them the one tile up the screen Factorio draws them.
## Original waiting depth for packs without a rocket_sink or launch override.
const ROCKET_SINK := 15.5
static var rocket_sink := ROCKET_SINK  # Current pack, updated by Rockets on a model switch.
## Heights movers are drawn at by type. Robots fly well above the buildings, as Factorio draws them
## (H11: at 1.2 they skimmed the machines). A rocket waiting in its silo stands down in the shaft with
## its shoulder and nose visible through the hatch. Rockets starts the launch from that same height.
const FLYING := {"logistic-robot": 2.2, "construction-robot": 2.2, "combat-robot": 2.4, "capture-robot": 2.6,
	"rocket-silo-rocket": -ROCKET_SINK}
## Placeholders are drawn slightly smaller than their box so neighbours stay distinguishable.
const SHRINK := 0.92

static var _box: BoxMesh
static var _cone: CylinderMesh
static var _instance_material: ShaderMaterial
static var _terrain_material: ShaderMaterial
static var _terrain_shore_material: ShaderMaterial
static var _paving_border_material: ShaderMaterial
static var _terrain_chunk_mats: Array[WeakRef] = []  # chunks' own copies (make_chunk_terrain_material)
static var _terrain_chunk_mats_sweep := 256  # the list's length at which its dead refs are dropped
static var _water_material: ShaderMaterial


static func height_for(proto: ProtoDB.EntityProto) -> float:
	if HEIGHTS.has(proto.type):
		return HEIGHTS[proto.type]
	var s := proto.size()
	return clampf(minf(s.x, s.y) * 0.6, 0.3, 3.0)


static func flying_height(type: String) -> float:
	return -rocket_sink if type == "rocket-silo-rocket" else FLYING.get(type, 0.0)


## Positive flight height for hover previews, ghosts, blueprints and sprite stand-ins (excludes sunken rockets).
static func flight_lift(type: String) -> float:
	return maxf(0.0, flying_height(type))


## Ore patches: flat at low amounts, taller where the patch is rich.
static func resource_height(amount: int) -> float:
	var richness := clampf(log(maxf(amount, 1.0)) / log(10000.0), 0.0, 1.0)
	return 0.05 + 0.3 * richness


static func is_cone(proto: ProtoDB.EntityProto) -> bool:
	return CONE_TYPES.has(proto.type)


## Unit box, centred on the origin.
static func box_mesh() -> BoxMesh:
	if _box == null:
		_box = BoxMesh.new()
		_box.size = Vector3.ONE
	return _box


## Unit cone, centred on the origin.
static func cone_mesh() -> CylinderMesh:
	if _cone == null:
		_cone = CylinderMesh.new()
		_cone.top_radius = 0.0
		_cone.bottom_radius = 0.5
		_cone.height = 1.0
		_cone.radial_segments = 10
		_cone.rings = 1
	return _cone


## Takes its albedo from the per-instance colour of a MultiMesh.
static func instance_material() -> ShaderMaterial:
	if _instance_material == null:
		_instance_material = PlainLit.make()
	return _instance_material


## Land tiles: Factorio's tile pictures when terrain_textures.gd has them, else the tile's map
## colour (vertex colour) with procedural detail on top.
static func terrain_material() -> ShaderMaterial:
	if _terrain_material == null:
		_terrain_material = ShaderMaterial.new()
		if terrain_opt_old:
			_terrain_material.shader = load(TERRAIN_OLD_SHADER) as Shader
		else:
			_terrain_material.shader = TerrainShader
			# The coast's own material (terrain_shore.gdshader): the same parameters as this one, kept in
			# step by set_terrain_param().
			_terrain_shore_material = ShaderMaterial.new()
			_terrain_shore_material.shader = TerrainShoreShader
		if "--brick-depth=off" in OS.get_cmdline_user_args():  # brick-depth experiment
			set_terrain_param(&"brick_depth", false)
		for a in OS.get_cmdline_user_args():  # brick-depth experiment: --depth-ref=<m>, --brick-shade=<shadow>,<ao>
			if a.begins_with("--depth-ref="):
				set_terrain_param(&"depth_ref", float(a.get_slice("=", 1)))
			elif a.begins_with("--brick-shade="):
				var v := a.get_slice("=", 1).split(",")
				set_terrain_param(&"brick_shadow", float(v[0]))
				if v.size() > 1:
					set_terrain_param(&"brick_ao", float(v[1]))
		if not Switches.on("--relief-fade"):
			set_terrain_param(&"relief_fades", false)
		if Switches.has("--tile-finish=old") or not Switches.on("--tile-finish"):
			set_terrain_param(&"tile_finish", false)
		# --ground-rough=off: 0.2.2's one roughness and specular for natural ground and one for floors,
		# not each tile family's own (terrain_textures.gd SURFACES).
		if not Switches.on("--ground-rough"):
			set_terrain_param(&"per_tile_surface", false)
	return _terrain_material


## The coast's ground (terrain_mesher.gd shore, terrain_shore.gdshader): wet rim and shelves, cut with
## `discard` where the interior ground has none. With --terrain-opt=old the one ground material.
static func terrain_shore_material() -> ShaderMaterial:
	terrain_material()
	return _terrain_shore_material if _terrain_shore_material != null else _terrain_material


## How high the raised border stones along paving's edges stand (api.terrain.set_paving_borders; tiles, 0: the
## painted border, as ever). Moving it needs no new ground meshes; world.gd makes them when it leaves 0. The highest
## keeps the tallest stones (1.3 times as high) under a belt's surface.
const PAVING_BORDER_MAX := 0.12
## From this far (tiles) the stones sink into the painted border, gone at the second; their nodes a chunk later.
const PAVING_BORDER_FADE := Vector2(45.0, 60.0)
static var paving_borders := 0.0


static func set_paving_borders(height: float) -> void:
	height = clampf(height, 0.0, PAVING_BORDER_MAX) if is_finite(height) and not terrain_opt_old else 0.0
	if height == paving_borders:
		return
	paving_borders = height
	RenderingServer.global_shader_parameter_set(&"f3d_paving_border",
		Vector4(height, 1.0 if height > 0.0 else 0.0, PAVING_BORDER_FADE.x, PAVING_BORDER_FADE.y))


## The stones' material (paving_border.gdshader).
static func paving_border_material() -> ShaderMaterial:
	if _paving_border_material == null:
		_paving_border_material = ShaderMaterial.new()
		_paving_border_material.shader = load("res://shaders/paving_border.gdshader") as Shader
	return _paving_border_material


## Sets a shader parameter on the ground's materials, the interior's and the coast's (both read the same
## ones). Use it instead of terrain_material().set_shader_parameter().
static func set_terrain_param(param: StringName, value: Variant) -> void:
	terrain_material().set_shader_parameter(param, value)
	if _terrain_shore_material != null:
		_terrain_shore_material.set_shader_parameter(param, value)
	if _terrain_chunk_mats.is_empty():
		return
	var alive: Array[WeakRef] = []
	for ref in _terrain_chunk_mats:
		var m := ref.get_ref() as ShaderMaterial
		if m != null:
			m.set_shader_parameter(param, value)
			alive.append(ref)
	_terrain_chunk_mats = alive


## A copy of the ground's material (`base`: terrain_material() or terrain_shore_material()) for one chunk, which
## carries that chunk's decorative sheet (chunk_view.gd set_decor_sheet). set_terrain_param() keeps it in
## step with the rest while it lives. Copied without asking the renderer (RenderReads.copy_material;
## duplicate() with --render-reads=old).
static func make_chunk_terrain_material(base: ShaderMaterial) -> ShaderMaterial:
	var m := RenderReads.copy_material(base)
	# set_terrain_param() is hardly called in play: dead refs are dropped here too, each time the list
	# has doubled, or it would grow with every chunk ever drawn.
	if _terrain_chunk_mats.size() >= _terrain_chunk_mats_sweep:
		var alive: Array[WeakRef] = []
		for ref in _terrain_chunk_mats:
			if ref.get_ref() != null:
				alive.append(ref)
		_terrain_chunk_mats = alive
		_terrain_chunk_mats_sweep = maxi(256, alive.size() * 2)
	_terrain_chunk_mats.append(weakref(m))
	return m


## The ground's bumps and crevices from its own picture (terrain.gdshader ground_relief): three more
## texture reads a ground pixel, twice with SSAO. Off at Settings > Graphics > Level of detail Low
## (the Low preset), on otherwise (main.gd); --ground-relief=on or off wins.
static func set_ground_relief(on: bool) -> void:
	for arg in Switches.args():
		if arg.begins_with("--ground-relief="):
			on = arg.get_slice("=", 1) != "off"
	set_terrain_param(&"ground_relief", on)


## Water tiles: animated ripples and shore foam (vertex alpha marks corners touching land).
static func water_material() -> ShaderMaterial:
	if _water_material == null:
		_water_material = ShaderMaterial.new()
		_water_material.shader = WaterShader
		if Switches.value("--water-look") == "old":
			_water_material.set_shader_parameter(&"water_old", true)
			_water_material.set_shader_parameter(&"texture_brightness", 0.95)
		# (As terrain_mesher.gd shore_fill: with any of these the shore is cut out of the land tiles.)
		_water_material.set_shader_parameter(&"shore_in_water", Switches.value("--shore-line") != "old"
			and Switches.value("--shore-corners") != "old" and Switches.value("--shore-bank") != "old" and not terrain_opt_old)
	return _water_material


static func solid_material(color: Color) -> ShaderMaterial:
	return PlainLit.make(color, 0.8)


static func ghost_material(color: Color) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = color
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.no_depth_test = false
	return m


## Yaw for a Factorio direction (0..15, north = 0, clockwise). Models face north (-Z).
static func direction_yaw(direction: int) -> float:
	return -float(direction) / 16.0 * TAU


## Yaw for a Factorio orientation (0..1, north = 0, clockwise).
static func orientation_yaw(orientation: float) -> float:
	return -orientation * TAU


## Transform of a placeholder for `proto` at `pos` (tiles), facing `direction`, `height` tall, lifted by `y`.
static func placeholder_transform(proto: ProtoDB.EntityProto, pos: Vector2, direction: int, height: float, y := 0.0) -> Transform3D:
	var yaw := direction_yaw(direction)
	var size := proto.size() * SHRINK
	var c := proto.center()
	var turn := Basis(Vector3.UP, yaw)
	var origin := Vector3(pos.x, y, pos.y) + turn * Vector3(c.x, height * 0.5, c.y)
	return Transform3D(turn * Basis.from_scale(Vector3(size.x, height, size.y)), origin)


const SSCS_CONTACT_SHADOW_SETTING := "rendering/lights_and_shadows/contact_shadow/enabled"
const AO_MULTIBOUNCE_SETTING := "rendering/lights_and_shadows/multi_bounce_occlusion/enabled"


## Hybrid adds nearby belt footprints to sun contact shadows. Explicit sscs keeps the sun alone.
static func item_contact_mode() -> String:
	var raw := Switches.value("--item-contact", "").to_lower()
	return raw if raw == "sscs" or raw == "mesh" or raw == "off" else "hybrid"


static func sscs_active() -> bool:
	var mode := item_contact_mode()
	return mode == "hybrid" or mode == "sscs"


## Configures Godot 4.8's Screen-Space Contact Shadows on `sun` and its project setting.
static func configure_sun_contact_shadows(sun: DirectionalLight3D, enable: Variant = null, blur: float = 0.5) -> bool:
	var active: bool = bool(enable) if enable != null else sscs_active()
	ProjectSettings.set_setting(SSCS_CONTACT_SHADOW_SETTING, active)
	if sun == null:
		return false
	sun.set(&"shadow_contact_shadows_allow", active)
	sun.set(&"shadow_contact_shadows_blur", blur)
	return active


## True when SSAO is enabled (if `env` is given) and `--ao-multibounce=off` is not set.
static func ao_multibounce_active(env: Environment = null) -> bool:
	if not Switches.on("--ao-multibounce"):
		return false
	if env != null and not env.ssao_enabled:
		return false
	return true


## Applies Godot 4.8's multi-bounce AO (its project setting) dynamically when SSAO is active.
static func configure_ao_multibounce(env: Environment) -> bool:
	var wanted := ao_multibounce_active(env)
	ProjectSettings.set_setting(AO_MULTIBOUNCE_SETTING, wanted)
	return wanted
