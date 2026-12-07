# QOL Leftovers (`gem/qol-left`)

## Summary

- **M7 (Alerts — right click to mute):** Implemented behind `--alert-rmb-mute` (`--alert-rmb-mute=off` restores today's no-right-click behavior).
- **H3 (Shift+wheel sideways in scroll panes):** Implemented behind `--shift-wheel-hscroll` (`--shift-wheel-hscroll=off` restores today's `ModelPreview` wheel capture and edge-leak behavior).
- **U3 (Blueprint parameters):** Probed against Factorio 2.1.25 via `tools/scratch_server.py` (ports 38200–38202). Scoped well beyond M7 + H3 combined and `LuaItemStack` lacks direct parameter properties/methods, so per brief U3 is documented below as an API-verified implementation plan rather than half-implemented.

---

## M7 — Right-click an alert button to mute that kind

### What changed
- `client/scripts/switches.gd`: Registered `--alert-rmb-mute`.
- `client/scripts/ui/factorio/alerts.gd`:
  - Added `static var rmb_mute_on := Switches.on("--alert-rmb-mute")` and `signal mute_toggled(kind: String, muted: bool)`.
  - Connected `gui_input` on each `AlertButton` so `MOUSE_BUTTON_RIGHT` (when `rmb_mute_on` is true) calls `toggle_mute(kind)` and accepts the event.
  - `toggle_mute(kind)` toggles `kind` in `muted_kinds`, refreshes button visuals/tooltips via `refresh_muted()`, emits HUD `say` (`"Muted: <title>"` / `"Unmuted: <title>"`), and emits `mute_toggled(kind, now_muted)`.
  - `AlertButton` keeps muted alerts visible on the bar (matching Factorio's Muted vs Disabled distinction and `alerts_config.gd`), dims the icon (`alpha = 0.48`) with an orange/dark diagonal slash when muted, and silences `_sound_new` via `muted_kinds`.
  - `tooltip_lines(kind)` adds `"Muted (alert sound off)"` when muted and `"Right-click: mute"` / `"Right-click: unmute"` when `rmb_mute_on` is true.
- `client/scripts/ui/factorio/alerts_config.gd`:
  - `apply()` connects `alerts.mute_toggled` to `_on_alert_mute_toggled` and calls `alerts.refresh_muted()` so changes from `/alerts mute`, the Alerts configuration checkboxes, and right-clicking HUD alert buttons stay synced in `settings.cfg` (`[alerts] muted`).
- `client/tests/ui_area_hud.gd`: Added M7 headless tests covering right-click mute/unmute, button visibility/muted mark, tooltip lines, silenced beep, `AlertsConfig` sync, HUD `say` output, and `Alerts.rmb_mute_on = false`.
- `docs/RUNNING.md`, `docs/SWITCHES.md`: Documented `--alert-rmb-mute`.

### Switch
- `--alert-rmb-mute=off` disables right-click muting and the muted icon/tooltip hint on HUD alert buttons, restoring pre-M7 behavior.

### Difference vs Factorio 2.1's Alert overview
- Verified in Factorio 2.1.25 `core.cfg`: `[gui-alert]` defines `title=Alert overview` and `[alerts-config-gui]` defines `title=Alerts configuration` (`Muted` / `Disabled` columns). Factorio 2.1 has no right-click mute directly on HUD alert buttons; left-clicking an alert button opens the Alert overview window, and muting is done in Alerts configuration or `/alerts mute`.
- Zenith has no Alert overview window (left-clicking a HUD alert button cycles through that alert's positions in remote view), so M7 adds right-click mute directly on the HUD alert button while preserving `alerts_config.gd`'s Muted vs Disabled semantics (`muted_kinds` silences the beep while keeping the alert visible).

---

## H3 — Shift+wheel sideways scrolling in UI scroll panes

### Findings in Godot 4.7.2 (headless)
1. Godot 4.7.2's `ScrollContainer` already converts `Shift + Mouse wheel` into horizontal scrolling (`scroll_horizontal`) when `horizontal_scroll_mode != SCROLL_MODE_DISABLED` and `scroll_horizontal` is not at its limit (even when hovering child `Button` nodes or when vertical scrolling is also enabled). When `horizontal_scroll_mode == SCROLL_MODE_DISABLED`, Godot scrolls vertically on Shift+wheel.
2. Two real bugs/leaks remained in Zenith:
   - **Edge leak:** When a horizontally scrollable `ScrollContainer` is already at `scroll_horizontal == 0` (Shift+wheel up) or at max (Shift+wheel down), Godot's `ScrollContainer` does not call `accept_event()`, so the event falls through to `_unhandled_input` (`PlayerInput._mouse_button`), zooming the 3D camera, paging a held blueprint book, cycling clipboard, or scrolling `entity_info`.
   - **Preview capture:** `ModelPreview._gui_input` accepted all `MOUSE_BUTTON_WHEEL_UP/DOWN` events, blocking Shift+wheel horizontal scrolling over interactive `ModelPreview` cards inside horizontal `ScrollContainer`s (e.g. `ModelChooser`).

### What changed
- `client/scripts/switches.gd`: Registered `--shift-wheel-hscroll`.
- `client/scripts/ui/factorio/kit.gd`: Added `static var shift_wheel_hscroll := Switches.on("--shift-wheel-hscroll")` and `Kit.hscroll_for(control)` to find the nearest visible ancestor `ScrollContainer` with horizontal scrolling enabled and horizontal overflow (`hbar.max_value > hbar.page + 0.5`).
- `client/scripts/ui/factorio/model_preview.gd`: When `Kit.shift_wheel_hscroll` is true, `button.shift_pressed` is held, and `Kit.hscroll_for(get_parent()) != null`, `_gui_input` returns without zooming or accepting the event so the parent `ScrollContainer` handles Shift+wheel.
- `client/scripts/ui/factorio/factorio_ui.gd`: Added `hscroll_hovered()` and consumed leaked Shift+wheel events over `hscroll_hovered()` in `_unhandled_input`.
- `client/scripts/player/player_input.gd`: In `_mouse_button`, guarded `MOUSE_BUTTON_WHEEL_UP/DOWN` with `if mb.shift_pressed and not mb.ctrl_pressed and hud.ui.hscroll_hovered() != null: return` before held blueprint-book paging, clipboard cycling, `entity_info.scroll`, and `rig.zoom`.
- `client/tests/ui_area_hud.gd`: Added H3 headless tests covering horizontal Shift+wheel over an interactive `ModelPreview` inside a horizontal `ScrollContainer`, edge-leak suppression at `scroll_horizontal == 0`, preserved minimap Shift+wheel zoom outside `ScrollContainer`, and `Kit.shift_wheel_hscroll = false`.
- `docs/RUNNING.md`, `docs/SWITCHES.md`: Documented `--shift-wheel-hscroll`.

### Switch
- `--shift-wheel-hscroll=off` disables `ModelPreview` Shift+wheel pass-through and edge-leak suppression, restoring pre-H3 behavior.

---

## U3 — Blueprint parameters: API-verified implementation plan

### Factorio 2.1.25 Scratch Server Findings (`tools/scratch_server.py`, ports 38200–38202)
Probed on live headless Factorio 2.1.25 (`script.active_mods.base == "2.1.25"`):
1. **`LuaItemStack` has no direct parameter API:** Reading `blueprint_parameters`, `parameters`, `get_blueprint_parameters`, or `set_blueprint_parameters` on a valid `blueprint` `LuaItemStack` fails under `pcall` (`LuaItemStack doesn't contain key ...`).
2. **Parameter prototypes exist at runtime:**
   - `prototypes.item`: `parameter-0` .. `parameter-9`
   - `prototypes.recipe`: `parameter-0` .. `parameter-9`
   - `prototypes.virtual_signal`: `signal-fluid-parameter`, `signal-fuel-parameter`, `signal-item-parameter`, `signal-signal-parameter`
3. **`export_stack()` / `import_stack()` preserve `"parameters"` JSON:**
   - Importing a blueprint string with `entities[1].recipe = "parameter-0"` and `parameters = [{"type":"id","name":"Recipe","id":"parameter-0","quality-condition":{"quality":"normal","comparator":"="}}]` succeeded (`import_stack` returned `0`), and `export_stack()` preserved both `"parameters"` and `"recipe": "parameter-0"`.
   - Calling `build_blueprint` directly on that stack placed an `entity-ghost` (`assembling-machine-1`) whose recipe remained `"parameter-0"` (Factorio only substitutes parameters in its client GUI before building).
   - Malformed `version` or invalid `parameters` / `control_behavior` fields cause `import_stack` to fail and leave the stack invalid for read.

### Architecture & Implementation Plan

1. **Blueprint JSON & Parameter Model (`client/scripts/ui/factorio/bp_string.gd` + new `bp_params.gd`):**
   - Because Zenith already exchanges blueprints between mod and client via `export_stack` / `import_stack` (`planners.lua`), decoded records in `bp_string.gd` already retain Factorio's `"parameters"` array and `"parameter-0..9"` references.
   - Add `bp_params.gd` to:
     - **Scan** a blueprint record (`entities`, `tiles`, `icons`, `description`, `schedules`) for parameterisable targets (recipes, item/fluid/signal filters, logistic/circuit constants, inserter stack overrides, request counts, train wait numbers) and existing `"parameters"` entries (`type: "id"` and `type: "number"`).
     - **Rewrite** selected concrete values into `"parameter-0..9"` (or `"variable"` for numbers) when parametrising, and record/edit each parameter entry (`name`, `id`/`variable`, `quality-condition`, `ingredient-of`, `formula`, `number`).
     - **Evaluate & Substitute** parameters at placement time: resolve `ingredient-of` recipes via `ProtoDB` / `pedia` data, evaluate arithmetic formulas (`p0_s`, `p0_i1`, etc.) with a small safe expression parser (no `Expression` arbitrary object access), substitute values into a deep-copied temporary blueprint record (including entity fields, circuit conditions, icons, label/description placeholders), and strip `"parameters"` from the concrete copy.

2. **UI Flow (`blueprint_window.gd`, new `blueprint_param_window.gd`, `player_input.gd`, `planner_ui.gd`):**
   - **Parametrise dialog:** Re-enable `tools["parametrise"]` in `blueprint_window.gd` (replacing the disabled placeholder at lines 90–93) to open a modal parameter editor matching Factorio's "Parametrise blueprint" table (Value icon/type, Name, Parameterize checkbox, Ingredient of, Quality condition, Formula, Variable). Saving updates `record["blueprint"]["parameters"]` and entities in the working copy until `Save blueprint` exports it back to the mod (`bp_set`).
   - **Fill-in dialog on placement:** In `player_input.gd` / `planner_ui.gd`, before sending `{"t": "blueprint", ...}` when placing a blueprint (or active book page) whose `parameters` array is non-empty (or whose entities contain `parameter-*`), open a compact modal fill-in dialog listing each visible parameter (skipping formula-only derived parameters unless overridden) with item/recipe/signal pickers (`ItemPicker`), quality selectors, and numeric inputs. Confirming evaluates formulas, builds the concrete blueprint copy, and sends it for placement; Esc/Cancel aborts placement without placing `parameter-0` ghosts.

3. **Protocol & Mod Placement (`mod/factorio-3d-bridge/scripts/planners.lua`, `session.lua`, `tools/protocol.py`, `tools/mock_server.py`, `docs/PROTOCOL.md`):**
   - Do **not** mutate the player's inventory/library/book blueprint when placing a parametrised blueprint.
   - Add a client->mod message (or chunked `bp_temp` stream using `planners.lua`'s existing `PART = 16000` pattern, plus a `"temp": 1` or `"bp_id"` ref on `blueprint` placement) that imports the concrete exchange string into a dedicated scratch inventory stack (`history.scratch()`), runs `history.place(c, scratch, pos, dir, build_mode)` (preserving undo and mirroring `m == 1` cleanly), and clears `scratch` immediately after.
   - Validate all generated JSON strings against Factorio 2.1 `LuaItemStack.import_stack` in live/scratch-server tests, especially `"type": "number"` entries and circuit `control_behavior` fields.

4. **Switch & Compatibility:**
   - Gate the entire feature behind `--blueprint-parameters` (default on once implemented; `--blueprint-parameters=off` disables the `parametrise` button and skips the fill-in placement dialog, restoring today's behavior).
   - Add a capability flag in `hello` if the client needs to detect older bridge mods that lack concrete-blueprint placement support (refusing cleanly with a HUD message instead of placing raw `parameter-0` ghosts).

---

## Tests Run & Results (headless)

All checks below ran headless and muted (`--headless --audio-driver Dummy`) in the `gem/qol-left` worktree after the final code edit:

- `python tools/check.py --done`: **17 of 18 passed** in 359.2s (headless). Passed: `gdparse`, `megabase_prio_test`, `model_preview_test`, `belt_g1a_test`, `belt_g1_root_fixes_test`, `belt_g3_sim_draw_test`, `belt_g4_client_test`, `belt_hsw_test`, `belt_g4d_split_quiet_test`, `factorio_keys_test`, `factorio_keys_test --keys-defaults=old`, `icons_later_test`, `icons_ahead_test`, `vehicle_brake_hold_test`, `switches_test`, `render_cleanup_perf_test`, `render_sync_check --static`. Full `ui_test` failed twice (initial run + automatic retry) on pre-existing/unrelated assertions on base `b8ee944cc`: `SCRIPT ERROR: Invalid assignment of property or key 'opened' ... (AnswerPicker)` at `client/tests/ui_area_hud.gd:1300` (vs `AnswerPicker.answer` / `choose` at lines 2876–2880), `ui_area_play.gd` (`a lab's box`, `I2: --inv-hover-highlight=off`), belt lattice (`K14`/`K19`/`turn_id`), far-LOD chunk `MultiMeshes`/`merged mesh`, and rotation/frame-budget timing (`bfar h`, `Vulcanus/Nauvis`, `frame budget`).
- `python tools/check.py`: **18 of 18 passed** in 108.5s (headless), including `gdparse`, the 16 targeted unit/belt/key/render checks, and `ui_test map` (14.4s).
- `python tools/check.py --ui _hud,_info`: **18 of 18 passed** in 107.1s (headless), with `ui_test _hud,_info` passing in 13.0s.
- Direct headless `ui_test.tscn -- --only=_hud,_info`: **968 `ok   ` checks, `FAILS: 0`** (exit code 0), including all 6 M7 assertions and all 5 H3 assertions.

---

## What is left or unsure

- **U3 (Blueprint parameters):** Not implemented yet — documented above as an API-verified implementation plan probed against Factorio 2.1.25 (`tools/scratch_server.py`).
- **Windowed / in-game play-test pending:** M7 (right-click alert mute icon dim/slash, tooltip, sound silence, `AlertsConfig` persistence) and H3 (`Shift + Mouse wheel` horizontal scrolling over `ModelPreview` cards and edge-leak suppression in live Factorio windows) have only been verified headless, not in a live windowed game session.
- **Full `ui_test` baseline:** Full `ui_test` has the pre-existing `b8ee944cc` failures noted above; targeted `_hud,_info` and `map` sections pass cleanly.
