extends PanelContainer
## The orange bar that fills as the wheel goes on past a view's last zoom level, before the view
## switches: on the map, zooming in past its closest zoom into the 3D view (map_view.gd); in the 3D
## view, zooming out past its farthest zoom to the map (factorio_ui.gd, --zoom-out-map). One scroll
## fills 1 / SCROLLS of it; left alone for HOLD_SEC it drains at DECAY_PER_SEC.
## Placed at the top middle of its parent, under the top bar.

const Kit := preload("res://scripts/ui/factorio/kit.gd")

const SCROLLS := 5
## The scrolls this bar takes (each bar's own: the map's zoom-out and first person's take twice the map's zoom-in).
var scrolls := SCROLLS
const HOLD_SEC := 0.75
const DECAY_PER_SEC := 1.5

var charge := 0.0
var idle := 0.0
var bar: ProgressBar = null
var label: Label = null


## Builds the frame, `text` over the bar. Call once, after Kit's scale is known (from _ready).
func build(text: String, panel_name: String, bar_name: String) -> void:
	name = panel_name
	theme_type_variation = "FFrame"
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	visible = false
	anchor_left = 0.5
	anchor_right = 0.5
	grow_horizontal = Control.GROW_DIRECTION_BOTH
	offset_top = Kit.px(52)
	var box := VBoxContainer.new()
	box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	box.add_theme_constant_override("separation", Kit.px(4))
	var lbl := Kit.label(text, "FSmallLabel")
	lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	box.add_child(lbl)
	label = lbl
	bar = Kit.progress_bar(Kit.BAR_ORANGE)
	bar.name = bar_name
	bar.custom_minimum_size = Vector2(Kit.px(160), Kit.px(10))
	bar.max_value = 100.0
	bar.value = 0.0
	box.add_child(bar)
	add_child(box)


## One more scroll past the last zoom level: true when the bar is full (it is then emptied).
func add_scroll() -> bool:
	charge = minf(1.0, charge + 1.0 / float(maxi(scrolls, 1)))
	idle = 0.0
	if charge >= 1.0 - 0.001:
		reset()
		return true
	_sync()
	return false


func reset() -> void:
	charge = 0.0
	idle = 0.0
	if bar != null:
		bar.value = 0.0
	visible = false


func _sync() -> void:
	if bar != null:
		bar.value = charge * 100.0
	visible = charge > 0.0
	reset_size()


func _process(delta: float) -> void:
	if charge <= 0.0:
		return
	idle += delta
	if idle > HOLD_SEC:
		charge = maxf(0.0, charge - delta * DECAY_PER_SEC)
		if charge <= 0.0:
			reset()
		else:
			_sync()
