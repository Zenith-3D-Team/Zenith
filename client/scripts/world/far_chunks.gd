extends Node
## Far chunks merged (hierarchical LOD, docs/PERFORMANCE-PLAN.md 2). Past MERGE_FROM tiles from the
## camera a chunk's buildings are drawn as one mesh of one surface instead of a MultiMesh per model,
## per moving part and per surface (models average six surfaces, each a draw, and the shadow pass
## draws them again per split): one draw, one engine object, no moving parts. It is built on worker
## threads from each model simplified once as a whole, with the colour its materials would give each
## vertex baked in (Bake), and drawn with one shared material (far_merged.gdshader). Where the chunk's
## shadows can reach the view (world.gd's shadow tiers) the same mesh casts them.
##
## Building-like entities merge into one shared mesh (`far_merged`); trees and plants merge into
## their trunks plus an opaque puff/clustered crown surface (`far_tree_crown`, unless
## `--far-trees=off`). Ore, fish, train stops, nests and worms (moved in the shader or keeping
## their own colours/thinning) keep their MultiMeshes (KEEP_TYPES). Picking, ghosts, wires, alerts
## and the fog read world.gd's records or hide whole chunks, so they don't change.
##
## A chunk going far keeps its MultiMeshes until its merged mesh is made, then hides them (nothing is
## built); coming near again it shows them, unless something in it changed meanwhile (a build lets
## them go): then they are made again within world.gd's frame budget and the merged mesh goes once
## they are all in. A chunk first seen far isn't built in full until it comes near.

const ModelLibrary := preload("res://scripts/world/model_library.gd")
const FreeLater := preload("res://scripts/world/free_later.gd")
const OpaqueFade := preload("res://scripts/world/opaque_fade.gd")
const Probing := preload("res://scripts/debug/probing.gd")
const ModelLods := preload("res://scripts/world/model_lods.gd")
const MaterialRows := preload("res://scripts/world/material_rows.gd")
const ModelTextures := preload("res://scripts/world/model_textures.gd")
const Looks := preload("res://scripts/world/looks.gd")
const Visuals := preload("res://scripts/world/visuals.gd")
const BeltLods := preload("res://scripts/world/belt_lods.gd")
const FrameBudget := preload("res://scripts/world/frame_budget.gd")
const GroundHeight := preload("res://scripts/world/ground_height.gd")
const SpriteStandins := preload("res://scripts/world/sprite_standins.gd")
const MergedShader := preload("res://shaders/far_merged.gdshader")
const CrownShader := preload("res://shaders/far_tree_crown.gdshader")
const ImpostorShader := preload("res://shaders/far_tree_impostor.gdshader")
const FactorioAlphaShader := preload("res://shaders/factorio_material_alpha.gdshader")
const FactorioLeafShader := preload("res://shaders/factorio_material_leaf.gdshader")
const ViewPriority := preload("res://scripts/world/view_priority.gd")
const ViewAhead := preload("res://scripts/world/view_ahead.gd")
const Switches := preload("res://scripts/switches.gd")
const JobPool := preload("res://scripts/world/job_pool.gd")
const FarMergeCache := preload("res://scripts/world/far_merge_cache.gd")
const ModelPacks := preload("res://scripts/world/model_packs.gd")
const ChunkDiskCache := preload("res://scripts/world/chunk_disk_cache.gd")
const ZoomLod := preload("res://scripts/world/zoom_lod.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const BeltBlur := preload("res://scripts/world/belt_blur.gd")
const TreeImpostor := preload("res://scripts/world/tree_impostor.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const RtMarks := preload("res://scripts/debug/rt_marks.gd")
const LEAF_MEAN := 0.85

const CHUNK := 32
## Pixels a tile is drawn at, at a chunk's nearest corner (capped at BeltLods.MAX_LINES = 1080 lines
## so 4K merges at the same distance as 1080p), below which far chunks merge and above which they
## unpack again (docs/SHADER-PERFORMANCE-PLAN.md S9). At 10 px/tile a CELL = 0.2 tile cluster is
## 2 pixels (~116 tiles at 50 deg FOV in 1080p/4K), even when Ultra shadows reach 200 tiles out
## (merged chunks inside shadow range cast their own simplified shadows via set_cast).
const MERGE_BELOW_PX := 10.0
const FULL_ABOVE_PX := 12.5
## Fallback distance thresholds when no camera is present or --far-merge-screen=off is passed.
const MERGE_FROM := 128.0
## Character-anchored merge thresholds during normal play (zooming/orbiting never thrashes merges).
const CHAR_MERGE_FROM := 140.0
const CHAR_FULL_ABOVE := 112.0
const CHAR_ZOOM_SCALE := [1.0, 0.70, 0.50]


## Zoom tier for character-anchored far merging based on camera distance to focus.
static func char_zoom_tier_for(prev_tier: int, cam_dist: float) -> int:
	match prev_tier:
		0:
			if cam_dist >= 112.0:
				return 2
			elif cam_dist >= 72.0:
				return 1
			return 0
		1:
			if cam_dist >= 112.0:
				return 2
			elif cam_dist < 62.0:
				return 0
			return 1
		2:
			if cam_dist < 62.0:
				return 0
			elif cam_dist < 98.0:
				return 1
			return 2
	return 0
## The furthest the shadow distance pushes the fallback merge distance out (tiles); --far-merge-cap=<tiles>.
const MERGE_CAP := 192.0
const SLACK := 24.0
## --far-merge-screen=off: fall back to fixed distance + shadow distance instead of screen size (S9).
static var screen_size := Switches.on("--far-merge-screen")
## --far-decide-runs=off: scan every loaded chunk in _decide() instead of incremental annulus row-run diffs.
static var decide_row_runs := Switches.on("--far-decide-runs")
## --far-prep-guard=off: skip cancelling in-flight merged worker ChunkPrepJobs when a chunk comes near.
static var prep_guard := Switches.on("--far-prep-guard")
## Chunks within this distance of the focus (tiles) are always drawn in full: the character's
## surroundings animate and are what the player works on, however far the camera is pulled back.
const NEAR_FOCUS := 40.0
## Entity types left to their own MultiMeshes in far chunks (trees and plants also kept when --far-trees=off).
const KEEP_TYPES := {"train-stop": true, "resource": true, "fish": true, "unit-spawner": true,
	"turret": true, "spider-leg": true}
## Building turret types kept unmerged when --turret-color is on so they keep their player tint (P8).
const TURRET_TYPES := {"ammo-turret": true, "electric-turret": true, "fluid-turret": true, "artillery-turret": true}
## --turret-color=off: merge building turrets into far chunks without per-turret player tint (P8).
static var turret_color := Switches.on("--turret-color")
static var far_trees := Switches.on("--far-trees")
## `--inserter-far-keep=off`: allow inserters to merge into far chunk voxel meshes on High/Ultra LOD.
static var keep_inserters := not (Switches.has("--inserter-far-keep=off"))
const FAR_SHADOW_CULL_FRAC := 0.75
## `--far-shadow-cull=off`: keep merged far chunks casting shadows out to full shadow_distance.
static var far_shadow_cull := Switches.on("--far-shadow-cull")
## How simple each model is merged (tiles): the simplifier's coarsest level within SIMPLIFY_ERROR, then
## its vertices clustered in CELL-sized cubes (Bake): about two pixels at MERGE_FROM in a 900-pixel
## window. Times the square root of the Level of detail setting's pixels of error (model_lods.gd
## QUALITY's first values, 1, 4 and 4: high 1, medium and low 2), as set when a model is first merged.
const SIMPLIFY_ERROR := 0.25
const CELL := 0.2
## Coarser second HLOD tier far out (`--far-coarse=off` keeps only the primary `CELL = 0.2` merge).
static var far_coarse := Switches.on("--far-coarse")
## --collect-cache=off: every chunk build walks its records and the far gather reads them one by one,
## as before. On: chunk_view.gd keeps a build's lists (DrawLists) for a build of the view alone and for
## this gather (fill_from_lists), which also takes a record's model from the near build's cache.
static var collect_cache := Switches.on("--collect-cache")
## --far-gather (walk-stutter task 6a): `job` (default) a far chunk's kept lists (fill_from_lists, the
## per-instance loop: every model's transforms and its resting parts at each) expanded in C++
## (FarGatherNative) as a job on the job pool's FAR lane while its slow records are read here, the
## groups put in under `far_collect`; bakes and merges on the job pool too, where Godot's render thread
## (whose wait takes WorkerThreadPool's next task) can't pick them up. `native`: the same C++ here on the
## main thread, in turn (bakes and merges on the job pool). `main`: as before (the GDScript loop here,
## bakes and merges on WorkerThreadPool). Without FarGatherNative: the GDScript loop. `off` and `old` mean `main`.
## With fewer than two job threads (a 4-core PC, a small --worker-threads) bakes and merges stay on
## WorkerThreadPool in every mode, so a model read the view waits for never sits behind a long Bake.run.
static var gather_mode := _gather_arg()


static func _gather_arg() -> String:
	var v := Switches.value("--far-gather", "job")
	return "native" if v == "native" else "job"
const CELL_COARSE := 0.8
const COARSE_BELOW_PX := 3.5
const COARSE_ABOVE_PX := 4.8
## Worker jobs at once: models baked and chunks merged (the pool also meshes terrain and loads models).
const BAKE_JOBS := 4
const MERGE_JOBS := 4
## Merged meshes put in a frame at most (each a big mesh drawn for the first time, its old one let go):
## the owner's spike log had 110-170 ms frames with merges in them. --far-installs=N (0: no cap, as
## before; default 1).
static var installs_per_frame := _installs_arg()
## --far-merge-sooner=<f>: chunks merge (and unpack) this many times sooner than the thresholds
## above, by screen size or by distance from the character (a factor on lod_scale in _decide).
## Default 1.3: the character-anchored merge from about 108 tiles instead of 140 (unpacked again
## inside 86), screen-size merging below 13 px a tile. Each merged chunk draws its buildings in a
## draw call or two instead of one per kind of model, in the view and in the shadow pass (the
## owner's overlay: 4,317 draws in view). 1 keeps the distances as before.
static var merge_sooner := _sooner_arg()


static func _sooner_arg() -> float:
	for a in Switches.args():
		if a.begins_with("--far-merge-sooner="):
			return clampf(float(a.get_slice("=", 1)), 0.5, 3.0)
	return 1.3


static func _installs_arg() -> int:
	for a in Switches.args():
		if a.begins_with("--far-installs="):
			return maxi(int(a.get_slice("=", 1)), 0)
	return 1
## Seconds between looks at which chunks are far (sooner when the camera moved 8 tiles). Gathering
## far chunks' entities and putting finished merges in take their slices of the frame
## (frame_budget.gd, `far_collect` and `far_install`).
const CHECK_INTERVAL := 0.5

## Where a chunk's merge stands (State.phase).
enum { IDLE, ASKED, GATHERING, WAITING, MERGING }

## Settings > Graphics > Merge far buildings.
var enabled := true
## Level-of-detail scale applied to screen-size merge/coarse thresholds (`RenderDistance.auto_balance`).
const LOD_SCALE_MIN := 0.35
const LOD_SCALE_MAX := 3.5
var lod_scale := 1.0
## --far-merge-from=<tiles>: merge from this distance instead (screenshots of merged buildings up close).
var merge_from := 0.0
var merge_cap := MERGE_CAP
var world  # world.gd


func apply_lod_scale(scale: float) -> void:
	var s := clampf(scale, LOD_SCALE_MIN, LOD_SCALE_MAX)
	if is_equal_approx(lod_scale, s):
		return
	lod_scale = s
	_decide_prev_valid = false
	_check_timer = CHECK_INTERVAL

## Per mesh: its Bake (done or not), and whether it can be merged at all (0 no, 1 solid, 2 has leaf surface).
static var _bakes := {}
static var _bakeable := {}
static var _material: ShaderMaterial
static var _crown_material: ShaderMaterial
static var _impostor_material: ShaderMaterial
static var _nature_material: ShaderMaterial
static var _low_material: ShaderMaterial
## Per mesh: whether it sits on the low ground (ModelLods.sits_low: cliffs), merged into a surface of its own.
static var _low := {}
## Chunks whose builds asked for a merge (built()), taken in by _collect.
static var _asked: Array = []

var _check_timer := CHECK_INTERVAL
var _last_camera := Vector3.INF
var _last_enabled := true
var _far_count := 0
var _decide_count := 0
var _decide_incremental := false
var _decide_prev_valid := false
var _decide_prev_close := false
var _decide_prev_coarse := false
var _decide_prev_by_cam := true
var _decide_prev_near_focus := NEAR_FOCUS
var _decide_prev_from := -1.0
var _decide_prev_full := -1.0
var _char_zoom_tier := 0
var _decide_added: Array = []
var _decide_queued := {}
var _prev_runs_from := {}
var _prev_runs_full := {}
var _prev_runs_near := {}
var _prev_runs_far_focus := {}
var _prev_runs_coarse_from := {}
var _prev_runs_coarse_full := {}
## [ChunkView, serial] being gathered, gathered and waiting for their models' bakes; merges running
## [task id, Merge, ChunkView]; bakes running [task id, Bake] and waiting.
var _collecting: Array = []
## (--far-gather=job) Chunks read whose kept lists' job still runs: [ChunkView, serial, job id,
## FarGatherNative, the models by id].
var _gathers: Array = []
var _waiting: Array = []
var _merging: Array = []
var _baking: Array = []
var _bake_queue: Array = []
## Bakes finished and chunks gathered so far, and as last looked at.
var _progress := 0
var _stamp := -1
var _waiting_dirty := false
var _waiting_more := false
var _waiting_last_len := 0
var _waiting_sort_focus := Vector2(INF, INF)
## Main-thread and worker time spent (for the probe).
var main_usec := 0
var worker_usec := 0
## --far-merge-cache (walk-stutter task 8, far_merge_cache.gd): merged meshes kept in memory and on disk.
var cache := FarMergeCache.new()
## Kept meshes ready to put in (no job): [Merge (its mesh the kept one), ChunkView].
var _kept_ready: Array = []
## Merges made, and kept meshes put in instead: unchanged chunks (no gather), the same merge in memory, from disk.
var merges_done := 0
var fast_hits := 0
var mem_hits := 0
var disk_hits := 0
var _disk_conf: Array = []


## What a chunk's merged drawing stands at (ChunkView.far).
class State:
	## Wanted merged (far from the camera).
	var far := false
	## Uses the coarser far HLOD clustering when far beyond COARSE_BELOW_PX.
	var coarse := false
	## The merged mesh stands for the chunk's mergeable entities: its builds leave them out.
	var covers := false
	## Those entities have MultiMeshes now (the last build didn't leave them out): drawn, or hidden
	## (`hidden`) while the merged mesh stands for them, to be shown again without a build if the
	## chunk comes near before anything in it changes.
	var full := false
	var hidden: Array = []
	var phase := IDLE
	## Goes up with every new merge asked for: work of an older serial is dropped.
	var serial := 0
	var node: MeshInstance3D
	var triangles := 0
	## Gathering: the entities still to look at and the next one.
	var recs: Array = []
	var next := 0
	## Gathered: Mesh -> Array of Transform3D, and placeholders [Mesh, Transform3D, Color].
	var groups := {}
	## Meshes whose `groups` Array is the chunk's kept list's own (fill_from_lists): copied before adding to it.
	var shared := {}
	## Gathered: the frozen machines' (planet_looks.gd), as `groups`.
	var frosted := {}
	var tinted: Array = []
	## Meshes of trees and plants (their solid parts merge into a surface of their own, matte: far_merged_nature).
	var nature := {}
	## In the merged mesh: Mesh -> instances, and whether it has placeholders.
	var counts := {}
	var placeholders := false
	## Looked at while waiting and found models not baked yet.
	var checked := false
	var cast := GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	## --far-merge-cache: the key of the merged mesh it last put in (FarMergeCache), what the chunk was then
	## (_fast_key) and what it is at the gather under way; whether that gather met a model not ready yet
	## (its merge not kept: the model's arrival changes it).
	var kept_key := ""
	var kept_fast: Array = []
	var gather_fast: Array = []
	var incomplete := false


## A model baked for merging, once per model on a worker thread: all its surfaces as one, with the
## colour each vertex is drawn in baked in (as factorio_material.gdshaderinc works it out: part colour
## or palette, the model's tint, greying, baked occlusion), simplified as a whole (welded positions,
## so parts and surfaces collapse together, which the models' own per-surface LODs can't), each
## simplified corner taking the model's own vertex there whose normal fits best (as model_lods.gd);
## then clustered: vertices in a CELL-sized cube become one, at their average place and colour, and
## triangles left with no area go. That last step is what brings walls of separate bricks, lattice
## poles and ties of rails down: the simplifier keeps every separate piece.
class Bake:
	## Per surface: [vertices, normals, COLOR, CUSTOM1, indices, params per row ({} leaves the row
	## out), each vertex's row (CUSTOM2) or null with one row, UV (textured models)]
	var surfaces: Array = []
	## Crown surfaces (`factorio_material_leaf`): same layout plus [8] leaf_core flag.
	var crown_surfaces: Array = []
	var leaf_tints := PackedVector3Array()
	var simplify_error := SIMPLIFY_ERROR
	var cell := CELL
	var crown_cell := 1.5
	var verts := PackedVector3Array()
	var colors := PackedColorArray()
	var indices := PackedInt32Array()
	var coarse_verts := PackedVector3Array()
	var coarse_colors := PackedColorArray()
	var coarse_indices := PackedInt32Array()
	var crown_verts := PackedVector3Array()
	var crown_colors := PackedColorArray()
	var crown_indices := PackedInt32Array()
	var done := false
	var usec := 0
	## Packs' own shading as it was when this was baked (Looks.packs_shade): a "pbr" pack's colours differ.
	var shading := true
	## What it came out as (far_chunks.gd _bake_key, --far-merge-cache), made once it is done.
	var key := ""
	## --tree-impostor-atlas: the model's pictures (tree_impostor.gd) and their first layer in the atlas
	## (set on the main thread once the bake is done; -1: drawn as puffs). Not for the frosted copy.
	var imp := {}
	var imp_layer := -1
	var _frosted: Bake = null
	static var _bake_native: Object = null

	## This model white with frost, made once: a merged vertex has no normal, so all of it halfway
	## between the near shader's tops and sides (f3d_frost).
	func with_frost() -> Bake:
		if _frosted == null:
			_frosted = Bake.new()
			_frosted.verts = verts
			_frosted.indices = indices
			_frosted.coarse_verts = coarse_verts
			_frosted.coarse_indices = coarse_indices
			_frosted.colors = _frost(colors)
			_frosted.coarse_colors = _frost(coarse_colors)
			_frosted.crown_verts = crown_verts
			_frosted.crown_indices = crown_indices
			_frosted.crown_colors = _frost(crown_colors)
			_frosted.leaf_tints = leaf_tints
			_frosted.done = true
			_frosted.shading = shading
		return _frosted

	## (COLOR holds square roots, far_merged.gdshader.)
	static func _frost(from: PackedColorArray) -> PackedColorArray:
		var out := from.duplicate()
		for i in out.size():
			var c := out[i]
			out[i] = Color(lerpf(c.r, 0.86, 0.5), lerpf(c.g, 0.89, 0.5), lerpf(c.b, 0.94, 0.5), c.a)
		return out

	static var _bake_native_mutex := Mutex.new()

	static func _ensure_bake_native() -> Object:
		_bake_native_mutex.lock()
		if _bake_native == null:
			if OS.get_thread_caller_id() == OS.get_main_thread_id():
				NativeLibrary.ensure()
			if ClassDB.class_exists(&"FarBakeNative"):
				_bake_native = ClassDB.instantiate(&"FarBakeNative")
		var out: Object = _bake_native
		_bake_native_mutex.unlock()
		return out

	func run() -> void:
		var t0 := Time.get_ticks_usec()
		var nat: Object = _ensure_bake_native()
		if nat != null:
			var r: Dictionary = nat.call("bake", surfaces, crown_surfaces, simplify_error, cell, crown_cell, CELL_COARSE, ModelLods.MIN_TRIANGLES)
			verts = r["verts"]
			colors = r["colors"]
			indices = r["indices"]
			coarse_verts = r["coarse_verts"]
			coarse_colors = r["coarse_colors"]
			coarse_indices = r["coarse_indices"]
			crown_verts = r["crown_verts"]
			crown_colors = r["crown_colors"]
			crown_indices = r["crown_indices"]
			if TreeImpostor.enabled() and not crown_surfaces.is_empty():
				imp = TreeImpostor.bake(surfaces, crown_surfaces, nat)
		surfaces = []
		crown_surfaces = []
		usec = Time.get_ticks_usec() - t0


## A chunk's merged mesh, made on a worker thread: every instance's baked model moved into place.
## The ArrayMesh is made here too (its arrays are packed on this thread; the renderer takes them at
## its next sync), so the main thread only hands it to the chunk's MeshInstance3D.
class Merge:
	var serial := 0
	var coarse := false
	var groups: Array = []  # [Bake, Array of Transform3D, Mesh, trees' or plants' (bool), on the low ground (bool)]
	var tinted: Array = []  # [Bake, Transform3D, Color]
	var material: Material
	var nature_material: Material
	var low_material: Material
	var crown_material: Material
	## --tree-impostor-atlas: the trees drawn as pictures (impostor()), and their material.
	var impostor_material: Material
	var quads := {}
	var mesh: ArrayMesh
	var triangles := 0
	var usec := 0
	## Tests: keep the 13 packed arrays run() made in `arrays` (the parity test compares them).
	var keep_arrays := false
	var arrays: Array = []

	## --far-aabb-cache=off: hold_mesh asks the mesh for its bounds on the main thread, as before.
	static var aabb_on := Switches.on("--far-aabb-cache")
	## 1 when run() made its arrays in C++ (LodMesherNative.merge), else 0.
	var used_native := 0
	## On the job pool: run() keeps `groups` and `tinted` (their models), let go on the main thread after
	## (_install), so no model's last reference goes on a job thread.
	var keep_refs := false
	## --far-merge-cache: its key; a kept mesh (no job); read from this file instead of merged (run_disk), and
	## whether the file was sound; vertices made (the cache's size).
	var cache_key := ""
	var from_cache := false
	var disk_path := ""
	var disk_ok := false
	var vertices := 0
	## The mesh's bounds, read on the job thread once it is made (--far-aabb-cache): hold_mesh uses them on the main
	## thread instead of a synchronous get_aabb().
	var aabb := AABB()
	## Probe only (night-perf it8): seen finished by _install once, for the meshes-made counts.
	var probe_seen := false

	## The merge's arrays from its file on disk (FarMergeCache), the mesh made from them as run() makes it.
	func run_disk() -> void:
		var t0 := Time.get_ticks_usec()
		var a := FarMergeCache.Codec.read_arrays(disk_path, cache_key)
		if a.size() == FarMergeCache.TYPES.size():
			disk_ok = true
			_finish(a[0], a[1], a[2], a[3], a[4], a[5], a[6], a[7], a[8], a[9], a[10], a[11], a[12])
		usec = Time.get_ticks_usec() - t0

	## LodMesherNative.merge()'s groups: [verts, colors, indices, crown verts, crown colors, crown indices,
	## leaf tints, kind (0 solid, 1 trees' and plants', 2 low ground), transforms, tint or null].
	func _native_groups() -> Array:
		var out: Array = []
		for g: Array in groups:
			var bake: Bake = g[0]
			var use_coarse: bool = coarse and not bake.coarse_indices.is_empty()
			var is_nature: bool = g.size() > 3 and g[3]
			var is_low: bool = g.size() > 4 and g[4]
			out.append([bake.coarse_verts if use_coarse else bake.verts,
				bake.coarse_colors if use_coarse else bake.colors,
				bake.coarse_indices if use_coarse else bake.indices,
				bake.crown_verts, bake.crown_colors, bake.crown_indices, bake.leaf_tints,
				2 if is_low else (1 if is_nature else 0), g[1], null])
		for t: Array in tinted:
			var tbake: Bake = t[0]
			var use_coarse: bool = coarse and not tbake.coarse_indices.is_empty()
			out.append([tbake.coarse_verts if use_coarse else tbake.verts,
				tbake.coarse_colors if use_coarse else tbake.colors,
				tbake.coarse_indices if use_coarse else tbake.indices,
				tbake.crown_verts, tbake.crown_colors, tbake.crown_indices, tbake.leaf_tints,
				0, [t[1]], t[2]])
		return out

	## --tree-impostor-atlas: the trees and plants whose pictures are in the atlas become quads (FarBakeNative,
	## into `quads`); their entry in `groups` keeps only the ones still drawn as puffs (bare or charred).
	func impostor() -> void:
		if impostor_material == null:
			return
		var trees: Array = []
		var at: Array = []
		for i in groups.size():
			var g: Array = groups[i]
			var bake: Bake = g[0]
			if bake.imp_layer >= 0 and g.size() > 3 and g[3]:
				trees.append([bake.imp_layer, bake.imp["center_y"], bake.imp["half"], bake.leaf_tints, g[1]])
				at.append(i)
		if trees.is_empty():
			return
		var nat: Object = Bake._ensure_bake_native()
		if nat == null:
			return
		quads = nat.call("impostor_quads", trees)
		var rest: Array = quads["rest"]
		for k in at.size():
			var g: Array = (groups[at[k]] as Array).duplicate()
			g[1] = rest[k]
			groups[at[k]] = g

	func run() -> void:
		var t0 := Time.get_ticks_usec()
		used_native = 0
		NativeLibrary.ensure()
		if ClassDB.class_exists("LodMesherNative"):
			impostor()
			var nat: Object = ClassDB.instantiate("LodMesherNative")
			var r: Dictionary = nat.call("merge", _native_groups())
			used_native = 1
			_finish(r["v"], r["c"], r["i"], r["nv"], r["nc"], r["ni"], r["lv"], r["lc"], r["li"],
				r["cv"], r["cc"], r["cu"], r["ci"])
		if not keep_refs:
			groups = []
			tinted = []
		usec = Time.get_ticks_usec() - t0


	## The ArrayMesh from the packed arrays (on this thread, as before).
	func _finish(verts: PackedVector3Array, colors: PackedColorArray, indices: PackedInt32Array,
			n_verts: PackedVector3Array, n_colors: PackedColorArray, n_indices: PackedInt32Array,
			l_verts: PackedVector3Array, l_colors: PackedColorArray, l_indices: PackedInt32Array,
			c_verts: PackedVector3Array, c_colors: PackedColorArray, c_uvs: PackedVector2Array,
			c_indices: PackedInt32Array) -> void:
		var nf := indices.size()
		var n_nf := n_indices.size()
		var l_nf := l_indices.size()
		var c_nf := c_indices.size()
		var q_verts: PackedVector3Array = quads.get("v", PackedVector3Array())
		var q_nf: int = (quads.get("i", PackedInt32Array()) as PackedInt32Array).size()
		triangles = (nf + n_nf + l_nf + c_nf + q_nf) / 3
		vertices = verts.size() + n_verts.size() + l_verts.size() + c_verts.size() + q_verts.size()
		if keep_arrays:
			arrays = [verts, colors, indices, n_verts, n_colors, n_indices, l_verts, l_colors, l_indices,
				c_verts, c_colors, c_uvs, c_indices]
		if nf >= 3 or n_nf >= 3 or l_nf >= 3 or c_nf >= 3 or q_nf >= 3:
			mesh = ArrayMesh.new()
			if nf >= 3:
				var arrays := []
				arrays.resize(Mesh.ARRAY_MAX)
				arrays[Mesh.ARRAY_VERTEX] = verts
				arrays[Mesh.ARRAY_COLOR] = colors
				arrays[Mesh.ARRAY_INDEX] = indices
				mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays, [], {}, Mesh.ARRAY_FLAG_COMPRESS_ATTRIBUTES)
				mesh.surface_set_material(mesh.get_surface_count() - 1, material)
			if n_nf >= 3:
				var n_arrays := []
				n_arrays.resize(Mesh.ARRAY_MAX)
				n_arrays[Mesh.ARRAY_VERTEX] = n_verts
				n_arrays[Mesh.ARRAY_COLOR] = n_colors
				n_arrays[Mesh.ARRAY_INDEX] = n_indices
				mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, n_arrays, [], {}, Mesh.ARRAY_FLAG_COMPRESS_ATTRIBUTES)
				mesh.surface_set_material(mesh.get_surface_count() - 1, nature_material)
			if l_nf >= 3:
				var l_arrays := []
				l_arrays.resize(Mesh.ARRAY_MAX)
				l_arrays[Mesh.ARRAY_VERTEX] = l_verts
				l_arrays[Mesh.ARRAY_COLOR] = l_colors
				l_arrays[Mesh.ARRAY_INDEX] = l_indices
				mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, l_arrays, [], {}, Mesh.ARRAY_FLAG_COMPRESS_ATTRIBUTES)
				mesh.surface_set_material(mesh.get_surface_count() - 1, low_material)
			if c_nf >= 3:
				var c_arrays := []
				c_arrays.resize(Mesh.ARRAY_MAX)
				c_arrays[Mesh.ARRAY_VERTEX] = c_verts
				c_arrays[Mesh.ARRAY_COLOR] = c_colors
				c_arrays[Mesh.ARRAY_TEX_UV] = c_uvs
				c_arrays[Mesh.ARRAY_INDEX] = c_indices
				# Uncompressed: UVs hold full float world (x, z) coordinates for far pollution sampling.
				mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, c_arrays, [], {}, 0)
				mesh.surface_set_material(mesh.get_surface_count() - 1, crown_material)
			if q_nf >= 3:
				var q_arrays := []
				q_arrays.resize(Mesh.ARRAY_MAX)
				q_arrays[Mesh.ARRAY_VERTEX] = q_verts
				q_arrays[Mesh.ARRAY_COLOR] = quads["c"]
				q_arrays[Mesh.ARRAY_TEX_UV] = quads["uv"]
				q_arrays[Mesh.ARRAY_TEX_UV2] = quads["uv2"]
				q_arrays[Mesh.ARRAY_CUSTOM0] = quads["custom"]
				q_arrays[Mesh.ARRAY_INDEX] = quads["i"]
				# Uncompressed, as the crown: UV2 holds world (x, z).
				mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, q_arrays, [], {},
						Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT)
				mesh.surface_set_material(mesh.get_surface_count() - 1, impostor_material)
				# (A quad's four corners are all at the tree's middle until the shader spreads them.)
				mesh.custom_aabb = mesh.get_aabb().grow(float(quads["half"]) * 1.42)
			if Merge.aabb_on:
				aabb = mesh.get_aabb()
			RtMarks.mark(&"fm_made")  # (probe only) the render thread's work on this mesh's surfaces, queued from the job


static func material() -> ShaderMaterial:
	if _material == null:
		_material = ShaderMaterial.new()
		_material.shader = OpaqueFade.opaque(MergedShader)
	return _material


## The merged material for trees' and plants' solid parts: far_merged with its `nature` switch on (matte, as near).
static func nature_material() -> ShaderMaterial:
	if _nature_material == null:
		_nature_material = ShaderMaterial.new()
		_nature_material.shader = OpaqueFade.opaque(MergedShader)
		_nature_material.set_shader_parameter("nature", true)
	return _nature_material


## The merged material for models on the low ground (cliffs' rock: ModelLods.sits_low): far_merged
## lifted by the ground without its cliffs' terraces, as the near model is.
static func low_material() -> ShaderMaterial:
	if _low_material == null:
		_low_material = ShaderMaterial.new()
		_low_material.shader = OpaqueFade.opaque(MergedShader)
		_low_material.set_shader_parameter("ground_low", true)
	return _low_material


## Whether `mesh` goes in the merge's low-ground surface (cached: its materials are looked at once).
static func sits_low(mesh: Mesh) -> bool:
	if not ModelLods.low_stand_ins:
		return false
	if not _low.has(mesh):
		_low[mesh] = ModelLods.sits_low(mesh)
	return bool(_low[mesh])


## Drops cached far-chunk bake/low-ground entries for `mesh` on pack reload.
static func forget_mesh(mesh: Mesh) -> void:
	if mesh == null:
		return
	_bakes.erase(mesh)
	_bakeable.erase(mesh)
	_low.erase(mesh)


static func impostor_material() -> ShaderMaterial:
	if _impostor_material == null:
		_impostor_material = ShaderMaterial.new()
		_impostor_material.shader = ImpostorShader
		_impostor_material.set_shader_parameter("imp_color", TreeImpostor.color_array())
		_impostor_material.set_shader_parameter("imp_normal", TreeImpostor.normal_array())
	return _impostor_material


static func crown_material() -> ShaderMaterial:
	if _crown_material == null:
		_crown_material = ShaderMaterial.new()
		_crown_material.shader = OpaqueFade.opaque(CrownShader)
	return _crown_material


func _ready() -> void:
	nature_material()
	material()  # Godot sets a shader up with its first material: here rather than at the first merge
	crown_material()
	if TreeImpostor.enabled():
		impostor_material()
	for arg in Switches.args():
		if arg.begins_with("--far-merge-from="):
			merge_from = float(arg.get_slice("=", 1))
		elif arg.begins_with("--far-merge-cap="):
			merge_cap = float(arg.get_slice("=", 1))


func _exit_tree() -> void:
	cache.finish_all()
	for entry in _baking + _merging:
		if _pool_jobs():
			JobPool.release(entry[0])  # a queued one never runs; a running one is let go when done
		else:
			_task_finish(entry[0])
	for entry in _gathers + _collecting:
		if entry.size() > 2:
			JobPool.release(entry[2])
	_baking.clear()
	_merging.clear()
	_gathers.clear()
	_collecting.clear()


## Bakes and merges on the job pool (FAR lane) unless --far-gather=main (WorkerThreadPool, as before) or the
## pool has fewer than two threads (its size is fixed once started, so a task's id stays with the one it went to).
static var _pool_wide := -1


static func _pool_jobs() -> bool:
	if _pool_wide < 0:
		_pool_wide = 1 if JobPool.threads() >= 2 else 0
	return _pool_wide == 1


static func _task(fn: Callable, label: String, hold: Variant) -> int:
	if _pool_jobs():
		return JobPool.submit(fn, JobPool.FAR, label, hold)
	return RtMarks.add_task(fn, false, label)


static func _task_done(id: int) -> bool:
	return JobPool.is_done(id) if _pool_jobs() else WorkerThreadPool.is_task_completed(id)


static func _task_finish(id: int) -> void:
	if _pool_jobs():
		JobPool.finish(id)
	else:
		WorkerThreadPool.wait_for_task_completion(id)


## Whether a far chunk's kept lists are expanded in C++ (FarGatherNative loaded).
static func gather_native() -> bool:
	NativeLibrary.ensure()
	return ClassDB.class_exists("FarGatherNative")


# --- Hooks from chunk_view.gd ----------------------------------------------------------------

## Whether a build of this chunk leaves out what its merged mesh draws (or is about to).
static func skips(cv) -> bool:
	var s: State = cv.far
	return s.far and (s.covers or not s.full)


static func _kept_type(proto_type: String) -> bool:
	if KEEP_TYPES.has(proto_type):
		return true
	if turret_color and TURRET_TYPES.has(proto_type):
		return true
	if not far_trees and (proto_type == "tree" or proto_type == "plant"):
		return true
	if keep_inserters and proto_type == "inserter" and (ModelLods.quality_name == "high" or ModelLods.quality_name == "ultra"):
		return true
	return false


## Whether an entity of this type drawn with `mesh` (null: a placeholder) goes in a merged mesh. With
## a graphics list a building without a model is its own picture on a card (chunk_view.gd), never a
## box, and the card stays as it is far away too.
static func merges(proto_type: String, mesh: Mesh) -> bool:
	if mesh == null:
		return not _kept_type(proto_type) and not SpriteStandins.in_use()
	return not _kept_type(proto_type) and bakeable(mesh)


## After a chunk's build (`skipped`: whether it left the merged entities out), or after it added
## MultiMeshes a build left for later (`skipped` null).
static func built(cv, skipped) -> void:
	var s: State = cv.far
	if skipped != null:
		s.full = not skipped
		if skipped:
			s.hidden = []  # the build let them go
	if s.node != null:
		var fc = _owner(cv)
		if not s.far and cv.pending.is_empty():
			# Near again, every MultiMesh in: the merged mesh goes (with --zoom-lod the MultiMeshes held
			# hidden while it stood in fade in as it fades out).
			if fc != null and fc._fade_ok(cv) and s.node.visible:
				fc._fade_out_merged(cv)
			elif fc == null or not fc.zfading(cv):
				_show_held(cv)
				_drop_merged(s)
		elif s.far and s.covers and s.full and (fc == null or not fc.zfading(cv)):
			_hide_full(cv)  # MultiMeshes added while the merged mesh stands for them (during a fade: at its end)
	if skipped != null and s.far:
		ask(cv)  # what it holds may have changed


## The FarChunks node a chunk's world keeps (null in a bare test chunk).
static func _owner(cv) -> Variant:
	var p: Node = cv.get_parent()
	if p == null:
		return null
	var fc = p.get("far_chunks")
	return fc if fc != null and fc.has_method("_join_fade") else null


## Whether the merged mesh draws what the MultiMesh under `key` draws (a mesh, [mesh, i], or a placeholder's String).
static func _draws(s: State, key) -> bool:
	var mesh = key[0] if key is Array else key
	return (mesh is Mesh and s.counts.has(mesh)) or (key is String and s.placeholders)


## A MultiMesh a build just made (chunk_view.gd _apply): with --zoom-lod it never pops in over the merged mesh.
## During a fade it joins it; near again under a merged mesh still standing in (a rebuild over frames) it is
## held hidden until every MultiMesh is in, then they all fade in together (built()).
static func added(cv, key, mmi: MultiMeshInstance3D) -> void:
	var s: State = cv.far
	if s == null or s.node == null or not is_instance_valid(s.node) or not _draws(s, key):
		return
	var fc = _owner(cv)
	if fc == null or fc._join_fade(cv, [mmi]):
		return
	if not s.far and s.node.visible and fc._fade_ok(cv):
		mmi.visible = false
		s.hidden.append(mmi)


## Shows the MultiMeshes held hidden behind the merged mesh; returns them.
static func _show_held(cv) -> Array:
	var s: State = cv.far
	var again: Array = []
	for hm in s.hidden:  # untyped: a typed loop variable errors on a freed element
		if is_instance_valid(hm):
			(hm as MultiMeshInstance3D).visible = true
			again.append(hm)
	if not s.hidden.is_empty():
		s.hidden = []
		cv._apply_shadows()
	return again


## Hides the chunk's MultiMeshes of what its merged mesh draws, and their shadow stand-ins.
static func _hide_full(cv) -> void:
	var s: State = cv.far
	var hid := false
	for mmi: MultiMeshInstance3D in _full_shown(cv):
		mmi.visible = false
		s.hidden.append(mmi)
		hid = true
	if hid:
		cv._apply_shadows()


## The chunk's MultiMeshes shown now of what its merged mesh draws.
static func _full_shown(cv) -> Array:
	var s: State = cv.far
	var out: Array = []
	for key in cv._nodes:
		if _draws(s, key):
			var mmi: Variant = cv._nodes[key]  # untyped: it may be freed (the view left while a fade was under way)
			if is_instance_valid(mmi) and (mmi as MultiMeshInstance3D).visible:
				out.append(mmi)
	return out


# --- Merge and unmerge cross-fades (--zoom-lod, zoom_lod.gd) -----------------------------------

const FADE_MERGE := 0
const FADE_UNMERGE := 1
## Fades under way: ChunkView -> [start on the shaders' clock (BeltBlur.shader_time), FADE_MERGE or FADE_UNMERGE,
## the MultiMeshInstance3Ds fading]. Ended by that same clock, so --fixed-fps (shader time by frames) can't cut one short.
var _zfades := {}
## Set while a cut settles (settle_now): the old picture is gone, nothing to fade from.
var _no_fade := false
## Merges and unmerges cross-faded so far (tests, probes).
var zfades_started := 0


func _fade_ok(cv) -> bool:
	return ZoomLod.on and ZoomLod.fade_on and not _no_fade and not ModelLods.full_detail and cv.is_inside_tree() and cv.visible


## A merged mesh put in over MultiMeshes still shown: it fades in as they fade out (both timed in the
## shaders), and they are hidden at the end (_zfade_end). `node_fresh`: the merged mesh wasn't shown before.
func _fade_to_merged(cv, node_fresh: bool) -> bool:
	_zfade_end(cv)
	var mmis := _full_shown(cv)
	if mmis.is_empty():
		return false
	if cv.has_method("end_lod_fades"):
		cv.end_lod_fades()  # the models' level cross-fades use the same f3d_lod_fade
	var now := BeltBlur.shader_time
	var gone := ZoomLod.fade_out_value(now)
	for mmi: MultiMeshInstance3D in mmis:
		mmi.set_instance_shader_parameter(&"f3d_lod_fade", gone)
		OpaqueFade.begin(mmi, Callable(cv, &"twin_swap"))  # (drawn with the whole shader while it fades, per instance: --opaque-early-z)
	var s: State = cv.far
	if node_fresh:
		s.node.set_instance_shader_parameter(&"f3d_lod_fade", ZoomLod.fade_in_value(now))
		OpaqueFade.begin(s.node)
	_zfades[cv] = [now, FADE_MERGE, mmis]
	cv.set("merge_fading", true)
	zfades_started += 1
	return true


## MultiMeshes shown again under the merged mesh: they fade in as it fades out, and it goes at the end.
func _fade_from_merged(cv, mmis: Array) -> void:
	if cv.has_method("end_lod_fades"):
		cv.end_lod_fades()
	var now := BeltBlur.shader_time
	var shown := ZoomLod.fade_in_value(now)
	for mmi: MultiMeshInstance3D in mmis:
		mmi.set_instance_shader_parameter(&"f3d_lod_fade", shown)
		OpaqueFade.begin(mmi, Callable(cv, &"twin_swap"))
	var s: State = cv.far
	s.node.set_instance_shader_parameter(&"f3d_lod_fade", ZoomLod.fade_out_value(now))
	OpaqueFade.begin(s.node)
	_zfades[cv] = [now, FADE_UNMERGE, mmis]
	cv.set("merge_fading", true)
	zfades_started += 1


## A chunk built whole again under its merged mesh (first seen far, or changed while far): every MultiMesh is in.
## Those held hidden while the merged mesh stood in (added()) are shown and fade in as it fades out, and it goes
## at the end (built()). None held (they were shown already): only the merged mesh fades out.
func _fade_out_merged(cv) -> void:
	var again := _show_held(cv)
	if _zfades.has(cv):
		_join_fade(cv, again)  # fading already
		return
	if not again.is_empty():
		_fade_from_merged(cv, again)
		return
	var s: State = cv.far
	var now := BeltBlur.shader_time
	s.node.set_instance_shader_parameter(&"f3d_lod_fade", ZoomLod.fade_out_value(now))
	OpaqueFade.begin(s.node)
	_zfades[cv] = [now, FADE_UNMERGE, []]
	cv.set("merge_fading", true)
	zfades_started += 1


## MultiMeshes shown while the chunk fades join its fade, at the point it has reached (in on an unmerge, out on a
## merge; ended with it). False when no fade runs.
func _join_fade(cv, mmis: Array) -> bool:
	var e: Variant = _zfades.get(cv)
	if e == null:
		return false
	var start := float((e as Array)[0])
	var value := ZoomLod.fade_in_value(start) if int((e as Array)[1]) == FADE_UNMERGE else ZoomLod.fade_out_value(start)
	for m: MultiMeshInstance3D in mmis:
		m.set_instance_shader_parameter(&"f3d_lod_fade", value)
		OpaqueFade.begin(m, Callable(cv, &"twin_swap"))
		((e as Array)[2] as Array).append(m)
	return true


## Ends the chunk's fade (done, or the chunk turning again first): every part whole, then the merge's
## MultiMeshes hidden or the unmerge's merged mesh dropped, as without the fade.
func _zfade_end(cv) -> void:
	var e: Variant = _zfades.get(cv)
	if e == null:
		return
	_zfades.erase(cv)
	if not is_instance_valid(cv):
		return
	cv.set("merge_fading", false)
	for m in (e as Array)[2]:  # untyped: an element may be freed
		if is_instance_valid(m):
			(m as MultiMeshInstance3D).set_instance_shader_parameter(&"f3d_lod_fade", 1.0)
			OpaqueFade.end(m)
	var s: State = cv.far
	if s.node != null and is_instance_valid(s.node):
		s.node.set_instance_shader_parameter(&"f3d_lod_fade", 1.0)
		OpaqueFade.end(s.node)
	if int((e as Array)[1]) == FADE_MERGE:
		if s.far and s.covers and s.full:
			_hide_full(cv)
	elif not s.far and s.node != null:
		_drop_merged(s)


func _zfades_tick() -> void:
	var now := BeltBlur.shader_time
	for cv in _zfades.keys():
		if not is_instance_valid(cv) or world.chunks.get(cv.coord) != cv:
			_zfades.erase(cv)
		elif fposmod(now - float((_zfades[cv] as Array)[0]), ZoomLod.ROLLOVER) >= ZoomLod.FADE_SECONDS:
			_zfade_end(cv)


## The last look's --zoom-lod state (stutter probe's census): whether it ran, the merge and whole-again distances,
## the circle kept whole round the character, the character's pixels a tile, fades started.
func zoom_state() -> Dictionary:
	return {"z_mode": 1 if _zoom_last else 0, "z_from": snappedf(_pass_from, 0.1), "z_full": snappedf(_pass_full, 0.1),
		"z_near": snappedf(_pass_near_focus, 0.1), "z_slack": snappedf(_pass_near_slack, 0.1), "z_focus_px": snappedf(_zoom_focus_px, 0.01) if _zoom_focus_px != INF else -1.0,
		"z_fades": zfades_started}


## Whether a chunk is cross-fading between its merged mesh and its MultiMeshes (tests).
func zfading(cv) -> bool:
	return _zfades.has(cv)


## Whether this MultiMesh is hidden behind the merged mesh (chunk_view.gd keeps its stand-in's
## shadow off then).
static func hides(cv, mmi: MultiMeshInstance3D) -> bool:
	var s: State = cv.far
	return not s.hidden.is_empty() and s.hidden.has(mmi)


static func _drop_merged(s: State) -> void:
	FreeLater.node(s.node)  # hidden now, freed in a later frame's slice (queue_free with --free-later=off)
	s.node = null
	s.covers = false
	s.triangles = 0


static func _past_far_shadow_cull(cv) -> bool:
	if cv == null:
		return false
	var p: Node = cv.get_parent()
	if p == null:
		return false
	var sun_v: Variant = p.get("sun")
	if not (sun_v is DirectionalLight3D):
		return false
	var sun := sun_v as DirectionalLight3D
	if not sun.shadow_enabled or sun.directional_shadow_max_distance <= 0.0:
		return false
	var cutoff := sun.directional_shadow_max_distance * FAR_SHADOW_CULL_FRAC
	var cv_node := cv as Node
	if cv_node == null:
		return false
	var vp := cv_node.get_viewport()
	var cam: Camera3D = vp.get_camera_3d() if cv_node.is_inside_tree() and vp != null else null
	if cam != null:
		var lo := Vector3(float(cv.coord.x * CHUNK), 0.0, float(cv.coord.y * CHUNK))
		var d := cam.global_position.distance_to(cam.global_position.clamp(lo, lo + Vector3(CHUNK, 8.0, CHUNK)))
		return d > cutoff
	if p.has_method("focus"):
		var fv: Variant = p.call("focus")
		if fv is Vector2:
			var f := fv as Vector2
			var rect := Rect2(Vector2(cv.coord * CHUNK), Vector2(CHUNK, CHUNK))
			return f.distance_to(f.clamp(rect.position, rect.end)) > cutoff
	return false


static func effective_cast(cv, cast: GeometryInstance3D.ShadowCastingSetting) -> GeometryInstance3D.ShadowCastingSetting:
	if far_shadow_cull and cast != GeometryInstance3D.SHADOW_CASTING_SETTING_OFF and _past_far_shadow_cull(cv):
		return GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	return cast


## The shadow casting the chunk's tier gives (chunk_view.gd _apply_shadows): a merged chunk inside the
## region whose shadows reach the view casts through its one simplified mesh.
static func set_cast(cv, cast: GeometryInstance3D.ShadowCastingSetting) -> void:
	var s: State = cv.far
	s.cast = cast
	var eff := effective_cast(cv, cast)
	if s.node != null and s.node.cast_shadow != eff:
		s.node.cast_shadow = eff


## Gathers a far chunk again and merges it.
static func ask(cv) -> void:
	var s: State = cv.far
	s.serial += 1
	s.phase = ASKED
	_asked.append(cv)


# --- Which meshes merge, and how ---------------------------------------------------------------

## A mesh merges when its arrays are on the CPU (model_library.gd keeps them; primitive meshes make
## them there) and none of its surfaces moves in the shader (creatures' rigs) or is cut out with an
## external texture (`ALPHA_CLIP`). Leaf surfaces merge when `far_trees` is on.
static func bakeable(mesh: Mesh) -> bool:
	if not _bakeable.has(mesh):
		var kind := 1 if (mesh is PrimitiveMesh or (mesh is ArrayMesh and mesh.has_meta(ModelLods.ARRAYS_META))) else 0
		if kind != 0:
			for i in mesh.get_surface_count():
				# (Only an ArrayMesh says its primitive; a PrimitiveMesh's surfaces are triangles.)
				if mesh is ArrayMesh and (mesh as ArrayMesh).surface_get_primitive_type(i) != Mesh.PRIMITIVE_TRIANGLES:
					kind = 0
					break
				var sm := mesh.surface_get_material(i) as ShaderMaterial
				if sm != null:
					if sm.shader == ModelLibrary.FactorioClipShader or int(_param(sm, "rig_mode", 0)) != 0:
						kind = 0
						break
					if sm.shader == FactorioLeafShader:
						kind = 2
		_bakeable[mesh] = kind
	var k: int = _bakeable[mesh]
	return k == 1 or (k == 2 and far_trees)


static func _param(sm: ShaderMaterial, name: String, default: Variant) -> Variant:
	var v: Variant = sm.get_shader_parameter(name)
	return default if v == null else v


## A pack's canopy is coloured as the crown's shaded inside, and far away it is all there is of the crown: the
## close leaf cards are about 1.45 times as bright (tree-01..09). A copy of its arrays with the colour lifted.
const CANOPY_LIFT := 1.4


static func lifted_canopy(arrays: Array) -> Array:
	if not arrays[Mesh.ARRAY_COLOR] is PackedColorArray:
		return arrays
	var out := arrays.duplicate()
	var colours := (arrays[Mesh.ARRAY_COLOR] as PackedColorArray).duplicate()
	for v in colours.size():
		var c := colours[v]
		colours[v] = Color(c.r * CANOPY_LIFT, c.g * CANOPY_LIFT, c.b * CANOPY_LIFT, c.a)
	out[Mesh.ARRAY_COLOR] = colours
	return out


## What a surface's material makes of its vertices (the uniforms factorio_material reads, with its
## defaults), or {} for a surface left out: see-through light that fades away (a thruster's plume).
static func _surface_params(material: Material) -> Dictionary:
	var p := {"albedo": Color(0.2, 0.2, 0.2), "tint": Color.WHITE, "part_data": 0.0, "part_colors": true, "vertex_data": 0.0,
		"desaturate": 0.0, "value": 1.0, "ao_strength": 1.0, "light": 1.0, "metallic": 0.0}
	var sm := material as ShaderMaterial
	if sm != null:
		if sm.shader == ModelLibrary.ThrusterPlumeShader or (sm.shader == FactorioAlphaShader and bool(_param(sm, "glow_fades", false))):
			return {}
		p["albedo"] = (_param(sm, "albedo", Color.WHITE) as Color).srgb_to_linear()
		p["tint"] = (_param(sm, "model_tint", Color.WHITE) as Color).srgb_to_linear()
		p["part_data"] = float(_param(sm, "part_data", 0.0))
		p["part_colors"] = bool(_param(sm, "part_colors", true))
		p["vertex_data"] = float(_param(sm, "vertex_data", 1.0))
		p["desaturate"] = float(_param(sm, "desaturate", 0.15))
		p["value"] = float(_param(sm, "value", 0.9))
		p["ao_strength"] = float(_param(sm, "ao_strength", 1.0))
		p["metallic"] = float(_param(sm, "metallic", 0.0))
		# A "pbr" pack's material (model_library.gd PACK_PBR_META), while packs' own shading is on.
		p["pbr"] = Looks.packs_shade and bool(_param(sm, "modeller_tex", false))
		p["pbr_light"] = Looks.light_now
		var albedo_tex: Texture2D = _param(sm, "albedo_tex", null) if bool(_param(sm, "use_albedo_tex", false)) else null
		if albedo_tex != null and albedo_tex.has_meta(ModelTextures.SMALL_META):
			p["tex"] = albedo_tex.get_meta(ModelTextures.SMALL_META)
		# Burnt remnants darken the part colours' light too; glowing parts are drawn half lit.
		p["light"] = (_param(sm, "part_light", Vector2(0.95, 0.6)) as Vector2).x / 0.95
		if bool(_param(sm, "activity_glow", false)):
			p["light"] = float(p["light"]) * 0.65
	elif material is BaseMaterial3D:
		p["albedo"] = (material as BaseMaterial3D).albedo_color.srgb_to_linear()
		p["metallic"] = (material as BaseMaterial3D).metallic
		if (material as BaseMaterial3D).vertex_color_use_as_albedo:
			p["albedo"] = Color.WHITE  # placeholders: the instance's colour comes on top
	return p


static func _ensure_bake_native() -> Object:
	return Bake._ensure_bake_native()


## The model's Bake when it is done; else starts it and returns null.
func _bake_for(mesh: Mesh) -> Bake:
	_ensure_bake_native()
	var bake: Bake = _bakes.get(mesh)
	if bake != null and (bake.shading == Looks.packs_shade or not bake.done):
		return bake if bake.done else null
	bake = Bake.new()
	bake.shading = Looks.packs_shade
	var coarser := clampf(sqrt(ModelLods.lod_threshold), 1.0, 2.2)
	bake.simplify_error = SIMPLIFY_ERROR * coarser
	bake.cell = CELL * coarser
	bake.crown_cell = 1.5 * clampf(sqrt(coarser), 1.0, 1.3)
	var kept: Array = mesh.get_meta(ModelLods.ARRAYS_META) if mesh.has_meta(ModelLods.ARRAYS_META) else []
	for i in mesh.get_surface_count():
		# A merged surface (material_rows.gd): each row's material, CUSTOM2 each vertex's row.
		var material := mesh.surface_get_material(i)
		var rows := MaterialRows.rows(material)
		var mats: Array = rows if not rows.is_empty() else [material]
		var params: Array = []
		for m in mats:
			params.append(_surface_params(m))
		if params.all(func(p: Dictionary) -> bool: return p.is_empty()):
			continue
		var a: Array = kept[i] if i < kept.size() else (mesh as PrimitiveMesh).get_mesh_arrays()
		var sm := material as ShaderMaterial
		if sm != null and sm.shader == FactorioLeafShader:
			if bake.leaf_tints.is_empty():
				bake.leaf_tints = ModelLods.leaf_tints_of(mats)
			# The loader kept the authored solid crown off the visible mesh.
			var canopies: Dictionary = mesh.get_meta(ModelLods.FAR_CANOPY_META, {})
			if canopies.has(i):
				a = canopies[i] if Looks.tree_far_light_old else lifted_canopy(canopies[i])
				bake.cell = maxf(bake.cell, 0.32)
			bake.crown_surfaces.append([a[Mesh.ARRAY_VERTEX], a[Mesh.ARRAY_NORMAL], a[Mesh.ARRAY_COLOR], a[Mesh.ARRAY_CUSTOM1],
				a[Mesh.ARRAY_INDEX], params, a[Mesh.ARRAY_CUSTOM2] if not rows.is_empty() else null, a[Mesh.ARRAY_TEX_UV],
				bool(_param(sm, "leaf_core", false))])
			continue
		bake.surfaces.append([a[Mesh.ARRAY_VERTEX], a[Mesh.ARRAY_NORMAL], a[Mesh.ARRAY_COLOR], a[Mesh.ARRAY_CUSTOM1],
			a[Mesh.ARRAY_INDEX], params, a[Mesh.ARRAY_CUSTOM2] if not rows.is_empty() else null, a[Mesh.ARRAY_TEX_UV]])
	_bakes[mesh] = bake
	_bake_queue.append(bake)
	return null


# --- Each frame ------------------------------------------------------------------------------

func _process(delta: float) -> void:
	if world == null:
		return
	var t0 := Time.get_ticks_usec()
	# Belts small on screen drawn with their stand-ins: the same kind of choice per chunk.
	BeltLods.update(world, get_viewport().get_camera_3d() if is_inside_tree() else null, delta)
	_decide(delta, true)
	if FarMergeCache.disk_on():
		_ensure_disk()
	_collect()
	_poll_bakes()
	_start_merges()
	_install()
	if not _zfades.is_empty():
		_zfades_tick()
	_refresh_far_shadow_cull()
	var spent := Time.get_ticks_usec() - t0
	main_usec += spent
	if Probing.on:
		world.prof["far"] = int(world.prof.get("far", 0)) + spent


## Whether a chunk drawn at `px` pixels a tile merges (screen-size mode, S9), from `was_far`.
## Orthographic views (F6) have uniform tile size and use no hysteresis gap.
static func merge_at(px: float, was_far: bool, orthographic: bool, scale := 1.0) -> bool:
	var s := clampf(scale, LOD_SCALE_MIN, LOD_SCALE_MAX)
	var mb := MERGE_BELOW_PX * s
	var fa := FULL_ABOVE_PX * s
	if px > (mb if orthographic else fa):
		return false
	return px < mb or was_far


## Distance thresholds [merge_dist, full_dist] for a perspective camera under screen-size merging
## (capped at BeltLods.MAX_LINES via BeltLods.view_pixels so 4K matches 1080p).
static func screen_distances(cam: Camera3D, vp: Viewport, scale := 1.0) -> Vector2:
	var size := Vector2(1920, 1080)
	if vp != null:
		size = Vector2((vp as Window).size) if vp is Window else vp.get_visible_rect().size
	var vp_scale := 1.0
	if vp != null and not Settings.temporal_scaling_mode(vp):
		vp_scale = vp.scaling_3d_scale
	var pixels := BeltLods.view_pixels(size, vp_scale, cam.keep_aspect == Camera3D.KEEP_WIDTH)
	var focal := pixels / maxf(2.0 * tan(deg_to_rad(cam.fov) * 0.5), 0.001)
	var s := clampf(scale, LOD_SCALE_MIN, LOD_SCALE_MAX)
	return Vector2(focal / (MERGE_BELOW_PX * s), focal / (FULL_ABOVE_PX * s))


## A cut (view_ahead.gd, world.gd): the look under way dropped and a new one made through every chunk now,
## without the budget, so chunks near the new view unmerge (their MultiMeshes shown again) this frame.
## Chunks that must be built again for it (redraw) still come under world.gd's budget: announcing the
## viewpoint ahead covers those.
func settle_now() -> void:
	if world == null:
		return
	_pass_next = _pass_todo.size()
	_check_timer = CHECK_INTERVAL
	_decide_prev_valid = false
	_no_fade = true
	for fcv in _zfades.keys():
		_zfade_end(fcv)
	# cam-spike F2 (ViewAhead.settle_view; `--cut-settle=whole` = every chunk now): the look's chunks in the
	# camera's view (and round it) first and only those now; the rest of the look goes on a slice a frame
	# under the usual budget (_decide's pass under way), in the order chunks are kept.
	var cam := get_viewport().get_camera_3d() if is_inside_tree() else null
	_settle_view_first = ViewAhead.settle_view and cam != null and not ModelLods.full_detail and not ViewAhead.active()
	_settle_cam = cam
	_settle_stop = -1
	_decide(0.0, false)
	var stop := _settle_stop if _settle_view_first and _settle_stop >= 0 else _pass_todo.size()
	_settle_view_first = false
	_settle_cam = null
	_slice_limit = stop
	while _pass_next < stop:
		_decide_slice(0, false)
	_slice_limit = -1
	_no_fade = false


var _settle_view_first := false
var _settle_cam: Camera3D = null
## The look's chunks in the cut's view come first in _pass_todo, this many (-1: no view-first look started).
var _settle_stop := -1
## settle_now's slices stop here (-1: a slice's DECIDE_SLICE only).
var _slice_limit := -1


func detail_distance() -> float:
	return _pass_from


func reset_decide() -> void:
	_pass_points = []
	_pass_looks = []
	_ahead_gen = -1
	_far_count = 0
	_decide_count = 0
	_decide_incremental = false
	_decide_prev_valid = false
	_decide_prev_coarse = false
	_decide_prev_by_cam = true
	_decide_prev_near_focus = NEAR_FOCUS
	_decide_prev_from = -1.0
	_decide_prev_full = -1.0
	_char_zoom_tier = 0
	_decide_added.clear()
	_decide_queued.clear()
	_prev_runs_from.clear()
	_prev_runs_full.clear()
	_prev_runs_near.clear()
	_prev_runs_far_focus.clear()
	_prev_runs_coarse_from.clear()
	_prev_runs_coarse_full.clear()
	_pass_todo = []
	_pass_next = 0
	_covered.clear()
	_waiting_dirty = false
	_waiting_more = false
	_waiting_last_len = 0
	_waiting_sort_focus = Vector2(INF, INF)


func note_added(c: Vector2i) -> void:
	_decide_count += 1
	_decide_added.append(c)
	if enabled and _decide_prev_valid and world != null:
		var cv = world.chunks.get(c)
		if cv != null:
			var rect := Rect2(Vector2(c * CHUNK), Vector2(CHUNK, CHUNK))
			var lo := Vector3(rect.position.x, 0.0, rect.position.y)
			var d := _pass_at.distance_to(_pass_at.clamp(lo, lo + Vector3(CHUNK, 8.0, CHUNK)))
			var near_focus := _pass_focus.distance_to(_pass_focus.clamp(rect.position, rect.end))
			if merge_from > 0.0 and merge_from < NEAR_FOCUS:
				near_focus = INF
			if d > _pass_from and near_focus > _pass_near_focus + _pass_near_slack:
				var s: State = cv.far
				if not s.far:
					s.far = true
					s.coarse = far_coarse and not _pass_ortho and d > _pass_coarse_from
					_far_count += 1


func note_unloaded(cv) -> void:
	_decide_count = maxi(_decide_count - 1, 0)
	if cv != null:
		_decide_queued.erase(cv.coord)
		_covered.erase(cv.coord)
		if cv.far.far:
			_far_count = maxi(_far_count - 1, 0)


func _run_annulus_diff(rows: Dictionary, at: Vector3, close_merge: bool, collect: bool) -> void:
	var nat: Object = _ensure_bake_native()
	if nat == null:
		return
	var prev_runs := {
		"from": _prev_runs_from,
		"full": _prev_runs_full,
		"coarse_from": _prev_runs_coarse_from,
		"coarse_full": _prev_runs_coarse_full,
		"near": _prev_runs_near,
		"far_focus": _prev_runs_far_focus,
	}
	var res: Dictionary = nat.call("diff_annulus_runs", rows, prev_runs, at, _pass_focus,
		_pass_from, _pass_full, _pass_coarse_from, _pass_coarse_full,
		_pass_near_focus, _pass_near_slack, far_coarse, close_merge, collect,
		world.chunks, _decide_added)
	var next_runs: Dictionary = res["runs"]
	_prev_runs_from = next_runs["from"]
	_prev_runs_full = next_runs["full"]
	_prev_runs_coarse_from = next_runs["coarse_from"]
	_prev_runs_coarse_full = next_runs["coarse_full"]
	_prev_runs_near = next_runs["near"]
	_prev_runs_far_focus = next_runs["far_focus"]
	if collect:
		_pass_todo = res["todo"]
		_pass_next = 0
		_decide_queued = res["queued"]
		_decide_added.clear()


## Which chunks are far: by screen size (MERGE_BELOW_PX / FULL_ABOVE_PX, S9) when a camera is active,
## or fallback MERGE_FROM with SLACK when headless / --far-merge-screen=off / --far-merge-from, never
## near the focus. A chunk going far is gathered for merging; one coming near is built in full again.
func _decide(delta: float, use_budget := false) -> void:
	_check_timer += delta
	if _pass_next < _pass_todo.size():
		var t_mid := Time.get_ticks_usec()
		var until_mid := 0
		if use_budget and not ModelLods.full_detail:
			var allow_mid := FrameBudget.grant(&"far_decide")
			if FrameBudget.shared and allow_mid <= 0:
				FrameBudget.waiting(&"far_decide", _pass_todo.size() - _pass_next)
				return
			until_mid = Time.get_ticks_usec() + allow_mid
		_decide_slice(until_mid, use_budget, t_mid)
		return
	var cam := get_viewport().get_camera_3d() if is_inside_tree() else null
	var by_cam: bool = true if world == null or world.get("lod_by_camera") == null else bool(world.get("lod_by_camera"))
	# --zoom-lod in normal play: merged by the size on screen from the camera (zoom_lod.gd), the
	# character's surroundings (NEAR_FOCUS) whole as before.
	var zoom_mode: bool = not by_cam and ZoomLod.on and cam != null and merge_from <= 0.0
	_zoom_last = zoom_mode
	var focus_pt: Vector2 = world.focus()
	var at := (cam.global_position if cam != null else Vector3(focus_pt.x, 30.0, focus_pt.y)) if by_cam or zoom_mode else Vector3(focus_pt.x, 0.0, focus_pt.y)
	var ahead_gen := ViewAhead.generation
	if ViewAhead.active() == _pass_points.is_empty():
		ahead_gen = -2  # ran out since the last look
	if _check_timer < CHECK_INTERVAL and enabled == _last_enabled and at.distance_to(_last_camera) < 8.0 and ahead_gen == _ahead_gen:
		if use_budget:
			FrameBudget.waiting(&"far_decide", 0)
		return
	if not enabled and not _last_enabled and _far_count == 0:
		if use_budget:
			FrameBudget.waiting(&"far_decide", 0)
		return  # off, and nothing left merged
	var t_start := Time.get_ticks_usec()
	var until := 0
	if use_budget and not ModelLods.full_detail:
		var allow := FrameBudget.grant(&"far_decide")
		if FrameBudget.shared and allow <= 0:
			FrameBudget.waiting(&"far_decide", maxi(world.chunks.size(), 1))
			return
		until = Time.get_ticks_usec() + allow
	_check_timer = 0.0
	_last_camera = at
	_last_enabled = enabled
	_pass_at = at
	_pass_focus = focus_pt
	# Viewpoints announced ahead (view_ahead.gd): chunks measured to the nearest of them too. The row runs
	# follow one circle, so a look with them (and the one after) goes through every chunk.
	_ahead_gen = ViewAhead.generation
	_pass_points = ViewAhead.points()
	_pass_looks = ViewAhead.looks()
	_pass_ortho = false
	_pass_ortho_far = false
	if merge_from > 0.0:
		_pass_from = merge_from
		_pass_full = merge_from - SLACK
		_pass_coarse_from = _pass_from * 2.8
		_pass_coarse_full = _pass_from * 2.2
	elif zoom_mode:
		var zscale := lod_scale  # (not --far-merge-sooner: that tuned the character tiers; --zoom-lod-px is this one's knob)
		var lines := ZoomLod.picture_lines(cam.get_viewport())
		if cam.projection == Camera3D.PROJECTION_ORTHOGONAL:
			_pass_ortho = true
			_zoom_focus_px = ZoomLod.px_ortho(cam.size, lines)
			_zoom_ortho_far = ZoomLod.merged_at(_zoom_focus_px, _zoom_ortho_far, zscale)
			_pass_ortho_far = _zoom_ortho_far
		else:
			_zoom_focus_px = ZoomLod.px_at(ViewPriority.camera_zoom_distance(cam, focus_pt), cam.fov, lines)
			var zd := ZoomLod.distances(cam.fov, lines, zscale)
			_pass_from = zd.x
			_pass_full = zd.y
			_pass_coarse_from = _pass_from * (MERGE_BELOW_PX / COARSE_BELOW_PX)
			_pass_coarse_full = _pass_full * (FULL_ABOVE_PX / COARSE_ABOVE_PX)
	elif not by_cam:
		if ViewPriority.char_lod_zoom and cam != null:
			_char_zoom_tier = char_zoom_tier_for(_char_zoom_tier, ViewPriority.camera_zoom_distance(cam, focus_pt))
		else:
			_char_zoom_tier = 0
		var s := clampf(lod_scale * merge_sooner, LOD_SCALE_MIN, LOD_SCALE_MAX)
		var zoom_scale: float = CHAR_ZOOM_SCALE[_char_zoom_tier]
		_pass_from = (CHAR_MERGE_FROM * zoom_scale) / s
		_pass_full = (CHAR_FULL_ABOVE * zoom_scale) / s
		_pass_coarse_from = _pass_from * (MERGE_BELOW_PX / COARSE_BELOW_PX)
		_pass_coarse_full = _pass_full * (FULL_ABOVE_PX / COARSE_ABOVE_PX)
	elif screen_size and cam != null:
		var vp := cam.get_viewport()
		if cam.projection == Camera3D.PROJECTION_ORTHOGONAL:
			var size := Vector2(1920, 1080)
			if vp != null:
				size = Vector2((vp as Window).size) if vp is Window else vp.get_visible_rect().size
			var scale := 1.0
			if vp != null and not Settings.temporal_scaling_mode(vp):
				scale = vp.scaling_3d_scale
			var pixels := BeltLods.view_pixels(size, scale, cam.keep_aspect == Camera3D.KEEP_WIDTH)
			var px := pixels / maxf(cam.size, 0.001)
			_pass_ortho = true
			_pass_ortho_far = merge_at(px, false, true, lod_scale * merge_sooner)
		else:
			var dists := screen_distances(cam, vp, lod_scale * merge_sooner)
			_pass_from = dists.x
			_pass_full = dists.y
			_pass_coarse_from = _pass_from * (MERGE_BELOW_PX / COARSE_BELOW_PX)
			_pass_coarse_full = _pass_full * (FULL_ABOVE_PX / COARSE_ABOVE_PX)
	else:
		_pass_from = MERGE_FROM / clampf(lod_scale * merge_sooner, LOD_SCALE_MIN, LOD_SCALE_MAX)
		if world.sun != null:
			var shadows: float = world.sun.directional_shadow_max_distance
			_pass_from = maxf(_pass_from, minf(shadows, merge_cap) if merge_cap > 0.0 else shadows)
		_pass_full = _pass_from - SLACK
		_pass_coarse_from = _pass_from * 2.8
		_pass_coarse_full = _pass_from * 2.2
	_pass_near_focus = minf(NEAR_FOCUS, maxf(16.0, _pass_full * 0.65))
	if zoom_mode:
		# Zoomed out, the whole circle round the character shrinks with its tiles' size on screen.
		_pass_near_focus = minf(_pass_near_focus, ZoomLod.near_radius(_zoom_focus_px, NEAR_FOCUS, lod_scale))
	_pass_near_slack = minf(SLACK * 0.5, maxf(4.0, (_pass_from - _pass_full) * 0.5))
	if zoom_mode:
		# The band at the circle's edge a quarter of it (4 tiles at 16): 12 tiles brought a 16-tile circle back
		# to the 28 the character tiers keep at the furthest zoom.
		_pass_near_slack = minf(_pass_near_slack, maxf(ZoomLod.NEAR_SLACK_MIN, _pass_near_focus * ZoomLod.NEAR_SLACK_SHARE))
	var close_merge := merge_from > 0.0 and merge_from < NEAR_FOCUS
	var use_rows: bool = decide_row_runs and enabled and not _pass_ortho and _decide_prev_valid \
		and close_merge == _decide_prev_close and far_coarse == _decide_prev_coarse and (by_cam or zoom_mode) == _decide_prev_by_cam \
		and is_equal_approx(_pass_from, _decide_prev_from) and is_equal_approx(_pass_full, _decide_prev_full) \
		and is_equal_approx(_pass_near_focus, _decide_prev_near_focus) and world.chunks.size() == _decide_count \
		and _pass_points.is_empty()
	if use_rows:
		_decide_incremental = true
		_run_annulus_diff(world.chunks_by_row(), at, close_merge, true)
	else:
		_decide_incremental = false
		_far_count = 0
		_decide_count = world.chunks.size()
		_decide_added.clear()
		_decide_queued.clear()
		_decide_prev_valid = decide_row_runs and enabled and not _pass_ortho and _pass_points.is_empty()
		_decide_prev_close = close_merge
		_decide_prev_coarse = far_coarse
		_decide_prev_by_cam = by_cam or zoom_mode
		_decide_prev_near_focus = _pass_near_focus
		_decide_prev_from = _pass_from
		_decide_prev_full = _pass_full
		if _decide_prev_valid:
			_prev_runs_from.clear()
			_prev_runs_full.clear()
			_prev_runs_coarse_from.clear()
			_prev_runs_coarse_full.clear()
			_prev_runs_near.clear()
			_prev_runs_far_focus.clear()
			_run_annulus_diff(world.chunks_by_row(), at, close_merge, false)
		else:
			_prev_runs_from.clear()
			_prev_runs_full.clear()
			_prev_runs_coarse_from.clear()
			_prev_runs_coarse_full.clear()
			_prev_runs_near.clear()
			_prev_runs_far_focus.clear()
		_pass_todo = world.chunks.keys()
		_pass_next = 0
		if _settle_view_first:
			var in_view := ViewAhead.view_chunks(_settle_cam, _pass_todo, CHUNK)
			var rest: Array = []
			var first: Array = []
			for c: Vector2i in _pass_todo:
				(first if in_view.has(c) else rest).append(c)
			_settle_stop = first.size()
			_pass_todo = first + rest
			return  # settle_now runs the view's slice itself
	_decide_slice(until, use_budget, t_start)


## One look's chunks go through a slice a frame: at view distance 50 a look at all 10,201 at once
## took 10-20 ms. A look under way finishes before the next starts.
const DECIDE_SLICE := 1500
var _pass_todo: Array = []
var _pass_next := 0
var _pass_at := Vector3.ZERO
var _pass_focus := Vector2.ZERO
var _pass_from := MERGE_FROM
var _pass_full := MERGE_FROM - SLACK
var _pass_coarse_from := MERGE_FROM * 2.8
var _pass_coarse_full := MERGE_FROM * 2.2
var _pass_near_focus := NEAR_FOCUS
## The viewpoints announced ahead (cameras, and their look points on the ground) when the look started.
var _pass_points: Array[Vector3] = []
var _pass_looks: Array[Vector2] = []
var _ahead_gen := -1
var _pass_near_slack := SLACK * 0.5
var _pass_ortho := false
var _pass_ortho_far := false
var _covered := {}  # Vector2i coord -> ChunkView with active merged node
var _shadow_cull_cam := Vector3.INF
var _shadow_cull_dist := -1.0
## --zoom-lod in an orthographic view: whether its tiles were small enough to merge at the last look (the band).
var _zoom_ortho_far := false
## --zoom-lod: pixels a tile at the character (the camera's distance to it) at the last look.
var _zoom_focus_px := INF
var _zoom_last := false


func _decide_slice(until_usec := 0, use_budget := false, t0 := 0) -> void:
	var start_usec := t0 if t0 > 0 else Time.get_ticks_usec()
	var stop := mini(_pass_next + DECIDE_SLICE, _pass_todo.size())
	if _slice_limit >= 0:
		stop = mini(stop, _slice_limit)
	var nat: Object = _ensure_bake_native()
	if nat == null:
		return
	var cfg := {
		"enabled": enabled,
		"merge_from": merge_from,
		"from": _pass_from,
		"full": _pass_full,
		"coarse_from": _pass_coarse_from,
		"coarse_full": _pass_coarse_full,
		"near_focus": _pass_near_focus,
		"near_slack": _pass_near_slack,
		"ortho": _pass_ortho,
		"ortho_far": _pass_ortho_far,
		"far_coarse": far_coarse,
		"incremental": _decide_incremental,
	}
	var res: Dictionary = nat.call("decide_slice", _pass_todo, _pass_next, stop, world.chunks,
		_pass_at, _pass_focus, PackedVector3Array(_pass_points), PackedVector2Array(_pass_looks), cfg, until_usec)
	_pass_next = int(res["next"])
	if not _decide_incremental:
		_far_count += int(res["far_add"])
	var transitions: Array = res["transitions"]
	for tr: Array in transitions:
		var cv = tr[0]
		var s: State = tr[1]
		var mode: int = int(tr[2])
		var want_coarse: bool = bool(tr[3])
		var c: Vector2i = tr[4]
		if mode == 2:
			s.coarse = want_coarse
			if cv.loaded:
				ask(cv)
			continue
		var far := mode == 1
		if _decide_incremental:
			_far_count = maxi(_far_count + (1 if far else -1), 0)
		if not _zfades.is_empty():
			_zfade_end(cv)  # turning again before its fade ended: finished first
		s.far = far
		s.coarse = want_coarse if far else false
		cv.thin_ore()  # scattered ore: one rock a tile far away, all of them near (no build)
		if far:
			if cv.loaded:
				ask(cv)
		else:
			s.serial += 1  # whatever was on its way is dropped
			s.phase = IDLE
			if cv.building or (prep_guard and world.has_method("cancel_merged_prep") and world.cancel_merged_prep(c)):
				# A build under way (yielded or a merged worker prep) decided to leave the merged
				# entities out: built again whole after it (its view alone: the kept lists serve).
				world.redraw_view(c)
			if not s.hidden.is_empty():
				# Its MultiMeshes are still there: shown again, no build.
				var again: Array = []
				for hm in s.hidden:  # untyped: a typed loop variable errors on a freed element
					if is_instance_valid(hm):
						(hm as MultiMeshInstance3D).visible = true
						again.append(hm)
				s.hidden = []
				cv._apply_shadows()
				if s.node != null:
					if _fade_ok(cv) and not again.is_empty() and s.node.visible:
						_fade_from_merged(cv, again)  # the merged mesh goes at the fade's end
					else:
						_drop_merged(s)
			elif not s.full:
				world.redraw_view(c)  # its MultiMeshes are made again; the merged mesh goes once they are in
			elif ViewAhead.on and s.node != null and cv.pending.is_empty() and not cv.building:
				# Whole, nothing hidden behind the merge (a chunk of cliffs alone: the cliff wall draws them, no
				# MultiMesh) and nothing still to add: the merged mesh goes now. It stood for good before
				# (--cut-lods=old), the wall hidden behind it.
				_drop_merged(s)
	if use_budget and not ModelLods.full_detail:
		FrameBudget.spent(&"far_decide", Time.get_ticks_usec() - start_usec, maxi(_pass_todo.size() - _pass_next, 0))


func _has_uncovered_work() -> bool:
	for cv in _asked:
		if is_instance_valid(cv) and world.chunks.get(cv.coord) == cv and not cv.far.covers and not cv.far.full and not cv.entities.is_empty():
			return true
	for entry: Array in _collecting:
		var cv = entry[0]
		if is_instance_valid(cv) and world.chunks.get(cv.coord) == cv and not cv.far.covers and not cv.far.full and not cv.entities.is_empty():
			return true
	for entry: Array in _waiting:
		var cv = entry[0]
		if is_instance_valid(cv) and world.chunks.get(cv.coord) == cv and not cv.far.covers and not cv.far.full and not cv.entities.is_empty():
			return true
	for entry: Array in _gathers:
		var cv = entry[0]
		if is_instance_valid(cv) and world.chunks.get(cv.coord) == cv and not cv.far.covers and not cv.far.full and not cv.entities.is_empty():
			return true
	for entry: Array in _merging:
		var cv = entry[2]
		if is_instance_valid(cv) and world.chunks.get(cv.coord) == cv and not cv.far.covers and not cv.far.full:
			return true
	return false


const COLLECT_BACKLOG := 16
const COLLECT_BACKLOG_SCALE := 3


## Gathers far chunks' mergeable entities, nearest the focus first, uncovered chunks ahead of
## already-drawn ones, a slice at a time (at least sixteen; on the main thread).
func _collect() -> void:
	FrameBudget.far_urgent = _has_uncovered_work()
	var keep := FarMergeCache.on()
	if keep:
		cache.check_global(_cache_global())
	if not _asked.is_empty():
		var focus: Vector2 = world.focus()
		var fresh: Array = []
		for cv in _asked:
			# A snapshot still arriving in parts is built again (and asks again) as each comes.
			if is_instance_valid(cv) and world.chunks.get(cv.coord) == cv and cv.far.phase == ASKED and not cv.is_incomplete():
				var s: State = cv.far
				if keep and _from_kept(cv, s):
					continue  # unchanged since its last merge: that mesh again, nothing gathered
				s.gather_fast = _fast_key(cv) if keep else []
				s.incomplete = false
				s.phase = GATHERING
				if collect_cache:
					s.recs = []
					s.next = -1  # read when its turn comes: the chunk's kept lists, else its records
				else:
					s.recs = cv.entities.values()
					s.next = 0
				s.groups = {}
				s.frosted = {}
				s.shared = {}
				s.tinted = []
				fresh.append([cv, s.serial])
		_asked.clear()
		var nat: Object = _ensure_bake_native()
		if nat != null:
			fresh = nat.call("sort_far_priority", fresh, focus)
		var has_urgent := fresh.any(func(e: Array) -> bool: return not e[0].far.covers and not e[0].far.full)
		if has_urgent:
			var live: Array = []
			for e: Array in _collecting:
				if _current(e, GATHERING):
					live.append(e)
				else:
					_drop_job(e)
			_collecting = fresh + live
			if nat != null:
				_collecting = nat.call("sort_far_priority", _collecting, focus)
		else:
			_collecting.append_array(fresh)
	var started := Time.get_ticks_usec()
	if not _gathers.is_empty():
		_poll_gathers()
	if _collecting.is_empty():
		if _gathers.is_empty():
			FrameBudget.waiting(&"far_collect", 0)
		else:
			FrameBudget.spent(&"far_collect", Time.get_ticks_usec() - started, _gathers.size())
		return
	var looked := 0
	# (FrameBudget.reduce_floors, P4) A backlog (a run leaves a couple of hundred chunks to gather, each drawn in full
	# until merged) takes up to COLLECT_BACKLOG_SCALE times the slice.
	var scale := COLLECT_BACKLOG_SCALE if FrameBudget.reduce_floors and _collecting.size() > COLLECT_BACKLOG else 1
	var allow := FrameBudget.grant(&"far_collect", scale)
	while allow > 0 and not _collecting.is_empty():
		var entry: Array = _collecting[0]
		if not _current(entry, GATHERING):
			_drop_job(entry)
			_collecting.pop_front()
			continue
		var cv = entry[0]
		var s: State = cv.far
		if s.next < 0:
			s.next = 0
			var tf := Time.get_ticks_usec()
			var native := gather_native()
			var job: Array = _lists_job(cv, s) if native else []
			if not job.is_empty():
				# The kept lists in C++ (on the job pool, or here with --far-gather=native); the slow records
				# here meanwhile, into groups of their own put after the lists' (_put_lists).
				s.recs = cv.draw_lists.far_slow
				s.incomplete = s.incomplete or not cv.draw_lists.complete()
				cv.count("far_from_lists")
				if gather_mode == "native":
					var nat: RefCounted = job[0]
					nat.call("run")
					_put_lists(s, nat, job[1])
				else:
					entry = [cv, entry[1], JobPool.submit(Callable(job[0], &"run"), JobPool.FAR, "far gather", job[0]), job[0], job[1]]
					_collecting[0] = entry
			else:
				s.recs = cv.entities.values()
			cv.count("us_far_fill", Time.get_ticks_usec() - tf)
			looked += 16
		while s.next < s.recs.size():
			if looked >= 16 and (looked & 15) == 0 and Time.get_ticks_usec() - started > allow:
				FrameBudget.spent(&"far_collect", Time.get_ticks_usec() - started, _collecting.size() + _gathers.size())
				return
			_gather(cv, s, s.recs[s.next])
			s.next += 1
			looked += 1
		_collecting.pop_front()
		s.recs = []
		if entry.size() > 2:
			# Its lists' job: put in now if done; still queued (behind longer far jobs) it runs here now
			# (JobPool.finish takes a queued job off its lane), a few µs in C++; running, put in when done
			# (_poll_gathers).
			if JobPool.is_done(entry[2]) or not JobPool.started(entry[2]):
				_gathered_job(entry)
			else:
				_gathers.append(entry)
			continue
		_gathered(entry)
	FrameBudget.spent(&"far_collect", Time.get_ticks_usec() - started, _collecting.size() + _gathers.size())


## A chunk's gather done: it waits for its models' bakes (_start_merges).
func _gathered(entry: Array) -> void:
	var s: State = entry[0].far
	s.shared = {}
	if entry[0].looks != null:
		s.frosted = entry[0].looks.split_far(entry[0], s.groups)
	s.phase = WAITING
	s.checked = false
	_waiting.append([entry[0], entry[1]])
	_waiting_dirty = true
	_progress += 1


## (--far-gather=job) Finished lists' jobs put in, in the order their chunks were read; stale ones let go.
func _poll_gathers() -> void:
	var i := 0
	while i < _gathers.size():
		var entry: Array = _gathers[i]
		if not _current(entry, GATHERING):
			_drop_job(entry)
			_gathers.remove_at(i)
			continue
		if not JobPool.is_done(entry[2]):
			i += 1
			continue
		_gathers.remove_at(i)
		_gathered_job(entry)


## A dropped entry's lists' job let go: a queued one never runs, a running one is dropped when done (its
## FarGatherNative is the job's hold, freed on the main thread by the pool).
static func _drop_job(entry: Array) -> void:
	if entry.size() > 2:
		JobPool.release(entry[2])


## A chunk's lists' job done and its slow records read: the groups put together and the chunk on its way.
func _gathered_job(entry: Array) -> void:
	JobPool.finish(entry[2])
	if not _current(entry, GATHERING):
		(entry[3] as RefCounted).call("clear")
		return
	_put_lists(entry[0].far, entry[3], entry[4])
	_gathered(entry)


## The kept lists' job for a chunk gathered into `s` (fill_from_lists' work, its per-instance loop left to FarGatherNative):
## [FarGatherNative with its input set, the models by id], or [] when its lists can't be used.
func _lists_job(cv, s: State) -> Array:
	var lists = cv.get("draw_lists")
	if lists == null or cv.building or world == null:
		return []
	var dirty = world.get("_dirty")
	if dirty is Dictionary and (dirty as Dictionary).get(cv.coord, false) == true:
		return []
	if not cv.lists_valid(world.protos, null):
		return []
	var ids := {}
	var meshes: Array = []
	var base_ids := PackedInt32Array()
	var base_xf: Array = []
	var part_start := PackedInt32Array()
	var part_ids := PackedInt32Array()
	var part_up := PackedByteArray()
	for mesh: Mesh in lists.far_xf:
		var ptype: String = lists.far_type[mesh]
		if _kept_type(ptype) or not bakeable(mesh):
			continue
		if not ids.has(mesh):
			ids[mesh] = meshes.size()
			meshes.append(mesh)
		part_start.append(part_ids.size())
		base_ids.append(int(ids[mesh]))
		base_xf.append(cv.looks.grown(lists.far_xf[mesh]) if ptype == "plant" and cv.looks != null else lists.far_xf[mesh])
		if ptype == "tree" or ptype == "plant":
			s.nature[mesh] = true
		for part: ModelLibrary.AnimPart in lists.far_parts[mesh]:
			if part.lit or part.mesh == null or not bakeable(part.mesh):
				continue
			if not ids.has(part.mesh):
				ids[part.mesh] = meshes.size()
				meshes.append(part.mesh)
			part_ids.append(int(ids[part.mesh]))
			part_up.append(1 if part.upright else 0)
	part_start.append(part_ids.size())
	var nat: RefCounted = ClassDB.instantiate("FarGatherNative")
	nat.call("set_input", meshes.size(), base_ids, base_xf, part_start, part_ids, part_up)
	return [nat, meshes]


## FarGatherNative's groups as s.groups, with what the chunk's slow records added meanwhile (s.groups so
## far) after them: the same groups, in the same order, as fill_from_lists then _gather would make.
static func _put_lists(s: State, nat: RefCounted, meshes: Array) -> void:
	var order: PackedInt32Array = nat.call("order")
	var out: Array = nat.call("groups")
	var sh: PackedByteArray = nat.call("shared")
	var slow: Dictionary = s.groups
	var groups := {}
	var shared := {}
	for i in order.size():
		var mesh: Mesh = meshes[order[i]]
		groups[mesh] = out[i]
		if sh[i] != 0:
			shared[mesh] = true
	for mesh: Mesh in slow:
		if not groups.has(mesh):
			groups[mesh] = slow[mesh]
			continue
		if shared.has(mesh):
			groups[mesh] = (groups[mesh] as Array).duplicate()
			shared.erase(mesh)
		(groups[mesh] as Array).append_array(slow[mesh])
	s.groups = groups
	s.shared = shared
	nat.call("clear")


## Whether a queued [ChunkView, serial] is still the chunk's latest, in `phase`.
func _current(entry: Array, phase: int) -> bool:
	var cv = entry[0]
	if not is_instance_valid(cv) or world.chunks.get(cv.coord) != cv:
		return false
	var s: State = cv.far
	return s.far and s.serial == int(entry[1]) and s.phase == phase


## One entity into its chunk's groups, as chunk_view.gd build_entities would draw it (merges() true).
func _gather(cv, s: State, rec) -> void:
	var protos = world.protos
	var proto = protos.entity(rec.proto_id)
	if proto == null or rec.extra.has("gh") or rec.extra.has("tg") or ModelLibrary.hidden(proto.name) or _kept_type(proto.type):
		return
	if rec.extra.has("hid"):
		return  # (predicted.gd clear_run, as chunk_view.gd)
	if ModelLibrary.REMNANT_TYPES.has(proto.type):
		var remnant: Array = cv._remnant(protos, proto, rec)
		if not remnant.is_empty() and bakeable(remnant[0]):
			_add(s, remnant[0], remnant[1])
		return
	if collect_cache and "cache_gen" in rec and int(rec.cache_gen) == ModelLibrary.generation and rec.cache_mesh != null \
			and not rec.extra.has("cb") and rec.belt_ends == 0:
		# The model the near build resolved for it (chunk_view.gd's record cache), not asked again.
		var cmesh: Mesh = rec.cache_mesh
		if not bakeable(cmesh):
			return
		var cxform: Transform3D = rec.cache_xform
		if proto.type == "plant" and cv.looks != null:
			cxform = cv.looks.grown([cxform])[0]
		_add(s, cmesh, cxform)
		if proto.type == "tree" or proto.type == "plant":
			s.nature[cmesh] = true
		for part: ModelLibrary.AnimPart in rec.cache_parts:
			if part.lit or part.mesh == null or not bakeable(part.mesh):
				continue
			_add(s, part.mesh, Transform3D(Basis.IDENTITY, cxform.origin) if part.upright else cxform)
		return
	var resolved := ModelLibrary.resolve_entity(proto.name, proto.type, rec.extra, rec.dir)
	if not resolved[0]:
		s.incomplete = true  # (its model on its way: this merge isn't kept)
		return
	var mesh: Mesh = resolved[1]
	if mesh == null:
		if not merges(proto.type, null):
			return  # a card (sprite_standins.gd), drawn by the chunk itself
		var color: Color = ModelLibrary.NEUTRAL_COLOR if ModelLibrary.NEUTRAL_PROTOS.has(proto.name) else proto.color
		var shape: Mesh = Visuals.cone_mesh() if Visuals.is_cone(proto) else Visuals.box_mesh()
		s.tinted.append([shape, Visuals.placeholder_transform(proto, rec.pos, rec.dir, Visuals.height_for(proto)), color.srgb_to_linear()])
		return
	if not bakeable(mesh):
		return
	var xform: Transform3D = cv._model_transform(proto, rec)
	if proto.type == "plant" and cv.looks != null:
		xform = cv.looks.grown([xform])[0]
	_add(s, mesh, xform)
	if proto.type == "tree" or proto.type == "plant":
		s.nature[mesh] = true
	var parts: Array = resolved[2]
	for part: ModelLibrary.AnimPart in parts:
		# Parts at rest; lit parts (signal lenses) show only by state.
		if part.lit or part.mesh == null or not bakeable(part.mesh):
			continue
		_add(s, part.mesh, Transform3D(Basis.IDENTITY, xform.origin) if part.upright else xform)
	if rec.extra.has("cb"):
		for place: Array in ModelLibrary.cargo_places(int(rec.extra["cb"]), xform.origin):
			if not ModelLibrary.ready(place[0]):
				s.incomplete = true
			else:
				var piece := ModelLibrary.mesh_for(place[0])
				if piece != null and bakeable(piece):
					_add(s, piece, Transform3D(Basis(), place[1]))
	if rec.belt_ends != 0:
		# As near (chunk_view.gd _add_belt_ends): on belts, splitters' halves and undergrounds' open ends,
		# with their moving parts at rest unless the model has them there already.
		var inverse := xform.affine_inverse()
		for place: Array in ModelLibrary.belt_end_places(proto.name, proto.type, rec.dir, rec.pos, rec.belt_ends, xform.origin.y):
			if not ModelLibrary.ready(place[0]):
				s.incomplete = true
				continue
			var end := ModelLibrary.mesh_for(place[0])
			if end == null or not bakeable(end):
				continue
			var at: Transform3D = place[1]
			_add(s, end, at)
			for part: ModelLibrary.AnimPart in ModelLibrary.parts_for(place[0]):
				if not part.lit and part.mesh != null and bakeable(part.mesh) and not ModelLibrary.part_doubled(part, inverse * at, parts):
					_add(s, part.mesh, at)


static func _add(s: State, mesh: Mesh, xform: Transform3D) -> void:
	if not s.groups.has(mesh):
		s.groups[mesh] = []
	elif not s.shared.is_empty() and s.shared.has(mesh):
		s.groups[mesh] = (s.groups[mesh] as Array).duplicate()
		s.shared.erase(mesh)
	(s.groups[mesh] as Array).append(xform)


## Takes in finished bakes and starts waiting ones.
func _poll_bakes() -> void:
	for i in range(_baking.size() - 1, -1, -1):
		var entry: Array = _baking[i]
		if not _task_done(entry[0]):
			continue
		_task_finish(entry[0])
		var bake: Bake = entry[1]
		bake.done = true
		if not bake.imp.is_empty():
			bake.imp_layer = TreeImpostor.put(bake.imp)
			bake.imp.erase("color")
			bake.imp.erase("normal")
		worker_usec += bake.usec
		_baking.remove_at(i)
		_progress += 1
	while _baking.size() < BAKE_JOBS and not _bake_queue.is_empty():
		var bake: Bake = _bake_queue.pop_front()
		_baking.append([_task(bake.run, "far bake", bake), bake])


## Merges gathered chunks whose models are all baked, in the order gathered (nearest first). Looked
## at again only when a bake finished or a chunk was gathered since last time.
func _start_merges() -> void:
	if _waiting.is_empty() or _merging.size() >= MERGE_JOBS:
		return
	var stamp := _progress
	var changed := stamp != _stamp
	var list_dirty := _waiting_dirty or _waiting.size() != _waiting_last_len
	if not changed and not list_dirty and not _waiting_more:
		return
	_stamp = stamp
	var focus: Vector2 = world.focus()
	if changed or list_dirty:
		var live: Array = []
		for e: Array in _waiting:
			if _current(e, WAITING):
				live.append(e)
		_waiting = live
	if _waiting.size() > 1 and (changed or list_dirty or _waiting_sort_focus.distance_squared_to(focus) >= 256.0):
		var nat: Object = _ensure_bake_native()
		if nat != null:
			_waiting = nat.call("sort_far_priority", _waiting, focus)
		_waiting_sort_focus = focus
	_waiting_dirty = false
	var i := 0
	while i < _waiting.size() and _merging.size() < MERGE_JOBS:
		var entry: Array = _waiting[i]
		if not _current(entry, WAITING):
			_waiting.remove_at(i)
			continue
		var s: State = entry[0].far
		if not changed and s.checked:
			i += 1
			continue
		var ready := true
		var groups: Array = []
		for mesh: Mesh in s.groups:
			var bake := _bake_for(mesh)
			if bake == null:
				ready = false
			elif ready:
				groups.append([bake, s.groups[mesh], mesh, s.nature.has(mesh), sits_low(mesh)])
		for mesh: Mesh in s.frosted:
			var bake := _bake_for(mesh)
			if bake == null:
				ready = false
			elif ready:
				groups.append([bake.with_frost(), s.frosted[mesh], mesh, false, sits_low(mesh)])
		var tinted: Array = []
		for t: Array in s.tinted:
			var bake := _bake_for(t[0])
			if bake == null:
				ready = false
			elif ready:
				tinted.append([bake, t[1], t[2]])
		if not ready:
			s.checked = true
			i += 1
			continue
		_waiting.remove_at(i)
		s.phase = MERGING
		var counts := {}
		for g: Array in groups:
			counts[g[2]] = int(counts.get(g[2], 0)) + (g[1] as Array).size()
		var key := _content_key(groups, tinted, s.coarse) if FarMergeCache.on() and not s.incomplete else ""
		var kept := cache.take(key)
		if kept != null:
			# The same merge (the same baked models at the same places) kept in memory: put in as it is.
			s.groups = {}
			s.frosted = {}
			s.tinted = []
			mem_hits += 1
			_ready_from(entry[0], s, kept, counts, not tinted.is_empty())
			continue
		var merge := Merge.new()
		merge.serial = s.serial
		merge.coarse = s.coarse
		merge.cache_key = key
		merge.material = material()
		merge.nature_material = nature_material()
		merge.low_material = low_material()
		merge.crown_material = crown_material()
		if TreeImpostor.enabled():
			merge.impostor_material = impostor_material()
		s.counts = counts
		s.placeholders = not tinted.is_empty()
		s.groups = {}
		s.frosted = {}
		s.tinted = []
		if key != "" and _disk_merges() and cache.disk_has(entry[0].coord, key):
			# On disk from an earlier merge: its arrays read (and the mesh made) on the job pool.
			merge.disk_path = cache.path_for(entry[0].coord, key)
			_merging.append([_task(merge.run_disk, "far merge read", merge), merge, entry[0]])
			continue
		merge.groups = groups
		merge.tinted = tinted
		merge.keep_arrays = key != "" and _disk_merges() and cache.disk_ready()
		merge.keep_refs = _pool_jobs()
		_merging.append([_task(merge.run, "far merge", merge), merge, entry[0]])
	_waiting_more = i < _waiting.size()
	_waiting_last_len = _waiting.size()


## The merge cache's disk files hold no impostor quads, so they aren't used with them.
static func _disk_merges() -> bool:
	return FarMergeCache.disk_on() and not TreeImpostor.enabled()


## Puts finished merges in, within its slice (at least one); kept meshes (no job) first.
func _install() -> void:
	FrameBudget.far_urgent = _has_uncovered_work()
	if FarMergeCache.disk_on():
		cache.poll()
	if _merging.is_empty() and _kept_ready.is_empty():
		FrameBudget.waiting(&"far_install", 0)
		return
	var started := Time.get_ticks_usec()
	if Probing.on:
		_probe_made()
	var allow := FrameBudget.grant(&"far_install")
	var installed := 0
	while not _kept_ready.is_empty():
		# (A kept mesh is drawn already, or was: no first upload, so not under --far-installs' cap.)
		if allow <= 0 or (installed > 0 and Time.get_ticks_usec() - started > allow):
			FrameBudget.spent(&"far_install", Time.get_ticks_usec() - started, _merging.size() + _kept_ready.size())
			return
		var r: Array = _kept_ready.pop_front()
		var kmerge: Merge = r[0]
		if not _current([r[1], kmerge.serial], MERGING):
			continue
		if RtMarks.on:
			RtMarks.mark(&"fi_pre")
		_put_in(r[1], kmerge)
		installed += 1
	installed = 0
	var i := 0
	while i < _merging.size():
		var entry: Array = _merging[i]
		if not _task_done(entry[0]):
			i += 1
			continue
		if allow <= 0 or Time.get_ticks_usec() - started > allow or (installs_per_frame > 0 and installed >= installs_per_frame):
			FrameBudget.spent(&"far_install", Time.get_ticks_usec() - started, _merging.size())
			return
		_task_finish(entry[0])
		_merging.remove_at(i)
		_progress += 1  # a merge slot came free: chunks passed over for want of one are looked at again
		var merge: Merge = entry[1]
		worker_usec += merge.usec
		if merge.keep_refs:
			merge.groups = []  # (its models let go here, not on the job thread)
			merge.tinted = []
		if not _current([entry[2], merge.serial], MERGING):
			continue  # gathered again since, near again, or gone
		var cv = entry[2]
		if merge.disk_path != "" and not merge.disk_ok:
			# Its file failed its checks: removed, and the chunk gathered and merged afresh.
			cache.drop_file(cv.coord, merge.cache_key)
			cache.disk_bad += 1
			ask(cv)
			continue
		if RtMarks.on:
			RtMarks.mark(&"fi_pre")
		_put_in(cv, merge)
		installed += 1
	FrameBudget.spent(&"far_install", Time.get_ticks_usec() - started, _merging.size())


## Probe only: merges whose job finished since the last look (each made its mesh on the job thread, so its
## buffers reach the render thread's queue then, before any install): `c_far_made` meshes and `c_far_made_kb`
## (FarMergeCache.mesh_bytes) a frame, to tell the render thread's upload bursts.
func _probe_made() -> void:
	for entry: Array in _merging:
		var m: Merge = entry[1]
		if m.probe_seen or not _task_done(entry[0]) or not is_instance_valid(entry[2]):
			continue
		m.probe_seen = true
		if m.mesh != null:
			entry[2].count("far_made")
			entry[2].count("far_made_kb", int(FarMergeCache.mesh_bytes(m.vertices, m.triangles) / 1024))


func _refresh_far_shadow_cull() -> void:
	if not far_shadow_cull or _covered.is_empty():
		return
	var cam := get_viewport().get_camera_3d() if is_inside_tree() and get_viewport() != null else null
	var sun_v: Variant = world.get("sun") if world != null else null
	var max_d := (sun_v as DirectionalLight3D).directional_shadow_max_distance if sun_v is DirectionalLight3D else -1.0
	var cam_pos := cam.global_position if cam != null else Vector3.ZERO
	if is_equal_approx(max_d, _shadow_cull_dist) and cam_pos.distance_squared_to(_shadow_cull_cam) < 16.0:
		return
	_shadow_cull_dist = max_d
	_shadow_cull_cam = cam_pos
	for coord in _covered.keys():
		var cv = _covered[coord]
		if not is_instance_valid(cv) or cv.far.node == null:
			_covered.erase(coord)
			continue
		var eff := effective_cast(cv, cv.far.cast)
		if cv.far.node.cast_shadow != eff:
			cv.far.node.cast_shadow = eff


## A merge (made, read from disk or kept) as the chunk's merged mesh; a made or read one kept (FarMergeCache).
func _put_in(cv, merge: Merge) -> void:
	var s: State = cv.far
	s.phase = IDLE
	var t := Time.get_ticks_usec()
	if s.node == null:
		s.node = MeshInstance3D.new()
		s.node.name = "Merged"
		s.node.cast_shadow = effective_cast(cv, s.cast)
		cv.add_child(s.node)
		t = _fi(&"fi_node", t)
	else:
		var eff_c := effective_cast(cv, s.cast)
		if s.node.cast_shadow != eff_c:
			s.node.cast_shadow = eff_c
	_covered[cv.coord] = cv
	var node_fresh := not (s.node.visible and s.node.mesh != null)
	if s.node.mesh != null and s.node.mesh != merge.mesh:
		FreeLater.resource(s.node.mesh)  # the old merged mesh's buffers go in a later frame's slice (a kept one stays)
	s.node.mesh = merge.mesh
	t = _fi(&"fi_mesh", t)
	GroundHeight.hold_mesh(s.node, merge.aabb if Merge.aabb_on else AABB())  # on hills, room for their lift
	t = _fi(&"fi_hold", t)
	s.triangles = merge.triangles
	s.covers = true
	if merge.from_cache:
		cv.count("far_kept")
	elif merge.disk_path != "":
		disk_hits += 1
		cv.count("far_disk")
	else:
		merges_done += 1
		cv.count("far_merges")
	s.node.visible = true
	t = _fi(&"fi_show", t)
	if world != null and world.has_method("on_far_covered"):
		world.on_far_covered(cv.coord)
	t = _fi(&"fi_covered", t)
	if s.full:
		if not (_fade_ok(cv) and _fade_to_merged(cv, node_fresh)):
			_zfade_end(cv)
			_hide_full(cv)  # kept hidden: coming near again before anything changes shows them
			t = _fi(&"fi_hide", t)
		else:
			t = _fi(&"fi_fade", t)
	if merge.cache_key == "" or not FarMergeCache.on():
		s.kept_key = ""
		merge.arrays = []
		return
	if not merge.from_cache:
		var e := FarMergeCache.Entry.new()
		e.key = merge.cache_key
		e.mesh = merge.mesh
		e.aabb = merge.aabb
		e.triangles = merge.triangles
		e.counts = s.counts
		e.placeholders = s.placeholders
		e.bytes = FarMergeCache.mesh_bytes(merge.vertices, merge.triangles)
		cache.put(e)
		if merge.disk_path == "" and merge.arrays.size() == FarMergeCache.TYPES.size():
			cache.write(cv.coord, merge.cache_key, merge.arrays)
	merge.arrays = []
	s.kept_key = merge.cache_key
	s.kept_fast = s.gather_fast
	_fi(&"fi_cache", t)


## Probe only (--stutter-probe, render thread on its own): an install step's main-thread time (`w_fi_*`) and a
## render-thread mark after it (rt_marks.gd: that thread's work on the step's commands). Returns now.
static func _fi(step: StringName, t0: int) -> int:
	if not RtMarks.on:
		return t0
	var now := Time.get_ticks_usec()
	Probing.add(String(step), t0)
	RtMarks.mark(step, now - t0)
	return now


# --- Kept merges (--far-merge-cache) -----------------------------------------------------------

## What the chunk is now, for its kept merge: the same ChunkView, nothing in it changed (content_rev: records
## and tiles; draw_rev: builds for a change, models it waited for), the same tier.
static func _fast_key(cv) -> Array:
	return [cv.get_instance_id(), cv.content_rev, cv.draw_rev, cv.looks_rev, (cv.far as State).coarse]


## What every merge's look depends on: model pack choices and layout, quality (bakes' simplification), packs'
## shading, which types merge, the prototypes, the far settings. A change lets every kept mesh go.
func _cache_global() -> Array:
	var protos = world.protos if world != null else null
	return [ModelLibrary.layout_generation, ModelPacks.version, ModelLods.quality_name, ModelLods.lod_threshold,
		Looks.packs_shade, far_trees, keep_inserters, far_coarse, SpriteStandins.in_use(),
		protos.get_instance_id() if protos != null else 0, merge_from, merge_cap, merge_sooner, turret_color]


## The chunk unchanged since its last merge, that merge still kept: put in again with no gather, bake or merge.
func _from_kept(cv, s: State) -> bool:
	if s.kept_key == "" or not cache.has(s.kept_key) or s.kept_fast != _fast_key(cv):
		return false
	var e := cache.take(s.kept_key)
	s.gather_fast = s.kept_fast
	s.groups = {}
	s.frosted = {}
	s.tinted = []
	fast_hits += 1
	_ready_from(cv, s, e, e.counts, e.placeholders)
	return true


func _ready_from(cv, s: State, e: FarMergeCache.Entry, counts: Dictionary, placeholders: bool) -> void:
	s.phase = MERGING
	s.counts = counts
	s.placeholders = placeholders
	var merge := Merge.new()
	merge.serial = s.serial
	merge.mesh = e.mesh
	merge.aabb = e.aabb
	merge.triangles = e.triangles
	merge.cache_key = e.key
	merge.from_cache = true
	_kept_ready.append([merge, cv])


## A bake's result as a key (MD5 of its arrays), made once.
static func _bake_key(bake: Bake) -> String:
	if bake.key == "":
		var ctx := HashingContext.new()
		ctx.start(HashingContext.HASH_MD5)
		ctx.update(var_to_bytes([bake.verts, bake.colors, bake.indices, bake.coarse_verts, bake.coarse_colors,
			bake.coarse_indices, bake.crown_verts, bake.crown_colors, bake.crown_indices, bake.leaf_tints]))
		bake.key = ctx.finish().hex_encode()
	return bake.key


## A merge's key: everything Merge.run reads (its baked models in order, their places, kinds, the tier).
static func _content_key(groups: Array, tinted: Array, coarse: bool) -> String:
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_MD5)
	ctx.update(var_to_bytes([FarMergeCache.VERSION, coarse, groups.size(), tinted.size()]))
	for g: Array in groups:
		ctx.update(_bake_key(g[0]).to_ascii_buffer())
		ctx.update(var_to_bytes([g[1], g[3], g[4]]))
	for tt: Array in tinted:
		ctx.update(_bake_key(tt[0]).to_ascii_buffer())
		ctx.update(var_to_bytes([tt[1], tt[2]]))
	return ctx.finish().hex_encode()


## The disk cache's folder follows the save, the surface and the prototypes.
func _ensure_disk() -> void:
	if world == null or world.protos == null:
		return
	var bridge := get_node_or_null("/root/Bridge")  # (the autoload; none in scripts run with -s)
	var sid: String = str(bridge.get("cache_id")) if bridge != null else ""
	var si: int = int(world.surface_index)
	var protos = world.protos
	var conf := [sid, si, protos.get_instance_id(), protos.version]
	if conf == _disk_conf:
		return
	_disk_conf = conf
	cache.configure(sid, si, ChunkDiskCache.compute_proto_hash(protos) if sid != "" and si >= 0 else 0)


## For the probe and the bench: merges made and kept ones put in instead.
func cache_status() -> Dictionary:
	return {"merges": merges_done, "fast": fast_hits, "mem": mem_hits, "disk": disk_hits, "kept": cache.size(),
		"kept_mb": cache.bytes / 1048576.0, "evicted": cache.evicted, "disk_bad": cache.disk_bad, "writes": cache.disk_writes}


## [merged chunks drawn, their triangles, chunks far] now (for the probe and tests).
func census() -> Array:
	var n := 0
	var tris := 0
	var far := 0
	for cv in world.chunks.values():
		var s: State = cv.far
		if s.far:
			far += 1
		if s.node != null and s.node.visible:
			n += 1
			tris += s.triangles
	return [n, tris, far]


## The models in merged chunks drawn now by triangles: [[name, instances, triangles each], ...],
## most first (for the probe).
func models() -> Array:
	var names := {}
	for name in ModelLibrary._cache:
		if ModelLibrary._cache[name] != null:
			names[ModelLibrary._cache[name]] = name
	var by := {}
	for cv in world.chunks.values():
		var s: State = cv.far
		if s.node == null or not s.node.visible:
			continue
		for mesh in s.counts:
			by[mesh] = int(by.get(mesh, 0)) + int(s.counts[mesh])
	var rows: Array = []
	for mesh in by:
		var bake: Bake = _bakes.get(mesh)
		rows.append([str(names.get(mesh, mesh.resource_name)), by[mesh],
			(bake.indices.size() + bake.crown_indices.size()) / 3 if bake != null else 0])
	rows.sort_custom(func(a: Array, b: Array) -> bool: return int(a[1]) * int(a[2]) > int(b[1]) * int(b[2]))
	return rows


## What the camera's view holds by kind, in draws before shadows (for the probe): [merged meshes,
## far chunks' own MultiMesh surfaces (trees, ore...), near chunks' MultiMesh surfaces].
func view_census() -> Array:
	var cam := get_viewport().get_camera_3d() if is_inside_tree() else null
	var planes: Array[Plane] = []
	if cam != null:
		planes = cam.get_frustum()
	var out := [0, 0, 0]
	for cv in world.chunks.values():
		var box := AABB(Vector3(cv.coord.x * CHUNK, 0.0, cv.coord.y * CHUNK), Vector3(CHUNK, 16.0, CHUNK))
		var seen := true
		for p: Plane in planes:
			var inner := Vector3(box.position.x if p.normal.x > 0.0 else box.end.x, box.position.y if p.normal.y > 0.0 else box.end.y,
				box.position.z if p.normal.z > 0.0 else box.end.z)
			seen = seen and not p.is_point_over(inner)
		if not seen or not cv.visible:
			continue
		var s: State = cv.far
		if s.node != null and s.node.visible:
			out[0] += 1
		for mmi: MultiMeshInstance3D in cv._instances:
			if mmi.visible and mmi.multimesh.mesh != null and mmi.multimesh.instance_count > 0:
				out[1 if s.far else 2] += mmi.multimesh.mesh.get_surface_count()
	return out


## For the F4 line: "" when no chunk is merged.
func status() -> String:
	var c := census()
	if int(c[0]) == 0:
		return ""
	return "%d far chunks merged (%dk triangles), %d far" % [c[0], int(c[1]) / 1000, c[2]]
