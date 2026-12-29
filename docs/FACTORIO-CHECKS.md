# What Factorio really does: the checks of "Closer to Factorio 1"

Answers to the 56 checks in `docs/tracker/plans/factorio-accuracy.json`, for the build cards in `factorio-accuracy-wave1.json` and
`factorio-accuracy-later.json`. Sources: Factorio's prototype data, its published docs, wiki and texts, and real headless Factorio 2.1.28
(`python tools/ui_reference/probe.py`). **Nothing here was seen in a window yet**: "implied by data" is not a look. What still needs eyes has a
ready scene in `tools/ui_reference/f3d-ui-capture/checks/`; the names are under each check.

**State:** settled = no window needed; partly = answered except what the line says; open = needs the window or two players.

## The window run

`look_run.py` does all of it by itself, in runs of at most two minutes, only while nobody uses the PC: it waits for two minutes without
keyboard and mouse, ends at the first input of a person, and goes on later where it was. Pictures and what the game said before and after each
step go to the git-ignored `art-src/closer/shots/<check>/`, e.g. `N9-8`, and `steps.jsonl` beside them.

```powershell
python tools/ui_reference/look_run.py --list    # the runs and their seconds
python tools/ui_reference/look_run.py --dry     # every step's script without a window
python tools/ui_reference/look_run.py           # waits and runs; --stop ends it
```

**On a PC nobody sits at, both games:** `closer_looks.py` runs these checks and every other look the build cards owe, in Factorio and in Zenith
with the same scripts, measures what a picture can answer, and writes one page. The points and their questions are in `tools/look/closer_points.py`.

```powershell
python tools/look/closer_looks.py --list        # every point, its seconds and state
python tools/look/closer_looks.py --headless    # no window: every scene builds and is there in both games
python tools/look/closer_looks.py               # all that is left; --only <points>; the first input of a person ends it
```

The page is `art-src/closer/looks-page/index.html`, the answers `results.json` beside it. The first run needs Factorio with Space Age, Godot 4.8, the
Zenith model pack (`models/Zenith.zip`), the native library built, and for the mouse steps an unlocked screen of at least 1920x1080 at 100 % scaling.

Single scenes: `capture.py --fresh --only <step>` and `hover.py --fresh --only <step>`; both open a window at once, and `hover.py` takes over
the mouse. Not in it: what needs ears, two players, or a train set up by hand (N9 15 and 16).

Click positions in the mouse steps are partly estimates (no earlier pictures of Factorio's windows were at hand): look at those pictures first.

## Found on the way, on no card yet

- **Other forces on the map:** the map draws other forces' buildings live in every charted chunk, seen or not, and a friendly force in enemy red (`mod/factorio-3d-bridge/scripts/map.lua`, `run_chart_strip` / `chart_step`); player positions (`players.lua`, `positions`) go out without a force test. Only matters with more than one force; touches the no-cheating bound.
- **Vehicle trunks:** cars, tanks and spidertrons take slot filters in Factorio; Zenith had them on cargo wagons only. Built, needs a look: middle click on a trunk's slot (no red bar: the wiki's "Stack" page names only chests and wagons).
- **Rail planner:** Shift over rail on the other level places ramps and supports; Zenith's Shift makes ghosts.
- **Weather:** Gleba rain and Aquilo snow are missing; Aquilo has haze in Zenith and no fog in Factorio.
- **Build puff:** placing a building shows a short puff of smoke in Factorio. Built (`--build-smoke`), for vehicles too; needs a look.
- **Corpses of players** could only be mined. Built, needs a look: a click opens one like a chest, single things can be taken (nothing put in: whether Factorio allows that is not known). Open: Ctrl+click on one does nothing in Zenith; what Factorio does is not known.
- **Reveal:** spidertrons (3 chunks) and cargo landing pads (4) reveal the map in Factorio's data; the bridge does not count them.

## A6 · Building and keys

### 1. Paste, hold the button and drag sideways

**Open.** Not settled by any published source seen. A paste is a held blueprint, so repeats edge to edge along the drag are expected but unproven; Ctrl+Z grouping is unknown.

- Zenith today: client/scripts/player/player_input.gd:791-793 pastes once per click and clears _lmb_down, so a drag adds nothing
- Card: A1 row 5 waits for the window
- Evidence: changelog, core locale, wiki Blueprint and Controls say nothing on dragging a paste
- Still needs: window (`acc_building_paste_drag`)

### 2. Press Q over iron ore and over a crude oil patch

**Partly.** Q on a resource gives a mining drill, the fastest one available. What 'available' means with none or only a burner drill owned, and whether crude oil gives a pumpjack, is not stated.

- Zenith today: Q over ore or crude oil takes the fastest mining drill you have, with none the fastest unlocked (client/scripts/player/player_input.gd _terrain_pipette, drill_pick; setting `interface/pipette_terrain`)
- Card: A2: resources become a real extra row (drill into hand), not nothing
- Evidence: core.cfg [controls-description] pipette = 'For resources it will select the fastest available mining drill'; changelog 2.0.45: fixed pipette on resources putting the burner drill signal in the cursor
- Still needs: window (`acc_building_q_resource_none`, `acc_building_q_resource_owned`, `acc_building_q_resource_burner`)

### 3. Press Q over an item lying on the ground

**Partly.** Factorio has 'smart pipette for items on the ground' (2.0.29), so Q picks that item. With none owned, whether a ghost cursor appears is not stated.

- Zenith today: Q over an item on the ground picks that item (client/scripts/player/player_input.gd _terrain_pipette; setting `interface/pipette_terrain`)
- Card: A2 row 3 confirmed as needed; only the none-owned case is open
- Evidence: changelog 2.0.29: 'Added smart pipette for items on the ground'
- Still needs: window (`acc_building_q_ground_none`, `acc_building_q_ground_owned`)

### 4. Use the artillery remote from the map and the remote view

**Partly.** A click on the map fires, as in the world. Manual turret range is 224 x 2.5 = 560 tiles (minimum 32); range overlay colour is (0.12, 0.0375, 0.0375, 0.15) and flares are orange on the map. Another surface in remote view and the cursor/ring look are open.

- Zenith today: a click in the world or on the map fires, on the character's own surface only; a double click on the map is one shell (client/scripts/ui/factorio/map_view.gd _remote_click); while it is held the map rings the force's artillery turrets' reach (map_layers.gd _draw_artillery)
- Card: A4 row 1 confirmed; A4 row 3 (other surface) waits for acc_building_artillery_other
- Evidence: base locale: 'Allows firing artillery manually from the map or the world'; wiki Artillery_targeting_remote: click on the map or in the world; changelog 0.16.29: build rebinding fired artillery twice in map view; gun artillery-wagon-cannon range=224 min_range=32; artillery-turret manual_range_modifier=2.5; utility-constants artillery_range_visualization_color; artillery-flare map_color={1,0.5,0}
- Still needs: window (`acc_building_artillery_map`, `acc_building_artillery_other`)

### 5. Alt+B, select, confirm: where does the blueprint go

**Partly.** The new blueprint replaces the blank one in the cursor, so it stays in the hand. What Q then does with it (lost or moved to inventory) is open; the item is only-spawnable, not only-in-cursor.

- Zenith today: the new blueprint goes into the inventory and is held from there; Q empties the hand and it stays in the inventory (client/scripts/ui/factorio/factorio_ui.gd hold_new_blueprint; setting `interface/new_blueprint_in_hand`)
- Card: A5 row 1 confirmed (keep it in the hand); Q behaviour from the window
- Evidence: wiki Blueprint: the created blueprint 'will replace the empty blueprint in the player's cursor'; blueprint flags = not-stackable, spawnable (no only-in-cursor)
- Still needs: window (`acc_building_alt_b`)

### 6. Press E with each small window open

**Partly.** E is 'Confirm window': every green button can be confirmed with it, so the blueprint setup, map tag and rename windows keep the change. A chest has no confirm and E just closes it (changes are immediate). What E does while a text field has focus is open.

- Zenith today: E presses the confirm button of a blueprint, map tag, import or undo window; with a text field focused it types an e (client/scripts/ui/factorio/factorio_ui.gd confirm_top; setting `interface/e_confirms`). Rename boxes confirm with Enter only
- Card: A5 row 3 confirmed (E confirms); focused-field rule from the window
- Evidence: base locale e-confirm tip: 'All the green buttons in the game can be confirmed using __CONTROL__confirm-gui__'; wiki Controls / core.cfg confirm-gui = 'Confirm window'; tips-and-tricks-simulations e_confirm presses confirm-gui to accept a logistic request
- Still needs: window (`acc_building_alt_b`, `acc_building_e_train_stop`, `acc_building_e_map_tag`)

### 7. Ctrl+Shift drag with a deconstruction planner

**Partly.** Plain marks what the filter allows (trees-only: only trees, even super-forced), Shift cancels (orange box), Ctrl+Shift is super-forced: everything not filtered out, including tiles and hidden tiles, with the same red box. By script, super-forced added the hidden-tile mark on bare concrete but did not add tiles where entities were in the area.

- Zenith today: Ctrl+Shift+drag marks super-forced (`decon` `sf` 1, `super_forced` of `deconstruct_area`; client/scripts/player/player_input.gd _super_decon), Shift cancels
- Card: A5 row 4 should be built: today Ctrl+Shift does the opposite. `sf` on decon maps to deconstruct_area super_forced; check the tile case in the window
- Evidence: changelog 2.0.7: super forced deconstruction takes entities, tiles and hidden tiles not filtered out; probe: trees_and_rocks_only, plain and super_forced mark only the tree; probe: unfiltered bare concrete over landfill gives 1 proxy plain, 2 super_forced; probe: with a belt in the area, super_forced did not mark concrete (tile mode normal); deconstruction-planner select and super_forced_select border_color=(255,24,24); alt_select=(239,153,34); core.cfg: 'Select for super-forced deconstruction'
- Still needs: window (`acc_building_decon_trees`, `acc_building_decon_all_plain`, `acc_building_decon_all_super`)

### 8. Three quick ones in Zenith and Factorio side by side

**Partly.** (a) open: blueprint placement over a yellow belt only upgrades super-forced; the hand path needs a mouse. (b) C is Next weapon; the tank has cannon, machine gun, flamethrower. (c) car, tank and spidertron trunks support slot filters, middle click = toggle filter. (d) wire chaining from B: open.

- Zenith today: (a) mod/factorio-3d-bridge/scripts/building.lua:671-734 plain ghost over the belt creates nothing and refuses; (b) client/scripts/player/player_input.gd:1745 cycles guns with ammo; (c) client/scripts/ui/factorio/factorio_ui.gd filters cargo wagon and trunk slots; (d) client/scripts/player/wire_tool.gd:151 chains from B
- Card: new rows: trunk slot filters (c differs, settled); shift-click upgrade ghost (a, probably differs, confirm with window)
- Evidence: wiki Controls: next weapon = C; car prototype tank guns = tank-cannon, tank-machine-gun, tank-flamethrower; probe: car_trunk and spider_trunk supports_filters()=true and set_filter works; core.cfg toggle-filter description; probe: build_blueprint fast belt over yellow: normal/forced no change, superforced upgrade mark; probe: create_entity entity-ghost fast belt over yellow belt returns nil
- Still needs: window (`acc_building_shift_belt_owned`, `acc_building_shift_belt_ghost`, `acc_building_tank_c`, `acc_building_wire_chain`)

## N9 · Wires, trains, beacons

### 1. Constant combinator with Alt-mode on: are its signals drawn?

**Partly.** Not by default: Factorio's changelog (0.13) says "Additional alt mode information can be turned on in the options menu", which is the interface setting 'Show combinator settings in Alt-mode'; the prototype gives the icon scale 0.7. How many icons, their order, and whether one switched off shows them need the window.

- Zenith today: the same setting, off by default: the first four signals of a constant combinator's active sections.
- Card: N2 row 5 waits on the picture. capture.py's config.ini has default interface settings, so the picture shows the default.
- Evidence: core.cfg show-combinator-settings-when-detailed-info-is-on=Show combinator settings in "Alt-mode"; constant-combinator.icon_draw_specification = {scale 0.7}, no icons_positioning; probe networks_constant: 1, 3, 8 signals and one disabled set
- Still needs: window (`scene networks_constant`)

### 2. Combinators: what shows on the entity and in Alt-mode?

**Partly.** Implied by data: each arithmetic/decider/selector combinator has a glowing per-direction display symbol sprite (30x22 at scale 0.5) and every combinator a glowing activity LED per direction. Input is the back half (south when facing north), output the front. Wiki: Alt-mode shows input and output. Unpowered look and the Alt arrows need the window.

- Zenith today: the symbol and the LED, dark without power, and Factorio's indication arrow at the input and the output in Alt-mode (which picture and where are to be seen).
- Card: N2 rows 2-4: symbol and LED sprites confirmed to exist; powered-only and arrow look pending.
- Evidence: arithmetic-combinator.plus_symbol_sprites etc., draw_as_glow=true; activity_led_sprites + activity_led_light_offsets on all four; input_connection_bounding_box y 0..1, output y -1..0; wiki Constant_combinator history 0.13.0; probe: 24 powered report working, 24 unpowered no_power
- Still needs: window (`scene networks_combinators`, `scene networks_unpowered`)

### 3. Wired entities: is there a connector box, and a light on walls by gates?

**Partly.** Chest, inserter, belt, lamp and wall have circuit_connector graphics (connector box, wire pins, LEDs) with their own wire points; gates have none. A wall only takes a circuit wire when it stands beside a gate. Such walls have red and green diode sprites with small lights (size 1, intensity 0.2, from darkness 0.3); default output signal G. Whether the box shows only once wired needs the window.

- Zenith today: a small yellow box where the wires end, once wired; a wired wall beside a gate is lit green while the gate opens or is open, else red (which colour means what isn't published anywhere: to be seen).
- Card: N1 row 4 and N2 rows 6-7: build them; a lone wall must not accept a wire (check wire_tool.gd takes()).
- Evidence: *.circuit_connector.sprites / points.wire; stone-wall.wall_diode_red/green + wall_diode_*_light_*, default_output_signal signal-G; probe: get_wire_connector on a lone wall returns nil, on a wall beside a gate not nil
- Still needs: window (`scene networks_wired`)

### 4. Hover a wired pole and a combinator: which wires are highlighted, and how?

**Partly.** Hovering highlights all wires connected to that entity (its own, not stated to be the whole network). Shift+click on a pole removes copper cables first, the next one removes the red and green wires. The highlight uses core's wire-highlight sprite for all three colours; its look needs the window.

- Zenith today: No hover highlight; Shift+click only removes copper (client/scripts/player/wire_tool.gd:171, mod/factorio-3d-bridge/scripts/wiring.lua:184-203).
- Card: N3: add the second Shift+click (circuit wires) and highlight of the hovered entity's own wires.
- Evidence: core.cfg:1512 remove-pole-cables='...starting with electric wires and then circuit network wires.'; wiki Circuit_network: hover highlights wires of the item; two Shift+clicks; utility-sprites copper/red/green_wire_highlight = core wire-highlight.png
- Still needs: mouse (`hover networks_wires_look`, `hover networks_wires_shift1-3`)

### 5. Beacon: area on hover and in hand, and what the tooltip says about beacons

**Partly.** A beacon (3x3) with supply_area_distance 3 covers 9x9 and its area shows on hover (radius picture). The machine tooltip has header 'Beacons:' with a line per kind '[icon] xN (P% each)', and 'Potential beacons:' exists. Beacon modules draw in Alt-mode when the beacon is selected. Colour, area while held and marking of machines need the window.

- Zenith today: Prints 'Beacons: %d' (client/scripts/ui/factorio/entity_info.gd:1396); no beacon area (client/scripts/player/cursor_overlay.gd:232 marks_for has none).
- Card: N4 row 1: add the 9x9 area; tooltip wording is header plus '×n (x% each)' line.
- Evidence: beacon.supply_area_distance=3, radius_visualisation_picture, profile 1,0.7071,0.5773,0.5..., beacon_counter same_type; core.cfg:1909-1912; changelog 2.1.7 line 920; wiki Beacon: area seen on hover; probe: assembler reached at centre offsets 3-5, not at 6
- Still needs: mouse (`hover networks_beacon_hover`, `hover networks_beacon_held`, `hover networks_beacon_held_machine`)

### 6. Hold a pipe between two different fluids: preview colour and message

**Partly.** Manual placement is refused for a pipe or tank that would join water and oil. The game's strings are 'Cannot mix fluids.' and 'Cannot connect pipelines with different fluids'; which shows, the preview colour and the chest's coverage need the window.

- Zenith today: Preview checks only footprint (client/scripts/player/player_input.gd:3726) and the refusal says "Can't place that there" (mod/factorio-3d-bridge/scripts/building.lua:539).
- Card: N4 rows 2-3: preview red and the mixing message.
- Evidence: probe can_place_entity manual: pipe between water and oil false; storage-tank two fluids false, same fluid true; core.cfg:247 action-leads-to-fluid-mixing, :395 mixing-fluids; changelog 2.1.7: fluid mixing warnings
- Still needs: mouse (`hover networks_mix_pipe`, `hover networks_mix_tank`, `hover networks_mix_underground`, `hover networks_chest_hover`)

### 7. Hold a wagon near a parked train: the 'will attach' graphic

**Partly.** A green graphic shows a connection between the train and the held stock (wiki). Coupled wagons sit 7 tiles centre to centre (joint 4 + connection 3); by script, a wagon made under 8 tiles away snapped to 7 and joined. The distance at which the cursor graphic appears needs the window.

- Zenith today: No attach graphic for held rolling stock; only J/K couple keys (client/scripts/player/player_input.gd:678).
- Card: N4 row 4: draw a green connection when within snap range.
- Evidence: wiki Railway, Trains section; utility-constants.train_visualization: connection_distance 3, joint_distance 4, box 1.6x6, colours white/yellow/grey; probe: offsets 5-7.5 -> 2 carriages at 7; 8 and up -> 1
- Still needs: mouse (`hover networks_wagon_attach`)

### 8. Train stop lights through every state

**Partly.** Wiki: solid when free; alternate blinking when a train is approaching or passing; both blink together when a train is stopped; no lights when the stop is invalid; blinking red when disabled by circuit. Frame length is 20 ticks (period about 40 implied). Non-red colours, limit 0, disabled with a train stopped, and passing need the window.

- Zenith today: No stop lights: client/scripts/world/signal_lights.gd:38 covers signals only; the mod has no train-stop state in movers.lua STATE_OF.
- Card: N5 rows 1-2: patterns as above. 'Passing' is a state of its own in the wiki; the card's code 2 (trains_count > 0) is not shown to cover a train that only passes: check it. Disabled needs its own code (status), limit 0 does not show in status.
- Evidence: wiki Train_stop, Indicators section; train-stop.animation_ticks_per_frame = 20; light1/light2 each have picture and red_picture, light intensity 0.2 size 2; probe: no rail -> connected_rail nil, status not_connected_to_rail; unfuelled train heading there -> trains_count 1, no stopped train, state on_the_path; waiting -> get_stopped_train set; circuit off -> disabled_by_control_behavior, and a train already stopped
- Still needs: window (`acc_trains_stop_lights_night`, `acc_trains_stop_lights_blink (24 frames, 5 ticks apart)`)

### 9. Train lights at night: front, rear and stand-by

**Partly.** Only the locomotive has headlights (two, warm white, 0.6 tiles either side). Locomotives and all wagons define red back lights (shift +3.5) and blue stand-by lights (shift -3.5). All start at darkness 0.3. Which carriage shows them in which case is engine behaviour and needs the window.

- Zenith today: Headlights only: client/scripts/world/movers.gd:1123-1139 (two SpotLight3D, on by night alone); no rear or stand-by lights.
- Card: N5 row 3: add red back lights and also blue stand-by lights, for wagons as well as locomotives; the on/off rule waits for the pictures.
- Evidence: locomotive.front_light: 2x oriented, color 1,0.9,0.9, intensity 0.6, shift y -16, minimum_darkness 0.3; back_light color 1,0.1,0.05 intensity 0.6 on locomotive, cargo-, fluid-, artillery-wagon; stand_by_light color 0.05,0.2,1 intensity 0.5 on the same four; probe: the scene's trains reach wait_signal, wait_station and manual_control as labelled
- Still needs: window (`acc_trains_night_lights_all`, `acc_trains_night_lights_moving (3 frames)`)

### 10. Cargo wagon doors: when do they open?

**Partly.** Only the cargo wagon has doors (horizontal and vertical, 8 frames, opening and closing sounds); fluid and artillery wagons have none. All wagons have an icon_draw_specification, so Alt-mode icons over them are implied. When doors open and close needs the window.

- Zenith today: The Placeholders pack's cargo wagons open their doors whenever the train waits at a station (client/scripts/world/wagon_doors.gd stands_open(), the one place for the rule; the door sounds follow it). A guess until the window run.
- Card: N6: fluid and artillery wagons drop out of the doors work; rule (on arrival or only while loading) still open.
- Evidence: cargo-wagon.horizontal_doors/vertical_doors frame_count = 8; door_opening_sound, door_closing_sound; fluid-wagon, artillery-wagon: no door fields; icon_draw_specification present on wagons; probe: trains arrive, inserters load 25 then 60 plates in the wait, the pump fills the fluid wagon, trains leave
- Still needs: window: acc_trains_doors_run (40 frames, 15 ticks apart: one side working, idle, none, pump) / acc_trains_doors_alt

### 11. Beacon colours by module

**Partly.** Light tint is the module's secondary beacon_tint, mixed across modules: speed light blue (0.39,0.98,1), efficiency green (0.37,1,0.37); primary is used on parts of the module slot pictures. No modules tint is red. A beacon takes only speed and efficiency modules. The tinted and module parts are not 'always_draw', so an unpowered beacon is implied to be dark.

- Zenith today: Beacon animates with no module tint: client/scripts/world/anim.gd:68; modules show only on hover (alt_overlay.gd:56).
- Card: N7 row 2: colours and the mix rule come from the prototypes; red when empty; only speed and efficiency to handle for base modules.
- Evidence: beacon.graphics_set.apply_module_tint = secondary, module_tint_mode = mix, no_modules_tint = [1,0,0]; speed-module*.beacon_tint secondary = 0.388,0.976,1, primary 0.441,0.714,1; efficiency secondary 0.37,1,0.37, primary 0,1,0; beacon.allowed_effects = consumption, speed, pollution; animation_list beacon-light apply_tint = true, always_draw = false; probe: powered row has energy, unpowered row 0
- Still needs: window (`acc_trains_beacons_alt_off`, `acc_trains_beacons_anim (4 frames)`, `acc_trains_beacons_night`)

### 12. Heat glow from cold to hot

**Partly.** Heat pipe, reactor and heat exchanger glow from 350 C (heating tower from 50); maximum 1000. The exchanger makes steam from 500. The glow grows with temperature: measured in Factorio's window on heat pipes by day, 0.23, 0.52 and 1 of the whole at 500, 700 and 1000 C. The other machines' pictures are still owed.

- Zenith today: heat pipes, heat exchangers, reactors and the heating tower glow by degree, from their prototype's minimum_glow_temperature to its max_temperature (client/scripts/world/anim.gd `HEAT_RANGE`; --heat-glow=onoff: heat pipes whole from 350).
- Card: N7 rows 3-4: threshold 350 confirmed for all three; the grading confirmed for heat pipes only.
- Evidence: heat_buffer.minimum_glow_temperature = 350 on heat-pipe, nuclear-reactor, heat-exchanger; 50 on heating-tower; max_temperature = 1000; heat-exchanger min_working_temperature = 500; probe: scene holds 300/360/400/600/900/1000 C steady
- Still needs: window (`acc_trains_heat_day`, `acc_trains_heat_night`)

### 13. Stop names and tank windows in the 2D game, for the owner's decision

**Partly.** On the map stop names are white, red (0.9,0.2,0.2) disabled, blue (0.5,0.5,0.9) full, with a 'Toggle stop names' button. A storage tank has a small window in its picture through which the liquid is seen. Whether names are drawn in the world (Alt on/off) and what the tank GUI shows need the window.

- Zenith today: World names opt-in (stop_labels.gd, --stop-labels=alt); tank level window off by default (fluids_power.gd:30-31, --tank-window=on); map colours built (--map-stop-colors).
- Card: N8: option B (window) has Factorio behind it; option C waits for the alt_off/alt_on pictures.
- Evidence: core utility-constants.lua:228-230 chart_train_stop_*_text_color; core locale toggle-station-names=Toggle stop names; storage-tank pictures.window_background, fluid_background, flow_sprite, gas_flow; window_bounding_box; flow_length_in_ticks = 360; wiki Storage_tank; probe: stops free/limit 0/disabled and tanks 0, 2500, 12500, 25000 built
- Still needs: mouse (`acc_trains_names_alt_off`, `acc_trains_names_alt_on`, `hover acc_trains_names_windows (tank GUI)`, `hover acc_trains_names_map (run after the windows step)`)

### 14. Rail planner: Shift over the other level places ramps and supports?

**Partly.** Wiki: holding Shift and targeting rail on the other level places the ramps and supports needed to reach it; G switches the level the path ends on.

- Zenith today: with a rail end picked, Shift on rail of the other level paths to it with a ramp and supports, as ghosts (client/scripts/player/rail_planner.gd rail_on_other_layer, find_path_to_layer; `--rail-shift-layers=off`: Shift only makes ghosts); elsewhere the toggle (G) sets the level the path ends on.
- Card: built; the window run only confirms the look.
- Evidence: wiki Railway, Elevated rails section; elevated-rails locale: toggle-rail-layer switches ground/elevated in rail building mode; probe: the elevated and ground rails of the scene build
- Still needs: mouse (`hover acc_trains_rail_shift (arrows, plain, shift held, clicked)`)

### 15. Window check of the trains batch: schedules and interrupts (S1-S8, X1)

**Open.** Needs the window. Window script (Zenith beside real Factorio 2.1, same save; screenshot both each step). Build: straight track, two stops A and B with rails joined in a loop, one fuelled locomotive plus cargo wagon, a second train. X1: click a stop wired to a constant combinator. See: circuit panel with enable/disable, send to train, read contents, read stopped train, set limit, read count, set priority. Factorio: same list. S1: locomotive > add interrupt > target and condition choosers. See the item, fluid, fuel and signal parameters only there; a target name with the wildcard icon; train fires it. S2: give both trains one interrupt ('Add interrupt' lists existing), rename it in one; other train shows the new name and edits. S3: 'Add station' and click a record's station name. See a searchable window titled Add/Change station, unreachable stops red. S4: with the locomotive window open, Shift+click a stop on the map (added), Ctrl+click near a rail (temporary stop, 5 s wait); same on the locomotive camera. S5: wait condition time 30 s; see it fill and turn green, then the train leaves. S6: while driving, see 'Heading to B [N m]' falling; compare N. S7: delete/rename B without renaming schedules, and disable all B stops: the record turns red. S8: click a time condition's value: a slider opens, 0-300 s. Note Factorio's slider range.

- Zenith today: All items built, each behind a switch (archive-0.3.x.md:3041-3075).
- Card: none until fails are found; S8's 0-300 s range is still unconfirmed against Factorio.
- Evidence: docs/TRAIN-GAPS.md:119-124 and docs/progress/archive-0.3.x.md#trains-batch1: built, tested headless only; client tests cover the dialogs, slider and switches (client/tests/ui_area_parity.gd _train_dialogs, _interrupts); not re-run here; tools/live/trains_ui.py, trains_diff.py cover interrupts round trip, groups, wait types; not re-run (probe.py only)
- Still needs: window

### 16. Window check of the trains batch: stops, signals, overview, stock

**Open.** Needs the window. Window script (same setup; add rail signal, chain signal, three stops with one name, a train with no path, a stop with limit 0). P1: hold a train stop over rail: wagon boxes (white, last yellow), count follows Settings > Interface 'Train visualization length' (default 5). P2: stop, signal, combinator circuit panels: red and green wire ticks per section. P3: map: stop names white, red disabled, blue full. P4: stop window shows [3] stops with this name. G1: map chain signal colours (blue when some exits are free; red when circuit-closed). G2: turn 'Show rail block visualization' off: holding a signal colours no blocks. O1: trains overview (side menu button), Trains tab: routes 'A -> B [2]', [Empty], 'Manual mode'. O2: Stations tab 'Trains: n / limit', circuit icons, limit note. O3: open a locomotive: its path on map and minimap; hover a stop: paths of trains heading there. O4: no-path icon flashes over a locomotive; destination-full shows with Alt on. R1: R on a lone stopped wagon turns it. R2: on foot, hover a train, J couples, K uncouples. R4: locomotive window remote-driving button, drive with WASD from the window/remote view. R5: Settings vehicle driving mode Heading vs Steering on a train. Compare both with Factorio.

- Zenith today: P1-P4, G1-G2, O1-O4, R1-R2 built behind switches; R3 needs nothing; R4/R5 were built later (client/tests/train_remote_heading_test.gd), so TRAIN-GAPS' 'left for later' is stale.
- Card: none until fails are found; docs/TRAIN-GAPS.md should drop R4/R5 from 'left for later'.
- Evidence: docs/progress/archive-0.3.x.md#trains-batch1; client/tests/train_vis_test.gd (P1, G2), ui_area_map_menus.gd _map_train_paths (O3), ui_area_parity.gd _trains_overview_lists (O1), ui_area_build.gd (R1, stock keys); not re-run here; tools/mod_tests not run: Python module lupa is missing on this PC's python; client/tests/train_remote_heading_test.gd covers R4 and R5; not re-run
- Still needs: window

## U9 · Windows

### 1. Hover a queued technology: note the red button's place, size and tooltip

**Partly.** Hovering a queue slot shows a red button that removes it; Shift+click or double-click in the tree or list queues a technology without selecting it (wiki). The button's style is a red_button 32x20; its place and the tooltip need the window.

- Zenith today: client/scripts/ui/factorio/research_window.gd:707 a click only selects; :807 queue slots have no hover button
- Card: U1: both rows confirmed by wiki/data; button size 32x20 for U1 row 2; position still open
- Evidence: wiki.factorio.com/Research; core style.lua research_queue_cancel_button = {parent=red_button, size={32,20}, padding=-4}; style research_queue_table: slots 72x100, 12 extra spacing after the first
- Still needs: mouse (`acc_windows_a_queue_hover`, `acc_windows_a_queue_clicks`)

### 2. Queue three technologies and move the last to the front: drag, or buttons?

**Partly.** Implied by data: queue slots are moved by dragging a 40x20 drag handle drawn on the technology slot. The locale also has 'Move forwards'/'Move backwards' and 'Can't move due to prerequisites.', so there may be buttons or tooltips too. By API the current research can be moved, and its progress is kept.

- Zenith today: client/scripts/ui/factorio/research_window.gd:807 _refresh_queue: no drag, no move; bridge has no research_move
- Card: U1b row 2: build drag (by handle); check the pictures for extra buttons before coding
- Evidence: style research_queue_drag_handle = draggable_space 40x20, used as technology slot drag_handle_style; core.cfg [gui-technology-queue] move-forwards, move-backwards, cannot-move-because-of-prerequisite; probe: research_queue rewritten with the current moved back: new front progress 0, moved back 0.5
- Still needs: mouse (`acc_windows_a_queue_hover`, `acc_windows_a_queue_move`)

### 3. Launch the first rocket without Space Age: screenshot the screen that follows

**Partly.** A server with no player does not wait: game.finished is true for only 1-2 ticks, then false with finished_but_continuing true by itself, and ticks go on (Space Age ending via the real scenario script, silo-script's calls, and a loss with can_continue=false). Without Space Age the screen is set by freeplay.lua: title gui-game-finished.victory, victory-message, 4 bullet points, victory-final-message, victory.png; its buttons and whether a player's game pauses need the window. silo-script fires on on_rocket_launched; Space Age fires on reaching solar-system-edge.

- Zenith today: no win handling at all: no game.finished / on_pre_scenario_finished anywhere in mod/factorio-3d-bridge
- Card: U2 row 1: a 60-tick poll of game.finished misses the win on a headless server, and 'cont 1 never shows it' would suppress every screen there; trigger on on_pre_scenario_finished (deduplicated). U2 row 3 (win_continue) can be dropped for a player-less server.
- Evidence: probe --speed 1: set tick 32 fin=true cont=false; tick 33 fin=false cont=true; probe: real space_finish_script trigger (victory location set to nauvis) -> same; probe: after continuing, set_game_state{game_finished=true} is ignored without reset_game_state; data/base/script/freeplay/freeplay.lua init_ending_info; core/lualib/silo-script.lua; core.cfg [gui-game-finished] continue, finish
- Still needs: window (`acc_windows_a_victory (run alone, --timeout 90)`)

### 4. With a tiny test mod, log when on_pre_scenario_finished fires in freeplay

**Partly.** It fires on the first update after set_game_state (same tick number, not inside the call), with finished=true, continuing=false. With no player it fired 1 to 3 times in consecutive ticks before the server continued by itself. With a connected player: window.

- Zenith today: the bridge does not register on_pre_scenario_finished
- Card: U2 row 1: use this event as the trigger and deduplicate repeats
- Evidence: probe --bridge --speed 1: Space Age trigger PRE at ticks 7,8,9; silo calls at 13,14; probe trace: single PRE at tick 32 in another run; events.html on_pre_scenario_finished {player_won}
- Still needs: window (`acc_windows_a_victory`)

### 5. Open the signal chooser on a decider, a constant combinator and a train condition

**Partly.** Implied by data: tabs are item groups, so planets and asteroid chunks sit under Space (subgroups planets, space-material), qualities under Other (Unsorted) in subgroup qualities, virtual signals under Signals, recipes and entities under their own subgroup's group. Which kinds each entity's chooser offers, and the quality row, need the window.

- Zenith today: every kind in nearly every chooser, from the bridge's `sigx`; the rule per chooser is the table CHOOSERS in client/scripts/ui/factorio/signal_kit.gd
- Card: U3 rows 2-3: place new kinds by prototype group/subgroup; per-chooser kinds still open
- Evidence: item-subgroup planets.group = space; space-material.group = space; qualities.group = other; virtual-signal subgroups are in group signals
- Still needs: mouse (`acc_windows_a_chooser_api`, `acc_windows_a_chooser_decider`, `acc_windows_a_chooser_constant`, `acc_windows_a_chooser_train`)

### 6. With an entity destroyed off screen, hover its alert in the world and on the map

**Partly.** Hovering an alert enlarges its icons on the map and shows arrows at the screen edges pointing at the entities (wiki). The arrow sprite is alert-arrow 42x55 at scale 0.5; no growth factor for the icons is in the data (default_alert_icon_scale 0.5 is the normal size).

- Zenith today: client/scripts/ui/factorio/alerts.gd:178 _button has no hover handling; map_marks :258 has one size
- Card: U4a row 1: use alert-arrow.png at 0.5; row 2 size factor and arrow count still open
- Evidence: wiki.factorio.com/Alerts; utility-sprites alert_arrow size {42,55} scale 0.5; utility-constants default_alert_icon_scale = 0.5
- Still needs: mouse (`acc_windows_a_alert`, `acc_windows_a_alert_map`)

### 7. Screenshot each warning icon over its entity with the status its window shows

**Partly.** Statuses (headless): frozen=frozen (burners do not freeze); biochamber without nutrients and captive spawner without food both read no_fuel (their icons come from the burner_usage prototype: nutrients-icon-red, food-icon-red); assembler with no pole reads no_power with is_connected_to_electric_network false; roboport short of energy reads low_power (not recharging_after_power_outage); fluid: chemical plant fluid_ingredient_shortage, flamethrower turret no_input_fluid, drill on uranium missing_required_fluid; whole over-long pipeline is pipeline_overextended. Lightning has no status. Overextended picture is utility sprite pipeline_disabled_icon = fluid-icon-red.png. Which icon each case actually draws needs the window.

- Zenith today: client/scripts/ui/factorio/alert_icons.gd:22-39 has no frozen, fluid, nutrients, food, recharge or lightning icon; mod/factorio-3d-bridge/scripts/alerts.lua:315 maps no_fuel, so a biochamber or spawner gets the fuel icon; the pipeline picture already matches
- Card: U4b row 9: status alone cannot pick nutrients or food; choose by the prototype's burner usage on no_fuel (no new status needed). Recharge must not rely on recharging_after_power_outage.
- Evidence: utility-sprites pipeline_disabled_icon = fluid-icon-red.png (pipeline-disabled-icon.png exists on disk but no utility sprite uses it); burner-usage.food.icon = food-icon-red.png; burner-usage.nutrients.icon = nutrients-icon-red.png; no_fuel_status = entity-status.no-food / no-nutrients; probe facts:windows_b_icons, windows_b_frozen, windows_b_pipeline (341 pieces of one 341-pipe line overextended); runtime-api defines.entity_status has no no_food, no_nutrients or lightning value; utility-sprites lightning_warning_icon = endangered-by-lightning.png; endangered-by-lightning-red.png is referenced by no published Lua
- Still needs: window (`windows_b_icons`, `windows_b_pipeline`, `windows_b_frozen`, `windows_b_lightning`)

### 8. List which text boxes have the icon button and what its selector offers

**Open.** The wiki says chat and many other text boxes have a button at the right edge opening a selector of recipes, items, fluids, virtual signals and entities; it does not list the boxes, and no published data does. Map tag box has no scripted way to open.

- Zenith today: client/scripts/ui/factorio/schedule_editor.gd:845-880 is the only rich-text icon button
- Card: none until the pictures: U5 row 55 box list is checked against them
- Evidence: wiki Rich_text page; runtime-api: textfield and text-box attribute icon_selector
- Still needs: window: windows_b_selector / windows_b_speaker / entity_programmable_speaker / entity_display_panel / entity_arithmetic_combinator / entity_train_stop / entity_locomotive / item_blueprint / chat_open / click_train_group / manual: add a map tag in map view; click the pencil on a train stop name and a blueprint name

### 9. In the editor, open a loader, infinity chest and pipe, linked chest, energy interface

**Open.** All five build headless; loader has 5 filter slots and filter mode none by default. infinity-chest, infinity-pipe and linked-chest have gui_mode admins (hidden items), energy interface gui_mode all, so no editor is needed to open them as admin. The windows' contents need the window.

- Zenith today: mod/factorio-3d-bridge/scripts/entity_ui.lua:21 lists electric-energy-interface among kinds; no loader, infinity or linked window
- Card: none until the pictures (U6)
- Evidence: infinity-container.infinity-chest.gui_mode = admins; linked-container.linked-chest.gui_mode = admins; electric-energy-interface.gui_mode = all; probe facts:windows_b_editor: filter_slots 5, filter_mode none
- Still needs: window (`windows_b_open_loader`, `windows_b_open_infinity_chest`, `windows_b_open_infinity_pipe`, `windows_b_open_linked_chest`, `windows_b_open_energy_interface`)

### 10. With a mod that has all three kinds of setting, screenshot Mod settings' three tabs

**Partly.** Tabs are Startup, Map, Per player; Startup cannot be changed while a game runs; Map and Per player can. The console can change settings.global (all settings), a mod only its own. The bridge mod has all three kinds. Whether an open window shows the console change needs the window.

- Zenith today: client/scripts/menu/settings_window.gd:62 fixed MOD_SETTINGS list of Map settings only
- Card: U7 rows 58-59: writes must go as a console command (/sc), never from a mod's remote call into another mod's settings
- Evidence: core.cfg startup=Startup, map=Map, per-player=Per player, startup-settings-cant-be-changed-while-playing; runtime-api LuaSettings: 'Using the in-game console, all player settings can be changed'; probe: another mod writing settings.global errors 'Settings can only be changed by the owning player or the mod that made the setting'; probe prototypes.mod_setting: bridge has startup, runtime-global and runtime-per-user
- Still needs: mouse: windows_b_mod_settings (needs factorio-3d-bridge in capture.py's mod list; tab and button positions are guesses)

### 11. Mine something out of reach and fill the inventory: where does the text appear?

**Open.** The texts are 'Cannot reach' and 'Inventory is full.'; where they are drawn is not in any published data.

- Zenith today: client/scripts/ui/hud.gd:81-86 draws messages top centre
- Card: new U8 line waits for the pictures
- Evidence: core.cfg cant-reach=Cannot reach; core.cfg [inventory-full-message] main=Inventory is full.
- Still needs: mouse (`windows_b_mining_reach`, `windows_b_mining_full`)

### 12. With a second player joined, screenshot Player management

**Open.** Needs two human-driven clients; single player shows only a notice. Locale names columns Name, Last online, Admin, Muted, Banned, Whitelisted, Shelf size, Items size, Operations (Manage) and Permission group, buttons Kick, Ban, Promote/Demote, Mute, Purge, Whitelist, Delete, Add player, Manage permissions, Show online only; which show on screen is not proven. Steps: A hosts (Multiplayer > Host saved game, a new map); B joins by A's LAN address; A opens Player management from the side menu and screenshots at 1920x1080; A clicks Manage on B and screenshots; repeat with B's admin state after Promote; B screenshots the same window as non-admin.

- Zenith today: client/scripts/ui/factorio/players_window.gd:95 columns Name, Status, Location (title at :48); docs/UI-DIFFERENCES.md:126 table unverified
- Card: none until the pictures
- Evidence: core.cfg [gui-player-management]
- Still needs: two clients

## W8 · World and sound

### 1. Which buildings make a sound when standing next to them

**Partly.** Data: belts and pipes have one shared (persistent) sound a prototype; inserters, roboport (max 3), substation (max 3), storage tank (max 3, volume follows activity), arithmetic/decider combinators have working sounds; constant combinator, small/medium/big poles and the gun turret have none (the turret only preparing/folding/open/close; rotating is not in its data). Which are audible beside each one, and whether many belts are louder than one, needs ears; docs only say persistent sounds are combined into one.

- Zenith today: Already covered by feat/sound-coverage (listen owed): client/scripts/fx/event_sounds.gd:42 shares belt and pipe sounds and hums idle types from the prototypes (--event-sounds=off).
- Card: W3 rows 1-4 already built; only the listen is owed, plus belt loudness against count.
- Evidence: transport-belt.working_sound = {volume .17 (turbo .3), persistent true}; inserter: match_progress_to_activity, audible_distance_modifier .3; pipe: persistent, volume .7, adm .5, activity_to_volume min .5; storage-tank .6/adm .5/max 3; roboport .4/adm .75/max 3; substation .4/adm .32/max 3; combinators .45/adm .2; gun-turret, constant-combinator, small-electric-pole: no working_sound; prototypes/types WorkingSound page: persistent = combined into one; no max_sounds_per_type in 2.1
- Still needs: ears

### 2. Status lamp colour for each machine state

**Partly.** Only the electric and the big mining drill have lamps that change colour with their state: working green, idle / no ore / missing input red, full output / disabled / low power yellow, no power dark. Assembling machines 1 to 3, the foundry, biochamber, cryogenic plant and asteroid collector have a status light picture too, but a plain one without a state colour, shown while they work (implied by data). Which colour a missing fluid, waiting for space and marked for deconstruction show, and any blinking, needs the window.

- Zenith today: mod/factorio-3d-bridge/scripts/gfx_extract.lua:709 drops status layers; no lamp colour is drawn.
- Card: W1 steps 7-8: coloured lamps are for the two drills (and mods); the other machines only need their light on while working.
- Evidence: electric-mining-drill and big-mining-drill graphics_set.status_colors (same values); 2 apply_tint='status' layers, light intensity .2 size 2; search of the whole dump: no other prototype has status_colors or apply_tint='status'; probe: both drills read working, waiting_for_space_in_destination, missing_required_fluid, no_power, low_power, disabled_by_control_behavior, no_minable_resources, marked_for_deconstruction; the other machines: *-status-light.png / *-status-lamp.png in working_visualisations, no apply_tint, no always_draw
- Still needs: window (`acc_world_lamps_electric`, `acc_world_lamps_big`, `acc_world_lamps_electric_day`)

### 3. Do fish move, and does a patch thin out while it is mined

**Partly.** Ore: 8 picture stages by amount (15000, 9500, 5500, 2900, 1300, 400, 150, 80; uranium 10000...50), so a tile thins before it vanishes (implied by data). Fish: the docs say they move unless disabled or marked for deconstruction; headless with no player they shifted up to 0.75 tile in the first 2 s and then not at all for 5 minutes, so whether they visibly swim needs the window.

- Zenith today: client/scripts/world/model_library.gd:1123 ORE_STAGES matches the counts; fish are in the static list (mod registry.lua:22) with a client tail sway, so they never change place.
- Card: W2 ore row: already matches base ores (the prototype list only adds modded ores). W7 fish: wait for the window.
- Evidence: resource iron-ore.stage_counts = [15000,9500,5500,2900,1300,400,150,80]; FishPrototype page: 'Moves around unless disabled_by_script or marked for deconstruction'; probe: 3 fish positions identical from tick 120 to 18000
- Still needs: window (`acc_world_ore_full`, `acc_world_ore_one_at_100`, `acc_world_ore_one_at_1`, `acc_world_fish_lake`)

### 4. Does a damaged, polluted or burnt tree keep its look after the cause ends

**Settled.** Yes. Burnt survivors stay at the last leaf stage and polluted trees keep their leaf and grey stages exactly after pollution is cleared (unchanged over 10 more minutes). Burnt-down trees leave stumps that last 54000 ticks (15 minutes). Plain damage did not change the stage at once, and health regrows.

- Zenith today: each tree has the game's own picture, colour, leaf and grey stage (`tv`, mod scripts/tree_looks.lua), and stumps and corpses come by chunk (`crp`, remains.lua); the chunk's pollution takes the leaves only with an older bridge or --tree-state=old.
- Card: W5 rows 2-5 confirmed: send the tree's own stages; the pollution greying must not be the only source.
- Evidence: probe: fire patch 3 survivors tree_stage_index 4 (max) at tick 18753 and 54778; probe: polluted patch stage/gray histogram identical before clear_pollution and 36000 ticks after; probe: 30 damage, stage still 1 and gray 0 at tick 686; health 21 back to 50; tree-01-stump.time_before_removed = 54000

### 5. When worms and turrets rise

**Partly.** Data: worms have prepare_range 33/46/62/84 against ranges 25/30/38/48; gun, laser and rocket turrets have none set, which defaults to the attack range, so they unfold only once an enemy is in range (flamethrower 35 against 30). Tank, car, spidertron and construction robot all read as military targets; whether each raises a worm needs the window (the API has no folded/raised state).

- Zenith today: client/scripts/world/anim.gd:37 raises worms only for the character within prepare range (WORM_RANGES anim.gd:171 matches the data).
- Card: W6 row 3 likely needed; gun turrets need no early unfold (data).
- Evidence: turret *-worm-turret.prepare_range = 33,46,62,84; TurretPrototype page: prepare_range default = attack_parameters range; probe: is_military_target true for character, tank, car, spidertron, construction-robot; false for logistic-robot; probe: killing a worm by script leaves the burrowed corpse even while it attacks, so no headless oracle
- Still needs: window (`acc_world_worms_nothing`, `acc_world_worms_character`, `acc_world_worms_tank`, `acc_world_worms_spidertron`, `acc_world_worms_construction_robot`, `acc_world_turrets_no_biter`, `acc_world_turrets_biter_at_22`, `acc_world_turrets_biter_at_15`)

### 6. How far explosions are seen and heard, and the flare's look

**Partly.** The artillery hit sound carries 3.8 times the normal distance (at most 3 at once); the hit also shows on the map chart, and nothing in the data limits how far it is drawn (implied by data: seen wherever the view covers it). The flare is the red shoot-cursor picture (258x183), orange on the map, lasting 3600 ticks. The heard distance in tiles needs ears.

- Zenith today: mod shots.lua:31 sends explosions only within 48 tiles (/f3d-perf shots_radius up to 256); the flare is never sent (mod registry.lua:12, gfx_extract.lua:476).
- Card: W6 row 4 confirmed; the 48-tile radius drops artillery hits that Factorio shows and sounds far further (3.8 x reach).
- Evidence: explosion big-artillery-explosion.sound.audible_distance_modifier = 3.8, aggregation.max_count 3; artillery-flare: pictures shoot-cursor-red.png, map_color [1,.5,0], life_time 3600, early_death_ticks 180; artillery-projectile: reveal_map true, chart_picture, show-explosion-on-chart scale .25
- Still needs: ears (`acc_world_flare_ground`, `acc_world_flare_map`)

### 7. Train ties, crash sounds and build puff

**Partly.** Every rolling stock has tie_distance 50 and a minimal tie speed 0.5 (tiles a tick presumably; unit not documented), so no tie clacks on slow trains. Crash sounds differ by the hit thing's impact category: tree, stone (walls and rocks alike), wood, metal, metal-large, glass, default. Placing shows the smoke-building puff (45 ticks, 16 frames) by default.

- Zenith today: Ties and crashes already done by feat/sound-coverage (client/scripts/fx/event_sounds.gd:706, mod event_sounds.lua:66; listen owed); no build puff found in client/scripts.
- Card: W4 rows 2-3 done; its note 'tie_distance default 10' is the engine default, base sets 50. The build puff is still missing and no card row read names it.
- Evidence: locomotive/cargo-wagon/artillery-wagon tie_distance = 50, drive_over_tie_trigger_minimal_speed = 0.5; deliver-impact-combination: 7 vehicle entries; tree impact_category 'tree', stone-wall and big-rock 'stone'; EntityPrototype.created_smoke default = 'smoke-building'; trivial-smoke duration 45
- Still needs: ears (`acc_world_puff_place`)

### 8. Alt-mode icons on vehicles, artillery, reactors, boilers and fluid wagons

**Open.** Data only: artillery, fluid and cargo wagons have an icon_draw_specification; artillery turret, car, tank, spidertron, reactors, boilers have none (which does not prove they show nothing). Needs the window.

- Zenith today: mod/factorio-3d-bridge/scripts/alt_mode.lua:705 STOCK_TYPES shows only ammo turrets, locomotive fuel and cargo wagons.
- Card: Alt-mode card: artillery wagon and fluid wagon are the likely additions.
- Evidence: artillery-wagon icon_draw_specification {scale .7}; fluid-wagon {scale 1.25}; cargo-wagon {scale 1.5, scale_for_many 2.5}; artillery-turret, car, tank, nuclear-reactor, boiler: no icon_draw_specification or icons_positioning
- Still needs: window (`acc_world_alt_machines`, `acc_world_alt_wagons`)

## S10 · Space Age, multiplayer, mods

### 1. Fly a weakly defended platform through asteroids and watch the foundation

**Partly.** Foundation has 50 health; damage is kept per tile (damaged_tiles = position, health lost) and a tile at 50 becomes empty space, killing what stands on it; tiles cut off from the hub go too. No tile event fires for the loss. With construction researched a tile ghost and entity ghosts appear and the hub rebuilds the tile from foundation in its inventory; it mends damaged tiles and entities only with repair packs.

- Zenith today: mod/factorio-3d-bridge/scripts/tracker.lua:1606-1625 hears only built/mined/script tile events, so a lost tile stays drawn and no damage is sent.
- Card: S3 row 79: sending damaged tiles is not enough, lost tiles must be found too (no event: compare on a pass, or watch damaged_tiles / hub and entity deaths). Damage is health lost out of 50, not a fraction. Row 80: crack look still unknown.
- Evidence: prototype tile.space-platform-foundation max_health=50, dying_explosion=space-platform-foundation-explosion; probe: damage_tile 35+40 -> empty-space; only on_entity_died/on_post_entity_died for entities on it, no tile event; probe: a destroyed column also removed every tile beyond it and the pipe there; probe: research_all -> tile-ghost + entity ghost, tile rebuilt within ~110 ticks, hub foundation 10->9; 20 repair packs -> all damage gone by tick ~2500 (17 left); no packs -> unchanged after 3800 ticks; probe: medium asteroid flying into the edge destroyed tiles, died on impact, left no pieces
- Still needs: window (`space_tiles (damaged, lost, hit)`)

### 2. Throw items from the hub's trash and watch them leave the platform

**Partly.** Hub trash is NOT thrown overboard: over a planet it goes down in a cargo pod, in flight it stays in the trash slots. Items go overboard from inserters dropping into space (and script eject_item); ejected_items holds item, position (launch point, never updated), movement (tiles a tick, about 0.005-0.006), platform_speed_at_creation, creation_tick and expiration_tick, 1500 ticks (25 s) later.

- Zenith today: No use of ejected_items anywhere in mod/ or client/ (grep): items an inserter drops into space just vanish.
- Card: Plan row 69 wording is wrong (no throwing from hub trash). S3 row 80 'pej' needs creation tick (and lifetime 1500) with the launch point and movement; the client works out the current place.
- Evidence: prototype utility-constants ejected_item_lifetime=1500, ejected_item_speed=0.005, ejected_item_friction=0.999, ejected_item_direction_variation=0.05; probe: 250 copper in hub_trash at Nauvis -> cargo pod -> cargo-pod-container 250 on Nauvis, ejected_items empty; probe: in transit trash stayed 250 for 1900 ticks; probe: inserter facing space -> entries born about every 70 ticks, dies = born+1500, position fixed at drop_position; docs prototype-api: space_platform_dump_cooldown is for items sent to the surface
- Still needs: window (`space_overboard (drift, plate)`)

### 3. Shoot a big asteroid and watch it split in Zenith

**Partly.** A killed big asteroid makes 3 medium ones at offsets (-1,-0.25), (0,-0.5), (1,-0.25), each off by up to 1 tile; huge makes 3 big, medium 3 small, small 2 chunks; an explosion is made only when visible. An asteroid that hits the platform left no pieces.

- Zenith today: mod/factorio-3d-bridge/scripts/registry.lua:29 streams asteroids as movers found by scan, so pieces and removal should follow; not seen in a window.
- Card: none
- Evidence: prototype asteroid.big-metallic-asteroid dying_trigger_effect = create-explosion metallic-asteroid-explosion-4 + create-entity medium x3, offset_deviation 1; probe: die() on huge, big, medium -> exactly 3 next size, original gone; no created event for the pieces, on_entity_died for the parent
- Still needs: window (`space_split (whole, split)`)

### 4. Compare each planet's air: fog and haze on Vulcanus, Gleba, Fulgora, Aquilo

**Partly.** Vulcanus has yellow fog (1,0.87,0.30) and no clouds; Gleba fog of type gleba (255,217,139 and 183,255,169), clouds at 0.25 and raindrops round the player; Fulgora clouds only; Aquilo neither fog nor clouds but snow particles round the player. Vulcanus, Gleba and Fulgora also colour by a day/night lookup table.

- Zenith today: client/scripts/world/sky.gd:59-148 own haze (vulcanus 0.045, gleba 0.025, aquilo 0.02 although Factorio has no Aquilo fog, as sky.gd:15 itself says); no rain or snow particles found in client/ or mod/.
- Card: New card candidates: Gleba rain, Aquilo snow; drop or justify Aquilo haze. Colour and density still need the window pictures.
- Evidence: prototype planet.*.surface_render_parameters fog / clouds / day_night_cycle_color_lookup; prototype planet.aquilo has no surface_render_parameters; player_effects create-trivial-smoke aquilo-snow-smoke; prototype planet.gleba player_effects create-trivial-smoke gleba-raindrops
- Still needs: mouse (`hover space_air_{vulcanus,gleba,fulgora,aquilo}_{noon,night}`)

### 5. Watch stack inserters, tesla turrets, railguns and fusion plasma pipes

**Partly.** Stack inserter holds 4+ and puts belt stacks of 4. Tesla: beam, then a chain of up to 10 jumps of 12 tiles, 6 ticks apart, 5% fork, beams last 30 ticks. Railgun: one line 1 tile wide, range 50 (turret aims to 40), 10000 damage, drawn as the railgun-beam explosion. Fusion plasma passes only between reactor and generator connections, never through pipes; glow colour (1,0,0.4).

- Zenith today: Stacks: client/scripts/world/inserter_arms.gd:168 and belt_items.gd:34; tesla: mod scripts/shots.lua game beams, turrets.gd:118; railgun drawn 40 long (turrets.gd:123); fusion: anim.gd:68 generic working machine, no plasma drawing found.
- Card: Railgun beam may be 10 tiles short (implied by data). 'Plasma pipes' in the plan is wrong: the glow is on reactor/generator links.
- Evidence: prototype inserter.stack-inserter max_belt_stack_size=4; probe: held 4, belt stacks 4; prototype chain-active-trigger.chain-tesla-turret-chain; beam.chain-tesla-turret-beam-*; probe: 2 beam entities; prototype ammo.railgun-ammo action line range=50 width=1; turret range=40; probe: one shot killed 3 behemoth worms in line; prototype fusion-reactor output_fluid_box connection_category=fusion-reactor; plasma_category, default_fuel_glow_color
- Still needs: window (`space_stack`, `space_tesla`, `space_railgun`, `space_fusion`)

### 6. Compare the hub panel's numbers with Factorio's

**Partly.** Factorio's platform panel has Speed, Mass, Thrust and Damage taken. Damage taken can be read by script only as the hub's circuit signal (read_damage_taken on a wired network; a medium hit that removed 2 tiles read 100); no runtime field gives thrust.

- Zenith today: client/scripts/ui/factorio/platform_info.gd:187 shows Speed and Mass only (lines 12-13 say why).
- Card: S3 candidate: Thrust and Damage taken lines; Damage taken needs a wire the mod should not add to the player's platform, or the mod's own count from tile and entity damage.
- Evidence: core locale [gui-space-platform] speed, mass, thrust, damage; runtime-api: LuaSpacePlatformHubControlBehavior.read_damage_taken / damage_taken_signal; nothing for thrust; probe: signal-D=100 after one medium asteroid; prototype utility-constants space_platform_acceleration_expression uses thrust, weight, speed (deriving thrust from it is untested)
- Still needs: mouse (`hover space_hub_panel`, `existing platform_panel_6_travelling`)

### 7. Two clients: look at another player's vehicle, armour, colour and corpse

**Partly.** Needs two clients. From code: Zenith draws other players' armour look and coloured names; their colour is painted only on mech armour; cars, tanks, spidertrons and rolling stock are painted in theirs (`vc`, vehicle_paint.gd); a character corpse has no unit_number; Zenith opens it by its place (corpses.lua `window_id`), or mines it.

- Zenith today: pl/plp + player_tags.gd; corpses.lua sends corpses; its window: screens.lua `open`
- Card: Row 74 / V48: expect a gap for body colour on non-mech armour (confirm Factorio's side in the session).
- Evidence: probe: character-corpse unit_number = nil, 1 inventory slot, character_corpse_player_index set; client scripts/main.gd:931-945 looks + mech_paint only; tests: bridge_world/01_world_belts_inserters.py:288-316 proves corpse add/del/marker; live_check.py --only gear covers the players list; none covers another player's vehicle, armour look, colour or opening a corpse
- Still needs: two clients: Laptop session (plain Factorio joins the desktop's server; Zenith on the desktop, both characters side by side): / 1. Laptop: /color green. Stand beside the Zenith character. Screenshot both (Factorio body and name tint; Zenith body and name). / 2. Laptop: /c game.player.insert{name='car'}; place it, colour it red in its window, drive past twice. Repeat with tank and spidertron. Note model colour in Zenith vs Factorio. / 3. Laptop: equip light armour, then heavy armour, power armour, mech armour; 5 s each. Note the look in Zenith. / 4. Laptop: hold 50 iron plates, /c game.player.character.die(). Desktop Zenith: note the corpse, its map marker; left-click it (opens?), then hold mine on it (items taken?). Laptop: what a click on the corpse does in Factorio.

### 8. Two clients: see which printed lines reach Zenith's chat today

**Partly.** Only plain chat (players and server console, via on_console_chat) and Zenith's own `chat` arrive. game.print, force.print, /c output and /shout do not. game/force/player print raise no event, so no mod can see them; /c and /shout raise on_console_command; join, leave, death, kick, ban, promote and mute each have an event the bridge does not relay.

- Zenith today: mod control.lua:237 + scripts/ui_actions.lua:1407 relay on_console_chat only
- Card: S4 row 3 (event lines) is feasible as written. No card can show other mods' or scripts' print lines; say so in S4. /shout from the Factorio window is visible only through on_console_command.
- Evidence: probe --bridge + UDP client: server-console plain text -> `chat` from ''; Zenith chat -> `chat` from Zenith; game.print, force.print, /c game.print, /shout -> nothing; probe: on_console_command fired for /c and /shout; on_console_chat only for the plain line; probe: script.raise_console_chat requires player_index (not testable without a player); runtime-api.json: on_console_chat is for plain messages only; no print event exists; on_player_joined_game/left/died/kicked/banned/unbanned/promoted/muted exist; join/leave/death not relayed: code only (no handler sends `chat` for them)
- Still needs: two clients: Laptop: join, say a plain line, /shout hi, /c game.print('a') then /c game.player.force.print('b') and /c game.player.print('c'), die, leave. List what Zenith's chat shows.

### 9. Time a read of all mods' drawings on a heavily modded save

**Partly.** Headless, median of 5: get_all_objects / read loop (id,type,surface,target) ms: 100: 0.03/0.25; 200: 0.04/0.27; 1000: 0.18/1.35; 2000: 0.51/2.67; 10000: 4.63/17.4. So 0.3 ms per pass covers about 200 objects; at 10000 the single get_all_objects call alone is 4.6 ms and cannot be spread.

- Zenith today: nothing reads rendering objects (S6 not built)
- Card: S6 row 1: go/no-go fails above about 200 objects in one pass: the loop must be spread over ticks and get_all_objects itself called rarely (or per mod_name). The cap of 300 sent does not bound the read, which grows with the total. Which real mods reach which count was not measured (from memory, unverified: per-machine status-icon mods such as Bottleneck Lite would reach one object a machine, 1000-10000 on a big base); a modded save would refine it.
- Evidence: probe with LuaProfiler, mixed text/line/circle/rectangle/sprite/light/arc/polygon objects, this desktop at below-normal priority while in use (noisy)

### 10. Two clients on two forces: check the map, alerts and platforms in PvP

**Partly.** With a second and a friendly force headless: alerts, platform list, surfaces, map vehicles, trains and map overlays held only the player's own. The map image draws other forces' buildings in every chunk Zenith counts charted, read live even where Factorio reports the chunk not visible, and draws a friend in enemy red. Player positions (plp) and the player list are not filtered by force.

- Zenith today: map.lua:1423 own / neutral / 'enemy' for every other force; map.lua:1453 chart_step tests charted only; players.lua:93
- Card: Cards 4/5: add friend-force colour, no live enemy updates in fogged chunks (engine side to confirm), and force filtering of plp. Alerts and platforms need no work.
- Evidence: probe --bridge: `al` only own units, `plat`/`surfs` only 'Own ark', `mtr` one own loco and one own car, `ov` only own turret; `chart` gained [255,25,25] for both enemy_team and ally_team blocks while is_chunk_visible and is_chunk_charted were false; utility-constants chart: default_friendly_color [0,0.38,0.57], default_enemy_color [1,0.1,0.1] (friend colour implied by data); players.lua:93-112 positions() and :44 player_list() loop game.players with no force test (code only)
- Still needs: window: hover acc_servers_forces (Factorio's map with an enemy and a friendly force's things) / two clients: does Factorio show an enemy player's dot on the map; does an enemy chest added under fog appear

### 11. Compare radar cover and fog edges on a server with Factorio's map

**Partly.** Headless Factorio charts and reveals nothing (0 chunks everywhere) without a player, so the comparison needs the window. The bridge lit 49 chunks (7x7) for a powered radar, none for an unpowered one, car, spidertron or character elsewhere; prototypes give radar 3 nearby / 14 far, spidertron 3, cargo landing pad 4, car 0 (default), and roboports a radar_range from their logistic/construction range.

- Zenith today: map.lua:456 covered() and :2189 radar_coverage(): own character, radars, platforms (roboports in covered(), not in `cov`); no landing pad or spidertron
- Card: Fog card: add spidertrons (3) and landing pads (4), likely also other players' characters; map.lua:407 comment 'Factorio's own [roboports] don't reveal' looks wrong for 2.1 (implied by data), and `cov` omits roboports that the remote view counts.
- Evidence: probe --bridge after 5000 ticks: `cov` = [20,0,3] only; is_chunk_charted and is_chunk_visible 0 of 361 chunks round radar, unpowered radar, car, spidertron, character, roboport; dump: radar max_distance_of_nearby_sector_revealed=3, max_distance_of_sector_revealed=14; spidertron chunk_exploration_radius=3; cargo-landing-pad radar_range=4; prototype-api: RoboportPrototype radar_range defaults to the max of logistic/construction range rounded up to chunks; VehiclePrototype chunk_exploration_radius default 0
- Still needs: window: scene servers_radar (note/facts: charted and visible chunk counts in 9x9 round each thing with a connected player) / two clients: what another player's character reveals

### 12. Check autosave times and names, and very fast or slow game speed

**Partly.** The autosave interval is game time: 10 'minutes' = 36000 ticks (30 s real at speed 20), saves _autosave1, _autosave2...; game.auto_save('x') writes _autosave-x; the log lines match Zenith's scan. game.speed refuses below 0.01 and accepted up to 1e6; the bridge clamps to 1/60..16.

- Zenith today: autosave_indicator.gd scan() reads the local server log; console.lua:325 SPEED_MIN, SPEED_MAX = 1/60, 16
- Card: none for names/timing. Remote servers show no indicator (autosave_indicator.gd header). Where drawing falls behind still needs a Zenith window.
- Evidence: probe: log 34.035 'Saving to _autosave1 (blocking).', 64.090 '_autosave2' at speed 20, interval 10 (server/server-settings.json); '_autosave-probecheck'; 'Saving finished' follows; probe: game.speed 0.009 -> error 'Game speed has to be set to at least 0.01'; 0.01, 1/60, 16, 64, 1000, 1e6 ok
- Still needs: window: Zenith window (desktop idle): Settings, autosave interval 1 minute, New game; time two 'Saving the map' boxes (expect 60 s at speed 1) / debug menu: speed 1/60, 0.25, 4, then type 16; note at which speeds belts, inserters or walking stutter and report UPS
