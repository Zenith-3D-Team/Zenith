extends Control
## Factorio 2.0's pins on the screen (QOL M3; pins.gd keeps them). Over the world (and over the map
## view while it is open) every pin on the shown surface has Factorio's pin marker where it is
## (utility sprite pin_center, its point on the pin); one off the screen whose "Always visible" is
## on gets Factorio's arrow at the screen's edge pointing to it (pin_arrow) with the distance from
## the character ("123 m"), and its label. Under the minimap, Factorio's list of pins (pins_frame:
## 250 wide, rows of 28, ten before it scrolls): a click looks at the pin (the remote view, as a gps
## link does), the pencil opens Factorio's "Pin settings" (Label, Always visible, Preview distance),
## the cross removes it. With the spidertron remote held, a right click on a row (or on a marker or
## arrow, player_input.gd asks pin_at) sends the selected spidertrons to the pin (2.1.7).
## The preview a pin's tooltip shows in Factorio (a camera "Preview distance" tiles round it) isn't
## drawn; the setting is kept.

const Kit := preload("res://scripts/ui/factorio/kit.gd")
const GuiAssets := preload("res://scripts/ui/factorio/gui_assets.gd")
const GroundHeight := preload("res://scripts/world/ground_height.gd")
const Pins := preload("res://scripts/ui/factorio/pins.gd")
const MapTagDialog := preload("res://scripts/ui/factorio/map_tag_dialog.gd")
const UiCore := preload("res://scripts/ui/factorio/ui_core_native.gd")

## pin_center: 240x240 at scale 0.5 (GUI px), the pin's point in its middle; the marker's body
## stands above it (for clicks).
const MARKER := 120.0
const BODY := Rect2(-17.0, -52.0, 34.0, 52.0)
## pin_arrow: 42x55 at scale 0.5, pointing up.
const ARROW := Vector2(21.0, 27.5)
## The arrows stay this far in from the screen's edge (GUI px).
const EDGE := 34.0
## The pins' yellow (pin-center.png's), for drawing without a Factorio install.
const YELLOW := Color(1.0, 0.8, 0.25)
## Factorio's pins_frame and pins_scroll_pane (core/prototypes/style.lua).
const LIST_WIDTH := 250
const ROW := 28
const ROWS := 10
## The list's distances are written again this often.
const LIST_MSEC := 250

var pins := Pins.new()
## factorio_ui.gd: the map view, the model's surfaces, the character, the remote view.
var ui = null
## Factorio's list of pins under the minimap.
var list := PanelContainer.new()
## Factorio's "Pin settings".
var dialog := PanelContainer.new()
## What the last frame drew: [pin index, Rect2 in this control's space] per marker and arrow.
var hits: Array = []
var _rows := VBoxContainer.new()
var _scroll := ScrollContainer.new()
var _label_field := LineEdit.new()
var _always := CheckBox.new()
var _preview := SpinBox.new()
var _editing := -1
var _list_dirty := true
var _list_msec := 0
var _drew := false


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	texture_filter = Kit.ICON_FILTER
	_build_list()
	_build_dialog()
	pins.changed.connect(func() -> void: _list_dirty = true)


func _process(_delta: float) -> void:
	visible = Pins.on
	if not Pins.on:
		return
	pins.use_save()
	pins.query()
	var now := Time.get_ticks_msec()
	if _list_dirty:
		_list_dirty = false
		_rebuild_list()
	elif now - _list_msec >= LIST_MSEC:
		_list_msec = now
		_update_distances()
	if not pins.list.is_empty() or _drew:
		queue_redraw()


## The surface the screen shows: the map's while it is open, the remote view's, else the character's.
func shown_surface() -> int:
	if ui == null:
		return 0
	if ui.map_open():
		return int(ui.model.shown_surface())
	if ui.remote and int(ui.viewing_si) != 0:
		return int(ui.viewing_si)
	return int(ui.model.character_si)


func _movers():
	var player = ui.player if ui != null else null
	return player.get("movers") if player != null else null


## Where the character is (tiles) when it is on `si`, else Vector2.INF.
func _character_at(si: int) -> Vector2:
	if ui == null or (si != 0 and int(ui.model.character_si) != 0 and si != int(ui.model.character_si)):
		return Vector2.INF
	return ui.character_on_map()[0]


## A place (tiles, `h` tiles up) on the screen: [point in this control's space, in front of the
## camera]. Behind the camera the point is only a direction away from the middle. [] without a view.
func screen_of(at: Vector2, h := 0.0) -> Array:
	var to_self := get_global_transform_with_canvas().affine_inverse()
	if ui != null and ui.map_open():
		var mv: Control = ui.map_view
		return [to_self * (mv.get_global_transform_with_canvas() * mv.tiles_to_screen(at)), true]
	var cam := get_viewport().get_camera_3d() if is_inside_tree() else null
	if cam == null:
		return []
	var p := GroundHeight.lift(Vector3(at.x, h, at.y))
	return UiCore.get_instance().pins_unproject_3d(cam.global_transform, cam.get_camera_projection(), cam.near, to_self, size, p)


## Where an arrow to `p` (off the screen) stands: on the frame `inset` in from the screen's edge
## (less on a tiny window), on the line from the middle to it.
static func edge_point(view: Rect2, p: Vector2, inset: float) -> Vector2:
	return UiCore.get_instance().pins_edge_point(view, p, inset)


func _draw() -> void:
	hits.clear()
	_drew = false
	if ui == null or pins.list.is_empty() or (ui.get("space_map") != null and ui.space_map.is_open()):
		return
	var si := shown_surface()
	var me := _character_at(si)
	var movers = _movers()
	var map_open: bool = ui.map_open()
	var cam := get_viewport().get_camera_3d() if (not map_open and is_inside_tree()) else null
	if not map_open and cam == null:
		return
	var resolved := PackedVector2Array()
	var heights := PackedFloat64Array()
	var map_pts := PackedVector2Array()
	var count := pins.list.size()
	resolved.resize(count)
	if map_open:
		map_pts.resize(count)
		var mv: Control = ui.map_view
		var mv_xf: Transform2D = mv.get_global_transform_with_canvas()
		for k in count:
			var pin: Dictionary = pins.list[k]
			var at := pins.where(pin, movers)
			resolved[k] = at
			map_pts[k] = mv_xf * mv.tiles_to_screen(at)
	else:
		heights.resize(count)
		for k in count:
			var pin: Dictionary = pins.list[k]
			var at := pins.where(pin, movers)
			resolved[k] = at
			heights[k] = GroundHeight.lift(Vector3(at.x, float(pin["h"]), at.y)).y
	var to_self := get_global_transform_with_canvas().affine_inverse()
	var cam_xf := cam.global_transform if cam != null else Transform3D()
	var cam_proj := cam.get_camera_projection() if cam != null else Projection()
	var cam_near := cam.near if cam != null else 0.05
	var packed: Dictionary = UiCore.get_instance().pins_pack_hud(pins.list, si, me != Vector2.INF,
		me if me != Vector2.INF else Vector2.ZERO, resolved, heights, map_open, map_pts,
		cam_xf, cam_proj, cam_near, to_self, size, Kit.scale)
	hits = packed["hits"]
	_drew = bool(packed["drew"])
	var marker_tex := GuiAssets.core_sprite("arrows/pin-center.png")
	var arrow_tex := GuiAssets.core_sprite("arrows/pin-arrow.png")
	var side := float(Kit.px(MARKER))
	for m: Dictionary in packed["markers"]:
		var p: Vector2 = m["p"]
		if marker_tex != null:
			draw_texture_rect(marker_tex, Rect2(p - Vector2(side, side) * 0.5, Vector2(side, side)), false)
		else:
			var r := float(Kit.px(11))
			draw_colored_polygon(PackedVector2Array([p, p + Vector2(-r, -r * 2.2), p + Vector2(r, -r * 2.2)]), YELLOW)
			draw_circle(p + Vector2(0, -r * 2.4), r, YELLOW)
		var lbl := str(m["lbl"])
		if lbl != "":
			_text(Vector2(p.x, float(m["lbl_y"])), lbl)
	for a: Dictionary in packed["arrows"]:
		var edge_at: Vector2 = a["at"]
		var sz: Vector2 = a["arrow_sz"]
		draw_set_transform(edge_at, float(a["angle"]))
		if arrow_tex != null:
			draw_texture_rect(arrow_tex, Rect2(-sz * 0.5, sz), false)
		else:
			draw_colored_polygon(PackedVector2Array([Vector2(0, -sz.y * 0.5), Vector2(sz.x * 0.5, 0), Vector2(-sz.x * 0.5, 0)]), YELLOW)
			draw_rect(Rect2(-sz.x * 0.2, 0, sz.x * 0.4, sz.y * 0.5), YELLOW)
		draw_set_transform(Vector2.ZERO)
		var text_at: Vector2 = a["text_at"]
		var lines: PackedStringArray = a["lines"]
		var step16 := float(a["step16"])
		var off6 := float(a["off6"])
		for i in lines.size():
			_text(text_at + Vector2(0, step16 * (i - (lines.size() - 1) * 0.5) + off6), str(lines[i]))


## A line of text centred on `at` (its baseline), outlined as Factorio's HUD text over the world.
func _text(at: Vector2, text: String) -> void:
	var font := Kit.font("semibold")
	if font == null:
		font = ThemeDB.fallback_font
	var fs := Kit.px(15)
	var w := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x
	var pos := Vector2(at.x - w * 0.5, at.y)
	draw_string_outline(font, pos, text, HORIZONTAL_ALIGNMENT_LEFT, -1, fs, Kit.px(4), Color(0, 0, 0, 0.85))
	draw_string(font, pos, text, HORIZONTAL_ALIGNMENT_LEFT, -1, fs, Color.WHITE)


## Alt+right click on the map view at `at` (tiles): a pin's marker or arrow under the mouse taken
## away, else the place pinned (or its pin taken away) on the map's surface.
func map_pin(at: Vector2) -> bool:
	if not Pins.on or ui == null:
		return false
	if ui.player != null and ui.player.has_method("alt_clicked"):
		ui.player.alt_clicked()
	var on := pin_at(get_local_mouse_position())
	if not on.is_empty():
		pins.remove(int(on["i"]))
	else:
		pins.toggle(at, int(ui.model.shown_surface()))
	return true


## The pin whose marker or arrow was drawn at `p` (this control's space), or {}.
func pin_at(p: Vector2) -> Dictionary:
	for k in range(hits.size() - 1, -1, -1):
		var h: Array = hits[k]
		if (h[1] as Rect2).has_point(p):
			return pins.by_index(int(h[0]))
	return {}


# --- the list under the minimap -----------------------------------------------------------------

func _build_list() -> void:
	list.name = "PinsList"
	list.theme_type_variation = "FDeepFrame"
	list.mouse_filter = Control.MOUSE_FILTER_STOP
	list.visible = false
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_scroll.focus_mode = Control.FOCUS_NONE
	list.add_child(_scroll)
	_rows.add_theme_constant_override("separation", 0)
	_rows.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_scroll.add_child(_rows)
	add_child(list)


## The text a pin goes by: its label, else what it pins, else its place.
func pin_name(pin: Dictionary) -> String:
	if str(pin["lbl"]) != "":
		return str(pin["lbl"])
	if str(pin["p"]) != "":
		return Kit.entity_name(str(pin["p"]))
	var at: Vector2 = pin["at"]
	return "%d, %d" % [floori(at.x), floori(at.y)]


func _rebuild_list() -> void:
	for c in _rows.get_children():
		_rows.remove_child(c)
		c.queue_free()
	list.visible = Pins.on and not pins.list.is_empty()
	if not list.visible:
		close_dialog()
		return
	for pin: Dictionary in pins.list:
		_rows.add_child(_row(pin))
	var shown := mini(pins.list.size(), ROWS)
	_scroll.custom_minimum_size = Vector2(Kit.px(LIST_WIDTH), Kit.px(ROW * shown))
	list.reset_size()
	_update_distances()


func _row(pin: Dictionary) -> Control:
	var row := HBoxContainer.new()
	row.name = "Pin%d" % int(pin["i"])
	row.custom_minimum_size.y = Kit.px(ROW)
	row.add_theme_constant_override("separation", Kit.px(4))
	row.mouse_filter = Control.MOUSE_FILTER_STOP
	row.set_meta("pin", int(pin["i"]))
	row.tooltip_text = pin_name(pin)
	row.gui_input.connect(_on_row_input.bind(int(pin["i"])))
	var icon := TextureRect.new()
	icon.custom_minimum_size = Kit.pxv(ROW, ROW)
	icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	icon.texture = Kit.item_icon(str(pin["p"])) if str(pin["p"]) != "" else GuiAssets.core_sprite("icons/mip/pin.png")
	icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_child(icon)
	var name_label := Kit.label(pin_name(pin))
	name_label.name = "Name"
	name_label.clip_text = true
	name_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	name_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	row.add_child(name_label)
	var dist := Kit.label("")
	dist.name = "Distance"
	dist.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	row.add_child(dist)
	var edit := _small_button(GuiAssets.core_sprite("rename-icon.png"), "Edit pin", "✎")
	edit.name = "Edit"
	edit.pressed.connect(open_dialog.bind(int(pin["i"])))
	row.add_child(edit)
	var remove := _small_button(GuiAssets.core_sprite("icons/close.png"), "Remove pin", "×")
	remove.name = "Remove"
	remove.pressed.connect(func() -> void: pins.remove(int(pin["i"])))
	row.add_child(remove)
	return row


func _small_button(tex: Texture2D, tip: String, fallback: String) -> Button:
	var b := Button.new()
	b.theme_type_variation = "FFrameAction"
	b.custom_minimum_size = Kit.pxv(24, 24)
	b.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	b.focus_mode = Control.FOCUS_NONE
	b.tooltip_text = tip
	if tex != null:
		b.icon = tex
		b.expand_icon = true
		b.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
		b.add_theme_constant_override("icon_max_width", Kit.px(16))
	else:
		b.text = fallback
	return b


func _update_distances() -> void:
	var movers = _movers()
	for row in _rows.get_children():
		var pin := pins.by_index(int(row.get_meta("pin", -1)))
		var label := row.get_node_or_null("Distance") as Label
		if pin.is_empty() or label == null:
			continue
		var me := _character_at(int(pin["si"]))
		label.text = Pins.distance_text(me.distance_to(pins.where(pin, movers))) if me != Vector2.INF else ""


## Places the list at the right edge from `top` down (factorio_ui.gd's layout, under the minimap);
## the next piece's top.
func place_list(right: float, top: float, gap: float) -> float:
	if not list.visible:
		return top
	list.reset_size()
	list.global_position = Vector2(right - list.size.x, top)
	if dialog.visible:
		dialog.reset_size()
		dialog.global_position = Vector2(maxf(0.0, list.global_position.x - dialog.size.x - gap), top)
	return top + list.size.y + gap


func _on_row_input(event: InputEvent, i: int) -> void:
	var mb := event as InputEventMouseButton
	if mb == null or not mb.pressed:
		return
	if mb.button_index == MOUSE_BUTTON_LEFT:
		look_at_pin(i)
		accept_event()
	elif mb.button_index == MOUSE_BUTTON_RIGHT and send_spiders(i):
		accept_event()


## Looks at a pin (the remote view there), as a gps link does; another surface's only says so.
func look_at_pin(i: int) -> void:
	var pin := pins.by_index(i)
	if pin.is_empty() or ui == null:
		return
	var at := pins.where(pin, _movers())
	if int(ui.model.character_si) != 0 and int(pin["si"]) != int(ui.model.character_si):
		var surface := str(ui.model.map_surface(int(pin["si"])).get("name", ""))
		ui.hud_message("That is on %s" % surface if surface != "" else "That is on another surface")
		return
	ui.remote_view(at)


## With the spidertron remote held: the selected spidertrons go to the pin (2.1.7). False when
## the remote isn't held.
func send_spiders(i: int) -> bool:
	var player = ui.player if ui != null else null
	if player == null or str(player.get("cursor_tool")) != "spidertron":
		return false
	var pin := pins.by_index(i)
	if pin.is_empty():
		return false
	# A place on another surface than the one shown means nothing to the spidertrons here.
	var shown := int(ui.model.viewed_si) if int(ui.model.viewed_si) != 0 else int(ui.model.character_si)
	if shown != 0 and int(pin["si"]) != shown:
		ui.hud_message("That is on another surface")
		return true
	var said: String = player.spider_remote.go(pins.where(pin, _movers()), false)
	if said != "" and ui.has_method("hud_message"):
		ui.hud_message(said)
	return true


# --- Pin settings ---------------------------------------------------------------------------------

func _build_dialog() -> void:
	dialog.name = "PinSettings"
	dialog.theme_type_variation = "FFrame"
	dialog.mouse_filter = Control.MOUSE_FILTER_STOP
	dialog.visible = false
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", Kit.px(8))
	dialog.add_child(box)
	var bar := Kit.title_bar("Pin settings", true)
	(bar.get_child(bar.get_child_count() - 1) as Button).pressed.connect(close_dialog)
	box.add_child(bar)
	var inner := Kit.panel("FShallowFrame")
	box.add_child(inner)
	var rows := VBoxContainer.new()
	rows.add_theme_constant_override("separation", Kit.px(8))
	inner.add_child(rows)
	rows.add_child(Kit.label("Label", "FHeading"))
	_label_field.custom_minimum_size = Vector2(Kit.px(260), Kit.px(28))
	_label_field.max_length = 200
	MapTagDialog._style_textbox(_label_field)
	_label_field.text_submitted.connect(func(_t: String) -> void: _confirm())
	rows.add_child(_label_field)
	_always.text = "Always visible"
	_always.focus_mode = Control.FOCUS_NONE
	rows.add_child(_always)
	rows.add_child(Kit.label("Preview distance", "FHeading"))
	_preview.min_value = 0
	_preview.max_value = Pins.PREVIEW_MAX
	_preview.step = 1
	_preview.rounded = true
	rows.add_child(_preview)
	var buttons := HBoxContainer.new()
	buttons.add_theme_constant_override("separation", Kit.px(8))
	box.add_child(buttons)
	var cancel := Button.new()
	cancel.theme_type_variation = "FBackButton"
	cancel.text = "Cancel"
	cancel.focus_mode = Control.FOCUS_NONE
	cancel.pressed.connect(close_dialog)
	buttons.add_child(cancel)
	var space := Kit.panel("FDraggable")
	space.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	space.custom_minimum_size.y = Kit.px(32)
	buttons.add_child(space)
	var delete := Button.new()
	delete.name = "Delete"
	delete.theme_type_variation = "FRedButton"
	delete.text = "Delete"
	delete.focus_mode = Control.FOCUS_NONE
	delete.custom_minimum_size.y = Kit.px(32)
	delete.pressed.connect(func() -> void:
		pins.remove(_editing)
		close_dialog())
	buttons.add_child(delete)
	var ok := Button.new()
	ok.name = "Confirm"
	ok.theme_type_variation = "FConfirmButton"
	ok.text = "Confirm"
	ok.focus_mode = Control.FOCUS_NONE
	ok.pressed.connect(_confirm)
	buttons.add_child(ok)
	add_child(dialog)


func open_dialog(i: int) -> void:
	var pin := pins.by_index(i)
	if pin.is_empty():
		return
	_editing = i
	_label_field.text = str(pin["lbl"])
	_always.button_pressed = bool(pin["av"])
	_preview.value = int(pin["pd"])
	dialog.visible = true
	_label_field.grab_focus.call_deferred()


func close_dialog() -> void:
	dialog.visible = false
	_editing = -1


func _confirm() -> void:
	if _editing >= 0:
		pins.edit(_editing, _label_field.text, _always.button_pressed, int(_preview.value))
	close_dialog()


## Esc closes the dialog first (factorio_ui.gd's escape chain).
func escape() -> bool:
	if dialog.visible:
		close_dialog()
		return true
	return false
