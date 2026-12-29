extends VBoxContainer
## The planet the character is on (Space Age), under the character's inventory: its icon and name
## and its surface properties as Factoriopedia lists them (gravity, pressure, magnetic field,
## solar power, day length), from the mod's `planet` (ui_model.planet). On a platform it says
## "Space". Hidden until the mod has sent a planet.

const Kit := preload("res://scripts/ui/factorio/kit.gd")
const GuiAssets := preload("res://scripts/ui/factorio/gui_assets.gd")
const LocaleNames := preload("res://scripts/world/locale_names.gd")
const Info := preload("res://scripts/ui/factorio/info_text.gd")
const SpacePanels := preload("res://scripts/ui/factorio/space_panels.gd")
const SurfaceConditions := preload("res://scripts/ui/factorio/surface_conditions.gd")

## [property, label] in Factoriopedia's order; the values are written as its planet pages write them (Info.property_value).
const PROPERTIES := [["gravity", "Gravity"], ["pressure", "Pressure"], ["magnetic-field", "Magnetic field"],
	["solar-power", "Solar power"]]

var model
## The part of the window this panel is under: it is no wider than that, its properties on more rows instead.
var beside: Control

var _title: Label
var _icon: TextureRect
var _rows: GridContainer


func _ready() -> void:
	add_theme_constant_override("separation", Kit.px(2))
	var head := HBoxContainer.new()
	head.add_theme_constant_override("separation", Kit.px(6))
	_icon = TextureRect.new()
	_icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_icon.custom_minimum_size = Kit.pxv(24, 24)
	_icon.texture_filter = Kit.ICON_FILTER
	head.add_child(_icon)
	_title = Kit.label("", "FHeading")
	_title.clip_text = true
	_title.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	head.add_child(_title)
	add_child(head)
	var frame := Kit.panel("FShallowFrame")
	var m := MarginContainer.new()
	for side in ["left", "top", "right", "bottom"]:
		m.add_theme_constant_override("margin_" + side, Kit.px(8 if side == "left" or side == "right" else 4))
	frame.add_child(m)
	_rows = GridContainer.new()
	_rows.add_theme_constant_override("h_separation", Kit.px(10))
	m.add_child(_rows)
	add_child(frame)
	visible = false
	model.planet_changed.connect(_refresh)
	_refresh()


func _refresh() -> void:
	var p: Dictionary = model.planet
	visible = not p.is_empty()
	if not visible:
		return
	var name := str(p.get("name", ""))
	_title.text = "Space" if name == "space" else LocaleNames.space_location(name)
	_icon.texture = SpacePanels.planet_icon(name) if name != "space" else GuiAssets.data_sprite("space-age/graphics/icons/space-platform-hub.png")
	for c in _rows.get_children():
		_rows.remove_child(c)
		c.queue_free()
	var props: Dictionary = p.get("props") if p.get("props") is Dictionary else {}
	for prop in PROPERTIES:
		if props.has(prop[0]):
			_add(LocaleNames.words("surface-property-name." + str(prop[0]), str(prop[1])), Info.property_value(str(prop[0]), float(props[prop[0]])))
	var day := int(p.get("day", 0))
	var day_word: String = LocaleNames.words("gui-selector.day-length", "Day length")
	if bool(p.get("always_day", false)):
		_add(day_word, "Always day")
	elif day > 0:
		_add(day_word, Info.property_value("day-night-cycle", day))
	_fit()


## Three properties a row, as far as they fit; else two or one, and with one the names wrap.
func _fit() -> void:
	var room := beside.get_combined_minimum_size().x if beside != null else INF
	for pairs: int in [3, 2, 1]:
		_rows.columns = pairs * 2
		if get_combined_minimum_size().x <= room:
			return
	for i in range(0, _rows.get_child_count(), 2):
		var l := _rows.get_child(i) as Label
		l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		l.size_flags_horizontal = Control.SIZE_EXPAND_FILL


func _add(label: String, value: String) -> void:
	var l := Kit.label(label)
	l.add_theme_color_override("font_color", Kit.DISABLED_TEXT)
	_rows.add_child(l)
	_rows.add_child(Kit.label(value))
