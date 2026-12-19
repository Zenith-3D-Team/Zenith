extends Node
## Holds the game at 60 UPS (Settings > Graphics > Hold the game at 60 UPS). The client's drawing
## doesn't slow Factorio's simulation, but what it asks the bridge for does: every item on belts
## near the focus, far belt lanes, moving things and machine states within the entity distance,
## chunks within the view distance and the minimap's charts are all worked out in the game's tick,
## and on the same PC the client's own frames take CPU from the server. Measured on the owner's
## save (PROGRESS.md's session log): the bridge cost ~14 ms a tick standing at its belts and ~23 walking,
## so the game ran at 50 and 35 UPS.
##
## This watches the game's UPS (server ticks per real second, over the last WINDOW seconds) and,
## while it stays under LOW, lowers one step of `steps` (STEPS, the belts' last) at a time, PAUSE_DOWN apart; once it has held
## HIGH for a while it takes the last step back, towards the player's own settings. It never writes
## the settings: `limit()` gives each knob's value under the player's, which main.gd applies.
## Ticks that stop altogether (a save, the game paused) are not slowness and are skipped.
##
## It also keeps the bridge's work budget per tick (budget.lua) to the room the game has, before
## anything is asked: a big request (a map zoom, a jump, another planet's remote view) is worked
## through within that budget, so it can't make a slow tick when it comes, it only fills in more
## slowly. Reacting once the UPS has dropped would be too late for those (the owner's point).
##
## The bridge's first load of the belts round the focus (`bs` with `ld` while the square it has
## loaded is under BIG_LOAD of the belt item distance when it starts: joining, a jump; it lasts until
## `ld` clears) is a burst, not the game's steady cost: while it lasts, and AFTER_LOAD seconds after (the
## readings still hold it, and the client's own join, chunks and movers, goes on a few seconds), no step
## is taken (measured on Zenith Test at 160 tiles: the load's dip took the bridge to rate level 3, an
## update every 48 ticks, and the 10 s reading at 59.0-59.4 after it never brought it back), the
## budget is cut no lower than BUDGET_LOAD_FLOOR (the load is paced by it: at the floor it took
## minutes), and when it ends the budget is back at its default at least (else the bridge's own bound,
## a share of the budget, cut the square it had just loaded).

const BeltCaps := preload("res://scripts/world/belt_lanes.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const AddonRequests := preload("res://scripts/addons/addon_requests.gd")
const PerfLog := preload("res://scripts/world/perf_log.gd")
const RenderDistance := preload("res://scripts/world/render_distance.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

static var _wa_native: Object = null


static func _native() -> Object:
	if _wa_native == null:
		NativeLibrary.ensure()
		if ClassDB.class_exists(&"WorldAssetsNative"):
			_wa_native = ClassDB.instantiate(&"WorldAssetsNative")
	return _wa_native

signal changed

## Steps from the first taken to the last, cheapest in looks for the UPS they buy first (measured on
## the owner's save, each knob alone; PROGRESS.md's session log). [knob, value]: the knob's value
## is at most the smallest of the steps taken. map: how much longer the minimap waits between
## refreshes; entity: tiles round the focus with moving things and machine states; far: the belt
## item distance (tiles); updates: the most belt items sent moving (Moving belt items); view:
## chunks drawn round the focus; fps: the frame rate cap (frees CPU for the server on the same PC);
## rate: the bridge sends its costliest updates less often (`rate`, 1-3), which the client glides
## over, so it goes first. The last value of each knob is its floor.
const STEPS := [
	["rate", 1],
	["rate", 2],
	["map", 2.0],
	["rate", 3],
	["entity", 128],
	["updates", 3000],
	["far", 96],
	["map", 4.0],
	["entity", 96],
	["updates", 1500],
	["far", 64],
	["entity", 64],
	["view", 7],
	["far", 32],
	["view", 5],
	["fps", 45],
]
const STEPS_V2 := [
	["rate", 1],
	["rate", 2],
	["map", 2.0],
	["near", 96],
	["rate", 3],
	["entity", 128],
	["updates", 3000],
	["near", 64],
	["map", 4.0],
	["entity", 96],
	["updates", 1500],
	["near", 48],
	["entity", 64],
	["view", 7],
	["view", 5],
	["fps", 45],
	["far", 96],
	["far", 64],
	["far", 32],
]
## (--belt-fullsim) Taken first, before the rate levels, while full-view belts are on: the simulated radius
## past the draw window, as a share of the way out to its target (belt_lanes.gd fs_ups_hold), so the far
## simulation goes before anything drawn (the owner: never below the draw window). Not in the list while off.
const FULLSIM_STEPS := [
	["fullsim", 0.5],
	["fullsim", 0.0],
]
const LABELS := {"fullsim": "full-view belt radius share %s", "map": "minimap refreshes %s× apart", "entity": "entity distance %s", "far": "belt item distance %s",
	"near": "moving belt distance %s", "updates": "moving belt items %s", "view": "view distance %s",
	"fps": "FPS limit %s", "rate": "updates slowed to level %s"}

const LOW := 57.0  # UPS under this, for HOLD_DOWN seconds, takes a step down
const LOW_PACE := 58.0  # --governor-call-pace=on: start stepping down sooner to hold 60 UPS
const HIGH := 59.0  # UPS at or over this (the 10 s reading), for hold_up seconds, takes one back
const WINDOW := 3.0  # seconds the UPS is measured over for stepping down
const LONG_WINDOW := 10.0  # and for stepping back up: a 3 s reading at 60 dips under 59.5 now and then
const HOLD_DOWN := 2.0
## Seconds under LOW it takes after a step back up, for AFTER_UP seconds: a longer view distance
## or entity distance makes the bridge send a burst of new chunks and movers first (seen on the
## copied save: 49 UPS for a few seconds, then 60), which isn't load to step down for.
const HOLD_DOWN_AFTER_UP := 8.0
const AFTER_UP := 20.0
const PAUSE_DOWN := 5.0  # seconds between steps down: the mod's cost changes within a few ticks
const PAUSE_DOWN_FAR := 3.0  # and when the game runs at under FAR_BELOW
const PAUSE_DOWN_FAR_V2 := 1.5
const FAR_BELOW := 45.0
const HOLD_UP := 30.0
const HOLD_UP_MAX := 240.0  # a step back up that was soon undone waits twice as long next time, to this
const UNDONE := 60.0  # a step down this soon after a step up undoes it
const START_DELAY := 10.0  # seconds after joining before anything is judged (the load's own burst)
const NO_GAIN_WAIT := 15.0  # at the last step: seconds before asking whether the steps helped at all
const NO_GAIN_WAIT_V2 := 25.0
const NO_GAIN := 2.0  # UPS they must have bought, else the slowness isn't the client's: all back up
const NO_GAIN_RETRY := 300.0  # and nothing is held back for this long
const STALL_GAP_V2 := 0.6  # single no-tick gap exceeding this is a pause/save
const STALL_CONSEC_GAP_V2 := 0.25  # or two consecutive stalled intervals >= this

## The work budget (units a tick; one is about an entity painted into a chart, 15-30 µs on the
## owner's save). Shrunk by BUDGET_CUT every BUDGET_EVERY seconds while the 3 s reading is under
## BUDGET_TIGHT, grown back by BUDGET_GROW while the 10 s reading holds HIGH: past the default only
## while work waits in the bridge's queues, up to BUDGET_MAX (about 10-15 ms of work in a tick).
const BUDGET_DEFAULT := 300
const BUDGET_FLOOR := 60
const BUDGET_FLOOR_V2 := 30
const BUDGET_MAX := 1800
const BUDGET_MAX_PACE := 600
## While a screenshot loads its chunks (photo, full_detail.gd cover) the budget may grow to this, by
## the same rule (only while the game holds HIGH and work waits), and is cut the same way: the shot
## is a loading screen, the bridge's photo mode gives chunks most of it (photo.lua). Back at
## BUDGET_MAX at once when the shot ends.
const BUDGET_PHOTO_MAX := 2400
const BUDGET_EVERY := 0.5
const BUDGET_TIGHT := 58.5
const BUDGET_TIGHT_PACE := 59.0
const BUDGET_CUT := 0.7
const BUDGET_GROW := 1.2
## --budget-fast=on|off (on): Lua can't read a clock, so the client times the ticks' arrival. When the ticks that
## arrived over the last BUDGET_FAST_WINDOW seconds come under BUDGET_FAST_UPS a second (a normal window holds
## 15 at 60 UPS; a 130 ms tick or two in it reads 50 or less), the budget is cut at once, by BUDGET_CUT, at most
## every BUDGET_FAST_PAUSE seconds, instead of waiting for the 3 s reading (BUDGET_EVERY's cadence and
## BUDGET_TIGHT). The growing back is the 10 s reading's, as before. Not while loading, a screenshot's full
## detail, a pinned --bridge-budget=, Hold 60 UPS off, or when no tick arrived in the window (a save or pause).
## Off: only the slower rule above.
const BUDGET_FAST_WINDOW := 0.25
const BUDGET_FAST_UPS := 50.0
const BUDGET_FAST_UPS_PACE := 55.0
const BUDGET_FAST_PAUSE := 0.25
var budget_fast := Settings.arg_value("--budget-fast=") != "off"
var _fast_samples: Array = []  # [seconds, tick], the last BUDGET_FAST_WINDOW plus a frame
var _fast_since := 1e9
var fast_cuts := 0  # how many the fast rule made (tests, the F4 log)
## The first load (see the top): how much of the belt item distance loaded still counts as one, the
## seconds after it before the UPS is judged again, and the budget's floor meanwhile.
const BIG_LOAD := 0.75
const BIG_LOAD_MAX_RADIUS := 96.0
const AFTER_LOAD := 8.0
const BUDGET_LOAD_FLOOR := 150
## --governor-call-pace=on|off (on): start pacing calls earlier to hold 60 UPS while running, and stop
## mid-run walking dips from re-triggering first-load grace once the initial near square has loaded.
var call_pace := Settings.arg_value("--governor-call-pace=") != "off"
var _load_done_once := false
## The `updates` steps (Moving belt items 3000, 1500: `bfar` m, the belt cap) are skipped: the client
## simulates its belts (`bs` in its hello) and the bridge's square ignores the cap (belt_sim.lua
## full_area), so they bought nothing and cost PAUSE_DOWN each before `far` shrank the square (measured
## live at -62,-26, the belt-rate round). `--ups-updates-steps=on` takes them again (a bridge with
## `/f3d-bs full_area off`, where the cap bounds the square).
## --governor-v2=on|off (on): outer belt LOD pullback (`near`), single frame-hitch tolerance,
## deeper/faster response below FAR_BELOW, rate/budget hold across NO_GAIN, and smooth post-load budget.
var governor_v2 := Settings.arg_value("--governor-v2=") != "off":
	set(v):
		governor_v2 = v
		_sync_steps()
var updates_steps := Settings.arg_value("--ups-updates-steps=") == "on"
## --bridge-governor=on|off (on): the bridge holds 60 UPS for every client (docs/multiplayer/bridge-governor.md). This
## reports the UPS it measures once a second (`ups`), and while the bridge's `wb` carries a fresh `gv` it takes no new
## step in the knobs the bridge covers (BRIDGE_KNOBS) and gives the ones already taken back, one every PAUSE_DOWN,
## newest first; the minimap, view distance and FPS cap stay its own, taken only once the bridge is at its last step.
## Off: no report, `gv` ignored, as before.
const BRIDGE_KNOBS := ["rate", "entity", "updates", "near", "far"]
const GV_FRESH_MSEC := 3000  # a `wb` older than this is not the bridge governing
const REPORT_EVERY := 1.0
var bridge_governor := Settings.arg_value("--bridge-governor=") != "off"
var _report_for := 0.0
## --governor-belts-last=on|off (on; the owner: "belt logic ... high priority on what gets culled for performance,
## it is integral to the game's feel"): the belt item distance's steps (`far`, and `updates` where taken) come after
## every other step, the view distance and the FPS cap too, so the belts keep their reach until nothing else is
## left to give; off: STEPS' order, as before (the belt item distance cut to 96 at the seventh step).
var belts_last := Settings.arg_value("--governor-belts-last=") != "off":
	set(v):
		belts_last = v
		_sync_steps()
## The steps in the order they are taken (STEPS / STEPS_V2, or with belts_last the outer belts' steps last).
var steps: Array = order(Settings.arg_value("--governor-belts-last=") != "off", Settings.arg_value("--governor-v2=") != "off")
var _active: Array = _empty_active(steps.size())


## `STEPS` (or `STEPS_V2` when `v2`) in the order they are taken: with `last` the outer belts' steps (`far`, `updates`) after every other.
static func order(last: bool, v2: bool = false) -> Array:
	var n: Object = _native()
	if n != null:
		var res: Array = n.call(&"governor_order", last, v2, BeltCaps.fullsim)
		return res
	var base: Array = STEPS_V2 if v2 else STEPS
	if BeltCaps.fullsim:
		base = FULLSIM_STEPS + base
	if not last:
		return base.duplicate()
	var rest: Array = []
	var belts: Array = []
	for s in base:
		if s[0] == "far" or s[0] == "updates":
			belts.append(s)
		else:
			rest.append(s)
	return rest + belts


static func _empty_active(n: int) -> Array:
	var out: Array = []
	out.resize(n)
	out.fill(false)
	return out


func _sync_steps() -> void:
	steps = order(belts_last, governor_v2)
	_active = _empty_active(steps.size())
	level = 0
	_caps = {}

signal budget_changed(units: int)

var enabled := true
## Steps taken (0: the player's settings).
var level := 0
## The UPS measured now over WINDOW and LONG_WINDOW (0 until a window is full or while the ticks
## stall).
var ups := 0.0
var ups_long := 0.0

var _samples: Array = []  # [seconds, tick]
var _clock := 0.0
var _ready_for := 0.0
var _low_for := 0.0
var _high_for := 0.0
var _since_step := 1e9
var _hold_up := HOLD_UP
var _last_up := -1e9
var _ups_before := 0.0  # UPS when the first step was taken
var _no_gain_until := -1e9
var _caps := {}  # knob -> value of the steps taken
## The work budget to keep the bridge at, and what was last sent (-1: send it again).
var budget := BUDGET_DEFAULT
## Work waiting in the bridge's queues (its `wb`), set before each feed.
var queued := 0
var _budget_sent := -1
var _budget_for := 0.0
## The bridge is making a first load now (see the top), and seconds since one ended. `loading_probe`
## (tests) says it instead of the belt lanes' layer (the sibling BeltLanes: its bridge_loading, the
## square covered, the belt item distance).
var loading := false
var loading_probe: Callable
var lanes: Node = null
var _since_load := 1e9


func _ready() -> void:
	enabled = bool(Settings.get_value("graphics", "hold_ups"))
	Settings.listen(_on_setting)


func _exit_tree() -> void:
	Settings.unlisten(_on_setting)


func _on_setting(section: String, key: String) -> void:
	if section == "graphics" and key == "hold_ups":
		enabled = bool(Settings.get_value("graphics", "hold_ups"))
		if not enabled:
			reset()


## Everything back to the player's settings (switched off; a new game makes a new governor).
func reset() -> void:
	_samples.clear()
	_fast_samples.clear()
	_ready_for = 0.0
	_low_for = 0.0
	_high_for = 0.0
	_hold_up = HOLD_UP
	_no_gain_until = -1e9
	_ups_before = 0.0
	ups = 0.0
	_load_done_once = false
	budget = BUDGET_DEFAULT
	_budget_sent = -1
	PerfLog.restore("budget", "budget", "Hold 60 UPS off")
	if level != 0 or not _caps.is_empty():
		var before := _held_values()
		level = 0
		_active = _empty_active(steps.size())
		_caps = {}
		_log_held(before, "Hold 60 UPS off")
		changed.emit()


## The value to use for a knob whose player's setting is `wanted`: no more than the steps taken.
## Full detail (full_detail.gd, a screenshot): nothing is held back, by the governor or an add-on's
## lighter updates, while it lasts.
static var lifted := false
## L14: while full detail is on the game's UPS is not judged and no step is taken, and once it ends
## the readings start afresh (START_DELAY before anything is judged). A screenshot zoomed far out
## loads for a minute or more with the bridge in photo mode and the game held for the picture, so the
## UPS sat under LOW and, unseen while `lifted` held everything back, the governor took its whole
## ladder (the mock: rate level 3, minimap 4x apart, entity distance 64, view distance 5, FPS limit 45),
## which came into force the moment the shot ended and came back a step at a time over a minute.
## `--governor-full-detail=judge` judges it as before.
static var rest_lifted := Settings.arg_value("--governor-full-detail=") != "judge"
## A screenshot is loading its chunks (full_detail.gd cover): BUDGET_PHOTO_MAX.
static var photo := false


func limit(knob: String, wanted: float) -> float:
	if lifted:
		return wanted
	wanted = AddonRequests.lighter(knob, wanted)  # an add-on's lighter updates (a timelapse), under the setting
	if not _caps.has(knob) or (knob == "updates" and not updates_steps):
		return wanted
	var cap := float(_caps[knob])
	if knob == "map" or knob == "rate":
		return maxf(wanted, cap)  # a refresh multiplier and a slow-down level: held back means larger
	if knob == "fps":
		cap = maxf(cap, float(AddonRequests.fps_floor()))  # an add-on recording needs its frames
		if wanted <= 0.0:
			return cap  # unlimited
	return minf(wanted, cap)


## The bridge's `gv` (p, p_max, level, entity_cap, item_cap, updates_cap) as ints while it governs this client (the
## last `wb` has it and is under GV_FRESH_MSEC old, the switch is on), else [].
func gv_values() -> Array:
	if not bridge_governor:
		return []
	var gv = Bridge.work_budget.get("gv")
	if not (gv is Array) or (gv as Array).size() < 6:
		return []
	if Time.get_ticks_msec() - Bridge.work_budget_msec >= GV_FRESH_MSEC:
		return []
	var out: Array = []
	for i in 6:
		out.append(int(gv[i]))
	return out


func bridge_governs() -> bool:
	return not gv_values().is_empty()


## What is held back now, for the F4 line ("" when nothing is).
func status() -> String:
	var parts: Array = []
	for knob in _caps:
		if absf(limit(knob, _player(knob)) - _player(knob)) < 0.001:
			continue  # a step the player's own setting was already under
		var v := float(_caps[knob])
		parts.append(LABELS[knob] % (str(int(v)) if v == floorf(v) else str(v)))
	var own := "" if parts.is_empty() else "holding back for UPS: " + ", ".join(parts)
	var gv := gv_values()
	if gv.is_empty():
		return own
	var bits: Array = []
	if int(gv[2]) > 0:
		bits.append("updates level %d" % int(gv[2]))
	if int(gv[3]) > 0:
		bits.append(LABELS["entity"] % int(gv[3]))
	if int(gv[4]) > 0:
		bits.append(LABELS["far"] % int(gv[4]))
	if int(gv[5]) > 0:
		bits.append(LABELS["updates"] % int(gv[5]))
	var text := "server holds 60 UPS: step %d of %d" % [int(gv[0]), int(gv[1])]
	if not bits.is_empty():
		text += " (" + ", ".join(bits) + ")"
	return text if own == "" else text + "\n" + own


func _process(delta: float) -> void:
	if not Bridge.world_ready:
		_fast_samples.clear()
		if not _samples.is_empty():
			_samples.clear()
			_ready_for = 0.0
		_budget_sent = -1  # a new session starts at the bridge's default: send ours again
		_load_done_once = false
		return
	var q = Bridge.work_budget.get("q", {})
	queued = 0
	if q is Dictionary:
		for v in q.values():
			queued += int(v)
	# The newest tick read, not the last handled: at a low frame rate handling runs behind and catches up in
	# bursts, which read as the game slowing down and speeding up.
	feed(Bridge.newest_tick, delta)


## One frame's measurement: the server's latest tick and the frame's seconds. Separate from
## _process so the UI test can drive it with made-up ticks.
func feed(tick: int, delta: float) -> void:
	_clock += delta
	_ready_for += delta
	_since_step += delta
	if _samples.is_empty() or _clock - float(_samples[-1][0]) >= 0.25:
		_samples.append([_clock, tick])
	while _samples.size() > 2 and _clock - float(_samples[1][0]) >= LONG_WINDOW:
		_samples.pop_front()
	ups = _measure(WINDOW)
	ups_long = _measure(LONG_WINDOW)
	var was_loading := loading
	loading = _big_load()
	_since_load = 0.0 if loading else _since_load + delta
	if was_loading and not loading and budget < BUDGET_DEFAULT:
		var tight := BUDGET_TIGHT_PACE if call_pace else BUDGET_TIGHT
		if not governor_v2 or ups <= 0.0 or ups >= tight:
			budget = BUDGET_DEFAULT  # (sent by _keep_budget now: it differs from what was sent)
			_budget_for = BUDGET_EVERY
	_keep_budget(delta)
	_fast_cut(tick, delta)
	if lifted and rest_lifted:
		# Full detail (a screenshot loading its view): see rest_lifted. Judged afresh START_DELAY after.
		_samples.clear()
		_ready_for = 0.0
		_low_for = 0.0
		_high_for = 0.0
		ups = 0.0
		ups_long = 0.0
		_report(delta)
		return
	_report(delta)
	if enabled and level > 0 and _since_step >= PAUSE_DOWN and bridge_governs():
		_release_bridge()
	if not enabled or _ready_for < START_DELAY or ups <= 0.0 or loading or _since_load < AFTER_LOAD:
		_low_for = 0.0
		_high_for = 0.0
		return
	var low_thresh := LOW_PACE if call_pace else LOW
	var pin_low := call_pace and level == 0 and budget <= BUDGET_FLOOR and ups < BUDGET_TIGHT_PACE
	_low_for = _low_for + delta if (ups < low_thresh or pin_low) else 0.0
	_high_for = _high_for + delta if ups_long >= HIGH else 0.0
	if _clock < _no_gain_until:
		if governor_v2:
			# Unwind only distance/view/fps/map steps while keeping rate and budget holds active.
			if _has_active_non_rate():
				if _since_step >= PAUSE_DOWN:
					_step(-1, "the steps bought nothing", true)
				return
			if ups_long < HIGH:
				return
		else:
			# The steps bought nothing: the game is slow for its own reasons. Back to the player's
			# settings, a step at a time, and nothing held back for a while.
			if level > 0 and _since_step >= PAUSE_DOWN:
				_step(-1, "the steps bought nothing")
			return
	var hold := HOLD_DOWN_AFTER_UP if _clock - _last_up < AFTER_UP else HOLD_DOWN
	var pause_far := PAUSE_DOWN_FAR_V2 if governor_v2 else PAUSE_DOWN_FAR
	if _low_for >= hold and _since_step >= (pause_far if ups < FAR_BELOW else PAUSE_DOWN):
		if _next_down() >= 0:
			if level == 0 or (governor_v2 and _no_gain_until > 0.0):
				_ups_before = ups
				_no_gain_until = -1e9
			if _clock - _last_up < UNDONE:
				_hold_up = minf(_hold_up * 2.0, HOLD_UP_MAX)
			_step(1, "game at %.1f UPS for %d s" % [ups, roundi(_low_for)])
		else:
			var no_gain_wait := NO_GAIN_WAIT_V2 if governor_v2 else NO_GAIN_WAIT
			if _since_step >= no_gain_wait and ups < _ups_before + NO_GAIN and not _bridge_not_at_last():
				_no_gain_until = _clock + NO_GAIN_RETRY
				_step(-1, "the steps bought nothing", governor_v2)
	elif _high_for >= _hold_up and _since_step >= _hold_up and level > 0:
		_last_up = _clock
		_step(-1, "back at 60 for %d s" % roundi(_high_for))
		if governor_v2 and level == 0:
			_no_gain_until = -1e9


## Whether the client's governor would not judge its readings now (the report's `ld`).
func _not_judging() -> bool:
	return loading or _since_load < AFTER_LOAD or _ready_for < START_DELAY or (lifted and rest_lifted)


## Once a second while the world is ready: the UPS measured, for the bridge's pressure (`ups`, see the top).
func _report(delta: float) -> void:
	if not bridge_governor or not Bridge.world_ready:
		_report_for = 0.0
		return
	_report_for += delta
	if _report_for < REPORT_EVERY - 0.0001:
		return
	_report_for = 0.0
	Bridge.send({"t": "ups", "u": int(round(ups * 10.0)), "ul": int(round(ups_long * 10.0)),
		"ld": 1 if _not_judging() else 0, "h": 1 if enabled else 0})


## The bridge governs and has steps left: the client-only knobs wait, and so does the "no gain" test.
func _bridge_not_at_last() -> bool:
	var gv := gv_values()
	return not gv.is_empty() and int(gv[0]) < int(gv[1])


## While the bridge governs: gives back the newest step in a knob it covers (one that changes something).
func _release_bridge() -> void:
	var before := _held_values()
	var any := false
	for i in range(steps.size() - 1, -1, -1):
		if not _active[i] or not BRIDGE_KNOBS.has(steps[i][0]):
			continue
		_active[i] = false
		any = true
		_rebuild_caps()
		if _held_differs(before, _held_values()):
			break
	if not any:
		return
	_log_held(before, "the server holds 60 UPS")
	_since_step = 0.0
	_low_for = 0.0
	_high_for = 0.0
	changed.emit()


func _budget_floor() -> int:
	return BUDGET_FLOOR_V2 if (governor_v2 and ups > 0.0 and ups < FAR_BELOW) else BUDGET_FLOOR


func _budget_max() -> int:
	return BUDGET_MAX_PACE if call_pace else BUDGET_MAX


## Keeps the work budget to the game's room now, so the next request is already paced to it.
func _keep_budget(delta: float) -> void:
	_budget_for += delta
	if _budget_for < BUDGET_EVERY and _budget_sent >= 0:
		return
	_budget_for = 0.0
	var want := budget
	if Settings.has_arg("--bridge-budget="):
		# For recordings and tests: the budget pinned (the bridge's ceiling runs a big job in a tick or two, as if
		# it weren't cut into slices; its default slices it).
		want = int(Settings.arg_value("--bridge-budget="))
	elif not enabled:
		want = BUDGET_DEFAULT
	elif not photo and budget > _budget_max():
		want = _budget_max()  # a screenshot's load is over
	elif not loading and _since_load < AFTER_LOAD:
		pass  # (the reading is still the load's)
	elif ups > 0.0 and ups < (BUDGET_TIGHT_PACE if call_pace else BUDGET_TIGHT):
		var floor_units := mini(budget, BUDGET_LOAD_FLOOR) if loading else _budget_floor()
		want = maxi(floor_units, int(budget * BUDGET_CUT))
	elif ups_long >= HIGH:
		var top := (BUDGET_PHOTO_MAX if photo else _budget_max()) if queued > 0 else BUDGET_DEFAULT
		if budget < top:
			want = mini(top, int(budget * BUDGET_GROW) + 10)
		elif budget > top:
			want = maxi(top, int(budget / BUDGET_GROW))
	budget = want
	_log_budget()
	if _budget_sent < 0 or absi(budget - _budget_sent) >= maxi(10, _budget_sent / 10):
		_budget_sent = budget
		budget_changed.emit(budget)


## BUDGET_FAST_*: cut the budget within a quarter second of the ticks running long.
func _fast_cut(tick: int, delta: float) -> void:
	_fast_since += delta
	_fast_samples.append([_clock, tick])
	while _fast_samples.size() > 2 and _clock - float(_fast_samples[1][0]) >= BUDGET_FAST_WINDOW:
		_fast_samples.pop_front()
	if not budget_fast or not enabled or lifted or loading or _since_load < AFTER_LOAD or _ready_for < START_DELAY:
		return
	var floor_units := _budget_floor()
	if Settings.has_arg("--bridge-budget=") or budget <= floor_units or _fast_since < BUDGET_FAST_PAUSE:
		return
	var first: Array = _fast_samples[0]
	var secs := _clock - float(first[0])
	if secs < BUDGET_FAST_WINDOW:
		return
	var ticks := tick - int(first[1])
	if ticks <= 0:
		return  # nothing arrived: a save, a pause or a dropped link, not a long tick
	if float(ticks) / secs >= (BUDGET_FAST_UPS_PACE if call_pace else BUDGET_FAST_UPS):
		return
	_fast_since = 0.0
	fast_cuts += 1
	var cut_to := int(budget * BUDGET_CUT)
	if call_pace and budget > BUDGET_DEFAULT:
		cut_to = mini(cut_to, BUDGET_DEFAULT)
	budget = maxi(floor_units, cut_to)
	_log_budget()
	_budget_sent = budget
	_budget_for = 0.0
	budget_changed.emit(budget)


func _lanes() -> Node:
	if lanes == null or not is_instance_valid(lanes):
		lanes = get_node_or_null("../BeltLanes")
	return lanes


## Whether the bridge is making a first load (see the top).
func _big_load() -> bool:
	if loading_probe.is_valid():
		return bool(loading_probe.call())
	var l := _lanes()
	if l == null:
		return false
	var square: Variant = l.get("covered")
	var sq_r := (square as Vector3).z if square is Vector3 else -1.0
	var near := float(l.get("near"))
	if call_pace:
		if sq_r <= 0.0:
			_load_done_once = false
		var big_r := minf(near * BIG_LOAD, BIG_LOAD_MAX_RADIUS)
		if near > 0.0 and sq_r >= big_r:
			_load_done_once = true
			return false
		if l.get("bridge_loading") != true:
			if loading:
				_load_done_once = true
			return false
		if _load_done_once:
			return false
		if loading:
			return true
		return near > 0.0 and sq_r < big_r
	if l.get("bridge_loading") != true:
		return false
	if loading:
		return true  # (one that started small lasts until `ld` clears)
	return near > 0.0 and square is Vector3 and sq_r < near * BIG_LOAD


## UPS over the last `window` seconds, or 0 while there aren't that many yet or the ticks stalled
## (a save, a pause).
func _measure(window: float) -> float:
	var n: Object = _native()
	if n != null:
		return float(n.call(&"governor_measure_ups", _samples, _clock, window, governor_v2))
	var from := _samples.size() - 1  # the newest sample at least `window` old
	while from > 0 and _clock - float(_samples[from][0]) < window:
		from -= 1
	var first: Array = _samples[from]
	var last: Array = _samples[-1]
	var secs := float(last[0]) - float(first[0])
	if secs < window * 0.9:
		return 0.0
	var prev_stalled := false
	for i in range(from + 1, _samples.size()):
		var dt := float(_samples[i][0]) - float(_samples[i - 1][0])
		if int(_samples[i][1]) <= int(_samples[i - 1][1]):
			if governor_v2:
				if dt > STALL_GAP_V2 or (prev_stalled and dt >= STALL_CONSEC_GAP_V2):
					return 0.0
				prev_stalled = dt >= STALL_CONSEC_GAP_V2
			elif dt > 0.2:
				return 0.0
		else:
			prev_stalled = false
	return (int(last[1]) - int(first[1])) / secs


## The next step down that changes anything with the player's settings now, or -1.
## While the bridge governs, the knobs it covers are skipped, and the minimap, view distance and FPS cap wait for
## its last step.
func _next_down() -> int:
	var gv := gv_values()
	var client_ok := gv.is_empty() or int(gv[0]) >= int(gv[1])
	for i in steps.size():
		if _active[i]:
			continue
		if not gv.is_empty():
			var knob: String = steps[i][0]
			if BRIDGE_KNOBS.has(knob) or (not client_ok and (knob == "map" or knob == "view" or knob == "fps")):
				continue
		if _changes_at(i):
			return i
	return -1


static func limit_with(knob: String, now: float, value: float) -> float:
	var n: Object = _native()
	if n != null:
		return float(n.call(&"governor_limit_with", knob, now, value))
	if knob == "map" or knob == "rate":
		return maxf(now, value)
	if knob == "fps" and now <= 0.0:
		return value
	return minf(now, value)


## The player's own value of a knob.
func _player(knob: String) -> float:
	match knob:
		"entity": return float(Settings.get_value("graphics", "entity_radius"))
		"far", "near":
			var saved := int(Settings.get_value("graphics", "belt_distance"))
			if BeltCaps.is_view_radius():
				var l := _lanes()
				if l != null and l.has_method("base_belt_distance"):
					return float(l.base_belt_distance(saved))
			return float(saved)
		"updates": return BeltCaps.cap_wanted(float(Settings.get_value("graphics", "belt_updates")))
		"view": return float(RenderDistance.from_settings()["real_radius"])
		"fps": return float(Settings.get_value("graphics", "fps_cap"))
		"rate": return 0.0
		"fullsim": return 1.0
	return 1.0


func _has_active_non_rate() -> bool:
	for i in steps.size():
		if _active[i] and steps[i][0] != "rate":
			return true
	return false


func _rebuild_caps() -> void:
	_caps = {}
	var count := 0
	for i in steps.size():
		if _active[i]:
			_caps[steps[i][0]] = steps[i][1]  # each knob's steps go one way, so the last one taken holds
			count += 1
	level = count


static func _held_differs(before: Dictionary, after: Dictionary) -> bool:
	for knob in after:
		if absf(float(after[knob]) - float(before.get(knob, after[knob]))) > 0.001:
			return true
	return false


func _step(dir: int, why := "", keep_rate := false) -> void:
	var before := _held_values()
	if dir > 0:
		var next_idx := _next_down()
		if next_idx >= 0:
			var skip_bridge := bridge_governs()
			for i in range(next_idx + 1):
				if skip_bridge and BRIDGE_KNOBS.has(steps[i][0]):
					continue
				_active[i] = true
	else:
		for i in range(steps.size() - 1, -1, -1):
			if not _active[i]:
				continue
			if keep_rate and steps[i][0] == "rate":
				continue
			_active[i] = false
			_rebuild_caps()
			if _held_differs(before, _held_values()):
				break
	_rebuild_caps()
	_log_held(before, why)
	_since_step = 0.0
	_low_for = 0.0
	_high_for = 0.0
	changed.emit()


## Whether the step at i, given the active steps, changes anything for the player's settings.
func _changes_at(i: int) -> bool:
	var knob: String = steps[i][0]
	if knob == "updates" and not updates_steps:
		return false  # (see updates_steps: the belt cap buys a `bs` client nothing)
	var now := _player(knob)
	for j in steps.size():
		if _active[j] and steps[j][0] == knob:
			now = limit_with(knob, now, float(steps[j][1]))
	return absf(limit_with(knob, now, float(steps[i][1])) - now) > 0.001


## Each knob's value under the steps taken now, for the player's settings (the performance log's from and to:
## an add-on's lighter updates and full detail are not the governor's holds).
func _held_values() -> Dictionary:
	var out := {}
	for st: Array in steps:
		var knob: String = st[0]
		if out.has(knob) or (knob == "updates" and not updates_steps):
			continue
		var mine := _player(knob)
		out[knob] = limit_with(knob, mine, float(_caps[knob])) if _caps.has(knob) else mine
	return out


## The performance log (perf_log.gd, the HUD's warning icon): one entry per knob whose value changed, a
## knob back at the player's own value restored.
func _log_held(before: Dictionary, why: String) -> void:
	var after := _held_values()
	for knob: String in after:
		var was := float(before.get(knob, after[knob]))
		var now := float(after[knob])
		if absf(now - was) < 0.001:
			continue
		if absf(now - _player(knob)) < 0.001:
			PerfLog.restore("ups", knob, why)
		else:
			PerfLog.note("ups", knob, LABELS[knob], _knob_text(knob, was), _knob_text(knob, now), why)


static func _knob_text(knob: String, v: float) -> String:
	if knob == "fps" and v <= 0.0:
		return "unlimited"
	return str(int(v)) if v == floorf(v) else str(v)


## The work budget in the performance log, without the icon: one entry when it first goes under the default,
## the lowest kept, restored once back at the default (not for a budget pinned with --bridge-budget=).
func _log_budget() -> void:
	if budget < BUDGET_DEFAULT and not Settings.has_arg("--bridge-budget="):
		if PerfLog.is_open("budget", "budget"):
			var open := PerfLog.find_open("budget", "budget")
			if budget < int(open["to"]):
				PerfLog.lower("budget", "budget", str(budget))
		else:
			var why := "game at %.1f UPS" % ups if ups > 0.0 else "a first load"
			PerfLog.note("budget", "budget", "bridge's work budget %s units a tick", str(BUDGET_DEFAULT), str(budget), why, false)
	elif budget >= BUDGET_DEFAULT and PerfLog.is_open("budget", "budget"):
		PerfLog.restore("budget", "budget", "back at %d" % BUDGET_DEFAULT)
