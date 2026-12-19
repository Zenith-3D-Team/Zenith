extends Node
## The locomotive window's camera (entity_panels.gd's _train_camera) following the train smoothly
## (Q28): every frame from the pose the main view draws the opened carriage at (movers.gd's
## position_of / yaw_of: interpolated, never the bridge's raw `tr.pos`), centred a little ahead of
## the train in the way it is going. The way ahead comes from the drawn motion (so a wagon facing
## backwards or a reversing train still looks the way it travels; the carriage's facing only on
## opening and while it has never moved) and is eased: the view's centre moves towards that point no
## further a frame than the train itself moved plus FLOOR tiles a second, so on a steady run it moves
## exactly with the train and a reversal glides the view over (at FLOOR on top of the train's pace).
## No mover (a train the client doesn't draw: outside its square) leaves the camera where
## aim_train_camera put it from the window's messages, as before.
##
## The picture is the main world (same World3D), drawn at the window's size with plain bilinear
## scaling, no TAA or MSAA (the main view's FSR/DLSS on a 260x190 view is wasted work).
## `--train-pip=old`: the camera only above the bridge's position at each window message, centred
## on the train, the viewport's scaling as the project's (before Q28).
##
## The area it shows is loaded in full (Q28, owner): world.gd's set_pip_area asks the bridge for the
## chunks of an AREA_R-tile square round the view's centre (or round the train's `tr.pos` before its
## carriage is drawn) beside the view's own, and focus `pa` brings the movers there (the train itself),
## so a train far from the character shows its buildings and itself, not Distant Horizon's ground.
## Let go a second after the window shuts (a rebuild of the window keeps it). `--train-pip-area=off`
## (and `--train-pip=old`): no area, as before.

const Switches := preload("res://scripts/switches.gd")

## Tiles the camera's centre is put ahead of the carriage.
const AHEAD := 6.0
## Tiles a second the centre may move on top of the train's own motion (heading eases: a reversal's
## 12-tile swing takes about 6 s; 0.033 tiles a frame at 60 fps).
const FLOOR := 2.0
## Height and southward offset of the eye above the point it looks at (aim_train_camera's).
const EYE_UP := 22.0
const EYE_SOUTH := 16.0
## Drawn motion under this (tiles a frame) doesn't change the way ahead (a standing train).
const STILL := 0.002

## Half side (tiles) of the square loaded round the view's centre: the picture is about 30 x 20 tiles.
const AREA_R := 40
## A rebuilt window's follower takes over the last one's state within this many ms (no snap).
const RESUME_MSEC := 1500

## `--train-pip=old` (read as the window opens).
var old := Switches.value("--train-pip") == "old"
## `--train-pip-area=off`: the area isn't loaded (read as the window opens).
var area := not old and Switches.on("--train-pip-area")
## Where the window's last message put the train (tiles, Factorio x/y), INF before one.
var heard := Vector2.INF
## world.gd, or null (found in the tree when not given).
var world = null
var _area_sent := Vector2.INF

## unit -> [msec, way ahead, centre, last drawn position] of a follower that left (a window rebuilt).
static var _resume := {}

var cam: Camera3D
var unit := 0
## movers.gd, or null (found in the tree when not given).
var movers = null

var _placed := false
var _looked_msec := -100000
var _last := Vector3.ZERO
var _dir := Vector2.ZERO  # the way ahead (unit), Factorio x/y = Godot x/z
## For tests: the camera's ground centre each frame it was placed.
var centre := Vector3.ZERO


func _ready() -> void:
	process_priority = 1000  # after movers.gd has drawn the frame's poses


func _process(delta: float) -> void:
	step(delta)
	update_area()


func _exit_tree() -> void:
	if _placed:
		_resume[unit] = [Time.get_ticks_msec(), _dir, centre, _last]
	if area and world != null and is_instance_valid(world) and _area_sent.is_finite():
		world.release_pip_area()
		_area_sent = Vector2.INF


## The window's message said where the train is (machine_screen.gd, tr.pos in tiles).
func hear(at: Vector2) -> void:
	heard = at


## Keeps the loaded square round the view's centre (or the train's last heard position while its
## carriage isn't drawn), sent again as the centre moves a tile.
func update_area() -> void:
	if not area or unit == 0:
		return
	if world == null or not is_instance_valid(world):
		world = null
		if is_inside_tree():
			var w := get_tree().root.find_child("World", true, false)
			if w != null and w.has_method("set_pip_area"):
				world = w
		if world == null:
			return
	var c := Vector2(centre.x, centre.z) if _placed else heard
	if not c.is_finite() or (_area_sent.is_finite() and c.distance_to(_area_sent) < 1.0):
		return
	_area_sent = c
	world.set_pip_area(c, AREA_R)


## One frame: reads the carriage's drawn pose and places the camera. Returns false when there is
## no mover to follow (the window's messages aim it then).
func step(delta: float) -> bool:
	if old or cam == null or not is_instance_valid(cam) or unit == 0:
		return false
	if movers == null or not is_instance_valid(movers):
		movers = null
		var now := Time.get_ticks_msec()
		if is_inside_tree() and now - _looked_msec > 1000:  # a tree search at most once a second
			_looked_msec = now
			movers = get_tree().root.find_child("Movers", true, false)
		if movers == null:
			return false
	var p = movers.position_of(unit)
	if not (p is Vector3):
		_placed = false
		return false
	var at: Vector3 = p
	if not _placed and _resume.has(unit) and Time.get_ticks_msec() - int(_resume[unit][0]) <= RESUME_MSEC:
		# The window was rebuilt: go on from where the last follower was.
		var r: Array = _resume[unit]
		_resume.erase(unit)
		_dir = r[1]
		centre = r[2]
		_last = r[3]
		_placed = true
	if not _placed:
		# Opening: ahead the way the carriage faces (yaw 0 = north, -Z), at once: nothing to ease from.
		var yaw: float = movers.yaw_of(unit)
		_dir = Vector2(-sin(yaw), -cos(yaw))
		_last = at
		_placed = true
		place(at + Vector3(_dir.x * AHEAD, 0.0, _dir.y * AHEAD))
		return true
	var moved := Vector2(at.x - _last.x, at.z - _last.z)
	var flat := moved.length()
	var step_len := (at - _last).length()
	_last = at
	if flat > STILL:
		_dir = moved / flat
	var want := at + Vector3(_dir.x * AHEAD, 0.0, _dir.y * AHEAD)
	place(centre.move_toward(want, step_len + FLOOR * maxf(delta, 0.0)))
	return true


## Puts the camera above `look` (a ground point in Godot's space), looking down from the south.
func place(look: Vector3) -> void:
	centre = look
	var eye := look + Vector3(0.0, EYE_UP, EYE_SOUTH)
	cam.transform = Transform3D(Basis.looking_at(look - eye, Vector3.UP), eye)


## Whether this follower drives the camera now (the window's messages then leave it alone).
func following() -> bool:
	return _placed and not old
