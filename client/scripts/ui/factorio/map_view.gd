extends Control
## Factorio's map view (M): the charted map over the whole window, north up, with the character's
## arrow, the map tags (icon and name) and the layers of Factorio's map view settings (electric and
## logistic networks, turret coverage, train stop names, worker robots, rail signals, recipe icons;
## map_layers.gd), switched in a panel at the top right like Factorio's. The game keeps running
## underneath; the quickbar and other windows stay on top, as in Factorio.
##
##   drag (left or middle) or WASD / arrows: move the map (Shift: faster); the map stops following
##       the character until it is opened again
##   wheel: zoom about the mouse, in steps of √2 between 1/4 and 8 GUI pixels per tile; zooming in
##       past the closest zoom goes into the world there (Factorio 2.0's remote view: zoom_to_world)
##   right click or double click: create a tag there; right click on a tag: edit or delete it
##   left drag on a tag: move it (M5, Factorio's move-tag)
##   Down / Up: the next / previous surface; Alt+Left / Alt+Right or the mouse's back / forward buttons:
##       back and forward through the places the map jumped to (M6)
##   the title bar's Search (Ctrl+F): recipe production, resources, tags and train stops, highlighted (M4)
##   Alt+right click: Factorio's pin there, or its pin taken away (pins_hud.gd, QOL M3)
##   M or Esc: close (Esc closes the tag dialog first)
##   with a blueprint, the clipboard, something that builds or a planner in the hand: left click and drag build and mark
##       there, as in the 3D remote view (map_planner.gd)
##
## Factorio's surface switcher sits at the top left: a button per planet and space platform the
## mod lists (`surfs`); the map then shows that surface's charts and tags, centred on a planet's
## cargo landing pad (H23; the mod answers `lpad`) or a platform's hub. Closing the map goes back to
## the character's surface, as Factorio does.
##
## Charts for what is visible are asked for through map_cache.gd, which spaces the requests out.
##
## A resource patch under the mouse is outlined in white and the entity info panel shows its total, an
## infinite resource's combined yield (L6, as Factorio's map view: ResourceEntityPrototype's
## resource_patch_search_radius groups the patch): asked of the bridge (`rpatch`) once the mouse rests on a
## tile outside the patch shown. --map-resource-info=off: none.

const Kit := preload("res://scripts/ui/factorio/kit.gd")
const PlayerGps := preload("res://scripts/ui/factorio/player_gps.gd")
const MapCache := preload("res://scripts/ui/factorio/map_cache.gd")
const MapTagDialog := preload("res://scripts/ui/factorio/map_tag_dialog.gd")
const MapLayers := preload("res://scripts/ui/factorio/map_layers.gd")
const UiSettings := preload("res://scripts/ui/ui_settings.gd")
const GuiAssets := preload("res://scripts/ui/factorio/gui_assets.gd")
const SpacePanels := preload("res://scripts/ui/factorio/space_panels.gd")
const PlatformWindows := preload("res://scripts/ui/factorio/platform_windows.gd")
const LogicKit := preload("res://scripts/ui/factorio/logic_kit.gd")
const LocaleNames := preload("res://scripts/world/locale_names.gd")
const MenuKit := preload("res://scripts/menu/menu_kit.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const Switches := preload("res://scripts/switches.gd")
const ActionSounds := preload("res://scripts/player/action_sounds.gd")
const MapSearch := preload("res://scripts/ui/factorio/map_search.gd")
const MapHistory := preload("res://scripts/ui/factorio/map_history.gd")
const ZoomChargeBar := preload("res://scripts/ui/factorio/zoom_charge_bar.gd")
const MapPlanner := preload("res://scripts/ui/factorio/map_planner.gd")

## M5: a tag dragged with the left button moves it (Factorio's move-tag; `tag_move`). --move-tag=off: a drag
## that starts on a tag moves the map, as before.
static var move_tag_on := Switches.on("--move-tag")
## M6: Factorio's next / previous surface keys (Down / Up) and the title bar's back and forward (Alt+Left /
## Alt+Right, mouse buttons 4 / 5) through the places the map jumped to (map_history.gd). --remote-browse=off:
## neither, the arrows greyed, as before.
static var browse_on := Switches.on("--remote-browse")

## The Surfaces panel's list (GUI pixels), as Factorio's.
const SURFACES_WIDTH := 238

## Screen (GUI) pixels per tile.
const MIN_ZOOM := 0.25
const MAX_ZOOM := 8.0
const DEFAULT_ZOOM := 2.0
const ZOOM_STEP := 1.4142135
## Scrolling in past MAX_ZOOM fills an orange bar before entering 3D view.
## (zoom_charge_bar.gd, shared with the 3D view's bar to the map, --zoom-out-map)
const ENTER_3D_SCROLLS := ZoomChargeBar.SCROLLS
## Seconds between asking again for the same area.
const REFRESH := 6.0
## L6: how long the mouse rests on a tile before its resource patch is asked for, and the outline's colour and width.
const PATCH_REST := 0.12
const PATCH_OUTLINE := Color(1, 1, 1, 0.95)
static var patch_info := Switches.on("--map-resource-info")
static var resource_labels := Switches.on("--map-resource-labels")
## The most chunks asked for at once around the middle of the view (the mod sends 240 a second).
const MAX_CHUNKS := 96
## Screen pixels a second WASD moves the map.
const PAN_SPEED := 700.0
## How far the layers (map_layers.gd) are drawn past the window's edges, and so how far the map
## moves before they are drawn again: while panning, not every frame.
const LAYERS_SHIFT_PX := 128.0

## Zoomed in past MAX_ZOOM at this point (tiles): factorio_ui.gd shows the world there.
signal zoom_to_world(at: Vector2)
## The "Space map" button under the surface switcher (Space Age).
signal space_map_requested
## A surface was picked in the Surfaces panel (its index; 0 the character's).
signal surface_chosen(si: int)
## Factorio's place-ping (Ctrl+Alt+click, `in_chat` false) or place-in-chat (Shift+click while the
## chat is open, `in_chat` true) at a position (tiles): factorio_ui.gd posts or writes its gps tag.
signal gps_placed(at: Vector2, in_chat: bool)

var cache: MapCache
var model
## PlayerInput (optional; falls back to parent.player): used for Shift+wheel clipboard/book cycling.
var player: Node = null:
	set(p):
		player = p
		if p != null and "map_plan" in p:
			p.set("map_plan", planner)
## Building and marking on the map with what is held.
var planner := MapPlanner.new(self)
## Returns [position (tiles), heading (radians clockwise from north)] of the character.
var character: Callable
## Returns whether the chat's line is open (factorio_ui.gd), for place-in-chat's Shift+click.
var chat_open: Callable = Callable()
## Shift / Ctrl+left click with a locomotive's window open (schedule_dialogs.gd: Factorio's add-station and
## add-temporary-station): schedule_click(event, tiles, radius in tiles) is true when it took the click.
var schedule_click: Callable = Callable()
## Alt+right click: (at: Vector2 tiles) -> bool, Factorio's pin there (pins_hud.gd map_pin, QOL M3).
var pin_click: Callable = Callable()
var dialog := MapTagDialog.new()
var layers := MapLayers.new()
## The map view settings: an icon button per layer (named by its option, "map-show_tags").
var panel := PanelContainer.new()
## The surface switcher (top left): a button per surface in model.map_surfaces.
var surfaces_panel := PanelContainer.new()
## platform_windows.gd: deleting a platform from its row, and the platforms being deleted.
var platform_windows: Control = null
## platform_panel.gd (the force's platforms, `plat`), for the planet icons on platform rows.
var platforms: Control = null
## The space map is open: its row is the chosen one (set_space_open).
var space_open := false
var _surface_box := VBoxContainer.new()
## The "Space map" row, outside the scrolled list so it stays in view.
var _space_box := VBoxContainer.new()
var _surface_scroll: ScrollContainer
var _fit_key := ""
var settings = UiSettings.shared()

## Tiles in the middle of the window, and GUI pixels per tile (times Kit.scale on screen).
var centre := Vector2.ZERO
var zoom := DEFAULT_ZOOM
## The view follows the character until it is moved.
var following := true

var _hint := Label.new()
var _dragging := false
## The title bar's Search (Factorio's "Search the map"): the map's tags by name, a click looks at one.
var search_panel := PanelContainer.new()
var search_field := LineEdit.new()
var _search_list := VBoxContainer.new()
## M4: what the search found (map_search.gd), highlighted on the map; and how many highlights the last draw showed (tests).
var search := MapSearch.new()
var search_drawn := 0
var _search_wait := 0
## M5: the tag the left button went down on, and whether it is being dragged (its place follows the mouse).
var _drag_tag := {}
var _drag_moving := false
var _drag_from := Vector2.ZERO  # where it was (put back if the drag is dropped)
var _drag_grab := Vector2.ZERO  # the tag's place from the mouse where it was taken (tiles)
## M6: the places the map jumped to, for back and forward.
var history := MapHistory.new()
var _browsing := false
var _open_pending := false
var _press_at := Vector2.INF  # where the left button went down (a click on a tag edits it)
var _tag_at := Vector2.ZERO  # where the dialog's new tag goes (tiles)
var _tag_editing := -1  # id of the tag being edited
## A left click on a building, train or vehicle opens its window, as in Factorio's remote view: factorio_ui.gd opens
## it (the mod's open checks the radar and roboport coverage). `proto_name` names a prototype id for the hover tooltip.
signal entity_picked(unit: int, proto_id: int, fixed: Vector2i)
## A left click on empty map space (no train or train stop hit).
signal empty_clicked
var proto_name: Callable = Callable()
var _click_q := -1
var _hover_q := -1
var _pick_tile := Vector2i(1 << 30, 1 << 30)
var _pick_since := 0
var _hover_name := ""
## O3: Factorio draws the planned path of the train whose window is open, and hovering a train stop
## the paths of the trains heading there (FFF-403): `open_train` (set by factorio_ui.gd) returns the
## train id of the open locomotive's window, 0 none; the hovered stop's unit (0 none) and place.
## `--train-paths=off` draws none.
static var train_paths_on := Switches.value("--train-paths", "on") != "off"
var open_train: Callable = Callable()
var hover_stop := 0
var _hover_stop_at := Vector2i.ZERO
var _hover_train_cars := PackedInt32Array()
var _hover_train_at := Vector2i.ZERO
var _path_train := 0
var _path_stop := 0
## How many train paths the last draw showed (tests).
var paths_drawn := 0
var _tip: PanelContainer = null
var _tip_icon: TextureRect = null
var _tip_label: Label = null
var resource_labels_drawn := 0
var _unghost := {}  # unghost request id -> [the place right-clicked (tiles), its surface]
var _me := [Vector2.ZERO, 0.0]
## How many other players the last draw showed (tests).
var others_drawn := 0
## How many player name labels (others + local player) the last draw showed (tests).
var player_names_drawn := 0
## How many artillery flares the last draw marked (tests).
var flares_drawn := 0
var _redraw := true
var _layers_now := true  # opened: the layers drawn at once, around the view
## The landing pad asked for on switching to a planet (its ask's id; -1 none, or the view was moved).
var _pad_q := -1
## L6: the tile under the mouse and since when (msec), and the shown patch's outline as segment pairs (tiles).
var _hover_tile := Vector2i(1 << 30, 1 << 30)
var _hover_since := 0
var _patch_edges := PackedVector2Array()
## The alert bar (alerts.gd), set by factorio_ui.gd: its alerts are drawn on the map.
var alerts = null:
	set(a):
		alerts = a
		if a != null and not a.shown_changed.is_connected(_queue_alerts):
			a.shown_changed.connect(_queue_alerts)
## The alerts drawn last, [[kind, screen point, side], ...] (tests).
var alerts_placed: Array = []
var _blink_was := false
var _enter_3d_panel: ZoomChargeBar = null
var _enter_3d_bar: ProgressBar = null


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	focus_mode = Control.FOCUS_NONE
	visible = false
	layers.model = model
	# Panning draws the layers again only every LAYERS_SHIFT_PX (they move with the map meanwhile).
	layers.shift_px = LAYERS_SHIFT_PX
	add_child(layers)
	add_child(planner)
	_build_panel()
	_build_surfaces()
	model.map_surfaces_changed.connect(_on_surfaces_changed)
	model.unghost_answered.connect(_on_unghost)
	settings.changed.connect(func(key: String) -> void:
		if key.begins_with("map/"):
			_redraw = true)
	_hint.text = "Drag or WASD: move · Wheel: zoom · Right click: add or edit a tag · M or Esc: close"
	_hint.theme_type_variation = "FSmallLabel"
	_hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_hint.anchor_left = 1.0
	_hint.anchor_right = 1.0
	_hint.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	_hint.offset_right = -Kit.px(12)
	_hint.offset_top = Kit.px(8)
	_hint.add_theme_font_size_override("font_size", Kit.px(13))
	_hint.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_hint.visible = false  # Factorio's remote view has no such line: the help says it
	add_child(_hint)
	_build_search()
	add_child(dialog)
	dialog.confirmed.connect(_on_tag_confirmed)
	dialog.deleted.connect(_on_tag_deleted)
	cache.updated.connect(func() -> void: _redraw = true)
	model.map_resources_changed.connect(func() -> void: _redraw = true)
	model.tags_changed.connect(func() -> void:
		_redraw = true
		_tags_changed_for_search())
	model.map_search_answered.connect(_on_search_answer)
	model.others_moved.connect(func() -> void: _redraw = true)
	model.flares_changed.connect(func() -> void: _redraw = true)
	model.map_trains_changed.connect(func() -> void: _redraw = true)
	model.train_paths_changed.connect(func() -> void: _redraw = true)
	model.territories_changed.connect(func() -> void: _redraw = true)
	model.roboports_changed.connect(func() -> void: _redraw = true)
	model.landing_pad_found.connect(_on_landing_pad)
	model.picked.connect(_on_picked)
	_tip = PanelContainer.new()
	_tip.name = "EntityTip"
	_tip.theme_type_variation = "FTooltip"
	_tip.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_tip.visible = false
	var tip_row := HBoxContainer.new()
	tip_row.add_theme_constant_override("separation", Kit.px(6))
	_tip_icon = TextureRect.new()
	_tip_icon.custom_minimum_size = Kit.pxv(20, 20)
	_tip_icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_tip_icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_tip_icon.visible = false
	_tip_label = Kit.label("")
	tip_row.add_child(_tip_icon)
	tip_row.add_child(_tip_label)
	_tip.add_child(tip_row)
	add_child(_tip)
	_build_enter_3d_bar()
	model.map_patch_changed.connect(func() -> void:
		_patch_edges = outline_edges(model.map_patch.get("o", []))
		_redraw = true)
	mouse_exited.connect(func() -> void:
		model.clear_patch()
		_clear_hover()
		hover_stop = 0)


## The alert bar changed: draw its alerts again.
func _queue_alerts() -> void:
	_redraw = true


func is_open() -> bool:
	return visible


func open(on: bool, keep_surface := false) -> void:
	if on == visible:
		return
	if not on and browse_on:
		history.update(place())  # where the view was left, for back
	visible = on
	planner.cancel()
	dialog.close()
	search_panel.visible = false
	search.clear()
	_dragging = false
	_end_tag_drag(false)
	if on:
		following = true
		_me = _character()
		centre = _me[0]
		_redraw = true
		_layers_now = true
		if browse_on:
			# Where it opened is a place for back, unless it opened to jump somewhere at once (an alert, back
			# from the 3D remote view): then only that is.
			_open_pending = true
			_push_open_place.call_deferred()
	elif not keep_surface and model.map_si != 0:
		model.set_map_surface(0)  # back to the character's surface, as in Factorio
	if not on:
		model.clear_patch()
		hover_stop = 0
		_forget_asks()
	_reset_enter_3d()


## The map closed or shows another surface: answers still out to a click are for what was there.
func _forget_asks() -> void:
	_click_q = -1
	_unghost.clear()
	_clear_hover()


## Another world was loaded: the last one's places for back and forward, asks still out and shown
## patch and hover go.
func new_world() -> void:
	history = MapHistory.new()
	_open_pending = false
	_end_tag_drag(false)
	dialog.close()
	planner.new_world()
	_pad_q = -1
	_click_q = -1
	_unghost.clear()
	model.clear_patch()
	_patch_edges = PackedVector2Array()
	_hover_train_cars = PackedInt32Array()
	_clear_hover()
	hover_stop = 0
	following = model.map_si == 0
	_redraw = true
	_layers_now = true


func _build_enter_3d_bar() -> void:
	_enter_3d_panel = ZoomChargeBar.new()
	_enter_3d_panel.build("Scroll to enter 3D view", "Enter3DBarPanel", "Enter3DBar")
	_enter_3d_bar = _enter_3d_panel.bar
	add_child(_enter_3d_panel)


func _reset_enter_3d() -> void:
	if _enter_3d_panel != null:
		_enter_3d_panel.reset()


static func map_auto_swap_enabled() -> bool:
	if Switches.has("--map-auto-swap=on"):
		return true
	if Switches.has("--map-auto-swap=off"):
		return false
	return bool(Settings.get_value("camera", "map_auto_swap"))


## Screen pixels per tile.
func scale_now() -> float:
	return zoom * Kit.scale


func screen_to_tiles(p: Vector2) -> Vector2:
	return centre + (p - size / 2.0) / scale_now()


func tiles_to_screen(t: Vector2) -> Vector2:
	return size / 2.0 + (t - centre) * scale_now()


func can_enter_3d_at(tile: Vector2) -> bool:
	if model == null:
		return true
	var chunk := Vector2i(floori(tile.x / 32.0), floori(tile.y / 32.0))
	return model.chunk_covered(chunk, _me[0])


## Zooms by `factor`, keeping the point under `at` (screen) where it is. M8: with Settings → Interface →
## "Zoom towards the cursor where possible" off, about the middle instead, as Factorio 2.1.13's setting
## does (`--zoom-to-cursor=off` leaves the map about the mouse, as before).
func zoom_by(factor: float, at: Vector2) -> void:
	if not bool(Settings.get_value("interface", "zoom_to_cursor")) and not Switches.has("--zoom-to-cursor=off"):
		at = size / 2.0
	var before := screen_to_tiles(at)
	if factor > 1.0 and zoom >= MAX_ZOOM - 0.001:
		if not can_enter_3d_at(before):
			_reset_enter_3d()
			return
		# On another surface the mod streams that surface's world for the remote view (`view`).
		if map_auto_swap_enabled():
			_reset_enter_3d()
			zoom_to_world.emit(before)
			return
		if _enter_3d_panel == null or _enter_3d_panel.add_scroll():
			_reset_enter_3d()
			zoom_to_world.emit(before)
		return
	if factor < 1.0 and _enter_3d_panel != null and _enter_3d_panel.charge > 0.0:
		_reset_enter_3d()
	zoom = clampf(zoom * factor, MIN_ZOOM, MAX_ZOOM)
	if absf(zoom - 1.0) < 0.01:
		zoom = 1.0
	centre += before - screen_to_tiles(at)
	_pad_q = -1
	_redraw = true


func _character() -> Array:
	return character.call() if character.is_valid() else [Vector2.ZERO, 0.0]


func _process(delta: float) -> void:
	if not visible:
		return
	var me := _character()
	if me[0] != _me[0] or me[1] != _me[1]:
		_me = me
		_redraw = true
	if following and model.map_si == 0:
		centre = _me[0]
	var pan := _pan_input()
	if pan != Vector2.ZERO:
		var speed := PAN_SPEED * Kit.scale * (3.0 if Input.is_key_pressed(KEY_SHIFT) else 1.0)
		centre += pan * speed * delta / scale_now()
		following = false
		_pad_q = -1
		_redraw = true
	var scale := scale_now()
	var half := size / 2.0 / scale
	var chunks := MapCache.chunks_of(Rect2(centre - half, half * 2.0))
	# Beyond MAX_CHUNKS across, only the middle is asked for; the rest shows what was seen before.
	var middle := chunks.get_center()
	var cap := Vector2i(mini(chunks.size.x, MAX_CHUNKS), mini(chunks.size.y, MAX_CHUNKS))
	chunks = Rect2i(middle - cap / 2, cap)
	if Bridge.world_ready:
		cache.want(chunks, MapCache.resolution_for(scale), REFRESH)
		model.ask_map_trains()
		model.ask_roboports(model.shown_surface())
	_ask_train_paths()
	cache.flush()
	planner.update(delta)
	_hover_patch()
	_hover_entity()
	_update_hover_tip()
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST if scale >= 0.5 else CanvasItem.TEXTURE_FILTER_LINEAR
	if _alerts_blinked():
		_redraw = true
	if _redraw or not model.live_pings(model.shown_surface()).is_empty():
		_redraw = false
		queue_redraw()
	# The layers draw again only what changed: their own data, or the view moved or zoomed.
	layers.character_at = _me[0]
	layers.artillery_held = _remote_held()
	if _layers_now:
		_layers_now = false
		layers.redraw(centre, scale)
	else:
		layers.follow(centre, scale, false)


## O3: the open locomotive's train path and the hovered stop's incoming trains' paths, asked for
## while shown; drawn again when what is shown changes.
func _ask_train_paths() -> void:
	var train := 0
	var stop := 0
	if train_paths_on:
		train = int(open_train.call()) if open_train.is_valid() else 0
		stop = hover_stop
	if train != _path_train or stop != _path_stop:
		_path_train = train
		_path_stop = stop
		_redraw = true
	if train > 0:
		model.ask_train_path(train)
	if stop > 0:
		model.ask_stop_paths(stop, _hover_stop_at)


## L6: the resource patch under the mouse, asked for once it rests on a tile outside the one shown.
## The pick radius, in tiles: a few screen pixels, so a building is easy to hit when zoomed out.
func pick_radius() -> float:
	return maxf(0.1, Kit.px(10) / scale_now())


## The building under the mouse once it rests on a new tile: its name in a tooltip (Factorio's hover on the map).
func _hover_entity() -> void:
	if not Bridge.world_ready:
		return
	var mouse := get_local_mouse_position()
	if _dragging or planner.pressing != MOUSE_BUTTON_NONE or dialog.is_open() or not Rect2(Vector2.ZERO, size).has_point(mouse) \
			or get_viewport().gui_get_hovered_control() != self:
		_clear_hover()
		hover_stop = 0
		return
	var t := screen_to_tiles(mouse)
	# The hovered stop stays while the mouse is over its 2x2 (moving tile to tile asks again).
	if hover_stop > 0 and t.distance_to(Vector2(_hover_stop_at) / 256.0) > 1.5:
		hover_stop = 0
	if _hover_train_cars.size() >= 5 and t.distance_to(Vector2(_hover_train_at) / 256.0) > maxf(4.0, pick_radius() * 1.5):
		_hover_train_cars.clear()
		_redraw = true
	var tile := Vector2i(floori(t.x), floori(t.y))
	var now := Time.get_ticks_msec()
	if tile != _pick_tile:
		_pick_tile = tile
		_pick_since = now
		_clear_hover()
		return
	if _hover_q < 0 and _hover_name == "" and now - _pick_since >= int(PATCH_REST * 1000.0):
		_hover_q = model.pick(t, pick_radius(), true)
	if _tip.visible:
		_position_tip(mouse)


func _clear_hover() -> void:
	_hover_q = -1
	_hover_name = ""
	if not _hover_train_cars.is_empty():
		_hover_train_cars.clear()
		_redraw = true


func _position_tip(mouse: Vector2) -> void:
	if _tip == null:
		return
	var target := mouse + Kit.pxv(14, 18)
	var tip_sz := _tip.get_combined_minimum_size()
	if size.x > 0.0 and size.y > 0.0:
		target.x = minf(target.x, maxf(0.0, size.x - tip_sz.x - Kit.px(4)))
		target.y = minf(target.y, maxf(0.0, size.y - tip_sz.y - Kit.px(4)))
	_tip.position = target


func _hovered_resource_patch(tile: Vector2i) -> Dictionary:
	if model == null:
		return {}
	if model.patch_has(model.map_patch, tile):
		return model.map_patch
	var cell := Vector2i(floori(float(tile.x) / 8.0), floori(float(tile.y) / 8.0))
	var patches: Array = model.get_map_resource_patches()
	for patch_v in patches:
		var patch: Dictionary = patch_v
		var pcells_v: Variant = patch.get("cells")
		if pcells_v is Array:
			var pcells: Array = pcells_v
			for pc_v in pcells:
				if pc_v is Vector2i and (pc_v as Vector2i) == cell:
					return patch
		else:
			var at: Vector2 = patch.get("at", Vector2.ZERO)
			if at.distance_to(Vector2(tile) + Vector2(0.5, 0.5)) <= 6.0:
				return patch
	return {}


func _update_hover_tip() -> void:
	if _tip == null:
		return
	var mouse := get_local_mouse_position()
	if _dragging or planner.pressing != MOUSE_BUTTON_NONE or dialog.is_open() or not Rect2(Vector2.ZERO, size).has_point(mouse) \
			or get_viewport().gui_get_hovered_control() != self:
		_tip.visible = false
		return
	update_hover_tip_at(mouse)


func update_hover_tip_at(mouse: Vector2) -> void:
	if _tip == null:
		return
	if _hover_name != "" and _hover_name != "-":
		_tip_icon.visible = false
		_tip_label.text = _hover_name
		_tip.visible = true
		_position_tip(mouse)
		return
	if patch_info:
		var t := screen_to_tiles(mouse)
		var tile := Vector2i(floori(t.x), floori(t.y))
		var rp := _hovered_resource_patch(tile)
		if not rp.is_empty():
			var rname := str(rp.get("n", ""))
			var disp := Kit.entity_name(rname)
			_tip_icon.texture = Kit.item_icon(rname)
			_tip_icon.visible = _tip_icon.texture != null
			if rp.has("y"):
				_tip_label.text = "%s\nCombined yield: %d%%" % [disp, int(rp["y"])]
			else:
				var amt := int(rp.get("a", 0))
				var exact := _format_thousands(amt)
				var short_txt := Kit.count_text(amt)
				if amt >= 1000:
					_tip_label.text = "%s\n%s (%s)" % [disp, short_txt, exact]
				else:
					_tip_label.text = "%s\n%s" % [disp, exact]
			_tip.visible = true
			_position_tip(mouse)
			return
	_tip.visible = false


func _draw_resource_labels(area: Rect2, scale: float, font: Font) -> int:
	var patches: Array = model.get_map_resource_patches()
	if patches.is_empty():
		return 0
	var icon_sz := clampf(scale * 2.5, float(Kit.px(14)), float(Kit.px(24)))
	var fsz := clampi(int(roundf(icon_sz * 0.68)), Kit.px(11), Kit.px(16))
	var pad := float(Kit.px(4))
	var gap := float(Kit.px(3))
	var drawn := 0
	var grown := area.grow(float(Kit.px(140)))
	for patch_v in patches:
		var patch: Dictionary = patch_v
		var at: Vector2 = patch.get("at", Vector2.ZERO)
		var p := tiles_to_screen(at)
		if not grown.has_point(p):
			continue
		var rname := str(patch.get("n", ""))
		var txt := format_resource_amount(patch)
		var tex := Kit.item_icon(rname)
		var text_sz := font.get_string_size(txt, HORIZONTAL_ALIGNMENT_LEFT, -1, fsz) if font != null else Vector2.ZERO
		var total_w := icon_sz + (gap + text_sz.x if text_sz.x > 0.0 else 0.0)
		var total_h := maxf(icon_sz, text_sz.y)
		var box := Rect2(p - Vector2(total_w / 2.0 + pad, total_h / 2.0 + pad * 0.5),
			Vector2(total_w + pad * 2.0, total_h + pad))
		draw_rect(box, Color(0.06, 0.06, 0.06, 0.65), true)
		var ix := box.position.x + pad
		var iy := p.y - icon_sz / 2.0
		if tex != null:
			draw_texture_rect(tex, Rect2(Vector2(ix, iy), Vector2(icon_sz, icon_sz)), false)
		if font != null and txt != "":
			var tpos := Vector2(ix + icon_sz + gap, p.y + fsz * 0.35)
			draw_string_outline(font, tpos, txt, HORIZONTAL_ALIGNMENT_LEFT, -1, fsz, maxi(2, fsz / 5), Color(0, 0, 0, 0.95))
			draw_string(font, tpos, txt, HORIZONTAL_ALIGNMENT_LEFT, -1, fsz, Color(0.98, 0.96, 0.90))
		drawn += 1
	return drawn


static func _format_thousands(n: int) -> String:
	var digits := str(absi(n))
	var out := ""
	while digits.length() > 3:
		out = "," + digits.substr(digits.length() - 3) + out
		digits = digits.substr(0, digits.length() - 3)
	return ("-" if n < 0 else "") + digits + out


static func format_resource_amount(patch: Dictionary) -> String:
	if patch.has("y"):
		return "%d%%" % int(patch["y"])
	return Kit.count_text(int(patch.get("a", 0)))


func _on_picked(q: int, unit: int, proto_id: int, _fixed: Vector2i) -> void:
	if q == _click_q:
		_click_q = -1
		if is_open():
			if unit > 0:
				entity_picked.emit(unit, proto_id, _fixed)
			else:
				empty_clicked.emit()
	elif q == _hover_q:
		_hover_q = -1
		if unit > 0 and proto_name.is_valid() and is_open():
			var proto := str(proto_name.call(proto_id))
			_hover_name = Kit.entity_name(proto)
			hover_stop = unit if proto == "train-stop" else 0
			_hover_stop_at = _fixed
			if model != null and not model.last_pick_cars.is_empty():
				_hover_train_cars = model.last_pick_cars.duplicate()
				_hover_train_at = _fixed
			else:
				_hover_train_cars.clear()
			_redraw = true
			_tip_label.text = _hover_name
			_tip.visible = _hover_name != ""
			_tip.position = get_local_mouse_position() + Kit.pxv(14, 18)
		else:
			hover_stop = 0
			if not _hover_train_cars.is_empty():
				_hover_train_cars.clear()
				_redraw = true
			_hover_name = "-"  # nothing there: not asked again on this tile


func _hover_patch() -> void:
	if not patch_info or not Bridge.world_ready:
		return
	var mouse := get_local_mouse_position()
	if _dragging or dialog.is_open() or not Rect2(Vector2.ZERO, size).has_point(mouse):
		return
	var t := screen_to_tiles(mouse)
	var tile := Vector2i(floori(t.x), floori(t.y))
	var now := Time.get_ticks_msec()
	if tile != _hover_tile:
		_hover_tile = tile
		_hover_since = now
		return
	if now - _hover_since < int(PATCH_REST * 1000.0) or model.patch_has(model.map_patch, tile):
		return
	model.ask_patch(tile)


## A patch's tiles (rows [y, x, length, ...]) as the segments round them, in pairs (tiles): each run's ends,
## and its top and bottom where the row above or below doesn't cover it.
static func outline_edges(rows: Array) -> PackedVector2Array:
	var spans := {}
	for row in rows:
		if not (row is Array) or row.size() < 3:
			continue
		var list: Array = []
		for i in range(1, row.size() - 1, 2):
			list.append(Vector2i(int(row[i]), int(row[i]) + int(row[i + 1])))
		spans[int(row[0])] = list
	var out := PackedVector2Array()
	for y in spans:
		for run: Vector2i in spans[y]:
			out.append_array([Vector2(run.x, y), Vector2(run.x, y + 1), Vector2(run.y, y), Vector2(run.y, y + 1)])
			for side in [[y, spans.get(y - 1, [])], [y + 1, spans.get(y + 1, [])]]:
				for piece: Vector2i in _uncovered(run, side[1]):
					out.append_array([Vector2(piece.x, side[0]), Vector2(piece.y, side[0])])
	return out


## The parts of `run` (x from, x to) that none of `others` covers.
static func _uncovered(run: Vector2i, others: Array) -> Array:
	var pieces: Array = [run]
	for o: Vector2i in others:
		var next: Array = []
		for p: Vector2i in pieces:
			if o.y <= p.x or o.x >= p.y:
				next.append(p)
				continue
			if o.x > p.x:
				next.append(Vector2i(p.x, o.x))
			if o.y < p.y:
				next.append(Vector2i(o.y, p.y))
		pieces = next
	return pieces


## The movement keys (WASD and the arrows unless rebound, as the help says), unless the tag dialog is
## open or a text field has the keyboard (the search, chat, a window's or a mod's).
func _pan_input() -> Vector2:
	var typing := get_viewport().gui_get_focus_owner()
	if dialog.is_open() or typing is LineEdit or typing is TextEdit:
		return Vector2.ZERO
	var v := Vector2.ZERO
	for a in [["move_left", Vector2.LEFT], ["move_right", Vector2.RIGHT], ["move_up", Vector2.UP], ["move_down", Vector2.DOWN]]:
		if InputMap.has_action(a[0]) and Input.is_action_pressed(a[0]) and not (browse_on and _surface_key_only(a[0])):  # Shift (faster) held too
			v += a[1]
	return v.normalized()


## M6: whether every key of `action` held now is also the next / previous surface's (Factorio's Down and Up)
## or, with Alt, back / forward's (Alt+Left, Alt+Right): those keys don't move the map.
static func _surface_key_only(action: String) -> bool:
	var held := false
	for ev in InputMap.action_get_events(action):
		var k := ev as InputEventKey
		if k == null or not Input.is_physical_key_pressed(k.physical_keycode):
			continue
		held = true
		if not _browse_key(k.physical_keycode):
			return false
	return held


static func _browse_key(code: Key) -> bool:
	for spec in [["next_surface", false], ["previous_surface", false], ["browse_back", true], ["browse_forward", true]]:
		if not InputMap.has_action(spec[0]) or (bool(spec[1]) and not Input.is_key_pressed(KEY_ALT)):
			continue
		for ev in InputMap.action_get_events(spec[0]):
			var k := ev as InputEventKey
			if k != null and k.physical_keycode == code and k.alt_pressed == bool(spec[1]):
				return true
	return false


## The alerts blink: true when the blink's phase flipped since the last call and there are alerts to
## draw (drawn again then, not every frame).
func _alerts_blinked() -> bool:
	var blink := MapCache.alerts_blink_on(Time.get_ticks_msec())
	if blink == _blink_was:
		return false
	_blink_was = blink
	if alerts == null:
		return false
	# Steady kinds (no_material, ...) look the same on both halves: no redraw for them alone.
	for mk in alerts.map_marks():
		if MapCache.alert_blinks(str(mk["kind"])):
			return true
	return false


func _draw() -> void:
	var area := Rect2(Vector2.ZERO, size)
	var scale := scale_now()
	draw_rect(area, Color8(17, 16, 14))  # uncharted: Factorio's near-black, not pure black
	cache.draw(self, area, centre, scale)
	paths_drawn = 0
	if _path_train > 0 or _path_stop > 0:
		paths_drawn = MapCache.draw_train_paths(self, model.shown_train_paths(_path_train, _path_stop), tiles_to_screen, scale, area)
	if _hover_train_cars.size() >= 5:
		var ow := maxf(2.0, float(Kit.px(2)))
		for i in range(0, _hover_train_cars.size() - 4, 5):
			var cx := float(_hover_train_cars[i]) / 256.0
			var cy := float(_hover_train_cars[i + 1]) / 256.0
			var ang := float(_hover_train_cars[i + 2]) / 1000.0 * TAU
			var hl := maxf(float(_hover_train_cars[i + 3]) / 512.0 * scale, float(Kit.px(4)))
			var hw := maxf(float(_hover_train_cars[i + 4]) / 512.0 * scale, float(Kit.px(2)))
			var fwd := Vector2(sin(ang), -cos(ang))
			var right := Vector2(cos(ang), sin(ang))
			var p := tiles_to_screen(Vector2(cx, cy))
			var pts := PackedVector2Array([
				p + fwd * hl + right * hw,
				p + fwd * hl - right * hw,
				p - fwd * hl - right * hw,
				p - fwd * hl + right * hw,
				p + fwd * hl + right * hw,
			])
			draw_polyline(pts, Color.WHITE, ow, true)
	if hover_stop > 0:
		var sp := tiles_to_screen(Vector2(_hover_stop_at) / 256.0)
		var r := maxf(float(Kit.px(10)), scale * 1.2)
		var arm := maxf(float(Kit.px(4)), r * 0.42)
		var w := maxf(2.0, float(Kit.px(2)))
		var yc := Color(1.0, 0.85, 0.1)
		for sx in [-1.0, 1.0]:
			for sy in [-1.0, 1.0]:
				var corner := sp + Vector2(sx * r, sy * r)
				draw_line(corner, corner - Vector2(sx * arm, 0.0), yc, w)
				draw_line(corner, corner - Vector2(0.0, sy * arm), yc, w)
	var font := Kit.font("semibold")
	var font_size := Kit.px(14)
	var icon := float(Kit.px(24))
	if bool(settings.get_value("map/show_tags")):
		for tag in model.map_tags:
			var p := tiles_to_screen(tag["position"])
			if area.grow(icon + Kit.px(200)).has_point(p):
				MapCache.draw_tag(self, p, tag, icon, true, font, font_size)
	resource_labels_drawn = 0
	if resource_labels and Switches.on("--map-resource-labels") and bool(settings.get_value("map/show_resources")):
		resource_labels_drawn = _draw_resource_labels(area, scale, font)
	search_drawn = search.draw(self, tiles_to_screen, scale, area) if search_panel.visible else 0
	alerts_placed = MapCache.draw_alerts(self, alerts.map_marks(), tiles_to_screen, icon, area, model.shown_surface()) if alerts != null else []
	MapCache.draw_pings(self, model.live_pings(model.shown_surface()), tiles_to_screen, float(Kit.px(24)))
	if not _patch_edges.is_empty():
		var pts := PackedVector2Array()
		pts.resize(_patch_edges.size())
		for i in _patch_edges.size():
			pts[i] = tiles_to_screen(_patch_edges[i])
		draw_multiline(pts, PATCH_OUTLINE, maxf(1.0, Kit.px(2)))
	flares_drawn = MapCache.draw_flares(self, model.flares_on(model.shown_surface()), tiles_to_screen, scale, float(Kit.px(5)), area)
	# The players in their colours with their names (when Player names is on), on the shown surface, as Factorio's map.
	var show_names := bool(settings.get_value("map/show_players"))
	var name_font: Font = font if show_names else null
	others_drawn = MapCache.draw_others(self, model.others_on(model.shown_surface()), tiles_to_screen, float(Kit.px(18)), area, name_font, font_size)
	player_names_drawn = others_drawn if show_names else 0
	if model.map_si == 0:
		var me_at := tiles_to_screen(_me[0])
		var me_size := float(Kit.px(20))
		var me_color := MapCache.PLAYER_COLOR
		var me_name := ""
		for p: Dictionary in model.players:
			if model.me_player != 0 and int(p["index"]) == model.me_player:
				me_name = str(p["name"])
				if p.get("color") is Color:
					me_color = p["color"]
				break
		MapCache.draw_player(self, me_at, float(_me[1]), me_size, me_color)
		if show_names and me_name != "" and font != null:
			MapCache.draw_player_name(self, me_at, me_size, me_name, me_color, font, font_size)
			player_names_drawn += 1


## Factorio's surface switcher: planets first, then space platforms, the shown one pressed.
func _build_surfaces() -> void:
	surfaces_panel.name = "MapSurfaces"
	surfaces_panel.theme_type_variation = "FFrame"
	surfaces_panel.theme = MenuKit.theme()
	surfaces_panel.offset_left = Kit.px(12)
	surfaces_panel.offset_top = Kit.px(32)
	surfaces_panel.visible = false
	add_child(surfaces_panel)
	var outer := VBoxContainer.new()
	outer.add_theme_constant_override("separation", Kit.px(8))
	surfaces_panel.add_child(outer)
	outer.add_child(Kit.label("Surfaces", "FCaption"))
	var deep := Kit.panel("FDeepFrame")
	deep.custom_minimum_size.x = Kit.px(SURFACES_WIDTH)
	outer.add_child(deep)
	var inner := VBoxContainer.new()
	inner.add_theme_constant_override("separation", 0)
	deep.add_child(inner)
	_space_box.add_theme_constant_override("separation", 0)
	inner.add_child(_space_box)
	# The list scrolls (the wheel scrolls it, not the map's zoom, while the mouse is over it); its height is
	# capped by fit_surfaces() so the panel stays above the weapon slots.
	_surface_scroll = ScrollContainer.new()
	_surface_scroll.name = "SurfaceScroll"
	_surface_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_surface_scroll.focus_mode = Control.FOCUS_NONE
	_surface_scroll.custom_minimum_size.x = Kit.px(SURFACES_WIDTH)
	inner.add_child(_surface_scroll)
	_surface_box.add_theme_constant_override("separation", 0)
	_surface_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_surface_scroll.add_child(_surface_box)


## Caps the Surfaces list's height so the panel's bottom stays at or above `limit_y` (screen pixels: the top
## of the weapon slots), from the panel's place, the window and the interface scale. Called each frame by
## remote_frame.gd; it only re-lays out when the numbers change. limit_y <= 0: no cap.
func fit_surfaces(limit_y: float) -> void:
	if _surface_scroll == null or not surfaces_panel.visible:
		return
	var content := _surface_box.get_combined_minimum_size().y
	var key := "%d|%d|%d|%d" % [roundi(limit_y), roundi(surfaces_panel.position.y), roundi(content), Kit.px(100)]
	if key == _fit_key:
		return
	_fit_key = key
	var h := content
	if limit_y > 0.0:
		var fixed := surfaces_panel.get_combined_minimum_size().y - _surface_scroll.custom_minimum_size.y
		var room := limit_y - surfaces_panel.position.y - fixed - Kit.px(4)
		h = minf(content, maxf(room, float(Kit.px(60))))
	_surface_scroll.custom_minimum_size.y = h
	surfaces_panel.reset_size()


func _on_surfaces_changed() -> void:
	_fit_key = ""
	for box in [_surface_box, _space_box]:
		for child in box.get_children():
			box.remove_child(child)
			child.queue_free()
	var list: Array = model.map_surfaces
	surfaces_panel.visible = list.size() >= 1
	_redraw = true
	if list.is_empty():
		return
	var planets: Array = list.filter(func(e: Dictionary) -> bool: return str(e["platform"]) == "" and str(e["planet"]) != "")
	var on_platforms: Array = list.filter(func(e: Dictionary) -> bool: return str(e["platform"]) != "")
	var others: Array = list.filter(func(e: Dictionary) -> bool: return str(e["platform"]) == "" and str(e["planet"]) == "")
	# Factorio's order: Space map, Planets, Platforms, the add button, then Other.
	var space := Button.new()
	space.name = "SpaceMap"
	space.text = "Space map"
	space.theme_type_variation = "FListItemSelected" if space_open else "FListItem"
	space.alignment = HORIZONTAL_ALIGNMENT_LEFT
	space.focus_mode = Control.FOCUS_NONE
	space.custom_minimum_size.y = Kit.px(30)
	space.pressed.connect(func() -> void: space_map_requested.emit())
	_space_box.add_child(space)
	_surface_box.add_child(_subheader("Planets"))
	for entry in planets:
		_surface_box.add_child(_surface_button(entry))
	_surface_box.add_child(_subheader("Platforms"))
	for entry in on_platforms:
		_surface_box.add_child(_surface_button(entry))
	var add := Button.new()
	add.name = "AddPlatform"
	add.text = "+ Add space platform"
	add.focus_mode = Control.FOCUS_NONE
	add.tooltip_text = "Create a new space platform over the current planet (needs a starter pack)"
	add.custom_minimum_size.y = Kit.px(30)
	add.pressed.connect(func() -> void: Bridge.send({"t": "plat_new"}))
	if platform_windows != null and platform_windows.can_edit():
		# Beside it Factorio's button to the deleted platforms, green while there are any.
		var line := HBoxContainer.new()
		line.name = "AddRow"
		line.add_theme_constant_override("separation", 0)
		add.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		line.add_child(add)
		var some: bool = not platforms.deleting.is_empty()
		var undelete := LogicKit.tool_button("icons/mip/trash.png",
			PlatformWindows.words("gui-undelete-space-platforms.title", "Deleted platforms"),
			platform_windows.open_deleted, "FGreenButton" if some else "")
		undelete.name = "DeletedPlatforms"
		undelete.custom_minimum_size = Kit.pxv(30, 30)
		line.add_child(undelete)
		_surface_box.add_child(line)
	else:
		_surface_box.add_child(add)
	if not others.is_empty():
		_surface_box.add_child(_subheader("Other"))
		for entry in others:
			_surface_box.add_child(_surface_button(entry))


func _subheader(text: String) -> Control:
	var p := Kit.panel("FSubheader")
	p.add_child(Kit.label(text, "FHeading"))
	return p


func _surface_button(entry: Dictionary) -> Button:
	var b := Button.new()
	var si := int(entry["si"])
	var planet := str(entry["planet"])
	b.name = "Surface%d" % si
	var rich := _plain_name(str(entry["platform"]))
	var other := planet == "" and str(entry["platform"]) == ""
	b.text = LocaleNames.space_location(planet) if planet != "" else (str(entry["name"]) if other else rich[0])
	b.tooltip_text = b.text + ("  (you are here)" if si == model.character_si else "")
	if not other:
		b.icon = _surface_icon(planet) if planet != "" or rich[1] == "" else Kit.item_icon(rich[1])
	b.expand_icon = false
	b.add_theme_constant_override("icon_max_width", Kit.px(24))
	b.alignment = HORIZONTAL_ALIGNMENT_LEFT
	b.theme_type_variation = "FListItemSelected" if si == model.shown_surface() and not space_open else "FListItem"
	# A platform's row shows the planet it is at (or going to) on the right, as Factorio's.
	var pf := int(entry.get("pf", 0))
	if pf != 0 and platforms != null and is_instance_valid(platforms) and platforms.platforms.has(pf):
		var p: Dictionary = platforms.platforms[pf]
		var at := TextureRect.new()
		at.name = "At"
		at.texture = _surface_icon(str(p.get("to", p.get("loc", ""))))
		at.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		at.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		at.set_anchors_and_offsets_preset(Control.PRESET_RIGHT_WIDE)
		at.offset_left = -Kit.px(30)
		at.offset_right = -Kit.px(6)
		at.offset_top = Kit.px(3)
		at.offset_bottom = -Kit.px(3)
		at.mouse_filter = Control.MOUSE_FILTER_IGNORE
		at.texture_filter = Kit.ICON_FILTER
		b.add_child(at)
	if pf != 0 and platform_windows != null and platform_windows.can_edit():
		var bin: Button = platform_windows.bin_button(pf, str(entry["platform"]))
		bin.custom_minimum_size = Kit.pxv(24, 24)
		bin.set_anchors_and_offsets_preset(Control.PRESET_RIGHT_WIDE)
		bin.offset_left = -Kit.px(58)
		bin.offset_right = -Kit.px(34)
		bin.offset_top = Kit.px(3)
		bin.offset_bottom = -Kit.px(3)
		b.add_child(bin)
	b.focus_mode = Control.FOCUS_NONE
	b.custom_minimum_size = Vector2(Kit.px(SURFACES_WIDTH), Kit.px(30))
	b.pressed.connect(func() -> void:
		show_surface(si)
		surface_chosen.emit(model.map_si))
	return b


## A platform name with Factorio's rich text ("[item=space-science-pack] run", "[planet=vulcanus]")
## as plain words, and the first item named in it ("" if none) for the button's icon.
static func _plain_name(name: String) -> Array:
	var re := RegEx.create_from_string("\\[(item|planet|space-location|fluid|virtual-signal|entity|recipe)=([^\\],]+)[^\\]]*\\]")
	var first := ""
	var out := name
	for m in re.search_all(name):
		var kind := m.get_string(1)
		var what := m.get_string(2)
		if first == "" and kind == "item":
			first = what
		var word := LocaleNames.space_location(what) if kind in ["planet", "space-location"] else Kit.pretty(what)
		out = out.replace(m.get_string(0), word)
	out = out.strip_edges()
	return [out if out != "" else name, first]


## A planet's icon (another mod's from the bridge's graphics list), or the platform hub's for a
## platform (or null).
static func _surface_icon(planet: String) -> Texture2D:
	if planet == "":
		return GuiAssets.data_sprite("space-age/graphics/icons/space-platform-hub.png")
	return SpacePanels.planet_icon(planet)


## Shows another surface's map (its index from model.map_surfaces), centred on its middle, or the
## character's again, centred on the character.
## Rebuilds the Surfaces panel (the platforms moved, or their data arrived).
func refresh_surfaces() -> void:
	_on_surfaces_changed()


func set_space_open(on: bool) -> void:
	if on != space_open:
		space_open = on
		_on_surfaces_changed()


## The platform the map shows (its `plat` record), or {}.
func shown_platform() -> Dictionary:
	if not visible or platforms == null or not is_instance_valid(platforms):
		return {}
	var si: int = model.shown_surface()
	for entry in model.map_surfaces:
		if int(entry["si"]) == si and int(entry.get("pf", 0)) != 0:
			return platforms.platforms.get(int(entry["pf"]), {})
	return {}


func _push_open_place() -> void:
	if _open_pending and visible:
		history.push(place())
	_open_pending = false


func show_surface(si: int, find_pad := true) -> void:
	_reset_enter_3d()
	if browse_on and not _browsing and visible and not _open_pending:
		history.update(place())  # where the view was, for back
	_open_pending = false
	planner.cancel(si != model.shown_surface())
	if si != model.shown_surface():
		_forget_asks()
	model.set_map_surface(si)
	model.clear_patch()
	_patch_edges = PackedVector2Array()
	_hover_train_cars = PackedInt32Array()
	_clear_hover()
	hover_stop = 0
	search.clear()
	_on_surfaces_changed()
	dialog.close()
	_pad_q = -1
	if model.map_si == 0:
		following = true
		centre = _me[0]
	else:
		following = false
		centre = Vector2.ZERO  # a platform's hub; a planet's middle until its landing pad is known
		if find_pad and str(model.map_surface(model.map_si).get("planet", "")) != "":
			_pad_q = model.ask_landing_pad(model.map_si)
	_redraw = true
	_layers_now = true
	if browse_on and not _browsing and visible:
		history.push(place())
	if search_panel.visible:
		_ask_search()  # the search is the shown surface's


## The mod's answer: the planet's landing pad, where the view goes unless it was moved meanwhile.
func _on_landing_pad(si: int, q: int, at: Vector2, found: bool) -> void:
	if q != _pad_q:
		return
	_pad_q = -1
	if found and si == model.map_si and visible:
		centre = at
		_redraw = true
		if browse_on and not _browsing:
			history.update(place())


## M6: where the map is: its surface (shown_surface's index), middle and zoom (map_history.gd's entry).
func place() -> Dictionary:
	return {"si": model.shown_surface(), "at": centre, "zoom": zoom}


## M6: the remote view's back (-1) and forward (1): the place the map jumped from or to, on its surface. True
## when there was one.
func browse(by: int) -> bool:
	if not (browse_on and visible):
		return false
	history.update(place())
	var entry := history.step(by)
	if entry.is_empty():
		return false
	_browsing = true
	var si := int(entry.get("si", 0))
	if si != model.shown_surface():
		show_surface(si, false)
		surface_chosen.emit(model.map_si)
	_pad_q = -1
	centre = entry.get("at", centre)
	zoom = clampf(float(entry.get("zoom", zoom)), MIN_ZOOM, MAX_ZOOM)
	following = model.map_si == 0 and centre.distance_to(_me[0]) < 1.0
	_redraw = true
	_layers_now = true
	_browsing = false
	return true


func can_browse(by: int) -> bool:
	return browse_on and visible and history.can(by)


## M6: the Surfaces panel's surfaces in its order (planets, platforms, then the others), their indexes.
func surface_order() -> Array:
	var list: Array = model.map_surfaces
	var out: Array = []
	for pick in [func(e: Dictionary) -> bool: return str(e["platform"]) == "" and str(e["planet"]) != "",
			func(e: Dictionary) -> bool: return str(e["platform"]) != "",
			func(e: Dictionary) -> bool: return str(e["platform"]) == "" and str(e["planet"]) == ""]:
		for e in list.filter(pick):
			out.append(int(e["si"]))
	return out


## M6: Factorio's next-surface (1) and previous-surface (-1): the surface after or before the shown one in the
## Surfaces panel, round at the ends (the space map open: the first or the last), as if its row were clicked.
## True when there was another to go to.
func step_surface(by: int) -> bool:
	var order := surface_order()
	if order.is_empty():
		return false
	var at := -1 if space_open else order.find(model.shown_surface())
	var i := posmod(at + by, order.size()) if at >= 0 else (0 if by > 0 else order.size() - 1)
	if not space_open and int(order[i]) == model.shown_surface():
		return false
	show_surface(int(order[i]))
	surface_chosen.emit(model.map_si)
	return true


## Back from the remote view the map zoomed into (issue #4): the map on that surface (0 the
## character's), centred where the view was, optionally at its closest zoom.
func return_from_world(si: int, at: Vector2, set_max_zoom := true) -> void:
	look_at_on(si, at)
	if set_max_zoom:
		zoom = MAX_ZOOM


## The map on another surface (or the character's, 0), centred on `at` (tiles) and zoomed in: an
## alert's entity there.
func look_at_on(si: int, at: Vector2) -> void:
	show_surface(si, false)
	_pad_q = -1
	following = false
	centre = at
	zoom = maxf(zoom, DEFAULT_ZOOM * 2.0)
	_redraw = true
	if browse_on and not _browsing and visible:
		history.update(place())


## Factorio's map view settings: under the side menu, a grid of its own icon buttons (the
## side-map-menu-buttons.png rows, read from the install) in its order, lit orange when on, each
## named by its option ("map-show_tags") with Factorio's name as its tooltip. Factorio's pipelines
## switch isn't here: the map doesn't draw those yet.
const LAYER_BUTTONS := [["map/show_logistic", 0], ["map/show_electric", 1], ["map/show_turrets", 2],
	["map/show_pollution", 3], ["map/show_stops", 4], ["map/show_players", 5], ["map/show_tags", 6],
	["map/show_robots", 7], ["map/show_signals", 8], ["map/show_recipes", 9], ["map/show_resources", -1]]
const LAYER_COLUMNS := 6


func _build_panel() -> void:
	panel.name = "MapViewSettings"
	panel.theme_type_variation = "FSlotWindow"
	panel.anchor_left = 1.0
	panel.anchor_right = 1.0
	panel.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	panel.offset_right = -Kit.px(12)
	panel.offset_top = Kit.px(32)
	add_child(panel)
	var frame := Kit.panel("FDeepFrame")
	frame.add_theme_stylebox_override("panel", Kit.style_with_margins("deep", 0, 0, 0, 0))
	panel.add_child(frame)
	var grid := Kit.slot_grid(LAYER_COLUMNS)
	grid.name = "LayerGrid"
	frame.add_child(grid)
	var labels := {}
	for layer in UiSettings.MAP_LAYERS:
		labels[layer[0]] = layer[1]
	for spec in LAYER_BUTTONS:
		var key: String = spec[0]
		var b := Button.new()
		b.name = key.replace("/", "-")
		b.theme_type_variation = "FSideButton"
		b.toggle_mode = true
		b.focus_mode = Control.FOCUS_NONE
		b.custom_minimum_size = Kit.pxv(Kit.SLOT, Kit.SLOT)
		if int(spec[1]) >= 0:
			b.icon = GuiAssets.core_region("icons/mip/side-map-menu-buttons.png", Rect2i(0, int(spec[1]) * 64, 64, 64))
		else:
			b.icon = Kit.item_icon("iron-ore")
		b.expand_icon = true
		b.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
		b.add_theme_constant_override("icon_max_width", Kit.px(32))
		if b.icon == null:
			b.text = str(labels.get(key, key)).substr(0, 2)
		b.tooltip_text = str(labels.get(key, key))
		b.button_pressed = bool(settings.get_value(key))
		b.toggled.connect(func(on: bool) -> void: settings.set_value(key, on))
		settings.changed.connect(func(k: String) -> void:
			if k == key:
				b.set_pressed_no_signal(bool(settings.get_value(key))))
		grid.add_child(b)
	for i in (LAYER_COLUMNS - LAYER_BUTTONS.size() % LAYER_COLUMNS) % LAYER_COLUMNS:
		grid.add_child(Kit.empty_cell())


## The tag drawn under a screen point, or {}.
func tag_at(p: Vector2) -> Dictionary:
	var best := {}
	var best_d := float(Kit.px(16)) ** 2
	if not bool(settings.get_value("map/show_tags")):
		return best  # hidden tags can't be clicked
	for tag in model.map_tags:
		var at := tiles_to_screen(tag["position"])
		if str(tag.get("icon_name", "")) == "":
			at.y -= Kit.px(12)  # the pin stands above its point
		var d := at.distance_squared_to(p)
		if d <= best_d:
			best_d = d
			best = tag
	return best


func _gui_input(event: InputEvent) -> void:
	var mb := event as InputEventMouseButton
	if mb != null:
		if mb.pressed and dialog.is_open() and mb.button_index in [MOUSE_BUTTON_LEFT, MOUSE_BUTTON_RIGHT]:
			if not mb.double_click:  # the second press of a double click on a tag must not close what the first opened
				dialog.close()
			accept_event()
			return
		if mb.pressed and mb.button_index == MOUSE_BUTTON_LEFT and gps_click(mb):
			accept_event()
			return
		if mb.pressed and mb.button_index == MOUSE_BUTTON_RIGHT and mb.alt_pressed and not mb.ctrl_pressed and not mb.shift_pressed 				and pin_click.is_valid() and bool(pin_click.call(screen_to_tiles(mb.position))):
			accept_event()
			return
		if mb.pressed and mb.button_index == MOUSE_BUTTON_RIGHT and _remote_held() and not (mb.alt_pressed or mb.ctrl_pressed or mb.shift_pressed):
			player.call("hold", "")  # puts the remote away, as over the world; nothing under the mouse is touched
			_press_at = Vector2.INF  # a left button still down opens nothing when it is let go
			_dragging = false
			accept_event()
			return
		if mb.pressed and mb.button_index == MOUSE_BUTTON_LEFT and schedule_click.is_valid() 				and bool(schedule_click.call(mb, screen_to_tiles(mb.position), maxf(1.0, Kit.px(8) / scale_now()))):
			accept_event()
			return
		if mb.pressed and planner.press(mb):
			accept_event()
			return
		if mb.button_index == MOUSE_BUTTON_LEFT and not _drag_moving and _remote_click(mb):
			accept_event()
			return
		match mb.button_index:
			MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN, MOUSE_BUTTON_WHEEL_LEFT, MOUSE_BUTTON_WHEEL_RIGHT:
				if mb.pressed:
					var horiz := mb.button_index == MOUSE_BUTTON_WHEEL_LEFT or mb.button_index == MOUSE_BUTTON_WHEEL_RIGHT
					var up := mb.button_index == MOUSE_BUTTON_WHEEL_UP or mb.button_index == MOUSE_BUTTON_WHEEL_LEFT
					var p: Node = player if player != null else (get_parent().get("player") as Node if get_parent() != null else null)
					if mb.shift_pressed and p != null:
						if p.has_method("handle_shift_wheel"):
							if bool(p.call("handle_shift_wheel", up)):
								accept_event()
								return
						else:
							if str(p.get("cursor_tool")) == "paste" and p.has_method("cycle_clipboard"):
								var ch: Variant = p.get("clipboard_history")
								if ch == null or bool(ch):
									p.call("cycle_clipboard", 1 if up else -1)
									accept_event()
									return
							if str(p.get("cursor_item")) == "blueprint-book" and p.has_method("_cycle_book"):
								p.call("_cycle_book", -1 if up else 1)
								accept_event()
								return
					if not horiz and p != null and p.has_method("quality_wheel") and bool(p.call("quality_wheel", mb)):
						accept_event()
						return
					if not horiz:
						zoom_by(ZOOM_STEP if up else 1.0 / ZOOM_STEP, mb.position)
			MOUSE_BUTTON_XBUTTON1, MOUSE_BUTTON_XBUTTON2:
				# M6: the mouse's back and forward buttons (Factorio's alternative keys for back / forward).
				if mb.pressed and browse_on:
					browse(-1 if mb.button_index == MOUSE_BUTTON_XBUTTON1 else 1)
			MOUSE_BUTTON_LEFT, MOUSE_BUTTON_MIDDLE:
				_dragging = mb.pressed
				if mb.button_index == MOUSE_BUTTON_LEFT:
					# M5: a left drag that starts on a tag moves the tag (Factorio's move-tag), not the map.
					if mb.pressed and move_tag_on and not mb.double_click and not dialog.is_open():
						_drag_tag = tag_at(mb.position)
						_drag_from = _drag_tag.get("position", Vector2.ZERO)
						_drag_grab = _drag_from - screen_to_tiles(mb.position)
						_drag_moving = false
					elif not mb.pressed and _drag_moving:
						_end_tag_drag(true)
						_press_at = Vector2.INF
						accept_event()
						return
					elif not mb.pressed:
						_drag_tag = {}
					# A click (no drag) on a tag opens its properties, as Factorio's.
					if mb.pressed:
						_press_at = mb.position
					elif _press_at != Vector2.INF and mb.position.distance_to(_press_at) < Kit.px(4) and not tag_at(_press_at).is_empty() and not dialog.is_open():
						edit_tag_at(_press_at)
					elif _press_at != Vector2.INF and mb.position.distance_to(_press_at) < Kit.px(4) and not dialog.is_open() and not mb.double_click:
						click_entity(_press_at)
					if not mb.pressed:
						_press_at = Vector2.INF
				if mb.pressed and mb.double_click and mb.button_index == MOUSE_BUTTON_LEFT:
					_dragging = false
					edit_tag_at(mb.position)
			MOUSE_BUTTON_RIGHT:
				if mb.pressed:
					right_click(mb.position)
		accept_event()
		return
	var mm := event as InputEventMouseMotion
	if mm != null and _dragging and _press_at != Vector2.INF and mm.position.distance_to(_press_at) >= Kit.px(4) and _remote_held():
		_press_at = Vector2.INF  # a drag, also when it ends where it began: no shell
	if mm != null and _dragging and not _drag_tag.is_empty() and mm.button_mask & MOUSE_BUTTON_MASK_LEFT:
		if not _drag_moving and _press_at != Vector2.INF and mm.position.distance_to(_press_at) >= Kit.px(4):
			_drag_moving = true
			_clear_hover()
		if _drag_moving:
			_drag_tag["position"] = screen_to_tiles(mm.position) + _drag_grab
			_redraw = true
		accept_event()  # the map stays put under a tag held
		return
	if mm != null and _dragging and mm.button_mask & (MOUSE_BUTTON_MASK_LEFT | MOUSE_BUTTON_MASK_MIDDLE):
		centre -= mm.relative / scale_now()
		following = false
		_pad_q = -1
		_redraw = true
		accept_event()


## Ctrl+Alt+click pings the place for everyone, Shift+click with the chat open puts it in the chat's
## line (Factorio's place-ping and place-in-chat); true when the click was one of them.
func gps_click(mb: InputEventMouseButton) -> bool:
	var kind := PlayerGps.click_kind(mb, chat_open.is_valid() and bool(chat_open.call()))
	if kind == "":
		return false
	gps_placed.emit(screen_to_tiles(mb.position), kind == "chat")
	return true


func _remote_held() -> bool:
	return player != null and str(player.get("cursor_tool")) == "artillery"


## The left button with the artillery remote held: a click (no drag) fires at its place and the remote stays in the
## hand; tags and buildings under it aren't opened. False without the remote.
func _remote_click(mb: InputEventMouseButton) -> bool:
	if not _remote_held():
		return false
	_dragging = mb.pressed
	_drag_tag = {}
	if mb.pressed:
		_press_at = Vector2.INF if mb.double_click else mb.position  # a double click is one shell
		return true
	if _press_at != Vector2.INF and mb.position.distance_to(_press_at) < Kit.px(4):
		if model.map_si == 0:
			player.call("throw_remote", screen_to_tiles(_press_at))
		elif Bridge.remote_artillery:
			player.call("throw_remote", screen_to_tiles(_press_at), model.map_si)
		elif player.get("hud") != null:
			# Without `si` the flare would land at these coordinates on the character's surface.
			ActionSounds.refuse(player.get("hud"), "The artillery remote fires only on the surface you are on")
	_press_at = Vector2.INF
	return true


## A click on the map: asks the mod for the building, train or vehicle there; entity_picked says which.
func click_entity(p: Vector2) -> void:
	_clear_hover()
	_click_q = model.pick(screen_to_tiles(p), pick_radius(), true)


## Opens the tag dialog for the tag under a screen point, or to create one there.
## Right-click, as in Factorio: on a tag, edit it; else remove the ghost there, and where there is
## none, add a tag (the mod answers first: ghosts far away aren't in the client's world).
func right_click(p: Vector2) -> void:
	if not tag_at(p).is_empty():
		edit_tag_at(p)
		return
	var at := screen_to_tiles(p)
	_unghost[model.unghost(at)] = [at, model.shown_surface()]


func _on_unghost(q: int, n: int) -> void:
	var asked = _unghost.get(q)
	_unghost.erase(q)
	# (The view may have been panned or zoomed since: the dialog goes where that place is now.)
	if asked != null and n == 0 and is_open() and int(asked[1]) == model.shown_surface():
		edit_tag_at(tiles_to_screen(asked[0]))


func edit_tag_at(p: Vector2) -> void:
	var tag := tag_at(p)
	_tag_editing = int(tag["id"]) if not tag.is_empty() else -1
	_tag_at = tag["position"] if not tag.is_empty() else screen_to_tiles(p)
	dialog.open_at(p, tag)


## M5: the dragged tag let go: sent to its new place (`commit`; the bridge's `tags` then says where it is), or
## put back (the map closed meanwhile).
func _end_tag_drag(commit: bool) -> void:
	if _drag_moving and not _drag_tag.is_empty():
		if commit:
			model.move_map_tag(int(_drag_tag["id"]), _drag_tag["position"])
		else:
			_drag_tag["position"] = _drag_from
		_redraw = true
	_drag_tag = {}
	_drag_moving = false


func _on_tag_confirmed(text: String, icon_name: String) -> void:
	# There is no "change tag" command: an edit replaces the tag.
	if _tag_editing >= 0:
		model.remove_map_tag(_tag_editing)
	model.add_map_tag(_tag_at, text, (dialog.icon_type if dialog.icon_type != "" else "item") if icon_name != "" else "", icon_name)
	_tag_editing = -1


## Seconds after the last key before the bridge is asked (M4), so typing a word is one search.
const SEARCH_WAIT := 0.25
## The result list's height at most (Factorio's chart_search_result_frame: 350 wide, 500 high at most).
const SEARCH_WIDTH := 350
const SEARCH_HEIGHT := 500
var _search_scroll: ScrollContainer = null


func _build_search() -> void:
	search_panel.theme_type_variation = "FFrame"
	search_panel.visible = false
	search_panel.anchor_left = 0.5
	search_panel.anchor_right = 0.5
	search_panel.grow_horizontal = Control.GROW_DIRECTION_BOTH
	search_panel.offset_top = Kit.px(48)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", Kit.px(6))
	search_panel.add_child(box)
	search_field.placeholder_text = "Search" if MapSearch.on else "Search tags"
	search_field.custom_minimum_size = Vector2(Kit.px(SEARCH_WIDTH if MapSearch.on else 320), Kit.px(28))
	MapTagDialog._style_textbox(search_field)
	search_field.text_changed.connect(func(_t: String) -> void: refresh_search())
	search_field.gui_input.connect(func(event: InputEvent) -> void:
		var key := event as InputEventKey
		if key != null and key.pressed and key.physical_keycode == KEY_ESCAPE:
			close_search()
			search_field.accept_event())
	box.add_child(search_field)
	if MapSearch.on:
		_search_scroll = ScrollContainer.new()
		_search_scroll.name = "SearchScroll"
		_search_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
		_search_scroll.focus_mode = Control.FOCUS_NONE
		_search_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		_search_scroll.add_child(_search_list)
		box.add_child(_search_scroll)
	else:
		box.add_child(_search_list)
	add_child(search_panel)


func toggle_search() -> void:
	if search_panel.visible:
		close_search()
		return
	search_panel.visible = visible
	if search_panel.visible:
		search_field.text = ""
		refresh_search()
		search_field.grab_focus()


## Ctrl+F (focus-search) in the remote view: the search open, its field focused and its text selected.
func focus_search() -> void:
	if not visible:
		return
	if not search_panel.visible:
		toggle_search()
		return
	search_field.grab_focus()
	search_field.select_all()


func close_search() -> void:
	search_panel.visible = false
	search_field.release_focus()
	search.clear()
	_redraw = true


## The tags whose text or icon matches the field, nearest the middle of the view first (at most 12).
func search_matches() -> Array:
	var out := MapSearch.tags_matching(model.map_tags, search_field.text.strip_edges().to_lower())
	out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return (a["position"] as Vector2).distance_squared_to(centre) < (b["position"] as Vector2).distance_squared_to(centre))
	return out.slice(0, 12)


## The field changed: M4 asks the bridge once typing stops (the list keeps the last results meanwhile);
## --map-search=off lists the tags at once.
func refresh_search() -> void:
	if not MapSearch.on:
		_fill_tag_rows()
		return
	_search_wait += 1
	var wait := _search_wait
	if is_inside_tree() and MapSearch.clean(search_field.text) != "":
		get_tree().create_timer(SEARCH_WAIT, true, false, true).timeout.connect(func() -> void:
			if wait == _search_wait and search_panel.visible:
				_ask_search())
	else:
		_ask_search()


## M4: the search for the field's text on the shown surface, now.
func _ask_search() -> void:
	_search_wait += 1
	search.ask(search_field.text, model.map_si, model.map_tags, centre)
	_fill_search_rows()
	_redraw = true


func _on_search_answer(msg: Dictionary) -> void:
	if search.take(msg, model.map_tags, centre):
		_fill_search_rows()
		_redraw = true


func _tags_changed_for_search() -> void:
	if MapSearch.on and search_panel.visible and search.text() != "":
		search.retag(model.map_tags, centre)
		_fill_search_rows()


func _clear_search_rows() -> void:
	for c in _search_list.get_children():
		_search_list.remove_child(c)
		c.queue_free()


func _fill_search_rows() -> void:
	_clear_search_rows()
	var results: Array = search.results
	if search.text() == "":
		pass
	elif results.is_empty():
		_search_list.add_child(Kit.label("Searching..." if search.searching else "Nothing found", "FSmallLabel"))
	for i in mini(results.size(), MapSearch.MAX_ROWS):
		var r: Dictionary = results[i]
		var b := Button.new()
		b.name = "Result%d" % i
		b.theme_type_variation = "FListItemSelected" if i == search.selected else "FListItem"
		b.alignment = HORIZONTAL_ALIGNMENT_LEFT
		b.focus_mode = Control.FOCUS_NONE
		b.text = MapSearch.row_text(r)
		b.clip_text = true
		b.custom_minimum_size.y = Kit.px(28)
		var icon := MapSearch.icon_of(r)
		if icon != null:
			b.icon = icon
			b.expand_icon = true
			b.add_theme_constant_override("icon_max_width", Kit.px(20))
		b.pressed.connect(func() -> void: pick_result(i))
		_search_list.add_child(b)
	if _search_scroll != null:
		var content := _search_list.get_combined_minimum_size().y
		_search_scroll.custom_minimum_size = Vector2(Kit.px(SEARCH_WIDTH), minf(content, Kit.px(SEARCH_HEIGHT)))
	search_panel.reset_size()


## M4: a result clicked: the map looks at it (it turns teal), the list stays for the next.
func pick_result(i: int) -> void:
	if i < 0 or i >= search.results.size():
		return
	var r: Dictionary = search.results[i]
	if browse_on:
		history.update(place())
	search.selected = i
	following = false
	_pad_q = -1
	centre = r["at"]
	zoom = maxf(zoom, DEFAULT_ZOOM)
	_redraw = true
	_layers_now = true
	if browse_on:
		history.push(place())
	_fill_search_rows()


## --map-search=off: the tags only, a click looks at one and closes the search, as before.
func _fill_tag_rows() -> void:
	_clear_search_rows()
	var found := search_matches()
	if found.is_empty():
		_search_list.add_child(Kit.label("Nothing found", "FSmallLabel"))
	for tag in found:
		var b := Button.new()
		b.theme_type_variation = "FBackButton"
		b.alignment = HORIZONTAL_ALIGNMENT_LEFT
		b.focus_mode = Control.FOCUS_NONE
		var name := str(tag.get("text", ""))
		b.text = name if name != "" else Kit.pretty(str(tag.get("icon_name", "")))
		if str(tag.get("icon_name", "")) != "":
			b.icon = Kit.item_icon(str(tag["icon_name"]))
			b.expand_icon = true
			b.add_theme_constant_override("icon_max_width", Kit.px(20))
		b.pressed.connect(func() -> void:
			following = false
			centre = tag["position"]
			zoom = maxf(zoom, DEFAULT_ZOOM)
			_redraw = true
			_layers_now = true
			search_panel.visible = false)
		_search_list.add_child(b)
	search_panel.reset_size()


func _on_tag_deleted() -> void:
	if _tag_editing >= 0:
		model.remove_map_tag(_tag_editing)
	_tag_editing = -1


## Closes the search or the tag window on the map. Returns true if one was open.
func close_part() -> bool:
	if search_panel.visible:
		close_search()
		return true
	if dialog.is_open():
		dialog.close()
		return true
	return false


## Esc closes the search and the tag window first, then the map. Returns true if it did something.
func escape() -> bool:
	if close_part():
		return true
	if visible:
		open(false)
		return true
	return false


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		for n in [dialog, layers, planner, panel, surfaces_panel, _surface_box, _space_box, _hint, search_panel, search_field, _search_list]:
			if is_instance_valid(n) and n is Node and (n as Node).get_parent() == null:
				(n as Node).free()
