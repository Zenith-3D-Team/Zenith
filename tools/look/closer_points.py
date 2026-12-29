"""What still wants to be seen beside real Factorio, as data for closer_looks.py: the looks the build cards of "Closer to Factorio"
owe. One Point each, those that decide the most first. Its scenes and mouse steps are those of
tools/ui_reference/f3d-ui-capture (checks/*.lua, control.lua), by name: the same script builds the scene in both games."""
from __future__ import annotations

from dataclasses import dataclass, field


@dataclass
class Point:
    id: str
    card: str      # the build card(s) and the check in docs/FACTORIO-CHECKS.md
    question: str
    build: str     # the scene and where to look
    match: str     # what is compared
    steps: tuple = ()          # step names without "acc_"
    decides: str = ""          # the file and constant (or setting) the answer may change
    measure: str = ""          # a function of look_measures.py
    variants: dict = field(default_factory=dict)  # Zenith once more: label -> (client arguments, steps)
    person: tuple = ()         # what no script can judge, step by step


def P(id, card, question, build, match, steps="", **more):  # noqa: N802
    return Point(id, card, question, build, match, tuple(steps.split()), **more)


# Steps only Factorio can do: its own GUI from a mod, a console, a vehicle's driver, a window with no counterpart to open by script.
FACTORIO_ONLY = {
    "windows_a_chooser_api", "windows_b_selector", "windows_b_mod_settings", "windows_a_victory", "building_tank_c", "building_shift_belt_ghost",
    "space_hub_panel", "platform_panel_6_travelling", "owed_platform_delete", "blueprint", "owed_recipes_platform", "owed_rich_text", "servers_radar_radar",
}
# These need the bridge's own way (/f3d-perf chart_gate on): what nobody explored stays unknown. Every other scene stands on such ground.
EXPLORED_ONLY = {"owed_artillery_unexplored"}
# not client arguments: Zenith with this pack of its own on top, the packs above it off (zenith_side.py PACKS)
PLACEHOLDERS, FUE5, WUBE, FACTORIO = PACKS = ("placeholders", "fue5", "wube3dp", "factorio")

POINTS = [
    # --- a constant or a default hangs on these -------------------------------------------------------------------------
    P("paste-drag", "A1 / A6-1", "Does a held paste repeat along a drag, and does one Ctrl+Z take the whole drag back?",
      "Four chests copied, pasted with the button held and dragged six tiles; then Ctrl+Z twice.", "how many copies stand after the drag, and after each undo",
      "building_paste_drag", measure="paste_drag", decides="client/scripts/menu/settings.gd: \"paste_drag\" (default false)"),
    P("remote-artillery", "A4 / A6-4", "Does the artillery remote fire at another planet from its map?",
      "A turret here and one on Vulcanus; the remote clicked on each one's map.", "flares on each surface; rings or filled, their colour",
      "building_artillery_map building_artillery_other", measure="remote_artillery",
      decides="mod/factorio-3d-bridge: /f3d-perf remote_artillery (default off)"),
    P("heat-range", "S1", "Does Factorio mark anything round a held or pointed-at heat pipe or heating tower?",
      "Aquilo: a row of cold assemblers, a heat pipe line, a heating tower; the mouse on nothing, a pipe, the tower; a heat pipe held.", "marks on the ground, which machines are marked",
      "owed_heat_range owed_heat_range_held", measure="heat_range", decides="client/scripts/player/heat_range.gd: --heat-range (default off)",
      variants={"heat-range on": (("--heat-range=on",), ("owed_heat_range", "owed_heat_range_held"))}),
    P("alert-grow", "U4a / U9-6", "How much larger do an alert's icons get on the map while its button is pointed at?",
      "Three chests destroyed off screen; the alert bar idle, then pointed at, in the world and on the map.", "the icons' size idle and hovered, the arrows' place and number, the blinking",
      "windows_a_alert windows_a_alert_map", measure="alert_grow", decides="client/scripts/ui/factorio/alerts.gd: HOVER_GROW (2.0)"),
    P("wagon-doors", "N6 / N9-10", "When do a cargo wagon's doors stand open?",
      "Four trains stop for five seconds: inserters at work, idle inserters, none, a pump.", "which wagons open, how long after the stop, and when they close",
      "trains_doors_run trains_doors_alt", measure="wagon_doors", decides="client/scripts/world/wagon_doors.gd: stands_open(), SECONDS",
      variants={"Placeholders": ((PLACEHOLDERS,), ("trains_doors_run", "trains_doors_alt")), "Placeholders, doors off": ((PLACEHOLDERS, "--wagon-doors=off"), ("trains_doors_run",))},
      person=("Placeholders wagon: look at a closed one from above and from the side, and at a ghost of one.",)),
    P("train-lights", "N5 / N9-9", "Which end of a train shows red, blue or its headlights?",
      "Five trains by night: moving, held at a signal, at a stop, by hand, a locomotive at each end.", "the colours at each end of each train",
      "trains_night_lights_all trains_night_lights_moving", measure="train_lights", decides="client/scripts/world/train_lights.gd: end_light(), COLOURS",
      variants={"FUE5": ((FUE5,), ("trains_night_lights_all",))}),
    P("red-button", "U1 / U9-1", "Where is the red button of a queued technology, and how large?",
      "Three technologies queued, slots two and one pointed at; Shift+click and double-click in list and tree.", "the button's place, size, cross and tooltip; what the clicks queue",
      "windows_a_queue_hover windows_a_queue_clicks", measure="red_button", decides="client/scripts/ui/factorio/research_window.gd: add_remove_button's place and size"),
    P("worms", "W6.3 / W8-5", "Who makes a worm rise?", "A small worm with nothing, a character, a tank, a spidertron and a construction robot 29 tiles off; gun turrets with a biter at 22 and 15.",
      "risen or folded", "world_worms_nothing world_worms_character world_worms_tank world_worms_spidertron world_worms_construction_robot "
      "world_turrets_no_biter world_turrets_biter_at_22 world_turrets_biter_at_15", measure="worms", decides="client/scripts/world/anim.gd: --worm-rise, WORM_RANGES",
      variants={"worm-rise old": (("--worm-rise=old",), ("world_worms_tank",))}),
    P("wagon-attach", "N4 / N9-7", "From how far does a held wagon show that it will couple?", "A parked wagon; a held one at 12, 10, 9, 8 and 7 tiles.",
      "the green mark at each distance", "networks_wagon_attach", measure="wagon_attach", decides="Zenith's coupling mark: its reach"),
    P("concrete-super", "A5.4 / A6-7", "Does Ctrl+Shift with a deconstruction planner mark the concrete under machines?", "Trees, belts and a ghost on concrete; dragged plain, with Shift, with Ctrl+Shift.",
      "what is marked after each, the box's colours", "building_decon_trees building_decon_all_super building_decon_all_plain", measure="concrete",
      decides="mod/factorio-3d-bridge: /f3d-perf decon_super"),
    P("q-resources", "A2 / A6-2, A6-3", "What does Q give over ore, crude oil, uranium and items on the ground, owned or not?", "Ore and oil with no drill, a burner drill, every drill; a plate and a belt on the ground.",
      "what is in the hand after Q", "building_q_resource_none building_q_resource_owned building_q_resource_burner building_q_ground_none building_q_ground_owned",
      measure="in_hand", decides="client/scripts/player/player_input.gd: drill_pick(), _terrain_pipette()"),
    P("q-ground", "A2", "What does Q give over paving, water, lava and oil, and with a belt in the hand?", "Stone path, concrete, both hazard ways, water, lava, Fulgora's oil; a held belt over concrete.",
      "what is in the hand after Q; which way the hazard stripes run", "owed_q_ground owed_q_ground_hand", measure="in_hand", decides="client/scripts/player/player_input.gd: _terrain_pipette()"),
    P("boarding", "Boarding, goal", "From where to where does Enter board a vehicle?", "A car, tank, locomotive, wagon and spidertron, the character half a tile further off after each time it got in; then between a locomotive's end and a car.",
      "the last distance from the box that boards, at the side and at the end; whether wagons board; which of two it takes", "owed_board", measure="boarding",
      decides="mod/factorio-3d-bridge/scripts/driving.lua: the character's enter_vehicle_distance to the box (/f3d-perf enter_reach), ENTER_DISTANCE"),
    P("wall-light", "N2 rest / N9-3", "Which colours has the light on a wired wall beside a gate, and which walls take a wire?", "Two gates between walls, one wall wired, the gates shut and open, by day and night; a wall at a gate's end, one at its long side, one alone.",
      "red and green, on which side; none on the unwired wall; the wire at the long side", "networks_wired_gate_shut networks_wired_gate_night networks_wired_gate_open owed_gate_wall_sides", measure="wall_light",
      decides="client/scripts/world/signal_lights.gd: WALL_LIGHTS and the red and green; client/scripts/player/wire_tool.gd: _beside_gate()",
      person=("Walk through a gate with a wired wall beside it, in both: the light's colour and side as you come and go.",)),
    P("combinator-alt", "N2 rest / N9-1, N9-2", "What does Alt-mode draw on combinators: which arrow picture, how large, where, and which signals?", "Plus, times, AND, less, equal and select four ways; constant combinators with 1, 3 and 8 signals and one switched off, plain and with Alt.",
      "the arrow's picture, size and place; the icons' number and order; the switched-off one", "networks_combinators_plain networks_combinators_alt networks_constant_plain networks_constant_alt",
      decides="client/scripts/world/alt_arrows.gd: the combinators' arrow; client/scripts/menu/settings.gd: \"alt_combinators\"",
      variants={"Factorio pack": ((FACTORIO,), ("networks_combinators_plain",))},
      person=("Settings, Interface, \"Show combinator settings in Alt-mode\" off, then on, in both games: what comes and goes.",
              "A powered combinator frozen on Aquilo: display empty, light off; thawed: both back.")),
    P("platform-delete", "Fix hands, S3", "Has the question for deleting a platform a green button, and does E press it?", "The Surfaces panel with one platform: the right end of every row clicked, then E.",
      "the question's buttons, and whether the platform is marked after E", "owed_platform_delete", measure="platform_delete", decides="client/scripts/ui/factorio/platform_windows.gd: ask(), has_confirm()",
      person=("If the pictures show no question: open the map, click the bin of a platform in the Surfaces panel, look at the button, press E.", "Zenith the same.")),
    P("remote-unexplored", "M2", "May the artillery remote aim at ground nobody explored?", "A turret, its remote on the map: a click on explored ground, then one 200 tiles off where nobody has been.",
      "a flare there or not, the words", "owed_artillery_unexplored", measure="remote_unexplored", decides="mod/factorio-3d-bridge/scripts/capsules.lua: M.throw(), teams.unknown_at()"),
    P("e-confirms", "A5 / A6-5, A6-6", "What does E do in a text field and on a changed window, and where does a new blueprint go after Q?", "A stop renamed, a map tag changed, Alt+B over machines; E, then Q.",
      "the name or tag after E, the hand and the inventory after Q", "building_alt_b building_e_train_stop building_e_map_tag", measure="confirms",
      decides="client/scripts/menu/settings.gd: \"e_confirms\", \"new_blueprint_in_hand\""),
    P("icon-boxes", "U5 / U9-8", "Which text boxes have the icon button?", "The windows with a text box, one after another; the selector itself; chat; a train group.", "a button at the box's right end, readable on the dark description boxes; the list in ICON_BOXES",
      "windows_b_speaker entity_programmable_speaker entity_display_panel entity_arithmetic_combinator entity_train_stop entity_locomotive blueprint chat_open click_train_group windows_b_selector",
      decides="client/scripts/ui/factorio/logic_kit.gd: ICON_BOXES"),
    P("choosers", "U3 / U9-5", "Which kinds, tabs and qualities does each signal chooser offer?", "The chooser of a decider, a constant combinator, a train's condition and a mod's button; searched for a planet, a chunk, a recipe, an entity, a quality.",
      "tabs, rows, kinds, the quality row, what each word finds", "windows_a_chooser_decider windows_a_chooser_constant windows_a_chooser_train windows_a_chooser_api",
      decides="client/scripts/ui/factorio/signal_kit.gd: CHOOSERS"),
    P("tank-window", "N8 / N9-13", "Should tanks show their window? (pictures for the owner)", "Tanks empty, a tenth, half and wholly full; stops free, full and switched off.", "level and colour in the window; names over the stops with and without Alt",
      "trains_names_alt_off trains_names_alt_on trains_names_windows trains_names_map", decides="client/scripts/world/fluids_power.gd: --tank-window (default off)",
      variants={"tank-window on": (("--tank-window=on",), ("trains_names_alt_off",))},
      person=("Start Zenith with --tank-window=on, pump a tank full: the level glides.", "Walk away and come back: the window does not flicker.")),
    # --- looks: no constant, but a right or wrong ---------------------------------------------------------------------------
    P("paste", "A1", "Do pastes over trees and chests mark what Factorio marks, and do H and V turn an L of belts the same?", "Belts pasted over trees plain and with Shift, over a chest with Ctrl+Shift, over a place where one of three is blocked; an L flipped with H, then V.",
      "what is built and marked, the preview's colours", "owed_paste_over owed_paste_flip", measure="stands"),
    P("stop-lights", "N5 / N9-8", "Does a train stop's light show the same in every state?", "Eight stops: free, train coming, passing, standing, switched off, limit 0, no rail, switched off with a train.", "pattern and colour; the lamps' place",
      "trains_stop_lights_night trains_stop_lights_blink", variants={"FUE5": ((FUE5,), ("trains_stop_lights_night",))}),
    P("beacons", "N7.2 / N9-11", "Do beacons shine in the colour of their modules?", "Beacons with none, 2 speed, 2 efficiency, one of each, with and without power, day and night.", "the light's colour, dark without power",
      "trains_beacons_alt_off trains_beacons_anim trains_beacons_night", variants={"Placeholders": ((PLACEHOLDERS,), ("trains_beacons_night",)), "FUE5": ((FUE5,), ("trains_beacons_night",))},
      person=("Cut a beacon's power, put modules in, power on: lights in the modules' colour, never red first.",)),
    P("heat-glow", "N7 / N9-12", "Does heat glow grow with the temperature?", "Reactor, exchanger and pipes at 300, 360, 400, 600, 900 and 1000 degrees.", "from which one on it glows, and how strongly", "trains_heat_day trains_heat_night"),
    P("area", "N4 / N9-5, N9-6", "Do held and pointed-at things show the same areas, and does mixing fluids look and read the same?", "Beacons beside assemblers; a provider chest in a roboport's area; a pipe, tank and underground pipe held between water and oil.",
      "areas, marked machines, the preview's colour, the words", "networks_beacon_hover networks_beacon_held networks_beacon_held_machine networks_mix_pipe networks_mix_tank networks_mix_underground networks_chest_hover"),
    P("wire-hover", "N3 / N9-4", "Which wires light up under the mouse, and what does Shift+click take?", "Three poles with copper, red and green, a combinator; a decider's two halves, one that feeds itself, a chest; Shift+click twice.",
      "which wires light up and how; what is left after each Shift+click", "networks_wires_look networks_wires_shift1 networks_wires_shift2 networks_wires_shift3 owed_wires_combinators"),
    P("wire-ends", "N1, graphics 4 / N9-3", "Do wires end where Factorio's do?", "A decider feeding itself four ways, red and green on one end, chest, inserter, belt, lamp, rail signal, a power switch between two poles, two wired radars.",
      "each wire's ends, red and green on the same sides, no wire between radars; the connector box's size, colour and place, that it neither floats nor hides a belt's items", "owed_wire_ends_left owed_wire_ends_right owed_wire_ends_night networks_wired_boxes building_wire_chain",
      person=("A mod's power pole: its wires end at its top.", "Wire in hand from a combinator's output; a big pole's line at the edge of the view stays.")),
    P("combinators", "N2 / N9-2", "Do combinators show the same symbols and lamps by night and without power?", "Plus, times, AND, less, equal and select, four ways.",
      "symbol and lamp", "networks_combinators_night networks_unpowered_plain"),
    P("mines", "N2", "Do mines sink after two seconds, and does an enemy's leave only its plate?", "An own and an enemy mine long there, and one of each just laid.", "the sinking, what stays to be seen", "owed_mines_sunk owed_mines_sink"),
    P("machine-speed", "W1", "Do machines turn as fast as they run?", "Assemblers 3: bare, four speed modules, these under beacons, normal, legendary, half power; a steam engine that gets its load.",
      "how far each turns between two pictures; no jump when the engine speeds up", "owed_speed_turn owed_speed_engine", variants={"machine-state old": (("--machine-state=old",), ("owed_speed_turn",))}),
    P("lamps", "W1 / W8-2", "Do drills' lamps show each state?", "Both drills in eight states by night (without acid and marked for deconstruction too), one row by day; both at work in four directions.",
      "the lamp's colour per state, blinking; its place on the model; plain green at work", "world_lamps_electric world_lamps_big world_lamps_electric_day owed_drills_night owed_drills_day",
      variants={"FUE5": ((FUE5,), ("owed_drills_night",)), "Wube": ((WUBE,), ("owed_drills_night",))}),
    P("warnings", "U4b / U9-7", "Does each stopped machine show the right warning?", "Turrets, furnace, biochamber, spawner, plants, drills, roboport without what they need; a pipeline too long; frozen machines on Aquilo; lightning on Fulgora.",
      "the icon over each; which show a snowflake; none on a slow grid", "windows_b_icons_all windows_b_pipeline_over windows_b_frozen_frozen windows_b_lightning_day windows_b_lightning_night"),
    P("cold", "S1", "Does frost come and go as in Factorio?", "The row of cold assemblers on Aquilo, then with hot pipes, then from far.", "frost on cold machines, gone when warm, still right from far", "owed_cold_cold owed_cold_warm owed_cold_far",
      person=("Aquilo with over 2000 pipes and belts near, frozen machines among them: all white, none flips while walking; heat one: warm within 2 s; walk off and back: the others are still white.",)),
    P("gleba", "S1", "Do yumako and jellystem grow and look alike?", "Both at five stages of growth, an agricultural tower on its soil.", "size and colour per stage, the tower's arm", "owed_gleba_plants owed_gleba_tower"),
    P("puff", "Puff, F1 / W8-7", "Is the puff at placing the same?", "A chest, an assembler, a rail and a ramp placed at once; a car, tank, spidertron and wagon.", "number, spread, grey and length of the puffs", "owed_puffs_place owed_puffs_vehicles_place world_puff_place",
      person=("Place a chest, an assembler, a rail and a ramp by hand and by robots: the same puffs.", "Drive a car into view from far: no puff.")),
    P("rail-shift", "Rails / N9-14", "Does Shift over a rail on the other level lay ramps and supports in the same place?", "A ground rail's end as anchor, the mouse on an elevated end, with and without Shift; then a click.",
      "the ramp's place, the supports, what the click builds", "trains_rail_shift",
      person=("An elevated end about 60 tiles off with Shift; from elevated to ground; with Ctrl+Shift; without Shift.", "A rail end picked, the layer on elevated: the label, about 125 characters, fits.")),
    P("queue", "U1b / U9-2", "How is a queued technology moved, and what is said when it can't be?", "Three queued: the last dragged to the front by its middle, top and bottom; one dragged before what it needs.",
      "the handle's place, what follows the mouse, the refusal's words", "windows_a_queue_move owed_queue_prereq"),
    P("win", "U2 / U9-3", "What does Factorio's win screen show and do?", "The first rocket's win without Space Age; E pressed on it.", "title, words, buttons, whether the game stops", "windows_a_victory",
      person=("Zenith: python tools/mock_server.py --auto-launch --first-rocket-wins, join it, wait for the rocket: the same words and buttons.", "Press Esc, then Enter, then E: the screen is still there after Esc, gone after Continue.")),
    P("conditions", "S2", "Are recipes that need another planet or a platform shown the same, and the pages' facts?", "An empty assembler's recipes on Nauvis and on a platform; the pages of crusher, thruster fuel, lightning rod, Vulcanus, Aquilo.",
      "greyed, red or hidden; the sentences; gravity and magnetic field", "owed_recipes_nauvis owed_recipes_platform owed_page_crusher owed_page_thruster_fuel owed_page_lightning_rod owed_page_vulcanus owed_page_aquilo",
      person=("Zenith on Nauvis with the view on Fulgora: open the crafting panel. It follows the character, not the view.", "Click a greyed recipe: the sentence reads as Factorio's.")),
    P("editor", "U6 / U9-9", "Do the editor's things open the same windows?", "Loader, infinity chest and pipe, linked chest, energy interface.", "every row and button", "windows_b_open_loader windows_b_open_infinity_chest windows_b_open_infinity_pipe windows_b_open_linked_chest windows_b_open_energy_interface"),
    P("mod-settings", "U7 / U9-10", "Does the Mod settings page name and order things as Factorio's?", "The bridge's settings in Factorio's three tabs.", "names, order, tabs", "windows_b_mod_settings",
      person=("Zenith: Settings, Mod settings: the same names in the same order.", "Change one: a warning; Cancel leaves it; again, Change: Factorio's own page shows the new value.", "As a guest in a hybrid game: the boxes are greyed.")),
    P("long-text", "U5", "Do rich text and a long display panel text look the same?", "Every rich text tag in the console; a display panel with a long text.", "each tag's picture and words; where the panel's text breaks", "owed_rich_text owed_long_text_panel",
      person=("Zenith's chat: send each tag of the Factorio picture (closer_looks page, owed_rich_text): the same picture for each.",)),
    P("tank-marks", "Leftovers", "Do a tank's marks run through the corners that connect?", "A held tank beside pipes: as it is, turned, flipped.", "which corners are marked", "owed_tank_marks"),
    P("keys", "A3", "Do O and F1 to F3 open and close the same things?", "Each key pressed, then pressed again.", "what opens, and that the second press closes it", "owed_key_o owed_key_f1 owed_key_f2 owed_key_f3",
      person=("F1 to F3 with a window already open, then again.", "Alt+wheel over the world and over the map.", "Alt+A.", "Shift+Alt+wheel over the minimap (its picture is covered here because it holds the player's name).", "G with rails in the hand.",
              "Alt+B, then let go of Alt: does Alt-mode stay on, in Factorio too?")),
    P("tiles-lost", "S3 / S10-1, S10-2, S10-3", "Do a platform's damaged tiles, lost tiles and things overboard show the same?", "Tiles with 10, 25, 40 and 49 of 50 health gone; a strip cut off; an asteroid's hit; stone and a plate overboard; a big asteroid split.",
      "cracks per damage, holes within seconds, the drift", "space_tiles_damaged space_tiles_lost space_tiles_hit space_overboard_drift space_overboard_plate space_split_whole space_split_split",
      person=("Map list and hub: the bin, the pencil and the undelete button, the question and the window, beside Factorio's.", "Delete a platform in Factorio: is the question's button green, and does E press it?")),
    P("flare", "N5, A4 / W8-6", "Does the artillery flare show the same on the ground and the map?", "A flare on the ground, then on the map near and far.", "its picture, its mark on the map", "world_flare_ground world_flare_map",
      person=("Fire the remote near and 300 tiles off: mark on the ground, map and minimap; gone after the hit.",)),
    # --- nothing a script can judge --------------------------------------------------------------------------------------------
    P("pause", "P1", "Does Esc stop everything at once?", "A base with belts, inserters, smoke and biters.", "", person=(
        "Zenith, solo game: press Esc beside running belts, inserters, smoke and biters. All stop at once; water and grass still move.", "Close the menu after 20 seconds: no jump, no reload.",
        "Esc several times fast, then walk: no rubber band.", "Listen in Factorio's paused menu: which sounds go on? The same in Zenith.")),
    P("new-game", "S8", "Is a new game's start the same?", "A new game from the menu.", "", person=(
        "New game: the ship, the wrecks, the evening light; the kit holds 8 magazines and 8 plates, the second kit 2 magazines.", "One window with Factorio's words, E closes it, walking works; load again: no window.",
        "Hosted: the words come in the chat; a second account that joins gets them once.", "First person: the mouse is free at the window, then caught.", "Ctrl+F9: the change to Factorio and back works.")),
    P("action-names", "S5", "Are the actions' names right in the permissions?", "", "", person=(
        "In Factorio /toggle-action-logging, do the actions on the design's look list, compare the names with the rows marked unsure.", "Take Build and Begin mining from your own group: text and sound as in Factorio, the mining swing stops.",
        "Take remote_view_surface away and open another planet: refused with words.")),
    P("mods", "S7", "Do mods' shortcuts and windows come out as in Factorio?", "", "", person=(
        "A mod with shortcuts: icon and order after Factorio's, a blueprint one gives a blueprint, a toggled one follows.", "The shortcut chooser's end lists them; Controls has a Mods group.",
        "\"Show mods' windows\" with a train mod's minimap or camera: place, zoom, size; note fps and UPS.")),
    P("queue-sounds", "U1, W8-1", "Do the research queue, engine, radar and buildings sound right?", "", "", person=(
        "Shift+click and double-click a technology: the same sound in both.", "Stand beside a steam engine, a radar, a belt, many belts, an inserter, a roboport, a substation, a tank: which are heard, how loud, in both.",
        "Crash into a tree, a wall, a wagon; drive a train slowly and fast over ties.", "Artillery hits near and far: from how far heard.")),
    P("two-players", "S10-7, S10-8, U9-12", "Does another player look right, and what do they see?", "", "", person=(
        "A second PC with plain Factorio joins: vehicle colour, armour, body colour, corpse (opens?).", "Say, /shout, print, die, leave there: which lines reach Zenith's chat.", "Player management in both, as admin and not.")),
    P("rare", "U3", "Do qualities and mods' signals reach Factorio?", "", "", person=(
        "Zenith: search \"rare\", \"nauvis\", \"uranium\" and a tree in a chooser; \"barrel\" without a hitch.", "Set a rare iron plate and a recipe as signals, open the combinator in Factorio: the same ones.", "With a mod that adds signals: they are there.")),
    P("trunks", "F1", "Do trunks and corpses work the same?", "", "", person=(
        "Car, tank, spidertron: middle click a filled, a filtered and an empty trunk slot, in both.", "Die with items, come back, click the corpse, take one stack, then all.",
        "In Factorio: can an item be put into a corpse, and what does Ctrl+click on one do?")),
    P("commands", "Fix commands", "Who may open and copy the editor's things?", "", "", person=(
        "On a server, not an admin: click an infinity chest: \"Only admins can open that\"; once promoted it opens.",
        "Shift+right-click a loader, Shift+left-click one that differs only in its filter mode: the paste sound, and the open window updates.")),
    P("goal", "Boarding, goal", "Is a scenario's goal shown as in Factorio?", "", "", person=(
        "Tutorial level 1 in both: the same text, key names, width and place at the top left; gone when it is cleared.", "Factorio's remote view: does the goal stay?",
        "/c game.player.set_goal_description(\"Line one\\nLine two\"), then with \"\": is there a sound?")),
    P("explored", "M2", "Does ground come as it is explored? (/f3d-perf chart_gate on, as it is by default)", "", "", person=(
        "A new world on a headless server: ground from the first second.", "Walk, then drive fast one way: no holes, the mist lifts onto finished ground.",
        "A spidertron sent past the explored edge, watched in the remote view; land on a new planet; lay foundation past a platform's edge.",
        "Vulcanus on the map: territories end at the explored edge.", "A second Zenith joins: it has the same ground.", "A menu backdrop recorded beside unexplored ground: no black in it.")),
    P("escape", "Fix hands", "Does Esc close things one by one?", "", "", person=("M, then P, then Esc twice: first the statistics close, then the map.",)),
    P("chat", "S4", "Do chat and event lines read the same on both sides?", "", "", person=(
        "Second PC with plain Factorio, Zenith here: a line, /shout, /whisper both ways: the same words, colours and marks, nothing twice.",
        "There: join, die, leave, be kicked and muted (typed, and over RCON): each line once, worded as there, the same \"by\"; is there a \"left\" line after a kick?",
        "Put them on a second force: which chat and death lines do they see?", "Die in single-player: does Factorio print a line?")),
    P("roboport", "U4b", "Does an emptied roboport show the battery until it is full?", "", "", person=(
        "Cut a full roboport's power until it is empty, connect it again: the battery icon stays until 40 MJ.", "Slow a full grid down to a brownout: no battery icon.",
        "Low power, a roboport between a quarter and all of its restart energy: walk over 200 tiles away and back: no battery icon unless Factorio shows one.")),
]
