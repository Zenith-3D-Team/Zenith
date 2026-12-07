# Bridge governor: the bridge holds 60 UPS for every client

The owner's direction: the sessions balance their requests together to hold 60 UPS, in the bridge, instead of each
Zenith client limiting itself. Today each client's Hold 60 UPS (`client/scripts/world/ups_governor.gd`) watches the
game's UPS and steps its own requests down; with several clients four governors step separately, and a client with
the setting off (or an older client, or a simulated one) takes no part.

A mod cannot read a clock (it would differ between peers), so the bridge cannot time its own tick. The clients can:
each already measures the game's UPS from the ticks that arrive. So:

1. **Clients report** the UPS they measure, once a second (`ups`, below).
2. **The bridge keeps one pressure** for all clients (`storage.f3d_gov.p`, 0 = none), raised while the lowest report
   stays under 57 UPS and lowered once the reports hold 59, from on_tick and packets only (the same on every peer).
3. **The pressure drives what every client is served**, far and repeated work first, the player's own surroundings
   and belts last: rate level, then the entity radius, then the belt item distance and moving-item cap.
4. Later steps (after measuring this one): the steady jobs (belt simulation first) charged to one work-unit budget
   for all clients, a job that doesn't fit a tick dropped for the next tick's fresh read, never queued.

The client's own governor stays: it keeps the work budget (`budget`, its fast rule needs sub-second readings) and its
client-only steps (minimap, view distance, frame cap), which it takes only once the bridge says it is at its last
step. `--bridge-governor=off` (client) and `/f3d-perf gov off` (bridge) give today's behaviour back.

## Contract (additive, no protocol bump; fixed here so the tasks can be built apart)

**Client -> bridge, once a second while the world is ready:**

```json
{"t": "ups", "u": 583, "ul": 591, "ld": 0, "h": 1}
```

- `u`: the game's UPS over the last 3 s, times 10, whole (0 = no reading yet); `ul`: over the last 10 s, times 10.
- `ld`: 1 while the client's first belt load / join burst lasts (its readings are not judged), else 0.
- `h`: 1 when the player's "Hold the game at 60 UPS" is on, 0 when off (a reading the bridge shows but never acts on).
- An older bridge ignores the message (`session.lua` drops unknown types). An older client sends none: no pressure.

**Bridge -> client, in `wb` (once a second), only while the bridge governs this client** (it had an `h` 1 report from
it in the last 300 ticks and `/f3d-perf gov` is on):

```json
"gv": [p, p_max, level, entity_cap, item_cap, updates_cap]
```

- `p` the pressure now, `p_max` the last step; `level` the rate level this client is served at; the three caps in
  tiles / items, 0 = not capped.

**`/f3d-status` line** (the bench reads it), always when `gov` is on and any report was seen:

```
[Zenith] governor: pressure 3 of 9 (level 3, entity 0, items 0, updates 0); lowest 41.2 UPS of 4 reports; held 2 raised 5 lowered 1
```

## The bridge side (`scripts/gov.lua`)

State, all in storage: `storage.f3d_gov = { p, since, low_for, high_for, hold_up, last_up, raised, lowered, base_u,
no_gain_until }`; each client's last report in its own state, `s.gov_rep = { u, ul, ld, h, tick }`, written by the
packet handler `gov.report(msg)` (clamped, whole numbers).

`gov.tick()` once a tick before the clients are served (beside `mp.tick`), judging every 30 ticks:

- The readings that count: live clients' reports with `h` 1, `ld` 0, `u` > 0, no older than 180 ticks, and not in
  the client's first 600 ticks after its welcome. `low` = the lowest `u`, `long` = the lowest `ul`. None: the
  timers reset and nothing changes (a pressure held with no reports for 1800 ticks goes back to 0).
- **Up**: `low` < 57.0 for 120 ticks and 240 ticks since the last step (90 when `low` < 45.0): `p + 1` (to `p_max`).
- **Down**: `long` >= 59.0 for `hold_up` ticks (1800 at first) and as long since the last step: `p - 1`. A step up
  within 3600 ticks of a step down doubles `hold_up` (to 14400): no see-sawing.
- **No gain**: at `p_max` for 1500 ticks with `low` not 2.0 UPS over what it was when `p` left 0: the slowness is
  the game's own. Back to step `gov_keep` (default 3: the rate levels only) a step every 240 ticks, and no step up
  for 18000 ticks.
- A pause or save (no report newer than 60 ticks from anyone who was reporting) is not slowness: timers reset.

The ladder (`gov.STEPS`, far first, belts last; each step keeps the ones before):

| p | Step | What changes |
|---|---|---|
| 1 | rate 1 | outer movers, far lanes less often |
| 2 | rate 2 | far machine states, wires, enemies, alerts less often |
| 3 | rate 3 | hands, robots, turrets, fluids, trains less often (the near bubble yields too) |
| 4 | entity 128 | movers and machine states within 128 tiles |
| 5 | updates 3000 | at most 3000 moving belt items a client |
| 6 | entity 96 | |
| 7 | items 64, updates 1500 | belt item distance 64 tiles |
| 8 | entity 64, items 48 | |
| 9 | items 32 | |

How each is applied (no new reads, existing accessors):

- **rate**: `rate.level_of(s)` = max(own level, `s.mp_floor`, the governor's level) unless held from the console.
  A level going up eases in as `mp.tick` does (`s.rate_from`, `s.rate_at`).
- **entity**: in `gov.tick`, for every client, `s.focus.r = min(s.focus.r, cap)` (the client's `focus` message says
  its own radius again four times a second, so nothing else needs remembering).
- **items**: `mp.item_r(r)` = min(r, `mp_item_max` with 2+ clients, the governor's cap).
- **updates**: a new `mp.item_cap(n)` used where `belt_items.lua` reads `s.bi_cap` (min with the cap; -1 = unlimited
  counts as over it).

Switches (`perf.lua`): `gov` (on), numbers `gov_max` (9; 0-9, the last step allowed) and `gov_keep` (3).
With `gov` off or no `h` 1 reports: pressure 0, nothing changes.

Determinism: everything `gov.tick` reads is storage and `game.tick`; reports arrive as packets, which every peer
replays. Module-local state: none.

## Tasks (Sonnet coding agents on the laptop; one writer per file set)

| Task | Branch | Writes | When |
|---|---|---|---|
| gov-core | `mp/gov-core` | `scripts/gov.lua` (new), `mp.lua`, `rate.lua`, `perf.lua`, `control.lua` (one call), new slice `30_gov_pressure.py`; `gov.report` and `mp.item_cap` made but not yet called from `session.lua` / `belt_*.lua` | now |
| gov-bench | `mp/gov-bench` | `tools/bench/bridge_load.py`, `tools/bench/README.md`, its test | now |
| gov-wire | `mp/gov-wire` | `session.lua` (handler, status), `budget.lua` (`wb.gv`), the two `s.bi_cap` reads (`belt_items.lua`, `belt_sim_options.lua`), the protocol's five places for `ups` and `wb.gv`, `mock_server.py`, packet-path tests | after the desktop's far-static / fullsim push is merged here |
| gov-client | `mp/gov-client` | `ups_governor.gd`, `bridge.gd`, `main.gd` (report, stand-down, `--bridge-governor=off`), ui_test section | after the same push |

The manager (laptop main session) merges the branches into `mp/fixes`, runs the heavy suites once, and measures on
real Factorio (`bridge_load.py --report-ups`, 1/2/4 players, spread 0 and 96, `gov` off against on). No agent
starts Factorio or pushes.

## Open for later (not in these tasks)

- The work-unit scheduler for steady jobs (step 4 at the top), on top of the desktop's full-view belt simulation,
  which shares a lane cap between clients (`fs_squeeze` can follow the pressure).
- Per-client weighting: a client in a quiet spot keeps more than one in the main base.
- The pressure shown in the client's F4 text and settings ("held back by the server").

## What is culled, and in what order (the owner: the least noticeable effect on gameplay)

The ladder above is the first, coarse form: one list of steps for every client. The pressure controller stays; what
the pressure cuts becomes a ranking of small pieces of work by **how much a player would notice it missing against
what it costs the tick**, so the bridge always gives up the least noticeable work first, a little at a time.

**The pieces.** Each client's steady work is split into cells: (client, kind of work, zone). Kinds: belt lanes read,
inserter hands, movers, robots, machine states, fluids/power, turrets, alerts and the rest. Zones, from what the
client already tells the bridge (`focus` x, y, `r`, and `vr`, the ground its camera sees):

| Zone | What it is | How noticeable a late update is |
|---|---|---|
| 0 | what the player touches: its own character and vehicle, the entity it hovers or has open, what it just built, mined or dropped, anything shooting or being shot near it | at once: never cut |
| 1 | on screen, near (within reach, about 12-16 tiles) | very |
| 2 | on screen, the rest of `vr` | somewhat (small on screen, the client glides or simulates it) |
| 3 | just off screen (a margin round `vr`, wider ahead of the way the player moves) | only on a quick turn or pan |
| 4 | the rest of the radius the client asked for | not until the player goes there |

**What a late update looks like, per kind** (why some are cheap to stretch):

- Belts: the client simulates them between reads, and reports the lanes it had wrong (`bre`, the drift check). A
  lane that has stood still, or that the client keeps getting right, can be read far less often with nothing to see
  (belt_sim.lua already backs quiet lanes off: `quiet_backoff`, `drift_far`); a lane that drifts gets its reads back.
- Movers: the client glides between positions. A train on a straight rail or a robot on a leg is predictable; a
  biter or a player turning is not. Stretch the predictable ones first.
- Inserter hands, machine states: played from events; a machine that is not changing costs nothing to skip.
- Things that must never be lost (builds, removals, deaths, inventory, replies, alerts): reliable messages. They may
  wait a tick or two under pressure, never be dropped.

**The rule.** Every cell has a normal interval and a longest interval it may be stretched to (zone 0: no stretch;
zone 1: little; zone 4: a lot, or not served at all at the top of the range). Each has a weight = how noticeable
(zone and kind) x how active (changing now, or quiet) x how wrong the client has been about it lately (belts'
drift, where known). The pressure is one number that stretches every cell's interval in proportion to how
un-noticeable it is, so at low pressure only zone 4 and quiet zone 3 thin out; zone 1 moves last, and zone 0 never.
A cell past its longest interval is served whatever the pressure (nothing starves, nothing freezes for good).

**Between players.** Each cell's cost is known in work units (budget.lua learns what each job reads). The cut is
taken where it is cheapest in looks per unit saved across ALL clients' cells together, so a player standing in a
quiet corner gives up almost nothing, and a player in the main base gives up its off-screen and far work first,
not its screen. No client is cut below its zone 0 and zone 1 floor because of another.

**How we know it is not noticeable (measured, not guessed).** The tools exist: `tools/belt_view_check.py` (live
visible items and phantoms against the game, the 2% phantom gate), `tools/inserter_check.py` (drawn arms against
`/f3d-ih trace`), `tools/belt_phantom_sources.py`, the movers' lag from `mv`'s `p`. For each cell kind and zone, one
run per stretch gives (ms a tick saved, error it adds). The order of cuts is that table sorted by error per ms,
kept in the repo, and re-measured when the belt simulation changes. A step that buys under about 0.2 ms, or that
breaks a gate (belt phantoms over 2% on screen, an arm over a quarter swing late on screen, a near mover over 4
ticks late), is not in the ladder.

**Smooth, never popping.** Intervals stretch in small steps and ease in (the messages' `p` already tells the client
how far apart updates are, and it eases its delay); a distance shrinks from the far edge a few tiles at a time; what
falls outside the served distance is handed to its cheap stand-in (belt lanes' still icons, a mover's last place)
instead of vanishing; nothing changes more than once every few seconds, and the way back up is slower than the way
down.

### Tasks this adds (after gov-core; one writer per file set)

| Task | What | Needs |
|---|---|---|
| cull-zones | `gov.lua`: each client's zones from `focus` (x, y, r, vr) and its movement, the zone 0 set (hover, open entity, own vehicle, recent builds, combat near), `gov.zone(x, y)` and `gov.stretch(kind, zone)` for the served client; fake-API tests | gov-core merged |
| cull-measure | a tool that runs one cell kind at one stretch on real Factorio and writes (ms saved, error added) from the existing check tools; the first table | gov-bench merged; run by the manager on the laptop |
| cull-movers, cull-states, cull-robots, cull-hands | each module asks `gov.stretch` for its kind and zone instead of one rate level for all (movers.lua, world's machine states, robots.lua, inserters.lua): one task a module | cull-zones; movers.lua and robots.lua are free of the desktop's work |
| cull-belts | the belt simulation's reads by zone, activity and drift, on the desktop's full-view bands (`fs_squeeze`) | the desktop's fullsim merged; agreed with the desktop |
| cull-share | the cut placed across all clients by cost (work units per cell) | the cells above |

## First measurement, and what it changes in the controller

Laptop, real Factorio, average profile, players in one spot, a real client's belt distances (`--bfar 64,144,6000`),
`--report-ups`, 180 s a step (`art-src/bench/bridge-load/gov-{raw,gov,static,both}/`). "Static" = the fixed
multiplayer limits (`mp_rate_floor`, `mp_item_max` 32, `mp_idle`).

| Run | 2 players: UPS / bridge ms | 4 players: UPS / bridge ms | Pressure (2 -> 4 players) |
|---|---|---|---|
| raw (all off) | 40.9 / 18.0 | 20.6 / 37.5 | - |
| governor alone | 53.1 / 7.7 | 19.5 / 30.7 | up to 9, then back to 3 and stuck at 3 |
| static alone | 52.3 / 9.2 | 30.8 / 22.1 | - |
| both | 56.4 / 8.2 | 34.2 / 19.6 | the same: stuck at 3 |

- The loop works end to end: reports arrive, the pressure climbs (9 steps in under a minute), `gv` reaches every
  player, and with 2 players it buys what the static limits buy (41 -> 53 UPS, bridge 18 -> 7.7 ms).
- **The "no gain" rule misfired**: at step 9 the 2-player game was near 57 but not 2.0 UPS over where it started
  (it started just under 57), so the governor unwound to step 3 and blocked itself for 18000 ticks. When players 3
  and 4 joined it stayed at 3 with the game at 19.5 UPS.
- **The ladder is too short for 4 players**: even the static limits (about step 9) give 31-34 UPS.

Changes (task gov-tune; these replace the rules above where they differ):

1. **Times are real seconds, converted with the reported UPS**: a wait of T seconds is `T * low / 10` ticks (`low`
   is UPS x 10), at least 30. Low for 2 s before the first step; 4 s between steps up; steps down as before in ticks
   (`hold_up`).
2. **"No gain" becomes a probe.** Only while still slow (`low` < 57.0) at the last step for 25 s: step DOWN one and
   watch the mean of `low` over the next 4 s against the 4 s before. If it fell by 1.5 UPS or more, the step
   mattered: step back up, stop probing, and do not probe again for 60 s. Otherwise keep probing down, a step every
   4 s, to `gov_keep`. So the governor unwinds only what costs nothing to give back (the game's own slowness), and
   never because the game was near its target.
3. **After a probe ends below the last step**, steps up are held for 60 s, and released at once when the number of
   live clients changes or `low` falls 5.0 UPS under the mean measured when the probe ended (the load changed).
4. **A longer ladder** (`gov_max` default and limit 13): after step 9, 10 = items 24 and updates 1000; 11 = entity
   48; 12 = items 16 and updates 600; 13 = entity 32. The near 16 tiles (zone 1) are never cut by the ladder.

## Second measurement (after gov-tune): the governor passes the static limits at 4 players

Same setup, 240 s a step (`art-src/bench/bridge-load/gov2-{gov-s0,both-s0,gov-s96}/`). UPS median / bridge ms a tick.

| Run | 2 players | 4 players | Pressure at 4 | New chunk p99 / hover p99 at 4 |
|---|---|---|---|---|
| raw (first measurement) | 40.9 / 18.0 | 20.6 / 37.5 | - | 8.6 s / 609 ms |
| static limits alone (first measurement) | 52.3 / 9.2 | 30.8 / 22.1 | - | 3.7 s / 318 ms |
| governor alone, one spot | 53.1 / 15.5 | **42.6** / 17.1 | 13 of 13 (12-13) | 7.7 s / 216 ms |
| governor + static, one spot | 58.7 / 7.8 | **44.0** / 25.0 | 13 of 13 (11-13) | 3.6 s / 220 ms |
| governor alone, 96 apart | 53.9 / 8.9 | **41.4** / 15.3 | 13 of 13 (11-13) | 5.0 s / 257 ms |

- **4 players: 31-34 UPS with the static limits -> 41-44 with the governor**, double the raw 20.6. 2 players: 53-59.
- The probe no longer unwinds wrongly; it wanders 11-13 at 4 players (a step down now and then, taken back).
- **Still under 60 with 4 active players, and at the last step all the time**: belt items within 16 tiles, movers
  and machine states within 32, rate level 3. What is left of the bridge's 15-25 ms: `belt_items` 3-8,
  `world` (chunk snapshots while players walk) 3-7, `transport` 3.5 (two datagrams a tick), and the small steps.
- What the ladder does not reach yet: the work budget for chunks and the map (each client still has its own 300
  units a tick; the client's own governor used to shrink it, the bench's players do not), the belt simulation's
  6-tick reads, and the datagram stride (2).

### Next task: gov-deep (the ladder reaches the work budget and, last, the belt simulation)

The contract's `gv` array and status line stay as they are (six numbers); the new fields are bridge-side only.

1. **Work budget under pressure** (`s.gov_budget`, units a tick for that client; nil = its own): step 6 and up 240,
   step 9 and up 180, step 11 and up 120, step 13 and up 90. `budget.lua`'s effective limit = the lowest of the
   client's own limit, its `mp_share` (when the split is on) and `s.gov_budget`; a client in its handshake keeps its
   whole budget, as now. `wb.b` reports the effective figure.
2. **Belt level, the last steps** (`s.gov_belts` 0-3): steps 14, 15, 16 = belt level 1, 2, 3. The belt simulation's
   own yield rules (`bs_budget_yield`: the far tier, the screen ring, and at 3 the 12-tick reads) read the client's
   own `rate` today, by the owner's rule that belts slow last; they now read the higher of the client's own rate
   and `s.gov_belts` (one helper, `mp.belt_level()`), and at belt level 3 the 12-tick period applies whatever the
   budget. The eight readers: `budget.lua` (the near floor's yield), `belt_sim.lua` (2), `belt_sim_options.lua` (5).
3. `gov_max` default and limit 16.

## Single-player, the real client in the Zenith Test world (the owner's question: is it better than what we have?)

**Caution (found later by the desktop, to be checked on the laptop):** `run_matrix` on the Zenith Test save measures
the save's space platform in the remote view, not the Nauvis base in the play view, and this comparison used the
13-step governor with the late start. It is to be run again with the character on Nauvis at the bus.

`tools/bench/run_matrix.ps1 -HoldUps` (new option: the matrix normally turns Hold 60 UPS off), laptop, 1080p, the
real client (binary wire), Factorio look, High and Ultra, standing and running the bus, each case twice, interleaved.
"Current" = the client's own Hold 60 UPS with `--bridge-governor=off`; "bridge" = the bridge governor; "none" = Hold
60 UPS off, once (`art-src/bench/gov-sp/{hold,raw}/`). Game UPS (bridge ms a tick):

| Case | None | Current (run 1, 2) | Bridge governor (run 1, 2) |
|---|---|---|---|
| High, standing | 31.1 (16.2) | 42.6, 38.3 (8.0, 9.9) | 37.9, 36.2 (11.1, 11.4) |
| High, running the bus | 29.3 (16.9) | **15.2, 14.3** (16.6, 15.6) | **32.1, 30.9** (13.9, 14.2) |
| Ultra, standing | 21.3 (28.3) | 26.9, 26.4 (20.0, 20.9) | 25.9, 26.3 (21.0, 21.0) |
| Ultra, running the bus | 21.6 (26.8) | 27.5, 25.8 (19.4, 20.7) | 25.4, 25.0 (21.5, 20.1) |

- **Neither holds 60 here.** On this laptop the client itself draws 20-27 frames a second in these cases and
  shares the CPU with the game; the game is far under 60 with or without either governor.
- **Ultra: a tie** (both about +5 UPS over none).
- **High, standing: the current governor is a little ahead** (about 40 against 37).
- **High, running the bus: the bridge governor is twice as good** (31 against 15). The current governor made this
  case WORSE than no governor at all (15 against 29), both runs. Not explained yet; worth its own look whatever
  happens to the bridge governor.
- The bridge governor starts late in a test this short (about 200 s): it ignores a client's first 600 ticks
  (24 s at 25 UPS) and then moves a step every 4 s. The joiner's wait should be in real seconds like the rest.
- `--bridge-governor=off` took effect (it is read from the raw arguments) but prints "switches: unknown CLI flag":
  it is not in `client/scripts/switches.gd`'s list yet.
- Frame times and GPU time did not differ between the two (p50 37-50 ms either way).

## Re-baseline in binary (the wire the shipped client uses) and JSON against binary

The owner: benchmarks must use binary, since gameplay does. `bridge_load.py` now defaults to binary (`--json` for the
old wire). Every multiplayer figure above this section was measured in JSON. Same setup as the second measurement
(one spot, 240 s a step, `--bfar 64,144,6000`, `--report-ups`), the laptop idle apart from the run
(`art-src/bench/bridge-load/bin-*/`; three runs spoiled by a second benchmark running beside them were thrown away
and redone). UPS median / bridge ms a tick:

| Run | Wire | 2 players | 4 players | KB/s a player at 4 |
|---|---|---|---|---|
| raw (all off) | binary | 42.6 / 17.2 | 26.5 / 27.8 | 86 |
| raw (all off) | JSON | 41.1 / 16.7 | 20.1 / 47.2 | 123 |
| static limits alone | binary | 56.3 / 12.5 | 44.7 / 13.6 | 65 |
| governor alone, run 1 | binary | 57.3 / 7.2 | **50.4** / 11.0 | 52 |
| governor alone, run 2 | binary | 59.4 / 9.2 | **50.3** / 14.2 | 56 |
| governor alone, run 1 | JSON | 56.0 / 7.6 | 37.0 / 22.8 | 74 |
| governor alone, run 2 | JSON | 56.5 / 10.0 | 44.8 / 13.7 | 68 |
| governor + static | binary | 59.5 / 7.7 | 48.0 / 14.8 | 65 |

- **Binary is not worse than JSON: it is better, most at 4 players** (raw 26.5 against 20.1 UPS; governor 50 against
  37-45) and it sends 25-30% fewer bytes. The earlier oddity (binary sending more KB/s, on older main) does not
  show on this build. The gap is mostly `belt_items` (JSON 9.0 and 22.3 ms in two of its runs, binary 1.0-7.9):
  the belt simulation's update is written as text for JSON clients and as packed frames for binary ones.
- **In binary, 4 players: raw 26.5 -> static 44.7 -> governor 50.4 and 50.3** (two runs within 0.1). 2 players hold
  57-59.
- At 4 players under the governor the bridge is 11-14 ms: `transport` 3.1-3.2 (two datagrams a tick), `world`
  2.1-3.5 (chunks while walking), `belt_items` 1.0-2.4, `gc` 1.0. About 3-6 ms more has to go for 60 UPS: the work
  budget on the ladder (gov-deep) and one datagram a tick for four clients are the two candidates.

## Third measurement: the 16-step ladder (gov-deep), binary

Same setup, the laptop idle (`art-src/bench/bridge-load/deep-*/`). UPS median / bridge ms a tick; pressure at 4.

| Run | 2 players | 4 players | Pressure at 4 | New chunk p50 / p99 at 4 |
|---|---|---|---|---|
| 16 steps, one spot, run 1 | 59.4 / 6.3 | **53.9** / 13.1 | 16 (13-16) | 1.4 s / 8.8 s |
| 16 steps, one spot, run 2 | 59.7 / 8.1 | **54.1** / 16.3 | 16 (13-16) | 1.4 s / 9.5 s |
| 16 steps, 96 apart | 59.7 / 7.3 | **53.8** / 10.5 | 16 (15-16) | 1.3 s / 9.7 s |
| 13 steps (`gov_max 13`), one spot, same session | 58.9 / 9.1 | 48.1 / 13.1 | 13 (11-13) | 1.5 s / 9.5 s |

- **4 players: about 54 UPS** in three runs (53.8-54.1), against 48-50 with 13 steps, 44.7 with the static limits
  and 26.5 with nothing. **2 players: 59.4-59.7.**
- At 4 the governor sits at its last step. What the bridge still spends there (10.5-16.3 ms): `transport` 3.1-3.3
  (two datagrams a tick at ~1.55 ms each), `belt_items` 1.3-5.3 (first loads of belts as players walk: it moves
  run to run), `world` 1.8-2.0, `gc` about 1.
- About 2 ms a tick short of 60. The one sizeable piece left that costs players nothing: the datagrams. A longer
  stride would delay each player's own character (never cut); one datagram a tick for every player that comes
  through the relay (`server/relay.py`: every player not on the server's own PC) keeps full rate and drops
  `transport` to about one send a tick (mp-gc-transport.md, step 5).

## Fourth measurement: through the relay, one datagram a tick for all (relay-mux), binary

`bridge_load.py --relay` (new: the tool starts `server/relay.py` and every player connects through it over TCP, as
players on other PCs do), the 16-step governor, one spot, 240 s a step, the laptop idle
(`art-src/bench/bridge-load/mux-*/`). "Off" = `relay.py --no-mux` (one datagram a client, `dg_stride`).

| Run | 2 players: UPS / bridge ms | 4 players: UPS / bridge ms | `transport` ms at 4 | datagrams a second a player at 4 |
|---|---|---|---|---|
| mux on, run 1 | 59.4 / 10.5 | **56.3** / 11.6 | 1.92 | 40 |
| mux on, run 2 | 59.8 / 5.7 | **58.2** / 11.2 | 1.92 | 41 |
| mux off, run 1 | 59.7 / 7.3 | 54.7 / 10.5 | 3.24 | 26 |
| mux off, run 2 | 59.8 / 6.7 | 53.6 / 10.9 | 3.19 | 26 |

- **4 players through the relay: 56-58 UPS with the shared datagram, 54-55 without.** `transport` falls from 3.2 to
  1.9 ms a tick, and every player gets a datagram every tick again instead of every second one (no datagrams lost).
- The whole path at 4 players in binary on this laptop: nothing 26.5 -> static limits 44.7 -> governor (13 steps)
  48-50 -> governor (16 steps) 54 -> with the relay's shared datagram 56-58. 2 players: 59.4-59.8 throughout.
- Checked while a run was going (RCON): the simulated players' characters are on Nauvis (the first plays the
  owner's own character), so these are base numbers. The laptop's copy of the Zenith Test save (36,296,840 bytes)
  has that character on Nauvis; the desktop's copy (36,118,441 bytes) has it on a space platform, so numbers
  between the two PCs have not been comparable.

## Single-player again (16-step governor, the surface read from the bridge), and the verdict

`run_matrix -HoldUps`, laptop, 1080p, the real client (binary), each case twice, interleaved, the laptop idle
(`art-src/bench/gov-sp2/`). Read over RCON during the run: `puppet=nauvis 0,0 view_si=nil focus r=128`: the owner's
character at the spawn on Nauvis, the normal view. Game UPS (bridge ms a tick):

| Case | Current: the client's Hold 60 UPS | Bridge governor (16 steps) |
|---|---|---|
| High, standing | 42.9, 40.2 (8.9, 9.7) | 40.3, 36.9 (10.9, 11.6) |
| High, running the bus | 38.2, 38.0 (10.7, 11.0) | 29.8, 37.0 (15.1, 11.5) |
| Ultra, standing | 27.0, 26.6 (20.7, 21.1) | 24.5, 26.9 (21.7, 20.7) |
| Ultra, running the bus | 27.6, 27.0 (20.0, 20.5) | 26.9, 27.5 (20.7, 19.7) |

- **In single-player the bridge governor does not beat the client's own**: a tie on Ultra, about 3 UPS behind on
  High. The first comparison's "twice as good running the bus" does not repeat (the current governor's 15 UPS there
  is 38 now): that pair was a bad measurement.
- Neither holds 60 in this test. On Ultra the bridge stays near 20 ms with either: for most of a 200 s test the
  client is still in its first belt load (belt distance 320), during which neither governor steps.
- So the bridge governor now acts **with two or more clients only** by default (`/f3d-perf gov_solo` for one
  client too); a lone client's own Hold 60 UPS governs exactly as before.

### Verdict (the owner: continue until it surpasses the current work, or show it won't)

| Players | Before this work | Static limits (first night) | Bridge governor | + relay's shared datagram |
|---|---|---|---|---|
| 1 | the client's Hold 60 UPS | the same | the same (governor off for one client) | - |
| 2 | 42.6 UPS | 56.3 | 59.4-59.7 | 59.4-59.8 |
| 4 | 26.5 UPS | 44.7 | 53.8-54.1 | 56.3, 58.2 |

Binary, the laptop idle, players in one spot on Nauvis sending a real client's belt distances, 240 s a step; the
4-player governor figures are three runs, the relay ones two.

- **Multiplayer: it surpasses the current work.** 4 players 26.5 -> 54 UPS, 56-58 through the relay; 2 players hold
  59.5. The price at 4: the governor sits at its last step (belt items within 16 tiles, movers and machine states
  within 32, the slowest rates, a 90-unit work budget: the slowest new chunks take 8-10 s).
- **Single-player: it does not**, so it is off there.
- Not done: nothing here has been watched in a game window with real players; the culling by zones (what the
  player sees first) is designed above and not built, so the ladder still cuts by distance and rate alone; the
  Second PC has not run the comparison.

## Stability: idle players, 15 minutes at 4 players, players apart (through the relay, binary)

`art-src/bench/bridge-load/final-*/`. `bridge_load.py` now keeps the UPS readings and the pressure in time order
(`ups.series`, `gov.p_series`), which is what the last row is read from.

| Run | Players | UPS median | 10th percentile | Pressure |
|---|---|---|---|---|
| idle, 96 apart, 240 s | 2 | 60.0 | 53.8 | climbed to 10-11 |
| idle, 96 apart, 240 s | 4 | 60.0 | 58.2 | 16 |
| average, 96 apart, 240 s | 4 | 55.1 | 43.3 | 16 |
| average, one spot, 15 minutes (three runs) | 4 | 55.3, 56.4, 55.5 | 41.1, 41.7, 41.8 | 16 after the first minute |

- **The governor is steady.** In the 15-minute run the pressure climbs from 0 to 16 in the first 50 s (all four
  players join at once) and stays there: 150 readings, six single probe steps down, each taken straight back, one
  of two steps. (A first reading of these runs, "it walked from 16 down to 4", was wrong: the 4 was the climb.)
- **4 players hold a median of 56 UPS but not evenly**: after the first 90 s the median is 56.3, the 10th
  percentile 45.0, and 23% of the 2-second readings are under 50; by half-minutes the median runs between 46 and
  60. The dips come while players walk into belts and chunks not loaded yet (`belt_items`, `bs.load`, `world`).
- **Idle players hold 60** at 2 and at 4.
- The probe now compares each step with the mean before it began (a guard: small losses a step cannot add up).
- **A weakness left as it is, for the owner:** the pressure rises a step every 4 s and falls a step every 30 s
  (longer after a see-saw). After a short dip (players joining) it stays high for minutes although the game is back
  at 60: the 2 idle players sat at step 10. Faster on the way down means more see-sawing; slower means cuts that
  outlast their cause.
