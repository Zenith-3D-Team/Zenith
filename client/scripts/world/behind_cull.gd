extends Node
## Chunks well outside what the camera sees are hidden (I18, owner: "direction based chunk culling"):
## the chunk's node, so its MultiMeshes, ground and merged far mesh leave the renderer's lists and
## the shadow passes, and are shown again as they were, nothing rebuilt, before the camera turns to
## them. Godot culls each MultiMesh by the view itself, but walks every one of them for the view and
## each shadow split; at a long view distance most of the square lies behind the camera or off its
## sides. world.gd builds the hidden chunks after the ones in view and skips their levels of detail.
##
## What stays drawn: the ground under the view's outline (the camera's frustum laid on the ground,
## out to the furthest loaded chunk) grown by MARGIN tiles, the ground whose casters can throw a
## shadow into the view (world.gd's shadow region), and KEEP_RINGS chunks round the focus; all as one
## convex outline. Each chunk row's drawn chunks are then one run, so a pass only touches the chunks
## whose row's run moved (the ends that came or went), not every chunk. The outline is worked out
## again when the camera moved more than MOVE tiles or turned more than TURN_DEGREES, or its lens or
## the window changed; the margin is wider than what those let through (at the far end it grows with
## the distance), so a chunk is shown before it can be seen. This node runs after every camera has moved for the frame
## (process_priority), so a quick turn shows the chunks the same frame.
##
## Off (everything shown) in the remote view (remote_fog.gd hides chunks there itself), while chunks
## are held (api.world.hold_chunks), while a screenshot loads its view (world.gd set_cover) and under
## full detail, in VR, and while another camera draws this world (a SubViewport with a camera: a train's
## view, the train overview's cards, an add-on's screenshot view); `--no-behind-cull` turns it off.

const ModelLods := preload("res://scripts/world/model_lods.gd")
const ViewPriority := preload("res://scripts/world/view_priority.gd")
const ViewAhead := preload("res://scripts/world/view_ahead.gd")
const GroundHeight := preload("res://scripts/world/ground_height.gd")
const Switches := preload("res://scripts/switches.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

static var _dh_nat: Object = null


static func _nat() -> Object:
	NativeLibrary.ensure()
	if _dh_nat == null and ClassDB.class_exists(&"DistantHorizonNative"):
		_dh_nat = ClassDB.instantiate(&"DistantHorizonNative")
	return _dh_nat

signal chunk_visibility_changed(c: Vector2i, drawn: bool)

const CHUNK := 32
const MARGIN := 64.0
const KEEP_RINGS := 2
const MOVE := 8.0
const MOVE_MIN_TIGHT := 4.0
const TURN_DEGREES := 3.0
const HIDE_PER_FRAME := 8
const HIDE_PER_FRAME_TIGHT := 32
const SHOW_COLLAR_CHUNKS := 3
const SHOW_PER_FRAME := 16
const SHOW_PER_FRAME_TIGHT := 24
const VIS_SIGNALS_PER_FRAME := 16
const CHAR_KEEP_COLLAR := 20.0

## Off with `--no-behind-cull` (read once, here).
static var enabled := not Switches.has("--no-behind-cull") and not OS.get_cmdline_args().has("--no-behind-cull")
## --behind-cull-hide=all: hide every off-view chunk in one frame as before.
static var slice_hide := not Switches.has("--behind-cull-hide=all")
## --behind-cull-show-slice=off: show every newly in-view chunk and emit visibility signals in one frame.
static var slice_show := Switches.on("--behind-cull-show-slice")
## P4 (owner: "it takes like 5 seconds after looking away from a dense area to gain FPS", "running often leaves a
## large amount of rendered items, chunks and LODs"): what leaves the view or the render distance is hidden at once,
## and freed later (world.gd). On: the hide queue drains farthest from the camera first for HIDE_USEC_FAST a frame
## (at least the old count), not a fixed count a frame (8, 32 tight: at a dense base's 15-20 FPS a half turn in first
## person took 10-40 frames, every queued chunk drawn meanwhile); and the chunks kept built past the square (world.gd
## WARM_RINGS: up to 6 rings, 1,000 chunks, past the render distance) count as outside the outline, so they are
## hidden as the square leaves them (Distant Horizon draws its own there) and shown again, nothing rebuilt, when it
## comes back; world.gd hides unloaded chunks for at least UNLOAD_HIDE_USEC a frame. `--unload-fast=off`: as before.
static var unload_fast := Switches.on("--unload-fast")
const HIDE_USEC_FAST := 3000

var world: Node3D
var _hidden := {}  # Vector2i -> ChunkView hidden here
var _to_hide := {}  # Vector2i -> ChunkView queued to hide a slice a frame
var _to_show := {}  # Vector2i -> ChunkView queued to reveal a slice a frame
var _show_order: Array[Vector2i] = []
var _show_dirty := false
var _vis_show_queue: Array[Vector2i] = []
var _vis_show_queued := {}  # Vector2i -> true
var _by_row := {}  # chunk row -> {chunk x: ChunkView}: the chunks world.gd made (added, removed)
var _runs := {}  # chunk row -> Vector2i(first, last) chunk x drawn under _hull (first > last: none)
var _hull := PackedVector2Array()
var _on := false
var _full := true
## Chunks kept drawn round viewpoints announced ahead (view_ahead.gd): within AHEAD_RINGS of each, so the
## Distant Horizon has handed them back (its grace frames and seam fade) before the camera cuts there.
const AHEAD_RINGS := 3
var _ahead_keep := {}
var _ahead_gen := -1
var _cam_at := Vector3(INF, INF, INF)
var _cam_back := Vector3.ZERO
var _cam_key: Array = []
var _turn_reveal := false
var passes := 0  # outlines worked out (for probes)
var _views: Array = []  # WeakRefs to SubViewports added to the tree (_other_view_open)
var _square := Rect2i()  # world.gd's square of chunks (unload_fast: nothing past it drawn; empty: no limit)


func _init() -> void:
	process_priority = 1000
	name = "BehindCull"


## Whether world.gd's chunk `c` is hidden here (behind the camera, off its sides).
func hidden(c: Vector2i) -> bool:
	return _hidden.has(c) or _to_hide.has(c) or _to_show.has(c)


## Whether chunk `c` is only queued to hide (hidden() already says so; a cancelled hide sends no signal).
func pending_hide(c: Vector2i) -> bool:
	return _to_hide.has(c)


func hidden_count() -> int:
	return _hidden.size()


func is_active() -> bool:
	return _on


func other_view_open() -> bool:
	return _other_view_open()


## world.gd made a chunk: hidden at once when it lies outside the outline.
func added(c: Vector2i, cv: Node3D) -> void:
	var row: Dictionary = _by_row.get(c.y, {})
	if row.is_empty():
		_by_row[c.y] = row
	row[c.x] = cv
	if not _runs.has(c.y):
		_runs[c.y] = _run(c.y)
	if _on and not _inside(c.x, _runs[c.y]):
		_hide(c, cv)


## world.gd let a chunk go (it hides and frees it itself).
func removed(c: Vector2i) -> void:
	_hidden.erase(c)
	_to_hide.erase(c)
	_to_show.erase(c)
	_vis_show_queued.erase(c)
	var row: Dictionary = _by_row.get(c.y, {})
	row.erase(c.x)
	if row.is_empty():
		_by_row.erase(c.y)
		_runs.erase(c.y)


## world.gd forgot its chunks (another surface, a new game).
func reset() -> void:
	_hidden.clear()
	_to_hide.clear()
	_to_show.clear()
	_show_order.clear()
	_show_dirty = false
	_vis_show_queue.clear()
	_vis_show_queued.clear()
	_by_row.clear()
	_runs.clear()
	_turn_reveal = false
	_full = true


func _ready() -> void:
	get_tree().node_added.connect(_on_node_added)


## SubViewports are watched as they come: one with a camera drawing this world (a train's view, the
## train overview's cards, an add-on's screenshot view) may look where the main camera doesn't.
func _on_node_added(n: Node) -> void:
	if n is SubViewport and not _views.any(func(w: WeakRef) -> bool: return w.get_ref() == n):  # (moved to another parent: once)
		_views.append(weakref(n))


## Whether another camera draws this world now: then nothing is hidden.
func _other_view_open() -> bool:
	var main_world: World3D = world.get_viewport().find_world_3d()
	for i in range(_views.size() - 1, -1, -1):
		var vp = (_views[i] as WeakRef).get_ref()
		if vp == null:
			_views.remove_at(i)
			continue
		var sub := vp as SubViewport
		if not sub.is_inside_tree() or sub.get_camera_3d() == null or sub.find_world_3d() != main_world:
			continue
		var holder := sub.get_parent()
		if holder is CanvasItem and not (holder as CanvasItem).is_visible_in_tree():
			continue
		return true
	return false


func _process(_delta: float) -> void:
	if world == null or not world.is_inside_tree():
		return
	var cam := world.get_viewport().get_camera_3d()
	var active: bool = enabled and cam != null and not world.remote_view and not world.hold and not world.has_cover() \
		and not ModelLods.full_detail and not world.get_viewport().use_xr and not _other_view_open()
	if not active:
		if _on:
			_on = false
			_show_all()
		return
	if not _on:
		_on = true
		_full = true
	if ViewAhead.generation != _ahead_gen or (not _ahead_keep.is_empty() and not ViewAhead.active()):
		_ahead_gen = ViewAhead.generation
		_ahead_keep.clear()
		for p: Vector3 in ViewAhead.points():
			var pc := Vector2i(floori(p.x / CHUNK), floori(p.z / CHUNK))
			for dy in range(-AHEAD_RINGS, AHEAD_RINGS + 1):
				for dx in range(-AHEAD_RINGS, AHEAD_RINGS + 1):
					_ahead_keep[pc + Vector2i(dx, dy)] = true
		_full = true
	var at := cam.global_position
	var back := cam.global_transform.basis.z
	var tight := ViewPriority.tight_cull
	var hr := GroundHeight.lift_range() if tight else Vector2.ZERO
	_square = world.square_chunks() if unload_fast and world.has_method("square_chunks") else Rect2i()
	var key := [cam.projection, cam.fov, cam.size, cam.near, cam.far, world.get_viewport().get_visible_rect().size,
		world.stream_center(), world.view_radius, world.loaded_reach(), tight, hr, _square]
	var move_step := MOVE
	if tight:
		var ground_y := GroundHeight.at(at.x, at.z)
		var cam_h := maxf(at.y - ground_y, 4.0)
		move_step = clampf(cam_h * 0.2, MOVE_MIN_TIGHT, MOVE)
	if not _full and key == _cam_key and at.distance_to(_cam_at) < move_step and back.dot(_cam_back) > cos(deg_to_rad(TURN_DEGREES)):
		_drain_show()
		_drain_vis_signals()
		_drain_hide()
		return
	var turn_reveal := _cam_back != Vector3.ZERO and back.dot(_cam_back) < cos(deg_to_rad(15.0))
	_turn_reveal = turn_reveal
	_cam_key = key
	_cam_at = at
	_cam_back = back
	_hull = _outline(cam)
	passes += 1
	var ready_cb: Callable = world.get("dh_handoff_ready") if world.get("dh_handoff_ready") != null else Callable()
	var dh_handoff := ready_cb.is_valid() and bool(world.get("dh_handoff"))
	var deltas: Array = _nat().call("cull_scan_rows", _hull, _by_row, _runs, _square, _full, dh_handoff, ready_cb)
	var show_xy: PackedInt32Array = deltas[0]
	for si in range(0, show_xy.size(), 2):
		var sc := Vector2i(show_xy[si], show_xy[si + 1])
		_set_drawn(sc, _by_row[sc.y][sc.x], true)
	var hide_xy: PackedInt32Array = deltas[1]
	for hi in range(0, hide_xy.size(), 2):
		var hc := Vector2i(hide_xy[hi], hide_xy[hi + 1])
		_set_drawn(hc, _by_row[hc.y][hc.x], false)
	_turn_reveal = false
	_full = false
	_drain_show()
	_drain_vis_signals()
	_drain_hide()


## The view's outline on the ground (x, z in tiles; a closed convex polygon, Geometry2D's).
func _outline(cam: Camera3D) -> PackedVector2Array:
	var focus_chunk: Vector2i = world.stream_center()
	var hr: Vector2 = GroundHeight.lift_range()
	var has_fpos := world.has_method("focus")
	var fpos: Vector2 = world.focus() if has_fpos else Vector2.ZERO
	return _nat().call("cull_outline", cam, focus_chunk, int(world.loaded_reach()), ViewPriority.tight_cull,
		hr.x - 4.0, hr.y + 20.0, fpos, world.shadow_outline(), has_fpos)


## The chunk x run of row `y` inside _hull: Vector2i(first, last), first > last when none.
func _run(y: int) -> Vector2i:
	var ready_cb: Callable = world.get("dh_handoff_ready") if world.get("dh_handoff_ready") != null else Callable()
	var dh_handoff := ready_cb.is_valid() and bool(world.get("dh_handoff"))
	return _nat().call("cull_run_for_row", _hull, y, _square, dh_handoff, ready_cb)


static func _inside(x: int, run: Vector2i) -> bool:
	return x >= run.x and x <= run.y


## A row's run moved from `was` to `now`: only the chunks between the old and new ends change.
func _settle(y: int, row: Dictionary, was: Vector2i, now: Vector2i) -> void:
	var lo := mini(was.x, now.x)
	var hi := maxi(was.y, now.y)
	if was.x > was.y:
		lo = now.x
		hi = now.y
	elif now.x > now.y:
		lo = was.x
		hi = was.y
	# Fewer chunks in the row than cells to look at (a run out to the horizon): the row's chunks.
	if hi - lo + 1 > row.size() * 2:
		for x: int in row:
			if _inside(x, was) != _inside(x, now):
				_set_drawn(Vector2i(x, y), row[x], _inside(x, now))
		return
	for x in range(lo, hi + 1):
		if _inside(x, was) != _inside(x, now) and row.has(x):
			_set_drawn(Vector2i(x, y), row[x], _inside(x, now))


func _is_near_collar(c: Vector2i) -> bool:
	var cam_chunk := Vector2i(floori(_cam_at.x / CHUNK), floori(_cam_at.z / CHUNK)) if _cam_at.x != INF else Vector2i.ZERO
	if maxi(absi(c.x - cam_chunk.x), absi(c.y - cam_chunk.y)) <= SHOW_COLLAR_CHUNKS:
		return true
	if world != null and world.has_method("stream_center"):
		var fc: Vector2i = world.stream_center()
		if maxi(absi(c.x - fc.x), absi(c.y - fc.y)) <= SHOW_COLLAR_CHUNKS:
			return true
	return false


func _set_drawn(c: Vector2i, cv: Node3D, drawn: bool) -> void:
	if not is_instance_valid(cv):
		return
	if not drawn and _ahead_keep.has(c):
		drawn = true
	if drawn:
		_to_hide.erase(c)
		if _hidden.has(c):
			var near_collar := _is_near_collar(c)
			if not slice_show or near_collar or _turn_reveal:
				_hidden.erase(c)
				_to_show.erase(c)
				cv.visible = true
				_shown(c)
				if _turn_reveal and slice_show and not near_collar:
					if not _vis_show_queued.has(c):
						_vis_show_queued[c] = true
						_vis_show_queue.append(c)
				else:
					_vis_show_queued.erase(c)
					chunk_visibility_changed.emit(c, true)
			elif not _to_show.has(c):
				_to_show[c] = cv
				_show_dirty = true
	else:
		_to_show.erase(c)
		_vis_show_queued.erase(c)
		if not _hidden.has(c) and cv.visible:
			if slice_hide:
				_to_hide[c] = cv
			else:
				_hide(c, cv)


func _drain_show() -> void:
	if _to_show.is_empty():
		return
	if _show_dirty or _show_order.is_empty():
		var cam_chunk := Vector2i(floori(_cam_at.x / CHUNK), floori(_cam_at.z / CHUNK)) if _cam_at.x != INF else Vector2i.ZERO
		var sorted_show: Array = _nat().call("sort_chunks_by_dist", _to_show.keys(), cam_chunk, false)
		_show_order.assign(sorted_show)
		_show_dirty = false
	var limit := SHOW_PER_FRAME_TIGHT if ViewPriority.tight_cull else SHOW_PER_FRAME
	var n := 0
	var idx := 0
	while idx < _show_order.size():
		var c: Vector2i = _show_order[idx]
		idx += 1
		if not _to_show.has(c):
			continue
		var cv = _to_show[c]
		_to_show.erase(c)
		_hidden.erase(c)
		if not is_instance_valid(cv):
			continue
		(cv as Node3D).visible = true
		_shown(c)
		if not slice_show:
			_vis_show_queued.erase(c)
			chunk_visibility_changed.emit(c, true)
		elif not _vis_show_queued.has(c):
			_vis_show_queued[c] = true
			_vis_show_queue.append(c)
		n += 1
		if slice_show and n >= limit and not ViewAhead.cut_recent():
			break
	if idx >= _show_order.size():
		_show_order.clear()
	elif idx > 0:
		_show_order = _show_order.slice(idx)


func _drain_vis_signals() -> void:
	if _vis_show_queue.is_empty():
		return
	var sent := 0
	var idx := 0
	while idx < _vis_show_queue.size():
		var c: Vector2i = _vis_show_queue[idx]
		idx += 1
		if not _vis_show_queued.has(c):
			continue
		_vis_show_queued.erase(c)
		if _hidden.has(c):
			continue
		if world != null and not world.chunks.has(c):
			continue
		chunk_visibility_changed.emit(c, true)
		sent += 1
		if slice_show and sent >= VIS_SIGNALS_PER_FRAME and not ViewAhead.cut_recent():
			break
	if idx >= _vis_show_queue.size():
		_vis_show_queue.clear()
	elif idx > 0:
		_vis_show_queue = _vis_show_queue.slice(idx)


func _drain_hide() -> void:
	if _to_hide.is_empty():
		return
	var n := 0
	var limit := HIDE_PER_FRAME_TIGHT if ViewPriority.tight_cull else HIDE_PER_FRAME
	var order: Array = _to_hide.keys()
	var t0 := Time.get_ticks_usec()
	if unload_fast and slice_hide and order.size() > limit:
		# Farthest from the camera first (the most of the view's distance gone soonest).
		var cam_chunk := Vector2i(floori(_cam_at.x / CHUNK), floori(_cam_at.z / CHUNK)) if _cam_at.x != INF else Vector2i.ZERO
		order = _nat().call("sort_chunks_by_dist", order, cam_chunk, true)
	for c: Vector2i in order:
		var cv: Node3D = _to_hide[c]
		_to_hide.erase(c)
		if is_instance_valid(cv):
			_hide(c, cv)
			n += 1
			if slice_hide and n >= limit and (not unload_fast or Time.get_ticks_usec() - t0 >= HIDE_USEC_FAST):
				break


func _hide(c: Vector2i, cv: Node3D) -> void:
	_to_show.erase(c)
	_vis_show_queued.erase(c)
	if not cv.visible:
		return  # hidden by someone else (being freed): not ours to show again
	cv.visible = false
	_hidden[c] = cv
	chunk_visibility_changed.emit(c, false)


func _show_all() -> void:
	_to_hide.clear()
	_to_show.clear()
	_show_order.clear()
	_show_dirty = false
	for c: Vector2i in _vis_show_queue:
		if not _vis_show_queued.has(c):
			continue
		_vis_show_queued.erase(c)
		if not _hidden.has(c) and (world == null or world.chunks.has(c)):
			chunk_visibility_changed.emit(c, true)
	_vis_show_queue.clear()
	_vis_show_queued.clear()
	for c: Vector2i in _hidden:
		var cv = _hidden[c]
		if is_instance_valid(cv):
			cv.visible = true
			_shown(c)
			chunk_visibility_changed.emit(c, true)
	_hidden.clear()
	_runs.clear()


## A chunk shown again: world.gd picks its levels of detail (kept while hidden) without a fade.
func _shown(c: Vector2i) -> void:
	if world.has_method("chunk_shown"):
		world.chunk_shown(c)
