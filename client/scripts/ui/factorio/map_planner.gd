extends Control
## Planning on the 2D map (M), as on Factorio's: with a blueprint, the clipboard, an item that builds, tiles, rails or a
## planner in the hand the mouse builds and marks there instead of moving the map (WASD or the middle button still move it).
##
## Nothing is built here a second time. player_input.gd does it all, as in the 3D remote view: this gives it the place on
## the map for the ground under the mouse, for the length of one call (_as_map), so every tool, modifier, drag and undo is
## the world's own and sends the same messages. Those carry the surface the map shows (`si`, Bridge.plan_si): the bridge
## then places ghosts only and asks for no reach. Blueprints and ghosts need charted land; the planners, copy and cut take
## what is in view (area_jobs.lua), as in Factorio.
##
## What the client knows of the ground (the world streamed round the character) still counts where the map shows it: what
## is in the way is red, a belt drag goes under it. Elsewhere, and on every other surface, nothing is known and the bridge
## decides; areas go to it as areas, so a drag over land never streamed marks all of it that the force sees.
##
## Drawn over the map as Factorio's build_preview_tints.entity_chart and tile_chart say ("colors of blueprint entities when
## previewed in the map view", core/prototypes/utility-constants.lua): each entity its footprint, green where it can go and
## red where it can't (its blue `ignorable`, for what already stands there, isn't told apart), tiles blue; a planner's box in its tool's colour (SelectionModeData.chart_color, by default the
## border_color). Factorio names no zoom that planning on the map needs, so none is asked for.
## --map-planning=old: a click opens and a drag moves the map whatever is held, as before.

const Switches := preload("res://scripts/switches.gd")
const Kit := preload("res://scripts/ui/factorio/kit.gd")
const BlueprintPreview := preload("res://scripts/player/blueprint_preview.gd")
const RailPlanner := preload("res://scripts/player/rail_planner.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")
const ActionSounds := preload("res://scripts/player/action_sounds.gd")

static var on := Switches.value("--map-planning", "new") != "old"

## player_input.gd's shortcut tools that work on the map (the wires and the remotes need the world).
const TOOLS := {"copy": true, "cut": true, "paste": true, "blueprint": true, "decon": true}
const ENTITY_OK := Color(0, 1, 0)
const TILE_OK := Color(0, 0, 1)
const BAD := Color(1, 0, 0)
## Below this many pixels a tile what is held also gets its outline: its entities are thinner than a pixel.
const OUTLINE_UNDER := 1.0
## How soon the map is asked for again after something was planned on it, seconds.
const LOOK_AGAIN := 0.4
const SENDS_PER_FRAME := 8

## The map (map_view.gd). Untyped: it preloads this.
var view
## The button held down on the map with a tool (MOUSE_BUTTON_NONE: none).
var pressing := MOUSE_BUTTON_NONE
## Whether the bridge takes a surface with the planning commands (the welcome's `psi`).
var surfaces_ok := false
## Tests: the mouse's place on the map (tiles) instead of the real one.
var mouse_for_test := Vector2.INF
## How much the last draw showed: {"items", "tiles", "rails": how many, "box": Rect2 (tiles) or null}.
var shown := {}

## While player_input.gd acts for the map: whether that is for another surface than the world's.
var elsewhere := false
var _inside := false
## What is still to be sent: a long line drawn in one pull is hundreds of ghosts, sent SENDS_PER_FRAME a frame.
var _queue: Array = []
var _sent_frame := -1
var _sent_in_frame := 0
## The held blueprint's (or the clipboard's) layout and what is in its way: player_input.gd's preview without models.
var _preview: BlueprintPreview = null
var _mm := MultiMesh.new()
var _mm_tiles := MultiMesh.new()
var _mm_items: Array = []
var _mm_bad := PackedByteArray()
var _mm_refused := false
var _mm_bounds := Rect2()
var _lone: Array = []  # the held item's own footprint: [middle, size, red], or []
var _brush: Array = []  # [tile, state] of the tile brush (tile_brush.gd tile_states)
var _rails: Array = []  # the rail planner's path
var _box = null  # the dragged area, Rect2 or null
var _box_color := Color.WHITE
var _drawn := false


func _init(map) -> void:
	view = map
	name = "MapPlanner"
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var quad := QuadMesh.new()
	quad.size = Vector2.ONE
	for mm: MultiMesh in [_mm, _mm_tiles]:
		mm.transform_format = MultiMesh.TRANSFORM_2D
		mm.use_colors = true
		mm.mesh = quad
	Bridge.welcomed.connect(_on_welcome)
	Bridge.command_sent.connect(_on_command)


## Runs whether the map shows or not: what was drawn is sent to its end.
func _process(_delta: float) -> void:
	_send_some()


func _send_some() -> void:
	var frame := Engine.get_process_frames()
	if frame != _sent_frame:
		_sent_frame = frame
		_sent_in_frame = 0
	while not _queue.is_empty() and _sent_in_frame < SENDS_PER_FRAME:
		_sent_in_frame += 1
		Bridge.send(_queue.pop_front())


## All of it now: an undo takes back what was drawn before it.
func flush() -> void:
	while not _queue.is_empty():
		Bridge.send(_queue.pop_front())


func _on_command(cmd: Dictionary) -> void:
	if not _queue.is_empty() and str(cmd.get("t", "")) in ["undo", "redo"]:
		flush()


func _on_welcome(msg: Dictionary) -> void:
	surfaces_ok = int(msg.get("psi", 0)) == 1


## player_input.gd, or null (a test's stand-in has less than the real one).
func _pi() -> Node:
	var p = view.player
	return p if is_instance_valid(p) and "map_plan" in p and p.get("world") != null and p.get("hud") != null else null


## Whether the hand holds something that plans on the map.
func holds() -> bool:
	var pi := _pi()
	if not on or pi == null:
		return false
	var tool := str(pi.cursor_tool)
	if tool != "":
		return TOOLS.has(tool)
	var item := str(pi.cursor_item)
	if item == "":
		return false
	return pi.PLANNERS.has(item) or not pi.tile_brush.use_of(item).is_empty() or not pi.rail_planner.use_of(item).is_empty() \
		or pi.world.protos.placed_entity(item) != null


## The mouse is over the map itself with such a thing in the hand.
func hovering() -> bool:
	if not view.visible or view.dialog.is_open() or not holds():
		return false
	if mouse_for_test != Vector2.INF:
		return true
	return Rect2(Vector2.ZERO, view.size).has_point(view.get_local_mouse_position()) and get_viewport().gui_get_hovered_control() == view


func _mouse_tile() -> Vector2:
	return mouse_for_test if mouse_for_test != Vector2.INF else view.screen_to_tiles(view.get_local_mouse_position())


## The surface the world streamed is: the remote view's, else the character's.
func _world_surface(pi: Node) -> int:
	var ui = pi.hud.ui
	return int(ui.viewing_si) if int(ui.viewing_si) != 0 else int(ui.model.character_si)


func _elsewhere(pi: Node) -> bool:
	return int(view.model.shown_surface()) != _world_surface(pi)


## Runs `what` with the map's place `at` as player_input.gd's ground, in the remote view's way: ghosts, no reach, nothing
## of the world picked by it. On another surface than the world's nothing is known of the ground.
func _as_map(pi: Node, at: Vector2, what: Callable) -> void:
	var ui = pi.hud.ui
	var was := [pi.ground, pi.has_ground, pi.over_gui, pi.hovered, pi.hovered_mover, ui.remote, pi.bp_preview, pi.predicted,
		pi.world.chunks, pi.rail_planner.obstacles]
	pi.ground = at
	pi.has_ground = true
	pi.over_gui = true
	pi.hovered = null
	pi.hovered_mover = []
	ui.remote = true
	pi.bp_preview = _preview_for(pi)
	elsewhere = _elsewhere(pi)
	if elsewhere:
		pi.predicted = null
		pi.world.chunks = {}
		pi.rail_planner.obstacles = null
	Bridge.plan_si = int(view.model.shown_surface()) if surfaces_ok else 0
	Bridge.plan_queue = _queue
	_inside = true
	what.call()
	_inside = false
	Bridge.plan_queue = null
	Bridge.plan_si = 0
	pi.ground = was[0]
	pi.has_ground = was[1]
	pi.over_gui = was[2]
	pi.hovered = was[3]
	pi.hovered_mover = was[4]
	ui.remote = was[5]
	pi.bp_preview = was[6]
	if elsewhere:
		pi.predicted = was[7]
		pi.world.chunks = was[8]
		pi.rail_planner.obstacles = was[9]
	elsewhere = false
	_send_some()


func _preview_for(pi: Node) -> BlueprintPreview:
	if _preview == null:
		_preview = BlueprintPreview.new()
		_preview.flat = true
		_preview.world = pi.world
		_preview.replace_groups = pi.bp_preview.replace_groups
		_preview.xprops = pi.bp_preview.xprops
		_preview.refused = func(proto_id: int) -> bool:
			var p := _pi()
			return p != null and not _elsewhere(p) and p.hud.ui.model.cant_build_reason(proto_id) != ""
		_preview.ui_model = pi.bp_preview.ui_model
		add_child(_preview)
	return _preview


## An older bridge acts on the world's surface only: another one is refused here.
func _refused_surface(pi: Node) -> bool:
	if surfaces_ok or not _elsewhere(pi):
		return false
	ActionSounds.refuse(pi.hud, "This bridge mod is too old to build on another surface from the map")
	return true


## A button pressed on the map: true when what is held took it.
func press(mb: InputEventMouseButton) -> bool:
	var pi := _pi()
	if pi == null or not holds():
		return false
	if pressing != MOUSE_BUTTON_NONE and mb.button_index in [MOUSE_BUTTON_LEFT, MOUSE_BUTTON_RIGHT]:
		return true  # a second button in the middle of a drag: nothing (its release isn't the drag's)
	var item := str(pi.cursor_item) if str(pi.cursor_tool) == "" else ""
	var rails: bool = item != "" and not pi.rail_planner.use_of(item).is_empty()
	match mb.button_index:
		MOUSE_BUTTON_LEFT:
			# Ctrl+click is the fast transfer (nothing on a map), but for rails, which it leads round obstacles.
			if mb.ctrl_pressed and not mb.shift_pressed and not rails:
				return false
		MOUSE_BUTTON_RIGHT:
			# Puts a tool away, begins an upgrade planner's downgrade, or lets go of a rail end; else it is the map's.
			if mb.ctrl_pressed or mb.shift_pressed or mb.alt_pressed or not (str(pi.cursor_tool) != "" or item == "upgrade-planner"
					or (rails and not pi.rail_planner.anchor.is_empty())):
				return false
		_:
			return false
	if _refused_surface(pi):
		return true
	var at: Vector2 = view.screen_to_tiles(mb.position)
	if rails and mb.button_index == MOUSE_BUTTON_LEFT and pi.rail_planner.anchor.is_empty() and not _streamed(pi, at):
		# The rail ends there aren't known here: a click on one would put a lone rail beside the track.
		ActionSounds.refuse(pi.hud, "The rails there aren't loaded: zoom in to the 3D view to plan from them")
		return true
	pressing = mb.button_index
	_as_map(pi, at, func() -> void: pi._mouse_button(mb))
	view.cache.soon(LOOK_AGAIN)
	return true


## player_input.gd's _input asks this first: true when the release ends something begun on the map (done here then).
func released(mb: InputEventMouseButton) -> bool:
	if _inside or pressing == MOUSE_BUTTON_NONE or mb.button_index != pressing:
		return false
	var pi := _pi()
	if pi == null or not view.visible:
		cancel()
		return false
	pressing = MOUSE_BUTTON_NONE
	_as_map(pi, _mouse_tile(), func() -> void: pi._input(mb))
	view.cache.soon(LOOK_AGAIN)
	return true


## Whether the world round a place on the map is loaded here.
func _streamed(pi: Node, at: Vector2) -> bool:
	return not _elsewhere(pi) and pi.world.chunks.has(Vector2i(floori(at.x / 32.0), floori(at.y / 32.0)))


## player_input.gd's _rotate asks this first: R while a line is dragged on the map bends it there.
func turned(reverse: bool) -> bool:
	var pi := _pi()
	if _inside or pressing == MOUSE_BUTTON_NONE or pi == null or not pi.drag.active():
		return false
	_as_map(pi, _mouse_tile(), func() -> void: pi._rotate(reverse))
	return true


## The map closed or shows another surface: what is still being dragged is dropped. What was let go before is sent on
## (_process), for the surface it was drawn on.
func cancel(new_surface := false) -> void:
	var pi := _pi()
	if pi != null and pressing != MOUSE_BUTTON_NONE:
		pi._lmb_down = false
		pi._rail_click = false
		pi._bp_last = Vector2.INF
		pi._reverse_from = Vector2.INF
		pi.drag._active = false
	if pi != null and new_surface and not pi.rail_planner.anchor.is_empty():
		pi.rail_planner.clear()
	pressing = MOUSE_BUTTON_NONE


## Another world: the drag ends, and what was still going out and the rail anchor were the last one's.
func new_world() -> void:
	_queue.clear()
	cancel(true)


## From the map's _process: a drag goes on, and what is held is laid out where the mouse is.
func update(delta: float) -> void:
	var pi := _pi()
	if pressing != MOUSE_BUTTON_NONE and pi == null:
		cancel()
	if pi != null and pressing != MOUSE_BUTTON_NONE:
		var go_on := func() -> void:
			pi._update_building(delta)
			pi._update_blueprint_drag()
		_as_map(pi, _mouse_tile(), go_on)
	var showing := pi != null and (pressing != MOUSE_BUTTON_NONE or hovering())
	_lone = []
	_brush = []
	_rails = []
	_box = null
	if showing:
		var at := _mouse_tile()
		_as_map(pi, at, func() -> void: _lay_out(pi, at))
	elif _preview != null and _preview.visible:
		_preview.clear()
	if showing or _drawn:
		_drawn = showing
		queue_redraw()


## What is held, where the mouse is (inside _as_map).
func _lay_out(pi: Node, at: Vector2) -> void:
	pi._update_paste_preview()
	var kind: String = pi.selection_kind()
	if kind != "":
		var reverse: bool = pi._reverse_from != Vector2.INF and pressing == MOUSE_BUTTON_RIGHT
		if reverse or (pressing == MOUSE_BUTTON_LEFT and bool(pi._lmb_down)):
			_box = Rect2(pi._reverse_from if reverse else pi._drag_from, Vector2.ZERO).expand(at)
			_box_color = pi.selection_color(kind, pi.selecting_alt() and not reverse, reverse)
		return
	var item := str(pi.cursor_item) if str(pi.cursor_tool) == "" else ""
	if item == "" or pi.PLANNERS.has(item):
		return
	if not pi.tile_brush.use_of(item).is_empty():
		_brush = pi.tile_brush.tile_states(item, at, true)
		return
	if not pi.rail_planner.use_of(item).is_empty():
		pi.rail_planner.update(item, true, at, true, RailPlanner.MODE_AVOID if Input.is_key_pressed(KEY_CTRL)
			and not Input.is_key_pressed(KEY_SHIFT) else RailPlanner.MODE_NORMAL,
			Input.is_key_pressed(KEY_SHIFT), at)  # (the map draws elevated rails on their own tiles: no deck to aim at)
		if not pi.rail_planner.anchor.is_empty():
			_rails = pi.rail_planner.path
			return
	var proto: ProtoDB.EntityProto = pi.world.protos.placed_entity(item)
	if proto == null:
		return
	var size := proto.tile_size
	var dir: int = pi.effective_build_dir(proto, true)
	if dir == 4 or dir == 12:
		size = Vector2i(size.y, size.x)
	var pos := Vector2(pi._snap(at.x, size.x), pi._snap(at.y, size.y))
	if proto.type == "straight-rail":
		pos = Vector2(floorf(at.x / 2.0) * 2.0 + 1.0, floorf(at.y / 2.0) * 2.0 + 1.0)
	var mode: int = pi.build_mode_of(Input.is_key_pressed(KEY_SHIFT), Input.is_key_pressed(KEY_CTRL))
	var bad: bool = pi._blocked(proto, pos, size, true, mode) or pi._on_void(pos, size) \
		or (not _elsewhere(pi) and pi.hud.ui.model.cant_build_reason(proto.id) != "")
	if not bad and _streamed(pi, at):
		# What the 3D view's cursor looks at too, where the ground is known: tiles it needs, rails under rolling stock.
		if pi.ROLLING_STOCK.has(proto.type):
			var spot: Array = pi.rolling_stock_spot(at, dir)
			bad = spot.is_empty()
			pos = spot[0] if not bad else at
		else:
			bad = not bool(pi.tile_rule_check(proto, pos, dir)[0])
	_lone = [pos, Vector2(size), bad]


## Whether the map knows the land there isn't charted: the bridge would refuse all of it.
func _uncharted(at: Vector2) -> bool:
	return view.cache.is_uncharted(at)


func _draw() -> void:
	shown = {"items": 0, "tiles": 0, "box": _box, "rails": _rails.size()}
	if not _drawn:
		return
	var scale: float = view.scale_now()
	var refused := _uncharted(_mouse_tile())
	if _preview != null and _preview.visible and _preview.laid():
		_draw_blueprint(scale, refused)
	for t in _brush:
		if str(t[1]) != "":
			var corner: Vector2 = view.tiles_to_screen(Vector2(t[0] as Vector2i))
			draw_rect(Rect2(corner, Vector2.ONE * scale), BAD if refused or str(t[1]) == "bad" else TILE_OK)
			shown["tiles"] += 1
	for p: Dictionary in _rails:
		var ends: Array = RailPlanner.ends_of(str(p["name"]), p["pos"], int(p["dir"]))
		if ends.size() >= 2:
			draw_line(view.tiles_to_screen(Vector2(ends[0][0])), view.tiles_to_screen(Vector2(ends[1][0])),
				BAD if refused or str(p.get("state", "")) == "bad" else ENTITY_OK, maxf(1.0, 2.0 * scale))
	if not _lone.is_empty():
		var size: Vector2 = _lone[1]
		var bad: bool = refused or bool(_lone[2])
		var r := Rect2(view.tiles_to_screen((_lone[0] as Vector2) - size * 0.5), size * scale)
		draw_rect(r, BAD if bad else ENTITY_OK)
		if scale < OUTLINE_UNDER:
			draw_rect(r.grow(2.0), BAD if bad else ENTITY_OK, false, 1.0)
		shown["items"] += 1
	if _box != null:
		var box: Rect2 = _box
		draw_rect(Rect2(view.tiles_to_screen(box.position), box.size * scale), _box_color, false, maxf(1.0, float(Kit.px(2))))


## The blueprint's tiles under its entities, each as one mesh (a blueprint may hold thousands), laid out once and only
## coloured again where what is in the way changed.
func _draw_blueprint(scale: float, refused: bool) -> void:
	var items: Array = _preview.shown_items()
	if not is_same(items, _mm_items):
		_mm_items = items
		_set_meshes()
	var bad: PackedByteArray = _preview.bad_flags()
	if refused != _mm_refused or bad != _mm_bad:
		for i in items.size():
			_mm.set_instance_color(i, BAD if refused or bad[i] == 1 else ENTITY_OK)
		if refused != _mm_refused:
			for i in _mm_tiles.instance_count:
				_mm_tiles.set_instance_color(i, BAD if refused else TILE_OK)
		_mm_bad = bad.duplicate()
		_mm_refused = refused
	var middle := Vector2(_preview.position.x, _preview.position.z)
	draw_set_transform(view.tiles_to_screen(middle), 0.0, Vector2.ONE * scale)
	if _mm_tiles.instance_count > 0:
		draw_multimesh(_mm_tiles, null)
	if _mm.instance_count > 0:
		draw_multimesh(_mm, null)
	draw_set_transform(Vector2.ZERO)
	if scale < OUTLINE_UNDER and _mm_bounds.has_area():
		draw_rect(Rect2(view.tiles_to_screen(middle + _mm_bounds.position), _mm_bounds.size * scale),
			BAD if refused else ENTITY_OK, false, 1.0)
	shown["items"] += items.size()
	shown["tiles"] += _mm_tiles.instance_count


func _set_meshes() -> void:
	_mm_bounds = Rect2()
	_mm_bad = PackedByteArray()
	_mm_bad.resize(_mm_items.size())
	_mm_refused = false
	_mm.instance_count = _mm_items.size()
	for i in _mm_items.size():
		var size := Vector2(_mm_items[i][2] as Vector2i)
		var at: Vector2 = _mm_items[i][1]
		_mm.set_instance_transform_2d(i, Transform2D(Vector2(size.x, 0.0), Vector2(0.0, size.y), at))
		_mm.set_instance_color(i, ENTITY_OK)
		_grow_bounds(Rect2(at - size * 0.5, size))
	var tiles: PackedVector2Array = _preview.tile_middles()
	_mm_tiles.instance_count = tiles.size()
	for i in tiles.size():
		_mm_tiles.set_instance_transform_2d(i, Transform2D(0.0, tiles[i]))
		_mm_tiles.set_instance_color(i, TILE_OK)
		_grow_bounds(Rect2(tiles[i] - Vector2(0.5, 0.5), Vector2.ONE))


func _grow_bounds(r: Rect2) -> void:
	_mm_bounds = _mm_bounds.merge(r) if _mm_bounds.has_area() else r


## Tests: what is drawn of the held blueprint or item, [[middle (tiles), size, red], ...].
func drawn_items() -> Array:
	var out: Array = []
	if not _lone.is_empty():
		out.append(_lone)
	if _preview != null and _preview.visible and _preview.laid():
		var middle := Vector2(_preview.position.x, _preview.position.z)
		var items: Array = _preview.shown_items()
		for i in items.size():
			out.append([middle + (items[i][1] as Vector2), Vector2(items[i][2] as Vector2i), _preview.is_bad(i)])
	return out
