# Commands, Tests, and Native Belt Simulation

Moved from [RUNNING.md](RUNNING.md#tests).

## The native belt simulation (optional)

Zenith runs Factorio's belt simulation client-side (`client/scripts/world/belt_sim.gd`). The native C++ GDExtension in `client/native/belt_sim/src/` (`client/native/belt_sim.gdextension`) accelerates hot simulation, rendering, networking, and terrain loops identically:

- **Registered native classes (`13`):** `BeltSimNative`, `BeltDrawNative`, `BeltItemsNative`, `BeltLatticeNative`, `BeltMvNative`, `MoversNative`, `InserterArmsNative`, `ChunkBuildNative`, `LodMesherNative`, `DecorNative`, `TerrainFieldNative`, `WireDecodeNative`, and `UdpSocketNative`.
- **Fallback safety:** Every path falls back cleanly to GDScript (`--belt-sim-native=off`, `--belt-draw-native=off`, `--native-belt-items=off`, `--belt-mv-native=off`, `--native-movers=off`, `--native-inserters=off`, `--native-decor=off`, `--terrain-native=off`, `--native-decode=off`, `--udp-socket=off`). On platforms without a compiled binary, `native_library.gd` skips loading without editor warnings (`client/native/.gdignore` isolates editor discovery).
- **Prebuilt binaries & CI:** every platform's library is committed in `client/native/bin/` and shipped in its download (`tools/release/package.py` stops on a missing or wrong one; `--allow-missing-native` = the old belt_sim.gd-only download): Windows x86_64 `.dll` (MSVC, `build.bat`), and from the same PC with Zig (`build_cross.py`) Linux x86_64 and ARM64 `.so` (glibc 2.28+), the macOS universal `.dylib` (Apple Silicon 11+ and Intel 10.15+, ad-hoc signed) and Windows ARM64 `.dll` (GNU ABI). CI's `ui` job also builds the Linux `.so` with GCC (`.github/workflows/tests.yml`). All built with stripped workspace paths (`/PDBALTPATH:%_PDB%` + `/d1trimfile` on MSVC, `-ffile-prefix-map` on GCC/Clang/Zig).

### Rebuilding the C++ extension

Windows (MSVC Build Tools 2022+, Python, `scons`):

```bat
git clone --depth 1 -b 4.5 https://github.com/godotengine/godot-cpp client/native/godot-cpp
python -m pip install scons
client\native\belt_sim\build.bat
client\native\belt_sim\build.bat godot_cpp=E:\other-worktree\client\native\godot-cpp
```

Linux (x86_64, ARM64), macOS (universal) and Windows ARM64, cross-built on the same Windows PC with Zig (no WSL,
Docker or Mac; `winget install zig.zig`, found on PATH, in `ZIG`, or WinGet's install folder):

```bat
<main checkout>\.venv\Scripts\python.exe client\native\belt_sim\build_cross.py
python client\native\belt_sim\build_cross.py --only linux-x86_64,linux-arm64   rem a subset (also -j <n>, --keep-thin)
```

It builds godot-cpp and belt_sim for each target with `zig cc` / `zig c++` (`client/native/belt_sim/zig_tools/`,
godot-cpp's `custom_tools`), in the same shared godot-cpp as `build.bat` (objects named per platform and
architecture, so the Windows ones stay; first build of a target about 10 minutes, then only what changed), joins the
two macOS architectures into one universal dylib, and checks each library's format and `belt_sim_library_init`
export (`python tools/release/native_check.py <library>`). These libraries can't be run on this PC: only that
check and the leak scan say they are right. After any change to `client/native/belt_sim/src/`, rebuild them all
(`build.bat` and `build_cross.py`) and leak-scan each one (`python tools/release/leak_scan.py --local-paths <library>`).

After modifying `belt_sim.gd` or C++ sources, verify exact GDScript-vs-C++ parity:

```bash
godot --headless --audio-driver Dummy --path client --log-file art-src/check-logs/belt_sim_native.log -s res://tests/belt_sim_native_test.gd
godot --headless --audio-driver Dummy --path client --log-file art-src/check-logs/wire_decode_native.log -s res://tests/wire_decode_native_test.gd
godot --headless --audio-driver Dummy --path client --log-file art-src/check-logs/belt_sim_replay.log -s res://tests/belt_sim_replay.gd -- --native
godot --headless --audio-driver Dummy --path client --log-file art-src/check-logs/belt_sim_bench.log -s res://tests/belt_sim_bench.gd -- --native
```

CI's `ui` job builds the same sources for Linux with GCC 13 (`.github/workflows/tests.yml`), and there is no Linux
compiler on the owner's PC. Two checks stand in for it:

```bash
python tools/native_portability_check.py      # fast suite (test_native_portability_check): std::cosf and the like,
                                              # MSVC-only keywords/headers, `long`, %ld, exceptions, a std:: name
                                              # without its own #include, #include case
python tools/native_strict_check.py --godot-cpp <godot-cpp>   # Windows, by hand after C++ edits: cl /permissive-
                                              # and Visual Studio's clang-tidy front end with MS compatibility off
```

*(Desktop `i5-6600K` benchmark on 12,800 items: `belt_sim.gd` 4.4 ms vs `BeltSimNative` 0.17 ms/tick; 80,000 items: 17.9 ms vs 0.16 ms/tick.)*

---

## Commands for models, releases and the UI reference

```bash
# 3D models (client/assets/models/README.md): rebuild, check, PBR bake, re-import
blender --background --factory-startup --python tools/models/build.py -- [names...]
python3 tools/models/wube.py [names...]
python3 tools/models/fue5.py [names...]
python3 tools/models/check.py [names...]   # empty checks all 811 built-in models
python3 tools/models/fix_pack.py <export> <copy> [--fixes tools/models/fixes/vasillo.json]
python3 tools/models/sprite_projection.py
python3 tools/models/part_colors.py [names...]
python3 tools/models/bake_pbr.py [--entities] [--items] [--jobs N] [--update-pack-json] [--fix-imports] [--verify]
python3 tools/models/review.py [names...]
godot --headless --audio-driver Dummy --path client --log-file art-src/check-logs/import.log --import
blender --background --factory-startup --python tools/models/preview.py -- out.png [names...]

# Releases, repo health & network benchmarks
python3 tools/code_health.py                     # 100-pt tech-debt & health scorecard
python3 tools/release/leak_scan.py .             # ASCII + UTF-16LE privacy/path audit
python3 tools/release/package.py                 # public release zip (--channel dev for the testing build)
# --windows-template <exe>: export Windows with our own Godot template (tools/godot/build_template.ps1)
# --shader-baker: bake shaders into the pck at export (opens an editor window for the export; default off)
python3 tools/release/build_mod_zip.py             # standalone mod zip
python3 tools/net_cost.py [--port 34200]
python3 tools/bench/compare_builds.py --before v0.1.2 --after v0.1.3
powershell tools\bench\run_matrix.ps1 -Build "label=<path>|<args>" -Repeat 3
python3 tools/bench/hybrid_cost.py
python3 tools/bench/soak/soak.py --out <dir> --hours 4 --addons <folder of add-on zips> --save main=<zip> --plan default:main,low:main
                                                 # hours-long windowed soak vs real Factorio: phases, every frame, memory, UPS
python3 tools/bench/soak/analyze.py <dir> --json summary.json --md tables.md

# UI reference comparison (art-src/ui_reference/) & Sprite gallery (art-src/compare/)
python3 tools/ui_reference/capture.py [--only names] [--fresh]
python3 tools/ui_reference/ours.py --factorio-port 35310 --port 35311 [names...]
python3 tools/ui_reference/compare.py
python3 tools/models/gallery.py [names...]
```

---

## Tests

Install Python test dependencies once:

```bash
python3 -m venv .venv && .venv/bin/pip install -r requirements-dev.txt   # Windows: .venv\Scripts\pip
```

Run the unified CI check runner (`tools/check.py`) from repo root—never run raw GUI Godot without `--headless --audio-driver Dummy --log-file <abs-path>` when working alongside an open desktop session. See [TESTING-CHEAT-SHEET.md](TESTING-CHEAT-SHEET.md) for when to use each test style:

```bash
python3 tools/check.py --list-areas            # list all 16 system areas (fast/parallel/serial counts)
python3 tools/check.py --fast -j auto          # fast changed-file checks (parallel-safe first, serial after)
python3 tools/check.py --downstream -j auto    # changed-file checks + downstream consumer checks
python3 tools/check.py --area belts --fast -j auto  # targeted system area, skipping >45s slow checks
python3 tools/check.py --name "belt_g*,*sound*"     # run checks by exact name or glob
python3 tools/check.py --bridge-only <slice> --fast # targeted test_bridge slice
python3 tools/check.py --ui _sec1,_sec2        # targeted ui_test sections
python3 tools/check.py --done -j auto          # + full ui_test, model_load_test, model_textures_test
python3 tools/check.py --all fast -j auto      # all fast Python/Lua/gdparse/model/code_health checks
python3 tools/check.py --all godot -j auto     # headless Godot tests (serial phase isolates timing checks)
python3 tools/check.py --all both -j auto      # full CI suite
python3 tools/check.py --all godot --no-factorio   # as CI's runners see the PC: no Factorio install, Steam library or
                                               # Factorio folders (ZENITH_NO_FACTORIO=1, tests only) and a fresh home/APPDATA
```

Sub-runners also support modular filtering: `python3 tools/mod_tests/test_bridge.py --only <slice>|--area <area>|--list|--timings` and `godot ... -s res://tests/belt_sim_native_test.gd -- --only=<groups>|--list`.

`--all` writes full logs to `art-src/check-logs/` (`--logs <dir>`) and exits non-zero on the first failure. Individual suites include:

| Suite | Scope |
|---|---|
| `tools/mod_tests/test_bridge.py` (+ `--binary`) | Bridge Lua 5.2 tests split across `bridge_world/01..09_*.py` vs strict `fake_factorio.lua` |
| `tools/mod_tests/test_{fuzz,binary,data_stage,events}.py` | Packet fuzzing, binary frame parity, mod `gfx` data stage, duplicate event guards |
| `tools/test_{mock_server,mock_fuzz,relay,protocol_sync}.py` | Mock UDP server, fuzzing, TCP relay reconnects, `PROTOCOL.md` table/version sync |
| `tools/test_native_portability_check.py`, `tools/test_res_path_case.py` | C++ CI's GCC would reject; every `res://` / preload path's letter case as on disk (Linux is case-sensitive) |
| `tools/test_{check,code_health,safe_delete}.py` + `gdparse` | `check.py` `AREAS` & `SECTION_ORDER` checks, health metrics, junction delete safety, GDScript syntax |
| `tools/models/check.py` + `tools/release/test_package.py` | All 811 `.glb` budgets/origins/footprints; release packaging & dev-block stripping |
| `client/tests/ui_test.tscn` (`16` `ui_area_*.gd` modules) | UI input/layout verification (`-- --only=<section>`) |
| `client/tests/addon_test.tscn` (`4` `addon_area_*.gd` modules) | Add-on API `1.91`, keybinds, camera handback, save storage, mod link |
| `client/tests/switches_test.gd` & `bridge_fuzz_test.tscn` | Centralized `Switches` CLI registry & incoming client packet fuzzer |
| `client/tests/{model_load,mod_files,model_packs,decor,nature_looks,sound_decode,sound_cache,safe_delete,vr,belt_sim_native,wire_decode_native}_test` | Model worker loads, mod indexing, pack overrides, nature shaders, audio locking, native C++ parity |
| `tools/live_check.py` (split under `tools/live/*.py`) & `tools/busy_base.py --big --measure` | Real Factorio 2.1 headless end-to-end verification and UPS script budget (CI `live` / `busy` jobs) |

---

## Not done yet

- **Fluids, heat & power polish:** In-world pipe fluid visualization inside Factorio pipe windows, glowing heat pipes, unplugged-power icons, and live machine internal items.
- **Space Age & trains:** Smoother orbital/planet transitions, rocket launch overhaul, 1:1 train/platform schedules, and custom train-stop colour tinting.
- **Models & foliage:** Electromagnetic plant & electric furnace refinements, pentapod shell models, missing FUE5 animated parts/glows (`roboport` doors, `pump` pistons, `reactor`/`lab`/`beacon` glow), and 3D ground foliage (`C14`).
- **Performance & UI parity:** Forest GPU load at `High`, remaining UI parity differences ([UI-DIFFERENCES.md](UI-DIFFERENCES.md)), Tips & tricks pictures, chest hover contents, and wider hybrid single-player testing.
- **Mod visuals:** Animated modded cards capped at 16 frames without night glow; late `data-final-fixes` sprite overrides after the bridge aren't re-read.
