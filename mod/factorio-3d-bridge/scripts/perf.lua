-- Run-time switches for the bridge's performance work after 0.2.0 (`/f3d-perf`, docs/RUNNING.md): each
-- change can be turned off, the old behaviour back, to compare them or to get round one that misbehaves.
-- The belt simulation's own switches are `/f3d-bs` (belt_sim.lua). One set for every client, in
-- storage.f3d_perf, changed only by the command (an event every peer runs), so every peer reads the same.
--
-- chunk_text: chunk snapshots (`chunk`, `ents`, `dec`) written as JSON text in the snapshot's slices,
-- under the work budget, instead of helpers.table_to_json in the outbox's flush (1.4-2 ms a tick while
-- chunks stream on the owner's base, 40-65 ms ticks in photo mode). The same messages on the wire.
-- far_lanes: a belt-simulating client's far lane icons (`bfar`) are read only where its square doesn't
-- cover them: none once the square reaches the far distance.
-- wire_strips: the look for wires changed without an event reads the focus square in WIRE_STRIPS strips,
-- one every 30 ticks (each wire within 4 s), instead of all of it every 30 ticks.
-- lightning_planets: lightning is looked for every 12 ticks only on planets whose prototype has lightning
-- (the data stage lists them); elsewhere every 300 (a script's execute_lightning).
-- states_near: machine states within STATE_NEAR tiles every 30 ticks, the rest of the focus square a
-- quarter a round (each every 120 ticks).
-- requeue_slices: the chunk queue put in a new order (the view turned, the middle moved) over a few ticks
-- under the work budget instead of in the packet handler at once.
--
-- The round after the hotfix (bridge.md changes 9-15):
-- records_by_prototype: a chunk record reads its prototype's type and id once a name, and natural
-- entities (trees, rocks, ore, cliffs, fish) only their deconstruction mark (no quality, upgrade, wires).
-- alerts_quiet: the alerts pass (alerts.lua) looks in chunks it found none of the force's machines in only
-- every tenth pass or once something is built there, and steps once a tick for every client.
-- one_search: cargo pods, spiders, rolling stock and enemy units from the movers' search (movers.found)
-- instead of a search each of the same square; worms searched every 300 ticks.
-- dec_distance: a client that says how far it draws decoratives (hello `dd`) gets a chunk's `dec` only
-- within that distance (and a margin) of its square's middle; the rest when the middle brings them inside.
-- belts_last (the owner: belt logic is the last thing culled for performance): the far belt lanes' rounds (`lanes`
-- in rate.lua) slow only at rate level 3, as the belt simulation's updates; off: from level 1 (2, 4, 8 times apart
-- at levels 1-3), as before.
-- chart_same: a minimap chart the client still holds as it is (the stamp it names in `map` h) is answered with
-- `same` and the live parts, not the picture again; pictures kept until the chunk changed, not 30 s.
--
-- The ninth play-test list's delays (not performance, but switched the same way):
-- status_near: turrets out of ammo, machines out of fuel and drills with nothing to mine round the focus from
-- the once-a-second power read and the reads after building or moving items (alerts.lua, J22, J27, J28),
-- not only the alerts' pass (10-40 s late on a big base).
-- mined_now: what the character mines is said at once (`mnd`: the items it got, whether the entity is gone)
-- and its inventory sent, outside the reliable outbox (puppet.lua, J20).
-- put_lanes: a belt the character put items on or took them off (Z, Ctrl+click) has its lanes read in the
-- next belt update, as a client's `bre` asks (ui_actions.lua, J21), not at its next drift check.
-- drop_put: an item Zenith's Z puts on a belt is told at once (`ie` kind 6 with no inserter: its lane, place and
-- id) and wakes the belt's drift checks (quiet_pc); Factorio's own Z onto a belt (hybrid) wakes it and reads its
-- lanes. Off: the lanes' read alone (put_lanes), as before.
-- drop_read_now: the lanes of a belt Zenith's Z put an item on go to the front of the asked-lanes queue, read in
-- the next belt update whatever waits before them (belt_sim.lua resend_now); off: at its back, as before.
-- belt_pickup (issue #18, not performance either): F (`pickup`) takes the items on belts within the character's
-- item pickup distance too, as Factorio's "Pick up items" does, and says at once what it took (`pku`, puppet.lua);
-- off: the items on the ground only, as before.
--
-- The tenth list:
-- alt_machines: while the client has Alt-mode on, the machines with module slots and the labs round the focus are
-- read in the chests' rounds for the modules and science packs Alt-mode draws over them (alt_mode.lua, K1, K2);
-- off: the chests alone.
-- mined_tell (K22): what a player-less character mines is told to what listens (tracker.removing: the belt
-- simulation drops a belt's lanes the next tick and reads the belts round it), as Factorio's on_player_mined_entity
-- tells them when a player mines; off: nothing told, as before (a mined belt's lanes stayed until its next check
-- found it gone, seconds for a belt nothing watched, its neighbours never read again for it).
--
-- The eleventh list:
-- research_chain (L12): `research` of a technology whose prerequisites aren't all researched queues the missing
-- ones first, in order, as Factorio's technology screen does (research.lua); add_research alone refuses it. Off:
-- add_research alone, as before.
-- (L13, not performance either)
-- zenith_join: the player who joins with this Zenith's own Factorio (the name its hello says, `pn`) takes over the
-- character the bridge plays for it on a world that has no player of its own (one Zenith made), and hands it back
-- as a save's player does when they leave (puppet.lua claim); off: they come in as a new player beside it, as before.
-- no_crash_site: on a server where the bridge plays its own character before anyone was created, freeplay is told not
-- to make its crash site (takeover.lua no_crash_site), which it would drop at the spawn, in the base, for the first
-- player to join from Factorio; off: freeplay's intro as before.
-- fluid_icons (L10): a crafting machine with a fluid recipe has its connections and the fluid each takes or gives
-- in its record (`fc`) and in `aiu` (alt_mode.lua), for the arrows and fluid icons Factorio draws on it hovered
-- and in Alt-mode; off: neither, the client draws the prototype's arrows without icons, as before.
-- pipe_alerts (L11): pipelines over Factorio's extent limit (status pipeline_overextended) are an alert (`al`
-- `pipeline`), one entity a fluid segment: the alerts' pass reads pipes, pipes to ground and storage tanks too
-- (a quarter of a machine's cost each), and a pipe built or removed near the focus has its pipeline read the next
-- tick (alerts.lua); off: no such alert, the pass as before.
--
-- The twelfth list:
-- under_clear (M2): an underground belt or pipe-to-ground the character builds that completes a pair mines the plain
-- belts or pipes between its ends into the character (their items too), as Factorio's player build does
-- (building.lua clear_between), and an underground fast-replacing a belt or pipe hands it and its items to the
-- character instead of deleting the items; off: both left as before (the belts between stay, the items on a
-- replaced end deleted).
-- alt_ammo_fuel (K1's leftover): with alt_machines, the ammo turrets and locomotives round the focus are read in
-- the same rounds for the ammo and fuel Alt-mode draws over them (alt_mode.lua); off: machines and labs alone.
--
-- The belts lead:
-- pickup_stop (not performance either): a client's `pickup_stop`, sent as F is let go, ends the pickup at once
-- (puppet.lua); off: the stop ignored, the pickup running on its HOLD_TICKS after the last `pickup`, as before (it
-- picked up items for up to half a second after F was let go).
--
-- The thirteenth list's follow-ups (found against real 2.1.24, not performance):
-- fast_take (N2): an empty hand's Ctrl+click (`fast`) never takes an entity's fuel: what it takes is
-- checked against the entity's own fuel inventory and falls back by its type (ui_actions.lua); off: the
-- output inventory, else the first of chest, car trunk... by index, as before (a locomotive's, boiler's,
-- burner inserter's and burner drill's fuel taken: 2.1's fuel and chest are both inventory 1).
-- vehicle_ammo (N3): while the character drives or rides an armed vehicle, shooting counts the vehicle's
-- selected gun's ammo (combat.lua): `me` `sh` and "Out of ammo" follow it; off: the character's, as before.
--
-- Found after the thirteenth list:
-- mined_neighbours: what a player-less character mines (Factorio raises nothing then) has the pipes and belts beside
-- it read again the tick after and sent (`upd`), as M.removed has them for a player's mining: a pipe left at the end
-- of a run becomes its ending piece, a belt beside a mined one straightens; off: as before (their records kept the
-- connection to what was mined, the run's last pipe drawn as a straight, open at its end in FUE5's kit).
--
-- Stability lead (not performance either):
-- enemy_sight: the enemy units within their vision of a character with no player (a headless server's) that have no
-- distraction are given one, attack it, with their whole nest, held and chasing, as the engine does for a real
-- player's (enemy_sight.lua): a nest's idle biters ignored such a character until it shot (2.1.24); off: nothing
-- done, as before.
-- enemy_sight_vehicle: the same for that character driving or riding a car, tank or spidertron, the vehicle the
-- target (a real player's in one is attacked so); off: nothing done in a vehicle, as before.
-- gate_state: the gates within 64 tiles of the focus send their real state (`st`: 0 closed, 1 opening, 2 opened,
-- 3 closing; read every 3 ticks, changes only, movers.lua), so the client's doors open when Factorio opens them;
-- off: nothing sent, the client guesses from the character and vehicles near (states already sent stay until
-- their chunk is dropped).
--
-- robot_sim: worker robots (`logistic-robot`, `construction-robot`) stream leg/order updates (`rb`) and
-- fly smoothly on the client/GPU between Factorio's 20-tick sleep steps instead of polling positions in `mv`.
--
-- prio_queue: reliable player interaction replies (`inv`, `slots`, `qb`, `craftable`, `guns`, `bp_ok`, `hist`,
-- plus `add`/`upd`/`del` for chunks without a pending snapshot in the bulk outbox) flush ahead of bulk
-- chunk/state streaming (`outbox_prio` vs `outbox`) with sequence numbers `r` assigned at flush time, and `me`
-- sends on the tick movement/driving changes instead of waiting for STATE_INTERVAL; off: single FIFO `outbox`
-- and fixed cadence, as before.
-- flush_end: run `transport.flush_priority` at the end of `serve()` (keeping bulk `transport.flush` at
-- index 1) with near-world steps ordered ahead of background jobs (`map`, `lod`, `trains`, etc.);
-- off: original `STEPS` with `transport.flush` at index 1 only.
-- near_first: prioritize near-bubble queues (chunks within `NEAR_CHUNK_RING`, inserters within
-- `NEAR_INSERTER_RADIUS`, robots within `NEAR_ROBOT_RADIUS`) ahead of outer background work; off: flat order.
-- near_rate: keep near-bubble update rates (`st`, `ih`, near `mv`, near chunk budget floor) responsive when
-- `rate` or Hold 60 UPS budget backs off outer work; off: uniform rate and budget across all distances.
-- prio_cap: `transport.flush_priority` (flush_end) counts the bytes `transport.flush` already sent this tick, so
-- the tick's total stays within the priority budget; off: each starts its own budget (two in one tick, as before).
-- nack_ring: keep a 256-slot module-local reliable retransmit ring per client port so `nack` resends lost `r`
-- messages via `send_raw` without touching `rseq` or `storage`; off: `nack` falls back to `world.resend(c)`.
--
-- Main-bus UPS round (each off: old behaviour):
-- mover_move_scan: raise movers.lua's walking full-area rescan threshold to 16 tiles with a 20-tick cooldown
-- (jumps >= SCAN_JUMP still scan at once); off: SCAN_MOVE = 4 tiles bypasses backoff while running.
-- st_working_slice: rotate/expire `s.working` refresh in slices per region (`unit % slice == phase`) instead
-- of wiping `s.working = {}` in one tick every 300 ticks; off: full wipe every 300 ticks.
-- splitter_throttle: reuse `storage.f3d.bs.lanes` when a belt-sim-tracked splitter is empty or visibly
-- changed, and cap/rotate remaining `splitter_moving()` (`get_detailed_contents()`, weight 7) checks to at
-- most 16 per pass; off: check every splitter every pass.
-- inserter_look_budget: budget and slice `inserters.lua`'s `look_over()` fresh chunk searches and
-- `found()`/`describe()` work across ticks, nearest chunks first (using read-only `budget.left()`); off: full
-- `look_over()` synchronously in one tick.
-- fluids_budget: slice `fluids_power.lua`'s `collect_fluids`, `collect_heat`, and `collect_power` across
-- stages and horizontal strips under `budget` instead of running all full-square searches in one tick.
-- alt_cadence: stagger `alt_mode.lua`'s container vs. machine `find_entities_filtered` searches across
-- separate ticks (plus strip-slice huge `r > 64` squares) and extend round interval while walking; off:
-- double-scan `focus_area` on one tick at fixed `CONTENTS_ROUND`.
--
-- Bridge UPS round, whole-base jobs (each off: old behaviour):
-- map_trains_slice: the map's trains (`mtr`) read in a job under the work budget, a train at a time from a list
-- the ask took (the packet handler only starts it), sent when the pass ends; the alerts' train scan (out of fuel,
-- no path) a slice of trains a tick. Off: every carriage read in the packet handler, every train in one tick.
-- alerts_topk: `al`'s nearest PER_KIND of a kind picked in one pass (no sort of the whole list), kept until the
-- list, the focus or the near square changes (a shown one gone makes it again); the alerts' pass stops inside a
-- chunk at its allowance and goes on there next tick. Off: every list sorted each time, each chunk read whole.
-- events_enqueue: game events about a watched entity (built, marked, cancelled, flipped, rotated, recoloured) tell
-- the listeners and queue the entity; its record and the reads round it go from on_tick, nearest first, under the
-- work budget (tracker.lua). Off: all of it in the event, as before.
-- robot_opt: cache force robot modifiers (60t), throttle static roboport scans (120t / 16-tile move) and cache
-- logistic_cell handles, scale scan/charge cadences with rate, use inv.is_empty() + module-local pcall helpers +
-- reused scratch/swap tables to cut LuaObject/closure GC churn, and cap robot checks/round-robin under budget/rate.
-- Off: original robot_sim cadences and per-tick reads/allocations, as before.
-- gc_lean: reuse cached entity/inventory/transport-line handles when valid, avoid redundant find_entities_filtered
-- rescans when focus/area hasn't shifted, guard inventory contents reads with is_empty(), respect budget.left()
-- on alerts sweeps, scale gate/animated-entity scan cadences with rate, and reuse scratch buffers to cut Lua 5.2
-- LuaObject/closure GC churn outside belt_sim and robots. Off: original per-cycle scans and reads, as before.
-- alt_fluid_range: send Alt-mode pipe/fluid markers up to the full focus radius instead of clamping to detail radius.
-- turret_ammo_check: only report turret shots on ammo drop when the turret had a target or fired recently
-- (artillery and vehicle guns, which name no target firing by themselves: while one of their force's
-- projectiles flies near them).
-- paste_reach_limit: enforce character reach on copy/paste entity settings (off by default = unlimited reach).
-- budget_account: charge storage-backed loops (belt_sim steady, belt_items far_tick, movers) into
-- budget.spend(), and cap module-local loops (robots, inserters, alerts) read-only against budget.left() / rate.
-- spread_bursts: split planets.lua life across 3 ticks, slice send_territories() via read-only budget.left(),
-- cap belt_sim_scan forget_touched(), and scale movers.send_gates() cadence by rate.
-- near_rate_yield: at rate >= 3 (or budget <= 100), yield NEAR_CHUNK_FLOOR and due_near/period_near/near-mv overrides
-- so dense megabase inner bubbles can throttle down under severe UPS loss (keeping rate 0-2 crisp).
-- bs_budget_yield: under UPS pressure (rate >= 1), auto-engage belt_sim far_tier to prioritize near working belts
-- while throttling outer belts; at rate >= 3 let bound_units() follow budget.limit() and cap runaway steady units.
-- robot_sched: persistent O(1) near/outer ready queues + bucket cursor in robots.lua, cached roboport coords and
-- 32-tile spatial grid, sliced charging polls (>48 roboports) + rate-scaled stationary roboport rescans, and
-- distance-tiered outer robot cadences (>48t and >96t) at rate >= 1. Off: legacy per-tick rebuild & cadences.
-- splitter_fix: keeps viewport splitters in near_w (far_ring floor 64, b.cut floor 48) with scaled hint_units under
-- b.cut, keeps steady watches/drift running when xtick >= xcap (suppressing only extra reads), keeps read_runs on
-- bre across far_edge, disables two_call on held splitter inputs and checks front IDs near exit without quiet_first
-- skipping held inputs, syncs splitter filter/priority changes via lm instead of polling disabled_by_control_behavior,
-- and samples splitter output lines in bfar. Off: legacy splitter/belt_sim thresholds and checks.
-- paste_any_type: Shift+click pastes between different types go to LuaEntity.copy_settings and the engine
-- decides (Factorio's special pastes: assembler -> inserter, constant combinator, requester chest...). Off: only
-- the same type, assembler -> logistic chest and chest <-> chest, as before.
-- st_low_power: a machine or lamp whose status is low_power (a brownout: Factorio keeps it running, slowed) counts
-- as working in `st` (1), so a short dip no longer stops every animation, lamp and working sound at once. Off: only
-- the exact status working is 1, as before.
-- undo_wires_tiles: wires made and removed (wiring.lua) and tiles placed and removed (tiles.lua) are undo
-- entries (history.lua), as in Factorio 2.0 (QOL U1). Off: not remembered, as before.
-- stock_replace (B7, 2.1.7): a locomotive or wagon built over one of its fast-replace group (another quality, or
-- another of the group) replaces it where it stands, its train and contents kept and the old one handed to the
-- character (building.lua). Off: rolling stock goes onto the nearest rail as before.
-- net_icons (QOL E: Factorio's "Show missing logistic network icon"): the alerts' pass reads logistic and infinity
-- chests too, and lists those (and rocket silos) whose status is out_of_logistic_network as `no_network`, for
-- the client's icon over them (alerts.lua). Off: none read or listed, as before.
-- pip_movers (Q28): the movers in a client's second small view (focus `pa`: the locomotive window's camera on a
-- train away from the character) are sent with the focus's (movers.lua with_pip_movers). Off: only the focus
-- square's, as before (the client's camera there then shows no train).
-- ghost_info (QOL E4): the hover panel's answer (`hinfo`) for a ghost, or a building with an item request proxy,
-- has its pending deliveries and pickups (the module requests) and what construction robots are bringing it
-- now (modules.lua). Off: neither in the answer, as before.

local launch = require("scripts.launch_session")

local M = {}

local F = {}
M.F = F
local f_dirty = true
local f_last_tbl = nil
local f_last_has_keys = false
local f_last_order_n = 0

function M.sync()
  local raw = storage and storage.f3d_perf
  local n_order = #M.ORDER
  local has_keys = raw ~= nil and next(raw) ~= nil
  if not f_dirty and f_last_order_n == n_order then
    if (raw == nil and f_last_tbl == nil and not f_last_has_keys)
        or (raw == f_last_tbl and not has_keys and not f_last_has_keys) then
      return
    end
  end
  for i = 1, n_order do
    local k = M.ORDER[i]
    local v = raw and raw[k]
    if v == nil then
      v = M.OPTIONS[k]
    end
    F[k] = v
  end
  f_dirty = false
  f_last_tbl = raw
  f_last_has_keys = has_keys
  f_last_order_n = n_order
end

M.OPTIONS = { chunk_text = true, far_lanes = true, wire_strips = true, lightning_planets = true, states_near = true,
  requeue_slices = true, records_by_prototype = true, alerts_quiet = true, one_search = true, dec_distance = true,
  chart_same = true, status_near = true, mined_now = true, put_lanes = true, belts_last = true, belt_pickup = true,
  alt_machines = true, mined_tell = true, research_chain = true, zenith_join = true,
  no_crash_site = true, fluid_icons = true, pipe_alerts = true, under_clear = true, alt_ammo_fuel = true,
  pickup_stop = true, fast_take = true, vehicle_ammo = true, mined_neighbours = true, enemy_sight = true,
  drop_put = true, robot_sim = true, robot_opt = true, gc_lean = true, prio_queue = true, flush_end = true, near_first = true,
  near_rate = true, nack_ring = true, mover_move_scan = true, st_working_slice = true, splitter_throttle = true,
  inserter_look_budget = true, fluids_budget = true, alt_cadence = true, prio_cap = true,
  map_trains_slice = true, alerts_topk = true, events_enqueue = true, gc_pace = true, enemy_sight_vehicle = true,
  gate_state = true, alt_fluid_range = true, turret_ammo_check = true, paste_reach_limit = false,
  budget_account = true, spread_bursts = true, near_rate_yield = true, bs_budget_yield = true, robot_sched = true,
  splitter_fix = true, paste_any_type = true, st_low_power = true,
  stock_replace = true,
  undo_wires_tiles = true, net_icons = true, ghost_info = true,
  refresh_dedupe = true, send_once = true, drop_read_now = true, pip_movers = true,
  fast_take_fuel = true, stream_no_lock = true }
M.ORDER = { "chunk_text", "far_lanes", "wire_strips", "lightning_planets", "states_near", "requeue_slices",
  "records_by_prototype", "alerts_quiet", "one_search", "dec_distance", "chart_same", "status_near", "mined_now",
  "put_lanes", "belts_last", "belt_pickup", "alt_machines", "mined_tell", "research_chain", "zenith_join",
  "no_crash_site", "fluid_icons", "pipe_alerts", "under_clear", "alt_ammo_fuel", "pickup_stop", "fast_take",
  "vehicle_ammo", "mined_neighbours", "enemy_sight", "drop_put", "drop_read_now", "robot_sim", "robot_opt", "gc_lean", "prio_queue",
  "flush_end", "near_first", "near_rate", "nack_ring", "mover_move_scan", "st_working_slice", "splitter_throttle",
  "inserter_look_budget", "fluids_budget", "alt_cadence", "prio_cap", "map_trains_slice",
  "alerts_topk", "events_enqueue", "gc_pace", "enemy_sight_vehicle", "gate_state",
  "alt_fluid_range", "turret_ammo_check", "paste_reach_limit",
  "budget_account", "spread_bursts", "near_rate_yield", "bs_budget_yield", "robot_sched", "splitter_fix", "paste_any_type",
  "st_low_power",
  "stock_replace", "undo_wires_tiles", "net_icons", "ghost_info",
  "refresh_dedupe", "send_once", "pip_movers", "fast_take_fuel", "stream_no_lock" }

-- clip_history (QOL-GAPS B3): Ctrl+C / Ctrl+X keep the last 20 copies, and `clip_cycle` (Shift+mouse wheel while
-- pasting) steps through them; Alt+B leaves the clipboard alone, and a copy of nothing keeps the last copy. Off: one
-- clipboard, as before.
M.OPTIONS.clip_history = true
M.ORDER[#M.ORDER + 1] = "clip_history"
-- alt_now (Q list, Alt-mode chest icons): with Alt-mode on, a chest or machine whose contents a known action changed
-- (a take or put through its window, Ctrl+click, Z, Factorio's own window in hybrid play, a build such as a fast
-- replace, a removal) is read on the next tick and its `ac` / `am` row sent then (alt_mode.lua M.touch). Off: only
-- the rounds read them (up to a second or more later), as before.
M.OPTIONS.alt_now = true
M.ORDER[#M.ORDER + 1] = "alt_now"
-- engine_flip (QOL-GAPS B6): H / V flip with 2.1.7's LuaEntity.flip, Factorio's own (an east-facing entity's H turns
-- it west; undergrounds swap ends). Off: the mirroring toggled (V also turns it half way), as before.
M.OPTIONS.engine_flip = true
M.ORDER[#M.ORDER + 1] = "engine_flip"
-- bfar_rounds (far-static): far belt icons (`bfar`) read in rounds every 180 ticks for every client and a chunk
-- sent whenever its counts or piles changed, as before. Off (the default): for a client that says `bfar` st 1,
-- a chunk is read once, then only after a belt in it is built, removed, rotated or upgraded, a `bfr`, or the
-- safety refresh (bfar_safety).
M.OPTIONS.bfar_rounds = false
M.ORDER[#M.ORDER + 1] = "bfar_rounds"
-- pedia_turret (Q3x turret tooltips): a turret's Factoriopedia page (pedia.lua) carries its attack as `tur`
-- (shots a second, minimum range, ammo categories, an electric/fluid turret's own damage, fluids, manual range),
-- for the turret lines of the client's item, recipe and hover tooltips. Off: no `tur`, as before.
M.OPTIONS.pedia_turret = true
M.ORDER[#M.ORDER + 1] = "pedia_turret"
-- pedia_dmg_follow (Q3x): an ammo's (or turret's) damage also counts the damage of the projectile, beam or stream
-- its delivery names (rockets, cannon and artillery shells, the laser beam, the flamethrower stream), one hit's
-- damage (a beam's repeated hits not counted). Off: only damage in the ammo's own action tables, as before.
M.OPTIONS.pedia_dmg_follow = true
M.ORDER[#M.ORDER + 1] = "pedia_dmg_follow"
-- upgrade_to_icons (Q3x): an upgrade planner with no icons of its own goes in `slots` `ic` with what it
-- upgrades to (its mappers' targets, up to four), which Factorio draws over the planner. Off: none, as before.
M.OPTIONS.upgrade_to_icons = true
M.ORDER[#M.ORDER + 1] = "upgrade_to_icons"
-- gc_short (the laptop UPS round; with gc_pace): a collector cycle starts once the heap is 1.25 times what is live, not
-- twice: each cycle's two unpaceable steps (Lua 5.2's atomic step and the finalizers run at its end, 55-87 ms each at
-- -62,-26) grow with the game objects it finds dead, so shorter cycles make more, smaller spikes (gc_pace.lua). Off:
-- twice, as before.
M.OPTIONS.gc_short = true
M.ORDER[#M.ORDER + 1] = "gc_short"
-- trace_late (the laptop UPS round; measuring only): `/f3d-profile trace`'s own lines made inside a timed module
-- (f3dsend, f3ddg, f3dunits) logged at the tick's end, after the times, so a module's time is its own work, not
-- the trace's writing (a full trace's `transport` ticks over 2 ms 111 -> 34). Off: logged where they are made, as
-- before. (`transport`'s 10-145 ms spikes are not this: they are one `helpers.send_udp` call of a small datagram
-- taking that long about every 5 s of wall time, `tr.udp` in a trace; there without RCON polls, the client's
-- subscription refreshes or minimap, so inside the engine or the OS, not the bridge's Lua or payload.)
M.OPTIONS.trace_late = true
M.ORDER[#M.ORDER + 1] = "trace_late"
-- Fourteenth play-test list (Q1-Q23):
-- train_any_distance (Q1): locomotive windows open and stay open at any distance (fuel transfers still need reach).
-- Off: reach or remote+radar coverage required, as before.
M.OPTIONS.train_any_distance = true
M.ORDER[#M.ORDER + 1] = "train_any_distance"
-- forced_ghost (Q5): Shift+click forced ghost build (`bm=1`) marks colliding trees/rocks/plants (and cliffs when
-- cliff_deconstruction_enabled) for deconstruction. Off: old build_ghost without forced clearing.
M.OPTIONS.forced_ghost = true
M.ORDER[#M.ORDER + 1] = "forced_ghost"
-- cliff_destroy (Q6): send `del` and neighbour `upd` immediately when cliffs are exploded by robots or capsules.
-- Off: discovered only by count_check / chunk refresh.
M.OPTIONS.cliff_destroy = true
M.ORDER[#M.ORDER + 1] = "cliff_destroy"
-- undo_planners_rich (Q8-Q10): undo handles post-robot upgrades/decons, ghosts, tiles, cancel-reversals, and
-- manual fast-replace upgrades/downgrades. Off: old history.marks without rich reversal or fast-replace undo.
M.OPTIONS.undo_planners_rich = true
M.ORDER[#M.ORDER + 1] = "undo_planners_rich"
-- loco_forward_drive (Q19): manual train driving accelerates in the facing direction of the occupied locomotive
-- (inverting riding_state acceleration when in a back_mover). Off: raw accel to riding_state.
M.OPTIONS.loco_forward_drive = true
M.ORDER[#M.ORDER + 1] = "loco_forward_drive"
-- train_hover_all (Q23): hovering any train carriage shows cargo across all wagons, fuel across all locomotives,
-- and fluids across all fluid wagons. Off: hovered carriage only.
M.OPTIONS.train_hover_all = true
M.ORDER[#M.ORDER + 1] = "train_hover_all"


-- refresh_dedupe (the streaming round): the belts and pipes beside what was built or removed are read and sent once
-- at the end of tracker's on_tick step, with their final shape, not once per neighbour that changed, and none that
-- is still queued as `add`; the removals' refresh lists drain under the events' share of the work budget (at least
-- 16 a tick). A 300-belt blueprint landing sent 296 `upd` beside 300 `add`; 300 belts deconstructed in one tick
-- made 150 searches on the next. Off: as before.
-- send_once (with refresh_dedupe): an entity whose record went out during this on_tick step is not sent again as a
-- neighbour's refresh in the same step (nothing changes the world inside the step, so the record is current): a
-- row of belts placed at once goes as one `add` each, not `add` then `upd`; nor as the refresh of a queued neighbour
-- whose `add` the drain sent at a later tick than it was queued at (it was in the world when read; evq.sa, 120 ticks).
-- Off: the refresh as well, as before.

-- Numeric settings (`/f3d-perf <name> <number>|default`), kept in storage.f3d_perf_num: name -> { default, min, max }.
-- shots_radius: how far from the focus shots.lua sends projectiles, streams (flamethrowers), beams, explosions and
-- ground fires (pj, gf), for wide shots from high above a base. 48 (default) keeps min(focus radius, 48) as before;
-- a set value is used as it is (8-256), independent of the focus radius, and the flying/ground caps grow with it.
M.NUMBERS = { shots_radius = { 48, 8, 256 } }
-- bfar_safety (far-static): seconds between a far chunk's safety re-reads for a client drawing far belt icons as
-- static snapshots (belt_items.lua far_static); 0 never (only builds, removals, rotations, upgrades and `bfr`).
M.NUMBERS.bfar_safety = { 300, 0, 3600 }

-- The value of numeric setting `name` (its default when unset).
function M.number(name)
  local spec = M.NUMBERS[name]
  local set = storage.f3d_perf_num
  local v = set and set[name]
  if v == nil then
    return spec[1], false
  end
  return v, true
end

-- Whether switch `name` is on.
function M.on(name)
  local set = storage.f3d_perf
  local v = set and set[name]
  if v == nil then
    v = M.OPTIONS[name]
  end
  return v
end

local in_launch = false  -- (a `launch` pair is being set: launch_session.lua keeps its record)

-- `/f3d-perf [name on|off|default]`: sets a switch and says them all. Returns the lines to print.
-- `/f3d-perf launch <name> on|off|default`: for this session only; `launch reset` puts back what launch pairs
-- changed (launch_session.lua: Zenith sends the reset at each join, then its launcher's pairs). Switches only.
function M.command(param)
  local lrest = launch.match(param)
  if lrest then
    if lrest == "reset" then
      local n = launch.reset("f3d_perf", "f3d_perf_launch")
      f_dirty = true
      M.sync()
      return { "[Zenith] /f3d-perf launch reset: " .. n .. " put back" }
    end
    local lname = lrest:match("^([%w_]+)[%s=]+%S+")
    if lname == nil or M.OPTIONS[lname] == nil then
      return { "[Zenith] /f3d-perf launch: no switch " .. tostring(lname or lrest) }
    end
    in_launch = true
    local ok, out = pcall(launch.apply, "f3d_perf", "f3d_perf_launch", lname, function()
      return M.command(lrest)
    end)
    in_launch = false
    if not ok then
      error(out)
    end
    return out
  end
  local name, value = tostring(param or ""):match("^%s*([%w_]+)[%s=]+(%S+)")  -- (`name value` or `name=value`)
  local out = {}
  if name then
    local num = M.NUMBERS[name]
    if num then
      if value == "default" then
        if storage.f3d_perf_num then
          storage.f3d_perf_num[name] = nil
        end
      elseif tonumber(value) then
        storage.f3d_perf_num = storage.f3d_perf_num or {}
        storage.f3d_perf_num[name] = math.max(num[2], math.min(num[3], math.floor(tonumber(value))))
      else
        out[#out + 1] = "[Zenith] /f3d-perf " .. name .. ": a number " .. num[2] .. "-" .. num[3] .. " or default"
      end
    elseif M.OPTIONS[name] == nil then
      out[#out + 1] = "[Zenith] /f3d-perf: no switch " .. name
    elseif value == "on" or value == "1" or value == "true" or value == "off" or value == "0" or value == "false"
        or value == "default" then
      storage.f3d_perf = storage.f3d_perf or {}
      if value == "default" then
        storage.f3d_perf[name] = nil
      else
        storage.f3d_perf[name] = value == "on" or value == "1" or value == "true"
      end
      if not in_launch then
        launch.forget("f3d_perf_launch", name)
      end
      f_dirty = true
      M.sync()
    else
      out[#out + 1] = "[Zenith] /f3d-perf " .. name .. ": on, off or default"
    end
  end
  local parts = {}
  for _, k in ipairs(M.ORDER) do
    parts[#parts + 1] = k .. " " .. (M.on(k) and "on" or "off") .. ((storage.f3d_perf or {})[k] == nil and "" or " (set)")
  end
  for name in pairs(M.NUMBERS) do
    local v, set = M.number(name)
    parts[#parts + 1] = name .. " " .. v .. (set and " (set)" or "")
  end
  out[#out + 1] = "[Zenith] performance switches: " .. table.concat(parts, ", ")
  return out
end

-- event_gate: event-gated zero-poll / idle backoff for trains, inventory, logistics, and ground_items
-- (events + headless dirty hooks wake them instead of unconditional fixed-cadence scans). Off: original polling.
M.OPTIONS.event_gate = true
M.ORDER[#M.ORDER + 1] = "event_gate"

-- ins_per_client (multiplayer): inserters.lua keeps each client's hands, schedule, events and square by the client
-- (docs/multiplayer/mp-share-area.md, phase 1). Off: one set, made again whenever another client is served, as
-- before (with two or more clients the square's search started again every tick and no client got a hand).
M.OPTIONS.ins_per_client = true
M.ORDER[#M.ORDER + 1] = "ins_per_client"

-- dg_stride (multiplayer): with two or more clients each client's datagram leaves every second tick, the clients
-- alternating (transport.lua end_tick; a datagram costs ~1.6 ms a client a tick whatever its size); a batch with a
-- priority-lane message or over 16 KB goes at once. Off: one a client every tick, as before. One client: unchanged.
M.OPTIONS.dg_stride = true
M.ORDER[#M.ORDER + 1] = "dg_stride"

-- relay_mux (multiplayer): clients that come through server/relay.py and have told the bridge its mux port (`mux`) get
-- their datagrams of a tick in one send_udp for all of them, as frames [client port u16][length u32][bytes]
-- (transport.lua; docs/PROTOCOL.md), each every tick (not held by dg_stride). Off: each client's own datagram on its own
-- port, as before. No `mux` ever said: unchanged.
M.OPTIONS.relay_mux = true
M.ORDER[#M.ORDER + 1] = "relay_mux"

-- The shared budget and rates (multiplayer, mp.lua; docs/multiplayer/plan-4-players.md). One client: none of it.
-- mp_rate_floor: with 2 clients each is served at level 1 at least, with 3 at 2, with 4 or more at 3 (capped by
-- mp_rate_max) (rate.lua).
-- mp_phase: each client's rate jobs and `me` run on (tick + its slot), its datagrams leave on odd (tick + slot).
-- mp_budget_split (off by default): one work budget (mp_budget_total units a tick) for all, shared to who runs out.
-- Measured on the laptop at 4 walking players: new chunks' p99 2.4-3.5 s -> 17-20 s and hover replies' p99 ~300 ->
-- 650-800 ms, for no clear UPS gain (docs/multiplayer/mp-fixes-results.md); on to try it.
-- mp_idle: a client with no input for mp_idle_ticks is served at level 3 until its next input.
-- Off: each client's own level, phase and 300-unit budget, as before.
for _, k in ipairs({ "mp_rate_floor", "mp_phase", "mp_budget_split", "mp_idle" }) do
  M.OPTIONS[k] = k ~= "mp_budget_split"
  M.ORDER[#M.ORDER + 1] = k
end
M.NUMBERS.mp_rate_max = { 3, 0, 3 }
M.NUMBERS.mp_budget_total = { 300, 50, 20000 }
M.NUMBERS.mp_idle_ticks = { 1800, 60, 36000 }
-- mp_item_max: with 2+ clients each player's belt item distance (moving items, `bfar` n) and far lane icons (`bfar` r)
-- are capped at this many tiles (0: as the client asks). The floor reaches level 3 at 4+ clients (mp_rate_max 3).
M.NUMBERS.mp_item_max = { 32, 0, 1024 }

-- gov (gov.lua, docs/multiplayer/bridge-governor.md): the bridge holds 60 UPS for every client by one pressure (0-13)
-- from the clients' UPS reports, served as a rate level, then an entity radius, then belt item caps. gov_max: the last
-- step allowed; gov_keep: the step it falls back to when the steps past it gained nothing. Off: pressure 0.
M.OPTIONS.gov = true
M.ORDER[#M.ORDER + 1] = "gov"
-- gov_solo (off): the bridge governor also with ONE client. Off, a lone client's own Hold 60 UPS governs as before
-- (the laptop's single-player runs: the bridge's governor no better there); with two or more clients `gov` governs.
M.OPTIONS.gov_solo = false
M.ORDER[#M.ORDER + 1] = "gov_solo"
M.NUMBERS.gov_max = { 16, 0, 16 }
M.NUMBERS.gov_keep = { 3, 0, 9 }

-- turret_color: colour turrets (ammo, electric, fluid, artillery) after the placing player/character
-- or force (world_chunk.lua, building.lua, logistics.lua); off leaves every turret in its default paint.
M.OPTIONS.turret_color = true
M.ORDER[#M.ORDER + 1] = "turret_color"

-- Bridge UPS round (docs/RUNNING.md; each on by default, off restores previous behaviour):
-- lod_one_search (lod.lua): sample Distant Horizon macro chunks (res >= 8) with one chunk-wide
-- find_entities_filtered binned into N×N cells in Lua instead of nested N×N cell searches.
M.OPTIONS.lod_one_search = true
M.ORDER[#M.ORDER + 1] = "lod_one_search"
-- rc_spatial (robots.lua): index tracked robots by 32x32 chunk so send_rc scans only chunks within
-- detail radius instead of walking all st.tracked.
M.OPTIONS.rc_spatial = true
M.ORDER[#M.ORDER + 1] = "rc_spatial"
-- single_pass_states (movers.lua): collect remaining splitter candidates during state_region's single
-- pass over found_lists instead of running prepare_splitters as a second full pass.
M.OPTIONS.single_pass_states = true
M.ORDER[#M.ORDER + 1] = "single_pass_states"
-- count_backoff (world.lua): back off count_check on quiet chunks (4 -> 8 -> 16 -> 32 ticks when
-- unchanged, resetting deterministically in storage on chunk edit).
M.OPTIONS.count_backoff = true
M.ORDER[#M.ORDER + 1] = "count_backoff"
-- batch_pack_tight (transport.lua): cap steady-state bulk outbox flushing inside BATCH_BYTES (60000)
-- with headroom for immediate state and tighten binary dg / separator packing into one datagram.
M.OPTIONS.batch_pack_tight = true
M.ORDER[#M.ORDER + 1] = "batch_pack_tight"

-- map_chart_cap (map.lua): cap completed chunk charts per tick (2 idle, 1 while walking or rate >= 1)
-- and tighten MAP_SHARE from 0.6 to 0.3 while moving so map bursts never stack onto walking ticks.
M.OPTIONS.map_chart_cap = true
M.ORDER[#M.ORDER + 1] = "map_chart_cap"

-- budget_periodic_cap (budget.lua): cap periodic job M.admit() against eff(b) when b.used > 0
-- instead of eff(b) * 1.25 so periodic bursts do not pile 25% over budget onto busy streaming ticks.
M.OPTIONS.budget_periodic_cap = true
M.ORDER[#M.ORDER + 1] = "budget_periodic_cap"

-- call_pace (Compatibility, default on): deeper call slowdown across rate, budget, belt_sim, movers,
-- inserters, robots, world, and solo dg_stride when Hold 60 UPS raises rate/shrinks budget (zero change at rate 0).
-- Off restores prior cadences, caps, and budget floor.
M.OPTIONS.call_pace = true
M.ORDER[#M.ORDER + 1] = "call_pace"

-- 0.3.3 bridge optimizations (default on from 0.3.3, prof_034 is the off-by-default diagnostic; off for a session
-- with the "Zenith (belt v1)" launch file; opt_034_master=off forces all off):
M.OPTIONS.opt_034_master = true
M.ORDER[#M.ORDER + 1] = "opt_034_master"
for _, k in ipairs({ "prof_034", "obs_cache_034", "lod_opt_034", "map_inval_034", "circuit_ev_034" }) do
  M.OPTIONS[k] = k ~= "prof_034"
  M.ORDER[#M.ORDER + 1] = k
end

-- Master runtime gate for the 0.3.3 /f3d-perf bridge optimizations.
function M.exp(name)
  return F.opt_034_master == true and F[name] == true
end

return M
