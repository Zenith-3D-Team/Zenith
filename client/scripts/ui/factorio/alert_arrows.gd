extends Control
## Factorio's arrows at the screen's edges while the mouse is on an alert button (wiki, Alerts): each
## points to one of that alert's entities on the shown surface that is off the screen, over the world
## and over the map view (utility sprite alert_arrow). The places come from pins_hud.gd's native call.
## Hidden, with nothing to do each frame, while no alert is hovered.

const Kit := preload("res://scripts/ui/factorio/kit.gd")
const GuiAssets := preload("res://scripts/ui/factorio/gui_assets.gd")
const GroundHeight := preload("res://scripts/world/ground_height.gd")
const UiCore := preload("res://scripts/ui/factorio/ui_core_native.gd")

## The most arrows at once: every entry the bridge lists of a kind (its alerts.lua PER_KIND).
const MAX_ARROWS := 40
## alert-arrow.png's orange, for drawing without a Factorio install.
const ORANGE := Color(1.0, 0.6, 0.15)

## factorio_ui.gd.
var ui = null
## What the last frame drew: [{"at" (this control's space), "angle", ...}] (pins_pack_hud's arrows).
var arrows: Array = []
var _entries: Array = []  # as pins, for pins_pack_hud
var _tiles := PackedVector2Array()
var _heights := PackedFloat64Array()


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	texture_filter = Kit.ICON_FILTER
	_show([])


## The hovered alert's entries (alerts.gd hover_changed), [] when none is hovered.
func show_entries(list: Array) -> void:
	_show(list.slice(0, MAX_ARROWS))


func _show(list: Array) -> void:
	_entries.clear()
	_tiles.clear()
	_heights.clear()
	for e: Dictionary in list:
		var at: Vector2 = e["position"]
		var si := int(e.get("si", 0))
		_entries.append({"i": _entries.size(), "si": si if si != 0 else int(ui.model.character_si), "av": true})
		_tiles.append(at)
		_heights.append(GroundHeight.lift(Vector3(at.x, 0.0, at.y)).y)
	if _entries.is_empty():
		arrows = []
	visible = not _entries.is_empty()
	set_process(visible)


func _process(_delta: float) -> void:
	queue_redraw()


func _draw() -> void:
	arrows = []
	if _entries.is_empty() or (ui.space_map != null and ui.space_map.is_open()):
		return
	var map_open: bool = ui.map_open()
	var cam := get_viewport().get_camera_3d()
	if not map_open and cam == null:
		return
	var map_points := PackedVector2Array()
	if map_open:
		var mv: Control = ui.map_view
		var mv_xf := mv.get_global_transform_with_canvas()
		for at in _tiles:
			map_points.append(mv_xf * mv.tiles_to_screen(at))
	var packed: Dictionary = UiCore.get_instance().pins_pack_hud(_entries, ui.pins_hud.shown_surface(), false, Vector2.ZERO,
		_tiles, _heights, map_open, map_points,
		cam.global_transform if cam != null else Transform3D(), cam.get_camera_projection() if cam != null else Projection(),
		cam.near if cam != null else 0.05, get_global_transform_with_canvas().affine_inverse(), size, Kit.scale)
	arrows = packed["arrows"]
	var tex := GuiAssets.core_sprite("arrows/alert-arrow.png")
	for a: Dictionary in arrows:
		var sz: Vector2 = a["arrow_sz"]
		draw_set_transform(a["at"], float(a["angle"]))
		if tex != null:
			draw_texture_rect(tex, Rect2(-sz * 0.5, sz), false)
		else:
			draw_colored_polygon(PackedVector2Array([Vector2(0, -sz.y * 0.5), Vector2(sz.x * 0.5, 0), Vector2(-sz.x * 0.5, 0)]), ORANGE)
			draw_rect(Rect2(-sz.x * 0.25, 0, sz.x * 0.5, sz.y * 0.5), ORANGE)
	draw_set_transform(Vector2.ZERO)
