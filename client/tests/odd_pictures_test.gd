extends SceneTree
## Pictures whose width or height isn't a multiple of 4 (model_textures.gd _whole_blocks). Direct3D 12 on older cards makes
## no block-compressed texture of such a size: the FUE5 pack's belts (665 x 500) and pipes (512 x 170) had no picture there
## in a packaged Zenith, whose own compressor keeps the size (Godot's, in a source run, resizes first).
## --native-bc-compress=force takes the packaged path here:
##  1. an odd-sized picture, colour, see-through and normal map, stays uncompressed, at its size and with its pixels
##  2. one of whole blocks is compressed as before
##  3. both come back from the disk cache so, and a compressed odd one an earlier version kept there is made anew
##  4. a compressed odd one that reached _texture all the same is unpacked, not handed to the card
##   godot --headless --audio-driver Dummy --path client -s res://tests/odd_pictures_test.gd

const NativeLibrary := preload("res://scripts/native_library.gd")
const Switches := preload("res://scripts/switches.gd")
const ModelTextures := preload("res://scripts/world/model_textures.gd")
const TestEnv := preload("res://tests/test_env.gd")

const ODD: Array[Vector2i] = [Vector2i(665, 500), Vector2i(512, 170), Vector2i(500, 665), Vector2i(7, 5)]
const WHOLE: Array[Vector2i] = [Vector2i(664, 500), Vector2i(512, 172), Vector2i(4, 4)]
## [name, has alpha, is a normal map, its compressed format]
const KINDS := [["colour", false, false, Image.FORMAT_DXT1], ["see-through", true, false, Image.FORMAT_DXT5],
	["normal map", false, true, Image.FORMAT_RGTC_RG]]

var fails := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


## A picture that differs from pixel to pixel, as a file holds it.
func _picture(size: Vector2i, alpha: bool) -> Image:
	var channels := 4 if alpha else 3
	var bytes := PackedByteArray()
	bytes.resize(size.x * size.y * channels)
	var at := 0
	for y in size.y:
		for x in size.x:
			bytes[at] = (x * 3 + y) & 255
			bytes[at + 1] = (y * 5) & 255
			bytes[at + 2] = 200
			if alpha:
				bytes[at + 3] = 255 if x < 2 else 120
			at += channels
	return Image.create_from_data(size.x, size.y, false, Image.FORMAT_RGBA8 if alpha else Image.FORMAT_RGB8, bytes)


func _format_of(tex: Texture2D) -> int:
	return tex.get_image().get_format() if tex != null else -1


## An uncompressed texture with the picture's own pixels and all its mipmaps.
func _is_plain(tex: Texture2D, source: Image) -> bool:
	if tex == null:
		return false
	var got := tex.get_image()
	if got.is_compressed() or got.get_size() != source.get_size() or not got.has_mipmaps():
		return false
	got.clear_mipmaps()
	got.convert(source.get_format())
	return got.get_data() == source.get_data()


func _initialize() -> void:
	TestEnv.isolate("odd-pictures-test")
	check(NativeLibrary.ensure() and ClassDB.class_exists(&"TextureCompressNative"), "the native compressor is there")
	Switches.set_test_args(PackedStringArray(["--native-bc-compress=force", "--compress-model-textures=on"]))
	ModelTextures.refresh_compress_mode()
	ModelTextures.share = false
	ModelTextures.disk_cache = true
	check(ModelTextures._use_native_bc(), "the packaged path is taken")
	if fails == 0:
		for kind: Array in KINDS:
			for size in ODD:
				_test_odd(kind, size)
			for size in WHOLE:
				_test_whole(kind, size)
		_test_last_guard()
	print("ODD PICTURES FAILS: %d" % fails)
	TestEnv.clean()
	quit(1 if fails > 0 else 0)


func _test_odd(kind: Array, size: Vector2i) -> void:
	var what := "%s %d x %d" % [kind[0], size.x, size.y]
	var normal: bool = kind[2]
	var source := _picture(size, kind[1])
	var pic := [source.save_png_to_buffer(), "image/png"]
	check(_is_plain(ModelTextures._made(pic, false, normal), source), what + ": stays uncompressed, as it is")
	var hits := ModelTextures.cache_hits
	check(_is_plain(ModelTextures._made(pic, false, normal), source), what + ": the same from the disk cache")
	check(ModelTextures.cache_hits == hits + 1, what + ": found in the disk cache")

	# What 0.3.3 kept in the player's folder for it: refused, and written anew.
	var bytes: PackedByteArray = pic[0]
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_MD5)
	ctx.update(bytes)
	var digest := ctx.finish().hex_encode()
	var native := ModelTextures._native_compressor_instance()
	var old: Image = native.call(&"compress_image_bc5", source, true) if normal else native.call(&"compress_image", source, kind[1], true)
	check(old != null and old.get_format() == int(kind[3]) and old.get_size() == size, what + ": the old entry is compressed at its odd size")
	var small := Image.create(ModelTextures.SMALL, ModelTextures.SMALL, false, Image.FORMAT_RGBA8)
	ModelTextures._write_cache(digest, bytes.size(), false, old, small, [1.0, false], normal)
	hits = ModelTextures.cache_hits
	var writes := ModelTextures.cache_writes
	check(_is_plain(ModelTextures._made(pic, false, normal), source), what + ": an old compressed entry isn't used")
	check(ModelTextures.cache_hits == hits and ModelTextures.cache_writes == writes + 1, what + ": the old entry is written anew")
	check(_is_plain(ModelTextures._made(pic, false, normal), source) and ModelTextures.cache_hits == hits + 1, what + ": the new entry is used")


func _test_whole(kind: Array, size: Vector2i) -> void:
	var what := "%s %d x %d" % [kind[0], size.x, size.y]
	var pic := [_picture(size, kind[1]).save_png_to_buffer(), "image/png"]
	check(_format_of(ModelTextures._made(pic, false, kind[2])) == int(kind[3]), what + ": is compressed")
	var hits := ModelTextures.cache_hits
	check(_format_of(ModelTextures._made(pic, false, kind[2])) == int(kind[3]) and ModelTextures.cache_hits == hits + 1,
		what + ": is compressed from the disk cache")


func _test_last_guard() -> void:
	var small := Image.create(ModelTextures.SMALL, ModelTextures.SMALL, false, Image.FORMAT_RGBA8)
	var native := ModelTextures._native_compressor_instance()
	for size in ODD:
		var packed: Image = native.call(&"compress_image", _picture(size, false), false, true)
		var tex := ModelTextures._texture(packed, small, [1.0, false], false)
		check(tex != null and not tex.get_image().is_compressed() and tex.get_image().get_size() == size,
			"a compressed picture of %d x %d is unpacked before the card gets it" % [size.x, size.y])
