extends RefCounted
## Levels of detail ready when the camera cuts (`--cut-lods=old` for the behaviour before).
##
## The systems that pick a level by the distance to the camera switch under a per-frame budget, with a
## cross-fade or with hysteresis (models' levels: world.gd's bands, LOD_SWITCH_CAP and the `lods` budget;
## far merges: far_chunks.gd's decide pass, a slice a frame every CHECK_INTERVAL; the cliff wall's levels
## follow the far merges). After a hard cut to a place tens or hundreds of tiles away they were still set
## for the old place and caught up over the next frames: the first frame of a shot drew far stand-ins up
## close. Two ways out, both here:
##
## - A viewpoint announced ahead (api.world.prepare_view, a shot knows its cuts): until it is released or
##   runs out, those systems measure every chunk to the nearer of the camera and each announced point,
##   so the place the camera will cut to is at its levels (made under the usual budgets, no hitch) before
##   the camera gets there. The old place stays at its levels too, as long as the camera is there.
## - A cut seen (the camera more than JUMP_TILES from where its last velocity put it this frame: cam-spike F1;
##   `--cut-detect=old` more than JUMP_TILES from where it was, so fast continuous motion cut too) or announced
##   (api.world.mark_cut):
##   that frame's levels are picked without the budgets and without cross-fades (one slower frame, hidden
##   by the cut itself), so the first frame drawn is right whatever was announced.

const Switches := preload("res://scripts/switches.gd")
const GroundHeight := preload("res://scripts/world/ground_height.gd")

## Off with `--cut-lods=old`: no announced viewpoints, no settle at a cut (the API calls are taken and ignored).
static var on := not Switches.has("--cut-lods=old")
## The camera moving further than this in one frame is a cut (tiles): from where its last velocity put it
## (`--cut-detect=old`: from where it was).
const JUMP_TILES := 32.0
## cam-spike F1: a cut only where the camera really jumps (off with `--cut-detect=old`: a cut whenever it moved
## JUMP_TILES in one frame, so a 128 tiles/s flight through a 250 ms frame, a long blend's middle or the rig's
## glide from far off cut every frame and settled the whole world each time).
static var detect_predicted := not Switches.has("--cut-detect=old")
## After a cut seen, none seen again for this long (an announced one still is): a glide's first steps.
const CUT_QUIET_MSEC := 500
## The camera's last step (tiles, zero after a cut or a stop) and the two frames' lengths before this one (s).
static var _step := Vector3.ZERO
static var _dt_prev := 0.0
static var _dt_prev2 := 0.0
static var _last_seen_msec := -1000000
## An announced viewpoint moving less than this keeps its generation (systems don't look again for it).
const MOVE_AGAIN := 8.0
## The most seconds a viewpoint is kept without being announced again.
const MAX_SECONDS := 30.0

## key -> [position: Vector3, look: Vector3, until_msec: int]
static var _points := {}
## Changes whenever the announced viewpoints do (added, moved by MOVE_AGAIN, released or run out).
static var generation := 0
static var _cut_asked := false
static var _frame := -1
static var _cut := false
static var _last_cam := Vector3.INF
## Cuts seen (tests, probes), and the process frame of the last one (systems run before world.gd in a frame
## see it the frame after).
static var cuts := 0
## This frame's cut_now() saw a cut, whether or not `on` (`--cut-shots`: the old behaviour's pictures too).
static var seen := false
static var last_cut_frame := -10


## Announces a viewpoint the camera will cut to: `pos` the camera, `look` what it looks at (tiles,
## Godot's axes), kept `seconds` (at most MAX_SECONDS) unless announced again or released first.
static func prepare(key: String, pos: Vector3, look: Vector3, seconds: float) -> void:
	if not on:
		return
	var until := Time.get_ticks_msec() + int(clampf(seconds, 0.0, MAX_SECONDS) * 1000.0)
	var was: Variant = _points.get(key)
	if was == null or (was[0] as Vector3).distance_to(pos) > MOVE_AGAIN or (was[1] as Vector3).distance_to(look) > MOVE_AGAIN:
		_points[key] = [pos, look, until]
		generation += 1
	else:
		was[2] = until


## Lets an announced viewpoint go (or every one, key "").
static func release(key: String) -> void:
	if key == "":
		if not _points.is_empty():
			_points.clear()
			generation += 1
		return
	if _points.erase(key):
		generation += 1


## The next frame is a cut, whether or not the camera moves far.
static func mark_cut() -> void:
	_cut_asked = true


static func active() -> bool:
	_expire()
	return on and not _points.is_empty()


## The announced cameras' places (none while off).
static func points() -> Array[Vector3]:
	var out: Array[Vector3] = []
	if not active():
		return out
	for k in _points:
		out.append(_points[k][0])
	return out


## The announced look points on the ground (x, z).
static func looks() -> Array[Vector2]:
	var out: Array[Vector2] = []
	if not active():
		return out
	for k in _points:
		var l: Vector3 = _points[k][1]
		out.append(Vector2(l.x, l.z))
	return out


static func _expire() -> void:
	if _points.is_empty():
		return
	var now := Time.get_ticks_msec()
	for k in _points.keys():
		if int(_points[k][2]) < now:
			_points.erase(k)
			generation += 1


## Whether this frame is a cut: the camera jumped since the last frame, or one was announced. Worked out
## once a frame (the first caller's camera), so every system asking this frame gets the same answer.
## `delta` the frame's seconds (the camera's velocity carries it on that far before a jump is measured).
static func cut_now(camera_pos: Vector3, delta := -1.0) -> bool:
	var f := Engine.get_process_frames()
	if f == _frame:
		return _cut
	_frame = f
	var jumped := jumped_from(_last_cam, camera_pos, delta)
	if detect_predicted:
		if jumped and not _cut_asked:
			var now := Time.get_ticks_msec()
			if now - _last_seen_msec < CUT_QUIET_MSEC:
				jumped = false  # (moving on from a cut: its motion counts as velocity from here)
			else:
				_last_seen_msec = now
		if jumped or _cut_asked or _last_cam == Vector3.INF or camera_pos == Vector3.INF or delta <= 0.0:
			_step = Vector3.ZERO
		else:
			_step = camera_pos - _last_cam
		_dt_prev2 = _dt_prev
		_dt_prev = delta
	_last_cam = camera_pos
	seen = jumped or _cut_asked
	_cut = on and seen
	_cut_asked = false
	if _cut:
		cuts += 1
		last_cut_frame = f
	return _cut


## Whether the camera at `pos` jumped from `last` this frame (`delta` s): past JUMP_TILES from where its last step
## carried it on (`--cut-detect=old`: from `last`). The step is scaled by this frame's length over the last's (whoever
## moves the camera ran before the world this frame), by the last frame's over the one before (it ran after: the
## world sees its step a frame late), or kept as it was; the nearest of the three counts.
static func jumped_from(last: Vector3, pos: Vector3, delta: float) -> bool:
	if last == Vector3.INF or pos == Vector3.INF:
		return false
	var off := pos.distance_to(last)
	if not detect_predicted or _step == Vector3.ZERO:
		return off > JUMP_TILES
	off = minf(off, pos.distance_to(last + _step))
	if delta > 0.0 and _dt_prev > 0.0:
		off = minf(off, pos.distance_to(last + _step * (delta / _dt_prev)))
	if _dt_prev > 0.0 and _dt_prev2 > 0.0:
		off = minf(off, pos.distance_to(last + _step * (_dt_prev / _dt_prev2)))
	return off > JUMP_TILES


## Whether a cut was seen this frame or the one before (for systems that run before world.gd's look).
static func cut_recent() -> bool:
	return Engine.get_process_frames() - last_cut_frame <= 1


## Of `at` and the announced cameras, the one nearest the box [lo, hi] (Godot's axes).
static func nearest(at: Vector3, lo: Vector3, hi: Vector3) -> Vector3:
	if _points.is_empty() or not on:
		return at
	var best := at
	var best_d := at.distance_squared_to(at.clamp(lo, hi))
	for p: Vector3 in points():
		var d := p.distance_squared_to(p.clamp(lo, hi))
		if d < best_d:
			best_d = d
			best = p
	return best


## cam-spike F2: a cut settles at once only the chunks in the camera's view (and round the camera); the rest go
## through the usual budgets and switch cap over the next frames, nearest first, without cross-fades.
## `--cut-settle=whole`: every chunk in the cut's frame, as before.
static var settle_view := not Switches.has("--cut-settle=whole")
## Chunks round the camera's own always settled with the view (rings).
const SETTLE_RINGS := 1
## The chunks after a cut that were outside its view switch without cross-fades for this long.
const SETTLE_REST_MSEC := 2000


## Of `coords` (chunk coordinates, `size` tiles a side), those whose box (ground to the hills' highest plus
## 24 tiles of buildings) is in `cam`'s view, and those within SETTLE_RINGS of the camera's chunk: c -> true.
static func view_chunks(cam: Camera3D, coords: Array, size: float) -> Dictionary:
	var out := {}
	if cam == null:
		return out
	var planes: Array[Plane] = cam.get_frustum()
	var hr := GroundHeight.lift_range()
	var y0 := hr.x - 4.0
	var y1 := hr.y + 24.0
	var cp := cam.global_position
	var cc := Vector2i(floori(cp.x / size), floori(cp.z / size))
	for c: Vector2i in coords:
		if maxi(absi(c.x - cc.x), absi(c.y - cc.y)) <= SETTLE_RINGS:
			out[c] = true
			continue
		var x0 := c.x * size
		var z0 := c.y * size
		var inside := true
		for pl: Plane in planes:
			# The box's corner furthest behind the plane (Godot's frustum planes face outwards).
			var p := Vector3(x0 if pl.normal.x > 0.0 else x0 + size, y0 if pl.normal.y > 0.0 else y1,
				z0 if pl.normal.z > 0.0 else z0 + size)
			if pl.distance_to(p) > 0.0:
				inside = false
				break
		if inside:
			out[c] = true
	return out


## Back as at start (a game ended, tests).
static func reset() -> void:
	_points.clear()
	generation += 1
	_cut_asked = false
	_cut = false
	_frame = -1
	_last_cam = Vector3.INF
	_step = Vector3.ZERO
	_dt_prev = 0.0
	_dt_prev2 = 0.0
	_last_seen_msec = -1000000
