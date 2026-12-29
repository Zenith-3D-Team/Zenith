extends RefCounted
## The colour picker of every ColorPickerButton here (character, lamps, trains, mod settings), as Factorio's:
## an opaque window with red, green and blue sliders, a field for each value and Factorio's player colours
## (utility-constants' player_colors, read from the install). Godot's picker stays inside, hidden: the button
## still holds the colour and says popup_closed.
## `--factorio-picker=off`: Godot's picker as it comes, as before.

const Controls := preload("res://scripts/player/controls.gd")
const ItemIcons := preload("res://scripts/world/item_icons.gd")
const Kit := preload("res://scripts/ui/factorio/kit.gd")
const MenuKit := preload("res://scripts/menu/menu_kit.gd")
const Switches := preload("res://scripts/switches.gd")

const BOX := "FactorioColor"


## The player colours of utility-constants.lua's `source`, in its order.
static func parse_presets(source: String) -> Array:
	var out: Array = []
	var row := RegEx.create_from_string("player_color\\s*=\\s*\\{\\s*([0-9.]+)\\s*,\\s*([0-9.]+)\\s*,\\s*([0-9.]+)")
	for m in row.search_all(source):
		var c := Color(float(m.get_string(1)), float(m.get_string(2)), float(m.get_string(3)))
		if not out.has(c):
			out.append(c)
	return out


static func presets() -> Array:
	var data := ItemIcons.factorio_data_dir()
	var path := data.path_join("core/prototypes/utility-constants.lua") if data != "" else ""
	return parse_presets(FileAccess.get_file_as_string(path)) if path != "" and FileAccess.file_exists(path) else []


## Call from the button's picker_created, with its picker: the button's popup becomes Factorio's colour window.
static func style(picker: ColorPicker, colors: Array) -> void:
	if not Switches.on("--factorio-picker"):
		return
	var popup := picker.get_parent() as PopupPanel
	var button := (popup.get_parent() if popup != null else null) as ColorPickerButton
	if button == null:
		return
	# Hidden, it still counts in the popup's size: every part of it off, so it takes no room.
	picker.visible = false
	picker.picker_shape = ColorPicker.SHAPE_NONE
	for part: StringName in [&"color_modes_visible", &"sampler_visible", &"sliders_visible", &"hex_visible", &"presets_visible", &"can_add_swatches"]:
		picker.set(part, false)
	var before := [button.color]
	popup.about_to_popup.connect(func() -> void:
		before[0] = button.color
		_fill(button, popup, colors))
	# The button says popup_closed only while Godot's picker shows, so it is said here; Esc takes the colour
	# back, as with Godot's picker.
	popup.popup_hide.connect(func() -> void:
		if Input.is_action_just_pressed("ui_cancel") and button.color != before[0]:
			button.color = before[0]
			button.color_changed.emit(button.color)
		button.set_pressed_no_signal(false)
		button.popup_closed.emit())
	popup.window_input.connect(func(event: InputEvent) -> void:
		var key := event as InputEventKey
		# (E, as it closes Factorio's windows; Esc and a click outside are the popup's own.)
		if key != null and key.pressed and not key.echo and Controls.pressed(event, "open_screen"):
			popup.set_input_as_handled()
			popup.hide())
	_fill(button, popup, colors)


## The window's contents, made anew at each opening: the interface's scale and skin may have changed.
static func _fill(button: ColorPickerButton, popup: PopupPanel, colors: Array) -> void:
	var old := popup.get_node_or_null(BOX)
	if old != null:
		popup.remove_child(old)
		old.queue_free()
	popup.theme = MenuKit.theme()
	popup.add_theme_stylebox_override("panel", Kit.style("frame"))
	var box := VBoxContainer.new()
	box.name = BOX
	box.add_theme_constant_override("separation", Kit.px(8))

	var bar := HBoxContainer.new()
	bar.add_theme_constant_override("separation", Kit.px(8))
	var caption := Kit.label("Color", "FCaption")
	caption.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	bar.add_child(caption)
	var close := Kit.close_button()
	close.pressed.connect(popup.hide)
	bar.add_child(close)
	box.add_child(bar)

	var inner := Kit.panel("FShallowFrame")
	var pad := MarginContainer.new()
	for side in ["left", "top", "right", "bottom"]:
		pad.add_theme_constant_override("margin_" + side, Kit.px(12))
	var rows := VBoxContainer.new()
	rows.add_theme_constant_override("separation", Kit.px(8))
	var names := ["R", "G", "B"]
	if button.edit_alpha:  # (a mod's colour setting has an alpha)
		names.append("A")
	for i in names.size():
		rows.add_child(_channel(button, i, names[i]))
	if not colors.is_empty():
		rows.add_child(_swatches(button, rows, colors))
	pad.add_child(rows)
	inner.add_child(pad)
	box.add_child(inner)
	popup.add_child(box)
	_fit.call_deferred(button, popup)


## One channel: its letter, its slider and the field with its number (0 to 255).
static func _channel(button: ColorPickerButton, index: int, letter: String) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.name = letter
	row.add_theme_constant_override("separation", Kit.px(8))
	var name_label := Kit.label(letter, "FHeading")
	name_label.custom_minimum_size.x = Kit.px(14)
	row.add_child(name_label)
	var value := roundi(button.color[index] * 255.0)
	var slider := MenuKit.slider(0, 255, 1, value)
	slider.name = "Slider"
	slider.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.add_child(slider)
	var field := MenuKit.textbox(str(value))
	field.name = "Value"
	field.custom_minimum_size = Kit.pxv(56, 28)
	field.max_length = 3
	field.alignment = HORIZONTAL_ALIGNMENT_RIGHT
	row.add_child(field)
	slider.value_changed.connect(func(to: float) -> void:
		var c := button.color
		# (A value a hair off the slider's step, as the game sends them, stays as it is until it's moved.)
		c[index] = to / 255.0
		button.color = c
		if not field.has_focus():
			field.text = str(int(to))
		button.color_changed.emit(c))
	field.text_changed.connect(func(text: String) -> void:
		if text.is_valid_int():
			slider.value = text.to_int())
	var show_value := func() -> void: field.text = str(int(slider.value))
	field.focus_exited.connect(show_value)
	field.text_submitted.connect(func(_t: String) -> void: show_value.call())
	return row


## Factorio's player colours, a button each.
static func _swatches(button: ColorPickerButton, rows: Control, colors: Array) -> GridContainer:
	var grid := GridContainer.new()
	grid.name = "Swatches"
	grid.columns = 10
	grid.add_theme_constant_override("h_separation", Kit.px(2))
	grid.add_theme_constant_override("v_separation", Kit.px(2))
	for preset: Color in colors:
		var b := Button.new()
		b.theme_type_variation = "FSlot"
		b.custom_minimum_size = Kit.pxv(28, 28)
		b.focus_mode = Control.FOCUS_NONE
		var fill := ColorRect.new()
		fill.color = Color(preset, 1.0)
		fill.mouse_filter = Control.MOUSE_FILTER_IGNORE
		fill.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT, Control.PRESET_MODE_MINSIZE, Kit.px(4))
		b.add_child(fill)
		b.pressed.connect(func() -> void:
			var names := ["R", "G", "B"]
			for i in 3:
				(rows.get_node(names[i] + "/Slider") as HSlider).value = roundi(preset[i] * 255.0))
		grid.add_child(b)
	return grid


## The popup at the size its contents need, all of it on screen.
static func _fit(button: ColorPickerButton, popup: PopupPanel) -> void:
	if not is_instance_valid(button) or not is_instance_valid(popup) or not popup.visible:
		return
	popup.reset_size()
	var room := Vector2i(button.get_viewport_rect().size) - popup.size
	popup.position = popup.position.clamp(Vector2i.ZERO, room.max(Vector2i.ZERO))
