# mp-budget-rates: one bridge budget a tick split across clients (R&D report)

Read-only: no repo file changed, no branch, no commit. Scratch only in this run folder
(`measure.py`, `measure-base.log`, `measure-rate.log`). No Factorio server and no Godot started;
only the fake-API harness (`tools/mod_tests/bridge_harness.py`) was run. Read on main `24cb8e6cb`.

## Short answer

Budget and rates alone do not get 4 players to 60 UPS on the laptop. My estimate for 4 standing
players is 31.8 ms a tick today -> about 17-19 ms with the safe steps below, about 12-14 ms with
the aggressive ones. The laptop has room for about 8 ms (see "The target"). The rest has to come
from doing the per-area work once for all clients (belt reads, robots), which is not this brief.

Two findings matter more than the budget itself:

1. **`inserters.lua` is broken with 2+ clients (bug, not tuning).** It keeps one client's state in
   module-local tables and calls `reset()` whenever the served client differs from the last one
   (`inserters.lua:1331`, `client_seen`). With two clients that is every tick for every client:
   the square's search starts again (up to 4 chunk searches and 200 `describe()` a tick each),
   never finishes, and no hands are sent. This is the laptop's fastest-growing line (`inserters`
   4.1 / 9.8 / 18.9 ms at 2 / 4 / 8) and it also means arms do not move in any 2+ player game.
   Confirmed on the fake API: 1 client 0.03 searches a tick and 0.34 ms; 2 clients 4 searches a
   tick, 10.9 ms, bytes sent 1,596 -> 340 a tick (the hands gone); 4 clients 8-14 searches, 21-25 ms.
   `movers.lua` and `robots.lua` already key their module state by client (`scans[s]`,
   `clients[s]`); inserters was missed. `alt_mode.lua:1224` has the same pattern for its inventory
   cache (only costs with Alt-mode on).
2. **`transport` is one datagram per client per tick at about 1.6-1.9 ms each.** The laptop's
   `transport` is 1.9 / 3.6 / 6.6 / 12.4 ms at 1 / 2 / 4 / 8 with "pkts/s in" = the UPS for every
   player, the same for JSON, binary, idle and heavy. `transport.lua:179` already notes
   `helpers.send_udp` costs 0.6-2.7 ms a call whatever the size. Every client gets `me` and `mv`
   every 2 ticks plus `rb`, so there is always something to send. Sending each client's batch
   every 2nd tick halves this; it is the cleanest "per-client rate" lever there is.

## The target

At 1 player the laptop holds 60 UPS with the bridge at 7.6 ms; at 2 players 17.1 ms gives 39.4 UPS
(25.4 ms a tick), so the game itself takes about 8 ms there (quiet power plan). 60 UPS therefore
needs the bridge at or under about 8 ms in total: 2 ms a client at 4, as the brief says.

## What exists today

- **Budget** (`budget.lua`): `storage.f3d.bud.limit`, 300 units a tick (a unit about 20 us), **per
  client**, because `session.each_client` swaps each client's state in as `storage.f3d`. Four
  clients loading chunks may do 4 x 300 units in one tick. It only paces queued work (chunks, map,
  lod, events, first belt loads, periodic jobs' `admit`); a standing client's steady cost is not
  under it.
- **Rates** (`rate.lua`): level 0-3 per client, set by that client's `rate` message. Level 1
  stretches `mv` (outer) and far lanes; level 2 adds `st`, wires, enemies, plants, alerts, Alt
  chests, robots' cargo; level 3 adds `ih`, `rb`, turrets, fluids/power, trains, ground items,
  pollution. `near_rate` keeps the near bubble at level 0 until level 3. `bs` (belt simulation
  reads) never stretches by default (`/f3d-bs period_max` 6). `me` never slows (every 2 ticks,
  `puppet.lua:1814`, standing or not).
- **Who sets them**: each real client's Hold 60 UPS governor (`ups_governor.gd`, on by default).
  It only sees the server's UPS, so with 4 clients all four governors step down together whoever
  causes the load. The laptop's simulated players send no `rate` or `budget` (rate max 0 in every
  run), so the laptop numbers are the ungoverned case.
- **Measured before on the owner's save** (docs/SWITCHES.md "Update rates at the owner's belts",
  one client, level held with `/f3d-rate <l> hold`): bridge 16.8 ms at level 0, 12.3 at level 2,
  8.7-11.6 at level 3. So levels 2 / 3 bought about 27% / 35-45% there. Older than the
  connected-polling merge, so treat as a ratio, not a promise.
- **Client side**: movers, hands and the own avatar are drawn `GameClock.DELAY_SENDS` (2) sends
  behind the game's clock, with the gap taken from each message's `p` and eased over 120 ticks
  (`game_clock.gd`, `rate.lua` EASE_TICKS). Belts are simulated by the client between `bs` reads.
  The own character is not predicted: it follows `me`, 4 ticks (67 ms) behind.

## Recommended plan (in this order; each step its own switch and its own laptop run)

### Step 0. Inserters per client (bug fix, prerequisite for any measurement)
- `inserters.lua`: move `S, chunks, dirty, due, events, inside, order, square, look_job,
  belt_lines, claimed, events_were, last_heartbeat` into one table per client state, weak-keyed as
  `movers.lua`'s `scans` (`setmetatable({}, {__mode = "k"})`), picked at the top of `M.tick`,
  `touched` and `put_by_hand`. The chunk cache (`chunks`: inserters by chunk) can be one for all
  clients, which shares the searches where views overlap. Same for `alt_mode.lua`'s `inv_cache`.
- Still module-local, still reads only: no storage change, no desync risk.
- Switch: `/f3d-perf ins_per_client` (on; off = one state, as before, for the A/B).
- Test: two clients on the fake API both get `ih` with their hands; `inserters.counts.searches`
  stays near 0 a tick after the first look; off reproduces the 4 searches a tick.

### Step 1. Send pacing (`transport.lua` only)
- `end_tick` sends a client's batch only on its turn: `(game.tick + slot) % K == 0`. Other ticks
  the batch keeps filling (up to `BATCH_BYTES`, then it goes at once as today). K = 1 with one
  client (unchanged), 2 with two or more. Slot = the client's index (see step 2's `f3d_mp`).
- `me`'s tick follows the slot (`(game.tick + slot) % STATE_INTERVAL`), so the own character's
  update leaves on the tick it is read: no added delay for it.
- Module-local (`batches`), decides only when a datagram leaves: cannot desync. Reliable numbers
  (`r`) are still given at flush, the NACK ring is by `r`, `dg` lines are written at send.
- Switch: `/f3d-perf mp_send_pace` (on), number `mp_send_every` (0 = auto as above, 1-4 forced;
  1 = every tick as before).
- K above 2 needs a client change first: the governor's fast rule counts ticks arrived in 0.25 s
  (`ups_governor.gd` `_fast_cut`, 15 ticks, cut under 50 UPS); at K = 4 a window reads 11-19
  ticks and would cut the budget falsely. K = 2 reads 13 at worst (52 UPS), safe as it is.
- Test: per port, datagrams only on its ticks, every message once, `r` without gaps, nothing held
  over K-1 ticks, a full batch still leaves at once; off = one a tick.

### Step 2. Client count in storage, rate floor and budget split (`session.lua`, `rate.lua`, `budget.lua`)
- `storage.f3d_mp = { n = <live clients>, rev = <tick of last change> }` and `s.mp_slot` per
  state, kept by `session.lua` where clients come and go (hello's `add_client`, `gone_client`,
  `drop_client`: packets and on_tick only).
- **Rate floor**: `rate.level()` returns `max(the client's own level, floor)`, floor =
  `min(mp_rate_max, ceil(log2(n)))`: 0 at 1 client, 1 at 2, 2 at 3-4, 3 at 5-8, capped by
  `mp_rate_max` (default 2). When the floor rises, `s.rate_from` / `s.rate_at` are set as
  `rate.set` does, so the client eases in. `/f3d-rate <l> hold` still wins.
  Switch: `/f3d-perf mp_rate_floor` (on), number `mp_rate_max` (0-3; 0 = none, as before).
- **Budget split**: effective limit = `min(b.limit, max(FLOOR, mp_budget_total * w / sum(w)))`,
  w = 1 for a client whose queues used over half its share in the last `wb` window, else 0.25
  (so a client loading chunks takes most of the tick's room and standing ones lend theirs). Used
  by `left`, `can`, `slice`, `admit`, `limit`; `wb.b` reports the effective figure so the
  client's governor sees it. One client: exactly as today.
  Switch: `/f3d-perf mp_budget_split` (on), number `mp_budget_total` (default 300, 50-20000).
  Note `world.lua` NEAR_CHUNK_FLOOR (150 units for near chunks) is a floor per client; scale it
  by the same share or four joining players still take 600.
- **Phases**: `rate.lua` `on_ticks` uses `(game.tick + slot)` so four clients' `bs`, `mv`, `ih`
  updates do not all land on one tick (the `bs` due tick bursts to 3x its steady share). This
  lowers the worst tick, not the average.
- Determinism: everything read is in storage or `game.tick`; writes only from packets and
  on_tick. `pairs(storage.f3d_extra)` order is insertion order, the same on every peer.
- Tests: floor follows joins and leaves, `p` in `mv` doubles after the ease and comes back; own
  level 3 and `hold` win; four clients' `wb.b` sum to the total; a client's own lower budget
  stays; extend slice 16 (two-peer) with three clients joining and leaving.

### Step 3. Standing and idle clients
- **Standing**: `me` only when its text changed, else every 30 ticks (compare with the last text
  sent, module-local). With step 1 a standing client then needs no datagram on most ticks.
  Switch `/f3d-perf mp_me_quiet` (on; also useful with one client). Risk: the avatar and HUD
  read `me` continuously; check health regen, mining bar and the avatar's clock in the UI tests.
- **Idle**: with 2+ clients, a client with no input for `mp_idle_ticks` (default 3600; hello,
  `sub` refresh, unchanged `focus`, `rate`, `budget` do not count; a moved focus does) gets floor
  3 until its next input, restored on that tick. `s.last_input` is written in the packet handler.
  Switch `/f3d-perf mp_idle` (on). A player who only watches gets level 3 cadence after a minute.

### Step 4 (not recommended yet). Serving each client every Kth tick
Skipping whole `serve()` turns breaks modules that act on exact ticks (`game.tick % 30 == 0` in
puppet, world, tracker and others: an odd slot would never see them). The safe form is to round
the glide jobs' periods up to multiples of K inside `rate.lua` and leave the rest alone, which is
most of steps 1-2 already. Decide after the laptop's full module table shows how much per-client
cost is fixed per tick (run F below).

## Expected saving (laptop, idle profile, ms a tick: bridge + transport + gc)

| Step | 1 player | 2 players | 4 players | Basis |
|---|---|---|---|---|
| Today (measured) | 7.6 | 17.1 | 31.8 | idle-json |
| 0 inserters per client | 0 | about -3 | about -8 | `inserters` 4.1 / 9.8 back to about 0.5 a client, less garbage |
| 1 send every 2nd tick | 0 (-0.9 if forced) | about -1.8 | about -3.3 | 1.65 ms a datagram not sent |
| 2 rate floor 1 / 2 | 0 | -0.3 to -0.8 | -1.7 to -3.5 | 10-20% of what is left of `bridge`; owner's save gave 27% at level 2 |
| 2 budget split | 0 | 0 idle | 0 idle; -2 to -3 walking | caps queued work at one client's 300 units |
| 3 `me` quiet + idle level 3 | -0.2 | -1 to -2 | -3 to -5 | level 3 gave 35-45% on the owner's save |
| **After 0-2** | 7.6 | about 12 | about 17-19 | estimate |
| **After 0-3, all idle** | 7.4 | about 10-11 | about 12-14 | estimate |

These are estimates from one laptop run and one older measurement; the rate rows are the least
certain. Step 0's and step 1's are the firmest (a measured line each).

## What the client sees, and worst case at 4 players (floor 2, send every 2nd tick, total 300)

| Thing | Today | At 4 players |
|---|---|---|
| Own character (`me`) | every 2 ticks, drawn 67 ms behind | the same (its tick follows the send slot) |
| Reply to an action (build, inventory) | next tick | up to 1 tick later (17 ms) |
| Movers within 48 tiles | every 2 ticks, 67 ms behind | every 4 ticks, 133 ms behind |
| Movers further out | every 2 ticks | every 8 ticks, 267 ms behind, eased in over 2 s |
| Belts (`bs`) | every 6 ticks, simulated between | the same |
| Inserter hands (`ih`) | every 6 ticks | the same (12 ticks, 0.4 s behind, only at level 3) |
| Machine states | near 30 ticks, far 120 | near 30, far 240 (4 s for a far machine to start or stop) |
| Alerts pass, Alt chests, robots' cargo | 1x | 2x apart |
| A new chunk while walking | 300 units a tick | about 170 units a tick when one player loads, 75 when all four do (up to 4x slower to fill in) |

An idle client (step 3) additionally gets level 3 until it touches a key: hands at 12 ticks, robot
heartbeats and turrets 2x apart, fluids/power and trains 2x apart.

## Risks
- **Desync**: step 0 and step 1 touch no storage. Steps 2-3 add storage written only from packet
  handlers and on_tick and read `game.tick`; covered by extending the two-peer slice.
- **Governors fighting the floor**: four clients' Hold 60 UPS still step on their own. The floor
  is a minimum, so they can only go slower; `NO_GAIN` unwinding stays theirs.
- **Step 3's `me` on change** is the one change a single-player game would notice if wrong; keep
  it switchable and test the avatar standing, mining and regenerating.
- **Chunk fill-in gets slower per client** under the split when several load at once (today it
  is slower still because UPS falls to 22).
- **Not enough alone**: see the short answer.

## Laptop runs to verify (copy of the Zenith Test save, quiet plan as before)

Baseline again on current main (main moved since a5f385cc), then one run per step with only that
step's switch changed. Idle shows the floor per client; average shows walking and requests.

```
python tools/bench/bridge_load.py --profile idle --players 1,2,4 --out art-src/bench/bridge-load/mp-A-base-idle
python tools/bench/bridge_load.py --profile average --binary --players 1,2,4 --out art-src/bench/bridge-load/mp-A-base-avg
python tools/bench/bridge_load.py --profile idle --players 1,2,4 --spread 0 --out art-src/bench/bridge-load/mp-A-base-idle-s0
```

Possible today, no code (shows what rate levels buy before anything is built): start the idle
run, and in each step's 15 s warm-up, after its players joined, hold the level from a second
terminal. The hold is per connected client, so it must be sent again after every join step:

```
python tools/bench/bridge_load.py --profile idle --players 4 --warmup 30 --out art-src/bench/bridge-load/mp-B-rate2
python tools/rcon.py --port 36502 "/f3d-rate 2 hold"      # within the warm-up; then a run with 3
```

After the coding task (which should add `--bridge-cmd "<rcon command>"`, sent after each step's
joins, and `--rate <l>` / `--budget <u>` for the simulated players):

```
# C: step 0 alone
python tools/bench/bridge_load.py --profile idle --players 1,2,4 --bridge-cmd "/f3d-perf mp_send_pace off" --bridge-cmd "/f3d-perf mp_rate_floor off" --bridge-cmd "/f3d-perf mp_budget_split off" --out art-src/bench/bridge-load/mp-C-ins
# D: + send pacing     E: + rate floor and split (the defaults)
python tools/bench/bridge_load.py --profile idle --players 1,2,4 --bridge-cmd "/f3d-perf mp_rate_floor off" --bridge-cmd "/f3d-perf mp_budget_split off" --out art-src/bench/bridge-load/mp-D-pace
python tools/bench/bridge_load.py --profile idle --players 1,2,4 --out art-src/bench/bridge-load/mp-E-all-idle
python tools/bench/bridge_load.py --profile average --binary --players 1,2,4 --out art-src/bench/bridge-load/mp-E-all-avg
python tools/bench/bridge_load.py --profile heavy --binary --players 1,2,4 --out art-src/bench/bridge-load/mp-E-all-heavy
# F: the fixed cost of a client with nothing to watch (players far outside the base)
python tools/bench/bridge_load.py --profile idle --players 1,2,4 --spread 600 --out art-src/bench/bridge-load/mp-F-empty
```

Read in each: UPS median, the corrected bridge total, `transport` (expect about half in D),
`inserters` (expect under 1 ms a client in C), "pkts/s in" a player (about 30 in D), `ih` messages
a second (they should grow with players in C, they fell before), sub p50/p99 in the average and
heavy runs (the split's price). Please keep `summary.json`: the md lists only six modules a step,
and the full list is needed to see what is left per client.

## Alternatives
- **Only the governors** (no bridge change): tell clients the client count and let each pick a
  lower start level. Con: four independent controllers, not one budget, and a client that turned
  Hold 60 UPS off opts out.
- **Send every Nth tick** (one datagram a tick in all): saves about 1.6 ms more at 4 players.
  Con: replies up to 50 ms later, near movers 267 ms behind, and it needs the client's fast-rule
  change and an additive `wb` field (`sp`) across the five protocol places.
- **`bs` at 12 ticks with 3+ clients** (`/f3d-bs period_max 0` plus level 3): about a quarter of
  `belt_items` (1.2 ms a client). Con: measured before, phantoms go past the 2% gate; belts are
  the owner's last thing to cut.

## Open questions for the owner
1. Fix the inserter bug first, on its own, before the rest? (My recommendation: yes; it also
   makes arms work in multiplayer at all.)
2. Rate floor at 3-4 players: level 2 (far machines and outer movers slower, hands unchanged) or
   level 3 (hands at 12 ticks too)? Recommended 2.
3. May a client that has not touched anything for a minute drop to level 3 (step 3)?
4. One total budget of 300 units whatever the player count (slower chunk fill-in when several
   load at once), or a higher total such as 450?
5. Is 60 UPS on the laptop's quiet plan the bar, or the same test on a desktop-class server? The
   bar decides whether shared per-area work must follow straight away.

## For whoever started me
- Nothing committed; nothing to merge. Scratch: `measure.py` (fake-API cost by step for N
  clients), `measure-base.log`, `measure-rate.log` in this folder.
- The fake API's times are not Factorio's (its API calls are Lua tables); only its counts
  (searches a tick, messages, bytes) and rough ratios are evidence.
- The per-datagram cost (finding 2) is inferred from the laptop's `transport` line and the note
  in `transport.lua`; run D confirms or refutes it.
- I did not check the laptop's "LuaEntity was invalid" puppet errors.
