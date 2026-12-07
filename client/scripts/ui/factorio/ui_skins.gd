extends RefCounted
## Custom UI skin registry and multi-layer procedural StyleBox / widget icon generator.
##
## Built-in skins:
##   auto            follows the active graphics Look (`cozy` for Cozy, `cell-shaded` for Cell Shaded,
##                   `grim-industrial` for Grim Industrial, `factorio` otherwise)
##   factorio        Factorio's original gui-new.png atlas and colours unchanged
##   cozy            Cozy Cottage (warm walnut wood, espresso recessed trays, honey amber hover, sky select)
##   cell-shaded     Cell Shaded Ink (bold comic-ink borders, hard ink offset shadows, comic gold/cyan)
##   grim-industrial Grim Iron (soot-blackened cast iron, rusted copper bevels, furnace-amber glow)
##   midnight        Midnight Slate (deep indigo-slate panels, cool steel rims, frost blue accents)
##
## Add-ons or mods can call `register(id, spec)` to add custom UI skins.

const Switches := preload("res://scripts/switches.gd")

const BUILTIN_ORDER := ["cozy", "cell-shaded", "grim-industrial", "midnight"]

const BUILTINS := {
	"cozy": {
		"name": "Cozy Cottage",
		"description": "Warm handcrafted walnut wood frames, sunlit honey amber highlights, and cozy sky-blue accents.",
		"border_w": 2,
		"corner_r": 5,
		"btn_r": 6,
		"slot_r": 4,
		"shadow_size": 4,
		"shadow_offset": Vector2(0, 2),
		"shadow_color": Color(0.08, 0.04, 0.02, 0.42),
		# Dark wood/cocoa surfaces preserve >= 7:1 contrast with white UI labels
		"frame_bg": Color8(75, 57, 45),
		"frame_border": Color8(42, 30, 23),
		"frame_rim": Color(0.95, 0.85, 0.72, 0.14),
		"deep_bg": Color8(51, 37, 29),
		"deep_border": Color8(29, 20, 15),
		"shallow_bg": Color8(93, 71, 56),
		"shallow_border": Color8(48, 34, 26),
		"subheader_bg": Color8(84, 63, 49),
		"tooltip_bg": Color(43 / 255.0, 31 / 255.0, 25 / 255.0, 0.94),
		"tooltip_border": Color8(26, 17, 13),
		"tooltip_title_bg": Color(244 / 255.0, 224 / 255.0, 192 / 255.0, 0.96),
		"slot_bg": Color8(69, 52, 42),
		"slot_border": Color8(41, 29, 22),
		"slot_deep_bg": Color8(46, 33, 25),
		"hover_bg": Color8(242, 190, 84),
		"pressed_bg": Color8(224, 158, 56),
		"selected_bg": Color8(91, 158, 201),
		"button_bg": Color8(236, 223, 201),
		"button_border": Color8(116, 88, 66),
		"button_disabled_bg": Color8(152, 138, 122),
		"dark_button_bg": Color8(72, 54, 42),
		"green_bg": Color8(130, 194, 141),
		"green_hover": Color8(160, 218, 168),
		"green_pressed": Color8(98, 164, 110),
		"green_disabled": Color8(94, 118, 98),
		"red_bg": Color8(228, 128, 116),
		"red_hover": Color8(244, 158, 146),
		"red_pressed": Color8(194, 96, 86),
		"red_disabled": Color8(132, 92, 88),
		"blue_bg": Color8(102, 168, 214),
		"blue_hover": Color8(136, 194, 234),
		"blue_pressed": Color8(78, 140, 184),
		"scroll_bg": Color8(58, 43, 34),
		"thumb_bg": Color8(168, 142, 118),
		"caption": Color8(255, 232, 189),
		"text": Color(1, 1, 1),
		"button_text": Color8(42, 30, 23),
		"tooltip_title_text": Color8(42, 30, 23),
		"disabled_text": Color8(184, 174, 162),
		"selection": Color8(242, 190, 84),
		"line_edit_bg": Color8(246, 238, 224),
		"line_edit_focus": Color8(255, 249, 238),
		"line_edit_text": Color8(38, 27, 20),
		"list_bg": Color8(84, 64, 50),
		"list_hover": Color8(242, 190, 84),
		"list_pressed": Color8(224, 158, 56),
		"list_text": Color8(255, 248, 238),
		"list_hover_text": Color8(38, 27, 20),
		"slider_bg": Color8(51, 37, 29),
		"slider_fill": Color8(242, 190, 84),
		"check_border": Color8(236, 218, 188),
		"check_fill": Color8(242, 190, 84),
	},
	"cell-shaded": {
		"name": "Cell Shaded Ink",
		"description": "Bold dark comic-ink outlines, hard offset ink shadows, vivid comic gold actions, and cel cyan selection.",
		"border_w": 2,
		"corner_r": 2,
		"btn_r": 2,
		"slot_r": 2,
		"shadow_size": 1,
		"shadow_offset": Vector2(3, 3),
		"shadow_color": Color(0.05, 0.05, 0.08, 0.92),
		"frame_bg": Color8(42, 46, 59),
		"frame_border": Color8(16, 17, 22),
		"frame_rim": Color(0.95, 0.96, 1.0, 0.16),
		"deep_bg": Color8(29, 32, 43),
		"deep_border": Color8(14, 15, 20),
		"shallow_bg": Color8(56, 61, 78),
		"shallow_border": Color8(16, 17, 22),
		"subheader_bg": Color8(36, 40, 52),
		"tooltip_bg": Color(28 / 255.0, 31 / 255.0, 42 / 255.0, 0.95),
		"tooltip_border": Color8(12, 13, 18),
		"tooltip_title_bg": Color(255 / 255.0, 205 / 255.0, 74 / 255.0, 0.98),
		"slot_bg": Color8(49, 54, 70),
		"slot_border": Color8(16, 17, 22),
		"slot_deep_bg": Color8(27, 30, 40),
		"hover_bg": Color8(255, 197, 61),
		"pressed_bg": Color8(235, 154, 34),
		"selected_bg": Color8(58, 198, 244),
		"button_bg": Color8(228, 232, 242),
		"button_border": Color8(16, 17, 22),
		"button_disabled_bg": Color8(118, 124, 138),
		"dark_button_bg": Color8(42, 46, 59),
		"green_bg": Color8(94, 212, 123),
		"green_hover": Color8(136, 234, 158),
		"green_pressed": Color8(64, 178, 92),
		"green_disabled": Color8(72, 108, 82),
		"red_bg": Color8(240, 88, 96),
		"red_hover": Color8(255, 132, 138),
		"red_pressed": Color8(198, 56, 64),
		"red_disabled": Color8(118, 66, 70),
		"blue_bg": Color8(58, 198, 244),
		"blue_hover": Color8(116, 220, 255),
		"blue_pressed": Color8(36, 160, 208),
		"scroll_bg": Color8(30, 34, 46),
		"thumb_bg": Color8(180, 188, 206),
		"caption": Color8(255, 214, 96),
		"text": Color(1, 1, 1),
		"button_text": Color8(16, 17, 22),
		"tooltip_title_text": Color8(16, 17, 22),
		"disabled_text": Color8(170, 176, 190),
		"selection": Color8(255, 197, 61),
		"line_edit_bg": Color8(238, 242, 250),
		"line_edit_focus": Color8(255, 255, 255),
		"line_edit_text": Color8(16, 17, 22),
		"list_bg": Color8(52, 57, 74),
		"list_hover": Color8(255, 197, 61),
		"list_pressed": Color8(235, 154, 34),
		"list_text": Color(1, 1, 1),
		"list_hover_text": Color8(16, 17, 22),
		"slider_bg": Color8(26, 29, 38),
		"slider_fill": Color8(255, 197, 61),
		"check_border": Color8(238, 242, 250),
		"check_fill": Color8(255, 197, 61),
	},
	"grim-industrial": {
		"name": "Grim Iron",
		"description": "Heavy soot-blackened cast iron frames, rusted copper bevels, oil-stained recessed trays, and smoldering furnace-amber highlights.",
		"border_w": 2,
		"corner_r": 2,
		"btn_r": 2,
		"slot_r": 1,
		"shadow_size": 6,
		"shadow_offset": Vector2(0, 3),
		"shadow_color": Color(0.02, 0.02, 0.02, 0.72),
		"frame_bg": Color8(42, 40, 38),
		"frame_border": Color8(18, 17, 16),
		"frame_rim": Color(0.72, 0.50, 0.34, 0.20),
		"deep_bg": Color8(26, 25, 24),
		"deep_border": Color8(13, 12, 12),
		"shallow_bg": Color8(54, 51, 48),
		"shallow_border": Color8(24, 22, 20),
		"subheader_bg": Color8(34, 32, 30),
		"tooltip_bg": Color(24 / 255.0, 22 / 255.0, 20 / 255.0, 0.96),
		"tooltip_border": Color8(86, 62, 44),
		"tooltip_title_bg": Color(208 / 255.0, 146 / 255.0, 82 / 255.0, 0.98),
		"slot_bg": Color8(36, 34, 32),
		"slot_border": Color8(68, 54, 44),
		"slot_deep_bg": Color8(22, 21, 20),
		"hover_bg": Color8(216, 130, 52),
		"pressed_bg": Color8(178, 92, 34),
		"selected_bg": Color8(186, 108, 46),
		"button_bg": Color8(186, 178, 166),
		"button_border": Color8(22, 20, 18),
		"button_disabled_bg": Color8(92, 88, 82),
		"dark_button_bg": Color8(44, 41, 38),
		"green_bg": Color8(98, 136, 100),
		"green_hover": Color8(122, 164, 124),
		"green_pressed": Color8(74, 108, 76),
		"green_disabled": Color8(64, 78, 66),
		"red_bg": Color8(182, 74, 58),
		"red_hover": Color8(210, 96, 78),
		"red_pressed": Color8(146, 52, 40),
		"red_disabled": Color8(96, 58, 54),
		"blue_bg": Color8(88, 118, 140),
		"blue_hover": Color8(112, 146, 170),
		"blue_pressed": Color8(66, 92, 112),
		"scroll_bg": Color8(24, 23, 22),
		"thumb_bg": Color8(112, 98, 86),
		"caption": Color8(228, 174, 114),
		"text": Color8(236, 232, 224),
		"button_text": Color8(20, 18, 16),
		"tooltip_title_text": Color8(20, 18, 16),
		"disabled_text": Color8(146, 140, 132),
		"selection": Color8(216, 130, 52),
		"line_edit_bg": Color8(210, 202, 190),
		"line_edit_focus": Color8(228, 220, 208),
		"line_edit_text": Color8(20, 18, 16),
		"list_bg": Color8(46, 43, 40),
		"list_hover": Color8(216, 130, 52),
		"list_pressed": Color8(178, 92, 34),
		"list_text": Color8(236, 232, 224),
		"list_hover_text": Color8(20, 18, 16),
		"slider_bg": Color8(22, 21, 20),
		"slider_fill": Color8(216, 130, 52),
		"check_border": Color8(186, 166, 142),
		"check_fill": Color8(216, 130, 52),
	},
	"midnight": {
		"name": "Midnight Slate",
		"description": "Sleek deep indigo-slate panels with cool steel hairline borders and crisp frost-blue highlights.",
		"border_w": 1,
		"corner_r": 4,
		"btn_r": 4,
		"slot_r": 3,
		"shadow_size": 5,
		"shadow_offset": Vector2(0, 2),
		"shadow_color": Color(0.02, 0.04, 0.08, 0.50),
		"frame_bg": Color8(30, 37, 52),
		"frame_border": Color8(68, 88, 122),
		"frame_rim": Color(0.65, 0.82, 1.0, 0.14),
		"deep_bg": Color8(20, 25, 36),
		"deep_border": Color8(48, 64, 92),
		"shallow_bg": Color8(42, 52, 72),
		"shallow_border": Color8(68, 88, 122),
		"subheader_bg": Color8(25, 31, 44),
		"tooltip_bg": Color(20 / 255.0, 25 / 255.0, 36 / 255.0, 0.94),
		"tooltip_border": Color8(78, 102, 142),
		"tooltip_title_bg": Color(172 / 255.0, 214 / 255.0, 255 / 255.0, 0.96),
		"slot_bg": Color8(36, 44, 62),
		"slot_border": Color8(56, 74, 104),
		"slot_deep_bg": Color8(22, 28, 40),
		"hover_bg": Color8(107, 184, 255),
		"pressed_bg": Color8(72, 148, 224),
		"selected_bg": Color8(78, 160, 232),
		"button_bg": Color8(204, 218, 238),
		"button_border": Color8(68, 88, 122),
		"button_disabled_bg": Color8(108, 120, 142),
		"dark_button_bg": Color8(34, 42, 60),
		"green_bg": Color8(82, 201, 138),
		"green_hover": Color8(116, 224, 168),
		"green_pressed": Color8(58, 166, 108),
		"green_disabled": Color8(68, 106, 88),
		"red_bg": Color8(232, 104, 104),
		"red_hover": Color8(248, 142, 142),
		"red_pressed": Color8(192, 72, 72),
		"red_disabled": Color8(116, 72, 76),
		"blue_bg": Color8(82, 162, 236),
		"blue_hover": Color8(122, 192, 255),
		"blue_pressed": Color8(58, 134, 204),
		"scroll_bg": Color8(22, 28, 40),
		"thumb_bg": Color8(112, 136, 174),
		"caption": Color8(178, 218, 255),
		"text": Color(1, 1, 1),
		"button_text": Color8(18, 24, 34),
		"tooltip_title_text": Color8(18, 24, 34),
		"disabled_text": Color8(152, 164, 184),
		"selection": Color8(107, 184, 255),
		"line_edit_bg": Color8(226, 234, 246),
		"line_edit_focus": Color8(244, 248, 255),
		"line_edit_text": Color8(18, 24, 34),
		"list_bg": Color8(38, 46, 64),
		"list_hover": Color8(107, 184, 255),
		"list_pressed": Color8(72, 148, 224),
		"list_text": Color(1, 1, 1),
		"list_hover_text": Color8(18, 24, 34),
		"slider_bg": Color8(22, 28, 40),
		"slider_fill": Color8(107, 184, 255),
		"check_border": Color8(172, 204, 242),
		"check_fill": Color8(107, 184, 255),
	},
}

static var _custom: Dictionary = {}  # id -> spec
static var _custom_order: Array[String] = []
static var _icon_cache := {}  # cache key -> ImageTexture


## Registers or updates a custom UI skin (callable by add-ons).
static func register(id: String, spec: Dictionary) -> void:
	var key := id.strip_edges().to_lower()
	if key in ["", "auto", "factorio"] or BUILTINS.has(key):
		return
	var merged: Dictionary = BUILTINS["cozy"].duplicate(true)
	for k: Variant in spec:
		merged[k] = spec[k]
	if not _custom.has(key):
		_custom_order.append(key)
	_custom[key] = merged
	_icon_cache.clear()


## Choices for Settings > Interface > UI skin dropdown: [[label, id], ...].
static func choices() -> Array:
	var out: Array = [
		["Factorio (Classic)", "factorio"],
		["Follow look (Auto)", "auto"],
	]
	for id: String in BUILTIN_ORDER:
		var spec: Dictionary = BUILTINS[id]
		out.append([str(spec["name"]), id])
	for id: String in _custom_order:
		var spec: Dictionary = _custom[id]
		out.append([str(spec.get("name", id)), id])
	return out


static func has_skin(id: String) -> bool:
	var key := id.strip_edges().to_lower()
	return key in ["auto", "factorio"] or BUILTINS.has(key) or _custom.has(key)


static func is_custom(skin_id: String) -> bool:
	var key := skin_id.strip_edges().to_lower()
	return BUILTINS.has(key) or _custom.has(key)


## Resolves effective skin ID from CLI `--ui-skin=`, setting value, and current look's `ui_skin`.
static func resolve(setting_value: String, look_id := "", look_skin := "") -> String:
	var cli := Switches.value("--ui-skin", "").strip_edges().to_lower()
	if cli != "" and cli != "auto" and has_skin(cli):
		return cli
	var picked := cli if cli == "auto" else setting_value.strip_edges().to_lower()
	if picked == "" or picked == "auto":
		var target := look_skin.strip_edges().to_lower()
		if target != "" and has_skin(target) and target != "auto":
			return target
		var lid := look_id.to_lower()
		if lid.contains("cozy"):
			return "cozy"
		if lid.contains("cell-shaded"):
			return "cell-shaded"
		if lid.contains("grim"):
			return "grim-industrial"
		return "factorio"
	return picked if has_skin(picked) else "factorio"


static func _spec(skin_id: String) -> Dictionary:
	var key := skin_id.strip_edges().to_lower()
	if BUILTINS.has(key):
		return BUILTINS[key]
	if _custom.has(key):
		return _custom[key]
	return BUILTINS["cozy"]


static func colors(skin_id: String) -> Dictionary:
	return _spec(skin_id)


static func style_layers(skin_id: String, style_name: String, scale: float) -> Array[StyleBox]:
	var s: Dictionary = _spec(skin_id)
	var bw := maxi(1, roundi(float(s.get("border_w", 2))))
	var cr := _px(int(s.get("corner_r", 4)), scale)
	var br := _px(int(s.get("btn_r", 4)), scale)
	var sr := _px(int(s.get("slot_r", 3)), scale)

	var frame_bg: Color = s["frame_bg"]
	var frame_bd: Color = s["frame_border"]
	var deep_bg: Color = s["deep_bg"]
	var deep_bd: Color = s["deep_border"]
	var shallow_bg: Color = s["shallow_bg"]
	var shallow_bd: Color = s["shallow_border"]
	var sub_bg: Color = s["subheader_bg"]
	var hover_bg: Color = s["hover_bg"]
	var pressed_bg: Color = s["pressed_bg"]
	var selected_bg: Color = s["selected_bg"]
	var slot_bg: Color = s["slot_bg"]
	var slot_bd: Color = s["slot_border"]
	var btn_bg: Color = s["button_bg"]
	var btn_bd: Color = s["button_border"]

	var out: Array[StyleBox] = []
	match style_name:
		"frame", "slot_window":
			out.append(_flat(frame_bg, frame_bd, bw, [cr, cr, cr, cr], s, true))
			out.append(_rim(s["frame_rim"], bw, [maxi(0, cr - 1), maxi(0, cr - 1), 0, 0]))
		"frame_left":
			out.append(_flat(frame_bg, frame_bd, bw, [cr, 0, 0, cr], s, true))
		"frame_right":
			out.append(_flat(frame_bg, frame_bd, bw, [0, cr, cr, 0], s, true))
		"frame_middle":
			out.append(_flat(frame_bg, frame_bd, bw, [0, 0, 0, 0]))
		"deep":
			out.append(_flat(deep_bg, deep_bd, bw, [sr, sr, sr, sr]))
		"shallow", "tab_pane":
			out.append(_flat(shallow_bg, shallow_bd, maxi(1, bw - 1), [sr, sr, sr, sr]))
		"subheader":
			out.append(_flat(sub_bg, deep_bd, 1, [sr, sr, 0, 0]))
		"tooltip":
			out.append(_flat(s["tooltip_bg"], s["tooltip_border"], bw, [cr, cr, cr, cr], s, true))
		"tooltip_title":
			out.append(_flat(s["tooltip_title_bg"], s["tooltip_border"], 1, [sr, sr, sr, sr]))
		"quickbar_inner":
			out.append(_flat(deep_bg, deep_bd, 1, [sr, sr, sr, sr]))
		"draggable":
			out.append(_flat(shallow_bg, frame_bd, 1, [sr, sr, sr, sr]))
		"temporary_station":
			out.append(_flat(s["blue_pressed"], deep_bd, 1, [sr, sr, sr, sr]))
		"fulfilled_condition":
			out.append(_flat(s["green_bg"], Color8(24, 72, 36), 1, [sr, sr, sr, sr]))
		"partially_fulfilled_condition":
			out.append(_flat(hover_bg, frame_bd, 1, [sr, sr, sr, sr]))
		"fulfilled_draggable":
			out.append(_flat(s["green_pressed"], Color8(24, 72, 36), 1, [sr, sr, sr, sr]))
		"fulfilled_delete":
			out.append(_flat(s["green_bg"], Color8(24, 72, 36), 1, [br, br, br, br]))
		"dark_button", "frame_action", "side_button":
			out.append(_flat(s["dark_button_bg"], frame_bd, bw, [br, br, br, br], s, false))
		"dark_button_hover", "frame_action_hover", "side_button_hover":
			out.append(_flat(hover_bg, frame_bd, bw, [br, br, br, br], s, false))
		"dark_button_pressed", "frame_action_pressed", "side_button_pressed":
			out.append(_flat(pressed_bg, frame_bd, bw, [br, br, br, br], s, false))
		"button", "back":
			out.append(_flat(btn_bg, btn_bd, bw, [br, br, br, br], s, false))
			out.append(_rim(Color(1, 1, 1, 0.22), bw, [maxi(0, br - 1), maxi(0, br - 1), 0, 0]))
		"button_hover", "back_hover", "page_button_hover", "tab_hover":
			out.append(_flat(hover_bg, btn_bd, bw, [br, br, br, br], s, false))
		"button_pressed", "back_pressed", "button_selected", "page_button_pressed":
			out.append(_flat(pressed_bg, btn_bd, bw, [br, br, br, br], s, false))
		"button_disabled", "back_disabled":
			out.append(_flat(s["button_disabled_bg"], btn_bd, 1, [br, br, br, br]))
		"green_button", "confirm":
			out.append(_flat(s["green_bg"], Color8(24, 66, 36), bw, [br, br, br, br], s, false))
		"green_button_hover", "confirm_hover":
			out.append(_flat(s["green_hover"], Color8(24, 66, 36), bw, [br, br, br, br], s, false))
		"green_button_pressed", "confirm_pressed":
			out.append(_flat(s["green_pressed"], Color8(24, 66, 36), bw, [br, br, br, br], s, false))
		"green_button_disabled", "confirm_disabled":
			out.append(_flat(s["green_disabled"], Color8(36, 56, 40), 1, [br, br, br, br]))
		"red_button", "red_back":
			out.append(_flat(s["red_bg"], Color8(72, 22, 22), bw, [br, br, br, br], s, false))
		"red_button_hover", "red_back_hover":
			out.append(_flat(s["red_hover"], Color8(72, 22, 22), bw, [br, br, br, br], s, false))
		"red_button_pressed", "red_back_pressed":
			out.append(_flat(s["red_pressed"], Color8(72, 22, 22), bw, [br, br, br, br], s, false))
		"red_button_disabled", "red_back_disabled":
			out.append(_flat(s["red_disabled"], Color8(64, 34, 34), 1, [br, br, br, br]))
		"slot", "slot_button":
			out.append(_flat(slot_bg, slot_bd, bw, [sr, sr, sr, sr]))
		"slot_hover", "slot_button_hover", "queue_slot_hover":
			out.append(_flat(hover_bg, frame_bd, bw, [sr, sr, sr, sr]))
		"slot_pressed", "slot_button_pressed", "queue_slot_pressed":
			out.append(_flat(pressed_bg, frame_bd, bw, [sr, sr, sr, sr]))
		"slot_selected":
			out.append(_flat(selected_bg, frame_bd, bw, [sr, sr, sr, sr]))
		"red_slot_button":
			out.append(_flat(Color8(138, 52, 52), Color8(56, 18, 18), bw, [sr, sr, sr, sr]))
		"red_slot_button_hover":
			out.append(_flat(s["red_hover"], Color8(56, 18, 18), bw, [sr, sr, sr, sr]))
		"red_slot_button_pressed":
			out.append(_flat(s["red_pressed"], Color8(56, 18, 18), bw, [sr, sr, sr, sr]))
		"green_slot":
			out.append(_flat(s["green_bg"], Color8(24, 64, 34), bw, [sr, sr, sr, sr]))
		"green_slot_hover":
			out.append(_flat(s["green_hover"], Color8(24, 64, 34), bw, [sr, sr, sr, sr]))
		"green_slot_pressed":
			out.append(_flat(s["green_pressed"], Color8(24, 64, 34), bw, [sr, sr, sr, sr]))
		"yellow_slot":
			out.append(_flat(Color8(154, 122, 48), frame_bd, bw, [sr, sr, sr, sr]))
		"yellow_slot_hover":
			out.append(_flat(hover_bg, frame_bd, bw, [sr, sr, sr, sr]))
		"yellow_slot_pressed":
			out.append(_flat(pressed_bg, frame_bd, bw, [sr, sr, sr, sr]))
		"red_slot":
			out.append(_flat(Color8(132, 46, 46), Color8(48, 16, 16), bw, [sr, sr, sr, sr]))
		"red_slot_hover":
			out.append(_flat(s["red_hover"], Color8(48, 16, 16), bw, [sr, sr, sr, sr]))
		"red_slot_pressed":
			out.append(_flat(s["red_pressed"], Color8(48, 16, 16), bw, [sr, sr, sr, sr]))
		"tab":
			out.append(_flat(shallow_bg.darkened(0.22), frame_bd, bw, [br, br, 0, 0]))
		"tab_pressed", "tab_selected":
			out.append(_flat(shallow_bg, frame_bd, bw, [br, br, 0, 0]))
		"page_button":
			out.append(_flat(btn_bg, btn_bd, bw, [br, br, br, br]))
		"page_button_disabled":
			out.append(_flat(s["button_disabled_bg"], btn_bd, 1, [br, br, br, br]))
		"blue_page_button":
			out.append(_flat(s["blue_bg"], frame_bd, bw, [br, br, br, br]))
		"blue_page_button_hover":
			out.append(_flat(s["blue_hover"], frame_bd, bw, [br, br, br, br]))
		"blue_page_button_pressed":
			out.append(_flat(s["blue_pressed"], frame_bd, bw, [br, br, br, br]))
		"red_page_button":
			out.append(_flat(s["red_bg"], Color8(72, 22, 22), bw, [br, br, br, br]))
		"red_page_button_hover":
			out.append(_flat(s["red_hover"], Color8(72, 22, 22), bw, [br, br, br, br]))
		"red_page_button_pressed":
			out.append(_flat(s["red_pressed"], Color8(72, 22, 22), bw, [br, br, br, br]))
		"green_page_button":
			out.append(_flat(s["green_bg"], Color8(24, 66, 36), bw, [br, br, br, br]))
		"green_page_button_hover":
			out.append(_flat(s["green_hover"], Color8(24, 66, 36), bw, [br, br, br, br]))
		"green_page_button_pressed":
			out.append(_flat(s["green_pressed"], Color8(24, 66, 36), bw, [br, br, br, br]))
		"progress_bg":
			out.append(_flat(deep_bg, deep_bd, 1, [sr, sr, sr, sr]))
		"progress_bar":
			out.append(_flat(s["green_bg"], deep_bd, 0, [sr, sr, sr, sr]))
		"scroll_bg":
			out.append(_flat(s["scroll_bg"], deep_bd, 1, [sr, sr, sr, sr]))
		"thumb":
			out.append(_flat(s["thumb_bg"], frame_bd, 1, [sr, sr, sr, sr]))
		"thumb_hover":
			out.append(_flat(hover_bg, frame_bd, 1, [sr, sr, sr, sr]))
		"thumb_pressed":
			out.append(_flat(pressed_bg, frame_bd, 1, [sr, sr, sr, sr]))
		"deep_slot_bg":
			out.append(_flat(s["slot_deep_bg"], deep_bd, 1, [sr, sr, sr, sr]))
		"queue_slot":
			out.append(_flat(shallow_bg, frame_bd, 1, [sr, sr, sr, sr]))
		"tech_available":
			out.append(_flat(Color8(162, 134, 64), frame_bd, bw, [br, br, br, br]))
		"tech_available_hover":
			out.append(_flat(Color8(212, 178, 86), frame_bd, bw, [br, br, br, br]))
		"tech_available_selected":
			out.append(_flat(hover_bg, frame_bd, bw, [br, br, br, br]))
		"tech_researched":
			out.append(_flat(Color8(74, 146, 86), Color8(24, 64, 34), bw, [br, br, br, br]))
		"tech_researched_hover":
			out.append(_flat(Color8(102, 182, 114), Color8(24, 64, 34), bw, [br, br, br, br]))
		"tech_researched_selected":
			out.append(_flat(s["green_hover"], Color8(24, 64, 34), bw, [br, br, br, br]))
		"tech_unavailable":
			out.append(_flat(Color8(138, 62, 64), Color8(56, 18, 20), bw, [br, br, br, br]))
		"tech_unavailable_hover":
			out.append(_flat(Color8(176, 86, 88), Color8(56, 18, 20), bw, [br, br, br, br]))
		"tech_unavailable_selected":
			out.append(_flat(s["red_hover"], Color8(56, 18, 20), bw, [br, br, br, br]))
		"tech_conditional":
			out.append(_flat(Color8(168, 108, 44), frame_bd, bw, [br, br, br, br]))
		"tech_conditional_hover":
			out.append(_flat(Color8(214, 148, 68), frame_bd, bw, [br, br, br, br]))
		"tech_conditional_selected":
			out.append(_flat(pressed_bg, frame_bd, bw, [br, br, br, br]))
		"tech_band_available":
			out.append(_flat(Color8(92, 78, 44), frame_bd, 0, [0, 0, sr, sr]))
		"tech_band_researched":
			out.append(_flat(Color8(46, 88, 54), frame_bd, 0, [0, 0, sr, sr]))
		"tech_band_unavailable":
			out.append(_flat(Color8(86, 44, 46), frame_bd, 0, [0, 0, sr, sr]))
		"tech_band_conditional":
			out.append(_flat(Color8(98, 66, 30), frame_bd, 0, [0, 0, sr, sr]))
		"research_inactive":
			out.append(_flat(deep_bg, deep_bd, 1, [sr, sr, sr, sr]))
		"research_active":
			out.append(_flat(shallow_bg, frame_bd, 1, [sr, sr, sr, sr]))
		_:
			out.append(_flat(frame_bg, frame_bd, bw, [sr, sr, sr, sr]))
	return out


static func bar_layers(skin_id: String, color: Color, scale: float) -> Array[StyleBox]:
	var s: Dictionary = _spec(skin_id)
	var sr := _px(int(s.get("slot_r", 3)), scale)
	var out: Array[StyleBox] = []
	out.append(_flat(color, Color(0, 0, 0, 0), 0, [sr, sr, sr, sr]))
	return out


## StyleBox for MenuKit widgets (`line_edit`, `line_edit_focus`, `line_edit_readonly`, `list_normal`,
## `list_hover`, `list_pressed`, `slider_track`, `slider_fill`).
static func menu_box(skin_id: String, role: String, scale: float, pad_x: int, pad_y: int, height := 0) -> StyleBox:
	var s: Dictionary = _spec(skin_id)
	var bw := maxi(1, roundi(float(s.get("border_w", 2))))
	var br := _px(int(s.get("btn_r", 4)), scale)
	var sr := _px(int(s.get("slot_r", 3)), scale)
	var frame_bd: Color = s["frame_border"]
	var box: StyleBoxFlat
	match role:
		"line_edit":
			box = _flat(s["line_edit_bg"], frame_bd, bw, [sr, sr, sr, sr])
		"line_edit_focus":
			box = _flat(s["line_edit_focus"], s["hover_bg"], bw, [sr, sr, sr, sr])
		"line_edit_readonly":
			box = _flat(s["button_disabled_bg"], frame_bd, 1, [sr, sr, sr, sr])
		"list_normal":
			box = _flat(s["list_bg"], frame_bd, 1, [br, br, br, br])
		"list_hover":
			box = _flat(s["list_hover"], frame_bd, bw, [br, br, br, br])
		"list_pressed":
			box = _flat(s["list_pressed"], frame_bd, bw, [br, br, br, br])
		"slider_track":
			box = _flat(s["slider_bg"], frame_bd, 1, [sr, sr, sr, sr])
		"slider_fill":
			box = _flat(s["slider_fill"], Color(0, 0, 0, 0), 0, [sr, sr, sr, sr])
		_:
			box = _flat(s["frame_bg"], frame_bd, 1, [sr, sr, sr, sr])
	box.content_margin_left = _px(pad_x, scale)
	box.content_margin_right = _px(pad_x, scale)
	box.content_margin_top = float(height) * 0.5 if height > 0 else float(_px(pad_y, scale))
	box.content_margin_bottom = float(height) * 0.5 if height > 0 else float(_px(pad_y, scale))
	return box


static func checkbox_icon(skin_id: String, checked: bool, disabled: bool, scale: float) -> Texture2D:
	var key := "cb:%s:%s:%s:%s" % [skin_id, checked, disabled, snappedf(scale, 0.05)]
	if _icon_cache.has(key):
		return _icon_cache[key]
	var s: Dictionary = _spec(skin_id)
	var size := maxi(14, _px(16, scale))
	var img := Image.create(size, size, false, Image.FORMAT_RGBA8)
	var fill: Color = s["deep_bg"] if not checked else (s["button_disabled_bg"] if disabled else s["check_fill"])
	var border: Color = s["frame_border"] if disabled else s["check_border"]
	var r := 2 if skin_id == "cell-shaded" else maxi(2, size / 5)
	_draw_rounded_rect(img, size, size, r, 2, fill, border)
	if checked:
		var tick: Color = s["disabled_text"] if disabled else s["button_text"]
		_draw_checkmark(img, size, tick)
	var tex := ImageTexture.create_from_image(img)
	_icon_cache[key] = tex
	return tex


static func slider_grabber_icon(skin_id: String, state: String, scale: float) -> Texture2D:
	var key := "sg:%s:%s:%s" % [skin_id, state, snappedf(scale, 0.05)]
	if _icon_cache.has(key):
		return _icon_cache[key]
	var s: Dictionary = _spec(skin_id)
	var w := maxi(12, _px(14, scale))
	var h := maxi(14, _px(18, scale))
	var img := Image.create(w, h, false, Image.FORMAT_RGBA8)
	var fill: Color = s["button_bg"]
	if state == "hover":
		fill = s["hover_bg"]
	elif state == "disabled":
		fill = s["button_disabled_bg"]
	var border: Color = s["frame_border"]
	var r := 2 if skin_id == "cell-shaded" else maxi(2, mini(w, h) / 3)
	_draw_rounded_rect(img, w, h, r, 2, fill, border)
	var tex := ImageTexture.create_from_image(img)
	_icon_cache[key] = tex
	return tex


static func _flat(bg: Color, border: Color, bw: int, radii: Array, spec: Dictionary = {}, shadow := false) -> StyleBoxFlat:
	var box := StyleBoxFlat.new()
	box.bg_color = bg
	box.border_color = border
	box.set_border_width_all(bw)
	box.corner_radius_top_left = int(radii[0])
	box.corner_radius_top_right = int(radii[1])
	box.corner_radius_bottom_right = int(radii[2])
	box.corner_radius_bottom_left = int(radii[3])
	if shadow and not spec.is_empty():
		box.shadow_color = spec["shadow_color"]
		box.shadow_size = int(spec["shadow_size"])
		box.shadow_offset = spec["shadow_offset"]
	return box


static func _rim(color: Color, bw: int, radii: Array) -> StyleBoxFlat:
	var box := StyleBoxFlat.new()
	box.bg_color = Color(0, 0, 0, 0)
	box.border_color = color
	box.border_width_top = bw
	box.border_width_left = 0
	box.border_width_right = 0
	box.border_width_bottom = 0
	box.corner_radius_top_left = int(radii[0])
	box.corner_radius_top_right = int(radii[1])
	box.corner_radius_bottom_right = int(radii[2])
	box.corner_radius_bottom_left = int(radii[3])
	box.expand_margin_left = -bw
	box.expand_margin_right = -bw
	box.expand_margin_top = -bw
	box.expand_margin_bottom = -bw
	return box


static func _px(v: int, scale: float) -> int:
	return roundi(float(v) * scale)


static func _draw_rounded_rect(img: Image, w: int, h: int, r: int, bw: int, fill: Color, border: Color) -> void:
	for y in h:
		for x in w:
			var dx := maxf(0.0, maxf(float(r - x), float(x - (w - 1 - r))))
			var dy := maxf(0.0, maxf(float(r - y), float(y - (h - 1 - r))))
			var dist := sqrt(dx * dx + dy * dy)
			if dist > float(r) + 0.5:
				continue
			var inside_border := x >= bw and x < w - bw and y >= bw and y < h - bw and dist <= maxf(0.0, float(r - bw)) + 0.25
			img.set_pixel(x, y, fill if inside_border else border)


static func _draw_checkmark(img: Image, size: int, color: Color) -> void:
	var ax := float(size) * 0.24
	var ay := float(size) * 0.54
	var bx := float(size) * 0.44
	var by := float(size) * 0.74
	var cx := float(size) * 0.77
	var cy := float(size) * 0.30
	var thick := maxf(1.3, float(size) * 0.12)
	for y in size:
		for x in size:
			var d := minf(_seg_dist(Vector2(x, y), Vector2(ax, ay), Vector2(bx, by)),
				_seg_dist(Vector2(x, y), Vector2(bx, by), Vector2(cx, cy)))
			if d <= thick:
				img.set_pixel(x, y, color)


static func _seg_dist(p: Vector2, a: Vector2, b: Vector2) -> float:
	var ab := b - a
	var denom := ab.length_squared()
	if denom < 1e-5:
		return p.distance_to(a)
	var t := clampf((p - a).dot(ab) / denom, 0.0, 1.0)
	return p.distance_to(a + ab * t)
