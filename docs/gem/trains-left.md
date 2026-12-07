# Train Leftovers Report (`gem/trains-left`)

Branch: `gem/trains-left`

## 1. Verification of `trains/batch1` Items (S8, P3, P4, G1, G2, R3)

All six items were checked against the codebase, Factorio 2.1's published data/locale (`core.cfg`, `utility-constants.lua`), and a real headless Factorio 2.1 server via `tools/scratch_server.py` (ports `38210–38212`):

- **S8 — Time wait slider** (`client/scripts/ui/factorio/schedule_dialogs.gd`, `schedule_editor.gd`):
  - **Switch:** `--wait-slider=off` (restores typed seconds in the row box).
  - **Live Factorio 2.1 check (headless):** `LuaSchedule` accepts `ticks` integers (`0`, `300`, `18000` = 300 s, etc.); `utility-constants.lua` defines `train_time_wait_condition_default = 60 * 30` (30 s) and `train_inactivity_wait_condition_default = 60 * 5` (5 s). `schedule_dialogs.gd` implements the 0–300 s slider with a numeric text field that accepts larger typed values.
  - **Status:** Verified; no changes needed.

- **P3 — Stop names on the map in Factorio's colours** (`mod/factorio-3d-bridge/scripts/map.lua` `stop_state`, `client/scripts/ui/factorio/map_layers.gd` `stop_text_color`):
  - **Switch:** `--map-stop-colors=off` (restores all-white stop names).
  - **Live Factorio 2.1 check (headless):** `utility-constants.lua` defines `chart_train_stop_text_color = {1, 1, 1}`, `chart_train_stop_disabled_text_color = {0.9, 0.2, 0.2}`, and `chart_train_stop_full_text_color = {0.5, 0.5, 0.9}`, matching `map_layers.gd`. On the scratch server, an unlimited stop reads `trains_limit = 4294967295` (`NO_STOP_LIMIT`), `trains_limit = 0` with `trains_count = 0` triggers full (`2`, blue), and a circuit-disabled stop sets `cb.disabled = true` (`1`, red).
  - **Status:** Verified; no changes needed.

- **P4 — Stop name count in the stop window** (`mod/factorio-3d-bridge/scripts/trains.lua` `stop_info`, `client/scripts/ui/factorio/train_window.gd` `StopCount`):
  - **Switch:** `--stop-name-count=off` (hides `[n]` after the stop name).
  - **Live Factorio 2.1 check (headless):** `trains.stop_info(stop)` on the scratch server returned `"named": 2` when two `"Alpha"` stops and one `"Beta"` stop existed on the surface. `core.cfg` `train-stops-with-this-name=The number of stops with this name.` matches `train_window.gd`.
  - **Status:** Verified; no changes needed.

- **G1 — Chain signals on the map** (`mod/factorio-3d-bridge/scripts/map.lua`, `client/scripts/ui/factorio/map_layers.gd` `signal_color`):
  - **Switch:** `--map-signal-colors=off` (restores old `SIGNAL_COLORS[state]`).
  - **Live Factorio 2.1 check (headless):** `utility-constants.lua` defines pure red/green/blue/yellow matching `MAP_SIGNAL_*`. `defines.signal_state` is `{open: 0, closed: 1, reserved: 2, reserved_by_circuit_network: 3}` and `defines.chain_signal_state` is `{none: 0, all_open: 1, partially_open: 2, none_open: 3}`. Probing a `rail-chain-signal` closed via red wire + `constant-combinator` (`cb.close_signal = true`) produced `signal_state = 3` and `chain_signal_state = 1`.
  - **Bug found & fixed:** `map_layers.gd` `signal_color()` checked `if chain == 1: return MAP_SIGNAL_GREEN` before checking `state == 3` (`reserved_by_circuit_network`), causing circuit-closed chain signals on the map to render green instead of red (unlike 3D signals in `movers.lua`, which already returned red). Fixed `map_layers.gd` to return `MAP_SIGNAL_RED` when `state == 3` before checking `chain`, and added a test case `["g", 0, 0, 3, 1]` in `client/tests/ui_area_map_menus.gd`.

- **G2 — "Show rail block visualization"** (`client/scripts/menu/settings.gd`, `factorio_settings.gd`, `settings_window.gd`, `client/scripts/player/rail_blocks.gd`):
  - **Switch / Setting:** `interface/rail_block_vis` (synced from Factorio's `interface/show-rail-block-visualization`, on by default) and `--rail-signal-blocks=off` (disables overlays and `rblk`).
  - **Live Factorio 2.1 check (headless):** `core.cfg` `show-rail-block-visualization=Show rail block visualization` matches the setting and tooltip in `settings_window.gd`.
  - **Status:** Verified; no changes needed.

- **R3 — Fluid wagon window** (`mod/factorio-3d-bridge/scripts/entity_ui.lua` `NO_WINDOW`):
  - **Live Factorio 2.1 check (headless):** `fluid-wagon` has no item inventory (`get_inventory(defines.inventory.cargo_wagon) == nil`) and Factorio 2.1 opens no GUI window for `fluid-wagon`. Stays in `NO_WINDOW`.
  - **Status:** Verified; no changes needed.

## 2. R4 — Remote Driving of a Train

- **Live Factorio 2.1 probe findings (headless):**
  - Writing `loco.riding_state` directly on a `locomotive` is a no-op (and reading throws `"Target is not character, player or car."`). `LuaTrain.speed` can be written directly, but real Factorio train acceleration/fuel physics come from `character.riding_state` with `loco.set_driver(character)`.
  - Setting a player-less `character` via `loco.set_driver(dummy)` drives the locomotive using Factorio's real physics and fuel without moving the client's `puppet` character, and sets `train.state = manual_control`. Note: `passenger_present` wait conditions consider any `get_driver()` character as a passenger.
- **Implementation:**
  - **Mod (`mod/factorio-3d-bridge/scripts/driving.lua`, `movers.lua`):** Added `rd: 1`/`0` handling to existing priority command `drive` (no `bridge.gd` edits). Creates a `destructible = false` internal `character` driver seated on the target locomotive (`u` at `x`, `y`, optional `si`), excluded from `mv` packets (`movers.lua`) so no extra engineer renders. Switching the train to Automatic detaches and destroys the internal driver so `passenger_present` wait conditions stay clean, while keeping remote-drive state so pressing W/S resumes Manual driving; `rd: 0`, locomotive loss, physical vehicle entry, another driver entering, or `reset()` cleans up and sends `{"t": "rd", "u": 0}`. `M.couple` supports J/K on the remotely driven train without physical reach checks.
  - **Client (`client/scripts/ui/factorio/train_window.gd`, `machine_screen.gd`, `factorio_ui.gd`, `ui_model.gd`, `player_input.gd`):** Enabled the `"Drive remotely"` button (toggling to `"Stop driving"` while active), added Enter on a hovered locomotive in 3D remote view to start remote driving, follows the locomotive with `remote_follow`, forwards WASD + J/K to the remotely driven train, displays remote driving speed/hints in `cursor_label` and `_remote_label`, and stops remote driving on Enter, Esc, `"Stop driving"`, map switch, `end_remote_view`, or disconnect.
  - **Protocol / Mock / Docs:** Updated `tools/protocol.py`, `tools/mock_server.py`, `docs/PROTOCOL.md`, `tools/mod_tests/fake_factorio.lua`, `tools/mod_tests/bridge_world/02_walking_combat_mining.py`, and `tools/test_mock_server.py`.
- **Switch:** `--remote-drive=off` (registered in `client/scripts/switches.gd`, documented in `docs/RUNNING.md` and `docs/SWITCHES.md`) restores the disabled `"Drive remotely"` button and disables remote-view remote driving.

## 3. R5 — Vehicle Driving Mode (Heading vs Steering)

- **Factorio 2.1 behaviour (`core.cfg`):** `vehicle-driving-mode` (`Steering` vs `Heading`): in Heading mode, pressing in a direction makes vehicles automatically turn and accelerate toward that side of the screen.
- **Implementation:**
  - **Settings & UI (`client/scripts/menu/settings.gd`, `factorio_settings.gd`, `settings_window.gd`):** Added `interface/vehicle_driving_mode` (default `"steering"`), synced from Factorio's `config.ini` (`input/vehicle-driving-mode` / `input/vehicle-driving-mode-keyboard` / `interface/vehicle-driving-mode`), and exposed as the `"Vehicle driving mode"` dropdown (`Steering` / `Heading`) in Settings → Controls.
  - **Client (`client/scripts/player/player_input.gd`):** In Heading mode, `_update_drive` converts WASD / left stick via the camera (`rig.ground_right()`, `rig.ground_forward()`) into desired world heading `hd` (0–999 thousandths of a turn clockwise from north) and sends `"hd": hd` in `drive`.
  - **Mod (`mod/factorio-3d-bridge/scripts/driving.lua`):** `heading_to_input` turns cars, tanks, and spidertrons toward `hd` (handling reverse steering and exact 180° turns) and projects `hd` along a locomotive's facing (`cos` dot product) to accelerate, reverse, or take left/right switches cleanly (compatible with `vehicle_brake_hold` and remote driving).
  - **Protocol / Mock / Docs:** Updated `tools/mock_server.py`, `docs/PROTOCOL.md`, `docs/RUNNING.md`, and `docs/SWITCHES.md`.
- **Switch:** `--vehicle-driving-mode=steering|heading` (registered in `client/scripts/switches.gd`, documented in `docs/RUNNING.md` and `docs/SWITCHES.md`); `--vehicle-driving-mode=steering` restores steering-only behaviour for one run.

## 4. Checks Run

All Godot checks ran **headless** and muted (`--audio-driver Dummy`, `--log-file` in `art-src/check-logs/`):
- **Live Factorio 2.1 scratch server (headless, ports `38210–38213`):**
  - RCON probes for S8, P3, P4, G1, G2, R3, and Factorio 2.1 vehicle/locomotive `riding_state` + `set_driver` mechanics.
  - Live UDP + RCON end-to-end check (`rd: 1`, loco acceleration without moving `puppet`, internal driver excluded from `mv`, J/K couple/uncouple, Automatic mode detaching driver, R5 Heading mode on locomotive & car, `rd: 0` cleanup, `protocol.problems` clean): **PASS**.
- **Headless Godot switch matrix (`train_remote_heading_test.tscn`):**
  - Default mode: **PASS** (headless, 11.4 s)
  - `--remote-drive=off --vehicle-driving-mode=steering`: **PASS** (headless, 10.4 s)
  - `--vehicle-driving-mode=heading`: **PASS** (headless, 10.9 s)
- **Headless targeted UI run (`ui_test.tscn -- --only=_build_tools,_map,_parity`):**
  - `FAILS: 0` (**PASS**, headless, 18.2 s).
- **`python tools/check.py --ui _build_tools,_map,_parity` (headless):**
  - **37 of 37 passed in 528.4 s** (`test_bridge` 143.5 s, `test_bridge --binary` 160.1 s, `test_mock_server` 3.8 s, `gdparse` 3.0 s, `test_fuzz` 3.9 s, `test_binary` 1.0 s, `test_events` 0.2 s, `test_mock_fuzz` 0.4 s, `test_res_path_case` 6.3 s, `test_bridge_load` 52.5 s, `test_check` 1.3 s, `test_protocol_sync` 0.1 s, `test_belt_ring_census` 0.2 s, `ui_test _build_tools,_map,_parity` 16.5 s, `megabase_prio_test` 18.6 s, `upscalers_test` 2.2 s, `open_sounds_test` 2.6 s, `train_vis_test` 9.6 s, `belt_g1a_test` 2.1 s, `belt_g1_root_fixes_test` 2.2 s, `belt_g3_sim_draw_test` 2.8 s, `belt_g4_client_test` 2.2 s, `belt_hsw_test` 2.5 s, `belt_g4d_split_quiet_test` 2.4 s, `factorio_keys_test` 20.6 s, `factorio_keys_test --keys-defaults=old` 9.6 s, `icons_ahead_test` 2.9 s, `settings_wind_test` 2.2 s, `map_territory_test` 2.9 s, `research_list_test` 3.3 s, `temporal_mv_test` 3.1 s, `vehicle_brake_hold_test` 2.2 s, `train_remote_heading_test` 10.3 s, `switches_test` 0.8 s, `slots_lag_test` 11.7 s, `render_cleanup_perf_test` 10.4 s, `test_godot_logs` 4.0 s).
- **`python tools/check.py --done` (headless):**
  - **36 of 37 passed in 762.9 s** (`test_bridge` 132.1 s, `test_bridge --binary` 150.4 s, `test_mock_server` 3.4 s, `gdparse` 2.8 s, `test_fuzz` 3.4 s, `test_binary` 1.0 s, `test_events` 0.2 s, `test_mock_fuzz` 0.4 s, `test_res_path_case` 1.7 s, `test_bridge_load` 52.7 s, `test_check` 1.8 s, `test_protocol_sync` 0.3 s, `test_belt_ring_census` 0.2 s, `megabase_prio_test` 18.8 s, `upscalers_test` 2.3 s, `open_sounds_test` 2.7 s, `train_vis_test` 9.7 s, `belt_g1a_test` 2.3 s, `belt_g1_root_fixes_test` 2.2 s, `belt_g3_sim_draw_test` 2.8 s, `belt_g4_client_test` 2.1 s, `belt_hsw_test` 2.3 s, `belt_g4d_split_quiet_test` 2.3 s, `factorio_keys_test` 21.5 s, `factorio_keys_test --keys-defaults=old` 10.2 s, `icons_ahead_test` 2.8 s, `settings_wind_test` 2.2 s, `map_territory_test` 2.9 s, `research_list_test` 3.2 s, `temporal_mv_test` 3.2 s, `vehicle_brake_hold_test` 2.2 s, `train_remote_heading_test` 10.2 s, `switches_test` 0.7 s, `slots_lag_test` 12.6 s, `render_cleanup_perf_test` 10.8 s, `test_godot_logs` 3.8 s).
  - Full `ui_test` (273.0 s, headless) failed **18** pre-existing base `b8ee944cc` assertions (`AnswerPicker` `opened` script error, lab box research share, `bfar h` pile turn, Vulcanus/Nauvis turn rate, frame budget timing, 5 far-LOD `MultiMeshes`/`merged mesh` checks, 8 belt lattice `K14`/`K19`/`turn_id` checks, `I2: --inv-hover-highlight=off`); 0 failures in Task B sections.

## 5. Left / Unsure

- **Not verified in a desktop window:** Camera tracking smoothness, 3D HUD visual feel, and interactive mouse/keyboard driving in a real windowed Factorio + Godot session were not run (headless-only environment).
- **Factorio `config.ini` key name:** Factorio's `config.ini` key for Vehicle driving mode (`input/vehicle-driving-mode` vs `input/vehicle-driving-mode-keyboard` vs `interface/vehicle-driving-mode`) was inferred from `core.cfg`'s `[gui-control-settings]` layout rather than reading a windowed client's saved `config.ini`; `factorio_settings.gd` checks all three keys.
