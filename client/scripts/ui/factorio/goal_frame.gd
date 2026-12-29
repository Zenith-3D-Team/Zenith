extends PanelContainer
## The scenario's goal at the top left (`goal`), as Factorio's goal frame: "Objective" over the text a scenario set with
## set_goal_description, until it takes it away. Factorio's "goal updated" sound isn't played: the API doesn't say
## whether the scenario wanted it. --goal-text=off: nothing.

const Kit := preload("res://scripts/ui/factorio/kit.gd")
const UiModel := preload("res://scripts/ui/factorio/ui_model.gd")
const RichText := preload("res://scripts/ui/factorio/rich_text.gd")
const LocaleNames := preload("res://scripts/world/locale_names.gd")
const FactorioKeys := preload("res://scripts/player/factorio_keys.gd")
const Controls := preload("res://scripts/player/controls.gd")
const Switches := preload("res://scripts/switches.gd")

const TEXT_WIDTH := 512  # goal_frame maximal_width without its paddings

## Controls that are the mouse's, in Zenith as in Factorio: their name in [control-keys].
const MOUSE := {"mine": "mouse-button-2", "build": "mouse-button-1", "open-gui": "mouse-button-1", "pick-item": "mouse-button-1"}

var model: UiModel
var enabled := Switches.on("--goal-text")
## The text shown, "" for none.
var text := ""


func _ready() -> void:
	name = "Goal"
	theme_type_variation = "FFrame"
	visible = false
	if model != null:
		model.goal_changed.connect(show_goal)


## `info` is the message `goal`, or {} when the game it was of is gone.
func show_goal(info: Dictionary) -> void:
	if not enabled:
		return
	var now := LocaleNames.localise_in_level(info.get("text"), str(info.get("lv", "")), str(info.get("cp", "")), key_of).strip_edges()
	if now.contains("Unknown key: "):
		now = ""  # a downloaded scenario's own text, which is only in the save
	if now == text:
		return
	text = now
	for old in get_children():
		remove_child(old)
		old.queue_free()
	visible = text != ""
	if text == "":
		return
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 0)
	add_child(box)
	var title := LocaleNames.core_text("gui-goal-description.title")
	var caption := Kit.label(title if title != "" else "Objective", "FCaption")
	caption.custom_minimum_size.y = Kit.px(28)
	box.add_child(caption)
	var inner := Kit.panel("FShallowFrame")
	box.add_child(inner)
	var pad := MarginContainer.new()
	for side in ["left", "right"]:
		pad.add_theme_constant_override("margin_" + side, Kit.px(12))
	for side in ["top", "bottom"]:  # goal_inner_frame
		pad.add_theme_constant_override("margin_" + side, Kit.px(8))
	inner.add_child(pad)
	var label := RichText.label(text)
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.custom_minimum_size.x = _text_width()
	pad.add_child(label)
	reset_size()


## What to press in Zenith for one of Factorio's controls, as Factorio writes a key in a text; "" when it has none.
static func key_of(control: String) -> String:
	var key := ""
	if control == "move":
		for way: String in ["move_up", "move_left", "move_down", "move_right"]:
			var one := _first_key(way)
			key += one if key == "" or key.length() + one.length() <= 4 else ", " + one
	elif MOUSE.has(control):
		key = LocaleNames.core_text("control-keys." + str(MOUSE[control]))
	elif control == "confirm-gui":
		key = _first_key("open_screen")
	elif FactorioKeys.ACTIONS.has(control):
		key = _first_key(str(FactorioKeys.ACTIONS[control]))
	return "[font=default-bold][color=128,206,240]%s[/color][/font]" % key if key != "" else ""


static func _first_key(action: String) -> String:
	return Controls.keys_text(action).get_slice(" / ", 0)


## As wide as its longest line, at most Factorio's width; bold parts are wider than they measure.
func _text_width() -> float:
	var font := Kit.font("regular")
	if font == null:
		font = get_theme_default_font()
	var widest := 0.0
	for line in text.split("\n"):
		widest = maxf(widest, RichText.width(font, line, Kit.px(14)))
	if RichText.has_tags(text):
		widest *= 1.15
	return minf(ceilf(widest) + Kit.px(2), Kit.px(TEXT_WIDTH))
