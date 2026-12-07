# Plan: 4 players at 60 UPS (combined from three R&D plans on `mp/fixes`)

Three read-only planning agents (Claude Fable) read the code on `mp/fixes` after the first three steps (inserter
state per client, belt spool per client, `dg_stride`) and the laptop's real-Factorio runs
([mp-fixes-results.md](mp-fixes-results.md)). Nothing in this plan is built yet. Their estimates are from one
laptop run each and are not measured.

Where we are: 4 players in one spot cost 23.5 ms a tick (27.6 UPS), 96 tiles apart 27.7 ms, measured before
`dg_stride`. The game itself takes ~8 ms of the 16.7 ms tick, so 60 UPS needs the bridge at about **10 ms at 4 players**.

## What the three plans found

| Area | Cost at 4 players now | What the plan says it saves | Plan |
|---|---|---|---|
| Sending (`transport`, one datagram a client a tick at ~1.55 ms) | 6.2-6.4 ms | `dg_stride` ~3 ms (built, being measured); relay mux: all relay players in one datagram, ~6.2 -> 1.9 ms | fixed cost |
| Update rates and budget (one budget a tick split across clients, rates falling as clients join, idle clients slower) | (spread through `bridge`) | 23.5 -> ~15-17 ms with 4 active, ~12-14 with 3 of 4 idle | rates |
| Small per-client steps (~35 steps, `crafting`, `alerts`, `pollution`, ...) | ~4.4 ms together | 0.6-0.8 ms from three shared reads (recipes by force, pollution chunks, alert scans) | fixed cost |
| Garbage (`gc`) | 1.8-2.7 ms | 0.3-0.6 ms (the 200 KB a client is mostly the game's returned tables) | fixed cost |
| Per-area reads shared once a tick (belts, robots, movers, chunk snapshots) | belt_items 2.5, world 2.6, robots 2.3, movers 1.9 | 2-3.5 ms in one spot, 1-1.5 apart; ceiling ~4.5 ms | sharing |

The earlier view (from the `--spread 0` runs) that per-area sharing is the biggest lever does **not** hold now:
fixing the inserter bug took out most of what was repeated per client. Sending, rates and the small fixed steps are
bigger than what sharing can still save.

## Order (each step its own switch, own fake-API tests and own laptop A/B with `bridge_load.py --rcon`)

1. **Measure what is built**: `dg_stride` off/on at spread 0 and 96 (running). Then fix two things the plans found
   in it: it counts the first client as connected even after it left (one remaining extra client gets strided), and
   its slot is module-local by first-seen order; move the slot to storage (`s.mp_slot`, below) and send on the odd
   tick so `mv`, `bs`, `ih`, `rb` leave the tick they are read.
2. **Measuring only**: KB per module in `/f3d-profile`, sub-timers for `crafting`, robots, world and movers, and
   try `gc_pace`'s step size from `/c`. Tells where the remaining ms are before cutting.
3. **Rates and budget** ([rates plan](#rates-and-budget)): `mp.lua` (client count, slot, floor, share in storage,
   once a tick), rate floor 1 at 2 clients and 2 at 3+, rate phases offset by slot, one 300-unit budget split
   with 50 a client minimum, then idle clients (30 s) at level 3, then quiet `me` for clients that say `mq`.
4. **Three shared small reads**: recipes by force (`recipes_share`), pollution chunks (`pol_share`), alert scans
   once a tick (`alerts_scan_once`).
5. **Relay mux**: the relay names one socket, the bridge sends every relay player's bytes in one datagram (split at
   60 KB); relay players then skip `dg_stride`. Needs `bridge_load.py --relay` to measure.
6. **Per-area sharing**: `share.lua` with dry counters first (hit rates on real Factorio), then robots and movers
   memos, belts, chunk snapshots pulled from another client's finished read. Only as far as the counters justify.

Estimated total after 1-5 with four active players: about 11-13 ms; with sharing about 9-11 ms. That is the plans'
arithmetic, not a measurement; each step's laptop run decides whether the next is worth it.

## Rates and budget

- `storage.f3d_mp.n` (live clients), `s.mp_slot` (0-7, kept for the client's life), `s.mp_floor`, `s.mp_share`,
  written once a tick by `mp.tick()` before `each_client` (storage, from on_tick: deterministic).
- `rate.level()` = max(the client's own level, the floor); a hold wins. Level 3 is kept for idle clients and the
  client's own UPS governor, because level 3 also slows a player's own near belts and robots (`near_rate_yield`).
- Budget: 300 units a tick in all, a client that ran out in the last 60 ticks gets the share of those that didn't,
  50 a client at least (400 at 8).
- Idle: 2+ clients, no input and no change in the character for 30 s -> level 3, back on the tick of the next input.
- Quiet `me` (hello `mq`; additive protocol fields in all five places, no bump): on change, else every 30 ticks.
- What a player sees at 4 players: own character, replies, near movers/hands/belts as today; outer movers every 8
  ticks instead of 2 (eased in over 2 s); far machine states every 4 s instead of 2; chunks fill in up to 4x slower
  when all four load at once.

## Sharing (phase 2 of mp-share-area.md)

- A memo per serve pass (`share.begin/finish` round `each_client`), cleared by events and the bridge's own line
  edits; empty outside the pass, bypassed with one client. Budget charges stay "as if read", so storage is the same
  with it on or off.
- Belts are the weakest case: each client's lane reads are spread over its own 6-tick round from its own scan
  origin, so overlapping views mostly read a lane on different ticks. Robots and movers should hit often.
- Chunk snapshots by pull: a client looks for another client's finished, unchanged read of the same chunk (kept in
  storage, last 8, 180 ticks) and sends it with its own revision.
- Phase 3 (state shared across ticks) only if the dry counters show it pays: ceiling ~19 ms on these numbers.

## For the owner to decide

1. "4 players playable": 60 UPS with all four active, or with the rate floor (outer movers 8 ticks, far machines
   4 s) and idle players slowed? The second is reachable much sooner.
2. The rate floor at 3-4 players: level 2 (recommended) or 3 (hands at 12 ticks too)?
3. An idle player (30 s without input) at level 3: yes?
4. Relay mux helps only players coming through `server/relay.py` (another PC); worth it before sharing?

The three plans' file-by-file detail (file:line anchors, tests per step) was given to the laptop session; each
coding step re-reads the code it touches before building, as main keeps moving.
