extends Control
## Factorio 2.1's technology screen (T), over the whole screen with the world blurred behind it:
##
## - Left (540 wide): "Research queue", seven technology slots (the first with the progress);
##   "<Name> (<state>)" over the selected technology's details: its big card, Cost (each pack per
##   unit, the time per unit, × units), Effects (the recipes it unlocks, bonuses) and its
##   description, with Start research / Add to queue (or Cancel) at the bottom right; then "List of
##   technologies", every technology seven to a row (available, then not yet available, then
##   researched), with a search.
## - Right: "Technology tree" with back / forward (the technologies selected before) and close, a
##   "Show only essential technologies" box, and the tree around the selected technology: every
##   technology it needs above it, what it opens up under it, joined by lines; the selected one drawn
##   large in the middle.
##
## Opened (T, the research panel), it shows the research in progress, else the technology selected
## last time, else the first available one; a link (Factoriopedia) selects its own. The tree and the
## list are brought to it once they are laid out (J17: a window just shown has no scroll range yet,
## and the view stayed at the top of the tree, the furthest prerequisites).
##
## From the mod's `techs` and `rs` (ui_model.gd). Clicking a technology anywhere selects it, Shift+click
## or a double-click queues it instead; the buttons, and the red one on a queue slot under the mouse,
## send `research` and `research_cancel`; the slot's handle drags it to another place (`research_move`).
## Trigger technologies show their task ("Craft 50 Iron plate"), infinite ones their level and cost formula, a stopped one its kept progress.

const Kit := preload("res://scripts/ui/factorio/kit.gd")
const UiModel := preload("res://scripts/ui/factorio/ui_model.gd")
const TechSlot := preload("res://scripts/ui/factorio/tech_slot.gd")
const Slot := preload("res://scripts/ui/factorio/slot.gd")
const Info := preload("res://scripts/ui/factorio/info_text.gd")
const MenuKit := preload("res://scripts/menu/menu_kit.gd")
const GuiAssets := preload("res://scripts/ui/factorio/gui_assets.gd")
const CraftingPanel := preload("res://scripts/ui/factorio/crafting_panel.gd")
const Switches := preload("res://scripts/switches.gd")
const UiCore := preload("res://scripts/ui/factorio/ui_core_native.gd")
const LocaleNames := preload("res://scripts/world/locale_names.gd")

signal close_requested
## Something the window wouldn't do, and why, in words for the player.
signal refused(text: String)

## Factorio's layout at 1920x1080, 100% (GUI pixels).
const LEFT_WIDTH := 540
const QUEUE_SLOTS := 7
const LIST_COLUMNS := 7
const CARD := Vector2(72, 100)
const BIG_CARD := Vector2(136, 200)
## Between technology slots in the tree, as measured on Factorio's (5 between neighbours, 25
## between rows, where the lines run).
const GAP := Vector2(5, 25)
## Lines in one gap between rows are this far apart.
const LANE := 4
## How many rows of successors to show under the selected technology (Factorio's tree shows four rows under Automation).
const TREE_BELOW_ROWS := 4
const STATE_NAMES := ["Not available", "Available", "Researched"]


## The tree's lines, drawn under the slots: Factorio's thin grey (137, 137, 137) orthogonal lines,
## each in its own lane, no arrows.
class TreeView extends Control:
	const LINE := Color8(137, 137, 137)
	var lines: Array = []  # [PackedVector2Array, Color]

	func _draw() -> void:
		for l in lines:
			draw_polyline(l[0], l[1], 1.0)


var model: UiModel
## The technology shown on the left and in the middle of the tree.
var selected := ""
## "Show only essential technologies".
var essential_only := false

var _left := Kit.panel("FFrame")
var _right := Kit.panel("FFrame")
var _queue_box := HBoxContainer.new()
var _title: Label
var _details := HBoxContainer.new()
var _list := GridContainer.new()
var _list_scroll: ScrollContainer
var _tree := TreeView.new()
var _tree_scroll := ScrollContainer.new()
var _essential: CheckBox
## tech -> TechSlot in the list of technologies, and in the tree.
var _slots := {}
var _tree_slots := {}
var _list_sig := ""
var _tree_key := ""
## What the queue and the details were built from: `rs` comes every second, and rebuilding them
## each time put the details' scroll back at the top and closed their tooltips.
var _queue_sig := ""
var _details_sig := ""
var _big: TechSlot
var _search := LineEdit.new()
var _history: Array = []
var _history_at := -1
var _back: Button
var _forward: Button
## The technology the tree and the list are to be brought to, and for how many more frames to try
## while they aren't laid out (_center_on).
var _center_target := ""
var _center_frames := 0
## The technology the tree was last built round.
var _tree_for := ""
const CENTER_FRAMES := 10
## L9: with nothing researched, T opens on the technology looked at last only while it is still to be
## researched; one researched (most often the research that just finished) sat with the researched ones at
## the bottom of the list, which opened scrolled down there. The first available one, at the top, instead.
## --research-open=last opens on the one looked at last whatever it is, as J17 had it.
var open_on_researched := Switches.has("--research-open=last")
## L12: Start research / Add to queue on a technology whose prerequisites aren't researched: the bridge queues
## the missing ones first, as Factorio's technology screen does. --research-chain=off greys it as before.
var research_chain := Switches.on("--research-chain")
## The orange slot (Factorio's conditionally_available_technology_slot) for a technology not yet available
## that Start research can queue with what it needs: none of its missing prerequisites a trigger technology
## (slot_state). Factorio's own queue takes only a technology whose prerequisites are all researched or
## queued, and the wiki's orange is those; --research-orange=factorio draws only them orange.
var orange_factorio := Switches.has("--research-orange=factorio")
## Shift+click and double-click queue a technology, and a queue slot under the mouse has its remove button and handle.
## --research-queue-clicks=off: a click only selects.
var queue_clicks := Switches.on("--research-queue-clicks")
## The technology the last click selected and what it changed, for a second click that makes it a double-click.
var _clicked := ""
var _before_click := {}
## Where the tree's view goes back to after a double-click (_apply_center), or null: to _center_target.
var _center_view: Variant = null
## tech -> when (msec) a click asked to queue it: not asked again before the queue shows it, or ASK_AGAIN_MS.
var _asked := {}
const ASK_AGAIN_MS := 2000
## M3: a recipe the technology unlocks, among its Effects, has Factorio's recipe tooltip: "<name> (Recipe)",
## its ingredients, crafting time, products and Total raw, then the item's own lines (Slot.info), from the hand
## recipe's details or the recipe's Factoriopedia page asked for as the mouse comes on it (J14's way; nothing
## red: it isn't measured against the inventory). --research-effect-tips=old: the name and "Unlocked by this
## technology" (Zenith's words, not Factorio's) over the item's lines, as before.
static var effect_recipe_tips := not Switches.has("--research-effect-tips=old")
## tech -> whether a prerequisite still to be researched, all the way down, is a trigger technology
## (_chain_blocked); emptied on each refresh, as the technologies or the queue may have changed.
var _blocked := {}
## v032-fo-t: the list's slots are kept by technology and updated in place (a changed one set up again, the
## order fixed with move_child, one sort per revision), keyed on UiModel.techs_rev instead of the whole
## technology dictionary as JSON (143,000 characters on every refresh), their tooltips worked out on hover,
## and the list is built while the window is hidden after the technologies arrive, PREBUILD_STEP slots a
## frame, so the first open adds no list nodes. While open, an `rs` with nothing else changed updates only
## the research's progress. --research-list=old: the JSON key and the list freed and made again, as before.
var list_old := Switches.has("--research-list=old")
## --research-tree-rows=old: only the direct successors (1 row) under the selected technology, as before.
var tree_rows_old := Switches.has("--research-tree-rows=old")
const PREBUILD_STEP := 12
var _sorted_cache: Array = []
var _sorted_key := ""
## tech -> the key (_slot_key) its list slot was set up with.
var _slot_keys := {}
## The hidden build: the list's order still to place from _pre_at, for the list key _pre_key.
var _pre_order: Array = []
var _pre_at := 0
var _pre_key := ""
## What the slots' pressed/progress/search look was last applied for (_refresh_tree).
var _loop_key := ""


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	theme = MenuKit.theme()
	visible = false
	# The world behind, blurred as Factorio's technology screen does (the HUD with it).
	var blur := ColorRect.new()
	blur.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	blur.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var mat := ShaderMaterial.new()
	var sh := Shader.new()
	sh.code = """shader_type canvas_item;
uniform sampler2D screen: hint_screen_texture, filter_linear_mipmap;
void fragment() {
	vec3 c = textureLod(screen, SCREEN_UV, 3.5).rgb;
	COLOR = vec4(c * 0.8, 1.0);
}"""
	mat.shader = sh
	blur.material = mat
	add_child(blur)

	var row := HBoxContainer.new()
	row.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	row.add_theme_constant_override("separation", 0)
	add_child(row)
	_left.custom_minimum_size.x = Kit.px(LEFT_WIDTH)
	row.add_child(_left)
	_right.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	# Only the title bar and the frame's edge are drawn: the tree lies over the blurred world.
	var see_through := StyleBoxFlat.new()
	see_through.bg_color = Color(0, 0, 0, 0)
	see_through.border_color = Color8(49, 48, 49)
	see_through.set_border_width_all(Kit.px(4))
	see_through.set_content_margin_all(Kit.px(4))
	_right.add_theme_stylebox_override("panel", see_through)
	row.add_child(_right)

	var left := VBoxContainer.new()
	left.add_theme_constant_override("separation", Kit.px(8))
	_left.add_child(left)
	left.add_child(Kit.label("Research queue", "FCaption"))
	var queue_frame := Kit.panel("FDeepFrame")
	_queue_box.add_theme_constant_override("separation", 0)
	_queue_box.alignment = BoxContainer.ALIGNMENT_CENTER
	queue_frame.add_child(_queue_box)
	left.add_child(queue_frame)
	_title = Kit.label("", "FCaption")
	left.add_child(_title)
	var details_frame := Kit.panel("FDeepFrame")
	details_frame.custom_minimum_size.y = Kit.px(BIG_CARD.y + 52)
	_details.add_theme_constant_override("separation", Kit.px(8))
	details_frame.add_child(_details)
	left.add_child(details_frame)
	var list_head := HBoxContainer.new()
	var list_title := Kit.label("List of technologies", "FCaption")
	list_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	list_head.add_child(list_title)
	_search.placeholder_text = "Search"
	_search.custom_minimum_size = Kit.pxv(180, 24)
	_search.visible = false
	_search.text_changed.connect(func(_t: String) -> void: _refresh_tree())
	list_head.add_child(_search)
	var glass := Kit.close_button()
	glass.name = "Search"
	glass.tooltip_text = "Search (Ctrl+F)"
	var icon := GuiAssets.core_sprite("icons/search.png")
	if icon != null:
		glass.icon = icon
	glass.pressed.connect(toggle_search)
	list_head.add_child(glass)
	left.add_child(list_head)
	var deep: Array = Kit.deep_scroll(Kit.pxv(LIST_COLUMNS * CARD.x, 100))
	(deep[0] as Control).size_flags_vertical = Control.SIZE_EXPAND_FILL
	left.add_child(deep[0])
	_list_scroll = deep[1]
	_list.columns = LIST_COLUMNS
	_list.add_theme_constant_override("h_separation", 0)
	_list.add_theme_constant_override("v_separation", 0)
	_list_scroll.add_child(_list)

	var right := VBoxContainer.new()
	right.add_theme_constant_override("separation", Kit.px(4))
	_right.add_child(right)
	var bar_frame := PanelContainer.new()
	var bar_bg := StyleBoxFlat.new()
	bar_bg.bg_color = Color8(49, 48, 49)
	bar_bg.content_margin_left = Kit.px(8)
	bar_bg.content_margin_right = Kit.px(4)
	bar_bg.content_margin_bottom = Kit.px(4)
	bar_frame.add_theme_stylebox_override("panel", bar_bg)
	var bar := Kit.title_bar("Technology tree", true)
	bar.mouse_filter = Control.MOUSE_FILTER_IGNORE  # Factorio's technology screen fills the screen and doesn't move
	(bar.get_child(bar.get_child_count() - 1) as Button).pressed.connect(func() -> void: close_requested.emit())
	_back = _frame_button("Back", "icons/mip/backward-arrow.png", go_back)
	_forward = _frame_button("Forward", "icons/mip/forward-arrow.png", go_forward)
	for b in [_back, _forward]:
		bar.add_child(b)
		bar.move_child(b, bar.get_child_count() - 2)
	bar_frame.add_child(bar)
	right.add_child(bar_frame)
	var tree_frame := Kit.panel("FDeepFrame")
	tree_frame.size_flags_vertical = Control.SIZE_EXPAND_FILL
	var clear := StyleBoxFlat.new()  # the blurred world shows through
	clear.bg_color = Color(0, 0, 0, 0.15)
	tree_frame.add_theme_stylebox_override("panel", clear)
	right.add_child(tree_frame)
	var stack := Control.new()
	stack.size_flags_vertical = Control.SIZE_EXPAND_FILL
	tree_frame.add_child(stack)
	_tree_scroll.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_tree_scroll.offset_top = Kit.px(36)
	_tree_scroll.focus_mode = Control.FOCUS_NONE
	stack.add_child(_tree_scroll)
	_tree.mouse_filter = Control.MOUSE_FILTER_PASS
	_tree_scroll.add_child(_tree)
	# Factorio's subheader strip across the top of the tree, the checkbox at its right.
	var strip := Kit.panel("FSubheader")
	strip.set_anchors_and_offsets_preset(Control.PRESET_TOP_WIDE)
	strip.custom_minimum_size.y = Kit.px(36)
	strip.mouse_filter = Control.MOUSE_FILTER_STOP
	stack.add_child(strip)
	_essential = MenuKit.checkbox("Show only essential technologies", false)
	_essential.name = "Essential"
	_essential.size_flags_horizontal = Control.SIZE_SHRINK_END
	_essential.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_essential.toggled.connect(func(on: bool) -> void:
		essential_only = on
		_list_sig = ""
		_tree_key = ""
		refresh())
	strip.add_child(_essential)

	model.research_changed.connect(refresh)
	refresh()


func _frame_button(name: String, sprite: String, action: Callable) -> Button:
	var b := Kit.close_button()
	b.name = name
	b.tooltip_text = name
	var icon := GuiAssets.core_sprite(sprite)
	if icon != null:
		b.icon = icon
	b.pressed.connect(action)
	return b


func open(on: bool) -> void:
	var was := visible
	visible = on
	if on:
		# Factorio's technology screen opens on what is being researched; with nothing researched, on
		# the technology looked at last while it is still to be researched (L9), else the first available.
		if not was and model.research != "" and model.techs.has(model.research):
			selected = model.research
		elif selected == "" or not model.techs.has(selected):
			selected = _default_selection()
		elif not was and not open_on_researched and int(model.techs[selected]["state"]) == 2:
			selected = _default_selection()
		if not was and not open_on_researched and _list_scroll != null:
			_list_scroll.scroll_vertical = 0  # the list opens at its top (available first), brought to the selection from there
		refresh()
		_center_on(selected)


func is_open() -> bool:
	return visible


func toggle_search() -> void:
	_search.visible = not _search.visible
	if _search.visible:
		_search.grab_focus()
	else:
		_search.text = ""
		_refresh_tree()


## Deferred: the clicked slot may be one the refresh replaces. Remembered for back / forward.
func select(tech: String) -> void:
	if tech != selected:
		_history.resize(_history_at + 1)
		if selected != "" and (_history.is_empty() or _history[-1] != selected):
			_history.append(selected)
		_history.append(tech)
		_history_at = _history.size() - 1
	selected = tech
	refresh.call_deferred()
	_center_on(tech)


func _slot_clicked(tech: String) -> void:
	_clicked = tech
	_before_click = {"selected": selected, "history": _history.duplicate(), "at": _history_at,
		"view": Vector2(_tree_scroll.scroll_horizontal, _tree_scroll.scroll_vertical)}
	select(tech)


func _slot_input(event: InputEvent, tech: String, slot: TechSlot) -> void:
	var mb := event as InputEventMouseButton
	if not queue_clicks or slot.disabled or mb == null or not mb.pressed or mb.button_index != MOUSE_BUTTON_LEFT or not mb.shift_pressed:
		return
	slot.accept_event()
	if not mb.double_click:
		_queue(tech)


func _queue(tech: String) -> void:
	var now := Time.get_ticks_msec()
	if can_queue(tech) and now - int(_asked.get(tech, -ASK_AGAIN_MS)) >= ASK_AGAIN_MS:
		_asked[tech] = now
		model.start_research(tech)


## A double-click's second press, taken before any slot has it: the first one selected the technology, which moved
## the tree, so another may be under the mouse by now. Puts the selection back and queues the one clicked.
func _input(event: InputEvent) -> void:
	var mb := event as InputEventMouseButton
	if mb == null or not mb.pressed or _clicked == "":
		return
	var tech := _clicked
	_clicked = ""
	if not queue_clicks or not mb.double_click or mb.button_index != MOUSE_BUTTON_LEFT or not is_visible_in_tree():
		return
	get_viewport().set_input_as_handled()
	if not can_queue(tech):
		return
	selected = _before_click["selected"]
	_history = _before_click["history"]
	_history_at = _before_click["at"]
	refresh.call_deferred()
	_center_on(selected, _before_click["view"])
	_queue(tech)


func go_back() -> void:
	if _history_at > 0:
		_history_at -= 1
		selected = str(_history[_history_at])
		refresh()
		_center_on(selected)


func go_forward() -> void:
	if _history_at >= 0 and _history_at < _history.size() - 1:
		_history_at += 1
		selected = str(_history[_history_at])
		refresh()
		_center_on(selected)


## Brings a technology into view in the tree (in the middle) and in the list. Tried again over the
## next frames until it holds: the window just shown (or the tree just rebuilt) isn't laid out, and a
## scroll set before its range is known is clamped to the top.
func _center_on(tech: String, view: Variant = null) -> void:
	_center_target = tech
	_center_view = view
	_center_frames = CENTER_FRAMES
	set_process(true)


func _process(_delta: float) -> void:
	var building := _prebuild_step()
	if _center_frames > 0 and visible:
		_center_frames -= 1
		if _apply_center():
			_center_frames = 0
	else:
		_center_frames = 0
	if not building and _center_frames <= 0:
		set_process(false)


## The view on _center_target now; true once the tree's scroll holds it.
func _apply_center() -> bool:
	var tech := _center_target
	var held := false
	var s = _tree_slots.get(tech) if _tree_for == tech else null  # a tree round another waits to be rebuilt
	if s != null and is_instance_valid(s) and _tree_scroll.size.x > 0.0:
		var c: Vector2 = (s as Control).position + (s as Control).size * 0.5
		var room := (_tree.size - _tree_scroll.size).max(Vector2.ZERO)
		var want: Vector2 = (c - _tree_scroll.size * 0.5 if _center_view == null else _center_view as Vector2).clamp(Vector2.ZERO, room)
		_tree_scroll.scroll_horizontal = int(want.x)
		_tree_scroll.scroll_vertical = int(want.y)
		held = absi(_tree_scroll.scroll_horizontal - int(want.x)) <= 1 and absi(_tree_scroll.scroll_vertical - int(want.y)) <= 1 \
			and _tree.size.y >= _tree.custom_minimum_size.y - 1.0
	var l = _slots.get(tech)
	if _center_view == null and l != null and is_instance_valid(l) and (l as Control).is_visible_in_tree():
		_list_scroll.ensure_control_visible(l)
	return held


func refresh() -> void:
	_blocked.clear()
	for t: String in _asked.keys():
		if _place(t) > 0:
			_asked.erase(t)
	# Closed, it waits for open(), which refreshes: research progress (`rs`) comes about once a second
	# and rebuilding the tree each time cost ~9 ms on the main thread (D6).
	if not is_inside_tree() or not visible:
		_prebuild()
		return
	if selected == "" or not model.techs.has(selected):
		selected = _default_selection()
	_back.disabled = _history_at <= 0
	_forward.disabled = _history_at < 0 or _history_at >= _history.size() - 1
	_refresh_tree()
	_refresh_queue()
	_refresh_details()


## The research in progress, else the first available technology, else any (only ones the window
## has: the list leaves hidden technologies out, and `rs` may name one).
func _default_selection() -> String:
	if model.research != "" and model.techs.has(model.research):
		return model.research
	for t in _sorted_techs():
		if int(model.techs[t]["state"]) == 1 and _shown(t):
			return t
	var all := _sorted_techs()
	return all[0] if not all.is_empty() else ""


func _sorted_techs() -> Array:
	var rev := "%d:%d" % [model.techs_rev, model.techs.size()]
	if not list_old and rev == _sorted_key:
		return _sorted_cache
	var names: Array = Array(UiCore.get_instance().research_sorted_techs(model.techs))
	if not list_old:
		_sorted_cache = names
		_sorted_key = rev
	return names


func _shown(t: String) -> bool:
	return not essential_only or bool(model.techs[t].get("essential", true)) or t == selected


## Queue position (1 = being researched), or 0. Factorio's research_queue starts with the research in
## progress (the second in the queue was numbered 3); the mock's leaves it out.
func _place(tech: String) -> int:
	if tech == model.research and tech != "":
		return 1
	var i := model.research_queue.find(tech)
	if i < 0:
		return 0
	var current_first := model.research != "" and str(model.research_queue[0]) == model.research
	return i + (2 if model.research != "" and not current_first else 1)


## What the queue holds, the research in progress first.
func _queued() -> Array:
	var queued: Array = []
	if model.research != "":
		queued.append(model.research)
	for q in model.research_queue:
		if not queued.has(str(q)):
			queued.append(str(q))
	return queued


## The technologies `tech` waits for that are neither researched nor queued, all the way down, each after
## its own (prerequisites by order, then name): what the bridge queues before it (L12, research.lua).
## Prerequisites the window doesn't have (hidden ones) are left to the bridge.
func missing_prerequisites(tech: String) -> Array:
	return Array(UiCore.get_instance().research_missing_prerequisites(model.techs, tech, PackedStringArray(_queued())))


## Why Start research / Add to queue can't take `tech` ("" when it can), as Factorio's technology screen
## says it: a prerequisite unlocked by doing its task can't be queued, nor more than the queue's seven.
func queue_refusal(tech: String) -> String:
	if not research_chain:
		return "Research the required technologies first" if int(model.techs[tech]["state"]) == 0 else ""
	var missing := missing_prerequisites(tech)
	for p: String in missing:
		if str(model.techs[p].get("trigger", "")) != "":
			return "Research %s first: it is unlocked by doing its task" % title_of(p)
	if _queued().size() + missing.size() + 1 > QUEUE_SLOTS:
		return "Research queue full"
	return ""


## Whether `tech` is one Start research / Add to queue is offered for: not researched, not queued, and not a
## trigger technology, which unlocks by doing its task, never in labs (the bridge refused one with "Can't
## research ... yet", issue #7).
func _offered(tech: String) -> bool:
	var info: Dictionary = model.techs.get(tech, {})
	return not info.is_empty() and int(info["state"]) != 2 and _place(tech) == 0 and str(info.get("trigger", "")) == ""


func can_queue(tech: String) -> bool:
	return _offered(tech) and queue_refusal(tech) == ""


## The slot `tech` is drawn with: the bridge's state (0 red, 1 yellow, 2 green), or orange
## (TechSlot.CONDITIONAL) for one not yet available that Start research / Add to queue can queue with
## what it needs: queue_refusal's test without the queue's length (a full queue doesn't turn the tree
## red). A trigger technology itself is never queued, so it stays red; with --research-chain=off nothing
## not yet available can be queued, so nothing is orange.
func slot_state(tech: String) -> int:
	if research_chain and not orange_factorio and _blocked.is_empty() and not model.techs.is_empty():
		_blocked = UiCore.get_instance().research_chain_blocked_map(model.techs)
	return UiCore.get_instance().research_slot_state(model.techs, tech, research_chain, orange_factorio,
		PackedStringArray(_queued()) if orange_factorio else PackedStringArray(), _blocked)


func _refresh_tree() -> void:
	var sig := _list_key()
	# A hidden build still running (its order dropped slots, the key may be back to the shown one): finish it now.
	if sig != _list_sig or not _pre_order.is_empty():
		_list_sig = sig
		_build_list()
	var key := sig + selected
	if key != _tree_key:
		_tree_key = key
		_build_tree()
	var query := _search.text.strip_edges().to_lower()
	if not list_old:
		# Only the research's progress moved (`rs` about once a second): that slot alone.
		var loop_key := "%s|%s|%s|%s" % [selected, query, model.research, model.research_queue]
		if loop_key == _loop_key:
			for slots in [_slots, _tree_slots]:
				var r = slots.get(model.research)
				if r != null and is_instance_valid(r):
					(r as TechSlot).set_progress(model.research_progress, _place(model.research))
				# A click on the selected slot toggles it off; it stays pressed, as the full pass has it.
				var sel = slots.get(selected)
				if sel != null and is_instance_valid(sel):
					(sel as TechSlot).set_pressed_no_signal(true)
			return
		_loop_key = loop_key
	for slots in [_slots, _tree_slots]:
		for t in slots:
			var s: TechSlot = slots[t]
			s.set_pressed_no_signal(t == selected)
			s.set_progress(model.research_progress if t == model.research else -1.0, _place(t))
			s.modulate.a = 1.0 if query == "" or _matches(t, query) else 0.25
	for t in _slots:
		(_slots[t] as Control).visible = query == "" or _matches(t, query)


## What the list is built for: the technologies (their revision, or with --research-list=old all of them
## as JSON) and what decides which are shown and how.
## Under "essential only" the selected technology is listed too (_shown): it is part of the key.
## The orange slots follow the switches, and Factorio's own orange (--research-orange=factorio) the
## queue: then it is part of the key too.
func _list_key() -> String:
	var techs_part := JSON.stringify(model.techs) if list_old else "%d:%d" % [model.techs_rev, model.techs.size()]
	return techs_part + str(essential_only) + (selected if essential_only else "") \
		+ str(research_chain) + str(orange_factorio) + (JSON.stringify(_queued()) if orange_factorio else "")


## Factorio's list: available first, then not available yet, then researched, each by order.
func _list_order() -> Array:
	return Array(UiCore.get_instance().research_list_order(model.techs, PackedStringArray(_sorted_techs()), essential_only, selected))


func _build_list() -> void:
	_pre_order.clear()
	_loop_key = ""
	if list_old:
		for child in _list.get_children():
			_list.remove_child(child)
			child.queue_free()
		_slots.clear()
		for state in [1, 0, 2]:
			for t in _sorted_techs():
				if int(model.techs[t]["state"]) == state and _shown(t):
					var s := _tech_slot(t)
					_list.add_child(s)
					_slots[t] = s
		return
	var order := _list_order()
	_drop_unlisted(order)
	for i in order.size():
		_place_slot(str(order[i]), i)


## Frees the list slots of technologies `order` doesn't list.
func _drop_unlisted(order: Array) -> void:
	var keep := {}
	for t in order:
		keep[t] = true
	for t in _slots.keys():
		if not keep.has(t):
			var s = _slots[t]
			if is_instance_valid(s):
				_list.remove_child(s)
				(s as Node).queue_free()
			_slots.erase(t)
			_slot_keys.erase(t)


## The list slot of `t` made, or set up again if what it shows changed, and moved to `at`.
func _place_slot(t: String, at: int) -> void:
	if not model.techs.has(t):
		return
	var key := _slot_key(t)
	var s = _slots.get(t)
	if s == null or not is_instance_valid(s):
		s = _tech_slot(t)
		_list.add_child(s)
		_slots[t] = s
		_loop_key = ""
	elif key != str(_slot_keys.get(t, "")):
		_fill_slot(s, t)
		_loop_key = ""
	_slot_keys[t] = key
	var to := mini(at, _list.get_child_count() - 1)
	if (s as Node).get_index() != to:
		_list.move_child(s, to)


## Everything _fill_slot draws a slot from (the tooltip is worked out on hover).
func _slot_key(t: String) -> String:
	var info: Dictionary = model.techs[t]
	var unlocks := false
	for e in info.get("effects", []):
		if e is Array and e.size() >= 1 and str(e[0]) == "unlock-recipe":
			unlocks = true
			break
	return "%d|%s|%s|%s|%s" % [slot_state(t), info.get("ingredients", []), info.get("level", 1), info.get("max_level", 1), unlocks]


## Starts the hidden build of the list for the technologies as they are now (closed window, refresh()).
func _prebuild() -> void:
	if list_old or model == null or model.techs.is_empty() or not is_inside_tree():
		return
	var key := _list_key()
	if key == _list_sig or (key == _pre_key and not _pre_order.is_empty()):
		return
	_pre_key = key
	_pre_order = _list_order()
	_pre_at = 0
	_loop_key = ""
	_drop_unlisted(_pre_order)
	set_process(true)


## PREBUILD_STEP slots of the hidden build; true while some are left.
func _prebuild_step() -> bool:
	if _pre_order.is_empty():
		return false
	var end := mini(_pre_at + PREBUILD_STEP, _pre_order.size())
	while _pre_at < end:
		_place_slot(str(_pre_order[_pre_at]), _pre_at)
		_pre_at += 1
	if _pre_at < _pre_order.size():
		return true
	_pre_order.clear()
	if _list_key() == _pre_key:
		_list_sig = _pre_key
	return false


## The tree around the selected technology: every prerequisite (all the way down) above it, the
## technologies that need it below it. Rows are by the longest way down to the selected one; each
## row is ordered by where what it leads to sits, so lines cross little.
func _build_tree() -> void:
	_loop_key = ""
	for child in _tree.get_children():
		_tree.remove_child(child)
		child.queue_free()
	_tree_slots.clear()
	_tree_for = selected
	if model.techs.is_empty() or selected == "":
		var l := Kit.label("The mod hasn't sent any technologies yet.")
		l.position = Kit.pxv(16, 48)
		_tree.add_child(l)
		_tree.custom_minimum_size = Kit.pxv(300, 60)
		_tree.lines = []
		_tree.queue_redraw()
		return
	var cell := Kit.pxv(CARD.x, CARD.y)
	var big := Kit.pxv(BIG_CARD.x, BIG_CARD.y)
	var gap := Kit.pxv(GAP.x, GAP.y)
	var margin := Kit.pxv(48, 40)
	var view := _tree_scroll.size if _tree_scroll.size.x > 0.0 else Kit.pxv(1300, 900)
	var layout: Dictionary = UiCore.get_instance().research_build_tree_layout(model.techs,
		PackedStringArray(_sorted_techs()), selected, essential_only, cell, big, gap, margin, view, Kit.scale) if tree_rows_old \
		else _tree_layout(cell, big, gap, margin, view)
	if bool(layout.get("empty", true)):
		_tree.custom_minimum_size = Kit.pxv(300, 60)
		_tree.lines = []
		_tree.queue_redraw()
		return
	for item: Dictionary in layout["placed"]:
		var t := str(item["t"])
		var rect: Rect2 = item["rect"]
		var s := _tech_slot(t)
		if bool(item["big"]):
			s.custom_minimum_size = rect.size
			s.big = true
		s.position = rect.position
		s.size = rect.size
		_tree.add_child(s)
		_tree_slots[t] = s
	var lines: Array = []
	for pts in layout["lines"]:
		lines.append([pts, TreeView.LINE])
	_tree.lines = lines
	_tree.custom_minimum_size = layout["min_size"]
	_tree.queue_redraw()


## Builds the tree layout with all prerequisites above `selected` and up to TREE_BELOW_ROWS rows of
## successors below it, ordered by barycenter and routed with orthogonal grey lines in lanes/channels.
func _tree_layout(cell: Vector2, big: Vector2, gap: Vector2, margin: Vector2, view: Vector2) -> Dictionary:
	if model.techs.is_empty() or selected == "" or not model.techs.has(selected):
		return {"empty": true}
	var sorted := _sorted_techs()
	var up := {selected: 0}
	var todo: Array = [selected]
	var head := 0
	var max_hops := model.techs.size()
	while head < todo.size():
		var t := str(todo[head])
		head += 1
		var cur_d := int(up[t])
		if cur_d > max_hops:
			continue
		var pres: Array = (model.techs[t] as Dictionary).get("prerequisites", [])
		for p in pres:
			var pn := str(p)
			if not model.techs.has(pn) or not _shown(pn):
				continue
			var d := cur_d + 1
			if not up.has(pn) or int(up[pn]) < d:
				up[pn] = d
				todo.append(pn)
	# Successor adjacency in sorted order.
	var children_of := {}
	for t in sorted:
		var tn := str(t)
		var pres: Array = (model.techs[tn] as Dictionary).get("prerequisites", [])
		for p in pres:
			var pn := str(p)
			if not children_of.has(pn):
				children_of[pn] = []
			(children_of[pn] as Array).append(tn)
	var down := {selected: 0}
	var dtodo: Array = [selected]
	var dhead := 0
	var dv := 0
	var dcap := maxi(64, model.techs.size() * 8)
	while dhead < dtodo.size() and dv < dcap:
		var t := str(dtodo[dhead])
		dhead += 1
		dv += 1
		var cur_d := int(down[t])
		if cur_d >= TREE_BELOW_ROWS:
			continue
		for child in children_of.get(t, []):
			var cn := str(child)
			if not _shown(cn) or up.has(cn):
				continue
			var d := cur_d + 1
			if not down.has(cn) or int(down[cn]) < d:
				down[cn] = d
				dtodo.append(cn)
	var rows := {}
	for t in up:
		var r := -int(up[t])
		if not rows.has(r):
			rows[r] = []
		(rows[r] as Array).append(str(t))
	for t in down:
		var d := int(down[t])
		if d > 0:
			if not rows.has(d):
				rows[d] = []
			(rows[d] as Array).append(str(t))
	var order_rank := {}
	for i in sorted.size():
		order_rank[str(sorted[i])] = i
	var by_rank := func(a: String, b: String) -> bool:
		return int(order_rank.get(a, 0)) < int(order_rank.get(b, 0))
	for r in rows:
		(rows[r] as Array).sort_custom(by_rank)
	var row_keys: Array = rows.keys()
	row_keys.sort()
	# Barycenter ordering: upward from selected, then downward from selected.
	var x_of := {selected: 0.0}
	var min_row := int(row_keys[0])
	var max_row := int(row_keys[row_keys.size() - 1])
	for r in range(-1, min_row - 1, -1):
		if not rows.has(r):
			continue
		var list: Array = rows[r]
		var mean := {}
		for t in list:
			var tn := str(t)
			var sum := 0.0
			var cnt := 0
			for ch in children_of.get(tn, []):
				if x_of.has(ch):
					sum += float(x_of[ch])
					cnt += 1
			mean[tn] = 0.0 if cnt == 0 else sum / float(cnt)
		list.sort_custom(func(a: String, b: String) -> bool:
			var ma := float(mean[a])
			var mb := float(mean[b])
			if ma != mb:
				return ma < mb
			return int(order_rank.get(a, 0)) < int(order_rank.get(b, 0)))
		for i in list.size():
			x_of[str(list[i])] = float(i) - float(list.size() - 1) * 0.5
	for r in range(1, max_row + 1):
		if not rows.has(r):
			continue
		var list: Array = rows[r]
		var mean := {}
		for t in list:
			var tn := str(t)
			var sum := 0.0
			var cnt := 0
			for p in (model.techs[tn] as Dictionary).get("prerequisites", []):
				if x_of.has(str(p)):
					sum += float(x_of[str(p)])
					cnt += 1
			mean[tn] = 0.0 if cnt == 0 else sum / float(cnt)
		list.sort_custom(func(a: String, b: String) -> bool:
			var ma := float(mean[a])
			var mb := float(mean[b])
			if ma != mb:
				return ma < mb
			return int(order_rank.get(a, 0)) < int(order_rank.get(b, 0)))
		for i in list.size():
			x_of[str(list[i])] = float(i) - float(list.size() - 1) * 0.5
	var widest := 1
	for r in row_keys:
		widest = maxi(widest, (rows[r] as Array).size())
	var width := maxf(margin.x * 2.0 + float(widest) * (cell.x + gap.x) + big.x, view.x)
	var pos_map := {}
	var row_of := {}
	var row_span := {}
	var placed: Array = []
	var y := margin.y
	for r_val in row_keys:
		var r := int(r_val)
		var list: Array = rows[r]
		var h := big.y if r == 0 else cell.y
		var row_w := 0.0
		for t in list:
			row_w += (big.x if str(t) == selected else cell.x) + gap.x
		row_w -= gap.x
		var x := (width - row_w) * 0.5
		for t in list:
			var tn := str(t)
			var sz := big if tn == selected else cell
			var rect := Rect2(Vector2(x, y + (h - sz.y) * 0.5), sz)
			pos_map[tn] = rect
			row_of[tn] = r
			placed.append({"t": tn, "rect": rect, "big": tn == selected})
			x += sz.x + gap.x
		row_span[r] = [y, y + h]
		y += h + gap.y
	var edges: Array = []
	for tn in pos_map:
		var rt := int(row_of[tn])
		for p in (model.techs[tn] as Dictionary).get("prerequisites", []):
			var pn := str(p)
			if row_of.has(pn) and int(row_of[pn]) < rt:
				edges.append([pn, tn, edges.size()])
	var outs := {}
	var ins := {}
	for e in edges:
		var f := str(e[0])
		var to := str(e[1])
		var idx := int(e[2])
		if not outs.has(f):
			outs[f] = []
		(outs[f] as Array).append(idx)
		if not ins.has(to):
			ins[to] = []
		(ins[to] as Array).append(idx)
	var px16 := roundf(16.0 * Kit.scale)
	var px12 := roundf(12.0 * Kit.scale)
	var px1 := roundf(1.0 * Kit.scale)
	var px_lane := roundf(float(LANE) * Kit.scale)
	var step := float(maxi(2, roundi(4.0 * Kit.scale)))
	var spread := func(rect: Rect2, i: int, n: int) -> float:
		if n <= 1:
			return roundf(rect.get_center().x)
		var room := minf(rect.size.x - px16, px12 * float(n - 1))
		return roundf(rect.get_center().x - room * 0.5 + room * float(i) / float(n - 1))
	var exit_x: Array = []
	var entry_x: Array = []
	exit_x.resize(edges.size())
	entry_x.resize(edges.size())
	for f in outs:
		var vec: Array = outs[f]
		vec.sort_custom(func(a: int, b: int) -> bool:
			return (pos_map[edges[a][1]] as Rect2).get_center().x < (pos_map[edges[b][1]] as Rect2).get_center().x)
		var rect: Rect2 = pos_map[f]
		for i in vec.size():
			exit_x[int(vec[i])] = spread.call(rect, i, vec.size())
	for to in ins:
		var vec: Array = ins[to]
		vec.sort_custom(func(a: int, b: int) -> bool:
			return (pos_map[edges[a][0]] as Rect2).get_center().x < (pos_map[edges[b][0]] as Rect2).get_center().x)
		var rect: Rect2 = pos_map[to]
		for i in vec.size():
			entry_x[int(vec[i])] = spread.call(rect, i, vec.size())
	var lane_count := {}
	var get_lane := func(r: int) -> float:
		var top: float = float(row_span[r - 1][1]) if row_span.has(r - 1) else float(row_span[r][0]) - gap.y
		var bottom := float(row_span[r][0])
		var room := maxi(1, int((bottom - top - px_lane * 2.0) / maxf(1.0, px_lane)) + 1)
		var k := int(lane_count.get(r, 0))
		lane_count[r] = k + 1
		return roundf(top + px_lane + px_lane * float(k % room)) + 0.5
	var used_channels: Array = []
	var lines: Array = []
	for e in edges:
		var a: Rect2 = pos_map[e[0]]
		var b: Rect2 = pos_map[e[1]]
		var ra := int(row_of[e[0]])
		var rb := int(row_of[e[1]])
		var idx := int(e[2])
		var x0 := float(exit_x[idx]) + 0.5
		var x1 := float(entry_x[idx]) + 0.5
		var pts := PackedVector2Array([Vector2(x0, a.position.y + a.size.y)])
		if rb == ra + 1:
			var ly: float = get_lane.call(rb)
			pts.append(Vector2(x0, ly))
			pts.append(Vector2(x1, ly))
			pts.append(Vector2(x1, b.position.y))
		else:
			var y1: float = get_lane.call(ra + 1)
			var y2: float = get_lane.call(rb)
			var channel := x1
			for k in 400:
				var sign := 1.0 if k % 2 == 1 else -1.0
				var cx := x1 + ceilf(float(k) * 0.5) * step * sign
				var free_x := true
				for pk in pos_map:
					var pr := int(row_of[pk])
					if pr > ra and pr < rb:
						var grown: Rect2 = (pos_map[pk] as Rect2).grow(px1)
						if grown.has_point(Vector2(cx, (pos_map[pk] as Rect2).get_center().y)):
							free_x = false
							break
				if free_x:
					for u in used_channels:
						if absf(float(u[0]) - cx) < step * 0.5 and not (int(u[2]) <= ra or int(u[1]) >= rb):
							free_x = false
							break
				if free_x:
					channel = roundf(cx) + 0.5
					break
			used_channels.append([channel, ra, rb])
			pts.append(Vector2(x0, y1))
			pts.append(Vector2(channel, y1))
			pts.append(Vector2(channel, y2))
			pts.append(Vector2(x1, y2))
			pts.append(Vector2(x1, b.position.y))
		lines.append(pts)
	return {"empty": false, "placed": placed, "lines": lines, "min_size": Vector2(width, maxf(y + margin.y, view.y))}


## The search finds a technology by its name or by what it unlocks.
func _matches(t: String, query: String) -> bool:
	return UiCore.get_instance().research_matches(model.techs, t, query, title_of(t), Kit.recipe_name)


## A technology's name; infinite and levelled ones by the level they are at ("Mining productivity 7").
func title_of(t: String) -> String:
	var info: Dictionary = model.techs.get(t, {})
	if int(info.get("max_level", 1)) != 1:
		return Kit.tech_level_name(t, int(info.get("level", 1)))
	return Kit.tech_name(t)


## The technologies that need this one.
func required_by(t: String) -> Array:
	return Array(UiCore.get_instance().research_required_by(model.techs, PackedStringArray(_sorted_techs()), t))


func _tech_slot(t: String) -> TechSlot:
	var s := TechSlot.new()
	_fill_slot(s, t)
	s.pressed.connect(_slot_clicked.bind(t))
	s.gui_input.connect(_slot_input.bind(t, s))
	return s


func _fill_slot(s: TechSlot, t: String) -> void:
	var info: Dictionary = model.techs[t]
	var packs: Array = []
	for ing in info["ingredients"]:
		if ing is Array and ing.size() >= 1:
			packs.append(str(ing[0]))
	s.setup(t, slot_state(t), packs, false)
	s.title = title_of(t)
	var max_level := int(info.get("max_level", 1))
	s.level_text = "∞" if max_level == -1 else ""
	s.level = 0
	s.level_range = ""
	# Upgrades (a "-N" series of bonuses, not of recipes, or several levels) carry Factorio's level
	# badge; "Automation 2" doesn't.
	var dash := t.rfind("-")
	var series := dash > 0 and t.substr(dash + 1).is_valid_int()
	for e in info.get("effects", []):
		if e is Array and e.size() >= 1 and str(e[0]) == "unlock-recipe":
			series = false
	if series or max_level != 1:
		s.level = maxi(1, int(info.get("level", t.substr(dash + 1).to_int() if series else 1)))
	if max_level == -1:
		s.level_range = "%d - ∞" % s.level
	if list_old:
		var costs := _cost_lines(info)
		s.tip_fn = func() -> Array: return costs + _click_lines(t)  # (what a click does changes with the queue)
	else:
		s.tip_lines = []
		s.tip_fn = _slot_tip.bind(t)


## A technology slot's tooltip lines under its name, worked out as the mouse comes on it.
func _slot_tip(t: String) -> Array:
	var info: Dictionary = model.techs.get(t, {})
	var lines: Array = _cost_lines(info) if info.has("ingredients") else []
	lines.append_array(_click_lines(t))
	return lines


func _click_lines(t: String) -> Array:
	var lines := [["Click: select", "", Kit.DISABLED_TEXT]]
	if queue_clicks and can_queue(t):
		lines.append(["Shift+click or double-click: add to queue", "", Kit.DISABLED_TEXT])
	return lines


func _cost_lines(info: Dictionary) -> Array:
	var lines: Array = []
	if str(info.get("trigger", "")) != "":
		var detail: Array = info.get("trigger_detail", [])
		lines.append([Info.trigger_text(detail, str(info["trigger"])), str(detail[1]) if detail.size() > 1 and str(detail[0]).ends_with("item") else ""])
	else:
		lines.append(["Cost:"])
		for ing in info["ingredients"]:
			if ing is Array and ing.size() >= 2:
				lines.append(["%s × %s" % [Kit.count_text(int(ing[1]) * int(info["count"])), Kit.pretty(str(ing[0]))], str(ing[0])])
		lines.append(["Time: %s" % _time_text(float(info["seconds"]) * int(info["count"]))])
	if float(info.get("saved", 0.0)) > 0.0:
		lines.append(["%d%% done" % roundi(float(info["saved"]) * 100.0), "", Kit.YELLOW_TEXT])
	var effects: Array = info.get("effects", [])
	if not effects.is_empty():
		lines.append(["Effects:"])
		for e in effects.slice(0, 8):
			if e is Array and e.size() >= 2:
				lines.append(Info.effect_line(e))
	return lines


## A recipe a technology unlocks, as a slot among its Effects, with its recipe tooltip (M3).
static func unlock_slot(recipe: String, m: UiModel) -> Slot:
	var s := Slot.new()
	s.set_stack(recipe, -1)
	if not effect_recipe_tips or m == null:
		s.set_tip(Kit.recipe_name(recipe), [["Unlocked by this technology", "", Kit.DISABLED_TEXT]])
		return s
	s.set_tip("%s (Recipe)" % Kit.recipe_name(recipe))
	s.tip_fn = func() -> Array: return CraftingPanel.recipe_tip_lines(m, m.recipe_info(recipe), false)
	s.mouse_entered.connect(func() -> void: m.recipe_info(recipe))
	return s


## The details' title and big card as the research moves on, without rebuilding them.
func _details_progress() -> void:
	var place := _place(selected)
	var status: String = STATE_NAMES[int(model.techs[selected]["state"])]
	if place == 1:
		status = "Researching %d%%" % roundi(model.research_progress * 100.0)
	elif place > 1:
		status = "Queued"
	_title.text = "%s (%s)" % [title_of(selected), status]
	_big.set_progress(model.research_progress if selected == model.research else -1.0, place)


static func _time_text(seconds: float) -> String:
	var s := roundi(seconds)
	if s < 60:
		return "%ds" % s
	if s < 3600:
		return "%dm %ds" % [s / 60, s % 60] if s % 60 != 0 else "%dm" % (s / 60)
	return "%dh %dm" % [s / 3600, (s % 3600) / 60]


## Puts a queued technology where `to_tech` is in the queue ("": last), as Factorio's handle does, unless one would
## come before what it needs. By names: the queue may have changed while the mouse was held.
func move_in_queue(tech: String, to_tech: String) -> void:
	var order: Array = model.queue_order()
	var to := order.find(to_tech) + 1 if to_tech != "" else order.size()
	if to < 1 or not order.has(tech):
		return
	order.erase(tech)
	order.insert(to - 1, tech)
	for i in order.size():
		for pre in (model.techs.get(order[i], {}) as Dictionary).get("prerequisites", []):
			if model.techs.has(pre) and int(model.techs[pre]["state"]) != 2 and not order.slice(0, i).has(pre):
				var said := LocaleNames.core_text("gui-technology-queue.cannot-move-because-of-prerequisite")
				refused.emit(said if said != "" else "%s needs %s first" % [title_of(str(order[i])), title_of(str(pre))])
				return
	model.move_research(tech, to)


## Factorio's queue: seven technology slots, the first being researched; empty places dark.
func _refresh_queue() -> void:
	var sig := JSON.stringify([model.research, model.research_queue, selected, model.techs.size()])
	if sig == _queue_sig:
		for child in _queue_box.get_children():
			if child is TechSlot:
				var t := str(child.get_meta("tech", ""))
				(child as TechSlot).set_progress(model.research_progress if t == model.research else -1.0, _place(t))
		return
	_queue_sig = sig
	for child in _queue_box.get_children():
		_queue_box.remove_child(child)
		child.queue_free()
	var queued: Array = []
	# (Only technologies the window has: one the bridge's list didn't bring, or hasn't yet, would be
	# a slot with no data, a script error.)
	if model.research != "" and model.techs.has(model.research):
		queued.append(model.research)
	for q in model.research_queue:
		if not queued.has(str(q)) and model.techs.has(str(q)):
			queued.append(str(q))
	var takes := func(_at: Vector2, data: Variant) -> bool: return data is Dictionary and data.has("queue_tech")
	for i in QUEUE_SLOTS:
		if i < queued.size():
			var t: String = queued[i]
			var s := _tech_slot(t)
			s.name = "Queue_" + t
			s.set_meta("tech", t)
			s.set_pressed_no_signal(t == selected)
			s.set_progress(model.research_progress if t == model.research else -1.0, _place(t))
			if queue_clicks:
				s.add_remove_button("Cancel research" if t == model.research else "Remove from queue", model.cancel_research.bind(t))
				s.add_drag_handle(takes, func(_at: Vector2, data: Variant) -> void: move_in_queue(str(data["queue_tech"]), t))
			_queue_box.add_child(s)
		else:
			var empty := Panel.new()
			empty.custom_minimum_size = Kit.pxv(CARD.x, CARD.y)
			var st := StyleBoxFlat.new()
			st.bg_color = Color8(31, 31, 31)
			st.border_color = Color8(20, 20, 20)
			st.set_border_width_all(Kit.px(2))
			empty.add_theme_stylebox_override("panel", st)
			empty.set_drag_forwarding(Callable(), takes, func(_at: Vector2, data: Variant) -> void: move_in_queue(str(data["queue_tech"]), ""))
			_queue_box.add_child(empty)


func _refresh_details() -> void:
	# The queue too: what Start research would add before it, and whether that fits (L12).
	var sig := "%s|%d|%s|%s|%s" % [selected, _place(selected), model.research, JSON.stringify(model.techs.get(selected, {})),
		JSON.stringify(model.research_queue)]
	if sig == _details_sig and is_instance_valid(_big):
		_details_progress()
		return
	_details_sig = sig
	for child in _details.get_children():
		_details.remove_child(child)
		child.queue_free()
	if selected == "" or not model.techs.has(selected):
		_title.text = "Technology"
		_details.add_child(Kit.label("Select a technology."))
		return
	var info: Dictionary = model.techs[selected]
	var state := int(info["state"])
	var place := _place(selected)
	var big := _tech_slot(selected)
	big.custom_minimum_size = Kit.pxv(BIG_CARD.x, BIG_CARD.y)
	big.disabled = true
	big.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	_details.add_child(big)
	_big = big
	_details_progress()

	var col := VBoxContainer.new()
	col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	col.add_theme_constant_override("separation", Kit.px(4))
	_details.add_child(col)
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.focus_mode = Control.FOCUS_NONE
	col.add_child(scroll)
	var v := VBoxContainer.new()
	v.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	v.add_theme_constant_override("separation", Kit.px(6))
	scroll.add_child(v)

	var max_level := int(info.get("max_level", 1))
	if str(info.get("trigger", "")) != "":
		var detail: Array = info.get("trigger_detail", [])
		v.add_child(Kit.label("Unlocked by doing it", "FHeading"))
		var task := HBoxContainer.new()
		task.add_theme_constant_override("separation", Kit.px(6))
		if detail.size() > 1 and str(detail[1]) != "":
			task.add_child(_pack_slot(str(detail[1]), int(detail[2]) if detail.size() > 2 else 1))
		var tl := Kit.label(Info.trigger_text(detail, str(info["trigger"])))
		tl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		task.add_child(tl)
		v.add_child(task)
	else:
		v.add_child(Kit.label("Cost", "FHeading"))
		# Factorio: each pack per unit in a row of slots, the time per unit, then × units.
		var cost_frame := Kit.panel("FDeepFrame")
		var cost := HBoxContainer.new()
		cost.add_theme_constant_override("separation", 0)
		for ing in info["ingredients"]:
			if ing is Array and ing.size() >= 2:
				cost.add_child(_pack_slot(str(ing[0]), int(ing[1])))
		var clock := TextureRect.new()
		clock.texture = GuiAssets.core_sprite("clock-icon.png")
		clock.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		clock.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		clock.custom_minimum_size = Kit.pxv(16, 16)
		clock.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		cost.add_child(clock)
		var secs := Kit.label(str(snappedf(float(info["seconds"]), 0.1)).trim_suffix(".0"))
		secs.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		cost.add_child(secs)
		var units := Kit.label("  × %d" % int(info["count"]))
		units.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		units.tooltip_text = "%d units × %ss = %s" % [int(info["count"]), str(snappedf(float(info["seconds"]), 0.1)), _time_text(float(info["seconds"]) * int(info["count"]))]
		units.mouse_filter = Control.MOUSE_FILTER_PASS
		cost.add_child(units)
		cost_frame.add_child(cost)
		v.add_child(cost_frame)
		if str(info.get("formula", "")) != "":
			var f := Kit.label("Units: %s (L: the level)" % str(info["formula"]))
			f.add_theme_color_override("font_color", Kit.DISABLED_TEXT)
			v.add_child(f)
	if max_level == -1:
		var inf := Kit.label("Infinite technology: each level costs more")
		inf.add_theme_color_override("font_color", Kit.YELLOW_TEXT)
		v.add_child(inf)
	elif max_level > 1:
		v.add_child(Kit.label("Level %d of %d" % [int(info.get("level", 1)), max_level]))
	if float(info.get("saved", 0.0)) > 0.0 and selected != model.research:
		v.add_child(Kit.label("%d%% researched before it was stopped" % roundi(float(info["saved"]) * 100.0)))
	var unlocks := HFlowContainer.new()
	unlocks.add_theme_constant_override("h_separation", Kit.px(2))
	var bonuses: Array = []
	for e in info.get("effects", []):
		if e is Array and e.size() >= 2:
			if str(e[0]) == "unlock-recipe":
				unlocks.add_child(unlock_slot(str(e[1]), model))
			else:
				bonuses.append(Info.effect_line(e))
	if int(info.get("effects_more", 0)) > 0:
		bonuses.append(["and %s more" % Kit.count_text(int(info["effects_more"])), "", Kit.DISABLED_TEXT])
	if unlocks.get_child_count() > 0 or not bonuses.is_empty():
		v.add_child(Kit.label("Effects", "FHeading"))
		if unlocks.get_child_count() > 0:
			v.add_child(unlocks)
		for b in bonuses:
			v.add_child(Kit.label(str(b[0])))
	var about := Info.description("technology", selected)
	if about != "":
		var d := Kit.label(about)
		d.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		d.custom_minimum_size.x = Kit.px(LEFT_WIDTH - BIG_CARD.x - 60)
		v.add_child(d)

	var buttons := HBoxContainer.new()
	buttons.add_theme_constant_override("separation", Kit.px(8))
	buttons.alignment = BoxContainer.ALIGNMENT_END
	col.add_child(buttons)
	if place > 0:
		var cancel := _dialog_button("Cancel research" if place == 1 else "Remove from queue", "FRedButton")
		cancel.pressed.connect(func() -> void: model.cancel_research(selected))
		buttons.add_child(cancel)
	# One whose prerequisites aren't researched takes the missing ones into the queue first (L12).
	if _offered(selected):
		var start := _dialog_button("Start research" if model.research == "" else "Add to queue", "")
		var why := queue_refusal(selected)
		start.disabled = why != ""
		start.tooltip_text = why
		if why == "" and state == 0:
			var names := PackedStringArray()
			for p in missing_prerequisites(selected):
				names.append(title_of(str(p)))
			if not names.is_empty():
				start.tooltip_text = "Queues first: %s" % ", ".join(names)
		start.pressed.connect(func() -> void: model.start_research(selected))
		buttons.add_child(start)


func _pack_slot(pack: String, n: int) -> Control:
	var s := Slot.new()
	s.set_stack(pack, n)
	s.set_tip(Kit.pretty(pack), [["%d per unit" % n]])
	return s


func _dialog_button(text: String, variation: String) -> Button:
	var b := Button.new()
	b.text = text
	if variation != "":
		b.theme_type_variation = variation
	b.focus_mode = Control.FOCUS_NONE
	b.custom_minimum_size = Kit.pxv(112, 28)
	return b


## Ctrl+F: the list's search.
func _unhandled_key_input(event: InputEvent) -> void:
	var k := event as InputEventKey
	if visible and k != null and k.pressed and k.ctrl_pressed and k.keycode == KEY_F:
		toggle_search()
		get_viewport().set_input_as_handled()
