extends SceneTree
## Verifies the 0.3.3 VRAM & CPU height port:
##  1. TextureCompressNative BC5 (compress_bc5, compress_image_bc5) + BC1/BC3 backward compat
##  2. ModelTextures --compress-model-textures (BC1/BC3/BC5, crisp/tiny bypass, disk cache, --native-bc-compress=off)
##  3. Normal shader Z-reconstruction in factorio_material.gdshaderinc & item_pbr.gdshaderinc
##  4. TerrainTextures --compress-pbr-textures (BC3/DXT5, disk cache, _fit_pbr, _plain_pbr_all)
##  5. GroundHeight flat PackedFloat32Array backing (_floats, _at_in_floats, _at3_in_floats, fades, --gh-blocks-slice=off)
##  6. DecorSheetBaker --decor-baker-pool (MMI pool & no idle shrink)
##  7. Switches registry entries
##   godot --headless --audio-driver Dummy --path client -s res://tests/vram_compress_height_test.gd

const NativeLibrary := preload("res://scripts/native_library.gd")
const Switches := preload("res://scripts/switches.gd")
const ModelTextures := preload("res://scripts/world/model_textures.gd")
const TerrainTextures := preload("res://scripts/world/terrain_textures.gd")
const GroundHeight := preload("res://scripts/world/ground_height.gd")
const DecorSheetBaker := preload("res://scripts/world/decor_sheet_baker.gd")
const TestEnv := preload("res://tests/test_env.gd")

var fails := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	TestEnv.isolate("vram-compress-height-test")
	var loaded: bool = NativeLibrary.ensure()
	check(loaded, "NativeLibrary.ensure() succeeds")
	check(ClassDB.class_exists(&"TextureCompressNative"), "TextureCompressNative class is registered")

	_test_switches()
	if ClassDB.class_exists(&"TextureCompressNative"):
		var comp: Object = ClassDB.instantiate(&"TextureCompressNative")
		check(comp != null, "TextureCompressNative instantiates")
		if comp != null:
			_test_bc5_native(comp)
			_test_model_textures(comp)
			_test_terrain_pbr(comp)
	_test_normal_shaders()
	_test_ground_height_flat()
	_test_decor_baker_pool()

	print("VRAM COMPRESS HEIGHT FAILS: %d" % fails)
	TestEnv.clean()
	quit(1 if fails > 0 else 0)


func _test_switches() -> void:
	for sw: String in ["--compress-model-textures", "--compress-pbr-textures", "--decor-baker-pool"]:
		check(Switches.REGISTRY.has(sw), "Switches.REGISTRY has %s" % sw)
	check(GroundHeight.blocks_slice == Switches.on("--gh-blocks-slice", GroundHeight.native_apply),
		"GroundHeight.blocks_slice follows --gh-native-apply default (%s, native_apply=%s)" % [GroundHeight.blocks_slice, GroundHeight.native_apply])
	check(ModelTextures.compress_textures, "--compress-model-textures defaults to on")
	check(TerrainTextures.compress_pbr, "--compress-pbr-textures defaults to on")
	check(DecorSheetBaker.baker_pool, "--decor-baker-pool defaults to on")


func _test_bc5_native(comp: Object) -> void:
	check(int(comp.call(&"version")) >= 1, "TextureCompressNative.version() >= 1")

	# Backward compatibility for BC1/BC3/compress_image.
	var src := Image.create(16, 16, false, Image.FORMAT_RGBA8)
	src.fill(Color(0.25, 0.75, 0.5, 0.8))
	var bc1_img: Image = comp.call(&"compress_image", src, false, true) as Image
	var bc3_img: Image = comp.call(&"compress_image", src, true, true) as Image
	check(bc1_img != null and bc1_img.get_format() == Image.FORMAT_DXT1 and bc1_img.has_mipmaps(),
		"compress_image(false) backward-compatible DXT1")
	check(bc3_img != null and bc3_img.get_format() == Image.FORMAT_DXT5 and bc3_img.has_mipmaps(),
		"compress_image(true) backward-compatible DXT5")

	# Raw BC5 byte compression + mipmap chain size (16 bytes/block, same as two-block BC3).
	var w := 16
	var h := 16
	var rgba := PackedByteArray()
	rgba.resize(w * h * 4)
	for y in h:
		for x in w:
			var idx := (y * w + x) * 4
			rgba[idx] = clampi(x * 16, 0, 255)
			rgba[idx + 1] = clampi(y * 16, 0, 255)
			rgba[idx + 2] = 255
			rgba[idx + 3] = 255
	var exp_mips: int = int(comp.call(&"expected_size", w, h, true, true))
	var exp_nomips: int = int(comp.call(&"expected_size", w, h, true, false))
	var bc5_mips: PackedByteArray = comp.call(&"compress_bc5", rgba, w, h, true)
	var bc5_nomips: PackedByteArray = comp.call(&"compress_bc5", rgba, w, h, false)
	check(bc5_mips.size() == exp_mips, "compress_bc5 with mips matches expected size (%d == %d)" % [bc5_mips.size(), exp_mips])
	check(bc5_nomips.size() == exp_nomips, "compress_bc5 without mips matches expected size (%d == %d)" % [bc5_nomips.size(), exp_nomips])

	# compress_image_bc5 on RGBA8, RGB8, and non-multiple-of-4 dimensions.
	var norm_img := Image.create_from_data(w, h, false, Image.FORMAT_RGBA8, rgba)
	var bc5_img: Image = comp.call(&"compress_image_bc5", norm_img, true) as Image
	check(bc5_img != null and bc5_img.get_format() == Image.FORMAT_RGTC_RG and bc5_img.has_mipmaps(),
		"compress_image_bc5 produces mipmapped Image.FORMAT_RGTC_RG")
	if bc5_img != null:
		var dec := bc5_img.duplicate() as Image
		check(dec.decompress() == OK, "BC5 image decompresses cleanly")
		var max_err := 0
		for y in h:
			for x in w:
				var c := dec.get_pixel(x, y)
				var dr := absi(roundi(c.r * 255.0) - clampi(x * 16, 0, 255))
				var dg := absi(roundi(c.g * 255.0) - clampi(y * 16, 0, 255))
				max_err = maxi(max_err, maxi(dr, dg))
		check(max_err <= 8, "BC5 R/G gradient round-trip error small (max_err=%d)" % max_err)

	var rgb_norm := Image.create(12, 10, false, Image.FORMAT_RGB8)
	rgb_norm.fill(Color(0.5, 0.75, 1.0))
	var bc5_rgb: Image = comp.call(&"compress_image_bc5", rgb_norm, true) as Image
	check(bc5_rgb != null and bc5_rgb.get_format() == Image.FORMAT_RGTC_RG and bc5_rgb.get_width() == 12 and bc5_rgb.get_height() == 10,
		"compress_image_bc5 handles RGB8 and non-multiple-of-4 (12x10)")

	var empty_bc5: Image = comp.call(&"compress_image_bc5", Image.new(), true) as Image
	check(empty_bc5 == null, "compress_image_bc5 returns null on empty image")


func _make_png_pic(w: int, h: int, fill: Color, has_alpha: bool) -> Array:
	var fmt := Image.FORMAT_RGBA8 if has_alpha else Image.FORMAT_RGB8
	var img := Image.create(w, h, false, fmt)
	img.fill(fill)
	return [img.save_png_to_buffer(), "image/png"]


func _test_model_textures(comp: Object) -> void:
	var saved_args := Switches.args()
	var was_comp := ModelTextures.compress_textures
	var was_share := ModelTextures.share
	var was_cache := ModelTextures.disk_cache

	Switches.set_test_args(PackedStringArray(["--native-bc-compress=force", "--compress-model-textures=on"]))
	ModelTextures.refresh_compress_mode()
	ModelTextures.share = true
	ModelTextures.disk_cache = true
	ModelTextures._shared.clear()

	# Opaque smooth -> DXT1
	var opaque_pic := _make_png_pic(16, 16, Color(0.8, 0.3, 0.2, 1.0), false)
	var opaque_tex := ModelTextures._made(opaque_pic, false, false)
	check(opaque_tex != null and opaque_tex.get_image().get_format() == Image.FORMAT_DXT1,
		"ModelTextures smooth opaque compresses to DXT1")

	# Transparent smooth -> DXT5
	var alpha_pic := _make_png_pic(16, 16, Color(0.2, 0.6, 0.9, 0.5), true)
	var alpha_tex := ModelTextures._made(alpha_pic, false, false)
	check(alpha_tex != null and alpha_tex.get_image().get_format() == Image.FORMAT_DXT5,
		"ModelTextures smooth alpha compresses to DXT5")

	# Normal smooth -> RGTC_RG (BC5)
	var norm_pic := _make_png_pic(16, 16, Color(0.5, 0.7, 1.0, 1.0), false)
	var norm_tex := ModelTextures._made(norm_pic, false, true)
	check(norm_tex != null and norm_tex.get_image().get_format() == Image.FORMAT_RGTC_RG,
		"ModelTextures smooth normal compresses to RGTC_RG (BC5)")
	check(norm_tex != null and norm_tex.has_meta(ModelTextures.SMALL_META),
		"ModelTextures compressed normal preserves SMALL_META")

	# Crisp -> stays uncompressed
	var crisp_tex := ModelTextures._made(opaque_pic, true, false)
	check(crisp_tex != null and not crisp_tex.get_image().is_compressed(),
		"ModelTextures crisp picture stays uncompressed")

	# Tiny (< 4x4) -> stays uncompressed
	var tiny_pic := _make_png_pic(2, 2, Color(0.5, 0.5, 1.0, 1.0), false)
	var tiny_tex := ModelTextures._made(tiny_pic, false, false)
	check(tiny_tex != null and not tiny_tex.get_image().is_compressed(),
		"ModelTextures <4x4 picture stays uncompressed")

	# Disk cache round-trip for BC1, BC3, BC5
	ModelTextures._shared.clear()
	var hits0 := ModelTextures.cache_hits
	var opaque_cached := ModelTextures._made(opaque_pic, false, false)
	var alpha_cached := ModelTextures._made(alpha_pic, false, false)
	var norm_cached := ModelTextures._made(norm_pic, false, true)
	check(ModelTextures.cache_hits == hits0 + 3, "ModelTextures disk cache hits for BC1, BC3, BC5")
	check(opaque_cached != null and opaque_cached.get_image().get_format() == Image.FORMAT_DXT1,
		"ModelTextures disk cache round-trips DXT1")
	check(alpha_cached != null and alpha_cached.get_image().get_format() == Image.FORMAT_DXT5,
		"ModelTextures disk cache round-trips DXT5")
	check(norm_cached != null and norm_cached.get_image().get_format() == Image.FORMAT_RGTC_RG,
		"ModelTextures disk cache round-trips RGTC_RG")

	# --native-bc-compress=on (default editor path) & =off fallback
	Switches.set_test_args(PackedStringArray(["--native-bc-compress=on", "--compress-model-textures=on"]))
	ModelTextures.refresh_compress_mode()
	ModelTextures._shared.clear()
	var ed_norm := ModelTextures._made(norm_pic, false, true)
	check(ed_norm != null and ed_norm.get_image().get_format() == Image.FORMAT_RGTC_RG,
		"ModelTextures normal in editor/on path produces RGTC_RG (BC5)")

	Switches.set_test_args(PackedStringArray(["--native-bc-compress=off", "--compress-model-textures=on"]))
	ModelTextures.refresh_compress_mode()
	check(not ModelTextures._use_native_bc() and ModelTextures._native_compressor_instance() == null,
		"--native-bc-compress=off disables ModelTextures native compressor")

	# --compress-model-textures=off ignores compressed cache and stays uncompressed
	Switches.set_test_args(PackedStringArray(["--native-bc-compress=force", "--compress-model-textures=off"]))
	ModelTextures.refresh_compress_mode()
	ModelTextures._shared.clear()
	var hits1 := ModelTextures.cache_hits
	var off_opaque := ModelTextures._made(opaque_pic, false, false)
	var off_norm := ModelTextures._made(norm_pic, false, true)
	check(ModelTextures.cache_hits == hits1, "--compress-model-textures=off skips compressed disk cache")
	check(off_opaque != null and not off_opaque.get_image().is_compressed(),
		"--compress-model-textures=off keeps albedo uncompressed")
	check(off_norm != null and not off_norm.get_image().is_compressed(),
		"--compress-model-textures=off keeps normal uncompressed")

	# Real PBR fixture via ModelTextures.prepare (albedo + ORM + normal)
	Switches.set_test_args(PackedStringArray(["--native-bc-compress=force", "--compress-model-textures=on"]))
	ModelTextures.refresh_compress_mode()
	ModelTextures._shared.clear()
	ModelTextures.disk_cache = false
	var glb_path := ProjectSettings.globalize_path("res://tests/fixtures/metal_box_paint.glb")
	if FileAccess.file_exists(glb_path):
		var doc := GLTFDocument.new()
		var state := GLTFState.new()
		if doc.append_from_file(glb_path, state) == OK:
			check(ModelTextures.prepare(glb_path, state, true), "ModelTextures.prepare on PBR fixture succeeds")
			for m in state.get_materials():
				var base := m as BaseMaterial3D
				if base == null:
					continue
				if base.albedo_texture != null and base.albedo_texture.get_width() >= 4:
					check(base.albedo_texture.get_image().get_format() in [Image.FORMAT_DXT1, Image.FORMAT_DXT5],
						"PBR fixture albedo compressed to DXT1/DXT5")
				if base.normal_texture != null and base.normal_texture.get_width() >= 4:
					check(base.normal_texture.get_image().get_format() == Image.FORMAT_RGTC_RG,
						"PBR fixture normal_texture compressed to RGTC_RG (BC5)")

	Switches.set_test_args(saved_args)
	ModelTextures.refresh_compress_mode()
	ModelTextures.compress_textures = was_comp
	ModelTextures.share = was_share
	ModelTextures.disk_cache = was_cache
	ModelTextures._shared.clear()
	ignore_unused(comp)


func _test_normal_shaders() -> void:
	var fm := FileAccess.get_file_as_string("res://shaders/factorio_material.gdshaderinc")
	var ip := FileAccess.get_file_as_string("res://shaders/item_pbr.gdshaderinc")
	check(fm.contains("raw_nm.b < 0.001") and fm.contains("sqrt(max(0.0, 1.0 - dot(nm.xy, nm.xy)))"),
		"factorio_material.gdshaderinc reconstructs BC5 normal Z")
	check(ip.contains("raw_nm.b < 0.001") and ip.contains("sqrt(max(0.0, 1.0 - dot(nm.xy, nm.xy)))"),
		"item_pbr.gdshaderinc reconstructs BC5 normal Z")


func _test_terrain_pbr(comp: Object) -> void:
	var saved_args := Switches.args()
	var was_cache := TerrainTextures.disk_cache
	var was_pbr := TerrainTextures.compress_pbr

	Switches.set_test_args(PackedStringArray(["--native-bc-compress=force", "--compress-pbr-textures=on"]))
	TerrainTextures.refresh_compress_mode()
	check(TerrainTextures._use_pbr_compress(), "_use_pbr_compress active under on+force")

	var pbr := Image.create(16, 16, false, Image.FORMAT_RGBA8)
	pbr.fill(Color(0.5, 0.5, 0.7, 0.4))
	var comp_pbr := TerrainTextures._compress_pbr_image(pbr)
	check(comp_pbr != null and comp_pbr.get_format() == Image.FORMAT_DXT5 and comp_pbr.has_mipmaps(),
		"TerrainTextures._compress_pbr_image produces mipmapped DXT5 (BC3)")

	# Disk cache round-trip with comp_req=1 and rejection on comp_req=0
	TerrainTextures.disk_cache = true
	var g := TerrainTextures.TileGfx.new()
	g.name = "__test_pbr_bc3__"
	var k_comp := TerrainTextures._pbr_cache_key(g, {}, {}, 1)
	var k_raw := TerrainTextures._pbr_cache_key(g, {}, {}, 0)
	check(k_comp != k_raw, "TerrainTextures PBR cache key distinguishes comp_req 0 vs 1")
	if comp_pbr != null:
		TerrainTextures._write_pbr_cache(g.name, k_comp, comp_pbr, 7)
		var hit := TerrainTextures._read_pbr_cache(g.name, k_comp, 1)
		var miss := TerrainTextures._read_pbr_cache(g.name, k_comp, 0)
		check(hit.size() == 2 and (hit[0] as Image).get_format() == Image.FORMAT_DXT5 and int(hit[1]) == 7,
			"TerrainTextures PBR disk cache round-trips DXT5")
		check(miss.is_empty(), "TerrainTextures PBR disk cache rejects DXT5 when comp_req=0")
		var cpath := ProjectSettings.globalize_path(TerrainTextures._cache_path(g.name + "-pbr", k_comp.sha256_text()))
		if FileAccess.file_exists(cpath):
			DirAccess.remove_absolute(cpath)

	# _fit_pbr, _plain_pbr_all, _pbr_layers_with_room
	var saved_pbr_imgs := TerrainTextures._pbr_images.duplicate()
	var saved_pbr_room := TerrainTextures._pbr_room
	if comp_pbr != null:
		var raw_pbr := Image.create(16, 16, true, Image.FORMAT_RGBA8)
		raw_pbr.fill(Color(0.4, 0.6, 0.8, 0.5))
		TerrainTextures._pbr_images = [comp_pbr, raw_pbr]
		check(TerrainTextures._fit_pbr(1) and TerrainTextures._pbr_images[1].get_format() == Image.FORMAT_DXT5,
			"TerrainTextures._fit_pbr compresses mismatched RGBA8 layer to DXT5")
		TerrainTextures._plain_pbr_all()
		check(TerrainTextures._pbr_images[0].get_format() == Image.FORMAT_RGBA8 and TerrainTextures._pbr_images[1].get_format() == Image.FORMAT_RGBA8 and TerrainTextures._pbr_room == 0,
			"TerrainTextures._plain_pbr_all converts all PBR layers back to RGBA8")

	Switches.set_test_args(PackedStringArray(["--compress-pbr-textures=off"]))
	TerrainTextures.refresh_compress_mode()
	check(not TerrainTextures.compress_pbr and not TerrainTextures._use_pbr_compress(),
		"--compress-pbr-textures=off disables PBR compression")

	TerrainTextures._pbr_images = saved_pbr_imgs
	TerrainTextures._pbr_room = saved_pbr_room
	TerrainTextures.disk_cache = was_cache
	TerrainTextures.compress_pbr = was_pbr
	Switches.set_test_args(saved_args)
	TerrainTextures.refresh_compress_mode()
	ignore_unused(comp)


func _test_ground_height_flat() -> void:
	GroundHeight.clear()
	var w := 8
	var h := 8
	var img := Image.create(w, h, false, Image.FORMAT_RGBF)
	for j in h:
		for i in w:
			img.set_pixel(i, j, Color(float(i + j * 2), float(i) * 0.5, float(j) / float(h), 1.0))
	img.set_meta(&"lift_range", Vector2(0.0, 25.0))
	var img2 := Image.create(w, h, false, Image.FORMAT_RF)
	img2.fill(Color(10.0, 0.0, 0.0, 1.0))
	img2.set_meta(&"lift_range", Vector2(0.0, 10.0))
	img2.set_meta(&"fade_in", 1.0)

	# New default (--gh-native-apply=on): skips GDScript _floats/_prev_floats copy when GroundBlocksNative is active.
	var was_na := GroundHeight.native_apply
	if was_na and GroundHeight._blocks() != null:
		GroundHeight.set_field(img, Vector2(-4.0, -4.0), 1.0)
		GroundHeight.flush()
		check(GroundHeight._floats.is_empty() and GroundHeight._channels == 3,
			"GroundHeight (--gh-native-apply=on) skips _floats for RGBF (%d floats, ch=%d)" % [GroundHeight._floats.size(), GroundHeight._channels])
		var nat_mid := GroundHeight.at(-3.0, -3.0)
		var nat_at3 := GroundHeight.at3(-3.0, -3.0)
		var nat_oob := GroundHeight.at3(100.0, 100.0)
		check(is_equal_approx(nat_mid, 1.5) and is_equal_approx(nat_at3.x, 1.5) and is_equal_approx(nat_at3.y, 0.25) and is_equal_approx(nat_at3.z, 0.0625) and nat_oob == Vector3.ZERO,
			"GroundHeight (--gh-native-apply=on) at/at3 accurate without _floats (at=%f, at3=%s)" % [nat_mid, nat_at3])
		GroundHeight.set_field(img2, Vector2(-4.0, -4.0), 1.0)
		GroundHeight.flush()
		check(GroundHeight.fading() and GroundHeight._prev_floats.is_empty() and GroundHeight._prev_channels == 3 and GroundHeight._channels == 1 and GroundHeight._floats.is_empty(),
			"GroundHeight (--gh-native-apply=on) fade tracks channels without copying _floats/_prev_floats")
		GroundHeight._end_fade()
		GroundHeight.clear()

	# Legacy path (--gh-native-apply=off): populates GDScript _floats/_prev_floats for fallback sampling.
	GroundHeight.native_apply = false
	GroundHeight.set_field(img, Vector2(-4.0, -4.0), 1.0)
	GroundHeight.flush()

	check(GroundHeight._floats.size() == w * h * 3 and GroundHeight._channels == 3,
		"GroundHeight._floats populated for RGBF (%d floats, ch=%d)" % [GroundHeight._floats.size(), GroundHeight._channels])

	# Direct _at_in_floats / _at3_in_floats accuracy against texel centers & midpoints
	var c00 := GroundHeight._at3_in_floats(GroundHeight._floats, 3, Vector2(-4.0, -4.0), 1.0, Vector2i(w, h), -3.5, -3.5)
	check(is_equal_approx(c00.x, 0.0) and is_equal_approx(c00.y, 0.0) and is_equal_approx(c00.z, 0.0),
		"GroundHeight._at3_in_floats exact at texel (0,0) center")
	var mid := GroundHeight._at3_in_floats(GroundHeight._floats, 3, Vector2(-4.0, -4.0), 1.0, Vector2i(w, h), -3.0, -3.0)
	# Average of (0,0), (1,0), (0,1), (1,1): r=(0+1+2+3)/4=1.5, g=(0+0.5+0+0.5)/4=0.25, b=(0+0+1/8+1/8)/4=0.0625
	check(is_equal_approx(mid.x, 1.5) and is_equal_approx(mid.y, 0.25) and is_equal_approx(mid.z, 0.0625),
		"GroundHeight._at3_in_floats bilinear midpoint accurate (%s)" % [mid])
	var oob := GroundHeight._at3_in_floats(GroundHeight._floats, 3, Vector2(-4.0, -4.0), 1.0, Vector2i(w, h), 100.0, 100.0)
	check(oob == Vector3.ZERO, "GroundHeight._at3_in_floats out-of-bounds returns ZERO")

	var at_mid := GroundHeight.at(-3.0, -3.0)
	var at3_mid := GroundHeight.at3(-3.0, -3.0)
	check(is_equal_approx(at_mid, 1.5) and is_equal_approx(at3_mid.x, 1.5) and is_equal_approx(at3_mid.y, 0.25),
		"GroundHeight.at/at3 match expected height (at=%f, at3=%s)" % [at_mid, at3_mid])

	# Fade tracking (_prev_floats / _end_fade / clear)
	GroundHeight.set_field(img2, Vector2(-4.0, -4.0), 1.0)
	GroundHeight.flush()
	check(GroundHeight.fading() and not GroundHeight._prev_floats.is_empty() and GroundHeight._prev_channels == 3,
		"GroundHeight fade preserves _prev_floats and _prev_channels")
	check(GroundHeight._channels == 1 and GroundHeight._floats.size() == w * h,
		"GroundHeight fade updates _floats and _channels for new RF field")
	GroundHeight._end_fade()
	check(GroundHeight._prev_floats.is_empty(), "GroundHeight._end_fade clears _prev_floats")
	GroundHeight.clear()
	check(GroundHeight._floats.is_empty() and not GroundHeight.is_on(), "GroundHeight.clear empties _floats")
	GroundHeight.native_apply = was_na


func _test_decor_baker_pool() -> void:
	check(DecorSheetBaker.DEFAULT_VIEWPORT_SIZE == 1024, "DecorSheetBaker DEFAULT_VIEWPORT_SIZE == 1024")
	var baker := DecorSheetBaker.new()
	var root := Node3D.new()
	baker._bake_root = root
	var mmi := MultiMeshInstance3D.new()
	var mm := MultiMesh.new()
	mm.mesh = BoxMesh.new()
	mm.instance_count = 1
	mmi.multimesh = mm
	mmi.visible = true
	root.add_child(mmi)
	baker._mmi_pool.append(mmi)
	baker._clear_bake_root()
	check(not mmi.visible and mmi.multimesh.instance_count == 0 and mmi.multimesh.mesh == null and mmi.get_parent() == root,
		"DecorSheetBaker._clear_bake_root pools and resets MultiMeshInstance3D without freeing")
	root.free()
	baker.free()
	_test_decor_bake_overlap()


## --decor-bake-overlap: the baker takes the next chunk while a readback is out, two at most, and a later
## result doesn't throw an earlier one away.
func _test_decor_bake_overlap() -> void:
	check(not DecorSheetBaker.overlap, "--decor-bake-overlap defaults to off")
	var baker := DecorSheetBaker.new()
	var done: Array = []
	var on_done := func(c: Vector2i, _gen: int, _size: int, _tex: ImageTexture, _empty: bool) -> void:
		done.append(c)
	for i in 2:
		baker._token += 1
		baker._active_chunk = Vector2i(i, 0)
		baker._state = DecorSheetBaker.STATE_WAIT_READBACK
		baker._fly()
		check(baker.is_idle() == (i == 0), "free after one readback asked for, full after two (%d)" % i)
	check(baker.busy() and baker.has_pending(Vector2i(0, 0)) and baker.has_pending(Vector2i(1, 0)),
		"readbacks on their way count as pending")
	DecorSheetBaker._push_empty(baker._token, baker._inbox)
	baker._poll_flying(on_done)
	DecorSheetBaker._push_empty(baker._token - 1, baker._inbox)
	baker._poll_flying(on_done)
	check(done == [Vector2i(1, 0), Vector2i(0, 0)] and not baker.busy() and baker.is_idle(),
		"both readbacks finish, the later one first: %s" % [done])
	baker.free()


func ignore_unused(_v: Variant) -> void:
	pass
