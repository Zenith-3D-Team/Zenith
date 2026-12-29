extends Button
## One of Factorio's item slots (40x40 at 100%): the slot image (theme_type_variation FSlot,
## FSlotButton or FRedSlotButton), the item's 32x32 icon and its count in the bottom-right corner
## in Factorio's count font (bold 13 with a black border). A "ghost" slot (a quickbar pin with none
## left) draws its icon faded and no count; a "hand" slot is where the stack in the cursor came
## from (Factorio's hand icon over the faded item). `progress` draws the crafting queue's orange pie,
## `empty_icon` the faint placeholder of an empty gun, ammo or armour slot. Space Age: a stack
## better than normal quality shows the quality's icon in the bottom-left corner, and a spoiling
## stack its freshness as a bar along the top (green fresh, red about to spoil); set_extra() takes
## both from a slot dictionary. Hovering shows a Factorio tooltip; slots can be dragged onto
## others that accept an item.

const Kit := preload("res://scripts/ui/factorio/kit.gd")
const GuiAssets := preload("res://scripts/ui/factorio/gui_assets.gd")
const SignalKit := preload("res://scripts/ui/factorio/signal_kit.gd")
const Switches := preload("res://scripts/switches.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

static var _nat_inst: RefCounted = null


static func _nat() -> RefCounted:
	if _nat_inst == null:
		NativeLibrary.ensure()
		if ClassDB.class_exists(&"FactorioUiNative"):
			_nat_inst = ClassDB.instantiate(&"FactorioUiNative")
	return _nat_inst

## crafting_queue_slot's pie_progress_color.
const PIE_COLOR := Color(0.98, 0.66, 0.22, 0.5)
const HIGHLIGHT_MS := 1000.0

static var slot_flash := not Switches.has("--inv-slot-flash=off")
static var slots_refresh_lean := Switches.on("--slots-refresh-lean")
var highlight_until := 0
## I2 (Factorio 2.1.8, "Hovering fixed item slot highlights items in inventory"): lit, steadily (not
## the new-item flash), while the mouse is over a slot the machine fixes to this item (an assembler's
## ingredient or product, a lab's pack) or a hand-crafting recipe that takes it (ui_model.gd
## hover_lights); `--inv-hover-highlight=off`: never, as before.
static var hover_highlight := Switches.on("--inv-hover-highlight")
const HOVER_LIT_ALPHA := 0.45
var hover_lit := false

## Mouse button pressed on the slot (MOUSE_BUTTON_LEFT/RIGHT/MIDDLE), with Shift held or not.
signal clicked(button_index: int, shift: bool)

var item := ""
## The type when the slot shows a signal ("recipe", "quality"... signal_kit.gd); "": an item, or whatever has that name.
var signal_type := ""
## -1 hides the count.
var count := -1
var ghost := false
## Ctrl was held for the latest click.
var ctrl := false
## The stack in the cursor came from this slot: Factorio's hand icon on the emptied slot. When only
## part of the stack was picked up (right click) the slot shows what is left, `hand_left`, instead.
var hand := false
var hand_left := -1
## Which inventory slot this is (factorio_ui.gd finds the slot under the mouse while a held stack
## is dragged across slots): the role ("main", "chest", ...) and 1-based index; "" for other slots.
var slot_role := ""
var slot_index := 0
## A held stack is being spread across slots (factorio_ui.gd): no drag-and-drop meanwhile.
static var spreading := false
## 0..1 draws a progress pie over the slot; below 0 none.
var progress := -1.0
## The item's picture, GUI pixels across (smaller slots draw it smaller).
var icon_px := 32
## Drawn faintly while the slot is empty (e.g. GuiAssets.core_sprite("icons/mip/empty-gun-slot.png")).
var empty_icon: Texture2D = null
var tip_title := ""
## Tooltip lines: [text] or [text, item for an icon].
var tip_lines: Array = []
## When valid, called for the lines as the tooltip opens instead of tip_lines: what may have arrived
## since the slot was made (an assembler's recipe's details from Factoriopedia, J14).
var tip_fn := Callable()
## Dragging this slot carries this item ("" disables dragging).
var drag_item := ""
## Called with the item dropped on this slot; dropping is off while it is invalid.
var on_drop := Callable()
## Past a chest's limit bar: Factorio tints the slot red.
var blocked := false
## Factorio's item stats under every item slot's tooltip (stack size, fuel value, the entity it
## builds...): Callable(item) -> lines, set by factorio_ui.gd from Factoriopedia's data.
static var info := Callable()
## A blueprint's (or book's) picture under its tooltip's title, as Factorio's tooltip draws one
## (K11): Callable(slot) -> Control or null, set by factorio_ui.gd (planner_ui.gd tip_picture).
static var picture_for := Callable()
## Callable() -> proto_db.gd or null: the pictures' footprints and colours.
static var picture_protos := Callable()
const PICTURED := {"blueprint": true, "blueprint-book": true}
## A filter set on an empty slot: its item drawn faintly (inventory and inserter filters).
var filter_item := ""
## A filtered inventory / cargo / trunk slot: Factorio tints it blue (even while occupied).
var filtered := false
## Entity-window search highlight: 0 inactive, 1 matches search (yellow), -1 dimmed while searching.
var search_state := 0
## Remote-view ghost delivery request (Bug 8): faint icon + ghost count badge.
var ghost_req_item := ""
var ghost_req_count := 0
var ghost_req_quality := "normal"
## Remote-view pending bot removal (Bug 8): red X overlay over an occupied slot.
var removing := false


func set_ghost_request(req_item: String, req_count: int, req_quality := "normal") -> void:
	var changed: bool = ghost_req_item != req_item or ghost_req_count != req_count or ghost_req_quality != req_quality
	ghost_req_item = req_item
	ghost_req_count = req_count
	ghost_req_quality = req_quality
	if changed:
		queue_redraw()


func set_removing(on: bool) -> void:
	if removing != on:
		removing = on
		queue_redraw()
## The stack's quality ("" or "normal": none drawn) and freshness (0..1, below 0: doesn't spoil).
var quality := ""
var freshness := -1.0
## Rounds left in a magazine as a fraction (0..1), drawn as Factorio's thin green bar along the
## bottom left (item_ammo_magazine_left_bar_color); below 0, or a full magazine: none.
var ammo_bar := -1.0
## K13: a worn tool's durability left on its top one (0..1; below 0: whole, or not a tool), drawn as the
## same green bar (Factorio's item_tool_durability_bar_color).
var durability := -1.0
## A blueprint's, book's or planner's icons ([[signal type, name], ...]): Factorio draws them over
## the item, one big or up to four in a square.
var record_icons: Array = []
## Logistic request state: max limit (-1 none), status fulfillment background tint, and quality
## comparator ("=", "≠", "<", "≤", ">", "≥").
var max_count := -1
var status_tint := Color(0, 0, 0, 0)
var quality_comparator := ""

## Factorio's quality colours (quality.lua), for names in tooltips.
const QUALITY_COLORS := {"uncommon": Color8(43, 230, 43), "rare": Color8(25, 128, 255), "epic": Color8(180, 0, 255),
	"legendary": Color8(255, 166, 0)}
static var _quality_icons := {}


func _init() -> void:
	focus_mode = Control.FOCUS_NONE
	texture_filter = Kit.ICON_FILTER  # the slot images are drawn 1:1, so only the icon is filtered
	theme_type_variation = "FSlot"
	custom_minimum_size = Kit.pxv(Kit.SLOT, Kit.SLOT)
	button_mask = MOUSE_BUTTON_MASK_LEFT | MOUSE_BUTTON_MASK_RIGHT | MOUSE_BUTTON_MASK_MIDDLE
	set_process(false)


func set_highlight(until_ms: int) -> void:
	var target := until_ms if slot_flash else 0
	if target <= Time.get_ticks_msec():
		target = 0
	if target == highlight_until:
		return
	highlight_until = target
	set_process(highlight_until > 0)
	queue_redraw()


func set_hover_lit(on: bool) -> void:
	if on != hover_lit:
		hover_lit = on
		queue_redraw()


func set_filtered(on: bool) -> void:
	if on != filtered:
		filtered = on
		queue_redraw()


func set_search_state(state: int) -> void:
	if state != search_state:
		search_state = state
		queue_redraw()


func _process(_delta: float) -> void:
	if highlight_until <= Time.get_ticks_msec():
		highlight_until = 0
		set_process(false)
	queue_redraw()


func set_stack(new_item: String, new_count: int, is_ghost := false) -> void:
	if new_item == item and new_count == count and is_ghost == ghost:
		return
	item = new_item
	count = new_count
	ghost = is_ghost
	queue_redraw()


## A signal (signal_kit.gd's SignalID), or {} for an empty slot; `new_count` -1 hides the count.
func set_signal(sig: Dictionary, new_count := -1) -> void:
	var q := SignalKit.quality_of(sig)
	var type := SignalKit.type_of(sig) if not sig.is_empty() else ""
	if type != signal_type or q != quality:
		signal_type = type
		quality = q
		queue_redraw()
	set_stack(SignalKit.name_of(sig), new_count)


## The signal's picture is still being read (item_picker.gd): the slot is drawn without it.
var picture_later := false:
	set(v):
		if v != picture_later:
			picture_later = v
			queue_redraw()


func _picture() -> Texture2D:
	return Kit.item_icon(item) if signal_type == "" else SignalKit.icon(signal_type, item)


## Quality, freshness and a blueprint's icons from a slot dictionary ({"item", "count",
## "quality"?, "freshness"?, "icons"?}).
func set_extra(stack: Dictionary) -> void:
	var parsed: Dictionary = _nat().slot_parse_extra(stack)
	var q: String = str(parsed["quality"])
	var f: float = float(parsed["freshness"])
	var d: float = float(parsed["durability"])
	var i: Array = parsed["icons"]
	if q != quality or not is_equal_approx(f, freshness) or not is_equal_approx(d, durability) or i != record_icons:
		quality = q
		freshness = f
		durability = d
		record_icons = i
		queue_redraw()


## The quality's icon from the player's install (Space Age's quality mod), or null for normal.
static func quality_icon(q: String) -> Texture2D:
	if q == "" or q == "normal":
		return null
	if not _quality_icons.has(q):
		_quality_icons[q] = GuiAssets.data_sprite("quality/graphics/icons/quality-%s.png" % q)
	return _quality_icons[q]


## Tooltip lines for a stack's quality and freshness, as Factorio's item tooltip shows them.
static func extra_lines(stack: Dictionary) -> Array:
	return _nat().slot_extra_lines(stack, Kit.DISABLED_TEXT)


## Green while fresh, through yellow, to red about to spoil.
static func freshness_color(f: float) -> Color:
	return _nat().slot_freshness_color(f)


## What stays in a slot whose stack is in the cursor (hand_slot: [role, index, n picked up, 0: all]):
## -1 when the whole stack was taken.
static func hand_left_of(hand_slot: Array, stack: Dictionary) -> int:
	return int(_nat().slot_hand_left_of(hand_slot, stack))


## `left` >= 0: only part was picked up and that many stay in the slot (drawn as a normal stack).
func set_hand(on: bool, left := -1) -> void:
	if on != hand or left != hand_left:
		hand = on
		hand_left = left
		queue_redraw()


func set_progress(value: float) -> void:
	if not is_equal_approx(value, progress):
		progress = value
		queue_redraw()


## Updates a logistic request slot's max limit, fulfillment tint, and quality comparator.
func set_logistic_state(new_max: int, tint: Color, cmp := "") -> void:
	var clean_cmp := "" if cmp == "=" else cmp
	if new_max != max_count or not tint.is_equal_approx(status_tint) or clean_cmp != quality_comparator:
		max_count = new_max
		status_tint = tint
		quality_comparator = clean_cmp
		queue_redraw()


func set_tip(title: String, lines: Array = []) -> void:
	if slots_refresh_lean and title == tip_title and lines == tip_lines:
		return
	tip_title = title
	tip_lines = lines
	tooltip_text = title  # non-empty, so Godot asks _make_custom_tooltip


func _gui_input(event: InputEvent) -> void:
	var mb := event as InputEventMouseButton
	if mb != null and mb.pressed and mb.button_index in [MOUSE_BUTTON_LEFT, MOUSE_BUTTON_RIGHT, MOUSE_BUTTON_MIDDLE]:
		ctrl = mb.ctrl_pressed
		clicked.emit(mb.button_index, mb.shift_pressed)


func _draw() -> void:
	var icon_size := float(Kit.px(icon_px))
	var rect := Rect2((size - Vector2(icon_size, icon_size)) * 0.5, Vector2(icon_size, icon_size))
	if blocked:
		draw_rect(Rect2(Vector2.ZERO, size).grow(-Kit.px(2)), Color(0.75, 0.1, 0.1, 0.55))
	elif filtered:
		draw_rect(Rect2(Vector2.ZERO, size).grow(-Kit.px(2)), Color(0.2, 0.55, 0.9, 0.28))
	if status_tint.a > 0.0 and Switches.on("--logistic-status", true):
		draw_rect(Rect2(Vector2.ZERO, size).grow(-Kit.px(2)), status_tint)
	if highlight_until > 0:
		var now := Time.get_ticks_msec()
		if highlight_until > now:
			var a := 0.55 * clampf(float(highlight_until - now) / HIGHLIGHT_MS, 0.0, 1.0)
			draw_rect(Rect2(Vector2.ZERO, size).grow(-Kit.px(2)), Color(Kit.ORANGE, a))
	if hover_lit:
		draw_rect(Rect2(Vector2.ZERO, size).grow(-Kit.px(2)), Color(Kit.ORANGE, HOVER_LIT_ALPHA))
	if search_state == 1:
		var sr := Rect2(Vector2.ZERO, size).grow(-Kit.px(2))
		draw_rect(sr, Color(1.0, 0.85, 0.2, 0.30))
		draw_rect(sr, Color(1.0, 0.85, 0.2, 0.95), false, maxf(1.0, Kit.px(2)))
	if item == "":
		if ghost_req_item != "":
			draw_texture_rect(Kit.item_icon(ghost_req_item), rect, false, Color(0.75, 0.88, 1.0, 0.55))
			var rq_icon := quality_icon(ghost_req_quality)
			if rq_icon != null:
				var rqs := float(Kit.px(12))
				draw_texture_rect(rq_icon, Rect2(Vector2(Kit.px(2), size.y - rqs - Kit.px(2)), Vector2(rqs, rqs)), false, Color(1, 1, 1, 0.8))
			if ghost_req_count > 0:
				var gf := Kit.font("bold")
				var gfs := Kit.px(12)
				var gtxt := Kit.count_text(ghost_req_count)
				var gw := gf.get_string_size(gtxt, HORIZONTAL_ALIGNMENT_LEFT, -1, gfs).x
				var gpos := Vector2(size.x - gw - Kit.px(3), size.y - Kit.px(3))
				draw_string_outline(gf, gpos, gtxt, HORIZONTAL_ALIGNMENT_LEFT, -1, gfs, Kit.px(2), Color(0, 0, 0, 0.9))
				draw_string(gf, gpos, gtxt, HORIZONTAL_ALIGNMENT_LEFT, -1, gfs, Color(0.75, 0.9, 1.0, 0.95))
		elif filter_item != "":
			draw_texture_rect(Kit.item_icon(filter_item), rect, false, Color(1, 1, 1, 0.4))
		elif empty_icon != null:
			draw_texture_rect(empty_icon, rect, false, Color(1, 1, 1, 0.6))
		if search_state == -1:
			draw_rect(Rect2(Vector2.ZERO, size).grow(-Kit.px(2)), Color(0, 0, 0, 0.55))
		return
	var whole_hand := hand and hand_left < 0
	if whole_hand:
		# The whole stack is in the cursor: Factorio shows only its hand on the empty slot.
		var hand_icon := GuiAssets.core_sprite("icons/mip/slot-item-in-hand.png")
		if hand_icon != null:
			draw_texture_rect(hand_icon, rect, false)
		else:
			draw_texture_rect(_picture(), rect, false, Color(1, 1, 1, 0.35))
		return
	var faded := ghost
	if not picture_later:
		draw_texture_rect(_picture(), rect, false, Color(1, 1, 1, 0.45) if faded else Color.WHITE)
	draw_record_icons(self, record_icons, rect, Color(1, 1, 1, 0.45) if faded else Color.WHITE)
	if progress >= 0.0:
		_draw_pie(clampf(progress, 0.0, 1.0))
	var q_icon := quality_icon(quality)
	if q_icon != null:
		var qs := float(Kit.px(14))
		draw_texture_rect(q_icon, Rect2(Vector2(Kit.px(2), size.y - qs - Kit.px(2)), Vector2(qs, qs)), false)
	if quality_comparator != "":
		var cf := Kit.font("bold")
		var cfs := Kit.px(11)
		var cx := float(Kit.px(17)) if q_icon != null else float(Kit.px(3))
		var cpos := Vector2(cx, size.y - Kit.px(3))
		draw_string_outline(cf, cpos, quality_comparator, HORIZONTAL_ALIGNMENT_LEFT, -1, cfs, Kit.px(2), Color(0, 0, 0, 0.9))
		draw_string(cf, cpos, quality_comparator, HORIZONTAL_ALIGNMENT_LEFT, -1, cfs, Color(1.0, 0.88, 0.45))
	if freshness >= 0.0 and not faded:
		var bar := Rect2(Vector2(Kit.px(4), Kit.px(3)), Vector2(size.x - Kit.px(8), maxf(2.0, Kit.px(3))))
		draw_rect(bar, Color(0, 0, 0, 0.6))
		draw_rect(Rect2(bar.position, Vector2(bar.size.x * clampf(freshness, 0.0, 1.0), bar.size.y)), freshness_color(freshness))
	var bar_left := ammo_bar if ammo_bar >= 0.0 else durability
	if bar_left >= 0.0 and bar_left < 1.0 and not faded:
		var full := size.x - Kit.px(6)
		draw_rect(Rect2(Vector2(Kit.px(3), size.y - Kit.px(5)), Vector2(maxf(1.0, full * bar_left), maxf(2.0, Kit.px(2)))), Color(0, 1, 0))
	if max_count >= 0 and not faded:
		var mf := Kit.font("bold")
		var mfs := Kit.px(11)
		var mtext := Kit.count_text(max_count)
		var mw := mf.get_string_size(mtext, HORIZONTAL_ALIGNMENT_LEFT, -1, mfs).x
		var mpos := Vector2(size.x - mw - Kit.px(3), Kit.px(12))
		var mcol := Color(1.0, 0.72, 0.35) if max_count == 0 else Color(0.85, 0.9, 0.98)
		draw_string_outline(mf, mpos, mtext, HORIZONTAL_ALIGNMENT_LEFT, -1, mfs, Kit.px(2), Color(0, 0, 0, 0.9))
		draw_string(mf, mpos, mtext, HORIZONTAL_ALIGNMENT_LEFT, -1, mfs, mcol)
	if count >= 0 and not faded:
		var f := Kit.font("bold")
		var fs := Kit.px(13)
		var text := Kit.count_text(hand_left if hand and hand_left >= 0 else count)
		var w := f.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x
		var pos := Vector2(size.x - w - Kit.px(3), size.y - Kit.px(3))
		draw_string_outline(f, pos, text, HORIZONTAL_ALIGNMENT_LEFT, -1, fs, Kit.px(3), Color(0, 0, 0, 0.9))
		draw_string(f, pos, text, HORIZONTAL_ALIGNMENT_LEFT, -1, fs, Color.WHITE)
	if removing:
		var cancel_tex := GuiAssets.core_sprite("cancel.png")
		if cancel_tex != null:
			draw_texture_rect(cancel_tex, rect.grow(-Kit.px(4)), false, Color(1.0, 0.25, 0.25, 0.9))
		else:
			draw_line(rect.position + Vector2(6, 6), rect.end - Vector2(6, 6), Color(1, 0.2, 0.2, 0.9), 2.5)
			draw_line(Vector2(rect.end.x - 6, rect.position.y + 6), Vector2(rect.position.x + 6, rect.end.y - 6), Color(1, 0.2, 0.2, 0.9), 2.5)
	if search_state == -1:
		draw_rect(Rect2(Vector2.ZERO, size).grow(-Kit.px(2)), Color(0, 0, 0, 0.55))


## Up to four icons over an item's picture `rect`: one alone at most of its size, more in a 2 x 2
## square, as Factorio draws a blueprint's or book's icons.
static func draw_record_icons(on: CanvasItem, icons: Array, rect: Rect2, modulate := Color.WHITE) -> void:
	for draw_item in _nat().slot_record_icon_draws(icons, rect):
		var d: Dictionary = draw_item
		on.draw_texture_rect(Kit.item_icon(str(d["name"])), d["rect"] as Rect2, false, modulate)


## The part done, clockwise from the top, as Factorio's crafting queue shows it.
func _draw_pie(done: float) -> void:
	if done <= 0.0:
		return
	var points := pie_points(Rect2(Vector2.ZERO, size).grow(-Kit.px(2)), done)
	var colors := PackedColorArray([PIE_COLOR, PIE_COLOR, PIE_COLOR])
	for i in range(1, points.size() - 1):  # a fan: a sliver right after the top doesn't triangulate
		draw_primitive(PackedVector2Array([points[0], points[i], points[i + 1]]), colors, PackedVector2Array())


## The pie's outline in `rect`: the centre, the top, the corners passed, and where its edge meets the
## side. Worked out exactly, so the edge sweeps evenly (points clamped to the square wobbled at the
## corners from frame to frame).
static func pie_points(rect: Rect2, done: float) -> PackedVector2Array:
	return _nat().slot_pie_points(rect, done)


func _make_custom_tooltip(_for_text: String) -> Object:
	if tip_title == "":
		return null
	if signal_type != "" and SignalKit.MORE.has(signal_type):
		return Kit.tooltip(tip_title, tip_lines)  # not an item's owner and stats, though one may have its name
	var lines: Array = tip_fn.call() if tip_fn.is_valid() else preload("res://scripts/ui/factorio/mod_owners.gd").lead("item", item, tip_lines)
	if info.is_valid() and item != "":
		var more: Array = info.call(item)
		if not more.is_empty():
			lines = lines.duplicate()
			lines.append_array(more)
	var box := Kit.tooltip(tip_title, lines)
	var picture := _tip_picture()
	if picture != null:
		box.add_child(picture)
		box.move_child(picture, 1)  # under the title, over the lines
	return box


## The picture a blueprint's tooltip shows (picture_for), or null.
func _tip_picture() -> Control:
	if picture_for.is_valid() and PICTURED.has(item) and not ghost:
		return picture_for.call(self)
	return null


func _get_drag_data(_at_position: Vector2) -> Variant:
	if drag_item == "" or spreading or Input.is_key_pressed(KEY_SHIFT):
		return null
	var preview := TextureRect.new()
	preview.texture = Kit.item_icon(drag_item)
	preview.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	preview.size = Kit.pxv(32, 32)
	preview.position = -preview.size * 0.5
	var holder := Control.new()
	holder.add_child(preview)
	set_drag_preview(holder)
	return {"f3d_item": drag_item}


func _can_drop_data(_at_position: Vector2, data: Variant) -> bool:
	return on_drop.is_valid() and data is Dictionary and data.has("f3d_item")


func _drop_data(_at_position: Vector2, data: Variant) -> void:
	on_drop.call(str(data["f3d_item"]))
