extends RefCounted
## Whether a window or question is drawn in the menus' look. A CanvasLayer passes no theme down, so one put on a layer of
## its own sets it itself; without it the frame, the buttons and the text have Godot's plain look.

const MenuKit := preload("res://scripts/menu/menu_kit.gd")


## The frames, buttons and labels under `root` that don't have the menus' theme ([] = all do). None found is a fault too.
static func missing(root: Node) -> Array:
	var theme := MenuKit.theme()
	var out := []
	var seen := {"PanelContainer": 0, "Button": 0, "Label": 0}
	for c: Node in root.find_children("*", "Control", true, false):
		var kind := "PanelContainer" if c is PanelContainer else ("Button" if c is Button else ("Label" if c is Label else ""))
		if kind == "":
			continue
		seen[kind] += 1
		var type := str((c as Control).theme_type_variation)
		if type == "":
			type = c.get_class()  # a check box is a Button with a look of its own
		if kind == "Label":
			if not (c as Control).has_theme_font_override("font") and theme.has_font("font", type) and (c as Control).get_theme_font("font") != theme.get_font("font", type):
				out.append("Label " + (c as Label).text.left(20))
			elif not (c as Control).has_theme_font_override("font") and not theme.has_font("font", type) and (c as Control).get_theme_font("font") != theme.default_font:
				out.append("Label " + (c as Label).text.left(20))
			continue
		var box := "panel" if kind == "PanelContainer" else "normal"
		if not (c as Control).has_theme_stylebox_override(box) and theme.has_stylebox(box, type) and (c as Control).get_theme_stylebox(box) != theme.get_stylebox(box, type):
			out.append("%s %s (%s)" % [kind, c.name, type])
	for kind: String in seen:
		if seen[kind] == 0:
			out.append("no " + kind)
	return out
