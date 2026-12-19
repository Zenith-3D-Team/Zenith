extends RefCounted
## The game's tick as the client draws moving things: it runs on between messages at the rate the
## game's ticks actually arrive, not a fixed 60 a second. A busy save runs the server below 60 UPS
## (and /c game.speed changes it either way); at a fixed 60 the drawn clock ran ahead of the
## messages, waited at its limit for the next one and lurched on, so robots and biters stopped and
## jumped. The rate is measured over half a second of arrivals, so a message's own jitter (frames,
## the UDP thread) doesn't move it.

const MomentHold := preload("res://scripts/world/moment_hold.gd")
const Switches := preload("res://scripts/switches.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

const NATIVE_CLASS := &"GameClockNative"

## How many sends behind the newest message things are drawn, so there are positions either side.
const DELAY_SENDS := 2.0
const RATE_WINDOW := 0.5  # seconds of arrivals per rate measurement
const RATE_WINDOW_SMOOTH := 1.0
const RATE_MIN := 6.0
const RATE_MAX := 600.0
## --belt-clock-smooth=off: disable smoothed rate measurement & gentle steering.
static var smooth_rate := true
## --clock-resync=on|off (on; off: as before).
static var resync := Switches.on("--clock-resync")
const RESYNC_WINDOWS := 3
const RESYNC_OFF := 0.1
const RESYNC_AGREE := 0.15
## The longest gap a message's `p` may set (the mod's slowest movers are 16 ticks apart).
const GAP_MAX := 120.0

var _native: RefCounted = null

## The clock in ticks, running on with real time; -1 before the first message.
var tick: float:
	get:
		return _native.tick
	set(v):
		_native.tick = v
## The newest message's tick, and the usual ticks between messages.
var newest: float:
	get:
		return _native.newest
	set(v):
		_native.newest = v
var gap: float:
	get:
		return _native.gap
	set(v):
		_native.gap = v
## Game ticks per real second, as measured.
var rate: float:
	get:
		return _native.rate
	set(v):
		_native.rate = v
## How fast a longer gap is taken up, in ticks of gap per game tick: what is drawn `behind` gaps
## behind slows to 1 - behind * ease of its speed meanwhile (movers: 2 gaps behind, half speed).
var ease: float:
	get:
		return _native.ease
	set(v):
		_native.ease = v
## Opt-in extra upper hold past `newest + gap * DELAY_SENDS` used by Belt V2 present-clock driving so
## 2-tick packet jitter doesn't pin `clock.tick` before `BeltPresentClock` slews through a stall.
var stall_lead: bool:
	get:
		return bool(_native.get("stall_lead"))
	set(v):
		_native.set("stall_lead", v)


func _init() -> void:
	NativeLibrary.ensure()
	var inst: Variant = ClassDB.instantiate(NATIVE_CLASS)
	_native = inst


## A message stamped with game tick `k` arrived (this frame). `period`, when the message says (`p`):
## the ticks until the next one, which the mod stretches while it is slowed down (`rate`). The gap
## then eases to it (advance) instead of being learnt over a dozen messages, during which things
## would reach their newest position and stop.
func heard(k: float, period := 0.0) -> void:
	_native.heard_sync(k, period, smooth_rate, resync, MomentHold.on)


## Updates newest tick / rate without clobbering `gap` or `_gap_goal` (used by `rb` messages whose
## 20-tick heartbeat must not inflate `mv` lag on cars, trains and biters).
func tick_heard(k: float) -> void:
	_native.tick_heard_sync(k, smooth_rate, resync, MomentHold.on)


## The gap the clock's `gap` eases to (advance): what the messages' `p` asks for, else the gap itself.
func gap_goal() -> float:
	return _native.gap_goal()


## Moves the clock on by `delta` seconds and returns the tick to draw (DELAY_SENDS sends behind).
func advance(delta: float) -> float:
	return _native.advance_sync(delta, smooth_rate, resync, MomentHold.on)
