# Bridge load: heavy profile, binary, own server

Seed 1, 60 s a step after 15 s warm-up; knee: **1 players** (sub p99 31482.4 ms > 500)

| players | joined | UPS med / min | bridge ms/tick | hinfo p50/p99 | open p50/p99 | sub p50/p99 | map p50/p99 | build p50/p99 | KB/s in a player | pkts/s in | B/s out | waiting max | rate max | dg lost | NACKs | refused | starved |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| 1 | 1 | 59.7 / 44.9 | 9.136 | 67.8 / 133.6 | - | 3106.1 / 31482.4 | - | 40.1 / 59.7 | 166.61 | 57.3 | 1019.9 | 2 | 0 | 0 | 0 | 0 | 0 |
| 2 | 2 | 29.1 / 22.3 | 24.609 | 108.3 / 303.8 | - | 13961.1 / 62470.5 | 42.4 / 56.4 | 63.5 / 87.6 | 107.08 | 29.25 | 931.05 | 3 | 0 | 0 | 0 | 0 | 0 |
| 4 | 4 | 17.3 / 12.0 | 42.994 | 162.8 / 529.7 | - | 18193.7 / 68464.4 | 19.5 / 101.8 | 159.1 / 2053.9 | 63.66 | 17.1 | 866.5 | 4 | 0 | 0 | 0 | 0 | 0 |
| 8 | 8 | 8.0 / 5.8 | 100.596 | 294 / 840.8 | - | 28157.4 / 113920 | 30.2 / 179.5 | 319.1 / 320.7 | 36.49 | 8.14 | 848.99 | 4 | 0 | 0 | 0 | 0 | 0 |

Latency in ms (request to its answer, all players together). UPS from RCON's game.tick (or the messages' `k` against the mock); bridge ms/tick the sum of /f3d-profile's top-level module averages (poll, bridge, transport, gc, warm; the others run inside them); waiting = messages queued in the bridge for a client; rate = the bridge's slow-down level (0-3); dg lost = the bridge's datagrams no player got.

## 1 players
- bridge modules (ms a tick): bridge 6.39658, transport 1.90848, world 1.09793, robots 1.05335, rb.tick 1.0342, movers 0.805201
- work budget 300 units; queues at most: chunks 902, events 0, msearch 0, radars 0, roboports 0, map 29, reqs 0, techs 0, lod 0, gfx 0
- messages in a second (all players): rb 49.8, me 28.6, mv 28.6, dec 14.8, ents 14.4, chunk 14.1, chart 11.9, ih 10.1, bs 9.8, hp 5.7, st 4.1, cp 4
- problems: bridge said: Bridge error in puppet: LuaEntity API call when LuaEntity was invalid.; bridge said: Bridge error in puppet: LuaEntity API call when LuaEntity was invalid.; bridge said: Bridge error in puppet: LuaEntity API call when LuaEntity was invalid.

## 2 players
- bridge modules (ms a tick): bridge 18.6774, transport 3.52064, world 3.15007, inserters 2.46371, gc 2.34926, robots 2.2649
- work budget 300 units; queues at most: chunks 1398, events 0, msearch 0, radars 0, roboports 0, map 49, reqs 3, techs 0, lod 0, gfx 0
- messages in a second (all players): rb 49.9, chart 46.7, mv 29.2, me 29.2, ents 26.8, chunk 26.4, dec 11.3, bs 10.7, ih 9.7, hp 5.9, rc 4.9, st 4
- problems: bridge said: Bridge error in puppet: LuaEntity API call when LuaEntity was invalid.; bridge said: Bridge error in puppet: LuaEntity API call when LuaEntity was invalid.

## 4 players
- bridge modules (ms a tick): bridge 32.0276, transport 6.67177, robots 5.22503, world 5.15655, rb.tick 5.1471, gc 4.20617
- work budget 300 units; queues at most: chunks 1709, events 0, msearch 0, radars 0, roboports 0, map 847, reqs 4, techs 0, lod 0, gfx 0
- messages in a second (all players): rb 57.1, chart 44.6, me 34.4, mv 34.1, ents 24.5, chunk 24.1, bs 13.1, ih 11.3, hinfo 7.3, hp 6.9, rc 4.8, st 4.7
- unanswered: open 3
- problems: bridge said: Bridge error in puppet: LuaEntity API call when LuaEntity was invalid.; bridge said: Bridge error in puppet: LuaEntity API call when LuaEntity was invalid.

## 8 players
- bridge modules (ms a tick): bridge 76.962, world 14.0587, transport 12.6885, robots 12.2609, belt_items 12.171, rb.tick 12.1106
- work budget 300 units; queues at most: chunks 1983, events 0, msearch 0, radars 0, roboports 0, map 865, reqs 2, techs 0, lod 0, gfx 0
- messages in a second (all players): rb 52.7, chart 47.4, me 33.1, mv 32.9, ents 27.1, chunk 26, bs 13.6, hinfo 11.6, ih 10.9, pick 10.3, hp 6.4, rc 4.4
- problems: bridge said: Bridge error in puppet: LuaEntity API call when LuaEntity was invalid.
