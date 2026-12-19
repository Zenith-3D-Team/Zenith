extends RefCounted
## Belts far away drawn as stand-ins of a handful of triangles (docs/PERFORMANCE-AUDIT.md 4.1).
## Every belt tier, curve and underground end is Wube's printable belt, about 1,450 triangles a
## tile: at a busy base two thirds of the GPU's work, nearly all of it in triangles smaller than a
## pixel once the camera is pulled back. Where a tile is drawn smaller than FLAT_BELOW pixels at a
## chunk's nearest belt (from the camera's distance, field of view or orthographic size and the
## window's height up to MAX_LINES, so zooming, the field of view and the F6 view all count), the chunk's belts,
## undergrounds and splitters are drawn with their stand-ins instead, and in full again above
## FULL_ABOVE (the gap keeps a chunk at the edge from swapping back and forth).
##
## A stand-in is the model's top as flat cells on a few grid lines per kind (a straight belt: its
## two rails and its bed; a curve: those in arcs; an underground end: its hood in steps and the open
## bed; a splitter: a coarse grid), with walls down to whatever is lower beside them. Each cell
## takes the model's own surface (material) found on top there and its corners the model's own
## vertex data nearest them (part colours, occlusion, worn edges, the sprite's visibility), so the
## same materials draw it: the belt surface's slats and the tier's chevron scroll in the shader as
## on the full model, tiers keep their paint. The bed's top is the full model's (items on belts and
## far lane icons sit on it as before). Stand-ins cast no shadow; the full model's shadow stand-in
## (model_lods.gd) is hidden with it. They are made once per model on a worker thread; until then
## the full model is drawn.

const RtMarks := preload("res://scripts/debug/rt_marks.gd")
const ModelLods := preload("res://scripts/world/model_lods.gd")
const MaterialRows := preload("res://scripts/world/material_rows.gd")
const FrameBudget := preload("res://scripts/world/frame_budget.gd")
const ViewPriority := preload("res://scripts/world/view_priority.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const Switches := preload("res://scripts/switches.gd")
const Settings := preload("res://scripts/menu/settings.gd")

static var _native_inst: RefCounted = null
static var _native_mutex := Mutex.new()


static func _nat() -> RefCounted:
	_native_mutex.lock()
	if _native_inst == null:
		if OS.get_thread_caller_id() == OS.get_main_thread_id():
			NativeLibrary.ensure()
		if ClassDB.class_exists(&"ModelAssetsNative"):
			_native_inst = ClassDB.instantiate(&"ModelAssetsNative")
	_native_mutex.unlock()
	return _native_inst

## Pixels a tile is drawn at, at a chunk's nearest belt, below which its belts go flat, and above
## which they are drawn in full again. The default camera draws its farthest ground at about 28 px a
## tile in a 1080-pixel window, so belts stay whole there; at 20 px the belt's rails are a pixel wide
## and its rollers half one.
const FLAT_BELOW := 20.0
const FULL_ABOVE := 24.0
## Mid-detail 3D belt LOD thresholds (pixels per tile at a chunk's nearest belt, scaled by lod_scale).
const MID_BELOW := 44.0
const MID_FULL_ABOVE := 52.0
## Edge hysteresis guard (`--belt-lods-edge-guard=on|off`, default on):
## - Orthographic views get +/- ORTHO_HYST px hysteresis around FLAT_BELOW / MID_BELOW (small enough
##   that F6 at 21.5 px/tile still exits FLAT cleanly, while standing right on an edge stops flickering).
## - Perspective views widen each threshold's deadband by +/- EDGE_HYST_EXTRA px.
const ORTHO_HYST := 1.0
const EDGE_HYST_EXTRA := 1.0
const LOD_QUALITY_SCALE := {"low": 1.9, "medium": 1.0, "high": 0.85, "ultra": 0.70}
static var lod_scale := 1.0
## The tallest picture these thresholds count, in lines: a taller one is measured as if this tall,
## so 4K draws as many belt triangles as 1080p. Measured in real pixels, belts at 4K only went flat
## 171 tiles out, past the furthest default zoom, and stayed at 1,450 triangles a tile however far
## the camera went (docs/SHADER-PERFORMANCE-PLAN.md S4).
const MAX_LINES := 1080.0
## Entity types drawn with stand-ins far away.
const TYPES := {"transport-belt": true, "underground-belt": true, "linked-belt": true, "splitter": true, "lane-splitter": true}
## The keys of stand-in MultiMeshes in chunk_view.gd (_nodes[[model, MID / FLAT]]).
const MID := &"mid"
const FLAT := &"flat"
## Chunk belt LOD tiers (chunk_view.gd belt_lod).
const TIER_FULL := 0
const TIER_MID := 1
const TIER_FLAT := 2
## Jobs at once on worker threads.
const JOBS := 2
## Seconds between looks when the camera hasn't moved.
const CHECK_INTERVAL := 0.25
## Minimum deadband quantization step in tiles when `move_deadband` is active.
const DEADBAND_TILES := 4.0
## Minimum tracked belt chunks before time-slicing kicks in under FrameBudget.
const SLICE_MIN_CHUNKS := 64

## --no-belt-stand-ins: full belts everywhere (for comparing).
static var enabled := not (Switches.has("--no-belt-stand-ins"))
## --belt-mid-lod=off: disable 3D mid-detail belt LOD and restore 2-tier Full/Flat behavior.
static var mid_enabled := Switches.on("--belt-mid-lod")
## --belt-lods-every-frame: re-check belt stand-ins on every transform change instead of quantizing position.
static var move_deadband := not (Switches.has("--belt-lods-every-frame"))
## --belt-lods-slice=off: check every tracked belt chunk in a single frame instead of time-slicing.
static var slice_enabled := Switches.on("--belt-lods-slice")
## --belt-lods-edge-guard=off: restore legacy zero-hysteresis ortho transitions, narrower perspective deadband,
## and immediate belt LOD swap without keeping the previous visible mesh while async stand-ins build.
static var edge_guard := Switches.on("--belt-lods-edge-guard")
## Mesh -> its stand-in (ArrayMesh, empty until its job is done), or null: none (not a mesh it can make).
static var _stand_ins := {}
static var _mid_stand_ins := {}
static var _ready := {}  # stand-in -> true once it has its shape
static var _queue: Array = []  # [Job, stand-in, source mesh]
static var _running: Array = []  # [task id, Job, stand-in, source mesh]
## Chunks with belts (chunk_view.gd track/untrack): ChunkView -> true.
static var _chunks := {}
static var _dirty := false
static var _timer := 0.0
static var _last_view := []
static var _pass_todo: Array = []
static var _pass_next := 0
static var _pass_by_cam := true
static var _pass_at := Vector3.ZERO
static var _pass_cam: Camera3D
static var _pass_pixels := 0.0
static var _pass_ortho := false
static var _pass_ref_focal := 0.0
static var _pass_zoom_px := INF


## The plan a stand-in is made on: "s" straight, "l"/"r" curves, "u" underground ends, "x" splitters.
static func kind_of(proto_type: String, extra: Dictionary) -> String:
	match proto_type:
		"transport-belt":
			return str(extra.get("s", "s"))
		"underground-belt", "linked-belt":
			return "u"
	return "x"


## The stand-in for `mesh`, or null while it is being made (coming()) or when there is none.
static func stand_in(mesh: Mesh, kind: String) -> ArrayMesh:
	if not enabled or mesh == null:
		return null
	return _get_or_queue(mesh, kind, FLAT, _stand_ins)


## The 3D mid-detail stand-in for `mesh`, or null while it is being made (coming_mid()) or disabled.
static func mid_stand_in(mesh: Mesh, kind: String) -> ArrayMesh:
	if not enabled or not mid_enabled or mesh == null:
		return null
	return _get_or_queue(mesh, kind, MID, _mid_stand_ins)


static func _get_or_queue(mesh: Mesh, kind: String, detail: StringName, cache: Dictionary) -> ArrayMesh:
	if cache.has(mesh):
		var out: ArrayMesh = cache[mesh]
		if out == null or not _ready.has(out):
			return null
		_same_materials(out, mesh as ArrayMesh)
		return out
	var job := _job_for(mesh as ArrayMesh, kind, detail)
	var out: ArrayMesh = null
	if job != null:
		out = ArrayMesh.new()
		_queue.append([job, out, mesh])
	cache[mesh] = out
	return null


## Whether a stand-in for `mesh` is still to come (asked, not made yet).
static func coming(mesh: Mesh) -> bool:
	var out: ArrayMesh = _stand_ins.get(mesh)
	if out != null and not _ready.has(out):
		return true
	return coming_mid(mesh)


## Whether a mid-detail stand-in for `mesh` is still to come (asked, not made yet).
static func coming_mid(mesh: Mesh) -> bool:
	if not mid_enabled:
		return false
	var out: ArrayMesh = _mid_stand_ins.get(mesh)
	return out != null and not _ready.has(out)


## A model's materials may be swapped after its stand-in was made (material_rows.gd edits): the
## stand-in follows.
static func _same_materials(out: ArrayMesh, mesh: ArrayMesh) -> void:
	var from: PackedInt32Array = out.get_meta(&"f3d_from", PackedInt32Array())
	for i in out.get_surface_count():
		if i < from.size() and from[i] < mesh.get_surface_count():
			var m := mesh.surface_get_material(from[i])
			if out.surface_get_material(i) != m:
				out.surface_set_material(i, m)


static func track(cv) -> void:
	if not _chunks.has(cv):
		_chunks[cv] = true
		_dirty = true


static func untrack(cv) -> void:
	_chunks.erase(cv)


static func apply_lod_quality(quality: String, custom_distance := 0.0) -> void:
	var want: float
	if custom_distance > 0.0:
		want = clampf(ModelLods.LOD_DIST_REF / custom_distance, 0.4, 3.2)
	elif ModelLods.old_low_lod and quality.to_lower() == "low":
		want = 1.0
	else:
		want = float(LOD_QUALITY_SCALE.get(quality.to_lower(), 1.0))
	if not is_equal_approx(lod_scale, want):
		lod_scale = want
		_dirty = true


## Each frame (far_chunks.gd): finishes stand-ins made on workers, and sets each chunk with belts
## flat or full by how big a tile is drawn at its nearest belt.
static func update(world, cam: Camera3D, delta: float) -> void:
	_poll(world)
	_timer += delta
	var by_cam: bool = true if world == null or world.get("lod_by_camera") == null else bool(world.get("lod_by_camera"))
	if by_cam and cam == null:
		return
	var vp := cam.get_viewport() if cam != null and cam.is_inside_tree() else null
	# Real pixels: a window's visible rect is in the interface's units, which the UI scale divides.
	var size := Vector2(1920, 1080)
	if vp != null:
		size = Vector2((vp as Window).size) if vp is Window else vp.get_visible_rect().size
	elif world != null and world.is_inside_tree():
		size = world.get_viewport().get_visible_rect().size
	var scale := 1.0
	if vp != null and not Settings.temporal_scaling_mode(vp):
		scale = vp.scaling_3d_scale
	var at := Vector3.ZERO
	var view: Array
	var zoom_q := 0.0
	if not by_cam:
		var f: Vector2 = world.focus() if world != null and world.has_method("focus") else Vector2.ZERO
		at = Vector3(f.x, 0.0, f.y)
		if ViewPriority.char_lod_zoom and cam != null:
			var cam_d := ViewPriority.camera_zoom_distance(cam, f)
			if cam_d >= 48.0:
				zoom_q = floorf(cam_d / 8.0) * 8.0
		view = [(at / DEADBAND_TILES).round(), size, scale, enabled, mid_enabled, false, lod_scale, ViewPriority.char_lod_zoom, zoom_q]
		if zoom_q > 0.0 and cam != null:
			view.append_array([cam.projection, roundi(cam.fov * 10.0), roundi(cam.size * 10.0)])
	elif move_deadband:
		at = cam.global_position
		var step := clampf(floorf(at.y * 0.08 / 2.0) * 2.0, DEADBAND_TILES, 12.0)
		view = [(at / step).round(), step, cam.projection, roundi(cam.fov * 10.0), roundi(cam.size * 10.0),
			cam.keep_aspect, size, scale, enabled, mid_enabled, true, lod_scale]
	else:
		at = cam.global_position
		view = [cam.global_transform, cam.projection, cam.fov, cam.size, size, scale, enabled, mid_enabled, true, lod_scale]
	var slicing := _pass_next < _pass_todo.size()
	if not slicing and not _dirty and _timer < CHECK_INTERVAL and view == _last_view:
		return
	if _dirty or view != _last_view or (not slicing and _timer >= CHECK_INTERVAL):
		_timer = 0.0
		_dirty = false
		_last_view = view
		_pass_todo = _chunks.keys()
		_pass_next = 0
		_pass_by_cam = by_cam
		_pass_at = at
		_pass_cam = cam
		var keep_w := cam != null and cam.keep_aspect == Camera3D.KEEP_WIDTH
		_pass_pixels = view_pixels(size, scale, keep_w)
		_pass_ortho = by_cam and cam.projection == Camera3D.PROJECTION_ORTHOGONAL
		_pass_ref_focal = _pass_pixels / maxf(2.0 * tan(deg_to_rad(35.0 * 0.5)), 0.001)
		if not ViewPriority.char_lod_zoom or cam == null or zoom_q <= 0.0:
			_pass_zoom_px = INF
		elif cam.projection == Camera3D.PROJECTION_ORTHOGONAL:
			_pass_zoom_px = _pass_pixels / maxf(cam.size, 0.01)
		else:
			_pass_zoom_px = (_pass_pixels / maxf(2.0 * tan(deg_to_rad(clampf(cam.fov, 5.0, 170.0) * 0.5)), 0.001)) / maxf(zoom_q, 0.01)
	if _pass_next >= _pass_todo.size():
		_pass_todo = []
		_pass_next = 0
		_pass_cam = null
		FrameBudget.waiting(&"belt_lods", 0)
		return
	var use_slice := slice_enabled and not ModelLods.full_detail and _pass_todo.size() >= SLICE_MIN_CHUNKS
	var allow := 0x3fffffff
	if use_slice:
		allow = FrameBudget.grant(&"belt_lods")
		if FrameBudget.shared and allow <= 0:
			FrameBudget.waiting(&"belt_lods", _pass_todo.size() - _pass_next)
			return
	var t0 := Time.get_ticks_usec()
	var did := 0
	while _pass_next < _pass_todo.size():
		if use_slice and did > 0 and (did & 15) == 0 and Time.get_ticks_usec() - t0 >= allow:
			break
		var cv = _pass_todo[_pass_next]
		_pass_next += 1
		if not is_instance_valid(cv):
			_chunks.erase(cv)
			continue
		var px: float
		if not _pass_by_cam:
			var d := _pass_at.distance_to(_pass_at.clamp(cv.belt_bounds.position, cv.belt_bounds.end))
			px = minf(_pass_ref_focal / maxf(d, 0.01), _pass_zoom_px)
		else:
			if not is_instance_valid(_pass_cam):
				break
			px = tile_pixels(_pass_cam, _pass_at, _pass_pixels, cv.belt_bounds)
		cv.set_belt_lod(lod_at(px, cv.belt_lod, _pass_ortho) if enabled else TIER_FULL)
		did += 1
	if _pass_next >= _pass_todo.size():
		_pass_todo = []
		_pass_next = 0
		_pass_cam = null
	var rem := maxi(_pass_todo.size() - _pass_next, 0)
	if use_slice or did > 0:
		FrameBudget.spent(&"belt_lods", Time.get_ticks_usec() - t0, rem)


## The window's height (or width, for a camera keeping its width) as tile_pixels() counts it: the
## lines the world is really rendered at (`size` times the 3D scale, which Render scale and full
## screen's Resolution set), no more than MAX_LINES. The limit is on what is rendered, so 4K drawn at
## half scale is a 1080-line picture, not a 540-line one.
static func view_pixels(size: Vector2, scale: float, keep_width := false) -> float:
	var fit := minf(1.0, MAX_LINES / maxf(size.y * scale, 1.0))
	return (size.x if keep_width else size.y) * scale * fit


## Whether belts drawn at `px` pixels a tile go flat, from `was_flat`. An orthographic view has no
## gap when `edge_guard` is off (and +/- ORTHO_HYST px when on, small enough that Factorio's F6 view
## at 21.5 px/tile in 4K still exits flat cleanly).
static func flat_at(px: float, was_flat: bool, orthographic: bool, scale := -1.0) -> bool:
	var s := lod_scale if scale <= 0.0 else clampf(scale, 0.4, 3.2)
	var fb := FLAT_BELOW * s
	var fa := FULL_ABOVE * s
	if orthographic:
		if not edge_guard:
			return px < fb
		var oh := ORTHO_HYST * s
		if was_flat:
			return px <= fb + oh
		return px < fb - oh
	var eh := EDGE_HYST_EXTRA * s if edge_guard else 0.0
	if px > fa + eh:
		return false
	return px < fb - eh or was_flat


## Which belt LOD tier (0=full, 1=mid, 2=flat) to draw at `px` pixels a tile, from `was_tier`.
## When `edge_guard` is on, orthographic views use +/- ORTHO_HYST px hysteresis and perspective views
## widen each deadband by +/- EDGE_HYST_EXTRA px. When `mid_enabled` is false, collapses to 2-tier Full/Flat.
static func lod_at(px: float, was_tier: int, orthographic: bool, scale := -1.0) -> int:
	if not mid_enabled:
		return TIER_FLAT if flat_at(px, was_tier == TIER_FLAT, orthographic, scale) else TIER_FULL
	var s := lod_scale if scale <= 0.0 else clampf(scale, 0.4, 3.2)
	var fb := FLAT_BELOW * s
	var fa := FULL_ABOVE * s
	var mb := MID_BELOW * s
	var mfa := MID_FULL_ABOVE * s
	if orthographic:
		if not edge_guard:
			if px < fb:
				return TIER_FLAT
			if px < mb:
				return TIER_MID
			return TIER_FULL
		var oh := ORTHO_HYST * s
		if was_tier == TIER_FLAT:
			if px <= fb + oh:
				return TIER_FLAT
			return TIER_MID if px < mb else TIER_FULL
		if was_tier == TIER_MID:
			if px < fb - oh:
				return TIER_FLAT
			if px > mb + oh:
				return TIER_FULL
			return TIER_MID
		if px < fb - oh:
			return TIER_FLAT
		return TIER_MID if px < mb - oh else TIER_FULL
	var eh := EDGE_HYST_EXTRA * s if edge_guard else 0.0
	if px < fb - eh:
		return TIER_FLAT
	if px > mfa + eh:
		return TIER_FULL
	if was_tier == TIER_FLAT:
		return TIER_MID if px > fa + eh else TIER_FLAT
	if was_tier == TIER_MID:
		return TIER_MID
	return TIER_MID if px < mb - eh else TIER_FULL


## How many pixels tall one tile is drawn at the nearest point of `box`, for `pixels` from
## view_pixels().
static func tile_pixels(cam: Camera3D, at: Vector3, pixels: float, box: AABB) -> float:
	if cam.projection == Camera3D.PROJECTION_ORTHOGONAL:
		return pixels / maxf(cam.size, 0.001)
	var d := at.distance_to(at.clamp(box.position, box.end))
	return pixels / (2.0 * tan(deg_to_rad(cam.fov) * 0.5) * maxf(d, 0.01))


static func _poll(world) -> void:
	var done := false
	for i in range(_running.size() - 1, -1, -1):
		var entry: Array = _running[i]
		if not WorkerThreadPool.is_task_completed(entry[0]):
			continue
		WorkerThreadPool.wait_for_task_completion(entry[0])
		_running.remove_at(i)
		_commit(entry[1], entry[2], entry[3])
		done = true
	while _running.size() < JOBS and not _queue.is_empty():
		var next: Array = _queue.pop_front()
		_running.append([RtMarks.add_task((next[0] as Job).run, false, "belt stand-in"), next[0], next[1], next[2]])
	if not done:
		return
	if world == null:
		return
	for cv in _chunks.keys():
		if is_instance_valid(cv) and cv.belt_waiting:
			if world.has_method("redraw_view"):
				world.redraw_view(cv.coord)  # the stand-ins are read after the records' pass (chunk_view.gd)
			else:
				world.redraw(cv.coord)


## Quitting or leaving a game (main.gd _exit_tree): waits for the stand-ins being made on workers and puts them in
## (a task still running when Godot stops its renderer can wait for it for ever); the queue, not started, stays.
static func wait_running() -> void:
	for entry in _running:
		if int(entry[0]) >= 0:
			WorkerThreadPool.wait_for_task_completion(entry[0])
	for entry in _running:
		_commit(entry[1], entry[2], entry[3])
	_running.clear()


## Drops cached belt stand-ins and pending stand-in jobs for `mesh` on pack reload.
static func forget_mesh(mesh: Mesh) -> void:
	if mesh == null:
		return
	for i in range(_running.size() - 1, -1, -1):
		var entry: Array = _running[i]
		if entry[3] == mesh:
			if int(entry[0]) >= 0:
				WorkerThreadPool.wait_for_task_completion(int(entry[0]))
			_running.remove_at(i)
	for i in range(_queue.size() - 1, -1, -1):
		if (_queue[i] as Array)[2] == mesh:
			_queue.remove_at(i)
	var flat_si: Variant = _stand_ins.get(mesh)
	if flat_si is ArrayMesh:
		_ready.erase(flat_si)
	_stand_ins.erase(mesh)
	var mid_si: Variant = _mid_stand_ins.get(mesh)
	if mid_si is ArrayMesh:
		_ready.erase(mid_si)
	_mid_stand_ins.erase(mesh)


## Makes every stand-in asked for now, waiting for the workers (tests).
static func finish_all() -> void:
	while not _queue.is_empty() or not _running.is_empty():
		for entry in _running:
			WorkerThreadPool.wait_for_task_completion(entry[0])
			entry[0] = -1
		for entry in _running:
			_commit(entry[1], entry[2], entry[3])
		_running.clear()
		while _running.size() < JOBS and not _queue.is_empty():
			var next: Array = _queue.pop_front()
			_running.append([RtMarks.add_task((next[0] as Job).run, false, "belt stand-in"), next[0], next[1], next[2]])


static func _commit(job: Job, out: ArrayMesh, mesh: ArrayMesh) -> void:
	var from := PackedInt32Array()
	for s in job.out.size():
		var arrays: Array = job.out[s]
		if arrays.is_empty():
			continue
		out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays, [], {}, job.formats[s])
		out.surface_set_material(out.get_surface_count() - 1, mesh.surface_get_material(s))
		from.append(s)
	out.set_meta(&"f3d_from", from)
	out.resource_name = mesh.resource_name + (" (mid)" if job.detail == MID else " (far)")
	_ready[out] = true


## The job for a model, made from its arrays on the CPU (null: none kept, or bones).
## A modeller's textured belt gets none: a cell's corners copying the nearest vertex's UV smeared its
## texture over the steps, and its own models (a few hundred triangles a tile, not Wube's 1,450)
## have their own textured levels (model_lods.gd), which keep UV seams.
static func _job_for(mesh: ArrayMesh, kind: String, detail := FLAT) -> Job:
	if mesh == null or not mesh.has_meta(ModelLods.ARRAYS_META) or ModelLods.textured(mesh):
		return null
	var job := Job.new()
	job.kind = kind
	job.detail = detail
	job.box = mesh.get_aabb()
	job.nat = _nat()
	for i in mesh.get_surface_count():
		if mesh.surface_get_primitive_type(i) != Mesh.PRIMITIVE_TRIANGLES:
			return null
		var arrays := ModelLods.arrays_of(mesh, i)
		if arrays[Mesh.ARRAY_BONES] != null:
			return null
		job.surfaces.append(arrays)
		job.formats.append(mesh.surface_get_format(i) & ModelLods.CUSTOM_FORMATS)
		# Which of its materials (or rows of one merged material) are the moving belt surface.
		var material := mesh.surface_get_material(i)
		var belt := []
		var rows := MaterialRows.rows(material)
		for m in (rows if not rows.is_empty() else [material]):
			belt.append(m != null and str(m.resource_name).to_lower().contains("belt_surface"))
		job.belt_rows.append(belt)
	return job


## Builds one stand-in on a worker thread.
class Job:
	var kind := "s"
	var detail := FLAT
	var box := AABB()
	var nat: RefCounted = null
	## Per source surface: its arrays, its custom formats, which of its rows are belt surface.
	var surfaces: Array = []
	var formats: Array = []
	var belt_rows: Array = []
	## Per source surface: the stand-in's arrays ([] when nothing of it is on top).
	var out: Array = []

	func run() -> void:
		if nat != null:
			out = nat.call(&"belt_lod_build", kind, detail == MID, box, surfaces, belt_rows) as Array
		surfaces = []
