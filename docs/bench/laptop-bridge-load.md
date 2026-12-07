# Multiplayer bridge load on the laptop (first real-Factorio runs)

`tools/bench/bridge_load.py` at main a5f385cc, headless Factorio 2.1.24 (Space Age) with the bridge, on a copy of
the Zenith Test save, simulated players joined round the first character. The laptop: a 12-core mobile CPU (AMD,
Zen 5 laptop part), on mains power but on its quiet power plan, which holds the clocks down; Factorio and the bridge
run on one core, so the UPS figures are lower than this CPU on a performance plan would give. The four runs are in
[laptop-bridge-load/](laptop-bridge-load/) (each tool's `summary.md` as written).

**Read the "bridge ms/tick" column of those summaries as about twice the real figure.** The tool added every
`/f3d-profile` module, but the `bridge` module's timer wraps the per-client steps (inserters, belt_items, world, ...),
which are timed too, so they counted twice. Fixed on this branch (the total is now the top-level modules: poll,
bridge, transport, gc, warm; `bridge_ms_flat_sum` keeps the old sum, and `summary.json` keeps every module). The
corrected totals below are bridge + transport + gc from each step's top modules (poll not always listed, so a
little low).

## Results

| Run | Players | UPS (median) | Bridge ms/tick (corrected) | sub p50 / p99 ms | hinfo p99 ms | KB/s in a player |
|---|---|---|---|---|---|---|
| average, JSON | 1 / 2 / 4 / 8 / 9 | 60.0 / 40.1 / 22.4 / 9.5 / 11.2 | 7 / 15 / 36 / 63 / 87 | 253/1003, 546/1362, 890/4125, 6777/31029, 3457/20779 | 81 / 113 / 271 / 753 / 477 | 116 / 43 / 46 / 33 / 32 |
| average, binary | 1 / 2 / 4 / 8 / 9 | 60.0 / 37.6 / 24.6 / 9.7 / 10.9 | 8 / 18 / 32 / 78 / 75 | p99 1209 / 1507 / 5883 / 26975 / 23711 | 382 / 321 / 218 / 699 / 503 | 128 / 57 / 51 / 33 / 29 |
| idle, JSON | 1 / 2 / 4 / 8 | 60.0 / 39.4 / 24.6 / 13.2 | 7 / 17 / 32 / 63 | (none until 8: p99 27204) | - | 186 / 55 / 38 / 22 |
| heavy, binary | 1 / 2 / 4 / 8 | 59.7 / 29.1 / 17.3 / 8.0 | 8 / 24 / 43 / 90 | p99 31482 / 62471 / 68464 / 113920 | 134 / 304 / 530 / 841 | 167 / 107 / 64 / 36 |

- **Knee: 1 player** in every run but idle (2 players, UPS 39.4). With one player the UPS holds at 60 but a newly
  subscribed chunk's p99 is already 1-1.2 s (average) and 31 s (heavy: its 14-chunk view moving at 40 tiles/s
  queues 900-2000 chunks); from 2 players the game itself drops under 60 UPS.
- **The ninth player is refused** as designed (never welcomed in 20 s), and its step's figures match the eight's.
- **No losses**: 0 datagrams lost, 0 NACKs; the bridge's rate level stays 0 and its outbox per client at most 2-5.
  The slow chunks are the bridge's own queues and the falling UPS, not the network.

## What the bridge spends its time on

The cost grows with the number of clients, nearly in a straight line, **even for idle players**: about 7-8 ms a tick
per client in every profile (idle 7 / 17 / 32 / 63 ms at 1 / 2 / 4 / 8). A standing client costs as much as a busy
one, so it is the per-client serving, not the requests:

- `bridge` (the per-client serve loop) is 70-85% of the time: idle 5.1 -> 12.0 -> 25.1 -> 50.9 ms.
- Inside it, `inserters` grows fastest (idle 4.1 -> 9.8 -> 18.9 ms at 2 / 4 / 8), then `belt_items` (1.4 -> 8.1),
  `world`, `robots` / `rb.tick` (heavy: 1 -> 12 ms at 8), `movers`, `bs.load`.
- `transport` (sending) grows from 1.9 to 12-13 ms at 8, `gc` from 0.4 to 2-4 ms; the map strips (`map`,
  `map.strip`, map queue up to ~1000) show while players use the map view.
- The players start round the first character, 96 tiles out (`--spread`), so each watches its own part of the base,
  with some overlap. A standing client costs as much as a moving one, so the cost is serving the area each client
  watches (its inserters, belts and robots every tick), not its requests; work shared where clients' views overlap
  would help, and a run with `--spread 0` would show how much of the cost is repeated.

JSON against binary changes little here (the bridge's time is in serving, not encoding).

## Problems seen

- Every run logs `Bridge error in puppet: LuaEntity API call when LuaEntity was invalid.` at most steps (1-3 a
  step); not looked into (it may come from the tool's RCON teleport of the joined characters).
- The tool's bridge total double-counted nested modules (fixed, above). Nothing else needed changing: the server's
  start and stop, the save copy, the teleport and the RCON parsing all worked against real Factorio.

## Not covered

A bigger base (the knee is at 1-2 players, so not needed for this question); the laptop on its performance plan.
