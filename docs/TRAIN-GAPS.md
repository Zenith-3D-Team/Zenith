# Trains: what Zenith still does differently from Factorio 2.1

Branch `audit/trains`, off `qol/batch1`. [UI-PARITY.md](UI-PARITY.md) and [UI-DIFFERENCES.md](UI-DIFFERENCES.md)
cover the train windows' look; [QOL-GAPS.md](QOL-GAPS.md) has T1-T3. This report checks every train system the
player touches, as of Factorio 2.1.24 (Space Age).

## How it was checked

1. **Factorio's side:** the install's locale (`core.cfg` [gui-train], [gui-train-state], [gui-interrupts],
   [gui-train-stop], [gui-trains], [gui-train-wait-condition-description], [description-rail]), its
   `changelog.txt` (2.0.0 to 2.1.24), `utility-constants.lua` and the train and elevated-rail prototypes; the Lua
   API (LuaTrain, LuaSchedule, LuaTrainManager, the train stop and signal control behaviours); the wiki (Railway,
   Train stop, Rail signal, Locomotive, Artillery wagon, Keyboard bindings) and FFF 377, 389, 395, 403.
2. **Zenith's side:** the client (`schedule_editor.gd`, `train_window.gd`, `trains_window.gd`, `circuit_panel.gd`,
   `rail_planner.gd`, `rail_blocks.gd`, `map_layers.gd`...) and the bridge (`trains.lua`, `driving.lua`,
   `circuit_settings.lua`, `rail_planner.lua`, `map.lua`...), read with file and line.
3. Nothing was tried in a running game, so "missing" means no code for it was found. Where the API can't do
   something (no wait-condition progress, no planner route search, no block ids) it says so.

## Already as Factorio

Most of the train game is there and live-checked (`tools/live/trains_ui.py`, `trains_diff.py`):

- **Schedules:** every train wait type round-trips (time, inactivity, full, empty, has cargo, item and fluid
  count, circuit, both fuel counts, full fuel, passenger present / not, station full / not full, and the interrupt
  ones), AND/OR, dragging stations and conditions, go to a stop, temporary stops (Ctrl+click), rail records kept.
- **Interrupts:** conditions, targets with their own waits, "Allow interrupting other interrupts", unique names.
- **Train groups:** the "[n]" count, "Change train group" with joining, making, leaving and Ctrl renaming the
  group, the "Train is in a group" banner.
- **Locomotive:** Automatic / Manual, the Fuel tab, colour, "Use destination train stop color", the camera.
- **Train stop:** name with rename-all (Ctrl), colour, train limit, priority 0-255, "Trains on the way" / "Trains
  with this stop" with live cards; circuit modes on the bridge side (enable, send to train, read contents, read
  stopped train, set limit, read count, set priority, each with its signal).
- **Wagons:** cargo filters (middle click) and the limit bar; artillery auto targeting.
- **Signals:** green / yellow / red / blue in 3D, close and read on the circuit, the block colours while holding a
  signal or stop, Factorio's 2.0 signal positions.
- **Rails:** the planner with Factorio's arrows and pieces, ghosts on Shift, elevated rails with ramps and
  supports (support range 11, as the prototype), the rail layer toggle.
- **Overview:** Trains / Stations / Groups tabs, search, live cards, the empty banners.
- **Driving and stock:** Enter, WASD, J / K couple and uncouple (QOL T1), stock snapped onto rails.
- **Alerts:** train out of fuel, train has no path.
- **Rich text:** `[train=]` and `[train-stop=]` tags.

## Different or missing

Use and size as in QOL-GAPS (Use: how often a player would notice; Size: S a day, M a few days, L a week or more;
"mod": bridge work too).

### A bug first

| # | What | Zenith today | Use | Size |
|---|---|---|---|---|
| X1 | **A train stop's circuit settings never show.** The bridge always sends the generic `gui.cc` for a stop (`get_or_create_control_behavior` always gives one; `circuit_settings.lua:62` `train_stop = with_g({})`), and the circuit window takes that branch first (`circuit_window.gd:93`), which gives no rows for `train_stop` (`circuit_panel.gd:83`), so the stop's own modes (`stop_sections`) are never reached. The UI test passes because its stop message has no `cc` (`ui_area_parity.gd:770`) | Broken in a real game (from the code) | High | S |

### Schedules and interrupts

| # | Feature | Zenith today | Use | Size |
|---|---|---|---|---|
| S1 | **Wildcard signals in interrupts:** the item, fuel, fluid and signal parameters (`signal-item-parameter`...), matched against cargo, fuel, fluid or the stop's signals and put into the target's name icon and its waits; "Parameters cannot be used here" outside interrupts | Missing: the chooser's virtual list has no parameter signals (`item_picker.gd:21`) | High (the 2.0 way to run a train network) | M |
| S2 | **Interrupts are shared by name:** "+ Add interrupt" lists the existing ones to add ("No interrupts found"), editing one changes it for every train; **rename** an interrupt | Partial: only a new name can be typed (`schedule_editor.gd:402`); no rename | High | M, mod |
| S3 | **The Add / Change station dialog:** a list of stops with a typed name, "No stops with this name exist", disabled and not-accessible counts; a record's station button opens "Change station" | Partial: a drop-down to add (`schedule_editor.gd:328`); no way to change a record's stop | Medium | M |
| S4 | **Stops added from the map and the train's camera:** Shift+click a stop adds it, Ctrl+click near a rail adds a temporary stop (with "No rail nearby", "No path to destination") | Missing (QOL T2) | Medium | M, mod |
| S5 | **Conditions go green as they are met** (fulfilled and partly fulfilled frames, the station bar's progress) | Missing. The API gives no progress, but time and inactivity come from `ticks_in_station` / `tick_of_last_activity`, and cargo, fuel, passenger and station-full can be worked out from what the bridge reads | Medium | M, mod |
| S6 | **"Heading to X [N m]"**, the distance left | Partial: "Heading to X" (`trains_window.gd:520`); `LuaRailPath` has the distances | Low | S, mod |
| S7 | **A stop that doesn't exist** shown in red in the schedule; a temporary stop's default 5 s wait | Not checked in the code | Low | S |
| S8 | Time as a slider (Factorio's button opens one) | Typed seconds (UI-DIFFERENCES:470) | Low | S |

### Train stops

| # | Feature | Zenith today | Use | Size |
|---|---|---|---|---|
| P1 | **Train visualisation while placing a stop:** boxes where the wagons will stand (white, the last yellow), as long as the Interface setting "Train visualization length" | Missing (the setting was left out, UI-DIFFERENCES:602) | High | S |
| P2 | **2.1's circuit panel:** each section's red, green or both wires (`input_networks` / `output_networks`), on stops, signals and the rest | Missing everywhere (no code reads them) | Medium | M, mod |
| P3 | **Stop names on the map in Factorio's colours:** white, red when disabled, blue when full | Partial: one colour (`map_layers.gd:664`) | Low | S, mod |
| P4 | "The number of stops with this name" in the stop window | Missing; the bridge already sends `count` and `train`, unused | Low | S |

### Signals and blocks

| # | Feature | Zenith today | Use | Size |
|---|---|---|---|---|
| G1 | **Chain signals on the map** in their chain colours (blue where some exits are free) | Wrong: the map uses `signal_state`, not `chain_signal_state` (`map.lua:555`) | Low | S, mod |
| G2 | **"Show rail block visualization"** (always on) | Missing: blocks only while holding a signal or stop; `--rail-signal-blocks=off` only | Low | S |

### Train overview and the map

| # | Feature | Zenith today | Use | Size |
|---|---|---|---|---|
| O1 | **The Trains tab lists routes** ("Coal Base -> Coal Mine [2]", "[Empty]", "Manual mode") | Partial: lists All and the stations; `trl` carries no schedules (UI-DIFFERENCES:120) | Medium | M, mod |
| O2 | **The Stations tab:** "Trains: n / limit", the circuit-limit and circuit-disabled icons, "(Some stops do not have a train limit set)" | Partial: a count of trains | Low | S, mod |
| O3 | **Train paths on the map:** the open locomotive's path, and hovering a stop draws the paths of trains heading there | Missing (no code) | Medium | M, mod |
| O4 | **No path / destination full icons** over locomotives in the world (FFF-395) | Missing (no code) | Medium | S, mod |

### Rolling stock and driving

| # | Feature | Zenith today | Use | Size |
|---|---|---|---|---|
| R1 | **Rotate placed rolling stock** (R on a stopped wagon or locomotive) | Missing: R goes to world records; stock are movers (`player_input.gd:1572`) | Medium | S, mod |
| R2 | **J / K on a hovered train when on foot** | Missing (QOL T1's open item) | Low | S, mod |
| R3 | **The fluid wagon's window** | Opens nothing (`entity_ui.lua:30` `NO_WINDOW`); whether 2.1 opens one needs checking in the game | Low | S |
| R4 | **Remote driving** of a train from its window or remote view (2.0) | Greyed out "Not in the 3D client" (`train_window.gd:80`) | Medium | L |
| R5 | **Vehicle driving mode** setting: Heading or Steering | Steering only | Low | M |
| R6 | Upgrade planner and fast replace on rolling stock (2.1.7) | QOL B7 | Low | S |

### Rails

| # | Feature | Zenith today | Use | Size |
|---|---|---|---|---|
| L1 | **Obstacle avoidance** (Ctrl) and **super-forced** (Ctrl+Shift) with the rail planner | Missing: the search ignores obstacles (QOL B5); no Ctrl+Shift case in `rail_planner.gd`. The API has no planner route search, so the client's A* has to learn obstacles itself | Medium | M |

## Left as they are

- **Stop names in the 3D world:** only in the map by default (`--stop-labels=alt` for Alt-mode), the owner's
  play-test choice.
- **Hide tall entities:** taken out at the owner's word.
- **The rail planner places no signals:** neither does Factorio's.
- **Blocked by the API:** the exact wait progress of circuit conditions on other entities' signals, Factorio's
  block ids, an event when an interrupt fires.

## The batch built

X1, S1-S8, P1-P4, G1-G2, O1-O4 and R1-R3 are built on `trains/batch1` (detail in
[PROGRESS.md](progress/archive-0.3.x.md#trains-batch1)), each behind a switch, tested headless, none checked in a window or
against Factorio 2.1 with the client yet. R3 needed nothing: 2.1 opens no fluid wagon window. G2 is Factorio's
setting (on by default, gating the block colours of a held signal or stop), not an always-on view. Left for later:
R4, R5, R6 and L1.
