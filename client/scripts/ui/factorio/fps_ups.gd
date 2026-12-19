extends Label
## Factorio's "show-fps" text, top right: "FPS/UPS = 59.9/60.0" in white, Factorio's default font
## (Titillium regular, 14) with a dark shadow, its right edge just left of the research box / side
## menu (factorio_ui.gd places it beside side_menu.gd). Settings > Interface > 3D client > Show
## FPS/UPS (`interface/show_fps_ups`, off by default).
##
## FPS: frames drawn by this client. UPS: the game's ticks as they reach this client (the bridge's
## newest tick), the same measure as the UPS governor's (ups_governor.gd). Both averaged over about a
## second, as Factorio does, and the text set once a second. Off: hidden and not processed at all.

const Kit := preload("res://scripts/ui/factorio/kit.gd")

## How often the text is set (and the window both figures are averaged over), in milliseconds.
const PERIOD_MSEC := 1000
## Gap between the text's right edge and the corner GUI on its right, in GUI pixels.
const GAP := 8
## Width of the box the text is right-aligned in (room for "FPS/UPS = 1000.0/1000.0").
const WIDTH := 220

## -> int: the game's newest tick (Bridge.newest_tick by default; tests set their own).
var tick_source := Callable()

var _since_msec := 0
var _since_frames := 0
var _since_tick := -1


func _init() -> void:
	name = "FpsUps"
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	add_theme_font_override("font", Kit.font("regular"))  # font "default": from "default", 14
	add_theme_font_size_override("font_size", Kit.px(14))
	add_theme_color_override("font_color", Color(1, 1, 1))
	add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.9))
	add_theme_constant_override("shadow_offset_x", maxi(1, Kit.px(1)))
	add_theme_constant_override("shadow_offset_y", maxi(1, Kit.px(1)))
	custom_minimum_size = Vector2(Kit.px(WIDTH), 0)
	visible = false
	set_process(false)


## Shows or hides it; off costs nothing (no processing).
func set_enabled(on: bool) -> void:
	if on == visible and on == is_processing():
		return
	visible = on
	set_process(on)
	if on:
		_restart(Time.get_ticks_msec())
		text = format(0.0, 0.0)


## Puts its right edge `right_x` (screen pixels) minus the gap, at `top_y`.
func place(right_x: float, top_y: float) -> void:
	reset_size()
	position = Vector2(right_x - Kit.px(GAP) - size.x, top_y)


func _process(_delta: float) -> void:
	sample(Time.get_ticks_msec(), Engine.get_frames_drawn(), _tick())


## One look at the clock: once PERIOD_MSEC has passed, sets the text from the frames and ticks since
## the last time. Separate from _process so the UI test can drive it.
func sample(now_msec: int, frames: int, tick: int) -> void:
	var dt := now_msec - _since_msec
	if dt < PERIOD_MSEC:
		return
	var secs := dt / 1000.0
	var fps := (frames - _since_frames) / secs
	var ups := maxf(0.0, (tick - _since_tick) / secs) if _since_tick >= 0 and tick >= 0 else 0.0
	text = format(fps, ups)
	_since_msec = now_msec
	_since_frames = frames
	_since_tick = tick


## Factorio's text: "FPS/UPS = 23.6/23.6".
static func format(fps: float, ups: float) -> String:
	return "FPS/UPS = %.1f/%.1f" % [fps, ups]


func _restart(now_msec: int) -> void:
	_since_msec = now_msec
	_since_frames = Engine.get_frames_drawn()
	_since_tick = _tick()


func _tick() -> int:
	if tick_source.is_valid():
		return int(tick_source.call())
	var b := get_node_or_null("/root/Bridge")
	return int(b.get("newest_tick")) if b != null else -1
