# mp/fixes: inserter hands and belt spool per client (laptop results)

The two bugs all three plans found ([mp-share-area.md](mp-share-area.md), [mp-gc-transport.md](mp-gc-transport.md)),
fixed on `mp/fixes`, each behind its switch (docs/SWITCHES.md):

- `/f3d-perf ins_per_client` (on): inserters.lua keeps each client's hands, schedule, events and square by the
  client. Before, one set was made again whenever another client was served: with 2+ clients the square's search
  began again every tick and **no client got an inserter hand** (arms frozen in any multiplayer game).
- `/f3d-bs spool_clients` (on): belt_sim's waiting `bs` parts are each client's own. Before, a client's waiting parts
  went to whichever client was served next (broken belt updates for both).

Fake API: slice 28 (both clients in one spot get every hand, chunks searched once, a bye leaves the other's hands,
whole `bs` updates on each port; the old code fails each) and slice 16 (two clients with inserters and belts, a
fresh joiner's storage identical over 300 ticks). `tools/check.py`: 7 of 7 passed (bridge JSON and binary, fuzz,
binary, events, bridge_load, bs offline).

## Real Factorio, same build, switches off against on

`tools/bench/bridge_load.py --players 1,2,4 --profile average --spread 0|96` on the laptop (12-core mobile CPU,
performance plan), headless Factorio 2.1 on a copy of the Zenith Test save, off runs with
`--rcon "/f3d-perf ins_per_client off" --rcon "/f3d-bs spool_clients off"` (the tool's new `--rcon`; from Git Bash set
`MSYS_NO_PATHCONV=1`, or it turns `/f3d-perf` into a path). Bridge ms a tick = top-level modules.

| Spread | Players | UPS off -> on | Bridge ms/tick off -> on | `inserters` ms off -> on |
|---|---|---|---|---|
| 0 tiles | 1 | 55.9 -> 59.8 | 9.9 -> 10.9 | 0.35 -> 0.33 |
| 0 tiles | 2 | 32.2 -> 39.1 | 23.4 -> 17.8 | 8.2 -> 0.6 |
| 0 tiles | 4 | 21.8 -> 27.6 | 35.5 -> 23.5 | 7.9 -> 0.75 |
| 96 tiles | 1 | 60.0 -> 60.0 | 8.0 -> 6.7 | 0.21 -> 0.10 |
| 96 tiles | 2 | 46.4 -> 47.8 | 14.1 -> 11.0 | 0.92 -> 0.46 |
| 96 tiles | 4 | 27.8 -> 25.6 | 28.8 -> 27.7 | 4.8 -> 1.1 |

- **In one spot, 4 players cost a third less** (35.5 -> 23.5 ms, UPS 21.8 -> 27.6), nearly all of it the inserters
  line (8 -> under 1 ms), and every client now gets hands.
- **Spread out, 4 players barely change** (28.8 -> 27.7 ms): the inserters' saving (4.8 -> 1.1) went to other lines
  that move run to run (`belt_items` 3.5 -> 5.0, `world`, `gc`). Run-to-run noise here is a few ms, so the 4-player
  spread figures are a tie.
- The 1-player rows show the noise (the off s0 run's 55.9 UPS is the laptop, not the switch: one client is
  unaffected by either fix).
- Still far from 4 players at 60 UPS (~10 ms): what is left is `bridge` (belt_items, world, robots, movers repeated
  per client) and `transport` (~1.6 ms a client a tick). The next steps in the plans: a datagram every second tick
  with 2+ clients (mp-budget-rates / mp-gc-transport), then per-area sharing (mp-share-area phase 2).

Runs (git-ignored): `art-src/bench/bridge-load/mp-fixes-{off,on}-s{0,96}/`.

## `dg_stride` (a datagram every second tick with 2+ clients), same build, off against on

Same runs as above with both fixes on, `--rcon "/f3d-perf dg_stride off"` for off (`mp-stride-{off,on}-s{0,96}/`).

| Spread | Players | UPS off -> on | Bridge ms/tick off -> on | `transport` ms off -> on | datagrams a second a player |
|---|---|---|---|---|---|
| 0 tiles | 1 | 59.5 -> 60.0 | 8.3 -> 7.5 | 2.1 -> 1.9 | 58 -> 60 |
| 0 tiles | 2 | 41.5 -> 48.5 | 17.0 -> 10.5 | 3.8 -> 1.9 | 40 -> 25 |
| 0 tiles | 4 | 22.2 -> 28.7 | 33.3 -> 25.4 | 7.4 -> 3.9 | 22 -> 16 |
| 96 tiles | 1 | 60.0 -> 60.0 | 8.3 -> 8.4 | 1.9 -> 1.9 | 59 -> 60 |
| 96 tiles | 2 | 52.2 -> 59.3 | 10.5 -> 9.0 | 3.1 -> 1.9 | 50 -> 29 |
| 96 tiles | 4 | 30.3 -> 32.1 | 23.2 -> 22.8 | 6.2 -> 3.6 | 29 -> 16 |

- `transport` halves as planned (one datagram costs about 1.5-1.9 ms whatever its size); one player is unchanged.
- **2 players apart now hold about 60 UPS** (59.3), 2 in one spot 48.5.
- 4 players: 28.7 / 32.1 UPS, still far from 60; the rest is in [plan-4-players.md](plan-4-players.md).
- Request latency is not worse (hinfo p99 about the same, sub p99 within the noise). Not seen in a game window.

## Shared budget and rates (`mp.lua`), same build

Off = `--rcon` with `mp_rate_floor`, `mp_phase`, `mp_budget_split` and `mp_idle` all off; on = all four on (the
split's default then); "no split" = the split off, the rest on (`mp-budget-{off,on,nosplit}-<profile>-s<spread>/`).
UPS median / bridge ms a tick / new chunk (`sub`) p99 / hover reply (`hinfo`) p99, at 4 players:

| Run | Off | On (with split) | No split |
|---|---|---|---|
| average, one spot | 29.2 / 22.7 / 2.4 s / 306 ms | 33.1 / 21.8 / 17.2 s / 807 ms | 34.4 / 18.2 / 5.0 s / 202 ms |
| average, 96 apart | 26.3 / 27.3 / 3.6 s / 366 ms | 31.9 / 22.3 / 19.9 s / 646 ms | 27.9 / 27.9 / 13.0 s / 407 ms |
| idle, 96 apart | 28.8 / 23.6 | 44.5 / 14.9 | (not run) |

At 2 players idle: 44.0 -> 58.6 UPS. The 1-player rows (no multiplayer code runs) moved by up to 5 UPS and 3 ms
between runs: that is the noise here.

- **Idle players gain most**: 4 idle players 28.8 -> 44.5 UPS (level 3 after 30 s without input).
- **Active players gain about 4-6 UPS at 4** with the floor and turns.
- **The budget split slows new chunks and replies badly** (p99 17-20 s, hover 650-800 ms) for no clear UPS gain, so
  it is **off by default** now; the floor, turns and idle stay on. The "no split" 96-apart row's 13 s chunk p99 and
  27.9 UPS are within this run's noise of the "off" row but not obviously better: one more pair would tell.
- Still about 30-34 UPS for 4 active players; next in [plan-4-players.md](plan-4-players.md): the three shared small
  reads, relay mux, then per-area sharing.

## 32-tile belt item cap and level 3 at 4+ players (`mp_item_max`, `mp_rate_max 3`), same build

4 players, average profile, 90 s steps, each player sending a real client's belt distances (`--bfar 64,144,6000`:
Belt item distance 64, far icons 144). Off = `mp_item_max 0` and `mp_rate_max 2` (the round before); on = the new
defaults. Each pair run twice (`mp-cap-{off,on}-s{0,96}-r{1,2}/`).

| Spread | UPS off (run 1, 2) | UPS on (run 1, 2) | Bridge ms off -> on (means) | New chunk p99 off -> on | Hover p99 off -> on |
|---|---|---|---|---|---|
| 0 tiles | 23.6, 24.1 | 36.3, 32.7 | 31.0 -> 27.4 | 12-17 s -> 6.0 s | 390-580 -> 240-410 ms |
| 96 tiles | 26.8, 25.2 | 29.2, 38.7 | 38.4 -> 24.6 | 11-12 s -> 4.9-5.9 s | 456-475 -> 283-344 ms |

- **About +9 to +10 UPS at 4 players** (means 23.9 -> 34.5 in one spot, 26.0 -> 34.0 apart), new chunks about twice as
  fast and hover replies quicker (less traffic: 118 -> 80-101 KB/s a player).
- `belt_items` still moves a lot run to run (4.6 to 14.5 ms with the cap), so single runs stay noisy.
- Still not 60 with 4 active players (~33-35 UPS on this laptop).

## Far belt icons off (standing in for the desktop's change that stops reading distant belt items)

The cap-on setup above with `--bfar 64,0,6000` (far icons off), twice each (`mp-nofar-s{0,96}-r{1,2}/`):

| Spread | UPS (run 1, 2) | Bridge ms | Cap on with far icons (above) |
|---|---|---|---|
| 0 tiles | 33.1, 29.3 | 22.2, 38.6 | 36.3, 32.7 |
| 96 tiles | 34.4, 37.1 | 24.5, 25.8 | 29.2, 38.7 |

- **No change beyond the noise**: under the 32-tile cap the far icons were already cheap. What is left at 4 players
  is the near belt simulation each player still gets (`belt_items` 7-20 ms with `bs.load` / `bs.watch`), chunk
  snapshots (`world` 3-5.5), sending (3.3-4) and robots (~2).
