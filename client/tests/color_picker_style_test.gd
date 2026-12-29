extends SceneTree
## color_picker_style.gd: the presets read from utility-constants, and the colour window the buttons open: opaque,
## three sliders (no intensity, no Godot foldouts), inside the screen at interface scales 1, 1.25 and 1.5, the
## colour applying as before, Esc and E closing it.
##   godot --headless --audio-driver Dummy --path client --log-file <abs> -s res://tests/color_picker_style_test.gd

const SOURCE := """
  { name = "red"    , player_color = {0.815, 0.024, 0.0, 0.5}, chat_color = {1.000, 0.166, 0.141} },
  { name = "green"  , player_color = {0.093, 0.768, 0.172, 0.5}, chat_color = {0.173, 0.824, 0.250} },
"""

var _failed := 0


class Screen:
	var unit := 7
	var sent: Array = []
	var model: Screen:
		get:
			return self

	func set_color(_unit: int, rgb: Array) -> void:
		sent.append(rgb)


func _check(ok: bool, what: String) -> void:
	print(("PASS: " if ok else "FAIL: ") + what)
	if not ok:
		_failed += 1


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	load("res://scripts/player/player_input.gd").define_actions()
	var Style = load("res://scripts/ui/factorio/color_picker_style.gd")
	var Kit = load("res://scripts/ui/factorio/kit.gd")
	var LogicKit = load("res://scripts/ui/factorio/logic_kit.gd")
	var colors: Array = Style.parse_presets(SOURCE)
	_check(colors.size() == 2, "the player colours are read: %s" % [colors])
	root.size = Vector2i(1280, 720)
	for ui_scale: float in [1.0, 1.25, 1.5]:
		Kit.scale = ui_scale
		# The character's button, as character_window.gd makes it, at the screen's corner.
		var button := ColorPickerButton.new()
		button.edit_alpha = false
		button.color = Color8(183, 118, 19)
		button.position = Vector2(1240, 690)
		button.picker_created.connect(func() -> void: Style.style(button.get_picker(), colors))
		root.add_child(button)
		var closed := [0]
		button.popup_closed.connect(func() -> void: closed[0] += 1)
		button.get_popup().popup_centered()
		await _frames()
		_window_checks(button.get_popup(), "character, scale %s" % ui_scale, ui_scale)
		var box := button.get_popup().get_node_or_null("FactorioColor")
		_check(box != null and box.find_child("Swatches", true, false).get_child_count() == 2, "the two player colours are buttons")
		if box != null:
			var changed: Array = []
			button.color_changed.connect(func(c: Color) -> void: changed.append(c))
			var red := box.find_child("R", true, false)
			(red.get_node("Slider") as HSlider).value = 10
			_check(button.color.r8 == 10 and button.color.g8 == 118 and not changed.is_empty() and (red.get_node("Value") as LineEdit).text == "10",
				"the red slider sets the colour and its field: %s" % button.color)
			var field := red.get_node("Value") as LineEdit
			field.text = "200"
			field.text_changed.emit("200")
			_check(button.color.r8 == 200, "a number typed sets the colour: %s" % button.color)
			(box.find_child("Swatches", true, false).get_child(1) as Button).pressed.emit()
			_check(button.color.g8 == Color(colors[1]).g8, "a player colour's button takes it: %s" % button.color)
		for code: Key in [KEY_ESCAPE, KEY_E]:
			button.get_popup().popup_centered()
			await _frames()
			var before: int = closed[0]
			var key := InputEventKey.new()
			key.keycode = code
			key.physical_keycode = code
			key.pressed = true
			root.push_input(key)  # (as the player's key arrives: the root passes it to the popup)
			await _frames()
			_check(not button.get_popup().visible and closed[0] == before + 1, "%s closes it, popup_closed once" % OS.get_keycode_string(code))
		button.queue_free()

		# A lamp's or train stop's (logic_kit.gd).
		var screen := Screen.new()
		var row: Control = LogicKit.color_buttons(screen, [10, 20, 200])
		root.add_child(row)
		var lamp := row.find_child("ColorPicker", true, false) as ColorPickerButton
		lamp.get_popup().popup_centered()
		await _frames()
		_window_checks(lamp.get_popup(), "lamp, scale %s" % ui_scale, ui_scale)
		var lamp_box := lamp.get_popup().get_node_or_null("FactorioColor")
		if lamp_box != null:
			(lamp_box.find_child("G", true, false).get_node("Slider") as HSlider).value = 40
			(lamp_box.find_children("*", "Button", true, false)[0] as Button).pressed.emit()  # the close button
			await _frames()
			_check(screen.sent == [[10, 40, 200]], "closing it sends the lamp its colour, once: %s" % [screen.sent])
		lamp.get_popup().hide()
		row.free()
	quit(1 if _failed else 0)


func _frames() -> void:
	for i in 3:
		await process_frame


func _window_checks(popup: PopupPanel, what: String, ui_scale: float) -> void:
	_check(popup.has_theme_stylebox_override("panel"), "%s: the window has Factorio's frame, not Godot's see-through panel" % what)
	var sliders := 0
	var folds := 0
	# (The picker's own sliders are internal children: find_children misses them.)
	var all: Array = popup.get_children(true)
	var at := 0
	while at < all.size():
		all.append_array(all[at].get_children(true))
		at += 1
	for n: Node in all:
		if n is Control and (n as Control).is_visible_in_tree():
			sliders += 1 if n is HSlider else 0
			folds += 1 if n.get_class() == "FoldableContainer" else 0
	_check(sliders == 3 and folds == 0, "%s: three sliders (no intensity), no foldouts: %d sliders, %d foldouts" % [what, sliders, folds])
	var box := popup.get_node_or_null("FactorioColor") as Control
	var spare := Vector2(popup.size) - (box.get_combined_minimum_size() if box != null else Vector2.ZERO)
	_check(box != null and spare.y <= 48.0 * ui_scale and spare.x <= 48.0 * ui_scale, "%s: the window is no larger than what is in it: %s spare" % [what, spare])
	var screen := Rect2(Vector2.ZERO, Vector2(root.size))
	_check(popup.visible and screen.encloses(Rect2(popup.position, popup.size)), "%s: inside the screen: %s %s" % [what, popup.position, popup.size])
