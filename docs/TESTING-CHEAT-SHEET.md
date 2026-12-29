# Testing Cheat Sheet

Pick the **fastest test that actually catches the failure mode**, verify downstream consumers when changing shared systems, and keep tests from skewing their own measurements.

---

## 1. Quick Decision Matrix ("What kind of issue am I working on?")

| Issue Style | Fast Loop (seconds) | Downstream Check (~30–90 s) | Real Factorio / Windowed Check (when needed) | Skill | #1 Trap to Avoid |
|---|---|---|---|---|---|
| **Belt sim / lattice / Z-drop / splitters** | `python tools/check.py --area belts --fast -j auto` + `belt_sim_native_test.gd -- --only=<group>` | `python tools/check.py --downstream -j auto` | **Fixture:** `belt_truth.py --fixture bus-stand --compare "" "<sw>" --repeat 3`<br>**In-game (required before merge & for bridge changes):** `belt_truth.py --compare "" "<sw>"` | `zenith-sim-verify` | Calling headless tests "verified in game", or trusting an `INVALID` (`<59 UPS` / `>1%` slow frames) run |
| **Bridge mod Lua / Factorio 2.1 API** | `python tools/mod_tests/test_bridge.py --only <slice> --timings` | `python tools/check.py --area bridge,protocol --fast --downstream -j auto` | `live_check.py --only <section>` (fresh `MAP_SEED=123456`, scratch ports) + `/f3d-status` check for `ERROR: step` | `zenith-test-gameplay-and-bridge` | Assuming `fake_factorio.lua` matches 2.1 `LuaObject` behavior, or running against a stale mod copy instead of a link |
| **5-place protocol / binary frames** | `python tools/check.py --area protocol --fast -j auto` | `python tools/check.py --downstream -j auto` + `test_bridge.py --binary` | `live_check.py --only <section> --binary` | `zenith-protocol-change` / `zenith-test-gameplay-and-bridge` | Updating only mod or client instead of all 5 places (`mod/`, `client/`, `mock_server.py`, `protocol.py`, `PROTOCOL.md`) |
| **Multiplayer / relay / UPS governor** | `test_bridge.py --area mp --timings` + `test_relay.py` | `python tools/check.py --area net,bridge --fast -j auto` | `tools/bench/bridge_load.py --players 1,2,4,8 --binary --relay` | `zenith-test-gameplay-and-bridge` | Testing single-player and missing `storage` peer divergence (`16_two_peer_determinism.py` + `forget()`) |
| **UI windows / HUD / tooltips / planners** | `python tools/check.py --ui <sections>` | `python tools/check.py --area ui --fast --downstream -j auto` + `--no-factorio` | `live_check.py --only ui\|input\|invdiff\|infodiff\|craftdiff\|logidiff` + `tools/ui_reference/` | `zenith-test-ui-input-and-addons` | Running every section of `ui_test.tscn` on every edit instead of `--ui <sections>` |
| **Hotkeys / menus / boot / warmup** | `python tools/check.py --area menu --fast -j auto` | `python tools/check.py --no-factorio --area menu` | Windowed client start (`--rendering-driver d3d12` / `vulkan`, fresh settings) | `zenith-test-ui-input-and-addons` | Letting `%APPDATA%` / `config.ini` leak into tests (`TestEnv.isolate` + `--no-factorio`) |
| **Shaders / lighting / shadows / PBR** | `python tools/check.py --area render --fast -j auto` + `render_sync_check.py --static --strict` | `python tools/check.py --downstream -j auto` + `render_sync_check.py --run` | Windowed client (`test_profile.py --profile shipped`) or `tools/look/factorio_reference.py` | `zenith-test-visual-and-rendering` | Trusting headless `--audio-driver Dummy` for pixel/flicker/D3D12 bugs |
| **LODs / Distant Horizon / far chunks** | `python tools/check.py --area lod --fast -j auto` | `python tools/check.py --downstream -j auto` | `tools/bench/zoom_lod_census.py` + windowed camera fly/walk check | `zenith-test-visual-and-rendering` | Running `dh_sections_test` or `lod_mesher_test` in parallel with other Godot jobs |
| **3D models / packs / textures / caps** | `python tools/models/check.py <names>` + `check.py --area models --fast` | `python tools/check.py --done --area models` | `tools/models/review.py <names>` + windowed check with `--profile shipped` | `zenith-models-and-packs` / `zenith-test-visual-and-rendering` | Skipping `model_load_test` / `model_textures_test` or testing without Zenith pack (`test_profile.py`) |
| **FPS / frame spikes / render waits / RAM** | `python tools/check.py --area perf` (**serial**) | `render_sync_check.py --run` + `tools/bench/world_stream.py` | `tools/bench/walk_bench.py` (`--view 4k-dlss` on export) or `tools/bench/mem_ab.py --window` | `zenith-test-perf-and-stutter` | Benchmarking on a busy PC, with V-Sync + cap, or without `[profile]` Zenith pack |
| **Bridge UPS / big-base cost** | `test_bridge.py --area budget,robots,sched --timings` | `python tools/check.py --area bridge,net --fast -j auto` | `tools/busy_base.py --big --measure out.json --budget tools/busy_budget.json` | `zenith-test-perf-and-stutter` | Measuring empty maps or omitting `/f3d-profile` |
| **Add-ons / mod graphics / audio** | `python tools/check.py --area addons,audio --fast -j auto` | `python tools/check.py --no-factorio --area addons,audio` | `live_check.py --only link\|modgfx\|steps`; listen in window for audio balance | `zenith-test-ui-input-and-addons` | Assuming Steam Factorio exists on CI, or trusting headless Dummy for volume/mixing |

---

## 2. What Each Test Layer Can and Cannot Prove

| Layer | Proves | Cannot Prove |
|---|---|---|
| **Static / Lint** (`gdparse`, `models/check.py`, `render_sync_check --static`, `native_portability_check`, `res_path_case`, `test_protocol_sync`) | Syntax, `.glb` budgets/origins, guarded render reads, GCC/Linux C++ & path-case safety, 5-place protocol sync | Runtime logic, visual output, real Factorio API behavior |
| **Fake API (`test_bridge.py`)** | Lua 5.2 logic, `fake_factorio.lua` keys, datagram size `< 60 KB`, sequence numbers, binary frames, budget slicing, 2-peer `storage` determinism | Undocumented Factorio 2.1 `LuaObject` quirks, `on_load` on real saves, map gen terrain/enemies |
| **Mock UDP (`mock_server.py`, `test_mock_server.py`)** | Client packet parsing, reconnects, stress queues, relay framing, no real game needed | Real Factorio simulation rules or bridge Lua bugs |
| **Headless Godot (`check.py` / `ui_test.tscn`)** | GDScript + C++ GDExtension parity, UI input/command emission, worker thread locks, `Dummy` render-thread sync warnings | Real pixels, GPU shaders/D3D12/Vulkan, shadow flicker, upscalers, real audio mixing |
| **Real Headless Factorio (`live_check.py`, `busy_base.py`, `belt_sim_suite.py --mode stand-in`)** | Real Factorio 2.1 API, differential parity (`*_diff`), `on_load`, UPS/script cost, raw simulation accuracy | Client GPU rendering, frame pacing, visual look |
| **Windowed Fixture Replay (`belt_truth.py --fixture`)** | Client belt draw + motion on real GPU with **0 noise floor** (lockstep) | Bridge mod changes or new client->bridge requests |
| **Windowed Real Factorio (`belt_truth.py`, `walk_bench.py`, `soak.py`)** | True end-to-end "in game": real Factorio + real GPU + real frame times + screenshots | Subjective aesthetics / audio feel (still needs human eyes & ears) |

---

## 3. Copy-Paste Command Reference

### `tools/check.py` (primary runner)
```powershell
python tools/check.py --list-areas                              # list all 16 areas + fast/parallel/serial counts
python tools/check.py --fast -j auto                            # fast changed-file checks (parallel-safe in parallel, serial after)
python tools/check.py --downstream -j auto                      # include downstream consumer checks for shared files
python tools/check.py --area belts,inserters --fast -j auto     # run specific area(s), skip slow (>45s) suites
python tools/check.py --name "belt_g*,*sound*"                  # filter by check name or fnmatch glob
python tools/check.py --bridge-only 22_eprops_parts --fast      # run targeted test_bridge slice during iteration
python tools/check.py --ui _logistics_parity,_hud               # targeted sections of ui_test.tscn
python tools/check.py --done -j auto                            # feature complete: adds slow checks, full ui_test, model_load/textures
python tools/check.py --all both -j auto                        # full CI parity once before merge (logs in art-src/check-logs/)
python tools/check.py --all godot --no-factorio                 # verify no dependency on local Factorio install
```

### Targeted sub-runners (bypassing multi-minute full runs)
```powershell
# Bridge Lua 5.2 slices (`--list` names them)
python tools/mod_tests/test_bridge.py --list
python tools/mod_tests/test_bridge.py --only 22_eprops_parts --timings
python tools/mod_tests/test_bridge.py --area sched,mp --timings

# Native C++ vs GDScript belt sim (9 groups: recording, rings, cases, synthetic, switches, split, walk, g2, window)
godot --headless --audio-driver Dummy --path client --log-file "<abs-main>/art-src/check-logs/belt_sim.godot.log" -s res://tests/belt_sim_native_test.gd -- --list
godot --headless --audio-driver Dummy --path client --log-file "<abs-main>/art-src/check-logs/belt_sim.godot.log" -s res://tests/belt_sim_native_test.gd -- --only=rings,cases,split

# Real Factorio 2.1 targeted live checks (fresh seed 123456, scratch ports)
$env:MAP_SEED = "123456"
powershell -ExecutionPolicy Bypass -File server\run-server.ps1 -UdpPort 34210 -GamePort 34217 -RconPort 34298
python tools/live_check.py --factorio-port 34210 --client-port 34211 --rcon-port 34298 --scratch-world --only <section> --binary
```

---

## 4. Downstream Impact Map (Shared Hubs)

When you edit a shared hub, always check its downstream consumers (`python tools/check.py --downstream`):

| Shared File(s) Modified | Downstream Systems At Risk |
|---|---|
| `session.lua`, `transport.lua`, `control.lua`, `registry.lua` | Packet framing, binary encoding, handshake, protocol fuzzers (`bridge_fuzz_test`, `wire_decode_native_test`) |
| `tools/protocol.py`, `docs/PROTOCOL.md` | All wire decoders + sync checks (`test_protocol_sync`, `bridge_fuzz_test`, `wire_decode_native_test`, `lod_decode_native_test`) |
| `bridge.gd`, `wire_decode.gd`, `message_decode.gd` | Queue stress, coalescing, parts join, native wire/LOD decoders, megabase prio, world UI |
| `world.gd`, `chunk_view.gd` | Chunk streaming, `ChunkBuildNative`, `FarGather`, LOD zoom/cut, `MoversNative`, resting inserter index, render-thread sync |
| `model_library.gd`, `model_packs.gd`, `model_textures.gd`, `model_lods.gd` | Pack overrides, model previews, stepped loading, belt caps, inserter bind stamping, zoom LODs, render sync |
| `ground_height.gd`, `terrain_mesher.gd` | Native ground blocks, cliff fitting, Distant Horizon LOD mesher, terrain/decor splits, model previews |
| `belt_sim.gd`, `belt_items.gd`, `belt_lattice.gd`, `client/native/belt_sim/src/*` | Linux GCC portability, `belt_g1..g4`, `belt_hsw`, clock sync, temporal motion vectors, lane insets |
| `inserter_arms.gd`, `inserter_swing.gd` | Native pose/loop/ingest/rest-index parity, hand-swing `hsw`, megabase prio |
| `settings.gd`, `switches.gd` | CLI switches, upscalers, Factorio keybinds, wind/audio settings, render cleanup |
| `ui_model.gd`, `kit.gd`, `factorio_ui.gd` | Slot lag, first-open perf, ahead/later icon workers, research list, tooltips, HUD |
| `factorio_material*`, `ground_height*`, `item*` shaders | Temporal MV, MV shader perf, cliff shadows, nature looks, item materials/contact, belt covers |
| `client/scripts/addons/*` | Add-on host/API, safe delete, terrain/cliff hooks, cut LODs |

---

## 5. Anti-Self-Sabotage Checklist (Preventing Tests From Affecting Results)

- **Quiet CPU for timing/perf checks:** `check.py -j` automatically runs all timing-sensitive, flaky, socket, and non-isolated tests in the `serial` phase after parallel checks finish. Never run `walk_bench.py`, `belt_truth.py`, or `check.py --area perf` alongside heavy builds or games.
- **Isolate Godot logs & user data:** Always pass an absolute `--log-file <abs>/art-src/check-logs/<name>.godot.log` BEFORE `--` when invoking Godot directly, and use `TestEnv.isolate("<name>")` in any test touching `user://`, `Settings`, `DirAccess`, or `FileAccess`.
- **Enforce the shipped asset profile:** Use `tools/test_profile.py` (`--profile shipped`) for any client benchmark or visual check, and verify `[profile]` in the log includes the Zenith pack.
- **Validity gates on live runs:** `belt_truth.py` rejects any run with `< 59` avg UPS or `> 1%` frames under the cap as **INVALID** (exit 2). Keep `vsync=false` with fps caps, normal process priority, and async screenshots.
- **Clean map & linked mod:** Use fresh `MAP_SEED=123456` on scratch ports for `live_check.py`, and make sure `server/data/mods/factorio-3d-bridge` points to your worktree (not an old plain copy).
- **CI parity:** Run `python tools/check.py --no-factorio` on UI/menu/pack/audio changes to prove tests pass without a local Factorio install.
