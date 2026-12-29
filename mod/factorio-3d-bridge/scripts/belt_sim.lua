-- Belts for a client that simulates them itself (`bs` in its hello; docs/BELT-SIM-PLAN.md). The
-- client runs its own copy of Factorio's belt rules in step with the game, so the bridge sends each
-- lane once, as it is (its meta `lm` and its items `sl`, read on a tick it names), and after that
-- only what the belts themselves can't explain:
--
-- * Watched lanes, which something besides the belts touches: inserters' pickup and drop belts and
--   the belt behind a pickup belt, mining drills' drop belts, the belts next to loaders, splitters
--   and loaders themselves (until the client simulates them), belts with a circuit connection, and
--   the square's outermost ring (items leave it and come in from outside). Each is checked cheaply
--   every update (its count, front and back positions, items) and read in full when that changed,
--   sent in `sl` with the tick it was read on. (ins_driven: one watched for inserters alone is read
--   only when a hand took or put there, as its inserter's check shows.)
-- * Drift checks (`pc`): every other lane's cheap check about every PC_EVERY updates, which the
--   client compares with its own state at that tick; it asks again (`bre`) for lanes that differ.
-- * Anything built, mined, rotated or destroyed near a belt (tracker.listeners): those belts are
--   worked out again and their lanes sent again with `lm` and `sl`.
-- * Belts switched off or on by the circuit network (`of`).
-- * Lanes leaving the square, or whose belt is gone (`dl`).
--
-- The square grows ring by ring from the focus, its first loads nearest first, under a share of the
-- work budget (budget.lua) a tick and the client's cap (`bfar` m: items + lanes). Each update says
-- the square every lane of which is loaded (`fx`, `fy`, `fr`), the ticks between updates (`p`) and
-- the work it took (`w`). Nothing is carried forward: every read and check names its own tick.
-- With `/f3d-bs area trace` (M.OPTIONS) the square is only the scan's bound: what is loaded is the
-- near square (what the player sees), the belts feeding it back to their origins and the belts it
-- feeds a few belts on, so a belt that doesn't feed what is seen isn't loaded; fr is the near square.
--
-- Multiplayer: what is read and when (the scan, each belt's and lane's record, the queues) lives in
-- storage.f3d.bs and changes only from on_tick and events, from game reads. What is sent (the
-- message text being built) is module-local: a peer that loaded mid-update only sends less.

local registry = require("scripts.registry")
local transport = require("scripts.transport")
local world = require("scripts.world")
local map = require("scripts.map")
local rate = require("scripts.rate")
local mp = require("scripts.mp")
local tracker = require("scripts.tracker")
local budget = require("scripts.budget")
local profile = require("scripts.profile")
local perf = require("scripts.perf")
local teams = require("scripts.map_teams")
local write = require("scripts.belt_sim_write")
local options = require("scripts.belt_sim_options")
local sim_read = require("scripts.belt_sim_read")
local sim_watch = require("scripts.belt_sim_watch")
local sim_scan = require("scripts.belt_sim_scan")
local requeue = require("scripts.belt_sim_requeue")

local M = {}
-- Helpers and cold constants kept in one table (Lua 5.2's 200-local limit).
local H = {}
H.viewer = require("scripts.belt_sim_viewer")
H.note_count = profile.note_count
do
  local ok_cd, cd = pcall(require, "scripts.change_detect")
  if ok_cd and cd then
    H.change_detect = cd
  end
end
local actq_units = {}
local pays = setmetatable({}, { __mode = "k" })
H.pays = pays

local floor = math.floor
local ceil = math.ceil

-- Lane keys: unit number * LANE_KEYS + line index (a splitter has 8 lines).
local LANE_KEYS = write.LANE_KEYS
local S = write.S
local part_text = write.part_text
local part_bin = write.part_bin
local O = options.O
local ins_driven = options.ins_driven
local UNITS_PER_BUDGET_UNIT = options.UNITS_PER_BUDGET_UNIT
-- Watched lanes unchanged at their last quiet_after checks are checked every quiet_ticks (0: every
-- update), and a watched lane whose items all moved on alike (nothing came or went) isn't sent
-- (skip_flow): the client simulates that. (Fields for tests.)
M.quiet_after = 3
M.quiet_ticks = 12
-- An input spot an inserter or drill uses (an actor, checked itself every update: its hand, its
-- progress) is checked at once when one acted; quiet, it is checked again only every spot_quiet_ticks
-- otherwise, as a safety net. (Fields for tests.)
M.spot_quiet_ticks = 60
-- (ins_driven) An inserter at a belt watched for inserters alone is checked every update when `ins_eager` is on
-- (default on).
M.ins_eager = true
-- A lane read again for the client (`bre`) is read with the packed run it belongs to: at most this
-- many belts ahead and behind. (Tests: 0 turns it off.)
M.run_belts = 6
M.skip_flow = true
-- Each unwatched lane's drift check comes about every this many updates (by its belt's place in
-- the scan: a few each update).
M.pc_every = 32
-- A watched belt that changed has the belts it feeds read too (tails); one that settled, those round
-- it (settle_around). (Fields for tests.)
M.tails = true
-- Packed lanes at their end checked by their front item's id too (front_moved).
M.identity = true
M.identity_ticks = 12
-- Work units an update for reads made for accuracy alone (extra_left).
M.extra_units = 2000
-- Work units an update for crossing hints and their id checks (hint_left): their own share, so the
-- extra_units spent on pc_ids, tails and rereads first cannot starve them.
M.hint_units = 400
-- Lanes leading out that only moved on send their wall alone (`ew`).
M.edge_walls = true
-- First loads' units a tick, instead of the budget's share (tests).
M.load_cap = nil
M.settle_around = true
-- Inserters and drills this far outside a chunk can use its belts (a long-handed inserter reaches 2
-- tiles, a big drill drops 3.5 from its centre; modded ones a little more).
H.REACH = 6
-- Work units of ~2 us (as belt_items.lua's): a lane checked (count, front, back, items), a line
-- object, an item read and written, a lane's meta (three positions, its kind), a belt worked out
-- (its neighbours and targets), a belt found or ranked in a scan.
local CHECK_UNITS = 3
local ITEM_UNITS = 4
H.META_UNITS = 4
H.WATCH_UNITS = 6
local TARGET_UNITS = 2
local FIND_UNITS = 5
local SCAN_UNITS = 0.25
local SKIP_UNITS = 0.05
-- First loads take at most this share of the work budget a tick, and at least LOAD_MIN units.
H.LOAD_SHARE = 0.5
H.LOAD_MIN = 400
-- Steady work (checks, re-reads) a tick, at least; spread over the update's ticks from what the
-- last update took. On the due tick what is left is done up to DUE_BURST of that.
M.units_per_tick = 600
H.DUE_BURST = 3
-- (pace) The queue's share a tick: what is left of the last update's queue work times PACE_MARGIN over the ticks left
-- before the due one, at least PACE_MIN units.
H.PACE_MARGIN = 1.25
H.PACE_MIN = 200
H.PACE_MIN_CALLS = 16
-- A scan is made again whenever the focus moves a tile, anything is built or removed, the radius or
-- cap changes, and at least every SCAN_EVERY updates (belts appearing without an event).
H.SCAN_EVERY = 64
-- Lanes a `bre` may ask for at once.
H.BRE_MAX = 512
-- Lanes asked for again that may wait for their turn (bre_cap) at once. Three quarters of a power of two, never one itself:
-- once the queue is full each lane asked for drops the oldest, and Lua gives a table just the power of two its live
-- entries need. At 2048 it had no room to spare, so every one of these inserts built the queue's four tables anew (0.4 ms):
-- a client asking for 10,000 lanes in one frame stopped the game for 5 seconds.
H.BRE_KEEP = 1536

-- What has been read and checked, since loading: module-local, for /c probes and tests.
M.counts = { checked = 0, changed = 0, quiet = 0, flow = 0, scan_moved = 0, scan_dirty = 0, scan_other = 0, read = 0, loaded = 0, meta = 0, pc = 0, dl = 0, of = 0, scans = 0, items = 0 }

-- Run-time switches (`/f3d-bs`, docs/RUNNING.md): each fix here can be turned off, the old behaviour
-- back, to test them one by one. feed_edges: lanes fed from outside what is sent checked on every
-- update's tick, never quiet; full_area: every belt within the belt item distance (off: the client's
-- Belt updates cap and the focus radius bound it, as before); inputs_first: inserters and drills
-- checked themselves, waking their belts, input spots first, the accuracy extras outside the steady
-- limit; line_rereads: `bre` lanes read in groups on one tick with their packed runs; bound: the share
-- of the work budget the belts' work a tick may take before the square is cut (0: never cut). One set
-- for every client, in storage.f3d_bs, changed only by the command; read into O at each tick's start.
-- Cost switches (each off: as before): actor_backoff: idle inserters checked less often, drills about
-- when their progress comes round (actor_check); drift_far: drift checks every pc_every updates within
-- DRIFT_NEAR tiles, half as often to twice that, a quarter as often beyond (make_queue); bre_cap: at most
-- this many lanes the client asked for again read an update, in the order asked, the rest waiting
-- their turn (at most BRE_KEEP; 0: all at once); quiet_backoff: watched lanes that stood for long checked less often (quiet_for).
-- pc_ids: every packed lane's drift check carries its front and back items' ids (`pu`), outside the
-- extra_units share (off: only while that share has room, as before: almost never at 160 tiles, so a
-- packed lane the client had a whole gap or more off by its ids, its places right, never showed). Off
-- by default: live at -62,-26 it changed nothing seen (visible 90.3 / 90.3%, Hold 60 UPS 92.1 / 92.7%).
-- hold_inputs: a splitter's input lane found unchanged at its check, as the client's last read of it left
-- it (a packed one by its front and back items' ids too), is sent in `sh`: the client holds its items
-- there (they don't cross into the outputs) until its next read, and puts back any it moved meanwhile.
-- The game's own update order holds a backed-up balancer's input a tick or more where the rules let
-- its item go (docs/BELT-RULES.md section 6); unseen, the client's balancers drained where the game's
-- stood and nothing sent it again (a watched lane is sent only when the game's changes).
-- area (the owner's design, docs/BELT-SIM-PLAN.md's trace round): `square` loads every belt within the
-- belt item distance; `trace` loads the belts within trace_near tiles of the focus (what the player sees
-- at the client's normal zoom: about 107 x 60 tiles), the belts feeding those traced back to their
-- origins (at most trace_hops belts back: an origin is a belt nothing loaded feeds, where the actors
-- that put items on it are checked), and the belts they feed trace_down belts on (where the line is
-- cut the exit lane's wall is watched every update, `ew`). Everything else within the belt item
-- distance is left out: the scan square (fr still says the square every belt of which is loaded, now
-- trace_near at most) stays the scan's bound. checkpoints: the lanes where our copy of the belt rules
-- is known to differ from the game by a tick (a splitter's inputs, a lane an inserter takes from, an
-- underground entrance an inserter drops on) are checked every update, never quiet, packed ones by
-- their ids, instead of trusting the simulation there between quiet checks. crossings sim|game (the
-- cross round): with game, every splitter's output lanes (lines 5-8, a lane splitter's 3-4) are checked
-- on every update, never quiet, a packed one by its ids, and read whenever anything but an even flow
-- happened, so the client gets each crossing within an update of the game making it (as `sl`); with sim
-- they are watched as any other lane (quiet when standing, read when changed). hints (the default, the
-- splitter crossing hints round, with the client's --belt-sim-split-hints): outputs watched as under sim (quiet
-- when standing), but whenever a splitter side's outputs changed, unless its lanes are all packed end to end with
-- one kind of item (split_packed: those the client draws alike whichever way they cross), a few `sx` records go
-- (bs.sx: the items on each output and at each input's front, by unique id; inputs never sent in full); an output
-- packed with mixed items is checked by its ids too, so a packed flow sends its hints and no sl. Hints and those
-- id checks come out of hint_units (their own bounded share, none once the square is cut), and go only to a client
-- that reads them (JSON, or binary wire version 5 or later): the client holds an item a hint still has at an
-- input's front and sends one into the output a hint has it on (docs/BELT-RULES.md section 6: the game's hidden
-- update order). The old way: `/f3d-bs crossings sim` with the client's --belt-sim-split-hints=off.
-- sx_packed (the T6 round, on; off: as before): a side that goes without hints (packed with one kind, or over
-- hint_units) sends packed rows in sx to a client whose hello says `sxp`, [unit, side, tick, -1, since, f0, f1]: the
-- items at its inputs' fronts on this tick (from the watch's own reads and id checks, else their ids read for it out
-- of sx_units, 3000 an update: sides whose outputs changed first), each held only once it has stood (read unchanged
-- at 2 checks running; a flowing input sends 0, nothing held), sent when that changes and every sx_beat ticks (300).
-- The client holds those items until a row names another front, the old one free from since + 1 (the last tick it was
-- read there): a backed-up balancer's input that the game holds for hundreds of ticks is held there too, instead of
-- crossing whenever the client's outputs have room. Such a side's inputs get no `sh` (the rows hold them; an `sh`
-- after a flow seen by ids alone put the lane back as its last read had it), and a splitter whose rows hold a front is
-- never passed over as quiet, so its crossing is seen within an update. A standing packed side sends no byte between
-- beats (its two front ids read an update). b.sxp (storage, per client). A side hinted again, far, or with the switch
-- off ends with a row of no fronts.
-- own_rate: the updates follow their own rate.lua job (`bs`: tier 3, at most 12 ticks), so the client's
-- `rate` levels 1-2 (Hold 60 UPS's first steps) leave them at every f3d-detail-interval ticks and level 3
-- doubles them once; off, they follow the glided belt items' job (`bi`: tier 1, 12, 24, 48 ticks), as
-- before, which under Hold 60 UPS read every input spot only once in 24-48 ticks and left the owner's
-- bus with gaps along every lane (rate.lua's top). period_max (the belt-rate round): the longest period
-- `bs` is stretched to under `rate`, in ticks: 6 (the default, the detail interval) means never stretched,
-- every level leaves the updates at 6 ticks; 0 is rate.lua's own max for `bs`, 12 at level 3, as before.
-- Measured live at -62,-26 (Hold 60 UPS, the belt-rate round): 6 ticks at every level gave phantoms 1.7-1.8%
-- in 4 of 5 runs (one 2.4) against 1.9-2.6% in 6 runs at 12 ticks (the owner's gate is 2%), visible 96.1-96.4%
-- either way (the visible gap there isn't the period), for 1-2.5 ms a tick of bridge (bs.watch 2.0-2.3 -> 3.0-3.2)
-- and about 1 UPS (46.3-48.5 against 47.9-48.6 while scored); the alerts' pass (rate.lua `al`) and the client's
-- ladder (its `updates` steps skipped) pay part of it. 0 is the knob for a server that needs the 1-2 ms more.
-- drift_watched: watched belts' lanes (an inserter's or drill's belt, the belt behind a pickup belt, a
-- splitter, a loader, a wired belt) get drift checks (`pc`) in the same turns as the rest; off, as
-- before, they have none: a watched lane is sent only when the game's changes, so one the client got
-- wrong while the game's stood (a backed-up bus) stayed wrong, nothing telling the client to ask again.
-- Off by default: on the tick1 recording at -62,-26 (the offline harness, 600 ticks after a fast first
-- load, bre answered) it sent a third more drift checks and asks for nothing (by place 95.42 / 95.49% off,
-- phantoms 2.21 / 2.17%).
-- walk_load (the walk round): while the square every belt of which is loaded reaches less than walk_near
-- tiles from the focus (walking, a jump: what the player sees isn't all loaded yet), first loads get at
-- least walk_load units a tick instead of their share of the work budget (LOAD_MIN at Hold 60 UPS's
-- budget floor). Walking laps at -62,-26 with the character's own speed, the bridge loaded about 14
-- lanes a tick, under what the view brought in along the bus: the loaded square fell to 4-8 tiles and
-- the view showed a third of the bus. 0: as before.
-- send_cap (the perfbridge round): an update's parts are sent over the ticks that follow its due tick,
-- about this many bytes a tick (one part at least), oldest first, instead of all on the due tick. Every
-- part is about 28 KB and Windows gives the client's UDP socket 64 KB: of two or more sent in one tick
-- all but the first two were lost whenever the client didn't read between them (0.1-1% of parts at
-- -62,-26, always an update's last parts), and the due tick carried their whole text cost (bse.text,
-- 7-16 ms). The parts' tick `k` is the update's still. Under a cap below 30000 the parts are made
-- smaller with it (about cap / 7.5 numbers: a number is ~7 bytes), so a tick's bytes stay near the
-- cap. 0: all on the due tick, as before.
-- pace (the laptop UPS round, on): the steady queue (asked lanes, watched belts, drift checks, actors, far checks)
-- is spread evenly over the update's ticks before the due one: a tick does at most what is left of the last
-- update's queue work (b.qlast, times PACE_MARGIN) over the ticks left, PACE_MIN at least. Its limit, steady_units,
-- comes from the whole update's work (first loads, edges, the parts' text), so the queue ran in its first two
-- ticks and the next three did nothing (belt_items 9-17 ms on the round's first tick, under 0.4 the three after, at
-- -62,-26). The same checks and reads, in the same order, sent on the same due tick. Off: as before.
-- extra_spread (the perfbridge2 round): the reads made for accuracy alone (extra_units an update: the
-- packed runs round asked lanes, tails, reads round a settled belt) are spread over the update's ticks,
-- extra_units / (period - 1) a tick at most, the rest of the queue waiting a tick (never on the due
-- tick). Off: they land wherever their step comes, which for the asked lanes' runs was all on the
-- round's first tick (bs.bre 6-11 ms there at -62,-26, the update's worst tick after the due one).
-- The 0.2.1 hotfix's housekeeping (bridge.md change 3; each off: as before): quiet_first: a watched belt
-- whose lanes are all quiet is passed over before its `valid` is read (do_step); watch_nosort: the
-- watched belts' order made without a Lua comparator (number sorts of scan indices, watch_order) and made
-- again only when the watched set, a spot or the scan changed, not whenever any belt loaded; the actors'
-- list walked to its length at the round's start instead of copied (make_queue); scan_step: a new scan
-- when the focus moved max(1, r / 32) tiles (11 at 352) instead of every tile (each scan walks the whole
-- square three times: 7.5 ms an update on laps); far_load_cap: first loads of belts past walk_near get
-- LOAD_MIN units a tick unless the work budget is idle, instead of half of it (0.98 ms a tick on laps,
-- nearly all for belts coming in at the far edge), once the client's square has been loaded whole
-- (b.whole): capped from the join on, a cached join's belts finished loading at 23-27 s instead of 9.6
-- with no better UPS meanwhile (art-src/perf-plans/after.md 2). two_call (on since that measurement: 0.35
-- ms a tick less, as many items drawn): a watched lane's check reads its count and front first, the full
-- check only when either changed (two_call_line). A save that set it keeps its own value (storage.f3d_bs
-- holds only what /f3d-bs set). far_tier (bridge.md change 8; off: it changes when far belts are read): the watched
-- belts and the inserters and drills using belts at far_ring tiles or more from the focus are checked in turn,
-- far_units belt units an update (1200), a cursor carrying on where the last update stopped (far_split), instead of
-- every one every update; within far_ring as before. Far watches skip downstream tail catch-up and `read_runs`,
-- and `bre` asked groups run nearest-first by scan index. The whole square stays loaded and simulated; a far input
-- spot is read every few updates, an actor just before its belt, so one that acted wakes its belt in the same
-- pass.
-- target_spots (on; off: as before): an inserter's or drill's belt is its pickup or drop target when the game
-- has that set and alive, else the belt on the tile of its pickup or drop spot (spot_belt). In 2.1 a drill has
-- no drop_target until it first puts something out (and a replaced target is a dead entity until then), and a
-- chunk's targets are read once and kept (bs.bt), so a drill placed before its belt, or a belt laid or replaced
-- under a drill, was never an input spot: its belt wasn't watched and its items reached the client only when
-- a drift check happened on one and the client asked again (a fresh world: a fifth of a drill's line drawn near
-- the drill, none of it under 650 ms hitches). An actor still without a target at an end is looked at again
-- every RETRY_TICKS (retry_targets), so one whose belt comes without an event is found too.
-- drill_tails (on; off: as before): a drill seen to have put out (its progress gone round) has its drop belt read
-- and the belts that one feeds, as far as an item can have gone since the drill's check before (the tails a changed
-- watched belt gets). A drill's item sits on its drop lane only until it runs off it (21 ticks on a yellow belt from
-- a burner or electric drill's spot) and the progress goes round a tick after the drop, so a check of the drop lane
-- alone found it empty whenever the drill's check came that late after the drop; the drill's period being a whole
-- number of updates, that was every drop of the run, and the client never heard of them but by drift checks.
-- built_now (on; off: as before, K16, K22): a belt built, rotated, replaced or removed is worked out on the next tick
-- (built_now()), not at the next round's scan of the whole square: one built inside the square is loaded there and
-- then (lm, sl, read on that tick), the loaded belts round it read again with it (its feeders and what it feeds,
-- an underground's other end, those forget_touched lists), a removed one's lanes leave (dl), and a loaded belt
-- under a new one whose entity is gone (a fast-replace raises nothing for it) is dropped. Before, a belt built
-- waited for the round's start, then for any scan in progress and a scan of its own, each reading at most
-- SCAN_FINDS chunks a tick whose lists had expired (empty ones too): at a belt item distance of 320 a new belt
-- reached the client 9-200 ticks after it was built, at 640 up to 550, and meanwhile the line it extended stood
-- in Zenith while it ran on in the game. A belt loaded so is kept by the scans that began before it was (it isn't
-- in them); the scan asked for finds it.
-- lane_next (on; off: as before, E31): each lane's `lm` next says whether that lane leads out of what is sent, from
-- the belt its own items leave into (a splitter's output lanes each by their half, found by where they end), and is
-- sent again (lm with sl, on that tick) whenever that changes: when the belt it feeds loads (its next no longer
-- negative) or leaves (negative, in the same tick as that belt's dl), and once a lane's next is found otherwise than
-- the client was told (a look at every drift check, each lane leading out and each watched belt checked: counts
-- next_fix). A lane read twice in one tick sends its meta with the second read too (a reload after a catch-up's read
-- lost its lm: a belt turned or its next changed kept its old meta in Zenith), and reloads a round didn't get to
-- wait for the next round instead of being dropped. Off: a belt leading out had every exit lane -1 (oset); a belt
-- loading read its feeders' lanes without their meta, so the -1 stayed (the chain's first loads leave every fourth
-- ring of a line going outwards loaded before its next, and the square's edge does the same at every step walked),
-- and one leaving had its feeders' -1 sent only at the next round's reload (the lanes said 0 meanwhile).
-- ins_driven (off until measured live; off: as before, the owner's idea): a belt watched for its inserters alone (an
-- inserter's pickup or drop belt, the belt behind a pickup belt; rec[16]: not a drill's drop belt, no splitter, loader,
-- loader's neighbour or circuit) gets no look an update. Its lanes are checked when one of its inserters' checks (the
-- actors', every update) finds the hand's count up (a take: the pickup belt and the belt behind it) or down (a put:
-- the drop belt) and read in full, but for a lane holding items that stands as its last read left it, the belts they
-- feed too as far as an item can have gone since the hand's check before (the tails a changed watched belt gets: an item
-- taken as it left the belt is on the next one in the client's simulation; event_belt), then watched as before for
-- ins_window updates (20; 0: not) or until its lanes settle (the reads while a hole closes up or a put runs on, and the
-- settled read: Zenith's lattice takes a packed lane's motion and phase from the bridge's reads; bs.iwin: unit -> the
-- last update of its window). Offline at 6 updates the busy line-end scene's phantoms were 0.24% (0.16% at 20,
-- 0.07% with the switch off) for about 5% less work. An inserter at such a belt is checked every update (no
-- actor_backoff: a take and a put between two backed-off checks would leave the count as it was). Those belts get
-- drift checks (`pc`) as unwatched ones do: the safety net for what a hand's count doesn't show. Offline, four
-- line-end scenes (tools/belt_line_end.py, every belt in them an inserter's): belt work 39-54% less, lane reads 50-74%
-- fewer; the client's simulation by id 99.86-100% (99.99-100% off); drawn, the game's items seen as often (98.8-99.6%),
-- phantoms 0.06-0.14% -> 0.15-0.21%.
-- The actors' checks are the bridge's own reads (in storage, the same on every peer), not inserters.lua's `ie`
-- events, which are module-local by design. Needs inputs_first (the actors' checks); off under checkpoints (which
-- checks pickup lanes every update). ins_ho (on; only under ins_driven): a put by an inserter inside inserters.lua's
-- square (the detail radius round the focus, no remote view) for a client taking `ie` and `ho` isn't read: the client
-- got the item itself (PLACED, its lane, place and id).
-- quiet_pc (on; off: as before, every unwatched lane's drift check each pc_every updates): an unwatched belt whose
-- drift check found nothing to change since its last (no full read of its lanes, no `bre` for them, nothing built,
-- changed or acting next to it) has its next drift check twice as far off, up to quiet_pc_max ticks (3600, a minute:
-- the owner's safety limit; near or far). Any touch puts it back to every turn (wake): a full read of one of its lanes
-- (asked, run, tail, settle, reload), a watched belt behind it that changed or was put on (its tails' belts), a wired
-- belt behind it switched on or off, a splitter behind it set again (tracker.configure_listeners). Offline a lane
-- nothing touches stays the game's for 30 minutes with no reads at all (belts-quiet-reads-rd); its drift checks were
-- 35-46% of a quiet line's belt work and 77% of its bytes. Kept in the belt's record (storage, game.tick), the same
-- on every peer.
-- near_spool (on; off: as before): belts built, replaced, rotated or removed on a non-`due` tick (`built_now`) emit
-- their live `lm`/`sl`/`dl`/`of` edits straight to the front of `spool` (after any in-progress multi-part update's
-- remaining parts, never splitting an already-started update) and flush within `send_cap` instead of waiting for the
-- next `due` tick, and multi-part `bs` updates pack near-ring belts (<= `walk_near` of `sc.fx, sc.fy`) into earlier
-- parts ahead of outer-ring parts.
-- Walking churn round (/f3d-bs):
-- scan_step_wide (on; off: old max(1, r / 32) step), scan_step_min (12): when scan_step and scan_step_wide are on,
-- uses step = min(max(1, bound_r / 2), max(scan_step_min, r / 12)), reducing full new_scan() cadence while walking
-- without leaving inner visible belts behind. Only scan_step_wide off restores the old r / 32 step (scan_step_min 0
-- clamps to 1 while scan_step_wide is on).
-- drop_margin (16; 0: off): extra ring of tiles past sc.r kept before dropping exiting belts when walking at full square.
-- take_slice (on; off: synchronous drop/prune and load_i = 1): slices take_scan() belt drops and chunk/actor cache
-- pruning across ticks, advances b.load_i past already-loaded inner belts, and derives b.edge from cum[ring] > cap
-- when skipping inner rings so the belt cap (`full_area off`) keeps holding.
-- load_budget (on; off: fixed walk_load / LOAD_MIN): load_limit_now() caps walk_load and far loads by budget.left() headroom with a near floor (200).
-- edge_budget (on; off: single-tick unbudgeted): check_edges() caps and slices edge checks across ticks under budget headroom.
-- bre_coalesce (on; off: linear scan/shift in b.breq): O(1) coalesced two-tier asked-lane queues (b.breq_hi / b.breq_lo) with O(1) dedup/promotion in b.bre / b.bre_seq.
-- actq_live (on; off: full b.alist scan every update): dense active polling list (b.poll_alist + b.poll_aidx swap-remove) excluding sleeping/scheduled actors.
M.OPTIONS = options.OPTIONS
M.OPTION_ORDER = options.OPTION_ORDER
M.OPTION_VALUES = options.OPTION_VALUES

for _, name in ipairs({ "bre_coalesce", "actq_live" }) do
  if options.OPTIONS[name] == nil then
    options.OPTIONS[name] = true
    options.OPTION_ORDER[#options.OPTION_ORDER + 1] = name
  end
end

-- `/f3d-bs [name value]`: sets a switch (on/off, a number for bound, `default` for its default) and
-- says them all. Returns the lines to print.
function M.option_command(param)
  if type(param) == "string" and param:match("^viewer%s") then return H.viewer.command(param) end
  return options.option_command(param, M)
end

local function chunk_key(x, y)
  return (floor(x / 32) + 32768) * 65536 + (floor(y / 32) + 32768)
end

-- The tile a place is on, as one number (bs.at).
local function tile_key(x, y)
  return (floor(x) + 2097152) * 4194304 + (floor(y) + 2097152)
end

local function state()
  local s = storage.f3d
  local b = s.bs
  -- (A save from before lanes leading out were kept, or before input spots woke their belts:
  -- everything is sent again.)
  -- (lane_next: or before each belt kept where its lanes' items go, bs.nref.)
  if b and not (b.oset and b.iset and b.actors and b.alist and b.aseen and b.wake and b.bre and b.nref) then
    b = nil
  end
  if not b then
    -- (nref: loaded belts whose lanes' next may have changed (a belt they feed left), their lanes looked at again
    -- before the tick ends: next_refresh.)
    b = { belts = {}, lanes = {}, count = 0, work = 0, wset = {}, cset = {}, oset = {}, iset = {}, bre = {}, reload = {},
      actors = {}, belt_actors = {}, act_belt = {}, alist = {}, aseen = {}, wake = {}, nref = {} }
    s.bs = b
  end
  return b
end

-- The actors' list: each once, in the order they came (loads go nearest first); one gone stays
-- listed until the list is made again, and is passed over.
local function enlist(list, seen, unit)
  if not seen[unit] then
    seen[unit] = true
    list[#list + 1] = unit
  end
end

---------------------------------------------------------------------------------------------
-- Belts by chunk, and what inserters and drills use: kept in storage, forgotten round anything built
-- or removed.

-- Each chunk's belts (bs.bc: chunk -> {tick, {belt, unit number, x, y}, ...}), searched again every
-- CHUNK_REFRESH ticks or so (by the chunk's key: belts something built without an event).
H.CHUNK_REFRESH = 600
local EMPTY_T = {}
local ACC_WANTED_KEY = { reload = "acc_reload_wanted", bre = "acc_bre_wanted", watch = "acc_watch_wanted", drift = "acc_drift_wanted" }
local ACC_LEFT_KEY = { reload = "acc_reload_left", bre = "acc_bre_left", watch = "acc_watch_left", drift = "acc_drift_left" }
local FS_MISS_KEY, FS_C_KEY, FS_R_KEY = {}, {}, {}
for k = 0, 16 do
  FS_MISS_KEY[k] = "fs_miss" .. k
  FS_C_KEY[k] = "fs_c" .. k
  FS_R_KEY[k] = "fs_r" .. k
end
local BELTISH = { ["transport-belt"] = true, ["underground-belt"] = true, ["splitter"] = true, ["lane-splitter"] = true,
  ["loader"] = true, ["loader-1x1"] = true, ["linked-belt"] = true }
local LOADERS = { ["loader"] = true, ["loader-1x1"] = true }
local function held_count(e)
  local stack = e.held_stack
  return stack.valid_for_read and stack.count or 0
end
local function drill_progress(e)
  local m = e.mining_progress
  return m + e.bonus_mining_progress, m
end

-- (hand_keep) An inserter's hand, asked of the stack kept from last time: measured in 2.1, it goes on showing what the hand
-- holds while the inserter stands, at a tenth of the time, and `held_stack` makes a new game object at every read. By actor,
-- weak; never saved.
local hands = setmetatable({}, { __mode = "k" })
local function hand_count(e, a)
  local stack = hands[a]
  if not (stack and e.valid and stack.valid) then
    stack = e.held_stack
    hands[a] = stack
    M.counts.hand_new = (M.counts.hand_new or 0) + 1
  end
  return stack.valid_for_read and stack.count or 0
end

-- The actor's value now, or nil when it is gone (or can't be read); a drill's mining progress alone
-- second.
local function actor_value(a)
  local ok, v, m = pcall(a[4] and drill_progress or O.hand_keep and hand_count or held_count, a[1], a)
  if ok then
    return v, m
  end
  return nil
end

-- (target_spots) The belt on the tile of an inserter's pickup spot (drop false) or an inserter's or drill's
-- drop spot, or nil.
local function spot_belt(surface, e, drop)
  local ok, q = pcall(drop and H.get_drop_pos or H.get_pickup_pos, e)
  if not (ok and q) then
    return nil
  end
  local x, y = floor(q.x or q[1]), floor(q.y or q[2])
  for _, belt in pairs(surface.find_entities_filtered({ area = { { x + 0.3, y + 0.3 }, { x + 0.7, y + 0.7 } },
      type = registry.belt_types() })) do
    if belt.valid and belt.unit_number and BELTISH[belt.type] then
      return belt
    end
  end
  return nil
end

-- An actor's pickup (drop false) or drop target: the game's when it is set and alive, else (target_spots) the
-- belt on its spot. Second: whether it has none (no target, no belt on the spot: looked at again later); third:
-- whether its spot was looked at (a search: its units).
local function target_of(surface, e, drop)
  local t
  if drop then
    t = e.drop_target
  else
    t = e.pickup_target
  end
  if t and t.valid then
    return t, false, false
  end
  if not O.target_spots then
    return t, false, false
  end
  local belt = spot_belt(surface, e, drop)
  M.counts.spot_looks = (M.counts.spot_looks or 0) + 1
  if belt then
    M.counts.spot_targets = (M.counts.spot_targets or 0) + 1
  end
  return belt, belt == nil, true
end

-- Actors without a target looked at again (retry_targets): every RETRY_TICKS, at most RETRY_MAX a round (the rest
-- the round after). bs.retry: unit -> {entity, chunk key, tick it is due, pickup end open, drop end open};
-- bs.retry_q: due tick -> units (an entry is due on the tick it says: one moved since is passed over there), so a
-- round looks only at the ticks since the last (at -62,-26 the list held 96-250).
H.RETRY_TICKS = 300
H.RETRY_MAX = 64

local function retry_at(b, u, ent, due)
  ent[3] = due
  b.retry = b.retry or {}
  b.retry[u] = ent
  b.retry_q = b.retry_q or {}
  local list = b.retry_q[due]
  if not list then
    list = {}
    b.retry_q[due] = list
  end
  list[#list + 1] = u
end

-- The chunk's belts that inserters and drills take from (2) or put on (1): read once, kept. Those
-- inserters and drills (actors) go in bs.actors: {entity, pickup belt's unit number or false, drop
-- belt's or false, a drill, value at its last check}, listed in bs.alist. (target_spots: those without a
-- target at an end, belt or other, in bs.retry by unit: {entity, chunk key, tick to look again, pickup end
-- open, drop end open}.)
local function targets_of(b, surface, x, y)
  b.bt = b.bt or {}
  local key = chunk_key(x, y)
  local t = b.bt[key]
  if t then
    t.seen = game.tick
    return t, 0
  end
  -- (t.d: the belts here a drill drops on; t.dv: the list says so, a chunk read before it doesn't. ins_driven.)
  t = { dv = true, iv = true, seen = game.tick }
  local x0, y0 = floor(x / 32) * 32, floor(y / 32) * 32
  local found = surface.find_entities_filtered({ area = { { x0 - H.REACH, y0 - H.REACH }, { x0 + 32 + H.REACH, y0 + 32 + H.REACH } },
    type = { "inserter", "mining-drill" } })
  local function mark(e, flag)
    if e and e.valid and e.unit_number and BELTISH[e.type] then
      local p = e.position
      if chunk_key(p.x, p.y) == key then
        t[e.unit_number] = math.max(t[e.unit_number] or 0, flag)
        return e.unit_number, true
      end
      return e.unit_number, false
    end
    return false, false
  end
  local units = FIND_UNITS + #found * TARGET_UNITS
  local spots = O.target_spots
  for _, e in pairs(found) do
    local drill = e.type ~= "inserter"
    local pick, here1 = false, false
    local open_p, looked_p = false, false
    local pt = nil
    if not drill then
      pt, open_p, looked_p = target_of(surface, e, false)
      pick, here1 = mark(pt, 2)
    end
    local dt, open_d, looked_d = target_of(surface, e, true)
    local drop, here2 = mark(dt, 1)
    if drill and here2 then
      t.d = t.d or {}
      t.d[drop] = true
    end
    -- (t.ins: the belts here an inserter uses (sched: a drop belt only drills put on isn't watched every update).)
    if not drill then
      t.ins = t.ins or {}
      if here1 then
        t.ins[pick] = true
      end
      if here2 then
        t.ins[drop] = true
      end
    end
    -- (Units only for the spots looked at: an actor whose targets are set costs what it did.)
    if looked_p then
      units = units + TARGET_UNITS
    end
    if looked_d then
      units = units + TARGET_UNITS
    end
    local u = e.unit_number
    if spots and u then
      if open_p or open_d then
        retry_at(b, u, { e, key, 0, open_p, open_d }, game.tick + H.RETRY_TICKS)
      elseif b.retry then
        b.retry[u] = nil
      end
    end
    if u and (here1 or here2) then
      local a = { e, pick, drop, drill }
      a[5] = actor_value(a)
      if not drill then
        local other = (pick and not drop) and dt or (drop and not pick) and pt or nil
        H.set_machine_end(a, other)
      end
      local old = b.actors[u]
      if old then
        if (old[2] ~= pick or old[3] ~= drop) and H.cancel_actor then
          H.cancel_actor(b, u)
        end
        if H.unindex_actor_belt then
          H.unindex_actor_belt(b, u, old)
        end
      else
        b.actors_n = (b.actors_n or 0) + 1
      end
      b.actors[u] = a
      if H.index_actor_belt then
        H.index_actor_belt(b, u, a)
      end
      enlist(b.alist, b.aseen, u)
      b.aver = (b.aver or 0) + 1
      if H.cert and H.cert.on(b) then
        if old then
          H.cert.on_actor_change(b, old[2], old[3])
        end
        H.cert.on_actor_change(b, a[2], a[3])
      end
      -- (sched: a drill (re)armed on the schedule, its rate measured again.)
      if drill then
        H.sched.arm(b, u, a)
      elseif O.mach_anchor then
        -- (mach_anchor: an inserter between a machine and a belt grouped by its machine anchor.)
        H.anchor.register(b, u, a)
      else
        -- (sched_mach: an inserter between a machine and a belt (re)armed as a machine chain, belt_sim_sched.lua.)
        H.sched.arm_mach(b, u, a)
      end
      if H.sync_poll_actor then
        H.sync_poll_actor(b, u)
      end
      -- (t.a: the actors this chunk listed, forgotten with it: take_scan.)
      t.a = t.a or {}
      t.a[#t.a + 1] = u
      units = units + TARGET_UNITS
    elseif u and b.actors[u] then
      if not pick and not drop then
        if H.drop_actor then
          H.drop_actor(b, u, false)
        end
      elseif (pick and b.belts[pick]) or (drop and b.belts[drop]) then
        local old = b.actors[u]
        local a = { e, pick, drop, drill }
        a[5] = actor_value(a)
        if not drill then
          local other = (pick and not drop) and dt or (drop and not pick) and pt or nil
          H.set_machine_end(a, other)
        end
        if (old[2] ~= pick or old[3] ~= drop) and H.cancel_actor then
          H.cancel_actor(b, u)
        end
        if H.unindex_actor_belt then
          H.unindex_actor_belt(b, u, old)
        end
        b.actors[u] = a
        if H.index_actor_belt then
          H.index_actor_belt(b, u, a)
        end
        b.aver = (b.aver or 0) + 1
        if H.cert and H.cert.on(b) then
          H.cert.on_actor_change(b, old[2], old[3])
          H.cert.on_actor_change(b, a[2], a[3])
        end
        if drill then
          H.sched.arm(b, u, a)
        elseif O.mach_anchor then
          H.anchor.register(b, u, a)
        else
          H.sched.arm_mach(b, u, a)
        end
        if H.sync_poll_actor then
          H.sync_poll_actor(b, u)
        end
      end
    end
  end
  b.bt[key] = t
  return t, units
end

-- One actor of bs.retry looked at (retry_targets). Returns the units.
local function retry_one(b, surface, u, ent, now)
  local r = b.retry
  local units = 0
  local e = ent[1]
  if not e.valid then
    r[u] = nil
  else
    -- (Only the ends that had no target: one whose other end is a belt already isn't touched again.)
    local open, belt = false, nil
    for x, drop in ipairs({ false, true }) do
      if ent[3 + x] then
        local tg, none = target_of(surface, e, drop)
        units = units + TARGET_UNITS
        ent[3 + x] = none
        open = open or none
        if tg and BELTISH[tg.type] then
          belt = belt or tg
        end
      end
    end
    if belt then
      -- (A belt not loaded yet came without an event: a scan to find it, as for one built.)
      M.counts.retry_found = (M.counts.retry_found or 0) + 1
      local p = e.position
      b.dirty = b.dirty or {}
      b.dirty[#b.dirty + 1] = { e.surface.index, p.x, p.y, u, not (belt.unit_number and b.belts[belt.unit_number]) }
      r[u] = nil
    elseif open then
      retry_at(b, u, ent, now + H.RETRY_TICKS)
    else
      r[u] = nil
    end
  end
  return units
end

-- (target_spots) The actors bs.retry holds whose look is due: one that has a belt at an end now (laid without
-- an event, or the game set its target since) is taken as touched, so its chunk's targets are read again and
-- the belts round it loaded again next round (forget_touched; a scan too when that belt isn't loaded). One whose
-- ends have targets now, or that is gone, leaves the list (take_scan drops those round chunks the square left).
-- Due ticks in order, units in order in each, so every peer looks at the same ones. Returns the units.
local function retry_targets(b)
  local r, q = b.retry, b.retry_q
  if not (r and q and O.target_spots) then
    return 0
  end
  local now = game.tick
  if not b.retry_ok then
    -- (Once, a save from an older bridge: those an error left in no queue.)
    b.retry_ok = true
    local us = {}
    for u, ent in pairs(r) do
      if ent[3] <= now and not q[ent[3]] then
        us[#us + 1] = u
      end
    end
    table.sort(us)
    for i, u in ipairs(us) do
      retry_at(b, u, r[u], now + 1 + i % H.RETRY_TICKS)
    end
  end
  local from = b.retry_from or now
  b.retry_from = now + 1
  local ticks = {}
  if now - from > H.RETRY_TICKS then
    -- (Rounds missed: every due tick, by the queue's keys.)
    for t in pairs(q) do
      if t <= now then
        ticks[#ticks + 1] = t
      end
    end
    table.sort(ticks)
  else
    for t = from, now do
      if q[t] then
        ticks[#ticks + 1] = t
      end
    end
  end
  if #ticks == 0 then
    return 0
  end
  local surface = world.surface()
  local units, n = 0, 0
  for _, t in ipairs(ticks) do
    local list = q[t]
    q[t] = nil
    table.sort(list)
    for _, u in ipairs(list) do
      local ent = r[u]
      if ent and ent[3] == t then
        if n >= H.RETRY_MAX then
          -- (Past the round's most: the next round.)
          retry_at(b, u, ent, now + 1)
        else
          n = n + 1
          units = units + TARGET_UNITS
          local ok, x = requeue.run(b, "target", u, retry_one, b, surface, u, ent, now)
          if ok then
            units = units + x
          else
            retry_at(b, u, ent, now + x)
            requeue.say()
          end
        end
      end
    end
  end
  return units
end

function H.bre_q_new()
  return { k = {}, s = {}, h = 1, t = 0 }
end

function H.bre_push_back(q, key, seq)
  local t = q.t + 1
  q.t = t
  q.k[t] = key
  q.s[t] = seq
end

function H.bre_push_front(q, key, seq)
  local h = q.h - 1
  q.h = h
  q.k[h] = key
  q.s[h] = seq
end

function H.bre_pop_live(b, q, tier)
  local k, s, bre, bseq = q.k, q.s, b.bre, b.bre_seq
  while q.h <= q.t do
    local h = q.h
    local key, seq = k[h], s[h]
    k[h], s[h] = nil, nil
    q.h = h + 1
    if key ~= nil and bre[key] == tier and bseq and bseq[key] == seq then
      if q.h > q.t then
        q.h, q.t = 1, 0
      end
      return key
    end
  end
  q.h, q.t = 1, 0
  return nil
end

function H.bre_compact(b, q, tier)
  if not q then
    return
  end
  if q.h > q.t then
    q.k, q.s, q.h, q.t = {}, {}, 1, 0
    return
  end
  if (q.t - q.h + 1) <= 2 * (b.bre_n or 0) + 256 then
    return
  end
  local nk, ns, nt = {}, {}, 0
  local k, s, bre, bseq = q.k, q.s, b.bre, b.bre_seq
  for i = q.h, q.t do
    local key, seq = k[i], s[i]
    if key ~= nil and bre[key] == tier and bseq and bseq[key] == seq then
      nt = nt + 1
      nk[nt], ns[nt] = key, seq
    end
  end
  q.k, q.s, q.h, q.t = nk, ns, 1, nt
end

function H.bre_sync_mode(b)
  if O.bre_coalesce then
    if not b.breq_hi then
      b.breq_hi = H.bre_q_new()
      b.breq_lo = H.bre_q_new()
      b.bre_seq = b.bre_seq or {}
      b.bre_seq_n = b.bre_seq_n or 0
      b.bre_n = b.bre_n or 0
      if b.breq then
        local queue, head = b.breq, b.breh or 1
        for k = head, #queue do
          local key = queue[k]
          if key ~= nil and b.bre[key] == true then
            b.bre_seq_n = b.bre_seq_n + 1
            b.bre[key] = "lo"
            b.bre_seq[key] = b.bre_seq_n
            H.bre_push_back(b.breq_lo, key, b.bre_seq_n)
            b.bre_n = b.bre_n + 1
          end
        end
        b.breq, b.breh = nil, nil
      elseif next(b.bre) and b.bre_n == 0 then
        local old = {}
        for key in pairs(b.bre) do
          old[#old + 1] = key
        end
        table.sort(old)
        for i = 1, #old do
          local key = old[i]
          b.bre_seq_n = b.bre_seq_n + 1
          b.bre[key] = "lo"
          b.bre_seq[key] = b.bre_seq_n
          H.bre_push_back(b.breq_lo, key, b.bre_seq_n)
          b.bre_n = b.bre_n + 1
        end
      end
    end
    return
  end
  if b.breq_hi or b.breq_lo then
    local old, bre = {}, {}
    if b.breq_hi then
      while true do
        local key = H.bre_pop_live(b, b.breq_hi, "hi")
        if not key then
          break
        end
        old[#old + 1] = key
        bre[key] = true
      end
    end
    if b.breq_lo then
      while true do
        local key = H.bre_pop_live(b, b.breq_lo, "lo")
        if not key then
          break
        end
        old[#old + 1] = key
        bre[key] = true
      end
    end
    b.breq, b.breh, b.bre = old, 1, bre
    b.breq_hi, b.breq_lo, b.bre_seq, b.bre_seq_n, b.bre_n = nil, nil, nil, nil, nil
  end
end

-- tracker.listeners: something was built, changed or removed. Belts, inserters, drills and loaders
-- round it are worked out again on the next tick (a removed one is gone by then).
local function queue_bre(b, q)
  H.bre_sync_mode(b)
  local asked = {}
  if O.bre_coalesce then
    local n = b.bre_n or 0
    local cap_n = tonumber(O.bre_cap) or 0
    if O.bre_bump and cap_n > 0 then
      cap_n = math.max(cap_n, floor(n / 8))
    end
    if b.bre_fit then
      cap_n = cap_n > 0 and math.min(cap_n, b.bre_fit) or b.bre_fit
    end
    if H.fsr and cap_n > 0 then
      local flat, tiers = {}, {}
      while true do
        local key = H.bre_pop_live(b, b.breq_hi, "hi")
        if not key then
          break
        end
        flat[#flat + 1] = key
        tiers[key] = "hi"
      end
      while true do
        local key = H.bre_pop_live(b, b.breq_lo, "lo")
        if not key then
          break
        end
        flat[#flat + 1] = key
        tiers[key] = "lo"
      end
      local held = H.fs_bre_take(b, flat, 1, cap_n, asked)
      b.breq_hi, b.breq_lo = H.bre_q_new(), H.bre_q_new()
      b.bre_seq, b.bre_n = {}, #held
      for i = 1, #held do
        local key = held[i]
        b.bre_seq_n = (b.bre_seq_n or 0) + 1
        local seq = b.bre_seq_n
        local tier = tiers[key] or "lo"
        b.bre[key] = tier
        b.bre_seq[key] = seq
        H.bre_push_back(tier == "hi" and b.breq_hi or b.breq_lo, key, seq)
      end
      M.counts.bre_held = (M.counts.bre_held or 0) + #held
    else
      local take_n = (cap_n > 0 and n > cap_n) and cap_n or n
      while #asked < take_n do
        local key = H.bre_pop_live(b, b.breq_hi, "hi") or H.bre_pop_live(b, b.breq_lo, "lo")
        if not key then
          break
        end
        asked[#asked + 1] = key
        b.bre[key] = nil
        b.bre_seq[key] = nil
        b.bre_n = b.bre_n - 1
      end
      H.bre_compact(b, b.breq_hi, "hi")
      H.bre_compact(b, b.breq_lo, "lo")
      M.counts.bre_held = (M.counts.bre_held or 0) + (b.bre_n or 0)
    end
  else
    if not b.breq and next(b.bre) then
      -- (A save from before the queue: its asked lanes queued by key.)
      local old = {}
      for key in pairs(b.bre) do
        old[#old + 1] = key
      end
      table.sort(old)
      b.breq, b.breh = old, 1
    end
    local queue = b.breq or {}
    local head = b.breh or 1
    local cap_n = tonumber(O.bre_cap) or 0
    if O.bre_bump and cap_n > 0 then
      -- (bre_bump) A long queue is served faster: an eighth of it an update, at least bre_cap.
      cap_n = math.max(cap_n, floor((#queue - head + 1) / 8))
    end
    if b.bre_fit then
      cap_n = cap_n > 0 and math.min(cap_n, b.bre_fit) or b.bre_fit
    end
    local last = #queue
    if cap_n > 0 and last - head + 1 > cap_n then
      last = head + cap_n - 1
    end
    if H.fsr and cap_n > 0 then
      -- (Full-view: lanes past the draw window at most a quarter of bre_cap an update; those over it keep their turn.)
      queue, head, last = H.fs_bre_take(b, queue, head, cap_n, asked)
    else
      for k = head, last do
        local key = queue[k]
        asked[#asked + 1] = key
        b.bre[key] = nil
      end
    end
    head = last + 1
    if head > #queue then
      queue, head = {}, 1
    elseif head > 1024 then
      local rest = {}
      for k = head, #queue do
        rest[#rest + 1] = queue[k]
      end
      queue, head = rest, 1
    end
    b.breq, b.breh = queue, head
    M.counts.bre_held = (M.counts.bre_held or 0) + #queue - head + 1
  end
  table.sort(asked)
  local group_of, groups = {}, {}
  for _, key in ipairs(asked) do
    local unit = floor((key - 1) / LANE_KEYS)
    local g = group_of[unit]
    if not O.line_rereads then
      g = { 2 }
      groups[#groups + 1] = g
    elseif not g then
      local rec = b.belts[unit]
      if rec then
        if rec[7] then
          for _, u in ipairs(rec[7]) do
            g = g or group_of[u]
          end
        end
        if not g and rec[8] then
          for _, u in ipairs(rec[8]) do
            g = g or group_of[u]
          end
        end
      end
    end
    if not g then
      g = { 2 }
      groups[#groups + 1] = g
    end
    group_of[unit] = g
    g[#g + 1] = key
  end
  if #groups > 0 then
    if b.scan and #groups > 1 then
      local idx = b.scan.idx
      local gidx = {}
      local marks = b.bre_left
      for _, g in ipairs(groups) do
        local best = math.huge
        for x = 2, #g do
          -- (bre_keep_left: what the last round left goes first, however far off: nearer asks can't hold it back again.)
          local j = marks and marks[g[x]] and 0 or idx[floor((g[x] - 1) / LANE_KEYS)]
          if j and j < best then
            best = j
          end
        end
        gidx[g] = best
      end
      table.sort(groups, function(a, c)
        local ia, ic = gidx[a], gidx[c]
        if ia ~= ic then
          return ia < ic
        end
        return a[2] < c[2]
      end)
    end
    q[#q + 1] = { 2, groups }
  end
  M.counts.bre_lanes = (M.counts.bre_lanes or 0) + #asked
end

-- (drift_quiet) A watched belt whose lanes all stood for 4 * quiet_after checks is looked at by the drift check on
-- every DRIFT_QUIET_EVERY-th of its turns: its own checks are as rare then, and they send only what moved.
local DRIFT_QUIET_EVERY = 8

local function queue_drift(b, sc, q)
  if not sc then
    return
  end
  if H.cert and H.cert.on(b) then
    H.cert.count(b, "cert_pc_skip")
    return
  end
  local list = {}
  -- (By bands of rings, each its own stride: drift_far; fs_bands: full-view's bands.)
  local bands = H.fs and H.fs_drift_bands(H.fs_period or 6) or O.drift_far and H.DRIFT_BANDS or H.DRIFT_ONE
  -- (ins_driven: a belt watched for its inserters alone gets drift checks, as unwatched ones: the safety net.)
  local driven = ins_driven()
  -- (quiet_pc: an unwatched belt whose checks keep agreeing waits out its rec.qw; due on the last turn before
  -- that would be passed, so a check is never more than qw apart: quiet_due.)
  local quiet, now = O.quiet_pc, game.tick
  for _, band in ipairs(bands) do
    local r0, r1 = band[1], math.min(band[2], sc.top + 1)
    if r0 <= sc.top then
      local j0, j1 = sc.first[r0], sc.first[r1] - 1
      local stride = M.pc_every * band[3]
      local turn = b.count % stride
      for j = j0 + (turn - (j0 - 1)) % stride, j1, stride do
        local unit = sc.units[j]
        local r = b.belts[unit]
        local sch = r and H.sched.unwatched(b, r)
        if r and (O.drift_watched or not b.wset[unit] or (driven and r[16]) or sch or (O.wake_strict and r[11] == 2)
            or (O.drift_quiet and (floor(b.count / stride) + unit) % DRIFT_QUIET_EVERY == 0 and H.standing_long(b, unit))) and not b.oset[unit] and not b.iset[unit] then
          local is_unwatched = O.drift_ins_quiet and (not b.wset[unit] or (driven and r[16]) or sch) or not b.wset[unit]
          if O.drift_ins_quiet and is_unwatched and (b.wake[unit] or (O.wake_strict and r[11] == 2)) then
            r.qw = nil
            list[#list + 1] = unit
          elseif not (quiet and is_unwatched and not H.quiet_due(r, now)) then
            list[#list + 1] = unit
          end
        end
      end
    end
  end
  if #list > 0 then
    q[#q + 1] = { 4, list }
  end
end

-- Deduplicates `b.reload` against loaded belts and sorts nearest-to-focus first so near bus belts never starve.
local function prioritize_reloads(b)
  local uniq, seen = {}, {}
  for _, u in ipairs(b.reload) do
    if not seen[u] and b.belts[u] then
      seen[u] = true
      uniq[#uniq + 1] = u
    end
  end
  local f = storage.f3d and storage.f3d.focus
  if f and #uniq > 1 then
    local fx, fy = f.x, f.y
    local dist = {}
    for _, u in ipairs(uniq) do
      local rec = b.belts[u]
      local dx, dy = rec[2] - fx, rec[3] - fy
      dist[u] = math.max(dx < 0 and -dx or dx, dy < 0 and -dy or dy)
    end
    table.sort(uniq, function(x, y)
      local dx, dy = dist[x], dist[y]
      if dx ~= dy then
        return dx < dy
      end
      return x < y
    end)
  end
  return uniq
end

local function make_queue(b, fr)
  local tb = profile.start()
  local q = {}
  -- Belts touched by events: loaded again whole (lm and sl).
  if #b.reload > 0 then
    -- (Full-view: nearest first, from fs_tails_band at most fs_reload_far an update, the rest kept for the next.)
    if H.fsr then
      q[#q + 1] = { 1, H.fs_reloads(b) }
    else
      local uniq = prioritize_reloads(b)
      local rcap = floor(tonumber(O.reload_cap) or 0)
      if rcap > 0 and #uniq > rcap then
        local take, rest = {}, {}
        for i = 1, rcap do
          take[i] = uniq[i]
        end
        for i = rcap + 1, #uniq do
          rest[i - rcap] = uniq[i]
        end
        if #take > 0 then
          q[#q + 1] = { 1, take }
        end
        b.reload = rest
      else
        if #uniq > 0 then
          q[#q + 1] = { 1, uniq }
        end
        b.reload = {}
      end
    end
  end
  -- Lanes the client asked for again, in groups read each on one tick: the lanes of belts next to
  -- each other (the client moves a read's packed run with it, but for items another read set on the
  -- same tick: lanes of one run read a tick apart tore it, the later read moving the earlier one's
  -- items).
  -- (In the order they were asked for, at most bre_cap an update: the rest wait in bs.breq.)
  queue_bre(b, q)
  profile.stop("bsq.bre", tb)
  local tq = profile.start()
  -- Inserters and drills that use belts (a call or two each): one that acted wakes its belts.
  if O.actq_live then
    if H.ensure_poll_alist then
      H.ensure_poll_alist(b)
    end
    if b.actors_n and #b.alist > 2 * b.actors_n + 64 then
      local list, seen, nlive = {}, {}, 0
      for _, unit in ipairs(b.alist) do
        if b.actors[unit] then
          enlist(list, seen, unit)
          nlive = nlive + 1
        end
      end
      b.alist, b.aseen, b.actors_n = list, seen, nlive
    end
  else
    local live = 0
    for _, unit in ipairs(b.alist) do
      if b.actors[unit] then
        live = live + 1
      end
    end
    b.actors_n = live
    if #b.alist > 2 * live + 64 then
      local list, seen = {}, {}
      for _, unit in ipairs(b.alist) do
        if b.actors[unit] then
          enlist(list, seen, unit)
        end
      end
      b.alist, b.aseen = list, seen
    end
  end
  -- (far_tier: the near ones every update, the far ones in turn: segment 9, worked in M.tick. fs_bands: band 0
  -- every update, each far band's share in turn: segments 10, worked in M.tick; it replaces far_tier.)
  local raw_w = H.watch_order(b)
  if O.cert_v2 and H.cert and H.cert.on(b) and H.cert.filter_watch then
    raw_w = H.cert.filter_watch(b, raw_w)
  end
  local fsb = H.fs and H.fs_split(b, raw_w)
  local ft_on = not fsb and options.effective_far_tier()
  local ftier = fsb or (ft_on and b.scan and H.far_split(b, raw_w))
  if fsb then
    if O.inputs_first and #fsb.near_a > 0 then
      q[#q + 1] = { 7, fsb.near_a }
    end
    if #fsb.near_w > 0 then
      q[#q + 1] = { 3, H.watch_turn(b, fsb.near_w), nil, turn = true }
    end
    for _, kq in ipairs(H.fs_quotas(fsb, H.fs_period or 6)) do
      q[#q + 1] = { 10, kq[1], kq[2] }
    end
  elseif ftier then
    if O.inputs_first and #ftier.near_a > 0 then
      q[#q + 1] = { 7, ftier.near_a }
    end
    if #ftier.near_w > 0 then
      q[#q + 1] = { 3, H.watch_turn(b, ftier.near_w), nil, turn = true }
    end
    if #ftier.units > 0 then
      q[#q + 1] = { 9, ftier.units }
    end
  elseif O.inputs_first and O.actq_live and b.poll_alist then
    local ns, na, nm, nq = b.poll_n_sched or 0, b.poll_n_anchor or 0, b.poll_n_mach or 0, b.poll_n_actq or 0
    if ns > 0 then M.counts.sched_polls_skipped = (M.counts.sched_polls_skipped or 0) + ns end
    if na > 0 then M.counts.anchor_polls_skipped = (M.counts.anchor_polls_skipped or 0) + na end
    if nm > 0 then M.counts.sched_mach_polls_skipped = (M.counts.sched_mach_polls_skipped or 0) + nm end
    if nq > 0 then M.counts.act_q_skipped = (M.counts.act_q_skipped or 0) + nq end
    local tot_excl = ns + na + nm + nq
    if tot_excl > 0 then
      M.counts.actq_live_skipped = (M.counts.actq_live_skipped or 0) + tot_excl
      M.counts.actors_skipped = (M.counts.actors_skipped or 0) + nq
    end
    if #b.poll_alist > 0 then
      if O.watch_nosort then
        b.poll_snap_used = true
        q[#q + 1] = { 7, b.poll_alist, #b.poll_alist }
      else
        local list = {}
        for k, unit in ipairs(b.poll_alist) do
          list[k] = unit
        end
        q[#q + 1] = { 7, list }
      end
    end
  elseif O.inputs_first and #b.alist > 0 then
    -- (The list as it is now: actors found later in this update wait for the next. watch_nosort: walked
    -- to its length now, not copied; enlist only adds at its end, and a list made anew leaves this one be.)
    if O.watch_nosort then
      q[#q + 1] = { 7, b.alist, #b.alist }
    else
      local list = {}
      for k, unit in ipairs(b.alist) do
        list[k] = unit
      end
      q[#q + 1] = { 7, list }
    end
  end
  profile.stop("bsq.actors", tq)
  tq = profile.start()
  -- Input spots, then the other watched belts, then the outermost ring's (those fed from outside
  -- what is sent are checked on the update's tick: check_edges).
  local w = not ftier and raw_w or {}
  if #w > 0 then
    q[#q + 1] = { 3, H.watch_turn(b, w), nil, turn = true }
  end
  -- (ins_driven: the belts a hand took from or put on lately, watched as before for their window, by unit number.)
  if b.iwin and ins_driven() then
    local list = {}
    -- (fs_bands: none from the band without settle reads on: their band's checks see them.)
    local tb0 = H.fs and options.fs_tails_band()
    for u, last in pairs(b.iwin) do
      if b.count > last or not b.belts[u] then
        b.iwin[u] = nil
      elseif not (tb0 and H.fs_band_of_unit(b, u) >= tb0) then
        list[#list + 1] = u
      end
    end
    table.sort(list)
    if #list > 0 then
      q[#q + 1] = { 3, list }
      M.counts.ins_window = (M.counts.ins_window or 0) + #list
    end
  end
  profile.stop("bsq.sort", tq)
  tq = profile.start()
  local sc = b.scan
  -- (area trace: no outermost ring; every belt leading out of or fed from outside what is loaded is
  -- in bs.oset or bs.iset, checked on the update's tick.)
  if sc and not sc.sel and fr > 0 and sc.first[fr - 1] then
    local ring = {}
    local wset, iset, fe = b.wset, b.iset, O.feed_edges
    -- (ins_driven: a belt watched for its inserters alone is checked on the ring as unwatched ones are.)
    local driven = ins_driven()
    -- (fs_bands: a ring belt in band k on every period-th update, by its unit number.)
    local fsq = H.fs and options.fs_squeeze()
    for j = sc.first[fr - 1], (sc.first[fr] or sc.n + 1) - 1 do
      local unit = sc.units[j]
      local r = b.belts[unit]
      if r and not (wset[unit] and not (driven and r[16]) and not H.sched.unwatched(b, r)) and not iset[unit]
          and not (fsq and (unit + b.count) % options.fs_mult(H.fs_band_of_unit(b, unit), H.fs_period or 6, fsq) ~= 0) then
        ring[#ring + 1] = unit
      end
    end
    if #ring > 0 then
      q[#q + 1] = { 3, ring }
    end
  end
  profile.stop("bsq.ring", tq)
  tq = profile.start()
  -- Drift checks: the scan's belts on this update's turn.
  queue_drift(b, sc, q)
  profile.stop("bsq.drift", tq)
  return q
end

-- An inserter or drill that uses a belt, checked: its hand holding more or less than at its last
-- check, a drill's progress gone round: it took from or put on its belts, which are woken (their
-- lanes checked when their turn comes, never quiet then, packed ones by their ids); under ins_driven a
-- belt watched for inserters alone is read there and then instead (event_belt). Returns the units and
-- the extra units.
local ACTOR_UNITS = 1.5
-- actor_backoff: an inserter whose hand held the same at ACTOR_IDLE checks running is checked every
-- other update, at 2 * ACTOR_IDLE every ACTOR_SKIP'th (a hand that moves again is checked every update
-- from then on); a drill is passed over until about an update before its progress comes round, from
-- how fast it went, at most ACTOR_SKIP updates. a[6]: checks unchanged in a row; a[7]: the update
-- (bs.count) it is checked again at; a[8]: the tick of a drill's last check.
H.ACTOR_IDLE, H.ACTOR_SKIP, H.DRILL_SKIP = 4, 2, 4

-- (ins_driven) Lane i of a belt watched for its inserters alone, after a hand took or put there: read in full, but for
-- a lane holding items that stands as its last read left it (its count, front, back and totals, and its front and back
-- items' ids: a packed one moved a whole gap looks the same otherwise), which the hand left alone. An empty lane is
-- always read: it was empty at its last read too when an item came, was taken and went (the client may hold it).
-- Returns the units and whether it was read.
local function put_told(a)
  if not O.ins_ho then
    return false
  end
  local s = storage.f3d
  local c, f = s.client, s.focus
  if not (c and c.ie and c.ho and f) or s.remote_view then
    return false
  end
  if not a[10] then
    local q = a[1].position
    a[10], a[11] = q.x, q.y
  end
  local r_detail = settings.global["f3d-detail-radius"].value
  local r
  if O.anchor_put_ir then
    if r_detail <= 0 then
      return false
    end
    r = math.min(f.r or 0, math.max(r_detail, f.ir or 64))
  else
    r = math.min(r_detail, f.r or 0)
  end
  return math.abs(a[10] - f.x) <= r and math.abs(a[11] - f.y) <= r
end

-- (machine_sleep) Cached entity status constants and per-round shared machine state checks.
H.MACHINE_SAFETY_TICKS = 180
H.BELT_WAIT_SKIP = 2
H.ST = nil
H.es_get = function(es, k) return es[k] end
local function status_table()
  local st = H.ST
  if st then
    return st
  end
  st = {}
  local es = defines and defines.entity_status
  if es then
    local function g(k)
      local ok, v = pcall(H.es_get, es, k)
      if ok then st[k] = v end
    end
    g("working")
    g("waiting_for_space_in_destination")
    g("waiting_for_source_items")
  end
  H.ST = st
  return st
end

function H.set_machine_end(a, other)
  if other and other.valid and not BELTISH[other.type] then
    local ot = other.type
    a[13] = other
    a[14] = other.unit_number
    a[15] = (ot == "assembling-machine" or ot == "furnace" or ot == "rocket-silo" or ot == "lab") and 1
        or (ot == "container" or ot == "logistic-container") and 2 or 3
  else
    a[13], a[14], a[15] = false, nil, 0
  end
end

function H.resolve_machine_end(a)
  local pu, du = a[2], a[3]
  local other = nil
  if pu and not du then
    local ok, tg = pcall(H.get_drop_target, a[1])
    if ok then other = tg end
  elseif du and not pu then
    local ok, tg = pcall(H.get_pickup_target, a[1])
    if ok then other = tg end
  end
  H.set_machine_end(a, other)
end

function H.machine_changed(b, a)
  local kind, ou, m = a[15], a[14], a[13]
  if not (ou and (kind == 1 or kind == 2)) then
    return true
  end
  b.machines = b.machines or {}
  local mr = b.machines[ou]
  if mr and mr[1] and mr[1] >= b.count then
    return mr[4] == b.count
  end
  if not (m and m.valid) then
    b.machines[ou] = nil
    a[13], a[14], a[15], a[17] = false, nil, nil, 0
    return true
  end
  if kind == 1 and m.type == "lab" then
    return true
  end
  if not mr then
    mr = {}
    b.machines[ou] = mr
  end
  if kind == 1 then
    local ok_s, ms = pcall(H.get_status, m)
    local st_tab = status_table()
    local chk_p = (ok_s and ms == st_tab.working) or mr[3] == nil
    local ok_p, pf = true, mr[3]
    if chk_p then
      ok_p, pf = pcall(H.get_products, m)
    end
    if not (ok_s and ok_p) or ms ~= mr[2] or (chk_p and pf ~= mr[3]) then
      mr[1], mr[2], mr[3], mr[4] = b.count, ok_s and ms or nil, ok_p and pf or nil, b.count
      M.counts.mach_wakes = (M.counts.mach_wakes or 0) + 1
      return true
    end
    mr[1] = (ms == st_tab.working) and b.count or (b.count + 1)
    M.counts.mach_checks = (M.counts.mach_checks or 0) + 1
    return false
  end
  local inv = H.inv_cache and H.inv_cache[ou]
  if not (inv and inv.valid) then
    local ok_i, iv = pcall(H.get_chest_inv, m)
    inv = ok_i and iv or nil
    if H.inv_cache then
      H.inv_cache[ou] = inv
    end
  end
  if not (inv and inv.valid) then
    b.machines[ou] = nil
    a[13], a[14], a[15], a[17] = false, nil, nil, 0
    return true
  end
  local ok_c, cnt = pcall(H.get_inv_count, inv)
  if not ok_c or cnt ~= mr[2] then
    mr[1], mr[2], mr[4] = b.count, ok_c and cnt or nil, b.count
    M.counts.mach_wakes = (M.counts.mach_wakes or 0) + 1
    return true
  end
  mr[1] = b.count + 1
  M.counts.mach_checks = (M.counts.mach_checks or 0) + 1
  return false
end

local ACTQ = {}

function ACTQ.schedule(b, u, t, belt_u, kind)
  if not (t and u) or t <= game.tick then
    return
  end
  b.act_due = b.act_due or {}
  local old = b.act_due[u]
  if old then
    if old.t == t and old.belt_u == belt_u and old.kind == kind then
      return
    end
    if old.belt_u and b.act_belt and b.act_belt[old.belt_u] then
      b.act_belt[old.belt_u][u] = nil
      if next(b.act_belt[old.belt_u]) == nil then
        b.act_belt[old.belt_u] = nil
      end
    end
  end
  b.act_q = b.act_q or {}
  b.act_qt = b.act_qt or {}
  local q = b.act_q[t]
  if not q then
    q = {}
    b.act_q[t] = q
    local qt = b.act_qt
    local lo, hi = 1, #qt + 1
    while lo < hi do
      local mid = floor((lo + hi) * 0.5)
      if qt[mid] > t then
        lo = mid + 1
      else
        hi = mid
      end
    end
    table.insert(qt, lo, t)
  end
  q[#q + 1] = u
  if old then
    old.t = t
    old.belt_u = belt_u
    old.kind = kind
  else
    b.act_due[u] = { t = t, belt_u = belt_u, kind = kind }
  end
  if belt_u then
    b.act_belt = b.act_belt or {}
    local sb = b.act_belt[belt_u]
    if not sb then
      sb = {}
      b.act_belt[belt_u] = sb
    end
    sb[u] = true
  end
  if H.sync_poll_actor then
    H.sync_poll_actor(b, u)
  end
end

function ACTQ.cancel(b, u)
  local old = b.act_due and b.act_due[u]
  if not old then
    return
  end
  b.act_due[u] = nil
  if old.belt_u and b.act_belt and b.act_belt[old.belt_u] then
    b.act_belt[old.belt_u][u] = nil
    if next(b.act_belt[old.belt_u]) == nil then
      b.act_belt[old.belt_u] = nil
    end
  end
  if H.sync_poll_actor then
    H.sync_poll_actor(b, u)
  end
end

function ACTQ.wake_belt(b, belt_u)
  if H.sched and H.sched.wake_belt then
    H.sched.wake_belt(b, belt_u)
  end
  local sb = belt_u and b.act_belt and b.act_belt[belt_u]
  if not sb then
    return
  end
  local lane_wake = O.opt_034_master ~= false and O.lane_wake_034 == true
  local units = lane_wake and actq_units or {}
  local nu = 0
  if lane_wake then
    for i = #units, 1, -1 do
      units[i] = nil
    end
  end
  for u in pairs(sb) do
    nu = nu + 1
    units[nu] = u
  end
  b.act_belt[belt_u] = nil
  table.sort(units)
  local now = game.tick
  for i = 1, nu do
    local u = units[i]
    local due = b.act_due and b.act_due[u]
    if due and due.belt_u == belt_u then
      b.act_due[u] = nil
      if b.actors[u] and (not (H.anchor and H.anchor.has(b, u)) or due.kind == "anchor" or due.kind == "anchor_wake") then
        local nk = (due.kind == "anchor" or due.kind == "anchor_wake") and "anchor_wake" or "wake"
        ACTQ.schedule(b, u, now + 1, nil, nk)
      elseif H.sync_poll_actor then
        H.sync_poll_actor(b, u)
      end
    end
    if lane_wake then
      units[i] = nil
    end
  end
  if H.cert and H.cert.on_actor_wake then
    H.cert.on_actor_wake(b, belt_u)
  end
end

function ACTQ.belt_empty(b, belt_u)
  local any = false
  for li = 1, LANE_KEYS do
    local lr = b.lanes[belt_u * LANE_KEYS + li]
    if lr then
      any = true
      if (lr[1] or 0) > 0 then
        return false
      end
    end
  end
  return any
end

function ACTQ.after_acted(b, unit, a, v, now, mp, prev_t, took, put, was_mp)
  if a[4] then
    if O.sched and not H.sched.has(b, unit) then
      local dr = H.sched.drill_rate and H.sched.drill_rate(a[1], 1)
      if not dr and was_mp and mp and mp > was_mp and prev_t and now > prev_t then
        dr = (mp - was_mp) / (now - prev_t)
      end
      if dr and dr > 0 and mp and mp < 1 then
        local dt_drop = math.max(1, floor((1 - mp - 1e-6) / dr) + 1)
        ACTQ.schedule(b, unit, now + dt_drop, nil, "drill")
        M.counts.act_q_drill_sleeps = (M.counts.act_q_drill_sleeps or 0) + 1
        return true
      end
    end
    return false
  end
  if not O.anchor_swing_sleep then
    return false
  end
  if took and not a.hp then
    local lt = (a.hs and ((a.hs[7] and a.hs[9]) or a.hs[1])) or (H.hand and H.hand.predict_land(b, a, now))
    if lt and lt > now then
      ACTQ.schedule(b, unit, lt, nil, "swing")
      M.counts.act_q_swing_sleeps = (M.counts.act_q_swing_sleeps or 0) + 1
      return true
    end
  elseif put and v == 0 and not a.hs and a.ret_t and a.ret_t > now then
    ACTQ.schedule(b, unit, a.ret_t, nil, "return")
    M.counts.act_q_return_sleeps = (M.counts.act_q_return_sleeps or 0) + 1
    return true
  end
  return false
end

function ACTQ.after_idle(b, unit, a, v, now, mp, prev_t, was_mp, driven, idle_cnt)
  if a[4] then
    if O.sched and not H.sched.has(b, unit) then
      local dr = H.sched.drill_rate and H.sched.drill_rate(a[1], 1)
      if not dr and was_mp and mp and mp > was_mp and prev_t and now > prev_t then
        dr = (mp - was_mp) / (now - prev_t)
      end
      if dr and dr > 0 and mp and mp < 1 then
        local dt_drop = math.max(1, floor((1 - mp - 1e-6) / dr) + 1)
        ACTQ.schedule(b, unit, now + dt_drop, nil, "drill")
        M.counts.act_q_drill_sleeps = (M.counts.act_q_drill_sleeps or 0) + 1
        return true
      end
    end
    return false
  end
  if not O.anchor_swing_sleep or a.hp then
    return false
  end
  if a.hs and not a.hs[5] then
    local lt = (a.hs[7] and a.hs[9]) or a.hs[1]
    if lt and now < lt then
      ACTQ.schedule(b, unit, lt, nil, "swing")
      M.counts.act_q_swing_sleeps = (M.counts.act_q_swing_sleeps or 0) + 1
      return true
    end
  end
  if not O.actor_backoff or idle_cnt < H.ACTOR_IDLE then
    return false
  end
  if a.has_cb == nil then
    local ok_cb, cb = pcall(H.get_cb, a[1])
    if ok_cb and cb ~= nil and H.change_detect and perf.exp("circuit_ev_034") then
      local kind = H.change_detect.cb_kind(a[1])
      a.has_cb = (kind == "circuit" or kind == "logistic")
    else
      a.has_cb = (ok_cb and cb ~= nil) or false
    end
    if a.has_cb and a.conf and a.conf > 200 then
      a.conf = 200
    end
  end
  local conf = a.conf or 0
  if a.has_cb and conf > 200 then
    conf = 200
  end
  local safe = 180
  if a.has_cb then
    safe = 12
  elseif conf >= 850 then
    local step = (a.safety_step or 0) + 1
    safe = step == 1 and 180 or (step == 2 and 600 or (step == 3 and 1800 or 3600))
    if step < 4 then
      a.safety_step = step
    end
  else
    a.safety_step = nil
  end
  if v == 0 and a[2] then
    local r2 = b.belts[a[2]]
    if r2 and not (driven and r2[16]) and ACTQ.belt_empty(b, a[2]) then
      ACTQ.schedule(b, unit, now + safe, a[2], "belt")
      M.counts.act_q_belt_sleeps = (M.counts.act_q_belt_sleeps or 0) + 1
      return true
    end
  elseif v > 0 and a[3] and (a[20] or (a.hs and a.hs[5])) then
    local r3 = b.belts[a[3]]
    if r3 and not (driven and r3[16]) then
      ACTQ.schedule(b, unit, now + safe, a[3], "belt")
      M.counts.act_q_belt_sleeps = (M.counts.act_q_belt_sleeps or 0) + 1
      return true
    end
  end
  return false
end

function H.ensure_belt_actors(b)
  if not (b and b.actors) then
    return nil
  end
  local ba = b.belt_actors
  if ba then
    return ba
  end
  ba = {}
  b.belt_actors = ba
  local units = {}
  for u in pairs(b.actors) do
    units[#units + 1] = u
  end
  table.sort(units)
  for i = 1, #units do
    local u = units[i]
    local a = b.actors[u]
    if a then
      if a[2] then
        local map = ba[a[2]]
        if not map then
          map = {}
          ba[a[2]] = map
        end
        map[u] = true
      end
      if a[3] and a[3] ~= a[2] then
        local map = ba[a[3]]
        if not map then
          map = {}
          ba[a[3]] = map
        end
        map[u] = true
      end
    end
  end
  return ba
end

local function index_actor_belt_slot(b, belt_u, u)
  if not belt_u then
    return
  end
  local ba = H.ensure_belt_actors(b)
  if not ba then
    return
  end
  local map = ba[belt_u]
  if not map then
    map = {}
    ba[belt_u] = map
  end
  map[u] = true
end

local function unindex_actor_belt_slot(b, belt_u, u)
  local ba = b and b.belt_actors
  if not (ba and belt_u) then
    return
  end
  local map = ba[belt_u]
  if map then
    map[u] = nil
    if next(map) == nil then
      ba[belt_u] = nil
    end
  end
end

function H.index_actor_belt(b, u, a)
  if not (b and a) then
    return
  end
  index_actor_belt_slot(b, a[2], u)
  if a[3] and a[3] ~= a[2] then
    index_actor_belt_slot(b, a[3], u)
  end
end

function H.unindex_actor_belt(b, u, a)
  if not (b and a) then
    return
  end
  unindex_actor_belt_slot(b, a[2], u)
  if a[3] and a[3] ~= a[2] then
    unindex_actor_belt_slot(b, a[3], u)
  end
end

function H.drop_actor(b, u, send_gone)
  local a = b and b.actors and b.actors[u]
  if not a then
    return false
  end
  ACTQ.cancel(b, u)
  if send_gone and a.hs and H.hand and H.hand.gone then
    H.hand.gone(b, a, u)
  end
  if H.anchor and H.anchor.drop_actor then
    H.anchor.drop_actor(b, u)
  end
  H.unindex_actor_belt(b, u, a)
  b.actors[u] = nil
  if b.actors_n and b.actors_n > 0 then
    b.actors_n = b.actors_n - 1
  end
  if H.sync_poll_actor then
    H.sync_poll_actor(b, u)
  end
  b.aver = (b.aver or 0) + 1
  if H.cert and H.cert.on(b) and H.cert.on_actor_change then
    H.cert.on_actor_change(b, a[2], a[3])
  end
  return true
end

function H.on_belt_gone(b, belt_u)
  if H.sched and H.sched.wake_belt then
    H.sched.wake_belt(b, belt_u)
  end
  local ba = H.ensure_belt_actors(b)
  local map = ba and ba[belt_u]
  if not map then
    return
  end
  local units = {}
  for u in pairs(map) do
    units[#units + 1] = u
  end
  table.sort(units)
  for i = 1, #units do
    local u = units[i]
    local a = b.actors and b.actors[u]
    if not a then
      unindex_actor_belt_slot(b, belt_u, u)
    else
      local changed = false
      if a[2] == belt_u then
        a[2] = false
        changed = true
      end
      if a[3] == belt_u then
        a[3] = false
        changed = true
      end
      if changed then
        unindex_actor_belt_slot(b, belt_u, u)
        if not a[2] and not a[3] then
          H.drop_actor(b, u, false)
        else
          ACTQ.cancel(b, u)
          b.aver = (b.aver or 0) + 1
          if H.cert and H.cert.on(b) and H.cert.on_actor_change then
            H.cert.on_actor_change(b, belt_u, nil)
          end
        end
      end
    end
  end
end

H.actq = ACTQ
H.schedule_actor = ACTQ.schedule
H.cancel_actor = ACTQ.cancel
H.wake_belt_actors = ACTQ.wake_belt

do
  local function sched_is_shed(b)
    if O.sched_world then
      local w = storage.f3d_sched and b.si and storage.f3d_sched[b.si]
      return w ~= nil and w.shed ~= nil
    end
    return b.shed ~= nil
  end

  local function actor_poll_reason(b, u, a)
    if a[4] then
      if H.sched and H.sched.on() and H.sched.has(b, u) then
        return "sched"
      end
      if b.act_due and b.act_due[u] then
        return "actq"
      end
      return nil
    end
    if H.anchor and H.anchor.has(b, u) then
      return "anchor"
    end
    if H.sched and H.sched.mach_has(b, u) then
      return "mach"
    end
    if b.act_due and b.act_due[u] then
      return "actq"
    end
    return nil
  end

  local function poll_cow(b)
    if not b.poll_snap_used then
      return
    end
    local src = b.poll_alist
    local copy = {}
    for i = 1, #src do
      copy[i] = src[i]
    end
    b.poll_alist = copy
    b.poll_snap_used = nil
  end

  local function poll_add(b, u)
    local aidx = b.poll_aidx
    if aidx[u] then
      return
    end
    poll_cow(b)
    local list = b.poll_alist
    local idx = #list + 1
    list[idx] = u
    aidx[u] = idx
  end

  local function poll_remove(b, u)
    local aidx = b.poll_aidx
    local idx = aidx and aidx[u]
    if not idx then
      return
    end
    poll_cow(b)
    local list = b.poll_alist
    local n = #list
    local last = list[n]
    list[n] = nil
    aidx[u] = nil
    if idx < n and last ~= nil then
      list[idx] = last
      aidx[last] = idx
    end
  end

  local function adj_reason(b, r, d)
    if r == "sched" then
      b.poll_n_sched = math.max(0, (b.poll_n_sched or 0) + d)
    elseif r == "anchor" then
      b.poll_n_anchor = math.max(0, (b.poll_n_anchor or 0) + d)
    elseif r == "mach" then
      b.poll_n_mach = math.max(0, (b.poll_n_mach or 0) + d)
    elseif r == "actq" then
      b.poll_n_actq = math.max(0, (b.poll_n_actq or 0) + d)
    end
  end

  function H.clear_poll_alist(b)
    if not b then
      return
    end
    b.poll_alist, b.poll_aidx, b.poll_reason = nil, nil, nil
    b.poll_n_sched, b.poll_n_anchor, b.poll_n_mach, b.poll_n_actq = nil, nil, nil, nil
    b.poll_snap_used = nil
    b.pm_sc, b.pm_sm, b.pm_ma, b.pm_pr, b.pm_sh, b.pm_ad = nil, nil, nil, nil, nil, nil
  end

  function H.rebuild_poll_alist(b)
    local list, aidx, reason, seen = {}, {}, {}, {}
    local ns, na, nm, nq, nlive = 0, 0, 0, 0, 0
    for _, u in ipairs(b.alist or {}) do
      if not seen[u] then
        seen[u] = true
        local a = b.actors and b.actors[u]
        if a then
          nlive = nlive + 1
          local r = actor_poll_reason(b, u, a)
          if r == nil then
            local idx = #list + 1
            list[idx] = u
            aidx[u] = idx
          else
            reason[u] = r
            if r == "sched" then
              ns = ns + 1
            elseif r == "anchor" then
              na = na + 1
            elseif r == "mach" then
              nm = nm + 1
            elseif r == "actq" then
              nq = nq + 1
            end
          end
        end
      end
    end
    b.poll_alist, b.poll_aidx, b.poll_reason = list, aidx, reason
    b.poll_n_sched, b.poll_n_anchor, b.poll_n_mach, b.poll_n_actq = ns, na, nm, nq
    b.actors_n = nlive
    b.poll_snap_used = nil
    b.pm_sc = O.sched == true
    b.pm_sm = O.sched_mach == true
    b.pm_ma = O.mach_anchor == true
    b.pm_pr = O.sched_plain_reads ~= false
    b.pm_sh = sched_is_shed(b)
    b.pm_ad = b.anchor_scan_done == true
  end

  function H.ensure_poll_alist(b)
    if not O.actq_live then
      if b.poll_alist then
        H.clear_poll_alist(b)
      end
      return nil
    end
    if not b.poll_alist
        or b.pm_sc ~= (O.sched == true)
        or b.pm_sm ~= (O.sched_mach == true)
        or b.pm_ma ~= (O.mach_anchor == true)
        or b.pm_pr ~= (O.sched_plain_reads ~= false)
        or b.pm_sh ~= sched_is_shed(b)
        or b.pm_ad ~= (b.anchor_scan_done == true) then
      H.rebuild_poll_alist(b)
    end
    return b.poll_alist
  end

  function H.sync_poll_actor(b, u)
    if not (O.actq_live and b and b.poll_alist and u) then
      return
    end
    local a = b.actors and b.actors[u]
    local new_r = false
    if a then
      new_r = actor_poll_reason(b, u, a)
    end
    local old_r = b.poll_reason and b.poll_reason[u] or nil
    if old_r == new_r then
      if new_r == false then
        poll_remove(b, u)
      elseif new_r == nil and not b.poll_aidx[u] then
        poll_add(b, u)
      end
      return
    end
    if old_r then
      adj_reason(b, old_r, -1)
      b.poll_reason[u] = nil
    end
    if new_r == false then
      poll_remove(b, u)
    elseif new_r == nil then
      poll_add(b, u)
    else
      poll_remove(b, u)
      b.poll_reason[u] = new_r
      adj_reason(b, new_r, 1)
    end
  end
end

local function actor_check(b, unit, period, p, due_bypass)
  local a = b.actors[unit]
  if not a then
    return 0
  end
  -- (sched: a drill on the schedule is checked at its puts' ticks, belt_sim_sched.lua, not polled here.)
  if a[4] and H.sched.on() and H.sched.has(b, unit) then
    M.counts.sched_polls_skipped = (M.counts.sched_polls_skipped or 0) + 1
    return 0.1
  end
  -- (mach_anchor: an inserter anchored to a machine is driven by its machine's anchor, belt_sim_anchor.lua.)
  if not a[4] and H.anchor and H.anchor.has(b, unit) then
    if due_bypass and H.anchor.step_actor then
      return H.anchor.step_actor(b, unit, p, period)
    end
    M.counts.anchor_polls_skipped = (M.counts.anchor_polls_skipped or 0) + 1
    return 0.1
  end
  -- (sched_mach: an inserter of a machine chain running on the schedule is checked at its puts' or takes' ticks.)
  if not a[4] and H.sched.mach_has(b, unit) then
    M.counts.sched_mach_polls_skipped = (M.counts.sched_mach_polls_skipped or 0) + 1
    return 0.1
  end
  local now = game.tick
  if not due_bypass then
    if b.act_ran and b.act_ran[unit] == now then
      return 0.05
    end
    local due = b.act_due and b.act_due[unit]
    if due and now < due.t then
      M.counts.act_q_skipped = (M.counts.act_q_skipped or 0) + 1
      M.counts.actors_skipped = (M.counts.actors_skipped or 0) + 1
      return 0.1
    end
  end
  local msleep = O.machine_sleep and not a[4]
  if msleep then
    if a[15] == nil then
      H.resolve_machine_end(a)
    end
    local smode = a[17]
    if smode == 1 or smode == 2 then
      if (a[15] == 1 or a[15] == 2) and a[14] and now - (a[18] or 0) < H.MACHINE_SAFETY_TICKS
          and not H.machine_changed(b, a) then
        M.counts.actors_mach_sleep = (M.counts.actors_mach_sleep or 0) + 1
        M.counts.actors_skipped = (M.counts.actors_skipped or 0) + 1
        return 0.15
      end
    elseif (smode == 3 or smode == 4) and a[7] and b.count < a[7] then
      M.counts.actors_belt_sleep = (M.counts.actors_belt_sleep or 0) + 1
      M.counts.actors_skipped = (M.counts.actors_skipped or 0) + 1
      return 0.2
    end
  end
  local backoff = O.actor_backoff
  local got_st, ok_st_c, st_c = false, false, nil
  if O.wake_strict and not a[4] and not (msleep and a[17] == 1) and (O.ins_eager or not a[20]) then
    local pu = a[2]
    local pickup_active = false
    if pu then
      local has_items = false
      for li = 1, LANE_KEYS do
        local lr = b.lanes[pu * LANE_KEYS + li]
        if lr and lr[1] > 0 then
          has_items = true
          break
        end
      end
      if has_items then
        a[12] = now
        pickup_active = true
      elseif a[12] and now - a[12] <= 30 then
        pickup_active = true
      end
    end
    if not pickup_active then
      local st_tab = status_table()
      local ok_st, st = pcall(H.get_status, a[1])
      got_st, ok_st_c, st_c = true, ok_st, st
      if ok_st and st == st_tab.working then
        pickup_active = true
      end
    end
    if pickup_active then
      backoff = false
      a[7] = nil
    end
  end
  -- (ins_driven: an inserter at a belt watched for inserters alone is checked every update only when ins_eager is on.)
  local driven = not a[4] and ins_driven()
  if driven and backoff and O.ins_eager and not (msleep and a[17] and a[17] > 0) then
    local r2, r3 = a[2] and b.belts[a[2]], a[3] and b.belts[a[3]]
    if (r2 and r2[16]) or (r3 and r3[16]) then
      backoff = false
    end
  end
  if backoff and a[7] and b.count < a[7] then
    M.counts.actors_skipped = (M.counts.actors_skipped or 0) + 1
    return 0.2
  end
  a[7] = nil
  local v, mp = actor_value(a)
  if v == nil then
    H.drop_actor(b, unit, true)
    return 1
  end
  local was, was_mp = a[5], a[9]
  a[5], a[9] = v, mp
  M.counts.actors = (M.counts.actors or 0) + 1
  -- (hand_puts: a hand still holding at its landing tick is said, belt_sim_hand.lua.)
  if a.hs and v == was then
    H.hand.idle(b, a, v, now)
  end
  if was == nil or v == was or (a[4] and v > was) then
    if was ~= nil and v == was and (msleep or (O.wake_strict and backoff and not O.ins_eager)) then
      local st_tab = status_table()
      if not got_st then
        ok_st_c, st_c = pcall(H.get_status, a[1])
        got_st = true
      end
      a[20] = (not O.ins_eager and ok_st_c and st_c == st_tab.waiting_for_space_in_destination) or nil
    elseif v ~= was or O.ins_eager then
      a[20] = nil
    end
    if msleep then
      a[18] = now
      local smode_next = 0
      if was ~= nil and v == was then
        local st_tab = status_table()
        if ok_st_c and st_c == st_tab.waiting_for_space_in_destination then
          if a[2] and not a[3] then
            if a[15] == nil then
              H.resolve_machine_end(a)
            elseif a[15] == 0 and now - (a[19] or -1e9) >= H.MACHINE_SAFETY_TICKS then
              a[19] = now
              H.resolve_machine_end(a)
            end
            if (a[15] == 1 or a[15] == 2) and a[14] then
              H.machine_changed(b, a)
              smode_next = 1
            end
          elseif a[3] and not a[2] then
            smode_next = 3
            a[7] = b.count + H.BELT_WAIT_SKIP
          end
        elseif v == 0 and ok_st_c and st_c == st_tab.waiting_for_source_items then
          if a[3] and not a[2] then
            if a[15] == nil then
              H.resolve_machine_end(a)
            elseif a[15] == 0 and now - (a[19] or -1e9) >= H.MACHINE_SAFETY_TICKS then
              a[19] = now
              H.resolve_machine_end(a)
            end
            if (a[15] == 1 or a[15] == 2) and a[14] then
              H.machine_changed(b, a)
              smode_next = 2
            end
          elseif a[2] and not a[3] then
            smode_next = 4
            a[7] = b.count + H.BELT_WAIT_SKIP
          end
        end
      end
      a[17] = smode_next
    end
    local prev_t = a[8]
    local q_scheduled = false
    if backoff and (not msleep or a[17] == 0 or (not O.ins_eager and a[20])) then
      local idle = v == was and ((a[6] or 0) + 1) or 0
      q_scheduled = ACTQ.after_idle(b, unit, a, v, now, mp, prev_t, was_mp, driven, idle)
      if not q_scheduled and a[4] then
        -- (A drill: ticks until its progress comes round, at the rate it went since its last check.)
        local last = a[8]
        if last and mp and was_mp and mp > was_mp and now > last then
          local rate = (mp - was_mp) / (now - last)
          local eta = (1 - mp) / rate
          local skip = floor(eta / math.max(1, period)) - 1
          if skip > 0 then
            a[7] = b.count + math.min(H.DRILL_SKIP, skip)
          end
        end
      end
      if q_scheduled then
        a[6] = idle
      elseif not a[7] and v == was then
        -- (An inserter's hand or a drill's progress standing: the same backoff.)
        a[6] = idle
        a[7] = idle >= H.ACTOR_IDLE and b.count + H.ACTOR_SKIP or nil
      else
        a[6] = 0
      end
    elseif v == was then
      local idle = (a[6] or 0) + 1
      ACTQ.after_idle(b, unit, a, v, now, mp, prev_t, was_mp, driven, idle)
      a[6] = idle
    end
    a[8] = now
    return ACTOR_UNITS
  end
  local prev = a[8] or now
  local prev_t = a[8]
  a[6], a[7], a[8], a[20] = 0, nil, now, nil
  if msleep then
    a[17], a[18] = 0, now
  end
  M.counts.acted = (M.counts.acted or 0) + 1
  -- (ins_driven: the hand's count up is a take off its pickup belt, down a put on its drop belt. A belt watched for
  -- inserters alone is read now for the end that acted; any other is woken for both, as before.)
  local u_out, x_out = H.acted(b, a, v > was, v < was, now - prev, p, was)
  ACTQ.after_acted(b, unit, a, v, now, mp, prev_t, v > was, v < was, was_mp)
  return u_out, x_out
end

function ACTQ.drain(b, now, period, p)
  local qt = b.act_qt
  if not qt or #qt == 0 or qt[#qt] > now then
    return 0
  end
  -- (Only this tick's entries are read: begun again now and then, not to keep every actor there ever was.)
  if not b.act_ran or now - (b.act_ran_t or 0) >= 600 then
    b.act_ran, b.act_ran_t = {}, now
  end
  local ran = b.act_ran
  local pop_cap = options.actq_cap()
  local popped = 0
  local units = 0
  while #qt > 0 and qt[#qt] <= now and (not pop_cap or popped < pop_cap) do
    local t = qt[#qt]
    qt[#qt] = nil
    local list = b.act_q and b.act_q[t]
    if list then
      b.act_q[t] = nil
      table.sort(list)
      local last_u = nil
      for i = 1, #list do
        local u = list[i]
        if u ~= last_u then
          last_u = u
          local due = b.act_due and b.act_due[u]
          if due and due.t == t then
            if pop_cap and popped >= pop_cap then
              ACTQ.schedule(b, u, now + 1, due.belt_u, due.kind)
            else
              popped = popped + 1
              b.act_due[u] = nil
              M.counts.actq_popped = (M.counts.actq_popped or 0) + 1
              local age = math.max(0, now - t)
              M.counts.actq_age_ticks_sum = (M.counts.actq_age_ticks_sum or 0) + age
              if age > (M.counts.actq_age_ticks_max or 0) then
                M.counts.actq_age_ticks_max = age
              end
              if due.belt_u and b.act_belt and b.act_belt[due.belt_u] then
                b.act_belt[due.belt_u][u] = nil
                if next(b.act_belt[due.belt_u]) == nil then
                  b.act_belt[due.belt_u] = nil
                end
              end
              local ok, r = requeue.run(b, "hand", u, actor_check, b, u, period, p, true)
              if ok then
                units = units + (r or 0)
              else
                ACTQ.schedule(b, u, now + r, due.belt_u, due.kind)
              end
              ran[u] = now
              if H.sync_poll_actor and b.actors[u] then
                H.sync_poll_actor(b, u)
              end
              requeue.say()
            end
          end
        end
      end
    end
  end
  return units
end

-- (requeue.look) A hand or drill past due whose tick's list is gone: due next tick. (Those over the cap have a list.)
local function hand_lost(b, u, now)
  local due = b.act_due[u]
  if due and due.t <= now and not (b.act_q and b.act_q[due.t]) then
    ACTQ.schedule(b, u, now + 1, due.belt_u, due.kind)
    return true
  end
  return false
end

function ACTQ.look(b, now)
  if b.act_due then
    requeue.look(b, "act_li", b.alist, hand_lost, now)
  end
end

-- What an actor's take (took) or put did, dt ticks since its last check (actor_check; sched_mach's checks): its belts
-- woken, or under ins_driven a belt watched for inserters alone read now for the end that acted. Returns the units
-- and the extra units.
function H.acted(b, a, took, put, dt, p, was)
  local driven = not a[4] and ins_driven()
  local units, extra = ACTOR_UNITS, 0
  -- (hand_puts: the client is sent the hand's swing instead; the belt's read is left out unless one is due,
  -- belt_sim_hand.lua. Not where the client is told each put already (ins_ho), not a drill.)
  local by_hand, skip_take, skip_put = false, false, false
  if not a[4] and H.hand.on() and not put_told(a) then
    by_hand = true
    skip_take, skip_put = H.hand.acted(b, a, took, put, dt, was)
  end
  for k = 2, 3 do
    local u = a[k]
    local r = u and b.belts[u]
    if r and by_hand and ((k == 2 and (skip_take or not took)) or (k == 3 and (skip_put or not put))) then
      M.counts.hand_reads_left_out = (M.counts.hand_reads_left_out or 0) + ((k == 2 and took or k == 3 and put) and 1 or 0)
    elseif r then
      if H.cert and H.cert.on(b) and ((k == 2 and took) or (k == 3 and put)) then
        local uid = a[1] and a[1].unit_number
        local cov = (a[4] and H.sched.has(b, uid)) or (not a[4] and (H.sched.mach_has(b, uid) or put_told(a)))
        if not cov then
          H.cert.on_uncovered_actor(b, u)
        end
      end
      if driven and r[16] then
        if k == 2 and took then
          M.counts.ins_takes = (M.counts.ins_takes or 0) + 1
          local x1, x2 = H.event_belt(b, u, p, dt, false, "take")
          units, extra = units + x1, extra + x2
        elseif k == 3 and put then
          if put_told(a) then
            M.counts.ins_told = (M.counts.ins_told or 0) + 1
          else
            M.counts.ins_puts = (M.counts.ins_puts or 0) + 1
            local x1, x2 = H.event_belt(b, u, p, dt, false, a[4] and "mine" or "put")
            units, extra = units + x1, extra + x2
          end
        end
      else
        b.wake[u] = true
        if b.wake_side then b.wake_side[u] = nil end
      end
      -- (drill_tails: what the drill put out may have run on past its drop belt since its check before.)
      if k == 3 and a[4] and O.drill_tails then
        b.dwake = b.dwake or {}
        local prev = game.tick - dt
        b.dwake[u] = math.min(b.dwake[u] or prev, prev)
      end
      -- (A pickup belt's feeder too: a hand chases an item across the belt's back edge. ins_driven: one watched for
      -- inserters alone read on a take.)
      if k == 2 then
        for _, w in ipairs(r[8] or EMPTY_T) do
          local rw = b.belts[w]
          if rw and rw[12] then
            if driven and rw[16] then
              if took then
                local x1, x2 = H.event_belt(b, w, p, dt, true, "feeder")
                units, extra = units + x1, extra + x2
              end
            else
              b.wake[w] = true
              if b.wake_side then b.wake_side[w] = nil end
            end
          end
        end
      end
    end
  end
  return units, extra
end

H.ACC_NAMES = { "reload", "bre", "watch", "drift" }
H.STEP_NAMES = { "bs.reload", "bs.bre", "bs.watch", "bs.drift", nil, nil, "bs.actor", nil, "bs.far", "bs.fs" }
local function step_asked(b, v, p)
  local units, extra, units_of, unit_side = 0, 0, {}, {}
  local fr_opt = O.det_split and O.det_fullread_opt
  local now = game.tick
  for x = 2, #v do
    local key = v[x]
    local unit, i = floor((key - 1) / LANE_KEYS), (key - 1) % LANE_KEYS + 1
    local lv = fr_opt and b.bre_lv and b.bre_lv[key] or nil
    if b.bre_lv and b.bre_lv[key] ~= nil then
      b.bre_lv[key] = nil
    end
    local rec = b.belts[unit]
    M.counts.bre_served = (M.counts.bre_served or 0) + 1
    if rec and rec[1].valid then
      local lines = H.lines_of(rec[1], unit)
      if lines[i] then
        local lr = b.lanes[key]
        local cur_topo = O.det_split and H.cur_topo_of(b, rec) or nil
        local handled_light = false
        local l2_n, l2_p1, l2_pn, l2_tot
        local fm_contents = nil
        if O.det_split and O.det_fullread_opt and O.det_dedup_reads and p and p.sent_sl and p.sent_sl[key] == now then
          local f = H.fns(lines, i)
          l2_n, l2_p1, l2_pn, l2_tot = H.check_line(lines[i], f)
          if lr and l2_n == (lr[1] or 0) and l2_p1 == (lr[2] or -1) and l2_pn == (lr[3] or -1) and l2_tot == (lr[4] or 0) then
            M.counts.det_dup_suppressed = (M.counts.det_dup_suppressed or 0) + 1
            if H.viewer_dup then H.viewer_dup(key, "asked") end
            handled_light = true
          else
            p.sent_sl[key] = nil
          end
        elseif fr_opt and lr and lv ~= nil and lv <= 3 and O.det_graduated_verify and lr._topo == cur_topo then
          local f = H.fns(lines, i)
          l2_n, l2_p1, l2_pn, l2_tot = H.check_line(lines[i], f)
          local l2_match = l2_n == (lr[1] or 0) and l2_p1 == (lr[2] or -1) and l2_pn == (lr[3] or -1) and l2_tot == (lr[4] or 0)
          if l2_match then
            local clean = true
            local packed = l2_n > 0 and (l2_n == 1 or l2_pn - l2_p1 == 64 * (l2_n - 1))
            local fm_fu, fm_bu = 0, 0
            if l2_n > 0 and lv == 3 and H.grad then
              local ok3, f_name, f_cnt, b_name, b_cnt = H.grad.probe_l3_ends(lines[i], l2_n, true, f, l2_tot)
              if not ok3 then
                clean = false
              elseif type(lr[17]) == "number" and lr[17] > 0 then
                if registry.item_id(f_name) ~= lr[17] or registry.item_id(b_name) ~= lr[17] then
                  clean = false
                elseif type(lr[18]) == "number" and lr[18] > 0 and (f_cnt ~= lr[18] or b_cnt ~= lr[18]) then
                  clean = false
                end
              end
            end
            if clean and packed then
              if not H.front_moved then
                clean = false
              else
                local shifted, sfu, sbu, contents = H.front_moved(lines[i], lr, f, unit, i, true)
                units = units + l2_n * H.ITEM_UNITS
                lr[12] = now
                fm_contents = contents
                if shifted then
                  clean = false
                else
                  fm_fu = sfu and S(sfu) or 0
                  fm_bu = sbu and S(sbu) or 0
                end
              end
            end
            if clean then
              local mid_pos, hash = -1, 0
              local want_pf = p and p.pf ~= nil
              if want_pf and l2_n >= 3 then
                if fm_contents and #fm_contents >= 3 then
                  local mid_idx = 2 + ((now + key) % (#fm_contents - 2))
                  mid_pos = H.fixed(fm_contents[mid_idx].position)
                else
                  local gip = f and f[2] or lines[i].get_item_position
                  local mid_idx = 2 + ((now + key) % (l2_n - 2))
                  mid_pos = H.fixed(gip(mid_idx))
                  units = units + 1
                end
              end
              if p and p.pc and p.sent[key] ~= now and not (O.det_dedup_reads and p.sent_sl and p.sent_sl[key] == now) then
                local pc = p.pc
                local m = #pc
                pc[m + 1], pc[m + 2], pc[m + 3], pc[m + 4], pc[m + 5], pc[m + 6], pc[m + 7] =
                  S(key), S(now), S(l2_n), S(l2_p1), S(l2_pn), fm_fu, fm_bu
                if p.pf then
                  local pf = p.pf
                  local pm = #pf
                  pf[pm + 1], pf[pm + 2], pf[pm + 3], pf[pm + 4], pf[pm + 5] =
                    S(key), S(now), S(l2_tot), S(mid_pos), S(hash)
                end
                M.counts.pc = M.counts.pc + 1
                M.counts.det_pc_sent = (M.counts.det_pc_sent or 0) + 1
              end
              lr[6] = now
              units = units + H.CHECK_UNITS
              M.counts.det_reads_avoided = (M.counts.det_reads_avoided or 0) + 1
              if H.viewer_avoid then H.viewer_avoid(key, "asked", l2_n) end
              handled_light = true
            end
          end
        end
        if not handled_light then
          if O.det_split then
            M.counts.det_corrections = (M.counts.det_corrections or 0) + 1
          end
          units = units + H.read_lane(b, rec[1], unit, i, lines, true, p, l2_n, l2_p1, l2_pn, l2_tot, "asked", fm_contents)
          if H.group_sum and H.group_sum.hrun_flush_bre then
            units = units + H.group_sum.hrun_flush_bre(b, key, p)
          end
          if not units_of[unit] then
            units_of[unit] = true
            units_of[#units_of + 1] = unit
          end
          local s = (i - 1) % 2
          if unit_side[unit] == nil then
            unit_side[unit] = s
          elseif unit_side[unit] ~= s then
            unit_side[unit] = -1
          end
        end
      end
    else
      units = units + 1
      -- (bre_gone) A lane asked for that isn't loaded, and not about to be (no scan yet, or in the scan's square): gone here.
      -- One being made has its idx only once it is through: until then it may hold the lane, and the client asks again.
      local making = b.scanning
      if not rec and O.bre_gone and p and b.scan and not b.scan.idx[unit] and not (making and (not making.idx or making.idx[unit])) then
        p.dl[#p.dl + 1] = S(key)
        M.counts.bre_gone = (M.counts.bre_gone or 0) + 1
      end
    end
  end
  local c = storage.f3d and storage.f3d.client
  if not (c and c.ef and c.sp and not O.bre_run_v2) then
    local ft_on, ft_ring = options.effective_far_tier()
    local far_edge = not H.fs and ft_on and b.scan and ft_ring or nil
    local sc_idx = far_edge and b.scan.idx
    local sc_rings = far_edge and b.scan.rings
    -- (fs_bands: no packed-run reads from fs_tails_band out.)
    local tb0 = H.fs and options.fs_tails_band()
    for _, unit in ipairs(units_of) do
      local j = sc_idx and sc_idx[unit]
      if O.line_rereads and H.extra_left(b) and (perf.on("splitter_fix") or not (j and sc_rings[j] >= far_edge))
          and not (tb0 and H.fs_band_of_unit(b, unit) >= tb0)
          and not (b.thin and H.walk_prio()) then
        local us = unit_side[unit]
        local x = H.read_runs(b, unit, true, true, p, (us ~= nil and us >= 0) and us or nil)
        H.extra_spend(b, x)
        extra = extra + x
      end
    end
  end
  return units, extra
end

local function splitter_is_far(b, rec, st, v)
  -- (fs_bands: a far splitter is checked at its band's rate, its holds and hints off from fs_tails_band: do_step's far.)
  if H.fs or not O.splitter_tier or (st ~= "splitter" and st ~= "lane-splitter") then
    return false
  end
  local f = storage.f3d and storage.f3d.focus
  if not (f and type(rec[2]) == "number" and type(rec[3]) == "number") then
    return false
  end
  if v and H.ahead.has(b, v) then
    return false
  end
  return math.max(math.abs(rec[2] - f.x), math.abs(rec[3] - f.y)) > options.splitter_near()
end

-- (sx_leave_now) The splitters that went out of view with a front still told get their check in the same update: it lets the
-- fronts go and reads the lanes with it (do_step_watch's leaving). Before, each waited for its own turn, which past the view comes
-- at the far belts' rate: at levels 2 and 3 with a small work budget half of them held on for 12 to 23 ticks, one in ten for
-- 70 to 96, some for 250, and the belt after them ran empty meanwhile. Only when the view moved, LEAVE_MOST an update (a jump:
-- the rest in the next ones). The keys sorted: storage tables' pairs order can differ between peers.
H.LEAVE_MOST = 48
function H.leave_view(b, p, period)
  local f = storage.f3d and storage.f3d.focus
  if not (O.sx_leave_now and p and b.sxp and f) then
    return 0
  end
  local near = options.splitter_near()
  local at = b.lv
  if at and math.abs(at[1] - f.x) < 1 and math.abs(at[2] - f.y) < 1 and at[3] == near then
    return 0
  end
  local units, seen, spent = {}, {}, 0
  for k in pairs(b.sxp) do
    spent = spent + 0.1
    local u = floor(k / 2)
    if not seen[u] then
      seen[u] = true
      local rec = b.belts[u]
      if rec and rec[1] and rec[1].valid and splitter_is_far(b, rec, rec[1].type, u) then
        units[#units + 1] = u
      end
    end
  end
  table.sort(units)
  for i = 1, math.min(#units, H.LEAVE_MOST) do
    local u = units[i]
    local rec = b.belts[u]
    spent = spent + (H.do_step_watch(b, rec, u, p, period, true) or 0)
    M.counts.sx_left_now = (M.counts.sx_left_now or 0) + 1
  end
  b.lv = #units <= H.LEAVE_MOST and { f.x, f.y, near } or nil
  return spent
end

local function splitter_held(b, unit, t, far)
  if far or not O.hold_inputs then
    return false
  end
  local is_lane = t == "lane-splitter"
  local lim = t == "splitter" and 4 or is_lane and 2 or 0
  for i = 1, lim do
    local lr = b.lanes[unit * LANE_KEYS + i]
    if lr and (lr[1] or 0) > 0 and lr[14] and H.splitter_side_active(b, unit, is_lane, i) then
      return true
    end
  end
  return false
end

local function step_watch(b, belt, v, rec, p, far, leaving_hold)
  local now = game.tick
  local fix = perf.on("splitter_fix")
  local t = rec[14] or belt.type
  -- Every lane quiet until rec[13] (worked out at its last check; a read or check of one of its
  -- lanes since clears it): passed over as a whole, as each lane would be.
  local due = rec[13]
  local splitq_active = not (O.opt_034_master ~= false and O.split_evid_034 == true) or O.split_quiet or rec.sq ~= nil
  -- (split_learn: SQ state machine owns its own checkpoint tick `s.v`; never sleep past due checkpoint.)
  if due and O.split_learn and splitq_active and (t == "splitter" or t == "lane-splitter") and H.splitq.due_ready(rec, now) then
    due = nil
  end
  -- (crossings game: a splitter is never passed over whole, whatever its lanes' last check said.)
  if due then
    local hold, stand = H.sxp_holding(b, v)
    if (O.crossings == "game" and (t == "splitter" or t == "lane-splitter"))
        or (fix and (rec[19] or splitter_held(b, v, t, far)))
        or (O.det_split and (rec[5] or rec[18])) then
      due = nil
    elseif hold then
      -- (sx_packed: a splitter whose rows hold a front is checked every update unless standing under sxp_stand_sleep.)
      if O.sxp_stand_sleep and stand then
        due = math.min(due, now + H.SPLIT_PC_TICKS)
      else
        due = nil
      end
    end
  end
  if due and now < due and not b.wake[v] then
    M.counts.quiet_belts = (M.counts.quiet_belts or 0) + 1
    if H.mark then H.viewer.skipped(b, v, "quiet") end
    rec[9] = now
    return 0.5
  end
  local lines = H.lines_of(belt, v)
  local meta_changed, meta_units = false, 0
  if fix and (rec[18] or rec[19]) then
    rec[19] = nil
    local ex = (H.splitter_meta_snap and H.splitter_meta_snap(b, belt, v, rec)) or H.splitter_extra(belt)
    meta_units = 1
    if ex ~= rec[20] then
      rec[20] = ex
      rec._ex_same = 0
      meta_changed = true
      if O.det_split then
        H.bump_belt_topo(b, v, true)
        if H.compute_belt_sig then H.compute_belt_sig(rec) end
      end
      if H.splitq and H.splitq.wake_side then
        H.splitq.wake_side(b, v, nil, nil, "circuit")
      end
    elseif rec[18] ~= nil and (rec._ex_same or 0) < 2 then
      rec._ex_same = (rec._ex_same or 0) + 1
    end
  end
  -- (split_quiet / split_learn: settled splitter sides go unread until next checkpoint.)
  if not meta_changed and lines.input > 0 and (rec.sq or O.split_quiet or (O.split_learn and splitq_active)) and H.splitq.step(b, v, rec, lines, now, p) then
    rec[9] = now
    b.wake[v] = nil
    if b.wake_side then b.wake_side[v] = nil end
    return 0.3 + meta_units
  end
  -- (pflow: steady packed splitter flow prediction & skip, belt_sim_pflow.lua.)
  if not meta_changed and lines.input > 0 and H.pflow then
    local pf_skip, pf_u = H.pflow.step(b, belt, v, rec, lines, now, p, far, leaving_hold)
    if pf_skip then
      rec[9] = now
      b.wake[v] = nil
      if b.wake_side then b.wake_side[v] = nil end
      return pf_u + meta_units
    end
  end
  -- (step_dc: a splitter step reads each lane's get_detailed_contents once; off = every read asks the game.)
  local dc_active = lines.input > 0 and O.step_dc
  if dc_active then
    H.begin_step_dc(v)
  end
  -- (lane_next: each lane's next as the client was told, looked at too.)
  local units = meta_units + H.next_check(b, v, p, "next_fix")
  local changed, settled = meta_changed, false
  -- (crossings hints: a splitter's outputs as they were, to tell whether they changed.)
  local hint = lines.input > 0 and p and H.hints_active() and not ((fix or O.splitter_tier) and far)
  -- (sx_packed: packed rows for the sides without hints, to a client that reads them.)
  local sxp = hint and H.sxp_client()
  local sh0_was, sh1_was, sxp0_1, sxp0_2, sxp1_1, sxp1_2
  if lines.input > 0 then
    for i = lines.input + 1, #lines do
      H.note_sig(b.lanes[v * LANE_KEYS + i], i)
    end
    sh0_was, sh1_was = rec.sh0, rec.sh1
    local s0 = b.sxp and b.sxp[v * 2]
    local s1 = b.sxp and b.sxp[v * 2 + 1]
    sxp0_1, sxp0_2 = s0 and s0[1] or 0, s0 and s0[2] or 0
    sxp1_1, sxp1_2 = s1 and s1[1] or 0, s1 and s1[2] or 0
  end
  if meta_changed then
    for i = 1, #lines do
      if b.lanes[v * LANE_KEYS + i] then
        units = units + H.read_lane(b, belt, v, i, lines, true, p, nil, nil, nil, nil, "meta")
      end
    end
  end
  local wake_s, wake_k = false, false
  if not meta_changed then
    if O.splitter_sleep and lines.input > 0 then
      for i = lines.input + 1, #lines do
        local u, ev, wk = H.watch_lane(b, belt, v, i, lines, p, far, nil, leaving_hold)
        units = units + u
        changed = changed or ev == 1 or ev == 3
        settled = settled or ev == 2
        if wk ~= nil then
          local es = (i - 1) % 2
          if wake_s == false then wake_s = es elseif wake_s ~= es then wake_s = nil end
          if wake_k == false then wake_k = wk elseif wake_k ~= wk then wake_k = nil end
        end
      end
      local per = rec[15]
      for i = 1, lines.input do
        local side = H.line_side(lines, i)
        local _, _, o0, o1 = H.side_lines(lines, side)
        local lr0 = b.lanes[v * LANE_KEYS + o0]
        local lr1 = b.lanes[v * LANE_KEYS + o1]
        local need0 = (per and per[o0] == 0) and 1 or 2
        local need1 = (per and per[o1] == 0) and 1 or 2
        local side_still = lr0 ~= nil and (lr0[7] or 0) >= 1 and (lr0[1] or 0) >= need0
            and lr1 ~= nil and (lr1[7] or 0) >= 1 and (lr1[1] or 0) >= need1
        local u, ev, wk = H.watch_lane(b, belt, v, i, lines, p, far, side_still, leaving_hold)
        units = units + u
        changed = changed or ev == 1 or ev == 3
        settled = settled or ev == 2
        if wk ~= nil then
          local es = (i - 1) % 2
          if wake_s == false then wake_s = es elseif wake_s ~= es then wake_s = nil end
          if wake_k == false then wake_k = wk elseif wake_k ~= wk then wake_k = nil end
        end
      end
    else
      for i = 1, #lines do
        local u, ev, wk = H.watch_lane(b, belt, v, i, lines, p, far, nil, leaving_hold)
        units = units + u
        changed = changed or ev == 1 or ev == 3
        settled = settled or ev == 2
        if wk ~= nil then
          local es = (i - 1) % 2
          if wake_s == false then wake_s = es elseif wake_s ~= es then wake_s = nil end
          if wake_k == false then wake_k = wk elseif wake_k ~= wk then wake_k = nil end
        end
      end
    end
  end
  if wake_k ~= false and O.det_split and O.det_backpressure and H.wake_upstream then
    H.wake_upstream(b, v, 4, wake_s, wake_k)
  end
  if hint then
    -- (A side whose outputs changed, unless packed with one kind: its hints.)
    local sides = lines.input == 2 and 1 or 2
    for side = 0, sides - 1 do
      local _, _, o0, o1 = H.side_lines(lines, side)
      -- (split_quiet: a settled side gets no hints and no rows.)
      local moved = not H.splitq.quiet_side(b, v, rec, side)
        and (H.sig_changed(b.lanes[v * LANE_KEYS + o0], o0) or H.sig_changed(b.lanes[v * LANE_KEYS + o1], o1))
      -- (sx_*: sides, sides whose outputs changed, those exempt as packed, those hinted: measured only, B3.)
      M.counts.sx_sides = (M.counts.sx_sides or 0) + 1
      local packed = false
      if moved then
        M.counts.sides_crossed = (M.counts.sides_crossed or 0) + 1
        packed = H.split_packed(b, v, lines, side)
        -- (split_quiet / split_learn: a side packed with one kind is hinted too until it has been taught.)
        if packed and (O.split_quiet or (O.split_learn and splitq_active)) and H.splitq.teaching(rec, side, now) then
          packed = false
          M.counts.sq_packed_hinted = (M.counts.sq_packed_hinted or 0) + 1
        end
        if packed then
          M.counts.sx_packed = (M.counts.sx_packed or 0) + 1
        end
      elseif sxp and not H.splitq.quiet_side(b, v, rec, side) then
        -- (sx_packed: a standing packed side gets its rows too, so the client holds what the game holds.)
        packed = H.split_packed(b, v, lines, side)
      end
      -- (sx_packed: a side with no hints this update, packed with one kind or over hint_units, goes by packed rows;
      -- one hinted again leaves them. Off, or a client without `sxp`: as before.)
      local rows = sxp and packed
      if moved and not packed then
        M.counts.sx_hinted = (M.counts.sx_hinted or 0) + 1
        if H.cert and H.cert.on(b) then
          H.cert.on_sig_changed(b, v)
        end
        -- (Under hint_units, their own share: hints never take the round over its bound, cut the square
        -- (bs.cut) or bring belt_lanes and bfar back. None left: the side goes without, as sim.)
        if H.hint_left(b) then
          local u, id0, id1, fo0, fo1 = H.emit_hints(v, side, lines, p)
          H.hint_spend(b, u)
          units = units + u
          if sxp then
            H.sxp_leave(b, v, side, p, id0, id1)
            H.let_off(b, v, side)
          end
          -- (split_quiet / split_learn: the client was told a crossing of this side.)
          if O.split_quiet or (O.split_learn and splitq_active) then
            H.splitq.taught(b, v, rec, belt, side, now, p, id0, id1, fo0, fo1)
          end
        else
          M.counts.sx_skipped = (M.counts.sx_skipped or 0) + 1
          rows = sxp
        end
      elseif sxp and not packed and b.sxp and b.sxp[v * 2 + side] and not H.splitq.quiet_side(b, v, rec, side) then
        -- (A side that went by rows, standing now with mixed items: kept on rows until hinted.)
        rows = true
      end
      if rows and not H.splitq.quiet_side(b, v, rec, side) then
        units = units + H.sxp_side(b, v, side, lines, p, moved)
      end
    end
  end
  if lines.input > 0 and not meta_changed and O.split_learn and splitq_active then
    H.splitq.observe_standing(b, v, rec, belt, lines, now, p)
  end
  if not sxp and b.sxp and lines.input > 0 and (b.sxp[v * 2] or b.sxp[v * 2 + 1]) then
    -- (No rows for it now: far, /f3d-bs sx_packed off, the client's hello without sxp. Its rows end, so the
    -- client's holds don't outlive them.)
    H.sxp_leave(b, v, 0, p)
    H.sxp_leave(b, v, 1, p)
  end
  -- (Only belts whose every lane can be quiet: not leading out, not fed from outside, no circuit.)
  if not (b.oset[v] or (O.feed_edges and b.iset[v]) or rec[5] or (O.det_split and rec[18]) or (O.split_learn and H.splitq.on() and lines.input > 0)) then
    if M.quiet_ticks > 0 then
      due = math.huge
      local qa = M.quiet_after
      for i = 1, #lines do
        local lr = b.lanes[v * LANE_KEYS + i]
        if lr then
          -- (One lane that doesn't stand keeps the whole belt watched: the rest needn't be looked at.)
          if (lr[7] or 0) < qa then
            due = now
            break
          end
          local qt = H.quiet_for(rec, lr)
          if qt > 0 and not (O.checkpoints and H.checkpoint_lane(rec, belt, i, lines)) and not H.crossing_lane(b, v, i, lines) then
            local d = lr[6] + qt
            if d < due then
              due = d
            end
          else
            due = now
          end
        end
      end
      if due > now and O.sxp_stand_sleep then
        local hold, stand = H.sxp_holding(b, v)
        if hold and stand then
          due = math.min(due, now + H.SPLIT_PC_TICKS)
        end
      end
      rec[13] = due > now and due or nil
    end
  end
  -- (ins_driven: a belt in its window whose lanes all settled leaves it.)
  if rec[13] and b.iwin and b.iwin[v] then
    b.iwin[v] = nil
  end
  -- Changed: the belts it feeds read too, as far as the client can have carried an item on since
  -- the last check (one an inserter took there that the client still had is gone from them; one
  -- dropped there that ran on shows).
  local last = rec[9] or now
  rec[9] = now
  -- (Only where an inserter, a drill or a splitter put or took items: elsewhere the client's
  -- simulation already carries them as the game does.)
  local t = rec[14] or belt.type
  local was_woke = b.wake[v]
  b.wake[v] = nil
  if b.wake_side then b.wake_side[v] = nil end
  local pickup_woke = O.wake_strict and was_woke and rec[11] == 2
  -- (drill_tails: a drill dropping here put out since its check before: the tails back to then.)
  local since = last
  local dsince = b.dwake and b.dwake[v]
  if dsince then
    b.dwake[v] = nil
    since = math.min(since, dsince)
  end
  -- (On this tick, as the lane's own read: a read a tick later would move this one's items. Apart
  -- from the units the steady limit counts, so every input spot is checked first.)
  local extra = 0
  local is_sp = t == "splitter" or t == "lane-splitter"
  local sp_dirty = false
  if is_sp then
    local out_changed = meta_changed
    if not out_changed then
      for i = lines.input + 1, #lines do
        if H.sig_changed(b.lanes[v * LANE_KEYS + i], i) then
          out_changed = true
          break
        end
      end
    end
    local s0 = b.sxp and b.sxp[v * 2]
    local s1 = b.sxp and b.sxp[v * 2 + 1]
    local hold_changed = leaving_hold or rec.sh0 ~= sh0_was or rec.sh1 ~= sh1_was
      or (s0 and s0[1] or 0) ~= sxp0_1 or (s0 and s0[2] or 0) ~= sxp0_2
      or (s1 and s1[1] or 0) ~= sxp1_1 or (s1 and s1[2] or 0) ~= sxp1_2
    sp_dirty = out_changed or hold_changed
    if sp_dirty then
      changed = true
    end
  end
  if (changed or dsince) and O.quiet_pc and (rec[11] or is_sp) then
    -- (quiet_pc: the belts its tails reach woken, read or not: a put or take there runs on into them.)
    H.wake_after(b, v, H.TAIL_DEPTH)
  end
  local c = storage.f3d and storage.f3d.client
  local skip_tail = O.tail_lean and c and c.sp and H.sched and H.sched.on() and dsince and not changed and not pickup_woke
  if not far and not skip_tail and (changed or dsince or pickup_woke) and M.tails and (rec[11] or is_sp) and H.extra_left(b) then
    local r0, c0 = M.counts.read, H.set_cause("tail")
    for _, u in ipairs(rec[7] or EMPTY_T) do
      local skip_u = O.tail_lean and is_sp and not rec[11] and not sp_dirty
        and H.cert and H.cert.on(b) and H.cert.unit_steady and H.cert.unit_steady(b, u)
      if not skip_u then
        extra = extra + H.catch_up(b, u, math.max(1, now - since), p, H.CATCH_DEPTH - H.TAIL_DEPTH + 1, nil, true)
      end
    end
    H.set_cause(c0)
    M.counts.r_tail = (M.counts.r_tail or 0) + M.counts.read - r0
    if dsince and not changed then
      M.counts.r_drill = (M.counts.r_drill or 0) + M.counts.read - r0
    end
  end
  if not far and settled and M.settle_around and (rec[11] or t == "splitter" or t == "lane-splitter") and H.extra_left(b) then
    local r0 = M.counts.read
    extra = extra + H.settle_around(b, v, p)
    M.counts.r_settle = (M.counts.r_settle or 0) + M.counts.read - r0
  end
  H.extra_spend(b, extra)
  local check_frz = O.freeze_watch and rec[24] and H.req_heat()
  if rec[5] or check_frz then
    local off = (rec[5] and H.is_off(belt) or false) or (check_frz and H.is_frozen(belt) or false)
    units = units + 1
    if off ~= (rec[6] or false) then
      M.counts.of = M.counts.of + 1
      if O.det_split then
        H.bump_belt_topo(b, v, true)
      end
      -- (quiet_pc: the belts after it start or stop: woken.)
      H.wake_after(b, v, H.TAIL_DEPTH)
      if p then
        p.of[#p.of + 1] = S(v)
        p.of[#p.of + 1] = S(off and 1 or 0)
      end
      if H.cert and H.cert.on(b) then
        H.cert.on_circuit_toggle(b, v)
      end
      if H.splitq and H.splitq.wake_side then
        H.splitq.wake_side(b, v, nil, nil, "circuit")
      end
    end
    rec[6] = off
  end
  if lines.input > 0 and H.pflow then
    H.pflow.observe(b, belt, v, rec, lines, now, p, far, meta_changed, changed)
  end
  if dc_active then
    H.clear_step_dc()
  end
  if not O.inputs_first then
    return units + extra
  end
  return units, extra
end

local function do_step_watch(b, rec, v, p, period, far)
  local belt = rec[1]
  local st = rec[14]
  -- (sched: a drop belt only drills put on isn't watched every update: their puts are read at their ticks, belt_sim_sched.lua;
  -- it is while woken, in a put's window (ins_window) or at the square's edge.)
  if H.sched.unwatched(b, rec) and not b.wake[v]
      and not (O.sched_blocked_sleep and H.sched.has_blocked_belt and H.sched.has_blocked_belt(b, v))
      and not (b.iwin and b.iwin[v] and b.count <= b.iwin[v])
      and not b.oset[v] and not (O.feed_edges and b.iset[v]) then
    M.counts.sched_watch_skipped = (M.counts.sched_watch_skipped or 0) + 1
    if H.mark then H.viewer.skipped(b, v, "sched_skip") end
    return 0.2
  end
  -- (sched_loader: a scheduled loader and the belt next to it are read at the loader's checks, belt_sim_sched.lua, not
  -- watched every update; at the square's edge they are.)
  if H.sched.loader_skip(b, v, rec) and not b.oset[v] and not (O.feed_edges and b.iset[v]) then
    b.wake[v] = nil
    if b.wake_side then b.wake_side[v] = nil end
    M.counts.sched_loader_watch_skipped = (M.counts.sched_loader_watch_skipped or 0) + 1
    if H.mark then H.viewer.skipped(b, v, "loader_skip") end
    return 0.2
  end
  local is_sp = st == "splitter" or st == "lane-splitter"
  if far and is_sp and H.ahead.has(b, v) then
    far = false
  end
  local sp_far = far or splitter_is_far(b, rec, st, v)
  local leaving_hold = false
  if is_sp and sp_far and p then
    leaving_hold = rec.sh0 or rec.sh1 or H.sxp_holding(b, v)
    if leaving_hold then
      b.wake[v] = true
      if b.wake_side then b.wake_side[v] = nil end
      if H.splitq and H.splitq.wake_side then
        H.splitq.wake_side(b, v, nil, nil, "leave")
      end
    end
    if rec.sh0 or rec.sh1 then
      H.leave_sh(v, rec, p)
    end
    if b.sxp then
      H.sxp_leave(b, v, 0, p)
      H.sxp_leave(b, v, 1, p)
    end
  end
  if O.quiet_first and (O.crossings ~= "game" or (st ~= nil and not is_sp))
      and not (perf.on("splitter_fix") and is_sp and (rec[19] or splitter_held(b, v, st, sp_far)))
      and not (O.det_split and (rec[5] or rec[18]))
      and not (is_sp and H.splitq and ((not (O.opt_034_master ~= false and O.split_evid_034 == true) or O.split_quiet or rec.sq ~= nil) and H.splitq.due_ready(rec, game.tick))) then
    local hold, stand = false, false
    if is_sp then
      hold, stand = H.sxp_holding(b, v)
    end
    local due = rec[13]
    if hold then
      if O.sxp_stand_sleep and stand then
        due = due and math.min(due, game.tick + H.SPLIT_PC_TICKS) or nil
      else
        due = nil
      end
    end
    if due and game.tick < due and not b.wake[v] then
      M.counts.quiet_belts = (M.counts.quiet_belts or 0) + 1
      if H.mark then H.viewer.skipped(b, v, "quiet") end
      rec[9] = game.tick
      return 0.5
    end
  end
  if O.splitter_tier and not H.fs and is_sp and sp_far and not b.wake[v] and not b.oset[v]
      and not (O.feed_edges and b.iset[v]) and not rec[19] and O.crossings ~= "game"
      and not ((not (O.opt_034_master ~= false and O.split_evid_034 == true) or O.split_quiet or rec.sq ~= nil) and H.splitq.due_ready(rec, game.tick)) then
    local skip = floor(tonumber(O.splitter_far_skip) or 0)
    if skip > 1 and ((b.count or 0) + v) % skip ~= 0 then
      M.counts.splitter_tier_skips = (M.counts.splitter_tier_skips or 0) + 1
      rec[9] = game.tick
      return 0.5
    end
  end
  if not belt.valid then
    H.drop_belt(b, v, p)
    return 1
  end
  return step_watch(b, belt, v, rec, p, sp_far, leaving_hold)
end

H.do_step_watch = do_step_watch

local function do_step(b, kind, v, p, period, far)
  if kind == 7 then
    return actor_check(b, v, period, p)
  elseif kind == 2 then
    -- A group of asked lanes, read on this tick with the packed runs round them (while the reads
    -- for accuracy have room).
    return step_asked(b, v, p)
  end
  local rec = b.belts[v]
  if not rec then
    return 1
  end
  if kind == 3 then
    local st = rec[14]
    local is_sp = st == "splitter" or st == "lane-splitter"
    if is_sp then
      M.counts.watch_split_visits = (M.counts.watch_split_visits or 0) + 1
    else
      M.counts.watch_lane_visits = (M.counts.watch_lane_visits or 0) + 1
    end
    local sname = is_sp and "bs.watch.split" or "bs.watch.lane"
    local tw = (profile.active and not far) and profile.accum_start(sname) or nil
    local u, x = do_step_watch(b, rec, v, p, period, far)
    if tw then
      profile.accum_stop(sname, tw)
    end
    return u, x
  end
  local belt = rec[1]
  -- (quiet_first: a watched belt whose every lane is quiet is passed over before its `valid` is read:
  -- one API call per watched belt per update for nothing. One gone without an event is found when its
  -- check comes up. A splitter under crossings game is never passed over whole: below, as before; under sim and
  -- hints one is when all its lanes were quiet (a packed output with mixed items still flowing never is: its
  -- id checks keep it unquiet, watch_lane). A record without its type (rec[14]) counts as a splitter: never
  -- passed over under game.)
  if not belt.valid then
    H.drop_belt(b, v, p)
    return 1
  end
  if kind == 1 then
    return H.load_belt(b, belt, v, rec[2], rec[3], p)
  end
  return H.drift_check(b, belt, v, p)
end

-- On the update's tick (and across ticks under edge_budget): the lanes leading out of what is sent,
-- checked and read in full where they changed (the client's walls are then where the game's fronts
-- are at the update's tick); every lane of the belts fed from outside it, the same (what came in
-- is then the game's at the update's tick). Returns the units.
do
  -- (fs_bands: an edge belt in band k on every period-th update, by its unit number.)
  local function edge_turn(b, unit, sq)
    return not sq or (unit + b.count) % options.fs_mult(H.fs_band_of_unit(b, unit), H.fs_period or 6, sq) == 0
  end

  local function start_edge_queue(b)
    local sq = H.fs and options.fs_squeeze()
    local fed = {}
    for unit in pairs(O.feed_edges and b.iset or EMPTY_T) do
      if edge_turn(b, unit, sq) then
        fed[#fed + 1] = unit
      end
    end
    table.sort(fed)
    local list = {}
    for unit in pairs(b.oset) do
      if edge_turn(b, unit, sq) then
        list[#list + 1] = unit
      end
    end
    table.sort(list)
    return { fed = fed, fi = 1, list = list, li = 1, count = b.count }
  end

  local function edge_budget_cap()
    if M.edge_cap then
      return M.edge_cap
    end
    local head = math.max(0, floor(budget.left() * UNITS_PER_BUDGET_UNIT))
    return math.max(H.EDGE_MIN, math.min(H.EDGE_MAX, head))
  end

  function H.edge_step(b, p, cap, spend)
    local q = b.edge_q
    if not q then
      return 0
    end
    if cap == nil then
      cap = edge_budget_cap()
    end
    local units = 0
    local now = game.tick
    local dedup = O.det_split and O.det_fullread_opt and O.det_dedup_reads
    local c0 = H.set_cause("edge")
    local t = profile.start()
    while q.fi <= #q.fed and units < cap do
      local unit = q.fed[q.fi]
      q.fi = q.fi + 1
      local rec = b.belts[unit]
      if O.feed_edges and b.iset[unit] and rec and rec[1].valid then
        local belt = rec[1]
        local lines = H.lines_of(belt, unit)
        for i = 1, #lines do
          local lr = b.lanes[unit * LANE_KEYS + i]
          if not (dedup and lr and lr[5] == now) then
            units = units + H.watch_lane(b, belt, unit, i, lines, p, nil, nil, nil, true)
          end
        end
        M.counts.feeds = (M.counts.feeds or 0) + 1
      end
    end
    profile.stop("bs.feed", t)
    t = profile.start()
    while q.li <= #q.list and units < cap do
      local unit = q.list[q.li]
      q.li = q.li + 1
      local rec = b.belts[unit]
      if b.oset[unit] and rec and rec[1].valid then
        local belt = rec[1]
        local lines = H.lines_of(belt, unit)
        -- (lane_next: a lane leading out told otherwise is read with its meta first, its wall with it; then only
        -- the lanes leading out, as the client walls only those.)
        if not O.edge_next_dirty or rec[23] or b.nref[unit] then
          units = units + H.next_check(b, unit, p, "next_fix")
        end
        for i = 1, #lines do
          -- (The record's answer first, the game's after: most of a belt's lines don't lead out.)
          if (not O.lane_next or H.lane_out(b, rec, unit, i, belt)) and H.exit_line(belt, i) then
            local lr = b.lanes[unit * LANE_KEYS + i]
            if not (dedup and lr and lr[5] == now) then
              units = units + H.watch_lane(b, belt, unit, i, lines, p, nil, nil, nil, true)
            end
          end
        end
      end
    end
    profile.stop("bs.edge", t)
    H.set_cause(c0)
    if spend and units > 0 then
      budget.spend(units / UNITS_PER_BUDGET_UNIT, "bsedge")
    end
    if q.fi > #q.fed and q.li > #q.list then
      b.edge_q = nil
    else
      M.counts.edge_slices = (M.counts.edge_slices or 0) + 1
    end
    return units
  end

  function H.check_edges(b, p)
    if not O.edge_budget then
      b.edge_q = start_edge_queue(b)
      return H.edge_step(b, p, math.huge, false)
    end
    local cap = edge_budget_cap()
    local units = 0
    if b.edge_q then
      local prev_count = b.edge_q.count
      units = units + H.edge_step(b, p, cap, true)
      if not b.edge_q and prev_count ~= b.count and units < cap then
        b.edge_q = start_edge_queue(b)
        units = units + H.edge_step(b, p, cap - units, true)
      end
      return units
    end
    b.edge_q = start_edge_queue(b)
    return H.edge_step(b, p, cap, true)
  end
end

-- The spool (send_cap): parts waiting to be sent, oldest first, each {head, part number, the part's
-- ranges, the update's tick, the head's numbers for part_bin}. Module-local: only what is sent depends on it, never storage, and a
-- peer that loaded the save mid-update sends less.
-- spool_clients (on; off: one spool for every client, as before): a spool per client, by its state table (weak,
-- as `pays`). One spool for all sent a client's waiting parts while another was served, to that other client.
local spool = {}
local spools = setmetatable({}, { __mode = "k" })

-- The served client's spool.
local function cur_spool()
  if not O.spool_clients then
    return spool
  end
  local key = storage.f3d
  local sp = spools[key]
  if not sp then
    sp = {}
    spools[key] = sp
  end
  return sp
end

-- The served client's spool emptied.
local function clear_spool()
  if O.spool_clients then
    spools[storage.f3d] = nil
  else
    spool = {}
  end
end
H.SPOOL_LONG = 12

-- Sends the spool's next parts: at least one, then more while the tick's bytes stay under `cap`; with
-- more than SPOOL_LONG parts waiting (updates coming faster than the cap sends them), two at least.
local function spool_step(cap)
  local spool = cur_spool()
  if #spool == 0 then
    return 0
  end
  local bytes, sent = 0, 0
  local bin = transport.binary(2)
  while #spool > 0 do
    local item = spool[1]
    -- (bse.text: the part's text, or its bytes (bse.bin); bse.send: handing it to transport, a datagram
    -- when the batch fills. The part's `k` is its update's tick, not this one's.)
    local te = profile.start()
    local body
    if bin then
      -- (32-bit, else 64-bit when some number doesn't fit, else the text as before.)
      local ok
      ok, body = pcall(part_bin, item[5], item[4], item[2], item[3], 4)
      if not ok then
        ok, body = pcall(part_bin, item[5], item[4], item[2], item[3], 8)
        M.counts.bin_wide = (M.counts.bin_wide or 0) + 1
      end
      if not ok then
        body = nil
        M.counts.bin_text = (M.counts.bin_text or 0) + 1
      end
      profile.stop("bse.bin", te)
    end
    local size
    if body then
      te = profile.start()
      transport.send_frame(transport.KIND_BS, "bs", body)
      size = #body
    else
      te = profile.start()
      local text = part_text(item[1], item[2], item[3])
      profile.stop("bse.text", te)
      te = profile.start()
      transport.send_text_at("bs", item[4], text)
      size = #text
    end
    profile.stop("bse.send", te)
    bytes, sent = bytes + size, sent + 1
    table.remove(spool, 1)
    if bytes >= cap and not (#spool > H.SPOOL_LONG and sent < 2) then
      break
    end
  end
  M.counts.spooled = (M.counts.spooled or 0) + sent
  return bytes
end

-- How many parts wait in the spool (tests).
function M.spooled()
  return #cur_spool()
end

-- The served client's spool itself (tests).
function M.spool_list()
  return cur_spool()
end

-- (dl_repeat) `bs` is unreliable: each lane dropped (dl) and each belt switched off or on (of) goes again in the
-- next `dl_repeat` updates' parts. A repeat is idempotent on the client (a dl of a lane it no longer has, an of of the
-- state it has); it is left out when the lane came back since or the belt's state changed again.
function H.repeat_drops(b, p)
  local n = tonumber(O.dl_repeat) or 0
  if n <= 0 then
    b.again = nil
    return
  end
  local again = b.again
  if not again then
    again = { dl = {}, of = {} }
    b.again = again
  end
  -- (What this update sent itself: to go again, its repeats left out.)
  local have_dl, have_of = {}, {}
  for _, v in ipairs(p.dl) do
    local key = tonumber(v)
    have_dl[key] = true
    again.dl[key] = { id = p.id, n = n }
  end
  for x = 1, #p.of - 1, 2 do
    local unit = tonumber(p.of[x])
    have_of[unit] = true
    again.of[unit] = { id = p.id, n = n, v = tonumber(p.of[x + 1]) == 1 }
  end
  for key, e in pairs(again.dl) do
    if e.id ~= p.id then
      e.id, e.n = p.id, e.n - 1
      if not have_dl[key] and not b.lanes[key] then
        p.dl[#p.dl + 1] = S(key)
        M.counts.dl_rep = (M.counts.dl_rep or 0) + 1
      end
      if e.n <= 0 then
        again.dl[key] = nil
      end
    end
  end
  for unit, e in pairs(again.of) do
    if e.id ~= p.id then
      e.id, e.n = p.id, e.n - 1
      local r = b.belts[unit]
      if r and not have_of[unit] and (r[6] or false) == e.v then
        p.of[#p.of + 1] = S(unit)
        p.of[#p.of + 1] = S(e.v and 1 or 0)
        M.counts.of_rep = (M.counts.of_rep or 0) + 1
      end
      if e.n <= 0 or not r then
        again.of[unit] = nil
      end
    end
  end
end

-- Writes the update as `bs` parts. Each part's fields are kept as ranges of the update's lists
-- (nothing copied), written straight into the part's text.
local function emit(b, p, period, fr, work, loading, front, cap)
  H.repeat_drops(b, p)
  -- (grp: the groups of the lanes whose meta goes, lg.)
  H.group.collect(b, p, S)
  local parts, head, scalars = write.build_parts(b, p, period, fr, work, loading, options.part_numbers(), O.near_spool, O.walk_near)
  -- (send_cap: the parts join the spool, sent over the ticks from this one; off, all now.)
  local spool = cur_spool()
  if front then
    local ins = 1
    if spool[1] and spool[1][2] > 1 then
      local head_k = spool[1][4]
      while ins <= #spool and spool[ins][4] == head_k and spool[ins][2] > 1 do
        ins = ins + 1
      end
    end
    for k = #parts, 1, -1 do
      table.insert(spool, ins, { head, k, parts[k], game.tick, scalars })
    end
  else
    local n = #spool
    for k = 1, #parts do
      spool[n + k] = { head, k, parts[k], game.tick, scalars }
    end
  end
  spool_step(cap or options.send_cap())
end

-- Whether the next belt to load lies past walk_near (far_load_cap): the near part is all loaded.
H.IDLE_SHARE = 0.75  -- of the budget left for the tick's queues: idle
-- (built_now) The belts touched since the last tick, worked out now: the places forgotten (forget_touched: chunk
-- lists and targets round them, the loaded belts there listed to read again, a scan asked for), each belt removed
-- dropped (dl), each built inside the square loaded (after dropping a loaded belt under it whose entity is gone:
-- a fast-replace), and the loaded belts listed read again with their meta (lm, sl). Up to `cap` units a tick:
-- what is left waits for the next tick (bs.fresh) or the round's queue (bs.reload). Returns the units.
M.built_units = 2400
local function built_now(b, p, cap)
  local fresh = b.fresh
  if not (fresh or b.dirty) then
    return 0
  end
  local units = 0
  if b.dirty then
    units = units + H.forget_touched(b)
  end
  local sc = b.scan
  local si = world.surface().index
  local now = game.tick
  local seen = sc and map.view_filter(true)
  local list, listed = {}, {}
  local function again(u)
    if u and b.belts[u] and not listed[u] then
      listed[u] = true
      list[#list + 1] = u
    end
  end
  local i = 1
  if fresh then
    -- (A belt touched twice since: its last entry.)
    local last = {}
    for k, f in ipairs(fresh) do
      last[f[2]] = k
    end
    while i <= #fresh and units < cap do
      local f = fresh[i]
      local e, u = f[1], f[2]
      if last[u] == i then
        units = units + 1
        if not e.valid then
          if b.belts[u] then
            H.drop_belt(b, u, p)
            M.counts.built_gone = (M.counts.built_gone or 0) + 1
          end
        elseif e.surface.index ~= si then
          -- (Another surface: not this client's square.)
        elseif b.belts[u] then
          again(u)
        elseif sc and not sc.sel then
          -- (area trace: what is loaded follows the trace; the scan asked for decides.)
          local x, y = f[3], f[4]
          local dx, dy = x - sc.fx, y - sc.fy
          local ring = floor(math.max(dx < 0 and -dx or dx, dy < 0 and -dy or dy))
          local lim = math.min(sc.r, b.edge or sc.r)
          if b.scanning and not b.scanning.near then
            local s2 = b.scanning
            local dx2, dy2 = x - s2.fx, y - s2.fy
            local ring2 = floor(math.max(dx2 < 0 and -dx2 or dx2, dy2 < 0 and -dy2 or dy2))
            if ring2 >= math.min(s2.r, b.edge or s2.r) then
              ring = math.huge
            end
          end
          if ring < lim and (not seen or seen(x, y)) and not teams.hides(e) then
            -- A loaded belt on its tiles whose entity is gone: what it replaced.
            local box = e.bounding_box
            local at = b.at
            if at then
              for tx = floor(box.left_top.x), math.ceil(box.right_bottom.x) - 1 do
                for ty = floor(box.left_top.y), math.ceil(box.right_bottom.y) - 1 do
                  local v = at[tile_key(tx, ty)]
                  local r = v and v ~= u and b.belts[v]
                  if r and not r[1].valid then
                    H.drop_belt(b, v, p)
                    M.counts.built_replaced = (M.counts.built_replaced or 0) + 1
                  end
                end
              end
            end
            units = units + H.load_belt(b, e, u, x, y, p)
            b.direct = b.direct or {}
            b.direct[u] = now
            M.counts.built_loaded = (M.counts.built_loaded or 0) + 1
            if H.cert and H.cert.on(b) then
              H.cert.on_built(b, u)
            end
            -- Its feeders and what it feeds: their records (what they lead into, what feeds them) and shapes.
            local rec = b.belts[u]
            for _, v in ipairs(rec[7]) do
              again(v)
            end
            for _, v in ipairs(rec[8]) do
              again(v)
            end
          end
        end
        local o = f[5]
        if o and o.valid then
          again(o.unit_number)
        end
      end
      i = i + 1
    end
    if i > #fresh then
      b.fresh = nil
    else
      local rest = {}
      for k = i, #fresh do
        rest[#rest + 1] = fresh[k]
      end
      b.fresh = rest
    end
  end
  -- The loaded belts round the places (and those a drop above made lead out of what is sent), then the rest.
  for _, u in ipairs(b.reload or EMPTY_T) do
    again(u)
  end
  b.reload = {}
  local k = 1
  while k <= #list and units < cap do
    local u = list[k]
    if H.sched and H.sched.wake_belt then
      H.sched.wake_belt(b, u)
    end
    local rec = b.belts[u]
    if rec then
      if rec[1].valid then
        local ok, x = requeue.run(b, "load", u, H.load_belt, b, rec[1], u, rec[2], rec[3], p)
        if ok then
          units = units + x
        else
          -- (Tried with the next ones, three times; the rest of the list goes on.)
          if x < 4 * requeue.DELAY then
            b.reload[#b.reload + 1] = u
          end
          requeue.say()
        end
      else
        H.drop_belt(b, u, p)
      end
    end
    k = k + 1
  end
  for x = k, #list do
    b.reload[#b.reload + 1] = list[x]
  end
  M.counts.built_units = (M.counts.built_units or 0) + units
  return units
end

function M.load_limit_now()
  options.read_options()
  local b = storage.f3d.bs
  return b and H.load_limit_now(b) or 0
end

-- Steady units a tick: spread over the update's ticks from what the last one took.
local function steady_units(b, period)
  local u = math.max(M.units_per_tick, ceil((b.work or 0) * 1.5 / math.max(1, period - 1)))
  -- (M.steady_cap: tests only, a starved tick.)
  if M.steady_cap then
    u = math.min(u, M.steady_cap)
  end
  if perf.on("bs_budget_yield") then
    local r = mp.belt_level()
    if perf.on("call_pace") then
      local pl = options.view_level(options.pace_level())
      if pl >= 3 then
        local cap = math.max(200, floor(budget.limit() * UNITS_PER_BUDGET_UNIT * 0.45))
        u = math.min(u, cap)
      elseif pl == 2 then
        local cap = math.max(300, floor(budget.limit() * UNITS_PER_BUDGET_UNIT * 0.60))
        u = math.min(u, cap)
      elseif pl == 1 then
        local cap = math.max(480, floor(budget.limit() * UNITS_PER_BUDGET_UNIT * 0.80))
        u = math.min(u, cap)
      end
    elseif r >= 3 then
      local cap = math.max(400, floor(budget.limit() * UNITS_PER_BUDGET_UNIT * 0.75))
      u = math.min(u, cap)
    end
  end
  return u
end

function M.planned_units()
  options.read_options()
  local b = storage.f3d.bs
  if not b then
    return 0
  end
  local period = rate.period(options.rate_job(), settings.global["f3d-detail-interval"].value, nil, options.rate_cap())
  return floor(steady_units(b, period) / UNITS_PER_BUDGET_UNIT)
end

-- (walk_load_prio) Only for the client whose hello says `wlp` (storage.f3d.client, set from hello: identical on
-- every peer), and only while its own square is still loading (b.thin): any other client, and this one standing,
-- is served as with the option off.
function H.walk_prio()
  if not O.walk_load_prio then
    return false
  end
  local c = storage.f3d and storage.f3d.client
  return c ~= nil and c.wlp == true
end
-- First loads ahead of the steady queue take at most this share of the budget left (at least LOAD_MIN units); the
-- queue keeps at least WLP_QUEUE_FLOOR of its limit, so watched belts' and actors' checks (kinds 3, 7) always run;
-- drift checks (kind 4) take WLP_DRIFT_SHARE of the queue's limit a tick while thin, in full again once they went
-- WLP_DRIFT_MAX ticks without finishing a round's list (b.wlp_dd: the tick they last did, or thinning began).
H.WLP_LOAD_SHARE = 0.5
H.WLP_QUEUE_FLOOR = 0.5
H.WLP_DRIFT_SHARE = 0.25
H.WLP_DRIFT_MAX = 120

function H.refresh_thin(b, clip_fs)
  local fr = H.loaded_edge(b)
  local sc = b.scan
  local edge = sc and math.min(sc.r, b.edge or sc.r)
  if edge and H.fsr and clip_fs then
    edge = math.min(edge, options.draw_radius())
  end
  local unloaded = sc == nil or fr < edge
  local walk_near = tonumber(O.walk_near) or 0
  if H.walk_prio() then
    walk_near = math.max(walk_near, math.max(H.VIEW_NEAR or 56, options.draw_radius()))
  end
  b.thin = unloaded and fr < walk_near or nil
  b.thin_fr = b.thin and fr or nil
  return fr, unloaded, edge
end

local function start_round(b, s, r)
  local round = { v = H.ROUND_V, start = game.tick, units = 0, loaded = 0, fast = 0 }
  b.round = round
  if not (pays[s] and pays[s].id == round.start) then
    pays[s] = H.new_payload(round.start)
  end
  H.round_fields(round, pays[s])
  local t0 = profile.start()
  if not O.built_now then
    b.fresh = nil
  end
  round.units = round.units + H.forget_touched(b)
  round.units = round.units + retry_targets(b)
  profile.stop("bsq.forget", t0)
  t0 = profile.start()
  local f = s.focus
  local lead_f = f
  local lead_moving = false
  local lead = math.min(math.max(0, floor(tonumber(O.walk_lead) or 0)), math.max(0, floor(r / 4)))
  if lead > 0 and (b.move_ticks or 0) >= 3 and game.tick - (b.last_move_t or -100) <= 6 then
    local dx, dy = b.move_dx or 0, b.move_dy or 0
    local d2 = dx * dx + dy * dy
    if d2 > 0 then
      local inv = lead / math.sqrt(d2)
      lead_f = { x = f.x + floor(dx * inv + 0.5), y = f.y + floor(dy * inv + 0.5) }
      lead_moving = true
    end
  end
  H.team_watch(b)
  local sc = b.scan
  -- (scan_step: once it moved max(scan_step_min, r / 12) tiles with scan_step_wide, else max(1, r / 32).)
  local step = 1
  if H.fsr and O.scan_step then
    -- (Full-view: a new scan once the focus moved a quarter of the radius, but never so far that the draw window
    -- leaves the square (half what lies between them), nor less than the draw window's own step.)
    local d = options.draw_radius()
    local smin = math.max(1, floor(tonumber(O.scan_step_min) or 12))
    step = math.max(math.min(math.max(1, floor(d / 2)), math.max(smin, floor(d / 12))), math.min(floor(r / 4), floor((r - d) / 2)))
  elseif O.scan_step then
    if O.scan_step_wide then
      local smin = math.max(1, floor(tonumber(O.scan_step_min) or 12))
      local bound_r = sc and sc.near and math.min(r, sc.near) or r
      step = math.min(math.max(1, floor(bound_r / 2)), math.max(smin, floor(r / 12)))
      local snear = floor(tonumber(O.scan_step_near) or 0)
      if snear > 0 and bound_r >= 24 and bound_r <= 48 then
        step = math.min(step, snear)
      end
    else
      step = math.max(1, floor(r / 32))
    end
  end
  if lead > 0 and lead_moving then
    step = math.min(step, 6)
  end
  local moved = sc and (math.abs(sc.fx - lead_f.x) >= step or math.abs(sc.fy - lead_f.y) >= step)
  -- (area trace: a scan again when the switch, the near square or the trace's bounds changed.)
  local tr = options.trace_on()
  local retrace = sc and ((tr and (sc.near ~= options.near_now() or sc.tkey ~= options.trace_key())) or (not tr and sc.near ~= nil))
  local every = H.fsr and H.SCAN_EVERY * 4 or H.SCAN_EVERY
  if not b.scanning and (b.rescan or not sc or moved or retrace or sc.r ~= r or b.count - (b.scan_count or -every) >= every or b.cap_was ~= options.cap(M.max_items)) then
    if moved then
      M.counts.scan_moved = M.counts.scan_moved + 1
    elseif b.rescan then
      M.counts.scan_dirty = M.counts.scan_dirty + 1
    end
    local periodic = b.count - (b.scan_count or -every) >= every
    local scan034 = O.opt_034_master ~= false and O.scan_retain_034 == true
    local within_delta = sc and ((math.abs(sc.fx - lead_f.x) <= 32 and math.abs(sc.fy - lead_f.y) <= 32)
        or (scan034 and s.scan_chunk_idx and math.abs(sc.fx - lead_f.x) < r and math.abs(sc.fy - lead_f.y) < r))
    local delta_old = O.scan_delta and sc and not b.rescan and not retrace and not tr and not sc.near
        and sc.r == r and not periodic and within_delta
        and sc or nil
    b.scanning = H.new_scan(lead_f, r, delta_old)
    if periodic then
      b.scanning.periodic = true
    end
    if lead_moving then
      b.scanning.lead_moved = true
    end
    b.rescan, b.scan_count, b.cap_was = nil, b.count, options.cap(M.max_items)
  end
  local te = profile.start()
  local fr0 = H.refresh_thin(b, H.walk_prio())
  profile.stop("bsq.edge", te)
  round.q, round.i, round.j = make_queue(b, fr0), 1, nil
  profile.stop("bs.queue", t0)
  return round
end

-- (bre_keep_left) The asked lanes a round that ended early (a small budget, Hold 60) didn't come to: back at the queue's head,
-- in the order asked, so they go before every later ask (queue_bre puts their groups first too: b.bre_left). They were
-- forgotten, and the client asks again only after 30 to 120 ticks, four times at most. A lane read in full since the round
-- began isn't kept, nor what the queue has no room for (BRE_KEEP): it pushes nothing out and never grows past that.
-- The next round takes three quarters of what this one managed (b.bre_fit): the asked lanes stand before the watched belts,
-- which would get nothing till the last ask was served.
H.BRE_FIT_MIN = 16
function H.bre_put_back(b, round, q)
  b.bre_left, b.bre_fit = nil, nil
  if not O.bre_keep_left then
    return
  end
  for i = round.i, #q do
    if q[i][1] == 2 then
      local groups, left, done = q[i][2], {}, 0
      local from = i == round.i and round.j or 1
      for j = 1, from - 1 do
        done = done + #groups[j] - 1
      end
      for j = from, #groups do
        for x = 2, #groups[j] do
          local key = groups[j][x]
          local lr = b.lanes[key]
          if b.bre[key] == nil and not (lr and (lr[5] or -1) >= round.start) then
            left[#left + 1] = key
          end
        end
      end
      local coal = b.breq_hi ~= nil
      local head = not coal and (b.breh or 1) or nil
      local n = coal and (b.bre_n or 0) or #(b.breq or {}) - head + 1
      local most = math.min(#left, math.max(0, H.BRE_KEEP - n))
      if most <= 0 then
        return
      end
      local marks = {}
      b.bre_left, b.bre_fit = marks, math.max(H.BRE_FIT_MIN, floor(done * 3 / 4))
      M.counts.bre_put_back = (M.counts.bre_put_back or 0) + most
      if coal then
        for x = most, 1, -1 do
          local key = left[x]
          b.bre_seq_n = (b.bre_seq_n or 0) + 1
          b.bre[key], b.bre_seq[key], marks[key] = "hi", b.bre_seq_n, true
          H.bre_push_front(b.breq_hi, key, b.bre_seq_n)
        end
        b.bre_n = n + most
      else
        local queue = {}
        for x = 1, most do
          queue[x], b.bre[left[x]], marks[left[x]] = left[x], true, true
        end
        for x = head, head + n - 1 do
          queue[#queue + 1] = b.breq[x]
        end
        b.breq, b.breh = queue, 1
      end
      return
    end
  end
end

local function finish_round(b, round, q, p, period)
  local r0 = M.counts.read
  round.units = round.units + H.check_edges(b, p)
  M.counts.r_edges = (M.counts.r_edges or 0) + M.counts.read - r0
  -- (w: the work but first loads, spread under the work budget's share. ld: lanes inside the square
  -- still to load, or no scan yet.)
  -- (Full-view: `ld`, the bound's loading and b.whole by the draw window alone; the far part loads behind.)
  -- (walk_load: the square loaded whole reaches less than walk_near tiles; the trace's own cap on fr
  -- below doesn't count, its traced belts beyond the near square still loading do.)
  local fr, unloaded = H.refresh_thin(b, true)
  local sc = b.scan
  local loading = unloaded or b.scanning ~= nil
  -- (far_load_cap from here on: this client's square has been loaded whole once. b goes with a handshake,
  -- a resync or a new surface, so each starts uncapped.)
  if not unloaded then
    b.whole = true
  end
  -- (area trace: fr is the near square, every belt of which is loaded, at most; the traced belts
  -- beyond it still loading keep `ld`.)
  if sc and sc.near and fr > sc.near then
    fr = sc.near
  end
  H.let_again(b, p)
  H.bre_put_back(b, round, q)
  if p then
    local t = profile.start()
    emit(b, p, period, fr, round.units - round.loaded, unloaded)
    profile.stop("bs.emit", t)
  end
  H.group.mark_sent(b)
  options.bound(b, round.units - round.loaded, period, loading, M)
  -- (lane_next: reloads the round didn't get to (its first segment) wait for the next round's; they were dropped,
  -- the lanes keeping their old meta.)
  if O.lane_next and q[1] and q[1][1] == 1 and round.i == 1 then
    local list = q[1][2]
    for j = round.j or 1, #list do
      b.reload[#b.reload + 1] = list[j]
    end
    M.counts.reload_kept = (M.counts.reload_kept or 0) + #list - (round.j or 1) + 1
  end
  -- (acc: the accuracy budgets, measured only (BELT-SIM-FIXES E3-4): per queue kind, the lanes the round was
  -- to do and those it left for the next round (reload, bre, watch, drift); the tail/hint shares are counted
  -- where they are asked, belt_sim_watch.lua extra_left/hint_left. Nothing here changes what is sent.)
  local acc = M.counts
  acc.acc_rounds = (acc.acc_rounds or 0) + 1
  -- (fs_bands, measured only: band 0's checks done, each far band's share left undone: /f3d-bs bands.)
  -- (sx_turns: where the watched belts' checks stopped, for the next update to go on from: H.watch_turn.)
  for i = 1, #q do
    if q[i].turn then
      if i < round.i then
        b.wleft = nil
      elseif i == round.i then
        b.wleft = q[i][2][round.j or 1]
      end
      break
    end
  end
  local fsb = H.fs and b.fsb
  if fsb then
    for i = 1, #q do
      local seg = q[i]
      local kind = seg[1]
      if kind == 10 then
        local done = i < round.i and seg[3] or (i == round.i and (round.j or 0) or 0)
        if done < seg[3] then
          local mk = FS_MISS_KEY[seg[2]] or ("fs_miss" .. seg[2])
          acc[mk] = (acc[mk] or 0) + seg[3] - done
        end
      elseif (kind == 3 and seg.turn) or (kind == 7 and seg[2] == fsb.near_a) then
        local done = i < round.i and #seg[2] or (i == round.i and (round.j or 1) - 1 or 0)
        acc.fs_c0 = (acc.fs_c0 or 0) + done
      end
    end
  end
  for i = 1, #q do
    local seg = q[i]
    local kind, list = seg[1], seg[2]
    if kind ~= 9 and H.ACC_NAMES[kind] then
      local last = seg[3] or #list
      local from = i > round.i and 1 or (i == round.i and (round.j or 1) or last + 1)
      local name = H.ACC_NAMES[kind]
      local wk = ACC_WANTED_KEY[name] or ("acc_" .. name .. "_wanted")
      local lk = ACC_LEFT_KEY[name] or ("acc_" .. name .. "_left")
      acc[wk] = (acc[wk] or 0) + last
      acc[lk] = (acc[lk] or 0) + math.max(0, last - from + 1)
    end
  end
  b.sq = b.scan and { b.scan.fx, b.scan.fy, fr } or nil
  b.work = round.units - round.loaded - round.fast
  b.poll_snap_used = nil
end

function M.tick_with_viewer()
  if not H.viewer.start(H) then
    M.tick()
    return H.share_close()
  end
  M.tick()
  H.share_close()
  H.viewer.finish(H)
end

function M.tick()
  H.pays = pays
  H.clear_marks()
  H.clear_seen()
  H.cert.reset()
  H.x_ok = true
  options.read_options()
  perf.sync()
  -- (split_quiet off: no splitter last-set ticks kept in storage, belt_sim_splitq.lua.)
  H.splitq.prune()
  -- (fs_bands: full-view's check schedule by distance this tick; fsr: full-view on, bands or not.)
  H.fs = options.fs_bands_on()
  H.fsr = options.fs_on()
  write.set_raw(transport.binary(2))
  local s = storage.f3d
  local r = options.radius()
  if r <= 0 then
    H.sched.drop_client(s)
    if H.anchor then
      H.anchor.clear(s.bs)
    end
    if H.cert then
      H.cert.clear(s.bs)
    end
    s.bs, pays[s] = nil, nil
    clear_spool()
    if s.pb_live or s.pb_stop then
      H.play.tick(nil)
    end
    return
  end
  -- (send_cap: the last update's parts still waiting go first, under the cap.)
  local bytes_top = spool_step(options.send_cap())
  local b = state()
  if O.det_split then
    b.det_was_on = true
    b.det_audits_this_tick = 0
    b.topo_gen = b.topo_gen or 1
  elseif b.det_was_on or b.bre_lv ~= nil or b.det_audits_this_tick ~= nil or b.topo_gen ~= nil or b.topo_seq ~= nil or b.wake_side ~= nil then
    b.det_was_on = nil
    b.bre_lv = nil
    b.det_audits_this_tick = nil
    b.topo_gen = nil
    b.topo_seq = nil
    b.wake_side = nil
    if b.lanes then
      local lkeys = {}
      for lk in pairs(b.lanes) do
        lkeys[#lkeys + 1] = lk
      end
      table.sort(lkeys)
      for li = 1, #lkeys do
        local lr = b.lanes[lkeys[li]]
        if lr then
          lr._topo = nil
          lr._topo_gen = nil
          lr._meta_t = nil
        end
      end
    end
    if b.belts then
      local bkeys = {}
      for bk in pairs(b.belts) do
        bkeys[#bkeys + 1] = bk
      end
      table.sort(bkeys)
      for bi = 1, #bkeys do
        local br = b.belts[bkeys[bi]]
        if br then
          br._tgen = nil
          br._bsig1 = nil
          br._bsig2 = nil
        end
      end
    end
    if H.clear_tick_dc then
      H.clear_tick_dc()
    end
  end
  local interval = settings.global["f3d-detail-interval"].value
  local job = options.rate_job()
  local pmax = options.rate_cap()
  local period = rate.period(job, interval, nil, pmax)
  local due = rate.due(job, interval, nil, pmax)
  H.fs_period = period
  local surface = world.surface()
  if b.si ~= surface.index then
    M.reset()
    b = state()
    b.si = surface.index
  end
  H.group.begin(b)
  local cf = s.focus
  if b.last_fx ~= nil then
    local dx, dy = cf.x - b.last_fx, cf.y - b.last_fy
    if dx * dx + dy * dy >= 0.0025 then
      if b.last_move_t and game.tick - b.last_move_t <= 6 and b.move_dx and (dx * b.move_dx + dy * b.move_dy > 0) then
        b.move_ticks = (b.move_ticks or 1) + 1
      else
        b.move_ticks = 1
      end
      b.move_dx, b.move_dy, b.last_move_t = dx, dy, game.tick
    elseif b.last_move_t and game.tick - b.last_move_t > 6 then
      b.move_ticks, b.move_dx, b.move_dy = 0, nil, nil
    end
  end
  b.last_fx, b.last_fy = cf.x, cf.y
  H.cert.begin(b)
  -- A new round: the steady work's queue; a new scan when one is wanted and none is being made.
  local round = b.round
  if round and round.v ~= H.ROUND_V then
    -- (A round from an older bridge's save: started again, on every peer.)
    round, b.round = nil, nil
  end
  if not round then
    round = start_round(b, s, r)
  end
  local p = H.payload(b)
  if b.tp_dl and #b.tp_dl > 0 then
    for i = 1, #b.tp_dl do
      p.dl[#p.dl + 1] = b.tp_dl[i]
    end
    b.tp_dl = nil
  end
  local fast = 0
  -- (put_log, measuring only: sample post-tick belt state before anchor/actq/sched reads.)
  if O.put_log then
    H.putlog.sample(b, game.tick)
  elseif H.putlog.on then
    H.putlog.stop()
  end
  -- (hand_puts: records that have waited HOLD ticks for an update, belt_sim_hand.lua.)
  if b.hq then
    H.hand.flush(b)
  end
  -- (split_quiet: the verifications under way, read every tick, belt_sim_splitq.lua.)
  if b.sqw then
    local tsq = profile.start()
    H.splitq.tick(b, p)
    profile.stop("bs.splitq", tsq)
  end
  -- (edge_flow: the lanes leading out that moved lately, sampled every tick, belt_sim_edge.lua.)
  if b.ef then
    local tef = profile.start()
    H.edge.tick(b)
    profile.stop("bs.ef", tef)
  end
  -- (sched: the drills' checks due this tick, belt_sim_sched.lua; sched_world: once per surface per tick.)
  if O.sched_world then
    H.sched.clear_client(b)
    local ck = s.client and s.client.port
    if b.sched_ck and b.sched_ck ~= ck then
      H.sched.drop_client(s)
    end
    b.sched_ck = ck
    if O.sched or storage.f3d_sched then
      local tsc = profile.start()
      fast = fast + H.sched.tick_world(surface, period)
      profile.stop("bs.sched", tsc)
    end
  else
    H.sched.clear_world()
    if O.sched or b.src then
      local tsc = profile.start()
      fast = fast + H.sched.tick(b, p, period)
      profile.stop("bs.sched", tsc)
    end
  end
  if O.mach_anchor or b.anchors or O.anchor_pnet then
    local ta = profile.start()
    fast = fast + H.anchor.tick(b, p, period)
    profile.stop("bs.anchor", ta)
    if O.actq_live and b.anchor_bi ~= nil then
      b.poll_alist = nil
    end
  end
  if not O.actq_live and b.poll_alist and H.clear_poll_alist then
    H.clear_poll_alist(b)
  end
  if b.act_qt and #b.act_qt > 0 then
    local td = profile.start()
    fast = fast + ACTQ.drain(b, game.tick, period, p)
    profile.stop("bs.actq", td)
  end
  ACTQ.look(b, game.tick)
  -- (built_now: belts built, turned, replaced or removed since the last tick, on this tick. Counted as first
  -- loads are, outside the steady work the bound and the next round's share go by.)
  if O.built_now and (b.fresh or b.dirty) then
    local tb = profile.start()
    local built = built_now(b, p, M.built_units)
    H.group.step(b, p)
    profile.stop("bs.built", tb)
    round.units = round.units + built
    round.loaded = round.loaded + built
    if O.near_spool and not due and built > 0 and p and (round.lm or round.sl or #p.dl > 0 or #p.of > 0) then
      local live = { id = p.id, lm = p.lm, sl = p.sl, qu = p.qu, sp = p.sp or {}, pc = {}, pf = p.pf and {} or nil, dl = p.dl, of = p.of, ew = {}, sh = {}, sx = {},
        lgk = p.lgk }
      p.lm, p.sl, p.qu, p.sp, p.dl, p.of, p.lgk = {}, {}, {}, {}, {}, {}, nil
      H.round_fields(round, p)
      local fr_now = H.loaded_edge(b)
      local sc_now = b.scan
      local edge_now = sc_now and math.min(sc_now.r, b.edge or sc_now.r) or 0
      if H.fsr then
        edge_now = math.min(edge_now, options.draw_radius())
      end
      local unloaded_now = sc_now == nil or fr_now < edge_now
      local cap_left = math.max(1, options.send_cap() - bytes_top)
      emit(b, live, period, fr_now, 0, unloaded_now, true, cap_left)
    end
  end
  -- (playback: the lanes near the focus whose turn it is, read whole every tick, belt_playback.lua. After the belts
  -- built or removed this tick, before the rest reads: what it read is not read again.)
  if O.playback or b.pb or s.pb_live or s.pb_stop then
    local tpb = profile.start()
    H.play.tick(b)
    profile.stop("bs.play", tpb)
  end
  local steady = steady_units(b, period)
  local burst = H.DUE_BURST
  if perf.on("bs_budget_yield") then
    local bl = mp.belt_level()
    if perf.on("call_pace") then
      bl = options.view_level(options.pace_level())
      if bl >= 3 then
        burst = 1.15
      elseif bl == 2 then
        burst = 1.30
      elseif bl == 1 then
        burst = 1.50
      end
    elseif bl >= 3 then
      burst = 1.5
    end
  end
  local limit = due and steady * burst or steady
  local spent = 0
  -- (pace: the queue's own cap this tick, qcap; qspent its units this tick, round.qs this update's so far.)
  -- (Calls too, qn of ccap: a check's units are not its cost (an actor's check is a few units and several API calls,
  -- a quiet belt's a fraction), so a tick stops at whichever share it reaches first.)
  local qcap, qspent, ccap, qn = math.huge, 0, math.huge, 0
  if O.pace then
    round.tk = (round.tk or 0) + 1
    if not due and b.qlast then
      local left = math.max(1, period + 1 - round.tk)
      qcap = math.max(H.PACE_MIN, ceil((b.qlast * H.PACE_MARGIN - (round.qs or 0)) / left))
      ccap = math.max(H.PACE_MIN_CALLS, ceil(((b.qclast or 0) * H.PACE_MARGIN - (round.qc or 0)) / left))
    end
  end
  -- The scan (over as many ticks as it takes), then the steady queue.
  if b.scanning then
    local t = profile.start()
    -- (scan_incremental: the scan takes at most SCAN_SHARE of the tick's units, the steady queue the rest; it
    -- took what it needed first before, so a walk's scans held the watched belts' checks back.)
    -- (The first scan, nothing loaded yet, takes it all as before.)
    local scan_limit = O.scan_incremental and b.scan and math.max(64, floor(limit * 0.5)) or limit
    local scap = b.scan and floor(tonumber(O.scan_tick_cap) or 0) or 0
    if scap > 0 and scan_limit > scap then
      scan_limit = scap
    end
    if b.scan then
      scan_limit = options.scan_cap(scan_limit)
    end
    local u, done = H.scan_step(b, b.scanning, scan_limit)
    spent = spent + u
    if done then
      H.take_scan(b, b.scanning, p)
      b.scanning = nil
    end
    profile.stop("bs.scan", t)
  end
  if b.drop_q or b.prune then
    local tpr = profile.active and profile.accum_start("bs.prune") or nil
    if O.take_slice then
      H.prune_step(b, p)
    else
      while b.drop_q or b.prune do
        H.prune_step(b, p)
      end
    end
    if tpr then
      profile.accum_stop("bs.prune", tpr)
    end
  end
  local loaded = 0
  -- (Full-view: the far loads' numbers not yet sent, about, in storage (the spool is module-local): bs.fsn this
  -- round's, put in bs.fsp on its due tick, which drains a part's worth a tick from then; load_step and
  -- load_limit_now hold far loads while fs_parts parts' worth wait.)
  if H.fsr and b.fsp then
    b.fsp = b.fsp - options.part_numbers()
    if b.fsp <= 0 then
      b.fsp = nil
    end
  elseif not H.fsr then
    b.fsp, b.fsn = nil, nil
  end
  local function step_load(cap)
    local load_limit = H.load_limit_now(b)
    if cap then
      load_limit = math.min(load_limit, cap)
    end
    local tl = profile.start()
    local u = H.load_step(b, load_limit, p)
    profile.stop("bs.load", tl)
    budget.spend(u / UNITS_PER_BUDGET_UNIT, "bsload")
    loaded = loaded + u
  end
  local wprio = H.walk_prio()
  if wprio then
    H.refresh_thin(b, true)
  end
  -- (Thinned drift checks: b.wlp_dd the tick they last finished or thinning began; storage, from on_tick alone.)
  local drift_thin = false
  if wprio and b.thin then
    b.wlp_dd = b.wlp_dd or game.tick
    drift_thin = game.tick - b.wlp_dd < H.WLP_DRIFT_MAX
  else
    b.wlp_dd = nil
  end
  local load_first = O.load_budget and b.thin and (tonumber(b.thin_fr) or 0) < (wprio and math.max(H.VIEW_NEAR or 56, options.draw_radius()) or (H.VIEW_NEAR or 56))
  if load_first then
    -- Viewport belts are unloaded while walking: discover them before far-ring drift checks consume the tick budget.
    if wprio then
      -- (At most half of the budget left for first loads; the steady queue keeps at least half its limit.)
      local left_u = math.max(0, floor(budget.left() * UNITS_PER_BUDGET_UNIT))
      step_load(math.max(H.LOAD_MIN, floor(left_u * H.WLP_LOAD_SHARE)))
      left_u = math.max(0, floor(budget.left() * UNITS_PER_BUDGET_UNIT))
      limit = math.max(floor(limit * H.WLP_QUEUE_FLOOR), math.min(limit, left_u))
    else
      step_load()
    end
  end
  local drift_cap = drift_thin and math.max(1, floor(limit * H.WLP_DRIFT_SHARE)) or nil
  local drift_spent = 0
  local q = round.q
  -- (extra_spread: the reads for accuracy alone (runs round asked lanes, tails, reads round a settled
  -- belt) stop for the tick once they took their share of extra_units, the rest of the queue waiting a
  -- tick; without it the asked lanes' runs all landed on the round's first tick. Not on the due tick:
  -- what is left of the round is done then.)
  local xcap = math.huge
  if O.extra_spread and not due then
    -- (Twice an even share: at an even one the asked lanes' groups, a run each, took a tick apiece and held
    -- the watched belts' checks back to the due tick (live, round 1).)
    xcap = ceil(2 * M.extra_units * options.extra_scale() / math.max(1, period - 1))
  end
  local xtick = 0
  local fix = perf.on("splitter_fix")
  H.x_ok = true
  -- (Timed by segment: /f3d-profile's bs.* lines.)
  while round.i <= #q and spent < limit and qspent < qcap and qn < ccap and (fix or xtick < xcap) do
    local seg = q[round.i]
    local kind, list = seg[1], seg[2]
    if kind == 9 then
      -- far_tier: the far actors and watched belts from the cursor on, far_units an update at most, each
      -- once at most an update.
      local ft = b.ft
      local n = ft and ft.units == list and #list or 0
      local _, _, cap = options.effective_far_tier()
      local tk = profile.start()
      while n > 0 and (round.fdone or 0) < n and (round.fspent or 0) < cap and spent < limit and qspent < qcap and qn < ccap and (fix or xtick < xcap) do
        H.x_ok = not fix or xtick < xcap
        local k = ft.i
        if k > n then
          k = 1
        end
        ft.i = k + 1
        local u, x = do_step(b, ft.kinds[k], list[k], p, period, true)
        spent = spent + u
        qspent, qn = qspent + u + (x or 0), qn + 1
        round.fspent = (round.fspent or 0) + u
        round.fdone = (round.fdone or 0) + 1
        round.extra = (round.extra or 0) + (x or 0)
        xtick = xtick + (x or 0)
        M.counts.far_checks = (M.counts.far_checks or 0) + 1
      end
      profile.stop("bs.far", tk)
      if n == 0 or (round.fdone or 0) >= n or (round.fspent or 0) >= cap then
        round.i, round.j = round.i + 1, nil
      end
    elseif kind == 10 then
      -- fs_bands: band `list`'s share (seg[3]) from its cursor on, each once at most an update; from fs_tails_band
      -- without their extras (do_step's far, no reads for accuracy alone: H.x_ok).
      local fb = b.fsb
      local band = fb and fb.bands[list]
      local n = band and #band.units or 0
      local quota = math.min(seg[3], n)
      local far = list >= options.fs_tails_band()
      local done = round.j or 0
      local tk = profile.start()
      local ck, rk = FS_C_KEY[list] or ("fs_c" .. list), FS_R_KEY[list] or ("fs_r" .. list)
      local c = M.counts
      while done < quota and spent < limit and qspent < qcap and qn < ccap and (fix or xtick < xcap) do
        H.x_ok = not far and (not fix or xtick < xcap)
        local k = band.i
        if k > n then
          k = 1
        end
        band.i = k + 1
        local r0 = c.read
        local u, x = do_step(b, band.kinds[k], band.units[k], p, period, far)
        spent = spent + u
        qspent, qn = qspent + u + (x or 0), qn + 1
        round.extra = (round.extra or 0) + (x or 0)
        xtick = xtick + (x or 0)
        done = done + 1
        c[ck] = (c[ck] or 0) + 1
        c[rk] = (c[rk] or 0) + c.read - r0
      end
      profile.stop("bs.fs", tk)
      if done >= quota then
        round.i, round.j = round.i + 1, nil
      else
        round.j = done
      end
    else
      local last = seg[3] or #list
      local j = round.j or 1
      local tk = profile.start()
      -- (walk_load_prio: drift checks thinned, not stopped, while this client's square loads: drift_cap.)
      local thin4 = kind == 4 and drift_cap ~= nil
      while j <= last and spent < limit and qspent < qcap and qn < ccap and (fix or xtick < xcap) and not (thin4 and drift_spent >= drift_cap) do
        H.x_ok = not fix or xtick < xcap
        local u, x = do_step(b, kind, list[j], p, period)
        spent = spent + u
        qspent, qn = qspent + u + (x or 0), qn + 1
        if thin4 then
          drift_spent = drift_spent + u
        end
        round.extra = (round.extra or 0) + (x or 0)
        xtick = xtick + (x or 0)
        j = j + 1
      end
      profile.stop(H.STEP_NAMES[kind], tk)
      if j > last then
        round.i, round.j = round.i + 1, nil
        if kind == 4 and wprio and b.thin then
          b.wlp_dd = game.tick
        end
      else
        round.j = j
        if thin4 and drift_spent >= drift_cap then
          break  -- (the rest of the list next tick)
        end
      end
    end
  end
  H.x_ok = true
  if due then
    spent = spent + H.ahead.step(b, p, period)
    spent = spent + H.leave_view(b, p, period)
  end
  -- (sxp_fine: splitters whose packed rows hold a front are checked again every sxp_fine ticks between the round's
  -- checks, so a front that crossed is seen within them, not within the update; belt_sim_watch.lua sxp_fine_units.)
  local nf = floor(tonumber(O.sxp_fine) or 0)
  if nf > 0 and p and H.sxp_client() and b.sxp then
    local tsxf = profile.start()
    spent = spent + H.sxp_fine_pass(b, p, nf, step_watch)
    profile.stop("bs.watch.sxp_fine", tsxf)
  end
  -- (q_units, measuring only: the steady queue's units, by tick for tests and /c probes.)
  M.counts.q_units = (M.counts.q_units or 0) + qspent
  if O.pace then
    round.qs, round.qc = (round.qs or 0) + qspent, (round.qc or 0) + qn
  end
  if perf.on("budget_account") then
    local billed = perf.on("call_pace") and (spent + fast) or spent
    if billed > 0 then
      budget.spend(ceil(billed / UNITS_PER_BUDGET_UNIT), "bs")
    end
  end
  -- First loads beside it, under their share of the work budget (load_limit_now).
  if not load_first then
    step_load()
  end
  round.units = round.units + fast + spent + loaded + (round.extra or 0)
  round.extra = 0
  round.loaded = round.loaded + loaded
  -- (lane_next: the lanes of belts whose next belt left this tick, with their new next in this tick's reads.)
  if O.lane_next and next(b.nref) then
    local tn = profile.start()
    round.units = round.units + H.next_refresh(b, p)
    profile.stop("bs.next", tn)
  end
  -- (grp: the groups round this tick's reads with meta and drops formed again.)
  if b.grp then
    local tg = profile.start()
    H.group.step(b, p)
    profile.stop("bs.grp", tg)
  end
  if O.freeze_watch and b.frz and H.req_heat() then
    local frz = b.frz
    local list = frz.units
    local n = #list
    local done = round.frz or 0
    if n > 0 and done < 320 then
      local cap = due and (320 - done) or math.min(320 - done, ceil(320 / math.max(1, period)))
      local checked = 0
      while checked < cap and n > 0 do
        local idx = frz.i
        if idx > n then
          idx = 1
        end
        local u = list[idx]
        local rec = frz.has[u] and b.belts[u]
        if not rec then
          list[idx] = list[n]
          list[n] = nil
          n = n - 1
          frz.has[u] = nil
        else
          frz.i = idx + 1
          checked = checked + 1
          local belt = rec[1]
          if not belt.valid then
            H.drop_belt(b, u, p)
          else
            local off = (rec[5] and H.is_off(belt) or false) or H.is_frozen(belt)
            if off ~= (rec[6] or false) then
              M.counts.of = M.counts.of + 1
              H.wake_after(b, u, H.TAIL_DEPTH)
              if p then
                p.of[#p.of + 1] = S(u)
                p.of[#p.of + 1] = S(off and 1 or 0)
              end
              if H.cert and H.cert.on(b) then
                H.cert.on_circuit_toggle(b, u)
              end
              if H.splitq and H.splitq.wake_side then
                H.splitq.wake_side(b, u, nil, nil, "circuit")
              end
            end
            rec[6] = off
          end
        end
      end
      round.frz = done + checked
    end
  end
  if b.cert and b.cert.sched and not (O.opt_034_master ~= false and O.cert_sched_034 == true)
      and H.cert and H.cert.clear_sched then
    H.cert.clear_sched(b)
  end
  if not due then
    if O.edge_budget and b.edge_q then
      local r0 = M.counts.read
      round.units = round.units + H.edge_step(b, p, nil, true)
      M.counts.r_edges = (M.counts.r_edges or 0) + M.counts.read - r0
    end
    return
  end
  if b.hq then
    H.hand.flush(b, true)
  end
  -- (grp_sum / hrun_compress: the lane groups' summaries & compressed homogeneous runs.)
  if b.grp and (O.grp_sum or O.hrun_compress) then
    local tgs = profile.start()
    round.units = round.units + H.group_sum.step(b, p, period)
    profile.stop("bs.gsum", tgs)
  end
  -- (sched: ss / sv repeats / the beat for this update's parts.)
  if b.src or (O.sched_world and H.sched.on()) then
    H.sched.collect(b, p, period)
  end
  local tcert = profile.active and profile.accum_start("bs.cert") or nil
  round.units = round.units + H.cert.step(b, p, round, period)
  if tcert then
    profile.accum_stop("bs.cert", tcert)
  end
  -- (pace: this update's queue work, the next one's to spread; none kept with it off.)
  b.qlast, b.qclast = O.pace and round.qs or nil, O.pace and round.qc or nil
  -- (What the steady queue didn't get to waits for the next update: the watched belts are listed
  -- again then, the rest of the drift checks come round again.)
  finish_round(b, round, q, p, period)
  if b.fsn then
    b.fsp, b.fsn = (b.fsp or 0) + b.fsn, nil
  end
  b.round, pays[s] = nil, nil
  b.count = b.count + 1
end

-- `bre` {l = [lane key, ...]}: lanes the client has otherwise than their drift check says: read in
-- full (with their meta) in the next update.
function M.resend(cmd)
  local b = storage.f3d.bs
  -- (b.bre: a save from an older shape, made again at the next tick.)
  if not (b and b.bre and type(cmd.l) == "table") then
    return
  end
  H.bre_sync_mode(b)
  local coal = O.bre_coalesce
  local fr_opt = O.det_split and O.det_fullread_opt
  local cmd_lv = fr_opt and type(cmd.lv) == "table" and cmd.lv or nil
  local bre_seen, bre_kseen, bre_sseen
  -- (No more lanes a tick than can wait: each costs about 0.01 ms here, and those over the queue's length would only push
  -- others out of it. The client asks again for what it doesn't get.)
  if b.bre_t ~= game.tick then
    b.bre_t, b.bre_tn = game.tick, 0
  end
  for j, key in ipairs(cmd.l) do
    if j > H.BRE_MAX then
      break
    end
    b.bre_tn = b.bre_tn + 1
    if b.bre_tn > H.BRE_KEEP then
      M.counts.bre_over = (M.counts.bre_over or 0) + #cmd.l - j + 1
      break
    end
    if type(key) == "number" and key > 0 and key == floor(key) then
      M.counts.bre_asked = (M.counts.bre_asked or 0) + 1
      local req_lv = nil
      if fr_opt then
        local lv = cmd_lv and cmd_lv[j]
        if type(lv) == "number" and lv >= 1 and lv <= 5 and lv == floor(lv) then
          req_lv = lv
        else
          req_lv = 5
        end
      end
      -- (split_quiet / split_learn: a settled splitter side the client has otherwise wakes.)
      if O.split_quiet or O.split_learn then
        H.splitq.asked(b, key)
      end
      if H.group_sum and H.group_sum.hrun_mark_bre then
        H.group_sum.hrun_mark_bre(b, key)
      end
      bre_seen = bre_seen or {}
      local u_bre = floor((key - 1) / LANE_KEYS)
      if fr_opt then
        bre_kseen = bre_kseen or {}
        if not bre_kseen[key] then
          bre_kseen[key] = true
          if H.cert and H.cert.on(b) then
            H.cert.on_bre(b, u_bre, key)
          end
        end
        local side = ((key - 1) % LANE_KEYS) % 2
        local sk = u_bre * 2 + side
        bre_sseen = bre_sseen or {}
        if not bre_sseen[sk] then
          bre_sseen[sk] = true
          if H.pflow then
            H.pflow.on_bre(b, u_bre, side)
          end
        end
        if not bre_seen[u_bre] then
          bre_seen[u_bre] = true
          if H.anchor and H.anchor.on_bre then
            H.anchor.on_bre(b, u_bre)
          end
          if H.hand and H.hand.on_bre then
            H.hand.on_bre(b, u_bre)
          end
        end
      else
        if not bre_seen[u_bre] then
          bre_seen[u_bre] = true
          if H.cert and H.cert.on(b) then
            H.cert.on_bre(b, u_bre)
          end
          if H.anchor and H.anchor.on_bre then
            H.anchor.on_bre(b, u_bre)
          end
          if H.hand and H.hand.on_bre then
            H.hand.on_bre(b, u_bre)
          end
          if H.pflow then
            H.pflow.on_bre(b, u_bre)
          end
        end
      end
      if coal then
        local cur = b.bre[key]
        if cur == nil then
          local n = b.bre_n or 0
          local admit = n < H.BRE_KEEP
          if not admit and O.bre_bump then
            local ev = H.bre_pop_live(b, b.breq_lo, "lo") or H.bre_pop_live(b, b.breq_hi, "hi")
            if ev ~= nil then
              b.bre[ev] = nil
              b.bre_seq[ev] = nil
              if b.bre_lv then b.bre_lv[ev] = nil end
              b.bre_n = n - 1
              admit = true
            end
          end
          if admit then
            b.bre_seq_n = (b.bre_seq_n or 0) + 1
            local seq = b.bre_seq_n
            b.bre[key] = "lo"
            b.bre_seq[key] = seq
            H.bre_push_back(b.breq_lo, key, seq)
            b.bre_n = (b.bre_n or 0) + 1
          end
        elseif O.bre_bump and cur == "lo" then
          b.bre_seq_n = (b.bre_seq_n or 0) + 1
          local seq = b.bre_seq_n
          b.bre[key] = "hi"
          b.bre_seq[key] = seq
          H.bre_push_back(b.breq_hi, key, seq)
        end
      elseif O.bre_bump or not b.bre[key] then
        -- (Waiting lanes beyond BRE_KEEP are dropped: the client asks again when it still differs.)
        local queue = b.breq or {}
        b.breq = queue
        local head = b.breh or 1
        if O.bre_bump and b.bre[key] then
          -- (bre_bump) Asked again while it waits: the client still differs, so it is served next.
          for k = head + 1, #queue do
            if queue[k] == key then
              table.remove(queue, k)
              table.insert(queue, head, key)
              break
            end
          end
        elseif #queue - head + 1 < H.BRE_KEEP then
          b.bre[key] = true
          queue[#queue + 1] = key
        elseif O.bre_bump then
          -- (bre_bump) A full queue drops its oldest, not the newest: the newest is what the client has now.
          local old = queue[head]
          if old ~= nil then
            b.bre[old] = nil
            if b.bre_lv then b.bre_lv[old] = nil end
          end
          b.breh = head + 1
          b.bre[key] = true
          queue[#queue + 1] = key
        end
      end
      if fr_opt and req_lv and b.bre[key] then
        b.bre_lv = b.bre_lv or {}
        b.bre_lv[key] = math.max(b.bre_lv[key] or 0, req_lv)
      end
    end
  end
end

-- `gre` {l = [group id, ...]}: lane groups the client found otherwise than their summary says: read whole on one tick
-- at the next summaries' step (belt_sim_group_read.lua).
function M.group_read(cmd)
  H.group_read.ask(cmd)
end

-- (`/f3d-perf drop_read_now`, ui_actions.lua) Lanes an item was just put on by Zenith's Z: read in the next belt
-- update, ahead of every lane already waiting (put at the queue's head, or moved there when already asked), so the
-- client's simulation has the game's lane within an update of the drop, not after the lanes asked before it.
function M.resend_now(keys)
  local b = storage.f3d.bs
  if not (b and b.bre and type(keys) == "table") then
    return
  end
  local fr_opt = O.det_split and O.det_fullread_opt
  H.bre_sync_mode(b)
  if O.bre_coalesce then
    for j = math.min(#keys, H.BRE_MAX), 1, -1 do
      local key = keys[j]
      if type(key) == "number" and key > 0 and key == floor(key) then
        if b.bre[key] == nil then
          b.bre_n = (b.bre_n or 0) + 1
        end
        b.bre_seq_n = (b.bre_seq_n or 0) + 1
        local seq = b.bre_seq_n
        b.bre[key] = "hi"
        b.bre_seq[key] = seq
        H.bre_push_front(b.breq_hi, key, seq)
        if fr_opt then
          b.bre_lv = b.bre_lv or {}
          b.bre_lv[key] = 5
        end
      end
    end
    H.bre_compact(b, b.breq_hi, "hi")
    M.counts.bre_now = (M.counts.bre_now or 0) + 1
    return
  end
  if not b.breq and next(b.bre) then
    -- (A save from before the queue: resend makes it.)
    return M.resend({ l = keys })
  end
  local queue = b.breq or {}
  b.breq = queue
  local head = b.breh or 1
  for j = math.min(#keys, H.BRE_MAX), 1, -1 do
    local key = keys[j]
    if type(key) == "number" and key > 0 and key == floor(key) then
      if b.bre[key] then
        for k = head, #queue do
          if queue[k] == key then
            table.remove(queue, k)
            break
          end
        end
      end
      b.bre[key] = true
      table.insert(queue, head, key)
      if fr_opt then
        b.bre_lv = b.bre_lv or {}
        b.bre_lv[key] = 5
      end
    end
  end
  M.counts.bre_now = (M.counts.bre_now or 0) + 1
end

-- The square the last update covered {fx, fy, fr} (far lanes aren't read inside it), or nil.
function M.square()
  local b = storage.f3d.bs
  return b and b.sq
end

-- The square whose far lanes needn't be read. Legacy clients can skip a
-- partially loaded margin once walk_near is ready. Nil before the first update.
function M.covered()
  local b = storage.f3d.bs
  local sq = b and b.sq
  if not sq or b.thin or b.cut or O.area == "trace" or not b.scan then
    return sq
  end
  -- V2 has no exit snapshot. A moving scan can be tens of tiles ahead of
  -- what the client can draw, even after walk_near is loaded. Leave that
  -- band eligible for far icons until the published square reaches it.
  local client = storage.f3d.client
  if client and client.ef and O.walk_far_fix and not options.fs_on() then
    return sq
  end
  return { sq[1], sq[2], math.max(sq[3], math.min(b.scan.r, options.wanted_radius())) }
end

-- The watched belts in the order they are checked (tests).
function M.watch_list()
  options.read_options()
  local b = storage.f3d.bs
  return b and H.watch_order(b) or {}
end

-- Whether a belt outside that square is loaded all the same (area trace: one traced from the near
-- square), so the far lanes leave it out: its items are drawn moving.
function M.hidden(unit)
  if O.area ~= "trace" then
    return false
  end
  local b = storage.f3d.bs
  return b ~= nil and b.belts[unit] ~= nil
end

-- Read-only cache lookups for belt_items.lua (`far_find` / `far_read`) so far-icon snapshots reuse
-- already-scanned chunk belt lists (`b.bc`, in storage: deterministic) and cached LuaTransportLine
-- handles without duplicate `find_entities_filtered` or `get_transport_line` calls while walking.
function M.cached_chunk_belts(cx, cy)
  local b = storage.f3d and storage.f3d.bs
  if not (b and b.bc) or b.dirty then
    return nil
  end
  local list = b.bc[H.chunk_key(cx * 32, cy * 32)]
  if list and game.tick - list.tick < H.CHUNK_REFRESH then
    return list
  end
  return nil
end

function M.cached_lines(unit)
  local b = storage.f3d and storage.f3d.bs
  if b and b.belts and b.belts[unit] then
    return H.cached_lines(unit)
  end
  return nil
end

function M.cached_fns(lines, i)
  return H.fns(lines, i)
end

function M.warm_chunk_lanes(b, cx, cy)
  b = b or (storage.f3d and storage.f3d.bs)
  if not (O.warm_from_bs and b and b.bc and b.belts and b.lanes) or b.dirty then
    return nil
  end
  local list = b.bc[H.chunk_key(cx * 32, cy * 32)]
  if not list or game.tick - list.tick >= H.CHUNK_REFRESH then
    return nil
  end
  local out = {}
  local split_fix = perf.on("splitter_fix")
  for k = 1, #list do
    local e = list[k]
    local belt, unit = e[1], e[2]
    local rec = b.belts[unit]
    if rec and belt and belt.valid then
      local bt = rec[14]
      local i1, i2, fb1, fb2 = 1, 2, nil, nil
      if split_fix and (bt == "splitter" or bt == "lane-splitter") then
        local clines = H.cached_lines(unit)
        local nl = clines and #clines or belt.get_max_transport_line_index()
        if bt == "splitter" and nl >= 8 then
          i1, i2, fb1, fb2 = 5, 6, 7, 8
        elseif bt == "lane-splitter" and nl >= 4 then
          i1, i2 = 3, 4
        end
      end
      local function synth(idx, fb_idx)
        local lr = b.lanes[unit * LANE_KEYS + idx]
        if fb_idx and lr and (lr[1] or 0) == 0 then
          lr = b.lanes[unit * LANE_KEYS + fb_idx]
        end
        if not lr then
          return nil, nil, nil
        end
        local n = lr[1] or 0
        if n == 0 then
          return 0, 0, 1
        end
        local kind = lr[17]
        if type(kind) == "number" and kind > 0 then
          local all = lr[4] or n
          local icons = all < 4 and all or 4
          local pile = icons > 0 and ceil(all / icons) or 1
          if pile > 4 then
            pile = 4
          end
          return kind, icons, pile
        end
        return nil, nil, nil
      end
      local a, na, ha = synth(i1, fb1)
      local b_id, nb_cnt, hb = synth(i2, fb2)
      out[unit] = { a, na, ha, b_id, nb_cnt, hb }
    end
  end
  return out
end

-- The belts an inserter (or drill) uses, as the actors have them (targets_of): pickup belt's unit
-- number or false, drop belt's or false; nil when it isn't an actor (its belts aren't loaded, or
-- the client doesn't simulate belts). Read-only: inserters.lua says which belt a hand took from.
function M.actor_belts(unit)
  local b = storage.f3d.bs
  local a = b and b.actors and b.actors[unit]
  if not a then
    return nil
  end
  return a[2] or false, a[3] or false
end

-- A new world (handshake, surface change, resync): everything is sent again.
-- A client gone (`bye`, session.lua drop_client): its loaded belts and lanes freed, so the save doesn't carry them
-- (a 440-tile full-view client's 40,000 lanes were 12 MB of script.dat with nobody connected). A new handshake
-- starts them again anyway.
function M.drop()
  H.sched.drop_client(storage.f3d)
  if H.anchor then
    H.anchor.clear(storage.f3d.bs)
    H.anchor.reset()
  end
  if H.cert then
    H.cert.clear(storage.f3d.bs)
    H.cert.reset()
  end
  if O.opt_034_master ~= false and O.scan_retain_034 == true and H.drop_idx then
    H.drop_idx(storage.f3d)
  end
  storage.f3d.bs = nil
  pays[storage.f3d] = nil
  sim_read.reset()
  sim_watch.reset()
  if H.hand and H.hand.invalidate_force_bonuses then H.hand.invalidate_force_bonuses() end
  if H.sched and H.sched.invalidate_force_bonuses then H.sched.invalidate_force_bonuses() end
  clear_spool()
end

function M.reset()
  H.sched.drop_client(storage.f3d)
  if H.anchor then
    H.anchor.clear(storage.f3d.bs)
    H.anchor.reset()
  end
  if H.cert then
    H.cert.clear(storage.f3d.bs)
    H.cert.reset()
  end
  if O.opt_034_master ~= false and O.scan_retain_034 == true and H.drop_idx then
    H.drop_idx(storage.f3d)
  end
  storage.f3d.bs = nil
  pays[storage.f3d] = nil
  options.mark_dirty()
  sim_read.reset()
  sim_watch.reset()
  if H.hand and H.hand.invalidate_force_bonuses then H.hand.invalidate_force_bonuses() end
  if H.sched and H.sched.invalidate_force_bonuses then H.sched.invalidate_force_bonuses() end
  clear_spool()
end

function M.cert_wb()
  local b = storage.f3d and storage.f3d.bs
  return H.cert and H.cert.wb_summary(b) or nil
end

local function mutate_research_actors(b)
  if H.hand and H.hand.invalidate_force_bonuses then H.hand.invalidate_force_bonuses() end
  if H.sched and H.sched.invalidate_force_bonuses then H.sched.invalidate_force_bonuses() end
  if b.actors then
    local units = {}
    for u, a in pairs(b.actors) do
      if a and a[4] then
        units[#units + 1] = u
      end
    end
    table.sort(units)
    for i = 1, #units do
      local u = units[i]
      ACTQ.cancel(b, u)
      if H.sched and H.sched.invalidate_drill then
        H.sched.invalidate_drill(b, u)
      end
    end
    b.poll_alist = nil
  end
end

local function mutate_client(st, ent, reason, receivers, target, meta)
  local b = st and st.bs
  if not b then
    return
  end
  if reason == "drop_into" and ent and ent.valid and ent.unit_number and BELTISH[ent.type] and H.drop_woken then
    local dw = H.drop_woken[b]
    local tick = (meta and meta.tick) or (game and game.tick) or 0
    if dw and dw.tick == tick and dw.units[ent.unit_number] then
      return
    end
  end
  if O.det_split and (reason == "research" or not (ent and ent.valid)) then
    b.topo_gen = (b.topo_gen or 0) + 1
  end
  -- (Before the anchor's part, which has an inserter looked at on the next tick: cancelled after it, one anchored
  -- to a machine lost its next look, and stood until its machine woke.)
  if ent and ent.valid and ent.unit_number then
    ACTQ.cancel(b, ent.unit_number)
  end
  if H.anchor and H.anchor.on_world_mutated_client then
    H.anchor.on_world_mutated_client(b, ent, reason, receivers, target, meta)
  end
  if H.group_sum and H.group_sum.hrun_on_mutated then
    H.group_sum.hrun_on_mutated(b, ent, reason)
  end
  if reason == "research" then
    mutate_research_actors(b)
  end
  if ent and ent.valid then
    local u = ent.unit_number
    if u then
      if BELTISH[ent.type] then
        if O.det_split then
          H.bump_belt_topo(b, u, true)
        end
        if H.sched and H.sched.wake_belt then
          H.sched.wake_belt(b, u)
        end
      end
      if H.hand and H.hand.invalidate_actor then
        H.hand.invalidate_actor(b, u)
      end
      if ent.type == "mining-drill" and H.sched and H.sched.invalidate_drill then
        H.sched.invalidate_drill(b, u)
      end
      local a = b.actors and b.actors[u]
      if a and reason == "entity" and (ent.type == "inserter" or ent.type == "mining-drill") then
        local drill = ent.type ~= "inserter"
        local surface = ent.surface
        local pick, drop = false, false
        local pt, dt = nil, nil
        if not drill then
          pt = target_of(surface, ent, false)
          if pt and pt.valid and pt.unit_number and BELTISH[pt.type] then
            pick = pt.unit_number
          end
        end
        dt = target_of(surface, ent, true)
        if dt and dt.valid and dt.unit_number and BELTISH[dt.type] then
          drop = dt.unit_number
        end
        if pick ~= a[2] or drop ~= a[3] then
          if not pick and not drop then
            H.drop_actor(b, u, false)
          else
            local old_pick, old_drop = a[2], a[3]
            H.unindex_actor_belt(b, u, a)
            a[2], a[3] = pick, drop
            if not drill then
              local other = (pick and not drop) and dt or (drop and not pick) and pt or nil
              H.set_machine_end(a, other)
            end
            H.index_actor_belt(b, u, a)
            b.aver = (b.aver or 0) + 1
            if H.cert and H.cert.on(b) then
              H.cert.on_actor_change(b, old_pick, old_drop)
              H.cert.on_actor_change(b, pick, drop)
            end
            if drill then
              H.sched.arm(b, u, a)
            elseif O.mach_anchor then
              H.anchor.register(b, u, a)
            else
              H.sched.arm_mach(b, u, a)
            end
            if H.sync_poll_actor then
              H.sync_poll_actor(b, u)
            end
          end
        end
      end
      if b.anchors and b.anchors[u] and H.sync_poll_actor then
        local anc = b.anchors[u]
        for _, au in ipairs(anc.in_u or EMPTY_T) do H.sync_poll_actor(b, au) end
        for _, au in ipairs(anc.out_u or EMPTY_T) do H.sync_poll_actor(b, au) end
      end
    end
    if receivers then
      for i = 1, #receivers do
        local r = receivers[i]
        if r and r.valid then
          local ru = r.unit_number
          if ru then
            ACTQ.cancel(b, ru)
            if H.hand and H.hand.invalidate_actor then
              H.hand.invalidate_actor(b, ru)
            end
            if r.type == "mining-drill" and H.sched and H.sched.invalidate_drill then
              H.sched.invalidate_drill(b, ru)
            end
          end
        end
      end
    end
  end
end

H.get_beacon_recs = function(ent) return ent.get_beacon_effect_receivers() end
H.get_proxy_target = function(ent) return ent.proxy_target end

function M.on_world_mutated(ent, reason, meta)
  if H.clear_tick_dc then
    H.clear_tick_dc()
  end
  local receivers = nil
  local target = nil
  if ent and ent.valid then
    if ent.type == "beacon" and ent.get_beacon_effect_receivers then
      local ok, recs = pcall(H.get_beacon_recs, ent)
      if ok and recs then
        receivers = recs
      end
    elseif ent.type == "item-request-proxy" then
      local ok, pt = pcall(H.get_proxy_target, ent)
      if ok and pt and pt.valid then
        target = pt
      end
    end
  end
  if H.in_each_client and H.in_each_client() then
    local st = storage and storage.f3d
    if st then
      H.serve_client(st, mutate_client, st, ent, reason, receivers, target, meta)
    end
    return
  end
  local st0 = H.first_state and H.first_state() or storage.f3d
  if st0 then
    H.serve_client(st0, mutate_client, st0, ent, reason, receivers, target, meta)
  end
  local extras = storage.f3d_extra
  if extras then
    local keys = {}
    for k in pairs(extras) do
      keys[#keys + 1] = k
    end
    table.sort(keys)
    for i = 1, #keys do
      local st = extras[keys[i]]
      if st and st ~= st0 then
        H.serve_client(st, mutate_client, st, ent, reason, receivers, target, meta)
      end
    end
  end
end

do
  local function clean_scan_idx_old(st, u, old_si, ox, oy)
    local idx = st and st.scan_chunk_idx
    if not (idx and old_si and idx.si == old_si and idx.ent_chunk) then
      return
    end
    if u and idx.ent_chunk[u] then
      local prev = idx.ent_chunk[u]
      local chunk = idx.chunks and idx.chunks[prev.ck]
      if chunk and chunk[prev.cat] then
        chunk[prev.cat][u] = nil
        if prev.cat == "belts" then
          chunk.dirty = true
          chunk.bc_stale = true
          if idx.dirty_since_scan then
            idx.dirty_since_scan[prev.ck] = game and game.tick or 0
          end
        end
      end
      idx.ent_chunk[u] = nil
    end
    if ox and oy and idx.chunks then
      for cx = floor((ox - 2) / 32), floor((ox + 2) / 32) do
        for cy = floor((oy - 2) / 32), floor((oy + 2) / 32) do
          local ck = chunk_key(cx * 32, cy * 32)
          local chunk = idx.chunks[ck]
          if chunk then
            if u and chunk.belts then
              chunk.belts[u] = nil
            end
            chunk.dirty = true
            chunk.bc_stale = true
            if idx.dirty_since_scan then
              idx.dirty_since_scan[ck] = game and game.tick or 0
            end
          end
        end
      end
    end
  end

  local function drop_teleport_anchor(b, u)
    local anc = b.anchors and b.anchors[u]
    if not anc then
      return
    end
    local aus = {}
    for _, au in ipairs(anc.in_u or EMPTY_T) do
      aus[#aus + 1] = au
    end
    for _, au in ipairs(anc.out_u or EMPTY_T) do
      aus[#aus + 1] = au
    end
    for i = 1, #aus do
      local au = aus[i]
      local a = b.actors and b.actors[au]
      if a then
        a[13], a[14], a[15], a[19] = nil, nil, nil, nil
      end
      if H.anchor and H.anchor.drop_actor then
        H.anchor.drop_actor(b, au)
      end
      ACTQ.cancel(b, au)
      if H.hand and H.hand.invalidate_actor then
        H.hand.invalidate_actor(b, au)
      end
    end
    if H.anchor and H.anchor.prune_orphans then
      H.anchor.prune_orphans(b)
    end
  end

  local function teleport_client(st, ent, old_si, ox, oy, new_si)
    local u = ent and ent.valid and ent.unit_number or nil
    clean_scan_idx_old(st, u, old_si, ox, oy)
    local b = st and st.bs
    if not (b and (b.si == nil or b.si == old_si)) then
      return
    end
    if u and H.clear_tick_dc then
      H.clear_tick_dc(u)
    end
    if u and b.retry then
      b.retry[u] = nil
    end
    if u and b.fresh and #b.fresh > 0 then
      local kept = {}
      for i = 1, #b.fresh do
        if b.fresh[i][2] ~= u then
          kept[#kept + 1] = b.fresh[i]
        end
      end
      b.fresh = #kept > 0 and kept or nil
    end
    if u and b.reload and #b.reload > 0 then
      local kept = {}
      for i = 1, #b.reload do
        if b.reload[i] ~= u then
          kept[#kept + 1] = b.reload[i]
        end
      end
      b.reload = kept
    end
    if u and b.belts and b.belts[u] then
      local pay = H.payload_of(st, b)
      if pay then
        H.drop_belt(b, u, pay)
      else
        local tmp = { dl = {} }
        H.drop_belt(b, u, tmp)
        if #tmp.dl > 0 then
          b.tp_dl = b.tp_dl or {}
          for i = 1, #tmp.dl do
            b.tp_dl[#b.tp_dl + 1] = tmp.dl[i]
          end
        end
      end
      if H.on_belt_gone then
        H.on_belt_gone(b, u)
      end
    end
    if ox and oy and b.bc then
      for cx = floor((ox - 2) / 32), floor((ox + 2) / 32) do
        for cy = floor((oy - 2) / 32), floor((oy + 2) / 32) do
          b.bc[chunk_key(cx * 32, cy * 32)] = nil
        end
      end
    end
    if ox and oy and b.bt then
      for cx = floor((ox - H.REACH) / 32), floor((ox + H.REACH) / 32) do
        for cy = floor((oy - H.REACH) / 32), floor((oy + H.REACH) / 32) do
          b.bt[chunk_key(cx * 32, cy * 32)] = nil
        end
      end
    end
    if u and b.actors and b.actors[u] then
      H.drop_actor(b, u, true)
    end
    if u then
      drop_teleport_anchor(b, u)
      ACTQ.cancel(b, u)
      if H.hand and H.hand.invalidate_actor then
        H.hand.invalidate_actor(b, u)
      end
      if ent.type == "mining-drill" and H.sched and H.sched.invalidate_drill then
        H.sched.invalidate_drill(b, u)
      end
    end
    if ox and oy and old_si and old_si ~= new_si then
      b.dirty = b.dirty or {}
      b.dirty[#b.dirty + 1] = { old_si, ox, oy, u or 0, BELTISH[ent.type] or false }
    end
  end

  function M.on_entity_teleported(ent, old_si, ox, oy, new_si, nx, ny)
    if not (ent and ent.valid) then
      return
    end
    local moved = (old_si ~= new_si) or (ox ~= nil and oy ~= nil and nx ~= nil and ny ~= nil and (ox ~= nx or oy ~= ny))
    if not moved then
      return
    end
    if H.clear_tick_dc then
      H.clear_tick_dc()
    end
    if H.in_each_client and H.in_each_client() then
      local st = storage and storage.f3d
      if st then
        H.serve_client(st, teleport_client, st, ent, old_si, ox, oy, new_si)
      end
      return
    end
    local st0 = H.first_state and H.first_state() or storage.f3d
    if st0 then
      H.serve_client(st0, teleport_client, st0, ent, old_si, ox, oy, new_si)
    end
    local extras = storage.f3d_extra
    if extras then
      local keys = {}
      for k in pairs(extras) do
        keys[#keys + 1] = k
      end
      table.sort(keys)
      for i = 1, #keys do
        local st = extras[keys[i]]
        if st and st ~= st0 then
          H.serve_client(st, teleport_client, st, ent, old_si, ox, oy, new_si)
        end
      end
    end
  end
end

local function apply_research_effect(st, kind, rn)
  local b = st and st.bs
  if not b then
    return
  end
  if rn ~= nil and rn > 0 and b.effect_rn == rn then
    return
  end
  if rn ~= nil then
    b.effect_rn = rn
  end
  if O.det_split and (kind == "belt_stack" or kind == "all") then
    b.topo_gen = (b.topo_gen or 0) + 1
  end
  if H.anchor and H.anchor.on_change_wake then
    H.anchor.on_change_wake(b, nil, kind)
  elseif H.anchor and H.anchor.on_world_mutated_client then
    H.anchor.on_world_mutated_client(b, nil, "research")
  end
  if (kind == "belt_stack" or kind == "inserter_stack" or kind == "all")
      and H.hand and H.hand.invalidate_force_bonuses then
    H.hand.invalidate_force_bonuses()
  end
  if (kind == "mining_prod" or kind == "belt_stack" or kind == "all")
      and H.sched and H.sched.invalidate_force_bonuses then
    H.sched.invalidate_force_bonuses()
  end
  if (kind == "craft_speed" or kind == "all") and b.src and b.srcl and H.sched and H.sched.invalidate_mach then
    H.sched.invalidate_mach(b, kind)
  end
  if (kind == "mining_prod" or kind == "belt_stack" or kind == "all") and b.actors then
    local units = {}
    for u, a in pairs(b.actors) do
      if a and a[4] then
        units[#units + 1] = u
      end
    end
    table.sort(units)
    for i = 1, #units do
      local u = units[i]
      ACTQ.cancel(b, u)
      if H.sched and H.sched.invalidate_drill then
        H.sched.invalidate_drill(b, u)
      end
    end
    b.poll_alist = nil
  end
  if (kind == "inserter_stack" or kind == "all") and b.actors then
    local units = {}
    for u, a in pairs(b.actors) do
      if a and not a[4] then
        units[#units + 1] = u
      end
    end
    table.sort(units)
    for i = 1, #units do
      local u = units[i]
      ACTQ.cancel(b, u)
      if H.hand and H.hand.invalidate_actor then
        H.hand.invalidate_actor(b, u)
      end
    end
  end
  if H.sched and H.sched.sync_research then
    H.sched.sync_research(b, kind, rn)
  elseif rn ~= nil then
    b.src_rn = rn
  end
end

local function wake_labs_of(st)
  if st and st.bs and H.anchor and H.anchor.wake_labs then
    H.anchor.wake_labs(st.bs)
  end
end

-- (circuit_ev_034) Research finished/started/undone: wake every client's labs whatever the effect kind.
function M.on_research_labs()
  local st0 = H.first_state and H.first_state() or storage.f3d
  if st0 and st0.bs then
    H.serve_client(st0, wake_labs_of, st0)
  end
  local extras = storage and storage.f3d_extra
  if extras then
    local keys = {}
    for k in pairs(extras) do
      keys[#keys + 1] = k
    end
    table.sort(keys)
    for i = 1, #keys do
      local st = extras[keys[i]]
      if st and st ~= st0 and st.bs then
        H.serve_client(st, wake_labs_of, st)
      end
    end
  end
end

function M.on_research_effect(kind, ev_force, tech)
  if kind == nil or kind == "none" then
    return
  end
  if H.clear_tick_dc then
    H.clear_tick_dc()
  end
  local rn = storage and storage.f3d_research_n or 0
  local st0 = H.first_state and H.first_state() or storage.f3d
  if st0 and st0.bs then
    H.serve_client(st0, apply_research_effect, st0, kind, rn)
  end
  local extras = storage and storage.f3d_extra
  if extras then
    local keys = {}
    for k in pairs(extras) do
      keys[#keys + 1] = k
    end
    table.sort(keys)
    for i = 1, #keys do
      local st = extras[keys[i]]
      if st and st ~= st0 and st.bs then
        H.serve_client(st, apply_research_effect, st, kind, rn)
      end
    end
  end
  local sched_w = storage and storage.f3d_sched
  if sched_w and H.sched and H.sched.sync_world_research then
    local skeys = {}
    for si in pairs(sched_w) do
      skeys[#skeys + 1] = si
    end
    table.sort(skeys)
    for i = 1, #skeys do
      H.sched.sync_world_research(sched_w[skeys[i]], kind, rn)
    end
  end
end

H.set_raw = write.set_raw
H.first_state = function() return storage.f3d end
H.serve_client = function(st, fn, ...) return fn(...) end
H.in_each_client = nil
H.rate_period = function()
  return rate.period(options.rate_job(), settings.global["f3d-detail-interval"].value, nil, options.rate_cap())
end
function M.set_session(first_fn, serve_fn, in_each_fn)
  H.first_state = first_fn
  H.serve_client = serve_fn
  H.in_each_client = in_each_fn
end

function H.ensure_payload(s, b)
  local pay = H.payload_of(s, b)
  if pay then
    return pay
  end
  pay = pays[s]
  local now = game.tick
  if pay and pay.id == now then
    return pay
  end
  pay = H.new_payload(now)
  pays[s] = pay
  return pay
end

H.CHECK_UNITS = CHECK_UNITS
H.ITEM_UNITS = ITEM_UNITS
H.TARGET_UNITS = TARGET_UNITS
H.FIND_UNITS = FIND_UNITS
H.SCAN_UNITS = SCAN_UNITS
H.SKIP_UNITS = SKIP_UNITS
H.BELTISH = BELTISH
H.LOADERS = LOADERS
H.ACTOR_UNITS = ACTOR_UNITS
H.chunk_key = chunk_key
H.tile_key = tile_key
H.state = state
H.enlist = enlist
H.held_count = held_count
H.drill_progress = drill_progress
H.actor_value = actor_value
H.spot_belt = spot_belt
H.target_of = target_of
H.retry_at = retry_at
H.targets_of = targets_of
H.retry_targets = retry_targets
H.steady_units = steady_units

-- (grp) Lane groups: belt_sim_group.lua, kept in H (the tick's upvalues are near Lua 5.2's limit).
H.group = require("scripts.belt_sim_group")
H.group.init(H)
M.group = H.group  -- (tests)
-- (sched) The sources' schedule: belt_sim_sched.lua.
H.sched = require("scripts.belt_sim_sched")
H.sched.init(H, M, S)
M.sched = H.sched  -- (tests)
-- (grp_sum) The lane groups' summaries: belt_sim_group_sum.lua.
H.group_sum = require("scripts.belt_sim_group_sum")
H.group_sum.init(H, M, S)
M.group_sum = H.group_sum  -- (tests)
-- (grp_read) Whole groups read on one tick when the client asks (`gre`): belt_sim_group_read.lua.
H.group_read = require("scripts.belt_sim_group_read")
H.group_read.init(H, M, S)
M.group_read_mod = H.group_read  -- (tests)
-- (put_log) The put log: belt_sim_putlog.lua.
H.putlog = require("scripts.belt_sim_putlog")
H.putlog.init(H)
M.putlog = H.putlog
-- (hand_puts) Inserters by the hand: belt_sim_hand.lua.
H.hand = require("scripts.belt_sim_hand")
H.hand.init(H, M)
M.hand = H.hand  -- (tests)
-- (split_quiet) Splitters without reads: belt_sim_splitq.lua.
H.put_told = put_told
H.splitq = require("scripts.belt_sim_splitq")
H.splitq.init(H, M)
M.splitq = H.splitq  -- (tests)
-- (playback) Whole lanes read near the camera: belt_playback.lua.
H.play = require("scripts.belt_playback")
H.play.init(H, M)
M.play = H.play  -- (tests)
-- (edge_flow) The lanes leading out sampled every tick: belt_sim_edge.lua.
H.edge = require("scripts.belt_sim_edge")
H.ahead = require("scripts.belt_sim_ahead")
H.edge.init(H, M)
H.ahead.init(H, M)
M.edge = H.edge  -- (tests)
H.cert = require("scripts.belt_sim_cert")
H.cert.init(H, M, S)
M.cert = H.cert
H.anchor = require("scripts.belt_sim_anchor")
H.anchor.init(H, M)
M.anchor = H.anchor
H.grad = require("scripts.belt_sim_graduated")
H.grad.init(M, H)
M.grad = H.grad

sim_read.init(M, H)
sim_watch.init(M, H)
sim_scan.init(M, H)

do
  local raw_wake_unit = M.wake_unit
  H.drop_woken = setmetatable({}, { __mode = "k" })
  M.wake_unit = function(unit)
    if raw_wake_unit then
      raw_wake_unit(unit)
    end
    local b = storage and storage.f3d and storage.f3d.bs
    if b and unit then
      local t = (game and game.tick) or 0
      local dw = H.drop_woken[b]
      if not dw or dw.tick ~= t then
        dw = { tick = t, units = {} }
        H.drop_woken[b] = dw
      end
      dw.units[unit] = true
    end
  end
end

tracker.remove_listeners[#tracker.remove_listeners + 1] = function(entity)
  if not entity then
    return
  end
  local b = storage.f3d and storage.f3d.bs
  local u = entity.unit_number
  if not (b and u) then
    return
  end
  if entity.type == "inserter" or entity.type == "mining-drill" then
    if b.actors and b.actors[u] then
      H.drop_actor(b, u, true)
    end
  elseif b.anchors and b.anchors[u] and H.anchor and H.anchor.on_removed then
    H.anchor.on_removed(b, u)
  end
end

return M
