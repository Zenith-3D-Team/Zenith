# Belt full-view simulation, W0: measured

W0 of the belt full-view simulation plan (`--belt-fullsim`, PROGRESS.md#belt-fullsim). These numbers replace the
plan's model numbers. Everything ran on the desktop, headless and muted, while the owner was using the PC:

- the mock's busy base, built in process (`tools/belt_ring_census.py --mock-busy`, no server);
- a copy of `Zenith Test.zip` on a scratch headless server (UDP 36540, game 36541, RCON 36542), with today's
  bridge (main);
- the client's C++ simulation (`BeltSimNative`), offline, on captured `bs` streams (`client/tests/belt_bs_perf.gd`)
  and on synthetic belts (`client/tests/belt_sim_bench.gd`).

Spots: the bus `-62,-26` (densest) and `-272,-16` (the undergrounds and quiet control), both from
`tools/belt_sim_spots.json`. "Lanes" are transport lines (a belt has 2, an underground 4, a splitter 8). The
census's line count matches the bridge's own `storage.f3d.bs.lanes` exactly at every radius (16,780 / 26,566 /
38,634 / 40,292 at 128 / 192 / 320 / 440), and it matches the plan's recorded 20,526 and 21,566 at 160. "Stacks"
are item entries on a line (`#line`); "items" counts every item in a stack (`get_item_count`). The simulation and
the plan's cap count stacks.

## 1. What a square holds (census)

`python tools/belt_ring_census.py --rcon-port 36542 --spot=-62,-26 --spot=-272,-16 --radius 640`. "Subscribed" =
the client's chunk disc at view 5 (97 chunks); a cone model (`--subs cone`, round(5 x 1.6) = 8 chunks ahead, a
2-chunk collar) is in the last column.

Bus `-62,-26`:

| radius | square chunks | lanes | stacks | items | subscribed lanes (disc) | subs share | lanes + stacks full / disc / cone |
|---|---|---|---|---|---|---|---|
| 128 | 81 | 16,780 | 61,004 | 190,132 | 16,780 | 100% | 78k / 78k / 47k |
| 160 | 121 | 20,526 | 73,354 | 218,772 | 20,204 | 98% | 94k / 93k / 48k |
| 192 | 169 | 26,566 | 95,200 | 279,274 | 21,634 | 81% | 122k / 99k / 52k |
| 320 | 441 | 38,634 | 134,881 | 357,164 | 21,634 | 56% | 174k / 99k / 53k |
| 440 | 784 | 40,292 | 140,643 | 372,733 | 21,634 | 54% | 181k / 99k / 53k |
| 640 | 1,681 | 45,970 | 163,110 | 406,039 | 21,634 | 47% | 209k / 99k / - |

Undergrounds `-272,-16`:

| radius | square chunks | lanes | stacks | items | subscribed lanes (disc) | subs share | lanes + stacks full / disc / cone |
|---|---|---|---|---|---|---|---|
| 128 | 81 | 18,838 | 66,354 | 141,610 | 18,838 | 100% | 85k / 85k / 61k |
| 160 | 121 | 21,566 | 76,276 | 171,573 | 21,560 | 100% | 98k / 98k / 61k |
| 192 | 169 | 24,494 | 86,820 | 205,376 | 22,754 | 93% | 111k / 103k / 61k |
| 320 | 441 | 36,172 | 129,083 | 329,850 | 22,754 | 63% | 165k / 103k / 61k |
| 440 | 841 | 41,722 | 146,809 | 374,912 | 22,754 | 55% | 189k / 103k / 61k |
| 640 | 1,681 | 45,556 | 161,430 | 404,359 | 22,754 | 50% | 207k / 103k / - |

Lanes by band (the plan's table), and the checks an update the band schedule would cost against band 0:

| band | tiles | every | lanes, bus | lanes, undergrounds |
|---|---|---|---|---|
| 0 | 0-64 | 1 | 8,364 | 9,998 |
| 1 | 64-112 | 2 | 6,422 | 7,208 |
| 2 | 112-160 | 4 | 5,740 | 4,360 |
| 3 | 160-208 | 8 | 8,728 | 4,424 |
| 4 | 208-256 | 16 | 6,262 | 4,192 |
| 5 | 256-304 | 32 | 2,598 | 3,994 |
| 6 | 304-352 | 64 | 1,658 | 4,376 |
| 7 | 352-400 | 128 | 440 | 2,494 |
| 8 | 400-448 | 256 | 96 | 686 |
| 9 | 448-640 | 512 | 5,662 | 3,824 |
| checks to 448 vs band 0 | | | banded 1.7x, unthinned 4.8x | banded 1.6x, unthinned 4.2x |

Mock busy base (12,000 empty belts plus the 40x30 belt field's 9,600 items, all within ~300 tiles):
26,400 lanes in all. Round `0,160`: 20,480 lanes at 128, 26,400 at 192 and beyond, 24,116 subscribed (91%).
Round `-3,0.5`: 9,568 at 128, 26,400 at 320, 14,868 subscribed (56%). Banded checks to 448 tiles: 2.5x / 2.4x
band 0's, unthinned 4.9x / 7.7x.

## 2. Today's bridge at larger squares (`belt_bench.py --bs --view 5`)

`--teleport=-62,-26 --cap 0` (no Belt updates cap: every lane in the square), 20 s measured after a 30-45 s
warm-up, JSON. `belt_items` is the bridge module that runs `belt_sim.lua` (ms a tick, `/f3d-status`).

| `--near` | lanes loaded | watched belts | first load s | load KB (lm / sl / pc) | `belt_items` ms/tick | bridge ms/tick | `bs` KB/s steady | UPS |
|---|---|---|---|---|---|---|---|---|
| 128 | 16,780 | 1,155 | 8.1 | 1,041 / 5,965 / 1,679 | 1.79 | 3.10 | 188 | 59.95 |
| 192 | 26,566 | 1,958 | 7.0 | 1,657 / 7,935 / 2,142 | 2.47 | 3.71 | 212 | 60.06 |
| 320 | 38,634 | 3,047 | 9.3 | 2,439 / 10,860 / 3,271 | 2.52 | 3.53 | 239 | 59.96 |
| 440 | 40,292 | 3,296 | 9.6 | 2,546 / 10,947 / 3,346 | 2.57 | 3.48 | 233 | 58.38 |

Steady updates a 6-tick update: `sl` 176 / 204 / 213 / 206 lanes, drift checks `pc` 131 / 172 / 250 / 262.

`--view 10` and `--near 640` were not run (kept light). Results: `art-src/bench/fullsim-w0/bench.jsonl`.

## 3. Save size

`/server-save` while a `bs` client was connected (bus spot): the bridge's `script.dat` was 9.29 MB (1.30 MB in the
zip) at 128 and 21.58 MB (2.94 MB in the zip) at 440, ~520 bytes a lane. The game's own data is unchanged.
**After the 440 client said `bye`, `storage.f3d.bs` still held all 40,292 lanes** (saved: 21.41 MB, no client
connected). Today's bridge keeps a gone client's belt state in the save until the next client replaces it.

## 4. The client's simulation (`BeltSimNative`, offline)

Captured `bs` streams from the runs above (whole run, first load included), `belt_bs_perf.gd`:

| stream | lanes | stacks | lines (asleep) | sim ms/tick | loads and checks | stepping | relink | job ms (lattice part) | changes / records a tick |
|---|---|---|---|---|---|---|---|---|---|
| 192 | 26,566 | 92,769 | 3,977 (84%) | 1.285 | 0.703 | 0.547 | 0.000 | 51.9 (27.4) | 3,088 / 1,977 |
| 440 | 40,292 | 137,309 | 5,956 (89%) | 1.570 | 0.776 | 0.748 | 0.010 | 74.5 (42.1) | 3,947 / 2,367 |

Synthetic loops and dead ends, stepping only (`belt_sim_bench.gd --items=N --ticks=600`): 40,000 items / 14,268
lanes 0.043 ms a tick; 140,000 / 49,242 0.157 ms; 400,000 / 138,374 0.486 ms (p99 0.90); one-shot build of
138,374 lanes 1.5 s.

## 5. Model against measured

| plan's figure (model or recorded) | measured | note |
|---|---|---|
| 756 chunks in the 440 square, 4-6x more than drawn | 784 / 841 chunks (bus / undergrounds); 97 subscribed at view 5 (disc), 91 (cone): 8-9x | the square is even more over-wide than modelled |
| subscribed at view 5: 25,000-40,000 lanes, 130,000-200,000 items | 21,634-22,754 lanes, 77,000-81,000 stacks (232,000 / 185,000 items) at any radius past 192 | at the bottom of the model; the cone model halves it again (10,000-13,500 lanes) |
| full 440 square | 40,292-41,722 lanes, 141,000-147,000 stacks | about 2x the subscribed part |
| banded checks: 4.1x band 0 vs 49x unthinned (uniform) | 1.6-1.7x vs 4.2-4.8x (448 tiles, real distribution) | a real base thins out past 250 tiles: far bands are smaller than "uniform", the curve buys less than modelled, and costs less |
| 448-tile square costs the bridge about an unthinned 130-150-tile square | unthinned today: 440 costs 2.57 ms vs 1.79 at 128 (1.43x), 1.04x of 192 | `belt_items` grows far slower than lanes (2.4x lanes, 1.43x ms): standing far lanes are already cheap; T1's gate (<= 1.3x of 128) needs the bands, not much more |
| `bs` KB/s: T1 gate <= 1.3x of 160 | 440 uncapped 233 KB/s; 128 188, 192 212 | already within 1.3x of 192 unbanded; bands cut the far drift checks (`pc` 64 of 233 KB/s steady at 440) |
| first load 8.9 s at 160; far part 10-45 s at view 5 | 7.0-9.6 s for the whole square, 128-440, on an idle server (first load not the bottleneck today) | the far part is cheap idle; the plan's `LOAD_MIN` background pace will stretch it, not the square |
| `BeltSimNative` 4-13 us per 1,000 items a tick; view 5 0.6-2.6 ms | real stream 1.29 ms (119k lanes+stacks) -> 1.57 ms (177k); marginal ~5 us per 1,000 lanes+stacks; synthetic stepping 1.1-1.2 us per 1,000 items | inside the model; loads and checks are half of it, the job's drawing (lattice) grows with the sim: the draw window is needed |
| relinks re-sort all lanes per add (main risk) | 0.010 ms a tick averaged over the 440 stream; 1.5 s one-shot build at 138k lanes | not seen as a cost in a stream that loads once; risk stays for walking (far chunks arriving one by one) |
| `storage` per client grows the save | +12.3 MB `script.dat` (+1.6 MB zipped) from 128 to 440; kept after the client leaves | ~520 bytes a lane, per client |

## 6. Recommended `fs_cap`

**200,000 lanes + stacks.** Zenith Test's full 440 square measured 181,000-189,000, its 640 square 207,000-209,000;
the subscribed part at view 5 is 99,000-103,000 at any radius. With W3's subscribed-only far loading, 200,000
holds everything a view-5 client subscribes on this save with room for the drift between visits, and a full 440
square fits whole even before W3. At the measured ~5 us per 1,000 units on the client (1.57 ms at 177,000),
200,000 is about 1.7 ms a tick, at the governor's 1.5 ms target, so the client governor (W4) only trims it on a
busy base. The plan's 250,000 would be ~1.9 ms on the client and ~25% more `script.dat` per client than 200,000; a
megabase (5-10x Zenith Test) hits the cap either way. Slider range 50,000-400,000.

## 7. For the Second PC (heavier runs, not run here)

- `belt_bench.py --bs --view 10` at `--near` 128, 192, 320, 440, 640, both spots, and `--near 640` at view 5.
- `Megabase in 2.0.zip` (162 MB): census and `belt_bench` at 440 / 640: the cap's real test.
- `belt_bench.py --trace` for per-tick p99 of `belt_items` at 440 (not only averages), and with 2-4 clients
  (`tools/bench/bridge_load.py`) for the per-client save growth.
- Walking streams (`walk.py`/`belt_walk_check.py`) captured at 192 and 440 through `belt_bs_perf.gd`: relinks
  when far chunks arrive one by one, which a standing capture doesn't show.
- `belt_sim_bench.gd --rec <record.py json> --tile 1..16` on a recording of the bus spot (record.py needs a
  longer server session).

## Reproduce

```
python tools/belt_ring_census.py --mock-busy --spot=0,160 --spot=-3,0.5
python tools/belt_ring_census.py --rcon-port 36542 --password-file server/data/rcon-password.txt \
    --spot=-62,-26 --spot=-272,-16 --radius 640 --dump census.json
python tools/belt_ring_census.py --from census.json --spot=-62,-26 --subs cone
python tools/belt_bench.py --udp-port 36540 --rcon-port 36542 --teleport=-62,-26 --bs --view 5 --near 440 \
    --cap 0 --warmup 45 --seconds 20 --capture bs-440.jsonl
godot --headless --audio-driver Dummy --path client --log-file <run>/perf.log -s res://tests/belt_bs_perf.gd -- --stream=bs-440.jsonl
```

Raw results (git-ignored): `art-src/bench/fullsim-w0/`.
