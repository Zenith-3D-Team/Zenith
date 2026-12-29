extends RefCounted
## Keeps the menu's backdrop smooth on a card too weak for it (menu_background.gd): once all its models are ready it looks
## at the card's own time for a frame, a second at a time, and while frames come late because of the card it takes the next
## of STEPS: a smaller 3D picture first (the menus themselves stay sharp), then smaller and nearer shadows. Only downwards,
## until a graphics setting changes; the step holds for later visits to the menu. A game is never touched.
## `--menu-backdrop-pace=off`: never.

const Settings := preload("res://scripts/menu/settings.gd")
const RenderStats := preload("res://scripts/debug/render_stats.gd")

## [the 3D picture's share of the size Settings asks for (each way), whether the shadows are small]
const STEPS: Array[Array] = [[1.0, false], [0.8, false], [0.65, false], [0.65, true], [0.5, true]]
const WANTED := 1.0 / 60.0  # seconds a frame (longer with a lower frame limit or a slower screen)
const CARD_SHARE := 0.9     # of it the card may take
const LATE := 1.04          # a second's frames are late when they took this many times as long as wanted
const FIRST := 3.0          # seconds left out at the start and after a step
const AFTER := 1.0
const READY_BY := 40.0      # looked at from then on whether or not every model is ready
const LOOK := 1.0
const TWICE := 2            # seconds in a row that must be bad

static var enabled := Settings.arg_value("--menu-backdrop-pace=") != "off"
static var step := 0

var _age := 0.0
var _wait := FIRST
var _time := 0.0
var _frames := 0
var _card := 0.0
var _card_frames := 0
var _bad := 0


func start_over() -> void:
	step = 0
	_age = 0.0
	_wait = FIRST
	_bad = 0
	_forget()


func _forget() -> void:
	_time = 0.0
	_frames = 0
	_card = 0.0
	_card_frames = 0


## The longest a frame may take: a 60th, or what the frame limit or the screen makes of it.
static func wanted_now(window: Window) -> float:
	var out := WANTED
	if Engine.max_fps > 0:
		out = maxf(out, 1.0 / Engine.max_fps)
	if DisplayServer.window_get_vsync_mode() != DisplayServer.VSYNC_DISABLED:
		var rate := DisplayServer.screen_get_refresh_rate(window.current_screen)
		if rate > 1.0:
			out = maxf(out, 1.0 / rate)
	return out


## Each frame; true: `step` has changed. `card_ms` 0: not known (yet), nothing is judged by it.
func frame(delta: float, card_ms: float, wanted: float, ready: bool) -> bool:
	if step >= STEPS.size() - 1:
		return false
	_age += delta
	if not ready and _age < READY_BY:
		_wait = maxf(_wait, AFTER)
		_forget()
		return false
	if _wait > 0.0:
		_wait -= delta
		return false
	_time += delta
	_frames += 1
	if card_ms > 0.0:
		_card += card_ms
		_card_frames += 1
	if _time < LOOK or _frames < 10:
		return false
	var late := _time / _frames > wanted * LATE
	var card := _card_frames > 0 and _card / _card_frames > wanted * CARD_SHARE * 1000.0
	_bad = _bad + 1 if late and card else 0
	_forget()
	if _bad < TWICE:
		return false
	_bad = 0
	_wait = AFTER
	step += 1
	return true
