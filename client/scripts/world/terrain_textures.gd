extends RefCounted
## Factorio's own tile graphics on the ground, read at runtime from the player's install like the
## item icons and model sprites (nothing of Wube's is copied into this repo):
##
##   <data>/base/prototypes/tile/tiles.lua (and space-age's)   which picture, variant sizes,
##                                                             weights and layer each tile has
##   <data>/<mod>/graphics/terrain/*.png                       the pictures
##
## Each tile type that appears in a loaded chunk gets one layer of a Texture2DArray, repacked from
## Factorio's sheet into the same slot layout (64 px per tile, 32 x 16 slots):
##   rows 0-7   4x4 variants, 8 per row      (or material backgrounds: concrete, landfill...)
##   rows 8-9   2x2 variants, 16 per row
##   row 10     1x1 variants
## chunk_view.gd picks a variant for every tile the way Factorio does (bigger blocks where the
## whole aligned block is that tile and a roll passes, weighted variants) and puts its slot in the
## tile's UVs. Without an install, or for a tile whose graphics can't be read, layer() is -1 and
## the shaders keep the map colour with procedural detail.

const Workers := preload("res://scripts/world/workers.gd")
const RtMarks := preload("res://scripts/debug/rt_marks.gd")
const JobPool := preload("res://scripts/world/job_pool.gd")
const ItemIcons := preload("res://scripts/world/item_icons.gd")
const Probing := preload("res://scripts/debug/probing.gd")
const ModFiles := preload("res://scripts/world/mod_files.gd")
const ModGraphics := preload("res://scripts/world/mod_graphics.gd")
const ModelPacks := preload("res://scripts/world/model_packs.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const Visuals := preload("res://scripts/world/visuals.gd")
const Switches := preload("res://scripts/switches.gd")

const PX := 64  # Factorio's high-resolution tiles: 64 px each (scale 0.5 of 128 px/tile)
const COLS := 32
const ROWS := 16
const MAX_LAYERS := 96  # the shaders' per-layer table
const CACHE_DIR := "user://tex-cache"
const CACHE_VERSION := 1
const CACHE_KEEP := 96
## A surface change drops every layer once this many are in use, so a session that visits every
## planet doesn't run out (each planet needs 15-55 kinds of ground) and leave the last one bare.
const TRIM_LAYERS := 40
## Factorio's ground pictures are on average about this much brighter than the tiles' map colours
## (Nauvis water 0.9x, grass 1.4x).
const MAP_TO_GROUND := 1.2
## Sky reflected by Factorio's "wetland-water" shaders' tiles, against water's 1.
const MURKY_REFLECT := 0.25
## How Factorio's water shader colours a tile, measured in its own pictures by day (water, deep water, green, shallow and
## muddy water, the ammoniacal ocean, all within 1 of 255): the tile's picture x (1 - a) + effect_color x this, with
## effect_color as the shader takes it (already multiplied by its alpha). Opaque water never shows its picture.
const WATER_SHADE := 0.777
## The same for the "wetland-water" effects, which show a picture through the water: the swamp's average colour over
## the tile's effect_color, by effect. Measured at noon, with Gleba's colour lookup (look_luts.gd draws it too) taken off.
const SWAMP_SHADE := {
	"wetland-green": Vector3(0.852, 0.958, 0.686), "wetland-purple": Vector3(0.940, 0.877, 0.786),
	"wetland-pink": Vector3(0.935, 0.890, 0.729), "wetland-grey": Vector3(0.955, 0.985, 0.823),
	"wetland-blue-slime": Vector3(0.690, 0.830, 0.782), "brash-ice-2": Vector3(1.46, 1.23, 1.11),
}
const SWAMP_SHADE_OTHER := Vector3(0.87, 0.91, 0.78)  # a mod's: Gleba's average
## Brightness of a water picture on screen: the colours above are what Factorio shows, so as the ground's
## (terrain_common.gdshaderinc texture_gain); before, a guess that looked right with the sky mixed in.
const WATER_GAIN := 0.8
## The sparks of deep water are about half as bright as shallow water's (measured, 2.1 against 3.4 times its colour).
const SPARK_DIM := {"deepwater": 0.5, "deepwater-green": 0.5}
## How far a bank's earth reaches into the land, tiles, seen from the south (terrain_shore.gdshader): a steep bank's, and a
## beach's (sand), measured at Factorio's shores: 0.3 and 0.17 with the wet rim, 0.14 of each.
const BANK_DEEP := 0.14
const BANK_BEACH := 0.04
const WATER_GAIN_OLD := 0.95
## Rows of the slot layout, by variant size.
const ROW_4 := 0
const ROW_2 := 8
const ROW_1 := 10
## Where each variant size starts in a tile_variations_template sheet (tiles.lua).
const TEMPLATE_Y := {1: 0, 2: 128, 4: 320}
## Draw order between layer groups (Factorio's: water, water-overlay, then ground): artificial
## floors go over natural ground whatever their layer, and Gleba's lowlands (water-overlay) under
## its midlands.
const GROUP_RANK := {"water": 0, "water-overlay": 1, "zero": 2, "ground-natural": 2, "ground-artificial": 3}
## Collision masks of tiles drawn as water (lowered, with the water shader and a shore): water,
## shallow water (Gleba's wetlands, Nauvis' mud) and Aquilo's ammoniacal ocean.
const WATER_MASKS := ["tile_collision_masks.water(", "tile_collision_masks.shallow_water(", "tile_collision_masks.ammoniacal_ocean("]
## The same without an install (the mock's tiles), besides any name with "water" in it.
const WATER_NAMES := ["ammoniacal-ocean", "ammoniacal-ocean-2", "gleba-deep-lake"]

## The ground's surface by tile family (owner: paving and ground glared pale with the sun low behind the
## scene): [name part, roughness, specular], the first part found in the tile's name wins; anything else
## is NATURAL_SURFACE. Ground is never metal. Specular stays low because Godot's Fresnel brings back most of
## the sun's highlight at grazing angles unless F0 (0.16 x specular^2) is tiny; roughness alone doesn't
## stop it. Water has its own shader. terrain_mesher.gd puts each tile's into CUSTOM1.w (surface_code),
## terrain.gdshader reads it; --ground-rough=off draws 0.2.2's (one value for natural ground, one for floors).
const SURFACES := [
	["refined-hazard-concrete", 0.88, 0.12], ["refined-concrete", 0.88, 0.12],
	["hazard-concrete", 0.9, 0.1], ["concrete", 0.9, 0.1],
	["stone-path", 0.92, 0.08], ["landfill", 0.95, 0.05],
	["space-platform-foundation", 0.85, 0.15], ["foundation", 0.9, 0.08], ["ice-platform", 0.85, 0.12],
	["ice-smooth", 0.8, 0.15], ["ice", 0.88, 0.1], ["artificial", 0.93, 0.06],
]
## Brightness-based POM depth for every ground surface (stone-path's method: local luminance / mip 3.2
## neighbourhood luminance -> smoothstep(lo, hi)). [name part, depth (tiles, highest to lowest point),
## lo, hi]; first substring match wins; 0 depth = flat. Thresholds come from Factorio 2.1 + Space Age
## tile luminance-ratio distributions (refined/frozen concretes raised from 0.26..0.55 where 96-98% of
## pixels clamped flat to 1.0).
const DEPTH := [
	# Flat exclusions (liquid, void, emissive lava, flat debug tiles).
	["out-of-map", 0.0, 0.0, 1.0],
	["empty-space", 0.0, 0.0, 1.0],
	["tutorial-grid", 0.0, 0.0, 1.0],
	["lab-", 0.0, 0.0, 1.0],
	["water", 0.0, 0.0, 1.0],
	["wetland", 0.0, 0.0, 1.0],
	["gleba-deep-lake", 0.0, 0.0, 1.0],
	["oil-ocean", 0.0, 0.0, 1.0],
	["ammoniacal-ocean", 0.0, 0.0, 1.0],
	["lava", 0.0, 0.0, 1.0],
	# Built floors: frozen variants first (brighter icy coats narrow the local ratio).
	["frozen-refined-hazard-concrete", 0.032, 0.55, 0.88],
	["frozen-hazard-concrete", 0.036, 0.55, 0.88],
	["frozen-refined-concrete", 0.032, 0.55, 0.88],
	["frozen-concrete", 0.036, 0.55, 0.88],
	["frozen-stone-path", 0.042, 0.54, 0.90],
	["frozen-foundation", 0.034, 0.36, 0.72],
	# Full slab range and fallback luminance thresholds for nonstandard sheets.
	["refined-hazard-concrete", 0.027, 0.46, 0.84],
	["hazard-concrete", 0.0315, 0.29, 0.76],
	["refined-concrete", 0.027, 0.46, 0.84],
	["concrete", 0.0315, 0.29, 0.76],
	["stone-path", 0.045, 0.72, 1.02],
	["space-platform-foundation", 0.038, 0.24, 0.74],
	["foundation", 0.036, 0.36, 0.72],
	["ice-platform", 0.022, 0.72, 0.98],
	["landfill", 0.024, 0.60, 1.02],
	# Fulgora built ruins & terrain.
	["fulgoran-paving", 0.038, 0.32, 0.76],
	["fulgoran-machinery", 0.040, 0.30, 0.76],
	["fulgoran-conduit", 0.038, 0.34, 0.76],
	["fulgoran-walls", 0.036, 0.46, 0.88],
	["fulgoran-rock", 0.028, 0.48, 0.94],
	["fulgoran-dunes", 0.018, 0.70, 1.02],
	["fulgoran-dust", 0.012, 0.78, 1.02],
	["fulgoran-sand", 0.012, 0.84, 1.04],
	["oil-sand", 0.018, 0.60, 1.00],
	# Vulcanus volcanic rock & ash (lava excluded above).
	["volcanic-ash-cracks", 0.032, 0.42, 0.90],
	["volcanic-ash-flats", 0.012, 0.82, 1.04],
	["volcanic-ash-soil", 0.014, 0.74, 1.02],
	["volcanic-ash-dark", 0.016, 0.66, 1.02],
	["volcanic-ash-light", 0.016, 0.68, 1.02],
	["volcanic-cracks", 0.034, 0.38, 0.88],
	["volcanic-folds-flat", 0.026, 0.42, 0.90],
	["volcanic-folds", 0.034, 0.34, 0.84],
	["volcanic-jagged-ground", 0.034, 0.38, 0.88],
	["volcanic-pumice-stones", 0.028, 0.56, 0.94],
	["volcanic-smooth-stone", 0.022, 0.62, 0.98],
	["volcanic-soil-dark", 0.012, 0.82, 1.04],
	["volcanic-soil-light", 0.014, 0.74, 1.02],
	# Gleba soils, highlands, midlands & lowlands (wetlands excluded above).
	["artificial-yumako-soil", 0.024, 0.48, 0.90],
	["artificial-jellynut-soil", 0.024, 0.50, 0.94],
	["overgrowth-yumako-soil", 0.024, 0.48, 0.90],
	["overgrowth-jellynut-soil", 0.024, 0.48, 0.92],
	["natural-yumako-soil", 0.022, 0.52, 0.94],
	["natural-jellynut-soil", 0.022, 0.50, 0.94],
	["highland-dark-rock", 0.026, 0.52, 0.96],
	["highland-yellow-rock", 0.028, 0.48, 0.92],
	["midland-cracked-lichen", 0.024, 0.56, 0.96],
	["midland-turquoise-bark", 0.022, 0.58, 0.96],
	["midland-yellow-crust", 0.022, 0.56, 0.96],
	["cauliflower-mold", 0.022, 0.56, 0.96],
	["lowland-", 0.024, 0.50, 0.94],
	["pit-rock", 0.028, 0.48, 0.96],
	# Aquilo snow, dust & ice (ice-platform handled above).
	["brash-ice", 0.030, 0.40, 0.84],
	["ice-rough", 0.018, 0.78, 1.02],
	["ice-smooth", 0.012, 0.84, 1.02],
	["snow-patchy", 0.020, 0.60, 0.98],
	["snow-crests", 0.018, 0.74, 1.02],
	["snow-lumpy", 0.016, 0.78, 1.02],
	["snow-flat", 0.012, 0.82, 1.04],
	["dust-patchy", 0.028, 0.40, 0.90],
	["dust-lumpy", 0.022, 0.58, 0.96],
	["dust-crests", 0.018, 0.66, 0.98],
	["dust-flat", 0.014, 0.76, 1.02],
	# Nauvis natural terrain.
	["nuclear-ground", 0.012, 0.84, 1.04],
	["grass", 0.018, 0.72, 1.06],
	["dry-dirt", 0.018, 0.66, 1.04],
	["dirt", 0.024, 0.62, 1.04],
	["sand", 0.012, 0.82, 1.06],
	["red-desert", 0.022, 0.68, 1.06],
]
## Gentle brightness-based POM fallback for any other ground tile (e.g. modded planets/floors).
const DEPTH_DEFAULT := Vector3(0.016, 0.70, 1.04)
## Built surfaces with sharp 1-2 px plate/slab seams use crisp POM mip sampling (`lod - 0.35`).
const CRISP_DEPTH_PARTS := [
	"concrete",
	"foundation",
	"fulgoran-paving",
	"fulgoran-machinery",
	"fulgoran-conduit",
	"fulgoran-walls",
	"ice-platform",
]
## --ground-depth=old: previous Nauvis-only DEPTH table (before Space Age / concrete threshold expansion).
const DEPTH_GROUND_OLD := [
	["refined-hazard-concrete", 0.028, 0.28, 0.55], ["hazard-concrete", 0.035, 0.26, 0.52],
	["refined-concrete", 0.028, 0.28, 0.55], ["concrete", 0.035, 0.26, 0.52],
	["stone-path", 0.045, 0.72, 1.02], ["landfill", 0.012, 0.8, 1.06],
	["nuclear-ground", 0.0, 0.78, 1.05],
	["grass", 0.012, 0.8, 1.08], ["dry-dirt", 0.012, 0.76, 1.06], ["dirt", 0.02, 0.76, 1.06],
	["sand", 0.01, 0.84, 1.08], ["red-desert", 0.018, 0.8, 1.1],
]
## --concrete-pom=old: previous concrete / refined-concrete / hazard-concrete depths and thresholds.
const DEPTH_OLD := [
	["refined-hazard-concrete", 0.0, 0.8, 1.0], ["hazard-concrete", 0.0, 0.8, 1.0],
	["refined-concrete", 0.008, 0.58, 0.66], ["concrete", 0.012, 0.52, 0.60],
]


static func ground_depth_old() -> bool:
	return Switches.value("--ground-depth") == "old"


static func concrete_pom_old() -> bool:
	return Switches.value("--concrete-pom") == "old"


static func _is_concrete_tile(tile_name: String) -> bool:
	return tile_name.contains("concrete")


static func is_crisp_depth_tile(tile_name: String) -> bool:
	if _is_concrete_tile(tile_name):
		return not concrete_pom_old()
	if ground_depth_old():
		return false
	for part: String in CRISP_DEPTH_PARTS:
		if tile_name.contains(part):
			return true
	return false


## Hazard concrete shares the underlying slab geometry of unpainted concrete; drive its POM from that layer
## so yellow/black paint stays flush instead of carving black stripes into trenches.
static func height_source_of(tile_name: String) -> String:
	if concrete_pom_old():
		return ""
	var prefix := "frozen-" if tile_name.begins_with("frozen-") else ""
	if tile_name.contains("refined-hazard-concrete"):
		return prefix + "refined-concrete"
	if tile_name.contains("hazard-concrete"):
		return prefix + "concrete"
	return str(_painted.get(tile_name, ""))  # coloured refined concrete: the same slabs, painted


## --tile-depth=<name>:<depth>,<lo>,<hi>;... overrides DEPTH for those exact tile names (for tuning).
static func depth_of(tile_name: String, prefer_pbr := false, relief_depth := 0.0) -> Vector3:
	for arg: String in Switches.args():
		if arg.begins_with("--tile-depth="):
			for part in arg.get_slice("=", 1).split(";", false):
				if part.get_slice(":", 0) == tile_name:
					var v := part.get_slice(":", 1).split(",")
					if v.size() == 3:
						return Vector3(maxf(0.0, float(v[0])), float(v[1]), float(v[2]))
	if concrete_pom_old():
		for row in DEPTH_OLD:
			if tile_name.contains(row[0]):
				return Vector3(row[1], row[2], row[3])
	if ground_depth_old():
		for row in DEPTH_GROUND_OLD:
			if tile_name.contains(row[0]):
				return Vector3(row[1], row[2], row[3])
		return Vector3.ZERO
	# The shader's brightness-based POM replaces the authored parallax UV and skips
	# the packed normal and roughness. Leave that path to explicit overrides above.
	if prefer_pbr:
		# Negative depths select the packed height field. Zero keeps single-sample parallax.
		return Vector3(-relief_depth, 0.0, 0.0)
	for row in DEPTH:
		if tile_name.contains(row[0]):
			return Vector3(row[1], row[2], row[3])
	return DEPTH_DEFAULT


const NATURAL_SURFACE := Vector2(0.95, 0.05)  # grass, dirt, sand, desert, volcanic rock...
const NATURAL_CODE := 95.05  # surface_code(NATURAL_SURFACE)
## Apparent thickness at an exposed edge, in tiles. Paint stays flush with its backing slab.
## Only natural neighbours opting in via their pack can expose one of these edges.
const PAVING_RISE := {
	"stone-path": 0.042,
	"concrete": 0.032, "hazard-concrete-left": 0.032, "hazard-concrete-right": 0.032,
	"refined-concrete": 0.028, "refined-hazard-concrete-left": 0.028, "refined-hazard-concrete-right": 0.028,
}


## A tile's [roughness, specular] (SURFACES).
static func surface_of(tile_name: String) -> Vector2:
	for row in SURFACES:
		if tile_name.contains(row[0]):
			return Vector2(row[1], row[2])
	return NATURAL_SURFACE


## The surface as one float for a vertex: roughness in hundredths plus the specular (under 1); 0: none.
static func surface_code(surface: Vector2) -> float:
	return roundf(clampf(surface.x, 0.01, 1.0) * 100.0) + clampf(surface.y, 0.0, 0.99)


## How one tile type is drawn.
class TileGfx:
	var name := ""
	var name_hash := 0
	var layer := -1  # Texture2DArray layer, -1: no graphics, use the map colour
	## Factorio's draw order: higher tiles' edges spread over lower neighbours.
	var priority := 0
	## Natural ground spreads soft edges over lower neighbours; artificial floors stay crisp.
	var spills := false
	var water := false
	var prefer_pbr := false
	var relief_depth := 0.0
	var relief_anchor := 0.5
	var share_slab := false
	var fitted_slab := false
	var paving_edge := false
	var paving_rise := 0.0
	var paving_rank := 0
	var orbital_deck := false
	## Variant sizes, largest first: [size, probability, weights (cumulative), count].
	var sizes: Array = []
	## material_background tiles (concrete): variant size in tiles and how many there are.
	var material := Vector2i.ZERO
	var material_count := 0
	## Multiplies the picture: a copy of water with its own effect colour (the ammoniacal ocean).
	var tint := Color.WHITE
	## How much sky the water shader shows in it (1: water; murky swamps less).
	var reflect := 1.0
	## The picture of this ground's bank down to water (its transition to the water tiles), "" for none, and the
	## colour of the bank facing south in it (alpha 0: not read).
	var bank_sheet := ""
	var bank := Color(0, 0, 0, 0)
	var beach := false  # that picture's layout is a "short" one: it slopes into the water (sand)
	## Water: the prototype's effect_color, how much of a swamp's picture its effect hides, and its sparks (0 none, 1 all).
	var liquid := Color(0, 0, 0, 0)
	var dark := 0.0
	var spark := 0.0
	## Factorio's tint of a coloured floor, which its border has too.
	var edge_tint := Color.WHITE
	## [roughness, specular] (SURFACES), as surface_code for the mesh.
	var surface: float = NATURAL_CODE

	## The slot (in tiles) of the variant tile (x, y) of the world shows, decided per aligned block
	## so the result is the same in every chunk rebuild and session. (lx, ly) is the tile in its
	## chunk and `uniform[size]` which of the chunk's aligned blocks are all one tile.
	func slot(x: int, y: int, lx: int, ly: int, uniform: Dictionary) -> Vector2i:
		if material_count > 0:
			var bx := floori(float(x) / material.x)
			var by := floori(float(y) / material.y)
			var v := posmod(hash(Vector3i(bx, by, 7001)), material_count)
			var per_row := COLS / material.x
			return Vector2i((v % per_row) * material.x + x - bx * material.x, (v / per_row) * material.y + y - by * material.y)
		for entry in sizes:
			var s: int = entry[0]
			var ox := floori(float(x) / s) * s
			var oy := floori(float(y) / s) * s
			if s > 1:
				var flags: PackedByteArray = uniform[s]
				if flags[(ly / s) * (32 / s) + lx / s] == 0 or _roll(ox, oy, s, 1) >= float(entry[1]):
					continue
			var v := _pick(entry[2], _roll(ox, oy, s, 2))
			var sub := Vector2i(x - ox, y - oy)
			match s:
				4:
					return Vector2i((v % 8) * 4, ROW_4 + (v / 8) * 4) + sub
				2:
					return Vector2i(v * 2, ROW_2) + sub
				_:
					return Vector2i(v, ROW_1)
		return Vector2i(0, ROW_1)

	func _roll(ox: int, oy: int, s: int, salt: int) -> float:
		return float(hash(Vector4i(ox, oy, s * 16 + salt, name_hash)) & 0xffffff) / 16777216.0

	static func _pick(cumulative: PackedFloat32Array, r: float) -> int:
		var total := cumulative[cumulative.size() - 1]
		for i in cumulative.size():
			if r * total < cumulative[i]:
				return i
		return cumulative.size() - 1

	## (first row, variant width, height, count) for the shaders, which sample this tile's
	## texture by world position where it spreads into a neighbour.
	func shader_info() -> Color:
		if material_count > 0:
			return Color(0, material.x, material.y, material_count)
		# The plain 1x1 variants: the big ones carry features (flowers, dry patches) that would
		# be cut off by the transition mask.
		for entry in sizes:
			if entry[0] == 1:
				return Color(ROW_1, 1, 1, entry[3])
		for entry in sizes:
			if entry[0] == 4:
				return Color(ROW_4, 4, 4, entry[3])
		return Color(ROW_1, 1, 1, 1)


static var _defs := {}  # tile name -> Lua block of its prototype, read once
static var _defs_read := false
static var _water := {}  # tile name -> true: its collision mask is water's (WATER_MASKS)
static var _layer_of := {}  # tile name -> its `layer`, worked out with the file's constants
static var _tint_of := {}  # tile name -> Color: copies of a water tile with another map colour, coloured refined concrete
static var _painted := {}  # tile name -> the grey floor it is a tinted copy of (the coloured refined concretes)
static var _liquid_of := {}  # tile name -> Color: effect_color of a copy of a water tile that has its own
static var _bank_sheet_of := {}  # name of a transition table in the Lua files -> [its picture at the water, a beach's]
static var _bank_colours := {}  # picture -> Color, read once (_bank_mutex)
static var _bank_mutex := Mutex.new()
static var _effects := {}  # tile-effect name -> its Lua block, for water shaders with a picture
static var _gfx := {}  # tile name -> TileGfx
static var _images: Array[Image] = []
static var _array: Texture2DArray
static var _infos := PackedColorArray()
static var _reflects := PackedFloat32Array()
static var _banks := PackedVector4Array()  # parallel to _images: the bank's colour, linear; w its depth, negative a beach's, 0 none
static var _sparks := PackedFloat32Array()  # parallel to _images: TileGfx.spark
static var _edge_tints := PackedVector4Array()  # parallel to _images: TileGfx.edge_tint, linear, w 1
static var _depths := PackedVector4Array()
static var _height_sources := PackedStringArray()
static var _depth_params := PackedVector4Array()  # height source resolved on commit, crisp, rise, exposed soil
static var _published_layers := {}  # tile name -> layer index assigned in _publish()
static var _pbr_images: Array[Image] = []
static var _pbr_metas := PackedColorArray()  # parallel to _images: (pbr_layer or -1, flags, normal_strength, height_strength)
static var _pbr_array: Texture2DArray
static var _pbr_room := 0
static var _pbr_uploaded := 0
static var _dirty := false
## Whether the ground's pictures are compressed (S3TC/BC1): 1 yes, 0 no. Editor builds can use
## Godot's built-in etcpak; exported builds use TextureCompressNative (clean-room BC1) when
## --native-bc-compress=on (default) or =force, else fall back to uncompressed RGBA8 (--native-bc-compress=off).
static var _native_compressor: Object = null
static var _native_checked := false
static var _comp_mutex := Mutex.new()
static var _tex_gen_native: RefCounted = null
static var _tex_gen_mutex := Mutex.new()
static var _compress := _detect_compress()


static func _tex_gen() -> RefCounted:
	_tex_gen_mutex.lock()
	if _tex_gen_native == null:
		if OS.get_thread_caller_id() == OS.get_main_thread_id():
			NativeLibrary.ensure()
		if ClassDB.class_exists(&"TerrainTexGenNative"):
			_tex_gen_native = ClassDB.instantiate(&"TerrainTexGenNative")
	_tex_gen_mutex.unlock()
	return _tex_gen_native


static func _native_bc_mode() -> String:
	if not Switches.on("--native-bc-compress"):
		return "off"
	if Switches.has("--native-bc-compress=force"):
		return "force"
	return "on"


static func _native_compressor_instance() -> Object:
	if _native_bc_mode() == "off":
		return null
	_comp_mutex.lock()
	if _native_compressor == null and not _native_checked:
		if OS.get_thread_caller_id() == OS.get_main_thread_id():
			_native_checked = true
			if NativeLibrary.ensure() and ClassDB.class_exists(&"TextureCompressNative"):
				_native_compressor = ClassDB.instantiate(&"TextureCompressNative")
		elif ClassDB.class_exists(&"TextureCompressNative"):
			_native_checked = true
			_native_compressor = ClassDB.instantiate(&"TextureCompressNative")
	var out: Object = _native_compressor
	_comp_mutex.unlock()
	return out


static func _use_native_bc() -> bool:
	var mode := _native_bc_mode()
	if mode == "off":
		return false
	if mode == "force":
		return _native_compressor_instance() != null
	return not OS.has_feature("editor") and _native_compressor_instance() != null


static func _detect_compress() -> int:
	if _use_native_bc():
		return 1
	return 1 if OS.has_feature("editor") else 0


## --compress-pbr-textures=off: keep tiles_pbr uncompressed RGBA8 instead of BC3 (DXT5).
static var compress_pbr := Switches.on("--compress-pbr-textures")


static func refresh_compress_mode() -> int:
	_comp_mutex.lock()
	_native_checked = false
	if _native_bc_mode() == "off":
		_native_compressor = null
	_comp_mutex.unlock()
	_compress = _detect_compress()
	compress_pbr = Switches.on("--compress-pbr-textures")
	return _compress
## --plain-terrain keeps the procedural ground even with an install (for comparisons).
static var disabled := Switches.has("--plain-terrain")
static var disk_cache := Switches.on("--tex-cache")
static var cache_hits := 0
static var _data_stamp := ""
static var _cache_dir_made := false
static var _cache_mutex := Mutex.new()
static var _cache_writes := 0
## The array on the GPU is made with room for ARRAY_ROOM layers (grown ARRAY_STEP at a time when
## full), and a new kind of ground is written into its layer alone (update_layer): one picture's
## upload, 2-3 ms. Making the whole array again from every picture loaded, on each new kind of
## ground, was 56-114 ms on the main thread once 35-45 kinds were in (the 0.2.0 base's worst
## frames standing, a third of its slow frames on laps; client-cpu.md 1). The spare layers hold
## copies of the first picture and are never sampled. Uncompressed pictures (an exported game, see
## _compress) are 8 times the size, so then the room is only ARRAY_STEP_PLAIN past what is loaded.
## `--terrain-layers=rebuild` makes the whole array again on each new picture, as before.
const ARRAY_ROOM := 48
const ARRAY_STEP := 16
const ARRAY_STEP_PLAIN := 4
static var rebuild_layers := Switches.has("--terrain-layers=rebuild")
static var _room := 0  # layers the array on the GPU has (0: none made since the last trim)
static var _uploaded := 0  # of _images, how many are in it
## Arrays made and single layers written (for tests and probes).
static var arrays_made := 0
static var layers_written := 0


## Pictures being read on worker threads: tile name -> [task id, TileGfx, holder]. A TileGfx is
## only handed out once it is final, so terrain jobs on other threads never see one change.
static var _pending := {}
static var _loaded := {}  # unused legacy placeholder; per-task holders carry loaded images
static var _loaded_mutex := Mutex.new()
static var _abandoned_tasks: Array[int] = []
static var _packs_version := -1  # ModelPacks.tiles_version last synced
## Goes up whenever lookup() can answer more tiles than before.
static var generation := 0
## Goes up when tiles' layers change under meshes already built (a trim, or a graphics list that
## gives pictures to tiles drawn in map colours): world.gd's kept terrain meshes are then stale.
static var layout := 0
static var _list_generation := 0  # ModGraphics.generation last seen
## Set when a new list dropped tiles drawn in map colours: world.gd builds every chunk's ground
## again (and clears it), as those chunks aren't waiting for a picture.
static var relook := false
static var _changed := false
## A new array goes on the GPU from a worker thread (--terrain-upload-thread=on, the default): the
## renderer takes the upload on the calling thread, so making it from 20-40 layers (1.4 MB each,
## compressed, with mipmaps) on the main thread was a 90-100 ms frame once a join at -62,-26. (Since
## the array has room (ARRAY_ROOM), a new array is made only when it is full; a single new layer is
## still written on the main thread, update_layer.) A tile whose layer is in an array still being
## made stays unknown (lookup() null, _staged) until that array is in use, so no ground is built with
## a layer the bound array lacks. off: made on the main thread.
static var upload_thread := Switches.on("--terrain-upload-thread")
static var _upload: Array = []  # [task id, [Texture2DArray or null], infos, reflects, layers] while a worker makes the next array
static var _staged := {}  # tile name -> TileGfx: published, its layer in an array not yet in use


static func _sync_packs() -> void:
	if _packs_version < 0:
		ModelPacks.active()
		_packs_version = ModelPacks.tiles_version
		return
	if _packs_version == ModelPacks.tiles_version:
		return
	_packs_version = ModelPacks.tiles_version
	_reload_all()


static func _reload_all() -> void:
	if _gfx.is_empty() and _pending.is_empty() and _staged.is_empty() and _images.is_empty() and _array == null and _upload.is_empty():
		return
	if not _upload.is_empty():
		JobPool.task_finish(int(_upload[0]), "tex")
		_upload = []
	for entry: Array in _pending.values():
		_abandoned_tasks.append(int(entry[0]))
	_pending.clear()
	_staged.clear()
	_gfx.clear()
	_images.clear()
	_infos = PackedColorArray()
	_reflects = PackedFloat32Array()
	_banks = PackedVector4Array()
	_sparks = PackedFloat32Array()
	_edge_tints = PackedVector4Array()
	_depths = PackedVector4Array()
	_height_sources = PackedStringArray()
	_depth_params = PackedVector4Array()
	_published_layers.clear()
	_pbr_images.clear()
	_pbr_metas = PackedColorArray()
	_pbr_array = null
	_pbr_room = 0
	_pbr_uploaded = 0
	_array = null
	_room = 0
	_uploaded = 0
	_dirty = false
	Visuals.set_terrain_param(&"textured", false)
	Visuals.set_terrain_param(&"has_tile_pbr", false)
	var zero_depths := PackedVector4Array()
	zero_depths.resize(MAX_LAYERS)
	Visuals.set_terrain_param(&"tile_depth", zero_depths)
	Visuals.set_terrain_param(&"tile_depth_src", zero_depths)
	Visuals.water_material().set_shader_parameter("textured", false)
	_changed = true
	relook = true
	generation += 1
	layout += 1


## The graphics for a tile, or null while its picture is being read (on a worker thread: reading
## and compressing one takes 50-350 ms, which on the main thread was a hitch for every new kind
## of ground). Draw it in its map colour meanwhile and ask again after `generation` changes.
static func lookup(tile_name: String) -> TileGfx:
	var ts := Time.get_ticks_usec() if Probing.on else 0  # (--stutter-probe: tl_sync, the first one ModelPacks.active())
	_sync_packs()
	if Probing.on:
		Probing.add("tl_sync", ts)
	var g: TileGfx = _gfx.get(tile_name)
	if g != null or _pending.has(tile_name) or _staged.has(tile_name):
		return g
	g = TileGfx.new()
	g.name = tile_name
	g.name_hash = tile_name.hash()
	g.water = is_water_tile(tile_name)
	g.surface = surface_code(surface_of(tile_name))
	var block := ""
	var tl := Time.get_ticks_usec() if Probing.on else 0  # (--stutter-probe: tl_defs, tl_record, tl_pack, tl_rest)
	if not disabled and ItemIcons.factorio_data_dir() != "":
		_read_defs()
		block = _defs.get(tile_name, "")
	if Probing.on:
		Probing.add("tl_defs", tl)
		tl = Time.get_ticks_usec()
	var fp := ModGraphics.fingerprint
	if _compress != 0 and _use_native_bc():
		_native_compressor_instance()
	var comp_req := _compress
	var rec := _record(tile_name)
	if Probing.on:
		Probing.add("tl_record", tl)
		tl = Time.get_ticks_usec()
	var pack_src := {}
	if not disabled:
		pack_src = ModelPacks.tile_source(tile_name, false)
		if pack_src.is_empty() and rec.is_empty() and block == "":
			pack_src = ModelPacks.tile_source(tile_name, true)
	if Probing.on:
		Probing.add("tl_pack", tl)
		Probing.count("tl_lookups")
	if not disabled and pack_src.is_empty() and _painted.has(tile_name) and not ModelPacks.choices.has(ModelPacks.TILE_PREFIX + tile_name):
		# The pack that draws the grey floor draws the coloured ones too, in their tint.
		var slab := ModelPacks.tile_source(str(_painted[tile_name]), false)
		if not (slab.get("files", []) as Array).is_empty():
			pack_src = slab.duplicate()
			g.tint = _tint_of.get(tile_name, Color.WHITE)
			if ModelPacks.tile_pbr_on and float((slab["spec"] as Dictionary).get("relief_depth", 0.0)) > 0.0 and _can_share_slab(tile_name, slab):
				pack_src["maps"] = {}  # (its relief is the grey floor's layer)
	var pack_files: Array = pack_src.get("files", [])
	var pack_maps: Dictionary = pack_src.get("maps", {})
	var spec: Dictionary = pack_src.get("spec", {})
	if not rec.is_empty():
		var group := str(rec.get("group", "ground-natural"))
		g.water = g.water or int(rec.get("water", 0)) == 1
		g.priority = int(GROUP_RANK.get(group, 2)) * 1000 + int(rec.get("layer", 0))
		g.spills = group in ["ground-natural", "zero", "water-overlay"]
	elif block != "":
		var group := _str(block, "layer_group", "water" if g.water else "ground-natural")
		g.priority = int(GROUP_RANK.get(group, 2)) * 1000 + int(_layer_of.get(tile_name, 0))
		g.spills = group in ["ground-natural", "zero", "water-overlay"]
	elif not pack_files.is_empty():
		if g.water:
			g.priority = 0
			g.spills = false
		elif surface_of(tile_name) != NATURAL_SURFACE:
			g.priority = int(GROUP_RANK["ground-artificial"]) * 1000
			g.spills = false
		else:
			g.priority = int(GROUP_RANK["ground-natural"]) * 1000
			g.spills = true
	if _painted.has(tile_name):
		g.edge_tint = _tint_of.get(tile_name, Color.WHITE)
	elif not rec.is_empty():
		var edge_tint := _rec_colour(rec.get("tint"))
		if edge_tint.a > 0.0:
			g.edge_tint = Color(edge_tint, 1.0)
	if not water_look_old():
		if g.water:
			g.liquid = _liquid(tile_name, block) if rec.is_empty() else _rec_colour(rec.get("liq"))
			if rec.is_empty():
				var effect_block := str(_effects.get(_str(block, "effect", ""), ""))
				g.dark = _first(_str_table(effect_block, "dark_threshold"), 0.0)
				# (An effect whose highlight has no threshold, the brash ice's, shows no sparks.)
				g.spark = 0.0 if _first(_str_table(effect_block, "specular_threshold"), 1.0) <= 0.0 else float(SPARK_DIM.get(tile_name, 1.0))
			elif rec.get("liq") is Array and (rec["liq"] as Array).size() > 4:
				g.dark = float(rec["liq"][4])
				g.spark = 1.0
			if g.liquid.a < 0.999:
				g.spark = 0.0  # Factorio's shallow and muddy water, an eighth as strong, have none to be seen
		else:
			var bank: Array = _bank_sheet(block)
			if not rec.is_empty() and rec.get("bank") is Array and (rec["bank"] as Array).size() > 1:
				bank = [str(rec["bank"][0]), int(rec["bank"][1]) == 1]
			g.bank_sheet = bank[0]
			g.beach = bank[1]
	g.prefer_pbr = not g.water and bool(spec.get("prefer_pbr", false))
	if not g.water and not Visuals.terrain_opt_old:
		g.orbital_deck = tile_name == "space-platform-foundation" and not ground_depth_old()
		# Transition priority and relief are independent. Foundations and cultivated
		# soils can opt into a continuous height field without spilling onto neighbours.
		if g.prefer_pbr and not pack_files.is_empty():
			g.relief_depth = float(spec.get("relief_depth", 0.0))
			g.relief_anchor = float(spec.get("relief_anchor", 0.5))
			if g.relief_depth > 0.0 and pack_maps.is_empty() and ModelPacks.tile_pbr_on:
				g.share_slab = _can_share_slab(tile_name, pack_src)
		g.paving_edge = g.spills and bool(spec.get("paving_edge", false))
		if not g.spills:
			var paving_name := _paving_base(tile_name, g.prefer_pbr)
			g.paving_rise = float(PAVING_RISE.get(paving_name, 0.0))
			if g.paving_rise > 0.0 and not concrete_pom_old() and not ground_depth_old():
				# Side thickness is independent of construction order. Paint stays at the base tier.
				g.paving_rank = 2 if paving_name == "stone-path" else (4 if paving_name.begins_with("refined-") else 3)
	if not pack_src.is_empty() and (spec.has("roughness") or spec.has("specular")):
		var base_surf := surface_of(tile_name)
		var r := float(spec.get("roughness", base_surf.x))
		var s := float(spec.get("specular", base_surf.y))
		g.surface = surface_code(Vector2(r, s))
	if not pack_files.is_empty():
		if _images.size() + _pending.size() >= MAX_LAYERS:
			push_warning("Terrain textures: no room for %s (%d kinds of ground in use)" % [tile_name, MAX_LAYERS])
			_gfx[tile_name] = g
			_changed = true
			return g
		var holder: Array = [null, null, 0, 1.0, 1.0]
		_pending[tile_name] = [JobPool.task(_load_pack.bind(g, pack_files, block, spec, comp_req, holder, pack_maps), JobPool.FAR, "", null, "tex"), g, holder]
		_ensure_height_source(tile_name)
		return null
	if not rec.is_empty():
		# The bridge's list (mod_graphics.gd): a mod's tile, read from the mod's own files.
		if _images.size() + _pending.size() >= MAX_LAYERS:
			push_warning("Terrain textures: no room for %s (%d kinds of ground in use)" % [tile_name, MAX_LAYERS])
			_gfx[tile_name] = g
			_changed = true
			return g
		var holder: Array = [null, null, 0, 1.0, 1.0]
		_pending[tile_name] = [JobPool.task(_load_record.bind(g, rec, fp, comp_req, holder, pack_maps, spec), JobPool.FAR, "", null, "tex"), g, holder]
		_ensure_height_source(tile_name)
		return null
	g.tint = _tint_of.get(tile_name, Color.WHITE) if block != "" else Color.WHITE
	if block == "" or _images.size() + _pending.size() >= MAX_LAYERS:
		if block != "":
			push_warning("Terrain textures: no room for %s (%d kinds of ground in use)" % [tile_name, MAX_LAYERS])
		_gfx[tile_name] = g
		_changed = true
		return g
	var holder: Array = [null, null, 0, 1.0, 1.0]
	_pending[tile_name] = [JobPool.task(_load.bind(g, block, comp_req, holder, pack_maps, spec), JobPool.FAR, "", null, "tex"), g, holder]
	_ensure_height_source(tile_name)
	return null


static func _paving_base(tile_name: String, prefer_pbr: bool) -> String:
	# The frost coating keeps the pack's floor profile. Installed sheets have
	# separate brightness thresholds and retain their own tracing settings.
	if _painted.has(tile_name):
		return str(_painted[tile_name])
	return tile_name.trim_prefix("frozen-") if prefer_pbr else tile_name


## Paint-only variants can share a slab from their own pack. Never borrow
## geometry across a per-tile override or replace a variant's authored maps.
static func _can_share_slab(tile_name: String, paint: Dictionary) -> bool:
	var source := height_source_of(tile_name)
	if source.is_empty():
		return false
	var slab := ModelPacks.tile_source(source)
	var maps: Dictionary = slab.get("maps", {})
	return not slab.is_empty() and paint["pack"]["id"] == slab["pack"]["id"] \
		and maps.has("normal") and maps.has("height") and slab["spec"].get("prefer_pbr", false)


static func _ensure_height_source(tile_name: String) -> void:
	var src := height_source_of(tile_name)
	if src != "" and src != tile_name and not _gfx.has(src) and not _pending.has(src) and not _staged.has(src):
		lookup(src)


## --water-look=old: water as before the Nauvis review (its picture under white crest lines, the sky and the sun's
## glint from above, swamps lightened to their map colour, no earth on the banks).
static func water_look_old() -> bool:
	return Switches.value("--water-look") == "old"


## Brightness of the water's pictures, for the water's shader and the far water's colours.
static func water_gain() -> float:
	return WATER_GAIN_OLD if water_look_old() else WATER_GAIN


## How much sky a water tile shows (TileGfx.reflect), for the far water; 1 while its picture isn't known.
static func sky_shown(tile_name: String) -> float:
	var g := peek(tile_name)
	return g.reflect if g != null else 1.0


## Whether a tile is drawn as water: by its collision mask in Factorio's definitions, else by name.
static func is_water_tile(tile_name: String) -> bool:
	if "water" in tile_name or tile_name in WATER_NAMES:
		return true
	var rec := _record(tile_name)
	if not rec.is_empty():
		return int(rec.get("water", 0)) == 1
	if disabled or ItemIcons.factorio_data_dir() == "":
		return false
	_read_defs()
	return _water.has(tile_name)


## After a surface change, once the chunks drawn with them are gone: forgets every layer if many
## are in use, so the new surface's ground has room. Pictures still being read land in the new
## table. True if it dropped them. A surface seen before (`next_surface`, note()) whose ground
## fits beside the layers loaded keeps them: going in and out of a Factorissimo building (Nauvis'
## 39 kinds of ground with Space Exploration, the factory floor's 4) dropped and read them all
## again on every door, and its terrain meshes kept (world.gd) with them.
static func trim(next_surface := -1) -> bool:
	if _images.size() < TRIM_LAYERS:
		return false
	var seen: Dictionary = _seen_on.get(next_surface, {})
	if not seen.is_empty():
		var more := 0
		for tile_name in seen:
			if not _gfx.has(tile_name) and not _pending.has(tile_name):
				more += 1
		if _images.size() + _pending.size() + more <= MAX_LAYERS:
			return false
	if not _upload.is_empty():
		JobPool.task_finish(int(_upload[0]), "tex")  # an array of the old layers
		_upload = []
	_staged.clear()
	_gfx.clear()
	_images.clear()
	_infos = PackedColorArray()
	_reflects = PackedFloat32Array()
	_banks = PackedVector4Array()
	_sparks = PackedFloat32Array()
	_edge_tints = PackedVector4Array()
	_depths = PackedVector4Array()
	_height_sources = PackedStringArray()
	_depth_params = PackedVector4Array()
	_published_layers.clear()
	_pbr_images.clear()
	_pbr_metas = PackedColorArray()
	_pbr_array = null
	_pbr_room = 0
	_pbr_uploaded = 0
	Visuals.set_terrain_param(&"has_tile_pbr", false)
	_room = 0  # the next commit makes a new array (a loading moment: the surface changed)
	_uploaded = 0
	_changed = true
	generation += 1
	layout += 1
	return true


## The kinds of ground each surface has shown: surface index -> {tile name: true}.
static var _seen_on := {}


## A chunk of `surface` has this kind of ground (world.gd, as chunks arrive).
static func note(surface: int, tile_name: String) -> void:
	var seen: Dictionary = _seen_on.get(surface, {})
	if seen.is_empty():
		_seen_on[surface] = seen
	seen[tile_name] = true


## Another game: no surface's ground is known.
static func forget_surfaces() -> void:
	_seen_on.clear()


## How many layers are in use (for tests).
static func layer_count() -> int:
	return _images.size()


## The graphics for a tile if lookup() has them ready, without starting anything.
static func peek(tile_name: String) -> TileGfx:
	return _gfx.get(tile_name)


## The bridge's record for a tile when it should be drawn from it: a tile the game's own Lua files
## don't define (a mod's), or one a mod has given pictures from outside the built-in mods. The
## built-in tiles keep the path tuned for them (copies of water, frozen floors). {} for none.
static func _record(tile_name: String) -> Dictionary:
	return {} if disabled else _mod_tile_record(tile_name)


static func _mod_tile_record(tile_name: String) -> Dictionary:
	var rec: Variant = ModGraphics.tiles.get(tile_name)
	if not rec is Dictionary:
		return {}
	var r := rec as Dictionary
	# Whether the game's own files define it decides which path draws it, so read them first:
	# is_water_tile() asks before lookup() has, and a built-in tile taken for a mod's got the list's
	# water flag (empty space round every platform drawn as water).
	if ItemIcons.factorio_data_dir() != "":
		_read_defs()
	if _defs.has(tile_name):
		var first := ""
		if r.get("mat") is Array:
			first = str(r.mat[0])
		elif r.get("main") is Array and not (r.main as Array).is_empty():
			first = str(r.main[0][0])
		if ModFiles.split(first)[0] in ModFiles.BUILT_IN:
			return {}
	return r


static func _def_cache_key(g: TileGfx, block: String, comp_req: int) -> String:
	# Old Fulgoran layers packed multi-row sheets as one long strip.
	if "material_background" in block and "line_length" in block:
		block += "|material-grid"
	if g.water and not water_look_old():
		block += _liquid_key() + str(g.liquid)
	block += _bank_key(g)
	return "%d|def|%s|%d|%s|%s|%s" % [CACHE_VERSION, g.name, comp_req, str(g.tint), _data_stamp, block]


static func _rec_cache_key(g: TileGfx, rec: Dictionary, fp: String, comp_req: int) -> String:
	var look := "" if water_look_old() or not rec.has("liq") else _liquid_key()
	return "%d|rec|%s|%d|%s|%s" % [CACHE_VERSION, g.name, comp_req, fp, JSON.stringify(rec)] + look + _bank_key(g)


static func _pack_cache_key(g: TileGfx, files: Array, spec: Dictionary, comp_req: int) -> String:
	var fparts := PackedStringArray()
	for f: Variant in files:
		var p := str(f)
		fparts.append("%s:%s" % [p, ModelPacks.file_stamp(p)])
	return "%d|pack|%s|%d|%s|%s" % [CACHE_VERSION, g.name, comp_req, JSON.stringify(spec), "|".join(fparts)] + _bank_key(g) \
		+ ("" if g.tint == Color.WHITE else "|tint|" + str(g.tint))


## (A native library from before swamp_layer draws swamps as they were: not under the same key.)
static func _liquid_key() -> String:
	return "|liquid1|" if _tex_gen() != null and _tex_gen().has_method(&"swamp_layer") else "|liquid0|"


static func _bank_key(g: TileGfx) -> String:
	return "" if g.bank_sheet == "" else "|bank1|" + g.bank_sheet


static func _cache_path(tile_name: String, key_hash: String) -> String:
	return CACHE_DIR.path_join("terrain-%s-%s.bin" % [tile_name.validate_filename(), key_hash.substr(0, 16)])


static func _read_tile_cache(g: TileGfx, key: String, comp_req: int) -> Image:
	if not disk_cache or key == "":
		return null
	var key_hash := key.sha256_text()
	var path := _cache_path(g.name, key_hash)
	if not FileAccess.file_exists(path):
		return null
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return null
	var raw: Variant = f.get_var(false)
	f.close()
	if not (raw is Dictionary):
		return null
	var d := raw as Dictionary
	if int(d.get("v", 0)) != CACHE_VERSION or str(d.get("k", "")) != key_hash:
		return null
	var w := int(d.get("w", 0))
	var h := int(d.get("h", 0))
	var fmt := int(d.get("fmt", -1))
	var raw_len := int(d.get("raw_len", 0))
	var raw_data: Variant = d.get("data")
	if w <= 0 or h <= 0 or fmt < 0 or raw_len <= 0 or not (raw_data is PackedByteArray):
		return null
	if (comp_req == 0 and fmt != Image.FORMAT_RGBA8) or (comp_req != 0 and fmt == Image.FORMAT_RGBA8):
		return null
	var packed: PackedByteArray = raw_data
	var bytes: PackedByteArray = packed.decompress(raw_len, FileAccess.COMPRESSION_FASTLZ) if int(d.get("comp", 0)) == 1 else packed
	if bytes.size() != raw_len:
		return null
	var img := Image.create_from_data(w, h, bool(d.get("mip", true)), fmt as Image.Format, bytes)
	if img == null or img.is_empty():
		return null
	var raw_sizes: Variant = d.get("sizes")
	var raw_mat: Variant = d.get("mat")
	g.sizes = raw_sizes if raw_sizes is Array else []
	g.material = raw_mat if raw_mat is Vector2i else Vector2i.ZERO
	g.material_count = int(d.get("mat_n", 0))
	g.reflect = float(d.get("ref", 1.0))
	var raw_bank: Variant = d.get("bank")
	if raw_bank is Color:
		g.bank = raw_bank
	_loaded_mutex.lock()
	cache_hits += 1
	_loaded_mutex.unlock()
	return img


static func _write_tile_cache(g: TileGfx, key: String, img: Image) -> void:
	if not disk_cache or key == "" or img == null or img.is_empty():
		return
	_cache_mutex.lock()
	if not _cache_dir_made:
		DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(CACHE_DIR))
		_cache_dir_made = true
	_cache_mutex.unlock()
	var key_hash := key.sha256_text()
	var path := _cache_path(g.name, key_hash)
	var tmp := path + ".tmp." + str(OS.get_thread_caller_id())
	var raw := img.get_data()
	var comp := 0
	var payload := raw
	if img.get_format() == Image.FORMAT_RGBA8:
		var z := raw.compress(FileAccess.COMPRESSION_FASTLZ)
		if not z.is_empty() and z.size() < raw.size():
			payload = z
			comp = 1
	var f := FileAccess.open(tmp, FileAccess.WRITE)
	if f == null:
		return
	var entry := {
		"v": CACHE_VERSION, "k": key_hash,
		"w": img.get_width(), "h": img.get_height(), "fmt": int(img.get_format()), "mip": img.has_mipmaps(),
		"comp": comp, "raw_len": raw.size(), "data": payload,
		"sizes": g.sizes, "mat": g.material, "mat_n": g.material_count, "ref": g.reflect, "bank": g.bank,
	}
	f.store_var(entry, false)
	var ok := f.get_error() == OK
	f.close()
	var abs_tmp := ProjectSettings.globalize_path(tmp)
	var abs_path := ProjectSettings.globalize_path(path)
	if not ok or DirAccess.rename_absolute(abs_tmp, abs_path) != OK:
		if FileAccess.file_exists(tmp):
			DirAccess.remove_absolute(abs_tmp)
		return
	_cache_mutex.lock()
	_cache_writes += 1
	_cache_mutex.unlock()


## --terrain-prune-thread=off: the picture cache's pruning (every file's modified time read, the oldest removed) on
## the main thread in poll(), as before. On (the default): on a worker thread, one prune at a time (a new ground's
## picture written to the cache made the next poll() scan the folder: 2-14 ms on the main thread in
## tests/chunk_in_bench.gd, more on a slow disk; the pictures' reads already run on workers and already tolerate a
## pruned file, so nothing new races).
static var prune_thread := Switches.on("--terrain-prune-thread")
static var _prune_task := -1


static func _prune_tile_cache() -> void:
	if _prune_task >= 0:
		if not JobPool.task_done(_prune_task, "tex"):
			return  # still pruning: this poll's writes are counted next time
		JobPool.task_finish(_prune_task, "tex")
		_prune_task = -1
	_cache_mutex.lock()
	var writes := _cache_writes
	_cache_writes = 0
	_cache_mutex.unlock()
	if writes <= 0 or not DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(CACHE_DIR)):
		return
	if prune_thread:
		_prune_task = JobPool.task(_prune_now, JobPool.FAR, "terrain cache prune", null, "tex")
		return
	_prune_now()


## The prune itself (a worker's, or the main thread's with --terrain-prune-thread=off).
static func _prune_now() -> void:
	var files: Array = []
	for fname in DirAccess.get_files_at(CACHE_DIR):
		if Workers.quitting:
			return
		if fname.begins_with("terrain-") and fname.ends_with(".bin"):
			files.append([FileAccess.get_modified_time(CACHE_DIR.path_join(fname)), fname])
	if files.size() <= CACHE_KEEP:
		return
	files.sort()
	while files.size() > CACHE_KEEP:
		var oldest: String = str(files.pop_front()[1])
		DirAccess.remove_absolute(ProjectSettings.globalize_path(CACHE_DIR.path_join(oldest)))


static func _load_record(g: TileGfx, rec: Dictionary, fp := "", comp_req := _compress, holder := [], maps := {}, spec := {}) -> void:
	var t0 := Time.get_ticks_msec()
	var from_cache := true
	var image := _read_tile_cache(g, _rec_cache_key(g, rec, fp, comp_req), comp_req)
	if image == null:
		from_cache = false
		image = _build_layer_from_record(g, rec)
		if image != null:
			var actual_comp := 0 if image.get_format() == Image.FORMAT_RGBA8 else 1
			g.bank = _bank_colour(g.bank_sheet)
			_write_tile_cache(g, _rec_cache_key(g, rec, fp, actual_comp), image)
	if image != null and not maps.is_empty():
		_build_pbr_layer(g, maps, spec, holder)
	if not holder.is_empty():
		holder[0] = image
	if image != null:
		print_verbose("Terrain: %s from %s (layer %d, %d ms)" % [g.name, "disk cache" if from_cache else "its mod's graphics", g.priority, Time.get_ticks_msec() - t0])


static func _load_pack(g: TileGfx, files: Array, block: String, spec: Dictionary, comp_req := _compress, holder := [], maps := {}) -> void:
	var t0 := Time.get_ticks_msec()
	var from_cache := true
	var image := _read_tile_cache(g, _pack_cache_key(g, files, spec, comp_req), comp_req)
	if image == null:
		from_cache = false
		image = _build_layer_from_pack(g, files, block, spec)
		if image != null:
			var actual_comp := 0 if image.get_format() == Image.FORMAT_RGBA8 else 1
			g.bank = _bank_colour(g.bank_sheet)
			_write_tile_cache(g, _pack_cache_key(g, files, spec, actual_comp), image)
	if image != null and not maps.is_empty():
		_build_pbr_layer(g, maps, spec, holder)
	if not holder.is_empty():
		holder[0] = image
	if image != null:
		print_verbose("Terrain: %s from %s (layer %d, %d ms)" % [g.name, "disk cache" if from_cache else "model pack", g.priority, Time.get_ticks_msec() - t0])


static func _load_pack_image(path: String) -> Image:
	var img := ModelPacks.load_image(path)
	if img == null or img.is_empty():
		return null
	if img.is_compressed():
		img.decompress()
	img.convert(Image.FORMAT_RGBA8)
	return img


static func _use_pbr_compress() -> bool:
	return compress_pbr and (_use_native_bc() or OS.has_feature("editor"))


static func _compress_pbr_image(pbr: Image) -> Image:
	if pbr == null or pbr.is_empty():
		return null
	if _use_native_bc():
		var comp_obj := _native_compressor_instance()
		if comp_obj != null:
			var compressed: Image = comp_obj.call(&"compress_image", pbr, true, true) as Image
			if compressed != null and not compressed.is_empty():
				return compressed
	if OS.has_feature("editor"):
		var copy := pbr.duplicate() as Image
		if copy != null and not copy.is_empty():
			if not copy.has_mipmaps():
				copy.generate_mipmaps()
			if copy.compress(Image.COMPRESS_S3TC, Image.COMPRESS_SOURCE_GENERIC) == OK:
				return copy
	return null


static func _pbr_cache_key(g: TileGfx, maps: Dictionary, spec: Dictionary, comp_req := 0) -> String:
	var parts := PackedStringArray()
	for kind: String in ["normal", "height", "roughness"]:
		var files: Variant = maps.get(kind)
		if files is Array:
			for f: Variant in files:
				var p := str(f)
				parts.append("%s:%s:%s" % [kind, p, ModelPacks.file_stamp(p)])
	var sp := {
		"flip_x": bool(spec.get("normal_flip_x", false)),
		"flip_y": bool(spec.get("normal_flip_y", false)),
		"count": int(spec.get("count", 1)),
		"size": spec.get("size", []),
		"sizes": g.sizes,
		"mat": [g.material.x, g.material.y, g.material_count],
		"comp": comp_req,
	}
	return "%d|pbr|%s|%s|%s" % [CACHE_VERSION, g.name, JSON.stringify(sp), "|".join(parts)]


static func _read_pbr_cache(tile_name: String, key: String, comp_req := 0) -> Array:
	if not disk_cache or key == "":
		return []
	var key_hash := key.sha256_text()
	var path := _cache_path(tile_name + "-pbr", key_hash)
	if not FileAccess.file_exists(path):
		return []
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return []
	var raw: Variant = f.get_var(false)
	f.close()
	if not (raw is Dictionary):
		return []
	var d := raw as Dictionary
	if int(d.get("v", 0)) != CACHE_VERSION or str(d.get("k", "")) != key_hash:
		return []
	var w := int(d.get("w", 0))
	var h := int(d.get("h", 0))
	var fmt := int(d.get("fmt", Image.FORMAT_RGBA8))
	var raw_len := int(d.get("raw_len", 0))
	var raw_data: Variant = d.get("data")
	if w <= 0 or h <= 0 or raw_len <= 0 or not (raw_data is PackedByteArray):
		return []
	if (comp_req == 0 and fmt != Image.FORMAT_RGBA8) or (comp_req != 0 and fmt != Image.FORMAT_DXT5):
		return []
	var packed: PackedByteArray = raw_data
	var bytes: PackedByteArray = packed.decompress(raw_len, FileAccess.COMPRESSION_FASTLZ) if int(d.get("comp", 0)) == 1 else packed
	if bytes.size() != raw_len:
		return []
	var img := Image.create_from_data(w, h, bool(d.get("mip", true)), fmt as Image.Format, bytes)
	if img == null or img.is_empty():
		return []
	return [img, int(d.get("pflags", 0))]


static func _write_pbr_cache(tile_name: String, key: String, img: Image, pflags: int) -> void:
	if not disk_cache or key == "" or img == null or img.is_empty():
		return
	_cache_mutex.lock()
	if not _cache_dir_made:
		DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(CACHE_DIR))
		_cache_dir_made = true
	_cache_mutex.unlock()
	var key_hash := key.sha256_text()
	var path := _cache_path(tile_name + "-pbr", key_hash)
	var tmp := path + ".tmp." + str(OS.get_thread_caller_id())
	var raw := img.get_data()
	var comp := 0
	var payload := raw
	if img.get_format() == Image.FORMAT_RGBA8:
		var z := raw.compress(FileAccess.COMPRESSION_FASTLZ)
		if not z.is_empty() and z.size() < raw.size():
			payload = z
			comp = 1
	var f := FileAccess.open(tmp, FileAccess.WRITE)
	if f == null:
		return
	var entry := {
		"v": CACHE_VERSION, "k": key_hash, "pflags": pflags,
		"w": img.get_width(), "h": img.get_height(), "fmt": int(img.get_format()), "mip": img.has_mipmaps(),
		"comp": comp, "raw_len": raw.size(), "data": payload,
	}
	f.store_var(entry, false)
	var ok := f.get_error() == OK
	f.close()
	var abs_tmp := ProjectSettings.globalize_path(tmp)
	var abs_path := ProjectSettings.globalize_path(path)
	if not ok or DirAccess.rename_absolute(abs_tmp, abs_path) != OK:
		if FileAccess.file_exists(tmp):
			DirAccess.remove_absolute(abs_tmp)
		return
	_cache_mutex.lock()
	_cache_writes += 1
	_cache_mutex.unlock()


## Repacks optional -normal, -height, and -roughness maps into one linear 2048 x 1024 RGBA8
## (or BC3/DXT5 when --compress-pbr-textures is active) companion layer aligned to g's slot layout
## (RG = XY normal, B = roughness, A = height).
static func _build_pbr_layer(g: TileGfx, maps: Dictionary, spec: Dictionary, holder: Array) -> void:
	if maps.is_empty() or holder.size() < 5:
		return
	var comp_req := 1 if _use_pbr_compress() else 0
	var pbr_key := _pbr_cache_key(g, maps, spec, comp_req)
	var cached := _read_pbr_cache(g.name, pbr_key, comp_req)
	var norm_strength := clampf(float(spec.get("normal_strength", 1.0)), 0.0, 4.0)
	var height_strength := clampf(float(spec.get("height_strength", 1.0)), 0.0, 4.0)
	if cached.size() == 2:
		holder[1] = cached[0]
		holder[2] = cached[1]
		holder[3] = norm_strength
		holder[4] = height_strength
		return
	var n_img: Image = _repack_map_into_slots(g, maps.get("normal", []), spec, true) if maps.has("normal") else null
	var h_img: Image = _repack_map_into_slots(g, maps.get("height", []), spec, false) if maps.has("height") else null
	var r_img: Image = _repack_map_into_slots(g, maps.get("roughness", []), spec, false) if maps.has("roughness") else null
	var flags := (1 if n_img != null else 0) | (2 if h_img != null else 0) | (4 if r_img != null else 0)
	if flags == 0:
		return
	var lw := COLS * PX
	var lh := ROWS * PX
	var n_bytes := n_img.get_data() if n_img != null else PackedByteArray()
	var h_bytes := h_img.get_data() if h_img != null else PackedByteArray()
	var r_bytes := r_img.get_data() if r_img != null else PackedByteArray()
	var flip_x := bool(spec.get("normal_flip_x", false))
	var flip_y := bool(spec.get("normal_flip_y", false))
	var tg := _tex_gen()
	var out_bytes: PackedByteArray = tg.call(&"pack_pbr_rgba8", n_bytes, h_bytes, r_bytes, lw, lh, flip_x, flip_y)
	if out_bytes.is_empty():
		return
	var pbr := Image.create_from_data(lw, lh, false, Image.FORMAT_RGBA8, out_bytes)
	if comp_req != 0:
		var comp_pbr := _compress_pbr_image(pbr)
		if comp_pbr != null:
			pbr = comp_pbr
		else:
			pbr.generate_mipmaps()
	else:
		pbr.generate_mipmaps()
	var actual_comp := 0 if pbr.get_format() == Image.FORMAT_RGBA8 else 1
	_write_pbr_cache(g.name, _pbr_cache_key(g, maps, spec, actual_comp), pbr, flags)
	holder[1] = pbr
	holder[2] = flags
	holder[3] = norm_strength
	holder[4] = height_strength


static func _clamp_template_slot_borders(layer: Image, dst: Vector2i, sw: int, clamp_top: bool, clamp_bottom: bool, clamp_right: bool) -> void:
	if sw < 4:
		return
	_tex_gen().call(&"clamp_template_slot_borders", layer, dst.x, dst.y, sw, clamp_top, clamp_bottom, clamp_right)


static func _repack_map_into_slots(g: TileGfx, files: Array, spec: Dictionary, is_normal: bool) -> Image:
	if files.is_empty():
		return null
	var images: Array[Image] = []
	for f: Variant in files:
		var im := _load_pack_image(str(f))
		if im != null:
			images.append(im)
	if images.is_empty():
		return null
	var layer := Image.create_empty(COLS * PX, ROWS * PX, false, Image.FORMAT_RGBA8)
	if not g.sizes.is_empty():
		if images.size() == 1 and _is_template_sheet(images[0]) and not spec.has("size") and not spec.has("count"):
			var sheet := images[0]
			sheet.convert(Image.FORMAT_RGB8)
			sheet.convert(Image.FORMAT_RGBA8)
			var any := false
			for entry: Array in g.sizes:
				var s := int(entry[0])
				var cnt := int(entry[3])
				var y: int = TEMPLATE_Y[s]
				cnt = mini(cnt, mini(16, sheet.get_width() / (s * PX)))
				if y + s * PX > sheet.get_height() or cnt <= 0:
					continue
				var sw := s * PX
				var rects := PackedInt32Array()
				for v in cnt:
					var dst := _slot_px(s, v)
					rects.append_array([v * sw, y, sw, sw, dst.x, dst.y])
				_tex_gen().call(&"blit_slots", layer, sheet, rects)
				if is_normal:
					for v in cnt:
						var dst := _slot_px(s, v)
						_clamp_template_slot_borders(layer, dst, sw, y > 0, s < 4, v == cnt - 1 and cnt * sw < sheet.get_width())
				any = true
			if not any:
				return null
			_fill_empty_slots(layer)
			return layer
		var im0: Image = images[0].duplicate()
		var wf := float(im0.get_width()) / float(PX)
		var hf := float(im0.get_height()) / float(PX)
		if wf > float(COLS) or hf > float(ROWS):
			var scale_down := minf(float(COLS) / wf, float(ROWS) / hf)
			wf *= scale_down
			hf *= scale_down
		var w := clampi(roundi(wf), 1, COLS)
		var h := clampi(roundi(hf), 1, ROWS)
		if spec.has("size"):
			var sz: Array = spec["size"]
			w = clampi(int(sz[0]), 1, COLS)
			h = clampi(int(sz[1]), 1, ROWS)
		var target_w := w * PX
		var target_h := h * PX
		if im0.get_width() != target_w or im0.get_height() != target_h:
			var interp := Image.INTERPOLATE_LANCZOS if (im0.get_width() > target_w or im0.get_height() > target_h) else Image.INTERPOLATE_BILINEAR
			im0.resize(target_w, target_h, interp)
		im0.convert(Image.FORMAT_RGB8)
		im0.convert(Image.FORMAT_RGBA8)
		layer.blit_rect(im0, Rect2i(0, 0, target_w, target_h), Vector2i.ZERO)
		_tile_fill_layer(layer, target_w, target_h)
		return layer
	if g.material_count > 0:
		var w := clampi(g.material.x, 1, COLS)
		var h := clampi(g.material.y, 1, ROWS)
		if images.size() == 1:
			var cnt := int(spec.get("count", 1))
			if cnt <= 1 and g.material_count > 1 and images[0].get_width() >= images[0].get_height() * g.material_count:
				cnt = g.material_count
			if cnt > 1:
				var strip := images[0]
				var sw := strip.get_width() / cnt
				var sh := strip.get_height()
				if sw > 0 and sh > 0:
					var sliced: Array[Image] = []
					for i in cnt:
						sliced.append(strip.get_region(Rect2i(i * sw, 0, sw, sh)))
					images = sliced
		var per_row := COLS / w
		var target_w := w * PX
		var target_h := h * PX
		for v in g.material_count:
			var im: Image = images[v % images.size()].duplicate()
			if im.get_width() != target_w or im.get_height() != target_h:
				var interp := Image.INTERPOLATE_LANCZOS if (im.get_width() > target_w or im.get_height() > target_h) else Image.INTERPOLATE_BILINEAR
				im.resize(target_w, target_h, interp)
			im.convert(Image.FORMAT_RGB8)
			im.convert(Image.FORMAT_RGBA8)
			layer.blit_rect(im, Rect2i(0, 0, target_w, target_h), Vector2i((v % per_row) * w, (v / per_row) * h) * PX)
		if g.material_count == 1:
			_tile_fill_layer(layer, target_w, target_h)
		else:
			_fill_empty_slots(layer)
		return layer
	return null


static func _build_layer_from_pack(g: TileGfx, files: Array, block: String, spec: Dictionary) -> Image:
	var images: Array[Image] = []
	for f: Variant in files:
		var im := _load_pack_image(str(f))
		if im != null:
			images.append(im)
	if images.is_empty():
		return null
	var layer := Image.create_empty(COLS * PX, ROWS * PX, false, Image.FORMAT_RGBA8)
	# Mode A: Factorio-style template sheet (1x1, 2x2, 4x4 rows).
	if images.size() == 1 and _is_template_sheet(images[0]) and not spec.has("size") and not spec.has("count"):
		var sheet: Image = images[0]
		var max_size := int(_num(block, "max_size", 4)) if block != "" else 4
		var default_probs := {4: 0.4, 2: 0.6, 1: 1.0}
		var any := false
		for s in [4, 2, 1]:
			if s > max_size:
				continue
			var opts: Array = _size_options(block, s) if block != "" else [float(default_probs[s]), PackedFloat32Array()]
			var weights: PackedFloat32Array = opts[1]
			var count := weights.size() if not weights.is_empty() else 16
			var y: int = TEMPLATE_Y[s]
			count = mini(count, mini(16, sheet.get_width() / (s * PX)))
			if y + s * PX > sheet.get_height() or count <= 0:
				continue
			var rects := PackedInt32Array()
			for v in count:
				var dst := _slot_px(s, v)
				rects.append_array([v * s * PX, y, s * PX, s * PX, dst.x, dst.y])
			_tex_gen().call(&"blit_slots", layer, sheet, rects)
			g.sizes.append([s, opts[0], _cumulative(weights, count), count])
			any = true
		if not any:
			return null
		_fill_empty_slots(layer)
		if g.tint != Color.WHITE:
			_tex_gen().call(&"tint_image_rgb", layer, g.tint)
		return _finish_layer(layer)
	# Mode B: Horizontal strip of `count` variants in one image.
	if images.size() == 1 and int(spec.get("count", 1)) > 1:
		var strip: Image = images[0]
		var cnt := int(spec["count"])
		var sw := strip.get_width() / cnt
		var sh := strip.get_height()
		if sw <= 0 or sh <= 0:
			return null
		var sliced: Array[Image] = []
		for i in cnt:
			sliced.append(strip.get_region(Rect2i(i * sw, 0, sw, sh)))
		images = sliced
	# Mode C: Seamless texture or multi-variant list packed into material_background slots.
	var w := 1
	var h := 1
	if spec.has("size"):
		var sz: Array = spec["size"]
		w = clampi(int(sz[0]), 1, COLS)
		h = clampi(int(sz[1]), 1, ROWS)
	else:
		var img0: Image = images[0]
		var wf := float(img0.get_width()) / float(PX)
		var hf := float(img0.get_height()) / float(PX)
		if wf > float(COLS) or hf > float(ROWS):
			var scale_down := minf(float(COLS) / wf, float(ROWS) / hf)
			wf *= scale_down
			hf *= scale_down
		w = clampi(roundi(wf), 1, COLS)
		h = clampi(roundi(hf), 1, ROWS)
		if images.size() > 1:
			while (COLS / w) * (ROWS / h) < images.size() and (w > 1 or h > 1):
				if w >= h and w > 1:
					w = maxi(1, w / 2)
				elif h > 1:
					h = maxi(1, h / 2)
	var per_row := COLS / w
	var max_slots := per_row * (ROWS / h)
	var count := mini(images.size(), max_slots)
	if count <= 0:
		return null
	var target_w := w * PX
	var target_h := h * PX
	for v in count:
		var im: Image = images[v].duplicate()
		if im.get_width() != target_w or im.get_height() != target_h:
			var interp := Image.INTERPOLATE_LANCZOS if (im.get_width() > target_w or im.get_height() > target_h) else Image.INTERPOLATE_BILINEAR
			im.resize(target_w, target_h, interp)
		# Keep alpha solid so _fill_empty_slots never mistakes a translucent pixel for an empty slot.
		im.convert(Image.FORMAT_RGB8)
		im.convert(Image.FORMAT_RGBA8)
		layer.blit_rect(im, Rect2i(0, 0, target_w, target_h), Vector2i((v % per_row) * w, (v / per_row) * h) * PX)
	g.material = Vector2i(w, h)
	g.material_count = count
	if count == 1:
		_tile_fill_layer(layer, target_w, target_h)
	else:
		_fill_empty_slots(layer)
	if g.tint != Color.WHITE:
		_tex_gen().call(&"tint_image_rgb", layer, g.tint)
	return _finish_layer(layer)


## Repeats a single `(0, 0, bw, bh)` seamless block across the whole layer so mipmaps and filtering
## wrap cleanly past the block's edges.
static func _tile_fill_layer(layer: Image, bw: int, bh: int) -> void:
	_tex_gen().call(&"tile_fill_layer", layer, bw, bh, COLS, ROWS, PX)


## One layer from the bridge's record (gfx_extract.lua's tile format), as _build_layer does from
## the Lua files. Pictures drawn at another scale than Factorio's usual 0.5 (64 px a tile) are
## resized to it.
static func _build_layer_from_record(g: TileGfx, rec: Dictionary) -> Image:
	var layer := Image.create_empty(COLS * PX, ROWS * PX, false, Image.FORMAT_RGBA8)
	if rec.get("fx") is String:
		var effect := _sheet(str(rec.fx))
		var mc := Color.BLACK
		if rec.get("map") is Array and (rec.map as Array).size() >= 3:
			mc = Color(float(rec.map[0]), float(rec.map[1]), float(rec.map[2]))
		if effect != null and _effect_into(g, layer, effect, mc):
			return _finish_layer(layer)
	var any := false
	if rec.get("mat") is Array and (rec.mat as Array).size() >= 2:
		var m: Array = rec.mat
		var sheet := _scaled(_sheet(str(m[0])), float(m[2]) if m.size() > 2 else 0.5)
		var count := int(m[1])
		if sheet == null or count <= 0:
			return null
		var w := sheet.get_width() / count / PX
		var h := sheet.get_height() / PX
		if w <= 0 or h <= 0 or w > COLS or h > ROWS:
			return null
		var per_row := COLS / w
		count = mini(count, per_row * (ROWS / h))
		for v in count:
			layer.blit_rect(sheet, Rect2i(v * w * PX, 0, w * PX, h * PX), Vector2i((v % per_row) * w, (v / per_row) * h) * PX)
		g.material = Vector2i(w, h)
		g.material_count = count
		any = true
	elif rec.get("main") is Array:
		var by_size := {}
		for e in rec.main:
			if e is Array and (e as Array).size() >= 8:
				var sz := int(e[2])
				if sz in [1, 2, 4] and not by_size.has(sz):
					by_size[sz] = e
		var sheets := {}
		for sz in [4, 2, 1]:
			if not by_size.has(sz):
				continue
			var e: Array = by_size[sz]
			var scale := float(e[8]) if e.size() > 8 else 1.0
			var key := "%s@%s" % [e[0], scale]
			if not sheets.has(key):
				sheets[key] = _scaled(_sheet(str(e[0])), scale)
			var sheet: Image = sheets[key]
			if sheet == null:
				continue
			var k := 2.0 * scale  # source pixels to ours
			var count := mini(16, int(e[1]))
			var x0 := roundi(float(e[3]) * k)
			var y0 := roundi(float(e[4]) * k)
			var line := maxi(1, int(e[5]))
			var placed := 0
			for v in count:
				var src := Vector2i(x0 + (v % line) * sz * PX, y0 + (v / line) * sz * PX)
				if src.x + sz * PX > sheet.get_width() or src.y + sz * PX > sheet.get_height():
					break
				layer.blit_rect(sheet, Rect2i(src, Vector2i(sz, sz) * PX), _slot_px(sz, v))
				placed += 1
			if placed > 0:
				var weights := PackedFloat32Array()
				if e[7] is Array:
					for wv in e[7]:
						weights.append(float(wv))
				g.sizes.append([sz, float(e[6]) if sz > 1 else 1.0, _cumulative(weights, placed), placed])
				any = true
	if not any:
		return null
	var tint := _rec_colour(rec.get("tint"))
	if tint.a > 0.0:
		tint.a = 1.0
		_tex_gen().call(&"tint_image_rgb", layer, tint)
	_fill_empty_slots(layer)
	if g.water:
		_water_over(layer, g.liquid)
	return _finish_layer(layer)


## A colour in the bridge's list ([r, g, b] or [r, g, b, a], 0-1), fully clear when there is none.
static func _rec_colour(v: Variant) -> Color:
	if not (v is Array) or (v as Array).size() < 3:
		return Color(0, 0, 0, 0)
	var a: Array = v
	return Color(float(a[0]), float(a[1]), float(a[2]), float(a[3]) if a.size() > 3 else 1.0)


## A sheet drawn at `scale` brought to Factorio's usual 0.5 (64 px a tile).
static func _scaled(sheet: Image, scale: float) -> Image:
	if sheet == null or is_equal_approx(scale, 0.5) or scale <= 0.0:
		return sheet
	var k := 2.0 * scale
	sheet.resize(maxi(1, roundi(sheet.get_width() * k)), maxi(1, roundi(sheet.get_height() * k)), Image.INTERPOLATE_BILINEAR)
	return sheet


## Fit once on the texture worker. Only the two unpainted, eight-variant
## installation sheets need maps. Keep authored and modded materials independent.
static func _fit_installed_slab(g: TileGfx, image: Image, source: String, holder: Array) -> void:
	if g.paving_rank < 3 or g.material != Vector2i(8, 8) or g.material_count != 8 or holder.size() < 5:
		return
	if not height_source_of(g.name).is_empty():
		g.fitted_slab = true  # resolve the actual backing layer in the upload snapshot
		return
	var span := depth_of(g.name).x
	if span <= 0.0:
		return
	var compress := 1 if _use_pbr_compress() else 0
	var key := "slabs2|%s|%s|%d" % [source, span, compress]
	var cached := _read_pbr_cache(g.name, key, compress)
	if cached.size() == 2:
		holder[1] = cached[0]
	else:
		var generator := _tex_gen()
		if generator == null or not generator.has_method(&"concrete_relief"):
			return  # Older native builds can still use the original brightness sampler.
		var raw := image.duplicate() as Image
		if raw.is_compressed() and raw.decompress() != OK:
			return
		raw.convert(Image.FORMAT_RGBA8)
		var fitted: Image = generator.call(&"concrete_relief", raw, g.paving_rank == 4, span)
		if fitted == null:
			return
		var packed: Image = _compress_pbr_image(fitted) if compress else null
		if packed == null:
			fitted.generate_mipmaps()
			packed = fitted
		holder[1] = packed
		_write_pbr_cache(g.name, key, packed, 3)
	holder[2] = 3
	g.fitted_slab = true


static func _load(g: TileGfx, block: String, comp_req := _compress, holder := [], maps := {}, spec := {}) -> void:
	var t0 := Time.get_ticks_msec()
	var from_cache := true
	var image := _read_tile_cache(g, _def_cache_key(g, block, comp_req), comp_req)
	if image == null:
		from_cache = false
		image = _build_layer(g, block)
		if image != null:
			var actual_comp := 0 if image.get_format() == Image.FORMAT_RGBA8 else 1
			g.bank = _bank_colour(g.bank_sheet)
			_write_tile_cache(g, _def_cache_key(g, block, actual_comp), image)
	if image != null and not maps.is_empty():
		_build_pbr_layer(g, maps, spec, holder)
	elif image != null and g.paving_rank >= 3:
		_fit_installed_slab(g, image, _def_cache_key(g, block, comp_req), holder)
	if not holder.is_empty():
		holder[0] = image
	if image != null:
		print_verbose("Terrain: %s from %s (layer %d, %d ms)" % [g.name, "disk cache" if from_cache else "Factorio's graphics", g.priority, Time.get_ticks_msec() - t0])


## Hands out the pictures read since the last call and puts them on the GPU. Main thread, once a
## frame. True when lookup() can answer more tiles than before.
static func poll() -> bool:
	var tp := Time.get_ticks_usec() if Probing.on else 0
	_sync_packs()
	for i in range(_abandoned_tasks.size() - 1, -1, -1):
		if JobPool.task_done(_abandoned_tasks[i], "tex"):
			JobPool.task_finish(_abandoned_tasks[i], "tex")
			_abandoned_tasks.remove_at(i)
	if Probing.on:
		Probing.add("tt_sync", tp)
		tp = Time.get_ticks_usec()
	if _list_generation != ModGraphics.generation and not water_look_old():
		# Water a mod has given another colour than the game's files say, known only now: read again.
		for tile_name in _gfx.keys():
			var g: TileGfx = _gfx[tile_name]
			if g.layer >= 0 and g.water and _defs.has(tile_name) and _record(tile_name).is_empty() \
					and not g.liquid.is_equal_approx(_liquid(tile_name, str(_defs[tile_name]))):
				_gfx.erase(tile_name)
				_changed = true
				relook = true
				layout += 1
	if _list_generation != ModGraphics.generation:
		# A graphics list arrived: tiles drawn in their map colour so far may have pictures now.
		_list_generation = ModGraphics.generation
		for tile_name in _gfx.keys():
			if (_gfx[tile_name] as TileGfx).layer < 0:
				_gfx.erase(tile_name)
				_changed = true
				relook = true
				layout += 1
	for tile_name in _pending.keys():
		var entry: Array = _pending[tile_name]
		var task := int(entry[0])
		if not JobPool.task_done(task, "tex"):
			continue
		_publish(tile_name, task, entry[2] as Array)
		Probing.count("tt_published")
	if Probing.on:
		Probing.add("tt_publish", tp)
		tp = Time.get_ticks_usec()
	commit()
	if Probing.on:
		Probing.add("tt_commit", tp)
		tp = Time.get_ticks_usec()
	_prune_tile_cache()
	if Probing.on:
		Probing.add("tt_prune", tp)
	var changed := _changed
	_changed = false
	if changed:
		generation += 1
	return changed


## Waits for the pictures still being read (before quitting).
static func finish_all() -> void:
	for task in _abandoned_tasks:
		JobPool.let_go(task)
	_abandoned_tasks.clear()
	if _prune_task >= 0:
		JobPool.let_go(_prune_task)
		_prune_task = -1
	if Workers.quitting:  # nobody sees the ground again: its pictures aren't put together
		for entry: Array in _pending.values():
			JobPool.let_go(int(entry[0]))
		_pending.clear()
		return
	for tile_name in _pending.keys():
		var entry: Array = _pending[tile_name]
		_publish(tile_name, int(entry[0]), entry[2] as Array)
	commit(true)


static func _publish(tile_name: String, task: int, holder: Array) -> void:
	JobPool.task_finish(task, "tex")
	var g: TileGfx = _pending[tile_name][1]
	_pending.erase(tile_name)
	var image: Image = holder[0] if not holder.is_empty() else null
	if image == null:
		g.sizes = []
		g.material_count = 0
	else:
		g.layer = _images.size()
		_images.append(image)
		_infos.append(g.shader_info())
		_reflects.append(g.reflect)
		var bank := g.bank.srgb_to_linear()
		_banks.append(Vector4(bank.r, bank.g, bank.b, 0.0 if g.bank.a == 0.0 else (-BANK_BEACH if g.beach else BANK_DEEP)))
		_sparks.append(g.spark)
		var edge_tint := g.edge_tint.srgb_to_linear()
		_edge_tints.append(Vector4(edge_tint.r, edge_tint.g, edge_tint.b, 1.0))
		var pbr_img: Image = holder[1] if holder.size() >= 2 else null
		var pflags := int(holder[2]) if holder.size() >= 3 else 0
		# Roughness alone cannot supply relief. Require either normal or height.
		var use_pbr := g.prefer_pbr and (g.share_slab or (pbr_img != null and (pflags & 3) != 0))
		# Only these layouts have an identical copy around the entire sampling region.
		# Variant sheets and missing companions retain their old atlas boundaries.
		var continuous := use_pbr and (g.share_slab or (pflags & 3) == 3) and g.material_count == 1 \
			and g.material.x * 2 <= COLS and g.material.y * 2 <= ROWS
		var d := Vector3.ZERO if (g.water and not ground_depth_old()) else depth_of(
			tile_name, use_pbr, g.relief_depth if continuous else 0.0)
		g.relief_depth = maxf(0.0, -d.x)
		if d.x < 0.0:
			d.y = g.relief_anchor
		_depths.append(Vector4(d.x, d.y, d.z, float(g.material.x) if g.material_count > 0 else 0.0))
		_height_sources.append(height_source_of(tile_name))
		var paving_name := _paving_base(tile_name, g.prefer_pbr)
		var edge := -1.0 if paving_name == "stone-path" else (1.0 if g.paving_edge else 0.0)
		# The steel rim is independent of who supplies the top plates.
		if g.orbital_deck:
			edge = -2.0
		var profile := 1.0 if is_crisp_depth_tile(tile_name) else 0.0
		if profile > 0.0 and PAVING_RISE.has(paving_name) and not ground_depth_old():
			profile = 3.0 if g.fitted_slab else 2.0
		_depth_params.append(Vector4(0.0, profile, g.paving_rise, edge))
		_published_layers[tile_name] = g.layer
		if pbr_img != null:
			var pbr_idx := _pbr_images.size()
			_pbr_images.append(pbr_img)
			var ns := float(holder[3]) if holder.size() >= 4 else 1.0
			var hs := float(holder[4]) if holder.size() >= 5 else 1.0
			_pbr_metas.append(Color(float(pbr_idx), float(pflags), ns, hs))
		else:
			_pbr_metas.append(Color(-1.0, 0.0, 1.0, 1.0))
		_dirty = true
		if upload_thread or layer_cap > 0:
			_staged[tile_name] = g  # known once the array with its layer is in use (commit)
			return
	_gfx[tile_name] = g
	_changed = true


## --terrain-layer-cap=<n>|off: how many update_layer calls one commit makes (default 1; off: all at once as
## before). A commit that waits (wait) always writes everything.
static var layer_cap: int = _parse_layer_cap()


static func _parse_layer_cap() -> int:
	var v := Switches.value("--terrain-layer-cap", "1")
	if v == "off":
		return 0
	return maxi(1, v.to_int()) if v.is_valid_int() else 1


static func _layer_budget(wait: bool) -> int:
	return -1 if wait or layer_cap <= 0 else layer_cap  # -1: no limit (never counts down to 0)


## Puts newly loaded layers on the GPU: each into its own layer of the array in use (update_layer, here:
## one picture's upload, 2-3 ms), or, when that array is full (or none is made yet), a new array with
## room for more, made on a worker thread (upload_thread) and taken into use once it is done (`wait`:
## now, before quitting or in tests), else made here and now. A tile whose layer the array in use
## doesn't have yet stays staged (lookup() null) until it does.
static func commit(wait := false) -> void:
	while true:
		if not _upload.is_empty():
			if not (wait or JobPool.task_done(int(_upload[0]), "tex")):
				return
			var tw := Time.get_ticks_usec() if Probing.on else 0
			JobPool.task_finish(int(_upload[0]), "tex")
			if Probing.on:
				Probing.add("tt_c_wait", tw)
				tw = Time.get_ticks_usec()
			var holder: Array = _upload[1]
			if holder[0] != null:
				_take_array(holder[0], int(_upload[5]), int(_upload[4]))
				if holder.size() >= 2 and holder[1] != null:
					_take_pbr_array(holder[1], int(_upload[8]), int(_upload[7]))
				if Probing.on:
					Probing.add("tt_c_take", tw)
					tw = Time.get_ticks_usec()
				_apply(_upload[2], _upload[3], _upload[6], _upload[9], _upload[10], _upload[11])
				if Probing.on:
					Probing.add("tt_c_apply_new", tw)
					tw = Time.get_ticks_usec()
			_release(int(_upload[4]))
			if Probing.on:
				Probing.add("tt_c_release", tw)
			_upload = []
		if not _dirty or _images.is_empty():
			return
		_dirty = false
		# (Only while no array is being made: the worker reads the pictures it was given.)
		var tf := Time.get_ticks_usec() if Probing.on else 0
		for i in range(_uploaded, _images.size()):
			if not _fit(i):
				_plain_all()  # (a picture that wouldn't compress after others did: rare)
				break
		for i in range(_pbr_uploaded, _pbr_images.size()):
			if not _fit_pbr(i):
				_plain_pbr_all()
				break
		if Probing.on:
			Probing.add("tt_c_fit", tf)
		var need_albedo := rebuild_layers or _room < _images.size() or _uploaded > _images.size()
		var need_pbr := not _pbr_images.is_empty() and (_pbr_array == null or rebuild_layers or _pbr_room < _pbr_images.size() or _pbr_uploaded > _pbr_images.size())
		if not need_albedo and not need_pbr:
			var tu := Time.get_ticks_usec() if Probing.on else 0
			var budget := _layer_budget(wait)
			while _uploaded < _images.size() and budget != 0:
				_array.update_layer(_images[_uploaded], _uploaded)
				_uploaded += 1
				layers_written += 1
				budget -= 1
			while _uploaded >= _images.size() and _pbr_uploaded < _pbr_images.size() and budget != 0:
				_pbr_array.update_layer(_pbr_images[_pbr_uploaded], _pbr_uploaded)
				_pbr_uploaded += 1
				budget -= 1
			if Probing.on:
				Probing.add("tt_c_update_layer", tu)
				tu = Time.get_ticks_usec()
			if _uploaded < _images.size() or _pbr_uploaded < _pbr_images.size():
				# --terrain-layer-cap: the rest next frame, from whatever the pictures are then
				_dirty = true
				return
			_apply(_infos, _reflects, _pbr_metas, _depths, _height_sources, _depth_params)
			if Probing.on:
				Probing.add("tt_c_apply", tu)
			_release(_uploaded)
			return
		if not need_albedo and need_pbr:
			var budget_b := _layer_budget(wait)
			while _uploaded < _images.size() and budget_b != 0:
				_array.update_layer(_images[_uploaded], _uploaded)
				_uploaded += 1
				layers_written += 1
				budget_b -= 1
			if _uploaded < _images.size():
				_dirty = true
				return
			var pbr_layers := _pbr_layers_with_room()
			if not upload_thread:
				var parr := Texture2DArray.new()
				if _make_array(parr, pbr_layers):
					_take_pbr_array(parr, pbr_layers.size(), _pbr_images.size())
					_apply(_infos, _reflects, _pbr_metas, _depths, _height_sources, _depth_params)
				_release(_uploaded)
				return
			var holder: Array = [_array, Texture2DArray.new()]
			_upload = [JobPool.task(_upload_task.bind(holder, [], pbr_layers), JobPool.FAR, "terrain pbr layers", null, "tex"),
				holder, _infos.duplicate(), _reflects.duplicate(), _images.size(), _room,
				_pbr_metas.duplicate(), _pbr_images.size(), pbr_layers.size(),
				_depths.duplicate(), _height_sources.duplicate(), _depth_params.duplicate()]
			if not wait:
				return
			continue
		var tl := Time.get_ticks_usec() if Probing.on else 0
		var layers := _layers_with_room()
		var pbr_layers: Array[Image] = []
		if need_pbr:
			pbr_layers = _pbr_layers_with_room()
		if Probing.on:
			Probing.add("tt_c_layers", tl)
			Probing.count("tt_c_layers_n", layers.size())
			tl = Time.get_ticks_usec()
		if not upload_thread:
			Probing.count("tt_c_main_array")
			var arr := Texture2DArray.new()
			if _make_array(arr, layers):
				_take_array(arr, layers.size(), _images.size())
				if need_pbr:
					var parr := Texture2DArray.new()
					if _make_array(parr, pbr_layers):
						_take_pbr_array(parr, pbr_layers.size(), _pbr_images.size())
				elif _pbr_array != null:
					for i in range(_pbr_uploaded, _pbr_images.size()):
						_pbr_array.update_layer(_pbr_images[i], i)
					_pbr_uploaded = _pbr_images.size()
				_apply(_infos, _reflects, _pbr_metas, _depths, _height_sources, _depth_params)
				_release(_uploaded)
			return
		var holder: Array = [Texture2DArray.new(), Texture2DArray.new() if need_pbr else null]
		if not need_pbr and _pbr_array != null:
			for i in range(_pbr_uploaded, _pbr_images.size()):
				_pbr_array.update_layer(_pbr_images[i], i)
			_pbr_uploaded = _pbr_images.size()
		if Probing.on:
			Probing.add("tt_c_holder", tl)
			tl = Time.get_ticks_usec()
		_upload = [JobPool.task(_upload_task.bind(holder, layers, pbr_layers), JobPool.FAR, "terrain layers", null, "tex"),
			holder, _infos.duplicate(), _reflects.duplicate(), _images.size(), layers.size(),
			_pbr_metas.duplicate(), _pbr_images.size(), pbr_layers.size() if need_pbr else _pbr_room,
			_depths.duplicate(), _height_sources.duplicate(), _depth_params.duplicate()]
		if Probing.on:
			Probing.add("tt_c_add_task", tl)
		if not wait:
			return


## The tiles whose layers the array in use has (below `layers`) are known from now on.
static func _release(layers: int) -> void:
	for tile_name in _staged.keys():
		if (_staged[tile_name] as TileGfx).layer < layers:
			_gfx[tile_name] = _staged[tile_name]
			_staged.erase(tile_name)
			_changed = true


## A worker's part: the array made from the layers it was given (null in `holder` if that failed).
static func _upload_task(holder: Array, images: Array, pbr_images: Array = []) -> void:
	if not images.is_empty():
		if not _make_array(holder[0], images):
			holder[0] = null
	if not pbr_images.is_empty() and holder.size() >= 2 and holder[1] != null:
		if not _make_array(holder[1], pbr_images):
			holder[1] = null


static func _make_array(arr: Texture2DArray, images: Array) -> bool:
	var err := arr.create_from_images(images)
	if err != OK:
		push_warning("Terrain textures: %s" % error_string(err))
		return false
	return true


## The array in use and the layers' table go to the ground's materials.
static func _apply(layer_infos: PackedColorArray, layer_reflects: PackedFloat32Array, pbr_metas := PackedColorArray(),
		layer_depths := PackedVector4Array(), layer_height_sources := PackedStringArray(),
		layer_params := PackedVector4Array()) -> void:
	# Vectors, not Colors: a Color array would be converted from sRGB on the way in.
	var infos := PackedVector4Array()
	infos.resize(MAX_LAYERS)
	for i in layer_infos.size():
		var c := layer_infos[i]
		infos[i] = Vector4(c.r, c.g, c.b, c.a)
	var pbrs := PackedVector4Array()
	pbrs.resize(MAX_LAYERS)
	pbrs.fill(Vector4(-1.0, 0.0, 1.0, 1.0))
	for i in mini(pbr_metas.size(), MAX_LAYERS):
		var c := pbr_metas[i]
		pbrs[i] = Vector4(c.r, c.g, c.b, c.a)
	# The coast's material has them too (Visuals.set_terrain_param); the water's own.
	Visuals.set_terrain_param(&"tiles", _array)
	Visuals.set_terrain_param(&"tile_info", infos)
	Visuals.set_terrain_param(&"textured", true)
	var depths := PackedVector4Array()
	depths.resize(MAX_LAYERS)
	var depth_srcs := PackedVector4Array()
	depth_srcs.resize(MAX_LAYERS)
	for i in mini(layer_depths.size(), MAX_LAYERS):
		depths[i] = layer_depths[i]
		var src_name := layer_height_sources[i] if i < layer_height_sources.size() else ""
		var params := layer_params[i] if i < layer_params.size() else Vector4.ZERO
		if src_name != "":
			var src_layer := int(_published_layers.get(src_name, -1))
			var pbr_has_h := i < pbr_metas.size() and pbr_metas[i].r >= 0.0 and (int(pbr_metas[i].g) & 2) != 0
			if pbr_has_h:
				params.x = float(i + 1)
			elif src_layer >= 0 and src_layer < layer_infos.size() and i < layer_infos.size() and layer_infos[i] == layer_infos[src_layer]:
				params.x = float(src_layer + 1)
				# The base can be published after the paint. Resolve against this
				# upload snapshot each time, never against a future texture array.
				if params.y == 3.0 and src_layer < layer_params.size() and layer_params[src_layer].y == 3.0 \
						and src_layer < layer_depths.size():
					pbrs[i] = pbrs[src_layer]
					depths[i] = layer_depths[src_layer]
				elif depths[i].x < 0.0 and src_layer < layer_depths.size() and layer_depths[src_layer].x < 0.0 \
						and pbrs[src_layer].x >= 0.0 and (int(pbrs[src_layer].y) & 3) == 3:
					pbrs[i] = pbrs[src_layer]
					# The base may come later in this very upload. Read its input,
					# so paint cannot drift away from the slab's zero plane.
					depths[i] = layer_depths[src_layer]
			else:
				params.x = -1.0
				params.y = 0.0
		elif params.y > 0.5:
			params.x = float(i + 1)
		if depths[i].x < 0.0 and pbrs[i].x < 0.0:
			depths[i].x = 0.0
		depth_srcs[i] = params
	Visuals.set_terrain_param(&"tile_pbr", pbrs)
	Visuals.set_terrain_param(&"tile_depth", depths)
	Visuals.set_terrain_param(&"tile_depth_src", depth_srcs)
	var has_pbr := _pbr_array != null and not _pbr_images.is_empty()
	Visuals.set_terrain_param(&"has_tile_pbr", has_pbr)
	if has_pbr:
		Visuals.set_terrain_param(&"tiles_pbr", _pbr_array)
	# (Those of layers not in the array yet do no harm: nothing is drawn with them.)
	var banks := _banks.duplicate()
	banks.resize(MAX_LAYERS)
	Visuals.set_terrain_param(&"tile_bank", banks)
	var edge_tints := _edge_tints.duplicate()
	edge_tints.resize(MAX_LAYERS)
	Visuals.set_terrain_param(&"tile_edge_tint", edge_tints)
	var sparks := _sparks.duplicate()
	sparks.resize(MAX_LAYERS)
	var water := Visuals.water_material()
	water.set_shader_parameter("tiles", _array)
	water.set_shader_parameter("tile_bank", banks)
	water.set_shader_parameter("tile_spark", sparks)
	water.set_shader_parameter("tile_info", infos)
	water.set_shader_parameter("textured", true)
	var reflects := layer_reflects.duplicate()
	reflects.resize(MAX_LAYERS)
	Visuals.water_material().set_shader_parameter("tile_reflect", reflects)


static func _pbr_layers_with_room() -> Array[Image]:
	var step := ARRAY_STEP if (not _pbr_images.is_empty() and _pbr_images[0].is_compressed()) else ARRAY_STEP_PLAIN
	var room := _pbr_images.size()
	if not rebuild_layers:
		room = _pbr_images.size() + step
		room = mini(room, MAX_LAYERS)
	var layers: Array[Image] = _pbr_images.duplicate()
	while layers.size() < room:
		layers.append(_pbr_images[0])
	return layers


static func _fit_pbr(i: int) -> bool:
	var image: Image = _pbr_images[i]
	var format := _pbr_images[0].get_format()
	if image.get_format() == format:
		return true
	if _pbr_images[0].is_compressed():
		if not image.is_compressed():
			var comp := _compress_pbr_image(image)
			if comp != null:
				_pbr_images[i] = comp
				image = comp
		return image.get_format() == format
	if image.is_compressed() or image.get_format() != format:
		var copy := image.duplicate() as Image
		if copy == null or copy.is_empty():
			return false
		if copy.is_compressed():
			copy.decompress()
		copy.convert(format)
		_pbr_images[i] = copy
		return copy.get_format() == format
	return true


static func _plain_pbr_all() -> void:
	for i in _pbr_images.size():
		var image := _pbr_images[i].duplicate() as Image
		if image == null or image.is_empty():
			continue
		if image.is_compressed():
			image.decompress()
		image.convert(Image.FORMAT_RGBA8)
		_pbr_images[i] = image
	_pbr_room = 0


static func _take_pbr_array(array: Texture2DArray, room: int, n: int) -> void:
	_pbr_array = array
	_pbr_room = room
	_pbr_uploaded = n


## Every picture loaded and room for more (copies of the first, never sampled): a new array's layers.
static func _layers_with_room() -> Array[Image]:
	var step := ARRAY_STEP if _images[0].is_compressed() else ARRAY_STEP_PLAIN
	var room := _images.size()
	if not rebuild_layers:
		room = ARRAY_ROOM if _images[0].is_compressed() else _images.size() + step
		while room < _images.size():
			room += step
		room = mini(room, MAX_LAYERS)
	var layers: Array[Image] = _images.duplicate()
	while layers.size() < room:
		layers.append(_images[0])
	return layers


## A new array in use: `room` layers, the first `n` of _images.
static func _take_array(array: Texture2DArray, room: int, n: int) -> void:
	if _array != array:
		arrays_made += 1
	_array = array
	_room = room
	_uploaded = n
	if arrays_made == 1 and _array == array and not OS.has_feature("editor") and not _images[0].is_compressed():
		print("Terrain textures: the ground's pictures are kept uncompressed (this build has no texture compressor): "
			+ "about 11 MB of video memory a kind of ground")


## Layer `i` in the first one's format, which every layer of the array shares. False if it can't be.
static func _fit(i: int) -> bool:
	var image: Image = _images[i]
	var format := _images[0].get_format()
	if image.get_format() == format:
		return true
	if _images[0].is_compressed():
		if not image.is_compressed():
			var comp := _compress_layer_image(image)
			if comp != null:
				_images[i] = comp
				image = comp
		return image.get_format() == format
	if image.is_compressed() or image.get_format() != format:
		var copy := image.duplicate() as Image
		if copy == null or copy.is_empty():
			return false
		if copy.is_compressed():
			copy.decompress()
		copy.convert(format)
		_images[i] = copy
		return copy.get_format() == format
	return true


## Every layer uncompressed (the pictures read before one that wouldn't compress were), in a new
## array at the next commit.
static func _plain_all() -> void:
	push_warning("Terrain textures: a ground picture couldn't be compressed; all are kept uncompressed")
	_compress = 0
	for i in _images.size():
		var image := _images[i].duplicate() as Image
		if image == null or image.is_empty():
			continue
		if image.is_compressed():
			image.decompress()
		image.convert(Image.FORMAT_RGBA8)
		_images[i] = image
	_room = 0


## Whether any of Factorio's tile pictures are in use (the shore is built differently then).
static func active() -> bool:
	return _array != null


## Fraction of a layer per slot, for UVs.
static func slot_uv() -> Vector2:
	return Vector2(1.0 / COLS, 1.0 / ROWS)


# --- reading Factorio's definitions -------------------------------------------------------------

static func _read_defs() -> void:
	if _defs_read:
		return
	_defs_read = true
	var data := ItemIcons.factorio_data_dir()
	if data != "":
		var info := data.path_join("base/info.json")
		var fi := FileAccess.open(info, FileAccess.READ)
		var info_sz := fi.get_length() if fi != null else 0
		if fi != null:
			fi.close()
		_data_stamp = "%s|%d|%d" % [info, info_sz, FileAccess.get_modified_time(info)]
	var files: Array[String] = [data.path_join("base/prototypes/tile/tiles.lua")]
	var sa := data.path_join("space-age/prototypes/tile")
	if DirAccess.dir_exists_absolute(sa):
		for f in DirAccess.get_files_at(sa):
			if f.ends_with(".lua"):
				files.append(sa.path_join(f))
	var re := RegEx.create_from_string("(?m)^\\s*name\\s*=\\s*\"([^\"]+)\"")
	# `gleba_tile_offset = 32` at the top of a file, used as `layer = gleba_tile_offset + 8`.
	var const_re := RegEx.create_from_string("(?m)^\\s*(?:local\\s+)?([A-Za-z_]\\w*)\\s*=\\s*(-?\\d+)\\s*$")
	var layer_re := RegEx.create_from_string("\\blayer\\s*=\\s*([\\w\\s+\\-]+?)\\s*(?:,|\\n)")
	# `local x = table.deepcopy(data.raw.tile["water"])`, then `x.name = "ammoniacal-ocean"`.
	var copy_re := RegEx.create_from_string("local\\s+(\\w+)\\s*=\\s*table\\.deepcopy\\(\\s*data\\.raw\\.tile\\[\"([^\"]+)\"\\]\\s*\\)")
	# A tile-effect names its shader right after its name; its block may run on into script that
	# mentions variants.
	var effect_re := RegEx.create_from_string("^\\s*name\\s*=\\s*\"[^\"]+\"\\s*,\\s*shader\\s*=")
	var copies: Array = []
	var frozen: Array[String] = []
	for path in files:
		var text := FileAccess.get_file_as_string(path)
		var consts := {}
		for m in const_re.search_all(text):
			consts[m.get_string(1)] = int(m.get_string(2))
		var found := re.search_all(text)
		for i in found.size():
			var end := found[i + 1].get_start() if i + 1 < found.size() else text.length()
			var block := text.substr(found[i].get_start(), end - found[i].get_start())
			var tile_name := found[i].get_string(1)
			if effect_re.search(block) != null:
				if not _effects.has(tile_name) and "image_textures" in block:
					_effects[tile_name] = block
			elif not _defs.has(tile_name) and "variants" in block:
				_defs[tile_name] = block
				var lm := layer_re.search(block)
				if lm != null:
					_layer_of[tile_name] = _sum(lm.get_string(1), consts)
				for mask in WATER_MASKS:
					if mask in block:
						_water[tile_name] = true
		for m in copy_re.search_all(text):
			var v := m.get_string(1)
			var nm := RegEx.create_from_string("\\b%s\\.name\\s*=\\s*\"([^\"]+)\"" % v).search(text)
			if nm != null:
				var ec := RegEx.create_from_string("\\b%s\\.map_color\\s*=\\s*\\{([^}]*)\\}" % v).search(text)
				var liquid := RegEx.create_from_string("\\b%s\\.effect_color\\s*=\\s*\\{([^}]*)\\}" % v).search(text)
				if liquid != null:
					_liquid_of[nm.get_string(1)] = _rgba(liquid.get_string(1))
				copies.append([nm.get_string(1), m.get_string(2), ec.get_string(1) if ec != null else ""])
		# Aquilo's floors are made by `frozen_concrete("concrete", ...)`: the floor one layer up,
		# with its frozen picture (8 material variants).
		for m in RegEx.create_from_string("(?m)^frozen_concrete\\(\\s*\"([^\"]+)\"").search_all(text):
			var floor_name := m.get_string(1)
			frozen.append(floor_name)
		_read_painted(text)
		for m in _bank_re().search_all(text):
			_bank_sheet_of[m.get_string(1)] = [m.get_string(2), m.get_string(3).ends_with("_short")]
	for floor_name: String in frozen:
		var base: String = _defs.get(floor_name, "")
		var frozen_name := "frozen-" + floor_name
		if base == "" or _defs.has(frozen_name):
			continue
		_defs[frozen_name] = 'name = "%s", layer_group = "%s", variants = material_background("__space-age__/graphics/terrain/aquilo/%s.png", 8), transition_merges_with_tile = "%s"' % [
			frozen_name, _str(base, "layer_group", "ground-artificial"), frozen_name, floor_name]
		_layer_of[frozen_name] = int(_layer_of.get(floor_name, 0)) + 1
	# A copy draws with its original's pictures. Factorio's water shader colours it by its own
	# effect colour; the map colour says how that looks, so the picture is shifted by the ratio of
	# the two map colours (the ammoniacal ocean is a dark indigo copy of water).
	for c in copies:
		var src: String = c[1]
		if _defs.has(c[0]) or not _defs.has(src):
			continue
		_defs[c[0]] = _defs[src]
		_layer_of[c[0]] = _layer_of.get(src, 0)
		if _water.has(src):
			_water[c[0]] = true
		var own := _rgb(c[2])
		var theirs := RegEx.create_from_string("\\bmap_color\\s*=\\s*\\{([^}]*)\\}").search(_defs[src])
		var base := _rgb(theirs.get_string(1)) if theirs != null else Color.BLACK
		if own != Color.BLACK and base.r > 0.0 and base.g > 0.0 and base.b > 0.0:
			_tint_of[c[0]] = Color(minf(own.r / base.r, 4.0), minf(own.g / base.g, 4.0), minf(own.b / base.b, 4.0))


## Coloured refined concrete: tiles.lua makes one tile per entry of its `colors` table in a loop, a copy of
## refined-concrete with `tint = color.chat_color` and its layer + 10 + the entry's place (no `name = "..."` of
## their own, so the search above misses them).
static func _read_painted(text: String) -> void:
	var from := RegEx.create_from_string("local\\s+(\\w+)\\s*=\\s*data\\.raw\\.tile\\[\"([^\"]+)\"\\]").search(text)
	var tint := RegEx.create_from_string("(?m)^\\s*new\\.tint\\s*=\\s*color\\.(\\w+)").search(text)
	if from == null or tint == null or not _defs.has(from.get_string(2)):
		return
	var source := from.get_string(2)
	var more := RegEx.create_from_string("new\\.layer\\s*=\\s*\\w+\\.layer\\s*\\+\\s*(\\d+)\\s*\\+\\s*k").search(text)
	var above := int(more.get_string(1)) if more != null else 10
	var k := 0
	for m in RegEx.create_from_string("(?m)^\\s*\\{\\s*name\\s*=\\s*\"([^\"]+)\"\\s*,(.*)$").search_all(text.substr(0, tint.get_start())):
		var colour := _rgb(_str_table(m.get_string(2), tint.get_string(1)))
		if colour == Color.BLACK:
			continue
		k += 1
		var name := m.get_string(1) + "-" + source
		if _defs.has(name):
			continue
		_defs[name] = _defs[source]
		_layer_of[name] = int(_layer_of.get(source, 0)) + above + k
		_tint_of[name] = colour
		_painted[name] = source


## `32 + 8`, `gleba_tile_offset+8`: names from the file's constants.
static func _sum(expr: String, consts: Dictionary) -> int:
	var total := 0
	var sign := 1
	for part in expr.replace("+", " + ").replace("-", " - ").split(" ", false):
		if part == "+":
			sign = 1
		elif part == "-":
			sign = -1
		else:
			total += sign * (int(part) if part.is_valid_int() else int(consts.get(part, 0)))
			sign = 1
	return total


## The inside of `key = { ... }` in a block, "" if it has none.
static func _str_table(block: String, key: String) -> String:
	var m := RegEx.create_from_string("\\b%s\\s*=\\s*\\{([^}]*)\\}" % key).search(block)
	return m.get_string(1) if m != null else ""


## "{21, 147, 167}" or "{r = 46, g = 45, b = 51}" as a Color (0-255 or 0-1, as Factorio reads
## them), black if it isn't one.
static func _rgb(body: String) -> Color:
	var n: Array[float] = []
	for part in body.split(","):
		var v := part.get_slice("=", part.get_slice_count("=") - 1).strip_edges()
		if v.is_valid_float():
			n.append(float(v))
	if n.size() < 3:
		return Color.BLACK
	var k := 255.0 if n[0] > 1.0 or n[1] > 1.0 or n[2] > 1.0 else 1.0
	return Color(n[0] / k, n[1] / k, n[2] / k)


## An effect_color as Factorio's water shader takes it: _rgb with its alpha, and with the sums tiles.lua writes
## (`{ 31 * 0.25, 114 * 0.25, 133 * 0.25, 255 * 0.125 }`). Fully clear if it isn't a colour.
static func _rgba(body: String) -> Color:
	var n: Array[float] = []
	for part in body.split(",", false):
		var product := 1.0
		var said := false
		for factor in part.get_slice("=", part.get_slice_count("=") - 1).split("*", false):
			if factor.strip_edges().is_valid_float():
				product *= float(factor.strip_edges())
				said = true
			elif factor.strip_edges() != "":
				return Color(0, 0, 0, 0)
		if said:
			n.append(product)
	if n.size() < 3:
		return Color(0, 0, 0, 0)
	var whole := n[0] > 1.0 or n[1] > 1.0 or n[2] > 1.0 or (n.size() > 3 and n[3] > 1.0)
	var k := 255.0 if whole else 1.0
	return Color(n[0] / k, n[1] / k, n[2] / k, n[3] / k if n.size() > 3 else 1.0)


## The effect_color of a tile the game's own files define, clear for none: the bridge's list knows it as the mods left it.
static func _liquid(tile_name: String, block: String) -> Color:
	var out: Color = _liquid_of.get(tile_name, _rgba(_str_table(block, "effect_color")))
	var listed: Variant = ModGraphics.tiles.get(tile_name)
	if listed is Dictionary:
		var now := _rec_colour((listed as Dictionary).get("liq"))
		# (Not for a rounding: the pictures' cache goes by the colour.)
		if now.a > 0.0 and absf(now.r - out.r) + absf(now.g - out.g) + absf(now.b - out.b) + absf(now.a - out.a) > 0.004:
			return now
	return out


## The first number in "0.3, 0.3".
static func _first(body: String, default: float) -> float:
	var v := body.get_slice(",", 0).strip_edges()
	return float(v) if v.is_valid_float() else default


## [picture, whether it is a beach's] of a ground's edge at water, by the transitions its block names or those of the tile
## whose edges it shares (hazard concrete's: concrete); ["", false] for none.
static func _bank_sheet(block: String) -> Array:
	for i in 2:
		var named := RegEx.create_from_string("\\btransitions\\s*=\\s*(\\w+)").search(block)
		if named != null and _bank_sheet_of.has(named.get_string(1)):
			return _bank_sheet_of[named.get_string(1)]
		block = str(_defs.get(_str(block, "transition_merges_with_tile", ""), ""))
	return ["", false]


## Plain water over a finished layer, as Factorio's shader does it (WATER_SHADE).
static func _water_over(layer: Image, liquid: Color) -> void:
	if liquid.a <= 0.001:
		return
	var all := Rect2i(Vector2i.ZERO, layer.get_size())
	# Straight colour: effect_color has its alpha multiplied in.
	var k := WATER_SHADE / liquid.a
	var over := Color(minf(liquid.r * k, 1.0), minf(liquid.g * k, 1.0), minf(liquid.b * k, 1.0), minf(liquid.a, 1.0))
	if over.a >= 0.999:
		layer.fill(over)
		return
	var film := Image.create_empty(layer.get_width(), layer.get_height(), false, layer.get_format())
	film.fill(over)
	layer.blend_rect(film, all, Vector2i.ZERO)


## `local grass_transitions = { { to_tiles = water_tile_type_names, ... spritesheet = "..."`: a ground's edge at water.
static func _bank_re() -> RegEx:
	return RegEx.create_from_string("(?s)local\\s+(\\w+)\\s*=\\s*\\{\\s*\\{\\s*to_tiles\\s*=\\s*water_tile_type_names\\b.*?spritesheet\\s*=\\s*\"([^\"]+)\"(?:\\s*,\\s*layout\\s*=\\s*([\\w.]+))?")


## The colour of a bank facing south, from its transition's picture: the average of what is solid in the first row of
## sides (tile-graphics.lua: side_y 1152, two tiles of 64 px high, the land above). Clear when it can't be read. On a worker.
static func _bank_colour(sheet_path: String) -> Color:
	if sheet_path == "":
		return Color(0, 0, 0, 0)
	_bank_mutex.lock()
	var known: Variant = _bank_colours.get(sheet_path)
	_bank_mutex.unlock()
	if known is Color:
		return known
	var out := Color(0, 0, 0, 0)
	var sheet := ModFiles.load_image(sheet_path)
	if sheet != null and sheet.get_width() >= 1024 and sheet.get_height() >= 1280:
		var row := sheet.get_region(Rect2i(0, 1152, 1024, 128))
		row.convert(Image.FORMAT_RGBA8)
		row.premultiply_alpha()
		row.convert(Image.FORMAT_RGBAF)
		# Seven halvings: 1024 x 128 to 8 x 1. (Never "until 1 x 1": without mipmaps Image.shrink_x2 refuses to go on
		# once a side is 1, as half of that is 0.)
		for i in 7:
			row.shrink_x2()
		var sum := Color(0, 0, 0, 0)
		for x in row.get_width():
			sum += row.get_pixel(x, 0) / float(row.get_width())
		if sum.a > 0.01:
			out = Color(sum.r / sum.a, sum.g / sum.a, sum.b / sum.a, 1.0)
	_bank_mutex.lock()
	_bank_colours[sheet_path] = out
	_bank_mutex.unlock()
	return out


static func _num(block: String, key: String, default: float) -> float:
	var m := RegEx.create_from_string("\\b%s\\s*=\\s*(-?[\\d.]+)" % key).search(block)
	return float(m.get_string(1)) if m != null else default


static func _str(block: String, key: String, default: String) -> String:
	var m := RegEx.create_from_string("\\b%s\\s*=\\s*\"([^\"]+)\"" % key).search(block)
	return m.get_string(1) if m != null else default


static func _sheet(lua_path: String, tint := Color.WHITE) -> Image:
	var image := ModFiles.load_image(lua_path)
	if image == null:
		return null
	image.convert(Image.FORMAT_RGBA8)
	if tint != Color.WHITE:
		# Copies of water (small sheets) and coloured refined concrete (on a worker either way).
		_tex_gen().call(&"tint_image_rgb", image, tint)
	return image


## Whether a sheet is laid out as a tile_variations_template (1x1, 2x2 and 4x4 rows).
static func _is_template_sheet(sheet: Image) -> bool:
	return sheet.get_height() == TEMPLATE_Y[4] + 4 * PX and sheet.get_width() >= 16 * PX


## The source grid is independent of how many variations fit in a terrain layer.
## Fulgora arranges its 16 variants in four or eight columns. Helper calls use a single row.
static func _material_grid(block: String, count: int) -> Vector2i:
	var props := _str_table(block, "material_background")
	var columns := clampi(int(_num(props, "line_length", count)), 1, count)
	return Vector2i(columns, (count + columns - 1) / columns)


## One layer in the slot layout from the tile's definition, or null if it can't be read.
static func _build_layer(g: TileGfx, block: String) -> Image:
	var layer := Image.create_empty(COLS * PX, ROWS * PX, false, Image.FORMAT_RGBA8)
	var any := false
	var mat := RegEx.create_from_string("material_background\\s*(?:\\(\\s*\"([^\"]+)\"\\s*,\\s*(\\d+)|=\\s*\\{[^}]*?picture\\s*=\\s*\"([^\"]+)\"[^}]*?count\\s*=\\s*(\\d+))").search(block)
	var template := RegEx.create_from_string("\\w*template\\w*\\(\\s*\"([^\"]+)\"").search(block)
	var main := RegEx.create_from_string("main\\s*=\\s*\\{").search(block)
	var effect := _effect_picture(block)
	var effect_name := _str(block, "effect", "")
	if effect != null and _effect_into(g, layer, effect, _rgb(_str_table(block, "map_color")), effect_name):
		return _finish_layer(layer)
	if mat != null:
		var sheet := _sheet(mat.get_string(1) if mat.get_string(1) != "" else mat.get_string(3), g.tint)
		var count := int(mat.get_string(2) if mat.get_string(2) != "" else mat.get_string(4))
		if sheet == null or count <= 0:
			return null
		var grid := _material_grid(block, count)
		var w := sheet.get_width() / grid.x / PX
		var h := sheet.get_height() / grid.y / PX
		if w <= 0 or h <= 0 or w > COLS or h > ROWS:
			return null
		var per_row := COLS / w
		count = mini(count, per_row * (ROWS / h))
		var size := Vector2i(w, h) * PX
		for v in count:
			var src := Vector2i(v % grid.x, v / grid.x) * size
			layer.blit_rect(sheet, Rect2i(src, size), Vector2i(v % per_row, v / per_row) * size)
		g.material = Vector2i(w, h)
		g.material_count = count
		any = true
	var template_sheet: Image = null
	if mat == null and template != null:
		template_sheet = _sheet(template.get_string(1), g.tint)
		if template_sheet == null:
			return null
	elif mat == null and main != null:
		# Gleba's wetlands name one 1x1 picture of a whole template sheet (Factorio draws them
		# through the water shader's own texture): read all of its variants, or every tile of
		# the swamp shows the same square.
		var only := RegEx.create_from_string("\\{\\s*picture\\s*=\\s*\"([^\"]+)\"([^{}]*)\\}").search_all(block.substr(main.get_start()))
		if only.size() == 1 and int(_num(only[0].get_string(2), "count", 1)) == 1:
			var sheet := _sheet(only[0].get_string(1), g.tint)
			if sheet != null and _is_template_sheet(sheet):
				template_sheet = sheet
	if template_sheet != null:
		var sheet := template_sheet
		var max_size := int(_num(block, "max_size", 4))
		for s in [4, 2, 1]:
			if s > max_size:
				continue
			var opts := _size_options(block, s)
			var weights: PackedFloat32Array = opts[1]
			var count := weights.size() if not weights.is_empty() else 16
			var y: int = TEMPLATE_Y[s]
			count = mini(count, mini(16, sheet.get_width() / (s * PX)))
			if y + s * PX > sheet.get_height() or count <= 0:
				continue
			var rects := PackedInt32Array()
			for v in count:
				var dst := _slot_px(s, v)
				rects.append_array([v * s * PX, y, s * PX, s * PX, dst.x, dst.y])
			_tex_gen().call(&"blit_slots", layer, sheet, rects)
			g.sizes.append([s, opts[0], _cumulative(weights, count), count])
			any = true
	elif mat == null and main != null:
		var entries := RegEx.create_from_string("\\{\\s*picture\\s*=\\s*\"([^\"]+)\"([^{}]*)\\}").search_all(block.substr(main.get_start()))
		var by_size := {}
		for e in entries:
			var s := int(_num(e.get_string(2), "size", 1))
			if s in [1, 2, 4] and not by_size.has(s):
				by_size[s] = e
		for s in [4, 2, 1]:
			if not by_size.has(s):
				continue
			var e: RegExMatch = by_size[s]
			# The lab tiles use Factorio's default 32 px per tile (scale 1).
			var props := e.get_string(2)
			var scale := _num(props, "scale", 1.0)
			var sheet := _scaled(_sheet(e.get_string(1), g.tint), scale)
			if sheet == null:
				continue
			var count := mini(16, int(_num(props, "count", 1)))
			var x0 := roundi(_num(props, "x", 0) * 2.0 * scale)
			var y0 := roundi(_num(props, "y", 0) * 2.0 * scale)
			var line := int(_num(props, "line_length", count))
			var placed := 0
			for v in count:
				var src := Vector2i(x0 + (v % maxi(line, 1)) * s * PX, y0 + (v / maxi(line, 1)) * s * PX)
				if src.x + s * PX > sheet.get_width() or src.y + s * PX > sheet.get_height():
					break
				layer.blit_rect(sheet, Rect2i(src, Vector2i(s, s) * PX), _slot_px(s, v))
				placed += 1
			if placed > 0:
				g.sizes.append([s, _num(props, "probability", 1.0), _cumulative(PackedFloat32Array(), placed), placed])
				any = true
	if not any:
		return null
	_fill_empty_slots(layer)
	if g.water and effect_name != "" and not _effects.has(effect_name):
		_water_over(layer, g.liquid)
	return _finish_layer(layer)


## Gleba's wetlands and Aquilo's brash ice: Factorio draws them with its water shader from one
## seamless picture (2048 x 1024: 32 x 16 tiles, the whole layer). False if it doesn't fit.
## In the colour of g.liquid, less of the picture showing through the higher g.dark is; `effect_name` picks the measured
## shade. A clear g.liquid: as before, by the map colour.
static func _effect_into(g: TileGfx, layer: Image, effect: Image, map_color: Color, effect_name := "") -> bool:
	var w := mini(effect.get_width() / PX, COLS)
	var h := mini(effect.get_height() / PX, ROWS)
	if w <= 0 or h <= 0:
		return false
	# Several tiles share a picture and the shader sets each one's shade (light and dark dead
	# skin, the deep lake): their map colours say how light, so the picture is scaled to that
	# (Factorio's ground draws about MAP_TO_GROUND times its map colour).
	var target := _luma(map_color) * MAP_TO_GROUND
	var own := _mean_luma(effect)
	if g.liquid.a > 0.0 and _tex_gen().has_method(&"swamp_layer"):
		var shade: Vector3 = SWAMP_SHADE.get(effect_name, SWAMP_SHADE_OTHER)
		var lo := 0.4 + 0.4 * clampf(g.dark, 0.0, 1.0)
		_tex_gen().call(&"swamp_layer", effect, Color(g.liquid.r * shade.x, g.liquid.g * shade.y, g.liquid.b * shade.z), lo, lo + 0.45)
	elif target > 0.0 and own > 0.0:
		effect.adjust_bcs(clampf(target / own, 0.3, 1.5), 1.0, 1.0)
	layer.blit_rect(effect, Rect2i(0, 0, w * PX, h * PX), Vector2i.ZERO)
	g.material = Vector2i(w, h)
	g.material_count = 1
	g.reflect = MURKY_REFLECT
	# No _fill_empty_slots: the picture fills the layer, and its alpha (a mask for Factorio's
	# shader, often under a half) would pass for empty slots.
	return true


## The picture of the tile's effect, when that is a "wetland-water" water shader with one.
static func _effect_picture(block: String) -> Image:
	var effect_name := _str(block, "effect", "")
	var effect: String = _effects.get(effect_name, "")
	if effect == "" or not "wetland-water" in effect:
		return null
	var m := RegEx.create_from_string("image_textures\\s*=\\s*\\{\\s*\\{\\s*filename\\s*=\\s*\"([^\"]+)\"").search(effect)
	return _sheet(m.get_string(1)) if m != null else null


static func _luma(c: Color) -> float:
	return 0.299 * c.r + 0.587 * c.g + 0.114 * c.b


## Average brightness of a picture, from a 64 x 64 grid of its pixels.
static func _mean_luma(image: Image) -> float:
	return float(_tex_gen().call(&"mean_luma", image))


static func _compress_layer_image(layer: Image) -> Image:
	if layer == null or layer.is_empty():
		return null
	if _use_native_bc():
		var comp_obj := _native_compressor_instance()
		if comp_obj != null:
			var compressed: Image = comp_obj.call(&"compress_image", layer, false, true) as Image
			if compressed != null and not compressed.is_empty():
				return compressed
	if OS.has_feature("editor"):
		# On the CPU (project.godot: rendering/textures/vram_compression/compress_with_gpu=false).
		# Godot 4.7.2's GPU compressor (Betsy) runs as a pool task that, while it waits, can run
		# this very task on its own thread, which then waits for Betsy for ever: the client froze
		# loading or quitting, no CPU used (on 4 threads all of Zenith's tasks share one slot).
		var copy := layer.duplicate() as Image
		if copy != null and not copy.is_empty():
			if not copy.has_mipmaps():
				copy.generate_mipmaps()
			if copy.compress(Image.COMPRESS_S3TC, Image.COMPRESS_SOURCE_SRGB) == OK:
				return copy
	return null


static func _finish_layer(layer: Image) -> Image:
	layer.convert(Image.FORMAT_RGB8)  # opaque: the sheets' alpha isn't drawn
	if _compress != 0:
		var compressed := _compress_layer_image(layer)
		if compressed != null:
			return compressed
		_compress = 0
	layer.convert(Image.FORMAT_RGBA8)  # uncompressed, as the GPU holds it (see _compress)
	if not layer.has_mipmaps():
		layer.generate_mipmaps()
	return layer


## Unused slots get copies of used ones, so filtering and mipmaps at the edges of the variants
## pull in more of the same ground rather than black.
static func _fill_empty_slots(layer: Image) -> void:
	_tex_gen().call(&"fill_empty_slots", layer, COLS, ROWS, PX)


static func _slot_px(s: int, v: int) -> Vector2i:
	match s:
		4:
			return Vector2i((v % 8) * 4, ROW_4 + (v / 8) * 4) * PX
		2:
			return Vector2i(v * 2, ROW_2) * PX
	return Vector2i(v, ROW_1) * PX


## [probability, weights] of one size in a tile_variations_template's options: `[2] = {
## probability = 0.91, weights = {...} }`. Size 1 always fits; bigger sizes default to never.
static func _size_options(block: String, s: int) -> Array:
	var m := RegEx.create_from_string("\\[%d\\]\\s*=\\s*\\{([^{}]*(?:\\{[^{}]*\\})?[^{}]*)\\}" % s).search(block)
	if m == null:
		return [1.0 if s == 1 else 0.0, PackedFloat32Array()]
	var body := m.get_string(1)
	var weights := PackedFloat32Array()
	var w := RegEx.create_from_string("weights\\s*=\\s*\\{([^}]*)\\}").search(body)
	if w != null:
		for part in w.get_string(1).split(","):
			if part.strip_edges() != "":
				weights.append(float(part.strip_edges()))
	return [_num(body, "probability", 1.0), weights]


static func _cumulative(weights: PackedFloat32Array, count: int) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	var total := 0.0
	for i in count:
		total += weights[i] if i < weights.size() else 1.0
		out.append(total)
	return out


## Sorted list of every tile name known from Factorio's definitions and active mods' graphics list.
static func known_tile_names() -> Array:
	if ItemIcons.factorio_data_dir() != "":
		_read_defs()
	var seen := {}
	for k in _defs:
		seen[str(k)] = true
	for k in ModGraphics.tiles:
		seen[str(k)] = true
	var out := seen.keys()
	out.sort()
	return out


## Whether Factorio's definitions or the active mods' graphics list defines `tile_name`.
static func has_tile_def(tile_name: String) -> bool:
	if ItemIcons.factorio_data_dir() != "":
		_read_defs()
		if _defs.has(tile_name):
			return true
	return ModGraphics.tiles.has(tile_name)


## Swatch preview (up to 128 x 128, FORMAT_RGBA8) of Factorio's or a mod's own tile picture
## (ignoring --plain-terrain so Model packs can preview it), or null without an install/mod.
static func preview_image(tile_name: String) -> Image:
	if ItemIcons.factorio_data_dir() != "":
		_read_defs()
	var mod_rec := _mod_tile_record(tile_name)
	if not mod_rec.is_empty():
		var mod_img := _preview_from_record(mod_rec)
		if mod_img != null:
			return mod_img
	if ItemIcons.factorio_data_dir() == "":
		return null
	var block := str(_defs.get(tile_name, ""))
	if block == "":
		return null
	return _preview_from_block(block, _tint_of.get(tile_name, Color.WHITE))


## Swatch preview (up to 128 x 128, FORMAT_RGBA8) from a model pack's tile file list, spec, and optional PBR maps.
static func pack_preview_image(files: Array, spec := {}, maps := {}) -> Image:
	var show_files := files
	if show_files.is_empty() and not maps.is_empty():
		for kind: String in ["normal", "height", "roughness"]:
			var mf: Variant = maps.get(kind)
			if mf is Array and not (mf as Array).is_empty():
				show_files = mf as Array
				break
	if show_files.is_empty():
		return null
	var img := _load_pack_image(str(show_files[0]))
	if img == null or img.is_empty():
		return null
	if show_files.size() == 1 and _is_template_sheet(img) and not spec.has("size") and not spec.has("count"):
		if img.get_height() >= TEMPLATE_Y[2] + 2 * PX and img.get_width() >= 2 * PX:
			img = img.get_region(Rect2i(0, TEMPLATE_Y[2], 2 * PX, 2 * PX))
		else:
			img = img.get_region(Rect2i(0, 0, mini(PX, img.get_width()), mini(PX, img.get_height())))
	elif show_files.size() == 1 and int(spec.get("count", 1)) > 1:
		var cnt := int(spec["count"])
		var sw := img.get_width() / cnt
		if sw > 0:
			img = img.get_region(Rect2i(0, 0, sw, img.get_height()))
	elif img.get_width() != img.get_height():
		var side := mini(img.get_width(), img.get_height())
		img = img.get_region(Rect2i((img.get_width() - side) / 2, (img.get_height() - side) / 2, side, side))
	return _fit_preview_swatch(img)


static func _preview_from_record(rec: Dictionary) -> Image:
	if rec.get("fx") is String:
		var effect := _sheet(str(rec.fx))
		if effect != null:
			var r := Rect2i(0, 0, mini(128, effect.get_width()), mini(128, effect.get_height()))
			return _fit_preview_swatch(effect.get_region(r))
	if rec.get("mat") is Array and (rec.mat as Array).size() >= 2:
		var m: Array = rec.mat
		var sheet := _scaled(_sheet(str(m[0])), float(m[2]) if m.size() > 2 else 0.5)
		var count := maxi(1, int(m[1]))
		if sheet != null:
			var w := maxi(1, sheet.get_width() / count)
			return _fit_preview_swatch(sheet.get_region(Rect2i(0, 0, mini(w, sheet.get_width()), sheet.get_height())))
	if rec.get("main") is Array:
		for e in rec.main:
			if e is Array and (e as Array).size() >= 6:
				var scale := float(e[8]) if (e as Array).size() > 8 else 1.0
				var sheet := _scaled(_sheet(str(e[0])), scale)
				if sheet == null:
					continue
				var sz := clampi(int(e[2]), 1, 4)
				var k := 2.0 * scale
				var x0 := clampi(roundi(float(e[3]) * k), 0, maxi(0, sheet.get_width() - 1))
				var y0 := clampi(roundi(float(e[4]) * k), 0, maxi(0, sheet.get_height() - 1))
				var sw := mini(sz * PX, sheet.get_width() - x0)
				var sh := mini(sz * PX, sheet.get_height() - y0)
				if sw > 0 and sh > 0:
					return _fit_preview_swatch(sheet.get_region(Rect2i(x0, y0, sw, sh)))
	return null


static func _preview_from_block(block: String, tint: Color) -> Image:
	var effect := _effect_picture(block)
	if effect != null:
		return _fit_preview_swatch(effect.get_region(Rect2i(0, 0, mini(128, effect.get_width()), mini(128, effect.get_height()))))
	var mat := RegEx.create_from_string("material_background\\s*(?:\\(\\s*\"([^\"]+)\"\\s*,\\s*(\\d+)|=\\s*\\{[^}]*?picture\\s*=\\s*\"([^\"]+)\"[^}]*?count\\s*=\\s*(\\d+))").search(block)
	if mat != null:
		var sheet := _sheet(mat.get_string(1) if mat.get_string(1) != "" else mat.get_string(3), tint)
		var count := maxi(1, int(mat.get_string(2) if mat.get_string(2) != "" else mat.get_string(4)))
		if sheet != null:
			var size := sheet.get_size() / _material_grid(block, count)
			return _fit_preview_swatch(sheet.get_region(Rect2i(Vector2i.ZERO, size.maxi(1))))
	var template := RegEx.create_from_string("\\w*template\\w*\\(\\s*\"([^\"]+)\"").search(block)
	var main := RegEx.create_from_string("main\\s*=\\s*\\{").search(block)
	var template_sheet: Image = null
	if template != null:
		template_sheet = _sheet(template.get_string(1), tint)
	elif main != null:
		var only := RegEx.create_from_string("\\{\\s*picture\\s*=\\s*\"([^\"]+)\"([^{}]*)\\}").search_all(block.substr(main.get_start()))
		if only.size() == 1 and int(_num(only[0].get_string(2), "count", 1)) == 1:
			var sheet := _sheet(only[0].get_string(1), tint)
			if sheet != null and _is_template_sheet(sheet):
				template_sheet = sheet
	if template_sheet != null:
		if template_sheet.get_height() >= TEMPLATE_Y[2] + 2 * PX and template_sheet.get_width() >= 2 * PX:
			return _fit_preview_swatch(template_sheet.get_region(Rect2i(0, TEMPLATE_Y[2], 2 * PX, 2 * PX)))
		return _fit_preview_swatch(template_sheet.get_region(Rect2i(0, 0, mini(PX, template_sheet.get_width()), mini(PX, template_sheet.get_height()))))
	if main != null:
		var entries := RegEx.create_from_string("\\{\\s*picture\\s*=\\s*\"([^\"]+)\"([^{}]*)\\}").search_all(block.substr(main.get_start()))
		for e in entries:
			var sheet := _sheet(e.get_string(1), tint)
			if sheet == null:
				continue
			var props := e.get_string(2)
			var s := clampi(int(_num(props, "size", 1)), 1, 4)
			var x0 := clampi(int(_num(props, "x", 0)), 0, maxi(0, sheet.get_width() - 1))
			var y0 := clampi(int(_num(props, "y", 0)), 0, maxi(0, sheet.get_height() - 1))
			var sw := mini(s * PX, sheet.get_width() - x0)
			var sh := mini(s * PX, sheet.get_height() - y0)
			if sw > 0 and sh > 0:
				return _fit_preview_swatch(sheet.get_region(Rect2i(x0, y0, sw, sh)))
	return null


static func _fit_preview_swatch(img: Image) -> Image:
	if img == null or img.is_empty():
		return null
	var out := img.duplicate() as Image
	if out.is_compressed():
		out.decompress()
	out.convert(Image.FORMAT_RGBA8)
	var w := out.get_width()
	var h := out.get_height()
	if w > 128 or h > 128:
		var scale := minf(128.0 / float(w), 128.0 / float(h))
		out.resize(maxi(1, roundi(w * scale)), maxi(1, roundi(h * scale)), Image.INTERPOLATE_LANCZOS)
	return out
