# Benches

In use now: [`walk_bench.py`](#walk-bench-walk_benchpy-how-smooth-walking-the-bus-is) (how smooth walking is) and the
Python tools under ["as shipped" by default](#python-benches-as-shipped-by-default). The matrix comes first below, but it
was made for one comparison, `0.2.2` against `0.3.0`.

## Cross-PC benchmark matrix (`0.2.2` vs `0.3.0`)

Standalone Windows PowerShell 5.1+ scripts (`run_matrix.ps1`, `combine_matrix.ps1`) to run identical multi-preset / multi-look benchmarks on every test PC and merge the results into one cross-PC report. Zero Python, Git, or Godot install is required on PCs running packaged Zenith builds.

## Shared Folder / USB Layout

Put these in one folder (on a USB drive or copied identically to each PC):

- `run_matrix.ps1` and `run_matrix.bat` (and `combine_matrix.ps1`)
- `Zenith-0.2.2-dev-windows\` (or `.zip`)
- `Zenith-0.3.0-windows\` (or `.zip`, or a repo checkout)
- `Zenith Test.zip` (same Factorio save copied to all PCs — hashed automatically with SHA-256 to verify parity)

You still need Factorio 2.1 installed on each PC (`server\run-server.ps1` finds it automatically from Steam or `C:\Program Files\Factorio`, or pass `-Factorio "C:\path\to\factorio.exe"`).

## Quick Start

Preview everything (resolved builds, PC hardware, save hash, generated `settings.cfg`, and test order) without launching Factorio or Godot:

```powershell
.\tools\bench\run_matrix.bat -Save .\ZenithTest.zip -Build022 .\Zenith-0.2.2-dev-windows -Build030 .\Zenith-0.3.0-windows -DryRun
```

Run the full 32-test matrix (`0.2.2` + `0.3.0` x `low/medium/high/ultra` x `factorio/cinematic` x `stand/bus`, ~35-45 min, interleaved by version):

```powershell
.\tools\bench\run_matrix.bat -Save .\ZenithTest.zip -Build022 .\Zenith-0.2.2-dev-windows -Build030 .\Zenith-0.3.0-windows -OutDir .\bench-results\Desktop-PC
```

## Key Options

- **`-Mode native` (default) vs `-Mode matched`:**
  - `native`: each version uses its own default presets (`0.3.0` runs FSR 2.2, `render_scale = 0.8`, Distant Horizon `96`, updated `high` preset, and `god_rays`; `0.2.2` runs native `render_scale = 1.0` without Distant Horizon).
  - `matched`: pins identical engine settings (`render_scale = 1.0`, `upscaler = fsr1`, `distant_horizon = 0`, `god_rays = 0.0`, shared preset distances) across both `0.2.2` and `0.3.0` for pure engine-vs-engine numbers.
- **`-Resolution 1920x1080`:** Force the same output resolution across monitors (default `""` uses each PC's native resolution).
- **`-PcName MyLaptop`:** Name used for the PC column/table (defaults to `$env:COMPUTERNAME`).
- **`-AltMode`:** Turn Alt-mode on during all runs (off by default).
- **Resume & subsets:** Interrupted runs resume automatically (skipping tests whose `result.json` has `ok: true`; pass `-NoResume` to re-run from scratch). Filter with `-Versions`, `-Presets`, `-Looks`, `-Routes`.
- **Source checkout:** If `-Build030` points at a source repo instead of a packaged release, also pass `-Godot "C:\path\to\godot_console.exe"`. Cinematic Shaders is auto-loaded from an older checkout's `addons-src\cinematic-shaders`, else from `ZENITH_ADDON_DIRS` or its clone `Zenith-Cinematic-Shaders` beside the checkout (a warning when none has it).

## Combining Results from All 3 PCs

Copy each PC's output directory into one parent folder (for example `bench-results\PC1\`, `bench-results\PC2\`, `bench-results\PC3\`) and run:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tools\bench\combine_matrix.ps1 -ResultsRoot .\bench-results
```

This writes `cross_pc_report.md` and `cross_pc_combined.csv`, including a hardware/consistency check (warning if save SHA-12, Factorio version, resolution, or Alt-mode differed between PCs), per-PC `0.2.2` vs `0.3.0` delta tables, and a side-by-side cross-PC matrix.

## Python benches: "as shipped" by default

`run_matrix.ps1` (above) and the in-client Performance test stay as they are on purpose: add-ons off (Cinematic
shaders only for the Cinematic look), so results compare between PCs and with the published 0.1.0-0.3.1 numbers.

The Python tools that start a source checkout's client run it **as a player gets it** by default
(`tools/test_profile.py`: the Zenith pack through `--models-dir`/`--pack-cache`, the release's add-ons, in-repo ones
from the checkout under test), each with `--profile shipped|bare` or `--bare` (built-in packs, no add-ons);
`ZENITH_TEST_PROFILE=bare` changes the default. Each prints the profile line and keeps it in its results:

| Tool | Settings | Profile kept in |
|---|---|---|
| `compare_builds.py` | fresh file each run (`--settings owner` = the client's own, as before); a release build runs as downloaded | `results.json` `profiles`, `table.md`, each run's `profile.txt` |
| `hybrid_cost.py` | fresh file each run, all three ways | `results-<scenario>.json` `profile`, `table-<scenario>.md` |
| `mem_ab.py` | fresh file per variant; each variant's own checkout's add-ons; `--profile old` = three in-repo add-ons, no pack (as before) | `table.md` head and `profile` per variant |
| `soak/soak.py` | its preset file; the driver joins the profile's add-ons (bare: the driver only); `--addons <folder>` replaces the profile's | `soak.log`, every `soak.jsonl` line; `--dry-run` prints it and the first client command |
| `../quit_soak.py` | `--settings-file` (as before) | `--out` summary `profile` |
| `../belt_view_check.py`, `../belt_walk_check.py` | their own file (as before) | `run.json`, the report, `--json` |
| `../belt_sim_suite.py` | `--mode live` and the walk aspect, passed on | `suite_report.json` `profile` |

An older checkout's client (before 0.3.2) has no `--models-dir`: its line says "incomplete" and it runs without the pack.
Model-independent benches (`belt_sim_bench.gd`, `world_stream.py`) and `look/factorio_reference.py` stay bare.

## Walk bench (`walk_bench.py`): how smooth walking the bus is

One live run of the stutter probe's walk (route `fast`) on a copy of the bus save, nothing recorded but the probe's
frames: frame, main-thread and render-wait p50/p90/p99/max, the render thread's lag, the 100-300 ms stalls (count
and spacing) and the worst 10 frames' parts, `summary.json` in the run folder (`--out`, default
`art-src/bench/walk/<time>`). Windowed and muted; a run takes about 3 minutes (70 s warm-up, then the walk).

```powershell
# This checkout's client on Godot's console build, the walk's ortho test camera, 1600x900, as shipped:
.venv\Scripts\python tools\bench\walk_bench.py --save <bus save.zip> --render-thread separate --profile shipped
# The owner's target view: 4K full screen, DLSS at 66%, the angled view, no fps cap (an exported build: DLSS needs our
# template and Streamline build, package.py --windows-template <template> --ship-nvidia):
.venv\Scripts\python tools\bench\walk_bench.py --exe <build>\Zenith.exe --view 4k-dlss --save <bus save.zip>
# A kept run's summary again:
.venv\Scripts\python tools\bench\walk_bench.py --summarize <run>\probe.json
```

`--fps-cap auto` (the default) leaves the frame cap and V-Sync as the view has them; a number caps the run
(docs/RUNNING.md "Frame caps for tests").

`--view 4k-dlss` writes the run's own settings file (never the player's): `window_mode="fullscreen"`,
`resolution="3840x2160"`, `upscaler="dlss"`, `render_scale=0.66`, `dlss_consent=true` (and `--dlss-consent=yes`),
`fps_cap=0`, `vsync=false`, render thread separate, `--camera free`. `--camera top|free|<yaw>,<pitch>,<dist>[,ortho]`
and `--render-thread separate|safe` change one thing at a time; `--driver d3d12|vulkan` pins the renderer; `--dry-run`
prints the settings and the command. The run's settings file also has `[meta] full_screen_resolution=true`, so a
screen that isn't 4K keeps the 3840x2160 resolution. The client is waited for until the bridge's `/f3d-status` names
it (`--join-timeout`, 240 s: a cold exported build warms its shaders first), then the character is put at `--at`.
`summary.json` records the engine's conditions: driver/API, render thread, worker pool cap, 3D scaling, and the
client's "Upscaling:" lines (`dlss_ran`: DLSS really ran, not a fallback to FSR). Render wait is the frame's
`flush` less its deferred calls; main is the frame less that wait.

**On the second PC** (Factorio 2.1 installed; Python 3.10+ from python.org, nothing else: the tool uses the standard
library only):

1. Copy a dev build zip (`package.py --channel dev`, for DLSS with `--windows-template` and `--ship-nvidia`), the bus
   save and the `tools` folder of the same commit (only `tools\bench\walk_bench.py`, `tools\belt_view_check.py`,
   `tools\rcon.py`, `tools\safe_delete.py` and `tools\test_profile.py` are used) to one folder, and unzip the build.
2. Run from that folder:
   `py -3 tools\bench\walk_bench.py --exe <build>\Zenith.exe --view 4k-dlss --save <bus save.zip> --out results\walk-4k`
   (`--view window` for the 1600x900 numbers). The build's own `server\` and `mod\` start the headless server
   (`server\run-server.ps1` finds Factorio from Steam or `C:\Program Files\Factorio`), so no checkout is needed;
   `--server-root <folder>` points elsewhere. An exported build runs as packaged (its pack and add-ons), so
   `--profile` is refused with `--exe`.
3. Bring back `results\walk-4k\summary.json` (and `client.out` if a run failed); no probe dump needs copying.

## Multiplayer bridge load (`bridge_load.py`): how far one server's bridge holds

A server of its own runs with `/f3d-perf chart_gate off` unless `--chart-gate on`: ground nobody explored is sent too, as in every figure
from before the switch. The output and both summaries say how it stood. `hand_load.py`, `split_load.py` and `sched_load.py` switch it off too.

The bridge is the multiplayer bottleneck: one Lua mod serves every Zenith on a server (the first client plus up to 7
more, `session.lua` `MAX_EXTRA`), each from its own UDP port with its own state and character. This tool starts a
headless Factorio 2.1 server (a copy of the save in the run folder, scratch ports 36500 UDP / 36501 game / 36502
RCON, a lock file, stopped with RCON `/quit`) or attaches to a running one (`--port`, `--rcon-port`), then joins
simulated players one by one: each its own UDP socket and session id, speaking the real protocol (binary frames, as
the shipped client, by default; `--json` for the old text wire), started round the first character (`--spread` tiles, by RCON
teleport) and acting out a profile from `player_profiles/`:

| Profile | What it is |
|---|---|
| `average.json` | walking with stops (0.15 s `walk` repeats, 8.9 tiles/s), hovering (`hinfo` at once on a new entity, then once a second), building / turning / mining its own buildings, machine windows (`open`, held, `close`), the minimap (4 s) and the map view (32x32-chunk blocks, 6 s refresh, `pick` on hover), research, crafting, a blueprint copy-paste, chat; view 4 chunks |
| `idle.json` | connected and standing: hello, subscription refresh, minimap only (the floor a client costs) |
| `heavy.json` | Ultra's 14-chunk view, driving (the view's centre moving at 40 tiles/s), the map zoomed out, everything 2-4x as often |

Every rate is in the JSON, with where it comes from (`sources`: the client's code; no recorded client traffic was
used). Driving moves the subscription and focus at vehicle speed (the chunk churn of a car or train ride) without
`drive` packets, which need a vehicle; Distant Horizon's `lod_sub` and mods' windows aren't simulated.

Each step of `--players` (default `1,2,4,8`; add `9` to see the bridge refuse the ninth) joins the new players
`--join-gap` s apart, warms up `--warmup` s, then measures `--step-seconds`:

- **UPS**: RCON `game.tick` over wall time every 2 s (median, p10, min); against the mock from the messages' `k`.
- **bridge ms/tick**: `/f3d-profile` turned on (off again on an attached server), the sum of `/f3d-status`'s
  10-second averages of the top-level modules (poll, bridge, transport, gc, warm; the rest run inside `bridge` or
  `poll`), and the six costliest modules (`--no-mod-profile` skips it).
- **queues**: the work budget (units a tick) and its queues' most, and per client its chunks queued, **messages
  waiting** (the bridge's outbox for it) and **rate level** (0-3, the slow-down `rate`), from `/f3d-status`'s line for
  the first client and the line per other client.
- **latency** (ms, request to answer, all players): `join` hello -> welcome, `hinfo`, `open` -> `gui`, `sub` -> a
  newly subscribed chunk's first `chunk`/`ents`, `map` and `minimap` -> first `chart`, `build` -> its `add`, `pick`,
  `copy` -> `clip`; p50 / p95 / p99 / max, and what went unanswered.
- **traffic** per player: KB/s and packets/s in, B/s and packets/s out, messages a second by type.
- **losses**: reliable gaps NACKed / recovered / lost (as the client: NACK after 50 ms, given up after 2 s), the
  bridge's datagrams no player got (it numbers every datagram across clients, `dg`; only right when every client is
  one of these players), refusals (`msg` `rf` / `cannot_build`), bridge errors.
- **refused / starved**: never welcomed in `--join-timeout`, or welcomed but silent / no `me` for 3 s.

`summary.json` and `summary.md` (a table row a step, then each step's modules, queues and message mix) go to
`art-src/bench/bridge-load/<time>-<profile>-<wire>/` of the main checkout (`--out`); nothing per packet. The
**knee** is the first step whose UPS median is under `--ups-floor` (59) or whose `hinfo`, `open`, `sub`, `map` or
`build` p99 passes `--p99-ms` (500).

**The bridge governor (`--report-ups`, `--report-hold`).** Off by default, so older runs still compare. With
`--report-ups` each player acts as a client of the bridge governor (`docs/multiplayer/bridge-governor.md`): it keeps a
[seconds, tick] sample every 0.25 s from the newest tick it has seen in any message, as `ups_governor.gd` does, and once
a second after it is ready sends `{"t": "ups", "u", "ul", "ld": 0, "h": 1}` (UPS over 3 s and over 10 s, times 10, whole;
0 while a window is not yet full or the game stalled). `--report-hold 0` sends `h` 0 instead (a client with Hold 60 UPS
off: the bridge shows the reading but never acts on it). The run records the governor's `/f3d-status` line
(`[Zenith] governor: pressure 3 of 9 ...`) as `gov` in each step's server numbers (`p_min`, `p_median`, `p_max`,
`p_last`, the bridge's running `raised` / `lowered` counts, `lowest_min`), adds a `gov p (med / last)` column to
`summary.md` when any step has it, lists the last `gv` array each player saw in `wb` (`gv_last`), and puts
`report_ups` in `summary.json`. The mock ignores `ups`, so `--mock --report-ups` only exercises the sending.
A governor moves one step every 240 ticks at most (and waits 120 ticks of low UPS first), so give it long steps:
`--step-seconds 180`, and a `--warmup` that lets the joins settle.

```powershell
.venv\Scripts\python tools\bench\bridge_load.py --dry-run --players 1,2,4,8,9          # the plan and the server command
.venv\Scripts\python tools\bench\bridge_load.py --mock --players 1,2 --step-seconds 10 # smoke test, no Factorio
```

**On another PC (the laptop's first runs).** A checkout of the branch (the tool starts `server\run-server.ps1` and
links that checkout's `mod\`); Factorio 2.1 installed (Steam or `C:\Program Files\Factorio`, else
`--factorio <factorio.exe>`), or on Linux the free headless build from `server/download-headless.sh` (or
`FACTORIO=`/`--factorio`); Python 3.10+, standard library only. Close Zenith and any other server on the scratch
ports first. About 8 minutes a run with the defaults:

```powershell
py -3 tools\bench\bridge_load.py --save "server\saves\Zenith Test.zip" --players 1,2,4,8,9 --profile average
py -3 tools\bench\bridge_load.py --save "server\saves\Zenith Test.zip" --players 1,2,4,8,9 --profile average --binary
py -3 tools\bench\bridge_load.py --save "server\saves\Zenith Test.zip" --players 1,2,4,8 --profile idle
py -3 tools\bench\bridge_load.py --save "server\saves\Zenith Test.zip" --players 1,2,4,8 --profile heavy --binary
# a bigger base: --save <that save.zip>; a server already running: --port 34200 --rcon-port 34198 --players 1,2,4
# every player through server/relay.py (TCP, as a Zenith on another PC): the relay's one mux datagram a tick, then without it
py -3 tools\bench\bridge_load.py --save "server\saves\Zenith Test.zip" --players 1,2,4 --profile average --binary --relay
py -3 tools\bench\bridge_load.py --save "server\saves\Zenith Test.zip" --players 1,2,4 --profile average --binary --relay --relay-arg=--no-mux
```

`--relay` starts `server/relay.py` on a free TCP port in front of the server's bridge port (its log is `relay.out` in the
run folder; it says "the bridge sends through the mux socket" once the bridge muxes) and every player connects to it
over TCP with the relay's framing instead of a UDP socket of its own. `--relay-arg=ARG` (repeatable, with the `=`) passes
ARG on, such as `--no-mux`. The summary records `relay` and `relay_args`. The bridge's `/f3d-perf relay_mux off` is the
other half of the comparison.

Bring back each run folder's `summary.json` and `summary.md` (and `server.out` if the server didn't start).
