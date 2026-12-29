extends Control
## A train card's picture, as Factorio's train overview and train stop windows show one: a small
## live view of the train's surroundings from straight above, north up. It is the client's own 3D
## world seen through an orthographic camera in a SubViewport that shares the main world; where
## the client hasn't loaded the world (a train far from the character), the map's chart shows
## through underneath (map_cache.gd).
##
## Many cards can be open at once, so each view renders only while it is on screen, at REFRESH
## seconds apart (UPDATE_ONCE), and at most BUDGET views render in the same frame. A card makes its
## 3D view only once the train is in the client's world (owner's C8: making one per card made the
## overview slow to open); for a train far away it asks the map cache for the chart around it.

const Kit := preload("res://scripts/ui/factorio/kit.gd")
const LoadingSpinner := preload("res://scripts/ui/factorio/loading_spinner.gd")

## Seconds between a view's frames.
const REFRESH := 0.5
## Views rendered in one frame, over all cards.
const BUDGET := 3
## Tiles the view shows from top to bottom.
const SPAN := 32.0
## Seconds a far train's view shows its loading icon for a chart that doesn't come.
const WAIT_AT_MOST := 10.0

## The train's locomotive (a mover the client may be drawing), and where the mod last said the
## train was (tiles). The view follows the mover while there is one, else glides between the
## mod's positions.
var unit := 0
var target := Vector2.ZERO
## map_cache.gd, for the chart under the view, or null.
var cache = null
## movers.gd, for the locomotive's live position, or null.
var movers = null

var _at := Vector2.ZERO
## When false (default), shows the 2D map chart view; when true, renders the 3D top-down view when loaded.
var show_3d := false
var _placed := false
var _holder: SubViewportContainer = null
var _vp: SubViewport
var _cam: Camera3D
var _timer := 0.0
var _marker := Control.new()
var _live_now := false
var _has_view := false
var _asked_at := -1e9
var _spinner := LoadingSpinner.new()
var _waited := 0.0

static var _frame := -1
static var _used := 0
## --train-arrow=off: the marker is the orange dot, as before.
static var arrow_on := not preload("res://scripts/switches.gd").has("--train-arrow=off")
## unit -> [position, heading] as last heard: cards are made again with every list, and a train the client
## doesn't draw is heading the way it has moved since.
static var _heard := {}


func _init() -> void:
	clip_contents = true
	mouse_filter = Control.MOUSE_FILTER_IGNORE


func _ready() -> void:
	# The client draws movers only near the character: elsewhere a marker shows where the train is.
	_marker.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_marker.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_marker.draw.connect(func() -> void:
		if not _live_now:
			var c := _marker.size * 0.5
			var way := marker_heading()
			if arrow_on and way != Vector2.ZERO:
				var shape := arrow_points(c, way, float(Kit.px(14)))
				_marker.draw_colored_polygon(shape, Color8(255, 166, 0))
				shape.append(shape[0])
				_marker.draw_polyline(shape, Color(0, 0, 0, 0.8), float(Kit.px(2)), true)
				return
			var r := float(Kit.px(5))
			_marker.draw_circle(c, r + Kit.px(2), Color(0, 0, 0, 0.7))
			_marker.draw_circle(c, r, Color8(255, 166, 0)))
	add_child(_marker)
	_spinner.name = "Loading"
	_spinner.custom_minimum_size = Kit.pxv(36, 36)
	_spinner.set_anchors_and_offsets_preset(Control.PRESET_CENTER, Control.PRESET_MODE_MINSIZE)
	_spinner.visible = false
	add_child(_spinner)
	_timer = randf() * REFRESH  # cards opened together don't all render in the same frame


## The 3D view, made the first time the train is in the client's world.
func _make_view() -> void:
	_vp = SubViewport.new()
	_cam = Camera3D.new()
	var holder := SubViewportContainer.new()
	_holder = holder
	holder.stretch = true
	holder.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	holder.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(holder)
	_vp.transparent_bg = true
	_vp.render_target_update_mode = SubViewport.UPDATE_DISABLED
	_vp.world_3d = get_viewport().world_3d
	_cam.projection = Camera3D.PROJECTION_ORTHOGONAL
	_cam.size = SPAN
	_cam.near = 1.0
	_cam.far = 400.0
	_cam.current = true
	_vp.add_child(_cam)
	holder.add_child(_vp)
	move_child(holder, 0)  # under the marker
	_has_view = true


## Sets the train to show (the card's data from `trl`).
func show_train(new_unit: int, at: Vector2) -> void:
	unit = new_unit
	target = at
	heard(unit, at)
	if not _placed:
		_at = at
		_placed = true


## Notes where a train is (tiles): a quarter tile or more since last time is the way it goes.
static func heard(of_unit: int, at: Vector2) -> void:
	if of_unit == 0:
		return
	var was: Array = _heard.get(of_unit, [])
	if was.is_empty():
		_heard[of_unit] = [at, Vector2.ZERO]
		return
	var moved: Vector2 = at - (was[0] as Vector2)
	if moved.length() >= 0.25:
		_heard[of_unit] = [at, moved.normalized()]


## The way the train points on the picture (x east, y south), ZERO when nothing says: the drawn
## locomotive's yaw, else the way it has moved.
func marker_heading() -> Vector2:
	if movers != null and is_instance_valid(movers) and movers.has_method("yaw_of") and _live() != null:
		var yaw: float = movers.yaw_of(unit)
		return Vector2(-sin(yaw), -cos(yaw))
	var was: Array = _heard.get(unit, [])
	return was[1] if not was.is_empty() else Vector2.ZERO


## An arrow `length` long about `c`, pointing `way`, its tail notched.
static func arrow_points(c: Vector2, way: Vector2, length: float) -> PackedVector2Array:
	var side := way.orthogonal() * length * 0.6
	var tail := c - way * length * 0.6
	return PackedVector2Array([c + way * length * 0.8, tail + side, c - way * length * 0.15, tail - side])


func _live() -> Variant:
	if movers != null and is_instance_valid(movers) and unit != 0:
		var p = movers.position_of(unit)
		if p is Vector3:
			return Vector2((p as Vector3).x, (p as Vector3).z)
	return null


func _on_screen() -> bool:
	if not is_visible_in_tree() or size.x <= 0.0:
		return false
	return get_viewport_rect().intersects(get_global_rect())


## A far train whose chart hasn't come yet: the view would be a black square (owner's P46).
func _waiting_for_chart() -> bool:
	if _live_now or cache == null or not is_instance_valid(cache) or not cache.has_method("is_charted"):
		return false
	return not cache.is_charted(Vector2i(floori(_at.x / 32.0), floori(_at.y / 32.0)))


func _process(delta: float) -> void:
	var live = _live()
	var use_3d: bool = show_3d and live != null
	if _holder != null and _holder.visible != use_3d:
		_holder.visible = use_3d
	if use_3d != _live_now:
		_live_now = use_3d
		_marker.queue_redraw()
		queue_redraw()
	if _on_screen():
		_waited += delta
		_spinner.visible = _waited < WAIT_AT_MOST and _waiting_for_chart()
	if live != null:
		_at = live
	else:
		_at = _at.lerp(target, clampf(delta * 2.0, 0.0, 1.0))
	_timer -= delta
	if _timer > 0.0 or not _on_screen():
		return
	if arrow_on and not use_3d:
		_marker.queue_redraw()
	if not use_3d:
		# 2D chart view under the marker, asked for now and then.
		_timer = REFRESH
		_ask_chart()
		queue_redraw()
		return
	if not _has_view:
		_make_view()
	var f := Engine.get_process_frames()
	if f != _frame:
		_frame = f
		_used = 0
	if _used >= BUDGET:
		return
	_used += 1
	_timer = REFRESH
	# Straight down, north (-Z) at the top of the picture.
	_cam.transform = Transform3D(Basis.from_euler(Vector3(-PI / 2.0, 0.0, 0.0)), Vector3(_at.x, 120.0, _at.y))
	_cam.size = SPAN
	_vp.render_target_update_mode = SubViewport.UPDATE_ONCE
	queue_redraw()


## Asks the map cache for the chart around the train (at most every 10 s).
func _ask_chart() -> void:
	if cache != null and cache.has_method("ask_spot") and Time.get_ticks_msec() - _asked_at > 10000.0:
		_asked_at = Time.get_ticks_msec()
		var chunk := Vector2i(floori(_at.x / 32.0), floori(_at.y / 32.0))
		cache.ask_spot(Rect2i(chunk - Vector2i.ONE, Vector2i(3, 3)))


func _draw() -> void:
	var r := Rect2(Vector2.ZERO, size)
	draw_rect(r, Color8(18, 20, 16))
	if cache != null and is_instance_valid(cache) and cache.has_method("draw"):
		cache.draw(self, r, _at, size.y / SPAN)
