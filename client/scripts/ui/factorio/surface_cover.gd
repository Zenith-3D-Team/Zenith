extends ColorRect
## Covers the world while another surface comes (the remote view of a planet or platform, and back). It holds the
## last picture until the new place is drawn round the view: the world behind it is empty for a second or so. Under
## the map view and the HUD, which stay live. It also asks again for a view whose answer doesn't come, and knows an
## answer that comes after the player went on or back (`late`).
## `--surface-hold=off`: black, and only until the surface's message, as before.

const Switches := preload("res://scripts/switches.gd")

static var hold := Switches.on("--surface-hold")

const COME_SEC := 2.0  # the longest it waits for the surface
const DRAW_SEC := 2.0  # and then for the chunks round the view
const PICTURES_SEC := 1.0  # and longer while ground there is still in map colours (a first visit to Gleba: 0.3)
const RETRY_SEC: Array[float] = [0.35, 0.5]

var world_of: Callable  # -> the world (world.gd) or null
var wanted: Callable  # -> the surface index the remote view, or without one the character, is on

var _cmd := {}  # the `view` asked for, until its surface comes
var _tries := 0
var _since := 0.0
var _left := 0.0
var _settling := false  # the new place is there; its fades ended, the cover goes with the next frame
var _picture: TextureRect
var _shot: SubViewport  # the held picture, while it shows


func _init() -> void:
	name = "SurfaceSwitchCover"
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	color = Color.BLACK
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	visible = false
	_picture = _full_rect()
	add_child(_picture)


## Sends a `view` and covers the world until its surface is there. Every `view` goes through here, so a retry never
## brings back a view already left. `covered` false: the map opens over the world, which needs no cover.
func ask(cmd: Dictionary, covered := true) -> void:
	_cmd = cmd.duplicate()
	_tries = 0
	_since = 0.0
	if not covered or _here() == int(wanted.call()):
		lift()
	else:
		cover()
	Bridge.send(cmd)


func cover() -> void:
	_left = COME_SEC
	_settling = false
	if visible:
		return  # the picture from before the first of several switches stays
	if hold and is_inside_tree():
		_take_picture()
	visible = true


func lift() -> void:
	visible = false
	_settling = false
	_picture.texture = null
	if _shot != null:
		_shot.queue_free()
		_shot = null


## Whether surface `si`, just come, is the answer to a view the player has left since: the one asked for last is
## still to come. A surface nobody asked for (the character went to another) never is.
func late(si: int) -> bool:
	return not _cmd.is_empty() and si > 0 and int(wanted.call()) > 0 and si != int(wanted.call())


## The world was reset for surface `si`.
func arrived(si: int) -> void:
	if late(si):
		cover()
		return
	_cmd = {}
	if not hold:
		lift()
	_left = DRAW_SEC


func step(delta: float) -> void:
	if not visible and _cmd.is_empty():
		return
	var there := _here() == int(wanted.call())
	if not there and not _cmd.is_empty() and _tries < RETRY_SEC.size():
		_since += delta
		if _since >= RETRY_SEC[_tries]:
			_since = 0.0
			_tries += 1
			Bridge.send(_cmd)
	if not visible:
		return
	_left -= delta
	if _left <= 0.0:
		if there and hold and _left > -PICTURES_SEC and world_of.call().ground_in_map_colours(1):
			return
		_cmd = {}
		lift()
	elif _settling:
		lift()
	elif there and hold and world_of.call().square_shown(1):
		world_of.call().finish_ground_fades()
		_settling = true


func _here() -> int:
	var world = world_of.call()
	return int(world.get("surface_index")) if world != null else -1


## The window's last picture, copied on the graphics card into a texture of its own: sub-viewports are drawn before
## the window, which still holds the frame before.
func _take_picture() -> void:
	var window := get_viewport()
	var shown := window.get_texture()
	_shot = SubViewport.new()
	_shot.size = Vector2i(shown.get_size()).max(Vector2i.ONE * 2)
	_shot.disable_3d = true
	_shot.use_hdr_2d = window.use_hdr_2d
	_shot.render_target_update_mode = SubViewport.UPDATE_ONCE
	var copy := _full_rect()
	copy.texture = shown
	_shot.add_child(copy)
	add_child(_shot)
	_picture.texture = _shot.get_texture()


func _full_rect() -> TextureRect:
	var r := TextureRect.new()
	r.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	r.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	r.stretch_mode = TextureRect.STRETCH_SCALE
	r.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return r
