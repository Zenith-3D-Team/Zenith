extends SceneTree
## Unit, parity, edge-case, and benchmark checks for TerrainTexGenNative and ModelAssetsNative.
##   godot --headless --audio-driver Dummy --path client -s res://tests/model_tex_native_test.gd

const ModelSkin := preload("res://scripts/world/model_skin.gd")
const ModelTextures := preload("res://scripts/world/model_textures.gd")
const BeltCaps := preload("res://scripts/world/belt_caps.gd")
const BeltReturn := preload("res://scripts/world/belt_return.gd")
const BeltLods := preload("res://scripts/world/belt_lods.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const TestEnv := preload("res://tests/test_env.gd")

var fails := 0
var checks := 0


func check(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _init() -> void:
	TestEnv.isolate("model-tex-native-test")
	NativeLibrary.ensure()
	check(ClassDB.class_exists(&"TerrainTexGenNative"), "TerrainTexGenNative is registered")
	check(ClassDB.class_exists(&"ModelAssetsNative"), "ModelAssetsNative is registered")
	if fails == 0:
		var tg: RefCounted = ClassDB.instantiate(&"TerrainTexGenNative")
		var ma: RefCounted = ClassDB.instantiate(&"ModelAssetsNative")
		_test_terrain_tex_gen(tg)
		_test_nature_tex_gen(tg)
		_test_model_skin_native(ma)
		_test_model_textures_native(ma)
		_test_belt_lods_native(ma)
		_test_one_source_pictures(ma)
		_test_skin_picture_size(ma)
		_test_belt_lod_stray_corner(ma)
		_test_belt_caps_and_return_native(ma)
		_run_benchmarks(tg, ma)
	print("MODEL TEX NATIVE: %d checks, %d failed" % [checks, fails])
	TestEnv.clean()
	quit(1 if fails > 0 else 0)


func _test_terrain_tex_gen(tg: RefCounted) -> void:
	check(int(tg.call(&"version")) == 1, "TerrainTexGenNative version == 1")

	# pack_pbr_rgba8: normal flip_x/flip_y + roughness + height + defaults
	var n_bytes := PackedByteArray([10, 20, 255, 255, 200, 100, 255, 255])
	var h_bytes := PackedByteArray([55, 55, 55, 255, 190, 190, 190, 255])
	var r_bytes := PackedByteArray([11, 11, 11, 255, 222, 222, 222, 255])
	var pbr: PackedByteArray = tg.call(&"pack_pbr_rgba8", n_bytes, h_bytes, r_bytes, 2, 1, true, false)
	check(pbr.size() == 8 and pbr[0] == 245 and pbr[1] == 20 and pbr[2] == 11 and pbr[3] == 55,
		"pack_pbr_rgba8 pixel 0 flip_x=true")
	check(pbr[4] == 55 and pbr[5] == 100 and pbr[6] == 222 and pbr[7] == 190,
		"pack_pbr_rgba8 pixel 1")
	var pbr_def: PackedByteArray = tg.call(&"pack_pbr_rgba8", PackedByteArray(), h_bytes, PackedByteArray(), 2, 1, false, true)
	check(pbr_def.size() == 8 and pbr_def[0] == 128 and pbr_def[1] == 128 and pbr_def[2] == 255 and pbr_def[3] == 55,
		"pack_pbr_rgba8 defaults when normal/roughness missing")
	var pbr_bad: PackedByteArray = tg.call(&"pack_pbr_rgba8", n_bytes, h_bytes, r_bytes, 0, 1, false, false)
	check(pbr_bad.is_empty(), "pack_pbr_rgba8 rejects zero width")

	# build_pbr_image with mipmaps
	var n_img := Image.create_from_data(2, 1, false, Image.FORMAT_RGBA8, n_bytes)
	var h_img := Image.create_from_data(2, 1, false, Image.FORMAT_RGBA8, h_bytes)
	var pbr_img: Image = tg.call(&"build_pbr_image", n_img, h_img, null, 2, 1, false, true, true) as Image
	check(pbr_img != null and pbr_img.has_mipmaps() and pbr_img.get_width() == 2,
		"build_pbr_image creates mipmapped RGBA8 image")

	# height_to_normal_rgba8: flat vs ramp
	var flat_h := PackedByteArray()
	flat_h.resize(4 * 4 * 4)
	flat_h.fill(128)
	var flat_n: PackedByteArray = tg.call(&"height_to_normal_rgba8", flat_h, 4, 4, 1.0, true)
	check(flat_n.size() == 64 and flat_n[0] == 128 and flat_n[1] == 128 and flat_n[2] == 255 and flat_n[3] == 255,
		"height_to_normal_rgba8 flat height gives straight Z normal")
	var ramp_h := PackedByteArray()
	ramp_h.resize(4 * 4 * 4)
	for y in 4:
		for x in 4:
			var o := (y * 4 + x) * 4
			var v := x * 60
			ramp_h[o] = v
			ramp_h[o + 1] = v
			ramp_h[o + 2] = v
			ramp_h[o + 3] = 255
	var ramp_n: PackedByteArray = tg.call(&"height_to_normal_rgba8", ramp_h, 4, 4, 2.0, false)
	check(ramp_n[(1 * 4 + 1) * 4] < 128 and ramp_n[(1 * 4 + 1) * 4 + 1] == 128,
		"height_to_normal_rgba8 +X ramp tilts normal toward -X")

	# noise_grain_rgba8
	var g1: PackedByteArray = tg.call(&"noise_grain_rgba8", 16, 42, 1.2)
	var g2: PackedByteArray = tg.call(&"noise_grain_rgba8", 16, 42, 1.2)
	var g3: PackedByteArray = tg.call(&"noise_grain_rgba8", 16, 99, 1.2)
	check(g1.size() == 16 * 16 * 4 and g1 == g2 and g1 != g3 and g1[3] == 255,
		"noise_grain_rgba8 deterministic per seed")

	# fill_empty_slots & tile_fill_layer & clamp_template_slot_borders & blit_slots
	var layer := Image.create_empty(4 * 8, 2 * 8, false, Image.FORMAT_RGBA8)
	var sheet := Image.create_empty(8, 8, false, Image.FORMAT_RGBA8)
	sheet.fill(Color(0.2, 0.6, 0.8, 1.0))
	sheet.set_pixel(1, 1, Color(0.9, 0.1, 0.2, 1.0))
	tg.call(&"blit_slots", layer, sheet, PackedInt32Array([0, 0, 8, 8, 0, 0]))
	check(layer.get_pixel(1, 1).is_equal_approx(sheet.get_pixel(1, 1)), "blit_slots copies pixel")
	tg.call(&"clamp_template_slot_borders", layer, 0, 0, 8, true, true, true)
	check(layer.get_pixel(1, 0).is_equal_approx(sheet.get_pixel(1, 1)),
		"clamp_template_slot_borders clamps top edge from row 1")
	tg.call(&"fill_empty_slots", layer, 4, 2, 8)
	check(layer.get_pixel(3 * 8 + 4, 1 * 8 + 4).a > 0.9, "fill_empty_slots fills empty slots")
	var tile_layer := Image.create_empty(4 * 8, 2 * 8, false, Image.FORMAT_RGBA8)
	tg.call(&"blit_slots", tile_layer, sheet, PackedInt32Array([0, 0, 8, 8, 0, 0]))
	tg.call(&"tile_fill_layer", tile_layer, 8, 8, 4, 2, 8)
	check(tile_layer.get_pixel(2 * 8 + 1, 1 * 8 + 1).is_equal_approx(sheet.get_pixel(1, 1)),
		"tile_fill_layer repeats (0,0,bw,bh) across layer")

	# tint_image_rgb & mean_luma
	var tint_img := Image.create_empty(64, 64, false, Image.FORMAT_RGBA8)
	tint_img.fill(Color(0.8, 0.4, 0.2, 0.5))
	var luma_before := float(tg.call(&"mean_luma", tint_img))
	var exp_luma := 0.299 * (204.0 / 255.0) + 0.587 * (102.0 / 255.0) + 0.114 * (51.0 / 255.0)
	check(absf(luma_before - exp_luma) < 1e-4, "mean_luma matches 0.299R+0.587G+0.114B")
	tg.call(&"tint_image_rgb", tint_img, Color(0.5, 0.5, 0.5, 1.0))
	check(absf(tint_img.get_pixel(0, 0).a - 0.5) < 0.01 and absf(tint_img.get_pixel(0, 0).r - 0.4) < 0.01,
		"tint_image_rgb scales RGB and preserves alpha")

	# swamp_layer: the picture shows where its alpha is high, the rest is water, together the wanted average
	var swamp := Image.create_empty(64, 64, false, Image.FORMAT_RGBA8)
	swamp.fill(Color8(60, 90, 40, 40))
	swamp.fill_rect(Rect2i(0, 0, 32, 16), Color8(60, 90, 40, 255))
	tg.call(&"swamp_layer", swamp, Color8(62, 63, 26), 0.44, 0.89)
	var out := swamp.get_pixel(5, 5)
	var wet := swamp.get_pixel(50, 50)
	check(out.g8 > 80 and out.a8 == 255 and wet.a8 == 255, "swamp_layer shows the picture where it is solid: %s" % out)
	check(absf((out.r8 + 7.0 * wet.r8) / 8.0 - 62.0) < 1.5 and absf((out.g8 + 7.0 * wet.g8) / 8.0 - 63.0) < 1.5
		and absf((out.b8 + 7.0 * wet.b8) / 8.0 - 26.0) < 1.5, "swamp_layer averages the wanted colour: %s %s" % [out, wet])


func _test_nature_tex_gen(tg: RefCounted) -> void:
	# box_blur_4f parity
	var arr := PackedFloat32Array()
	arr.resize(4 * 4 * 4)
	for i in 16:
		arr[i * 4] = float(i)
		arr[i * 4 + 3] = 1.0
	var blurred: PackedFloat32Array = tg.call(&"box_blur_4f", arr, 4, 4, 1, true)
	# Row 0 = [0, 1, 2, 3], radius 1 clamped -> [(0+0+1)/3, (0+1+2)/3, (1+2+3)/3, (2+3+3)/3]
	check(absf(blurred[0] - 1.0 / 3.0) < 1e-5 and absf(blurred[4] - 1.0) < 1e-5 and absf(blurred[12] - 8.0 / 3.0) < 1e-5,
		"box_blur_4f matches clamped 1D box blur")

	# build_grain_layer & build_leaf_atlas
	var src := Image.create(64, 64, false, Image.FORMAT_RGBA8)
	for y in 64:
		for x in 64:
			var hi := ((x / 4) + (y / 4)) % 2 == 0
			src.set_pixel(x, y, Color(0.6, 0.5, 0.4, 1.0) if hi else Color(0.3, 0.25, 0.2, 1.0))
	var grain: Image = tg.call(&"build_grain_layer", src, 0, 0, 32, 32, 64, 4, 0.8) as Image
	check(grain != null and grain.get_width() == 64 and grain.get_height() == 64 and grain.has_mipmaps(),
		"build_grain_layer builds mipmapped 64x64 RGBA8 grain")
	var mean_c := Color(0.45, 0.375, 0.3).srgb_to_linear()
	var atlas: Image = tg.call(&"build_leaf_atlas", src, 16, 4, PackedInt32Array([16, 16, 40, 40]),
		Vector3(mean_c.r, mean_c.g, mean_c.b), 0.85, 3, 0.8, 0.8) as Image
	check(atlas != null and atlas.get_width() == 64 and atlas.get_height() == 64 and atlas.has_mipmaps(),
		"build_leaf_atlas builds mipmapped 64x64 leaf atlas")
	check(atlas.get_pixel(0, 0).a < 0.01, "build_leaf_atlas cuts patch corners")
	var bad_atlas: Image = tg.call(&"build_leaf_atlas", src, 16, 4, PackedInt32Array(), Vector3.ONE, 0.85, 3, 0.8, 0.8) as Image
	check(bad_atlas == null, "build_leaf_atlas returns null on empty centres")


func _test_model_skin_native(ma: RefCounted) -> void:
	check(int(ma.call(&"version")) == 1, "ModelAssetsNative version == 1")
	check(absf(float(ma.call(&"skin_frame_rate", 1.0 / 60.0, false)) - 60.0) < 0.01, "skin_frame_rate 60 Hz")
	check(absf(float(ma.call(&"skin_frame_rate", 1.0 / 60.0, true)) - 30.0) < 0.01, "skin_frame_rate old_anim=true -> 30 Hz")

	var packed: PackedFloat32Array = ma.call(&"skin_pack", PackedInt32Array([2, 0, 0, 0]), PackedFloat32Array([0.75, 0.0, 0.0, 0.0]), 1)
	check(packed.size() == 4 and absf(packed[0] - (2.0 + 0.75 * 0.999)) < 1e-4, "skin_pack encodes bone + weight*0.999")
	check(bool(ma.call(&"skin_moves", PackedByteArray([0, 0, 1]), PackedInt32Array([2, 0, 0, 0]), PackedFloat32Array([0.5, 0, 0, 0]), 0)),
		"skin_moves detects moving bone")
	check(not bool(ma.call(&"skin_moves", PackedByteArray([0, 0, 0]), PackedInt32Array([2, 0, 0, 0]), PackedFloat32Array([0.5, 0, 0, 0]), 0)),
		"skin_moves false for static bone")

	# skin_pose mutates arrays in place
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3(1, 0, 0)])
	arr[Mesh.ARRAY_NORMAL] = PackedVector3Array([Vector3(0, 1, 0)])
	arr[Mesh.ARRAY_BONES] = PackedInt32Array([0, 0, 0, 0])
	arr[Mesh.ARRAY_WEIGHTS] = PackedFloat32Array([1.0, 0.0, 0.0, 0.0])
	var xform := Transform3D(Basis.IDENTITY, Vector3(0.0, 2.5, 0.0))
	ma.call(&"skin_pose", arr, [xform])
	var posed_v: Vector3 = (arr[Mesh.ARRAY_VERTEX] as PackedVector3Array)[0]
	check(posed_v.is_equal_approx(Vector3(1.0, 2.5, 0.0)), "skin_pose transforms vertex by rest matrix")

	# skin_bake on baked_box.glb fixture
	var bake := ModelSkin.bake(ProjectSettings.globalize_path("res://tests/fixtures/baked_box.glb"))
	check(bool(bake.get("animated", false)) and bake.get("tex") is ImageTexture and bake.get("image") is Image,
		"ModelSkin.bake works via ModelAssetsNative on baked_box.glb")
	var box := ModelSkin.box_of(bake, AABB(Vector3(-0.5, 0, -0.5), Vector3(1, 1, 1)))
	check(box.size.y >= 1.0, "ModelSkin.box_of returns merged AABB")


func _test_model_textures_native(ma: RefCounted) -> void:
	var img := Image.create(4, 4, false, Image.FORMAT_RGBA8)
	img.fill(Color(0.0, 0.0, 0.0, 1.0))
	img.set_pixel(0, 0, Color(0.5, 0.25, 0.1, 0.5))
	var counts: Array = ma.call(&"tex_pixel_counts", img)
	check(absf(float(counts[0]) - 15.0 / 16.0) < 1e-4 and not bool(counts[1]),
		"tex_pixel_counts counts partial alpha and non-black")

	var black := Image.create(4, 4, false, Image.FORMAT_RGBA8)
	black.fill(Color(0, 0, 0, 1))
	var bcounts: Array = ma.call(&"tex_pixel_counts", black)
	check(absf(float(bcounts[0]) - 1.0) < 1e-4 and bool(bcounts[1]),
		"tex_pixel_counts detects opaque all-black")

	var bounds: Rect2i = ma.call(&"tex_alpha_bounds_rgba8", img, 200)
	check(bounds == Rect2i(0, 0, 4, 4), "tex_alpha_bounds_rgba8 bounds opaque pixels")
	var small: Image = ma.call(&"tex_make_small_rgba8", img, 16) as Image
	check(small != null and small.get_width() == 16 and small.get_height() == 16,
		"tex_make_small_rgba8 resizes to 16x16")
	check(int(ma.call(&"tex_mip_bytes", 4, 4, 4)) == (16 + 4 + 1) * 4, "tex_mip_bytes 4x4 RGBA8 == 84")


func _test_belt_lods_native(ma: RefCounted) -> void:
	# Build a synthetic straight belt top quad + rails in 1 surface with CUSTOM2 rows
	var verts := PackedVector3Array([
		Vector3(-0.48, 0.25, -0.5), Vector3(-0.42, 0.25, -0.5), Vector3(-0.42, 0.25, 0.5), Vector3(-0.48, 0.25, 0.5),
		Vector3(-0.41, 0.22, -0.5), Vector3(0.41, 0.22, -0.5), Vector3(0.41, 0.22, 0.5), Vector3(-0.41, 0.22, 0.5),
		Vector3(0.42, 0.25, -0.5), Vector3(0.48, 0.25, -0.5), Vector3(0.48, 0.25, 0.5), Vector3(0.42, 0.25, 0.5),
	])
	var norms := PackedVector3Array()
	var cols := PackedColorArray()
	var uvs := PackedVector2Array()
	var c2 := PackedFloat32Array()
	for i in 12:
		norms.append(Vector3.UP)
		cols.append(Color(0.8, 0.8, 0.8, 1.0))
		uvs.append(Vector2(verts[i].x + 0.5, verts[i].z + 0.5))
		var row := 1.0 if (i >= 4 and i < 8) else 0.0
		c2.append_array([row, 0.0, 0.0, 0.0])
	var idx := PackedInt32Array([0, 1, 2, 0, 2, 3, 4, 5, 6, 4, 6, 7, 8, 9, 10, 8, 10, 11])
	var surf := []
	surf.resize(Mesh.ARRAY_MAX)
	surf[Mesh.ARRAY_VERTEX] = verts
	surf[Mesh.ARRAY_NORMAL] = norms
	surf[Mesh.ARRAY_COLOR] = cols
	surf[Mesh.ARRAY_TEX_UV] = uvs
	surf[Mesh.ARRAY_CUSTOM2] = c2
	surf[Mesh.ARRAY_INDEX] = idx
	var box := AABB(Vector3(-0.5, 0.0, -0.5), Vector3(1.0, 0.3, 1.0))
	var flat: Array = ma.call(&"belt_lod_build", "s", false, box, [surf], [[false, true]])
	var mid: Array = ma.call(&"belt_lod_build", "s", true, box, [surf], [[false, true]])
	check(flat.size() == 1 and not (flat[0] as Array).is_empty(), "belt_lod_build flat produces valid surface")
	check(mid.size() == 1 and not (mid[0] as Array).is_empty(), "belt_lod_build mid produces valid surface")
	var mid_s: Array = mid[0]
	var mid_v: PackedVector3Array = mid_s[Mesh.ARRAY_VERTEX]
	var mid_i: PackedInt32Array = mid_s[Mesh.ARRAY_INDEX]
	check(mid_v.size() > (flat[0][Mesh.ARRAY_VERTEX] as PackedVector3Array).size() and mid_i.size() % 3 == 0,
		"belt_lod_build mid has finer tessellation than flat")


## A picture that names its bytes twice over, or lies outside the file's own chunk, is left to Godot's reader:
## the native texture path only takes what gltf_check has counted.
func _test_one_source_pictures(ma: RefCounted) -> void:
	var file := PackedByteArray()
	file.resize(64)
	var plain := {"buffers": [{"byteLength": 16}], "bufferViews": [{"buffer": 0, "byteOffset": 0, "byteLength": 8}],
		"images": [{"bufferView": 0, "mimeType": "image/png"}], "textures": [{"source": 0}]}
	check(bool(ma.call(&"tex_can_wire", plain, 28, false)), "a picture in the binary chunk is wired")
	check((ma.call(&"tex_extract_glb_images", plain, file, 28, true)["images"] as Dictionary).has(0),
		"a picture in the binary chunk is taken")
	var named_twice := plain.duplicate(true)
	named_twice["images"][0]["uri"] = "data:image/png;base64,"
	var own_buffer := plain.duplicate(true)
	own_buffer["buffers"][0]["uri"] = "data:application/octet-stream;base64,"
	var other_buffer := plain.duplicate(true)
	other_buffer["buffers"].append({"byteLength": 16, "uri": "data:application/octet-stream;base64,"})
	other_buffer["bufferViews"][0]["buffer"] = 1
	for case: Array in [["a uri and a view", named_twice], ["buffer 0 a uri", own_buffer], ["a second buffer", other_buffer]]:
		check(not bool(ma.call(&"tex_can_wire", case[1], 28, false)), "not wired: %s" % case[0])
		check((ma.call(&"tex_extract_glb_images", case[1], file, 28, true)["images"] as Dictionary).is_empty(),
			"not taken from the chunk: %s" % case[0])


## Bones times frames beyond any model's: no animation picture is made (hundreds of MB).
func _test_skin_picture_size(ma: RefCounted) -> void:
	var joints: Array = []
	joints.resize(1400)
	joints.fill(0)
	var bin := PackedFloat32Array([0.0, 140.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0]).to_byte_array()
	var doc := {"nodes": [{}], "skins": [{"joints": joints}],
		"bufferViews": [{"buffer": 0, "byteOffset": 0, "byteLength": 8}, {"buffer": 0, "byteOffset": 8, "byteLength": 24}],
		"accessors": [{"bufferView": 0, "componentType": 5126, "count": 2, "type": "SCALAR"},
			{"bufferView": 1, "componentType": 5126, "count": 2, "type": "VEC3"}],
		"animations": [{"samplers": [{"input": 0, "output": 1}],
			"channels": [{"sampler": 0, "target": {"node": 0, "path": "translation"}}]}]}
	var out: Dictionary = ma.call(&"skin_bake", doc, bin, false)
	check(int(out.get("joints", 0)) == 1400 and not bool(out.get("animated", true)) and not out.has("image"),
		"skin_bake leaves a skin with too many bones and frames still")


## One corner far from a belt model doesn't make a grid of its own size.
func _test_belt_lod_stray_corner(ma: RefCounted) -> void:
	var verts := PackedVector3Array([Vector3(-20, 0.2, -20), Vector3(20, 0.2, -20), Vector3(20, 0.2, 20), Vector3(-20, 0.2, 20)])
	var surf := []
	surf.resize(Mesh.ARRAY_MAX)
	surf[Mesh.ARRAY_VERTEX] = verts
	surf[Mesh.ARRAY_NORMAL] = PackedVector3Array([Vector3.UP, Vector3.UP, Vector3.UP, Vector3.UP])
	surf[Mesh.ARRAY_TEX_UV] = PackedVector2Array([Vector2.ZERO, Vector2.RIGHT, Vector2.ONE, Vector2.DOWN])
	surf[Mesh.ARRAY_INDEX] = PackedInt32Array([0, 1, 2, 0, 2, 3])
	var box := AABB(Vector3(-20, 0, -20), Vector3(40, 0.3, 40))
	var flat: Array = ma.call(&"belt_lod_build", "x", false, box, [surf], [[false, false]])
	var made := 0
	if flat.size() == 1 and not (flat[0] as Array).is_empty():
		made = (flat[0][Mesh.ARRAY_VERTEX] as PackedVector3Array).size()
	check(made > 0 and made <= 64 * 64 * 6 + 1000, "belt_lod_build keeps its grid small (%d corners)" % made)


func _test_belt_caps_and_return_native(ma: RefCounted) -> void:
	# belt_cap_arrays bounds guard
	var empty_cap: Dictionary = ma.call(&"belt_cap_arrays", [], false)
	check(int(empty_cap.get("count", -1)) == 0, "belt_cap_arrays handles empty input safely")

	# belt_return_build & joined on synthetic top-only surface
	var top := []
	top.resize(Mesh.ARRAY_MAX)
	top[Mesh.ARRAY_VERTEX] = PackedVector3Array([
		Vector3(-0.35, 0.25, -0.5), Vector3(0.35, 0.25, -0.5),
		Vector3(0.35, 0.25, 0.5), Vector3(-0.35, 0.25, 0.5),
	])
	top[Mesh.ARRAY_NORMAL] = PackedVector3Array([Vector3.UP, Vector3.UP, Vector3.UP, Vector3.UP])
	top[Mesh.ARRAY_TEX_UV] = PackedVector2Array([Vector2(0, 1), Vector2(1, 1), Vector2(1, 0), Vector2(0, 0)])
	top[Mesh.ARRAY_COLOR] = PackedColorArray([Color.WHITE, Color.WHITE, Color.WHITE, Color.WHITE])
	top[Mesh.ARRAY_INDEX] = PackedInt32Array([0, 1, 2, 0, 2, 3])
	var ret_v: Variant = BeltReturn.build(top, 0)
	check(ret_v is Array, "BeltReturn.build produces mirrored return via ModelAssetsNative")
	var ret: Array = ret_v
	var desc := BeltReturn.describe(ret, 0)
	check(absf(float(desc[0]) - BeltReturn.FLOOR) < 1e-4 and float((desc[2] as Vector2).y) < -0.5,
		"BeltReturn mirrored return sits at FLOOR with reversed UV scroll")
	var joined := BeltReturn.joined(top, ret)
	check((joined[Mesh.ARRAY_VERTEX] as PackedVector3Array).size() == 8 and (joined[Mesh.ARRAY_INDEX] as PackedInt32Array).size() == 12,
		"BeltReturn.joined combines top + return vertices and indices")


func _run_benchmarks(tg: RefCounted, ma: RefCounted) -> void:
	var n := PackedByteArray()
	n.resize(2048 * 1024 * 4)
	n.fill(128)
	var t0 := Time.get_ticks_usec()
	var pbr: PackedByteArray = tg.call(&"pack_pbr_rgba8", n, n, n, 2048, 1024, false, false)
	var dt_pbr := float(Time.get_ticks_usec() - t0) / 1000.0
	check(pbr.size() == 2048 * 1024 * 4, "bench pbr valid")

	var layer := Image.create_empty(2048, 1024, false, Image.FORMAT_RGBA8)
	layer.set_pixel(32, 32, Color(1, 1, 1, 1))
	t0 = Time.get_ticks_usec()
	tg.call(&"fill_empty_slots", layer, 32, 16, 64)
	var dt_fill := float(Time.get_ticks_usec() - t0) / 1000.0

	var px_img := Image.create(512, 512, false, Image.FORMAT_RGBA8)
	px_img.fill(Color(0.2, 0.3, 0.4, 1.0))
	t0 = Time.get_ticks_usec()
	var cnts: Array = ma.call(&"tex_pixel_counts", px_img)
	var dt_cnt := float(Time.get_ticks_usec() - t0) / 1000.0
	check(cnts.size() == 2, "bench pixel_counts valid")

	print("BENCH pack_pbr_2048x1024=%.2fms fill_slots_2048x1024=%.2fms pixel_counts_512=%.3fms" % [dt_pbr, dt_fill, dt_cnt])
