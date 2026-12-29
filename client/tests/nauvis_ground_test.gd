extends SceneTree
## Load Placeholders' Nauvis ground, grass and plants through the terrain and decorative renderers, with no
## save or Factorio needed. The ground is off until Settings turns it on; the plants are always there.

const TestEnv := preload("res://tests/test_env.gd")
const ModelPacks := preload("res://scripts/world/model_packs.gd")
const TerrainTextures := preload("res://scripts/world/terrain_textures.gd")
const Decoratives := preload("res://scripts/world/decoratives.gd")
const Visuals := preload("res://scripts/world/visuals.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const ItemIcons := preload("res://scripts/world/item_icons.gd")
const ModFiles := preload("res://scripts/world/mod_files.gd")

const TILES := ["grass-1", "grass-2", "grass-3", "grass-4", "dry-dirt", "dirt-1", "dirt-2",
	"dirt-3", "dirt-4", "dirt-5", "dirt-6", "dirt-7", "sand-1", "sand-2", "sand-3",
	"red-desert-0", "red-desert-1", "red-desert-2", "red-desert-3", "stone-path",
	"hazard-concrete-left", "hazard-concrete-right", "concrete",
	"refined-hazard-concrete-left", "refined-hazard-concrete-right", "refined-concrete",
	"landfill", "nuclear-ground", "frozen-stone-path", "frozen-concrete", "frozen-refined-concrete",
	"frozen-hazard-concrete-left", "frozen-hazard-concrete-right",
	"frozen-refined-hazard-concrete-left", "frozen-refined-hazard-concrete-right"]
const COVER := {
	"green-hairy-grass": ["meadow", Vector2(1.2, 0.9)],
	"brown-hairy-grass": ["meadow", Vector2(1.76, 1.32)],
	"green-small-grass": ["meadow", Vector2(1.56, 1.17)],
	"green-bush-mini": ["bush", Vector2(1.0, 0.75)],
	"green-asterisk": ["tuft", Vector2(1.76, 1.32)],
	"brown-asterisk": ["tuft", Vector2(1.6, 1.2)],
	"green-carpet-grass": ["meadow", Vector2(4.0, 3.6)],
	"brown-carpet-grass": ["meadow", Vector2(4.0, 3.6)],
}
const UPRIGHT := ["green-pita", "red-pita", "garballo", "garballo-mini-dry"]
const UNDERSTOREY := ["green-pita-mini", "green-asterisk", "green-asterisk-mini", "red-asterisk",
	"brown-asterisk", "brown-asterisk-mini", "green-croton", "red-croton", "green-bush-mini",
	"green-desert-bush", "white-desert-bush", "red-desert-bush", "brown-fluff", "brown-fluff-dry"]
const VARIANTS := 4

var _fails := 0


func _check(ok: bool, message: String) -> void:
	if not ok:
		_fails += 1
		print("FAIL ", message)


func _initialize() -> void:
	TestEnv.isolate("nauvis-ground")
	var pack := _placeholders()
	_check(not pack.is_empty(), "Placeholders pack found")
	if not pack.is_empty():
		_exercise(pack)
	TerrainTextures.finish_all()
	print("NAUVIS GROUND FAILS: %d" % _fails)
	TestEnv.clean()
	quit(1 if _fails else 0)


## The Placeholders pack, as Zenith finds it.
func _placeholders() -> Dictionary:
	for candidate: Dictionary in ModelPacks.builtin_packs():
		if candidate["id"] == ModelPacks.LAST_ID:
			return candidate
	return {}


func _exercise(pack: Dictionary) -> void:
	var id := str(pack["id"])
	var found := ModelPacks.builtin_packs()
	ModelPacks.use(ModelPacks.ordered(found, Settings.DEFAULT_PACK_ORDER, []))
	_check(ModelPacks.shading(pack) == "pbr", "PBR pack manifest")
	# 35 here, 73 of the other planets (planet_ground_test) and the platform's deck; the Wilds' rocks and stumps
	# (nauvis_pack_test) beside these plants.
	_check(ModelPacks.tile_names(pack).size() == TILES.size() + 73 + 1
		and ModelPacks.decor_names(pack).size() == UPRIGHT.size() + UNDERSTOREY.size() + 5 + 6 + 1,
		"21 natural surfaces, 7 floors with frozen variants, 5 meadow grasses, 18 plant models and the tiny ruin")
	_check(not (pack["info"] as Dictionary).has("look"), "ground belongs to every look")
	_check(Settings.DEFAULTS["graphics"]["pack_tiles"] == false and not ModelPacks.tiles_on, "ground textures off by default")
	for tile: String in ["grass-1", "concrete", "volcanic-cracks-hot", "space-platform-foundation"]:
		_check(ModelPacks.tile_source(tile).is_empty() and ModelPacks.tile_source(tile, true).is_empty(), tile + " stays Factorio's by default")
	_check(ModelPacks.decor_pack("green-hairy-grass").get("id") == id, "the grass is there with the ground off")
	ModelPacks.set_tiles_on(true)
	_check(ModelPacks.tile_pack("water").get("id") != id and ModelPacks.tile_pack("lava").get("id") != id,
		"water and lava keep their suppliers")
	TerrainTextures.disabled = false
	for tile: String in TILES:
		_tile_source(tile, id)
		TerrainTextures.lookup(tile)
	TerrainTextures.finish_all()
	for tile: String in TILES:
		_tile_layer(tile)
	var layers := TerrainTextures._pbr_images.size()
	_check(layers == TILES.size() - 8, "eight paint variants share four slab materials")
	if layers > 0:
		var layer: Image = TerrainTextures._pbr_images[0]
		print("Packed PBR maps: %d layers x %d bytes, compressed=%s, array capacity=%d" % [
			layers, layer.get_data_size(), layer.is_compressed(), TerrainTextures._pbr_room])
	var plants := Decoratives.new()
	plants.set_grass("normal")
	_check(plants.grass_wind and plants.grass_range > 0.0, "normal grass enables wind")
	ModelPacks.set_decor_models_on(false)
	# (Without the player's install first: the pack's own pictures.)
	var had := [ItemIcons.data_dir, ItemIcons._searched]
	_install_at("")
	for name: String in COVER:
		_plant(name, id)
	_over_factorio(id)
	_install_at(str(had[0]))
	ItemIcons._searched = had[1]
	for name: String in UPRIGHT + UNDERSTOREY:
		_check(ModelPacks.decor_source(name).get("models", []).is_empty(), name + " honours 2D setting")
	ModelPacks.set_decor_models_on(true)
	# The first chunk must respect the budget before any mesh counts are cached.
	_dense_patch()
	for name: String in UPRIGHT + UNDERSTOREY:
		_model(name, id)
	plants.set_grass("off")
	plants.free()
	ModelPacks.set_tile_pbr_on(false)
	var plain := ModelPacks.tile_source("grass-1")
	_check(plain.get("files", []).size() == 1 and plain.get("maps", {}).is_empty(), "PBR off retains the albedo")
	TerrainTextures.lookup("grass-1")
	TerrainTextures.lookup("stone-path")
	TerrainTextures.lookup("hazard-concrete-right")
	TerrainTextures.finish_all()
	for tile: String in ["grass-1", "stone-path", "concrete", "hazard-concrete-right"]:
		var plain_gfx := TerrainTextures.peek(tile)
		_check(plain_gfx != null and plain_gfx.layer >= 0 and plain_gfx.relief_depth == 0.0
			and TerrainTextures._depths[plain_gfx.layer].x > 0.0, tile + " keeps brightness relief with pack PBR off")
	ModelPacks.set_tile_pbr_on(true)
	ModelPacks.use(ModelPacks.ordered(found, [id], [id]))
	TerrainTextures.poll()
	_check(TerrainTextures.peek("grass-1") == null and ModelPacks.tile_pack("grass-1").get("id") != id
		and ModelPacks.decor_pack("green-hairy-grass").get("id") != id, "disabling the pack releases its tiles and plants")


func _tile_source(tile: String, id: String) -> void:
	var src := ModelPacks.tile_source(tile)
	var maps: Dictionary = src.get("maps", {})
	_check(src.get("pack", {}).get("id") == id and src.get("spec", {}).get("prefer_pbr") == true,
		tile + " requests authored PBR")
	for channel: String in ["albedo", "normal", "height", "roughness"]:
		if tile.contains("hazard") and channel != "albedo":
			_check(not maps.has(channel), tile + " shares the underlying slab's " + channel)
			continue
		var files: Array = src.get("files", []) if channel == "albedo" else maps.get(channel, [])
		var label := tile + " " + channel
		_check(files.size() == 1, label + " has one map")
		if files.size() != 1:
			continue
		var path := str(files[0])
		var image := ModelPacks.load_image(path)
		_check(path.ends_with(".png") and image != null and image.get_size() == Vector2i(512, 512), label + " is a 512px PNG")
		if channel == "height" and tile.trim_prefix("frozen-") in ["concrete", "refined-concrete"] and image != null and image.get_size() == Vector2i(512, 512):
			_check_slab_heights(image, tile)


func _check_slab_heights(image: Image, tile: String) -> void:
	# Walk from each block centre to its neighbour in the staggered courses
	# from wilds_concrete.py. A mortar trench dips below BOTH adjacent faces.
	var grid := Vector2i(10, 16) if tile.ends_with("refined-concrete") else Vector2i(24, 32)
	var pitch := Vector2(image.get_size()) / Vector2(grid)
	var step_sum := 0.0
	var trench_sum := 0.0
	var count := 0
	for row in range(1, grid.y - 1):
		var y := roundi((row + 0.5) * pitch.y - 7.8)
		for col in range(1, grid.x - 1):
			var x := roundi((col + 0.5 + 0.5 * (row % 2)) * pitch.x - 6.3)
			var end := x + roundi(pitch.x)
			var left := image.get_pixel(x, y).r
			var right := image.get_pixel(end, y).r
			var low := minf(left, right)
			for i in range(x + 1, end):
				low = minf(low, image.get_pixel(i, y).r)
			step_sum += absf(left - right)
			trench_sum += minf(left, right) - low
			count += 1
	_check(step_sum / count > 0.14, tile + " varies the level of consecutive blocks")
	_check(trench_sum / count < 0.08, tile + " keeps joints close to the lower block")


func _tile_layer(tile: String) -> void:
	var gfx := TerrainTextures.peek(tile)
	_check(gfx != null and gfx.layer >= 0, tile + " loaded into the terrain array")
	if gfx == null or gfx.layer < 0:
		return
	_check(gfx.material == Vector2i(8, 8) and gfx.material_count == 1, tile + " repeats once per eight tiles")
	var pbr: PackedVector4Array = Visuals.terrain_material().get_shader_parameter(&"tile_pbr")
	var depths: PackedVector4Array = Visuals.terrain_material().get_shader_parameter(&"tile_depth")
	var meta := pbr[gfx.layer]
	_check(TerrainTextures._pbr_array != null and meta.x >= 0.0 and int(meta.y) == 7 and meta.z > 0.0 and meta.w > 0.0,
		tile + " publishes normal, height and roughness together")
	if tile.contains("hazard"):
		var base := TerrainTextures.peek(TerrainTextures.height_source_of(tile))
		var sources: PackedVector4Array = Visuals.terrain_material().get_shader_parameter(&"tile_depth_src")
		_check(base != null and meta == pbr[base.layer] and int(sources[gfx.layer].x) == base.layer + 1,
			tile + " uses its backing slab for relief and exposed sides")
		_check(base != null and depths[gfx.layer] == depths[base.layer], tile + " tracks the unpainted slab exactly")
	var depth := depths[gfx.layer]
	var floor_name := tile.trim_prefix("frozen-")
	if floor_name != tile:
		var backing := TerrainTextures.peek(floor_name)
		_check(backing != null and gfx.paving_rank == backing.paving_rank and gfx.paving_rank > 0
			and TerrainTextures._depth_params[gfx.layer] == TerrainTextures._depth_params[backing.layer],
			tile + " preserves its floor tier, height and edge profile under frost")
	if tile.contains("concrete"):
		var span := TerrainTextures.depth_of(floor_name).x
		_check(is_equal_approx(-depth.x, span) and is_equal_approx(depth.y, 0.54),
			tile + " anchors the median slab level and matches baked slopes")
	else:
		_check(depth.y == 0.5, tile + " retains its mid-height reference")
	var path := TerrainTextures.PAVING_RISE.has(floor_name)
	_check(gfx.paving_edge == (gfx.spills and not path) and (gfx.paving_rise > 0.0) == path, tile + " retains its floor or soil role")
	var declared := float(ModelPacks.tile_source(tile).get("spec", {}).get("relief_depth", 0.0))
	_check(gfx.prefer_pbr and declared > 0.0 and declared <= 0.12 and is_equal_approx(gfx.relief_depth, declared)
		and is_equal_approx(TerrainTextures._depths[gfx.layer].x, -declared), tile + " traces its own height field")
	if path or tile == "dirt-3":
		_check_period(TerrainTextures._images[gfx.layer], tile + " colour")
		_check_period(TerrainTextures._pbr_images[int(meta.x)], tile + " packed detail")


func _check_period(source: Image, label: String) -> void:
	var image := source.duplicate() as Image
	if image.is_compressed() and image.decompress() != OK:
		_check(false, label + " could not be unpacked")
		return
	# Rays cross the repeat in both axes. Sample corners and the interior of the adjacent copies.
	for point: Vector2i in [Vector2i.ZERO, Vector2i(127, 256), Vector2i(510, 1), Vector2i(511, 511)]:
		var color := image.get_pixelv(point)
		_check(color == image.get_pixelv(point + Vector2i(512, 0))
			and color == image.get_pixelv(point + Vector2i(0, 512)), label + " repeats across both atlas seams")


func _plant(name: String, id: String) -> void:
	var src := ModelPacks.decor_source(name)
	var style := str(COVER[name][0])
	var size: Vector2 = COVER[name][1]
	var meadow := style == "meadow"
	_check(src.get("pack", {}).get("id") == id and src.get("spec", {}).get("grass_style") == style
		and src.get("files", []).size() == VARIANTS, name + " provides four " + style + " variants")
	var data := Decoratives._load_kind_data(name, Decoratives.index().get(name))
	_check(data != null and data.atlas != null and data.atlas.has_mipmaps() and data.uvs.size() == VARIANTS,
		name + " has four atlas regions with mipmaps")
	if data == null or data.atlas == null:
		return
	_check(data.has_flat and not data.upright and data.model_paths.is_empty() and data.grass_height > 0.0
		and data.grass_tuft == (style == "tuft") and data.grass_carpet == meadow, name + " rises from a flat sprite")
	for span: Vector2 in data.sizes:
		_check(span.is_equal_approx(size), name + " has the expected footprint")
	if meadow:
		var wide := name.contains("carpet")
		var pixels := 512 if wide else 256
		_check(data.meadow and data.carpet_clumps == (28 if wide else 8) and data.carpet_cells == null,
			name + " scatters the fixed clump budget independently of picture cells")
		_check(data.atlas.get_size() == Vector2i(VARIANTS * pixels, pixels), name + " has higher resolution")
		_check(data.grass_triangles == data.carpet_clumps * 4, name + " respects the carpet budget")
		for region: Vector4 in data.uvs:
			_check(region.z == 0.75, name + " distant view excludes the blade strip")
		for col in VARIANTS * 4:
			var rect := Rect2i(col * pixels / 4, 3 * pixels / 4, pixels / 4, pixels / 4)
			_check(data.atlas.get_region(rect).get_used_rect().size.y > pixels / 9, name + " upright sprite populated")
	else:
		_check(data.grass_triangles == 32, name + " uses the fallback grid")
	var kind := Decoratives._kind(name, data)
	var shader := Decoratives.SHADER_CARPET if meadow else Decoratives.SHADER_GRASS
	_check(kind != null and kind.grass_mesh != null and kind.grass_material != null and kind.grass_material.shader == shader
		and (not meadow or kind.grass_material.get_shader_parameter("wind_noise") is NoiseTexture2D),
		name + " uses the wind-enabled plant material")
	if meadow:
		var config: Vector2 = kind.grass_material.get_shader_parameter("meadow")
		_check(config == Vector2(data.carpet_clumps, data.grass_height)
			and Decoratives._mesh_tris(kind.grass_mesh) == data.grass_triangles, name + " binds scatter dimensions")


## With the player's install: Factorio's own pictures lie on the ground, every one, in their own size and place; the
## pack gives the blades over them, in the colour of Factorio's plant. (Stand-in pictures: a plant and its shadow.)
const DARK := Color(0.15, 0.2, 0.05)  # half the plant, the other LIGHT
const LIGHT := Color(0.5, 0.55, 0.25)


static func _alike(a: Color, b: Color, by: float) -> bool:
	return absf(a.r - b.r) < by and absf(a.g - b.g) < by and absf(a.b - b.b) < by


## The player's install is looked for there, "" none; the mods' folders are found again (mod_files.gd).
func _install_at(dir: String) -> void:
	ItemIcons.data_dir = dir
	ItemIcons._searched = true
	ModFiles._scanned = false


func _over_factorio(id: String) -> void:
	var dir := OS.get_user_data_dir().path_join("stand-in")
	for name: String in COVER:
		for pic: Array in Decoratives.pictures_of(Decoratives.index()[name]):
			var file := dir.path_join(str(pic[0]))
			DirAccess.make_dir_recursive_absolute(file.get_base_dir())
			var image := Image.create(int(pic[1]) + int(pic[3]), int(pic[2]) + int(pic[4]), false, Image.FORMAT_RGBA8)
			image.fill(DARK)
			image.fill_rect(Rect2i(image.get_width() / 4, 0, image.get_width(), image.get_height()), LIGHT)
			image.fill_rect(Rect2i(image.get_width() / 2, 0, image.get_width(), image.get_height()), Color(0, 0, 0, 0.5))
			image.save_png(file)
	_install_at(dir)
	var plant := DARK.lerp(LIGHT, 0.5)
	var linear := DARK.srgb_to_linear().lerp(LIGHT.srgb_to_linear(), 0.5)
	for name: String in COVER:
		var entry: Dictionary = Decoratives.index()[name]
		var pics := Decoratives.pictures_of(entry)
		var data := Decoratives._load_kind_data(name, entry)
		_check(ModelPacks.decor_pack(name).get("id") == id and str(ModelPacks.decor_source(name).get("spec", {}).get("ground")) == "factorio"
			and data != null and data.atlas != null, name + " is the pack's, on Factorio's pictures")
		if data == null or data.atlas == null:
			continue
		var meadow := str(COVER[name][0]) == "meadow"
		var carpet := name.contains("carpet")
		_check(data.uvs.size() == (Decoratives.OLD_PICS if carpet else pics.size()) and data.uvs.size() > VARIANTS and data.meadow == meadow,
			"%s lies in %d of Factorio's %d pictures" % [name, data.uvs.size(), pics.size()])
		var fits := true
		var flat := true
		for i in data.uvs.size():
			var pic: Array = pics[i]
			fits = fits and data.sizes[i].is_equal_approx(Vector2(float(pic[3]), float(pic[4])) * float(pic[5]) / 32.0) \
				and data.shifts[i].is_equal_approx(Vector2(float(pic[6]), float(pic[7])))
			for part: Array in [[0.125, DARK], [0.375, LIGHT]]:
				var at := Vector2(data.uvs[i].x + float(part[0]) * data.uvs[i].y, 0.5 * data.uvs[i].z) * Vector2(data.atlas.get_size())
				flat = flat and _alike(data.atlas.get_pixelv(Vector2i(at)), part[1], 0.01)
		_check(fits and flat, name + " has Factorio's pictures, sizes and places on the ground")
		_check(_alike(data.plant_colour, plant, 0.02) and _alike(data.plant_linear, linear, 0.01), name + " knows the plant's colour without its shadow")
		if meadow:
			var cell := Vector2i(data.atlas.get_width() / data.uvs.size(), data.atlas.get_height())
			var even := true
			for i in data.uvs.size():
				var strip: Array[Image] = [data.atlas.get_region(Rect2i(i * cell.x, cell.y * 3 / 4, cell.x, cell.y / 4))]
				even = even and _alike(Decoratives._plant_colours(strip)[0], plant, 0.03)
			_check(even and data.grass_triangles == data.carpet_clumps * 4 and data.carpet_clumps == (28 if carpet else 8),
				name + "'s blades have the colour of Factorio's plant and keep their number")
	Decoratives.plants_old = true
	var before := Decoratives._load_kind_data("green-carpet-grass", Decoratives.index()["green-carpet-grass"])
	Decoratives.plants_old = false
	_check(before != null and before.uvs.size() == VARIANTS and before.sizes[0].is_equal_approx(COVER["green-carpet-grass"][1]), "--ground-plants=old: the pack's own pictures")
	ModelPacks.set_decor_models_on(true)
	for name: String in ["green-asterisk", "brown-asterisk", "green-bush-mini"]:
		var data := Decoratives._load_kind_data(name, Decoratives.index()[name])
		var mean: Array = ModelPacks.decor_source(name).get("spec", {}).get("model_colour", [])
		var ok := data != null and data.model_paths.size() == 1 and data.uvs.size() > VARIANTS and mean.size() == 3
		if ok:
			for i in 3:
				ok = ok and absf(float(mean[i]) * data.model_tone[i] - linear[i]) < 0.01
			var kind := Decoratives._kind(name, data)
			ok = ok and kind.model_materials[0].get_shader_parameter("tone") is Vector3
		_check(ok, name + "'s model has the colour of the plant under it, in the light the shader works in")
	ModelPacks.set_decor_models_on(false)


func _model(name: String, id: String) -> void:
	var data := Decoratives._load_kind_data(name, Decoratives.index().get(name))
	var upright := name in UPRIGHT
	_check(ModelPacks.decor_pack(name).get("id") == id and data != null and data.model_paths.size() == 1,
		name + " uses one batched model")
	if data == null:
		return
	var kind := Decoratives._kind(name, data)
	_check(kind != null and kind.is_model and kind.upright == upright and (not upright or kind.mesh == null),
		name + " replaces the original cutout")
	if kind == null or not kind.is_model:
		return
	var mesh := kind.model_meshes[0]
	var material := kind.model_materials[0]
	_check(material.get_shader_parameter("picture") is Texture2D and material.get_shader_parameter("pbr") == true
		and material.get_shader_parameter("normal_picture") is Texture2D and material.get_shader_parameter("orm_picture") is Texture2D,
		name + " uses leaf colour, normal and roughness maps on the folded mesh")
	var extent := mesh.get_aabb().size
	var triangles := Decoratives._mesh_tris(mesh)
	_check(mesh.get_surface_count() == 1 and triangles > 12 and triangles <= 150
		and minf(extent.x, minf(extent.y, extent.z)) > 0.10, name + " is a volumetric lightweight mesh")
	_check(upright or (data.grass_triangles >= triangles and data.model_height_scale == 1.0),
		name + " is budgeted at its authored size before first upload")
	_check(data.model_shadows == (upright and name != "garballo-mini-dry"), name + " limits shadow casters")


func _dense_patch() -> void:
	var job := Decoratives.BuildJob.new()
	job.names = {0: "green-carpet-grass", 1: "brown-fluff", 2: "green-hairy-grass"}
	for i in 1024:
		job.list.append_array([0 if i < 800 else 1 if i < 950 else 2, i % 32, i / 32, 1])
	Decoratives._run_job(job)
	var total := 0
	for group: Array in job.groups:
		var kind := Decoratives._kind(str(group[0]), group[3])
		total += int(group[4]) * Decoratives._mesh_tris(kind.grass_mesh)
	_check(job.groups.size() == 3 and total > 90000 and total <= Decoratives.GRASS_CHUNK_TRIANGLES,
		"mixed vegetation stays inside the chunk cap on the initial build")
	print("Dense patch raised triangles: %d / %d" % [total, Decoratives.GRASS_CHUNK_TRIANGLES])
