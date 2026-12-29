extends RefCounted
## Textures a model brings in its .glb (base colour, metallic-roughness, occlusion), made ready for the
## model shader on the worker thread that reads the model (model_library.gd Load): Godot's glTF
## reader makes them without mipmaps, which shimmer on a model a few tiles away, so each picture is
## decoded again from the file's own bytes, mipmapped and put back on its material. A small copy
## (SMALL px) rides along as meta, for far_chunks.gd to colour a merged far chunk's vertices from.
## Models without textures pass through untouched. A texture whose glTF sampler says NEAREST
## (Blender's Image Texture node set to Closest, which its exporter writes so) is marked
## NEAREST_META, and the model shader draws it crisp, texel by texel, still mipmapped far away
## (modeller's request: hand-painted low-resolution textures read better unblended).
##
## Pictures are shared between models (share): a modeller's files each carry their own copy of the
## pictures they use (Vasillo's 39 models bring 188 textures of 48 different pictures, about 1.7 GB of
## video memory mipmapped against 0.5 GB shared), so each is made once, found by a hash of its bytes
## as stored in the file, or failing that of its pixels once decoded.
##
## A material marked Alpha Blend whose base colour is fully opaque, colour and picture alike (no alpha
## channel, or every pixel's alpha 255), is drawn as the solid thing it is (opaque_blend): Vasillo's
## belt surface is marked BLEND with a picture that has no alpha, and the see-through shader put the
## top of every belt, splitter and underground in the transparent pass (sorted, blended, left out of
## the depth pre-pass and so of SSAO and contact shading).
##
## A belt surface (belt_return.gd is_surface) still Alpha Blend after that, its picture having
## see-through pixels (Vasillo's new belt picture: notched plate corners), is drawn cut out (Alpha Clip
## at CLIP_BELT, belt_clip): blended, it wrote no depth, and the return run drawn in the same draw
## (belt_return.gd) painted its backward chevrons over the top run. A belt is never meant to be
## translucent; cut out, the notches still show and the depth test hides the return.
##
## A modeller's Alpha Blend material whose picture is opaque on CLIP_SHARE or more of its pixels (Vasillo's
## drill: 0.1-0.3% of its pixels a little see-through) is drawn cut out at CLIP_BELT too (clip_blend,
## --blend-clip=off): blended it can't sort its own parts; real glass (alpha 0.6 everywhere) stays blended.
## The belt surface is that rule's special case: cut out whatever share of its picture is see-through.
##
## Emission as glTF says (emission_strict): a material glows only by emissiveFactor (absent: black, glTF's
## default), so an emission picture wired with no factor, or a factor of zero, is no glow. Godot's reader
## turns emission on, white, for any emission picture, and Zenith read that as "lights up while working"
## (a see-through one as a plume that fades out at rest): Vasillo's export preset wires a black emission
## picture into 30 of his see-through materials, which vanished whenever their machine was idle. An
## emission picture black on every pixel (BLACK_META) is no glow either.

const BeltReturn := preload("res://scripts/world/belt_return.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const SafeFile := preload("res://scripts/util/safe_file.gd")
const Switches := preload("res://scripts/switches.gd")
const Workers := preload("res://scripts/world/workers.gd")
const JobCrumbs := preload("res://scripts/debug/job_crumbs.gd")

static var _native_inst: RefCounted = null
static var _native_mutex := Mutex.new()


static func _nat() -> RefCounted:
	_native_mutex.lock()
	if _native_inst == null:
		if OS.get_thread_caller_id() == OS.get_main_thread_id():
			NativeLibrary.ensure()
		if ClassDB.class_exists(&"ModelAssetsNative"):
			_native_inst = ClassDB.instantiate(&"ModelAssetsNative")
	_native_mutex.unlock()
	return _native_inst

## Meta on a Texture2D: a SMALL x SMALL Image of it (RGBA8, sRGB as stored).
const SMALL_META := &"f3d_small"
const SMALL := 64
## Meta on a Texture2D: true when its glTF sampler filters NEAREST.
const NEAREST_META := &"f3d_nearest"
## Meta on a Texture2D: true when every pixel of its picture is opaque (no alpha channel, or all 255).
const OPAQUE_META := &"f3d_opaque"
## Meta on a Texture2D: the share of its picture's pixels that are opaque (alpha 255), 0-1. OPAQUE_META is
## this share being 1 (the same count, made when the picture is decoded).
const OPAQUE_SHARE_META := &"f3d_opaque_share"
## Meta on a Texture2D: true when its picture is black on every pixel (red, green and blue all 0).
const BLACK_META := &"f3d_black"
## Meta on a material read from a modeller's pack (model_library.gd Load.modeller): its own glow never
## dims its base colour at rest (model_library.gd _factorio, glow_keeps_albedo).
const MODELLER_META := &"f3d_modeller"
const GL_NEAREST := 9728
const GL_NEAREST_MIPMAP_NEAREST := 9984
const GL_NEAREST_MIPMAP_LINEAR := 9986

## --share-textures=off: every model's pictures its own, as before 0.2.1 (for comparing).
static var share := Switches.on("--share-textures")
## --opaque-blend=off: Alpha Blend materials stay see-through whatever their picture (for comparing).
static var opaque_blend := Switches.on("--opaque-blend")
## --belt-surface-blend=on: a belt surface with a see-through picture stays Alpha Blend, as before 0.2.2.
static var belt_clip := not (Switches.has("--belt-surface-blend=on"))
## The cutoff a blended belt surface is cut out at.
const CLIP_BELT := 0.5
## --blend-clip=off: a modeller's nearly opaque Alpha Blend material stays blended, as before 0.2.2.
static var blend_clip := Switches.on("--blend-clip")
## The share of opaque pixels from which a modeller's blended material is drawn cut out (at CLIP_BELT).
const CLIP_SHARE := 0.95
## --emission-strict=off: any emission picture glows, factor or not, as before 0.2.2 (Godot's reading).
static var emission_strict := Switches.on("--emission-strict")
## --model-pictures=godot: Godot's glTF reader decodes every picture a .glb holds (every copy, each
## made a texture and thrown away) before prepare() decodes the ones it keeps again, as before. By
## default a .glb whose pictures are all its own PNG or JPEG (can_wire) is read with its pictures
## left out of Godot's reader (strip_pictures, and HANDLE_BINARY_DISCARD_TEXTURES) and prepare() puts on each material the textures the
## file's JSON gives it, each picture decoded once for all models (or read from the disk cache).
static var own_pictures := not (Switches.has("--model-pictures=godot"))
## --tex-cache=off (shared with the ground's textures): each picture decoded and mipmapped at every
## start. On, a picture made once is kept in user://tex-cache (CACHE_DIR, by the hash of its bytes as
## stored), mipmapped as the renderer takes it, with its small copy and its counts; up to CACHE_BYTES,
## the oldest going first (prune_cache).
static var disk_cache := Switches.on("--tex-cache")
## --compress-model-textures=off: keep smooth model pictures uncompressed RGBA8/RGB8 instead of BC1/BC3/BC5.
static var compress_textures := Switches.on("--compress-model-textures")
static var _native_compressor: Object = null
static var _native_checked := false
static var _comp_mutex := Mutex.new()
const CACHE_DIR := "user://tex-cache"
const CACHE_PREFIX := "model-"
const CACHE_VERSION := 1
const CACHE_BYTES := 2 << 30
## Pictures read from the disk cache, and written to it (tests and probes).
static var cache_hits := 0
static var cache_writes := 0
static var _cache_dir_made := false
static var _odd_warned := false  # (_texture)
## The glTF material slots a texture goes in, as Godot's reader puts them (gltf_document.cpp
## _parse_materials): [path in the material's JSON, texture params].
const SLOTS := [
	[["pbrMetallicRoughness", "baseColorTexture"], [BaseMaterial3D.TEXTURE_ALBEDO]],
	[["pbrMetallicRoughness", "metallicRoughnessTexture"], [BaseMaterial3D.TEXTURE_METALLIC, BaseMaterial3D.TEXTURE_ROUGHNESS]],
	[["normalTexture"], [BaseMaterial3D.TEXTURE_NORMAL]],
	[["occlusionTexture"], [BaseMaterial3D.TEXTURE_AMBIENT_OCCLUSION]],
	[["emissiveTexture"], [BaseMaterial3D.TEXTURE_EMISSION]],
]
## Extensions that make Godot's reader build textures from the pictures themselves: such a file is
## read the old way. EXT_texture_webp (a pack shrunk by tools/models/compress_pack.py) is wired as PNG
## and JPEG are, unless --webp-wire=off (then read the old way, by Godot's reader, as before).
const PICTURE_EXTENSIONS := ["KHR_materials_pbrSpecularGlossiness", "KHR_texture_basisu", "MSFT_texture_dds"]
const WEBP_EXT := "EXT_texture_webp"
static var webp_wire := Switches.on("--webp-wire")
## Shared pictures: "<md5 of the file's bytes> <crisp>" or "px <hash of the pixels> <size> <crisp>" ->
## the mipmapped texture. Read and written by the workers that load models, under _lock.
static var _shared := {}
static var _lock := Mutex.new()
## Pictures made, and those found already made (for tests and probes).
static var made_count := 0
static var shared_count := 0


## Mipmapped copies of the base colour and roughness textures of every material in `state`, read
## from the .glb at `path`; Alpha Blend materials whose base colour is opaque turned solid, emission
## that the file doesn't give turned off. `modeller`: from a modeller's pack (Load.modeller).
## Worker-thread safe (Image and ImageTexture work; the shared table is locked).
## `glb`: the file as read_glb() read it ({}: read here). `wired`: the state was read with its pictures
## left out (can_wire): each material gets its textures from the JSON here. False when a picture can't
## be decoded (the caller reads the file the old way then).
static func prepare(path: String, state: GLTFState, modeller := false, glb := {}, wired := false) -> bool:
	var materials := state.get_materials()
	if materials.is_empty():
		return true
	if wired and not _wire(state, glb):
		return false
	var wanted := false
	var glows := false
	for m in materials:
		var base := m as BaseMaterial3D
		if base == null:
			continue
		if modeller:
			base.set_meta(MODELLER_META, true)
		glows = glows or base.emission_enabled
		if (base.albedo_texture != null or base.roughness_texture != null
				or base.emission_texture != null or base.normal_texture != null or base.ao_texture != null):
			wanted = true
	if not wanted and not (glows and emission_strict):
		return true
	var nearest := {}  # image index -> true when a texture of it samples NEAREST
	var factors: Array = []  # per material of the file: its emissiveFactor, or null
	var images := _images(path, nearest, factors, wanted and not wired, glb)
	if glows and emission_strict:
		# GLTFState keeps the file's materials in its order.
		for i in mini(materials.size(), factors.size()):
			var base := materials[i] as BaseMaterial3D
			if base != null and base.emission_enabled and not _emits(factors[i]):
				base.emission_enabled = false
	var done := {}  # [original texture, is_normal] -> mipmapped one
	for m in materials:
		var base := m as BaseMaterial3D
		if base == null:
			continue
		for param: int in [BaseMaterial3D.TEXTURE_ALBEDO, BaseMaterial3D.TEXTURE_ROUGHNESS, BaseMaterial3D.TEXTURE_METALLIC,
				BaseMaterial3D.TEXTURE_EMISSION, BaseMaterial3D.TEXTURE_NORMAL, BaseMaterial3D.TEXTURE_AMBIENT_OCCLUSION]:
			var tex := base.get_texture(param)
			if tex == null or (param == BaseMaterial3D.TEXTURE_EMISSION and not base.emission_enabled):
				continue
			if wired:
				continue  # made already (_wire)
			var is_normal: bool = param == BaseMaterial3D.TEXTURE_NORMAL
			var done_key: Array = [tex, is_normal]
			if not done.has(done_key):
				done[done_key] = _mipmapped(tex, state, images, nearest, is_normal)
			base.set_texture(param, done[done_key])
		if emission_strict and base.emission_enabled and base.emission_texture != null \
				and bool(base.emission_texture.get_meta(BLACK_META, false)):
			base.emission_enabled = false
		if opaque_blend and solid_blend(base):
			base.transparency = BaseMaterial3D.TRANSPARENCY_DISABLED
		elif (belt_clip and clip_belt(base)) or (blend_clip and modeller and clip_blend(base)):
			base.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
			base.alpha_scissor_threshold = CLIP_BELT
	return true


## A .glb read once, for both Godot's reader and prepare(): {"bytes", "doc" (its JSON), "bin_at",
## "bin_len" (its binary chunk; bin_at -1 without one)}; {} when `path` isn't a readable .glb (a
## .gltf is read the old way).
const READ_PIECE := 1 << 20


static func read_glb(path: String) -> Dictionary:
	if path.get_extension().to_lower() != "glb":
		return {}
	var bytes := read_file(path)
	return parse_glb(bytes) if not bytes.is_empty() else {}


## A file's bytes, read a MB at a time: a program that is closing gives up in between ([]), where a big model on a hard disk
## busy with others would hold it for seconds.
static func read_file(path: String) -> PackedByteArray:
	var bytes := PackedByteArray()
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return bytes
	var left := f.get_length()
	while left > 0:
		if Workers.quitting:
			return PackedByteArray()
		JobCrumbs.disk()
		var piece := f.get_buffer(mini(left, READ_PIECE))
		if piece.is_empty():
			return PackedByteArray()
		if bytes.is_empty() and piece.size() == left:
			return piece
		bytes.append_array(piece)
		left -= piece.size()
	return bytes


static func parse_glb(bytes: PackedByteArray) -> Dictionary:
	return _nat().call(&"tex_parse_glb", bytes) as Dictionary


## A 1 x 1 PNG as a data URI: what strip_pictures gives Godot's reader in place of each picture. Made
## when the script loads (on the main thread): strip_pictures runs on the model readers' workers, and a
## static filled there lazily raced between them.
static var _dot_uri := _make_dot_uri()


static func _make_dot_uri() -> String:
	var dot := Image.create_empty(1, 1, false, Image.FORMAT_RGBA8)
	dot.fill(Color.WHITE)
	return "data:image/png;base64," + Marshalls.raw_to_base64(dot.save_png_to_buffer())


## The .glb's bytes for Godot's reader with every picture a 1 x 1 PNG (data URI): Godot 4.7's reader
## decodes every picture even when told to discard them (HANDLE_BINARY_DISCARD_TEXTURES only skips
## making textures), 0.3-0.5 s a model of Vasillo's. The rest of the JSON goes through unchanged in
## value (Godot reads its numbers as floats either way; written back at full precision), the binary
## chunk as it is. Empty when it can't be made.
static func strip_pictures(glb: Dictionary) -> PackedByteArray:
	var doc: Dictionary = (glb["doc"] as Dictionary).duplicate()
	var pictures: Array = doc.get("images", [])
	if pictures.is_empty():
		return glb["bytes"]
	var stripped: Array = []
	for pic in pictures:
		var keep := {"uri": _dot_uri, "mimeType": "image/png"}
		if pic is Dictionary and (pic as Dictionary).has("name"):
			keep["name"] = pic["name"]
		stripped.append(keep)
	doc["images"] = stripped
	# The stand-ins are PNGs: a texture showing a WebP picture through EXT_texture_webp shows its stand-in plainly.
	if WEBP_EXT in doc.get("extensionsUsed", []):
		var textures: Array = []
		for t in doc.get("textures", []):
			var plain: Dictionary = (t as Dictionary).duplicate(true) if t is Dictionary else {}
			var src := tex_source(t)
			if plain.get("extensions") is Dictionary:
				(plain["extensions"] as Dictionary).erase(WEBP_EXT)
				if (plain["extensions"] as Dictionary).is_empty():
					plain.erase("extensions")
			if src >= 0:
				plain["source"] = src
			textures.append(plain)
		doc["textures"] = textures
		for key: String in ["extensionsUsed", "extensionsRequired"]:
			if doc.has(key):
				var kept: Array = []
				for e in doc[key]:
					if str(e) != WEBP_EXT:
						kept.append(e)
				if kept.is_empty():
					doc.erase(key)
				else:
					doc[key] = kept
	var bytes: PackedByteArray = glb["bytes"]
	var bin_at := int(glb["bin_at"])
	return glb_bytes(doc, bytes.slice(bin_at - 8, bin_at + int(glb["bin_len"])) if bin_at >= 8 else PackedByteArray())


## A .glb file of its JSON and its binary chunk (that chunk's own 8-byte header first; empty: none).
static func glb_bytes(doc: Dictionary, bin_chunk: PackedByteArray) -> PackedByteArray:
	var text := SafeFile.valid_json(JSON.stringify(doc, "", false, true))
	var json := text.to_utf8_buffer()
	while json.size() % 4 != 0:
		json.append(0x20)
	var out := PackedByteArray()
	out.resize(20)
	out.encode_u32(0, 0x46546C67)
	out.encode_u32(4, 2)
	out.encode_u32(8, 20 + json.size() + bin_chunk.size())
	out.encode_u32(12, json.size())
	out.encode_u32(16, 0x4E4F534A)
	out.append_array(json)
	out.append_array(bin_chunk)
	return out


## True when every picture of the file is its own PNG or JPEG in its binary chunk, every texture one
## of them, and no extension makes textures of its own: its materials can be wired from the JSON
## (_wire) with the pictures left out of Godot's reader (strip_pictures).
static func can_wire(glb: Dictionary) -> bool:
	if glb.is_empty():
		return false
	return bool(_nat().call(&"tex_can_wire", glb["doc"], int(glb["bin_at"]), webp_wire))


## The picture a glTF texture shows: EXT_texture_webp's source first, else its plain source; -1 none.
static func tex_source(t: Variant) -> int:
	return int(_nat().call(&"tex_source", t))


## Puts on each material of a state read without its pictures the textures its JSON names, made as
## _mipmapped makes them (shared, from the disk cache, else decoded). False when one can't be.
static func _wire(state: GLTFState, glb: Dictionary) -> bool:
	var doc: Dictionary = glb["doc"]
	var nearest := {}
	var factors: Array = []
	var images := _images("", nearest, factors, true, glb)
	var textures: Array = doc.get("textures", [])
	var made := {}  # image index -> texture
	var mats: Array = doc.get("materials", [])
	var materials := state.get_materials()
	for i in mini(mats.size(), materials.size()):
		var base := materials[i] as BaseMaterial3D
		if base == null or not mats[i] is Dictionary:
			continue
		for slot: Array in SLOTS:
			var info: Variant = mats[i]
			for key: String in slot[0]:
				info = (info as Dictionary).get(key) if info is Dictionary else null
			if not info is Dictionary or not (info as Dictionary).has("index"):
				continue
			var ti := int(info["index"]) if info["index"] is float or info["index"] is int else -1
			if ti < 0 or ti >= textures.size():
				continue
			var src := tex_source(textures[ti])
			var is_normal := BaseMaterial3D.TEXTURE_NORMAL in (slot[1] as Array)
			var made_key := "%d:%d" % [src, 1 if is_normal else 0]
			if not made.has(made_key):
				if not images.has(src):
					return false
				var tex := _made(images[src], nearest.has(src), is_normal)
				if tex == null:
					return false
				made[made_key] = tex
			for param: int in slot[1]:
				base.set_texture(param, made[made_key])
	return true


## True when a material's emissiveFactor (null: absent) makes it glow: some channel above 0.
static func _emits(factor: Variant) -> bool:
	if not factor is Array:
		return false
	for c in factor:
		if (c is float or c is int) and float(c) > 0.0:
			return true
	return false


## True for an Alpha Blend material (glTF BLEND) that can't be see-through anywhere: its base colour's
## alpha is 1 and its picture is opaque (OPAQUE_META, set when the picture is decoded). Emissive ones
## stay see-through: a glowing plume fades out with its machine (factorio_material's glow_fades).
static func solid_blend(base: BaseMaterial3D) -> bool:
	if base == null or base.emission_enabled:
		return false
	# Godot's glTF reader makes BLEND alpha with a depth pre-pass.
	if base.transparency != BaseMaterial3D.TRANSPARENCY_ALPHA and base.transparency != BaseMaterial3D.TRANSPARENCY_ALPHA_DEPTH_PRE_PASS:
		return false
	if base.albedo_color.a < 0.999 or base.albedo_texture == null:
		return false
	return bool(base.albedo_texture.get_meta(OPAQUE_META, false))


## True for an Alpha Blend belt surface (belt_return.gd is_surface) whose picture has see-through
## pixels, any share of them: drawn cut out instead (belt_clip). clip_blend's special case.
static func clip_belt(base: BaseMaterial3D) -> bool:
	return _blended_picture(base) and BeltReturn.is_surface(base)


## True for an Alpha Blend material whose picture is opaque on CLIP_SHARE or more of its pixels, but not
## all (that one is solid_blend's): drawn cut out at CLIP_BELT (blend_clip; a modeller's only, prepare()).
static func clip_blend(base: BaseMaterial3D) -> bool:
	return _blended_picture(base) and opaque_share(base.albedo_texture) >= CLIP_SHARE


## An Alpha Blend material, its colour fully opaque, not glowing, its picture with see-through pixels:
## what clip_belt and clip_blend cut out.
static func _blended_picture(base: BaseMaterial3D) -> bool:
	if base == null or base.emission_enabled or base.albedo_texture == null:
		return false
	if base.transparency != BaseMaterial3D.TRANSPARENCY_ALPHA and base.transparency != BaseMaterial3D.TRANSPARENCY_ALPHA_DEPTH_PRE_PASS:
		return false
	return base.albedo_color.a >= 0.999 and opaque_share(base.albedo_texture) < 1.0


## The share of a texture's pixels that are opaque (OPAQUE_SHARE_META; a texture marked only with
## OPAQUE_META, 1 or 0; neither, 0).
static func opaque_share(tex: Texture2D) -> float:
	if tex == null:
		return 0.0
	if tex.has_meta(OPAQUE_SHARE_META):
		return float(tex.get_meta(OPAQUE_SHARE_META))
	return 1.0 if bool(tex.get_meta(OPAQUE_META, false)) else 0.0


## Image index -> [the picture's bytes as stored, its mime type], from the .glb's JSON and binary
## chunk; `nearest` gets the image indices a NEAREST sampler draws, `factors` each material's
## emissiveFactor (null when absent). Decoded only when no model made the same picture before
## (_mipmapped). Without `with_pictures`, only the JSON is read.
## `glb`: the file read already (read_glb), else it is read here.
static func _images(path: String, nearest: Dictionary, factors: Array, with_pictures := true, glb := {}) -> Dictionary:
	var doc: Variant = null
	var bin := PackedByteArray()
	var bin_at := 0
	if not glb.is_empty():
		doc = glb["doc"]
		if with_pictures:
			if int(glb["bin_at"]) >= 0:
				bin = glb["bytes"]
				bin_at = int(glb["bin_at"])
			else:
				bin_at = -1
	else:
		var f := FileAccess.open(path, FileAccess.READ)
		if f == null or f.get_32() != 0x46546C67:
			return {}
		f.get_32()
		f.get_32()
		var json_len := f.get_32()
		f.get_32()
		doc = JSON.parse_string(f.get_buffer(json_len).get_string_from_utf8())
		if not doc is Dictionary:
			return {}
		if with_pictures:
			if f.get_position() + 8 <= f.get_length():
				var bin_len := f.get_32()
				f.get_32()
				bin = f.get_buffer(bin_len)
			else:
				bin_at = -1
	var res: Dictionary = _nat().call(&"tex_extract_glb_images", doc, bin, bin_at, with_pictures)
	var n_dict: Dictionary = res["nearest"]
	for k in n_dict:
		nearest[k] = true
	factors.append_array(res["factors"] as Array)
	return res["images"] as Dictionary


static func _decode(pic: Array) -> Image:
	var img := Image.new()
	var bytes: PackedByteArray = pic[0]
	var err := FAILED
	match str(pic[1]):
		"image/jpeg":
			err = img.load_jpg_from_buffer(bytes)
		"image/webp":
			err = img.load_webp_from_buffer(bytes)
		_:
			err = img.load_png_from_buffer(bytes)
	return img if err == OK else null


static func _mipmapped(tex: Texture2D, state: GLTFState, images: Dictionary, nearest: Dictionary, is_normal := false) -> Texture2D:
	# GLTFState keeps the file's images in its order: this texture's index there is the file's.
	var src := -1
	var made := state.get_images()
	for i in made.size():
		if made[i] == tex and images.has(i):
			src = i
	if src < 0:
		return tex
	var out := _made(images[src], nearest.has(src), is_normal)
	return out if out != null else tex


## The mipmapped texture of a picture ([its bytes as stored, its mime type]): one made before (share),
## else from the disk cache, else decoded; null when it can't be decoded, or when the program is closing: a model new to the
## cache has many pictures to make and write (seconds, more on a slow disk), and the end waits for the read under way.
static func _made(pic: Array, crisp: bool, is_normal := false) -> Texture2D:
	if Workers.quitting:
		return null
	var bytes: PackedByteArray = pic[0]
	var file_key := ""
	var digest := ""
	if share or disk_cache:
		var ctx := HashingContext.new()
		ctx.start(HashingContext.HASH_MD5)
		ctx.update(bytes)
		digest = ctx.finish().hex_encode()
	var norm_tag := " n" if is_normal else ""
	if share:
		file_key = "%s %d %s%s" % [digest, bytes.size(), crisp, norm_tag]
		var known := _find(file_key)
		if known != null:
			return known
	if disk_cache:
		var cached := _read_cache(digest, bytes.size(), crisp, is_normal)
		if cached != null:
			return _keep_first(cached, file_key, file_key)
	var img := _decode(pic)
	if img == null or img.is_empty() or Workers.quitting:
		return null
	if img.get_format() != Image.FORMAT_RGBA8 and img.get_format() != Image.FORMAT_RGB8:
		img.convert(Image.FORMAT_RGBA8)
	var pixel_key := ""
	if share:
		# The same picture written to another file with other bytes (another exporter's PNG settings).
		pixel_key = "px %d %d %dx%d %d %s%s" % [hash(img.get_data()), img.get_data().size(), img.get_width(), img.get_height(),
			img.get_format(), crisp, norm_tag]
		var known := _find(pixel_key)
		if known != null:
			_keep(file_key, known)
			return known
	var counts := _pixel_counts(img)
	var small: Image = _nat().call(&"tex_make_small_rgba8", img, SMALL) as Image
	if small == null or small.is_empty():
		return null
	var want_comp := compress_textures and not crisp and _whole_blocks(img.get_width(), img.get_height())
	if want_comp:
		var comp_img := _compress_model_image(img, float(counts[0]) < 1.0, is_normal)
		if comp_img != null:
			img = comp_img
		else:
			img.generate_mipmaps()
	else:
		img.generate_mipmaps()
	if disk_cache and not Workers.quitting:
		_write_cache(digest, bytes.size(), crisp, img, small, counts, is_normal)
	return _keep_first(_texture(img, small, counts, crisp), pixel_key, file_key)


static func refresh_compress_mode() -> bool:
	_comp_mutex.lock()
	_native_checked = false
	if _native_bc_mode() == "off":
		_native_compressor = null
	_comp_mutex.unlock()
	compress_textures = Switches.on("--compress-model-textures")
	return compress_textures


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


## Whether a picture of this size may be block-compressed: whole blocks of 4 by 4 only. Direct3D 12 on older cards (seen on
## a GTX 1070) makes no compressed texture of any other size, and the model had no picture. (The smaller mipmaps may be of
## any size.) Such a picture stays uncompressed, at its own size.
static func _whole_blocks(w: int, h: int) -> bool:
	return w >= 4 and h >= 4 and w % 4 == 0 and h % 4 == 0


static func _compress_model_image(img: Image, has_alpha: bool, is_normal := false) -> Image:
	if img == null or img.is_empty():
		return null
	if is_normal:
		if _use_native_bc():
			var comp_obj := _native_compressor_instance()
			if comp_obj != null:
				var compressed: Image = comp_obj.call(&"compress_image_bc5", img, not img.has_mipmaps()) as Image
				if compressed != null and not compressed.is_empty():
					return compressed
		if OS.has_feature("editor"):
			var copy := img.duplicate() as Image
			if copy != null and not copy.is_empty():
				if copy.get_format() != Image.FORMAT_RG8:
					copy.convert(Image.FORMAT_RG8)
				if not copy.has_mipmaps():
					copy.generate_mipmaps()
				if copy.compress(Image.COMPRESS_S3TC, Image.COMPRESS_SOURCE_NORMAL) == OK and copy.get_format() == Image.FORMAT_RGTC_RG:
					return copy
			if _native_bc_mode() != "off":
				var comp_obj := _native_compressor_instance()
				if comp_obj != null:
					var compressed: Image = comp_obj.call(&"compress_image_bc5", img, not img.has_mipmaps()) as Image
					if compressed != null and not compressed.is_empty():
						return compressed
		return null
	if _use_native_bc():
		var comp_obj := _native_compressor_instance()
		if comp_obj != null:
			var compressed: Image = comp_obj.call(&"compress_image", img, has_alpha, not img.has_mipmaps()) as Image
			if compressed != null and not compressed.is_empty():
				return compressed
	if OS.has_feature("editor"):
		var copy := img.duplicate() as Image
		if copy != null and not copy.is_empty():
			if not has_alpha and copy.get_format() != Image.FORMAT_RGB8:
				copy.convert(Image.FORMAT_RGB8)
			elif has_alpha and copy.get_format() != Image.FORMAT_RGBA8:
				copy.convert(Image.FORMAT_RGBA8)
			if not copy.has_mipmaps():
				copy.generate_mipmaps()
			if copy.compress(Image.COMPRESS_S3TC, Image.COMPRESS_SOURCE_GENERIC) == OK:
				return copy
	return null


## A texture of a mipmapped picture, with its metas.
static func _texture(img: Image, small: Image, counts: Array, crisp: bool) -> Texture2D:
	if img == null or img.is_empty():
		return null
	if img.is_compressed() and not _whole_blocks(img.get_width(), img.get_height()):
		# Every model picture comes through here, and none should be like this (_made, _read_cache).
		_lock.lock()
		var first := not _odd_warned
		_odd_warned = true
		_lock.unlock()
		if first:
			push_warning("Models: a compressed picture of %d x %d isn't whole blocks of 4 pixels, which some graphics cards refuse; it is unpacked (said once)" % [
				img.get_width(), img.get_height()])
		if img.decompress() != OK:
			return null
	var out := ImageTexture.create_from_image(img)
	if out == null:
		return null
	out.set_meta(SMALL_META, small)
	out.set_meta(OPAQUE_META, float(counts[0]) >= 1.0)
	out.set_meta(OPAQUE_SHARE_META, counts[0])
	out.set_meta(BLACK_META, counts[1])
	if crisp:
		out.set_meta(NEAREST_META, true)
	return out


## The texture kept for a picture made here (share): another worker may have made the same picture
## meanwhile, and the first one kept is everyone's (under `key`, and `file_key` too).
static func _keep_first(out: Texture2D, key: String, file_key: String) -> Texture2D:
	if not share:
		return out
	_lock.lock()
	var first: Variant = _shared.get(key)
	if first == null:
		_shared[key] = out
		made_count += 1
	else:
		out = first
		shared_count += 1
	_shared[file_key] = out
	_lock.unlock()
	return out


## Has `m` draw `tex` texel by texel when its file asks for it (NEAREST_META), else smoothly: `slot` "albedo", "orm" or
## "picture", whose shader has the uniforms <slot>_nearest and <slot>_tex_nearest beside the smooth picture's.
static func set_nearest(m: ShaderMaterial, slot: String, tex: Texture2D) -> void:
	if tex != null and tex.has_meta(NEAREST_META):
		m.set_shader_parameter(slot + "_tex_nearest", tex)
		m.set_shader_parameter(slot + "_nearest", true)
	elif m.get_shader_parameter(slot + "_nearest") == true:
		m.set_shader_parameter(slot + "_nearest", false)


static func _cache_path(digest: String, size: int, crisp: bool, is_normal := false) -> String:
	var suffix := "%s%s" % ["-n" if crisp else "", "-norm" if is_normal else ""]
	return CACHE_DIR.path_join("%s%s-%d%s.bin" % [CACHE_PREFIX, digest, size, suffix])


## A picture made before, read from the disk cache (null: not there, or not as this version writes).
static func _read_cache(digest: String, size: int, crisp: bool, is_normal := false) -> Texture2D:
	var path := _cache_path(digest, size, crisp, is_normal)
	if not FileAccess.file_exists(path):
		return null
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return null
	# (store_var's length word first: a damaged file's must fit in it, or get_var tries to allocate it.)
	var n := f.get_32()
	if n == 0 or n > f.get_length() - 4:
		f.close()
		return null
	f.seek(0)
	var raw: Variant = f.get_var(false)
	f.close()
	if not raw is Dictionary:
		return null
	var d := raw as Dictionary
	if int(d.get("v", 0)) != CACHE_VERSION or str(d.get("k", "")) != digest:
		return null
	var raw_len := int(d.get("raw_len", 0))
	var data: Variant = d.get("data")
	var small_data: Variant = d.get("small")
	if raw_len <= 0 or not data is PackedByteArray or not small_data is PackedByteArray:
		return null
	var packed: PackedByteArray = data
	var bytes: PackedByteArray = packed.decompress(raw_len, FileAccess.COMPRESSION_FASTLZ) if bool(d.get("z", false)) else packed
	var w := int(d.get("w", 0))
	var h := int(d.get("h", 0))
	var fmt := int(d.get("fmt", -1))
	var is_bc5 := fmt == Image.FORMAT_RGTC_RG
	var is_bc := fmt == Image.FORMAT_DXT1 or fmt == Image.FORMAT_DXT5 or is_bc5
	var is_raw := fmt == Image.FORMAT_RGBA8 or fmt == Image.FORMAT_RGB8
	if not is_bc and not is_raw:
		return null
	if is_bc and not _whole_blocks(w, h):
		return null  # 0.3.3 and before compressed these as they were: made anew, plain
	var want_comp := compress_textures and not crisp and _whole_blocks(w, h) and (_use_native_bc() or OS.has_feature("editor"))
	if want_comp and is_raw:
		return null
	if not compress_textures and is_bc:
		return null
	if is_normal and want_comp and not is_bc5:
		return null
	if not is_normal and is_bc5:
		return null
	var expected_len := _dxt_bytes(w, h, fmt == Image.FORMAT_DXT5 or is_bc5) if is_bc else _mip_bytes(w, h, 4 if fmt == Image.FORMAT_RGBA8 else 3)
	if bytes.size() != raw_len or w <= 0 or h <= 0 or (small_data as PackedByteArray).size() != SMALL * SMALL * 4 \
			or expected_len != raw_len:
		return null
	var img := Image.create_from_data(w, h, true, fmt as Image.Format, bytes)
	var small := Image.create_from_data(SMALL, SMALL, false, Image.FORMAT_RGBA8, small_data)
	if img == null or img.is_empty() or small == null or small.is_empty():
		return null
	_lock.lock()
	cache_hits += 1
	_lock.unlock()
	return _texture(img, small, [float(d.get("opaque", 0.0)), bool(d.get("black", false))], crisp)


## The bytes of a picture with all its mipmaps, `bpp` bytes a pixel.
static func _mip_bytes(w: int, h: int, bpp: int) -> int:
	return int(_nat().call(&"tex_mip_bytes", w, h, bpp))


static func _dxt_bytes(w: int, h: int, two_block: bool) -> int:
	var total := 0
	var block_bytes := 16 if two_block else 8
	while true:
		total += ((w + 3) >> 2) * ((h + 3) >> 2) * block_bytes
		if w == 1 and h == 1:
			return total
		w = maxi(w >> 1, 1)
		h = maxi(h >> 1, 1)
	return total


## Keeps a picture made here in the disk cache (written whole under another name, then renamed).
static func _write_cache(digest: String, size: int, crisp: bool, img: Image, small: Image, counts: Array, is_normal := false) -> void:
	_lock.lock()
	if not _cache_dir_made:
		DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(CACHE_DIR))
		_cache_dir_made = true
	_lock.unlock()
	var path := _cache_path(digest, size, crisp, is_normal)
	var raw := img.get_data()
	var payload := PackedByteArray()
	var z := false
	if img.get_format() == Image.FORMAT_RGBA8 or img.get_format() == Image.FORMAT_RGB8:
		payload = raw.compress(FileAccess.COMPRESSION_FASTLZ)
		z = not payload.is_empty() and payload.size() < raw.size()
	if not z:
		payload = raw
	var tmp := "%s.tmp.%d" % [path, OS.get_thread_caller_id()]
	var f := FileAccess.open(tmp, FileAccess.WRITE)
	if f == null:
		return
	f.store_var({"v": CACHE_VERSION, "k": digest, "w": img.get_width(), "h": img.get_height(), "fmt": int(img.get_format()),
		"raw_len": raw.size(), "z": z, "data": payload, "small": small.get_data(), "opaque": float(counts[0]),
		"black": bool(counts[1])}, false)
	var ok := f.get_error() == OK
	f.close()
	if not ok or DirAccess.rename_absolute(ProjectSettings.globalize_path(tmp), ProjectSettings.globalize_path(path)) != OK:
		DirAccess.remove_absolute(ProjectSettings.globalize_path(tmp))
		return
	_lock.lock()
	cache_writes += 1
	_lock.unlock()


## Removes the oldest pictures of the disk cache past `limit` bytes, and half-written ones left by a
## Zenith that stopped (model_library.gd, once the models settle). The sizes are asked for without opening the files:
## 1,566 of them took 20 s to open on a hard disk, and quitting waited for it. `prune_stop` (set by the main
## thread) ends it at the next file, with nothing removed that wasn't yet: the next prune looks at them all again.
static var prune_stop := false


static func prune_cache(limit := CACHE_BYTES) -> void:
	var dir := ProjectSettings.globalize_path(CACHE_DIR)
	if not DirAccess.dir_exists_absolute(dir):
		return
	var files: Array = []
	var total := 0
	var hour_ago := int(Time.get_unix_time_from_system()) - 3600
	for name in DirAccess.get_files_at(dir):
		if prune_stop:
			return
		if not name.begins_with(CACHE_PREFIX):
			continue
		var path := dir.path_join(name)
		if name.contains(".tmp."):
			if FileAccess.get_modified_time(path) < hour_ago:
				DirAccess.remove_absolute(path)
			continue
		var length := FileAccess.get_size(path)
		if length < 0:
			continue
		files.append([FileAccess.get_modified_time(path), name, length])
		total += length
	files.sort()
	while total > limit and not files.is_empty() and not prune_stop:
		var oldest: Array = files.pop_front()
		DirAccess.remove_absolute(dir.path_join(str(oldest[1])))
		total -= int(oldest[2])


## [the share of pixels with alpha 255 (0-1), whether red, green and blue are 0 on every pixel] of an
## RGBA8 or RGB8 picture, counted natively in a single pass.
static func _pixel_counts(img: Image) -> Array:
	return _nat().call(&"tex_pixel_counts", img) as Array


static func _find(key: String) -> Texture2D:
	_lock.lock()
	var known: Texture2D = _shared.get(key)
	if known != null:
		shared_count += 1
	_lock.unlock()
	return known


static func _keep(key: String, tex: Texture2D) -> void:
	_lock.lock()
	_shared[key] = tex
	_lock.unlock()
