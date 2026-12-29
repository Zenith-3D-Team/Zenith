extends SceneTree
## Verifies concrete / refined-concrete / hazard-concrete POM fixes:
## 1. Staged commit populates `tile_depth` & `tile_depth_src` immediately on first commit (no `_staged` vs `_gfx` race).
## 2. Concrete & refined-concrete use crisp seam depths/thresholds and `crisp` flag.
## 3. Hazard concrete variants drive height sampling from unpainted concrete/refined-concrete (and skip POM if missing).
## 4. `--concrete-pom=old` restores previous depths/thresholds and disables hazard POM.
##
## Run headless:
##   godot --headless --audio-driver Dummy --path client --log-file <abs> -s res://tests/terrain_concrete_pom_test.gd

const TerrainTextures := preload("res://scripts/world/terrain_textures.gd")
const Visuals := preload("res://scripts/world/visuals.gd")
const Switches := preload("res://scripts/switches.gd")
const JobPool := preload("res://scripts/world/job_pool.gd")
const ItemIcons := preload("res://scripts/world/item_icons.gd")
const TestEnv := preload("res://tests/test_env.gd")

var _fails := 0
var _checks := 0


func _check(ok: bool, what: String) -> void:
	_checks += 1
	if not ok:
		_fails += 1
		print("FAIL: ", what)


func _dummy_gfx(tile_name: String, mat_size := Vector2i(8, 8), mat_count := 8) -> TerrainTextures.TileGfx:
	var g := TerrainTextures.TileGfx.new()
	g.name = tile_name
	g.name_hash = tile_name.hash()
	g.material = mat_size
	g.material_count = mat_count
	g.surface = TerrainTextures.surface_code(TerrainTextures.surface_of(tile_name))
	return g


func _dummy_image() -> Image:
	var im := Image.create_empty(16, 16, false, Image.FORMAT_RGBA8)
	im.fill(Color(0.5, 0.5, 0.5, 1.0))
	return im


func _stage_publish(tile_name: String, mat_size := Vector2i(8, 8), mat_count := 8) -> TerrainTextures.TileGfx:
	var g := _dummy_gfx(tile_name, mat_size, mat_count)
	var task := JobPool.task(func(): return 0, JobPool.FAR, "", null, "tex")
	var holder: Array = [_dummy_image(), null, 0, 1.0, 1.0]
	TerrainTextures._pending[tile_name] = [task, g, holder]
	TerrainTextures._publish(tile_name, task, holder)
	return g


func _reset_textures() -> void:
	TerrainTextures._reload_all()
	TerrainTextures._changed = false
	TerrainTextures.relook = false


func _initialize() -> void:
	TestEnv.isolate("terrain-concrete-pom-test")
	var upload_was := TerrainTextures.upload_thread
	var cap_was := TerrainTextures.layer_cap
	var args_was := Switches.args().duplicate()

	_test_depth_tables_and_switch()
	_test_staged_first_commit_sync_cap()
	_test_staged_first_commit_async_upload()
	_test_hazard_missing_and_mismatched_source()
	_test_paint_before_packed_slab()
	_test_old_switch_commit()
	_test_shader_uniforms()
	_test_slab_elevations()
	_test_factorio_install_tiles()

	TerrainTextures.upload_thread = upload_was
	TerrainTextures.layer_cap = cap_was
	Switches.set_test_args(args_was)
	Switches.reset_cache()
	_reset_textures()
	JobPool.quit()
	TestEnv.clean()
	print("TERRAIN CONCRETE POM: %d checks, %d failed" % [_checks, _fails])
	quit(1 if _fails > 0 else 0)


func _test_depth_tables_and_switch() -> void:
	Switches.set_test_args(PackedStringArray())
	_check(not TerrainTextures.concrete_pom_old(), "default: --concrete-pom=old is false")
	var dc := TerrainTextures.depth_of("concrete")
	var drc := TerrainTextures.depth_of("refined-concrete")
	var dhcl := TerrainTextures.depth_of("hazard-concrete-left")
	var dhcr := TerrainTextures.depth_of("hazard-concrete-right")
	var drhcl := TerrainTextures.depth_of("refined-hazard-concrete-left")
	var drhcr := TerrainTextures.depth_of("refined-hazard-concrete-right")
	var dsp := TerrainTextures.depth_of("stone-path")
	_check(dc.x >= 0.03 and dc.x < TerrainTextures.PAVING_RISE["concrete"] and dc.z - dc.y >= 0.4,
		"concrete recess stays inside the slab and has a gradual shoulder: %s" % dc)
	_check(drc.x >= 0.026 and drc.x < dc.x and drc.x < TerrainTextures.PAVING_RISE["refined-concrete"]
		and drc.y > dc.y and drc.z - drc.y >= 0.35, "refined concrete has shallower joints: %s" % drc)
	_check(dhcl == dc and dhcr == dc, "hazard-concrete-left/right match concrete depth: %s / %s" % [dhcl, dhcr])
	_check(drhcl == drc and drhcr == drc, "refined-hazard-concrete-left/right match refined-concrete depth: %s / %s" % [drhcl, drhcr])
	_check(is_equal_approx(dsp.x, 0.045), "stone-path depth unchanged: %s" % dsp)
	var dfc := TerrainTextures.depth_of("frozen-concrete")
	var dfrc := TerrainTextures.depth_of("frozen-refined-concrete")
	var dfhc := TerrainTextures.depth_of("frozen-hazard-concrete-left")
	var dfrhc := TerrainTextures.depth_of("frozen-refined-hazard-concrete-right")
	_check(dfc.y >= 0.50 and dfrc.y >= 0.50 and dfhc == dfc and dfrhc == dfrc,
		"frozen concrete variants have measured icy thresholds and matching hazard depths: %s / %s" % [dfc, dfrc])
	var ground_tiles := [
		"frozen-stone-path", "frozen-foundation", "foundation", "space-platform-foundation",
		"ice-platform", "landfill", "nuclear-ground",
		"fulgoran-paving", "fulgoran-machinery", "fulgoran-conduit", "fulgoran-walls",
		"fulgoran-rock", "fulgoran-dunes", "fulgoran-dust", "fulgoran-sand", "oil-sand",
		"volcanic-ash-cracks", "volcanic-ash-flats", "volcanic-ash-soil", "volcanic-ash-dark",
		"volcanic-ash-light", "volcanic-cracks", "volcanic-cracks-warm", "volcanic-cracks-hot",
		"volcanic-folds", "volcanic-folds-flat", "volcanic-jagged-ground", "volcanic-pumice-stones",
		"volcanic-smooth-stone", "volcanic-soil-dark", "volcanic-soil-light",
		"artificial-yumako-soil", "artificial-jellynut-soil", "overgrowth-yumako-soil",
		"overgrowth-jellynut-soil", "natural-yumako-soil", "natural-jellynut-soil",
		"highland-dark-rock", "highland-yellow-rock", "midland-cracked-lichen",
		"midland-turquoise-bark", "midland-yellow-crust", "lowland-dead-skin", "pit-rock",
		"brash-ice", "ice-rough", "ice-smooth", "snow-patchy", "snow-crests", "snow-lumpy",
		"snow-flat", "dust-patchy", "dust-lumpy", "dust-crests", "dust-flat",
		"grass-1", "dry-dirt", "dirt-4", "sand-1", "red-desert-0",
		"modded-custom-cobble",
	]
	for t: String in ground_tiles:
		var dt := TerrainTextures.depth_of(t)
		_check(dt.x > 0.0 and dt.z > dt.y, "ground surface has brightness POM: %s -> %s" % [t, dt])
	var flat_tiles := [
		"out-of-map", "empty-space", "tutorial-grid", "lab-dark-1", "lab-white",
		"water", "deepwater", "water-shallow", "wetland-green-slime", "gleba-deep-lake",
		"oil-ocean-deep", "ammoniacal-ocean", "lava", "lava-hot",
	]
	for ft: String in flat_tiles:
		_check(is_zero_approx(TerrainTextures.depth_of(ft).x), "non-ground/liquid tile stays flat: %s" % ft)
	for ct: String in ["concrete", "refined-concrete", "frozen-concrete", "foundation", "frozen-foundation",
			"space-platform-foundation", "fulgoran-paving", "fulgoran-machinery", "fulgoran-conduit", "fulgoran-walls", "ice-platform"]:
		_check(TerrainTextures.is_crisp_depth_tile(ct), "built slab/plate floor uses crisp POM: %s" % ct)
	for st: String in ["stone-path", "frozen-stone-path", "grass-1", "dirt-4", "volcanic-cracks", "snow-flat", "sand-1"]:
		_check(not TerrainTextures.is_crisp_depth_tile(st), "stone/natural surface uses smooth POM: %s" % st)
	_check(TerrainTextures.height_source_of("hazard-concrete-left") == "concrete"
		and TerrainTextures.height_source_of("hazard-concrete-right") == "concrete",
		"hazard-concrete height source is concrete")
	_check(TerrainTextures.height_source_of("refined-hazard-concrete-left") == "refined-concrete"
		and TerrainTextures.height_source_of("refined-hazard-concrete-right") == "refined-concrete",
		"refined-hazard-concrete height source is refined-concrete")
	_check(TerrainTextures.height_source_of("frozen-hazard-concrete-left") == "frozen-concrete"
		and TerrainTextures.height_source_of("frozen-refined-hazard-concrete-right") == "frozen-refined-concrete",
		"frozen hazard variants resolve to frozen concrete height sources")
	_check(TerrainTextures.height_source_of("concrete") == "" and TerrainTextures.height_source_of("stone-path") == "",
		"unpainted concrete and stone-path use own height source")

	Switches.set_test_args(PackedStringArray(["--ground-depth=old"]))
	_check(TerrainTextures.ground_depth_old(), "--ground-depth=old enabled")
	_check(is_equal_approx(TerrainTextures.depth_of("concrete").x, 0.035)
		and is_equal_approx(TerrainTextures.depth_of("concrete").y, 0.26),
		"--ground-depth=old restores previous concrete depth/lo")
	_check(is_equal_approx(TerrainTextures.depth_of("refined-concrete").x, 0.028)
		and is_equal_approx(TerrainTextures.depth_of("refined-concrete").y, 0.28),
		"--ground-depth=old restores previous refined-concrete depth/lo")
	_check(is_zero_approx(TerrainTextures.depth_of("nuclear-ground").x)
		and is_zero_approx(TerrainTextures.depth_of("volcanic-cracks").x)
		and is_zero_approx(TerrainTextures.depth_of("space-platform-foundation").x)
		and is_zero_approx(TerrainTextures.depth_of("modded-custom-cobble").x),
		"--ground-depth=old zeroes Space Age, nuclear-ground, and unlisted tiles")
	_check(not TerrainTextures.is_crisp_depth_tile("foundation") and TerrainTextures.is_crisp_depth_tile("concrete"),
		"--ground-depth=old keeps crisp flag on concrete only")

	Switches.set_test_args(PackedStringArray(["--concrete-pom=old"]))
	_check(TerrainTextures.concrete_pom_old(), "--concrete-pom=old enabled")
	_check(is_equal_approx(TerrainTextures.depth_of("concrete").x, 0.012)
		and is_equal_approx(TerrainTextures.depth_of("concrete").y, 0.52),
		"--concrete-pom=old restores concrete old depth/lo")
	_check(is_equal_approx(TerrainTextures.depth_of("refined-concrete").x, 0.008)
		and is_equal_approx(TerrainTextures.depth_of("refined-concrete").y, 0.58),
		"--concrete-pom=old restores refined-concrete old depth/lo")
	_check(is_zero_approx(TerrainTextures.depth_of("hazard-concrete-left").x)
		and is_zero_approx(TerrainTextures.depth_of("refined-hazard-concrete-right").x),
		"--concrete-pom=old zeroes hazard concrete depth")
	_check(TerrainTextures.height_source_of("hazard-concrete-left") == "",
		"--concrete-pom=old clears hazard height source")
	_check(is_equal_approx(TerrainTextures.depth_of("stone-path").x, 0.045),
		"--concrete-pom=old leaves stone-path unchanged")


func _check_staged_commit_variants(use_upload_thread: bool, cap: int, label: String) -> void:
	Switches.set_test_args(PackedStringArray())
	_reset_textures()
	TerrainTextures.upload_thread = use_upload_thread
	TerrainTextures.layer_cap = cap
	var names := [
		"concrete",
		"hazard-concrete-left",
		"hazard-concrete-right",
		"refined-concrete",
		"refined-hazard-concrete-left",
		"refined-hazard-concrete-right",
	]
	var gfx := {}
	for n: String in names:
		var g := _stage_publish(n)
		gfx[n] = g
		_check(TerrainTextures._staged.has(n) and not TerrainTextures._gfx.has(n),
			"%s: %s starts staged before commit()" % [label, n])
	TerrainTextures.commit(true)

	var mat := Visuals.terrain_material()
	var shore := Visuals.terrain_shore_material()
	var depths: PackedVector4Array = mat.get_shader_parameter(&"tile_depth")
	var srcs: PackedVector4Array = mat.get_shader_parameter(&"tile_depth_src")
	var shore_depths: PackedVector4Array = shore.get_shader_parameter(&"tile_depth")
	var shore_srcs: PackedVector4Array = shore.get_shader_parameter(&"tile_depth_src")
	_check(depths.size() == TerrainTextures.MAX_LAYERS and srcs.size() == TerrainTextures.MAX_LAYERS,
		"%s: tile_depth and tile_depth_src sized to MAX_LAYERS" % label)

	var gc: TerrainTextures.TileGfx = gfx["concrete"]
	var grc: TerrainTextures.TileGfx = gfx["refined-concrete"]
	for n: String in names:
		var g: TerrainTextures.TileGfx = gfx[n]
		var exp_d := TerrainTextures.depth_of(n)
		var got_d: Vector4 = depths[g.layer]
		_check(is_equal_approx(got_d.x, exp_d.x) and is_equal_approx(got_d.y, exp_d.y)
			and is_equal_approx(got_d.z, exp_d.z) and is_equal_approx(got_d.w, 8.0),
			"%s: %s tile_depth populated on first staged commit (%s)" % [label, n, got_d])
		_check(shore_depths[g.layer] == got_d, "%s: %s shore tile_depth synced" % [label, n])
		_check(srcs[g.layer].y == 2.0 and shore_srcs[g.layer].y == 2.0,
			"%s: %s uses concrete tracing inland and by water" % [label, n])

	_check(int(round(srcs[gc.layer].x)) == gc.layer + 1 and srcs[gc.layer].y > 0.5,
		"%s: concrete uses own layer + crisp flag (%s)" % [label, srcs[gc.layer]])
	_check(int(round(srcs[grc.layer].x)) == grc.layer + 1 and srcs[grc.layer].y > 0.5,
		"%s: refined-concrete uses own layer + crisp flag (%s)" % [label, srcs[grc.layer]])
	for hn: String in ["hazard-concrete-left", "hazard-concrete-right"]:
		var hg: TerrainTextures.TileGfx = gfx[hn]
		_check(int(round(srcs[hg.layer].x)) == gc.layer + 1 and srcs[hg.layer].y > 0.5,
			"%s: %s samples height from concrete layer %d (%s)" % [label, hn, gc.layer, srcs[hg.layer]])
		_check(shore_srcs[hg.layer] == srcs[hg.layer], "%s: %s shore tile_depth_src synced" % [label, hn])
	for rhn: String in ["refined-hazard-concrete-left", "refined-hazard-concrete-right"]:
		var rhg: TerrainTextures.TileGfx = gfx[rhn]
		_check(int(round(srcs[rhg.layer].x)) == grc.layer + 1 and srcs[rhg.layer].y > 0.5,
			"%s: %s samples height from refined-concrete layer %d (%s)" % [label, rhn, grc.layer, srcs[rhg.layer]])


func _test_staged_first_commit_sync_cap() -> void:
	_check_staged_commit_variants(false, 1, "staged-update-layer")


func _test_staged_first_commit_async_upload() -> void:
	_check_staged_commit_variants(true, 1, "staged-upload-thread")


func _test_hazard_missing_and_mismatched_source() -> void:
	Switches.set_test_args(PackedStringArray())
	_reset_textures()
	TerrainTextures.upload_thread = true
	TerrainTextures.layer_cap = 1

	# 1. Hazard committed BEFORE unpainted concrete is published: must skip POM (-1) rather than carve stripes.
	var gh := _stage_publish("hazard-concrete-left")
	TerrainTextures.commit(true)
	var depths: PackedVector4Array = Visuals.terrain_material().get_shader_parameter(&"tile_depth")
	var srcs: PackedVector4Array = Visuals.terrain_material().get_shader_parameter(&"tile_depth_src")
	_check(depths[gh.layer].x > 0.02 and srcs[gh.layer].x < -0.5,
		"hazard committed before concrete skips POM cleanly (%s, %s)" % [depths[gh.layer], srcs[gh.layer]])

	# 2. Once concrete commits, hazard immediately switches to concrete's layer.
	var gc := _stage_publish("concrete")
	TerrainTextures.commit(true)
	srcs = Visuals.terrain_material().get_shader_parameter(&"tile_depth_src")
	_check(int(round(srcs[gh.layer].x)) == gc.layer + 1 and srcs[gh.layer].y > 0.5,
		"once concrete commits, hazard switches to concrete height layer (%s)" % srcs[gh.layer])

	# 3. Mismatched block layout (e.g. pack hazard 1x1 vs concrete 8x8): refuses cross-layer sampling.
	var grh := _stage_publish("refined-hazard-concrete-left", Vector2i(1, 1), 1)
	var grc := _stage_publish("refined-concrete", Vector2i(8, 8), 8)
	TerrainTextures.commit(true)
	srcs = Visuals.terrain_material().get_shader_parameter(&"tile_depth_src")
	_check(grc.layer >= 0 and srcs[grh.layer].x < -0.5,
		"mismatched hazard/concrete layout refuses cross-layer height sampling (%s)" % srcs[grh.layer])


func _test_paint_before_packed_slab() -> void:
	# The backing material can occupy a higher index in a staged upload.
	# Paint has no PBR maps of its own and must inherit the same zero plane.
	_reset_textures()
	var names := PackedStringArray(["concrete", ""])
	var info := Color(0, 8, 8, 1)
	var layers := PackedColorArray([info, info])
	var pbr := PackedColorArray([Color(-1, 0, 1, 1), Color(0, 7, 1, 0.6)])
	var slab := Vector4(-0.027, 0.54, 0, 8)
	var depths := PackedVector4Array([Vector4(-0.027, 0.5, 0, 8), slab])
	var params := PackedVector4Array([Vector4(0, 2, 0.032, 0), Vector4(0, 2, 0.032, 0)])
	TerrainTextures._published_layers["concrete"] = 1
	TerrainTextures._apply(layers, PackedFloat32Array([0, 0]), pbr, depths, names, params)
	for mat: ShaderMaterial in [Visuals.terrain_material(), Visuals.terrain_shore_material()]:
		var actual: PackedVector4Array = mat.get_shader_parameter(&"tile_depth")
		var maps: PackedVector4Array = mat.get_shader_parameter(&"tile_pbr")
		_check(actual[0] == slab and actual[1] == slab and maps[0] == maps[1],
			"earlier paint inherits the full slab profile in the same upload")
	depths[0] = Vector4(0.022, 0.29, 0.76, 8)
	depths[1] = Vector4(0.017, 0.29, 0.76, 8)
	params.fill(Vector4(0, 3, 0.032, 0))
	TerrainTextures._apply(layers, PackedFloat32Array([0, 0]), pbr, depths, names, params)
	for mat: ShaderMaterial in [Visuals.terrain_material(), Visuals.terrain_shore_material()]:
		var actual: PackedVector4Array = mat.get_shader_parameter(&"tile_depth")
		var maps: PackedVector4Array = mat.get_shader_parameter(&"tile_pbr")
		_check(actual[0] == depths[1] and maps[0] == maps[1],
			"paint inherits a fitted backing slab's overridden span")
	_reset_textures()


func _test_old_switch_commit() -> void:
	Switches.set_test_args(PackedStringArray(["--concrete-pom=old"]))
	_reset_textures()
	TerrainTextures.upload_thread = true
	TerrainTextures.layer_cap = 1
	var gc := _stage_publish("concrete")
	var grc := _stage_publish("refined-concrete")
	var gh := _stage_publish("hazard-concrete-left")
	TerrainTextures.commit(true)
	var depths: PackedVector4Array = Visuals.terrain_material().get_shader_parameter(&"tile_depth")
	var srcs: PackedVector4Array = Visuals.terrain_material().get_shader_parameter(&"tile_depth_src")
	_check(is_equal_approx(depths[gc.layer].x, 0.012) and is_zero_approx(srcs[gc.layer].x) and is_zero_approx(srcs[gc.layer].y),
		"--concrete-pom=old commit sets old concrete depth and legacy sampling")
	_check(is_equal_approx(depths[grc.layer].x, 0.008) and is_zero_approx(srcs[grc.layer].y),
		"--concrete-pom=old commit sets old refined-concrete depth and legacy sampling")
	_check(is_zero_approx(depths[gh.layer].x) and is_zero_approx(srcs[gh.layer].x),
		"--concrete-pom=old commit keeps hazard concrete POM off")


func _test_shader_uniforms() -> void:
	for path: String in ["res://shaders/terrain.gdshader", "res://shaders/terrain_shore.gdshader"]:
		var sh := load(path) as Shader
		var has_depth := false
		var has_src := false
		if sh != null:
			for u: Dictionary in sh.get_shader_uniform_list():
				var uname := str(u.get("name", ""))
				if uname == "tile_depth":
					has_depth = true
				elif uname == "tile_depth_src":
					has_src = true
		_check(sh != null and has_depth and has_src, "%s compiles with tile_depth and tile_depth_src" % path)


func _test_slab_elevations() -> void:
	# Strong dark seams identify the test slabs but must never become pits.
	var atlas := Image.create_empty(2048, 1024, false, Image.FORMAT_RGBA8)
	atlas.fill(Color(0.4, 0.4, 0.4))
	for i in range(1, 24):
		atlas.fill_rect(Rect2i(roundi(i * 512.0 / 24.0) - 1, 0, 2, 512), Color.BLACK)
	var generator := TerrainTextures._tex_gen()
	for refined: bool in [false, true]:
		var depth := TerrainTextures.depth_of("refined-concrete" if refined else "concrete")
		var fitted: Image = generator.call(&"concrete_relief", atlas, refined, depth.x)
		_check(fitted != null and fitted.get_size() == atlas.get_size(), "slab atlas matches the source")
		if fitted == null:
			continue
		var low := 1.0
		var high := 0.0
		var flat := 0
		for x in range(6, 506):
			var h := fitted.get_pixel(x, 16).a
			low = minf(low, h)
			high = maxf(high, h)
			if is_equal_approx(h, fitted.get_pixel(x + 1, 16).a):
				flat += 1
		_check(flat > 450 and low > 0.15 and high - low > 0.3, "level faces at different heights without mortar pits")
		_check(fitted.get_pixel(511, 16).a == fitted.get_pixel(512, 16).a, "variants meet at the reference plane")
		if refined:
			_check(fitted.get_pixel(25, 16).a == fitted.get_pixel(25, 32).a, "tongue stays attached to its panel")


func _test_factorio_install_tiles() -> void:
	if ItemIcons.factorio_data_dir() == "" or TerrainTextures.disabled:
		print("skip Factorio install concrete POM check: no Factorio data dir")
		return
	Switches.set_test_args(PackedStringArray())
	_reset_textures()
	TerrainTextures.lookup("red-refined-concrete")
	TerrainTextures.lookup("hazard-concrete-left")
	TerrainTextures.lookup("refined-hazard-concrete-right")
	TerrainTextures.finish_all()
	var gh := TerrainTextures.peek("hazard-concrete-left")
	var gc := TerrainTextures.peek("concrete")
	var grh := TerrainTextures.peek("refined-hazard-concrete-right")
	var grc := TerrainTextures.peek("refined-concrete")
	_check(gh != null and gc != null and gh.layer >= 0 and gc.layer >= 0,
		"looking up hazard-concrete-left auto-loads unpainted concrete")
	_check(grh != null and grc != null and grh.layer >= 0 and grc.layer >= 0,
		"looking up refined-hazard-concrete-right auto-loads unpainted refined-concrete")
	if gh != null and gc != null and grh != null and grc != null:
		var srcs: PackedVector4Array = Visuals.terrain_material().get_shader_parameter(&"tile_depth_src")
		var pbr: PackedVector4Array = Visuals.terrain_material().get_shader_parameter(&"tile_pbr")
		var gred := TerrainTextures.peek("red-refined-concrete")
		_check(gred != null and gred.layer >= 0, "the red floor has its picture")
		for pair: Array in [[gc, gh], [grc, grh]] + ([[grc, gred]] if gred != null and gred.layer >= 0 else []):
			var slab: int = pair[0].layer
			var paint: int = pair[1].layer
			_check(srcs[slab].y == 3.0 and srcs[paint].y == 3.0 and pbr[slab].x >= 0.0
				and pbr[slab] == pbr[paint], "paint and base share one fitted slab field")
		_check(int(round(srcs[gh.layer].x)) == gc.layer + 1,
			"Factorio hazard-concrete-left points to concrete layer (%s -> %d)" % [srcs[gh.layer], gc.layer])
		_check(int(round(srcs[grh.layer].x)) == grc.layer + 1,
			"Factorio refined-hazard-concrete-right points to refined-concrete layer (%s -> %d)" % [srcs[grh.layer], grc.layer])
