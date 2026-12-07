# Bridge load: idle profile, JSON, own server

Seed 1, 60 s a step after 15 s warm-up; knee: **2 players** (UPS 39.4 < 59)

| players | joined | UPS med / min | bridge ms/tick | hinfo p50/p99 | open p50/p99 | sub p50/p99 | map p50/p99 | build p50/p99 | KB/s in a player | pkts/s in | B/s out | waiting max | rate max | dg lost | NACKs | refused | starved |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| 1 | 1 | 60.0 / 57.2 | 7.561 | - | - | - | - | - | 186.2 | 59.8 | 211.6 | 0 | 0 | 0 | 0 | 0 | 0 |
| 2 | 2 | 39.4 / 27.5 | 17.082 | - | - | - | - | - | 55.31 | 38.6 | 212.8 | 0 | 0 | 0 | 0 | 0 | 0 |
| 4 | 4 | 24.6 / 20.4 | 31.783 | - | - | - | - | - | 38.47 | 25.1 | 214.0 | 0 | 0 | 0 | 0 | 0 | 0 |
| 8 | 8 | 13.2 / 11.0 | 63.433 | - | - | 22289.8 / 27203.8 | - | - | 21.75 | 13.3 | 216.03 | 2 | 0 | 0 | 0 | 0 | 0 |

Latency in ms (request to its answer, all players together). UPS from RCON's game.tick (or the messages' `k` against the mock); bridge ms/tick the sum of /f3d-profile's top-level module averages (poll, bridge, transport, gc, warm; the others run inside them); waiting = messages queued in the bridge for a client; rate = the bridge's slow-down level (0-3); dg lost = the bridge's datagrams no player got.

## 1 players
- bridge modules (ms a tick): bridge 5.09665, transport 1.90728, belt_items 1.39907, robots 0.857508, rb.tick 0.837796, bs.watch 0.733043
- work budget 300 units; queues at most: chunks 0, events 0, msearch 0, radars 0, roboports 0, reqs 0, techs 0, lod 0, gfx 0, map 0
- messages in a second (all players): rb 55.8, mv 29.9, me 29.9, ih 19.9, bs 10, chart 6.2, hp 6, rc 6, st 4, cp 2.7, slots 2, tr 1.5

## 2 players
- bridge modules (ms a tick): bridge 12.0093, inserters 4.1448, transport 3.61656, belt_items 2.01934, gc 1.40827, robots 1.21781
- work budget 300 units; queues at most: chunks 0, events 0, msearch 0, radars 0, roboports 0, map 12, reqs 0, techs 0, lod 0, gfx 0
- messages in a second (all players): rb 60.3, me 38.6, mv 38.6, ih 12.9, bs 12.9, chart 12.5, hp 7.7, rc 7.3, st 5.1, cp 3.2, tr 2.3, gi 2.3

## 4 players
- bridge modules (ms a tick): bridge 25.1173, inserters 9.79325, transport 6.59993, belt_items 4.85569, bs.watch 2.24997, movers 2.16316
- work budget 300 units; queues at most: chunks 0, events 0, msearch 0, radars 0, roboports 0, map 20, reqs 0, techs 0, lod 0, gfx 0
- messages in a second (all players): rb 73.6, mv 50.3, me 50.3, chart 24.8, bs 16.8, ih 16.7, hp 10.1, rc 9.4, st 6.7, gi 3.1, tr 2.3, al 1.7

## 8 players
- bridge modules (ms a tick): bridge 50.9232, inserters 18.8754, transport 12.4261, belt_items 8.11825, world 4.17455, robots 3.91751
- work budget 300 units; queues at most: chunks 0, events 0, msearch 0, radars 0, roboports 0, map 23, reqs 0, techs 0, lod 0, gfx 0
- messages in a second (all players): rb 71.7, me 53.3, mv 53.3, chart 49.9, ih 17.9, bs 17.8, hp 10.7, rc 9.8, st 6.9, dec 5.4, gi 3.6, tr 3.2
