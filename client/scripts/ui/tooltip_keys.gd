extends Node
## Factorio's "Activate tooltip" (its control activate-tooltip, Shift by default; QOL E3): while the key is
## held, the tooltip of what the mouse is on shows at once, without waiting for the tooltip delay (Factorio:
## "Shows the tooltip when the tooltip delay is set to a large value or "Never"."). Moving the mouse onto
## something else while it is held shows that one's; letting go, or Godot's own tooltip coming up for the
## same thing, takes it away.
##
## Godot can't be asked to show its tooltip early: a viewport reads gui/timers/tooltip_delay_sec once, when
## it is made (viewport.cpp's constructor, 4.7.2), and nothing shows a tooltip on request. So this builds the
## same tooltip Godot would: the owner found the way Viewport._gui_get_tooltip finds it (up through the
## parents that let the mouse through), its _make_custom_tooltip (a slot's, a recipe's) or a TooltipLabel
## with its text, in a TooltipPanel, placed as Godot places one (the mouse plus
## display/mouse_cursor/tooltip_position_offset, turned back at the screen's edges). The panel is an
## internal child of the owner, as Godot's popup is, so it has the owner's theme and goes with it.
##
## The rebindable action is `activate_tooltip` (controls.gd). The entity tooltip's scrolling (Factorio's
## scroll-tooltip-up/-down, Shift + wheel) is entity_info.gd's scroll(). `--tooltip-keys=off`: neither, as
## before.

const Controls := preload("res://scripts/player/controls.gd")
const EscTooltip := preload("res://scripts/ui/esc_tooltip.gd")
const Switches := preload("res://scripts/switches.gd")

static var enabled := Switches.on("--tooltip-keys")
## Over Godot's own tooltip windows and the game's windows (z of the owner's canvas layer).
const Z := 4000

## The key is held (pressed since the last release).
var held := false
## The tooltip shown now (null: none), whose it is and the text it was made from.
var panel: PanelContainer = null
var owner_control: Control = null
var _text := ""
var _at_size := Vector2.ZERO
## How many were shown (tests).
var shown := 0


func _input(event: InputEvent) -> void:
	if not enabled or not InputMap.has_action("activate_tooltip"):
		return
	if event is InputEventKey:
		if Controls.pressed(event, "activate_tooltip") and not event.is_echo():
			held = true
			show_hovered()
		elif event.is_action_released("activate_tooltip"):
			held = false
			hide_tip()
	elif held and event is InputEventMouseMotion:
		show_hovered.call_deferred()  # after the viewport has found what is under the mouse now


func _process(_delta: float) -> void:
	if panel == null:
		return
	# Let go while another window had the keyboard, the owner gone, or Godot's own tooltip up: ours goes.
	if not Input.is_action_pressed("activate_tooltip") or not is_instance_valid(owner_control) \
			or not owner_control.is_visible_in_tree() or godot_tip_up(get_viewport()):
		if not Input.is_action_pressed("activate_tooltip"):
			held = false
		hide_tip()
	elif panel.get_combined_minimum_size() != _at_size:
		_place_now()


## The tooltip of what the mouse is on now, at once (none over nothing that has one, or while a text box
## has the keyboard: Shift there writes capitals).
func show_hovered() -> void:
	var vp := get_viewport()
	if vp == null or not held:
		return
	var focus := vp.gui_get_focus_owner()
	if focus is LineEdit or focus is TextEdit:
		hide_tip()
		return
	var over := vp.gui_get_hovered_control()
	if over == null or (panel != null and (over == panel or panel.is_ancestor_of(over))) or godot_tip_up(vp):
		if over == null:
			hide_tip()
		return
	var found := tooltip_of(over, over.get_global_transform_with_canvas().affine_inverse() * vp.get_mouse_position())
	var who: Control = found[0]
	var text := str(found[1])
	if who == null:
		hide_tip()
		return
	if panel != null and who == owner_control and text == _text:
		return
	hide_tip()
	var content := make_content(who, text)
	if content == null:
		return
	panel = PanelContainer.new()
	panel.name = "ActivatedTooltip"
	panel.theme_type_variation = &"TooltipPanel"
	panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	panel.top_level = true
	panel.z_as_relative = false
	panel.z_index = Z
	panel.add_child(content)
	who.add_child(panel, false, Node.INTERNAL_MODE_FRONT)
	owner_control = who
	_text = text
	shown += 1
	_place_now()


## Sized to what it holds and placed by the mouse (again once its labels have their size).
func _place_now() -> void:
	panel.reset_size()
	_at_size = panel.size
	place(panel, panel.get_global_mouse_position(), panel.get_viewport_rect())


## Godot's own tooltip is up (not one it is taking away this frame).
static func godot_tip_up(vp: Viewport) -> bool:
	var tip := EscTooltip.showing(vp)
	return tip != null and not tip.is_queued_for_deletion()


func hide_tip() -> void:
	if panel != null and is_instance_valid(panel):
		panel.queue_free()
	panel = null
	owner_control = null
	_text = ""


## [owner, text]: the control whose tooltip shows at `local` (in `over`'s own coordinates) and its text, as
## Godot's Viewport._gui_get_tooltip finds them: up through the parents while the text is empty, stopping
## at one that stops the mouse or is top level. [null, ""] for nothing.
static func tooltip_of(over: Control, local: Vector2) -> Array:
	var c := over
	var pos := local
	var who: Control = null
	var text := ""
	while c != null:
		text = c.get_tooltip(pos)
		who = c
		if text != "" or c.mouse_filter == Control.MOUSE_FILTER_STOP or c.top_level:
			break
		pos = c.get_transform() * pos
		c = c.get_parent_control()
	return [who, text.strip_edges()]


## What Godot puts in its tooltip: the owner's (`who`) _make_custom_tooltip, else a TooltipLabel with the text; null
## when there is nothing to show (no text and no custom one, or a custom one made hidden).
static func make_content(who: Control, text: String) -> Control:
	var custom: Object = null
	if who.get_script() != null and who.has_method("_make_custom_tooltip"):
		custom = who.call("_make_custom_tooltip", text)
	if custom is Control:
		var c := custom as Control
		if not c.visible:
			c.queue_free()
			return null
		c.mouse_filter = Control.MOUSE_FILTER_IGNORE
		return c
	if text == "":
		return null
	var label := Label.new()
	label.theme_type_variation = &"TooltipLabel"
	label.text = text
	return label


## Godot's placing: down and right of the mouse by the tooltip offset, the other way where that leaves the
## screen, against the edge where neither fits.
static func place(tip: Control, mouse: Vector2, screen: Rect2) -> void:
	var offset: Vector2 = ProjectSettings.get_setting("display/mouse_cursor/tooltip_position_offset", Vector2(10, 10))
	var r := Rect2(mouse + offset, tip.size)
	if r.end.x > screen.end.x:
		r.position.x = mouse.x - r.size.x - offset.x
		if r.position.x < screen.position.x:
			r.position.x = screen.end.x - r.size.x
	elif r.position.x < screen.position.x:
		r.position.x = screen.position.x
	if r.end.y > screen.end.y:
		r.position.y = mouse.y - r.size.y - offset.y
		if r.position.y < screen.position.y:
			r.position.y = screen.end.y - r.size.y
	elif r.position.y < screen.position.y:
		r.position.y = screen.position.y
	tip.global_position = r.position
