# Laptop frame rate: 0.3.0 against current main (why the laptop no longer shows what it did)

The owner's question after the governor's single-player test (20-27 FPS, 15-42 UPS in the Zenith Test world on
High/Ultra): this laptop ran 60 UPS and 60 FPS; what happened? Laptop: 12-core mobile CPU, laptop RTX 5060, panel
2880x1800, on mains, performance plan, idle apart from each run. "Current" = main 983c8144 with the bridge-only
governor work (mp/fixes); "0.3.0" = `4a7a77e9e`, the commit the packaged 0.3.0-dev zip was built from.

## The game's own quick test (`--perf-test=quick`: its own small base, High, full screen at 2880x1800)

| Build | Standing: FPS (frame / GPU / process p50) | Running laps | UPS | Bridge ms a tick |
|---|---|---|---|---|
| 0.3.0, packaged zip | 42 (23.7 / 22.6 / 7.4 ms) | 46 (21.7 / 18.6 / 13.9) | 57.9, 57.2 | 4.8, 6.0 |
| 0.3.0, from source | 44 (22.9 / 22.5 / 10.5 ms) | 47 (21.2 / 19.7 / 12.9) | 58.8, 59.1 | 5.2, 4.2 |
| current, from source | 30 (32.8 / 32.1 / 16.9 ms) | 34 (29.3 / 27.2 / 18.0) | 59.9, 58.0 | 4.0, 5.2 |

- Running from source costs nothing here (the first two rows match): the test is GPU-bound at this resolution.
- Current is about 30% slower: GPU p50 +43% with the same primitives (1.27M). **Likely cause, not yet proven:** the
  test pins `render_scale` 1.0 but leaves `upscaler` and `distant_horizon` to the defaults, which changed after
  0.3.0 (fsr1 -> fsr2, 0 -> 96). So on current it runs FSR 2.2 at the full 2880x1800 plus Distant Horizon, which no
  player's defaults give (0.8 with FSR 2.2). The test should pin both; until then its numbers do not compare across
  0.3.0 -> 0.3.1.
- The game's speed is fine in this test: 57-60 UPS, bridge 4-6 ms.
- (A first run of this test was spoiled by a multiplayer benchmark still running beside it and was thrown away.)

## The Zenith Test world (`run_matrix`, High, Factorio look, standing, native 2880x1800, the same settings file)

**Caution (the desktop's finding after this table was made; not yet checked on the laptop):** the Zenith Test save
leaves its player in the remote view of a space platform, and `run_matrix` names no surface, so these runs, and
every Zenith Test number from `run_matrix` on any PC, measure the platform from above (an orthographic view), not
the Nauvis base in the play view. And the 0.3.0 row here drew nothing of the world (its log: 0 near chunks in view;
282 draw calls): on the desktop 0.3.0 draws 3.65M primitives and main 4.85M on the same save and settings, so the
real gap is +31%, from one intended change (the orthographic shadow fix, `--ortho-shadows=old` undoes it), which
affects orthographic views only. The "15 times" below is wrong; the Distant Horizon row still stands as measured.

| Build | FPS | frame p50 | GPU p50 | process p50 | draw calls | primitives | UPS | bridge ms |
|---|---|---|---|---|---|---|---|---|
| 0.3.0 from source | 36.1 | 27.7 | 8.3 | 23.6 | 282 | 324k | 30.0 | 20.3 |
| current | 22.6 | 44.3 | 13.3 | 26.7 | 890 | 4.95M | 28.7 | 17.6 |
| current, shadows group old/off | 23.9 | 41.8 | 13.5 | 25.7 | 929 | 4.82M | 33.1 | 15.5 |
| current, zoom LOD and fade off | 23.3 | 42.9 | 13.9 | 26.5 | 964 | 4.80M | 32.4 | 16.0 |
| current, `--distant-horizon=off` | 29.3 | 34.2 | 14.4 | 22.6 | 949 | 4.88M | 36.4 | 13.4 |
| current, `--item-glass=old` | 23.4 | 42.8 | 13.7 | 26.2 | 944 | 4.79M | 31.3 | 16.6 |
| current, `--msaa-with-smaa=off` | 24.0 | 41.7 | 14.1 | 25.5 | 1012 | 5.39M | 31.4 | 16.2 |

- **With the same settings file current draws 15 times the primitives of 0.3.0 and three times the draw calls**, and
  is 37% slower (36 -> 23 FPS). None of the switches tried changes that count. Not explained yet; the counts do not
  depend on the PC, so the desktop is bisecting on them.
- **Distant Horizon is the one switch that pays**: off, +6.7 FPS, and on the game's side -4.2 ms of bridge time a
  tick and +7.7 UPS. Its bridge work (the `lod` queue) is paced by the work budget, which the governor's next step
  puts on its ladder.
- In this world the frame is the client's own work, not the GPU (13 ms of a 44 ms frame), and the game itself is
  far under 60 UPS with Hold 60 UPS off at High (bridge 17-20 ms a tick): this standard test has never shown 60/60
  on this laptop (a week before, packaged 0.3.0: 28-35 FPS, 18-28 UPS on High/Ultra).
- Single runs; differences of 1 FPS between the switch rows are noise.

## The second PC against the laptop (same branch, same save, same scene)

The second PC (4 cores, a 2016-era mid-range GPU, 1920x1080, client from source, mp/fixes 85d3d7a0) ran the quick test
and the single-player matrix. It is the weaker PC and it shows the better numbers:

| Test | Second PC | Laptop |
|---|---|---|
| Quick test, High (standing / running) | 72 / 77 FPS, 60.0 UPS, bridge 1.9 / 3.0 ms | 30 / 34 FPS at 2880x1800, 58-60 UPS, bridge 4.0 / 5.2 ms |
| Zenith Test, High standing, no Hold | 35.2 FPS, 56.3 UPS, bridge 9.8 ms | 22.7 FPS, 31.1 UPS, bridge 16.2 ms |
| Zenith Test, Ultra standing, no Hold | 32.0 FPS, 49.4 UPS, bridge 13.0 ms | 23.2 FPS, 21.3 UPS, bridge 28.3 ms |
| Zenith Test, High standing, Hold 60 UPS (client / bridge governor) | 59.4, 56.7 / 59.1, 59.5 UPS | 42.9, 40.2 / 40.3, 36.9 UPS |
| Zenith Test, Ultra standing, Hold 60 UPS (client / bridge governor) | 50.9, 50.1 / 50.5, 49.5 UPS | about 27 / about 27 UPS |

- The two governors show no clear difference on the second PC either (single-player; the bridge governor is off for
  one player from `2999209b`).
- Factorio alone on the laptop's Zenith Test save (`--benchmark`, 1500 ticks, the bridge mod loaded, no client,
  started hidden as `run_matrix` starts it): 4.8 ms a tick; pinned to the 8 slower cores 5.5 ms, to the 4 faster ones
  5.0 ms. (First read as "the CPU is not the cause"; wrong, see the finding below: the second PC does the same in
  3.1 ms, and fast and slow cores being 10% apart is itself the sign that neither is boosting.)
- **Same save, same scene.** The second PC's save is 36,296,840 bytes like the laptop's, and its High standing runs
  draw 1150-1210 calls and 5.6-6.0M primitives (laptop 890-1100 and 4.7-5.5M): the Nauvis base, on both. Its client's
  own work is 14-17 ms a frame against the laptop's 25-30 ms.
- **Headless too** (`bridge_load.py`, binary, governor and static limits off, no Godot): 2 players 60.0 UPS and 9.9 ms
  of bridge a tick on the second PC against 42.6 UPS and 17.2 ms on the laptop; 4 players 46.0 UPS and 16.2 ms
  against 26.5 UPS and 27.8 ms. The bridge's work in a second is the same at 4 players (about 740 ms on both), so the
  laptop loses about 5 ms more a tick outside what the bridge's profile counts. With the 13-step governor the second
  PC holds a median of 60.0 UPS at 4 players (bridge 10.1 ms, pressure at its last step).
- **The same three timings on both PCs** (the second PC runs Windows Defender only):

| Timing | Second PC | Laptop | Laptop / second PC |
|---|---|---|---|
| Factorio alone on the save, ms a tick (avg / min) | 3.14 / 2.50 | 4.78 / 3.22 | 1.5x |
| A plain program's localhost UDP send, us (200 / 1400 / 8000 / 60000 bytes, median) | 11.0 / 11.6 / 12.3 / 19.3 | 18.4 / 17.6 / 25.7 / 32.2 | 1.5-2.1x |
| The game's `helpers.send_udp`, us a call (200 / 1400 bytes) | 648 / 671 | 1180-1330 / 1265-1340 | 1.8-2.0x |

  `send_udp` costs the same whatever the size on both PCs, and 35-60 times a plain send: the cost is the game's own
  (and why `dg_stride` and the relay mux pay), not the laptop's. (On the second PC 2000 sends of 60000 bytes in one
  command ended the server without a log line; the laptop survived it. The bridge never sends that much in a tick;
  not looked into.)

## Finding: the laptop's CPU is held at its 2.0 GHz base speed (it does not boost)

Everything is 1.5-2 times slower on the laptop than on the older 4-core PC, the game alone included, so the cause is
the laptop, not Zenith, the bridge or the security suite's network filter. Read-only checks on the laptop (nothing
changed):

- Windows' own counters under a one-thread load: the busy cores sit at 101% "processor performance" of the 2000 MHz
  nominal speed, where the cores report they can reach 257-273% (the 4 fast ones, about 5.1-5.5 GHz) and 164% (the 8
  slower ones, 3.3 GHz).
- One thread's measured speed fits 2 GHz, not 5: SHA-256 0.98 GB/s (about 2.5-3 expected at full speed), MD5
  0.42 GB/s, a 5M-step Python loop 0.28-0.59 s.
- The fast and the slow cores run Factorio within 10% of each other (5.0 against 5.5 ms); at full speed they would
  be about 35% apart.
- Not the cause: the active power plan ("Turbo": maximum state 100%, boost mode aggressive, no frequency cap on
  mains; a 4000 MHz cap on battery only), mains power (online, battery full), Windows' efficiency mode (the test
  process is not throttled, and forcing it off changes nothing), no "limited by firmware" event in the system log.
- Not found: what holds it. That is below Windows (the laptop's own performance mode or firmware, its charger, or
  heat); reading temperatures needs admin rights. The run from a week before (packaged 0.3.0, 18-28 UPS) was as
  slow, so it is not new this week.

**What follows.** Every laptop number in this file, in `docs/bench/laptop-bridge-load.md` and in
`docs/multiplayer/` was measured on a CPU at about 40% of its speed. Comparisons made on the laptop alone (governor
against none, binary against JSON, the mux) still hold as comparisons; the absolute UPS and FPS do not say what the
laptop, or any PC, gets. On the second PC, at full speed, the 13-step governor holds a median of 60.0 UPS at 4
players (lowest 45.2) where none gives 46.0.

Runs (git-ignored): `art-src/bench/quick/` (quick tests, `flips/`), `art-src/bench/gov-sp/`.
