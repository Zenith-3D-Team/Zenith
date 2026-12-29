extends RefCounted
## Item, fluid, signal and recipe icons, read at runtime from the player's own Factorio install
## (Wube's graphics are never copied into this repo). Which file is whose icon comes from the
## prototypes' `icon` / `icons` (res://data/icons.json, written by tools/icon_index.py): files
## aren't named after their items (the stone wall's is wall.png) and some icons are tinted layers
## (barrels), composed here as Factorio does. Names the index doesn't know (a mod's) fall back to
##
##   <data>/<base|space-age|quality|elevated-rails>/graphics/icons/<item>.png
##
## <data> is Factorio's `data` folder: --factorio-data=<dir>, or found in the usual Steam and
## standalone install places. Items without an icon get a colour instead.
##
## In a game whose bridge sent its graphics list (mod_graphics.gd) the list comes first: it has every
## prototype's icon, a mod's too, read from the mod's own files (mod_files.gd).
##
## Above both, model packs' icons (model_packs.gd icon_file(): a pack's icons/<name>.png), by the
## packs' order and choices; the caches are dropped when those change (ModelPacks.icons_version).

const ModFiles := preload("res://scripts/world/mod_files.gd")
const ModGraphics := preload("res://scripts/world/mod_graphics.gd")
const ModelPacks := preload("res://scripts/world/model_packs.gd")
const Switches := preload("res://scripts/switches.gd")

const MODS := ["base", "space-age", "quality", "elevated-rails", "recycler"]
const INDEX := "res://data/icons.json"
## Composed icons are drawn this many pixels across (technologies: Factorio's 256 px tech icons).
const COMPOSED := 64
const COMPOSED_TECH := 256

## Common items, so they are recognisable even without icons.
const COLORS := {
	"iron-plate": Color(0.62, 0.66, 0.72), "copper-plate": Color(0.86, 0.47, 0.27),
	"steel-plate": Color(0.78, 0.8, 0.83), "iron-ore": Color(0.42, 0.5, 0.6),
	"copper-ore": Color(0.76, 0.4, 0.24), "coal": Color(0.12, 0.12, 0.12),
	"stone": Color(0.66, 0.58, 0.45), "stone-brick": Color(0.72, 0.62, 0.5),
	"wood": Color(0.55, 0.38, 0.2), "iron-gear-wheel": Color(0.48, 0.5, 0.54),
	"copper-cable": Color(0.92, 0.58, 0.3), "electronic-circuit": Color(0.25, 0.66, 0.3),
	"advanced-circuit": Color(0.78, 0.26, 0.24), "processing-unit": Color(0.26, 0.36, 0.82),
	"plastic-bar": Color(0.92, 0.92, 0.92), "sulfur": Color(0.92, 0.86, 0.22),
	"uranium-ore": Color(0.42, 0.82, 0.2), "automation-science-pack": Color(0.86, 0.2, 0.2),
	"logistic-science-pack": Color(0.3, 0.8, 0.3),
}

## The meta an icon's ImageTexture keeps its Image in (_texture); the same name item_models.gd caches pictures by.
const CPU_IMAGE_META := &"f3d_cpu_image"
static var keep_images := not Switches.has("--render-reads=old")
static var data_dir := ""
static var _searched := false
static var _textures := {}  # name -> Texture2D, or null when there is no icon
static var _kinds := {}  # "kind:name" -> Texture2D or null, for fluids, signals and recipes
static var _index := {}  # kind -> name -> layers (icons.json)
static var _generation := -1  # ModGraphics.generation the caches were made with
static var _packs_version := -1  # ModelPacks.icons_version the caches were made with
static var _retired: Array = []  # the caches before the last list, still referenced by drawings
static var _any := {}  # name -> true: load_any_uncached()'s icons for it are in the caches (store_any)


static func configure_from_command_line() -> void:
	for arg in Switches.args():
		if arg.begins_with("--factorio-data="):
			data_dir = arg.get_slice("=", 1)


static func color_for(item: String) -> Color:
	if COLORS.has(item):
		return COLORS[item]
	return Color.from_hsv(posmod(hash(item), 1000) / 1000.0, 0.45, 0.85)


static func texture_for(item: String) -> Texture2D:
	_follow_list()
	if _textures.has(item):
		return _textures[item]
	factorio_data_dir()
	var texture := load_uncached(item)
	_textures[item] = texture
	return texture


## Whether texture_for(item) would answer at once.
static func is_cached(item: String) -> bool:
	_follow_list()
	return _textures.has(item)


## An icon loaded from its files, past the cache: safe on a worker thread once
## prepare_for_threads() has run on the main thread (a tinted icon is composed pixel by pixel,
## which takes up to tens of milliseconds). store() then puts it in the cache.
static func load_uncached(item: String) -> Texture2D:
	var texture := pack_texture("item", item)
	if texture != null:
		return texture
	return install_texture(item)


## An item's icon as Factorio has it (the graphics list, icons.json, the install's files), past the
## packs' icons and the cache (the Model packs window's comparison).
static func install_texture(item: String) -> Texture2D:
	var texture: Texture2D = null
	var layers = layers_of("item", item)
	if layers is Array:
		texture = _compose(layers)
	if texture == null and data_dir != "":
		for mod in MODS:
			var path := "%s/graphics/icons/%s.png" % [mod, item]
			if ModFiles.exists(path):
				texture = _load_icon(path)
				break
	return texture


## An icon's layers: the bridge's list (every mod's), else icons.json (the game's own), else null.
static func layers_of(kind: String, name: String):
	var layers = ModGraphics.icon_layers(kind, name)
	if layers is Array:
		return layers
	return index().get(kind, {}).get(name)


## A new graphics list arrived: icons made before may be wrong or missing, so they are made again.
static func _follow_list() -> void:
	if _generation != ModGraphics.generation or _packs_version != ModelPacks.icons_version:
		_generation = ModGraphics.generation
		_packs_version = ModelPacks.icons_version
		# Kept alive: a control that drew one holds only its RID, and a freed texture draws white
		# until the control redraws (factorio_ui.gd redraws every control on a new list).
		_retired = [_textures, _kinds]
		_textures = {}
		_kinds = {}
		_any = {}


## Kit.item_icon()'s files for `name` read past the caches, for a worker thread once
## prepare_for_threads() has run: the item's icon, else a fluid's, signal's or recipe's of that name
## (GuiAssets.other_icon's order), else the entity's (a tree, a rock). [item icon, {"kind:name": icon}];
## store_any() puts them in the caches, after which Kit.item_icon(name) answers without reading or
## composing a file (a tinted icon composed pixel by pixel took the hover panel 13-15 ms).
static func load_any_uncached(name: String) -> Array:
	var item := load_uncached(name)
	var kinds := {}
	if item == null:
		for kind in ["fluid", "virtual-signal", "recipe", "entity"]:
			var t := pack_texture(kind, name)
			if t == null:
				t = install_kind_texture(kind, name)
			kinds[kind + ":" + name] = t
			if t != null:
				break
	return [item, kinds]


## Puts what load_any_uncached(name) read in the caches, keeping any icon already there.
static func store_any(name: String, loaded: Array) -> void:
	_follow_list()
	store(name, loaded[0])
	var kinds: Dictionary = loaded[1]
	for k: String in kinds:
		if not _kinds.has(k):
			_kinds[k] = kinds[k]
	_any[name] = true


## Whether Kit.item_icon(name) answers from the caches (no file read or composed).
static func any_ready(name: String) -> bool:
	_follow_list()
	return name == "" or _any.has(name) or _textures.get(name) != null


## Finds the install and reads the index, so load_uncached() on a worker only reads them.
static func prepare_for_threads() -> void:
	factorio_data_dir()
	index()
	ModFiles.prepare()
	ModelPacks.active()  # configured on the main thread before workers ask for packs' icons
	_follow_list()


## Puts an icon load_uncached() made in the cache, unless one got there first.
static func store(item: String, texture: Texture2D) -> Texture2D:
	if not _textures.has(item):
		_textures[item] = texture
	return _textures[item]


## Factorio's data folder, found on first use; "" when there is no Factorio install. Also used
## for the sprites projected onto models (sprite_projection.gd).
static func factorio_data_dir() -> String:
	if not _searched:
		_searched = true
		if data_dir == "":
			data_dir = _find_data_dir()
		print("Factorio data: %s" % (data_dir if data_dir != "" else "not found, using colours and plain materials (--factorio-data=<dir>)"))
	return data_dir


## A fluid's, virtual signal's, recipe's or technology's icon from the prototypes ("fluid",
## "virtual-signal", "recipe", "technology"), or null when the index has none (a recipe named after
## its product uses the item's).
static func texture_for_kind(kind: String, name: String) -> Texture2D:
	_follow_list()
	var key := kind + ":" + name
	if _kinds.has(key):
		return _kinds[key]
	var texture := pack_texture(kind, name)
	if texture == null:
		texture = install_kind_texture(kind, name)
	_kinds[key] = texture
	return texture


## texture_for_kind(kind, name)'s icon read past the caches, for a worker thread once prepare_for_threads() has
## run (a technology's 256 px icon took 2.2 ms on the main thread); store_kind() puts it in the caches
## (icons_ahead.gd reads the technologies' icons ahead this way).
static func load_kind_uncached(kind: String, name: String) -> Texture2D:
	return _texture_or_null(load_kind_image_uncached(kind, name))


## load_kind_uncached()'s picture without making a texture: what a worker thread reads (icons_ahead.gd), the
## texture then made on the main thread with texture_of().
static func load_kind_image_uncached(kind: String, name: String) -> Image:
	var image := pack_image(kind, name)
	if image == null:
		var layers = layers_of(kind, name)
		if layers is Array:
			image = _compose_image(layers, COMPOSED_TECH if kind == "technology" else COMPOSED)
	return image


## load_any_uncached(name)'s pictures without making textures, for a worker thread: [item picture,
## {"kind:name": picture}]; textures_of_any() on the main thread turns them into store_any()'s input.
static func load_any_images_uncached(name: String) -> Array:
	var item := pack_image("item", name)
	if item == null:
		var layers = layers_of("item", name)
		if layers is Array:
			item = _compose_image(layers)
		if item == null and data_dir != "":
			for mod in MODS:
				var path := "%s/graphics/icons/%s.png" % [mod, name]
				if ModFiles.exists(path):
					item = _icon_image(path)
					break
	var kinds := {}
	if item == null:
		for kind in ["fluid", "virtual-signal", "recipe", "entity"]:
			var image := load_kind_image_uncached(kind, name)
			kinds[kind + ":" + name] = image
			if image != null:
				break
	return [item, kinds]


## The icon texture of a picture a worker read (main thread), or null for none.
static func texture_of(image: Image) -> Texture2D:
	return _texture_or_null(image)


## load_any_images_uncached()'s pictures made textures (main thread), for store_any().
static func textures_of_any(loaded: Array) -> Array:
	var kinds := {}
	var images: Dictionary = loaded[1]
	for k: String in images:
		kinds[k] = _texture_or_null(images[k])
	return [_texture_or_null(loaded[0]), kinds]


## Puts an icon load_kind_uncached() read in the caches, keeping one already there; returns the cached one.
static func store_kind(kind: String, name: String, texture: Texture2D) -> Texture2D:
	_follow_list()
	var key := kind + ":" + name
	if not _kinds.has(key):
		_kinds[key] = texture
	return _kinds[key]


## Whether texture_for_kind(kind, name) answers from the caches (no file read or composed).
static func kind_ready(kind: String, name: String) -> bool:
	_follow_list()
	return _kinds.has(kind + ":" + name)


## A kind's icon as Factorio has it, past the packs' icons and the cache.
static func install_kind_texture(kind: String, name: String) -> Texture2D:
	var layers = layers_of(kind, name)
	factorio_data_dir()
	if layers is Array:
		return _compose(layers, COMPOSED_TECH if kind == "technology" else COMPOSED)
	return null


## A model pack's icon for `name` of `kind` (model_packs.gd icon_file()), mipmapped, uncached; null
## when no pack in use has one. Safe on a worker.
static func pack_texture(kind: String, name: String) -> Texture2D:
	return _texture_or_null(pack_image(kind, name))


## pack_texture()'s picture, mipmapped, without making a texture. Safe on a worker.
static func pack_image(kind: String, name: String) -> Image:
	var path := ModelPacks.icon_file(kind, name)
	if path == "":
		return null
	var image := ModelPacks.icon_image(path)
	if image == null:
		return null
	image.generate_mipmaps()
	return image


## The prototypes' icons (tools/icon_index.py): {kind: {name: [[file, icon_size, tint, scale,
## shift], ...]}}; {"": {}} if the file is missing.
static func index() -> Dictionary:
	if _index.is_empty():
		_index = {"": {}}
		if FileAccess.file_exists(INDEX):
			var parsed = JSON.parse_string(FileAccess.get_file_as_string(INDEX))
			if parsed is Dictionary:
				_index = parsed
	return _index


## An icon from its layers, as Factorio draws IconData: each layer `icon_size * scale` across
## (scale defaults to (size / 2) / icon_size, so a lone 64 px item icon is 32 units and a 256 px
## technology icon 128), centred, moved by `shift` in the same units, multiplied by `tint` with
## premultiplied alpha (a tint's alpha below one lets the layers under it show through, as on
## barrels). The first layer sets the icon's size, `size` pixels across.
static func _compose(layers: Array, size := COMPOSED) -> Texture2D:
	return _texture_or_null(_compose_image(layers, size))


## _compose()'s picture, mipmapped, without making a texture (a worker thread makes no texture: the
## headless renderer's texture store isn't thread-safe; icons_ahead.gd makes it on the main thread).
static func _compose_image(layers: Array, size := COMPOSED) -> Image:
	if layers.is_empty():
		return null
	var first: Array = layers[0]
	if layers.size() == 1 and first[2] == null and first[3] == null and first[4] == null:
		return _icon_image(str(first[0]), int(first[1]))
	var ppu := size / (float(first[1]) * _scale_of(first, size))
	if layers.all(func(l: Array) -> bool: return l[2] == null):
		return _compose_plain(layers, size, ppu)
	var acc := PackedFloat32Array()
	acc.resize(size * size * 4)
	for layer: Array in layers:
		var image := _layer_image(str(layer[0]), int(layer[1]))
		if image == null:
			return null
		var px := maxi(1, roundi(float(layer[1]) * _scale_of(layer, size) * ppu))
		if image.get_width() != px:
			image.resize(px, px, Image.INTERPOLATE_LANCZOS if px < image.get_width() else Image.INTERPOLATE_BILINEAR)
		var tint := Color(1, 1, 1, 1)
		if layer[2] is Array:
			var t: Array = layer[2]
			tint = Color(float(t[0]), float(t[1]), float(t[2]), float(t[3]))
		var shift := Vector2.ZERO
		if layer[4] is Array:
			shift = Vector2(float(layer[4][0]), float(layer[4][1]))
		var x0 := roundi(size * 0.5 + shift.x * ppu - px * 0.5)
		var y0 := roundi(size * 0.5 + shift.y * ppu - px * 0.5)
		for y in px:
			var cy := y0 + y
			if cy < 0 or cy >= size:
				continue
			for x in px:
				var cx := x0 + x
				if cx < 0 or cx >= size:
					continue
				var c := image.get_pixel(x, y)
				if c.a <= 0.0:
					continue
				var i := (cy * size + cx) * 4
				var keep := 1.0 - c.a * tint.a
				acc[i] = c.r * c.a * tint.r + acc[i] * keep
				acc[i + 1] = c.g * c.a * tint.g + acc[i + 1] * keep
				acc[i + 2] = c.b * c.a * tint.b + acc[i + 2] * keep
				acc[i + 3] = c.a * tint.a + acc[i + 3] * keep
	var out := Image.create(size, size, false, Image.FORMAT_RGBA8)
	for y in size:
		for x in size:
			var i := (y * size + x) * 4
			var a := clampf(acc[i + 3], 0.0, 1.0)
			if a > 0.0:
				out.set_pixel(x, y, Color(minf(acc[i] / a, 1.0), minf(acc[i + 1] / a, 1.0), minf(acc[i + 2] / a, 1.0), a))
	out.generate_mipmaps()
	return out


## Layers without tints (technologies' bonus badges): blended whole, much faster than per pixel.
static func _compose_plain(layers: Array, size: int, ppu: float) -> Image:
	var out := Image.create(size, size, false, Image.FORMAT_RGBA8)
	for layer: Array in layers:
		var image := _layer_image(str(layer[0]), int(layer[1]))
		if image == null:
			return null
		var px := maxi(1, roundi(float(layer[1]) * _scale_of(layer, size) * ppu))
		if image.get_width() != px:
			image.resize(px, px, Image.INTERPOLATE_LANCZOS if px < image.get_width() else Image.INTERPOLATE_BILINEAR)
		var shift := Vector2.ZERO
		if layer[4] is Array:
			shift = Vector2(float(layer[4][0]), float(layer[4][1]))
		var at := Vector2i(roundi(size * 0.5 + shift.x * ppu - px * 0.5), roundi(size * 0.5 + shift.y * ppu - px * 0.5))
		out.blend_rect(image, Rect2i(0, 0, px, px), at)
	out.generate_mipmaps()
	return out


## An icon's texture keeping its picture on the CPU (CPU_IMAGE_META) when it is icon sized: ImageTexture.get_image()
## reads it back from the renderer, which waits for the render thread when it runs on its own (Alt-mode's
## icons on the card read every icon once). Big pictures (technologies' 256 px) aren't kept.
## `--render-reads=old`: none kept.
static func _texture(image: Image) -> ImageTexture:
	if image == null or image.is_empty():
		return null
	var tex := ImageTexture.create_from_image(image)
	if keep_images and tex != null and image.get_width() <= 128:
		tex.set_meta(CPU_IMAGE_META, image)
	return tex


## _texture() of a picture, or null for none.
static func _texture_or_null(image: Image) -> Texture2D:
	return _texture(image) if image != null else null


static func _scale_of(layer: Array, size := COMPOSED) -> float:
	return float(layer[3]) if layer[3] != null else size * 0.5 / float(layer[1])


## The full-size picture of an icon file (its left `size` square), or null. `path` is Factorio's
## ("__mod__/graphics/..." or "mod/graphics/..."), read through mod_files.gd.
static func _layer_image(path: String, size: int) -> Image:
	var image := ModFiles.load_image(path)
	if image == null:
		return null
	image.convert(Image.FORMAT_RGBA8)
	var side := mini(size, image.get_height())
	if image.get_width() != side or image.get_height() != side:
		image = image.get_region(Rect2i(0, 0, side, side))
	return image


## Icons hold their own smaller mipmaps to the right of the full-size one (a 64x64 icon is a
## 120x64 image); only the square on the left (`size` across when known) is kept.
static func _load_icon(path: String, size := 0) -> Texture2D:
	return _texture_or_null(_icon_image(path, size))


## _load_icon()'s picture, mipmapped, without making a texture.
static func _icon_image(path: String, size := 0) -> Image:
	var image := ModFiles.load_image(path)
	if image == null:
		return null
	var side := image.get_height() if size <= 0 else mini(size, image.get_height())
	if image.get_width() != side or image.get_height() != side:
		image = image.get_region(Rect2i(0, 0, side, side))
	image.generate_mipmaps()
	return image


static func _find_data_dir() -> String:
	var home := OS.get_environment("HOME")
	var candidates: Array[String] = []
	# The factorio.exe set in Settings → Factorio first: a standalone install anywhere (issue #6:
	# D:/Factorio_2.1 ran the server but its graphics were never found). Loaded, not preloaded:
	# paths.gd preloads this script.
	var paths = load("res://scripts/menu/paths.gd")
	var exe: String = paths.configured_exe()
	if exe != "":
		candidates.append(paths.read_data_dir(exe))  # macOS's Contents/MacOS/factorio too
	elif OS.get_name() != "Windows" and not paths.no_factorio():
		var native: String = paths.unix_factorio_exe(home)  # the one the server runs, before a Proton one's data
		if native != "":
			candidates.append(paths.read_data_dir(native))
	for lib: String in paths._steam_libraries():
		candidates.append(lib.path_join("steamapps/common/Factorio/data"))
		candidates.append(lib.path_join("steamapps/common/Factorio/factorio.app/Contents/data"))
	if not paths.no_factorio():  # tests as CI sees them: only --factorio= / the setting (no Steam either)
		candidates.append("C:/Program Files/Factorio/data")
		candidates.append(home.path_join("factorio/data"))
	for dir in candidates:
		if DirAccess.dir_exists_absolute(dir.path_join("base/graphics/icons")):
			return dir
	return ""


## Steam libraries on other drives, from Steam's libraryfolders.vdf ("path"  "D:\\SteamLibrary").
static func _steam_libraries(vdf: String) -> Array[String]:
	var out: Array[String] = []
	if not FileAccess.file_exists(vdf):
		return out
	var re := RegEx.create_from_string("\"path\"\\s+\"([^\"]+)\"")
	for m in re.search_all(FileAccess.get_file_as_string(vdf)):
		out.append(m.get_string(1).replace("\\\\", "/"))
	return out


## Same as factorio_data_dir() (the name the UI kit uses).
static func find_data_dir() -> String:
	return factorio_data_dir()
