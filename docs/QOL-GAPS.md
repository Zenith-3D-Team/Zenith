# What Zenith is still missing: Factorio's QOL features and UI systems

Branch `audit/factorio-qol-ui`, off `rel/0.3.1` (cacfb690b), 2026-11-27. The window-by-window look is
covered by [UI-DIFFERENCES.md](UI-DIFFERENCES.md) and the feature table by [UI-PARITY.md](UI-PARITY.md).
This report checks the *behaviours*: the small conveniences and interface systems a Factorio player
reaches for without thinking, as of Factorio 2.1.25.

## How it was checked

1. **Factorio's own list of controls.** All 204 controls in the install's
   `data/core/locale/en/core.cfg` `[controls]` (2.1.24) were compared with the actions Zenith binds
   (`client/scripts/player/controls.gd`, `factorio_keys.gd`). Mouse-only controls (build, mine, craft,
   transfers) are handled by the mouse code; those were checked by hand. The map editor and debug
   controls were left out.
2. **Factorio's QOL features in 2.0 and 2.1.** These were collected from the wiki's
   [2.1 version history](https://wiki.factorio.com/Version_history/2.1.0),
   [FFF-440](https://factorio.com/blog/post/fff-440) and [FFF-449](https://factorio.com/blog/post/fff-449),
   and the [keyboard bindings](https://wiki.factorio.com/Keyboard_bindings) page.
3. **The code itself, not the docs.** Each likely gap was searched for in `client/scripts` and
   `mod/factorio-3d-bridge`, and the evidence is the file and line given. Nothing was tried in a
   running game, so a "missing" here means no code for it was found.

Of the 40 features checked in the code:

- **5 are fully there:** remote-view interaction, pipeline visualisation, Alt-mode extras,
  the keybinding screen's conflict marks and reset, and opening items with right click.
- **19 are partly there.**
- **16 are missing.**

Everything else in UI-PARITY.md's tables is accurate.

## Missing or partial, by how much it is used

Each item has:

- **Use**: how often a player would notice it. High means every session; low means now and then.
- **Size**: a rough cost. S is about a day, M a few days, L a week or more. "Mod" means it also needs
  bridge work.

### Building and the cursor

| # | Feature (Factorio key) | Zenith today | Use | Size |
|---|---|---|---|---|
| B1 | **Quick pipette** (2.1.21): a quickbar key on an empty slot pipettes the *entity under the mouse* into that slot | Partial. It takes only an item hovered in an open window (`factorio_ui.gd:2252`), not a world entity | High | S |
| B2 | **Turret range while placing** a turret, and Alt-mode turret range | Missing. Nothing in `cursor_overlay.gd`; the map has a turret layer only | High | S |
| B3 | **Clipboard history**: cycle earlier copies while pasting (`cycle-clipboard-forwards/backwards`) | Missing. One clipboard (`player_input.gd:467`) | Medium | M, mod |
| B4 | **Nudge a held blueprint** with arrow keys (`move-blueprint-entities-*`, `move-blueprint-absolute-grid-*`) and the 2.1 snap-to-grid toggle key | Missing. Snapping is set only in the blueprint window (`blueprint_window.gd:318`) | Low | M |
| B5 | **Rail planner obstacle avoidance** (`build-with-obstacle-avoidance`) | Partial. The A* search ignores obstacles, so blocked rails just show red (`rail_planner.gd:202`) | Medium | M |
| B6 | **Drop-lane arrow** for inserters and belts (2.1), and checking that **flipping an inserter** swaps its drop lane | Partial. Pickup and drop arrows on hover; no lane arrow. The mod doesn't refuse inserter flips, but whether they match 2.1's lane swap is untested | Medium | S |
| B7 | **Upgrade planner and fast replace on rolling stock** (2.1.7) | Partial. Upgrades go through `upgrade_area` (`planners.lua:323`), with no rolling-stock case and no test | Low | S |

### Inventory, quickbar and crafting

| # | Feature | Zenith today | Use | Size |
|---|---|---|---|---|
| I1 | **Copy and paste inventory filters** (`copy-inventory-filter` / `paste-inventory-filter`) | Missing | Low | S, mod |
| I2 | **Hover highlight** (2.1.8): hovering an item slot lights up the same item in the inventory | Missing. `main_highlights` (`ui_model.gd:1204`) is a timed flash, not a hover | Medium | S |
| I3 | **Blueprint-library records on the quickbar** | Partial. Items can be pinned; library records can't | Medium | M |
| I4 | **Type to search** in crafting and the recipe chooser (no Ctrl+F first), and Enter leaving the field (2.1.7) | Missing. The search reacts to Esc only (`crafting_panel.gd:102`) | Medium | S |

### Entity settings and information

| # | Feature | Zenith today | Use | Size |
|---|---|---|---|---|
| E1 | **The special pastes**: assembler → inserter (enable when the item is under N), assembler → constant combinator, and the others Factorio allows between different types | Partial. `paste_compatible` (`ui_actions.lua:420`) lets through only the same type, assembler → logistic chest and chest ↔ chest; everything else is refused before `LuaEntity.copy_settings` is called, though the engine may well do these itself | High | S, mod |
| E2 | **Toggle entity** (`toggle-entity`: switch the machine under the mouse on or off) | Missing | Low | S, mod |
| E3 | **Detailed tooltip** (`activate-tooltip`) and scrolling a long tooltip (`scroll-tooltip-up/down`) | Missing | Medium | M |
| E4 | **Ghost tooltip**: module requests and what's on its way, besides "Needs" | Partial. "Needs: item (you have n)" (`entity_info.gd:318`) | Low | S |
| E5 | **Mods in tooltips** ("Base mod › Space Age") and the Factoriopedia Space Age / hide-unresearched toggle (2.1.7) | Missing; the mod doesn't send where a prototype comes from (UI-DIFFERENCES: Factoriopedia) | Low | M, mod |

### Map, remote view and multiplayer

| # | Feature | Zenith today | Use | Size |
|---|---|---|---|---|
| M1 | **Map pings** from the world or map (`place-ping`, Ctrl+Alt+click) and **place-in-chat** (the cursor's position as a gps tag in the chat) | Missing. Pings come only from gps links in the chat (`chat_window.gd:15`). Factorio's Add ping panel was left out by the owner's choice; the keys were not | High in multiplayer | S |
| M2 | **Other players on the map and minimap** | Partial. Only your own character is drawn (`minimap.gd:174`); the players window exists | High in multiplayer | S |
| M3 | **Pins** (2.0: Alt+right click pins an entity or place to arrows at the screen's edge; 2.1: a spidertron remote can be sent to a pin) | Partial. Only Factoriopedia's pin works (`factoriopedia.gd:155`) | Medium | M |
| M4 | **Map search** for entities and items, with highlights | Partial. It searches tags only (`map_view.gd:938`) | Medium | M, mod |
| M5 | **Move a tag** by dragging it (`move-tag`) | Missing. Tags can be edited but not dragged (`map_view.gd:864`) | Low | S, mod |
| M6 | **Next and previous surface** keys, and the remote view's **back and forward** | Partial. There is a Surfaces panel; both buttons are built greyed out (`remote_frame.gd:82,89`) | Low | S |
| M7 | **Alerts**: right click to mute that kind | Partial. Click looks at it; muting is only in Alerts configuration (`alerts.gd:130`) | Low | S |
| M8 | **Zoom toward the cursor** for the world camera (2.1.13 setting) | Partial. The map zooms about the mouse; the 3D camera has no such option | Medium | S |

### Trains and spidertrons

| # | Feature | Zenith today | Use | Size |
|---|---|---|---|---|
| T1 | **Couple and uncouple** carriages while driving (`connect-train` / `disconnect-train`) | Missing | Medium | S, mod |
| T2 | **Schedule shortcuts**: Shift+click a stop on the map adds it; Ctrl+click adds a wait condition (`fast-wait-condition`); **Rename all** stops of a name (`rename-all`, 2.1.7) | Missing in `schedule_editor.gd` | Medium | M, mod |
| T3 | **Spidertron** patrol (2.1.7), follow an entity, lines to the waypoints | Partial. Select, send, queue, waypoint marks (`spider_remote.gd`) | Low | M, mod |

### Undo, planners and blueprints

| # | Feature | Zenith today | Use | Size |
|---|---|---|---|---|
| U1 | **Undo of wires and tiles** (2.0 undo covers both) | Missing. `history.lua` covers blueprints, marks, pasted settings and rotations; the client covers its own building and mining | Medium | M, mod |
| U2 | **Depleted-drill filter** in the deconstruction planner (2.1.25) | Missing; "Trees/rocks only" works | Low | S, mod |
| U3 | **Blueprint parameters** (parametrise, and the fill-in dialog when placing) | Blocked: 2.1's API has no blueprint-parameter methods (UI-DIFFERENCES: Blueprint) | Medium | blocked |

### HUD, notifications and the rest

| # | Feature | Zenith today | Use | Size |
|---|---|---|---|---|
| H1 | **Autosave indicator** | Missing. Autosave is only a server setting (`settings_window.gd:1204`) | Medium | S |
| H2 | **Achievement and recipe notifications** | Partial. "Research finished" with its sound (`factorio_ui.gd:1517`); no achievement toasts (the game is modded, so none are earned anyway), no recipe notifications | Low | S |
| H3 | **Shift+wheel scrolls sideways** in scroll panes (2.1.7) | Missing. Shift+wheel is the minimap's and the book's | Low | S |
| H4 | **Music keys** (`play-next-track`, `pause-resume-music`) | Missing. Music plays by itself (`fx/ambience.gd:178`) | Low | S |
| H5 | **Chat**: Tab completes player names | Partial. Tab completes /commands, and Up/Down walks the history (`chat_window.gd:117`) | Low | S |
| H6 | **Controller play** (Factorio's controller mode, radial menus, quick panel) | Partial. The left stick moves the character (`player_input.gd:936`), and VR has its own controls | Low on PC | L |

## Settings left out as 2D-only that do matter in 3D

UI-DIFFERENCES ("Esc menu and settings") leaves out a group of Interface settings as sprite-renderer
options. Several of them are about what the game *shows*, not how it draws sprites, and each is a gap
above or a cheap option on something Zenith already draws:

- **Show turret radius**: B2.
- **Show rail block visualisation**: Zenith draws signal blocks; there's no switch for them.
- **Show missing network icon**: Zenith has a "no network" status but no option for the icon.
- **Pick ghost item if no items are available**: the pipette's ghost cursor is always on, with no
  switch.
- **Zoom toward the cursor**: M8.
- **Undo confirmation**.
- **Show total raw in tooltips** and **mod owners in tooltips**: E5.
- **Recipe notifications**: H2.

## What is fine as it is

- **Tall entities**: 2.1's "Toggle visibility of tall entities" was taken out at the owner's word.
- **Add tag and Add ping panels**: left out by the owner's choice. M1 asks only for the keys.
- **Pause game**: blocked, since the client plays on a server.
- **Already there despite looking missing**:
  - remote-view building, opening and planners (`player_input.gd:2138`, `:1468`)
  - pipeline visualisation on hover and in Alt-mode (`pipeline_marks.gd:433`)
  - Alt-mode inserter arrows, chest contents, beacon modules and filters (`alt_arrows.gd`,
    `alt_overlay.gd`)
  - modules on ghosts (`player_input.gd:643`)
  - the keybinding conflict marks and Default button (`settings_window.gd:1091`)
- **Game rules, not interface**: 2.1 changes such as the fluid-mixing block and locomotives taking
  fuel from passengers are made by Factorio itself and should work unchanged. They weren't checked in
  a game.

## A first batch

These are small, used every session, and mostly client-only:

1. **E1**: let the special pastes through (try `copy_settings` across types in the real game first).
2. **B1**: quick pipette from the world.
3. **B2**: turret range while placing.
4. **M1**: ping keys and place-in-chat.
5. **M2**: other players on the map.
6. **I4**: type to search.
7. **T1**: couple and uncouple.
8. **H1**: the autosave indicator.

Status: all eight are built on `qol/batch1` (see [PROGRESS.md](progress/archive-0.3.x.md#qol-batch1)), each behind a switch, tested headless; none is checked against Factorio 2.1 yet.

## A second batch

The rest, but U3 (blocked: no blueprint-parameter API) and H6 (controller play, L), is built on `qol/batch2` (see
[PROGRESS.md](../PROGRESS.md#qol-batch2)), each behind a switch, tested headless, none checked against Factorio 2.1 in
a window yet: B3, B4, B5, B6, B7, I1, I2, I3, E2, E3, E4, E5, M3, M4, M5, M6, M8, T3, U1, U2, H2, H4, H5, and the
Interface settings above (missing network icon, pick ghost item, zoom towards the cursor, undo confirmation, total
raw and mod owners in tooltips, recipe notifications). T2 came with the train batch (TRAIN-GAPS S3, S4). H3 was
already Godot's own. M7 is left out: Factorio 2.1 has no right-click mute on an alert (its left click opens the Alert
overview). Also left: the rail planner's super-forced build (B5), Shift over rolling stock as an upgrade order (B7).

Each of these needs checking against Factorio 2.1 itself, as the rest of the UI was (`tools/live_check.py`,
`tools/ui_reference`), before it counts as done.
