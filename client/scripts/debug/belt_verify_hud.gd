extends CanvasLayer
## The belt verification readout (--belt-verify-hud, or the debug menu's Simulation tab > Belt verification; dev tools
## only): a corner panel listing belt_verify_stats.gd's counters, with "belt corrections /s" on top. Made by
## belt_items.gd when switched on and freed when off, so with it off there is no node and no work. Four updates a second.

const Stats := preload("res://scripts/world/belt_verify_stats.gd")

const EVERY := 0.25

var _label: Label
var _acc := 0.0


func _ready() -> void:
	layer = 90
	_label = Label.new()
	_label.name = "BeltVerifyText"
	_label.position = Vector2(12, 120)
	_label.add_theme_font_size_override("font_size", 13)
	_label.add_theme_color_override("font_color", Color(0.95, 0.95, 0.85))
	_label.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.9))
	_label.add_theme_constant_override("shadow_offset_x", 1)
	_label.add_theme_constant_override("shadow_offset_y", 1)
	_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_label)
	refresh()


func _process(delta: float) -> void:
	_acc += delta
	if _acc >= EVERY:
		_acc = 0.0
		refresh()


func refresh() -> void:
	if _label == null:
		return
	var br := get_node_or_null("/root/Bridge")
	if br != null:
		var st: Variant = br.get("stats")
		if st is Dictionary:
			Stats.set_total("net.kb", float((st as Dictionary).get("bytes", 0)) / 1024.0)
	_label.text = Stats.format(Stats.snapshot(Time.get_ticks_msec()))
