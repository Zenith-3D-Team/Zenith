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
## That is --governor-recover=old. By default (=fast) see "Quick recovery" below: a 30 s fight costs at most two cheap
## steps, a step that bought nothing is taken back at once, and they come back several at a time.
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
## --governor-short-pause=on|off (on): an autosave stops the game for 0.2 to 0.8 s, too short for the pause check in
## _measure(): the 3 s reading fell to 52 UPS and the bridge's work budget to a fifth, for about 13 s. Such a standstill
## (PAUSE_LEAST seconds or more lost at one place) is now taken out of the readings, and the budget is cut only in a
## frame in which a tick came, so not while the game stands. One in PAUSE_AGAIN seconds: a game that stops again and
## again is slow. Off: as before.
const PAUSE_LEAST := 0.2
const PAUSE_AGAIN := 30.0
var short_pause := Settings.arg_value("--governor-short-pause=") != "off"
var _still := 0.0  # seconds since a tick came
var _still_tick := -1  # the one that came last
var _pause_at := -1e9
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
## --governor-belt-floor=on|off (on; the owner's rule: belts are cut last): the belts' distances (`near`, `far`) are never
## held under what is on screen and BELT_FLOOR_AHEAD tiles more, so a running character's view finds its belts loaded
## (8.9 tiles a second: over 2 s ahead). At the steps' own ends, 48 and 32 tiles, with 29 on screen, 2 to 7 % and over
## 90 % of the belts came into view before the bridge had sent them, empty for a second or more. Steps under the floor
## change nothing and are passed over (_changes_at). Off: down to 48 and 32, as before.
const BELT_FLOOR_AHEAD := 20.0
const BELT_FLOOR_MAX := 320.0  # (the shipped Belt item distance: zoomed far out the floor stops there)
const BELT_FLOOR_STEP := 8.0
var belt_floor_on := Settings.arg_value("--governor-belt-floor=") != "off"
var belt_floor_least := float(Settings.arg_value("--governor-belt-floor=").to_int())  # =<tiles>: at least so many (to compare)
var belt_floor := 0.0  # tiles; 0 until the view is known
## The steps in the order they are taken (STEPS / STEPS_V2, or with belts_last the outer belts' steps last).
var steps: Array = ladder(Settings.arg_value("--governor-belts-last=") != "off", Settings.arg_value("--governor-v2=") != "off",
	Settings.arg_value("--governor-recover=") != "old")
var _active: Array = _empty_active(steps.size())

## Quick recovery (--governor-recover=fast|old, fast). Measured on the owner's PC: a 30 s dip in a fight took the
## steps to 9 of 19 in 25 s, and at one step back every 30 to 240 s they were still held 20 minutes later at 60 UPS.
## The bridge can't tell its own ms (Lua can't read a clock), so room and gain are both judged by the UPS.
##   - Down, quick: a mean under FAST_QUICK_UNDER over FAST_QUICK s takes update level 1, after as long again the
##     minimap: a slower game for half a minute is worse than one cheap step. A dip of under 5 s takes nothing.
##   - Down, slow: FAST_BANK s under LOW (time at speed counts back off), or about 7 s under FAR_BELOW, then one step,
##     judged FAST_SETTLE s later, the next after as long again. Only this takes anything beyond the two quick steps;
##     a third step waits for FAST_LONG s of low however deep.
##     The order is NEAR_LAST's: the belts' distances near the end (never under what is on screen), and rate levels 2
##     and 3 after everything: they leave holes in full belt lanes (the bridge's edge reports stop at level 2). They
##     are first back, and not tried while no other step is held (slowness that is not the client's).
##   - Each step is judged: the mean of the 1 s readings of the FAST_JUDGE s before and after, against their scatter.
##     Bought (FAST_GAIN or more, and FAST_SURE times the scatter's error): kept. Bought nothing (less, with little
##     scatter): taken back at once, left alone for a while, and the next one tried instead. Undecided (the scatter
##     too large, or the load clearly grew): a cheap step is kept, a belt step (the belts' distances, rate 2 and 3)
##     is taken back. A belt step is bought only at FAST_SURE_BELT errors and with every reading after it above every
##     one before; after a belt step is taken back, no other belt step straight after it.
##   - Up: FAST_UP_HOLD s at FAST_UP_AT gives back half of what is held, again every few seconds (the two quick steps
##     together).
##   - If a give-back brings the dip back (HOLD_DOWN_AFTER_UP s low within AFTER_UP s), it is taken again, the next
##     one waits (FAST_WAIT, doubling to FAST_WAIT_MAX) and gives back half as much; each give-back that holds, and
##     each FAST_FORGET s, forgets one.
## Off (old): one step at a time both ways, HOLD_UP to HOLD_UP_MAX, NO_GAIN at the last step, as before.
var recover_fast := Settings.arg_value("--governor-recover=") != "old":
	set(v):
		recover_fast = v
		_sync_steps()
const NEAR_LAST := [["rate", 1], ["map", 2.0], ["entity", 128], ["map", 4.0], ["entity", 96], ["view", 7], ["fps", 45],
	["view", 5], ["updates", 3000], ["updates", 1500], ["entity", 64], ["near", 96], ["near", 64], ["near", 48],
	["far", 96], ["far", 64], ["far", 32], ["rate", 2], ["rate", 3]]
const FAST_BANK := 40.0  # s of low (less the time at speed since) before a step of the slow rule
const FAST_DEEP := 6.0  # and under FAR_BELOW the low counts this many times: a step after about 7 s
const FAST_SETTLE := 6.0
const FAST_SETTLE_FAR := 5.0  # under FAR_BELOW
const FAST_JUDGE := 5.0  # s of 1 s readings before and after a step that its gain is judged by
const FAST_GAIN := 0.7  # UPS a step must buy
const FAST_SURE := 2.0  # standard errors a gain must stand out by to count
const FAST_SURE_BELT := 4.0  # and for a belt step: few readings, and neighbours alike, can look steady by chance
const FAST_NOISE := 1.5  # UPS: with FAST_SURE errors under this, a gain under FAST_GAIN is believed
const FAST_WORSE := 2.0  # a mean this much lower: the load grew, the step can't be judged
const FAST_QUICK := 8.0  # s: a mean this long under FAST_QUICK_UNDER takes a cheap step (update level 1, then the minimap)
const FAST_QUICK_UNDER := 57.0
const FAST_QUICK_END := 55.0  # and the first and last 2 s of it under this: the slowness lasted, it wasn't a spike
const FAST_UP_AT := 58.5
const FAST_UP_HOLD := 5.0
const FAST_WAIT := 20.0
const FAST_WAIT_MAX := 160.0
const FAST_FORGET := 240.0
const FAST_SKIP := 300.0  # a step that bought nothing is not tried again for this long, doubling
const FAST_SKIP_MAX := 1200.0  # (forgotten once that long again has passed)
var _bank := 0.0  # see FAST_BANK
const FAST_LONG := 36.0  # s of low, unweighted, before more than two steps are held: longer than a fight
var _slow := 0.0
var _trial := -1  # the step just taken, not yet judged
var _trial_before := Vector3.ZERO  # (mean, variance, readings) of the 1 s readings before it
var _scatter := 0.0  # the readings' variance, averaged over the last judged steps (one quiet window isn't a quiet PC)
var _scatter_n := 0
var _range := Vector2.ZERO  # lowest and highest reading of the last _spread
var _before_max := 0.0  # the highest one before the step on trial
var _skip := {}  # step index -> [not before, seconds]
var _batch: Array = []  # the steps of the last give-back, watched for AFTER_UP s
var _batch_at := -1e9
var _fails := 0  # give-backs that brought the dip back, less one per FAST_FORGET s
var _fail_at := -1e9
var _up_after := -1e9


## The ladder as taken: `order`, and with quick recovery (and belts last) sorted as NEAR_LAST.
static func ladder(last: bool, v2: bool, fast: bool) -> Array:
	var out := order(last, v2)
	if not fast or not last:
		return out
	var ranked: Array = []
	for i in out.size():
		var rank := -100 + i  # (not in NEAR_LAST: the full-view shares, first as before)
		for j in NEAR_LAST.size():
			if NEAR_LAST[j][0] == out[i][0] and is_equal_approx(float(NEAR_LAST[j][1]), float(out[i][1])):
				rank = j
				break
		ranked.append([rank, out[i]])
	ranked.sort_custom(func(a: Array, b: Array) -> bool: return int(a[0]) < int(b[0]))
	return ranked.map(func(e: Array) -> Array: return e[1])


func _forget_fast() -> void:
	_trial = -1
	_skip = {}
	_batch = []
	_fails = 0
	_up_after = -1e9
	_bank = 0.0
	_slow = 0.0
	_scatter = 0.0
	_scatter_n = 0


func _judge_fast(low: bool, delta: float) -> void:
	if low:
		_bank = minf(FAST_BANK, _bank + delta * (FAST_DEEP if ups < FAR_BELOW else 1.0))
	else:
		_bank = maxf(0.0, _bank - delta)
	_slow = clampf(_slow + (delta if low else -delta), 0.0, FAST_BANK)
	if _fails > 0 and _clock - _fail_at >= FAST_FORGET:
		_fails -= 1
		_fail_at = _clock
	if not _batch.is_empty() and _clock - _batch_at < AFTER_UP and low:
		if _low_for >= HOLD_DOWN_AFTER_UP:
			_retake()
		return
	var settle := FAST_SETTLE_FAR if ups < FAR_BELOW else FAST_SETTLE
	if _trial >= 0 and _since_step >= settle:
		var judged := _trial
		_trial = -1
		if _active[judged]:
			var after := _spread(FAST_JUDGE)
			var gain := after.x - _trial_before.x
			var variance := (after.y * (after.z - 1.0) + _trial_before.y * (_trial_before.z - 1.0)) / maxf(after.z + _trial_before.z - 2.0, 1.0)
			_scatter_n = mini(_scatter_n + 1, 10)
			_scatter = lerpf(_scatter, variance, 1.0 / _scatter_n)
			variance = maxf(variance, _scatter)
			var error := sqrt(variance / after.z + variance / _trial_before.z)
			var verdict := judge(gain, error, FAST_SURE_BELT if _belt_step(judged) else FAST_SURE)
			if verdict > 0 and _belt_step(judged) and _range.x <= _before_max:
				verdict = 0  # (a belt step: every reading after it above every one before)
			if verdict < 0 and not low and not _belt_step(judged):
				verdict = 0  # (at speed again: a cheap step comes back by the give-back)
			print("[governor-judge] step %s %s: %+.1f UPS, error %.1f: %s" % [steps[judged][0], str(steps[judged][1]), gain, error,
				"bought" if verdict > 0 else ("nothing" if verdict < 0 else "undecided")])
			if verdict < 0 or (verdict == 0 and _belt_step(judged)):
				var wait := FAST_SKIP
				if _skip.has(judged) and _clock - float(_skip[judged][0]) < float(_skip[judged][1]):
					wait = minf(float(_skip[judged][1]) * 2.0, FAST_SKIP_MAX)
				_skip[judged] = [_clock + wait, wait]
				_active[judged] = false  # (the next one is chosen without it)
				var other := _next_down() if low else -1
				_active[judged] = true
				if other >= 0 and not _quick_step(other) and _bank < FAST_BANK - 0.05:
					other = -1  # (a dip too short for the slow rule: nothing in place of a quick step)
				if other >= 0 and _belt_step(other):
					other = -1  # (not one belt step straight after another: full belts between two trials)
				_take(other, judged, "%s (%+.1f UPS), game at %.1f UPS" % [
					"a step bought nothing" if verdict < 0 else "can't tell what a belt step bought", gain, after.x])
				return
	var quick := -1
	if level < 2 and _since_step >= FAST_QUICK and _quick_low():
		quick = _next_down()
	if quick >= 0 and _quick_step(quick):
		_take(quick, -1, "game under %d UPS for %d s" % [roundi(FAST_QUICK_UNDER), roundi(FAST_QUICK)])
	elif low and _bank >= FAST_BANK - 0.05 and _since_step >= settle and (level < 2 or _slow >= FAST_LONG):
		var next := _next_down()
		if next >= 0:
			_take(next, -1, "game at %.1f UPS for %d s" % [ups, roundi(_low_for)])
			_bank = FAST_BANK - settle  # the overload is known: the next one after another `settle` s of it
	elif _trial < 0 and level > 0 and _high_for >= FAST_UP_HOLD and _since_step >= FAST_UP_HOLD and _clock >= _up_after:
		_give_back()


## 1: the step bought UPS; -1: it bought nothing; 0: can't be told. `gain` is the mean after less the mean before,
## `error` their standard error.
static func judge(gain: float, error: float, sure: float = FAST_SURE) -> int:
	if gain < -FAST_WORSE:
		return 0
	if gain >= FAST_GAIN and gain >= sure * error:
		return 1
	if (gain < FAST_GAIN and FAST_SURE * error <= FAST_NOISE) or gain + FAST_SURE * error < FAST_GAIN:
		return -1
	return 0


## The 1 s UPS readings of the last `window` s: their mean, variance and number.
func _spread(window: float) -> Vector3:
	var values: Array = []
	var j := _samples.size() - 1
	while j > 0 and _clock - float(_samples[j][0]) < window - 0.5:
		var k := j - 1
		while k > 0 and float(_samples[j][0]) - float(_samples[k][0]) < 0.99:
			k -= 1
		var secs := float(_samples[j][0]) - float(_samples[k][0])
		if secs < 0.99:
			break
		values.append((int(_samples[j][1]) - int(_samples[k][1])) / secs)
		j = k
	if values.size() < 2:
		_range = Vector2(0.0, 1000.0)
		return Vector3(ups, 100.0, 2.0)  # (nothing to judge by: undecided)
	_range = Vector2(values.min(), values.max())
	var mean := 0.0
	for v: float in values:
		mean += v / values.size()
	var sum := 0.0
	for v: float in values:
		sum += (v - mean) * (v - mean)
	return Vector3(mean, sum / (values.size() - 1), values.size())


## A step cheap enough for a dip of seconds: update level 1 and the minimap. Nothing that shows on a belt.
func _quick_step(i: int) -> bool:
	return steps[i][0] == "map" or (steps[i][0] == "rate" and int(steps[i][1]) == 1)


## The game clearly slow for FAST_QUICK s: the mean under FAST_QUICK_UNDER and the means of its first and last 2 s
## under FAST_QUICK_END, which a dip of under 5 s cannot do to both.
func _quick_low() -> bool:
	if _samples.is_empty() or _clock - float(_samples[0][0]) < FAST_QUICK:
		return false
	for part: Array in [[FAST_QUICK, 0.0, FAST_QUICK_UNDER], [FAST_QUICK, FAST_QUICK - 2.0, FAST_QUICK_END], [2.0, 0.0, FAST_QUICK_END]]:
		var mean := _rate_between(part[0], part[1])
		if mean <= 0.0 or mean >= float(part[2]):
			return false
	return true


## The mean UPS from `from_ago` s ago to `to_ago` s ago, by the samples next before each (0: no such stretch).
func _rate_between(from_ago: float, to_ago: float) -> float:
	var a := -1
	var b := -1
	for j in range(_samples.size() - 1, -1, -1):
		var ago := _clock - float(_samples[j][0])
		if b < 0 and ago >= to_ago - 0.15:
			b = j
		if ago >= from_ago - 0.15:
			a = j
			break
	if a < 0 or b <= a:
		return 0.0
	return (int(_samples[b][1]) - int(_samples[a][1])) / (float(_samples[b][0]) - float(_samples[a][0]))


## A step that shows on the belts: their distances, their cap, and the rate levels that leave holes.
func _belt_step(i: int) -> bool:
	var knob: String = steps[i][0]
	return knob == "near" or knob == "far" or knob == "updates" or (knob == "rate" and int(steps[i][1]) >= 2)


## Takes step `take` (-1: none), on trial, and gives back `drop` (-1: none), as one change.
func _take(take: int, drop: int, why: String) -> void:
	var before := _held_values()
	var was := level
	# (the time before it that was low: a dip just begun has good seconds further back)
	_trial_before = _spread(clampf(maxf(_low_for, _slow), 3.0, FAST_JUDGE))
	_before_max = _range.y
	if drop >= 0:
		_active[drop] = false
	if take >= 0:
		_active[take] = true
	_trial = take
	_batch = []
	_fast_changed(before, why, was)


func _give_back() -> void:
	var before := _held_values()
	var was := level
	if not _batch.is_empty():
		_fails = maxi(0, _fails - 1)  # the last one held: bolder again
	var want := maxi(1, ceili(level / 2.0) >> _fails)
	var only_quick := true
	for i in steps.size():
		only_quick = only_quick and (not _active[i] or _quick_step(i))
	if only_quick and _fails == 0:
		want = level  # (the cheap steps of a dip come back together)
	var given := 0
	_batch = []
	var held := before
	for i in range(steps.size() - 1, -1, -1):
		if given >= want:
			break
		if not _active[i]:
			continue
		_active[i] = false
		_batch.append(i)
		_rebuild_caps()
		var now := _held_values()
		if _held_differs(held, now):
			given += 1
		held = now
	_batch_at = _clock
	_trial = -1
	_fast_changed(before, "back at 60 for %d s" % roundi(_high_for), was)


func _retake() -> void:
	var before := _held_values()
	var was := level
	for i: int in _batch:
		_active[i] = true
	_batch = []
	_trial = -1
	_fails = mini(_fails + 1, 4)
	_fail_at = _clock
	_up_after = _clock + minf(FAST_WAIT * pow(2.0, _fails - 1), FAST_WAIT_MAX)
	_fast_changed(before, "giving it back brought the dip back, game at %.1f UPS" % ups, was)


func _fast_changed(before: Dictionary, why: String, was: int) -> void:
	_rebuild_caps()
	_log_held(before, why, was)
	_since_step = 0.0
	_low_for = 0.0
	_high_for = 0.0
	changed.emit()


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
	steps = ladder(belts_last, governor_v2, recover_fast)
	_forget_fast()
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


## The game stood still (the Esc menu): the speed is measured anew.
func measure_afresh() -> void:
	_samples.clear()
	_fast_samples.clear()
	_ready_for = 0.0
	_low_for = 0.0
	_high_for = 0.0
	ups = 0.0


## Everything back to the player's settings (switched off, or another world: `why`, for the log).
func reset(why := "Hold 60 UPS off") -> void:
	_samples.clear()
	_fast_samples.clear()
	_ready_for = 0.0
	_low_for = 0.0
	_high_for = 0.0
	_hold_up = HOLD_UP
	_no_gain_until = -1e9
	_last_up = -1e9
	_ups_before = 0.0
	_forget_fast()
	ups = 0.0
	_load_done_once = false
	budget = BUDGET_DEFAULT
	_budget_sent = -1
	PerfLog.restore("budget", "budget", why)
	if level != 0 or not _caps.is_empty():
		var before := _held_values()
		var was := level
		level = 0
		_active = _empty_active(steps.size())
		_caps = {}
		_log_held(before, why, was)
		changed.emit()


## How far from the focus the ground on screen reaches, in tiles (main.gd, each frame; 0: not known). True when a belt
## distance held back changed with it. Rounded up to BELT_FLOOR_STEP, and taken back only once it is two of those less,
## so a camera that moves a little doesn't change the distance all the time.
func set_view_reach(reach: float) -> bool:
	var want := 0.0
	if belt_floor_on and reach > 0.0:
		want = minf(maxf(ceilf((reach + BELT_FLOOR_AHEAD) / BELT_FLOOR_STEP) * BELT_FLOOR_STEP, belt_floor_least), BELT_FLOOR_MAX)
	if want == belt_floor or (want > 0.0 and want < belt_floor and belt_floor - want < 2.0 * BELT_FLOOR_STEP):
		return false
	var before := [_floored("near"), _floored("far")]
	belt_floor = want
	return before != [_floored("near"), _floored("far")]


## A step's value for the knob, the belts' distances not under the floor; without `value` the one held now (-1: none).
func _floored(knob: String, value: Variant = null) -> float:
	if value == null:
		if not _caps.has(knob):
			return -1.0
		value = _caps[knob]
	return maxf(float(value), belt_floor) if knob == "near" or knob == "far" else float(value)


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
	var cap := _floored(knob)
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
		var v := _floored(knob)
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
	if Bridge.quiet_expected("game menu"):
		return  # (menu_pause.gd: the game standing still isn't a slow one)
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
	if short_pause:
		_skip_pause(tick, delta)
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
	if recover_fast:
		_high_for = _high_for + delta if ups >= FAST_UP_AT else 0.0
		_judge_fast(ups < low_thresh or pin_low, delta)
		return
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


## Takes a standstill that has just ended out of the readings (--governor-short-pause): what came before it moves up to it.
func _skip_pause(tick: int, delta: float) -> void:
	_still += delta
	if tick == _still_tick:
		return
	var ran := float(tick - _still_tick) / 60.0
	var lost := _still - ran
	if _still_tick >= 0 and tick > _still_tick and lost >= PAUSE_LEAST and _clock - _pause_at >= PAUSE_AGAIN:
		_pause_at = _clock
		for sample: Array in _samples + _fast_samples:
			sample[0] = minf(float(sample[0]) + lost, _clock - ran)
		_samples.append([_clock, tick])  # (so that a stop from here on is seen as one)
	_still = 0.0
	_still_tick = tick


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
	_log_bridge()
	Bridge.send({"t": "ups", "u": int(round(ups * 10.0)), "ul": int(round(ups_long * 10.0)),
		"ld": 1 if _not_judging() else 0, "h": 1 if enabled else 0})


## The bridge governs and has steps left: the client-only knobs wait, and so does the "no gain" test.
func _bridge_not_at_last() -> bool:
	var gv := gv_values()
	return not gv.is_empty() and int(gv[0]) < int(gv[1])


## While the bridge governs: gives back the newest step in a knob it covers (one that changes something).
func _release_bridge() -> void:
	var before := _held_values()
	var was := level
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
	_log_held(before, "the server holds 60 UPS", was)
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
	if (_budget_for < BUDGET_EVERY or _still > 0.0) and _budget_sent >= 0:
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
	if secs < BUDGET_FAST_WINDOW or _still > 0.0:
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
		if recover_fast and _skip.has(i) and _clock < float(_skip[i][0]):
			continue  # it bought nothing not long ago
		if recover_fast and steps[i][0] == "rate" and int(steps[i][1]) >= 2 and not _active.has(true):
			continue  # holes in belts are no price for a try: only once another step has helped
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
	var was := level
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
	_log_held(before, why, was)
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
			now = limit_with(knob, now, _floored(knob, steps[j][1]))
	return absf(limit_with(knob, now, _floored(knob, steps[i][1])) - now) > 0.001


## Each knob's value under the steps taken now, for the player's settings (the performance log's from and to:
## an add-on's lighter updates and full detail are not the governor's holds).
func _held_values() -> Dictionary:
	var out := {}
	for st: Array in steps:
		var knob: String = st[0]
		if out.has(knob) or (knob == "updates" and not updates_steps):
			continue
		var mine := _player(knob)
		out[knob] = limit_with(knob, mine, _floored(knob)) if _caps.has(knob) else mine
	return out


## The performance log (perf_log.gd, the HUD's warning icon): one entry per knob whose value changed, a
## knob back at the player's own value restored. And one line in the log for the step (`was`: the level before it), which
## a speed test reads (tools/bench/governor_log.py). Steps are PAUSE_DOWN_FAR_V2 apart at least, so the lines are rare.
func _log_held(before: Dictionary, why: String, was: int) -> void:
	var after := _held_values()
	var bits: Array = []
	for knob: String in after:
		var old := float(before.get(knob, after[knob]))
		var now := float(after[knob])
		if absf(now - old) < 0.001:
			continue
		bits.append(LABELS[knob] % (_knob_text(knob, old) + " -> " + _knob_text(knob, now)))
		if absf(now - _player(knob)) < 0.001:
			PerfLog.restore("ups", knob, why)
		else:
			PerfLog.note("ups", knob, LABELS[knob], _knob_text(knob, old), _knob_text(knob, now), why)
	if was != level:
		_log_line("step %d -> %d of %d" % [was, level, steps.size()], bits, why)


## `[governor] 83.4 s: step 1 -> 2 of 19 (minimap refreshes 1 -> 2× apart): game at 55.2 UPS for 2 s`, the seconds
## since the client started. `last_line`: for the tests.
var last_line := ""


func _log_line(step: String, bits: Array, why: String) -> void:
	last_line = "[governor] %.1f s: %s (%s): %s" % [Time.get_ticks_msec() / 1000.0, step,
		", ".join(bits) if not bits.is_empty() else "no setting changed", why]
	print(last_line)


## The bridge's own steps (its `gv`), looked at once a second (_report): they hold back what this client is sent.
var _gv_logged := [0, 0, 0, 0, 0, 0]


func _log_bridge() -> void:
	if Time.get_ticks_msec() - Bridge.work_budget_msec >= GV_FRESH_MSEC:
		return  # nothing heard: not known, the last stands
	var gv := gv_values()
	if gv.is_empty():
		gv = [0, _gv_logged[1], 0, 0, 0, 0]  # it no longer governs this client
	if gv[0] == _gv_logged[0]:
		return
	var bits: Array = []
	var knobs := ["rate", "entity", "far", "updates"]
	for i in knobs.size():
		var a := int(_gv_logged[i + 2])
		var b := int(gv[i + 2])
		if a != b:
			var none := "0" if i == 0 else "no limit"
			bits.append(LABELS[knobs[i]] % ("%s -> %s" % [str(a) if a > 0 else none, str(b) if b > 0 else none]))
	_log_line("server step %d -> %d of %d" % [_gv_logged[0], gv[0], gv[1]], bits,
		"the server holds 60 UPS, game at %.1f UPS here" % ups if ups > 0.0 else "the server holds 60 UPS")
	_gv_logged = gv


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
