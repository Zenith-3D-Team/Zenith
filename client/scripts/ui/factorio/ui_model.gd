extends RefCounted
## What the Factorio-style UI shows, and the one place that turns bridge messages into it (and UI
## actions into commands). The windows only read from here and redraw on the signals.
##
## A mod with the UI data (docs/PROTOCOL.md, "Factorio's windows") sends `slots`, `qb`, `rdet`,
## `craftable`, `cq`, `techs`, `rs` and `rdone`; older mods only `inv` (item totals, no slots) and
## `recipes` (names only), and then the inventory is shown as those stacks in order followed by
## empty slots, recipes have no groups, ingredients or times, and the quickbar is kept by the
## client (user://quickbar.cfg).

signal inventory_changed
## (fix/slots-lag) A `slots` message (or the old bridge's totals) changed the slots, said at once in the message,
## while inventory_changed waits for the frame's end with slots_coalesce: predicted.gd's L2 spends, which go by
## the order of `add` and the inventory heard.
signal inventory_arrived
signal recipes_changed
signal quickbar_changed
signal queue_changed
signal research_changed
## Research finished (`rdone`, one message a tick): `done` is [{"name", "level"}] in order (level 0 for a
## technology of one level), `more` how many more finished than it names, `tick` the tick they did.
signal research_done(done: Array, more: int, tick: int)
signal guns_changed
## A chunk's map chart arrived (chunk coordinates).
signal map_changed(chunk: Vector2i)
signal tags_changed
## The surfaces the map can show (`surfs`) or the one it shows changed.
signal map_surfaces_changed
signal trains_changed
## R4: remote driving unit changed (`rd` message from the bridge, 0 when stopped).
signal remote_drive_changed(unit: int)
## Factorio's trains overview: the list arrived (`trl`), or a window asked to see it.
signal trains_overview_changed
signal trains_overview_requested
## "Add station"'s answer arrived (`tra`): train_access[unit] changed.
signal train_access_changed(unit: int)
## The overview's Stations tab: the force's stops by name arrived (`tsl`).
signal stations_overview_changed
## A train path for the map arrived (`tpath`): train_path or stop_paths changed.
signal train_paths_changed
## Vulcanus' demolisher territories arrived or went (`terr`): territory_edges changed.
signal territories_changed
## The trains on the map's surface arrived (`mtr`): map_trains changed.
signal map_trains_changed
## The mod's answer to unghost(): `n` ghosts were removed (0: nothing there).
signal unghost_answered(q: int, n: int)
## The mod's answer to pick(): the building under a map point (`unit` 0: none) with its prototype id and place (1/256 tiles).
signal picked(q: int, unit: int, proto_id: int, fixed: Vector2i)
## A surface's roboports arrived and differ from before (`mrp`): roboports_of() and roboport_covers().
signal roboports_changed
## The mod's answer to ask_landing_pad(): the force's cargo landing pad on surface `si` (`found` false: none).
signal landing_pad_found(si: int, q: int, at: Vector2, found: bool)
## The mod answered about the hovered machine or beacon (`hinfo`): hover_info changed.
signal hover_info_changed
## The map view's resource patch under the mouse changed (L6: map_patch).
signal map_patch_changed
## M4: the bridge's answer to a map search (`msearch`, map_search.gd reads it).
signal map_search_answered(msg: Dictionary)
## The mod's answer to command(): its lines; `known` false when the bridge doesn't run that command.
signal command_answered(id: int, lines: Array, known: bool)
## The same answer whole (`cmdr`), for what reads more than its lines: `na` (not allowed to run
## commands here), `dbg` (/f3d-debug's state, debug_menu.gd).
signal command_reply(id: int, msg: Dictionary)
signal clipboard_changed
signal chat_received(from: String, text: String)
signal stats_received(kind: String, prec: int, rows: Array)
## The Bonuses window's `bonus` and the Permissions window's `perms` arrived.
signal bonuses_changed
signal perms_changed
signal logistics_changed
## The surface's planet changed (`planet`), or the streams below updated.
signal planet_changed
signal planet_data_changed
signal lightning_struck(position: Vector2, caught: bool)
signal rocket_launched(silo: int, position: Vector2, surface: String)
signal platform_state_changed(platform: int, state: String, old_state: String, location: String)
## The armour's or the open vehicle's equipment grid (`eq`), the character tab (`cinfo`) or the
## players (`pl`) changed.
signal equipment_changed(kind: String)
signal character_info_changed
signal players_changed
## A mod's windows (mgui): mod_gui.gd builds them.
signal mod_gui_received(msg: Dictionary)
## The client's character is dead (`dead`): ticks until the respawn, where it died (Vector2 tiles or null).
signal died(ticks: int, at)
## Space Age (space.lua): the solar system arrived (`smap`), asteroid chunks moved (`ach`).
signal space_map_changed
signal asteroid_chunks_changed
## The force's alerts (`al`), Factoriopedia's index (`pidx`) and pages (`pedia`), and the
## logistic networks window's list (`lnets`) and one network (`lnet`).
signal alerts_changed
signal pedia_index_changed
signal pedia_page_received(kind: String, name: String)
## QOL E5: `plock`, the answer to `pedia_locked` (Factoriopedia's "Show unresearched", factoriopedia.gd).
signal pedia_locked_received(msg: Dictionary)
signal lnets_changed
signal lnet_received(id: int)
signal lnet_locs_received(id: int, si: int, locs: Array)
## A map ping (a gps link clicked or posted in the chat): the map and minimap draw it a while.
signal pinged
## Where the other players are changed (`plp`).
signal others_moved

const MessageDecode := preload("res://scripts/net/message_decode.gd")
const PediaCache := preload("res://scripts/ui/factorio/pedia_cache.gd")
const Switches := preload("res://scripts/switches.gd")
const Wire := preload("res://scripts/util/wire.gd")
const Probing := preload("res://scripts/debug/probing.gd")
const Slot := preload("res://scripts/ui/factorio/slot.gd")

const QUICKBAR_SLOTS := 10
## The character's main inventory in 2.x, used until the mod sends the real size.
const DEFAULT_MAIN_SIZE := 80
## Where the client-side quickbar is kept (tests point it elsewhere).
static var save_path := "user://quickbar.cfg"
## (fix/slots-lag) A `slots` message updates the model's slots and counts at once but leaves the craftable
## counts and inventory_changed (the windows, quickbar, weapons, auto-sort, ...) to one flush at the frame's
## end, however many arrived (F held on a belt sends one every 6 ticks; behind, a frame handled many);
## `--slots-coalesce=off` = all of it inside every message, inventory_changed twice, as before.
static var slots_coalesce := not Switches.has("--slots-coalesce=off")
## A flush_inventory() is queued for the frame's end.
var _inventory_flush_queued := false
const NO_LIMIT := 1 << 30

## Main inventory, slot by slot: {"item": String, "count": int}, or {} for an empty slot.
var main_slots: Array = []
## Time.get_ticks_msec() expiry for new-item orange slot highlights, indexed 0-based like main_slots.
var main_highlights: Array[int] = []
## True once the mod sends real slots; until then main_slots are `inv`'s totals in order.
var has_slots := false
## Slot filters of the main inventory (Factorio's middle click): slot (1-based) -> item.
var main_filters := {}
## item -> total count in the main inventory.
var counts := {}

## L2 (the owner's playtest, its leftover): a build spends its item in the game on the bridge's next
## tick, but the inventory comes with its report, up to 30 ticks later; only the count at the cursor
## counted the builds sent meanwhile (predicted.gd spend). Now the quickbar and the inventory's slots
## show them gone at once too: `_spent` (item -> builds sent that the inventory heard still holds,
## factorio_ui.gd set_spent each frame) is taken off the stacks as the bridge takes them, the hand's
## slot first and then the stacks the hand refills from (L7), and given back when the game refuses a
## build (predicted.gd drops the spend). `--slot-counts=report`: the slots wait for the report, as
## before.
signal shown_changed
static var shown_fix := not (Switches.has("--slot-counts=report"))
var _spent := {}
## The main inventory slot (1-based) the hand holds its stack from, its item and quality (0, "": none).
var _spent_hand := 0
var _spent_held := ""
var _spent_quality := "normal"
## _spend_from_slots()'s answer for the slots and spends as they are ([] to work it out again).
var _shown: Array = []

## Hand-craftable recipes in Factorio's order, each a dictionary:
##   name, group, subgroup, order (strings, "" unknown), energy (seconds, -1 unknown),
##   ingredients and products ([[item, amount], ...], empty when unknown),
##   craftable (how many can be made now, -1 unknown).
var recipes: Array = []
## Item groups for the crafting tabs, in order (names). Empty without group data: no tabs.
var groups: Array = []
var _group_order: Array = []
## name -> recipe with details, kept across `recipes` updates and reconnects.
var _details := {}

## Quickbar: QUICKBAR_SLOTS item names, "" for an empty slot.
var quickbar: Array = []
## True once the mod keeps the quickbar (then pins are sent, not saved here).
var server_quickbar := false

## Crafting queue: [{"recipe", "count", "progress" (0..1)}]; today only its length (`me.q`).
var craft_queue: Array = []
var craft_queue_size := 0
## The queue as the game last said, and crafts asked for since that aren't in it yet
## (craft_queue shows both): {"recipe", "count", "tick", "at" (msec), "base" (the game's count then)}.
var _server_queue: Array = []
var _pending_crafts: Array = []
var _last_cq_tick := 0
## A `cq` this many ticks after the click includes the command; a click unanswered for this long
## was refused (a slow server's ticks are long).
const PREDICTED_CRAFT_TICKS := 6
const PREDICTED_CRAFT_MS := 1500

## The character's other inventories by slot ("guns", "ammo", "armor", "trash"), each a list like
## main_slots. Empty until the mod sends `slots`.
var other_slots := {}
## The mod's whole quickbar (100 names, 10 pages) and the page shown.
var quickbar_page := 1
## The second quickbar row's page (drawn below the page in use; "upper" is where it used to be)
## when the page chooser set it (0: the page after quickbar_page).
var quickbar_upper := 0
var _server_quickbar: Array = []
## I3: blueprint-library records pinned to the quickbar, as Factorio's quickbar holds them: slot (1-100
## on the mod's pages, 1-10 on the client's own quickbar) -> {"src": "mine" (the client's library,
## "path" its place there) or "game" / "player" ("ix", the mod's lists), "item" (its kind's item),
## "label", "ic" ([[type, name], ...])}, from `qb`'s `rec`. Such a slot's name in `quickbar` is "".
## `--quickbar-records=off`: none shown or pinned (a record held pins its item's name), as before.
static var quickbar_records := Switches.on("--quickbar-records")
var quickbar_recs := {}

## Technology name -> {order, prerequisites, ingredients [[pack, amount]], count, seconds,
## state (0 locked, 1 available, 2 researched), trigger}; and the research in progress.
var techs := {}
## Bumped by every `techs` message: the technology screen keys its list on it (not on the whole dictionary).
var techs_rev := 0
var research := ""
var research_progress := 0.0
## The technology that finished last, while nothing is being researched since (`rdone`), and the level
## it finished for a levelled one (else 0): a lab's window says "<name> finished. Press T." as
## Factorio's does (production_panels.gd lab). "" once a research is in progress.
var research_finished := ""
var research_finished_level := 0
## H2's recipe notifications: recipe name -> true for a recipe a research unlocked, until the mouse goes
## over it in the crafting panel or a recipe chooser (crafting_panel.gd).
var recipe_notes := {}
var research_queue: Array = []

## The map, chunk by chunk as requested with request_map(): Vector2i -> Image (n x n pixels, one per
## tiles-per-pixel square, north-west first), or null for a chunk the force hasn't charted yet.
var map_charts := {}
## What the map view's switches draw over each chunk (the chart's `ov`): Vector2i -> [[kind, x, y,
## ...], ...] with positions in tiles (docs/PROTOCOL.md "Map"); a chunk without any isn't kept.
var map_overlays := {}
## The stamps of the pictures the map holds (a chart's `st`), by surface: si -> {Vector2i -> stamp}. A request
## names them (`map` h), and the bridge answers an unchanged chunk with `same` instead of its picture.
var map_stamps := {}
## The last chart was `same` (the picture held is still the chunk's: map_cache.gd keeps it).
var map_chart_same := false
## The trains on the map's surface (`mtr`), six numbers per carriage: x, y (1/256 tile),
## orientation (1/1000 turn), length, width (1/256 tile), colour 0xRRGGBB.
var map_trains := PackedInt32Array()
## What radars cover on the map's surface (`mtr` `cov`): a square of chunks per working radar.
## With the ground round the character (COVERED_RADIUS) the rest of the map is dimmed, as Factorio's.
var map_coverage: Array[Rect2i] = []
var map_coverage_known := false
## A space platform's map (`mtr` all): everything on it counts as seen.
var map_coverage_all := false
const COVERED_RADIUS := 96.0
var _map_train_parts := PackedInt32Array()
var _map_trains_asked := -1000000
## Every roboport of the force on a surface (`mrp`, H13), for the map's logistic layer and what
## counts as seen (a chunk whose centre lies in a construction area, as the mod counts it):
## si -> {"l": PackedInt32Array [x, y, logistic radius, construction radius, ...] (1/256 tile),
## "at": {Vector2i (x, y): true}, "chunks": {Vector2i chunk: true}}. Asked for every
## ROBOPORTS_EVERY_MSEC while a map or the remote view needs them.
var _roboports := {}
var _roboport_parts := {}  # si -> [next part number, PackedInt32Array so far]
var _roboports_asked := {}  # si -> msec
var _roboport_q := 0
## Bumped whenever a surface's roboports change (the remote view's fog redraws).
var roboports_version := 0
const ROBOPORTS_EVERY_MSEC := 10000
var _lpad_q := 0
## Map tags: [{"id", "position" (Vector2, tiles), "text", "icon_type", "icon_name" ("" none)}].
var map_tags: Array = []
## The surfaces the map can show (`surfs`): [{"si", "name", "planet" ("" on a platform),
## "platform" (its name, "" on a planet), "pf" (platform index)}].
var map_surfaces: Array = []
## Factorio's trains overview (`trl`): [{"id", "state", "manual", "stop", "group", "carriages",
## "unit" (front carriage), "position" (tiles), "si", "speed" (tiles a tick), "cargo" [[item, count]],
## "fluid" [[fluid, amount]], "route" (its schedule's station names, temporary ones left out: O1),
## "route_n" (how many stops the route has; more than "route" when the mod cut it short)}].
var trains_overview: Array = []
## Which stops the open train can get to (`tra`, after train_access): unit -> {name: [accessible, stops]}
## for the names not every stop of which it can reach.
var train_access := {}
## The overview's Stations tab (`tsl`, O2): [{"si", "name", "stops", "trains", "limit" (the stops'
## limits added up, -1 none), "unlimited" (stops without a limit), "circuit_limit" (stops whose limit
## the circuit network sets), "disabled" (stops the circuit network disables)}]; `stations_known`
## once one came.
var stations_overview: Array = []
var stations_known := false
## Train paths for the map (`tpath`, O3), as Factorio draws them: the open locomotive's train
## ({"id", "si", "paths": [PackedVector2Array (tiles)]}) and the hovered train stop's incoming
## trains' ({"u", "si", "paths"}), {} when none. Each kept TRAIN_PATH_KEEP_MSEC after it came.
var train_path := {}
var stop_paths := {}
const TRAIN_PATH_KEEP_MSEC := 3000
var _train_path_asked := -1000000
var _stop_paths_asked := -1000000
var _stop_paths_unit := 0
## The surface the character is on (from `welcome` / `surface`), and the one the map shows (the
## map view's surface switcher; 0 or the same: the character's).
var character_si := 0
var map_si := 0

## Trains near the camera, by train id: {"state" (Factorio's train_state name), "manual" (bool),
## "speed" (tiles per tick, negative backwards), "station" (unit of the stop it is at, 0 none),
## "dest" (name of the stop it is heading for), "carriages" (units, front first)}; and each
## carriage's train id.
var trains := {}
var train_of_unit := {}

## The `guns` message: [[gun, ammo, magazines], ...] per gun slot ("" when empty), and the selected
## slot (1-based).
var guns: Array = []
var selected_gun := 1
## N3: the unit number of the car, tank or spidertron whose guns `guns` holds (0: the character's).
## While it is set the tool bar shows the vehicle's guns and ammo, as Factorio's does.
var guns_vehicle := 0

var _unghost_q := 0
var _pick_q := 0
## Demolisher territories (`terr`): their borders as tile segments, [a0, b0, a1, b1, ...] where a
## chunk of a territory meets ground that isn't that territory's.
var territory_edges := PackedVector2Array()
## The same territories' chunks (Vector2i -> true), which the map view stripes (G20), and the surface
## they are on (`si`; 0 when the mod didn't say: then the character's).
var territory_chunks := {}
var territory_si := 0
## Pollution by chunk on the map's surface (charts' `pol`).
var map_pollution := {}
var _territory_parts: Array = []
## What the mod says about the machine or beacon under the mouse (`hinfo`, G12): {"u" (its unit),
## "eff" ({sp, pr, co, po, q} in thousandths), "m" ([[module, count, quality], ...]), "b" (beacons
## reaching it), "n" (machines a beacon reaches), "de" (a beacon's distribution effectivity), "el"
## (its electricity, H20: {"e" joules in its buffer, "b" the buffer's size, "mx" / "mn" its max. and
## min. consumption in watts}), "rn" (a roboport's linked roboports, H14: [Vector2 tiles, ...]),
## "inv" (what is inside, I2: [[role, [[item, count, quality], ...]], ...]), "pr", "ps", "bn" (a
## craft's progress, its rate a second and the fuel left, I26, thousandths), "at" (msec read)}.
var hover_info := {}
var _hinfo_q := 0
## L6: the resource patch under the mouse on the map (`rpatch`): {"n" name, "a" amount summed, "c" how many, "y"?
## (an infinite one's yields summed, percent), "more"? (cut short), "o" (its tiles as rows [y, x, length, ...]),
## "q"}, or {} for none.
var map_patch := {}
var _patch_q := 0
var _patch_tile := Vector2i(1 << 30, 1 << 30)
## Wait at most this long for an in-flight `hinfo` answer before allowing a switch to another
## entity (prevents flooding the server when sweeping across machines while staying instant when
## the previous answer has arrived).
const HINFO_PENDING_MSEC := 120
var _hinfo_unit := 0
var _hinfo_msec := -100000
var _hinfo_pending := false
## The clipboard while pasting (`clip`): [{"p" (proto id), "at" (Vector2 tiles from its centre), "d"}].
var clipboard: Array = []
## Blueprints and planners: exchange strings, the libraries, undo entries, qualities (planner_model.gd).
var planners = preload("res://scripts/ui/factorio/planner_model.gd").new()
## Build cursor previews (`eprops`): proto id -> {"under" (underground reach, tiles), "wire" (pole
## wire reach), "supply" (half side of a pole's supply area), "x" (the overlay drawn on hover and
## while placing: inserter vectors, roboport and drill areas, fluid connections; PROTOCOL.md)}.
var eprops := {}
## What items do besides building their entity (`iuse`): item -> {"t": [tile, other direction's
## tile or "", {tile id it may go on: true}], "c": [capsule action type, range, radius], "r":
## [support entity, elevated allowed 0/1] (rail planners), "b" / "p": the belt's underground or the
## pipe's pipe-to-ground item}.
var item_uses := {}
## Chat lines, oldest first: [from, text, time (msec)].
var chat_log: Array = []
var _command_id := 0
## Answers handed over as they were read (answer_read): id -> true, until their turn comes.
var _answered_early := {}
## The character's logistic requests (`clog`): [{"item", "min", "max" (-1 none), "quality"}],
## whether they are on, and whether unrequested items go to the trash.
var char_requests: Array = []
## The force has researched the character's logistics: the bridge sends `clog` only once the
## character has a requester point (character_logistic_requests), so the first one says so (J8: the
## character window's Logistics tab shows from then on).
var char_logistics := false
var char_requests_on := true
var char_trash_unrequested := false
## Its logistic sections one by one (`clog.sec`, the hub's form: {"i", "g", "on", "m", "man", "f"}),
## and the force's logistic group names (`clog.lgs`); null when the mod doesn't send them.
var char_sections = null
var logistic_groups: Array = []
## Items on the way (`clog.del`) and scheduled for pickup (`clog.pick`) to the character.
var char_deliver: Array = []
var char_pickup: Array = []
## The character's colour (`ccol`); Factorio's default player orange until the mod says.
var char_color := Color8(255, 161, 66)
var char_color_known := false
## The logistic network the character stands in (`ln`): {"id", "logistic" [available, all],
## "construction" [available, all]}, or {} outside any network.
var network := {}
## What robots near the camera carry (`rc`): unit -> {"item_id" (world.protos.item_name), "count", "quality"}.
var robot_cargo := {}
var robot_cargo_rev := 0

## The planet the character is on (`planet`): {"name" ("space" on a platform), "props" (surface
## properties: gravity, pressure, magnetic-field, solar-power, ...), "day" (ticks per day),
## "always_day", "min_brightness", "solar" (multipliers, 1 = Nauvis), "dusk", "evening",
## "morning", "dawn" (day fractions)}; and each heat source's heating radius by entity prototype id.
var planet := {}
var heating_radius := {}
## Demolishers (`seg`): unit -> {"proto": id, "segments": [{"proto", "position" (Vector2, tiles),
## "orientation"}], head first}.
var demolishers := {}
var demolishers_serial := 0  # counts `seg`s, so demolishers.gd sees each one
## Gleba: plant growth (`pg`) by position (Vector2, tiles) -> 0..1, spawners' units out (`sp`),
## spider units' feet (`legs`, unit -> PackedVector2Array), freshness on belts (`bf`, unique id -> 0..1).
var plant_growth := {}
var spawner_units := {}
var legs := {}
var legs_heard := 0  # `legs` messages so far (vehicle_anim.gd: which planet data is new feet)
var belt_freshness := {}
## Aquilo: units of frozen machines (`fz`).
var frozen := {}
## Cargo pods near the camera (`cp`): unit -> {"state", "destination", "surface"}.
var cargo_pods := {}
## The solar system (`smap`): locations [{"name", "type", "position" (Vector2, star map units),
## "unlocked", "surface"}] and connections [{"from", "to", "length" (km), "danger" (0..1)}].
var space_locations: Array = []
var space_connections: Array = []
## Asteroid chunks near the camera on a platform (`ach`): [{"name", "position", "velocity"
## (Vector2, tiles and tiles per second)}], and when they arrived (msec).
var asteroid_chunks: Array = []
var asteroid_chunks_msec := 0
## Belt items better than normal (`bq`): unique id -> quality.
var belt_quality := {}
## What can't be built on this surface (`planet.nb`): entity prototype id -> [property, min, max].
var not_buildable := {}

## Equipment grids (`eq`) by kind: "char" (the armour's) and "veh" (the open or driven vehicle's):
## {"unit", "w", "h" (0: none), "equipment": [{"name", "x", "y", "w", "h", "quality", "energy",
## "max_energy", "shield", "max_shield", "ghost"}], "shield", "max_shield", "battery", "max_battery",
## "power" (W made), "movement" (bonus, 1 = +100 %), "inventory", "movement_on", "night_vision",
## "roboport_on" (-1: no switch)}.
var grids := {"char": {"unit": 0, "w": 0, "h": 0, "equipment": []}, "veh": {"unit": 0, "w": 0, "h": 0, "equipment": []}}
## The character tab (`cinfo`): the message's fields as they came (see docs/PROTOCOL.md).
var character_info := {}
## The game's players (`pl`): [{"index", "name", "connected", "color", "unit" (their character, 0
## none), "surface", "admin", "afk" (ticks), "tag"}]; which one the client plays (0: the bridge's own
## character) and the client's character unit.
var players: Array = []
var me_player := 0
var me_unit := 0
## Where the other connected players are (`plp`), on surface `other_players_si`: player index ->
## [position (tiles), heading (radians)]. The map and minimap draw them (others_on).
var other_players := {}
var other_players_si := 0
## --map-players=off: the map and minimap show only your own character, as before M2.
static var map_players := not Switches.has("--map-players=off")

## The force's alerts, in the mod's order: [{"kind", "count", "entities": [{"position" (tiles), "si",
## "name", "unit", "subject"}]}]. alerts_known is false until the mod sends any (an old mod).
var alerts: Array = []
var alerts_known := false
## Factoriopedia: [{"kind", "name", "group", "sub", "order"}] in the mod's order, the groups (tabs)
## [[group, order], ...], and pages by "kind/name" ({"found": bool, "d": {...}}).
var pedia_index: Array = []
var pedia_groups: Array = []
var pedia_pages := {}
var _pedia_asked := {}  # "kind/name" -> msec of the request
var _pedia_index_asked := -100000
var _pedia_fp := ""
var _pedia_dirty := false
var _pedia_dirty_msec := 0
## The logistic networks window: [{"id", "si", "surface", "logistic": [available, all], "construction",
## "cells", "storages", "providers", "requesters", "position" (tiles), "name"}], and networks' contents
## by id ({"id", "logistic", "construction", "items": [[item, count, quality?], ...],
## "members": [[proto, count], ...], "req": [[item, req, missing, quality?], ...],
## "transit": [[item, count, quality?], ...], "ch": [charging, waiting]}).
var lnets: Array = []
var lnet := {}
## The last statistics reply's graph lines ([[name, [in...], [out...]], ...]).
var stats_graph: Array = []
## An electric network's accumulators (`stats` kind electric, `st`): [[name, stored J averaged over the
## time scale, stored J now], ...].
var stats_storage: Array = []
## An electric network's last update (`ef`, joules per tick): [met, demand, used, available,
## stored, capacity], or [] when the mod couldn't read it.
var stats_flow: Array = []
## `bonus`: [[kind, value, [item names]], ...]; `perms`: [[group, [player names]], ...] and the
## client's player's group.
var bonuses: Array = []
var perm_groups: Array = []
var perm_me := ""
## Map pings: [[position (tiles), msec], ...], the newest last.
var pings: Array = []
const PING_SECONDS := 6.0

var _craftable := {}  # recipe -> count, from `craftable`
var _raw_cache := {}  # recipe -> total_raw()'s answer
var _raw_by_product := {}  # item -> the hand recipe that makes it
const RAW_DEPTH := 32
var _rdet: Array = []  # the latest complete `rdet` records
var hand_categories: Array = []  # crafting categories the character can craft by hand (`rdet.hc`)
var category_machines := {}  # crafting category -> [machine prototype names in Factorio order] (`rdet.cm`)
var _parts := {}  # message type -> the multi-part list being received



## The character's build distance in tiles, from `cinfo` (bonuses from research and other mods
## included); Factorio's base 10 until the first `cinfo` arrives.
func build_reach() -> float:
	return float(character_info.get("build", 100)) / 10.0


## Issue #24: the character's reach for mining by hand in tiles, from `cinfo` (`rreach` for a resource,
## else `reach`; bonuses included); Factorio 2.1's base 2.7 and 10 until the first `cinfo` arrives.
func mine_reach(resource: bool) -> float:
	if resource:
		return float(character_info.get("rreach", 27)) / 10.0
	return float(character_info.get("reach", 100)) / 10.0

## Whether the force may mine with fluid (the "Uranium mining" research's effect), from `cinfo` mwf; true from a bridge
## that doesn't send it, or before the first `cinfo` (the drill's preview then refuses nothing more than before).
func mines_with_fluid() -> bool:
	return int(character_info.get("mwf", 1)) != 0


func _init() -> void:
	quickbar.resize(QUICKBAR_SLOTS)
	quickbar.fill("")
	_load_quickbar()
	set_inventory_totals([])


## Takes a bridge message if it is UI data; returns false for anything else.
func handle(msg: Dictionary) -> bool:
	match str(msg.get("t", "")):
		"inv":
			set_inventory_totals(Wire.array(msg.get("l")))
		"recipes":
			set_recipe_list(Wire.array(msg.get("l")))
		"slots":
			var t_sl := Time.get_ticks_usec() if Probing.on else 0
			var later := slots_coalesce
			var lists = msg.get("l")
			main_filters.clear()
			for f in Wire.array(msg.get("fl")):
				if f is Array and f.size() >= 2:
					main_filters[int(f[0])] = str(f[1])
			if lists is Dictionary:
				other_slots.clear()
				for role in lists:
					var list := Wire.array(lists[role])
					if role == "main":
						set_inventory_slots(list, list.size(), later)
					else:
						other_slots[role] = _slot_dicts(list)
				# The icons of blueprints, books and planners, drawn over the item (slot.gd).
				for e in Wire.array(msg.get("ic")):
					var at := int(e[0]) - 1 if e is Array and e.size() >= 2 else -1
					if at >= 0 and at < main_slots.size() and not (main_slots[at] as Dictionary).is_empty():
						main_slots[at]["icons"] = Wire.array(e[1])
				inventory_arrived.emit()
				if later:
					_inventory_later()
				else:
					inventory_changed.emit()
			if Probing.on:
				Probing.add("sl_msg", t_sl)  # (--stutter-probe) the message itself; its flush is sl_craft + sl_<listener>
		"qb":
			quickbar_page = maxi(1, int(msg.get("p", 1)))
			_server_quickbar = Wire.array(msg.get("l"))
			quickbar_recs = _recs_of(msg.get("rec"))
			var first := (quickbar_page - 1) * QUICKBAR_SLOTS
			set_quickbar(_server_quickbar.slice(first, first + QUICKBAR_SLOTS))
		"rdet":
			if msg.has("hc"):
				hand_categories = []
				for cat in Wire.array(msg.get("hc")):
					hand_categories.append(str(cat))
			if msg.has("cm") and msg["cm"] is Dictionary:
				category_machines = {}
				var cm_dict: Dictionary = msg["cm"]
				for cat in cm_dict:
					var machines: Array[String] = []
					for m in Wire.array(cm_dict[cat]):
						machines.append(str(m))
					category_machines[str(cat)] = machines
			var list = _gather(msg)
			if list != null:
				_rdet = list
				_apply_recipe_details()
		"craftable":
			_craftable.clear()
			for entry in Wire.array(msg.get("l")):
				if entry is Array and entry.size() >= 2:
					_craftable[str(entry[0])] = int(entry[1])
			if not _rdet.is_empty():
				_apply_recipe_details()
		"cq":
			var progress := int(msg.get("pr", 0)) / 1000.0
			var entries: Array = []
			for entry in Wire.array(msg.get("l")):
				if entry is Array and entry.size() >= 4:
					entries.append({"index": int(entry[0]), "recipe": str(entry[1]), "count": int(entry[2]),
						"progress": progress if entries.is_empty() else 0.0, "pre": int(entry[3]) == 1})
			set_craft_queue(entries)
		"techs":
			var list = _gather(msg)
			if list != null:
				techs.clear()
				for r in list:
					if r is Array and r.size() >= 8:
						techs[str(r[0])] = {
							"order": str(r[1]), "prerequisites": Wire.array(r[2]), "ingredients": Wire.array(r[3]),
							"count": int(r[4]), "seconds": float(r[5]), "state": int(r[6]), "trigger": str(r[7]),
							"effects": [], "level": 1, "max_level": 1, "trigger_detail": [], "saved": 0.0, "formula": "",
						}
						if r.size() >= 14:
							var t: Dictionary = techs[str(r[0])]
							t["effects"] = Wire.array(r[8])
							t["level"] = int(r[9])
							t["max_level"] = int(r[10])
							t["trigger_detail"] = Wire.array(r[11])
							t["saved"] = int(r[12]) / 1000.0
							t["formula"] = str(r[13])
						techs[str(r[0])]["essential"] = int(r[14]) == 1 if r.size() >= 15 else true
						# Effects the bridge left out to keep a giant record sendable (a recycling
						# technology with thousands of modded recipes).
						techs[str(r[0])]["effects_more"] = int(r[15]) if r.size() >= 16 else 0
				techs_rev += 1
				research_changed.emit()
		"chart":
			if not _shown_surface(msg):
				return true
			var chunk := Vector2i(int(msg.get("cx", 0)), int(msg.get("cy", 0)))
			var n := int(msg.get("n", 0))
			# `same`: the picture held (its stamp named in the request) is still the chunk's; pollution and
			# the overlay come as they are now.
			map_chart_same = msg.has("same")
			if not map_chart_same:
				var pal := Wire.array(msg.get("pal"))
				var px := Wire.array(msg.get("px"))
				# Made on the bridge's parsing thread when the message was read (message_decode.gd).
				var image: Image = msg.get("_img") if msg.get("_img") is Image else null
				if image == null and n > 0 and px.size() == n * n:
					image = chart_image(n, pal, px)
				map_charts[chunk] = image
				var stamps: Dictionary = map_stamps.get(int(msg.get("si", shown_surface())), {})
				if image != null and msg.has("st"):
					stamps[chunk] = int(msg["st"])
					map_stamps[int(msg.get("si", shown_surface()))] = stamps
				else:
					stamps.erase(chunk)
			if msg.has("pol"):
				map_pollution[chunk] = int(msg["pol"])
			else:
				map_pollution.erase(chunk)
			var ov: Array = []
			for r in Wire.array(msg.get("ov")):
				if r is Array and r.size() >= 3:
					var entry: Array = r.duplicate()
					entry[1] = int(r[1]) / 256.0
					entry[2] = int(r[2]) / 256.0
					if str(r[0]) == "w" and r.size() >= 5:  # a wire's other end, in tiles too
						entry[3] = int(r[3]) / 256.0
						entry[4] = int(r[4]) / 256.0
					ov.append(entry)
			if ov.is_empty():
				map_overlays.erase(chunk)
			elif n > 0 or map_chart_same:
				map_overlays[chunk] = ov
			map_changed.emit(chunk)
		"clog":
			char_logistics = true
			char_requests = _requests(msg.get("l"))
			char_requests_on = int(msg.get("on", 1)) == 1
			char_trash_unrequested = int(msg.get("trash", 0)) == 1
			char_sections = Wire.array(msg.get("sec")).duplicate(true) if msg.has("sec") else null
			logistic_groups = Wire.array(msg.get("lgs"))
			char_deliver = Wire.array(msg.get("del"))
			char_pickup = Wire.array(msg.get("pick"))
			logistics_changed.emit()
		"ccol":
			var c := Wire.array(msg.get("c"))
			if c.size() >= 3:
				char_color = Color8(int(c[0]), int(c[1]), int(c[2]))
				char_color_known = true
				logistics_changed.emit()
		"ln":
			network = {}
			if int(msg.get("id", 0)) != 0:
				network = {"id": int(msg.get("id")), "logistic": Wire.array(msg.get("log")), "construction": Wire.array(msg.get("con"))}
			logistics_changed.emit()
		"planet":
			planet = {"name": str(msg.get("name", "")), "props": msg.get("props") if msg.get("props") is Dictionary else {},
				"day": int(msg.get("day", 0)), "always_day": int(msg.get("always", 0)) == 1,
				"min_brightness": int(msg.get("mb", 0)) / 1000.0, "solar": int(msg.get("sol", 1000)) / 1000.0,
				"dusk": int(msg.get("dusk", 0)) / 1000.0, "evening": int(msg.get("evening", 0)) / 1000.0,
				"morning": int(msg.get("morning", 0)) / 1000.0, "dawn": int(msg.get("dawn", 0)) / 1000.0}
			heating_radius.clear()
			for h in Wire.array(msg.get("heat")):
				if h is Array and h.size() >= 2:
					heating_radius[int(h[0])] = float(h[1])
			not_buildable.clear()
			for r in Wire.array(msg.get("nb")):
				if r is Array and r.size() >= 4:
					not_buildable[int(r[0])] = [str(r[1]), float(r[2]), float(r[3])]
			planet_changed.emit()
		"seg":
			demolishers.clear()
			for r in Wire.array(msg.get("l")):
				if r is Array and r.size() >= 3:
					var segs: Array = []
					var f := Wire.array(r[2])
					var i := 0
					while i + 3 < f.size():
						segs.append({"proto": int(f[i]), "position": Vector2(int(f[i + 1]), int(f[i + 2])) / 256.0,
							"orientation": int(f[i + 3]) / 1000.0})
						i += 4
					demolishers[int(r[0])] = {"proto": int(r[1]), "segments": segs}
			demolishers_serial += 1
			planet_data_changed.emit()
		"lt":
			for r in Wire.array(msg.get("l")):
				if r is Array and r.size() >= 3:
					lightning_struck.emit(Vector2(int(r[0]), int(r[1])) / 256.0, int(r[2]) == 1)
		"pg":
			plant_growth.clear()
			var l := Wire.array(msg.get("l"))
			var i := 0
			while i + 3 < l.size():
				plant_growth[Vector2(int(l[i + 1]), int(l[i + 2])) / 256.0] = int(l[i + 3]) / 1000.0
				i += 4
			planet_data_changed.emit()
		"sp":
			spawner_units.clear()
			var l := Wire.array(msg.get("l"))
			var i := 0
			while i + 1 < l.size():
				spawner_units[int(l[i])] = int(l[i + 1])
				i += 2
			planet_data_changed.emit()
		"legs":
			legs_heard += 1
			legs.clear()
			for r in Wire.array(msg.get("l")):
				if r is Array and r.size() >= 2:
					var feet := PackedVector2Array()
					var f := Wire.array(r[1])
					var i := 0
					while i + 1 < f.size():
						feet.append(Vector2(int(f[i]), int(f[i + 1])) / 256.0)
						i += 2
					legs[int(r[0])] = feet
			planet_data_changed.emit()
		"bf":
			if int(msg.get("part", 1)) == 1:
				belt_freshness.clear()
			var l := Wire.array(msg.get("l"))
			var i := 0
			while i + 1 < l.size():
				belt_freshness[int(l[i])] = int(l[i + 1]) / 1000.0
				i += 2
		"fz":
			frozen.clear()
			for u in Wire.array(msg.get("l")):
				frozen[int(u)] = true
			planet_data_changed.emit()
		"cp":
			cargo_pods.clear()
			for r in Wire.array(msg.get("l")):
				if r is Array and r.size() >= 4:
					cargo_pods[int(r[0])] = {"state": str(r[1]), "destination": str(r[2]), "surface": str(r[3])}
					if r.size() >= 6:
						cargo_pods[int(r[0])]["to"] = Vector2(float(r[4]), float(r[5])) / 256.0
			planet_data_changed.emit()
		"smap":
			space_locations.clear()
			for r in Wire.array(msg.get("loc")):
				if r is Array and r.size() >= 6:
					space_locations.append({"name": str(r[0]), "type": str(r[1]), "position": Vector2(int(r[2]), int(r[3])) / 1000.0,
						"unlocked": int(r[4]) == 1, "surface": int(r[5]) == 1,
						"magnitude": int(r[6]) / 1000.0 if r.size() >= 9 else 1.0, "orbit": int(r[7]) == 1 if r.size() >= 9 else true,
						"label": int(r[8]) / 1000.0 if r.size() >= 9 else 0.25})
			space_connections.clear()
			for r in Wire.array(msg.get("con")):
				if r is Array and r.size() >= 4:
					space_connections.append({"from": str(r[0]), "to": str(r[1]), "length": int(r[2]), "danger": int(r[3]) / 1000.0})
			space_map_changed.emit()
		"ach":
			asteroid_chunks.clear()
			for r in Wire.array(msg.get("l")):
				if r is Array and r.size() >= 5:
					asteroid_chunks.append({"name": str(r[0]), "position": Vector2(int(r[1]), int(r[2])) / 256.0,
						"velocity": Vector2(int(r[3]), int(r[4])) / 256.0})
			asteroid_chunks_msec = Time.get_ticks_msec()
			asteroid_chunks_changed.emit()
		"bq":
			belt_quality.clear()
			for r in Wire.array(msg.get("l")):
				if r is Array and r.size() >= 2:
					belt_quality[int(r[0])] = str(r[1])
		"rk":
			rocket_launched.emit(int(msg.get("u", 0)), Vector2(int(msg.get("x", 0)), int(msg.get("y", 0))) / 256.0, str(msg.get("s", "")))
		"rd":
			remote_drive_changed.emit(int(msg.get("u", 0)))
		"pst":
			platform_state_changed.emit(int(msg.get("i", 0)), str(msg.get("st", "")), str(msg.get("old", "")), str(msg.get("loc", "")))
		"rc":
			robot_cargo.clear()
			var l := Wire.array(msg.get("l"))
			var i := 0
			while i + 2 < l.size():
				robot_cargo[int(l[i])] = {"item_id": int(l[i + 1]), "count": int(l[i + 2]), "quality": "normal"}
				i += 3
			var q_arr := Wire.array(msg.get("q"))
			var qi := 0
			while qi + 1 < q_arr.size():
				var qu := int(q_arr[qi])
				var entry: Variant = robot_cargo.get(qu)
				if entry is Dictionary:
					(entry as Dictionary)["quality"] = str(q_arr[qi + 1])
				qi += 2
			robot_cargo_rev += 1
		"tr":
			trains.clear()
			train_of_unit.clear()
			for r in Wire.array(msg.get("l")):
				if r is Array and r.size() >= 7:
					var id := int(r[0])
					var units: Array = []
					for u in Wire.array(r[6]):
						units.append(int(u))
						train_of_unit[int(u)] = id
					trains[id] = {"state": str(r[1]), "manual": int(r[2]) == 1, "speed": int(r[3]) / 1000.0,
						"station": int(r[4]), "dest": str(r[5]), "carriages": units}
			trains_changed.emit()
		"trl":
			var list = _gather(msg)
			if list != null:
				trains_overview.clear()
				for r in list:
					if r is Array and r.size() >= 13:
						trains_overview.append({"id": int(r[0]), "state": str(r[1]), "manual": int(r[2]) == 1, "stop": str(r[3]),
							"group": str(r[4]), "carriages": int(r[5]), "unit": int(r[6]),
							"position": Vector2(int(r[7]), int(r[8])) / 256.0, "si": int(r[9]), "speed": int(r[10]) / 1000.0,
							"cargo": Wire.array(r[11]), "fluid": Wire.array(r[12]), "dist": int(r[13]) if r.size() >= 14 else -1,
							"route": Wire.array(r[14]).map(func(n) -> String: return str(n)) if r.size() >= 16 else [],
							"route_n": int(r[15]) if r.size() >= 16 else -1})
				trains_overview_changed.emit()
		"tra":
			var by_name := {}
			for r in Wire.array(msg.get("l")):
				if r is Array and r.size() >= 3:
					by_name[str(r[0])] = [int(r[1]), int(r[2])]
			train_access[int(msg.get("u", 0))] = by_name
			train_access_changed.emit(int(msg.get("u", 0)))
		"tsl":
			var stations = _gather(msg)
			if stations != null:
				stations_overview.clear()
				for r in stations:
					if r is Array and r.size() >= 8:
						stations_overview.append({"si": int(r[0]), "name": str(r[1]), "stops": int(r[2]), "trains": int(r[3]),
							"limit": int(r[4]), "unlimited": int(r[5]), "circuit_limit": int(r[6]), "disabled": int(r[7])})
				stations_known = true
				stations_overview_changed.emit()
		"tpath":
			var paths: Array = []
			for r in Wire.array(msg.get("l")):
				var flat := Wire.array(r)
				var line := PackedVector2Array()
				for i in range(1, flat.size() - 1, 2):
					line.append(Vector2(int(flat[i]), int(flat[i + 1])) / 256.0)
				if line.size() >= 2:
					paths.append(line)
			var got := {"si": int(msg.get("si", 0)), "paths": paths, "at": Time.get_ticks_msec()}
			if int(msg.get("id", 0)) > 0:
				got["id"] = int(msg["id"])
				train_path = got
			elif int(msg.get("u", 0)) > 0:
				got["u"] = int(msg["u"])
				stop_paths = got
			train_paths_changed.emit()
		"surfs":
			map_surfaces.clear()
			for r in Wire.array(msg.get("l")):
				if r is Array and r.size() >= 5:
					map_surfaces.append({"si": int(r[0]), "name": str(r[1]), "planet": str(r[2]),
						"platform": str(r[3]), "pf": int(r[4])})
			map_surfaces_changed.emit()
		"tags":
			if not _shown_surface(msg):
				return true
			map_tags.clear()
			for r in Wire.array(msg.get("l")):
				if r is Array and r.size() >= 6:
					map_tags.append({"id": int(r[0]), "position": Vector2(int(r[1]), int(r[2])) / 256.0,
						"text": str(r[3]), "icon_type": str(r[4]), "icon_name": str(r[5])})
			tags_changed.emit()
		"unghost":
			unghost_answered.emit(int(msg.get("q", 0)), int(msg.get("n", 0)))
		"pick":
			picked.emit(int(msg.get("q", 0)), int(msg.get("u", 0)), int(msg.get("p", 0)),
				Vector2i(int(msg.get("x", 0)), int(msg.get("y", 0))))
		"mrp":
			_roboport_part(msg)
		"lpad":
			landing_pad_found.emit(int(msg.get("si", 0)), int(msg.get("q", 0)),
				Vector2(int(msg.get("x", 0)), int(msg.get("y", 0))) / 256.0, msg.has("x") and msg.has("y"))
		"rpatch":
			if int(msg.get("q", 0)) == _patch_q:
				var patch := {}
				if msg.has("n"):
					patch = {"n": str(msg["n"]), "a": int(msg.get("a", 0)), "c": int(msg.get("c", 0)), "q": _patch_q,
						"o": Wire.array(msg.get("o"))}
					if msg.has("y"):
						patch["y"] = int(msg["y"])
					if msg.has("more"):
						patch["more"] = 1
				map_patch = patch
				map_patch_changed.emit()
		"msearch":
			map_search_answered.emit(msg)
		"hinfo":
			if int(msg.get("q", 0)) == _hinfo_q:
				_hinfo_pending = false
				var info := {"u": int(msg.get("u", 0)), "m": []}
				# L11: a pipe's pipeline extent and limit, and whether it is overextended; L6: a resource's amount.
				if msg.get("pl") is Array and (msg["pl"] as Array).size() >= 2:
					info["pl"] = [int(msg["pl"][0]), int(msg["pl"][1])]
				if msg.has("ox"):
					info["ox"] = 1
				if msg.has("ra"):
					info["ra"] = int(msg["ra"])
				if msg.get("eff") is Dictionary:
					var eff := {}
					for k in msg["eff"]:
						eff[str(k)] = int(msg["eff"][k])
					info["eff"] = eff
				for r in Wire.array(msg.get("m")):
					if r is Array and r.size() >= 2:
						info["m"].append([str(r[0]), int(r[1]), str(r[2]) if r.size() >= 3 else "normal"])
				for k in ["b", "n", "de"]:
					if msg.has(k):
						info[k] = int(msg[k])
				if msg.has("rn"):
					var links: Array = []
					var flat := Wire.array(msg["rn"])
					for i in range(0, flat.size() - 1, 2):
						links.append(Vector2(int(flat[i]), int(flat[i + 1])) / 256.0)
					info["rn"] = links
				if msg.get("el") is Dictionary:
					var el := {}
					for k in ["e", "b", "mx", "mn"]:
						el[k] = float(msg["el"].get(k, 0.0))
					info["el"] = el
				# I2: what is inside, [[role, [[item, count, quality], ...]], ...]
				var inv: Array = []
				for rec in Wire.array(msg.get("inv")):
					if rec is Array and rec.size() >= 2:
						var items: Array = []
						for it in Wire.array(rec[1]):
							if it is Array and it.size() >= 2:
								items.append([str(it[0]), int(it[1]), str(it[2]) if it.size() >= 3 else "normal"])
						if not items.is_empty():
							inv.append([str(rec[0]), items])
				if not inv.is_empty():
					info["inv"] = inv
				# I26: progress and fuel for the panel's bars, and when they were read
				for k in ["pr", "ps", "bn"]:
					if msg.has(k):
						info[k] = int(msg[k])
				# J15: a crafter's ingredients and products a second, {i, o}: [[type, name, thousandths], ...]
				if msg.get("io") is Dictionary:
					var io := {}
					for k in ["i", "o"]:
						var rows: Array = []
						for r in Wire.array(msg["io"].get(k)):
							if r is Array and r.size() >= 3:
								rows.append([str(r[0]), str(r[1]), int(r[2])])
						io[k] = rows
					info["io"] = io
				if msg.has("fl"):
					var fl: Array = []
					for box in Wire.array(msg["fl"]):
						if box is Dictionary:
							var bd: Dictionary = box
							var fname := str(bd.get("fluid", ""))
							if fname != "":
								fl.append({
									"fluid": fname,
									"amount": int(bd.get("amount", 0)),
									"capacity": int(bd.get("capacity", 0)),
									"temperature": int(bd.get("temperature", 15)),
								})
					if not fl.is_empty():
						info["fl"] = fl
				if msg.get("ln") is Dictionary:
					info["ln"] = (msg["ln"] as Dictionary).duplicate(true)
				info["at"] = Time.get_ticks_msec()
				hover_info = info
				hover_info_changed.emit()
		"cmdr":
			if _answered_early.erase(int(msg.get("id", 0))):
				return true  # answered when it was read
			var lines: Array = []
			for l in Wire.array(msg.get("l")):
				lines.append(str(l))
			command_answered.emit(int(msg.get("id", 0)), lines, int(msg.get("ok", 1)) != 0)
			command_reply.emit(int(msg.get("id", 0)), msg)
		"terr":
			if int(msg.get("part", 1)) == 1:
				_territory_parts.clear()
			_territory_parts.append_array(Wire.array(msg.get("l")))
			if int(msg.get("part", 1)) >= int(msg.get("parts", 1)):
				territory_edges = territory_borders(_territory_parts)
				territory_chunks.clear()
				for t in _territory_parts:
					var flat := Wire.array(t)
					for i in range(0, flat.size() - 1, 2):
						territory_chunks[Vector2i(int(flat[i]), int(flat[i + 1]))] = true
				territory_si = int(msg.get("si", 0))
				territories_changed.emit()
		"mtr":
			if int(msg.get("si", 0)) == shown_surface():
				if int(msg.get("part", 1)) == 1:
					_map_train_parts.clear()
					if msg.has("cov"):
						var cov := Wire.array(msg.get("cov"))
						map_coverage.clear()
						for i in range(0, cov.size() - 2, 3):
							var d := int(cov[i + 2])
							map_coverage.append(Rect2i(int(cov[i]) - d, int(cov[i + 1]) - d, 2 * d + 1, 2 * d + 1))
						map_coverage_known = true
						map_coverage_all = int(msg.get("all", 0)) == 1
				for v in Wire.array(msg.get("l")):
					_map_train_parts.append(int(v))
				if int(msg.get("part", 1)) >= int(msg.get("parts", 1)):
					map_trains = _map_train_parts.duplicate()
					map_trains_changed.emit()
		"bp", "bp_ok", "bpl", "hist", "quals":
			planners.handle(msg)
		"clip":
			clipboard.clear()
			for r in Wire.array(msg.get("l")):
				if r is Array and r.size() >= 4:
					var entry := {"p": int(r[0]), "at": Vector2(int(r[1]), int(r[2])) / 256.0, "d": int(r[3])}
					if r.size() >= 5 and r[4] is Dictionary:
						var extra: Dictionary = (r[4] as Dictionary).duplicate()
						if int(extra.get("f", 0)) == 1:
							entry["f"] = true
						entry["x"] = extra
					clipboard.append(entry)
			clipboard_changed.emit()
		"iuse":
			if int(msg.get("part", 1)) == 1:
				item_uses.clear()
			for r in Wire.array(msg.get("l")):
				if not (r is Array and r.size() >= 3):
					continue
				var item := str(r[0])
				var kind := str(r[1])
				var u: Dictionary = item_uses.get(item, {})
				match kind:
					"t":
						var on := {}
						for id in (r[4] if r.size() > 4 and r[4] is Array else []):
							on[int(id)] = true
						u["t"] = [str(r[2]), str(r[3]) if r.size() > 3 else "", on]
					"c":
						u["c"] = [str(r[2]), float(r[3]) if r.size() > 3 else 0.0, float(r[4]) if r.size() > 4 else 0.0, float(r[5]) if r.size() > 5 else 0.0]
					"r":
						u["r"] = [str(r[2]), int(r[3]) if r.size() > 3 else 0]
					"b", "p", "m":
						u[kind] = str(r[2])
					"h":
						# K13: a repair tool: [health a unit of durability mends, durability at normal quality].
						u["h"] = [float(r[2]), float(r[3]) if r.size() > 3 else 0.0]
				item_uses[item] = u
		"eprops":
			for r in Wire.array(msg.get("l")):
				if r is Array and r.size() >= 4:
					eprops[int(r[0])] = {"under": float(r[1]), "wire": float(r[2]), "supply": float(r[3]),
						"x": r[4] if r.size() > 4 and r[4] is Dictionary else {}}
		"chat":
			var c := Wire.array(msg.get("c"))
			var line := [str(msg.get("from", "")), str(msg.get("text", "")), Time.get_ticks_msec(),
				Color(float(c[0]), float(c[1]), float(c[2])) if c.size() >= 3 else Color(0, 0, 0, 0)]
			chat_log.append(line)
			while chat_log.size() > 200:
				chat_log.pop_front()
			chat_received.emit(line[0], line[1])
		"bonus":
			bonuses = []
			for r in Wire.array(msg.get("l")):
				if r is Array and r.size() >= 3:
					bonuses.append([str(r[0]), float(r[1]), Wire.array(r[2])])
			bonuses_changed.emit()
		"perms":
			perm_groups = []
			for r in Wire.array(msg.get("l")):
				if r is Array and r.size() >= 2:
					perm_groups.append([str(r[0]), Wire.array(r[1])])
			perm_me = str(msg.get("me", ""))
			perms_changed.emit()
		"stats":
			stats_graph = Wire.array(msg.get("gr"))
			stats_storage = Wire.array(msg.get("st"))
			stats_flow = Wire.array(msg.get("ef"))
			stats_received.emit(str(msg.get("kind", "item")), int(msg.get("prec", 2)), Wire.array(msg.get("l")))
		"eq":
			var kind := str(msg.get("kind", "char"))
			var g := {"unit": int(msg.get("u", 0)), "w": int(msg.get("w", 0)), "h": int(msg.get("h", 0)), "equipment": [],
				"shield": int(msg.get("sh", 0)), "max_shield": int(msg.get("msh", 0)), "battery": float(msg.get("bat", 0)),
				"max_battery": float(msg.get("mbat", 0)), "power": float(msg.get("gen", 0)), "movement": int(msg.get("mv", 0)) / 1000.0,
				"inventory": int(msg.get("inv", 0)), "movement_on": int(msg.get("mvon", 1)) == 1, "night_vision": int(msg.get("nv", 0)) == 1,
				"roboport_on": int(msg.get("rb", -1))}
			for r in Wire.array(msg.get("l")):
				if r is Array and r.size() >= 11:
					g["equipment"].append({"name": str(r[0]), "x": int(r[1]), "y": int(r[2]), "w": int(r[3]), "h": int(r[4]),
						"quality": str(r[5]), "energy": float(r[6]), "max_energy": float(r[7]), "shield": float(r[8]),
						"max_shield": float(r[9]), "ghost": int(r[10]) == 1})
			grids[kind] = g
			equipment_changed.emit(kind)
		"dead":
			var at = Vector2(int(msg["x"]), int(msg["y"])) / 256.0 if msg.has("x") else null
			died.emit(int(msg.get("left", 0)), at)
		"cinfo":
			character_info = msg.duplicate()
			character_info.erase("t")
			character_info.erase("k")
			character_info_changed.emit()
		"mgui":
			mod_gui_received.emit(msg)
		"pl":
			players.clear()
			me_player = int(msg.get("me", 0))
			me_unit = int(msg.get("u", 0))
			for r in Wire.array(msg.get("l")):
				if r is Array and r.size() >= 11:
					players.append({"index": int(r[0]), "name": str(r[1]), "connected": int(r[2]) == 1,
						"color": Color8(int(r[3]), int(r[4]), int(r[5])), "unit": int(r[6]), "surface": str(r[7]),
						"admin": int(r[8]) == 1, "afk": int(r[9]), "tag": str(r[10]),
						"armor": str(r[11]) if r.size() >= 12 else ""})
			players_changed.emit()
		"plp":
			other_players.clear()
			other_players_si = int(msg.get("si", 0))
			for r in Wire.array(msg.get("l")):
				if r is Array and r.size() >= 3 and int(r[0]) != me_player:
					other_players[int(r[0])] = [Vector2(float(r[1]), float(r[2])) / 256.0,
						(float(r[3]) if r.size() > 3 else 0.0) / 16.0 * TAU]
			others_moved.emit()
		"al":
			alerts.clear()
			alerts_known = true
			for a in Wire.array(msg.get("l")):
				if a is Array and a.size() >= 3:
					var ents: Array = []
					for e in Wire.array(a[2]):
						if e is Array and e.size() >= 5:
							ents.append({"position": Vector2(int(e[0]), int(e[1])) / 256.0, "si": int(e[2]), "name": str(e[3]),
								"unit": int(e[4]), "subject": str(e[5]) if e.size() > 5 else ""})
					alerts.append({"kind": str(a[0]), "count": int(a[1]), "entities": ents})
			alerts_changed.emit()
		"pidx":
			var groups := Wire.array(msg.get("g"))
			if int(msg.get("part", 1)) == 1:
				pedia_groups = groups
			var list = _gather(msg)
			if list != null:
				pedia_index.clear()
				for r in list:
					if r is Array and r.size() >= 5:
						pedia_index.append({"kind": str(r[0]), "name": str(r[1]), "group": str(r[2]), "sub": str(r[3]), "order": str(r[4])})
				if _pedia_fp != "":
					_pedia_dirty = true
					_pedia_dirty_msec = Time.get_ticks_msec()
				pedia_index_changed.emit()
		"pedia":
			var key := "%s/%s" % [str(msg.get("kind", "")), str(msg.get("name", ""))]
			var found := int(msg.get("found", 0)) == 1
			pedia_pages[key] = {"found": found, "d": msg.get("d") if msg.get("d") is Dictionary else {}}
			_pedia_asked.erase(key)
			if _pedia_fp != "" and found and PediaCache.is_cacheable_kind(str(msg.get("kind", ""))):
				_pedia_dirty = true
				_pedia_dirty_msec = Time.get_ticks_msec()
			pedia_page_received.emit(str(msg.get("kind", "")), str(msg.get("name", "")))
		"phist":  # QOL E5: where prototypes come from, for tooltips' mod owners line
			preload("res://scripts/ui/factorio/mod_owners.gd").handle(msg)
		"plock":
			pedia_locked_received.emit(msg)
		"lnets":
			lnets.clear()
			for r in Wire.array(msg.get("l")):
				if r is Array and r.size() >= 12:
					lnets.append({"id": int(r[0]), "si": int(r[1]), "surface": str(r[2]), "logistic": Wire.array(r[3]),
						"construction": Wire.array(r[4]), "cells": int(r[5]), "storages": int(r[6]), "providers": int(r[7]),
						"requesters": int(r[8]), "position": Vector2(int(r[9]), int(r[10])) / 256.0, "name": str(r[11])})
			lnets_changed.emit()
		"lnet":
			var id := int(msg.get("id", 0))
			if int(msg.get("found", 0)) == 1:
				lnet[id] = {
					"id": id,
					"logistic": Wire.array(msg.get("log")),
					"construction": Wire.array(msg.get("con")),
					"items": Wire.array(msg.get("items")),
					"members": Wire.array(msg.get("members")),
					"req": Wire.array(msg.get("req")),
					"transit": Wire.array(msg.get("transit")),
					"ch": Wire.array(msg.get("ch")),
				}
			else:
				lnet.erase(id)
			lnet_received.emit(id)
		"lnet_locs":
			var id := int(msg.get("id", 0))
			var si := int(msg.get("si", 0))
			var locs: Array = []
			for r in Wire.array(msg.get("l")):
				if r is Array and r.size() >= 4:
					locs.append({
						"position": Vector2(int(r[0]), int(r[1])) / 256.0,
						"proto": str(r[2]),
						"count": int(r[3]),
					})
			lnet_locs_received.emit(id, si, locs)
		"rs":
			research = str(msg.get("cur", ""))
			research_progress = int(msg.get("pr", 0)) / 1000.0
			research_queue = Wire.array(msg.get("q"))
			if research != "":
				research_finished = ""
				research_finished_level = 0
			research_changed.emit()
		"rdone":
			var done: Array = []
			for e in Wire.array(msg.get("l")):
				if e is Array and not (e as Array).is_empty() and str(e[0]) != "":
					var level := 0
					if e.size() > 1 and (e[1] is float or e[1] is int):
						level = maxi(0, int(e[1]))
					done.append({"name": str(e[0]), "level": level})
			if done.is_empty():
				return true
			# The research it was is over: the next `rs` (the tick after) says what follows, so the
			# research panel shows it finished meanwhile instead of nearly done.
			for d: Dictionary in done:
				if research == d["name"]:
					research = ""
					research_progress = 0.0
			research_finished = str((done[-1] as Dictionary)["name"])
			research_finished_level = int((done[-1] as Dictionary)["level"])
			var more = msg.get("n", 0)
			var tick = msg.get("tick", msg.get("k", 0))
			research_done.emit(done, maxi(0, int(more)) if (more is float or more is int) else 0,
				int(tick) if (tick is float or tick is int) else 0)
			research_changed.emit()
		_:
			return false
	return true


## A line of the game's own in the console (no player's name): rich text, as chat_window.gd draws it.
func console_line(text: String) -> void:
	var line := ["", text, Time.get_ticks_msec(), Color(0, 0, 0, 0)]
	chat_log.append(line)
	while chat_log.size() > 200:
		chat_log.pop_front()
	chat_received.emit(line[0], line[1])


# --- inventory -------------------------------------------------------------------------------

## `inv`: [[item, count], ...] totals. Shown as one stack each, then empty slots.
func set_inventory_totals(list: Array) -> void:
	if has_slots:
		return  # the slot data is better; `inv` is only kept for old clients
	var slots: Array = []
	for entry in list:
		if entry is Array and entry.size() >= 2 and int(entry[1]) > 0:
			slots.append({"item": str(entry[0]), "count": int(entry[1])})
	while slots.size() < DEFAULT_MAIN_SIZE or slots.size() % 10 != 0:
		slots.append({})
	_set_slots(slots)


## The main inventory by slot. `slots` is [[item, count(, quality)] or empty ([] / {} / 0), ...]
## in slot order; `size` the inventory size (slots beyond the list are empty).
func set_inventory_slots(slots: Array, size: int, later := false) -> void:
	var had_slots := has_slots
	has_slots = true
	var out := _slot_dicts(slots)
	while out.size() < size:
		out.append({})
	_set_slots(out, had_slots, later)


## (slots_coalesce) The craftable counts and inventory_changed at the frame's end, once.
func _inventory_later() -> void:
	if _inventory_flush_queued:
		return
	_inventory_flush_queued = true
	flush_inventory.call_deferred()


## The work slots_coalesce left for the frame's end, now (nothing if none waits): the craftable counts, then
## inventory_changed once. With the stutter probe on, each listener is timed as a part (`sl_<method>`).
func flush_inventory() -> void:
	if not _inventory_flush_queued:
		return
	_inventory_flush_queued = false
	if not Probing.on:
		_update_craftable()
		inventory_changed.emit()
		return
	var t0 := Time.get_ticks_usec()
	_update_craftable()
	Probing.add("sl_craft", t0)
	for c: Dictionary in inventory_changed.get_connections():
		var cb: Callable = c["callable"]
		var t1 := Time.get_ticks_usec()
		cb.call()
		Probing.add("sl_" + str(cb.get_method()), t1)


## [{"item", "count", "quality"?} or {}, ...] from the protocol's slot list.
static func _slot_dicts(slots: Array) -> Array:
	var out: Array = []
	for entry in slots:
		if entry is Array and entry.size() >= 2 and str(entry[0]) != "" and int(entry[1]) > 0:
			var d := {"item": str(entry[0]), "count": int(entry[1])}
			if entry.size() >= 3:
				d["quality"] = str(entry[2])
			if entry.size() >= 4 and int(entry[3]) >= 0:
				d["freshness"] = int(entry[3]) / 1000.0  # spoiling items (Gleba): 1 fresh, 0 about to spoil
			if entry.size() >= 5:
				d["durability"] = int(entry[4]) / 1000.0  # K13: a worn tool (a repair pack): what is left of its top one
			out.append(d)
		else:
			out.append({})
	return out


## Moves the stack in slot `from_slot` (1-based) of `from_role` to `to_slot` of `to_role`, like a
## click in Factorio (merge, swap; `n` > 0 splits). Roles: main, guns, ammo, armor, trash, or the
## open machine's chest, input, output, fuel, burnt, modules, hand, belt_1, belt_2 (give its unit).
func move(from_role: String, from_slot: int, to_role: String, to_slot: int, n := 0, unit := 0) -> void:
	var cmd := {"t": "move", "from": from_role, "fi": from_slot, "to": to_role, "ti": to_slot, "n": n}
	if unit != 0:
		cmd["u"] = unit
	Bridge.send(cmd)


## Factorio's Shift / Ctrl clicks on slot `index` of `role`: `kind` "stack", "half", "all" or
## "allhalf", to the other inventory (the open machine's with its unit, else the character's own).
func xfer(role: String, index: int, kind: String, unit := 0, to_trash := false) -> void:
	var cmd := {"t": "xfer", "from": role, "fi": index, "k": kind}
	if unit != 0:
		cmd["u"] = unit
	if to_trash:
		cmd["trash"] = 1
	Bridge.send(cmd)


## Filters slot `index` (1-based) of the main inventory to an item ("" clears it).
func set_slot_filter(index: int, item: String, unit := 0) -> void:
	var cmd := {"t": "inv_filter", "i": index, "item": item}
	if unit != 0:
		cmd["u"] = unit  # an open cargo wagon's slot
	Bridge.send(cmd)


## I1: Factorio's copy-inventory-filter / paste-inventory-filter on slot `index` of `role` ("main", or
## "cargo" with the open wagon's unit): the mod keeps the copied filter (quality and all) and pastes it.
func copy_slot_filter(role: String, index: int, unit := 0) -> void:
	_filter_clip_cmd("filter_copy", role, index, unit)


func paste_slot_filter(role: String, index: int, unit := 0) -> void:
	_filter_clip_cmd("filter_paste", role, index, unit)


func _filter_clip_cmd(t: String, role: String, index: int, unit: int) -> void:
	var cmd := {"t": t, "inv": role, "i": index}
	if unit != 0:
		cmd["u"] = unit
	Bridge.send(cmd)


func sort_inventory(role := "main", unit := 0) -> void:
	var cmd := {"t": "sort", "inv": role}
	if unit != 0:
		cmd["u"] = unit
	Bridge.send(cmd)


## I2 (Factorio 2.1.8): the items the hovered fixed slot (an assembler's ingredient or product, a lab's
## pack) or hand-crafting recipe stands for, item -> true; the inventory lights their stacks up while
## the mouse stays there (character_window.gd). `hover_owner` is the Control hovered, `hover_key` what
## it is, so the same slot made again (a machine screen is rebuilt whenever its contents change) keeps it.
signal hover_items_changed
var hover_items := {}
var hover_key := ""
var hover_owner: Control = null


func set_hover_items(owner: Control, key: String, items: Array) -> void:
	var d := {}
	for it in items:
		if str(it) != "":
			d[str(it)] = true
	hover_owner = owner
	hover_key = key
	if d != hover_items:
		hover_items = d
		hover_items_changed.emit()


## Ends the hover (only `owner`'s, when given).
func clear_hover_items(owner: Control = null) -> void:
	if owner != null and owner != hover_owner:
		return
	hover_owner = null
	hover_key = ""
	if not hover_items.is_empty():
		hover_items = {}
		hover_items_changed.emit()


## Wires slot `s`'s hover to the highlight of `items` in the inventory. A slot made again in the place
## of the hovered one (same `key`, the old one out of the tree) takes the hover over.
func hover_lights(s: Control, key: String, items: Array) -> void:
	if not Slot.hover_highlight or items.is_empty():
		return
	s.mouse_entered.connect(func() -> void: set_hover_items(s, key, items))
	s.mouse_exited.connect(func() -> void: clear_hover_items(s))
	if key == hover_key and (hover_owner == null or not is_instance_valid(hover_owner) or not hover_owner.is_inside_tree()):
		hover_owner = s


func main_highlight_until(index: int) -> int:
	if index < 1 or index > main_highlights.size():
		return 0
	var until: int = main_highlights[index - 1]
	return until if until > Time.get_ticks_msec() else 0


static func _slot_item_key(s: Dictionary) -> String:
	var q := str(s.get("quality", ""))
	if q == "":
		q = "normal"
	return "%s\t%s" % [str(s.get("item", "")), q]


func _set_slots(slots: Array, track_highlights := false, later := false) -> void:
	if track_highlights:
		var now := Time.get_ticks_msec()
		var before_totals := {}
		var old_active := {}
		for i in main_slots.size():
			var os: Variant = main_slots[i]
			if os is Dictionary and not (os as Dictionary).is_empty():
				var old_d: Dictionary = os
				var key := _slot_item_key(old_d)
				before_totals[key] = int(before_totals.get(key, 0)) + int(old_d.get("count", 0))
				if i < main_highlights.size() and main_highlights[i] > now:
					old_active[key] = maxi(int(old_active.get(key, 0)), main_highlights[i])
		var after_totals := {}
		for s in slots:
			if s is Dictionary and not (s as Dictionary).is_empty():
				var d: Dictionary = s
				var key := _slot_item_key(d)
				after_totals[key] = int(after_totals.get(key, 0)) + int(d.get("count", 0))
		var increased := {}
		for key in after_totals:
			if int(after_totals[key]) > int(before_totals.get(key, 0)):
				increased[key] = true
		var next_highlights: Array[int] = []
		next_highlights.resize(slots.size())
		var expire := now + 1000
		for i in slots.size():
			var s: Variant = slots[i]
			if not (s is Dictionary) or (s as Dictionary).is_empty():
				next_highlights[i] = 0
				continue
			var d: Dictionary = s
			var key := _slot_item_key(d)
			var same_pos := i < main_slots.size() and main_slots[i] is Dictionary and not (main_slots[i] as Dictionary).is_empty() and _slot_item_key(main_slots[i] as Dictionary) == key
			var old_c := int((main_slots[i] as Dictionary).get("count", 0)) if same_pos else 0
			var new_c := int(d.get("count", 0))
			var old_exp := main_highlights[i] if same_pos and i < main_highlights.size() and main_highlights[i] > now else 0
			if increased.has(key):
				next_highlights[i] = expire if (not same_pos or new_c > old_c) else old_exp
			elif same_pos and new_c == old_c:
				next_highlights[i] = old_exp
			else:
				next_highlights[i] = int(old_active.get(key, 0))
		main_highlights = next_highlights
	else:
		main_highlights = []
		main_highlights.resize(slots.size())
		main_highlights.fill(0)
	main_slots = slots
	_shown = []
	counts.clear()
	for s in slots:
		if not s.is_empty():
			counts[s["item"]] = int(counts.get(s["item"], 0)) + int(s["count"])
	if later:
		return  # the caller says inventory_arrived and queues the rest (slots_coalesce)
	_update_craftable()
	inventory_arrived.emit()
	inventory_changed.emit()


## The icons of the first stack of a blueprint, book or planner in the main inventory ([] for
## none): what the quickbar shows over it.
func icons_of(item: String) -> Array:
	for s in main_slots:
		if s is Dictionary and str(s.get("item", "")) == item and s.has("icons"):
			return s["icons"]
	return []


func count_of(item: String) -> int:
	return int(counts.get(item, 0))


## L2: the builds sent that the inventory heard hasn't lost yet (`spent`: item -> how many), and the
## hand they are built from: its main inventory slot (0: none in particular), item and quality.
func set_spent(spent: Dictionary, hand_slot := 0, held := "", quality := "normal") -> void:
	if not shown_fix:
		spent = {}
	var hand_same := hand_slot == _spent_hand and held == _spent_held and quality == _spent_quality
	_spent_hand = hand_slot
	_spent_held = held
	_spent_quality = quality
	if spent == _spent and (spent.is_empty() or hand_same):
		return  # nothing shown changes: with nothing spent the hand alone moves no count
	_spent = spent.duplicate()
	_shown = []
	shown_changed.emit()


## How many of the item the quickbar shows: the inventory's less the builds sent it still holds (L2).
func shown_count_of(item: String) -> int:
	return maxi(0, count_of(item) - int(_spent.get(item, 0)))


## The main inventory as the window shows it: main_slots with the builds sent taken off (L2). The
## same array while nothing is spent; else a copy, the changed stacks copies too.
func shown_main_slots() -> Array:
	return main_slots if _spent.is_empty() else _spend_from_slots()[0]


## The main inventory slot (1-based) the hand's stack is in once the builds sent are counted: the
## hand's own while it lasts, then the stack the cursor refills from (L7); 0 with none left (or no
## hand slot given).
func shown_hand() -> int:
	return _spent_hand if _spent.is_empty() else int(_spend_from_slots()[1])


## The shown stack in a main inventory slot (1-based), or {}.
func shown_stack_at(index: int) -> Dictionary:
	var list := shown_main_slots()
	return list[index - 1] if index >= 1 and index <= list.size() and list[index - 1] is Dictionary else {}


## The stack Factorio's cursor refills from when the held stack runs out (J3, L7): the first of the
## item in the held quality, else the first of it, in `slots`; 1-based, 0 for none.
static func refill_slot(slots: Array, item: String, quality := "normal") -> int:
	var other := 0
	for i in slots.size():
		var s = slots[i]
		if not (s is Dictionary) or str(s.get("item", "")) != item or int(s.get("count", 0)) <= 0:
			continue
		if str(s.get("quality", "normal")) == quality:
			return i + 1
		if other == 0:
			other = i + 1
	return other


## The quality the bridge builds when `wanted` is asked for (building.lua pick_quality): that one
## while the slots hold the item in it, else normal, else the first by name.
static func built_quality(slots: Array, item: String, wanted: String) -> String:
	var have := {}
	for s in slots:
		if s is Dictionary and str(s.get("item", "")) == item and int(s.get("count", 0)) > 0:
			have[str(s.get("quality", "normal"))] = true
	if have.has(wanted) or have.is_empty():
		return wanted
	if have.has("normal"):
		return "normal"
	var names := have.keys()
	names.sort()
	return str(names[0])


## [main_slots with `_spent` taken off, the hand's slot after it, ...]: each build comes off the
## stack the bridge takes it from (building.lua): the hand's while it holds the item in the quality
## built, else the first stack of that quality; an emptied hand moves on to the stack the cursor
## refills from, as Factorio's does.
func _spend_from_slots() -> Array:
	if not _shown.is_empty() and int(_shown[2]) == _spent_hand and str(_shown[3]) == _spent_held and str(_shown[4]) == _spent_quality:
		return _shown
	var out := main_slots.duplicate()
	var hand := _spent_hand
	if hand > out.size() or (hand > 0 and str((out[hand - 1] as Dictionary).get("item", "")) != _spent_held):
		# The inventory heard has that stack gone already: the hand is on the next one (_check_hand).
		hand = refill_slot(out, _spent_held, _spent_quality) if _spent_hand > 0 else 0
	for item in _spent:
		var name := str(item)
		var mine := name == _spent_held and _spent_hand > 0
		var left := int(_spent[item])
		while left > 0:
			var q := built_quality(out, name, _spent_quality if mine else "normal")
			var at := refill_slot(out, name, q)
			if mine and hand > 0 and str((out[hand - 1] as Dictionary).get("quality", "normal")) == q:
				at = hand
			if at == 0:
				break
			var st: Dictionary = (out[at - 1] as Dictionary).duplicate()
			var k := mini(left, int(st.get("count", 0)))
			if k <= 0:
				break
			st["count"] = int(st["count"]) - k
			left -= k
			out[at - 1] = st if int(st["count"]) > 0 else {}
			if mine and at == hand and int(st["count"]) <= 0:
				hand = refill_slot(out, name, _spent_quality)
	_shown = [out, hand, _spent_hand, _spent_held, _spent_quality]
	return _shown


## A module (`iuse` "m"): clicked on a building or ghost, it goes in or is asked for (F6).
func is_module(item: String) -> bool:
	return item != "" and (item_uses.get(item, {}) as Dictionary).has("m")


## K13: whether the item is a repair tool (`iuse` "h"): held, the left button on a damaged building repairs it.
func is_repair_tool(item: String) -> bool:
	return item != "" and (item_uses.get(item, {}) as Dictionary).has("h")


## Asks for a module in an entity's module slots (`modreq`): within reach the mod puts it in,
## otherwise (remote view, a ghost, out of reach) it is requested for the robots or a platform's
## hub to bring. `slot` (1-based) from the machine screen; `clear` takes requests back.
func request_module(target: Dictionary, item: String, quality := "normal", slot := 0, clear := false) -> void:
	var cmd := target.duplicate()
	cmd["t"] = "modreq"
	if clear:
		cmd["clr"] = 1
	else:
		cmd["item"] = item
		if quality != "normal" and quality != "":
			cmd["q"] = quality
	if slot > 0:
		cmd["s"] = slot
	Bridge.send(cmd)


## An inventory of the character's by role ("main", "guns", "ammo", "armor", "trash"): its slots
## like main_slots. Without `slots` from the mod, guns and ammo come from the `guns` message.
func slots_of(role: String) -> Array:
	if role == "main":
		return main_slots
	if other_slots.has(role):
		return other_slots[role]
	if role == "vammo":
		return gun_slots("ammo") if guns_vehicle != 0 else []
	if role == "guns" or role == "ammo":
		return gun_slots(role)
	return []


## The stack in a slot (1-based) of one of the character's inventories, or {}.
func stack_at(role: String, index: int) -> Dictionary:
	var list := slots_of(role)
	return list[index - 1] if index >= 1 and index <= list.size() and list[index - 1] is Dictionary else {}


## Slots of the character's inventories are known one by one (else only the item totals).
func knows_slots(role: String) -> bool:
	return has_slots if role == "main" else other_slots.has(role)


# --- guns ------------------------------------------------------------------------------------

## The `guns` message.
func set_guns(sel: int, list: Array, vehicle := 0) -> void:
	selected_gun = maxi(1, sel)
	guns = list
	guns_vehicle = vehicle
	guns_changed.emit()


## The `guns` message's list as slots ("guns" or "ammo", like main_slots): the vehicle's while
## driving (N3), else the character's when the mod sends no `slots` for them.
func gun_slots(role: String) -> Array:
	var out: Array = []
	for g in guns:
		var item := str(g[0] if role == "guns" else g[1]) if g is Array and g.size() >= 3 else ""
		var n := 1 if role == "guns" else int(g[2]) if g is Array and g.size() >= 3 else 0
		out.append({"item": item, "count": n} if item != "" and n > 0 else {})
	return out


## Uses gun slot `index` (1-based), like Factorio's Tab or clicking the gun.
func select_gun(index: int) -> void:
	if index != selected_gun:
		Bridge.send({"t": "gun", "i": index})


# --- recipes ---------------------------------------------------------------------------------

## `recipes`: names only. Details already known (set_recipe_details) are kept.
func set_recipe_list(names: Array) -> void:
	var out: Array = []
	for n in names:
		var name := str(n)
		out.append(_details[name] if _details.has(name) else _recipe({"name": name}))
	recipes = out
	_raw_cache.clear()
	_raw_by_product.clear()
	_update_groups(_group_order)
	if not groups.is_empty():  # without details, keep the mod's order
		recipes.sort_custom(_recipe_before)
	_update_craftable()
	recipes_changed.emit()


## Recipes with details. Each entry is a dictionary with "name" and any of
## "group", "subgroup", "order", "energy", "ingredients", "products", "craftable" (see `recipes`);
## `group_order` lists the groups in Factorio's tab order (else they follow the recipes).
## Recipes are shown sorted by group, subgroup and order, like Factorio's crafting grid.
func set_recipe_details(list: Array, group_order: Array = []) -> void:
	var out: Array = []
	for entry in list:
		var r := _recipe(entry if entry is Dictionary else {"name": str(entry)})
		_details[r["name"]] = r
		out.append(r)
	recipes = out
	_raw_cache.clear()
	_raw_by_product.clear()
	_group_order = group_order.duplicate()
	_update_groups(_group_order)
	if not groups.is_empty():  # without details, keep the mod's order
		recipes.sort_custom(_recipe_before)
	_update_craftable()
	recipes_changed.emit()


static func _recipe_before(a: Dictionary, b: Dictionary) -> bool:
	for key in ["group_index", "subgroup", "order", "name"]:
		if a[key] != b[key]:
			return a[key] < b[key]
	return false


func recipe(name: String) -> Dictionary:
	for r in recipes:
		if r["name"] == name:
			return r
	return {}


## Factorio's "Total raw" of a recipe: the time and the items that can't be crafted by hand behind
## one craft of it, every hand recipe on the way broken down (the setting's words in core.cfg).
## {"time", "items": {name: amount}, "expanded": whether any ingredient was broken down,
## "too_complex": a loop of recipes}. Kept until the recipes change: crafting_panel.gd asks for
## every slot's tooltip on each inventory change.
func total_raw(name: String, given: Dictionary = {}) -> Dictionary:
	if _raw_cache.has(name):
		return _raw_cache[name]
	var out := {"time": 0.0, "items": {}, "expanded": false, "too_complex": false}
	_makers()
	# A recipe the character can't craft (an assembler's, J14) from its details given.
	var r := recipe(name)
	if r.is_empty() or (r["ingredients"] as Array).is_empty():
		r = given
	# Only once its ingredients are known: a tooltip opened before the recipe's Factoriopedia page came
	# (recipe_info's {"name"} alone) kept an empty answer, and no Total raw, until the recipes changed.
	if not r.is_empty() and not (r.get("ingredients", []) as Array).is_empty():
		_add_raw(r, 1.0, out, [name])
		_raw_cache[name] = out
	return out


## The hand recipe that makes each item (one product), an item's own recipe first.
func _makers() -> Dictionary:
	if _raw_by_product.is_empty():
		for r in recipes:
			if not bool(r.get("hand", true)):
				continue
			var products: Array = r["products"]
			if products.size() == 1 and products[0] is Array and float(products[0][1]) > 0.0 and not r["ingredients"].is_empty():
				var made := str(products[0][0])
				# An item's own recipe wins over another that makes it.
				if not _raw_by_product.has(made) or r["name"] == made:
					_raw_by_product[made] = r
	return _raw_by_product


## J16: the ingredients of one craft the character can't get: neither held nor hand-craftable from
## what it holds (through intermediates, as Factorio's recipe tooltip judges; an intermediate made
## from plates in the inventory isn't short). Taken in order from one pool, so ingredients made of
## the same plates share them. {item: how many are left for it}.
func short_ingredients(r: Dictionary) -> Dictionary:
	var pool := counts.duplicate()
	var out := {}
	for ing in r.get("ingredients", []):
		if not (ing is Array and ing.size() >= 2):
			continue
		var item := str(ing[0])
		var left := int(pool.get(item, 0))
		if not _supply(item, float(ing[1]), pool, [str(r.get("name", ""))]):
			out[item] = left
	return out


## Takes `amount` of an item from `pool`, hand-crafting what is missing from the rest of it; false
## (the pool untouched) when it can't.
func _supply(item: String, amount: float, pool: Dictionary, path: Array) -> bool:
	var have := float(pool.get(item, 0))
	if have >= amount:
		pool[item] = have - amount
		return true
	var maker: Dictionary = _makers().get(item, {})
	if maker.is_empty() or path.has(maker["name"]) or path.size() >= RAW_DEPTH:
		return false
	var made := float(maker["products"][0][1])
	var crafts := ceilf((amount - have) / made)
	var trial := pool.duplicate()
	trial[item] = 0.0
	for ing in maker["ingredients"]:
		if ing is Array and ing.size() >= 2 and not _supply(str(ing[0]), float(ing[1]) * crafts, trial, path + [maker["name"]]):
			return false
	trial[item] = crafts * made - (amount - have)  # what the crafts make over the need
	pool.merge(trial, true)
	return true


## A recipe's details for its tooltip: the hand recipe's, else (an assembler's recipe, J14) from its
## Factoriopedia page, asked for the first time (the tooltip has them once it arrives); {"name"}
## alone while neither is known.
func recipe_info(name: String) -> Dictionary:
	var r := recipe(name)
	if not r.is_empty() and not (r["ingredients"] as Array).is_empty():
		return r
	var d := pedia_data("recipe", name)
	if d.is_empty():
		return r if not r.is_empty() else {"name": name}
	return {"name": name, "energy": float(d.get("time", -1.0)), "ingredients": _pairs(Wire.array(d.get("ing"))),
		"products": _pairs(Wire.array(d.get("prod")))}


func _add_raw(r: Dictionary, crafts: float, out: Dictionary, path: Array) -> void:
	out["time"] = float(out["time"]) + maxf(0.0, float(r.get("energy", 0.0))) * crafts
	for ing in r.get("ingredients", []):
		if not (ing is Array and ing.size() >= 2):
			continue
		var item := str(ing[0])
		var amount := float(ing[1]) * crafts
		var maker: Dictionary = _raw_by_product.get(item, {})
		if maker.is_empty():
			out["items"][item] = float(out["items"].get(item, 0.0)) + amount
		elif path.has(maker["name"]) or path.size() >= RAW_DEPTH:
			out["too_complex"] = true
		else:
			out["expanded"] = true
			_add_raw(maker, amount / float(maker["products"][0][1]), out, path + [maker["name"]])


func _recipe(d: Dictionary) -> Dictionary:
	var cats: Array = Wire.array(d.get("categories"))
	var is_hand := true
	if d.has("hand"):
		is_hand = bool(d["hand"])
	elif not hand_categories.is_empty():
		is_hand = false
		for cat in cats:
			if hand_categories.has(str(cat)):
				is_hand = true
				break
	return {
		"name": str(d.get("name", "")),
		"group": str(d.get("group", "")),
		"subgroup": str(d.get("subgroup", "")),
		"order": str(d.get("order", "")),
		"group_index": 0,
		"energy": float(d.get("energy", -1)),
		"categories": cats,
		"hand": is_hand,
		"ingredients": Wire.array(d.get("ingredients")),
		"products": Wire.array(d.get("products")),
		"server_craftable": int(d.get("craftable", -1)),
		"craftable": int(d.get("craftable", -1)),
	}


## The groups that have recipes, in `order` first.
func _update_groups(order: Array) -> void:
	var used := {}
	for r in recipes:
		used[r["group"]] = true
	groups = []
	for g in order:
		if used.has(str(g)):
			groups.append(str(g))
	for r in recipes:
		if r["group"] != "" and not groups.has(r["group"]):
			groups.append(r["group"])
	for r in recipes:
		r["group_index"] = maxi(0, groups.find(r["group"]))


## How many of each recipe the inventory has ingredients for (when the mod didn't say), counting
## direct ingredients only.
func _update_craftable() -> void:
	for r in recipes:
		if not bool(r.get("hand", true)):
			r["craftable"] = 0
			continue
		if r["server_craftable"] >= 0 or r["ingredients"].is_empty():
			r["craftable"] = r["server_craftable"]
			continue
		var n := NO_LIMIT
		for ing in r["ingredients"]:
			if ing is Array and ing.size() >= 2 and int(ing[1]) > 0:
				n = mini(n, count_of(str(ing[0])) / int(ing[1]))
		r["craftable"] = n if n != NO_LIMIT else -1


## `rdet` records -> set_recipe_details, with the `craftable` counts. Subgroups sort by their
## own order string first, as in Factorio's crafting grid; groups by theirs.
func _apply_recipe_details() -> void:
	var list: Array = []
	var group_orders := {}
	for r in _rdet:
		if not (r is Array and r.size() >= 10):
			continue
		group_orders[str(r[3])] = str(r[4])
		list.append({
			"name": str(r[0]), "energy": float(r[1]), "categories": Wire.array(r[2]), "group": str(r[3]),
			"subgroup": "%s %s" % [str(r[6]), str(r[5])], "order": str(r[7]),
			"ingredients": _pairs(Wire.array(r[8])), "products": _pairs(Wire.array(r[9])),
			"craftable": int(_craftable.get(str(r[0]), 0)),
		})
	var order: Array = group_orders.keys()
	order.sort_custom(func(a, b) -> bool: return group_orders[a] < group_orders[b])
	set_recipe_details(list, order)


## Machine prototype names that can craft recipe `r` (deduplicated in category order), from
## `rdet.cm`, falling back to already-cached Factoriopedia recipe data if `cm` is empty.
func made_in(r: Dictionary) -> Array[String]:
	var out: Array[String] = []
	var seen := {}
	for cat in Wire.array(r.get("categories")):
		for m in Wire.array(category_machines.get(str(cat), [])):
			var ms := str(m)
			if ms != "" and not seen.has(ms):
				seen[ms] = true
				out.append(ms)
	if not category_machines.is_empty():
		return out
	var rname := str(r.get("name", ""))
	var pkey := "recipe/%s" % rname
	if rname != "" and pedia_pages.has(pkey):
		var pd := pedia_data("recipe", rname)
		for m in Wire.array(pd.get("made_in")):
			var ms := str(m)
			if ms != "" and not seen.has(ms):
				seen[ms] = true
				out.append(ms)
	return out


## [[type, name, amount], ...] -> [[name, amount], ...] (whole amounts shown rounded).
static func _pairs(list: Array) -> Array:
	var out: Array = []
	for x in list:
		if x is Array and x.size() >= 3:
			out.append([str(x[1]), float(x[2])])
	return out


func cancel_craft(index: int, n := 1) -> void:
	Bridge.send({"t": "cancel_craft", "i": index, "n": n})


## Hand-craft n of a recipe. Shown in the queue at once when the ingredients are there (owner's
## P48); the game's next `cq` takes over.
func craft(name: String, n: int) -> void:
	var r := recipe(name)
	if not r.is_empty() and not bool(r.get("hand", true)):
		return
	Bridge.send({"t": "craft", "recipe": name, "n": n})
	_predict_craft(name, n)


## How many of `n` crafts the inventory has the direct ingredients for, counting what crafts already
## shown but not yet seen by the game will take. A craft needing intermediates waits for the game:
## only the game knows what it queues in front of it.
func _craftable_now(r: Dictionary, n: int) -> int:
	var taken := {}
	for p in _pending_crafts:
		for ing in recipe(str(p["recipe"]))["ingredients"]:
			taken[str(ing[0])] = float(taken.get(str(ing[0]), 0.0)) + float(ing[1]) * int(p["count"])
	var can := n
	for ing in r["ingredients"]:
		if ing is Array and ing.size() >= 2 and float(ing[1]) > 0.0:
			can = mini(can, floori((count_of(str(ing[0])) - float(taken.get(str(ing[0]), 0.0))) / float(ing[1])))
	return can


func _predict_craft(name: String, n: int) -> void:
	var r := recipe(name)
	if r.is_empty() or not bool(r.get("hand", true)) or r["ingredients"].is_empty():
		return
	var can := _craftable_now(r, n)
	if can <= 0:
		return
	_pending_crafts.append({"recipe": name, "count": can, "tick": Bridge.server_tick,
		"at": Time.get_ticks_msec(), "base": _server_craft_count(name)})
	_show_craft_queue()


func _server_craft_count(name: String) -> int:
	var n := 0
	for e in _server_queue:
		if e is Dictionary and str(e.get("recipe", "")) == name:
			n += int(e.get("count", 0))
	return n


## Forgets predicted crafts the game has answered: the queue shows more of that recipe, a `cq` came
## late enough to include the command, or too long went by (it refused them: `cq` doesn't come while
## its queue stays empty). craft_queue.gd asks every frame while one waits.
func expire_predicted_crafts() -> void:
	if _pending_crafts.is_empty():
		return
	var now := Time.get_ticks_msec()
	var kept: Array = []
	for p in _pending_crafts:
		if now - int(p["at"]) < PREDICTED_CRAFT_MS and _last_cq_tick <= int(p["tick"]) + PREDICTED_CRAFT_TICKS \
				and _server_craft_count(str(p["recipe"])) <= int(p["base"]):
			kept.append(p)
	if kept.size() != _pending_crafts.size():
		_pending_crafts = kept
		_show_craft_queue()


func _show_craft_queue() -> void:
	var entries := _server_queue.duplicate()
	for p in _pending_crafts:
		var last: Dictionary = entries[-1] if not entries.is_empty() and entries[-1] is Dictionary else {}
		if str(last.get("recipe", "")) == str(p["recipe"]):
			# Factorio adds to the last entry when it is the same recipe.
			last = last.duplicate()
			last["count"] = int(last.get("count", 0)) + int(p["count"])
			entries[-1] = last
		else:
			entries.append({"recipe": str(p["recipe"]), "count": int(p["count"]), "progress": 0.0, "predicted": true})
	craft_queue = entries
	craft_queue_size = 0
	for e in entries:
		if e is Dictionary:
			craft_queue_size += int(e.get("count", 1))
	queue_changed.emit()


# --- quickbar --------------------------------------------------------------------------------

func pin(index: int, item: String) -> void:
	if index < 0 or index >= QUICKBAR_SLOTS:
		return
	if server_quickbar:  # the mod keeps it: ask, and redraw when its `qb` comes back
		for i in _server_quickbar.size():
			if str(_server_quickbar[i]) == item:
				Bridge.send({"t": "qb_set", "i": i + 1, "item": ""})
		Bridge.send({"t": "qb_set", "i": (quickbar_page - 1) * QUICKBAR_SLOTS + index + 1, "item": item})
		return
	for i in QUICKBAR_SLOTS:  # an item lives in one slot, as in Factorio
		if quickbar[i] == item:
			quickbar[i] = ""
	quickbar[index] = item
	quickbar_recs.erase(index + 1)
	_save_quickbar()
	quickbar_changed.emit()


## Factorio shows two quickbar rows: the page in use on top and, below it, another page: the next one
## (1-10 wrap) until X swaps the rows or the page chooser sets it (quickbar_upper, kept by the client).
func quickbar_upper_page() -> int:
	return quickbar_upper if quickbar_upper > 0 else quickbar_page % 10 + 1


## The item names on quickbar page p (1-10), "" for empty slots. Only the mod keeps pages: while the
## client keeps the quickbar every other page is empty.
func quickbar_page_items(p: int) -> Array:
	var out: Array = []
	var first := (p - 1) * QUICKBAR_SLOTS
	for i in QUICKBAR_SLOTS:
		var v = _server_quickbar[first + i] if first + i < _server_quickbar.size() else ""
		out.append(v if v is String else "")
	return out


## Pins an item to slot index (0-9) of quickbar page p, or clears it with "" (the mod's pages only).
func pin_on_page(p: int, index: int, item: String) -> void:
	if not server_quickbar or index < 0 or index >= QUICKBAR_SLOTS:
		return
	if item != "":
		for i in _server_quickbar.size():
			if str(_server_quickbar[i]) == item:
				Bridge.send({"t": "qb_set", "i": i + 1, "item": ""})
	Bridge.send({"t": "qb_set", "i": (p - 1) * QUICKBAR_SLOTS + index + 1, "item": item})


func unpin(index: int) -> void:
	if index < 0 or index >= QUICKBAR_SLOTS:
		return
	if server_quickbar:
		Bridge.send({"t": "qb_set", "i": (quickbar_page - 1) * QUICKBAR_SLOTS + index + 1, "item": ""})
		return
	quickbar[index] = ""
	quickbar_recs.erase(index + 1)
	_save_quickbar()
	quickbar_changed.emit()


## I3: the library record pinned to slot index (0-9) of quickbar page p, {} for none (the client's own
## quickbar has one page).
func quickbar_record(p: int, index: int) -> Dictionary:
	if not quickbar_records or index < 0 or index >= QUICKBAR_SLOTS or (not server_quickbar and p != quickbar_page):
		return {}
	var slot := (p - 1) * QUICKBAR_SLOTS + index + 1 if server_quickbar else index + 1
	return quickbar_recs.get(slot, {})


## The top row's (the page in use).
func quickbar_record_at(index: int) -> Dictionary:
	return quickbar_record(quickbar_page, index)


## Pins a library record (see quickbar_recs) to slot index (0-9) of page p. A record lives in one
## slot, as an item does: its other slot is cleared.
func pin_record(p: int, index: int, rec: Dictionary) -> void:
	if index < 0 or index >= QUICKBAR_SLOTS or rec.is_empty():
		return
	if server_quickbar:  # the mod keeps it: ask, and redraw when its `qb` comes back
		for slot: int in quickbar_recs:
			if same_record(quickbar_recs[slot], rec):
				Bridge.send({"t": "qb_set", "i": slot, "item": ""})
		Bridge.send({"t": "qb_set", "i": (p - 1) * QUICKBAR_SLOTS + index + 1, "item": "", "rec": rec})
		return
	if p != quickbar_page:
		return
	for slot: int in quickbar_recs.keys():
		if same_record(quickbar_recs[slot], rec):
			quickbar_recs.erase(slot)
	quickbar[index] = ""
	quickbar_recs[index + 1] = rec.duplicate(true)
	_save_quickbar()
	quickbar_changed.emit()


## Whether two record pins name the same record (where it is: its library and place).
static func same_record(a: Dictionary, b: Dictionary) -> bool:
	if str(a.get("src", "")) != str(b.get("src", "")) or a.is_empty():
		return false
	if str(a.get("src", "")) == "mine":
		return Wire.array(a.get("path")).map(func(v: Variant) -> int: return int(v)) == Wire.array(b.get("path")).map(func(v: Variant) -> int: return int(v))
	return int(a.get("ix", 0)) == int(b.get("ix", 0))


## `qb`'s `rec` list as quickbar_recs.
static func _recs_of(list: Variant) -> Dictionary:
	var out := {}
	for r in Wire.array(list):
		if not (r is Dictionary) or int((r as Dictionary).get("i", 0)) < 1:
			continue
		var d := {"src": str(r.get("src", "")), "item": str(r.get("item", "")), "label": str(r.get("label", "")),
			"ic": Wire.array(r.get("ic"))}
		if d["src"] == "mine":
			d["path"] = Wire.array(r.get("path")).map(func(v: Variant) -> int: return int(v))
		else:
			d["ix"] = int(r.get("ix", 0))
		out[int(r["i"])] = d
	return out


## Shows quickbar page p (1-10; Shift+1-0, page chooser) in the top row, the page in use. Only the mod keeps
## pages; the client's own quickbar has one.
func select_quickbar_page(p: int) -> void:
	p = clampi(p, 1, 10)
	if not server_quickbar or p == quickbar_page:
		return
	quickbar_page = p
	var first := (quickbar_page - 1) * QUICKBAR_SLOTS
	set_quickbar(_server_quickbar.slice(first, first + QUICKBAR_SLOTS))
	Bridge.send({"t": "qb_page", "p": quickbar_page})


## Swaps the two shown quickbar rows' pages (Factorio's X, Rotate active quickbars).
func swap_quickbars() -> void:
	if not server_quickbar:
		return
	var upper := quickbar_upper_page()
	var lower := quickbar_page
	quickbar_upper = lower
	if upper != lower:
		select_quickbar_page(upper)
	else:
		quickbar_changed.emit()


func set_quickbar(slots: Array) -> void:
	server_quickbar = true
	for i in QUICKBAR_SLOTS:
		quickbar[i] = str(slots[i]) if i < slots.size() and slots[i] is String else ""
	quickbar_changed.emit()


func _load_quickbar() -> void:
	var cfg := ConfigFile.new()
	if cfg.load(save_path) != OK:
		return
	var saved = cfg.get_value("quickbar", "slots", [])
	if saved is Array:
		for i in mini(saved.size(), QUICKBAR_SLOTS):
			quickbar[i] = str(saved[i])
	var recs = cfg.get_value("quickbar", "records", {})
	if recs is Dictionary:
		for slot in recs:
			if int(slot) >= 1 and int(slot) <= QUICKBAR_SLOTS and recs[slot] is Dictionary:
				quickbar_recs[int(slot)] = recs[slot]


func _save_quickbar() -> void:
	if server_quickbar:
		return
	var cfg := ConfigFile.new()
	cfg.set_value("quickbar", "slots", quickbar)
	if not quickbar_recs.is_empty():
		cfg.set_value("quickbar", "records", quickbar_recs)
	cfg.save(save_path)


# --- equipment grids -------------------------------------------------------------------------

## The grid of `kind` ("char" or "veh"), as `grids` has it.
func grid(kind: String) -> Dictionary:
	return grids.get(kind, {})


## The equipment covering a cell of a grid, or {}.
func equipment_at(kind: String, cell: Vector2i) -> Dictionary:
	for e in grid(kind).get("equipment", []):
		if cell.x >= e["x"] and cell.x < e["x"] + e["w"] and cell.y >= e["y"] and cell.y < e["y"] + e["h"]:
			return e
	return {}


func _grid_command(t: String, kind: String, fields: Dictionary) -> void:
	var cmd := {"t": t, "kind": kind}
	if kind == "veh":
		cmd["u"] = int(grid("veh").get("unit", 0))
	cmd.merge(fields)
	Bridge.send(cmd)


## One of the equipment in main inventory slot `slot` (1-based) into a grid with its top left at
## `cell`, or (cell (-1, -1)) wherever it first fits, like Shift+click.
func put_equipment(kind: String, slot: int, cell := Vector2i(-1, -1)) -> void:
	var f := {"fi": slot}
	if cell.x >= 0 and cell.y >= 0:
		f["x"] = cell.x
		f["y"] = cell.y
	_grid_command("eq_put", kind, f)


## The equipment covering `cell` back into the inventory (main slot `slot` when it is empty).
func take_equipment(kind: String, cell: Vector2i, slot := 0) -> void:
	var f := {"x": cell.x, "y": cell.y}
	if slot > 0:
		f["ti"] = slot
	_grid_command("eq_take", kind, f)


## The equipment covering `cell` moves so its top left is at `to`.
func move_equipment(kind: String, cell: Vector2i, to: Vector2i) -> void:
	_grid_command("eq_move", kind, {"x": cell.x, "y": cell.y, "tx": to.x, "ty": to.y})


## Factorio's Alt+F ("roboport") and Alt+E ("movement") switches, on the character.
func toggle_equipment(what: String, on: bool) -> void:
	Bridge.send({"t": "eq_toggle", "what": what, "on": 1 if on else 0})


## The death screen's Respawn button.
func respawn() -> void:
	Bridge.send({"t": "respawn"})


## The other players to draw on the map of surface `si`: [[position (tiles), heading, colour,
## name], ...], in the colour and with the name the players list (`pl`) gives them.
func others_on(si: int) -> Array:
	var out: Array = []
	if not map_players or si == 0 or si != other_players_si:
		return out
	for index in other_players:
		if int(index) == me_player:
			continue
		var at: Array = other_players[index]
		var color := Color(0.869, 0.5, 0.130)
		var name := ""
		for p in players:
			if int(p["index"]) == int(index):
				color = p["color"]
				name = str(p["name"])
		out.append([at[0], at[1], color, name])
	return out


## A player by their character's unit, or {}.
func player_of_unit(unit: int) -> Dictionary:
	if unit == 0:
		return {}
	for p in players:
		if int(p["unit"]) == unit:
			return p
	return {}


# --- crafting queue --------------------------------------------------------------------------

## The queue's entries, [{"recipe", "count", "progress", "index"?, "pre"?}] (index: for cancel_craft; pre: an
## intermediate the game queued for another entry).
func set_craft_queue(entries: Array) -> void:
	_server_queue = entries
	_last_cq_tick = Bridge.server_tick
	expire_predicted_crafts()
	_show_craft_queue()


# --- Factorio's world controls (ui_actions.lua) -------------------------------------------------

## Alt-mode on or off. The machines' icons come with the entity records (`extra.ai`, issue #9)
## whether it is on or not, so they show at once (0.1.1's client sent `alt`); the chests' contents,
## which no record carries, the bridge reads only while it is on (`altc`, J6).
func set_alt_mode(on: bool) -> void:
	Bridge.set_alt_contents(on)


## A line in the game's chat.
func say(text: String) -> void:
	if text.strip_edges() != "":
		Bridge.send({"t": "chat", "text": text})


func request_bonuses() -> void:
	Bridge.send({"t": "bonuses"})


func request_perms() -> void:
	Bridge.send({"t": "perms"})


## Statistics: kind "item", "fluid", "kill", "build", "pollution", or "electric" with a pole's
## identity in `target` ({u, p, x, y}); prec 1-8 is Factorio's time scale (5 s, 1 min, 10 min, 1 h,
## 10 h, 50 h, 250 h, 1000 h); `si` a surface index (0: all, -1: the character's); `graph` the names
## to draw lines for ([] the busiest, null none). The answer arrives as stats_received, with
## stats_graph set.
func request_stats(kind: String, prec: int, target := {}, si := -1, graph = null) -> void:
	var cmd := {"t": "stats", "kind": kind, "prec": prec}
	cmd.merge(target)
	if si >= 0:
		cmd["si"] = si
	if graph is Array:
		cmd["g"] = graph
	Bridge.send(cmd)


# --- Factoriopedia and the logistic networks window ------------------------------------------------

## Asks for Factoriopedia's index (once, unless `again`); pedia_index_changed says it arrived.
func request_pedia_index(again := false) -> void:
	var now := Time.get_ticks_msec()
	if (not pedia_index.is_empty() and not again) or now - _pedia_index_asked < 3000:
		return
	_pedia_index_asked = now
	Bridge.send({"t": "pedia_index"})


## A Factoriopedia page ({"found", "d"}), or {} until it arrives (it is asked for then, once every
## few seconds at most); pedia_page_received says when.
func pedia_page(kind: String, name: String) -> Dictionary:
	var key := "%s/%s" % [kind, name]
	if pedia_pages.has(key):
		return pedia_pages[key]
	var now := Time.get_ticks_msec()
	if now - int(_pedia_asked.get(key, -100000)) > 3000:
		_pedia_asked[key] = now
		Bridge.send({"t": "pedia", "kind": kind, "name": name})
	return {}


## How many pages were asked for in the last `within` ms and not answered yet (recipe_ahead.gd keeps
## its asks under the bridge's request queue with it).
func pedia_waiting(within: int) -> int:
	var now := Time.get_ticks_msec()
	var n := 0
	for k in _pedia_asked:
		if now - int(_pedia_asked[k]) < within:
			n += 1
	return n


## Forgets a page so the next pedia_page() asks for it again at once (a technology's page changes
## with research: the mod builds it fresh each time, pedia.lua FORCE_PAGES).
func forget_pedia_page(kind: String, name: String) -> void:
	var key := "%s/%s" % [kind, name]
	pedia_pages.erase(key)
	_pedia_asked.erase(key)


## Associates Factoriopedia with mod-graphics fingerprint `fp`, loading cached static pages or
## clearing force-dependent pages (`recipe`, `technology`) on reconnect within the same modpack.
func set_pedia_fingerprint(fp: String) -> void:
	if _pedia_dirty and _pedia_fp != "" and _pedia_fp != fp:
		flush_pedia_cache(true)
	if fp == _pedia_fp:
		for k in pedia_pages.keys():
			if not PediaCache.is_cacheable_kind(str(k).get_slice("/", 0)):
				pedia_pages.erase(k)
		for k in _pedia_asked.keys():
			if not PediaCache.is_cacheable_kind(str(k).get_slice("/", 0)):
				_pedia_asked.erase(k)
		return
	_pedia_fp = fp
	_pedia_dirty = false
	pedia_groups = []
	pedia_index.clear()
	pedia_pages.clear()
	_pedia_asked.clear()
	_pedia_index_asked = -100000
	if fp != "":
		var cached := PediaCache.load_for(fp)
		if not cached.is_empty():
			var c_groups: Variant = cached.get("groups")
			var c_index: Variant = cached.get("index")
			var c_pages: Variant = cached.get("pages")
			pedia_groups = c_groups if c_groups is Array else []
			pedia_index = c_index if c_index is Array else []
			pedia_pages = c_pages if c_pages is Dictionary else {}
			if not pedia_index.is_empty():
				pedia_index_changed.emit()


## Writes dirty Factoriopedia index and static pages to disk once settled or when forced on exit.
func flush_pedia_cache(force := false) -> void:
	if not _pedia_dirty or _pedia_fp == "":
		return
	if not force and Time.get_ticks_msec() - _pedia_dirty_msec < PediaCache.SAVE_DELAY_MSEC:
		return
	_pedia_dirty = false
	PediaCache.save_for(_pedia_fp, pedia_groups, pedia_index, pedia_pages)


## An item's or entity's page data ("d"), the entity's own part for an item that builds one; {}
## while it isn't known.
func pedia_data(kind: String, name: String) -> Dictionary:
	var page := pedia_page(kind, name)
	return page.get("d", {}) if page.get("found", false) else {}


## Pings the map at a position (tiles), as a gps link does in Factorio.
func ping(at: Vector2) -> void:
	pings.append([at, Time.get_ticks_msec()])
	while pings.size() > 8:
		pings.pop_front()
	pinged.emit()


## The pings still showing: [[position, 0..1 of their time gone], ...].
func live_pings() -> Array:
	var now := Time.get_ticks_msec()
	var out: Array = []
	for p in pings:
		var t := (now - int(p[1])) / 1000.0 / PING_SECONDS
		if t < 1.0:
			out.append([p[0], t])
	return out


func request_lnets() -> void:
	Bridge.send({"t": "lnets"})


func request_lnet(id: int) -> void:
	Bridge.send({"t": "lnet", "id": id})


func set_lnet_name(id: int, new_name: String) -> void:
	Bridge.send({"t": "set_lnet_name", "id": id, "name": new_name})


func find_in_lnet(id: int, query: Dictionary) -> void:
	var cmd := {"t": "lnet_find", "id": id}
	for k in ["item", "q", "proto", "role"]:
		if query.has(k) and str(query[k]) != "":
			cmd[k] = str(query[k])
	Bridge.send(cmd)


# --- entity settings on the open screen (entity_ui.lua) ------------------------------------------

## An inserter's filters ([item or ""] by slot), mode ("whitelist" / "blacklist"), whether it uses
## them, and its stack size (0: the most it can). Leave out (null / -1) what doesn't change.
func set_inserter(unit: int, filters = null, mode := "", use := -1, stack := -1, spoil := "") -> void:
	var cmd := {"t": "set_inserter", "u": unit}
	if spoil != "":
		cmd["sp"] = spoil
	if filters is Array:
		cmd["f"] = filters
	if mode != "":
		cmd["m"] = mode
	if use >= 0:
		cmd["use"] = use
	if stack >= 0:
		cmd["st"] = stack
	Bridge.send(cmd)


## A splitter's input and output priority ("left", "none", "right"; "" unchanged) and filter (null
## unchanged, "" none).
func set_splitter(unit: int, input := "", output := "", filter = null) -> void:
	var cmd := {"t": "set_splitter", "u": unit}
	if input != "":
		cmd["i"] = input
	if output != "":
		cmd["o"] = output
	if filter is String:
		cmd["f"] = filter
	Bridge.send(cmd)


## A chest's limit bar: how many slots machines may use.
func set_bar(unit: int, n: int) -> void:
	Bridge.send({"t": "set_bar", "u": unit, "n": n})


func set_switch(unit: int, on: bool) -> void:
	Bridge.send({"t": "set_switch", "u": unit, "on": 1 if on else 0})


## A display panel's settings: any of text, icon ({type, name} or {}), show, chart (0/1) and msgs
## ([{text, icon, cond}]).
func set_panel(unit: int, settings: Dictionary) -> void:
	var cmd := {"t": "set_panel", "u": unit}
	cmd.merge(settings)
	Bridge.send(cmd)


## A lamp's or train stop's colour, [r, g, b] in 0-255.
func set_color(unit: int, rgb: Array) -> void:
	Bridge.send({"t": "set_color", "u": unit, "c": rgb})


## A programmable speaker's settings: any of vol (0-1), mode, poly, vctl, vsig, inst, note, pitch,
## stop, al ({show, map, icon, msg}).
func set_speaker(unit: int, settings: Dictionary) -> void:
	var cmd := {"t": "set_speaker", "u": unit}
	cmd.merge(settings)
	Bridge.send(cmd)


## A pump's fluid filter ("" none).
func set_pump(unit: int, fluid: String) -> void:
	Bridge.send({"t": "set_pump", "u": unit, "f": fluid})


## A turret's priority targets (entity names; null unchanged) and whether it ignores the rest
## (0/1; -1 unchanged).
func set_targets(unit: int, targets = null, ignore := -1) -> void:
	var cmd := {"t": "set_targets", "u": unit}
	if targets is Array:
		cmd["l"] = targets
	if ignore >= 0:
		cmd["ign"] = ignore
	Bridge.send(cmd)


## The open entity's circuit or logistic connection settings ({field: value}, gui.cc's fields).
func set_circuit(unit: int, fields: Dictionary) -> void:
	Bridge.send({"t": "set_cc", "u": unit, "f": fields})


## A red ("r"), green ("g") or copper ("w") wire between two entities, or off again if it is there.
## Each end is {u, p, x, y, mx, my}: the entity and where it was clicked (a combinator's side).
func wire(kind: String, from: Dictionary, to: Dictionary) -> void:
	Bridge.send({"t": "wire", "k": kind, "a": from, "b": to})


## Removes every copper cable of a pole ({u, p, x, y}).
func wire_clear(pole: Dictionary) -> void:
	var cmd := {"t": "wire_clear"}
	cmd.merge(pole)
	Bridge.send(cmd)


# --- circuit network -------------------------------------------------------------------------

## A combinator's new settings, in the shape its screen's `cb` has (arithmetic, decider and
## selector: the game's parameters; constant: {enabled, signals: [[type, name, count], ...]}).
func set_combinator(unit: int, settings: Dictionary) -> void:
	Bridge.send({"t": "set_cb", "u": unit, "cb": settings})


# --- planets ---------------------------------------------------------------------------------

## From a platform stopped at a planet, down to its surface in a cargo pod (`land`).
## Asks for the solar system (`smap`), for the space map.
func request_space_map() -> void:
	Bridge.send({"t": "smap"})


## "Can't build here: ..." for an entity prototype on this surface (Space Age's surface
## conditions), or "".
func cant_build_reason(proto_id: int) -> String:
	var r = not_buildable.get(proto_id)
	if not (r is Array):
		return ""
	var prop := str(r[0])
	var props = planet.get("props")
	var value := float(props.get(prop, 0.0)) if props is Dictionary else 0.0
	var units := {"pressure": " hPa", "gravity": " m/s²", "magnetic-field": " μT", "solar-power": "%"}
	var unit := str(units.get(prop, ""))
	var low := value < float(r[1])
	var bound := float(r[1]) if low else float(r[2])
	return "Can't build here: %s is %s%s, it needs %s %s%s" % [prop.replace("-", " "), str(snappedf(value, 0.1)), unit,
		"at least" if low else "at most", str(snappedf(bound, 0.1)), unit]


func land() -> void:
	Bridge.send({"t": "land"})


# --- logistics -------------------------------------------------------------------------------

## The character's logistic requests, in the shape `char_requests` has; also turns them on or off
## and sets auto-trash.
## The character's colour (and its player's), through the bridge.
func set_character_color(c: Color) -> void:
	Bridge.send({"t": "set_char_color", "c": [c.r8, c.g8, c.b8]})


func set_character_requests(requests: Array, on := true, trash_unrequested := false) -> void:
	Bridge.send({"t": "set_char_requests", "l": _request_list(requests), "on": 1 if on else 0,
		"trash": 1 if trash_unrequested else 0})


## Only the two switches (no request list): with logistic sections the requests are the sections',
## and one flat list would merge an item two sections both request.
func set_character_switches(on: bool, trash_unrequested: bool) -> void:
	Bridge.send({"t": "set_char_requests", "on": 1 if on else 0, "trash": 1 if trash_unrequested else 0})


## [[item, min, max, quality?], ...] from the wire into dictionaries.
static func _requests(v) -> Array:
	var out: Array = []
	for r in Wire.array(v):
		if r is Array and r.size() >= 3:
			out.append({"item": str(r[0]), "min": int(r[1]), "max": int(r[2]), "quality": str(r[3]) if r.size() >= 4 else "normal"})
	return out


static func _request_list(requests: Array) -> Array:
	var out: Array = []
	for r in requests:
		if r is Dictionary:
			var rec: Array = [str(r.get("item", "")), int(r.get("min", 0)), int(r.get("max", -1))]
			if str(r.get("quality", "normal")) != "normal":
				rec.append(str(r["quality"]))
			out.append(rec)
	return out


# --- trains ----------------------------------------------------------------------------------
# On the open screen's entity (a locomotive or wagon: its train; or a train stop), as `gui.tr`
# and `gui.stop` show them.

## The train's schedule records, in the shape `gui.tr.sched.records` has ({station or rail [x, y],
## wait_conditions [{type, compare_type, ticks...}], temporary...}).
func set_schedule(unit: int, records: Array) -> void:
	Bridge.send({"t": "set_schedule", "u": unit, "records": records})


## Sends the train to its schedule's record i (1-based).
func train_go(unit: int, i: int) -> void:
	Bridge.send({"t": "train_go", "u": unit, "i": i})


func set_train_automatic(unit: int, automatic: bool) -> void:
	Bridge.send({"t": "train_mode", "u": unit, "auto": 1 if automatic else 0})


## The open locomotive's "Use destination train stop color".
func set_train_copy_color(unit: int, on: bool) -> void:
	Bridge.send({"t": "train_mode", "u": unit, "ctc": 1 if on else 0})


## The open train stop's priority and circuit settings ({"pri"?, "cb"?: {key: value}}, see
## docs/PROTOCOL.md "Trains").
func set_stop_settings(unit: int, settings: Dictionary) -> void:
	var cmd := {"t": "set_stop", "u": unit}
	cmd.merge(settings)
	Bridge.send(cmd)


## The open train's schedule interrupts ([{name, conditions, targets, inside_interrupt}]).
func set_interrupts(unit: int, interrupts: Array) -> void:
	Bridge.send({"t": "set_interrupts", "u": unit, "interrupts": interrupts})


## Factorio's "Edit interrupt name": renamed for every train (or platform) of the force that has it.
func rename_interrupt(unit: int, old_name: String, new_name: String) -> void:
	Bridge.send({"t": "rename_interrupt", "u": unit, "old": old_name, "new": new_name})


## Factorio's "go to": the open train goes to that stop now, as a temporary record.
func train_go_to_station(unit: int, station: String) -> void:
	Bridge.send({"t": "train_temp", "u": unit, "station": station})


## "Add station": a stop added at the end of the open train's schedule, with a new record's waits.
func train_add_stop(unit: int, station: String, waits: Array) -> void:
	Bridge.send({"t": "train_add_stop", "u": unit, "station": station, "waits": waits})


## Factorio's add-station (Shift+click on the map or the train's camera): the force's stop within
## `radius` tiles of `at` (tiles) goes at the end of the open train's schedule. `si`: the map's surface.
func train_add_stop_at(unit: int, at: Vector2, radius: float, waits: Array, si := 0) -> void:
	var cmd := {"t": "train_add_stop", "u": unit, "x": roundi(at.x * 256), "y": roundi(at.y * 256),
		"r": maxi(1, roundi(radius * 256)), "waits": waits}
	if si > 0:
		cmd["si"] = si
	Bridge.send(cmd)


## Factorio's add-temporary-station (Ctrl+click on the map or the train's camera): the open train
## goes to the stop, else the rail, near `at` now ("No rail nearby", "No path to destination").
func train_temp_at(unit: int, at: Vector2, radius: float, si := 0) -> void:
	var cmd := {"t": "train_temp", "u": unit, "rail": [roundi(at.x * 256), roundi(at.y * 256)], "r": maxi(1, roundi(radius * 256))}
	if si > 0:
		cmd["si"] = si
	Bridge.send(cmd)


## Factorio's "Change station": record i (1-based) of the open train's schedule goes to `station`.
func set_record_station(unit: int, i: int, station: String) -> void:
	Bridge.send({"t": "train_station", "u": unit, "i": i, "station": station})


## "Add station" opened: asks which stops the open train can get to (`tra`).
func request_train_access(unit: int) -> void:
	Bridge.send({"t": "train_access", "u": unit})


## Asks for the trains overview (`trl`); with `show`, the overview window opens too.
func request_trains_overview(show := false) -> void:
	Bridge.send({"t": "trains_list"})
	if show:
		trains_overview_requested.emit()


## Asks for the overview's Stations tab (`tsl`, O2).
func request_stations_overview() -> void:
	Bridge.send({"t": "stations_list"})


## A map shows the open locomotive's train path (O3): asks for it at most once a second.
func ask_train_path(id: int) -> void:
	var now := Time.get_ticks_msec()
	if id <= 0 or now - _train_path_asked < 1000 or not Bridge.world_ready:
		return
	_train_path_asked = now
	Bridge.send({"t": "train_path", "id": id})


## The map's hovered train stop (`unit` at `fixed`, 1/256 tile, on the map's surface): the paths of
## the trains heading there (FFF-403), at most once a second; a new stop at once.
func ask_stop_paths(unit: int, fixed: Vector2i) -> void:
	var now := Time.get_ticks_msec()
	if unit <= 0 or not Bridge.world_ready or (now - _stop_paths_asked < 1000 and unit == _stop_paths_unit):
		return
	_stop_paths_asked = now
	_stop_paths_unit = unit
	if int(stop_paths.get("u", 0)) != unit:
		stop_paths = {}
	var cmd := {"t": "train_path", "u": unit, "x": fixed.x, "y": fixed.y}
	if map_si > 0:
		cmd["si"] = map_si
	Bridge.send(cmd)


## The paths to draw on the map's surface now (O3): the open train's (`train_id`, 0 none) and the
## hovered stop's (`stop_unit`, 0 none), those that came lately.
func shown_train_paths(train_id: int, stop_unit: int) -> Array:
	var out: Array = []
	var now := Time.get_ticks_msec()
	var si := shown_surface()
	for got in [train_path if train_id > 0 and int(train_path.get("id", 0)) == train_id else {},
			stop_paths if stop_unit > 0 and int(stop_paths.get("u", 0)) == stop_unit else {}]:
		if not got.is_empty() and now - int(got["at"]) <= TRAIN_PATH_KEEP_MSEC and (int(got["si"]) == si or int(got["si"]) == 0 or si == 0):
			out.append_array(got["paths"])
	return out


## Renames a train stop ("" keeps the name; `all`: every stop of that name, Ctrl while submitting) and
## sets its trains limit (-1 none, -2 unchanged).
func set_stop(unit: int, stop_name := "", limit := -2, all := false) -> void:
	var cmd := {"t": "set_stop", "u": unit}
	if stop_name != "":
		cmd["name"] = stop_name
		if all:
			cmd["all"] = 1
	if limit >= -1:
		cmd["limit"] = limit
	Bridge.send(cmd)


# --- map -------------------------------------------------------------------------------------

## Asks for the map of chunks from..to (inclusive), at 2, 4, 8, 16 or 32 tiles per pixel. Charts
## arrive a few chunks per tick, nearest the centre first (map_changed); a new request replaces
## one still being sent. They are snapshots: ask again to refresh.
func request_map(from_chunk: Vector2i, to_chunk: Vector2i, tiles_per_pixel := 4) -> void:
	var cmd := {"t": "map", "cx1": from_chunk.x, "cy1": from_chunk.y, "cx2": to_chunk.x, "cy2": to_chunk.y,
		"res": tiles_per_pixel}
	if map_si > 0:
		cmd["si"] = map_si
	# h: the stamps of the pictures held in the area (a bridge before them ignores it and sends pictures).
	var stamps: Dictionary = map_stamps.get(shown_surface(), {})
	if not stamps.is_empty():
		var h: Array = []
		for y in range(from_chunk.y, to_chunk.y + 1):
			for x in range(from_chunk.x, to_chunk.x + 1):
				var st = stamps.get(Vector2i(x, y))
				if st != null:
					h.append([x, y, st])
		if not h.is_empty():
			cmd["h"] = h
	Bridge.send(cmd)


## The surface the map shows: `si` from map_surfaces, or 0 for the character's.
func set_map_surface(si: int) -> void:
	if si == character_si:
		si = 0
	if si == map_si:
		return
	map_si = si
	map_charts.clear()
	map_pollution.clear()
	map_overlays.clear()
	map_tags.clear()
	map_trains.clear()
	map_coverage.clear()
	map_coverage_known = false
	map_coverage_all = false
	tags_changed.emit()
	map_surfaces_changed.emit()
	map_trains_changed.emit()


## The character is on surface `si` now (welcome, surface): the map shows it unless the character stayed on the same surface while viewing another.
func set_character_surface(si: int) -> void:
	var prev := shown_surface()
	var same := character_si > 0 and si == character_si
	character_si = si
	if not same or map_si == si:
		map_si = 0
	if prev > 0 and shown_surface() != prev:
		map_charts.clear()
		map_pollution.clear()
		map_overlays.clear()
		map_tags.clear()
		map_trains.clear()
		map_coverage.clear()
		map_coverage_known = false
		map_coverage_all = false
		tags_changed.emit()
		map_trains_changed.emit()
	# Joined (perhaps another game) or moved: the roboports are listed again when next needed.
	if not same:
		_roboports.clear()
		_roboport_parts.clear()
		_roboports_asked.clear()
		roboports_version += 1
		roboports_changed.emit()
	map_surfaces_changed.emit()


## A map or the remote view shows surface `si`: asks for its roboports (`mrp`) at once the first
## time, then every ROBOPORTS_EVERY_MSEC (an answer lost on the way is asked for again then).
func ask_roboports(si: int) -> void:
	if si <= 0 or not Bridge.world_ready:
		return
	var now := Time.get_ticks_msec()
	if _roboports_asked.has(si) and now - int(_roboports_asked[si]) < ROBOPORTS_EVERY_MSEC:
		return
	_roboports_asked[si] = now
	_roboport_q += 1
	Bridge.send({"t": "mrp", "si": si, "q": _roboport_q})


## A part of `mrp`. Parts come in order; one missing drops the list until the next asking.
func _roboport_part(msg: Dictionary) -> void:
	var si := int(msg.get("si", 0))
	var part := int(msg.get("part", 1))
	var got: Array = _roboport_parts.get(si, [1, PackedInt32Array()])
	if part == 1:
		got = [1, PackedInt32Array()]
	if part != int(got[0]):
		_roboport_parts.erase(si)
		return
	var l: PackedInt32Array = got[1]
	for v in Wire.array(msg.get("l")):
		l.append(int(v))
	if int(msg.get("last", 0)) != 1:
		_roboport_parts[si] = [part + 1, l]
		return
	_roboport_parts.erase(si)
	set_roboports(si, l)


## Surface `si`'s roboports, four integers each (`mrp`'s `l`). Works out the chunks they reveal.
func set_roboports(si: int, l: PackedInt32Array) -> void:
	var old: Dictionary = _roboports.get(si, {})
	if not old.is_empty() and old["l"] == l:
		return
	var at := {}
	var chunks := {}
	for i in range(0, l.size() - 3, 4):
		at[Vector2i(l[i], l[i + 1])] = true
		var x := l[i] / 256.0
		var y := l[i + 1] / 256.0
		var r := l[i + 3] / 256.0
		# Chunks whose centre (32 c + 16) lies within r of the roboport on both axes.
		for cx in range(ceili((x - r - 16.0) / 32.0), floori((x + r - 16.0) / 32.0) + 1):
			for cy in range(ceili((y - r - 16.0) / 32.0), floori((y + r - 16.0) / 32.0) + 1):
				chunks[Vector2i(cx, cy)] = true
	_roboports[si] = {"l": l, "at": at, "chunks": chunks}
	roboports_version += 1
	roboports_changed.emit()


## Surface `si`'s roboports as `mrp` lists them (empty until they arrive).
func roboports_of(si: int) -> PackedInt32Array:
	var r: Dictionary = _roboports.get(si, {})
	return r["l"] if not r.is_empty() else PackedInt32Array()


## Whether surface `si`'s list has a roboport at this position (1/256 tile).
func has_roboport_at(si: int, fixed_at: Vector2i) -> bool:
	return _roboports.has(si) and _roboports[si]["at"].has(fixed_at)


## Whether a roboport's construction area on surface `si` holds this chunk's centre (H13).
func roboport_covers(si: int, chunk: Vector2i) -> bool:
	# Asked for every chunk round the view several times a second: no dictionary made on the way.
	return _roboports.has(si) and _roboports[si]["chunks"].has(chunk)


## The map view switched to a planet: asks where its cargo landing pad is (landing_pad_found).
## Returns the ask's id.
func ask_landing_pad(si: int) -> int:
	_lpad_q += 1
	Bridge.send({"t": "lpad", "si": si, "q": _lpad_q})
	return _lpad_q


## A map is open: asks for the trains on its surface, at most once a second (Factorio draws them
## live on the map).
func ask_map_trains() -> void:
	var now := Time.get_ticks_msec()
	if now - _map_trains_asked < 1000 or not Bridge.world_ready:
		return
	_map_trains_asked = now
	var cmd := {"t": "mtr"}
	if map_si > 0:
		cmd["si"] = map_si
	Bridge.send(cmd)


## Whether radars, roboports' construction areas (H13) or the character (at `character_at` on the
## character's surface) see this chunk. Until the mod has said where its radars are, everything
## counts as seen.
func chunk_covered(chunk: Vector2i, character_at: Vector2) -> bool:
	if not map_coverage_known or map_coverage_all:
		return true
	if map_si == 0 and (Vector2(chunk) * 32.0 + Vector2(16, 16)).distance_to(character_at) <= COVERED_RADIUS + 16.0:
		return true
	if roboport_covers(shown_surface(), chunk):
		return true
	for r in map_coverage:
		if r.has_point(chunk):
			return true
	return false


## Whether the territories (`terr`) are on the surface the map shows: they are the world's surface's,
## which is the character's unless the remote view streams another.
func territories_shown() -> bool:
	if territory_si == 0:
		return map_si == 0
	return territory_si == shown_surface()


## The surface the map shows (its index; character_si when it is the character's).
func shown_surface() -> int:
	return map_si if map_si > 0 else character_si


## The map's entry for a surface, or {}.
func map_surface(si: int) -> Dictionary:
	for s in map_surfaces:
		if int(s["si"]) == si:
			return s
	return {}


## Charts and tags of a surface the map no longer shows are dropped.
func _shown_surface(msg: Dictionary) -> bool:
	return not msg.has("si") or shown_surface() == 0 or int(msg.get("si")) == shown_surface()


## A tag at a map position (tiles), with an optional icon (a signal: type "item", "fluid",
## "virtual"... and its name).
## The borders of territories given as flat chunk lists ([x1, y1, x2, y2, ...] each): every side of
## a territory's chunk whose neighbour isn't in the same territory, as a segment in tiles.
static func territory_borders(territories: Array) -> PackedVector2Array:
	var out := PackedVector2Array()
	var sides := [[Vector2i(0, -1), Vector2(0, 0), Vector2(1, 0)], [Vector2i(1, 0), Vector2(1, 0), Vector2(1, 1)],
		[Vector2i(0, 1), Vector2(0, 1), Vector2(1, 1)], [Vector2i(-1, 0), Vector2(0, 0), Vector2(0, 1)]]
	for t in territories:
		var flat := Wire.array(t)
		var mine := {}
		for i in range(0, flat.size() - 1, 2):
			mine[Vector2i(int(flat[i]), int(flat[i + 1]))] = true
		for c: Vector2i in mine:
			for side in sides:
				if not mine.has(c + (side[0] as Vector2i)):
					out.append((Vector2(c) + (side[1] as Vector2)) * 32.0)
					out.append((Vector2(c) + (side[2] as Vector2)) * 32.0)
	return out


## Asks the mod about the machine or beacon under the mouse (G12): at once when it is a new one
## (capped at one in-flight request until answered or HINFO_PENDING_MSEC elapses), then about once
## a second while it stays, as beacons and modules come and go.
func ask_hover_info(unit: int, proto_id: int, fixed: Vector2i) -> void:
	var now := Time.get_ticks_msec()
	if unit == _hinfo_unit and now - _hinfo_msec < 1000:
		return
	if unit != _hinfo_unit:
		if int(hover_info.get("u", 0)) != unit:
			hover_info = {}
		if _hinfo_pending and now - _hinfo_msec < HINFO_PENDING_MSEC:
			return
	_hinfo_unit = unit
	_hinfo_msec = now
	_hinfo_pending = true
	_hinfo_q += 1
	Bridge.send({"t": "hinfo", "q": _hinfo_q, "u": unit, "p": proto_id, "x": fixed.x, "y": fixed.y})


## A console command's answer as soon as its datagram is read (Bridge.answer_read), ahead of the
## messages waiting their turn; handle() then lets it pass when its turn comes.
func answer_read(msg: Dictionary) -> void:
	if _answered_early.size() > 256:
		_answered_early.clear()  # answers whose turn never came (the session ended)
	var id := int(msg.get("id", 0))
	if id <= 0 or _answered_early.has(id):
		return
	handle(msg)
	_answered_early[id] = true


## A console command for the bridge to run for its character ("/cheat all"); command_answered
## carries the answer. Returns the request's id.
func command(text: String) -> int:
	_command_id += 1
	Bridge.send({"t": "cmd", "id": _command_id, "text": text})
	return _command_id


## Right-click on the map: asks the mod to remove the ghost under `position` (tiles) on the map's
## surface; unghost_answered says whether there was one. Returns the request's id.
## L6: asks for the resource patch at a tile of the map's surface (once a tile: the map view asks when the mouse
## rests on one outside the patch shown). The answer comes as `rpatch` (map_patch).
func ask_patch(tile: Vector2i) -> void:
	if tile == _patch_tile:
		return
	_patch_tile = tile
	_patch_q += 1
	var cmd := {"t": "rpatch", "q": _patch_q, "x": tile.x * 256 + 128, "y": tile.y * 256 + 128}
	if map_si > 0:
		cmd["si"] = map_si
	Bridge.send(cmd)


## No patch under the mouse any more (it left the map, or the map closed).
func clear_patch() -> void:
	_patch_tile = Vector2i(1 << 30, 1 << 30)
	_patch_q += 1
	if not map_patch.is_empty():
		map_patch = {}
		map_patch_changed.emit()


## Whether a tile is one of the shown patch's (its outline rows).
static func patch_has(patch: Dictionary, tile: Vector2i) -> bool:
	for row in patch.get("o", []):
		if not (row is Array) or row.size() < 3 or int(row[0]) != tile.y:
			continue
		for i in range(1, row.size() - 1, 2):
			if tile.x >= int(row[i]) and tile.x < int(row[i]) + int(row[i + 1]):
				return true
	return false


func unghost(position: Vector2) -> int:
	_unghost_q += 1
	var cmd := {"t": "unghost", "q": _unghost_q, "x": roundi(position.x * 256), "y": roundi(position.y * 256)}
	if map_si > 0:
		cmd["si"] = map_si
	Bridge.send(cmd)
	return _unghost_q


## A click or hover on the map: asks the mod which building, train or vehicle is under `position` (tiles) on the
## map's surface, within `radius` tiles; `picked` carries the answer. Returns the request's id.
func pick(position: Vector2, radius: float) -> int:
	_pick_q += 1
	var cmd := {"t": "pick", "q": _pick_q, "x": roundi(position.x * 256), "y": roundi(position.y * 256),
		"r": roundi(radius * 256)}
	if map_si > 0:
		cmd["si"] = map_si
	Bridge.send(cmd)
	return _pick_q


func add_map_tag(position: Vector2, text: String, icon_type := "", icon_name := "") -> void:
	var cmd := {"t": "tag_add", "x": roundi(position.x * 256), "y": roundi(position.y * 256), "text": text}
	if map_si > 0:
		cmd["si"] = map_si
	if icon_name != "":
		cmd["icon"] = [icon_type if icon_type != "" else "item", icon_name]
	Bridge.send(cmd)


func remove_map_tag(id: int) -> void:
	var cmd := {"t": "tag_del", "id": id}
	if map_si > 0:
		cmd["si"] = map_si
	Bridge.send(cmd)


## M5: a tag dragged on the map to `position` (tiles), Factorio's move-tag: the same tag there (`tag_move`).
func move_map_tag(id: int, position: Vector2) -> void:
	var cmd := {"t": "tag_move", "id": id, "x": roundi(position.x * 256), "y": roundi(position.y * 256)}
	if map_si > 0:
		cmd["si"] = map_si
	Bridge.send(cmd)


# --- research --------------------------------------------------------------------------------

func start_research(technology: String) -> void:
	Bridge.send({"t": "research", "name": technology})


func cancel_research(technology: String) -> void:
	Bridge.send({"t": "research_cancel", "name": technology})


## A multi-part list (rdet, techs) once its last part is in, else null.
func _gather(msg: Dictionary) -> Variant:
	var t := str(msg.get("t", ""))
	var part := int(msg.get("part", 1))
	if part == 1:
		_parts[t] = []
	if not _parts.has(t):
		return null
	(_parts[t] as Array).append_array(Wire.array(msg.get("l")))
	if part < int(msg.get("parts", 1)):
		return null
	var list: Array = _parts[t]
	_parts.erase(t)
	return list


## A chart's n x n picture from its palette and pixels (palette indices), black where an index
## has no colour. Filled as bytes: a pixel at a time with set_pixel, the map's pages cost 1-2 ms a
## chunk to read while walking on a big base.
static func chart_image(n: int, pal: Array, px: Array) -> Image:
	return MessageDecode.chart_image(n, pal, px)


## Kept for external callers (mod_gui.gd).
static func _array(v) -> Array:
	return Wire.array(v)
