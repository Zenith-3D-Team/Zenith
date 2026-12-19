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


## How long `system` may run now, in µs. 0: nothing this frame (it does nothing, not even one item).
static func grant(system: StringName, scale := 1, behind := false) -> int:
	return native().grant(system, scale, behind)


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


## For tests that step their own "frames" inside one engine frame: the next grant starts a new frame.
static func test_next_frame() -> void:
	native().test_next_frame()


## For tests: everything back to its start.
static func reset() -> void:
	native().reset()
