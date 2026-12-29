extends Node3D
## Items on belts near the camera, run here by Factorio's own belt rules (docs/BELT-SIM-PLAN.md).
## The bridge (belt_sim.lua, `bs`; our hello says `bs`) sends each lane once with its items (`lm`
## meta, `sl` items read on a tick) and afterwards only the lanes something outside the belts
## changed (inserters, drills, splitters, the square's edge, builds), drift checks (`pc`) for the
## rest, belts switched off by circuits (`of`) and lanes no longer sent (`dl`). belt_sim.gd (or its
## C++ twin, when the extension is loaded: the same API) simulates every lane tick by tick from
## that, and says only when an item's motion changes; each change is one record for the GPU.
## (A bridge from before `bs` sends `bi` instead, which this ignores: no items are drawn near.)
##
## A record (belt_records.gd) is where an item is at t0 and where it gets to by t1: in a straight
## line along its lane and the straight lanes ahead of one speed (`run`), else along its lanes'
## points in the paths' texture (curves, undergrounds: hidden where it is under the ground, or still
## behind its lane's back), as far as its motion lasts (`reach`) or MAX_POINTS points; such a record
## is made again from where it is a little before it ends (Item.renew, Job.lead), across where it
## ends, so the next record is there before it is needed. An item going on along a straight run, or
## standing, writes nothing.
##
## The simulation is stepped to where the drawn clock will be when a job's result is drawn and a
## tick on (AHEAD; items are drawn one update behind the game, and `sl` lanes read on later ticks are
## applied when it gets there); what it says happens after the drawn tick waits for the next job, so a
## record starts at or before the drawn clock and nothing shows early.
##
## Splitters' turns can't be read from the game: the simulation learns them from the first
## crossings the bridge reports (a splitter's lanes are watched: the items an output lane is sent
## with tell it where they went, belt_sim.gd's oracle); until then a turn starts at its first output,
## and the bridge sends the output lanes again when they differ.
##
## The hand-over to the far lane icons (belt_lanes.gd) never leaves a belt bare (owner): an item on a
## lane dropped from the square stays, standing, until its chunk's far icons are made (at most
## KEEP_UPDATES jobs), and those icons stay hidden while it does; both change in the frame the job's
## result is drawn, as does the square the icons are hidden in (bs fx, fy, fr).
##
## A stack (a stack inserter puts up to 4 items in one place on a belt) is drawn as a pile: the item
## and up to three copies, each a step higher (the kind's pile_step()) and turned PILE_TURN more, each
## in a slot of its own. Only the item has a record of its motion; a copy's record points at it (texel
## 3) and holds the copy's own turn, written once when the copy is placed, and the shader lifts the
## copy by its step k: a pile that moves costs one record, not four.
##
## The work (decoding, simulating, writing records) runs on a worker thread (Job), on State only the
## job touches while it runs. The main thread queues messages, starts a job, uploads the record
## pages it wrote and gives the kinds' sizes to the MultiMeshes; every frame it only sets the clock.

const RtMarks := preload("res://scripts/debug/rt_marks.gd")
const BeltClockMargin := preload("res://scripts/world/belt_clock_margin.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")
const ItemCards := preload("res://scripts/world/item_cards.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const ModelPacks := preload("res://scripts/world/model_packs.gd")
const GameClock := preload("res://scripts/world/game_clock.gd")
const InserterArms := preload("res://scripts/world/inserter_arms.gd")
const MomentHold := preload("res://scripts/world/moment_hold.gd")
const BeltMv := preload("res://scripts/world/belt_mv.gd")
const BeltTruthLog := preload("res://scripts/world/belt_truth_log.gd")
const BeltBlur := preload("res://scripts/world/belt_blur.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const BeltPaths := preload("res://scripts/world/belt_paths.gd")
const BeltRecords := preload("res://scripts/world/belt_records.gd")
const BeltSim := preload("res://scripts/world/belt_sim.gd")
const Wire := preload("res://scripts/util/wire.gd")
const WireDecode := preload("res://scripts/net/wire_decode.gd")
const ViewPriority := preload("res://scripts/world/view_priority.gd")
const GroundHeight := preload("res://scripts/world/ground_height.gd")
const ModelLods := preload("res://scripts/world/model_lods.gd")
const BeltLattice := preload("res://scripts/world/belt_lattice.gd")
const LaneInset := preload("res://scripts/world/belt_lane_inset.gd")
const Probing := preload("res://scripts/debug/probing.gd")
const ReplayHash := preload("res://scripts/debug/replay_hash.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const MainCores := preload("res://scripts/main_cores.gd")
const PickUp := preload("res://scripts/world/pick_up.gd")
const Switches := preload("res://scripts/switches.gd")
const BeltGroups := preload("res://scripts/world/belt_groups.gd")
const BeltSched := preload("res://scripts/world/belt_sched.gd")
const BeltVerifyStats := preload("res://scripts/world/belt_verify_stats.gd")
const BeltVerifyHud := preload("res://scripts/debug/belt_verify_hud.gd")
const BeltPredict := preload("res://scripts/world/belt_predict.gd")
const BeltV2 := preload("res://scripts/world/belt_v2_adapter.gd")
const BeltLinesDraw := preload("res://scripts/world/belt_lines_draw.gd")

## The C++ simulation's class (the same API as belt_sim.gd), used when its extension is loaded.
const NATIVE_SIM := "BeltSimNative"
## The C++ records' side of a job (Job._apply_changes to _write; belt_draw_native.cpp), used with the
## C++ simulation when loaded and --belt-draw-native isn't off: the same records as the GDScript path
## (tools/belt_draw_diff.py), at a fraction of the cost (a job at -62,-26 took about a second in GDScript,
## 80% of it planning and writing 60-100k records).
const NATIVE_DRAW := "BeltDrawNative"
## The most a job's lead (Job.lead) is, in ticks: a busy client's jobs (every 30 ticks) had their lead held at 8, so an
## item whose record ended before the next job (a straight run's end at a curve, a curve's exit) stood there up to 22
## ticks and jumped on (the owner's ring, tools/belt_ring.py: 20 jumps a second, 73% of the curve's items off their
## place). --belt-draw-lead-max=8: as before.
const LEAD_LONG := 32.0
const LEAD_OLD := 8.0
static var lead_max := LEAD_LONG
## --belt-clock-smooth=off: restore unsmoothed _margin/_job_ticks/job.lead & GameClock rate/steer.
static var clock_smooth := true
## --belt-clock-margin=smooth|old: the drawn clock's margin behind the game (belt_clock_margin.gd). smooth: jobs timed
## where they end, `want` from a slow 90th percentile, gentle rises (no half-speed frame on a job that spills into a
## second frame); old: as before. Live in the debug menu's Belt verification (clock_margin).
static var clock_margin_smooth := false
## (--belt-draw-lattice-native) The lattice (belt_lattice.gd) in C++, in the same library.
const NATIVE_LATTICE := "BeltLatticeNative"
## Just above a placeholder belt (0.15 tall), when there is no belt model.
const PLACEHOLDER_HEIGHT := 0.16
## Neighbouring items' cards overlap; at one height they fought over every pixel they share. Each item
## sits a step higher or lower by its id, so an overlap always resolves the same way.
const LAYER_STEP := 0.006
const LAYERS := 4
## Ticks behind one gap behind the game's clock items are drawn at, for messages a frame or two late,
## and for the job that works an update out (the margin grows to the ticks jobs take).
const DRAW_MARGIN := 2.0
const JOB_MARGIN_MAX := 30.0
static var margin_jobs := 1.5
## --inserter-handoff-margin=N (0): with the hand-off, the drawn clock is held N jobs' ticks further behind
## the game, so the job that learns of a take (its event comes a tick or two after it) is drawn before the
## take's tick and the item leaves the belt as the hand closes, not a job later.
static var handoff_margin := 0.0
## --belt-draw-margin=N: the most ticks the drawn clock is held behind the game's for the jobs (the
## margin grows to 1.5 jobs' ticks). 30 as before: a job longer than 20 ticks (a third of a second
## at 60 UPS; -62,-26's take about a second) then ends past the drawn clock, and its records are
## drawn stale, items standing at their ends while the game's go on. 120 (the default): two seconds
## behind at most, the records still fresh when drawn.
static var margin_max := 120.0
## --belt-draw-lead-lag=N (60): the most ticks the drawn clock is held further behind the game than before so
## the simulation's lead covers the job gap (Job.ahead_auto); 0: the lag as before (the lead then only as far
## as the newest update allows, about half a job's ticks). It needs about half a job's ticks and 7 more.
static var lead_lag := 60.0
## --belt-job-high=off: the job goes to the worker pool as a low-priority task, as before. On (the
## default): a high-priority one. Godot gives low-priority tasks a share of the threads (0.3: one on a
## 4-thread PC), which the belt job shares with models' levels of detail, decoratives, terrain and far
## chunks; queued behind them (main's heavier levels of detail and decoratives), a job's result came
## about twice its own time late, the next stepped more ticks, and the drawn clock sat 120 ticks behind.
static var job_high := true
## --belt-job=pool: run belt jobs on Godot's WorkerThreadPool (as before). On (the default): a dedicated
## worker thread with a semaphore so terrain/LOD/model pool tasks never stall belt jobs on laps.
static var job_thread := true
## Tiles from the camera to the items' square within which item models cast shadows, by Settings >
## Graphics > Shadows (sun_shadows.gd QUALITY "items": Low 0, Medium 30, High 45, Ultra 60). It was a
## fixed 16, so items lost their shadows a step out from the closest zoom; now they keep them at the
## default zoom (about 30) from Medium up, a little further on High and Ultra. Past that an item's
## shadow is a pixel or two and every item's triangles go through the shadow pass for it (up to 20,500
## items of about 46 triangles; 0.2.0's 30/45/60/80 had every 3D item cast at the default zoom on Low).
static var shadows_within := 45.0
## Lanes are known this far past the square (an item's line can lead out of it).
const INDEX_MARGIN := 14.0
## The paths' texture: this many points a row, rows a power of two, at most MAX_ROWS (the code in a
## record must stay an exact float).
const PATH_WIDTH := 1024
const MAX_ROWS := 256
## A path's points: this far apart (tiles), at most this many (the code's 64 pieces).
const SPACING := 0.15
const MAX_POINTS := 64
## An item kept outside the square for its chunk's far icons goes after this many jobs anyway.
const KEEP_UPDATES := 40
## (--far-handover=hold) An item kept for its belt's far icon goes after this long anyway (a far round can take this).
const KEEP_HOLD_MSEC := 60000
## (removed_now) A removed belt's lanes are passed over in the bridge's updates this long after (or until its `dl`).
const REMOVED_KEEP_MSEC := 10000
## Items in 3D's cap is worked out again when the square moves, else every this many jobs (a job a frame).
const CAP_EVERY := 30
## (band_sweep) Every item's distance band is looked at again within this many jobs (at least BAND_SWEEP_MIN a job).
const BAND_SWEEP_JOBS := 12
const BAND_SWEEP_MIN := 256
const MAX_STACK := 4
## A pile's copies turn this much more each (ItemCards.turn_for(unique id, copy): one rule for every
## item, lone or piled, near or far, so a pile never changes as it moves).
const PILE_TURN := ItemCards.PILE_TURN
## Tiles past the Items in 3D cap's edge a model stays a model (no flipping at the edge).
const CAP_SLACK := 1.5
## With the camera leading (view_led): Items in 3D's cap is worked out again once the camera has
## moved this far (tiles) or turned this much (the cosine of about 10 degrees) since.
const VIEW_STEP := 6.0
const VIEW_TURN := 0.985
## A finished job's result waits for the drawn clock to reach its fold tick (within FOLD_SLACK
## ticks), at most HOLD_USEC: drawn sooner, its records would start ahead of the clock.
const FOLD_SLACK := 0.25
const MIN_PACE := 0.25
const HOLD_USEC := 400000
## A lane whose drift check failed is asked for again (`bre`) at most this often (ms).
const ASK_AGAIN_MSEC := 3000
## (--belt-sim-side-ask) A lane a side item joined is asked for at most this often.
const SIDE_ASK_MSEC := 250
## (--belt-sim-ask=view) A lane the lattice draws whose count is wrong, at most this often (front, back and
## ids drifting on a full lane are what the lattice ignores: never for those alone); one out of the planned
## view this often at first, doubling to ASK_OUT_MAX_MSEC while it keeps failing.
const ASK_LATTICE_MSEC := 30000
const ASK_OUT_MSEC := 12000
const ASK_OUT_MAX_MSEC := 60000
## A tick (or msec) no clock reaches.
const NEVER := 1 << 62
## (park_lat) How far lattice lanes go on past a ring of them (no end ahead).
const LAT_FAR := 1 << 40
## The counters that walk every slot and item (slots in use, those the lattice's mask hides, parked items
## by why) are taken every this many jobs.
const GAUGE_EVERY := 16
## The simulation is stepped this many ticks past where the drawn clock will be (when the updates
## reach that far): a record is written from the motion the simulation has worked out, and an item's
## motion over a tick is only known once that tick is stepped (a lane read, an item put on or moved
## onto another line get their motion when their line is stepped next), so without it such items were
## drawn from their old records until the next job. Changes that start after the drawn tick wait for
## the next job (State.later): the records they replace hold till then. (Job.ahead: --belt-sim-ahead=N.)
const AHEAD := 24
## (ahead_auto) Ticks past the last job gap the simulation runs ahead of the drawn tick at least.
const AHEAD_MARGIN := 6
## (view) Records are written only for items whose motion can show on screen: within this many tiles
## of the camera's ground view (plus the item's reach); the view it was planned for is kept this much
## wider, so a camera panning a little doesn't plan every parked item again each job; and the ground
## the camera sees is taken to end this far from it (a low camera sees to the horizon).
const VIEW_MARGIN := 4.0
const VIEW_KEEP := 18.0
const VIEW_FAR := 160.0
## --belt-draw-view-ground=off: the view is cut VIEW_FAR along each corner ray, as before. On (the
## default): each ray is followed to the ground however far it goes (up to VIEW_GROUND_FAR) and the view
## is cut to the simulated square instead (no simulated item lies outside it). Zoomed out over -62,-26
## (camera 140 tiles out at 40 degrees) the view cut at 160 tiles ended 31 tiles north of the character
## while the screen showed 112. The belts in between are inside the square, where lane icons are left
## out, so they were drawn empty: the mid-range gap, 6.25% of the game's items on screen within the
## 128-tile belt distance (12.4% at 64-96 tiles, 46% at 96-128), 0.09% with it on.
static var view_ground := true
const VIEW_GROUND_FAR := 4000.0
## --belt-draw-view-lead=on: the job's view stretched ahead of the camera's own motion as far as it goes in two
## jobs' time (the job, and its result's time on screen), VIEW_LEAD_MAX tiles at most. Off (the default): the
## camera's ground view as the job starts, as before. Walking close up at -62,-26 (the camera 12 tiles out, the
## character running some 30 tiles a second, jobs of 0.1-1.3 s) the screen's leading edge ran past the records
## planned for it in two runs of three: 1.65% and 2.37% of the game's items on screen had neither an item nor an
## icon (5.6% of those 32-64 tiles out), 0.02% in the third; on, 0.12% and 0.04%. But on, 14-22% more records
## a job and more counted jumps (32 -> 58, 30 -> 49 a second): left off until the gap is caught again.
static var view_lead := false
const VIEW_LEAD_MAX := 48.0
var _lead_pos := Vector2.ZERO
var _lead_usec := 0
var _lead_vel := Vector2.ZERO
## Ticks a job may step at most: further behind, the simulation jumps ahead and every lane is asked
## for again (Job.run()).
const MAX_BEHIND := 180
## And at most once in this many ticks (asking for every lane again makes the next jobs heavier).
const SKIP_EVERY := 600
## Uids remembered for the splitters' turns (the oracle): cleared past this many.
const ORACLE_MAX := 20000
## (probes) How often reads applied after their tick are reported (Job.stale_reads).
const STALE_REPORT_MSEC := 10000


class _RecordsCompat:
	var base := -1.0
	var rows: int = BeltRecords.SMALL_ROWS if BeltRecords.small else BeltRecords.PAGE_ROWS
	var data := PackedFloat32Array()


class _ItemCompat:
	var _state: State
	var _uid := 0
	var hidden := false
	var slot := -1
	var t_from := 0.0
	var t_to := 0.0
	var from := Vector3.ZERO
	var step := Vector3.ZERO
	var path := PackedFloat32Array()
	var v := 0
	var lane := 0
	var pos := 0
	var t0 := 0
	var reach := 0
	var run := 0
	var renew := 0.0
	var key: int:
		get:
			return int(_state.draw.key_of(_uid)) if _state.draw != null else 0
	var hide_at: float:
		get:
			return float(_state.draw.hide_of(_uid)) if _state.draw != null and _state.draw.has_method("hide_of") else -1.0
		set(v):
			if _state.draw == null:
				return
			var p: Dictionary = _state._last_draw_params.duplicate()
			p["fold"] = float(v)
			p["watch"] = []
			p["watch_all"] = false
			p["dump"] = false
			p["lat_add"] = PackedInt64Array()
			p["lat_del"] = PackedInt64Array()
			_state.draw.run_job({
				"uid": PackedInt64Array(), "item": PackedInt32Array(), "stack": PackedInt32Array(),
				"key": PackedInt64Array(), "pos": PackedInt32Array(), "tick": PackedInt64Array(),
				"speed": PackedInt32Array(), "reach": PackedInt32Array(), "run": PackedInt32Array(),
				"gone": PackedInt64Array(), "gone_tick": PackedInt64Array(), "gone_at": PackedInt32Array(),
				"mismatch": PackedInt64Array(), "now_uid": PackedInt64Array([_uid]),
			}, p)

	func _init(s: State, uid: int) -> void:
		_state = s
		_uid = uid


## Everything the jobs work on. The main thread reads it only while no job runs.
class State:
	var sim: RefCounted
	var items := {}
	var height := PLACEHOLDER_HEIGHT
	var square := Vector3(0.0, 0.0, -1.0)
	var period := 0
	var data_tick := -1  # the newest update's tick
	var _square_tick: int = -1
	var unapplied_lanes := {}  # (--belt-walk-handover) lane keys whose lm arrived before sl snapshot applied
	var square_ticks: Array = []  # (--belt-walk-handover) [tick, Vector3(fx, fy, fr)] history
	var _sl_tick: Dictionary = {}  # lane key -> newest sl at_tick (GDScript BeltSim fallback)
	var loading_ld := false
	var load_start_tick := -1
	var _lane_tick: Dictionary = {}  # lane key -> newest bs tick applied
	var _off_tick: Dictionary = {}  # unit id -> newest bs `of` tick applied
	var off_units: Dictionary = {}  # unit id -> true when circuit-disabled (`of` 1)
	var drop_pending: Array = []  # (--belt-drop-glide) [drop_id, item_id, t_start, msec] awaiting `ie` put
	var drop_handoffs: Dictionary = {}  # (--belt-drop-glide) uid -> handoff tick (put + ceili(lag))
	var drop_seq: int = 0
	## (--belt-drop-sim) Z drops put in the simulation at once, not yet matched to the bridge's put: [their own uid
	## (Job.DROP_SIM_UID0 on), item id, msec made].
	var drop_prov: Array = []
	## (--zdrop-anim) Z drops flying to a lane, not yet matched to the bridge's put: [flight id, item id, msec made].
	## (--zdrop-wait=land) Their stand-ins are in drop_prov too: [uid, item id, msec made, put tick, wait msec].
	var drop_fly_wait: Array = []
	var last_fold := -1.0  # (ahead_auto) the last job's drawn tick: the gap to this one's is the lead's floor
	## Lane key -> its meta [kind, length, step, x0, y0, xm, ym, x1, y1] and, for curves, its arc
	## [centre x, centre y, radius, angle at 0, angle turned to its length].
	var lanes := {}
	var lanes_raw := {}  # lane key -> its meta as the bridge sent it (lanes holds it moved to lane_inset, belt_lane_inset.gd)
	var lane_inset := LaneInset.DEFAULT
	var arcs := {}
	var records := _RecordsCompat.new()
	var kinds := {}
	var kept := {}
	var renewing := {}
	var _last_draw_params := {}
	var lanes_moved := true
	var lat := {}
	var jobs_n := 0
	var asked := {}
	var side_asked := {}
	var last_read := {}
	var drop_at: Array = []
	var removed_keys := {}
	var groups := BeltGroups.new()
	var sched := BeltSched.new()
	var predict := BeltPredict.new()
	var ie_seen := {}
	var ie_swept := 0
	var hand_count := {}
	var debug_msec := 0
	var skipped_at := -1000000000
	var capped_lod_anchor := Vector3.INF
	var sim_cap_d2 := PackedFloat32Array()
	var cap_exhausted := false
	var planned_view := Rect2()
	var planned_any := false

	## --belt-sim-native=off (and tests): belt_sim.gd even when the C++ one is loaded. Where the C++
	static var force_gd := false
	static var head_move := true
	static var draw_native := true
	var draw: RefCounted = null
	var lattice: RefCounted = null
	static var lattice_native := true

	func curve_blend() -> void:
		var b := LaneInset.curve_blend()
		if draw != null and draw.has_method("set_curve_blend"):
			draw.set_curve_blend(b)
		if lattice != null and lattice.has_method("set_curve_blend"):
			lattice.set_curve_blend(b)

	func _init() -> void:
		NativeLibrary.ensure()
		sim = BeltSim.new() if force_gd else ClassDB.instantiate(NATIVE_SIM)
		var nat_sim: Object = sim._nat if sim is BeltSim else sim
		draw = ClassDB.instantiate(NATIVE_DRAW)
		draw.set_sim(nat_sim)
		ItemCards.apply_max_yaw(draw)
		if draw.has_method("set_small_pages"):
			draw.set_small_pages(BeltRecords.small)
		if draw.has_method("set_ask_starving_splitters"):
			draw.set_ask_starving_splitters(Job.split_balance)
		if draw.has_method("set_sim_no_bre"):
			draw.set_sim_no_bre(Job.sim_no_bre)
		if draw.has_method("set_cap_fast"):
			draw.set_cap_fast(Job.cap_fast)
		if draw.has_method("set_cut_guard"):
			draw.set_cut_guard(Job.cut_guard)
		if draw.has_method("set_walk_handover"):
			draw.set_walk_handover(Job.walk_handover)
		lattice = ClassDB.instantiate(NATIVE_LATTICE)
		lattice.set_sim(nat_sim)
		if lattice.has_method("set_small_pages"):
			lattice.set_small_pages(BeltRecords.small)
		if lattice.has_method("set_item_turns"):
			lattice.set_item_turns(BeltLattice.item_turns)
		ItemCards.apply_max_yaw(lattice)
		if lattice.has_method("set_lone_full"):
			lattice.set_lone_full(BeltLattice.lone_full)
		if lattice.has_method("set_unfreeze"):
			lattice.set_unfreeze(BeltLattice.unfreeze)
		curve_blend()
		sim.edge_mode = BeltSim.EDGE_STOP
		sim.ask_on_link = true
		sim.head_move = head_move
		sim.read_bound = Job.read_apply
		sim.read_conserve = Job.read_conserve
		sim.read_forward = Job.read_forward
		sim.shift_keep = Job.shift_keep
		sim.read_skip_same = Job.read_skip_same
		sim.take_first = Job.take_first
		sim.set("take_line", Job.take_line)
		sim.set("take_edge", Job.take_edge)
		sim.set("rescue_seen", Job.rescue_seen)
		sim.set("read_age", Job.read_age)
		sim.set("side_read", Job.side_read)
		sim.set("ug_guard", Job.ug_guard)
		sim.set("take_rule_old", Job.mach_rule_old)
		sim.set("take_sync", BeltSim.take_sync)
		sim.set("splitter_fix", BeltSim.splitter_fix)
		sim.set("same_line_swap", BeltSim.same_line_swap)
		sim.set("pc_splitter_only", BeltSim.pc_splitter_only)
		sim.set("split_wake_held", BeltSim.split_wake_held)
		sim.set("drop_hold", BeltSim.drop_hold)
		sim.set("pred_sv_place", BeltSim.pred_sv_place)
		sim.set("side_cut", BeltSim.side_cut)
		sim.set("gap_walk", BeltSim.gap_walk)
		sim.set("side_rule", BeltSim.side_rule)
		sim.set("side_limit", BeltSim.side_limit)
		sim.set("split_state", BeltSim.split_state)
		sim.set("walk_fix", BeltSim.walk_fix)
		sim.set("side_cut_margin", BeltSim.side_cut_margin)
		sim.set("side_ask", BeltSim.side_ask)
		sim.set("read_age_safe", Job.read_age_safe)
		sim.set("pull_fill", Job.pull_fill)
		sim.set("split_balance", Job.split_balance)
		sim.set("walk_handover", Job.walk_handover)
		sim.set("hand_dedup", Job.hand_dedup)
		sim.set("verify_hand", Job.verify_hand)
		sim.set("load_hold", BeltSim.load_hold)
		sim.hold_inputs = Job.hold
		sim.split_wake = Job.split_wake
		sim.set("split_wake_r4", Job.split_wake_r4)
		sim.set("split_hints", Job.split_hints)
		sim.set("split_quiet", Job.split_quiet)
		sim.set("split_packed", Job.split_packed)
		sim.set("split_reconcile", Job.split_reconcile)
		sim.set("dead_walls", Job.dead_walls)
		sim.set("split_pack_fix", Job.split_pack_fix)
		sim.set("packed_stabilize", Job.packed_stabilize)
		sim.set("verify_groups", BeltGroups.groups_on)
		sim.set("verify_lane", BeltGroups.lane_on)
		sim.set("verify_exact", BeltGroups.exact_on or Job.verify_cert)
		sim.set("exact_gre", (BeltGroups.atomic_on or BeltGroups.exact_on or Job.verify_cert) and not groups.gre_unavailable)
		sim.set("verify_summary", (BeltGroups.sum_on or Job.verify_cert) and BeltGroups.claims_on)
		sim.set("verify_stats_on", BeltGroups.sum_log_on)
		sim.set("rw_count_on", BeltVerifyStats.on)

	## The waiting changes, each item's in its order (tests: the list, or later_tick's by item; an item's
	## own order is all that counts).
	func later_entries() -> Array:
		return []


## One job: the messages queued since the last, applied on a worker thread.
class Job:
	var state: State
	var msgs: Array = []
	var fold_tick := 0.0  # where the drawn clock will be when its result is drawn
	var has_brm := false  # (removed_now) job carries broken-belt removals; apply at once without fold_tick stall
	var removed_now_on := true  # (removed_now) copied from BeltItems.removed_now in _start
	var drop_glide_on := true  # (--belt-drop-glide) copied from BeltItems.drop_glide in _start
	var side_glide_on := true  # (--belt-side-glide) copied from BeltItems.side_glide in _start
	var side_glide_quick_on := false  # (--belt-side-glide=quick) copied from BeltItems.side_glide_quick in _start
	var side_glide_len_v := 3.0  # (--belt-side-glide-len) copied from BeltItems.side_glide_len in _start
	var drop_sim_on := true  # (--belt-drop-sim) copied from BeltItems.drop_sim in _start (and the sim has take_uid_at)
	var zdrop_land_on := true  # (--zdrop-wait=land) copied from BeltItems.zdrop_land in _start (needs drop_sim_on)
	var verify_hand_on: Variant = null  # snapshotted on main thread in _start() for worker-thread safety
	## Ticks till the next job's result is drawn, about, and a tick: a record that ends sooner is made
	## again now, and one made goes on at least twice that far (else it would end with nothing after
	## it till the next job).
	var lead := 2.0
	var started_usec := 0
	var done_usec := 0
	var fin_usec := 0  # (--belt-clock-margin=smooth) when run() ended, on its thread
	var start_line := -1  # (job lockstep) the bridge's frame line it started on
	var lock_due := -1  # (job lockstep, a replay) the frame line its result is applied on
	var lock_took := -1.0  # (job lockstep, a replay) the ticks it is taken to have taken
	var full := false
	## (--belt-draw-relook) Look keys whose look changed since the last job (a kind dressed, a kind first
	## seen): those kinds' slots are written again, the other kinds' left as they are.
	var relook := {}
	var known := {}
	var model_cap := -1
	var lod_split := false
	var lod_anchor := Vector3.ZERO
	var lod_d1 := INF
	var lod_d2 := INF
	var lod_jit := Vector2.ZERO
	var lat_3d_slots := 0
	var lat_eligible_slots := 0
	var lat_limit_d2 := INF
	var sim_cap := -1
	var sim_3d := 0
	var sim_eligible := 0
	var cap_exhausted := false
	## The camera drawing, when it leads Items in 3D's cap (view_led, view_priority.gd): its place, facing,
	## and frustum without the far plane. Off: nearest the square's centre, as before. (Not `view`, the
	## camera's ground rectangle the records are planned for.)
	var cam_led := false
	var cam_pos := Vector3.ZERO
	var cam_dir := Vector3.FORWARD
	var cam_planes: Array[Plane] = []
	var watch: Array = []
	var watch_all := false
	var far_built = null  # chunks whose far icons are made (belt_lanes.gd), or null: far icons off
	## (far_hold) Chunk -> sorted tile keys (tile_key) of its belts with far icons, for the chunks items were
	## kept in last job (belt_lanes.gd tiles_for); a chunk not in it isn't known yet: its items stay.
	var far_tiles := {}
	var kept_chunks := {}  # (far_hold) result: chunks with kept items
	## (--far-static) Result: lanes that left the square, what each carried as it left (BeltSim.lane_summary), for
	## their far icons (belt_lanes.gd take_snapshots): [key, kind, xm, ym (1/256 tile), item, icons, pile] a lane;
	## a lane whose summary isn't known has item -1 (its chunk is asked for again).
	var far_snap := PackedInt64Array()
	var now_msec := 0
	# Results
	var began := false
	var last_tick := -1
	var written: Array = []
	var pages := {}
	var clock_base := -1.0
	var records_written := 0
	var unknown: Array = []
	var count := 0
	var positions := {}
	var square := Vector3(0.0, 0.0, -1.0)
	var paths: Image = null
	var usec := 0
	var sim_usec := 0
	var write_usec := 0
	var handle_usec := 0  # decoding and handing the messages to the simulation
	var ticks := 0  # ticks the simulation stepped
	var apply_usec := 0  # the changes made into records (_plan)
	var renew_usec := 0
	var cap_usec := 0
	var changes := 0
	var coalesced := 0  # changes not applied: a later change of the item in the same job (coalesce)
	var early_n := 0  # (early) changes after the drawn tick taken now
	var early_stop_n := 0  # (early_stop) records cut to end at a stop waiting
	var ahead_used := 0  # the lead this job stepped the simulation by (ahead, or the job gap's)
	var renewed := 0
	var skipped := false
	var resend: Array = []
	## (belt-predict P7) Lane groups to ask for whole (`gre`), sent by the main thread after the job.
	var gre := PackedInt64Array()
	## (belt-predict P7) Groups held unsettled, told to the bridge (`gre` u 1).
	var gru := PackedInt64Array()
	var unknown_asked := 0  # (ask_unknown) lanes asked for again this job for want of their meta
	var held_chunks := {}
	var dropped := {}  # lane keys dropped in this job (their items may wait for far icons)
	var _plan_depth := 0
	var gone_n := 0
	static var debug := false  # --belt-sim-debug: the simulation's state every 2 s
	## Toggles (read_flags(), docs/RUNNING.md), to compare with the drawing as it was: ticks the
	## simulation runs past the drawn tick (--belt-sim-ahead=N); items gone and changes in the
	## simulation's order (--belt-draw-gone-order=off: changes, then every item gone); records made
	## again before they end, across where they end (--belt-draw-lead=off: when they have ended).
	static var ahead := AHEAD
	## (early; --belt-draw-early=off: as before) A change after the drawn tick that the records can take
	## now without showing anything early is taken now, not held for the next job: a start (the item stands
	## where it starts from, and a record standing there till t0 then moving is just that), or a continuation
	## (the item's record reaches the change's place at its tick at the same speed: a line's end, a ring's
	## cut; the record is made again from where the item is now, across it). Held, the item was drawn
	## standing at the cut (or standing where it started) until the next job's result was drawn, a job
	## later: at -62,-26 a job is about 26 ticks, so items bunched at a loop's cut and jumped 0.8 tile, and
	## a run starting between jobs stood then jumped. The simulation is stepped AHEAD ticks past the drawn
	## tick (never past the newest update) so such changes are known in time.
	static var early := true
	## (early_stop; --belt-draw-early-stop=off: as before) A moving item's record runs on to its line's end
	## (the simulation's reach); a stop after the drawn tick it runs into was held till the next job, so the
	## item was drawn running past the stop and pulled back a job's travel then (on a fast run whose front
	## flows in bursts, batches of items a job). Now the record is cut to end where the stop is: the item
	## stands there from about the stop's tick, and the stop itself waits for its tick as before.
	static var early_stop := true
	## (ahead_auto; --belt-sim-ahead=N for a fixed lead, 24 as before) The simulation runs at least as far
	## past the drawn tick as the last job gap and AHEAD_MARGIN, so what happens before the next job's
	## drawn tick is known in this one (a 24-tick lead under a 30-tick gap left the last ticks' stops and
	## starts to a job late). Never past the newest update's tick, as before: the drawn clock's lag behind
	## the game is the clock's margin's, not this.
	static var ahead_auto := true
	## --inserter-handoff-slack=N (3): with the hand-off, the simulation is stepped at most to N ticks short
	## of the newest update (never short of the drawn tick), so the hands' events for those ticks are in.
	static var handoff_slack := 3
	static var gone_order := true
	static var lead_on := true
	## --belt-draw-split-glide=off: as before. On: an item whose motion ends at a splitter input's exit glides on a tick's
	## travel into the output ahead until its crossing's record comes (BeltDrawNative::_split_glide): it stood at the
	## splitter's middle for most of a tick and then jumped.
	static var split_glide := true
	## Reads applied as of their tick (--belt-sim-read-apply=off: as before): a lane's meta takes effect
	## at its first read's tick (BeltSim.set_lane_at), and a read never leaves an item past its line's
	## back end (BeltSim.read_bound). (An update's parts already come to one job together: _flush_parts.)
	static var read_apply := true
	## (--belt-sim-read-conserve=off: as before) reads take off only what the game no longer has
	## between their own items (BeltSim.read_conserve).
	static var read_conserve := true
	## (--belt-sim-read-forward=off: as before) items a read leaves past its line's front go on into the
	## next line (a splitter's output, the next lane) instead of going (BeltSim.read_forward).
	static var read_forward := true
	## (--belt-sim-shift-keep=off: as before) a read's packed-run shift stops at an item it would bring
	## into the lane where the read hasn't it, which stays (BeltSim.shift_keep).
	static var shift_keep := true
	## (--belt-sim-hide-clear=off: a hidden item stays hidden when a later change places it, as before) A change placing an item after its hide tick shows it again (Job._apply_one)
	static var hide_clear := true
	## (--belt-verify-ease, belt-predict P9; off by default) A correction of a drawn item (a late read, an adopted
	## prediction, a group replaced) eases from where it is drawn onto its new motion instead of jumping (Job._ease;
	## BeltDrawNative::_ease). --belt-verify-ease-rate: belt steps a tick at most on top of its own motion (2);
	## --belt-verify-ease-max: a correction over this (1/256 tile; 384 = 1.5 tiles) snaps.
	static var verify_ease := false
	static var ease_rate := 2.0
	static var ease_max := 384.0
	## (--belt-verify-keep; off by default) An item gone from the simulation unconfirmed by the game while drawn is
	## drawn on with its lane for keep_ticks (--belt-verify-keep=<ticks>, 12) unless it comes back (eased from there);
	## a take the game made, or its belt removed, goes at once.
	static var verify_keep := false
	static var keep_ticks := 12
	static var walk_handover := false  # (--belt-walk-handover)
	static var verify_cert := Switches.on("--belt-verify-cert", false)  # (--belt-verify-cert)
	var loaded_lanes := PackedInt64Array()
	var handover_sq := Vector3(0.0, 0.0, -1.0)
	const EASE_MIN := 4.0  # (1/256 tile) smaller corrections are taken as they are
	const EASE_CAP := 17.92  # (1/256 tile a tick) 0.07 tile a tick at most on top of its motion (0.14 a 30 fps frame)
	const EASE_HOLD_BACK := 64.0  # a correction backwards past this, while it moves, holds still till its motion comes
	## (--belt-sim-drop-square=off: a dropped lane's items stand for far icons even inside the square, as before) An item on a lane dropped inside the loaded square goes at once (Job._go)
	static var drop_square := true
	## (--far-handover=old: as before) An item whose lane left the square stands until a far icon is drawn on its
	## belt's tile (stale or fresh, so never two), the square takes its lane back, or KEEP_HOLD_MSEC; before, it went
	## after KEEP_UPDATES jobs (~0.7 s, shorter than a far round) or at once where its chunk had any icons: a bare belt.
	static var far_hold := Switches.value("--far-handover", "hold") != "old"
	## (--far-static=off: as before) A lane that leaves the square leaves what the simulation last had on it as its far
	## icon (far_snap -> belt_lanes.gd take_snapshots), with no bridge read; the bridge sends each far chunk once and
	## again only when a belt in it changes (belt_items.lua far_static).
	static var far_static := Switches.value("--far-static", "on") != "off"
	## (--belt-band-sweep=off: as before) Moving items' distance bands (full model, merged LOD1, box LOD2) are
	## picked again as they travel, a slice of the items a job (Job._sweep_bands); before, only when their lane
	## was read or the LOD anchor moved 4 tiles, so items on a straight run (one record for the whole run) that
	## came from far kept the far band's box or glassless mesh beside proper models at the same distance.
	static var band_sweep := Switches.value("--belt-band-sweep", "on") != "off"
	## (--belt-sim-read-age=off: a late read is applied as listed, as before) A read after its tick moves flowing items on (BeltSim.read_age).
	static var read_age := true
	## (--belt-sim-side-read=off: a late read at a side-load is aged as any read, as before) A late read of a lane at a
	## T junction puts its items where the game can have them since, keeps what the simulation already moved through
	## the side-load or onto the lane from behind (BeltSim.side_read, belt-tjunction).
	static var side_read := true
	## --belt-sim-read-skip-same=off: a read that finds the lane exactly as the simulation has it is applied
	## all the same, as before (the line rebuilt, every item's record written again). On (the default): it is
	## skipped (BeltSim.read_skip_same); at -62,-26 half the bridge's reads were such, and applying reads was
	## 80% of the simulation's time.
	static var read_skip_same := true
	## --belt-sim-take-first=off: an inserter's take (`ie`) and the read of its lane on the same tick (or a tick or
	## two before the pick's stamp) are applied in the order they came, as before: the read first pushed the
	## taken item back to the start of the belt, and the items behind it (K9). On (the default): the read makes
	## the take first (BeltSim.take_first).
	static var take_first := true
	## --belt-sim-take-line=off: as before, an inserter's take on the tick the bridge read the lanes round it came
	## after those reads, found its belt read and the item moved a step onto the next belt, and did nothing: the
	## taken item stayed and long runs then jumped a quarter tile with every read until they agreed again
	## (K19). On (the default): a tick's takes before its reads, of the item the belt's next read hasn't
	## (BeltSim.take_line).
	static var take_line := true
	## --belt-sim-rescue-seen=off: as before, a read put every item it hasn't behind (or ahead of) its own
	## back out of its lane as one the game's has yet to reach: past the bridge's hands radius (no `ie`) an
	## item an inserter took was put back by each read without it and lived on as a phantom (line-end scene,
	## phantoms 0.72% -> 7.93%). On (the default): not when the lane it would go into was read without it,
	## or it would go behind where it was last read, or after RESCUE_STRIKES rescues (BeltSim.rescue_seen).
	static var rescue_seen := true
	## --belt-sim-take-edge=off: a take looks for its item only on its belt's own lanes, as before: one made
	## late at the belt's front edge found nothing (the item had run on onto the next belt) and the next lane's
	## read put it back at that lane's entry, a phantom. On (the default): past the front edge too, as far as
	## the lanes ran since the take (BeltSim.take_edge).
	static var take_edge := true
	## --belt-sim-ug-guard=off: an underground's hidden lane with no next from the bridge links by geometry like a
	## belt, side-loading onto a belt beside its exit (BeltSim.ug_guard), as before.
	static var ug_guard := true
	## --belt-sim-hold=off: the bridge's `sh` (splitter inputs that stood as their last read left them)
	## ignored. On: such a lane is put back as that read had it and its items don't cross into the
	## outputs until its next read (BeltSim.hold_input).
	static var hold := true
	## --belt-sim-dead-walls=on: a lane leading nowhere in the simulation that the bridge didn't say leads out
	## is walled by two reads finding its front where it was, as a lane leading out (BeltSim.dead_walls). Off
	## (the default): its front runs to its end, as before.
	static var dead_walls := false
	## --belt-sim-split-wake=off: splitters let items through whenever the belt rules say (BeltSim.split_wake).
	## =old: the earlier wait rule (a crossing 1-2 ticks ago, 3 with the other output moving); the default is
	## the R4 rule (BeltSim.split_wake_r4).
	static var split_wake := true
	static var split_wake_r4 := true
	## --belt-sim-split-hints=off: the bridge's splitter crossing hints (`bs.sx`, /f3d-bs crossings hints) aren't
	## followed (as before: the rules and split_wake only; BeltSim.split_hints). The old way whole pairs it with
	## /f3d-bs crossings sim on the server.
	static var split_hints := true
	## --belt-verify-split-quiet (off by default; G4d): settled splitters predict turns without per-crossing bridge
	## sx hints (hello.sq=1) and trigger direct split_ask -> bre asks on verification mismatches. Requires split_hints.
	static var split_quiet := Switches.on("--belt-verify-split-quiet", false)
	## --belt-sim-split-packed=off: the bridge's packed rows (`bs.sx` with out0 -1, /f3d-bs sx_packed) are left out
	## (as before: a side packed with one kind, or over the bridge's hint budget, lets items cross whenever its outputs
	## have room; BeltSim.split_packed). On: an item a row has at an input's front waits till a later row names
	## another front. Live in the debug menu's Belt verification (split_packed).
	static var split_packed := Switches.on("--belt-sim-split-packed")
	## --belt-sim-read-age-safe (off by default): skip aging-and-clamping to 0 on flowing lines when aging would
	## compress front items < GAP or downstream packed items were untouched by run_belts=6 (BeltSimNative.read_age_safe).
	static var read_age_safe := false
	## --belt-sim-split-pack-fix (off by default): preserve < GAP spacing and skip phantom aging/flow on packed
	## splitter-fed lanes, sleep held SPLIT_IN inputs, and wait briefly on recent untracked sxp rows.
	static var split_pack_fix := false
	## --belt-sim-packed-stabilize (off by default): re-key matching full packed single-kind slices in place and
	## reject whole-gap _shift_packed cascades beyond the lane.
	static var packed_stabilize := false
	## --belt-sim-pull-fill (off by default): close same-line upstream pull vacuums and guard speed-cut front edges
	## in _shift_packed / _push_back / _apply_load (BeltSimNative.pull_fill).
	static var pull_fill := false
	## --belt-sim-split-balance (off by default): forbid carry_back across SPLIT_OUT -> SPLIT_IN, bias SXP splitters
	## toward an empty output, expire stale input holds, and ask starving splitter outputs promptly
	## (BeltSimNative.split_balance + BeltDrawNative.ask_starving_splitters).
	static var split_balance := false
	## --belt-draw-cut-guard (off by default): guard BeltDrawNative against premature _cut_at_stop truncation and
	## spurious future-tick _hold / show_at / hide_at <= show_at hiding live items on active lanes.
	static var cut_guard := false
	## --belt-verify-predict (off by default; belt-predict P3): the drills' puts predicted from the bridge's schedule
	## (`bs` ss / sv, `/f3d-bs sched on` + `sched_send on`) go into the simulation on their tick (belt_predict.gd,
	## BeltSim.pred_put_at), the game's items taking their ids when a read or check names them. Off: the schedule is
	## only kept and logged, as before. Live in the debug menu's Belt verification (predict).
	static var predict := Switches.on("--belt-verify-predict", false)
	## --belt-verify-mach (off by default; needs predict; belt-predict P5 client half): machine chains' puts and takes
	## (`ss` kinds 4 and 5, the bridge's `/f3d-bs sched_mach`) predicted too (belt_predict.gd: puts as drills', takes by
	## the game's rule with a ring to swap by the check, an inserter with its own `ie` events left to them). Off: as
	## before P5. Live in the debug menu's Belt verification (mach); the hello says `spm` while both are on.
	static var mach := Switches.on("--belt-verify-mach", false)
	## --belt-verify-loader (off by default; needs predict; belt-predict P4 client half): loaders (`ss` kinds 2 and 3, the
	## bridge's `/f3d-bs sched_loader`) run inside the simulation's step (a fill puts on both lanes by the game's rule, a
	## drain takes what reaches its end; belt_predict.gd, BeltSim.loader_set), the game's ids taken from the unread
	## checks, reads and drift checks. Off: loaders' items come with the reads only, as before. Live in the debug menu's
	## Belt verification (loader); the hello says `spl` while both are on.
	static var loader := Switches.on("--belt-verify-loader", false)
	## --belt-sim-hand-dedup (off by default; G4a): 600-tick hand put UID and +/-1-tick spatial take deduplication.
	static var hand_dedup := Switches.on("--belt-sim-hand-dedup", false)
	static var _verify_hand_live: Variant = null
	static var _verify_hand_args: Variant = null
	static var _verify_hand_args_gen := -1
	## --belt-verify-hand (on by default on Belt v2 unless =off; off by default on v1; G4a): inserters by the hand (`hsw` forecasts instead of belt polls).
	static var verify_hand := false:
		get:
			var arg_list: PackedStringArray = _verify_hand_args if (_verify_hand_args is PackedStringArray and _verify_hand_args_gen == Switches.args_gen()) else Switches.args()
			return BeltV2.effective_verify_hand(arg_list, _peer_hand_supported_safe(), _verify_hand_live)
		set(v):
			_verify_hand_live = v

	static func _peer_hand_supported_safe() -> bool:
		if OS.get_thread_caller_id() != OS.get_main_thread_id():
			return true
		var ml: MainLoop = Engine.get_main_loop()
		var br: Node = (ml as SceneTree).root.get_node_or_null("Bridge") if ml is SceneTree else null
		if br != null and "peer_hand_supported" in br:
			return bool(br.get("peer_hand_supported"))
		return true

	func _verify_hand_active() -> bool:
		return bool(verify_hand_on) if verify_hand_on is bool else Job.verify_hand
	## --belt-verify-drill-drift (off by default; G4b): compare drill sv[4..5] (count, front) against sim at sv[2] and ask bre on drift.
	static var drill_drift := Switches.on("--belt-verify-drill-drift", false)
	## --belt-verify-mach-rule=old: a take chain's first rule (the 4th from the front of a packed lane, else the front
	## one); default: the game's (the hindmost the tick before, unsure ones left to the check). BeltSim.take_rule_old.
	static var mach_rule_old := Switches.value("--belt-verify-mach-rule", "") == "old"
	## --belt-sxp-log=<file> (measuring): every packed row as taken, one JSON line [update k, row tick, since, f0, f1,
	## the simulation's tick then, the drawn tick then]. sxp_drawn: the drawn tick, set each frame on the main thread.
	static var sxp_log: FileAccess = null
	static var sxp_drawn := -1.0
	## --belt-sim-split-reconcile=off: a read of a splitter's lane that differs from the simulation only by when
	## items crossed is applied as any other (as before; BeltSim.split_reconcile).
	static var split_reconcile := true
	## --belt-sim-ask-unknown=off: a lane read (`sl`) or checked (`pc`) whose meta (`lm`) never came is left
	## out (as before). On: it is asked for again (`bre`, at most every ASK_AGAIN_MSEC), which the bridge
	## answers with its meta. The bridge sends a lane's meta once, when it loads it: an update lost (UDP, or
	## dropped before the world was ready) left such lanes unsimulated for good.
	static var ask_unknown := true
	## --belt-sim-replace-at=off: a lane the bridge drops (`dl`) goes the moment its update comes, as before. On
	## (the default; with read_apply): one dropped in the update that brings a lane of the same place (exit and
	## entry: a belt fast-replaced, say yellow by red, whose items stay where they are in the game) goes at that
	## lane's read tick, when the simulation gets there: before, the update came a few ticks ahead of the
	## simulation, so the replaced belt's items left the simulation then, stood in the drawing and came back on
	## the new lanes at their read, a few ticks further on (K16).
	static var replace_at := true
	var new_geo := {}  # (replace_at) Vector4i(exit, entry) -> the lane key this job's messages set (`lm`) there
	var replaced_n := 0  # (replace_at) lanes dropped on a replacing lane's read tick, not at once, this job
	var removed_lanes_n := 0  # (removed_now) lanes of removed belts taken out this job, and their items
	var removed_items_n := 0
	var rm_keys_job: Array = []
	var rm_set := {}
	var brm_gone := {}
	## --belt-draw-coalesce=off: every change the simulation emitted in the job's ticks is made into a
	## record, one after another (as before). On (the default): only an item's last change at or before
	## the drawn tick is (the earlier ones would be overwritten before anything is drawn); a job that
	## stepped many ticks (the client behind: 258 ticks, 806,000 changes for 65,000 items at -62,-26)
	## applied twelve changes an item and spent 75% of its time doing so.
	static var coalesce := true
	var read_at := {}  # (read_apply) lane key -> the tick of its first read in this job's messages
	## --belt-draw-view=off: every item gets a record wherever it is (as before). On (the default): an
	## item whose motion can't show on screen (its record would lie VIEW_MARGIN tiles and its reach
	## outside the camera's ground view) is parked: its motion kept, no slot, no record, until a change
	## or the camera brings it in (at -62,-26 the camera sees about a tenth of the simulated square).
	static var view_cull := true
	## --belt-draw-pile=off: each copy of a pile gets a full record of its own, written again whenever its
	## item moves (as before). On (the default): a copy's record only points at its item's (texel 3).
	static var pile_one := true
	## --belt-draw-relook=off: a kind dressed (its model or icon come) or first seen made the next job a full
	## one, every slot of every kind written again (as before: the 60-95 ms frames the first kinds made,
	## PROFILING-NOTES --item-dress-usec). On (the default): only that kind's slots are written again
	## (Job.relook_on); the lattice replans as before.
	static var relook_on := true
	## --belt-draw-dump-parks=off: the draw dump (--belt-draw-dump) leaves a parked item's record out, as before, so
	## its readers kept drawing the record the GPU had hidden, standing where its motion ended, and counted its next
	## record a jump. On (the default): a park is dumped as the record's going (dump_gone).
	static var dump_parks := true
	## --belt-draw-later-tick=off: the changes after the drawn tick wait in one list (State.later), every one
	## looked at (and tried early) every job, as before. On (the default): kept by item and tick
	## (State.waiting, due): a job takes the items whose first waiting change is due and tries early only those
	## whose item changed since their last try (or all when the lanes' links may have moved); the same takes,
	## item by item, as the list's.
	static var later_tick := true
	## --belt-draw-park-lattice=on: an item whose motion lies on lanes the lattice draws all along (its place
	## and its reach ahead) is parked as one out of view is: its motion kept, no slot, no record (the mask
	## hid it in every frame of that motion). Off (the default for now): drawn and masked, as before.
	static var park_lat := false
	## --belt-sim-ask=view (the default): lanes asked for again by what shows (lattice lanes only when their
	## count is wrong, out of view rarely). Live on the owner's base: 45-75% fewer asks, the job 15-25% cheaper,
	## as many of the game's items drawn and fewer phantoms (art-src/perf-plans/after.md 6).
	## --belt-sim-ask=all: every failing lane every ASK_AGAIN_MSEC, as before.
	static var ask_view := true
	## --belt-sim-ask-near=off: a job's asks in the simulation's order. On (the default): nearest the view's
	## middle first (the bridge reads them in the order asked, bre_cap an update).
	static var ask_near := true
	## --belt-sim-lattice-no-bre=off: a lane the lattice draws (full of one kind) whose drift check (`pc`) fails
	## is asked for again (`bre`) as the ask rules say. On (the default): it is not asked while the lattice
	## draws it (a packed balancer row's items drift at the splitters, ~900 asks a second, and the lattice's
	## own checks drop the lane from it when it really stops being full of its kind); it is asked the moment it
	## leaves the lattice, as a count-only mismatch is.
	static var lat_no_bre := true
	## --belt-draw-sim-no-bre (default off): suppress bre asks on packed single-kind lanes when lattice is off.
	static var sim_no_bre := false
	## --belt-draw-cap-fast (default off): O(N) nth_element + skip sim_cap_d2 copy when lattice is off.
	static var cap_fast := false
	## --belt-mv-dirty-range (default off): BeltMvNative scans only touched page ranges in page-dirty mode.
	static var mv_dirty_range := false
	## --belt-draw-anti-blink=off: urgent count-collapse bre wake and skip_to priority off (as before).
	static var anti_blink := Switches.on("--belt-draw-anti-blink")
	## --belt-native-decode=off: decode bs message bodies (sl, sh, ew, pc, pu, of) in GDScript instead of C++.
	static var native_decode := true
	var view := Rect2()  # the camera's ground view (x, z tiles), from the main thread
	var view_all := true  # no camera (tests, replays): everything is in view
	## (--belt-fullsim) The draw window (centre x, z and half side, tiles; z < 0: off), from the main thread:
	## the lattice takes only lanes inside it (and never wider than FS_LAT_HALF_MAX: the mask wraps at 512 tiles).
	var fs_window := Vector3(0.0, 0.0, -1.0)
	var tight_cull := true
	var parked := 0  # items parked after this job
	var unparked := 0  # items planned again as the view moved
	var first_tick := -1  # the earliest read tick in the job's lanes (for starting the simulation)
	static var _writes := 0
	## (probes) Reads handled after the simulation had passed their tick (applied as if read then), and
	## the most ticks one was late, since the last report (printed every STALE_REPORT_MSEC when any, with
	## --belt-sim-debug).
	static var stale_reads := 0
	static var stale_most := 0
	static var stale_msec := 0
	## --belt-draw-dump=<file>: what each job writes for the GPU, as written (tools/belt_view_check.py
	## scores it against the game): a JSON line per job (its cost and what it took), then the records
	## of the items it wrote (uid, item, count, lane, pos, t0, v, reach as int64; the 16 floats of each record
	## as the GPU gets them), the uids gone, and the paths' texture when it was made again. The main
	## thread writes <file>.apply.jsonl: when each job's result was drawn and where the drawn clock was.
	static var dump: FileAccess = null
	static var dump_apply: FileAccess = null
	static var dump_n := 0
	var dump_no := -1
	var dump_ids := PackedInt64Array()
	var dump_recs := PackedFloat32Array()
	var dump_gone := PackedInt64Array()
	var dump_updates := {}
	var dump_usec := 0
	var dump_paths := PackedFloat32Array()  # the paths' texture when it was made again
	## (--belt-draw-lattice, belt_lattice.gd) its kinds' runs, record pages and mask, for the main thread.
	var lat_written: Array = []
	var lat_pages := {}
	var lat_mask_tiles: Array = []
	var lat_mask_all := false
	var lat_lanes := 0
	var lat_usec := 0
	## (--inserter-handoff) What the inserters' takes and puts did in this job's ticks, for the arms:
	## [why (BeltSim.HAND_*), inserter, tick, uid, x, z (the item's place then, tiles; NAN unknown)].
	var hands: Array = []
	## (drop_show_now) Out: [item id, where] for each drop asked to show (`zp`) that lands on a lane drawn, and
	## [item id, the put's tick, where] for each put with no inserter the bridge told (`ie` kind 6, unit 0).
	var drops: Array = []
	var drop_puts: Array = []
	var drop_cancels := PackedInt64Array()
	## (--zdrop-anim) Out: [flight id, where it lands on the lane (Vector3)] for each flying drop (`zp` with `f`) over
	## a lane drawn, and [flight id, the bridge's put tick, where the game put it (Vector3)] for each put matched to one.
	var drop_flights: Array = []
	var drop_lands: Array = []
	var holes: Array = []  # [lane, tick, line position] of the items taken: their lattice's hole (BeltLattice.hole)
	var _puts := {}  # uid -> tick: the items hands put on belts in this job's changes (Item.show_at)
	var _put_show := {}  # uid -> show_at tick (handoff for Z-drop glide, put tick for inserter)
	## (handoff) The items a take still to come will take (BeltSim.peek_take, as the messages are handled):
	## uid, the take's tick, the inserter. Their records hide on that tick at once (the take itself may come
	## only after the drawn clock passes it); the take on its tick puts right a wrong guess.
	var peek_u := PackedInt64Array()
	var peek_t := PackedInt64Array()
	var peek_i := PackedInt64Array()
	## (--pickup-hide-now) The belt items F took (`pku`, by the game's unique ids): their records hide in this
	## job, as they start flying to the character, not when the drawn clock reaches the take.
	var now_u := PackedInt64Array()
	var ie_n := 0  # `ie` records handed to the simulation (takes, puts)
	var later_n := 0  # State.later.size(), kept.size(), lanes.size() after the job (either path)
	var kept_n := 0
	var lanes_n := 0
	## The lattice's update (run before the records' side): the lanes it began and stopped drawing, its kinds
	## not dressed yet and its dump, merged into this job's after the records' side.
	var lat_add := PackedInt64Array()
	var lat_del := PackedInt64Array()
	var lat_unknown: Array = []
	var lat_dump: Array = []
	## (Counters, belt_items.gd stats: join.belt_stats.) Early tries; items whose waiting changes were looked
	## at (later_tick); asks by why (in view, the lattice's, out of view) and asks not made for their
	## interval; items parked for the lattice and planned again; waiting items; the gauges (State.gauges).
	var early_tries := 0
	var drained := 0
	var ask_view_n := 0
	var ask_lat_n := 0
	var ask_out_n := 0
	var ask_held_n := 0
	var lat_parks := 0
	var lat_unparks := 0
	var lat_lanes_n := 0
	var waiting_n := -1
	var gauges := [0, 0, 0, 0]
	## (A4) The kinds' looks and the far icons' chunks changed since the last job (given to the native
	## records only then).
	var known_new := true
	var far_new := true
	## (later_tick) This job: the lanes' links may have moved since the last; a start waiting for its
	## item's t0 (_apply_early sets it: when to try again).
	var graph_now := true
	var _early_wait := NEVER
	## Lanes dropped in this job's messages, as they were: [meta, arc] (an item parked on the lattice's lanes
	## there stands where it is for the far icons' hand-over).
	var dropped_meta := {}

	func run() -> void:
		var t0 := Time.get_ticks_usec()
		var sim := state.sim
		# (removed_now) Belts Zenith took away: their lanes out of the simulation before anything else, their items
		# gone at the drawn tick (not the simulation's, a lead ahead), their lanes' meta forgotten once drawn.
		var pre := {}
		var rm_keys: Array = []
		if not state.removed_keys.is_empty():
			_prune_removed()
		for msg: Dictionary in msgs:
			if msg.get("t") == "brm":
				for u in msg.get("u", PackedInt64Array()):
					for line in range(1, 9):
						var key := int(u) * 8 + line
						if state.lanes.has(key) and not rm_keys.has(key):
							rm_keys.append(key)
						elif not state.lanes.has(key):
							state.removed_keys[key] = now_msec  # (its meta may still be on its way)
		if not rm_keys.is_empty():
			rm_keys_job = rm_keys
			for key: int in rm_keys:
				rm_set[key] = true
			if int(sim.tick) >= 0:
				pre = _remove_lanes(rm_keys)
			else:
				# (Nothing stepped yet: nothing drawn to take away.)
				for key: int in rm_keys:
					_drop_now(key, false)
					state.removed_keys[key] = now_msec
				rm_keys = []
		if read_apply:
			_read_ticks()
		if drop_sim_on:
			_drop_sim_expire()
		for msg: Dictionary in msgs:
			_handle(msg)
		var ts := Time.get_ticks_usec()
		handle_usec = ts - t0
		var t_start := maxi(int(sim.tick), 0)
		const LOAD_HOLD_MAX_TICKS := 180
		var wave := state.loading_ld
		var hold_near := false
		if state.loading_ld:
			var elapsed := maxi(0, state.data_tick - state.load_start_tick) if state.load_start_tick >= 0 else 0
			var covered := false
			if state.square.z > 0.0:
				if view_all or not view.has_area():
					covered = state.square.z >= 32.0
				else:
					var sq_rect := Rect2(state.square.x - state.square.z, state.square.y - state.square.z, state.square.z * 2.0, state.square.z * 2.0)
					covered = sq_rect.encloses(view.grow(8.0))
			hold_near = (not covered) and elapsed < LOAD_HOLD_MAX_TICKS
		if sim.has_method("set_load_state"):
			sim.set_load_state(hold_near, wave)
		if state.data_tick >= 0:
			if int(sim.tick) < 0:
				# (From the first lanes' read tick: the first load is applied exactly.)
				sim.step_to(first_tick if first_tick >= 0 else state.data_tick)
			# Up to where the drawn clock will be and AHEAD, never past the newest update's tick. Too far behind
			# (a slow PC, a stall): a job would step ever longer stretches and fall further behind each
			# time; the simulation jumps there instead, its items standing, and every lane is asked for
			# again (in the bridge's next updates).
			var lead_t := ahead
			if ahead_auto and state.last_fold >= 0.0 and fold_tick > state.last_fold:
				lead_t = maxi(ahead, ceili(fold_tick - state.last_fold) + AHEAD_MARGIN)
			ahead_used = lead_t
			if fold_tick >= 0.0:
				state.last_fold = fold_tick
			var to := mini(floori(fold_tick) + lead_t, state.data_tick)
			if handoff_slack > 0 and InserterArms.wants_handoff():
				# (--inserter-handoff) A few ticks short of the newest update, never short of the drawn tick:
				# the hands' events for those ticks (`ie`, every 2 ticks, each sent again twice) come after
				# the update that covers them as often as before it, and a take the simulation learns after
				# stepping past its tick goes from the drawing only a job late.
				to = maxi(mini(to, state.data_tick - handoff_slack), mini(floori(fold_tick) + 1, state.data_tick))
			if to - int(sim.tick) > MAX_BEHIND and int(sim.tick) >= 0 and to - state.skipped_at > SKIP_EVERY:
				state.skipped_at = to
				for e: Array in state.drop_at:
					_drop_now(int(e[1]))
				state.drop_at = []
				sim.skip_to(to)
				skipped = true
				if anti_blink:
					var c := Vector2(state.square.x, state.square.y) if view_all else view.get_center()
					var vr: Rect2 = view.grow(VIEW_MARGIN) if (not view_all and view_cull) else Rect2()
					var order: Array = []
					for key in state.lanes:
						var m: PackedInt32Array = state.lanes[key]
						var d2 := 0.0
						var in_v := view_all or not view_cull
						if not m.is_empty():
							var p := _point(key, m[1] * 0.5)
							var dx := float(p.x) - float(c.x)
							var dz := float(p.z) - float(c.y)
							d2 = dx * dx + dz * dz
							if not in_v:
								in_v = vr.has_point(Vector2(p.x, p.z))
						var is_split := not m.is_empty() and (m[0] == BeltSim.SPLIT_IN or m[0] == BeltSim.SPLIT_OUT)
						var is_unmasked := not state.lat.has(key)
						var prio := (0 if in_v else 3) + (0 if is_split else (1 if is_unmasked else 2))
						order.append([prio, d2, int(key)])
					var cmp := func(x: Array, y: Array) -> bool:
						if x[0] != y[0]:
							return x[0] < y[0]
						if x[1] != y[1]:
							return x[1] < y[1]
						return x[2] < y[2]
					order.sort_custom(cmp)
					for e: Array in order:
						resend.append(e[2])
				else:
					for key in state.lanes:
						resend.append(key)
			elif to > int(sim.tick):
				var pred := Job.predict and sim.has_method("pred_put_at")
				# (P5: a library without the takes predicts drills' puts only.)
				BeltPredict.mach = pred and Job.mach and sim.has_method("pred_take_at")
				BeltPredict.loader = pred and Job.loader and sim.has_method("loader_set")
				BeltPredict.drill_drift = Job.drill_drift
				if pred:
					state.predict.plan(sim, state.sched, to)
				_step_to(to)
				if pred or (sim.has_method("pred_count") and sim.pred_count() > 0):
					state.predict.collect(sim)
				if pred:
					# (P8) Puts nothing has named for a while: their lane asked for once (bre).
					state.predict.unverified(int(sim.tick), resend)
				if BeltPredict.drill_drift:
					state.predict.flush_drift_asks(resend)
				if BeltPredict.log_on:
					if BeltPredict.loader:
						state.predict.loader_report(sim)
					state.predict.maybe_log(Time.get_ticks_msec())
			elif BeltPredict.drill_drift:
				state.predict.flush_drift_asks(resend)
		ticks = int(sim.tick) - t_start
		if sim.has_method("take_loaded_lanes"):
			loaded_lanes = sim.take_loaded_lanes()
		if not state.unapplied_lanes.is_empty():
			for lk_v in state.unapplied_lanes.keys():
				var lk := int(lk_v)
				if not state.lanes.has(lk):
					state.unapplied_lanes.erase(lk)
				elif sim.has_method("has_snapshot"):
					if sim.has_snapshot(lk):
						state.unapplied_lanes.erase(lk)
				else:
					var st_t := int(state._sl_tick.get(lk, -1))
					if st_t >= 0 and st_t <= int(sim.tick):
						state.unapplied_lanes.erase(lk)
		handover_sq = state.square
		if walk_handover and state.square.z >= 0.0:
			var applied_t := int(sim.tick)
			var sq := state.square
			if not state.square_ticks.is_empty():
				var keep_idx := -1
				for i in state.square_ticks.size():
					var pair: Array = state.square_ticks[i]
					if int(pair[0]) <= applied_t:
						keep_idx = i
				if keep_idx >= 0:
					sq = state.square_ticks[keep_idx][1]
					if keep_idx > 0:
						state.square_ticks = state.square_ticks.slice(keep_idx)
				else:
					sq = state.square_ticks[0][1]
			handover_sq = sq
		var ch: Dictionary = sim.take_changes()
		if not pre.is_empty():
			ch = _merge_changes(pre, ch)
		if not peek_u.is_empty():
			ch["peek_uid"] = peek_u
			ch["peek_tick"] = peek_t
			ch["peek_ins"] = peek_i
		if not now_u.is_empty():
			ch["now_uid"] = now_u
		sim_usec = Time.get_ticks_usec() - ts
		_take_holes(ch)
		# (The lattice first: the records' side parks and counts the items on the lanes it draws.)
		if BeltLattice.on or state.lattice.has_drawn():
			_lattice()
		else:
			lat_3d_slots = 0
			lat_eligible_slots = 0
			lat_limit_d2 = INF
		sim_cap = -1 if model_cap < 0 else maxi(0, model_cap - lat_3d_slots)
		if not state.drop_handoffs.is_empty():
			var cancel_set := {}
			var hw: PackedInt32Array = ch.get("hand_why", PackedInt32Array())
			if not hw.is_empty():
				var hu: PackedInt64Array = ch.get("hand_uid", PackedInt64Array())
				for j in mini(hw.size(), hu.size()):
					if hw[j] == BeltSim.HAND_HAD and hu[j] < DROP_SIM_UID0 and state.drop_handoffs.has(hu[j]):
						cancel_set[hu[j]] = true
			for g_uid in (ch.get("gone", PackedInt64Array()) as PackedInt64Array):
				# (--zdrop-wait=land: our own stand-in taken off before it showed stays unshown, not shown at once.)
				if g_uid < DROP_SIM_UID0 and state.drop_handoffs.has(g_uid):
					cancel_set[g_uid] = true
			var ch_uids: PackedInt64Array = ch.get("uid", PackedInt64Array())
			var ch_keys: PackedInt64Array = ch.get("key", PackedInt64Array())
			var ch_speeds: PackedInt32Array = ch.get("speed", PackedInt32Array())
			for i in mini(ch_uids.size(), mini(ch_keys.size(), ch_speeds.size())):
				var cuid := ch_uids[i]
				if cuid >= DROP_SIM_UID0 or not state.drop_handoffs.has(cuid):
					continue  # (--belt-drop-sim: our own drop shows from the drawn tick whatever its lane does)
				var ckey := ch_keys[i]
				var cm: PackedInt32Array = state.lanes.get(ckey, PackedInt32Array())
				if ch_speeds[i] <= 0 or state.lat.has(ckey) or (not cm.is_empty() and cm[0] == BeltSim.UG_HIDDEN):
					cancel_set[cuid] = true
			if not cancel_set.is_empty():
				for cuid: Variant in cancel_set:
					var duid := int(cuid)
					state.drop_handoffs.erase(duid)
					drop_cancels.append(duid)
				if not drop_puts.is_empty():
					for dp: Array in drop_puts:
						if cancel_set.has(int(dp[4])):
							dp[3] = floori(fold_tick)
		var sq_asks: PackedInt64Array = ch.get("split_ask", PackedInt64Array())
		if not sq_asks.is_empty():
			var sq_seen := {}
			for rk in resend:
				sq_seen[int(rk)] = true
			for sk in sq_asks:
				if not sq_seen.has(sk):
					sq_seen[sk] = true
					resend.append(sk)
		_apply_changes(ch)
		_ask_side_joins(ch)
		_hands(ch)
		if not sq_asks.is_empty() and resend.size() > 1:
			var sq_uniq := []
			var sq_u_seen := {}
			for rk in resend:
				var rki := int(rk)
				if not sq_u_seen.has(rki):
					sq_u_seen[rki] = true
					sq_uniq.append(rki)
			resend = sq_uniq
		var eligible := lat_eligible_slots + sim_eligible
		if model_cap < 0:
			cap_exhausted = false
		elif model_cap == 0:
			cap_exhausted = true
		elif state.cap_exhausted:
			cap_exhausted = eligible > maxi(0, model_cap - maxi(model_cap / 20, 64))
		else:
			cap_exhausted = eligible >= model_cap
		state.cap_exhausted = cap_exhausted
		_lattice_merge()
		if state.drop_handoffs.size() > 64:
			var old_h := floori(fold_tick) - 600
			for duid in state.drop_handoffs.keys():
				if int(state.drop_handoffs[duid]) < old_h:
					state.drop_handoffs.erase(duid)
		if not rm_keys.is_empty():
			_forget_lanes(rm_keys)
		square = state.square
		if debug and stale_reads > 0 and now_msec - stale_msec > STALE_REPORT_MSEC:
			stale_msec = now_msec
			print("belt-sim: %d lane reads applied after their tick (at most %d ticks late; read apply %s)" % [stale_reads,
				stale_most, "on" if read_apply else "off"])
			stale_reads = 0
			stale_most = 0
		if debug and now_msec - state.debug_msec > 2000:
			state.debug_msec = now_msec
			print("belt-sim: tick %d data %d fold %.1f, lanes %d, %s, items %d, changes %d, gone %d, asked %d, kept %d%s" % [
				int(state.sim.tick), state.data_tick, fold_tick, lanes_n, state.sim.stats(), count,
				changes, gone_n, resend.size(), kept_n, "" if state.draw == null else " (native draw)"])
			if state.sim.has_method("debug_links"):
				print("belt-sim: links %s" % [state.sim.debug_links()])
		clock_base = state.records.base
		usec = Time.get_ticks_usec() - t0
		if dump != null:
			_dump_write()
		fin_usec = Time.get_ticks_usec()

	## (--belt-draw-lattice) The packed lanes' lattice after the simulation (belt_lattice.gd): the same for
	## both records paths, which it runs before (its lanes added and removed go to them: lat_add, lat_del).
	func _lattice() -> void:
		if int(state.sim.tick) < 0 or state.records.base < 0.0:
			return
		var tl := Time.get_ticks_usec()
		var hole_ids := PackedInt64Array()
		var hole_recs := PackedFloat32Array()
		if state.lattice.has_method("set_close"):
			state.lattice.set_settle(BeltLattice.settle)
			state.lattice.set_close(BeltLattice.close)
			state.lattice.set_mask_inner(BeltLattice.mask_inner)
			if state.lattice.has_method("set_mask_own"):
				state.lattice.set_mask_own(BeltLattice.mask_own)
			if state.lattice.has_method("set_mask_open"):
				state.lattice.set_mask_open(BeltLattice.mask_open)
			if state.lattice.has_method("set_handover"):
				state.lattice.set_handover(BeltLattice.handover)
			if state.lattice.has_method("set_item_turns"):
				state.lattice.set_item_turns(BeltLattice.item_turns)
			ItemCards.apply_max_yaw(state.lattice)
			if state.lattice.has_method("set_turn_id"):
				state.lattice.set_turn_id(BeltLattice.turn_id)
				state.lattice.set_edge_shut(BeltLattice.edge_shut)
			state.lattice.set_sim_full(BeltLattice.sim_full)
			if state.lattice.has_method("set_tail"):
				state.lattice.set_tail(BeltLattice.tail)
			if BeltLattice.tail_stand and state.lattice.has_method("set_tail_stand"):
				state.lattice.set_tail_stand(true)
			if BeltLattice.tail_log and state.lattice.has_method("set_tail_log"):
				state.lattice.set_tail_log(true)
			if state.lattice.has_method("set_start"):
				state.lattice.set_start(BeltLattice.start)
				state.lattice.set_start_stops(BeltLattice.start_stops)
			if state.lattice.has_method("set_take_sync"):
				state.lattice.set_take_sync(BeltSim.take_sync)
			if state.lattice.has_method("set_anti_blink"):
				state.lattice.set_anti_blink(BeltLattice.anti_blink)
			if state.lattice.has_method("set_run_unison"):
				state.lattice.set_run_unison(BeltLattice.run_unison)
			if state.lattice.has_method("set_stack_sim"):
				state.lattice.set_stack_sim(BeltLattice.stack_sim)
			if state.lattice.has_method("set_run_phase"):
				state.lattice.set_run_phase(BeltLattice.run_phase)
			if state.lattice.has_method("set_lone_full"):
				state.lattice.set_lone_full(BeltLattice.lone_full)
		for h: Array in holes:
			var hr: Dictionary = state.lattice.hole(int(h[0]), int(h[1]), int(h[2]), dump != null)
			if dump != null:
				hole_ids.append_array(hr["dump_ids"])
				hole_recs.append_array(hr["dump_recs"])
		var lat_view := view
		var lat_all := view_all
		if fs_window.z >= 0.0:
			var lh := minf(fs_window.z + FS_WINDOW_MARGIN, FS_LAT_HALF_MAX)
			var wr := Rect2(fs_window.x - lh, fs_window.y - lh, 2.0 * lh, 2.0 * lh)
			lat_view = wr if view_all else view.intersection(wr)
			if not lat_view.has_area():
				lat_view = Rect2(wr.get_center(), Vector2(0.01, 0.01))
			lat_all = false
		if state.lattice.has_method("set_shown"):
			state.lattice.set_shown(fold_tick)
		if state.lattice.has_method("set_tight_cull"):
			state.lattice.set_tight_cull(tight_cull)
		if state.lattice.has_method("set_settle"):
			state.lattice.set_settle(BeltLattice.settle)
			state.lattice.set_drawn_tick(floori(fold_tick))
		if state.lattice.has_method("set_creep"):
			state.lattice.set_creep(BeltLattice.creep)
		if state.lattice.has_method("set_creep_flow"):
			state.lattice.set_creep_flow(BeltLattice.creep_flow)
		if state.lattice.has_method("set_creep_step"):
			state.lattice.set_creep_step(BeltLattice.creep_step)
		if state.lattice.has_method("set_unfreeze"):
			state.lattice.set_unfreeze(BeltLattice.unfreeze)
		if state.lattice.has_method("set_mask_tiled"):
			state.lattice.set_mask_tiled(BeltLattice.mask_tiled)
		if state.lattice.has_method("set_model_cap_near"):
			state.lattice.set_model_cap_near(BeltLattice.model_cap_near)
		if state.lattice.has_method("set_cap_anchor"):
			state.lattice.set_cap_anchor(Vector2(state.square.x, state.square.y), cam_led, cam_pos, cam_dir, cam_planes, state.sim_cap_d2)
		if state.lattice.has_method("set_lod_bands"):
			state.lattice.set_lod_bands(lod_split, lod_anchor, lod_d1, lod_d2, lod_jit)
		var lr: Dictionary = state.lattice.update(int(state.sim.tick), lat_view, lat_all, known, model_cap, full or not relook.is_empty(), dump != null, state.records.base,
			state.height, BeltLattice.on, BeltLattice.world, BeltLattice.piles, BeltLattice.unison, BeltLattice.world_all,
			BeltLattice.standing_obs)
		if state.lattice.has_method("get_cap_3d_slots"):
			lat_3d_slots = int(state.lattice.get_cap_3d_slots())
			lat_eligible_slots = int(state.lattice.get_cap_eligible_slots())
			lat_limit_d2 = float(state.lattice.get_cap_limit_d2())
		lat_written = lr["written"]
		lat_pages = lr["pages"]
		lat_mask_tiles = lr.get("mask_tiles", [])
		lat_mask_all = bool(lr.get("mask_all", false))
		lat_lanes = state.lattice.lanes_n
		lat_add = lr.get("added", PackedInt64Array())
		lat_del = lr.get("removed", PackedInt64Array())
		for k in lat_add:
			state.lat[int(k)] = true
		for k in lat_del:
			state.lat.erase(int(k))
		lat_unknown = lr["unknown"]
		if dump != null:
			# (A lane's slots written again in the update come after its holes: the newer record stands; a
			# hole in a lane the update stopped drawing isn't written: its slot went with the lane.)
			var went := {}
			for u in (lr["dump_gone"] as PackedInt64Array):
				went[u] = true
			var ids := PackedInt64Array()
			var recs := PackedFloat32Array()
			for k in hole_ids.size() / 8:
				if not went.has(hole_ids[k * 8]):
					ids.append_array(hole_ids.slice(k * 8, k * 8 + 8))
					recs.append_array(hole_recs.slice(k * BeltRecords.FLOATS, (k + 1) * BeltRecords.FLOATS))
			ids.append_array(lr["dump_ids"])
			recs.append_array(lr["dump_recs"])
			lat_dump = [ids, recs, lr["dump_gone"]]
		lat_usec = Time.get_ticks_usec() - tl

	## The lattice's kinds not dressed yet and its dump, after the records side's (in that order, as when the
	## lattice ran after it).
	func _lattice_merge() -> void:
		for kk in lat_unknown:
			if not unknown.has(kk):
				unknown.append(kk)
		if dump != null and not lat_dump.is_empty():
			dump_ids.append_array(lat_dump[0])
			dump_recs.append_array(lat_dump[1])
			dump_gone.append_array(lat_dump[2])

	func _apply_changes(ch: Dictionary) -> void:
		_run_native(ch)

	## (--belt-draw-native) The job from the changes on in BeltDrawNative (belt_draw_native.cpp: the same
	## as _set_view .. _write below, item for item); its results into this job's fields.
	func _run_native(ch: Dictionary) -> void:
		var params := {"fold": fold_tick, "lead": lead, "now_msec": now_msec, "full": full, "model_cap": model_cap,
			"sim_cap": sim_cap, "lat_cap_near": BeltLattice.on and BeltLattice.model_cap_near, "lat_limit_d2": lat_limit_d2,
			"lod_split": lod_split, "lod_anchor": lod_anchor, "lod_d1": lod_d1, "lod_d2": lod_d2, "lod_jit": lod_jit,
			"square": state.square, "base": state.records.base, "height": state.height, "dump": dump != null,
			"coalesce": coalesce, "view_cull": view_cull, "tight_cull": tight_cull, "lead_on": lead_on, "split_glide": split_glide, "gone_order": gone_order, "early": early, "early_stop": early_stop, "drop_square": drop_square, "hide_clear": hide_clear, "far_hold": far_hold, "far_tiles": far_tiles, "band_sweep": band_sweep,
			"view_all": view_all, "view": view, "watch": watch, "watch_all": watch_all,
			"pile_one": pile_one, "dump_parks": dump_parks, "cam_led": cam_led, "cam_pos": cam_pos, "cam_dir": cam_dir, "cam_planes": cam_planes,
			"later_tick": later_tick, "park_lat": park_lat, "ask": 1 if ask_view else 0, "ask_near": ask_near,
			"lat_no_bre": lat_no_bre, "anti_blink": anti_blink,
			"lat_add": lat_add, "lat_del": lat_del, "turn_id": BeltLattice.turn_id and BeltLattice.item_turns,
			"removed_now": removed_now_on, "rm_keys": PackedInt64Array(rm_keys_job),
			"drop_glide": drop_glide_on or drop_sim_on, "side_glide": side_glide_on,
			"side_glide_quick": side_glide_quick_on, "side_glide_len": side_glide_len_v,
			"verify_ease": verify_ease, "ease_rate": ease_rate, "ease_max": ease_max, "verify_keep": verify_keep, "keep_ticks": keep_ticks,
			"ask_starving_splitters": split_balance, "cut_guard": cut_guard,
			"sim_no_bre": sim_no_bre, "cap_fast": cap_fast,
			"walk_handover": walk_handover}
		if not loaded_lanes.is_empty():
			params["loaded_lanes"] = loaded_lanes
		if (drop_glide_on or drop_sim_on) and not state.drop_handoffs.is_empty():
			var dhu := PackedInt64Array()
			var dht := PackedInt64Array()
			for duid in state.drop_handoffs:
				dhu.append(int(duid))
				dht.append(int(state.drop_handoffs[duid]))
			params["drop_handoff_uid"] = dhu
			params["drop_handoff_tick"] = dht
		if not drop_cancels.is_empty():
			params["drop_cancel_uid"] = drop_cancels
		# (The looks and the far icons' chunks only when they changed: the native side keeps the last.)
		if known_new:
			params["known"] = known
		if not relook.is_empty():
			if state.draw.has_method("has_relook"):
				params["relook"] = PackedInt64Array(relook.keys())
			else:
				params["full"] = true  # (a library built before --belt-draw-relook: a full job, as before)
		if far_new:
			params["far_built"] = far_built
		state._last_draw_params = params.duplicate()
		state._last_draw_params.erase("known")
		state._last_draw_params.erase("far_built")
		state._last_draw_params.erase("relook")
		state._last_draw_params.erase("drop_cancel_uid")
		state._last_draw_params.erase("loaded_lanes")
		var res: Dictionary = state.draw.run_job(ch, params)
		if not State.draw_native:
			var live_uids := {}
			for duid in (state.sim.items_state()[0] as PackedInt64Array):
				live_uids[int(duid)] = true
				if not state.items.has(duid):
					state.items[duid] = _ItemCompat.new(state, int(duid))
			for old_uid in state.items.keys():
				if not live_uids.has(old_uid):
					state.items.erase(old_uid)
		elif not state.items.is_empty():
			state.items.clear()
		sim_3d = int(res.get("sim_3d", 0))
		sim_eligible = int(res.get("sim_eligible", 0))
		if res.has("sim_d2") and not (cap_fast and not BeltLattice.on):
			state.sim_cap_d2 = res["sim_d2"]
		if res.has("capped_lod_anchor"):
			state.capped_lod_anchor = res["capped_lod_anchor"]
		apply_usec = int(res.get("apply_usec", 0))
		renew_usec = int(res.get("renew_usec", 0))
		cap_usec = int(res.get("cap_usec", 0))
		write_usec = int(res.get("write_usec", 0))
		written = res.get("written", [])
		unknown = res.get("unknown", [])
		records_written += int(res.get("records_written", 0))
		changes = int(res.get("changes", 0))
		coalesced = int(res.get("coalesced", 0))
		early_n = int(res.get("early", 0))
		early_stop_n = int(res.get("early_stop", 0))
		renewed = int(res.get("renewed", 0))
		gone_n = int(res.get("gone_n", 0))
		parked = int(res.get("parked", 0))
		unparked = int(res.get("unparked", 0))
		resend.append_array(Array(res.get("resend", PackedInt64Array())))
		positions = res.get("positions", {})
		held_chunks = res.get("held_chunks", {})
		kept_chunks = res.get("kept_chunks", {})
		count = int(res.get("count", 0))
		kept_n = int(res.get("kept", 0))
		later_n = int(res.get("later", 0))
		lanes_n = int(res.get("lanes", 0))
		early_tries = int(res.get("early_tries", 0))
		drained = int(res.get("drained", 0))
		waiting_n = int(res.get("waiting", -1))
		ask_view_n = int(res.get("ask_view", 0))
		ask_lat_n = int(res.get("ask_lat", 0))
		ask_out_n = int(res.get("ask_out", 0))
		ask_held_n = int(res.get("ask_held", 0))
		lat_parks = int(res.get("lat_parks", 0))
		lat_unparks = int(res.get("lat_unparks", 0))
		lat_lanes_n = int(res.get("lat_lanes", 0))
		gauges = [int(res.get("slots", 0)), int(res.get("slots_hidden", 0)), int(res.get("parked_view", 0)),
			int(res.get("parked_lat", 0))]
		paths = res.get("paths")
		pages = res.get("pages", {})
		if dump != null:
			dump_ids = res.get("dump_ids", PackedInt64Array())
			dump_recs = res.get("dump_recs", PackedFloat32Array())
			dump_gone = res.get("dump_gone", PackedInt64Array())
			dump_paths = res.get("path_tex", PackedFloat32Array())

	## (view) The ground the records are planned for: the camera's view grown by VIEW_KEEP, set again when
	## the view leaves it. Returns whether it was set again (the parked items are looked at then).
	func _set_view() -> bool:
		if not view_cull or view_all:
			return false
		var keep: float = clampf(maxf(view.size.x, view.size.y) * 0.15, 2.0, 8.0) if tight_cull else VIEW_KEEP
		if state.planned_any and state.planned_view.encloses(view):
			if not tight_cull:
				return false
			if state.planned_view.size.x <= view.size.x + 2.0 * keep + 6.0 \
					and state.planned_view.size.y <= view.size.y + 2.0 * keep + 6.0:
				return false
		state.planned_view = view.grow(keep)
		state.planned_any = true
		return true

	## (view) Whether an item at line position `pos` of lane `key` with `reach` to go can show in the
	## planned view.
	func _in_view(key: int, pos: int, reach: int) -> bool:
		if not view_cull or view_all:
			return true
		var p := _point(key, float(pos))
		return state.planned_view.grow(VIEW_MARGIN + float(maxi(reach, 0)) / 256.0).has_point(Vector2(p.x, p.z))

	## (lattice) Whether a motion from line position `pos` of lane `key` over `reach` stays on lanes the
	## lattice draws: the lanes ahead of its lane's exit that the lattice draws go on that far.

	## A lane's meta, or (a lane dropped in this job's messages) what it was.
	func _meta_any(key: int) -> PackedInt32Array:
		var m: PackedInt32Array = state.lanes.get(key, PackedInt32Array())
		if m.is_empty() and dropped_meta.has(key):
			m = dropped_meta[key][0]
		return m

	## The counters that walk every slot and item (State.gauges): slots in use and those of items on lattice
	## lanes all along (which the mask hides), parked items out of view and for the lattice.

	## (--belt-draw-dump) This job's line and blobs (Job.dump); on the worker, jobs one after another.
	func _dump_write() -> void:
		var td := Time.get_ticks_usec()
		dump_no = dump_n
		dump_n += 1
		var ks: Array = dump_updates.keys()
		ks.sort()
		var hdr := {"n": dump_no, "fold": fold_tick, "sim": int(state.sim.tick), "data": state.data_tick, "base": state.records.base,
			"ms": usec / 1000.0, "sim_ms": sim_usec / 1000.0, "handle_ms": handle_usec / 1000.0, "apply_ms": apply_usec / 1000.0,
			"renew_ms": renew_usec / 1000.0, "write_ms": write_usec / 1000.0, "cap_ms": cap_usec / 1000.0,
			"recs": records_written, "changes": changes, "coalesced": coalesced, "early": early_n, "renewed": renewed, "gone": gone_n, "ticks": ticks, "skipped": skipped,
			"msgs": msgs.size(), "updates": ks, "items": count, "lanes": lanes_n, "asked": resend.size(),
			"later": later_n, "kept": kept_n, "full": full, "parked": parked, "unparked": unparked,
			"early_tries": early_tries, "drained": drained, "waiting": waiting_n, "lat_parks": lat_parks, "lat_unparks": lat_unparks,
			"asks": [ask_view_n, ask_lat_n, ask_out_n, ask_held_n, unknown_asked], "gauges": gauges,
			"view": [view.position.x, view.position.y, view.size.x, view.size.y] if not view_all else null,
			"native": state.draw != null, "lat_lanes": lat_lanes, "lat_ms": lat_usec / 1000.0,
			"lat_native": state.lattice != null and not (state.lattice is BeltLattice),
			# (The simulation's own counters, cumulative: stepping, relinking, loads and checks (usec), line steps,
			# why lines were stepped next tick; tools/belt_view_check.py takes their differences.)
			"sim_us": [state.sim.us_step, state.sim.us_relink, state.sim.us_queue] if "us_step" in state.sim else null,
			"line_steps": state.sim.n_line_steps if "n_line_steps" in state.sim else null,
			"why": Array(state.sim.why_tick) if "why_tick" in state.sim else null,
			"ni": dump_ids.size() / 8, "ng": dump_gone.size(), "paths": dump_paths.size() if paths != null else 0}
		dump.store_line(JSON.stringify(hdr))
		if not dump_ids.is_empty():
			dump.store_buffer(dump_ids.to_byte_array())
			dump.store_buffer(dump_recs.to_byte_array())
		if not dump_gone.is_empty():
			dump.store_buffer(dump_gone.to_byte_array())
		if paths != null:
			dump.store_buffer(dump_paths.to_byte_array())
		dump.flush()
		dump_usec = Time.get_ticks_usec() - td

	## (read_apply) The tick of each lane's first read in the job's messages: its meta (`lm`) takes effect
	## then, not when the message comes (BeltSim.set_lane_at).
	func _read_ticks() -> void:
		read_at.clear()
		new_geo.clear()
		# (replace_at: the places of the lanes set, when some lane is dropped; the parts of an update come together.)
		var drops := false
		if replace_at:
			for msg: Dictionary in msgs:
				drops = drops or msg.get("dl") is Array or msg.get("dl") is PackedInt64Array
		for msg: Dictionary in msgs:
			if msg.get("t") != "bs":
				continue
			var k := int(msg.get("k", 0))
			var lm = msg.get("lm")
			if drops and (lm is Array or lm is PackedInt64Array):
				var a = lm
				for i in range(0, a.size() - 11, 12):
					var lkey := int(a[i])
					if k >= int(state._lane_tick.get(lkey, -1)):
						new_geo[Vector4i(int(a[i + 4]), int(a[i + 5]), int(a[i + 8]), int(a[i + 9]))] = lkey
			var sl = msg.get("sl")
			if not (sl is Array or sl is PackedInt64Array):
				continue
			var a2 = sl
			var i := 0
			while i + 2 < a2.size():
				var key := int(a2[i])
				var at := int(a2[i + 1])
				if k >= int(state._lane_tick.get(key, -1)) and (not read_at.has(key) or at < int(read_at[key])):
					read_at[key] = at
				i += 3 + clampi(int(a2[i + 2]), 0, (a2.size() - i - 3) / 4) * 4

	## (--inserter-handoff) An `ie` message (inserters.lua: [kind, unit, tick, a, b, c, hand x, hand y, belt]
	## x n, delta-coded with z 1): a hand's pick from a belt (picked, with its belt) becomes the simulation's
	## take of the items nearest the hand on that tick (as many as the pick added to the hand), an item put
	## on a belt (placed: [6, unit, tick, lane, line position, uid, item, stack, belt]) its put; each record
	## once (the mod sends each a few times).
	## (drop_show_now) Where a Z drop at (x, y) (1/256 tile) lands: the nearest place on a lane drawn within DROP_REACH,
	## as the game puts it on the lane nearest the spot (its lanes taken as the simulation takes a hand's: by their
	## exit, middle and entry). None off the belts.
	## (--belt-drop-glide) Builds a sampled glide path [elapsed_ticks, x, y, z, ...] along the lane chain from
	## (key0, pos0) at `alpha` * belt_speed, clamped to dead ends, circuit-disabled belts, underground
	## tunnels, and standing items ahead (lane_fronts). Evaluated on the main thread each frame without touching state.
	func _drop_track(key0: int, pos0: float, alpha := DROP_GLIDE_ALPHA) -> PackedFloat32Array:
		var pts := PackedFloat32Array()
		var p0 := _point(key0, pos0)
		pts.append(0.0)
		pts.append(p0.x)
		pts.append(p0.y)
		pts.append(p0.z)
		if alpha <= 0.0 or not state.lanes.has(key0):
			return pts
		var chain := PackedInt64Array()
		var seen := {}
		var k := key0
		var total_dist := 0.0
		while k != 0 and state.lanes.has(k) and not seen.has(k) and chain.size() < 32:
			var m: PackedInt32Array = state.lanes[k]
			if m[0] == BeltSim.UG_HIDDEN:
				break
			seen[k] = true
			chain.append(k)
			total_dist += pos0 if chain.size() == 1 else float(m[1])
			if total_dist >= 2048.0:
				break
			k = int(state.sim.next_of(k))
		if chain.is_empty():
			return pts
		var fronts: PackedInt32Array = state.sim.lane_fronts(chain, 0)
		var t_acc := 0.0
		for ci in chain.size():
			var lk: int = chain[ci]
			var m: PackedInt32Array = state.lanes[lk]
			var kind := m[0]
			var length := float(maxi(m[1], 1))
			var spd := float(m[2])
			var unit := (lk - 1) / 8 if lk > 0 else 0
			if spd <= 0.0 or state.off_units.has(unit):
				break
			var start_p := pos0 if ci == 0 else length
			var end_p := 0.0
			var blocked := false
			var fp: int = fronts[ci * 3]
			var fv: int = fronts[ci * 3 + 1]
			var cnt: int = fronts[ci * 3 + 2]
			if fp >= 0 and fv <= 0:
				var block_p := float(fp + cnt * BeltSim.GAP)
				if ci == 0:
					if float(fp) < start_p:
						end_p = minf(start_p, block_p)
						blocked = true
				else:
					end_p = minf(start_p, block_p)
					blocked = true
			var seg_dist := start_p - end_p
			if seg_dist <= 0.001:
				if blocked:
					break
				continue
			var glide_spd := alpha * spd
			var seg_dt := seg_dist / glide_spd
			if kind == BeltSim.CURVE:
				var n := clampi(ceili(seg_dist / (SPACING * 256.0)), 1, 16)
				for j in range(1, n + 1):
					var frac := float(j) / float(n)
					var q := _point(lk, start_p - seg_dist * frac)
					pts.append(t_acc + seg_dt * frac)
					pts.append(q.x)
					pts.append(q.y)
					pts.append(q.z)
			else:
				var q := _point(lk, end_p)
				pts.append(t_acc + seg_dt)
				pts.append(q.x)
				pts.append(q.y)
				pts.append(q.z)
			t_acc += seg_dt
			if blocked or t_acc >= 240.0:
				break
		return pts

	## (--belt-drop-glide) Evaluates a drop glide track at elapsed ticks `dt` since t_start.
	static func _drop_eval(pts: PackedFloat32Array, dt: float) -> Vector3:
		var n := pts.size() / 4
		if n <= 0:
			return Vector3.ZERO
		if n == 1 or dt <= pts[0]:
			return Vector3(pts[1], pts[2], pts[3])
		var last := (n - 1) * 4
		if dt >= pts[last]:
			return Vector3(pts[last + 1], pts[last + 2], pts[last + 3])
		for i in range(0, last, 4):
			var t0 := pts[i]
			var t1 := pts[i + 4]
			if dt <= t1:
				var f := 0.0 if t1 <= t0 else clampf((dt - t0) / (t1 - t0), 0.0, 1.0)
				return Vector3(lerpf(pts[i + 1], pts[i + 5], f), lerpf(pts[i + 2], pts[i + 6], f), lerpf(pts[i + 3], pts[i + 7], f))
		return Vector3(pts[last + 1], pts[last + 2], pts[last + 3])

	const DROP_REACH := 154  # (0.6 tile, as the bridge's PLACE_NEAR)
	func _drop_place(msg: Dictionary) -> void:
		var x := float(msg.get("x", 0))
		var y := float(msg.get("y", 0))
		var best_d := float(DROP_REACH * DROP_REACH)
		var best_key := 0
		var best_pos := 0.0
		for key: int in state.lanes:
			var m: PackedInt32Array = state.lanes[key]
			if absf(m[5] - x) > 512.0 or absf(m[6] - y) > 512.0 or m[0] == BeltSim.UG_HIDDEN:
				continue
			var half := float(maxi(m[1], 1)) * 0.5
			for s in 2:
				var ax := float(m[3] if s == 0 else m[5])
				var ay := float(m[4] if s == 0 else m[6])
				var dx := float(m[5] if s == 0 else m[7]) - ax
				var dy := float(m[6] if s == 0 else m[8]) - ay
				var ll := dx * dx + dy * dy
				var f := clampf(((x - ax) * dx + (y - ay) * dy) / ll, 0.0, 1.0) if ll > 0.0 else 0.0
				var qx := ax + dx * f - x
				var qy := ay + dy * f - y
				var d2 := qx * qx + qy * qy
				if d2 < best_d:
					best_d = d2
					best_key = key
					best_pos = half * (float(s) + f)
		var fid := int(msg.get("f", -1))
		if fid > 0:
			# (--zdrop-anim) The pick-up flown backwards: nothing on the belt till the game's item comes on (its put,
			# drawn when the drawn clock reaches it), the flight landing then (_drop_fly_put, BeltItems._drop_flights_heard).
			if best_key != 0:
				var fp := _point(best_key, best_pos)
				drop_flights.append([fid, Vector3(fp.x, fp.y, fp.z)])
				state.drop_fly_wait.append([fid, int(msg.get("i", 0)), now_msec])
				if zdrop_land_on and drop_sim_on:
					# (--zdrop-wait=land) A stand-in in the simulation now, unseen till the flight's end (`fe`, drawn
					# ticks) and put on the game's tick at the drop (`pt`): if the bridge's put comes in time the flight
					# lands on it and the stand-in never shows; if late or never, the flight lands on the stand-in.
					_drop_sim_place(int(msg.get("i", 0)), best_key, best_pos, int(msg.get("pt", -1)), float(msg.get("fe", -1.0)))
			return
		if best_key != 0 and drop_sim_on:
			_drop_sim_place(int(msg.get("i", 0)), best_key, best_pos)
			return
		if best_key != 0:
			var p := _point(best_key, best_pos)
			var pos3 := Vector3(p.x, p.y, p.z)
			var item_id := int(msg.get("i", 0))
			state.drop_seq += 1
			var did := state.drop_seq
			var track := _drop_track(best_key, best_pos) if drop_glide_on else PackedFloat32Array([0.0, pos3.x, pos3.y, pos3.z])
			state.drop_pending.append([did, item_id, fold_tick, now_msec])
			drops.append([item_id, pos3, fold_tick, track, did])

	## (--belt-drop-sim) A Z drop that lands on lane `key` at line position `pos`: the item goes into the simulation at
	## once, there, under an id of its own (DROP_SIM_UID0 on: never a game's), as an inserter's put does (its HAND_PUT), on the
	## simulation's tick, shown from the drawn tick (drop_handoffs: Item.show_at), so it is drawn now, standing where it
	## landed till that tick and then going with its lane as any simulated item: stopped by the items ahead, drawn by
	## the records, BeltDrawNative or the lattice alike. No stand-in card, no glide. The bridge's put of the game's item
	## (`ie` kind 6 with no inserter, _drop_sim_put) takes it off on the put's tick, the game's item coming on then.
	## (--belt-drop-sim) Our own drops' ids start past any game's (Factorio's unique ids are 32-bit): not negative, as
	## the native item maps keep -1 for an empty slot.
	const DROP_SIM_UID0 := 1 << 40
	## (--zdrop-wait=land) `at_min`: the game's tick at the drop, the stand-in put no earlier (so it runs with the game's
	## item, not ahead of it); `show`: the drawn tick it shows from (the flight's end), else at once; it waits
	## DROP_LAND_WAIT_MSEC for the bridge's put, not DROP_SHOW_MSEC.
	func _drop_sim_place(item_id: int, key: int, pos: float, at_min := -1, show := -1.0) -> void:
		var sim := state.sim
		if item_id <= 0 or int(sim.tick) < 0 or fold_tick < 0.0:
			return
		state.drop_seq += 1
		var prov := DROP_SIM_UID0 + state.drop_seq
		var at := maxi(maxi(int(sim.tick), floori(fold_tick)), at_min)
		var m: PackedInt32Array = state.lanes.get(key, PackedInt32Array())
		var p := clampi(roundi(pos), 0, maxi(m[1] - 1, 0) if not m.is_empty() else 0)
		sim.put_at(at, key, prov, item_id, 1, p, 0)
		state.drop_handoffs[prov] = floori(show) if show >= 0.0 else floori(fold_tick)
		state.drop_prov.append([prov, item_id, now_msec, at, DROP_LAND_WAIT_MSEC if show >= 0.0 else DROP_SHOW_MSEC])

	## (--belt-drop-sim) The bridge's put of a Z drop's item (`item`, on tick `t`): the oldest of our own drops of that
	## item still waiting leaves the simulation on that tick, the game's item (put_at, by the caller) coming on then.
	## Returns whether one matched.
	func _drop_sim_put(t: int, item: int) -> bool:
		for k in state.drop_prov.size():
			var pe: Array = state.drop_prov[k]
			if int(pe[1]) == item:
				state.drop_prov.remove_at(k)
				# (Never before its own put: a take ahead of the put would miss and leave it for good. A put heard late,
				# its tick behind the simulation's, comes on at the simulation's tick: the stand-in leaves then too.)
				var at := t
				if pe.size() > 3 and zdrop_land_on:
					at = maxi(maxi(t, int(pe[3])), int(state.sim.tick))
				state.sim.take_uid_at(at, int(pe[0]))
				return true
		return false

	## (--belt-drop-sim) Our own drops the bridge never told a put of (out of reach, the belt full there, an older
	## bridge) leave the simulation after DROP_SHOW_MSEC.
	## (--zdrop-anim) The bridge's put of a Z drop's `item` on tick `t` at lane `key` position `pos`: the oldest flying
	## drop of that item still waiting lands on that tick, where the game put it. Ones never put go after DROP_SHOW_MSEC.
	func _drop_fly_put(t: int, item: int, key: int, pos: float) -> void:
		var kept: Array = []
		var done := false
		for pe: Array in state.drop_fly_wait:
			if now_msec - int(pe[2]) > DROP_SHOW_MSEC:
				continue
			if not done and int(pe[1]) == item:
				done = true
				var q := _point(key, pos)
				drop_lands.append([int(pe[0]), t, Vector3(q.x, q.y, q.z)])
			else:
				kept.append(pe)
		state.drop_fly_wait = kept

	func _drop_sim_expire() -> void:
		if not state.drop_fly_wait.is_empty() and now_msec - int(state.drop_fly_wait[0][2]) > DROP_SHOW_MSEC:
			var fw: Array = []
			for fe: Array in state.drop_fly_wait:
				if now_msec - int(fe[2]) <= DROP_SHOW_MSEC:
					fw.append(fe)
			state.drop_fly_wait = fw
		if state.drop_prov.is_empty():
			return
		var kept: Array = []
		for pe: Array in state.drop_prov:
			if now_msec - int(pe[2]) > (int(pe[4]) if pe.size() > 4 else DROP_SHOW_MSEC):
				# (Refused, or its put lost: gone where the simulation is now, never before its own put.)
				state.sim.take_uid_at(maxi(maxi(int(state.sim.tick), 0), int(pe[3]) if pe.size() > 3 else 0), int(pe[0]))
			else:
				kept.append(pe)
		state.drop_prov = kept

	func _handle_ie(msg: Dictionary) -> void:
		var list = msg.get("l")
		if not (list is Array):
			return
		var a: Array = list
		var deltas := int(msg.get("z", 0)) == 1
		var v := PackedInt64Array([0, 0, 0, 0, 0, 0, 0, 0, 0])
		var sim := state.sim
		var k := int(msg.get("k", 0))
		var hu = msg.get("hu")
		if hu is Array:
			for u in hu:
				now_u.append(int(u))
		var i := 0
		while i + 8 < a.size():
			for j in 9:
				v[j] = v[j] + int(a[i + j]) if deltas else int(a[i + j])
			i += 9
			var kind := v[0]
			var unit := v[1]
			var t := v[2]
			var seen := "%d:%d:%d:%d" % [kind, unit, t, v[3] if kind != InserterArms.EV_PLACED else v[5]]
			if state.ie_seen.has(seen):
				continue
			state.ie_seen[seen] = t
			# (P5: the inserter's own events win over the chains' predictions: the predictor told first.)
			if Job.predict and unit > 0:
				var pk := kind == InserterArms.EV_PICKED
				var pp := kind == InserterArms.EV_PLACED
				state.predict.note_ie(sim, unit, t, pk, v[5] if pp else 0, v[4] if pp else -1, kind == InserterArms.EV_GONE)
			if _verify_hand_active() and unit > 0 and (kind == InserterArms.EV_GONE or kind == InserterArms.EV_PICKED or kind == InserterArms.EV_PLACED or kind == 2 or kind == 3 or kind == 4):
				var is_gone := kind == InserterArms.EV_GONE
				var is_placed := kind == InserterArms.EV_PLACED
				sim.hsw_note_ie(unit, t, is_gone, v[3] if is_placed else 0, v[5] if is_placed else 0, v[6] if is_placed else 0)
			if not InserterArms.handoff:
				continue
			if kind == InserterArms.EV_PICKED:
				var last: int = state.hand_count.get(unit, -1)
				state.hand_count[unit] = v[3]
				if v[8] != 0:
					var n := v[3] - last if last >= 0 and v[3] > last else 1
					sim.take_at(t, v[8], v[4], n, v[6], v[7], unit, v[5])
					ie_n += 1
					if t > int(sim.tick) and int(sim.tick) >= 0:
						for pu in sim.peek_take(t, v[8], v[4], n, v[6], v[7], v[5]):
							peek_u.append(pu)
							peek_t.append(t)
							peek_i.append(unit)
			elif kind == InserterArms.EV_PLACED:
				var duid := v[5]
				var track := PackedFloat32Array()
				var handoff := t
				var did := -1
				var item_pos3 := Vector3.ZERO
				if unit == 0 and not state.drop_fly_wait.is_empty():
					_drop_fly_put(t, v[6], v[3], float(v[4]))
				if unit == 0 and drop_sim_on:
					_drop_sim_put(t, v[6])
				elif unit == 0:  # (drop_show_now: a Z drop the bridge put, found where it went)
					var lane_key := v[3]
					var lane_pos := float(v[4])
					var ditem := v[6]
					var q := _point(lane_key, lane_pos)
					item_pos3 = Vector3(q.x, q.y, q.z)
					var matched_pe: Array = []
					var kept_pending: Array = []
					for pe: Array in state.drop_pending:
						if now_msec - int(pe[3]) <= DROP_SHOW_MSEC:
							if matched_pe.is_empty() and int(pe[1]) == ditem:
								matched_pe = pe
								did = int(pe[0])
							else:
								kept_pending.append(pe)
					state.drop_pending = kept_pending
					var lm_arr: PackedInt32Array = state.lanes.get(lane_key, PackedInt32Array())
					var punit := (lane_key - 1) / 8 if lane_key > 0 else 0
					var can_glide := drop_glide_on and not matched_pe.is_empty() and not state.lat.has(lane_key) \
						and not lm_arr.is_empty() and lm_arr[0] != BeltSim.UG_HIDDEN and not state.off_units.has(punit)
					if can_glide:
						var lag := maxf(0.0, float(t) - float(matched_pe[2]))
						var raw_extra := ceili(lag * DROP_GLIDE_ALPHA / (1.0 - DROP_GLIDE_ALPHA))
						var extra := mini(raw_extra, DROP_MAX_CATCHUP)
						var eff_alpha := float(extra) / (lag + float(extra)) if extra > 0 and lag > 0.0 else 0.0
						if eff_alpha > 0.0:
							# Build track before sim.put_at so the newly inserted item does not self-block lane_fronts.
							track = _drop_track(lane_key, lane_pos, eff_alpha)
						if track.size() > 4 and extra > 0:
							handoff = t + extra
							state.drop_handoffs[duid] = handoff
						else:
							track = PackedFloat32Array([0.0, item_pos3.x, item_pos3.y, item_pos3.z])
					else:
						track = PackedFloat32Array([0.0, item_pos3.x, item_pos3.y, item_pos3.z])
				sim.put_at(t, v[3], v[5], v[6], v[7], v[4], unit)
				ie_n += 1
				if unit == 0 and not drop_sim_on:
					drop_puts.append([v[6], t, item_pos3, handoff, duid, track, did])
			elif kind == InserterArms.EV_GONE:
				state.hand_count.erase(unit)
			else:
				state.hand_count[unit] = v[3]
		if k - state.ie_swept >= 300:
			state.ie_swept = k
			for key: String in state.ie_seen.keys():
				if int(state.ie_seen[key]) < k - 600:
					state.ie_seen.erase(key)

	## (G4a, --belt-verify-hand) Hand-puts swing/take/blocked/landed/gone records (`hsw`, stride 11).
	func _handle_hsw(msg: Dictionary) -> void:
		if not _verify_hand_active():
			return
		var list = msg.get("l")
		if not (list is Array or list is PackedInt64Array):
			return
		var a = list
		var deltas := int(msg.get("z", 0)) == 1
		var v := PackedInt64Array([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
		var sim := state.sim
		var i := 0
		while i + 10 < a.size():
			for j in 11:
				v[j] = v[j] + int(a[i + j]) if deltas else int(a[i + j])
			i += 11
			var kind := v[0]
			var unit := v[1]
			var t := v[2]
			var item := v[3]
			var count := v[4]
			var quality := v[5]
			var ticks := v[6]
			var belt := v[7]
			var line := v[8]
			var place := v[9]
			var since := v[10]
			if kind == 1:
				sim.hsw_swing(t, unit, item, count, quality, ticks, belt, line, place, since)
				if Job.predict and BeltPredict.mach:
					state.predict.note_hsw(unit, t)
			elif kind == 2:
				sim.hsw_take(t, unit, item, count, belt, line, place, ticks)
				if Job.predict and BeltPredict.mach:
					state.predict.note_hsw(unit, t)
			elif kind == 3:
				sim.hsw_blocked(t, unit)
			elif kind == 4:
				sim.hsw_landed(t, unit, item, count, belt)
			elif kind == 5:
				sim.hsw_gone(t, unit)

	## (--inserter-handoff) The holes the simulation's takes leave in the lattice's lanes (`holes`), from the
	## changes before the lattice's update, which runs ahead of the records' side.
	func _take_holes(ch: Dictionary) -> void:
		var hw: PackedInt32Array = ch.get("hand_why", PackedInt32Array())
		if hw.is_empty():
			return
		var ht: PackedInt64Array = ch["hand_tick"]
		var hk: PackedInt64Array = ch["hand_key"]
		var hp: PackedInt32Array = ch["hand_pos"]
		var hi: PackedInt64Array = ch["hand_ins"]
		var now := floori(fold_tick)
		for j in hw.size():
			if hw[j] != BeltSim.HAND_TAKEN:
				continue
			if PickUp.hide_now and hi[j] == 0 and ht[j] > now:
				# (--pickup-hide-now) F's take (no inserter): its hole from the drawn tick, where the item was then
				# (a moving lane's an earlier, further-back place), so it goes as it starts flying.
				var v := _lattice_speed(int(hk[j]))
				if v >= 0:
					holes.append([hk[j], now, hp[j] + v * (ht[j] - now)])
					if BeltLattice.sim_full and BeltSim.take_sync:
						if state.lattice.has_method("feed_gone"):
							state.lattice.feed_gone(int(hk[j]), int(ht[j]))
						_feed_gone(int(hk[j]))
					continue
			holes.append([hk[j], ht[j], hp[j]])
			if BeltLattice.sim_full and BeltSim.take_sync:
				if state.lattice.has_method("feed_gone"):
					state.lattice.feed_gone(int(hk[j]), int(ht[j]))
				_feed_gone(int(hk[j]))

	## A lane's lattice speed (1/256 tile a tick, 0 standing), -1 when the lattice doesn't draw it.
	func _lattice_speed(key: int) -> int:
		var lat = state.lattice
		if lat == null:
			return -1
		if lat.has_method("drawn_speed"):
			return int(lat.drawn_speed(key))
		var ln = lat.drawn.get(key)
		return -1 if ln == null else maxi(0, int(ln.v))

	## (--inserter-handoff) The simulation's takes and puts: a taken item's record hides on the take's tick
	## (the shader; it goes from the records as any item gone, in the job whose drawn tick passes it), and
	## each is told to the arms (where the item is then) for the hand to meet it.
	func _hands(ch: Dictionary) -> void:
		var hu: PackedInt64Array = ch.get("hand_uid", PackedInt64Array())
		if hu.is_empty():
			return
		var ht: PackedInt64Array = ch["hand_tick"]
		var hi: PackedInt64Array = ch["hand_ins"]
		var hk: PackedInt64Array = ch["hand_key"]
		var hp: PackedInt32Array = ch["hand_pos"]
		var hw: PackedInt32Array = ch["hand_why"]
		for j in hu.size():
			var x := NAN
			var z := NAN
			if hw[j] == BeltSim.HAND_TAKEN or hw[j] == BeltSim.HAND_PUT:
				var p := _point(int(hk[j]), float(hp[j]))
				x = p.x
				z = p.z
			hands.append([hw[j], hi[j], ht[j], hu[j], x, z])



	func _filter_sl(sl_v: Variant, k: int) -> Variant:
		if not (sl_v is Array or sl_v is PackedInt64Array):
			return sl_v
		var sz: int = sl_v.size()
		var stale := false
		var i := 0
		while i + 2 < sz:
			var key := int(sl_v[i])
			var n := clampi(int(sl_v[i + 2]), 0, (sz - i - 3) / 4)
			if k < int(state._lane_tick.get(key, -1)):
				stale = true
				break
			i += 3 + n * 4
		if not stale:
			i = 0
			while i + 2 < sz:
				var key := int(sl_v[i])
				var n := clampi(int(sl_v[i + 2]), 0, (sz - i - 3) / 4)
				if state.removed_keys.is_empty() or not state.removed_keys.has(key):
					state._lane_tick[key] = k
				i += 3 + n * 4
			return sl_v
		var out := PackedInt64Array()
		i = 0
		while i + 2 < sz:
			var key := int(sl_v[i])
			var at := int(sl_v[i + 1])
			var n := clampi(int(sl_v[i + 2]), 0, (sz - i - 3) / 4)
			var step := 3 + n * 4
			if k >= int(state._lane_tick.get(key, -1)):
				if state.removed_keys.is_empty() or not state.removed_keys.has(key):
					state._lane_tick[key] = k
				var base := out.size()
				out.resize(base + step)
				out[base] = key
				out[base + 1] = at
				out[base + 2] = n
				for j in n * 4:
					out[base + 3 + j] = int(sl_v[i + 3 + j])
			i += step
		return out

	func _filter_of(of_v: Variant, k: int) -> Variant:
		if not (of_v is Array or of_v is PackedInt64Array):
			return of_v
		var sz: int = of_v.size()
		var stale := false
		for i in range(0, sz - 1, 2):
			if k < int(state._off_tick.get(int(of_v[i]), -1)):
				stale = true
				break
		if not stale:
			for i in range(0, sz - 1, 2):
				var unit := int(of_v[i])
				state._off_tick[unit] = k
				if int(of_v[i + 1]) == 1:
					state.off_units[unit] = true
				else:
					state.off_units.erase(unit)
			return of_v
		var out := PackedInt64Array()
		for i in range(0, sz - 1, 2):
			var unit := int(of_v[i])
			if k >= int(state._off_tick.get(unit, -1)):
				state._off_tick[unit] = k
				var ov := int(of_v[i + 1])
				if ov == 1:
					state.off_units[unit] = true
				else:
					state.off_units.erase(unit)
				out.append(unit)
				out.append(ov)
		return out

	func _filter_lane_stride(raw_v: Variant, k: int, stride: int) -> Variant:
		if not (raw_v is Array or raw_v is PackedInt64Array):
			return raw_v
		var sz: int = raw_v.size()
		var stale := false
		for i in range(0, sz - (stride - 1), stride):
			if k < int(state._lane_tick.get(int(raw_v[i]), -1)):
				stale = true
				break
		if not stale:
			return raw_v
		var out := PackedInt64Array()
		for i in range(0, sz - (stride - 1), stride):
			if k >= int(state._lane_tick.get(int(raw_v[i]), -1)):
				for j in stride:
					out.append(int(raw_v[i + j]))
		return out

	## One part of an update (`bs`): lanes' meta first, then their items, checks, drops, switches.
	func _handle(msg: Dictionary) -> void:
		if msg.get("t") == "zp":
			_drop_place(msg)
			return
		if msg.get("t") == "_hsw_ins":
			if _verify_hand_active():
				state.sim.set_inserter(int(msg["u"]), int(msg["px"]), int(msg["py"]), int(msg["dx"]), int(msg["dy"]), int(msg["bs"]))
			return
		if msg.get("t") == "_hsw_del":
			if _verify_hand_active():
				state.sim.drop_inserter(int(msg["u"]))
			return
		if msg.get("t") == "hsw":
			if _verify_hand_active():
				_handle_hsw(msg)
			return
		if msg.get("t") == "ie":
			if InserterArms.handoff or _verify_hand_active():
				_handle_ie(msg)
			return
		if msg.get("t") != "bs":
			return
		var sim := state.sim
		var k := int(msg.get("k", 0))
		began = true
		if dump != null:
			dump_updates[k] = true
		last_tick = maxi(last_tick, k)
		state.data_tick = maxi(state.data_tick, k)
		if state.records.base < 0.0:
			state.records.base = float(k) - 600.0
		if k >= state._square_tick:
			state._square_tick = k
			if msg.has("p"):
				state.period = int(msg["p"])
			if msg.has("fr"):
				state.square = Vector3(int(msg.get("fx", 0)) / 256.0, int(msg.get("fy", 0)) / 256.0, int(msg.get("fr", 0)))
				if walk_handover:
					if state.square_ticks.is_empty() and k > 0:
						state.square_ticks.append([0, state.square])
					state.square_ticks.append([k, state.square])
			if int(msg.get("part", 1)) == 1 and (msg.has("ld") or msg.has("w") or msg.has("fr")):
				var is_ld := int(msg.get("ld", 0)) == 1
				if is_ld and not state.loading_ld:
					state.load_start_tick = k
				state.loading_ld = is_ld
				if not is_ld:
					state.load_start_tick = -1
		# (A binary part's lists are PackedInt64Array in the same layout: wire_decode.gd.)
		var lm = msg.get("lm")
		if (lm is Array or lm is PackedInt64Array):
			var a = lm
			for i in range(0, a.size() - 11, 12):
				var key := int(a[i])
				if k < int(state._lane_tick.get(key, -1)):
					continue
				if not state.removed_keys.is_empty() and state.removed_keys.has(key):
					continue  # (removed_now: a belt Zenith took away, read before it went)
				state._lane_tick[key] = k
				var raw := PackedInt32Array([int(a[i + 1]), int(a[i + 2]), int(a[i + 3]), int(a[i + 4]), int(a[i + 5]),
					int(a[i + 6]), int(a[i + 7]), int(a[i + 8]), int(a[i + 9])])
				state.lanes_raw[key] = raw
				var meta := LaneInset.shifted(raw, state.lane_inset)  # (drawn; the simulation below keeps raw)
				if walk_handover and not state.lanes.has(key):
					state.unapplied_lanes[key] = true
				if not state.lanes.has(key) or (state.lanes[key] as PackedInt32Array) != meta:
					state.lanes_moved = true
				dropped_meta.erase(key)
				if not state.drop_at.is_empty():
					# (Sent again: no longer dropped later.)
					state.drop_at = state.drop_at.filter(func(e: Array) -> bool: return int(e[1]) != key)
				state.lanes[key] = meta
				if meta[0] == BeltSim.CURVE:
					state.arcs[key] = _arc(meta)
				if state.draw != null:
					state.draw.set_lane(key, meta)
				if not (state.lattice is BeltLattice):
					state.lattice.set_lane(key, meta, state.arcs.get(key, PackedFloat64Array()))
				# (next < 0: the lane leads out of what is sent, into -next when the bridge knows it, -1
				# otherwise; till that lane comes its front follows the bridge's reads.)
				var nxt := int(a[i + 11])
				var at: int = read_at.get(key, -1) if read_apply else -1
				if at >= 0:
					sim.set_lane_at(at, key, raw[0], raw[1], raw[2], Vector2i(raw[3], raw[4]), Vector2i(raw[5], raw[6]),
						Vector2i(raw[7], raw[8]), int(a[i + 10]), -nxt if nxt < -1 else maxi(nxt, 0), nxt < 0)
				else:
					sim.set_lane(key, raw[0], raw[1], raw[2], Vector2i(raw[3], raw[4]), Vector2i(raw[5], raw[6]),
						Vector2i(raw[7], raw[8]), int(a[i + 10]), -nxt if nxt < -1 else maxi(nxt, 0))
					sim.set_out_edge(key, nxt < 0)
		var dl = msg.get("dl")
		if (dl is Array or dl is PackedInt64Array):
			for key in dl:
				var ki := int(key)
				if k < int(state._lane_tick.get(ki, -1)):
					continue
				state._lane_tick[ki] = k
				if not state.removed_keys.is_empty() and state.removed_keys.erase(ki):
					_drop_now(ki, false)  # (removed_now: gone already; never mark dropped for far-lane hold)
					continue
				if not new_geo.is_empty() and _drop_later(ki):
					continue
				_drop_now(ki)
		# lg: the bridge's lane groups (after dl: a dropped lane leaves its group first); --belt-verify-groups-log.
		if msg.has("lg") or not state.groups.of_lane.is_empty():
			state.groups.take(msg, k)
			# (belt-predict P7) The lanes whose group changed told to the simulation (cuts its lines with
			# --belt-verify-groups).
			state.groups.push_groups(sim)
		if BeltGroups.log_on:
			state.groups.maybe_log(sim, state.lanes.size(), Time.get_ticks_msec())
		# gs: the bridge's lane groups' summaries (`/f3d-bs grp_sum`); --belt-verify-summary-log compares them at their
		# tick (_step_to) and changes nothing.
		if msg.has("gs") or BeltGroups.sum_log_on:
			state.groups.take_gs(msg, sim)
		# gr: whole group reads asked for (`gre`, --belt-verify-atomic), into the simulation once every lane came.
		if msg.has("gr"):
			# (--belt-verify-exact) The bridge serves whole group reads: a partial line's read may now wait for one.
			sim.set("exact_gr_served", true)
			state.groups.take_gr(msg, sim)
		if BeltGroups.sum_log_on:
			state.groups.maybe_log_sums(Time.get_ticks_msec())
		# ss / sv / sb: the bridge's sources' schedule (`/f3d-bs sched_send`); --belt-verify-sched-log.
		if msg.has("ss") or msg.has("sv") or msg.has("sb"):
			state.sched.take(msg)
			BeltPredict.drill_drift = Job.drill_drift
			if ((Job.predict and sim.has_method("pred_put_at")) or BeltPredict.drill_drift) and msg.has("sv"):
				state.predict.take(msg, sim, state.sched)
		if BeltSched.log_on:
			state.sched.maybe_log(Time.get_ticks_msec())
		if BeltVerifyStats.on:  # (--belt-verify-hud) the schedule's and the groups' figures, once a second each
			state.sched.report(Time.get_ticks_msec())
			state.groups.report(sim, Time.get_ticks_msec())
			if Job.predict:
				state.predict.report(state.sched)
				state.predict.loader_report(sim)
		# sx: splitter crossing hints, [unit, side, tick, out0, out1, in0, in1, ...] (split_hints; before the reads:
		# both decoders' reads land in the queue, the hints beside it).
		var sx = msg.get("sx")
		if (sx is Array or sx is PackedInt64Array) and Job.split_hints and sim.has_method("add_split_hint"):
			var a8 = sx
			var packed_ok: bool = Job.split_packed and sim.has_method("add_split_packed")
			for i in range(0, a8.size() - 6, 7):
				if int(a8[i + 3]) == -1:
					# (A packed row, [unit, side, tick, -1, since, f0, f1]: the fronts held; off, left out.)
					if sxp_log != null:
						sxp_log.store_line(JSON.stringify([k, int(a8[i + 2]), int(a8[i + 4]), int(a8[i + 5]), int(a8[i + 6]),
							int(sim.tick), sxp_drawn, int(a8[i]), int(a8[i + 1])]))
					if packed_ok:
						sim.add_split_packed(int(a8[i]), int(a8[i + 1]), int(a8[i + 2]), int(a8[i + 4]), int(a8[i + 5]),
							int(a8[i + 6]))
					continue
				sim.add_split_hint(int(a8[i]), int(a8[i + 1]), int(a8[i + 2]), int(a8[i + 3]), int(a8[i + 4]), int(a8[i + 5]),
					int(a8[i + 6]))
		var sl: Variant = _filter_sl(msg.get("sl"), k)
		var sh: Variant = _filter_lane_stride(msg.get("sh"), k, 2)
		var ew: Variant = _filter_lane_stride(msg.get("ew"), k, 4)
		var pc: Variant = _filter_lane_stride(msg.get("pc"), k, 5)
		var of: Variant = _filter_of(msg.get("of"), k)
		if native_decode and sim.has_method("apply_bs_body") and not (state.lattice is BeltLattice):
			var r: Dictionary = sim.apply_bs_body(sl, sh, ew, pc, msg.get("pu"),
				of, k, state.lattice, state.removed_keys, ask_unknown, hold, ORACLE_MAX)
			var ft := int(r.get("first_tick", -1))
			if ft >= 0:
				first_tick = ft if first_tick < 0 else mini(first_tick, ft)
			stale_reads += int(r.get("stale_reads", 0))
			stale_most = maxi(stale_most, int(r.get("stale_most", 0)))
			for ak: int in (r.get("ask", PackedInt64Array()) as PackedInt64Array):
				_ask(ak)
			return
		if (sl is Array or sl is PackedInt64Array):
			var a2 = sl
			var i := 0
			var oracle: Dictionary = sim.oracle
			if oracle.size() > ORACLE_MAX:
				oracle.clear()
			while i + 2 < a2.size():
				var key := int(a2[i])
				var at := int(a2[i + 1])
				var n := clampi(int(a2[i + 2]), 0, (a2.size() - i - 3) / 4)  # (never more than the list holds)
				if not state.removed_keys.is_empty() and state.removed_keys.has(key):
					i += 3 + n * 4  # (removed_now: a belt Zenith took away)
					continue
				first_tick = at if first_tick < 0 else mini(first_tick, at)
				if walk_handover:
					state._sl_tick[key] = at
				var items := PackedInt64Array()
				items.resize(n * 4)
				var out := state.lanes.has(key) and (state.lanes[key] as PackedInt32Array)[0] == BeltSim.SPLIT_OUT
				for j in n:
					var b := i + 3 + j * 4
					items[j * 4] = int(a2[b])
					items[j * 4 + 1] = int(a2[b + 1])
					items[j * 4 + 2] = int(a2[b + 2])
					items[j * 4 + 3] = int(a2[b + 3])
					if out:
						# (Where a splitter sent it: the simulation learns the splitter's turn from it.)
						oracle[int(a2[b])] = [key, int(a2[b + 2])]
				if int(sim.tick) > at:
					stale_reads += 1
					stale_most = maxi(stale_most, int(sim.tick) - at)
				if ask_unknown and not state.lanes.has(key):
					_ask(key)
				sim.load_lane(key, at, items)
				sim.set_wall(key, at, items[0] if n > 0 else 0, int(items[2]) if n > 0 else 0)
				if state.lanes.has(key):
					state.lattice.note_read(key, (state.lanes[key] as PackedInt32Array)[1], items)
				if hold and state.lanes.has(key) and (state.lanes[key] as PackedInt32Array)[0] == BeltSim.SPLIT_IN:
					state.last_read[key] = items
				i += 3 + n * 4
		# sh: splitter inputs found as their last read left them, [key, tick, ...]: put back so, and held.
		if (sh is Array or sh is PackedInt64Array) and hold:
			var a7 = sh
			for i in range(0, a7.size() - 1, 2):
				var key := int(a7[i])
				if state.last_read.has(key):
					sim.hold_input(key, int(a7[i + 1]), state.last_read[key])
		# ew: a lane leading out that only moved on: its new wall, [key, tick, front uid, its position, ...].
		if (ew is Array or ew is PackedInt64Array):
			var a6 = ew
			for i in range(0, a6.size() - 3, 4):
				sim.set_wall(int(a6[i]), int(a6[i + 1]), int(a6[i + 2]), int(a6[i + 3]))
		if (pc is Array or pc is PackedInt64Array):
			var a3 = pc
			# (pu: packed lanes' front and back items' ids, [key, front uid, back uid, ...].)
			var ids := {}
			var pu = msg.get("pu")
			if (pu is Array or pu is PackedInt64Array):
				var a5 = pu
				for i in range(0, a5.size() - 2, 3):
					ids[int(a5[i])] = [int(a5[i + 1]), int(a5[i + 2])]
			for i in range(0, a3.size() - 4, 5):
				if not state.removed_keys.is_empty() and state.removed_keys.has(int(a3[i])):
					continue  # (removed_now)
				if ask_unknown and not state.lanes.has(int(a3[i])):
					_ask(int(a3[i]))
				var u: Array = ids.get(int(a3[i]), [0, 0])
				sim.check_lane(int(a3[i]), int(a3[i + 1]), int(a3[i + 2]), int(a3[i + 3]), int(a3[i + 4]), int(u[0]), int(u[1]))
				if state.lanes.has(int(a3[i])):
					state.lattice.note_check(int(a3[i]), (state.lanes[int(a3[i])] as PackedInt32Array)[1], int(a3[i + 2]),
						int(a3[i + 3]), int(a3[i + 4]))
		if (of is Array or of is PackedInt64Array):
			var a4 = of
			for i in range(0, a4.size() - 1, 2):
				sim.set_off(int(a4[i]), int(a4[i + 1]) == 1, k)
		# (qu: items' quality names; quality marks come from `bq`, not drawn from here.)

	## (replace_at) A lane dropped where this job's messages set another of the same place, read after the
	## simulation's tick: dropped then (State.drop_at). Returns whether it waits.
	func _drop_later(key: int) -> bool:
		var m: PackedInt32Array = state.lanes.get(key, PackedInt32Array())
		if m.is_empty():
			return false
		var nk: int = new_geo.get(Vector4i(m[3], m[4], m[7], m[8]), 0)
		if nk == 0 or nk == key:
			return false
		var at: int = read_at.get(nk, -1)
		if at <= int(state.sim.tick):
			return false
		state.drop_at.append([at, key])
		replaced_n += 1
		return true

	## A lane the bridge no longer sends: out of the simulation, the drawing and the lattice; its items go.
	func _drop_now(key: int, mark_dropped := true) -> void:
		if mark_dropped:
			dropped[key] = true
			if far_static and far_built != null and state.lanes.has(key) and not _in_square(key):
				_far_snap(key)
		# (sim_full) A lane gone inside the square is a belt removed: the lane it led into is fed no more.
		if BeltLattice.sim_full and _in_square(key):
			_feed_gone(key)
		state.sim.drop_lane(key)
		if state.draw != null:
			state.draw.drop_lane(key)
		if state.lanes.has(key):
			state.lanes_moved = true
			if mark_dropped:
				dropped_meta[key] = [state.lanes[key], state.arcs.get(key, PackedFloat64Array())]
		state.lanes.erase(key)
		state.unapplied_lanes.erase(key)
		state._sl_tick.erase(key)
		state.last_read.erase(key)
		state.arcs.erase(key)
		state.lattice.drop(key)

	## (far_static) What lane `key` carried as it left the square, from the simulation (far_snap).
	func _far_snap(key: int) -> void:
		var m: PackedInt32Array = state.lanes[key]
		if m.size() < 7 or m[0] == BeltSim.UG_HIDDEN or m[0] == BeltSim.SPLIT_IN or m[0] == BeltSim.OTHER:
			return
		var sm: PackedInt32Array = state.sim.lane_summary(key) if state.sim.has_method("lane_summary") else PackedInt32Array()
		far_snap.append(key)
		far_snap.append(m[0])
		far_snap.append(m[5])
		far_snap.append(m[6])
		if sm.size() >= 3:
			far_snap.append(sm[0])
			far_snap.append(sm[1])
			far_snap.append(sm[2])
		else:
			far_snap.append(-1)
			far_snap.append(0)
			far_snap.append(1)

	## (sim_full) The lattice told that the lanes lane `key` led into, on along their run (BeltSim.next_of, to a
	## splitter or the run's end), are fed by it no more (BeltLattice.feed_gone).
	func _feed_gone(key: int) -> void:
		if not state.lattice.has_method("feed_gone"):
			return
		var t := int(state.sim.tick)
		var seen := {key: true}
		var nx := int(state.sim.next_of(key))
		for _i in 256:
			if nx == 0 or seen.has(nx):
				return
			seen[nx] = true
			state.lattice.feed_gone(nx, t)
			nx = int(state.sim.next_of(nx))

	## (sim_full) Whether lane `key`'s exit lies inside the bridge's square (`fx`, `fy`, `fr`: every belt there
	## is loaded), two tiles in from its edge: a lane dropped there is a belt gone, not one left behind.
	func _in_square(key: int) -> bool:
		var m := _meta_any(key)
		if m.size() < 5 or state.square.z <= 2.0:
			return false
		return absf(m[3] / 256.0 - state.square.x) < state.square.z - 2.0 and absf(m[4] / 256.0 - state.square.y) < state.square.z - 2.0

	## (removed_now) A removed belt's lanes out of the simulation and the lattice now: the changes the simulation had
	## not given yet (none, normally: the last job took them), then the items it dropped with them, gone at the drawn
	## tick. Not marked dropped (`dropped`), so the drawing removes those items rather than standing them for far
	## icons; their meta goes after the job (_forget_lanes). The bridge's later reads of them are passed over
	## (State.removed_keys).
	func _remove_lanes(keys: Array) -> Dictionary:
		var sim := state.sim
		var before: Dictionary = sim.take_changes()
		for key: int in keys:
			if BeltLattice.sim_full:
				_feed_gone(key)
			sim.drop_lane(key)
			state.lattice.drop(key)
			state.removed_keys[key] = now_msec
		if not state.drop_at.is_empty():
			state.drop_at = state.drop_at.filter(func(e: Array) -> bool: return not keys.has(int(e[1])))
		var rm: Dictionary = sim.take_changes()
		var gt: PackedInt64Array = rm.get("gone_tick", PackedInt64Array())
		var now := floori(fold_tick)
		for i in gt.size():
			gt[i] = now
		rm["gone_tick"] = gt
		var bg: PackedInt64Array = rm.get("gone", PackedInt64Array())
		for uid: int in bg:
			brm_gone[uid] = true
		rm["brm_gone"] = bg.duplicate()
		removed_lanes_n += keys.size()
		removed_items_n += bg.size()
		return _merge_changes(before, rm)

	## (removed_now) The removed lanes' meta forgotten, once this job has drawn their items' going.
	func _forget_lanes(keys: Array) -> void:
		for key: int in keys:
			if state.draw != null:
				state.draw.drop_lane(key)
			if state.lanes.has(key):
				state.lanes_moved = true
			state.lanes.erase(key)
			state.last_read.erase(key)
			state.arcs.erase(key)

	## (removed_now) Removed lanes the bridge hasn't said are gone (`dl`) forgotten after REMOVED_KEEP_MSEC.
	func _prune_removed() -> void:
		var old: Array = []
		for key: int in state.removed_keys:
			if now_msec - int(state.removed_keys[key]) > REMOVED_KEEP_MSEC:
				old.append(key)
		for key: int in old:
			state.removed_keys.erase(key)

	## Two take_changes() results as one, a's first (b's gone_at counted past a's changes).
	static func _merge_changes(a: Dictionary, b: Dictionary) -> Dictionary:
		var n := 0
		if a.has("uid"):
			n = (a["uid"] as PackedInt64Array).size()
		var out := {}
		for k in b:
			var vb = b[k]
			if str(k) == "gone_at" and n > 0:
				var ga := PackedInt32Array(vb)
				for i in ga.size():
					ga[i] += n
				vb = ga
			if a.has(k):
				var m = a[k].duplicate()
				m.append_array(vb)
				out[k] = m
			else:
				out[k] = vb
		for k in a:
			if not out.has(k):
				out[k] = a[k]
		return out

	## The simulation stepped to `to`, the lanes waiting to be dropped (replace_at) dropped on their ticks on the way.
	func _step_to(to: int) -> void:
		# (--belt-verify-summary-log) Stopped at each waiting summary's tick on the way and compared there; stepping in
		# pieces moves the lines as one step does (as the drops below do), so nothing drawn changes.
		if (BeltGroups.sum_log_on and not state.groups.pending.is_empty()) or (BeltPredict.drill_drift and state.predict.has_drift_pending()):
			var sim0 := state.sim
			var sum_on := BeltGroups.sum_log_on and not state.groups.pending.is_empty()
			var dd_on := BeltPredict.drill_drift and state.predict.has_drift_pending()
			if sum_on:
				state.groups.compare_due(sim0, int(sim0.tick), state.lanes)
			if dd_on:
				state.predict.check_drift_due(sim0, int(sim0.tick), resend)
			var ticks_map := {}
			if sum_on:
				for t: int in state.groups.pending_ticks(int(sim0.tick), to):
					ticks_map[t] = true
			if dd_on:
				for t: int in state.predict.drift_pending_ticks(int(sim0.tick), to):
					ticks_map[t] = true
			var stop_ticks: Array = ticks_map.keys()
			stop_ticks.sort()
			for t_v in stop_ticks:
				var t := int(t_v)
				_step_to_raw(t)
				if sum_on:
					state.groups.compare_due(sim0, int(sim0.tick), state.lanes)
				if BeltPredict.drill_drift:
					state.predict.check_drift_due(sim0, int(sim0.tick), resend)
		_step_to_raw(to)
		# (belt-predict P7) Groups the simulation found otherwise than their summary: asked for whole (`gre`).
		if (BeltGroups.sum_on or Job.verify_cert) and BeltGroups.claims_on or BeltGroups.lane_on or BeltGroups.exact_on or Job.verify_cert or BeltGroups.sum_log_on:
			gre.append_array(state.groups.after_step(state.sim))
			gru.append_array(state.groups.unsettled_out)
			state.groups.unsettled_out = PackedInt64Array()
			state.groups.maybe_log_verify(state.sim, Time.get_ticks_msec(), state.lanes)

	func _step_to_raw(to: int) -> void:
		var sim := state.sim
		if state.drop_at.is_empty():
			sim.step_to(to)
			return
		state.drop_at.sort_custom(func(x: Array, y: Array) -> bool: return int(x[0]) < int(y[0]) or int(x[0]) == int(y[0]) and int(x[1]) < int(y[1]))
		var rest: Array = []
		for e: Array in state.drop_at:
			if int(e[0]) <= to:
				if int(e[0]) > int(sim.tick):
					sim.step_to(int(e[0]))
				_drop_now(int(e[1]))
			else:
				rest.append(e)
		state.drop_at = rest
		if to > int(sim.tick):
			sim.step_to(to)

	## A curve lane's circle through its three points: [cx, cy, r, angle at its exit, angle turned
	## to its entry] (1/256 tile, radians).
	static func _arc(m: PackedInt32Array) -> PackedFloat64Array:
		var ax := float(m[3])
		var ay := float(m[4])
		var bx := float(m[5])
		var by := float(m[6])
		var cx := float(m[7])
		var cy := float(m[8])
		var d := 2.0 * (ax * (by - cy) + bx * (cy - ay) + cx * (ay - by))
		if absf(d) < 1e-6:
			return PackedFloat64Array()
		var a2 := ax * ax + ay * ay
		var b2 := bx * bx + by * by
		var c2 := cx * cx + cy * cy
		var ux := (a2 * (by - cy) + b2 * (cy - ay) + c2 * (ay - by)) / d
		var uy := (a2 * (cx - bx) + b2 * (ax - cx) + c2 * (bx - ax)) / d
		var a0 := atan2(ay - uy, ax - ux)
		var a1 := atan2(cy - uy, cx - ux)
		# (--belt-curve-speed: with the profile that eases the curve to its real length, belt_lane_inset.gd curve_arc.)
		return LaneInset.curve_arc(PackedFloat64Array([ux, uy, Vector2(ax - ux, ay - uy).length(), a0, wrapf(a1 - a0, -PI, PI)]), m[1])

	## Where line position `pos` of lane `key` is (tiles; y the items' height), and whether it shows.
	func _point(key: int, pos: float) -> Vector4:
		var m: PackedInt32Array = state.lanes.get(key, PackedInt32Array())
		if m.is_empty():
			return Vector4(0.0, state.height, 0.0, 0.0)
		return _point_m(m, state.arcs.get(key, PackedFloat64Array()) if m[0] == BeltSim.CURVE else PackedFloat64Array(), pos)

	## _point from a lane's meta and (a curve's) arc.
	func _point_m(m: PackedInt32Array, arc: PackedFloat64Array, pos: float) -> Vector4:
		var f := clampf(pos / float(maxi(m[1], 1)), 0.0, 1.0)
		var x: float
		var y: float
		if m[0] == BeltSim.CURVE and not arc.is_empty():
			var c := LaneInset.curve_xy(arc, f)
			x = c.x
			y = c.y
		else:
			x = lerpf(float(m[3]), float(m[7]), f)
			y = lerpf(float(m[4]), float(m[8]), f)
		return Vector4(x / 256.0, state.height, y / 256.0, 0.0 if m[0] == BeltSim.UG_HIDDEN else 1.0)

	## Lane and position `d` (1/256) on from (key, pos) along the line: [key, pos], or [0, 0] past
	## its end.

	## (--belt-sim-side-ask) The lanes side items just joined in the simulation, and the lanes after them: asked for
	## (`bre`) at most every SIDE_ASK_MSEC each, within the view. Which of a side-load's two lines Factorio updates first
	## changes as its lines sleep and wake (a real server: the same join a step further one time in four), so a join can
	## be a step off, and with the main lane's items cut in ahead of or held it stays off for the whole line: a straight
	## run is checked one lane at a time and its items leave a lane before the read of it comes, so before this only
	## the next splitter's read put it right (stuck there, or gone and back ahead).
	func _ask_side_joins(ch: Dictionary) -> void:
		var sj: PackedInt64Array = ch.get("side_ask", PackedInt64Array())
		for key in sj:
			var last: int = state.side_asked.get(key, -SIDE_ASK_MSEC)
			if now_msec - last < SIDE_ASK_MSEC:
				continue
			var m: PackedInt32Array = state.lanes.get(key, PackedInt32Array())
			if m.is_empty() or state.lat.has(key) or not _in_view(key, m[1] / 2, 0):
				continue
			state.side_asked[key] = now_msec
			resend.append(key)
			ask_view_n += 1

	## A lane to ask the bridge for again (`bre`), at most every ASK_AGAIN_MSEC.
	func _ask(key: int) -> void:
		var last: int = state.asked.get(key, -ASK_AGAIN_MSEC)
		if now_msec - last >= ASK_AGAIN_MSEC:
			state.asked[key] = now_msec
			resend.append(key)
			unknown_asked += 1


	## (far_hold) A kept item goes: far icons off, a far icon drawn on its belt's tile, its spot back in the square
	## (the simulation draws its lane again) or kept KEEP_HOLD_MSEC. BeltDrawNative::_keep_or_drop does the same.
	static func hold_drop(far_on: bool, icon_on_tile: bool, in_square: bool, kept_msec: int) -> bool:
		return not far_on or icon_on_tile or in_square or kept_msec > KEEP_HOLD_MSEC

	## `key` in the sorted `tiles`.
	static func has_tile(tiles: PackedInt64Array, key: int) -> bool:
		var i := tiles.bsearch(key)
		return i < tiles.size() and tiles[i] == key

	## A tile's key in far_tiles (as BeltDrawNative::_chunk_key packs a pair).
	static func tile_key(x: int, y: int) -> int:
		return ((x & 0xffffffff) << 32) ^ (y & 0xffffffff)



var _v2_spoil_ver := -1

func _sync_v2_spoil_protos() -> void:
	if _v2 == null or protos == null:
		return
	if _v2_spoil_ver == protos.items_version:
		return
	_v2_spoil_ver = protos.items_version
	_v2.set_spoil_protos(protos.item_spoil)


var protos: ProtoDB:
	set(value):
		protos = value
		_cards.protos = value
		_lat_cards.protos = value
		_drop_cards.protos = value
		if _v2_draw != null:
			_v2_draw.set("protos", value)
		_v2_spoil_ver = -1
		_sync_v2_spoil_protos()

## world.gd (main.gd sets it; lanes come from the bridge now, so nothing is read from it).
var world = null
## ui_model.eprops (main.gd sets it): inserter prototype pickup/drop offsets (ip, id) and belt stack size (mbs).
var eprops := {}
const HSW_SENT_CAP := 4096
var _hsw_ins_sent := {}
var _hsw_del := PackedInt64Array()
var _hsw_v2_ins_sent := {}
var _hsw_v2_del := PackedInt64Array()

## (The debug menu's update overlays, update_overlay.gd) Called with each job once it is applied: no job runs
## then, the one moment the main thread may read the simulation's and the lattice's state. Reads only. Unset
## (the default) it costs one check a job.
var debug_tap: Callable

## The bridge sent `bi`: it is older than `bs` and nothing near is drawn from it (handle(); once a
## connection, main.gd shows the player a message).
signal old_bridge
var old_bridge_seen := false

var _cards := ItemCards.new()
var _lat_cards := ItemCards.new()  # (--belt-draw-lattice) the lattice's kinds, records from f3d_belt_lattice
var _mv := BeltMv.new()
## --belt-truth-log=<file> (tools/belt_truth.py): what is drawn each frame, from the uploads (belt_truth_log.gd).
var _truth: BeltTruthLog = null
var _last_aabb := AABB(Vector3(-1.0e5, -16.0, -1.0e5), Vector3(2.0e5, 96.0, 2.0e5))
var _lat_records: Texture2DArray = null
var _lat_mask: Texture2DArray = null
var _lat_mask_tiles: Array[Image] = []


func lat_mask_has() -> bool:
	return _lat_mask_tiles.size() == BeltLattice.MASK_TILES


func lat_mask_pixel(cx: int, cz: int) -> bool:
	if _lat_mask_tiles.size() != BeltLattice.MASK_TILES:
		return false
	var x := posmod(cx, BeltLattice.MASK)
	var z := posmod(cz, BeltLattice.MASK)
	return _lat_mask_tiles[(z >> 9) * 4 + (x >> 9)].get_pixel(x & 511, z & 511).r > 0.5


## Item kinds whose model or icon is still being read (full_detail.gd waits for them).
func looks_pending() -> int:
	return _cards._loading.size() + _lat_cards._loading.size()

var _state := State.new()
## belt_lanes.gd (main.gd sets it): the far icons this layer hands over to.
var lanes: Node = null
## The camera drawing leads Items in 3D's cap (main.gd, view_priority.gd camera_led()): an add-on's
## camera, first person, the remote view. Only which items are models changes, never how they move.
var view_led := false
var _paths: ImageTexture = null
var _records: Texture2DArray = null
var _record_pages := 0
var _clock_base := -1.0
var _paths_image: Image = null
var _inbox: Array = []
## A big update comes in many parts, spread over frames by the bridge's message handling: they go to
## a job together, once all have come (or the next update does).
var _parts: Array = []
var _parts_tick := -1
## (K22, --belt-sim-removed-now=off: as before) Belts Zenith has taken away (`mnd`, `del`: main.gd), unit -> the
## tile it stood on, and the tiles a belt was built on meanwhile (`add`). The next job takes a removed belt's lanes
## out of the simulation and its items out of the drawing there and then (an internal `brm` message, first in the
## job); one with a belt built on its tile since is left to the bridge's `bs` (a fast-replace: `add` and `del`
## come together, the game keeps the items and the new lanes take them over, replace_at). Before, the lanes stayed
## until the bridge's `dl`, and a dropped lane's items stood up to KEEP_UPDATES jobs for far icons that never come
## inside the square: a belt mined with items left them drawn for a while.
static var removed_now := true
## --belt-drop-show-now=on (the default) | off: an item Zenith's Z drops on a belt (player_input.gd predict_drop) is
## shown at once where it lands, standing on the nearest lane drawn, until the drawn clock (about half a second behind
## the game) reaches the tick the bridge says it was put on (`ie` kind 6 with no inserter, drop_put): the simulated
## item shows there from that tick (the hands' put path), so it takes over in place. One the bridge doesn't confirm
## (out of reach, the belt full there, an older bridge) goes after DROP_SHOW_MSEC. Off: as before, the item shows
## when the drawn clock reaches the put (or the lane's next read).
static var drop_show_now := true
## --belt-drop-glide=on (the default) | off: a Z drop shown ahead (drop_show_now) glides along its lane at
## DROP_GLIDE_ALPHA * speed from the drawn tick, clamped to obstacles ahead, and hands off to the simulated item at
## put + ceili(lag) for zero backwards jump; off: stands where it landed until the drawn clock reaches put.
static var drop_glide := true
## --belt-side-glide=on (the default) | quick | off: an item side-loaded onto a belt slides from the side belt's end
## onto its lane (C++ draw): on, one eased slide that goes on from its motion on the side belt, curves into the lane
## and ends on its simulated motion at about belt speed (BeltDrawNative._side_slide, side-slide2); quick: the first
## glide, a smoothstep over the crossing's ticks (up to 2.5x belt speed, belt-tjunction); off: it jumps there.
static var side_glide := true
static var side_glide_quick := false
## --belt-side-glide-len=<x> (0.5-8, default 3): the smooth slide lasts x times the ticks its belt takes to cross
## from the side belt's end to the lane (24 ticks on a yellow belt); shorter is quicker, longer gentler.
static var side_glide_len := 3.0
## --belt-drop-sim=on (the default) | off: an item Zenith's Z drops on a belt goes into Zenith's belt simulation at once
## where it lands (Job._drop_sim_place: a simulated item under an id of its own, standing there from the drawn tick
## till the simulation's and then going with its lane, stopped by the items ahead, drawn as every other), and leaves
## it on the tick of the bridge's put of the game's item (`ie` kind 6 with no inserter, drop_put), which comes on then
## where the game has it; the bridge reads the belt's lanes in its next update (`/f3d-perf drop_read_now`). No
## stand-in card and no glide. Off: as before (drop_show_now's card, gliding with drop_glide). Needs drop_show_now.
static var drop_sim := true
const DROP_GLIDE_ALPHA := 0.25
const DROP_MAX_CATCHUP := 8
const DROP_SHOW_MSEC := 1500
## --zdrop-wait=land (the default) | put: with --zdrop-anim a Z drop onto a belt flies for at most DROP_FLY_MAX_SEC and
## puts a stand-in into the belt simulation at once (Job._drop_sim_place, unseen till the flight ends, put on the game's
## tick at the drop): the bridge's put lands the flight on the game's item if it comes before the flight's end (the
## stand-in never seen), else the flight lands on the stand-in and the game's item takes its place on the put's tick;
## no put within DROP_LAND_WAIT_MSEC (refused, the belt full) takes the stand-in off. Put: as before, the flight waits
## for the bridge's put (up to 2 s), nothing on the belt till the game's item is drawn, none if the put never comes.
static var zdrop_land := true
const DROP_FLY_MAX_SEC := 0.5
const DROP_LAND_WAIT_MSEC := 1000
## Drops shown ahead of the game: [item id, where (Vector3), handoff tick or -1 till the bridge says, msec made,
## t_start (_drawn when shown), glide track PackedFloat32Array, uid or -1, drop_id].
var _drops: Array = []
var _drop_cards := ItemCards.new()
var _removed := {}
var _built_tiles := {}
var _job: Job = null
var _task := -1
var _worker_thread: Thread = null
var _worker_sem := Semaphore.new()
var _worker_done_sem := Semaphore.new()
var _worker_mutex := Mutex.new()
var _worker_pending: Job = null
var _worker_done := false
var _worker_stop := false
var _worker_busy := false
var _known := {}  # item id -> [lift, turns, pile step], kinds item_cards.gd has dressed
var _dressing := {}  # item id -> true: kinds made, their looks still being read
## (A4) _known's changes counted; the copy the jobs read and the count it was made at; the far icons' chunks
## as last listed and belt_lanes.gd's count of their changes then (-2: far icons off).
var _known_ver := 0
var _known_copy = null
var _known_sent := -1
var _far_copy = null
var _kept_chunks := {}  # (far_hold) the last job's chunks with kept items (Job.kept_chunks)
var _far_ver := -3
## --belt-draw-skip-same=off: every job gets a fresh copy of the looks and of the far icons' chunks, the far
## icons are handed the square every result and the lattice's switch set every result, as before. On (the
## default): only when they changed.
static var skip_same := true
var _ho_last: Array = []  # what lanes.hand_over was last given
static var v2_gpu_mv_uid := true
var _seam_last_draw: Node = null
var _seam_last_outer := Vector3(0.0, 0.0, -1.0)
var _seam_last_held: Dictionary = {}
var _seam_last_chunk_n := -1
var _seam_last_vis_cnt := -1
var _seam_last_vis_sum := 0
var _seam_last_vis_xor := 0
var _seam_last_ready := PackedInt32Array()
var _seam_last_active := false
var _lat_on_set := -1.0
var _sent_view_rect := Vector4(-1.0e6, -1.0e6, 1.0e6, 1.0e6)
var _rewrite := false
var _relook := {}  # (--belt-draw-relook) look keys whose look changed: their kinds written again by the next job
## Items are drawn on the game's clock (the messages' ticks, run on at its measured rate), one gap
## between updates and a margin for the jobs behind it.
var _clock := GameClock.new()
## (--belt-engine=v2) Belt v2's adapter and router (belt_v2_adapter.gd): one a surface (made again at reset()); null
## with v1 (the default), and then none of it runs.
var _v2: BeltV2 = null
## (--belt-engine=v2) Belt v2's drawing (belt_lines_draw.gd, PROGRESS.md#belt-v2-m1): the items of the lines on v2,
## placed every frame after the engine is stepped; v1 draws the rest. null with v1.
var _v2_draw: Node = null
var _gap_dump := []  # (--belt-v2-gap-dump=<x>,<y>,<tick0>,<tick1>, repeatable: PackedFloat64Array each)
var _v2_drop_wait: Array = []  # (M2) Z flights landed on a lane on v2, waiting for the bridge's put: [flight id, item, msec, where]
var _v2_draw_gen := -1  # the adapter's generation the drawing was last attached at (line ids change with it)
var _v2_draw_inset := -1.0  # the lane offset its pieces were given at
var _v2_draw_height := -1.0
var _v2_last_presented_sq := Vector3(0.0, 0.0, -1.0)
var _v2_capture_eng: Object = null
var _v2_last_draw: Object = null
var _drawn := -1.0
var _surface_tick := -1.0
var _job_ticks := 1.0
## (--belt-clock-margin=smooth) The jobs' slow estimate and the margin's gentle step.
var _cm := BeltClockMargin.new()
## This frame's game ticks (the estimate's allowance for a job seen done a frame after it ended).
var _frame_ticks := 0.0
var _margin := DRAW_MARGIN
var _count := 0
var _square := Vector3(0.0, 0.0, -1.0)
var _positions := {}
var _watch := {}
var _hands: Array = []  # (--inserter-handoff) Job.hands not yet taken by the arms
var watch_all := false
var _epoch := -1
var _height_known := false
const LOD_COUNT_1_ENTER := 3500
const LOD_COUNT_1_EXIT := 2800
const LOD_COUNT_1_MAX_PX := 95.0
var _lod_timer := 0.0
var _lod_cam_pos := Vector3.ZERO
var _lod_cam_proj := -1
var _lod_cam_fov := -1.0
var _lod_cam_size := -1.0
var _lod_square := Vector3(0.0, 0.0, -1.0)
var _lod_vp_h := -1.0
var _lod_quality_seen := ""
var _forced_lod_seen := -1
var _lod_anchor_pos := Vector3(INF, INF, INF)
var _lod_anchor_mode := false
var _lod_count_tier := 0
var _lod_active_count := -1
var _lat_slots := 0
var _has_applied := false
## --belt-items-sync: jobs run on the main thread at once (tests).
var _sync := false
## Job lockstep (tools/belt_truth.py --record / --fixture): the draw job runs on a worker, so on which frame its
## result is applied and the ticks it took (`_job_ticks`, how far ahead the next job folds) follow the PC's wall
## clock, and two replays of one recording drew differently. Recording (--belt-record=<f>): every applied job's
## frame line at its start and at its apply and the ticks it took, to `<f>.jobs` ("start apply took" a line).
## Replay (--belt-replay=<f>, its `<f>.jobs` present; --belt-replay-lockstep=off = as live): a job started on line
## L is applied on L + the lag of the recorded job that started last at or before L (waited for if not done yet,
## held if done early), and takes that job's ticks; deterministic also when a client change starts its jobs on
## other lines. Frame lines are the bridge's (Bridge.frame_line()).
var _jobs_rec: FileAccess = null
var _lock_starts := PackedInt32Array()
var _lock_lags := PackedInt32Array()
var _lock_tooks := PackedFloat64Array()
var _lock_on := false
var _frame_usec := 0.0  # (lockstep) the frames' summed deltas, the view lead's clock instead of the wall's
var _held_job: Job = null
## --belt-capture=<file>: every `bs` message, a line each (tests/belt_bs_replay.gd replays them).
var _capture: FileAccess = null
## (--belt-capture) --belt-capture-thread=on writes the capture on a thread of its own: JSON.stringify of
## a first load's 28 KB updates costs the main thread 2-3 ms each, 5.5 s over a join (--stutter-probe, bs
## handling), which the thread takes off it. Off (the default) writes inline: on this 4-core PC the thread
## made the join worse (three joins at -62,-26 with it: 50-59 frames over 33 ms, the worst belt job
## 1.3-2.2 s, the first load done at 69-89 s; two inline: 30-37, 0.77-0.88 s, 53-57 s).
static var capture_thread := false
var _capture_thread: Thread = null
var _capture_queue: Array = []
var _capture_mutex := Mutex.new()
var _capture_sem := Semaphore.new()
var _capture_stop := false
var _bench := false
var _bench_frames := 0
var _bench_contact := 0  # frames of them with the items' rims drawn (--belt-item-contact=flip)
var _bench_time := 0.0
var _bench_worst := 0.0
var _bench_usec := 0
var _bench_worker_usec := 0
var _bench_jobs := 0
## Totals for probes.
var stats := {"frames": 0, "main_usec": 0, "jobs": 0, "worker_usec": 0, "worst_job_usec": 0, "sim_usec": 0,
	"write_usec": 0, "changes": 0, "renewed": 0, "records_written": 0, "pages": 0, "upload_usec": 0, "asked": 0}
## When the bridge's first load ended (the first `bs` update without `ld` after ones with it), in
## ticks msec; 0 while it hasn't (--stutter-probe's JOIN line).
var load_done_msec := 0
var _load_seen := false
## --belt-truth-ready-strict=on|off (default on): _truth_ready() requires Bridge.world_ready, non-empty
## world.chunks with no dirty/building/terrain chunk queues, and (for v2) BeltLinesDraw first capture drawn.
static var truth_ready_strict := Switches.on("--belt-truth-ready-strict")


var _prof_detail := false
var _prof_ema := {}


func set_prof_detail(on: bool) -> void:
	_prof_detail = on
	if not on:
		_prof_ema.clear()


func prof_breakdown() -> String:
	if not _prof_detail or _prof_ema.is_empty():
		return ""
	return "mv %.1f | apply %.1f | lods %.1f | start %.1f" % [
		float(_prof_ema.get("mv", 0.0)),
		float(_prof_ema.get("apply", 0.0)),
		float(_prof_ema.get("lods", 0.0)),
		float(_prof_ema.get("start", 0.0)),
	]


func _prof_ema_add(k: String, ms: float) -> void:
	_prof_ema[k] = lerpf(float(_prof_ema.get(k, ms)), ms, 0.15)


## Main-thread time by part of _apply into world.prof (--stutter-probe shows them as w_bi_<key>; kept
## only while it runs).
func _prof(key: String, t0: int) -> void:
	if _v2 == null and _truth == null and not Probing.on:
		return  # (v1 with nothing watching: no string work)
	if key.begins_with("v2_"):
		var us := Time.get_ticks_usec() - t0
		if key in V2_TOP:
			_v2_acc_us += us
		_v2_acc[key] = int(_v2_acc.get(key, 0)) + us
	if _truth != null:
		_truth.part(key, Time.get_ticks_usec() - t0)  # (the truth log's per-frame parts, `p`)
	if Probing.on and world != null and "prof" in world:
		world.prof["bi_" + key] = int(world.prof.get("bi_" + key, 0)) + Time.get_ticks_usec() - t0


## The drawing's toggles from the command line (Job.ahead, gone_order, lead_on, State.head_move: all
## on by default; docs/RUNNING.md). The replays read the same.
static func read_flags(args: PackedStringArray) -> void:
	Job._verify_hand_live = null
	Job._verify_hand_args = args
	Job._verify_hand_args_gen = Switches.args_gen()
	for a in args:
		if a.begins_with("--belt-sim-ahead="):
			Job.ahead_auto = a.substr(17) == "auto"
			Job.ahead = AHEAD if Job.ahead_auto else maxi(0, int(a.substr(17)))
		elif a.begins_with("--belt-draw-gone-order="):
			Job.gone_order = a.substr(23) != "off"
		elif a.begins_with("--belt-draw-lead="):
			Job.lead_on = a.substr(17) != "off"
		elif a.begins_with("--belt-draw-lead-max="):
			lead_max = maxf(2.0, float(a.substr(21)))
		elif a.begins_with("--belt-draw-head-move="):
			State.head_move = a.substr(22) != "off"
		elif a.begins_with("--belt-sim-read-apply="):
			Job.read_apply = a.substr(22) != "off"
		elif a.begins_with("--belt-sim-read-conserve="):
			Job.read_conserve = a.substr(25) != "off"
		elif a.begins_with("--belt-sim-read-forward="):
			Job.read_forward = a.substr(24) != "off"
		elif a.begins_with("--belt-sim-shift-keep="):
			Job.shift_keep = a.substr(22) != "off"
		elif a.begins_with("--belt-sim-hide-clear="):
			Job.hide_clear = a.substr(22) != "off"
		elif a.begins_with("--belt-sim-drop-square="):
			Job.drop_square = a.substr(23) != "off"
		elif a.begins_with("--belt-sim-read-age="):
			Job.read_age = a.substr(20) != "off"
		elif a.begins_with("--belt-sim-side-read="):
			Job.side_read = a.substr(21) != "off"
		elif a.begins_with("--belt-side-glide="):
			side_glide = a.substr(18) != "off"
			side_glide_quick = a.substr(18) == "quick"
		elif a.begins_with("--belt-side-glide-len="):
			side_glide_len = clampf(a.substr(22).to_float(), 0.5, 8.0)
		elif a == "--belt-verify-ease":
			Job.verify_ease = true
		elif a.begins_with("--belt-verify-ease="):
			var ve_v := a.substr(19).to_lower()
			Job.verify_ease = ve_v != "off" and ve_v != "false" and ve_v != "0"
		elif a.begins_with("--belt-verify-ease-rate="):
			Job.ease_rate = clampf(a.substr(24).to_float(), 0.25, 8.0)
		elif a.begins_with("--belt-verify-ease-max="):
			# (tiles, as the brief and the docs give it; 1/256 inside)
			Job.ease_max = clampf(a.substr(23).to_float(), 0.0, 16.0) * 256.0
		elif a == "--belt-verify-keep":
			Job.verify_keep = true
		elif a.begins_with("--belt-verify-keep="):
			var vk_v := a.substr(19).to_lower()
			if vk_v.is_valid_int():
				Job.keep_ticks = clampi(int(vk_v), 0, 600)
				Job.verify_keep = Job.keep_ticks > 0
			else:
				Job.verify_keep = vk_v != "off" and vk_v != "false"
		elif a == "--belt-walk-handover":
			Job.walk_handover = true
		elif a.begins_with("--belt-walk-handover="):
			var wh_v := a.substr(21).to_lower()
			Job.walk_handover = wh_v != "off" and wh_v != "false" and wh_v != "0"
		elif a.begins_with("--belt-sim-read-skip-same="):
			Job.read_skip_same = a.substr(26) != "off"
		elif a.begins_with("--belt-sim-take-first="):
			Job.take_first = a.substr(22) != "off"
		elif a.begins_with("--belt-sim-take-line="):
			Job.take_line = a.substr(21) != "off"
		elif a.begins_with("--belt-sim-rescue-seen="):
			Job.rescue_seen = a.substr(23) != "off"
		elif a.begins_with("--belt-sim-take-edge="):
			Job.take_edge = a.substr(21) != "off"
		elif a.begins_with("--belt-sim-ug-guard="):
			Job.ug_guard = a.substr(20) != "off"
		elif a.begins_with("--belt-sim-hold="):
			Job.hold = a.substr(16) != "off"
		elif a.begins_with("--belt-sim-dead-walls="):
			Job.dead_walls = a.substr(22) == "on"
		elif a.begins_with("--belt-sim-split-wake="):
			Job.split_wake = a.substr(22) != "off"
			Job.split_wake_r4 = a.substr(22) != "off" and a.substr(22) != "old"
		elif a.begins_with("--belt-sim-split-hints="):
			Job.split_hints = a.substr(23) != "off"
		elif a == "--belt-verify-split-quiet":
			Job.split_quiet = true
		elif a.begins_with("--belt-verify-split-quiet="):
			var sq_v := a.substr(26).to_lower()
			Job.split_quiet = sq_v != "off" and sq_v != "false" and sq_v != "0"
		elif a.begins_with("--belt-sxp-log="):
			Job.sxp_log = FileAccess.open(a.substr(15), FileAccess.WRITE)
		elif a.begins_with("--belt-verify-predict="):
			var bvp_v := a.substr(22).to_lower()
			Job.predict = bvp_v != "off" and bvp_v != "false" and bvp_v != "0"
		elif a == "--belt-verify-predict":
			Job.predict = true
		elif a == "--belt-verify-exact":
			BeltGroups.exact_on = true
		elif a.begins_with("--belt-verify-exact="):
			var bve_v := a.substr(20).to_lower()
			BeltGroups.exact_on = bve_v != "off" and bve_v != "false" and bve_v != "0"
		elif a == "--belt-verify-cert":
			Job.verify_cert = true
			BeltGroups.cert_on = true
		elif a.begins_with("--belt-verify-cert="):
			var bvc_v := a.substr(19).to_lower()
			var cert_flag := bvc_v != "off" and bvc_v != "false" and bvc_v != "0"
			Job.verify_cert = cert_flag
			BeltGroups.cert_on = cert_flag
		elif a.begins_with("--belt-verify-mach="):
			var bvm_v := a.substr(19).to_lower()
			Job.mach = bvm_v != "off" and bvm_v != "false" and bvm_v != "0"
		elif a == "--belt-verify-mach":
			Job.mach = true
		elif a.begins_with("--belt-sim-split-packed="):
			var spk_v := a.substr(24).to_lower()
			Job.split_packed = spk_v != "off" and spk_v != "false" and spk_v != "0"
		elif a.begins_with("--belt-sim-split-reconcile="):
			Job.split_reconcile = a.substr(27) != "off"
		elif a.begins_with("--belt-sim-ask-unknown="):
			Job.ask_unknown = a.substr(23) != "off"
		elif a.begins_with("--belt-sim-replace-at="):
			Job.replace_at = a.substr(22) != "off"
		elif a.begins_with("--belt-sim-removed-now="):
			removed_now = a.substr(23) != "off"
		elif a.begins_with("--belt-drop-show-now="):
			drop_show_now = a.substr(21) != "off"
		elif a.begins_with("--belt-drop-glide="):
			drop_glide = a.substr(18) != "off"
		elif a.begins_with("--belt-drop-sim="):
			drop_sim = a.substr(16) != "off"
		elif a.begins_with("--zdrop-wait="):
			zdrop_land = a.substr(13) != "put"
		elif a.begins_with("--belt-draw-coalesce="):
			Job.coalesce = a.substr(21) != "off"
		elif a.begins_with("--belt-draw-early="):
			Job.early = a.substr(18) != "off"
		elif a.begins_with("--belt-draw-lead-lag="):
			lead_lag = maxf(0.0, float(a.substr(21)))
		elif a.begins_with("--belt-draw-early-stop="):
			Job.early_stop = a.substr(23) != "off"
		elif a.begins_with("--belt-draw-view="):
			Job.view_cull = a.substr(17) != "off"
		elif a.begins_with("--belt-draw-view-ground="):
			view_ground = a.substr(24) != "off"
		elif a.begins_with("--belt-draw-view-lead="):
			view_lead = a.substr(22) != "off"
		elif a.begins_with("--belt-draw-margin="):
			margin_max = maxf(DRAW_MARGIN, float(a.substr(19)))
		elif a.begins_with("--belt-draw-native="):
			State.draw_native = a.substr(19) != "off"
		elif a.begins_with("--belt-sim-native="):
			State.force_gd = a.substr(18) == "off"
		elif a.begins_with("--belt-draw-pile="):
			Job.pile_one = a.substr(17) != "off"
		elif a.begins_with("--belt-draw-dump-parks="):
			Job.dump_parks = a.substr(23) != "off"
		elif a.begins_with("--belt-job-high="):
			job_high = a.substr(16) != "off"
		elif a.begins_with("--belt-job="):
			job_thread = a.substr(11) != "pool"
		elif a.begins_with("--belt-draw-lattice-pile="):
			BeltLattice.piles = a.substr(25) != "off"
		elif a.begins_with("--lattice-model-cap="):
			BeltLattice.model_cap_near = a.substr(20) != "off"
		elif a.begins_with("--item-lod-split="):
			ItemCards.lod_split = a.substr(17) != "off"
		elif a.begins_with("--belt-draw-lattice-native="):
			State.lattice_native = a.substr(27) != "off"
		elif a.begins_with("--belt-draw-lattice="):
			BeltLattice.on = a.substr(20) != "off"
			BeltLattice.world = a.substr(20) != "sim"
		elif a.begins_with("--belt-draw-lattice-unison="):
			BeltLattice.unison = a.substr(27) != "off"
		elif a.begins_with("--belt-draw-lattice-run-unison="):
			var ru_v := a.substr(31).to_lower()
			BeltLattice.run_unison = ru_v != "off" and ru_v != "false" and ru_v != "0"
		elif a.begins_with("--belt-draw-lattice-stack="):
			BeltLattice.stack_sim = a.substr(26) != "read"
		elif a.begins_with("--belt-draw-split-glide="):
			Job.split_glide = a.substr(24) != "off"
		elif a.begins_with("--belt-curve-speed=") or a.begins_with("--belt-curve-blend="):
			LaneInset.read_flags(PackedStringArray([a]))
		elif a.begins_with("--belt-draw-lattice-lone="):
			BeltLattice.lone_full = a.substr(25) == "full"
		elif a.begins_with("--belt-draw-lattice-phase="):
			BeltLattice.run_phase = a.substr(26) != "map"
		elif a.begins_with("--belt-draw-lattice-settle="):
			BeltLattice.settle = a.substr(27) != "off"
		elif a.begins_with("--belt-draw-lattice-creep="):
			BeltLattice.creep = a.substr(26) == "on" or a.substr(26) == "flow"
			BeltLattice.creep_flow = a.substr(26) != "on"
			BeltLattice.creep_step = a.substr(26) == "step"
		elif a == "--belt-draw-lattice-unfreeze":
			BeltLattice.unfreeze = true
		elif a.begins_with("--belt-draw-lattice-unfreeze="):
			var lu_v := a.substr(29).to_lower()
			BeltLattice.unfreeze = lu_v == "on" or lu_v == "true" or lu_v == "1"
		elif a.begins_with("--belt-draw-lattice-world="):
			BeltLattice.world_all = a.substr(26) != "straight"
		elif a.begins_with("--belt-draw-lattice-standing="):
			BeltLattice.standing_obs = a.substr(29) != "world"
		elif a.begins_with("--belt-draw-lattice-turns="):
			BeltLattice.item_turns = a.substr(26) != "slot"
		elif a.begins_with("--belt-draw-lattice-mask="):
			BeltLattice.mask_inner = a.substr(25) != "ends"
			BeltLattice.mask_own = a.substr(25) == "own"
		elif a.begins_with("--belt-draw-lattice-open="):
			BeltLattice.mask_open = a.substr(25) != "off"
		elif a.begins_with("--belt-draw-handover="):
			BeltLattice.handover = a.substr(21) != "old"
		elif a.begins_with("--belt-draw-turn-id="):
			BeltLattice.turn_id = a.substr(20) != "old"
		elif a.begins_with("--belt-draw-edge-shut="):
			BeltLattice.edge_shut = a.substr(22) != "off"
		elif a.begins_with("--belt-draw-lattice-close="):
			BeltLattice.close = a.substr(26) != "off"
		elif a.begins_with("--belt-draw-lattice-sim-full="):
			BeltLattice.sim_full = a.substr(29) != "off"
		elif a.begins_with("--belt-draw-lattice-tail="):
			BeltLattice.tail = a.substr(25) != "off"
			BeltLattice.tail_stand = a.substr(25) == "stand"
		elif a == "--belt-draw-lattice-tail-log" or a.begins_with("--belt-draw-lattice-tail-log="):
			BeltLattice.tail_log = not a.ends_with("=off")
		elif a.begins_with("--belt-draw-lattice-start="):
			BeltLattice.start = a.substr(26) != "off"
			BeltLattice.start_stops = a.substr(26) == "stops"
		elif a.begins_with("--belt-mask-tiled="):
			BeltLattice.mask_tiled = a.substr(18) != "off"
		elif a.begins_with("--belt-native-decode="):
			Job.native_decode = a.substr(21) != "off"
		elif a.begins_with("--belt-capture-thread="):
			capture_thread = a.substr(22) == "on"
		elif a.begins_with("--belt-draw-later-tick="):
			Job.later_tick = a.substr(23) != "off"
		elif a.begins_with("--belt-draw-park-lattice="):
			Job.park_lat = a.substr(25) == "on"
		elif a.begins_with("--belt-sim-ask="):
			Job.ask_view = a.substr(15) != "all"
		elif a.begins_with("--belt-sim-lattice-no-bre="):
			Job.lat_no_bre = a.substr(26) != "off"
		elif a.begins_with("--belt-draw-anti-blink="):
			var ab_v := a.substr(23).to_lower()
			var ab_on := ab_v != "off" and ab_v != "false" and ab_v != "0"
			Job.anti_blink = ab_on
			BeltLattice.anti_blink = ab_on
		elif a.begins_with("--belt-sim-splitter-fix="):
			var sf_v := a.substr(24).to_lower()
			BeltSim.splitter_fix = sf_v != "off" and sf_v != "false" and sf_v != "0"
		elif a.begins_with("--belt-sim-split-wake-held="):
			var swh_v := a.substr(27).to_lower()
			BeltSim.split_wake_held = swh_v != "off" and swh_v != "false" and swh_v != "0"
		elif a.begins_with("--belt-verify-predict-sv-place="):
			var psp_v := a.substr(31).to_lower()
			BeltSim.pred_sv_place = psp_v != "off" and psp_v != "false" and psp_v != "0"
		elif a.begins_with("--belt-sim-drop-hold="):
			var dh_v := a.substr(21).to_lower()
			BeltSim.drop_hold = dh_v != "off" and dh_v != "false" and dh_v != "0"
		elif a.begins_with("--belt-sim-walk="):
			var gw_v := a.substr(16).to_lower()
			BeltSim.gap_walk = gw_v == "on" or gw_v == "true" or gw_v == "1"
		elif a.begins_with("--belt-sim-walk-fix="):
			var wf_v := a.substr(20).to_lower()
			BeltSim.walk_fix = wf_v == "on" or wf_v == "true" or wf_v == "1"
		elif a.begins_with("--belt-sim-side-rule="):
			var sr_v := a.substr(21).to_lower()
			BeltSim.side_rule = sr_v == "on" or sr_v == "true" or sr_v == "1"
		elif a.begins_with("--belt-sim-side-limit="):
			var sl_v := a.substr(22).to_lower()
			BeltSim.side_limit = sl_v == "on" or sl_v == "true" or sl_v == "1"
		elif a.begins_with("--belt-sim-split-state="):
			var ss_v := a.substr(24).to_lower()
			BeltSim.split_state = ss_v == "on" or ss_v == "true" or ss_v == "1"
		elif a.begins_with("--belt-sim-side-cut="):
			var sc_v := a.substr(20).to_lower()
			BeltSim.side_cut = sc_v != "off" and sc_v != "false" and sc_v != "0"
		elif a.begins_with("--belt-sim-side-ask="):
			var sa_v := a.substr(20).to_lower()
			BeltSim.side_ask = sa_v != "off" and sa_v != "false" and sa_v != "0"
		elif a.begins_with("--belt-sim-side-cut-margin="):
			BeltSim.side_cut_margin = clampi(int(a.substr(27)), 1, 64)
		elif a.begins_with("--belt-sim-same-line-swap="):
			var sls_v := a.substr(26).to_lower()
			BeltSim.same_line_swap = sls_v != "off" and sls_v != "false" and sls_v != "0"
		elif a.begins_with("--belt-sim-pc-splitter-only="):
			var pso_v := a.substr(28).to_lower()
			BeltSim.pc_splitter_only = pso_v != "off" and pso_v != "false" and pso_v != "0"
		elif a.begins_with("--belt-sim-load-hold="):
			var lh_v := a.substr(21).to_lower()
			BeltSim.load_hold = lh_v != "off" and lh_v != "false" and lh_v != "0"
		elif a == "--belt-sim-read-age-safe":
			Job.read_age_safe = true
		elif a.begins_with("--belt-sim-read-age-safe="):
			var ras_v := a.substr(25).to_lower()
			Job.read_age_safe = ras_v == "on" or ras_v == "true" or ras_v == "1"
		elif a == "--belt-sim-split-pack-fix":
			Job.split_pack_fix = true
		elif a.begins_with("--belt-sim-split-pack-fix="):
			var spf_v := a.substr(26).to_lower()
			Job.split_pack_fix = spf_v == "on" or spf_v == "true" or spf_v == "1"
		elif a == "--belt-sim-packed-stabilize":
			Job.packed_stabilize = true
		elif a.begins_with("--belt-sim-packed-stabilize="):
			var ps_v := a.substr(28).to_lower()
			Job.packed_stabilize = ps_v == "on" or ps_v == "true" or ps_v == "1"
		elif a == "--belt-sim-pull-fill":
			Job.pull_fill = true
		elif a.begins_with("--belt-sim-pull-fill="):
			var pf_v := a.substr(21).to_lower()
			Job.pull_fill = pf_v == "on" or pf_v == "true" or pf_v == "1"
		elif a == "--belt-sim-split-balance":
			Job.split_balance = true
		elif a.begins_with("--belt-sim-split-balance="):
			var sb_v := a.substr(25).to_lower()
			Job.split_balance = sb_v == "on" or sb_v == "true" or sb_v == "1"
		elif a == "--belt-draw-cut-guard":
			Job.cut_guard = true
		elif a.begins_with("--belt-draw-cut-guard="):
			var cg_v := a.substr(22).to_lower()
			Job.cut_guard = cg_v == "on" or cg_v == "true" or cg_v == "1"
		elif a == "--belt-draw-sim-no-bre":
			Job.sim_no_bre = true
		elif a.begins_with("--belt-draw-sim-no-bre="):
			var snb_v := a.substr(23).to_lower()
			Job.sim_no_bre = snb_v == "on" or snb_v == "true" or snb_v == "1"
		elif a == "--belt-draw-cap-fast":
			Job.cap_fast = true
		elif a.begins_with("--belt-draw-cap-fast="):
			var cf_v := a.substr(21).to_lower()
			Job.cap_fast = cf_v == "on" or cf_v == "true" or cf_v == "1"
		elif a == "--belt-mv-dirty-range":
			Job.mv_dirty_range = true
			BeltMv.dirty_range = true
		elif a.begins_with("--belt-mv-dirty-range="):
			var dr_v := a.substr(22).to_lower()
			var dr_on := dr_v == "on" or dr_v == "true" or dr_v == "1"
			Job.mv_dirty_range = dr_on
			BeltMv.dirty_range = dr_on
		elif a == "--belt-sim-hand-dedup":
			Job.hand_dedup = true
		elif a.begins_with("--belt-sim-hand-dedup="):
			var hd_v := a.substr(22).to_lower()
			Job.hand_dedup = hd_v == "on" or hd_v == "true" or hd_v == "1"
		elif a == "--belt-verify-drill-drift":
			Job.drill_drift = true
			BeltPredict.drill_drift = true
		elif a.begins_with("--belt-verify-drill-drift="):
			var dd_v := a.substr(26).to_lower()
			var dd_on := dd_v == "on" or dd_v == "true" or dd_v == "1"
			Job.drill_drift = dd_on
			BeltPredict.drill_drift = dd_on
		elif a.begins_with("--belt-sim-ask-near="):
			Job.ask_near = a.substr(20) != "off"
		elif a.begins_with("--belt-draw-skip-same="):
			skip_same = a.substr(22) != "off"
		elif a.begins_with("--belt-draw-relook="):
			Job.relook_on = a.substr(19) != "off"
		elif a.begins_with("--belt-draw-small-pages="):
			BeltRecords.small = a.substr(24) != "off"
		elif a.begins_with("--inserter-handoff-slack="):
			Job.handoff_slack = maxi(0, int(a.substr(25)))
		elif a.begins_with("--inserter-handoff-margin="):
			handoff_margin = maxf(0.0, float(a.substr(26)))
		elif a.begins_with("--belt-surface-clock="):
			BeltBlur.surface_clock_wall = a.substr(21).to_lower() == "wall"
		elif a.begins_with("--belt-clock-smooth="):
			var cs_v := a.substr(20).to_lower()
			var cs_on := cs_v != "off" and cs_v != "false" and cs_v != "0"
			clock_smooth = cs_on
			GameClock.smooth_rate = cs_on
		elif a.begins_with("--belt-clock-margin="):
			clock_margin_smooth = a.substr(20).to_lower() == "smooth"
	InserterArms.read_flags(args)
	if not Job.split_hints and Job.split_quiet:
		print("[belt] --belt-verify-split-quiet requires --belt-sim-split-hints; forcing split_quiet=off")
		Job.split_quiet = false
	var sq_ml: MainLoop = Engine.get_main_loop()
	var sq_br: Node = (sq_ml as SceneTree).root.get_node_or_null("Bridge") if sq_ml is SceneTree else null
	if sq_br != null:
		sq_br.set("belt_split_quiet", Job.split_quiet)
	refuse_native_only()
	_ahead_fixed = AHEAD if Job.ahead_auto else Job.ahead
	for l: Array in LIVE + LIVE_VERIFY:
		_live_start[l[0]] = live_in_use(l[0])


## (debug menu, Simulation tab: debug_menu.gd) The belt fixes a tester switches off and on while playing,
## [id, name, what it does]. Only switches a job reads afresh each time and that leave nothing half done when
## flipped: not take_first or take_line (the simulation queues takes and reads for them, which would be left
## waiting), nor the lattice's creep (a lane sliding at its share isn't unwound); those need a restart.
## Nothing is saved.
const LIVE := [
	["early_stop", "Early stop", "A moving item's record ends where a stop after the drawn tick is, instead of running past it and being pulled back a job later (--belt-draw-early-stop)"],
	["ahead_auto", "Longer lead", "The simulation runs at least a job gap past the drawn tick, the drawn clock a little further behind the game for it (--belt-sim-ahead=auto, --belt-draw-lead-lag); off: a fixed lead (24 ticks, or the command line's)"],
	["rescue_seen", "Rescue seen", "A read doesn't put back an item the game no longer has where the lane was read without it: no phantoms from inserters' takes (--belt-sim-rescue-seen)"],
	["early", "Early changes", "A start or continuation after the drawn tick taken now instead of a job later: no bunching at a loop's cut (--belt-draw-early)"],
	["take_edge", "Take past the edge", "A take finds its item past its belt's front edge too, where it ran on onto the next belt (--belt-sim-take-edge)"],
	["lattice_open", "Open lattice ends", "A moving packed lane beside one drawn from the simulation lets that lane's items show in its end cell: no gap standing at the join while the line moves (--belt-draw-lattice-open)"],
	["handover", "Clean handover", "At an open lattice end each item is drawn once, by its slot or by the simulation, not both (--belt-draw-handover)"],
	["edge_shut", "Shut edge ends", "A packed lane leading out of the loaded square keeps its exit drawn by its slots, not the simulation's items stopped there as a guess (--belt-draw-edge-shut)"],
	["turn_id", "Items keep their turn", "Each item is numbered along its run and turned by its number, in packed lanes and out of them, so it keeps one turn where they meet (--belt-draw-turn-id; items already drawn take it at their next change)"],
	["lattice_tail", "Tails let go", "A packed lane whose line's tail has gone onto it, nothing close behind, is drawn from the simulation at once, not full till the bridge's next check (--belt-draw-lattice-tail)"],
	["lead_long", "Long lead", "A busy client's records that end before its next job (at a curve, a run's end) are made again in time: its lead up to 32 ticks, not 8, so no items stand at curves (--belt-draw-lead-max)"],
]
## (debug menu, Simulation tab, "Belt verification") How the bridge's reads, checks and hints correct the simulation, as LIVE.
const LIVE_VERIFY := [
	["lattice_step", "Packed lanes step", "A standing packed lane whose items move a gap and stand again (a backed-up line behind a balancer) is drawn sliding that gap at the tick they move, not standing till it flows two gaps' time (--belt-draw-lattice-creep=step, the default; =off: standing as before)"],
	["lattice_unfreeze", "Unfreeze packed lattice", "Replace SETTLE_GAPS startup stall with UNFREEZE_CHECKS hysteresis and clear FLOW_GATE stall after persistent v > 0 updates while keeping _creep_step and speed-tier m[2] checks intact (--belt-draw-lattice-unfreeze, off by default)"],
	["clock_margin", "Smooth belt clock", "The drawn belt clock's margin behind the game rises gently from a slow estimate of the jobs' time, measured where each ends; off: it rose at half the frame's step whenever a job took a second frame, a hesitate-and-surge of every item (--belt-clock-margin=smooth|old)"],
	["verify_ease", "Corrections ease", "A drawn item the simulation corrects (a late read, an adopted prediction) slides to its new place over a few ticks, at most 2 belt steps a tick on top of its motion, never back over the ground while it moves; over 1.5 tiles it snaps (--belt-verify-ease; -rate, -max)"],
	["verify_keep", "Keep until confirmed", "A drawn item the simulation drops without the game confirming it (no take, no belt removed) is drawn on with its lane for 12 ticks, and one that comes back within them goes on from where it is drawn (--belt-verify-keep[=ticks])"],
	["summary", "Group summaries", "The hello asks the bridge for its lane groups' summaries (gs; the bridge needs /f3d-bs grp and grp_sum on: the box below) at the next hello (--belt-verify-summary)"],
	["summary_log", "Compare summaries", "Each group summary compared with the simulation at its tick, agree / mismatch / late a second in the log; with Group summaries the simulation's own counts (claims, reads skipped as agreeing, group reads, untouched-lane rewrites) as [belt-verify] lines (--belt-verify-summary-log)"],
	["groups", "Lines as groups", "The simulation's lines go no further than the bridge's lane groups (lg), so a group can be swapped whole; off: its own joins as before (--belt-verify-groups)"],
	["lane", "Verify lane reads", "Every read of a lane in one of the bridge's groups is compared with the simulation's lane at its tick first: agreeing as drawn (count, kinds and stacks, places within a tick's travel), the lane isn't rewritten, only the game's ids are taken (--belt-verify-lane; needs the bridge's /f3d-bs grp)"],
	["verify_exact", "Exact verify reads", "Every belt read (sl, sh, pc, gr) is checked against the simulation at its tick within 1/256 tile first: exact matches take the game's ids with 0 rewrites; partial-line mismatches rebuild atomically or ask for the whole group (gre) (--belt-verify-exact, off by default)"],
	["verify_cert", "Certainty verify reads", "Requests bridge certainty reads (hello cr=1, lg=1, gs=1, gr=1 without vl), tightens exact gs claim checks (tol=1 and id hash), and reads wb.cr into BeltVerifyStats cert.* metrics; bridge side needs /f3d-bs cert_reads on (--belt-verify-cert, off by default)"],
	["atomic", "Ask whole groups", "A group whose summary disagrees past its pending ticks is asked for whole (gre) and swapped on the tick it was read; nothing is taken off before that read comes; off: mismatches only counted (--belt-verify-atomic; the bridge's /f3d-bs grp_read)"],
	["predict", "Predicted drill puts", "Drills' puts go into the simulation on the tick and at the place the bridge's schedule says (`/f3d-bs sched on` and `sched_send on`), the game's items taking their ids when a read names them; off: drills' items come with the reads only (--belt-verify-predict, off by default)"],
	["mach", "Predicted machine chains", "With Predicted drill puts: inserters at machines put products on and take ingredients off belts on the bridge's schedule (`/f3d-bs sched_mach on`), a wrong take swapped when the check names the game's; an inserter with its own hand events is left to them (--belt-verify-mach, off by default)"],
	["loader", "Predicted loaders", "With Predicted drill puts: loaders fill their belts from their chests and drain them into their chests in the simulation by the game's rules on the bridge's schedule (`/f3d-bs sched_loader on`), the game's ids taken from its checks; with `/f3d-bs sched_noread on` their reads are left out (--belt-verify-loader, off by default)"],
	["split_packed", "Packed splitter rows", "A splitter side packed with one kind (or over the bridge's hint budget) lets an input's item cross only once the bridge's packed rows no longer have it at the front, as the game; off: whenever its outputs have room (--belt-sim-split-packed; the bridge's /f3d-bs sx_packed)"],
	["gap_walk", "Belts move by the walk", "A line moves as the game's does: an item put in closer than a gap in front of another makes that one stand till they are a gap apart, a step of opening a line a tick, instead of the line moving as one block with the hold rules (--belt-sim-walk; with a C++ library built before it, only with --belt-sim-native=off)"],
	["walk_fix", "Walk: late read & group fixes", "With the walk on: stopped non-side-load lanes don't age unknown puts or resurrect tail items, moving wide lanes don't resurrect tail items, late inserter puts stay behind slower items, and whole-group reads age by the walk (--belt-sim-walk-fix; off by default)"],
	["side_rule", "Side-load: the game's place", "A side-loaded item goes a gap behind every main-lane item ahead of its point or in its way, and an item behind where it lands is no obstacle (--belt-sim-side-rule)"],
	["side_limit", "Side-load: up to 63", "A side-loaded item joins up to 63 past its point, not 60 (--belt-sim-side-limit)"],
	["split_state", "Splitters: the game's turns", "A splitter new to the simulation starts as one just built (right output, left input first), the wait rules of split-wake are not applied, a lone crossing in the bridge's hints sets both turns, and sides the rules don't settle are marked (--belt-sim-split-state; with a C++ library built before it, only with --belt-sim-native=off)"],
	["read_age_safe", "Safe read aging", "Do not age-and-clamp late flowing reads to 0 when aging would compress front items < 64 or downstream packed items are untouched by run_belts=6 (--belt-sim-read-age-safe; BeltSimNative only)"],
	["pull_fill", "Pull-fill continuity", "Guard speed-cut front edges in _shift_packed against pulling items across a speed-change boundary to pos < 0 (--belt-sim-pull-fill; BeltSimNative only)"],
	["split_balance", "Splitter starving ask", "Ask starving splitter output (and 1-hop downstream) reads past ask backoff, at most every 250 ms (--belt-sim-split-balance; BeltDrawNative only)"],
	["cut_guard", "Draw cut guard", "Guard BeltDrawNative against premature _cut_at_stop truncation and spurious future-tick _hold / show_at / hide_at <= show_at hiding live items on active lanes (--belt-draw-cut-guard; BeltDrawNative only)"],
	["sim_no_bre", "Sim packed no-bre", "Suppress noisy bre re-asks on packed single-kind lanes when the lattice is off (--belt-draw-sim-no-bre, off by default)"],
	["cap_fast", "Fast 3D cap partition", "Use O(N) nth_element and skip sim_cap_d2 copy in BeltDrawNative._cap_models when the lattice is off (--belt-draw-cap-fast, off by default)"],
	["mv_dirty_range", "MV dirty-page range scan", "Evaluate only touched page slot ranges (plus pile copies and moving slots) in BeltMvNative page-dirty passes (--belt-mv-dirty-range, off by default)"],
	["walk_handover", "Walk handover", "Newly-loaded walking lanes spawn initial items at the drawn tick and keep far icons / kept items until snapshots apply (--belt-walk-handover, off by default)"],
	["hand_dedup", "Hand put/take dedup", "Deduplicate re-sent hand put UIDs and overlapping spatial takes within 1 tick across a 600-tick window (--belt-sim-hand-dedup, off by default)"],
	["verify_hand", "Hand puts (hsw)", "Bypass bridge belt reads around inserters using hand swing forecasts (--belt-verify-hand, on by default on Belt v2, off on v1)"],
	["drill_drift", "Drill sv drift check", "Compare drill sv (count, front) against the simulation at the check tick and queue rate-limited bre asks on drift (--belt-verify-drill-drift, off by default)"],
	["split_pack_fix", "Split & pack read fix", "Preserve < GAP spacing and skip phantom aging/flow on packed splitter-fed lanes, sleep held SPLIT_IN inputs, and wait briefly on recent untracked sxp rows (--belt-sim-split-pack-fix, off by default)"],
	["packed_stabilize", "Stabilize packed reads", "Re-key matching full packed single-kind slices in place and reject whole-gap _shift_packed cascades beyond the lane (--belt-sim-packed-stabilize, off by default)"],
	["split_quiet", "Quiet settled splitters", "After 2 teaching hints, settled splitters predict turns without per-crossing bridge hints (hello.sq=1) and ask bre only on verification mismatch (--belt-verify-split-quiet, off by default)"],
]
## The switches the simulation itself holds (BeltSim and BeltSimNative alike), set on it between jobs.
const LIVE_SIM := ["rescue_seen", "take_edge", "split_packed", "gap_walk", "side_rule", "side_limit", "split_state",
	"walk_fix", "verify_exact", "read_age_safe", "pull_fill", "split_balance", "walk_handover", "hand_dedup",
	"split_pack_fix", "packed_stabilize", "verify_hand", "split_quiet"]
## The live switches only the C++ simulation and drawing have (refuse_native_only).
const NATIVE_ONLY := ["verify_exact", "verify_cert", "read_age_safe", "pull_fill", "split_balance", "walk_handover", "cut_guard", "hand_dedup"]
## True once a `wb` frame carrying `cr` has arrived; cleared when a `wb` frame arrives without `cr`.
static var _wb_cr_active := false


var _bridge_node_override: Node = null


static func _bridge_node() -> Node:
	var ml: MainLoop = Engine.get_main_loop()
	return (ml as SceneTree).root.get_node_or_null("Bridge") if ml is SceneTree else null


func _instance_bridge_node() -> Node:
	if _bridge_node_override != null and is_instance_valid(_bridge_node_override):
		return _bridge_node_override
	return _bridge_node()


## Single shared effective hand-forecast (`hp` / `hsw`) capability check for BeltItems (`Job.verify_hand` / `handle()`).
func effective_verify_hand() -> bool:
	var br := _instance_bridge_node()
	var br_ok := true
	if br != null and "peer_hand_supported" in br:
		br_ok = bool(br.get("peer_hand_supported"))
	var peer_ok := (not old_bridge_seen) and br_ok
	var arg_list: PackedStringArray = Job._verify_hand_args if (Job._verify_hand_args is PackedStringArray and Job._verify_hand_args_gen == Switches.args_gen()) else Switches.args()
	return BeltV2.effective_verify_hand(arg_list, peer_ok, Job._verify_hand_live)
## (ahead_auto off) The fixed lead: the command line's --belt-sim-ahead=N, else AHEAD.
static var _ahead_fixed := AHEAD
## Changes from the menu waiting for the next job's start (_take_live): a running job (on a worker thread)
## reads the statics and its simulation's switches, so they change only between jobs, on the main thread.
static var _live := {}
## Each switch as the command line set it (read_flags).
static var _live_start := {}


## A switch's value: the one waiting for the next job, else the one in use (at first the command line's).
static func live_on(id: String) -> bool:
	return bool(_live[id]) if _live.has(id) else live_in_use(id)


## A switch's value as the command line set it (as the jobs use it now, before read_flags).
static func live_started(id: String) -> bool:
	return bool(_live_start[id]) if _live_start.has(id) else live_in_use(id)


## A switch's value as the jobs use it now.
static func live_in_use(id: String) -> bool:
	match id:
		"early_stop": return Job.early_stop
		"ahead_auto": return Job.ahead_auto
		"rescue_seen": return Job.rescue_seen
		"early": return Job.early
		"take_edge": return Job.take_edge
		"lattice_open": return BeltLattice.mask_open
		"handover": return BeltLattice.handover
		"turn_id": return BeltLattice.turn_id
		"edge_shut": return BeltLattice.edge_shut
		"lattice_tail": return BeltLattice.tail
		"lead_long": return lead_max > LEAD_OLD
		"split_packed": return Job.split_packed
		"gap_walk": return BeltSim.gap_walk
		"walk_fix": return BeltSim.walk_fix
		"side_rule": return BeltSim.side_rule
		"side_limit": return BeltSim.side_limit
		"split_state": return BeltSim.split_state
		"verify_ease": return Job.verify_ease
		"verify_keep": return Job.verify_keep
		"predict": return Job.predict
		"mach": return Job.mach
		"loader": return Job.loader
		"lattice_step": return BeltLattice.creep_step and not BeltLattice.creep
		"lattice_unfreeze": return BeltLattice.unfreeze
		"clock_margin": return clock_margin_smooth
		"summary": return BeltGroups.sum_on
		"summary_log": return BeltGroups.sum_log_on
		"groups": return BeltGroups.groups_on
		"atomic": return BeltGroups.atomic_on
		"lane": return BeltGroups.lane_on
		"verify_exact": return BeltGroups.exact_on
		"verify_cert": return Job.verify_cert
		"read_age_safe": return Job.read_age_safe
		"pull_fill": return Job.pull_fill
		"split_balance": return Job.split_balance
		"cut_guard": return Job.cut_guard
		"sim_no_bre": return Job.sim_no_bre
		"cap_fast": return Job.cap_fast
		"mv_dirty_range": return Job.mv_dirty_range
		"walk_handover": return Job.walk_handover
		"hand_dedup": return Job.hand_dedup
		"verify_hand": return Job.verify_hand
		"drill_drift": return Job.drill_drift
		"split_pack_fix": return Job.split_pack_fix
		"packed_stabilize": return Job.packed_stabilize
		"split_quiet": return Job.split_quiet
	return false


## A switch changed (the debug menu): taken at the next job's start.
static func set_live(id: String, on: bool) -> void:
	_live[id] = on


## (main thread, no job running) The waiting switches into the statics a job reads, and into this
## simulation's own (a State made later takes them from the statics).
func _take_live() -> void:
	if _live.is_empty():
		return
	for id: String in _live:
		var on: bool = _live[id]
		if on and id in NATIVE_ONLY and _state != null and _state.sim is BeltSim:
			print("[belt] C++ simulation only, left off with belt_sim.gd: ", id)
			on = false
		match id:
			"early_stop": Job.early_stop = on
			"ahead_auto":
				Job.ahead_auto = on
				Job.ahead = AHEAD if on else _ahead_fixed
			"rescue_seen": Job.rescue_seen = on
			"early": Job.early = on
			"take_edge": Job.take_edge = on
			"lattice_open": BeltLattice.mask_open = on
			"handover": BeltLattice.handover = on
			"turn_id": BeltLattice.turn_id = on
			"edge_shut": BeltLattice.edge_shut = on
			"lattice_tail": BeltLattice.tail = on
			"lead_long": lead_max = LEAD_LONG if on else LEAD_OLD
			"split_packed": Job.split_packed = on
			"clock_margin":
				clock_margin_smooth = on
				_cm.reset()
			"gap_walk": BeltSim.gap_walk = on
			"walk_fix": BeltSim.walk_fix = on
			"side_rule": BeltSim.side_rule = on
			"side_limit": BeltSim.side_limit = on
			"split_state": BeltSim.split_state = on
			"verify_ease": Job.verify_ease = on
			"verify_keep": Job.verify_keep = on
			"predict":
				Job.predict = on
				# (hello sp at the next hello: the bridge's sched_noread follows. The autoload looked up, not named: this
				# script also runs where there is none, the headless tests.)
				var ml := Engine.get_main_loop()
				var br: Node = (ml as SceneTree).root.get_node_or_null("Bridge") if ml is SceneTree else null
				if br != null:
					br.set("belt_predict", on)
			"loader":
				Job.loader = on
				var ml3 := Engine.get_main_loop()
				var br3: Node = (ml3 as SceneTree).root.get_node_or_null("Bridge") if ml3 is SceneTree else null
				if br3 != null:
					br3.set("belt_predict_loader", on)
			"mach":
				Job.mach = on
				var ml2 := Engine.get_main_loop()
				var br2: Node = (ml2 as SceneTree).root.get_node_or_null("Bridge") if ml2 is SceneTree else null
				if br2 != null:
					br2.set("belt_predict_mach", on)
			"lattice_step":
				BeltLattice.creep_step = on
				if on:
					BeltLattice.creep = false
			"lattice_unfreeze":
				BeltLattice.unfreeze = on
				if _state != null and _state.lattice != null and _state.lattice.has_method("set_unfreeze"):
					_state.lattice.set_unfreeze(on)
			"summary": BeltGroups.sum_on = on
			"summary_log": BeltGroups.sum_log_on = on
			"groups": BeltGroups.groups_on = on
			"atomic": BeltGroups.atomic_on = on
			"lane": BeltGroups.lane_on = on
			"verify_exact": BeltGroups.exact_on = on
			"verify_cert":
				Job.verify_cert = on
				BeltGroups.cert_on = on
				var br_c := _bridge_node()
				if br_c != null:
					br_c.set("belt_verify_cert", on)
			"read_age_safe": Job.read_age_safe = on
			"pull_fill": Job.pull_fill = on
			"split_balance":
				Job.split_balance = on
				if _state != null and _state.draw != null and _state.draw.has_method("set_ask_starving_splitters"):
					_state.draw.set_ask_starving_splitters(on)
			"cut_guard":
				Job.cut_guard = on
				if _state != null and _state.draw != null and _state.draw.has_method("set_cut_guard"):
					_state.draw.set_cut_guard(on)
			"sim_no_bre":
				Job.sim_no_bre = on
				if _state != null and _state.draw != null and _state.draw.has_method("set_sim_no_bre"):
					_state.draw.set_sim_no_bre(on)
			"cap_fast":
				Job.cap_fast = on
				if _state != null and _state.draw != null and _state.draw.has_method("set_cap_fast"):
					_state.draw.set_cap_fast(on)
			"mv_dirty_range":
				Job.mv_dirty_range = on
				BeltMv.dirty_range = on
				if _mv != null and _mv._native != null and _mv._native.has_method(&"set_dirty_range"):
					_mv.finish_pending()
					_mv._native.call("set_dirty_range", on)
			"walk_handover":
				Job.walk_handover = on
				if _state != null and _state.draw != null and _state.draw.has_method("set_walk_handover"):
					_state.draw.set_walk_handover(on)
				var ml4: MainLoop = Engine.get_main_loop()
				var br4: Node = (ml4 as SceneTree).root.get_node_or_null("Bridge") if ml4 is SceneTree else null
				if br4 != null:
					br4.set("belt_walk_prio", on)  # (hello wlp at the next hello)
				if on and _state != null and _state.square.z >= 0.0 and _state.square_ticks.is_empty():
					_state.square_ticks.append([0, _state.square])
				if not on and _state != null:
					# (Off: nothing kept for it.)
					_state.square_ticks.clear()
					_state.unapplied_lanes.clear()
					_state._sl_tick.clear()
			"hand_dedup":
				Job.hand_dedup = on
			"verify_hand":
				Job.verify_hand = on
				var ml5: MainLoop = Engine.get_main_loop()
				var br5: Node = (ml5 as SceneTree).root.get_node_or_null("Bridge") if ml5 is SceneTree else null
				if br5 != null:
					br5.set("belt_verify_hand", on)
				if not on:
					_hsw_ins_sent.clear()
					_hsw_del.clear()
					_hsw_v2_ins_sent.clear()
					_hsw_v2_del.clear()
			"drill_drift":
				Job.drill_drift = on
				BeltPredict.drill_drift = on
			"split_pack_fix":
				Job.split_pack_fix = on
			"packed_stabilize":
				Job.packed_stabilize = on
			"split_quiet":
				if on and not Job.split_hints:
					print("[belt] split_quiet requires split_hints; forcing split_quiet=off")
					on = false
				Job.split_quiet = on
				var ml6: MainLoop = Engine.get_main_loop()
				var br6: Node = (ml6 as SceneTree).root.get_node_or_null("Bridge") if ml6 is SceneTree else null
				if br6 != null:
					br6.set("belt_split_quiet", on)
					if bool(br6.get("world_ready")):
						br6.call("_send_hello")
		if id in ["summary", "summary_log", "groups", "lane", "atomic", "verify_exact", "verify_cert"] and _state != null and _state.sim != null:
			_state.sim.set("verify_groups", BeltGroups.groups_on)
			_state.sim.set("verify_lane", BeltGroups.lane_on)
			_state.sim.set("verify_exact", BeltGroups.exact_on or Job.verify_cert)
			_state.sim.set("exact_gre", (BeltGroups.atomic_on or BeltGroups.exact_on or Job.verify_cert) and not _state.groups.gre_unavailable)
			_state.sim.set("verify_summary", (BeltGroups.sum_on or Job.verify_cert) and BeltGroups.claims_on)
			_state.sim.set("verify_stats_on", BeltGroups.sum_log_on)
		if id in LIVE_SIM and _state != null and _state.sim != null:
			# (set(): a library built before the switch has no such property and runs as before.)
			if not (id in NATIVE_ONLY and (_state.sim is BeltSim)):
				_state.sim.set(id, on)
	_live.clear()


## The switches only the C++ simulation and drawing have (belt_sim.gd has stubs): with belt_sim.gd in use
## (--belt-sim-native=off, or a library built before a walk switch) they are turned off with a line in the log, so
## the hello asks for nothing they need (`gr`). Returns the ones turned off.
static func refuse_native_only() -> PackedStringArray:
	var off := PackedStringArray()
	NativeLibrary.ensure()
	if ClassDB.class_exists(NATIVE_SIM) and not State.force_gd:
		return off
	if BeltGroups.exact_on:
		BeltGroups.exact_on = false
		off.append("--belt-verify-exact")
	if Job.verify_cert or BeltGroups.cert_on:
		Job.verify_cert = false
		BeltGroups.cert_on = false
		off.append("--belt-verify-cert")
	if Job.read_age_safe:
		Job.read_age_safe = false
		off.append("--belt-sim-read-age-safe")
	if Job.pull_fill:
		Job.pull_fill = false
		off.append("--belt-sim-pull-fill")
	if Job.split_balance:
		Job.split_balance = false
		off.append("--belt-sim-split-balance")
	if Job.walk_handover:
		Job.walk_handover = false
		off.append("--belt-walk-handover")
	if Job.cut_guard:
		Job.cut_guard = false
		off.append("--belt-draw-cut-guard")
	if Job.hand_dedup:
		Job.hand_dedup = false
		off.append("--belt-sim-hand-dedup")
	if not off.is_empty():
		print("[belt] C++ simulation only, off with belt_sim.gd: ", ", ".join(off))
		var br := _bridge_node()
		if br != null:
			br.set("belt_walk_prio", false)
			br.set("belt_verify_cert", false)
	return off


static func flags_text() -> String:
	return ("ahead auto (at least %d, lag +%.0f at most), " % [Job.ahead, lead_lag] if Job.ahead_auto else "ahead %d, " % Job.ahead) + "early stop %s, " % ("on" if Job.early_stop else "off") + "gone order %s, lead %s, head move %s, read apply %s, read conserve %s, read forward %s, shift keep %s, read skip same %s, take first %s, take line %s, take edge %s, rescue seen %s, ug guard %s, hold %s, dead walls %s, split wake %s, split hints %s, split packed %s, split reconcile %s, coalesce %s, view %s, margin %.0f, native draw %s, pile %s, lattice %s%s, lattice unison %s, lattice settle %s, early %s, job %s" % [
		"on" if Job.gone_order else "off", "on" if Job.lead_on else "off", "on" if State.head_move else "off",
		"on" if Job.read_apply else "off", "on" if Job.read_conserve else "off", "on" if Job.read_forward else "off", "on" if Job.shift_keep else "off",
		"on" if Job.read_skip_same else "off", "on" if Job.take_first else "off", "on" if Job.take_line else "off", "on" if Job.take_edge else "off", "on" if Job.rescue_seen else "off", "on" if Job.ug_guard else "off", "on" if Job.hold else "off",
		"on" if Job.dead_walls else "off", "on" if Job.split_wake else "off", "on" if Job.split_hints else "off",
		"on" if Job.split_packed else "off",
		"on" if Job.split_reconcile else "off", "on" if Job.coalesce else "off", "on" if Job.view_cull else "off", margin_max,
		"on" if State.draw_native and ClassDB.class_exists(NATIVE_DRAW) else "off", "one" if Job.pile_one else "each",
		(("world " + ("all" if BeltLattice.world_all else "straight")) if BeltLattice.world else "sim") if BeltLattice.on else "off",
		(", lattice standing " + ("obs" if BeltLattice.standing_obs else "world") + ", lattice piles " + ("on" if BeltLattice.piles else "off")
			+ ", lattice turns " + ("item" if BeltLattice.item_turns else "slot")
			+ ", lattice mask " + ("own" if BeltLattice.mask_own else "entry" if BeltLattice.mask_inner else "ends") + ", lattice open " + ("on" if BeltLattice.mask_open else "off") + ", handover " + ("new" if BeltLattice.handover else "old") + ", turn id " + ("new" if BeltLattice.turn_id else "old") + ", edge shut " + ("on" if BeltLattice.edge_shut else "off") + ", lattice close " + ("on" if BeltLattice.close else "off")
			+ ", lattice sim full " + ("on" if BeltLattice.sim_full else "off") + ", lattice tail " + ("on" if BeltLattice.tail else "off") + ", lattice start " + (("stops" if BeltLattice.start_stops else "on") if BeltLattice.start else "off") + ", lattice creep " + (("flow" if BeltLattice.creep_flow else "on") if BeltLattice.creep else ("step" if BeltLattice.creep_step else "off")) + ", lattice unfreeze " + ("on" if BeltLattice.unfreeze else "off")
			+ ", lattice native " + ("on" if State.lattice_native and ClassDB.class_exists(NATIVE_LATTICE) else "off")) if BeltLattice.on else "",
		"on" if BeltLattice.unison else "off", "on" if BeltLattice.settle else "off", "on" if Job.early else "off",
		"thread" if job_thread else ("pool/high" if job_high else "pool/low")] + ", later %s, park lattice %s, ask %s%s, skip same %s, pages %s, replace at %s, removed now %s" % [
		"tick" if Job.later_tick else "list", "on" if Job.park_lat else "off", "view" if Job.ask_view else "all",
		" near" if Job.ask_near else "", "on" if skip_same else "off", "64 KB" if BeltRecords.small else "256 KB",
		"on" if Job.replace_at else "off", "on" if removed_now else "off"] 		+ ", clock margin " + ("smooth" if clock_margin_smooth else "old") + ", relook " + ("on" if Job.relook_on else "off") + ", " + InserterArms.flags_text() + (" (slack %d, margin %.1f jobs)" % [Job.handoff_slack,
		handoff_margin] if InserterArms.wants_handoff() else "")


func _ready() -> void:
	_clock.ease = 0.5
	_cards.name = "Cards"
	_cards.belt_footprints = true
	_cards.contact = true  # a soft rim on the belt under each item (item_contact.gdshader)
	_cards.casts_shadow = false
	_cards.render_layers = ItemCards.BELT_LAYER
	_cards.allow_lod = true
	_cards.split_bands = true
	_cards.use_shadow_proxy = true
	add_child(_cards)
	_lat_cards.name = "LatticeCards"
	_lat_cards.belt_footprints = true
	_lat_cards.contact = true
	_lat_cards.casts_shadow = false
	_lat_cards.render_layers = ItemCards.BELT_LAYER
	_lat_cards.record_tex = 1
	_lat_cards.allow_lod = true
	_lat_cards.split_bands = true
	_lat_cards.use_shadow_proxy = true
	add_child(_lat_cards)
	_drop_cards.name = "DropCards"
	_drop_cards.contact = true
	_drop_cards.casts_shadow = false
	_drop_cards.render_layers = ItemCards.BELT_LAYER
	add_child(_drop_cards)
	_bench = Switches.has("--item-bench")
	# A movie's frame stands for 1/60 s while workers take real time: jobs would land late on its clock.
	_sync = _sync or Switches.has("--belt-items-sync") or Engine.get_write_movie_path() != ""
	_lockstep_setup(Switches.args())
	Job.debug = Switches.has("--belt-sim-debug")
	BeltV2.read_flags(Switches.args())
	if _lock_on:
		BeltV2.pump_budget_us = 0  # (slices of wall time: a slow PC's replay handed an update over a frame later than a quick one's)
		BeltV2.count_budget_us = 0
	read_flags(Switches.args())
	BeltLinesDraw.read_flags(Switches.args())
	for ga in Switches.args():
		if ga.begins_with("--belt-v2-gap-dump="):
			var gp := ga.substr(19).split(",")
			if gp.size() == 4:
				_gap_dump.append(PackedFloat64Array([float(gp[0]), float(gp[1]), float(gp[2]), float(gp[3])]))
			elif gp.size() == 5:
				# (x, y, tick0, tick1, uid: that one item's record every frame in the window, drawn or not)
				_gap_dump.append(PackedFloat64Array([float(gp[0]), float(gp[1]), float(gp[2]), float(gp[3]), float(gp[4])]))
	if BeltV2.wanted():
		_v2 = BeltV2.new()
		_v2.meta_sink = Callable(self, "_v2_push_meta")
		_v2_make_draw()
		_clock.stall_lead = true
	var br: Node = _bridge_node()
	if br != null and br.has_signal("work_budget_updated"):
		var cb := Callable(push_verify_wb_stats)
		if not br.work_budget_updated.is_connected(cb):
			br.work_budget_updated.connect(cb)
		var wb_v: Variant = br.get("work_budget")
		_wb_cr_active = wb_v is Dictionary and (wb_v as Dictionary).has("cr")
	else:
		_wb_cr_active = false
	if Switches.on("--belt-verify-hud", false):
		set_verify_hud(true)
	if State.force_gd and not (_state.sim is BeltSim) or _state.records.rows != BeltRecords.new().rows:
		_state = State.new()  # (--belt-sim-native=off, --belt-draw-small-pages: the first was made before the flags were read)
	_state.curve_blend()  # (the first State was made before the flags were read)
	for a in Switches.args():
		if a.begins_with("--belt-capture="):
			_capture = FileAccess.open(a.substr(15), FileAccess.WRITE)
		elif a.begins_with("--belt-draw-dump="):
			Job.dump = FileAccess.open(a.substr(17), FileAccess.WRITE)
			Job.dump_apply = FileAccess.open(a.substr(17) + ".apply.jsonl", FileAccess.WRITE)
	_truth = BeltTruthLog.from_args(Switches.args()) as BeltTruthLog
	if _truth != null and _v2_draw != null:
		_truth.v2_draw = _v2_draw
		_truth.v2_adapter = _v2
	if _truth != null:
		_truth.coverage_hook = _v2_truth_coverage
		BeltTruthLog.switch_hook = _truth_switch
		BeltTruthLog.ready_hook = _truth_ready
		BeltTruthLog.restart_hook = _truth_restart
		BeltTruthLog.rejoin_hook = _truth_rejoin
	if _bench:
		RenderingServer.viewport_set_measure_render_time(get_viewport().get_viewport_rid(), true)


## (--belt-verify-hud, the debug menu's Belt verification) The counter readout on or off; dev tools only (false without
## them, nothing started). Off frees the panel and stops the counting.
func set_verify_hud(on: bool) -> bool:
	var hud := get_node_or_null("BeltVerifyHud")
	if on and not Settings.dev_tools():
		return false
	BeltVerifyStats.on = on
	if _state != null and _state.sim != null:
		_state.sim.set("rw_count_on", on)  # (rewrite counts for the readout only while it is on)
	if on and hud == null:
		hud = BeltVerifyHud.new()
		hud.name = "BeltVerifyHud"
		add_child(hud)
	elif not on:
		if hud != null:
			hud.queue_free()
		BeltVerifyStats.clear()
	return true


## Pushes aggregate rewrite, hand, and exact-verify totals from the simulation into BeltVerifyStats.
## Reads bridge certainty stats (`wb.cr`: [uncertain_groups, uncertain_lanes, checks, ok, drift, stale_max, lat_max, min_score])
## into BeltVerifyStats, tracking whether bridge certainty telemetry is currently active.
static func push_verify_wb_stats(wb: Dictionary) -> void:
	var cr_v: Variant = wb.get("cr")
	if (cr_v is Array or cr_v is PackedInt64Array) and cr_v.size() >= 8:
		_wb_cr_active = true
		if not BeltVerifyStats.on:
			return
		BeltVerifyStats.set_value("cert.uncertain_groups", float(int(cr_v[0])))
		BeltVerifyStats.set_value("cert.uncertain_lanes", float(int(cr_v[1])))
		BeltVerifyStats.set_total("cert.checks", float(int(cr_v[2])))
		BeltVerifyStats.set_total("cert.ok", float(int(cr_v[3])))
		BeltVerifyStats.set_total("cert.drift", float(int(cr_v[4])))
		BeltVerifyStats.set_value("cert.stale_max", float(int(cr_v[5])))
		BeltVerifyStats.set_value("cert.lat_max", float(int(cr_v[6])))
		BeltVerifyStats.set_value("cert.min_score", float(int(cr_v[7])))
	else:
		_wb_cr_active = false


static func push_verify_sim_stats(sim: Object, groups: BeltGroups = null) -> void:
	var br := _bridge_node()
	if br != null:
		var wb_v: Variant = br.get("work_budget")
		if wb_v is Dictionary and not (wb_v as Dictionary).is_empty():
			push_verify_wb_stats(wb_v as Dictionary)
	if not BeltVerifyStats.on or sim == null:
		return
	var vs: Dictionary = sim.verify_stats(false) if sim.has_method("verify_stats") else {}
	if not vs.is_empty():
		BeltVerifyStats.set_total("read.applied", float(int(vs.get("n_reads_applied", 0))))
		BeltVerifyStats.set_total("read.rewrites", float(int(vs.get("n_rewrites", 0))))
		BeltVerifyStats.set_total("read.rewrites_same", float(int(vs.get("n_rewrites_same", 0))))
		BeltVerifyStats.set_total("read.skipped_agreeing", float(int(vs.get("n_skipped_agreeing", 0))))
		BeltVerifyStats.set_value("split.settled", float(int(vs.get("sq_settled_sides", 0))))
		BeltVerifyStats.set_total("split.hints", float(int(vs.get("sq_hints", 0))))
		BeltVerifyStats.set_total("split.verified_ok", float(int(vs.get("sq_verified_ok", 0))))
		BeltVerifyStats.set_total("split.mismatch", float(int(vs.get("sq_mismatch", 0))))
		BeltVerifyStats.set_total("split.bre", float(int(vs.get("sq_bre", 0))))
	var nh_v: Variant = sim.get("n_hand")
	if nh_v is PackedInt64Array:
		var nh: PackedInt64Array = nh_v
		if nh.size() >= 6:
			BeltVerifyStats.set_total("hand.puts", float(nh[BeltSim.HAND_PUT]))
			BeltVerifyStats.set_total("hand.takes", float(nh[BeltSim.HAND_TAKEN]))
			BeltVerifyStats.set_total("hand.dedup_had", float(nh[BeltSim.HAND_HAD]))
			BeltVerifyStats.set_total("hand.take_none", float(nh[BeltSim.HAND_NONE]))
	if sim.has_method("hsw_stats"):
		var hs: Variant = sim.call("hsw_stats")
		if hs is Dictionary and not (hs as Dictionary).is_empty():
			var hd: Dictionary = hs
			BeltVerifyStats.set_total("hand.hsw_swings", float(int(hd.get("hsw_swings", 0))))
			BeltVerifyStats.set_total("hand.hsw_held", float(int(hd.get("hsw_held", 0))))
			BeltVerifyStats.set_total("hand.hsw_blocked", float(int(hd.get("hsw_blocked", 0))))
			BeltVerifyStats.set_total("hand.hsw_landed", float(int(hd.get("hsw_landed", 0))))
			BeltVerifyStats.set_total("hand.hsw_gone", float(int(hd.get("hsw_gone", 0))))
			BeltVerifyStats.set_total("hand.hsw_swaps", float(int(hd.get("hsw_swaps", 0))))
			BeltVerifyStats.set_total("hand.hsw_ie_dropped", float(int(hd.get("hsw_ie_dropped", 0))))
	if BeltGroups.exact_on or Job.verify_cert:
		var exact_ok := int(groups.exact_ok_total) if groups != null else int(vs.get("verify_exact_ok", 0))
		var exact_mis := int(groups.exact_mis_total) if groups != null else int(vs.get("verify_exact_mismatch", 0))
		if _wb_cr_active:
			BeltVerifyStats.set_total("cert.local_ok", float(exact_ok))
			BeltVerifyStats.set_total("cert.local_drift", float(exact_mis))
		else:
			BeltVerifyStats.set_total("cert.ok", float(exact_ok))
			BeltVerifyStats.set_total("cert.drift", float(exact_mis))
			BeltVerifyStats.set_total("cert.checks", float(exact_ok + exact_mis))


## (--belt-truth-cmd, tools/belt_truth.py --toggle client:<id>=on|off) A belt switch live, as the debug menu's
## Simulation tab sets it (set_live: taken at the next job); a name it doesn't know is said so, nothing changed.
## (--belt-truth-cmd `ready`) Whether what the view needs has loaded: the bridge's belt load over (its `ld` flag
## cleared since the last load), the world's chunks in view drawn (world.undrawn()), and the draw job applied.
func _truth_ready() -> Dictionary:
	var undrawn := -1
	if world != null and world.has_method("undrawn"):
		undrawn = int(world.call("undrawn"))
	var belts_ok := load_done_msec > 0
	var v2_ok := true
	if _v2 != null:
		v2_ok = _v2_draw != null and (not bool(_v2_draw.call("available")) \
				or (_v2.generation == _v2_draw_gen and _v2_draw.has_method("has_first_done") and bool(_v2_draw.call("has_first_done"))))
	var applied_ok := v2_ok if (_v2 != null and _v2.v1_count() == 0) else (_has_applied and v2_ok)
	if not truth_ready_strict:
		return {"belts": belts_ok, "undrawn": undrawn, "applied": applied_ok}
	var bridge := get_node_or_null("/root/Bridge") if is_inside_tree() else null
	var world_ready_ok := true if bridge == null else bool(bridge.get("world_ready"))
	var chunks_ok := false
	var building := 0
	if world != null:
		var chunks_v: Variant = world.get("chunks")
		chunks_ok = chunks_v is Dictionary and not (chunks_v as Dictionary).is_empty()
		for qname: String in ["_dirty", "_pending", "_partial", "_prep_jobs"]:
			var qv: Variant = world.get(qname)
			if qv is Dictionary:
				building += (qv as Dictionary).size()
		if world.has_method("terrain_queue_size"):
			building += int(world.call("terrain_queue_size"))
	if not world_ready_ok or not chunks_ok or building > 0:
		undrawn = maxi(undrawn, 0) + (0 if (world_ready_ok and chunks_ok) else 1) + building
	return {"belts": belts_ok and world_ready_ok, "undrawn": undrawn, "applied": applied_ok}


## (--belt-truth-cmd `restart`, tools/belt_truth.py --fixture --session shared) The recording again from its first frame in this
## client: Bridge.replay_restart; the welcome it brings back resets this node (reset()) and the whole world as a first one.
func _truth_restart(sends_path: String) -> bool:
	var bridge := get_node_or_null("/root/Bridge")
	return bridge != null and bridge.has_method("replay_restart") and bool(bridge.call("replay_restart", sends_path))


## (--belt-truth-cmd `rejoin`) Leaves and joins again in this process (Bridge.rejoin), for a switch that changes the hello.
func _truth_rejoin() -> bool:
	var bridge := get_node_or_null("/root/Bridge")
	return bridge != null and bridge.has_method("rejoin") and bool(bridge.call("rejoin"))


func _truth_switch(id: String, value: String) -> String:
	if id.begins_with("v2_"):
		# (--belt-engine=v2, tools/belt_truth.py --toggle "<t>:client:v2_<name>=on|off") a v2 switch turned mid-run
		if _v2 == null:
			return "v2 switch %s: not running v2" % id
		var on2 := value in ["on", "1", "true", "yes"]
		return _v2.set_live(id.substr(3), on2)
	for l: Array in LIVE + LIVE_VERIFY:
		if str(l[0]) == id:
			# (`default`, tools/belt_truth.py --session shared: the value the client started with, so a side that sets a
			# switch can be undone by the next side that doesn't)
			var on := live_started(id) if value == "default" else value in ["on", "1", "true", "yes"]
			set_live(id, on)
			return "%s %s (next job)" % [id, "on" if on else "off"]
	return "unknown switch %s (belt_items.gd LIVE, LIVE_VERIFY)" % id


func _exit_tree() -> void:
	_mv.finish_pending()
	if RenderingServer.frame_pre_draw.is_connected(_mv.finish_pending):
		RenderingServer.frame_pre_draw.disconnect(_mv.finish_pending)
	_v2_split = false
	_truth_due = false
	if RenderingServer.frame_pre_draw.is_connected(_v2_frame_end):
		RenderingServer.frame_pre_draw.disconnect(_v2_frame_end)
	if _v2 != null and not BeltV2.log_periodic:
		_v2.log_summary_once()
	if _v2_draw != null:
		_v2_draw.call("_join")  # (a v2 frame still on a pool thread)
	_wait(false)
	_worker_close()
	_capture_close()
	if _truth != null:
		_truth.close()


## (job lockstep) The recording's `.jobs` written, or a replay's read.
func _lockstep_setup(args: PackedStringArray) -> void:
	if _sync:
		return
	var rec := ""
	var rep := ""
	var on := true
	for arg in args:
		if arg.begins_with("--belt-record="):
			rec = arg.get_slice("=", 1)
		elif arg.begins_with("--belt-replay="):
			rep = arg.get_slice("=", 1)
		elif arg.begins_with("--belt-replay-lockstep="):
			on = arg.get_slice("=", 1) != "off"
	if rec != "":
		_jobs_rec = FileAccess.open(rec + ".jobs", FileAccess.WRITE)
	if rep == "" or not on or not FileAccess.file_exists(rep + ".jobs"):
		return
	var text := FileAccess.get_file_as_string(rep + ".jobs")
	for line in text.split("\n", false):
		var w := line.split(" ", false)
		if w.size() < 3:
			continue
		var s := int(w[0])
		if not _lock_starts.is_empty() and s < _lock_starts[_lock_starts.size() - 1]:
			continue  # (in order of start; a line out of order is dropped)
		_lock_starts.append(s)
		_lock_lags.append(maxi(0, int(w[1]) - s))
		_lock_tooks.append(float(w[2]))
	_lock_on = not _lock_starts.is_empty()
	print("[belt-replay] job lockstep: %d recorded jobs%s" % [_lock_starts.size(), "" if _lock_on else " (none: as live)"])


## (job lockstep) The recorded job that started last at or before line `start` (the first one before them all).
func _lock_index(start: int) -> int:
	var i := _lock_starts.bsearch(start, false) - 1
	return clampi(i, 0, _lock_starts.size() - 1)


func _frame_line() -> int:
	# (The autoload looked up, not named: belt_items.gd also compiles where there is none, the headless -s tests.)
	var ml := Engine.get_main_loop()
	var br: Node = (ml as SceneTree).root.get_node_or_null("Bridge") if ml is SceneTree else null
	return int(br.call("frame_line")) if br != null else -1


## (job lockstep) Waits for the running job's result (a job recorded as applied by now must be applied now).
func _lock_block() -> void:
	var t0 := Time.get_ticks_usec()
	while _job_active() and not _job_completed():
		OS.delay_usec(100)
		if Time.get_ticks_usec() - t0 > 10000000:
			push_warning("belt items: job lockstep waited 10 s for a job")
			break


func _job_active() -> bool:
	return _task >= 0 or _worker_busy


func _job_completed() -> bool:
	if _task >= 0:
		return WorkerThreadPool.is_task_completed(_task)
	if _worker_busy:
		_worker_mutex.lock()
		var d := _worker_done
		_worker_mutex.unlock()
		return d
	return false


func _worker_run() -> void:
	MainCores.thread_started()  # --main-cores: the belt draw job on the big cores too
	while true:
		_worker_sem.wait()
		_worker_mutex.lock()
		var stop := _worker_stop
		var j := _worker_pending
		_worker_pending = null
		_worker_mutex.unlock()
		if stop:
			break
		if j != null:
			j.run()
			_worker_mutex.lock()
			_worker_done = true
			_worker_mutex.unlock()
			_worker_done_sem.post()


func _worker_close() -> void:
	if _worker_thread == null:
		return
	_worker_mutex.lock()
	_worker_stop = true
	_worker_mutex.unlock()
	_worker_sem.post()
	_worker_thread.wait_to_finish()
	_worker_thread = null
	_worker_stop = false


## Queues a message for the capture file (written on _capture_thread), or writes it now.
func _capture_line(msg: Dictionary) -> void:
	# (A binary part's packed lists written as its JSON has them: the capture reads the same either way.)
	msg = WireDecode.plain(msg)
	if not capture_thread:
		_capture.store_line(JSON.stringify(msg))
		return
	if _capture_thread == null:
		_capture_thread = Thread.new()
		_capture_thread.start(_capture_run)
	_capture_mutex.lock()
	_capture_queue.append(msg)
	_capture_mutex.unlock()
	_capture_sem.post()


## The capture thread: writes queued messages as JSON until told to stop (the queue is drained first).
func _capture_run() -> void:
	while true:
		_capture_sem.wait()
		_capture_mutex.lock()
		var batch := _capture_queue
		_capture_queue = []
		var stop := _capture_stop
		_capture_mutex.unlock()
		for m in batch:
			_capture.store_line(JSON.stringify(m))
		if stop and batch.is_empty():
			break
	_capture.flush()


func _capture_close() -> void:
	if _capture_thread == null:
		return
	_capture_mutex.lock()
	_capture_stop = true
	_capture_mutex.unlock()
	_capture_sem.post()
	_capture_thread.wait_to_finish()
	_capture_thread = null


func reset() -> void:
	_parts = []
	_parts_tick = -1
	_wait(false)
	var height := _state.height
	var inset := _state.lane_inset  # (read once from the belt's pack in _find_height: a new State would drop it for good)
	_state = State.new()
	_state.height = height
	_state.lane_inset = inset
	old_bridge_seen = false
	_inbox.clear()
	_hsw_ins_sent.clear()
	_hsw_del.clear()
	_hsw_v2_ins_sent.clear()
	_hsw_v2_del.clear()
	_removed.clear()
	_built_tiles.clear()
	_cards.reset()
	_lat_cards.reset()
	_drop_cards.reset()
	_mv.reset()
	if _truth != null:
		_truth.reset()
	_last_aabb = AABB(Vector3(-1.0e5, -16.0, -1.0e5), Vector3(2.0e5, 96.0, 2.0e5))
	_drops.clear()
	_lat_records = null
	_lat_mask = null
	_lat_mask_tiles.clear()
	RenderingServer.global_shader_parameter_set("f3d_belt_lattice_on", 0.0)
	_lat_on_set = 0.0
	_known.clear()
	_known_ver += 1
	# (A new State: its records start with no looks and no far icons' chunks.)
	_known_sent = -1
	_known_copy = null
	_far_copy = null
	_far_ver = -3
	_kept_chunks.clear()
	_ho_last = []
	_v2_last_presented_sq = Vector3(0.0, 0.0, -1.0)
	_v2_capture_eng = null
	_v2_last_draw = null
	_dressing.clear()
	_relook.clear()
	_positions.clear()
	_count = 0
	_square = Vector3(0.0, 0.0, -1.0)
	_fs_prev.clear()
	_fs_fig_msec = -1000000
	_lod_timer = 0.0
	_lod_cam_pos = Vector3.ZERO
	_lod_square = Vector3(0.0, 0.0, -1.0)
	_lod_quality_seen = ""
	_forced_lod_seen = ItemCards.forced_lod_tier
	_lod_count_tier = 0
	_lod_active_count = -1
	_lat_slots = 0
	_has_applied = false
	if truth_ready_strict:
		load_done_msec = 0
		_load_seen = false
	_clock = GameClock.new()
	_clock.ease = 0.5
	_drawn = -1.0
	_surface_tick = -1.0
	_records = null
	_v2_split = false
	_truth_due = false
	_v2_drop_wait.clear()
	if _v2 != null:
		if not BeltV2.log_periodic:
			_v2.log_summary_once()
		_v2 = BeltV2.new()  # (a new surface or connection: a new engine)
		_v2.meta_sink = Callable(self, "_v2_push_meta")
		_clock.stall_lead = true
		if _v2_draw != null:
			_v2_draw.clear()
		_v2_draw_gen = -1
	_record_pages = 0
	_clock_base = -1.0
	if _lock_on:
		# (a lockstep replay, tools/belt_truth.py --session shared: the recording again in this client; the view lead's
		# state is a new client's, whatever the camera did before the welcome)
		_lead_pos = Vector2.ZERO
		_lead_usec = 0
		_lead_vel = Vector2.ZERO
	if lanes != null and is_instance_valid(lanes) and lanes.has_method("set_near_3d_exhausted"):
		lanes.set_near_3d_exhausted(false)


## (drop_show_now) Zenith's Z with `item_id` held, over (x, y) (tiles; player_input.gd): shown at once where it lands
## on a belt, ahead of the drawn clock, until the simulated item takes over (the bridge's put, drop_put). Only for a
## bridge that tells such puts (the hello's `ho`); nothing when no lane drawn is under it.
## (--zdrop-anim) `flight` > 0: the drop's flight (FlyingItems.fly_drop on `drop_flyer`): nothing is shown on the belt
## ahead, the flight lands where the lane is and when the game's item is drawn (_drop_flights_heard).
func predict_drop(item_id: int, x: float, y: float, flight := -1) -> void:
	if not drop_show_now or item_id <= 0 or not InserterArms.wants_handoff() or _drawn < 0.0:
		return
	if _v2 != null and BeltV2.ie_mode != "off":
		# (M2 5.5) a point over a lane on v2: the flight lands there; nothing is put into either engine, the item comes on
		# when the game's put is heard (_v2_drops_heard)
		var dp: Array = _v2.drop_point(x * 256.0, y * 256.0)
		if not dp.is_empty() and BeltV2.drop_now and flight > 0 and drop_flyer != null and is_instance_valid(drop_flyer):
			# (--belt-v2-drop-now) a stand-in into v2 on the tick v2 draws as the flight lands, so it is on the belt there
			# and then; the bridge's put names it the game's item (the adapter's route_ie)
			var d2 := v2_drawn_now()
			if d2 >= 0.0 and _clock.rate > 0.0:
				var left := SECONDS_FLY_DEFAULT
				var f2: Array = drop_flyer.flight(flight)
				if not f2.is_empty():
					left = maxf(0.0, float(int(f2[5]) - Time.get_ticks_msec()) / 1000.0)
				var at_tick := ceili(d2 + left * _clock.rate)
				if _v2.drop_standin(item_id, int(dp[0]), float(dp[1]), at_tick) != 0:
					drop_flyer.land(flight, -1, Vector3(float(dp[2]), _state.height, float(dp[3])))
					return
		if not dp.is_empty():
			if flight > 0 and drop_flyer != null and is_instance_valid(drop_flyer):
				var now_dp := Time.get_ticks_msec()
				if _v2_drop_wait.size() > 32:
					var live_w: Array = []
					for w: Array in _v2_drop_wait:
						if now_dp - int(w[2]) <= DROP_SHOW_MSEC:
							live_w.append(w)
					_v2_drop_wait = live_w
				var where := Vector3(float(dp[2]), _state.height, float(dp[3]))
				_v2_drop_wait.append([flight, item_id, now_dp, where, int(dp[0])])
				drop_flyer.land(flight, -1, where)
			return
	var zp := {"t": "zp", "i": item_id, "x": roundi(x * 256.0), "y": roundi(y * 256.0)}
	if flight > 0:
		zp["f"] = flight
		if zdrop_land and _clock.rate > 0.0:
			# (--zdrop-wait=land) The flight's end in drawn ticks and the game's tick now, for its stand-in.
			var left := SECONDS_FLY_DEFAULT
			if drop_flyer != null and is_instance_valid(drop_flyer):
				var f: Array = drop_flyer.flight(flight)
				if not f.is_empty():
					left = maxf(0.0, float(int(f[5]) - Time.get_ticks_msec()) / 1000.0)
			zp["fe"] = _drawn + left * _clock.rate
			# (2 ticks short: a stand-in put after the game's item would be taken off late, both drawn meanwhile.)
			zp["pt"] = floori(_clock.tick) - 2 if _clock.tick >= 0.0 else -1
	_inbox.append(zp)


## (M2 5.5) The Z drops the bridge has put on lanes on v2 (the adapter's route_ie): each hands over the flight of its item
## still waiting (the oldest), which lands where the game put it at the drawn clock's moment of that tick.
func _v2_drops_heard() -> void:
	var puts: Array = _v2.take_drop_puts()
	var now := Time.get_ticks_msec()
	var kept: Array = []
	for w: Array in _v2_drop_wait:
		if now - int(w[2]) <= DROP_SHOW_MSEC:
			kept.append(w)
	_v2_drop_wait = kept
	var lands: Array = []
	for p: Array in puts:
		for i in _v2_drop_wait.size():
			var w: Array = _v2_drop_wait[i]
			if int(w[1]) == int(p[1]):
				var q: Vector2 = _v2.lane_point(int(p[2]), float(p[3]))
				lands.append([int(w[0]), int(p[0]), Vector3(q.x, _state.height, q.y)])
				_v2_drop_wait.remove_at(i)
				break
	if not lands.is_empty():
		var d2 := v2_drawn_now()
		_drop_flights_heard([], lands, d2 if d2 >= 0.0 else _drawn)


## (--zdrop-anim) The FlyingItems the Z drops' flights are on (player_input.gd sets it).
var drop_flyer: Object = null

## (--zdrop-anim) How long a Z drop made now should fly to land as the game's item is drawn: the drawn clock's
## lag behind the game plus DROP_FLY_TICKS for the drop to reach the game; FlyingItems' own time before the first update.
const DROP_FLY_TICKS := 3.0
## (--belt-v2-drop-now) `at` (tiles) over a lane on v2: sized to v2's drawn tick (its follow clock runs further behind),
## so the flight lands as v2 draws the item there.
func drop_flight_seconds(at := Vector2.INF) -> float:
	if _drawn < 0.0 or _clock.tick < 0.0 or _clock.rate <= 0.0:
		return 0.0
	var drawn := _drawn
	if _v2 != null and BeltV2.drop_now and at.is_finite() and not _v2.drop_point(at.x * 256.0, at.y * 256.0).is_empty():
		var d2 := v2_drawn_now()
		if d2 >= 0.0:
			drawn = d2
	return clampf((_clock.tick - drawn + DROP_FLY_TICKS) / _clock.rate, 0.0, DROP_FLY_MAX_SEC if zdrop_land else 2.0)
const SECONDS_FLY_DEFAULT := 0.42  # (FlyingItems.SECONDS)


## (--zdrop-anim) A job's flying drops: each lands on its lane spot (`flights`), and, once the bridge's put is heard
## (`lands`: tick, where), at the moment the drawn clock reaches that tick, where the game put it: the game's item
## comes on there then, so the flight hands over with no step.
func _drop_flights_heard(flights: Array, lands: Array, base_drawn := -1.0) -> void:
	if drop_flyer == null or not is_instance_valid(drop_flyer):
		return
	for f: Array in flights:
		drop_flyer.land(int(f[0]), -1, f[1])
	var now := Time.get_ticks_msec()
	var ref_drawn := base_drawn if base_drawn >= 0.0 else _drawn
	for l: Array in lands:
		var ms := now
		if ref_drawn >= 0.0 and _clock.rate > 0.0:
			ms = now + int(maxf(0.0, float(l[1]) - ref_drawn) / _clock.rate * 1000.0)
		if zdrop_land:
			# (--zdrop-wait=land) A put after the flight's end: the flight lands on its stand-in, as planned.
			var f: Array = drop_flyer.flight(int(l[0]))
			if f.is_empty() or ms > int(f[5]):
				continue
		drop_flyer.land(int(l[0]), ms, l[2])


## The drops shown ahead (tests): [item id, where, handoff tick or -1, msec made, ...].
func drops_shown() -> Array:
	return _drops


## (drop_show_now / --belt-drop-glide) A job's drops placed and the bridge's puts with no inserter: each put matches
## its drop (by drop_id, fallback oldest unmatched of its item), sets the handoff tick (put + capped catch-up when
## gliding, else put), confirmed lane track, and uid (for ItemCards.turn_for orientation). Also purges any drop
## cards whose simulated items were already picked up, stopped, or loaded on the lattice (`cancels`).
func _drops_heard(placed: Array, puts: Array, cancels := PackedInt64Array()) -> void:
	var now := Time.get_ticks_msec()
	for d: Array in placed:
		_drops.append([int(d[0]), d[1], -1, now, float(d[2]), d[3], -1, int(d[4])])
	for p: Array in puts:
		var pid := int(p[6])
		var matched: Array = []
		if pid >= 0:
			for d: Array in _drops:
				if int(d[7]) == pid and int(d[2]) < 0:
					matched = d
					break
		if matched.is_empty():
			for d: Array in _drops:
				if int(d[0]) == int(p[0]) and int(d[2]) < 0:
					matched = d
					break
		if not matched.is_empty():
			matched[2] = int(p[3])
			matched[5] = p[5]
			matched[6] = int(p[4])
			if drop_glide and (matched[5] as PackedFloat32Array).size() > 4:
				matched[1] = Job._drop_eval(matched[5], maxf(0.0, _drawn - float(matched[4])))
			else:
				matched[1] = p[2]
	if not cancels.is_empty():
		var cset := {}
		for cu in cancels:
			cset[int(cu)] = true
		var kept: Array = []
		for d: Array in _drops:
			if cset.has(int(d[6])):
				continue
			kept.append(d)
		_drops = kept
	_drops_due(true)


## Drops whose handoff the drawn clock has reached, or the bridge never told, go; active drops glide along their lane
## track at DROP_GLIDE_ALPHA * speed and draw with ItemCards.turn_for(uid) orientation.
func _drops_due(changed := false) -> void:
	var now := Time.get_ticks_msec()
	var keep: Array = []
	var moving := false
	for d: Array in _drops:
		var handoff := int(d[2])
		if handoff >= 0 and _drawn >= float(handoff) or now - int(d[3]) > (DROP_SHOW_MSEC * 4 if handoff >= 0 else DROP_SHOW_MSEC):
			changed = true
		else:
			if drop_glide and (d[5] as PackedFloat32Array).size() > 4:
				var dt := maxf(0.0, _drawn - float(d[4]))
				var pos := Job._drop_eval(d[5], dt)
				if not pos.is_equal_approx(d[1]):
					d[1] = pos
					moving = true
			keep.append(d)
	_drops = keep
	if not changed and not moving:
		return
	var groups := {}
	var yaws := {}
	for d: Array in _drops:
		var id := int(d[0])
		if not groups.has(id):
			groups[id] = []
			yaws[id] = []
		(groups[id] as Array).append(d[1])
		var duid := int(d[6])
		(yaws[id] as Array).append(ItemCards.turn_for(duid) if duid >= 0 else 0.0)
	_drop_cards.draw(groups, yaws)


## The game tick the items are actually presented at (v2's presented_tick when v2 is presenting, else v1's
## drawn clock), -1 before the first update; inserter_arms.gd and quality_marks.gd align to this timeline.
func drawn_tick() -> float:
	if _v2 != null and _v2.v2_count() > 0:
		var d2 := v2_drawn_now()
		if d2 >= 0.0:
			return d2
	return _drawn


## Where items ride on the belts drawn (their base above the ground: the belt model's top), for an
## inserter's grip to close on them there (inserter_arms.gd --inserter-grip).
func item_height() -> float:
	return _state.height


func count() -> int:
	if _v2 != null and _v2_draw != null and _v2_draw.has_method("item_count"):
		return _count + int(_v2_draw.call("item_count"))
	return _count


## The square round which the items drawn now are simulated (bs fx, fy, fr): centre x, y and half
## side in tiles, or z < 0 before it is known. belt_lanes.gd draws lane icons outside it.
func covered() -> Vector3:
	return _square


var _fs_fig_msec := -1000000
var _fs_prev := {}
## (--belt-fullsim) The simulation is told the draw window (BeltSimNative.set_draw_window: lines outside it emit no
## item changes) between jobs, when it changes, and r -1 once full-view goes off. --belt-fullsim-window=off: never
## told (every line emits as before; the draw still cuts at the window).
static var fullsim_window_call := Switches.value("--belt-fullsim-window", "on") != "off"
## The window last told the simulation (x, y, half side; z -2: never told, so off stays byte-identical).
var _fs_sim_win := Vector3(0.0, 0.0, -2.0)


## (--belt-fullsim) Tells the simulation the draw window `fsw` (z < 0: off) if it changed since it was last told;
## from the main thread between jobs. A simulation without set_draw_window (GDScript) is left as it is.
func _fullsim_tell_window(fsw: Vector3) -> void:
	if not fullsim_window_call or _state.sim == null or not _state.sim.has_method("set_draw_window"):
		return
	var want := fsw if fsw.z >= 0.0 else Vector3(0.0, 0.0, -1.0)
	if want == _fs_sim_win or (want.z < 0.0 and _fs_sim_win.z < 0.0):
		return
	_fs_sim_win = want
	_state.sim.set_draw_window(want.x, want.y, want.z)


## (--belt-fullsim, W4) The job's simulation cost a tick and its lanes + items to the lanes' cap governor,
## with the telemetry line's figures once a second (asks per second by kind, the simulation's lines asleep).
func _fullsim_heard(job: Job) -> void:
	if lanes == null or not is_instance_valid(lanes) or not lanes.has_method("fullsim_heard") or int(lanes.sim_radius()) <= 0:
		return
	var sim_ms := (job.sim_usec / 1000.0 / float(job.ticks)) if job.ticks > 0 else -1.0
	var figs := {}
	var now := Time.get_ticks_msec()
	if now - _fs_fig_msec >= 1000:
		var secs := clampf((now - _fs_fig_msec) / 1000.0, 0.001, 1.0e6) if _fs_fig_msec > -1000000 else 1.0
		_fs_fig_msec = now
		var st: Dictionary = _state.sim.stats() if _state.sim.has_method("stats") else {}
		var lines_n := int(st.get("lines", 0))
		figs = {"loaded": _square.z, "lanes": job.lanes_n, "items": job.count, "lines": lines_n,
			"asleep": float(st.get("asleep", 0)) / float(maxi(lines_n, 1)), "sim_ms": maxf(sim_ms, 0.0),
			"job_ms": job.usec / 1000.0}
		# (us_relink counts on: relinking's ms a second.)
		var rl := int(stats.get("sim_relink_usec", 0))
		figs["relink_ms"] = float(rl - int(_fs_prev.get("relink", rl))) / 1000.0 / secs
		_fs_prev["relink"] = rl
		for k: String in ["asked", "ask_view", "ask_lat", "ask_out", "ask_unknown", "ask_held"]:
			var v := int(stats.get(k, 0))
			figs["asks" if k == "asked" else k] = roundi(float(v - int(_fs_prev.get(k, v))) / secs)
			_fs_prev[k] = v
		# (W5a) The simulation's corrections inside / outside the window and its gated changes, this second.
		if _state.sim.has_method("correction_stats"):
			var cs: Dictionary = _state.sim.correction_stats(true)
			var ci: Dictionary = cs.get("in", {})
			var co: Dictionary = cs.get("out", {})
			figs["corr"] = {"in_moved": int(ci.get("moved", 0)), "in_mean": float(ci.get("mean_tiles", 0.0)),
				"in_most": float(ci.get("most_tiles", 0.0)), "out_moved": int(co.get("moved", 0)),
				"out_mean": float(co.get("mean_tiles", 0.0)), "out_most": float(co.get("most_tiles", 0.0)),
				"gated": int(cs.get("gated", 0)), "reemitted": int(cs.get("reemitted", 0)),
				"lines_out": int(cs.get("lines_out", 0)), "items_out": int(cs.get("items_out", 0))}
	lanes.fullsim_heard(sim_ms, job.lanes_n + job.count, now, figs)


## (--belt-fullsim) Records are planned this far past the draw window (the shader cuts items at its edge).
const FS_WINDOW_MARGIN := 2.0
## (--belt-fullsim) The lattice's lanes never further than this from the window's centre: its mask (MASK
## cells at CELLS a tile, 512 tiles) wraps, and the planned ground is grown by up to VIEW_KEEP, lanes reach 2.
const FS_LAT_HALF_MAX := BeltLattice.MASK_TILE / 2.0 - VIEW_KEEP - 6.0


## (--belt-fullsim) The draw window: the bridge's square's centre (bs fx, fy; the lanes' focus before it says)
## and the lanes' draw window as half side, tiles; z < 0 while full-view is off.
func fullsim_window() -> Vector3:
	if lanes == null or not is_instance_valid(lanes) or not lanes.has_method("sim_radius") or int(lanes.sim_radius()) <= 0:
		return Vector3(0.0, 0.0, -1.0)
	var w := float(lanes.draw_window())
	if _square.z >= 0.0:
		return Vector3(_square.x, _square.y, w)
	var f: Vector2 = lanes.focus
	return Vector3(f.x, f.y, w)


## The square handed to the far icons for `square` (bs fx, fy, fr): with full-view, cut to the draw window
## (lanes past it are simulated but drawn as icons); else as it is.
func handover_square(square: Vector3) -> Vector3:
	var fsw := fullsim_window()
	if fsw.z < 0.0 or square.z < 0.0:
		return square
	return Vector3(square.x, square.y, minf(square.z, fsw.z))


func handle(msg: Dictionary) -> void:
	if msg.get("t") == "hsw":
		if not effective_verify_hand():
			return
		if _capture != null:
			_capture_line(msg)
		if _v2 != null:
			var v2_ins := _collect_hsw_inserters([msg], _hsw_v2_ins_sent, true)
			var v2_del := _hsw_v2_del
			_hsw_v2_del = PackedInt64Array()
			_v2.route_hsw(msg, v2_ins, v2_del)
			if _v2.v1_count() <= 0:
				return
		_inbox.append(msg)
		return
	if msg.get("t") == "ie":
		# (--inserter-handoff: the hands' picks and puts, for the simulation; captured with the updates.)
		if _capture != null:
			_capture_line(msg)
		_inbox.append(msg)
		if _v2 != null and _v2.route_ie(msg) > 0:
			_v2_drops_heard()
		return
	if msg.get("t") != "bs":
		# `bi`, from a bridge older than `bs` (main's 0.1.4 mod, which doesn't know our hello's `bs`):
		# not drawn. Said once a connection (main.gd tells the player), else the belts stand empty in silence.
		if msg.get("t") == "bi" and not old_bridge_seen:
			old_bridge_seen = true
			var br_old := _instance_bridge_node()
			if br_old != null and "peer_hand_supported" in br_old:
				br_old.set("peer_hand_supported", false)
			push_warning("belt-items: the bridge sends `bi` (a mod older than `bs`): no items on belts are drawn near; update the mod")
			old_bridge.emit()
		return
	if _capture != null:
		_capture_line(msg)
	without_lone_holds(msg)
	_clock.heard(float(msg.get("k", 0)), float(msg.get("p", 0)))
	# What the update cost the server a tick (`w` over `p`): Moving belt items' Automatic keeps it
	# within its share (belt_lanes.gd).
	if msg.has("w") and int(msg.get("part", 1)) == 1:
		# (The flag can drop for an update and come back: the last `ld` to no-`ld` edge counts.)
		if int(msg.get("ld", 0)) == 1:
			_load_seen = true
			load_done_msec = 0
		elif _load_seen and load_done_msec == 0:
			load_done_msec = Time.get_ticks_msec()
		if lanes != null:
			lanes.call("heard_work", float(msg["w"]) / maxf(1.0, float(msg.get("p", 1))), int(msg.get("ld", 0)) == 1)
	var parts := int(msg.get("parts", 1))
	if parts <= 1:
		_flush_parts()
		if _v2 == null:
			_inbox.append(msg)
		else:
			_inbox_bs([msg])
		return
	var k := int(msg.get("k", 0))
	if k != _parts_tick:
		_flush_parts()
		_parts_tick = k
	_parts.append(msg)
	if _parts.size() >= parts:
		_flush_parts()


## A `bs`'s held splitter inputs (`sh`, [lane, tick, ...]) are read on the update's own tick. The bridges 0.3.0 and 0.3.1
## left the ticks out when they told an update in near and far parts, so a lane's number stood where a tick should: the
## belts' clock ran to it, millions of ticks ahead, and every belt stood. Such a list is taken out of the message.
const HOLD_NEAR := 600
static var _lone_holds_said := false


static func without_lone_holds(msg: Dictionary) -> void:
	var held: Variant = msg.get("sh")
	if held == null or held.size() == 0:
		return
	if held.size() % 2 == 0 and absi(int(held[1]) - int(msg.get("k", 0))) <= HOLD_NEAR:
		return
	msg.erase("sh")
	if not _lone_holds_said:
		_lone_holds_said = true
		print("belt-items: the bridge mod tells the splitters' waiting inputs without their ticks (0.3.0 and 0.3.1 do): passed over")


## (removed_now) A belt Zenith takes away (`mnd` with g 1, `del`; x, y its place in 1/256 tile): its lanes and
## their items leave in the next job.
func belt_removed(unit: int, x: int, y: int) -> void:
	if removed_now and unit > 0:
		_removed[unit] = Vector2i(floori(x / 256.0), floori(y / 256.0))


## (G4a, --belt-verify-hand) An inserter removed (`del`): forget cached geometry and drop from sim in next job.
func inserter_removed(unit: int) -> void:
	if unit > 0 and _hsw_ins_sent.has(unit):
		_hsw_ins_sent.erase(unit)
		_hsw_del.append(unit)
	if unit > 0 and _hsw_v2_ins_sent.has(unit):
		_hsw_v2_ins_sent.erase(unit)
		_hsw_v2_del.append(unit)
	if _v2 != null and unit > 0:
		_v2.drop_inserter(unit)


func _hsw_ins_tuple(unit: int) -> Array:
	if world == null or unit <= 0:
		return []
	var rec: Variant = world.entities.get(unit)
	if rec == null:
		return []
	var proto: Variant = world.protos.entity(int(rec.proto_id)) if world.protos != null else null
	var pname := str(proto.name) if proto != null else ""
	var ep_v: Variant = eprops.get(int(rec.proto_id))
	var x: Dictionary = (ep_v as Dictionary).get("x", {}) if ep_v is Dictionary else {}
	var ip_v: Variant = x.get("ip")
	var id_v: Variant = x.get("id")
	var ip_vec := Vector2(float(ip_v[0]), float(ip_v[1])) if (ip_v is Array and ip_v.size() >= 2) else (Vector2(0.0, -2.0) if pname == "long-handed-inserter" else Vector2(0.0, -1.0))
	var id_vec := Vector2(float(id_v[0]), float(id_v[1])) if (id_v is Array and id_v.size() >= 2) else (Vector2(0.0, 2.2) if pname == "long-handed-inserter" else Vector2(0.0, 1.2))
	var yaw := -Wire.direction_yaw(int(rec.dir))
	var ip_r := ip_vec.rotated(yaw)
	var id_r := id_vec.rotated(yaw)
	var fx: int = int(rec.fixed.x)
	var fy: int = int(rec.fixed.y)
	var px := fx + roundi(ip_r.x * 256.0)
	var py := fy + roundi(ip_r.y * 256.0)
	var dx := fx + roundi(id_r.x * 256.0)
	var dy := fy + roundi(id_r.y * 256.0)
	var mbs_default := 4 if pname == "stack-inserter" else 1
	var bs := maxi(1, int(x.get("mbs", mbs_default)))
	return [unit, px, py, dx, dy, bs]


func _prune_hsw_sent(sent_cache: Dictionary, v2_mode: bool) -> void:
	if sent_cache.size() <= HSW_SENT_CAP:
		return
	var stale: Array = []
	if world != null:
		for u_v: Variant in sent_cache:
			if not world.entities.has(int(u_v)):
				stale.append(u_v)
	for u_v: Variant in stale:
		var u := int(u_v)
		sent_cache.erase(u_v)
		if v2_mode:
			_hsw_v2_del.append(u)
			if _v2 != null:
				_v2.drop_inserter(u)
		else:
			_hsw_del.append(u)
	if sent_cache.size() > HSW_SENT_CAP:
		var drop_n := sent_cache.size() - HSW_SENT_CAP
		var oldest: Array = []
		for u_v: Variant in sent_cache:
			oldest.append(u_v)
			if oldest.size() >= drop_n:
				break
		for u_v: Variant in oldest:
			sent_cache.erase(u_v)


func _collect_hsw_inserters(msgs: Array, sent_cache: Dictionary, v2_mode := false) -> Array:
	var out: Array = []
	if not effective_verify_hand() or world == null:
		return out
	for msg: Dictionary in msgs:
		if msg.get("t") != "hsw":
			continue
		var list: Variant = msg.get("l")
		if not (list is Array or list is PackedInt64Array):
			continue
		var deltas := int(msg.get("z", 0)) == 1
		var unit := 0
		var idx := 0
		var sz := int(list.size())
		while idx + 10 < sz:
			unit = (unit + int(list[idx + 1])) if deltas else int(list[idx + 1])
			idx += 11
			if unit <= 0:
				continue
			var tup := _hsw_ins_tuple(unit)
			if tup.is_empty():
				continue
			var sig := PackedInt64Array([int(tup[1]), int(tup[2]), int(tup[3]), int(tup[4]), int(tup[5])])
			var changed: bool = not sent_cache.has(unit) or sent_cache[unit] != sig
			if sent_cache.has(unit):
				sent_cache.erase(unit)
			sent_cache[unit] = sig
			if changed:
				out.append(tup)
	if sent_cache.size() > HSW_SENT_CAP:
		_prune_hsw_sent(sent_cache, v2_mode)
	return out


func _hsw_prepend(inbox_msgs: Array) -> Array:
	var out: Array = []
	var ins_tups := _collect_hsw_inserters(inbox_msgs, _hsw_ins_sent, false)
	if not _hsw_del.is_empty():
		for u: int in _hsw_del:
			out.append({"t": "_hsw_del", "u": u})
		_hsw_del.clear()
	for tup: Array in ins_tups:
		out.append({"t": "_hsw_ins", "u": int(tup[0]), "px": int(tup[1]), "py": int(tup[2]),
			"dx": int(tup[3]), "dy": int(tup[4]), "bs": int(tup[5])})
	return out


## (removed_now) A belt built (`add`) at x, y (1/256 tile): a belt removed on its tiles before the next job was
## replaced, its items kept. A splitter (centred on a tile's edge) covers both tiles either side.
func belt_built(x: int, y: int) -> void:
	if not removed_now:
		return
	for d: Vector2i in [Vector2i(-125, -125), Vector2i(125, -125), Vector2i(-125, 125), Vector2i(125, 125)]:
		_built_tiles[Vector2i(floori((x + d.x) / 256.0), floori((y + d.y) / 256.0))] = true


func _flush_parts() -> void:
	if not _parts.is_empty():
		if _v2 == null:
			_inbox.append_array(_parts)
		else:
			_inbox_bs(_parts)
		_parts = []
	_parts_tick = -1


## (--belt-v2-cross-kept) The newest tick whose picture is out or asked for: the engine takes no crossing back from it.
func _v2_tell_drawn() -> void:
	if (BeltV2.cross_kept or BeltV2.cross_date) and _v2.eng.has_method("set_drawn_tick"):
		_v2.eng.call("set_drawn_tick", ceili(maxf(v2_drawn_now(), v2_drawn_tick())))


## (--belt-engine=v2) An update's parts through v2's router first: v1 gets them without the lanes on v2.
func _inbox_bs(msgs: Array) -> void:
	_sync_v2_spoil_protos()
	var tr := Time.get_ticks_usec()
	_v2_tell_drawn()
	# (--belt-v2-hold-busy: a lockstep replay routes at once, as recorded)
	_inbox.append_array(_v2.route_now(msgs) if _lock_on else _v2.route(msgs))
	_prof("v2_route", tr)
	_v2_asks()


## (--belt-engine=v2) Held updates routed once the engine's worker is free (--belt-v2-hold-busy), once a frame.
## (round 13) v2's main-thread time a frame (its routes, pump, attach and drawing): a frame where it alone is over 33 ms
## is logged (`[belt-v2] main thread`, at most 20 lines; joining the bus is meant to have none) and counted.
const V2_TOP := ["v2_route", "v2_pump", "v2_frame", "v2_process", "v2_kick"]  # (not nested in each other)
var _v2_acc_us := 0
var _v2_acc := {}
var _v2_over := 0
var _v2_worst_us := 0


func _v2_frame_meter() -> void:
	if _v2_acc_us > 33000:
		_v2_over += 1
		if _v2_over <= 20:
			var parts := []
			for k: String in _v2_acc:
				parts.append("%s %.1f" % [k, float(int(_v2_acc[k])) / 1000.0])
			print("[belt-v2] main thread %.1f ms in one frame (%s); %d such frames so far" % [
				float(_v2_acc_us) / 1000.0, ", ".join(parts), _v2_over])
	_v2_worst_us = maxi(_v2_worst_us, _v2_acc_us)
	_v2_acc_us = 0
	_v2_acc.clear()


## (round 15, --belt-v2-frame-thread) v2's frame begun this frame (frame_begin), finished by _v2_frame_end.
var _v2_split := false
var _v2_split_tick := 0.0
var _truth_due := false
var _truth_belt_us := 0


## At RenderingServer.frame_pre_draw (the main thread, after every node's _process): v2's native frame waited for and
## uploaded, then the truth log's line for the frame (its belt time: this script's _process and this, not the rest).
## The drawing's per-step main-thread times of this frame into the spike line (bi_v2d_<step>, probe on only).
func _v2_draw_parts() -> void:
	if not Probing.on or world == null or not ("prof" in world):
		return
	var p: Dictionary = _v2_draw.call("take_parts")
	for k: String in p:
		world.prof["bi_v2d_" + k] = int(world.prof.get("bi_v2d_" + k, 0)) + int(p[k])


## The adapter's process() per-step main-thread times into the spike line (bi_v2p_<step>, probe on only).
func _v2_proc_parts() -> void:
	if not Probing.on or world == null or not ("prof" in world):
		return
	var p: Dictionary = _v2.take_parts()
	for k: String in p:
		world.prof["bi_v2p_" + k] = int(world.prof.get("bi_v2p_" + k, 0)) + int(p[k])


## Sample after upload. A late pool frame can finish in frame_begin while the next
## frame is still pending at frame_end, so frame_end's boolean alone is insufficient.
func _sync_belt_surface() -> void:
	var tick := _drawn
	if _v2_draw != null and bool(_v2_draw.call("available")) and (_v2 == null or _v2.v2_count() > 0):
		var pt := float(_v2_draw.call("get_presented_tick")) if _v2_draw.has_method("get_presented_tick") else float(_v2_draw.get("presented_tick"))
		if pt >= 0.0:
			tick = pt
		elif _v2 != null and _count <= 0:
			BeltBlur.set_belt_tick_step(0.0)
			return
	if tick < 0.0:
		return
	var step := tick - _surface_tick
	BeltBlur.set_belt_tick_step(step if _surface_tick >= 0.0 and step >= 0.0 and step <= 600.0 else 0.0)
	_surface_tick = tick


func _v2_frame_end() -> void:
	if not _v2_split:
		return
	_v2_split = false
	if _v2_draw == null:
		_truth_due = false
		return
	var te := Time.get_ticks_usec()
	var ok := bool(_v2_draw.call("frame_end"))
	_sync_belt_surface()
	var pt := v2_drawn_now()
	if _clock_base >= 0.0:
		var ctick := pt if pt >= 0.0 else drawn_tick()
		if ctick >= 0.0:
			RenderingServer.global_shader_parameter_set(&"f3d_belt_clock", ctick - _clock_base)
	_v2_sync_handover(pt if pt >= 0.0 else _v2_split_tick)
	_prof("v2_frame_end", te)
	_v2_draw_parts()
	if ok:
		_v2_frame_done(pt if pt >= 0.0 else _v2_split_tick)
	if _truth_due:
		_truth_due = false
		_truth.process_start_usec = Time.get_ticks_usec() - _truth_belt_us - (Time.get_ticks_usec() - te)
		BeltTruthLog.live_tick = _clock.tick  # (v2-own-actions) the frame's "g"
		var log_t := pt if pt >= 0.0 else drawn_tick()
		_truth.frame(log_t, log_t - _clock_base, _sent_view_rect, _last_aabb, _cards, _lat_cards)


func _v2_pump() -> void:
	var tr := Time.get_ticks_usec()
	_v2_tell_drawn()
	var out: Array = _v2.pump()
	if not out.is_empty():
		_inbox.append_array(out)
		_v2_asks()
	_prof("v2_pump", tr)


func _v2_asks() -> void:
	var bridge := get_node_or_null("/root/Bridge")
	if _v2.has_method("take_bre_packets"):
		var pkts: Array = _v2.take_bre_packets(512)
		for pkt_v in pkts:
			if not (pkt_v is Dictionary):
				continue
			var pkt: Dictionary = pkt_v
			var l_arr: Array = pkt.get("l", [])
			stats["asked"] += l_arr.size()
			if bridge != null and not l_arr.is_empty():
				bridge.send(pkt)
	else:
		var asks: PackedInt64Array = _v2.take_asks()
		if not asks.is_empty():
			stats["asked"] += asks.size()
			for i in range(0, asks.size(), 512):
				if bridge != null:
					bridge.send({"t": "bre", "l": Array(asks.slice(i, i + 512))})
	if _v2.has_method("take_gre_asks"):
		var gres: PackedInt64Array = _v2.take_gre_asks()
		if not gres.is_empty() and bridge != null:
			for i in range(0, gres.size(), BeltGroups.GRE_MAX):
				bridge.send({"t": "gre", "l": Array(gres.slice(i, i + BeltGroups.GRE_MAX))})


## (M2 5.5) F's `pku`: the takes off lanes on v2 (main.gd), by unique id on the game's tick.
func v2_pku(msg: Dictionary) -> int:
	return _v2.route_pku(msg, v2_drawn_now()) if _v2 != null else 0


## (v2-own-actions) The tick v2's drawing actually presented/uploaded (belt_lines_draw.gd presented_tick),
## -1 before the first upload.
func v2_drawn_now() -> float:
	if _v2 == null or _v2_draw == null or not bool(_v2_draw.call("available")):
		return -1.0
	var d := float(_v2_draw.call("get_presented_tick")) if _v2_draw.has_method("get_presented_tick") else float(_v2_draw.get("presented_tick"))
	return d if d >= 0.0 else -1.0


## (--belt-v2-edge-flow) The bridge's `ef` (runs of the lanes leading out of the square) to belt v2's lanes.
func v2_ef(msg: Dictionary) -> int:
	if _v2 == null:
		return 0
	if BeltV2.edge_log:
		_v2.edge_drawn = v2_drawn_tick()
	return _v2.route_ef(msg)


## (--belt-engine=v2) Belt v2's drawing node (belt_lines_draw.gd) made once; the truth log reads it (v2_draw).
func _v2_make_draw() -> void:
	if _v2_draw != null:
		return
	_v2_draw = BeltLinesDraw.new()
	if not _v2_draw.call("available"):
		push_warning("belt-v2: BeltLinesDrawNative missing: the lines on v2 are not drawn")
	_v2_draw.set("protos", protos)
	_v2_draw.set("async_skip", BeltV2.async_on)  # (--belt-v2-async: the engine's worker captures for it)
	_v2_draw.set("lockfree_status", BeltV2.lockfree_status)
	var bridge := get_node_or_null("/root/Bridge") if is_inside_tree() else null
	if bridge != null and bridge.has_method("belt_playback_source"):
		_v2_draw.call("play_live", bridge.call("belt_playback_source"))  # (--belt-playback=live)
	add_child(_v2_draw)
	var v2_nat: Variant = _v2_draw.get("native")
	if v2_nat != null and v2_nat is Object and (v2_nat as Object).has_method("set_gpu_mv_uid"):
		(v2_nat as Object).call("set_gpu_mv_uid", v2_gpu_mv_uid)
	if not RenderingServer.frame_pre_draw.is_connected(_v2_frame_end):
		RenderingServer.frame_pre_draw.connect(_v2_frame_end)  # (round 15, --belt-v2-frame-thread)
	if _truth != null:
		_truth.v2_draw = _v2_draw
		_truth.v2_adapter = _v2


## (--belt-engine=v2) Once a frame, after the engine is stepped: the drawing attached again when the engine was made
## again (its line ids change), its pieces as v1's drawing has the lanes (moved to the pack's lane offset,
## belt_lane_inset.gd), then the items of the lines in the bridge's square placed at the drawn tick.
var _v2_attach_held_frames := 0


## (--belt-v2-attach-idle) the engine's worker isn't ready for the attach: running (`busy`), or with --belt-v2-attach-strict
## also holding staged jobs or a schedule (`idle`), for at most BeltV2.attach_hold_max frames in a row.
func _v2_attach_held() -> bool:
	var held := bool(_v2.eng.call("busy"))
	if not held and BeltV2.attach_strict and _v2.eng.has_method("idle"):
		held = not bool(_v2.eng.call("idle"))
	if held:
		_v2_attach_held_frames += 1
		if BeltV2.attach_strict and _v2_attach_held_frames > BeltV2.attach_hold_max:
			held = false
	if not held:
		_v2_attach_held_frames = 0
	return held


func _v2_handover_square(drawn_t: float) -> Vector3:
	if _v2 == null:
		return Vector3(0.0, 0.0, -1.0)
	var ct := int(_v2_draw.call("captured_tick")) if _v2_draw != null and _v2_draw.has_method("captured_tick") else -1000000000
	return _v2.drawn_square(drawn_t, ct)


func _v2_truth_coverage(rects: Array[Rect2]) -> Dictionary:
	var sample: Dictionary = {}
	if is_instance_valid(lanes) and lanes.has_method("truth_coverage"):
		sample = lanes.call("truth_coverage", rects)
	if _v2 == null or _v2.v2_count() <= 0:
		_v2_last_presented_sq = Vector3(0.0, 0.0, -1.0)
		sample["loaded"] = [0.0, 0.0, -1.0]
		sample["presented"] = [0.0, 0.0, -1.0]
		return sample
	var loaded: Vector3 = _v2.square
	sample["loaded"] = [loaded.x, loaded.y, loaded.z]
	if is_instance_valid(_v2_draw):
		var shown: Vector3 = _v2_draw.call("get_presented_square") if _v2_draw.has_method("get_presented_square") else _v2_draw.get("presented_square")
		sample["presented"] = [shown.x, shown.y, shown.z]
	return sample


func _v2_display_square(drawn_t: float) -> Vector3:
	if _v2_draw != _v2_last_draw:
		_v2_last_draw = _v2_draw
		_v2_last_presented_sq = Vector3(0.0, 0.0, -1.0)
	if _v2 == null or _v2.v2_count() <= 0:
		_v2_last_presented_sq = Vector3(0.0, 0.0, -1.0)
		return Vector3(0.0, 0.0, -1.0)
	if _v2_draw != null and (_v2_draw.get("square_at_tick") as Callable).is_valid():
		var shown: Vector3 = _v2_draw.call("get_presented_square") if _v2_draw.has_method("get_presented_square") else _v2_draw.get("presented_square")
		if shown.z >= 0.0:
			_v2_last_presented_sq = shown
			return shown
		if v2_drawn_now() < 0.0:
			_v2_last_presented_sq = Vector3(0.0, 0.0, -1.0)
		if _v2_last_presented_sq.z >= 0.0:
			return _v2_last_presented_sq
		if _count > 0:
			return Vector3(0.0, 0.0, -1.0)
		return Vector3(_v2.square.x, _v2.square.y, 0.0) if _v2.square.z >= 0.0 else Vector3(0.0, 0.0, -1.0)
	if _v2_draw != null and bool(_v2_draw.call("available")) and v2_drawn_now() < 0.0:
		_v2_last_presented_sq = Vector3(0.0, 0.0, -1.0)
		return Vector3(_v2.square.x, _v2.square.y, 0.0) if (_count == 0 and _v2.square.z >= 0.0) else Vector3(0.0, 0.0, -1.0)
	var sq := _v2_handover_square(drawn_t)
	if sq.z >= 0.0:
		_v2_last_presented_sq = sq
		return sq
	if _v2_last_presented_sq.z >= 0.0:
		return _v2_last_presented_sq
	return Vector3(0.0, 0.0, -1.0)


func _v2_sync_handover(drawn_t: float) -> void:
	if not BeltV2.handover_sync or lanes == null or not is_instance_valid(lanes):
		return
	if _v2 == null or _v2.v2_count() <= 0:
		_v2_last_presented_sq = Vector3(0.0, 0.0, -1.0)
		return
	var base_sq := _v2_display_square(drawn_t)
	if base_sq.z < 0.0:
		return
	var unk: Array = _ho_last[2] if _ho_last.size() >= 3 else []
	# A moving draw square changes only the near boundary. Keep the job's mesh
	# holds. A missing icon on one tile must not hide its entire built chunk.
	var held: Dictionary = _ho_last[1] if _ho_last.size() >= 2 else {}
	var ho := [handover_square(base_sq), held, unk]
	if not skip_same or ho != _ho_last:
		_ho_last = ho
		lanes.hand_over(ho[0], held, unk)


func _v2_sync_seam_hold(loaded_sq: Vector3) -> void:
	if _v2_draw == null or not _v2_draw.has_method("set_seam_hold_state"):
		return
	if _v2_draw != _seam_last_draw:
		_seam_last_draw = _v2_draw
		_seam_last_outer = Vector3(0.0, 0.0, -1.0)
		_seam_last_held = {}
		_seam_last_chunk_n = -1
		_seam_last_vis_cnt = -1
		_seam_last_vis_sum = 0
		_seam_last_vis_xor = 0
		_seam_last_ready = PackedInt32Array()
		_seam_last_active = false
	if loaded_sq.z < 0.0 or lanes == null or not is_instance_valid(lanes) or not bool(_v2_draw.get("seam_hold")):
		if _seam_last_active:
			_v2_draw.call("clear_seam_hold_state")
			_seam_last_outer = Vector3(0.0, 0.0, -1.0)
			_seam_last_held = {}
			_seam_last_chunk_n = -1
			_seam_last_vis_cnt = -1
			_seam_last_vis_sum = 0
			_seam_last_vis_xor = 0
			_seam_last_ready = PackedInt32Array()
			_seam_last_active = false
		return
	var held_v: Variant = lanes.get("_held")
	var held: Dictionary = held_v as Dictionary if held_v is Dictionary else (_ho_last[1] if _ho_last.size() >= 2 else {})
	var ch_map_v: Variant = lanes.get("_chunks")
	var ch_map: Dictionary = ch_map_v as Dictionary if ch_map_v is Dictionary else {}
	var vis_cnt := 0
	var vis_sum := 0
	var vis_xor := 0
	for ck_v: Variant in ch_map:
		if not (ck_v is Vector2i):
			continue
		var ck_i: Vector2i = ck_v as Vector2i
		var ch_node_v: Variant = ch_map[ck_v]
		var is_vis := true
		if ch_node_v is Node3D and is_instance_valid(ch_node_v):
			is_vis = (ch_node_v as Node3D).visible
		if is_vis:
			vis_cnt += 1
		var h: int = (ck_i.x * 73856093) ^ (ck_i.y * 19349663) ^ (1367130551 if is_vis else 668265263)
		h = (h ^ (h >> 16)) * 73244475
		vis_sum += h
		vis_xor ^= h * 461845907
	if (_seam_last_active and loaded_sq == _seam_last_outer and held == _seam_last_held
			and ch_map.size() == _seam_last_chunk_n and vis_cnt == _seam_last_vis_cnt
			and vis_sum == _seam_last_vis_sum and vis_xor == _seam_last_vis_xor):
		return
	var built: Dictionary = lanes.built_chunks() if lanes.has_method("built_chunks") else {}
	var ready := PackedInt32Array()
	for ck_v: Variant in built:
		if not (ck_v is Vector2i):
			continue
		var ck: Vector2i = ck_v as Vector2i
		if held.has(ck):
			continue
		if ch_map.has(ck):
			var node_v: Variant = ch_map[ck]
			if node_v is Node3D and is_instance_valid(node_v) and not (node_v as Node3D).visible:
				continue
		ready.append(ck.x)
		ready.append(ck.y)
	var changed := (not _seam_last_active) or loaded_sq != _seam_last_outer or ready != _seam_last_ready
	_seam_last_outer = loaded_sq
	_seam_last_held = held.duplicate()
	_seam_last_chunk_n = ch_map.size()
	_seam_last_vis_cnt = vis_cnt
	_seam_last_vis_sum = vis_sum
	_seam_last_vis_xor = vis_xor
	_seam_last_ready = ready
	_seam_last_active = true
	if changed:
		_v2_draw.call("set_seam_hold_state", loaded_sq, ready)


func _v2_frame() -> void:
	if _v2_draw == null or not _v2_draw.call("available"):
		return
	if _lock_on and BeltV2.replay_sync:
		_v2.wait_worker()  # (a lockstep replay: the worker's update done before the frame, as every replay has it)
	var t := v2_drawn_tick()
	if t < 0.0:
		return
	var ta := Time.get_ticks_usec()
	if _v2.generation != _v2_draw_gen or not is_equal_approx(_state.lane_inset, _v2_draw_inset):
		_v2_draw_gen = _v2.generation
		_v2_draw_inset = _state.lane_inset
		_v2_draw.call("attach", _v2.eng)
		_prof("v2_att_attach", ta)
		_v2_draw.call("set_curve_blend", LaneInset.curve_blend())
		var tam := Time.get_ticks_usec()
		var meta := v2_pieces_meta(_v2, _state.lane_inset)
		_prof("v2_att_meta", tam)
		var tas := Time.get_ticks_usec()
		_v2_draw.call("set_pieces", meta)
		_prof("v2_att_pieces", tas)
		_prof("v2_attach", ta)
	if BeltV2.async_on and _v2.eng != null and _v2.eng.has_method("set_capture") and _v2_capture_eng != _v2.eng:
		if not (_v2.eng.has_method("busy") and bool(_v2.eng.call("busy"))):
			var tac := Time.get_ticks_usec()
			_v2.eng.call("set_capture", _v2_draw.get("native"))
			_v2.set("prof_draw", _v2_draw.get("native"))
			_v2_capture_eng = _v2.eng
			_prof("v2_att_capture", tac)
	if not is_equal_approx(_state.height, _v2_draw_height):
		_v2_draw_height = _state.height
		_v2_draw.call("set_height", _state.height)
	var vp_v2: Viewport = get_viewport() if is_inside_tree() else null
	var cam := vp_v2.get_camera_3d() if vp_v2 != null else null
	var use_char_v2 := _lod_use_char()
	var anchor_v2 := _char_anchor() if use_char_v2 else (cam.global_position if cam != null else Vector3.INF)
	var mv_v2 := _clock_base >= 0.0 and Settings.temporal_aa_active(vp_v2)
	if _v2_draw.has_method("set_env"):
		_v2_draw.call("set_env", mv_v2, anchor_v2, use_char_v2, _cards.casts_shadow, anchor_v2, shadows_within)
	# (the shader view rect as last set, belt_lines_draw.gd culls the lines outside it with a margin)
	var tld := Time.get_ticks_usec()
	var lines := PackedInt64Array()
	var use_square := BeltV2.snap_square and bool(_v2_draw.get("draw_snap")) and _v2.square.z >= 0.0
	_v2_draw.set("square_at_tick", _v2_handover_square if use_square and BeltV2.handover_sync else Callable())
	if use_square:
		_v2_sync_seam_hold(_v2.square)
		if not BeltV2.handover_sync:
			_v2_draw.call("set_draw_square", _v2.square)
	else:
		_v2_sync_seam_hold(Vector3(0.0, 0.0, -1.0))
		_v2_draw.call("clear_draw_square")
		lines = _v2.lines_drawn()
	_v2_draw.set("playback_reached", int(_v2.newest))  # (--belt-v2-playback)
	_prof("v2_lines", tld)
	var tfr := Time.get_ticks_usec()
	if bool(_v2_draw.get("frame_thread")) and not _lock_on:
		# (round 15, --belt-v2-frame-thread) the native frame on a pool thread while the rest of the frame runs;
		# _v2_frame_end() waits for it and uploads at RenderingServer.frame_pre_draw (then the truth log's line)
		_v2_draw.call("frame_begin", lines, t, cam, _sent_view_rect)
		_prof("v2_draw", tfr)
		_v2_draw_parts()
		_v2_split = true
		_v2_split_tick = t
		return
	_v2_draw.call("frame", lines, t, cam, _sent_view_rect)
	_prof("v2_draw", tfr)
	_v2_draw_parts()
	var pt := v2_drawn_now()
	_v2_sync_handover(pt if pt >= 0.0 else t)
	_v2_frame_done(pt if pt >= 0.0 else t)


## (round 15) After v2's frame: its parts and corrections to the truth log, the adapter told the drawing is done.
func _v2_frame_done(t: float) -> void:
	if _truth != null:
		_truth.v2_adapter = _v2  # (a new surface or connection makes a new adapter)
		var lu: PackedInt64Array = _v2_draw.get("last_us")
		for i in mini(4, lu.size()):
			_truth.part(["v2d_capture", "v2d_native", "v2d_upload", "v2d_lod"][i], lu[i])
	_v2.draw_frame = Engine.get_process_frames()
	if not _gap_dump.is_empty():
		for gd: PackedFloat64Array in _gap_dump:
			_v2_gap_dump(t, gd)
	if _truth != null:
		# (the truth log's `rw`: v2's corrections as the lane changes they made, causes 11-13, as v1's rewrites)
		var tap := Time.get_ticks_usec()
		_truth.applied(_v2.eng, t)
		_prof("v2_truth_applied", tap)  # (the truth log's own cost, kept apart)


## (--belt-v2-gap-dump=<x>,<y>,<tick0>,<tick1>, diagnostics) every frame whose drawn tick is in the window: the items the
## drawing evaluates within 3 tiles of the game position (x, y) and, for each line they are on, what the engine holds
## around them (uid, place), printed as one `[gap-dump]` block, to tell a drawing fault from an engine one.
func _v2_gap_dump(t: float, gd: PackedFloat64Array) -> void:
	if t < gd[2] or t > gd[3] or _v2 == null or _v2.eng == null or _v2_draw == null:
		return
	var nat: Object = _v2_draw.get("native")
	if nat == null:
		return
	var a: PackedFloat64Array = nat.call("items_at", t, PackedInt64Array())
	if gd.size() > 4:
		var want := int(gd[4])
		var found := false
		for i in range(0, a.size(), 7):
			if (int(a[i]) & 0xFFFFFF) == (want & 0xFFFFFF):
				found = true
				print("[gap-uid] t=%.1f DRAWN line %d place %d at %.2f,%.2f" % [t, int(a[i + 1]), int(a[i + 2]), float(a[i + 3]), float(a[i + 5])])
				if absf(float(a[i + 5]) - float(a[i + 1])) < 0.01:
					var bl := int(a[i + 1])
					print("[gap-bogus] line %d of %d: pieces %s info %s next/feeders? %s" % [bl, int(_v2.eng.call("line_count")), str(_v2.eng.call("line_pieces", bl)), str(_v2.eng.call("line_info", bl)), str(_v2.eng.call("line_junction", bl))])
		if int(t) % 40 == 0:
			print("[gap-nogeo] t=%.1f %s" % [t, str(nat.call("debug_nogeo"))])
		var near := []
		for i in range(0, a.size(), 7):
			var ddx: float = float(a[i + 3]) - gd[0]
			var ddz: float = float(a[i + 5]) - gd[1]
			if ddx * ddx + ddz * ddz < 2.25:
				near.append("%d@%d:%.2f,%.2f#%d" % [int(a[i + 1]), int(a[i + 2]), float(a[i + 3]), float(a[i + 5]), int(a[i]) & 0xFFFFFF])
		print("[gap-near] t=%.1f %s" % [t, " ".join(near)])
		if not found:
			print("[gap-uid] t=%.1f NOT drawn: %s" % [t, str(nat.call("debug_uid", want, t))])
		return
	var lines := {}
	var rows := []
	var drawn_uids := {}
	var drawn_places := {}
	for i in range(0, a.size(), 7):
		var dx: float = float(a[i + 3]) - gd[0]
		var dz: float = float(a[i + 5]) - gd[1]
		if dx * dx + dz * dz > 9.0:
			continue
		var ln := int(a[i + 1])
		rows.append("%d@%d:%d" % [ln, int(a[i + 2]), int(a[i]) & 0xFFFFFF])
		drawn_uids[int(a[i])] = true
		if not drawn_places.has(ln):
			drawn_places[ln] = []
		drawn_places[ln].append(int(a[i + 2]))
		var r: Array = lines.get(ln, [1 << 30, -1])
		r[0] = mini(int(r[0]), int(a[i + 2]))
		r[1] = maxi(int(r[1]), int(a[i + 2]))
		lines[ln] = r
	var out := ["[gap-dump] t=%.1f drawn(%d): %s" % [t, rows.size(), " ".join(rows)]]
	for ln: int in lines:
		var rg: Array = lines[ln]
		var li: PackedInt64Array = _v2.eng.call("line_items", ln)
		var eng := []
		for i in range(0, li.size(), 3):
			if int(li[i + 1]) >= int(rg[0]) - 160 and int(li[i + 1]) <= int(rg[1]) + 160:
				eng.append("%d:%d" % [int(li[i + 1]), int(li[i]) & 0xFFFFFF])
		out.append("  engine line %d (drawn %d..%d): %s" % [ln, rg[0], rg[1], " ".join(eng)])
		# (v2-bus-frozen) the line and the lines it leads into: [speed, length, end kind, next, pieces, items, awake, sink free,
		# front place] + [junction, half, unsure until, born], so a standing line's cause is in the dump
		var chain := []
		var cl := ln
		for _hop in 6:
			if cl < 0:
				break
			chain.append("%d%s%s" % [cl, str(_v2.eng.call("line_info", cl)), str(_v2.eng.call("line_junction", cl))])
			var inf: PackedInt64Array = _v2.eng.call("line_info", cl)
			cl = int(inf[3]) if inf.size() > 3 and int(inf[2]) == 3 else -1
		var last_inf: PackedInt64Array = _v2.eng.call("line_info", ln)
		var lj: PackedInt64Array = _v2.eng.call("line_junction", ln)
		if last_inf.size() > 2 and int(last_inf[2]) == 4 and lj.size() > 0 and int(lj[0]) >= 0:
			chain.append("side%d%s" % [int(lj[0]), str(_v2.eng.call("side_info", int(lj[0])))])
		out.append("    chain (engine tick %d): " % int(_v2.eng.call("tick_done") if _v2.eng.has_method("tick_done") else -1) + " -> ".join(chain))
		# the engine's items between two drawn neighbours (72/256 tile each side) that are drawn nowhere: what the tables hold
		for i in range(0, li.size(), 3):
			var pl := int(li[i + 1])
			if drawn_uids.has(int(li[i])):
				continue
			var before := false
			var after := false
			for q: int in drawn_places.get(ln, []):
				before = before or (q >= pl - 72 and q < pl)
				after = after or (q > pl and q <= pl + 72)
			if before and after:
				print("[gap-dump-pre] t=%.1f line %d place %d uid %d" % [t, ln, pl, int(li[i])])
				out.append("  MISSING line %d place %d uid %d: %s" % [ln, pl, int(li[i]), str(nat.call("debug_uid", int(li[i]), t))])
	print("\n".join(out))


## (--belt-engine=v2) The lanes on v2 as BeltLinesDrawNative.set_pieces takes them: per lane [key, kind, length, step,
## x0, y0, xm, ym, x1, y1], the lane moved from Factorio's offset to `inset` as v1 draws it (the engine keeps the
## bridge's own geometry: no item's place along its lane changes).
static func v2_pieces_meta(v2: RefCounted, inset: float) -> PackedInt64Array:
	var keys: PackedInt64Array = v2.call("v2_keys")
	return v2_pieces_meta_for(v2, inset, Array(keys))


## (M2 step 6, --belt-v2-patch) The adapter is about to patch its engine with these lanes' pieces: their meta to the drawing
## (kept apart from the others'), when it is attached to this engine at this lane offset (else the next attach gives all).
func _v2_push_meta(keys: Array) -> void:
	if _v2 == null or _v2_draw == null or _v2.generation != _v2_draw_gen or not is_equal_approx(_state.lane_inset, _v2_draw_inset):
		return
	_v2_draw.call("update_pieces", v2_pieces_meta_for(_v2, _state.lane_inset, keys))


static func v2_pieces_meta_for(v2: RefCounted, inset: float, keys: Array) -> PackedInt64Array:
	var out := PackedInt64Array()
	for kv: Variant in keys:
		var key := int(kv)
		var r: PackedInt64Array = v2.call("lane_rec", key)
		if r.size() < 10:
			continue
		var raw := PackedInt32Array([r[1], r[2], r[3], r[4], r[5], r[6], r[7], r[8], r[9]])
		var meta := LaneInset.shifted(raw, inset)
		out.append(key)
		for v: int in meta:
			out.append(v)
	return out


## (--belt-engine=v2) Belt v2's engine for this surface (a BeltLinesNative), null with v1. Its line ids change when
## it is made again (v2_generation()).
func v2_engine() -> RefCounted:
	return _v2.eng if _v2 != null else null


## (--belt-engine=v2) The ids of v2's lines with a piece in the draw window (the bridge's square).
func v2_lines_drawn() -> PackedInt64Array:
	return _v2.lines_drawn() if _v2 != null else PackedInt64Array()


## (--belt-engine=v2) The tick v2 is drawn at: the drawn clock --belt-v2-margin (12) ticks behind the game's, never
## past the engine's tick; -1 with v1 or before the first update.
func v2_drawn_tick() -> float:
	if _v2 == null or _clock.tick < 0.0:
		return -1.0
	if _v2.v2_count() > 0 and _v2.v1_count() == 0 and _v2_draw != null and _v2_draw.has_method("get_clock_align") and bool(_v2_draw.call("get_clock_align")):
		return float(_v2_draw.call("compute_direct_clock_target", _clock.tick, _clock.gap, BeltV2.margin))
	if BeltV2.one_clock and _drawn >= 0.0:
		# (--belt-v2-clock=one, the default) v1's drawn tick: one belt clock for both engines, the truth log's too
		if BeltV2.async_on and _v2_draw != null and bool(_v2_draw.get("follow_clock")):
			# (v2-bus-frozen, --belt-v2-draw-clock=follow) not cut to the engine's tick here: the drawing follows this clock
			# at a delay behind the captured tables (belt_lines_draw.gd follow_tick); cut here it moved in the engine's steps
			return _drawn
		return minf(_drawn, float(_v2.tick_nowait()))
	return minf(_clock.tick - BeltV2.margin, float(_v2.tick_nowait()))


## (--belt-engine=v2) Raised whenever v2's engine is made again (its line ids change); -1 with v1.
func v2_generation() -> int:
	return _v2.generation if _v2 != null else -1


## (--belt-engine=v2) The adapter itself (counters, log line), null with v1.
func v2_adapter() -> RefCounted:
	return _v2


func _wait(apply := true) -> void:
	var t_w := Time.get_ticks_usec()
	_wait_inner(apply)
	_prof("wait", t_w)


func _wait_inner(apply: bool) -> void:
	if _held_job != null:
		if apply:
			_apply(_held_job)
		_held_job = null
	if _worker_busy:
		_worker_done_sem.wait()
		_worker_busy = false
		_worker_done = false
		if apply and _job != null:
			_apply(_job)
		_job = null
		return
	if _task < 0:
		return
	WorkerThreadPool.wait_for_task_completion(_task)
	_task = -1
	if apply:
		_apply(_job)
	_job = null


func _lod_use_char() -> bool:
	return ViewPriority.char_lod_anchor and not view_led and world != null


func _char_anchor() -> Vector3:
	var f: Vector2 = world.focus()
	return Vector3(f.x, _state.height, f.y)


## Item models cast shadows only nearer than shadows_within to the belt square's bounds (character
## in normal play, camera in detached views); individual shadow proxies cull in item_shadow.gdshader.
func _update_shadows() -> void:
	var vp: Viewport = get_viewport() if is_inside_tree() else null
	var cam: Camera3D = vp.get_camera_3d() if vp != null else null
	var use_char := _lod_use_char()
	if _square.z >= 0.0 and (use_char or cam != null):
		var ref := _char_anchor() if use_char else cam.global_position
		var half := _square.z + INDEX_MARGIN
		var flat := AABB(Vector3(_square.x - half, _state.height - 1.0, _square.y - half), Vector3(2.0 * half, 3.0, 2.0 * half))
		var tight: AABB = GroundHeight.grow(flat) if ViewPriority.tight_cull else flat
		var min_d := ref.distance_to(ref.clamp(tight.position, tight.end))
		_cards.casts_shadow = min_d < shadows_within + 1.5
		_lat_cards.casts_shadow = _cards.casts_shadow
		_cards.update_shadow_cam(ref, shadows_within)
		_lat_cards.update_shadow_cam(ref, shadows_within)


func _active_item_count() -> int:
	var lat_count := _lat_slots if _has_applied else _lat_cards.visible_item_count()
	return maxi(_count, _cards.visible_item_count() + lat_count)


## Applies live debug-menu changes to item rendering / LOD settings.
func apply_debug_item_settings(rebuild_kinds := false) -> void:
	if rebuild_kinds:
		_cards.reset()
		_lat_cards.reset()
	if _v2_draw != null and _v2_draw.has_method("apply_debug_item_settings"):
		_v2_draw.call("apply_debug_item_settings", rebuild_kinds)
	_lod_timer = 999.0
	_update_shadows()
	_update_item_lods()
	if _square.z < 0.0 and ItemCards.lod_mode != "distance" and ItemCards.forced_lod_tier >= 0:
		var ft := clampi(ItemCards.forced_lod_tier, 0, 2)
		_cards.set_lod_tier(ft)
		_lat_cards.set_lod_tier(ft)


## Updates per-instance distance-banded LODs ("distance", default) or legacy screen-size global LODs ("global").
func _update_item_lods() -> void:
	_lod_timer = 0.0
	var vp: Viewport = get_viewport() if is_inside_tree() else null
	var cam: Camera3D = vp.get_camera_3d() if vp != null else null
	var use_char := _lod_use_char()
	if (not use_char and cam == null) or _square.z < 0.0:
		return
	var vp_h := vp.get_visible_rect().size.y if vp != null else 1080.0
	var anchor := _char_anchor() if use_char else cam.global_position
	_lod_square = _square
	_lod_anchor_pos = anchor
	_lod_anchor_mode = use_char
	_lod_quality_seen = ItemCards.lod_quality
	_forced_lod_seen = ItemCards.forced_lod_tier
	if cam != null:
		_lod_cam_pos = cam.global_position
		_lod_cam_proj = int(cam.projection)
		_lod_cam_fov = cam.fov
		_lod_cam_size = cam.size
	_lod_vp_h = vp_h
	if ItemCards.lod_mode == "distance":
		var half := _square.z + INDEX_MARGIN
		var flat := AABB(Vector3(_square.x - half, _state.height - 1.0, _square.y - half), Vector3(2.0 * half, 3.0, 2.0 * half))
		var tight: AABB = GroundHeight.grow(flat) if ViewPriority.tight_cull else flat
		_cards.update_distance_lod(cam, vp_h, tight, anchor, use_char)
		_lat_cards.update_distance_lod(cam, vp_h, tight, anchor, use_char)
		_lat_cards.set_lattice_variants_active(ItemCards.lattice_variants_mode != "off")
		return
	var ref_pos := Vector3(_square.x, 0.0, _square.y)
	if ItemCards.forced_lod_tier >= 0:
		var ft := clampi(ItemCards.forced_lod_tier, 0, 2)
		_cards.set_lod_tier(ft)
		_lat_cards.set_lod_tier(ft)
	else:
		var px := ItemCards.tile_pixels(cam, ref_pos, vp_h) if cam != null else 999.0
		var tier := _cards.lod_tier
		if px < ItemCards.LOD2_BELOW_PX:
			tier = 2
		elif px < ItemCards.LOD1_BELOW_PX:
			if tier == 2 and px > ItemCards.LOD1_ABOVE_PX:
				tier = 1
			elif tier == 0:
				tier = 1
		elif px <= ItemCards.LOD0_ABOVE_PX:
			if tier == 2:
				tier = 1
		else:
			tier = 0
		var active_count := _active_item_count()
		_lod_active_count = active_count
		if active_count > LOD_COUNT_1_ENTER or (_lod_count_tier >= 1 and active_count > LOD_COUNT_1_EXIT):
			_lod_count_tier = 1
		else:
			_lod_count_tier = 0
		if _lod_count_tier >= 1 and px <= LOD_COUNT_1_MAX_PX:
			tier = maxi(tier, 1)
		_cards.set_lod_tier(tier)
		_lat_cards.set_lod_tier(tier)
	var cam_dist := anchor.distance_to(ref_pos)
	var want_lat_var := true
	if ItemCards.lattice_variants_mode == "off":
		want_lat_var = false
	elif ItemCards.lattice_variants_mode == "close":
		if _lat_cards.lod_tier >= 1:
			want_lat_var = false
		elif _lat_cards.lattice_variants_active:
			want_lat_var = cam_dist <= ItemCards.LATTICE_VARIANTS_CLOSE + ItemCards.LATTICE_VARIANTS_HYST
		else:
			want_lat_var = cam_dist <= ItemCards.LATTICE_VARIANTS_CLOSE
	_lat_cards.set_lattice_variants_active(want_lat_var)


func _process(delta: float) -> void:
	if _truth != null:
		_truth.process_start_usec = Time.get_ticks_usec()
	var start := Time.get_ticks_usec()
	_frame_usec += delta * 1000000.0
	_clock.advance(delta)
	if _v2 != null:
		_v2_frame_meter()  # (the last frame's v2 parts: routes in messages, pump, drawing, kick)
		var tvp := Time.get_ticks_usec()
		_v2.process(Time.get_ticks_msec())
		_prof("v2_process", tvp)
		_v2_proc_parts()
	var step := 0.0 if MomentHold.on else delta * _clock.rate  # a screenshot's moment: items stand still
	_frame_ticks = delta * _clock.rate
	if not _sync:
		# (--belt-clock-margin=smooth) `want` from the jobs' slow estimate, not each job's lerp.
		var jt := _cm.estimate(_job_ticks) if clock_margin_smooth else _job_ticks
		var want := clampf(jt * (margin_jobs + (handoff_margin if InserterArms.wants_handoff() else 0.0)) + 1.0, DRAW_MARGIN, margin_max)
		var roomy := Job.ahead_auto and lead_lag > 0.0
		if roomy:
			# (ahead_auto) Room for the job's lead: the newest update at least a job gap and AHEAD_MARGIN past
			# where the job's result is drawn (fold = drawn + a job's ticks), so the stops and starts before the
			# next job's drawn tick are known; at most lead_lag ticks more behind the game than before.
			var room := 2.0 * jt + AHEAD_MARGIN + 1.0
			want = clampf(maxf(want, minf(room, want + lead_lag)), DRAW_MARGIN, margin_max)
		if clock_margin_smooth:
			_margin = _cm.margin_next(_margin, want, step, not roomy)
		else:
			_margin = BeltClockMargin.margin_next_old(_margin, want, step, clock_smooth)
	if _clock.tick >= 0.0:
		var drawn := _clock.tick - _clock.gap - _margin
		var least := _drawn + MIN_PACE * step
		if _drawn >= 0.0 and drawn < least and drawn > _drawn - 60.0 and least <= _clock.tick - _clock.gap:
			drawn = least
			_margin = _clock.tick - _clock.gap - drawn
		_drawn = drawn
		Job.sxp_drawn = drawn
	if _v2 != null:
		_v2_pump()
		var tvf := Time.get_ticks_usec()
		_v2_frame()
		_prof("v2_frame", tvf)
	if not _v2_split and _clock.tick >= 0.0:
		_sync_belt_surface()
	var prof_on := _prof_detail
	var apply_usec := 0
	if not _drops.is_empty():
		var t_p := Time.get_ticks_usec() if prof_on else 0
		_drops_due()  # (with this frame's drawn tick, the one the records show at)
		if prof_on:
			apply_usec += Time.get_ticks_usec() - t_p
	_cards.begin()
	_lat_cards.begin()
	var t_apply := Time.get_ticks_usec() if prof_on else 0
	var t_ap := Time.get_ticks_usec()
	if _epoch != _cards.epoch:
		_epoch = _cards.epoch
		_wait()
		_known.clear()
		_known_ver += 1
		_dressing.clear()
		_lod_square = Vector3(0.0, 0.0, -1.0)
		_lod_quality_seen = ""
		_lod_count_tier = 0
		_lod_active_count = -1
		_mv.invalidate_all()
		_rewrite = true
	# (job lockstep, a replay) A job is applied on its due frame line, waited for there if it isn't done.
	var lock_force := false
	var lock_ready := true
	if _lock_on and _job_active() and _job.lock_due >= 0:
		lock_ready = _frame_line() >= _job.lock_due
		if lock_ready:
			_lock_block()
			lock_force = true
	if _job_active() and lock_ready and _job_completed():
		var now := Time.get_ticks_usec()
		if _job.done_usec == 0:
			_job.done_usec = now
		if not (_job.drops.is_empty() and _job.drop_puts.is_empty() and _job.drop_cancels.is_empty()):
			_drops_heard(_job.drops, _job.drop_puts, _job.drop_cancels)
			_job.drops = []
			_job.drop_puts = []
			_job.drop_cancels = PackedInt64Array()
		if not (_job.drop_flights.is_empty() and _job.drop_lands.is_empty()):
			_drop_flights_heard(_job.drop_flights, _job.drop_lands)
			_job.drop_flights = []
			_job.drop_lands = []
		if lock_force or (_job.lock_due < 0 and (_job.has_brm or (removed_now and not _removed.is_empty()) or _drawn >= _job.fold_tick - FOLD_SLACK or now - _job.done_usec >= HOLD_USEC or _clock.tick < 0.0)):
			_wait()
	if _held_job != null and (_held_job.has_brm or (removed_now and not _removed.is_empty()) or _drawn >= _held_job.fold_tick - FOLD_SLACK or _clock.tick < 0.0):
		var held := _held_job
		_held_job = null
		_apply(held)
	_prof("apply", t_ap)
	if prof_on:
		apply_usec += Time.get_ticks_usec() - t_apply
		_prof_ema_add("apply", float(apply_usec) / 1000.0)
	var t_hd := Time.get_ticks_usec()
	if not _job_active() and not _height_known:
		_find_height()
	if not _dressing.is_empty():
		_dressed()
	_prof("height_dress", t_hd)
	# A job when messages wait, a look was made, or the clock moved on (the simulation steps along).
	var t_start := Time.get_ticks_usec() if prof_on else 0
	if not _job_active() and _held_job == null and (not _inbox.is_empty() or _rewrite or not _relook.is_empty() or (_state.data_tick >= 0 and _drawn >= 0.0)):
		var t_st := Time.get_ticks_usec()
		_start(delta)
		_prof("start", t_st)
	if prof_on:
		_prof_ema_add("start", float(Time.get_ticks_usec() - t_start) / 1000.0)
	var vp: Viewport = get_viewport() if is_inside_tree() else null
	var cam: Camera3D = vp.get_camera_3d() if vp != null else null
	var t_lods := Time.get_ticks_usec() if prof_on else 0
	var t_lo := Time.get_ticks_usec()
	var t_sh := Time.get_ticks_usec()
	_update_shadows()
	_prof("shadows", t_sh)
	_lod_timer += delta
	if _square.z >= 0.0:
		if _lod_use_char():
			if _square != _lod_square or _lod_timer >= 0.2 \
					or ItemCards.lod_quality != _lod_quality_seen \
					or ItemCards.forced_lod_tier != _forced_lod_seen \
					or not _lod_anchor_mode \
					or _char_anchor().distance_squared_to(_lod_anchor_pos) > 0.25:
				_update_item_lods()
		elif cam != null:
			var vp_h := vp.get_visible_rect().size.y
			if _square != _lod_square or _lod_timer >= 0.15 \
					or ItemCards.lod_quality != _lod_quality_seen \
					or ItemCards.forced_lod_tier != _forced_lod_seen \
					or _lod_anchor_mode \
					or cam.global_position.distance_squared_to(_lod_cam_pos) > 0.25 \
					or int(cam.projection) != _lod_cam_proj or not is_equal_approx(cam.fov, _lod_cam_fov) \
					or not is_equal_approx(cam.size, _lod_cam_size) or not is_equal_approx(vp_h, _lod_vp_h):
				_update_item_lods()
	_prof("lods", t_lo)
	if prof_on:
		_prof_ema_add("lods", float(Time.get_ticks_usec() - t_lods) / 1000.0)
	if _clock_base >= 0.0 and not _v2_split:
		var dt_clock := drawn_tick()
		if dt_clock >= 0.0:
			RenderingServer.global_shader_parameter_set("f3d_belt_clock", dt_clock - _clock_base)
	var vrect := Vector4(-1.0e6, -1.0e6, 1.0e6, 1.0e6)
	if _can_tight_cull() and cam != null:
		var far_v := VIEW_GROUND_FAR if view_ground else VIEW_FAR
		var vr: Rect2 = ViewPriority.ground_view_rect(cam, far_v, 4.0, -4.0, 16.0)
		if vr.size.x > 0.0:
			vrect = Vector4(vr.position.x, vr.position.y, vr.end.x, vr.end.y)
	var fsw := fullsim_window()
	if fsw.z >= 0.0:
		# (--belt-fullsim) Items and lattice slots past the draw window are left out exactly at its edge,
		# where the far icons start (hand_over gets the same square).
		vrect = Vector4(maxf(vrect.x, fsw.x - fsw.z), maxf(vrect.y, fsw.y - fsw.z),
			minf(vrect.z, fsw.x + fsw.z), minf(vrect.w, fsw.y + fsw.z))
		if vrect.z < vrect.x or vrect.w < vrect.y:
			vrect = Vector4(fsw.x, fsw.y, fsw.x, fsw.y)
	if not vrect.is_equal_approx(_sent_view_rect):
		_sent_view_rect = vrect
		RenderingServer.global_shader_parameter_set("f3d_item_view_rect", vrect)
	var mv_on := _clock_base >= 0.0 and Settings.temporal_aa_active(vp)
	_cards.mv_mode = mv_on
	_lat_cards.mv_mode = mv_on
	_cards.mv_max_band = BeltMv.max_band
	_lat_cards.mv_max_band = BeltMv.max_band
	var t_mv := Time.get_ticks_usec() if prof_on else 0
	if _clock_base >= 0.0 or _mv._was_active:
		var t_mvp := Time.get_ticks_usec()
		var mv_tick := drawn_tick()
		if mv_tick < 0.0:
			mv_tick = _drawn
		_mv.step(mv_tick - _clock_base, _sent_view_rect, _cards, _lat_cards, _last_aabb, mv_on)
		_prof("mv", t_mvp)
		if BeltMv.async_on and not RenderingServer.frame_pre_draw.is_connected(_mv.finish_pending):
			# (--belt-mv-async) The buffers are put when the frame is done with scripts, before it is drawn.
			RenderingServer.frame_pre_draw.connect(_mv.finish_pending)
	if _truth != null and _clock_base >= 0.0:
		_mv.finish_pending()  # (the truth log reads what the cards hold)
		_truth.frame_step = step
		if _v2_split:
			_truth_due = true  # (logged once v2's frame is in: _v2_frame_end)
			_truth.stamp_msec = Time.get_ticks_msec()
			_truth_belt_us = Time.get_ticks_usec() - _truth.process_start_usec
		else:
			BeltTruthLog.live_tick = _clock.tick  # (v2-own-actions) the frame's "g"
			var log_t := drawn_tick()
			if log_t < 0.0:
				log_t = _drawn
			_truth.frame(log_t, log_t - _clock_base, _sent_view_rect, _last_aabb, _cards, _lat_cards)
	if _v2 != null:
		var tvk := Time.get_ticks_usec()
		if ReplayHash.on:
			_replay_hash_line()
		_v2.kick()  # (--belt-v2-async: the updates since the last frame start on the engine's worker now)
		_prof("v2_kick", tvk)
	if prof_on:
		_prof_ema_add("mv", float(Time.get_ticks_usec() - t_mv) / 1000.0)
	var spent := Time.get_ticks_usec() - start
	stats["frames"] += 1
	stats["main_usec"] += spent
	if _bench:
		_bench_usec += spent
		_bench_report(delta)


## (--belt-replay-hash) What this frame's belts stood on: the clocks, the squares, the belts' shape from the models, the engine's lines, and
## what is drawn of v2 (tools/replay_same.py).
func _replay_hash_line() -> void:
	var c: Dictionary = _v2.counters
	ReplayHash.frame(_frame_line(), {"clock": _clock.tick, "gap": _clock.gap, "rate": _clock.rate, "margin": _margin, "drawn": _drawn,
		"v2_drawn": v2_drawn_now(), "square": str(_v2.square), "bi_square": str(_square), "height": _state.height,
		"inset": _state.lane_inset, "newest": _v2.newest, "tick": _v2.tick_nowait(), "lines": int(_v2.eng.call("line_count")), "gen": _v2.generation,
		"patch": _v2.patch_gen, "lanes": [int(c["lanes_v2"]), int(c["lanes_v1"])], "view": str(_sent_view_rect),
		"done": [c["events"], c["checks"], c["checks_differ"], c["same"], c["port"], c["shift"], c["whole"], c["stale"], c["fate"], c["hold"], c["relabel"], c["back"], c["unknown"]]})


## Items in the old protocol's way (a client-side flow, a replay): no longer: the simulation is the one
## source of items. Kept as no-ops for callers from before.
func set_motion(_uid: int, _item_id: int, _at: Vector3, _tick: float, _speed: float, _stop: Vector3, _count := 1) -> void:
	pass


func remove_item(_uid: int) -> void:
	pass


## Items ride just above the belt surface: the top of the belt model, read on a worker thread.
func _find_height() -> void:
	if not ModelLibrary.ready("transport-belt"):
		return
	_height_known = true
	var belt := ModelLibrary.mesh_for("transport-belt")
	if belt != null:
		var pack := ModelPacks.pack_of(ModelLibrary.source_of("transport-belt"))
		var h := LaneInset.item_height(pack, belt.get_aabb().end.y, 0.02)
		if not is_equal_approx(h, _state.height):
			_state.height = h
			_rewrite = true
	_set_lane_inset(LaneInset.wanted(ModelPacks.pack_of(ModelLibrary.source_of("transport-belt"))))


## The lane offset the belt's pack asks for (pack.json "belt_lane_offset"): lanes already loaded are drawn at it
## from now on (no job runs here), the rest as they come.
func _set_lane_inset(v: float) -> void:
	if is_equal_approx(v, _state.lane_inset):
		return
	_state.lane_inset = v
	for key in _state.lanes.keys():
		var raw: PackedInt32Array = _state.lanes_raw.get(key, PackedInt32Array())
		if raw.is_empty():
			continue
		var meta := LaneInset.shifted(raw, v)
		_state.lanes[key] = meta
		if meta[0] == BeltSim.CURVE:
			_state.arcs[key] = Job._arc(meta)
		if _state.draw != null:
			_state.draw.set_lane(key, meta)
		if not (_state.lattice is BeltLattice):
			_state.lattice.set_lane(key, meta, _state.arcs.get(key, PackedFloat64Array()))
	_state.lanes_moved = true
	_rewrite = true


func _look(item_id: int) -> Array:
	return [_cards.lift(item_id), _cards.turns(item_id), _cards.pile_step(item_id), _cards.variant_count(item_id)]


## Kinds item_cards.gd has dressed since they were made: their looks taken again, every slot written
## again (a full job reads each kind's look anew). Taken only when made, a model still read on a
## thread kept a card's look for good (no lift, a card's pile step).
func _dressed() -> void:
	for item_id in _dressing.keys():
		if _cards.dressed(item_id) and _lat_cards.dressed(item_id):
			_dressing.erase(item_id)
			_known[item_id] = _look(item_id)
			_known_ver += 1
			if Job.relook_on:
				_relook[item_id] = true
			else:
				_rewrite = true


func _can_tight_cull() -> bool:
	if not ViewPriority.tight_cull or ModelLods.full_detail:
		return false
	var vp := get_viewport() if is_inside_tree() else null
	if vp != null and vp.use_xr:
		return false
	if world != null:
		if world.remote_view or world.hold:
			return false
		if world.has_method("has_cover") and world.has_cover():
			return false
		if world.behind_cull != null and world.behind_cull.other_view_open():
			return false
	return true


func _start(delta: float) -> void:
	_take_live()
	var job := Job.new()
	job.state = _state
	job.tight_cull = _can_tight_cull()
	# (removed_now) Belts taken away since the last job, but those with a belt built on their tile since.
	var has_brm := false
	if not _removed.is_empty():
		var gone := PackedInt64Array()
		for u: int in _removed:
			if not _built_tiles.has(_removed[u]):
				gone.append(u)
		if not gone.is_empty():
			_inbox.push_front({"t": "brm", "u": gone})
			has_brm = true
		_removed.clear()
	_built_tiles.clear()
	if removed_now and not has_brm:
		for msg: Dictionary in _inbox:
			if msg.get("t") == "brm":
				has_brm = true
				break
	var vh_on := effective_verify_hand()
	job.verify_hand_on = vh_on
	var hsw_msgs := _hsw_prepend(_inbox) if vh_on or not _hsw_del.is_empty() else []
	if not hsw_msgs.is_empty():
		hsw_msgs.append_array(_inbox)
		job.msgs = hsw_msgs
	else:
		job.msgs = _inbox
	_inbox = []
	job.full = _rewrite
	_rewrite = false
	if not _relook.is_empty():
		job.relook = _relook
		_relook = {}
	# (A4, --belt-draw-skip-same) The looks copied, and the far icons' chunks listed, only when they changed:
	# a job only reads them, so the last copy serves (and the native records keep theirs).
	if not skip_same or _known_sent != _known_ver or _known_copy == null:
		_known_copy = _known.duplicate()
		_known_sent = _known_ver
		job.known_new = true
	else:
		job.known_new = false
	job.known = _known_copy
	job.model_cap = ItemCards.model_cap
	var cam := get_viewport().get_camera_3d() if view_led and is_inside_tree() else null
	if cam != null:
		job.cam_led = true
		job.cam_pos = cam.global_position
		job.cam_dir = -cam.global_transform.basis.z
		job.cam_planes = ViewPriority.planes(cam)
	job.watch = _watch.keys()
	job.watch_all = watch_all
	job.now_msec = Time.get_ticks_msec()
	_watch.clear()
	if lanes != null and is_instance_valid(lanes) and lanes.distance > 0:
		var ver: int = lanes.chunks_ver if "chunks_ver" in lanes else -1
		if not skip_same or ver < 0 or ver != _far_ver or _far_copy == null:
			_far_copy = lanes.built_chunks()
			_far_ver = ver
			job.far_new = true
		else:
			job.far_new = false
		job.far_built = _far_copy
		if Job.far_hold and not _kept_chunks.is_empty() and lanes.has_method("tiles_for"):
			job.far_tiles = lanes.tiles_for(_kept_chunks)
	else:
		job.far_new = not skip_same or _far_copy != null or _far_ver != -2
		_far_copy = null
		_far_ver = -2
	var vr := _view_rect()
	if vr.size.x > 0.0:
		job.view = vr
		job.view_all = false
		if _v2 != null:
			_v2.ask_view = vr.grow(VIEW_MARGIN)
	var fsw := fullsim_window()
	job.fs_window = fsw
	_fullsim_tell_window(fsw)
	if fsw.z >= 0.0 and job.view_all:
		# (--belt-fullsim, no camera: tests, replays) The draw window is the view.
		var fh := fsw.z + FS_WINDOW_MARGIN
		job.view = Rect2(fsw.x - fh, fsw.y - fh, 2.0 * fh, 2.0 * fh)
		job.view_all = false
	var want_split := ItemCards.use_models and ItemCards.ItemModels.item_geom_lod and ItemCards.lod_mode == "distance" \
		and ItemCards.lod_split and _cards.split_bands and _lat_cards.split_bands
	job.lod_split = want_split
	if want_split:
		var use_char := _lod_use_char()
		var vcam := get_viewport().get_camera_3d() if is_inside_tree() else null
		if use_char:
			job.lod_anchor = _char_anchor()
		elif vcam != null:
			job.lod_anchor = vcam.global_position
		elif _lod_square.z >= 0.0 and _lod_anchor_pos != Vector3.INF:
			job.lod_anchor = _lod_anchor_pos
		elif _state.square.z >= 0.0:
			job.lod_anchor = Vector3(_state.square.x, _state.height, _state.square.y)
		else:
			job.lod_split = false
		if job.lod_split:
			if _lod_square.z >= 0.0:
				job.lod_d1 = _cards._lod_d1
				job.lod_d2 = _cards._lod_d2
			elif use_char or vcam == null:
				var th := ItemCards.zoom_character_thresholds(vcam, get_viewport().get_visible_rect().size.y, job.lod_anchor) if use_char and vcam != null else ItemCards.character_thresholds()
				job.lod_d1 = th.x
				job.lod_d2 = th.y
			else:
				var th := ItemCards.distance_thresholds(vcam, get_viewport().get_visible_rect().size.y)
				job.lod_d1 = th.x
				job.lod_d2 = th.y
			job.lod_jit = ItemCards._lod_jitters(job.lod_d1, job.lod_d2)
			ItemCards._set_global_lod_cam(job.lod_anchor)
	# Where the drawn clock will be when this job's result is drawn.
	var normal_dt := 0.0 if _sync else maxf(delta * _clock.rate, _job_ticks)
	job.removed_now_on = removed_now
	job.drop_glide_on = drop_glide
	job.side_glide_on = side_glide
	job.side_glide_quick_on = side_glide_quick
	job.side_glide_len_v = side_glide_len
	job.drop_sim_on = drop_sim and drop_show_now and _state.sim != null and _state.sim.has_method("take_uid_at")
	job.zdrop_land_on = zdrop_land
	job.has_brm = has_brm and removed_now
	job.fold_tick = _drawn if job.has_brm else (_drawn + normal_dt)
	job.lead = clampf(normal_dt + 1.0, 2.0, lead_max)
	if _drawn < 0.0:
		job.fold_tick = -1.0
	job.started_usec = Time.get_ticks_usec()
	if _jobs_rec != null or _lock_on:
		job.start_line = _frame_line()
		if _lock_on and job.start_line >= 0:
			var li := _lock_index(job.start_line)
			job.lock_due = job.start_line + _lock_lags[li]
			job.lock_took = _lock_tooks[li]
	_job = job
	if _sync:
		job.run()
		_job = null
		_apply(job)
	elif job_thread:
		if _worker_thread == null:
			_worker_stop = false
			_worker_thread = Thread.new()
			_worker_thread.start(_worker_run)
		_worker_busy = true
		_worker_mutex.lock()
		_worker_pending = job
		_worker_done = false
		_worker_mutex.unlock()
		_worker_sem.post()
	else:
		_task = RtMarks.add_task(job.run, job_high, "belt items")


## (view) The ground rectangle (x, z tiles) the camera sees: its four corner rays meeting the items'
## height, each cut VIEW_FAR tiles out when it reaches no further (or looks up); with view_ground,
## VIEW_GROUND_FAR, and the rectangle cut to the simulated square. Empty with no camera.
func _view_rect() -> Rect2:
	var vp_node := get_viewport()
	var cam := vp_node.get_camera_3d() if vp_node != null else null
	if cam == null:
		return Rect2()
	var o := cam.global_position
	var far := VIEW_GROUND_FAR if view_ground else VIEW_FAR
	var r: Rect2
	if _can_tight_cull():
		r = ViewPriority.ground_view_rect(cam, far, 2.0, -4.0, 16.0)
	else:
		var vp := get_viewport().get_visible_rect().size
		var y := _state.height
		r = Rect2(Vector2(o.x, o.z), Vector2.ZERO)
		for c in [Vector2.ZERO, Vector2(vp.x, 0.0), Vector2(0.0, vp.y), vp]:
			var ro := cam.project_ray_origin(c)
			var n := cam.project_ray_normal(c)
			var hit: Vector3
			if n.y < -1e-4 and (y - ro.y) / n.y <= far:
				hit = ro + n * ((y - ro.y) / n.y)
			else:
				var h := Vector2(n.x, n.z)
				h = h.normalized() if h.length() > 1e-6 else Vector2(1.0, 0.0)
				hit = Vector3(ro.x + h.x * far, y, ro.z + h.y * far)
			r = r.expand(Vector2(hit.x, hit.z))
	if view_lead:
		# (view_lead) The camera's ground speed, smoothed over the jobs; the view joined with itself that far on.
		var now := int(_frame_usec) if _lock_on else Time.get_ticks_usec()  # (job lockstep: the frames' clock)
		var at := Vector2(o.x, o.z)
		var gone_s := (now - _lead_usec) / 1.0e6
		if _lead_usec > 0 and gone_s > 0.0 and gone_s < 2.0:
			_lead_vel = _lead_vel.lerp((at - _lead_pos) / gone_s, 0.5)
		else:
			_lead_vel = Vector2.ZERO
		_lead_pos = at
		_lead_usec = now
		var ahead := 2.0 * maxf(_job_ticks, 1.0) / maxf(_clock.rate, 1.0)
		var shift := (_lead_vel * ahead).limit_length(VIEW_LEAD_MAX)
		if shift.length() > 0.5:
			r = r.merge(Rect2(r.position + shift, r.size))
	var fsw := fullsim_window()
	if fsw.z >= 0.0:
		# (--belt-fullsim) Cut to the draw window: the lanes past it are simulated, drawn as far icons.
		var fh := fsw.z + FS_WINDOW_MARGIN
		var fcut := r.intersection(Rect2(fsw.x - fh, fsw.y - fh, 2.0 * fh, 2.0 * fh))
		return fcut if fcut.has_area() else Rect2(r.get_center(), Vector2(0.01, 0.01))
	if view_ground and _square.z >= 0.0:
		# (view_ground) Cut to the simulated square: the loaded edge, or the client's belt item distance
		# while the square still loads out to it, with the records' margin.
		var half := _square.z
		if lanes != null and is_instance_valid(lanes):
			half = maxf(half, float(lanes.near))
		half += INDEX_MARGIN
		var cut := r.intersection(Rect2(_square.x - half, _square.y - half, 2.0 * half, 2.0 * half))
		# (A view wholly outside the square: a sliver there, which nothing is in; an empty rectangle
		# would mean no camera, everything in view.)
		return cut if cut.has_area() else Rect2(r.get_center(), Vector2(0.01, 0.01))
	return r


func _apply(job: Job) -> void:
	var t_apply := Time.get_ticks_usec()
	if _truth != null:
		_truth.applied(_state.sim, _drawn)
	_upload(job.pages)
	_clock_base = job.clock_base
	if Job.dump_apply != null and job.dump_no >= 0:
		# (When the job's result is drawn: the records it wrote show from here, at the drawn clock.)
		Job.dump_apply.store_line(JSON.stringify({"n": job.dump_no, "usec": t_apply, "started": job.started_usec,
			"done": job.done_usec if job.done_usec > 0 else t_apply, "drawn": _drawn, "clock": _clock.tick, "gap": _clock.gap,
			"rate": _clock.rate, "margin": _margin, "job_ticks": _job_ticks, "fold": job.fold_tick, "late": _drawn - job.fold_tick,
			"dump_ms": job.dump_usec / 1000.0, "upload_ms": (Time.get_ticks_usec() - t_apply) / 1000.0, "pages": (job.pages.get("pages", []) as Array).size()}))
		Job.dump_apply.flush()
	_prof("upload", t_apply)
	var sq := job.square
	var aabb: AABB
	if sq.z >= 0.0:
		var flat_box := AABB(Vector3(sq.x - sq.z - INDEX_MARGIN, (_state.height - 1.0) if ViewPriority.tight_cull else -16.0, sq.y - sq.z - INDEX_MARGIN),
			Vector3(2.0 * (sq.z + INDEX_MARGIN), 4.0 if ViewPriority.tight_cull else 96.0, 2.0 * (sq.z + INDEX_MARGIN)))
		aabb = GroundHeight.grow(flat_box) if ViewPriority.tight_cull else flat_box
	else:
		aabb = AABB(Vector3(-1.0e5, -16.0, -1.0e5), Vector3(2.0e5, 96.0, 2.0e5))
	_last_aabb = aabb
	var t1 := Time.get_ticks_usec()
	for w: Array in job.written:
		_cards.put_records(int(w[0]), int(w[1]), int(w[2]), int(w[3]), aabb)
		_mv.set_rec_kind(int(w[0]), int(w[1]), int(w[2]), int(w[3]))
		if _truth != null:
			_truth.rec_kind(int(w[0]), int(w[1]), int(w[2]), int(w[3]))
	if sq != _square:
		_cards.set_bounds(aabb)
		_lat_cards.set_bounds(aabb)
	_prof("records", t1)
	t1 = Time.get_ticks_usec()
	_apply_lattice(job, aabb)
	_prof("lattice", t1)
	t1 = Time.get_ticks_usec()
	for item_id in job.unknown:
		_cards.prepare(item_id)
		_lat_cards.prepare(item_id)
		_known[item_id] = _look(item_id)
		_known_ver += 1
		if not (_cards.dressed(item_id) and _lat_cards.dressed(item_id)):
			_dressing[item_id] = true
	_prof("prepare", t1)
	t1 = Time.get_ticks_usec()
	# (relook) A kind first seen is unknown to the job's kinds already: only it is written when its look comes.
	if Job.relook_on:
		for item_id in job.unknown:
			_relook[item_id] = true
	else:
		_rewrite = _rewrite or not job.unknown.is_empty()
	_count = job.count
	_square = job.square
	if lanes != null and is_instance_valid(lanes):
		var unknown_items := {}
		for key in job.unknown:
			unknown_items[ItemCards.item_of(int(key))] = true
		# (skip_same: the same square, held chunks and kinds as last time set every icon material's
		# parameters to what they are.)
		_kept_chunks = job.kept_chunks
		if not job.far_snap.is_empty() and lanes.has_method("take_snapshots"):
			var ts := Time.get_ticks_usec()
			lanes.take_snapshots(job.far_snap)
			_prof("ho_snap", ts)
		var base_sq := job.handover_sq if Job.walk_handover and job.handover_sq.z >= -0.5 else job.square
		var skip_v2_wait := false
		if _v2 != null and BeltV2.handover_sync and _v2.v2_count() > 0:
			var v2_dt := v2_drawn_now()
			if v2_dt < 0.0 and _v2_draw != null and bool(_v2_draw.call("available")):
				_v2_last_presented_sq = Vector3(0.0, 0.0, -1.0)
			var v2_sq := _v2_display_square(v2_dt) if v2_dt >= 0.0 else _v2_last_presented_sq
			if v2_sq.z >= 0.0:
				base_sq = v2_sq
			elif _v2.v1_count() == 0:
				skip_v2_wait = true
		if not skip_v2_wait:
			var ho := [handover_square(base_sq), job.held_chunks, unknown_items.keys()]
			if not skip_same or ho != _ho_last:
				_ho_last = ho
				var th := Time.get_ticks_usec()
				lanes.hand_over(ho[0], job.held_chunks, ho[2])
				_prof("ho_hand", th)
		if lanes.has_method("set_near_3d_exhausted"):
			lanes.set_near_3d_exhausted(job.cap_exhausted)
	_prof("handover", t1)
	_positions = job.positions
	if not (job.drops.is_empty() and job.drop_puts.is_empty() and job.drop_cancels.is_empty()):
		_drops_heard(job.drops, job.drop_puts, job.drop_cancels)
	if not (job.drop_flights.is_empty() and job.drop_lands.is_empty()):
		_drop_flights_heard(job.drop_flights, job.drop_lands)
		job.drop_flights = []
		job.drop_lands = []
	if not job.hands.is_empty():
		_hands.append_array(job.hands)
		if _hands.size() > 4096:
			_hands = _hands.slice(_hands.size() - 4096)
	stats["ie"] = int(stats.get("ie", 0)) + job.ie_n
	t1 = Time.get_ticks_usec()
	if job.paths != null and not job.paths.is_empty():
		_paths_image = job.paths
		if _paths == null or _paths.get_width() != job.paths.get_width() or _paths.get_height() != job.paths.get_height():
			_paths = ImageTexture.create_from_image(job.paths)
			_cards.set_paths(_paths)
		else:
			_paths.update(job.paths)
		_mv.update_paths(job.paths)
		if _truth != null:
			_truth.paths(job.paths)
	_prof("paths", t1)
	if not job.resend.is_empty():
		stats["asked"] += job.resend.size()
		var bridge := get_node_or_null("/root/Bridge")  # (the autoload; none in scripts run with -s)
		for i in range(0, job.resend.size(), 512):
			if bridge != null:
				bridge.send({"t": "bre", "l": job.resend.slice(i, i + 512)})
	if not job.gre.is_empty():
		var bridge2 := get_node_or_null("/root/Bridge")
		for i in range(0, job.gre.size(), BeltGroups.GRE_MAX):
			if bridge2 != null:
				bridge2.send({"t": "gre", "l": Array(job.gre.slice(i, i + BeltGroups.GRE_MAX))})
	if not job.gru.is_empty():
		var bridge3 := get_node_or_null("/root/Bridge")
		for i in range(0, job.gru.size(), BeltGroups.GRE_MAX):
			if bridge3 != null:
				bridge3.send({"t": "gre", "l": Array(job.gru.slice(i, i + BeltGroups.GRE_MAX)), "u": 1})
	stats["jobs"] += 1
	if BeltVerifyStats.on:  # (--belt-verify-hud) this job's figures; read.replaced and read.asked are corrections
		BeltVerifyStats.add("read.changes", job.changes)
		BeltVerifyStats.add("read.renewed", job.renewed)
		BeltVerifyStats.add("read.coalesced", job.coalesced)
		BeltVerifyStats.add("read.replaced", job.replaced_n)
		BeltVerifyStats.add("read.removed_lanes", job.removed_lanes_n)
		BeltVerifyStats.add("read.removed_items", job.removed_items_n)
		BeltVerifyStats.add("read.asked", job.resend.size())
		BeltVerifyStats.add("read.ie", job.ie_n)
		push_verify_sim_stats(_state.sim, _state.groups)
	stats["worker_usec"] += job.usec
	stats["sim_usec"] += job.sim_usec
	stats["handle_usec"] = int(stats.get("handle_usec", 0)) + job.handle_usec
	stats["apply_usec"] = int(stats.get("apply_usec", 0)) + job.apply_usec
	stats["renew_usec"] = int(stats.get("renew_usec", 0)) + job.renew_usec
	stats["cap_usec"] = int(stats.get("cap_usec", 0)) + job.cap_usec
	stats["ticks"] = int(stats.get("ticks", 0)) + job.ticks
	stats["replaced"] = int(stats.get("replaced", 0)) + job.replaced_n
	stats["removed_lanes"] = int(stats.get("removed_lanes", 0)) + job.removed_lanes_n
	stats["removed_items"] = int(stats.get("removed_items", 0)) + job.removed_items_n
	var sim = _state.sim
	if "us_step" in sim:
		stats["sim_step_usec"] = sim.us_step
		stats["sim_relink_usec"] = sim.us_relink
		stats["sim_queue_usec"] = sim.us_queue
		stats["line_steps"] = sim.n_line_steps
		stats["why_tick"] = sim.why_tick
	stats["write_usec"] += job.write_usec
	stats["changes"] += job.changes
	stats["renewed"] += job.renewed
	if job.skipped:
		stats["skips"] = int(stats.get("skips", 0)) + 1
	stats["records_written"] += job.records_written
	stats["worst_job_usec"] = maxi(stats["worst_job_usec"], job.usec)
	# (0.2.1's counters: sums over the jobs, and the last job's levels.)
	var sums := {"early": job.early_n, "early_stop": job.early_stop_n, "early_tries": job.early_tries, "drained": job.drained, "ask_view": job.ask_view_n,
		"ask_lat": job.ask_lat_n, "ask_out": job.ask_out_n, "ask_held": job.ask_held_n, "ask_unknown": job.unknown_asked,
		"lat_parks": job.lat_parks, "lat_unparks": job.lat_unparks}
	for k: String in sums:
		stats[k] = int(stats.get(k, 0)) + int(sums[k])
	stats["later"] = job.later_n
	stats["later_max"] = maxi(int(stats.get("later_max", 0)), job.later_n)
	stats["waiting"] = job.waiting_n
	stats["slots"] = job.gauges[0]
	stats["slots_hidden"] = job.gauges[1]
	stats["parked_view"] = job.gauges[2]
	stats["parked_lat"] = job.gauges[3]
	stats["lat_lanes"] = job.lat_lanes_n
	stats["lat_slots"] = _state.lattice.slots_n
	stats["items"] = job.count
	_fullsim_heard(job)
	_lat_slots = _state.lattice.slots_n
	_has_applied = true
	if _active_item_count() != _lod_active_count:
		_lod_timer = 0.1
	_bench_worker_usec += job.usec
	_bench_jobs += 1
	if not _sync:
		var took := ((job.done_usec if job.done_usec > 0 else Time.get_ticks_usec()) - job.started_usec) / 1000000.0 * _clock.rate
		if job.lock_took >= 0.0:
			took = job.lock_took  # (job lockstep, a replay: the recorded job's)
		if _jobs_rec != null and job.start_line >= 0:
			_jobs_rec.store_line("%d %d %.6f" % [job.start_line, _frame_line(), took])
			if Engine.get_process_frames() % 60 == 0:
				_jobs_rec.flush()
		if clock_smooth:
			var capped := minf(took, maxf(_job_ticks * 2.0, 6.0))
			_job_ticks = lerpf(_job_ticks, capped, 0.25 if capped > _job_ticks else 0.05)
		else:
			_job_ticks = took if took > _job_ticks else lerpf(_job_ticks, took, 0.1)
		if clock_margin_smooth:
			# (smooth) The estimate takes the job's own time, where run() ended on its thread, plus at most a frame
			# till one sees it (so never under the time until applied, but not counted in whole frames);
			# _job_ticks (the fold and lead) keeps the time until applied.
			var took_fin := took
			if job.lock_took < 0.0 and job.fin_usec > 0:
				took_fin = minf(took, (job.fin_usec - job.started_usec) / 1000000.0 * _clock.rate + _frame_ticks)
			_cm.add_took(took_fin, Time.get_ticks_usec())
	if debug_tap.is_valid():
		debug_tap.call(job)


## (--belt-draw-lattice) The lattice's record pages (f3d_belt_lattice), kinds and mask (f3d_belt_mask).
func _apply_lattice(job: Job, aabb: AABB) -> void:
	var list: Array = job.lat_pages.get("pages", [])
	if not list.is_empty():
		if bool(job.lat_pages.get("all", false)) or _lat_records == null:
			var images: Array[Image] = []
			for e: Array in list:
				images.append(e[1])
			_lat_records = Texture2DArray.new()
			_lat_records.create_from_images(images)
			RenderingServer.global_shader_parameter_set("f3d_belt_lattice", _lat_records)
		else:
			for e: Array in list:
				_lat_records.update_layer(e[1], int(e[0]))
		_mv.update_lat_pages(job.lat_pages)
		if _truth != null:
			_truth.lat_pages(job.lat_pages)
	for w: Array in job.lat_written:
		_lat_cards.put_records(int(w[0]), int(w[1]), int(w[2]), int(w[3]), aabb)
		_mv.set_lat_kind(int(w[0]), int(w[1]), int(w[2]), int(w[3]))
		if _truth != null:
			_truth.lat_kind(int(w[0]), int(w[1]), int(w[2]), int(w[3]))
	var mtiles: Array = job.lat_mask_tiles
	if not mtiles.is_empty():
		if _lat_mask_tiles.size() != BeltLattice.MASK_TILES:
			_lat_mask_tiles.resize(BeltLattice.MASK_TILES)
		for e: Array in mtiles:
			_lat_mask_tiles[int(e[0])] = e[1]
		if job.lat_mask_all or _lat_mask == null:
			_lat_mask = Texture2DArray.new()
			_lat_mask.create_from_images(_lat_mask_tiles)
			RenderingServer.global_shader_parameter_set("f3d_belt_mask", _lat_mask)
		else:
			for e: Array in mtiles:
				_lat_mask.update_layer(e[1], int(e[0]))
		stats["mask_tiles"] = int(stats.get("mask_tiles", 0)) + mtiles.size()
	var on := 1.0 if job.lat_lanes > 0 and _lat_mask != null else 0.0
	if not mtiles.is_empty():
		_mv.update_mask(mtiles, on > 0.5)
		if _truth != null:
			_truth.mask(mtiles, on > 0.5)
	if not skip_same or on != _lat_on_set:
		_lat_on_set = on
		RenderingServer.global_shader_parameter_set("f3d_belt_lattice_on", on)
		_mv.set_mask_on(on > 0.5)
		if _truth != null:
			_truth.mask_on(on > 0.5)


func _upload(p: Dictionary) -> void:
	var list: Array = p.get("pages", [])
	if list.is_empty():
		return
	_mv.update_rec_pages(p)
	if _truth != null:
		_truth.rec_pages(p)
	var t0 := Time.get_ticks_usec()
	if bool(p.get("all", false)) or _records == null:
		var images: Array[Image] = []
		for e: Array in list:
			images.append(e[1])
		_records = Texture2DArray.new()
		_records.create_from_images(images)
		_record_pages = images.size()
		RenderingServer.global_shader_parameter_set("f3d_belt_records", _records)
	else:
		for e: Array in list:
			_records.update_layer(e[1], int(e[0]))
	stats["pages"] += list.size()
	stats["upload_usec"] += Time.get_ticks_usec() - t0


## Where an item (by unique id) is drawn now, or null (quality_marks.gd puts its quality there; under
## the ground it isn't drawn). Asked for once, it is known from the next job on.
func position_of(uid: int) -> Variant:
	if _v2 != null and _v2_draw != null and bool(_v2_draw.call("available")):
		var vt := v2_drawn_now()
		if vt < 0.0:
			vt = v2_drawn_tick()
		if vt >= 0.0:
			var p2: Variant = _v2_draw.call("item_position", uid, vt)
			if p2 != null:
				return p2
		if _v2.v1_count() == 0:
			return null
	_watch[uid] = true
	var p: Array = _positions.get(uid, [])
	if p.is_empty() or (p.size() > 5 and bool(p[5])):
		return null
	var path: PackedFloat32Array = p[2]
	var t0: float = p[3]
	var t1: float = p[4]
	var g := 1.0 if t1 <= t0 else clampf((_drawn - t0) / (t1 - t0), 0.0, 1.0)
	if path.is_empty():
		return (p[0] as Vector3) + (p[1] as Vector3) * g
	var o := BeltPaths.path_at(path, g)
	if o.w < 0.5:
		return null
	return (p[0] as Vector3) + Vector3(o.x, o.y, o.z)


## What the shaders draw for a kind now, worked out from its records as belt_path.gdshaderinc does:
## per slot [where (with its lift), cosine of its turn], or null where nothing is drawn (tests).
func drawn(key: int) -> Array:
	if _job_active() or _state.draw == null:
		return []
	return _state.draw.drawn(key, _drawn - _clock_base)


## (--belt-draw-lattice) What the shaders draw of a kind's lattice now (tests).
func drawn_lattice(key: int) -> Array:
	if _job_active() or _state.lattice == null:
		return []
	return _state.lattice.drawn_lattice(key, _drawn - _clock_base)


## (--inserter-handoff) The inserters' takes and puts the jobs found since the last call (Job.hands), oldest
## first: [why (BeltSim.HAND_*), inserter, tick, uid, x, z].
func take_hands() -> Array:
	var h := _hands
	_hands = []
	return h


## The simulation (tests, probes; only while no job runs).
func sim() -> RefCounted:
	return _state.sim


## Whether an item (by unique id) is drawn from here (tests; only while no job runs).
func has_item(uid: int) -> bool:
	return _state.draw != null and _state.draw.has_item(uid)


## The drawn tick an item's record hides from (texel 3 w: an inserter's or F's take), -1 none (tests).
func hide_of(uid: int) -> float:
	if _state.draw != null and _state.draw.has_method("hide_of"):
		return float(_state.draw.hide_of(uid))
	return -1.0


## The drawn tick an item's record shows from (texel 3 w: an inserter's or Z-drop's put), -1 none (tests).
func show_of(uid: int) -> float:
	if _state.draw != null and _state.draw.has_method("show_of"):
		return float(_state.draw.show_of(uid))
	return -1.0



func _bench_report(delta: float) -> void:
	_bench_frames += 1
	if ItemCards.contact_drawn():
		_bench_contact += 1
	_bench_time += delta
	_bench_worst = maxf(_bench_worst, delta)
	if _bench_time < 5.0:
		return
	var vp := get_viewport().get_viewport_rid()
	print("item-bench: %d items, %d kinds, frame %.2f ms avg, %.2f ms worst, %.0f FPS, belt items %.2f ms/frame, worker %.2f ms/job (%d jobs), render cpu %.2f ms, gpu %.2f ms, item contact %d%% of frames" % [
		_count, _cards.kind_count(), _bench_time * 1000.0 / _bench_frames, _bench_worst * 1000.0,
		_bench_frames / _bench_time, _bench_usec / 1000.0 / _bench_frames,
		_bench_worker_usec / 1000.0 / maxi(_bench_jobs, 1), _bench_jobs,
		RenderingServer.viewport_get_measured_render_time_cpu(vp), RenderingServer.viewport_get_measured_render_time_gpu(vp), 100 * _bench_contact / maxi(_bench_frames, 1)])
	_bench_frames = 0
	_bench_contact = 0
	_bench_time = 0.0
	_bench_worst = 0.0
	_bench_usec = 0
	_bench_worker_usec = 0
	_bench_jobs = 0
