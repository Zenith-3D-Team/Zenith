# Bridge load: average profile, binary, own server

Seed 1, 60 s a step after 15 s warm-up; knee: **1 players** (sub p99 1208.6 ms > 500)

| players | joined | UPS med / min | bridge ms/tick | hinfo p50/p99 | open p50/p99 | sub p50/p99 | map p50/p99 | build p50/p99 | KB/s in a player | pkts/s in | B/s out | waiting max | rate max | dg lost | NACKs | refused | starved |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| 1 | 1 | 60.0 / 43.4 | 14.823 | 41.2 / 381.6 | - | 371.7 / 1208.6 | - | 36.6 / 54.3 | 127.98 | 58.0 | 519.0 | 0 | 0 | 0 | 0 | 0 | 0 |
| 2 | 2 | 37.6 / 30.4 | 38.367 | 66 / 320.6 | 69.8 / 80.6 | 672.2 / 1507.4 | 67.5 / 1543.2 | 36.4 / 36.4 | 57.34 | 37.3 | 471.4 | 2 | 0 | 0 | 0 | 0 | 0 |
| 4 | 4 | 24.6 / 21.6 | 66.378 | 105.2 / 218.3 | - | 821 / 5882.6 | 144.8 / 144.8 | 74 / 147 | 50.56 | 24.9 | 543.7 | 2 | 0 | 0 | 0 | 0 | 0 |
| 8 | 8 | 9.7 / 7.7 | 167.012 | 231 / 699 | 216.7 / 379.8 | 4243 / 26974.8 | 87.8 / 174.3 | 175.1 / 447.5 | 32.83 | 10.38 | 518.84 | 3 | 0 | 0 | 0 | 0 | 0 |
| 9 | 8 | 10.9 / 8.6 | 159.305 | 222.9 / 503.1 | 281.2 / 406.1 | 4201 / 23710.7 | 163.9 / 163.9 | 228.8 / 355.5 | 28.5 | 11.11 | 501.3 | 5 | 0 | 0 | 1 | 1 | 0 |

Latency in ms (request to its answer, all players together). UPS from RCON's game.tick (or the messages' `k` against the mock); bridge ms/tick the sum of /f3d-profile's module averages; waiting = messages queued in the bridge for a client; rate = the bridge's slow-down level (0-3); dg lost = the bridge's datagrams no player got.

## 1 players
- bridge modules (ms a tick): bridge 5.01799, transport 1.89587, belt_items 0.99288, robots 0.859551, rb.tick 0.840178, gc 0.636537
- work budget 300 units; queues at most: chunks 9, events 0, msearch 0, radars 0, roboports 0, reqs 0, techs 0, lod 0, gfx 0, map 0
- messages in a second (all players): rb 47, me 29, mv 29, bs 11.1, ih 10.1, chart 5.9, hp 5.8, rc 5, ents 4, st 3.8, chunk 3.7, dec 3.5
- problems: bridge said: Bridge error in puppet: LuaEntity API call when LuaEntity was invalid.

## 2 players
- bridge modules (ms a tick): bridge 14.8699, inserters 4.15607, transport 3.37632, map 2.14073, belt_items 1.95708, map.strip 1.68343
- work budget 300 units; queues at most: chunks 10, events 0, msearch 0, radars 0, roboports 0, map 775, reqs 0, techs 0, lod 0, gfx 0
- messages in a second (all players): rb 60.6, chart 55.8, mv 37.3, me 37.3, bs 12.8, ih 12.4, hp 7.4, rc 6, st 5, cp 3, gi 2.3, tr 2.1

## 4 players
- bridge modules (ms a tick): bridge 25.8125, inserters 9.16498, transport 6.34231, belt_items 4.46279, world 2.19167, robots 1.89392
- work budget 300 units; queues at most: chunks 17, events 0, msearch 0, radars 0, roboports 0, map 912, reqs 0, techs 0, lod 0, gfx 0
- messages in a second (all players): rb 64.4, me 50.2, mv 49.9, chart 35.8, bs 17.6, ih 16.6, hp 10, ents 7.9, rc 7.8, chunk 7.6, st 6.6, dec 5.3
- unanswered: open 1
- problems: bridge said: Bridge error in puppet: LuaEntity API call when LuaEntity was invalid.

## 8 players
- bridge modules (ms a tick): bridge 64.8406, belt_items 16.1543, inserters 13.3485, transport 13.1226, world 11.5089, bs.load 6.57714
- work budget 300 units; queues at most: chunks 17, events 0, msearch 0, radars 0, roboports 0, map 22, reqs 0, techs 0, lod 0, gfx 0
- messages in a second (all players): chart 52.5, rb 52.3, me 41.9, mv 41.3, bs 17.9, ih 13.7, dec 11.4, hinfo 9.8, ents 9.4, chunk 8.9, hp 8.3, rc 6.4
- unanswered: minimap 1
- problems: bridge said: Bridge error in puppet: LuaEntity API call when LuaEntity was invalid.

## 9 players
- bridge modules (ms a tick): bridge 61.7042, inserters 13.7166, transport 13.6235, belt_items 13.4549, world 9.20744, robots 4.53731
- work budget 300 units; queues at most: chunks 17, events 0, msearch 0, radars 0, roboports 0, map 1000, reqs 0, techs 0, lod 0, gfx 0
- messages in a second (all players): rb 56.2, chart 47.1, mv 44.6, me 42.3, bs 17, ih 14.9, hinfo 11.5, ents 10.1, chunk 9.5, dec 9.4, hp 8.9, rc 6.4
- unanswered: open 2, minimap 3
- never welcomed (past the bridge's 8?): players [8]
- problems: bridge said: Bridge error in puppet: LuaEntity API call when LuaEntity was invalid.
