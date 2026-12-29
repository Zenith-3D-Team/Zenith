# Commands, Tests, and Native Belt Simulation

Moved from [RUNNING.md](RUNNING.md#tests).

## The native library

Zenith runs Factorio's belt simulation client-side, in the native C++ GDExtension in `client/native/belt_sim/src/` (`client/native/belt_sim.gdextension`), which also does the hot rendering, networking and terrain loops:

- **Registered native classes:** `client/native/belt_sim/src/register_types.cpp` has the list.
- **The library is needed:** belts and wire decoding exist only in C++. A few parts still have an older path to compare with (`--belt-draw-native=off`, `--terrain-native=off`, `--udp-socket=godot`). On platforms without a compiled binary, `native_library.gd` skips loading without editor warnings (`client/native/.gdignore` isolates editor discovery).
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
two macOS architectures into one universal dylib, and checks each library's format, its `belt_sim_library_init`
export and, on Linux, the mark that it stays loaded (`python tools/release/native_check.py <library>`; without the
mark, `-z nodelete` in `belt_sim/SConstruct`, Zenith dies with signal 11 at the end of every normal quit), and that it
was built from the C++ sources as they are: the build puts a hash of `belt_sim/src/` into each library (line ends don't
count), and any other library is refused, by `package.py` too, before it zips anything. These libraries can't be run on this PC: only that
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
python3 tools/models/check.py [names...]   # empty checks every built-in model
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
python3 tools/shader_compile.py                # in a window, once a round and after any change of a shader: compiles every one on
                                               # the graphics card (no run without a screen does); --driver vulkan too
python3 tools/check.py --all godot --no-factorio   # as CI's runners see the PC: no Factorio install, Steam library or
                                               # Factorio folders (ZENITH_NO_FACTORIO=1, tests only) and a fresh home/APPDATA
```

### A failing run stops at once

A stopped run is never a pass: it is FAIL or INVALID.

- **`check.py`:** the quick everyday runs (plain, `--fast`, `--area`, `--name`) stop at the first failure, after the one retry: nothing more starts, running checks are ended with all they started, and the rest are listed as `NOT RUN` (exit 1). `--done` and `--all` run everything, for the full list. `--keep-going` / `--stop-on-fail` turn it off / on. Checks that failed last time (`art-src/check-logs/last-failed.json`) run first. One check still runs to its own end: for that, the wrapper below.
- **Any long test, `tools/stop_on.py`:** ends the command and everything it started at the first failure line as our tests print them (`FAIL: ...`, `x_test: FAIL`, `FAILS: 3`, `2 FAILED`, `SCRIPT ERROR`; not `FAILS: 0` or `ok ...` lines; `--pattern` for others), when a limit on a JSON record is broken, or after `--max-s`. Exit 1 = failure, 3 = INVALID, else the command's own code.

```bash
python3 tools/stop_on.py -- <command ...>
python3 tools/stop_on.py --jsonl out/ups.jsonl --time-field unix --invalid-min ups=57:10 --warmup 30 -- <command ...>
python3 tools/stop_on.py --fail-max modules.belt_items=6 --jsonl out/ups.jsonl --max-s 300 -- <command ...>
```

- **`belt_v2_fixture_test.gd` with `--min-same=`:** stops at the first ledger break, or a same % that stays 2 points under the limit for 300 scored ticks (after `--ff-warmup=`, 300); at the end the exact limit decides; `--no-fail-fast` gives the full numbers. `--fail-fast` alone stops on a ledger break; `--max-ticks=<n>` cuts the run short (exit 3).
- **`bench/walk_bench.py`** (client in a window) ends at the client's first `SCRIPT ERROR`; **`bench/soak/soak.py`** ends the session and the soak at the first `SCRIPT ERROR`, or with `--stop-ups <n>` when UPS stays under it for 30 s. `--keep-going` turns both off.

Sub-runners also support modular filtering: `python3 tools/mod_tests/test_bridge.py --only <slice>|--area <area>|--list|--timings` and `godot ... -s res://tests/belt_sim_native_test.gd -- --only=<groups>|--list`.

With `--jobs` (`-j auto`) `check.py` runs the bridge suite as 8 parts side by side, plain and binary (`test_bridge 3/8`, `test_bridge --binary 3/8`; one check at a time: whole). By hand: `python3 tools/mod_tests/test_bridge.py --shard 3/8 [--binary]`; without `--shard` everything runs. The parts are dealt out by the times in `PART_SECONDS` (`test_bridge.py`), a new slice is in one by itself; `test_check.py` fails when a part is in none or two, or uses a name from a slice its part may lack. To prove that two ways of running check the same: `--record <file>` on each, then `python3 tools/mod_tests/compare_records.py whole.rec part*.rec`. A bridge suite that fails isn't run a second time (the same input gives the same result).

**After a small change** `check.py` (also with `--fast` or `--downstream`; not `--done`, `--area` or `--all`, which run everything) runs only what the change can reach:
- of the bridge suite, the slices that ran the changed functions of the mod when `tools/mod_tests/bridge_cover.json` was recorded, plain and binary (`python3 tools/mod_tests/bridge_cover.py --changed` says which and why). Every slice runs when that can't be told: a changed table of options, a file the map doesn't have, the fake Factorio, the harness. An old map stays usable, but slices changed since then always run; `python3 tools/mod_tests/bridge_cover.py` records it again (a while, up to three processes);
- of the launcher's checks, those whose tests can load the changed file (`launcher/tools/check.py --changed <files>`).

`-j auto` runs half as many checks at once as the processor has threads when the owner's Agent Board says the PC is free, one at a time while they use it, and at most four without a board. With any `-j`, a check starts beside others only while 3 GB, and 1 GB for the check, are free.

`--all` writes full logs to `art-src/check-logs/` (`--logs <dir>`) and exits non-zero on the first failure. Individual suites include:

| Suite | Scope |
|---|---|
| `tools/mod_tests/test_bridge.py` (+ `--binary`) | Bridge Lua 5.2 tests split across `bridge_world/*.py` vs strict `fake_factorio.lua` |
| `tools/mod_tests/test_{fuzz,binary,data_stage,events}.py` | Packet fuzzing, binary frame parity, mod `gfx` data stage, duplicate event guards |
| `tools/test_{mock_server,mock_fuzz,relay,protocol_sync}.py` | Mock UDP server, fuzzing, TCP relay reconnects, `PROTOCOL.md` table/version sync |
| `tools/test_native_portability_check.py`, `tools/test_res_path_case.py` | C++ CI's GCC would reject; every `res://` / preload path's letter case as on disk (Linux is case-sensitive) |
| `tools/test_{check,code_health,safe_delete}.py` + `gdparse` | `check.py` `AREAS` & `SECTION_ORDER` checks, health metrics, junction delete safety, GDScript syntax |
| `tools/models/check.py` + `tools/release/test_package.py` | Every built-in `.glb`'s budgets/origins/footprints; release packaging & dev-block stripping |
| `client/tests/ui_test.tscn` (`ui_area_*.gd` modules) | UI input/layout verification (`-- --only=<section>`) |
| `client/tests/addon_test.tscn` (`4` `addon_area_*.gd` modules) | Add-on API, keybinds, camera handback, save storage, mod link |
| `client/tests/switches_test.gd` & `bridge_fuzz_test.tscn` | Centralized `Switches` CLI registry & incoming client packet fuzzer |
| `client/tests/{model_load,mod_files,model_packs,decor,nature_looks,sound_decode,sound_cache,safe_delete,vr,belt_sim_native,wire_decode_native}_test` | Model worker loads, mod indexing, pack overrides, nature shaders, audio locking, native C++ parity |
| `tools/live_check.py` (split under `tools/live/*.py`) & `tools/busy_base.py --big --measure` | Real Factorio 2.1 headless end-to-end verification and UPS script budget (CI `live` / `busy` jobs); `live_check.py` runs only with `--scratch-world` (it destroys and builds) |

---

**The pause under the Esc menu:** `python tools/check.py --name menu_pause_test` (the menu with a stand-in server), and with real Factorio, no window, `python tools/saves_in_place_check.py pause`, `pause_left`, `pause_copy`. The bridge's words over RCON: `/f3d-pause menu` answers `paused`, `already`, `shared` or `busy`; `/f3d-pause check` answers `paused <others>` or `running <others>`; `/f3d-pause on|off` as before.

## Not done yet

- **Fluids, heat & power polish:** In-world pipe fluid visualization inside Factorio pipe windows, glowing heat pipes, unplugged-power icons, and live machine internal items.
- **Space Age & trains:** Smoother orbital/planet transitions, rocket launch overhaul, 1:1 train/platform schedules, and custom train-stop colour tinting.
- **Models & foliage:** Electromagnetic plant & electric furnace refinements, pentapod shell models, missing FUE5 animated parts/glows (`roboport` doors, `pump` pistons, `reactor`/`lab`/`beacon` glow), and 3D ground foliage (`C14`).
- **Performance & UI parity:** Forest GPU load at `High`, the last differences from Factorio's interface, Tips & tricks pictures, chest hover contents, and wider hybrid single-player testing.
- **Mod visuals:** Animated modded cards capped at 16 frames without night glow; late `data-final-fixes` sprite overrides after the bridge aren't re-read.
