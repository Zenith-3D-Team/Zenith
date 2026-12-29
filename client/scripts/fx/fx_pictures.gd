extends RefCounted
## The effects' pictures on their way to the graphics card (weapon_fx.gd, standing_fx.gd, glow_layers.gd): in BC3, a quarter
## of the memory, made by the plants' compressor (decoratives.gd, TextureCompressNative) on the job thread that read them, and
## handed over there too, not in a frame. Smooth alpha keeps eight steps in each block of 4 by 4: fire's smoke is off by 1.3 of
## 255 on average, as Factorio's own compressed sprites are. A picture whose sides aren't whole blocks goes there as it is
## (Direct3D takes no others), and all of them with --native-bc-compress=off or a library without the compressor; on a card
## without BC3 the renderer unpacks them.

const Decoratives := preload("res://scripts/world/decoratives.gd")


static func packs() -> bool:
	return Decoratives.atlas_compress


## An uncompressed picture grown to whole blocks, empty to the right and below: for one drawn by its own pixels' places.
static func whole(image: Image) -> void:
	var size := Vector2i((image.get_width() + 3) / 4 * 4, (image.get_height() + 3) / 4 * 4)
	if packs() and size != image.get_size():
		image.crop(size.x, size.y)


## A picture with its mipmaps as the card gets it. `cover`: its alpha says how much there is of it, so what has none isn't
## looked at closely; false for one whose colours are used without it. Any thread.
static func packed(image: Image, cover := true) -> Image:
	if not packs() or image.get_width() % 4 != 0 or image.get_height() % 4 != 0:
		return image
	var out: Image = null
	if cover:
		out = Decoratives._packed(image)
	else:
		var native := Decoratives._native_tex_compressor()
		if native != null:
			out = native.call(&"compress_image", image, true, false)
	return out if out != null and not out.is_empty() else image


## The texture of it, made on the job's thread; null where that is to be done on the main one (--decor-texture-thread=off).
static func texture(image: Image) -> ImageTexture:
	return ImageTexture.create_from_image(image) if Decoratives.texture_thread else null
