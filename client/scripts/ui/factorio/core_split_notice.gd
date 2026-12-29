extends Control
## The core split's one-time notice (core_split.gd): what happened, that Factorio has every core back,
## and where the setting is, in Factorio's dialog style (MenuKit's window and button row), with a
## "Don't show again" box (`factorio/core_split_notice`). OK, the X and Esc close it.

const MenuKit := preload("res://scripts/menu/menu_kit.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const Sfx := preload("res://scripts/fx/sfx.gd")

var text := ""
var never: CheckBox
var ok: Button


func _ready() -> void:
	name = "CoreSplitNotice"
	theme = MenuKit.theme()  # no theme passes through the CanvasLayer it is on
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	var o := MenuKit.overlay(0.0)
	add_child(o)
	var w: Array = MenuKit.window("CPU cores", true)
	var frame: PanelContainer = w[0]
	frame.name = "Frame"
	(w[2] as Button).pressed.connect(close)
	var box: VBoxContainer = w[1]
	var body := MenuKit.paragraph(text, 460)
	body.name = "Text"
	box.add_child(body)
	never = MenuKit.checkbox("Don't show again", false)
	never.name = "Never"
	box.add_child(never)
	var row: Array = MenuKit.dialog_buttons("", "OK")
	ok = row[2]
	ok.name = "OK"
	ok.pressed.connect(close)
	box.add_child(row[0])
	MenuKit.overlay_center(o).add_child(frame)


func _unhandled_key_input(event: InputEvent) -> void:
	if event.is_action_pressed("ui_cancel"):
		get_viewport().set_input_as_handled()
		close()


func close() -> void:
	Sfx.play_ui("gui-click")
	if never != null and never.button_pressed:
		Settings.set_value("factorio", "core_split_notice", false)
	queue_free()
