extends RefCounted
## Q3x: Factorio's own mouse pointer instead of the system's. Factorio draws its pointer from its
## UtilitySprites `mouse_cursor` (`__core__/graphics/mouse-cursor.png`, 30 x 45 at scale 0.5;
## `mouse_cursor_macos` on macOS), sized by the interface scale, and while a selection tool is held
## (deconstruction and upgrade planners, copy, cut, a blank blueprint) the `selection-tool-cursor`
## MouseCursor prototype (core/prototypes/cursors.lua: `cross-select-x32.png`, hot pixel 16, 16).
## Both are read from the player's install at run time (nothing of Factorio's is shipped); without an
## install, or with `--factorio-cursor=off`, the system pointer as before. Text fields, links and
## grips keep the system's other shapes (I-beam, hand), as Godot sets those per control.

const ItemIcons := preload("res://scripts/world/item_icons.gd")
const Switches := preload("res://scripts/switches.gd")

static var enabled := Switches.value("--factorio-cursor") != "off"
## The scale the pointers were last made at (0: not made), and whether the selection cross is on.
static var _scale := 0.0
static var _cross := false
static var _arrow_tex: Texture2D = null
static var _arrow_hot := Vector2.ZERO
static var _cross_tex: Texture2D = null
static var _cross_hot := Vector2.ZERO


## The arrow's file, size at scale 1 and hot spot in the file's pixels, as UtilitySprites has them.
static func arrow_spec() -> Dictionary:
	if OS.get_name() == "macOS":
		# mouse_cursor_macos: 30 x 44, scale 0.5, with a soft shadow round it: its tip is the file's
		# pixel 3, 1 (measured on the image).
		return {"file": "core/graphics/mouse-cursor-macos.png", "scale": 0.5, "hot": Vector2(3, 1)}
	return {"file": "core/graphics/mouse-cursor.png", "scale": 0.5, "hot": Vector2.ZERO}


const CROSS_SPEC := {"file": "core/graphics/cross-select-x32.png", "scale": 1.0, "hot": Vector2(16, 16)}


## An image from the install scaled for an interface scale: [ImageTexture, hot spot] or [] without it.
static func make(spec: Dictionary, ui_scale: float) -> Array:
	var dir := ItemIcons.find_data_dir()
	if dir == "":
		return []
	var path := dir.path_join(str(spec["file"]))
	if not FileAccess.file_exists(path):
		return []
	var image := Image.load_from_file(path)
	if image == null or image.is_empty():
		return []
	image.convert(Image.FORMAT_RGBA8)
	var k := float(spec["scale"]) * maxf(ui_scale, 0.25)
	# Godot refuses pointers over 256 px a side.
	var w := clampi(roundi(image.get_width() * k), 1, 256)
	var h := clampi(roundi(image.get_height() * k), 1, 256)
	var hot: Vector2 = spec["hot"]
	var hot_scaled := Vector2(roundf(hot.x * w / image.get_width()), roundf(hot.y * h / image.get_height()))
	if w != image.get_width() or h != image.get_height():
		image.resize(w, h, Image.INTERPOLATE_LANCZOS if k < 1.0 else Image.INTERPOLATE_BILINEAR)
	return [ImageTexture.create_from_image(image), hot_scaled]


## Sets Factorio's pointer for an interface scale (Settings' apply_ui_scale, at the start and on a change).
static func apply(ui_scale: float) -> void:
	if not enabled or DisplayServer.get_name() == "headless":
		return
	if is_equal_approx(ui_scale, _scale) and _arrow_tex != null:
		return
	var arrow := make(arrow_spec(), ui_scale)
	if arrow.is_empty():
		return
	_scale = ui_scale
	_arrow_tex = arrow[0]
	_arrow_hot = arrow[1]
	var cross := make(CROSS_SPEC, ui_scale)
	_cross_tex = cross[0] if not cross.is_empty() else null
	_cross_hot = cross[1] if not cross.is_empty() else Vector2.ZERO
	_set_pointer(_cross)


## The selection tools' cross while one is held over the world (player_input.gd, every frame; only
## a change sets the pointer).
static func set_selection(on: bool) -> void:
	if on == _cross or _arrow_tex == null:
		_cross = on
		return
	_cross = on
	_set_pointer(on)


static func _set_pointer(cross: bool) -> void:
	if cross and _cross_tex != null:
		Input.set_custom_mouse_cursor(_cross_tex, Input.CURSOR_ARROW, _cross_hot)
	elif _arrow_tex != null:
		Input.set_custom_mouse_cursor(_arrow_tex, Input.CURSOR_ARROW, _arrow_hot)
