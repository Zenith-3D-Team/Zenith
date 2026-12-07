extends RefCounted
## The client's copy of Factorio's belts (docs/BELT-SIM-PLAN.md): a port of tools/belt_sim/sim.py,
## the reference that matches the game item for item (docs/BELT-RULES.md §8), stepped tick by tick
## from what the bridge sends (`bs`: lane meta, lanes read in full, drift checks, belts switched off).
## Runs on a worker thread; nothing here touches the scene.
##
## The rules are sim.py's, in whole 1/256 steps: lanes are the game's transport lines, joined by
## geometry (a lane goes on into the lane whose entry is at its exit; side-loads; splitters) or by
## the next lane the bridge names; each tick lanes are stepped front first (a ring started anywhere,
## the lane in front not stepped yet counting as having moved its step); an item moves its step but
## never closes the gap to the item in front below 64 nor below what it already was; onto a belt of
## another speed by time, rounded down.
##
## For speed it doesn't step items one by one (FFF #176). Lanes are joined into lines: straight runs
## of one speed and direction, each lane the only feeder of the next. A line's items are its front
## position and the gaps behind it; each tick an item moves as far as the item ahead did plus the
## slack of its gap over 64, up to its step, so a line moves by its front alone, and a blocked line
## only shrinks its first loose gap. Lines whose motion is known ahead aren't stepped at all: a line
## flowing freely translates (only its front position changes, worked out when asked), a blocked one
## shrinks one gap, and one that can't move sleeps; each has the tick at which it must be stepped
## again (its front reaches its end, the item ahead could hold it), and changes ahead wake the lines
## behind (each line's back is a promise: where it will be, how fast).
##
## Output (take_changes()): an item's motion only when it changes: its lane and line position at a
## tick and its speed from then (steps a tick, 0 standing), and how far it can go at that speed
## along its straight run before it must change at the latest. The drawing writes one GPU record per
## change (belt_records.gd). Also the items gone and the lanes whose drift check failed (`bre`).

const Switches := preload("res://scripts/switches.gd")

const GAP := 64
const SPLIT_BUFFER := 51  # a splitter input's end lies this far into its outputs
const FAR := -1000000000
const WALK := 4096  # how far ahead (1/256) a line looks for the item in front
const NEVER := 1 << 40
## (handoff) What an inserter's take or put did (out_hand_why): taken off the lane; not looked for, a read
## of the belt's lanes as of that tick or later came first (it took the item off itself); nothing of the
## kind within TAKE_REACH of the hand; put on the lane; already there (a read put it); its lane not known.
const HAND_TAKEN := 0
const HAND_READ := 1
const HAND_NONE := 2
const HAND_PUT := 3
const HAND_HAD := 4
const HAND_NO_LANE := 5
## (handoff) How far (1/256 tile) from the hand an item taken may be: the hand closes on the item, but the
## mod reads its position at its check (up to a tick after the grab with `chase` 2: the hand moved on).
const TAKE_REACH := 160
const TAKE_REACH_SYNC := 192
## (take_first) How many ticks a pick may be stamped after the hand closed (the mod sees it at its check), and
## how long after a take a read that pushed its item back may still be the one that took it.
const TAKE_LEAD := 3
const TAKE_LEAD_SYNC := 5
const RESCUE_WINDOW := 60
## (--belt-take-sync=old) Bug #18 fixes: per-lane l_read in _take_cands, pre-shift rescued snapshot & history,
## multi-tick _may_rescue + empty pc l_seen + forward rescue guard, aligned TAKE_LEAD/TAKE_REACH + feeder back-edge,
## and _take_known outflow check. Off: old behavior.
static var take_sync := not Switches.has("--belt-take-sync=old")
## (--belt-sim-splitter-fix=off): bounded _in_holds TTL, _split_timing count guard, lane_tails SPLIT_OUT
## guard, _rescue/_dead_end splitter guards, and deterministic _split_put toggle latch. Off: old behavior.
static var splitter_fix := Switches.on("--belt-sim-splitter-fix")
## (--belt-sim-same-line-swap=off): fill same-line >1-gap pull vacuums with displaced identical items. Off: old behavior.
static var same_line_swap := Switches.on("--belt-sim-same-line-swap")
## (--belt-sim-pc-splitter-only=off): narrow _apply_check packed mismatch suppression to splitter-fed lines only. Off: 4c8cd970 behavior.
static var pc_splitter_only := Switches.on("--belt-sim-pc-splitter-only")
## (--belt-sim-split-wake-held=off): a splitter input held by a crossing hint (`bs.sx`) or an `sh` hold sleeps only
## until the hold ends (then tries to cross on that tick), not until the next read. Off: asleep until a read woke it.
static var split_wake_held := Switches.on("--belt-sim-split-wake-held")
## (--belt-sim-drop-hold=off): a hand's put (a Z drop: the bridge's `ie` put with no inserter, or belt_items.gd's own
## stand-in) closer than GAP behind the item ahead stands, as the game's does, until it is GAP behind it, and an item it
## lands closer than GAP in front of stands too (held: _step_line's hold rule, the line stepped every tick meanwhile);
## a lane moving as one block kept the short gap, so the dropped item (or its follower) ran ahead of the game's till a
## read came (up to a minute on a quiet loop). Off: as before.
static var drop_hold := Switches.on("--belt-sim-drop-hold")
## (--belt-sim-side-cut=off): a side-loaded item that goes onto a line not stepped yet this tick (the game's update
## order: the side lane first) cuts in ahead of the main lane's items behind the point however close, and they stand
## till GAP behind it (the drop hold's rule), as Factorio 2.1 does (split-desync: 37 of 37 such joins on a real
## server); only an item ahead within GAP still puts it behind. Off: an item up to 61 behind the point (its place
## before its move) also put the side item behind it, or made it wait, so it joined up to 10 ticks after the game's
## and stayed that far behind until a splitter's read. A line stepped already keeps the old rule.
static var side_cut := Switches.on("--belt-sim-side-cut")
## (--belt-sim-walk=on; off by default) A line moves by the game's walk from its front, measured on Factorio 2.1.24
## (docs/BELT-DETERMINISM.md 1), not as a block: the front item moves its step or what its end allows (`rem`: what it
## could not); going back, a gap over GAP closes (rem shrinks), a gap under GAP opens (rem grows, by one step of opening
## for the whole line a tick at most), and each item moves step - rem. So an item put in closer than GAP in front of
## another (a side-load, a hand's put, a priority input, a read) makes that one stand, or go back when the line in front
## is blocked, until they are GAP apart. Only a line with a gap under GAP is stepped differently (item by item, every
## tick); the rest is as before. On, it takes the place of the hold rule everywhere: drop_hold's and side_cut's holds
## and the splitter priority input's (Line.holds) no longer act. Off: the block move with those special cases.
static var gap_walk := Switches.on("--belt-sim-walk", false)
## (--belt-sim-side-rule=on; off by default) A side-loaded item's place as the game's (docs/BELT-DETERMINISM.md 3): from
## the point N level with its lane (one less for the lane further along the main belt), a step on, then GAP behind every
## main item that is ahead of N or that it would land on or in front of; an item behind where it lands is no obstacle.
## It takes the place of side_cut's placement and its margin, and of "up to 61 behind the point is in the way". Off: as before.
static var side_rule := Switches.on("--belt-sim-side-rule", false)
## (--belt-sim-side-limit=on; off by default) A side-loaded item joins up to 63 past its point, as the game; off: 60.
static var side_limit := Switches.on("--belt-sim-side-limit", false)
## (gap_walk, side_rule; testing: tests/belt_sim_replay.gd --walk-age=off) A late read aged by the walk: a gap under GAP
## in the read opens by what the item in front of it moved since (read_age and _side_read_fix), and two items that
## joined a lane since the read keep the gap they have (_side_keep_joined); and every lane's late read is aged as a
## side-load's lanes' are (_side_read_fix), not only those. Off: a late read is aged as one block, as without the walk.
static var walk_age := true
## (--belt-sim-walk-fix=on; off by default) Fixes late-read `wide` ageing on stopped/moving lanes, late inserter puts
## behind slower/stopped items, and late whole-group walk ageing in `_apply_group`.
static var walk_fix := Switches.on("--belt-sim-walk-fix", false)
## (--belt-sim-split-state=on; off: as before) A splitter side's two turns as the game keeps them (measured on 2.1.24,
## docs/BELT-DETERMINISM.md 2): a splitter new to the simulation starts as the game's does when built, rebuilt or
## upgraded (a new unit number): the next item into the right output (half 1), the left input (half 0) first, in place
## of "not known" (which goes left first); the wait rules of split_wake (R4 and the one before it) are not applied; a
## lone crossing between two of the bridge's crossing hints sets both turns (_teach); and a side whose next crossing
## the rules don't settle is marked (split_unpredicted). The stepping order (outputs, then the input whose turn it is)
## and where an item lands (SPLIT_BUFFER, or GAP behind the output's hindmost item, never on its back edge) are as
## before.
static var split_state := Switches.on("--belt-sim-split-state", false)
## (--belt-sim-side-ask=off) A side item's join is told (take_changes' side_ask: its lane and the next) so the client
## asks for them, and a read of a flowing line side-loaded onto puts its items where they flowed to since (none could
## have stood); off: between the read's place and that, the simulation's own kept (a join a step off stayed so till a
## splitter's read).
static var side_ask := Switches.on("--belt-sim-side-ask")
static var side_cut_margin := 1  # (--belt-sim-side-cut-margin=N) how far behind the point an item must be to be cut in ahead of
## (--belt-sim-load-hold=off): holds loaded lanes during initial `ld` fill and unfed frontier lanes
## during `ld` wave so staggered rings don't drain gaps before upstream arrives. Off: old behavior.
static var load_hold := true
const FRONTIER_HOLD_TICKS := 30
var loading_hold := false
var loading_wave := false

## Lane kinds (`lm`).
const STRAIGHT := 1
const CURVE := 2
const UG_VISIBLE := 3
const UG_HIDDEN := 4
const SPLIT_IN := 5
const SPLIT_OUT := 6
const LOADER := 7
const OTHER := 8

## What a lane leading nowhere does with its front item: runs off (gone), stops at its end, or
## follows `oracle` (the replay test: the game's own positions next tick, as sim.py's free mode).
const EDGE_RUN_OFF := 0
const EDGE_STOP := 1
const EDGE_ORACLE := 2

var edge_mode := EDGE_RUN_OFF
## uid -> [lane key, line position] the next tick (EDGE_ORACLE, and splitters' first turn).
var oracle: Dictionary = {}
## Items whose place the oracle gave this tick (not the simulation's): uid -> true.
var given: Dictionary = {}
## Off: no changes are collected (tests).
var emit_changes := true
## On: a lane that led nowhere loaded and now leads on has its line's lanes listed in take_changes()'s
## `mismatch` (to be asked for again: what ran off it meanwhile was guessed). The client sets it.
var ask_on_link := false
## Off: a head item's change says the step it was given and items leaving a line aren't emitted (the
## records as they were; --belt-draw-head-move=off). The rules are the same either way.
var head_move := true
## On: a read never leaves an item past its line's back end (where no lane of the line is: in the game
## such an item is on a feeder still): what the packed run a read moves back, the items it pushes back
## out of its lane and those it spaces out leave past it is carried back onto the feeder's line
## (_carry_back); before, it piled up there, overlapping, held the line behind and was never sent again
## (seen at -62,-26). The client sets it (--belt-sim-read-apply=off: as before). n_past_back (probes):
## items that went instead (no single feeder, no room).
var read_bound := true
const HAND_DEDUP_TTL := 600
var hand_dedup := false:  # (--belt-sim-hand-dedup, G4a)
	set(v):
		hand_dedup = v
		if not v:
			_put_seen.clear()
			_take_seen.clear()
			_hand_dedup_sweep = -1
var _put_seen := {}  # uid -> tick
var _take_seen := {}  # ins -> [tick, src] (0 = ie/take_at, 1 = hsw_take)
var _hand_dedup_sweep := -1
var n_past_back := 0
var n_carried := 0  # (probes) items carried back onto a feeder's line (_carry_back)
const CARRY_HOPS := 8
const MAX_SHIFT_PACKED := 256
## A read takes off only the items the game no longer has between its own (inserters' takes): those
## the line has in the read lane behind or ahead of the read's items go out of the lane that way
## (_rescue), what goes past a back end is carried back up to CARRY_HOPS_CONSERVE lines (a balancer's
## lanes are a line each) and never onto a splitter input nothing feeds (_carry_input). Against
## recordings 89% of the items reads took off were still on the belts (belt_bs_replay --read-probe).
## Off: as before.
var read_conserve := true
const CARRY_HOPS_CONSERVE := 32
## A read's lane at the front of its line (a splitter's input, a lane whose next is another line): the
## items the line had ahead of the read's items that the read hasn't went on in the game (across the
## splitter, into the next lane) where the simulation still held them (an `sh` hold, a crossing a tick
## late): they are carried on into that line (_carry_forward: a splitter's output as its turn says, where
## there is room; the next lane behind its hindmost item) instead of going. Against the every-tick
## recording at -62,-26 such drops were 47% of the items reads took off that the game still had (1,898
## of 4,042 in 600 ticks), and a packed bus never fills a hole again until the lane is read again.
## n_forward / n_forward_gone (probes): carried / gone for want of a next or room. Off: as before.
var read_forward := true
## A read that reaches the simulation after its tick (the bridge's live parts overtaking an update's spooled ones)
## is brought up to the simulation's tick as the line's own items are: a flowing line's (and a mode-2 line's
## flowing tail's) items move on by what the line moved since, and a read older than the lane's newest applied
## one is dropped. Off: as before. n_stale_dropped / n_aged (probes): reads dropped / items moved on.
var read_age := true
var n_stale_dropped := 0
var n_aged := 0
var n_forward := 0
var n_forward_gone := 0
## (belt-tjunction) A late read of a lane at a side-load (a lane of a line whose front side-loads, or a lane
## side-loaded onto) puts each item where the game can have it since the read's tick: between where the read had it
## (stood) and a full step a tick on (flowed), the simulation's own place when that lies between; an item the
## simulation already put through the side-load that could have got there in time stays put, and the target lane
## keeps the side items that joined it after the read's tick (_side_read_fix, _side_keep_joined). Off: read_age as
## before (a read pulled side items back to the side belt's end and aged a waiting lane as if it flowed).
## n_side_kept / n_side_clamped (probes).
var side_read := true
const SIDE_ALL := true
var n_side_kept := 0
var n_side_clamped := 0
var _side_joined := {}  # (side_read) uid -> the tick it went through a side-load
## A read's packed-run shift (_shift_packed) stops at an item outside the lane that the shift would bring
## into it where the read hasn't it: the item stays where the simulation had it (in the game 81% of such
## items were still on the belts, ahead or behind, against the every-tick recording at -62,-26: 814 of the
## 4,042 items reads took off in 600 ticks). Off: it goes, and the run's shift goes on past it, as before.
var shift_keep := true
## A read that finds the lane exactly as the simulation has it (every item at its place, none else) changes
## nothing: skipped (--belt-sim-read-skip-same), its items only noted fresh and a splitter output's holds
## kept, as a full apply would leave them. Off: applied as before, which rebuilt the line and wrote every
## item's record again (half the reads at -62,-26 were such). n_same (probes): reads skipped.
var read_skip_same := true
var n_same := 0
var n_reads_applied := 0
var n_rewrites := 0
var n_rewrites_same := 0
var n_skipped_agreeing := 0
## (--belt-verify-hud) Count rewrites (n_rewrites, n_rewrites_same) for the readout; also counted with
## verify_stats_on. Off with both: a read copies nothing and relinks nothing extra (as before the counters).
var rw_count_on := false
## A read of a lane an inserter's hand took from on its tick (the bridge sends `bs` before `ie` in a tick,
## and the mod sees a pick at its check, up to TAKE_LEAD ticks after the hand closed) used to come before the
## take: it found the item missing behind its own (or the lane empty) and pushed it back out of the lane as one
## the simulation had run on into it (_rescue), so the taken item stood again at the start of the belt and the
## items behind it were pushed back with it; the take then found the lane read and did nothing (owner, K9).
## Now a read first makes the takes queued for its belt up to TAKE_LEAD ticks on, of the items it hasn't on its
## lane (each take's own choice: nearest its hand, of its kind), gone on the take's tick (_takes_first); and a
## take that came after a read as of its tick takes the item that read moved instead (_take_rescued). Items
## behind keep their places and close the gap at their belt's speed. Off: as before.
var take_first := true
## A take is made before the reads of its tick, and of the item the game took (owner, K19: "belt items all of
## a sudden jump around", an inserter taking from a line backed up to its end). The bridge sends an update's lane reads before the tick's hand events, so on
## the take's own tick the reads came first. The read of the lane BEHIND the pickup lane found its items a
## step on (the line closing the hole) and moved the packed run in front with them (_shift_packed), the taken
## item too, across the belt's edge onto the next belt; the pickup lane's own read then found the lane as it
## should be, and the take, finding its belt read and the item no longer on it, did nothing. The item stayed
## (one the game hasn't), the line behind it a gap out, and each later read of that line moved long runs a
## whole gap one way or the other until they agreed again: a quarter tile, dozens of items at once, the
## line's front items past its end. And a take stamped a tick or two after the hand closed (the mod looks at
## a hand that waited long at its belt every 3 or 4 ticks) carries the hand's place that far into its swing,
## a tenth of a tile a tick along the belt: the item nearest it was the neighbour. Now:
##  - what is queued is applied by tick, a tick's takes first, then as it came (_apply_queue): the game's
##    hand took before the bridge read the lanes that tick;
##  - a take takes the item its belt's next read hasn't, when that read has come already (_take_known:
##    the read of the pickup lane as of the take, queued; _qload), the nearest the hand as before otherwise.
## Off (--belt-sim-take-line=off): as before.
var take_line := true
var n_take_known := 0  # (probes) takes made of the item the belt's queued read hasn't (take_line)
## (take_line) lane key -> reads queued and not applied yet: [[tick, items], ...] in the order they came.
var _qload := {}
## A take's item may be looked for in a read of its belt this many ticks after it (the bridge reads an
## inserter's belt when it sees the hand changed: within an update, sometimes the one after).
const TAKE_EVIDENCE := 12
## A take at a belt's front edge, made late (the `ie` pick comes a few ticks after the hand took): the lines
## had run the item on over the edge onto the next belt, so the take didn't look for it there and found
## nothing. The read of the next belt's lane, without it, then put it back at that lane's entry (_rescue: the
## game's hasn't arrived yet), where it stood in for nothing: on the line-end scene (tools/belt_line_end.py,
## seed 1) item 168, taken at tick 102455, lived on for 372 ticks and left six items behind it a gap off. On
## (the default): a take looks for its item that far past its belt's front edge too, as far as the lanes run
## in the ticks since the take (and TAKE_LEAD's slack), on the line that runs on from it (_take_cands); and,
## with take_first, among what a read of the lane ahead moved back to its entry (_take_rescued: the reads came
## an update before the pick).
## Off (--belt-sim-take-edge=off): only on the belt's own lanes, as before.
var take_edge := true
## An underground's hidden lane the bridge sends no next for (`lm` next 0) was linked by geometry like a belt:
## with no entrance at its end it side-loaded onto whatever straight belt ran beside its exit. On s272_out an
## express underground's tunnel (lane 35360348) fed a turbo belt half a tile west (34533394): items the game
## held at the entrance ran 14 tiles down that belt and stood at its end as phantoms, taken back by each read
## of the entrance and let go again (thousands of ticks without one). On (the default): a hidden lane's
## geometric next is only an underground's visible half (an exit's lane, another underground), and it never
## side-loads; with none it leads nowhere, and its entrance ends at its own end (an underground with no exit:
## the game's items stand there, they don't go into the ground). Off (--belt-sim-ug-guard=off): as before.
## A tunnel whose exit the bridge names (`lm` next the exit's key, or minus it when the exit is outside what is
## sent) leads on whether the exit is loaded or not: its items go into the tunnel and stand at its end, or leave
## by the out edge, as the game's do (the dead end held them at the entrance: an exit outside the square, or
## belt_sim_replay's recording, whose next 0 says nothing).
var ug_guard := true
## (ug_guard) The lanes' metas say each tunnel's exit (the bridge's `lm` next): next 0 is an underground with no
## exit, its entrance a dead end. False: lanes made without the bridge's next (tests/belt_sim_replay.gd's
## recordings), where 0 says nothing: no dead end.
var next_named := true
var _takes := {}  # (take_first) unit -> takes queued, not made yet: [seq, tick, item, n left, hx, hy, inserter], by seq
## (take_first) lane index -> what its last read's _rescue moved: [read tick, uids, items, stacks, positions
## in the lane before].
var _rescued := {}
## A read's _rescue puts an item it hasn't back out of its lane, behind or ahead, as one the game's has yet to
## reach or has passed. Past the bridge's hands radius no take event (`ie`) comes, so an item an inserter took
## was "rescued" by every read without it: item 305 on the line-end scene (--hands-radius 4), read at b36 and
## taken there, then b36 and b35 read empty four times, was pushed back into b36 each time, ran on and joined
## the queue's tail for good (phantoms 0.72% -> 7.93%). On (the default): an item is not rescued, it goes, when
## the lane it would be pushed into was read as of this read's tick or later without it (the bridge reads a
## pickup belt and its feeder in one update: the whole update's reads count, whatever order they are applied
## in), or when that place is behind (upstream of) where the bridge last read the item, by more than a gap; and
## an item rescued RESCUE_STRIKES - 1 times with no read listing it in between goes at the next. Off
## (--belt-sim-rescue-seen=off): as before.
var rescue_seen := true
const RESCUE_STRIKES := 3
var n_rescue_denied := 0  # (probes) items a read let go instead of rescuing (rescue_seen)
## (rescue_seen) uid -> [lane key, tick, place in the lane] of the newest read that listed it.
var _seen := {}
## (rescue_seen) uid -> times rescued since a read last listed it.
var _strikes := {}
## (rescue_seen) lane -> the tick of its newest read, applied or queued in the batch being applied (-1 none).
var l_seen := PackedInt64Array()
## (rescue_seen) lane -> the newest tick it was read or checked empty (-1 if never or seen non-empty since).
var l_empty := PackedInt64Array()
const EMPTY_SEEN_TICKS := 120
## (rescue_seen) The tick of the read being applied (_apply_queue's; the sim's tick for a direct apply).
var _read_t := -1
var n_take_read := 0  # (probes) items a read that came first took for a queued take (take_first)
var n_take_rescued := 0  # (probes) items a take took back from a read's _rescue (take_first)
const TURN_FOLLOW := 8  # (_turns_from_read) lanes followed on from a splitter's other output

## The tick the state is at (-1: not started).
var tick := -1
## Lines stepped one tick at a time so far (probes).
var n_line_steps := 0
## Counters (probes): [unused x5, steps every tick, rings, oracle edges]; with `profile`, step_us: time in
## line steps [lines leading out of the square under EDGE_ORACLE (the replay's), all others].
var prof := PackedInt64Array([0, 0, 0, 0, 0, 0, 0, 0])
var profile := false
## Lines stepped next tick, by why: [-, waiting to side-load or split, -, following a slower item, an item
## arrived (a ring), front crossing its exit, other, held by a standing item not 64 away, a gap closing].
var why_tick := PackedInt64Array([0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
## Time (us) step_to() spent relinking, applying queued loads and checks, and stepping.
var us_relink := 0
var us_queue := 0
var us_step := 0
var step_us := PackedInt64Array([0, 0])

# --- lanes (struct of arrays, by index; free indices reused) ---
var _key_idx := {}  # key -> index
var l_key := PackedInt64Array()
var l_kind := PackedInt32Array()
var l_len := PackedInt32Array()
var l_step := PackedInt32Array()
var l_extra := PackedInt32Array()
var l_x0 := PackedInt32Array()  # exit (line position 0)
var l_y0 := PackedInt32Array()
var l_x1 := PackedInt32Array()  # entry (line position length)
var l_y1 := PackedInt32Array()
var l_xm := PackedInt32Array()  # (handoff) its middle (line position length / 2)
var l_ym := PackedInt32Array()
var l_read := PackedInt64Array()  # (handoff) the tick of its newest read applied (-1 none)
var l_load_tick := PackedInt64Array()  # (load_hold) sim tick when the lane was created / recreated (-1 none)
var l_seq := PackedInt64Array()  # when it was set: sim.py's lane order
var l_xnext := PackedInt64Array()  # the bridge's next lane key (0: by geometry)
var l_next := PackedInt32Array()
var l_side := PackedInt32Array()  # the lane it side-loads onto
var l_side_at := PackedInt32Array()
var l_sp0 := PackedInt32Array()  # a splitter input's outputs: its own half's, the other's
var l_sp1 := PackedInt32Array()
var l_off := PackedByteArray()
var l_alive := PackedByteArray()
var l_line := PackedInt32Array()
var l_base := PackedInt32Array()  # its exit's position in its line
var l_run := PackedInt32Array()  # straight run left beyond its exit (-1 not known)
var l_feeders: Array = []  # PackedInt32Array: lanes whose next it is
var l_sideins: Array = []  # PackedInt32Array: lanes side-loading onto it
var _free_lanes := PackedInt32Array()
var _seq := 0
var _entry_grid := {}  # Vector2i (entry // 32) -> PackedInt32Array, in set order
var _side_grid := {}  # Vector2i (entry // 512) -> PackedInt32Array: side-load targets
var _exit_grid := {}  # Vector2i (exit // 1024) -> PackedInt32Array
var _xnext_wait := {}  # key -> PackedInt32Array: lanes naming it as their next
var _units_off := {}  # unit -> true

# --- lines ---
class Line:
	var id := 0
	var alive := true
	var lanes := PackedInt32Array()  # front first
	var base := PackedInt32Array()  # each lane's exit in line positions
	var total := 0
	var s := 8
	var ord := 0
	var off := false
	var uid := PackedInt64Array()  # items, front first
	var itm := PackedInt32Array()
	var stk := PackedInt32Array()
	var gap := PackedInt32Array()  # gap[i]: item i's distance behind item i - 1 (gap[0] unused)
	var f := 0  # the front item's position at tick ft
	var span := 0  # sum of the gaps: back = f + span
	var ft := 0
	var mode := 0  # 0 stepped (or asleep: due -1), 1 flowing (all move s), 2 front standing, gap ck shrinks s a tick
	var ck := 0
	var due := -1  # the tick it must be stepped at
	var lp := 1  # gaps 1 .. lp - 1 are tight (<= 64)
	var lp2_from := 1 << 30  # and gaps lp2_from .. lp2 - 1
	var lp2 := 0
	var bp := 0  # the back item's position before tick bp_tick (set when stepped or given an item)
	var bp_tick := -1
	var arr := 0  # items at the back that arrived this tick, already moved (a ring)
	var arr_tick := -1
	var done_tick := -1
	var rs := PackedInt32Array()  # records: runs of items (start index) ...
	var rv := PackedInt32Array()  # ... and the speed their record has (-1 none)
	var pr_has := false  # the promise to the lines behind: the back at pr_t, moving pr_v a tick
	var pr_pos := 0
	var pr_t := 0
	var pr_v := 0
	## Items a splitter's priority input put in closer than 64 to the one in front: they stand till 64.
	var holds := {}
	## (gap_walk) After a step at w_tick: the opening left for the lines behind it on the same belt this tick.
	var w_grow := 0
	var w_tick := -1
	## (gap_walk) The line may hold a gap under GAP: set where items are put in or read (_insert, _rebuild, _touched),
	## cleared by a step that finds none, so a line of gaps of GAP and more is not scanned at every step.
	var sg := true


## A splitter's state and rules (docs/BELT-RULES.md section 6; sim.py's Splitter). Halves 0 (lines
## 1-2 in, 5-6 out) and 1 (lines 3-4, 7-8); sides 0 (lines 1, 3, 5, 7) and 1. Per side two turns:
## out_turn, the half whose output the next item goes to; in_turn, the half whose input goes first.
## A lane splitter is one side of one: its lines 1 and 2 the inputs (halves 0, 1), 3 and 4 the outputs.
class Splitter:
	var unit := 0
	var ins := PackedInt32Array([-1, -1, -1, -1])  # [half * 2 + side] -> lane
	var outs := PackedInt32Array([-1, -1, -1, -1])
	var out_turn := PackedInt32Array([-1, -1])
	var in_turn := PackedInt32Array([-1, -1])
	## (split_state) Per side: 1 once a crossing hint set its turns (till then they are the reset state, right for a
	## splitter built in view, a guess for one that was there before the client).
	var taught := PackedInt32Array([0, 0])
	var in_prio := -1  # the half an input priority names
	var out_prio := -1
	var filter := 0  # item id
	var crossed := 0
	var node := 0  # its place among the stepping order's nodes
	var done_tick := -1
	var last_extra := -1


var _splitters := {}  # unit -> Splitter

var _lines: Array = []  # Line or null
var _free_lines := PackedInt32Array()
var _uid_line := {}  # uid -> line id
## (turn_id) Each item's number along its run, set when it first comes into a line (_number) and kept while the
## simulation has it: one behind the item ahead of it, so a packed line's items count up from its front, as a
## lattice's slots do (belt_lattice.gd: slot k is item front + k). Its drawn turn comes from it (take_changes() `num`).
var _num := {}  # uid -> number
var _num_next := 0
const NUMS := 1 << 20
var _bucket := {}  # tick -> Array of line ids due
var _heap := PackedInt64Array()
var _cur_t := -1
var _cur_ord := -1
var _in_step := false

var _dirty := {}  # lane index -> true: relink
var _dirty_any := false
var _split_dirty := false
var _order_dirty := false
var _lane_pos := PackedInt32Array()  # each lane's place in the stepping order
var _run_dirty := false
var _pending: Array = []  # [lane, pos in lane, uid, item, stack] from dissolved lines
## Lanes leading out of what the bridge sends (`lm` next -1: the game's next lane isn't sent): lane
## key -> true. While one has no next here its front item is a wall the bridge moves: each `sl` of it
## (set_wall) says which item was its front at that tick and where; up to that tick the line moves on
## at most that far, and the items ahead of that one run off. Between reads, then, the line behind
## stands or flows as the game's did (a packed line standing behind something outside the square
## used to be pulled up to the lane's end).
var _out_keys := {}
## lane key -> [[tick, front uid (0: the lane was empty, everything runs off), its position], ...]
var _walls := {}
## (dead_walls) --belt-sim-dead-walls=on (off by default: as before): a lane that leads nowhere here (no
## next by geometry, none named, not side-loading, not a splitter's input) though the bridge didn't say it
## leads out of what is sent is walled as such a lane is (set_wall) by a read that finds its front item
## where the read before did: the game's front stood there, short of the lane's end, held by an item on a
## belt not sent. Any other read of it takes the walls away (its front runs to its end, EDGE_STOP, as
## before). At -62,-26 the bridge sent a bus's last belts (lm next 0) without the belt they feed: the
## simulation ran the front item up to the lane's end, each read put the packed line back a fraction of a
## gap and the next steps ran it on again, the whole line behind with it (186 drawn items' jumps over half
## a tile a second offline, 39 with this). Off by default: the bridge's own fix of its `lm` next marks
## (/f3d-bs lane_next) covers the cause; this is the client's side of it.
var dead_walls := false
var _dead_last := {}  # (dead_walls) lane key -> [tick, front uid, position] of its last read
const DEAD_KEEP := 4  # (dead_walls) walls a lane not leading out keeps
## Splitter inputs the bridge saw stand as their last read left them (`sh`): lane index -> the tick from
## which their items don't cross into the outputs, until the lane's next read (hold_inputs).
var _in_holds := {}
## (split_wake_held) Splitter inputs whose front item a crossing hint or a timed wait holds: lane index -> the
## tick to try again (asleep there, not until a read wakes them).
var _sp_retry := {}
## (drop_hold) The game's items a hand put (and items found under GAP behind them): uid -> the tick watched from. Each
## is held while under GAP behind the item ahead (reads included: one can bring the item ahead closer), watched
## DROP_HOLD_MAX ticks. Not belt_items.gd's own stand-ins (ids from DROP_OWN_UID0): put when the game's item is
## predicted, not when it is put, a real item can pass the spot meanwhile, and holding it there would be wrong.
var _drop_held := {}
const DROP_HOLD_MAX := 600
const DROP_OWN_UID0 := 1 << 40
## (--belt-verify-predict, belt-predict P3: pred_put_at) Predicted puts' own ids: past any game's (32-bit), below
## DROP_OWN_UID0 (they stand for the game's items: held and holding as theirs). _pred: uid -> [lane key, item, stack,
## predicted tick, put tick (-1 not yet), flags (1 a read has it absent, 2 the game said so again), first absent tick].
const PRED_UID0 := 1 << 36
const PRED_GAP := 64
## (--belt-verify-predict-sv-place, on by default; belt-predict P8) The bridge's check naming the game's item puts it at
## the game's place when ours is off by more than PRED_TOL (with no read of the drop lane nothing else would), and one
## saying nothing was put (pos PRED_SV_NONE from belt_predict.gd) removes the prediction at once; off = P3's: the id
## taken in place, a miss waiting for a read to confirm it.
static var pred_sv_place := Switches.on("--belt-verify-predict-sv-place")
const PRED_SV_NONE := -2
const PRED_HOLD_MAX := 600  # ticks a put waits for room before it is given up (never drawn)
const PRED_TOL := 16  # adopted within this: in place
const PRED_FAR := 128  # adopted within this (plus as far as the lane went since the read)
const PE_PUT := 1  # a: lane position, b: ticks it waited for room
const PE_SAME := 2  # the game's item took its id in place: a: its uid, b: distance
const PE_MOVED := 3  # the same, moved there: a: its uid, b: distance
const PE_LATE := 4  # not put: a read of its lane (a: ticks after the predicted one) or its check (-1) came first
const PE_GONE := 5  # removed or given up: a: PG_*
const PE_ABSENT := 6  # a read after its put hasn't it (kept): a: the read's tick
const PE_LEFT := 7  # off the belts under its own id (ran on, taken, lane dropped)
const PG_ABSENT := 1
const PG_DOUBLE := 2
const PG_NO_LANE := 3
const PG_NO_ROOM := 4
var _pred := {}
var _pred_keep: Array = []
var pred_events := PackedInt64Array()
## (--belt-verify-mach, belt-predict P5 client half: pred_take_at / pred_untake_at) Machine chains' takes. Events (uid is
## the take's tag, an id of the predictor's from PRED_UID0): PE_TAKEN a: the game's item taken, b: its lane position |
## stack << 16 | item << 20; PE_TAKE_NONE a: TN_* why nothing was taken; PE_UNTAKE (uid: the tag) a: the item put back
## (-1 none), b: UT_*. _pred_took: tag -> [uid, item, stack, key, lane pos, neighbour uid (0 none), its lane pos, tick]
## of the takes made, kept PRED_HOLD_MAX ticks for a put back; _pred_cancel: tags whose take is not to be made.
const PE_TAKEN := 8
const PE_TAKE_NONE := 9
const PE_UNTAKE := 10
const TN_EMPTY := 1  # no item of its kind on the lane
const TN_READ := 2  # a read of the lane as of that tick or later came first (it has the game's take)
const TN_NO_LANE := 3
const TN_CANCEL := 4  # cancelled (pred_take_cancel: the inserter's own `ie` events came)
const TN_UNSURE := 5  # the rule's item can't be told from the simulation's state: nothing taken till the check names it
const UT_NONE := 0  # nothing to put back (unknown tag, or on the belts again: a read put it back)
const UT_IN_PLACE := 1  # the named item, still drawn within a slot of where ours would be, took our item's id there
const UT_MOVED := 2  # ours put back where it would now be, the named one taken
const UT_BACK := 3  # ours put back, nothing named to take
const TAKE_SLACK := 4  # (put back in place: the named item within PRED_GAP + this of ours)
## (--belt-verify-mach-rule=old) The first rule, kept to compare: on a packed lane the 4th from the front, else the
## front one (wrong in a third of takes at station M: docs/BELT-DETERMINISM.md section 10).
var take_rule_old := false
const TAKE_DEEP := 4
var _pred_took := {}
var _pred_cancel := {}
var hold_inputs := true
const HOLD_TTL := 16
## split_wake: a splitter side that let an item through a tick or two ago (three, while its other output
## moves) is awake in the game and takes its turn before the belts that start moving this tick: an
## output that stood last tick and has room only once its items moved on this tick takes nothing from
## it then (docs/BELT-RULES.md section 6). _ob1/_ob2: each splitter output's hindmost item's position
## in it at the end of the tick before and the one before that (-1: none); _side_x: unit * 2 + side ->
## the tick an item last crossed there.
var split_wake := true
## split_wake_r4 (the default under split_wake; false: the rule above): the output stood last tick and is
## full at its back, and either the input that crossed last moved last tick and crossed less than 64 + its step
## of travel ago, or the other output moved last tick and moves now and a crossing was 3 ticks ago or less.
## _ib1/_ib2: each splitter input's line's front and back where they are, as _ob1/_ob2; _side_in: unit * 2 +
## side -> the input half that last crossed there.
var split_wake_r4 := true
var _ob1 := {}
var _ob2 := {}
var _ib1 := {}
var _ib2 := {}
var _side_x := {}
var _side_in := {}
var n_woke := 0  # (probes) crossings split_wake held back
var n_drop_hold := 0
var n_side_cut := 0
var n_side_ask := 0
var n_side_read := 0
var n_side_read_wide := 0
var n_side_keep_joined := 0
var n_load_hold := 0
## split_hints (--belt-sim-split-hints=off): whether the game lets a waiting splitter item cross on the tick its
## output restarts or one later is its hidden update order (docs/BELT-RULES.md section 6). The bridge's crossing
## hints (`bs.sx`, /f3d-bs crossings hints) say, for a splitter side whose output changed, which item was at each
## input's front and which came into each output last at a tick; they arrive before the client steps to that tick
## (step_to never passes the newest update). An item a queued hint (at the crossing's tick or later) still has at
## an input's front doesn't cross yet; one a hint has as an output's last item crosses into that output. Nothing
## is loaded into the lanes (no `sl`): the simulation stays its own. _sx: unit * 2 + side -> [tick, out0, out1,
## in0, in1] * n, by tick (0: no item); the ones before the simulation's tick dropped as more come.
var split_hints := true
var _sx := {}
var _sx_sweep := -1
const SX_STRIDE := 5
## (split_state) Why a splitter side's next crossing is not settled by the rules (split_unpredicted's bits):
## UNPRED_PRIO an output priority whose priority output had no room (which item goes to the other output, and when,
## is a guess: _fallback_ok); UNPRED_WAITED an item crossed into an output that stood full the tick before, or found
## no room (whether the game lets it cross on the tick its output moves on or one later is its update order: what
## split_wake's rules guessed at); UNPRED_EMPTY this side is fed by a line an item was put onto while it was empty
## (the game then sometimes moves the item two steps that tick, so it may get here a step early); UNPRED_ASSUMED its
## turns are the reset state, never set by a hint. The first two last UNPRED_TTL ticks, the third until the item has
## had time to get here.
const UNPRED_PRIO := 1
const UNPRED_WAITED := 2
const UNPRED_EMPTY := 4
const UNPRED_ASSUMED := 8
const UNPRED_TTL := 16
## (split_state; replays) In the replay's oracle mode too a new splitter starts in the reset state (a recording that
## starts when its splitters are built), instead of taking its first turns from the game.
var split_reset := false
var split_quiet := false:
	set(v):
		if v == split_quiet:
			return
		split_quiet = v
		if not v:
			_clear_split_quiet()
var _sq := {}  # unit * 2 + side -> [settled: bool, hints: int, last_hint_t: int, settled_at: int, ask_until: int]
var _sq_chk := {}  # unit * 2 + side -> Array of [t: int, o0: PackedInt64Array, o1: PackedInt64Array, in0: int, in1: int]
var n_sq_hints := 0
var n_sq_settled_ev := 0
var n_sq_verified_ok := 0
var n_sq_mismatch := 0
var n_sq_bre := 0
var _unpred := {}  # unit * 2 + side -> PackedInt64Array [PRIO until this tick, WAITED, EMPTY, count, count, count]
## (split_state) The bridge's hints as _teach reads them: unit * 2 + side -> [tick, outs of half 0, outs of half 1,
## in0, in1, the tick of the hints before, their output uids (a set), their in0, in1, taught already]; _sxq: the lone
## crossings read from hints a later one has followed, [tick, uid, output half, input half or -1] * n by tick.
var _sxg := {}
var _sxq := {}
var _sxp_in := {}  # (split_state) unit * 2 + side -> [tick, uid, half]: a packed row's lone front that crossed
var n_taught := 0  # (probes) lone crossings read from hints
var n_taught_changed := 0  # (probes) those that changed a turn the simulation had
var n_hint_held := 0  # (probes) crossings held back as a hint has the item at its input's front
var n_hint_steered := 0  # (probes) crossings sent to the output a hint has the item on
## split_packed (--belt-sim-split-packed=off: as before): the bridge's packed rows (`bs.sx` with out0 -1, /f3d-bs
## sx_packed) for a side that goes without hints (packed with one kind, or over the bridge's hint budget): the items at
## its inputs' fronts don't cross until a later row names another front, the old one held to the row's since (the
## last tick the bridge had it there); `sh` holds give way to them. _sxp: unit * 2 + side -> [heard, open0, open1,
## (uid, until) * n]; a side not heard from for SXP_TTL ticks goes by the rules again.
var _sxp := {}
var split_packed := true:
	set(v):
		split_packed = v
		if not v:
			_sxp.clear()  # (turned on again later: no stale holds)
var _sxp_sweep := -1
const SXP_TTL := 1800
const SXP_RETRY := 60
const SXP_OPEN := 1 << 60
var n_packed_held := 0  # (probes) crossings a packed row held back
var n_packed_rows := 0  # (probes) packed rows taken
## split_reconcile (--belt-sim-split-reconcile=off): a read (`sl`) of a splitter's input or output lane that
## differs from the simulation only by when items crossed (the reads of the splitter's other lanes in the same
## batch, or the hints, have them across) or by a lane's lag isn't applied (_split_timing). Off: applied as before.
var split_reconcile := true
var split_pack_fix := false
var packed_stabilize := false
var _batch_reads := {}
var n_reconciled := 0  # (probes) splitter reads left unapplied as only the crossings' timing differed
## (split_reconcile) The batch being applied's reads of splitter lanes: uid -> [lane key, the read's tick].
var _sx_batch := {}
var n_held := 0  # (probes) crossings held back
var _queue: Dictionary = {}  # tick -> Array of [tick, seq, kind, data] (by the tick they apply at: see _apply_queue)
var _qseq := 0
## Items a read set this tick: another read at the same tick doesn't move them (_shift_packed).
var _fresh := {}
var _fresh_tick := -1
## How far packed items' gaps may be over 64 and still shift with their line.
const PACK_SLACK := 8
var n_shifted := 0  # (probes) items moved with a read of a lane beside them
## (probes, belt_bs_replay --read-probe) each lane read's items against where the simulation had them just
## before it: key -> [items, exact, same line elsewhere, on another line, not simulated, reads].
var probe_reads := false
var read_probe := {}
## (probes) items a read took off: name -> count (dropped in the read's lane ahead of / behind / between the
## read's items in the line's order, or with none of them in the line; crowded; between; past the back).
var gone_probe := {}
var drop_log: Array = []  # (probes) [tick, uid, lane key, why] of the items a read took off

# --- output ---
var out_uid := PackedInt64Array()
var out_item := PackedInt32Array()
var out_stack := PackedInt32Array()
var out_key := PackedInt64Array()
var out_pos := PackedInt32Array()
var out_tick := PackedInt64Array()
var out_speed := PackedInt32Array()
var out_reach := PackedInt32Array()
var out_run := PackedInt32Array()
var out_num := PackedInt64Array()  # (turn_id) the item's number (_num; -1 none)
var out_gone := PackedInt64Array()
var out_gone_tick := PackedInt64Array()  # the tick it went on
var out_gone_at := PackedInt32Array()  # the changes before it (in out_uid): the order of the two
var out_gone_why := PackedInt32Array()  # (--belt-verify-keep) 1: a take the game made (_take_one, take_item); 0: the simulation's own
var out_mismatch := PackedInt64Array()
var out_side_ask := PackedInt64Array()  # (side_ask) lanes a side item just joined, and the lane after: asked for (`bre`)
var out_split_ask := PackedInt64Array()  # (split_quiet) splitter lane keys to ask for (`bre`) on verification mismatch
var out_mismatch_n := PackedInt32Array()  # per mismatch: 1 the count differed (or a lane linked up), 0 places or ids only
## Counts the relinks that worked links out again (the reline-only ones, switched belts, leave next_of as it
## was): the drawing (belt_items.gd's later queue) tries its held changes again when it moves.
var links_ver := 0
## (handoff: take_at, put_at) What each inserter's take or put did, in the order applied: the item's uid
## (0: none), the event's tick, the inserter, the lane and the item's line position on it (as of the tick
## applied), and what happened (HAND_*).
var out_hand_uid := PackedInt64Array()
var out_hand_tick := PackedInt64Array()
var out_hand_ins := PackedInt64Array()
var out_hand_key := PackedInt64Array()
var out_hand_pos := PackedInt32Array()
var out_hand_why := PackedInt32Array()
## (probes) Takes and puts by what happened (HAND_*).
var n_hand := PackedInt64Array([0, 0, 0, 0, 0, 0])

# Scratch for a step's movement runs.
var _seg_i := PackedInt32Array()
var _seg_v := PackedInt32Array()


# ======================================================================== API

## A lane (`lm`): key = belt unit * 8 + line index. p0, pm, p1: its exit, middle and entry on the
## map (1/256 tile). next_key: the lane items go on into, when the bridge says (0: by geometry).
func set_lane(key: int, kind: int, length: int, step: int, p0: Vector2i, pm: Vector2i, p1: Vector2i,
		extra: int, next_key: int = 0) -> void:
	_marking = "set_lane"
	var i: int = _key_idx.get(key, -1)
	if i >= 0:
		l_xm[i] = pm.x
		l_ym[i] = pm.y
		if l_kind[i] == kind and l_len[i] == length and l_step[i] == step and l_x0[i] == p0.x \
				and l_y0[i] == p0.y and l_x1[i] == p1.x and l_y1[i] == p1.y and l_extra[i] == extra \
				and l_xnext[i] == next_key:
			return
		_marking = "set_lane changed k%d n%d" % [int(l_kind[i] != kind), int(l_xnext[i] != next_key)]
		_vmark(key, tick)
		_mark_near(i)
		_grid_remove(i)
	else:
		_marking = "set_lane new"
		i = _new_lane()
		_key_idx[key] = i
		l_key[i] = key
		l_seq[i] = _seq
		_seq += 1
		l_line[i] = -1
		l_next[i] = -1
		l_side[i] = -1
		l_sp0[i] = -1
		l_sp1[i] = -1
		l_read[i] = -1
		l_seen[i] = -1
		l_empty[i] = -1
		l_feeders[i] = PackedInt32Array()
		l_sideins[i] = PackedInt32Array()
		var w: Variant = _xnext_wait.get(key)
		if w != null:
			for j in w:
				_mark(j)
	l_kind[i] = kind
	l_len[i] = length
	l_step[i] = step
	l_extra[i] = extra
	l_x0[i] = p0.x
	l_y0[i] = p0.y
	l_x1[i] = p1.x
	l_y1[i] = p1.y
	l_xm[i] = pm.x
	l_ym[i] = pm.y
	if l_xnext[i] != next_key:
		_wait_remove(i)
		l_xnext[i] = next_key
		if next_key != 0:
			var lst: PackedInt32Array = _xnext_wait.get(next_key, PackedInt32Array())
			lst.append(i)
			_xnext_wait[next_key] = lst
	l_off[i] = 1 if _units_off.has(_unit(key)) else 0
	if l_alive[i] == 0:
		l_load_tick[i] = tick
	l_alive[i] = 1
	_grid_add(i)
	_mark_near(i)


## A lane's meta as of `at_tick` (the tick of its first read in the same update): set_lane() and
## set_out_edge() then, in the queue's order. A lane that comes with the update leads nothing on before
## its first read: set at once, the line behind it moved on into it, empty, from wherever the
## simulation stood till its read (seen at -62,-26: a standing line ran on three ticks into lanes loaded
## ahead of it and its read moved it all back, past its back end).
func set_lane_at(at_tick: int, key: int, kind: int, length: int, step: int, p0: Vector2i, pm: Vector2i, p1: Vector2i,
		extra: int, next_key: int, out_edge: bool) -> void:
	if out_edge:
		set_out_edge(key, true)  # (now too: the walls the same update gives it are kept)
	if at_tick <= tick:
		set_lane(key, kind, length, step, p0, pm, p1, extra, next_key)
		set_out_edge(key, out_edge)
		return
	_enqueue(at_tick, 3, [key, kind, length, step, p0, pm, p1, extra, next_key, out_edge])


## The lane is no longer sent: its items go.
func drop_lane(key: int) -> void:
	_marking = "drop_lane"
	var i: int = _key_idx.get(key, -1)
	if i < 0:
		return
	_mark_near(i)
	_dissolve_line(l_line[i])
	# Its items (now pending) go.
	var keep: Array = []
	for p in _pending:
		if p[0] == i:
			_uid_line.erase(p[2])
			_gone(p[2])
		else:
			keep.append(p)
	_pending = keep
	_grid_remove(i)
	_wait_remove(i)
	_unlink(i)
	_out_keys.erase(key)
	_walls.erase(key)
	_dead_last.erase(key)
	_in_holds.erase(i)
	_sp_retry.erase(i)
	_rescued.erase(i)
	_qload.erase(key)
	if split_quiet and (l_kind[i] == SPLIT_IN or l_kind[i] == SPLIT_OUT):
		# (split_quiet) A splitter's lane gone: the splitters rebuilt at the next relink (its settled state with it).
		# Off: as before (no relink of its own).
		_split_dirty = true
		_dirty_any = true
	l_alive[i] = 0
	l_load_tick[i] = -1
	_key_idx.erase(key)
	_free_lanes.append(i)
	_dirty.erase(i)


## The lane's items are exactly these at `tick` (`sl`: [uid, item, pos, stack] * n, front first).
func load_lane(key: int, at_tick: int, items: PackedInt64Array) -> void:
	if take_line:
		var ql: Array = _qload.get(key, [])
		ql.append([at_tick, items])
		_qload[key] = ql
	_enqueue(at_tick, 0, [key, items])


## A drift check (`pc`): at `tick` the game had `count` items, front and back at those positions
## (and for a packed lane, `pu`, the front and back items' unique ids: 0 when not given).
func check_lane(key: int, at_tick: int, count: int, front: int, back: int, front_uid := 0, back_uid := 0) -> void:
	_enqueue(at_tick, 1, [key, count, front, back, front_uid, back_uid])


## A lane leads out of what is sent (`lm` next -1), or no longer does.
func set_out_edge(key: int, on: bool) -> void:
	if on:
		_out_keys[key] = true
	elif _out_keys.erase(key):
		_walls.erase(key)


## A lane leading out: at `at_tick` its front item was `uid` (0: none) at line position `pos` (the
## lane's `sl`, set as its items are handled, before stepping to that tick).
func set_wall(key: int, at_tick: int, uid: int, pos: int) -> void:
	var out := _out_keys.has(key)
	if not out:
		if not dead_walls:
			return
		# (dead_walls) A read finding the front where the read before did walls it; any other, none.
		var last: Array = _dead_last.get(key, [])
		_dead_last[key] = [at_tick, uid, pos]
		if uid == 0 or last.is_empty() or int(last[1]) != uid or int(last[2]) != pos:
			if _walls.erase(key) and _dead_end(key):
				var i0: int = _key_idx.get(key, -1)
				if l_line[i0] >= 0 and _lines[l_line[i0]] != null:
					_wake(_lines[l_line[i0]])
			return
	var w: Array = _walls.get(key, [])
	var j := w.size()
	while j > 0 and int(w[j - 1][0]) > at_tick:
		j -= 1
	if j > 0 and int(w[j - 1][0]) == at_tick:
		w[j - 1] = [at_tick, uid, pos]
	else:
		w.insert(j, [at_tick, uid, pos])
	if not out and w.size() > DEAD_KEEP:
		w.remove_at(0)
	_walls[key] = w
	if not out and not _dead_end(key):
		return
	var i: int = _key_idx.get(key, -1)
	if i >= 0 and l_line[i] >= 0 and _lines[l_line[i]] != null:
		_wake(_lines[l_line[i]])


## (dead_walls) Whether a lane the bridge didn't say leads out leads nowhere here: walled by its reads.
func _dead_end(key: int) -> bool:
	if not dead_walls:
		return false
	var i: int = _key_idx.get(key, -1)
	return i >= 0 and l_next[i] < 0 and l_side[i] < 0 and l_xnext[i] == 0 and l_kind[i] != SPLIT_IN \
		and (not splitter_fix or l_kind[i] != SPLIT_OUT) and l_kind[i] != UG_HIDDEN and not _ug_back_half(i)


## Whether a lane's front follows its walls (set_wall): one leading out of what is sent, or (dead_walls)
## one leading nowhere here that a read walled.
func _walled(key: int) -> bool:
	return (not _out_keys.is_empty() and _out_keys.has(key)) or (dead_walls and not _walls.is_empty() and _walls.has(key)
		and _dead_end(key))


## The wall in effect stepping to tick t: the first at or after t, else the last (it holds); older
## ones go. null: none.
func _wall_at(key: int, t: int) -> Variant:
	var w: Variant = _walls.get(key)
	if w == null or (w as Array).is_empty():
		return null
	var a: Array = w
	while a.size() > 1 and int(a[1][0]) <= t:
		a.pop_front()
	if int(a[0][0]) >= t or a.size() == 1:
		return a[0]
	return a[1]


## Whether no wall comes after tick t (the line can stand still at its wall).
func _wall_settled(key: int, t: int) -> bool:
	var w: Variant = _walls.get(key)
	return w == null or (w as Array).is_empty() or int((w as Array)[(w as Array).size() - 1][0]) <= t


## A belt switched off (1) or on (0) by the circuit network: a wall, its items and those behind stand.
func set_off(unit: int, off: bool, at_tick: int = -1) -> void:
	_enqueue(at_tick if at_tick >= 0 else tick, 2, [unit, off])


## Holds loaded lanes still during initial `ld` fill (`hold_all`) and holds unfed frontier lanes
## during `ld` wave (`wave`) for up to `FRONTIER_HOLD_TICKS` while upstream rings arrive.
func set_load_state(hold_all: bool, wave: bool) -> void:
	var was_hold := loading_hold
	var was_any := loading_hold or loading_wave
	loading_hold = hold_all
	loading_wave = wave
	if (was_hold and not loading_hold) or (was_any and not (loading_hold or loading_wave)):
		for L: Line in _lines:
			if L != null and L.alive and not L.uid.is_empty():
				_wake(L)


## Steps every line up to `to_tick`, applying what was queued at each tick on the way.
## `sh`: at `at_tick` the bridge found splitter input `key` as its last read left it (`items`, kept by
## the caller; empty: not known). The lane is put back as that read had it where the simulation has it
## otherwise, and from then on its items don't cross into the outputs until its next read: the game's
## own update order holds a backed-up balancer's input a tick or more where the rules let it go
## (docs/BELT-RULES.md section 6), and a watched lane is sent again only when the game's changes.
func hold_input(key: int, at_tick: int, items := PackedInt64Array()) -> void:
	if hold_inputs:
		_enqueue(at_tick, 4, [key, items])


func step_to(to_tick: int) -> void:
	if tick < 0:
		tick = to_tick
		for i in l_key.size():
			if l_alive[i] == 1 and l_load_tick[i] < 0:
				l_load_tick[i] = tick
		_apply_queue(tick)
		_relink()
		return
	var c0 := Time.get_ticks_usec()
	_apply_queue(tick)
	us_queue += Time.get_ticks_usec() - c0
	while tick < to_tick:
		c0 = Time.get_ticks_usec()
		_step_tick()
		var c1 := Time.get_ticks_usec()
		us_step += c1 - c0
		_apply_queue(tick)
		us_queue += Time.get_ticks_usec() - c1
		if split_quiet and not _sq_chk.is_empty():
			_check_sq_hints(tick)
	c0 = Time.get_ticks_usec()
	_relink()
	us_relink += Time.get_ticks_usec() - c0


## Jumps to `to_tick` without stepping (a client too far behind to catch up: its items stand where
## they are until their lanes are loaded again); what was queued on the way is applied as it was.
func skip_to(to_tick: int) -> void:
	if tick < 0 or to_tick <= tick:
		step_to(to_tick)
		return
	_relink()
	for L in _lines:
		if L == null:
			continue
		_materialize(L, tick)
		L.mode = 0
		L.ft = to_tick
		L.due = -1
		if not L.uid.is_empty():
			_rec_set_range(L, 0, L.uid.size(), -1)
	_bucket.clear()
	if verify_hand and not _hsw_swings.is_empty():
		for unit_k: int in _hsw_swings.keys():
			var sw_d: Dictionary = _hsw_swings[unit_k]
			if to_tick - int(sw_d["land_tick"]) >= HAND_HOLD_MAX:
				_hsw_swings.erase(unit_k)
	tick = to_tick
	_apply_queue(tick)
	for L in _lines:
		if L != null and not L.uid.is_empty():
			L.pr_t = tick
			L.pr_v = 0
			_set_due(L, tick + 1)


## Puts an item on a lane now (at line position `pos` of that lane), taking it from wherever it is.
func put_item(key: int, uid: int, item: int, stack: int, pos: int) -> void:
	_vmark(key, tick)
	if _uid_line.has(uid):
		take_item(uid, false)
	_relink()
	var i: int = _key_idx.get(key, -1)
	if i < 0:
		return
	var L: Line = _lines[l_line[i]]
	_materialize(L, tick)
	_insert(L, l_base[i] + pos, uid, item, stack, -1)
	_touched(L, tick)


## Takes an item off the belts now.
func take_item(uid: int, gone := true) -> void:
	var id: int = _uid_line.get(uid, -1)
	if id < 0:
		return
	_relink()
	id = _uid_line.get(uid, -1)
	if id < 0:
		return
	var L: Line = _lines[id]
	_materialize(L, tick)
	_vmark_line(L.id, tick)
	var j := L.uid.find(uid)
	if j >= 0:
		_remove_at(L, j)
	_uid_line.erase(uid)
	L.holds.erase(uid)
	if gone:
		_gone(uid, 1)
	_touched(L, tick)


## (--inserter-handoff) An inserter's hand took from belt `unit` on `at_tick` (the bridge's `ie` picked):
## the `n` items (counting stacks) of kind `item` (0: any) nearest the hand at (hx, hy) (map position, 1/256
## tile) on the belt's lanes, within TAKE_REACH, go then (gone on that tick: the drawing takes them off as
## the hand closes). Not when a read of one of its lanes as of that tick or later came first (the read
## took it off already). Advisory: the lane reads after it correct a wrong guess (an item taken that the
## game still has comes back with the read, the one the game took goes).
func take_at(at_tick: int, unit: int, item: int, n: int, hx: int, hy: int, inserter: int, unc := 0) -> void:
	if take_first:
		var list: Array = _takes.get(unit, [])
		list.append([_qseq, at_tick, item, n, hx, hy, inserter, unc])
		_takes[unit] = list
	_enqueue(at_tick, 5, [unit, item, n, hx, hy, inserter, unc])


## (--inserter-handoff) An inserter put item `uid` (the bridge found it on the lane after the drop) on lane
## `key` at line position `pos` on `at_tick`: on the lane then, unless the simulation has it already.
func put_at(at_tick: int, key: int, uid: int, item: int, stack: int, pos: int, inserter: int) -> void:
	_enqueue(at_tick, 6, [key, uid, item, stack, pos, inserter])


## (--belt-drop-sim) Item `uid` off the belts on `at_tick` (gone then): a Z drop's own item (belt_items.gd), put in
## the simulation at once, leaving it on the tick the game's item, told by the bridge, comes onto the belt.
func take_uid_at(at_tick: int, uid: int) -> void:
	_enqueue(at_tick, 7, [uid])


# ---------------------------------------------------------------- (--belt-verify-predict) predicted puts, belt-predict P3

## A source's (a drill's) predicted put (belt_predict.gd, from the bridge's `ss`): item `uid` (PRED_UID0 on, our own)
## onto lane `key` at line position `pos` (where the game's item is at the read of `at_tick`) on `at_tick`, by the
## game's put rules (_pred_put): an item within PRED_GAP in front of the spot puts it PRED_GAP behind that item (on to
## the lane's first free place), the item behind squeezed (drop_hold); no room on the lane: no put, tried each tick,
## put the first tick with room. Not made when a read of the lane as of that tick or later came first (the read has
## the game's item). The game's item takes its place (_pred_swap: its id, not its place) when a read of its lane
## (_pred_read) or the bridge's check (pred_sv_at) names it.
func pred_put_at(at_tick: int, key: int, uid: int, item: int, stack: int, pos: int) -> void:
	_pred[uid] = PackedInt64Array([key, item, stack, at_tick, -1, 0, -1])
	_enqueue(at_tick, 8, [key, uid, item, stack, pos, at_tick])


## The bridge's check (`sv`) of predicted put `uid`, on `at_tick`: `guid` the game's new item (0: none put, a miss), at
## `gpos`. Not put yet: the prediction is dropped (the game's item, if any, comes by its read). Put: the game's item
## takes its id; none: the game confirms it absent once (gone when a read of its lane confirms it too).
func pred_sv_at(at_tick: int, uid: int, guid: int, gpos: int) -> void:
	_enqueue(at_tick, 9, [uid, guid, gpos])


## The predicted puts' events since the last call, PRED_EV ints each: [uid, kind (PE_*), tick, a, b]; a predicted item
## no longer on the belts under its own id (run on, taken, its lane dropped) is told once (PE_LEFT) and forgotten.
func pred_take_events() -> PackedInt64Array:
	for u: int in _pred.keys():
		var e: PackedInt64Array = _pred[u]
		if e[4] >= 0 and not _uid_line.has(u):
			_pred.erase(u)
			_pred_ev(u, PE_LEFT, tick, 0, 0)
	if not _pred_took.is_empty():
		for g: int in _pred_took.keys():
			if tick - int(_pred_took[g][7]) > PRED_HOLD_MAX:
				_pred_took.erase(g)
	var out := pred_events
	pred_events = PackedInt64Array()
	return out


## Predicted puts known (made or waiting).
func pred_count() -> int:
	return _pred.size()


func _pred_ev(uid: int, kind: int, t: int, a: int, b: int) -> void:
	pred_events.append_array(PackedInt64Array([uid, kind, t, a, b]))


## (kind 8) A predicted put due: the game's rules on this lane now (see pred_put_at). `want` its predicted tick.
func _pred_put(at: int, key: int, uid: int, item: int, stack: int, pos: int, want: int) -> void:
	var e: Variant = _pred.get(uid)
	if e == null:
		return
	_relink()
	var i: int = _key_idx.get(key, -1)
	if i < 0 or l_alive[i] == 0 or l_line[i] < 0 or _lines[l_line[i]] == null:
		_pred.erase(uid)
		_pred_ev(uid, PE_GONE, tick, PG_NO_LANE, 0)
		return
	if l_read[i] >= at:
		# (A read of its lane as of this tick or later came first: it has the game's item where the game put it.)
		_pred.erase(uid)
		_pred_ev(uid, PE_LATE, tick, l_read[i] - want, 0)
		return
	var L: Line = _lines[l_line[i]]
	_materialize(L, tick)
	var p := clampi(pos - maxi(0, tick - at) * l_step[i], 0, maxi(l_len[i] - 1, 0))
	var lo := l_base[i]
	var lp := lo + p
	var x := L.f
	for j in L.uid.size():
		if j > 0:
			x += L.gap[j]
		if x <= lp:
			if lp - x < PRED_GAP and L.uid[j] != uid:
				lp = x + PRED_GAP  # (taken: behind the item in front, and on past any it now reaches)
		else:
			break
	if lp >= lo + l_len[i]:
		# (No room on the lane: the drill waits, its put the first tick with room.)
		if tick - want >= PRED_HOLD_MAX:
			_pred.erase(uid)
			_pred_ev(uid, PE_GONE, tick, PG_NO_ROOM, 0)
			return
		_enqueue(tick + 1, 8, [key, uid, item, stack, p, want])
		return
	put_item(key, uid, item, stack, lp - lo)
	var e2: PackedInt64Array = e
	e2[4] = tick
	_pred[uid] = e2
	# (belt-all) With the walk on, the walk makes the item behind stand (as for hands' puts and side cuts): no hold.
	if drop_hold and not gap_walk:
		_hold_drop(uid)
	_pred_ev(uid, PE_PUT, tick, lp - lo, tick - want)


## Item `prov` (a predicted put on the belts) becomes the game's `guid` where it is: same place, line and number.
func _pred_swap(prov: int, guid: int) -> void:
	var id: int = _uid_line.get(prov, -1)
	if id < 0 or _lines[id] == null:
		return
	var L: Line = _lines[id]
	_materialize(L, tick)
	var j := L.uid.find(prov)
	if j < 0:
		return
	var x := L.f
	for k in range(1, j + 1):
		x += L.gap[k]
	var item := L.itm[j]
	var stack := L.stk[j]
	var held := L.holds.has(prov)
	var n: int = _num.get(prov, -1)
	var dh: Variant = _drop_held.get(prov)
	_remove_at(L, j)
	_uid_line.erase(prov)
	L.holds.erase(prov)
	_drop_held.erase(prov)
	# (belt-all) An id change, not a drop: why 1, so --belt-verify-keep never draws the old id on beside the new.
	_gone(prov, 1)
	_pred.erase(prov)
	if n >= 0:
		_set_num(guid, n)
	_insert(L, x, guid, item, stack, -1)
	if held:
		L.holds[guid] = true
	if dh != null:
		_drop_held[guid] = dh
	_touched(L, tick)


## (kind 0, before _apply_load) A read of lane `key` on tick `t`: each predicted item on the lane takes the id of the
## game's new item of its kind nearest it (one no simulated item has, within PRED_FAR and as far as items went since
## the read): in place (PE_SAME, within PRED_TOL) or moved to the game's place by the read (PE_MOVED). One the read
## hasn't is kept through the read (taken off and put back after it, unseen: _pred_after_read) if the read is older
## than its put; else the read says it absent (PE_ABSENT), and it goes only when the game says so again (the check's
## miss, or a second read).
func _pred_read(key: int, t: int, items: PackedInt64Array) -> void:
	_relink()
	var i: int = _key_idx.get(key, -1)
	if i < 0 or l_line[i] < 0 or _lines[l_line[i]] == null:
		return
	var L: Line = _lines[l_line[i]]
	_materialize(L, tick)
	var lo := l_base[i]
	var hi := lo + l_len[i]
	var provs: Array = []
	var x := L.f
	for j in L.uid.size():
		if j > 0:
			x += L.gap[j]
		if x < lo:
			continue
		if x >= hi:
			break
		if L.uid[j] >= PRED_UID0 and _pred.has(L.uid[j]):
			provs.append([L.uid[j], x - lo, L.itm[j], L.stk[j]])
	if provs.is_empty():
		return
	var shift := maxi(0, tick - t) * l_step[i]
	var used := {}
	var nr := items.size() / 4
	for pv: Array in provs:
		var u: int = pv[0]
		var pp: int = pv[1]
		var best := -1
		var bd := 1 << 30
		for m in nr:
			var ru := int(items[m * 4])
			if used.has(m) or ru >= PRED_UID0 or int(items[m * 4 + 1]) != int(pv[2]) or _uid_line.has(ru):
				continue
			var rp := int(items[m * 4 + 2])
			var d := mini(absi(rp - pp), absi(rp - shift - pp))
			if d < bd:
				bd = d
				best = m
		if best >= 0 and bd <= PRED_FAR + shift:
			used[best] = true
			_pred_swap(u, int(items[best * 4]))
			_pred_ev(u, PE_SAME if bd <= PRED_TOL else PE_MOVED, tick, int(items[best * 4]), bd)
			continue
		var e: PackedInt64Array = _pred[u]
		if t >= e[4]:
			if e[5] & 1 and t > e[6]:
				e[5] |= 2  # (a second read without it, of a later tick)
			if not (e[5] & 1):
				e[6] = t
			e[5] |= 1
			_pred[u] = e
			_pred_ev(u, PE_ABSENT, tick, t, 0)
			if e[5] & 2:
				take_item(u, true)
				_pred.erase(u)
				_pred_ev(u, PE_GONE, tick, PG_ABSENT, 0)
				continue
		take_item(u, false)
		_pred_keep.append([u, key, pp, int(pv[2]), int(pv[3])])


## (kind 0, after _apply_load) The predicted items _pred_read kept through the read put back where they were.
func _pred_after_read() -> void:
	var keep := _pred_keep
	_pred_keep = []
	for k: Array in keep:
		if _pred.has(int(k[0])) and not _uid_line.has(int(k[0])):
			put_item(int(k[1]), int(k[0]), int(k[3]), int(k[4]), int(k[2]))


## (kind 9) The bridge's check of predicted put `uid` (pred_sv_at).
func _pred_sv(uid: int, guid: int, gpos: int, at: int) -> void:
	var e: Variant = _pred.get(uid)
	if e == null:
		return
	var ev: PackedInt64Array = e
	if pred_sv_place and gpos >= 0:
		# (The check's place is the game's on tick `at`: where it is now, the lane flowing, when the check came late.)
		_relink()
		var li: int = _key_idx.get(int(ev[0]), -1)
		if li >= 0:
			gpos = maxi(0, gpos - maxi(0, tick - at) * l_step[li])
			gpos = mini(gpos, maxi(l_len[li] - 1, 0))
	if ev[4] < 0:
		# (Not put yet (it waits for room the game had): with pred_sv_place the game's item goes in at its place, as a
		# read would have put it; else none till a read.)
		_pred.erase(uid)
		var placed := pred_sv_place and guid > 0 and gpos >= 0 and not _uid_line.has(guid)
		if placed:
			put_item(int(ev[0]), guid, int(ev[1]), int(ev[2]), gpos)
		_pred_ev(uid, PE_LATE, tick, -1, 1 if placed else 0)
		return
	if not _uid_line.has(uid):
		return
	if guid > 0:
		if _uid_line.has(guid):
			# (A read put the game's item already, unmatched: ours is a second.)
			take_item(uid, true)
			_pred.erase(uid)
			_pred_ev(uid, PE_GONE, tick, PG_DOUBLE, 0)
		else:
			# (pred_sv_place: the game's place wins; the event's b signed, the game's place minus ours.)
			var ds := gpos - _pred_pos(uid)
			var d := absi(ds)
			_pred_swap(uid, guid)
			if pred_sv_place and d > PRED_TOL and gpos >= 0:
				put_item(int(ev[0]), guid, int(ev[1]), int(ev[2]), gpos)
			_pred_ev(uid, PE_SAME if d <= PRED_TOL else PE_MOVED, tick, guid, ds if pred_sv_place else d)
		return
	if pred_sv_place and gpos == PRED_SV_NONE:
		# (The bridge saw nothing put for it: a wrong prediction, gone at once.)
		take_item(uid, true)
		_pred.erase(uid)
		_pred_ev(uid, PE_GONE, tick, PG_ABSENT, 0)
		return
	ev[5] |= 2
	_pred[uid] = ev
	if ev[5] & 1:
		take_item(uid, true)
		_pred.erase(uid)
		_pred_ev(uid, PE_GONE, tick, PG_ABSENT, 0)


## Item uid's position on its lane (-1 not on the belts).
func _pred_pos(uid: int) -> int:
	var id: int = _uid_line.get(uid, -1)
	if id < 0 or _lines[id] == null:
		return -1
	var L: Line = _lines[id]
	_materialize(L, tick)
	var x := L.f
	for j in L.uid.size():
		if j > 0:
			x += L.gap[j]
		if L.uid[j] == uid:
			return x - L.base[_lane_at(L, x)]
	return -1


# ---------------------------------------------------------------- (--belt-verify-mach) machine chains' takes, belt-predict P5

## A machine chain's predicted take (belt_predict.gd, from the bridge's `ss` kind 5): on `at_tick` the item the game's
## rule takes leaves lane `key` (gone then, as an inserter's take: the drawing takes it off as the hand closes): the
## hindmost item of kind `item` (0: any) on the lane as the lane stood the tick before (measured on Factorio 2.1, 2,101
## of 2,101 takes: docs/BELT-DETERMINISM.md section 10). The queue runs after the step to `at_tick`, so an item within a
## step of the lane's end may have come onto it on this tick: on a flowing line (every item moved) it did, and the
## one ahead of it is the rule's; on a line standing asleep it didn't; otherwise the take is unsure (TN_UNSURE): nothing
## taken till the check (`sv`) names the item. (take_rule_old: the first rule.)
## Not made when a read of the lane as of that tick or later came first, or when cancelled (pred_take_cancel). `tag`
## names the take in the events (PE_TAKEN, PE_TAKE_NONE) and for a put back (pred_untake_at).
func pred_take_at(at_tick: int, key: int, tag: int, item: int) -> void:
	_enqueue(at_tick, 10, [key, tag, item])


## The take `tag` is not to be made (its inserter's own `ie` events came first: they win). Now, not queued.
func pred_take_cancel(tag: int) -> void:
	_pred_cancel[tag] = true


## The bridge's check (`sv`) named item `guid` (0: none) for the take `tag` made on another item: ours goes back on the
## belt where it would now be (beside the item it had in front, as far as that moved since, else as its lane moved) and
## the named one goes; when the named one is still drawn within a slot of that place and of the same kind, it takes
## our item's id there instead (UT_IN_PLACE: nothing seen to change). Applied on `at_tick` (queue kind 11).
func pred_untake_at(at_tick: int, tag: int, guid: int) -> void:
	_enqueue(at_tick, 11, [tag, guid])


## Takes made and still kept for a put back.
func pred_took_count() -> int:
	return _pred_took.size()


## (kind 10) A predicted take due (pred_take_at).
func _pred_take(at: int, key: int, tag: int, item: int) -> void:
	if _pred_cancel.has(tag):
		_pred_cancel.erase(tag)
		_pred_ev(tag, PE_TAKE_NONE, tick, TN_CANCEL, 0)
		return
	_relink()
	var i: int = _key_idx.get(key, -1)
	if i < 0 or l_alive[i] == 0 or l_line[i] < 0 or _lines[l_line[i]] == null:
		_pred_ev(tag, PE_TAKE_NONE, tick, TN_NO_LANE, 0)
		return
	if l_read[i] >= at:
		_pred_ev(tag, PE_TAKE_NONE, tick, TN_READ, 0)
		return
	var L: Line = _lines[l_line[i]]
	_materialize(L, tick)
	var lo := l_base[i]
	var hi := lo + l_len[i]
	var js := PackedInt32Array()
	var xs := PackedInt64Array()
	var x := L.f
	for j in L.uid.size():
		if j > 0:
			x += L.gap[j]
		if x < lo:
			continue
		if x >= hi:
			break
		if L.uid[j] >= DROP_OWN_UID0 or (item > 0 and L.itm[j] != item):
			continue
		js.append(j)
		xs.append(x)
	if js.is_empty():
		_pred_ev(tag, PE_TAKE_NONE, tick, TN_EMPTY, 0)
		return
	var m := 0
	if take_rule_old:
		if js.size() >= TAKE_DEEP:
			var packed := true
			for k in range(1, TAKE_DEEP):
				if xs[k] - xs[k - 1] > PRED_GAP + TAKE_SLACK:
					packed = false
					break
			if packed:
				m = TAKE_DEEP - 1
	else:
		m = js.size() - 1
		if xs[m] >= hi - l_step[i]:
			if L.mode == 1:
				m -= 1  # (flowing: it came onto the lane on this tick)
				if m < 0:
					_pred_ev(tag, PE_TAKE_NONE, tick, TN_EMPTY, 0)
					return
			elif not (L.mode == 0 and L.due < 0):
				_pred_ev(tag, PE_TAKE_NONE, tick, TN_UNSURE, 0)
				return
	var j := js[m]
	var uid := L.uid[j]
	var itm := L.itm[j]
	var stk := L.stk[j]
	var pos := int(xs[m]) - lo
	# (Its neighbour: the item in front on the line, else the one behind, to put it back beside.)
	var nb := 0
	var nbp := 0
	if j > 0:
		nb = L.uid[j - 1]
		nbp = int(xs[m]) - L.gap[j] - lo
	elif j + 1 < L.uid.size():
		nb = L.uid[j + 1]
		nbp = int(xs[m]) + L.gap[j + 1] - lo
	# (belt-all) Unconfirmed till its check names the item (pred_take_sure): gone_why 0, so --belt-verify-keep draws it on
	# and a put back within the keep ticks is seen as nothing moving.
	_take_one(uid, tick, 0)
	_pred_took[tag] = [uid, itm, stk, key, pos, nb, nbp, tick]
	_pred_ev(tag, PE_TAKEN, tick, uid, pos | (stk << 16) | (itm << 20))


## (belt-all) A predicted take's check named the item it took: it goes again, confirmed (gone_why 1), so a drawing that
## keeps unconfirmed takes (--belt-verify-keep) lets it go now. Nothing when it is on the belts (put back).
func pred_take_sure(uid: int) -> void:
	if not emit_changes or uid <= 0 or _uid_line.has(uid):
		return
	out_gone.append(uid)
	out_gone_tick.append(tick)
	out_gone_at.append(out_uid.size())
	out_gone_why.append(1)


## (kind 11) The put back of take `tag`, the named `guid` taken (pred_untake_at).
func _pred_untake(tag: int, guid: int) -> void:
	var tk: Variant = _pred_took.get(tag)
	if tk == null:
		_pred_ev(tag, PE_UNTAKE, tick, -1, UT_NONE)
		return
	_pred_took.erase(tag)
	var t: Array = tk
	var uid: int = t[0]
	if _uid_line.has(uid):
		# (A read put it back already.)
		if guid > 0 and guid != uid and _uid_line.has(guid):
			_take_one(guid, tick)
		_pred_ev(tag, PE_UNTAKE, tick, -1, UT_NONE)
		return
	var key: int = t[3]
	_relink()
	var i: int = _key_idx.get(key, -1)
	if i < 0 or l_alive[i] == 0 or l_line[i] < 0 or _lines[l_line[i]] == null:
		if guid > 0 and _uid_line.has(guid):
			_take_one(guid, tick)
		_pred_ev(tag, PE_UNTAKE, tick, -1, UT_NONE)
		return
	var L: Line = _lines[l_line[i]]
	_materialize(L, tick)
	var lo := l_base[i]
	var p := int(t[4]) - maxi(0, tick - int(t[7])) * l_step[i]
	var nb: int = t[5]
	if nb > 0 and _uid_line.get(nb, -1) == L.id:
		var jn := L.uid.find(nb)
		if jn >= 0:
			var xn := L.f
			for k in range(1, jn + 1):
				xn += L.gap[k]
			p = xn - lo + int(t[4]) - int(t[6])
	p = clampi(p, 0, maxi(l_len[i] - 1, 0))
	var lp := lo + p
	# (The named one still drawn within a slot of there, the same kind: it takes our item's id in place.)
	if guid > 0 and guid != uid and _uid_line.get(guid, -1) == L.id:
		var jg := L.uid.find(guid)
		if jg >= 0 and L.itm[jg] == int(t[1]):
			var xg := L.f
			for k in range(1, jg + 1):
				xg += L.gap[k]
			if absi(xg - lp) <= PRED_GAP + TAKE_SLACK:
				_pred_swap(guid, uid)
				_pred_ev(tag, PE_UNTAKE, tick, uid, UT_IN_PLACE)
				return
	var x := L.f
	for j in L.uid.size():
		if j > 0:
			x += L.gap[j]
		if x <= lp:
			if lp - x < PRED_GAP:
				lp = x + PRED_GAP
		else:
			break
	lp = mini(lp, lo + maxi(l_len[i] - 1, 0))
	put_item(key, uid, int(t[1]), int(t[2]), lp - lo)
	if guid > 0 and guid != uid and _uid_line.has(guid):
		_take_one(guid, tick)
		_pred_ev(tag, PE_UNTAKE, tick, uid, UT_MOVED)
	else:
		_pred_ev(tag, PE_UNTAKE, tick, uid, UT_BACK)


# ---------------------------------------------------------------- (--belt-verify-loader) loaders as running sources, belt-predict P4

## (--belt-verify-loader, belt-predict P4 client half; set by belt_predict.gd from the bridge's `ss` kinds 2 and 3)
## A loader runs inside the step (_loader_step, called at the end of _step_tick), by what was measured on Factorio 2.1
## (docs/BELT-DETERMINISM.md section 11): a filling loader (kind 2) puts on each of its two lanes, the tick the newest
## item of that lane (on the loader's lane, else at the back of the belt in front) is at line position top - 64 or
## less (top: the lane's length - 8, 120 of 128), one stack-1 item at that item + 64 (top when no item is that near:
## a start or a resume); none while the newest stands further up (backed up), one each time room opens. A draining
## loader (kind 3) takes each item the tick after it is within 40/256 of its lane's end (now within 40 - its step).
## Not run (left to the reads): a lane of another speed in front, a lane in front with side-loads, no lane in front
## (fill); a source not running (`run` false: the schedule's states 1-3; a full chest's items stand by the reads the
## bridge sends again). Ids from LDR_UID0 on (below DROP_OWN_UID0, past PRED_UID0): the game's take theirs when the
## bridge's check (`sv`, loader_sv_at) names the newest put of a lane, when a read of the lane has an item of the kind
## at the place (_ldr_read), or a drift check names the front or back item there (_apply_check).
const LDR_UID0 := PRED_UID0 + (1 << 35)
const LDR_PACK := 64
const LDR_TOP_GAP := 8
const LDR_TAKE := 40
const LDR_RING := 32
const LDR_NONE := -(1 << 30)
## lane-1 key -> PackedInt64Array [kind, item, run (0/1), last sv tick (-1 none), skipped (1: not run: speeds/side-loads)]
var _ldr := {}
## lane-1 key -> PackedInt64Array of [tick, uid lane 1 (0 none), uid lane 2 (0 none)] * its last LDR_RING puts / takes
var _ldr_ring := {}
var _ldr_seq := 0
## puts, takes, adopted (sv, read or check), misses (an sv's count not ours: the lanes asked for)
var ldr_n := PackedInt64Array([0, 0, 0, 0])


## Loader source on lanes `key` and `key` + 1 (its lane 1 and 2): kind 2 fill, 3 drain; `item` the fill's item (stack
## 1); `run` false: nothing made (the schedule's states 1-3).
func loader_set(key: int, kind: int, item: int, run: bool) -> void:
	var e: Variant = _ldr.get(key)
	if e == null:
		_ldr[key] = PackedInt64Array([kind, item, 1 if run else 0, -1, 0])
		_ldr_ring[key] = PackedInt64Array()
		return
	var a: PackedInt64Array = e
	if a[0] != kind:
		_ldr_ring[key] = PackedInt64Array()
		a[3] = -1
	a[0] = kind
	a[1] = item
	a[2] = 1 if run else 0
	_ldr[key] = a


func loader_clear(key: int) -> void:
	_ldr.erase(key)
	_ldr_ring.erase(key)


## The bridge's check of loader `key` on `at_tick` (`sv`, unread): `n` puts a lane since its last check (a fill), the
## newest of lane 1 and 2 the game's `guid1` / `guid2` (0: none named). Queue kind 14.
func loader_sv_at(at_tick: int, key: int, n: int, guid1: int, guid2: int) -> void:
	_enqueue(at_tick, 14, [key, n, guid1, guid2])


## [puts, takes, adopted, misses] so far.
func loader_stats() -> PackedInt64Array:
	return ldr_n


## Loader sources known.
func loader_count() -> int:
	return _ldr.size()


## (The step's hook, after every line stepped to tick t.)
func _loader_step(t: int) -> void:
	_relink()
	for key: int in _ldr.keys():
		var e: PackedInt64Array = _ldr[key]
		if e[2] == 0:
			continue
		if e[0] == 2:
			_ldr_fill(key, e, t)
		elif e[0] == 3:
			_ldr_drain(key, t)


## Lane i's newest item's line position on it (the back of its line when on lane i, else the back of lane nx's line
## past its start), LDR_NONE when there is none so near.
func _ldr_newest(i: int, nx: int) -> int:
	var L: Line = _lines[l_line[i]]
	if not L.uid.is_empty():
		_materialize(L, tick)
		var q := L.f + L.span - l_base[i]
		if q >= -l_len[nx]:
			return q
	var mid := l_line[nx]
	if mid < 0 or _lines[mid] == null:
		return LDR_NONE
	var M: Line = _lines[mid]
	if M.uid.is_empty():
		return LDR_NONE
	_materialize(M, tick)
	var y := M.f + M.span - l_base[nx]
	if y < 0:
		return LDR_NONE
	return y - l_len[nx]


func _ldr_fill(key: int, e: PackedInt64Array, t: int) -> void:
	var uids := [0, 0]
	var made := false
	var skip := 0
	for ln in 2:
		var i: int = _key_idx.get(key + ln, -1)
		if i < 0 or l_alive[i] == 0 or l_line[i] < 0 or _lines[l_line[i]] == null:
			continue
		var nx := l_next[i]
		if nx < 0 or l_step[nx] != l_step[i] or not (l_sideins[nx] as PackedInt32Array).is_empty() or l_line[nx] < 0:
			skip = 1
			continue
		var s := l_step[i]
		var top := l_len[i] - LDR_TOP_GAP
		if s <= 0 or top <= LDR_PACK:
			continue
		var q := _ldr_newest(i, nx)
		if q > top - LDR_PACK:
			continue  # (backed up, or the last put not far enough on yet)
		var p := q + LDR_PACK if q + LDR_PACK >= top - s + 1 else top
		_ldr_seq += 1
		var uid := LDR_UID0 + _ldr_seq
		put_item(key + ln, uid, int(e[1]), 1, p)
		uids[ln] = uid
		made = true
		ldr_n[0] += 1
	e[4] = skip
	_ldr[key] = e
	if made:
		_ldr_note(key, t, uids[0], uids[1])


func _ldr_drain(key: int, t: int) -> void:
	var took := [0, 0]
	var any := false
	for ln in 2:
		var i: int = _key_idx.get(key + ln, -1)
		if i < 0 or l_alive[i] == 0 or l_line[i] < 0 or _lines[l_line[i]] == null:
			continue
		var L: Line = _lines[l_line[i]]
		var guard := 0
		while not L.uid.is_empty() and guard < 4:
			guard += 1
			_materialize(L, tick)
			var p := L.f - l_base[i]
			if p < 0 or p > LDR_TAKE - l_step[i]:
				break
			var u: int = L.uid[0]
			take_item(u, true)
			took[ln] = u
			any = true
			ldr_n[1] += 1
	if any:
		_ldr_note(key, t, took[0], took[1])


func _ldr_note(key: int, t: int, a: int, b: int) -> void:
	var r: PackedInt64Array = _ldr_ring.get(key, PackedInt64Array())
	r.append_array(PackedInt64Array([t, a, b]))
	if r.size() > LDR_RING * 3:
		r = r.slice(r.size() - LDR_RING * 3)
	_ldr_ring[key] = r


## (kind 14) loader_sv_at: a fill's puts a lane since the last check against ours (per lane), the newest put of each
## lane up to `at` given the game's id (in place); a count not ours: a miss, its lanes and the lanes in front asked for.
func _ldr_sv(key: int, n: int, g1: int, g2: int, at: int) -> void:
	var e: Variant = _ldr.get(key)
	if e == null:
		return
	var a: PackedInt64Array = e
	if a[0] != 2:
		a[3] = at
		_ldr[key] = a
		return
	var r: PackedInt64Array = _ldr_ring.get(key, PackedInt64Array())
	var cnt := [0, 0]
	var newest := [0, 0]
	for j in range(0, r.size(), 3):
		var pt := r[j]
		if pt > at:
			continue
		for ln in 2:
			if r[j + 1 + ln] != 0:
				newest[ln] = r[j + 1 + ln]
				if pt > a[3]:
					cnt[ln] += 1
	var checked := a[3] >= 0
	a[3] = at
	_ldr[key] = a
	if checked and a[4] == 0 and a[2] == 1 and (int(cnt[0]) != n or int(cnt[1]) != n):
		ldr_n[3] += 1
		_relink()
		for ln in 2:
			var i: int = _key_idx.get(key + ln, -1)
			if i < 0:
				continue
			out_mismatch.append(key + ln)
			out_mismatch_n.append(1)
			if l_next[i] >= 0:
				out_mismatch.append(l_key[l_next[i]])
				out_mismatch_n.append(1)
		return
	var g := [g1, g2]
	for ln in 2:
		var u: int = newest[ln]
		if n > 0 and u >= LDR_UID0 and int(g[ln]) > 0 and _uid_line.has(u) and not _uid_line.has(int(g[ln])):
			_pred_swap(u, int(g[ln]))
			ldr_n[2] += 1


## (kind 0, a read of lane `key` on tick t, with loaders) Our loader items on the lane take the ids of the read's items of
## their kind at their place (within PRED_TOL and as far as the lane went since the read), none the simulation has.
func _ldr_read(key: int, t: int, items: PackedInt64Array) -> void:
	_relink()
	var i: int = _key_idx.get(key, -1)
	if i < 0 or l_line[i] < 0 or _lines[l_line[i]] == null:
		return
	var L: Line = _lines[l_line[i]]
	_materialize(L, tick)
	var lo := l_base[i]
	var hi := lo + l_len[i]
	var provs: Array = []
	var x := L.f
	for j in L.uid.size():
		if j > 0:
			x += L.gap[j]
		if x < lo:
			continue
		if x >= hi:
			break
		if L.uid[j] >= LDR_UID0 and L.uid[j] < DROP_OWN_UID0:
			provs.append([L.uid[j], x - lo, L.itm[j]])
	if provs.is_empty():
		return
	var shift := maxi(0, tick - t) * l_step[i]
	var used := {}
	var nr := items.size() / 4
	for pv: Array in provs:
		var best := -1
		var bd := 1 << 30
		for m in nr:
			var ru := int(items[m * 4])
			if used.has(m) or ru >= PRED_UID0 or int(items[m * 4 + 1]) != int(pv[2]) or _uid_line.has(ru):
				continue
			var d := absi(int(items[m * 4 + 2]) - shift - int(pv[1]))
			if d < bd:
				bd = d
				best = m
		if best >= 0 and bd <= PRED_TOL:
			used[best] = true
			_pred_swap(int(pv[0]), int(items[best * 4]))
			ldr_n[2] += 1


## (_apply_check, with loaders) A drift check naming the front / back item where ours is: ours takes its id.
func _ldr_check_ids(fu: int, front_uid: int, bu: int, back_uid: int) -> void:
	if fu >= LDR_UID0 and fu < DROP_OWN_UID0 and front_uid > 0 and front_uid != fu and not _uid_line.has(front_uid):
		_pred_swap(fu, front_uid)
		ldr_n[2] += 1
	if bu != fu and bu >= LDR_UID0 and bu < DROP_OWN_UID0 and back_uid > 0 and back_uid != bu and not _uid_line.has(back_uid):
		_pred_swap(bu, back_uid)
		ldr_n[2] += 1


# ---------------------------------------------------------------- (--belt-verify-hand, G4a) Inserters by the hand
const HSW_UID0 := PRED_UID0 + (1 << 34)
const HAND_HOLD_MAX := 600
var verify_hand := false:
	set(v):
		verify_hand = v
		if not v:
			_hsw_ins.clear()
			_hsw_swings.clear()
			_hsw_prov.clear()
			_hsw_keep.clear()
			_hsw_ie_live.clear()
			_hsw_next_seq = 0
var _hsw_ins := {}  # unit -> [px, py, dx, dy, belt_stack]
var _hsw_swings := {}  # unit -> Dictionary
var _hsw_prov := {}  # uid -> [unit, put_tick]
var _hsw_keep: Array = []  # [[uid, key, pos, item, stack], ...]
var _hsw_ie_live := {}  # unit -> live_tick
var _hsw_next_seq := 0
var _hsw_next_uid := 0
var _hsw_stats_arr := PackedInt64Array([0, 0, 0, 0, 0, 0, 0])  # swings, held, blocked, landed, gone, swaps, ie_dropped


func set_inserter(unit: int, px: int, py: int, dx: int, dy: int, belt_stack := 1) -> void:
	if unit <= 0:
		return
	_hsw_ins[unit] = PackedInt64Array([px, py, dx, dy, maxi(belt_stack, 1)])


func drop_inserter(unit: int) -> void:
	_hsw_ins.erase(unit)
	_hsw_swings.erase(unit)
	_hsw_ie_live.erase(unit)


func _hsw_resolve(sw: Dictionary) -> bool:
	var line_no := int(sw["line"])
	var place_in := int(sw["place"])
	var belt := int(sw["belt"])
	if line_no > 0 and place_in >= 0:
		var k := belt * 8 + line_no
		sw["key"] = k
		var i: int = int(_key_idx.get(k, -1))
		if i < 0 or l_alive[i] == 0 or l_line[i] < 0 or _lines[l_line[i]] == null:
			return false
		var max_p := maxi(l_len[i] - 1, 0)
		sw["p"] = clampi(place_in, 0, max_p)
		sw["resolved"] = true
		return true
	var unit := int(sw["unit"])
	if not _hsw_ins.has(unit):
		return false
	var ins: PackedInt64Array = _hsw_ins[unit]
	var cands: Array = []
	var min_d := INF
	for ln in range(1, 9):
		var key := belt * 8 + ln
		var i: int = int(_key_idx.get(key, -1))
		if i < 0 or l_alive[i] == 0 or l_kind[i] == UG_HIDDEN or l_line[i] < 0 or _lines[l_line[i]] == null:
			continue
		_project(i, float(ins[2]), float(ins[3]))
		var d := sqrt(_pj_d2)
		var pkx := _pj_qx - float(ins[0])
		var pky := _pj_qy - float(ins[1])
		var pk_d2 := pkx * pkx + pky * pky
		var max_p := maxi(l_len[i] - 1, 0)
		var cand_p := clampi(roundi(_pj_pos) - l_step[i], 0, max_p)
		cands.append([key, d, pk_d2, cand_p])
		if d < min_d:
			min_d = d
	if cands.is_empty():
		return false
	var best_idx := -1
	for k in cands.size():
		var c: Array = cands[k]
		if float(c[1]) - min_d >= 16.0:
			continue
		if best_idx < 0:
			best_idx = k
		else:
			var b: Array = cands[best_idx]
			if float(c[2]) > float(b[2]) + 1e-6 or (absf(float(c[2]) - float(b[2])) <= 1e-6 and float(c[1]) < float(b[1])):
				best_idx = k
	if best_idx < 0:
		return false
	var chosen: Array = cands[best_idx]
	sw["key"] = int(chosen[0])
	sw["p"] = int(chosen[3])
	sw["resolved"] = true
	return true


func _hsw_revoke(uid: int) -> void:
	_hsw_prov.erase(uid)
	var id: int = int(_uid_line.get(uid, -1))
	if id < 0:
		return
	var L: Line = _lines[id]
	if L != null:
		_materialize(L, tick)
		_vmark_line(L.id, tick)
		var j := L.uid.find(uid)
		if j >= 0:
			_remove_at(L, j)
		L.holds.erase(uid)
		_touched(L, tick)
	_uid_line.erase(uid)
	_drop_held.erase(uid)
	_gone(uid, 1)


func _hsw_swap(prov: int, guid: int) -> void:
	var id: int = int(_uid_line.get(prov, -1))
	if id < 0 or _lines[id] == null:
		return
	var L: Line = _lines[id]
	_materialize(L, tick)
	var j := L.uid.find(prov)
	if j < 0:
		return
	var x := L.f
	for k in range(1, j + 1):
		x += L.gap[k]
	var item := L.itm[j]
	var stack := L.stk[j]
	var held := L.holds.has(prov)
	var n: int = int(_num.get(prov, -1))
	var dh: Variant = _drop_held.get(prov)
	_remove_at(L, j)
	_uid_line.erase(prov)
	L.holds.erase(prov)
	_drop_held.erase(prov)
	_hsw_prov.erase(prov)
	_hsw_stats_arr[5] += 1
	_gone(prov, 1)
	if n >= 0:
		_set_num(guid, n)
	_insert(L, x, guid, item, stack, -1)
	if held:
		L.holds[guid] = true
	if dh != null:
		_drop_held[guid] = dh
	_touched(L, tick)


func _hsw_put(unit: int, seq: int) -> void:
	if not verify_hand:
		return
	var sw_v: Variant = _hsw_swings.get(unit)
	if sw_v == null:
		return
	var sw: Dictionary = sw_v
	if int(sw["seq"]) != seq or bool(sw["voided"]) or int(sw["rem"]) <= 0:
		return
	_relink()
	if not bool(sw["resolved"]) and not _hsw_resolve(sw):
		return
	var key := int(sw["key"])
	var i: int = int(_key_idx.get(key, -1))
	if i < 0 or l_alive[i] == 0 or l_line[i] < 0 or _lines[l_line[i]] == null:
		return
	var land_tick := int(sw["land_tick"])
	if not bool(sw["placed_first"]) and not bool(sw["retried"]) and l_read[i] >= land_tick:
		sw["voided"] = true
		return
	var L: Line = _lines[l_line[i]]
	_materialize(L, tick)
	var max_p := maxi(l_len[i] - 1, 0)
	var p_base := clampi(int(sw["p"]), 0, max_p)
	sw["p"] = p_base
	var p_try := p_base
	if not bool(sw["placed_first"]) and not bool(sw["retried"]) and tick > land_tick:
		var late := tick - land_tick
		p_try = clampi(p_base - late * l_step[i], 0, max_p)
	var lo := l_base[i]
	var hi := lo + max_p
	var lp := lo + p_try
	var max_lp := mini(hi, lo + p_try + GAP)
	var x := L.f
	for j in L.uid.size():
		if j > 0:
			x += L.gap[j]
		if x <= lp:
			if lp - x < GAP:
				lp = x + GAP
		elif x - lp < GAP:
			lp = x + GAP
		else:
			break
	if lp > max_lp:
		sw["retried"] = true
		_hsw_stats_arr[1] += 1
		if tick - land_tick >= HAND_HOLD_MAX:
			sw["voided"] = true
			return
		_enqueue(tick + 1, 15, [unit, seq])
		return
	var belt_stack := 1
	if _hsw_ins.has(unit):
		belt_stack = maxi(int((_hsw_ins[unit] as PackedInt64Array)[4]), 1)
	var drop := mini(int(sw["rem"]), belt_stack)
	_hsw_next_uid += 1
	var uid := HSW_UID0 + _hsw_next_uid
	var local_p := lp - lo
	var was_fresh := not bool(sw["placed_first"]) and not bool(sw["retried"])
	put_item(key, uid, int(sw["item"]), drop, local_p)
	if drop_hold and not gap_walk:
		_hold_drop(uid)
	var put_t := land_tick if was_fresh else tick
	_hsw_prov[uid] = PackedInt64Array([unit, put_t])
	var sw_after_v: Variant = _hsw_swings.get(unit)
	if sw_after_v != null:
		var sw_after: Dictionary = sw_after_v
		if int(sw_after["seq"]) == seq:
			var provs: Array = sw_after["prov_uids"]
			provs.append(uid)
			sw_after["rem"] = int(sw_after["rem"]) - drop
			sw_after["placed_first"] = true
			sw_after["retried"] = false
			if int(sw_after["rem"]) > 0:
				_enqueue(tick + 1, 15, [unit, seq])
	_hand_out(uid, put_t, unit, key, local_p, HAND_PUT)


func hsw_swing(at_tick: int, unit: int, item: int, count: int, quality: int, ticks: int,
		belt: int, line: int, place: int, since: int) -> void:
	if not verify_hand or unit <= 0 or belt <= 0 or count <= 0:
		return
	if _hsw_ie_live.has(unit) and at_tick <= int(_hsw_ie_live[unit]):
		return
	if _hsw_swings.has(unit):
		var prev: Dictionary = _hsw_swings[unit]
		var prev_provs: Array = prev["prov_uids"]
		var prev_land := int(prev["land_tick"])
		var same_or_unlanded := bool(prev["voided"]) or prev_provs.is_empty() \
			or int(prev["rem"]) > 0 or at_tick <= prev_land \
			or (at_tick - since) < prev_land + maxi(1, (ticks + since) / 2)
		if same_or_unlanded:
			for pu_v in prev_provs.duplicate():
				var pu := int(pu_v)
				if _hsw_prov.has(pu):
					_hsw_revoke(pu)
		_hsw_swings.erase(unit)
	_hsw_stats_arr[0] += 1
	_hsw_next_seq += 1
	var seq := _hsw_next_seq
	var land_tick := at_tick + ticks
	var sw := {
		"seq": seq,
		"unit": unit,
		"item": item,
		"rem": count,
		"quality": quality,
		"belt": belt,
		"line": line,
		"place": place,
		"start_tick": at_tick,
		"land_tick": land_tick,
		"since": since,
		"key": 0,
		"p": -1,
		"resolved": false,
		"placed_first": false,
		"retried": false,
		"voided": false,
		"prov_uids": [],
	}
	_hsw_swings[unit] = sw
	if tick >= land_tick:
		_hsw_put(unit, seq)
	else:
		_enqueue(land_tick, 15, [unit, seq])


func hsw_take(at_tick: int, unit: int, item: int, count: int, belt: int, line: int, _place: int, ticks: int) -> void:
	if not verify_hand or unit <= 0 or count <= 0:
		return
	if _hsw_ie_live.has(unit) and at_tick <= int(_hsw_ie_live[unit]):
		return
	if line > 0:
		take_uid_at(at_tick, line)
		return
	if not _hsw_ins.has(unit):
		return
	var ins: PackedInt64Array = _hsw_ins[unit]
	var px := int(ins[0])
	var py := int(ins[1])
	if take_first:
		var list: Array = _takes.get(belt, [])
		list.append([_qseq, at_tick, item, count, px, py, unit, ticks, 1])
		_takes[belt] = list
	_enqueue(at_tick, 5, [belt, item, count, px, py, unit, ticks, 1])


func hsw_blocked(at_tick: int, unit: int) -> void:
	if not verify_hand or unit <= 0:
		return
	if _hsw_ie_live.has(unit) and at_tick <= int(_hsw_ie_live[unit]):
		return
	_hsw_stats_arr[2] += 1
	if not _hsw_swings.has(unit):
		return
	var sw: Dictionary = _hsw_swings[unit]
	sw["voided"] = true
	_hsw_next_seq += 1
	sw["seq"] = _hsw_next_seq
	var provs: Array = sw["prov_uids"]
	for pu_v in provs.duplicate():
		var pu := int(pu_v)
		if _hsw_prov.has(pu):
			_hsw_revoke(pu)


func hsw_landed(at_tick: int, unit: int, _item: int, _count: int, _belt: int) -> void:
	if not verify_hand or unit <= 0:
		return
	if _hsw_ie_live.has(unit) and at_tick <= int(_hsw_ie_live[unit]):
		return
	_hsw_stats_arr[3] += 1
	_hsw_next_seq += 1
	_hsw_swings.erase(unit)


func hsw_gone(_at_tick: int, unit: int) -> void:
	if not verify_hand or unit <= 0:
		return
	_hsw_stats_arr[4] += 1
	_hsw_next_seq += 1
	_hsw_swings.erase(unit)


func hsw_note_ie(unit: int, at_tick: int, gone: bool, _key: int, duid: int, item: int) -> void:
	if not verify_hand or unit <= 0:
		return
	if gone:
		_hsw_ie_live.erase(unit)
		return
	_hsw_ie_live[unit] = maxi(int(_hsw_ie_live.get(unit, at_tick)), at_tick)
	if duid > 0 and duid < PRED_UID0 and not _uid_line.has(duid) and not _hsw_prov.is_empty():
		var best_uid := 0
		var best_dt := 3
		for pv_uid_v in _hsw_prov.keys():
			var pv_uid := int(pv_uid_v)
			var info: PackedInt64Array = _hsw_prov[pv_uid]
			if int(info[0]) != unit:
				continue
			var dt := absi(at_tick - int(info[1]))
			if dt > 2:
				continue
			if item > 0:
				var lid: int = int(_uid_line.get(pv_uid, -1))
				if lid < 0 or _lines[lid] == null:
					continue
				var L: Line = _lines[lid]
				var j := L.uid.find(pv_uid)
				if j < 0 or L.itm[j] != item:
					continue
			if best_uid == 0 or dt < best_dt or (dt == best_dt and pv_uid < best_uid):
				best_uid = pv_uid
				best_dt = dt
		if best_uid > 0:
			_hsw_swap(best_uid, duid)
	if _hsw_swings.has(unit):
		var sw: Dictionary = _hsw_swings[unit]
		if int(sw["start_tick"]) <= at_tick:
			var provs: Array = sw["prov_uids"]
			if not bool(sw["voided"]) and (provs.is_empty() or int(sw["rem"]) > 0 or int(sw["land_tick"]) > at_tick):
				_hsw_stats_arr[6] += 1
			_hsw_swings.erase(unit)


func hsw_stats() -> Dictionary:
	return {
		"hsw_swings": _hsw_stats_arr[0],
		"hsw_held": _hsw_stats_arr[1],
		"hsw_blocked": _hsw_stats_arr[2],
		"hsw_landed": _hsw_stats_arr[3],
		"hsw_gone": _hsw_stats_arr[4],
		"hsw_swaps": _hsw_stats_arr[5],
		"hsw_ie_dropped": _hsw_stats_arr[6],
	}


func _hsw_read(key: int, t: int, items: PackedInt64Array) -> void:
	if not verify_hand or _hsw_prov.is_empty():
		return
	_relink()
	var i: int = int(_key_idx.get(key, -1))
	if i < 0 or l_line[i] < 0 or _lines[l_line[i]] == null:
		return
	var L: Line = _lines[l_line[i]]
	_materialize(L, tick)
	var lo := l_base[i]
	var hi := lo + l_len[i]
	var provs: Array = []
	var x := L.f
	for j in L.uid.size():
		if j > 0:
			x += L.gap[j]
		if x < lo:
			continue
		if x >= hi:
			break
		var u := L.uid[j]
		if u >= HSW_UID0 and u < LDR_UID0 and _hsw_prov.has(u):
			var info: PackedInt64Array = _hsw_prov[u]
			provs.append([u, x - lo, L.itm[j], L.stk[j], int(info[1])])
	if provs.is_empty():
		return
	var shift := maxi(0, tick - t) * l_step[i]
	var used := {}
	var nr := items.size() / 4
	for pv: Array in provs:
		var u := int(pv[0])
		var pp := int(pv[1])
		var item_id := int(pv[2])
		var stk := int(pv[3])
		var put_t := int(pv[4])
		if put_t > t:
			take_item(u, false)
			_hsw_keep.append([u, key, pp, item_id, stk])
			continue
		var best := -1
		var bd := 1 << 30
		for m in nr:
			var ru := int(items[m * 4])
			if used.has(m) or ru >= PRED_UID0 or int(items[m * 4 + 1]) != item_id or _uid_line.has(ru):
				continue
			var rp := int(items[m * 4 + 2])
			var d := mini(absi(rp - pp), absi(rp - shift - pp))
			if d < bd:
				bd = d
				best = m
		if best >= 0 and bd <= PRED_FAR + shift:
			used[best] = true
			_hsw_swap(u, int(items[best * 4]))


func _hsw_after_read() -> void:
	var keep := _hsw_keep
	_hsw_keep = []
	for k: Array in keep:
		if _hsw_prov.has(int(k[0])) and not _uid_line.has(int(k[0])):
			put_item(int(k[1]), int(k[0]), int(k[3]), int(k[4]), int(k[2]))


func _hsw_check_ids(fu: int, front_uid: int, bu: int, back_uid: int, first_j: int, last_j: int) -> PackedInt64Array:
	var out_fu := fu
	var out_bu := bu
	if first_j >= 0 and out_fu >= HSW_UID0 and out_fu < LDR_UID0 and _hsw_prov.has(out_fu) \
			and front_uid > 0 and front_uid < PRED_UID0 and not _uid_line.has(front_uid):
		_hsw_swap(out_fu, front_uid)
		out_fu = front_uid
		if last_j == first_j:
			out_bu = front_uid
	if last_j >= 0 and last_j != first_j and out_bu >= HSW_UID0 and out_bu < LDR_UID0 and _hsw_prov.has(out_bu) \
			and back_uid > 0 and back_uid < PRED_UID0 and not _uid_line.has(back_uid):
		_hsw_swap(out_bu, back_uid)
		out_bu = back_uid
	return PackedInt64Array([out_fu, out_bu])


## Changes since the last call: per change parallel arrays uid, item, stack, key (lane), pos (line
## position on that lane at `tick`), tick, speed (1/256 a tick from then; 0 standing), reach (how far
## it can go at that speed before its motion must change: along its straight run of one speed);
## `gone`: uids that left, `gone_tick` the tick each went on and `gone_at` how many of the changes
## came before it (an item can go and come back, or come and go, between two calls); `mismatch`:
## lanes whose drift check failed (for `bre`), and `mismatch_n` for each whether its count differed (1;
## a lane that linked up too) or only where its items are (0).
func take_changes() -> Dictionary:
	var d := {"uid": out_uid, "item": out_item, "stack": out_stack, "key": out_key, "pos": out_pos,
		"tick": out_tick, "speed": out_speed, "reach": out_reach, "run": out_run, "num": out_num, "gone": out_gone,
		"gone_tick": out_gone_tick, "gone_at": out_gone_at, "gone_why": out_gone_why, "mismatch": out_mismatch, "mismatch_n": out_mismatch_n, "side_ask": out_side_ask, "split_ask": out_split_ask,
		"hand_uid": out_hand_uid, "hand_tick": out_hand_tick, "hand_ins": out_hand_ins, "hand_key": out_hand_key,
		"hand_pos": out_hand_pos, "hand_why": out_hand_why}
	out_hand_uid = PackedInt64Array()
	out_hand_tick = PackedInt64Array()
	out_hand_ins = PackedInt64Array()
	out_hand_key = PackedInt64Array()
	out_hand_pos = PackedInt32Array()
	out_hand_why = PackedInt32Array()
	out_uid = PackedInt64Array()
	out_item = PackedInt32Array()
	out_stack = PackedInt32Array()
	out_key = PackedInt64Array()
	out_pos = PackedInt32Array()
	out_tick = PackedInt64Array()
	out_speed = PackedInt32Array()
	out_reach = PackedInt32Array()
	out_run = PackedInt32Array()
	out_num = PackedInt64Array()
	out_gone = PackedInt64Array()
	out_gone_tick = PackedInt64Array()
	out_gone_at = PackedInt32Array()
	out_gone_why = PackedInt32Array()
	out_mismatch = PackedInt64Array()
	out_mismatch_n = PackedInt32Array()
	out_side_ask = PackedInt64Array()
	out_split_ask = PackedInt64Array()
	return d


## Whether the next relink will work links out again (lanes changed since): next_of may then answer
## otherwise than it did (belt_items.gd's later queue tries its held changes again).
func links_pending() -> bool:
	return _dirty_any and not _dirty.is_empty()


## The lane items leaving lane `key` at its exit go on into (by geometry or the bridge's next), or 0:
## none (it leads nowhere loaded, side-loads, or is a splitter's input). For the drawing, to follow an
## item along its line (`reach`).
func next_of(key: int) -> int:
	_relink()
	var i: int = _key_idx.get(key, -1)
	if i < 0 or l_next[i] < 0:
		return 0
	return l_key[l_next[i]]


## Whether items leaving lane `key` at its exit go on somewhere the simulation knows: into a lane, onto one's side
## (a side-load), or into a splitter (an input). False for a lane leading nowhere loaded (the square's edge), whose
## items stop at its end as a guess (EDGE_STOP), and a lane it doesn't know. For the drawing (belt_lattice.gd open ends).
func leads_on(key: int) -> bool:
	_relink()
	var i: int = _key_idx.get(key, -1)
	if i < 0:
		return false
	return l_next[i] >= 0 or l_side[i] >= 0 or l_kind[i] == SPLIT_IN


## How far the straight run of one speed and direction goes on past lane `key`'s exit (1/256; 0 for a
## lane that isn't a straight belt): for the drawing, as take_changes()'s `run` less the position.
func run_of(key: int) -> int:
	_relink()
	var i: int = _key_idx.get(key, -1)
	if i < 0 or l_kind[i] != STRAIGHT or l_run[i] < 0:
		return 0
	return l_run[i]


## For the drawing's packed lanes (belt_items.gd, --belt-draw-lattice): each lane's front item now, three
## integers a key: its position on the lane (-1 and 0 0 when the lane has none), its speed (1/256 a tick:
## its line's when the line flows, its record's otherwise) and the lane's items. Reads only: nothing is
## worked out ahead (materialized), so asking changes nothing in the simulation.
## speed_of 0: each lane's speed is its front item's (as before); 1 (belt_lattice.gd creep): the
## speed most of its items move at (more than half of them moving: the fastest of those), else 0. A lane
## whose front waits at its exit while the items behind it close up (a stop-and-go or creeping lane) moves.
## 2 (belt_lattice.gd creep_flow): as 1, with the front item's unique id (its low 31 bits) for the count.
## 3 (belt_lattice.gd turn_id): as 1, with the front item's number (_num; -1 none) for the count.
## 4 (belt_lattice.gd stack_sim): as 1, with how high the lane's items are piled for the count: their one stack
## size (1-4), 0 when they differ (a lane its stacked items are going onto or off).
func lane_fronts(keys: PackedInt64Array, speed_of := 0) -> PackedInt32Array:
	_relink()
	var out := PackedInt32Array()
	out.resize(keys.size() * 3)
	var by_line := {}  # line id -> [q, lane index, ...]
	for q in keys.size():
		out[q * 3] = -1
		var i: int = _key_idx.get(keys[q], -1)
		if i < 0 or l_line[i] < 0:
			continue
		if not by_line.has(l_line[i]):
			by_line[l_line[i]] = PackedInt32Array()
		var want: PackedInt32Array = by_line[l_line[i]]
		want.append(q)
		want.append(i)
		by_line[l_line[i]] = want
	for id: int in by_line:
		var L: Line = _lines[id]
		if L == null or L.uid.is_empty():
			continue
		var nl := L.lanes.size()
		var first := PackedInt32Array()
		first.resize(nl)
		var fv := PackedInt32Array()
		fv.resize(nl)
		var cnt := PackedInt32Array()
		cnt.resize(nl)
		var mv := PackedInt32Array()  # (speed_of 1, 2) items moving, and the fastest, a lane
		var mvv := PackedInt32Array()
		var fu := PackedInt32Array()  # (speed_of 2) the front item's id; (3) its number (_num), -1 none
		if speed_of >= 1:
			mv.resize(nl)
			mvv.resize(nl)
		if speed_of >= 2:
			fu.resize(nl)
		if speed_of == 4:
			fu.fill(-1)
		var d := maxi(tick - L.ft, 0)
		var pos := L.f - (L.s * d if L.mode == 1 else 0)
		var li := 0
		var r := 0
		for j in L.uid.size():
			if j > 0:
				pos += L.gap[j]
				if L.mode == 2 and j == L.ck:
					pos -= L.s * d
			while li + 1 < nl and pos >= L.base[li + 1]:
				li += 1
			cnt[li] += 1
			if cnt[li] == 1 or speed_of >= 1:
				var v := 0
				if L.mode == 1:
					v = L.s
				elif L.mode == 2:
					v = L.s if j >= L.ck else 0
				else:
					while r + 1 < L.rs.size() and L.rs[r + 1] <= j:
						r += 1
					v = maxi(L.rv[r], 0) if r < L.rv.size() else 0
				if cnt[li] == 1:
					first[li] = pos - L.base[li]
					fv[li] = v
					if speed_of == 2:
						fu[li] = L.uid[j] & 0x7fffffff
					elif speed_of == 3:
						fu[li] = int(_num.get(L.uid[j], -1))
				if speed_of == 4:
					var sk := clampi(L.stk[j], 1, 4)
					if fu[li] < 0:
						fu[li] = sk
					elif fu[li] != sk:
						fu[li] = 0
				if speed_of >= 1 and v > 0:
					mv[li] += 1
					mvv[li] = maxi(mvv[li], v)
		var want: PackedInt32Array = by_line[id]
		for w in range(0, want.size(), 2):
			var q := want[w]
			var li2 := L.lanes.find(want[w + 1])
			if li2 < 0 or cnt[li2] == 0:
				continue
			out[q * 3] = first[li2]
			out[q * 3 + 1] = fv[li2] if speed_of == 0 else (mvv[li2] if 2 * mv[li2] > cnt[li2] else 0)
			out[q * 3 + 2] = fu[li2] if speed_of >= 2 else cnt[li2]
	return out


## For the drawing's packed lanes (belt_lattice.gd tail): each lane 1 when the simulation's line behind its entry is
## known for `need` (1/256) and holds no item there now (a packed block's tail has gone onto it, nothing following
## close behind), else 0: an item there, or the line behind ends sooner at a lane the simulation doesn't know all
## that feeds (no lane behind it loaded: the square's edge; more than one; a side-load; a splitter). Reads only.
func lane_tails(keys: PackedInt64Array, need: int) -> PackedInt32Array:
	_relink()
	var out := PackedInt32Array()
	out.resize(keys.size())
	for q in keys.size():
		var i: int = _key_idx.get(keys[q], -1)
		if i < 0 or l_line[i] < 0:
			continue
		var L: Line = _lines[l_line[i]]
		var at := l_base[i] + l_len[i]  # its entry, in L's positions
		var left := need
		var hops := 0
		while L != null and hops < 8:
			var hi := mini(at + left, L.total)
			if _line_has_in(L, at, hi):
				break
			left -= maxi(hi - at, 0)
			if left <= 0:
				if splitter_fix and at >= L.total - 512:
					var b2: int = L.lanes[L.lanes.size() - 1]
					var fs2: PackedInt32Array = l_feeders[b2]
					if fs2.size() == 1 and (l_sideins[b2] as PackedInt32Array).is_empty() and l_kind[fs2[0]] == SPLIT_OUT:
						var has_sp_in := false
						for sp_in in _split_inputs_of(fs2[0]):
							if l_line[sp_in] >= 0 and _lines[l_line[sp_in]] != null and not (_lines[l_line[sp_in]] as Line).uid.is_empty():
								has_sp_in = true
								break
						if has_sp_in:
							break
				out[q] = 1
				break
			# On into the line behind its back lane: fed by one lane only, joined or not, nothing side-loading.
			var b: int = L.lanes[L.lanes.size() - 1]
			var fs: PackedInt32Array = l_feeders[b]
			if fs.size() != 1 or not (l_sideins[b] as PackedInt32Array).is_empty() or l_line[fs[0]] < 0:
				break
			if splitter_fix and l_kind[fs[0]] == SPLIT_OUT:
				break
			L = _lines[l_line[fs[0]]]
			at = l_base[fs[0]]
			hops += 1
	return out


## (lane_tails) Whether line L has an item now at a line position in [lo, hi).
func _line_has_in(L: Line, lo: int, hi: int) -> bool:
	if L.uid.is_empty() or hi <= lo:
		return false
	var d := maxi(tick - L.ft, 0)
	var pos := L.f - (L.s * d if L.mode == 1 else 0)
	for j in L.uid.size():
		if j > 0:
			pos += L.gap[j]
			if L.mode == 2 and j == L.ck:
				pos -= L.s * d
		if pos >= hi:
			return false
		if pos >= lo:
			return true
	return false


## Every item now: [uids (PackedInt64Array), lane keys (PackedInt64Array), positions on them].
func items_state() -> Array:
	_relink()
	var u := PackedInt64Array()
	var k := PackedInt64Array()
	var p := PackedInt32Array()
	for L in _lines:
		if L == null or L.uid.is_empty():
			continue
		var n: int = L.uid.size()
		_materialize(L, tick)
		var pos: int = L.f
		var li := 0
		for i in n:
			if i > 0:
				pos += L.gap[i]
			while li + 1 < L.lanes.size() and pos >= L.base[li + 1]:
				li += 1
			u.append(L.uid[i])
			k.append(l_key[L.lanes[li]])
			p.append(pos - L.base[li])
	return [u, k, p]


## (far-static, belt_lanes.gd) What lane `key` carries, for its far icon as it leaves the square: [item id (the
## kind it holds most of by items, 0 none), icons (its items, at most FAR_ICONS), pile (items over those icons,
## rounded up, 1 to FAR_PILE)], as the bridge reads a far lane (belt_items.lua lane_item); [] when not known (no such
## lane, or its line waits to be made again). Reads only: nothing is stepped or relinked. BeltSimNative the same.
const FAR_ICONS := 4
const FAR_PILE := 4


func lane_summary(key: int) -> PackedInt32Array:
	var i: int = _key_idx.get(key, -1)
	if i < 0 or _dirty.has(i) or _relines.has(i) or l_line[i] < 0 or l_line[i] >= _lines.size():
		return PackedInt32Array()
	var L: Line = _lines[l_line[i]]
	if L == null:
		return PackedInt32Array()
	var j := L.lanes.find(i)
	if j < 0:
		return PackedInt32Array()
	var lo: int = L.base[j]
	var hi: int = L.base[j + 1] if j + 1 < L.base.size() else (1 << 40)
	var pos: int = L.f - L.s * (tick - L.ft) if L.mode == 1 and tick > L.ft else L.f
	var by := {}
	var all := 0
	for n in L.uid.size():
		if n > 0:
			pos += L.gap[n]
		if pos >= hi:
			break
		if pos >= lo:
			all += L.stk[n]
			by[L.itm[n]] = int(by.get(L.itm[n], 0)) + L.stk[n]
	var best := 0
	var most := 0
	for it: int in by:
		var c: int = by[it]
		if c > most or (c == most and it < best):
			best = it
			most = c
	var icons := mini(all, FAR_ICONS)
	var pile := mini(FAR_PILE, ceili(float(all) / icons)) if icons > 0 else 1
	return PackedInt32Array([best, icons, pile])


## (belt-predict P6, belt_groups.gd's summaries) What lane `key` holds now: [count, then uid, stack, pos (1/256 tile on
## the lane) an item, front first]; [] when not known (no such lane, or its line waits to be made again). Reads only,
## as lane_summary. BeltSimNative the same.
func lane_items(key: int) -> PackedInt64Array:
	var out := PackedInt64Array()
	var i: int = _key_idx.get(key, -1)
	if i < 0 or _dirty.has(i) or _relines.has(i) or l_line[i] < 0 or l_line[i] >= _lines.size():
		return out
	var L: Line = _lines[l_line[i]]
	if L == null:
		return out
	var j := L.lanes.find(i)
	if j < 0:
		return out
	var lo: int = L.base[j]
	var hi: int = L.base[j + 1] if j + 1 < L.base.size() else (1 << 40)
	var pos: int = L.f - L.s * (tick - L.ft) if L.mode == 1 and tick > L.ft else L.f
	out.append(0)
	var n := 0
	for q in L.uid.size():
		if q > 0:
			pos += L.gap[q]
		if pos >= hi:
			break
		if pos >= lo:
			out.append(L.uid[q])
			out.append(L.stk[q])
			out.append(pos - lo)
			n += 1
	out[0] = n
	return out


## How many items and lines (for tests and probes).
func stats() -> Dictionary:
	var lines := 0
	var asleep := 0
	var flowing := 0
	var items := 0
	for L in _lines:
		if L == null:
			continue
		lines += 1
		items += L.uid.size()
		if L.due < 0:
			asleep += 1
		elif L.mode == 1:
			flowing += 1
	return {
		"lanes": _key_idx.size(), "lines": lines, "items": items, "asleep": asleep, "flowing": flowing,
		"n_drop_hold": n_drop_hold, "n_side_cut": n_side_cut, "n_side_ask": n_side_ask,
		"n_side_read": n_side_read, "n_side_read_wide": n_side_read_wide,
		"n_side_keep_joined": n_side_keep_joined, "n_load_hold": n_load_hold, "n_woke": n_woke,
	}


# ======================================================================== queue

func _enqueue(at_tick: int, kind: int, data: Array) -> void:
	if not _queue.has(at_tick):
		_queue[at_tick] = []
	_queue[at_tick].append([at_tick, _qseq, kind, data])
	_qseq += 1


## Applies what was queued for ticks up to `now`, in the order it was queued (seq). Queued by tick: it
## used to scan (and rebuild) one list of every queued event each tick.
func _apply_queue(now: int) -> void:
	if _queue.is_empty():
		return
	var due: Array = []
	for t in _queue.keys():
		if int(t) <= now:
			due.append_array(_queue[t])
			_queue.erase(t)
	if due.is_empty():
		return
	if take_line:
		# (By tick, a tick's takes first, then as they came.)
		due.sort_custom(func(a: Array, b: Array) -> bool:
			if a[0] != b[0]:
				return a[0] < b[0]
			# ((belt-predict P7) A tick's claims before anything else of it: they check the simulation as stepped.)
			var ca: bool = a[2] == 12
			if ca != (b[2] == 12):
				return ca
			var ta: bool = a[2] == 5
			if ta != (b[2] == 5):
				return ta
			return a[1] < b[1])
	else:
		var claims := false
		for q in due:
			if int(q[2]) == 12:
				claims = true
				break
		if claims:
			# ((belt-predict P7) With claims due: by tick, a tick's claims first, then as they came.)
			due.sort_custom(func(a: Array, b: Array) -> bool:
				if a[0] != b[0]:
					return a[0] < b[0]
				var ca: bool = a[2] == 12
				if ca != (b[2] == 12):
					return ca
				return a[1] < b[1])
		else:
			due.sort_custom(func(a: Array, b: Array) -> bool: return a[1] < b[1])
	if rescue_seen and read_conserve:
		# (The whole batch's reads count as seen before any is applied: a pickup belt's read and its
		# feeder's come in one update, either first.)
		for q in due:
			if int(q[2]) == 0:
				var data: Array = q[3]
				_note_seen(int(data[0]), int(q[0]), data[1])
	if split_pack_fix:
		_batch_reads.clear()
		for q in due:
			if int(q[2]) == 0:
				_batch_reads[int((q[3] as Array)[0])] = true
	if split_reconcile and not _splitters.is_empty():
		_sx_batch.clear()
		for q in due:
			if int(q[2]) == 0:
				var d2: Array = q[3]
				var li2: int = _key_idx.get(int(d2[0]), -1)
				if li2 >= 0 and (l_kind[li2] == SPLIT_IN or l_kind[li2] == SPLIT_OUT):
					var its2: PackedInt64Array = d2[1]
					for k2 in range(0, its2.size(), 4):
						_sx_batch[its2[k2]] = PackedInt64Array([int(d2[0]), int(q[0])])
	for q in due:
		var data: Array = q[3]
		_read_t = int(q[0])
		match int(q[2]):
			0:
				if not _qload.is_empty():
					var ql: Array = _qload.get(int(data[0]), [])
					if not ql.is_empty():
						ql.remove_at(0)
						if ql.is_empty():
							_qload.erase(int(data[0]))
				var li: int = _key_idx.get(int(data[0]), -1)
				if read_age and li >= 0 and int(q[0]) < l_read[li]:
					n_stale_dropped += 1
					continue
				if li >= 0 and int(q[0]) > l_read[li]:
					l_read[li] = int(q[0])
				# (belt-all) With --belt-verify-lane, predicted puts take the game's ids first, so an agreeing read
				# never renames a prediction past _pred (PROGRESS.md#belt-all, interactions).
				var pred_done := false
				var ldr_done := false
				var hsw_done := false
				if verify_lane and not _ldr.is_empty():
					_ldr_read(int(data[0]), int(q[0]), data[1])
					ldr_done = true
				if verify_lane and not _pred.is_empty():
					_pred_read(int(data[0]), int(q[0]), data[1])
					pred_done = true
				if verify_lane and verify_hand and not _hsw_prov.is_empty():
					_hsw_read(int(data[0]), int(q[0]), data[1])
					hsw_done = true
				# ((belt-predict P7, --belt-verify-lane) A grouped lane's read that agrees as drawn: ids only.)
				if verify_lane and _vskip(q, li, now):
					if not _pred_keep.is_empty():
						_pred_after_read()
					if not _hsw_keep.is_empty():
						_hsw_after_read()
					continue
				_vcount("read_applied")
				n_reads_applied += 1
				if verify_stats_on and li >= 0 and not _lane_is(li, data[1]):
					var vl: PackedInt64Array = _vlane.get(int(data[0]), PackedInt64Array([0, 0, 0, 0, 0, 0, 0]))
					vl[0] += 1
					_vs["rw_all"] = int(_vs.get("rw_all", 0)) + 1
					if int(_vevent.get(int(data[0]), -(1 << 40))) < int(q[0]) - VERIFY_UNTOUCHED:
						_vs["rw_untouched"] = int(_vs.get("rw_untouched", 0)) + 1
						vl[1] += 1
					if int(q[0]) == now:
						var dd := _lane_diff(li, data[1])
						if dd[0] >= 1:
							vl[2 + dd[0]] += 1
						if dd[0] == 3:
							vl[6] += dd[1]
					_vlane[int(data[0])] = vl
				if not ldr_done and not _ldr.is_empty():
					_ldr_read(int(data[0]), int(q[0]), data[1])
				if not pred_done and not _pred.is_empty():
					_pred_read(int(data[0]), int(q[0]), data[1])
				if not hsw_done and verify_hand and not _hsw_prov.is_empty():
					_hsw_read(int(data[0]), int(q[0]), data[1])
				_apply_load(int(data[0]), data[1])
				if not _pred_keep.is_empty():
					_pred_after_read()
				if not _hsw_keep.is_empty():
					_hsw_after_read()
			1:
				if verify_lane and _vskip(q, _key_idx.get(int(data[0]), -1), now):
					continue
				_apply_check(int(data[0]), int(data[1]), int(data[2]), int(data[3]), int(data[4]), int(data[5]))
			2:
				if verify_summary or verify_stats_on:
					for j in range(1, 9):
						_vmark(int(data[0]) * 8 + j, int(q[0]))
				_apply_off(int(data[0]), bool(data[1]))
			3:
				set_lane(int(data[0]), int(data[1]), int(data[2]), int(data[3]), data[4], data[5], data[6], int(data[7]), int(data[8]))
				set_out_edge(int(data[0]), bool(data[9]))
				_vmark(int(data[0]), int(q[0]))
			4:
				var li4: int = _key_idx.get(int(data[0]), -1)
				if verify_hand and not _hsw_prov.is_empty() and li4 >= 0 and l_kind[li4] == SPLIT_IN and not (data[1] as PackedInt64Array).is_empty():
					_hsw_read(int(data[0]), int(q[0]), data[1])
				if verify_lane and _vskip(q, li4, now):
					if not _hsw_keep.is_empty():
						_hsw_after_read()
					continue
				_apply_hold(int(data[0]), data[1])
				if not _hsw_keep.is_empty():
					_hsw_after_read()
			5:
				if verify_summary or verify_stats_on:
					for j in range(1, 9):
						_vmark(int(data[0]) * 8 + j, int(q[0]))
				var nt := _take_left(int(data[0]), int(q[1]), int(data[2])) if take_first else int(data[2])
				if nt > 0:
					_apply_take(int(q[0]), int(data[0]), int(data[1]), nt, int(data[3]), int(data[4]), int(data[5]),
						int(data[6]) if data.size() > 6 else 0, int(data[7]) if data.size() > 7 else 0)
			6:
				_vmark(int(data[0]), int(q[0]))
				_apply_put(int(q[0]), int(data[0]), int(data[1]), int(data[2]), int(data[3]), int(data[4]), int(data[5]))
			7:
				if (verify_summary or verify_stats_on) and _uid_line.has(int(data[0])):
					_vmark_line(int(_uid_line[int(data[0])]), int(q[0]))
				_take_one(int(data[0]), int(q[0]))
			8:
				_pred_put(int(q[0]), int(data[0]), int(data[1]), int(data[2]), int(data[3]), int(data[4]), int(data[5]))
			9:
				_pred_sv(int(data[0]), int(data[1]), int(data[2]), int(q[0]))
			12:
				if verify_summary:
					_apply_claim(q, now)
			13:
				if verify_hand and not _hsw_prov.is_empty():
					var ga: PackedInt64Array = data[1]
					var gx := 0
					while gx + 2 <= ga.size():
						var gn := int(ga[gx + 1])
						if gn < 0 or gx + 2 + gn * 4 > ga.size():
							break
						_hsw_read(int(ga[gx]), int(q[0]), ga.slice(gx + 2, gx + 2 + gn * 4))
						gx += 2 + gn * 4
				_apply_group(q, now)
				if not _hsw_keep.is_empty():
					_hsw_after_read()
			10:
				_pred_take(int(q[0]), int(data[0]), int(data[1]), int(data[2]))
			11:
				_pred_untake(int(data[0]), int(data[1]))
			14:
				_ldr_sv(int(data[0]), int(data[1]), int(data[2]), int(data[3]), int(q[0]))
			15:
				_hsw_put(int(data[0]), int(data[1]))
	_read_t = -1
	if not _batch_reads.is_empty():
		_batch_reads.clear()
	if not _sx_batch.is_empty():
		_sx_batch.clear()


## (rescue_seen) Item uid left the belts.
func _forget_seen(uid: int) -> void:
	if not _seen.is_empty():
		_seen.erase(uid)
	if not _strikes.is_empty():
		_strikes.erase(uid)


## (rescue_seen) A read of lane `key` as of tick t listed these items ([uid, item, pos, stack, ...]).
func _note_seen(key: int, t: int, items: PackedInt64Array) -> void:
	var i: int = _key_idx.get(key, -1)
	if i < 0:
		return
	if t > l_seen[i]:
		l_seen[i] = t
	if items.is_empty():
		if t > l_empty[i]:
			l_empty[i] = t
	elif t >= l_empty[i]:
		l_empty[i] = -1
	for k in items.size() / 4:
		var u: int = items[k * 4]
		var e: Variant = _seen.get(u)
		if e == null or t >= int((e as PackedInt64Array)[1]):
			_seen[u] = PackedInt64Array([key, t, items[k * 4 + 2]])


## (rescue_seen) Whether item `uid`, which a read of the lane at line L's [lo, hi) hasn't, may be put back
## out of it into lane `to` (-1: not known) at line position `at` (-1: not judged by place).
func _may_rescue(uid: int, L: Line, to: int, at: int, feeder := true, empty := false, step := 0) -> bool:
	var max_strikes := (1 if empty else RESCUE_STRIKES - 1) if take_sync else (RESCUE_STRIKES - 1)
	if int(_strikes.get(uid, 0)) >= max_strikes:
		return false
	var rt := _read_t if _read_t >= 0 else tick
	var e: Variant = _seen.get(uid)
	if to >= 0:
		var seen_min := (rt - 2) if take_sync else rt
		if l_seen[to] >= seen_min:
			# (Read as of this read's tick, or 1-2 ticks earlier, or later: did that read list it?)
			if e == null:
				return false
			var s: PackedInt64Array = e
			if s[0] != l_key[to] or s[1] < l_seen[to]:
				return false
		if take_sync and feeder and empty and l_empty[to] >= 0 and rt - l_empty[to] <= EMPTY_SEEN_TICKS:
			if e == null:
				return false
			var s_e: PackedInt64Array = e
			if s_e[0] != l_key[to] or s_e[1] < l_empty[to]:
				return false
		if take_sync and take_line and not _qload.is_empty():
			var ql: Array = _qload.get(l_key[to], [])
			for qe: Array in ql:
				var qt := int(qe[0])
				if qt < rt - 2 or qt > rt + 2:
					continue
				var qits: PackedInt64Array = qe[1]
				var found := false
				for k in qits.size() / 4:
					if qits[k * 4] == uid:
						found = true
						break
				if not found:
					return false
				break
	if at >= 0 and e != null:
		var s2: PackedInt64Array = e
		var li: int = _key_idx.get(s2[0], -1)
		if li >= 0 and l_line[li] == L.id:
			var seen_pos := l_base[li] + int(s2[2])
			if at > seen_pos + GAP:
				return false
			if take_sync and not feeder and step > 0 and seen_pos - at > maxi(rt - int(s2[1]), 0) * step + GAP:
				return false
	return true


func _sweep_hand_dedup() -> void:
	if _hand_dedup_sweep < 0:
		_hand_dedup_sweep = tick
		return
	if tick - _hand_dedup_sweep < HAND_DEDUP_TTL:
		return
	_hand_dedup_sweep = tick
	for k in _put_seen.keys():
		if tick - int(_put_seen[k]) > HAND_DEDUP_TTL:
			_put_seen.erase(k)
	for k in _take_seen.keys():
		var ts: PackedInt64Array = _take_seen[k]
		if tick - int(ts[0]) > HAND_DEDUP_TTL:
			_take_seen.erase(k)


## (take_at) The take, on the tick it is applied at (its own, or later when it came late: an item that moved
## on since is looked for that much further on too).
func _apply_take(at: int, unit: int, item: int, n: int, hx: int, hy: int, ins: int, unc := 0, src := 0) -> void:
	if hand_dedup and ins != 0 and _take_seen.has(ins):
		var ts: PackedInt64Array = _take_seen[ins]
		if absi(at - int(ts[0])) <= 1 and (src == 0 or int(ts[1]) == 0):
			return
	var got := _take_rescued(at, unit, item, n, hx, hy, ins, unc) if take_first else 0
	if got < maxi(n, 1) and take_line and not _qload.is_empty():
		got += _take_known(at, unit, item, maxi(n, 1) - got, hx, hy, ins, unc)
	if got < maxi(n, 1):
		var nc := _take_cands(at, unit, item, hx, hy, false, unc)
		if nc < 0:
			if got == 0:
				_hand_out(0, at, ins, l_key[_tc_lane], 0, HAND_READ)
		elif nc == 0:
			if got == 0:
				_hand_out(0, at, ins, l_key[_tc_lane] if _tc_lane >= 0 else 0, 0, HAND_NONE)
		else:
			for k in nc:
				if got >= maxi(n, 1):
					break
				_take_one(_tc_u[k], at)
				_hand_out(_tc_u[k], at, ins, l_key[_tc_l[k]], _tc_p[k], HAND_TAKEN)
				got += maxi(_tc_s[k], 1)
	if hand_dedup and ins != 0 and got > 0:
		_take_seen[ins] = PackedInt64Array([at, src])
		_sweep_hand_dedup()


## (take_line) The take by what the game says: the first read of each of the belt's lanes that is queued
## for the take's tick or up to TAKE_EVIDENCE ticks on (the bridge reads an inserter's belt when its hand
## changed) lists the lane without the taken item. Of the lane's items of the take's kind that such a read
## hasn't, within the hand's reach as the take's own search has them, the nearest the hand go, up to `n`
## (counting stacks). Returns how many it took: 0 when no such read has come, or it lacks nothing there.
func _take_known(at: int, unit: int, item: int, n: int, hx: int, hy: int, ins: int, unc := 0) -> int:
	var known := {}  # lane index -> {uid: true} the read's items
	var known_t := {}  # lane index -> read tick e[0]
	for ln in range(1, 9):
		var ql: Array = _qload.get(unit * 8 + ln, [])
		for e: Array in ql:
			if int(e[0]) < at or int(e[0]) > at + TAKE_EVIDENCE:
				continue
			var i: int = _key_idx.get(unit * 8 + ln, -1)
			if i >= 0:
				var has := {}
				var its: PackedInt64Array = e[1]
				for k in its.size() / 4:
					has[its[k * 4]] = true
				known[i] = has
				known_t[i] = int(e[0])
			break
	if known.is_empty():
		return 0
	var nc := _take_cands(at, unit, item, hx, hy, true, unc)
	var us := PackedInt64Array()
	var ss := PackedInt32Array()
	var ls := PackedInt32Array()
	var ps := PackedInt32Array()
	for k in nc:
		var li := _tc_l[k]
		if known.has(li) and not (known[li] as Dictionary).has(_tc_u[k]):
			if take_sync:
				var rt_k := int(known_t[li])
				if _tc_raw_p[k] - l_step[li] * (rt_k - tick) < 0:
					continue
			us.append(_tc_u[k])
			ss.append(_tc_s[k])
			ls.append(li)
			ps.append(_tc_p[k])
	var got := 0
	for k in us.size():
		if got >= n:
			break
		_take_one(us[k], at)
		_hand_out(us[k], at, ins, l_key[ls[k]], ps[k], HAND_TAKEN)
		n_take_known += 1
		got += maxi(ss[k], 1)
	return got


## (--inserter-handoff) The items take_at would take on `at_tick` as the lines stand now (a tick still to
## come: each looked for where it will be by then, at its lane's speed), changing nothing: the drawing hides
## them as the hand closes even when the simulation gets to that tick only after the drawn clock does (the
## take on its tick is what counts: one it took instead is shown again).
func peek_take(at_tick: int, unit: int, item: int, n: int, hx: int, hy: int, unc := 0) -> PackedInt64Array:
	var out := PackedInt64Array()
	var nc := _take_cands(at_tick, unit, item, hx, hy, false, unc)
	var got := 0
	for k in maxi(nc, 0):
		if got >= maxi(n, 1):
			break
		out.append(_tc_u[k])
		got += maxi(_tc_s[k], 1)
	return out


## (take_at, peek_take) The items of kind `item` (0: any) within TAKE_REACH of the hand at (hx, hy) on belt
## `unit`'s lanes on tick `at` (the lines stand at `tick`: an item is looked for where it was or will be
## then, moved at its lane's speed), nearest first (then by uid: the same in both twins), in _tc_u (uid),
## _tc_s (stack), _tc_l (lane), _tc_p (line position on it now). Returns how many; -1 when a read of one
## of the lanes as of `at` or later was applied (_tc_lane that lane; not with `ignore_read`: _takes_first);
## _tc_lane the first lane looked at.
var _tc_u := PackedInt64Array()
var _tc_s := PackedInt32Array()
var _tc_l := PackedInt32Array()
var _tc_p := PackedInt32Array()
var _tc_raw_p := PackedInt32Array()
var _tc_lane := -1
func _take_cands(at: int, unit: int, item: int, hx: int, hy: int, ignore_read := false, unc := 0) -> int:
	_relink()
	_tc_u = PackedInt64Array()
	_tc_s = PackedInt32Array()
	_tc_l = PackedInt32Array()
	_tc_p = PackedInt32Array()
	_tc_raw_p = PackedInt32Array()
	_tc_lane = -1
	var lanes := PackedInt32Array()
	var first_read := -1
	for ln in range(1, 9):
		var i: int = _key_idx.get(unit * 8 + ln, -1)
		if i < 0 or l_alive[i] == 0 or l_kind[i] == UG_HIDDEN or l_line[i] < 0 or _lines[l_line[i]] == null:
			continue
		if l_read[i] >= at and not ignore_read:
			if not take_sync:
				_tc_lane = i
				return -1
			if first_read < 0:
				first_read = i
			continue
		lanes.append(i)
	if lanes.is_empty():
		if first_read >= 0:
			_tc_lane = first_read
			return -1
		return 0
	_tc_lane = lanes[0]
	var dt := tick - at
	var lead := TAKE_LEAD_SYNC if take_sync else TAKE_LEAD
	var reach := (TAKE_REACH_SYNC + mini(maxi(unc, 0), 4) * 128) if take_sync else TAKE_REACH
	if verify_hand and unc > 4:
		var unc_cap := mini(unc, 12)
		lead = maxi(lead, unc_cap)
		reach = (TAKE_REACH_SYNC if take_sync else TAKE_REACH) + unc_cap * 128
	var cd := PackedFloat64Array()
	var reach2 := float(reach) * float(reach)
	for i in lanes:
		_project(i, float(hx), float(hy))
		var ph := _pj_pos
		var dl2 := _pj_d2
		if dl2 <= reach2:
			var moved := float(dt * l_step[i])
			var L: Line = _lines[l_line[i]]
			_materialize(L, tick)
			var lo := l_base[i]
			var hi := lo + l_len[i]
			# (take_edge) And the items the line ran on over the belt's front edge since the take's tick (with
			# TAKE_LEAD ticks' slack): on it then.
			var back := l_step[i] * (maxi(dt, 0) + lead) if take_edge else 0
			var pos := L.f
			for j in L.uid.size():
				if j > 0:
					pos += L.gap[j]
				if pos < lo - back:
					continue
				if pos >= hi:
					break
				if item > 0 and L.itm[j] != item:
					continue
				var p := float(pos - lo)
				var da := absf(p - ph)
				if dt != 0:
					da = minf(da, absf(p - (ph - moved)))
				var d2 := dl2 + da * da
				if d2 > reach2:
					continue
				var k := cd.size()
				while k > 0 and (cd[k - 1] > d2 or (cd[k - 1] == d2 and _tc_u[k - 1] > L.uid[j])):
					k -= 1
				cd.insert(k, d2)
				_tc_u.insert(k, L.uid[j])
				_tc_s.insert(k, L.stk[j])
				_tc_l.insert(k, i)
				_tc_p.insert(k, maxi(pos - lo, 0))
				_tc_raw_p.insert(k, pos - lo)
		if take_sync and take_edge:
			for f in l_feeders[i]:
				if f < 0 or l_alive[f] == 0 or l_kind[f] == UG_HIDDEN or l_line[f] < 0 or _lines[l_line[f]] == null:
					continue
				if l_read[f] >= at and not ignore_read:
					continue
				if lanes.has(f):
					continue
				_project(f, float(hx), float(hy))
				var fph := _pj_pos
				var fdl2 := _pj_d2
				if fdl2 > reach2:
					continue
				var fmoved := float(dt * l_step[f])
				var FL: Line = _lines[l_line[f]]
				_materialize(FL, tick)
				var flo := l_base[f]
				var fhi := flo + mini(l_len[f], l_step[f] * (maxi(-dt, 0) + lead))
				var fpos := FL.f
				for j in FL.uid.size():
					if j > 0:
						fpos += FL.gap[j]
					if fpos < flo:
						continue
					if fpos >= fhi:
						break
					if item > 0 and FL.itm[j] != item:
						continue
					if _tc_u.has(FL.uid[j]):
						continue
					var fp := float(fpos - flo)
					var fda := absf(fp - fph)
					if dt != 0:
						fda = minf(fda, absf(fp - (fph - fmoved)))
					var fd2 := fdl2 + fda * fda
					if fd2 > reach2:
						continue
					var k := cd.size()
					while k > 0 and (cd[k - 1] > fd2 or (cd[k - 1] == fd2 and _tc_u[k - 1] > FL.uid[j])):
						k -= 1
					cd.insert(k, fd2)
					_tc_u.insert(k, FL.uid[j])
					_tc_s.insert(k, FL.stk[j])
					_tc_l.insert(k, f)
					_tc_p.insert(k, maxi(fpos - flo, 0))
					_tc_raw_p.insert(k, fpos - flo)
	return cd.size()


## (put_at) The put, on the tick it is applied at (later when it came late: moved on as far as its lane
## goes meanwhile).
func _apply_put(at: int, key: int, uid: int, item: int, stack: int, pos: int, ins: int) -> void:
	if _uid_line.has(uid):
		if hand_dedup:
			_put_seen[uid] = at
			_sweep_hand_dedup()
		_hand_out(uid, at, ins, key, pos, HAND_HAD)
		return
	if hand_dedup and _put_seen.has(uid):
		if tick - int(_put_seen[uid]) <= HAND_DEDUP_TTL:
			_hand_out(uid, at, ins, key, pos, HAND_HAD)
			return
	_relink()
	var i: int = _key_idx.get(key, -1)
	if i < 0 or l_alive[i] == 0 or l_line[i] < 0 or _lines[l_line[i]] == null:
		_hand_out(uid, at, ins, key, pos, HAND_NO_LANE)
		return
	var p := clampi(pos - maxi(0, tick - at) * l_step[i], 0, maxi(l_len[i] - 1, 0))
	if walk_fix and gap_walk and ins != 0 and tick > at:
		var L: Line = _lines[l_line[i]]
		_materialize(L, tick)
		var lo := l_base[i]
		var lp := lo + p
		var x := L.f
		for j in L.uid.size():
			if j > 0:
				x += L.gap[j]
			if x <= lp:
				if lp - x < GAP and L.uid[j] != uid:
					lp = x + GAP
			else:
				break
		var p_hi := maxi(p, mini(pos, maxi(l_len[i] - 1, 0)))
		p = clampi(lp - lo, p, p_hi)
	put_item(key, uid, item, stack, p)
	if hand_dedup:
		_put_seen[uid] = at
		_sweep_hand_dedup()
	if drop_hold and not gap_walk and ins == 0 and uid < DROP_OWN_UID0:
		_hold_drop(uid)
	_hand_out(uid, at, ins, key, p, HAND_PUT)


## (drop_hold) Item `uid`, just put by hand: held if under GAP behind the item ahead on its line, and the item behind it
## held if under GAP behind it (the game's items stand till 64 apart; a line otherwise moves them as one block).
func _hold_drop(uid: int) -> void:
	var id: int = _uid_line.get(uid, -1)
	if id < 0 or _lines[id] == null:
		return
	_drop_held[uid] = tick
	var L: Line = _lines[id]
	if _drop_hold_on(L, tick):
		_touched(L, tick)


## (drop_hold) Whether line A holds an item a hand's put held that is still under GAP behind the item ahead (stepped
## every tick then); held items that are not (or that left, or held DROP_HOLD_MAX ticks) are let go.
func _drop_hold_on(A: Line, t: int) -> bool:
	var under := false
	for u: int in _drop_held.keys():
		var id: int = _uid_line.get(u, -1)
		if id < 0 or t - int(_drop_held[u]) > DROP_HOLD_MAX:
			_drop_held.erase(u)
			if id >= 0 and _lines[id] != null:
				(_lines[id] as Line).holds.erase(u)
			continue
		if id != A.id:
			continue
		var j := A.uid.find(u)
		if j < 0:
			continue
		# (Never against one of belt_items.gd's stand-ins, in front or behind: the game has nothing there. Looked at
		# again once it has left.)
		if j > 0 and A.gap[j] < GAP and A.uid[j - 1] < DROP_OWN_UID0:
			A.holds[u] = true
			under = true
		else:
			A.holds.erase(u)
		if j + 1 < A.uid.size() and A.gap[j + 1] < GAP and A.uid[j + 1] < DROP_OWN_UID0:
			var b: int = A.uid[j + 1]
			A.holds[b] = true
			if not _drop_held.has(b):
				_drop_held[b] = int(_drop_held[u])
			under = true
	return under


## Where (hx, hy) (1/256 tile) is along lane i (by its exit, middle and entry): _pj_pos the line position
## on the lane, _pj_d2 the squared distance from it (floats: doubles, as the C++ twin's).
var _pj_pos := 0.0
var _pj_d2 := 0.0
var _pj_qx := 0.0
var _pj_qy := 0.0
func _project(i: int, hx: float, hy: float) -> void:
	var half := float(l_len[i]) * 0.5
	_pj_pos = 0.0
	_pj_d2 = INF
	_pj_qx = 0.0
	_pj_qy = 0.0
	for s in 2:
		var ax := float(l_x0[i] if s == 0 else l_xm[i])
		var ay := float(l_y0[i] if s == 0 else l_ym[i])
		var bx := float(l_xm[i] if s == 0 else l_x1[i])
		var by := float(l_ym[i] if s == 0 else l_y1[i])
		var dx := bx - ax
		var dy := by - ay
		var ll := dx * dx + dy * dy
		var t := 0.0
		if ll > 0.0:
			t = clampf(((hx - ax) * dx + (hy - ay) * dy) / ll, 0.0, 1.0)
		var qx := ax + dx * t - hx
		var qy := ay + dy * t - hy
		var d2 := qx * qx + qy * qy
		if d2 < _pj_d2:
			_pj_pos = half * (float(s) + t)
			_pj_d2 = d2
			_pj_qx = ax + dx * t
			_pj_qy = ay + dy * t


## (take_at) One item off the belts, gone on tick `at`.
func _take_one(uid: int, at: int, why := 1) -> void:
	var id: int = _uid_line.get(uid, -1)
	if id < 0:
		return
	var L: Line = _lines[id]
	_materialize(L, tick)
	var j := L.uid.find(uid)
	if j >= 0:
		_remove_at(L, j)
	_uid_line.erase(uid)
	L.holds.erase(uid)
	_forget_seen(uid)
	if verify_hand and not _hsw_prov.is_empty():
		_hsw_prov.erase(uid)
	if emit_changes:
		out_gone.append(uid)
		out_gone_tick.append(at)
		out_gone_at.append(out_uid.size())
		out_gone_why.append(why)
	_touched(L, tick)


## (take_first) A queued take (its seq) being applied: how many items it has left to take (0: a read that came
## first made it), and it leaves the list; `n` when it isn't listed (queued with take_first off).
func _take_left(unit: int, seq: int, n: int) -> int:
	var list: Array = _takes.get(unit, [])
	for k in list.size():
		var e: Array = list[k]
		if int(e[0]) == seq:
			list.remove_at(k)
			if list.is_empty():
				_takes.erase(unit)
			return int(e[3])
	return n


## (take_first) Before a read of lane i (its items `items`, at this tick): the takes queued for its belt up to
## TAKE_LEAD ticks on take, as each would choose, those of the lane's items the read hasn't: the game's hand
## took them before the bridge read the lane. Gone on the take's tick; the take keeps what is left of its count.
func _takes_first(i: int, items: PackedInt64Array) -> void:
	var unit := _unit(l_key[i])
	if not _takes.has(unit):
		return
	var lead := TAKE_LEAD_SYNC if take_sync else TAKE_LEAD
	var loaded := {}
	for k in items.size() / 4:
		loaded[items[k * 4]] = true
	for e: Array in (_takes[unit] as Array):
		var left := int(e[3])
		var at := int(e[1])
		var unc_e := int(e[7]) if e.size() > 7 else 0
		var e_lead := maxi(lead, mini(unc_e, 12) if verify_hand and unc_e > 4 else 0)
		if left <= 0 or at > tick + e_lead:
			continue
		var e_ins := int(e[6])
		var e_src := int(e[8]) if e.size() > 8 else 0
		if hand_dedup and e_ins != 0 and _take_seen.has(e_ins):
			var ts: PackedInt64Array = _take_seen[e_ins]
			if absi(at - int(ts[0])) <= 1 and (e_src == 0 or int(ts[1]) == 0):
				continue
		var nc := _take_cands(at, unit, int(e[2]), int(e[4]), int(e[5]), true, unc_e)
		var got := 0
		for k in nc:
			if got >= maxi(left, 1):
				break
			if _tc_l[k] != i or loaded.has(_tc_u[k]):
				continue
			_take_one(_tc_u[k], at)
			_hand_out(_tc_u[k], at, e_ins, l_key[i], _tc_p[k], HAND_TAKEN)
			n_take_read += 1
			got += maxi(_tc_s[k], 1)
		if got > 0:
			e[3] = maxi(left, 1) - got
			if hand_dedup and e_ins != 0 and int(e[3]) <= 0:
				_take_seen[e_ins] = PackedInt64Array([at, e_src])
				_sweep_hand_dedup()


func _prune_rescued(i: int, items := PackedInt64Array()) -> void:
	if not _rescued.has(i):
		return
	var seen_now := {}
	for k in items.size() / 4:
		seen_now[items[k * 4]] = true
	var min_rt := tick - RESCUE_WINDOW
	var kept: Array = []
	for r: Array in (_rescued[i] as Array):
		if int(r[0]) < min_rt:
			continue
		if seen_now.is_empty():
			kept.append(r)
			continue
		var ru: PackedInt64Array = r[1]
		var ri: PackedInt32Array = r[2]
		var rs: PackedInt32Array = r[3]
		var rp: PackedInt32Array = r[4]
		var rf: PackedByteArray = r[5]
		var any_drop := false
		for k in ru.size():
			if seen_now.has(ru[k]):
				any_drop = true
				break
		if not any_drop:
			kept.append(r)
			continue
		var nu := PackedInt64Array()
		var ni := PackedInt32Array()
		var ns := PackedInt32Array()
		var np := PackedInt32Array()
		var nf := PackedByteArray()
		for k in ru.size():
			if seen_now.has(ru[k]):
				continue
			nu.append(ru[k])
			ni.append(ri[k])
			ns.append(rs[k])
			np.append(rp[k])
			nf.append(rf[k])
		if not nu.is_empty():
			kept.append([r[0], nu, ni, ns, np, nf])
	if kept.is_empty():
		_rescued.erase(i)
	else:
		_rescued[i] = kept


## (take_first) Lane i's read just moved these items out of it (_rescue: P against `before`): kept for a take of
## its belt that comes after it (_take_rescued). (rescue_seen) And those it let go instead (`denied`, indices in
## the line): a take that comes late still takes them, its hand the item's (flag 1; 2 once taken).
func _note_rescued(i: int, L: Line, P: PackedInt32Array, before: PackedInt32Array, lo: int, hi: int,
		denied := PackedInt32Array(), gone_between := {}, items := PackedInt64Array()) -> void:
	var u := PackedInt64Array()
	var it := PackedInt32Array()
	var st := PackedInt32Array()
	var p := PackedInt32Array()
	var fl := PackedByteArray()
	var dn := {}
	for j in denied:
		dn[j] = true
	for j in P.size():
		if take_sync:
			if not (before[j] < hi and (before[j] >= lo or (lo == 0 and before[j] < 0))):
				continue
			if not dn.has(j) and (P[j] == before[j] or gone_between.has(j)):
				continue
		elif P[j] == before[j] and not dn.has(j):
			continue
		u.append(L.uid[j])
		it.append(L.itm[j])
		st.append(L.stk[j])
		p.append(before[j] - lo)
		fl.append(1 if dn.has(j) else 0)
	if not take_sync:
		if u.is_empty():
			_rescued.erase(i)
		else:
			_rescued[i] = [[tick, u, it, st, p, fl]]
		return
	var strip := PackedInt64Array()
	strip.append_array(u)
	for k in items.size() / 4:
		strip.append(items[k * 4])
	if not strip.is_empty():
		var strip_items := PackedInt64Array()
		for su in strip:
			strip_items.append_array([su, 0, 0, 0])
		_prune_rescued(i, strip_items)
	else:
		_prune_rescued(i)
	if not u.is_empty():
		var recs: Array = _rescued.get(i, [])
		recs.append([tick, u, it, st, p, fl])
		_rescued[i] = recs


## (take_first) A take whose belt was read as of its tick or later before it came (or a tick or two before it,
## stamped late): the items those reads moved out of their lanes (_rescue) that the hand was near, nearest
## first, up to its count, wherever they are now. Returns how many it took (counting stacks).
func _take_rescued(at: int, unit: int, item: int, n: int, hx: int, hy: int, ins: int, unc := 0) -> int:
	if _rescued.is_empty():
		return 0
	_relink()
	var lead := TAKE_LEAD_SYNC if take_sync else TAKE_LEAD
	var reach := (TAKE_REACH_SYNC + mini(maxi(unc, 0), 4) * 128) if take_sync else TAKE_REACH
	if verify_hand and unc > 4:
		var unc_cap := mini(unc, 12)
		lead = maxi(lead, unc_cap)
		reach = (TAKE_REACH_SYNC if take_sync else TAKE_REACH) + unc_cap * 128
	var reach2 := float(reach) * float(reach)
	var cd := PackedFloat64Array()
	var cu := PackedInt64Array()
	var cs := PackedInt32Array()
	var cl := PackedInt32Array()
	var cp := PackedInt32Array()
	var cr := PackedInt32Array()  # (the record's lane)
	for ln in range(1, 9):
		var i: int = _key_idx.get(unit * 8 + ln, -1)
		if i < 0:
			continue
		# (take_edge) And what a read of the lane ahead (another belt's) moved back out of it that was on this belt
		# at the take's tick, the lines having run it on over the edge: its places there less that lane's length
		# are this lane's, past its front.
		var srcs := PackedInt32Array([i])
		if take_edge and l_next[i] >= 0 and _unit(l_key[l_next[i]]) != unit:
			srcs.append(l_next[i])
		for src in srcs:
			if not _rescued.has(src):
				continue
			var recs: Array = _rescued[src]
			for ri_idx in range(recs.size() - 1, -1, -1):
				var r: Array = recs[ri_idx]
				var rt: int = r[0]
				if rt < at - lead or rt > at + RESCUE_WINDOW:
					continue
				_project(i, float(hx), float(hy))
				var ph := _pj_pos
				var dl2 := _pj_d2
				if dl2 > reach2:
					continue
				var off := 0 if src == i else -l_len[src]
				var back := l_step[i] * (maxi(rt - at, 0) + lead)
				var moved := float((rt - at) * l_step[i])
				var ru: PackedInt64Array = r[1]
				var ri: PackedInt32Array = r[2]
				var rs: PackedInt32Array = r[3]
				var rp: PackedInt32Array = r[4]
				var rf: PackedByteArray = r[5]
				for k in ru.size():
					if item > 0 and ri[k] != item or not (_uid_line.has(ru[k]) or rf[k] == 1):
						continue
					if cu.has(ru[k]):
						continue  # (a denied item in two lanes' records)
					var q := rp[k] + off
					if src != i and q < -back:
						continue
					var p := float(q)
					var da := absf(p - ph)
					if rt != at:
						da = minf(da, absf(p - (ph - moved)))
					var d2 := dl2 + da * da
					if d2 > reach2:
						continue
					var x := cd.size()
					while x > 0 and (cd[x - 1] > d2 or (cd[x - 1] == d2 and cu[x - 1] > ru[k])):
						x -= 1
					cd.insert(x, d2)
					cu.insert(x, ru[k])
					cs.insert(x, rs[k])
					cl.insert(x, i)
					cp.insert(x, rp[k] if src == i else maxi(q, 0))
					cr.insert(x, src)
	var got := 0
	for k in cd.size():
		if got >= maxi(n, 1):
			break
		if _uid_line.has(cu[k]):
			_take_one(cu[k], at)
		# (rescue_seen: a denied item, gone at its read: the hand's now, once.)
		var recs2: Array = _rescued.get(cr[k], [])
		for r2: Array in recs2:
			var f2: PackedByteArray = r2[5]
			var at2 := (r2[1] as PackedInt64Array).find(cu[k])
			if at2 >= 0:
				if f2[at2] == 1:
					f2[at2] = 2
					r2[5] = f2
				break
		_hand_out(cu[k], at, ins, l_key[cl[k]], cp[k], HAND_TAKEN)
		n_take_rescued += 1
		got += maxi(cs[k], 1)
	return got


func _hand_out(uid: int, at: int, ins: int, key: int, pos: int, why: int) -> void:
	n_hand[why] += 1
	if not emit_changes:
		return
	out_hand_uid.append(uid)
	out_hand_tick.append(at)
	out_hand_ins.append(ins)
	out_hand_key.append(key)
	out_hand_pos.append(pos)
	out_hand_why.append(why)


## (hold_input) Put back as its last read had it, if the simulation has it otherwise; then held.
func _apply_hold(key: int, items: PackedInt64Array) -> void:
	var i: int = _key_idx.get(key, -1)
	if i < 0 or l_kind[i] != SPLIT_IN:
		return
	if not items.is_empty() and not _lane_is(i, items):
		_apply_load(key, items)
	_in_holds[i] = tick


## Whether lane i holds exactly these items ([uid, item, pos, stack, ...]) at their places now.
func _lane_is(i: int, items: PackedInt64Array) -> bool:
	_relink()
	var id := l_line[i]
	if id < 0 or _lines[id] == null:
		return false
	var L: Line = _lines[id]
	_materialize(L, tick)
	var lo := l_base[i]
	var hi := lo + l_len[i]
	var nl := items.size() / 4
	var pos := L.f
	var m := 0
	for j in L.uid.size():
		if j > 0:
			pos += L.gap[j]
		if pos < lo:
			continue
		if pos >= hi:
			break
		if m >= nl or L.uid[j] != items[m * 4] or pos - lo != int(items[m * 4 + 2]):
			return false
		m += 1
	return m == nl


## A read replaces the lane's items. A packed line shifts whole in the game (docs/BELT-RULES.md): when
## the lane's items are the simulation's moved on (or back) by one distance, the packed items either
## side of the lane that the read doesn't cover move with them, so the lane's neighbours aren't torn
## (an item that crossed into the lane in front was dropped as gone, one from the lane behind pulled
## out of it, leaving holes that let the simulation's line flow where the game's stands).
func _lane_items(i: int) -> PackedInt64Array:
	var out := PackedInt64Array()
	if i < 0 or l_line[i] < 0 or l_line[i] >= _lines.size():
		return out
	var L: Line = _lines[l_line[i]]
	if L == null:
		return out
	var lo := l_base[i]
	var hi := lo + l_len[i]
	var pos := L.f
	for j in L.uid.size():
		if j > 0:
			pos += L.gap[j]
		if pos < lo:
			continue
		if pos >= hi:
			break
		out.append(L.uid[j])
		out.append(pos - lo)
	return out


func _apply_load(key: int, items: PackedInt64Array) -> void:
	_relink()
	var i: int = _key_idx.get(key, -1)
	if i < 0:
		return
	if not _in_holds.is_empty() and _in_holds.erase(i) and l_line[i] >= 0 and _lines[l_line[i]] != null:
		_wake(_lines[l_line[i]])
	var L: Line = _lines[l_line[i]]
	_materialize(L, tick)
	# (rewrite counts: --belt-sum-log / --belt-verify-hud) the lane as it was; nothing copied with both off.
	var rw_count := verify_stats_on or rw_count_on
	var rw_before := _lane_items(i) if rw_count else PackedInt64Array()
	if _fresh_tick != tick:
		_fresh.clear()
		_fresh_tick = tick
	var side_fixed: Array = _side_read_fix(i, L, items) if side_read and read_age and _read_t >= 0 and tick > _read_t else []
	if not side_fixed.is_empty():
		items = side_fixed[0]
	elif read_age and _read_t >= 0 and tick > _read_t and not items.is_empty():
		var aged := (tick - _read_t) * l_step[i]
		if L.mode == 1:
			var skip_age := false
			if split_pack_fix:
				var nli := items.size() / 4
				if items.size() >= 8 and int(items[2]) < aged \
						and maxi(int(items[6]) - aged, 0) < mini(GAP, int(items[6]) - int(items[2])):
					skip_age = true
				var lpos := L.lanes.find(i)
				var ds_unread := false
				if not skip_age and lpos > 0:
					for li in lpos:
						if not _batch_reads.has(l_key[L.lanes[li]]):
							ds_unread = true
							break
				if not skip_age and nli >= 2 and int(items[2]) <= GAP / 2 \
						and int(items[(nli - 1) * 4 + 2]) - int(items[2]) <= (nli - 1) * GAP + L.s * 2 \
						and (l_kind[i] == SPLIT_OUT or (lpos > 0 and ds_unread)):
					skip_age = true
				if not skip_age and ds_unread and not L.uid.is_empty():
					var lo_i := l_base[i]
					if L.f < lo_i and L.f < GAP + PACK_SLACK \
							and (L.f + GAP + PACK_SLACK >= lo_i
									or (L.uid.size() >= 2 and L.f + L.gap[1] < lo_i and L.gap[1] <= GAP + PACK_SLACK)):
						skip_age = true
			if not skip_age:
				# The read is as of _read_t: this flowing line's items have moved on since (a standing line's haven't).
				items = items.duplicate()
				var pr1 := 0
				var pn1 := 0
				for k in items.size() / 4:
					var r1 := int(items[k * 4 + 2])
					var n1 := maxi(r1 - aged, 0)
					if gap_walk and walk_age and k > 0 and r1 - pr1 < GAP:
						# (gap_walk) A gap under GAP in the read has opened since by what the item in front moved, up to GAP.
						n1 = maxi(n1, pn1 + mini(GAP, r1 - pr1 + maxi(pr1 - pn1, 0)))
					if split_pack_fix and k > 0:
						if r1 - pr1 < GAP:
							n1 = maxi(n1, pn1 + mini(GAP, maxi(r1 - pr1, 0)))
						elif n1 < pn1 + GAP:
							n1 = pn1 + GAP
					items[k * 4 + 2] = n1
					pr1 = r1
					pn1 = n1
				n_aged += items.size() / 4
		elif L.mode == 2 and L.ck > 0 and L.ck < L.uid.size():
			# Head stands (0..ck-1) while tail flows (ck..): age only items at or behind the flowing tail's wall.
			var stand_back := L.f
			for j in range(1, L.ck):
				stand_back += L.gap[j]
			var local_wall := stand_back - l_base[i] + GAP
			var min_floor := maxi(local_wall, 0)
			var wall_floor := min_floor
			var pr2 := -1
			var pn2 := 0
			var copied := false
			for k in items.size() / 4:
				var p_k := int(items[k * 4 + 2])
				if p_k >= local_wall:
					if not copied:
						items = items.duplicate()
						copied = true
					var floor_k := min_floor
					if gap_walk and walk_age and pr2 >= 0 and p_k - pr2 < GAP:
						# (gap_walk) Behind an item the read has it under GAP behind: that gap opened by what the item moved.
						floor_k = maxi(wall_floor, pn2 + mini(GAP, p_k - pr2 + maxi(pr2 - pn2, 0)))
					var np := maxi(p_k - aged, floor_k)
					items[k * 4 + 2] = np
					min_floor = maxi(min_floor, np + GAP)
					pr2 = p_k
					pn2 = np
					n_aged += 1
	if side_read and read_age and _read_t >= 0 and tick > _read_t and not (l_sideins[i] as PackedInt32Array).is_empty() \
			and not _side_joined.is_empty():
		items = _side_keep_joined(i, L, items)
	if take_first and not _takes.is_empty():
		_takes_first(i, items)
	if rescue_seen and read_conserve:
		_note_seen(key, _read_t if _read_t >= 0 else tick, items)
		if not _strikes.is_empty():
			for k in items.size() / 4:
				_strikes.erase(items[k * 4])
	if read_skip_same and _lane_is(i, items):
		n_same += 1
		n_skipped_agreeing += 1
		for k in items.size() / 4:
			_fresh[items[k * 4]] = true
		if l_kind[i] == SPLIT_OUT:
			for jj in range(1, L.uid.size()):
				if L.gap[jj] < GAP:
					L.holds[L.uid[jj]] = true
		if take_sync and take_first:
			_prune_rescued(i, items)
		return
	var lo := l_base[i]
	var hi := lo + l_len[i]
	if packed_stabilize and _stabilize_packed_read(i, L, items, lo, hi):
		n_skipped_agreeing += 1
		if l_kind[i] == SPLIT_OUT:
			for jj in range(1, L.uid.size()):
				if L.gap[jj] < GAP:
					L.holds[L.uid[jj]] = true
		if take_sync and take_first:
			_prune_rescued(i, items)
		return
	if split_reconcile and (l_kind[i] == SPLIT_IN or l_kind[i] == SPLIT_OUT) and _split_timing(i, L, items, lo, hi):
		n_reconciled += 1
		if take_sync and take_first:
			_prune_rescued(i, items)
		return
	if split_quiet and (l_kind[i] == SPLIT_IN or l_kind[i] == SPLIT_OUT):
		if (read_skip_same or not _lane_is(i, items)) and (split_reconcile or not _split_timing(i, L, items, lo, hi)):
			_sq_lane_bre(i)
	var n := L.uid.size()
	var total: int = L.base[L.base.size() - 1] + l_len[L.lanes[L.lanes.size() - 1]] if read_bound else -1
	# Each item's position now and its record's speed.
	var P := PackedInt32Array()
	P.resize(n)
	var RV := PackedInt32Array()
	RV.resize(n)
	var idx := {}
	var pos := L.f
	for j in n:
		if j > 0:
			pos += L.gap[j]
		P[j] = pos
		idx[L.uid[j]] = j
	for r in L.rs.size():
		var en: int = L.rs[r + 1] if r + 1 < L.rs.size() else n
		for j in range(L.rs[r], en):
			RV[j] = L.rv[r]
	var nl := items.size() / 4
	if probe_reads:
		var pr: Array = read_probe.get(key, [0, 0, 0, 0, 0, 0])
		pr[5] += 1
		for k in nl:
			var u: int = items[k * 4]
			pr[0] += 1
			var j: int = idx.get(u, -1)
			if j >= 0:
				if P[j] == lo + int(items[k * 4 + 2]):
					pr[1] += 1
				else:
					pr[2] += 1
			elif _uid_line.has(u):
				pr[3] += 1
				if l_kind[i] == SPLIT_IN or l_kind[i] == SPLIT_OUT:
					var O: Line = _lines[_uid_line[u]]
					_materialize(O, tick)
					var mo := O.uid.find(u)
					var why := "?"
					if mo >= 0:
						var q := O.f
						for x in range(1, mo + 1):
							q += O.gap[x]
						var ol: int = O.lanes[_lane_at(O, q)]
						if _unit(l_key[ol]) == _unit(key):
							why = "same splitter %s" % ("input" if l_kind[ol] == SPLIT_IN else "output")
							if l_kind[ol] == SPLIT_OUT and l_kind[i] == SPLIT_OUT:
								why += ", same half" if (l_key[ol] - 1) % 8 / 2 == (key - 1) % 8 / 2 else ", other half"
						elif l_feeders[i].has(ol) or _split_inputs_of(i).has(ol) if l_kind[i] == SPLIT_OUT else l_feeders[i].has(ol):
							why = "its feeder"
						elif l_next[i] == ol:
							why = "its next"
						else:
							why = "elsewhere (kind %d)" % l_kind[ol]
					var w2 := "kind %d other line: %s" % [l_kind[i], why]
					gone_probe[w2] = int(gone_probe.get(w2, 0)) + 1
			else:
				pr[4] += 1
		read_probe[key] = pr
	var before := P.duplicate() if (take_sync and take_first and n > 0) else PackedInt32Array()
	var between := PackedInt32Array()
	if nl > 0 and n > 1:
		between = _shift_packed(L, P, RV, idx, items, lo, hi)
	if nl > 0 and n > 0:
		between.append_array(_push_back(L, P, RV, idx, items, lo, hi))
	var gone_between := {}
	for j in between:
		gone_between[j] = true
	if read_conserve and n > 0:
		if not take_sync:
			before = P.duplicate() if take_first else PackedInt32Array()
		var denied := _rescue(i, L, P, RV, idx, items, lo, hi, gone_between)
		if take_first:
			_note_rescued(i, L, P, before, lo, hi, denied, gone_between, items)
	elif take_first:
		if take_sync:
			if n > 0:
				_note_rescued(i, L, P, before, lo, hi, PackedInt32Array(), gone_between, items)
			else:
				_prune_rescued(i, items)
		else:
			_rescued.erase(i)
	var past: Array = []  # (read_bound) [uid, item, stack, how far past the back end]: carried back
	if total >= 0:
		for j in n:
			if P[j] > total and not gone_between.has(j):
				past.append([L.uid[j], L.itm[j], L.stk[j], P[j] - total])
	var loaded := {}
	for k in nl:
		loaded[items[k * 4]] = k
	# (read_forward) The items _rescue put out past the line's front (lo 0: the lane is the line's first):
	# [uid, item, stack, how far past the exit], carried on (_carry_forward).
	var fwd: Array = []
	var fwd_j := {}
	if read_forward and read_conserve and lo == 0 and nl > 0:
		for j in n:
			if P[j] < 0 and not gone_between.has(j) and not loaded.has(L.uid[j]):
				fwd.append([L.uid[j], L.itm[j], L.stk[j], -P[j]])
				fwd_j[j] = true
	# Off with what the lane has now; the read's items come from wherever they are.
	var drop := PackedInt64Array()
	var drop_j := PackedInt32Array()
	var keep := PackedInt32Array()
	var pulled_j := PackedInt32Array()
	for j in n:
		var q := P[j]
		if fwd_j.has(j):
			continue  # (in `fwd`)
		if total >= 0 and q > total and not gone_between.has(j):
			continue  # (in `past`, or read)
		if q < hi and (q >= lo or lo == 0 and q < 0) or gone_between.has(j):
			drop.append(L.uid[j])
			if not loaded.has(L.uid[j]):
				drop_j.append(j)
		elif not loaded.has(L.uid[j]):
			keep.append(j)
		else:
			pulled_j.append(j)
	var displaced_uid := PackedInt64Array()
	var displaced_itm := PackedInt32Array()
	var displaced_stk := PackedInt32Array()
	for dj_idx in drop_j:
		if not loaded.has(L.uid[dj_idx]):
			displaced_uid.append(L.uid[dj_idx])
			displaced_itm.append(L.itm[dj_idx])
			displaced_stk.append(L.stk[dj_idx])
	var swapped_drop := {}
	var U := PackedInt64Array()
	var I := PackedInt32Array()
	var S := PackedInt32Array()
	var Q := PackedInt32Array()
	var V := PackedInt32Array()
	for j in keep:
		U.append(L.uid[j])
		I.append(L.itm[j])
		S.append(L.stk[j])
		Q.append(P[j])
		V.append(RV[j])
	for j in n:
		_uid_line.erase(L.uid[j])
	for j in keep:
		_uid_line[L.uid[j]] = L.id
	if splitter_fix and same_line_swap and not displaced_uid.is_empty() and not pulled_j.is_empty():
		for j in pulled_j:
			var u: int = L.uid[j]
			var k_load: int = int(loaded[u])
			var new_pos := lo + int(items[k_load * 4 + 2])
			if absi(P[j] - new_pos) <= GAP:
				continue
			var jit := L.itm[j]
			var jstk := L.stk[j]
			for di in displaced_uid.size():
				var du: int = displaced_uid[di]
				if du != 0 and displaced_itm[di] == jit and displaced_stk[di] == jstk:
					U.append(du)
					I.append(jit)
					S.append(jstk)
					Q.append(P[j])
					V.append(-1)
					_uid_line[du] = L.id
					if L.holds.has(u):
						L.holds.erase(u)
						L.holds[du] = true
					else:
						L.holds.erase(du)
					_swap_num(u, du)
					displaced_uid[di] = 0
					swapped_drop[du] = true
					break
	if l_kind[i] == SPLIT_OUT:
		_turns_from_read(i, items)
	for k in nl:
		var u: int = items[k * 4]
		var other: int = _uid_line.get(u, -1)
		if other >= 0 and other != L.id:
			var O: Line = _lines[other]
			_materialize(O, tick)
			var m := O.uid.find(u)
			var swapped := false
			if m >= 0 and splitter_fix and not displaced_uid.is_empty() and not _is_adjacent_line(L, O):
				var kitm := int(items[k * 4 + 1])
				var kstk := int(items[k * 4 + 3])
				for di in displaced_uid.size():
					var du: int = displaced_uid[di]
					if du != 0 and displaced_itm[di] == kitm and displaced_stk[di] == kstk:
						O.uid[m] = du
						if O.holds.has(u):
							O.holds.erase(u)
							O.holds[du] = true
						L.holds.erase(du)
						_rec_set_one(O, m, -1)
						_swap_num(u, du)
						_uid_line[du] = O.id
						displaced_uid[di] = 0
						swapped_drop[du] = true
						swapped = true
						break
			if m >= 0 and not swapped:
				_remove_at(O, m)
			_uid_line.erase(u)
			_touched(O, tick)
		U.append(u)
		I.append(int(items[k * 4 + 1]))
		S.append(int(items[k * 4 + 3]))
		Q.append(lo + int(items[k * 4 + 2]))
		V.append(-1)
		_uid_line[u] = L.id
		_fresh[u] = true
	var crowded := _space_out(U, I, S, Q, V, total, past)
	_rebuild(L, U, I, S, Q, V)
	for u in crowded:
		_uid_line.erase(u)
		_gone(u)
		L.holds.erase(u)
	if probe_reads:
		var rmin := n
		var rmax := -1
		for k in nl:
			var jj: int = idx.get(items[k * 4], -1)
			if jj >= 0:
				rmin = mini(rmin, jj)
				rmax = maxi(rmax, jj)
		for u in drop:
			if loaded.has(u) or swapped_drop.has(u):
				continue
			var jd: int = idx.get(u, -1)
			var why := "drop, none of the read's in the line" if rmax < 0 else ("drop, ahead" if jd < rmin else ("drop, behind" if jd > rmax else "drop, between"))
			if gone_between.has(jd):
				why = "between (shift)"
			gone_probe[why] = int(gone_probe.get(why, 0)) + 1
			drop_log.append([tick, u, key, why])
		gone_probe["crowded"] = int(gone_probe.get("crowded", 0)) + crowded.size()
		for u in crowded:
			drop_log.append([tick, u, key, "read crowded"])
	for u in drop:
		if not loaded.has(u):
			if not swapped_drop.has(u):
				_gone(u)
				L.holds.erase(u)
	if not past.is_empty():
		var carry: Array = []
		for e in past:
			L.holds.erase(e[0])
			if not loaded.has(e[0]):
				carry.append(e)
		carry.sort_custom(func(x: Array, y: Array) -> bool: return x[3] < y[3] or x[3] == y[3] and x[0] < y[0])
		_carry_back(L.lanes[L.lanes.size() - 1], carry, L.id)
	if not fwd.is_empty():
		for e in fwd:
			L.holds.erase(e[0])
		# (The furthest past the exit first: it was in front.)
		fwd.sort_custom(func(x: Array, y: Array) -> bool: return x[3] > y[3] or x[3] == y[3] and x[0] < y[0])
		_carry_forward(L.lanes[0], fwd)
	if l_kind[i] == SPLIT_OUT:
		for jj in range(1, L.uid.size()):
			if L.gap[jj] < GAP:
				L.holds[L.uid[jj]] = true
	_touched(L, tick)
	if split_pack_fix and not L.uid.is_empty():
		var nl_p := items.size() / 4
		if nl_p >= 2 and int(items[(nl_p - 1) * 4 + 2]) - int(items[2]) <= (nl_p - 1) * GAP + PACK_SLACK \
				and nl_p * GAP >= l_len[i] - GAP:
			var is_split_fed := l_kind[i] == SPLIT_OUT
			if not is_split_fed and split_packed and not _sxp.is_empty() and not L.lanes.is_empty():
				var b_lane := L.lanes[L.lanes.size() - 1]
				var chk: Array[int] = []
				if l_kind[b_lane] == SPLIT_OUT:
					chk.append(b_lane)
				for fl: int in l_feeders[b_lane]:
					if l_kind[fl] == SPLIT_OUT:
						chk.append(fl)
				for so in chk:
					for sin in _split_inputs_of(so):
						var s_lid := l_line[sin]
						var SI: Line = _lines[s_lid] if s_lid >= 0 else null
						if SI != null and not SI.uid.is_empty():
							var pf_r := _packed_for(_unit(l_key[sin]) * 2 + l_sp1[sin], tick, SI.uid[0])
							if pf_r[0] >= 0:
								is_split_fed = true
								break
					if is_split_fed:
						break
			if is_split_fed:
				var nx0 := l_next[L.lanes[0]]
				var stop_phantom := nx0 < 0
				if not stop_phantom:
					var ah := _ahead(L, tick)
					if ah == 1:
						if L.f - _ah_new <= GAP or not _batch_reads.has(l_key[nx0]):
							stop_phantom = true
					elif ah == 2:
						stop_phantom = true
					else:
						var x := nx0
						var walk_off := 0
						var X: Line = null
						while x >= 0 and walk_off <= WALK:
							if l_off[x] == 1:
								break
							var xl := l_line[x]
							var C: Line = _lines[xl] if xl >= 0 else null
							if C == null:
								break
							if not C.uid.is_empty():
								X = C
								break
							walk_off += l_base[x] + l_len[x]
							x = l_next[C.lanes[0]]
						var ds_stand := X == null or ((X.mode == 0 or X.pr_v == 0) and L.f - _ah_new <= GAP)
						var ds_proven_flowing := X != null and X.mode != 0 and X.pr_v > 0 \
								and (_batch_reads.has(l_key[nx0]) or (x >= 0 and _batch_reads.has(l_key[x])))
						if ds_stand or not ds_proven_flowing:
							stop_phantom = true
				if stop_phantom:
					_enter_mode(L, tick, 0, 0)
					_still = true
					_schedule(L, tick)
	if rw_count:
		_relink()
		var rj: int = _key_idx.get(key, -1)
		if _lane_items(rj) == rw_before:
			n_rewrites_same += 1
		else:
			n_rewrites += 1


func _stabilize_packed_read(i: int, L: Line, items: PackedInt64Array, lo: int, hi: int) -> bool:
	if verify_exact or L == null:
		return false
	var nl := items.size() / 4
	if nl < 2:
		return false
	var r_itm := int(items[1])
	var r_stk := int(items[3])
	for m in range(1, nl):
		if int(items[m * 4 + 1]) != r_itm or int(items[m * 4 + 3]) != r_stk:
			return false
	var r_front := int(items[2])
	var r_back := int(items[(nl - 1) * 4 + 2])
	if r_back - r_front > (nl - 1) * GAP + PACK_SLACK:
		return false
	if nl * GAP < l_len[i] - GAP:
		return false
	var sim_idx: Array[int] = []
	var pos_sim: Array[int] = []
	var pos := L.f
	for j in L.uid.size():
		if j > 0:
			pos += L.gap[j]
		if pos < lo:
			continue
		if pos >= hi:
			break
		if L.itm[j] != r_itm or L.stk[j] != r_stk:
			return false
		sim_idx.append(j)
		pos_sim.append(pos)
	var c := sim_idx.size()
	if c != nl:
		return false
	if pos_sim[c - 1] - pos_sim[0] > (c - 1) * GAP + PACK_SLACK:
		return false
	for m in c:
		if pos_sim[m] != lo + int(items[m * 4 + 2]):
			return false
	var seen_new := {}
	for m in c:
		var nu := int(items[m * 4])
		if seen_new.has(nu):
			return false
		seen_new[nu] = true
		if _uid_line.has(nu):
			if int(_uid_line[nu]) != L.id or L.uid.find(nu) < 0:
				return false
	var pre_uid := L.uid.duplicate()
	for m in c:
		var j := sim_idx[m]
		var ou := L.uid[j]
		var nu := int(items[m * 4])
		if ou != nu:
			if _uid_line.has(nu):
				var oj := L.uid.find(nu)
				L.uid[j] = nu
				L.uid[oj] = ou
				var ho := L.holds.has(ou)
				var hn := L.holds.has(nu)
				if ho != hn:
					if ho:
						L.holds.erase(ou)
						L.holds[nu] = true
					else:
						L.holds.erase(nu)
						L.holds[ou] = true
				_swap_num(ou, nu)
			else:
				_uid_line.erase(ou)
				_uid_line[nu] = L.id
				L.uid[j] = nu
				if L.holds.has(ou):
					L.holds.erase(ou)
					L.holds[nu] = true
				_swap_num(ou, nu)
	for m in c:
		var ou := pre_uid[sim_idx[m]]
		if not _uid_line.has(ou):
			_gone(ou, 1)
	var un := L.uid.size()
	var pos_k := L.f
	for k in un:
		if k > 0:
			pos_k += L.gap[k]
		if L.uid[k] == pre_uid[k]:
			continue
		var r := _rec_index(L, k)
		var old_rv: int = L.rv[r] if r >= 0 and r < L.rv.size() else -1
		_rec_set_one(L, k, -1)
		if old_rv >= 0:
			var v_k := 0 if (L.mode == 0 or (L.mode == 2 and k < L.ck)) else L.s
			var li := _lane_at(L, pos_k)
			_emit_one(L.uid[k], L.itm[k], L.stk[k], L.lanes[li], pos_k - L.base[li], tick, v_k, pos_k)
			_rec_set_one(L, k, v_k)
	for m in c:
		_fresh[int(items[m * 4])] = true
	n_same += 1
	return true


## (split_reconcile) Whether a read of splitter lane i differs from the simulation only by when items crossed the
## splitter, or by a lane's lag: every item the simulation has in the lane (or past its exit) that the read hasn't is
## on another lane of the same splitter in a read in the same batch (whatever its tick), or a queued hint has it crossed (an input's) or
## still at an input's front (an output's); every item the read has that the simulation has elsewhere is on another
## lane of the same splitter, the input's feeder or the output's next. Such a read isn't applied: the hints time the
## crossings, and applying it tore the line behind the splitter's input (its items moved a gap at once while the
## line behind them didn't, the back end carried off and lost: 5.9% off on rec80 with reads every 6 ticks, 2.8%).
func _split_timing(i: int, L: Line, items: PackedInt64Array, lo: int, hi: int) -> bool:
	var unit := _unit(l_key[i])
	var rt := _read_t if _read_t >= 0 else tick
	var sp: Splitter = _splitters.get(unit)
	if sp == null:
		return false
	var side := l_sp1[i] if l_kind[i] == SPLIT_IN else -1
	if side < 0:
		for k in 4:
			if sp.outs[k] == i:
				side = k % 2
	var ha: PackedInt64Array = _sx.get(unit * 2 + side, PackedInt64Array())
	var mine := {}
	for k in range(0, items.size(), 4):
		mine[items[k]] = true
	var have := {}
	var pos := L.f
	for j in L.uid.size():
		if j > 0:
			pos += L.gap[j]
		if pos >= hi:
			break
		if pos < lo and not (lo == 0 and pos < 0):
			continue
		var u: int = L.uid[j]
		have[u] = true
		if mine.has(u):
			continue
		var ok := false
		if _sx_batch.has(u):
			var e: PackedInt64Array = _sx_batch[u]
			ok = e[0] != l_key[i] and _unit(e[0]) == unit
		if not ok and not ha.is_empty():
			var hv := _hint_for(ha, rt, u)
			ok = hv == 2 if l_kind[i] == SPLIT_OUT else (hv == 0 or hv == 1)
		if not ok:
			return false
	if splitter_fix and have.size() != items.size() / 4:
		return false
	for k in range(0, items.size(), 4):
		var u: int = items[k]
		if have.has(u):
			continue
		var other: int = _uid_line.get(u, -1)
		if other < 0 or _lines[other] == null:
			return false
		var O: Line = _lines[other]
		_materialize(O, tick)
		var m := O.uid.find(u)
		if m < 0:
			return false
		var q := O.f
		for x in range(1, m + 1):
			q += O.gap[x]
		var ol: int = O.lanes[_lane_at(O, q)]
		if _unit(l_key[ol]) == unit and (l_kind[ol] == SPLIT_IN or l_kind[ol] == SPLIT_OUT):
			continue
		if not (l_kind[i] == SPLIT_IN and l_feeders[i].has(ol)) and not (l_kind[i] == SPLIT_OUT and l_next[i] == ol):
			return false
	return true


## (_apply_load, read_forward) Items a read of lane l0, its line's first, left past its exit ([uid, item,
## stack, how far past], the furthest first): in the game they went on. Across a splitter they go into the
## output its turn (or priority, or filter) says, where there is room, else the other, as a crossing does
## (the side's turns move on as for one); into a plain next lane they go behind its hindmost item, where
## its place is. Where the lane leads nowhere that is sent, or no output or the next has room, they go.
func _carry_forward(l0: int, ex: Array) -> void:
	var nx := l_next[l0]
	var sp: Splitter = _splitters.get(_unit(l_key[l0])) if l_kind[l0] == SPLIT_IN else null
	for e in ex:
		var uid: int = e[0]
		var ok := false
		if sp != null:
			ok = _forward_split(sp, l0, uid, int(e[1]), int(e[2]), int(e[3]))
		elif l_side[l0] < 0 and nx >= 0 and l_line[nx] >= 0 and _lines[l_line[nx]] != null:
			var X: Line = _lines[l_line[nx]]
			_materialize(X, tick)
			var en := l_base[nx] + l_len[nx]
			var at := en - int(e[3])
			if not X.uid.is_empty():
				at = maxi(at, X.f + X.span + GAP)
			if at < en:
				var jj := _insert(X, at, uid, int(e[1]), int(e[2]), -1)
				if jj == X.uid.size() - 1:
					X.bp = at
					X.bp_tick = tick
				_wake(X)
				_touched_promise(X, tick)
				ok = true
		if ok:
			n_forward += 1
		else:
			if probe_reads:
				var why := "forward gone: " + ("splitter full" if sp != null else ("side-load" if l_side[l0] >= 0 else ("no next" if nx < 0 else "next full")))
				gone_probe[why] = int(gone_probe.get(why, 0)) + 1
				drop_log.append([tick, uid, l_key[l0], why])
			_uid_line.erase(uid)
			_gone(uid)
			n_forward_gone += 1


## (_carry_forward) An item `over` past splitter input l0's exit goes into an output as _split_put would
## put it, but held by nothing: the game made the crossing. Returns whether it found room.
func _forward_split(sp: Splitter, l0: int, uid: int, item: int, stk: int, over: int) -> bool:
	var half := l_sp0[l0]
	var side := l_sp1[l0]
	var tries := PackedInt32Array()
	if sp.filter != 0:
		var fh := sp.out_prio if sp.out_prio >= 0 else 0
		tries.append(sp.outs[(fh if item == sp.filter else 1 - fh) * 2 + side])
	elif sp.out_prio >= 0:
		tries.append(sp.outs[sp.out_prio * 2 + side])
		tries.append(sp.outs[(1 - sp.out_prio) * 2 + side])
	else:
		var tt := maxi(sp.out_turn[side], 0)
		tries.append(sp.outs[tt * 2 + side])
		tries.append(sp.outs[(1 - tt) * 2 + side])
	for o in tries:
		if o < 0 or l_line[o] < 0 or _lines[l_line[o]] == null:
			continue
		var X: Line = _lines[l_line[o]]
		_materialize(X, tick)
		var olen := l_len[o]
		var at := maxi(olen - SPLIT_BUFFER - over, 0)
		if not X.uid.is_empty():
			at = maxi(at, X.f + X.span - l_base[o] + GAP)
		if at >= olen:
			continue
		var jj := _insert(X, l_base[o] + at, uid, item, stk, -1)
		if jj == X.uid.size() - 1:
			X.bp = l_base[o] + at
			X.bp_tick = tick
		sp.crossed += 1
		_side_x[sp.unit * 2 + side] = tick
		_side_in[sp.unit * 2 + side] = half
		sp.out_turn[side] = 1 - (0 if o == sp.outs[side] else 1)
		sp.in_turn[side] = 1 - half
		_wake(X)
		_touched_promise(X, tick)
		return true
	return false


## (_apply_load) The items the line has in the read lane that the read hasn't: in the game (seen against
## recordings) nearly all are still on the belts, behind the lane (the simulation ran them on into it) or
## ahead of it. Those behind the read's items in the line's order (or all, when none of the read's items
## are in the line) go back out of the lane behind it, those ahead of them out of it in front, keeping
## their order; _space_out and _carry_back then place them (P, RV changed). Only items between the read's
## own are left to go (taken).
## (rescue_seen) Items it may not put back (_may_rescue) go: added to `skip` (the read's gone between its own).
func _rescue(i: int, L: Line, P: PackedInt32Array, RV: PackedInt32Array, idx: Dictionary, items: PackedInt64Array,
		lo: int, hi: int, skip: Dictionary) -> PackedInt32Array:
	var denied := PackedInt32Array()
	var nl := items.size() / 4
	var n := L.uid.size()
	var rmin := n
	var rmax := -1
	var loaded := {}
	for k in nl:
		loaded[items[k * 4]] = true
		var j: int = idx.get(items[k * 4], -1)
		if j >= 0:
			rmin = mini(rmin, j)
			rmax = maxi(rmax, j)
	var ahead := PackedInt32Array()
	var r := 0
	# (rescue_seen) The lanes they would go into: behind, the lane after this one in the line or the last's
	# one feeder; ahead, the lane before it or the first's next.
	var to_back := -1
	var to_front := -1
	if rescue_seen:
		var last: int = L.lanes[L.lanes.size() - 1]
		if hi < L.base[L.base.size() - 1] + l_len[last]:
			to_back = L.lanes[_lane_at(L, hi)]
		elif l_feeders[last].size() == 1:
			to_back = l_feeders[last][0]
		if lo > 0:
			to_front = L.lanes[_lane_at(L, lo - 1)]
		elif l_kind[i] != SPLIT_IN and l_side[i] < 0:
			to_front = l_next[i]
	var front_pos := (lo + int(items[2])) if nl > 0 else lo
	for j in n:
		var q := P[j]
		if skip.has(j) or loaded.has(L.uid[j]) or not (q < hi and (q >= lo or lo == 0 and q < 0)):
			continue
		if rmax < 0 or j > rmax:
			var at := maxi(q, hi + r)
			if rescue_seen and not _may_rescue(L.uid[j], L, to_back, at, true, nl == 0, l_step[i]):
				skip[j] = true
				denied.append(j)
				n_rescue_denied += 1
				continue
			P[j] = at
			RV[j] = -1
			r += 1
			if rescue_seen:
				_strikes[L.uid[j]] = int(_strikes.get(L.uid[j], 0)) + 1
		elif j < rmin and nl > 0:
			if rescue_seen:
				var at_fwd := -1
				if take_sync:
					if to_front < 0 and (splitter_fix or l_kind[i] != SPLIT_IN):
						skip[j] = true
						denied.append(j)
						n_rescue_denied += 1
						continue
					at_fwd = mini(q, mini(front_pos - GAP, lo - 1)) if lo > 0 else 0
				if not _may_rescue(L.uid[j], L, to_front, at_fwd, false, false, l_step[i]):
					skip[j] = true
					denied.append(j)
					n_rescue_denied += 1
					continue
				_strikes[L.uid[j]] = int(_strikes.get(L.uid[j], 0)) + 1
			ahead.append(j)
	if ahead.is_empty():
		return denied
	var front := lo + int(items[2])
	var m := ahead.size()
	for x in m:
		var j := ahead[x]
		var t := mini(front - GAP * (m - x), lo - 1 - GAP * (m - 1 - x))
		if t < P[j]:
			P[j] = t
			RV[j] = -1
	return denied


## (_apply_load) A read of a splitter's output with an item the simulation still had on one of that
## splitter's inputs: the game let it cross. The hindmost such sets the side's turns as that crossing
## did (docs/BELT-RULES.md section 6): the other input goes first next, the other output takes the next
## item. The game shows no turn to a script, so this is how the simulation's turns come to match it.
## With read_bound, an item the simulation sent into the side's other output counts too (its turn was
## wrong: a crossing whose output was read too late, or not at all), setting the output's turn alone
## (which input it came from the simulation no longer knows); items it sent so stood on the wrong side
## of the balancer from then on.
func _turns_from_read(o: int, items: PackedInt64Array) -> void:
	var sp: Splitter = _splitters.get(_unit(l_key[o]))
	if sp == null:
		return
	var oi := sp.outs.find(o)
	if oi < 0:
		return
	var best := -1
	var best_half := -1
	# (The side's other output and the lanes it leads on into, a few: where the simulation sent it.)
	var other := {}
	var x0 := sp.outs[(1 - oi / 2) * 2 + oi % 2]
	if read_bound:
		for _n in TURN_FOLLOW:
			if x0 < 0 or other.has(x0):
				break
			other[x0] = true
			x0 = l_next[x0]
	for k in items.size() / 4:
		var u: int = items[k * 4]
		var id: int = _uid_line.get(u, -1)
		if id < 0 or id == l_line[o] or _lines[id] == null:
			continue
		var O: Line = _lines[id]
		_materialize(O, tick)
		var m := O.uid.find(u)
		if m < 0:
			continue
		var q := O.f
		for x in range(1, m + 1):
			q += O.gap[x]
		var lane: int = O.lanes[_lane_at(O, q)]
		var half := -1
		if l_kind[lane] == SPLIT_IN and _unit(l_key[lane]) == sp.unit:
			half = l_sp0[lane]
		elif other.has(lane):
			half = 2  # (crossed into the other output: the input not known)
		else:
			continue
		var p := int(items[k * 4 + 2])
		if p > best:
			best = p
			best_half = half
	if best_half < 0:
		return
	if best_half < 2:
		sp.in_turn[oi % 2] = 1 - best_half
	sp.out_turn[oi % 2] = 1 - oi / 2


## (_apply_load) No two items closer than a gap after a read. Items a read set this tick (this one or
## another) stay where they are; any other item closer than a gap behind the one in front goes back to a
## gap behind it, and those behind it with it, unless that brings it within a gap of a fixed item behind:
## then it goes; past `bound` (the line's back end; -1: none) it leaves too, into `past` ([uid, item,
## stack, how far past]). Changes the arrays in place; returns the items that go.
func _space_out(U: PackedInt64Array, I: PackedInt32Array, S: PackedInt32Array, Q: PackedInt32Array,
		V: PackedInt32Array, bound: int = -1, past: Array = []) -> PackedInt64Array:
	var n := U.size()
	var out := PackedInt64Array()
	if n < 2:
		return out
	var order := []
	order.resize(n)
	for k in n:
		order[k] = k
	order.sort_custom(func(x: int, y: int) -> bool: return Q[x] < Q[y] or Q[x] == Q[y] and U[x] < U[y])
	# The nearest fixed item behind each place in that order.
	var nf := PackedInt32Array()
	nf.resize(n)
	var f := 1 << 30
	for r in range(n - 1, -1, -1):
		nf[r] = f
		if _fresh.has(U[order[r]]):
			f = Q[order[r]]
	var gone := {}
	var have := false
	var prev := 0
	for r in n:
		var o: int = order[r]
		if _fresh.has(U[o]):
			prev = Q[o]
			have = true
			continue
		if have and Q[o] < prev + GAP:
			var np := prev + GAP
			if np + GAP > nf[r]:
				gone[o] = true
				out.append(U[o])
				continue
			if bound >= 0 and np > bound:
				gone[o] = true  # (carried back: _carry_back)
				past.append([U[o], I[o], S[o], np - bound])
				continue
			Q[o] = np
			V[o] = -1
		prev = Q[o]
		have = true
	if gone.is_empty():
		return out
	var w := 0
	for k in n:
		if gone.has(k):
			continue
		U[w] = U[k]
		I[w] = I[k]
		S[w] = S[k]
		Q[w] = Q[k]
		V[w] = V[k]
		w += 1
	U.resize(w)
	I.resize(w)
	S.resize(w)
	Q.resize(w)
	V.resize(w)
	return out


## (_apply_load) The distance most of the read's items moved from where the simulation has them; the
## packed items outside the lane, either side, joined to those items, move by it too (P, RV changed).
## Returns the items the simulation has between the read's items that the read hasn't: in the game
## they are no longer there (items keep their order along a line), wherever the simulation has them.
func _shift_packed(L: Line, P: PackedInt32Array, RV: PackedInt32Array, idx: Dictionary,
		items: PackedInt64Array, lo: int, hi: int) -> PackedInt32Array:
	var nl := items.size() / 4
	var n := L.uid.size()
	var dj := {}  # index -> its move
	var gp := {}  # index -> where the read puts it
	var cnt := {}
	for k in nl:
		var j: int = idx.get(items[k * 4], -1)
		if j < 0:
			continue
		gp[j] = lo + int(items[k * 4 + 2])
		if _fresh.has(items[k * 4]):
			continue  # (set by another read this tick: already where the game has it)
		var d := lo + int(items[k * 4 + 2]) - P[j]
		dj[j] = d
		cnt[d] = int(cnt.get(d, 0)) + 1
	var d := 0
	var best := 0
	for c in cnt:
		if splitter_fix and absi(c) > MAX_SHIFT_PACKED:
			continue
		if int(cnt[c]) > best or int(cnt[c]) == best and absi(c) < absi(d):
			best = cnt[c]
			d = c
	if best == 0:
		return PackedInt32Array()
	var a := n
	var b := -1
	for j in dj:
		if dj[j] == d:
			a = mini(a, j)
			b = maxi(b, j)
	var between := PackedInt32Array()
	if not splitter_fix or b - a <= nl + 2:
		for j in range(a + 1, b):
			if not gp.has(j):
				between.append(j)
	if d == 0:
		return between
	if packed_stabilize and L.mode == 0 and d % GAP == 0 and a < n:
		var all_one_packed := true
		var k_itm := -1
		var k_stk := -1
		var cnt_hi := 0
		for jj in range(0, n):
			if P[jj] >= hi:
				break
			if P[jj] < lo:
				continue
			if cnt_hi == 0:
				k_itm = L.itm[jj]
				k_stk = L.stk[jj]
			elif L.itm[jj] != k_itm or L.stk[jj] != k_stk or P[jj] - P[jj - 1] > GAP + PACK_SLACK:
				all_one_packed = false
				break
			cnt_hi += 1
		if all_one_packed and cnt_hi >= 2 and cnt_hi * GAP >= (hi - lo) - GAP:
			return between
	# In front.
	var front := PackedInt32Array()
	var prev := P[a]
	var j := a - 1
	while j >= 0:
		if dj.has(j) and dj[j] == d:
			prev = P[j]
			j -= 1
			continue
		if gp.has(j) or _fresh.has(L.uid[j]):
			break
		var np := P[j] + d
		if np < hi and (np >= lo or lo == 0):
			# The game hasn't it where the move puts it (taken, or the simulation's order is wrong): if it
			# lies outside the lane it goes too, and the run goes on past it (shift_keep: the run ends at it
			# instead, and it stays where it is).
			if _stays_at(L, P, gp, j, lo, hi) == FAR or shift_keep:
				break
			between.append(j)
			j -= 1
			continue
		if prev - P[j] <= GAP + PACK_SLACK or d < 0 and prev + d - P[j] < GAP:
			front.append(j)
			prev = P[j]
			j -= 1
		else:
			break
	var df := d
	if not front.is_empty() and j >= 0:
		var sp := _stays_at(L, P, gp, j, lo, hi)
		if sp != FAR and d < 0:
			df = mini(maxi(d, sp + GAP - P[front[front.size() - 1]]), 0)
	if df != 0:
		for f in front:
			P[f] += df
			RV[f] = -1
	# Behind.
	var back := PackedInt32Array()
	prev = P[b]
	j = b + 1
	while j < n:
		if dj.has(j) and dj[j] == d:
			prev = P[j]
			j += 1
			continue
		if gp.has(j) or _fresh.has(L.uid[j]):
			break
		var np := P[j] + d
		if np < hi and (np >= lo or lo == 0):
			if _stays_at(L, P, gp, j, lo, hi) == FAR or shift_keep:
				break
			between.append(j)
			j += 1
			continue
		if P[j] - prev <= GAP + PACK_SLACK or d > 0 and P[j] - prev - d < GAP:
			back.append(j)
			prev = P[j]
			j += 1
		else:
			break
	var db := d
	if not back.is_empty() and j < n:
		var sp := _stays_at(L, P, gp, j, lo, hi)
		if sp != FAR and d > 0:
			db = maxi(mini(d, sp - GAP - P[back[back.size() - 1]]), 0)
	if db != 0:
		for f in back:
			P[f] += db
			RV[f] = -1
	n_shifted += front.size() + back.size()
	return between


## (_apply_load) When none of a read's items are on the lane's line and some are on another (the
## simulation ran them on ahead: past a splitter, or off the lane's end into the next line), the items
## the line has in the lane are ones the game still has behind it: they are pushed back behind the
## read's last item and out of the lane, with the packed run behind them, rather than dropped. Those
## that would reach items another read set this tick go (that read has the lane behind, without them).
## Returns those to drop.
func _push_back(L: Line, P: PackedInt32Array, RV: PackedInt32Array, idx: Dictionary,
		items: PackedInt64Array, lo: int, hi: int) -> PackedInt32Array:
	var pulled := 0
	var back := lo
	for k in items.size() / 4:
		var u: int = items[k * 4]
		if idx.has(u):
			return PackedInt32Array()
		var other: int = _uid_line.get(u, -1)
		if other >= 0 and other != L.id:
			pulled += 1
		back = maxi(back, lo + int(items[k * 4 + 2]))
	var moved := PackedInt32Array()
	if pulled == 0:
		return moved
	var prev := back
	var started := false
	for j in L.uid.size():
		var q := P[j]
		var inside := q < hi and (q >= lo or lo == 0 and q < 0)
		if not started:
			if not inside:
				continue
			started = true
		if _fresh.has(L.uid[j]):
			var drop := PackedInt32Array()
			for m in range(moved.size() - 1, -1, -1):
				if P[moved[m]] + GAP <= P[j]:
					break
				drop.append(moved[m])
			return drop
		var np := maxi(q, prev + GAP)
		if inside:
			np = maxi(np, hi)
		if np == q:
			break
		P[j] = np
		RV[j] = -1
		prev = np
		moved.append(j)
		n_shifted += 1
	return PackedInt32Array()


## (_apply_load, read_bound) Items a read leaves past the back end of lane z's line ([uid, item, stack, how
## far past], front first): in the game they haven't left the lane feeding z yet (the simulation ran them
## on into z's line, and the packed run behind them with them, where the game's stood). They go back onto
## the feeder's line that far past its exit, in front of its own items, which go back to a gap behind
## them as far as needed (they had run on alike); what that leaves past that line's back end goes on into
## its feeder's, up to CARRY_HOPS lines. Past a splitter's output they go back onto the input on that side
## with more room in front (the simulation doesn't know which one the game's would have come from), the
## item's place there as _split_put maps it, and the side's turns are put back as they were before such a
## crossing. Where a lane has no single feeder, or an item would come within a gap of one another read set
## this tick, the items go instead (n_past_back), as a read's crowded items do: never two items closer
## than a gap, nothing piled up.
func _carry_back(z: int, ex: Array, origin: int) -> void:
	var seen := {origin: true}
	var hops := 0
	while not ex.is_empty():
		var f := -1
		var add := 0  # (a splitter's input: how far an output's place past its back end is on it)
		var split := false
		if hops < (CARRY_HOPS_CONSERVE if read_conserve else CARRY_HOPS):
			var fe: PackedInt32Array = l_feeders[z]
			if fe.size() == 1:
				f = fe[0]
			elif fe.is_empty() and l_kind[z] == SPLIT_OUT:
				f = _carry_input(z)
				add = SPLIT_BUFFER
				split = true
		var F: Line = null
		if f >= 0 and l_line[f] >= 0:
			F = _lines[l_line[f]]
			if F == null or seen.has(F.id) or F.lanes[0] != f or F.off:
				F = null
		if F == null:
			if probe_reads:
				var fe2: PackedInt32Array = l_feeders[z]
				var why := "carry gone: hops" if hops >= CARRY_HOPS else ("carry gone: %d feeders, kind %d, sideins %d" % [mini(fe2.size(), 2), l_kind[z], mini(l_sideins[z].size(), 1)] if f < 0 else "carry gone: feeder not a line front / seen / off")
				gone_probe[why] = int(gone_probe.get(why, 0)) + ex.size()
				for e in ex:
					drop_log.append([tick, e[0], l_key[z], why])
			for e in ex:
				_uid_line.erase(e[0])
				_gone(e[0])
				n_past_back += 1
			return
		if split:
			# (The crossing taken back: the next item from that input goes into that output again.)
			var sp: Splitter = _splitters.get(_unit(l_key[z]))
			var oi := sp.outs.find(z)
			if oi >= 0 and sp.out_prio < 0 and sp.filter == 0:
				sp.out_turn[oi % 2] = oi / 2
			if oi >= 0 and sp.in_prio < 0:
				sp.in_turn[oi % 2] = l_sp0[f]
		seen[F.id] = true
		hops += 1
		_materialize(F, tick)
		var total: int = F.base[F.base.size() - 1] + l_len[F.lanes[F.lanes.size() - 1]]
		# The carried items first (they were in front), then F's own, front first.
		var U := PackedInt64Array()
		var I := PackedInt32Array()
		var S := PackedInt32Array()
		var Q := PackedInt32Array()
		var V := PackedInt32Array()
		var fresh := PackedByteArray()
		for e in ex:
			U.append(e[0])
			I.append(e[1])
			S.append(e[2])
			Q.append(int(e[3]) + add)
			V.append(-1)
			fresh.append(0)
		var pos := F.f
		var r := 0
		for j in F.uid.size():
			if j > 0:
				pos += F.gap[j]
			while r + 1 < F.rs.size() and F.rs[r + 1] <= j:
				r += 1
			U.append(F.uid[j])
			I.append(F.itm[j])
			S.append(F.stk[j])
			Q.append(pos)
			V.append(F.rv[r])
			fresh.append(1 if _fresh.has(F.uid[j]) else 0)
		var m := U.size()
		# The nearest item another read set this tick behind each.
		var nf := PackedInt32Array()
		nf.resize(m)
		var fpos := 1 << 30
		for x in range(m - 1, -1, -1):
			nf[x] = fpos
			if fresh[x] == 1:
				fpos = Q[x]
		var keep := PackedByteArray()
		keep.resize(m)
		keep.fill(1)
		var have := false
		var prev := 0
		for x in m:
			if fresh[x] == 0:
				var q := Q[x]
				if have and q < prev + GAP:
					q = prev + GAP
				if q + GAP > nf[x]:
					keep[x] = 0
					continue
				if q != Q[x]:
					Q[x] = q
					V[x] = -1
			prev = Q[x]
			have = true
		var nex: Array = []
		var KU := PackedInt64Array()
		var KI := PackedInt32Array()
		var KS := PackedInt32Array()
		var KQ := PackedInt32Array()
		var KV := PackedInt32Array()
		for x in m:
			if keep[x] == 0:
				if probe_reads:
					gone_probe["carry gone: crowded"] = int(gone_probe.get("carry gone: crowded", 0)) + 1
					drop_log.append([tick, U[x], l_key[F.lanes[0]], "carry gone: crowded"])
				_uid_line.erase(U[x])
				_gone(U[x])
				F.holds.erase(U[x])
				n_past_back += 1
			elif Q[x] > total:
				_uid_line.erase(U[x])
				F.holds.erase(U[x])
				nex.append([U[x], I[x], S[x], Q[x] - total])
			else:
				KU.append(U[x])
				KI.append(I[x])
				KS.append(S[x])
				KQ.append(Q[x])
				KV.append(V[x])
				_uid_line[U[x]] = F.id
		_rebuild(F, KU, KI, KS, KQ, KV)
		_touched(F, tick)
		n_carried += ex.size()
		ex = nex
		z = F.lanes[F.lanes.size() - 1]


## (_carry_back) Of the inputs on a splitter output's side, the one with more room in front (its front
## item furthest from its end; -1: none).
func _carry_input(o: int) -> int:
	var best := -1
	var room := -1
	var ins := _split_inputs_of(o)
	var fed := false
	if read_conserve:
		for x in ins:
			if not (l_feeders[x] as PackedInt32Array).is_empty() or not (l_sideins[x] as PackedInt32Array).is_empty():
				fed = true
	for x in ins:
		if l_line[x] < 0 or _lines[l_line[x]] == null:
			continue
		if fed and (l_feeders[x] as PackedInt32Array).is_empty() and (l_sideins[x] as PackedInt32Array).is_empty():
			continue  # (an input nothing feeds: none of the game's items came from it)
		var X: Line = _lines[l_line[x]]
		_materialize(X, tick)
		var fr: int = (1 << 30) if X.uid.is_empty() else X.f
		if fr > room:
			room = fr
			best = x
	return best


## (_shift_packed) Where item j of the line will be after the read (FAR: it goes).
func _stays_at(L: Line, P: PackedInt32Array, gp: Dictionary, j: int, lo: int, hi: int) -> int:
	if gp.has(j):
		return gp[j]
	if P[j] < hi and (P[j] >= lo or lo == 0 and P[j] < 0):
		return FAR
	return P[j]


## A line's items set anew from parallel arrays (any order), records kept per item.
func _rebuild(L: Line, U: PackedInt64Array, I: PackedInt32Array, S: PackedInt32Array, Q: PackedInt32Array,
		V: PackedInt32Array) -> void:
	var n := U.size()
	L.sg = true
	var order: Array = range(n)
	order.sort_custom(func(x: int, y: int) -> bool: return Q[x] < Q[y] or Q[x] == Q[y] and U[x] < U[y])
	L.uid = PackedInt64Array()
	L.itm = PackedInt32Array()
	L.stk = PackedInt32Array()
	L.gap = PackedInt32Array()
	L.rs = PackedInt32Array()
	L.rv = PackedInt32Array()
	L.span = 0
	L.lp = 1
	L.lp2_from = 1 << 30
	if L.mode == 2:
		L.mode = 0
	var last := 0
	for k in n:
		var o: int = order[k]
		L.uid.append(U[o])
		L.itm.append(I[o])
		L.stk.append(S[o])
		if k == 0:
			L.f = Q[o]
			L.gap.append(0)
		else:
			L.gap.append(Q[o] - last)
			L.span += Q[o] - last
		last = Q[o]
		if L.rv.is_empty() or L.rv[L.rv.size() - 1] != V[o]:
			L.rs.append(k)
			L.rv.append(V[o])
	_number_all(L)


func _apply_check(key: int, count: int, front: int, back: int, front_uid := 0, back_uid := 0) -> void:
	_relink()
	var i: int = _key_idx.get(key, -1)
	if i < 0:
		return
	var L: Line = _lines[l_line[i]]
	var lo := l_base[i]
	var hi := lo + l_len[i]
	_materialize(L, tick)
	var pos := L.f
	var c := 0
	var f := -1
	var b := -1
	var fu := 0
	var bu := 0
	var first_j := -1
	var last_j := -1
	var same_kind := true
	var first_itm := 0
	var first_stk := 0
	for j in L.uid.size():
		if j > 0:
			pos += L.gap[j]
		if pos >= hi:
			break
		if pos >= lo or (lo == 0 and pos < 0):
			if c == 0:
				f = pos - lo
				fu = L.uid[j]
				first_j = j
				first_itm = L.itm[j]
				first_stk = L.stk[j]
			elif L.itm[j] != first_itm or L.stk[j] != first_stk:
				same_kind = false
			b = pos - lo
			bu = L.uid[j]
			last_j = j
			c += 1
	if not _ldr.is_empty() and front_uid != 0 and c == count and f == front and b == back and (fu >= LDR_UID0 or bu >= LDR_UID0):
		_ldr_check_ids(fu, front_uid, bu, back_uid)
		if fu >= LDR_UID0 and fu < DROP_OWN_UID0 and not _uid_line.has(fu):
			fu = front_uid
		if bu >= LDR_UID0 and bu < DROP_OWN_UID0 and not _uid_line.has(bu):
			bu = back_uid
	if verify_hand and not _hsw_prov.is_empty() and front_uid != 0 and c == count and f == front and b == back and (fu >= HSW_UID0 or bu >= HSW_UID0):
		var hsw_ids := _hsw_check_ids(fu, front_uid, bu, back_uid, first_j, last_j)
		fu = int(hsw_ids[0])
		bu = int(hsw_ids[1])
	# (A packed lane a whole gap off has the same count, front and back: its items' ids tell.)
	var mismatch := c != count or f != front or b != back or (front_uid != 0 and (fu != front_uid or bu != back_uid))
	if splitter_fix and mismatch and c == count and c >= 2 and same_kind and (b - f <= (c - 1) * GAP + L.s * 2) and (back - front <= (count - 1) * GAP + L.s * 2):
		var tol := GAP if c * GAP >= l_len[i] else L.s * 2
		if absi(f - front) <= tol and absi(b - back) <= tol:
			if _fed_by_splitter(L) or (not pc_splitter_only and (f != front or b != back)):
				mismatch = false
	if mismatch and _is_load_held(L, tick):
		mismatch = false
	if mismatch:
		out_mismatch.append(key)
		out_mismatch_n.append((2 if c == 0 else 1) if c != count else 0)
		if split_quiet and (l_kind[i] == SPLIT_IN or l_kind[i] == SPLIT_OUT):
			_sq_lane_bre(i)
	elif take_sync and rescue_seen and read_conserve and count == 0 and c == 0:
		var rt := _read_t if _read_t >= 0 else tick
		if rt > l_seen[i]:
			l_seen[i] = rt
		if rt > l_empty[i]:
			l_empty[i] = rt
	elif take_sync and rescue_seen and read_conserve and count > 0:
		var rt2 := _read_t if _read_t >= 0 else tick
		if rt2 >= l_empty[i]:
			l_empty[i] = -1


func _apply_off(unit: int, off: bool) -> void:
	_marking = "set_off"
	if off:
		_units_off[unit] = true
	else:
		_units_off.erase(unit)
	for line in range(1, 9):
		var i: int = _key_idx.get(unit * 8 + line, -1)
		if i >= 0 and (l_off[i] == 1) != off:
			l_off[i] = 1 if off else 0
			# (No link changes: only the lines round it are made again; belts that a circuit switches
			# on and off every few ticks made the whole stepping order again each time.)
			_relines[i] = true
			_dirty_any = true


# ======================================================================== lanes and topology

static func _unit(key: int) -> int:
	return (key - 1) >> 3


static func _lnum(key: int) -> int:
	return ((key - 1) & 7) + 1


func _new_lane() -> int:
	if not _free_lanes.is_empty():
		var i: int = _free_lanes[_free_lanes.size() - 1]
		_free_lanes.resize(_free_lanes.size() - 1)
		l_xnext[i] = 0
		l_off[i] = 0
		l_run[i] = -1
		l_base[i] = 0
		l_load_tick[i] = -1
		return i
	var i := l_key.size()
	l_key.resize(i + 1)
	l_seq.resize(i + 1)
	l_xnext.resize(i + 1)
	l_kind.resize(i + 1)
	l_len.resize(i + 1)
	l_step.resize(i + 1)
	l_extra.resize(i + 1)
	l_x0.resize(i + 1)
	l_y0.resize(i + 1)
	l_x1.resize(i + 1)
	l_y1.resize(i + 1)
	l_xm.resize(i + 1)
	l_ym.resize(i + 1)
	l_read.resize(i + 1)
	l_load_tick.resize(i + 1)
	l_seen.resize(i + 1)
	l_empty.resize(i + 1)
	l_next.resize(i + 1)
	l_side.resize(i + 1)
	l_side_at.resize(i + 1)
	l_sp0.resize(i + 1)
	l_sp1.resize(i + 1)
	l_line.resize(i + 1)
	l_base.resize(i + 1)
	l_run.resize(i + 1)
	l_off.resize(i + 1)
	l_alive.resize(i + 1)
	l_run[i] = -1
	l_load_tick[i] = -1
	l_feeders.append(PackedInt32Array())
	l_sideins.append(PackedInt32Array())
	return i


static func _floordiv(a: int, b: int) -> int:
	var q := a / b
	if (a % b != 0) and ((a < 0) != (b < 0)):
		q -= 1
	return q


func _grid_add(i: int) -> void:
	var c := Vector2i(_floordiv(l_x1[i], 32), _floordiv(l_y1[i], 32))
	var a: PackedInt32Array = _entry_grid.get(c, PackedInt32Array())
	a.append(i)
	_entry_grid[c] = a
	c = Vector2i(_floordiv(l_x0[i], 1024), _floordiv(l_y0[i], 1024))
	a = _exit_grid.get(c, PackedInt32Array())
	a.append(i)
	_exit_grid[c] = a
	if (l_kind[i] == STRAIGHT or l_kind[i] == CURVE) and l_len[i] == 256 or l_kind[i] == UG_VISIBLE:
		c = Vector2i(_floordiv(l_x1[i], 512), _floordiv(l_y1[i], 512))
		a = _side_grid.get(c, PackedInt32Array())
		a.append(i)
		_side_grid[c] = a


func _grid_remove(i: int) -> void:
	for g in [[_entry_grid, Vector2i(_floordiv(l_x1[i], 32), _floordiv(l_y1[i], 32))],
			[_exit_grid, Vector2i(_floordiv(l_x0[i], 1024), _floordiv(l_y0[i], 1024))],
			[_side_grid, Vector2i(_floordiv(l_x1[i], 512), _floordiv(l_y1[i], 512))]]:
		var grid: Dictionary = g[0]
		var c: Vector2i = g[1]
		var a: Variant = grid.get(c)
		if a == null:
			continue
		var arr: PackedInt32Array = a
		var k := arr.find(i)
		if k >= 0:
			arr.remove_at(k)
			if arr.is_empty():
				grid.erase(c)
			else:
				grid[c] = arr


func _wait_remove(i: int) -> void:
	var k := l_xnext[i]
	if k == 0:
		return
	var w: Variant = _xnext_wait.get(k)
	if w == null:
		return
	var arr: PackedInt32Array = w
	var j := arr.find(i)
	if j >= 0:
		arr.remove_at(j)
	if arr.is_empty():
		_xnext_wait.erase(k)
	else:
		_xnext_wait[k] = arr


var why_mark := {}  # (probes) what marked lanes for relinking: name -> count
var _marking := ""


func _mark(i: int) -> void:
	if not _dirty.has(i):
		why_mark[_marking] = int(why_mark.get(_marking, 0)) + 1
	_dirty[i] = true
	_dirty_any = true


## The lane and every lane whose links it can change: those whose exit is near its entry or exit
## (next, side-loads), those naming it as next, those of its belt (splitters), those feeding it.
func _mark_near(i: int) -> void:
	_mark(i)
	for p in [Vector2i(l_x0[i], l_y0[i]), Vector2i(l_x1[i], l_y1[i])]:
		var cx := _floordiv(p.x, 1024)
		var cy := _floordiv(p.y, 1024)
		for dx in range(-1, 2):
			for dy in range(-1, 2):
				var a: Variant = _exit_grid.get(Vector2i(cx + dx, cy + dy))
				if a == null:
					continue
				for j in a:
					if absi(l_x0[j] - p.x) <= 700 and absi(l_y0[j] - p.y) <= 700:
						_mark(j)
	var w: Variant = _xnext_wait.get(l_key[i])
	if w != null:
		for j in w:
			_mark(j)
	var u := _unit(l_key[i])
	for line in range(1, 9):
		var j: int = _key_idx.get(u * 8 + line, -1)
		if j >= 0:
			_mark(j)
	for j in l_feeders[i]:
		_mark(j)


func _unlink(i: int) -> void:
	var n := l_next[i]
	if n >= 0:
		var f: PackedInt32Array = l_feeders[n]
		var k := f.find(i)
		if k >= 0:
			f.remove_at(k)
			l_feeders[n] = f
	var s := l_side[i]
	if s >= 0:
		var f2: PackedInt32Array = l_sideins[s]
		var k2 := f2.find(i)
		if k2 >= 0:
			f2.remove_at(k2)
			l_sideins[s] = f2
	l_next[i] = -1
	l_side[i] = -1
	l_sp0[i] = -1
	l_sp1[i] = -1


static func _near(ax: int, ay: int, bx: int, by: int) -> bool:
	return absi(ax - bx) <= 4 and absi(ay - by) <= 4


## sim.py's build() for one lane: its next (the bridge's, or the lane whose entry is at its exit:
## the last found, as sim.py), a splitter input's outputs, else where it side-loads.
## An underground exit's lines 3-4: unused by the belt (docs/BELT-RULES.md section 3), they lie over
## the hidden lane's end. Linked by geometry they gave the exit's lane a second feeder, its line going
## back through an empty phantom lane that items pushed back by a read and items out of the tunnel met in.
func _ug_back_half(i: int) -> bool:
	if l_kind[i] != OTHER:
		return false
	var v: int = _key_idx.get(_unit(l_key[i]) * 8 + 1, -1)
	return v >= 0 and l_kind[v] == UG_VISIBLE


func _link(a: int) -> void:
	var nxt := -1
	var kind := l_kind[a]
	if _ug_back_half(a):
		l_next[a] = -1
		return
	if l_xnext[a] != 0:
		nxt = _key_idx.get(l_xnext[a], -1)
	else:
		var cx := _floordiv(l_x0[a], 32)
		var cy := _floordiv(l_y0[a], 32)
		for dx in [-1, 0, 1]:
			for dy in [-1, 0, 1]:
				var arr: Variant = _entry_grid.get(Vector2i(cx + dx, cy + dy))
				if arr == null:
					continue
				for b in arr:
					# (Only an entrance's own visible half feeds its hidden line, which the bridge names
					# as its next; an exit's lines 3-4 take nothing from the belt.)
					if b != a and l_kind[b] != UG_HIDDEN and not _ug_back_half(b) and _near(l_x0[a], l_y0[a], l_x1[b], l_y1[b]):
						# (ug_guard) A tunnel comes out only into an underground's visible half.
						if ug_guard and kind == UG_HIDDEN and (l_kind[b] != UG_VISIBLE or _unit(l_key[b]) == _unit(l_key[a])):
							continue
						nxt = b
	# (ug_guard) An entrance whose tunnel leads nowhere (no exit: the bridge names none and no underground's
	# visible half starts at its end) ends at its own end, as the game's items stand there; nor does it side-load.
	var dead_end := false
	if ug_guard and kind == UG_VISIBLE and nxt >= 0 and l_kind[nxt] == UG_HIDDEN and not _tunnel_leads_on(nxt):
		nxt = -1
		dead_end = true
	if kind == SPLIT_IN:
		nxt = -1
	l_next[a] = nxt
	if nxt >= 0:
		var f: PackedInt32Array = l_feeders[nxt]
		f.append(a)
		l_feeders[nxt] = f
	if nxt >= 0 or kind == SPLIT_IN:
		return  # (a splitter's outputs side-load like belts; its inputs go into its outputs)
	if ug_guard and (kind == UG_HIDDEN or dead_end):
		return  # (ug_guard: a tunnel never side-loads, nor an entrance whose tunnel leads nowhere)
	# Side-loads: a lane whose exit is level with the middle of a straight lane in front, across it.
	var best_d := 0.0
	var best := -1
	var best_at := 0
	var cands := PackedInt32Array()
	var sx := _floordiv(l_x0[a], 512)
	var sy := _floordiv(l_y0[a], 512)
	for dx in [-1, 0, 1]:
		for dy in [-1, 0, 1]:
			var arr: Variant = _side_grid.get(Vector2i(sx + dx, sy + dy))
			if arr != null:
				cands.append_array(arr)
	if cands.size() > 1:
		var order: Array = Array(cands)
		order.sort_custom(func(x: int, y: int) -> bool: return l_seq[x] < l_seq[y])
		cands = PackedInt32Array(order)
	var unit := _unit(l_key[a])
	for b in cands:
		if _unit(l_key[b]) == unit or not (l_len[b] == 256 and l_kind[b] <= CURVE or l_kind[b] == UG_VISIBLE):
			continue  # (a straight belt, or an underground's visible half)
		var ex := l_x0[b]
		var ey := l_y0[b]
		var nx := l_x1[b]
		var ny := l_y1[b]
		var vx := ex - nx
		var vy := ey - ny
		var n2 := vx * vx + vy * vy
		if n2 == 0:
			continue
		var u := float((l_x0[a] - nx) * vx + (l_y0[a] - ny) * vy) / float(n2)
		if not (0.05 < u and u < 0.95):
			continue
		var px := float(nx) + float(vx) * u
		var py := float(ny) + float(vy) * u
		var d := sqrt((float(l_x0[a]) - px) ** 2 + (float(l_y0[a]) - py) ** 2)
		if d < 140.0 and (best < 0 or d < best_d):
			best_d = d
			best = b
			best_at = _round_half_even(float(l_len[b] - 1) * (1.0 - u))
	if best >= 0:
		l_side[a] = best
		l_side_at[a] = best_at
		var f2: PackedInt32Array = l_sideins[best]
		f2.append(a)
		l_sideins[best] = f2


## (ug_guard) Whether tunnel lane h leads on: the bridge names its exit (loaded or not), or (named none) an
## underground's visible half (another's) starts at its end; or no next to go by (next_named off).
func _tunnel_leads_on(h: int) -> bool:
	if l_xnext[h] != 0 or not next_named:
		return true  # (its exit named, loaded or not; or no next to go by)
	var cx := _floordiv(l_x0[h], 32)
	var cy := _floordiv(l_y0[h], 32)
	for dx in [-1, 0, 1]:
		for dy in [-1, 0, 1]:
			var arr: Variant = _entry_grid.get(Vector2i(cx + dx, cy + dy))
			if arr == null:
				continue
			for b in arr:
				var other_exit: bool = b != h and l_kind[b] == UG_VISIBLE and _unit(l_key[b]) != _unit(l_key[h])
				if other_exit and not _ug_back_half(b) and _near(l_x0[h], l_y0[h], l_x1[b], l_y1[b]):
					return true
	return false


static func _round_half_even(x: float) -> int:
	var r := roundf(x)
	if absf(x - floorf(x) - 0.5) < 1e-12:
		var fl := int(floorf(x))
		return fl if fl % 2 == 0 else fl + 1
	return int(r)


## Each splitter unit's Splitter (its turns kept across rebuilds).
func _build_splitters() -> void:
	_split_dirty = false
	var units := {}
	for i in l_key.size():
		if l_alive[i] == 1 and (l_kind[i] == SPLIT_IN or l_kind[i] == SPLIT_OUT):
			units[_unit(l_key[i])] = true
	var old := _splitters
	_splitters = {}
	for u in units:
		var sp: Splitter = old.get(u)
		var had_old := sp != null
		if not had_old:
			sp = Splitter.new()
			if _split_rules() and (edge_mode != EDGE_ORACLE or split_reset):
				# (split_state / split_quiet) New to the simulation: the game's state for one just built.
				sp.out_turn = PackedInt32Array([1, 1])
				sp.in_turn = PackedInt32Array([0, 0])
		sp.unit = u
		sp.ins = PackedInt32Array([-1, -1, -1, -1])
		sp.outs = PackedInt32Array([-1, -1, -1, -1])
		var lane_split := false
		for line in range(1, 9):
			var j: int = _key_idx.get(u * 8 + line, -1)
			if j >= 0 and l_kind[j] == SPLIT_OUT and line <= 4:
				lane_split = true
		var slots := {}  # the splitter line each lane plays -> lane
		for line in range(1, 9):
			var j: int = _key_idx.get(u * 8 + line, -1)
			if j < 0:
				continue
			var k := line
			if lane_split:
				k = {1: 1, 2: 3, 3: 5, 4: 7}.get(line, 0)
				if k == 0:
					continue
			slots[k] = j
			if k <= 4:
				sp.ins[((k - 1) / 2) * 2 + (k - 1) % 2] = j
				l_sp0[j] = (k - 1) / 2  # half
				l_sp1[j] = (k - 1) % 2  # side
			else:
				sp.outs[((k - 5) / 2) * 2 + (k - 5) % 2] = j
		var any_lane: int = slots.values()[0]
		var ex := l_extra[any_lane]
		var ui := int(u)
		if had_old and sp.last_extra >= 0 and sp.last_extra != ex:
			if split_quiet:
				_erase_splitter_side(ui * 2)
				_erase_splitter_side(ui * 2 + 1)
			else:
				_sq.erase(ui * 2)
				_sq.erase(ui * 2 + 1)
				_sq_chk.erase(ui * 2)
				_sq_chk.erase(ui * 2 + 1)
		sp.last_extra = ex
		var inp := ex % 3
		var outp := (ex / 3) % 3
		sp.filter = ex / 9
		var left := 0
		var o5: int = slots.get(5, -1)
		var o7: int = slots.get(7, -1)
		if o5 >= 0 and o7 >= 0:
			var vx := l_x0[o5] - l_x1[o5]
			var vy := l_y0[o5] - l_y1[o5]
			var lx := vy
			var ly := -vx
			left = 0 if (l_x0[o5] * lx + l_y0[o5] * ly) > (l_x0[o7] * lx + l_y0[o7] * ly) else 1
		sp.in_prio = -1 if inp == 0 else (left if inp == 1 else 1 - left)
		sp.out_prio = -1 if outp == 0 else (left if outp == 1 else 1 - left)
		if outp != 0:
			_sq.erase(ui * 2)
			_sq.erase(ui * 2 + 1)
			_sq_chk.erase(ui * 2)
			_sq_chk.erase(ui * 2 + 1)
		_splitters[u] = sp
	for ou_v in old:
		var ou := int(ou_v)
		if not _splitters.has(ou):
			var hk0 := ou * 2
			var hk1 := hk0 + 1
			if split_quiet:
				_erase_splitter_side(hk0)
				_erase_splitter_side(hk1)
			else:
				_sq.erase(hk0)
				_sq.erase(hk1)
				_sq_chk.erase(hk0)
				_sq_chk.erase(hk1)


## The splitter inputs on the same side as an output lane (they wait for room in it).
func _split_inputs_of(out_lane: int) -> PackedInt32Array:
	var r := PackedInt32Array()
	var sp: Splitter = _splitters.get(_unit(l_key[out_lane]))
	if sp == null:
		return r
	for k in 4:
		if sp.outs[k] == out_lane:
			var side := k % 2
			for x in [sp.ins[side], sp.ins[2 + side]]:
				if x >= 0:
					r.append(x)
	return r


func _swap_num(u: int, du: int) -> void:
	var has_nu := _num.has(u)
	var has_ndu := _num.has(du)
	if has_nu and has_ndu:
		var nu: int = _num[u]
		_num[u] = _num[du]
		_num[du] = nu
	elif has_nu:
		_num[du] = _num[u]
		_num.erase(u)
	elif has_ndu:
		_num[u] = _num[du]
		_num.erase(du)


func _line_connects_to(src: Line, dst_id: int) -> bool:
	if src.lanes.is_empty():
		return false
	var a0: int = src.lanes[0]
	if (l_next[a0] >= 0 and l_line[l_next[a0]] == dst_id) or (l_side[a0] >= 0 and l_line[l_side[a0]] == dst_id):
		return true
	if l_kind[a0] == SPLIT_OUT:
		for sp_in in _split_inputs_of(a0):
			if l_line[sp_in] == dst_id:
				return true
	return false


func _is_adjacent_line(a: Line, b: Line) -> bool:
	return _line_connects_to(a, b.id) or _line_connects_to(b, a.id)


func _fed_by_splitter(L: Line) -> bool:
	if L.lanes.is_empty():
		return false
	if l_kind[L.lanes[0]] == SPLIT_OUT:
		return true
	var b: int = L.lanes[L.lanes.size() - 1]
	for f in l_feeders[b]:
		if l_kind[f] == SPLIT_OUT:
			return true
	return false


## Relinks the lanes marked since the last time and rebuilds the lines round them.
var _relines := {}  # lane index -> true: lanes whose lines are made again (no link changes)


func _relink() -> void:
	if not _dirty_any:
		return
	_dirty_any = false
	if _dirty.is_empty():
		if _split_dirty:
			_build_splitters()
		_reline()
		return
	links_ver += 1
	for i in _relines:
		_dirty[i] = true
	_relines.clear()
	if ug_guard:
		# (ug_guard) A tunnel relinked: its entrance too (whether the tunnel leads on decides the entrance's next).
		for i in _dirty.keys():
			if l_kind[i] == UG_HIDDEN:
				var e: int = _key_idx.get(l_key[i] - 2, -1)
				if e >= 0 and not _dirty.has(e):
					_dirty[e] = true
	var lanes: Array = _dirty.keys()
	_dirty.clear()
	var touched := {}
	for i in lanes:
		if l_alive[i] == 0:
			continue
		touched[i] = true
		for x in [l_next[i], l_side[i]]:
			if x >= 0:
				touched[x] = true
	var was_unfed := {}  # alive lanes with no feeder before this relink
	if load_hold:
		for i in touched:
			if l_alive[i] == 1 and (l_feeders[i] as PackedInt32Array).is_empty() and (l_sideins[i] as PackedInt32Array).is_empty():
				was_unfed[i] = true
	var was_open := {}  # lanes that led nowhere before this relink
	for i in lanes:
		if l_alive[i] == 1:
			if l_next[i] < 0 and l_side[i] < 0 and l_kind[i] != SPLIT_IN:
				was_open[i] = true
			_unlink(i)
	# (Links in sim.py's lane order, so ties fall the same way.)
	lanes = lanes.filter(func(i: int) -> bool: return l_alive[i] == 1)
	lanes.sort_custom(func(x: int, y: int) -> bool: return l_seq[x] < l_seq[y])
	for i in lanes:
		_link(i)
		for x in [l_next[i], l_side[i]]:
			if x >= 0:
				touched[x] = true
	_build_splitters()
	# Lines change where links did: the lines of every lane touched and of the lanes feeding them.
	var dis := {}
	for i in touched:
		if l_alive[i] == 0:
			continue
		dis[l_line[i]] = true
		for f in l_feeders[i]:
			dis[l_line[f]] = true
		for f in l_sideins[i]:
			dis[l_line[f]] = true
	for id in dis:
		_dissolve_line(id)
	_order_dirty = true
	_run_dirty = true
	_order()  # (lanes first: rings are cut where sim.py starts them)
	_build_lines()
	for L in _lines:
		if L != null:
			L.ord = _lane_pos[L.lanes[0]]
	if _run_dirty:
		_runs()
	if ask_on_link and not (load_hold and loading_hold):
		# A lane that led nowhere loaded and now leads on: its items (and those behind it) ran off
		# or stood at its end meanwhile, where the game's stood behind what is in front: asked for again.
		var asked := {}
		for i in was_open:
			if l_alive[i] == 0 or (l_next[i] < 0 and l_side[i] < 0) or l_line[i] < 0:
				continue
			var L: Line = _lines[l_line[i]]
			if L == null or L.uid.is_empty() or asked.has(L.id):
				continue
			asked[L.id] = true
			for x in L.lanes:
				out_mismatch.append(l_key[x])
				out_mismatch_n.append(1)
		if load_hold:
			for i in was_unfed:
				if l_alive[i] == 0 or l_line[i] < 0 or tick - l_load_tick[i] <= 0:
					continue
				if (l_feeders[i] as PackedInt32Array).is_empty() and (l_sideins[i] as PackedInt32Array).is_empty():
					continue
				if asked.has(l_line[i]):
					continue
				out_mismatch.append(l_key[i])
				out_mismatch_n.append(1)


## Lines made again round lanes switched off or on: their own and those feeding them.
func _reline() -> void:
	var dis := {}
	for i in _relines:
		if l_alive[i] == 0:
			continue
		dis[l_line[i]] = true
		for f in l_feeders[i]:
			dis[l_line[f]] = true
		var nx := l_next[i]
		if nx >= 0:
			dis[l_line[nx]] = true
	_relines.clear()
	for id in dis:
		_dissolve_line(id)
	_build_lines()
	for L in _lines:
		if L != null and L.due == maxi(tick, 0) + 1 and L.lanes.size() > 0:
			L.ord = _lane_pos[L.lanes[0]]


## A line's items go to _pending (by lane) and its lanes are freed.
func _dissolve_line(id: int) -> void:
	if id < 0 or id >= _lines.size() or _lines[id] == null:
		return
	var L: Line = _lines[id]
	var t := tick
	_materialize(L, maxi(t, L.ft))
	var pos := L.f
	var li := 0
	for j in L.uid.size():
		if j > 0:
			pos += L.gap[j]
		while li + 1 < L.lanes.size() and pos >= L.base[li + 1]:
			li += 1
		var lane: int = L.lanes[li]
		_pending.append([lane, pos - L.base[li], L.uid[j], L.itm[j], L.stk[j], L.holds.has(L.uid[j])])
		_uid_line.erase(L.uid[j])
	for lane in L.lanes:
		l_line[lane] = -1
	L.alive = false
	_lines[id] = null
	_free_lines.append(id)


func _joinable(a: int, b: int) -> bool:
	if b < 0 or a == b or l_next[a] != b:
		return false
	# Belts, curves and undergrounds of one speed (splitters, loaders and the rest are lines of their own).
	if l_kind[a] > UG_HIDDEN or l_kind[b] > UG_HIDDEN or l_step[a] != l_step[b]:
		return false
	if l_off[a] == 1 or l_off[b] == 1:
		return false
	if verify_groups and not _vjoin(a, b):
		return false
	return (l_feeders[b] as PackedInt32Array).size() == 1 and (l_sideins[b] as PackedInt32Array).is_empty()


func _build_lines() -> void:
	var free_lanes: Array = []
	for i in l_key.size():
		if l_alive[i] == 1 and l_line[i] < 0:
			free_lanes.append(i)
	# (Twice over: a ring is cut into two lines below, and when the lane past the cut was walked
	# already, the second pass gives it its line.)
	for i in free_lanes + free_lanes:
		if l_line[i] >= 0:
			continue
		# Go to the front of its line.
		var front: int = i
		var guard := 0
		while _joinable(front, l_next[front]) and l_line[l_next[front]] < 0 and guard < 100000:
			front = l_next[front]
			guard += 1
			if front == i:
				# A ring: its front is the lane sim.py steps first (it sees the lane in front not
				# stepped yet), so the ring goes as sim.py's does.
				var x0 := l_next[i]
				while x0 != i:
					if _lane_pos[x0] < _lane_pos[front]:
						front = x0
					x0 = l_next[x0]
				break
		var L := _new_line()
		L.s = l_step[front]
		var x := front
		var b := 0
		while true:
			L.lanes.append(x)
			L.base.append(b)
			l_line[x] = L.id
			l_base[x] = b
			if l_off[x] == 1:
				L.off = true
			b += l_len[x]
			var nb := -1
			for f in l_feeders[x]:
				if _joinable(f, x) and l_line[f] < 0:
					nb = f
			# (A ring of lanes is cut into two lines: one never feeds itself.)
			if nb < 0 or nb == l_next[front]:
				break
			x = nb
		L.total = b
	# Their items back, by line.
	var per: Dictionary = {}
	for p in _pending:
		var lane: int = p[0]
		if l_alive[lane] == 0 or l_line[lane] < 0:
			_gone(p[2])
			continue
		var id: int = l_line[lane]
		if not per.has(id):
			per[id] = []
		per[id].append([l_base[lane] + int(p[1]), p[2], p[3], p[4], p[5]])
	_pending = []
	for id in per:
		var L: Line = _lines[id]
		var lst: Array = per[id]
		lst.sort_custom(func(a: Array, c: Array) -> bool: return a[0] < c[0] or a[0] == c[0] and a[1] < c[1])
		for e in lst:
			_append_sorted_build(L, int(e[0]), int(e[1]), int(e[2]), int(e[3]))
			if e[4]:
				L.holds[int(e[1])] = true


func _new_line() -> Line:
	var L := Line.new()
	if not _free_lines.is_empty():
		L.id = _free_lines[_free_lines.size() - 1]
		_free_lines.resize(_free_lines.size() - 1)
		_lines[L.id] = L
	else:
		L.id = _lines.size()
		_lines.append(L)
	L.ft = maxi(tick, 0)
	L.due = -1
	L.done_tick = _cur_t if _in_step else -1
	_set_due(L, maxi(tick, 0) + 1)
	return L


func _append_sorted_build(L: Line, pos: int, uid: int, item: int, stack: int) -> void:
	if L.uid.is_empty():
		L.f = pos
		L.span = 0
		L.gap.append(0)
	else:
		var g := pos - (L.f + L.span)
		L.gap.append(g)
		L.span += g
	L.uid.append(uid)
	L.itm.append(item)
	L.stk.append(stack)
	_rec_append(L, -1)
	_uid_line[uid] = L.id
	_number(L, L.uid.size() - 1)
	L.lp = 1


## sim.py's order: lanes depth first after the lanes their items go on into, splitter inputs
## together; a line goes where its front lane does.
func _order() -> void:
	if not _order_dirty:
		return
	_order_dirty = false
	var nl := l_key.size()
	var all: Array = []
	for i in nl:
		if l_alive[i] == 1:
			all.append(i)
	all.sort_custom(func(x: int, y: int) -> bool: return l_seq[x] < l_seq[y])
	# Nodes: lanes, then splitters (in the order of their first lane), as sim.py's build().
	var sps: Array = []
	var seen := {}
	var outs := {}  # unit -> its outputs in lane order
	for i in all:
		if l_kind[i] == SPLIT_IN or l_kind[i] == SPLIT_OUT:
			var u := _unit(l_key[i])
			if not seen.has(u) and _splitters.has(u):
				seen[u] = true
				var sp: Splitter = _splitters[u]
				sp.node = nl + sps.size()
				sps.append(sp)
			if l_kind[i] == SPLIT_OUT:
				if not outs.has(u):
					outs[u] = []
				outs[u].append(i)
	var roots: Array = all.duplicate()
	for sp in sps:
		roots.append(sp.node)
	var state := PackedByteArray()
	state.resize(nl + sps.size())
	var order := PackedInt32Array()
	var stack_x := PackedInt32Array()
	var stack_i := PackedInt32Array()
	for r in roots:
		if state[r] != 0:
			continue
		stack_x.append(r)
		stack_i.append(0)
		while not stack_x.is_empty():
			var top := stack_x.size() - 1
			var x: int = stack_x[top]
			var k: int = stack_i[top]
			stack_x.resize(top)
			stack_i.resize(top)
			if k == 0:
				if state[x] != 0:
					continue
				state[x] = 1
			var deps: Array
			if x >= nl:
				deps = outs.get((sps[x - nl] as Splitter).unit, [])
			elif l_next[x] >= 0:
				deps = [l_next[x]]
			elif l_side[x] >= 0:
				deps = [l_side[x]]
			elif l_kind[x] == SPLIT_IN and _splitters.has(_unit(l_key[x])):
				deps = [(_splitters[_unit(l_key[x])] as Splitter).node]
			else:
				deps = []
			if k < deps.size():
				stack_x.append(x)
				stack_i.append(k + 1)
				var y: int = deps[k]
				if state[y] == 0:
					stack_x.append(y)
					stack_i.append(0)
			else:
				state[x] = 2
				order.append(x)
	# A splitter's inputs aren't in the order themselves: their splitter is, after its outputs, and
	# steps them (their lines share its place).
	var pos := PackedInt32Array()
	pos.resize(nl)
	var n := 0
	for x in order:
		if x >= nl:
			var sp2: Splitter = sps[x - nl]
			for j in sp2.ins:
				if j >= 0:
					pos[j] = n
			n += 1
		elif l_kind[x] != SPLIT_IN:
			pos[x] = n
			n += 1
	_lane_pos = pos


## Each straight lane's run beyond its exit: straight lanes of its speed and direction in a row.
func _runs() -> void:
	_run_dirty = false
	for i in l_key.size():
		l_run[i] = -1
	for i in l_key.size():
		if l_alive[i] == 0 or l_run[i] >= 0:
			continue
		var chain := PackedInt32Array()
		var x := i
		while true:
			chain.append(x)
			var nx := l_next[x]
			if l_kind[x] != STRAIGHT or nx < 0 or l_kind[nx] != STRAIGHT or l_step[nx] != l_step[x] \
					or l_off[nx] == 1 or signi(l_x0[x] - l_x1[x]) != signi(l_x0[nx] - l_x1[nx]) \
					or signi(l_y0[x] - l_y1[x]) != signi(l_y0[nx] - l_y1[nx]) or chain.size() > 100000:
				break
			if l_run[nx] >= 0:
				break
			if chain.has(nx):
				break
			x = nx
		# Back from the last of them.
		var last: int = chain[chain.size() - 1]
		var acc := 0
		var nl := l_next[last]
		var cont := nl >= 0 and l_kind[last] == STRAIGHT and l_kind[nl] == STRAIGHT and l_step[nl] == l_step[last] \
				and l_off[nl] == 0 and l_run[nl] >= 0 \
				and signi(l_x0[last] - l_x1[last]) == signi(l_x0[nl] - l_x1[nl]) \
				and signi(l_y0[last] - l_y1[last]) == signi(l_y0[nl] - l_y1[nl])
		if cont:
			acc = l_run[nl] + l_len[nl]
		for k in range(chain.size() - 1, -1, -1):
			var c: int = chain[k]
			l_run[c] = acc if l_kind[c] == STRAIGHT else 0
			acc = l_run[c] + l_len[c] if l_kind[c] == STRAIGHT else 0


# ======================================================================== stepping

func _set_due(L: Line, d: int) -> void:
	L.due = d
	if d < 0:
		return
	if _in_step and d == _cur_t:
		_heap_push((L.ord << 24) | L.id)
		return
	var b: Variant = _bucket.get(d)
	if b == null:
		_bucket[d] = [L.id]
	else:
		(b as Array).append(L.id)


## Something changed this line or ahead of it: step it at the first tick that can still see it.
func _wake(L: Line) -> void:
	if _in_step:
		var t := _cur_t
		if L.done_tick != t and L.ord > _cur_ord:
			if L.due != t:
				_set_due(L, t)
		elif L.due < 0 or L.due > t + 1:
			_set_due(L, t + 1)
	else:
		var t2 := tick + 1
		if L.due < 0 or L.due > t2:
			_set_due(L, t2)


func _heap_push(v: int) -> void:
	var h := _heap
	h.append(v)
	var i := h.size() - 1
	while i > 0:
		var p := (i - 1) >> 1
		if h[p] <= v:
			break
		h[i] = h[p]
		i = p
	h[i] = v


func _heap_pop() -> int:
	var h := _heap
	var top := h[0]
	var last := h[h.size() - 1]
	h.resize(h.size() - 1)
	var n := h.size()
	if n == 0:
		return top
	var i := 0
	while true:
		var c := 2 * i + 1
		if c >= n:
			break
		if c + 1 < n and h[c + 1] < h[c]:
			c += 1
		if h[c] >= last:
			break
		h[i] = h[c]
		i = c
	h[i] = last
	return top


func _step_tick() -> void:
	var r0 := Time.get_ticks_usec()
	_relink()
	us_relink += Time.get_ticks_usec() - r0
	var t := tick + 1
	given.clear()
	if (split_wake or _split_rules()) and not _splitters.is_empty():
		_note_outputs()
	_in_step = true
	_cur_t = t
	_cur_ord = -1
	var b: Variant = _bucket.get(t)
	_bucket.erase(t)
	if b != null:
		for id in b:
			var L: Line = _lines[id] if id < _lines.size() else null
			if L != null and L.due == t:
				_heap_push((L.ord << 24) | id)
	while not _heap.is_empty():
		var v := _heap_pop()
		var id := v & 0xFFFFFF
		var L: Line = _lines[id] if id < _lines.size() else null
		if L == null or L.due != t or L.done_tick == t:
			continue
		_cur_ord = L.ord
		var l0: int = L.lanes[0]
		if l_kind[l0] == SPLIT_IN and _splitters.has(_unit(l_key[l0])):
			var sp: Splitter = _splitters[_unit(l_key[l0])]
			if sp.done_tick != t:
				sp.done_tick = t
				var c1 := Time.get_ticks_usec() if profile else 0
				_step_side(sp, 0, t)
				_step_side(sp, 1, t)
				if profile:
					step_us[1] += Time.get_ticks_usec() - c1
			continue
		L.done_tick = t
		if profile:
			var c0 := Time.get_ticks_usec()
			_step_line(L, t)
			var edge := l_next[l0] < 0 and not _is_sidesplit(l0) and edge_mode == EDGE_ORACLE
			step_us[0 if edge else 1] += Time.get_ticks_usec() - c0
		else:
			_step_line(L, t)
	_in_step = false
	tick = t
	if not _ldr.is_empty():
		_loader_step(t)  # (--belt-verify-loader: loaders' puts and takes, after the lines)


## (split_wake) Each splitter output's hindmost item where it is now (the end of the tick before the
## one about to be stepped), the last one's kept.
func _note_outputs() -> void:
	for sp: Splitter in _splitters.values():
		for o in sp.outs:
			if o < 0:
				continue
			_ob2[o] = _ob1.get(o, -1)
			var b := -1
			var id := l_line[o]
			if id >= 0 and _lines[id] != null:
				var X: Line = _lines[id]
				if not X.uid.is_empty():
					_materialize(X, tick)
					var q := X.f + X.span - l_base[o]
					if q >= 0 and q < l_len[o]:
						b = q
			_ob1[o] = b
		if split_wake_r4:
			for i in sp.ins:
				if i >= 0:
					_ib2[i] = _ib1.get(i, -1)
					_ib1[i] = _lane_sig(i, tick)


## (split_wake_r4) A lane's line's front and back where they are at tick t, as one number (-1: no items):
## it differs between two ticks when the lane's items moved.
func _lane_sig(lane: int, t: int) -> int:
	var id := l_line[lane]
	if id < 0 or _lines[id] == null:
		return -1
	var X: Line = _lines[id]
	if X.uid.is_empty():
		return -1
	_materialize(X, t)
	return (X.f - l_base[lane] + 1048576) * 4194304 + (X.f + X.span - l_base[lane] + 1048576)


## (split_wake_r4) R&D's wait rule for output o of splitter sp's side, an item of input l0 waiting at t.
func _r4_wait(sp: Splitter, side: int, o: int, l0: int, t: int) -> bool:
	var lx: int = t - int(_side_x.get(sp.unit * 2 + side, -100))
	var li: int = int(_side_in.get(sp.unit * 2 + side, -1))
	var oth := sp.ins[li * 2 + side] if li >= 0 else -1
	var oth_mv := oth >= 0 and int(_ib1.get(oth, -1)) != int(_ib2.get(oth, -1))
	var step := l_step[l0]
	if oth_mv and lx * step < GAP + step:
		return true
	var oo: int = sp.outs[(1 if o == sp.outs[side] else 0) * 2 + side]
	if oo < 0 or lx > 3 or int(_ob1.get(oo, -1)) == int(_ob2.get(oo, -1)):
		return false
	return _out_back(oo, t) != int(_ob1.get(oo, -1))


## (split_wake_r4) An output's hindmost item's position in it at tick t (-1: none), as _note_outputs.
func _out_back(o: int, t: int) -> int:
	var id := l_line[o]
	if id < 0 or _lines[id] == null:
		return -1
	var X: Line = _lines[id]
	if X.uid.is_empty():
		return -1
	_materialize(X, t)
	var q := X.f + X.span - l_base[o]
	return q if q >= 0 and q < l_len[o] else -1


func _step_input(lane: int, t: int) -> void:
	if lane < 0 or l_line[lane] < 0:
		return
	var L: Line = _lines[l_line[lane]]
	if L == null or L.due != t or L.done_tick == t:
		return
	L.done_tick = t
	_step_line(L, t)


## A splitter side's two inputs, in the order its in_turn says. While that isn't known (the replay's
## first ticks), both orders are tried and the one that does what the game did is kept (sim.py).
func _step_side(sp: Splitter, side: int, t: int) -> void:
	if split_quiet and (not _sxg.is_empty() or not _sxq.is_empty() or not _sxp_in.is_empty()):
		_teach(sp, side, t)
	if sp.in_turn[side] >= 0 or sp.in_prio >= 0 or edge_mode != EDGE_ORACLE:
		var first := sp.in_prio if sp.in_prio >= 0 else maxi(sp.in_turn[side], 0)
		_step_input(sp.ins[first * 2 + side], t)
		_step_input(sp.ins[(1 - first) * 2 + side], t)
		return
	var lanes := [sp.ins[side], sp.ins[2 + side], sp.outs[side], sp.outs[2 + side]]
	var lines: Array = []
	for x in lanes:
		if x >= 0 and l_line[x] >= 0 and not lines.has(l_line[x]):
			lines.append(l_line[x])
	var saved: Array = []
	for id in lines:
		saved.append(_snap(_lines[id]))
	var out_turn := sp.out_turn.duplicate()
	var outs_n := out_uid.size()
	var gone_n := out_gone.size()
	var before := sp.crossed
	for first in 2:
		if first == 1:
			for k in lines.size():
				_unsnap(_lines[lines[k]], saved[k])
			sp.out_turn = out_turn.duplicate()
			_trim_out(outs_n, gone_n)
		sp.in_turn[side] = first
		before = sp.crossed
		_step_input(sp.ins[first * 2 + side], t)
		_step_input(sp.ins[(1 - first) * 2 + side], t)
		var ok := true
		for id in lines:
			var L: Line = _lines[id]
			_materialize(L, t)
			var q := L.f
			for j in L.uid.size():
				if j > 0:
					q += L.gap[j]
				var g: Variant = oracle.get(L.uid[j])
				if g != null:
					var li := _lane_at(L, q)
					if int(g[0]) != l_key[L.lanes[li]] or int(g[1]) != q - L.base[li]:
						ok = false
						break
			if not ok:
				break
		if ok:
			break
	if sp.crossed == before:
		sp.in_turn[side] = -1  # (nothing crossed: still not known)


func _snap(L: Line) -> Array:
	return [L.uid.duplicate(), L.itm.duplicate(), L.stk.duplicate(), L.gap.duplicate(), L.f, L.span, L.ft,
		L.mode, L.ck, L.due, L.lp, L.lp2_from, L.lp2, L.bp, L.bp_tick, L.arr, L.arr_tick, L.done_tick,
		L.rs.duplicate(), L.rv.duplicate(), L.pr_has, L.pr_pos, L.pr_t, L.pr_v, L.holds.duplicate()]


func _unsnap(L: Line, a: Array) -> void:
	L.uid = a[0]
	L.itm = a[1]
	L.stk = a[2]
	L.gap = a[3]
	L.f = a[4]
	L.span = a[5]
	L.ft = a[6]
	L.mode = a[7]
	L.ck = a[8]
	L.due = a[9]
	L.lp = a[10]
	L.lp2_from = a[11]
	L.lp2 = a[12]
	L.bp = a[13]
	L.bp_tick = a[14]
	L.arr = a[15]
	L.arr_tick = a[16]
	L.done_tick = a[17]
	L.rs = a[18]
	L.rv = a[19]
	L.pr_has = a[20]
	L.pr_pos = a[21]
	L.pr_t = a[22]
	L.pr_v = a[23]
	L.holds = a[24]
	for u in L.uid:
		_uid_line[u] = L.id


func _trim_out(n: int, ng: int) -> void:
	out_uid.resize(mini(out_uid.size(), n))
	out_item.resize(mini(out_item.size(), n))
	out_stack.resize(mini(out_stack.size(), n))
	out_key.resize(mini(out_key.size(), n))
	out_pos.resize(mini(out_pos.size(), n))
	out_tick.resize(mini(out_tick.size(), n))
	out_speed.resize(mini(out_speed.size(), n))
	out_reach.resize(mini(out_reach.size(), n))
	out_run.resize(mini(out_run.size(), n))
	out_num.resize(mini(out_num.size(), n))
	out_gone.resize(mini(out_gone.size(), ng))
	out_gone_tick.resize(mini(out_gone_tick.size(), ng))
	out_gone_at.resize(mini(out_gone_at.size(), ng))
	out_gone_why.resize(mini(out_gone_why.size(), ng))


## Items closer than 64 behind the one in front on a splitter's output can only be a priority input's,
## standing till they are 64 behind (sim.py does this when it loads the game's state).
func mark_split_holds() -> void:
	_relink()
	for L in _lines:
		if L == null or l_kind[L.lanes[0]] != SPLIT_OUT:
			continue
		for j in range(1, L.uid.size()):
			if L.gap[j] < GAP:
				L.holds[L.uid[j]] = true


func _materialize(L: Line, t: int) -> void:
	if t <= L.ft:
		return
	var d := t - L.ft
	if L.mode == 1:
		L.f -= L.s * d
	elif L.mode == 2:
		L.gap[L.ck] -= L.s * d
		L.span -= L.s * d
	L.ft = t


func _front_at(L: Line, t: int) -> int:
	if L.mode == 1 and t > L.ft:
		return L.f - L.s * (t - L.ft)
	return L.f


func _back_at(L: Line, t: int) -> int:
	var b := L.f + L.span
	if L.mode != 0 and t > L.ft:
		b -= L.s * (t - L.ft)
	return b


func _done(X: Line, t: int) -> bool:
	return X.done_tick == t or X.ord < _cur_ord


## sim.py's ahead_limit from a line's front: [0, new, old] the hindmost item in front (in this line's
## positions: now and before this tick's move), [1, limit] a dead end there, [2] nothing near.
var _ah_new := 0
var _ah_old := 0
var _ah_grow := 0  # (gap_walk) the opening the line in front has left this tick
var _still := false  # the line just stepped moved nothing


func _ahead(A: Line, t: int) -> int:
	var x := l_next[A.lanes[0]]
	var off := 0
	while x >= 0 and off <= WALK:
		if l_off[x] == 1:
			_ah_new = -off
			return 1
		var X: Line = _lines[l_line[x]]
		if not X.uid.is_empty():
			var bn: int
			var bo: int
			_ah_grow = X.w_grow if X.w_tick == t else X.s
			if _done(X, t):
				bn = _back_at(X, t)
				if X.bp_tick == t:
					bo = X.bp
				elif X.mode != 0:
					bo = bn + X.s
				else:
					bo = bn
			else:
				bo = _back_at(X, t - 1)
				bn = bo - X.s
			var e := l_base[x] + l_len[x]
			_ah_new = bn - e - off
			_ah_old = bo - e - off
			return 0
		off += l_base[x] + l_len[x]
		x = l_next[X.lanes[0]]
	if x < 0:
		_ah_new = -off
		return 1
	return 2


func _is_sidesplit(l0: int) -> bool:
	return l_side[l0] >= 0 or l_kind[l0] == SPLIT_IN


func _is_load_held(A: Line, t: int) -> bool:
	if not load_hold or A == null or A.lanes.is_empty():
		return false
	if loading_hold:
		return true
	if not loading_wave:
		return false
	var b: int = A.lanes[A.lanes.size() - 1]
	if b < 0:
		return false
	if not (l_feeders[b] as PackedInt32Array).is_empty() or not (l_sideins[b] as PackedInt32Array).is_empty():
		return false
	if l_kind[b] == LOADER:
		return false
	if l_kind[b] == SPLIT_OUT:
		var sp: Splitter = _splitters.get(_unit(l_key[b]))
		if sp != null:
			for k in 4:
				if sp.ins[k] >= 0:
					return false
	return l_load_tick[b] >= 0 and t - l_load_tick[b] <= FRONTIER_HOLD_TICKS


## One tick of a line, exactly sim.py's lane steps for its lanes.
func _step_line(A: Line, t: int) -> void:
	n_line_steps += 1
	_materialize(A, t - 1)
	if not gap_walk and not _drop_held.is_empty():
		if _drop_hold_on(A, t):  # (drop_hold: held or let go as the gaps are now, a read's included)
			n_drop_hold += 1
	var n := A.uid.size()
	A.w_tick = -1
	if n == 0:
		A.mode = 0
		A.due = -1
		A.ft = t
		_promise(A, t)
		return
	if A.off:
		A.mode = 0
		A.ft = t
		A.bp = A.f + A.span
		A.bp_tick = t
		_emit_pattern(A, t, 0)
		A.due = -1
		_promise(A, t)
		return
	if _is_load_held(A, t):
		n_load_hold += 1
		A.mode = 0
		A.ft = t
		A.bp = A.f + A.span
		A.bp_tick = t
		_emit_pattern(A, t, 0)
		if loading_hold:
			A.due = -1
		else:
			var b: int = A.lanes[A.lanes.size() - 1]
			_set_due(A, l_load_tick[b] + FRONTIER_HOLD_TICKS + 1)
		_promise(A, t)
		return
	var s := A.s
	var l0: int = A.lanes[0]
	var len0 := l_len[l0]
	var nx := l_next[l0]
	var sidesplit := _is_sidesplit(l0)
	var n_eff := n
	if A.arr_tick == t:
		n_eff = n - A.arr
	var F := A.f
	var back_old := F + A.span
	# The front item's limit.
	var lk := 0  # 0 tuple (la new, lo old), 1 scalar la
	var la := 0
	var lo := 0
	var ah_grow := s
	var in0 := F < len0
	# A lane leading out: its wall (set_wall). wall_i: the wall item's index when items run off ahead of it.
	var wall_i := -1
	var wall_p := 0
	var wall_on := nx < 0 and not sidesplit and _walled(l_key[l0])
	if wall_on:
		lk = 1
		var w: Variant = _wall_at(l_key[l0], t)
		if w == null:
			la = F  # (none yet: it stands)
		elif int(w[1]) == 0:
			la = FAR
		else:
			var iw := A.uid.find(int(w[1]))
			if iw > 0:
				la = FAR
				wall_i = iw
				wall_p = int(w[2])
			else:
				la = int(w[2])  # (the item itself, or not here: the front stops there)
	elif in0 and sidesplit:
		lk = 1
		la = FAR
	elif in0 and nx < 0:
		lk = 1
		if edge_mode == EDGE_ORACLE:
			var u: int = A.uid[0]
			given[u] = true
			var g: Variant = oracle.get(u)
			if g != null and int(g[0]) == l_key[l0]:
				la = int(g[1])
			else:
				la = FAR
		elif edge_mode == EDGE_STOP:
			la = 0
		else:
			la = FAR
	else:
		var r := _ahead(A, t)
		if r == 0:
			la = _ah_new
			lo = _ah_old
			ah_grow = _ah_grow
		elif r == 1:
			lk = 1
			la = _ah_new
		else:
			lk = 1
			la = FAR
	var spd_change := nx >= 0 and l_step[nx] != s
	var ns := l_step[nx] if nx >= 0 else s
	_seg_i.resize(0)
	_seg_v.resize(0)
	# --- the head: items processed one by one (crossing the exit, or in a side/split lane 0) ---
	var hb := s
	if sidesplit:
		hb = maxi(hb, len0)
	var holds := A.holds
	if gap_walk and not holds.is_empty():
		holds.clear()  # (the walk does what the hold rule did)
	var held := not holds.is_empty()
	if held:
		hb = 1 << 40  # (items held by a splitter's priority input: all one by one)
	# (gap_walk) A line with a gap under GAP (or whose front is under GAP behind the item in front of it): every item one
	# by one, by the walk. w_rem: what is left of the step at the item just walked; w_grow: the opening left this tick.
	var wk := gap_walk and ((lk == 0 and F - lo < GAP) or (A.sg and _short_gap(A, n_eff)))
	var w_rem := 0
	var w_grow := s
	if wk:
		hb = 1 << 40
	# A lane leading out of the square (the replay): the item behind one that left follows the game.
	var open_front := nx < 0 and not sidesplit and edge_mode == EDGE_ORACLE
	var hp := PackedInt32Array()  # old positions
	var hm := PackedInt32Array()  # moves
	var p := F
	var m_prev := 0
	var i := 0
	while i < n_eff:
		var follow := false
		if i > 0:
			p += A.gap[i]
			follow = open_front and p < len0 and hp[i - 1] - hm[i - 1] < 0
			if p >= hb and not follow and i > wall_i:
				break
		var mf := s
		if p - s < 0 and spd_change and s > 0:
			mf = p + ((s - p) * ns) / s
		var m: int
		if wk:
			if i == 0 and lk == 1:
				m = mf if la == FAR else maxi(0, mini(mf, p - la))
				w_rem = 0 if m >= mf else s - m
			else:
				var wg := A.gap[i]
				if i == 0:
					wg = p - lo
					w_rem = clampi(s - (lo - la), 0, 2 * s)
					w_grow = ah_grow
				if wg > GAP:
					if w_rem > 0:
						w_rem -= mini(wg - GAP, w_rem)
				elif wg < GAP and not _own_gap(A, i):
					var gr := mini(GAP - wg, w_grow)
					if gr > 0:
						w_rem += gr
						w_grow -= gr
				m = s - w_rem
				if m < 0 and p - m > A.total - 1:
					m = mini(0, maxi(m, p - (A.total - 1)))  # (a gap can't open past the line's back end)
					w_rem = s - m
		elif i == 0:
			if lk == 1:
				m = mf if la == FAR else maxi(0, mini(mf, p - la))
			elif held and holds.has(A.uid[0]):
				m = maxi(0, mini(mf, (lo - la) + (p - lo) - GAP))
			else:
				m = maxi(0, mini(mf, (lo - la) + maxi(0, (p - lo) - GAP)))
		elif held and holds.has(A.uid[i]):
			m = maxi(0, mini(mf, m_prev + A.gap[i] - GAP))
		else:
			m = maxi(0, mini(mf, m_prev + maxi(0, A.gap[i] - GAP)))
		if i == wall_i:
			m = maxi(0, mini(m, p - wall_p))
			if wk:
				w_rem = maxi(0, s - m)
		if follow:
			var g: Variant = oracle.get(A.uid[i])
			if g != null and int(g[0]) == l_key[l0]:
				m = maxi(0, mini(mf, p - int(g[1])))
				given[A.uid[i]] = true
				if wk:
					w_rem = maxi(0, s - m)
		hp.append(p)
		hm.append(m)
		m_prev = m
		i += 1
	var h := i  # items 0 .. h-1 are the head
	# New head positions; what leaves at the exit.
	var hn := PackedInt32Array()
	hn.resize(h)
	for k in h:
		hn[k] = hp[k] - hm[k]
	var keep := PackedByteArray()  # 1 stays, 0 left
	keep.resize(h)
	keep.fill(1)
	var removed := 0
	var gone_front := false
	if sidesplit and wk:
		# (gap_walk) One by one from the front: an item past the exit joins the other lane or crosses the splitter, and
		# the next is then the line's front; one that has to wait stands at 0 and those behind it walk from there.
		var has_prev := false
		var prev_old := 0
		w_rem = 0
		w_grow = s
		for k in h:
			var np := hn[k] if k == 0 else hp[k] - s
			if has_prev:
				var wg2 := hp[k] - prev_old
				if wg2 > GAP:
					if w_rem > 0:
						w_rem -= mini(wg2 - GAP, w_rem)
				elif wg2 < GAP and not _own_gap(A, k):
					var gr2 := mini(GAP - wg2, w_grow)
					if gr2 > 0:
						w_rem += gr2
						w_grow -= gr2
				np = hp[k] - (s - w_rem)
				if np > hp[k] and np > A.total - 1:
					np = maxi(hp[k], A.total - 1)
					w_rem = s - (hp[k] - np)
			else:
				if np < 0:
					var ok2: bool
					if l_side[l0] >= 0:
						ok2 = _side_put(A, k, l0, np, hp[k], t)
					else:
						ok2 = _split_put(A, k, l0, np, t, hp, hn, h)
					if ok2:
						keep[k] = 0
						removed += 1
						hn[k] = np
						continue
					np = 0
				w_rem = maxi(0, s - (hp[k] - np))
				has_prev = true
			prev_old = hp[k]
			hn[k] = np
			hm[k] = hp[k] - np
	elif sidesplit:
		# sim.py: the lane-0 items moved; past the exit they join the other lane or the splitter's
		# outputs where there is room, else wait at 0; behind one that waited they stand a gap back.
		for k in h:
			if hn[k] < 0:
				var ok: bool
				if l_side[l0] >= 0:
					ok = _side_put(A, k, l0, hn[k], hp[k], t)
				else:
					ok = _split_put(A, k, l0, hn[k], t, hp, hn, h)
				if ok:
					keep[k] = 0
					removed += 1
				else:
					hn[k] = 0
		var lim := FAR
		for k in h:
			if keep[k] == 0:
				continue
			if lim > FAR and hn[k] < lim:
				hn[k] = lim
			lim = hn[k] + GAP
	else:
		for k in h:
			if hn[k] >= 0:
				break
			if nx >= 0:
				if head_move:
					_emit_left(A, k, t, hp, hn)
				_transfer(A, k, nx, hn[k], hp[k], t)
				keep[k] = 0
				removed += 1
			elif edge_mode == EDGE_RUN_OFF or wall_on:
				if head_move:
					_emit_left(A, k, t, hp, hn)
				keep[k] = 0
				removed += 1
				_uid_line.erase(A.uid[k])
				holds.erase(A.uid[k])
				_gone(A.uid[k])
			# (EDGE_ORACLE: it stays, past the end, as in sim.py.)
	# --- the tail: tight gaps carry the move, loose gaps take up the slack ---
	var m_tail := s
	var tail_first_new := 0
	if h < n_eff:
		var p_h := p  # old position of item h (computed when the head loop stopped)
		var m_h: int
		if sidesplit:
			# The first item behind lane 0: limited by lane 0's hindmost item as it is now, or the end.
			var lastk := -1
			for k in range(h - 1, -1, -1):
				if keep[k] == 1:
					lastk = k
					break
			var mf2 := s
			if lastk >= 0:
				m_h = maxi(0, mini(mf2, (hp[lastk] - hn[lastk]) + maxi(0, (p_h - hp[lastk]) - GAP)))
			else:
				m_h = clampi(p_h - 0, 0, mf2)
		elif h == 0:
			m_h = 0  # (unreachable: the head always holds item 0)
		else:
			m_h = maxi(0, mini(s, hm[h - 1] + maxi(0, A.gap[h] - GAP)))
		_seg_push(h, m_h)
		tail_first_new = p_h - m_h
		m_tail = _tail(A, h + 1, m_h, n_eff)
	elif h < n:
		tail_first_new = p + A.gap[h]  # (the first arrived item: it stays where it is)
	# (No head when every item arrived this tick, into a ring's line not stepped yet: they stand.)
	var m_last := m_tail if h < n_eff else (hm[h - 1] if h > 0 else 0)
	# --- write the line back ---
	# Head records: compare and emit before indices shift.
	_emit_head(A, t, h, hp, hm, hn, keep)
	# Remove the head items that left, rewrite the head's positions.
	var new_head := PackedInt32Array()
	var idx_keep := PackedInt32Array()
	for k in h:
		if keep[k] == 1:
			new_head.append(hn[k])
			idx_keep.append(k)
	var arrived := A.arr_tick == t and A.arr > 0
	_compact_head(A, h, idx_keep, new_head, tail_first_new, n_eff)
	n = A.uid.size()
	A.ft = t
	A.mode = 0
	if wk:
		A.w_grow = w_grow
		A.w_tick = t
	if gap_walk and A.sg:
		# (A step by the old rule of a line with no gap under GAP leaves none; items that arrived this tick may.)
		A.sg = _short_gap(A, n) if wk or arrived else false
	if n == 0:
		A.due = -1
		_promise(A, t)
		_put_self_side(A, t)
		return
	# The back: the arrived items' (they didn't move), the tail's, or the last head item's.
	if arrived:
		A.span = back_old - A.f
	elif h < n_eff:
		A.span = back_old - m_last - A.f
	else:
		A.span = new_head[new_head.size() - 1] - A.f
	if arrived:
		# The arrived items didn't move: the gap in front of the first of them took the move.
		var fa := n - A.arr
		if h < n_eff and fa >= 1:
			A.gap[fa] += m_last
	elif h < n_eff:
		A.bp = back_old
		A.bp_tick = t
	else:
		A.bp = hp[idx_keep[idx_keep.size() - 1]]
		A.bp_tick = t
	_emit_tail(A, t, h - removed)
	# Did anything move? (Side-loads and splitters waiting for room here look again only then.)
	var moved := removed > 0
	if not moved:
		for k in h:
			if hn[k] != hp[k]:
				moved = true
				break
	if not moved:
		for v in _seg_v:
			if v != 0:
				moved = true
				break
	if moved:
		_wake_waiting(A)
	_still = not moved
	_schedule(A, t)
	_put_self_side(A, t)


## The side-loads and splitter inputs that put items onto this line: they wait for room in it.
func _wake_waiting(A: Line) -> void:
	var back: int = A.lanes[A.lanes.size() - 1]
	for f in l_sideins[back]:
		var id := l_line[f]
		if id >= 0 and _lines[id] != null:
			_wake(_lines[id])
	if l_kind[back] == SPLIT_OUT:
		for j in _split_inputs_of(back):
			if l_line[j] >= 0 and _lines[l_line[j]] != null:
				_wake(_lines[l_line[j]])


func _split_outs_asleep(in_lane: int) -> bool:
	var sp: Splitter = _splitters.get(_unit(l_key[in_lane]))
	if sp == null:
		return true
	var side := l_sp1[in_lane]
	return _asleep(sp.outs[side]) and _asleep(sp.outs[2 + side])


func _asleep(lane: int) -> bool:
	if lane < 0 or l_line[lane] < 0:
		return true
	var X: Line = _lines[l_line[lane]]
	return X == null or X.mode == 0 and X.due < 0


## (gap_walk) Whether any of the line's first n items stands under GAP behind the one in front of it.
func _short_gap(A: Line, n: int) -> bool:
	var g := A.gap
	for j in range(1, mini(n, g.size())):
		if g[j] < GAP and not _own_gap(A, j):
			return true
	return false


## (gap_walk) Whether item i of line A or the one in front of it is one of belt_items.gd's own stand-ins (a Z drop
## shown before the game's item is put): the walk opens no gap for one, as drop_hold held none: the game's item is
## not there yet, and a real item can pass the spot meanwhile.
static func _own_gap(A: Line, i: int) -> bool:
	return A.uid[i] >= DROP_OWN_UID0 or (i > 0 and A.uid[i - 1] >= DROP_OWN_UID0)


func _min_gap(A: Line) -> int:
	var g := A.gap
	var m := 1 << 30
	for j in range(1, g.size()):
		if g[j] < m:
			m = g[j]
	return m


## Pushes a movement run (index, speed) for the emitter.
func _seg_push(i: int, v: int) -> void:
	var n := _seg_v.size()
	if n > 0 and _seg_v[n - 1] == v:
		return
	_seg_i.append(i)
	_seg_v.append(v)


## Items i0 .. n_eff - 1 behind one that moved m: tight gaps carry m, loose ones take up the slack.
func _tail(A: Line, i0: int, m: int, n_eff: int) -> int:
	var s := A.s
	var i := i0
	while m < s:
		var k := _next_loose(A, i, n_eff)
		if k >= n_eff:
			break
		var mk := mini(s, m + A.gap[k] - GAP)
		A.gap[k] -= mk - m
		A.span -= mk - m
		_seg_push(k, mk)
		m = mk
		i = k + 1
	return m


func _next_loose(A: Line, from: int, lim: int) -> int:
	var g := A.gap
	var k := from
	if from <= A.lp:
		k = A.lp
		while k < lim and g[k] <= GAP:
			k += 1
		A.lp = k
		return k
	if from >= A.lp2_from and from <= A.lp2:
		k = A.lp2
		while k < lim and g[k] <= GAP:
			k += 1
		A.lp2 = k
		return k
	while k < lim and g[k] <= GAP:
		k += 1
	A.lp2_from = from
	A.lp2 = k
	return k


## The head items that stay keep their new positions; those gone are cut; the gap behind the head
## is set from the first tail item's new position (the tail's gaps are already updated).
func _compact_head(A: Line, h: int, idx_keep: PackedInt32Array, new_head: PackedInt32Array,
		tail_first_new: int, n_eff: int) -> void:
	var n := A.uid.size()
	var removed := h - idx_keep.size()
	if removed == 0 and h == 1:
		A.f = new_head[0]
		if n > 1:
			A.gap[1] = tail_first_new - new_head[0]
			if A.gap[1] > GAP:
				A.lp = 1
		return
	var has_tail := h < n
	# Positions: head explicit; the tail from tail_first_new by its gaps (from h + 1 on).
	if removed > 0:
		# Records: drop the removed indices from the runs.
		var drop := PackedInt32Array()
		var kk := 0
		for k in h:
			if kk < idx_keep.size() and idx_keep[kk] == k:
				kk += 1
			else:
				drop.append(k)
		for k in range(drop.size() - 1, -1, -1):
			_rec_remove(A, drop[k])
		# Arrays.
		var nu := PackedInt64Array()
		var ni := PackedInt32Array()
		var nk := PackedInt32Array()
		for k in idx_keep:
			nu.append(A.uid[k])
			ni.append(A.itm[k])
			nk.append(A.stk[k])
		nu.append_array(A.uid.slice(h))
		ni.append_array(A.itm.slice(h))
		nk.append_array(A.stk.slice(h))
		var ng := PackedInt32Array()
		ng.resize(idx_keep.size())
		ng.append_array(A.gap.slice(h))
		A.uid = nu
		A.itm = ni
		A.stk = nk
		A.gap = ng
		A.lp = maxi(1, A.lp - removed)
		if A.lp2_from < (1 << 29):
			A.lp2_from = maxi(1, A.lp2_from - removed)
			A.lp2 = maxi(A.lp2_from, A.lp2 - removed)
	var hk := idx_keep.size()
	n = A.uid.size()
	if n == 0:
		A.f = 0
		A.span = 0
		return
	# Head positions.
	var span := 0
	if hk > 0:
		A.f = new_head[0]
		for k in range(1, hk):
			A.gap[k] = new_head[k] - new_head[k - 1]
			if A.gap[k] > GAP and k < A.lp:
				A.lp = k
		if has_tail:
			A.gap[hk] = tail_first_new - new_head[hk - 1]
			if A.gap[hk] > GAP and hk < A.lp:
				A.lp = hk
	else:
		A.f = tail_first_new
	A.gap[0] = 0
	A.lp = maxi(1, mini(A.lp, n))


# ---------------------------------------------------------------- moving items between lines

## An item past a line's exit goes on into the next lane (at its back), as sim.py.
func _transfer(A: Line, k: int, nx: int, new_pos: int, old_pos: int, t: int) -> void:
	var X: Line = _lines[l_line[nx]]
	var u: int = A.uid[k]
	var e := l_base[nx] + l_len[nx]
	var done := _done(X, t)
	_materialize(X, t if done else t - 1)
	var at := e + new_pos
	var j := _insert(X, at, u, A.itm[k], A.stk[k], -1)
	if A.holds.has(u):
		A.holds.erase(u)
		X.holds[u] = true
	if not done and j == X.uid.size() - 1:
		if X.arr_tick != t:
			X.arr_tick = t
			X.arr = 0
		X.arr += 1
	if j == X.uid.size() - 1:
		X.bp = e + old_pos
		X.bp_tick = t
	# Records: an item going on along its run at its speed in a line flowing the same keeps its record.
	if X.mode != 0 and done:
		_rec_set_one(X, j, X.s)
		_emit_one(u, X.itm[j], X.stk[j], nx, at - l_base[nx], t, X.s, at)
	if X.mode == 0 or not done:
		_wake(X)
	_touched_promise(X, t)


## sim.py's side-load: onto the other lane a step past the point level with this lane's exit, where
## there is room (64 to the item in front, 61 to the one behind), else it waits.
func _side_put(A: Line, k: int, l0: int, new_pos: int, _old_pos: int, t: int) -> bool:
	var b := l_side[l0]
	var X: Line = _lines[l_line[b]]
	var jj0 := l_side_at[l0]
	# (A step past the point level with the side lane: 59 for 68 moving 8.)
	var at := jj0 - 1 + new_pos
	var top := jj0 + (63 if side_limit else 60)
	var nn := -1
	if side_rule:
		# (side_rule) N: the point, one less for the lane further along the main belt (its point in the belt's front half).
		nn = jj0 - 1 if jj0 < l_len[b] / 2 else jj0
		at = nn + new_pos
		top = nn + (63 if side_limit else 60)
	var u: int = A.uid[k]
	if X == A:
		# Onto its own back lane (a loop whose end side-loads onto its start; one on Aquilo crashed the
		# C++ twin): the line is being stepped, its head and item count taken before the move, so the
		# item can't go in yet. Whether it fits is judged on the lane as the line stands; it goes in
		# once the step has written the line back, as into a line stepped already (_put_self_side).
		var fit := _side_at(A, b, at, false, nn)
		if fit > top or fit >= l_len[b]:
			return false
		_self_side.append([A, u, A.itm[k], A.stk[k], A.holds.has(u), b, at, nn])
		A.holds.erase(u)
		return true
	var done := _done(X, t)
	_materialize(X, t if done else t - 1)
	# Behind what is in the way on the other lane, but never further back than the side lane's own
	# width (60 past the point), else it waits. (side_cut) Onto a line not stepped yet: ahead of what is behind.
	var cut := side_cut and not done and nn < 0
	at = _side_at(X, b, at, cut, nn)
	if at > top or at >= l_len[b]:
		return false
	_side_insert(X, b, at, u, A.itm[k], A.stk[k], A.holds.has(u), t)
	A.holds.erase(u)
	if cut:
		n_side_cut += 1
		if not gap_walk:
			_hold_drop(u)  # (the items it cut in ahead of stand till GAP behind it)
	if side_ask:
		n_side_ask += 1
		out_side_ask.append(l_key[b])
		if l_next[b] >= 0:
			out_side_ask.append(l_key[l_next[b]])
	return true


## Where an item side-loaded at `at` on lane b of line X goes: where an item of that lane (after its
## move this tick) is in the way, 64 behind it instead, and behind the next if that is in the way
## too (_side_put says how far back is too far). cut (side_cut): only items ahead of `at` are in the way.
func _side_at(X: Line, b: int, at: int, cut := false, nn := -1) -> int:
	var lo := l_base[b]
	var hi := lo + l_len[b]
	var n := X.uid.size()
	if nn >= 0 and n > 0:
		# (side_rule) From the items up to two gaps in front of lane b on to its end, front first: one ahead of the point
		# or where the item would land (or in front of that), and under GAP in front of where it would land, puts it GAP
		# behind itself. An item behind where it lands is no obstacle.
		var q2 := X.f + X.span
		var j2 := n - 1
		while j2 > 0 and q2 - X.gap[j2] >= lo - 2 * GAP:
			q2 -= X.gap[j2]
			j2 -= 1
		while j2 < n:
			if q2 >= hi:
				break
			var ql2 := q2 - lo
			if (ql2 < nn or ql2 <= at) and ql2 > at - GAP:
				at = ql2 + GAP
			j2 += 1
			if j2 < n:
				q2 += X.gap[j2]
		return at
	if n > 0:
		# The first item of lane b (from the back).
		var q := X.f + X.span
		var j := n - 1
		while j > 0 and q - X.gap[j] >= lo:
			q -= X.gap[j]
			j -= 1
		if q >= lo or lo == 0:
			while j < n:
				if q >= hi:
					break
				var ql := q - lo
				if at - GAP < ql and ql < (at + side_cut_margin if cut else at + GAP - 3):
					at = ql + GAP
				j += 1
				if j < n:
					q += X.gap[j]
	return at


## A side-loaded item into lane b of line X at `at`.
## (side_read) A late read (as of _read_t, applied at tick) of lane i at a side-load: [items], or [] when not such a
## lane (read_age as before). Each item moves on by what the lane moves in the time, but no closer than the read's
## own gap (at most 64) to the item ahead, never past the line's end; an item that could have reached the line's end
## in the time goes where the simulation has it, and one the simulation already put through the side-load stays
## where it is; items it has that came onto the lane from behind since the read stay too. Lanes of a line whose
## front side-loads, and every lane of a line side-loaded onto while it is stepped every tick.
## (BeltSimNative's twin, which says why.)
func _side_read_fix(i: int, L: Line, items: PackedInt64Array) -> Array:
	var feeder := not L.lanes.is_empty() and l_side[L.lanes[0]] >= 0
	# (Or a lane of the line leading into one: items it hands on cross where the read can't see them.)
	var target := false
	if not feeder:
		var T: Line = L
		for hop in 2:
			if T == null or target:
				break
			for x in T.lanes:
				if not (l_sideins[x] as PackedInt32Array).is_empty():
					target = true
					break
			var nx: int = -1 if T.lanes.is_empty() else l_next[T.lanes[0]]
			T = _lines[l_line[nx]] if nx >= 0 and l_line[nx] >= 0 else null
	# (gap_walk: every lane's late read is aged this way, not only a side-load's. An item that came onto the lane
	# since the read stays, one the simulation already took past its front stays where that put it: aged as a block,
	# a read a tick old took a crossing back or set an entering item back a step. Not a line whose head stands while
	# its tail flows: read_age's own rule for it, as before. On a line not flowing as one, no item is put further on
	# than the simulation has it: a standing item has not moved.)
	var wide := gap_walk and walk_age and not feeder and not target and not (L.mode == 2 and L.ck > 0 and L.ck < L.uid.size())
	if (not feeder and not target and not wide) or items.is_empty():
		return []
	if walk_fix and not feeder and not target and L.mode == 0 and L.pr_v == 0 and not L.uid.is_empty():
		return []
	var clamp_all := wide and L.mode != 1 and (not walk_fix or L.pr_v == 0)
	var out := PackedInt64Array()
	var aged := (tick - _read_t) * l_step[i]
	var lo := l_base[i]
	var at := {}
	var p := L.f
	for j in L.uid.size():
		if j > 0:
			p += L.gap[j]
		at[L.uid[j]] = p
	var prev := 0
	var prev_r := 0
	var first := true
	var through := false
	for k in items.size() / 4:
		var u := items[k * 4]
		var r := int(items[k * 4 + 2])
		var np := maxi(r - aged, 0)
		var has := at.has(u)
		if has and int(at[u]) < lo and int(at[u]) >= r + lo - aged:
			n_side_kept += 1
			if gap_walk and walk_age:
				# (gap_walk) The item behind it opens its gap from where the simulation has this one (past the lane's front).
				through = true
				prev = int(at[u]) - lo
				prev_r = r
			continue
		if has and (SIDE_ALL or clamp_all or (first and r + lo - aged <= 0)):
			if side_ask and not feeder and L.mode == 1 and r + lo - aged > 0 and not L.holds.has(u):
				# (side_ask) On a flowing line side-loaded onto (not one whose front waits at a side-load), too far
				# from its end to have stood waiting there and not held: it flowed on since the read, as any read's
				# item (the simulation's place, a join's guess, is not kept).
				n_side_clamped += 1
			else:
				var c := mini(maxi(int(at[u]) - lo, np), r)
				if c != np:
					n_side_clamped += 1
				np = c
		elif first and r + lo - aged <= 0:
			if not has and _uid_line.has(u):
				n_side_kept += 1
				continue
		if through and first and r - prev_r < GAP:
			np = maxi(np, prev + mini(GAP, r - prev_r + maxi(prev_r - prev, 0)))
		through = false
		if not first:
			var rg := r - prev_r
			if gap_walk and walk_age and rg < GAP:
				# (gap_walk) A gap under GAP in the read has opened since by what the item in front moved, up to GAP.
				rg = mini(GAP, rg + maxi(prev_r - prev, 0))
			np = maxi(np, prev + mini(rg, GAP))
		first = false
		prev = np
		prev_r = r
		out.append_array([u, items[k * 4 + 1], np, items[k * 4 + 3]])
	var lpos_w := L.lanes.find(i)
	var keep_behind := not walk_fix or feeder or target or L.mode == 1 \
			or (lpos_w >= 0 and lpos_w + 1 < L.lanes.size()) or not (l_feeders[i] as PackedInt32Array).is_empty()
	if keep_behind:
		var listed := {}
		for k in items.size() / 4:
			listed[items[k * 4]] = true
		var len_i := l_len[i]
		var back := -GAP if out.is_empty() else int(out[out.size() - 2])
		p = L.f
		for j in L.uid.size():
			if j > 0:
				p += L.gap[j]
			var c := p - lo
			if c >= len_i:
				break
			if c < 0 or c < len_i - aged or c < back + GAP - 3 or listed.has(L.uid[j]):
				continue
			out.append_array([L.uid[j], L.itm[j], c, L.stk[j]])
			back = c
			n_side_kept += 1
	n_aged += out.size() / 4
	if feeder or target:
		n_side_read += 1
	else:
		n_side_read_wide += 1
	return [out]


## (side_read) A late read of lane i, a lane side-loaded onto, already aged: the simulation's items on it that
## joined from a side lane after the read's tick, and fit between the read's, are kept (the read is from before
## they came). (BeltSimNative's twin.)
func _side_keep_joined(i: int, L: Line, items: PackedInt64Array) -> PackedInt64Array:
	var lo := l_base[i]
	var hi := lo + l_len[i]
	var out := items.duplicate()
	var in_read := {}
	for k in items.size() / 4:
		in_read[items[k * 4]] = true
	var kept := false
	var p := L.f
	for j in L.uid.size():
		if j > 0:
			p += L.gap[j]
		var u := L.uid[j]
		if p < lo or p >= hi or in_read.has(u):
			continue
		if not _side_joined.has(u) or int(_side_joined[u]) <= _read_t:
			continue
		var c := p - lo
		var fits := true
		var at_k := out.size() / 4
		for k in out.size() / 4:
			var dq := c - int(out[k * 4 + 2])
			# (side_rule: only an item in front of it, or where it is, is in its way; one behind it is no obstacle, however
			# close, as where it joined. And only one of the read's: two that joined since keep the gap they have here, which
			# the walk opens.)
			if (dq >= 0 and dq < GAP - 3 and in_read.has(out[k * 4])) if side_rule and walk_age else absi(dq) < GAP - 3:
				fits = false
				break
			if at_k == out.size() / 4 and int(out[k * 4 + 2]) > c:
				at_k = k
		if not fits:
			continue
		var row := PackedInt64Array([u, L.itm[j], c, L.stk[j]])
		var head := out.slice(0, at_k * 4)
		head.append_array(row)
		head.append_array(out.slice(at_k * 4))
		out = head
		n_side_kept += 1
		kept = true
	if kept:
		n_side_keep_joined += 1
	return out


func _side_insert(X: Line, b: int, at: int, u: int, item: int, stack: int, held: bool, t: int) -> void:
	if side_read:
		if _side_joined.size() > 4096:
			for k in _side_joined.keys():
				if int(_side_joined[k]) < t - 600:
					_side_joined.erase(k)
		_side_joined[u] = t
	var lo := l_base[b]
	var jj := _insert(X, lo + at, u, item, stack, -1)
	if held:
		X.holds[u] = true
	if jj == X.uid.size() - 1:
		X.bp = lo + at
		X.bp_tick = t
	_wake(X)
	_touched_promise(X, t)


## Side-loads onto a line's own back lane, made while it was stepped (_side_put): [line, uid, item,
## stack, held, lane, at].
var _self_side: Array = []


## The side-loads line A made onto its own back lane during its step, put in now that the step has
## written it back (A.ft is t): where they fit on the lane as it is now, at worst its back end.
func _put_self_side(A: Line, t: int) -> void:
	if _self_side.is_empty():
		return
	var later: Array = []
	for e: Array in _self_side:
		if e[0] != A:
			later.append(e)  # (another line's: left for the end of its own step)
			continue
		var b: int = e[5]
		var at := mini(_side_at(A, b, int(e[6]), false, int(e[7])), l_len[b] - 1)
		_side_insert(A, b, at, int(e[1]), int(e[2]), int(e[3]), bool(e[4]), t)
	_self_side = later


var _sp_newpos := 0  # (an item's new position, as _fallback_ok may change it)


## sim.py's splitter: into the output its turn says (or its priority, or its filter), where there is
## room, else the other (with an output priority, only as _fallback_ok allows); else it waits. (Kept
## apart so measured splitter rules can replace it.)
func _split_put(A: Line, k: int, l0: int, new_pos: int, t: int, hp: PackedInt32Array,
		hn: PackedInt32Array, h: int) -> bool:
	_sp_newpos = new_pos
	var sp: Splitter = _splitters.get(_unit(l_key[l0]))
	if sp == null:
		return false
	var packed_side := false
	var hk_p := sp.unit * 2 + l_sp1[l0]
	var half := l_sp0[l0]
	if split_packed and not _sxp.is_empty():
		# (split_packed: a side the bridge sends packed rows for crosses only what they let go.)
		var pf := _packed_for(hk_p, t, A.uid[k])
		packed_side = pf[1] != 0
		if pf[0] >= 0:
			n_packed_held += 1
			if split_wake_held:
				_sp_retry[l0] = t + SXP_RETRY if pf[0] >= SXP_OPEN else pf[0] + 1
			return false
		var sq_settled := split_quiet and _sq.has(hk_p) and bool((_sq[hk_p] as Array)[0])
		if split_pack_fix and packed_side and not sq_settled and not _sx.has(hk_p) and _sxp.has(hk_p):
			var sa: PackedInt64Array = _sxp[hk_p]
			if sa.size() >= 3 and int(sa[1 + half]) != 0:
				var st0: int = int(sa[0])
				if t - st0 <= 12:
					var wait_until := mini(t + 6, st0 + 12)
					if wait_until > t:
						n_packed_held += 1
						if split_wake_held:
							_sp_retry[l0] = wait_until
						return false
	if not packed_side and not _in_holds.is_empty() and _in_holds.has(l0):
		var hold_t := int(_in_holds[l0])
		if t > hold_t:
			if splitter_fix and t - hold_t >= HOLD_TTL:
				_in_holds.erase(l0)
				_wake(A)
			else:
				n_held += 1
				return false
	var side := l_sp1[l0]
	var uid: int = A.uid[k]
	var item: int = A.itm[k]
	if _split_rules() and (not _sxg.is_empty() or not _sxq.is_empty() or not _sxp_in.is_empty()):
		_teach(sp, side, t)
	var hint_out := -1
	var hint_hv := -1
	var waited := false
	if split_hints and not _sx.is_empty():
		var hk := sp.unit * 2 + side
		if _sx.has(hk):
			var hv := _hint_for(_sx[hk], t, uid)
			if hv == 2:
				n_hint_held += 1
				if split_wake_held:
					# (The game moves it on the tick after the last hint that has it at the front.)
					_sp_retry[l0] = _hint_end(_sx[hk], t, uid) + 1
				return false
			if hv == 0 or hv == 1:
				hint_hv = hv
				hint_out = sp.outs[hv * 2 + side]
	if sp.out_turn[side] < 0 and sp.out_prio < 0 and sp.filter == 0:
		# Its turn not known yet: the way the game sent this item says it (the replay).
		var g: Variant = oracle.get(uid)
		if g != null:
			for hh in 2:
				var o0: int = sp.outs[hh * 2 + side]
				if o0 >= 0 and l_key[o0] == int(g[0]):
					sp.out_turn[side] = hh
	var tries := PackedInt32Array()
	if sp.filter != 0:
		var fh := sp.out_prio if sp.out_prio >= 0 else 0
		tries.append(sp.outs[(fh if item == sp.filter else 1 - fh) * 2 + side])
	elif sp.out_prio >= 0:
		tries.append(sp.outs[sp.out_prio * 2 + side])
		tries.append(sp.outs[(1 - sp.out_prio) * 2 + side])
	else:
		var tt := maxi(sp.out_turn[side], 0)
		tries.append(sp.outs[tt * 2 + side])
		tries.append(sp.outs[(1 - tt) * 2 + side])
	if hint_out >= 0:
		tries = PackedInt32Array([hint_out])
		n_hint_steered += 1
	for ti in tries.size():
		var o: int = tries[ti]
		if o < 0:
			continue
		if _split_rules() and ti == 1 and sp.out_prio >= 0 and tries[0] >= 0:
			_flag(sp.unit * 2 + side, 0, t + UNPRED_TTL)
		if ti == 1 and sp.out_prio >= 0 and tries[0] >= 0 and not _fallback_ok(A, k, l0, tries[0], hp, hn, h, t):
			break
		var X: Line = _lines[l_line[o]]
		_materialize(X, t)
		var olen := l_len[o]
		var empty := X.uid.is_empty()
		var back_l := X.f + X.span - l_base[o]
		var at := olen - SPLIT_BUFFER + _sp_newpos
		if not empty:
			at = maxi(at, back_l + GAP)
			if (split_wake or _split_rules()) and at < olen and sp.in_prio < 0 and sp.out_prio < 0 and sp.filter == 0:
				var b1: int = _ob1.get(o, -1)
				if b1 >= 0 and b1 + GAP >= olen and b1 == int(_ob2.get(o, -1)):
					var lx: int = t - int(_side_x.get(sp.unit * 2 + side, -100))
					var oo: int = sp.outs[(1 if o == sp.outs[side] else 0) * 2 + side]
					if _split_rules():
						# (The output stood full the tick before and has room now: crossed, as the rules say, and marked.)
						_flag(sp.unit * 2 + side, 1, t + UNPRED_TTL)
						# Note: keep compatible with split_quiet (skipping _r4_wait when split_quiet handles full/crossing waits).
						if walk_fix and not split_quiet and split_wake_r4 and _r4_wait(sp, side, o, l0, t):
							n_woke += 1
							waited = true
							continue
					elif split_wake_r4:
						if _r4_wait(sp, side, o, l0, t):
							n_woke += 1
							waited = true
							continue
					elif lx >= 1 and (lx <= 2 or lx == 3 and oo >= 0 and int(_ob1.get(oo, -1)) != int(_ob2.get(oo, -1))):
						n_woke += 1
						waited = true
						continue
		var hold := false
		if at >= olen and sp.in_prio == half and (empty or back_l < olen - 1):
			# The priority input's item goes in anyway, at the output's back, however close the item
			# in front, and stands there until it is 64 behind it.
			at = olen - 1
			hold = true
		if at < olen:
			var jj := _insert(X, l_base[o] + at, uid, item, A.stk[k], -1)
			A.holds.erase(uid)
			if hold:
				X.holds[uid] = true
			if jj == X.uid.size() - 1:
				X.bp = l_base[o] + at
				X.bp_tick = t
			sp.crossed += 1
			_side_x[sp.unit * 2 + side] = t
			_side_in[sp.unit * 2 + side] = half
			sp.out_turn[side] = 1 - (0 if o == sp.outs[side] else 1)
			sp.in_turn[side] = 1 - half
			if _split_rules() and sp.out_prio >= 0 and sp.filter == 0 and o != sp.outs[sp.out_prio * 2 + side]:
				# (Into the other output than the priority's, a hint's choice included: the priority output was full.)
				_flag(sp.unit * 2 + side, 0, t + UNPRED_TTL)
			if _split_rules():
				# (The side this line feeds: put onto an empty line the item may reach it a step early, and one that crossed
				# here while this side was marked is no surer. Until it has had time to get there.)
				var mk := _marked(sp.unit * 2 + side, t)
				var fl := _run_end(X, not mk) if mk or empty else -1
				if fl >= 0 and l_kind[fl] == SPLIT_IN:
					_flag(_unit(l_key[fl]) * 2 + l_sp1[fl], 2, t + _run_len / maxi(1, l_step[fl]) + UNPRED_TTL)
			_wake(X)
			_touched_promise(X, t)
			return true
	if splitter_fix and hint_out >= 0:
		sp.out_turn[side] = 1 - hint_hv
	if waited and split_wake_held:
		_sp_retry[l0] = t + 1
	if _split_rules() and sp.in_prio < 0 and sp.out_prio < 0 and sp.filter == 0:
		_flag(sp.unit * 2 + side, 1, t + UNPRED_TTL)
	return false


## (split_state) A splitter side's next crossing is not settled by the rules, for reason `r` (0 UNPRED_PRIO, 1
## UNPRED_WAITED, 2 UNPRED_EMPTY), until tick `until`.
func _flag(hk: int, r: int, until: int) -> void:
	var a: PackedInt64Array = _unpred.get(hk, PackedInt64Array([-1000000, -1000000, -1000000, 0, 0, 0]))
	if a[r] < tick:
		a[3 + r] += 1  # (a new stretch of it)
	a[r] = maxi(a[r], until)
	_unpred[hk] = a


## (split_state) The front lane of the game's line X is part of (the run of belts on from it, which here may be
## several lines), when the run ends at a splitter's input or a side-load, else -1; with empty_only, only when none
## of the lines after X has an item (X had none when one was put onto it: measured, the game then sometimes moves the
## item two steps that tick; not on a run that just ends). _run_len: the run's length from X's back end.
var _run_len := 0


func _run_end(X: Line, empty_only: bool) -> int:
	var Y: Line = X
	_run_len = 0
	for hop in 16:
		if empty_only and Y != X and not Y.uid.is_empty():
			return -1
		_run_len += Y.total
		var fl: int = Y.lanes[0]
		if l_kind[fl] == SPLIT_IN or l_side[fl] >= 0:
			return fl
		var nx := l_next[fl]
		if nx < 0 or l_line[nx] < 0 or _lines[l_line[nx]] == null:
			return -1
		Y = _lines[l_line[nx]]
	return -1


func _marked(hk: int, t: int) -> bool:
	var a: PackedInt64Array = _unpred.get(hk, PackedInt64Array())
	return a.size() >= 3 and (t <= a[0] or t <= a[1] or t <= a[2])


## (split_state) Why splitter `unit`'s side `side` (0, 1) is not predicted at the simulation's tick: UNPRED_* bits, 0
## when the rules settle its next crossing. For whoever decides which lanes still need the game's reads.
func split_unpredicted(unit: int, side: int) -> int:
	var bits := 0
	var sp: Splitter = _splitters.get(unit)
	if sp != null and sp.taught[side] == 0:
		bits |= UNPRED_ASSUMED
	var a: PackedInt64Array = _unpred.get(unit * 2 + side, PackedInt64Array())
	if a.size() >= 3:
		for r in 3:
			if tick <= a[r]:
				bits |= 1 << r
	return bits


## (split_state; tests) Every side ever marked: unit * 2 + side -> [stretches of UNPRED_PRIO, of UNPRED_WAITED, of
## UNPRED_EMPTY].
func split_unpredicted_counts() -> Dictionary:
	var d := {}
	for hk: int in _unpred:
		var a: PackedInt64Array = _unpred[hk]
		d[hk] = [a[3], a[4], a[5]]
	return d


## (split_state; tests) split_unpredicted for the side an output or input lane of a splitter belongs to (-1: not one).
func split_unpredicted_lane(key: int) -> int:
	var i: int = _key_idx.get(key, -1)
	if i < 0 or (l_kind[i] != SPLIT_IN and l_kind[i] != SPLIT_OUT):
		return -1
	var sp: Splitter = _splitters.get(_unit(key))
	if sp == null:
		return -1
	var j := sp.outs.find(i)
	if j < 0:
		j = sp.ins.find(i)
	return split_unpredicted(sp.unit, j % 2) if j >= 0 else -1


## (split_state) The turns of side `side` as the bridge's hints have them, before an item is tried at tick t. Hints
## (`bs.sx`, add_split_hint) list, at the bridge's tick T, every item on the side's two outputs (out0, out1: one record
## a pair, back first) and the item at each input's front (in0, in1). Against the hints before them, at T': exactly
## one item on the outputs at T that was on neither at T' is a lone crossing in (T', T]. It is in out<h>: the next
## item goes to the other output (out_turn 1 - h). It was in<k> at T': input k crossed last, the other goes first
## (in_turn 1 - k); where it was neither front at T' (it came to the front and crossed between the two), the input is
## not taught. Two or more new items (both inputs crossed, or one twice) teach neither. Both hold from the end of tick
## T, so they are set at the first try after it. An item the simulation still has in front of this side has not
## crossed here yet: the turns are then set so that it does, into that output. A packed row (`bs.sx` with out0 -1,
## add_split_packed) lists no outputs: one front replaced by another, the other unchanged, teaches the input only.
func _teach(sp: Splitter, side: int, t: int) -> void:
	var hk := sp.unit * 2 + side
	if _sxg.has(hk):
		var g: Array = _sxg[hk]
		if not bool(g[9]) and t > int(g[0]):
			g[9] = true
			_lone(hk, g)
	if _sxq.has(hk):
		var q: PackedInt64Array = _sxq[hk]
		var j := 0
		while j < q.size() and q[j] < t:
			var nu := q[j + 1]
			var nh := int(q[j + 2])
			var ot := 1 - nh
			var it := -1 if q[j + 3] < 0 else 1 - int(q[j + 3])
			var still := _on_input(sp, side, nu)
			if still >= 0:
				ot = nh
				it = still
			_set_turns(sp, side, ot, it)
			j += 4
		if j >= q.size():
			_sxq.erase(hk)
		elif j > 0:
			_sxq[hk] = q.slice(j)
	if _sxp_in.has(hk):
		var p: Array = _sxp_in[hk]
		if t > int(p[0]):
			_sxp_in.erase(hk)
			var still2 := _on_input(sp, side, int(p[1]))
			_set_turns(sp, side, -1, still2 if still2 >= 0 else 1 - int(p[2]))


## (split_state) A finished group of hints g of side hk against the one before: its lone crossing, if it has one,
## queued for _teach.
func _lone(hk: int, g: Array) -> void:
	if int(g[5]) < 0:
		if not split_quiet:
			return
		var g0: PackedInt64Array = g[1]
		var g1: PackedInt64Array = g[2]
		if g0.size() + g1.size() == 1:
			var nu := int(g1[0]) if g0.is_empty() else int(g0[0])
			var nh := 1 if g0.is_empty() else 0
			var unit := hk >> 1
			var side := hk & 1
			var sp: Splitter = _splitters.get(unit)
			if sp != null:
				var ik := _on_input(sp, side, nu)
				if ik >= 0:
					var q1: PackedInt64Array = _sxq.get(hk, PackedInt64Array())
					q1.append_array(PackedInt64Array([int(g[0]), nu, nh, ik]))
					_sxq[hk] = q1
		return
	var prev: Dictionary = g[6]
	var nu := 0
	var nh := -1
	var nn := 0
	for h in 2:
		for u in (g[1 + h] as PackedInt64Array):
			if not prev.has(u):
				nn += 1
				nu = u
				nh = h
	if nn != 1:
		return
	var ik := -1
	if nu == int(g[7]) and nu != int(g[8]):
		ik = 0
	elif nu == int(g[8]) and nu != int(g[7]):
		ik = 1
	var q: PackedInt64Array = _sxq.get(hk, PackedInt64Array())
	q.append_array(PackedInt64Array([int(g[0]), nu, nh, ik]))
	_sxq[hk] = q


func _set_turns(sp: Splitter, side: int, ot: int, it: int) -> void:
	n_taught += 1
	var ch := false
	if ot >= 0 and sp.out_prio < 0 and sp.filter == 0:
		ch = sp.out_turn[side] != ot
		sp.out_turn[side] = ot
		sp.taught[side] = 1
	if it >= 0 and sp.in_prio < 0:
		ch = ch or sp.in_turn[side] != it
		sp.in_turn[side] = it
	if ch:
		n_taught_changed += 1


## (split_state) The input half of splitter sp's side the simulation still has item uid in front of (-1: none).
func _on_input(sp: Splitter, side: int, uid: int) -> int:
	var id: int = _uid_line.get(uid, -1)
	if id < 0 or _lines[id] == null:
		return -1
	var fl: int = (_lines[id] as Line).lanes[0]
	if l_kind[fl] == SPLIT_IN and _unit(l_key[fl]) == sp.unit and l_sp1[fl] == side:
		return l_sp0[fl]
	return -1


func _split_rules() -> bool:
	return split_state or split_quiet


func _clear_split_quiet() -> void:
	_sq.clear()
	_sq_chk.clear()
	out_split_ask = PackedInt64Array()
	if not split_state:
		_sxg.clear()
		_sxq.clear()
		_sxp_in.clear()


func _erase_splitter_side(hk: int) -> void:
	_sq.erase(hk)
	_sq_chk.erase(hk)
	_sxg.erase(hk)
	_sxq.erase(hk)
	_sx.erase(hk)
	_sxp.erase(hk)
	_sxp_in.erase(hk)


func _lane_uids(i: int) -> PackedInt64Array:
	var out := PackedInt64Array()
	if i < 0 or l_alive[i] == 0 or l_line[i] < 0:
		return out
	var L: Line = _lines[l_line[i]]
	if L == null:
		return out
	var lo := l_base[i]
	var hi := lo + l_len[i]
	var pos := L.f - L.s * (tick - L.ft) if L.mode == 1 and tick > L.ft else L.f
	for j in L.uid.size():
		if j > 0:
			pos += L.gap[j]
			if L.mode == 2 and tick > L.ft and j == L.ck:
				pos -= L.s * (tick - L.ft)
		if pos >= hi:
			break
		if pos < lo and not (lo == 0 and pos < 0):
			continue
		out.append(L.uid[j])
	return out


func _sq_has_uid(xs: PackedInt64Array, u: int) -> bool:
	return u > 0 and xs.has(u)


func _sq_trigger_bre(sp: Splitter, side: int, now: int) -> void:
	if sp == null:
		return
	var hk := sp.unit * 2 + side
	if not _sq.has(hk):
		return
	var sq: Array = _sq[hk]
	if not bool(sq[0]) or now < int(sq[4]):
		return
	var cand := PackedInt32Array([sp.outs[side], sp.outs[2 + side], sp.ins[side], sp.ins[2 + side]])
	var ask_key := 0
	for li in cand:
		if li >= 0 and l_alive[li] == 1:
			ask_key = l_key[li]
			break
	sq[0] = false
	sq[1] = 0
	sq[3] = -1
	sq[4] = now + 60
	_sq_chk.erase(hk)
	n_sq_mismatch += 1
	if ask_key != 0:
		n_sq_bre += 1
		out_split_ask.append(ask_key)


func _sq_lane_bre(i: int, eval_t: int = -1) -> void:
	if not split_quiet or i < 0 or (l_kind[i] != SPLIT_IN and l_kind[i] != SPLIT_OUT):
		return
	var sp: Splitter = _splitters.get(_unit(l_key[i]))
	if sp == null:
		return
	var side := -1
	for k in 4:
		if sp.outs[k] == i or sp.ins[k] == i:
			side = k % 2
			break
	if side < 0:
		return
	var hk := sp.unit * 2 + side
	if not _sq.has(hk):
		return
	var sq: Array = _sq[hk]
	if not bool(sq[0]):
		return
	var ev := eval_t if eval_t >= 0 else (_read_t if _read_t >= 0 else tick)
	if ev <= int(sq[3]) or tick < int(sq[4]):
		return
	_sq_trigger_bre(sp, side, tick)


func _check_sq_hints(t: int) -> void:
	if not split_quiet or _sq_chk.is_empty():
		return
	var keys: Array = _sq_chk.keys()
	keys.sort()
	for hk_v in keys:
		var hk := int(hk_v)
		if not _sq_chk.has(hk):
			continue
		var unit := hk >> 1
		var side := hk & 1
		var sq: Array = _sq.get(hk, [])
		var sp: Splitter = _splitters.get(unit)
		if sq.is_empty() or not bool(sq[0]) or sp == null:
			_sq_chk.erase(hk)
			continue
		var vec: Array = _sq_chk[hk]
		var triggered := false
		while not vec.is_empty() and int((vec[0] as Array)[0]) <= t:
			var v: Array = vec.pop_front()
			var vt := int(v[0])
			if vt <= int(sq[3]) or t < int(sq[4]):
				continue
			var raw0: PackedInt64Array = v[1]
			var raw1: PackedInt64Array = v[2]
			var g0 := PackedInt64Array()
			for k in range(raw0.size() - 1, -1, -1):
				g0.append(raw0[k])
			var g1 := PackedInt64Array()
			for k in range(raw1.size() - 1, -1, -1):
				g1.append(raw1[k])
			var in0 := int(v[3])
			var in1 := int(v[4])
			var sim_o0 := _lane_uids(sp.outs[side])
			var sim_o1 := _lane_uids(sp.outs[2 + side])
			var sim_i0 := _lane_uids(sp.ins[side])
			var sim_i1 := _lane_uids(sp.ins[2 + side])
			var bad := false
			if vt == t:
				var has_pred := false
				for u in sim_o0:
					if u >= PRED_UID0:
						has_pred = true
						break
				if not has_pred:
					for u in sim_o1:
						if u >= PRED_UID0:
							has_pred = true
							break
				if not has_pred:
					for u in g0:
						if u >= PRED_UID0:
							has_pred = true
							break
				if not has_pred:
					for u in g1:
						if u >= PRED_UID0:
							has_pred = true
							break
				if not has_pred:
					if sim_o0 != g0 or sim_o1 != g1:
						bad = true
				else:
					if sim_o0.size() != g0.size() or sim_o1.size() != g1.size():
						bad = true
					else:
						for k in sim_o0.size():
							if sim_o0[k] < PRED_UID0 and g0[k] < PRED_UID0 and sim_o0[k] != g0[k]:
								bad = true
								break
						if not bad:
							for k in sim_o1.size():
								if sim_o1[k] < PRED_UID0 and g1[k] < PRED_UID0 and sim_o1[k] != g1[k]:
									bad = true
									break
				if not bad and ((in0 > 0 and (_sq_has_uid(sim_o0, in0) or _sq_has_uid(sim_o1, in0)))
						or (in1 > 0 and (_sq_has_uid(sim_o0, in1) or _sq_has_uid(sim_o1, in1)))):
					bad = true
			if not bad:
				for u in g0:
					if _sq_has_uid(sim_i0, u) or _sq_has_uid(sim_i1, u) or _sq_has_uid(sim_o1, u):
						bad = true
						break
			if not bad:
				for u in g1:
					if _sq_has_uid(sim_i0, u) or _sq_has_uid(sim_i1, u) or _sq_has_uid(sim_o0, u):
						bad = true
						break
			if bad:
				_sq_trigger_bre(sp, side, t)
				triggered = true
				break
			n_sq_verified_ok += 1
		if not triggered and vec.is_empty():
			_sq_chk.erase(hk)


## (split_hints) What the hints queued for a splitter side at tick `t` or later say of item `uid`: 2 a hint has it
## at an input's front (the game hadn't let it cross by then), 0 or 1 a hint has it as that output half's last
## item (it crossed there), -1 nothing. An input outweighs an output: the game had it there later or at once.
## (split_wake_held) The last tick (t or later) a queued hint has item uid at its input's front (t - 1: none).
static func _hint_end(a: PackedInt64Array, t: int, uid: int) -> int:
	var e := t - 1
	for j in range(0, a.size(), SX_STRIDE):
		if a[j] >= t and a[j] > e and (a[j + 3] == uid or a[j + 4] == uid):
			e = a[j]
	return e


static func _hint_for(a: PackedInt64Array, t: int, uid: int) -> int:
	var out := -1
	for j in range(0, a.size(), SX_STRIDE):
		if a[j] < t:
			continue
		if a[j + 3] == uid or a[j + 4] == uid:
			return 2
		if out < 0:
			if a[j + 1] == uid:
				out = 0
			elif a[j + 2] == uid:
				out = 1
	return out


## (split_hints) A crossing hint (`bs.sx`): at `at_tick` splitter `unit`'s side `side` had items `out0`, `out1`
## last into its output halves 0 and 1 and `in0`, `in1` at its input halves' fronts (0: no item). Hints before the
## simulation's tick are dropped as this one is queued, and every few seconds for sides no longer hinted.
func add_split_hint(unit: int, side: int, at_tick: int, out0: int, out1: int, in0: int, in1: int) -> void:
	if not split_hints:
		return
	var hk := unit * 2 + side
	if _split_rules():
		var g: Array = _sxg.get(hk, [])
		if g.is_empty():
			g = [at_tick, PackedInt64Array(), PackedInt64Array(), in0, in1, -1, {}, 0, 0, false]
		elif at_tick > int(g[0]):
			if not bool(g[9]):
				_lone(hk, g)
			var po := {}
			for h in 2:
				for u in (g[1 + h] as PackedInt64Array):
					po[u] = true
			g = [at_tick, PackedInt64Array(), PackedInt64Array(), in0, in1, g[0], po, g[3], g[4], false]
		if at_tick == int(g[0]):
			if out0 != 0:
				var a0: PackedInt64Array = g[1]
				a0.append(out0)
				g[1] = a0
			if out1 != 0:
				var a1: PackedInt64Array = g[2]
				a1.append(out1)
				g[2] = a1
			_sxg[hk] = g
	if split_quiet:
		var outp := 0
		for line in range(1, 9):
			var j: int = _key_idx.get(unit * 8 + line, -1)
			if j >= 0 and l_alive[j] == 1:
				outp = (l_extra[j] / 3) % 3
				break
		var can_settle := outp == 0
		var sq: Array = _sq.get(hk, [false, 0, -1, -1, -1])
		_sq[hk] = sq
		if not bool(sq[0]):
			if at_tick > int(sq[2]):
				sq[2] = at_tick
				sq[1] = int(sq[1]) + 1
				n_sq_hints += 1
			if int(sq[1]) >= 2 and can_settle:
				sq[0] = true
				sq[3] = at_tick
				n_sq_settled_ev += 1
				_sxp.erase(hk)
				_sxp_in.erase(hk)
				var sp: Splitter = _splitters.get(unit)
				if sp != null:
					for h in 2:
						var li := sp.ins[h * 2 + side]
						if li >= 0 and _in_holds.erase(li) and tick >= 0 and l_line[li] >= 0:
							var L: Line = _lines[l_line[li]]
							if L != null:
								_wake(L)
		elif at_tick > int(sq[3]):
			if at_tick > tick:
				var chk: Array = _sq_chk.get(hk, [])
				_sq_chk[hk] = chk
				var found: Array = []
				for vit in chk:
					var ve: Array = vit
					if int(ve[0]) == at_tick:
						found = ve
						break
				if found.is_empty():
					var vo0 := PackedInt64Array()
					if out0 != 0:
						vo0.append(out0)
					var vo1 := PackedInt64Array()
					if out1 != 0:
						vo1.append(out1)
					var nv := [at_tick, vo0, vo1, in0, in1]
					var ins := 0
					while ins < chk.size() and int((chk[ins] as Array)[0]) < at_tick:
						ins += 1
					chk.insert(ins, nv)
				else:
					if out0 != 0:
						var fa0: PackedInt64Array = found[1]
						fa0.append(out0)
						found[1] = fa0
					if out1 != 0:
						var fa1: PackedInt64Array = found[2]
						fa1.append(out1)
						found[2] = fa1
					if in0 != 0:
						found[3] = in0
					if in1 != 0:
						found[4] = in1
			elif tick >= int(sq[4]):
				var sp: Splitter = _splitters.get(unit)
				if sp != null:
					var sim_o0 := _lane_uids(sp.outs[side])
					var sim_o1 := _lane_uids(sp.outs[2 + side])
					var sim_i0 := _lane_uids(sp.ins[side])
					var sim_i1 := _lane_uids(sp.ins[2 + side])
					var bad := false
					if out0 > 0 and (_sq_has_uid(sim_i0, out0) or _sq_has_uid(sim_i1, out0) or _sq_has_uid(sim_o1, out0)):
						bad = true
					if not bad and out1 > 0 and (_sq_has_uid(sim_i0, out1) or _sq_has_uid(sim_i1, out1) or _sq_has_uid(sim_o0, out1)):
						bad = true
					if not bad and at_tick == tick:
						if ((in0 > 0 and (_sq_has_uid(sim_o0, in0) or _sq_has_uid(sim_o1, in0)))
								or (in1 > 0 and (_sq_has_uid(sim_o0, in1) or _sq_has_uid(sim_o1, in1)))):
							bad = true
					if bad:
						_sq_trigger_bre(sp, side, tick)
					elif at_tick > int(sq[2]):
						sq[2] = at_tick
						n_sq_verified_ok += 1
	var a := PackedInt64Array()
	if _sx.has(hk):
		a = _sx[hk]
		var j := 0
		while j < a.size() and a[j] < tick:
			j += SX_STRIDE
		if j > 0:
			a = a.slice(j)
	a.append(at_tick)
	a.append(out0)
	a.append(out1)
	a.append(in0)
	a.append(in1)
	_sx[hk] = a
	if tick - _sx_sweep >= SX_SWEEP:
		_sx_sweep = tick
		for k2: int in _sx.keys():
			var b: PackedInt64Array = _sx[k2]
			if b.size() == 0 or b[b.size() - SX_STRIDE] < tick:
				_sx.erase(k2)


const SX_SWEEP := 600


## (split_packed) Whether a packed row of side hk holds item uid at tick t: [the tick it is held to (SXP_OPEN: an open
## front, till a later row; -1 not held), 1 if the side goes by fresh rows else 0].
func _packed_for(hk: int, t: int, uid: int) -> PackedInt64Array:
	if not _sxp.has(hk):
		return PackedInt64Array([-1, 0])
	var a: PackedInt64Array = _sxp[hk]
	if a.size() < 3 or t - a[0] > SXP_TTL:
		return PackedInt64Array([-1, 0])
	var managed := 1 if a[1] != 0 or a[2] != 0 or a.size() > 3 else 0
	if uid != 0 and (a[1] == uid or a[2] == uid):
		return PackedInt64Array([SXP_OPEN, managed])
	for j in range(3, a.size() - 1, 2):
		if a[j] == uid and t <= a[j + 1]:
			return PackedInt64Array([a[j + 1], managed])
	return PackedInt64Array([-1, managed])


## (split_packed) A packed row (`bs.sx` with out0 -1): at `at_tick` side `side`'s inputs had `in0`, `in1` at their fronts
## (0: none); a front it names in place of another lets the old one go from `since` + 1, its input tried again then.
func add_split_packed(unit: int, side: int, at_tick: int, since: int, in0: int, in1: int) -> void:
	if not split_packed:
		return
	n_packed_rows += 1
	var hk := unit * 2 + side
	if split_quiet and _sq.has(hk):
		var sq: Array = _sq[hk]
		if bool(sq[0]) and at_tick >= int(sq[3]):
			return
	var a := PackedInt64Array([at_tick, 0, 0])
	if _sxp.has(hk):
		a = _sxp[hk]
	if at_tick < a[0]:
		return  # (an older row come late: its fronts are past)
	var keep := PackedInt64Array([at_tick, a[1], a[2]])
	for j in range(3, a.size() - 1, 2):
		if a[j + 1] >= tick:
			keep.append(a[j])
			keep.append(a[j + 1])
	a = keep
	var sp: Splitter = _splitters.get(unit)
	var fr := [in0, in1]
	if _split_rules():
		# (One front replaced, the other as it was: that input crossed last. _teach)
		var c0 := in0 >= 0 and in0 != a[1] and a[1] != 0
		var c1 := in1 >= 0 and in1 != a[2] and a[2] != 0
		if c0 != c1:
			_sxp_in[hk] = [at_tick, a[1] if c0 else a[2], 0 if c0 else 1]
		else:
			_sxp_in.erase(hk)
	for h in 2:
		var nu: int = fr[h]
		var ou: int = a[1 + h]
		if nu < 0 or nu == ou:
			continue
		if ou != 0:
			a.append(ou)
			a.append(since)
		a[1 + h] = nu
		if sp != null:
			var l0: int = sp.ins[h * 2 + side]
			if l0 >= 0 and l_line[l0] >= 0:
				var L: Line = _lines[l_line[l0]]
				var at := maxi(since + 1, tick + 1)
				_sp_retry[l0] = at
				if L != null and (L.due < 0 or L.due > at):
					_set_due(L, at)
	if a[1] == 0 and a[2] == 0 and a.size() <= 3:
		_sxp.erase(hk)
	else:
		_sxp[hk] = a
	if tick - _sxp_sweep >= SX_SWEEP:
		_sxp_sweep = tick
		for k2: int in _sxp.keys():
			var b: PackedInt64Array = _sxp[k2]
			if b.size() == 0 or tick - b[0] > SXP_TTL:
				_sxp.erase(k2)


## With an output priority, may an item the priority output has no room for go into the other one
## this tick? Only when nothing follows it on its input's line; or the item behind it stood 64
## behind it all last tick; or, the priority output's back being further off than 64, the item behind
## comes within 64 of it this tick (it then goes just far enough). (sim.py's fallback_ok.)
func _fallback_ok(A: Line, k: int, l0: int, prio: int, hp: PackedInt32Array, hn: PackedInt32Array,
		h: int, t: int) -> bool:
	if h > 1 and k != 1:
		if hp[1] - hp[k] <= GAP:
			return true
		var X: Line = _lines[l_line[prio]]
		_materialize(X, t)
		if not X.uid.is_empty() and X.f + X.span - l_base[prio] + GAP > l_len[prio] and hn[1] - GAP < 0:
			_sp_newpos = hn[1] - GAP
			return true
		return false
	var x := l0
	for _i in 64:
		var f: PackedInt32Array = l_feeders[x]
		if f.size() != 1:
			break
		x = f[0]
		if _lane_has_items(x, t):
			return false
	return true


func _lane_has_items(x: int, t: int) -> bool:
	var id := l_line[x]
	if id < 0 or _lines[id] == null:
		return false
	var L: Line = _lines[id]
	if L.uid.is_empty():
		return false
	_materialize(L, maxi(L.ft, t - 1) if not _done(L, t) else t)
	var lo := l_base[x]
	var hi := lo + l_len[x]
	var q := L.f
	for j in L.uid.size():
		if j > 0:
			q += L.gap[j]
		if q >= hi:
			return false
		if q >= lo or lo == 0:
			return true
	return false


## Inserts an item at line position `pos` (sorted; after items at the same place with a lower uid).
## Returns its index. The line must be materialized at the current tick.
func _insert(X: Line, pos: int, uid: int, item: int, stack: int, rv: int) -> int:
	var n := X.uid.size()
	X.sg = true
	_uid_line[uid] = X.id
	if n == 0:
		X.uid.append(uid)
		X.itm.append(item)
		X.stk.append(stack)
		X.gap.append(0)
		X.f = pos
		X.span = 0
		X.lp = 1
		X.rs = PackedInt32Array([0])
		X.rv = PackedInt32Array([rv])
		_number(X, 0)
		return 0
	var back := X.f + X.span
	if pos > back or pos == back and uid > X.uid[n - 1]:
		X.uid.append(uid)
		X.itm.append(item)
		X.stk.append(stack)
		X.gap.append(pos - back)
		X.span += pos - back
		_rec_append(X, rv)
		if pos - back > GAP and n < X.lp:
			X.lp = n
		_number(X, n)
		return n
	# In the middle (or in front): find its place.
	var q := X.f
	var j := 0
	while j < n:
		if j > 0:
			q += X.gap[j]
		if q > pos or q == pos and X.uid[j] > uid:
			break
		j += 1
	# j: the first item behind it; q its position.
	if j == 0:
		X.uid.insert(0, uid)
		X.itm.insert(0, item)
		X.stk.insert(0, stack)
		X.gap.insert(1, q - pos)
		X.gap[0] = 0
		X.f = pos
		X.span += q - pos
	else:
		var prev := q - X.gap[j]
		X.uid.insert(j, uid)
		X.itm.insert(j, item)
		X.stk.insert(j, stack)
		X.gap.insert(j, pos - prev)
		X.gap[j + 1] = q - pos
	_rec_insert(X, j, rv)
	X.lp = 1
	X.lp2_from = 1 << 30
	if X.mode == 2:
		X.mode = 0  # (its shrinking gap moved: the line is stepped next, see the callers)
	_number(X, j)
	return j


func _remove_at(X: Line, j: int) -> void:
	var n := X.uid.size()
	if n == 1:
		X.uid.resize(0)
		X.itm.resize(0)
		X.stk.resize(0)
		X.gap.resize(0)
		X.span = 0
		X.rs = PackedInt32Array()
		X.rv = PackedInt32Array()
		return
	if j == 0:
		X.f += X.gap[1]
		X.span -= X.gap[1]
		X.gap.remove_at(1)
		X.gap[0] = 0
	elif j == n - 1:
		X.span -= X.gap[j]
		X.gap.remove_at(j)
	else:
		X.gap[j + 1] += X.gap[j]
		X.gap.remove_at(j)
	X.uid.remove_at(j)
	X.itm.remove_at(j)
	X.stk.remove_at(j)
	_rec_remove(X, j)
	X.lp = 1
	X.lp2_from = 1 << 30
	if X.mode == 2 and X.ck >= j:
		X.mode = 0


## A line changed outside its step (an item put on or taken off): step it next tick, tell those behind.
func _touched(L: Line, _t: int) -> void:
	L.sg = true
	L.mode = 0
	L.ft = tick
	_wake(L)
	_wake_waiting(L)
	_promise(L, tick)


func _touched_promise(X: Line, t: int) -> void:
	_promise(X, t)


# ---------------------------------------------------------------- scheduling and promises

## After a step: how the line goes on (flowing, its front standing, asleep, or stepped next tick)
## and the tick it must be stepped at.
func _schedule(A: Line, t: int) -> void:
	var n := A.uid.size()
	var s := A.s
	var F := A.f
	A.ft = t
	var l0: int = A.lanes[0]
	var len0 := l_len[l0]
	var nx := l_next[l0]
	var sidesplit := _is_sidesplit(l0)
	if s <= 0:
		# (A belt of no speed (tests): nothing on it ever moves.)
		_enter_mode(A, t, 0, 0)
		A.due = -1
		_promise(A, t)
		return
	var K := NEVER
	if F < 0:
		K = 0
	else:
		K = F / s
	if nx < 0 and edge_mode == EDGE_ORACLE and not sidesplit:
		K = mini(K, (F - len0) / s + 1 if F >= len0 else 0)
	elif sidesplit and F < len0 and (not A.holds.is_empty() or _min_gap(A) < GAP):
		# (Its last lane's gaps under 64 are put back to 64 every tick: stepped every tick then.
		# Otherwise its front flows on to its end like any line's.)
		K = 0
	elif sidesplit:
		K = mini(K, (F - len0) / s + 1 if F >= len0 else NEVER)
		if K == 0 and not sidesplit:
			prof[7] += 1
	if not gap_walk and not _drop_held.is_empty() and _drop_hold_on(A, t):
		K = 0  # (drop_hold: a held item under GAP: stepped every tick, as the hold rule moves it)
	# (gap_walk) A gap under GAP opens a step a tick (or its item goes back): stepped every tick while there is one.
	var walk_busy := gap_walk and A.sg and _short_gap(A, n)
	if walk_busy:
		K = 0
	if A.arr_tick == t and A.arr > 0:
		K = 0
	# The item in front (its promise: where it is now, how fast its back goes on).
	var has := false
	var D0 := 0
	var v := 0
	var ahead_ok := true
	if not (F < len0 and (sidesplit or nx < 0)):
		var x := nx
		var off := 0
		while x >= 0 and off <= WALK:
			if l_off[x] == 1:
				break
			var X: Line = _lines[l_line[x]]
			if not X.uid.is_empty():
				if not _done(X, t):
					ahead_ok = false
					break
				var e := l_base[x] + l_len[x]
				# (Its promise, not where it is: what it wakes us on.)
				var a := X.pr_pos - X.pr_v * (t - X.pr_t) - e - off
				has = true
				D0 = F - a
				v = X.pr_v
				break
			off += l_base[x] + l_len[x]
			x = l_next[X.lanes[0]]
	if not ahead_ok:
		K = 0
		prof[6] += 1
	elif has:
		var Ka := NEVER
		if D0 >= GAP:
			if D0 + v < GAP + s:
				Ka = 0
			elif v >= s:
				Ka = NEVER
			else:
				Ka = (D0 + v - GAP - s) / (s - v) + 1
		else:
			Ka = NEVER if v >= s else 0
		K = mini(K, Ka)
		if gap_walk and D0 < GAP:
			walk_busy = true  # (its front under GAP behind the item in front: it stands or goes back till GAP)
			K = 0
	var sxp_u := -1
	var sxp_active := false
	if (split_pack_fix or walk_fix) and l_kind[l0] == SPLIT_IN and split_packed and not _sxp.is_empty() and n > 0:
		var pf_s := _packed_for(_unit(l_key[l0]) * 2 + l_sp1[l0], t, A.uid[0])
		sxp_u = pf_s[0]
		sxp_active = sxp_u >= 0
	var can_split_sleep := not walk_busy or (walk_fix and sxp_active)
	# A lane leading out (set_wall): stepped every tick until its front stands at a wall no later one moves.
	var wall_lane := nx < 0 and not sidesplit and _walled(l_key[l0])
	var wall_blocked := false
	if wall_lane:
		K = 0
		var w: Variant = _wall_at(l_key[l0], t + 1)
		wall_blocked = n > 0 and _wall_settled(l_key[l0], t) and (w == null or int(w[1]) == A.uid[0] and F == int(w[2]))
	if K >= 1:
		_enter_mode(A, t, 1, 0)
		_set_due(A, t + K + 1 if K < NEVER else -1)
	else:
		var blocked := false
		if has and v == 0 and D0 <= GAP:
			blocked = true
		elif wall_lane:
			blocked = wall_blocked
		elif F == 0 and nx < 0 and not sidesplit and edge_mode == EDGE_STOP:
			blocked = true
		if walk_busy:
			blocked = false
		if blocked and not sidesplit and not (nx < 0 and edge_mode == EDGE_ORACLE and F < len0) \
				and not (A.arr_tick == t and A.arr > 0):
			var k := _next_loose(A, 1, n)
			if k >= n:
				_enter_mode(A, t, 0, 0)
				A.due = -1
			else:
				var K2 := (A.gap[k] - GAP) / s
				if K2 >= 1:
					_enter_mode(A, t, 2, k)
					_set_due(A, t + K2 + 1)
				else:
					why_tick[8] += 1
					A.mode = 0
					_set_due(A, t + 1)
		elif split_pack_fix and can_split_sleep and _still and F <= 0 and sxp_active:
			_enter_mode(A, t, 0, 0)
			_set_due(A, t + SXP_RETRY if sxp_u >= SXP_OPEN else sxp_u + 1)
		elif can_split_sleep and sidesplit and _still and F < len0 and (l_side[l0] >= 0 and _asleep(l_side[l0]) \
				or l_kind[l0] == SPLIT_IN and _split_outs_asleep(l0)):
			# Waiting for room where nothing moves: asleep until the other line moves, its items' records
			# standing (one still saying it moves would be drawn moving on while it waits).
			_enter_mode(A, t, 0, 0)
			var wake_at := -1
			if splitter_fix and l_kind[l0] == SPLIT_IN and _in_holds.has(l0):
				wake_at = maxi(t + 1, int(_in_holds[l0]) + HOLD_TTL)
			if split_wake_held and l_kind[l0] == SPLIT_IN and _sp_retry.has(l0):
				# (Held by a hint or a timed wait: tried again when it ends, not when a read comes.)
				var r := int(_sp_retry[l0])
				if r > t:
					wake_at = r if wake_at < 0 else mini(wake_at, r)
				else:
					_sp_retry.erase(l0)
			if wake_at >= 0:
				_set_due(A, wake_at)
			else:
				A.due = -1
		else:
			prof[5] += 1
			# (Why it is stepped next tick: probes.)
			var why := 6
			if A.arr_tick == t and A.arr > 0:
				why = 4
			elif sidesplit:
				why = 1
			elif F < s:
				why = 5
			elif has and v > 0:
				why = 3
			elif has:
				why = 7
			why_tick[why] += 1
			A.mode = 0
			_set_due(A, t + 1)
	_promise(A, t)


## The line goes on lazily from tick t: mode 1 (all move s), 2 (front standing, items from ck on
## moving s), 0 with no due (all stand). Items whose record says otherwise get a new one at t.
func _enter_mode(A: Line, t: int, mode: int, ck: int) -> void:
	A.mode = mode
	A.ck = ck
	A.ft = t
	if mode == 1:
		_emit_pattern(A, t, A.s)
	elif mode == 2:
		_emit_pattern2(A, t, ck)
	else:
		_emit_pattern(A, t, 0)


## Its back as a promise to the lines behind; wakes them when the new one is worse for them (its
## back further behind than promised, or slower), and those waiting behind it when it moved at all.
func _promise(A: Line, t: int) -> void:
	var has := not A.uid.is_empty()
	var pos := 0
	var v := 0
	if has:
		pos = _back_at(A, t)
		if A.mode != 0:
			v = A.s
		elif A.due == t + 1 and A.bp_tick == t:
			# Stepped every tick: its back goes on as it went this tick until its next step says
			# otherwise (and wakes the lines behind if it is worse).
			v = maxi(0, A.bp - pos)
	var worse := false
	var changed := false
	if has != A.pr_has:
		changed = true
		worse = has
	elif has:
		var pred := A.pr_pos - A.pr_v * (t - A.pr_t)
		if pos > pred or v < A.pr_v:
			worse = true
		if pos != pred or v != A.pr_v:
			changed = true
	A.pr_has = has
	A.pr_pos = pos
	A.pr_t = t
	A.pr_v = v
	if changed:
		_wake_readers(A, worse)


## The lines behind this one: feeding its back lane, side-loading onto it, a splitter's inputs.
func _wake_readers(A: Line, worse: bool, depth: int = 0) -> void:
	var back: int = A.lanes[A.lanes.size() - 1]
	for f in l_feeders[back]:
		_wake_one(l_line[f], worse, depth)
	for f in l_sideins[back]:
		_wake_one(l_line[f], worse, depth)
	if l_kind[back] == SPLIT_OUT:
		for j in _split_inputs_of(back):
			_wake_one(l_line[j], worse, depth)


func _wake_one(id: int, worse: bool, depth: int) -> void:
	if id < 0:
		return
	var R: Line = _lines[id]
	if R == null:
		return
	if R.uid.is_empty():
		if depth < 12:
			_wake_readers(R, worse, depth + 1)
		return
	if not worse and R.mode == 1:
		return
	_wake(R)


# ---------------------------------------------------------------- records (output)

func _gone(uid: int, why := 0) -> void:
	_forget_seen(uid)
	_num.erase(uid)
	if verify_hand and not _hsw_prov.is_empty():
		_hsw_prov.erase(uid)
	if emit_changes:
		out_gone.append(uid)
		out_gone_tick.append(_cur_t if _in_step else tick)
		out_gone_at.append(out_uid.size())
		out_gone_why.append(why)


func _emit_one(uid: int, item: int, stack: int, lane: int, pos: int, t: int, v: int, line_pos: int) -> void:
	if not emit_changes:
		return
	out_uid.append(uid)
	out_item.append(item)
	out_stack.append(stack)
	out_key.append(l_key[lane])
	out_pos.append(pos)
	out_tick.append(t)
	out_speed.append(v)
	out_reach.append(line_pos if v > 0 else 0)
	out_run.append(pos + (l_run[lane] if l_kind[lane] == STRAIGHT and l_run[lane] >= 0 else 0) if v > 0 else 0)
	out_num.append(int(_num.get(uid, -1)))


## (turn_id) Item j of line L numbered if it has no number yet: one behind the item ahead of it, else one ahead of
## the item behind, else the next number not given yet.
func _number(L: Line, j: int) -> void:
	var u := L.uid[j]
	if _num.has(u):
		return
	var n := _num_next
	if j > 0 and _num.has(L.uid[j - 1]):
		n = int(_num[L.uid[j - 1]]) + 1
	elif j + 1 < L.uid.size() and _num.has(L.uid[j + 1]):
		n = int(_num[L.uid[j + 1]]) - 1
	_set_num(u, n)


## (turn_id) A line's items without a number numbered from the numbered ones beside them: on behind one ahead, then
## back ahead of one behind, then (none numbered) from the next number not given yet.
func _number_all(L: Line) -> void:
	var n := L.uid.size()
	for k in range(1, n):
		if not _num.has(L.uid[k]) and _num.has(L.uid[k - 1]):
			_set_num(L.uid[k], int(_num[L.uid[k - 1]]) + 1)
	for k in range(n - 2, -1, -1):
		if not _num.has(L.uid[k]) and _num.has(L.uid[k + 1]):
			_set_num(L.uid[k], int(_num[L.uid[k + 1]]) - 1)
	for k in n:
		_number(L, k)


## (Kept below NUMS, never negative, -1 meaning none: a turn counts only a number's low 20 bits, belt_lattice.gd IDS.)
func _set_num(u: int, n: int) -> void:
	_num[u] = posmod(n, NUMS)
	_num_next = maxi(_num_next, posmod(n, NUMS) + 1)


## The lane of a line position.
func _lane_at(L: Line, pos: int) -> int:
	if L.lanes.size() == 1 or pos < 0:
		return 0
	var k := L.base.bsearch(pos, false) - 1
	return clampi(k, 0, L.lanes.size() - 1)


func _rec_append(X: Line, v: int) -> void:
	var n := X.uid.size() - 1  # its index (already appended)
	var r := X.rv.size()
	if r > 0 and X.rv[r - 1] == v:
		return
	X.rs.append(n)
	X.rv.append(v)


## The run index holding item j.
func _rec_index(X: Line, j: int) -> int:
	var k := X.rs.bsearch(j, false) - 1
	return maxi(k, 0)


func _rec_insert(X: Line, j: int, v: int) -> void:
	# Items from j on shift by one; item j gets its own run. (X.uid holds it already.)
	var old_n := X.uid.size() - 1
	var nrs := PackedInt32Array()
	var nrv := PackedInt32Array()
	var placed := false
	for k in X.rs.size():
		var st: int = X.rs[k]
		var en: int = X.rs[k + 1] if k + 1 < X.rs.size() else old_n
		var vv: int = X.rv[k]
		if en <= j:
			nrs.append(st)
			nrv.append(vv)
		elif st >= j:
			if not placed:
				nrs.append(j)
				nrv.append(v)
				placed = true
			nrs.append(st + 1)
			nrv.append(vv)
		else:
			nrs.append(st)
			nrv.append(vv)
			nrs.append(j)
			nrv.append(v)
			nrs.append(j + 1)
			nrv.append(vv)
			placed = true
	if not placed:
		nrs.append(j)
		nrv.append(v)
	X.rs = nrs
	X.rv = nrv
	_rec_norm(X)


func _rec_remove(X: Line, j: int) -> void:
	var nrs := PackedInt32Array()
	var nrv := PackedInt32Array()
	var n := X.uid.size()  # after the removal
	for k in X.rs.size():
		var st: int = X.rs[k]
		var en: int = X.rs[k + 1] if k + 1 < X.rs.size() else n + 1
		var ns := st if st <= j else st - 1
		var ne := en if en <= j else en - 1
		if ne > ns:
			nrs.append(ns)
			nrv.append(X.rv[k])
	X.rs = nrs
	X.rv = nrv
	_rec_norm(X)


func _rec_set_one(X: Line, j: int, v: int) -> void:
	var r := _rec_index(X, j)
	if X.rv[r] == v:
		return
	var st: int = X.rs[r]
	var en: int = X.rs[r + 1] if r + 1 < X.rs.size() else X.uid.size()
	var nrs := X.rs.slice(0, r)
	var nrv := X.rv.slice(0, r)
	if st < j:
		nrs.append(st)
		nrv.append(X.rv[r])
	nrs.append(j)
	nrv.append(v)
	if j + 1 < en:
		nrs.append(j + 1)
		nrv.append(X.rv[r])
	nrs.append_array(X.rs.slice(r + 1))
	nrv.append_array(X.rv.slice(r + 1))
	X.rs = nrs
	X.rv = nrv
	_rec_norm(X)


func _rec_norm(X: Line) -> void:
	var n := X.uid.size()
	var nrs := PackedInt32Array()
	var nrv := PackedInt32Array()
	for k in X.rs.size():
		var st: int = X.rs[k]
		if st >= n:
			break
		if not nrs.is_empty() and nrv[nrv.size() - 1] == X.rv[k]:
			continue
		if not nrs.is_empty() and nrs[nrs.size() - 1] == st:
			nrv[nrv.size() - 1] = X.rv[k]
			continue
		nrs.append(st)
		nrv.append(X.rv[k])
	if nrs.is_empty() and n > 0:
		nrs.append(0)
		nrv.append(-1)
	elif not nrs.is_empty():
		nrs[0] = 0
	X.rs = nrs
	X.rv = nrv


## Emits the head items whose move this tick isn't their record's (as their position before the
## tick, at t - 1, and this move): before the head is rewritten. The move is where it went (hn), not
## the step it was given (hm): a side-load or splitter input's items that found no room wait at 0 and
## those behind a gap back, less than their step. Items that left the line too (it gets them as far
## as its exit; where they went says the rest): one a read put here last tick, its record not made
## yet, was drawn where it was before the read.
func _emit_head(A: Line, t: int, h: int, hp: PackedInt32Array, hm: PackedInt32Array,
		hn: PackedInt32Array, keep: PackedByteArray) -> void:
	for k in h:
		if not head_move:
			# (As before: the step it was given, items that left not emitted.)
			if keep[k] == 0:
				continue
			if hm[k] < 0:
				_emit_left(A, k, t, hp, hn)  # (gap_walk: pushed back; standing where it went)
				continue
			var r := _rec_index(A, k)
			if A.rv[r] != hm[k]:
				var li := _lane_at(A, hp[k])
				_emit_one(A.uid[k], A.itm[k], A.stk[k], A.lanes[li], hp[k] - A.base[li], t - 1, hm[k], hp[k])
				_rec_set_one(A, k, hm[k])
			continue
		_emit_left(A, k, t, hp, hn)


## (_emit_head) Item k of the head, its move this tick if that isn't its record's. One leaving the
## line into the next or off its end is emitted before it goes (what the next line or the drawing
## makes of it comes after).
func _emit_left(A: Line, k: int, t: int, hp: PackedInt32Array, hn: PackedInt32Array) -> void:
	var m := hp[k] - hn[k]
	var r := _rec_index(A, k)
	if m < 0:
		# Pushed back (a gap behind an item waiting at a splitter or side-load): standing where it went.
		var lb := _lane_at(A, hn[k])
		_emit_one(A.uid[k], A.itm[k], A.stk[k], A.lanes[lb], hn[k] - A.base[lb], t, 0, hn[k])
		_rec_set_one(A, k, 0)
		return
	if A.rv[r] != m:
		var li := _lane_at(A, hp[k])
		var lane: int = A.lanes[li]
		_emit_one(A.uid[k], A.itm[k], A.stk[k], lane, hp[k] - A.base[li], t - 1, m, hp[k])
		_rec_set_one(A, k, m)


## Emits tail items whose move this tick (the runs in _seg_i/_seg_v, in pre-removal indices from
## the head's end) isn't their record's. `shift`: head items removed.
func _emit_tail(A: Line, t: int, hk: int) -> void:
	if _seg_i.is_empty():
		return
	var n := A.uid.size()
	var removed_shift := 0
	# _seg_i holds old indices; the head (old 0..h-1) became 0..hk-1, so old index i >= h maps to
	# i - (h - hk). _seg_i[0] is h.
	var h_old: int = _seg_i[0]
	removed_shift = h_old - hk
	var pos := -1
	var pos_i := -1
	for si in _seg_i.size():
		var a: int = _seg_i[si] - removed_shift
		var b: int = (_seg_i[si + 1] - removed_shift) if si + 1 < _seg_i.size() else n
		if A.arr_tick == t:
			b = mini(b, n - A.arr)
		var v: int = _seg_v[si]
		if a >= b:
			continue
		# Find the record runs over [a, b) that differ.
		var r := _rec_index(A, a)
		var j := a
		var differs := false
		while j < b:
			var en: int = A.rs[r + 1] if r + 1 < A.rs.size() else n
			var e2 := mini(en, b)
			if A.rv[r] != v:
				differs = true
				# Emit items j .. e2 - 1.
				if pos_i < 0 or pos_i > j:
					pos = A.f
					pos_i = 0
				while pos_i < j:
					pos_i += 1
					pos += A.gap[pos_i]
				var q := pos
				var qi := pos_i
				while qi < e2:
					var old := q + v
					var li := _lane_at(A, old)
					var lane: int = A.lanes[li]
					_emit_one(A.uid[qi], A.itm[qi], A.stk[qi], lane, old - A.base[li], t - 1, v, old)
					qi += 1
					if qi < n:
						q += A.gap[qi]
			j = e2
			r += 1
		if differs:
			_rec_set_range(A, a, b, v)


func _rec_set_range(X: Line, a: int, b: int, v: int) -> void:
	if a >= b:
		return
	var n := X.uid.size()
	var nrs := PackedInt32Array()
	var nrv := PackedInt32Array()
	var placed := false
	for k in X.rs.size():
		var st: int = X.rs[k]
		var en: int = X.rs[k + 1] if k + 1 < X.rs.size() else n
		if en <= a or st >= b:
			if st >= b and not placed:
				nrs.append(a)
				nrv.append(v)
				placed = true
			nrs.append(st)
			nrv.append(X.rv[k])
			continue
		if st < a:
			nrs.append(st)
			nrv.append(X.rv[k])
		if not placed:
			nrs.append(a)
			nrv.append(v)
			placed = true
		if en > b:
			nrs.append(b)
			nrv.append(X.rv[k])
	if not placed:
		nrs.append(a)
		nrv.append(v)
	X.rs = nrs
	X.rv = nrv
	_rec_norm(X)


## Entering a lazy mode at t: items whose record isn't `v` get one (their place at t).
func _emit_pattern(A: Line, t: int, v: int) -> void:
	_emit_range_if(A, t, 0, A.uid.size(), v)


func _emit_pattern2(A: Line, t: int, ck: int) -> void:
	_emit_range_if(A, t, 0, ck, 0)
	_emit_range_if(A, t, ck, A.uid.size(), A.s)


func _emit_range_if(A: Line, t: int, a: int, b: int, v: int) -> void:
	if a >= b or A.rv.size() == 1 and A.rv[0] == v:
		return
	var n := A.uid.size()
	var r := _rec_index(A, a)
	var j := a
	var pos := A.f
	var pi := 0
	var any := false
	while j < b:
		var en: int = A.rs[r + 1] if r + 1 < A.rs.size() else n
		var e2 := mini(en, b)
		if A.rv[r] != v:
			any = true
			while pi < j:
				pi += 1
				pos += A.gap[pi]
			var q := pos
			var qi := pi
			while qi < e2:
				var li := _lane_at(A, q)
				_emit_one(A.uid[qi], A.itm[qi], A.stk[qi], A.lanes[li], q - A.base[li], t, v, q)
				qi += 1
				if qi < n:
					q += A.gap[qi]
		j = e2
		r += 1
	if any:
		_rec_set_range(A, a, b, v)


## How the lanes are joined (debugging): lanes with a next, side-loading, splitter inputs, leading nowhere.
func debug_links() -> Dictionary:
	_relink()
	var d := {"next": 0, "side": 0, "split": 0, "none": 0}
	for i in l_key.size():
		if l_alive[i] == 0:
			continue
		if l_next[i] >= 0:
			d["next"] += 1
		elif l_side[i] >= 0:
			d["side"] += 1
		elif l_kind[i] == SPLIT_IN:
			d["split"] += 1
		else:
			d["none"] += 1
	return d


## The lanes at side-loads and in front of splitters (tests/belt_sim_replay.gd --late-reads): "side" the keys of the
## lanes that side-load and of those side-loaded onto, "split" of splitters' input lanes and the lanes leading into them.
func debug_read_sets() -> Dictionary:
	_relink()
	var side := PackedInt64Array()
	var split := PackedInt64Array()
	var split_in := PackedInt64Array()
	var split_lead := PackedInt64Array()
	for i in l_key.size():
		if l_alive[i] == 0:
			continue
		if l_side[i] >= 0 or not (l_sideins[i] as PackedInt32Array).is_empty():
			side.append(l_key[i])
		if l_kind[i] == SPLIT_IN:
			split.append(l_key[i])
			split_in.append(l_key[i])
		elif l_next[i] >= 0 and l_kind[l_next[i]] == SPLIT_IN:
			split.append(l_key[i])
			split_lead.append(l_key[i])
	return {"side": side, "split": split, "splitin": split_in, "splitlead": split_lead}


## The line holding an item, for debugging: its lanes, mode, due tick and items.
func debug_item(uid: int) -> Dictionary:
	var id: int = _uid_line.get(uid, -1)
	if id < 0:
		return {}
	var L: Line = _lines[id]
	var keys := PackedInt64Array()
	for x in L.lanes:
		keys.append(l_key[x])
	return {"lanes": keys, "base": L.base, "mode": L.mode, "due": L.due, "ft": L.ft, "f": L.f,
		"span": L.span, "gap": L.gap, "uid": L.uid, "lp": L.lp, "ck": L.ck, "ord": L.ord,
		"pr": [L.pr_has, L.pr_pos, L.pr_t, L.pr_v], "done": L.done_tick}


# ======================================================================== verify before apply (belt-predict P7)
# BeltSimNative's twin (same names). The bridge's lane groups (`lg`) can cut the lines (verify_groups); its groups'
# summaries (`gs`) are claims checked at their tick (queue kind 12): agreement stamps the group's lanes verified at that
# tick, and a per-lane read (sl / pc / sh) of a verified lane at that tick or before that would change nothing drawn is
# skipped; a mismatch (past VERIFY_PENDING ticks after an event) names the group for take_verify_mismatches (the
# client asks for it whole: `gre`), and a whole group read (`gr`, queue kind 13) swaps it on one tick. All off: as before.

const VERIFY_PENDING := 6
const VERIFY_UNTOUCHED := 60
## --belt-verify-groups: a line goes no further than the bridge's group (and its soft cuts).
var verify_groups := false:
	set(v):
		if v == verify_groups:
			return
		verify_groups = v
		for key in _vgrp:
			var i: int = _key_idx.get(key, -1)
			if i >= 0:
				_relines[i] = true
				_dirty_any = true
## --belt-verify-summary: claims compared, agreeing reads skipped.
var verify_summary := false:
	set(v):
		verify_summary = v
		if not v:
			_vtick.clear()
			_vevent.clear()
## --belt-verify-summary-log: the untouched-rewrite count (a scan a read).
var verify_stats_on := false
## --belt-verify-lane: a grouped lane's read that agrees as drawn takes only the ids (no rewrite).
var verify_lane := false
## --belt-verify-exact: stub for GDScript fallback (--belt-sim-native=off); C++ BeltSimNative is canonical.
var verify_exact := false
var exact_gre := false
var exact_gr_served := false
var _vuns := {}  # lane keys of unsettled groups (belt_groups.gd): their reads apply as before
var _vagree := PackedInt64Array()
var _vlane := {}  # (verify_stats_on) lane key -> [rewrites, untouched, agreeing, by count, by kind, by place, place sum]
var _vgrp := {}  # lane key -> [group id, flags]
var _vtick := {}  # lane key -> the tick its group last agreed (or was read whole)
var _vevent := {}  # lane key -> its last put / take / build tick (while verify_summary)
var _vmis := PackedInt64Array()
var _vs := {}
const V_NAMES := ["agree_light", "agree_full", "mismatch", "late", "pending", "unknown", "by_count", "by_hash", "by_pos",
	"skip_read", "skip_old", "skip_check", "skip_hold", "group_applied", "group_lanes", "group_changed", "rw_untouched",
	"rw_all", "read_applied", "remap", "remap_conflict", "verify_exact_ok", "verify_exact_mismatch",
	"verify_exact_partial_fb", "verify_exact_waited", "verify_exact_released", "verify_exact_release_dropped"]


func exact_waiting() -> int:
	return 0


func take_exact_gre() -> PackedInt64Array:
	return PackedInt64Array()


func set_lane_group(key: int, gid: int, flags: int) -> void:
	var had: bool = _vgrp.has(key)
	if gid == 0:
		if not had:
			return
		_vgrp.erase(key)
	else:
		if had and int(_vgrp[key][0]) == gid and int(_vgrp[key][1]) == flags:
			return
		_vgrp[key] = [gid, flags]
	if verify_groups:
		var i: int = _key_idx.get(key, -1)
		if i >= 0:
			_relines[i] = true
			_dirty_any = true


func _vjoin(a: int, b: int) -> bool:
	if not verify_groups or _vgrp.is_empty():
		return true
	var ga: Variant = _vgrp.get(l_key[a])
	var gb: Variant = _vgrp.get(l_key[b])
	if ga == null or gb == null:
		return true
	if int(ga[0]) == int(gb[0]):
		return true
	return (int(ga[1]) & 2) != 0 and (int(gb[1]) & 4) != 0


func _vmark(key: int, t: int) -> void:
	if verify_summary or verify_stats_on:
		_vevent[key] = t


func _vmark_line(line_id: int, t: int) -> void:
	if not (verify_summary or verify_stats_on) or line_id < 0 or line_id >= _lines.size() or _lines[line_id] == null:
		return
	var L: Line = _lines[line_id]
	for lane in L.lanes:
		_vevent[l_key[lane]] = t


func _vcount(name: String, n := 1) -> void:
	_vs[name] = int(_vs.get(name, 0)) + n


## [count, id hash, front pos along the lanes, hash of kinds and stacks, first lane's step], or [] (a lane not known).
func _vsum(keys: PackedInt64Array, light: bool) -> PackedInt64Array:
	var z := keys.size()
	if z == 0:
		return PackedInt64Array()
	_relink()
	var n := 0
	var ih := 0
	var fp := -1
	var h := 0
	var step := 0
	var off := 0
	for j in z:
		var i: int = _key_idx.get(keys[j], -1)
		if i < 0 or l_alive[i] == 0:
			return PackedInt64Array()
		if j == 0:
			step = l_step[i]
		if not light or j == 0 or j + 1 == z:
			if l_line[i] < 0 or _lines[l_line[i]] == null:
				return PackedInt64Array()
			var L: Line = _lines[l_line[i]]
			_materialize(L, tick)
			var lo := l_base[i]
			var hi := lo + l_len[i]
			var pos := L.f
			for q in L.uid.size():
				if q > 0:
					pos += L.gap[q]
				if pos < lo:
					continue
				if pos >= hi:
					break
				var st := mini(4, L.stk[q])
				if n == 0:
					fp = off + pos - lo
				n += 1
				ih = posmod(ih * 31 + L.uid[q] * 4 + st, MOD31)
				h = (h * 31 + L.itm[q] * 8 + st) % MOD31
		off += l_len[i]
	return PackedInt64Array([n, ih, fp, h, step])

const MOD31 := 2147483648


func group_summary(keys: PackedInt64Array, light: bool) -> PackedInt64Array:
	return _vsum(keys, light)


func _lane_draws_same(i: int, items: PackedInt64Array) -> bool:
	return int(_lane_diff(i, items)[0]) == 0


## How lane i differs from read `items` as drawn: [0 the same, 1 the count, 2 a kind or stack, 3 a place by more than a
## tick's travel; the largest place difference, simulation minus game, 1/256].
func _lane_diff(i: int, items: PackedInt64Array) -> PackedInt64Array:
	_relink()
	if l_line[i] < 0 or _lines[l_line[i]] == null:
		return PackedInt64Array([1, 0])
	var L: Line = _lines[l_line[i]]
	_materialize(L, tick)
	var tol := maxi(1, l_step[i])
	var lo := l_base[i]
	var hi := lo + l_len[i]
	var nl := items.size() / 4
	var pos := L.f
	var m := 0
	var why := 0
	var most := 0
	for j in L.uid.size():
		if j > 0:
			pos += L.gap[j]
		if pos < lo:
			continue
		if pos >= hi:
			break
		if m >= nl:
			return PackedInt64Array([1, most])
		if L.itm[j] != items[m * 4 + 1] or mini(4, L.stk[j]) != mini(4, int(items[m * 4 + 3])):
			if why == 0 or why == 3:
				why = 2
		var d := pos - lo - int(items[m * 4 + 2])
		if absi(d) > absi(most):
			most = d
		if absi(d) > tol and why == 0:
			why = 3
		m += 1
	if m != nl:
		return PackedInt64Array([1, most])
	return PackedInt64Array([why, most])


func _lane_check_same(i: int, count: int, front: int, back: int) -> bool:
	_relink()
	if l_line[i] < 0 or _lines[l_line[i]] == null:
		return false
	var L: Line = _lines[l_line[i]]
	_materialize(L, tick)
	var tol := maxi(1, l_step[i])
	var lo := l_base[i]
	var hi := lo + l_len[i]
	var pos := L.f
	var n := 0
	var f := -1
	var b := -1
	for j in L.uid.size():
		if j > 0:
			pos += L.gap[j]
		if pos < lo:
			continue
		if pos >= hi:
			break
		if n == 0:
			f = pos - lo
		b = pos - lo
		n += 1
	if n != count:
		return false
	if n == 0:
		return true
	return absi(f - front) <= tol and absi(b - back) <= tol


## (--belt-verify-lane) A queued per-lane read q ([tick, seq, kind, data]: sl, pc, sh) of a lane the bridge has in a
## group (not an unsettled one), on its own tick: agreeing as drawn (count, kinds and stacks, places within one tick's
## travel; a check: count, front, back), the lane isn't rewritten, only the game's ids taken, stamped and counted.
func _vskip(q: Array, i: int, now: int) -> bool:
	var data: Array = q[3]
	var key := int(data[0])
	if not verify_lane or i < 0 or int(q[0]) != now or not _vgrp.has(key) or _vuns.has(key):
		return false
	match int(q[2]):
		0, 4:
			var items: PackedInt64Array = data[1]
			if int(q[2]) == 4 and items.is_empty():
				return false
			if _lane_draws_same(i, items):
				_vremap(i, items)
				_vtick[key] = int(q[0])
				if verify_stats_on:
					var sv: PackedInt64Array = _vlane.get(key, PackedInt64Array([0, 0, 0, 0, 0, 0, 0]))
					sv[2] += 1
					_vlane[key] = sv
				_vcount("skip_read" if int(q[2]) == 0 else "skip_hold")
				n_skipped_agreeing += 1
				return true
		1:
			if _lane_check_same(i, int(data[1]), int(data[2]), int(data[3])):
				var fu := int(data[4]) if data.size() > 4 else 0
				var bu := int(data[5]) if data.size() > 5 else 0
				var L: Line = _lines[l_line[i]]
				if L != null and (fu != 0 or bu != 0):
					var lo := l_base[i]
					var hi := lo + l_len[i]
					var pos := L.f
					var first := -1
					var last := -1
					for j in L.uid.size():
						if j > 0:
							pos += L.gap[j]
						if pos < lo:
							continue
						if pos >= hi:
							break
						if first < 0:
							first = j
						last = j
					var any := false
					if fu != 0 and first >= 0:
						any = _vrename(L, first, fu) or any
					if bu != 0 and last >= 0 and last != first:
						any = _vrename(L, last, bu) or any
					if any:
						_touched(L, tick)
				_vtick[key] = int(q[0])
				_vcount("skip_check")
				n_skipped_agreeing += 1
				return true
	return false


## One item of line L takes the game's id nu in place (nothing moves); false when nu is on the belts already.
func _vrename(L: Line, j: int, nu: int) -> bool:
	var ou := L.uid[j]
	if ou == nu:
		return false
	if _uid_line.has(nu):
		# (The game's id is on another item: the two swap ids; their numbers stay where they are.)
		var oid: int = _uid_line[nu]
		var O: Line = _lines[oid] if oid >= 0 and oid < _lines.size() else null
		var m := O.uid.find(nu) if O != null else -1
		if m < 0 or not _uid_line.has(ou):
			_vcount("remap_conflict")
			return false
		O.uid[m] = ou
		L.uid[j] = nu
		_uid_line[ou] = O.id
		_uid_line[nu] = L.id
		var ho: bool = O.holds.has(nu)
		var hl: bool = L.holds.has(ou)
		if ho:
			O.holds.erase(nu)
			O.holds[ou] = true
		if hl:
			L.holds.erase(ou)
			L.holds[nu] = true
		_swap_num(ou, nu)
		_rec_set_one(O, m, -1)
		_rec_set_one(L, j, -1)
		if O != L:
			_touched(O, tick)
		_vcount("remap_conflict")
		_vcount("remap")
		return true
	L.uid[j] = nu
	_uid_line.erase(ou)
	_uid_line[nu] = L.id
	if L.holds.has(ou):
		L.holds.erase(ou)
		L.holds[nu] = true
	_swap_num(ou, nu)
	# (belt-all) An id change, not a drop: why 1, so --belt-verify-keep never draws the old id on beside the new.
	_gone(ou, 1)
	_rec_set_one(L, j, -1)
	_vcount("remap")
	return true


func _vremap(i: int, items: PackedInt64Array) -> void:
	if l_line[i] < 0 or _lines[l_line[i]] == null:
		return
	var L: Line = _lines[l_line[i]]
	var lo := l_base[i]
	var hi := lo + l_len[i]
	var nl := items.size() / 4
	var pos := L.f
	var m := 0
	var any := false
	for j in L.uid.size():
		if m >= nl:
			break
		if j > 0:
			pos += L.gap[j]
		if pos < lo:
			continue
		if pos >= hi:
			break
		any = _vrename(L, j, items[m * 4]) or any
		m += 1
	if any:
		_touched(L, tick)


func set_lanes_unsettled(keys: PackedInt64Array, on: bool) -> void:
	for k in keys:
		if on:
			_vuns[k] = true
		else:
			_vuns.erase(k)


## (verify_stats_on) [key, rewrites, of them untouched, taken as agreeing, differed by count, by kind, by place, place
## difference sum, ...] for every lane counted since the last reset.
func lane_verify_counts(reset := false) -> PackedInt64Array:
	var out := PackedInt64Array()
	for key in _vlane:
		out.append(key)
		out.append_array(_vlane[key])
	if reset:
		_vlane.clear()
	return out


func take_verify_agrees() -> PackedInt64Array:
	var out := _vagree
	_vagree = PackedInt64Array()
	return out


func add_claim(at_tick: int, gid: int, count: int, fpos: int, hash: int, keys: PackedInt64Array, _id_hash: int = -1) -> void:
	if keys.is_empty():
		return
	_enqueue(at_tick, 12, [gid, count, fpos, hash, keys.duplicate()])


func _apply_claim(q: Array, now: int) -> void:
	var t := int(q[0])
	if t < now:
		_vcount("late")
		return
	var data: Array = q[3]
	var count := int(data[1])
	var light := count < 0
	var want := -1 - count if light else count
	var keys: PackedInt64Array = data[4]
	var r := _vsum(keys, light)
	if r.is_empty():
		_vcount("unknown")
		return
	var tol := maxi(1, int(r[4]))
	var fp := int(r[2])
	var gfp := int(data[2])
	var pos_ok := (fp < 0 and gfp < 0) or (fp >= 0 and gfp >= 0 and absi(fp - gfp) <= tol)
	if int(r[0]) == want and int(r[3]) == int(data[3]) and pos_ok:
		for key in keys:
			_vtick[key] = t
		_vcount("agree_light" if light else "agree_full")
		if _vagree.size() < 65536:
			_vagree.append(int(data[0]))
		return
	var pending := false
	for key in keys:
		_vtick.erase(key)
		if int(_vevent.get(key, -(1 << 40))) >= t - VERIFY_PENDING:
			pending = true
	if pending:
		_vcount("pending")
		return
	_vcount("mismatch")
	_vcount("by_count" if int(r[0]) != want else ("by_hash" if int(r[3]) != int(data[3]) else "by_pos"))
	_vmis.append(int(data[0]))


func take_verify_mismatches() -> PackedInt64Array:
	var out := _vmis
	_vmis = PackedInt64Array()
	return out


## (tests) The lane keys of the line holding lane `key`, front first ([] when none).
func line_lanes(key: int) -> PackedInt64Array:
	var out := PackedInt64Array()
	_relink()
	var i: int = _key_idx.get(key, -1)
	if i < 0 or l_line[i] < 0 or _lines[l_line[i]] == null:
		return out
	var L: Line = _lines[l_line[i]]
	for lane in L.lanes:
		out.append(l_key[lane])
	return out


func verified_at(key: int) -> int:
	return int(_vtick.get(key, -1))


func load_group(at_tick: int, gid: int, lanes: PackedInt64Array) -> void:
	_enqueue(at_tick, 13, [gid, lanes.duplicate()])


## A whole group read (kind 13): [key, n, (uid, item, pos, stack) x n] a lane, all read on its tick (BeltSimNative's
## _apply_group).
func _apply_group(q: Array, now: int) -> void:
	_relink()
	if _fresh_tick != tick:
		_fresh.clear()
		_fresh_tick = tick
	var data: Array = q[3]
	var a: PackedInt64Array = data[1]
	var lanes: Array = []  # [key, lane index, at, n]
	var x := 0
	while x + 2 <= a.size():
		var n := int(a[x + 1])
		if n < 0 or x + 2 + n * 4 > a.size():
			break
		lanes.append([int(a[x]), int(_key_idx.get(int(a[x]), -1)), x + 2, n])
		x += 2 + n * 4
	var read_uids := {}
	var line_order: Array = []
	var by_line := {}
	for g in lanes.size():
		var e: Array = lanes[g]
		for k in int(e[3]):
			read_uids[a[int(e[2]) + k * 4]] = true
		var i := int(e[1])
		if i < 0 or l_alive[i] == 0 or l_line[i] < 0 or _lines[l_line[i]] == null:
			continue
		var id := l_line[i]
		if not by_line.has(id):
			line_order.append(id)
			by_line[id] = []
		by_line[id].append(g)
	for u in read_uids:
		var lid: int = _uid_line.get(u, -1)
		if lid < 0 or by_line.has(lid):
			continue
		if lid < _lines.size() and _lines[lid] != null:
			var O: Line = _lines[lid]
			_materialize(O, tick)
			var m := O.uid.find(u)
			if m >= 0:
				_remove_at(O, m)
				O.holds.erase(u)
				_touched(O, tick)
		_uid_line.erase(u)
	var aged := now - int(q[0]) if now > int(q[0]) else 0
	for id: int in line_order:
		var L: Line = _lines[id]
		_materialize(L, tick)
		var gl: Array = by_line[id]
		var rw_before: Array = []
		if verify_stats_on or rw_count_on:
			for r in gl.size():
				rw_before.append(_lane_items(int(lanes[gl[r]][1])))
		var ranges: Array = []
		for g: int in gl:
			var i := int(lanes[g][1])
			ranges.append(Vector2i(l_base[i], l_base[i] + l_len[i]))
		var U := PackedInt64Array()
		var I := PackedInt32Array()
		var S := PackedInt32Array()
		var Q := PackedInt32Array()
		var V := PackedInt32Array()
		var dropped := PackedInt64Array()
		var old_u := PackedInt64Array()
		var old_q := PackedInt64Array()
		var n := L.uid.size()
		var RV := PackedInt32Array()
		RV.resize(n)
		RV.fill(-1)
		for r in L.rs.size():
			var en: int = L.rs[r + 1] if r + 1 < L.rs.size() else n
			for j in range(L.rs[r], en):
				RV[j] = L.rv[r]
		var walk_g := gap_walk and walk_age and walk_fix
		var cur_at := {}
		var pos := L.f
		for j in n:
			if j > 0:
				pos += L.gap[j]
			var u := L.uid[j]
			if walk_g and aged > 0 and L.mode == 0 and L.pr_v > 0:
				cur_at[u] = pos
			var inside := false
			for rg: Vector2i in ranges:
				if pos >= rg.x and pos < rg.y:
					inside = true
					break
			if inside:
				old_u.append(u)
				old_q.append(pos)
				if not read_uids.has(u):
					dropped.append(u)
				continue
			if read_uids.has(u):
				continue
			U.append(u)
			I.append(L.itm[j])
			S.append(L.stk[j])
			Q.append(pos)
			V.append(RV[j])
		var rq: Array = []
		for g: int in gl:
			var e: Array = lanes[g]
			for k in int(e[3]):
				rq.append([l_base[int(e[1])] + int(a[int(e[2]) + k * 4 + 2]), int(e[2]) + k * 4])
		rq.sort_custom(func(p: Array, r: Array) -> bool: return p[0] < r[0] or p[0] == r[0] and p[1] < r[1])
		var floor_q := 0
		var mode2_ok := walk_g and aged > 0 and L.mode == 2 and L.ck > 0 and L.ck < L.uid.size()
		var wall_q := 0
		if mode2_ok:
			var stand_back := L.f
			for j in range(1, L.ck):
				stand_back += L.gap[j]
			wall_q = maxi(stand_back + GAP, 0)
			floor_q = wall_q
		var pr1 := 0
		var pn1 := 0
		var first_q := true
		var new_u := PackedInt64Array()
		var new_q := PackedInt64Array()
		for p: Array in rq:
			var r1 := int(p[0])
			var qq := r1
			var at := int(p[1])
			if not walk_g:
				if aged > 0 and L.mode == 1:
					qq = maxi(qq - aged * L.s, floor_q)
				floor_q = qq + GAP
			elif aged > 0:
				if L.mode == 1:
					var fq := floor_q
					if not first_q and r1 - pr1 < GAP:
						fq = pn1 + mini(GAP, r1 - pr1 + maxi(pr1 - pn1, 0))
					qq = maxi(r1 - aged * L.s, fq)
					floor_q = qq + GAP
					pr1 = r1
					pn1 = qq
					first_q = false
				elif mode2_ok:
					if r1 >= wall_q:
						var fq := floor_q
						if not first_q and r1 - pr1 < GAP:
							fq = maxi(wall_q, pn1 + mini(GAP, r1 - pr1 + maxi(pr1 - pn1, 0)))
						qq = maxi(r1 - aged * L.s, fq)
						floor_q = maxi(floor_q, qq + GAP)
						pr1 = r1
						pn1 = qq
						first_q = false
				elif L.mode == 0 and L.pr_v > 0:
					qq = maxi(r1 - aged * L.s, 0)
					if cur_at.has(a[at]):
						qq = mini(maxi(int(cur_at[a[at]]), qq), r1)
					if not first_q:
						var fq := floor_q if r1 - pr1 >= GAP else (pn1 + mini(GAP, r1 - pr1 + maxi(pr1 - pn1, 0)))
						qq = maxi(qq, fq)
					floor_q = qq + GAP
					pr1 = r1
					pn1 = qq
					first_q = false
			U.append(a[at])
			I.append(int(a[at + 1]))
			S.append(int(a[at + 3]))
			Q.append(qq)
			V.append(-1)
			_fresh[a[at]] = true
			new_u.append(a[at])
			new_q.append(qq)
		var crowded := _space_out(U, I, S, Q, V, -1, [])
		_rebuild(L, U, I, S, Q, V)
		for u in new_u:
			_uid_line[u] = L.id
			L.holds.erase(u)
		for u in dropped:
			_uid_line.erase(u)
			_gone(u)
			L.holds.erase(u)
		for u in crowded:
			_uid_line.erase(u)
			_gone(u)
			L.holds.erase(u)
		_touched(L, tick)
		if not rw_before.is_empty():
			_relink()
			for r in gl.size():
				var gk := int(lanes[gl[r]][0])
				var gj: int = _key_idx.get(gk, -1)
				if _lane_items(gj) == rw_before[r]:
					n_rewrites_same += 1
				else:
					n_rewrites += 1
		if old_u != new_u or old_q != new_q:
			_vcount("group_changed")
	for e: Array in lanes:
		_vtick[int(e[0])] = int(q[0])
		var i := int(e[1])
		if i >= 0 and int(q[0]) > l_read[i]:
			l_read[i] = int(q[0])
	_vcount("group_applied")
	_vcount("group_lanes", lanes.size())


func verify_stats(reset := false) -> Dictionary:
	var d := {}
	for k: String in V_NAMES:
		d[k] = int(_vs.get(k, 0))
	if reset:
		_vs.clear()
	d["verified_lanes"] = _vtick.size()
	d["grouped_lanes"] = _vgrp.size()
	d["n_reads_applied"] = n_reads_applied
	d["n_rewrites"] = n_rewrites
	d["n_rewrites_same"] = n_rewrites_same
	d["n_skipped_agreeing"] = n_skipped_agreeing
	var sq_settled_sides := 0
	for sq_v in _sq.values():
		var sq: Array = sq_v
		if bool(sq[0]):
			sq_settled_sides += 1
	d["sq_hints"] = n_sq_hints
	d["sq_settled_ev"] = n_sq_settled_ev
	d["sq_settled_sides"] = sq_settled_sides
	d["sq_verified_ok"] = n_sq_verified_ok
	d["sq_mismatch"] = n_sq_mismatch
	d["sq_bre"] = n_sq_bre
	return d
