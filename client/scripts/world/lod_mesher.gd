extends RefCounted
## Builds one Distant Horizon quadtree section's solid + water ArrayMesh off the main thread
## via LodMesherNative (client/native/belt_sim).
##
## Terrain uses greedy 2D rectangular merging (capped by `max_quad_tiles` when hills are active)
## with merged shoreline banks so grazing angles never expose gaps. Buildings, cliffs, low
## structures, and ore patches use density-scaled quantized heights, greedy 2D top faces, and
## greedy 1D exposed-wall runs (culling all interior walls). Trees emit organic rotated 4-sided
## pitched crowns with deterministic world-hash jitter.

const NativeLibrary := preload("res://scripts/native_library.gd")

const CAT_NONE := 0
const CAT_BUILDING := 1
const CAT_TREE := 2
const CAT_CLIFF := 3
const CAT_LOW := 4
const CAT_ORE := 5
const CAT_POLE := 6

const TILE_LAND := 0
const TILE_WATER := 1
const TILE_VOID := 2
const TILE_LAVA := 3

const WATER_Y := -0.2
const BANK_BOTTOM := -0.25
const DECK_BOTTOM := -0.55
const HEIGHT_STEP := 0.25
const DETAIL_FULL := 0
const DETAIL_MID := 1
const DETAIL_FAR := 2
const DETAIL_HORIZON := 3
const HEIGHT_STEPS := [0.25, 0.50, 1.00, 1.50]

const KIND_NORMAL := 0.0
const KIND_LAVA := 0.25
const KIND_TREE := 0.50
const KIND_GROUND := 0.75
## A cliff's block: shaded as KIND_NORMAL, seated in its terrace as the near cliffs are (lod_common.gdshaderinc).
const KIND_CLIFF := 1.0

# --- inputs -----------------------------------------------------------------------------------
var key := Vector3i.ZERO
var serial := 0
var section_origin := Vector2.ZERO
var grid_n := 0
var cell_tiles := 4.0
var tiles := PackedInt32Array()
var protos := PackedInt32Array()
var flags := PackedByteArray()
var palette: Object = null
var max_quad_tiles := INF
var detail_tier := DETAIL_FULL
var chunk_mask := 0
## (--dh-buildings) Buildings drawn one by one and lines of belts, pipes, rails and walls as narrow as they
## are, instead of the slabs their cells merge into. Only at DETAIL_FULL.
var apart := false
var solid_material: Material = null
var water_material: Material = null
var keep_arrays := false

# --- outputs ----------------------------------------------------------------------------------
var mesh: ArrayMesh = null
## 1 when the last run() built its arrays in C++ (LodMesherNative), else 0.
var used_native := 0
var solid_arrays: Array = []
var water_arrays: Array = []
var solid_surface := -1
var water_surface := -1
var solid_tris := 0
var water_tris := 0
var tri_count := 0
var aabb := AABB()
var usec := 0


const NATIVE := "LodMesherNative"


static func _native() -> Object:
	NativeLibrary.ensure()
	return ClassDB.instantiate(NATIVE) if ClassDB.class_exists(NATIVE) else null


## Builds the section mesh (safe to execute on WorkerThreadPool).
## (--dh-sample-worker, on by default) The section's chunks as distant_horizon.gd gathered them on the
## main thread: `sample_side` x `sample_side` slots (row-major by chunk offset in the section), each null
## or [tiles, protos, flags]. When set, run() samples the grid from them first (sample_grid), on the worker.
var sample_src: Array = []
var sample_side := 0
var sample_sec_chunks := 0
var sample_level := 0
## The rows start that many chunks before the section (and end as many after it), and whether cells keep narrow land
## and rivers (far_shore.h, by the palette's kinds; off with --shore-line=old).
var sample_margin := 0
var sample_shores := false
## The worker's time sampling the grid (µs), 0 when the main thread sampled it.
var sample_usec := 0


func run() -> void:
	var nat := _native()
	if not sample_src.is_empty():
		var ts := Time.get_ticks_usec()
		var ec: PackedByteArray = palette.ent_cat if palette != null else PackedByteArray()
		var kinds: PackedByteArray = palette.tile_kind if sample_shores and palette != null else PackedByteArray()
		var grid := _grid(nat, grid_n, sample_sec_chunks, cell_tiles, sample_level, ec, sample_src, sample_side, kinds, sample_margin)
		tiles = grid[0]
		protos = grid[1]
		flags = grid[2]
		chunk_mask = int(grid[3])
		sample_src = []
		sample_usec = Time.get_ticks_usec() - ts
	var t0 := Time.get_ticks_usec()
	mesh = null
	solid_arrays = []
	water_arrays = []
	solid_surface = -1
	water_surface = -1
	solid_tris = 0
	water_tris = 0
	tri_count = 0
	aabb = AABB()

	var n := grid_n
	if palette == null or n <= 0 or tiles.size() != n * n:
		usec = Time.get_ticks_usec() - t0
		return

	var tile_colors: PackedColorArray = palette.tile_colors
	var tile_kind: PackedByteArray = palette.tile_kind
	var tile_rough: PackedFloat32Array = palette.tile_rough
	var ent_top: PackedColorArray = palette.ent_top_colors
	var ent_side: PackedColorArray = palette.ent_side_colors
	var ent_heights: PackedFloat32Array = palette.ent_heights
	var ent_metal: PackedFloat32Array = palette.ent_metal
	var ent_rough: PackedFloat32Array = palette.ent_rough
	var ent_cat: PackedByteArray = palette.ent_cat
	var ent_glow: PackedByteArray = palette.ent_glow
	var seat_v: Variant = palette.get("ent_seat")
	var seat: PackedByteArray = seat_v if seat_v is PackedByteArray else PackedByteArray()
	var foot_v: Variant = palette.get("ent_foot")
	var foot: PackedFloat32Array = foot_v if foot_v is PackedFloat32Array else PackedFloat32Array()

	var sv := PackedVector3Array()
	var sc := PackedColorArray()
	var su := PackedVector2Array()
	var si := PackedInt32Array()

	var wv := PackedVector3Array()
	var wc := PackedColorArray()
	var wi := PackedInt32Array()

	used_native = 0
	if nat != null:
		var res: Dictionary = nat.call("build", {
			"n": n, "cell_tiles": cell_tiles, "section_origin": section_origin,
			"max_quad_tiles": max_quad_tiles, "detail_tier": detail_tier,
			"tiles": tiles, "protos": protos, "flags": flags,
			"tile_colors": tile_colors, "tile_kind": tile_kind, "tile_rough": tile_rough,
			"ent_top": ent_top, "ent_side": ent_side, "ent_heights": ent_heights,
			"ent_metal": ent_metal, "ent_rough": ent_rough, "ent_cat": ent_cat,
			"ent_glow": ent_glow, "seat": seat, "ent_foot": foot, "apart": apart})
		if res.has("si"):
			sv = res["sv"]
			sc = res["sc"]
			su = res["su"]
			si = res["si"]
			wv = res["wv"]
			wc = res["wc"]
			wi = res["wi"]
			var aabb_v: Variant = res.get("aabb")
			if aabb_v is AABB:
				aabb = aabb_v
			used_native = 1

	solid_tris = si.size() / 3
	water_tris = wi.size() / 3
	tri_count = solid_tris + water_tris

	var build_now := OS.get_thread_caller_id() == OS.get_main_thread_id() or RenderingServer.get_rendering_device() != null
	if solid_tris > 0:
		var sa := []
		sa.resize(Mesh.ARRAY_MAX)
		sa[Mesh.ARRAY_VERTEX] = sv
		sa[Mesh.ARRAY_COLOR] = sc
		sa[Mesh.ARRAY_TEX_UV] = su
		sa[Mesh.ARRAY_INDEX] = si
		solid_arrays = sa

	if water_tris > 0:
		var wa := []
		wa.resize(Mesh.ARRAY_MAX)
		wa[Mesh.ARRAY_VERTEX] = wv
		wa[Mesh.ARRAY_COLOR] = wc
		wa[Mesh.ARRAY_INDEX] = wi
		water_arrays = wa

	if build_now:
		finish_mesh()

	usec = Time.get_ticks_usec() - t0


## Builds the ArrayMesh from the generated surface arrays.
## Deferred to the main thread under the Dummy renderer (whose RID_Owner is not thread-safe).
func finish_mesh() -> void:
	if mesh != null or tri_count <= 0:
		return
	if solid_tris > 0 and not solid_arrays.is_empty():
		mesh = ArrayMesh.new()
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, solid_arrays, [], {}, Mesh.ARRAY_FLAG_COMPRESS_ATTRIBUTES)
		solid_surface = mesh.get_surface_count() - 1
		if solid_material != null:
			mesh.surface_set_material(solid_surface, solid_material)
	if water_tris > 0 and not water_arrays.is_empty():
		if mesh == null:
			mesh = ArrayMesh.new()
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, water_arrays, [], {}, Mesh.ARRAY_FLAG_COMPRESS_ATTRIBUTES)
		water_surface = mesh.get_surface_count() - 1
		if water_material != null:
			mesh.surface_set_material(water_surface, water_material)
	if not keep_arrays:
		solid_arrays = []
		water_arrays = []


static func _empty_grid(n: int) -> Array:
	var total := maxi(0, n) * maxi(0, n)
	var out_tiles := PackedInt32Array()
	out_tiles.resize(total)
	out_tiles.fill(-1)
	var out_protos := PackedInt32Array()
	out_protos.resize(total)
	var out_flags := PackedByteArray()
	out_flags.resize(total)
	return [out_tiles, out_protos, out_flags, 0]


## The section grid (n x n cells) from its chunks' tile, entity and flag rows: [tiles, protos, flags,
## chunk_mask] via LodMesherNative.sample_grid. Pure: reads only its arguments, so it runs on a worker.
## `tile_kind` (the palette's): narrow land and rivers stay; empty: each cell its commonest tile. `margin`: the chunks
## `src` has round the section.
static func sample_grid(n: int, sec_chunks: int, cell_tiles: float, level: int, ent_cat: PackedByteArray,
		src: Array, side: int, tile_kind := PackedByteArray(), margin := 0) -> Array:
	return _grid(_native(), n, sec_chunks, cell_tiles, level, ent_cat, src, side, tile_kind, margin)


## Without kinds and margin the call is the one an older library knows too (distant_horizon.gd _keeps_shores).
static func _grid(nat: Object, n: int, sec_chunks: int, cell_tiles: float, level: int, ent_cat: PackedByteArray,
		src: Array, side: int, tile_kind: PackedByteArray, margin: int) -> Array:
	if nat == null:
		return _empty_grid(n)
	if tile_kind.is_empty() and margin == 0:
		return nat.call("sample_grid", n, sec_chunks, cell_tiles, level, ent_cat, src, side)
	return nat.call("sample_grid", n, sec_chunks, cell_tiles, level, ent_cat, src, side, tile_kind, margin)
