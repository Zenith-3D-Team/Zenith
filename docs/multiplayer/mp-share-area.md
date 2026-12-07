# mp-share-area (R&D): serve each area once for every client watching it

Read-only plan. No repo files changed, no commits, no branch. One scratch script was written and run
(`art-src/alt/runs/mp-share-area/scratch/ins_thrash.py`, fake Factorio API, git-ignored). No Factorio
server and no Godot were started. Read on main at `24cb8e6cb`; the laptop's evidence is
`origin/test/laptop-bridge-load` (`fd73c932`, measured at main `a5f385cc`).

## Answer in short

1. **The biggest per-client cost is a bug, not repeated work.** `inserters.lua` keeps one client's state in
   module-local tables and throws all of it away whenever the client being served is not the one it was
   made for (`inserters.lua:1331`, `client_seen`). With two or more clients that is every client, every
   tick: each client-tick starts the square's search again (3-4 fresh `find_entities_filtered` chunk
   searches and up to 200 hands described), never finishes it, and so **sends no hands at all: inserter
   arms are dead for every player in any 2+ client game**. This is the `inserters` line that is absent
   from the laptop's top six at 1 player (< 0.5 ms) and is 4.1 / 9.8 / 18.9 ms at 2 / 4 / 8 (idle run):
   35-39% of the serve loop. Fixing it is small and is worth about 8 ms a tick at 4 players.
2. **Nothing else is shared today, by design.** Every client is a whole state of its own, swapped in as
   `storage.f3d` (`session.lua` `serve` / `each_client`), and the serve loop (`control.lua` `serve`) runs
   all ~40 steps per client; every game event is also handled once per client (`control.lua:229`). The
   work budget is per client too (`budget.lua`, 300 units each), so the total grows with the clients.
3. **Sharing per area is possible and safe for some modules, costly for others.** Where a module's state
   is module-local (inserters, robots, the movers' list) it can be shared between clients with no
   multiplayer risk. Where it is in `storage` per client (the belt simulation `s.bs`, chunk queues and
   snapshots, machine states) only same-tick sharing is free; anything kept across ticks must move into
   a shared table in `storage`. A helpful fact: every periodic job runs on a global phase
   (`rate.lua` `on_ticks`: `game.tick % p == phase % p`), so all clients' rounds already land on the
   same ticks and a slower client's ticks are a subset of a faster one's.
4. **Area sharing alone does not reach 10 ms at 4 players.** Best case (4 players in one spot, laptop,
   idle profile): 32 ms -> about 17-19 ms. Players apart: about 22-23 ms (only the inserter fix helps).
   What is left is sending (one datagram a client a tick, 6.6 ms at 4; `transport.lua:179` says a
   `send_udp` costs about a millisecond whatever its size) and about 1 ms a client of small per-client
   steps. Those are the sibling briefs' (mp-gc-transport, mp-budget-rates); the three plans are needed
   together for the target.

## What the laptop's numbers say (idle profile, JSON, ms a tick, 1 / 2 / 4 / 8 players)

| Part | 1 | 2 | 4 | 8 | Note |
|---|---|---|---|---|---|
| `bridge` (serve loop) | 5.1 | 12.0 | 25.1 | 50.9 | |
| `inserters` | < 0.7 | 4.1 | 9.8 | 18.9 | jumps between 1 and 2: the reset, not the area |
| `belt_items` (with `bs.*`) | 1.4 | 2.0 | 4.9 | 8.1 | about linear |
| `robots` / `rb.tick` | 0.9 | 1.2 | < 2.2 | 3.9 | heavy profile: 1.0 / 2.3 / 5.2 / 12.3 |
| `movers` | < 0.7 | < 1.2 | 2.2 | < 3.9 | |
| `transport` | 1.9 | 3.6 | 6.6 | 12.4 | one datagram a client a tick |
| `gc` | < 0.7 | 1.4 | ~2-3 | 2-4 (8-10 on Turbo runs) | garbage of the per-client work |

Only the top six modules a step were written down; the laptop's `summary.json` has all of them and is
needed for an exact baseline (see "Runs for the laptop"). `--spread 0` against 96 (48 vs 39.5 ms at 4)
shows nothing is shared; it does not show how much could be, because the reset bug costs the same
either way.

## Proof of the inserter reset (fake API, this PC)

`scratch/ins_thrash.py`: 900 inserters over 4x4 chunks, clients joined at the same spot with the load
tool's hello, 600 ticks. Wall time is the fake API's, relative only.

| Clients | Chunk searches a tick | Hands in `ih` over 600 ticks, per client | `ie` checks / events a tick (hello `ie`) | ms a tick (fake) |
|---|---|---|---|---|
| 1 | 0.03 | 57,600 | 20.2 / 1.9 | 1.6 |
| 2 | 6.0 | 0, 0 | 0 / 0 | 12.6 |
| 4 | 12.0 | 0, 0, 0, 0 | 0 / 0 | 23.6 |

A second run (`scratch/ih_ticks.py`, 10 inserters in one chunk) gives the same: `ih` with 40 numbers
for one client, `"l": []` for each of two. Not checked on real Factorio (no server on this PC).

The same pattern in two smaller places: `alt_mode.lua:1224` empties its inventory-handle cache when the
served client changes (every tick with two Alt-mode clients), and `movers.lua:79` has a comment saying
this exact problem was already found and fixed there by keying the list by client.

## What exists to reuse

- `robots.lua:104` `clients` and `movers.lua:82` `scans`: module-local state keyed weakly by the client's
  state table. The pattern for the inserter fix.
- `movers.lua` `M.found` (one_search): "the decision and the count in storage, the list module-local, a
  peer that loaded since reads its own list without touching storage". The pattern for any shared
  search.
- `inserters.lua` `chunks` (inserters by chunk, already keyed by surface and chunk, client-free) and its
  per-hand schedule `due`; `tracker.listeners` for invalidation.
- `rate.lua` global phases (above); `world.lua` chunk revisions (`M.rev`, `have` / `same`) for telling
  that two clients want the same chunk as it is.
- `session.serve(state, fn, ...)`: runs a function as another client (for fan-out of reliable messages
  into that client's own outbox and numbering).
- `perf.lua` switches (`/f3d-perf`, in `storage.f3d_perf`, the same on every peer).
- Tests: `tools/mod_tests/bridge_world/16_two_peer_determinism.py` (two-peer storage check),
  `21_status_other_clients.py` (a second client on another port), `bridge_harness.forget`.

## Recommended plan (three phases, each its own branch and switch, measured before the next)

Rules for all of it: shared state that only decides what is read and sent may be module-local; nothing
in `storage` may depend on it (inserters and robots never charge the budget, so they qualify; movers
charge it from storage counts and must keep doing so). Shared state kept across ticks that storage
depends on goes in `storage` and changes only in `on_tick` and events. Each client still sends its own
messages in its own step (a "pull" model: the shared read fills per-client lists, the client's step
sends them), so every client's message order, reliable numbering, rate level and datagram numbering
stay exactly as today and no protocol change is needed in any phase.

### Phase 1: stop clients undoing each other (small, a bug fix)

- `inserters.lua`: all module state (`S`, `due`, `events`, `inside`, `order`, `square`, `look_job`,
  `events_were`, `last_heartbeat`, `claimed`) into one table per client, `clients[storage.f3d]`, weak
  keys, as `robots.lua`. `chunks`, `dirty` and `belt_lines` stay shared (they are per surface and
  chunk or per belt). `touched` (the tracker listener) marks every client's hands. `M.reset` clears the
  served client only. `/f3d-perf ins_per_client off` = the old single state.
- `alt_mode.lua`: the handle cache keyed by unit is client-free: clear it on a surface change of the
  served client only when no other client is on that surface, or key it per client (the simple way).
- Tests: a new slice with two clients in one spot: both get hands in `ih`, `ie` events with hello `ie`,
  `inserters.counts.searches` does not grow tick by tick, a `bye` of one leaves the other's hands; the
  slice fails on the old code. Slice 16's two-peer check extended over it (storage equal with a peer
  whose module state was forgotten).
- Files: `inserters.lua`, `alt_mode.lua`, `perf.lua`, `docs/RUNNING.md`, one test slice. No protocol.
- Expected, laptop idle profile: 1 player 0; 2 players about -3.5 ms (17 -> ~13); 4 players about -8.5 ms
  plus about 1 ms less `gc` (32 -> ~22-23); 8 players about -17 ms. Certain in kind (proved above), the
  size from the laptop's own lines. It also makes arms move in multiplayer at all, which will cost what
  1-player arms cost (< 0.5 ms a client) and is in the figures.

### Phase 2: read once a tick, hand to every client (medium; module-local and same-tick only)

A small new module `scripts/share.lua`: a per-tick memo (`share.memo(name)`: a table emptied when
`game.tick` changes) and counters (hits, misses, for `/f3d-status` and tests). A memo that lives one
tick is the same on every peer (filled by the same steps in the same order), so it may feed storage.
One switch for the lot, `/f3d-perf tick_share off` = every client reads for itself.

1. **Inserter hands shared** (`inserters.lua`): one hand table and schedule for all clients, a hand
   checked once when due whoever watches it, its event appended to each watching client's list; each
   client keeps its own `inside` set, `order`, events window, heartbeat, `ie`/`ih`/`ho` choice, live
   radius (`ir`) and view filter. A client that starts watching a hand gets a SYNC at the hand's next
   check (as a new hand does now). The check budget (`O.budget`, 48 a tick) becomes one for all. `ih`
   samples read each hand's position once a tick (memo by unit).
2. **Belt reads** (`belt_sim_read.lua` `fns` / `check_line` / `two_call_line` / `read_lane`,
   `belt_sim.lua` `held_count` / `drill_progress`): the line's count, front and back positions, detailed
   contents and the actors' held count and progress memoised by lane key or unit for the tick. Each
   client's own records, queues and what it was told stay as they are (`s.bs`), so the wire and the
   client are untouched. Clients in one spot have the same queue order, due ticks and per-tick limits,
   so most reads hit; clients apart read the same lane on different ticks of the round and mostly miss.
3. **Movers** (`movers.lua`): positions and orientations read once a tick by unit (all clients' `mv` is
   due on the same ticks); the area search shared when another client's search of the same surface,
   made within the last `SCAN_TICKS`, covers this client's square. The searching client searches its
   square plus 16 tiles only while another client is within 16 tiles; the shared search's tick, square
   and count go in `storage.f3d_shared.mv[surface]` (one_search's pattern), the list stays module-local.
4. **Entity records for deltas** (`tracker.lua` `send_entity` -> `world.record`): each event is handled
   once per client and each reads the whole record; memo by unit for the tick.
5. **Chunk snapshots fanned out** (`world.lua` `snapshot_step`): when a client's snapshot of a chunk is
   done and was not touched while read, every other client on that surface that has the chunk
   subscribed and not yet sent, with room in its outbox, gets the same snapshot through its own outbox
   (`session.serve(state, ...)`; `same` instead where its `have` matches; text and binary frames each
   made once), is marked sent and counted, and drops the chunk from its queue. Decided from storage
   only. This is for joins and walking together (the laptop's `sub` p99 of 4-20 s at 4 players), not
   the steady cost.

- Tests: per item, a two-client slice that the second client's messages equal the first's where their
  squares agree (hands, `bs` lanes, `mv`, `add`/`upd`, `chunk`/`ents`), with `tick_share` on and off
  giving the same messages; memo hit counters above zero; slice 16's two-peer check; a client joining
  later (subscription at another time) gets its SYNCs, first loads and snapshots; one client on a
  remote view of another surface shares nothing and loses nothing.
- Files: new `share.lua`; `inserters.lua`, `belt_sim_read.lua`, `belt_sim.lua`, `movers.lua`,
  `tracker.lua`, `world.lua`, `session.lua` (init of `storage.f3d_shared`, cleared on configuration
  change), `perf.lua`, `fake_factorio.lua` only if a new API key is used (none expected), docs.
- Expected, laptop idle profile, after phase 1: 1 player 0 (a memo write a read, about +1-2% of the
  module, inside the noise); 2 players in one spot about -1.5 ms, apart about -0.5; 4 players in one
  spot about -4 to -5 ms (belt_items 4.9 -> ~2.5-3 if reads are ~60% of it, inserters 1.3 -> ~0.6,
  movers 2.2 -> ~1.0, less garbage), 96 tiles apart -1 to -2, no overlap 0. These are estimates: how
  much of `belt_items` is API reads is not known from this PC (the fake API cannot tell) and decides it.

### Phase 3: shared trackers (larger; only if phase 2's runs say it pays)

1. **Robots** (`robots.lua`, module-local today): one tracking table per surface, each robot checked
   once at its wake-up, its state record appended for every client whose square holds it; per client
   only the known set, snap and gone lists, cargo (`rc`) and rate. Scans run per client square but skip
   a square within `SCAN_MOVE` of one already scanned this round. Heavy profile, 4 in one spot: rb.tick
   5.2 -> about 1.5 ms; apart: little. About 300-400 lines of a 2,040-line module; `/f3d-perf rb_share`.
2. **Belt lane reads kept across the round** in `storage.f3d_shared.lane[key]` (tick, count, front,
   back, items), so overlapping squares share reads made on different ticks of one round; each read
   already names its tick on the wire. Costs save size while clients are connected (pruned each round)
   and touches the belt simulation's accuracy rules; only worth it if phase 2's hit counter shows many
   misses between overlapping players. `/f3d-bs share_reads`.
3. Machine states (`st`), fluids and power: same-tick memos by unit once their `slack` is taken into
   account (their ticks may differ by up to 8-15 between clients); small.

Not recommended: one belt-simulation state per surface or per group of players (the 7,000 lines of
`belt_sim*.lua` assume one square growing from one focus, and its state is what the client's own
simulation was told; a rewrite with the highest desync and accuracy risk for the least certain gain).

### Per-client differences and how each is kept

| Difference | Kept by |
|---|---|
| Hello options (`ie`/`ih`/`ho`, `bs`/`bi`, `rb`/`mv`, `rci`, `z`, `bin`) | shared reads are plain numbers; each client's own step writes its messages (encoding once per variant is mp-gc-transport's) |
| Square, `ir`, far caps, remote view of another surface, view filter | each client filters by its own square and `map.view_filter`; sharing is by surface, so another surface shares nothing |
| Rate level (the UPS governor) | shared reads happen at the fastest watcher's ticks; a slower client's ticks are a subset (global phases) and it takes those |
| Subscribed at different times | a late client gets a SYNC / first load / snapshot from the next shared read; reads memoised this tick serve it at once |
| Alt-mode, LOD streams, screens, inventory, map | untouched (per client by nature; Alt-mode only loses the cache thrash in phase 1) |
| Lane offsets | client-side drawing only (nothing in the mod) |
| Message order | unchanged: each client's messages leave from its own steps in today's order, stamped with the read's tick; a fanned-out snapshot goes into the client's outbox before any later delta for that chunk |
| Work budget | shared work is charged once; how the tick's budget is split is mp-budget-rates' |

## Risks

- **Desync.** Phase 1 and the inserter/robot sharing touch module-local state only (no budget charge, no
  storage write): none. Same-tick memos are identical on every peer. The two things that write storage
  (the shared mover search, the snapshot fan-out) decide from storage alone and follow one_search's
  rule; slice 16's forgotten-peer check must cover both. Phase 3.2 is the only part with real risk.
- **Staleness within a tick.** A read memoised in the first client's step is reused by a later client
  after that client's own actions this tick (its build, its walk). Builds and removals already reach
  `tracker.listeners`: the memo drops the unit / lane there. Anything else is one tick late at most and
  named with the read's tick.
- **One client's error.** A shared check that throws must not empty the others' lists: keep the per-hand
  `pcall` and forget the unit for all.
- **Profile attribution.** The first client served pays the shared work in `/f3d-profile`; per-module
  totals stay comparable, per-client ones do not.
- **Main has moved** since the laptop's run (connected polling, `gc_lean`, splitter tiers): re-baseline
  before judging any phase.

## Runs for the laptop (headless server there, not on this PC)

Baseline on current main, then the same four after each phase (each about 4 minutes):

```bash
python tools/bench/bridge_load.py --players 1,2,4 --profile idle    --spread 0  --out art-src/bench/bridge-load/share-<phase>-idle-s0
python tools/bench/bridge_load.py --players 1,2,4 --profile idle    --spread 96 --out art-src/bench/bridge-load/share-<phase>-idle-s96
python tools/bench/bridge_load.py --players 1,2,4 --profile average --binary --spread 0  --out art-src/bench/bridge-load/share-<phase>-avg-s0
python tools/bench/bridge_load.py --players 1,2,4 --profile heavy   --binary --spread 0  --out art-src/bench/bridge-load/share-<phase>-heavy-s0
```

- Report from each run's `summary.json`, per step: UPS median, bridge ms a tick, and the modules
  `inserters`, `belt_items`, `bs.watch`, `bs.load`, `robots`, `rb.tick`, `movers`, `world`, `tracker`,
  `transport`, `gc` (all of them, not the top six), plus `sub` p50/p99.
- Pass marks. Phase 1: `inserters` at 2 and 4 players no more than 2x and 4x its 1-player figure, each
  player's `ih` carrying hands again (today every `ih` is empty with 2+ clients), arms moving in a real two-client game (`/f3d-ih` shows checks and
  sends rising). Phase 2: at `--spread 0`, `belt_items` and `movers` at 4 players under 2.5x their
  1-player figures; the share counters' hit rate over 70% in one spot; at `--spread 96` no module
  slower than before. Phase 3: `rb.tick` at 4 heavy players in one spot under 2x its 1-player figure.
- A/B inside one build needs the switches set on the tool's own server: the coding task should add a
  repeatable `--rcon "<command>"` to `bridge_load.py` (sent once the server is up), then e.g.
  `--rcon "/f3d-perf ins_per_client off"`, `--rcon "/f3d-perf tick_share off"`.
- One 1-player run per phase against the phase before: bridge ms a tick within the run-to-run noise
  (about ±0.5 ms): sharing must cost a lone player nothing.

## Expected totals (laptop, idle profile, ms a tick; estimates after the measured baseline)

| | 1 | 2 | 4 in one spot | 4 apart |
|---|---|---|---|---|
| Today (measured, older main) | 7 | 17 | 32 (Turbo runs: 48 / 39.5 average profile) | 32 |
| After phase 1 | 7 | ~13 | ~22-23 | ~22-23 |
| After phase 2 | 7 | ~11.5-12.5 | ~18 | ~21-22 |
| After phase 3 | 7 | ~11 | ~17 (heavy profile gains most) | ~21 |
| Target | | | ~10 | ~10 |

The gap to 10 ms after sharing is `transport` (6.6 ms at 4: needs fewer datagrams, not cheaper ones)
and about 1 ms a client spread over ~35 small steps, with the total bounded by a shared budget.

## Alternatives

- **Per-client keys only, no sharing** (phase 1 alone): the cheapest, certain, -8.5 ms at 4; leaves
  co-located players paying four times for belts, robots and movers.
- **Groups of nearby players riding one client's streams** (one square per group, messages copied to the
  riders): gets "4 in one spot cost 1" for every area module at once, but each join, leave or step out
  of the group reloads those streams for the players concerned (belts loading again in view), the
  riders' squares are not centred on them, and their `bre` / `bfar` feedback has to be routed to the
  leader's state. Not recommended: visible hiccups and a hack around the per-client model.
- **A grid of shared cells (per chunk or 64-tile region) for every search**: the cleanest "once per
  chunk" form and it spreads big searches over ticks, but a lone client's 192-tile square then covers
  1.4-1.8x its own area in whole cells, so one player pays more. Only the inserters' chunk cache
  (already there) fits it for free.

## Open questions (the owner's call)

1. Phase 1 changes behaviour only for 2+ clients and fixes dead arms: ship it at once, on its own?
2. Is "4 players playable" 60 UPS with everything at full rate, or 60 UPS held by each client's own
   UPS governor (rate levels 1-3, which the load tool's players do not use)? The second is much nearer.
3. Phase 3.2 keeps belt reads in the save while clients are connected: acceptable, if it comes to that?
4. `bridge_load.py --rcon` (a small tool change) with phase 1, so every later phase can be A/B'd in one
   run?
