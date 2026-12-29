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
signal map_resources_changed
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
## The chat told of a player's death (their index).
signal player_died(index: int)
signal stats_received(kind: String, prec: int, rows: Array)
## The Bonuses window's `bonus` and the Permissions window's `perms` arrived.
signal bonuses_changed
signal perms_changed
## What Zenith writes down about the world (menu/world_facts.gd), as the bridge sends it.
signal world_facts_received(msg: Dictionary)
signal logistics_changed
## The answer to the group popup's `lg_info` (`lgd`).
signal group_details_changed
## The surface's planet changed (`planet`), or the streams below updated.
signal planet_changed
signal planet_data_changed
## `pg` and `fz` alone (planet_looks.gd): planet_data_changed comes for walking feet too.
signal growth_heard
signal frozen_heard
## A cell's list came (`fz` with a cell, hello `fzc`) and these units froze or thawed with it.
signal frozen_changed(moved: Array)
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
## Mods' shortcut buttons, or which are available and on (`mshort`, `mshst`: mod_shortcuts.gd).
signal mod_shortcuts_changed
## The client's character is dead (`dead`): ticks until the respawn, where it died (Vector2 tiles or null).
signal died(ticks: int, at)
## The scenario is finished (`won`): {w, played, sa, lv} as in docs/PROTOCOL.md.
signal game_ended(info: Dictionary)
## The scenario's goal text (`goal`): {text, lv, cp?} as in docs/PROTOCOL.md; {} at a welcome, before the bridge says it.
signal goal_changed(info: Dictionary)
## Space Age (space.lua): the solar system arrived (`smap`), asteroid chunks moved (`ach`).
signal space_map_changed
signal asteroid_chunks_changed
## The force's alerts (`al`), Factoriopedia's index (`pidx`) and pages (`pedia`), and the
## logistic networks window's list (`lnets`) and one network (`lnet`).
signal alerts_changed
## The Alert overview's lines came (`alov`).
signal alert_lines_changed
signal pedia_index_changed
signal signal_index_changed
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
## The artillery flares changed (`gf.fl`).
signal flares_changed

const MessageDecode := preload("res://scripts/net/message_decode.gd")
const PediaCache := preload("res://scripts/ui/factorio/pedia_cache.gd")
const ModShortcuts := preload("res://scripts/ui/factorio/mod_shortcuts.gd")
const Switches := preload("res://scripts/switches.gd")
const LocaleNames := preload("res://scripts/world/locale_names.gd")
const Wire := preload("res://scripts/util/wire.gd")
const ListJoin := preload("res://scripts/ui/factorio/list_join.gd")
const Probing := preload("res://scripts/debug/probing.gd")
const Slot := preload("res://scripts/ui/factorio/slot.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const UiCore := preload("res://scripts/ui/factorio/ui_core_native.gd")
const SurfaceConditions := preload("res://scripts/ui/factorio/surface_conditions.gd")
const SafeFile := preload("res://scripts/util/safe_file.gd")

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
## --slots-refresh-lean=off: restore O(N) main_slots scans in icons_of(), unconditional quickbar/weapon_hud
## slot tip/extra rebuilds, and 20-item pedia prefetch scans on every inventory_changed.
static var slots_refresh_lean := Switches.on("--slots-refresh-lean")
## Q3x: an upgrade planner with no icons of its own is drawn with what it upgrades to (`slots` `ic`
## entries marked 1), in the inventory, quickbar and cursor; the cursor draws a held blueprint's,
## book's or planner's icons over it too. `--upgrade-icons=old`: neither, as before.
static var upgrade_icons_old := Switches.value("--upgrade-icons") == "old"
## A flush_inventory() is queued for the frame's end.
var _inventory_flush_queued := false
const NO_LIMIT := 1 << 30

## Main inventory, slot by slot: {"item": String, "count": int}, or {} for an empty slot.
var main_slots: Array = []
var _item_icons := {}  # item name -> first-stack icons Array from latest slots `ic` (O(1) icons_of)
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
## Bumped whenever the recipe list or details change (not on craftable-only inventory updates).
var recipes_rev := 0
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
## The mod's slots (1-100) whose pin names a quality, from `qb`'s `lq`.
var quickbar_quals := {}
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
## map_cache.gd's own record of the chunks it holds a picture of (its dictionary, not a copy). map_charts is empty
## again after another surface or a join, and the mod only answers `same` for a picture held (chart_known).
var map_kept := {}
## What the map view's switches draw over each chunk (the chart's `ov`): Vector2i -> [[kind, x, y,
## ...], ...] with positions in tiles (docs/PROTOCOL.md "Map"); a chunk without any isn't kept.
var map_overlays := {}
## The stamps of the pictures the map holds (a chart's `st`), by surface: si -> {Vector2i -> stamp}. A request
## names them (`map` h), and the bridge answers an unchanged chunk with `same` instead of its picture.
var map_stamps := {}
## Resolution (tiles per pixel: 2, 4, 8, 16, 32) at which each stamped chunk is currently cached:
## si -> {Vector2i -> int}. Prevents zoom-out from downgrading sharper cached tiles.
var map_stamp_res := {}
## The last chart was `same` (the picture held is still the chunk's: map_cache.gd keeps it).
var map_chart_same := false
## The last chart matched our stamp at a coarser resolution than we already hold, so existing pixels stay.
var map_chart_preserved := false
## Per-chunk resource cell summaries from `chart.rc`: si -> {Vector2i -> Array}.
var map_resource_cells := {}
## Clustered resource patches per surface: si -> Array[{n, at, a, c, cells, y?}].
var map_resource_patches := {}
var _map_resources_dirty := {}
## The trains on the map's surface (`mtr`), six numbers per carriage: x, y (1/256 tile),
## orientation (1/1000 turn), length, width (1/256 tile), colour 0xRRGGBB.
var map_trains := PackedInt32Array()
## Carriages of the train hit by the latest `pick` reply ([x, y, o, len, w, ...]), empty if not a train.
var last_pick_cars := PackedInt32Array()
## Each carriage's entity prototype id (`mtr` `lp`, one per six numbers of map_trains; empty from an
## older bridge), for its minimap_representation.
var map_train_protos := PackedInt32Array()
## The other vehicles the map sees (`mtr` `v`: cars, tanks, spidertrons), six numbers each: x, y
## (1/256 tile), orientation (1/1000 turn), length, width (1/256 tile), entity prototype id.
var map_vehicles := PackedInt32Array()
## Entity prototype id -> name (set by factorio_ui.gd from the world's prototypes), for the map's
## vehicle pictures; unset: "".
var entity_name: Callable = Callable()
## What radars cover on the map's surface (`mtr` `cov`): a square of chunks per working radar.
## With the ground round the character (COVERED_RADIUS) the rest of the map is dimmed, as Factorio's.
var map_coverage: Array[Rect2i] = []
var map_coverage_known := false
## A space platform's map (`mtr` all): everything on it counts as seen.
var map_coverage_all := false
const COVERED_RADIUS := 96.0
var _map_train_parts := PackedInt32Array()
var _map_train_proto_parts := PackedInt32Array()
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
## The platform hub the character sits in (its unit, `me.hub`; ride.gd), 0 when in none.
var own_hub := 0

## Trains near the camera, by train id: {"state" (Factorio's train_state name), "manual" (bool),
## "speed" (tiles per tick, negative backwards), "station" (unit of the stop it is at, 0 none),
## "dest" (name of the stop it is heading for), "carriages" (units, front first)}; and each
## carriage's train id.
var trains := {}
var train_of_unit := {}
## Rolling stock unit -> player-set Color from `tr` optional 8th element `cols` (Q20).
var stock_colors: Dictionary = {}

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
## craft's progress, its rate a second and the fuel left, I26, thousandths), "fseg" ([fluid, amount,
## capacity, temp] of its connected fluid segment), "fl" (local boxes for crafters), "cs" (effective
## speed in thousandths), "ms" (duration per craft), "st" (crafter state), "at" (msec read)}. "cb", "sw",
## "dp" and "spk" name signals; their "sg" has each one's [type, quality? (not normal)] by the same key.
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
const HINFO_RETRY_MSEC := 350
## Per-unit client `hinfo` cache & sweep/running pacing (`--hover-cache=off` restores uncached requests).
static var hover_cache := Switches.on("--hover-cache")
const HINFO_CACHE_MAX := 512
const HINFO_FRESH_MSEC := 1000
const HINFO_RUN_FRESH_MSEC := 5000
const HINFO_CACHE_MAX_AGE_MSEC := 30000
const HINFO_RUN_MIN_MSEC := 150
const HINFO_SWEEP_WINDOW_MSEC := 250
const HINFO_SWEEP_BURST := 3
const HINFO_SWEEP_PACE_MSEC := 100
var _hinfo_unit := 0
var _hinfo_msec := -100000
var _hinfo_pending := false
var _hinfo_sent_q := 0
var _hinfo_sent_msec := -100000
var _hinfo_cache: Dictionary = {}
var _hinfo_cache_q: Dictionary = {}
var _hinfo_cache_sig: Dictionary = {}
var _hinfo_cache_order: Array[int] = []
var _hinfo_burst_times: Array[int] = []
var hinfo_cache_hits := 0
var hinfo_requests_sent := 0
## The clipboard while pasting (`clip`): [{"p" (proto id), "at" (Vector2 tiles from its centre), "d"}].
var clipboard: Array = []
## The copy on its way into it (clip_inbox.gd).
var clip_in := preload("res://scripts/ui/factorio/clip_inbox.gd").new()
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
## A laid tile -> the item that lays it (from `iuse` "t", both directions of hazard concrete), for the pipette.
var tile_items := {}
## Chat lines, oldest first: [from, text, time (msec), the name's colour, to, tag] (the last two not in every one).
var chat_log: Array = []
## Who whispered to this player last ("": nobody), for /reply.
var last_whisper := ""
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
## Logistic group name -> [member_count, [preview_icon_names...]] (`lgd`, asked by the group popup).
var logistic_group_details: Dictionary = {}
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
## Aquilo: units of frozen machines (`fz`); by cell of 32 x 32 tiles (Vector2i -> [unit, ...]) from a bridge that says it so.
var frozen := {}
var _frozen_cells := {}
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
## Recipes' surface conditions (`rdet.sc`): recipe -> [[property, min, max], ...], those that have any.
var recipe_conditions := {}
## The surface properties of the surface on show and of the character's own (see craft_props).
var machine_props := {}
var hand_props := {}
## The surface the remote view shows in place of the character's own (`surface` with `view`), 0 for none: main.gd sets it.
var viewed_si := 0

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

## The force's own artillery flares on surface `flares_si` (tiles), for the map and minimap (flares_on).
var flares := PackedVector2Array()
var flares_si := 0
## --artillery-flares=off: none, as on the ground (weapon_fx.gd).
static var map_flares := Switches.on("--artillery-flares")

## The force's alerts, in the mod's order: [{"kind", "count", "entities": [{"position" (tiles), "si",
## "name", "unit", "subject"}]}]. alerts_known is false until the mod sends any (an old mod).
var alerts: Array = []
var alerts_known := false
## The Alert overview's lines, every kind on every surface, the alerts near one another as one (`alov`, asked for while
## its window is open): [{"kind", "si", "count", "position" (tiles), "unit" (0: several), "names": [[prototype, how many],
## ...], "subject", "icon"}], how many alerts no line holds, and when they came (msec; 0: never, an older mod).
var alert_lines: Array = []
var alert_lines_more := 0
var alert_lines_msec := 0
## Factoriopedia: [{"kind", "name", "group", "sub", "order"}] in the mod's order, the groups (tabs)
## [[group, order], ...], and pages by "kind/name" ({"found": bool, "d": {...}}).
var pedia_index: Array = []
var pedia_groups: Array = []
## What the signal chooser can offer (`sigx`): [{"type", "name", "group", "sub"}] in the order Factorio shows it, and its
## groups [[group, order], ...]; empty until the bridge answers (an older one never does).
var signal_index: Array = []
var signal_groups: Array = []
var _signal_index_asked := -100000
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
## time scale, stored J now], ...], and their graph lines (`sgr`: [[name, [stored...]], ...]).
var stats_storage: Array = []
var stats_storage_graph: Array = []
## The quality filter echoed by the last `stats` reply ("" when not sent).
var stats_quality := ""
## An electric network's last update (`ef`, joules per tick): [met, demand, used, available,
## stored, capacity], or [] when the mod couldn't read it.
var stats_flow: Array = []
## `bonus`: [[kind, value, [item names]], ...]; `perms`: [[group, [player names]], ...] and the
## group that counts for the client's player ("" from a bridge that doesn't enforce them, for its own character).
var bonuses: Array = []
var perm_groups: Array = []
var perm_me := ""
## Map pings: [[position (tiles), msec], ...], the newest last.
var pings: Array = []
const PING_SECONDS := 6.0

var _craftable := {}  # recipe -> count, from `craftable`
var _nat: Object = null
var _recipes_nat_dirty := true
static var _static_nat_obj: Object = null


func _ensure_nat() -> bool:
	if _nat == null:
		if NativeLibrary.ensure() and ClassDB.class_exists(&"MapLayersNative"):
			_nat = ClassDB.instantiate(&"MapLayersNative")
	return _nat != null


static func _static_nat() -> Object:
	if _static_nat_obj == null:
		if NativeLibrary.ensure() and ClassDB.class_exists(&"MapLayersNative"):
			_static_nat_obj = ClassDB.instantiate(&"MapLayersNative")
	return _static_nat_obj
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


## An `eprops` message's rows into `into` (prototype id -> its properties); the menu's backdrop reads its file's so too.
static func take_eprops(into: Dictionary, msg: Dictionary) -> void:
	for r in Wire.array(msg.get("l")):
		if r is Array and r.size() >= 4:
			into[int(r[0])] = {"under": float(r[1]), "wire": float(r[2]), "supply": float(r[3]),
				"x": r[4] if r.size() > 4 and r[4] is Dictionary else {}}


func _set_clipboard(l: Array) -> void:
	clipboard = l
	clipboard_changed.emit()


## A copy or cut is being sent: the clipboard is empty until it is in. Returns the command's `q`.
func await_copy() -> int:
	_set_clipboard([])
	return clip_in.copy(Bridge.server_tick)


## Whether there is something to paste, here or on its way. A copy that was given up on is asked for again.
func can_paste() -> bool:
	if clipboard.is_empty() and clip_in.lost:
		Bridge.send(clip_in.ask_again(Bridge.server_tick))
	return not clipboard.is_empty() or clip_in.waiting


## Whether a click would build something else than what is drawn: the game may have another copy than the client.
func paste_waits() -> bool:
	return (clip_in.waiting and clipboard.is_empty()) or clip_in.stepping


## Takes a bridge message if it is UI data; returns false for anything else.
func handle(msg: Dictionary) -> bool:
	match str(msg.get("t", "")):
		"inv":
			set_inventory_totals(Wire.array(msg.get("l")))
		"recipes":
			var names = _gather(msg)  # thousands of modded recipes come in parts
			if names != null:
				set_recipe_list(names)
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
					# (a third 1: an upgrade planner's targets, Q3x; `--upgrade-icons=old` leaves them off)
					if at >= 0 and upgrade_icons_old and e.size() >= 3:
						continue
					if at >= 0 and at < main_slots.size() and not (main_slots[at] as Dictionary).is_empty():
						var icons := Wire.array(e[1])
						main_slots[at]["icons"] = icons
						var it := str((main_slots[at] as Dictionary).get("item", ""))
						if it != "" and not _item_icons.has(it):
							_item_icons[it] = icons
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
			quickbar_quals = {}
			for pair in Wire.array(msg.get("lq")):
				quickbar_quals[int(pair[0])] = str(pair[1])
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
			if int(msg.get("part", 1)) == 1:
				recipe_conditions.clear()
				if msg.get("sc") is Dictionary:
					for r: String in msg["sc"]:
						recipe_conditions[r] = SurfaceConditions.parse(msg["sc"][r])
			var list = _gather(msg)
			if list != null:
				_rdet = list
				recipes_rev += 1
				_apply_recipe_details()
		"craftable":
			_craftable.clear()
			for entry in Wire.array(msg.get("l")):
				if entry is Array and entry.size() >= 2:
					_craftable[str(entry[0])] = int(entry[1])
			if not _rdet.is_empty():
				if recipes.is_empty():
					_apply_recipe_details()
				else:
					for r: Dictionary in recipes:
						var cr := int(_craftable.get(r["name"], 0))
						r["server_craftable"] = cr
						r["craftable"] = cr
					_recipes_nat_dirty = true
					_update_craftable()
					recipes_changed.emit()
		"cq":
			var progress := int(msg.get("pr", 0)) / 1000.0
			var entries: Array = []
			for entry in Wire.array(msg.get("l")):
				if entry is Array and entry.size() >= 4:
					entries.append({"index": int(entry[0]), "recipe": str(entry[1]), "count": int(entry[2]),
						"progress": progress if entries.is_empty() else 0.0, "pre": int(entry[3]) == 1})
			set_craft_queue(entries)
		"rmap":
			var rows = _gather(msg)
			if rows != null:
				var k := str(msg.get("lk", ""))
				if k == "cm":
					category_machines = {}
				for r in rows:
					if k == "sc":
						recipe_conditions[str(r[0])] = SurfaceConditions.parse(r[1])
						continue
					if not category_machines.has(str(r[0])):
						var machines: Array[String] = []
						category_machines[str(r[0])] = machines
					category_machines[str(r[0])].append(str(r[1]))
				recipes_rev += 1
				recipes_changed.emit()
		"techs":
			var list = _gather(msg)
			if list != null:
				techs = UiCore.get_instance().ui_parse_techs(list)
				techs_rev += 1
				research_changed.emit()
		"chart":
			if not _shown_surface(msg):
				return true
			var si := int(msg.get("si", shown_surface()))
			var chunk := Vector2i(int(msg.get("cx", 0)), int(msg.get("cy", 0)))
			var n := int(msg.get("n", 0))
			# `same`: the picture held (its stamp named in the request) is still the chunk's; pollution and
			# the overlay come as they are now.
			map_chart_same = msg.has("same")
			map_chart_preserved = false
			if not map_chart_same:
				var inc_res := 32 / n if n > 0 else 0
				var inc_st := int(msg["st"]) if msg.has("st") else -1
				var stamps: Dictionary = map_stamps.get(si, {})
				var res_map: Dictionary = map_stamp_res.get(si, {})
				var prev_res := int(res_map.get(chunk, 0))
				var prev_st := int(stamps.get(chunk, -1))
				if n > 0 and prev_res > 0 and inc_res > prev_res and inc_st >= 0 and prev_st == inc_st:
					map_chart_preserved = true
				else:
					var pal := Wire.array(msg.get("pal"))
					var px := Wire.array(msg.get("px"))
					# Made on the bridge's parsing thread when the message was read (message_decode.gd).
					var image: Image = msg.get("_img") if msg.get("_img") is Image else null
					if image == null and n > 0 and px.size() == n * n:
						image = chart_image(n, pal, px)
					map_charts[chunk] = image
					if image != null and inc_st >= 0:
						stamps[chunk] = inc_st
						res_map[chunk] = inc_res
						map_stamps[si] = stamps
						map_stamp_res[si] = res_map
					else:
						stamps.erase(chunk)
						res_map.erase(chunk)
				if n > 0 and not map_chart_preserved:
					var rc_list := Wire.array(msg.get("rc"))
					var si_rc: Dictionary = map_resource_cells.get(si, {})
					var rc_changed := false
					if rc_list.is_empty():
						if si_rc.erase(chunk):
							rc_changed = true
					else:
						var copied: Array = rc_list.duplicate(true)
						if si_rc.get(chunk) != copied:
							si_rc[chunk] = copied
							map_resource_cells[si] = si_rc
							rc_changed = true
					if rc_changed:
						mark_resources_dirty(si)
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
		"lgd":
			logistic_group_details = (msg.get("lgd") as Dictionary).duplicate(true) if msg.get("lgd") is Dictionary else {}
			group_details_changed.emit()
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
			if msg.get("lut") is Array:
				planet["lut"] = msg["lut"]  # its colour table by the time of day (look_luts.gd)
			heating_radius.clear()
			for h in Wire.array(msg.get("heat")):
				if h is Array and h.size() >= 2:
					heating_radius[int(h[0])] = float(h[1])
			not_buildable.clear()
			for r in Wire.array(msg.get("nb")):
				if r is Array and r.size() >= 4:
					not_buildable[int(r[0])] = [str(r[1]), float(r[2]), float(r[3])]
			machine_props = {} if int(msg.get("ic", 0)) == 1 else planet["props"]
			if viewed_si == 0:
				hand_props = machine_props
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
			growth_heard.emit()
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
			if msg.has("cx") and msg.has("cy"):
				var moved := _frozen_cell(Vector2i(int(msg["cx"]), int(msg["cy"])), Wire.array(msg.get("l")))
				if not moved.is_empty():
					frozen_changed.emit(moved)
					planet_data_changed.emit()
				return true
			frozen.clear()
			_frozen_cells.clear()
			for u in Wire.array(msg.get("l")):
				frozen[int(u)] = true
			frozen_heard.emit()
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
			var tr_res: Dictionary = UiCore.get_instance().ui_parse_tr(Wire.array(msg.get("l")))
			trains = tr_res["trains"]
			train_of_unit = tr_res["train_of_unit"]
			stock_colors = tr_res["stock_colors"]
			trains_changed.emit()
		"trl":
			var list = _gather(msg)
			if list != null:
				trains_overview = UiCore.get_instance().ui_parse_trl(list)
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
				stations_overview = UiCore.get_instance().ui_parse_tsl(stations)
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
			last_pick_cars.clear()
			for v in Wire.array(msg.get("cars")):
				last_pick_cars.append(int(v))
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
			var msg_q := int(msg.get("q", 0))
			var msg_u := int(msg.get("u", 0))
			if msg_q == _hinfo_sent_q or msg_q == _hinfo_q:
				_hinfo_pending = false
			var want_now: bool = msg_q == _hinfo_q or (msg_u != 0 and msg_u == _hinfo_unit and int(hover_info.get("u", 0)) != msg_u)
			if want_now:
				var info := _parse_hinfo_msg(msg)
				_store_hinfo_cache(msg_u, msg_q, info)
				hover_info = info
				hover_info_changed.emit()
			elif hover_cache and msg_u != 0 and msg_q > 0 and msg_q == _hinfo_sent_q:
				_store_hinfo_cache(msg_u, msg_q, _parse_hinfo_msg(msg))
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
					_map_train_proto_parts.clear()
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
				for v in Wire.array(msg.get("lp")):
					_map_train_proto_parts.append(int(v))
				if int(msg.get("part", 1)) >= int(msg.get("parts", 1)):
					map_trains = _map_train_parts.duplicate()
					# (An older bridge sends no `lp`: then none, not a list out of step with the carriages.)
					map_train_protos = _map_train_proto_parts.duplicate() if _map_train_proto_parts.size() * 6 == map_trains.size() else PackedInt32Array()
					map_vehicles.clear()
					for v in Wire.array(msg.get("v")):
						map_vehicles.append(int(v))
					map_trains_changed.emit()
		"bp", "bp_ok", "bp_up", "bpl", "hist", "quals":
			planners.handle(msg)
		"clip":
			var copied: Variant = clip_in.take(msg, Bridge.server_tick)
			if copied is Array:
				_set_clipboard(copied)
			elif clip_in.waiting and not clipboard.is_empty():
				_set_clipboard([])  # a big one's first part: the one before is not what a click would build
		"iuse":
			if int(msg.get("part", 1)) == 1:
				item_uses.clear()
				tile_items.clear()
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
						for laid in [u["t"][0], u["t"][1]]:
							if laid != "" and not tile_items.has(laid):
								tile_items[laid] = item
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
			take_eprops(eprops, msg)
		"chat":
			var c := Wire.array(msg.get("c"))
			var from := str(msg.get("from", ""))
			var to := str(msg.get("to", ""))
			var line := [from, LocaleNames.said(msg), Time.get_ticks_msec(),
				Color(float(c[0]), float(c[1]), float(c[2])) if c.size() >= 3 else Color(0, 0, 0, 0), to, str(msg.get("tg", ""))]
			# (A Zenith without a player of its own, "Ann (Zenith)", can't be whispered to.)
			if to != "" and to == my_name() and from != to and _is_player(from):
				last_whisper = from
			chat_log.append(line)
			while chat_log.size() > 200:
				chat_log.pop_front()
			chat_received.emit(line[0], line[1])
			if str(msg.get("ev", "")) == "died":
				player_died.emit(int(msg.get("pi", 0)))
		"bonus":
			bonuses = []
			for r in Wire.array(msg.get("l")):
				if r is Array and r.size() >= 3:
					bonuses.append([str(r[0]), float(r[1]), Wire.array(r[2])])
			bonuses_changed.emit()
		"perms":
			var grouped = _gather(msg)
			if grouped == null:
				return true
			perm_groups = []
			for r in grouped:
				if r is Array and r.size() >= 2:
					if not perm_groups.is_empty() and perm_groups[-1][0] == str(r[0]):
						perm_groups[-1][1].append_array(Wire.array(r[1]))
					else:
						perm_groups.append([str(r[0]), Wire.array(r[1]).duplicate()])
			perm_me = str(msg.get("me", ""))
			perms_changed.emit()
		"wfacts":
			world_facts_received.emit(msg)
		"stats":
			stats_graph = Wire.array(msg.get("gr"))
			stats_storage = Wire.array(msg.get("st"))
			stats_storage_graph = Wire.array(msg.get("sgr"))
			stats_flow = Wire.array(msg.get("ef"))
			stats_quality = str(msg.get("q", ""))
			stats_received.emit(str(msg.get("kind", "item")), int(msg.get("prec", 2)), Wire.array(msg.get("l")))
		"eq":
			var kind := str(msg.get("kind", "char"))
			grids[kind] = UiCore.get_instance().ui_parse_eq(msg)
			equipment_changed.emit(kind)
		"dead":
			var at = Vector2(int(msg["x"]), int(msg["y"])) / 256.0 if msg.has("x") else null
			died.emit(int(msg.get("left", 0)), at)
		"won":
			game_ended.emit(msg)
		"goal":
			goal_changed.emit(msg)
		"cinfo":
			character_info = msg.duplicate()
			character_info.erase("t")
			character_info.erase("k")
			character_info_changed.emit()
		"mgui":
			mod_gui_received.emit(msg)
		"mshort", "mshst":
			if ModShortcuts.handle(msg):
				mod_shortcuts_changed.emit()
		"pl":
			var rows = _gather(msg)
			if rows == null:
				return true
			players.clear()
			me_player = int(msg.get("me", 0))
			me_unit = int(msg.get("u", 0))
			for r in rows:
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
		"gf":
			if msg.has("fl"):
				var fl := Wire.array(msg["fl"])
				var at := PackedVector2Array()
				for i in range(0, fl.size() - 2, 3):
					at.append(Vector2(float(fl[i + 1]), float(fl[i + 2])) / 256.0)
				_set_flares(at, int(msg.get("si", 0)))
		"al":
			alerts.clear()
			alerts_known = true
			for a in Wire.array(msg.get("l")):
				if a is Array and a.size() >= 3:
					var ents: Array = []
					for e in Wire.array(a[2]):
						if e is Array and e.size() >= 5:
							ents.append({"position": Vector2(int(e[0]), int(e[1])) / 256.0, "si": int(e[2]), "name": str(e[3]),
								"unit": int(e[4]), "subject": (LocaleNames.localise(e[5]) if e[5] is Array else str(e[5])) if e.size() > 5 else ""})
							if e.size() > 7:  # a programmable speaker's (`custom`): its icon and whether it shows on the map
								ents[-1]["icon"] = Wire.array(e[6])
								ents[-1]["map"] = int(e[7])
					alerts.append({"kind": str(a[0]), "count": int(a[1]), "entities": ents})
			alerts_changed.emit()
		"alov":
			alert_lines = []
			for r in Wire.array(msg.get("l")):
				if r is Array and r.size() >= 7:
					alert_lines.append({"kind": str(r[0]), "si": int(r[1]), "count": int(r[2]),
						"position": Vector2(int(r[3]), int(r[4])) / 256.0, "unit": int(r[5]), "names": Wire.array(r[6]),
						"subject": (LocaleNames.localise(r[7]) if r[7] is Array else str(r[7])) if r.size() > 7 else "", "icon": Wire.array(r[8]) if r.size() > 8 else []})
			alert_lines_more = int(msg.get("m", 0))
			alert_lines_msec = Time.get_ticks_msec()
			alert_lines_changed.emit()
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
		"sigx":
			if int(msg.get("part", 1)) == 1:
				signal_groups = Wire.array(msg.get("g"))
			var rows = _gather(msg)
			if rows != null:
				signal_index = []
				for r in rows:
					if r is Array and r.size() >= 5:
						signal_index.append({"type": str(r[0]), "name": str(r[1]), "group": str(r[2]), "sub": str(r[3])})
				signal_index_changed.emit()
		"pedia" when msg.has("ev"):  # (the answer to ask_evolution: no page, and never kept with one)
			var planet_name := str(msg.get("name", ""))
			if int(evolution.get(planet_name, -1)) != int(msg["ev"]):
				evolution[planet_name] = int(msg["ev"])
				pedia_page_received.emit(str(msg.get("kind", "")), planet_name)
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
		"names":  # things whose name isn't their inner name's text (tree-02-red)
			LocaleNames.handle(msg)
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
	var out: Array
	if _ensure_nat():
		out = _nat.call("slot_dicts_from_protocol", slots, size)
	else:
		out = UiCore.get_instance().ui_slot_dicts(slots, size)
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
	var snat := _static_nat()
	if snat != null:
		return snat.call("slot_dicts_from_protocol", slots, 0)
	return UiCore.get_instance().ui_slot_dicts(slots)


## Moves the stack in slot `from_slot` (1-based) of `from_role` to `to_slot` of `to_role`, like a
## click in Factorio (merge, swap; `n` > 0 splits). Roles: main, guns, ammo, armor, trash, or the
## open machine's chest, input, output, fuel, burnt, modules, hand, belt_1, belt_2 (give its unit).
## With a unit "trash" is the building's; `own_from`, `own_to`: that side is the character's own.
func move(from_role: String, from_slot: int, to_role: String, to_slot: int, n := 0, unit := 0,
		own_from := false, own_to := false) -> void:
	var cmd := {"t": "move", "from": from_role, "fi": from_slot, "to": to_role, "ti": to_slot, "n": n}
	if unit != 0:
		cmd["u"] = unit
		if own_from and from_role == "trash":
			cmd["fc"] = 1
		if own_to and to_role == "trash":
			cmd["tc"] = 1
	Bridge.send(cmd)


## Factorio's Shift / Ctrl clicks on slot `index` of `role`: `kind` "stack", "half", "all" or
## "allhalf", to the other inventory (the open machine's with its unit, else the character's own).
## `own`: the slot is the character's (its own "trash", not the open building's).
func xfer(role: String, index: int, kind: String, unit := 0, to_trash := false, own := false) -> void:
	var cmd := {"t": "xfer", "from": role, "fi": index, "k": kind}
	if unit != 0:
		cmd["u"] = unit
		if own and role == "trash":
			cmd["fc"] = 1
	if to_trash:
		cmd["trash"] = 1
	Bridge.send(cmd)


## Filters slot `index` (1-based) of the main inventory to an item ("" clears it).
func set_slot_filter(index: int, item: String, unit := 0) -> void:
	var cmd := {"t": "inv_filter", "i": index, "item": item}
	if unit != 0:
		cmd["u"] = unit  # an open cargo wagon's or trunk's slot
	Bridge.send(cmd)


## I1: Factorio's copy-inventory-filter / paste-inventory-filter on slot `index` of `role` ("main", or
## "cargo" or "trunk" with the open wagon's or vehicle's unit): the mod keeps the copied filter (quality and all) and pastes it.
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
	if not Slot.hover_highlight:
		clear_hover_items()
		return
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


func _set_slots(slots: Array, track_highlights := false, later := false) -> void:
	_item_icons.clear()
	if _ensure_nat():
		var now_ms := Time.get_ticks_msec() if track_highlights else 0
		var res_nat: Array = _nat.call("diff_inventory_slots", main_slots, main_highlights, slots, track_highlights, now_ms)
		counts = res_nat[0]
		main_highlights.assign(res_nat[1])
		main_slots = slots
		_shown = []
		if later:
			return
		_update_craftable()
		inventory_arrived.emit()
		inventory_changed.emit()
		return
	var res: Dictionary = UiCore.get_instance().ui_diff_slots(main_slots, PackedInt32Array(main_highlights),
		slots, track_highlights, Time.get_ticks_msec())
	main_highlights.assign(res["highlights"])
	main_slots = slots
	_shown = []
	counts = res["counts"]
	if later:
		return  # the caller says inventory_arrived and queues the rest (slots_coalesce)
	_update_craftable()
	inventory_arrived.emit()
	inventory_changed.emit()


## The icons of the first stack of a blueprint, book or planner in the main inventory ([] for
## none): what the quickbar shows over it.
func icons_of(item: String) -> Array:
	if slots_refresh_lean:
		return _item_icons.get(item, [])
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
	return UiCore.get_instance().ui_refill_slot(slots, item, quality)


## The quality the bridge builds when `wanted` is asked for (building.lua pick_quality): that one
## while the slots hold the item in it, else normal, else the first by name.
static func built_quality(slots: Array, item: String, wanted: String) -> String:
	return UiCore.get_instance().ui_built_quality(slots, item, wanted)


## [main_slots with `_spent` taken off, the hand's slot after it, ...]: each build comes off the
## stack the bridge takes it from (building.lua): the hand's while it holds the item in the quality
## built, else the first stack of that quality; an emptied hand moves on to the stack the cursor
## refills from, as Factorio's does.
func _spend_from_slots() -> Array:
	if not _shown.is_empty() and int(_shown[2]) == _spent_hand and str(_shown[3]) == _spent_held and str(_shown[4]) == _spent_quality:
		return _shown
	_shown = UiCore.get_instance().ui_spend_from_slots(main_slots, _spent, _spent_hand, _spent_held, _spent_quality)
	return _shown


## A module (`iuse` "m"): clicked on a building or ghost, it goes in or is asked for (F6).
func is_module(item: String) -> bool:
	return item != "" and (item_uses.get(item, {}) as Dictionary).has("m")


## K13: whether the item is a repair tool (`iuse` "h"): held, the left button on a damaged building repairs it.
func is_repair_tool(item: String) -> bool:
	return item != "" and (item_uses.get(item, {}) as Dictionary).has("h")


## Asks for a module or remote inventory item in an entity's slots (`modreq`): within reach for
## modules the mod puts it in, otherwise (remote view, a ghost, out of reach) it creates/updates
## `item-request-proxy` `insert_plan` / `removal_plan`.
func request_module(target: Dictionary, item: String, quality := "normal", slot := 0, clear := false) -> void:
	request_slot(target, "modules", slot, item, quality, 1, clear, false)


## False, and nothing sent, when the bridge is too old for this slot.
func request_slot(target: Dictionary, role: String, slot := 0, item := "", quality := "normal",
		count := 0, clear := false, remove := false) -> bool:
	if role != "" and role != "modules" and not Bridge.role_requests:
		return false
	var cmd := target.duplicate()
	cmd["t"] = "modreq"
	if role != "" and role != "modules":
		cmd["role"] = role
	if clear:
		cmd["clr"] = 1
	elif remove:
		cmd["rm"] = 1
	else:
		cmd["item"] = item
		if quality != "normal" and quality != "":
			cmd["q"] = quality
		if count > 0 and role != "modules":
			cmd["n"] = count
	if slot > 0:
		cmd["s"] = slot
	Bridge.send(cmd)
	return true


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
	recipes_rev += 1
	_raw_cache.clear()
	_raw_by_product.clear()
	_update_groups(_group_order)
	if not groups.is_empty():  # without details, keep the mod's order
		recipes.sort_custom(_recipe_before)
	_recipes_nat_dirty = true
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
	recipes_rev += 1
	_raw_cache.clear()
	_raw_by_product.clear()
	_group_order = group_order.duplicate()
	_update_groups(_group_order)
	if not groups.is_empty():  # without details, keep the mod's order
		recipes.sort_custom(_recipe_before)
	_recipes_nat_dirty = true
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
	var out: Dictionary = UiCore.get_instance().ui_total_raw(name, recipes, given, RAW_DEPTH)
	var valid := bool(out.get("_valid", false))
	out.erase("_valid")
	if valid:
		_raw_cache[name] = out
	return out


## J16: the ingredients of one craft the character can't get: neither held nor hand-craftable from
## what it holds (through intermediates, as Factorio's recipe tooltip judges; an intermediate made
## from plates in the inventory isn't short). Taken in order from one pool, so ingredients made of
## the same plates share them. {item: how many are left for it}.
func short_ingredients(r: Dictionary) -> Dictionary:
	return UiCore.get_instance().ui_short_ingredients(r, recipes, counts, RAW_DEPTH)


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
		"products": _pairs(Wire.array(d.get("prod")), Wire.array(d.get("prod_detail"))), "conditions": SurfaceConditions.parse(d.get("sc"))}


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
	if _ensure_nat():
		if _recipes_nat_dirty:
			_recipes_nat_dirty = false
			_nat.call("set_recipes_table", recipes)
		_nat.call("recount_craftable", recipes, counts, NO_LIMIT)
		return
	UiCore.get_instance().ui_update_craftable(recipes, counts)


## `rdet` records -> set_recipe_details, with the `craftable` counts. Subgroups sort by their
## own order string first, as in Factorio's crafting grid; groups by theirs.
func _apply_recipe_details() -> void:
	var res: Dictionary = UiCore.get_instance().ui_apply_recipe_details(_rdet, _craftable, hand_categories, _group_order)
	_details.merge(res["details"], true)
	recipes = res["recipes"]
	groups = res["groups"]
	_group_order = res["group_order"]
	_raw_cache.clear()
	_raw_by_product.clear()
	_recipes_nat_dirty = true
	_update_craftable()
	recipes_changed.emit()


## Machine prototype names that can craft recipe `r` (deduplicated in category order), from
## `rdet.cm`, falling back to already-cached Factoriopedia recipe data if `cm` is empty.
func made_in(r: Dictionary) -> Array[String]:
	var pedia_made_in: Array = []
	if category_machines.is_empty():
		var rname := str(r.get("name", ""))
		var pkey := "recipe/%s" % rname
		if rname != "" and pedia_pages.has(pkey):
			pedia_made_in = Wire.array(pedia_data("recipe", rname).get("made_in"))
	var res: PackedStringArray = UiCore.get_instance().ui_made_in(Wire.array(r.get("categories")), category_machines, pedia_made_in)
	var out: Array[String] = []
	out.assign(res)
	return out


## [[type, name, amount], ...] -> [[name, amount], ...] (whole amounts shown rounded).
## [type, name, amount] entries as [name, amount], or [name, amount, [chance, lowest, highest]] with `fine` beside them.
static func _pairs(list: Array, fine: Array = []) -> Array:
	var out: Array = []
	for i in list.size():
		var x = list[i]
		if x is Array and x.size() >= 3:
			out.append([str(x[1]), float(x[2])] if i >= fine.size() else [str(x[1]), float(x[2]), fine[i]])
	return out


## `recipe`: what the clicked entry showed; the mod cancels nothing if the queue has moved under the click.
func cancel_craft(index: int, n := 1, recipe := "") -> void:
	var cmd := {"t": "cancel_craft", "i": index, "n": n}
	if recipe != "":
		cmd["r"] = recipe
	Bridge.send(cmd)


## Hand-craft n of a recipe. Shown in the queue at once when the ingredients are there (owner's
## P48); the game's next `cq` takes over.
func craft(name: String, n: int) -> void:
	var r := recipe(name)
	if not r.is_empty() and not bool(r.get("hand", true)):
		return
	if forbids_recipe(name, true):
		return
	Bridge.send({"t": "craft", "recipe": name, "n": n})
	_predict_craft(name, n)


## How many of `n` crafts the inventory has the direct ingredients for, counting what crafts already
## shown but not yet seen by the game will take. A craft needing intermediates waits for the game:
## only the game knows what it queues in front of it.
func _craftable_now(r: Dictionary, n: int) -> int:
	return UiCore.get_instance().ui_craftable_now(r, n, _pending_crafts, recipes, counts)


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
	var kept: Array = UiCore.get_instance().ui_expire_predicted_crafts(_pending_crafts, _server_queue,
		Time.get_ticks_msec(), _last_cq_tick, PREDICTED_CRAFT_TICKS, PREDICTED_CRAFT_MS)
	if kept.size() != _pending_crafts.size():
		_pending_crafts = kept
		_show_craft_queue()


func _show_craft_queue() -> void:
	var res: Array = UiCore.get_instance().ui_build_craft_queue(_server_queue, _pending_crafts)
	craft_queue = res[0]
	craft_queue_size = int(res[1])
	queue_changed.emit()


# --- quickbar --------------------------------------------------------------------------------

## The quality pinned in slot index (0-9) of quickbar page p, "" for none.
func quickbar_quality(p: int, index: int) -> String:
	if not server_quickbar:
		return ""
	return str(quickbar_quals.get((p - 1) * QUICKBAR_SLOTS + index + 1, ""))


## The builds' count of a pin: of its quality alone when it names one.
func shown_pin_count(item: String, quality: String) -> int:
	if quality == "":
		return shown_count_of(item)
	var n := 0
	for s in shown_main_slots():
		if s is Dictionary and str(s.get("item", "")) == item and str(s.get("quality", "normal")) == quality:
			n += int(s.get("count", 0))
	return n


## Asks the mod to clear the other slots pinning the item in this quality (each quality has its own, as in Factorio).
func _unpin_others(item: String, quality: String) -> void:
	for i in _server_quickbar.size():
		var had := str(quickbar_quals.get(i + 1, ""))
		var same := (had if had != "" else "normal") == (quality if quality != "" else "normal")
		if str(_server_quickbar[i]) == item and same:
			Bridge.send({"t": "qb_set", "i": i + 1, "item": ""})


func _send_pin(slot: int, item: String, quality: String) -> void:
	var cmd := {"t": "qb_set", "i": slot, "item": item}
	if quality != "" and item != "":
		cmd["q"] = quality
	Bridge.send(cmd)


func pin(index: int, item: String, quality := "") -> void:
	if index < 0 or index >= QUICKBAR_SLOTS:
		return
	if server_quickbar:  # the mod keeps it: ask, and redraw when its `qb` comes back
		_unpin_others(item, quality)
		_send_pin((quickbar_page - 1) * QUICKBAR_SLOTS + index + 1, item, quality)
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
func pin_on_page(p: int, index: int, item: String, quality := "") -> void:
	if not server_quickbar or index < 0 or index >= QUICKBAR_SLOTS:
		return
	if item != "":
		_unpin_others(item, quality)
	_send_pin((p - 1) * QUICKBAR_SLOTS + index + 1, item, quality)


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
	return UiCore.get_instance().ui_same_record(a, b)


## `qb`'s `rec` list as quickbar_recs.
static func _recs_of(list: Variant) -> Dictionary:
	return UiCore.get_instance().ui_recs_of(list)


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
	var cfg := SafeFile.read_cfg(save_path, "your quickbar")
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
	SafeFile.write_cfg(save_path, cfg, "your quickbar")


# --- equipment grids -------------------------------------------------------------------------

## The grid of `kind` ("char" or "veh"), as `grids` has it.
func grid(kind: String) -> Dictionary:
	return grids.get(kind, {})


## The equipment covering a cell of a grid, or {}.
func equipment_at(kind: String, cell: Vector2i) -> Dictionary:
	return UiCore.get_instance().ui_equipment_at(grid(kind).get("equipment", []), cell)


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


func _set_flares(at: PackedVector2Array, si: int) -> void:
	if at != flares or si != flares_si:
		flares = at
		flares_si = si
		flares_changed.emit()


## The flares to mark on the map of surface `si` (tiles).
func flares_on(si: int) -> PackedVector2Array:
	return flares if map_flares and si > 0 and si == flares_si else PackedVector2Array()


## The other players to draw on the map of surface `si`: [[position (tiles), heading, colour,
## name], ...], in the colour and with the name the players list (`pl`) gives them.
func others_on(si: int) -> Array:
	if not map_players or si == 0 or si != other_players_si:
		return []
	return UiCore.get_instance().ui_others_on(other_players, players, me_player)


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
	Bridge.set_alt_contents(on, not Switches.has("--alt-toggle-fast=off"))


## A line in the game's chat, to the player's own force; `to`: "*" everybody, else one player. An older bridge says
## every line to everybody: a shout is one all the same, and a whisper isn't sent there.
func say(text: String, to := "") -> void:
	if text.strip_edges() == "" or (to not in ["", "*"] and not can_whisper()):
		return
	var msg := {"t": "chat", "text": text}
	if to != "" and Bridge.chat_to:
		msg["to"] = to
	Bridge.send(msg)


func can_whisper() -> bool:
	return Bridge.chat_to


func _is_player(named: String) -> bool:
	return players.any(func(p: Dictionary) -> bool: return str(p["name"]) == named)


## The name of the player this client plays ("": the bridge's own character).
func my_name() -> String:
	for p: Dictionary in players:
		if me_player != 0 and int(p["index"]) == me_player:
			return str(p["name"])
	return ""


func request_alert_lines() -> void:
	Bridge.send({"t": "alov"})


func request_bonuses() -> void:
	Bridge.send({"t": "bonuses"})


func request_perms() -> void:
	Bridge.send({"t": "perms"})


## Answered by world_facts_received; `mods`: the mods too. A bridge from before it doesn't answer.
func request_world_facts(mods: bool) -> void:
	Bridge.send({"t": "wfacts", "m": 1} if mods else {"t": "wfacts"})


## Statistics: kind "item", "fluid", "kill", "build", "pollution", or "electric" with a pole's
## identity in `target` ({u, p, x, y}); prec 1-8 is Factorio's time scale (5 s, 1 min, 10 min, 1 h,
## 10 h, 50 h, 250 h, 1000 h); `si` a surface index (0: all, -1: the character's); `graph` the names
## to draw lines for ([] the busiest, null none). The answer arrives as stats_received, with
## stats_graph set.
func request_stats(kind: String, prec: int, target := {}, si := -1, graph = null, quality := "", storage_graph = null) -> void:
	var cmd := {"t": "stats", "kind": kind, "prec": prec}
	cmd.merge(target)
	if si >= 0:
		cmd["si"] = si
	if quality != "":
		cmd["q"] = quality
	if graph is Array:
		cmd["g"] = graph
	if storage_graph is Array:
		cmd["sg"] = storage_graph
	Bridge.send(cmd)


# --- Factoriopedia and the logistic networks window ------------------------------------------------

## Asks for Factoriopedia's index (once, unless `again`); pedia_index_changed says it arrived.
func request_pedia_index(again := false) -> void:
	var now := Time.get_ticks_msec()
	if (not pedia_index.is_empty() and not again) or now - _pedia_index_asked < 3000:
		return
	_pedia_index_asked = now
	Bridge.send({"t": "pedia_index"})


## Asks for the signal chooser's index, once a connection; signal_index_changed says it arrived.
func request_signal_index() -> void:
	var now := Time.get_ticks_msec()
	if not signal_index.is_empty() or now - _signal_index_asked < 3000:
		return
	_signal_index_asked = now
	Bridge.send({"t": "sig_index"})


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


## The evolution factor on a planet as the bridge last said it, in 1/10000 (-1 or none: not known). It moves on in play, so
## it isn't part of the planet's page, which is kept, on the disk too: the page asks for it as long as it is open.
var evolution := {}
var _pedia_version := 0  # the bridge's `pv`: 0 for one that would answer with the whole page


func ask_evolution(planet_name: String) -> void:
	if _pedia_version > 0:
		Bridge.send({"t": "pedia", "kind": "planet", "name": planet_name, "live": 1})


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


## A bridge's welcome (main.gd): what belongs to its game alone. The names things carry themselves are forgotten unless
## it is the same save and bridge again; the bridge sends its own after this (`names`), one before it none.
func new_welcome(msg: Dictionary, same_save: bool) -> void:
	alert_lines_msec = 0  # (another game's overview)
	evolution.clear()
	# (Another world: the surface the last one's map looked at, with its tags, charts and trains, is not one of this one's.)
	if not same_save:
		map_si = 0
		map_surfaces.clear()
		_clear_surface_map_state()
		tags_changed.emit()
		map_surfaces_changed.emit()
		map_trains_changed.emit()
	_pedia_version = int(msg.get("pv", 0))
	var key := PediaCache.key_of(msg)
	if not same_save or key != _pedia_fp:
		LocaleNames.forget_names()
	set_pedia_fingerprint(key)


## Associates Factoriopedia with mod-graphics fingerprint `fp`, loading cached static pages or
## clearing force-dependent pages (`recipe`, `technology`) on reconnect within the same modpack.
func set_pedia_fingerprint(fp: String) -> void:
	# Asked for again by the next signal chooser: the bridge may be another one.
	signal_index = []
	signal_groups = []
	_signal_index_asked = -100000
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
func ping(at: Vector2, si := -1) -> void:
	var psi := shown_surface() if si < 0 else si
	pings.append([at, Time.get_ticks_msec(), psi])
	while pings.size() > 8:
		pings.pop_front()
	pinged.emit()


## The pings still showing on surface `si` (0 = any): [[position, 0..1 of their time gone], ...].
func live_pings(si := 0) -> Array:
	var now := Time.get_ticks_msec()
	var out: Array = []
	for p in pings:
		if si > 0 and p.size() >= 3 and int(p[2]) > 0 and int(p[2]) != si:
			continue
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
## them, and its stack size (0: the most it can). Leave out (null / -1) what doesn't change. With the filters their
## qualities ("" any) and comparisons by slot.
func set_inserter(unit: int, filters = null, mode := "", use := -1, stack := -1, spoil := "", qualities = null,
		comparators = null) -> void:
	var cmd := {"t": "set_inserter", "u": unit}
	if spoil != "":
		cmd["sp"] = spoil
	if filters is Array:
		cmd["f"] = filters
	if qualities is Array and comparators is Array:
		cmd["q"] = qualities
		cmd["qc"] = comparators
	if mode != "":
		cmd["m"] = mode
	if use >= 0:
		cmd["use"] = use
	if stack >= 0:
		cmd["st"] = stack
	invalidate_hover_info(unit)
	Bridge.send(cmd)


## A splitter's input and output priority ("left", "none", "right"; "" unchanged) and filter (null
## unchanged, "" none), with its quality and comparison.
func set_splitter(unit: int, input := "", output := "", filter = null, quality := "", comparator := "") -> void:
	var cmd := {"t": "set_splitter", "u": unit}
	if input != "":
		cmd["i"] = input
	if output != "":
		cmd["o"] = output
	if filter is String:
		cmd["f"] = filter
		if quality != "":
			cmd["q"] = quality
			cmd["qc"] = comparator
	invalidate_hover_info(unit)
	Bridge.send(cmd)


## A loader's filter slot ({"i", "f", "q"?}) or its mode ({"m"}).
func set_loader(unit: int, change: Dictionary) -> void:
	_set_entity("set_loader", unit, change)


## A map editor entity's settings: "inf", "rm" (infinity chest), "ipf" (infinity pipe), "link" (linked chest), "prod",
## "use", "buf" (electric energy interface), as docs/PROTOCOL.md `set_editor_entity`.
func set_editor_entity(unit: int, change: Dictionary) -> void:
	_set_entity("set_editor_entity", unit, change)


func _set_entity(command: String, unit: int, change: Dictionary) -> void:
	var cmd := {"t": command, "u": unit}
	cmd.merge(change)
	invalidate_hover_info(unit)
	Bridge.send(cmd)


## A chest's limit bar: how many slots machines may use.
func set_bar(unit: int, n: int) -> void:
	invalidate_hover_info(unit)
	Bridge.send({"t": "set_bar", "u": unit, "n": n})


func set_switch(unit: int, on: bool) -> void:
	invalidate_hover_info(unit)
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
	invalidate_hover_info(unit)
	Bridge.send({"t": "set_pump", "u": unit, "f": fluid})


## A turret's priority targets (entity names; null unchanged) and whether it ignores the rest
## (0/1; -1 unchanged).
func set_targets(unit: int, targets = null, ignore := -1) -> void:
	var cmd := {"t": "set_targets", "u": unit}
	if targets is Array:
		cmd["l"] = targets
	if ignore >= 0:
		cmd["ign"] = ignore
	invalidate_hover_info(unit)
	Bridge.send(cmd)


## The open entity's circuit or logistic connection settings ({field: value}, gui.cc's fields).
func set_circuit(unit: int, fields: Dictionary) -> void:
	invalidate_hover_info(unit)
	Bridge.send({"t": "set_cc", "u": unit, "f": fields})


## A red ("r"), green ("g") or copper ("w") wire between two entities, or off again if it is there.
## Each end is {u, p, x, y, mx, my}: the entity and where it was clicked (a combinator's side).
func wire(kind: String, from: Dictionary, to: Dictionary) -> void:
	Bridge.send({"t": "wire", "k": kind, "a": from, "b": to})


## Removes every copper cable of a pole ({u, p, x, y}), or its circuit wires when it has none.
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
	return SurfaceConditions.build_reason(r, planet.get("props", {}))


## A recipe's surface conditions, [[property, min, max], ...]; [] for none, or from a bridge that sends none.
func conditions_of(recipe_name: String) -> Array:
	return recipe_conditions.get(recipe_name, [])


## The surface properties a recipe is judged by: the character's surface `by_hand`, else the one on show, where an open
## machine stands. Empty where Factorio checks none.
func craft_props(by_hand: bool) -> Dictionary:
	return hand_props if by_hand else machine_props


## Whether this recipe's surface forbids it: cheaper than the reason, for every slot of a grid.
func forbids_recipe(recipe_name: String, by_hand: bool) -> bool:
	var conditions := conditions_of(recipe_name)
	return not conditions.is_empty() and not SurfaceConditions.failed(conditions, craft_props(by_hand)).is_empty()


## Why this recipe can't be crafted (by hand, or in the open machine) on its surface, or "".
func cant_craft_reason(recipe_name: String, by_hand: bool) -> String:
	var conditions := conditions_of(recipe_name)
	return "" if conditions.is_empty() else SurfaceConditions.recipe_reason(recipe_name, conditions, craft_props(by_hand))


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
	return UiCore.get_instance().ui_parse_requests(v)


static func _request_list(requests: Array) -> Array:
	return UiCore.get_instance().ui_pack_request_list(requests)


# --- trains ----------------------------------------------------------------------------------
# On the open screen's entity (a locomotive or wagon: its train; or a train stop), as `gui.tr`
# and `gui.stop` show them.

## The train's schedule records, in the shape `gui.tr.sched.records` has ({station or rail [x, y],
## wait_conditions [{type, compare_type, ticks...}], temporary...}).
func set_schedule(unit: int, records: Array) -> void:
	Bridge.send({"t": "set_schedule", "u": unit, "records": records})


## Sends the train to its schedule's record i (1-based).
## The player's Go. `keep`: only the stop it was heading for anyway, at its new place after a change to the
## schedule: a manual train stays manual (bridge 0.3.4; an older one takes it as Go).
func train_go(unit: int, i: int, keep := false) -> void:
	var msg := {"t": "train_go", "u": unit, "i": i}
	if keep:
		msg["keep"] = 1
	Bridge.send(msg)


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
	var si := shown_surface()
	if si > 0:
		cmd["si"] = si
	# h: the stamps of the pictures held in the area at equal or finer resolution than requested.
	var stamps: Dictionary = map_stamps.get(shown_surface(), {})
	var res_map: Dictionary = map_stamp_res.get(shown_surface(), {})
	if not stamps.is_empty():
		var h: Array = []
		for y in range(from_chunk.y, to_chunk.y + 1):
			for x in range(from_chunk.x, to_chunk.x + 1):
				var c := Vector2i(x, y)
				var st = stamps.get(c)
				var cached_res := int(res_map.get(c, 0))
				if st != null and (cached_res <= 0 or cached_res <= tiles_per_pixel):
					h.append([x, y, st])
		if not h.is_empty():
			cmd["h"] = h
	Bridge.send(cmd)


func mark_resources_dirty(si: int) -> void:
	_map_resources_dirty[si] = true
	map_resources_changed.emit()


func get_map_resource_patches(si := -1) -> Array:
	if si < 0:
		si = shown_surface()
	if bool(_map_resources_dirty.get(si, false)):
		_rebuild_resource_patches(si)
	return map_resource_patches.get(si, [])


func _rebuild_resource_patches(si: int) -> void:
	_map_resources_dirty.erase(si)
	var by_chunk: Dictionary = map_resource_cells.get(si, {})
	if by_chunk.is_empty():
		map_resource_patches.erase(si)
		return
	var by_name: Dictionary = {}
	for chunk_v in by_chunk:
		var list_v: Variant = by_chunk[chunk_v]
		if not (list_v is Array):
			continue
		var list: Array = list_v
		for row_v in list:
			if not (row_v is Array):
				continue
			var row: Array = row_v
			if row.size() < 8:
				continue
			var rname := str(row[0])
			var cell := Vector2i(int(row[1]), int(row[2]))
			var a := int(row[3])
			var c := int(row[4])
			var sr := maxi(1, int(row[5]))
			var fx := float(row[6])
			var fy := float(row[7])
			var has_y := row.size() >= 9
			var yv := int(row[8]) if has_y else 0
			var name_cells: Dictionary = by_name.get(rname, {})
			if name_cells.has(cell):
				var prev: Array = name_cells[cell]
				prev[0] = int(prev[0]) + a
				prev[1] = int(prev[1]) + c
				prev[2] = maxi(int(prev[2]), sr)
				prev[3] = float(prev[3]) + fx * c
				prev[4] = float(prev[4]) + fy * c
				if has_y:
					prev[5] = true
					prev[6] = int(prev[6]) + yv
			else:
				name_cells[cell] = [a, c, sr, fx * c, fy * c, has_y, yv]
			by_name[rname] = name_cells
	var out: Array = []
	for rname_v in by_name:
		var rname := str(rname_v)
		var cells: Dictionary = by_name[rname]
		var seen: Dictionary = {}
		for start_v in cells:
			var start: Vector2i = start_v
			if seen.has(start):
				continue
			seen[start] = true
			var stack: Array = [start]
			var total_a := 0
			var total_c := 0
			var total_wx := 0.0
			var total_wy := 0.0
			var has_y := false
			var total_y := 0
			var p_cells: Array = []
			while not stack.is_empty():
				var cur: Vector2i = stack.pop_back()
				p_cells.append(cur)
				var entry: Array = cells[cur]
				total_a += int(entry[0])
				total_c += int(entry[1])
				total_wx += float(entry[3])
				total_wy += float(entry[4])
				if bool(entry[5]):
					has_y = true
					total_y += int(entry[6])
				var span := maxi(1, ceili(float(entry[2]) / 8.0))
				for dy in range(-span, span + 1):
					for dx in range(-span, span + 1):
						var nxt := Vector2i(cur.x + dx, cur.y + dy)
						if cells.has(nxt) and not seen.has(nxt):
							seen[nxt] = true
							stack.append(nxt)
			if total_c > 0:
				var at := Vector2(total_wx / (256.0 * total_c), total_wy / (256.0 * total_c))
				var patch: Dictionary = {
					"n": rname,
					"at": at,
					"a": total_a,
					"c": total_c,
					"cells": p_cells,
				}
				if has_y:
					patch["y"] = total_y
				out.append(patch)
	var by_amount := func(p1: Dictionary, p2: Dictionary) -> bool:
		var w1 := int(p1.get("y", p1.get("a", 0)))
		var w2 := int(p2.get("y", p2.get("a", 0)))
		if w1 != w2:
			return w1 > w2
		return str(p1["n"]) < str(p2["n"])
	out.sort_custom(by_amount)
	map_resource_patches[si] = out


## The chunk is charted: its picture came, or is held from before.
func chart_known(chunk: Vector2i) -> bool:
	return map_charts.get(chunk) != null or map_kept.has(chunk)


func _clear_surface_map_state() -> void:
	map_charts.clear()
	map_pollution.clear()
	map_overlays.clear()
	map_tags.clear()
	map_trains = PackedInt32Array()
	map_train_protos = PackedInt32Array()
	map_vehicles = PackedInt32Array()
	_map_train_parts.clear()
	_map_train_proto_parts.clear()
	_map_trains_asked = -1000000
	map_coverage.clear()
	map_coverage_known = false
	map_coverage_all = false
	map_patch = {}
	_patch_q += 1
	train_path = {}
	stop_paths = {}
	map_patch_changed.emit()
	train_paths_changed.emit()


## A welcome: the bridge's list of mods' shortcuts comes after it (none from an older one).
func forget_mod_shortcuts() -> void:
	ModShortcuts.clear()
	mod_shortcuts_changed.emit()


## The surface the map shows: `si` from map_surfaces, or 0 for the character's.
func set_map_surface(si: int) -> void:
	if si == character_si:
		si = 0
	if si == map_si:
		return
	map_si = si
	_clear_surface_map_state()
	tags_changed.emit()
	map_surfaces_changed.emit()
	map_trains_changed.emit()


## `me` `csi`: the character is on surface `si` while another is watched (no `surface` says so). The map stays
## on the one watched.
func character_moved(si: int) -> void:
	if si == character_si:
		return
	character_si = si
	_set_flares(PackedVector2Array(), si)
	invalidate_hover_info(0)
	map_surfaces_changed.emit()


## The character is on surface `si` now (welcome, surface): the map shows it unless the character stayed on the same surface while viewing another.
func set_character_surface(si: int) -> void:
	var prev := shown_surface()
	var same := character_si > 0 and si == character_si
	character_si = si
	_set_flares(PackedVector2Array(), si)  # (a bridge with any says so again)
	if not same or map_si == si:
		map_si = 0
	if prev > 0 and shown_surface() != prev:
		_clear_surface_map_state()
		tags_changed.emit()
		map_trains_changed.emit()
	# Joined (perhaps another game) or moved: the roboports are listed again when next needed.
	if not same:
		invalidate_hover_info(0)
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
	var cov: Dictionary = UiCore.get_instance().ui_roboport_chunks(l)
	_roboports[si] = {"l": l, "at": cov["at"], "chunks": cov["chunks"]}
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
	var si := shown_surface()
	if si > 0:
		cmd["si"] = si
	Bridge.send(cmd)


## Whether radars, roboports' construction areas (H13) or the character (at `character_at` on the
## character's surface) see this chunk. Until the mod has said where its radars are, everything
## counts as seen.
func chunk_covered(chunk: Vector2i, character_at: Vector2) -> bool:
	var robo_chunks: Dictionary = _roboports.get(shown_surface(), {}).get("chunks", {})
	return UiCore.get_instance().ui_chunk_covered(chunk, character_at, map_si, map_coverage_known,
		map_coverage_all, map_coverage, robo_chunks)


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
	if not msg.has("si"):
		return true
	var cur := shown_surface()
	if cur <= 0:
		return false
	return int(msg.get("si")) == cur


## A tag at a map position (tiles), with an optional icon (a signal: type "item", "fluid",
## "virtual"... and its name).
## The borders of territories given as flat chunk lists ([x1, y1, x2, y2, ...] each): every side of
## a territory's chunk whose neighbour isn't in the same territory, as a segment in tiles.
static func territory_borders(territories: Array) -> PackedVector2Array:
	return UiCore.get_instance().ui_territory_borders(territories)


func _parse_hinfo_msg(msg: Dictionary) -> Dictionary:
	var info := {"u": int(msg.get("u", 0)), "m": []}
	# L11: a pipe's pipeline extent and limit, and whether it is overextended; L6: a resource's amount.
	if msg.get("pl") is Array and (msg["pl"] as Array).size() >= 2:
		info["pl"] = [int(msg["pl"][0]), int(msg["pl"][1])]
	if msg.has("ox"):
		info["ox"] = 1
	if msg.get("fseg") is Array and (msg["fseg"] as Array).size() >= 3:
		var raw_fseg: Array = msg["fseg"]
		info["fseg"] = [str(raw_fseg[0]), int(raw_fseg[1]), int(raw_fseg[2]),
			int(raw_fseg[3]) if raw_fseg.size() >= 4 else 15]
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
	for k in ["pr", "ps", "bn", "cs", "ms", "finished", "hp", "maxhp", "rawq", "pollution", "kills", "dr", "nb", "pflow", "lc_id", "tc"]:
		if msg.has(k):
			info[k] = int(msg[k])
	if msg.get("pw") is Dictionary:
		var pw := {}
		var raw_pw: Dictionary = msg["pw"]
		for k in ["out", "max", "e", "b", "in", "sol"]:
			if raw_pw.has(k):
				pw[k] = float(raw_pw[k])
		if not pw.is_empty():
			info["pw"] = pw
	if msg.get("temp") is Array and (msg["temp"] as Array).size() >= 2:
		var raw_temp: Array = msg["temp"]
		if raw_temp.size() >= 3:
			info["temp"] = [int(raw_temp[0]), int(raw_temp[1]), int(raw_temp[2])]
		else:
			info["temp"] = [int(raw_temp[0]), int(raw_temp[1])]
	if msg.get("held") is Array and (msg["held"] as Array).size() >= 2:
		var raw_held: Array = msg["held"]
		if str(raw_held[0]) != "" and int(raw_held[1]) > 0:
			info["held"] = [str(raw_held[0]), int(raw_held[1]), str(raw_held[2]) if raw_held.size() >= 3 else "normal"]
	for k in ["reason", "last"]:
		if msg.get(k) is String and msg[k] != "":
			info[k] = str(msg[k])
	if msg.get("st") in ["working", "idle", "power", "full"]:
		info["st"] = str(msg["st"])
	# J15: a crafter's ingredients and products a second, {i, o}: [[type, name, thousandths], ...]
	if msg.get("io") is Dictionary:
		var io := {}
		for k in ["i", "o"]:
			var rows: Array = []
			for r in Wire.array(msg["io"].get(k)):
				if r is Array and r.size() >= 3:
					rows.append([str(r[0]), str(r[1]), int(r[2])] if r.size() < 4 else [str(r[0]), str(r[1]), int(r[2]), float(r[3])])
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
					if bd.get("role") in ["input", "output"]:
						fl.back()["role"] = str(bd["role"])
		if not fl.is_empty():
			info["fl"] = fl
	if msg.get("ln") is Dictionary:
		info["ln"] = (msg["ln"] as Dictionary).duplicate(true)
	for k in ["recq", "pf", "hi", "bay", "lt", "sig", "lbl"]:
		if msg.get(k) is String and (msg[k] != "" or k == "bay"):
			info[k] = str(msg[k])
	for k in ["rk", "md", "ag", "ac", "en", "ins", "ts", "plat", "rad", "tur", "mine", "cb", "lp", "sw", "dp", "spk"]:
		if msg.get(k) is Dictionary:
			info[k] = (msg[k] as Dictionary).duplicate(true)
	for k in ["ip", "la", "slots", "ug"]:
		if msg.get(k) is Array:
			info[k] = (msg[k] as Array).duplicate(true)
	info["at"] = Time.get_ticks_msec()
	return info


func invalidate_hover_info(unit := 0) -> void:
	if unit == 0:
		_hinfo_cache.clear()
		_hinfo_cache_q.clear()
		_hinfo_cache_sig.clear()
		_hinfo_cache_order.clear()
		_hinfo_burst_times.clear()
		return
	_hinfo_cache.erase(unit)
	_hinfo_cache_q.erase(unit)
	_hinfo_cache_sig.erase(unit)
	if _hinfo_unit == unit:
		_hinfo_unit = 0


func _store_hinfo_cache(unit: int, q: int, info: Dictionary) -> void:
	if not hover_cache or unit == 0:
		return
	if _hinfo_cache_q.has(unit) and q > 0 and q < int(_hinfo_cache_q[unit]):
		return
	if not _hinfo_cache.has(unit):
		_hinfo_cache_order.append(unit)
	_hinfo_cache[unit] = info
	_hinfo_cache_q[unit] = maxi(q, int(_hinfo_cache_q.get(unit, 0)))
	while _hinfo_cache.size() > HINFO_CACHE_MAX and not _hinfo_cache_order.is_empty():
		var oldest: int = _hinfo_cache_order.pop_front()
		if not _hinfo_cache.has(oldest):
			continue
		_hinfo_cache.erase(oldest)
		_hinfo_cache_q.erase(oldest)
		_hinfo_cache_sig.erase(oldest)


func _hinfo_ups_mult() -> int:
	if not hover_cache:
		return 1
	var mult: int = clampi(1 + maxi(0, int(Bridge.update_rate)), 1, 4)
	if Bridge.work_budget is Dictionary and (int(Bridge.work_budget.get("over", 0)) >= 5
			or (Bridge.work_budget.has("b") and int(Bridge.work_budget.get("b", 300)) <= 120)):
		mult = maxi(mult, 2)
	return mult


## Asks the mod about the machine or beacon under the mouse (G12): serves a cached entry instantly
## when available, refreshes in the background when stale (stale-while-revalidate), paces sweeps
## and running hovers, and widens TTLs when bridge UPS pressure rises.
func ask_hover_info(unit: int, proto_id: int, fixed: Vector2i) -> void:
	ask_hover_info_ex(unit, proto_id, fixed, false, 0)


func ask_hover_info_ex(unit: int, proto_id: int, fixed: Vector2i, running := false, extra_sig := 0) -> void:
	var now := Time.get_ticks_msec()
	var ups_mult := _hinfo_ups_mult()
	var fresh_ms: int = (HINFO_RUN_FRESH_MSEC if running else HINFO_FRESH_MSEC) * ups_mult
	if hover_cache and unit != 0 and _hinfo_cache.has(unit):
		if extra_sig != 0 and _hinfo_cache_sig.has(unit) and int(_hinfo_cache_sig[unit]) != extra_sig:
			_hinfo_cache.erase(unit)
			_hinfo_cache_q.erase(unit)
			_hinfo_cache_sig.erase(unit)
			if _hinfo_unit == unit:
				_hinfo_unit = 0
		else:
			var cached: Dictionary = _hinfo_cache[unit]
			var age: int = now - int(cached.get("at", -1000000))
			if age <= HINFO_CACHE_MAX_AGE_MSEC:
				if extra_sig != 0 and not _hinfo_cache_sig.has(unit):
					_hinfo_cache_sig[unit] = extra_sig
				var bumped_q := false
				if int(hover_info.get("u", 0)) != unit:
					hover_info = cached
					hinfo_cache_hits += 1
					if unit != _hinfo_unit and _hinfo_pending:
						_hinfo_q += 1
						bumped_q = true
				if age < fresh_ms:
					if unit != _hinfo_unit:
						_hinfo_unit = unit
						if not bumped_q:
							_hinfo_q += 1
					return
	var have_answer := int(hover_info.get("u", 0)) == unit
	if unit == _hinfo_unit and now - _hinfo_msec < (fresh_ms if have_answer else HINFO_RETRY_MSEC):
		return
	if unit != _hinfo_unit:
		if int(hover_info.get("u", 0)) != unit:
			hover_info = {}
		if _hinfo_pending and now - _hinfo_sent_msec < HINFO_PENDING_MSEC:
			return
		if hover_cache:
			if running and now - _hinfo_sent_msec < HINFO_RUN_MIN_MSEC * ups_mult:
				return
			if ups_mult > 1:
				var keep_from := now - HINFO_SWEEP_WINDOW_MSEC
				while not _hinfo_burst_times.is_empty() and _hinfo_burst_times[0] < keep_from:
					_hinfo_burst_times.pop_front()
				if _hinfo_burst_times.size() >= HINFO_SWEEP_BURST and now - _hinfo_sent_msec < HINFO_SWEEP_PACE_MSEC * ups_mult:
					return
				_hinfo_burst_times.append(now)
	if extra_sig != 0 and hover_cache:
		_hinfo_cache_sig[unit] = extra_sig
	_hinfo_unit = unit
	_hinfo_msec = now
	_hinfo_sent_msec = now
	_hinfo_pending = true
	_hinfo_q += 1
	_hinfo_sent_q = _hinfo_q
	hinfo_requests_sent += 1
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
	return UiCore.get_instance().ui_patch_has(patch, tile)


func unghost(position: Vector2) -> int:
	_unghost_q += 1
	var cmd := {"t": "unghost", "q": _unghost_q, "x": roundi(position.x * 256), "y": roundi(position.y * 256)}
	if map_si > 0:
		cmd["si"] = map_si
	Bridge.send(cmd)
	return _unghost_q


## A click or hover on the map: asks the mod which building, train or vehicle is under `position` (tiles) on the
## map's surface, within `radius` tiles; `picked` carries the answer. Returns the request's id.
func pick(position: Vector2, radius: float, map_only := false) -> int:
	_pick_q += 1
	var cmd := {"t": "pick", "q": _pick_q, "x": roundi(position.x * 256), "y": roundi(position.y * 256),
		"r": roundi(radius * 256)}
	if map_only:
		cmd["map"] = 1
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


## The queue as the bridge counts it: the research in progress first (the mock's `q` leaves it out), an infinite
## technology as often as it is queued.
func queue_order() -> Array:
	var order: Array = research_queue.map(func(q: Variant) -> String: return str(q))
	if research != "" and (order.is_empty() or order[0] != research):
		order.push_front(research)
	return order


## Moves a queued technology to place `to` (1: researched now), here at once; the next `rs` is what became of it.
func move_research(technology: String, to: int) -> void:
	var order := queue_order()
	var from := order.find(technology)
	if from < 0 or to < 1 or to > order.size() or from == to - 1:
		return
	Bridge.send({"t": "research_move", "name": technology, "to": to})
	order.remove_at(from)
	order.insert(to - 1, technology)
	if research != "" and str(order[0]) != research:
		research = str(order[0])
		research_progress = float((techs.get(research, {}) as Dictionary).get("saved", 0.0))
	research_queue = order
	research_changed.emit()


## A multi-part list (rdet, techs) once its last part is in, else null.
func _gather(msg: Dictionary) -> Variant:
	return ListJoin.take(_parts, str(msg.get("t", "")), msg)


## A chart's n x n picture from its palette and pixels (palette indices), black where an index
## has no colour. Filled as bytes: a pixel at a time with set_pixel, the map's pages cost 1-2 ms a
## chunk to read while walking on a big base.
static func chart_image(n: int, pal: Array, px: Array) -> Image:
	return MessageDecode.chart_image(n, pal, px)


## The world was emptied and planet_looks.gd with it: each cell counts as new when it is told of again (every 4 s).
func forget_frozen() -> void:
	frozen.clear()
	_frozen_cells.clear()


## `fz` of one cell: what was said of it before no longer counts. Returns the units that froze or thawed.
func _frozen_cell(cell: Vector2i, units: Array) -> Array:
	var moved: Array = []
	var now := {}
	for u in units:
		now[int(u)] = true
		if not frozen.has(int(u)):
			frozen[int(u)] = true
			moved.append(int(u))
	for u in _frozen_cells.get(cell, {}):
		if not now.has(u) and frozen.erase(u):
			moved.append(u)
	if now.is_empty():
		_frozen_cells.erase(cell)
	else:
		_frozen_cells[cell] = now
	return moved


## Kept for external callers (mod_gui.gd).
static func _array(v) -> Array:
	return Wire.array(v)
