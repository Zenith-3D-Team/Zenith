extends RefCounted
## The main thread's sliced work (messages, chunk builds, terrain, models, clutter, far lanes,
## wires, far merging...) asks here how long it may run this frame (grant) and says what it used
## and how much it still has queued (spent).
## Backed by FrameBudgetNative (client/native/belt_sim/src/frame_budget_native.cpp).

const Switches := preload("res://scripts/switches.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

const NATIVE_CLASS := &"FrameBudgetNative"

## [priority (lower first), the system's own slice in µs (its old constant, and its most from the
## pool), its floor: what it gets whenever it asks, pool or deadline (the near work always moves:
## the old code did at least one message, one build, one chunk freed a frame)].
const SYSTEMS := {
	&"messages": [0, 4000, 1000],  # bridge.gd: messages handled (they feed everything else)
	&"states": [1, 2000, 300],  # world.gd: machines' states (`st`) applied, a busy base's 1,600 in 10-25 ms
	&"terrain": [1, 3000, 500],  # world.gd: finished terrain meshes put in (holes in the ground)
	&"blueprint": [1, 3000, 1000],  # blueprint_preview.gd: a held blueprint laid out and checked at the cursor
	&"build": [2, 6000, 1500],  # world.gd: chunks' buildings built, nearest first
	&"hydrate": [2, 2500, 500],  # world.gd: chunks replayed from the disk cache, a step at a time (--optimistic-slice)
	&"models": [3, 4000, 500],  # model_library.gd: models made on workers finished here
	&"unload": [4, 2500, 800],  # world.gd: unloaded chunks taken apart
	&"shadows": [5, 1000, 300],  # world.gd: chunks' shadow tiers set
	&"lods": [5, 2000, 600],  # world.gd: chunks' levels of detail looked at, band by band
	&"belt_lods": [5, 800, 0],  # belt_lods.gd: belt stand-ins checked across tracked chunks
	&"pick": [5, 1500, 0],  # world.gd: the index of what is under the mouse
	&"decoratives": [6, 3000, 0],  # decoratives.gd: clutter built on workers put in
	&"cliff_wall": [6, 1500, 0],  # cliff_wall.gd: chunks' generated cliff walls put in (--cliff-wall=on)
	&"lanes": [6, 2000, 0],  # belt_lanes.gd: far belt icons put in
	&"effects": [6, 1500, 500],  # what stands or lies there for its looks, sharing one slice (effects() below)
	&"wires": [7, 1500, 0],  # wires.gd: chunks' wires drawn again
	&"pipelines": [6, 2000, 300],  # pipeline_marks.gd: fluid pipelines found for their visualization (N9)
	&"far_decide": [7, 1000, 0],  # far_chunks.gd: annulus far/coarse visibility diff & slice
	&"far_collect": [8, 1000, 0],  # far_chunks.gd: far chunks' entities gathered for merging
	&"far_install": [8, 1500, 0],  # far_chunks.gd: finished merges put in
	&"lod_install": [8, 1200, 0],  # distant_horizon.gd: finished LOD section meshes put in
	&"anim_migrate": [9, 300, 0],  # anim.gd: groups moved onto the newer clock
	&"mover_migrate": [9, 300, 0],  # mover_records.gd: the same for movers' records
}

## The frame the sliced work aims for when no FPS cap says otherwise.
const TARGET_USEC := 16667
## What the frame needs besides the sliced work and the other scripts: the renderer's CPU side, the
## UI canvas, deferred calls (docs/PERFORMANCE-AUDIT.md: about 5 ms on the owner's save).
const RESERVE_USEC := 5000
## The pool is what is left under the target after the frame's other work, within these.
const POOL_MIN := 3000
const POOL_MAX := 6000
## Standing (no work in the higher systems) the pool may grow to this, so a backlog drains fast.
const POOL_IDLE := 10000
## The near systems (priority up to NEAR_PRIORITY) leave this much of the pool to the rest while
## any of those has work waiting, so far clutter, lanes, wires and merging keep moving while the
## character walks (and new chunks always wait).
const NEAR_PRIORITY := 3
const LOW_RESERVE := 1000
const STARVE_FRAMES := 20
const MIN_SLICE := 500
## A slice that ran this far past what it was granted counts as an overrun.
const OVERRUN_SLACK := 1000

const BELTS_FIRST := {&"lanes": [0, 2000, 500]}
const FAR_URGENT := [2, 2000, 600]
const REDUCERS := {&"lods": 600, &"belt_lods": 300, &"shadows": 300, &"far_decide": 400, &"far_collect": 400, &"far_install": 400}
const REDUCE_TOTAL := 2500
const FLOOR_TOTAL_MAX := 3500
const REDUCER_RESERVE_MIN := 1500
const ITEM_EMA := 0.1
const JOINT_USEC := 3500
const JOINT_FLOORS := {&"messages": 1000, &"build": 500}
const BOOST_TARGET_USEC := 50000
const BOOST := 6
## effects(): one that waited this many frames for a turn gets EFFECTS_LEAST whatever is left, one of them a frame.
const EFFECTS_PATIENCE := 4
const EFFECTS_LEAST := 500
## What puts the world there gets at least this part of a frame when LATE_FRAMES frames in a row took longer than
## LATE_USEC. All that is late already shares the floors above, so building had half a millisecond of a frame of 300,
## a chunk took a quarter of a minute, and no more were asked for before the first were drawn: the world stayed empty.
## At 20 frames a second and more this changes nothing. --late-frame-share=off: the floors alone, as before.
const LATE_USEC := 50000
const LATE_FRAMES := 4
const LATE_SHARE := {&"messages": 0.08, &"build": 0.08, &"models": 0.04, &"terrain": 0.02, &"hydrate": 0.02}
static var late_share := Switches.on("--late-frame-share")
## World_due: the view hasn't been filled once yet, or the chunks round the focus are missing (world.gd _view_due). No
## steady picture to keep then, so while frames take over DUE_USEC on average these get their own whole slice (SYSTEMS)
## in each, as on a PC that keeps up: a graphics card compiling for a minute (frames of 34-88 ms) left building 0.6 ms.
const DUE_USEC := 25000
const DUE: Array[StringName] = [&"messages", &"build", &"models", &"terrain", &"hydrate"]
static var world_due := false
static var _late_frame := -1  # the frame the lengths go up to
static var _late_began := 0
static var _late_lengths := PackedInt64Array()  # µs, the last LATE_FRAMES frames

static var _native: RefCounted = null


static func native() -> RefCounted:
	if _native == null:
		NativeLibrary.ensure()
		var inst: Variant = ClassDB.instantiate(NATIVE_CLASS)
		_native = inst
		_init_native(_native)
	return _native


static func _init_native(n: RefCounted) -> void:
	n.far_priority_boost = not Switches.has("--far-priority=legacy")
	n.hard_cap = Switches.on("--budget-hard-cap")
	n.reduce_floors = Switches.on("--unload-fast")
	n.floor_cap = Switches.on("--budget-floor-cap")
	n.spent_aware = Switches.on("--budget-spent")
	n.predict = Switches.on("--budget-predict")
	n.stream_joint = Switches.on("--stream-joint")
	n.measure_frame = not Switches.has("--frame-budget-measure=godot")
	for arg in Switches.args():
		if arg.begins_with("--frame-budget="):
			n.shared = arg.get_slice("=", 1) != "separate"
		elif arg.begins_with("--frame-budget-belts="):
			n.belts_first = arg.get_slice("=", 1) != "off"
		elif arg.begins_with("--budget-hard-cap="):
			n.hard_cap = arg.get_slice("=", 1) != "off"
		elif arg.begins_with("--budget-floor-cap="):
			n.floor_cap = arg.get_slice("=", 1) != "off"


static var shared: bool:
	get:
		return native().shared
	set(v):
		native().shared = v

static var belts_first: bool:
	get:
		return native().belts_first
	set(v):
		native().belts_first = v

static var far_priority_boost: bool:
	get:
		return native().far_priority_boost
	set(v):
		native().far_priority_boost = v

static var far_urgent: bool:
	get:
		return native().far_urgent
	set(v):
		native().far_urgent = v

static var hard_cap: bool:
	get:
		return native().hard_cap
	set(v):
		native().hard_cap = v

static var reduce_floors: bool:
	get:
		return native().reduce_floors
	set(v):
		native().reduce_floors = v

static var floor_cap: bool:
	get:
		return native().floor_cap
	set(v):
		native().floor_cap = v

static var spent_aware: bool:
	get:
		return native().spent_aware
	set(v):
		native().spent_aware = v

static var predict: bool:
	get:
		return native().predict
	set(v):
		native().predict = v

static var stream_joint: bool:
	get:
		return native().stream_joint
	set(v):
		native().stream_joint = v

static var boost: bool:
	get:
		return native().boost
	set(v):
		native().boost = v

static var test_no_deadline: bool:
	get:
		return native().test_no_deadline
	set(v):
		native().test_no_deadline = v

static var measure_frame: bool:
	get:
		return native().measure_frame
	set(v):
		native().measure_frame = v

static var test_spent_other_usec: int:
	get:
		return native().test_spent_other_usec
	set(v):
		native().test_spent_other_usec = v

static var test_other_usec: int:
	get:
		return native().test_other_usec
	set(v):
		native().test_other_usec = v

static var pool: int:
	get:
		return native().pool
	set(v):
		native().pool = v

static var used_total: int:
	get:
		return native().used_total
	set(v):
		native().used_total = v

static var other_usec: int:
	get:
		return native().other_usec
	set(v):
		native().other_usec = v

static var _other_ema: float:
	get:
		return native().other_ema
	set(v):
		native().other_ema = v

static var _frame: int:
	get:
		return native().frame
	set(v):
		native().frame = v

static var _frame_start: int:
	get:
		return native().frame_start
	set(v):
		native().frame_start = v

static var _end_frame: int:
	get:
		return native().end_frame
	set(v):
		native().end_frame = v

static var _end_usec: int:
	get:
		return native().end_usec
	set(v):
		native().end_usec = v

static var _item_ema: Dictionary:
	get:
		return native().item_ema
	set(v):
		native().item_ema = v

static var used: Dictionary:
	get:
		return native().get_used()

static var granted: Dictionary:
	get:
		return native().get_granted()

static var queued: Dictionary:
	get:
		return native().get_queued()

static var overruns: Dictionary:
	get:
		return native().get_overruns()

static var catchups: Dictionary:
	get:
		return native().get_catchups()

static var joint_clipped: Dictionary:
	get:
		return native().get_joint_clipped()


## The frame's scripts are done (world.gd's FrameEnd node, last of all to process).
static func frame_end() -> void:
	native().frame_end()


## (job lockstep, a --belt-replay of a recording; bridge.gd sets it) Every system does all it has each frame, whatever the time: with
## slices of wall time a message was handled a frame or more earlier or later in each replay, and the clocks and belts after it differed.
static var whole := false
const WHOLE_USEC := 60000000


## How long `system` may run now, in µs. 0: nothing this frame (it does nothing, not even one item).
static func grant(system: StringName, scale := 1, behind := false) -> int:
	if whole:
		return WHOLE_USEC
	var got: int = native().grant(system, scale, behind)
	if late_share:
		_late_roll()
		if LATE_SHARE.has(system):
			got = maxi(got, int(late_usec() * float(LATE_SHARE[system])))
		if world_due and system in DUE and _late_mean() > DUE_USEC:
			got = maxi(got, int(SYSTEMS[system][1]) * (2 if behind else 1))  # (behind: thousands wait after a long frame)
	return got


static func _late_roll() -> void:
	var f := Engine.get_process_frames()
	if f == _late_frame:
		return
	var now := Time.get_ticks_usec()
	if _late_frame >= 0:
		late_note(now - _late_began)
	_late_frame = f
	_late_began = now


## A frame took `usec` µs.
static func late_note(usec: int) -> void:
	_late_lengths.append(usec)
	if _late_lengths.size() > LATE_FRAMES:
		_late_lengths.remove_at(0)


## The shortest of the last LATE_FRAMES frames when all of them were late (one long frame alone is a hitch), else 0.
static func late_usec() -> int:
	if _late_lengths.size() < LATE_FRAMES:
		return 0
	var least := _late_lengths[0]
	for n in _late_lengths:
		least = mini(least, n)
	return least if least > LATE_USEC else 0


static func _late_mean() -> int:
	var sum := 0
	for n in _late_lengths:
		sum += n
	return sum / LATE_FRAMES if _late_lengths.size() == LATE_FRAMES else 0


## (--stream-joint) Whether `system`, its grant clipped by the joint allowance this frame, should leave a new item of
## typical cost `est` µs for a later frame although it has done none yet (`allow` µs granted, `start` its slice's start).
static func joint_defer(system: StringName, start: int, allow: int, est: int) -> bool:
	return native().joint_defer(system, start, allow, est)


## (--stream-joint) `system` started an item this frame (its deferral run ends).
static func joint_went(system: StringName) -> void:
	native().joint_went(system)


## Before another item of a sliced system's queue: what one of them typically costs.
static func item_est(system: StringName, kind := "") -> int:
	return native().item_est(system, kind)


## An item of `system` (of `kind`) took `usec` µs.
static func note_item(system: StringName, usec: int, kind := "") -> void:
	native().note_item(system, usec, kind)


## Whether a slice that began at `start` with `allow` µs and has done `done` items may start another of `est` µs.
static func fits(start: int, allow: int, done: int, est: int) -> bool:
	if whole:
		return true
	return native().fits(start, allow, done, est)


## `system` ran for `usec` µs and has `waiting` left (0 when its queue is empty).
static func spent(system: StringName, usec: int, waiting: int) -> void:
	native().spent(system, usec, waiting)


## Only the work waiting changed (a system with nothing to do this frame).
static func waiting(system: StringName, n: int) -> void:
	native().waiting(system, n)


## This frame's books for --stutter-probe: {system: [µs used, µs granted, waiting]}, and "pool".
static func snapshot() -> Dictionary:
	return native().snapshot()


# The new effects: told corpses (told_remains.gd), glow pictures (glow_layers.gd), standing effects (standing_fx.gd),
# new health bars (combat.gd) and the chunks read again for beacons' lights (beacon_lights.gd), combinators' displays
# (combinator_displays.gd) and signals' and machines' lamps (signal_lights.gd) share the slice `effects`, each frame evenly among those that have something waiting.
static var _fx_frame := -1
static var _fx_left := 0  # µs of the slice not used yet this frame
static var _fx_waiting := {}  # who -> items waiting
static var _fx_asked := {}  # who -> true: has asked this frame
static var _fx_dry := {}  # who -> frames in a row without a turn
static var _fx_lent := false  # one got EFFECTS_LEAST this frame


## How long `who` may work off its `items` this frame, in µs; 0: not now. To be asked every frame (0 items: nothing waits),
## and told of afterwards (effects_spent). None waits longer than EFFECTS_PATIENCE frames, and one more for each other that waits
## as long: whoever has waited longest goes first.
static func effects(who: StringName, items: int) -> int:
	if items <= 0:
		if _fx_waiting.erase(who):
			_fx_dry.erase(who)
			native().waiting(&"effects", _fx_sum())
		return 0
	_fx_roll()
	_fx_waiting[who] = items
	_fx_asked[who] = true
	var share := _fx_left
	if share > 0:
		var sharing := 1
		for other: StringName in _fx_waiting:
			if not _fx_asked.has(other):
				sharing += 1
		_fx_dry.erase(who)
		return maxi(share / sharing, 1)
	native().waiting(&"effects", _fx_sum())
	var dry := int(_fx_dry.get(who, 0)) + 1
	if dry >= EFFECTS_PATIENCE and not _fx_lent and _fx_longest(who, dry):
		_fx_lent = true
		_fx_dry.erase(who)
		return EFFECTS_LEAST
	_fx_dry[who] = dry
	return 0


## Whether none of the others has waited longer than `who`, `dry` frames now: else the first few to ask would have every turn.
static func _fx_longest(who: StringName, dry: int) -> bool:
	for other: StringName in _fx_dry:
		if other != who and int(_fx_dry[other]) + (0 if _fx_asked.has(other) else 1) > dry:
			return false
	return true


## `who` ran for `usec` µs and has `items` left.
static func effects_spent(who: StringName, usec: int, items: int) -> void:
	_fx_left -= usec
	if items > 0:
		_fx_waiting[who] = items
	else:
		_fx_waiting.erase(who)
	native().spent(&"effects", usec, _fx_sum())


static func _fx_sum() -> int:
	var sum := 0
	for n: int in _fx_waiting.values():
		sum += n
	return sum


static func _fx_roll() -> void:
	var f := Engine.get_process_frames()
	if f == _fx_frame:
		return
	_fx_frame = f
	for who: StringName in _fx_waiting.keys():
		if not _fx_asked.has(who):
			_fx_waiting.erase(who)  # it no longer asks (its node is gone)
			_fx_dry.erase(who)
	_fx_asked.clear()
	_fx_lent = false
	_fx_left = grant(&"effects")
	if _fx_left <= 0 and not granted.has(&"effects"):
		_fx_left = int(SYSTEMS[&"effects"][1])  # a library from before this system


## For tests that step their own "frames" inside one engine frame: the next grant starts a new frame.
static func test_next_frame() -> void:
	_fx_frame = -1
	native().test_next_frame()


## For tests: everything back to its start.
static func reset() -> void:
	_late_lengths.clear()
	_late_frame = -1
	world_due = false
	_fx_frame = -1
	_fx_waiting.clear()
	_fx_asked.clear()
	_fx_dry.clear()
	native().reset()
