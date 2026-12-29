extends Control
## What a `minimap` or `camera` element of a mod's window shows (mod_gui.gd): the place, or the entity it follows.
##
## A minimap is the charted map. A camera is the client's own 3D world from Factorio's angle, drawn again into a
## small picture of its own: that costs a second view of the world, so one camera at a time moves, and has the
## ground round its place loaded as the train window's picture does (world.gd set_pip_area); any other is a still,
## taken again when its place changes and every STILL_EVERY seconds. Where the world isn't loaded a camera shows
## the map. Neither can show a surface Zenith isn't showing, nor another force's map: they say so.
## `--mod-views=off`: the element's name alone, as before.

const Kit := preload("res://scripts/ui/factorio/kit.gd")
const MapCache := preload("res://scripts/ui/factorio/map_cache.gd")
const Switches := preload("res://scripts/switches.gd")

## Factorio draws a tile 32 pixels wide at zoom 1 in the world, and one pixel wide on its chart.
const CAMERA_PX := 32.0
const CHART_PX := 1.0
const LIVE_EVERY := 1.0 / 30.0
const STILL_EVERY := 5.0
const MAP_EVERY := 0.5
const ASK_EVERY_MSEC := 10000
## camera_rig.gd's FACTORIO_PITCH.
const PITCH := 48.0
const EYE_AWAY := 120.0
const NOT_HERE := "Use in Factorio (Ctrl+F9)"

static var enabled := Switches.on("--mod-views")
## The one camera that moves.
static var live: WeakRef = null
static var _still_frame := -1
## The square asked of the world (its middle), kept over a rebuilt window: the next camera goes on with it.
static var _pip_sent := Vector2.INF

var camera := false
## The place (tiles), its surface, and the entity followed (0 none).
var at := Vector2.ZERO
var si := 0
var zoom := 0.75
var unit := 0
var other_force := false
## What Zenith shows now (factorio_ui.gd): {world, movers, si, cache, map_si, me [place, heading] or []}.
var seen := Callable()
## Pictures of the world taken (tests).
var taken := 0

var _holder: SubViewportContainer = null
var _vp: SubViewport = null
var _cam: Camera3D = null
var _note := Kit.label(NOT_HERE)
var _timer := 0.0
var _shown_at := Vector2.INF
var _asked_msec := -ASK_EVERY_MSEC
var _pip_world = null


func _init() -> void:
	clip_contents = true
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_note.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_note.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_note.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_note.visible = false
	add_child(_note)
	resized.connect(func() -> void: _timer = 0.0)


## The element as the bridge read it (docs/PROTOCOL.md, `mgui`).
func show_element(e: Dictionary) -> void:
	camera = str(e.get("t", "")) == "camera"
	var po = e.get("po")
	var placed := po is Array and (po as Array).size() == 2
	at = Vector2(float(po[0]), float(po[1])) / 256.0 if placed else Vector2.ZERO
	si = int(e.get("sf", 0)) if placed else 0
	var z := maxf(0.01, float(e.get("zm", 0.75)))
	if z != zoom:
		_shown_at = Vector2.INF
	zoom = z
	unit = int(e.get("u", 0))
	other_force = bool(e.get("of", false))


func _process(delta: float) -> void:
	_timer -= delta
	if _vp != null and _vp.render_target_update_mode in [SubViewport.UPDATE_ALWAYS, SubViewport.UPDATE_WHEN_VISIBLE]:
		# Its container switches it on whenever it is shown or comes into the tree (a window built again).
		_vp.render_target_update_mode = SubViewport.UPDATE_DISABLED
	if not is_visible_in_tree() or size.x < 1.0 or size.y < 1.0 or not get_viewport_rect().intersects(get_global_rect()):
		_let_go()
		return
	var now: Dictionary = seen.call() if seen.is_valid() else {}
	var world = now.get("world")
	var movers = now.get("movers")
	if unit != 0 and movers != null and is_instance_valid(movers):
		var p = movers.position_of(unit)
		if p is Vector3:
			at = Vector2((p as Vector3).x, (p as Vector3).z)
	var three_d := false
	var moves := false
	if camera and world != null and is_instance_valid(world) and si != 0 and si == int(now.get("si", 0)):
		moves = _take_live()
		if moves:
			_load_round(world)
		var chunk = (world.chunks as Dictionary).get(Vector2i(floori(at.x / 32.0), floori(at.y / 32.0)))
		three_d = chunk != null and bool(chunk.get("revealed"))
	else:
		_let_go()
	if _holder != null and _holder.visible != three_d:
		_holder.visible = three_d
		_timer = 0.0
	if three_d:
		_note.visible = false
		_picture(moves)
	else:
		_map(now)


func _exit_tree() -> void:
	_let_go()


# --- the world ----------------------------------------------------------------------------------

func _take_live() -> bool:
	var other = live.get_ref() if live != null else null
	if other == null:
		live = weakref(self)
		return true
	return other == self


func _let_go() -> void:
	if live != null and live.get_ref() == self:
		live = null
	if _pip_world != null and is_instance_valid(_pip_world) and _pip_world.get("_pip_at") == _pip_sent:
		_pip_world.release_pip_area()
	_pip_world = null


## Has the ground round the place loaded. The world loads one such square: the train window's comes first.
func _load_round(world) -> void:
	var held: Vector2 = world.get("_pip_at")
	if held.is_finite() and (held != _pip_sent or (_pip_world != null and at.distance_to(held) < 4.0)):
		return
	_pip_world = world
	world.set_pip_area(at, ceili(maxf(size.x, size.y / _squash()) / _tile_px(CAMERA_PX) / 2.0) + 4)
	_pip_sent = world.get("_pip_at")


func _tile_px(base: float) -> float:
	return base * zoom * Kit.scale


## A tile is as tall on Factorio's screen as it is wide; seen at PITCH it is this much shorter.
static func _squash() -> float:
	return sin(deg_to_rad(PITCH))


func _picture(moves: bool) -> void:
	if moves:
		if _timer > 0.0:
			return
	else:
		var frame := Engine.get_process_frames()
		var due := _timer <= 0.0 or (at.distance_squared_to(_shown_at) > 0.01 and _timer <= STILL_EVERY - MAP_EVERY)
		if not due or frame == _still_frame:
			return
		_still_frame = frame
	if _vp == null:
		_make_view()
	_timer = LIVE_EVERY if moves else STILL_EVERY
	_shown_at = at
	var turned := Basis.from_euler(Vector3(-deg_to_rad(PITCH), 0.0, 0.0))
	_cam.transform = Transform3D(turned, Vector3(at.x, 0.0, at.y) + turned.z * EYE_AWAY)
	_cam.size = size.y / _tile_px(CAMERA_PX) * _squash()
	_vp.render_target_update_mode = SubViewport.UPDATE_ONCE
	taken += 1


func _make_view() -> void:
	_holder = SubViewportContainer.new()
	_holder.stretch = true
	_holder.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_holder.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_vp = SubViewport.new()
	_vp.render_target_update_mode = SubViewport.UPDATE_DISABLED
	_vp.world_3d = get_viewport().find_world_3d()
	# A small picture: the main view's upscaler, TAA and MSAA there are wasted work.
	_vp.scaling_3d_mode = Viewport.SCALING_3D_MODE_BILINEAR
	_vp.scaling_3d_scale = 1.0
	_vp.use_taa = false
	_vp.msaa_3d = Viewport.MSAA_DISABLED
	_cam = Camera3D.new()
	_cam.projection = Camera3D.PROJECTION_ORTHOGONAL
	_cam.near = 1.0
	_cam.far = 400.0
	_cam.current = true
	_vp.add_child(_cam)
	_holder.add_child(_vp)
	add_child(_holder)
	move_child(_holder, 0)


# --- the map ------------------------------------------------------------------------------------

func _map(now: Dictionary) -> void:
	if _timer > 0.0 and at.distance_squared_to(_shown_at) < 0.25:
		return
	_timer = MAP_EVERY
	_shown_at = at
	var here := _on_map(now)
	_note.visible = not here
	if here and Time.get_ticks_msec() - _asked_msec >= ASK_EVERY_MSEC:
		_asked_msec = Time.get_ticks_msec()
		var half := size / _map_px() / 2.0
		var chunks := MapCache.chunks_of(Rect2(at - half, half * 2.0))
		if chunks.size.x <= MapCache.MAX_BLOCK and chunks.size.y <= MapCache.MAX_BLOCK:
			now["cache"].ask_spot(chunks)
	queue_redraw()


## Whether the map Zenith has open is of this place's surface (and force).
func _on_map(now: Dictionary) -> bool:
	return now.get("cache") != null and si != 0 and si == int(now.get("map_si", 0)) and not other_force


func _map_px() -> float:
	return _tile_px(CAMERA_PX if camera else CHART_PX)


func _draw() -> void:
	var area := Rect2(Vector2.ZERO, size)
	draw_rect(area, Color.BLACK)
	var now: Dictionary = seen.call() if seen.is_valid() else {}
	if not _on_map(now):
		return
	now["cache"].draw(self, area, at, _map_px())
	var me: Array = now.get("me", [])
	if me.size() == 2:
		var spot: Vector2 = size / 2.0 + ((me[0] as Vector2) - at) * _map_px()
		if area.grow(Kit.px(8)).has_point(spot):
			MapCache.draw_player(self, spot, float(me[1]), float(Kit.px(14)))
