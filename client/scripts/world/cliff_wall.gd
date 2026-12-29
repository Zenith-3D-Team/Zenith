extends RefCounted
## Nauvis's cliffs as one generated wall a chunk (off by default: Placeholders' cliff models
## are drawn; Settings > Graphics > "Cliffs as one wall" or `--cliff-wall=on` for the wall).
##
## A Factorio cliff is a chain of entities on a 4x4-tile grid, each running from the middle of one edge of
## its cell to another (model_library.gd CLIFF_PIECES), the high ground on its left. The Placeholders
## pack draws each with one of five pieces and their variants (tools/models/nature/build_nauvis.py); here a
## wall (the look of the older pieces, tools/models/nature/cliffs.py) is generated per cell instead: the shared body (WALL_PROFILE swept
## along the cell's line), blocks of uneven width standing shoulder to shoulder with a ragged top line,
## shorter blocks in front, pale crest stones and a scree apron. Each cell is seeded by its position and
## each joint (the block standing across a cell's edge, and the body's cross-section there) by the edge's
## position, so two neighbours build the same cross-section at their shared edge and weld without either
## knowing the other: nothing walks the chain. The vertices stand `y` tiles over their model's ground as a
## piece's do, and the material's `ground_low` seats them in the terrace (ground_height.gdshaderinc
## ground_lift_cliff: the foot on the low ground, the top row on the high ground).
##
## Built per chunk on a WorkerThreadPool task (chunk_view.gd hands over its cliff cells after each
## build), put in under the frame budget (`cliff_wall`), three levels of detail picked per chunk by the
## distance to its nearest point, one shadow stand-in (the coarsest level, shadow_stand_in's low ground
## material) and, while a far merge stands for the chunk (far_chunks.gd), nothing: the merge draws the
## pack's pieces seated by the same rule. A pack other than Placeholders that draws Nauvis's cliffs wins
## (its pieces as before); other planets' cliffs are their pieces as before.

const FreeLater := preload("res://scripts/world/free_later.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const ModelLods := preload("res://scripts/world/model_lods.gd")
const GroundHeight := preload("res://scripts/world/ground_height.gd")
const FrameBudget := preload("res://scripts/world/frame_budget.gd")
const Switches := preload("res://scripts/switches.gd")
const JobPool := preload("res://scripts/world/job_pool.gd")
const RenderReads := preload("res://scripts/world/render_reads.gd")
const ViewAhead := preload("res://scripts/world/view_ahead.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

static var _nat_lock := Mutex.new()
static var _nat: Object = null


static func _native() -> Object:
	if _nat != null:
		return _nat
	_nat_lock.lock()
	if _nat == null:
		if not ClassDB.class_exists(&"CliffWallNative"):
			NativeLibrary.ensure()
		if ClassDB.class_exists(&"CliffWallNative"):
			_nat = ClassDB.instantiate(&"CliffWallNative")
	_nat_lock.unlock()
	return _nat

## The wall instead of the pieces: off by default (the setting, set_on()); `--cliff-wall=off` gives the
## pieces whatever the setting says, `--cliff-wall=on` the wall.
static var arg_on := Switches.has("--cliff-wall=on")
static var arg_off := not Switches.on("--cliff-wall")
static var on := arg_on

## The prototype the wall draws (Nauvis's cliffs).
const PROTO := "cliff"
## As tools/models/nature/cliffs.py: the tallest rock over its ground, the body's cross-section (offset
## towards the face, height / HEIGHT) from the high side to the scree apron (segments from APRON on), the
## joint block's cross-section and how far it reaches into each cell.
const HEIGHT := 2.5
## The apron reaches 2.6 tiles out, over the whole of Terrain Elevation's low-side ramp (its 2-tile texels
## put the step's slope up to 2.2 tiles either side of the line), its outer edge tucked under the ground.
const PROFILE: Array[Vector2] = [Vector2(-1.5, 0.0), Vector2(-1.0, 0.2), Vector2(-0.55, 0.52), Vector2(-0.25, 0.7),
	Vector2(0.1, 0.72), Vector2(0.4, 0.42), Vector2(0.64, 0.14), Vector2(1.05, 0.05), Vector2(1.58, 0.0),
	Vector2(2.25, -0.04)]
const APRON := 6
## The body's quads from this cross-section point on: the back ones lie under the deck.
const BODY_FROM := 3
## The flat top (deck) behind the face, covering the high side's ramp: its cross-section from a fascia
## under the blocks' caps, the stepped craggy top (DECK_Y: the seat grows a vertex by terrace / 2, so 2 tiles over the
## low ground land exactly on a terrace's top when the terrace is 2 tiles or more), to a back lip tucked
## under the high ground (y < 0: ground_lift_cliff_wall puts it 0.1 into the ground). Without a terrace
## the deck is a stepped plateau with its back dropping to the ground.
const DECK_Y := 2.0
const DECK: Array[Vector2] = [Vector2(0.1, 1.2), Vector2(0.02, 2.02), Vector2(-0.48, 2.0), Vector2(-1.05, 1.94),
	Vector2(-1.62, 1.8), Vector2(-2.28, -0.3)]
const JOINT: Array[Vector2] = [Vector2(-0.32, -0.03), Vector2(0.58, -0.03), Vector2(0.34, 0.8), Vector2(0.14, 0.86),
	Vector2(-0.32, 0.82)]
const JOINT_W := 0.3
## The body's rings along a cell at each level (16 divisible by the rest, so the coarser levels' rings
## are the finest level's own and keep its jitter).
const RINGS := [16, 8, 4]
const LEVELS := 3
## Colours from Factorio 2.1's Nauvis cliff sprites (darker weathered sandstone, scree & rim outcrops).
const ROCK := Color("#5f452a")
const SCREE := Color("#483521")
const CREST := Color("#6c5337")
## Where each level hands over to the next: tiles from the camera to the wall's nearest point, times the
## Level of detail setting's distance scale (model_lods.gd), with HYSTERESIS tiles either way.
const LEVEL_FROM := [0.0, 40.0, 96.0]
const HYSTERESIS := 4.0
## How worn a block's chamfered front edge is drawn (UV2.x: the material's bright worn edges; 1 read as a
## pale band on every block).
const EDGE_WEAR := 0.3
## Worker jobs at once.
const JOBS := 2
## Edge directions: an orientation's words, and each edge's midpoint from its cell's centre.
const EDGES := {"north": 0, "east": 1, "south": 2, "west": 3, "none": -1}
const EDGE_OFF: Array[Vector2] = [Vector2(0.0, -2.0), Vector2(2.0, 0.0), Vector2(0.0, 2.0), Vector2(-2.0, 0.0)]


## A chunk's wall (chunk_view.gd `wall`).
class State:
	## The cells last asked for (their hash) and the build that goes with them.
	var sig := 0
	var serial := 0
	var cells: Array = []
	## Drawn: a holder under the chunk, a MeshInstance3D a level and the shadow stand-in.
	var holder: Node3D
	var levels: Array[MeshInstance3D] = []
	var shadow: MeshInstance3D
	var level := -1
	var aabb := AABB()
	var triangles := 0


## One chunk's cells built off the main thread: the arrays of each level.
class Job:
	var cv  # chunk_view.gd
	var serial := 0
	var cells: Array = []
	var arrays: Array = []  # per level: Array (Mesh.ARRAY_MAX) or [] when empty
	var triangles := 0
	var usec := 0


## A job's cells built at every level (on a worker).
static func run_job(job: Job) -> void:
	var t0 := Time.get_ticks_usec()
	job.arrays.clear()
	var nat := _native()
	if nat != null and not job.cells.is_empty():
		var res: Dictionary = nat.call(&"build_job", job.cells)
		job.arrays = res.get("arrays", [])
		job.triangles = int(res.get("triangles", 0))
	else:
		job.arrays.resize(LEVELS)
		for level in LEVELS:
			job.arrays[level] = []
		job.triangles = 0
	job.usec = Time.get_ticks_usec() - t0


static var _queue: Array[Job] = []
static var _running: Array = []  # [task id, Job]
static var _done: Array[Job] = []
static var _drawn := {}  # State -> chunk_view.gd: walls drawn, for levels, shadows and far merges
static var _material: ShaderMaterial
static var _material_src: Material
static var _base: StandardMaterial3D
static var _pack_wins := {}  # piece -> whether a pack other than Placeholders draws it
static var _pack_generation := -1
static var built_cells := 0
static var worker_usec := 0
static var install_usec := 0


## The setting (Settings > Graphics): the wall on when it or `--cliff-wall=on` says. True when it changed.
static func set_on(setting: bool) -> bool:
	var want := (setting or arg_on) and not arg_off
	if want == on:
		return false
	on = want
	return true


## Whether a cliff record (`proto_name`, its `extra.co`) is drawn by the wall: Nauvis's cliffs with a known
## orientation, unless a pack other than Placeholders draws their piece.
static func covers(proto_name: String, extra: Dictionary) -> bool:
	if not on or proto_name != PROTO:
		return false
	var cliff = ModelLibrary.CLIFF_PIECES.get(str(extra.get("co", "")))
	if cliff == null:
		return false
	return not _pack_draws(str(cliff[0]), int(cliff[1]), str(extra["co"]))


static func _pack_draws(piece: String, dir: int, co: String) -> bool:
	if _pack_generation != ModelLibrary.generation:
		_pack_generation = ModelLibrary.generation
		_pack_wins.clear()
	if _pack_wins.has(piece):
		return bool(_pack_wins[piece])
	var from := ModelLibrary.drawing_pack(PROTO, PROTO, {"co": co}, dir)
	if from.is_empty():
		return false  # the packs aren't read yet: the wall (asked again once they are)
	var wins: bool = str(from.get("id", "")) != ModelLibrary.ModelPacks.LAST_ID
	_pack_wins[piece] = wins
	return wins


## A cliff record's cell for build_cell: [its centre (Factorio x, y in tiles), the edge it comes from, the
## edge it goes to (0 north, 1 east, 2 south, 3 west, -1 none), its seed]; [] for an unknown orientation.
static func cell(pos: Vector2, fixed: Vector2i, co: String) -> Array:
	var words := co.split("-to-")
	if words.size() != 2 or not EDGES.has(words[0]) or not EDGES.has(words[1]):
		return []
	var from := int(EDGES[words[0]])
	var to := int(EDGES[words[1]])
	if from == to or (from < 0 and to < 0):
		return []
	return [pos, from, to, seed_of(fixed.x, fixed.y, 1)]


static func seed_of(x: int, y: int, salt: int) -> int:
	var h := (x * 73856093) ^ (y * 19349663) ^ (salt * 83492791)
	h = (h ^ (h >> 13)) * 1274126177
	return (h ^ (h >> 16)) & 0x7fffffffffff


## An edge's seed: its midpoint (half tiles).
static func edge_seed(p: Vector2) -> int:
	return seed_of(roundi(p.x * 2.0), roundi(p.y * 2.0), 2)


# --- The chunk's side: asked for after each build, made on workers, put in under the budget ---------

## chunk_view.gd after reading its records: these cells are the chunk's wall now (none: no wall).
static func want(cv, cells: Array) -> void:
	var st: State = cv.wall
	var sig := hash(cells) if not cells.is_empty() else 0
	if sig == st.sig:
		return
	st.sig = sig
	st.serial += 1
	st.cells = cells
	if cells.is_empty():
		_clear(st)
		return
	var job := Job.new()
	job.cv = cv
	job.serial = st.serial
	job.cells = cells
	_queue.append(job)


static func _clear(st: State) -> void:
	if st.holder != null and is_instance_valid(st.holder):
		FreeLater.node(st.holder)
	st.holder = null
	st.levels.clear()
	st.shadow = null
	st.level = -1
	st.triangles = 0
	_drawn.erase(st)


## Whether a job's chunk still wants it.
static func _current(job: Job) -> bool:
	var cv = job.cv
	return is_instance_valid(cv) and not cv.retired and (cv.wall as State).serial == job.serial


## Each frame (world.gd): starts waiting jobs, puts finished ones in within the budget, and picks every
## drawn wall's level, shadow and whether a far merge stands for it.
static func poll(camera: Camera3D) -> void:
	for i in range(_running.size() - 1, -1, -1):
		var entry: Array = _running[i]
		if JobPool.task_done(entry[0], "cliff"):
			JobPool.task_finish(entry[0], "cliff")
			_done.append(entry[1])
			_running.remove_at(i)
	while _running.size() < JOBS and not _queue.is_empty():
		var job: Job = _queue.pop_front()
		if _current(job):
			_running.append([JobPool.task(run_job.bind(job), JobPool.NEAR, "cliff wall", job, "cliff"), job])
	if not _done.is_empty():
		var started := Time.get_ticks_usec()
		var allow := FrameBudget.grant(&"cliff_wall")
		while not _done.is_empty() and Time.get_ticks_usec() - started < allow:
			var job: Job = _done.pop_front()
			if _current(job):
				_install(job)
		FrameBudget.spent(&"cliff_wall", Time.get_ticks_usec() - started, _done.size() + _queue.size())
	_update(camera)


## Quitting or leaving a game (main.gd _exit_tree): waits for the jobs on workers (a task still running when Godot
## stops its renderer can wait for it for ever); they join the finished ones, put in as usual if still wanted.
static func wait_running() -> void:
	for entry: Array in _running:
		JobPool.task_finish(entry[0], "cliff")
		_done.append(entry[1])
	_running.clear()


## Waits for every job and puts them all in (tests, screenshots).
static func finish_all() -> void:
	while not _queue.is_empty() or not _running.is_empty() or not _done.is_empty():
		for entry: Array in _running:
			JobPool.task_finish(entry[0], "cliff")
			_done.append(entry[1])
		_running.clear()
		while not _queue.is_empty():
			var job: Job = _queue.pop_front()
			if _current(job):
				run_job(job)
				_done.append(job)
		while not _done.is_empty():
			var job: Job = _done.pop_front()
			if _current(job):
				_install(job)


static func busy() -> bool:
	return not _queue.is_empty() or not _running.is_empty() or not _done.is_empty()


## The wall's material: Factorio's (factorio_material) on the low ground (model_library.gd gives
## `cliff-` materials ground_low), with its colours per vertex (COLOR) and worn edges (UV2), and its own
## seat (`cliff_wall`: ground_lift_cliff_wall, the foot riding over a terrace's ramp).
static func material() -> Material:
	if _base == null:
		_base = StandardMaterial3D.new()
		_base.resource_name = "cliff-rock"
		_base.albedo_color = Color.WHITE
		_base.roughness = 0.95
	var src := ModelLibrary._factorio(_base, true, true, false)
	if src != _material_src or _material == null:
		_material_src = src
		_material = null
		if src is ShaderMaterial:
			# Without duplicate()'s 87 renderer reads (--render-reads=old: duplicate()).
			_material = RenderReads.copy_material(src as ShaderMaterial)
			_material.set_shader_parameter("cliff_wall", true)
			_material.set_shader_parameter("dust", 0.05)
			_material.set_shader_parameter("dust_color", Color("#59462f"))
			_material.set_shader_parameter("grime", 0.85)
			_material.set_shader_parameter("grime_color", Color("#1d150d"))
			_material.set_shader_parameter("edge_wear", 0.45)
			_material.set_shader_parameter("edge_color", Color("#937855"))
			_material.set_shader_parameter("grain", 0.14)
	return _material if _material != null else src


static func _install(job: Job) -> void:
	var t0 := Time.get_ticks_usec()
	var cv = job.cv
	var st: State = cv.wall
	_clear(st)
	built_cells += job.cells.size()
	worker_usec += job.usec
	st.holder = Node3D.new()
	st.holder.name = "CliffWall"
	var mat := material()
	var box := AABB()
	for level in LEVELS:
		var arrays: Array = job.arrays[level]
		var mi := MeshInstance3D.new()
		mi.visible = false
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		if not arrays.is_empty():
			var mesh := ArrayMesh.new()
			mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
			mi.mesh = mesh
			mi.material_override = mat
			if level == 0:
				box = mesh.get_aabb()
		st.levels.append(mi)
		st.holder.add_child(mi)
	st.shadow = MeshInstance3D.new()
	st.shadow.mesh = st.levels[LEVELS - 1].mesh
	st.shadow.material_override = ModelLods.low_material() if ModelLods.low_stand_ins else ModelLods.material()
	st.shadow.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY
	st.shadow.visible = false
	st.holder.add_child(st.shadow)
	# Room for the seat's stretch (a terrace of up to 8 tiles grows the rock fourfold) and the hills.
	box = box.grow(0.5)
	box.size.y = maxf(box.size.y, HEIGHT * 4.0)
	st.aabb = box
	if GroundHeight.holding():
		for mi: MeshInstance3D in st.levels:
			if mi.mesh != null:
				GroundHeight.cull_box(mi, box)
		GroundHeight.cull_box(st.shadow, box)
	st.triangles = job.triangles
	st.level = -1
	cv.add_child(st.holder)
	_drawn[st] = cv
	install_usec += Time.get_ticks_usec() - t0


static func _update(camera: Camera3D) -> void:
	if _drawn.is_empty():
		return
	var cam_at := camera.global_position if camera != null else Vector3.INF
	var at := cam_at
	var ahead := ViewAhead.active()
	var scale := maxf(ModelLods.distance_scale, 0.05)
	for st: State in _drawn.keys():
		var cv = _drawn[st]
		if not is_instance_valid(cv) or cv.retired or st.holder == null or not is_instance_valid(st.holder):
			_drawn.erase(st)
			continue
		# A far merge standing for the chunk draws its pieces (far_chunks.gd): the wall hides.
		var shown: bool = not cv.far.covers
		if st.holder.visible != shown:
			st.holder.visible = shown
		if not shown:
			continue
		var level := 0
		if at != Vector3.INF:
			# The nearer of the camera and a viewpoint announced ahead (view_ahead.gd): ready before a cut.
			at = ViewAhead.nearest(cam_at, st.aabb.position, st.aabb.end) if ahead else cam_at
			var near := Vector3(clampf(at.x, st.aabb.position.x, st.aabb.end.x), clampf(at.y, st.aabb.position.y, st.aabb.end.y),
				clampf(at.z, st.aabb.position.z, st.aabb.end.z))
			var d := at.distance_to(near) / scale
			for i in range(LEVELS - 1, 0, -1):
				var from: float = LEVEL_FROM[i] + (-HYSTERESIS if st.level >= i else HYSTERESIS)
				if d >= from:
					level = i
					break
		if level != st.level:
			for i in LEVELS:
				st.levels[i].visible = i == level
			st.level = level
		# Shadows (chunk_view.gd's tiers): the stand-in, or the wall itself where stand-ins cast nothing.
		var tier: int = cv.shadow_tier
		var stand_ins: bool = not cv._no_stand_ins
		var cast_any := tier != 0
		var stand := cast_any and stand_ins
		if st.shadow.visible != stand:
			st.shadow.visible = stand
		var own := GeometryInstance3D.SHADOW_CASTING_SETTING_ON if cast_any and not stand_ins else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		var mi := st.levels[level]
		if mi.cast_shadow != own:
			mi.cast_shadow = own


## Walls drawn and their triangles (debug).
static func census() -> Dictionary:
	var tris := 0
	for st: State in _drawn:
		tris += st.triangles
	return {"chunks": _drawn.size(), "triangles": tris, "cells": built_cells, "worker_ms": worker_usec / 1000.0,
		"install_ms": install_usec / 1000.0}


# --- One cell's geometry -------------------------------------------------------------------------

## Triangles gathered for one level of a chunk: flat-shaded, coloured per vertex.
class Builder:
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var colors := PackedColorArray()
	var uv2 := PackedVector2Array()

	func triangles() -> int:
		return verts.size() / 3

	func arrays() -> Array:
		if verts.is_empty():
			return []
		var out := []
		out.resize(Mesh.ARRAY_MAX)
		out[Mesh.ARRAY_VERTEX] = verts
		out[Mesh.ARRAY_NORMAL] = normals
		out[Mesh.ARRAY_COLOR] = colors
		out[Mesh.ARRAY_TEX_UV2] = uv2
		return out


## One cell's wall at `level` (0 finest) into `out`. Deterministic by the cell's position and its edges'.
static func build_cell(out: Builder, c: Array, level: int) -> void:
	var nat := _native()
	if nat == null:
		return
	var arr: Array = nat.call(&"build_cells", [c], level)
	if arr.is_empty():
		return
	out.verts.append_array(arr[Mesh.ARRAY_VERTEX] as PackedVector3Array)
	out.normals.append_array(arr[Mesh.ARRAY_NORMAL] as PackedVector3Array)
	out.colors.append_array(arr[Mesh.ARRAY_COLOR] as PackedColorArray)
	out.uv2.append_array(arr[Mesh.ARRAY_TEX_UV2] as PackedVector2Array)
