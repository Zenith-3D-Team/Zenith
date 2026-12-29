extends SceneTree
## Water's colours from Factorio's own data (effect_color and the effects' pictures), the banks' earth from the grounds'
## transition pictures, and coloured refined concrete: on a small made-up `data` folder written as the game's Lua files
## are, then on the player's install when there is one. --water-look=old keeps the pictures as they were.
##   godot --headless --audio-driver Dummy --path client --log-file <abs> -s res://tests/water_look_test.gd

const TestWatchdog := preload("res://tests/test_watchdog.gd")
const TestEnv := preload("res://tests/test_env.gd")
const TerrainTextures := preload("res://scripts/world/terrain_textures.gd")
const ItemIcons := preload("res://scripts/world/item_icons.gd")
const ModFiles := preload("res://scripts/world/mod_files.gd")
const ModGraphics := preload("res://scripts/world/mod_graphics.gd")
const JobPool := preload("res://scripts/world/job_pool.gd")
const Switches := preload("res://scripts/switches.gd")
const Visuals := preload("res://scripts/world/visuals.gd")
const Shore := preload("res://tests/shore_bank_test.gd")  # (its copy of the shaders' noise)

const TILES_LUA := """local grass_transitions =
{
  {
    to_tiles = water_tile_type_names,
    transition_group = 1,
    spritesheet = "__base__/graphics/bank.png",
    layout = tile_spritesheet_layout.transition_16_16_16_4_8
  },
  other
}
local sand_transitions =
{
  {
    to_tiles = water_tile_type_names,
    spritesheet = "__base__/graphics/bank.png",
    layout = tile_spritesheet_layout.transition_16_16_16_4_8_short,
  },
}
data:extend
{
  {
    name = "water",
    type = "tile",
    collision_mask = tile_collision_masks.water(),
    effect = "water",
    effect_color = { 21, 147, 167 },
    effect_color_secondary = { 49, 80, 14 },
    layer_group = "water",
    layer = 3,
    variants = { main = { { picture = "__base__/graphics/water.png", count = 8, scale = 0.5, size = 1 } } },
    map_color={51, 83, 95},
  },
  {
    name = "water-shallow",
    type = "tile",
    collision_mask = tile_collision_masks.shallow_water(),
    effect = "water",
    effect_color = { 31 * 0.25, 114 * 0.25, 133 * 0.25, 255 * 0.125 },
    layer_group = "water",
    layer = 6,
    variants = { main = { { picture = "__base__/graphics/shallow.png", count = 8, scale = 0.5, size = 1 } } },
    map_color={82, 98, 92},
  },
  {
    name = "wetland-test",
    type = "tile",
    collision_mask = tile_collision_masks.shallow_water(),
    effect = "wetland-green",
    effect_color = { 74, 67, 38 },
    layer_group = "water",
    layer = 7,
    variants = { main = { { picture = "__base__/graphics/shallow.png", count = 8, scale = 0.5, size = 1 } } },
    map_color={132, 119, 7},
  },
  {
    name = "grass-1",
    type = "tile",
    collision_mask = tile_collision_masks.ground(),
    layer = 26,
    variants = { main = { { picture = "__base__/graphics/shallow.png", count = 8, scale = 0.5, size = 1 } } },
    transitions = grass_transitions,
    map_color={55, 53, 11},
  },
  {
    name = "sand-1",
    type = "tile",
    collision_mask = tile_collision_masks.ground(),
    layer = 8,
    variants = { main = { { picture = "__base__/graphics/shallow.png", count = 8, scale = 0.5, size = 1 } } },
    transitions = sand_transitions,
    map_color={138, 103, 58},
  },
  {
    name = "test-hazard",
    type = "tile",
    collision_mask = tile_collision_masks.ground(),
    layer = 27,
    transition_merges_with_tile = "grass-1",
    variants = { main = { { picture = "__base__/graphics/shallow.png", count = 8, scale = 0.5, size = 1 } } },
    map_color={55, 53, 11},
  },
  {
    name = "refined-concrete",
    type = "tile",
    collision_mask = tile_collision_masks.ground(),
    layer = 17,
    layer_group = "ground-artificial",
    variants =
    {
      transition = { },
      material_background =
      {
        picture = "__base__/graphics/slab.png",
        count = 8,
        scale = 0.5
      }
    },
    map_color={49, 49, 41},
  },
}
data:extend({
  {
    type = "tile-effect",
    name = "wetland-green",
    shader = "water",
    water =
    {
      shader_variation = "wetland-water",
      image_textures =
      {
        {
          filename = "__base__/graphics/swamp.png"
        }
      },
      dark_threshold = { 0.1, 0.1 },
    }
  },
})
local colors =
{
  { name = "red"    , player_color = { r = 0.815, g = 0.024, b = 0.0  , a = 0.5 }, chat_color = {1.000, 0.266, 0.241} },
  { name = "green"  , player_color = { r = 0.093, g = 0.768, b = 0.172, a = 0.5 }, chat_color = {0.173, 0.824, 0.250} },
}
local concrete = data.raw.tile["refined-concrete"]
for k, color in pairs (colors) do
  local new = util.copy(concrete)
  new.name = color.name.."-"..new.name
  new.tint = color.chat_color
  new.layer = concrete.layer + 10 + k
end
local ocean = table.deepcopy(data.raw.tile["water"])
ocean.name = "ammoniacal-ocean"
ocean.effect_color = {23, 21, 49}
ocean.effect_color_secondary = { 15, 30, 65 }
ocean.map_color={15, 13, 25 }
"""

## The compressor players have; the editor these tests run in would use Godot's, which rounds a flat colour down.
const PLAYERS_BC := "--native-bc-compress=force"

var _fails := 0
var _checks := 0


func _check(ok: bool, what: String) -> void:
	_checks += 1
	if not ok:
		_fails += 1
		print("FAIL: ", what)


func _picture(size: Vector2i, colour: Color, name: String, dir: String) -> void:
	var im := Image.create_empty(size.x, size.y, false, Image.FORMAT_RGBA8)
	im.fill(colour)
	if name == "swamp":
		# A quarter of it stands out of the water, as slime does.
		im.fill(Color(colour, 0.2))
		im.fill_rect(Rect2i(0, 0, size.x / 2, size.y / 2), Color(0.25, 0.5, 0.2, 1.0))
	elif name == "bank":
		im.fill(Color(0, 0, 0, 0))
		im.fill_rect(Rect2i(0, 1152 + 40, size.x, 30), colour)
	im.save_png(dir.path_join(name + ".png"))


func _data() -> String:
	var data := OS.get_user_data_dir().path_join("factorio/data")
	DirAccess.make_dir_recursive_absolute(data.path_join("base/prototypes/tile"))
	DirAccess.make_dir_recursive_absolute(data.path_join("base/graphics"))
	FileAccess.open(data.path_join("base/info.json"), FileAccess.WRITE).store_string('{"name": "base", "version": "2.1.0"}')
	FileAccess.open(data.path_join("base/prototypes/tile/tiles.lua"), FileAccess.WRITE).store_string(TILES_LUA)
	var pictures := data.path_join("base/graphics")
	_picture(Vector2i(512, 64), Color8(22, 89, 105), "water", pictures)
	_picture(Vector2i(512, 64), Color8(72, 98, 91), "shallow", pictures)
	_picture(Vector2i(4096, 512), Color8(130, 130, 130), "slab", pictures)
	_picture(Vector2i(2048, 1024), Color8(60, 90, 45), "swamp", pictures)
	_picture(Vector2i(1088, 1280), Color8(29, 18, 7), "bank", pictures)
	return data


func _use(data: String) -> void:
	TerrainTextures.finish_all()
	TerrainTextures._reload_all()
	for table: Dictionary in [TerrainTextures._defs, TerrainTextures._water, TerrainTextures._layer_of, TerrainTextures._tint_of,
			TerrainTextures._effects, TerrainTextures._liquid_of, TerrainTextures._painted, TerrainTextures._bank_sheet_of]:
		table.clear()
	TerrainTextures._defs_read = false
	ItemIcons.data_dir = data
	ItemIcons._searched = true
	ModFiles._scan_locked()


## The average of a tile's layer (0-255) after it was read as the game does.
func _mean(tile: String) -> Vector3:
	var g := TerrainTextures.peek(tile)
	if g == null or g.layer < 0:
		return Vector3(-1, -1, -1)
	var im := TerrainTextures._images[g.layer].duplicate() as Image
	if im.is_compressed():
		im.decompress()
	im.clear_mipmaps()
	im.convert(Image.FORMAT_RGBAF)
	# 2048 x 1024 to 32 x 16. (Not "until 1 x 1": a side of 1 is as far as Image.shrink_x2 goes.)
	for i in 6:
		im.shrink_x2()
	var sum := Color(0, 0, 0)
	for y in im.get_height():
		for x in im.get_width():
			sum += im.get_pixel(x, y)
	return Vector3(sum.r, sum.g, sum.b) * 255.0 / float(im.get_width() * im.get_height())


func _read(tiles: Array) -> void:
	for tile: String in tiles:
		TerrainTextures.lookup(tile)
	TerrainTextures.finish_all()


func _close(tile: String, want: Vector3, by := 5.0) -> void:
	var is_now := _mean(tile)
	var off := (is_now - want).abs()
	_check(maxf(off.x, maxf(off.y, off.z)) <= by, "%s is %s, Factorio draws %s" % [tile, is_now.round(), want])


func _initialize() -> void:
	TestWatchdog.watch(self)
	TestEnv.isolate("water-look-test")
	var args_was := Switches.args().duplicate()
	var install := ItemIcons.factorio_data_dir()
	TerrainTextures.disabled = false
	_colours()
	_shaders()
	_sparks()
	var made_up := _data()
	_made_up(made_up)
	_recoloured(made_up)
	_from_list()
	if install != "":
		_installed(install)
	else:
		print("NOT RUN: the waters of the player's install against Factorio's window (no Factorio install)")
	Switches.set_test_args(args_was)
	TerrainTextures._reload_all()
	JobPool.quit()
	TestEnv.clean()
	print("WATER LOOK: %d checks, %d failed" % [_checks, _fails])
	quit(1 if _fails else 0)


func _colours() -> void:
	var c := TerrainTextures._rgba(" 31 * 0.25, 114 * 0.25, 133 * 0.25, 255 * 0.125 ")
	_check(absf(c.r - 7.75 / 255.0) < 1e-4 and absf(c.a - 0.125) < 1e-4, "sums in a colour: %s" % c)
	c = TerrainTextures._rgba("r = 0.031, g = 0.129, b = 0.031, a = 0.361")
	_check(absf(c.g - 0.129) < 1e-4 and absf(c.a - 0.361) < 1e-4, "named parts: %s" % c)
	_check(TerrainTextures._rgba("{0.135, 0.507, 0.583".trim_prefix("{")).a == 1.0, "no alpha is opaque")
	_check(TerrainTextures._rgba("a_colour").a == 0.0 and TerrainTextures._rgba("").a == 0.0, "no colour is clear")


func _shaders() -> void:
	for want: Array in [["water", "water_old"], ["lod_water", "water_old"], ["lod_water_masked", "water_old"], ["terrain_shore", "tile_bank"],
			["water", "tile_spark"], ["water", "shore_in_water"], ["terrain", "tile_edge_tint"]]:
		var shader := load("res://shaders/%s.gdshader" % want[0]) as Shader
		var names := shader.get_shader_uniform_list().map(func(u: Dictionary) -> String: return str(u.get("name")))
		_check(want[1] in names, "%s.gdshader compiles with %s" % want)


## Sparks lie on top of colours that are Factorio's averages: with them the water must be as bright as without, or a swamp
## changes where the far water begins. water_sparks here as in water_look.gdshaderinc, over many places and moments.
func _sparks() -> void:
	var look := FileAccess.get_file_as_string("res://shaders/water_look.gdshaderinc").replace("\r", "")
	for line: String in ["float size = max(0.05, 0.7 * pixel);", "return shape * near * sin(3.14159265 * fract(clock)) * min(1.0, 0.05 / size);",
			"vec2 off = (p * 4.0 - cell - at) * 0.25 * vec2(1.0, 2.0);", "float shape = 1.0 - smoothstep(0.35 * size, size, length(off));",
			"* share * near * size / 0.05;"]:
		_check(look.contains(line), "water_look.gdshaderinc still has: " + line)
	var water := FileAccess.get_file_as_string("res://shaders/water.gdshader").replace("\r", "")
	_check(water.contains("water /= 1.0 + (spark_light - 1.0) * water_spark_cover(spark_share, pixel);")
		and water.find("water /= 1.0 + (spark") < water.find("vec3 base = water *"), "the water between the sparks is darker by their light")
	_check(water.contains("spark_share = shine > 0.0 ? mix(0.42, 0.0, murky) : 0.0;"), "no sparks on swamps: close by they were a grid of dots")
	var found := RegEx.create_from_string("return ([0-9.]+) \\* share \\* near").search(look)
	_check(found != null, "water_spark_cover's number")
	if found == null:
		return
	for pixel: float in [0.02, 0.06, 0.085]:
		var near := 1.0 - Shore._smoothstep(0.05, 0.12, pixel)
		var size := maxf(0.05, 0.7 * pixel)
		var said := float(found.get_string(1)) * 0.83 * near * size / 0.05
		var sum := 0.0
		for i in 1500:
			var cell := Vector2(i % 50, i / 50)
			var clock := 0.9 * 37.7 + 7.0 * Shore._hash12(cell + Vector2(5.3, 5.3))
			var turn := fmod(floorf(clock), 512.0)
			if Shore._hash12(cell + Vector2.ONE * turn * 3.17) > 0.83:
				continue
			var at := Vector2(0.3, 0.3) + 0.4 * Vector2(Shore._hash12(cell + Vector2.ONE * (turn * 1.31 + 17.9)), Shore._hash12(cell + Vector2.ONE * (turn * 2.23 + 71.3)))
			var lit := 0.0
			for k in 256:
				var off := (Vector2((k % 16 + 0.5) / 16.0, (k / 16 + 0.5) / 16.0) - at) * 0.25 * Vector2(1.0, 2.0)
				lit += 1.0 - Shore._smoothstep(0.35 * size, size, off.length())
			sum += lit / 256.0 * near * sin(PI * (clock - floorf(clock))) * minf(1.0, 0.05 / size)
		var seen := sum / 1500.0
		_check(absf(seen / said - 1.0) < 0.08, "sparks cover %.4f of a swamp at %.3f tiles a pixel, the shader reckons with %.4f" % [seen, pixel, said])
		var bright := (1.0 + 13.0 * seen) / (1.0 + 13.0 * said)
		_check(absf(bright - 1.0) < 0.02, "a swamp with its sparks is as bright as from far off (%.3f)" % bright)


func _made_up(data: String) -> void:
	var tiles := ["water", "water-shallow", "wetland-test", "ammoniacal-ocean", "grass-1", "sand-1", "test-hazard", "red-refined-concrete", "green-refined-concrete"]
	Switches.set_test_args(PackedStringArray([PLAYERS_BC]))
	_use(data)
	_read(tiles)
	# Factorio's own pictures at noon: 16 114 130, 68 109 106 and 18 16 38.
	_close("water", Vector3(16, 114, 130))
	_close("water-shallow", Vector3(69, 108, 106))
	_close("ammoniacal-ocean", Vector3(18, 16, 38))
	_close("wetland-test", Vector3(63, 64, 26))
	_close("red-refined-concrete", Vector3(130, 34.6, 31.3))
	_close("green-refined-concrete", Vector3(22.5, 107, 32.5))
	var red := TerrainTextures.peek("red-refined-concrete")
	var green := TerrainTextures.peek("green-refined-concrete")
	var grey := TerrainTextures.peek("refined-concrete")
	_check(grey != null and grey.layer >= 0, "a coloured floor brings the grey one, whose slabs it has")
	if red != null and green != null and grey != null:
		_check(red.priority == 3028 and green.priority == 3029 and grey.priority == 3017, "layers: concrete.layer + 10 + k")
		_check(red.paving_rank == 4 and red.paving_rise == grey.paving_rise and red.material == grey.material
			and red.material_count == 8, "the same slabs, rise and rank as the grey floor")
		var sources: PackedVector4Array = Visuals.terrain_material().get_shader_parameter(&"tile_depth_src")
		_check(int(round(sources[red.layer].x)) == grey.layer + 1, "its joints come from the grey picture: %s" % sources[red.layer])
	var grass := TerrainTextures.peek("grass-1")
	_check(grass != null and grass.bank.a == 1.0 and absf(grass.bank.r8 - 29) <= 2 and absf(grass.bank.g8 - 18) <= 2
		and absf(grass.bank.b8 - 7) <= 2, "the bank's earth from the transition's picture: %s" % (grass.bank if grass else null))
	if grass != null:
		var banks: PackedVector4Array = Visuals.terrain_shore_material().get_shader_parameter(&"tile_bank")
		_check(is_equal_approx(banks[grass.layer].w, TerrainTextures.BANK_DEEP) and banks[grass.layer].x < 0.03,
			"and in the coast's material, linear: %s" % banks[grass.layer])
		var sand := TerrainTextures.peek("sand-1")
		_check(is_equal_approx(banks[sand.layer].w, -TerrainTextures.BANK_BEACH), "sand slopes into the water: %s" % banks[sand.layer])
		_check(TerrainTextures.peek("test-hazard").bank == grass.bank, "a floor without edges of its own has those it merges with")
		var by_water: PackedVector4Array = Visuals.water_material().get_shader_parameter(&"tile_bank")
		_check(by_water == banks, "the water knows the banks too")
	var sparks: PackedFloat32Array = Visuals.water_material().get_shader_parameter(&"tile_spark")
	var spark_of := func(tile: String) -> float: return sparks[TerrainTextures.peek(tile).layer]
	_check(spark_of.call("water") == 1.0 and spark_of.call("wetland-test") == 1.0 and spark_of.call("water-shallow") == 0.0,
		"sparks on water and swamps, none on shallow water")
	_check(TerrainTextures.sky_shown("water") == 1.0 and TerrainTextures.sky_shown("wetland-test") == TerrainTextures.MURKY_REFLECT,
		"the far water hears how much sky each shows")
	if red != null:
		var tints: PackedVector4Array = Visuals.terrain_material().get_shader_parameter(&"tile_edge_tint")
		_check(tints[red.layer].x == 1.0 and tints[red.layer].y < 0.1 and tints[grey.layer].is_equal_approx(Vector4.ONE),
			"a coloured floor's border is told its tint: %s" % tints[red.layer])
	_check(TerrainTextures.peek("wetland-test").reflect == TerrainTextures.MURKY_REFLECT, "swamps show little sky")
	# Again from the disk cache: the bank and the colours are kept.
	var hits := TerrainTextures.cache_hits
	_use(data)
	TerrainTextures._bank_colours.clear()
	_read(tiles)
	_check(TerrainTextures.cache_hits > hits, "the pictures come from the disk cache the second time")
	_close("water", Vector3(16, 114, 130))
	_check(TerrainTextures.peek("grass-1").bank.a == 1.0 and TerrainTextures._bank_colours.is_empty(), "the bank's colour too")
	# As before, and not out of the new pictures' cache.
	Switches.set_test_args(PackedStringArray([PLAYERS_BC, "--water-look=old"]))
	_use(data)
	_read(tiles)
	_close("water", Vector3(22, 89, 105))
	_close("water-shallow", Vector3(72, 98, 91))
	_check(TerrainTextures.peek("grass-1").bank.a == 0.0 and TerrainTextures.water_gain() == 0.95, "--water-look=old: no earth, the old brightness")
	_close("red-refined-concrete", Vector3(130, 34.6, 31.3))
	Switches.set_test_args(PackedStringArray([PLAYERS_BC]))


## A mod gives the game's own water another colour: the bridge's list says so, the game's files don't.
func _recoloured(data: String) -> void:
	_use(data)
	_read(["water", "grass-1"])
	_close("water", Vector3(16, 114, 130))
	var was := ModGraphics.tiles
	var before := TerrainTextures.peek("grass-1")
	ModGraphics.tiles = {"water": {"main": [["__base__/graphics/water.png", 8, 1, 0, 0, 8, 1, null, 0.5]], "layer": 3, "group": "water",
		"water": 1, "liq": [0.6, 0.1, 0.1, 1, 0]}}
	ModGraphics.generation += 1
	TerrainTextures.poll()
	_check(TerrainTextures.peek("water") == null, "the list came after the water was read: read again")
	_check(TerrainTextures.peek("grass-1") == before, "and nothing else")
	_read(["water"])
	_close("water", Vector3(119, 20, 20))
	# The same colour as the files', rounded as JSON rounds it, is no change.
	ModGraphics.tiles = {"water": {"liq": [0.0824, 0.5765, 0.6549, 1, 0]}}
	_check(TerrainTextures._liquid("water", str(TerrainTextures._defs["water"])).is_equal_approx(Color8(21, 147, 167)),
		"a rounding is not another colour")
	ModGraphics.tiles = was
	ModGraphics.generation += 1


## A mod's tiles as the bridge lists them (tools/mock_mod_gfx.py has the same three): a tinted floor, water, shallows.
func _from_list() -> void:
	var was := ModGraphics.tiles
	var picture := "__base__/graphics/shallow.png"  # one colour: 72 98 91
	ModGraphics.tiles = {
		"zenith-test-red-floor": {"mat": [picture, 8, 0.5], "layer": 61, "group": "ground-artificial", "water": 0, "tint": [1, 0.25, 0.25]},
		"zenith-test-pond": {"mat": [picture, 8, 0.5], "layer": 2, "group": "water", "water": 1, "liq": [0.4, 0.2, 0.6, 1, 0]},
		"zenith-test-shallows": {"mat": [picture, 8, 0.5], "layer": 3, "group": "water", "water": 1, "liq": [0.05, 0.1, 0.1, 0.125, 0]},
		"zenith-test-swamp": {"mat": [picture, 8, 0.5], "layer": 4, "group": "water", "water": 1, "fx": "__base__/graphics/swamp.png",
			"map": [0.1, 0.2, 0.1], "liq": [0.3, 0.25, 0.15, 1, 0.1]},
		"zenith-test-shore": {"mat": [picture, 8, 0.5], "layer": 30, "group": "ground-natural", "water": 0, "bank": ["__base__/graphics/bank.png", 1]},
		"zenith-test-old-pond": {"mat": [picture, 8, 0.5], "layer": 2, "group": "water", "water": 1},
	}
	ModGraphics.generation += 1
	_read(ModGraphics.tiles.keys())
	_close("zenith-test-red-floor", Vector3(72, 24.5, 22.8))
	_close("zenith-test-pond", Vector3(79, 40, 119))
	_close("zenith-test-shallows", Vector3(73, 105.6, 99.4))
	_close("zenith-test-swamp", Vector3(66.6, 58, 29.8))
	_close("zenith-test-old-pond", Vector3(72, 98, 91))
	var shore := TerrainTextures.peek("zenith-test-shore")
	_check(shore != null and shore.bank.a == 1.0 and shore.beach, "a mod's own bank, a beach's")
	_check(TerrainTextures.peek("zenith-test-red-floor").edge_tint.is_equal_approx(Color(1, 0.25, 0.25)), "a mod's tinted floor tints its border")
	ModGraphics.tiles = was
	ModGraphics.generation += 1


## The player's install: each kind of water against what Factorio showed in its window at noon (Gleba's with its
## colour lookup taken off), and all eleven colours.
func _installed(data: String) -> void:
	_use(data)
	var seen := {"water": Vector3(16, 114, 130), "deepwater": Vector3(26, 100, 115), "water-green": Vector3(38, 62, 11),
		"water-shallow": Vector3(68, 109, 106), "water-mud": Vector3(54, 99, 105)}
	if DirAccess.dir_exists_absolute(data.path_join("space-age")):
		seen.merge({"ammoniacal-ocean": Vector3(18, 16, 38), "wetland-yumako": Vector3(62, 63, 26), "wetland-jellynut": Vector3(78, 37, 44),
			"wetland-green-slime": Vector3(34, 54, 48), "wetland-pink-tentacle": Vector3(79, 58, 65), "wetland-dead-skin": Vector3(54, 57, 60),
			"gleba-deep-lake": Vector3(21, 42, 47), "brash-ice": Vector3(38, 48, 70)})
	var colours := ["red", "green", "blue", "orange", "yellow", "pink", "purple", "black", "brown", "cyan", "acid"]
	_read(seen.keys() + colours.map(func(c: String) -> String: return c + "-refined-concrete") + ["grass-1", "sand-1", "landfill", "hazard-concrete-left"])
	for tile: String in seen:
		_close(tile, seen[tile], 7.0)
	var grey := _mean("refined-concrete")
	for c: String in colours:
		var tile := c + "-refined-concrete"
		var t: Color = TerrainTextures._tint_of.get(tile, Color.TRANSPARENT)
		_check(t.a == 1.0, tile + " has its tint")
		_close(tile, grey * Vector3(t.r, t.g, t.b))
	var grass := TerrainTextures.peek("grass-1").bank
	var sand := TerrainTextures.peek("sand-1").bank
	_check(grass.a == 1.0 and sand.a == 1.0 and grass.get_luminance() < 0.2 and sand.get_luminance() > 0.35,
		"grass has a dark earth bank, sand a pale one: %s %s" % [grass, sand])
	_check(TerrainTextures.peek("sand-1").beach and not TerrainTextures.peek("grass-1").beach and not TerrainTextures.peek("landfill").beach,
		"sand is a beach, grass and landfill have banks")
	_check(TerrainTextures.peek("hazard-concrete-left").bank.a == 1.0, "hazard concrete has concrete's bank")
	_check(TerrainTextures.peek("water-shallow").spark == 0.0 and TerrainTextures.peek("water").spark == 1.0
		and TerrainTextures.peek("deepwater").spark == 0.5, "sparks as Factorio's water has them")
	if seen.has("brash-ice"):
		_check(TerrainTextures.peek("brash-ice").spark == 0.0 and TerrainTextures.peek("wetland-yumako").spark == 1.0, "none on brash ice")
