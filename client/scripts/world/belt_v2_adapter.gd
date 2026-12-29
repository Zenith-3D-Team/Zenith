extends RefCounted
## Belt v2, the Lines engine (REDESIGN M1, PROGRESS.md#belt-v2-adapter): the v1-wire adapter and the per-network
## router. --belt-engine=v2 (the default from 0.3.3; --belt-engine=v1 is the Permanent fallback, the "Zenith (belt v1)" launch file). One instance per surface (belt_items.gd makes a new one
## at every reset(), which a surface change does), owning one BeltLinesNative engine.
##
## Every `bs` update (all its parts) comes here before v1 sees it (belt_items.gd _inbox_bs):
## - Lanes' meta (`lm`, `dl`, `of`) keep a lane table; lanes are joined as v1 joins them (the bridge's `next`, else by
##   geometry, belt_sim.gd _link) into belt networks (lanes linked by next, side-loads, and the lanes of one belt).
## - Router: a network with no splitter, no side-load, no other lane kind (linked belts, lane splitters) and no
##   circuit-switched belt goes to v2, whole; every other stays on v1, whole. A network that gains one moves back
##   to v1 at once (its lanes' `lm` and their items as the engine has them, an `sl` on the update's tick, handed to v1
##   in that update). The move is one way: a network on v1 stays there until its lanes are dropped and load again (M2
##   widens the router and adds the way back).
## - v1 gets the update without the v2 lanes' records (lm, sl, ew, sh, pc, pu, dl, gr): it never holds, simulates or
##   draws them.
## - v2: lanes new to it (or whose `lm` came again: built, rotated, upgraded) are pieces made from their `sl` on the
##   update (the engine made again, BeltLinesNative.rebuild_keep: every other piece keeps the engine's items); every
##   other read (`sl`, `gr`, the walls `ew`, the checks `pc` + `pu`) is COMPARED with the engine at its tick
##   (BeltLinesNative.observe, lines_v2_wire.h): same, a port event, a block shift or the whole line on one tick.
##   A check that differs asks the bridge for the lane (`bre`, once in 60 ticks a lane).
## - Counters for the verification readout (belt_verify_stats.gd, `v2.*`) and a `[belt-v2]` log line every 30 s.
## Headless-tested (tests/belt_v2_adapter_test.gd, tests/belt_v2_fixture_test.gd); nothing of v2 is drawn yet (the
## drawing is belt/v2-draw's: it reads the engine through belt_items.gd v2_engine(), v2_lines_drawn(),
## v2_drawn_tick()).

const Switches := preload("res://scripts/switches.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const BeltVerifyStats := preload("res://scripts/world/belt_verify_stats.gd")
const Probing := preload("res://scripts/debug/probing.gd")
const ReplayHash := preload("res://scripts/debug/replay_hash.gd")

const NATIVE_CLASS := "BeltLinesNative"
const NATIVE_NEEDS := [NATIVE_CLASS, "BeltAsksNative"]  # an older library may lack the later one
## --belt-engine=v1|v2 (v2, the default from 0.3.3; v1 the Permanent fallback). Read once at start (not live: switching moves every network).
static var engine_v2 := true
## True after read_flags() has loaded startup CLI flags; prevents periodic callers (e.g. Bridge._send_hello) from clobbering set_live().
static var flags_read := false
## --belt-v2-margin=<ticks> (12): how far behind the engine's tick v2 is drawn (v2_drawn_tick()).
static var margin := 12.0
## --belt-v2-window=<ticks> (32): the engine's rewind window (reads up to this far behind its tick are compared).
static var window := 32
## --belt-v2-log=off: no `[belt-v2]` line.
static var log_on := true
## --belt-v2-log-periodic=on|off (default off): emit `[belt-v2]` every 30 s mid-run;
## off = emit once on shutdown only (avoids 2.5-4 ms Windows stdout/log flush spikes mid-run).
static var log_periodic := false
## (v2-worker-cost, testing) --belt-v2-prof-log=on: with each periodic `[belt-v2]` line also `[v2-prof] <json>` of the
## engine's async_stats and wire_stats and the drawing's stats (the worker's time by part).
static var prof_log := false
## (v2-worker-cost, testing) --belt-v2-sampler=<file>: the engine's worker thread sampled every ms into <file>
## (tools/belt_live/v2/sampler_report.py).
static var sampler_path := ""
## (v2-worker-cost, testing) --belt-v2-hash-log=<file>: one line a worker job with the engine's and the drawing's
## hashes (BeltLinesNative.set_hash_log), so two builds can be compared job by job (tools/belt_live/v2/v2_cost_parity.py).
static var hash_log_path := ""
## --belt-v2-ring-seam=off: an item crossing a closed ring's cut moves as the plain walk says (before); on (default):
## the game's seam rule (lines_v2.cpp ring_seam_place: the leftover step twice, at most up to 64 behind the item ahead).
static var ring_seam := true
## --belt-v2-tier-join=off: an item handed from a line of one speed onto one of another (a tier change, a loader onto
## a belt) keeps its leftover step as is (before); on (default): the game's join (lines_v2.cpp tier_join_overflow:
## the leftover at the new speed, floored, the new speed when that is 0).
static var tier_join := true
## --belt-v2-debug-key=<lane key> (diagnostics): every read, wall or check on that lane's line that is not the same as
## the engine printed with its outcome.
static var debug_key := -1
## --belt-v2-sink-quiet=<ticks>: a loader's or a lane-out's front not read for longer than this is taken as standing
## (held from its last read, lines_v2_wire.cpp). 18 = before.
static var sink_quiet := 18
## --belt-v2-shift=block: a read off by one amount moves its items' whole blocks (before: a packed ring is one block,
## so a read near its cut moved items it agreed with); tail (default): only the part from the read's first item back.
static var shift_tail := true
## --belt-v2-shift-keep=off: a shift on an open line moves its blocks whole (before: with the line standing, a read
## behind the queue that shifted stepped the whole queue back, though the reads of the same update had its front part
## right); on (default): the items another read or wall of the update names stay, only the part between them moves.
static var shift_keep := true
## --belt-v2-snap=now: lanes new to v2 are made from their reads as they are, all on the update's tick (before: reads
## up to 5 ticks old, so a fast ring was made up to 160/256 tile out of step with itself); tick (default): the
## engine goes back to the oldest such read, made there with the reads of that tick, the later ones read on their ticks.
static var snap_tick := true
## --belt-v2-patch=off|on|check (M2 step 6, PROGRESS.md#belt-v2-m2-patch): on (default) a change of the lane table tells the
## engine only the pieces that changed (BeltLinesNative.patch: the lines holding them, and the ones whose joins they decide,
## are made again, every other line keeps its id, items, ledger and the drawing's records); off = M1's way, the engine
## made again over every lane on v2 (rebuild_keep) on each change; check = on, and every piece told is compared with
## the whole table's (counter `patch_miss`: a piece the incremental table lost).
static var patch_mode := 1
## --belt-v2-clock=margin: v2 drawn --belt-v2-margin behind the game's clock (before: not v1's drawn tick, which the
## truth log and every other belt drawing use: about 2 ticks apart); one (default): v1's drawn tick.
static var one_clock := true
## --belt-v2-sink-stand=off: a draining loader's line held only after two reads saw its front stand (back-dated to the
## first of them) or after --belt-v2-sink-quiet ticks with none (before: the line ran on past the loader's stop and was
## pulled back, the stop-go row's steps back); on (default): one read with the front item at the lane's end holds it,
## back-dated to the tick that item reached the end (lines_v2_wire.cpp sink_seen).
static var sink_stand := true
## --belt-v2-async=off: every update's reads compared and the engine stepped on the main thread as the update comes
## (before: about 1 ms an update headless, 2-3 ms in game, the slow frames of v2's 1% low); on (default): an update
## that changes no v2 lane hands its reads to the engine's worker thread (BeltLinesNative.observe_wire_async, the same
## observations in the same order), the main thread goes on, its results counted when done; anything else (the engine
## made again, a lane moved to v1, debug) waits for the worker first, so it sees the engine as before.
static var async_on := true
## (--belt-v2-replay-sync=on|off, track round 3) in a job-lockstep replay (belt_truth.py --fixture) the drawing waits for
## the engine's worker before each frame, so what it draws never depends on whether the worker happened to be done (two
## replays of one fixture gave side-load phantoms 1.55% and 1.93%); off = as live (never waits). Live play is unchanged.
static var replay_sync := true
## (--belt-v2-lines-cache=on|off, track round 6) lines_drawn() made from a table of each v2 lane's place and line, written
## right after the engine is made again or patched (on the main thread, the engine's worker idle), so a moved square
## (walking: nearly every update) only filters it; off = before: every lane asked for its line again (BeltLinesNative's
## line_of waits for the worker's running update: 3.4-4.0 ms main-thread frames at station W, its 1.3% slow frames).
static var lines_cache := true
## (--belt-v2-snap-square=on|off, default on) filter drawn v2 lines directly in C++ (BeltLinesDrawNative::update_snap_drawn)
## from EvalSnap + GeoSnap + current draw_square, avoiding lines_drawn() blocking on eng.idle() (4s walk frontier freezes)
## and avoiding main-thread eng.sync() stalls. Off = legacy lines_drawn() list passed to frame().
static var snap_square := true
## (--belt-v2-handover-sync=on|off, default on) keep far-icon handover square (belt_lanes.covered) synced with v2's
## drawn/captured tick square rather than racing ahead to the newest un-captured bs square during fast flight.
static var handover_sync := true
## --belt-v2-fill=off: a line fed by a loader at its back gets the loader's items only from reads (before: each read of
## the back corrected the line, the stop-go row's rewrites of full lanes and steps back); on (default): the engine
## puts them as the game's loader does (docs/BELT-DETERMINISM.md section 11) with ids of its own, which the next read
## replaces with the game's in place (lines_v2.h fill_loaders, EV_RENAME).
static var fill_on := true
## --belt-v2-sink-first=on: a sink line's front reads decide its hold / let-go before the update's other reads are
## compared (lines_v2_wire.cpp; a read of the line's middle a tick before the front read showing a stop was corrected
## against the free-running history, and the hold's rewind replayed that stale correction: headless, fixture `track`,
## M 15.3 -> 12.8% item-ticks off), but in game it made stop-go, the underground row, the loader line and the drill
## line worse (window, one run each: steps back and frozen items on lines that were clean), so off = round 4-6.
static var sink_first := true
## --belt-v2-sink-first=held (round 7, the default): sink-first only for a line held now, so a front read showing the loader going again
## is taken before the update's other reads of the line, read moving on the same tick (in tick order they were compared
## against the held line first: every lane of it shifted at each restart, then replayed over by the back-dated let-go);
## a free line's reads stay in tick order (sink-first on every line held draining underground and loader rows on front
## reads the other reads hadn't put right yet: frozen items, live). In game (window, three runs turning it mid-run,
## station U): stop-go's steps back 40,215 -> 6,446, 23,600 -> 7,592, 14,850 (off) vs 1,892 (held).
static var sink_first_held := true
## --belt-v2-drain=end: a loader draining into a chest takes its front item only once it would pass the lane's end
## (round 4: a packed drained line moved up to a tick behind the game, so each read of it shifted it); game (default):
## the tick after it is 40/256 or less from the end, as the game's (docs/BELT-DETERMINISM.md, loaders; lines_v2.h).
static var drain_on := true
## --belt-v2-stand-hold=off: a held draining loader's line read with another item standing at the lane's end was let go
## (round 4: it drained on till the next quiet hold, the queue short by those items); on (default): still held.
static var stand_hold := true
## --belt-v2-stand-early=off: a free draining loader's line held at once only by a read with its front item at the lane's
## end (round 5: the bridge reads a loader every few ticks, so a read caught the stopped front at 8 or 16 and the engine
## drained on till 18 quiet ticks, the stop-go queue short by those items, then shifted back whole); on (default): a front
## item read at 40 - speed or less (at 40 or less a tick before and not taken, the game's drain rule) holds it the same way.
static var stand_early := true
## --belt-v2-quiet-redo=off: a draining loader's line held from quiet time alone keeps that hold, at the last read's tick
## (round 5: when the game took a few more before it stopped, the queue stood that many slots behind and every read of it
## shifted part of it); on (default): the next front read showing the stop with another front item takes the guess back
## (the line's history replayed free) and holds it where the engine had that item reach the end.
static var quiet_redo := true
## --belt-v2-quiet-at=last: a hold from quiet time back-dated to the last front read (round 7: on stop-go the bridge read the
## loader last up to 16 ticks before it stopped, the queue held that much early; the line's other reads were corrected
## against it and replayed into the next read's redo: whole-line shifts of a slot or two, the steps back about 26 ticks
## after each stop); <ticks>: that many ticks after the last front read.
static var quiet_after := 12
## --belt-v2-shift-run=off: a read whose items the engine has all off by one amount shifts their whole blocks (round 7:
## a sparse moving line is one block, so a drill's put next to one item, unknown or late, shifted every item of the line,
## and the next read elsewhere shifted them back); on: only the run of items around the read's own whose neighbours are
## at most 64 + the shift apart.
static var shift_run := true
## (--belt-v2-ring-shift=tail|run|own, track round) a shift on a ring (a loop that is one line): tail = before (the read's
## items and all behind them to the line's back, where the loop is cut: on the packed express loop a read just ahead of
## the cut moved the items past it, their crossings lost the cut's extra step and the run behind drifted 8 from the
## game, more reads, more shifts), run = then only the run around the read's items, own = only the read's own items
static var ring_shift := 3
## --belt-v2-drain-tier=off: a draining loader takes its front item the tick after it is at 40/256 or less from the end
## on every tier (round 5: red took one tick early, yellow up to four, so every read of a red or yellow drain corrected
## it); on (default): the tick after it is less than two steps from the end, as measured on every tier (last seen at
## 24-40 blue, 16 red, 8 yellow, 32 turbo; blue and turbo as before).
static var drain_tier := true
## --belt-v2-join-speed=off: a side item joining a faster main lane lands by the side lane's step (model.py's rule, the
## G8 pairs 18% item-ticks off on some faster-main layouts); on (default): by the main lane's, measured on every tier pair
static var join_speed := true
## --belt-v2-ug-join=on: a side belt's item joins an underground's visible half by the measured rule (docs/BELT-RULES.md
## section 5); off (default): it waits at its lane's end until the game says it went in
static var ug_join := false
## --belt-v2-side-back=on: a read of a side belt that still has an item the client already let onto the belt it feeds moves
## it back; off: such an item is lost when the side belt's read comes before the other belt's.
static var side_back := false
## --belt-v2-side-step=on: a side item landing on a belt of another speed goes on by what is left of its step times the two
## speeds' ratio, rounded down, and an item exactly level with the side lane is in its way (measured, docs/BELT-RULES.md
## section 5); off: by --belt-v2-join-speed, and such an item isn't.
static var side_step := false
## --belt-v2-tier-limit=old: at a tier change whose slower line's tail is in the way, the engine converted the leftover
## step from the place already limited by that tail, so the item landed 4-8 too far back and the packed tail behind it
## with it; on (default): converted from the item's free step, then limited (G1 two_tier: every speed-down join exact).
static var tier_limit := true
## --belt-v2-hold-front=on|off (bus round 6): a splitter input's hold from the game's standing row holds only while the
## engine's front is the item the row named, so an engine still holding the item the game crossed is not held behind the
## next row (off = every hold holds whatever the front, as before).
static var hold_front := false
## --belt-v2-hold-end=all|newest (bus round 7; default all, newest = before): the end of a splitter input's hold (a read
## of the input, a row naming another front) ends every open hold of that input, not only the newest; the wire's table
## of open holds is made again on each junction change while the engine keeps its holds, so older ones had no end.
static var hold_end_all := true
## --belt-v2-hold-since=on|off (bus round 7; off = before): a standing row's hold starts at the tick the row says the front
## stood (its `since`, within the rewind window), not at the row's own tick.
static var hold_since := false
## --belt-v2-hold-keep-pos=<n> (bus round 7, with hold-end=all; default 32, measured: 16/24 and 48+ worse on the bus): a
## read of a held input whose front is at or before this place (1/256 tile) keeps the hold (the input still stands).
static var hold_keep_pos := 32
## --belt-v2-hold-keep-any=on|off (bus round 7, with hold-end=all; default on, off = only when the front is the item the
## hold named): such a read, or a standing row naming another front, keeps the hold whatever the front item (one item
## crossed, the next stands: no free ticks between an end and a new hold for the engine to cross a burst in).
static var hold_keep_any := true
## (--belt-v2-gone-all=on|off, bus round 8) a read of a splitter input: every item the engine has ahead of the read's
## front crossed by its tick (off: only the engine's front item, as before)
static var gone_all := false
## (--belt-v2-gone-backdate=on|off, bus round 9) an input read's crossing dated by the next item's walk: it crossed
## (64 - the read front's place) / speed ticks before the read (with --belt-v2-fate-past-hold); off: at the read
static var gone_backdate := false
## (--belt-v2-cross-kept=on|off) an item a splitter input's read still shows on the input had not crossed by that read: a
## crossing the engine made by itself is taken back, unless its picture is out already (drawn_tick)
static var cross_kept := false
## (--belt-v2-cross-date=on|off, with cross-kept) items gone from a splitter's input between two reads: each gets the
## latest tick both reads allow instead of the first one alone the read's
static var cross_date := false
## (--belt-v2-hold-keep-ticks=<n>, bus round 8) the keep rule by time: a read whose front is still walking up from a slot
## back, under n ticks of its line's speed after a crossing, ends the hold; 0 = by place (--belt-v2-hold-keep-pos)
static var hold_keep_ticks := 0
## (--belt-v2-hold-trickle=on|off, bus round 8) a held splitter side still crosses on its own into one slot of room at
## its output's back (an output-limited side trickles out a slot at a time); off: a hold stops it (as before)
static var hold_trickle := false
## (--belt-v2-in-prio=game|old, task lt-v2-prio; game default) while a splitter's input priority is set, its crossings
## leave the priority input to go first once the priority is cleared, as measured on Factorio 2.1
## (tools/belt_live/v2/inprio_measure.py); old: every crossing is the side's last input (the other goes first next)
static var in_prio_game := true
## (--belt-v2-predict-takes=on|off, task lt-v2stopgo; off default = before) an inserter's pick from a belt lane on v2
## (`ie` kind 1, its tick, belt and hand position) takes the item on its tick, by the game's rule (docs/belt-v2/G4.md: the
## hindmost of its kind on the lane the hand is over, as it stood the tick before; else the belt's other lane): a stop-go
## line behind it moves on the game's tick instead of standing till the pickup lane's read
static var predict_takes := false
## (--belt-v2-pick-now=on|off, task v2-own-actions; off default = before) F's take (`pku`) off a lane on v2 is made on the
## drawing's tick as it is heard (BeltLinesNative take, a late event through the line group's scoped replay as every late
## event), not only on the game's tick: the item leaves the belt as it starts flying to the character, not when the drawn
## clock (on v2 the follow clock, 0.5-1 s behind the game) reaches the take; the game's tick's take is sent too (a no-op
## once taken). v1's --pickup-hide-now.
static var pick_now := true  # on by default (owner)
## (--belt-v2-drop-now=on|off, task v2-own-actions; off default = before) the client's own Z drop over a lane on v2 puts a
## stand-in (a provisional id) into the engine at once, on the tick v2 draws as the drop's flight lands (the flight sized
## to v2's drawn tick: belt_items.gd drop_flight_seconds); the bridge's put (`ie` kind 6, unit 0) names it the game's item
## on the put's tick (EV_NAMED: renamed where ours is, else the game's put there instead); a stand-in no put names in
## DROP_STANDIN_MSEC is taken off. off: nothing is put till the bridge's put is heard (the item drawn only when v2's drawn
## clock reaches it, after the flight has landed). v1's --belt-drop-sim / --zdrop-wait=land.
static var drop_now := true  # on by default (owner)
## (--belt-v2-edge-flow[=on|off], task lt-v2edge; on by default (owner), off = before) the bridge's `ef` runs of the lanes leading out of
## the square (belt_sim_edge.lua): each lets that lane's front go the run's distance over its ticks and then holds it
## (EV_SINK mode 2), so items leave by the game's ticks instead of the wire's guesses from reads and walls; the hello
## says `ef` (bridge.gd)
static var edge_flow := true
## (edge flow) how long after a run's end its lane stays the runs' (the wire's holds left out): 60 s
const EDGE_OWN_TICKS := 3600
## (--belt-v2-edge-flow-log=on, diagnosis) each `ef` message's records with the engine's tick, its queued tick and the
## drawn tick when it arrived (edge_drawn, set by belt_items.gd), the first 600 messages
static var edge_log := false
static var edge_sched := "async"  # sync gave 0 gaps at station E but 117-158 ms/s main-thread wait on the bus (p99 frame 66-71 ms); =sync opt-in
## (--belt-v2-ef-order-held=on|off, default on) when _held is non-empty, queue route_ef into _held_ef paired with _held's tail and flush in pump() after that bs update.
static var ef_order_held := true
## (--belt-v2-ef-no-cap=on|off, default on) skip capture_from on j.flush background/ef jobs in BeltLinesNative::worker_loop().
static var ef_no_cap := true
## (--belt-v2-ef-hold-obs=on|off, default off) while BeltLinesNative.has_ef_pending(), defer queuing next observe_wire_async in _held.
static var ef_hold_obs := false
## (no switch any more) 
## On -2 FLOW handback (ticks > 0), seed front_seen[key].tick = start + ticks so sink_quiet_out = 7 guards END_SINK.
static var ef_handback_seed := true
## (--belt-v2-ef-sync-join=<ticks>, default 0) use sync schedule() only for the first N ticks after join/rebuild.
static var ef_sync_join := 0
## (--belt-v2-open-hold[=on|off], task lt-v2hold; on by default) an OPEN `ef` record (distance -1: a run under way
## whose length isn't known yet) let the lane's front go at the belt's full speed until the closing record came, and a
## full queue behind it moved with it (a block); the game's flow was a burst, so a read in between found the engine's queue
## ahead and its whole-line correction deleted the items it found missing (gaps at the joints for about a read interval).
## On: the open run is given what that lane's closed runs were typically (the median of the last EDGE_HIST of them: an
## engine budget, EV_SINK mode 2) and then holds; the closing record puts it right as before. A lane with no closed run
## yet is let go as before.
static var open_hold := true
const EDGE_HIST := 8
const EDGE_HIST_MAX_KEYS := 4096
const EF_WAIT_MAX := 2048
var _ef_wait_us := PackedInt64Array()  # (spike log) bounded rolling window of ef scheduling call durations, us
var _ef_wait_sum := 0
var _ef_wait_n := 0
var _ef_wait_pos := 0
var _ef_wait_t0 := 0
var _ef_wait_print := 0
var edge_hist := {}  # lane key -> its last closed runs' distances (PackedInt64Array)
var edge_drawn := -1.0
var _edge_logged := 0
## (--belt-v2-fate-past-hold=one|on|gone|off, bus rounds 8 and 10; v2 default one) an item a read says crossed goes
## through its side's hold (the hold keeps the items behind it); off: a hold stops it too, until the hold ends (as before)
static var fate_past_hold := true
## (--belt-v2-fate-past-hold=gone, bus round 10) only a read's GONE fates (no output named), not hints'
static var fate_past_gone_only := false
## (--belt-v2-fate-past-hold=one, bus round 10, the default) through a hold only into the splitter's turn output (=on:
## into the other output too when the turn's has no room, round 8's, worse)
static var fate_past_one := true
## --belt-v2-must-room=on: an item a read's fate says crossed goes into the very back of a full splitter output instead of waiting with no
## leftover (the game crossed it; the engine's output was 5 units fuller); off (default) = before
static var must_room := false
## --belt-v2-sink-start-free=on: a lane leading out that no read had shown is stood as a guess when it is made; its first read
## finding it moving lets it go from the making, not from that read (what it held back meanwhile was wrong); off (default) = before
static var sink_start_free := false
## --belt-v2-sink-guess-backdate=on|off: a lane held only as a start guess (sink_state_after) is let go back-dated to the guess (within
## the rewind window) when a read finds its front moving; on (default) fixes closed-ring startup holes, =off restores legacy behavior.
static var sink_guess_backdate := true
## --belt-v2-sink-guess-new=on|off: Compatibility switch (default off); off prevents new/unobserved non-loader
## END_SINK boundary lanes from assuming sink_free=true or keeping stale front_seen across rebuilds until draining
## is observed; on restores legacy optimistic sink_free=true guessing.
static var sink_guess_new := false
## --belt-v2-sink-hold-rebuild=on|off: Experimental switch (default on = as before), only with sink-guess-new off; on holds every
## non-loader lane leading out at each rebuild of the lines till a read confirms it drains, a moving one too (packed belts piled up
## at chunk edges). off: such a lane keeps moving.
static var sink_hold_rebuild := true
## --belt-v2-sink-trace=<file>: the engine appends one text line per start guess, keep, sink read and hold/let-go to the file (a debugging
## trace for the station S shift storm); empty (default) = none
static var sink_trace := ""
## --belt-v2-put-backdate=off: a read with a drill's put the engine didn't plan (the bridge reads it) puts it on the read's
## tick and shifts the items behind it back (round 5: the drill line's steps back); on (default): the put is tried first
## back-dated to the tick it left the drill's drop spot (from `ss`), the walk slowing the items behind as the game's, kept
## when the read is then the same, else compared as before.
static var put_backdate := true
## --belt-v2-new-backdate=<ticks>|off: a read's one item new to the line with no drop spot known (a drill's put the
## client wasn't told, `--belt-v2-drill-puts=reads` or an old bridge) is put that many ticks back upstream at the line's
## speed, kept when the read then agrees, so it is drawn before its read (track round 4: the drill line's hole); off
## (0) = put on the read's tick as before
static var new_backdate := 12
## --belt-v2-new-backdate-only=new|any (integration round): new (default) back-dates only an item the engine has on no
## line (a drill's put); any = track round 4, also items a merge, splitter or side-load brought from another line (the bus
## fixture: 12.47 -> 12.72% off by place, the engine's worker 20 -> 270 ms an update from the rewinds of the tries)
static var new_backdate_any := false
## --belt-v2-backdate-batch=on|off (round 8): on tries an update's new-item back-dates together (each held until an
## observation of its line, a line next to it or its item), one engine rewind for all their puts, one swapping the misses
## for the half-way tries and one for the reads' own puts: bus fixture worker 76 -> 57 ms an update, by place 12.47 ->
## 12.64%, by id 47.7 -> 47.0% (a missed try taken back does not always leave its line as it was, so the two ways
## differ); off (default) = a rewind for each try and each take-back, as before
static var backdate_batch := false
## --belt-v2-scoped-replay=on|off (round 9, on by default from round 10): on: a back-date try (put in, taken back)
## replays only its line's group (next lines, feeders, splitter and side-load partners), the rest of the engine
## untouched (bus fixture: worker 78 -> 38 ms an update, the 9-10 s backlog at 60 UPS gone); off = the whole engine, as
## before.
static var scoped_replay := true
## --belt-v2-drill-puts=reads: drills' puts learnt only from reads and the hello never says `sp` (round 4: a late read of
## a drop lane came as a correction and the items behind it were moved again); unread (default): the hello says `sp`
## (bridge.gd) and from the bridge's schedule (`bs` ss / sv, belt_sim_sched.lua) each drill put the bridge announces
## unread (sv hit + 4, its sched_noread) is given to the engine on its tick, lane and place by the game's put rules
## (EV_PUT PUT_RULE, an id of our own); the put's check (sv) names the game's item, which takes its id in place
## (EV_RENAME: no correction), a check saying nothing was put takes ours away, and an announced put we didn't plan is put
## where the check says. all: every running drill's puts so given, read ones too (their read renames ours where it is;
## measured worse in game: more puts the game held). Reads of the lane compare as before.
static var drill_sched := true
## (--belt-v2-drill-puts=unread, the default) only the puts the bridge announces unread (sv hit + 4), as v1's P8.
static var drill_unread_only := true
## --belt-v2-sched-async=on|off (round 12): on (default): the drill schedule never waits for the engine's worker: the
## puts are planned from the tick the queued updates end on and go in with the next update's job (on the bus the worker
## takes ~110 ms an update and three waits an update held the main thread at about 1 fps); off = waits, as before.
static var sched_async := true
## --belt-v2-sched-order=on|off: on (default): batched drill schedule puts flush before EV_NAMED / EV_RENAME / EV_TAKE,
## future rename/take queue on their tick, and PUT_RULE retries order before and are cancelled or renamed by them;
## off = legacy deferred puts and immediate apply_now (before).
static var sched_order := true
## --belt-v2-hold-busy=on|off (round 12): on (default): an update that changes v2's lanes (its router, patch or rebuild
## run on the main thread with the worker idle) is held, with every update after it in order, while the worker is busy
## and routed on a later frame once it is idle (pump()), instead of the frame waiting for the worker's whole queue (the
## bus: 13 such waits, 17 s of a 25 s run); off = waits, as before.
static var hold_busy := true
## --belt-v2-ie-async=on|off (round 12): on (default): an `ie` message's puts go to the engine's worker in one batch
## (one rewind for them all, with the next update's job) instead of a wait and a whole replay for each put on the main
## thread (on the bus: one `ie` message 0.9 -> 7.3 s, growing); off = as before.
static var ie_async := true
## --belt-v2-sync-async=on|off (round 13): on (default, needs hold-busy): an update that changes v2's lanes (a join's
## chunks: 50-300 ms each on the bus, all on the main thread) has its observing, junction records, fresh reads, patch
## and later reads done by the engine's worker in that order (BeltLinesNative.patch_async, the drawing's tables held
## meanwhile so frames skip), every later update held till it is done; lanes moved back to v1 and rebuilds keep the
## main-thread path; off = as before.
static var sync_async := true
## (round 13) --belt-v2-skip-empty=on|off: an engine with no lines yet goes straight to the update's tick (two rewind
## windows short) instead of stepping from tick 0 (the bus's first update: 190 ms); off = before (Engine::skip_empty)
static var skip_empty := true
## (round 14) --belt-v2-worker-priority=normal|low: the engine worker thread's OS priority (low = below the main and
## render threads; Windows only; default from round 14); normal = before
static var worker_priority := -2
## (round 14) --belt-v2-scoped-relabel=on|off: a relabel replayed inside a scoped replay ignores a line outside the
## group that only now carries the new id (Engine::scoped_relabel; the bus's main cause of whole-engine replays);
## off = before
static var scoped_relabel := true
## (v2-worker-cost) --belt-v2-group-uids=on|off|verify: inside a scoped replay, "is this id on one of the group's
## lines" answered from a sorted list of the group's ids kept while no write can add one (Engine::group_uids; on the
## bus the scan of every group line for each relabel event was a quarter of the worker); off = the scan, before;
## verify = both, a different answer counted (`grp_uid_differ` in the engine's stats). Same results either way.
static var group_uids := 1
## (round 14) --belt-v2-scoped-junctions=on|off: a splitter fate's or hold's replay (and a side-load hold's) runs over
## its junction's line group only when it can (Engine::scoped_junctions); off = the whole engine, before
static var scoped_junctions := true
## (round 14) --belt-v2-scoped-events=on|off: the drill schedule's batched puts replay per line group and sink holds
## through the scoped add (Engine::scoped_events); off = whole-engine rewinds, before
static var scoped_events := true
## (round 14) --belt-v2-scoped-order=on|off: a scoped replay's ticks walk only its group's lines (Engine::scoped_order);
## off = every line checked against the group, before
static var scoped_order := true
## (round 14) --belt-v2-uid-absent=skip|scan|verify: an id the engine's uid index has no entry for is not looked for on
## every line (skip, default; items leaving the engine drop their entry, a rewind drops the entries its ticks set and
## re-adds those of the items it restores), scan = before, verify = scan and count what skip would miss
## (Engine::uid_absent_mode)
static var uid_absent := 1
## (round 13) --belt-v2-attach-idle=on|off: a new engine generation is attached to the drawing on a frame its worker is
## idle (the frames before draw no v2 items) instead of waiting for it (needs --belt-v2-hold-busy; off = before)
static var attach_idle := true
## (round 20) --belt-v2-attach-strict=on|off: that hold also waits for staged jobs and a pending schedule (the engine's `idle`, not
## just its running job), at most `attach_hold_max` frames (600) before attaching anyway; the join's first attach sat 6.4 s in
## the worker's sync() on a 4-thread PC (off = before)
static var attach_strict := true
## (round 21) --belt-v2-step-async=on|off: the engine's catch-up step to the newest update (a join's or settle's 770-800 ms in
## process()) runs as a job on its worker instead of on the main thread (off = before)
static var step_async := true
## (round 24) --belt-v2-count-slice=<ms>|off: the readout's counting of a worker job's results when debug_key >= 0
## in slices of this many ms a frame (3; off = all at once)
static var count_budget_us := 3000
## --belt-v2-lockfree-status=on|off: busy(), idle(), tick_done(), kick() fast-exit and ledger_breaks_nowait() read atomics
## without locking q_mx_ (off = lock q_mx_ / async_stats, as before)
static var lockfree_status := true
static var attach_hold_max := 600
## (round 13) --belt-v2-pump-budget=<ms>|off: held updates routed by pump() stop for the frame after this many ms or
## once one started a lane-changing job on the worker (8; off = all in one frame, as before)
static var pump_budget_us := 8000
## (round 15) --belt-v2-prep-budget=<ms>|off: a held update bringing many lanes (64+ `lm` records, none dropped, no new
## circuit unit: the join's and a walk's lane bursts) has its lane table, links and fast-path walk done ahead in C++
## over several frames, this many ms a frame, before it is routed (off = all in route_now on one frame).
static var prep_budget_us := 0
## (round 13) --belt-v2-sched-flush=on|off: with the worker idle, schedule_async's puts (drills, ie) go to the worker as a
## job of their own instead of being applied at once on the main thread (BeltLinesNative.set_flush_jobs)
static var sched_flush := true
## --belt-v2-drill-spot=bridge|learn: each drill's drop place learnt from its on-time checks in C++, or the bridge's `ss`.
static var drill_spot_learn := true
## --belt-v2-drill-fix=rename|place: an on-time check puts the game's item at its place on the check's tick in C++.
static var drill_fix_place := true
## (round 16) --belt-v2-walk-fix=on|off: a network walk goes through lanes the fast way joined to v2 earlier in the same
## pass, so a lane splitter arriving with its row moves the whole row to v1; off = the walk stopped there
static var walk_fix := true
## (--belt-v2-junctions, M2 track B) 0 auto: splitters and side-loads go to v2 when the native engine carries the junction
## rules (BeltLinesNative.engine_has_junctions), else M1's router; 1 on (the wire's evidence and the router with M1's
## engine too: a test option); 2 off = M1's router.
static var junctions_mode := 0
## (--belt-v2-hints) `sx` hints and rows and `sh` are evidence (fates, holds); off: reads only (a measuring switch)
static var hints_on := true
## (--belt-v2-relabel) Equal places, kinds and stacks with other ids: only a relabel, nothing moves
static var relabel_on := true
## (--belt-v2-whole-preserve, default off) OUT_WHOLE on one piece keeps packed same-line items outside [lo, hi) with temp_uid()
static var whole_preserve := false
## (--belt-v2-sink-wall, on) held non-loader END_SINK keeps its front at sink_wall (0..63) instead of creeping to 0
static var sink_wall_hold := true
## (--belt-v2-sink-ext-hold, on) newly prepended unread front pieces keep a confirmed held sink from marching before first read
static var sink_ext_hold := true
## (--belt-v2-sink-inherit, on) END_SINK lines extended or shrunk across patch/rebuild inherit held/free state
static var sink_inherit := true
## (--belt-v2-sink-quiet-out=<ticks>) A lane leading out stood once an update went by without it (the bridge's update period
## + 1); 0 = --belt-v2-sink-quiet's 18 as M1
static var sink_quiet_out := 7
## (--belt-v2-ie) The hands' and the character's `ie` puts and F's `pku` takes as events on v2 lanes: all (default, track
## round: also the hands' placed items, so an inserter's put onto a machine's output belt is on v2 on its tick; with zdrop
## the engine had them only from the drop lane's reads, which a quiet line seldom gets: the machine line drew 92.9%),
## zdrop (before: Z's puts and F's takes), off
static var ie_mode := "all"
## (--belt-v2-hand-puts=once|plain, with --belt-v2-ie=all) an inserter's put is not made when the engine has its item on the
## line already (a read placed it first: BeltLinesNative.put_once); plain = put as told (the item could be there twice)
static var hand_once := true
## (--belt-v2-outprio, M2 integration) a splitter side with an output priority and no filter: refined (G3's rule, marked
## unsure), simple (the two-clause rule), observed (never predicted: crosses only by a fate)
static var outprio := "refined"
## (--belt-v2-evidence=<mask>, a measuring switch; 15 all) which junction evidence the wire acts on: 1 hint fates, 2 front
## fates, 4 front send-backs, 8 absent-output send-backs (lines_v2_wire.h WireStats::evidence_mask)
static var evidence_mask := 15
## (--belt-v2-stopped=v2|v1, default v2) circuit-stopped and Aquilo-frozen belts stay on v2 via Piece::stopped / EV_STOP.
static var stopped_v2 := true
## (--belt-v2-spoil=on|off, default on) track and step item spoilage ticks in v2 engine.
static var spoil_v2 := true
## (--belt-v2-lane-splitter=on|off, default on) 1-tile lane splitters run natively on v2 (1 SplitSide).
static var lane_splitter_v2 := true
## (--belt-v2-linked-belt=on|off, default on) linked belts run natively on v2 via partner links.
static var linked_belt_v2 := true
## (--belt-v2-det-split=on|off, Experimental, default on; off = Master Fallback) deterministic splitter simulation,
## backpressure, equivalence flow, adaptive verification, local correction, and fullread ask suppression.
static var det_split := true
## (--belt-v2-split-state-recon=on|off, Experimental, default on) deterministic splitter state reconciliation.
static var split_state_recon := true
## (--belt-v2-split-backpressure=on|off, Experimental, default on) deterministic splitter output backpressure model.
static var split_backpressure := true
## (--belt-v2-split-equiv=on|off, Experimental, default on) packed/steady splitter equivalence flow tracking.
static var split_equiv := true
## (--belt-v2-split-adaptive-verify=on|off, Experimental, default on) adaptive graduated splitter verification.
static var split_adaptive_verify := true
## (--belt-v2-split-local-correct=on|off, Experimental, default on) localized splitter/side corrections.
static var split_local_correct := true
## (--belt-v2-split-diag=on|off, Diagnostic, default off) deterministic splitter diagnostic telemetry.
static var split_diag := false
## (--belt-v2-fullread-ask-suppress=on|off, Experimental, default on) suppress redundant Level 5 full-read `bre` asks.
static var fullread_ask_suppress := true
## (--belt-v2-absent-place=on|off) an output read with an item of the engine's kind and stack within half a gap of one it
## crossed lately is that item under another id (a loader's provisional id): no send-back; off = track B's id-only rule
static var absent_place := true
## (M2 bus round, PROGRESS.md#belt-v2-m2-bus) the wire's bus fixes, one switch each (lines_v2_wire.h BUS_*); `bus_fix` is
## their mask. --belt-v2-sink-keep=on|off: a lane-out line's hold kept across the engine's rebuilds and a new one held
## till a read shows it moving (on, default; =off restores legacy behavior letting rebuilt/new lane-out lines drain).
static var sink_keep := true
## --belt-v2-relabel-line=on|off (off by default: fewer steps back, more item-ticks off on the bus): a read with the engine's
## places, kinds and stacks whose ids the engine has elsewhere on the same line takes them by swaps, nothing moves (off =
## refused, the ids' offset shifts the run, as the integration).
static var relabel_line := false
## --belt-v2-relabel-swap=on|off: a piece's relabel by the engine's swaps in order (off = through temporary ids, which a
## refused rename left on real items for good, as the integration; default on).
static var relabel_swap := true
## --belt-v2-read-rekind=on|off (bus round 5; default on, off = before): a read whose items stand at the engine's places (same count, every place
## equal) but carry other ids or kinds (a packed chain's order one or more items out) renames and re-kinds the engine's
## items in place instead of the shift by id that removed and re-added them (opening room the game hasn't); relabel-line
## and -swap need the kinds alike, this is for the reads where they differ.
static var read_rekind := true
## --belt-v2-temp-back=on|off (bus round 6; default on): a relabel through temporary ids whose last rename
## is refused gives the item its own id back; before, the temporary (provisional) id stayed and the next patch or read
## dropped that real item.
static var temp_back := true
## --belt-v2-rekind-shift=on|off|both (bus round 9; default on, off = before): a read whose items stand at the engine's places but
## whose ids the engine has k items further back on the same line in order renames the whole line by k (every item takes
## the id of the item k behind it), not only the read's piece in place (read-rekind).
static var rekind_shift := true
## --belt-v2-rekind-shift=both: the same also when the engine's ids are k items ahead
static var rekind_ahead := false
## --belt-v2-rekind-shift=best (bus round 10): k by vote, each read item against the engine's item at its place
static var rekind_best := false
## --belt-v2-shift-front=fill|keep|off (bus round 18; default fill, off = before): a read's shift backwards of a run holding the line's lead standing at
## its end leaves the items ahead of the read's own where they are (keep), and fills the room left with provisional items
## a read renames (fill); off = the whole run moved back, emptying the front, which then flowed while the game stood
static var shift_front := true
static var shift_fill := true
## --belt-v2-row-fates=on|since|off (bus round 20; off = before): a standing row whose front changed while the hold goes on
## (an output-limited side trickling) makes the items ahead of the new front cross by the row's tick (since: the tick after
## the row's `since`) instead of waiting for the input's next read
static var row_fates := false
static var row_fates_since := false
## --belt-v2-row-holds=front|off (bus round 22; front default, off = before): preserve open_holds across set_junctions,
## store front uid on row holds (end all open holds at `since` and open the new front's hold from `since` without
## hold_keep_any), keep matching front holds on OBS_READ even when gone==true, and batch apply_decisions replays per component.
static var row_holds := true
## --belt-v2-row-flow=adaptive|on|stand|free|off (default on, as the owner played 0.3.3): controls OBS_ROW holds on flowing splitters.
## adaptive = HOLD_OPEN only once confirmed standing (o.tick - since >= 24, or repeated front >= 24 ticks after last change); finite [o.tick, o.tick] on initial sighting, front change, or alternating within < 24 ticks;
## on = Wave 1 (3+ consecutive 6-tick changes -> finite [h_from, o.tick] + deferred HOLD_OPEN at o.tick + 7);
## stand = HOLD_OPEN only when confirmed standing (repeated front or o.tick - since >= 12), else finite [o.tick, o.tick];
## free = OBS_ROW only ends old holds, never opens HOLD_OPEN (rely on SplitSide::cross() + OBS_HELD + ABSENT_OUT);
## off = legacy BUS_ROW_HOLDS.
static var row_flow := true
## --belt-v2-names-leave=on|off (off by default = before; docs/SWITCHES.md has the numbers for and against): a packed run renamed by places: names that leave it at one end don't come back at the other, those places
## get unknown names
static var names_leave := false
## --belt-v2-shift-room=on|off (off by default = before; docs/SWITCHES.md has the numbers for and against): the room a read's shift backwards tears into a packed run is filled
static var shift_room := false
## --belt-v2-stand-fill=on|off (off by default = before; docs/SWITCHES.md): a belt read twice with the same items at the same
## places shows that the lane stood: the room ahead of them is filled
static var stand_fill := false
## --belt-v2-ring-far=on|off (on by default, off = 0.3.4; docs/SWITCHES.md): a full loop of belts is not moved as a whole by the
## distance of a name that is wrong, only the belt that was read is written
static var ring_far := true
static var row_flow_adaptive := false
static var row_flow_free := false
static var row_flow_stand := false
## --belt-v2-shift-packed=on|off (bus round 3; default on, off = before): decompose |d| >= GAP shifts on packed runs into
## whole-slot ID offset k + minimal phase residual r (|r| <= GAP/2), logging OUT_RELABEL when r == 0; cap physical
## packed shifts to <= 2*GAP.
static var shift_packed := true
## --belt-v2-no-stack=on|off (bus round 3; default on, off = before): guard refused-sendback put at pos=0 against occupied
## front (place < GAP) and clamp shift_span moved items against covered ahead/behind boundaries.
static var no_stack := true
## --belt-v2-packed-quiet=<n>|off (wave 2/3; default 48 in 1/256 tile, 0/off = disabled): suppress small sub-threshold
## phase shifts (|d| <= n or |r| <= n) on packed splitter-input / joined splitter-input bus chains (0 untch).
static var packed_quiet := 48
static var take_side := true
static var take_part := true
## (--belt-v2-take-order=old|game, old default = as before) game: a hand's item is chosen after the tick's belt walk, as the
## game does it; old: from the belt as it stood the tick before (an item that rolled in on the pick's tick is never the one taken)
static var take_order_game := false
## --belt-v2-put-side=on|off (off by default: right by the game, but no recording gained by it): a hand's put with no spot learned goes on the lane the game puts on
static var put_side := false
## --belt-v2-shift-quiet=<n>|off (alt/v2s-stS; default 8 in 1/256 tile, 0/off = before): a read whose items are all the
## engine's and all off by the same |d| <= n is not a shift (a sub-tick phase after a splitter hand-over).
static var shift_quiet := 0
## --belt-v2-wall-quiet=<n>|off (default 4 in 1/256 tile, 0/off = disabled): suppress tiny +1..n backward shifts
## when block 0 already rests at its stop wall (curve fixed(len) rounding); step_line() would walk them right back.
static var wall_quiet := 4
## --belt-v2-shift-no-overlap=on|off (default on): ignore covered-item anchors on the read piece inside shift_span and
## drop unshifted/stale items colliding within < GAP of shifted/added OUT_SHIFT targets.
static var shift_no_overlap := true
## (no switch any more) restore keep_move [0, L.length) +
## >= GAP/2 collision guard on OUT_WHOLE off-piece carries.
static var whole_carry_guard := true
## (no switch any more) cap interior non-loader END_SINK packed
## shifts far beyond normal travel (d < -max(4*GAP, 12*speed), all.front().place + d < 0, pi != front) without
## running try_packed() OUT_RELABEL on END_SINK; skip BUS_SHIFT_FRONT+FILL together only on unheld unobserved non-loader END_SINK.
static var sink_shift_cap := true
## (no switch any more) allow EV_SINK(mode=0)
## re-hold on non-loader END_SINK when a packed shift is an exact whole-slot backward shift (d >= GAP, d % GAP == 0,
## E.size() >= 2, R.size() == E.size(), matched shifted items) even with non-empty xs/ms (stop-go front shift).
static var sink_shift_rehold := true
## (no switch any more) free a held END_SINK SHAPE_LOADER line when
## a packed read on an interior piece shows block-0 items moving strictly forward.
static var sink_mid_free := true
## (--belt-v2-row-flow-bp=on|off, Experimental, default off, grad 0.3.4): on OBS_ROW with row_flow=on, suppress
## deferred o.tick + 7 HOLD_OPEN when all valid target outputs are verified free-flowing (default off: falsifier
## regressed place% +0.028 pp on bus-stand-v2).
static var row_flow_bp := false
## (no switch any more) enqueue lvl=5 ask when OUT_WHOLE /
## OUT_SHIFT empties or pulls items from an unread same-line piece Q not covered in the same batch.
static var cross_piece_ask := true
## (no switch any more) coalesce log_rewrites() per (tick, key)
## within a batch before emitting to st.rw.
static var rw_coalesce := false
## (no switch any more) prevent premature _inflight_asks erase on
## unverified pc, require t_pc > sent, preserve attempts across escalation, and emit lvl=5 on UID/pf/hash mismatch.
static var pc_escalate := true
## (no switch any more) track first-seen tick per unresolved
## PROV_TEMP UID; once persistent >= temp_ttl ticks, emit a deduplicated throttled lvl=5 ask for its holding piece.
static var temp_ttl := 240
## (no switch any more) allow observed_gap on over-capacity
## SHAPE_HIDDEN pieces (e.g. len=256 kind=4 lines carrying 20 items spaced 12..13) and preserve across rebuild/compose.
static var hidden_gap := true
## (no switch any more) bound isolated ew (OBS_WALL) front-UID
## transitions on non-loader END_SINK lines to a 1-slot EV_SINK(mode=2) budget instead of unbounded mode=1.
static var ew_budget := true
## (--belt-v2-creep-budget=on|off, Compatibility, default on): a lane leading out of the loaded belts that a read shows
## creeping (slower than half the belt's speed since the read before) goes only as far as that read shows; off = it runs free.
static var creep_budget := true
static var edge_names := true
## (no switch any more) in try_packed(), skip slots whose
## shift source src = q + k is already placed by R (rset) instead of minting duplicate temp_uid()s.
static var packed_no_dup := true
## (no switch any more) in handle_same_line_case_b(),
## preserve unread packed same-line neighbor item count via temp_uid() + lvl=5 ask when displaced < stolen.
static var same_line_keep := true
## (no switch any more) on closed loops (L.next_line == li),
## normalize shift deltas to shortest signed ring delta mod L.length and wrap shifted places mod L.length.
static var ring_wrap := true
## --belt-v2-row-mid=<percent>|on|off (v2s-frz; default 25; 0/off = before): an OBS_ROW naming a new front lets the old front cross that percent
## of the way from the row's `since` to the row's tick (on = 50) instead of right after `since`.
static var row_mid := 25
## --belt-v2-row-since-max=<ticks>|off (Compatibility, default 6; off/0 = before): a splitter row's `since` (when the old front was
## last seen) counts as at most this many ticks old, so a front the bridge hadn't read for a while doesn't let the belt run free.
static var row_since_max := 6
## --belt-v2-asks-each-job=on|off (Compatibility, default on; off = before): the lanes the engine wants read again are handed
## over with each finished job. Before, they could be taken only while the engine's thread was idle: with a big base in view
## that is almost never, so they piled up for minutes and then 10,000 were asked for in one frame. Only lanes in view
## (`ask_view`), at most ASKS_A_TAKE of them at a time: the rest is let go. Seven in ten were for belts nobody sees, and
## asking for them all cost the game 0.5 ms a tick without a gap fewer; a lane still wrong is wanted again.
static var asks_each_job := true
const ASKS_A_TAKE := 128
## The ground in view, in tiles (belt_items.gd, once a job); without an area every lane counts as in view.
var ask_view := Rect2()
## --belt-v2-capture-coalesce=<ticks>|off (v2-bus-frozen; default 24, off/0 = before): with --belt-v2-async a job with more
## plain jobs queued behind it leaves the drawing's capture to the next one while that one's capture still reaches back
## within <ticks> of the tables' tick (BeltLinesNative.set_capture_coalesce; at most the rewind window - 4). On the bus
## every job captured (about 40 ms, as much as its observing) and the worker fell further behind the game every second
## (the drawing up to 45 s late, standing at the engine's newest tick).
static var capture_coalesce := 24
## --belt-v2-fresh-reads=all|old (bus round 2; all the v2 default from round 3): a piece new to the engine read more than once in one update is made from
## its oldest read and the newer ones compared after it in tick order (old = only its newest read is kept, as before:
## an item crossing between two new pieces read a tick apart was lost or doubled while the bus loaded).
static var fresh_reads_all := true
## --belt-v2-load-reask=<ticks> (bus round 2, 0 = off, default): every piece made from a read (a load, a rebuild or a
## patch) is asked for once more that many ticks after that read, so an item that crossed between two new pieces read at
## different ticks, or a load-time error on a lane the bridge seldom reads again, is corrected by a whole read.
static var load_reask := 0
## --belt-v2-hold-max=<ticks> (bus round 2; 1800 default, v1's rule): an input hold that no row or `sh` renewed for that
## long ends (BeltLinesNative.set_hold_max).
static var hold_max := 1800
var prof_draw: Object = null  # (--belt-v2-prof-log) the drawing whose stats go in the [v2-prof] line
var _reask := {}  # key -> the tick its re-ask is due (load_reask)
## Keys asked by load_reask since the caller last cleared it (the fixture test answers these).
var reask_sent := {}
var _fresh_more := {}  # key -> [[tick, items], ..] (fresh_reads_all) a fresh piece's newer reads of this update
const BUS_FIX_NAMES := {"sink-keep": 1, "relabel-line": 2, "relabel-swap": 4, "read-rekind": 8, "temp-back": 16, "rekind-shift": 32, "rekind-ahead": 64, "rekind-best": 128, "shift-front": 256, "shift-fill": 512, "row-fates": 1024, "row-fates-since": 2048, "row-holds": 4096, "row-flow": 8192, "shift-packed": 16384, "no-stack": 32768, "row-flow-free": 65536, "row-flow-stand": 131072, "row-flow-adaptive": 262144, "row-hint-fronts": 524288, "row-teach": 1048576, "wall-rename": 2097152, "read-slip": 4194304, "names-leave": 8388608, "shift-far": 16777216, "shift-touch": 33554432, "shift-room": 67108864, "stand-fill": 134217728, "ring-far": 268435456}
const LOG_MSEC := 30000
## A lane asked for again (`bre`) at most once in this many ticks.
const ASK_TICKS := 60

# lane kinds (`lm`'s kind, belt_sim.gd)
const STRAIGHT := 1
const CURVE := 2
const UG_VISIBLE := 3
const UG_HIDDEN := 4
const SPLIT_IN := 5
const SPLIT_OUT := 6
const LOADER := 7
const OTHER := 8
# lines_v2.h
const END_DEAD := 0
const END_SINK := 1
const END_OBSERVED := 2
const END_SPLIT := 4
const END_SIDE := 5
const MODE_RULE := 0
const MODE_UNSURE := 1
const MODE_OBSERVED := 2
const SHAPE_STRAIGHT := 0
const SHAPE_CURVE := 1
const SHAPE_HIDDEN := 2
const SHAPE_SPLITTER := 3
const SHAPE_LOADER := 4
const SHAPE_OTHER := 5
# lines_v2_wire.h
const OBS_READ := 0
const OBS_WALL := 1
const OBS_CHECK := 2
const OBS_HINT := 3
const OBS_ROW := 4
const OBS_HELD := 5
const OUT_SAME := 0
const OUT_PORT := 1
const OUT_SHIFT := 2
const OUT_WHOLE := 3
const OUT_STALE := 4
const OUT_UNKNOWN := 5
const OUT_DIFFER := 6
const OUT_FATE := 7
const OUT_HOLD := 8
const OUT_RELABEL := 9
const OUT_BACK := 10

var eng: RefCounted = null
## C++ lane table, links, router, piece-record cache, unread & line cache (BeltLaneRouterNative).
var _rt: RefCounted = null
## Raised whenever the engine is made again (its line ids change).
var generation := 0
## The newest update's tick, and the bridge's square (fx, fy, fr in tiles; fr < 0 none yet).
var newest := -1
var square := Vector3(0.0, 0.0, -1.0)
var _sq_hist: Array = []  # [[k, Vector3(fx, fy, fr)], ...] ordered by tick k (--belt-v2-handover-sync)
## Bridge keys asked for again (`bre`) since the caller last took them (take_asks()).
var asks := PackedInt64Array()
## Bridge group ids asked for lossless HRUN decompression (`gre`) since caller last took them (take_gre_asks()).
var gre_asks := PackedInt64Array()
var _gre_asked := {}  # gid -> tick last asked
var counters := {
	"updates": 0, "compared": 0, "same": 0, "port": 0, "shift": 0, "whole": 0, "stale": 0, "unknown": 0,
	"checks": 0, "checks_differ": 0, "asked": 0, "gre_asked": 0, "events": 0, "rebuilds": 0, "demoted": 0, "ledger_breaks": 0,
	"lanes_v2": 0, "lanes_v1": 0, "lines": 0, "usec": 0, "usec_route": 0,
	"usec_engine": 0, "routes": 0, "usec_rb_gd": 0, "usec_rb_keep": 0, "usec_rb_after": 0, "async": 0,
	"sched_planned": 0, "sched_named": 0, "sched_missed": 0, "sched_unplanned": 0, "sched_dropped": 0,
	"usec_sched": 0, "usec_v1": 0, "usec_max": 0,
	"patches": 0, "patch_fallbacks": 0, "patch_miss": 0, "usec_patch_gd": 0, "usec_patch_j": 0, "usec_patch_prep": 0, "usec_patch_eng": 0, "patch_pieces": 0,
	"fate": 0, "hold": 0, "back": 0, "relabel": 0, "ie_puts": 0, "ie_takes": 0, "ie_takes_skip": 0, "pku_takes": 0, "pku_now": 0, "drop_standins": 0, "drop_named": 0, "drop_expired": 0, "junction_sides": 0, "junction_joins": 0,
	"ef_runs": 0, "ef_open": 0, "ef_open_held": 0, "ef_backs": 0, "ef_skip": 0,
	"hsw_records": 0, "hsw_swings": 0, "hsw_takes": 0, "hsw_puts": 0, "hsw_blocked": 0, "hsw_landed": 0, "hsw_gone": 0, "hsw_revoked": 0, "hsw_skipped": 0,
}
## Raised on every patch (lines_drawn()'s cache and the drawing's attach look at it beside `generation`).
var patch_gen := 0
## (M2 step 6) called with the keys told to the engine before it is patched (belt_items.gd gives the drawing their meta)
var meta_sink := Callable()
## The keys of the pieces the last patch changed (tests).
var patch_keys := PackedInt64Array()
var _asked := {}  # key -> tick asked
var _asked_pruned_k := -100000
## In-flight `bre` asks keyed by lane key -> { "sent": int, "attempts": int, "level": int, "topo": int }.
var _inflight_asks: Dictionary = {}
## Incremented whenever v2 topology changes (build/rebuild/patch) to invalidate stale in-flight asks.
var _ask_topo: int = 0
## Parallel levels (`1..5`) for the keys returned by the most recent `take_asks()` when `det_split and fullread_ask_suppress`.
var last_ask_levels := PackedInt64Array()
const MAX_ASK_RECOVERY_ATTEMPTS := 4
## Main-thread µs by step of process() (name -> µs, summed until belt_items.gd takes them with take_parts(): bi_v2p_<name>)
var _parts := {}


func _pt(name: String, t0: int) -> void:
	if Probing.on:
		_parts[name] = int(_parts.get(name, 0)) + Time.get_ticks_usec() - t0


func take_parts() -> Dictionary:
	var p := _parts
	_parts = {}
	return p
var _drawn_lines := PackedInt64Array()
var _drawn_key := []
var _lc_gen := []
var _slow_routes := 0  # (round 13) slow main-thread updates logged, at most 10
var _log_msec := -1
var _shutdown_logged := false
var _has_async := false
## (--belt-v2-async) The process frame belt_items.gd last drew v2 in: an update routed after it starts on the worker at
## once, one routed before it waits for that frame's kick() (the worker's capture never meets the frame's drawing).
var draw_frame := -1
var _async_breaks := 0
const SPOT_KEPT := 16
## (tests: belt_v2_fixture_test --sched-log) record drill puts/checks in C++ when on
var sched_log_on := false
const SRC_KIND_DRILL := 1
const SRC_KIND_BONUS := 6
const SCHED_SCALE := 16777216
const SRC_PUTS_KEPT := 4
const PROV := 2251799813685248  # 2^51 (lines_v2.h PROVISIONAL)
const PROV_DRILL := 1125899906842624  # 2^50: ours are a drill's
var last_rt_us := [0, 0, 0, 0, 0]  # (tests) the last C++ update: table, route, total
var _jn := false  # (M2) splitters and side-loads on v2 (junctions_mode; the engine has the rules)
var _ie_seen := {}  # "tick:uid" -> true: an `ie` / `pku` record already given to the engine (every record comes 3 times)
var _hand_seen := {}  # (--belt-v2-predict-takes) "kind:unit:tick:count" -> tick: hand records already read (each comes 3 times)
var _hand_count := {}  # (--belt-v2-predict-takes) inserter unit -> what its hand held at its last `ie` record
var drop_puts: Array = []  # Z drops' puts given to the engine since the caller last took them: [tick, item, key, place]
## (--belt-v2-drop-now) The Z drops' stand-ins not yet named by the bridge's put: [uid, item, lane key, put tick, msec made]
var drop_standins: Array = []
var _standin_n := 0
const DROP_STANDIN_MSEC := 1000  # (v1's DROP_LAND_WAIT_MSEC) a stand-in with no put in this long is taken off
const PROV_ZDROP := 281474976710656  # 2^48: a Z drop's stand-in (with PROV)
var _obs := PackedInt64Array()  # (route(): this update's observations)


static func read_flags(args: PackedStringArray) -> void:
	flags_read = true
	engine_v2 = true
	margin = 12.0
	window = 32
	log_on = true
	log_periodic = false
	prof_log = false
	sampler_path = ""
	hash_log_path = ""
	ring_seam = true
	tier_join = true
	debug_key = -1
	sink_quiet = 18
	shift_tail = true
	shift_keep = true
	snap_tick = true
	patch_mode = 1
	one_clock = true
	sink_stand = true
	async_on = true
	replay_sync = true
	lines_cache = true
	fill_on = true
	sink_first = true
	sink_first_held = true
	drain_on = true
	stand_hold = true
	stand_early = true
	quiet_redo = true
	quiet_after = 12
	shift_run = true
	ring_shift = 3
	drain_tier = true
	join_speed = true
	ug_join = Switches.on_in(args, "--belt-v2-ug-join", false)
	side_back = Switches.on_in(args, "--belt-v2-side-back", false)
	side_step = Switches.on_in(args, "--belt-v2-side-step", false)
	tier_limit = true
	hold_front = false
	hold_end_all = true
	hold_since = false
	hold_keep_pos = 32
	hold_keep_any = true
	gone_all = false
	gone_backdate = false
	cross_kept = false
	cross_date = false
	hold_keep_ticks = 0
	hold_trickle = false
	in_prio_game = true
	predict_takes = false
	edge_flow = true
	edge_log = false
	edge_sched = "async"
	ef_order_held = true
	ef_no_cap = true
	ef_hold_obs = false
	ef_handback_seed = true
	ef_sync_join = 0
	open_hold = true
	fate_past_hold = true
	fate_past_gone_only = false
	fate_past_one = true
	must_room = false
	sink_start_free = false
	sink_guess_backdate = true
	sink_guess_new = false
	sink_hold_rebuild = true
	sink_trace = ""
	put_backdate = true
	new_backdate = 12
	new_backdate_any = false
	backdate_batch = false
	scoped_replay = true
	pick_now = true
	drop_now = true
	drill_sched = true
	drill_unread_only = true
	sched_async = true
	sched_order = true
	hold_busy = true
	ie_async = true
	sync_async = true
	skip_empty = true
	worker_priority = -2
	scoped_relabel = true
	group_uids = 1
	scoped_junctions = true
	scoped_events = true
	scoped_order = true
	uid_absent = 1
	attach_idle = true
	attach_strict = true
	step_async = true
	count_budget_us = 3000
	lockfree_status = true
	pump_budget_us = 8000
	prep_budget_us = 0
	sched_flush = true
	drill_spot_learn = true
	drill_fix_place = true
	walk_fix = true
	junctions_mode = 0
	hints_on = true
	relabel_on = true
	whole_preserve = false
	sink_wall_hold = true
	sink_ext_hold = true
	sink_inherit = true
	sink_quiet_out = 7
	ie_mode = "all"
	hand_once = true
	outprio = "refined"
	evidence_mask = 15
	absent_place = true
	sink_keep = true
	relabel_line = false
	relabel_swap = true
	read_rekind = true
	temp_back = true
	rekind_shift = true
	rekind_ahead = false
	rekind_best = false
	shift_front = true
	shift_fill = true
	row_fates = false
	row_fates_since = false
	row_holds = true
	row_flow = true
	row_flow_adaptive = false
	row_flow_free = false
	row_flow_stand = false
	names_leave = false
	shift_room = false
	stand_fill = false
	ring_far = true
	shift_packed = true
	no_stack = true
	packed_quiet = 48
	take_side = true
	take_part = true
	take_order_game = false
	put_side = false
	shift_quiet = 0
	wall_quiet = 4
	shift_no_overlap = true
	whole_carry_guard = true
	sink_shift_cap = true
	sink_shift_rehold = true
	sink_mid_free = true
	row_flow_bp = false
	cross_piece_ask = true
	rw_coalesce = false
	pc_escalate = true
	temp_ttl = 240
	hidden_gap = true
	ew_budget = true
	creep_budget = true
	edge_names = true
	packed_no_dup = true
	same_line_keep = true
	ring_wrap = true
	row_mid = 25
	row_since_max = 6
	asks_each_job = true
	capture_coalesce = 24
	fresh_reads_all = true
	load_reask = 0
	hold_max = 1800
	stopped_v2 = true
	spoil_v2 = true
	lane_splitter_v2 = true
	linked_belt_v2 = true
	det_split = Switches.on_in(args, "--belt-v2-det-split", true)
	split_state_recon = Switches.on_in(args, "--belt-v2-split-state-recon", true)
	split_backpressure = Switches.on_in(args, "--belt-v2-split-backpressure", true)
	split_equiv = Switches.on_in(args, "--belt-v2-split-equiv", true)
	split_adaptive_verify = Switches.on_in(args, "--belt-v2-split-adaptive-verify", true)
	split_local_correct = Switches.on_in(args, "--belt-v2-split-local-correct", true)
	split_diag = Switches.on_in(args, "--belt-v2-split-diag", false)
	fullread_ask_suppress = Switches.on_in(args, "--belt-v2-fullread-ask-suppress", true)
	for a in args:
		if a == "--belt-engine=v2":
			engine_v2 = true
		elif a == "--belt-engine=v1":
			engine_v2 = false
		elif a.begins_with("--belt-v2-hold-max="):
			hold_max = maxi(1, a.get_slice("=", 1).to_int())
		elif a.begins_with("--belt-v2-load-reask="):
			load_reask = maxi(0, a.get_slice("=", 1).to_int())
		elif a.begins_with("--belt-v2-fresh-reads="):
			fresh_reads_all = a.get_slice("=", 1) != "old" and a.get_slice("=", 1) != "newest"
		elif a.begins_with("--belt-v2-sink-keep="):
			_bus_flag("sink-keep", a.get_slice("=", 1) != "off")
		elif a.begins_with("--belt-v2-relabel-line="):
			_bus_flag("relabel-line", a.get_slice("=", 1) != "off")
		elif a.begins_with("--belt-v2-relabel-swap="):
			_bus_flag("relabel-swap", a.get_slice("=", 1) != "off")
		elif a.begins_with("--belt-v2-temp-back="):
			_bus_flag("temp-back", a.get_slice("=", 1) != "off")
		elif a.begins_with("--belt-v2-rekind-shift="):
			_bus_flag("rekind-shift", a.get_slice("=", 1) != "off")
			_bus_flag("rekind-ahead", a.get_slice("=", 1) == "both")
			_bus_flag("rekind-best", a.get_slice("=", 1) == "best")
		elif a.begins_with("--belt-v2-row-fates="):
			_bus_flag("row-fates", a.get_slice("=", 1) != "off")
			_bus_flag("row-fates-since", a.get_slice("=", 1) == "since")
		elif a.begins_with("--belt-v2-row-holds="):
			_bus_flag("row-holds", a.get_slice("=", 1) != "off")
		elif a.begins_with("--belt-v2-row-flow="):
			var rfv := a.get_slice("=", 1)
			_bus_flag("row-flow", rfv != "off")
			_bus_flag("row-flow-adaptive", rfv == "adaptive")
			_bus_flag("row-flow-free", rfv == "free")
			_bus_flag("row-flow-stand", rfv == "stand")
		elif a.begins_with("--belt-v2-names-leave="):
			_bus_flag("names-leave", a.get_slice("=", 1) == "on")
		elif a.begins_with("--belt-v2-shift-room="):
			_bus_flag("shift-room", a.get_slice("=", 1) == "on")
		elif a.begins_with("--belt-v2-stand-fill="):
			_bus_flag("stand-fill", a.get_slice("=", 1) == "on")
		elif a.begins_with("--belt-v2-ring-far="):
			_bus_flag("ring-far", a.get_slice("=", 1) != "off")
		elif a.begins_with("--belt-v2-shift-packed="):
			_bus_flag("shift-packed", a.get_slice("=", 1) != "off")
		elif a.begins_with("--belt-v2-no-stack="):
			_bus_flag("no-stack", a.get_slice("=", 1) != "off")
		elif a.begins_with("--belt-v2-packed-quiet="):
			var pqv := a.get_slice("=", 1)
			packed_quiet = 0 if pqv == "off" else maxi(0, pqv.to_int())
		elif a.begins_with("--belt-v2-sink-start-free="):
			sink_start_free = a.get_slice("=", 1) == "on"
		elif a.begins_with("--belt-v2-sink-guess-backdate="):
			sink_guess_backdate = a.get_slice("=", 1) != "off"
		elif a.begins_with("--belt-v2-sink-guess-new="):
			sink_guess_new = a.get_slice("=", 1) == "on"
		elif a.begins_with("--belt-v2-sink-hold-rebuild="):
			sink_hold_rebuild = a.get_slice("=", 1) != "off"
		elif a.begins_with("--belt-v2-sink-trace="):
			sink_trace = a.substr(a.find("=") + 1)
		elif a.begins_with("--belt-v2-must-room="):
			must_room = a.get_slice("=", 1) == "on"
		elif a.begins_with("--belt-v2-shift-quiet="):
			var sqv := a.get_slice("=", 1)
			shift_quiet = 0 if sqv == "off" else maxi(0, sqv.to_int())
		elif a.begins_with("--belt-v2-wall-quiet="):
			var wqv := a.get_slice("=", 1)
			wall_quiet = 0 if wqv == "off" else maxi(0, wqv.to_int())
		elif a.begins_with("--belt-v2-shift-no-overlap="):
			shift_no_overlap = a.get_slice("=", 1) != "off"
		elif a.begins_with("--belt-v2-capture-coalesce="):
			var ccv := a.get_slice("=", 1)
			capture_coalesce = 0 if ccv == "off" or ccv == "old" else maxi(0, ccv.to_int())
		elif a.begins_with("--belt-v2-row-mid="):
			var rmv := a.get_slice("=", 1)
			row_mid = 0 if rmv == "off" else (50 if rmv == "on" else clampi(rmv.to_int(), 0, 100))
		elif a.begins_with("--belt-v2-row-since-max="):
			row_since_max = maxi(0, a.get_slice("=", 1).to_int())  # (off: 0)
		elif a.begins_with("--belt-v2-asks-each-job="):
			asks_each_job = a.get_slice("=", 1) != "off"
		elif a.begins_with("--belt-v2-shift-front="):
			_bus_flag("shift-front", a.get_slice("=", 1) != "off")
			_bus_flag("shift-fill", a.get_slice("=", 1) == "fill")
		elif a.begins_with("--belt-v2-read-rekind="):
			_bus_flag("read-rekind", a.get_slice("=", 1) != "off")
		elif a.begins_with("--belt-v2-margin="):
			margin = maxf(0.0, a.get_slice("=", 1).to_float())
		elif a.begins_with("--belt-v2-window="):
			window = clampi(a.get_slice("=", 1).to_int(), 0, 256)
		elif a == "--belt-v2-log=off":
			log_on = false
		elif a == "--belt-v2-log-periodic=on":
			log_periodic = true
		elif a == "--belt-v2-log-periodic=off":
			log_periodic = false
		elif a.begins_with("--belt-v2-hash-log="):
			hash_log_path = a.get_slice("=", 1)
		elif a.begins_with("--belt-v2-sampler="):
			sampler_path = a.get_slice("=", 1)
		elif a == "--belt-v2-prof-log=on":
			prof_log = true
		elif a == "--belt-v2-ring-seam=off":
			ring_seam = false
		elif a == "--belt-v2-ring-seam=on":
			ring_seam = true
		elif a == "--belt-v2-tier-join=off":
			tier_join = false
		elif a == "--belt-v2-tier-join=on":
			tier_join = true
		elif a == "--belt-v2-shift=block":
			shift_tail = false
		elif a == "--belt-v2-shift=tail":
			shift_tail = true
		elif a == "--belt-v2-clock=margin":
			one_clock = false
		elif a == "--belt-v2-clock=one":
			one_clock = true
		elif a == "--belt-v2-snap=now":
			snap_tick = false
		elif a == "--belt-v2-snap=tick":
			snap_tick = true
		elif a == "--belt-v2-shift-keep=off":
			shift_keep = false
		elif a == "--belt-v2-shift-keep=on":
			shift_keep = true
		elif a == "--belt-v2-sink-stand=off":
			sink_stand = false
		elif a == "--belt-v2-sink-stand=on":
			sink_stand = true
		elif a == "--belt-v2-drill-puts=reads":
			drill_sched = false
		elif a == "--belt-v2-drill-puts=all":
			drill_sched = true
			drill_unread_only = false
		elif a == "--belt-v2-ie-async=on" or a == "--belt-v2-ie-async=off":
			ie_async = a.ends_with("=on")
		elif a == "--belt-v2-uid-absent=scan":
			uid_absent = 0
		elif a == "--belt-v2-uid-absent=skip":
			uid_absent = 1
		elif a == "--belt-v2-uid-absent=verify":
			uid_absent = 2
		elif a == "--belt-v2-scoped-order=on" or a == "--belt-v2-scoped-order=off":
			scoped_order = a.ends_with("=on")
		elif a == "--belt-v2-scoped-events=on" or a == "--belt-v2-scoped-events=off":
			scoped_events = a.ends_with("=on")
		elif a == "--belt-v2-scoped-junctions=on" or a == "--belt-v2-scoped-junctions=off":
			scoped_junctions = a.ends_with("=on")
		elif a == "--belt-v2-scoped-relabel=on" or a == "--belt-v2-scoped-relabel=off":
			scoped_relabel = a.ends_with("=on")
		elif a.begins_with("--belt-v2-group-uids="):
			group_uids = {"on": 1, "off": 0, "verify": 2}.get(a.get_slice("=", 1), 1)
		elif a == "--belt-v2-worker-priority=low" or a == "--belt-v2-worker-priority=normal":
			worker_priority = -2 if a.ends_with("=low") else 0
		elif a == "--belt-v2-skip-empty=on" or a == "--belt-v2-skip-empty=off":
			skip_empty = a.ends_with("=on")
		elif a == "--belt-v2-count-slice=off":
			count_budget_us = 0
		elif a.begins_with("--belt-v2-count-slice="):
			count_budget_us = int(float(a.substr(22)) * 1000.0)
		elif a == "--belt-v2-step-async=on" or a == "--belt-v2-step-async=off":
			step_async = a.ends_with("=on")
		elif a == "--belt-v2-lockfree-status=on" or a == "--belt-v2-lockfree-status=off":
			lockfree_status = a.ends_with("=on")
		elif a == "--belt-v2-attach-strict=on" or a == "--belt-v2-attach-strict=off":
			attach_strict = a.ends_with("=on")
		elif a == "--belt-v2-attach-idle=on" or a == "--belt-v2-attach-idle=off":
			attach_idle = a.ends_with("=on")
		elif a == "--belt-v2-prep-budget=off":
			prep_budget_us = 0
		elif a.begins_with("--belt-v2-prep-budget="):
			prep_budget_us = int(maxf(0.0, float(a.get_slice("=", 1))) * 1000.0)
		elif a == "--belt-v2-pump-budget=off":
			pump_budget_us = 0
		elif a.begins_with("--belt-v2-pump-budget="):
			pump_budget_us = int(maxf(0.0, float(a.get_slice("=", 1))) * 1000.0)
		elif a == "--belt-v2-sched-flush=on" or a == "--belt-v2-sched-flush=off":
			sched_flush = a.ends_with("=on")
		elif a == "--belt-v2-sync-async=on" or a == "--belt-v2-sync-async=off":
			sync_async = a.ends_with("=on")
		elif a == "--belt-v2-hold-busy=on" or a == "--belt-v2-hold-busy=off":
			hold_busy = a.ends_with("=on")
		elif a == "--belt-v2-sched-async=on" or a == "--belt-v2-sched-async=off":
			sched_async = a.ends_with("=on")
		elif a == "--belt-v2-sched-order=on" or a == "--belt-v2-sched-order=off":
			sched_order = a.ends_with("=on")
		elif a == "--belt-v2-drill-spot=bridge":
			drill_spot_learn = false
		elif a == "--belt-v2-drill-spot=learn":
			drill_spot_learn = true
		elif a == "--belt-v2-drill-fix=rename":
			drill_fix_place = false
		elif a == "--belt-v2-drill-fix=place":
			drill_fix_place = true
		elif a == "--belt-v2-walk-fix=on" or a == "--belt-v2-walk-fix=off":
			walk_fix = a.ends_with("=on")
		elif a == "--belt-v2-junctions=on":
			junctions_mode = 1
		elif a == "--belt-v2-junctions=off":
			junctions_mode = 2
		elif a == "--belt-v2-junctions=auto":
			junctions_mode = 0
		elif a.begins_with("--belt-v2-outprio="):
			outprio = a.get_slice("=", 1)
		elif a.begins_with("--belt-v2-evidence="):
			evidence_mask = int(a.get_slice("=", 1))
		elif a == "--belt-v2-absent-place=off":
			absent_place = false
		elif a == "--belt-v2-absent-place=on":
			absent_place = true
		elif a == "--belt-v2-hints=off":
			hints_on = false
		elif a == "--belt-v2-hints=on":
			hints_on = true
		elif a == "--belt-v2-relabel=off":
			relabel_on = false
		elif a == "--belt-v2-relabel=on":
			relabel_on = true
		elif a == "--belt-v2-whole-preserve=off":
			whole_preserve = false
		elif a == "--belt-v2-whole-preserve=on":
			whole_preserve = true
		elif a == "--belt-v2-sink-wall=off":
			sink_wall_hold = false
		elif a == "--belt-v2-sink-wall=on":
			sink_wall_hold = true
		elif a == "--belt-v2-sink-ext-hold=off":
			sink_ext_hold = false
		elif a == "--belt-v2-sink-ext-hold=on":
			sink_ext_hold = true
		elif a == "--belt-v2-sink-inherit=off":
			sink_inherit = false
		elif a == "--belt-v2-sink-inherit=on":
			sink_inherit = true
		elif a.begins_with("--belt-v2-sink-quiet-out="):
			sink_quiet_out = clampi(a.get_slice("=", 1).to_int(), 0, 120)
		elif a == "--belt-v2-ie=zdrop" or a == "--belt-v2-ie=all" or a == "--belt-v2-ie=off":
			ie_mode = a.get_slice("=", 1)
		elif a == "--belt-v2-hand-puts=once" or a == "--belt-v2-hand-puts=plain":
			hand_once = a.ends_with("once")

		elif a == "--belt-v2-drill-puts=unread":
			drill_sched = true
			drill_unread_only = true
		elif a == "--belt-v2-stand-hold=off":
			stand_hold = false
		elif a == "--belt-v2-stand-hold=on":
			stand_hold = true
		elif a == "--belt-v2-stand-early=off":
			stand_early = false
		elif a == "--belt-v2-stand-early=on":
			stand_early = true
		elif a == "--belt-v2-quiet-redo=off":
			quiet_redo = false
		elif a == "--belt-v2-quiet-redo=on":
			quiet_redo = true
		elif a == "--belt-v2-drain-tier=off":
			drain_tier = false
		elif a == "--belt-v2-drain-tier=on":
			drain_tier = true
		elif a == "--belt-v2-join-speed=off" or a == "--belt-v2-join-speed=on":
			join_speed = a.ends_with("=on")
		elif a == "--belt-v2-hold-front=on":
			hold_front = true
		elif a == "--belt-v2-hold-front=off":
			hold_front = false
		elif a == "--belt-v2-hold-end=all":
			hold_end_all = true
		elif a == "--belt-v2-hold-end=newest":
			hold_end_all = false
		elif a == "--belt-v2-hold-since=on":
			hold_since = true
		elif a == "--belt-v2-hold-since=off":
			hold_since = false
		elif a == "--belt-v2-hold-keep-any=on":
			hold_keep_any = true
		elif a == "--belt-v2-hold-keep-any=off":
			hold_keep_any = false
		elif a.begins_with("--belt-v2-hold-keep-ticks="):
			hold_keep_ticks = maxi(0, a.get_slice("=", 1).to_int())
		elif a == "--belt-v2-fate-past-hold=on":
			fate_past_hold = true
			fate_past_one = false
			fate_past_gone_only = false
		elif a == "--belt-v2-fate-past-hold=one":
			fate_past_hold = true
			fate_past_one = true
			fate_past_gone_only = false
		elif a == "--belt-v2-fate-past-hold=gone":
			fate_past_hold = true
			fate_past_one = false
			fate_past_gone_only = true
		elif a == "--belt-v2-fate-past-hold=off":
			fate_past_hold = false
			fate_past_one = false
			fate_past_gone_only = false
		elif a == "--belt-v2-hold-trickle=on":
			hold_trickle = true
		elif a == "--belt-v2-hold-trickle=off":
			hold_trickle = false
		elif a == "--belt-v2-in-prio=game":
			in_prio_game = true
		elif a == "--belt-v2-in-prio=old":
			in_prio_game = false
		elif a == "--belt-v2-pick-now=on":
			pick_now = true
		elif a == "--belt-v2-pick-now=off":
			pick_now = false
		elif a == "--belt-v2-drop-now=on":
			drop_now = true
		elif a == "--belt-v2-drop-now=off":
			drop_now = false
		elif a == "--belt-v2-take-order=game" or a == "--belt-v2-take-order=old":
			take_order_game = a.ends_with("=game")
		elif a.begins_with("--belt-v2-put-side="):
			put_side = a.get_slice("=", 1) == "on"
		elif a == "--belt-v2-predict-takes=on":
			predict_takes = true
		elif a == "--belt-v2-predict-takes=off":
			predict_takes = false
		elif a == "--belt-v2-edge-flow" or a == "--belt-v2-edge-flow=on":
			edge_flow = true
		elif a == "--belt-v2-edge-flow=off":
			edge_flow = false
		elif a == "--belt-v2-edge-flow-log=on":
			edge_log = true
		elif a == "--belt-v2-open-hold" or a == "--belt-v2-open-hold=on":
			open_hold = true
		elif a == "--belt-v2-open-hold=off":
			open_hold = false
		elif a.begins_with("--belt-v2-edge-flow-sched="):
			edge_sched = a.substr(a.find("=") + 1)
		elif a == "--belt-v2-ef-order-held" or a == "--belt-v2-ef-order-held=on":
			ef_order_held = true
		elif a == "--belt-v2-ef-order-held=off":
			ef_order_held = false
		elif a == "--belt-v2-ef-no-cap" or a == "--belt-v2-ef-no-cap=on":
			ef_no_cap = true
		elif a == "--belt-v2-ef-no-cap=off":
			ef_no_cap = false
		elif a == "--belt-v2-ef-hold-obs" or a == "--belt-v2-ef-hold-obs=on":
			ef_hold_obs = true
		elif a == "--belt-v2-ef-hold-obs=off":
			ef_hold_obs = false
		elif a.begins_with("--belt-v2-ef-sync-join="):
			var jsv := a.get_slice("=", 1)
			ef_sync_join = 0 if jsv == "off" else maxi(0, jsv.to_int())
		elif a == "--belt-v2-gone-backdate=on":
			gone_backdate = true
		elif a == "--belt-v2-gone-backdate=off":
			gone_backdate = false
		elif a == "--belt-v2-cross-kept=on" or a == "--belt-v2-cross-kept=off":
			cross_kept = a.ends_with("=on")
		elif a == "--belt-v2-cross-date=on" or a == "--belt-v2-cross-date=off":
			cross_date = a.ends_with("=on")
		elif a == "--belt-v2-gone-all=on":
			gone_all = true
		elif a == "--belt-v2-gone-all=off":
			gone_all = false
		elif a.begins_with("--belt-v2-hold-keep-pos="):
			hold_keep_pos = maxi(0, a.get_slice("=", 1).to_int())
		elif a == "--belt-v2-tier-limit=old":
			tier_limit = false
		elif a == "--belt-v2-tier-limit=on":
			tier_limit = true
		elif a == "--belt-v2-put-backdate=off":
			put_backdate = false
		elif a == "--belt-v2-put-backdate=on":
			put_backdate = true
		elif a == "--belt-v2-scoped-replay=on" or a == "--belt-v2-scoped-replay=off":
			scoped_replay = a.ends_with("=on")
		elif a == "--belt-v2-backdate-batch=on" or a == "--belt-v2-backdate-batch=off":
			backdate_batch = a.ends_with("=on")
		elif a == "--belt-v2-new-backdate-only=new" or a == "--belt-v2-new-backdate-only=any":
			new_backdate_any = a.ends_with("=any")
		elif a == "--belt-v2-new-backdate=off":
			new_backdate = 0
		elif a.begins_with("--belt-v2-new-backdate=") and a.get_slice("=", 1).is_valid_int():
			new_backdate = maxi(0, int(a.get_slice("=", 1)))
		elif a == "--belt-v2-drain=end":
			drain_on = false
		elif a == "--belt-v2-drain=game":
			drain_on = true
		elif a == "--belt-v2-sink-first=off":
			sink_first = false
			sink_first_held = false
		elif a == "--belt-v2-sink-first=on":
			sink_first = true
			sink_first_held = false
		elif a == "--belt-v2-sink-first=held":
			sink_first = true
			sink_first_held = true
		elif a == "--belt-v2-patch=off":
			patch_mode = 0
		elif a == "--belt-v2-patch=on":
			patch_mode = 1
		elif a == "--belt-v2-patch=check":
			patch_mode = 2
		elif a == "--belt-v2-async=off":
			async_on = false
		elif a == "--belt-v2-replay-sync=on" or a == "--belt-v2-replay-sync=off":
			replay_sync = a.ends_with("=on")
		elif a == "--belt-v2-lines-cache=on" or a == "--belt-v2-lines-cache=off":
			lines_cache = a.ends_with("=on")
		elif a == "--belt-v2-snap-square=on" or a == "--belt-v2-snap-square=off":
			snap_square = a.ends_with("=on")
		elif a == "--belt-v2-handover-sync=on" or a == "--belt-v2-handover-sync=off":
			handover_sync = a.ends_with("=on")
		elif a == "--belt-v2-fill=off":
			fill_on = false
		elif a == "--belt-v2-fill=on":
			fill_on = true
		elif a == "--belt-v2-async=on":
			async_on = true
		elif a == "--belt-v2-shift-run=on":
			shift_run = true
		elif a == "--belt-v2-shift-run=off":
			shift_run = false
		elif a.begins_with("--belt-v2-ring-shift="):
			var rs_val: String = a.get_slice("=", 1)
			var rs_modes := ["tail", "run", "own", "both"]
			if rs_val == "off":
				shift_tail = false
				ring_shift = 0
			elif rs_modes.has(rs_val):
				ring_shift = rs_modes.find(rs_val)
			else:
				push_warning("belt-v2: unknown --belt-v2-ring-shift=%s (expected tail|run|own|both|off)" % rs_val)
		elif a == "--belt-v2-quiet-at=last":
			quiet_after = 0
		elif a.begins_with("--belt-v2-quiet-at="):
			quiet_after = maxi(0, a.get_slice("=", 1).to_int())
		elif a.begins_with("--belt-v2-sink-quiet="):
			sink_quiet = clampi(a.get_slice("=", 1).to_int(), 1, 120)
		elif a.begins_with("--belt-v2-debug-key="):
			debug_key = a.get_slice("=", 1).to_int()
		elif a.begins_with("--belt-v2-stopped="):
			stopped_v2 = a.get_slice("=", 1) != "v1"
		elif a.begins_with("--belt-v2-spoil="):
			spoil_v2 = a.get_slice("=", 1) != "off"
		elif a.begins_with("--belt-v2-lane-splitter="):
			lane_splitter_v2 = a.get_slice("=", 1) != "off"
		elif a.begins_with("--belt-v2-linked-belt="):
			linked_belt_v2 = a.get_slice("=", 1) != "off"
		elif a == "--belt-v2-row-flow-bp=on" or a == "--belt-v2-row-flow-bp=off":
			row_flow_bp = a.ends_with("=on")
		elif a == "--belt-v2-creep-budget=on" or a == "--belt-v2-creep-budget=off":
			creep_budget = a.ends_with("=on")


## Reads startup flags only if read_flags() has not yet run (so periodic callers do not overwrite live toggles).
static func read_flags_once(args: PackedStringArray) -> void:
	if not flags_read:
		read_flags(args)


## Whether v2 runs: --belt-engine=v2 (the default) and the native library loaded (without it v1 runs, said once).
static func wanted() -> bool:
	if not engine_v2:
		return false
	var missing := missing_native()
	if missing != "":
		push_warning("belt-v2: --belt-engine=v2 needs the native library (%s): v1 runs" % missing)
		return false
	return true


## The first class of `needs` that the native library loaded hasn't got, "" when they are all there.
static func missing_native(needs: Array = NATIVE_NEEDS) -> String:
	for needed: String in needs:
		if not ClassDB.class_exists(needed):
			return needed
	return ""


## Whether Belt v2 is active for `args` (default Switches.args()): true by default and with `--belt-engine=v2` (or `engine_v2`
## read as true without a later `--belt-engine=v1`) and the native library present; false with `--belt-engine=v1`.
static func v2_active_for(args: PackedStringArray = Switches.args()) -> bool:
	if not NativeLibrary.ensure() or missing_native() != "":
		return false
	var v2 := engine_v2
	for a: String in args:
		if a == "--belt-engine=v2":
			v2 = true
		elif a == "--belt-engine=v1":
			v2 = false
	return v2


## Single shared effective hand-forecast (`hp` / `hsw`) capability helper used by both
## `bridge.gd` hello construction and `belt_items.gd` (`Job.verify_hand` / `handle()`).
## Returns true when `--belt-verify-hand` is explicitly on OR (V2 active AND `--belt-verify-hand=off`
## not passed), and false for explicit `--belt-verify-hand=off`, V1 default, or unsupported peers.
## If `live_override` is a bool, it reflects a live debug-menu toggle overriding startup CLI flags.
static func effective_verify_hand(args: PackedStringArray = Switches.args(), peer_supported: bool = true, live_override: Variant = null) -> bool:
	if not peer_supported:
		return false
	if live_override is bool:
		return bool(live_override)
	var v2_active := v2_active_for(args)
	return Switches.on_in(args, "--belt-verify-hand", v2_active)


func _init() -> void:
	eng = ClassDB.instantiate(NATIVE_CLASS)
	_rt = ClassDB.instantiate("BeltLaneRouterNative")
	if _rt.has_method("set_stopped_v2"):
		_rt.call("set_stopped_v2", stopped_v2)
	if _rt.has_method("set_lane_splitter_v2"):
		_rt.call("set_lane_splitter_v2", lane_splitter_v2)
	if _rt.has_method("set_ug_join"):
		_rt.call("set_ug_join", ug_join)
	if _rt.has_method("set_linked_belt_v2"):
		_rt.call("set_linked_belt_v2", linked_belt_v2)
	_has_async = eng.has_method("observe_wire_async")
	if async_on and eng.has_method("set_defer"):
		# (an update starts on the worker at once: its capture only holds the drawing up if the frame's drawing comes
		# while it writes the tables; deferring it to after the drawing left the engine a frame behind the drawn clock)
		eng.call("set_defer", false)
	eng.call("set_window", window)
	if eng.has_method("set_patch"):
		eng.call("set_patch", patch_mode > 0)  # (static)
	if eng.has_method("set_ring_seam"):
		eng.call("set_ring_seam", ring_seam)  # (static: one rule for every engine)
		eng.call("set_tier_join", tier_join)
	if eng.has_method("set_fill_loaders"):
		eng.call("set_fill_loaders", fill_on)
	if eng.has_method("set_skip_empty"):
		eng.call("set_skip_empty", skip_empty)
	if eng.has_method("set_uid_absent"):
		eng.call("set_uid_absent", uid_absent)
	if eng.has_method("set_scoped_order"):
		eng.call("set_scoped_order", scoped_order)
	if eng.has_method("set_scoped_events"):
		eng.call("set_scoped_events", scoped_events)
	if eng.has_method("set_take_after_walk"):
		eng.call("set_take_after_walk", take_order_game)
	if eng.has_method("set_sched_order"):
		eng.call("set_sched_order", sched_order)

	if eng.has_method("set_scoped_junctions"):
		eng.call("set_scoped_junctions", scoped_junctions)
	if eng.has_method("set_scoped_relabel"):
		eng.call("set_scoped_relabel", scoped_relabel)
	if eng.has_method("set_group_uids"):
		eng.call("set_group_uids", group_uids)
	if eng.has_method("set_worker_priority"):
		eng.call("set_worker_priority", worker_priority)
	if hash_log_path != "" and eng.has_method("set_hash_log"):
		eng.call("set_hash_log", hash_log_path)
	if sampler_path != "" and eng.has_method("set_sampler"):
		eng.call("set_sampler", sampler_path)
	if eng.has_method("set_capture_coalesce"):
		eng.call("set_capture_coalesce", capture_coalesce)
	if eng.has_method("set_drain_loaders"):
		eng.call("set_drain_loaders", drain_on)
	if eng.has_method("set_sink_wall_hold"):
		eng.call("set_sink_wall_hold", sink_wall_hold)
	if eng.has_method("set_sink_ext_hold"):
		eng.call("set_sink_ext_hold", sink_ext_hold)
	if eng.has_method("set_drain_tier"):
		eng.call("set_drain_tier", drain_tier)
	if eng.has_method("set_join_speed"):
		eng.call("set_join_speed", join_speed)
	if eng.has_method("set_side_back"):
		eng.call("set_side_back", side_back)
		eng.call("set_side_step", side_step)
	if eng.has_method("set_tier_join_free"):
		eng.call("set_tier_join_free", tier_limit)
	if eng.has_method("set_hold_front"):
		eng.call("set_hold_front", hold_front)
	if eng.has_method("set_hold_end_all"):
		eng.call("set_hold_end_all", hold_end_all)
	if eng.has_method("set_hold_since"):
		eng.call("set_hold_since", hold_since)
	if eng.has_method("set_hold_keep_pos"):
		eng.call("set_hold_keep_pos", hold_keep_pos)
	if eng.has_method("set_hold_keep_any"):
		eng.call("set_hold_keep_any", hold_keep_any)
	if eng.has_method("set_hold_keep_ticks"):
		eng.call("set_hold_keep_ticks", hold_keep_ticks)
	if eng.has_method("set_fate_past_hold"):
		eng.call("set_fate_past_hold", fate_past_hold)
	if eng.has_method("set_sink_start_free"):
		eng.call("set_sink_start_free", sink_start_free)
	if eng.has_method("set_sink_guess_backdate"):
		eng.call("set_sink_guess_backdate", sink_guess_backdate)
	if eng.has_method("set_sink_guess_new"):
		eng.call("set_sink_guess_new", sink_guess_new)
	if eng.has_method("set_sink_hold_rebuild"):
		eng.call("set_sink_hold_rebuild", sink_hold_rebuild)
	if eng.has_method("set_sink_trace") and sink_trace != "":
		eng.call("set_sink_trace", sink_trace)
	if eng.has_method("set_must_room"):
		eng.call("set_must_room", must_room)
	if eng.has_method("set_fate_past_one"):
		eng.call("set_fate_past_one", fate_past_one)
	if eng.has_method("set_fate_past_gone_only"):
		eng.call("set_fate_past_gone_only", fate_past_gone_only)
	if eng.has_method("set_hold_trickle"):
		eng.call("set_hold_trickle", hold_trickle)
	if eng.has_method("set_in_prio_game"):
		eng.call("set_in_prio_game", in_prio_game)
	if eng.has_method("set_gone_backdate"):
		eng.call("set_gone_backdate", gone_backdate)
	if eng.has_method("set_cross_kept"):
		eng.call("set_cross_kept", cross_kept)
	if eng.has_method("set_cross_date"):
		eng.call("set_cross_date", cross_date)
	if eng.has_method("set_gone_all"):
		eng.call("set_gone_all", gone_all)
	if eng.has_method("set_put_backdate"):
		eng.call("set_put_backdate", put_backdate)
	if eng.has_method("set_new_backdate"):
		eng.call("set_new_backdate", new_backdate)
	if eng.has_method("set_new_backdate_any"):
		eng.call("set_new_backdate_any", new_backdate_any)
	if eng.has_method("set_new_backdate_batch"):
		eng.call("set_new_backdate_batch", backdate_batch)
	if eng.has_method("set_scoped_replay"):
		eng.call("set_scoped_replay", scoped_replay)
	if eng.has_method("set_flush_jobs"):
		eng.call("set_flush_jobs", sched_flush)
	if eng.has_method("set_ef_no_cap"):
		eng.call("set_ef_no_cap", ef_no_cap)
	if eng.has_method("set_ef_handback_seed"):
		eng.call("set_ef_handback_seed", ef_handback_seed)
	if eng.has_method("set_lockfree_status"):
		eng.call("set_lockfree_status", lockfree_status)
	if eng.has_method("set_debug_key"):
		eng.call("set_debug_key", debug_key)
	if eng.has_method("set_sink_quiet"):
		eng.call("set_sink_quiet", sink_quiet)
		eng.call("set_shift_tail", shift_tail)
	if eng.has_method("set_sink_stand"):
		eng.call("set_sink_stand", sink_stand)
		eng.call("set_shift_keep", shift_keep)
	if eng.has_method("set_sink_first"):
		eng.call("set_sink_first", sink_first)
	if eng.has_method("set_sink_first_held"):
		eng.call("set_sink_first_held", sink_first_held)
	if eng.has_method("set_stand_hold"):
		eng.call("set_stand_hold", stand_hold)
	if eng.has_method("set_stand_early"):
		eng.call("set_stand_early", stand_early)
	if eng.has_method("set_quiet_redo"):
		eng.call("set_quiet_redo", quiet_redo)
	if eng.has_method("set_quiet_after"):
		eng.call("set_quiet_after", quiet_after)
	if eng.has_method("set_shift_run"):
		eng.call("set_shift_run", shift_run)
	if eng.has_method("set_ring_shift"):
		eng.call("set_ring_shift", ring_shift)
	_jn = junctions_mode == 1 or (junctions_mode == 0 and eng.has_method("engine_has_junctions") and bool(eng.call("engine_has_junctions")))
	if eng.has_method("set_junctions"):
		eng.call("set_hints", hints_on)
		eng.call("set_relabel", relabel_on)
		if eng.has_method("set_whole_preserve"):
			eng.call("set_whole_preserve", whole_preserve)
		eng.call("set_sink_quiet_out", sink_quiet_out)
	if eng.has_method("set_sink_inherit"):
		eng.call("set_sink_inherit", sink_inherit)
	if eng.has_method("set_evidence_mask"):
		eng.call("set_evidence_mask", evidence_mask)
	if hold_max != 1800 and eng.has_method("set_hold_max"):
		eng.call("set_hold_max", hold_max)
	if eng.has_method("set_absent_by_place"):
		eng.call("set_absent_by_place", absent_place)
	if eng.has_method("set_det_split"):
		eng.call("set_det_split", det_split)
	if eng.has_method("set_split_state_recon"):
		eng.call("set_split_state_recon", split_state_recon)
	if eng.has_method("set_split_backpressure"):
		eng.call("set_split_backpressure", split_backpressure)
	if eng.has_method("set_split_equiv"):
		eng.call("set_split_equiv", split_equiv)
	if eng.has_method("set_split_adaptive_verify"):
		eng.call("set_split_adaptive_verify", split_adaptive_verify)
	if eng.has_method("set_split_local_correct"):
		eng.call("set_split_local_correct", split_local_correct)
	if eng.has_method("set_split_diag"):
		eng.call("set_split_diag", split_diag)
	if eng.has_method("set_fullread_ask_suppress"):
		eng.call("set_fullread_ask_suppress", fullread_ask_suppress)
	if eng.has_method("set_outprio_simple"):
		eng.call("set_outprio_simple", outprio == "simple")
	if eng.has_method("set_bus_fix"):
		eng.call("set_bus_fix", bus_fix_mask())
	if eng.has_method("set_hsw_take_side"):
		eng.call("set_hsw_take_side", take_side)
		eng.call("set_hsw_put_side", put_side)
	if eng.has_method("set_hsw_take_part"):
		eng.call("set_hsw_take_part", take_part)
	if eng.has_method("set_packed_quiet"):
		eng.call("set_packed_quiet", packed_quiet)
	if eng.has_method("set_shift_quiet"):
		eng.call("set_shift_quiet", shift_quiet)
	if eng.has_method("set_wall_quiet"):
		eng.call("set_wall_quiet", wall_quiet)
	if eng.has_method("set_shift_no_overlap"):
		eng.call("set_shift_no_overlap", shift_no_overlap)
	if eng.has_method("set_whole_carry_guard"):
		eng.call("set_whole_carry_guard", whole_carry_guard)
	if eng.has_method("set_sink_shift_cap"):
		eng.call("set_sink_shift_cap", sink_shift_cap)
	if eng.has_method("set_sink_shift_rehold"):
		eng.call("set_sink_shift_rehold", sink_shift_rehold)
	if eng.has_method("set_sink_mid_free"):
		eng.call("set_sink_mid_free", sink_mid_free)
	if eng.has_method("set_row_flow_bp"):
		eng.call("set_row_flow_bp", row_flow_bp)
	if eng.has_method("set_cross_piece_ask"):
		eng.call("set_cross_piece_ask", cross_piece_ask)
	if eng.has_method("set_rw_coalesce"):
		eng.call("set_rw_coalesce", rw_coalesce)
	if eng.has_method("set_pc_escalate"):
		eng.call("set_pc_escalate", pc_escalate)
	if eng.has_method("set_temp_ttl"):
		eng.call("set_temp_ttl", temp_ttl)
	if eng.has_method("set_hidden_gap"):
		eng.call("set_hidden_gap", hidden_gap)
	if eng.has_method("set_ew_budget"):
		eng.call("set_ew_budget", ew_budget)
	if eng.has_method("set_creep_budget"):
		eng.call("set_creep_budget", creep_budget)
	if eng.has_method("set_edge_names"):
		eng.call("set_edge_names", edge_names)
	if eng.has_method("set_packed_no_dup"):
		eng.call("set_packed_no_dup", packed_no_dup)
	if eng.has_method("set_same_line_keep"):
		eng.call("set_same_line_keep", same_line_keep)
	if eng.has_method("set_ring_wrap"):
		eng.call("set_ring_wrap", ring_wrap)
	if eng.has_method("set_row_mid"):
		eng.call("set_row_mid", row_mid)
	if eng.has_method("set_row_since_max"):
		eng.call("set_row_since_max", row_since_max)
	if eng.has_method("set_asks_each_job"):
		eng.call("set_asks_each_job", asks_each_job)


## (M2 bus round) one bus switch by name, on or off
static func _bus_flag(name: String, on: bool) -> void:
	match name:
		"sink-keep":
			sink_keep = on
		"relabel-line":
			relabel_line = on
		"relabel-swap":
			relabel_swap = on
		"read-rekind":
			read_rekind = on
		"temp-back":
			temp_back = on
		"rekind-shift":
			rekind_shift = on
		"rekind-ahead":
			rekind_ahead = on
		"rekind-best":
			rekind_best = on
		"shift-front":
			shift_front = on
		"shift-fill":
			shift_fill = on
		"row-fates":
			row_fates = on
		"row-fates-since":
			row_fates_since = on
		"row-holds":
			row_holds = on
		"row-flow":
			row_flow = on
		"row-flow-adaptive":
			row_flow_adaptive = on
		"row-flow-free":
			row_flow_free = on
		"row-flow-stand":
			row_flow_stand = on
		"names-leave":
			names_leave = on
		"shift-room":
			shift_room = on
		"stand-fill":
			stand_fill = on
		"ring-far":
			ring_far = on
		"shift-packed":
			shift_packed = on
		"no-stack":
			no_stack = on


## The wire's bus-fix mask from the switches (lines_v2_wire.h BUS_*).
static func bus_fix_mask() -> int:
	var m := 0
	if sink_keep:
		m |= int(BUS_FIX_NAMES["sink-keep"])
	if relabel_line:
		m |= int(BUS_FIX_NAMES["relabel-line"])
	if relabel_swap:
		m |= int(BUS_FIX_NAMES["relabel-swap"])
	if read_rekind:
		m |= int(BUS_FIX_NAMES["read-rekind"])
	if temp_back:
		m |= int(BUS_FIX_NAMES["temp-back"])
	if rekind_shift:
		m |= int(BUS_FIX_NAMES["rekind-shift"])
	if rekind_ahead:
		m |= int(BUS_FIX_NAMES["rekind-ahead"])
	if rekind_best:
		m |= int(BUS_FIX_NAMES["rekind-best"])
	if shift_front:
		m |= int(BUS_FIX_NAMES["shift-front"])
	if shift_fill:
		m |= int(BUS_FIX_NAMES["shift-fill"])
	if row_fates:
		m |= int(BUS_FIX_NAMES["row-fates"])
	if row_fates_since:
		m |= int(BUS_FIX_NAMES["row-fates-since"])
	if row_holds:
		m |= int(BUS_FIX_NAMES["row-holds"])
	if row_flow:
		m |= int(BUS_FIX_NAMES["row-flow"])
	if row_flow_adaptive:
		m |= int(BUS_FIX_NAMES["row-flow-adaptive"])
	if row_flow_free:
		m |= int(BUS_FIX_NAMES["row-flow-free"])
	if row_flow_stand:
		m |= int(BUS_FIX_NAMES["row-flow-stand"])
	m |= int(BUS_FIX_NAMES["row-hint-fronts"])
	m |= int(BUS_FIX_NAMES["row-teach"])
	m |= int(BUS_FIX_NAMES["wall-rename"])
	m |= int(BUS_FIX_NAMES["read-slip"])
	if names_leave:
		m |= int(BUS_FIX_NAMES["names-leave"])
	if shift_room:
		m |= int(BUS_FIX_NAMES["shift-room"])
	if stand_fill:
		m |= int(BUS_FIX_NAMES["stand-fill"])
	if ring_far:
		m |= int(BUS_FIX_NAMES["ring-far"])
	m |= int(BUS_FIX_NAMES["shift-far"])
	m |= int(BUS_FIX_NAMES["shift-touch"])
	if shift_packed:
		m |= int(BUS_FIX_NAMES["shift-packed"])
	if no_stack:
		m |= int(BUS_FIX_NAMES["no-stack"])
	return m


## One update's parts (sharing `k`): v2 takes its lanes' records, v1 gets the parts without them (plus the lanes moved
## back to it). Returns v1's parts.
## (--belt-v2-hold-busy) Updates held while the engine's worker is busy, oldest first.
var _held: Array = []
var _held_ef: Array = []  # [tail_parts_ref, ef_msg] paired with _held entries (--belt-v2-ef-order-held)
var _ef_join_gen := -1
var _ef_join_tick := -1


## An update's parts through v2 (route_now), or held (--belt-v2-hold-busy: one that changes v2's lanes while the
## worker is busy, and every one after it); v1's parts of whatever was routed.
func route(parts: Array) -> Array:
	if not hold_busy or not _async():
		return route_now(parts)
	_held.append(parts)
	return pump()


## (--belt-v2-hold-busy) Held updates routed in order, up to the first that changes v2's lanes while the worker is
## busy (called every frame by belt_items.gd, and by route()); v1's parts of those routed.
func pump() -> Array:
	var out: Array = []
	var use_idle := sched_flush and eng.has_method("idle")
	if _sync_inflight:
		# (--belt-v2-sync-async) every update waits for the worker's lane-changing one and its results
		if (not bool(eng.call("idle"))) if use_idle else bool(eng.call("busy")):
			if not _held.is_empty():
				counters["held"] = int(counters.get("held", 0)) + 1
			return out
		_take_sync()
	var t0 := Time.get_ticks_usec()
	while not _held.is_empty():
		var parts_h: Array = _held[0]
		if _needs_idle(parts_h) and ((not bool(eng.call("idle"))) if use_idle else bool(eng.call("busy"))):
			counters["held"] = int(counters.get("held", 0)) + 1
			break
		if ef_hold_obs and sched_flush and eng.has_method("has_ef_pending") and bool(eng.call("has_ef_pending")):
			counters["held"] = int(counters.get("held", 0)) + 1
			counters["ef_held_obs"] = int(counters.get("ef_held_obs", 0)) + 1
			break
		if pump_budget_us > 0 and (_sync_inflight or Time.get_ticks_usec() - t0 > pump_budget_us):
			# (--belt-v2-pump-budget) the rest next frame: a lane-changing update just started on the worker (the
			# next route_now would wait for it) or this frame's share is used (the bus: 108 ms of held updates at once)
			counters["pump_sliced"] = int(counters.get("pump_sliced", 0)) + 1
			break
		if not _prep(parts_h):
			counters["prep_sliced"] = int(counters.get("prep_sliced", 0)) + 1
			break
		_held.pop_front()
		out.append_array(route_now(parts_h))
		if not _held_ef.is_empty() and is_same((_held_ef[0] as Array)[0], parts_h):
			var ef_batch: Array = []
			while not _held_ef.is_empty() and is_same((_held_ef[0] as Array)[0], parts_h):
				ef_batch.append((_held_ef.pop_front() as Array)[1] as Dictionary)
			_route_ef_batch(ef_batch)
	if _held.is_empty() and not _held_ef.is_empty():
		var ef_tail: Array = []
		while not _held_ef.is_empty():
			ef_tail.append((_held_ef.pop_front() as Array)[1] as Dictionary)
		_route_ef_batch(ef_tail)
	return out


func has_v2(key: int) -> bool:
	return bool(_rt.call("has_v2", key))


func v2_count() -> int:
	return int(_rt.call("v2_count"))


func v2_keys() -> PackedInt64Array:
	return _rt.call("v2_keys")


func has_v1(key: int) -> bool:
	return bool(_rt.call("has_v1", key))


func v1_count() -> int:
	return int(_rt.call("v1_count"))


func v1_keys() -> PackedInt64Array:
	return _rt.call("v1_keys")


func has_lane(key: int) -> bool:
	return bool(_rt.call("has_lane", key))


func lane_rec(key: int) -> PackedInt64Array:
	return _rt.call("lane_rec", key)


func lane_keys() -> PackedInt64Array:
	return _rt.call("lane_keys")


func lanes_count() -> int:
	return int(_rt.call("lane_count"))


func line_cache_size() -> int:
	return int(_rt.call("lc_size"))


func sched_spots() -> Dictionary:
	return eng.call("sched_spots_snapshot")


func get_sched_log() -> Array:
	return eng.call("take_sched_log")


## (--belt-v2-prep-budget) The held update currently being prepped ahead in C++.
var _prep_parts: Array = []


func _prep_reset() -> void:
	_prep_parts = []
	_rt.call("prep_reset")


func _prep(parts: Array) -> bool:
	if prep_budget_us <= 0 or debug_key >= 0:
		return true
	if not is_same(parts, _prep_parts):
		_prep_reset()
		_prep_parts = parts
	var done: bool = bool(_rt.call("prep_step", parts, prep_budget_us, _jn, walk_fix))
	if not done:
		return false
	if bool(_rt.call("prep_active")):
		counters["prepped"] = int(counters.get("prepped", 0)) + 1
	return true


## Whether route_now() would wait for the worker on these parts: read only in C++.
func _needs_idle(parts: Array) -> bool:
	if debug_key >= 0:
		return true
	if bool(_rt.call("prep_active")) and is_same(parts, _prep_parts):
		return true
	return bool(_rt.call("needs_idle", parts))


func route_now(parts: Array) -> Array:
	if ReplayHash.on:
		ReplayHash.given("bs%d" % parts.size(), [parts])
	if _sync_inflight:
		eng.call("wait")
		_take_sync()
	var t0 := Time.get_ticks_usec()
	var k := -1
	var sq_k := -1
	for m: Dictionary in parts:
		k = maxi(k, int(m.get("k", 0)))
		if m.has("fr"):
			square = Vector3(int(m.get("fx", 0)) / 256.0, int(m.get("fy", 0)) / 256.0, float(m.get("fr", 0)))
			sq_k = maxi(sq_k, int(m.get("k", k)))
	if sq_k >= 0 and square.z >= 0.0:
		if _sq_hist.is_empty():
			if sq_k > 0:
				_sq_hist.append([0, square])
			_sq_hist.append([sq_k, square])
		else:
			var last_k := int((_sq_hist.back() as Array)[0])
			if sq_k > last_k:
				_sq_hist.append([sq_k, square])
			elif sq_k == last_k:
				_sq_hist[_sq_hist.size() - 1] = [sq_k, square]
			else:
				var ins := _sq_hist.size()
				for hi in _sq_hist.size():
					var hk := int((_sq_hist[hi] as Array)[0])
					if hk == sq_k:
						_sq_hist[hi] = [sq_k, square]
						ins = -1
						break
					if hk > sq_k:
						ins = hi
						break
				if ins >= 0:
					_sq_hist.insert(ins, [sq_k, square])
			if _sq_hist.size() > 128:
				_sq_hist = _sq_hist.slice(_sq_hist.size() - 64)
	newest = maxi(newest, k)
	_clear_inflight_from_parts(parts)
	counters["updates"] += 1
	# 1-2. the lane table and the router in C++
	var trt := Time.get_ticks_usec()
	var prepped: bool = is_same(parts, _prep_parts) and bool(_rt.call("prep_active"))
	if not prepped and bool(_rt.call("prep_active")):
		_prep_reset()
	var topo: bool = bool(_rt.call("route_update", parts, _jn, walk_fix))
	_prep_parts = []
	var st: PackedInt64Array = _rt.call("last_stats")
	last_rt_us = [int(st[0]), int(st[1]), 0, Time.get_ticks_usec() - trt, 0, int(st[5]), int(st[6]), int(st[7])]
	counters["usec_rt"] = int(counters.get("usec_rt", 0)) + Time.get_ticks_usec() - trt
	Probing.add("v2_rt", trt)
	if topo:
		counters["routes"] += 1
		counters["lanes_v2"] = int(_rt.call("v2_count"))
		counters["lanes_v1"] = int(_rt.call("v1_count"))
		counters["demoted"] += int(_rt.call("demoted_count"))
	# 3. C++ collect + sched
	var v2_changed: bool = bool(_rt.call("v2_changed"))
	if stopped_v2 and eng.has_method("schedule_stops"):
		eng.call("schedule_stops", k, _rt, _async() and not v2_changed)
	var te := Time.get_ticks_usec()
	if drill_sched:
		var tsc := Time.get_ticks_usec()
		var sr: PackedInt64Array = eng.call("sched_parts", parts, k, _rt, sched_async and _async(),
			put_backdate, drill_unread_only, drill_fix_place, drill_spot_learn, sched_log_on)
		counters["sched_planned"] += int(sr[0])
		counters["sched_named"] += int(sr[1])
		counters["sched_missed"] += int(sr[2])
		counters["sched_unplanned"] += int(sr[3])
		counters["sched_dropped"] += int(sr[4])
		counters["usec_sched_tick"] = int(counters.get("usec_sched_tick", 0)) + int(sr[5])
		counters["usec_sched"] += Time.get_ticks_usec() - tsc
	if _async():
		_take_async(k)
		if not v2_changed and debug_key < 0 and int(_rt.call("unread_count")) == 0:
			eng.call("observe_wire_async", parts, k)
			if draw_frame == Engine.get_process_frames():
				eng.call("kick")
			counters["async"] += 1
			counters["usec_engine"] += Time.get_ticks_usec() - te
			var tv := Time.get_ticks_usec()
			var v1_async: Array = eng.call("parts_for_v1", parts, _rt, false)
			counters["usec_v1"] += Time.get_ticks_usec() - tv
			Probing.add("v2_v1parts", tv)
			Probing.add("v2_route_async", t0)
			counters["usec"] += Time.get_ticks_usec() - t0
			counters["usec_max"] = maxi(int(counters["usec_max"]), Time.get_ticks_usec() - t0)
			return v1_async
		if not v2_changed and debug_key < 0:
			# Even if unread lanes exist, only need sync if an unread lane got an sl read
			var tw0 := Time.get_ticks_usec()
			eng.call("wait")
			Probing.add("v2_wait", tw0)
			_take_async(k)
		else:
			var tw := Time.get_ticks_usec()
			eng.call("wait")
			Probing.add("v2_wait", tw)
			_take_async(k)
	var tcol := Time.get_ticks_usec()
	var unread_snap_hit: bool = bool(eng.call("collect_parts", parts, _rt, hints_on, fresh_reads_all))
	if unread_snap_hit:
		v2_changed = true
	counters["usec_collect"] = int(counters.get("usec_collect", 0)) + Time.get_ticks_usec() - tcol
	Probing.add("v2_collect", tcol)
	if not v2_changed and debug_key < 0 and _async():
		eng.call("observe_wire_async", parts, k)
		if draw_frame == Engine.get_process_frames():
			eng.call("kick")
		counters["async"] += 1
		counters["usec_engine"] += Time.get_ticks_usec() - te
		var tv_u := Time.get_ticks_usec()
		var v1_u: Array = eng.call("parts_for_v1", parts, _rt, false)
		counters["usec_v1"] += Time.get_ticks_usec() - tv_u
		Probing.add("v2_v1parts", tv_u)
		Probing.add("v2_route_async", t0)
		counters["usec"] += Time.get_ticks_usec() - t0
		counters["usec_max"] = maxi(int(counters["usec_max"]), Time.get_ticks_usec() - t0)
		return v1_u
	var dem_n := int(_rt.call("demoted_count"))
	if sync_async and hold_busy and _async() and v2_changed and dem_n == 0 and debug_key < 0 and patch_mode == 1 \
			and bool(_rt.call("pc_ok")) and eng.has_method("patch_async") and int(eng.call("line_count")) > 0:
		var pre_pushed := {}
		if meta_sink.is_valid():
			var pre_keys_a: PackedInt64Array = _rt.call("changed_keys")
			if not pre_keys_a.is_empty():
				meta_sink.call(Array(pre_keys_a))
				for pk: int in pre_keys_a:
					pre_pushed[pk] = true
		var tpa0 := Time.get_ticks_usec()
		var pr: Array = eng.call("run_patch_async", _rt, k, _jn, outprio == "observed", snap_tick, load_reask)
		var pkeys_a: PackedInt64Array = pr[0]
		patch_keys = pkeys_a
		if meta_sink.is_valid() and not pkeys_a.is_empty():
			var rem_a: Array = []
			for pk: int in pkeys_a:
				if not pre_pushed.has(pk):
					rem_a.append(pk)
			if not rem_a.is_empty():
				meta_sink.call(rem_a)
		if int(pr[3]) != 0:
			counters["junction_skips"] = int(counters.get("junction_skips", 0)) + 1
		else:
			counters["junction_sides"] = int(pr[2])
			counters["junction_joins"] = int(pr[1])
		_record_reasks(pr[4])
		_sync_inflight = true
		_sync_k = k
		counters["patches"] += 1
		counters["patch_pieces"] += pkeys_a.size()
		counters["sync_async"] = int(counters.get("sync_async", 0)) + 1
		patch_gen += 1
		_bump_ask_topo()
		Probing.add("v2_patch_async", tpa0)
		counters["usec_engine"] += Time.get_ticks_usec() - te
		var tva := Time.get_ticks_usec()
		var v1_sa: Array = eng.call("parts_for_v1", parts, _rt, false)
		counters["usec_v1"] += Time.get_ticks_usec() - tva
		Probing.add("v2_v1parts", tva)
		Probing.add("v2_route_sync", t0)
		counters["usec"] += Time.get_ticks_usec() - t0
		counters["usec_max"] = maxi(int(counters["usec_max"]), Time.get_ticks_usec() - t0)
		return v1_sa
	# 4. compare at their ticks; step to the update's tick
	var tob := Time.get_ticks_usec()
	var res_obs: PackedInt64Array = eng.call("observe_collected", k, debug_key < 0)
	counters["usec_observe"] = int(counters.get("usec_observe", 0)) + Time.get_ticks_usec() - tob
	if debug_key < 0:
		_apply_native_counts(res_obs, k, false)
	elif not res_obs.is_empty():
		_count(res_obs, k)
	Probing.add("v2_observe", tob)
	# 5. lanes moved back to v1: their meta and items captured before rebuild/patch removes them
	if dem_n > 0:
		eng.call("prepare_demote", _rt, k)
	# 6. v2 made again where its lanes changed
	var tpa := Time.get_ticks_usec()
	if v2_changed:
		var pre_pushed_s := {}
		if meta_sink.is_valid() and patch_mode == 1:
			var pre_keys_s: PackedInt64Array = _rt.call("changed_keys")
			if not pre_keys_s.is_empty():
				meta_sink.call(Array(pre_keys_s))
				for pk: int in pre_keys_s:
					pre_pushed_s[pk] = true
		var sr_sync: Array = eng.call("run_v2_sync", _rt, k, _jn, outprio == "observed", snap_tick, patch_mode, load_reask, debug_key)
		var did := int(sr_sync[0])
		counters["lines"] = int(sr_sync[1])
		var pkeys: PackedInt64Array = sr_sync[2]
		counters["patch_miss"] += int(sr_sync[3])
		if int(sr_sync[6]) != 0:
			counters["junction_skips"] = int(counters.get("junction_skips", 0)) + 1
		elif int(sr_sync[4]) >= 0:
			counters["junction_sides"] = int(sr_sync[5])
			counters["junction_joins"] = int(sr_sync[4])
		if int(sr_sync[7]) == 0:
			counters["ledger_breaks"] += 1
		_record_reasks(sr_sync[8])
		if did == 0:
			counters["rebuilds"] += 1
			generation += 1
			_drawn_key = []
			_bump_ask_topo()
		else:
			patch_keys = pkeys
			if meta_sink.is_valid() and not pkeys.is_empty():
				var rem_s: Array = []
				for pk: int in pkeys:
					if not pre_pushed_s.has(pk):
						rem_s.append(pk)
				if not rem_s.is_empty():
					meta_sink.call(rem_s)
			counters["patches"] += 1
			counters["patch_pieces"] += pkeys.size()
			patch_gen += 1
			if did == 2:
				counters["patch_fallbacks"] += 1
				generation += 1
				_drawn_key = []
			_bump_ask_topo()
	elif not bool(eng.call("ledger_ok")):
		counters["ledger_breaks"] += 1
	Probing.add("v2_patch", tpa)
	counters["usec_engine"] += Time.get_ticks_usec() - te
	# 7. v1's parts via BeltLinesNative.parts_for_v1
	var tv1 := Time.get_ticks_usec()
	var v1_parts: Array = eng.call("parts_for_v1", parts, _rt, dem_n > 0)
	counters["usec_v1"] += Time.get_ticks_usec() - tv1
	Probing.add("v2_v1parts", tv1)
	Probing.add("v2_route_sync", t0)
	var tend := Time.get_ticks_usec()
	if tend - t0 > 33000 and _slow_routes < 10:
		_slow_routes += 1
		if not Switches.pipe_warm_complete() or log_periodic:
			print("[belt-v2] update on the main thread %.1f ms: before collect %.1f, collect %.1f, observe %.1f, patch/rebuild %.1f, v1 %.1f (lines %d, v2 changed %s, moved to v1 %d)" % [
				float(tend - t0) / 1000.0, float(tcol - t0) / 1000.0, float(tob - tcol) / 1000.0, float(tpa - tob) / 1000.0,
				float(tv1 - tpa) / 1000.0, float(tend - tv1) / 1000.0, int(eng.call("line_count")), str(v2_changed), dem_n])
	counters["usec"] += Time.get_ticks_usec() - t0
	counters["usec_max"] = maxi(int(counters["usec_max"]), Time.get_ticks_usec() - t0)
	return v1_parts


func _record_reasks(pairs: PackedInt64Array) -> void:
	for i in range(0, pairs.size() - 1, 2):
		_reask[pairs[i]] = pairs[i + 1]


## route_now's steps 1 and 2 in C++; returns {changed, dropped_v2, demoted, v2_new, topo}.
func table_route(parts: Array) -> Dictionary:
	var trt := Time.get_ticks_usec()
	var topo: bool = bool(_rt.call("route_update", parts, _jn, walk_fix))
	var st: PackedInt64Array = _rt.call("last_stats")
	last_rt_us = [int(st[0]), int(st[1]), 0, Time.get_ticks_usec() - trt, 0, int(st[5]), int(st[6]), int(st[7])]
	counters["usec_rt"] = int(counters.get("usec_rt", 0)) + Time.get_ticks_usec() - trt
	Probing.add("v2_rt", trt)
	var d: Dictionary = _rt.call("update_summary")
	if topo:
		counters["routes"] += 1
		counters["lanes_v2"] = int(_rt.call("v2_count"))
		counters["lanes_v1"] = int(_rt.call("v1_count"))
		counters["demoted"] += int(_rt.call("demoted_count"))
	return d


## The observe() results counted; checks that differ asked for again.
var _count_q: Array = []  # [res, k, next index] waiting to be counted (--belt-v2-count-slice)


func _count(res: PackedInt64Array, k: int) -> void:
	if count_budget_us <= 0:
		_count_range(res, k, 0, res.size())
		return
	if not res.is_empty():
		_count_q.append([res, k, 0])
	count_drain()


## Counts queued results in order until count_budget_us is used (at least one record a call); process() calls it too.
func count_drain() -> void:
	var t0 := Time.get_ticks_usec()
	while not _count_q.is_empty():
		var e: Array = _count_q[0]
		var res: PackedInt64Array = e[0]
		var i := int(e[2])
		var stop := res.size()
		while i < stop:
			var to := mini(i + 5 * 256, stop)
			_count_range(res, int(e[1]), i, to)
			i = to
			if Time.get_ticks_usec() - t0 > count_budget_us:
				break
		if i >= stop:
			_count_q.pop_front()
		else:
			e[2] = i
			break
		if Time.get_ticks_usec() - t0 > count_budget_us:
			break
	Probing.add("v2_count", t0)


func _count_range(res: PackedInt64Array, k: int, from: int, to: int) -> void:
	for i in range(from, to - 4, 5):
		var typ := res[i]
		var outcome := res[i + 3]
		counters["events"] += res[i + 4]
		if debug_key >= 0 and outcome != OUT_SAME and int(eng.call("line_of", res[i + 1])) == int(eng.call("line_of", debug_key)):
			print("belt-v2 debug: k %d, %s on lane %d at tick %d: outcome %d, events %d (lm %s)" % [k,
				["read", "wall", "check", "hint", "row", "held"][clampi(typ, 0, 5)], res[i + 1], res[i + 2], outcome, res[i + 4],
				lane_rec(res[i + 1])])
		if typ == OBS_CHECK:
			counters["checks"] += 1
			if outcome == OUT_DIFFER:
				counters["checks_differ"] += 1
				var key := res[i + 1]
				if det_split and fullread_ask_suppress:
					asks.append(key)
				elif k - int(_asked.get(key, -100000)) >= ASK_TICKS:
					_asked[key] = k
					asks.append(key)
					counters["asked"] += 1
			elif outcome == OUT_SAME and pc_escalate:
				var ok_key := int(res[i + 1])
				var ok_t := int(res[i + 2])
				if _inflight_asks.has(ok_key):
					var e_ok: Dictionary = _inflight_asks[ok_key]
					if ok_t > int(e_ok["sent"]):
						_inflight_asks.erase(ok_key)
			continue
		match outcome:
			OUT_SAME:
				counters["same"] += 1
				counters["compared"] += 1
			OUT_PORT:
				counters["port"] += 1
				counters["compared"] += 1
			OUT_SHIFT:
				counters["shift"] += 1
				counters["compared"] += 1
			OUT_WHOLE:
				counters["whole"] += 1
				counters["compared"] += 1
			OUT_STALE:
				counters["stale"] += 1
			OUT_FATE:
				counters["fate"] += 1
			OUT_HOLD:
				counters["hold"] += 1
			OUT_RELABEL:
				counters["relabel"] += 1
			OUT_BACK:
				counters["back"] += 1
			_:
				counters["unknown"] += 1
	_prune_asked(k)


func _prune_asked(k: int) -> void:
	if _asked.size() > 8192 and k - _asked_pruned_k >= ASK_TICKS:
		_asked_pruned_k = k
		for key: int in _asked.keys():
			if k - int(_asked[key]) >= ASK_TICKS:
				_asked.erase(key)


## (--belt-v2-sync-async) A lane-changing update's sync job queued.
var _sync_inflight := false
var _sync_k := 0


## (--belt-v2-sync-async) The finished job's results: its reads' comparisons, a patch that fell back,
## the line count, the pieces new to the engine with no read.
func _take_sync() -> void:
	_sync_inflight = false
	_take_async(_sync_k)
	var r: PackedInt64Array = eng.call("take_sync_results_into", _rt)
	if r.size() >= 2:
		var fb := int(r[0])
		if fb > 0:
			counters["patch_fallbacks"] += fb
			generation += fb
			_bump_ask_topo()
		if r[1] >= 0:
			counters["lines"] = int(r[1])


## Once a frame: the engine at the newest tick, the readout's counters, the log line.
func process(now_msec: int) -> void:
	var tp0 := Time.get_ticks_usec()
	if not drop_standins.is_empty():
		expire_standins(now_msec)
	if _async():
		var tb := Time.get_ticks_usec()
		var is_busy := bool(eng.call("busy"))
		_pt("busy", tb)
		if ReplayHash.on:
			ReplayHash.given("busy" if is_busy else "idle", [newest])
		if is_busy:
			pass  # (the worker steps to its update's tick itself)
		else:
			var tta := Time.get_ticks_usec()
			_take_async(newest)
			Probing.add("v2_proc_take", tta)
			_pt("take", tta)
			# (tick_nowait: `tick()` syncs, and a sync with a drill schedule waiting applies it on the main thread, the
			# 600-900 ms bi_v2_process at a join; the queued step below carries that schedule to the worker)
			var ttd := Time.get_ticks_usec()
			var cur_t := tick_nowait() if step_async else int(eng.call("tick"))
			_pt("tick_done", ttd)
			var behind := newest >= 0 and cur_t < newest
			if behind and ReplayHash.on:
				ReplayHash.given("behind", [cur_t])
			if behind:
				var tsq := Time.get_ticks_usec()
				if step_async and eng.has_method("observe_wire_async"):
					eng.call("observe_wire_async", [], newest)  # (stepped on the worker, the drawing captured after it)
					eng.call("kick")
				else:
					eng.call("step_to", newest)
				_pt("step_q", tsq)
	elif newest >= 0:
		var ttd := Time.get_ticks_usec()
		var cur_t := int(eng.call("tick"))
		_pt("tick_done", ttd)
		if cur_t < newest:
			var tsq := Time.get_ticks_usec()
			eng.call("step_to", newest)
			_pt("step_q", tsq)
	if not _count_q.is_empty():
		var tc := Time.get_ticks_usec()
		count_drain()
		_pt("count", tc)
	if BeltVerifyStats.on:
		var tvs := Time.get_ticks_usec()
		for name: String in ["compared", "same", "port", "shift", "whole", "stale", "checks_differ", "asked",
				"ledger_breaks", "rebuilds", "demoted"]:
			BeltVerifyStats.set_total("v2." + name, float(counters[name]))
		BeltVerifyStats.set_value("v2.lines", float(counters["lines"]))
		BeltVerifyStats.set_value("v2.lanes", float(counters["lanes_v2"]))
		BeltVerifyStats.set_value("v2.same_pct", same_pct())
		_pt("vstats", tvs)
	if log_on and log_periodic:
		if _log_msec < 0:
			_log_msec = now_msec
		elif now_msec - _log_msec >= (5000 if prof_log else LOG_MSEC):
			var tlg := Time.get_ticks_usec()
			_log_msec = now_msec
			print(log_line())
			if prof_log:
				print(prof_line())
			_pt("log", tlg)
	_pt("total", tp0)


## (--belt-v2-async) The updates routed since the last call start on the engine's worker (belt_items.gd: after the
## frame's drawing, so the worker's capture runs while the rest of the frame does).
func kick() -> void:
	if _async():
		eng.call("kick")


## Whether this engine can run async (--belt-v2-async and a library that has it).
func _async() -> bool:
	return async_on and _has_async


## (--belt-v2-replay-sync, a lockstep replay) Waits for the worker's running update and capture.
func wait_worker() -> void:
	if _async() and eng.has_method("wait"):
		eng.call("wait")


func _apply_native_counts(tc: PackedInt64Array, k: int, cumulative_lb: bool) -> void:
	if tc.size() < 14:
		if cumulative_lb:
			_take_ledger_breaks()
		return
	counters["events"] += tc[0]
	counters["checks"] += tc[1]
	counters["checks_differ"] += tc[2]
	counters["same"] += tc[3]
	counters["port"] += tc[4]
	counters["shift"] += tc[5]
	counters["whole"] += tc[6]
	counters["compared"] += tc[3] + tc[4] + tc[5] + tc[6]
	counters["stale"] += tc[7]
	counters["fate"] += tc[8]
	counters["hold"] += tc[9]
	counters["relabel"] += tc[10]
	counters["back"] += tc[11]
	counters["unknown"] += tc[12]
	var lb := tc[13]
	if cumulative_lb:
		if lb > _async_breaks:
			counters["ledger_breaks"] += lb - _async_breaks
			_async_breaks = lb
	elif lb > 0:
		counters["ledger_breaks"] += lb
	if tc.size() > 14:
		if det_split and fullread_ask_suppress:
			for i in range(14, tc.size() - 1, 2):
				asks.append(tc[i])
		else:
			for i in range(14, tc.size() - 1, 2):
				var key := tc[i]
				var kt := k if k >= 0 else tc[i + 1]
				if kt - int(_asked.get(key, -100000)) >= ASK_TICKS:
					_asked[key] = kt
					asks.append(key)
					counters["asked"] += 1
			_prune_asked(k)
	if pc_escalate and not _inflight_asks.is_empty() and eng.has_method("take_check_same"):
		var cs: PackedInt64Array = eng.call("take_check_same")
		for i in range(0, cs.size() - 1, 2):
			var ok_key := int(cs[i])
			var ok_t := int(cs[i + 1])
			if _inflight_asks.has(ok_key):
				var e_ok: Dictionary = _inflight_asks[ok_key]
				if ok_t > int(e_ok["sent"]):
					_inflight_asks.erase(ok_key)


## The worker's finished results counted (never waits), its ledger breaks added.
func _take_async(k: int) -> void:
	if debug_key < 0 and eng.has_method("take_counts"):
		var tc: PackedInt64Array = eng.call("take_counts")
		_apply_native_counts(tc, k, true)
		return
	var res: PackedInt64Array = eng.call("take_results")
	if not res.is_empty():
		if count_budget_us <= 0:
			_count_range(res, k, 0, res.size())
		else:
			_count_q.append([res, k, 0])
	_take_ledger_breaks()


func _take_ledger_breaks() -> void:
	var ts := Time.get_ticks_usec()
	var lb := int(eng.call("ledger_breaks_nowait")) if lockfree_status and eng.has_method("ledger_breaks_nowait") \
			else int((eng.call("async_stats") as Dictionary).get("ledger_breaks", 0))
	if lb > _async_breaks:
		counters["ledger_breaks"] += lb - _async_breaks
		_async_breaks = lb
	_pt("stats", ts)


## The tick the engine has reached without waiting for its worker (the last finished update's while one runs).
func tick_nowait() -> int:
	if _async():
		return int(eng.call("tick_done"))
	return int(eng.call("tick"))


func same_pct() -> float:
	var c: int = counters["compared"]
	return 100.0 * float(counters["same"]) / float(c) if c > 0 else 100.0


## (--belt-v2-log-periodic=off) Emits the [belt-v2] summary once on shutdown if any updates ran.
func log_summary_once() -> bool:
	if _shutdown_logged or not log_on:
		return false
	if int(counters.get("updates", 0)) <= 0 and int(counters.get("lines", 0)) <= 0:
		return false
	_shutdown_logged = true
	print(log_line())
	if Switches.pipe_warm_complete() and not edge_log and not log_periodic and _ef_wait_n > 0:
		var ef_line := ef_wait_line()
		if ef_line != "":
			print(ef_line)
	return true


## (--belt-v2-prof-log=on) The worker's timers as one JSON line: engine async_stats, wire_stats, the drawing's stats.
func prof_line() -> String:
	var d := {"a": eng.call("async_stats") if _async() else {}, "w": eng.call("wire_stats"), "s": eng.call("stats"), "newest": newest, "done": int(eng.call("tick_done")) if eng.has_method("tick_done") else -1, "ms": Time.get_ticks_msec()}
	if prof_draw != null and is_instance_valid(prof_draw) and prof_draw.has_method("stats"):
		d["d"] = prof_draw.call("stats")
	return "[v2-prof] " + JSON.stringify(d)


func log_line() -> String:
	var c := counters
	return ("[belt-v2] lines %d (lanes %d; v1 lanes %d), reads compared %d, same %.2f%%, " +
		"corrections: port %d, shift %d, whole line %d; stale %d, checks %d (differ %d, asked %d), ledger breaks %d, " +
		"rebuilds %d, moved to v1 %d, %.2f ms an update (networks %d times, %.1f ms each; engine %.2f ms an update)") % [
		c["lines"], c["lanes_v2"], c["lanes_v1"], c["compared"], same_pct(), c["port"],
		c["shift"], c["whole"], c["stale"], c["checks"], c["checks_differ"], c["asked"], c["ledger_breaks"], c["rebuilds"],
		c["demoted"], float(c["usec"]) / 1000.0 / maxf(1.0, float(c["updates"])), c["routes"],
		float(c["usec_route"]) / 1000.0 / maxf(1.0, float(c["routes"])),
		float(c["usec_engine"]) / 1000.0 / maxf(1.0, float(c["updates"]))] + _async_text() + _sched_text() + _takes_text() \
		+ "; main thread an update (ms mean): drill sched %.3f, v1's parts %.3f, worst update %.2f" % [
			float(c["usec_sched"]) / 1000.0 / maxf(1.0, float(c["updates"])),
			float(c["usec_v1"]) / 1000.0 / maxf(1.0, float(c["updates"])), float(c["usec_max"]) / 1000.0]


## (--belt-v2-predict-takes) Inserters' picks for the log line: routed to the engine as takes, off belts with no lane on v2.
func _takes_text() -> String:
	if not predict_takes:
		return ""
	return "; inserter picks: taken %d, not on v2 %d" % [counters["ie_takes"], counters["ie_takes_skip"]]


## (--belt-v2-drill-puts) The drills' puts for the log line: given to the engine, named by their check, missed,
## put from a check (not planned), dropped (older than the rewind window).
func _sched_text() -> String:
	if not drill_sched or int(counters["sched_planned"]) + int(counters["sched_unplanned"]) == 0:
		return ""
	return "; drill puts: planned %d, named %d, missed %d, from checks %d, dropped %d" % [counters["sched_planned"],
		counters["sched_named"], counters["sched_missed"], counters["sched_unplanned"], int(counters["sched_dropped"]) + (
		int((eng.call("async_stats") as Dictionary).get("sched_dropped", 0)) if _async() else 0)]


## (--belt-v2-async) The worker's share for the log line: jobs, their time, the main thread's waits for it.
func _async_text() -> String:
	if not _async() or int(counters["async"]) == 0:
		return ""
	var a: Dictionary = eng.call("async_stats")
	var jobs := maxi(1, int(a.get("jobs", 0)))
	return "; async %d updates (captures left to the next %d), worker %.2f ms each (observe %.2f, capture %.2f), main thread waited %d times, %.2f ms in all" % [
		int(a.get("jobs", 0)), int(a.get("caps_skipped", 0)), float(int(a.get("job_us", 0))) / 1000.0 / float(jobs),
		float(int(a.get("job_observe_us", 0))) / 1000.0 / float(jobs), float(int(a.get("job_capture_us", 0))) / 1000.0 / float(jobs),
		int(a.get("waits", 0)),
		float(int(a.get("wait_us", 0))) / 1000.0] 		+ ("; lines_in %d calls, sync %.1f ms, find %.1f ms; puts applied on the caller %d times, %.1f ms; flush jobs %d" % [
			int(a.get("lines_in", 0)), float(int(a.get("lines_in_sync_us", 0))) / 1000.0,
			float(int(a.get("lines_in_us", 0))) / 1000.0, int(a.get("applies", 0)),
			float(int(a.get("apply_us", 0))) / 1000.0, int(a.get("flush_jobs", 0))])


## (tools/belt_truth.py --toggle "<t>:client:v2_<name>=on|off", belt_items.gd _truth_switch) A round 5-7 switch turned
## while running, so one live run shows off -> on on the same game: sink_first, stand_early, quiet_redo, drain_tier,
## put_backdate, stand_hold. The engine's worker is waited for first (the setters sync). Returns what was done.
func set_live(name: String, on: bool) -> String:
	match name:
		"sink_first":
			sink_first = on
			sink_first_held = false
			eng.call("set_sink_first", on)
			eng.call("set_sink_first_held", false)
		"sink_first_held":
			sink_first = on
			sink_first_held = on
			eng.call("set_sink_first", on)
			eng.call("set_sink_first_held", on)
		"stand_early":
			stand_early = on
			eng.call("set_stand_early", on)
		"quiet_redo":
			quiet_redo = on
			eng.call("set_quiet_redo", on)
		"stand_hold":
			stand_hold = on
			eng.call("set_stand_hold", on)
		"put_backdate":
			put_backdate = on
			eng.call("set_put_backdate", on)
		"drain_tier":
			drain_tier = on
			eng.call("wait")  # (a static the worker reads: set between its updates)
			eng.call("set_drain_tier", on)
		"quiet_at":
			quiet_after = 12 if on else 0
			eng.call("set_quiet_after", quiet_after)
		"shift_run":
			shift_run = on
			eng.call("set_shift_run", on)
		"drill_spot":
			drill_spot_learn = on
			eng.call("set_spots_dirty")
		"drill_fix":
			drill_fix_place = on
		"predict_takes":
			predict_takes = on
		"pick_now":
			pick_now = on
		"drop_now":
			drop_now = on
		"edge_flow":
			edge_flow = on
		"open_hold":
			open_hold = on
		"det_split":
			det_split = on
			if not on:
				_inflight_asks.clear()
				_asked.clear()
			if eng.has_method("set_det_split"):
				eng.call("set_det_split", on)
		"split_state_recon":
			split_state_recon = on
			if eng.has_method("set_split_state_recon"):
				eng.call("set_split_state_recon", on)
		"split_backpressure":
			split_backpressure = on
			if eng.has_method("set_split_backpressure"):
				eng.call("set_split_backpressure", on)
		"split_equiv":
			split_equiv = on
			if eng.has_method("set_split_equiv"):
				eng.call("set_split_equiv", on)
		"split_adaptive_verify":
			split_adaptive_verify = on
			if eng.has_method("set_split_adaptive_verify"):
				eng.call("set_split_adaptive_verify", on)
		"split_local_correct":
			split_local_correct = on
			if eng.has_method("set_split_local_correct"):
				eng.call("set_split_local_correct", on)
		"split_diag":
			split_diag = on
			if eng.has_method("set_split_diag"):
				eng.call("set_split_diag", on)
		"fullread_ask_suppress":
			fullread_ask_suppress = on
			if not on:
				_inflight_asks.clear()
			if eng.has_method("set_fullread_ask_suppress"):
				eng.call("set_fullread_ask_suppress", on)
		_:
			return "unknown v2 switch %s" % name
	return "v2 %s %s" % [name, "on" if on else "off"]


func _bump_ask_topo() -> void:
	_ask_topo += 1
	_inflight_asks.clear()


func _clear_inflight_from_parts(parts: Array) -> void:
	if not _inflight_asks.is_empty():
		_asks_native().call("clear_inflight", parts, _inflight_asks, pc_escalate)


## BeltAsksNative's static functions (belt_asks_native.h).
static func _asks_native() -> Object:
	if _asks_nat == null and NativeLibrary.ensure():
		_asks_nat = ClassDB.instantiate(&"BeltAsksNative")
	return _asks_nat


static var _asks_nat: RefCounted = null


## The engine's own requests (`flat`: key, level, ... with `leveled`, else keys), those that go out (asks_each_job).
func _wire_asks(flat: PackedInt64Array, leveled: bool) -> PackedInt64Array:
	var step := 2 if leveled else 1
	if not asks_each_job or (flat.size() <= ASKS_A_TAKE * step and not ask_view.has_area()):
		return flat
	var out: PackedInt64Array = _asks_native().call("wire_asks", flat, leveled, _rt, ask_view, ASKS_A_TAKE)
	counters["wire_asks_left"] = int(counters.get("wire_asks_left", 0)) + (flat.size() - out.size()) / step
	return out


func _collect_asks() -> Dictionary:
	if not (det_split and fullread_ask_suppress):
		var a := asks
		asks = PackedInt64Array()
		if not _reask.is_empty():
			for key: int in _reask.keys():
				if int(_reask[key]) <= newest:
					_reask.erase(key)
					if has_v2(key) and k_since(key):
						a.append(key)
						reask_sent[key] = true
						counters["reasked"] = int(counters.get("reasked", 0)) + 1
		if _jn and eng.has_method("take_wire_asks"):
			var wa := _wire_asks(eng.call("take_wire_asks"), false)
			for key: int in wa:
				if has_v2(key) and k_since(key):
					a.append(key)
					counters["asked"] += 1
		if det_split and eng.has_method("take_wire_asks_leveled"):
			var wal_off := _wire_asks(eng.call("take_wire_asks_leveled"), true)
			for i in range(0, wal_off.size() - 1, 2):
				var key := int(wal_off[i])
				if has_v2(key) and k_since(key):
					a.append(key)
					counters["asked"] += 1
		last_ask_levels = PackedInt64Array()
		return {"l": a, "lv": PackedInt64Array()}

	var has_leveled := eng.has_method("take_wire_asks_leveled")
	var legacy_asks := asks
	asks = PackedInt64Array()
	var due := PackedInt64Array()
	for key: int in _reask.keys():
		if int(_reask[key]) <= newest:
			_reask.erase(key)
			if has_v2(key):
				reask_sent[key] = true
				counters["reasked"] = int(counters.get("reasked", 0)) + 1
				due.append(key)
	var known: bool = asks_each_job and ask_view.has_area()  # _wire_asks looked every one of them up
	var wal := _wire_asks(eng.call("take_wire_asks_leveled"), true) if has_leveled else PackedInt64Array()
	var wa := _wire_asks(eng.call("take_wire_asks"), false) if _jn and eng.has_method("take_wire_asks") else PackedInt64Array()
	var round_of: Array = _asks_native().call("collect", _inflight_asks, _rt, legacy_asks, 2 if has_leveled else 5, due, wal, wa, known,
		maxi(0, newest), _ask_topo, pc_escalate, MAX_ASK_RECOVERY_ATTEMPTS)
	var out_keys: PackedInt64Array = round_of[0]
	var out_lv: PackedInt64Array = round_of[1]
	counters["asked"] += out_keys.size()
	last_ask_levels = out_lv
	return {"l": out_keys, "lv": out_lv}


## Keys to ask the bridge for again (`bre`), cleared (M2: also the wire's own, a splitter input's lane to read in full).
func take_asks() -> PackedInt64Array:
	var res: Dictionary = _collect_asks()
	return res["l"] as PackedInt64Array


## Drains pending `bre` asks and returns `{"l": PackedInt64Array, "lv": PackedInt64Array}`.
func take_asks_leveled() -> Dictionary:
	return _collect_asks()


## Drains pending `bre` asks as batched protocol dictionaries (`{"t": "bre", "l": [...], "lv": [...]}` when leveled).
func take_bre_packets(max_batch: int = 512) -> Array:
	var res: Dictionary = _collect_asks()
	var keys: PackedInt64Array = res["l"]
	if keys.is_empty():
		return []
	var lv: PackedInt64Array = res["lv"]
	var use_lv := det_split and fullread_ask_suppress and lv.size() == keys.size()
	var packets: Array = []
	var step := maxi(1, max_batch)
	for i in range(0, keys.size(), step):
		var pkt: Dictionary = {"t": "bre", "l": Array(keys.slice(i, i + step))}
		if use_lv:
			pkt["lv"] = Array(lv.slice(i, i + step))
		packets.append(pkt)
	return packets


func splitter_diag_all() -> Array:
	if eng != null and eng.has_method("splitter_diag_all"):
		return eng.call("splitter_diag_all") as Array
	return []


func splitter_diag_unit(unit: int) -> Array:
	if eng != null and eng.has_method("splitter_diag_unit"):
		return eng.call("splitter_diag_unit", unit) as Array
	return []


## Group ids asked for lossless decompression (`gre`) on HRUN verification failure, deduplicated & throttled.
func take_gre_asks() -> PackedInt64Array:
	var out := gre_asks
	gre_asks = PackedInt64Array()
	var seen := {}
	for gid: int in out:
		seen[gid] = true
	if eng.has_method("take_gre_asks"):
		var pairs: PackedInt64Array = eng.call("take_gre_asks")
		for i in range(0, pairs.size() - 1, 2):
			var gid := int(pairs[i])
			var tk := int(pairs[i + 1])
			var ask_t := maxi(newest, tk)
			if not seen.has(gid) and ask_t - int(_gre_asked.get(gid, -100000)) >= ASK_TICKS:
				_gre_asked[gid] = ask_t
				seen[gid] = true
				out.append(gid)
				counters["gre_asked"] = int(counters.get("gre_asked", 0)) + 1
	if _gre_asked.size() > 4096:
		var keep := {}
		for g_k: int in _gre_asked:
			if newest - int(_gre_asked[g_k]) < ASK_TICKS * 4:
				keep[g_k] = _gre_asked[g_k]
		_gre_asked = keep
	return out


func hrun_stats() -> Dictionary:
	return eng.call("hrun_stats") as Dictionary if eng.has_method("hrun_stats") else {}


func set_inserter(unit: int, px: int, py: int, dx: int, dy: int, bs: int = 1) -> void:
	if eng.has_method("set_inserter"):
		eng.call("set_inserter", unit, px, py, dx, dy, bs)


func drop_inserter(unit: int) -> void:
	if eng.has_method("drop_inserter"):
		eng.call("drop_inserter", unit)


func hsw_stats() -> Dictionary:
	return eng.call("hsw_stats") as Dictionary if eng.has_method("hsw_stats") else {}


## Routes `hsw` hand swing/take/blocked/landed/gone forecasts (stride 11, optional `z == 1` deltas) into BeltLinesNative::hsw_batch().
func route_hsw(msg: Dictionary, inserters: Array = [], dropped_units: PackedInt64Array = PackedInt64Array()) -> int:
	if ReplayHash.on:
		ReplayHash.given("hsw", [msg, inserters, dropped_units])
	if not eng.has_method("hsw_batch"):
		return 0
	for du: int in dropped_units:
		eng.call("drop_inserter", du)
	for ins: Variant in inserters:
		if ins is Array and (ins as Array).size() >= 6:
			var ia: Array = ins
			eng.call("set_inserter", int(ia[0]), int(ia[1]), int(ia[2]), int(ia[3]), int(ia[4]), int(ia[5]))
	var bs_raw: Variant = msg.get("bs")
	if (bs_raw is Array or bs_raw is PackedInt64Array) and eng.has_method("set_inserter_stack"):
		var bsz := int(bs_raw.size())
		for bi in range(0, bsz - 1, 2):
			eng.call("set_inserter_stack", int(bs_raw[bi]), int(bs_raw[bi + 1]))
	var raw: Variant = msg.get("l")
	var flat := PackedInt64Array()
	if raw is PackedInt64Array:
		flat = raw as PackedInt64Array
	elif raw is Array:
		var arr: Array = raw
		flat.resize(arr.size())
		for i in arr.size():
			flat.set(i, int(arr[i]))
	else:
		return 0
	if flat.size() < 11:
		return 0
	var deltas := int(msg.get("z", 0)) == 1
	var applied := int(eng.call("hsw_batch", flat, _rt, deltas, _async()))
	counters["hsw_records"] = int(counters.get("hsw_records", 0)) + flat.size() / 11
	var st := hsw_stats()
	for k: String in st:
		counters[k] = int(st[k])
	return applied


## Whether `key` may be asked for again now (ASK_TICKS apart, as a check's).
func k_since(key: int) -> bool:
	if newest - int(_asked.get(key, -100000)) < ASK_TICKS:
		return false
	_asked[key] = newest
	return true


## (--belt-v2-ie, M2 5.5) An `ie` message: the Z drops' puts (kind 6 EV_PLACED, unit 0), and with `all` the hands' too, on a
## lane on v2 become `put` events on their tick. Records are read as BeltItems' job reads them (`z` 1: deltas); every record
## comes three times, kept once by tick and id. Returns how many were put.
func route_ie(msg: Dictionary) -> int:
	if ReplayHash.on:
		ReplayHash.given("ie", [msg])
	if ie_mode == "off" or v2_count() == 0:
		return 0
	var list: Variant = msg.get("l")
	if not (list is Array):
		return 0
	var sp_map := {}
	if spoil_v2:
		var sp_raw: Variant = msg.get("sp")
		if sp_raw is Array:
			var sp_arr: Array = sp_raw
			for j in range(0, sp_arr.size() - 1, 2):
				sp_map[int(sp_arr[j])] = int(sp_arr[j + 1])
	var a: Array = list
	var deltas := int(msg.get("z", 0)) == 1
	var v := PackedInt64Array([0, 0, 0, 0, 0, 0, 0, 0, 0])
	var n := 0
	var i := 0
	var batch := ie_async and _async() and eng.has_method("schedule_async")
	var ev := PackedInt64Array()
	while i + 8 < a.size():
		for j in 9:
			v[j] = v[j] + int(a[i + j]) if deltas else int(a[i + j])
		i += 9
		if v[1] != 0 and eng.has_method("note_ie_hsw"):
			eng.call("note_ie_hsw", v[1], v[2], v[0] == 5)
		if predict_takes and v[1] != 0 and v[0] != 6:
			var tk := _ie_hand(v)
			if tk.is_empty():
				continue
			counters["ie_takes"] += 1
			if batch:
				ev.append_array(tk)
			else:
				eng.call("take_hand", tk[1], tk[2], tk[7], int(tk[5]), int(tk[6]), int(tk[3]))
			continue
		if v[0] != 6 or (v[1] != 0 and ie_mode != "all") or not has_v2(v[3]):
			continue
		var seen := "%d:%d:%d:%d" % [v[2], v[5], v[1], maxi(1, int(v[7]))]
		if _ie_seen.has(seen):
			continue
		_ie_seen[seen] = true
		if v[1] == 0 and drop_now:
			var nm := _name_standin(v)
			if not nm.is_empty():
				# (--belt-v2-drop-now) the game's put names our stand-in on its tick (no later than the stand-in's own put)
				if batch:
					ev.append_array(nm)
				else:
					eng.call("schedule", nm)
				n += 1
				counters["ie_puts"] += 1
				counters["drop_named"] += 1
				continue
		var fn := "put_once" if v[1] != 0 and hand_once and eng.has_method("put_once") else "put"
		var spt: int = int(sp_map.get(v[5], 0)) if spoil_v2 else 0
		if batch:
			# (--belt-v2-ie-async) [type 4 put / 5 put_once, tick, piece, pos, uid, kind, stack, spoil_tick]
			ev.append_array(PackedInt64Array([5 if fn == "put_once" else 4, v[2], v[3], v[4], v[5], v[6], maxi(1, int(v[7])), spt]))
			n += 1
			counters["ie_puts"] += 1
			if v[1] == 0:
				drop_puts.append([v[2], int(v[6]), v[3], float(v[4])])
		elif bool(eng.call(fn, v[2], v[3], int(v[4]), v[5], int(v[6]), maxi(1, int(v[7])), spt)):
			n += 1
			counters["ie_puts"] += 1
			if v[1] == 0:
				drop_puts.append([v[2], int(v[6]), v[3], float(v[4])])
	if not ev.is_empty():
		eng.call("schedule_async", ev, PackedInt64Array(), false)
	if _ie_seen.size() > 4096:
		_ie_seen.clear()
	return n


## (--belt-v2-predict-takes) An `ie` record of a hand (kinds 1-5, `v` as route_ie reads it): its count kept; a pick (kind 1)
## off a belt with a lane on v2 becomes a take on its tick: `n` items (the count's rise, 1 when not known) of its item,
## the hindmost on the lane nearest the hand, else on the belt's other lane (EV_TAKE_RULE, TAKE_HAND): the record for
## schedule_async, empty when none.
func _ie_hand(v: PackedInt64Array) -> PackedInt64Array:
	var seen := "%d:%d:%d:%d" % [v[0], v[1], v[2], v[3]]
	if _hand_seen.has(seen):
		return PackedInt64Array()
	_hand_seen[seen] = v[2]
	if _hand_seen.size() > 8192:
		var keep := {}
		for k: String in _hand_seen:
			if int(_hand_seen[k]) > v[2] - 120:
				keep[k] = _hand_seen[k]
		_hand_seen = keep
	var unit := v[1]
	if v[0] == 5:
		_hand_count.erase(unit)
		return PackedInt64Array()
	var last: int = _hand_count.get(unit, -1)
	_hand_count[unit] = v[3]
	if v[0] != 1 or v[8] == 0:
		return PackedInt64Array()
	# (v[5]: the ticks the pick may have been before v[2]. The engine leaves a take to a lane read made in between, which has the
	# item off already; one known less closely than that is left to the lane's next read.)
	if v[5] > 2:
		counters["ie_takes_late"] = int(counters.get("ie_takes_late", 0)) + 1
		return PackedInt64Array()
	var n := v[3] - last if last >= 0 and v[3] > last else 1
	var pair := _hand_lanes(v[8], float(v[6]), float(v[7]))
	if pair.is_empty():
		counters["ie_takes_skip"] += 1
		return PackedInt64Array()
	# [type 7 hand take, tick, piece, within, 0, kind, count, second piece] (schedule_async's record)
	return PackedInt64Array([7, v[2], int(pair[0]), maxi(0, v[5]), 0, v[4], n, int(pair[1]) if pair.size() > 1 else -1])


## (--belt-v2-predict-takes) The lanes on v2 of belt `unit` an inserter's hand at (hx, hy) (1/256 tile) can take from,
## nearest first by the distance to each lane's three points' polyline (at most two). [] when none is on v2.
func _hand_lanes(unit: int, hx: float, hy: float) -> Array:
	var best: Array = []
	for ln in range(1, 9):
		var key := unit * 8 + ln
		if not has_v2(key):
			continue
		var r := lane_rec(key)
		if r.size() < 10 or r[1] == 4:
			continue
		var d := minf(_seg_d2(hx, hy, r[4], r[5], r[6], r[7]), _seg_d2(hx, hy, r[6], r[7], r[8], r[9]))
		best.append([d, key])
	if best.is_empty():
		return []
	best.sort_custom(func(a: Array, b: Array) -> bool: return a[0] < b[0])
	var out: Array = [best[0][1]]
	if best.size() > 1:
		out.append(best[1][1])
	return out


static func _seg_d2(px: float, py: float, ax: float, ay: float, bx: float, by: float) -> float:
	var dx := bx - ax
	var dy := by - ay
	var l2 := dx * dx + dy * dy
	var t := 0.0 if l2 <= 0.0 else clampf(((px - ax) * dx + (py - ay) * dy) / l2, 0.0, 1.0)
	var qx := ax + dx * t - px
	var qy := ay + dy * t - py
	return qx * qx + qy * qy


## (M2 5.5) F's `pku`: each taken item on a lane on v2 (record `[.., .., item, count, lane key, unique id, ground flag,
## place]`) is taken from the engine on the game's tick (`k`). Returns how many.
##
## (--belt-v2-pick-now) `drawn`: the tick v2 draws now (belt_lines_draw.gd last_drawn): each take is also made on the tick
## after it (at once on the screen), unless that is past the game's tick or further back than the engine's window holds.
func route_pku(msg: Dictionary, drawn := -1.0) -> int:
	if ReplayHash.on:
		ReplayHash.given("pku", [msg, drawn])
	if ie_mode == "off" or v2_count() == 0:
		return 0
	var l: Variant = msg.get("l")
	if not (l is Array):
		return 0
	var k := int(msg.get("k", 0))
	var n := 0
	var batch := ie_async and _async() and eng.has_method("schedule_async")
	var ev := PackedInt64Array()
	var early := -1
	if pick_now and drawn >= 0.0:
		early = maxi(floori(drawn) + 1, tick_nowait() - window + 2)
		if early >= k:
			early = -1
	for r: Variant in l:
		if not (r is Array) or r.size() < 8:
			continue
		var key := int(r[4])
		var uid := int(r[5])
		if key <= 0 or uid <= 0 or int(r[6]) != 0 or not has_v2(key):
			continue
		var seen := "t:%d:%d" % [k, uid]
		if _ie_seen.has(seen):
			continue
		_ie_seen[seen] = true
		if early >= 0:
			# (--belt-v2-pick-now) taken on the drawn tick as well: off the belt as it starts flying
			counters["pku_now"] += 1
			if batch:
				ev.append_array(PackedInt64Array([6, early, key, 0, uid, 0, 0, 0]))
			else:
				eng.call("take", early, uid, key)
		if batch:
			# (--belt-v2-ie-async) [type 6 EV_TAKE, tick, piece, 0, uid, 0, 0, 0]
			ev.append_array(PackedInt64Array([6, k, key, 0, uid, 0, 0, 0]))
			n += 1
			counters["pku_takes"] += 1
		elif bool(eng.call("take", k, uid, key)):
			n += 1
			counters["pku_takes"] += 1
	if not ev.is_empty():
		eng.call("schedule_async", ev, PackedInt64Array(), false)
	if _ie_seen.size() > 4096:
		_ie_seen.clear()
	return n


## (--belt-v2-drop-now) A Z drop of item `item` over lane `key` at `place` (1/256 tile): a stand-in put into the engine on
## tick `tick` (the tick v2 draws as the drop's flight lands), named by the bridge's put when it comes (route_ie). Returns
## its id (0 when the engine has no such lane).
func drop_standin(item: int, key: int, place: float, tick: int) -> int:
	if not has_v2(key) or item <= 0:
		return 0
	_standin_n += 1
	var uid := PROV | PROV_ZDROP | (_standin_n & 0xFFFFFF)
	var ok := false
	if ie_async and _async() and eng.has_method("schedule_async"):
		eng.call("schedule_async", PackedInt64Array([4, tick, key, roundi(place), uid, item, 1, 0]), PackedInt64Array(), false)
		ok = true
	else:
		ok = bool(eng.call("put", tick, key, roundi(place), uid, item, 1))
	if not ok:
		return 0
	counters["drop_standins"] += 1
	drop_standins.append([uid, item, key, tick, Time.get_ticks_msec()])
	if log_on and (log_periodic or debug_key >= 0):
		print("[belt-v2] zdrop stand-in item %d key %d place %d on tick %d (engine tick %d)" % [item, key, roundi(place), tick, tick_nowait()])
	return uid


## (--belt-v2-drop-now) The bridge's Z put `v` (route_ie's record: kind 6, unit 0) for the oldest stand-in of its item:
## [type 3 EV_NAMED, tick, piece, place, ours, kind, stack, the game's uid] (schedule's record), on the put's tick or, when
## the stand-in goes in later, its tick; empty when no stand-in waits for it.
func set_spoil_protos(spoil: Dictionary) -> void:
	if not eng.has_method("set_spoil_protos"):
		return
	var flat := PackedInt64Array()
	if spoil_v2:
		for id_v: Variant in spoil:
			var rec: Variant = spoil[id_v]
			if rec is Array and (rec as Array).size() >= 2:
				var a: Array = rec
				flat.append(int(id_v))
				flat.append(int(a[0]))
				flat.append(int(a[1]))
				flat.append(int(a[2]) if a.size() >= 3 else 0)
	eng.call("set_spoil_protos", flat)


func _name_standin(v: PackedInt64Array) -> PackedInt64Array:
	for i in drop_standins.size():
		var sd: Array = drop_standins[i]
		if int(sd[1]) != int(v[6]):
			continue
		drop_standins.remove_at(i)
		if log_on and (log_periodic or debug_key >= 0):
			print("[belt-v2] zdrop named: put tick %d, stand-in tick %d, engine tick %d, %d ms after" % [v[2], int(sd[3]), tick_nowait(), Time.get_ticks_msec() - int(sd[4])])
		return PackedInt64Array([3, maxi(v[2], int(sd[3])), v[3], v[4], int(sd[0]), v[6], maxi(1, int(v[7])), v[5]])
	return PackedInt64Array()


## (--belt-v2-drop-now) Stand-ins no bridge put named in DROP_STANDIN_MSEC (a refused or lost drop) taken off the engine on
## its next tick. Returns how many.
func expire_standins(now_msec: int) -> int:
	if drop_standins.is_empty():
		return 0
	var kept: Array = []
	var n := 0
	var cur_tick := tick_nowait()
	for sd: Array in drop_standins:
		if now_msec - int(sd[4]) <= DROP_STANDIN_MSEC or cur_tick - int(sd[3]) <= 60:
			kept.append(sd)
			continue
		var tk := maxi(cur_tick + 1, int(sd[3]) + 1)
		if log_on and (log_periodic or debug_key >= 0):
			print("[belt-v2] zdrop stand-in expired unnamed (item %d key %d tick %d)" % [int(sd[1]), int(sd[2]), int(sd[3])])
		if ie_async and _async() and eng.has_method("schedule_async"):
			eng.call("schedule_async", PackedInt64Array([6, tk, int(sd[2]), 0, int(sd[0]), 0, 0, 0]), PackedInt64Array(), false)
		else:
			eng.call("take", tk, int(sd[0]), int(sd[2]))
		n += 1
	drop_standins = kept
	counters["drop_expired"] += n
	return n


## (--belt-v2-edge-flow) The bridge's `ef`: runs of the lanes leading out of the square, flat groups of 4
## [lane key, start tick, distance, ticks] (delta-coded when `z`). A run (distance >= 0) lets the lane's front go that far
## from its start tick (EV_SINK mode 2 the tick before: events apply after the step to their tick) and holds it from its
## last tick; an open run (-1) lets it go freely till its record; a hand-back (-2) ends the runs' hold (the wire's again),
## letting it go from the start when a run was under way (else held till the wire sees it move). Returns the records given to the engine.
func route_ef(msg: Dictionary) -> int:
	if not edge_flow:
		return 0
	if ef_order_held and hold_busy and _async() and not _held.is_empty():
		if not (msg.get("l") is Array):
			return 0
		_held_ef.append([_held.back(), msg])
		counters["ef_held"] = int(counters.get("ef_held", 0)) + 1
		return 0
	return _route_ef_now(msg)


func _route_ef_now(msg: Dictionary) -> int:
	return _route_ef_batch([msg])


func _route_ef_batch(msgs: Array) -> int:
	if ReplayHash.on:
		ReplayHash.given("ef", [msgs])
	if not edge_flow or v2_count() == 0 or msgs.is_empty():
		return 0
	var ev := PackedInt64Array()
	var n := 0
	var msg_k := newest
	for m_v: Variant in msgs:
		var msg: Dictionary = m_v as Dictionary
		var l: Variant = msg.get("l")
		if not (l is Array):
			continue
		msg_k = maxi(msg_k, int(msg.get("k", newest)))
		var z := int(msg.get("z", 0)) == 1
		var v := [0, 0, 0, 0]
		var logged: Array = []
		for i in range(0, (l as Array).size() - 3, 4):
			for j in 4:
				var x := int(l[i + j])
				v[j] = (int(v[j]) + x) if z else x
			var key := int(v[0])
			var start := int(v[1])
			var dist := int(v[2])
			var ticks := int(v[3])
			if key <= 0 or not has_v2(key):
				counters["ef_skip"] += 1
				continue
			if edge_log:
				logged.append("%d:%d:%d:%d%s" % [key, start, dist, ticks, str(Array(eng.call("sink_state", key)))])
			if dist >= 0:
				var last := start + maxi(1, ticks) - 1
				var own := last + EDGE_OWN_TICKS
				ev.append_array(PackedInt64Array([8, start - 1, key, 2, dist, own, 0, 0]))
				ev.append_array(PackedInt64Array([8, last, key, 2, 0, own, 0, 0]))
				counters["ef_runs"] += 1
				if open_hold:
					_edge_learn(key, dist)
			elif dist == -1:
				var typical := _edge_typical(key) if open_hold else -1
				if typical >= 0:
					# (open-hold) the lane's typical burst, then held (the closing record puts it right)
					ev.append_array(PackedInt64Array([8, start - 1, key, 2, typical, start + ticks + EDGE_OWN_TICKS, 0, 0]))
					counters["ef_open_held"] += 1
				else:
					ev.append_array(PackedInt64Array([8, start - 1, key, 1, 0, start + ticks + EDGE_OWN_TICKS, 0, 0]))
				counters["ef_open"] += 1
			else:
				# (a run under way: free from its start; none: the hold stays till the wire sees it move; mode 3 = the
				# ownership given back, no event)
				if ticks > 0:
					ev.append_array(PackedInt64Array([8, start - 1, key, 1, 0, 0, 0, 0]))
				ev.append_array(PackedInt64Array([8, start + ticks, key, 3, ticks if ticks > 0 else 0, -1, 0, 0]))
				counters["ef_backs"] += 1
			n += 1
		if edge_log and _edge_logged < 600 and not logged.is_empty():
			_edge_logged += 1
			print("[ef] k %d drawn %.1f eng %d queued %d recs %s" % [int(msg.get("k", -1)), edge_drawn, tick_nowait(),
				int(eng.call("tick_queued")), " ".join(logged)])
	if ev.is_empty():
		return 0
	if generation != _ef_join_gen and newest >= 0:
		_ef_join_gen = generation
		_ef_join_tick = newest
	var sync_join := ef_sync_join > 0 and (_ef_join_tick < 0 or maxi(newest, msg_k) - _ef_join_tick < ef_sync_join)
	var tw := Time.get_ticks_usec() if Probing.on else 0  # (the spike log's v2_ef_wait: the call, which in sync waits for the worker)
	if _async() and eng.has_method("schedule_async") and edge_sched != "sync" and not sync_join:
		eng.call("schedule_async", ev, PackedInt64Array(), false)
	else:
		eng.call("schedule", ev)
	if Probing.on:
		_ef_wait_note(Time.get_ticks_usec() - tw)
	return n


func ef_wait_line(now := Time.get_ticks_msec()) -> String:
	if _ef_wait_n <= 0 or _ef_wait_us.is_empty():
		return ""
	var a := _ef_wait_us.duplicate()
	a.sort()
	var secs := maxf(0.001, float(now - _ef_wait_t0) / 1000.0)
	return "[v2-efwait] mode %s n %d msgs/s %.2f p50 %d p99 %d max %d us total %.2f ms/s" % [edge_sched, _ef_wait_n,
		float(_ef_wait_n) / secs, a[a.size() / 2], a[mini(a.size() - 1, int(a.size() * 0.99))], a[a.size() - 1],
		float(_ef_wait_sum) / 1000.0 / secs]


## (spike log / stutter probe) One `ef` message's scheduling call in microseconds: the probe part `v2_ef_wait` and the run's list;
## `[v2-efwait]` (cumulative since the first message) printed every 10 s when legacy or explicit debug log is on
## (under `--pipe-warm-complete=on`, deferred to shutdown summary to avoid Windows `--log-file` flush stalls).
func _ef_wait_note(us: int) -> void:
	Probing.add("v2_ef_wait", Time.get_ticks_usec() - us)
	Probing.count("v2_ef_msgs")
	var now := Time.get_ticks_msec()
	if _ef_wait_n == 0:
		_ef_wait_t0 = now
		_ef_wait_print = now
	if _ef_wait_us.size() < EF_WAIT_MAX:
		_ef_wait_us.append(us)
	else:
		_ef_wait_us[_ef_wait_pos] = us
		_ef_wait_pos = (_ef_wait_pos + 1) % EF_WAIT_MAX
	_ef_wait_sum += us
	_ef_wait_n += 1
	if now - _ef_wait_print >= 10000:
		_ef_wait_print = now
		if not Switches.pipe_warm_complete() or edge_log or log_periodic:
			print(ef_wait_line(now))


## (open-hold) a closed run's distance noted for its lane (the last EDGE_HIST, capped at EDGE_HIST_MAX_KEYS).
func _edge_learn(key: int, dist: int) -> void:
	var h: PackedInt64Array
	if edge_hist.has(key):
		h = edge_hist[key]
		edge_hist.erase(key)
	else:
		h = PackedInt64Array()
		if edge_hist.size() >= EDGE_HIST_MAX_KEYS:
			var stale: Array = []
			for old_k: Variant in edge_hist:
				if not has_v2(int(old_k)):
					stale.append(old_k)
			for old_k: Variant in stale:
				edge_hist.erase(old_k)
			if edge_hist.size() >= EDGE_HIST_MAX_KEYS:
				var drop_n := edge_hist.size() - EDGE_HIST_MAX_KEYS + 1
				var oldest: Array = []
				for old_k: Variant in edge_hist:
					oldest.append(old_k)
					if oldest.size() >= drop_n:
						break
				for old_k: Variant in oldest:
					edge_hist.erase(old_k)
	h.append(dist)
	if h.size() > EDGE_HIST:
		h = h.slice(h.size() - EDGE_HIST)
	edge_hist[key] = h


## (open-hold) the median of the lane's last closed runs, -1 with none.
func _edge_typical(key: int) -> int:
	var h: PackedInt64Array = edge_hist.get(key, PackedInt64Array())
	if h.is_empty():
		return -1
	var a := Array(h)
	a.sort()
	return int(a[a.size() / 2])


## (M2 5.5) The Z drops' puts since the last call: [tick, item, lane key, place], cleared.
func take_drop_puts() -> Array:
	var out := drop_puts
	drop_puts = []
	return out


## (M2 5.5) The nearest lane on v2 to a point (x, y: 1/256 tile) within the bridge's drop reach (0.6 tile): [key, place,
## world x, world y (tiles)], or [] when none. The search of belt_items.gd's _drop_place over the lanes on v2.
func drop_point(x: float, y: float) -> Array:
	return _rt.call("drop_point", x, y)


## (M2 5.5) Where place `pos` of lane `key` is, in tiles (x, y), by the lane's own record (straight between its points).
func lane_point(key: int, pos: float) -> Vector2:
	return _rt.call("lane_point", key, pos)


## (--belt-v2-handover-sync) The square valid at min(floor(drawn_t), cap_t) so far-icon discard never races ahead of capture.
func drawn_square(drawn_t: float, cap_t: int) -> Vector3:
	if _sq_hist.is_empty():
		return square
	var lim := cap_t
	if drawn_t >= 0.0:
		lim = mini(lim, int(floor(drawn_t))) if cap_t > -1000000000 else int(floor(drawn_t))
	if lim <= -1000000000:
		return (_sq_hist[0] as Array)[1] as Vector3
	var keep_idx := -1
	for i in _sq_hist.size():
		var pair: Array = _sq_hist[i]
		if int(pair[0]) <= lim:
			keep_idx = i
		else:
			break
	if keep_idx >= 0:
		if keep_idx > 16:
			_sq_hist = _sq_hist.slice(keep_idx - 8)
			return (_sq_hist[8] as Array)[1] as Vector3
		return (_sq_hist[keep_idx] as Array)[1] as Vector3
	return (_sq_hist[0] as Array)[1] as Vector3


## Ids of the engine's lines with a piece in the bridge's square (the draw window), cached by generation and square.
func lines_drawn() -> PackedInt64Array:
	var key := [generation, patch_gen, square]
	if key == _drawn_key:
		return _drawn_lines
	var not_idle := (not bool(eng.call("idle"))) if sched_flush and eng.has_method("idle") else bool(eng.call("busy"))
	if lines_cache and hold_busy and _async() and not_idle:
		return _drawn_lines
	var t0 := Time.get_ticks_usec()
	_drawn_key = key
	if lines_cache:
		# (measuring, only while the spike log is on) `v2_lines_in` split: the lane table's cache sync (`v2_lines_in_rt`),
		# the wait for / apply on the engine's worker (`v2_lines_in_sync`, from the engine's own clock), the rest is the walk.
		var sync0 := 0
		if Probing.on:
			var trt := Time.get_ticks_usec()
			_rt.call("sync_line_cache")
			Probing.add("v2_lines_in_rt", trt)
			sync0 = int((eng.call("async_stats") as Dictionary).get("lines_in_sync_us", 0))
		var t1 := Time.get_ticks_usec()
		var out_c: PackedInt64Array = eng.call("lines_in_router", _rt, square.x, square.y, square.z)
		if Probing.on:
			Probing.prof["v2_lines_in_sync"] = int(Probing.prof.get("v2_lines_in_sync", 0)) \
					+ int((eng.call("async_stats") as Dictionary).get("lines_in_sync_us", 0)) - sync0
		_lc_gen = [generation, patch_gen]
		Probing.add("v2_lines_in", t1)
		_drawn_lines = out_c
		Probing.add("v2_lines_drawn", t0)
		return out_c
	var seen := {}
	var out := PackedInt64Array()
	for lane: int in v2_keys():
		var r := lane_rec(lane)
		if square.z >= 0.0 and (absf(r[6] / 256.0 - square.x) > square.z or absf(r[7] / 256.0 - square.y) > square.z):
			continue
		var li := int(eng.call("line_of", lane))
		if li >= 0 and not seen.has(li):
			seen[li] = true
			out.append(li)
	out.sort()
	_drawn_lines = out
	Probing.add("v2_lines_drawn", t0)
	return out

