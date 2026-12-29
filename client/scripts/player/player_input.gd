extends Node
## Keyboard and mouse to bridge commands: walking, driving, mining, picking up, building,
## rotating, opening machine screens, shooting, and the rest of Factorio's world controls. Also
## draws Factorio's marks on the hovered entity (cursor_overlay.gd: selection corners, inserter,
## drill, fluid and roboport marks), the held item's entity as a translucent model where it would
## go (red where it can't: none left, out of reach, something in the way) with its marks, the box
## dragged with a planner or the copy tools, and the clipboard's ghosts while pasting.
##
## Keys are InputMap actions (controls.gd, rebindable in Settings). The mouse, as in Factorio:
##   left: build the held item (drag: along the way), open a machine, use a planner or tool
##   Shift+left: build a ghost of the held item; with nothing held, paste the copied settings
##   Ctrl+left / Ctrl+right: fast transfer: put the held stack (half) into the entity under the
##       mouse (a belt: onto its lanes), or with nothing held take its output (half); held down,
##       each entity the mouse crosses gets the same (Shift+left's paste too)
##   right: mine; Shift+right: copy the entity's settings
## and the keys: Q pipette (over an entity: hold its item in its quality, also instead of something
## else held, or its ghost if there are none; over a window's slot: that item) or clear the cursor; Z drop one held item (into the entity under the mouse, onto a belt,
## or on the ground); R / Shift+R rotate; H / V flip what is being built (or the entity under the
## mouse); Alt Alt-mode; Ctrl+C / Ctrl+X copy or cut an area (drag), Ctrl+V paste it; Ctrl+Z /
## Ctrl+Y undo and redo (this client's own building and mining, and what the mod remembers:
## blueprints placed, planner marks, pasted settings, rotations, wires, tiles; one more than a minute
## old asks first, as Factorio 2.0 does, undo_confirm.gd); Alt+B / Alt+D / Alt+U blueprint,
## deconstruction and upgrade tools; Alt+L personal logistic requests on or off. With a planner
## held, dragging draws Factorio's selection box in its colour and marks what it will take
## (Shift: cancel; an upgrade planner's right-drag downgrades). A held blueprint (a book: its active
## page) is placed when the button goes down, as in Factorio: a click places what can be built
## (normal), Shift+click forces it (trees and rocks in the way are marked for deconstruction),
## Ctrl+Shift+click super-forces it; dragging places it again every blueprint's length along the
## drag (its snap grid when it has one). Ctrl+Shift+left builds super-forced (trees and rocks in
## the way are marked for deconstruction); H / V flip a held blueprint too (the mod mirrors it,
## see planners.lua); Alt+mouse wheel cycles the held item's quality,
## Shift+mouse wheel the held book's pages. Alt+R / Alt+G / Alt+C red, green and copper wire (wire_tool.gd;
## Shift+click on a pole removes its copper cables, the next one its red and green wires).
##
## Over a window (the inventory, quickbar, ...) the mouse belongs to the UI: nothing in the world
## is hovered, built or aimed at through it. Keys still walk and shoot, as in Factorio.
##
## Walk, drive, mine, pickup and shoot commands only last half a second in the mod, so they are
## repeated while held.
## Command-line options (after `--`): --open=<unit> opens that entity's screen once it has loaded (a
## building, or a train carriage or car near the character); --rail-from=<x>,<y> anchors the rail
## planner at the rail end nearest that point once the world is in (for screenshots, with --ui-hold).

const Settings := preload("res://scripts/menu/settings.gd")
const AddonRecommend := preload("res://scripts/addons/addon_recommend.gd")
const WorldMirror := preload("res://scripts/world/world.gd")
const Predicted := preload("res://scripts/world/predicted.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")
const LocaleNames := preload("res://scripts/world/locale_names.gd")
const Visuals := preload("res://scripts/world/visuals.gd")
const CameraRig := preload("res://scripts/player/camera_rig.gd")
const CombatLayer := preload("res://scripts/world/combat.gd")
const Hud := preload("res://scripts/ui/hud.gd")
const Avatar := preload("res://scripts/player/avatar.gd")
const Controls := preload("res://scripts/player/controls.gd")
const PlayerGps := preload("res://scripts/ui/factorio/player_gps.gd")
const MoverLayer := preload("res://scripts/world/movers.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const MirroredModels := preload("res://scripts/world/mirrored_models.gd")
const SpriteStandins := preload("res://scripts/world/sprite_standins.gd")
const CursorOverlay := preload("res://scripts/player/cursor_overlay.gd")
const GroundItems := preload("res://scripts/world/ground_items.gd")
const PoleCoverage := preload("res://scripts/player/pole_coverage.gd")
const HeatRange := preload("res://scripts/player/heat_range.gd")
const FluidMix := preload("res://scripts/player/fluid_mix.gd")
const StockCouple := preload("res://scripts/player/stock_couple.gd")
const TurretRanges := preload("res://scripts/player/turret_ranges.gd")
const PipelineMarks := preload("res://scripts/player/pipeline_marks.gd")
const LogicWindows := preload("res://scripts/ui/factorio/logic_windows.gd")
const UndergroundPairs := preload("res://scripts/world/underground_pairs.gd")
const BlueprintPreview := preload("res://scripts/player/blueprint_preview.gd")
const FrameBudget := preload("res://scripts/world/frame_budget.gd")
const BlueprintNudge := preload("res://scripts/player/blueprint_nudge.gd")
const DropLane := preload("res://scripts/player/drop_lane.gd")
## The previews' plain marks (an item's box without a model, the drag box, pole lines) ride the hills.
const GroundHeight := preload("res://scripts/world/ground_height.gd")
const RoboportLinks := preload("res://scripts/world/roboport_links.gd")
const WireTool := preload("res://scripts/player/wire_tool.gd")
const GhostShader := preload("res://shaders/ghost.gdshader")
const BpString := preload("res://scripts/ui/factorio/bp_string.gd")
const TileBrush := preload("res://scripts/player/tile_brush.gd")
const GameCursor := preload("res://scripts/ui/factorio/game_cursor.gd")
const RailPlanner := preload("res://scripts/player/rail_planner.gd")
const BeltTruthLog := preload("res://scripts/world/belt_truth_log.gd")
const RailBlocks := preload("res://scripts/player/rail_blocks.gd")
const TrainVis := preload("res://scripts/player/train_vis.gd")
const CapsuleAim := preload("res://scripts/player/capsule_aim.gd")
const DragBuild := preload("res://scripts/player/drag_build.gd")
const SpiderRemote := preload("res://scripts/player/spider_remote.gd")
const Pins := preload("res://scripts/ui/factorio/pins.gd")
const VisualTurns := preload("res://scripts/world/visual_turns.gd")
const Ghosts := preload("res://scripts/world/ghosts.gd")
const AimPick := preload("res://scripts/world/aim_pick.gd")
const ResourceHints := preload("res://scripts/player/resource_hints.gd")
const DrillPick := preload("res://scripts/player/drill_pick.gd")
const Switches := preload("res://scripts/switches.gd")
const Sfx := preload("res://scripts/fx/sfx.gd")
const UndoConfirm := preload("res://scripts/ui/factorio/undo_confirm.gd")
const PlannerWindow := preload("res://scripts/ui/factorio/planner_window.gd")
const ActionSounds := preload("res://scripts/player/action_sounds.gd")
const TrainWindow := preload("res://scripts/ui/factorio/train_window.gd")

const REPEAT := 0.15
## First person (K7): how far the crosshair's ray looks for an entity before the ground's point
## decides (tiles); the bridge still refuses what is out of the character's reach.
const AIM_RANGE := 64.0
## A walk's angle is sent again once the wanted direction (keys turned by the camera, or the stick)
## moved this many thousandths of a turn (about 1 degree).
const TURN_STEP := 3
const STICK_DEAD_ZONE := 0.25
## The character's build_distance in Factorio without bonuses (`build_reach()` has the real one).
const BUILD_REACH := 10.0
## Held like a building but used on release: a blueprint (or book) is placed, a planner dragged.
const PLANNERS := ["blueprint", "blueprint-book", "deconstruction-planner", "upgrade-planner"]
## Tools the shortcuts put in the cursor without an item in the inventory (Factorio spawns them):
## tool -> the item whose icon the cursor shows.
const TOOLS := {
	"copy": "copy-paste-tool", "cut": "cut-paste-tool", "paste": "blueprint",
	"blueprint": "blueprint", "decon": "deconstruction-planner",
	"red-wire": "red-wire", "green-wire": "green-wire", "copper-wire": "copper-wire",
	"spidertron": "spidertron-remote", "artillery": "artillery-targeting-remote", "discharge": "discharge-defense-remote",
}
## Selection colours: the border_color of each tool's select / alt_select (Shift) / reverse_select
## (right-drag) in Factorio's item prototypes (base/prototypes/item.lua): blueprint blue (Shift a
## lighter blue), copy and cut white (copy with Shift cyan), deconstruction red, upgrade green,
## their Shift cancels orange, the upgrade planner's downgrade yellow.
const SELECT_COLORS := {
	"blueprint": Color8(57, 156, 251), "blueprint_alt": Color(0.3, 0.8, 1.0), "copy": Color(1, 1, 1), "copy_alt": Color(0, 1, 1),
	"cut": Color(1, 1, 1), "cut_alt": Color(1, 1, 1), "decon": Color8(255, 24, 24), "decon_alt": Color8(239, 153, 34),
	"upgrade": Color8(71, 255, 73), "upgrade_alt": Color8(239, 153, 34), "upgrade_reverse": Color8(246, 255, 0),
}
## The dragged box is only its border, as Factorio draws it (tiles wide); what it takes gets
## brackets in the same colour.
const BOX_EDGE := 0.06
## Trees and rocks: what "trees and rocks only" takes, and what blueprints and copies leave out.
const NATURE_TYPES := ["tree", "simple-entity", "cliff", "plant"]
## A left click with nothing held, or E, opens these: what Factorio 2.1.23 opens a window for
## (tools/ui_reference's rules_openable built and opened every buildable entity). Steam engines and
## turbines, solar panels, walls, gates, undergrounds, rails, fluid wagons, lightning rods, fusion
## generators and thrusters open nothing there.
const OPENABLE_TYPES := [
	"container", "logistic-container", "linked-container", "infinity-container", "assembling-machine",
	"furnace", "lab", "mining-drill", "boiler", "burner-generator", "reactor", "rocket-silo",
	"inserter", "splitter", "lane-splitter", "loader", "loader-1x1", "constant-combinator", "arithmetic-combinator",
	"decider-combinator", "selector-combinator", "train-stop", "locomotive", "cargo-wagon",
	"artillery-wagon", "roboport", "accumulator", "radar", "ammo-turret", "artillery-turret", "car",
	"spider-vehicle", "power-switch", "programmable-speaker", "display-panel", "lamp", "storage-tank",
	"pump", "offshore-pump", "electric-pole", "cargo-landing-pad", "space-platform-hub", "cargo-bay",
	"electric-energy-interface", "asteroid-collector", "agricultural-tower", "heat-interface",
	"electric-turret", "fluid-turret", "beacon", "fusion-reactor", "pipe", "pipe-to-ground", "heat-pipe",
	"land-mine", "transport-belt", "rail-signal", "rail-chain-signal", "infinity-pipe",
]
## Movers a click opens: their inventories (a car's trunk, a wagon's cargo), a train's schedule.
const OPENABLE_MOVERS := ["car", "spider-vehicle", "locomotive", "cargo-wagon", "artillery-wagon", "infinity-cargo-wagon"]
## Movers hovered and picked in 3D (includes fluid wagons so rolling stock wins over rails/pipes behind it).
const HOVER_MOVERS := ["car", "spider-vehicle", "locomotive", "cargo-wagon", "fluid-wagon", "artillery-wagon",
	"infinity-cargo-wagon"]
## What the spidertron remote can be told to follow (T3): those, and characters.
const FOLLOW_TYPES := ["car", "spider-vehicle", "locomotive", "cargo-wagon", "fluid-wagon", "artillery-wagon",
	"infinity-cargo-wagon", "character"]
## Movers the right button mines (Factorio mines every vehicle and wagon, with what is inside).
const MINEABLE_MOVERS := ["car", "spider-vehicle", "locomotive", "cargo-wagon", "fluid-wagon",
	"artillery-wagon", "infinity-cargo-wagon"]
## Undo keeps this many of the client's own actions.
const HISTORY := 50
## Entity types that can have module inventories in Factorio.
const MODULE_ENTITY_TYPES := ["assembling-machine", "furnace", "rocket-silo", "mining-drill", "lab", "beacon"]
## VisualTurns-eligible entity types with no Factorio copy_settings support (rotated locally only).
const NON_PASTABLE_VT_TYPES := ["solar-panel", "radar", "reactor", "lightning-attractor"]
## Entity types Factorio never rotates on R and Zenith doesn't visually turn (C3).
const NON_ROTATABLE_TYPES := ["wall", "lamp", "pipe", "heat-pipe", "infinity-pipe", "heat-interface",
	"land-mine", "rail-support", "cargo-bay", "space-platform-hub", "thruster", "crusher",
	"electric-pole", "power-switch", "programmable-speaker"]
## World entities without configurable settings to paste onto (C9).
const NON_CONFIGURABLE_PASTE_TYPES := ["tree", "simple-entity", "resource", "cliff", "plant",
	"corpse", "character-corpse", "rail-remnants"]

## --cursor-icon-world=old: hide the held building's icon over the world while its build ghost is visible.
static var cursor_icon_world := not (Switches.has("--cursor-icon-world=old"))
## --mover-pick-3d=off: old mover hover priority (only when ground has no openable non-belt entity).
static var mover_pick_3d := not (Switches.has("--mover-pick-3d=off"))
## --click-open-held=off: plain LMB with a placeable entity over an openable building/mover builds instead of opening.
## --click-open-held=same: old 0.3.2 behaviour (clicking an entity with the same entity in hand also opens it).
static var click_open_held := Switches.on("--click-open-held")
static var click_open_held_same := Switches.value("--click-open-held").to_lower() == "same"
## Q18: Q pipette reads `eprops` `x.pb` (`items_to_place_this[1].name`) and falls back to rail planners for
## rail types; `--pipette-placeable-by=off` keeps the old name/item_places-only lookup.
static var pipette_placeable_by := Switches.on("--pipette-placeable-by")
## R1, R2: R turns the hovered locomotive or wagon round, and J / K couple and uncouple the hovered one
## (on foot, or riding something else), as Factorio's keys do with selected rolling stock.
## --stock-keys=off: R over rolling stock does nothing, and J / K work only on the train ridden (T1).
static var stock_keys := not Switches.has("--stock-keys=off")
## B7 (2.1.7: rolling stock fast replace and upgrades): a locomotive or wagon held over one of its kind
## is built in its place (the mod fast-replaces it when it is of another quality or prototype of its
## group), and the upgrade planner's box takes in the rolling stock its mappings cover.
## --stock-replace=off: held rolling stock goes to the nearest rail and the box shows world entities only.
static var stock_replace := Switches.on("--stock-replace")
## Tests: what the mouse's ray hits among the movers, for _stock_to_replace (pick_ray's form), or null.
var stock_pick_for_test = null
## B3: while pasting, Shift+mouse wheel (Factorio's cycle-clipboard-forwards / backwards) steps through
## the bridge's last 20 copies (`clip_cycle`). --clipboard-history=off: it zooms, as before.
static var clipboard_history := Switches.on("--clipboard-history")
## B4: a held blueprint's keys (blueprint_nudge.gd: Shift+arrows its entities, Ctrl+arrows its absolute
## grid, the snap to grid toggle), and an absolutely snapped blueprint drawn where 2.1.24 builds it (each
## entity at its blueprint position from the grid cell's corner). --blueprint-nudge=off: no keys, and the
## preview round the cell's middle as before.
static var blueprint_nudge := Switches.on("--blueprint-nudge")
## --clean-shot (model screenshots): no hover highlight, whatever the mouse is over.
var _clean_shot := Switches.has("--clean-shot")
## `--hover-highlight-cache=off`: rebuild hover/build highlight geometry and chunk scans every frame.
static var hover_highlight_cache := Switches.on("--hover-highlight-cache")
var _hl_cache_valid := false
var _hl_too_far := false  # whether the corners drawn last were those of something out of reach
var _hl_cache_key: Array = []
var highlight_cache_hits := 0
var highlight_rebuilds := 0
## Why the held entity can't be built on this surface ("" when it can), shown under the cursor.
var _build_refusal := ""
var world: WorldMirror
## The remote view's fog (remote_fog.gd), for what draws over the world (Alt-mode icons). Untyped.
var remote_fog: Node
var rig: CameraRig
var hud: Hud
## What was just built, drawn before the game confirms it (scripts/world/predicted.gd).
var predicted: Predicted
var combat: CombatLayer
var avatar: Avatar
## Vehicles and wagons are movers, not world entities: they are opened through this.
var movers: MoverLayer = null
## Items lying on the ground (ground_items.gd), which the right button picks up (J18). Untyped.
var ground_items = null
## The resource prototype under the mouse (0: none), to ask for its drills' speeds once as it changes.
var _ore_hovered := 0
## Electric poles' supply areas while a pole is held or hovered (J4).
var pole_cover := PoleCoverage.new()
## The same for beacons' effect areas.
var beacon_cover := _beacon_cover()
var fluid_mix := FluidMix.new()
var stock_couple := StockCouple.new()
## B2: turret ranges on the ground while a turret or a blueprint with turrets is held, and in Alt-mode.
var turret_ranges := TurretRanges.new()
## The turret held where the build cursor puts it: proto id (-1 none), position, direction (_update_highlights).
var _tr_held := -1
var _tr_pos := Vector2.ZERO
var _tr_dir := 0
var _no_turret_spots: Array = []
## Factorio 2.1's fluid pipeline visualization, hovered or held in Alt-mode (N9).
var pipeline_vis := PipelineMarks.new()
var wires = null  # wires.gd, for where a dragged wire hangs from and the hovered entity's wires
## The belt items' layer (belt_items.gd), which shows an item Z drops on a belt at once (drop_show_now). Untyped.
var belt_items = null
var wire_tool := WireTool.new()
## The spidertron remote's selection and waypoints (cursor_tool "spidertron").
var spider_remote := SpiderRemote.new()
## Rail signal & stop attachment snapping and signal-block overlays (C1).
var rail_blocks := RailBlocks.new()
## P1: the boxes where a train's stocks stand, behind a held train stop.
var train_vis := TrainVis.new()

## Item held for building ("" for none). Its entity is assumed to share the item's name.
var cursor_item := ""
## Which stack a held blueprint or planner is: 0 the first of that item (or the one picked up), -1
## the one taken from the library (the mod keeps it out of the inventory), else that main slot.
var cursor_slot := 0
## The quality the held item builds in (Alt+mouse wheel), Factorio 2.x.
var cursor_quality := "normal"
## A tool from a shortcut instead of an item (TOOLS), or "".
var cursor_tool := ""
var build_dir := 0
## Train carriages, which the mod builds on a rail (rolling_stock_spot; building.lua's list).
const ROLLING_STOCK := {"locomotive": true, "cargo-wagon": true, "fluid-wagon": true, "artillery-wagon": true, "infinity-cargo-wagon": true}
## The rails rolling stock is put on, and how far from the cursor one is looked for (building.lua).
const STOCK_RAILS := {"straight-rail": true, "legacy-straight-rail": true}
const RAIL_SEARCH := 3.0
## The line over the quickbar while a tool is held (a constant: it was a dictionary made every frame).
const TOOL_HINTS := {"copy": "Drag to copy · Right click: cancel", "cut": "Drag to cut · Right click: cancel",
	"paste": "Click to paste · R: rotate · H / V: flip · Shift+wheel: history · Right click: cancel", "blueprint": "Drag to make a blueprint · Right click: cancel",
	"decon": "Drag to deconstruct · Shift: cancel deconstruction · Ctrl+Shift: super-forced, tiles too",
	"red-wire": "Click two entities to connect them (again: disconnect) · Right click: let go",
	"green-wire": "Click two entities to connect them (again: disconnect) · Right click: let go",
	"copper-wire": "Click two poles to connect them (again: disconnect) · Shift+click a pole: remove its cables",
	"spidertron": "Drag: select spidertrons · Shift+drag: add · Right-drag: remove · Click: send · Shift+click: queue",
	"artillery": "Click: call an artillery strike there (a flare) · Right click: put away",
	"discharge": "Click: fire the discharge defense equipment · Right click: put away"}

## Flip what is built (H / V): the entity is mirrored.
var build_mirror := false
var hovered: WorldMirror.Rec = null
var _alt_clicked := false
## The vehicle or wagon under the mouse (MoverLayer.pick_ray), or []; it wins over the rail or
## ground under it, so `hovered` is null then.
var hovered_mover: Array = []
## Reusable synthetic record for the hovered mover, handed to EntityInfo and copy/paste so caching stays stable.
var _hovered_mover_rec: WorldMirror.Rec = null
var ground := Vector2.ZERO
var has_ground := false
## First person picks what the crosshair's ray meets first (K7, aim_pick.gd); --fp-pick=ground picks
## from where it meets the ground, as before.
var fp_pick_models := not Switches.has("--fp-pick=ground")
## What that ray met this frame (AimPick.pick: [Rec, distance, point, outward normal, selection
## rect]) or [], and the cursor point it put `ground` at.
var _aim: Array = []
var _aim_ground := Vector2.INF
## The mouse is over the UI this frame.
var over_gui := false
## The entity whose settings Shift+right click copied: {"u", "p", "x", "y", "name"} or {}.
var copied_settings := {}

var _walk_dir := -1
var _walk_turn := -1  # the angle last sent with walk, thousandths of a turn, or -1
var _walk_timer := 0.0
## Joypads whose left stick has been seen centred since they were plugged in (stick_of).
var _sticks_centred := {}
## Tests set it: the joypads _stick reads, as stick_of takes them, instead of Input's.
var joypads_for_test = null
var _drive_code := 0  # the last drive command sent, as accelerate * 3 + steer; 0 is none
var _drive_hd := -1  # the last heading drive angle sent (0..999), or -1
var _mine_timer := 0.0
var _mining := false
var _mine_target: WorldMirror.Rec = null
## What the last `mine` was for (a mover's unit, an entity's key, or null for nothing): a new one
## under the mouse is sent at once (J26).
var _mine_key: Variant = null
## Tests set it: where the character stands, for the cursor's offset from it in `mine`, when there
## is no avatar.
var character_at_for_test := Vector2.INF
## Issue #24: no swing (sound, sparks, dust) at something out of the character's reach, as in
## Factorio: the swing starts on the click (avatar.mine_hint, I20) only when the target is within the
## bridge's own reach (puppet.lua can_hand_mine), and stops on the bridge's "Out of reach" while the
## button stays on that target. `--mine-reach-check=off`: the hint on every click, as before.
static var mine_reach_check := Switches.on("--mine-reach-check")
## The client knows the character's reach as the game measures it, to a thing's collision box: 2.7 tiles for ore, trees and
## rocks, 10 for the rest; the corners round something out of it are Factorio's orange-red. `--hand-reach=old`: trees
## and rocks from as far as buildings, 1.5 tiles over it to the middle, and yellow corners whatever the distance.
static var hand_reach := not Switches.has("--hand-reach=old")
## The target the bridge last refused as out of reach while it was held, and where the character
## stood then: no swing at it again until another target, the character moving or the button let go.
var _reach_refused_key: Variant = null
var _reach_refused_at := Vector2.INF
## Whether that refusal was for reach (moving tries again) or for the target itself (it stays).
var _refused_for_reach := true
## Prototypes the bridge refused as kinds that can't be mined by hand ("This needs a mining drill"):
## every entity of them is silent until the button is let go, so a sweep over a uranium patch doesn't
## swing on each new tile before its refusal comes back.
var _refused_protos := {}
## The player's permission group doesn't allow mining: nothing swings until the button is let go.
var _mining_forbidden := false
## The prototype of the target the last `mine` was for (an entity's or a mover's), for _refused_protos.
var _mine_proto := 0
## Every reason puppet.lua's can_hand_mine refuses a hand mine with, and what it refuses: "reach" the
## target from where the character stands, "target" that entity, "kind" its whole prototype. Keep in
## step with can_hand_mine's `return false, "<reason>"` lines (issue #24).
const MINE_REFUSALS := {
	"Out of reach": "reach",
	"Can't mine that": "target",
	"This needs a mining drill": "kind",
	"This needs a pump or drill": "kind",
}
## The mover last marked for deconstruction from the remote view while the button is held.
var _remote_marked_mover := 0
var _pickup_timer := 0.0
## F held (a `pickup` sent since it was last let go): its release sends `pickup_stop`, so the bridge picks no more
## (it kept a pickup 30 ticks after the last one, picking on for up to half a second); `--pickup-stop=off` as before.
var _pickup_held := false
## (tools/belt_truth.py, testing only: --belt-truth-cmd's `fpick on|off`) F held by the test, as the key holds it.
var _truth_picking := false
var pickup_stop := Switches.on("--pickup-stop")
## F read with exactly its modifiers, as shooting and dropping are: Ctrl+F (search) and Alt+F (the personal
## roboport) held don't pick up, as in Factorio. `--pickup-exact=off`: any modifier held too, as before.
var pickup_exact := Switches.on("--pickup-exact")
var _drop_timer := 0.0
## --zdrop-anim=on (the default) | off: a Z drop plays the pick-up's flight backwards, the item's icon flying from the
## character to where it lands (factorio_ui.gd drop_flight); on a belt it lands as the game's item is drawn there
## (belt_items.gd predict_drop's flight), nothing shown on the belt before. Off: as before (on a belt shown at once
## where it lands, belt_items.gd --belt-drop-sim).
var zdrop_anim := Switches.on("--zdrop-anim")
var _shoot_mode := -1
var _shoot_timer := 0.0
## K13: the entity a held repair pack is repairing (its unit; 0 none) and when to say so again.
var repair_unit := 0
var _repair_timer := 0.0
var _rmb_down := false
## An upgrade planner's right-drag (Factorio's downgrade) is in progress from here.
var _reverse_from := Vector2.INF
## Blueprint drag-placing: where it was last placed, the axis the drag took (ZERO until it moved a
## step), the build mode of the click.
var _bp_last := Vector2.INF
var _bp_axis := Vector2.ZERO
var _bp_mode := 0
## The number of the click or drag that places a blueprint or pastes (`st`, _stroke_id), all of it one undo entry; from
## anywhere, as tile_brush.gd's.
var _bp_stroke := randi() % 1000000000
## Ctrl+click held down (MOUSE_BUTTON_LEFT / RIGHT, or NONE) and the entity it last went to; a
## Shift+left paste held down and the entity it last pasted to.
var _fast_button := MOUSE_BUTTON_NONE
var _fast_target: Variant = null  # the key of what this Ctrl+click drag last did (_fast_pick)
var _fast_putting := false  # this Ctrl+click drag began with a stack held (puts), else it takes
var _paste_dragging := false
## Camera turn rate (rad/s) or mouse cursor speed (px/s) above which hover-panel rebuilds and
## `hinfo` requests pause until motion slows, so spinning the camera doesn't churn UI/UDP.
const HOVER_FAST_TURN := PI * 0.5  # 90 deg/s
const HOVER_FAST_MOUSE := 1200.0   # px/s
var _last_cam_dir := Vector3.ZERO
var _last_hover_screen := Vector2.INF
var _last_hover_usec := 0
## The character (or what it drives) moving faster than this, tiles a second: the hover panel is rebuilt at most
## about ten times a second (entity_info.gd RUN_REBUILD_MSEC, --hover-rate=off).
const HOVER_RUN_SPEED := 3.0
var _last_hover_focus := Vector2.INF
var hover_fast := false
var hover_running := false
var _paste_target_key: Variant = null
## The blueprint window's "Select new contents": the blueprint tool's area goes into this
## blueprint (a main slot, -1 the library one) instead of a new one; 0 none.
var reselect_slot := 0
## That blueprint's own number (planner_model.gd write): the slot may hold another by then; 0 not known.
var reselect_no := 0
var _lmb_down := false
var _remote_marked: WorldMirror.Rec = null  # marked for deconstruction during this right click (remote view)
var _lmb_shift := false  # Shift was held when the left button went down: ghosts, cancel boxes
var _lmb_super := false  # Ctrl+Shift: super-forced build (obstacles marked for deconstruction)
var _drag_from := Vector2.ZERO  # where a planner drag started
var _rail_click := false  # this left click was the rail planner's (anchoring or building)
var _ghost := MeshInstance3D.new()
var _drag_box := MeshInstance3D.new()
## Build previews from `eprops`: lines to the poles a new pole would connect to. (A pole's supply area
## is pole_coverage.gd's, an underground's reach underground_pairs.gd's, both overlay marks.)
var _reach_lines := MeshInstance3D.new()
var _reach_mesh := ImmediateMesh.new()
var _ghost_ok := GroundHeight.mark_material(Color(0.3, 1.0, 0.4, 0.35), false)
var _ghost_bad := GroundHeight.mark_material(Color(1.0, 0.3, 0.25, 0.35), false)
var _ghost_blue := GroundHeight.mark_material(Color(0.4, 0.65, 1.0, 0.35), false)
## The held item's entity as its model, translucent (ghost.gdshader): whitish where it can go,
## Factorio's ghost blue for a ghost, red where it can't.
var _ghost_model := MeshInstance3D.new()
var _ghost_model_tints := {"ok": Color(0.85, 1.0, 0.85, 0.5), "ghost": Color(0.58, 0.68, 1.0, 0.42), "bad": Color(1.0, 0.3, 0.25, 0.5)}
var _ghost_model_materials := {}
var _ghost_model_pictures := {}  # the same with a model's own picture (Ghosts.hold)
## A held cargo bay's edge pieces round it (ModelLibrary.cargo_places), as it would be framed there.
var _ghost_pieces: Array[MeshInstance3D] = []
## Selection brackets, arrows and areas (cursor_overlay.gd).
var _overlay := CursorOverlay.new()
## Which roboports are linked, for the lines between them (H14).
var roboport_links: RoboportLinks = null
## A held blueprint's and the clipboard's entities at the cursor, as their models (K11).
var bp_preview := BlueprintPreview.new()
## Goes up with each new clipboard (`clip` refills the same array).
var _clip_version := 0
var _open_on_start := 0
var _rail_from := Vector2.INF
var _open_name_on_start := ""
## Undo and redo: what this client built and mined, newest last ({"do": "build"|"mine", "item",
## "x", "y" (tiles), "d", "si" the surface it was on}), and the mod's entries ({"do": "mod", "h", "what"}); each with "at", when
## it was done (or undone, on the redo list), in Time.get_ticks_msec().
var _undo: Array = []
var _redo: Array = []
## Tiles in the cursor (tile_brush.gd), the rail planner (rail_planner.gd), capsules
## (capsule_aim.gd) and building while dragging (drag_build.gd).
var tile_brush := TileBrush.new()
var rail_planner := RailPlanner.new()
var capsule_aim := CapsuleAim.new()
var drag := DragBuild.new()
## The 2D map's planning (map_planner.gd, set by map_view.gd): it uses this node's tools with the map's place for `ground`.
var map_plan = null
var _tools_nat: RefCounted = null
static var _tools_static_nat: RefCounted = null


func _nat() -> RefCounted:
	if _tools_nat == null and ClassDB.class_exists(&"PlayerToolsNative"):
		_tools_nat = ClassDB.instantiate(&"PlayerToolsNative")
	return _tools_nat


static func _static_nat() -> RefCounted:
	if _tools_static_nat == null and ClassDB.class_exists(&"PlayerToolsNative"):
		_tools_static_nat = ClassDB.instantiate(&"PlayerToolsNative")
	return _tools_static_nat


## Registers the input actions (controls.gd) with their default keys. Call once before the scene
## starts; Settings → Controls (settings.gd apply_bindings) rebinds them after.
static func define_actions() -> void:
	Controls.define()


func _ready() -> void:
	BeltTruthLog.drop_hook = _truth_drop
	BeltTruthLog.pick_hook = _truth_pick
	for box in [_ghost, _drag_box]:
		box.mesh = Visuals.box_mesh()
		box.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		box.visible = false
		world.add_child(box)
	_box_edges()
	_reach_lines.mesh = _reach_mesh
	_reach_lines.material_override = GroundHeight.mark_material(Color(0.95, 0.75, 0.3, 0.9), false)
	_reach_lines.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	world.add_child(_reach_lines)
	for k in _ghost_model_tints:
		var m := ShaderMaterial.new()
		m.shader = GhostShader
		m.set_shader_parameter("tint", _ghost_model_tints[k])
		_ghost_model_materials[k] = m
	_ghost_model.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_ghost_model.visible = false
	world.add_child(_ghost_model)
	world.add_child(_overlay)
	turret_ranges.world = world
	world.add_child(turret_ranges)
	pipeline_vis.world = world
	pipeline_vis.asked = LogicWindows.visualized_unit
	world.add_child(pipeline_vis)
	bp_preview.world = world
	bp_preview.replace_groups = REPLACE_GROUPS
	bp_preview.xprops = func(p: ProtoDB.EntityProto) -> Dictionary: return _xprops(p)
	bp_preview.refused = func(proto_id: int) -> bool: return hud.ui.model.cant_build_reason(proto_id) != ""
	bp_preview.ui_model = hud.ui.model
	world.add_child(bp_preview)
	hud.ui.model.clipboard_changed.connect(func() -> void: _clip_version += 1)
	roboport_links = RoboportLinks.new(world)
	roboport_links.radius_of = _logistic_radius
	roboport_links.construction_radius_of = _construction_radius
	wire_tool.world = world
	wire_tool.wires = wires
	wire_tool.model = hud.ui.model
	world.add_child(wire_tool)
	for tool in [tile_brush, rail_planner, capsule_aim]:
		tool.pi = self
		world.add_child(tool)
	drag.pi = self
	hud.ui.player = self
	if hud.ui.map_view != null:
		hud.ui.map_view.player = self
	for arg in Switches.args():
		if arg.begins_with("--open="):
			var what := arg.get_slice("=", 1)
			if what.is_valid_int():
				_open_on_start = int(what)
			else:  # a prototype name: the nearest one (UI reference shots, tools/ui_reference)
				_open_name_on_start = what
		elif arg.begins_with("--rail-from="):
			var xy := arg.get_slice("=", 1).split(",")
			_rail_from = Vector2(float(xy[0]), float(xy[1]))


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		_mouse_button(event as InputEventMouseButton)
	elif event is InputEventMouseMotion:
		var mm := event as InputEventMouseMotion
		# Not while an add-on has the camera (1.7): the hidden first-person view drifted, seen on release.
		if rig.first_person and not rig.taken() and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
			rig.look(mm.relative)
		elif mm.button_mask & MOUSE_BUTTON_MASK_MIDDLE:
			rig.rotate_free(-mm.relative.x * 0.3)
			rig.tilt(mm.relative.y * 0.3 * rig.look_sign)
	elif Controls.pressed(event, "reverse_rotate"):
		_rotate(true)
	elif Controls.pressed(event, "rotate"):
		_rotate(false)
	elif Controls.pressed(event, "pipette") or Controls.pressed(event, "clear_cursor"):
		_pipette_or_clear()
	elif Controls.pressed(event, "flip_horizontal"):
		_flip(false)
	elif Controls.pressed(event, "flip_vertical"):
		_flip(true)
	elif Controls.pressed(event, "toggle_entity"):
		_toggle_entity()
	elif Controls.pressed(event, "alt_mode"):
		# Alt-mode toggles when Alt is let go, unless it was held for something else (alt_clicked).
		_alt_clicked = false
	elif event is InputEventKey and event.is_action_released("alt_mode"):
		if not _alt_clicked:
			hud.ui.set_alt_mode(not hud.ui.alt_mode)
			ActionSounds.play("toggle_show_entity_info")
		_alt_clicked = false
	elif Controls.pressed(event, "copy"):
		hold_tool("copy")
	elif Controls.pressed(event, "cut"):
		hold_tool("cut")
	elif Controls.pressed(event, "paste"):
		if not hud.ui.model.can_paste():
			ActionSounds.refuse(hud, "The clipboard is empty")
		else:
			hold_tool("paste")
			ActionSounds.play("paste_activated")
	elif Controls.pressed(event, "undo"):
		undo()
	elif Controls.pressed(event, "redo"):
		redo()
	elif Controls.pressed(event, "give_blueprint"):
		hold_tool("blueprint")
	elif Controls.pressed(event, "give_deconstruction_planner"):
		hold_tool("decon")
	elif Controls.pressed(event, "toggle_rail_layer") and cursor_tool == "" and not rail_planner.use_of(cursor_item).is_empty():
		# The rail layer's key is shared (Controls.SHARED): Factorio 2.1's G also gets in a vehicle, Zenith's
		# Alt+R also gives a red wire. Rails in hand take it, anything else falls through to the other.
		rail_planner.toggle_layer()
	elif Controls.pressed(event, "give_red_wire"):
		hold_tool("red-wire")
	elif Controls.pressed(event, "give_green_wire"):
		hold_tool("green-wire")
	elif Controls.pressed(event, "give_copper_wire"):
		hold_tool("copper-wire")
	elif Controls.pressed(event, "give_artillery_remote"):
		_remote_key("artillery")
	elif Controls.pressed(event, "give_discharge_remote"):
		_remote_key("discharge")
	elif Controls.pressed(event, "give_spidertron_remote"):
		_remote_key("spidertron")
	elif Controls.pressed(event, "give_blueprint_book"):
		hud.ui.planners.give_new("blueprint_book")
	elif Controls.pressed(event, "give_upgrade_planner"):
		if _slot_of("upgrade-planner") > 0:
			hold("upgrade-planner")
		else:
			hud.ui.planners.give_new("upgrade_planner")
	elif Controls.pressed(event, "place_ping"):
		_gps_key(false)
	elif Controls.pressed(event, "place_in_chat"):
		_gps_key(true)
	elif Controls.pressed(event, "pin"):
		pin_here()
	elif Controls.pressed(event, "cycle_quality_up"):
		cycle_quality(1)
	elif Controls.pressed(event, "cycle_quality_down"):
		cycle_quality(-1)
	elif Controls.pressed(event, "cycle_blueprint_forwards"):
		_cycle_book(1)
	elif Controls.pressed(event, "cycle_blueprint_backwards"):
		_cycle_book(-1)
	elif Controls.pressed(event, "cycle_clipboard_forwards") and cursor_tool == "paste" and clipboard_history:
		cycle_clipboard(1)
	elif Controls.pressed(event, "cycle_clipboard_backwards") and cursor_tool == "paste" and clipboard_history:
		cycle_clipboard(-1)
	elif blueprint_nudge and _blueprint_key(event):
		pass
	elif Controls.pressed(event, "toggle_personal_logistics"):
		hud.ui.toggle_personal_logistics()
	elif Controls.pressed(event, "larger_tile_area"):
		tile_brush.resize(1)
	elif Controls.pressed(event, "smaller_tile_area"):
		tile_brush.resize(-1)
	elif Controls.pressed(event, "zoom_in"):
		_zoom_key(0.9, true)
	elif Controls.pressed(event, "zoom_out"):
		_zoom_key(1.1, false)
	elif Controls.pressed(event, "camera_left"):
		rig.rotate_step(-1)
	elif Controls.pressed(event, "camera_right"):
		rig.rotate_step(1)
	elif Controls.pressed(event, "factorio_view"):
		var said: String = rig.toggle_ortho_view()
		if said != "":
			hud.show_message(said)
	elif Controls.pressed(event, "first_person"):
		rig.toggle_first_person()
	elif Controls.pressed(event, "toggle_help"):
		Settings.set_value("interface", "show_help", not bool(Settings.get_value("interface", "show_help")))
		hud.help.visible = bool(Settings.get_value("interface", "show_help"))
	elif Controls.pressed(event, "open_screen"):
		# E: confirms the open window that has a confirm button, else closes whatever is open, else opens your
		# own inventory, whatever is under the mouse (owner: never the hovered building or vehicle; left click opens those).
		if hud.ui.confirm_top():
			pass
		elif hud.ui.is_open():
			hud.ui.close_all()
		else:
			hud.ui.toggle_inventory()
	elif Controls.pressed(event, "confirm_window") and hud.ui.confirm_top():
		pass  # nothing to confirm: the key goes on to what else it does
	elif Controls.pressed(event, "next_gun"):
		_next_gun()
	elif Controls.pressed(event, "enter_vehicle"):
		if hud != null and hud.ui != null and hud.ui.remote and TrainWindow.remote_drive_on:
			if hud.ui.remote_drive_unit != 0:
				hud.ui.stop_remote_drive()
				return
			elif not hovered_mover.is_empty() and _mover_type(hovered_mover) == "locomotive":
				hud.ui.start_remote_drive(int(hovered_mover[0]), Vector2(hovered_mover[2]) / 256.0)
				return
		# Beside a rocket silo, Enter is for getting into its rocket: its screen has the Ride buttons.
		var silo := _silo_near() if avatar.vehicle == 0 else null
		if silo != null:
			_open(silo)
		else:
			Bridge.send({"t": "enter"})
	elif Controls.pressed(event, "connect_train"):
		_couple(1)
	elif Controls.pressed(event, "disconnect_train") and k_uncouples():
		# K: neither in nor over rolling stock it is kill statistics' (Controls.SHARED, factorio_ui.gd).
		_couple(0)
	if Bridge.priority_queue and Bridge.connected and rig != null and hud != null and hud.ui != null and not hud.ui.remote:
		if (event is InputEventKey or event is InputEventJoypadButton or event is InputEventJoypadMotion) and not event.is_echo():
			if event.is_action("move_up") or event.is_action("move_down") or event.is_action("move_left") or event.is_action("move_right"):
				_update_walk(0.0)


## The character sits in rolling stock (a locomotive or wagon) or is remote driving a locomotive (R4):
## J and K couple and uncouple it (T1).
func drives_train() -> bool:
	if hud != null and hud.ui != null and hud.ui.remote_drive_unit != 0:
		return true
	if avatar == null or avatar.vehicle == 0 or movers == null or world == null:
		return false
	var proto: ProtoDB.EntityProto = world.protos.entity(movers.proto_id_of(avatar.vehicle))
	return proto != null and ROLLING_STOCK.has(proto.type)


## R2: the locomotive or wagon under the mouse (hovered_mover), or [] (none, or --stock-keys=off).
func hovered_stock() -> Array:
	if not stock_keys or hovered_mover.is_empty() or not ROLLING_STOCK.has(_mover_type(hovered_mover)):
		return []
	return hovered_mover


## K uncouples (Factorio's disconnect-train): riding rolling stock, or over one; otherwise it is kill
## statistics' (Controls.SHARED; factorio_ui.gd asks this too).
func k_uncouples() -> bool:
	return drives_train() or not hovered_stock().is_empty()


## J (c 1) / K (c 0): the stock ridden or remotely driven (T1/R4), or else the hovered one by its unit (R2).
func _couple(c: int) -> void:
	var stock: Array = hovered_stock() if not drives_train() else []
	if stock.is_empty():
		var rd_unit: int = hud.ui.remote_drive_unit if (hud != null and hud.ui != null) else 0
		if rd_unit != 0:
			var rd_cmd := {"t": "couple", "c": c, "u": rd_unit}
			var rpos = movers.position_of(rd_unit) if movers != null else null
			if rpos is Vector3:
				rd_cmd["x"] = roundi((rpos as Vector3).x * 256.0)
				rd_cmd["y"] = roundi((rpos as Vector3).z * 256.0)
			if hud.ui.remote_drive_si > 0:
				rd_cmd["si"] = hud.ui.remote_drive_si
			Bridge.send(rd_cmd)
			return
		Bridge.send({"t": "couple", "c": c})
		return
	var at: Vector2i = stock[2]
	var cmd := {"t": "couple", "c": c, "u": int(stock[0]), "p": int(stock[1]), "x": at.x, "y": at.y}
	if hud != null and hud.ui != null and hud.ui.remote and hud.ui.viewing_si > 0:
		cmd["si"] = hud.ui.viewing_si
	Bridge.send(cmd)


## A rocket silo the character stands beside (within 6 tiles of its edge), or null.
func _silo_near() -> WorldMirror.Rec:
	var me: Vector2 = avatar.ground_position()
	for key in world.entities:
		var r: WorldMirror.Rec = world.entities[key]
		if r.pos.distance_to(me) < 11.0:
			var p = world.protos.entity(r.proto_id)
			if p != null and p.type == "rocket-silo":
				return r
	return null


func _mouse_button(mb: InputEventMouseButton) -> void:
	match mb.button_index:
		MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN, MOUSE_BUTTON_WHEEL_LEFT, MOUSE_BUTTON_WHEEL_RIGHT:
			if not mb.pressed:
				return
			var horiz := mb.button_index == MOUSE_BUTTON_WHEEL_LEFT or mb.button_index == MOUSE_BUTTON_WHEEL_RIGHT
			if horiz and not mb.shift_pressed:
				return
			var up := mb.button_index == MOUSE_BUTTON_WHEEL_UP or mb.button_index == MOUSE_BUTTON_WHEEL_LEFT
			if not horiz and mb.shift_pressed and not mb.ctrl_pressed and hud.ui.shift_wheel_leaks(up):
				return
			if not horiz and not mb.ctrl_pressed and not mb.shift_pressed and not mb.alt_pressed and hud.ui.scroll_help(-1 if up else 1):
				return  # the wheel over the help scrolls it when it doesn't fit
			# Factorio: Shift+wheel cycles clipboard history while pasting (even if Ctrl is still held right
			# after Ctrl+V), Shift+wheel a held book's pages, Alt+wheel the held item's quality.
			if mb.shift_pressed and handle_shift_wheel(up):
				pass
			elif not horiz and quality_wheel(mb):
				pass
			elif mb.shift_pressed and hud.ui.entity_info != null and hud.ui.entity_info.scroll(-1 if up else 1):
				pass  # Factorio's scroll-tooltip-up/-down: the entity tooltip that doesn't fit (QOL E3)
			elif not horiz:
				rig.zoom(0.9 if up else 1.1, mb.position)  # about the mouse with M8's setting on (camera_rig.gd)
		MOUSE_BUTTON_RIGHT:
			if not mb.pressed:
				return
			if mb.alt_pressed and not mb.ctrl_pressed and not mb.shift_pressed and pin_here():
				return  # Factorio's pin (QOL M3)
			if mb.ctrl_pressed and not mb.shift_pressed:
				_fast_button = MOUSE_BUTTON_RIGHT
				_fast_target = null
				_fast_transfer(true)
			elif mb.shift_pressed and not mb.ctrl_pressed:
				_copy_settings()
			elif WireTool.is_wire(cursor_tool) and wire_tool.cancel():
				pass  # the hanging wire goes first, then the tool
			elif cursor_tool == "spidertron" and has_ground:
				_reverse_from = ground  # the remote's reverse select: take spidertrons out
			elif cursor_tool != "":
				hold("")  # Factorio: right click puts a tool away
			elif cursor_item == "upgrade-planner" and has_ground:
				_reverse_from = ground  # Factorio's reverse select: downgrade
				ActionSounds.selection("upgrade", "reverse", true)
			elif not rail_planner.anchor.is_empty():
				rail_planner.clear()  # the rail planner lets go of its rail end
			else:
				_rmb_down = true
				_mine_timer = 0.0
		MOUSE_BUTTON_LEFT:
			if not mb.pressed:
				return
			if _gps_click(mb):
				return
			if mb.alt_pressed and _open_pedia():
				return
			_drag_from = ground
			_lmb_shift = mb.shift_pressed
			_lmb_super = mb.shift_pressed and mb.ctrl_pressed
			# B5: with rails held Ctrl+click is the planner's build with obstacle avoidance, not a fast transfer:
			# anchored, or by a rail end with no machine under the mouse (one there takes the transfer).
			var rail_ctrl := mb.ctrl_pressed and not mb.shift_pressed and cursor_tool == "" and has_ground \
				and rail_planner.takes_ctrl_click(cursor_item, ground) \
				and (not rail_planner.anchor.is_empty() or hovered == null or _is_rail_or_ground(hovered))
			if mb.ctrl_pressed and not mb.shift_pressed and not rail_ctrl:
				_fast_button = MOUSE_BUTTON_LEFT
				_fast_target = null
				_fast_transfer(false)
				return
			_lmb_down = true
			tile_brush.reset_drag()
			if has_ground:
				ActionSounds.selection(selection_kind(), "alt" if alt_select(selection_kind(), mb.shift_pressed, mb.ctrl_pressed) else "select", true)
			var ghost_click := mb.shift_pressed or hud.count_of(cursor_item) == 0 or hud.ui.remote
			if WireTool.is_wire(cursor_tool) or (mb.shift_pressed and cursor_item == "" and hovered != null and _is_pole(hovered)):
				_wire_click(mb.shift_pressed)
				_lmb_down = false
			elif cursor_tool == "" and cursor_item != "" and has_ground and rail_planner.click(cursor_item, ground, ghost_click):
				_rail_click = true
			elif cursor_tool == "paste":
				_bp_mode = build_mode_of(mb.shift_pressed, mb.ctrl_pressed)
				_bp_axis = Vector2.ZERO
				_paste(ground, _bp_mode)
				if has_ground and bool(Settings.get_value("interface", "paste_drag")):
					_bp_last = ground
				else:
					_lmb_down = false
			elif cursor_tool == "" and cursor_item in ["blueprint", "blueprint-book"] and has_ground:
				# Factorio places a blueprint as the button goes down, and again along a drag.
				_bp_mode = build_mode_of(mb.shift_pressed, mb.ctrl_pressed)
				_bp_axis = Vector2.ZERO
				_bp_last = blueprint_anchor(ground)
				place_blueprint(_bp_last, _bp_mode)
			elif mb.shift_pressed and cursor_item == "" and _selected_entity() != null:
				_paste_settings(_selected_entity(), false)
				_paste_dragging = true
				_lmb_down = false
			elif cursor_tool == "" and hovered != null and hud.ui.model.is_module(cursor_item):
				if _accepts_modules(hovered):
					_module_click(hovered)
				elif _openable(hovered):
					_open(hovered)
				_lmb_down = false
			elif cursor_tool == "" and hovered == null and hud.ui.model.is_module(cursor_item) and _open_mover():
				_lmb_down = false
			elif (cursor_item == "" or not _cursor_is_buildable()) and hovered != null and _openable(hovered):
				_open(hovered)
				_lmb_down = false
			elif (cursor_item == "" or not _cursor_is_buildable()) and hovered == null and _open_mover():
				_lmb_down = false
			elif _try_click_open_held(mb):
				_lmb_down = false


## Factorio's pin (Alt+right click or the `pin` key, QOL M3, pins.gd): a pin's marker or arrow under
## the mouse is taken away; else the vehicle, wagon or building under it is pinned (or unpinned), else
## the place. The map view pins its own clicks (pins_hud.gd map_pin); the key there pins the map's
## place under the mouse. True when it did something.
func pin_here() -> bool:
	var hp = hud.ui.get("pins_hud") if hud != null and hud.ui != null else null
	if hp == null or not Pins.on:
		return false
	alt_clicked()  # letting go of Alt then doesn't toggle Alt-mode
	var map_view = hud.ui.map_view
	if map_view != null and map_view.is_open():
		return hp.map_pin(map_view.screen_to_tiles(map_view.get_local_mouse_position()))
	var on: Dictionary = _pin_under_mouse()
	if not on.is_empty():
		hp.pins.remove(int(on["i"]))
		return true
	if not has_ground:
		return false
	var si: int = hp.shown_surface()
	if not hovered_mover.is_empty():
		var unit := int(hovered_mover[0])
		var proto: ProtoDB.EntityProto = world.protos.entity(int(hovered_mover[1]))
		var top := movers.top_of(unit) if movers != null else -1.0
		hp.pins.toggle(hovered_mover[3], si, unit, proto.name if proto != null else "", true, maxf(top, 0.0))
	elif hovered != null and hovered.unit > 0:
		var proto: ProtoDB.EntityProto = world.protos.entity(hovered.proto_id)
		hp.pins.toggle(hovered.pos, si, hovered.unit, proto.name if proto != null else "", false,
			Visuals.height_for(proto) if proto != null else 0.0)
	else:
		hp.pins.toggle(ground, si)
	return true


## The pin whose marker or arrow is under the mouse, or {}.
func _pin_under_mouse() -> Dictionary:
	var hp = hud.ui.get("pins_hud") if hud != null and hud.ui != null else null
	if hp == null or not Pins.on:
		return {}
	return hp.pin_at(hp.get_local_mouse_position())


## Where a pin (from _pin_under_mouse) is now, or Vector2.INF for none.
func pins_hud_where(pin: Dictionary) -> Vector2:
	if pin.is_empty():
		return Vector2.INF
	return hud.ui.pins_hud.pins.where(pin, movers)


## What the spidertron remote is used on (T3): the vehicle, wagon or character under the mouse,
## your own character when the click is on it; its unit number, or 0.
func _spider_target() -> int:
	if not SpiderRemote.orders or movers == null or rig == null or over_gui:
		return 0
	var r := rig.ray(_aim_screen())
	var hit := movers.pick_ray(r[0], r[1], FOLLOW_TYPES)
	if not hit.is_empty():
		return int(hit[0])
	if avatar != null and avatar.unit > 0 and has_ground and avatar.ground_position().distance_to(ground) < 1.0:
		return avatar.unit
	return 0


## Factorio's place-ping (Ctrl+Alt+click) and place-in-chat (Shift+click with the chat open) on the
## ground under the mouse (player_gps.gd); true when the click was one of them.
func _gps_click(mb: InputEventMouseButton) -> bool:
	var kind := PlayerGps.click_kind(mb, hud.ui.chat != null and hud.ui.chat.is_open())
	if kind == "" or not has_ground:
		return false
	if kind == "chat":
		hud.ui.place_in_chat(ground)
	else:
		alt_clicked()  # letting go of Alt then doesn't toggle Alt-mode
		hud.ui.place_ping(ground)
	return true


## A key bound to place_ping or place_in_chat: the place under the mouse, on the map while it is
## open, else on the ground.
func _gps_key(in_chat: bool) -> void:
	var at := Vector2.INF
	var map_view = hud.ui.map_view
	if map_view != null and map_view.is_open():
		at = map_view.screen_to_tiles(map_view.get_local_mouse_position())
	elif has_ground:
		at = ground
	if at == Vector2.INF:
		return
	if in_chat:
		hud.ui.place_in_chat(at)
	else:
		hud.ui.place_ping(at)


## A module clicked on a building or ghost (F6), as in Factorio 2.x: the mod puts it in from the
## inventory within reach, and otherwise (remote view, a ghost, out of reach, none left) asks for it:
## the robots, or a platform's hub, bring it. The mod says why when it can't.
func _module_click(r: WorldMirror.Rec) -> void:
	hud.ui.model.request_module({"u": r.unit, "p": r.proto_id, "x": r.fixed.x, "y": r.fixed.y}, cursor_item, cursor_quality)


## Alt+click: Factoriopedia's page of the entity under the mouse (a ghost's: what it will build), or
## a train or vehicle.
func _open_pedia() -> bool:
	alt_clicked()
	var proto: ProtoDB.EntityProto = null
	if hovered != null:
		proto = world.protos.entity(hovered.proto_id)
		if proto != null and proto.type == "entity-ghost" and hovered.extra.has("gh"):
			proto = world.protos.entity(int(hovered.extra["gh"]))
	elif not hovered_mover.is_empty():
		proto = world.protos.entity(int(hovered_mover[1]))
	if proto == null:
		return false
	hud.ui.open_pedia("entity", proto.name)
	return true


## A key bound to zoom_in or zoom_out: the wheel's step, on the map while it is open, else the camera's.
func _zoom_key(factor: float, closer: bool) -> void:
	var map_view = hud.ui.map_view
	if map_view != null and map_view.is_open():
		map_view.zoom_by(map_view.ZOOM_STEP if closer else 1.0 / map_view.ZOOM_STEP, map_view.get_local_mouse_position())
	else:
		rig.zoom(factor, rig.aim_position())


## A remote's key: its shortcut, once that is unlocked (shortcuts.lua: unavailable_until_unlocked).
func _remote_key(shortcut: String) -> void:
	if hud.ui.shortcuts.usable(shortcut):
		hold_tool(shortcut)


## Alt was used with a click, the wheel or a key: letting go of it then doesn't toggle Alt-mode.
func alt_clicked() -> void:
	_alt_clicked = true


## Releases are watched everywhere, so letting go over the HUD still stops mining.
func _input(event: InputEvent) -> void:
	if Controls.alt_chord(event):
		alt_clicked()
	var mb := event as InputEventMouseButton
	if mb != null and mb.pressed and mb.alt_pressed and mb.button_index in [MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN]:
		alt_clicked()  # over the world, the map or a window: letting go of Alt then doesn't toggle Alt-mode
	if mb == null or mb.pressed:
		return
	if map_plan != null and map_plan.released(mb):
		return  # begun on the 2D map: it ends there
	if mb.button_index == MOUSE_BUTTON_RIGHT:
		_rmb_down = false
		if _reverse_from != Vector2.INF and has_ground and cursor_item == "upgrade-planner":
			ActionSounds.selection("upgrade", "reverse", false)
			_use_planner(false, true)
		elif _reverse_from != Vector2.INF and has_ground and cursor_tool == "spidertron":
			# T3: a right click (not a drag) is the remote's use: on a pin its place, on a vehicle a follow.
			var pin := _pin_under_mouse()
			var said := spider_remote.right(movers, _reverse_from, ground, Input.is_key_pressed(KEY_SHIFT), _spider_target(),
				pins_hud_where(pin))
			if said != "":
				hud.show_message(said)
		_reverse_from = Vector2.INF
	elif mb.button_index == MOUSE_BUTTON_LEFT:
		drag.end()
		capsule_aim.release()
		# Letting go of a drag from a rail end builds the path to here.
		if _lmb_down and _rail_click and has_ground and not rail_planner.path.is_empty() and _drag_from.distance_to(ground) > 2.0:
			rail_planner.build(cursor_item, _lmb_shift or Input.is_key_pressed(KEY_SHIFT) or hud.count_of(cursor_item) == 0 or hud.ui.remote)
		_rail_click = false
		if _lmb_down and has_ground:
			var alt := selecting_alt()
			ActionSounds.selection(selection_kind(), "alt" if alt else "select", false)
			if cursor_tool in ["copy", "cut", "blueprint", "decon"]:
				_use_tool(alt)
			elif cursor_tool == "spidertron":
				var said := spider_remote.left(movers, _drag_from, ground, Input.is_key_pressed(KEY_SHIFT), _spider_target())
				if said != "":
					ActionSounds.refuse(hud, said)  # "No spidertron selected: ..."
			elif cursor_tool in ["artillery", "discharge"]:
				# The remote's capsule action (mod capsules.lua): a flare at the click, or the equipment's discharge.
				throw_remote(ground, _view_surface())
			elif cursor_tool == "" and cursor_item in ["deconstruction-planner", "upgrade-planner"]:
				_use_planner(alt)
		_lmb_down = false
		_paste_dragging = false
		_paste_target_key = null
		_bp_last = Vector2.INF


func _process(delta: float) -> void:
	var tilt := Input.get_axis("camera_tilt_down", "camera_tilt_up")
	if tilt != 0.0 and not hud.ui.typing():  # Page Up / Down, or the keys bound to it, are a text field's while one has the keyboard
		rig.tilt(tilt * 60.0 * delta)
	rig.set_cursor_needed(hud.ui.is_open() or hud.ui.win_screen.is_open() or hud.ui.map_open() or hud.ui.debug_menu.is_open() or AddonRecommend.window_open)
	if not Bridge.connected:
		return
	_update_clip()
	_update_ground()
	_update_walk(delta)
	_update_mining(delta)
	_update_pickup(delta)
	_update_drop(delta)
	_update_shooting(delta)
	_update_repair(delta)
	if map_plan == null or map_plan.pressing == MOUSE_BUTTON_NONE:  # (a press on the 2D map goes on there)
		_update_building(delta)
		_update_blueprint_drag()
	_update_drag_clicks()
	var t0 := Time.get_ticks_usec()
	_update_highlights()
	_update_turret_ranges()
	world._prof("in_highlights", t0)  # (--stutter-probe: Input's 12-53 ms frames, client-cpu.md 8)
	wire_tool.update(cursor_tool, hovered, ground, has_ground)
	hud.ui.cursor.over_world_too = true if cursor_icon_world else not (_ghost.visible or _ghost_model.visible)
	_update_ghost_mark()
	if _rail_from != Vector2.INF and Bridge.world_ready and cursor_item != "" and rail_planner.click(cursor_item, _rail_from, false):
		_rail_from = Vector2.INF
	if _open_name_on_start != "" and Bridge.world_ready:
		_open_on_start = _nearest_named(_open_name_on_start)
		if _open_on_start != 0:
			_open_name_on_start = ""
	if _open_on_start != 0 and Bridge.world_ready and world.entities.has(_open_on_start):
		_open(world.entities[_open_on_start])
		_open_on_start = 0
	elif _open_on_start != 0 and Bridge.world_ready and movers != null and movers.position_of(_open_on_start) != null:
		# A train carriage or a car (a mover): the mod finds it by unit near that point.
		var at: Vector3 = movers.position_of(_open_on_start)
		_request_open(_open_on_start, {"t": "open", "u": _open_on_start, "p": 0, "x": int(at.x * 256.0), "y": int(at.z * 256.0)})
		_open_on_start = 0
	if hud != null and hud.ui != null and hud.ui.remote_drive_unit != 0:
		var kmh := 0
		var tid := int(hud.ui.model.train_of_unit.get(hud.ui.remote_drive_unit, 0))
		if tid > 0 and hud.ui.model.trains.has(tid):
			kmh = roundi(absf(float(hud.ui.model.trains[tid].get("speed", 0.0))) * 216.0)
		hud.cursor_label.text = "%d km/h · Remote driving · WASD drive · Enter / Esc: stop driving" % kmh
	elif avatar != null and avatar.vehicle != 0 and not hud.ui.remote:
		var kmh := roundi(absf(avatar.vehicle_speed))
		var keys_do := "Passenger" if avatar.passenger else "WASD drive"
		hud.cursor_label.text = "%d km/h · %s · Enter: get out" % [kmh, keys_do]
	elif cursor_tool == "" and not tile_brush.use_of(cursor_item).is_empty():
		hud.cursor_label.text = "Tile area %d × %d · Numpad + / -: size · Right click: mine tiles" % [tile_brush.size, tile_brush.size]
	elif cursor_tool == "" and not rail_planner.use_of(cursor_item).is_empty():
		if rail_planner.anchor.is_empty():
			hud.cursor_label.text = "Click a rail end to plan from it · %s: rail layer" % Controls.keys_text("toggle_rail_layer")
		else:
			hud.cursor_label.text = rail_planner.hint(cursor_item)
	elif cursor_tool == "paste" and hud.ui.model.clip_in.text(Bridge.server_tick) != "":
		hud.cursor_label.text = hud.ui.model.clip_in.text(Bridge.server_tick)
	elif cursor_tool != "":
		hud.cursor_label.text = TOOL_HINTS.get(cursor_tool, "")
	elif cursor_quality != "normal" and cursor_item != "":
		hud.cursor_label.text = "Quality: %s · %s+wheel: change" % [cursor_quality.capitalize(), Settings.quality_wheel().capitalize()]
	elif cursor_item == "deconstruction-planner" or cursor_item == "upgrade-planner":
		hud.cursor_label.text = "Drag to mark · Shift+drag: cancel · Right click the planner in the inventory: its settings"
	elif cursor_item == "blueprint-book":
		hud.cursor_label.text = "Click to place the active blueprint · Shift+wheel: pages"
	else:
		hud.cursor_label.text = _build_refusal


## Filter what the cursor shows. Leave the gameplay ray and the remote view's rules alone.
func _hover_in_mist(pos: Vector2) -> bool:
	return remote_fog != null and remote_fog.has_method("exploring") and bool(remote_fog.exploring()) \
		and not bool(remote_fog.seen(pos))


## The info panel can retain a record during fast motion or while aiming for its pack button.
## A mover can cross the boundary after the hit, so recheck its current drawn position.
func _release_hidden_hover() -> void:
	var panel = hud.ui.entity_info
	if panel == null or not panel.visible or remote_fog == null or not remote_fog.has_method("exploring") \
			or not bool(remote_fog.exploring()):
		return
	var held := panel._seen_rec as WorldMirror.Rec
	if held == null:
		return
	var pos := held.pos
	if movers != null and held.key is String and held.key.begins_with("mover:"):
		var moving: Variant = movers.position_of(held.unit)
		if moving is Vector3:
			pos = Vector2(moving.x, moving.z)
	if not remote_fog.seen(pos):
		panel.show_entity(null)  # no mouse position, bypass the pack-button hold


func _update_ground() -> void:
	# (The 2D map covers the world: nothing in it is aimed at, not by first person's crosshair either.)
	over_gui = hud.ui.map_open() or (hud.ui.mouse_over_gui() and not rig.aims_center())
	var screen := _aim_screen()
	var p = rig.ground_point(screen)
	has_ground = p != null and not over_gui
	if has_ground:
		ground = Vector2(p.x, p.z)
	# Timed under --stutter-probe (world.prof, w_in_*): what under the mouse took Input's slow frames.
	var t0 := Time.get_ticks_usec()
	_aim_from(screen, p)
	# Non-buildable items and held modules pick entities under the mouse so clicking opens (or inserts modules).
	var picks := cursor_item == "" or not _cursor_is_buildable() or (cursor_tool == "" and hud.ui.model.is_module(cursor_item))
	hovered = _cursor_pick() if has_ground and picks and not _clean_shot else null
	if hovered != null and _hover_in_mist(hovered.pos):
		hovered = null
	world._prof("in_pick", t0)
	t0 = Time.get_ticks_usec()
	hovered_mover = []
	# In 3D (1st and 3rd person) a vehicle/rolling stock wins unless a foreground non-rail/non-ground entity is closer.
	if mover_pick_3d:
		if picks:
			hovered_mover = _nearer_than_aim(_mover_under_mouse())
	elif hovered == null or not _openable(hovered) or _ground_entity(hovered) or not _aim.is_empty():
		hovered_mover = _nearer_than_aim(_mover_under_mouse())
	if not hovered_mover.is_empty() and _hover_in_mist(hovered_mover[3]):
		hovered_mover = []
	if not hovered_mover.is_empty():
		hovered = null
		if (rig.aims_center() and fp_pick_models) or (mover_pick_3d and not has_ground and (not rig.aims_center() or fp_pick_models)):
			# The cursor on the vehicle looked at, even looking level (no ground under the aim).
			ground = hovered_mover[3]
			has_ground = true
	if wires != null:
		wires.highlight(hovered)
	var ore := hovered.proto_id if hovered != null and _is_resource(hovered) else 0
	if ore != _ore_hovered:
		_ore_hovered = ore
		if ore > 0 and bool(Settings.get_value("interface", "pipette_terrain")):
			DrillPick.ask_speeds(world.protos.entity(ore), world.protos, hud.ui.model)
	world._prof("in_mover", t0)
	t0 = Time.get_ticks_usec()
	var now_usec := t0
	var dt_s := float(now_usec - _last_hover_usec) / 1e6 if _last_hover_usec > 0 else 0.0
	_last_hover_usec = now_usec
	var cam_dir := rig.camera.global_basis.z if rig != null and rig.camera != null else Vector3.ZERO
	var hover_fast := false
	var focus_now: Vector2 = world.focus() if world != null else Vector2.INF
	var running := false
	var vp := get_viewport()
	var dpi_s := 1080.0 / maxf(1080.0, vp.get_visible_rect().size.y) if vp != null else 1.0
	var screen_norm := screen * dpi_s
	var last_screen_norm := _last_hover_screen * dpi_s if _last_hover_screen.is_finite() else Vector2.INF
	var nat := _nat()
	if nat != null:
		var flags: int = int(nat.call(&"hover_motion_fast", dt_s, cam_dir, _last_cam_dir, screen_norm,
			last_screen_norm, focus_now, _last_hover_focus, rig != null and rig.aims_center()))
		hover_fast = (flags & 1) != 0
		running = (flags & 2) != 0
	else:
		if dt_s > 0.0005 and dt_s < 0.25:
			if _last_cam_dir != Vector3.ZERO and cam_dir != Vector3.ZERO:
				if cam_dir.angle_to(_last_cam_dir) / dt_s > HOVER_FAST_TURN:
					hover_fast = true
			if not hover_fast and rig != null and not rig.aims_center() and last_screen_norm.is_finite():
				if screen_norm.distance_to(last_screen_norm) / dt_s > HOVER_FAST_MOUSE:
					hover_fast = true
		running = dt_s > 0.0005 and dt_s < 0.25 and _last_hover_focus.is_finite() and focus_now.is_finite() \
			and focus_now.distance_to(_last_hover_focus) / dt_s > HOVER_RUN_SPEED
	_last_cam_dir = cam_dir
	_last_hover_screen = screen if rig != null and not rig.aims_center() else Vector2.INF
	_last_hover_focus = focus_now
	self.hover_fast = hover_fast
	self.hover_running = running
	_release_hidden_hover()
	hud.ui.set_selected(_selected_entity(), hover_fast, running)
	world._prof("in_panel", t0)


## First person (K7): the entity the crosshair's ray meets before the ground (within AIM_RANGE) puts
## the cursor on it. `ground` moves inside its selection box, where the ray met it, so what picks
## there (the hover, mining and the bridge's sweep, Ctrl+click, Z, the wire tools) has that entity
## and not the ground behind or under it; building goes against the face looked at (build_point).
## `p` is the ray's ground point, or null (looking level or up).
func _aim_from(screen: Vector2, p) -> void:
	_aim = []
	_aim_ground = Vector2.INF
	if rig == null or not rig.aims_center() or not fp_pick_models or over_gui or _clean_shot:
		return
	var r := rig.ray(screen)
	var from: Vector3 = r[0]
	# An add-on's camera modifier (1.7) moves the eye: the reach is cut by as much, never grown.
	var limit := AIM_RANGE - rig.modifier_reach()
	if p != null:
		limit = minf(limit, from.distance_to(Vector3(p.x, GroundHeight.at(p.x, p.z), p.z)))
	_aim = AimPick.pick(world, from, r[1], limit)
	if _aim.is_empty():
		return
	var rect: Rect2 = _aim[4]
	var at: Vector3 = _aim[2]
	var inset := minf(0.05, minf(rect.size.x, rect.size.y) * 0.25)
	ground = Vector2(clampf(at.x, rect.position.x + inset, rect.end.x - inset), clampf(at.z, rect.position.y + inset, rect.end.y - inset))
	has_ground = true
	_aim_ground = ground


## Where the player aims on screen: the middle in first person or under an add-on's camera aiming at
## the centre (rig.aims_center, 1.7), else the mouse (as the UI sees it).
func _aim_screen() -> Vector2:
	return rig.aim_position() if rig.aims_center() else hud.ui.mouse_position()


## The entity the cursor is on: in first person the one the crosshair's ray met (K7), else the one
## under the ground point (world.gd pick()).
func _cursor_pick() -> WorldMirror.Rec:
	if not _aim.is_empty() and ground == _aim_ground:
		var r: WorldMirror.Rec = _aim[0]
		if world.entities.get(r.key) == r:
			return r
	return world.pick(ground)


## Where the cursor is at the height of elevated rails: its ray up from the ground by as much.
func _deck_point() -> Vector2:
	if rig == null or not has_ground:
		return ground
	var screen := _aim_screen()
	var dir: Vector3 = rig.ray(screen)[1]
	var p = rig.ground_point(screen)
	if p == null or dir.y > -0.05:
		return ground
	var up: Vector3 = p + dir * (ModelLibrary.ELEVATED_TRACK / dir.y)
	return Vector2(up.x, up.z)


## Where the held entity is built: the cursor's ground point; in first person with the crosshair on
## the side of something (K7), just out from that face, as far as the held entity reaches that way,
## so it goes beside what is looked at (as games place against a face). On a top (a belt, the
## ground) it stays where the ray met it: fast-replace there, or red over what is in the way.
func build_point() -> Vector2:
	var stock := _stock_to_replace()
	if not stock.is_empty():
		return Vector2(stock[2]) / 256.0  # B7: on the stock it replaces (the mod finds it under its position)
	if _aim.is_empty() or ground != _aim_ground:
		return ground
	var n: Vector3 = _aim[3]
	if absf(n.y) > 0.5:
		return ground
	var proto: ProtoDB.EntityProto = world.protos.placed_entity(cursor_item) if cursor_item != "" else null
	var size := Vector2i.ONE if proto == null else proto.tile_size
	var at: Vector3 = _aim[2]
	var nat := _nat()
	if nat != null:
		return nat.call(&"build_point_offset", at, n, size, build_dir, ground)
	if build_dir == 4 or build_dir == 12:
		size = Vector2i(size.y, size.x)
	var half := (size.x if absf(n.x) > 0.5 else size.y) * 0.5
	return Vector2(at.x, at.z) + Vector2(n.x, n.z) * half


## B7: the locomotive or wagon under the mouse that the held one, of the same type, would stand in
## for (pick_ray's [unit, proto, fixed position, centre, half size, yaw, ...]), or []. The mod decides
## whether it is a fast replace (another quality, or another prototype of its fast-replace group).
func _stock_to_replace() -> Array:
	if not stock_replace or cursor_tool != "" or cursor_item == "":
		return []
	var held: ProtoDB.EntityProto = world.protos.placed_entity(cursor_item) if world != null and world.protos != null else null
	if held == null or not ROLLING_STOCK.has(held.type):
		return []
	if stock_pick_for_test != null:
		var hit: Array = stock_pick_for_test
		return hit if not hit.is_empty() and _mover_type(hit) == held.type else []
	if movers == null or rig == null or over_gui or _clean_shot:
		return []
	var r := rig.ray(_aim_screen())
	return _nearer_than_aim(movers.pick_ray(r[0], r[1], [held.type]))


## A mover the mouse's ray hit (MoverLayer.pick_ray), or [] when a foreground 3D world entity
## stands in front of it along the view ray.
func _nearer_than_aim(m: Array) -> Array:
	if m.is_empty() or m.size() <= 6:
		return m
	var dist := float(m[6])
	if not _aim.is_empty():
		var aim_rec: WorldMirror.Rec = _aim[0]
		if not (mover_pick_3d and _is_rail_or_ground(aim_rec)) and dist > float(_aim[1]):
			return []
		return m
	if mover_pick_3d and rig != null and world != null and not (rig.aims_center() and fp_pick_models):
		var screen := _aim_screen()
		var r := rig.ray(screen)
		var ray_from: Vector3 = r[0]
		var ray_dir: Vector3 = r[1]
		var hit := AimPick.pick(world, ray_from, ray_dir, dist)
		if not hit.is_empty():
			var hit_rec: WorldMirror.Rec = hit[0]
			if not _is_rail_or_ground(hit_rec) and dist > float(hit[1]) + 0.05:
				return []
	return m


func _update_walk(delta: float) -> void:
	var remote_driving: bool = hud != null and hud.ui != null and int(hud.ui.remote_drive_unit) != 0
	if (avatar != null and avatar.vehicle != 0) or remote_driving:
		if hud.ui.remote and not remote_driving:
			_pan_remote_view(delta)
		_update_drive(delta)
		return
	_drive_code = 0
	_drive_hd = -1
	# WASD moves the map while it is open, not the character; the console takes the keys too.
	var input := Vector2.ZERO if _keys_elsewhere() else Input.get_vector("move_left", "move_right", "move_down", "move_up")
	if hud.ui.remote:  # remote view: WASD moves the view
		_pan_remote_view(delta)
		input = Vector2.ZERO
	if input.length() <= 0.2 and not (_keys_elsewhere() or hud.ui.remote):
		input = _stick()
	var dir := -1
	var turn := -1
	var nat := _nat()
	if nat != null:
		var dt_enc: PackedInt32Array = nat.call(&"walk_input_encode", input, rig.ground_right(), rig.ground_forward())
		dir = dt_enc[0]
		turn = dt_enc[1]
	elif input.length() > 0.2:
		var world_dir := rig.ground_right() * input.x + rig.ground_forward() * input.y
		var angle := atan2(world_dir.x, -world_dir.z)  # clockwise from north
		dir = posmod(int(round(angle / (TAU / 8.0))), 8) * 2
		# B7: any angle, in thousandths of a turn; the mod steps between Factorio's 8 ways to follow it.
		turn = posmod(int(round(angle / TAU * 1000.0)), 1000)
	_walk_timer -= delta
	var turned := turn >= 0 and _walk_turn >= 0 and absi(posmod(turn - _walk_turn + 500, 1000) - 500) >= TURN_STEP
	if dir != _walk_dir or turned or (turn >= 0) != (_walk_turn >= 0) or (dir >= 0 and _walk_timer <= 0.0):
		Bridge.send({"t": "walk", "d": dir, "a": turn} if turn >= 0 else {"t": "walk", "d": dir})
		_walk_dir = dir
		_walk_turn = turn
		_walk_timer = REPEAT


## The movement keys and the stick are not the character's, nor the vehicle's: something is being typed, or the map or
## the space map covers the world.
func _keys_elsewhere() -> bool:
	return hud.ui.typing() or hud.ui.map_open() or hud.ui.space_map.is_open()


## WASD in the 3D remote view, on foot or sitting in something: the view moves. (No key held: it goes on
## following what it follows, pan_remote ends that.)
func _pan_remote_view(delta: float) -> void:
	var input := Vector2.ZERO if _keys_elsewhere() else Input.get_vector("move_left", "move_right", "move_down", "move_up")
	if input == Vector2.ZERO:
		return
	var pan := rig.ground_right() * input.x + rig.ground_forward() * input.y
	hud.ui.pan_remote(Vector2(pan.x, pan.z) * 40.0 * delta * (3.0 if Input.is_key_pressed(KEY_SHIFT) else 1.0))


## A gamepad's left stick, as the move actions' vector (up positive), or zero.
func _stick() -> Vector2:
	var pads = joypads_for_test
	if pads == null:
		pads = []
		for pad in Input.get_connected_joypads():
			pads.append({"id": pad, "known": Input.is_joy_known(pad),
				"v": Vector2(Input.get_joy_axis(pad, JOY_AXIS_LEFT_X), -Input.get_joy_axis(pad, JOY_AXIS_LEFT_Y))})
	return stick_of(pads, _sticks_centred)


## The stick that walks among `pads` ([{id, known, v}]), or zero. Only a pad Godot maps as a
## gamepad (Input.is_joy_known): an unknown device's first two axes aren't a stick. The owner's
## Thrustmaster sim pedals are one, resting at -1, and walked the character off (due west on
## Zenith Test, 2,500 tiles in 140 s) for as long as the client ran. And only once its
## stick was seen centred since it was plugged in (`centred`, kept by the caller), so a mapped
## device resting off centre doesn't walk either.
static func stick_of(pads: Array, centred: Dictionary) -> Vector2:
	var out := Vector2.ZERO
	var present := {}
	for pad in pads:
		present[pad.id] = true
		var v: Vector2 = pad.v
		if not pad.known:
			continue
		if v.length() <= STICK_DEAD_ZONE:
			centred[pad.id] = true
		elif centred.has(pad.id) and out == Vector2.ZERO:
			out = v
	for id in centred.keys():
		if not present.has(id):
			centred.erase(id)  # unplugged: whatever comes in under its id starts unseen
	return out


## In a vehicle (or remotely driving a locomotive, R4): Steering mode uses W/S accelerate/reverse
## and A/D steer relative to the vehicle; Heading mode (R5) turns and accelerates toward the pressed
## screen/camera direction (`hd`, thousandths of a turn clockwise from north).
## With the map, the space map or the remote view open the keys are the view's, as in Factorio: the vehicle sat in gets none
## (one `drive` with nothing held, then it coasts; an automatic train stays automatic). A locomotive driven
## from the remote view keeps them.
func _update_drive(delta: float) -> void:
	_walk_dir = -2  # walking resumes with a fresh command after getting out
	var rd_unit: int = hud.ui.remote_drive_unit if (hud != null and hud.ui != null) else 0
	var a := 0
	var s := 0
	var hd := -1
	var no_keys: bool = _keys_elsewhere() or (hud.ui.remote and rd_unit == 0)
	if Settings.vehicle_driving_mode() == "heading" and _heading_vehicle(rd_unit):
		var input := Vector2.ZERO if no_keys else Input.get_vector("move_left", "move_right", "move_down", "move_up")
		if input.length() <= 0.2 and not no_keys:
			input = _stick()
		if input.length() > 0.2 and rig != null:
			var world_dir: Vector3 = rig.ground_right() * input.x + rig.ground_forward() * input.y
			var angle := atan2(world_dir.x, -world_dir.z)  # clockwise from north
			hd = posmod(int(round(angle / TAU * 1000.0)), 1000)
			a = 1
	else:
		var forward := 0.0 if no_keys else Input.get_axis("move_down", "move_up")
		if forward > 0.2:
			a = 1
		elif forward < -0.2:
			a = 3
		var steer := 0.0 if no_keys else Input.get_axis("move_left", "move_right")
		if steer > 0.2:
			s = 1
		elif steer < -0.2:
			s = -1
	var code := a * 3 + s
	_walk_timer -= delta
	var turned := hd >= 0 and _drive_hd >= 0 and absi(posmod(hd - _drive_hd + 500, 1000) - 500) >= TURN_STEP
	var active := code != 0 or hd >= 0
	if code != _drive_code or turned or (hd >= 0) != (_drive_hd >= 0) or (active and _walk_timer <= 0.0):
		var msg := {"t": "drive", "a": a, "s": s}
		if hd >= 0:
			msg["hd"] = hd
		if Settings.vehicle_brake_hold():
			msg["h"] = 1  # the mod brakes to a stop against the motion and holds there (driving.lua)
		if rd_unit != 0:
			msg["rd"] = 1
			msg["rv"] = 1  # in the remote view (the bridge refuses a remote drive from anywhere else)
			msg["u"] = rd_unit
			var rpos = movers.position_of(rd_unit) if movers != null else null
			if rpos is Vector3:
				msg["x"] = roundi((rpos as Vector3).x * 256.0)
				msg["y"] = roundi((rpos as Vector3).z * 256.0)
			if hud.ui.remote_drive_si > 0:
				msg["si"] = hud.ui.remote_drive_si
		Bridge.send(msg)
		_drive_code = code
		_drive_hd = hd
		_walk_timer = REPEAT


## Heading mode (R5) is for cars and tanks only: locomotives (remote driving included) and the spidertron
## keep plain steering input, as Factorio shows no heading mode for them.
func _heading_vehicle(rd_unit: int) -> bool:
	if rd_unit != 0 or avatar == null or avatar.vehicle == 0 or movers == null or world == null:
		return false
	var proto: ProtoDB.EntityProto = world.protos.entity(movers.proto_id_of(avatar.vehicle))
	return proto != null and proto.type == "car"


func _update_mining(delta: float) -> void:
	# The entity being mined went away: it was mined, so undo can put a ghost back.
	if _mine_target != null and not world.entities.has(_mine_target.key):
		var proto: ProtoDB.EntityProto = world.protos.entity(_mine_target.proto_id)
		var item := item_for(_mine_target)
		if proto != null and item != "" and proto.type != "resource" and _mine_target.unit > 0:
			_remember({"do": "mine", "item": item, "x": _mine_target.pos.x, "y": _mine_target.pos.y, "d": _mine_target.dir})
		_mine_target = null
	if not _rmb_down:
		_remote_marked = null
		_remote_marked_mover = 0
		_mine_key = null
		if _mining:
			Bridge.send({"t": "mine_stop"})
			_mining = false
			_mine_target = null
		if avatar != null:
			avatar.mine_hint_clear()
		_reach_refused_key = null
		_refused_protos.clear()
		_mining_forbidden = false
		return
	if not tile_brush.use_of(cursor_item).is_empty() and cursor_tool == "":
		# A tile in hand: the right button mines the placed tiles under the brush, as in Factorio.
		if has_ground and not hud.ui.remote:
			tile_brush.mine(ground, delta)
		return
	_mine_timer -= delta
	# Ghosts go at once, as in Factorio (I6): one under the mouse is hidden here this frame and the
	# mod removes it on its next tick (its `del` confirms; predicted.gd shows it again if none
	# comes), and the next ghost the drag crosses doesn't wait for the repeat.
	if has_ground and not hud.ui.remote:
		var g: WorldMirror.Rec = _cursor_pick()
		if g != null and (g.extra.has("gh") or g.extra.has("tg")) and _in_reach(g.pos, Vector2i.ONE):
			if predicted != null:
				predicted.remove_ghost(g)
			Bridge.send({"t": "mine", "u": g.unit, "p": g.proto_id, "x": g.fixed.x, "y": g.fixed.y})
			_mining = true
			_mine_target = null  # a ghost mined is no building to undo
			_mine_timer = REPEAT
			return
		# J18: an item lying on the ground goes the same way (its mining time is a tick or two), over
		# ore but under belts and buildings, as Factorio's selection priorities have it.
		if (g == null or _is_resource(g)) and _take_ground_item():
			return
	# Issue #10: a train or car stands over rails and ground the world's pick would find instead, so
	# the vehicle under the mouse comes first, as for hover, and goes by its unit number.
	var mover := _mineable_mover_under_mouse() if (has_ground or mover_pick_3d) else []
	if not has_ground and mover.is_empty():
		return
	var target: WorldMirror.Rec = _cursor_pick() if (has_ground and mover.is_empty()) else null
	# J26: what is under the mouse is looked at every frame and a new target goes at once (it waited
	# for the next repeat, so a quick sweep across a belt line left belts out); the repeat keeps the
	# button held. Factorio mines what is selected, starting again on a new target.
	var key: Variant = null
	if not mover.is_empty():
		key = "m%d" % int(mover[0])
	elif target != null:
		key = target.key
	if _mine_timer > 0.0 and typeof(key) == typeof(_mine_key) and key == _mine_key:
		return
	_mine_timer = REPEAT
	_mine_key = key
	if hud.ui.remote:
		# Remote view can't reach anything: mining marks it for deconstruction instead (Factorio 2.0).
		if not mover.is_empty():
			if _remote_marked_mover != int(mover[0]):
				_remote_marked_mover = int(mover[0])
				var c: Vector2 = mover[3]
				Bridge.send({"t": "decon", "i": 0, "x1": int((c.x - 0.1) * 256.0), "y1": int((c.y - 0.1) * 256.0),
					"x2": int((c.x + 0.1) * 256.0), "y2": int((c.y + 0.1) * 256.0), "u": int(mover[0]), "p": int(mover[1])})
			return
		if target != null and target != _remote_marked:
			_remote_marked = target
			_mark_for_deconstruction(target)
		return
	if not mover.is_empty():
		var at: Vector2i = mover[2]
		var m_pos: Vector2 = mover[3]
		Bridge.send(_with_offset({"t": "mine", "u": int(mover[0]), "p": int(mover[1]), "x": at.x, "y": at.y}, ground if has_ground else m_pos))
		_mining = true
		_mine_target = null
		_hint_swing(key, m_pos, int(mover[1]), mover_in_reach(mover) if hand_reach else mine_in_reach(m_pos, false))
		return
	if target != null:
		Bridge.send(_with_offset({"t": "mine", "u": target.unit, "p": target.proto_id, "x": target.fixed.x, "y": target.fixed.y}))
		_mining = true
		_mine_target = target
		_hint_swing(key, target.pos, target.proto_id, hand_in_reach(world.protos.entity(target.proto_id), target.pos, target.dir) \
			if hand_reach else mine_in_reach(target.pos, _is_resource(target)))
		return
	# Nothing under the mouse: where it is, so the bridge mines what the walking character brings under
	# it (J26: the cursor stays put on the screen while the view follows the character).
	var none := _with_offset({"t": "mine", "n": 1})
	if none.has("ox"):
		Bridge.send(none)
		_mining = true
		_mine_target = null


## Issue #24: the swing's hint for a `mine` just sent at `at` (prototype `proto`): given only within the
## bridge's reach and not at a target or kind it refused (MINE_REFUSALS); otherwise any hint goes, so
## nothing swings (the `mine` is still sent, and the bridge says why as Factorio does).
func _hint_swing(key: Variant, at: Vector2, proto: int, near: bool) -> void:
	_mine_proto = proto
	if avatar == null:
		return
	if not mine_reach_check:
		avatar.mine_hint(at)
		return
	var me := _character_at()
	if _reach_refused_key != null and (typeof(key) != typeof(_reach_refused_key) or key != _reach_refused_key
			or (_refused_for_reach and (me == Vector2.INF or me.distance_to(_reach_refused_at) > REFUSED_MOVE))):
		_reach_refused_key = null
	if _reach_refused_key == null and not _mining_forbidden and not _refused_protos.has(proto) and near:
		avatar.mine_hint(at)
	else:
		avatar.mine_hint_clear()


## How far the character may move before a target refused as out of reach is tried again (tiles).
const REFUSED_MOVE := 0.25
## Factorio 2.1's character without bonuses (base's character prototype): reach_distance 10 and
## resource_reach_distance 2.7, until the bridge's `cinfo` gives the character's own.
const MINE_REACH := 10.0
const MINE_RESOURCE_REACH := 2.7


## Within the bridge's reach for mining by hand (puppet.lua can_hand_mine): the character's
## resource_reach_distance for a resource (to the ore's edge), else its reach_distance and a little, from
## the character to the target's middle. No character known: in reach (the bridge decides).
func mine_in_reach(at: Vector2, resource: bool) -> bool:
	var me := _character_at()
	if me == Vector2.INF:
		return true
	var reach := MINE_RESOURCE_REACH if resource else MINE_REACH
	if hud != null and hud.ui != null and hud.ui.model != null:
		reach = hud.ui.model.mine_reach(resource)
	if resource:
		var off := (at - me).abs() - Vector2(ORE_EDGE, ORE_EDGE)
		return Vector2(maxf(off.x, 0.0), maxf(off.y, 0.0)).length() <= reach
	return me.distance_to(at) <= reach + MINE_EDGE


## What the character takes from the ground itself: within its resource reach, as the game measures it (puppet.lua
## can_hand_mine). A plant is a tree to the game.
const GATHERED := {"resource": true, "tree": true, "plant": true, "simple-entity": true}


## Whether the character's hand reaches an entity as the game tells it (LuaControl.can_reach_entity): from the
## character to the edge of the entity's collision box. No character known: yes (the bridge decides).
func hand_in_reach(proto: ProtoDB.EntityProto, pos: Vector2, dir: int) -> bool:
	var me := _character_at()
	if me == Vector2.INF or proto == null:
		return true
	var gathered := GATHERED.has(proto.type)
	var reach := MINE_RESOURCE_REACH if gathered else MINE_REACH
	if hud != null and hud.ui != null and hud.ui.model != null:
		reach = hud.ui.model.mine_reach(gathered)
	var box := _solid_rect(proto, pos, dir)
	if proto.type == "resource" and not _xprops(proto).has("cb") and proto.tile_size == Vector2i.ONE:
		box = Rect2(pos, Vector2.ZERO).grow(ORE_EDGE)  # (before the bridge's `eprops`)
	return me.distance_to(me.clamp(box.position, box.end)) <= reach


## The same for a vehicle, wagon or whatever else moves (movers.gd pick_ray's row: [unit, prototype, _, middle, half its
## selection box, turn, ...]), its collision box turned as it stands.
func mover_in_reach(mover: Array) -> bool:
	var me := _character_at()
	if me == Vector2.INF or mover.size() < 6:
		return true
	var proto: ProtoDB.EntityProto = world.protos.entity(int(mover[1]))
	var half: Vector2 = mover[4]
	var cb: Variant = _xprops(proto).get("cb") if proto != null else null
	if cb is Array and (cb as Array).size() == 4:
		half = Vector2(float(cb[2]) - float(cb[0]), float(cb[3]) - float(cb[1])) * 0.5
	var away := me - (mover[3] as Vector2)
	var local := Vector3(away.x, 0.0, away.y).rotated(Vector3.UP, -float(mover[5]))
	var reach := MINE_REACH
	if hud != null and hud.ui != null and hud.ui.model != null:
		reach = hud.ui.model.mine_reach(false)
	return Vector2(maxf(absf(local.x) - half.x, 0.0), maxf(absf(local.z) - half.y, 0.0)).length() <= reach


## What is under the mouse is past the character's hand: Factorio's corners say so. Not from the remote view and not for
## ghosts, which have no reach.
func _hovered_too_far() -> bool:
	if not hand_reach or hud.ui.remote:
		return false
	if hovered == null:
		return not hovered_mover.is_empty() and not mover_in_reach(hovered_mover)
	if hovered.extra.has("gh") or hovered.extra.has("tg"):
		return false
	return not hand_in_reach(world.protos.entity(hovered.proto_id), hovered.pos, hovered.dir)


func _character_at() -> Vector2:
	if avatar != null:
		return avatar.ground_position()
	return character_at_for_test


## A message from the bridge (`msg`, main.gd). Issue #24: a refusal of the hand mine held
## (MINE_REFUSALS) stops the swing at once and keeps it stopped: out of reach while the button stays on
## that target and the character stands; "Can't mine that" while it stays on that target; a kind that
## needs a drill or pump for every entity of it until the button is let go.
## `forbidden`: the player's permission group refused the mining.
func heard_message(text: String, forbidden := false) -> void:
	if forbidden and mine_reach_check and _rmb_down and _mining:
		_mining_forbidden = true
		if avatar != null:
			avatar.mine_hint_clear()
		return
	if not mine_reach_check or not MINE_REFUSALS.has(text) or not _rmb_down or not _mining or _mine_key == null:
		return
	var what: String = MINE_REFUSALS[text]
	if what == "kind" and _mine_proto > 0:
		_refused_protos[_mine_proto] = true
	_reach_refused_key = _mine_key
	_reach_refused_at = _character_at()
	_refused_for_reach = what == "reach"
	if avatar != null:
		avatar.mine_hint_clear()


## A `mine` with the cursor's place from the character as drawn (`ox`, `oy`, 1/256 tiles), which
## the bridge's sweep follows each tick (J26: the view, and with it a still cursor, goes with the
## character; in first person the aim does). As it was without a character.
func _with_offset(cmd: Dictionary, cursor_pos: Vector2 = ground) -> Dictionary:
	var me := character_at_for_test
	if avatar != null:
		me = avatar.ground_position()
	if me == Vector2.INF:
		return cmd
	cmd["ox"] = int(roundf((cursor_pos.x - me.x) * 256.0))
	cmd["oy"] = int(roundf((cursor_pos.y - me.y) * 256.0))
	return cmd


func _is_resource(r: WorldMirror.Rec) -> bool:
	var proto: ProtoDB.EntityProto = world.protos.entity(r.proto_id)
	return proto != null and proto.type == "resource"


## The item lying under the mouse, in reach, picked up (`mine` `gi`) and hidden at once (J18): true
## when there was one.
func _take_ground_item() -> bool:
	if ground_items == null:
		return false
	var item: Array = ground_items.item_at(ground)
	if item.is_empty():
		return false
	var at: Vector2i = item[0]
	if not _in_reach(Vector2(at) / 256.0, Vector2i.ONE) or not _mineable_mover_under_mouse().is_empty():
		return false
	Bridge.send({"t": "mine", "gi": 1, "x": at.x, "y": at.y})
	ground_items.take(at)
	_mining = true
	_mine_target = null
	return true


## Marks one entity for deconstruction (the area under its middle), as mining it in remote view does.
func _mark_for_deconstruction(target: WorldMirror.Rec) -> void:
	var c: Vector2 = target.pos
	Bridge.send({"t": "decon", "i": 0, "x1": int((c.x - 0.1) * 256.0), "y1": int((c.y - 0.1) * 256.0),
		"x2": int((c.x + 0.1) * 256.0), "y2": int((c.y + 0.1) * 256.0)})


## Holding F picks up items on the ground around the character, like in Factorio.
## Polled, so a release over the HUD (or the key going to a text box) still stops it. Exact (pickup_exact):
## Godot keeps whether the last F event matched exactly, so F pressed under Ctrl stays not picking when Ctrl
## is let go, until F is pressed again; Ctrl pressed while F is held doesn't stop it either.
func _update_pickup(delta: float) -> void:
	_pickup_timer -= delta
	var held := (Controls.held("pick_up", pickup_exact) and not hud.ui.typing()) or _truth_picking
	if held and _pickup_timer <= 0.0:
		Bridge.send({"t": "pickup"})
		_pickup_timer = REPEAT
		_pickup_held = true
	elif not held and _pickup_held:
		_pickup_held = false
		if pickup_stop:
			Bridge.send({"t": "pickup_stop"})
			_pickup_timer = 0.0  # pressed again, it picks at once


## Z drops one of the held item where the mouse is; held down it keeps dropping, like Factorio.
func _update_drop(delta: float) -> void:
	_drop_timer -= delta
	if not Controls.held("drop_item", true) or hud.ui.typing():
		_drop_timer = 0.0
		return
	if _drop_timer > 0.0:
		return
	_drop_timer = REPEAT
	if cursor_item == "" or cursor_tool != "" or not has_ground:
		return
	if hud.ui.remote and not _in_reach(ground, Vector2i.ONE):
		ActionSounds.refuse(hud, "Out of reach", false)  # the mod refuses; no predicted item on a belt far away
		return
	_drop_at(cursor_item, ground, true)


## One Z drop of `item` at `at` (Factorio tiles): the bridge's `drop`, the sound, the flight and the belt's prediction.
## `held`: from the cursor's own stack (L7's `hs`); the belt truth test's scripted drops (`_truth_drop`) are not.
func _drop_at(item: String, at: Vector2, held: bool) -> void:
	var cmd := {"t": "drop", "item": item, "x": int(at.x * 256.0), "y": int(at.y * 256.0)}
	# L7: out of the held stack's own slot, as Factorio drops from the cursor (not another stack of it).
	var hs: int = hud.ui.build_slot() if held else 0
	if hs > 0:
		cmd["hs"] = hs
		var hr: String = hud.ui.held_role()
		if hr != "" and hr != "main":
			cmd["hr"] = hr
	Bridge.send(avatar.with_tick(cmd) if avatar != null else cmd)
	hud.ui.item_dropped(item, at)  # W4: Factorio's drop_item sound
	var flight := -1
	if zdrop_anim:
		var secs := 0.0
		if belt_items != null:
			secs = belt_items.drop_flight_seconds(at)
			if belt_items.drop_flyer == null:
				belt_items.drop_flyer = hud.ui.flying
		flight = hud.ui.drop_flight(item, at, secs)
	if belt_items != null and world != null:
		belt_items.predict_drop(world.protos.item_id(item), at.x, at.y, flight)


## (tools/belt_truth.py, testing only: --belt-truth-cmd's `zdrop <item> <x> <y>`, belt_truth_log.gd's drop_hook) A Z
## drop the test asks for, through the same code as the key's (_drop_at: the bridge's `drop`, the flight, the belt
## simulation's stand-in), at a place in Factorio tiles; the character must hold the item in its main inventory (the
## test inserts it). The key's own checks (cursor, reach, typing) are left out.
func _truth_drop(item: String, x: float, y: float) -> String:
	if world == null or hud == null:
		return "no world"
	_drop_at(item, Vector2(x, y), false)
	return "dropped"


## (tools/belt_truth.py, testing only: --belt-truth-cmd's `fpick on|off`, belt_truth_log.gd's pick_hook) F held or let go
## through the key's own path (_update_pickup: the bridge's `pickup` every REPEAT while held, `pickup_stop` on letting go).
func _truth_pick(on: bool) -> String:
	if world == null or hud == null:
		return "no world"
	_truth_picking = on
	return "held" if on else "let go"


## Like Factorio: Space shoots at enemies near the character (the game picks the target), Shift+Space
## (1.1's C) at whatever is under the cursor. Both with exactly their modifiers: Shift+Space never
## shoots at enemies, even where it can't shoot at the cursor (a screen open, no ground).
func _update_shooting(delta: float) -> void:
	var mode := -1
	if not hud.ui.typing():
		if Controls.held("shoot_cursor", true) and has_ground and not hud.ui.is_open():
			mode = 1
		elif Controls.held("shoot_enemies", true):
			mode = 0
	if combat != null:
		combat.aim_mode = mode
		combat.aim = ground
	_shoot_timer -= delta
	if mode != _shoot_mode or (mode >= 0 and _shoot_timer <= 0.0):
		Bridge.send({"t": "shoot", "m": mode, "x": int(ground.x * 256.0), "y": int(ground.y * 256.0)})
		_shoot_mode = mode
		_shoot_timer = REPEAT


## K13: the left button held with a repair tool in the hand repairs the building under the mouse, as in
## Factorio: `repair` for it, again every REPEAT while the button stays on it (the bridge holds a command
## 30 ticks) and at once when the mouse comes onto another; `repair` without a target as the button lets
## go or the mouse leaves it. The bridge decides what may be mended (damaged, the character's force, in
## reach) and mends it at the pack's speed; the health bar rises from its `hp`.
## N4: vehicles and wagons too, as Factorio mends them: they are movers, not the world's records, so
## they are picked by their own box (MoverLayer.pick_ray, which hovered_mover skips with an item held)
## and win over the rail or ground under them.
func _update_repair(delta: float) -> void:
	var unit := 0
	var proto_id := 0
	var at := Vector2i.ZERO
	if _lmb_down and cursor_tool == "" and (has_ground or mover_pick_3d) and not hud.ui.remote and hud.ui.model.is_repair_tool(cursor_item):
		var m := _repairable_mover_under_mouse()
		if not m.is_empty():
			unit = int(m[0])
			proto_id = int(m[1])
			at = m[2]
		elif has_ground:
			var target: WorldMirror.Rec = _cursor_pick()
			if target != null and target.unit > 0:
				unit = target.unit
				proto_id = target.proto_id
				at = target.fixed
	if unit <= 0:
		if repair_unit != 0:
			repair_unit = 0
			Bridge.send({"t": "repair"})
		return
	_repair_timer -= delta
	if unit == repair_unit and _repair_timer > 0.0:
		return
	repair_unit = unit
	_repair_timer = REPEAT
	var cmd := {"t": "repair", "u": unit, "p": proto_id, "x": at.x, "y": at.y, "item": cursor_item}
	if cursor_quality != "normal":
		cmd["q"] = cursor_quality
	var hs: int = hud.ui.build_slot()
	if hs > 0:
		cmd["hs"] = hs  # the held stack's own slot: its packs are used first, as the hand's
	Bridge.send(cmd)


func _next_gun() -> void:
	var n := hud.guns.size()
	for step in range(1, n + 1):
		var i := posmod(hud.selected_gun - 1 + step, n)
		var slot = hud.guns[i]
		# Factorio only switches to a weapon that has ammo ("the weapon to change to must have ammo").
		if slot is Array and slot.size() >= 3 and str(slot[0]) != "" and int(slot[2]) > 0:
			if i + 1 != hud.selected_gun:
				Bridge.send({"t": "gun", "i": i + 1})
				ActionSounds.play("switch_gun")
			return


## Whether a selection is the tool's second one (Shift: cancel the marks). Ctrl+Shift with a deconstruction planner is
## Factorio's super forced selection, which marks everything, tiles and what lies under them too.
static func alt_select(kind: String, shift: bool, ctrl: bool) -> bool:
	return shift and not (ctrl and kind == "decon")


## alt_select of the selection being dragged, for its box and for what it does. Ctrl counts too when only the drag began
## with it: it is often let go before the button, as with a super-forced build.
func selecting_alt() -> bool:
	return alt_select(selection_kind(), Input.is_key_pressed(KEY_SHIFT), Input.is_key_pressed(KEY_CTRL) or _lmb_super)


## Makes a `decon` super-forced (`sf`): one that doesn't cancel though Shift is held, or was as the drag began.
func _force_decon(cmd: Dictionary) -> void:
	if int(cmd["cancel"]) == 0 and (_lmb_super or Input.is_key_pressed(KEY_SHIFT)):
		cmd["sf"] = 1


## A planner used on release, over the dragged area (Shift: cancel the marks; an upgrade planner's
## right-drag: downgrade).
func _use_planner(cancel: bool, reverse := false) -> void:
	var slot := planner_slot()
	if slot == 0:
		ActionSounds.refuse(hud, "You have no %s" % cursor_item)
		return
	var at := ground * 256.0
	var from := (_reverse_from if reverse else _drag_from) * 256.0
	var cmd := {"t": "decon" if cursor_item == "deconstruction-planner" else "upgrade", "i": slot,
		"x1": int(from.x), "y1": int(from.y), "x2": int(at.x), "y2": int(at.y), "cancel": 1 if cancel else 0}
	if reverse:
		cmd["down"] = 1
	elif cmd["t"] == "decon":
		_force_decon(cmd)
	hud.ui.planners.use_held(slot, cmd)


## Factorio's build mode for a click: 0 normal, 1 forced (Shift), 2 super-forced (Ctrl+Shift).
static func build_mode_of(shift: bool, ctrl: bool) -> int:
	return (2 if ctrl else 1) if shift else 0


## Places the held blueprint (a book: its active page) centred at `at`: mode 0 normal (a click), 1
## forced (Shift), 2 super-forced (Ctrl+Shift), Factorio's build modes.
func place_blueprint(at: Vector2, mode: int) -> void:
	var slot := planner_slot()
	if slot == 0:
		ActionSounds.refuse(hud, "You have no %s" % cursor_item)
		return
	var cmd := {"t": "blueprint", "i": slot, "x": roundi(at.x * 256.0), "y": roundi(at.y * 256.0), "d": build_dir, "bm": mode}
	if mode == 2:
		cmd["sf"] = 1
	cmd["st"] = _stroke_id()
	if build_mirror:
		cmd["m"] = 1  # H / V: the mod places a mirrored copy (V is this turned half way round)
	hud.ui.planners.use_held(slot, cmd)


## The `st` of what is placed or pasted now: a click has a new one, a drag's further ones (they have its axis) the same.
func _stroke_id() -> int:
	if _bp_axis == Vector2.ZERO:
		_bp_stroke += 1
	return _bp_stroke


## Where the held blueprint goes for the mouse at `at`, as the mod is told: its middle where the
## mouse is, moved as little as puts its entities on the tile grid (the clipboard's rule, #21: Factorio
## pastes there, and a middle already on the grid stays where it is sent; the preview is drawn
## there), or with absolute snap to grid on its grid (the world's grid, moved by its offset; the
## preview then from blueprint_preview_centre).
func blueprint_anchor(at: Vector2) -> Vector2:
	var snap: Dictionary = hud.ui.planners.held_snap()
	if not snap.is_empty() and bool(snap.get("absolute", false)):
		var grid: Vector2 = snap["grid"]
		var offset: Vector2 = snap["offset"]
		var cell := ((at - offset) / grid).floor() * grid + offset
		return cell + (grid * 0.5).round()
	var entries: Array = hud.ui.planners.held_preview(world.protos)
	if not entries.is_empty():
		return _paste_centre_at(at, entries[0], build_dir / 4)
	var tiles: Array = hud.ui.planners.held_preview_tiles()
	if not tiles.is_empty():
		# Tiles alone: the first one's middle on a tile's middle.
		var first := (tiles[0] as Vector2) + Vector2(0.5, 0.5)
		for t in build_dir / 4:
			first = Vector2(-first.y, first.x)
		var on := at + first
		return Vector2(floorf(on.x) + 0.5, floorf(on.y) + 0.5) - first
	return Vector2(roundf(at.x), roundf(at.y))


## Where the held blueprint's preview has its middle for the mouse at `at`: blueprint_anchor, and with
## absolute snapping where its entities were drawn round that anchor before K11 (held_shift).
func blueprint_preview_centre(at: Vector2) -> Vector2:
	var snap: Dictionary = hud.ui.planners.held_snap()
	if not snap.is_empty() and bool(snap.get("absolute", false)):
		if blueprint_nudge:
			# B4: what 2.1.24 builds (a headless check): each entity at its blueprint position from the
			# grid cell's corner, so a move of its entities or grid shows.
			var grid: Vector2 = snap["grid"]
			return blueprint_anchor(at) - (grid * 0.5).round() + hud.ui.planners.held_mid()
		return blueprint_anchor(at) + hud.ui.planners.held_shift()
	return blueprint_anchor(at)


## Dragging with a blueprint: placed again every step along the drag's axis, as Factorio does. The
## clipboard too, with Settings' interface/paste_drag.
func _update_blueprint_drag() -> void:
	if _bp_last == Vector2.INF or not _lmb_down or not has_ground or not (cursor_item in ["blueprint", "blueprint-book"]):
		return
	var pasting := cursor_tool == "paste"
	var step := Vector2(hud.ui.planners.entries_step(world.protos, hud.ui.model.clipboard, build_dir) if pasting
		else hud.ui.planners.held_step(world.protos, build_dir))
	if step.x <= 0 or step.y <= 0:
		return
	var d := ground - _bp_last
	if _bp_axis == Vector2.ZERO:
		if absf(d.x) >= step.x * 0.5 or absf(d.y) >= step.y * 0.5:
			_bp_axis = Vector2(signf(d.x), 0) if absf(d.x) / step.x >= absf(d.y) / step.y else Vector2(0, signf(d.y))
		else:
			return
	var along := d.dot(_bp_axis)
	var length := absf(step.dot(_bp_axis))
	var placed := 0
	while along >= length * 0.5 and placed < 8:
		_bp_last += _bp_axis * length
		if pasting:
			_paste(_bp_last, _bp_mode)
		else:
			place_blueprint(_bp_last, _bp_mode)
		along -= length
		placed += 1


## The held artillery or discharge remote used at `at` (tiles), clicked in the world or on the map; `si`: on that
## surface, not the character's (the artillery remote, where the bridge takes it: Bridge.remote_artillery).
func throw_remote(at: Vector2, si := 0) -> void:
	var cmd := {"t": "throw", "item": str(TOOLS[cursor_tool]), "x": int(at.x * 256.0), "y": int(at.y * 256.0)}
	if si != 0 and cursor_tool == "artillery" and Bridge.remote_artillery:
		cmd["si"] = si
	Bridge.send(cmd)


## The surface the 3D remote view shows, 0 the character's own.
func _view_surface() -> int:
	return int(hud.ui.viewing_si) if hud != null and hud.ui != null else 0


## The shortcut tools, used over the dragged area: copy or cut it to the clipboard (then paste it),
## make a blueprint of it in the inventory, or mark it for deconstruction (Shift: unmark).
func _use_tool(cancel: bool) -> void:
	var a := _drag_from * 256.0
	var b := ground * 256.0
	var area := {"x1": int(a.x), "y1": int(a.y), "x2": int(b.x), "y2": int(b.y)}
	match cursor_tool:
		"decon":
			var cmd := {"t": "decon", "i": 0, "cancel": 1 if cancel else 0}
			cmd.merge(area)
			_force_decon(cmd)
			Bridge.send(cmd)
		"copy", "cut", "blueprint":
			var cmd := {"t": "copy", "cut": 1 if cursor_tool == "cut" else 0, "bp": 1 if cursor_tool == "blueprint" else 0}
			cmd.merge(area)
			if cursor_tool == "blueprint" and reselect_slot != 0:
				cmd["to"] = reselect_slot
				if reselect_no > 0:
					cmd["no"] = reselect_no
				hud.ui.planners.model.use(reselect_slot, cmd, reselect_no)
			else:
				if cursor_tool != "blueprint":
					cmd["q"] = hud.ui.model.await_copy()
				Bridge.send(cmd)
			if cursor_tool == "blueprint":
				hold("")
				hud.ui.hold_sorting()
			else:
				build_dir = 0
				hold_tool("paste")  # the clipboard arrives as `clip`; until then nothing is drawn or built (await_copy)


## Ctrl+V or after a copy: the clipboard's ghosts, centred at `at` (the mouse), in Factorio's build
## `mode` (build_mode_of) and flipped as the preview is.
func _paste(at := ground, mode := 0) -> void:
	if not has_ground:
		return
	if hud.ui.model.paste_waits():
		ActionSounds.refuse(hud, "The copy is still on its way")
		return
	if hud.ui.model.clipboard.is_empty():
		return
	# Rounded down as every build point (J9): the mod snaps it, so cut towards zero a point just
	# under a tile's edge at negative coordinates pasted a tile over.
	var cmd := {"t": "paste", "x": wire(at.x), "y": wire(at.y), "d": build_dir, "bm": mode, "q": hud.ui.model.clip_in.drawn, "st": _stroke_id()}
	if build_mirror:
		cmd["m"] = 1
	Bridge.send(cmd)


## The copy on its way (clip_inbox.gd): asked for again when it stays away; the tool is put down when it won't come.
func _update_clip() -> void:
	var clip_in = hud.ui.model.clip_in
	var again: Dictionary = clip_in.step(Bridge.server_tick)
	if not again.is_empty():
		Bridge.send(again)
	var said: String = clip_in.said()
	if said != "":
		if cursor_tool == "paste":
			hold("")
		ActionSounds.refuse(hud, said)


## The stack of the held blueprint or planner: the library's (-1), the one picked up from the
## inventory, or the first of its item; 0 for none.
func planner_slot() -> int:
	if cursor_slot != 0:
		return cursor_slot
	if not hud.ui.hand.is_empty() and hud.ui.hand["role"] == "main":
		return int(hud.ui.hand["index"])
	return _slot_of(cursor_item)


## The first main inventory slot (1-based) holding an item, from the mod's `slots`; 0 if none.
func _slot_of(item: String) -> int:
	var slots: Array = hud.ui.model.main_slots
	for i in slots.size():
		var s: Dictionary = slots[i]
		if s.get("item", "") == item:
			return i + 1
	return 0


func _update_building(delta := 0.0) -> void:
	if not _lmb_down or cursor_item == "" or cursor_tool != "" or not has_ground or PLANNERS.has(cursor_item):
		return
	# Shift+click, or nothing left of it (the pipette's ghost cursor): a ghost for the robots. In
	# remote view everything placed is a ghost, as in Factorio 2.0 (the mod wants charted ground).
	var ghost := _lmb_shift or hud.count_of(cursor_item) == 0 or hud.ui.remote
	if not tile_brush.use_of(cursor_item).is_empty():
		tile_brush.paint(cursor_item, ground, ghost, delta)
		return
	if not capsule_aim.use_of(cursor_item).is_empty():
		if not hud.ui.remote:
			capsule_aim.hold(cursor_item, ground, delta)
		return
	if _rail_click:
		return  # the rail planner's click: the path is built on release
	if world.protos.placed_entity(cursor_item) == null or not hud.ui.can_build_from_hand():
		return
	# Holding the button builds along the way, as Factorio drags (drag_build.gd).
	if not drag.active():
		drag.begin(cursor_item, world.protos.placed_entity(cursor_item), build_point(), ghost)
	else:
		drag.update(build_point(), DragBuild.MAX_STEPS_PER_FRAME)


func _rotate(reverse: bool) -> void:
	if map_plan != null and map_plan.turned(reverse):
		return
	if cursor_tool == "" and not tile_brush.use_of(cursor_item).is_empty():
		if str(tile_brush.use_of(cursor_item)[1]) != "":
			tile_brush.alt = not tile_brush.alt  # hazard concrete: the stripes the other way
		return
	if cursor_tool == "paste":
		build_dir = posmod(build_dir + (-4 if reverse else 4), 16)
	elif cursor_item != "" and drag.active() and has_ground and drag.rotate(reverse, build_point()):
		pass  # J25: R while dragging belts bends the line towards the cursor (drag_build.gd)
	elif cursor_item != "" and (world.protos.placed_entity(cursor_item) != null or PLANNERS.has(cursor_item)):
		var proto: ProtoDB.EntityProto = world.protos.placed_entity(cursor_item)
		if proto != null:
			if RailBlocks.is_rail_attachment(proto.type) or NON_ROTATABLE_TYPES.has(proto.type):
				return
			var px := _xprops(proto)
			var vt := VisualTurns.eligible(proto, px)
			if (proto.type == "assembling-machine" or proto.type == "furnace") and not vt and px.has("fo"):
				return
			if proto.type == "storage-tank":
				build_dir = 0 if posmod(build_dir, 8) == 4 else 4
				return
		# Rails also go diagonally.
		var step := 2 if proto != null and proto.type == "straight-rail" else 4
		build_dir = posmod(build_dir + (-step if reverse else step), 16)
	elif not hovered_stock().is_empty():
		# R1: rolling stock turns round (LuaEntity.rotate): Factorio turns a locomotive or wagon standing
		# alone, not one coupled to others or in a moving automatic train (checked in 2.1.24); the
		# movers' stream then shows it facing the other way.
		var stock := hovered_stock()
		var at: Vector2i = stock[2]
		Bridge.send({"t": "rotate", "u": int(stock[0]), "p": int(stock[1]), "x": at.x, "y": at.y, "rev": 1 if reverse else 0})
	elif hovered != null:
		# Nothing that builds in the cursor (or an item that doesn't, like a plate): R turns the
		# entity under the mouse, as in Factorio. Shown turned at once (predicted.gd) where the game
		# always turns it; the game's answer replaces it.
		var eff_id: int = hovered.proto_id
		var proto: ProtoDB.EntityProto = world.protos.entity(eff_id)
		if proto != null and proto.type == "entity-ghost" and hovered.extra.has("gh"):
			eff_id = int(hovered.extra["gh"])
			proto = world.protos.entity(eff_id)
		var x: Dictionary = hud.ui.model.eprops.get(eff_id, {}).get("x", {})
		if hovered.unit > 0 and VisualTurns.eligible(proto, x):
			# One Factorio can't turn (a furnace, a chest, a 360-degree turret, or their ghosts):
			# turned for the look in Zenith only, kept for this save until mined (I9, visual_turns.gd).
			VisualTurns.turn(Bridge.save_id, hovered.unit, reverse)
			hovered.dir = posmod(hovered.dir + (-4 if reverse else 4), 16)
			world.record_edited(hovered)
			return
		if predicted != null and not hud.ui.remote:
			# J23: an underground belt's other end turns with it, as Factorio turns a pair (both swap
			# entrance and exit); found before the turn changes which way this one looks.
			var other: WorldMirror.Rec = null
			if proto != null and proto.type == "underground-belt":
				other = UndergroundPairs.partner(world, hovered, _under_reach(proto))
			predicted.turn(hovered, reverse)
			if other != null:
				predicted.turn(other, reverse)
		Bridge.send({"t": "rotate", "u": hovered.unit, "p": hovered.proto_id, "x": hovered.fixed.x, "y": hovered.fixed.y, "rev": 1 if reverse else 0})


## QOL E2: Factorio's "Toggle entity" (`toggle-entity`, unbound by default: Settings → Controls) over the
## entity under the mouse: the bridge switches a constant combinator or power switch on or off, or a
## locomotive's train between automatic and manual (ui_actions.lua M.toggle_entity); anything else stays.
## `--toggle-entity=off`: the key does nothing, as before.
static var toggle_entity_on := not Switches.has("--toggle-entity=off")


func _toggle_entity() -> void:
	if not toggle_entity_on:
		return
	var stock := hovered_stock()
	if not stock.is_empty():
		var at: Vector2i = stock[2]
		Bridge.send({"t": "toggle_entity", "u": int(stock[0]), "p": int(stock[1]), "x": at.x, "y": at.y})
	elif hovered != null and hovered.unit > 0:
		Bridge.send({"t": "toggle_entity", "u": hovered.unit, "p": hovered.proto_id, "x": hovered.fixed.x, "y": hovered.fixed.y})


## H / V: flips what is being built, or the entity under the mouse (Factorio 2.0 mirrors it). The bridge mirrors
## what is held and then turns it, so a flip over the map's axis toggles the mirror and reflects the direction
## too: H makes an east-facing inserter face west, V leaves it facing east, as LuaEntity.flip does.
func _flip(vertical: bool) -> void:
	if cursor_tool == "paste" or (cursor_item != "" and cursor_tool == ""):
		build_mirror = not build_mirror
		build_dir = posmod((8 if vertical else 0) - build_dir, 16)
		hud.show_message("Flipped" if build_mirror else "Not flipped")
	elif hovered != null and hovered.unit > 0:
		Bridge.send({"t": "flip", "u": hovered.unit, "p": hovered.proto_id, "x": hovered.fixed.x, "y": hovered.fixed.y, "v": 1 if vertical else 0})


## Q: the pipette over what _world_pipette picks (a ghost cursor when there are none); otherwise
## empties the cursor.
func _pipette_or_clear() -> void:
	if cursor_item == "" and over_gui and hud.ui.slot_pipette():
		return  # over a window: the item of the slot under the mouse (factorio_ui.gd)
	# Over an entity Q is the pipette, also with something else held (that goes back first, as in
	# 2.1.23); over nothing, or over what is already held, it clears the cursor.
	var pick := _world_pipette()
	var item := str(pick.get("item", ""))
	if item != "" and item != cursor_item:
		hud.ui.clear_cursor()
		hold("")
	if cursor_item == "" and item != "":
		_pipette_take(pick)
		ActionSounds.play("smart_pipette")
		return
	var held := cursor_item != "" or cursor_tool != ""
	hud.ui.clear_cursor()
	hold("")
	if held:
		ActionSounds.play("clear_cursor", ActionSounds.CLEAR_CURSOR_GAIN)


## B1: Factorio 2.1.21's quick pipette, a quickbar key on an empty slot (factorio_ui.gd): the
## pipette on the world under the mouse, as Q's, its item into the hand (kept when held already).
## The item, to pin on the slot; "" over nothing that has one (the hand untouched).
func quick_pipette() -> String:
	var pick := _world_pipette()
	var item := str(pick.get("item", ""))
	if item != "" and item != cursor_item:
		hud.ui.clear_cursor()
		hold("")
		_pipette_take(pick)
	return item


## What the pipette picks in the world under the mouse: {item, q (quality, "" for the stack's own), dir?,
## alt? (tiles: laid the other way), loose? (an item on the ground)}, or {} (over a window, a tool held, nothing
## there, or an entity no item builds). In turn: entity or vehicle, item on the ground, ore, laid tile, water; all
## after the vehicle only with Settings -> Interface -> "Pipette also picks tiles, water, ore and items on the ground".
func _world_pipette() -> Dictionary:
	if over_gui or cursor_tool != "":
		return {}
	var terrain := bool(Settings.get_value("interface", "pipette_terrain"))
	var ore: WorldMirror.Rec = hovered if terrain and hovered != null and _is_resource(hovered) else null
	if hovered != null and ore == null:
		var item := item_for(hovered)
		if item == "":
			return {}
		# Factorio's smart pipette picks the entity's own quality (a ghost's too).
		var quality := str(hovered.extra.get("q", "normal"))
		var dir := hovered.dir
		var proto: ProtoDB.EntityProto = world.protos.entity(hovered.proto_id)
		if proto != null and proto.type == "entity-ghost" and hovered.extra.has("gh"):
			proto = world.protos.entity(int(hovered.extra["gh"]))
		if proto != null and RAIL_TYPES.has(proto.type):
			dir = posmod(dir - dir % 2, 16)
		return {"item": item, "q": quality if quality != "" else "normal", "dir": dir}
	# Issue #13: a train, wagon or vehicle under the mouse is picked too, turned its way.
	var vehicle := _mineable_mover_under_mouse()
	if vehicle.is_empty():
		return _terrain_pipette(ore) if terrain and has_ground and not _hover_in_mist(ground) else {}
	var mover_item := item_for_proto(world.protos.entity(int(vehicle[1])))
	return {"item": mover_item, "q": "normal", "dir": yaw_direction(float(vehicle[5]))} if mover_item != "" else {}


## _world_pipette's picks with no entity or vehicle under the mouse: an item on the ground, `ore`'s fastest
## available drill, a laid tile's item, the offshore pump over water. With something held, Q over a tile puts it
## away instead (since Factorio 2.0.29 the pipette over tiles no longer wins over the key's other actions). Natural ground: {}.
func _terrain_pipette(ore: WorldMirror.Rec) -> Dictionary:
	var lying: Array = ground_items.item_at(ground) if ground_items != null else []
	if not lying.is_empty():
		var loose := str(world.protos.item_names.get(int(lying[1]), ""))
		return {"item": loose, "q": "", "loose": true} if loose != "" else {}
	if ore != null:
		var drill := DrillPick.pick(world.protos.entity(ore.proto_id), world.protos, hud.ui.model, item_for_proto)
		return {"item": drill, "q": ""} if drill != "" else {}
	if cursor_item != "":
		return {}
	var id: int = world.tile_at(floori(ground.x), floori(ground.y))
	if id < 0 or id >= world.protos.tile_names.size():
		return {}
	var tile: String = world.protos.tile_names[id]
	var laid: Dictionary = hud.ui.model.tile_items
	if not laid.has(tile):
		tile = tile.trim_prefix("frozen-")  # Aquilo's frozen concrete, laid by the same item
	if laid.has(tile):
		return {"item": laid[tile], "q": "normal", "alt": str(tile_brush.use_of(laid[tile])[1]) == tile}
	if world.protos.is_water(id):
		for proto_id in world.protos.entities:
			var proto: ProtoDB.EntityProto = world.protos.entities[proto_id]
			var pump := item_for_proto(proto) if proto.type == "offshore-pump" else ""
			if pump != "":
				return {"item": pump, "q": ""}
	return {}


## The pipette's pick into the empty hand: a stack of it from the inventory (of its quality), else
## the item alone (a ghost cursor, but for an item from the ground that builds nothing), turned as the
## entity is.
func _pipette_take(pick: Dictionary) -> void:
	var item := str(pick["item"])
	var quality := str(pick["q"])
	if hud.count_of(item) == 0 and (not bool(Settings.get_value("interface", "pick_ghost_cursor"))
			or (pick.has("loose") and not _item_builds(item))):
		# Factorio's "Pick ghost item if no items are available" off: no ghost cursor.
		hud.show_message("You have no %s" % item)
		return
	hud.ui.pick_from_inventory(item, quality)
	if cursor_item != item:
		hold(item)
	if quality != "":
		cursor_quality = quality
	build_dir = int(pick.get("dir", build_dir))
	tile_brush.alt = bool(pick.get("alt", false))
	if hud.count_of(item) == 0:
		hud.show_message("None in the inventory: builds ghosts")


## Whether an item has a ghost to place: it builds an entity, tiles or rails.
func _item_builds(item: String) -> bool:
	return world.protos.placed_entity(item) != null or not tile_brush.use_of(item).is_empty() or not rail_planner.use_of(item).is_empty()


## The item that builds an entity (its ghost's entity for a ghost), or "".
func item_for(r: WorldMirror.Rec) -> String:
	var proto: ProtoDB.EntityProto = world.protos.entity(r.proto_id)
	if proto != null and proto.type == "entity-ghost" and r.extra.has("gh"):
		proto = world.protos.entity(int(r.extra["gh"]))
	if proto != null and proto.type == "resource":
		return ""  # ore is no building: Q over it holds nothing (its name is also the ore item's)
	return item_for_proto(proto)


## The 16-way direction nearest a mover's yaw (Visuals.orientation_yaw's inverse).
static func yaw_direction(yaw: float) -> int:
	var nat := _static_nat()
	if nat != null:
		return int(nat.call(&"yaw_direction", yaw))
	return posmod(roundi(-yaw / TAU * 16.0), 16)


## The item that places this entity prototype, or "".
func item_for_proto(proto: ProtoDB.EntityProto) -> String:
	if proto == null:
		return ""
	if world.protos.item_names.values().has(proto.name):
		return proto.name
	for item in world.protos.item_places:
		if world.protos.item_places[item] == proto.name:
			return str(item)
	if pipette_placeable_by:
		var pb := str(_xprops(proto).get("pb", ""))
		if pb != "" and (world.protos.item_ids.has(pb) or world.protos.item_names.values().has(pb)):
			return pb
		if RAIL_TYPES.has(proto.type):
			if hud != null and hud.ui != null and hud.ui.model != null:
				for item_name in hud.ui.model.item_uses:
					var u: Variant = hud.ui.model.item_uses[item_name]
					if u is Dictionary and (u as Dictionary).has("r"):
						var rname := str(item_name)
						if world.protos.item_ids.has(rname) or world.protos.item_names.values().has(rname):
							return rname
			if world.protos.item_ids.has("rail") or world.protos.item_names.values().has("rail"):
				return "rail"
	return ""


## Movers a Ctrl+click puts into or takes from (N2): Factorio's fast transfer works on every vehicle
## and wagon with an inventory (a car's fuel, ammo and trunk, a locomotive's fuel, a wagon's cargo).
const FAST_MOVERS := ["car", "spider-vehicle", "locomotive", "cargo-wagon", "artillery-wagon", "infinity-cargo-wagon"]


## What a Ctrl+click is on: the vehicle or wagon under the mouse first (N2: they are movers, not in
## the world's records, so the world's pick found the ground or rail under them and nothing was
## sent), else the entity. {key, u, p, x, y, at} or {}.
func _fast_pick() -> Dictionary:
	var m: Array = []
	if movers != null and not over_gui and not _clean_shot:
		if not hovered_mover.is_empty():
			m = hovered_mover
		elif rig != null:
			# hovered_mover stays empty while a stack is held (_mover_under_mouse), so look again.
			var screen := _aim_screen()
			var r := rig.ray(screen)
			m = _nearer_than_aim(movers.pick_ray(r[0], r[1], FAST_MOVERS))
	if not m.is_empty() and FAST_MOVERS.has(_mover_type(m)):
		var fixed: Vector2i = m[2]
		return {"key": "m%d" % int(m[0]), "u": int(m[0]), "p": int(m[1]), "x": fixed.x, "y": fixed.y, "at": m[3]}
	if not has_ground:
		return {}
	var target: WorldMirror.Rec = _cursor_pick()
	if target == null or target.unit == 0:
		return {}
	return {"key": "e%s" % str(target.key), "u": target.unit, "p": target.proto_id, "x": target.fixed.x, "y": target.fixed.y, "at": target.pos}


## Ctrl+click on an entity or vehicle: the held stack in (right: half), or its output out (right:
## half), like Factorio's fast transfer. The mod checks reach and what fits.
func _fast_transfer(half: bool) -> void:
	if not has_ground and not mover_pick_3d:
		return
	var target := _fast_pick()
	if target.is_empty():
		return
	if hud.ui.remote and not _in_reach(target["at"], Vector2i.ONE):
		# Remote view: the character's hands don't reach (the mod refuses too); no flying items or sound.
		if _fast_target != target["key"]:
			ActionSounds.refuse(hud, "Out of reach", false)
		_fast_target = target["key"]
		return
	var putting := cursor_item != "" and cursor_tool == ""
	if _fast_target == null:
		_fast_putting = putting  # the drag goes on as it began (see _update_drag_clicks)
	elif _fast_putting != putting:
		return  # the held stack ran out on the way: Factorio's drag doesn't start taking then
	_fast_target = target["key"]
	if int(target.get("u", 0)) > 0 and hud != null and hud.ui != null and hud.ui.model != null and hud.ui.model.has_method("invalidate_hover_info"):
		hud.ui.model.invalidate_hover_info(int(target["u"]))
	var cmd := {"t": "fast", "u": target["u"], "p": target["p"], "x": target["x"], "y": target["y"], "half": 1 if half else 0}
	if putting:
		cmd["item"] = cursor_item
		var n: int = hud.ui.hand_count()
		if n > 0:
			cmd["n"] = n
		if cursor_quality != "normal":
			cmd["q"] = cursor_quality
		# The held stack's own slot: the mod takes the items from it first, so the hand is what
		# empties (I1) and not another stack of the item.
		var hs: int = hud.ui.build_slot()
		if hs > 0:
			cmd["hs"] = hs
			var hr: String = hud.ui.held_role()
			if hr != "" and hr != "main":
				cmd["hr"] = hr
	Bridge.send(cmd)
	# The answer (the inventory changing) plays Factorio's sound and flies the items (I3, I4), and
	# an emptied hand drops the selection (I1): factorio_ui.gd.
	var at: Vector2 = target["at"]
	hud.ui.fast_transfer_sent(cursor_item if putting else "", Vector3(at.x, 0.6, at.y))


## Factorio lets Ctrl+click and Shift+click (paste settings) be dragged: holding the button with the
## key down, each further entity the mouse crosses gets the same transfer or paste once.
func _update_drag_clicks() -> void:
	if _fast_button != MOUSE_BUTTON_NONE:
		if not Input.is_mouse_button_pressed(_fast_button) or not Input.is_key_pressed(KEY_CTRL) or over_gui or (not has_ground and not mover_pick_3d):
			if not Input.is_mouse_button_pressed(_fast_button):
				_fast_button = MOUSE_BUTTON_NONE
			return
		var target := _fast_pick()
		if not target.is_empty() and target["key"] != _fast_target:
			_fast_transfer(_fast_button == MOUSE_BUTTON_RIGHT)
	if _paste_dragging:
		if not Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT) or not Input.is_key_pressed(KEY_SHIFT):
			_paste_dragging = false
			_paste_target_key = null
			return
		var paste_rec := _selected_entity()
		if paste_rec != null and not over_gui and (typeof(paste_rec.key) != typeof(_paste_target_key) or paste_rec.key != _paste_target_key):
			_paste_settings(paste_rec, true)


## Shift+right click: remembers the entity (or ghost, or mover) to paste its settings from.
func _copy_settings() -> void:
	var target: WorldMirror.Rec = _hovered_mover_record()
	if target == null and movers != null and rig != null and not over_gui and not _clean_shot:
		var r := rig.ray(_aim_screen())
		var m := _nearer_than_aim(movers.pick_ray(r[0], r[1], HOVER_MOVERS))
		if not m.is_empty():
			target = _mover_to_rec(m)
	if target == null and has_ground:
		target = _cursor_pick()
	if target == null or target.unit == 0:
		return
	var eff_id: int = target.proto_id
	var proto: ProtoDB.EntityProto = world.protos.entity(eff_id)
	if proto != null and proto.type == "entity-ghost" and target.extra.has("gh"):
		eff_id = int(target.extra["gh"])
		proto = world.protos.entity(eff_id)
	var x: Dictionary = (hud.ui.model.eprops.get(eff_id, {}) as Dictionary).get("x", {}) if hud != null and hud.ui != null and hud.ui.model != null else {}
	copied_settings = {
		"u": target.unit, "p": target.proto_id, "ep": eff_id, "x": target.fixed.x, "y": target.fixed.y,
		"name": proto.name if proto != null else "",
		"dir": target.dir,
		"q": VisualTurns.quarters(Bridge.save_id, target.unit),
		"vt": VisualTurns.eligible(proto, x),
	}
	Sfx.play_utility("entity_settings_copied")
	hud.show_message("Settings copied from %s" % (hud.ui.entity_name(proto.name) if proto != null else "entity"))


## Shift+left click: pastes the copied settings (recipe, filters, requests, combinator settings...)
## with LuaEntity.copy_settings, plus Zenith's visual turns for eligible non-rotatable buildings and ghosts.
func _paste_settings(target: WorldMirror.Rec, is_drag := false) -> void:
	_paste_target_key = target.key
	if copied_settings.is_empty() or target.unit == 0 or target.unit == int(copied_settings["u"]):
		return
	var target_eff_id: int = target.proto_id
	var target_proto: ProtoDB.EntityProto = world.protos.entity(target_eff_id)
	if target_proto != null and target_proto.type == "entity-ghost" and target.extra.has("gh"):
		target_eff_id = int(target.extra["gh"])
		target_proto = world.protos.entity(target_eff_id)
	if target_proto != null and NON_CONFIGURABLE_PASTE_TYPES.has(target_proto.type):
		return
	var x: Dictionary = (hud.ui.model.eprops.get(target_eff_id, {}) as Dictionary).get("x", {}) if hud != null and hud.ui != null and hud.ui.model != null else {}
	var target_vt := VisualTurns.eligible(target_proto, x)
	var vt_changed := false
	var copied_eff_id := int(copied_settings.get("ep", copied_settings.get("p", -1)))
	if target_vt and bool(copied_settings.get("vt", false)) and copied_eff_id == target_eff_id and copied_settings.has("q"):
		var q := int(copied_settings["q"])
		var old_q := VisualTurns.quarters(Bridge.save_id, target.unit)
		vt_changed = VisualTurns.set_quarters(Bridge.save_id, target.unit, q)
		if vt_changed:
			var base_dir := posmod(target.dir - 4 * old_q, 16)
			target.dir = posmod(base_dir + 4 * posmod(q, 4), 16)
			world.record_edited(target)
	if target_vt and target_proto != null and NON_PASTABLE_VT_TYPES.has(target_proto.type):
		if vt_changed:
			Sfx.play_utility("entity_settings_pasted")
		return
	var cmd := {"t": "paste_settings", "f": [copied_settings["u"], copied_settings["p"], copied_settings["x"], copied_settings["y"]],
		"u": target.unit, "p": target.proto_id, "x": target.fixed.x, "y": target.fixed.y}
	if is_drag:
		cmd["drag"] = 1
	if target.unit > 0 and hud != null and hud.ui != null and hud.ui.model != null and hud.ui.model.has_method("invalidate_hover_info"):
		hud.ui.model.invalidate_hover_info(target.unit)
	Bridge.send(cmd)


## Ctrl+Z: takes back the newest of this client's own building (marks it for deconstruction) or
## mining (puts a ghost back), as Factorio's undo does for a player. Ctrl+Y does it again.
func undo() -> void:
	_step_history(true)


func redo() -> void:
	_step_history(false)


## Undo (back) or redo the newest action. One more than a minute old asks first (Settings → Interface
## → Show undo/redo confirmation dialogs, Factorio 2.0's), unless `confirmed`.
func _step_history(back: bool, confirmed := false) -> void:
	var from: Array = _undo if back else _redo
	if from.is_empty():
		hud.show_message("Nothing to undo" if back else "Nothing to redo")
		return
	var a: Dictionary = from.back()
	if _away(a) and not Bridge.surface_plans:  # (an older bridge takes no surface of the command's own)
		ActionSounds.refuse(hud, "You can't %s that from another surface" % ("undo" if back else "redo"))
		return
	if not confirmed and _ask_first(a, back):
		return
	from.pop_back()
	a["at"] = Time.get_ticks_msec()
	(_redo if back else _undo).append(a)
	_reverse(a, back)
	ActionSounds.play("undo")  # v032-snd-w2: Factorio's table has no redo sound: the undo one (inferred)


## Whether undoing or redoing `a` waits for the undo confirmation (asked now, or already open).
func _ask_first(a: Dictionary, back: bool) -> bool:
	if hud == null or hud.ui == null or hud.ui.planners == null or not bool(Settings.get_value("interface", "undo_confirm")):
		return false
	var dialog = hud.ui.planners.get("undo_confirm")
	if dialog == null:
		return false
	if dialog.is_open():
		return true
	var age := Time.get_ticks_msec() - int(a.get("at", Time.get_ticks_msec()))
	if age <= UndoConfirm.OLDER_THAN_MS:
		return false
	var then := func() -> void:
		var from: Array = _undo if back else _redo
		if not from.is_empty() and is_same(from.back(), a):
			_step_history(back, true)
	dialog.ask(back, age, history_text(a, back), then)
	return true


## What an undo entry was, in Factorio's undo (back) or redo tooltip words (undo_confirm.gd).
func history_text(a: Dictionary, back: bool) -> String:
	if str(a.get("do", "")) == "mod":
		var info: Dictionary = hud.ui.model.planners.history_info.get(int(a["h"]), {})
		return UndoConfirm.describe(back, str(a.get("what", "")), int(info.get("n", 0)), str(info.get("nm", "")))
	return UndoConfirm.describe(back, str(a.get("do", "")), 1, str(a.get("item", "")))


## The surface a building command acts on now: the map's while it plans, else the world's (the remote view's included).
func _acts_on() -> int:
	return Bridge.plan_si if Bridge.plan_si > 0 else (world.surface_index if world != null else -1)


## Whether this client's own entry `a` was made on another surface than commands act on now. (The mod's
## entries carry their surfaces themselves, history.lua.)
func _away(a: Dictionary) -> bool:
	var si := int(a.get("si", -1))
	return str(a.get("do", "")) != "mod" and si > 0 and _acts_on() > 0 and si != _acts_on()


## Undo (back = true) or redo an action: a build is undone by a deconstruction mark and redone by
## a ghost; a mining the other way round. As Factorio's undo stack, on the surface it was made on (`si`).
func _reverse(a: Dictionary, back: bool) -> void:
	if str(a["do"]) == "mod":
		if back:
			hud.ui.model.planners.undo(int(a["h"]))
		else:
			hud.ui.model.planners.redo(int(a["h"]))
		hud.show_message(("Undo: %s" if back else "Redo: %s") % str(a["what"]).capitalize())
		return
	var at := Vector2(float(a["x"]), float(a["y"])) * 256.0
	var place: bool = (str(a["do"]) == "mine") == back
	var cmd: Dictionary
	if place:
		cmd = {"t": "build", "item": a["item"], "x": int(at.x), "y": int(at.y), "d": int(a["d"]), "ghost": 1}
	else:
		# nh: the mod doesn't remember this one (it is the undo itself).
		cmd = {"t": "decon", "i": 0, "x1": int(at.x) - 32, "y1": int(at.y) - 32, "x2": int(at.x) + 32, "y2": int(at.y) + 32,
			"cancel": 0, "nh": 1}
	if _away(a):
		cmd["si"] = int(a["si"])
	Bridge.send(cmd)


## A welcome: the undo and redo lists go with the world they were made in, at another one (`same_save` false) or a
## loaded save (`rewound`).
func welcomed(same_save: bool, rewound: bool) -> void:
	if same_save and not rewound:
		return
	_undo.clear()
	_redo.clear()
	_redo_before = {}


## The mod remembered an action (`hist`): it goes on the undo list with this client's own.
func remember_mod(h: int, what: String) -> void:
	_redo_before = {"h": h, "list": _redo.duplicate()}
	_remember({"do": "mod", "h": h, "what": what})


## What could be redone before the newest entry of the mod's came: back again should it turn out empty.
var _redo_before := {}


## The mod took an entry back: nothing came of it (a big area that held nothing to mark).
func forget_mod(h: int) -> void:
	if not _undo.is_empty() and int((_undo.back() as Dictionary).get("h", 0)) == h and int(_redo_before.get("h", 0)) == h and _redo.is_empty():
		_redo.assign(_redo_before["list"])
	_redo_before = {}
	var others := func(a: Dictionary) -> bool: return str(a.get("do", "")) != "mod" or int(a.get("h", 0)) != h
	_undo = _undo.filter(others)
	_redo = _redo.filter(others)


## A wheel notch that is the quality's (the map asks too): Alt+wheel as in Factorio, where it never zooms,
## with nothing held neither; or, with Settings → Controls → "Change quality with", Ctrl+wheel with an item held.
func quality_wheel(mb: InputEventMouseButton) -> bool:
	if Settings.quality_wheel() == "ctrl":
		if not mb.ctrl_pressed or cursor_item == "":
			return false
	elif not mb.alt_pressed or mb.ctrl_pressed or mb.shift_pressed:
		return false
	cycle_quality(1 if mb.button_index == MOUSE_BUTTON_WHEEL_UP else -1)
	return true


## Alt+mouse wheel: the held item's quality, through the qualities the force has (Factorio 2.x).
func cycle_quality(step: int) -> void:
	if cursor_item == "" or cursor_tool != "" or PLANNERS.has(cursor_item):
		return
	var list: Array = hud.ui.model.planners.unlocked_qualities()
	var at := maxi(list.find(cursor_quality), 0)
	var next: String = list[clampi(at + step, 0, list.size() - 1)]
	if next != cursor_quality:
		cursor_quality = next
		hud.ui.hand_quality_changed(next)  # a held stack gives way to one of that quality (L7)
		hud.show_message("Quality: %s" % next.capitalize())
		ActionSounds.play("change_quality")


## Shift+mouse wheel with a book held: its next or previous page.
func _cycle_book(step: int) -> void:
	if cursor_item == "blueprint-book":
		var slot := planner_slot()
		hud.ui.planners.cycle_book(slot, step)
		if slot != 0:
			ActionSounds.play("cycle_blueprint_book")


## B4: a key for the held blueprint (blueprint_nudge.gd): its entities or absolute grid a tile over, or
## its snapping toggled with Factorio's message; true when the key was one of them and it acted.
func _blueprint_key(event: InputEvent) -> bool:
	if cursor_tool != "" or not (cursor_item in ["blueprint", "blueprint-book"]):
		return false
	for action in BlueprintNudge.MOVES.keys() + [BlueprintNudge.TOGGLE]:
		if Controls.pressed(event, str(action)):
			var said := BlueprintNudge.key(hud.ui.planners, str(action))
			if said != "" and said != "moved":
				hud.show_message(said)
			return said != ""
	return false


## Q11: Shift+wheel for clipboard history or a held blueprint book (shared by world input and map_view).
func handle_shift_wheel(up: bool) -> bool:
	if cursor_tool == "paste" and clipboard_history:
		cycle_clipboard(1 if up else -1)  # Factorio: Next clipboard Shift+wheel up, Previous down
		return true
	if cursor_item == "blueprint-book":
		_cycle_book(-1 if up else 1)
		return true
	return false


## B3: while pasting, the next (1: the copy made after this one) or previous (-1: the one before) of the
## bridge's last copies comes into the clipboard; its `clip` redraws what is pasted.
func cycle_clipboard(step: int) -> void:
	if hud.ui.model.clip_in.waiting:
		ActionSounds.refuse(hud, "The copy is still on its way")
		return
	Bridge.send({"t": "clip_cycle", "s": 1 if step > 0 else -1, "q": hud.ui.model.clip_in.cycle(Bridge.server_tick)})
	ActionSounds.play("cycle_blueprint_book")


func _remember(a: Dictionary) -> void:
	a["at"] = Time.get_ticks_msec()
	a["si"] = _acts_on()
	_undo.append(a)
	_redo.clear()
	while _undo.size() > HISTORY:
		_undo.pop_front()


## Whether the cursor holds something that builds, plans, wires, throws, repairs, or inserts modules.
## Plain items (plates, ore, science packs, ammo, ...) return false so clicking opens buildings.
func _cursor_is_buildable() -> bool:
	if cursor_tool != "":
		return true
	if cursor_item == "":
		return false
	if PLANNERS.has(cursor_item) or WireTool.is_wire(cursor_item):
		return true
	if world != null and world.protos != null and world.protos.placed_entity(cursor_item) != null:
		return true
	if hud == null or hud.ui == null or hud.ui.model == null:
		return false
	var cap := capsule_aim.use_of(cursor_item)
	if not cap.is_empty() and str(cap[0]) != "use-on-self":
		return true
	if not tile_brush.use_of(cursor_item).is_empty() or not rail_planner.use_of(cursor_item).is_empty():
		return true
	return hud.ui.model.is_module(cursor_item) or hud.ui.model.is_repair_tool(cursor_item)


## Whether `r` (or the entity its ghost will build) can hold modules.
func _accepts_modules(r: WorldMirror.Rec) -> bool:
	if r == null or world == null or world.protos == null:
		return false
	var proto: ProtoDB.EntityProto = world.protos.entity(r.proto_id)
	if proto == null:
		return false
	if proto.type == "entity-ghost" and r.extra.has("gh"):
		proto = world.protos.entity(int(r.extra["gh"]))
		if proto == null:
			return false
	if not MODULE_ENTITY_TYPES.has(proto.type):
		return false
	if hud != null and hud.ui != null and hud.ui.model != null and hud.ui.model.eprops.has(proto.id):
		var x: Dictionary = (hud.ui.model.eprops.get(proto.id, {}) as Dictionary).get("x", {})
		var isq: Variant = x.get("isq")
		if isq is Array:
			for row in (isq as Array):
				if row is Array and not (row as Array).is_empty() and str(row[0]) == "m":
					return true
			return false
	return true


func _openable(r: WorldMirror.Rec) -> bool:
	var proto: ProtoDB.EntityProto = world.protos.entity(r.proto_id)
	if proto != null and proto.type == CORPSE:
		return true  # like a chest, though it has no unit number
	if proto != null and proto.type == "entity-ghost" and r.extra.has("gh"):
		proto = world.protos.entity(int(r.extra["gh"]))
	# Anything on a circuit network opens to its circuit settings (a belt, a wall, a rail signal).
	return r.unit > 0 and proto != null and (OPENABLE_TYPES.has(proto.type) or r.extra.has("r") or r.extra.has("g"))


## Effective placement/preview direction for `proto`: prevents non-rotatable buildings and x.fo
## assemblers/furnaces without fluid recipes from showing a rotated angle that Factorio will ignore
## when placed (C3), allows VisualTurns buildings in both real and ghost mode, and clamps storage tanks to 0/4.
func effective_build_dir(proto: ProtoDB.EntityProto, _ghost_mode: bool) -> int:
	if proto == null:
		return 0
	var is_att := RailBlocks.is_rail_attachment(proto.type)
	var non_rot := NON_ROTATABLE_TYPES.has(proto.type)
	var x := _xprops(proto)
	var vt := VisualTurns.eligible(proto, x)
	var nat := _nat()
	if nat != null:
		var tkind := 1 if proto.type == "storage-tank" else (2 if proto.type == "straight-rail" else (3 if (proto.type == "assembling-machine" or proto.type == "furnace") else 0))
		return int(nat.call(&"effective_build_dir", tkind, build_dir, is_att, non_rot, vt, x.has("fo")))
	if is_att:
		return build_dir
	if non_rot:
		return 0
	if (proto.type == "assembling-machine" or proto.type == "furnace") and not vt and x.has("fo"):
		return 0
	if proto.type == "storage-tank":
		return 4 if posmod(build_dir, 8) == 4 else 0
	if proto.type != "straight-rail":
		return posmod(build_dir - build_dir % 4, 16)
	return build_dir


## Belts, loaders and the like lie under what drives or stands on them: Factorio's selection_priority
## for them is 45 (ground_entity), under a vehicle's 50, so a car over a belt is what the mouse picks.
const GROUND_ENTITY_TYPES := ["transport-belt", "underground-belt", "splitter", "lane-splitter", "loader", "loader-1x1", "linked-belt"]
const RAIL_TYPES := [
	"straight-rail", "half-diagonal-rail", "curved-rail-a", "curved-rail-b",
	"legacy-straight-rail", "legacy-curved-rail",
	"elevated-straight-rail", "elevated-half-diagonal-rail", "elevated-curved-rail-a", "elevated-curved-rail-b",
]


func _ground_entity(r: WorldMirror.Rec) -> bool:
	var proto: ProtoDB.EntityProto = world.protos.entity(r.proto_id)
	return proto != null and GROUND_ENTITY_TYPES.has(proto.type)


func _is_rail_or_ground(r: WorldMirror.Rec) -> bool:
	if r == null or world == null or world.protos == null:
		return false
	var proto: ProtoDB.EntityProto = world.protos.entity(r.proto_id)
	if proto == null:
		return false
	return GROUND_ENTITY_TYPES.has(proto.type) or RAIL_TYPES.has(proto.type) \
		or proto.type == "rail-ramp" or proto.type == "rail-support" \
		or proto.type == "resource" or proto.type == "tile-ghost" or proto.type == "entity-ghost" \
		or proto.type == "item-entity" or ModelLibrary.REMNANT_TYPES.has(proto.type)


## Builds/updates the reusable synthetic WorldMirror.Rec for `hovered_mover` (null when none hovered).
func _hovered_mover_record() -> WorldMirror.Rec:
	if hovered_mover.is_empty():
		_hovered_mover_rec = null
		return null
	var unit := int(hovered_mover[0])
	if _hovered_mover_rec == null or _hovered_mover_rec.unit != unit:
		_hovered_mover_rec = _mover_to_rec(hovered_mover)
	else:
		_hovered_mover_rec.proto_id = int(hovered_mover[1])
		_hovered_mover_rec.fixed = hovered_mover[2]
		_hovered_mover_rec.pos = hovered_mover[3]
		if hovered_mover.size() > 5:
			_hovered_mover_rec.dir = yaw_direction(float(hovered_mover[5]))
	return _hovered_mover_rec


static func _mover_to_rec(m: Array) -> WorldMirror.Rec:
	var r := WorldMirror.Rec.new()
	r.unit = int(m[0])
	r.key = "mover:%d" % r.unit
	r.proto_id = int(m[1])
	r.fixed = m[2]
	r.pos = m[3]
	r.dir = yaw_direction(float(m[5])) if m.size() > 5 else 0
	return r


## Currently hovered static entity or hovered mover (for EntityInfo and Shift+LMB paste).
func _selected_entity() -> WorldMirror.Rec:
	return hovered if hovered != null else _hovered_mover_record()


## World hover Y lift above terrain for `hovered_mover` (for CursorOverlay.brackets on elevated trains).
func hovered_mover_lift() -> float:
	return MoverLayer.hover_y(hovered_mover)


## Item #6: whether a plain LMB click while holding `held_proto` over `target` should open `target`
## instead of trying to build/drag-place.
func should_click_open_held(held_proto: ProtoDB.EntityProto, target: WorldMirror.Rec) -> bool:
	if held_proto == null or target == null or world == null or world.protos == null:
		return false
	var target_proto: ProtoDB.EntityProto = world.protos.entity(target.proto_id)
	if target_proto == null:
		return false
	# Real openable building only: ghosts (especially matching ghosts) must revive/build, not open.
	if target_proto.type == "entity-ghost" or target.extra.has("gh"):
		return false
	if target_proto.type == CORPSE:
		return false  # nothing in a building's way
	if not _openable(target):
		return false
	# Q12: clicking a building with the same building in hand does not open it (lets a drag start on it).
	if held_proto.id == target_proto.id and not click_open_held_same:
		return false
	var held_x := _xprops(held_proto)
	var target_x := _xprops(target_proto)
	var held_fg := str(held_x.get("fg", ""))
	var target_fg := str(target_x.get("fg", ""))
	var same_group := held_fg != "" and held_fg == target_fg
	if not same_group and held_fg == "" and target_fg == "":
		var g1 := str(REPLACE_GROUPS.get(held_proto.type, ""))
		var g2 := str(REPLACE_GROUPS.get(target_proto.type, ""))
		same_group = (g1 != "" and g1 == g2) or (held_proto.type == target_proto.type and held_proto.id != target_proto.id and held_proto.tile_size == target_proto.tile_size)
	var target_q := str(target.extra.get("q", "normal"))
	if target_q == "":
		target_q = "normal"
	var diff_quality := cursor_quality != target_q
	# Fast-replace / upgrade (same fast_replaceable_group with different prototype or different quality).
	if same_group and held_proto.id != target_proto.id:
		return false
	if (same_group or held_proto.id == target_proto.id) and diff_quality:
		return false
	# Same rotatable entity at a different direction (e.g. clicking a belt/inserter to rotate it).
	if held_proto.id == target_proto.id:
		var rotatable := not NON_ROTATABLE_TYPES.has(held_proto.type) and not VisualTurns.eligible(held_proto, held_x)
		if (held_proto.type == "assembling-machine" or held_proto.type == "furnace") and held_x.has("fo"):
			rotatable = false
		if rotatable:
			var eff_dir := effective_build_dir(held_proto, false)
			var tgt_dir := (4 if posmod(target.dir, 8) == 4 else 0) if held_proto.type == "storage-tank" else target.dir
			if eff_dir != tgt_dir:
				return false
	return true


## Item #6: plain LMB with a placeable entity over a real openable building/mover opens it before
## `drag.begin` can run (disabled with --click-open-held=off).
func _try_click_open_held(mb: InputEventMouseButton) -> bool:
	if not click_open_held or mb.shift_pressed or mb.ctrl_pressed or mb.alt_pressed:
		return false
	if hud != null and hud.ui != null and hud.ui.remote:
		return false
	if cursor_tool != "" or cursor_item == "" or PLANNERS.has(cursor_item):
		return false
	if not tile_brush.use_of(cursor_item).is_empty() or not capsule_aim.use_of(cursor_item).is_empty() or not rail_planner.use_of(cursor_item).is_empty():
		return false
	if world == null or world.protos == null:
		return false
	var held_proto: ProtoDB.EntityProto = world.protos.placed_entity(cursor_item)
	if held_proto == null:
		return false
	if ROLLING_STOCK.has(held_proto.type) or RAIL_TYPES.has(held_proto.type) or held_proto.type == "rail-ramp" \
			or held_proto.type == "rail-support" or RailBlocks.is_rail_attachment(held_proto.type):
		return false
	if movers != null and rig != null and not over_gui and not _clean_shot:
		var r := rig.ray(_aim_screen())
		var m := _nearer_than_aim(movers.pick_ray(r[0], r[1], OPENABLE_MOVERS))
		if not m.is_empty():
			if held_proto.id == int(m[1]) and not click_open_held_same:
				return false
			var at: Vector2i = m[2]
			_request_open(int(m[0]), {"t": "open", "u": int(m[0]), "p": int(m[1]), "x": at.x, "y": at.y})
			return true
	if not has_ground:
		return false
	var target: WorldMirror.Rec = _cursor_pick()
	if not should_click_open_held(held_proto, target):
		return false
	_open(target)
	return true


func _is_pole(r: WorldMirror.Rec) -> bool:
	var proto: ProtoDB.EntityProto = world.protos.entity(r.proto_id)
	return proto != null and proto.type == "electric-pole"


## A click with a wire tool (or Shift+click on a pole: Factorio's "remove pole cables").
func _wire_click(shift: bool) -> void:
	var target: WorldMirror.Rec = hovered if hovered != null else (_cursor_pick() if has_ground else null)
	if shift and target != null and _is_pole(target) and cursor_tool in ["", "copper-wire"]:
		wire_tool.clear_cables(target)
		return
	var hanging := not wire_tool.from.is_empty()
	var text := wire_tool.click(cursor_tool, target, ground)
	if text != "":
		ActionSounds.refuse(hud, text)  # wire_tool.click's texts are all refusals
	elif not hanging and not wire_tool.from.is_empty():
		ActionSounds.play("wire_pickup")  # the wire's first end taken; connect/disconnect come from the bridge


## The vehicle or wagon the mouse ray hits (its oriented box and model), or [].
func _mover_under_mouse() -> Array:
	if movers == null or rig == null or over_gui or _clean_shot:
		return []
	var is_mod := cursor_tool == "" and hud != null and hud.ui != null and hud.ui.model != null and hud.ui.model.is_module(cursor_item)
	if cursor_item != "" and _cursor_is_buildable() and not is_mod:
		return []
	var screen := _aim_screen()
	var r := rig.ray(screen)
	return movers.pick_ray(r[0], r[1], HOVER_MOVERS)


## The vehicle or wagon under the mouse that the right button mines (anything held), or [].
func _mineable_mover_under_mouse() -> Array:
	if movers == null or over_gui or _clean_shot or (not has_ground and not mover_pick_3d):
		return []
	if not hovered_mover.is_empty() and MINEABLE_MOVERS.has(_mover_type(hovered_mover)):
		return hovered_mover
	if rig == null:
		return []
	var screen := _aim_screen()
	var r := rig.ray(screen)
	return _nearer_than_aim(movers.pick_ray(r[0], r[1], MINEABLE_MOVERS))


## The vehicle or wagon under the mouse a held repair pack mends (every one the right button mines), or [].
func _repairable_mover_under_mouse() -> Array:
	if movers == null or rig == null or over_gui or _clean_shot:
		return []
	var screen := _aim_screen()
	var r := rig.ray(screen)
	return _nearer_than_aim(movers.pick_ray(r[0], r[1], MINEABLE_MOVERS))


func _mover_type(m: Array) -> String:
	if world == null or world.protos == null:
		return ""
	var proto: ProtoDB.EntityProto = world.protos.entity(int(m[1]))
	return proto.type if proto != null else ""


## A click on a vehicle or wagon (a mover) opens its screen, like Factorio's.
func _open_mover() -> bool:
	var m: Array = hovered_mover
	if m.is_empty() or not OPENABLE_MOVERS.has(_mover_type(m)):
		return false
	var at: Vector2i = m[2]
	_request_open(int(m[0]), {"t": "open", "u": int(m[0]), "p": int(m[1]), "x": at.x, "y": at.y})
	return true


## The unit number of the nearest entity of this prototype the world mirror has, or 0.
func _nearest_named(proto_name: String) -> int:
	var best := 0
	var best_d := INF
	var here := Vector2(avatar.position.x, avatar.position.z) if avatar != null else Vector2.ZERO
	for key in world.entities:
		var r: WorldMirror.Rec = world.entities[key]
		if r.unit == 0 or world.protos.entity(r.proto_id) == null or world.protos.entity(r.proto_id).name != proto_name:
			continue
		var d := r.pos.distance_squared_to(here)
		if d < best_d:
			best_d = d
			best = r.unit
	return best


## Opens a building's screen. From the remote view it may be out of reach: the mod then opens it
## for its settings only, where radars cover it (`rv`), as Factorio 2.x does.
func _request_open(unit: int, cmd: Dictionary) -> void:
	if hud.ui.remote:
		cmd["rv"] = 1
		if hud.ui.viewing_si > 0:
			cmd["si"] = hud.ui.viewing_si
	hud.screen.request(unit, cmd)


## A dead character's corpse.
const CORPSE := "character-corpse"


## The number a corpse's window goes by, for it has no unit number: the bridge's (corpses.lua window_id).
static func corpse_window(fixed: Vector2i) -> int:
	return (1 << 41) + posmod(fixed.x * 40503 + fixed.y, 1 << 31)


func _open(r: WorldMirror.Rec) -> void:
	_request_open(r.unit if r.unit != 0 else corpse_window(r.fixed), {"t": "open", "u": r.unit, "p": r.proto_id, "x": r.fixed.x, "y": r.fixed.y})


func _highlight_chunk_revs(nat: RefCounted, pos: Vector2, radius_chunks: int) -> void:
	var c := WorldMirror.chunk_of(pos)
	nat.call(&"highlight_hash_int", world.entity_count())
	for dy in range(-radius_chunks, radius_chunks + 1):
		for dx in range(-radius_chunks, radius_chunks + 1):
			var cv = world.chunks.get(c + Vector2i(dx, dy))
			nat.call(&"highlight_hash_int", int(cv.content_rev) if cv != null else -1)


func _highlight_cache_hit(nat: RefCounted, placed: ProtoDB.EntityProto, ghost_mode: bool, ground_item: Array) -> bool:
	nat.call(&"highlight_hash_reset")
	if hovered != null:
		nat.call(&"highlight_hash_int", 1)
		nat.call(&"highlight_hash_str", str(hovered.key))
		nat.call(&"highlight_hash_int", hovered.unit)
		nat.call(&"highlight_hash_int", hovered.proto_id)
		nat.call(&"highlight_hash_vec2", hovered.pos)
		nat.call(&"highlight_hash_int", hovered.dir)
		nat.call(&"highlight_hash_int", hovered.extra.hash())
		var h_proto: ProtoDB.EntityProto = world.protos.entity(hovered.proto_id)
		if h_proto != null:
			var h_shown: ProtoDB.EntityProto = world.protos.entity(int(hovered.extra["gh"])) \
				if h_proto.type == "entity-ghost" and hovered.extra.has("gh") else h_proto
			if h_shown != null and (h_shown.type == "roboport" or _shows_network(h_proto)):
				nat.call(&"highlight_hash_int", 1)
				if h_proto.type != "entity-ghost":
					var info: Dictionary = hud.ui.model.hover_info
					if int(info.get("u", 0)) == hovered.unit:
						var rn: Variant = info.get("rn")
						if rn is Array:
							nat.call(&"highlight_hash_int", (rn as Array).size())
							for gp_v in (rn as Array):
								if gp_v is Vector2:
									nat.call(&"highlight_hash_vec2", gp_v as Vector2)
						else:
							nat.call(&"highlight_hash_int", -2)
					else:
						nat.call(&"highlight_hash_int", -1)
				else:
					nat.call(&"highlight_hash_int", -3)
				nat.call(&"highlight_hash_int", roboport_links.version if roboport_links != null else 0)
				nat.call(&"highlight_hash_int", (1 if RoboportLinks.coverage_own else 0)
					| (2 if RoboportLinks.coverage_edge else 0)
					| (4 if RoboportLinks.coverage_edge_thin else 0))
			elif h_proto.type == "electric-pole":
				nat.call(&"highlight_hash_int", 2)
				nat.call(&"highlight_hash_int", hud.ui.model.eprops.size())
			elif DropLane.enabled and (h_proto.type == "inserter" or h_proto.type == "mining-drill" or h_proto.type == "entity-ghost"):
				nat.call(&"highlight_hash_int", 3)
				_highlight_chunk_revs(nat, hovered.pos, 1)
			else:
				nat.call(&"highlight_hash_int", 0)
		else:
			nat.call(&"highlight_hash_int", 0)
	else:
		nat.call(&"highlight_hash_int", 0)
	if not hovered_mover.is_empty():
		nat.call(&"highlight_hash_int", 1)
		nat.call(&"highlight_hash_int", int(hovered_mover[0]))
		nat.call(&"highlight_hash_vec2", hovered_mover[3] as Vector2)
		nat.call(&"highlight_hash_vec2", hovered_mover[4] as Vector2)
		nat.call(&"highlight_hash_float", float(hovered_mover[5]))
		nat.call(&"highlight_hash_float", hovered_mover_lift())
	else:
		nat.call(&"highlight_hash_int", 0)
	if not ground_item.is_empty():
		nat.call(&"highlight_hash_int", 1)
		var gpos: Vector2i = ground_item[0]
		nat.call(&"highlight_hash_int", gpos.x)
		nat.call(&"highlight_hash_int", gpos.y)
		nat.call(&"highlight_hash_int", int(ground_item[1]))
	else:
		nat.call(&"highlight_hash_int", 0)
	if placed != null and has_ground:
		nat.call(&"highlight_hash_int", 1)
		var at := build_point()
		var eff_dir := effective_build_dir(placed, ghost_mode)
		var size := placed.tile_size
		if eff_dir == 4 or eff_dir == 12:
			size = Vector2i(size.y, size.x)
		var pos := Vector2(_snap(at.x, size.x), _snap(at.y, size.y))
		if placed.type == "straight-rail":
			pos = Vector2(floorf(at.x / 2.0) * 2.0 + 1.0, floorf(at.y / 2.0) * 2.0 + 1.0)
		var on_rails := ROLLING_STOCK.has(placed.type)
		var is_rail_att := RailBlocks.is_rail_attachment(placed.type)
		var pos_key: Vector2 = Vector2(floorf(at.x * 4.0), floorf(at.y * 4.0)) if (on_rails or is_rail_att) else pos
		var in_reach := _in_reach(pos, size) if not on_rails else _in_reach(at, size)
		var rad := 2 if placed.type == "electric-pole" or placed.type == "beacon" else 1
		var av_tile := Vector2i(floori(avatar.position.x), floori(avatar.position.z)) if (on_rails and avatar != null) else Vector2i.ZERO
		nat.call(&"highlight_hash_int", placed.id)
		nat.call(&"highlight_hash_vec2", pos_key)
		nat.call(&"highlight_hash_int", eff_dir)
		nat.call(&"highlight_hash_int", 1 if build_mirror else 0)
		nat.call(&"highlight_hash_int", 1 if ghost_mode else 0)
		nat.call(&"highlight_hash_int", 1 if hud.ui.can_build_from_hand() else 0)
		nat.call(&"highlight_hash_int", 1 if items_left(cursor_item) > 0 else 0)
		nat.call(&"highlight_hash_int", 1 if in_reach else 0)
		nat.call(&"highlight_hash_int", av_tile.x)
		nat.call(&"highlight_hash_int", av_tile.y)
		nat.call(&"highlight_hash_int", 1 if hud.ui.model.mines_with_fluid() else 0)
		nat.call(&"highlight_hash_str", str(hud.ui.model.cant_build_reason(placed.id)))
		_highlight_chunk_revs(nat, pos, rad)
		nat.call(&"highlight_hash_int", _sent_unders().size())
		nat.call(&"highlight_hash_str", _mix_refusal(placed, pos, eff_dir, ghost_mode))
		nat.call(&"highlight_hash_int", stock_couple.poll(movers) if on_rails else 0)
		nat.call(&"highlight_hash_int", roboport_links.version if placed.type == "roboport" and roboport_links != null else 0)
		if is_rail_att:
			nat.call(&"highlight_hash_int", rail_blocks.version)
			nat.call(&"highlight_hash_int", 1 if bool(Settings.get_value("interface", "rail_block_vis")) else 0)
			nat.call(&"highlight_hash_int", int(Settings.get_value("interface", "train_vis_length")))
			for rev_v in train_vis.chunk_revs(world):
				nat.call(&"highlight_hash_int", int(rev_v))
		else:
			nat.call(&"highlight_hash_int", 0)
	else:
		nat.call(&"highlight_hash_int", 0)
	nat.call(&"highlight_hash_int", 1 if has_ground else 0)
	nat.call(&"highlight_hash_str", cursor_item)
	nat.call(&"highlight_hash_str", cursor_tool)
	nat.call(&"highlight_hash_str", cursor_quality)
	nat.call(&"highlight_hash_int", GroundHeight.version())
	nat.call(&"highlight_hash_int", hud.ui.model.eprops.size())
	return bool(nat.call(&"highlight_hash_commit"))


static func _beacon_cover() -> PoleCoverage:
	var c := PoleCoverage.new()
	c.type = "beacon"
	c.tint = CursorOverlay.BEACON
	return c


## Whether hovering `proto` shows the logistic network `hinfo`'s `rn` names, as a roboport's does.
static func _shows_network(proto: ProtoDB.EntityProto) -> bool:
	return RoboportLinks.chest_coverage and proto.type == "logistic-container" and not RoboportLinks.coverage_own


## Why the held piece would join two fluids at `pos`, or "" (fluid_mix.gd). Not for a ghost: whether
## Factorio refuses that one isn't known.
func _mix_refusal(proto: ProtoDB.EntityProto, pos: Vector2, dir: int, ghost_mode: bool) -> String:
	if ghost_mode or pipeline_vis.fluids_power == null or not FluidMix.TYPES.has(proto.type):
		return ""
	return fluid_mix.refusal(world, pipeline_vis.fluids_power.fluids, hud.ui.model.eprops, proto, pos, dir,
		build_mirror, _under_reach(proto), _sent_unders())


func _highlight_chunk_sig(pos: Vector2, radius_chunks: int) -> Array[int]:
	var c := WorldMirror.chunk_of(pos)
	var revs: Array[int] = [world.entity_count()]
	for dy in range(-radius_chunks, radius_chunks + 1):
		for dx in range(-radius_chunks, radius_chunks + 1):
			var cv = world.chunks.get(c + Vector2i(dx, dy))
			revs.append(int(cv.content_rev) if cv != null else -1)
	return revs


func _highlight_cache_key(placed: ProtoDB.EntityProto, ghost_mode: bool, ground_item: Array) -> Array:
	var hover_sig: Variant = null
	var hover_chunk_sig: Variant = null
	if hovered != null:
		var h_proto: ProtoDB.EntityProto = world.protos.entity(hovered.proto_id)
		var rn_sig: Variant = null
		if h_proto != null:
			var h_shown: ProtoDB.EntityProto = world.protos.entity(int(hovered.extra["gh"])) \
				if h_proto.type == "entity-ghost" and hovered.extra.has("gh") else h_proto
			if h_shown != null and (h_shown.type == "roboport" or _shows_network(h_proto)):
				if h_proto.type != "entity-ghost":
					var info: Dictionary = hud.ui.model.hover_info
					if int(info.get("u", 0)) == hovered.unit:
						rn_sig = info.get("rn")
				hover_chunk_sig = [
					roboport_links.version if roboport_links != null else 0,
					RoboportLinks.coverage_own, RoboportLinks.coverage_edge, RoboportLinks.coverage_edge_thin,
				]
			elif h_proto.type == "electric-pole":
				hover_chunk_sig = hud.ui.model.eprops.size()
			elif DropLane.enabled and (h_proto.type == "inserter" or h_proto.type == "mining-drill" or h_proto.type == "entity-ghost"):
				hover_chunk_sig = _highlight_chunk_sig(hovered.pos, 1)  # B6: the belt its drop arrow's lane is on
		hover_sig = [hovered.key, hovered.unit, hovered.proto_id, hovered.pos, hovered.dir, hovered.extra.hash(), rn_sig, hover_chunk_sig]
	var mover_sig: Variant = null
	if not hovered_mover.is_empty():
		mover_sig = [hovered_mover[0], hovered_mover[3], hovered_mover[4], hovered_mover[5], hovered_mover_lift()]
	var gi_sig: Variant = [ground_item[0], ground_item[1]] if not ground_item.is_empty() else null
	var placed_sig: Variant = null
	if placed != null and has_ground:
		var at := build_point()
		var eff_dir := effective_build_dir(placed, ghost_mode)
		var size := placed.tile_size
		if eff_dir == 4 or eff_dir == 12:
			size = Vector2i(size.y, size.x)
		var pos := Vector2(_snap(at.x, size.x), _snap(at.y, size.y))
		if placed.type == "straight-rail":
			pos = Vector2(floorf(at.x / 2.0) * 2.0 + 1.0, floorf(at.y / 2.0) * 2.0 + 1.0)
		var on_rails := ROLLING_STOCK.has(placed.type)
		var is_rail_att := RailBlocks.is_rail_attachment(placed.type)
		var pos_key: Vector2 = Vector2(floorf(at.x * 4.0), floorf(at.y * 4.0)) if (on_rails or is_rail_att) else pos
		var in_reach := _in_reach(pos, size) if not on_rails else _in_reach(at, size)
		var rad := 2 if placed.type == "electric-pole" or placed.type == "beacon" else 1
		var av_tile := Vector2i(floori(avatar.position.x), floori(avatar.position.z)) if (on_rails and avatar != null) else Vector2i.ZERO
		var shift_held := Input.is_key_pressed(KEY_SHIFT)
		var ctrl_held := Input.is_key_pressed(KEY_CTRL)
		var build_mode := 2 if (shift_held and ctrl_held) else (1 if (shift_held and DragBuild.shift_ghost_decon) else 0)
		placed_sig = [
			placed.id, pos_key, eff_dir, build_mirror, ghost_mode, build_mode, _can_decon_cliffs(),
			hud.ui.can_build_from_hand(), items_left(cursor_item) > 0, in_reach, av_tile,
			hud.ui.model.mines_with_fluid(), hud.ui.model.cant_build_reason(placed.id),
			_highlight_chunk_sig(pos, rad), _sent_unders().size(),
			_mix_refusal(placed, pos, eff_dir, ghost_mode), stock_couple.poll(movers) if on_rails else 0,
			roboport_links.version if placed.type == "roboport" and roboport_links != null else 0,
			rail_blocks.version if is_rail_att else 0,
			[Settings.get_value("interface", "rail_block_vis"), Settings.get_value("interface", "train_vis_length"),
				train_vis.chunk_revs(world)] if is_rail_att else 0,
		]
	return [
		hover_sig, mover_sig, gi_sig, placed_sig, has_ground,
		cursor_item, cursor_tool, cursor_quality,
		GroundHeight.version(), hud.ui.model.eprops.size(),
	]


## Q3x: Factorio's ghost cursor marker by the pointer while a held building or tile would be placed as a
## ghost (cursor_stack.gd ghost_mark_for); none for tools, blueprints and the rail planner's path.
func _update_ghost_mark() -> void:
	var c = hud.ui.cursor
	if c == null:
		return
	var mark := ""
	if cursor_tool == "" and cursor_item != "" and has_ground:
		var builds := world.protos.placed_entity(cursor_item) != null
		var tile := not builds and not tile_brush.use_of(cursor_item).is_empty()
		mark = c.ghost_mark_for(builds, tile, Input.is_key_pressed(KEY_SHIFT), Input.is_key_pressed(KEY_CTRL),
			hud.count_of(cursor_item), hud.ui.remote)
	c.ghost_mark = mark
	# Factorio's selection-tool pointer (the cross) while a selection tool is held over the world.
	GameCursor.set_selection(selection_kind() != "" and (not c.over_gui or (map_plan != null and map_plan.hovering())))


func _update_highlights() -> void:
	var held := cursor_item if cursor_tool == "" else ""
	var placed: ProtoDB.EntityProto = world.protos.placed_entity(cursor_item) if cursor_item != "" and cursor_tool == "" else null
	if not rail_planner.anchor.is_empty() and not rail_planner.use_of(held).is_empty():
		placed = null  # the planner draws its path instead of one rail
	var ghost_mode := Input.is_key_pressed(KEY_SHIFT) or hud.count_of(cursor_item) == 0 or hud.ui.remote
	var ground_item: Array = []
	if has_ground and cursor_item == "" and cursor_tool == "" and hovered_mover.is_empty() and ground_items != null \
			and (hovered == null or _is_resource(hovered)) and ground_items.count() > 0:
		ground_item = ground_items.item_at(ground)
		if not ground_item.is_empty() and _hover_in_mist(Vector2(ground_item[0]) / 256.0):
			ground_item = []
	var too_far := _hovered_too_far()
	if too_far != _hl_too_far:  # (walking changes it with the mouse still)
		_hl_too_far = too_far
		_hl_cache_valid = false
		if _nat() != null:
			_nat().call(&"highlight_hash_invalidate")
	var cache_eligible := hover_highlight_cache and not _lmb_down and _reverse_from == Vector2.INF \
		and cursor_tool != "spidertron" and cursor_tool != "paste" \
		and cursor_item != "blueprint" and cursor_item != "blueprint-book" \
		and tile_brush.use_of(held).is_empty() and capsule_aim.use_of(held).is_empty() \
		and rail_planner.use_of(held).is_empty() and rail_planner.anchor.is_empty()
	var nat := _nat()
	if _overlay != null:
		_overlay.poll_pending_icons()
	if cache_eligible:
		var hit: bool = _highlight_cache_hit(nat, placed, ghost_mode, ground_item) if nat != null else false
		if nat != null:
			if hit:
				highlight_cache_hits += 1
				pipeline_vis.update(hovered, placed, hud.ui.alt_mode, ground if has_ground else null, hud.ui.model.eprops,
					hud.ui.model.hover_info, hud.ui.model.alerts)
				return
			_hl_cache_valid = true
		else:
			var key := _highlight_cache_key(placed, ghost_mode, ground_item)
			if _hl_cache_valid and key == _hl_cache_key:
				highlight_cache_hits += 1
				pipeline_vis.update(hovered, placed, hud.ui.alt_mode, ground if has_ground else null, hud.ui.model.eprops,
					hud.ui.model.hover_info, hud.ui.model.alerts)
				return
			_hl_cache_valid = true
			_hl_cache_key = key
	else:
		_hl_cache_valid = false
		if nat != null:
			nat.call(&"highlight_hash_invalidate")
	highlight_rebuilds += 1
	_ghost.visible = false
	_ghost_model.visible = false
	for piece in _ghost_pieces:
		piece.visible = false
	_drag_box.visible = false
	_reach_lines.visible = false
	var marks: Array = []
	if hovered != null:
		var proto: ProtoDB.EntityProto = world.protos.entity(hovered.proto_id)
		if proto != null:
			var fc = hovered.extra.get("fc")
			var ghost_proto: ProtoDB.EntityProto = world.protos.entity(int(hovered.extra["gh"])) \
				if proto.type == "entity-ghost" and hovered.extra.has("gh") else null
			var shown_proto: ProtoDB.EntityProto = ghost_proto if ghost_proto != null else proto
			var full_robo := shown_proto.type == "roboport" and roboport_links != null and not RoboportLinks.coverage_own
			marks = hover_marks(proto, hovered.pos, hovered.dir, fc if fc is Array else [], ghost_proto, full_robo, hovered.extra.has("mi"))
			if too_far:
				marks[0]["c"] = CursorOverlay.NOT_ALLOWED
			# B6: the drop arrow on the lane a tie goes to (drop_lane.gd), the record's `mi` when flipped.
			DropLane.apply(marks, world, shown_proto.type, hud.ui.model.eprops.get(shown_proto.id, {}).get("x", {}),
				hovered.pos, hovered.dir, hovered.extra.has("mi"))
			# J4: a pole hovered shows the area it supplies (one held shows every pole's, below).
			pole_cover.world = world
			var supplied := pole_cover.area_of(hovered, hud.ui.model.eprops)
			if supplied.has_area():
				marks.append(CursorOverlay.cover([supplied]))
			marks.append_array(HeatRange.marks(hud.ui.model, shown_proto, hovered.pos, hovered.dir))
			beacon_cover.world = world
			var boosted := beacon_cover.area_of(hovered, hud.ui.model.eprops)
			if boosted.has_area():
				marks.append(CursorOverlay.cover([boosted], beacon_cover.tint))
			if roboport_links != null and _shows_network(proto):
				var chest_info: Dictionary = hud.ui.model.hover_info
				if int(chest_info.get("u", 0)) == hovered.unit:
					marks.append_array(roboport_links.hover_chest(chest_info.get("rn"))["marks"])
			if shown_proto.type == "roboport" and roboport_links != null and full_robo:
				var info: Dictionary = hud.ui.model.hover_info
				var said = info.get("rn") if proto.type == "roboport" and int(info.get("u", 0)) == hovered.unit else null
				var net: Dictionary = roboport_links.hover_network(hovered.unit if proto.type == "roboport" else 0,
					hovered.pos, _logistic_radius(shown_proto.id), said, _construction_radius(shown_proto.id))
				marks.append_array(net["marks"])
	elif not hovered_mover.is_empty():
		marks.append(CursorOverlay.brackets(hovered_mover[3], hovered_mover[4], float(hovered_mover[5]), CursorOverlay.NOT_ALLOWED if too_far else CursorOverlay.SELECTION, hovered_mover_lift()))
	# An item lying on the ground is selected over ore, as in Factorio (J18): its brackets instead.
	if not ground_item.is_empty():
		var half := Vector2(GroundItems.SELECT_HALF, GroundItems.SELECT_HALF)
		marks = [CursorOverlay.brackets(Vector2(ground_item[0]) / 256.0, half)]
	marks.append_array(_update_drag_box())
	if cursor_tool == "spidertron":
		spider_remote.query()
		marks.append_array(spider_remote.marks(movers))
	_update_paste_preview()
	tile_brush.update_preview(held, has_ground, ground, ghost_mode, _rmb_down)
	capsule_aim.update_preview(held, has_ground, ground)
	var rail_mode := RailPlanner.MODE_AVOID if Input.is_key_pressed(KEY_CTRL) and not Input.is_key_pressed(KEY_SHIFT) else RailPlanner.MODE_NORMAL
	var rail_shift := Input.is_key_pressed(KEY_SHIFT) and not rail_planner.anchor.is_empty()
	rail_planner.update(held, has_ground, ground, ghost_mode, rail_mode, rail_shift, _deck_point() if rail_shift else ground)
	_build_refusal = ""
	_tr_held = -1
	stock_couple.clear()
	if placed != null and has_ground:
		var proto := placed
		var at := build_point()  # first person: beside the face looked at (K7)
		var dir := effective_build_dir(proto, ghost_mode)
		var size := proto.tile_size
		if dir == 4 or dir == 12:
			size = Vector2i(size.y, size.x)
		var pos := Vector2(_snap(at.x, size.x), _snap(at.y, size.y))
		if proto.type == "straight-rail":
			pos = Vector2(floorf(at.x / 2.0) * 2.0 + 1.0, floorf(at.y / 2.0) * 2.0 + 1.0)
		# Rolling stock goes on a rail (issue #12): drawn where the mod will put it, green on the
		# rails and red off them, never "blocked" by the rail it stands on.
		var on_rails := ROLLING_STOCK.has(proto.type)
		var is_rail_att := RailBlocks.is_rail_attachment(proto.type)
		var snap_el := 0
		var rail_snap_bad := false
		var over_stock := _stock_to_replace() if on_rails else []
		if not over_stock.is_empty():
			# B7: drawn where the stock it replaces stands, turned its way.
			pos = Vector2(over_stock[2]) / 256.0
			dir = posmod(roundi(-float(over_stock[5]) / TAU * 16.0), 16)
		elif on_rails:
			var spot := _stock_ghost_at(at, proto)
			if spot.is_empty():
				spot = rolling_stock_spot(at, dir)
			if spot.is_empty():
				_build_refusal = LocaleNames.said({"text": "%s must be built on rails" % LocaleNames.entity(proto.name),
					"ls": ["cant-build-reason.no-rail-for-train", LocaleNames.entity(proto.name)]})
				pos = at
			else:
				pos = spot[0]
				dir = spot[1]
				marks.append_array(stock_couple.marks(movers, pos, dir))
		elif is_rail_att:
			rail_blocks.show_blocks = bool(Settings.get_value("interface", "rail_block_vis"))
			var rb := rail_blocks.snap_and_marks(world, proto, at, dir, ghost_mode, hud.ui.model.eprops)
			marks.append_array(rb["marks"])
			pos = rb["pos"]
			dir = int(rb["dir"])
			snap_el = int(rb["el"])
			size = proto.tile_size
			if dir == 4 or dir == 12:
				size = Vector2i(size.y, size.x)
			if not bool(rb["valid"]):
				rail_snap_bad = true
				if _build_refusal == "":
					_build_refusal = str(rb["refusal"])
			elif proto.type == "train-stop":
				# P1: where the stocks of a train stopping there would stand.
				marks.append_array(train_vis.marks(world, pos, dir, int(Settings.get_value("interface", "train_vis_length"))))
			if proto.type != "train-stop" or not bool(rb["valid"]):
				train_vis.shown = []
		# Space Age: the planet's pressure, gravity or magnetic field may forbid it (planet.nb).
		if _build_refusal == "":
			_build_refusal = hud.ui.model.cant_build_reason(proto.id)
		# Empty space (round a platform) holds nothing up: red, as Factorio draws it (F6).
		if _build_refusal == "" and snap_el == 0 and _on_void(pos, size):
			_build_refusal = LocaleNames.said({"text": "Cannot build on %s" % LocaleNames.tile("empty-space"),
				"ls": ["cant-build-reason.cant-build-on-tile", LocaleNames.tile("empty-space")]})
		# An offshore pump (anything with tile rules) shows the tiles it needs, green or red (I10).
		var rules := tile_rule_check(proto, pos, dir)
		marks.append_array(rules[1])
		if _build_refusal == "" and not bool(rules[0]):
			_build_refusal = "Needs water in front and land under it" if proto.type == "offshore-pump" else "Can't be built on these tiles"
		# L8: a drill needs a resource it mines under it (a pumpjack the oil well), as Factorio refuses it; the
		# resources it would mine are marked, and the wells Factorio highlights round the cursor.
		if _build_refusal == "":
			_build_refusal = ResourceHints.mining_refusal(world, hud.ui.model.eprops, proto, pos, hud.ui.model.mines_with_fluid())
		marks.append_array(ResourceHints.drill_marks(world, hud.ui.model.eprops, proto, pos))
		if _build_refusal == "":
			_build_refusal = _mix_refusal(proto, pos, dir, ghost_mode)
		# L2: red, none left, once the builds sent have used up what the inventory shown still holds.
		var shift_held := Input.is_key_pressed(KEY_SHIFT)
		var ctrl_held := Input.is_key_pressed(KEY_CTRL)
		var build_mode := 2 if (shift_held and ctrl_held) else (1 if (shift_held and DragBuild.shift_ghost_decon) else 0)
		var place_ok := (not rail_snap_bad) if is_rail_att else (on_rails or not _blocked(proto, pos, size, true, build_mode))
		var ok := (ghost_mode or (hud.ui.can_build_from_hand() and _in_reach(pos, size) and items_left(cursor_item) > 0)) \
			and place_ok and _build_refusal == ""
		show_build_ghost(proto, pos, ok, ghost_mode, dir, snap_el)
		var x: Dictionary = hud.ui.model.eprops.get(proto.id, {}).get("x", {})
		var full_robo_held := proto.type == "roboport" and roboport_links != null and not RoboportLinks.coverage_own
		# Flipped, its pipes leave on the other side; a drill's drop arrow is moved by DropLane, from where it is unflipped.
		var shown_x := _flipped_pipes(x) if build_mirror else x
		marks.append_array(CursorOverlay.marks_for(proto.type, shown_x, pos, dir, true, [], full_robo_held))
		DropLane.apply(marks, world, proto.type, x, pos, dir, build_mirror)  # B6: flipped with H / V
		if UndergroundPairs.is_underground(proto.type):
			# J24: the connection to the piece it would join and the furthest it may go; red past that.
			# M2: a real build over a plain run of belts marks those it mines.
			marks.append_array(UndergroundPairs.held_marks(world, proto, pos, dir, _under_reach(proto), not ghost_mode, _sent_unders()))
		if proto.type == "roboport" and roboport_links != null:
			var held_lr := _logistic_radius(proto.id)
			if full_robo_held:
				var held_cr := _construction_radius(proto.id)
				var ports: Array = roboport_links.all_ports_near(pos, roboport_links.reach)
				marks.append_array(roboport_links.coverage_marks(ports, [pos, held_lr, held_cr, 0]))
			for l in roboport_links.held_lines(pos, held_lr):
				marks.append(CursorOverlay.line(l[0], l[1]))
		if TurretRanges.is_turret(proto.type):
			_tr_held = proto.id
			_tr_pos = pos
			_tr_dir = dir
		if proto.type == "electric-pole":
			# J4: Factorio's electricity coverage, every pole's round the cursor and the held one's.
			pole_cover.world = world
			marks.append_array(pole_cover.held_marks(proto.id, cursor_quality, pos, hud.ui.model.eprops))
		elif proto.type == "beacon":
			beacon_cover.world = world
			marks.append_array(beacon_cover.held_marks(proto.id, cursor_quality, pos, hud.ui.model.eprops))
		marks.append_array(HeatRange.marks(hud.ui.model, proto, pos, dir))
		_update_reach(proto, pos)
	_overlay.show_marks(marks)
	if placed != null and has_ground and not _ghost.visible and not _ghost_model.visible:
		_hl_cache_valid = false
		if nat != null:
			nat.call(&"highlight_hash_invalidate")
	# N9: the hovered pipeline, and with a fluid entity held in Alt-mode every one round the cursor.
	pipeline_vis.update(hovered, placed, hud.ui.alt_mode, ground if has_ground else null, hud.ui.model.eprops,
		hud.ui.model.hover_info, hud.ui.model.alerts)


## B2: the turret ranges for this frame (turret_ranges.gd lays them again only when they change): the
## held turret's and its fellows', a held blueprint's turrets' when "Show turret radius when blueprinting"
## is on, and the hovered turret's own; Alt-mode alone shows none (`--turret-ranges-alt=on`: with the setting
## on, every turret's round the cursor in Alt-mode, as before).
func _update_turret_ranges() -> void:
	var held := _tr_held if has_ground and cursor_item != "" and cursor_tool == "" else -1
	var setting := bool(Settings.get_value("interface", "turret_radius"))
	var bp: Array = bp_preview.turret_spots if setting and bp_preview.visible else _no_turret_spots
	var bp_at := Vector2(bp_preview.position.x, bp_preview.position.z)
	var hov_id := -1
	var hov_pos := Vector2.ZERO
	var hov_dir := 0
	if hovered != null and held < 0:
		var hp = world.protos.entity(hovered.proto_id)
		if hp != null and TurretRanges.is_turret(str(hp.type)):
			hov_id = int(hovered.proto_id)
			hov_pos = hovered.pos
			hov_dir = int(hovered.dir)
	turret_ranges.update(held, _tr_pos, _tr_dir, bp, bp_at, bp_preview.turret_version * 4096 + bp.size(),
		setting and hud.ui.alt_mode, ground, has_ground, hud.ui.model.eprops, hov_id, hov_pos, hov_dir)


## A roboport prototype's logistic radius (tiles) from its `eprops` overlay.
func _logistic_radius(proto_id: int) -> float:
	return float(hud.ui.model.eprops.get(proto_id, {}).get("x", {}).get("lr", 25.0))


## A roboport prototype's construction radius (tiles) from its `eprops` overlay.
func _construction_radius(proto_id: int) -> float:
	return float(hud.ui.model.eprops.get(proto_id, {}).get("x", {}).get("cr", 55.0))


## Q5: whether the player's force has researched cliff deconstruction (`cinfo` `cde`).
func _can_decon_cliffs() -> bool:
	return hud != null and hud.ui != null and hud.ui.model != null \
		and int(hud.ui.model.character_info.get("cde", 0)) != 0


## The held item's entity where it would go: its model (or its picture card, a mod's building as the
## world draws it, or else a box) turned and flipped as it would be built, translucent, red when it
## can't be built there.
func show_build_ghost(proto: ProtoDB.EntityProto, pos: Vector2, ok: bool, ghost_mode: bool, dir := -1, el := 0) -> void:
	if dir < 0:
		dir = build_dir
	var extra := build_extra(proto, pos, dir, el)
	# The model is read on a worker thread the first time (mesh_for alone parsed its .glb here, in
	# the frame the item was first held): nothing shows for the few frames until it is made.
	if not ModelLibrary.entity_ready(proto.name, proto.type, MirroredModels.with_flip(extra) if build_mirror else extra, dir):
		return
	var flip := Basis.from_scale(Vector3(-1, 1, 1)) if build_mirror else Basis.IDENTITY
	var b_ends := Ghosts.lone_belt_ends(proto.type, extra)
	var cb := world.cargo_mask(WorldMirror.cargo_rect(proto, pos), true) if proto.type == "cargo-bay" else -1
	var fb: Variant = world._fluid_ports.get(proto.id) if world != null else null
	var pieces := Ghosts.ghost_pieces(proto.name, proto.type, extra, dir, pos, b_ends, flip, cb, fb)
	if not pieces.is_empty():
		var mat: ShaderMaterial = _ghost_model_materials[("ghost" if ghost_mode else "ok") if ok else "bad"]
		Ghosts.hold(_ghost_model, pieces[0][0], mat, _ghost_model_pictures)
		_ghost_model.transform = pieces[0][1]
		_ghost_model.visible = true
		for pi in range(1, pieces.size()):
			var piece := _ghost_piece(pi - 1)
			Ghosts.hold(piece, pieces[pi][0], mat, _ghost_model_pictures)
			piece.transform = pieces[pi][1]
			piece.set_meta("model", "")
			piece.visible = piece.mesh != null
		return
	var lift := Visuals.flight_lift(proto.type)
	var card := SpriteStandins.card(proto.name, dir, proto.size(), proto.type) if proto.type != "resource" else null
	if card != null:
		# The card faces Factorio's camera whatever the direction (the direction picks the picture).
		_ghost_model.remove_meta("worn")
		_ghost_model.mesh = card
		_ghost_model.transform = SpriteStandins.transform(pos, lift)
		_ghost_model.material_override = SpriteStandins.ghost_material(card, _ghost_model_tints[("ghost" if ghost_mode else "ok") if ok else "bad"])
		_ghost_model.visible = true
		return
	_ghost.transform = Visuals.placeholder_transform(proto, pos, dir, Visuals.height_for(proto), lift)
	_ghost.transform.basis = _ghost.transform.basis * flip
	_ghost.material_override = (_ghost_blue if ghost_mode else _ghost_ok) if ok else _ghost_bad
	_ghost.visible = true


func _ghost_piece(i: int) -> MeshInstance3D:
	while i >= _ghost_pieces.size():
		var mi := MeshInstance3D.new()
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		world.add_child(mi)
		_ghost_pieces.append(mi)
	return _ghost_pieces[i]


## An `eprops` overlay with its fluid connections as a flipped one's, all else as it is.
static func _flipped_pipes(x: Dictionary) -> Dictionary:
	if not x.has("fb"):
		return x
	var out := x.duplicate()
	out["fb"] = MirroredModels.props({"fb": x["fb"]})["fb"]
	return out


## What hovering over an entity shows, like Factorio: its selection box's corners, and from its
## `eprops` overlay an inserter's pickup and drop arrows, a roboport's logistic and construction
## areas, a mining drill's area and output, fluid connections.
func hover_marks(proto: ProtoDB.EntityProto, pos: Vector2, dir: int, fc: Array = [], ghost_proto: ProtoDB.EntityProto = null, skip_roboport_area := false,
		flipped := false) -> Array:
	var target_proto: ProtoDB.EntityProto = ghost_proto if ghost_proto != null else proto
	var rect := WorldMirror.selection_rect(target_proto, pos, dir)
	var marks: Array = [CursorOverlay.brackets(rect.get_center(), rect.size * 0.5)]
	var x: Dictionary = hud.ui.model.eprops.get(target_proto.id, {}).get("x", {})
	if flipped:
		x = _flipped_pipes(x)
	marks.append_array(CursorOverlay.marks_for(target_proto.type, x, pos, dir, false, fc, skip_roboport_area))
	return marks


## The extra data the held item's model is picked by (ModelLibrary.model_name), as the entity would
## have it there: a straight belt, an underground's end (an exit when the nearest underground of its
## kind behind it facing the same way, or its ghost, is an entrance: the mod builds it so), a pipe joined
## to what it would join there (L8, resource_hints.gd), a lone wall piece.
func build_extra(proto: ProtoDB.EntityProto, pos: Vector2, dir: int, el := 0) -> Dictionary:
	match proto.type:
		"transport-belt":
			return {"s": "s"}
		"pipe", "heat-pipe":
			var tile := Vector2i(floori(pos.x), floori(pos.y))
			return {"pc": ResourceHints.held_pipe_mask(world, hud.ui.model.eprops if hud != null else {}, tile, proto.type == "heat-pipe")}
		"wall":
			return {"wc": 0}
		"underground-belt":
			var join := UndergroundPairs.held_join(world, proto, pos, dir, _under_reach(proto), _sent_unders())
			return {"u": "o" if not join.is_empty() and not bool(join["far"]) else "i"}
		"mining-drill":
			if hud == null or hud.ui == null or hud.ui.model == null or world == null:
				return {}
			var eprops: Dictionary = hud.ui.model.eprops
			var x: Dictionary = (eprops.get(proto.id, {}) as Dictionary).get("x", {})
			if not ResourceHints._takes_fluid(x):
				return {}
			var cats := ResourceHints._categories(x)
			var r := float(x.get("mr", 0.0))
			for pair in ResourceHints.resources_in(world, pos, r, eprops):
				var rx: Dictionary = (eprops.get((pair[1] as ProtoDB.EntityProto).id, {}) as Dictionary).get("x", {})
				var cat := str(rx.get("rk", ""))
				if (cats.is_empty() or cat == "" or cats.has(cat)) and rx.has("rf"):
					return {"fa": 1}
			return {}
		"rail-signal", "rail-chain-signal":
			return {"el": 1} if el == 1 else {}
	return {}


## The undergrounds just sent to be built that the world doesn't have yet (predicted.gd, M2): the
## cursor pairs with them as the build will.
func _sent_unders() -> Array:
	return predicted.sent_undergrounds() if predicted != null else []


## An underground belt's or pipe-to-ground's reach from the mod's `eprops` (its max_distance), or 0.
func _under_reach(proto: ProtoDB.EntityProto) -> int:
	return int(hud.ui.model.eprops.get(proto.id, {}).get("under", 0.0)) if proto != null else 0


## Factorio's build previews: an electric pole's wires to the poles in reach (its supply area, with
## the poles' round it, is the overlay's: pole_coverage.gd; an underground's reach too, J24). From the
## mod's `eprops`.
func _update_reach(proto: ProtoDB.EntityProto, pos: Vector2) -> void:
	var props: Dictionary = hud.ui.model.eprops.get(proto.id, {})
	if props.is_empty():
		return
	var wire := float(props.get("wire", 0.0))
	_reach_mesh.clear_surfaces()
	var lines := 0
	if wire > 0.0:
		_reach_mesh.surface_begin(Mesh.PRIMITIVE_LINES)
		var center := WorldMirror.chunk_of(pos)
		# A wire needs both poles' reach: the shorter of the two (a big pole next to a small one
		# connects at the small one's), and a new pole takes the nearest five.
		var nat := _nat()
		if nat != null:
			var pole_pos := PackedVector2Array()
			var pole_wires := PackedFloat32Array()
			for dy in range(-1, 2):
				for dx in range(-1, 2):
					var cv = world.chunks.get(center + Vector2i(dx, dy))
					if cv == null:
						continue
					for r in cv.entities.values():
						var other: ProtoDB.EntityProto = world.protos.entity(r.proto_id)
						if other == null or other.type != "electric-pole":
							continue
						pole_pos.append(r.pos)
						pole_wires.append(float(hud.ui.model.eprops.get(r.proto_id, {}).get("wire", wire)))
			var top_poles: PackedVector2Array = nat.call(&"nearest_poles", pole_pos, pole_wires, pos, wire, 5)
			for np in top_poles:
				_reach_mesh.surface_add_vertex(Vector3(pos.x, 2.0, pos.y))
				_reach_mesh.surface_add_vertex(Vector3(np.x, 2.0, np.y))
				lines += 1
		else:
			var near: Array = []
			for dy in range(-1, 2):
				for dx in range(-1, 2):
					var cv = world.chunks.get(center + Vector2i(dx, dy))
					if cv == null:
						continue
					for r in cv.entities.values():
						var other: ProtoDB.EntityProto = world.protos.entity(r.proto_id)
						if other == null or other.type != "electric-pole":
							continue
						var reach := minf(wire, float(hud.ui.model.eprops.get(r.proto_id, {}).get("wire", wire)))
						var dist: float = r.pos.distance_to(pos)
						if dist <= reach:
							near.append([dist, r.pos])
			near.sort_custom(func(a: Array, b: Array) -> bool: return a[0] < b[0])
			for n in near.slice(0, 5):
				_reach_mesh.surface_add_vertex(Vector3(pos.x, 2.0, pos.y))
				_reach_mesh.surface_add_vertex(Vector3(n[1].x, 2.0, n[1].y))
				lines += 1
		if lines == 0:  # an empty surface isn't allowed
			_reach_mesh.surface_add_vertex(Vector3(pos.x, 2.0, pos.y))
			_reach_mesh.surface_add_vertex(Vector3(pos.x, 2.0, pos.y))
		_reach_mesh.surface_end()
		_reach_lines.visible = true


## The selection tool held, for its sounds (action_sounds.gd): "blueprint", "copy", "cut", "decon" (the
## tool or the planner item), "upgrade", or "".
func selection_kind() -> String:
	if cursor_tool in ["copy", "cut", "blueprint", "decon"]:
		return cursor_tool
	if cursor_tool == "":
		return {"deconstruction-planner": "decon", "upgrade-planner": "upgrade"}.get(cursor_item, "")
	return ""


## The box being dragged with a planner or tool, in its colour, and Factorio's highlight round
## each entity it will take (marks for the overlay).
func _update_drag_box() -> Array:
	var reverse := _reverse_from != Vector2.INF and (cursor_item == "upgrade-planner" or cursor_tool == "spidertron")
	if not (_lmb_down or reverse) or not has_ground:
		return []
	var kind := cursor_tool
	if kind == "":
		kind = {"deconstruction-planner": "decon", "upgrade-planner": "upgrade"}.get(cursor_item, "")
	if kind == "" or kind == "paste":
		return []
	var shift := selecting_alt() and not reverse
	var cancel := shift and kind in ["decon", "upgrade"]
	var r := Rect2(_reverse_from if reverse else _drag_from, Vector2.ZERO).expand(ground)
	var color := selection_color(kind, shift, reverse) if kind != "spidertron" else SpiderRemote.box_color(shift, reverse)
	var material := GroundHeight.mark_material(Color(color, 0.95), false)
	var t := BOX_EDGE
	var c := r.get_center()
	# top, bottom, left, right
	var edges := [[Vector2(c.x, r.position.y), Vector2(r.size.x + t, t)], [Vector2(c.x, r.end.y), Vector2(r.size.x + t, t)],
		[Vector2(r.position.x, c.y), Vector2(t, r.size.y + t)], [Vector2(r.end.x, c.y), Vector2(t, r.size.y + t)]]
	_drag_box.transform = Transform3D.IDENTITY
	for i in 4:
		var edge := _drag_box.get_child(i) as MeshInstance3D
		var at: Vector2 = edges[i][0]
		var sz: Vector2 = edges[i][1]
		edge.transform = Transform3D(Basis.from_scale(Vector3(sz.x, 0.04, sz.y)), Vector3(at.x, 0.05, at.y))
		edge.material_override = material
	_drag_box.visible = true
	var marks: Array = []
	if kind == "spidertron":
		for u in SpiderRemote.spiders_in(movers, r):
			var at = movers.position_of(u)
			if at is Vector3:
				marks.append(CursorOverlay.brackets(Vector2(at.x, at.z), Vector2(1.5, 1.5), 0.0, color))
		return marks
	for e in (selected_by(kind, r, cancel) if not reverse else downgraded_by(r)):
		var proto: ProtoDB.EntityProto = world.protos.entity(e.proto_id)
		var box := WorldMirror.selection_rect(proto, e.pos, e.dir)
		marks.append(CursorOverlay.brackets(box.get_center(), box.size * 0.5, 0.0, color))
		if marks.size() >= 400:
			break
	if kind == "upgrade" and not cancel and not reverse:
		for b in stock_upgraded_by(r):
			marks.append(CursorOverlay.brackets(b[0], b[1], float(b[2]), color))
	return marks


## B7 (2.1.7): the locomotives and wagons an upgrade planner's box takes (its mappings name them; the
## base game's are quality upgrades), as [centre, half size, yaw] for their brackets. They are movers,
## not the world's records (selected_by).
func stock_upgraded_by(r: Rect2) -> Array:
	var out: Array = []
	if not stock_replace or movers == null or cursor_tool != "":
		return out
	var settings = BpString.body(hud.ui.planners.held_record).get("settings", {}) if not hud.ui.planners.held_record.is_empty() else {}
	var names := {}
	if settings is Dictionary:
		for m in BpString._list(settings.get("mappers")):
			if m.get("from") is Dictionary and m.get("to") is Dictionary:
				names[str(m["from"].get("name", ""))] = true
	if names.is_empty():
		return out
	for unit in movers._movers:
		var m = movers._movers[unit]
		var proto: ProtoDB.EntityProto = world.protos.entity(m.proto_id)
		if proto == null or not ROLLING_STOCK.has(proto.type) or not names.has(proto.name) or m.fogged:
			continue
		var yaw: float = m.node.rotation.y
		var half: Vector2 = proto.size() * 0.5
		var c := proto.center()
		var at: Vector3 = m.node.global_transform * Vector3(c.x, 0.0, c.y) if m.node.is_inside_tree() else m.node.position
		var reach := Vector2(absf(cos(yaw)) * half.x + absf(sin(yaw)) * half.y, absf(sin(yaw)) * half.x + absf(cos(yaw)) * half.y)
		if selection_touches(Rect2(Vector2(at.x, at.z) - reach, reach * 2.0), r):
			out.append([Vector2(at.x, at.z), half, yaw])
	return out


## The selection box: four thin edges under one node (the node itself draws nothing).
func _box_edges() -> void:
	_drag_box.mesh = null
	while _drag_box.get_child_count() < 4:
		var edge := MeshInstance3D.new()
		edge.mesh = Visuals.box_mesh()
		edge.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_drag_box.add_child(edge)


## Factorio's selection colour of a tool: select, alt_select (Shift) or reverse_select (right-drag).
static func selection_color(kind: String, shift: bool, reverse := false) -> Color:
	if reverse and kind == "upgrade":
		return SELECT_COLORS["upgrade_reverse"]
	return SELECT_COLORS.get(kind + ("_alt" if shift else ""), SELECT_COLORS["blueprint"])


## What an upgrade planner's right-drag takes: what its mappings lead to (downgraded back).
func downgraded_by(r: Rect2) -> Array:
	var settings = BpString.body(hud.ui.planners.held_record).get("settings", {}) if not hud.ui.planners.held_record.is_empty() else {}
	var targets := {}
	if settings is Dictionary:
		for m in BpString._list(settings.get("mappers")):
			if m.get("to") is Dictionary and m.get("from") is Dictionary:
				targets[str(m["to"].get("name", ""))] = true
	var out: Array = []
	var c0 := WorldMirror.chunk_of(r.position)
	var c1 := WorldMirror.chunk_of(r.end)
	for cy in range(c0.y, c1.y + 1):
		for cx in range(c0.x, c1.x + 1):
			var cv = world.chunks.get(Vector2i(cx, cy))
			if cv == null:
				continue
			for e in cv.entities.values():
				var proto: ProtoDB.EntityProto = world.protos.entity(e.proto_id)
				if proto != null and r.has_point(e.pos) and targets.has(proto.name):
					out.append(e)
	return out


## Whether a selection area takes an entity with this selection box: the two overlap, or the area is
## a point (a click) inside the box.
static func selection_touches(box: Rect2, area: Rect2) -> bool:
	var nat := _static_nat()
	if nat != null:
		return bool(nat.call(&"selection_touches", box, area))
	return box.intersects(area.grow(0.01))


## The entities a selection of this kind over the rect takes, as Factorio picks them: the
## deconstruction planner by its filters (whitelist / blacklist, trees and rocks only), the
## upgrade planner what it has a mapping for, blueprints and copies the force's buildings (not
## trees, rocks or ore); with `cancel`, what carries that mark.
func selected_by(kind: String, r: Rect2, cancel: bool) -> Array:
	var out: Array = []
	var planner: Dictionary = hud.ui.planners.held_record if cursor_tool == "" else {}
	var settings = BpString.body(planner).get("settings", {}) if not planner.is_empty() else {}
	if not (settings is Dictionary):
		settings = {}
	var filters := {}
	for f in BpString._list(settings.get("entity_filters")):
		filters[str(f.get("name", ""))] = true
	var blacklist := int(settings.get("entity_filter_mode", 0)) == 1
	var nature_only := bool(settings.get("trees_and_rocks_only", false))
	# U2: the depleted-drill filter takes only mining drills with nothing left to mine: the ones the
	# alerts name (its nearest), as the mod decides by their mining areas.
	var depleted_only := kind == "decon" and not nature_only and PlannerWindow.depleted_filter \
		and bool(settings.get(PlannerWindow.DEPLETED_KEY, false))
	var depleted := {}
	if depleted_only and hud.ui.model != null:
		for al in hud.ui.model.alerts:
			if str(al.get("kind", "")) == "depleted":
				for d in al.get("entities", []):
					depleted[int(d.get("unit", 0))] = true
	var upgrades := {}
	for m in BpString._list(settings.get("mappers")):
		if m.get("from") is Dictionary:
			upgrades[str(m["from"].get("name", ""))] = true
	# The game takes what the area touches (the selection box overlapping it), not only what has its
	# middle inside; a bare click is a point. Entities sit in the chunk of their middle, so look a
	# big machine's reach further.
	var reach := r.grow(8.0)
	var c0 := WorldMirror.chunk_of(reach.position)
	var c1 := WorldMirror.chunk_of(reach.end)
	for cy in range(c0.y, c1.y + 1):
		for cx in range(c0.x, c1.x + 1):
			var cv = world.chunks.get(Vector2i(cx, cy))
			if cv == null:
				continue
			for e in cv.entities.values():
				var proto: ProtoDB.EntityProto = world.protos.entity(e.proto_id)
				if proto == null or proto.type == "resource" or proto.type == "character":
					continue
				if not selection_touches(WorldMirror.selection_rect(proto, e.pos, e.dir), r):
					continue
				var nature := NATURE_TYPES.has(proto.type)
				var ok := false
				match kind:
					"decon":
						if cancel:
							ok = e.extra.has("d")
						elif nature_only:
							ok = nature
						elif filters.is_empty():
							ok = true
						else:
							ok = filters.has(proto.name) != blacklist
						if ok and depleted_only:
							ok = proto.type == "mining-drill" and (cancel or depleted.has(e.unit))
					"upgrade":
						ok = e.extra.has("up") if cancel else (upgrades.is_empty() or upgrades.has(proto.name)) and not nature and proto.type != "entity-ghost"
					_:
						ok = not nature and e.unit > 0
				if ok:
					out.append(e)
	return out


## While pasting, or holding a blueprint: its entities as their models in Factorio's ghost blue
## round the mouse, red where they can't go, turned with R and flipped with H / V
## (blueprint_preview.gd, K11).
func _update_paste_preview() -> void:
	var held := has_ground and cursor_tool == "" and cursor_item in ["blueprint", "blueprint-book"]
	if not has_ground or not (held or cursor_tool == "paste"):
		bp_preview.clear()
		return
	var turn := build_dir / 4
	var mode := build_mode_of(Input.is_key_pressed(KEY_SHIFT), Input.is_key_pressed(KEY_CTRL))
	if held:
		var used := 0
		if not hud.ui.planners.held_preview_ready(world.protos):
			var t0 := Time.get_ticks_usec()
			var whole: bool = hud.ui.planners.held_preview_step(world.protos, FrameBudget.grant(&"blueprint"))
			used = Time.get_ticks_usec() - t0
			if not whole:
				FrameBudget.spent(&"blueprint", used, hud.ui.planners.held_preview_left())
				bp_preview.usec_spent += used
				bp_preview.wait_for_list()
				return
		var entries: Array = hud.ui.planners.held_preview(world.protos)
		bp_preview.show_blueprint(["bp", hud.ui.planners.preview_version], entries, hud.ui.planners.held_preview_tiles(),
			blueprint_preview_centre(ground), turn, build_mirror, mode, used)
		return
	var clip: Array = hud.ui.model.clipboard
	if clip.is_empty():
		bp_preview.clear()
		return
	bp_preview.show_blueprint(["clip", _clip_version], clip, [], _paste_centre(clip[0], turn), turn, build_mirror, mode)


## Where the clipboard's middle goes (its offsets are from the middle of its footprints): the mouse,
## moved as little as puts its first entity on the tile grid, as Factorio pastes it.
func _paste_centre(first: Dictionary, turn: int) -> Vector2:
	return _paste_centre_at(ground, first, turn)


func _paste_centre_at(at: Vector2, first: Dictionary, turn: int) -> Vector2:
	var proto: ProtoDB.EntityProto = world.protos.entity(int(first["p"]))
	if proto == null:
		return Vector2(roundf(at.x), roundf(at.y))
	var offset: Vector2 = first["at"]
	var nat := _nat()
	if nat != null:
		return nat.call(&"paste_centre_at", at, offset, proto.tile_size, int(first["d"]), turn)
	for t in turn:
		offset = Vector2(-offset.y, offset.x)
	var size := proto.tile_size
	if posmod(int(first["d"]) + turn * 4, 8) == 4:
		size = Vector2i(size.y, size.x)
	var on := at + offset
	return Vector2(_snap(on.x, size.x), _snap(on.y, size.y)) - offset  # exact: half tiles less half tiles


## L2: how many of `item` the hand can still build with: the inventory shown less the builds sent
## that it hasn't lost yet (predicted.gd spend; the inventory alone with `--build-spend=off`).
func items_left(item: String) -> int:
	var unpaid := predicted.unpaid(item) if predicted != null else 0
	return maxi(0, hud.count_of(item) - unpaid)


## Within the character's build distance, to the footprint's nearest edge; the bridge goes by the same (puppet.lua
## in_build_reach). That Factorio measures to the edge too isn't checked in the game.
func _in_reach(pos: Vector2, size: Vector2i) -> bool:
	if avatar == null:
		return true
	var c := avatar.ground_position()
	var nat := _nat()
	if nat != null:
		return bool(nat.call(&"in_reach", c, pos, size, build_reach()))
	var half := Vector2(size) * 0.5
	var d := Vector2(maxf(0.0, absf(c.x - pos.x) - half.x), maxf(0.0, absf(c.y - pos.y) - half.y))
	return d.length() <= build_reach()


## Half an ore's collision box, whose edge the game measures its reach to (measured in 2.1.28).
const ORE_EDGE := 0.1
## An allowance to the middle of something to mine that isn't ore (a tree, a machine): the bridge asks the game,
## which measures to the edge; this only decides whether the hand swings before its answer.
const MINE_EDGE := 1.5


## The character's build distance now (other mods and research may add to it), from `cinfo`.
func build_reach() -> float:
	if hud != null and hud.ui != null and hud.ui.model != null:
		return hud.ui.model.build_reach()
	return BUILD_REACH


## Types that fast-replace each other across types, by their fast_replaceable_group in 2.1's base
## data: belts, undergrounds and splitters ("transport-belt"); pipes and pipes-to-ground ("pipe"); chests and
## logistic chests ("container"); walls and gates ("wall").
const REPLACE_GROUPS := {"transport-belt": "belt", "underground-belt": "belt", "splitter": "belt",
	"pipe": "pipe", "pipe-to-ground": "pipe", "container": "container", "logistic-container": "container",
	"wall": "wall", "gate": "wall"}


## `eprops`' `x` overlay of a prototype (fg, cb, wb: what the game's own placement rules read), {} when unknown.
func _xprops(proto: ProtoDB.EntityProto) -> Dictionary:
	if hud == null or hud.ui == null or hud.ui.model == null:
		return {}
	var e = hud.ui.model.eprops.get(proto.id)
	return e.get("x", {}) if e is Dictionary else {}


## A collision box (`cb`: four numbers from the centre facing north) of a prototype, or its selection box.
func _solid_rect(proto: ProtoDB.EntityProto, pos: Vector2, dir: int) -> Rect2:
	var cb = _xprops(proto).get("cb")
	var nat := _nat()
	if cb is Array and cb.size() == 4:
		if nat != null:
			return nat.call(&"box_rect", Vector2(float(cb[0]), float(cb[1])), Vector2(float(cb[2]), float(cb[3])), pos, dir)
		return WorldMirror.box_rect(Vector2(float(cb[0]), float(cb[1])), Vector2(float(cb[2]), float(cb[3])), pos, dir)
	if nat != null:
		return nat.call(&"selection_rect", proto.box_min, proto.box_max, pos, dir)
	return WorldMirror.selection_rect(proto, pos, dir)


## Something other than ore, ghosts or what the item can replace (the same entity: it turns; the
## same fast-replace group and size: a fast-replace, like a faster belt) is in the footprint. Movers aren't checked. With
## `replacing` (the build cursor's colour), what it replaces across types doesn't count either: a
## splitter or an underground over belts, a pipe-to-ground over pipes, as Factorio shows them (J9).
## What is in the way is its collision box, not its selection box: a tree's crown, or a belt's tile, is
## not solid (a chest stands a tile from a tree Factorio shows red under), and water stops an entity whose
## collision mask holds it (a chest on a lake).
func _blocked(proto: ProtoDB.EntityProto, pos: Vector2, size: Vector2i, replacing := false, mode := 0) -> bool:
	var held_x := _xprops(proto)
	var cb = held_x.get("cb")
	var has_held_cb := cb is Array and (cb as Array).size() == 4
	var nat := _nat()
	var area: Rect2
	if nat != null:
		var hmin := Vector2(float(cb[0]), float(cb[1])) if has_held_cb else Vector2.ZERO
		var hmax := Vector2(float(cb[2]), float(cb[3])) if has_held_cb else Vector2.ZERO
		area = nat.call(&"held_build_area", pos, size, proto.tile_size, has_held_cb, hmin, hmax)
	else:
		area = Rect2(pos - Vector2(size) * 0.5, Vector2(size)).grow(-0.05)
		if has_held_cb:
			var half := Vector2(float(cb[2]) - float(cb[0]), float(cb[3]) - float(cb[1])) * 0.5
			if (size.x != proto.tile_size.x or size.y != proto.tile_size.y) and size.x == proto.tile_size.y:
				half = Vector2(half.y, half.x)
			area = Rect2(pos - half, half * 2.0).grow(-0.01)
	if area.size.x <= 0.0 or area.size.y <= 0.0:
		return false
	if held_x.has("wb") and not held_x.has("tb") and _on_water(area):
		return true
	if mode >= 2:
		return false
	var decon_cliffs := mode == 1 and _can_decon_cliffs()
	var fg := str(held_x.get("fg", ""))
	var group := str(REPLACE_GROUPS.get(proto.type, "")) if replacing and fg == "" else ""
	var cand_pos := PackedVector2Array()
	var cand_dir := PackedInt32Array()
	var cand_has_cb := PackedByteArray()
	var cand_cb_min := PackedVector2Array()
	var cand_cb_max := PackedVector2Array()
	var cand_sel_min := PackedVector2Array()
	var cand_sel_max := PackedVector2Array()
	for r: WorldMirror.Rec in world.entities_overlapping(area):
		var other: ProtoDB.EntityProto = world.protos.entity(r.proto_id)
		if other == null or other.type in ["resource", "entity-ghost", "tile-ghost"]:
			continue
		if mode == 1 and (other.type in ["tree", "simple-entity", "plant"] or (decon_cliffs and other.type == "cliff")):
			continue
		if fg != "":
			# The game's own rule (fast_replaceable_group): the same group, and the same size where it
			# stands (a belt group's pieces, a splitter over two belts, any size).
			if str(_xprops(other).get("fg", "")) == fg:
				if fg == "transport-belt" and replacing:
					continue
				if other.tile_size == proto.tile_size and r.pos.distance_to(pos) < 0.75:
					continue
				if other.tile_size.x == proto.tile_size.y and other.tile_size.y == proto.tile_size.x and r.pos.distance_to(pos) < 0.75:
					continue
		else:
			# The same type: a fast-replace (or the same thing turning) where it stands on the same spot;
			# overlapping one a tile along (an assembler over an assembler) is in the way, as in Factorio.
			if other.type == proto.type and (r.pos.distance_to(pos) < 0.75 or proto.type.contains("rail")):
				continue
			if group != "" and REPLACE_GROUPS.get(other.type, "") == group:
				continue
		if proto.type.contains("rail") and other.type == proto.type:
			continue
		if nat != null:
			var ocb = _xprops(other).get("cb")
			var ohas_cb := ocb is Array and (ocb as Array).size() == 4
			cand_pos.append(r.pos)
			cand_dir.append(r.dir)
			cand_has_cb.append(1 if ohas_cb else 0)
			cand_cb_min.append(Vector2(float(ocb[0]), float(ocb[1])) if ohas_cb else Vector2.ZERO)
			cand_cb_max.append(Vector2(float(ocb[2]), float(ocb[3])) if ohas_cb else Vector2.ZERO)
			cand_sel_min.append(other.box_min)
			cand_sel_max.append(other.box_max)
		else:
			var other_rect := _solid_rect(other, r.pos, r.dir)
			if other_rect.size.x > 0.0 and other_rect.size.y > 0.0 and other_rect.intersects(area):
				return true
	if nat != null and not cand_pos.is_empty():
		return bool(nat.call(&"check_rects_intersect", area, cand_pos, cand_dir, cand_has_cb,
			cand_cb_min, cand_cb_max, cand_sel_min, cand_sel_max))
	return false


## Whether a tile under `area` (its footprint's collision box) is water.
func _on_water(area: Rect2) -> bool:
	for y in range(floori(area.position.y), floori(area.end.y - 0.0001) + 1):
		for x in range(floori(area.position.x), floori(area.end.x - 0.0001) + 1):
			var id: int = world.tile_at(x, y)
			if id >= 0 and world.protos.is_water(id):
				return true
	return false


## The ghost of a held carriage under `at` (inside its selection box, turned as it stands), which the mod fills in where
## it stands (building.lua, stock_ghost_under): [position, direction], the nearest one's, or [].
func _stock_ghost_at(at: Vector2, proto: ProtoDB.EntityProto) -> Array:
	var best: WorldMirror.Rec = null
	var best_d := INF
	var center := WorldMirror.chunk_of(at)
	for dy in range(-1, 2):
		for dx in range(-1, 2):
			var cv = world.chunks.get(center + Vector2i(dx, dy))
			if cv == null:
				continue
			for r in cv.entities.values():
				if not r.extra.has("gh") or int(r.extra["gh"]) != proto.id:
					continue
				var off: Vector2 = (at - r.pos).rotated(-TAU * r.dir / 16.0)
				var d: float = off.length()
				if absf(off.x) <= proto.box_max.x and absf(off.y) <= proto.box_max.y and d < best_d:
					best = r
					best_d = d
	return [] if best == null else [best.pos, best.dir]


## Where held rolling stock goes, as the mod builds it (building.lua, on_rail): on the nearest
## straight rail within RAIL_SEARCH tiles of `at`, facing along it (`dir` picks which way along).
## [position, direction], or [] with no rail there.
func rolling_stock_spot(at: Vector2, dir: int) -> Array:
	var nat := _nat()
	var center := WorldMirror.chunk_of(at)
	if nat != null:
		var rpos := PackedVector2Array()
		var rdir := PackedInt32Array()
		for dy in range(-1, 2):
			for dx in range(-1, 2):
				var cv = world.chunks.get(center + Vector2i(dx, dy))
				if cv == null:
					continue
				for r in cv.entities.values():
					var other: ProtoDB.EntityProto = world.protos.entity(r.proto_id)
					if other != null and STOCK_RAILS.has(other.type):
						rpos.append(r.pos)
						rdir.append(r.dir)
		var spot: PackedFloat64Array = nat.call(&"rolling_stock_spot", rpos, rdir, at, dir, RAIL_SEARCH)
		if spot[0] > 0.5:
			return [Vector2(spot[1], spot[2]), int(spot[3])]
		return []
	var best: WorldMirror.Rec = null
	var best_d := RAIL_SEARCH
	for dy in range(-1, 2):
		for dx in range(-1, 2):
			var cv = world.chunks.get(center + Vector2i(dx, dy))
			if cv == null:
				continue
			for r in cv.entities.values():
				if absf(r.pos.x - at.x) > RAIL_SEARCH or absf(r.pos.y - at.y) > RAIL_SEARCH:
					continue
				var other: ProtoDB.EntityProto = world.protos.entity(r.proto_id)
				if other == null or not STOCK_RAILS.has(other.type):
					continue
				var d: float = r.pos.distance_to(at)
				if d <= best_d:
					best = r
					best_d = d
	if best == null:
		return []
	var axis := best.dir % 8
	return [best.pos, dir if axis == dir % 8 else axis]


## Whether a tile under the footprint is empty space (nothing to stand on, as round a platform).
func _on_void(pos: Vector2, size: Vector2i) -> bool:
	var x0 := floori(pos.x - size.x * 0.5 + 0.05)
	var y0 := floori(pos.y - size.y * 0.5 + 0.05)
	for dy in size.y:
		for dx in size.x:
			if world.protos.is_void(world.tile_at(x0 + dx, y0 + dy)):
				return true
	return false


## 2.1's offshore pump (data/base/prototypes/entity/entities.lua), for a bridge that sends no `tb`.
const OFFSHORE_TILE_RULES := [[-0.4, -0.4, 0.4, 0.4, "g", "w"], [-1.0, -2.0, 1.0, -1.0, "w", ""]]
const TILE_OK := Color(0.25, 0.9, 0.35)
const TILE_BAD := Color(1.0, 0.25, 0.2)


## The tile rules of a prototype (`eprops` x.tb, I10): [whether every rule holds at `pos` facing
## `dir`, the marks: each tile a rule covers, green where it holds and red where not]. Tiles not
## loaded yet count as holding. [true, []] without rules.
func tile_rule_check(proto: ProtoDB.EntityProto, pos: Vector2, dir: int) -> Array:
	var rules: Array = hud.ui.model.eprops.get(proto.id, {}).get("x", {}).get("tb", [])
	if rules.is_empty() and proto.type == "offshore-pump":
		rules = OFFSHORE_TILE_RULES
	var marks: Array = []
	var all_ok := true
	for r in rules:
		if not (r is Array and r.size() >= 6):
			continue
		var a := CursorOverlay.turn(Vector2(float(r[0]), float(r[1])), dir)
		var b := CursorOverlay.turn(Vector2(float(r[2]), float(r[3])), dir)
		var lo := pos + Vector2(minf(a.x, b.x), minf(a.y, b.y))
		var hi := pos + Vector2(maxf(a.x, b.x), maxf(a.y, b.y))
		# The tiles the area overlaps (an edge only touching a tile doesn't count).
		for ty in range(floori(lo.y + 0.01), floori(hi.y - 0.01) + 1):
			for tx in range(floori(lo.x + 0.01), floori(hi.x - 0.01) + 1):
				var id := world.tile_at(tx, ty)
				var good: bool = id < 0 or ((str(r[4]) == "" or _tile_is(id, str(r[4])))
					and (str(r[5]) == "" or not _tile_is(id, str(r[5]))))
				all_ok = all_ok and good
				var c := TILE_OK if good else TILE_BAD
				marks.append(CursorOverlay.area(Rect2(Vector2(tx, ty) + Vector2(0.08, 0.08), Vector2(0.84, 0.84)),
					Color(c, 0.28), Color(c, 0.9)))
	return [all_ok, marks]


## Whether tile `id` is of a kind a tile rule names: "w" water, "g" ground (neither water nor
## empty space).
func _tile_is(id: int, kind: String) -> bool:
	if kind == "w":
		return world.protos.is_water(id)
	return not world.protos.is_water(id) and not world.protos.is_void(id)


## Same grid snapping as the mod: odd sizes centre on a tile, even sizes on a tile corner (rails:
## a two-tile grid, see _update_highlights). Factorio's own rule (its prototype docs' tile_width: odd,
## the centre in the middle of a tile; even, on the tile transition; create_entity in real 2.1.24
## snaps a splitter the same in every direction, J9).
static func _snap(v: float, size: int) -> float:
	var nat := _static_nat()
	if nat != null:
		return float(nat.call(&"snap_coord", v, size))
	if size % 2 == 1:
		return floorf(v) + 0.5
	return floorf(v + 0.5)


## J9 (the owner: placing a splitter over a belt sometimes shifts it over one tile): a cursor point
## on the wire, in 1/256 tile, for what the mod snaps to the grid (`build`, `tile`, `tile_mine`).
## Rounded down, so the mod's snap of it is the preview's snap of the point itself for every point
## (floor(floor(256 v) / 256 + c) == floor(v + c) for c 0 or 0.5). int() cut towards zero, which at
## negative coordinates is up: a point less than 1/256 tile under a tile's edge (an odd size) or its
## middle (an even one, a splitter aimed at a belt's middle) was sent as the edge itself, and the
## mod built one tile over from the preview. `--build-wire=truncate`: as before.
static var wire_floor := not (Switches.has("--build-wire=truncate"))


static func wire(v: float) -> int:
	var nat := _static_nat()
	if nat != null:
		return int(nat.call(&"wire_coord", v, wire_floor))
	return floori(v * 256.0) if wire_floor else int(v * 256.0)


## Puts an item in the cursor (the quickbar, a picked-up stack), or empties it with "". Anything
## can be held, as in Factorio; only what places an entity (or a planner) builds.
func hold(item: String, slot := 0) -> void:
	reselect_slot = 0
	reselect_no = 0
	if item != cursor_item:
		cursor_quality = "normal"
		rail_planner.clear()
		tile_brush.alt = false
	cursor_item = item
	cursor_tool = ""
	cursor_slot = slot if item != "" else 0
	wire_tool.cancel()
	if item == "":
		build_mirror = false
	if PLANNERS.has(item):
		hud.ui.planners.held_changed(item, planner_slot())


## Puts one of the shortcut tools (TOOLS) in the cursor. A paste starts unflipped, whatever was held.
func hold_tool(tool: String) -> void:
	hold(str(TOOLS.get(tool, "")))
	build_mirror = false
	_bp_last = Vector2.INF
	cursor_tool = tool


## Another window has the focus: a button let go of there is never heard here, so every one held counts as let go
## (Godot does the same with the keys, not with the mouse). A drag's box is dropped, not used; what a building drag
## already went over is built.
func _let_go() -> void:
	drag.end()
	capsule_aim.release()
	_lmb_down = false
	_rmb_down = false
	_reverse_from = Vector2.INF
	_rail_click = false
	_bp_last = Vector2.INF
	_fast_button = MOUSE_BUTTON_NONE
	_paste_dragging = false
	_paste_target_key = null


func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT:
		_let_go()
	elif what == NOTIFICATION_PREDELETE:
		for n in [pole_cover, turret_ranges, pipeline_vis, wire_tool, spider_remote, rail_blocks, train_vis, _ghost_model, _overlay, bp_preview, tile_brush, rail_planner, capsule_aim, drag]:
			if is_instance_valid(n) and n is Node and (n as Node).get_parent() == null:
				(n as Node).free()
		for piece in _ghost_pieces:
			if is_instance_valid(piece) and piece is Node and (piece as Node).get_parent() == null:
				(piece as Node).free()
