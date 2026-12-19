extends RefCounted
## A bar the bridge reports now and then (a machine's craft, a drill's mining, the burning fuel
## left), drawn on every frame between its reports (owner's I26: the bars stepped along with each
## update). A crafter's report says how fast it goes (`ps`), so its bar runs on from where the craft
## stood at the game's measured tick rate and is checked against the bridge once a craft, not pulled
## to every report; a bar without a rate (fuel, mining) learns it from the reports and eases to them.
## machine_screen.gd and entity_info.gd keep one per bar and call advance() every frame (only while
## their window is open: a closed window costs nothing). `--smooth-bars=old` keeps the machine
## window's bonus, research and lab pack bars as before (set on each rebuild); see machine_screen.gd.

const UiCore := preload("res://scripts/ui/factorio/ui_core_native.gd")

## Further than this from what is drawn, a report is another state (a new recipe, refuelled): jump.
const SNAP := 0.25
## How fast a correction is taken up (per second).
const EASE := 8.0

## The drawn value, 0..1; -1 before the first report.
var value := -1.0
## Crafting and mining come round from 1 to 0 at each cycle; fuel drops and is refilled.
var wraps := false
## With no report for this long the game is paused or gone, and the bar waits.
var wait_ms := 1500
## A bar that only fills (a lab's research): its rate is learnt from rising reports, it stops at 1.
var rises := false
## Tests: the clock (ms) and the game tick every bar uses instead of the engine's and the bridge's
## (-1: theirs).
static var clock_ms := -1
static var tick_now := -1

var _state := PackedFloat64Array([-1.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, -1.0, 0.0, 0.0, 0.0, 60.0])


func _init(cycle := false, wait := 1500, fills := false) -> void:
	wraps = cycle
	wait_ms = wait
	rises = fills


## Resets the bar back to its un-reported initial state for reuse without allocating a new object.
func reset() -> void:
	_state = PackedFloat64Array([-1.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, -1.0, 0.0, 0.0, 0.0, 60.0])
	value = -1.0


func _now() -> int:
	return clock_ms if clock_ms >= 0 else Time.get_ticks_msec()


func _tick() -> int:
	return tick_now if tick_now >= 0 else int(Bridge.server_tick)


## A report: `v` 0..1, `per_second` how much one second of game time at 60 UPS makes (below 0: not
## known, learnt from the reports), `running` false while the machine stands (no power, no
## ingredients, output full): the bar then shows what the bridge says and waits.
func report(v: float, per_second := -1.0, running := true) -> void:
	_state = UiCore.get_instance().smooth_bar_report(_state, v, per_second, running, _now(), _tick(), wraps, wait_ms, rises)
	value = _state[0]


## Moves the bar on by `delta` seconds and returns what to draw (-1 before the first report).
func advance(delta: float) -> float:
	_state = UiCore.get_instance().smooth_bar_advance(_state, delta, _now(), wraps, wait_ms)
	value = _state[0]
	return value
