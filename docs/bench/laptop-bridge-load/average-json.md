# Bridge load: average profile, JSON, own server

Seed 1, 60 s a step after 15 s warm-up; knee: **1 players** (sub p99 1003.1 ms > 500)

| players | joined | UPS med / min | bridge ms/tick | hinfo p50/p99 | open p50/p99 | sub p50/p99 | map p50/p99 | build p50/p99 | KB/s in a player | pkts/s in | B/s out | waiting max | rate max | dg lost | NACKs | refused | starved |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| 1 | 1 | 60.0 / 55.2 | 13.384 | 39.3 / 80.7 | - | 252.7 / 1003.1 | - | 32.3 / 35.6 | 115.79 | 59.7 | 562.3 | 2 | 0 | 0 | 0 | 0 | 0 |
| 2 | 2 | 40.1 / 32.6 | 29.224 | 58.2 / 112.7 | 46.3 / 56.9 | 546.3 / 1362.1 | 51.1 / 1567.1 | 45.2 / 54.9 | 43.34 | 40.3 | 495.25 | 2 | 0 | 0 | 0 | 0 | 0 |
| 4 | 4 | 22.4 / 18.6 | 72.965 | 105.3 / 271.1 | 117.4 / 231.1 | 890.3 / 4124.5 | 137 / 137 | 99.4 / 181.5 | 46.08 | 22.4 | 547.7 | 3 | 0 | 0 | 0 | 0 | 0 |
| 8 | 8 | 9.5 / 7.5 | 132.221 | 244.7 / 753.3 | 191.9 / 436.1 | 6777.4 / 31029.4 | 181.6 / 1317.9 | 204.4 / 380.3 | 33.33 | 9.72 | 488.74 | 3 | 0 | 0 | 0 | 0 | 0 |
| 9 | 8 | 11.2 / 8.0 | 190.052 | 222.8 / 476.6 | 170.6 / 283.9 | 3457.3 / 20778.5 | 29.2 / 29.2 | 212.5 / 337.6 | 31.95 | 11.01 | 502.82 | 5 | 0 | 0 | 0 | 1 | 0 |

Latency in ms (request to its answer, all players together). UPS from RCON's game.tick (or the messages' `k` against the mock); bridge ms/tick the sum of /f3d-profile's module averages; waiting = messages queued in the bridge for a client; rate = the bridge's slow-down level (0-3); dg lost = the bridge's datagrams no player got.

## 1 players
- bridge modules (ms a tick): bridge 4.77813, transport 1.95731, belt_items 0.722138, world 0.62633, movers 0.538637, gc 0.439278
- work budget 300 units; queues at most: chunks 22, events 0, msearch 0, radars 0, roboports 0, map 0, reqs 0, techs 0, lod 0, gfx 0
- messages in a second (all players): rb 31.2, me 29.9, mv 29.8, bs 10.3, ih 10.1, ents 6.4, chart 6.2, hp 6, st 3.9, chunk 3.8, dec 3.8, rc 3.2
- problems: bridge said: Bridge error in puppet: LuaEntity API call when LuaEntity was invalid.

## 2 players
- bridge modules (ms a tick): bridge 10.6138, inserters 3.48096, transport 3.21712, gc 1.39599, map 1.23415, belt_items 1.02751
- work budget 300 units; queues at most: chunks 5, events 0, msearch 0, radars 0, roboports 0, map 676, reqs 0, techs 0, lod 0, gfx 0
- messages in a second (all players): chart 61.9, rb 54, mv 40.3, me 40.3, bs 13.6, ih 13.4, hp 8.1, st 5.4, rc 4.8, gi 2.5, tr 2.4, hinfo 2
- problems: bridge said: Bridge error in puppet: LuaEntity API call when LuaEntity was invalid.

## 4 players
- bridge modules (ms a tick): bridge 29.0339, inserters 9.57831, transport 6.4197, belt_items 4.43106, world 3.5069, movers 2.01157
- work budget 300 units; queues at most: chunks 26, events 0, msearch 0, radars 0, roboports 0, reqs 0, techs 0, lod 0, gfx 0, map 895
- messages in a second (all players): rb 54.4, me 44.9, mv 44.8, chart 35.8, bs 15.5, ih 14.9, ents 11.8, hp 8.9, chunk 6.3, st 6, rc 5.7, hinfo 5.1
- problems: bridge said: Bridge error in puppet: LuaEntity API call when LuaEntity was invalid.

## 8 players
- bridge modules (ms a tick): bridge 52.7154, inserters 13.2049, belt_items 10.4943, transport 10.0756, world 8.81112, bs.load 4.19494
- work budget 300 units; queues at most: chunks 17, events 0, msearch 0, radars 0, roboports 0, map 25, reqs 1, techs 0, lod 0, gfx 0
- messages in a second (all players): rb 56.5, chart 49, me 39.4, mv 38.9, ents 16.5, bs 16.2, ih 13.1, hinfo 9.9, dec 9.4, chunk 8.5, hp 7.7, rc 6.1
- problems: bridge said: Bridge error in puppet: LuaEntity API call when LuaEntity was invalid.

## 9 players
- bridge modules (ms a tick): bridge 73.6014, belt_items 19.2575, inserters 15.8321, transport 13.1629, world 12.1062, bs.load 6.85597
- work budget 300 units; queues at most: chunks 9, events 0, msearch 0, radars 0, roboports 0, map 919, reqs 1, techs 0, lod 0, gfx 0
- messages in a second (all players): rb 65.4, chart 49.1, me 44.5, mv 44.3, ents 17.1, bs 16.6, ih 14.7, hinfo 10.8, dec 10, chunk 9.9, hp 8.8, st 5.8
- unanswered: open 2
- never welcomed (past the bridge's 8?): players [8]
- problems: bridge said: Bridge error in puppet: LuaEntity API call when LuaEntity was invalid.
