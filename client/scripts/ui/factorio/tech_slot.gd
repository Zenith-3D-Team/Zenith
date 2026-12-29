extends Button
## One of Factorio's technology slots (72x100 at 100%): the technology_slot image for its state
## (yellow available, green researched, red not yet available, orange conditionally available;
## toggled is the highlighted look),
## its icon, the science packs it costs on the band at the bottom, the research progress bar when
## it is being researched and its place in the queue. `compact` draws a 40x40 slot-sized version
## for the queue.

const Kit := preload("res://scripts/ui/factorio/kit.gd")
const GuiAssets := preload("res://scripts/ui/factorio/gui_assets.gd")

## By the mod's state 0/1/2, then the client's own 3: not yet available, but Start research queues it
## with what it needs (research_window.gd slot_state), Factorio's conditionally_available_technology_slot.
const STATES := ["unavailable", "available", "researched", "conditional"]
const CONDITIONAL := 3

var tech := ""
var state := 1
var packs: Array = []  # science pack names
## 0..1 while it is being researched, else -1.
var progress := -1.0
## Its place in the research queue (1 = being researched), or 0.
var queue_place := 0
var compact := false
## Tooltip lines under the name, as Kit.tooltip takes them.
var tip_lines: Array = []
## When valid, called for the tooltip lines instead (the technology screen's list works them out on hover).
var tip_fn := Callable()
## The name shown (an infinite technology's with its level); the technology's own when empty.
var title := ""
## Drawn in the top right corner: "∞" for infinite technologies.
var level_text := ""
## The level shown in the badge on the strip over the packs (levelled technologies), or 0.
var level := 0
## The level range on the strip's right ("1 - ∞" for infinite ones), or "".
var level_range := ""
## The selected technology's large card in the tree.
var big := false

## The strip between the icon and the packs, and the level badge on it, by state (measured on
## Factorio's tree at 100%). The orange ones are the middles of style.lua's level_range_band and
## level_band on its row of the GUI atlas (x 397 and 381, y 153), which the others match within 6.
const STRIP := [Color8(141, 42, 41), Color8(117, 97, 24), Color8(0, 114, 25), Color8(147, 86, 2)]
const BADGE := [Color8(255, 215, 214), Color8(255, 238, 178), Color8(166, 255, 172), Color8(255, 235, 207)]
const STRIP_HEIGHT := 12

## A queued technology's red remove button (research_queue_cancel_button, 32x20). Its place is worked out from the
## style data: with the 40x20 research_queue_drag_handle it is as wide as the slot, and as high as the band of packs.
const REMOVE_SIZE := Vector2(32, 20)
const REMOVE_AT := Vector2(40, 80)
var remove_button: Button
## The handle beside it that drags the slot to another place in the queue (research_queue_drag_handle), and its
## tint by state (tinted_draggable_space in style.lua).
const HANDLE_AT := Vector2(0, 80)
const HANDLE_SIZE := Vector2(40, 20)
const HANDLE_TINT := [Color8(157, 89, 88), Color8(143, 123, 61), Color8(170, 230, 151), Color8(143, 123, 61)]
var drag_handle: Control


func _init() -> void:
	focus_mode = Control.FOCUS_NONE
	toggle_mode = true
	texture_filter = Kit.ICON_FILTER


func setup(name: String, new_state: int, new_packs: Array, small := false) -> void:
	tech = name
	state = clampi(new_state, 0, STATES.size() - 1)
	packs = new_packs
	compact = small
	theme_type_variation = "FTech" + str(STATES[state]).capitalize()
	custom_minimum_size = Kit.pxv(40, 40) if compact else Kit.pxv(72, 100)
	tooltip_text = Kit.tech_name(name)
	queue_redraw()


## Shows a red button that calls `action` while the mouse is on the slot.
func add_remove_button(tip: String, action: Callable) -> void:
	remove_button = Kit.close_button()
	remove_button.name = "Remove"
	remove_button.theme_type_variation = "FRedButton"
	remove_button.add_theme_color_override("icon_normal_color", Kit.BLACK)
	remove_button.tooltip_text = tip
	remove_button.custom_minimum_size = Kit.pxv(REMOVE_SIZE.x, REMOVE_SIZE.y)
	remove_button.position = Kit.pxv(REMOVE_AT.x, REMOVE_AT.y)
	remove_button.visible = false
	remove_button.pressed.connect(action)
	add_child(remove_button)
	for c: Control in [self, remove_button]:
		_show_when_hovered(c)


## Shows a handle while the mouse is on the slot; dragging it carries {"queue_tech": tech}, the slot with the mouse.
## `can` and `drop` (as set_drag_forwarding takes them) are what the slot does with another's.
func add_drag_handle(can: Callable, drop: Callable) -> void:
	drag_handle = Kit.panel("FTintedDraggable")
	drag_handle.name = "DragHandle"
	drag_handle.self_modulate = HANDLE_TINT[state]
	drag_handle.custom_minimum_size = Kit.pxv(HANDLE_SIZE.x, HANDLE_SIZE.y)
	drag_handle.position = Kit.pxv(HANDLE_AT.x, HANDLE_AT.y)
	drag_handle.mouse_default_cursor_shape = Control.CURSOR_DRAG
	drag_handle.visible = false
	var drag := func(_at: Vector2) -> Variant:
		var preview := TextureRect.new()
		preview.texture = GuiAssets.tech_icon(tech)
		preview.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		preview.size = Kit.pxv(48, 48)
		preview.modulate.a = 0.7
		drag_handle.set_drag_preview(preview)
		return {"queue_tech": tech}
	drag_handle.set_drag_forwarding(drag, can, drop)
	set_drag_forwarding(Callable(), can, drop)
	remove_button.set_drag_forwarding(Callable(), can, drop)
	add_child(drag_handle)
	_show_when_hovered(drag_handle)


## Deferred: going onto the button or the handle leaves the slot first.
func _show_when_hovered(c: Control) -> void:
	c.mouse_entered.connect(_show_tools, CONNECT_DEFERRED)
	c.mouse_exited.connect(_show_tools, CONNECT_DEFERRED)


func _show_tools() -> void:
	var on: Control = get_viewport().gui_get_hovered_control() if is_inside_tree() else null
	for c: Control in [remove_button, drag_handle]:
		if c != null:
			c.visible = on != null and (on == self or is_ancestor_of(on))


func set_progress(value: float, place: int) -> void:
	if not is_equal_approx(value, progress) or place != queue_place:
		progress = value
		queue_place = place
		queue_redraw()


func _make_custom_tooltip(_for_text: String) -> Object:
	var lines: Array = tip_fn.call() if tip_fn.is_valid() else tip_lines
	return Kit.tooltip(title if title != "" else Kit.tech_name(tech), preload("res://scripts/ui/factorio/mod_owners.gd").lead("technology", tech, lines))


func _draw() -> void:
	var icon := GuiAssets.tech_icon(tech)
	var band := 0.0 if compact else float(Kit.px(20))
	var strip := 0.0 if compact else float(Kit.px(STRIP_HEIGHT))
	var area := Rect2(Vector2.ZERO, Vector2(size.x, size.y - band - strip)).grow(-Kit.px(4 if not compact else 3))
	var side := minf(area.size.x, area.size.y)
	var rect := Rect2(area.get_center() - Vector2(side, side) * 0.5, Vector2(side, side))
	if icon != null:
		draw_texture_rect(icon, rect, false)
	else:
		var pack := str(packs[0]) if not packs.is_empty() else "automation-science-pack"
		draw_texture_rect(Kit.item_icon(pack), rect.grow(-side * 0.15), false)
	if not compact:
		var strip_rect := Rect2(Kit.px(2), size.y - band - strip, size.x - Kit.px(4), strip)
		draw_rect(strip_rect, STRIP[state])
		_draw_level(strip_rect)
		var band_rect := Rect2(Kit.px(2), size.y - band, size.x - Kit.px(4), band - Kit.px(2))
		var box: StyleBox = get_theme_stylebox("panel", "FTechBand" + str(STATES[state]).capitalize())
		if box != null:
			draw_style_box(box, band_rect)
		var n := packs.size()
		var icon_side := float(Kit.px(16))
		var step := icon_side - Kit.px(4) if n > 4 else icon_side  # ingredient_icon_overlap
		var x := band_rect.get_center().x - (step * (n - 1) + icon_side) * 0.5
		for p in packs:
			draw_texture_rect(Kit.item_icon(str(p)), Rect2(x, band_rect.get_center().y - icon_side * 0.5, icon_side, icon_side), false)
			x += step
	if progress >= 0.0:
		var h := float(Kit.px(4))
		var y := size.y - band - strip - h - Kit.px(2)
		var bar := Rect2(Kit.px(4), y, size.x - Kit.px(8), h)
		draw_rect(bar, Color(0, 0, 0, 0.7))
		draw_rect(Rect2(bar.position, Vector2(bar.size.x * clampf(progress, 0.0, 1.0), h)), Color(0.2, 1.0, 0.2))
	if level_text != "" and not compact and level == 0:
		var lf := Kit.font("bold")
		var lfs := Kit.px(14)
		var lw := lf.get_string_size(level_text, HORIZONTAL_ALIGNMENT_LEFT, -1, lfs).x
		var lpos := Vector2(size.x - lw - Kit.px(6), Kit.px(16))
		draw_string_outline(lf, lpos, level_text, HORIZONTAL_ALIGNMENT_LEFT, -1, lfs, Kit.px(3), Color(0, 0, 0, 0.9))
		draw_string(lf, lpos, level_text, HORIZONTAL_ALIGNMENT_LEFT, -1, lfs, Kit.YELLOW_TEXT)
	if queue_place > 0:
		var f := Kit.font("bold")
		var fs := Kit.px(14)
		var pos := Vector2(Kit.px(5), Kit.px(16))
		draw_string_outline(f, pos, str(queue_place), HORIZONTAL_ALIGNMENT_LEFT, -1, fs, Kit.px(3), Color(0, 0, 0, 0.9))
		draw_string(f, pos, str(queue_place), HORIZONTAL_ALIGNMENT_LEFT, -1, fs, Kit.WHITE)


## Factorio's level badge (a light box with the level in dark bold) at the strip's left, and an
## infinite technology's range ("1 - ∞") at its right.
func _draw_level(strip: Rect2) -> void:
	var f := Kit.font("bold")
	var fs := Kit.px(12)
	if level > 0:
		var text := str(level)
		var w := maxf(f.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x + Kit.px(10), Kit.px(26))
		var box := Rect2(strip.position, Vector2(w, strip.size.y))
		draw_rect(box, BADGE[state])
		var tw := f.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x
		draw_string(f, Vector2(box.get_center().x - tw * 0.5, box.end.y - Kit.px(2)), text, HORIZONTAL_ALIGNMENT_LEFT, -1, fs, Color8(30, 30, 30))
	if level_range != "":
		var rw := f.get_string_size(level_range, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x
		draw_string(f, Vector2(strip.end.x - rw - Kit.px(4), strip.end.y - Kit.px(2)), level_range, HORIZONTAL_ALIGNMENT_LEFT, -1, fs, BADGE[state])
