extends Control
## The Factorio-style UI: the character window (inventory with crafting or a machine screen), the
## technology screen, the quickbar with the weapon slots beside it, the crafting queue, the stack
## in the cursor, all drawn with kit.gd from the player's Factorio install, and the data they show
## (ui_model.gd). hud.gd creates it; player_input.gd sets `player` so the UI can read and set the
## held item.
##
## The cursor works like Factorio 2.1's (the rules recorded from the game by
## tools/ui_reference/f3d-ui-capture/rules.lua): click a stack to pick it up (right click: the
## bigger half), click another slot to put it there (onto the same item what fits, the rest stays
## held; onto another item that one is picked up instead; right click puts one), click its own slot
## or press Q to put it back; drag the held stack across slots to spread it (right button: one in
## each); Shift+click moves a stack to the other inventory (Ctrl+click: every stack of the item),
## through the mod's `xfer`. The bridge's character has no cursor of its own, so the
## picked-up stack stays in its slot (shown with Factorio's hand) and a click sends `move`; one
## picked up from a machine's window goes into a free inventory slot at once, so it stays in the
## cursor when the window closes, as Factorio's (I7). Held items build like the quickbar's.
## Ctrl+clicks on entities play the item's sound and fly its icon when the mod answers (I3, I4).
##
## Keys handled here (InputMap actions, controls.gd, rebindable): 1-0 quickbar (again: put the hand
## back; an empty slot with the window open pins the hovered item), Shift+1-0 quickbar pages, X swap quickbars, T the technology
## screen, M the map (minimap.gd in the corner, map_view.gd), P and K production and kill statistics
## (stats_window.gd), ` and / the chat and console (chat_window.gd), Ctrl+F crafting search, F4 the
## debug overlay (the HUD's status line), and Esc (fixed), which closes the item chooser, the chat,
## the map's tag dialog, the map, then the windows. E stays in player_input.gd, which knows what is
## hovered.
##
## Also here: Alt-mode's icons (alt_overlay.gd), Factorio's top-right side menu (side_menu.gd:
## the research in progress, research_progress.gd, the 6+4 buttons and the minimap's place), the
## entity info panel under it (entity_info.gd), the shortcut bar right of the quickbar
## (shortcut_bar.gd, with its chooser) and Factorio's item chooser (item_picker.gd) that machine
## screens use for filters, requests and signals.
##
## Debug options (after `--`): --ui=inventory, --ui=character (its Character tab), --ui=players,
## --ui=research or --ui=map opens that window at start; --ui=shortcut-chooser and --ui=page-chooser
## open the shortcut bar's and the quickbar's choosers after 3 s;
## --ui-sample feeds sample recipe details (groups, ingredients) through the model's hooks and
## pins a few items, to see the full layout against the mock; --ui-hover=<x>,<y> moves the mouse
## there after 5 s (to screenshot a tooltip or the cursor), --ui-hover-unit=<unit> over that entity
## wherever it is drawn (its entity info); --ui-hold=<item> picks up the first
## stack of that item after 4 s; --ui-craft=<recipe>:<n> hand-crafts after 3 s (the queue);
## --ui-scale=<factor> overrides the UI scale; --map opens the map view at start, --map-zoom=<gui
## pixels per tile> sets its zoom, --map-tag=<x>,<y>,<icon>,<text> adds a tag after 3 s (icon may be
## empty), --map-edit=<x>,<y> opens the tag dialog at that screen point after 5 s; --alt-mode turns
## Alt-mode on after 3 s, --stats=<item|fluid|kill> opens that statistics window after 3 s,
## --chat=<text> says it after 3 s and opens the console line, --remote=<x>,<y> looks there in
## remote view after 3 s, --map-surface=<surface index> switches the map to that surface after 6 s
## (--remote-surface=<surface index> looks at its world in the remote view then);
## --ui=space the space map (--ui=space-platform with a platform selected), --ui=networks opens the logistic networks window, --pedia=<kind>:<name> Factoriopedia on that page
## after 4 s, --research=<technology> selects it in the technology screen after 4 s; --ui=bonuses,
## --ui=alerts, --ui=achievements and --ui=permissions open that game-wide window after 2 s.
## --ui-circuit opens the open entity's circuit connection window after 8 s (with --open=...).

const Kit := preload("res://scripts/ui/factorio/kit.gd")
const Probing := preload("res://scripts/debug/probing.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

static var _nat_inst: RefCounted = null


static func _nat() -> RefCounted:
	if _nat_inst == null:
		NativeLibrary.ensure()
		if ClassDB.class_exists(&"FactorioUiNative"):
			_nat_inst = ClassDB.instantiate(&"FactorioUiNative")
	return _nat_inst
const ActionSounds := preload("res://scripts/player/action_sounds.gd")
const Avatar := preload("res://scripts/player/avatar.gd")
const ModGraphics := preload("res://scripts/world/mod_graphics.gd")
const UiModel := preload("res://scripts/ui/factorio/ui_model.gd")
const UiSounds := preload("res://scripts/ui/factorio/ui_sounds.gd")
const CharacterWindow := preload("res://scripts/ui/factorio/character_window.gd")
const MachineScreen := preload("res://scripts/ui/factorio/machine_screen.gd")
const Quickbar := preload("res://scripts/ui/factorio/quickbar.gd")
const ResearchWindow := preload("res://scripts/ui/factorio/research_window.gd")
const CraftQueue := preload("res://scripts/ui/factorio/craft_queue.gd")
const WeaponHud := preload("res://scripts/ui/factorio/weapon_hud.gd")
const CursorStack := preload("res://scripts/ui/factorio/cursor_stack.gd")
const MapCache := preload("res://scripts/ui/factorio/map_cache.gd")
const Minimap := preload("res://scripts/ui/factorio/minimap.gd")
const MapView := preload("res://scripts/ui/factorio/map_view.gd")
const ZoomChargeBar := preload("res://scripts/ui/factorio/zoom_charge_bar.gd")
const MapSearch := preload("res://scripts/ui/factorio/map_search.gd")
const Controls := preload("res://scripts/player/controls.gd")
const RichText := preload("res://scripts/ui/factorio/rich_text.gd")
const ItemPicker := preload("res://scripts/ui/factorio/item_picker.gd")
const AltOverlay := preload("res://scripts/ui/factorio/alt_overlay.gd")
const EntityInfo := preload("res://scripts/ui/factorio/entity_info.gd")
const ResearchProgress := preload("res://scripts/ui/factorio/research_progress.gd")
const SideMenu := preload("res://scripts/ui/factorio/side_menu.gd")
const FxSettings := preload("res://scripts/fx/fx_settings.gd")
const ChatWindow := preload("res://scripts/ui/factorio/chat_window.gd")
const PlayerGps := preload("res://scripts/ui/factorio/player_gps.gd")
const ScheduleDialogs := preload("res://scripts/ui/factorio/schedule_dialogs.gd")
const StatsWindow := preload("res://scripts/ui/factorio/stats_window.gd")
const ShortcutBar := preload("res://scripts/ui/factorio/shortcut_bar.gd")
const Alerts := preload("res://scripts/ui/factorio/alerts.gd")
const AlertArrows := preload("res://scripts/ui/factorio/alert_arrows.gd")
const NightVisionIcon := preload("res://scripts/ui/factorio/night_vision_icon.gd")
const PerfWarning := preload("res://scripts/ui/factorio/perf_warning.gd")
const FpsUps := preload("res://scripts/ui/factorio/fps_ups.gd")
const TrainsWindow := preload("res://scripts/ui/factorio/trains_window.gd")
const TrainWindow := preload("res://scripts/ui/factorio/train_window.gd")
const DeathScreen := preload("res://scripts/ui/factorio/death_screen.gd")
const WinScreen := preload("res://scripts/ui/factorio/win_screen.gd")
const GoalFrame := preload("res://scripts/ui/factorio/goal_frame.gd")
const PlayersWindow := preload("res://scripts/ui/factorio/players_window.gd")
const ModelChooser := preload("res://scripts/ui/factorio/model_chooser.gd")
const ModGui := preload("res://scripts/ui/factorio/mod_gui.gd")
const ModShortcuts := preload("res://scripts/ui/factorio/mod_shortcuts.gd")
const GuiAssets := preload("res://scripts/ui/factorio/gui_assets.gd")
const Sfx := preload("res://scripts/fx/sfx.gd")
const ItemSounds := preload("res://scripts/fx/item_sounds.gd")
const SoundBank := preload("res://scripts/fx/sound_bank.gd")
## F's pick-up sound at most this often (F by a busy belt takes items every tick).
const PICK_SOUND_MSEC := 70
const FlyingItems := preload("res://scripts/ui/factorio/flying_items.gd")
const PinsHud := preload("res://scripts/ui/factorio/pins_hud.gd")
const EquipmentGrid := preload("res://scripts/ui/factorio/equipment_grid.gd")
const PlannerUi := preload("res://scripts/ui/factorio/planner_ui.gd")
const PlatformWindows := preload("res://scripts/ui/factorio/platform_windows.gd")
const SpaceMap := preload("res://scripts/ui/factorio/space_map.gd")
const Factoriopedia := preload("res://scripts/ui/factorio/factoriopedia.gd")
const PinnedPage := preload("res://scripts/ui/factorio/pinned_page.gd")
const NetworksWindow := preload("res://scripts/ui/factorio/networks_window.gd")
const TechSlot := preload("res://scripts/ui/factorio/tech_slot.gd")
const Slot := preload("res://scripts/ui/factorio/slot.gd")
const SignalKit := preload("res://scripts/ui/factorio/signal_kit.gd")
const SurfaceCover := preload("res://scripts/ui/factorio/surface_cover.gd")
const Info := preload("res://scripts/ui/factorio/info_text.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const RemoteFrame := preload("res://scripts/ui/factorio/remote_frame.gd")
const BonusesWindow := preload("res://scripts/ui/factorio/bonuses_window.gd")
const AlertsConfig := preload("res://scripts/ui/factorio/alerts_config.gd")
const AlertOverview := preload("res://scripts/ui/factorio/alert_overview.gd")
const AchievementsWindow := preload("res://scripts/ui/factorio/achievements_window.gd")
const PermissionsWindow := preload("res://scripts/ui/factorio/permissions_window.gd")
const DebugMenu := preload("res://scripts/ui/factorio/debug_menu.gd")
const TipsWindow := preload("res://scripts/ui/factorio/tips_window.gd")
const Switches := preload("res://scripts/switches.gd")
const Wire := preload("res://scripts/util/wire.gd")

## Gap between the HUD's pieces and from the window's edges (GUI pixels).
const MARGIN := 8
## Entity types the item chooser offers as a turret's priority targets.
const TARGET_TYPES := ["unit", "unit-spawner", "turret", "spider-unit", "segmented-unit", "asteroid", "character"]
## The help panel's widest (GUI pixels).
const HELP_WIDTH := 340
## Measured on Factorio 2.1 at 1920x1080, 100%: the quickbar's frame starts 258 GUI pixels left of
## the screen's centre, and the shortcut bar's frame touches it.
const QUICKBAR_LEFT := 258
const BAR_GAP := 0
## Room the shortcut bar and alerts keep under the platform panel, else the panel goes beside the
## minimap (GUI pixels: two rows of shortcuts and a row of alerts).
const SHORTCUTS_MIN_HEIGHT := 2 * 40 + 44
## Below this many GUI pixels of height the quickbar shows one row.
const TWO_ROWS_HEIGHT := 600
## The open machine's inventories (the rest are the character's).
## The shortcut buttons _grey_undo greys every frame, with the player's stack each follows.
const UNDO_BUTTONS := [["undo", "_undo"], ["redo", "_redo"]]
const MACHINE_ROLES := ["chest", "input", "output", "fuel", "burnt", "modules", "cargo", "trunk", "turret_ammo", "car_ammo",
	"robots", "repair", "rocket", "hand", "belt_1", "belt_2"]
const WEAPON_ROLES := {"guns": true, "ammo": true, "armor": true}
## P5: `--weapon-slot-pick=old` keeps stacks picked up from `guns`/`ammo`/`armor` in their slot
## instead of staging them into a free `main` slot (returning on `Q`/cancel).
static var weapon_slot_pick := Switches.value("--weapon-slot-pick") != "old"

var model := UiModel.new()
## Set by hud.gd before this enters the tree.
var screen: MachineScreen
var window: CharacterWindow
var research: ResearchWindow
var quickbar: Quickbar
var craft_queue: CraftQueue
var weapons: WeaponHud
var cursor: CursorStack
var map_cache: MapCache
var minimap: Minimap
var map_view: MapView
var picker: ItemPicker
var alt_overlay: AltOverlay
var entity_info: EntityInfo
var research_hud: ResearchProgress
## Plays Factorio's research_completed sound (the UI test counts it instead).
var research_chime := func() -> void: Sfx.play_ui_async("research-completed")
var _chimed_tick := -1  # the tick of the research last chimed for: one chime a tick, as Factorio
## The top-right corner: research, the side menu's buttons and the minimap's frame.
var side_menu: SideMenu
var chat: ChatWindow
var stats: StatsWindow
var trains_window: TrainsWindow
## The blueprint library (B), blueprint and planner windows (planner_ui.gd).
var planners: PlannerUi
var platform_windows := PlatformWindows.new()
var space_map: SpaceMap
var shortcuts: ShortcutBar
var alerts: Alerts
var alert_arrows: AlertArrows
## Factorio's respawn screen while the character is dead, and the players list.
var death_screen: DeathScreen
var win_screen: WinScreen
## The scenario's goal, top left.
var goal_frame: GoalFrame
var players_window: PlayersWindow
var model_chooser: ModelChooser
var mod_gui: ModGui
## The top-left Factorio button (Ctrl+F9) and what it does (front_end.gd sets it in a game).
var factorio_button: Button
## The performance warning right of it (perf_warning.gd), in its place while it is hidden.
var perf_warning: PerfWarning
## Factorio's "FPS/UPS = 60.0/60.0" left of the top right corner (fps_ups.gd; Settings > Interface > Show FPS/UPS).
var fps_ups: FpsUps
## The night vision equipment's icon over the shortcut bar, while night vision is on (night_vision_icon.gd).
var night_icon: NightVisionIcon
var show_factorio := Callable()
## The Model packs window on a pack with a family shown (pack id, family): front_end.gd's
## open_model_packs, set once the game runs; the entity info's pack symbol asks it (N8).
var show_model_packs := Callable()
var pedia: Factoriopedia
var networks: NetworksWindow
## The remote view was started by the logistic networks window (it ends when that closes).
var _networks_remote := false
## The map view was opened by the logistic networks window, which closes it again (--networks-map).
var _networks_map := false
## Factorio's "Remote view" frame round the map and the world seen from afar (remote_frame.gd).
var remote_frame: RemoteFrame
## Factorio's game-wide windows opened from its tool bar (open_global): bonuses, alerts
## configuration, achievements, permissions, tips and tricks.
var bonuses: BonusesWindow
var alerts_config: AlertsConfig
## What a click on an alert opens (alert_overview.gd).
var alert_overview: AlertOverview
var achievements: AchievementsWindow
var permissions: PermissionsWindow
var tips: TipsWindow
## Zenith's debug menu (Settings > Controls > Debug menu): the game's time, benchmarks, tests.
var debug_menu: DebugMenu
## The debug menu's CanvasLayer: over the HUD (1) and add-ons' windows (15).
var debug_layer: CanvasLayer
const DEBUG_LAYER := 20
## addon_host.gd's group of CanvasLayers it doesn't hide with the interface.
const SHOWN_WITH_INTERFACE_HIDDEN := &"f3d_shown_with_interface_hidden"
## Alt-mode (Alt): icons over machines.
var alt_mode := false
## Alt-mode went on or off (quality marks follow it).
signal alt_mode_changed(on: bool)
## Remote view (zooming into the world from the map): the camera looks elsewhere, WASD moves it,
## Esc or M goes back to the character.
var remote := false
## The surface the remote view shows when it isn't the character's (0: the character's).
var viewing_si := 0
var _remote_anchor: Node3D = null
var _map_factorio_view := false  # the remote view switched to Factorio's angle when the map zoomed in
## The 3D view's bar to the map (--zoom-out-map): the map's bar into 3D, mirrored (zoom_charge_bar.gd).
var to_map_bar: ZoomChargeBar = null
## The same bar for wheeling in at the closest zoom into first person, and out of it (--zoom-in-first-person).
var to_fp_bar: ZoomChargeBar = null
var _far_zoom_rig: Object = null
## --loco-remote=off: a locomotive's window opens over the world where the player stands, as before.
var loco_remote_on := Switches.on("--loco-remote")
## The locomotive whose window started the remote view, 0 none.
var _loco_remote := 0
## The mover remote view follows (remote_follow), 0 none.
var _remote_follow := 0
## R4: locomotive unit currently being driven remotely (0 none) and its surface (0 character's).
var remote_drive_unit := 0
var remote_drive_si := 0
## Inside a space platform's hub (#17): the character sits in it and the platform is seen and
## worked from the remote view round it, as Factorio does; leaving the remote view comes back to
## the hub, not the character. INF when not in a hub.
var hub_at := Vector2.INF
var _remote_label: Label
var _surface_cover: SurfaceCover = null
## Runs a console command (main.gd: over RCON when the client started the server); see chat_window.gd.
var run_command := Callable()
## Callable() -> bool: whether run_command reaches the server's console now (main.gd).
var has_rcon := Callable()
var save_world := Callable()  # /server-save (console_commands.gd)
## player_input.gd: its `cursor_item` and `hold(item)`. Untyped to avoid a preload cycle.
var player: Node = null
## The HUD's status line: shown while not connected, otherwise only with F4.
var status_label: Label = null
var debug_overlay := false
## Placed by layout() with the rest: the help (hud.gd), the driving line, and main.gd's
## platform panel (Space Age).
var help_label: RichTextLabel = null
## The help's first line shown while it scrolls (the wheel over it, scroll_help).
var help_top := 0
var cursor_label: Label = null
var platform_panel: Control = null
## Where the stack in the cursor came from: {"role", "index" (1-based), "n" (0: all, else how
## many were picked up), "unit" (the machine's, for its roles)}; {} when the held item came from
## the quickbar or nowhere in particular. A stack picked up from a machine's window is moved into a
## free slot of the inventory at once and held from there (I7), as Factorio's cursor owns what it
## holds: until the inventory shows it there the hand has "await" (when) and "count".
var hand := {}

## L7's leftover: an item picked from the quickbar was held with no stack in particular, and the
## count at the cursor was all of it in the inventory. Factorio's cursor holds one stack, at most a
## stack size (its changelog: the hand icon on the slot it was taken from; "the cursor was
## auto-refilled when entity building"): the quickbar now takes a stack as the pipette does (the
## biggest, the first of those; Factorio's own choice of stack isn't written down anywhere), its
## slot marked with the hand; building, Z and Ctrl+click take from that stack (`hs`), the next stack
## comes into the hand when it runs out, Q puts it back, a click on a slot puts it down.
## `--hand-stack=all`: the quickbar's item with every one of it counted, as before.
static var stack_hand := not (Switches.has("--hand-stack=all"))
## B1: a quickbar key on an empty slot pipettes the world under the mouse too (_quickbar_key);
## `--quick-pipette=window`: only an item hovered in a window, as before.
static var quick_pipette_world := not Switches.has("--quick-pipette=window")
## The logistic networks window opens on the map view, as Factorio's (the logistic areas lit, a chosen network
## in the middle). --networks-map=off: over the remote view of the world, as before.
static var networks_map := Switches.on("--networks-map")
## GUI pixels per tile the map shows a network at: zoomed out, so its area is seen.
const NETWORKS_MAP_ZOOM := 1.0
## --ui-layout-dirty=on (the default) | off: layout() runs on a frame when what it reads (sizes, visibility, the window and
## panels' rects, the scale) differs from the last run's, and at least every UI_LAYOUT_EVERY frames. Off: every frame.
static var layout_dirty := not Switches.has("--ui-layout-dirty=off")
const UI_LAYOUT_EVERY := 30
var _layout_sig_arr := []
var _layout_age := 0
var layout_runs := 0  # (tests) how many times layout() ran
static var inv_move_sfx := not (Switches.has("--inv-move-sfx=off"))
## I1: Factorio's copy-inventory-filter / paste-inventory-filter, Shift+right / Shift+left click on an
## empty slot of the inventory or an open cargo wagon (_filter_clip); `--inv-filter-copy=off`: none, as before.
static var inv_filter_copy := Switches.on("--inv-filter-copy")
## lt-main-trim: layout() only when something it reads changed (the placed pieces' signals: visibility, least size,
## rect; and _layout_scalars: the window, the UI scale, the counts and sides it fits to), not every frame;
## `--hud-layout=always`: every frame, as before.
static var layout_on_change := Switches.value("--hud-layout") != "always"
var _layout_sig := PackedFloat32Array()
var _layout_dirty := true
## At least once in this many frames anyway: anything a watch misses is right again within a second.
const LAYOUT_EVERY := 60
var _layout_frame := 0
var _layout_help := ""  # the help text last laid out (_fit_help fits it; no signal says it changed)
var layouts_done := 0  # (tests)
var _in_layout := false
var _layout_watched: Array[Control] = []

## Ctrl+clicks on entities sent and not answered yet, oldest first (player_input.gd's
## _fast_transfer): {"item" (held, "": taking), "counts" (the inventory before), "at" (msec),
## "pos" (the entity, a world point)}. The answer is the inventory changing.
var _fast: Array = []
var _pick_sound_msec := -PICK_SOUND_MSEC  # (picked)
## Items flying between the world and the cursor or character after a Ctrl+click (I3, I4).
var flying: FlyingItems
## Factorio's pins (QOL M3): markers and edge arrows over the world and the map, the list under the minimap.
var pins_hud: PinsHud

## A held stack dragged across slots with a button down (Factorio's drag splitting): {"button",
## "item", "total" (left: what the cursor held at the first slot), "origin" ([role, index, unit]:
## where the rest goes back to), "slots" ([[role, index, unit], ...] visited), "added" (how many
## each got)}; {} when not dragging.
var _spread := {}
## Shift+LMB/RMB held while sweeping across inventory slots to transfer multiple stacks:
## {"side": "char"|"machine", "button": int, "visited": Dictionary}; {} when not dragging.
var _shift_drag := {}
## J12: Factorio sorts the character's main inventory by itself: whenever it changes while no
## window shows it, and when the window closes after changes made in it. The bridge's character has
## no player for the game to do it, so the client asks the bridge (`sort`) at those moments. Off in
## the UI test where it counts the commands sent.
var auto_sort := true
var auto_sort_containers := true
var _auto_sort_setting := true
var _auto_sort_containers_setting := true
## The main inventory changed since it was last sorted; a `sort` was sent and its answer (the next
## change) is awaited, since when (msec); the main slots' signature last seen.
var _sort_due := false
var _sort_pending := false
var _sort_sent_ms := -100000
## No sorting of the main inventory before this time (msec): a blueprint made with Alt+B is on its way into a slot.
const SORT_HOLD_MS := 3000
var _sort_hold_until := 0
var _sort_counts := {}
var _main_sig := 0
var _trash_due := false
var _trash_pending := false
var _trash_sent_ms := -100000
var _trash_counts := {}
var _trash_sig := 0
var _screen_sorts := {}
var _screen_sort_unit := 0
const SORTABLE_SCREEN_ROLES := ["chest", "cargo", "trunk", "trash"]
const SORT_GAP_MS := 50
const SORT_ANSWER_MS := 1000
var _hover_at := Vector2(-1, -1)
var _shortcuts_room := Rect2()
var _shortcuts_shown := -1
var _help_fit := []
var _hovering := false
## --ui-hover-unit: the entity whose middle the hover follows (0: none).
var _hover_unit := 0
var _last_icons_version := -1


func _init() -> void:
	Kit.configure(DisplayServer.window_get_size().y)
	Controls.define()  # main.gd defines them first; tests may not


func _ready() -> void:
	# A graphics list (mod_graphics.gd) brings icons for what was drawn as squares: draw it all again.
	ModGraphics.listeners.append(_on_graphics_list)
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	theme = Kit.theme()
	texture_filter = Kit.FILTER
	get_tree().root.theme = theme  # for tooltips, which are windows of their own
	UiSounds.install(self)  # Factorio's GUI clicks (--ui-clicks)
	UiSounds.watch(model)  # chat and players' console sounds
	model.entity_name = func(id: int) -> String:
		var protos = _protos()
		var proto = protos.entity(id) if protos != null else null
		return str(proto.name) if proto != null else ""

	# Alt-mode's icons lie over the world, under everything else.
	alt_overlay = AltOverlay.new()
	alt_overlay.model = model
	add_child(alt_overlay)
	# The map view first, so the quickbar and windows stay on top of it as in Factorio.
	map_cache = MapCache.new(model)
	map_view = MapView.new()
	map_view.cache = map_cache
	map_view.model = model
	map_view.character = character_on_map
	add_child(map_view)
	to_map_bar = ZoomChargeBar.new()
	to_map_bar.build("Scroll to open the map", "ToMapBarPanel", "ToMapBar")
	to_map_bar.scrolls = zoom_out_map_scrolls()
	add_child(to_map_bar)
	to_fp_bar = ZoomChargeBar.new()
	to_fp_bar.build("Scroll to enter first person", "ToFirstPersonBarPanel", "ToFirstPersonBar")
	to_fp_bar.scrolls = zoom_out_map_scrolls()
	add_child(to_fp_bar)
	# Over the world and the map view, under the minimap and the windows.
	pins_hud = PinsHud.new()
	pins_hud.ui = self
	add_child(pins_hud)
	map_view.pin_click = pins_hud.map_pin
	alert_arrows = AlertArrows.new()
	alert_arrows.ui = self
	add_child(alert_arrows)
	minimap = Minimap.new()
	minimap.cache = map_cache
	minimap.model = model
	minimap.character = character_on_map
	minimap.open_map.connect(func() -> void: open_map(true))
	add_child(minimap)
	# O3: the map and the minimap draw the path of the train whose locomotive window is open.
	map_view.open_train = open_locomotive_train
	minimap.open_train = open_locomotive_train
	map_view.zoom_to_world.connect(_zoom_into_world)
	map_view.chat_open = func() -> bool: return chat != null and chat.is_open()
	# Shift / Ctrl+click on the map with a locomotive's window open: add the stop, or a temporary one (S4).
	map_view.schedule_click = func(mb: InputEventMouseButton, at: Vector2, radius: float) -> bool:
		return ScheduleDialogs.schedule_click(screen, mb, at, radius, model.map_si)
	map_view.gps_placed.connect(func(at: Vector2, in_chat: bool) -> void:
		if in_chat:
			place_in_chat(at)
		else:
			if player != null and player.has_method("alt_clicked"):
				player.alt_clicked()  # letting go of Alt then doesn't toggle Alt-mode
			place_ping(at))
	# A click on a building or train on the map opens its window (the mod checks radar and roboport coverage).
	map_view.entity_picked.connect(_open_from_map)
	var on_empty_click := func() -> void:
		if screen.is_open() and screen.proto_type() == "locomotive":
			screen.close()
	map_view.empty_clicked.connect(on_empty_click)
	map_view.proto_name = func(id: int) -> String:
		var world = player.get("world") if player != null else null
		var proto = world.protos.entity(id) if world != null else null
		return proto.name if proto != null else ""
	# A map tag's icon is any signal, as Factorio's: the tag dialog's last slot asks the chooser.
	map_view.dialog.choose_icon = func(chosen: Callable) -> void: picker.choose(SignalKit.kinds("map_tag"), chosen)
	remote_frame = RemoteFrame.new()
	remote_frame.map_view = map_view
	add_child(remote_frame)
	var leave_remote := func() -> void:
		if map_view.is_open():
			open_map(false)
		elif remote:
			end_remote_view()
	remote_frame.close_requested.connect(leave_remote)
	remote_frame.close_requested.connect(func() -> void: networks.open(false))
	remote_frame.close_requested.connect(func() -> void: open_space_map(false))
	var back_home := func() -> void:
		if space_map.is_open():
			open_space_map(false)
		if remote:
			end_remote_view()
		elif map_view.is_open():
			map_view.show_surface(0)
	remote_frame.reset_requested.connect(back_home)
	remote_frame.search_requested.connect(map_view.toggle_search)
	remote_frame.view_mode_toggled.connect(_toggle_map_view_mode)
	remote_frame.info_panel.drop_requested.connect(func() -> void: _frame_drop("?"))
	remote_frame.info_panel.drop_chosen.connect(_frame_drop)
	remote_frame.info_panel.drop_cancelled.connect(func() -> void: _frame_drop(""))
	var other_surface := func(si: int) -> void:
		if _is_space_platform(si):
			_enter_platform_3d(si)
			return
		if remote and si != viewing_si:
			end_remote_view(true)
			map_view.open(true)
			map_view.show_surface(si)
	map_view.surface_chosen.connect(other_surface)
	# A surface chosen in the Surfaces panel while the space map shows: its map (or 3D for a platform) instead.
	var from_space := func(si: int) -> void:
		if space_map.is_open():
			if _is_space_platform(si):
				_enter_platform_3d(si)
				return
			open_space_map(false)
			open_map(true)
			map_view.show_surface(si)
	map_view.surface_chosen.connect(from_space)
	_remote_label = Kit.label("Remote view · WASD: move · Esc or M: back to the character", "FGameLabel")
	_remote_label.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP)
	_remote_label.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_remote_label.offset_top = Kit.px(12)
	_remote_label.visible = false
	add_child(_remote_label)

	craft_queue = CraftQueue.new()
	craft_queue.model = model
	add_child(craft_queue)

	quickbar = Quickbar.new()
	quickbar.model = model
	quickbar.slot_clicked.connect(_on_quickbar_clicked)
	add_child(quickbar)

	weapons = WeaponHud.new()
	weapons.model = model
	weapons.holding = func() -> bool: return held_item() != "" or not hand.is_empty()
	weapons.slot_clicked.connect(_on_character_slot)
	weapons.open_requested.connect(toggle_inventory)
	add_child(weapons)
	quickbar.second_clicked.connect(_on_second_quickbar_clicked)
	quickbar.page_slot_clicked.connect(_on_page_slot_clicked)

	shortcuts = ShortcutBar.new()
	shortcuts.pressed.connect(_on_shortcut)
	add_child(shortcuts)
	model.research_changed.connect(func() -> void: shortcuts.update_unlocks(model.techs))
	model.mod_shortcuts_changed.connect(shortcuts.update_mods)

	alerts = Alerts.new()
	alerts.model = model
	alerts.show_at.connect(remote_view)
	alerts.show_on_surface.connect(func(at: Vector2, si: int) -> void:
		if _is_space_platform(si):
			_enter_platform_3d(si, at)
			return
		if remote:
			end_remote_view(true)
		open_map(true)
		map_view.look_at_on(si, at))
	alerts.say.connect(hud_message)
	alerts.hover_changed.connect(alert_arrows.show_entries)
	minimap.alerts = alerts
	map_view.alerts = alerts
	add_child(alerts)
	night_icon = NightVisionIcon.new()
	add_child(night_icon)

	research_hud = ResearchProgress.new()
	research_hud.model = model
	research_hud.open_requested.connect(func() -> void: open_research(true))
	model.research_done.connect(_on_research_done)
	side_menu = SideMenu.new()
	side_menu.research = research_hud
	side_menu.pressed.connect(_on_side_button)
	add_child(side_menu)
	move_child(side_menu, minimap.get_index())  # the minimap draws over the menu's frame

	entity_info = EntityInfo.new()
	entity_info.model = model
	entity_info.open_pack = open_model_packs
	add_child(entity_info)

	chat = ChatWindow.new()
	chat.model = model
	add_child(chat)

	window = CharacterWindow.new()
	window.model = model
	window.screen = screen
	window.slot_clicked.connect(_on_character_slot)
	window.close_requested.connect(close_all)
	# The colour goes to the bridge from the window itself (ui_model.set_character_color).
	window.grid_clicked.connect(_on_grid_clicked)
	add_child(window)
	screen.slot_clicked.connect(_on_machine_slot)
	screen.items_panel_toggled.connect(func(on: bool) -> void:
		if window.remote_items_panel == null:
			return
		if on and screen.is_open() and screen.is_remote_view():
			var on_ghost_pick := func(item_name: String, quality: String) -> void:
				if player == null:
					return
				hand = {}
				player.hold(item_name)
				if player.get("cursor_quality") != null:
					player.cursor_quality = quality if quality != "" else "normal"
			window.remote_items_panel.open_for_ghost(on_ghost_pick, _unlocked_qualities)
		else:
			window.remote_items_panel.close())
	var on_screen_open := func(open: bool) -> void:
		if not open and str(_shift_drag.get("side", "")) == "machine":
			_end_shift_drag()
		if not open:
			_clear_screen_sorts()
		_loco_window_remote(open)
	screen.opened_changed.connect(on_screen_open)
	screen.slots_updated.connect(_note_screen_slots)
	var on_open_network := func(id: int) -> void:
		if networks == null:
			return
		close_all()
		if networks.has_method("open_network"):
			networks.call("open_network", id)
		else:
			if id > 0:
				networks.selected = id
				model.request_lnet(id)
			networks.open(true)
	screen.open_network_requested.connect(on_open_network)

	# Technology and inventory icons read on worker threads after join (--icons-ahead=off: when first drawn).
	add_child(preload("res://scripts/ui/factorio/icons_ahead.gd").new(model))
	# Recipe tooltips' item stats asked for in the background after join (--recipe-cache=off: on the first hover).
	add_child(preload("res://scripts/ui/factorio/recipe_ahead.gd").new(model))
	research = ResearchWindow.new()
	research.model = model
	research.close_requested.connect(close_all)
	research.refused.connect(hud_refuse)
	add_child(research)

	stats = StatsWindow.new()
	stats.model = model
	stats.close_requested.connect(func() -> void: stats.visible = false)
	add_child(stats)

	trains_window = TrainsWindow.new()
	trains_window.model = model
	trains_window.close_requested.connect(func() -> void: trains_window.open(false))
	var look_at_train := func(unit: int, at: Vector2) -> void:
		trains_window.open(false)
		_open_train_on_map(unit, at)
	trains_window.open_train.connect(look_at_train)
	add_child(trains_window)

	players_window = PlayersWindow.new()
	players_window.model = model
	add_child(players_window)
	# M8: the open building's model from another pack (the Model button in its window's title bar).
	model_chooser = ModelChooser.new()
	add_child(model_chooser)
	screen.open_model = func(u: int, proto_name: String, proto_type: String) -> void:
		model_chooser.open(u, proto_name, proto_type, player.get("world") if player != null else null)
	screen.open_pedia = func(proto_name: String) -> void:
		if pedia != null and proto_name != "":
			pedia.open_page("entity", proto_name)
	# Mods' windows from the real player's GUI (mod_gui.lua), beside Zenith's own windows.
	mod_gui = ModGui.new()
	mod_gui.anchors = {"controller_gui": window, "entity": screen}
	mod_gui.message = func(text: String) -> void:
		var hud = get_parent()
		if hud != null and hud.has_method("show_message"):
			hud.show_message(text)
	# What its minimaps and cameras look at: the 3D world and the map as Zenith has them now.
	mod_gui.seen = func() -> Dictionary:
		return {"world": player.get("world") if player != null else null, "movers": player.get("movers") if player != null else null,
			"si": viewing_si if viewing_si != 0 else model.character_si, "cache": map_cache, "map_si": model.shown_surface(),
			"me": character_on_map() if model.map_si == 0 else []}
	add_child(mod_gui)
	model.mod_gui_received.connect(mod_gui.handle)
	# Factorio's own icon at the top left, where mods put their buttons in Factorio: the same as
	# Ctrl+F9, the game in Factorio's window (owner). Shown once the front end gives it something to do.
	factorio_button = Button.new()
	factorio_button.name = "ShowInFactorio"
	factorio_button.theme_type_variation = "FSlotButton"
	factorio_button.custom_minimum_size = Kit.pxv(40, 40)
	factorio_button.focus_mode = Control.FOCUS_NONE
	factorio_button.tooltip_text = "Show in Factorio (Ctrl+F9)"
	var factorio_icon := GuiAssets.core_sprite("factorio-icon.png")
	if factorio_icon != null:
		factorio_button.icon = factorio_icon
		factorio_button.expand_icon = true
		factorio_button.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
	else:
		factorio_button.text = "F"
	factorio_button.position = Kit.pxv(8, 8)
	factorio_button.visible = false
	var on_factorio := func() -> void:
		if show_factorio.is_valid():
			Sfx.play_ui("gui-click")
			show_factorio.call()
	factorio_button.pressed.connect(on_factorio)
	add_child(factorio_button)
	# M4: it is part of the HUD, as Factorio's mod button flow (gui.top) is, so Zenith's windows draw over it
	# and take the mouse there: the full-screen technology screen covers and blurs it with the rest of the
	# HUD instead of the gear sitting on "Research queue" ("earch queue"). Still over the map view and the
	# Remote view frame, which come before. --mod-button=over keeps it over every window, as before.
	if not Switches.has("--mod-button=over"):
		move_child(factorio_button, window.get_index())
	perf_warning = PerfWarning.new()
	add_child(perf_warning)
	fps_ups = FpsUps.new()
	add_child(fps_ups)
	move_child(perf_warning, factorio_button.get_index() + 1)
	goal_frame = GoalFrame.new()
	goal_frame.model = model
	add_child(goal_frame)
	move_child(goal_frame, mini(window.get_index(), factorio_button.get_index()))  # under every window
	death_screen = DeathScreen.new()
	death_screen.model = model
	death_screen.shown.connect(close_body_windows)
	add_child(death_screen)
	win_screen = WinScreen.new()
	win_screen.model = model
	add_child(win_screen)
	space_map = SpaceMap.new()
	space_map.model = model
	space_map.close_requested.connect(func() -> void: open_space_map(false))
	space_map.show_place.connect(show_place)
	add_child(space_map)
	# Full screen where the map view is, under the HUD and the Remote view frame, as Factorio's.
	move_child(space_map, map_view.get_index() + 1)
	_surface_cover = SurfaceCover.new()
	_surface_cover.world_of = func(): return player.get("world") if player != null else null
	_surface_cover.wanted = func() -> int: return viewing_si if viewing_si != 0 else model.character_si
	add_child(_surface_cover)
	move_child(_surface_cover, map_view.get_index())
	map_view.space_map_requested.connect(func() -> void: open_space_map(true))
	networks = NetworksWindow.new()
	networks.model = model
	networks.close_requested.connect(func() -> void: networks.open(false))
	networks.show_at.connect(_look_on_surface)
	add_child(networks)

	bonuses = BonusesWindow.new()
	alerts_config = AlertsConfig.new()
	alert_overview = AlertOverview.new()
	alert_overview.alerts = alerts
	alert_overview.pins = pins_hud.pins
	alerts.overview_requested.connect(open_global.bind("alert_overview"))
	achievements = AchievementsWindow.new()
	permissions = PermissionsWindow.new()
	tips = TipsWindow.new()
	for w in [bonuses, alerts_config, alert_overview, achievements, permissions, tips]:
		w.model = model
		add_child(w)
	alerts_config.alerts = alerts
	alerts_config.apply()

	pedia = Factoriopedia.new()
	pedia.model = model
	pedia.close_requested.connect(func() -> void: pedia.open(false))
	var to_tech := func(tech: String) -> void:
		pedia.open(false)
		open_research(true)
		research.select(tech)
	pedia.open_technology.connect(to_tech)
	pedia.pin_requested.connect(pin_pedia)
	add_child(pedia)
	chat.gps.connect(_on_gps)
	Slot.info = item_info
	model.inventory_changed.connect(_prefetch_items)
	model.inventory_changed.connect(_note_inventory_change)

	picker = ItemPicker.new()
	mod_gui.picker = picker
	picker.items = func() -> Array: return _protos().item_names.values() if _protos() != null else []
	picker.fluids = func() -> Array: return _protos().fluid_names.values() if _protos() != null else []
	picker.entities = func() -> Array:
		var out: Array = []
		if _protos() != null:
			for e in _protos().entities.values():
				if e.type in TARGET_TYPES:
					out.append(e.name)
		return out
	picker.tiles = func() -> Array: return Array(_protos().tile_names).filter(func(n: String) -> bool: return n != "") if _protos() != null else []
	picker.map_entities = func() -> Array:
		# Factorio's deconstruction filters are entity prototypes, not items: what an item builds (a rail
		# item: the straight rail), and trees, rocks and cliffs, which have no item to pick.
		var out: Array = []
		var protos = _protos()
		if protos != null:
			for item in protos.item_names.values():
				var built = protos.placed_entity(str(item))
				if built != null and not out.has(built.name):
					out.append(built.name)
			for e in protos.entities.values():
				if e.type in ["tree", "simple-entity", "cliff", "fish"] and not out.has(e.name):
					out.append(e.name)
		return out
	picker.pedia_groups = func() -> Array: return model.pedia_groups
	picker.pedia_index = func() -> Array: return model.pedia_index
	var on_picker_open := func() -> void:
		if model.pedia_index.is_empty():
			model.request_pedia_index()
	picker.on_open = on_picker_open
	var on_pedia_index := func() -> void:
		if picker != null and picker.is_open():
			picker.refresh()
		if window != null and window.remote_items_panel != null and window.remote_items_panel.is_open():
			window.remote_items_panel.refresh()
	model.pedia_index_changed.connect(on_pedia_index)
	picker.signal_index = func() -> Array: return model.signal_index
	picker.signal_groups = func() -> Array: return model.signal_groups
	picker.ask_signals = model.request_signal_index
	picker.qualities = func() -> Array: return model.planners.unlocked_qualities()
	model.signal_index_changed.connect(picker.refresh)
	if window.remote_items_panel != null:
		window.remote_items_panel.items = picker.items
		window.remote_items_panel.fluids = picker.fluids
		window.remote_items_panel.entities = picker.entities
		window.remote_items_panel.tiles = picker.tiles
		window.remote_items_panel.map_entities = picker.map_entities
		window.remote_items_panel.pedia_groups = picker.pedia_groups
		window.remote_items_panel.pedia_index = picker.pedia_index
		window.remote_items_panel.on_open = on_picker_open
	add_child(picker)
	planners = PlannerUi.new()
	planners.ui = self
	add_child(planners)
	Slot.picture_for = planners.tip_picture  # a blueprint's tooltip draws its picture (K11)
	Slot.picture_protos = _protos
	RichText.armor_of = _armor_of
	quickbar.record_view = planners.pin_view  # I3: a record slot shows its record as it is now
	planners.library.changed.connect(quickbar.refresh)
	model.planners.library_listed.connect(func(_src: String) -> void: quickbar.refresh())
	move_child(picker, -1)  # the item chooser over the planner windows
	platform_windows.name = "PlatformWindows"
	platform_windows.plain = func(n: String) -> String: return str(MapView._plain_name(n)[0])
	add_child(platform_windows)
	map_view.platform_windows = platform_windows
	screen.platform_windows = platform_windows
	screen.model = model
	model.planet_changed.connect(screen.refresh_chooser)
	screen.picker = picker
	chat.picker = picker
	map_view.dialog.picker = picker
	screen.held_item = held_item
	screen.held_quality = held_quality
	screen.stop_names = stop_names
	screen.open_stats = func(kind: String, target: Dictionary) -> void: stats.toggle(kind, target)
	screen.remote_follow = remote_follow
	screen.remote_drive = start_remote_drive
	screen.stop_remote_drive = stop_remote_drive
	screen.train_card_picked = _open_train_on_map
	model.remote_drive_changed.connect(_on_remote_drive_changed)
	Bridge.connection_lost.connect(_on_connection_lost)
	chat.console.open_window = open_global
	chat.console.alert_command = alerts_config.command
	chat.console.rcon = func(command: String) -> String:
		if not run_command.is_valid():
			return ""
		return await run_command.call(command)
	chat.console.has_rcon = func() -> bool: return has_rcon.is_valid() and bool(has_rcon.call())
	chat.console.save_world = func() -> bool: return save_world.is_valid() and bool(save_world.call())

	# Its own layer, over the HUD and add-ons' windows, which the add-on host leaves shown when the
	# interface is hidden (F11): the menu opens over a clean shot too, and is gone again when closed.
	debug_layer = CanvasLayer.new()
	debug_layer.name = "DebugLayer"
	debug_layer.layer = DEBUG_LAYER
	debug_layer.add_to_group(SHOWN_WITH_INTERFACE_HIDDEN)
	add_child(debug_layer)
	debug_menu = DebugMenu.new()
	debug_menu.model = model
	debug_menu.chat = chat
	debug_layer.add_child(debug_menu)

	cursor = CursorStack.new()
	add_child(cursor)
	flying = FlyingItems.new()
	add_child(flying)
	ItemSounds.prepare()

	Settings.listen(_on_setting)
	Kit.listen_skin(_on_skin_changed)
	_last_icons_version = Kit.ItemIcons.ModelPacks.icons_version
	_apply_settings()
	if bool(Settings.get_value("interface", "alt_mode")):
		set_alt_mode.call_deferred(true)

	for arg in Switches.args():
		if arg == "--ui=inventory":
			window.open_crafting(true)
		elif arg == "--ui=armor":  # the armour's grid open beside the inventory
			window.open_crafting(true)
			window.open_armor(true)
		elif arg == "--ui=character":  # the character window's Character tab
			window.open_crafting(true)
			window.show_tab.call_deferred("Character")
		elif arg == "--ui=shortcut-chooser":  # the shortcut bar's ⋮ chooser
			get_tree().create_timer(3.0).timeout.connect(func() -> void: shortcuts.open_chooser(true))
		elif arg == "--ui=page-chooser":  # the quickbar's page chooser (the top row's: the page in use)
			get_tree().create_timer(3.0).timeout.connect(func() -> void: quickbar.open_chooser(1, true))
		elif arg == "--ui=players":
			players_window.toggle.call_deferred()
		elif arg == "--ui=map":
			open_map.call_deferred(true)
		elif arg == "--ui=research":
			open_research.call_deferred(true)
		elif arg == "--ui=space":
			get_tree().create_timer(3.0).timeout.connect(func() -> void: open_space_map(true))
		elif arg == "--ui=space-platform":  # the space map with the first platform selected
			var pick := func() -> void:
				open_space_map(true)
				if space_map.platforms != null and not space_map.platforms.platforms.is_empty():
					space_map.select(int(space_map.platforms.platforms.keys()[0]))
			get_tree().create_timer(3.0).timeout.connect(pick)
		elif arg == "--ui=networks":
			get_tree().create_timer(2.0).timeout.connect(func() -> void: networks.open(true))
		elif arg.begins_with("--pedia="):
			var spec := arg.get_slice("=", 1)
			get_tree().create_timer(4.0).timeout.connect(func() -> void: open_pedia(spec.get_slice(":", 0), spec.get_slice(":", 1)))
		elif arg.begins_with("--research="):
			var tech := arg.get_slice("=", 1)
			get_tree().create_timer(4.0).timeout.connect(func() -> void: research.select(tech))
		elif arg in ["--ui=bonuses", "--ui=alerts", "--ui=achievements", "--ui=permissions", "--ui=tips"]:
			var which := arg.get_slice("=", 1)
			get_tree().create_timer(2.0).timeout.connect(func() -> void: open_global(which))
		elif arg == "--ui=trains":
			trains_window.open.call_deferred(true)
		elif arg == "--ui-sample":
			_load_sample()
		elif arg.begins_with("--ui-hover="):
			var xy := arg.get_slice("=", 1)
			_hover_at = Vector2(float(xy.get_slice(",", 0)), float(xy.get_slice(",", 1)))
			get_tree().create_timer(5.0).timeout.connect(_hover)
		elif arg.begins_with("--ui-hover-unit="):
			# Screenshots of the entity info: the mouse is taken to be over that entity wherever it is drawn.
			_hover_unit = int(arg.get_slice("=", 1))
			get_tree().create_timer(5.0).timeout.connect(_hover)
		elif arg.begins_with("--ui-press="):
			# Screenshots of popups (tools/ui_reference/ours.py): presses the named control after 7 s.
			var target := arg.get_slice("=", 1)
			get_tree().create_timer(7.0).timeout.connect(func() -> void: _debug_press(target))
		elif arg.begins_with("--ui-hold="):
			var item := arg.get_slice("=", 1)
			get_tree().create_timer(4.0).timeout.connect(func() -> void: _debug_hold(item))
		elif arg == "--map":
			open_map.call_deferred(true)
		elif arg.begins_with("--map-surface="):  # the map's surface switcher, after 6 s (screenshots)
			var si := int(arg.get_slice("=", 1))
			get_tree().create_timer(6.0).timeout.connect(func() -> void: map_view.show_surface(si))
		elif arg.begins_with("--remote-surface="):  # that surface's world in the remote view, after 6 s (screenshots)
			var rsi := int(arg.get_slice("=", 1))
			var look := func() -> void:
				open_map(true)
				map_view.show_surface(rsi)
				_zoom_into_world(Vector2.ZERO)
			get_tree().create_timer(6.0).timeout.connect(look)
		elif arg.begins_with("--map-zoom="):
			map_view.zoom = clampf(float(arg.get_slice("=", 1)), MapView.MIN_ZOOM, MapView.MAX_ZOOM)
		elif arg.begins_with("--map-tag="):
			var parts := arg.get_slice("=", 1).split(",", true, 3)
			if parts.size() == 4:
				var add := func() -> void: model.add_map_tag(Vector2(float(parts[0]), float(parts[1])), parts[3], "item", parts[2])
				get_tree().create_timer(3.0).timeout.connect(add)
		elif arg.begins_with("--map-edit="):
			var xy := arg.get_slice("=", 1)
			var edit := func() -> void: map_view.edit_tag_at(Vector2(float(xy.get_slice(",", 0)), float(xy.get_slice(",", 1))))
			get_tree().create_timer(5.0).timeout.connect(edit)
		elif arg.begins_with("--remote="):
			var at := Vector2(float(arg.get_slice("=", 1).get_slice(",", 0)), float(arg.get_slice("=", 1).get_slice(",", 1)))
			get_tree().create_timer(3.0).timeout.connect(func() -> void: remote_view(at))
		elif arg == "--ui-circuit":  # the open entity's circuit connection window, after 8 s (screenshots)
			var circuit := func() -> void:
				var b: Button = screen.circuit_dock.circuit_button
				if b != null and b.visible:
					b.button_pressed = true
			get_tree().create_timer(8.0).timeout.connect(circuit)
		elif arg == "--alt-mode":
			get_tree().create_timer(3.0).timeout.connect(func() -> void: set_alt_mode(true))
		elif arg.begins_with("--stats="):
			var kind := arg.get_slice("=", 1)
			get_tree().create_timer(3.0).timeout.connect(func() -> void: stats.toggle(kind))
		elif arg.begins_with("--chat="):
			var text := arg.get_slice("=", 1)
			var say := func() -> void:
				model.say(text)
				chat.open()
			get_tree().create_timer(3.0).timeout.connect(say)
		elif arg.begins_with("--ui-craft="):
			var spec := arg.get_slice("=", 1)
			var craft := func() -> void: model.craft(spec.get_slice(":", 0), maxi(1, int(spec.get_slice(":", 1))))
			get_tree().create_timer(3.0).timeout.connect(craft)


func _process(delta: float) -> void:
	var t0_ui := Time.get_ticks_usec()
	if _surface_cover != null:
		_surface_cover.step(delta)
	var iv: int = Kit.ItemIcons.ModelPacks.icons_version
	if iv != _last_icons_version:
		_last_icons_version = iv
		_refresh_icons(self)
	if factorio_button != null:
		factorio_button.visible = show_factorio.is_valid()
	_follow_remote()
	_hook_far_zoom()
	# Before the minimap's own _process (children run after their parent).
	minimap.look_at = minimap_look()
	minimap.map_asks = map_view.is_open()
	if _hovering:
		if _hover_unit > 0:
			_follow_hover_unit()
		_push_hover()
	var held := held_item()
	flying.player = player
	_check_fast(held)
	held = held_item()
	_check_hand(held)
	held = held_item()
	_push_spent(held)
	_auto_sort()
	quickbar.set_held(held, _held_quality())
	quickbar.set_held_record(planners.held_pin() if planners != null and UiModel.quickbar_records else {})
	# Factorio marks only a stack picked up whole (not a split, nor a one-item stack's right click).
	var hand_slot := [hand["role"], hand["index"], int(hand["n"])] if not hand.is_empty() and hand["role"] != "grid" and not hand.get("nohand", false) else []
	if not hand_slot.is_empty() and _whole_stack_hand() and UiModel.shown_fix:
		# The builds sent used the hand's stack up: its mark is on the stack the cursor refills from.
		var at: int = model.shown_hand()
		hand_slot = ["main", at, 0] if at > 0 else []
	var hand_is_machine := not hand_slot.is_empty() and _is_machine_slot(str(hand["role"]), int(hand.get("unit", 0)))
	window.set_hand_slot(hand_slot if not hand_slot.is_empty() and not hand_is_machine else [])
	screen.set_hand_slot(hand_slot if hand_is_machine else [])
	weapons.set_hand_slot(hand_slot if not hand_slot.is_empty() and WEAPON_ROLES.has(hand["role"]) else [])
	Slot.spreading = not _spread.is_empty() or not _shift_drag.is_empty()
	cursor.item = held
	cursor.icons = [] if UiModel.upgrade_icons_old else _held_icons(held)
	_grey_undo()
	var tool = player.get("cursor_tool") if player != null else null
	cursor.count = cursor_count() if tool == null or str(tool) == "" else -1
	cursor.over_gui = mouse_over_gui()
	alt_overlay.player = player
	entity_info.player = player
	alerts.player = player
	research_hud.visible = research_hud.get_meta("enabled", true)
	side_menu.set_muted(not bool(FxSettings.enabled.get("master", true)))
	shortcuts.set_on("alt", alt_mode)
	_update_equipment_shortcuts()
	_show_held_equipment(held)
	if status_label != null:
		status_label.visible = debug_overlay or not Bridge.world_ready
	_networks_in_remote()
	var dock_train := map_view.is_open() and screen.is_open() and screen.proto_type() == "locomotive"
	remote_frame.networks_open = networks.is_open() or dock_train
	_update_space_frame()
	# From a hub the platform is just there, with its panel: no "Remote view" frame over it.
	remote_frame.show_for("map" if map_view.is_open() else ("space" if space_map.is_open() else ("world" if remote and not _at_hub() else "")))
	window.set_docked_left(dock_train, remote_frame.title_bottom() if remote_frame != null else 0.0)
	Probing.add("fu_pre", t0_ui)
	var t1_ui := Time.get_ticks_usec()
	var on_change := layout_on_change and layout_dirty
	var scalars := _layout_scalars() if on_change else PackedFloat32Array()
	var help_now := str(help_label.get_meta("full_bbcode", help_label.text)) if on_change and help_label != null else ""
	var stale := Engine.get_process_frames() - _layout_frame >= LAYOUT_EVERY
	if not on_change or _layout_dirty or stale or scalars != _layout_sig or help_now != _layout_help:
		layouts_done += 1
		_in_layout = true
		layout()
		_in_layout = false
		_layout_dirty = false
		_layout_sig = scalars
		_layout_help = help_now
		_layout_frame = Engine.get_process_frames()
	elif help_label != null:  # (layout()'s last line: is_open() is not watched)
		help_label.visible = bool(Settings.get_value("interface", "show_help")) and not is_open()
	Probing.add("fu_layout", t1_ui)
	# After layout(): the minimap has been put in its place for this frame.
	# Without the minimap, a rect of no height where its place begins: the column starts there.
	var slot := side_menu.minimap_slot.get_global_rect()
	remote_frame.right_column = minimap.get_global_rect() if minimap.visible else Rect2(slot.position, Vector2(slot.size.x, 0.0))
	var side_grid := side_menu.button("blueprint_library").get_parent() as Control if side_menu.button("blueprint_library") != null else null
	remote_frame.buttons_rect = side_grid.get_global_rect() if side_grid != null else Rect2()
	Probing.add("fu_all", t0_ui)


## What layout() reads, in one array: the window's size and the UI scale, each placed piece's visibility, least size
## and global rect (after a layout, so a piece still taking its size a frame late shows as a change and lays out
## again), and the counts and sides it fits to. Equal to the one taken after the last layout: nothing to place.
## What layout() reads that no signal says changed: the window's size, the UI scale, the minimap's sides, the counts
## it fits to, the map view, the remote view's title; and the platform panel, watched when it is a new one. The
## placed pieces themselves are watched (_watch_layout): any change to their visibility, least size or rect lays
## out again on the next frame, also one layout() made itself (a piece taking its size a frame late), until all
## stand still.
func _layout_scalars() -> PackedFloat32Array:
	if _layout_watched.is_empty():
		_watch_layout()
	var pp := platform_panel if platform_panel != null and is_instance_valid(platform_panel) else null
	if pp != null and not _layout_watched.has(pp):
		_watch_control(pp)
	return PackedFloat32Array([size.x, size.y, float(Kit.px(100)), minimap.side_px(), minimap.max_side,
		minimap.offset_left, minimap.offset_top,
		float(shortcuts.shown_count()), float(craft_queue.entry_count()), 1.0 if map_open() else 0.0,
		mod_gui.top_end(), remote_frame.title_bottom() if remote_frame != null else -1.0, float(pp.get_instance_id()) if pp != null else 0.0])


func _watch_layout() -> void:
	for c: Control in [weapons, quickbar, side_menu, minimap, remote_frame, factorio_button, perf_warning, goal_frame, shortcuts,
			alerts, night_icon, entity_info, craft_queue, cursor_label, status_label, help_label, pins_hud.list,
			pins_hud.dialog, map_view.panel, remote_frame.info_panel if remote_frame != null else null]:
		if c != null:
			_watch_control(c)


func _watch_control(c: Control) -> void:
	_layout_watched.append(c)
	for sig: StringName in [&"visibility_changed", &"minimum_size_changed", &"item_rect_changed"]:
		c.connect(sig, _layout_changed)


func _layout_changed() -> void:
	if not _in_layout:
		_layout_dirty = true


## layout() when what it reads changed since its last run (--ui-layout-dirty), else the placed things stay.
func _layout_if_dirty() -> void:
	if not layout_dirty:
		layout()
		return
	_layout_age += 1
	var sig := _layout_signature()
	if _layout_age < UI_LAYOUT_EVERY and sig == _layout_sig_arr:
		return
	_layout_age = 0
	layout()
	_layout_sig_arr = sig


## What layout() reads, cheap ones: the view and scale, the sizes and visibility of the pieces it places, the rects of the
## panels it avoids.
func _layout_signature() -> Array:
	var pin_list: Control = pins_hud.list if pins_hud != null else null
	return [size, Kit.px(100), quickbar.get_combined_minimum_size(), weapons.get_combined_minimum_size(), side_menu.get_combined_minimum_size(), side_menu.minimap_slot.get_global_rect(),
		minimap.visible, minimap.side_px(), minimap.max_side, minimap.offset_left, minimap.offset_top,  # (where layout() put it: moved by anything else, it goes again)
		remote_frame != null and remote_frame.visible, remote_frame.title_bottom() if remote_frame != null else 0.0,
		remote_frame.info_panel.is_visible_in_tree() if remote_frame != null else false,
		remote_frame.info_panel.get_global_rect().end.y if remote_frame != null and remote_frame.info_panel.is_visible_in_tree() else 0.0,
		factorio_button != null and factorio_button.visible, perf_warning != null and perf_warning.visible,
		mod_gui.top_end() if mod_gui != null else 0.0, goal_frame.text if goal_frame != null else "", goal_frame.get_combined_minimum_size() if goal_frame != null else Vector2.ZERO,
		platform_panel != null and is_instance_valid(platform_panel) and platform_panel.visible,
		platform_panel.get_combined_minimum_size() if platform_panel != null and is_instance_valid(platform_panel) else Vector2.ZERO,
		shortcuts.shown_count(), shortcuts.get_combined_minimum_size(), alerts.get_combined_minimum_size(), alerts.visible, night_icon.get_combined_minimum_size(),
		night_icon.visible, map_open(), map_view.panel.is_visible_in_tree() and map_open(),
		map_view.panel.get_global_rect().end.y if map_open() else 0.0,
		pin_list != null and pin_list.visible, pin_list.size if pin_list != null else Vector2.ZERO,
		pins_hud.dialog.visible if pins_hud != null else false, entity_info.size,
		craft_queue.visible, craft_queue.entry_count(), craft_queue.get_combined_minimum_size(),
		cursor_label.get_combined_minimum_size() if cursor_label != null else Vector2.ZERO,
		status_label != null and status_label.visible, status_label.size if status_label != null else Vector2.ZERO,
		help_label != null and bool(Settings.get_value("interface", "show_help")), is_open(),
		str(help_label.get_meta("full_bbcode", help_label.text)) if help_label != null else ""]


## Places the HUD around the edges as Factorio does: the quickbar bottom centre with the weapon
## slots left of it and the shortcut bar right of it, the alerts over the shortcut bar, the side
## menu (research, buttons, minimap) flush in the top-right corner with the platform panel (on a
## platform) and the entity info under it, and top left the debug line. The weapon slots and the
## shortcut bar shrink (the shortcut bar first wraps) when the window is too small for them at the
## UI scale. The help goes in what is left on
## the left side. Runs every frame; the measuring is cached.
func layout() -> void:
	layout_runs += 1
	var m := float(Kit.px(MARGIN))
	var view := size
	# Factorio's bottom bar: the tool bar in the corner, the quickbar QUICKBAR_LEFT GUI pixels left of
	# the centre (where 2.1 puts it at 1920x1080), the shortcut bar right beside it. When the window
	# is too narrow the quickbar keeps clear of the tool bar, which shrinks.
	weapons.scale = Vector2.ONE
	weapons.reset_size()
	quickbar.set_two_rows(view.y >= Kit.px(TWO_ROWS_HEIGHT))
	quickbar.reset_size()
	var qw := quickbar.size.x
	var bot: Dictionary = _nat().ui_layout_bottom(view, weapons.size, quickbar.size, float(Kit.px(QUICKBAR_LEFT)), float(Kit.px(BAR_GAP)))
	quickbar.global_position = bot["quickbar_pos"] as Vector2
	var bar := quickbar.frame.get_global_rect()
	var bottom := quickbar.get_global_rect()
	if window != null:  # entity and character windows centre above the HUD, as Factorio does
		window.set_bottom_room(view.y - bar.position.y)
	var f := clampf((bar.position.x - Kit.px(BAR_GAP)) / maxf(1.0, weapons.size.x), 0.1, 1.0)
	weapons.scale = Vector2(f, f)
	weapons.global_position = Vector2(0.0, view.y - weapons.size.y * f)
	var arms := weapons.get_global_rect()
	if remote_frame != null:
		remote_frame.left_bottom = arms.position.y - Kit.px(4)
	chat.right_edge = bar.end.x  # Factorio's open console reaches the quickbar's right edge

	# Top right, flush with the corner: research, the side menu's buttons, the minimap.
	# The minimap's side from its setting, not its Control's size: that lags a frame behind the
	# offsets set below, which left the frame up and to the left of its place.
	var mm_side := minimap.side_px()
	side_menu.set_minimap_side(mm_side if minimap.visible else 0.0)
	side_menu.reset_size()
	# In the remote view Factorio moves the corner down under the frame's title bar.
	var corner_top := float(Kit.px(RemoteFrame.TITLE_HEIGHT + RemoteFrame.BORDER)) if remote_frame != null and remote_frame.visible else 0.0
	side_menu.global_position = Vector2(view.x - side_menu.size.x - (Kit.px(RemoteFrame.BORDER) if corner_top > 0.0 else 0), corner_top)
	if fps_ups != null:  # Factorio's show-fps text, just left of the corner
		fps_ups.place(side_menu.global_position.x if side_menu.visible else view.x, corner_top + Kit.px(4))
	# Top left, where Factorio's mods put their buttons, Zenith's Show in Factorio: in the remote view it
	# goes down under the frame's title bar as the top right corner does (at the top it covered the
	# title's first letters), and the frame's panels on that side (Surfaces, the logistic networks)
	# start under it.
	# The performance warning (perf_warning.gd) right of it, or in its place while it is hidden.
	if factorio_button != null:
		var in_frame := corner_top > 0.0
		factorio_button.position = Vector2(Kit.px(RemoteFrame.BORDER + 4), remote_frame.title_bottom() + Kit.px(4)) if in_frame else Kit.pxv(8, 8)
		var row_shown := factorio_button.visible
		if perf_warning != null:
			perf_warning.position = factorio_button.position + (Vector2(Kit.px(Kit.SLOT + 4), 0.0) if factorio_button.visible else Vector2.ZERO)
			row_shown = row_shown or perf_warning.visible
		if status_label != null:  # its first line starts beside the button, not under it
			status_label.position.x = Kit.px(8 + Kit.SLOT + 8) if factorio_button.visible and not in_frame else Kit.px(12)
		var under := factorio_button.position.y + factorio_button.get_combined_minimum_size().y + Kit.px(4) if in_frame and row_shown else 0.0
		remote_frame.left_top = under
		networks.set_top(under)
	# The scenario's goal under that row and mods' buttons, mods' own column under it. The remote view's Surfaces
	# panel has the corner while it is open.
	var goal_end := 0.0
	if goal_frame != null:
		goal_frame.visible = goal_frame.text != "" and corner_top == 0.0
		if goal_frame.visible:
			var goal_top := maxf(float(Kit.px(56)), mod_gui.top_end() + Kit.px(4))
			if status_label != null and status_label.visible:
				goal_top = maxf(goal_top, status_label.get_global_rect().end.y + Kit.px(4))
			goal_frame.reset_size()
			goal_frame.position = Vector2(Kit.px(8), goal_top)
			goal_end = goal_top + goal_frame.size.y + Kit.px(4)
		var row_end := maxf(float(Kit.px(56)), mod_gui.top_end() + Kit.px(4))
		var goal_height := goal_frame.get_combined_minimum_size().y + Kit.px(4) if goal_frame.text != "" else 0.0
		mod_gui.set_left_top(maxf(float(Kit.px(56)), goal_end), row_end + goal_height if goal_height > 0.0 else float(Kit.px(56)))
	if minimap.visible:  # a short window: the minimap shrinks to stay above the quickbar
		var room := floorf(bottom.position.y - m - side_menu.minimap_slot.get_global_rect().position.y)
		if room != minimap.max_side:
			minimap.set_max_side(room)
			mm_side = minimap.side_px()
			side_menu.set_minimap_side(mm_side)
			side_menu.reset_size()
	if minimap.visible:
		var place := side_menu.minimap_slot.get_global_rect()
		minimap.offset_left = place.position.x + floorf((place.size.x - mm_side) * 0.5) - view.x
		minimap.offset_right = minimap.offset_left + mm_side
		minimap.offset_top = place.position.y
		minimap.offset_bottom = place.position.y + mm_side
	var mini := side_menu.get_global_rect()
	# On a platform its speed and journey sit right under the minimap, as Factorio 2.x has them (F2);
	# when that leaves no room for the shortcut bar (a short window, a big UI scale), beside it.
	var under := mini.end.y
	var right_edge := mini.position.x  # where the top-right corner's pieces begin
	if platform_panel != null and is_instance_valid(platform_panel):
		platform_panel.custom_minimum_size.x = mini.size.x  # as wide as the column over it, as Factorio's
		platform_panel.reset_size()
		var ps := platform_panel.size
		if mini.end.y + ps.y + Kit.px(SHORTCUTS_MIN_HEIGHT) <= bar.position.y - m:
			platform_panel.global_position = Vector2(view.x - ps.x, mini.end.y)
			if platform_panel.visible:
				under = mini.end.y + ps.y
		else:
			platform_panel.global_position = Vector2(mini.position.x - ps.x - m, mini.position.y)
			if platform_panel.visible:
				right_edge = platform_panel.global_position.x
	var right := Rect2(bar.end.x + Kit.px(BAR_GAP), under + m, view.x - m - bar.end.x - Kit.px(BAR_GAP), bar.end.y - under - m)
	if right != _shortcuts_room or shortcuts.shown_count() != _shortcuts_shown:
		_shortcuts_room = right
		_shortcuts_shown = shortcuts.shown_count()
		_fit_shortcuts(right)
	shortcuts.reset_size()
	var sf := shortcuts.scale.x
	shortcuts.global_position = Vector2(right.position.x, bar.end.y - shortcuts.size.y * sf)
	var keys := shortcuts.get_global_rect()
	alerts.scale = shortcuts.scale
	alerts.reset_size()
	var alerts_w := alerts.size.x * sf
	alerts.global_position = Vector2(clampf(keys.end.x - alerts_w, m, view.x - m - alerts_w), keys.position.y - Kit.px(4) * sf - alerts.size.y * sf)
	# Night vision's icon on the same row as the alerts, left of them (or at the bar's left edge without any).
	night_icon.scale = shortcuts.scale
	var nw := night_icon.size.x * sf
	var nx := keys.position.x
	if alerts.visible and alerts.size.x > 0.0:
		nx = minf(nx, alerts.global_position.x - nw - Kit.px(4) * sf)
	night_icon.global_position = Vector2(clampf(nx, m, view.x - m - nw), keys.position.y - Kit.px(4) * sf - night_icon.size.y * sf)
	var info_top := under  # flush under the side menu (and the platform panel), as Factorio
	if map_open() and map_view.panel.is_visible_in_tree():
		info_top = map_view.panel.get_global_rect().end.y + m  # under the map view's settings, not over them
	if remote_frame != null and remote_frame.info_panel.is_visible_in_tree():
		info_top = maxf(info_top, remote_frame.info_panel.get_global_rect().end.y + m)  # and a platform's panel
	info_top = pins_hud.place_list(view.x, info_top, m)  # Factorio's list of pins under the minimap (QOL M3)
	entity_info.max_height = view.y - m - info_top  # QOL E3: longer, its lines scroll (Shift + wheel)
	entity_info.global_position = Vector2(view.x - entity_info.size.x, info_top)

	# The crafting queue right of the tool bar along the bottom, as Factorio has it, or over the tool
	# bar when it would run into the quickbar. Its row takes the room there, a longer queue ending in
	# "+N" (J13); over the tool bar when not even three slots (or its entries) fit beside it.
	var beside := bar.position.x - m - (arms.end.x + m)
	var least := float(Kit.px(Kit.SLOT)) * clampi(craft_queue.entry_count(), 1, 3)
	craft_queue.set_room(beside if beside >= least else bar.position.x - 2.0 * m)
	craft_queue.reset_size()
	if arms.end.x + m + craft_queue.size.x <= bar.position.x - m:
		craft_queue.global_position = Vector2(arms.end.x + m, view.y - Kit.px(4) - craft_queue.size.y)
	else:  # over the tool bar (and over the driving line on the quickbar when it reaches that far)
		var top := arms.position.y
		if m + craft_queue.size.x > bar.position.x:
			top = minf(top, bottom.position.y - maxf(Kit.px(18), cursor_label.size.y if cursor_label != null else 0.0) - Kit.px(2))
		craft_queue.global_position = Vector2(m, top - m - craft_queue.size.y)
	var queue := craft_queue.get_global_rect() if craft_queue.visible and craft_queue.size.y > 0.0 else Rect2()
	var low := minf(arms.position.y, queue.position.y) if queue.has_area() else arms.position.y
	# The driving line just over the quickbar; its line is kept free even while it is empty.
	var line := float(Kit.px(18))
	if cursor_label != null:
		cursor_label.reset_size()
		line = maxf(line, cursor_label.size.y)
		cursor_label.global_position = Vector2(bar.position.x, bottom.position.y - Kit.px(2) - line)
	var driving := Rect2(bar.position.x, bottom.position.y - Kit.px(2) - line, bar.size.x, line)

	# Top left, under the debug line when it shows.
	var y := m
	if status_label != null and status_label.visible:
		y = status_label.get_global_rect().end.y + Kit.px(4)
	y = maxf(y, goal_end)

	if help_label != null:
		var w := minf(Kit.px(HELP_WIDTH), right_edge - 2.0 * m)
		var room := Rect2(m, y, w, low - m - y)
		for r: Rect2 in [bottom, driving, keys, alerts.get_global_rect()]:
			if r.has_area() and r.position.x < room.end.x:
				room.size.y = minf(room.size.y, r.position.y - m - room.position.y)
		_fit_help(room)
		# Factorio has no such panel: it never sits under a window (the windows centre over its place).
		help_label.visible = bool(Settings.get_value("interface", "show_help")) and not is_open()


## The shortcut bar's columns and scale for the space right of the quickbar, keeping a row of
## alerts' height over it: as big as possible, then with as few rows as possible.
func _fit_shortcuts(room: Rect2) -> void:
	var alert_h := float(Kit.px(Kit.SLOT) + Kit.px(4))
	var needs := PackedVector2Array()
	for cols in range(2, shortcuts.count() + 1):
		shortcuts.set_columns(cols)
		needs.append(shortcuts.get_combined_minimum_size())
	var res: Dictionary = _nat().ui_fit_shortcuts(room, needs, shortcuts.shown_count(), alert_h)
	shortcuts.set_columns(int(res["cols"]))
	shortcuts.scale = Vector2.ONE * float(res["scale"])


## The help in `room`: its width, the font smaller when it doesn't fit, and when even the smallest
## doesn't, the room's height with a scroll bar, the mouse wheel over it scrolling it (scroll_help).
## Too little room hides it, leaving its setting alone.
func _fit_help(room: Rect2) -> void:
	var full := str(help_label.get_meta("full_bbcode", help_label.text))
	var key := [room, full]
	if key == _help_fit:
		help_label.global_position = room.position
		return
	_help_fit = key
	var w := floorf(room.size.x)
	var fits := false
	var height := 0.0
	if w >= Kit.px(120):
		for fs in [13, 12, 11]:
			height = _help_height(full, w, Kit.px(fs))
			if height <= room.size.y:
				fits = true
				break
	var scrolls := not fits and w >= Kit.px(120) and room.size.y >= Kit.px(80)
	if scrolls:
		_help_height(str(help_label.get_meta("scroll_bbcode", full)), w, Kit.px(12))
		height = room.size.y
	help_label.scroll_active = scrolls
	help_label.self_modulate.a = 1.0 if fits or scrolls else 0.0
	help_label.size = Vector2(w, maxf(height, 1.0))
	help_label.global_position = room.position
	help_top = clampi(help_top, 0, _help_last_top()) if scrolls else 0
	help_label.scroll_to_line(help_top)


## How tall the help is with this text, width and font size, all of it.
func _help_height(text: String, w: float, font: int) -> float:
	help_label.scroll_active = false
	help_label.text = text
	help_label.add_theme_font_size_override("normal_font_size", font)
	help_label.add_theme_font_size_override("bold_font_size", font)
	help_label.size = Vector2(w, help_label.size.y)
	return help_label.get_content_height() + help_label.get_theme_stylebox("normal").get_minimum_size().y


## The last line the help can scroll to: the rest then fills the panel.
func _help_last_top() -> int:
	var n := help_label.get_line_count()
	if n <= 0:
		return 0
	var line := float(help_label.get_content_height()) / n
	var room := help_label.size.y - help_label.get_theme_stylebox("normal").get_minimum_size().y
	return maxi(0, n - floori(room / maxf(line, 1.0)))


## The mouse wheel over the help while it scrolls (player_input.gd asks before zooming): three lines
## a step, `steps` up (negative) or down. False when the mouse isn't over a help that scrolls.
func scroll_help(steps: int) -> bool:
	if help_label == null or not help_label.is_visible_in_tree() or not help_label.scroll_active:
		return false
	if Input.mouse_mode == Input.MOUSE_MODE_CAPTURED or not help_label.get_global_rect().has_point(help_label.get_global_mouse_position()):
		return false
	scroll_help_lines(steps * 3)
	return true


func scroll_help_lines(lines: int) -> void:
	help_top = clampi(help_top + lines, 0, _help_last_top())
	help_label.scroll_to_line(help_top)


func held_item() -> String:
	return str(player.cursor_item) if player != null else ""


## The quality of the item the cursor holds.
func held_quality() -> String:
	var quality = player.get("cursor_quality") if player != null else null
	return str(quality) if quality != null and str(quality) != "" else "normal"


## How many the cursor holds: the picked-up stack (or the part of it), else all in the inventory.
func hand_count() -> int:
	var held := held_item()
	if held == "":
		return -1
	if player.get("cursor_slot") != null and int(player.cursor_slot) == -1:
		return 1  # taken from the library: the mod's cursor stack, not the inventory
	if not hand.is_empty():
		if hand["role"] == "grid":
			return 1
		if hand.has("await"):
			return int(hand["count"])
		var stack := _hand_stack()
		if stack.get("item", "") == held:
			var n := int(stack["count"])
			return mini(n, int(hand["n"])) if int(hand["n"]) > 0 else n
	return model.count_of(held)


## The count drawn at the cursor: the hand's, less what was just built from it and hasn't left the
## inventory shown yet (L2, predicted.gd: the bridge reports the inventory up to half a second after
## a build), so it counts down as a drag builds, as Factorio's does. A whole stack held from the
## inventory (L7) counts down to nothing and then shows the stack the cursor refills from.
## Q3x: the icons Factorio draws over a held blueprint, book or planner ([[type, name], ...]): its
## stack's in the main inventory (an upgrade planner's targets when it has none of its own), or the
## held library record's; [] for anything else.
func _held_icons(held: String) -> Array:
	if held == "" or not (held.contains("blueprint") or held.contains("planner")):
		return []
	if not hand.is_empty() and hand["role"] == "main":
		var st: Dictionary = model.stack_at("main", int(hand["index"]))
		if str(st.get("item", "")) == held:
			var own = st.get("icons", [])
			return own if own is Array else []
	if planners != null:
		var pin: Dictionary = planners.held_pin()
		if not pin.is_empty():
			var ic = pin.get("ic", [])
			return ic if ic is Array else []
	return model.icons_of(held)


func cursor_count() -> int:
	var n := hand_count()
	if n <= 0 or player == null or not can_build_from_hand():
		return n
	var pred = player.get("predicted")
	if pred == null:
		return n
	if UiModel.shown_fix and _whole_stack_hand():
		_push_spent(held_item())
		var at: int = model.shown_hand()
		return int(model.shown_stack_at(at).get("count", 0)) if at > 0 else 0
	return maxi(0, n - int(pred.unpaid(held_item())))


## The hand holds a whole stack of the main inventory (not a split-off part, not one still on its
## way in from a machine).
func _whole_stack_hand() -> bool:
	return not hand.is_empty() and hand["role"] == "main" and int(hand["n"]) == 0 and not hand.has("await")


## L2: tells the model what was built and isn't paid for yet, and which stack the hand builds from,
## so the slots and the quickbar count it out as the cursor does (ui_model.gd set_spent).
func _push_spent(held: String) -> void:
	var pred = player.get("predicted") if player != null else null
	var spent: Dictionary = pred.unpaid_all() if pred != null and pred.has_method("unpaid_all") else {}
	var quality = player.get("cursor_quality") if player != null else null
	model.set_spent(spent, int(hand["index"]) if _whole_stack_hand() else 0, held,
		str(quality) if quality is String and quality != "" else "normal")


## The main inventory slot (1-based) a build, a drop or a Ctrl+click of the held item takes from
## (`hs`): the hand's stack, or once the builds sent have used it up the stack the cursor refills
## from (L7), so the bridge empties the stacks in the order the hand shows; 0 for none in particular.
func build_slot() -> int:
	if not _whole_stack_hand():
		return held_slot()
	if not UiModel.shown_fix:
		return int(hand["index"])
	_push_spent(held_item())
	return model.shown_hand()


## Alt+wheel changed the held item's quality (player_input.gd cycle_quality): a whole stack held
## gives way to the biggest stack of the item in that quality, as Factorio's cursor swaps stacks; with
## none of it the hand keeps its stack (the bridge builds what there is).
func hand_quality_changed(quality: String) -> void:
	if not _whole_stack_hand():
		return
	var held := held_item()
	var slot := 0
	var most := 0
	for i in model.main_slots.size():
		var st: Dictionary = model.main_slots[i]
		if st.get("item", "") == held and str(st.get("quality", "normal")) == quality and int(st.get("count", 0)) > most:
			slot = i + 1
			most = int(st["count"])
	if slot > 0:
		hand = {"role": "main", "index": slot, "n": 0, "unit": 0}


## Building from the cursor uses the character's main inventory, so a stack picked up from a
## machine is only moved, not built.
func can_build_from_hand() -> bool:
	return hand.is_empty() or hand["role"] == "main"


## Where the mouse is (or --ui-hover's point, for screenshots).
func mouse_position() -> Vector2:
	return _hover_at if _hovering else get_viewport().get_mouse_position()


## The mouse is over a window, slot or button rather than the world.
func mouse_over_gui() -> bool:
	if Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		return false
	return get_viewport().gui_get_hovered_control() != null


## Whether a Shift+wheel notch now is a leak off a sideways-scrolling pane under the mouse to swallow (QOL-GAPS H3).
func shift_wheel_leaks(up: bool) -> bool:
	if not Kit.shift_wheel_hscroll or Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		return false
	var vp := get_viewport()
	return vp != null and Kit.shift_wheel_leaks(vp.gui_get_hovered_control(), up)


## When the cursor's item changed elsewhere (quickbar, Q) the hand is forgotten; when its slot was
## used up, it moves to another stack of the item, as Factorio refills the cursor, and with none
## left the cursor is emptied (I5: it stayed holding the item with none, a ghost cursor that made
## the next click or drag place ghosts).
func _check_hand(held: String) -> void:
	if hand.is_empty():
		return
	if hand.has("took") and (not screen.is_open() or screen.unit != int(hand["took"])):
		hand.erase("took")  # its building's window is gone: opened again from afar, the stack asks like any other (_on_machine_slot)
	if hand.has("await"):
		# Taken from a machine and on its way into the inventory (_pick_up): held meanwhile.
		if held != "" and model.stack_at("main", int(hand["index"])).get("item", "") == held:
			hand.erase("await")
			hand.erase("count")
		elif held != "" and Time.get_ticks_msec() - int(hand["await"]) < 3000:
			return
		else:
			_drop_hand()  # the mod couldn't move it (the window closed first, out of reach)
			return
	if hand["role"] == "grid":
		# Equipment picked up from a grid stays in the cursor while it is still there.
		if held == "" or model.equipment_at(str(hand["kind"]), hand["cell"]).get("name", "") != held:
			hand = {}
		return
	if _is_machine_slot(str(hand["role"]), int(hand.get("unit", 0))) and not screen.is_open():
		_drop_hand()
		return
	if hand.has("merge"):
		# A click put the held stack onto a stack of the same item: what didn't fit stays in the
		# cursor, as in Factorio. The mod answers with the target's new count.
		var target: Array = hand["merge"]
		var now := int(_stack(target[0], int(target[1]), int(target[2])).get("count", 0))
		if now != int(hand["before"]):
			var fitted := now - int(hand["before"])
			hand.erase("merge")
			if int(hand["n"]) > 0:
				hand["n"] = int(hand["n"]) - fitted
				if int(hand["n"]) <= 0:
					_drop_hand()
					return
			elif _hand_stack().get("item", "") != held:
				_drop_hand()  # all of it fitted
				return
		elif Time.get_ticks_msec() - int(hand["at"]) > 3000:
			hand.erase("merge")  # nothing fitted (the target was full): the cursor keeps it all
	if player != null and str(player.get("cursor_tool")) != "":
		hand = {}
		return
	if held == "" or (hand["role"] != "main" and _hand_stack().get("item", "") != held):
		var was_weapon := WEAPON_ROLES.has(hand["role"])
		hand = {}
		if was_weapon and held != "" and player != null and str(player.get("cursor_tool")) == "":
			_refill_hand(held)
		return
	if hand["role"] == "main" and model.stack_at("main", int(hand["index"])).get("item", "") != held:
		hand = {}
		# The stack the cursor refills from: of the held quality first (J3, L7), as the shown slots
		# and the builds' `hs` counted on while this one emptied.
		var quality = player.get("cursor_quality") if player != null else null
		var next := UiModel.refill_slot(model.main_slots, held, str(quality) if quality is String and quality != "" else "normal")
		if next > 0:
			hand = {"role": "main", "index": next, "n": 0, "unit": 0}
		if hand.is_empty() and model.knows_slots("main") and player != null and str(player.get("cursor_tool")) == "":
			_drop_hand()


func _clear_screen_sorts() -> void:
	_screen_sorts.clear()
	_screen_sort_unit = 0


static func _slot_counts(slots: Array) -> Dictionary:
	return _nat().ui_slot_counts(slots)


## A `slots` change: the main inventory (and character trash) needs sorting again whenever its
## slots changed (unless it is the clean sorted answer to the last `sort` with unchanged item
## totals and no gaps).
func _note_inventory_change() -> void:
	if not model.has_slots:
		return
	var was_pending := _sort_pending
	_sort_pending = false
	var sig := str(model.main_slots).hash()
	if sig != _main_sig:
		_main_sig = sig
		if not (was_pending and model.counts == _sort_counts and not _has_gap(model.main_slots, "main")):
			_sort_due = true
	if not model.knows_slots("trash"):
		_trash_sig = 0
		_trash_due = false
		_trash_pending = false
		return
	var trash_was_pending := _trash_pending
	_trash_pending = false
	var trash_slots := model.slots_of("trash")
	var tsig := str(trash_slots).hash()
	if tsig != _trash_sig:
		_trash_sig = tsig
		var tcounts := _slot_counts(trash_slots)
		if tcounts.is_empty():
			_trash_due = false
		elif not (trash_was_pending and tcounts == _trash_counts and not _has_gap(trash_slots, "trash")):
			_trash_due = true


## The qualities the force has, for the quality row of the remote view's item window (planner_model.gd).
func _unlocked_qualities() -> Array:
	return model.planners.unlocked_qualities() if model != null else []


func _note_screen_slots() -> void:
	if not screen.is_open() or screen.unit == 0:
		_clear_screen_sorts()
		return
	if screen.unit != _screen_sort_unit:
		_clear_screen_sorts()
		_screen_sort_unit = screen.unit
	for role in SORTABLE_SCREEN_ROLES:
		if not screen.knows_slots(role):
			_screen_sorts.erase(role)
			continue
		var st: Dictionary = _screen_sorts.get(role, {})
		if st.is_empty():
			st = {"due": false, "pending": false, "sent_ms": -100000, "counts": {}, "sig": 0}
			_screen_sorts[role] = st
		var was_pending := bool(st["pending"])
		st["pending"] = false
		var slots := screen._slot_list(role)
		var sig := str(slots).hash()
		if sig == int(st["sig"]):
			continue
		st["sig"] = sig
		var counts := _slot_counts(slots)
		if counts.is_empty():
			st["due"] = false
			continue
		if was_pending and counts == st["counts"] and not _has_gap(slots, role):
			continue
		st["due"] = true


func _has_gap(slots: Array, role: String) -> bool:
	var cargo_filters: Array = []
	var filtered: bool = screen.FILTERED_ROLES.has(role)
	if filtered:
		cargo_filters.resize(slots.size())
		for i in slots.size():
			cargo_filters[i] = screen.slot_filter(i + 1)
	# (The library looks at the filters of "cargo" only; a trunk's are the same.)
	return bool(_nat().ui_has_gap(slots, "cargo" if filtered else role, model.main_filters, cargo_filters))


## Alt+B's selection was sent, or answered with the new blueprint's slot, whose window opens next.
func hold_sorting() -> void:
	_sort_hold_until = Time.get_ticks_msec() + SORT_HOLD_MS


## Sorting would move a stack that is known by its main slot: a new blueprint on its way, one having new contents
## selected, or one open in a window that writes it back to that slot.
func _main_slot_in_use() -> bool:
	if Time.get_ticks_msec() < _sort_hold_until or planners.editing():
		return true
	var reselecting: Variant = player.get("reselect_slot") if player != null else null
	return reselecting is int and int(reselecting) != 0


## J12: sends the bridge a `sort` of the main inventory, character trash, and open container/entity
## inventories when due, at most every SORT_GAP_MS. Not while the hand holds a stack or a drag is
## active: sorting would move slots mid-action. `--auto-sort-open=old` waits until the character
## window closes for character inventories.
func _auto_sort() -> void:
	var now := Time.get_ticks_msec()
	if _sort_pending and now - _sort_sent_ms > SORT_ANSWER_MS:
		_sort_pending = false  # nothing moved: the bridge sent no slots
	if _trash_pending and now - _trash_sent_ms > SORT_ANSWER_MS:
		_trash_pending = false
	for role in _screen_sorts:
		var st: Dictionary = _screen_sorts[role]
		if bool(st["pending"]) and now - int(st["sent_ms"]) > SORT_ANSWER_MS:
			st["pending"] = false
	var blocked_by_window := window.is_open() and Switches.has("--auto-sort-open=old")
	var busy := not hand.is_empty() or not _spread.is_empty() or not _shift_drag.is_empty() or planners.page_on_its_way()
	if auto_sort and _sort_due and not _sort_pending and not blocked_by_window and not busy and not _main_slot_in_use():
		if model.knows_slots("main") and now - _sort_sent_ms >= SORT_GAP_MS:
			_sort_due = false
			_sort_pending = true
			_sort_sent_ms = now
			_sort_counts = model.counts.duplicate()
			model.sort_inventory("main")
	if auto_sort_containers and _trash_due and not _trash_pending and not blocked_by_window and not busy:
		if model.knows_slots("trash") and now - _trash_sent_ms >= SORT_GAP_MS:
			_trash_due = false
			_trash_pending = true
			_trash_sent_ms = now
			_trash_counts = _slot_counts(model.slots_of("trash"))
			model.sort_inventory("trash")
	if auto_sort_containers and screen.is_open() and not screen.far() and not screen._setting_bar and not busy:
		for role in SORTABLE_SCREEN_ROLES:
			var st: Dictionary = _screen_sorts.get(role, {})
			if st.is_empty() or not bool(st["due"]) or bool(st["pending"]):
				continue
			if not screen.knows_slots(role) or now - int(st["sent_ms"]) < SORT_GAP_MS:
				continue
			st["due"] = false
			st["pending"] = true
			st["sent_ms"] = now
			st["counts"] = _slot_counts(screen._slot_list(role))
			model.sort_inventory(role, screen.unit)


## The character inventory slot (1-based) the held stack is in, or 0 (none in particular): a
## Ctrl+click's `hs`, so the mod empties that stack first.
func held_slot() -> int:
	if hand.is_empty() or hand.has("await"):
		return 0
	var role := str(hand.get("role", ""))
	if role != "main" and not WEAPON_ROLES.has(role):
		return 0
	return int(hand["index"])


## The character inventory role ("main", "guns", "ammo", "armor") of the held stack.
func held_role() -> String:
	if held_slot() <= 0:
		return "main"
	return str(hand.get("role", "main"))


func _role_count_of(role: String, item: String) -> int:
	if role == "main" or role == "":
		return model.count_of(item)
	var total := 0
	for st in model.slots_of(role):
		if st is Dictionary and str((st as Dictionary).get("item", "")) == item:
			total += int((st as Dictionary).get("count", 0))
	return total


## player_input.gd sent a Ctrl+click on an entity: `item` the held item put in, "" taking out;
## `pos` the entity's middle in the world.
func fast_transfer_sent(item: String, pos: Vector3) -> void:
	var role := str(hand.get("role", "main")) if not hand.is_empty() and item != "" else "main"
	_fast.append({"item": item, "role": role, "role_count": _role_count_of(role, item),
		"counts": model.counts.duplicate(), "at": Time.get_ticks_msec(), "pos": pos})
	while _fast.size() > 8:
		_fast.pop_front()


## A Ctrl+click's answer, the inventory changing (the mod sends it at once): its sound and the
## items flying (I3, I4), and a hand emptied into the entity drops the selection (I1). One that
## changed nothing (nothing fitted, nothing to take) is let go after a while.
func _check_fast(held: String) -> void:
	if _fast.is_empty():
		return
	var f: Dictionary = _fast[0]
	var before: Dictionary = f["counts"]
	var f_role := str(f.get("role", "main"))
	var item := str(f["item"])
	var role_same: bool = f_role == "main" or item == "" or _role_count_of(f_role, item) == int(f.get("role_count", 0))
	if model.counts == before and role_same:
		if Time.get_ticks_msec() - int(f["at"]) > 1500:
			_fast.pop_front()
		return
	_fast.pop_front()
	for later in _fast:
		later["counts"] = model.counts.duplicate()  # sent before this answer, answered after it
		if str(later.get("role", "main")) != "main" and str(later["item"]) != "":
			later["role_count"] = _role_count_of(str(later["role"]), str(later["item"]))
	if item != "":
		var put := int(before.get(item, 0)) - model.count_of(item)
		if f_role != "main":
			put = maxi(put, int(f.get("role_count", 0)) - _role_count_of(f_role, item))
		if put <= 0:
			return
		var sound := ItemSounds.move_sound(item)
		Sfx.play_ui(str(sound[0]), float(sound[1]))
		flying.fly(item, -put, "mouse", f["pos"])
		if held != item:
			return
		# Factorio: the held stack went in; what is left of it stays in the cursor, and an emptied
		# hand takes the next stack of the item from the inventory (J3), or with none left holds
		# nothing (no ghost cursor, I1).
		if hand.is_empty():
			if model.count_of(item) == 0:
				_drop_hand()
		elif hand["role"] == "main" or WEAPON_ROLES.has(hand["role"]):
			var r := str(hand["role"])
			if int(hand["n"]) > 0:
				hand["n"] = int(hand["n"]) - put
				if int(hand["n"]) <= 0:
					_refill_hand(item)
			elif model.stack_at(r, int(hand["index"])).get("item", "") != item:
				_refill_hand(item)
		return
	var got: Array = []
	for name in model.counts:
		var gained := model.count_of(str(name)) - int(before.get(name, 0))
		if gained > 0:
			got.append([str(name), gained])
	if got.is_empty():
		return
	var first := ItemSounds.pick_sound(str(got[0][0]))
	Sfx.play_ui(str(first[0]), float(first[1]))
	for i in mini(got.size(), 6):
		flying.fly(str(got[i][0]), int(got[i][1]), f["pos"], "character", i)


## J20 (issue #19): the bridge's `mnd`, the tick the character mined something: what it got flies from
## where the thing was to the character, as a Ctrl+click's take does (I4), the thing's own item first and
## then what it held (a belt's items, a chest's contents, a tree's wood, a unit of ore). Its sound is the
## mining's own (fx.gd), so none here.
func mined(msg: Dictionary) -> void:
	if flying == null:
		return
	var from := Vector3(int(msg.get("x", 0)) / 256.0, 0.6, int(msg.get("y", 0)) / 256.0)
	var l: Array = Wire.array(msg.get("l"))
	for i in mini(l.size(), 6):
		var r = l[i]
		if r is Array and r.size() >= 2 and int(r[1]) > 0:
			flying.fly(str(r[0]), int(r[1]), from, "character", i)


## Issue #18: what F took (`pku`: [item, count, x, y, ...] nearest first): each kind flies from where the
## nearest of it was (on the ground or a belt) to the character with the count got, as a Ctrl+click's take
## does (I4), and one pick sound plays, the item's own pick_sound (else Factorio's picked_up_item), at most
## every PICK_SOUND_MSEC while F keeps taking.
func picked(msg: Dictionary) -> void:
	var grouped: Array = _nat().ui_group_picked(Wire.array(msg.get("l")))
	if grouped.is_empty():
		return
	if flying != null:
		for i in mini(grouped.size(), 6):
			var kind: Array = grouped[i]
			flying.fly(str(kind[0]), int(kind[1]), kind[2] as Vector3, "character", i)
	var first_item := str((grouped[0] as Array)[0])
	var now := Time.get_ticks_msec()
	if now - _pick_sound_msec < PICK_SOUND_MSEC:
		return
	_pick_sound_msec = now
	var sound := ItemSounds.pick_sound(first_item)
	if inv_move_sfx:
		# W4: a game effect in Factorio (the Effects slider), not a GUI one: the item's pick sound, else
		# the utility table's picked_up_item. `--inv-move-sfx=off`: on the UI bus as before.
		if str(sound[0]) == ItemSounds.GENERIC and Sfx.play_utility("picked_up_item", null, "pickup/" + first_item):
			return
		Sfx.play_ui(str(sound[0]), float(sound[1]), "pickup/" + first_item, "Effects")
		return
	if str(sound[0]) == ItemSounds.GENERIC:
		var general := SoundBank.pick("core/sound/picked-up-item")
		if general != "":
			sound = [general, 1.0]
	Sfx.play_ui(str(sound[0]), float(sound[1]), "pickup/" + first_item)


func _is_machine_slot(role: String, unit: int) -> bool:
	return unit != 0 or MACHINE_ROLES.has(role)


func _stack(role: String, index: int, unit := 0) -> Dictionary:
	return screen.stack_at(role, index) if _is_machine_slot(role, unit) else model.stack_at(role, index)


## The slot the cursor's stack is held on. With its unit: a platform hub's `trash` is not the character's.
func _hand_stack() -> Dictionary:
	return _stack(hand["role"], int(hand["index"]), int(hand.get("unit", 0)))


## Whether the held stack lies in the character's own slots (not in a building's, nor equipment in a grid).
func _hand_is_carried() -> bool:
	return str(hand["role"]) != "grid" and not _is_machine_slot(str(hand["role"]), int(hand.get("unit", 0)))


func _knows_slots(role: String, unit := 0) -> bool:
	return screen.knows_slots(role) if _is_machine_slot(role, unit) else model.knows_slots(role)


## At a death the windows of the body close: a machine's and the character's own. The map and the game-wide
## windows stay (whether Factorio closes those isn't known).
func close_body_windows() -> void:
	if screen.unit != 0:
		screen.close()
	window.open_crafting(false)


## E with nothing hovered: Factorio's inventory, or closes whatever is open.
func toggle_inventory() -> void:
	if is_open():
		close_all()
	else:
		window.open_crafting(true)


## The character's window on a tab ("Logistics" once it is researched, "Character", "Crafting"), in place of
## whatever else is open.
func open_character_tab(tab: String) -> void:
	if not window.crafting_open or screen.unit != 0 or window.side != null:
		close_all()
		window.open_crafting(true)
	window.show_tab(tab)


func open_research(on: bool) -> void:
	if on:
		if screen.unit != 0:
			screen.close()
		window.open_crafting(false)
	research.open(on)


## Research finished (K23), as Factorio 2.1 says it: its research_completed sound once for a tick's
## research however many (its 2.0.34 fix), and for each one the console line core.cfg's
## technology-researched makes ("__1__ researched.", the technology with its icon; no chat sound,
## 1.1.95). The research panel shows the last as finished (research_progress.gd).
func _on_research_done(done: Array, more: int, tick: int) -> void:
	if done.is_empty():
		return
	if tick <= 0 or tick != _chimed_tick:
		_chimed_tick = tick
		research_chime.call()
	for d: Dictionary in done:
		var name := str(d["name"])
		model.console_line("[technology=%s] %s researched." % [name, Kit.tech_level_name(name, int(d["level"]))])
	if more > 0:
		model.console_line("%d more technologies researched." % more)


func is_open() -> bool:
	return window.is_open() or research.is_open() or stats.is_open() or trains_window.is_open() or players_window.visible or model_chooser.visible or planners.is_open() or space_map.is_open() or pedia.is_open() or networks.is_open() 		or platform_windows.is_open() or bonuses.is_open() or alerts_config.is_open() or alert_overview.is_open() or achievements.is_open() or permissions.is_open() or tips.is_open()


## Opens (or closes) one of Factorio's game-wide windows by name: "bonuses", "alerts" (the alerts
## configuration), "achievements", "permissions", "tips". Factorio opens them from its side menu
## (permissions from its /permissions command). One at a time, as in Factorio.
func open_global(which: String) -> void:
	var windows := {"bonuses": bonuses, "alerts": alerts_config, "alert_overview": alert_overview, "achievements": achievements, "permissions": permissions, "tips": tips}
	for other in windows:
		if other != which and windows[other].is_open():
			windows[other].open(false)
	var w = windows.get(which)
	if w != null:
		w.toggle()


## The armour item the player of that name wears ("" none), for rich text's [armor=name].
func _armor_of(player_name: String) -> String:
	for p: Dictionary in model.players:
		if str(p["name"]) == player_name:
			return str(p["armor"])
	return ""


## The game's keys on or off (main.gd set_game_input): off while one of Zenith's menus is over the game.
func set_game_keys(on: bool) -> void:
	set_process_unhandled_input(on)
	win_screen.set_process_shortcut_input(on)


## Typing in a text field (the chat, a search): the keys aren't controls.
func typing() -> bool:
	var focus := get_viewport().gui_get_focus_owner()
	return focus is LineEdit or focus is TextEdit or (picker != null and picker.writing())


## Settings → Interface → In the game: which HUD parts show and auto-sort preferences.
func _apply_settings() -> void:
	shortcuts.visible = bool(Settings.get_value("interface", "shortcut_bar"))
	research_hud.set_meta("enabled", bool(Settings.get_value("interface", "research_progress")))
	research_hud._refresh()
	if fps_ups != null:
		fps_ups.set_enabled(bool(Settings.get_value("interface", "show_fps_ups")))
	entity_info.set_meta("enabled", bool(Settings.get_value("interface", "entity_info")))
	alerts.visible = bool(Settings.get_value("interface", "alerts"))
	var inv_sort := bool(Settings.get_value("interface", "auto_sort_inventory"))
	if auto_sort == _auto_sort_setting:
		auto_sort = inv_sort
	_auto_sort_setting = inv_sort
	var cont_sort := bool(Settings.get_value("interface", "auto_sort_containers"))
	if auto_sort_containers == _auto_sort_containers_setting:
		auto_sort_containers = cont_sort
	_auto_sort_containers_setting = cont_sort


func _on_setting(section: String, key: String) -> void:
	if section == "interface" and is_inside_tree():
		_apply_settings()
		# Settings > Interface > Alt-mode switches it in the game too, as Alt does.
		if key == "alt_mode" and bool(Settings.get_value("interface", "alt_mode")) != alt_mode:
			set_alt_mode(not alt_mode)


func _on_connection_lost() -> void:
	stop_remote_drive(false)


func _exit_tree() -> void:
	Settings.unlisten(_on_setting)
	Kit.unlisten_skin(_on_skin_changed)
	if Bridge.connection_lost.is_connected(_on_connection_lost):
		Bridge.connection_lost.disconnect(_on_connection_lost)
	if pins_hud != null and pins_hud.pins != null:
		pins_hud.pins.close()
	if is_instance_valid(_remote_anchor):
		_remote_anchor.queue_free()
		_remote_anchor = null


func _on_skin_changed(_skin_id: String) -> void:
	if is_inside_tree():
		_redraw_all(self)


## Alt-mode on or off (Alt, or the shortcut); remembered in the settings, like Factorio's.
func set_alt_mode(on: bool) -> void:
	var changed := on != alt_mode
	alt_mode = on  # before saving it: the setting's listener (_on_setting) then sees it in step
	if changed:
		Settings.set_value("interface", "alt_mode", on)
	alt_overlay.on = on
	alt_overlay.queue_redraw()
	model.set_alt_mode(on)
	alt_mode_changed.emit(on)


## Alt+L: the character's logistic requests on or off (needs the logistics data from
## claude/cloud-logistics; ui_model.char_requests_on).
func toggle_personal_logistics() -> void:
	var on = model.get("char_requests_on")
	if on == null:
		Bridge.send({"t": "set_char_requests", "on": 0})
		return
	Bridge.send({"t": "set_char_requests", "on": 0 if on else 1})


## The hovered entity for the info panel (player_input.gd, every frame), or null. Where the mouse
## is goes with it, so the panel holds its entity while the mouse goes to its pack symbol (N8).
func set_selected(r, fast := false, running := false) -> void:
	var mouse := Vector2.INF if Input.mouse_mode == Input.MOUSE_MODE_CAPTURED else mouse_position()
	entity_info.show_entity(r if entity_info.get_meta("enabled", true) else null, mouse, fast, running)


## The Model packs window on `pack` with family `fam` shown (the entity info's pack symbol, N8): the
## menus' window (front_end.gd), over the game as from the Esc menu.
func open_model_packs(pack: String, fam: String) -> void:
	if not show_model_packs.is_valid():
		return
	Sfx.play_ui("gui-click")
	show_model_packs.call(pack, fam)


func entity_name(name: String) -> String:
	return Kit.entity_name(name)


## The world's prototypes (player_input.gd's world mirror), or null before the game is built.
func _protos():
	var world = player.get("world") if player != null else null
	return world.protos if world != null else null


## Names of the train stops in the loaded chunks, for adding schedule records.
func stop_names() -> Array:
	var world = player.get("world") if player != null else null
	var names: Array = []
	if world == null:
		return names
	for r in world.entities.values():
		if r.extra.has("n") and not names.has(str(r.extra["n"])):
			names.append(str(r.extra["n"]))
	names.sort()
	return names


## The side menu's buttons (top right) open what Factorio's open; windows the client doesn't have
## yet say so.
func _on_side_button(name: String) -> void:
	match name:
		"blueprint_library":
			planners.toggle_library()
		"production":
			stats.toggle("item")
		"factoriopedia":
			pedia.open(not pedia.is_open())
		"trains":
			trains_window.open(not trains_window.is_open())
		"logistic_networks":
			networks.toggle()
		"mute":
			FxSettings.set_enabled("master", not bool(FxSettings.enabled.get("master", true)))
		"bonuses", "achievements", "alerts", "tips":
			open_global(name)
		_:
			if has_method("open_" + name):  # windows added by other parts of the UI
				call("open_" + name)
			else:
				hud_message("%s isn't in the 3D client yet" % SideMenu.BUTTONS.filter(func(b: Array) -> bool: return b[0] == name)[0][2])


## Factorio greys undo and redo while there is nothing to undo or redo.
func _grey_undo() -> void:
	if player == null or shortcuts == null:
		return
	for pair: Array in UNDO_BUTTONS:
		var b := shortcuts.button(pair[0])
		var stack = player.get(pair[1])
		if b != null and stack is Array:
			b.disabled = (stack as Array).is_empty()


## The shortcut bar's buttons do what their keys do.
func _on_shortcut(name: String) -> void:
	if player == null:
		return
	if name.begins_with("mod:"):
		var does := ""
		for m: Dictionary in ModShortcuts.shortcuts:
			if m["name"] == name.trim_prefix("mod:"):
				does = m["does"]
		if does == "":
			hud_message(ModShortcuts.USE_IN_FACTORIO)
			return
		name = does
	match name:
		"undo":
			player.undo()
		"redo":
			player.redo()
		"copy", "cut", "blueprint", "decon", "copper-wire", "red-wire", "green-wire":
			player.hold_tool(name)
		"paste":
			if not model.can_paste():
				return
			player.hold_tool("paste")
		"upgrade":
			if model.count_of("upgrade-planner") > 0:
				player.hold("upgrade-planner")
			else:
				planners.give_new("upgrade_planner")
		"import":
			planners.show_string("import", "")
		"book":
			planners.give_new("blueprint_book")
		"alt":
			set_alt_mode(not alt_mode)
		"spidertron":
			player.hold_tool("spidertron")
		"artillery", "discharge":
			player.hold_tool(name)
		"roboport":
			toggle_personal_roboport()
		"exoskeleton":
			toggle_equipment_movement()


## Factorio's space map (the solar system, platforms and routes), full screen in the remote view.
## The platform panel and the Surfaces panel's "Space map" open it.
func open_space_map(on: bool) -> void:
	if platform_panel != null and is_instance_valid(platform_panel):
		space_map.platforms = platform_panel
	if on == space_map.is_open():
		return
	if on:
		if remote:
			end_remote_view()
		map_view.open(false)
	space_map.open(on)
	minimap.set_map_open(on)


## The remote view frame around the space map and the map: the Surfaces panel's "Space map" row,
## the platforms' planets, and the panel of the platform selected (or shown).
func _update_space_frame() -> void:
	var panel_ok := platform_panel != null and is_instance_valid(platform_panel) and platform_panel.get("platforms") is Dictionary
	if panel_ok and map_view.platforms != platform_panel:
		map_view.platforms = platform_panel
		space_map.platforms = platform_panel
		platform_windows.panel = platform_panel
		if platform_panel.has_signal("list_changed") and not platform_panel.list_changed.is_connected(map_view.refresh_surfaces):
			platform_panel.list_changed.connect(map_view.refresh_surfaces)
			platform_panel.deletion_ordered.connect(func(platform_name: String, by: String) -> void:
				model.console_line(PlatformWindows.deleted_line(platform_name, by)))
		map_view.refresh_surfaces()
	map_view.set_space_open(space_map.is_open())
	var info := {}
	if space_map.is_open() and space_map.selected != 0 and space_map.platforms != null:
		info = space_map.platforms.platforms.get(space_map.selected, {})
	elif map_view.is_open():
		info = map_view.shown_platform()
	remote_frame.platform_info = info
	var pp = platform_panel  # main.gd's platform_panel.gd (untyped: tests put stand-ins here)
	if panel_ok and pp.has_method("watch"):
		pp.watch(_watched_platform())
		# On board, the frame's panel drops to a planet through the HUD's (one planned drop).
		var pi = remote_frame.info_panel
		remote_frame.platform_board = int(pp.on) != 0 and int(info.get("i", 0)) == int(pp.on)
		pi.dropping_to = pp.dropping_to if remote_frame.platform_board else ""


## The frame's panel on board: "?" its "Drop to a planet" list, a planet picked, or "" the red cross,
## through the HUD's panel (one planned drop).
func _frame_drop(planet: String) -> void:
	var pp = platform_panel
	if pp == null or not pp.has_method("drop_to"):
		return
	var pi = remote_frame.info_panel
	if planet == "?":
		pi.choose_drop([] if pi.choosing_drop() else pp.planets())
	elif planet == "":
		pp.plan_drop("")
	else:
		pi.choose_drop([])
		pp.drop_to(planet)


## The platform whose panel goes under the minimap (H3): the one the remote view shows from elsewhere,
## else the character's (-1); none (0) while the map or the space map, with panels of their own, is open.
func _watched_platform() -> int:
	if map_view.is_open() or space_map.is_open():
		return 0
	if remote and viewing_si != 0:
		for entry in model.map_surfaces:
			if int(entry["si"]) == viewing_si:
				return int(entry.get("pf", 0))
		return 0
	return -1


func _is_space_platform(si: int) -> bool:
	var actual_si := si if si > 0 else model.character_si
	return actual_si > 0 and int(model.map_surface(actual_si).get("pf", 0)) != 0


func _enter_platform_3d(si: int, at := Vector2.ZERO) -> void:
	var target_si := si if si > 0 else model.character_si
	var has_rig := player != null and player.get("rig") != null
	# A train driven or followed from afar stays behind: the view would go on after it, and WASD to it.
	stop_remote_drive()
	_remote_follow = 0
	if space_map.is_open():
		open_space_map(false)
	model.set_map_surface(target_si)
	if target_si != model.character_si:
		var cmd := {"t": "view", "si": target_si, "x": roundi(at.x * 256), "y": roundi(at.y * 256)}
		viewing_si = target_si
		_surface_cover.ask(cmd)
		if has_rig:
			remote_view(at)
		else:
			open_map(true)
			map_view.show_surface(target_si)
	else:
		if viewing_si != 0:
			viewing_si = 0
			_surface_cover.ask({"t": "view", "si": 0})
		if map_view.is_open():
			map_view.open(false)
		if in_hub():
			if has_rig:
				remote_view(at)
			else:
				open_map(true)
				map_view.show_surface(target_si)
		elif remote:
			end_remote_view()
	var rig = player.get("rig") if player != null else null
	if remote and rig != null and rig.has_method("in_factorio_view") and not rig.in_factorio_view():
		rig.enter_map_view()
		_map_factorio_view = true


## A planet (by name) or platform (by index) from the space map: its surface in the map view
## (or directly in 3D remote view for a space platform), through the map's surface switcher.
func show_place(planet: String, platform: int) -> void:
	for entry in model.map_surfaces:
		if (planet != "" and str(entry["planet"]) == planet) or (platform != 0 and int(entry["pf"]) == platform):
			var si := int(entry["si"])
			if platform != 0 or _is_space_platform(si):
				_enter_platform_3d(si)
			else:
				open_space_map(false)
				open_map(true)
				map_view.show_surface(si)
			return
	hud_message("There's nothing to see there yet" if planet != "" else "That platform isn't built yet")


## M: the map view over the world (the minimap follows its view). Opening it ends a remote view.
func open_map(on: bool) -> void:
	if to_map_bar != null:
		to_map_bar.reset()
	if to_fp_bar != null:
		to_fp_bar.reset()
	# M in a remote view goes back to the character; in a platform's hub, which is a remote view
	# with no character to go back to, it opens the map (H8: the map couldn't open in space).
	if on and remote and not in_hub():
		end_remote_view()
		return
	map_view.open(on)
	minimap.set_map_open(space_map.is_open())  # the map view keeps the minimap, following it (H22)


## M6, in the remote view (the map, the 3D remote view, the space map): Factorio's next / previous surface
## (Down / Up: the Surfaces panel's next or previous row) and back / forward (Alt+Left / Alt+Right: the
## places the map jumped to, map_history.gd). True when the key was one of them and did something.
## --remote-browse=off: none.
func remote_browse_key(event: InputEvent) -> bool:
	if not MapView.browse_on or map_view.search_field.has_focus() or map_view.dialog.is_open():
		return false
	if not (map_view.is_open() or remote or space_map.is_open()):
		return false
	for spec in [["next_surface", 1], ["previous_surface", -1]]:
		if Controls.pressed(event, spec[0]):
			return map_view.step_surface(int(spec[1]))
	for spec in [["browse_back", -1], ["browse_forward", 1]]:
		if Controls.pressed(event, spec[0]) and map_view.is_open():
			map_view.browse(int(spec[1]))
			return true
	return false


## The train of the open locomotive's window (its id), 0 when none is open (O3: its path on the map).
func open_locomotive_train() -> int:
	if screen == null or not screen.is_open() or screen.proto_type() != "locomotive":
		return 0
	var last = screen.get("_last")
	var tr = last.get("tr") if last is Dictionary else null
	return int(tr.get("id", 0)) if tr is Dictionary else 0


## Where the minimap looks (H22), as Factorio's does: the map view's middle while it is open, the 3D
## remote view's point on the character's surface (another surface's world isn't the map's), else
## the character (Vector2.INF).
func minimap_look() -> Vector2:
	if map_view.is_open():
		return map_view.centre
	if remote and viewing_si == 0 and _remote_anchor != null:
		return Vector2(_remote_anchor.position.x, _remote_anchor.position.z)
	return Vector2.INF


## Factorio 2.0's remote view: the camera goes to a point of the map and the world loads around it
## (the client subscribes to chunks around wherever the camera looks). A train or vehicle followed until now isn't any
## more, or the next frame would go back to it (remote_follow() names it after this); one being driven from here is.
func remote_view(at: Vector2) -> void:
	var rig = player.get("rig") if player != null else null
	if rig == null:
		return
	if remote_drive_unit == 0:
		_remote_follow = 0
	if _remote_anchor == null:
		_remote_anchor = Node3D.new()
		_remote_anchor.name = "RemoteView"
		rig.get_parent().add_child(_remote_anchor)
	_remote_anchor.position = Vector3(at.x, 0.0, at.y)
	rig.global_position = _remote_anchor.position
	rig.target = _remote_anchor
	rig.set("in_remote", true)
	remote = true
	map_view.open(false, viewing_si != 0)
	minimap.set_map_open(false)


## Remote view that keeps a mover (a train's front, a vehicle) in the middle until the view is
## panned or left, as Factorio's train window does when its camera is clicked.
## A click on the map opened a building, train or vehicle: its window, from afar, as in the remote view.
func _open_from_map(unit: int, proto_id: int, fixed: Vector2i) -> void:
	var cmd := {"t": "open", "u": unit, "p": proto_id, "x": fixed.x, "y": fixed.y, "rv": 1}
	if model.map_si > 0:
		cmd["si"] = model.map_si
	screen.request(unit, cmd)


## Clicking a train card in a train stop's window opens that train's schedule docked on the
## left of the remote view map, centred on the train (as in Factorio 2.0/2.1).
func _open_train_on_map(unit: int, at: Vector2) -> void:
	if not map_view.is_open():
		open_map(true)
	elif model.map_si > 0:
		map_view.show_surface(0)  # the train is on the character's surface
	map_view.following = false
	map_view.centre = at
	map_view.zoom = maxf(map_view.zoom, 1.5)
	map_view.queue_redraw()
	var cmd := {"t": "open", "u": unit, "p": 0, "x": roundi(at.x * 256.0), "y": roundi(at.y * 256.0), "rv": 1}
	if model.map_si > 0:
		cmd["si"] = model.map_si
	screen.request(unit, cmd)


func remote_follow(unit: int, at: Vector2) -> void:
	remote_view(at)
	_remote_follow = unit


## Factorio opens a locomotive's window in remote view, the map behind the panel and the train in the
## middle of it, and closing the window goes back. Not for one opened from the map or remote view (there
## already), nor from a hub, a vehicle or while driving a train from afar.
func _loco_window_remote(open: bool) -> void:
	if not open:
		# `unit` is 0 when the window closes, else it goes on to another entity, clicked in the remote view: that one's
		# closing still goes back.
		if screen.unit != 0:
			return
		if _loco_remote != 0 and remote and remote_drive_unit == 0:
			end_remote_view()
		_loco_remote = 0
		return
	if not loco_remote_on or remote or map_view.is_open() or remote_drive_unit != 0 or hub_at != Vector2.INF:
		return
	if screen.proto_type() != "locomotive" or player == null or player.get("rig") == null:
		return
	var avatar = player.get("avatar")
	if avatar != null and avatar.get("vehicle") != null and int(avatar.get("vehicle")) != 0:
		return
	var tr = screen._last.get("tr")
	var pos = (tr as Dictionary).get("pos") if tr is Dictionary else null
	if not (pos is Array and (pos as Array).size() >= 2):
		return
	remote_follow(screen.unit, Vector2(int(pos[0]), int(pos[1])) / 256.0)
	_loco_remote = screen.unit


func _on_remote_drive_changed(unit: int) -> void:
	if unit == 0 and remote_drive_unit != 0:
		stop_remote_drive(false)
	elif unit != 0 and remote_drive_unit == 0:
		# Begun by a message sent before this side stopped (a save ends the drive): nobody would ever let go of that seat.
		Bridge.send({"t": "drive", "rd": 0, "a": 0, "s": 0})


## R4: enters remote view following locomotive `unit` at `at` (tiles) and starts driving it remotely.
func start_remote_drive(unit: int, at: Vector2) -> void:
	if not TrainWindow.remote_drive_on or unit <= 0:
		return
	if map_view.is_open() and model.map_si > 0 and model.map_si != model.character_si:
		viewing_si = model.map_si
		_surface_cover.ask({"t": "view", "si": viewing_si, "x": roundi(at.x * 256.0), "y": roundi(at.y * 256.0)})
	remote_follow(unit, at)
	remote_drive_unit = unit
	remote_drive_si = viewing_si
	screen.remote_drive_unit = unit
	_remote_label.text = "Remote driving · WASD: drive · J/K: couple/uncouple · Enter or Esc: stop driving"
	_remote_label.visible = true
	if screen.is_open():
		screen.close()
	var cmd := {"t": "drive", "rd": 1, "rv": 1, "u": unit, "x": roundi(at.x * 256.0), "y": roundi(at.y * 256.0), "a": 0, "s": 0}
	if remote_drive_si > 0:
		cmd["si"] = remote_drive_si
	Bridge.send(cmd)


## R4: stops remote driving (stays in remote view unless end_remote_view() is also called).
func stop_remote_drive(send := true) -> void:
	if remote_drive_unit == 0:
		return
	remote_drive_unit = 0
	remote_drive_si = 0
	screen.remote_drive_unit = 0
	_remote_label.text = "Remote view · WASD: move · Esc or M: back to the character"
	_remote_label.visible = false
	if send:
		Bridge.send({"t": "drive", "rd": 0, "a": 0, "s": 0})
	if screen.is_open():
		screen._rebuild_now()


## The world was reset for surface `si` (main.gd).
func on_surface_arrived(si: int) -> void:
	_surface_cover.arrived(si)


## The character's own surface `si` came while another was watched, with no view asked for: the bridge has left
## that view (the platform was deleted or destroyed, or the character came to the surface watched).
func view_lost(si: int) -> void:
	if viewing_si != 0 and viewing_si != si:
		end_remote_view()


## Surface `si` answers a view already left (surface_cover.gd).
func surface_late(si: int) -> bool:
	return _surface_cover.late(si)


func _follow_remote() -> void:
	if not remote or _remote_follow == 0 or _remote_anchor == null:
		return
	var movers = player.get("movers") if player != null else null
	var at = movers.position_of(_remote_follow) if movers != null else null
	if at is Vector3:
		_remote_anchor.position = Vector3(at.x, 0.0, at.z)


## Zoomed in past the map's closest level: the world there, seen from Factorio's own angle (F6),
## as the map hands over to the game's view in Factorio (owner's #6). Leaving the remote view
## puts the camera back as it was.
func _zoom_into_world(at: Vector2) -> void:
	# Another surface's map: the mod streams that surface's world while the remote view is on it.
	var si: int = model.map_si
	if si > 0 and si != model.character_si:
		viewing_si = si
		_surface_cover.ask({"t": "view", "si": si, "x": roundi(at.x * 256), "y": roundi(at.y * 256)})
	remote_view(at)
	var rig = player.get("rig") if player != null else null
	if remote and rig != null and rig.has_method("in_factorio_view") and not rig.in_factorio_view():
		rig.enter_map_view()
		_map_factorio_view = true
	# Zooming back out goes to the map again (issue #4) when auto-swap is enabled, at Settings > Camera >
	# Zoom out to the map at (240 tiles by default; off by default so the top-bar toggle switches 2D/3D).
	if remote and rig != null and "map_handoff_distance" in rig:
		if MapView.map_auto_swap_enabled():
			var opened := float(rig.get("_distance_goal"))
			rig.map_handoff_distance = maxf(float(Settings.get_value("camera", "map_zoom_out")), opened * 1.5)
			if not rig.zoomed_out_to_map.is_connected(_zoom_out_to_map):
				rig.zoomed_out_to_map.connect(_zoom_out_to_map)
		else:
			rig.map_handoff_distance = INF


func _zoom_out_to_map() -> void:
	_return_to_map(true)


## --zoom-out-map (on by default; =off: the wheel stops at the farthest zoom, as before).
static func zoom_out_map_on() -> bool:
	return Switches.on("--zoom-out-map", true)


## --zoom-out-map-scrolls=<n> (default 10, the owner's: twice the map's zoom-in; 5 = before).
static func zoom_out_map_scrolls() -> int:
	return clampi(int(Switches.value("--zoom-out-map-scrolls", "10")), 1, 100)


## --zoom-in-first-person (on; =off: the wheel at the closest zoom does nothing more, as before).
static func zoom_in_first_person_on() -> bool:
	return Switches.on("--zoom-in-first-person", true)


## The rig's zoomed_out_at_far, connected once the player's rig is there.
func _hook_far_zoom() -> void:
	var rig = player.get("rig") if player != null else null
	if rig == null or rig == _far_zoom_rig or not rig.has_signal("zoomed_out_at_far"):
		return
	if _far_zoom_rig != null and is_instance_valid(_far_zoom_rig) and _far_zoom_rig.is_connected("zoomed_out_at_far", _on_far_zoom):
		_far_zoom_rig.disconnect("zoomed_out_at_far", _on_far_zoom)
	_far_zoom_rig = rig
	rig.connect("zoomed_out_at_far", _on_far_zoom)
	if rig.has_signal("zoomed_in_at_near"):
		rig.connect("zoomed_in_at_near", _on_near_zoom)
		rig.connect("zoomed_out_of_first_person", _on_first_person_out)


## The owner's ask: wheeling in at the closest zoom fills the same orange bar, then first person
## (the first-person key's own toggle); wheeling out the other way empties it.
func _on_near_zoom(in_: bool) -> void:
	if to_fp_bar == null:
		return
	if not in_:
		to_fp_bar.reset()
		return
	if not zoom_in_first_person_on() or remote or map_view.is_open() or space_map.is_open():
		return
	var rig = player.get("rig") if player != null else null
	to_fp_bar.label.text = "Scroll to enter first person"
	if rig == null or not to_fp_bar.add_scroll():
		return
	rig.toggle_first_person()


## In first person the wheel out goes back to the view before it, the same bar again.
func _on_first_person_out() -> void:
	if to_fp_bar == null or not zoom_in_first_person_on() or remote or map_view.is_open() or space_map.is_open():
		return
	var rig = player.get("rig") if player != null else null
	to_fp_bar.label.text = "Scroll to leave first person"
	if rig == null or not to_fp_bar.add_scroll():
		return
	rig.toggle_first_person()


## The owner's ask: wheeling out at the 3D view's farthest zoom does what wheeling in at the map's
## closest zoom does, the other way: the map at once with auto-swap on, else the same orange bar,
## full after as many scrolls, then the map. A remote view goes back to the map where the view is
## (the map's, an alert's, a hub's); the character's view opens the map on the view at the map's
## closest zoom (Factorio 2.x zooms out of the world into the map). Zooming in empties the bar.
func _on_far_zoom(out: bool) -> void:
	if to_map_bar == null:
		return
	if not out:
		to_map_bar.reset()
		return
	if not zoom_out_map_on() or map_view.is_open() or space_map.is_open():
		return
	if not MapView.map_auto_swap_enabled() and not to_map_bar.add_scroll():
		return
	to_map_bar.reset()
	_zoom_out_of_world()


func _zoom_out_of_world() -> void:
	if remote:
		_return_to_map(true)
		return
	var rig = player.get("rig") if player != null else null
	var at: Vector2 = rig.focus_point() if rig != null and rig.has_method("focus_point") else Vector2.INF
	open_map(true)
	if not map_view.is_open():
		return
	map_view.zoom = MapView.MAX_ZOOM
	if at != Vector2.INF and at.distance_to(map_view.centre) > 0.5:
		map_view.following = false
		map_view.centre = at


func _return_to_map(from_zoom := true) -> void:
	# In a hub the remote view stays round the hub and the map opens over it.
	if not remote:
		return
	var si := viewing_si
	var at := Vector2(_remote_anchor.position.x, _remote_anchor.position.z) if _remote_anchor != null else Vector2.INF
	end_remote_view(true)
	open_map(true)
	if at != Vector2.INF:
		map_view.return_from_world(si, at, from_zoom)


func _toggle_map_view_mode() -> void:
	if map_view.is_open():
		if not map_view.can_enter_3d_at(map_view.centre):
			return
		_zoom_into_world(map_view.centre)
	elif remote:
		_return_to_map(false)


## The character is inside a platform's hub at `at` (ride.gd): the remote view there, for good.
func enter_hub(at: Vector2) -> void:
	hub_at = at
	remote_view(at)


func leave_hub() -> void:
	if hub_at == Vector2.INF:
		return
	hub_at = Vector2.INF
	end_remote_view()


func in_hub() -> bool:
	return hub_at != Vector2.INF


## The bridge refused the `view` of another surface (the player's permission group): the world stays the character's.
func view_refused() -> void:
	if viewing_si != 0:
		end_remote_view()


func end_remote_view(keep_surface := false) -> void:
	_loco_remote = 0  # (left by hand: a later window's closing has nothing of the locomotive's to go back from)
	stop_remote_drive()
	# In a hub there is no character to go back to: back to the hub instead.
	if hub_at != Vector2.INF:
		if viewing_si != 0:
			viewing_si = 0
			_surface_cover.ask({"t": "view", "si": 0}, not keep_surface)
		if not keep_surface and model.map_si != 0:
			model.set_map_surface(0)
		_remote_follow = 0
		if _remote_anchor != null:
			_remote_anchor.position = Vector3(hub_at.x, 0.0, hub_at.y)
		return
	_remote_follow = 0
	if viewing_si != 0:
		viewing_si = 0
		_surface_cover.ask({"t": "view", "si": 0}, not keep_surface)
	if not keep_surface and model.map_si != 0:
		model.set_map_surface(0)
	var rig = player.get("rig") if player != null else null
	if rig != null:
		rig.target = player.get("avatar")
		rig.set("in_remote", false)
		rig.set("map_handoff_distance", INF)
		if _map_factorio_view and rig.has_method("leave_map_view"):
			rig.leave_map_view()
	_map_factorio_view = false
	remote = false
	_remote_label.visible = false


## WASD while in remote view: moves the view (tiles).
func pan_remote(by: Vector2) -> void:
	_remote_follow = 0
	if _remote_anchor != null:
		_remote_anchor.position += Vector3(by.x, 0.0, by.y)


func map_open() -> bool:
	return map_view.is_open()


## [position (tiles), heading (radians clockwise from north)] of the character, for the maps.
func character_on_map() -> Array:
	var avatar = player.get("avatar") if player != null else null
	if avatar is Node3D:
		var a := avatar as Node3D
		var heading := -a.rotation.y
		var vehicle_val: Variant = avatar.get("vehicle")
		var vehicle_id := int(vehicle_val) if vehicle_val != null else 0
		if vehicle_id != 0 and Avatar.vehicle_map_facing:
			var movers = player.get("movers")
			if movers != null and movers.has_method("node_of") and movers.node_of(vehicle_id) != null:
				heading = -float(movers.yaw_of(vehicle_id))
			else:
				var vh: Variant = avatar.get("vehicle_heading")
				if vh is float and not is_nan(vh as float):
					heading = vh as float
		return [Vector2(a.position.x, a.position.z), heading]
	return [Vector2.ZERO, 0.0]


## Closes the character window, any machine screen, the technology screen and statistics (E,
## Esc, ×).
func close_all() -> void:
	_spread = {}
	_end_shift_drag()
	if screen.unit != 0:
		screen.close()
	window.open_crafting(false)
	research.open(false)
	stats.visible = false
	trains_window.open(false)
	players_window.visible = false
	model_chooser.close()
	planners.close_all()
	platform_windows.close()
	open_space_map(false)
	pedia.open(false)
	networks.open(false)
	for w in [bonuses, alerts_config, alert_overview, achievements, permissions, tips]:
		w.open(false)
	picker.close()


## E, Factorio's "Confirm window": presses the confirm button of the open window that has one (undo, import
## string, blueprint; map tag when no window covers the map). False when none is open. A chooser over one closes
## alone, so E never throws the window's changes away. The question before a platform is deleted E only puts away:
## whether Factorio's E would delete there isn't known.
func confirm_top() -> bool:
	if not bool(Settings.get_value("interface", "e_confirms")):
		return false
	if platform_windows.asks():
		platform_windows.close()
		return true
	var planner: bool = planners.has_confirm()
	if not planner and (is_open() or not map_view.is_open() or not map_view.dialog.is_open()):
		return false
	if picker.is_open():
		picker.close()
	elif planner:
		planners.confirm()
	else:
		map_view.dialog.confirm()
	return true


## A press beside the text field being typed in, of a window E confirms, ends the typing: E is then the
## window's again.
func _leave_field(mb: InputEventMouseButton) -> void:
	if not planners.has_confirm() and not map_view.dialog.is_open():
		return
	var field := get_viewport().gui_get_focus_owner()
	if not (field is LineEdit or field is TextEdit) or Rect2(Vector2.ZERO, field.size).has_point(field.make_canvas_position_local(mb.position)):
		return
	if planners.is_ancestor_of(field) or map_view.dialog.is_ancestor_of(field):
		field.release_focus()


## Esc: closes the topmost thing the HUD has open (a chooser, the chat, a blueprint window, the
## map, the remote view, the windows). False when nothing was open, so Esc opens the game menu.
## front_end.gd asks this first: it gets Esc before the HUD does.
func escape() -> bool:
	if picker.is_open():
		picker.close()
	elif model_chooser.is_open():
		model_chooser.close()
	elif shortcuts.chooser_open():
		shortcuts.open_chooser(false)
	elif quickbar.chooser_open():
		quickbar.open_chooser(0, false)
	elif chat.is_open():
		chat.close()
	elif perf_warning != null and perf_warning.is_open():  # an open GUI closes first, as in Factorio
		perf_warning.set_open(false)
	elif debug_menu.escape():
		pass
	elif platform_windows.is_open():
		platform_windows.close()
	elif planners.escape():
		pass
	elif pins_hud.escape():
		pass
	elif map_view.close_part():
		pass
	elif screen.is_open() and screen.cancel_bar_setting():
		pass
	elif map_view.is_open() and (is_open() or screen.unit != 0):  # the windows lie over the map
		close_all()
	elif map_view.escape():
		minimap.set_map_open(space_map.is_open())
	elif remote_drive_unit != 0 and (is_open() or screen.unit != 0):
		screen.drop_number()
		close_all()
	elif remote_drive_unit != 0:
		stop_remote_drive()
	elif remote and not _at_hub():
		screen.drop_number()
		end_remote_view()
	elif is_open() or screen.unit != 0:
		screen.drop_number()
		close_all()
	else:
		return false
	return true


## In a hub with the view on it already (and the hub's surface shown): Esc goes on to the menu.
func _at_hub() -> bool:
	return hub_at != Vector2.INF and viewing_si == 0 and _remote_anchor != null 		and Vector2(_remote_anchor.position.x, _remote_anchor.position.z).distance_to(hub_at) < 1.0


## Keys the type-to-search leaves to the game over a searchable window: walking (with the inventory
## open too), E closing it, Q's pipette over a slot.
const TYPE_SEARCH_KEEPS := ["move_up", "move_down", "move_left", "move_right", "open_screen", "pipette", "clear_cursor"]


## I4, type to search: a letter typed with the mouse over the crafting tab or the recipe chooser
## starts that search with the letter, no Ctrl+F first; Enter leaves it (CraftingPanel.search_enter).
## Before the game's keys (_unhandled_input, player_input.gd) and after the GUI's, so a focused text
## field (the chat, a search) keeps its keys. Not with Ctrl, Alt or Meta, not digits (the quickbar),
## not TYPE_SEARCH_KEEPS; elsewhere every key is the game's. `--type-search=off`: none of it.
func _shortcut_input(event: InputEvent) -> void:
	var key := event as InputEventKey
	if not CharacterWindow.CraftingPanel.type_search or key == null or not key.pressed or key.echo:
		return
	if key.shift_pressed or key.ctrl_pressed or key.alt_pressed or key.meta_pressed or key.unicode <= 32 or typing():
		return
	var typed := String.chr(key.unicode)
	if typed.to_lower() == typed.to_upper():
		return  # not a letter
	for action in TYPE_SEARCH_KEEPS:
		if Controls.pressed(event, action):
			return
	if window.type_search(typed, mouse_position()):
		get_viewport().set_input_as_handled()


func _unhandled_input(event: InputEvent) -> void:
	var mb := event as InputEventMouseButton
	if mb != null and mb.pressed and (mb.button_index == MOUSE_BUTTON_WHEEL_UP or mb.button_index == MOUSE_BUTTON_WHEEL_DOWN) \
			and mb.shift_pressed and not mb.ctrl_pressed and shift_wheel_leaks(mb.button_index == MOUSE_BUTTON_WHEEL_UP):
		get_viewport().set_input_as_handled()
		return
	var key := event as InputEventKey
	if key == null or not key.pressed or key.echo:
		return
	if key.physical_keycode == KEY_ESCAPE:
		if escape():
			get_viewport().set_input_as_handled()
		return
	var handled := true
	if Controls.pressed(event, "open_technology"):
		open_research(not research.is_open())
	elif Controls.pressed(event, "toggle_map"):
		open_map(not map_view.is_open())
	elif remote_browse_key(event):
		pass
	elif Controls.pressed(event, "debug_line"):
		debug_overlay = not debug_overlay
	elif Controls.pressed(event, "debug_menu") and Settings.dev_tools():
		debug_menu.toggle()
	elif Controls.pressed(event, "production_statistics"):
		stats.toggle("item")
	elif Controls.pressed(event, "kill_statistics") and not (Controls.pressed(event, "disconnect_train")
			and player != null and player.has_method("k_uncouples") and player.k_uncouples()):
		# K in or over rolling stock disconnects it (player_input.gd).
		stats.toggle("kill")
	elif Controls.pressed(event, "logistic_networks"):
		networks.toggle()
	elif Controls.pressed(event, "toggle_trains"):
		trains_window.open(not trains_window.is_open())
	elif Controls.pressed(event, "toggle_factoriopedia"):
		pedia.open(not pedia.is_open())
	elif Controls.pressed(event, "open_logistics"):
		open_character_tab("Logistics")
	elif Controls.pressed(event, "open_character_info"):
		open_character_tab("Character")
	elif Controls.pressed(event, "open_crafting"):
		open_character_tab("Crafting")
	elif Controls.pressed(event, "toggle_console"):
		chat.open(key.physical_keycode == KEY_SLASH)
	elif Controls.pressed(event, "focus_search") and map_view.is_open() and MapSearch.on and not window.is_open():
		map_view.focus_search()  # M4: Ctrl+F in the remote view is the map's search
	elif Controls.pressed(event, "focus_search"):
		if not window.is_open():
			window.open_crafting(true)
		window.focus_search()
	elif Controls.pressed(event, "toggle_personal_roboport"):
		toggle_personal_roboport()
	elif Controls.pressed(event, "toggle_equipment_movement_bonus"):
		toggle_equipment_movement()
	elif Controls.pressed(event, "toggle_players"):
		players_window.toggle()
	elif Controls.pressed(event, "blueprint_library"):
		planners.toggle_library()
	elif Controls.pressed(event, "rotate_quickbars"):
		model.swap_quickbars()
	elif Controls.pressed(event, "next_quickbar"):
		model.select_quickbar_page(model.quickbar_page % 10 + 1)
	elif Controls.pressed(event, "previous_quickbar"):
		model.select_quickbar_page((model.quickbar_page + 8) % 10 + 1)
	else:
		handled = false
		for i in 10:
			if Controls.pressed(event, "quickbar_page_%d" % (i + 1)):
				model.select_quickbar_page(i + 1)
				handled = true
				break
			if Controls.pressed(event, "quickbar_%d" % (i + 1)):
				handled = true
				_quickbar_key(i)
				break
			if Controls.pressed(event, "quickbar_secondary_%d" % (i + 1)):
				handled = true
				var page := model.quickbar_upper_page()
				if str(model.quickbar_page_items(page)[i]) != "" or _slot_record(page, i):
					_on_page_slot_clicked(page, i, MOUSE_BUTTON_LEFT)
				break
	if handled:
		get_viewport().set_input_as_handled()


## Factorio's stat lines for an item's tooltip (Slot.info), from its Factoriopedia page (asked for
## the first time; the lines show from the next hover).
func item_info(item: String) -> Array:
	var d: Dictionary = model.pedia_data("item", item)
	if d.is_empty():
		return []
	return Info.item_lines(d, true)


var _prefetched_items := {}
var _prefetch_fp := ""


## The character's inventories the tool bar in the corner shows (weapon_hud.gd).
const WORN_ROLES := ["armor", "guns", "ammo"]


## Asks for the pages of what the inventory holds and the character wears, so their tooltips have the stats at once.
func _prefetch_items() -> void:
	if UiModel.slots_refresh_lean:
		var fp := str(model.get("_pedia_fp"))
		if fp != _prefetch_fp:
			_prefetch_fp = fp
			_prefetched_items.clear()
		var asked := 0
		# (`counts` is the main inventory's: worn armour, guns and ammo aren't in it.)
		var items: Array = []
		for role: String in WORN_ROLES:
			for stack: Dictionary in model.slots_of(role):
				items.append(str(stack.get("item", "")))
		for item_v in model.counts:
			if int(model.counts[item_v]) > 0 and not _prefetched_items.has(str(item_v)):
				items.append(str(item_v))
		for item: String in items:
			if item == "" or _prefetched_items.has(item):
				continue
			_prefetched_items[item] = true
			if model.pedia_pages.has("item/" + item):
				continue
			model.pedia_page("item", item)
			asked += 1
			if asked >= 4:
				break
		return
	var legacy_asked := 0
	for s in model.main_slots:
		var item := str(s.get("item", "")) if s is Dictionary else ""
		if item != "" and not model.pedia_pages.has("item/" + item) and legacy_asked < 20:
			model.pedia_page("item", item)
			legacy_asked += 1


## Factoriopedia on a thing's page (Alt+click in the world or on a window).
func open_pedia(kind: String, name: String) -> void:
	if name != "":
		pedia.open_page(kind, name)


## The pedia's Pin: the page as a small panel on the screen, each page once, stacked down the left.
var pinned_pages: Array = []


func pin_pedia(kind: String, name: String) -> void:
	for p: Control in pinned_pages:
		if p.kind == kind and p.thing == name:
			return
	var pinned := PinnedPage.new()
	pinned.setup(kind, name)
	pinned.position = Kit.pxv(12 + 24 * (pinned_pages.size() % 6), 140 + 36 * (pinned_pages.size() % 6))
	pinned.open_page.connect(open_pedia)
	pinned.closed.connect(func() -> void:
		pinned_pages.erase(pinned)
		pinned.queue_free())
	pinned_pages.append(pinned)
	add_child(pinned)


## Alt+click on a window's slot opens its Factoriopedia page, as in Factorio (before the slot sees
## the click).
func _input(event: InputEvent) -> void:
	if not _spread.is_empty():
		var motion := event as InputEventMouseMotion
		var up := event as InputEventMouseButton
		if up != null and not up.pressed and up.button_index == int(_spread["button"]):
			_spread = {}
			_auto_sort()
		elif motion != null:
			if motion.button_mask & (MOUSE_BUTTON_MASK_LEFT if int(_spread["button"]) == MOUSE_BUTTON_LEFT else MOUSE_BUTTON_MASK_RIGHT) == 0:
				_spread = {}
				_auto_sort()
			else:
				var s := _slot_under(motion.position)
				if s != null:
					var s_u := screen.unit if (screen.is_open() and screen.is_ancestor_of(s)) else 0
					_spread_to(s.slot_role, s.slot_index, s_u if _is_machine_slot(s.slot_role, s_u) else 0)
	if not _shift_drag.is_empty():
		var sd_up := event as InputEventMouseButton
		var sd_key := event as InputEventKey
		var sd_motion := event as InputEventMouseMotion
		if sd_up != null and not sd_up.pressed and sd_up.button_index == int(_shift_drag["button"]):
			_end_shift_drag()
		elif sd_key != null and not sd_key.pressed and sd_key.physical_keycode == KEY_SHIFT:
			_end_shift_drag()
		elif sd_motion != null:
			var mask := MOUSE_BUTTON_MASK_LEFT if int(_shift_drag["button"]) == MOUSE_BUTTON_LEFT else MOUSE_BUTTON_MASK_RIGHT
			if (sd_motion.button_mask & mask) == 0 or not sd_motion.shift_pressed:
				_end_shift_drag()
			else:
				var s := _slot_under(sd_motion.position)
				if s != null:
					_shift_drag_to(s)
	var mb := event as InputEventMouseButton
	if mb != null and mb.pressed and mb.button_index == MOUSE_BUTTON_LEFT:
		_leave_field(mb)
	if mb == null or not mb.pressed or mb.button_index != MOUSE_BUTTON_LEFT or not mb.alt_pressed or not mouse_over_gui():
		return
	if alt_click(get_viewport().gui_get_hovered_control()):
		get_viewport().set_input_as_handled()


## Alt+click on control `c`: the page of the slot or technology it is (or is in). False when it
## isn't one (or is a Factoriopedia link, which handles its own click).
func alt_click(c: Node) -> bool:
	while c != null:
		if c is TechSlot:
			open_pedia("technology", (c as TechSlot).tech)
			break
		if c is Slot and ((c as Slot).item != "" or (c as Slot).filter_item != ""):
			var s := c as Slot
			open_pedia(SignalKit.pedia_kind(s.signal_type) if s.item != "" else "item", s.item if s.item != "" else s.filter_item)
			break
		if c is Factoriopedia.LinkSlot:
			return false
		c = c.get_parent()
	if c == null:
		return false
	if player != null and player.has_method("alt_clicked"):
		player.alt_clicked()
	return true


## The gps tag of a position (tiles) on the shown surface (player_gps.gd).
func gps_tag(at: Vector2) -> String:
	return PlayerGps.tag(at, str(model.map_surface(model.shown_surface()).get("name", "")))


## Factorio's place-ping: the position's gps tag said in the game's chat, so every player's map
## pings it (here too, as the line comes back: _on_gps).
func place_ping(at: Vector2) -> void:
	model.say(gps_tag(at))


## Factorio's place-in-chat: the position's gps tag into the open chat's line; false when it isn't open.
func place_in_chat(at: Vector2) -> bool:
	if chat == null or not chat.is_open():
		return false
	chat.insert(gps_tag(at))
	return true


## A gps link in the chat: clicked, it looks there (on this surface) and pings the map; posted, it
## pings the map.
func _on_gps(at: Vector2, surface: String, clicked: bool) -> void:
	if not at.is_finite() or absf(at.x) > 1e6 or absf(at.y) > 1e6:
		return
	var here := ""
	var si := -1  # the one shown, for a tag without a surface or a list not here yet
	for s in model.map_surfaces:
		if str(s["name"]) == surface:
			si = int(s["si"])
		if int(s["si"]) == model.character_si:
			here = str(s["name"])
	if surface == "" or si >= 0 or model.map_surfaces.is_empty():
		model.ping(at, si)
	if not clicked:
		return
	if surface != "" and here != "" and surface != here:
		hud_message("That is on %s" % surface)
		return
	remote_view(at)


## Looks at a position on a surface (index; 0: any): on the map view (--networks-map; any surface), else in a
## remote view on the character's own surface.
func _look_on_surface(at: Vector2, si: int) -> void:
	if networks_map and networks.is_open() and not remote:
		_networks_on_map()
		map_view.look_at_on(0 if si == model.character_si else si, at)
		map_view.zoom = NETWORKS_MAP_ZOOM
		return
	if si != 0 and model.character_si != 0 and si != model.character_si:
		hud_message("That network is on another surface")
		return
	_networks_remote = true
	remote_view(at)


## Factorio 2.1 shows the logistic networks window in the remote view: opening it opens the map view (at
## the character until a network is chosen; --networks-map=off: the world seen from afar), closing it ends it.
func _networks_in_remote() -> void:
	_light_networks()
	if _networks_map:
		if not networks.is_open():
			_networks_map = false
			if map_view.is_open():
				open_map(false)
		elif remote:  # zoomed from the map into the world: the remote view is the window's now
			_networks_map = false
			_networks_remote = true
		elif not map_view.is_open():  # M or Esc closed the map: the window goes with it
			_networks_map = false
			networks.open(false)
		return
	if networks_map and networks.is_open() and not remote and not map_view.is_open():
		_networks_on_map()
		_light_networks()
		return
	if networks.is_open() and not remote and not map_view.is_open():
		_networks_remote = true
		var me := character_on_map()
		remote_view(me[0])
	elif not networks.is_open() and _networks_remote:
		_networks_remote = false
		if remote:
			end_remote_view()


## The map view under the logistic networks window, opened if it isn't, with the logistic areas shown whatever
## the map view's own switch says.
func _networks_on_map() -> void:
	if not map_view.is_open():
		open_space_map(false)
		_networks_map = true
		open_map(true)
		map_view.zoom = NETWORKS_MAP_ZOOM


## The logistic areas are lit on the map while the networks window is over it, its own opening or M's.
func _light_networks() -> void:
	var lit := networks_map and networks.is_open() and map_view.is_open()
	if map_view.layers.force_logistic != lit:
		map_view.layers.force_logistic = lit
		map_view.layers.dirty_all(true)


## A message over the world, through the HUD (whose label this window doesn't own).
func hud_message(text: String) -> void:
	var hud = get_parent()
	while hud != null and not hud.has_method("show_message"):
		hud = hud.get_parent()
	if hud != null:
		hud.show_message(text)


## model.request_slot(), and why nothing happens with a bridge that is too old for it.
func _request_slot(target: Dictionary, role: String, slot: int, item: String, quality: String, count: int, clear: bool, remove: bool) -> void:
	if not model.request_slot(target, role, slot, item, quality, count, clear, remove):
		hud_refuse("The server's bridge mod is too old for this: update it to 0.3.4")


## A refused action's words where Factorio writes them (hud.gd show_refusal), without the sound.
func hud_refusal(text: String) -> void:
	var hud = get_parent()
	while hud != null and not hud.has_method("show_refusal"):
		hud = hud.get_parent()
	if hud != null:
		hud.show_refusal(text)
	else:
		hud_message(text)


## A refused action said over the world, with Factorio's cannot_build (v032-snd-w2b; --action-sounds).
func hud_refuse(text: String) -> void:
	hud_refusal(text)
	ActionSounds.refuse_sound(ActionSounds.REFUSE, true, text)


## A quickbar key (1-0), as Factorio 2.1's Shortcut 1-10, the inventory open or not: a pinned slot's
## item comes into the hand, or the hand is put back when it holds that item already (K17), however
## it got there (the quickbar, a slot, the pipette; a ghost cursor too). A key never changes what a
## pinned slot holds (K18: with a window open it pinned the held item, moving it off its own slot).
## An empty slot's key takes the item under the mouse in the window, as Factorio's quick pipette
## sets the slot with what it picks (2.1.21, on by default); the held item alone sets nothing.
## B1: over the world it is the pipette's (player_input.gd quick_pipette): the entity's item comes
## into the hand and onto the slot; nothing for what no item builds. Settings → Interface → Quick
## pipette off: an empty slot's key does nothing, as Factorio's; --quick-pipette=window: the
## window's item only, as before B1.
func _quickbar_key(index: int) -> void:
	if str(model.quickbar[index]) != "" or _slot_record(model.quickbar_page, index):
		_select(index)
	elif not bool(Settings.get_value("interface", "quick_pipette")):
		return
	elif window.is_open() and window.hovered_item != "":
		model.pin(index, window.hovered_item)
	elif quick_pipette_world and player != null and player.has_method("quick_pipette"):
		var item: String = player.quick_pipette()
		if item != "":
			model.pin(index, item, _held_quality())


## Holds the slot's item for building, or puts the hand back (Q's clear cursor) when it holds that
## item already.
func _select(index: int) -> void:
	if _slot_record(model.quickbar_page, index):
		_select_record(model.quickbar_record_at(index))
		return
	_select_item(str(model.quickbar[index]), model.quickbar_quality(model.quickbar_page, index))


## I3: whether slot index of page p holds a blueprint-library record (--quickbar-records=off: never).
func _slot_record(page: int, index: int) -> bool:
	return not model.quickbar_record(page, index).is_empty()


## I3: a quickbar slot's library record into the cursor, as Factorio's quickbar takes one from the
## library (the library's stack, not one of the inventory); the cursor put back when it holds it already.
func _select_record(rec: Dictionary) -> void:
	if planners == null or player == null:
		return
	if planners.holds_pin(rec):
		clear_cursor()
		return
	var source: Dictionary = planners.pin_source(rec)
	if source.is_empty():
		hud_message("%s isn't in the blueprint library any more" % (str(rec.get("label", "")) if str(rec.get("label", "")) != "" else Kit.pretty(str(rec.get("item", "")))))
		return
	planners.take(source)


## I3: pins what the cursor holds to slot index of page p: the library record it holds (taken from the
## blueprint library), else its item.
func _pin_held(page: int, index: int, held: String) -> void:
	var rec: Dictionary = planners.held_pin() if planners != null and UiModel.quickbar_records else {}
	if not rec.is_empty():
		model.pin_record(page, index, rec)
	elif page == model.quickbar_page:
		model.pin(index, held, _held_quality())
	else:
		model.pin_on_page(page, index, held, _held_quality())


## The cursor's quality, for a pin.
func _held_quality() -> String:
	var q = player.get("cursor_quality") if player != null else null
	return str(q) if q is String and q != "" else "normal"


## `quality` is the pin's, "" for one that names none (saved before pins did): that one means normal.
func _select_item(item: String, pinned := "") -> void:
	if item == "" or player == null:
		return
	var quality := pinned if pinned != "" else "normal"
	if held_item() == item and (pinned == "" or pinned == _held_quality()):
		clear_cursor()
		return
	hand = {}
	# L7: one stack of it comes into the hand, as Factorio's quickbar takes one from the inventory
	# (the hand on its slot), of the pin's quality only (a bigger stack of another quality made the
	# next builds that quality). With none of that quality, the item alone at that quality, as
	# before L7 (a ghost cursor for what builds; Alt+wheel picks another quality's stack).
	if stack_hand and model.knows_slots("main") and pick_from_inventory(item, quality, true):
		return
	# Factorio's "Pick ghost item if no items are available" off: a buildable item with none in the
	# inventory isn't held (no ghost cursor).
	var w = player.get("world")
	var ghosts := bool(Settings.get_value("interface", "pick_ghost_cursor"))
	if not ghosts and model.count_of(item) == 0 and w != null and w.protos.placed_entity(item) != null:
		return
	player.hold(item)
	if stack_hand and player.get("cursor_quality") != null:
		player.cursor_quality = quality


## Factorio 2.1's clicks on a quickbar slot, with its "Set quickbar filter by clicking with item" off
## (the default): a pinned slot's item is picked as by its key, also with another item in the hand
## (K18: that item was pinned over it); only an empty slot takes the held item. Right and middle
## click clear it (Factorio: middle; its right click picks half a stack).
func _on_quickbar_clicked(index: int, button_index: int) -> void:
	if button_index == MOUSE_BUTTON_RIGHT:
		model.unpin(index)
	elif button_index == MOUSE_BUTTON_MIDDLE:
		if str(model.quickbar[index]) != "" or _slot_record(model.quickbar_page, index):
			model.unpin(index)
		else:
			var held := held_item()
			if held != "":
				_pin_held(model.quickbar_page, index, held)
			else:
				var chosen := func(_kind: String, name: String) -> void: model.pin(index, name)
				if model.pedia_index.is_empty():
					model.request_pedia_index()
				picker.choose(["item"], chosen)
	elif button_index == MOUSE_BUTTON_LEFT:
		var held := held_item()
		if str(model.quickbar[index]) == "" and not _slot_record(model.quickbar_page, index) and held != "":
			_pin_held(model.quickbar_page, index, held)
		else:
			_select(index)


## The quickbar's second row: the same as the top row's clicks, on that page.
func _on_second_quickbar_clicked(index: int, button_index: int) -> void:
	_on_page_slot_clicked(model.quickbar_upper_page(), index, button_index)


## A slot of any quickbar page (the second row, the page chooser's rows).
func _on_page_slot_clicked(page: int, index: int, button_index: int) -> void:
	var item := str(model.quickbar_page_items(page)[index])
	var has_rec := _slot_record(page, index)
	if button_index == MOUSE_BUTTON_RIGHT:
		model.pin_on_page(page, index, "")
	elif button_index == MOUSE_BUTTON_MIDDLE:
		if item != "" or has_rec:
			model.pin_on_page(page, index, "")
		else:
			var held := held_item()
			if held != "":
				_pin_held(page, index, held)
			else:
				var chosen := func(_kind: String, name: String) -> void: model.pin_on_page(page, index, name)
				if model.pedia_index.is_empty():
					model.request_pedia_index()
				picker.choose(["item"], chosen)
	elif button_index == MOUSE_BUTTON_LEFT:
		var held := held_item()
		if item == "" and not has_rec and held != "":
			_pin_held(page, index, held)
		elif has_rec:
			_select_record(model.quickbar_record(page, index))
		else:
			_select_item(item, model.quickbar_quality(page, index))


## A slot of the character's inventories. Shift (Ctrl: every one of the item) moves the stack into
## the open machine.
func _on_character_slot(role: String, index: int, button_index: int, shift: bool, ctrl: bool) -> void:
	if role == "vammo":
		# N3: the driven vehicle's ammo slot in the tool bar: a stack held from the inventory goes in
		# (the right button: one), as Factorio's tool bar takes ammo while driving.
		var from_role := str(hand.get("role", ""))
		if not hand.is_empty() and not MACHINE_ROLES.has(from_role) and from_role != "grid" and held_item() != "" \
				and (button_index == MOUSE_BUTTON_LEFT or button_index == MOUSE_BUTTON_RIGHT):
			var put_item := held_item()
			model.move(from_role, int(hand["index"]), "vammo", index, 1 if button_index == MOUSE_BUTTON_RIGHT else int(hand.get("n", 0)))
			_play_move_sfx(put_item)
			if button_index == MOUSE_BUTTON_LEFT:
				_drop_hand()
		return
	if role == "armor" and button_index == MOUSE_BUTTON_RIGHT and hand.is_empty() and held_item() == "" 			and int(model.grid("char").get("w", 0)) > 0:
		# Right click on armour with a grid opens the grid, as in Factorio.
		if not window.is_open():
			window.open_crafting(true)
		window.open_armor(not window.armor_open)
		return
	if button_index == MOUSE_BUTTON_MIDDLE:
		if role == "main":
			_toggle_filter(index)
		return
	var stack := model.stack_at(role, index)
	if not hand.is_empty() and hand["role"] == "grid" and role == "main":
		# Equipment from a grid back into the inventory: into this slot if it is empty.
		var grid_item := held_item()
		if grid_item == "":
			grid_item = str(model.equipment_at(str(hand["kind"]), hand["cell"]).get("name", ""))
		model.take_equipment(str(hand["kind"]), hand["cell"], index if stack.is_empty() else 0)
		_play_move_sfx(grid_item)
		_drop_hand()
		return
	if role == "main" and stack.is_empty() and shift and not ctrl:
		_filter_clip(role, index, button_index, 0)
	if shift and not ctrl and (button_index == MOUSE_BUTTON_LEFT or button_index == MOUSE_BUTTON_RIGHT):
		_shift_drag = {"side": "char", "button": button_index, "visited": {"%s:%d" % [role, index]: true}}
		Slot.spreading = true
		_transfer_char_slot(role, index, button_index)
		return
	if shift and role == "main" and not stack.is_empty() and _equipment_target() != "" and is_equipment(str(stack["item"])):
		# Shift+click on equipment: into the open vehicle's grid, else the armour's (where it fits).
		model.put_equipment(_equipment_target(), index)
		_play_move_sfx(str(stack["item"]))
		return
	# Right click on a blueprint, book or planner opens its window, as in Factorio.
	if button_index == MOUSE_BUTTON_RIGHT and role == "main" and not shift and not ctrl 			and PlannerUi.PLANNER_ITEMS.has(str(stack.get("item", ""))) and held_item() == "":
		planners.open_slot(index)
		return
	if shift or ctrl:
		_transfer(role, index, stack, button_index, ctrl, screen.unit if screen.is_open() else 0, true)
		return
	_click_slot(role, index, stack, button_index, 0)


func _transfer_char_slot(role: String, index: int, button_index: int) -> void:
	var stack := model.stack_at(role, index)
	if role == "main" and not stack.is_empty() and _equipment_target() != "" and is_equipment(str(stack["item"])):
		model.put_equipment(_equipment_target(), index)
		_play_move_sfx(str(stack["item"]))
		return
	_transfer(role, index, stack, button_index, false, screen.unit if screen.is_open() else 0, true)


## Factorio's Shift and Ctrl clicks on a slot, to "the other inventory" (the open machine, or the
## character from it; with nothing open, the main inventory and the gun, ammo and armour slots):
## Shift this stack (right click: half of it), Ctrl every stack of the item, or of everything from
## an empty slot (right click: half of each). The mod does the moving (`xfer`). `own`: a slot of the character's.
func _transfer(role: String, index: int, stack: Dictionary, button_index: int, ctrl: bool, unit: int, own := false) -> void:
	if button_index != MOUSE_BUTTON_LEFT and button_index != MOUSE_BUTTON_RIGHT:
		return
	if stack.is_empty() and not ctrl:
		return
	if stack.is_empty() and unit == 0:
		return  # "everything" needs another inventory to go to
	var half := button_index == MOUSE_BUTTON_RIGHT
	var is_hub_remote := unit > 0 and screen.is_open() and screen.proto_type() == "space-platform-hub" and screen.is_remote_view()
	var to_trash := (unit == 0 and role == "main" and window.is_open() and window.current_tab() == "Logistics") \
		or (is_hub_remote and role == "chest")
	model.xfer(role, index, ("allhalf" if half else "all") if ctrl else ("half" if half else "stack"), unit, to_trash, own)
	if role == "armor" and inv_move_sfx and not stack.is_empty():
		Sfx.play_utility("armor_remove")  # Shift+click takes the armour off (W4)
	else:
		_play_move_sfx(str(stack.get("item", "")), true)


## Middle click on a slot of an open cargo wagon or of a car's, tank's or spidertron's trunk: the slot's
## item (or the held one) becomes its filter, a click on a filtered slot of that item clears it, an
## empty slot asks which item.
func _toggle_open_filter(index: int, slot_item: String) -> void:
	var unit: int = screen.unit
	var current: String = screen.slot_filter(index)
	var item: String = slot_item if slot_item != "" else held_item()
	if current != "" and (item == "" or item == current):
		model.set_slot_filter(index, "", unit)
	elif item != "":
		model.set_slot_filter(index, item, unit)
	else:
		var chosen := func(_kind: String, name: String) -> void: model.set_slot_filter(index, name, unit)
		picker.choose(["item"], chosen)


## I1: Factorio's copy-inventory-filter (Shift+right click) and paste-inventory-filter (Shift+left
## click) on an empty slot (on a stack those are its stack transfers): the mod keeps the slot's filter,
## none too, and pastes it onto another slot, of the inventory, an open cargo wagon or a trunk. Not with a
## stack picked up (its click puts the stack down).
func _filter_clip(role: String, index: int, button_index: int, unit: int) -> void:
	if not inv_filter_copy or not hand.is_empty():
		return
	if button_index == MOUSE_BUTTON_RIGHT:
		model.copy_slot_filter(role, index, unit)
	elif button_index == MOUSE_BUTTON_LEFT:
		model.paste_slot_filter(role, index, unit)


## Factorio's middle click on an inventory slot: filter it to its item (or the held one), or clear
## the filter it has.
func _toggle_filter(index: int) -> void:
	var current: String = model.main_filters.get(index, "")
	var stack := model.stack_at("main", index)
	var item: String = str(stack.get("item", "")) if not stack.is_empty() else held_item()
	if current != "" and (item == "" or item == current):
		model.set_slot_filter(index, "")
	elif item != "":
		model.set_slot_filter(index, item)
	else:
		# An empty slot with nothing held: Factorio asks which item to filter it to.
		var chosen := func(_kind: String, name: String) -> void: model.set_slot_filter(index, name)
		picker.choose(["item"], chosen)


## A cell of an equipment grid ("char": the armour's, "veh": the open vehicle's), clicked like
## Factorio's: with equipment from the inventory in the cursor it goes there; with nothing, the
## piece there is picked up, and a click elsewhere in the grid moves it (on itself: put back);
## Shift+click or right click takes a piece into the inventory.
func _on_grid_clicked(kind: String, cell: Vector2i, button_index: int, shift: bool) -> void:
	var e := model.equipment_at(kind, cell)
	if (shift or button_index == MOUSE_BUTTON_RIGHT) and not e.is_empty():
		var eq_name := str(e["name"])
		if not hand.is_empty() and hand["role"] == "grid" and hand["cell"] == Vector2i(int(e["x"]), int(e["y"])):
			_drop_hand()
		model.take_equipment(kind, Vector2i(int(e["x"]), int(e["y"])))
		_play_move_sfx(eq_name)
		return
	if button_index != MOUSE_BUTTON_LEFT:
		return
	var held := held_item()
	if not hand.is_empty() and hand["role"] == "grid":
		var from: Vector2i = hand["cell"]
		if str(hand["kind"]) != kind:
			hud_refuse("Put it in the inventory first")
		else:
			if cell != from:
				model.move_equipment(kind, from, cell)
			_play_move_sfx(held)
		_drop_hand()
		return
	if held != "" and not hand.is_empty() and hand["role"] == "main":
		model.put_equipment(kind, int(hand["index"]), cell)
		_play_move_sfx(held)
		return
	if held != "" and hand.is_empty():
		var slot := _slot_of(held)
		if slot > 0:
			model.put_equipment(kind, slot, cell)
			_play_move_sfx(held)
			return
	if not e.is_empty() and player != null:
		var eq_name := str(e["name"])
		player.hold(eq_name)
		hand = {"role": "grid", "kind": kind, "cell": Vector2i(int(e["x"]), int(e["y"])), "index": 0, "n": 0, "unit": 0}
		_play_pick_sfx(eq_name)


## The main inventory slot (1-based) holding an item, or 0 ("": the first empty slot).
func _slot_of(item: String) -> int:
	for i in model.main_slots.size():
		if model.main_slots[i].get("item", "") == item:
			return i + 1
	return 0


## The empty main slot a stack of `item` goes to: one without a filter, else one filtered for it; 0 when neither.
## Factorio refuses a slot filtered for something else, and the filters sent don't say their quality: one for the
## normal item refuses an uncommon stack.
func _free_slot(item: String) -> int:
	var filtered := 0
	for i in model.main_slots.size():
		if model.main_slots[i].get("item", "") != "":
			continue
		var filter: String = model.main_filters.get(i + 1, "")
		if filter == "":
			return i + 1
		if filter == item and filtered == 0:
			filtered = i + 1
	return filtered


## Where Shift+click sends equipment: the open vehicle's grid, else the armour's; "" with neither.
func _equipment_target() -> String:
	var v := model.grid("veh")
	if screen.is_open() and int(v.get("w", 0)) > 0 and int(v.get("unit", 0)) == screen.unit:
		return "veh"
	if not screen.is_open() and int(model.grid("char").get("w", 0)) > 0:
		return "char"
	return ""


## Equipment is the item that places it; Factorio's own are all called "...-equipment", and any
## other is known once one sits in a grid.
func is_equipment(item: String) -> bool:
	if item.ends_with("-equipment"):
		return true
	for kind in ["char", "veh"]:
		for e in model.grid(kind).get("equipment", []):
			if str(e["name"]) == item:
				return true
	return false


## The grids show where the equipment in the cursor would go.
func _show_held_equipment(held: String) -> void:
	var grabbed := Vector2i(-1, -1)
	var size := Vector2i.ONE
	var item := held if held != "" and is_equipment(held) else ""
	if not hand.is_empty() and hand["role"] == "grid":
		grabbed = hand["cell"]
		var e := model.equipment_at(str(hand["kind"]), grabbed)
		size = Vector2i(int(e.get("w", 1)), int(e.get("h", 1)))
	elif item != "":
		size = EquipmentGrid.shape_of(item, model)
	for g in [window.armor_grid, window.vehicle_grid]:
		if g == null:
			continue
		var mine: bool = not hand.is_empty() and hand["role"] == "grid" and str(hand["kind"]) == g.kind
		g.set_held(item, size, grabbed if mine else Vector2i(-1, -1))


## Factorio's Alt+F: personal roboports on or off.
func toggle_personal_roboport() -> void:
	var g := model.grid("char")
	if int(g.get("roboport_on", -1)) < 0 or not _grid_has(g, "roboport"):
		hud_refuse("No personal roboport in the armor")
		return
	var on := int(g["roboport_on"]) == 0
	model.toggle_equipment("roboport", on)
	hud_message("Personal roboport " + ("on" if on else "off"))


## Factorio's Alt+E: the exoskeletons' movement bonus on or off.
func toggle_equipment_movement() -> void:
	var g := model.grid("char")
	if not _grid_has(g, "exoskeleton"):
		hud_refuse("No exoskeleton in the armor")
		return
	var on := not bool(g.get("movement_on", true))
	model.toggle_equipment("movement", on)
	hud_message("Exoskeleton " + ("on" if on else "off"))


static func _grid_has(g: Dictionary, part: String) -> bool:
	for e in g.get("equipment", []):
		if str(e["name"]).contains(part):
			return true
	return false


## The roboport and exoskeleton shortcuts show while the armour has them, pressed while on.
func _update_equipment_shortcuts() -> void:
	var g := model.grid("char")
	shortcuts.show_shortcut("roboport", _grid_has(g, "roboport"))
	shortcuts.show_shortcut("exoskeleton", _grid_has(g, "exoskeleton"))
	shortcuts.set_on("roboport", int(g.get("roboport_on", 0)) == 1)
	shortcuts.set_on("exoskeleton", bool(g.get("movement_on", true)))


## A slot of the open machine. Shift (Ctrl: all of that item) takes the stack into the inventory.
func _on_machine_slot(role: String, index: int, item: String, count: int, button_index: int, shift: bool, ctrl: bool) -> void:
	if button_index == MOUSE_BUTTON_MIDDLE:
		if screen.FILTERED_ROLES.has(role) and index > 0 and not screen.far():
			_toggle_open_filter(index, item)
		return
	# Remote view (Bug 8): ghost delivery requests (`insert_plan`) and bot removals (`removal_plan`).
	# Space platform hub intra-moves between `chest` and `trash` still use direct hub move/xfer when cursor isn't holding a ghost item.
	var is_hub_role := screen.proto_type() == "space-platform-hub" and (role == "chest" or role == "trash")
	# An item the character carries asks like one it doesn't, as every item in Factorio's remote view does. A stack taken
	# out of this building by hand (it is in reach then) goes back by hand.
	var held := held_item()
	var by_hand := not hand.is_empty() and not is_hub_role and screen.unit != 0 \
		and (int(hand.get("unit", 0)) == screen.unit or int(hand.get("took", 0)) == screen.unit)
	var ghost_held := held != "" and not by_hand and (hand.is_empty() or _hand_is_carried())
	var handle_remote_req := screen.is_remote_view() and index > 0 and not by_hand and (
		role == "modules"
		or (not is_hub_role)
		or ghost_held
		or (button_index == MOUSE_BUTTON_RIGHT and not shift and not ctrl and not screen.slot_insert_request(role, index).is_empty())
	)
	if handle_remote_req:
		var target := {"u": screen.unit}
		var cursor_q_v = player.get("cursor_quality") if player != null else null
		var cursor_q := str(cursor_q_v) if cursor_q_v is String and str(cursor_q_v) != "" else "normal"
		if ghost_held and not hand.is_empty():
			cursor_q = str(_hand_stack().get("quality", cursor_q))
		var has_ins_req := not screen.slot_insert_request(role, index).is_empty()
		if button_index == MOUSE_BUTTON_RIGHT and not shift and not ctrl and (role == "modules" or not ghost_held):
			if has_ins_req:
				_request_slot(target, role, index, "", "normal", 0, true, false)
			elif held != "":
				pass  # only an empty hand has the robots take something out
			elif item != "":
				_request_slot(target, role, index, "", "normal", 0, false, true)
			elif role == "modules":
				_request_slot(target, role, index, "", "normal", 0, true, false)
			return
		if ghost_held and not shift and not ctrl:
			if role == "modules" and not model.is_module(held):
				hud_refuse("Hold a module to ask for it here")
				return
			var req_n := 1 if (role == "modules" or button_index == MOUSE_BUTTON_RIGHT) else maxi(1, _stack_size_of(held))
			_request_slot(target, role, index, held, cursor_q, req_n, false, false)
			return
		if role == "modules":
			if item == "":
				hud_refuse("Hold a module to ask for it here")
			else:
				hud_refuse("Out of reach")
			return
	if shift or ctrl:
		if screen.FILTERED_ROLES.has(role) and index > 0 and item == "" and shift and not ctrl and not screen.far():
			_filter_clip(role, index, button_index, screen.unit)
		if index > 0:
			if shift and not ctrl and (button_index == MOUSE_BUTTON_LEFT or button_index == MOUSE_BUTTON_RIGHT):
				_shift_drag = {"side": "machine", "button": button_index, "visited": {"%s:%d" % [role, index]: true}}
				Slot.spreading = true
				_transfer_machine_slot(role, index, button_index)
			else:
				_transfer(role, index, {} if item == "" else {"item": item, "count": count}, button_index, ctrl, screen.unit)
		elif item != "":  # no slot data: the slot is the item's total
			var n := count if not ctrl else 1 << 30
			if button_index == MOUSE_BUTTON_RIGHT:
				n = ceili(count / 2.0)
			screen.take(role if not ctrl else "", item, n)
			_play_move_sfx(item)
		return
	if index == 0:  # no slot data: the slot is the item's total, so a click takes it
		if held_item() != "" and not hand.is_empty() and hand["role"] == "main":
			var put_item := held_item()
			screen.put(put_item, hand_count())
			_play_move_sfx(put_item)
			_drop_hand()
		elif item != "":
			screen.take(role, item, ceili(count / 2.0) if button_index == MOUSE_BUTTON_RIGHT else count)
			_play_move_sfx(item)
		return
	var stack := {} if item == "" else {"item": item, "count": count}
	_click_slot(role, index, stack, button_index, screen.unit)


func _transfer_machine_slot(role: String, index: int, button_index: int) -> void:
	if role == "modules" and screen.far():
		hud_refuse("Out of reach")
		return
	var stack := screen.stack_at(role, index)
	_transfer(role, index, stack, button_index, false, screen.unit)


func _stack_size_of(item_name: String) -> int:
	var p = _protos()
	if p != null and p.has_method("item_stack_size"):
		return int(p.item_stack_size(item_name))
	var d: Dictionary = model.pedia_data("item", item_name) if model != null else {}
	if d.has("ss"):
		return maxi(1, int(d["ss"]))
	return 50


func _shift_drag_to(s: Slot) -> void:
	if _shift_drag.is_empty():
		return
	var role := s.slot_role
	var index := s.slot_index
	if role == "" or index <= 0:
		return
	var s_in_machine := screen.is_open() and screen.is_ancestor_of(s)
	var side := "machine" if _is_machine_slot(role, screen.unit if s_in_machine else 0) else "char"
	if side != str(_shift_drag["side"]):
		return
	var key := "%s:%d" % [role, index]
	var visited: Dictionary = _shift_drag["visited"]
	if visited.has(key):
		return
	visited[key] = true
	var btn := int(_shift_drag["button"])
	if side == "char":
		_transfer_char_slot(role, index, btn)
	else:
		_transfer_machine_slot(role, index, btn)


func _end_shift_drag() -> void:
	if _shift_drag.is_empty():
		return
	_shift_drag = {}
	Slot.spreading = not _spread.is_empty()
	_auto_sort()


## Factorio's slot click: pick up, put down, swap, merge, put back, or (right click) half / one.
func _click_slot(role: String, index: int, stack: Dictionary, button_index: int, unit: int) -> void:
	var held := held_item()
	if role == "main" and stack.is_empty() and (button_index == MOUSE_BUTTON_LEFT or button_index == MOUSE_BUTTON_RIGHT) \
			and planners != null and planners.save_clipboard(index):
		return
	if held == "" or hand.is_empty():
		# An empty cursor, or one holding a quickbar item (not any stack in particular): pick up.
		if stack.is_empty():
			if held != "":
				_drop_hand()
			return
		# Right click takes the bigger half (37: 19 in the cursor, 18 stay), as in Factorio 2.1.
		var half := button_index == MOUSE_BUTTON_RIGHT and int(stack["count"]) > 1
		_pick_up(role, index, unit, str(stack["item"]), ceili(int(stack["count"]) / 2.0) if half else 0, int(stack["count"]))
		if button_index == MOUSE_BUTTON_RIGHT:
			hand["nohand"] = true
		return
	var from_role: String = hand["role"]
	var from_index := int(hand["index"])
	var from_u := int(hand.get("unit", 0))
	if from_role == role and from_index == index and (role != "trash" or from_u == unit):
		if button_index == MOUSE_BUTTON_RIGHT and int(hand["n"]) > 1:
			hand["n"] = int(hand["n"]) - 1  # one back into its own slot
			_play_put_sfx(held, role)
		elif button_index == MOUSE_BUTTON_RIGHT and int(hand["n"]) == 0 and int(stack.get("count", 0)) > 1:
			hand["n"] = int(stack["count"]) - 1
			_play_put_sfx(held, role)
		else:
			_play_put_sfx(held, role)
			_drop_hand()  # back where it came from
		return
	if not (_knows_slots(from_role, from_u) and _knows_slots(role, unit)):
		# An old mod: no moves by slot, only take and put.
		if _is_machine_slot(role, unit) and from_role == "main":
			screen.put(held, hand_count())
			_play_move_sfx(held)
		elif _is_machine_slot(from_role, from_u) and role == "main":
			screen.take(from_role, held, hand_count())
			_play_move_sfx(held)
		_drop_hand()
		return
	var u := from_u if _is_machine_slot(from_role, from_u) else unit
	var same: bool = not stack.is_empty() and str(stack["item"]) == held
	if button_index == MOUSE_BUTTON_RIGHT:
		if stack.is_empty() or same:
			_place_one(role, index, unit)
			_spread = {"button": MOUSE_BUTTON_RIGHT, "item": held, "visited": [[role, index, unit]]}
		return
	if button_index != MOUSE_BUTTON_LEFT:
		return
	var weapon_swap := weapon_slot_pick and (WEAPON_ROLES.has(from_role) or WEAPON_ROLES.has(role))
	if not stack.is_empty() and not same and not _is_machine_slot(from_role, from_u) and not hand.get("nohand", false) and not weapon_swap:
		# A different item, with the held stack's hand in the character's inventory: Factorio (2.1.23)
		# puts the held stack back in its hand slot and picks up the clicked one, so nothing moves.
		_pick_up(role, index, unit, str(stack["item"]), 0, int(stack["count"]))
		if _is_machine_slot(role, unit):
			hand["nohand"] = true
		return
	var total := hand_count()
	var took := int(hand.get("took", 0))
	var origin_left := int(_stack(from_role, from_index, from_u).get("count", 0)) - total
	model.move(from_role, from_index, role, index, int(hand["n"]), u, from_u == 0, unit == 0)
	_play_put_sfx(held, role)
	if same:
		# Onto the same item: as much as fits; the rest stays in the cursor (_check_hand).
		hand["merge"] = [role, index, unit]
		hand["before"] = int(stack["count"])
		hand["at"] = Time.get_ticks_msec()
	elif not stack.is_empty() and int(hand["n"]) == 0:
		# Swapped: the other stack is now where the cursor's came from, and in the cursor.
		hand = {"role": from_role, "index": hand["index"], "n": 0, "unit": hand["unit"], "took": unit if unit != 0 else took}
		player.hold(str(stack["item"]))
		if _is_machine_slot(from_role, from_u):
			hand["nohand"] = true
	else:
		_drop_hand()
		# (No drag from a trash slot onto the other owner's of the same number: the spread knows a slot by role and number.)
		if stack.is_empty() and not (from_role == role and from_index == index):
			_spread = {"button": MOUSE_BUTTON_LEFT, "item": held, "total": total, "origin": [from_role, from_index],
				"origin_left": maxi(origin_left, 0), "unit": u, "slots": [[role, index]], "added": [total],
				"origin_unit": from_u, "took": took, "own": []}
			if from_u == 0:
				_spread["own"].append([from_role, from_index])
			if unit == 0:
				_spread["own"].append([role, index])


## Right click with a stack held: one of it into this slot (`unit`: the open building's, 0 for the character's).
func _place_one(role: String, index: int, unit: int) -> void:
	var held := held_item()
	var from_u := int(hand.get("unit", 0))
	model.move(hand["role"], int(hand["index"]), role, index, 1,
		from_u if _is_machine_slot(hand["role"], from_u) else unit, from_u == 0, unit == 0)
	_play_put_sfx(held, role)
	if int(hand["n"]) > 1:
		hand["n"] = int(hand["n"]) - 1
	elif int(hand["n"]) == 1 or hand_count() <= 1:
		_drop_hand()


## Dragging a held stack across slots with the button still down, as in Factorio: the left button
## spreads what the cursor held at the first slot evenly over every slot crossed (what doesn't
## divide stays in the cursor), the right button puts one in each.
func _spread_to(role: String, index: int, unit: int) -> void:
	var stack := _stack(role, index, unit)
	if not stack.is_empty() and str(stack["item"]) != str(_spread["item"]):
		return
	if int(_spread["button"]) == MOUSE_BUTTON_RIGHT:
		var visited: Array = _spread["visited"]
		if visited.has([role, index, unit]) or hand.is_empty() or held_item() != str(_spread["item"]):
			return
		visited.append([role, index, unit])
		if [hand["role"], int(hand["index"])] != [role, index] or (role == "trash" and int(hand.get("unit", 0)) != unit):
			_place_one(role, index, unit)
		return
	var origin: Array = _spread["origin"]
	var res: Dictionary = _nat().ui_spread_even(int(_spread["total"]), _spread["slots"] as Array,
		_spread["added"] as Array, origin, role, index, stack.is_empty())
	if bool(res["skip"]):
		return
	if int(_spread["unit"]) == 0:
		_spread["unit"] = unit  # begun on the character's slots, now on the open building's
	var u := int(_spread["unit"])
	var own: Array = _spread["own"]  # the character's own slots among them
	if unit == 0:
		own.append([role, index])
	for mv in res["moves"] as Array:
		var m_arr: Array = mv
		model.move(str(m_arr[0]), int(m_arr[1]), str(m_arr[2]), int(m_arr[3]), int(m_arr[4]), u,
			own.has([str(m_arr[0]), int(m_arr[1])]), own.has([str(m_arr[2]), int(m_arr[3])]))
	if int(res["moved_items"]) > 0:
		_play_move_sfx(str(_spread["item"]))
	_spread["slots"] = res["slots"]
	_spread["added"] = res["added"]
	var rest := int(res["rest"])
	var back := int(res["back"])
	if rest > 0:
		# What doesn't divide evenly is held again (it went back to the slot it came from).
		hand = {"role": origin[0], "index": int(origin[1]), "n": rest if int(_spread["origin_left"]) > 0 else 0,
			"unit": int(_spread["origin_unit"]), "took": int(_spread["took"])}
		if player != null:
			player.hold(str(_spread["item"]))
	elif back > 0 or not hand.is_empty():
		_drop_hand()


## The inventory slot under the mouse (one with a role: the character's, weapon bar's or the open machine's).
func _slot_under(at: Vector2) -> Slot:
	var found: Array = []
	_collect_slots(window, found)
	_collect_slots(screen, found)
	_collect_slots(weapons, found)
	for s in found:
		if (s as Slot).get_global_rect().has_point(at):
			return s
	return null


static func _collect_slots(node: Node, out: Array) -> void:
	if node is CanvasItem and not (node as CanvasItem).is_visible_in_tree():
		return
	if node is Slot and (node as Slot).slot_role != "":
		out.append(node)
	for c in node.get_children():
		_collect_slots(c, out)


## Q with a stack held: back to the slot it came from (Factorio's clear cursor). The bridge's
## stack never left that slot, so only the cursor and the hand are emptied.
func clear_cursor() -> void:
	_spread = {}
	var held := held_item()
	var had_hand := not hand.is_empty()
	var hand_u := int(hand.get("unit", 0)) if had_hand else 0
	var is_hub_remote_hand := had_hand and hand_u > 0 and screen.is_open() and screen.proto_type() == "space-platform-hub" and screen.is_remote_view()
	if had_hand and _is_machine_slot(str(hand["role"]), hand_u) and screen.is_open() and not is_hub_remote_hand:
		# Taken from a machine: Factorio's clear cursor puts it in the character's inventory.
		var n := int(hand["n"])
		if n > 0:
			var free := _free_slot(held)
			if free > 0:
				model.move(hand["role"], int(hand["index"]), "main", free, n, int(hand["unit"]))
		else:
			model.xfer(hand["role"], int(hand["index"]), "stack", int(hand["unit"]))
	elif had_hand and weapon_slot_pick and hand.has("origin") and hand["role"] == "main":
		# Staged from guns/ammo/armor into a free main slot: Q/cancel returns it to its origin if free.
		var orig: Array = hand["origin"]
		var orig_role := str(orig[0])
		var orig_index := int(orig[1])
		var orig_stack := model.stack_at(orig_role, orig_index)
		if orig_stack.is_empty() or str(orig_stack.get("item", "")) == held:
			model.move("main", int(hand["index"]), orig_role, orig_index, int(hand["n"]))
			if orig_role == "armor" and inv_move_sfx and held != "":
				Sfx.play_utility("armor_insert")
				_drop_hand()
				return
	_drop_hand()
	if had_hand and held != "":
		_play_move_sfx(held)


## The pipette's stack: the first stack of the item in the main inventory goes in the cursor, its
## slot marked with the hand. False when there is none (with `exact`, none of that quality).
func pick_from_inventory(item: String, quality := "", exact := false) -> bool:
	var slot := 0
	var most := 0
	var of_quality := false
	for i in model.main_slots.size():
		var st: Dictionary = model.main_slots[i]
		if st.get("item", "") != item:
			continue
		# A stack of the quality asked for (the pipette's entity's) before any other, L7.
		var wanted := quality != "" and str(st.get("quality", "normal")) == quality
		if exact and not wanted:
			continue
		if (wanted and not of_quality) or (wanted == of_quality and int(st.get("count", 0)) > most):
			slot = i + 1  # 2.1.23's pipette takes a full stack: the biggest
			most = int(st["count"])
			of_quality = wanted
	if slot == 0 or player == null:
		return false
	_pick_up("main", slot, 0, item, 0)
	return true


## Q over a window with nothing held: the item of the slot under the mouse (any slot: inventory,
## recipe, filter, signal), from the inventory, or as a ghost cursor when it builds something and
## there is none. False when the mouse isn't over an item slot.
func slot_pipette() -> bool:
	var c := get_viewport().gui_get_hovered_control()
	while c != null and not c is Slot:
		c = c.get_parent() as Control
	if c == null:
		return false
	return pipette_slot(c as Slot)


## Q over this slot: its stack into the cursor (a slot of the character's), or the item's first
## stack from the inventory, or with none a ghost cursor of the item, as Factorio (one that builds
## nothing, ammo or a plate, shows no building and leaves clicks opening what is under the mouse).
func pipette_slot(s: Slot) -> bool:
	var item := s.item if s.item != "" else s.filter_item
	if item == "" or player == null or SignalKit.MORE.has(s.signal_type):
		return false
	if s.slot_role != "" and s.item != "" and not MACHINE_ROLES.has(s.slot_role):
		var stack := model.stack_at(s.slot_role, s.slot_index)
		if not stack.is_empty():
			_pick_up(s.slot_role, s.slot_index, 0, item, 0)
			return true
	if pick_from_inventory(item):
		return true
	var w = player.get("world")
	# (An item by name: not a fluid's or a virtual signal's, a recipe that makes no item of its name, or a planner.)
	if w != null and w.protos.item_ids.has(item) and (s.signal_type == "" or s.signal_type == "item") \
			and not item in ["blueprint", "blueprint-book", "deconstruction-planner", "upgrade-planner"] \
			and bool(Settings.get_value("interface", "pick_ghost_cursor")):
		hand = {}
		player.hold(item)
		hud_message("None in the inventory: builds ghosts")
		return true
	hud_refuse("You have no %s" % Kit.pretty(item))
	return true


## Alt+B made a blueprint in main slot `slot`: it goes into the hand, unless that holds something by now.
## The inventory may still have to show it there, hence "await".
func hold_new_blueprint(slot: int) -> void:
	if player == null or held_item() != "" or str(player.get("cursor_tool")) != "" \
			or not bool(Settings.get_value("interface", "new_blueprint_in_hand")):
		return
	hand = {"role": "main", "index": slot, "n": 0, "unit": 0, "await": Time.get_ticks_msec(), "count": 1}
	player.hold("blueprint")


func _pick_up(role: String, index: int, unit: int, item: String, n: int, count := 0) -> void:
	if player == null:
		return
	hand = {"role": role, "index": index, "n": n, "unit": unit}
	player.hold(item)
	if role == "armor" and inv_move_sfx:
		Sfx.play_utility("armor_remove")  # Factorio's own for armour taken off (W4), not its pick sound
	else:
		_play_pick_sfx(item)
	if stack_hand and role == "main" and player.get("cursor_quality") != null:
		# The cursor's quality is its stack's (L7): what a build from it places, and the quality of
		# the stack it refills from first.
		player.cursor_quality = str(model.stack_at("main", index).get("quality", "normal"))
	var is_hub_remote_pick := unit > 0 and screen.is_open() and screen.proto_type() == "space-platform-hub" and screen.is_remote_view() and (role == "chest" or role == "trash")
	if is_hub_remote_pick:
		# Bug 7: intra-hub move between chest and trash stays held on the hub slot (never staged in char main).
		pass
	elif _is_machine_slot(role, unit) and model.knows_slots("main") and screen.knows_slots(role):
		# I7: Factorio's cursor owns the stack it took from a chest or machine: it stays held when the
		# window closes or the character walks away, and goes back into the inventory, not the
		# chest. The bridge's character has no cursor, so the stack moves into a free inventory
		# slot now and is held from there. With the inventory full it stays in the machine, held
		# while its window is open, as before.
		var free := _free_slot(item)
		if free > 0:
			model.move(role, index, "main", free, n, unit)
			hand = {"role": "main", "index": free, "n": 0, "unit": 0, "await": Time.get_ticks_msec(),
				"count": n if n > 0 else count, "took": unit}
	elif weapon_slot_pick and WEAPON_ROLES.has(role) and model.knows_slots("main") and model.knows_slots(role):
		# P5: stage a stack picked up from guns/ammo/armor into a free main slot (remembering
		# origin for Q/cancel return); when main is full, hand stays in that role.
		var free := _free_slot(item)
		if free > 0:
			model.move(role, index, "main", free, n, unit)
			hand = {"role": "main", "index": free, "n": 0, "unit": 0, "await": Time.get_ticks_msec(),
				"count": n if n > 0 else count, "origin": [role, index]}


## _play_drop_sfx's, or with `--inv-move-sfx=off` the move sound as before.
func _play_put_sfx(item: String, role: String) -> void:
	if inv_move_sfx:
		_play_drop_sfx(item, role)
	else:
		_play_move_sfx(item)


func _play_pick_sfx(item: String) -> void:
	if not inv_move_sfx or item == "":
		return
	var sound := ItemSounds.pick_sound(item)
	Sfx.play_ui(str(sound[0]), float(sound[1]))


## W4: a held stack put down in a slot (a click, one with the right button, put back in its own slot):
## the item's drop_sound (else its move sound); into the armour slot Factorio's armor_insert instead.
## `--inv-move-sfx=off`: the move sound as before.
func _play_drop_sfx(item: String, role := "") -> void:
	if not inv_move_sfx or item == "":
		return
	if role == "armor":
		Sfx.play_utility("armor_insert")
		return
	var sound := ItemSounds.drop_sound(item)
	Sfx.play_ui(str(sound[0]), float(sound[1]))


## W4: Z dropped `item` at `at` (tiles): Factorio's drop_item, a game effect there (player_input.gd).
## (--zdrop-anim, player_input.gd) A Z drop's flight: the pick-up's played backwards, one of `item` from the
## character to the ground at `at`, `seconds` long (at least FlyingItems.SECONDS). Its id, -1 for none.
func drop_flight(item: String, at: Vector2, seconds := 0.0) -> int:
	if flying == null:
		return -1
	return flying.fly_drop(item, 1, "character", Vector3(at.x, 0.25, at.y), seconds)


func item_dropped(item: String, at: Vector2) -> void:
	if inv_move_sfx and item != "":
		Sfx.play_utility("drop_item", at)


func _play_move_sfx(item: String, empty_generic := false) -> void:
	if not inv_move_sfx:
		return
	if item == "":
		if empty_generic:
			Sfx.play_ui(ItemSounds.GENERIC, 1.0)
		return
	var sound := ItemSounds.move_sound(item)
	Sfx.play_ui(str(sound[0]), float(sound[1]))


func _drop_hand() -> void:
	hand = {}
	if player != null:
		player.hold("")
		if player.get("cursor_tool") != null:
			player.set("cursor_tool", "")


## Factorio's cursor refill (J3): the hand's stack went into an entity, so the next stack of the
## item (of the held quality first) comes into the hand from the main inventory, whole; with none
## left the cursor is emptied.
func _refill_hand(item: String) -> void:
	var quality: String = str(player.get("cursor_quality")) if player != null and player.get("cursor_quality") != null else "normal"
	var other := 0
	for i in model.main_slots.size():
		var s: Dictionary = model.main_slots[i]
		if s.get("item", "") != item:
			continue
		if str(s.get("quality", "normal")) == quality:
			hand = {"role": "main", "index": i + 1, "n": 0, "unit": 0}
			return
		if other == 0:
			other = i + 1
	if other > 0:
		hand = {"role": "main", "index": other, "n": 0, "unit": 0}
		return
	_drop_hand()


## --ui-hover: from now on the mouse is taken to be there (the motion is sent again every frame,
## so the real mouse doesn't move the tooltip or the cursor away).
func _hover() -> void:
	_hovering = true
	cursor.debug_at = _hover_at
	_push_hover()


func _follow_hover_unit() -> void:
	var world = player.get("world") if player != null else null
	var rec = world.entities.get(_hover_unit) if world != null else null
	var cam := get_viewport().get_camera_3d()
	if rec != null and cam != null:
		_hover_at = cam.unproject_position(Vector3(rec.pos.x, 0.3, rec.pos.y))
		cursor.debug_at = _hover_at


func _push_hover() -> void:
	var motion := InputEventMouseMotion.new()
	motion.position = _hover_at
	motion.global_position = _hover_at
	get_viewport().push_input(motion)


## --ui-press: the named button (or slot, or a grid's first slot) is pressed as a click would.
func _debug_press(target: String) -> void:
	var n := get_tree().root.find_child(target, true, false)
	if n is GridContainer and n.get_child_count() > 0:
		n = n.get_child(0)
	if n is Slot:
		(n as Slot).clicked.emit(MOUSE_BUTTON_LEFT, false)
	elif n is BaseButton:
		(n as BaseButton).pressed.emit()


## --ui-hold: picks up the first stack of an item, like a click on it.
func _debug_hold(item: String) -> void:
	for i in model.main_slots.size():
		if model.main_slots[i].get("item", "") == item:
			_pick_up("main", i + 1, 0, item, 0)
			return
	if player != null:
		player.hold(item)


## Sample data in the shape of the mod's `rdet` (see ui_model.gd), for the mock's hand recipes.
## Lets the crafting tabs, ingredient tooltips and red "can't craft" slots be seen and tested
## without the mod's data.
func _load_sample() -> void:
	model.set_recipe_details([
		{"name": "wooden-chest", "group": "logistics", "subgroup": "storage", "order": "a", "energy": 0.5, "ingredients": [["wood", 2]], "products": [["wooden-chest", 1]]},
		{"name": "iron-chest", "group": "logistics", "subgroup": "storage", "order": "b", "energy": 0.5, "ingredients": [["iron-plate", 8]], "products": [["iron-chest", 1]]},
		{"name": "transport-belt", "group": "logistics", "subgroup": "belt", "order": "a", "energy": 0.5, "ingredients": [["iron-gear-wheel", 1], ["iron-plate", 1]], "products": [["transport-belt", 2]]},
		{"name": "burner-mining-drill", "group": "production", "subgroup": "extraction-machine", "order": "a", "energy": 2.0, "ingredients": [["iron-gear-wheel", 3], ["stone-furnace", 1], ["iron-plate", 3]], "products": [["burner-mining-drill", 1]]},
		{"name": "stone-furnace", "group": "production", "subgroup": "smelting-machine", "order": "a", "energy": 0.5, "ingredients": [["stone", 5]], "products": [["stone-furnace", 1]]},
		{"name": "iron-gear-wheel", "group": "intermediate-products", "subgroup": "intermediate-product", "order": "a", "energy": 0.5, "ingredients": [["iron-plate", 2]], "products": [["iron-gear-wheel", 1]]},
		{"name": "copper-cable", "group": "intermediate-products", "subgroup": "intermediate-product", "order": "b", "energy": 0.5, "ingredients": [["copper-plate", 1]], "products": [["copper-cable", 2]]},
	], ["logistics", "production", "intermediate-products", "combat"])
	var pins := ["transport-belt", "inserter", "wooden-chest", "stone-furnace", "burner-mining-drill", "small-electric-pole", "", "", "", "iron-plate"]
	for i in pins.size():
		if pins[i] != "":
			model.pin(i, pins[i])


func _on_graphics_list() -> void:
	if is_inside_tree():
		shortcuts.update_mods()  # (the mods' own words are found by now too)
		shortcuts.refresh_mod_icons()
		_redraw_all(self)


static func _refresh_icons(node: Node) -> void:
	if node is CanvasItem:
		(node as CanvasItem).queue_redraw()
	if node is TextureRect and node.has_meta(Kit.ICON_META):
		var iname := str(node.get_meta(Kit.ICON_META, ""))
		if iname != "":
			Kit.icon_into(node as TextureRect, iname)
	elif node is Button and node.has_meta("group"):
		var grp := str(node.get_meta("group", ""))
		if grp != "":
			var gtex := GuiAssets.group_icon(grp)
			if gtex != null:
				(node as Button).icon = gtex
	for child in node.get_children():
		_refresh_icons(child)


static func _redraw_all(node: Node) -> void:
	if node is CanvasItem:
		(node as CanvasItem).queue_redraw()
	for child in node.get_children():
		_redraw_all(child)

