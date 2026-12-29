extends SceneTree
## Exercise Placeholders' planet ground (Vulcanus, Fulgora, Gleba, Aquilo, foundations) without a save or
## Factorio installation. It is off until Settings turns ground textures on.

const TestEnv := preload("res://tests/test_env.gd")
const ItemIcons := preload("res://scripts/world/item_icons.gd")
const ModelPacks := preload("res://scripts/world/model_packs.gd")
const TerrainTextures := preload("res://scripts/world/terrain_textures.gd")
const Visuals := preload("res://scripts/world/visuals.gd")

# Decode every source on its own, then upload only a small cross-section to the terrain atlas.
const NATURAL := ["volcanic-cracks-hot", "fulgoran-conduit", "lowland-red-vein", "snow-patchy"]
const SAMPLES := NATURAL + [
	"artificial-jellynut-soil", "overgrowth-yumako-soil", "ice-platform", "foundation", "frozen-foundation"]

var _fails := 0


func _check(ok: bool, message: String) -> void:
	if not ok:
		_fails += 1
		print("FAIL ", message)


func _initialize() -> void:
	TestEnv.isolate("planet-ground")
	var pack := {}
	for candidate: Dictionary in ModelPacks.builtin_packs():
		if candidate["id"] == ModelPacks.LAST_ID:
			pack = candidate
	_check(not pack.is_empty(), "Placeholders pack found")
	if not pack.is_empty():
		_exercise(pack)
	TerrainTextures.finish_all()
	print("PLANET GROUND FAILS: %d" % _fails)
	TestEnv.clean()
	quit(1 if _fails else 0)


func _exercise(pack: Dictionary) -> void:
	var id := str(pack["id"])
	var found := ModelPacks.builtin_packs()
	ModelPacks.use(ModelPacks.ordered(found, [id, ModelPacks.FACTORIO_ID], []))
	_check(ModelPacks.shading(pack) == "pbr" and ModelPacks.tile_source("foundation").is_empty(),
		"PBR, and nothing drawn before ground textures are turned on")
	ModelPacks.set_tiles_on(true)
	var nauvis: Array = preload("res://tests/nauvis_ground_test.gd").TILES + ["space-platform-foundation"]
	var tiles := ModelPacks.tile_names(pack).filter(func(tile: String) -> bool: return not tile in nauvis)
	_check(tiles.size() == 73, "17 volcanic, 8 Fulgoran, 35 Gleba, 11 Aquilo and 2 foundation materials")
	for tile: String in tiles:
		_source(tile, id)
	for other: String in ["lava", "wetland-yumako", "oil-ocean-deep", "ammoniacal-ocean"]:
		_check(ModelPacks.tile_pack(other).get("id") != id, other + " keeps its own supplier")
	TerrainTextures.disabled = false
	for tile: String in SAMPLES:
		TerrainTextures.lookup(tile)
	TerrainTextures.finish_all()
	for tile: String in SAMPLES:
		_layer(tile)
	ModelPacks.set_tile_pbr_on(false)
	for tile: String in SAMPLES:
		var plain := ModelPacks.tile_source(tile)
		_check(plain.get("pack", {}).get("id") == id and plain.get("files", []).size() == 1
			and plain.get("maps", {}).is_empty(), tile + " keeps its albedo with PBR off")
	for tile: String in NATURAL:
		TerrainTextures.lookup(tile)
	TerrainTextures.finish_all()
	for tile: String in NATURAL:
		var gfx := TerrainTextures.peek(tile)
		_check(gfx != null and gfx.layer >= 0 and gfx.relief_depth == 0.0
			and TerrainTextures._depths[gfx.layer].x > 0.0, tile + " retains brightness relief with PBR off")
	ModelPacks.set_tile_pbr_on(true)
	ModelPacks.use(ModelPacks.ordered(found, [id], [id]))
	TerrainTextures.poll()
	for tile: String in SAMPLES:
		_check(TerrainTextures.peek(tile) == null and ModelPacks.tile_pack(tile).get("id") != id,
			tile + " releases its layer and restores the original supplier")
	_factorio_fallback()


func _factorio_fallback() -> void:
	var rows := "material_background = { line_length = 3, count = 7 }"
	_check(TerrainTextures._material_grid(rows, 7) == Vector2i(3, 3), "a partial last row still occupies the source sheet")
	_check(TerrainTextures._material_grid("material_background = { count = 4 }", 4) == Vector2i(4, 1),
		"an unspecified line length preserves strip materials")
	var data := ItemIcons.factorio_data_dir()
	if data == "":
		return
	var expected := {"lab-dark-1": Vector2i.ZERO}
	if DirAccess.dir_exists_absolute(data.path_join("space-age/prototypes/tile")):
		expected["fulgoran-conduit"] = Vector2i(10, 7)
		expected["fulgoran-dust"] = Vector2i(8, 8)
	for tile: String in expected:
		TerrainTextures.lookup(tile)
	TerrainTextures.finish_all()
	for tile: String in expected:
		var gfx := TerrainTextures.peek(tile)
		_check(gfx != null and gfx.layer >= 0 and not gfx.prefer_pbr, tile + " loads its installed texture")
		if gfx == null or gfx.layer < 0 or expected[tile] == Vector2i.ZERO:
			continue
		var size: Vector2i = expected[tile]
		var slots := (TerrainTextures.COLS / size.x) * (TerrainTextures.ROWS / size.y)
		_check(gfx.material == size and gfx.material_count == slots, tile + " uses whole source variants")
		var preview := TerrainTextures.preview_image(tile)
		_check(preview != null and absi(preview.get_width() * size.y - preview.get_height() * size.x) <= size.x,
			tile + " previews one source variant at the correct aspect ratio")


func _source(tile: String, id: String) -> void:
	var src := ModelPacks.tile_source(tile)
	var spec: Dictionary = src.get("spec", {})
	_check(src.get("pack", {}).get("id") == id and spec.get("prefer_pbr") == true
		and float(spec.get("relief_depth", 0.0)) > 0.0, tile + " resolves authored relief")
	var size: Array = spec.get("size", [])
	_check(size.size() == 2 and int(size[0]) == 8 and int(size[1]) == 8, tile + " covers eight tiles per side")
	for channel: String in ["albedo", "normal", "height", "roughness"]:
		var files: Array = src.get("files", []) if channel == "albedo" else src.get("maps", {}).get(channel, [])
		var label := tile + " " + channel
		_check(files.size() == 1, label + " has one map")
		if files.size() == 1:
			var image := ModelPacks.load_image(str(files[0]))
			_check(image != null and image.get_size() == Vector2i(8, 8) * TerrainTextures.PX, label + " matches terrain density")


func _layer(tile: String) -> void:
	var gfx := TerrainTextures.peek(tile)
	_check(gfx != null and gfx.layer >= 0, tile + " loaded into the terrain atlas")
	if gfx == null or gfx.layer < 0:
		return
	_check(not gfx.water and gfx.material == Vector2i(8, 8) and gfx.material_count == 1,
		tile + " resolves as one repeating ground material")
	var pbr: PackedVector4Array = Visuals.terrain_material().get_shader_parameter(&"tile_pbr")
	var meta := pbr[gfx.layer]
	_check(gfx.prefer_pbr and meta.x >= 0.0 and int(meta.y) == 7 and meta.z > 0.0 and meta.w > 0.0,
		tile + " binds normals, height and roughness")
	# Built surfaces use the same authored relief even if they do not spread onto neighbours.
	var depth := float(ModelPacks.tile_source(tile).get("spec", {}).get("relief_depth", 0.0))
	var depths: PackedVector4Array = Visuals.terrain_material().get_shader_parameter(&"tile_depth")
	_check(depth > 0.0 and is_equal_approx(depths[gfx.layer].x, -depth), tile + " traces its packed height field")
