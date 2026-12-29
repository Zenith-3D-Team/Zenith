extends Control
## Factorio's "Victory!" window: the scenario is finished (`won`), the world dims and a window says so until
## Continue (the button, Enter or E); the game goes on behind it. The words, the picture and the sound are the
## player's install's, read when shown: the API can't read a scenario's own back, so only freeplay's win has its
## message, every other ending the title alone. --win-screen=off: nothing.

const Kit := preload("res://scripts/ui/factorio/kit.gd")
const UiModel := preload("res://scripts/ui/factorio/ui_model.gd")
const GuiAssets := preload("res://scripts/ui/factorio/gui_assets.gd")
const RichText := preload("res://scripts/ui/factorio/rich_text.gd")
const LocaleNames := preload("res://scripts/world/locale_names.gd")
const Controls := preload("res://scripts/player/controls.gd")
const Switches := preload("res://scripts/switches.gd")
const Sfx := preload("res://scripts/fx/sfx.gd")

const TEXT_WIDTH := 484  # finished_game_label
const PICTURE := Vector2(200, 300)  # the 400x600 picture at half its size, as the GUI's others

var model: UiModel
var enabled := Switches.on("--win-screen")

var _center := CenterContainer.new()


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP  # the world can't be clicked behind it
	visible = false
	var dim := ColorRect.new()
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dim.color = Color(0, 0, 0, 0.5)
	dim.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(dim)
	_center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_center)
	if model != null:
		model.game_ended.connect(show_end)


func is_open() -> bool:
	return visible


## `info` is the message `won`.
func show_end(info: Dictionary) -> void:
	if not enabled:
		return
	var won := int(info.get("w", 0)) == 1
	for old in _center.get_children():
		_center.remove_child(old)
		old.queue_free()
	_center.add_child(_window(info, won))
	visible = true
	move_to_front()  # over a window that is open
	Sfx.play_utility("game_won" if won else "game_lost")


func confirm() -> void:
	visible = false


func _shortcut_input(event: InputEvent) -> void:
	var key := event as InputEventKey
	if not visible or key == null:
		return
	var enter := key.pressed and not key.echo and key.keycode in [KEY_ENTER, KEY_KP_ENTER] and key.get_modifiers_mask() == 0
	if enter or Controls.pressed(event, "open_screen"):
		get_viewport().set_input_as_handled()
		confirm()


func _window(info: Dictionary, won: bool) -> Control:
	var space_age := int(info.get("sa", 0)) == 1
	var frame := Kit.panel("FFrame")
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", Kit.px(8))
	frame.add_child(box)
	box.add_child(Kit.title_bar(_words("victory", "You won") if won else _words("lost", "You lost"), false))
	var inner := Kit.panel("FShallowFrame")
	box.add_child(inner)
	var pad := MarginContainer.new()
	for side in ["left", "top", "right", "bottom"]:
		pad.add_theme_constant_override("margin_" + side, Kit.px(12))
	inner.add_child(pad)
	var columns := HBoxContainer.new()
	columns.add_theme_constant_override("separation", Kit.px(12))
	pad.add_child(columns)
	var lines := VBoxContainer.new()
	lines.add_theme_constant_override("separation", Kit.px(8))
	if won and str(info.get("lv", "")) == "freeplay":
		var picture := GuiAssets.data_sprite("base/script/freeplay/victory%s.png" % ("-space-age" if space_age else ""))
		if picture != null:
			var shown := TextureRect.new()
			shown.name = "Picture"
			shown.texture = picture
			shown.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			shown.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			shown.custom_minimum_size = Kit.pxv(PICTURE.x, PICTURE.y)
			columns.add_child(shown)
		_add_text(lines, LocaleNames.scenario_text("freeplay", "victory-message" + ("-space-age" if space_age else "")))
		for i in range(1, 5):
			var point := LocaleNames.scenario_text("freeplay", "victory-bullet-point-%d" % i)
			_add_text(lines, "• " + point if point != "" else "")
		_add_text(lines, LocaleNames.scenario_text("freeplay", "victory-final-message"))
	columns.add_child(lines)
	var seconds := int(info.get("played", 0)) / 60
	_add_text(lines, "%s: %d:%02d:%02d" % [_words("time-played", "Time played"), seconds / 3600, seconds / 60 % 60, seconds % 60])
	var row := HBoxContainer.new()
	row.alignment = BoxContainer.ALIGNMENT_END
	box.add_child(row)
	var button := Button.new()
	button.name = "Continue"
	button.text = _words("continue", "Continue")
	button.theme_type_variation = "FConfirmButton"
	button.focus_mode = Control.FOCUS_NONE
	button.custom_minimum_size = Kit.pxv(160, 36)
	button.pressed.connect(confirm)
	row.add_child(button)
	return frame


## One of [gui-game-finished]'s, or ours without an install.
func _words(key: String, ours: String) -> String:
	var text := LocaleNames.core_text("gui-game-finished." + key)
	return text if text != "" else ours


func _add_text(lines: VBoxContainer, text: String) -> void:
	if text == "":
		return
	var label := RichText.label(text)
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.custom_minimum_size.x = Kit.px(TEXT_WIDTH)
	lines.add_child(label)
