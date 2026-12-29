extends Node3D
## Distant Horizon controller: manages LOD 0..4 quadtree sections around the camera,
## background chunk baking & section greedy-meshing on WorkerThreadPool, loaded-chunk
## mask discarding for LOD 0 (keeping Early-Z on LOD 1..4), radial horizon mist fade,
## and FrameBudget-sliced mesh installation.

const RtMarks := preload("res://scripts/debug/rt_marks.gd")
const JobPool := preload("res://scripts/world/job_pool.gd")
const ViewAhead := preload("res://scripts/world/view_ahead.gd")
var _cut_seen := -10
const FreeLater := preload("res://scripts/world/free_later.gd")
const LodData := preload("res://scripts/world/lod_data.gd")
const LodCache := preload("res://scripts/world/lod_cache.gd")
const LodMesher := preload("res://scripts/world/lod_mesher.gd")
const TerrainTextures := preload("res://scripts/world/terrain_textures.gd")
const TerrainMesher := preload("res://scripts/world/terrain_mesher.gd")
const FrameBudget := preload("res://scripts/world/frame_budget.gd")
const GroundHeight := preload("res://scripts/world/ground_height.gd")
const Visuals := preload("res://scripts/world/visuals.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const ViewPriority := preload("res://scripts/world/view_priority.gd")
const Probing := preload("res://scripts/debug/probing.gd")

const SolidShader := preload("res://shaders/lod_solid.gdshader")
const SolidMaskedShader := preload("res://shaders/lod_solid_masked.gdshader")
const WaterShader := preload("res://shaders/lod_water.gdshader")
const WaterMaskedShader := preload("res://shaders/lod_water_masked.gdshader")
const Switches := preload("res://scripts/switches.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

static var _dh_nat: Object = null


static func _nat() -> Object:
	NativeLibrary.ensure()
	if _dh_nat == null and ClassDB.class_exists(&"DistantHorizonNative"):
		_use_native(ClassDB.instantiate(&"DistantHorizonNative"))
	return _dh_nat


## The library's object, asked once whether its coarser rings know of the chunks round a section (far_shore.h).
static func _use_native(nat: Object) -> void:
	_dh_nat = nat
	_old_library = NativeLibrary.is_old(nat, &"gather_section_src", "far land and water are drawn as with --shore-line=old", 6)


static var _old_library := false


## Whether the coarser rings keep narrow land and rivers.
static func _keeps_shores() -> bool:
	if _dh_nat == null:
		_nat()
	return TerrainMesher.shore_fill and not _old_library

const CHUNK := 32
const MASK_SIZE := 128
const MASK_RECENTER := 16
const SECTION_CHUNKS := [4, 8, 16, 32, 64]
const RING_REACH := [24, 56, 120, 248, 512]
const RING_REACH_PRESETS := {
	"near": [16, 40, 88, 192, 512],
	"balanced": [24, 56, 120, 248, 512],
	"far": [36, 84, 168, 320, 512],
}
const QUALITY_CELL_TILES := {
	"minimal": [8.0, 16.0, 32.0, 64.0, 64.0],
	"low": [4.0, 16.0, 32.0, 64.0, 64.0],
	"medium": [4.0, 8.0, 16.0, 32.0, 64.0],
	"high": [2.0, 4.0, 8.0, 16.0, 32.0],
	"ultra": [2.0, 2.0, 4.0, 8.0, 16.0],
}
const QUALITY_DETAIL_TIERS := {
	"minimal": [1, 2, 3, 3, 3],
	"low": [0, 1, 2, 3, 3],
	"medium": [0, 1, 2, 2, 3],
	"high": [0, 0, 1, 2, 3],
	"ultra": [0, 0, 0, 1, 2],
}
const MAX_BUILD_JOBS := 6
const MAX_DISPATCH_PER_FRAME := 4
const MAX_BAKE_JOBS := 4
const BAKE_QUEUE_BUDGET_USEC := 1200
const FALLBACK_INSTALL_USEC := 1500
const LOD_SUB_INTERVAL := 0.12
const LOD_SUB_BATCH := 64
const LOD_SUB_BATCH_COARSE := 256
const LAYOUT_HYSTERESIS := 8
const CACHE_FLUSH_INTERVAL := 10.0
const CACHE_FLUSH_RETRY_INTERVAL := 0.35
const MASK_UPDATE_INTERVAL := 0.08
const MASK_FADE_SECONDS := 0.30
static var seam_fade := Switches.on("--dh-seam-fade")
static var handoff_guard := Switches.on("--dh-handoff")
static var settle := Switches.on("--dh-settle")
## --dh-cache-slice=off: old single-frame flush_dirty_async and lodr invalidation.
static var cache_slice := Switches.on("--dh-cache-slice")
## --dh-spike-slice=off: legacy DH palette prints, mesh.get_aabb fallback, unsliced sync/map-runs/installs.
var spike_slice := Switches.on("--dh-spike-slice")
## --dh-buildings=off: the nearest ring's buildings merged into slabs a field wide and lines of belts,
## pipes, rails and walls a whole cell wide, as before (lod_mesher.gd apart).
var buildings_apart := Switches.on("--dh-buildings")
const SYNC_SLICE_USEC := 1200
const MAP_FLAG_SLICE_USEC := 800
const MASK_GRACE_FRAMES := 2
const HANDOFF_URGENT_TTL_MSEC := 5000
const TAKEOVER_READY_KEEP_FRAMES := 120
const PALETTE_POLL_INTERVAL := 3.0
const FIRST_CHART_RETRY_MSEC := 2500
const MAP_REFRESH_INTERVAL := 15.0
const MAP_IDLE_REFRESH_INTERVAL := 60.0
const MAP_IDLE_REFRESH_NARROW_INTERVAL := 180.0
const REVS_REFRESH_INTERVAL := 20.0
const REVS_ASK_MAX := 512  # regions named in one question
const OFF_CHART_ASK_MAX := 256  # chunks asked for by name from one question to the next (_off_chart), the rest later
const IN_FLIGHT_RX_MSEC := 2000
const IN_FLIGHT_RX_NARROW_MSEC := 5000
## While chunks that have a picture are being made finer, whether others have none yet is looked at this often (msec).
const MISSING_FIRST_MSEC := 500
const SCHEDULE_BUDGET_USEC := 1500
## The palette refresh (not --dh-palette=old): main-thread time a frame for checking sections against
## the colours that changed, and how long the sorted list of sections to build is reused before the
## next scan and sort (sooner when it runs out or chunks wait to be handed over).
const PALETTE_RECHECK_USEC := 1000
const SCHED_RESORT_MSEC := 250
## How long a section with a picture waits for the rest of the finer chunks asked for with the first that came (--dh-settle).
const SETTLE_MSEC := 400
const SUB_SCAN_BUDGET_USEC := 4000
## (--dh-sub-scan) The want scan's budget, checked every block row (the old one between sections only).
const SUB_SCAN_ROW_BUDGET_USEC := 1500
const SCAN_UNSATISFIED := 1
const SCAN_MISSING_NULL := 2
const SCAN_PENDING_CACHE := 4
const SCAN_BATCH_CAP := 8

# --- settings & CLI switches ------------------------------------------------------------------
var enabled := false
var radius_chunks := 0
var inner_chunks := 0
var quality := "medium"
var dropoff := "balanced"
var detail_lod_enabled := true
var glow_enabled := true

# --- runtime state ----------------------------------------------------------------------------
var _save_id := ""
var _surface_index := 0
var _protos_db: Object = null
var _palette: Object = null
var _cache: Object = null
var _cache_configured := false
var _pal_tex_gen := -1
var _pal_bakes_n := -1
var _pal_timer := 0.0
## --dh-palette=old: the colour table rebuilt on the main thread and every section drawn again, the
## sections to build scanned and sorted every frame (as before the run-spikes work).
var palette_old := false
## --dh-sample-worker (on by default): a section's grid is sampled from its chunks inside its mesh job on a
## worker (LodMesher.sample_grid), the main thread only gathering the chunks' rows; =off samples it on the
## main thread before the job starts (_sample_section_grid), as before. Same grid either way.
var sample_worker := true
var _pal_task := -1
var _pal_job: PaletteJob = null
var _pal_recheck: Array = []  # section keys still to check against the changed ids
var _pal_changed_tiles := PackedInt32Array()
var _pal_changed_ents := PackedInt32Array()
## Palette refreshes so far: [rebuilt, sections dirtied, sections kept] (tests, the spike log).
var palette_stats := [0, 0, 0]
var _sched_list: Array = []  # SectionState, best first, reused for SCHED_RESORT_MSEC
var _sched_msec := 0
var _sched_urgent_n := 0

var _mem_chunks := {}  # Vector2i -> LodChunk (or duck-typed chunk)
var _populated_sections := {}  # Vector3i(level, sx, sy) -> true
var _baked_sig := {}  # Vector2i -> Vector3i(rev, ent_count, tile_hash)
var _baked_shores := {}  # Vector2i -> its own tiles' hash, for those with a shore baked with all their neighbours there
var bakes_asked := 0  # bakes whose tiles, neighbours or entities were new (for tests and probes)

var _sections := {}  # Vector3i -> SectionState
var _retiring := []  # Array of {node: MeshInstance3D, rect: Rect2i, level, chunk_mask, key: Vector3i, blk?: Vector3i}
## --dh-retire-index (on; =off: every retiring node scans all sections every frame, as before): a
## retiring node looks up only the sections over its rect, the one that blocked it last first, and only
## when something could have freed it (_gc_pending); has_mesh_for_chunk finds retiring nodes by key.
var retire_index := Switches.on("--dh-retire-index")
var _retire_by_key := {}  # Vector3i section key -> Array of _retiring entries
var _gc_pending := true
var _layout_center := Vector2i(0x7fffffff, 0)
var _layout_radius := -1
var _layout_inner := -1
var _layout_quality := ""
var _layout_dropoff := ""
var _layout_detail_lod := true
var _next_serial := 1
var _sync_pending_upd: Array = []
var _sync_pending_add: Array = []
var _sync_pending_rem: Array = []
var _sync_upd_at := 0
var _sync_add_at := 0
var _sync_rem_at := 0
var _map_flag_queue: Array = []
var _map_flag_at := 0

var _mesh_jobs := []  # Array of [task_id, LodMesher]
var _ready_meshes := []  # Array of LodMesher deferred by FrameBudget
var _bake_jobs := []  # Array of [task_id, BakeJob]
var _bake_queue: Array[Vector2i] = []
var _bake_queued := {}  # Vector2i -> Array [cx, cy, rev, tile_ids, ent_values, protos, gen, around, kept_tiles]
var _bake_frame := -1
var _bake_frame_usec := 0
var _surface_gen := 0

var _loaded_chunks := {}  # Vector2i -> true
var _pending_mask := {}  # Vector2i -> int remaining update() frames before promoting into _loaded_chunks
var _mask_levels := {}  # Vector2i -> float in (0..1), actively fading chunks
var _handoff_urgent := {}  # Vector2i -> int msec timestamp of unloading chunks awaiting DH takeover
var _takeover_ready_frame := {}  # Vector2i -> int _update_frame when unmasked, uploaded, and meshed
var _pending_bakes := {}  # Vector2i -> true chunks with active BakeJob in flight
var _update_frame := 0
var is_chunk_ready_cb: Callable
var _mask_image: Image
var _mask_texture: ImageTexture
var _mask_origin := Vector2i.ZERO
var _mask_origin_sent := Vector2i(0x7fffffff, 0)
var _mask_centered := false
var _mask_dirty := true
var _mask_force_upload := true
var _mask_upload_timer := 0.0
var _lod0_vis_dirty := true
## --dh-vis-incremental (on; =off: every section looked at each time, as before): _update_lod0_visibility
## looks only at the level-0 sections whose chunks loaded, unloaded or finished fading, or that got a mesh
## (_vis_keys); a re-centre, a reset or the fades all ending asks for the whole pass (_vis_full).
var vis_incremental := Switches.on("--dh-vis-incremental")
var _vis_keys := {}  # Vector3i(0, sx, sy) -> true
var _vis_full := true
var _has_dirty_sections := true

var _solid_mat: ShaderMaterial
var _solid_masked_mat: ShaderMaterial
var _water_mat: ShaderMaterial
var _water_masked_mat: ShaderMaterial

var _horizon_color := Color(0.7, 0.8, 0.88)
var _night_level := 0.0
var _is_space := false
var _sky_tint := Color(0.50, 0.62, 0.72)
var _mat_params_dirty := true
var _sent_horizon_color := Color(-1.0, -1.0, -1.0)
var _sent_night_level := -1.0
var _sent_radius_chunks := -1
var _sent_glow_enabled := true
var _sent_is_space := false
var _sent_sky_tint := Color(-1.0, -1.0, -1.0)
var _far_pol_tex: Texture2D = null
var _far_pol_rect := Vector4(0.0, 0.0, 128.0, 0.0)
var _far_pol_ver := -1

var _sub_timer := 0.0
var _flush_timer := 0.0
var _flush_more := false
var _pending_invalidations: Array = []  # Array of [rx, ry, rev] drained 1/frame (--dh-cache-slice)
var _sub_q := 0
var _handshake_sent := false
var _map_timer := 0.0
var _revs_timer := 0.0
var _revs_cursor := 0
var _was_streaming := false
var _last_want_msec := 0
var _last_lod_rx_msec := 0
var _map_q := -1
var _map_parts_seen := 0
var _map_parts_received := {}
var _last_map_activity := -FIRST_CHART_RETRY_MSEC
var _map_parts_total := 0
var _map_pending := {}  # Vector2i -> true
var _charted := {}  # Vector2i -> true
var _charted_sections := {}  # Vector3i(level, sx, sy) -> true
var _charted_known := false
## The exploration mask also needs the chart with distant terrain drawing switched off.
var exploration_map := false
var _map_only_wait := 0.0
## Not --dh-map=old: the charted map kept as its rows' runs (`lodm`'s own shape), not one entry a
## chunk: cy -> PackedInt32Array [x0, x1, ...] half-open, sorted; chunks charted by `lod` since the
## last map one by one; whether each section holds a charted chunk, worked out when first asked.
var map_old := false
## --dh-sub-scan=old: the want scan looks up the cache and the charted map chunk by chunk and checks its
## budget only between sections, as before; new (default): _collect_want_batch_rows.
var sub_scan_old := Switches.value("--dh-sub-scan", "new").to_lower() in ["old", "off"]
var narrow_inval := Switches.on("--dh-narrow-inval", true)
var sub_scan_budget_usec := SUB_SCAN_ROW_BUDGET_USEC
var sub_scan_old_budget_usec := SUB_SCAN_BUDGET_USEC
var _scan_resume := {}  # Vector2i(missing_only, fixed_res) -> Vector3i section key the budget stopped at
var _charted_rows := {}
var _map_pending_rows := {}
var _charted_extra := {}
var _charted_sec_cache := {}
var _cached_region_revs := {}  # Vector2i -> int
var _known_region_revs := {}  # Vector2i -> int
## Held chunks of a region that changed which our copy of the chart lacks (charted since it came, 180 s ago at most):
## the scan asks only for what is on it, so these are asked for by name (_ask_off_chart). Vector2i -> true.
var _off_chart := {}
var _off_chart_left := OFF_CHART_ASK_MAX
## Regions of chunks baked from the near view that no count came for yet (first walked into since the last chart):
## the next question names them too, and their first count is a change like any other. Vector2i -> true.
var _uncounted_regions := {}
## Regions of chunks from the server that have no count: nothing it counts changed there yet. The questions name them
## with 0; once named (true), a first count is a change too. Vector2i -> bool.
var _countless_regions := {}
var _countless_cursor := 0
## Regions a first count came for, read again a row of chunks at a time, nearest first, within the chunks a round that
## _off_chart has (_take_first_counts): many may get one at once, on a save explored without the mod. Vector2i -> the
## next row.
var _first_counts := {}
var _missing_chunks := {}  # Vector2i -> true
var _stale_chunks := {}  # Vector2i -> true
var _in_flight := {}  # Vector2i -> int msec
var _requested_chunks := {}  # Vector2i -> int msec
var _prefer_far_batch := false
## What is asked for has a picture already: chunks without one may go first (_ask_missing_first).
var _refining := false
var _missing_looked_msec := 0


class SectionState:
	var key := Vector3i.ZERO
	var level := 0
	var sx := 0
	var sy := 0
	var sec_chunks := 4
	var cell_tiles := 4.0
	var grid_n := 32
	var detail_tier := 0
	var dirty := true
	var has_data := false
	var complete := false
	var needs_missing_scan := true
	var built_empty := false
	var building := false
	var building_serial: int = -1
	var built_serial: int = -1  # the newest job built into it (a mesh, or nothing to draw): an older one is never drawn after it
	var serial := 0
	var next_sub_msec := 0
	var settle_until := 0  # msec: until then it waits for finer chunks that are on their way (0: built at once)
	var node: MeshInstance3D = null
	var tri_count := 0
	var built_chunk_mask := 0
	var dist_sq := 0.0
	var in_frustum := true
	## The last build's grid and the palette it used: a palette refresh dirties the section only
	## when one of the ids whose colours changed is in it.
	var grid_tiles := PackedInt32Array()
	var grid_protos := PackedInt32Array()
	var grid_pal: Object = null
	## (--dh-sample-worker) The building job samples its own grid: grid_tiles/grid_protos are the job's
	## (still empty) until it returns, and the palette recheck skips the section while this is on.
	var grid_pending := false
	## (--dh-sub-scan) A want scan its budget stopped inside this section: the block row to go on from (0 =
	## none), the scan's kind (missing_only, req_res, target_res) and what the rows before it found.
	var scan_row := 0
	var scan_mode := Vector3i(-1, 0, 0)
	var scan_flags := 0  # SCAN_* bits
	var scan_added := 0
	var scan_cooldown := 0


## The colour table built on a worker from LodPalette.snapshot(), and what changed from the old one.
class PaletteJob:
	var snap := {}
	var old: Object = null
	var result: Object = null
	var changes: Array = []

	func run() -> void:
		result = LodData.LodPalette.from_snapshot(snap)
		snap = {}
		changes = LodData.LodPalette.diff(old as LodData.LodPalette, result as LodData.LodPalette) \
			if old is LodData.LodPalette else [PackedInt32Array(), PackedInt32Array(), true]


class BakeRec extends RefCounted:
	var proto_id := 0
	var pos := Vector2.ZERO
	var dir := 0
	var extra := {}


class BakeJob:
	var cx := 0
	var cy := 0
	var rev := 0
	var gen := 0
	var tile_ids := PackedInt32Array()
	var entities := {}
	var ent_pids := PackedInt32Array()
	var ent_pos := PackedVector2Array()
	var ent_dirs := PackedInt32Array()
	var protos: Object = null
	var target_res := 4
	## The 3 x 3 chunks' tiles (the chunk at 4), so that narrow strips and rivers stay (far_shore.h); empty: as before.
	var around: Array = []
	## Instead: the cells as they were made with all neighbours there, for a chunk whose own tiles are the same.
	var kept_tiles := PackedInt32Array()
	var result: Object = null

	func run() -> void:
		if not ent_pids.is_empty() or entities.is_empty():
			result = LodData.LodChunk.bake_from_world_chunk_packed(cx, cy, rev, tile_ids, ent_pids, ent_pos, ent_dirs, protos, target_res)
		else:
			result = LodData.LodChunk.bake_from_world_chunk(cx, cy, rev, tile_ids, entities, protos, target_res)
		if result != null and not kept_tiles.is_empty() and kept_tiles.size() == (result as LodData.LodChunk).tiles.size():
			(result as LodData.LodChunk).tiles = kept_tiles
		elif result != null and around.size() == 9:
			(result as LodData.LodChunk).keep_shores(around, protos)


func _init() -> void:
	apply_cli_overrides()


func _ready() -> void:
	_ensure_materials()


func _exit_tree() -> void:
	finish_all()
	_flush_cache()
	_clear_sections(true)


## Parses `--distant-horizon=off|<chunks>`, `--lod-night-glow=off`, `--distant-horizon-quality=...`,
## `--distant-horizon-dropoff=...`, and `--distant-horizon-detail-lod=...`.
static func cli_override(args: PackedStringArray = Switches.args()) -> Dictionary:
	var out := {}
	for arg: String in args:
		if arg.begins_with("--distant-horizon="):
			var val := arg.get_slice("=", 1).to_lower()
			if val == "off" or val == "0" or val == "false":
				out["enabled"] = false
				out["radius_chunks"] = 0
			elif val.is_valid_int():
				var r := clampi(int(val), 16, 512)
				out["enabled"] = r > 0
				out["radius_chunks"] = r
		elif arg == "--lod-night-glow=off":
			out["glow_enabled"] = false
		elif arg == "--lod-night-glow=on":
			out["glow_enabled"] = true
		elif arg.begins_with("--distant-horizon-quality="):
			var q := arg.get_slice("=", 1).to_lower()
			if QUALITY_CELL_TILES.has(q):
				out["quality"] = q
		elif arg.begins_with("--distant-horizon-dropoff="):
			var d := arg.get_slice("=", 1).to_lower()
			if RING_REACH_PRESETS.has(d):
				out["dropoff"] = d
		elif arg == "--distant-horizon-detail-lod=off" or arg == "--distant-horizon-detail-lod=false" or arg == "--distant-horizon-detail-lod=0":
			out["detail_lod_enabled"] = false
		elif arg == "--distant-horizon-detail-lod=on" or arg == "--distant-horizon-detail-lod=true" or arg == "--distant-horizon-detail-lod=1":
			out["detail_lod_enabled"] = true
		elif arg == "--dh-palette=old":
			out["palette_old"] = true
		elif arg == "--dh-sample-worker=off":
			out["sample_worker"] = false
		elif arg == "--dh-sample-worker=on":
			out["sample_worker"] = true
		elif arg == "--dh-map=old":
			out["map_old"] = true
		elif arg == "--dh-narrow-inval" or arg.begins_with("--dh-narrow-inval="):
			out["narrow_inval"] = Switches.on_in(args, "--dh-narrow-inval", true)
		elif arg == "--dh-spike-slice" or arg.begins_with("--dh-spike-slice="):
			out["spike_slice"] = Switches.on_in(args, "--dh-spike-slice", true)
	return out


func apply_cli_overrides(args: PackedStringArray = Switches.args()) -> void:
	var ov := cli_override(args)
	if ov.has("enabled"):
		enabled = bool(ov["enabled"])
	if ov.has("radius_chunks"):
		radius_chunks = int(ov["radius_chunks"])
	if ov.has("glow_enabled"):
		glow_enabled = bool(ov["glow_enabled"])
	if ov.has("quality"):
		quality = str(ov["quality"])
	if ov.has("dropoff"):
		dropoff = str(ov["dropoff"])
	if ov.has("detail_lod_enabled"):
		detail_lod_enabled = bool(ov["detail_lod_enabled"])
	if ov.has("palette_old"):
		palette_old = bool(ov["palette_old"])
	if ov.has("sample_worker"):
		sample_worker = bool(ov["sample_worker"])
	if ov.has("map_old"):
		map_old = bool(ov["map_old"])
	if ov.has("narrow_inval"):
		narrow_inval = bool(ov["narrow_inval"])
	if ov.has("spike_slice"):
		spike_slice = bool(ov["spike_slice"])


## Returns non-overlapping, gap-free LOD 0..4 sections partitioning [-radius_chunks .. +radius_chunks]
## around `center_chunk`. Each level is aligned to the next level's section stride so concentric
## rings join strictly along section edges.
static func ring_sections(center_chunk: Vector2i, p_radius_chunks: int, inner_chunks: int = 0,
		quality_name: String = "medium", dropoff_name: String = "balanced") -> Array:
	return _nat().call("ring_sections", center_chunk, p_radius_chunks, inner_chunks, quality_name, dropoff_name)


static func _snap_rect(r: Rect2i, step: int) -> Rect2i:
	var x0 := floori(float(r.position.x) / float(step)) * step
	var y0 := floori(float(r.position.y) / float(step)) * step
	var x1 := ceili(float(r.end.x) / float(step)) * step
	var y1 := ceili(float(r.end.y) / float(step)) * step
	return Rect2i(x0, y0, x1 - x0, y1 - y0)


func configure(save_id: String, surface_index: int, protos: Object = null, model_bakes := {}) -> void:
	_save_id = save_id
	reset_surface(surface_index, protos, model_bakes)


func reset_surface(surface_index: int, protos: Object = null, model_bakes := {}) -> void:
	finish_all()
	_flush_cache_async()
	_surface_gen += 1
	_surface_index = surface_index
	_clear_sections()
	_mem_chunks.clear()
	_populated_sections.clear()
	_baked_sig.clear()
	_baked_shores.clear()
	_loaded_chunks.clear()
	_pending_mask.clear()
	_mask_levels.clear()
	_handoff_urgent.clear()
	_takeover_ready_frame.clear()
	_pending_bakes.clear()
	_bake_queue.clear()
	_bake_queued.clear()
	_requested_chunks.clear()
	_scan_resume.clear()
	_missing_chunks.clear()
	_stale_chunks.clear()
	_in_flight.clear()
	_charted.clear()
	_charted_sections.clear()
	_charted_rows.clear()
	_map_pending_rows.clear()
	_charted_extra.clear()
	_charted_sec_cache.clear()
	_map_pending.clear()
	_charted_known = false
	_map_only_wait = 0.0
	_map_q = -1
	_map_parts_received.clear()
	_last_map_activity = -FIRST_CHART_RETRY_MSEC
	_map_parts_seen = 0
	_map_parts_total = 0
	_known_region_revs.clear()
	_off_chart.clear()
	_uncounted_regions.clear()
	_countless_regions.clear()
	_first_counts.clear()
	_cached_region_revs.clear()
	_pending_invalidations.clear()
	_flush_more = false
	_handshake_sent = false
	_was_streaming = false
	_prefer_far_batch = false
	_refining = false
	_map_timer = 0.0
	_revs_timer = 0.0
	_revs_cursor = 0
	_last_want_msec = 0
	_last_lod_rx_msec = 0
	_cache_configured = false
	_layout_radius = -1
	_layout_inner = -1
	_layout_quality = ""
	_layout_dropoff = ""
	_mask_centered = false
	_mask_origin_sent = Vector2i(0x7fffffff, 0)
	_mask_dirty = true
	_mask_force_upload = true
	_mask_upload_timer = 0.0
	_lod0_vis_dirty = true
	_vis_full = true
	_has_dirty_sections = true
	_gc_pending = true
	_mat_params_dirty = true

	if protos != null:
		ensure_palette_and_cache(protos, model_bakes)


func ensure_palette_and_cache(protos: Object, model_bakes := {}) -> void:
	if _cache_configured or protos == null:
		return
	_protos_db = protos
	var tp := Time.get_ticks_usec() if Probing.on else 0  # (--stutter-probe: dh_first_* parts, the join's first call)
	_build_palette(protos, model_bakes)
	tp = _dh_prof("dh_first_pal", tp)
	_configure_cache_from_palette()
	tp = _dh_prof("dh_first_cache", tp)
	for k in _sections:
		var st: SectionState = _sections[k]
		if _populated_sections.has(k):
			st.has_data = true
		if st.has_data:
			st.dirty = true
			_has_dirty_sections = true
			_bump_serial(st)


## Asks for the tree models the palette had no leaf colour from (ModelLibrary loads them in the
## background); true once one is made.
func _trees_arrived() -> bool:
	var arrived := false
	for model: String in (_palette as LodData.LodPalette).trees_waiting:
		if ModelLibrary.ready(model) and ModelLibrary._cache.get(model) is Mesh:
			arrived = true
	return arrived


func refresh_palette_if_needed(protos: Object, model_bakes: Dictionary, dt: float) -> void:
	if not enabled or radius_chunks <= 0 or protos == null:
		return
	if not (_palette is LodData.LodPalette):
		return
	if _pal_task >= 0:
		if JobPool.task_done(_pal_task, "world"):
			JobPool.task_finish(_pal_task, "world")
			_pal_task = -1
			_apply_palette_job()
		return
	_pal_timer += dt
	if _pal_timer < PALETTE_POLL_INTERVAL:
		return
	_pal_timer = 0.0
	var trees_in := _trees_arrived()
	if TerrainTextures.generation == _pal_tex_gen and model_bakes.size() < _pal_bakes_n + 8 and not trees_in:
		return
	_protos_db = protos
	var t0 := Time.get_ticks_usec()
	var why := "tex gen %d->%d bakes %d->%d" % [_pal_tex_gen, TerrainTextures.generation, _pal_bakes_n, model_bakes.size()]
	if palette_old:
		_build_palette(protos, model_bakes)
		var n := _dirty_all_sections()
		palette_stats[0] += 1
		palette_stats[1] += n
		Probing.count("dh_palette")
		Probing.add("dh_palette", t0)
		if Probing.on and not Switches.pipe_warm_complete() and not spike_slice:
			print("DH palette rebuilt on the main thread %.1f ms, %d sections dirty (%s)" % [(Time.get_ticks_usec() - t0) / 1000.0, n, why])
		return
	_pal_job = PaletteJob.new()
	_pal_job.snap = LodData.LodPalette.snapshot(protos, model_bakes, true, spike_slice)
	_pal_job.old = _palette
	_pal_tex_gen = TerrainTextures.generation
	_pal_bakes_n = model_bakes.size()
	_pal_task = JobPool.task(Callable(_pal_job, "run"), JobPool.FAR, "DH palette", _pal_job, "world")
	Probing.add("dh_palette", t0)
	if Probing.on and not Switches.pipe_warm_complete() and not spike_slice:
		print("DH palette snapshot %.1f ms, building on a worker (%s)" % [(Time.get_ticks_usec() - t0) / 1000.0, why])


## Every section with data drawn again (the old refresh; a palette whose prototypes changed).
func _dirty_all_sections() -> int:
	var n := 0
	for k in _sections:
		var st: SectionState = _sections[k]
		if st.has_data:
			st.dirty = true
			_has_dirty_sections = true
			_bump_serial(st)
			n += 1
	_pal_recheck.clear()
	_pal_changed_tiles = PackedInt32Array()
	_pal_changed_ents = PackedInt32Array()
	return n


## The worker's colour table in: kept unless the palette was replaced meanwhile (a new surface);
## only the sections holding an id whose colours changed are drawn again, checked a slice a frame
## (_recheck_palette_sections); none when nothing changed.
func _apply_palette_job() -> void:
	var job := _pal_job
	_pal_job = null
	if job == null or job.result == null or job.old != _palette:
		return
	var t0 := Time.get_ticks_usec()
	_palette = job.result
	palette_stats[0] += 1
	Probing.count("dh_palette")
	var changes: Array = job.changes
	if bool(changes[2]):
		var n := _dirty_all_sections()
		palette_stats[1] += n
		if Probing.on and not Switches.pipe_warm_complete() and not spike_slice:
			print("DH palette from a worker: prototypes changed, %d sections dirty" % n)
		return
	var ct: PackedInt32Array = changes[0]
	var ce: PackedInt32Array = changes[1]
	if ct.is_empty() and ce.is_empty():
		palette_stats[2] += _sections.size()
		if Probing.on and not Switches.pipe_warm_complete() and not spike_slice:
			print("DH palette from a worker: no colour changed, no section dirty")
		return
	# Changes on top of a check still going: the merged ids, every section looked at again.
	for id in ct:
		if not _pal_changed_tiles.has(id):
			_pal_changed_tiles.append(id)
	for id in ce:
		if not _pal_changed_ents.has(id):
			_pal_changed_ents.append(id)
	_pal_recheck = _sections.keys()
	Probing.add("dh_palette", t0)
	if Probing.on and not Switches.pipe_warm_complete() and not spike_slice:
		print("DH palette from a worker: %d tile and %d entity ids changed, %d sections to check" % [ct.size(), ce.size(), _pal_recheck.size()])


## Sections whose last build holds an id whose colours changed, dirtied a slice a frame.
func _recheck_palette_sections(budget_usec := PALETTE_RECHECK_USEC) -> void:
	if _pal_recheck.is_empty():
		return
	var t0 := Time.get_ticks_usec()
	while not _pal_recheck.is_empty():
		if Time.get_ticks_usec() - t0 >= budget_usec:
			break
		var st: SectionState = _sections.get(_pal_recheck.pop_back())
		if st == null or not st.has_data or (st.dirty and not st.building) or st.grid_pal == _palette:
			continue  # gone, empty, about to be built with the new colours, or built with them
		if st.grid_pal != null and not st.grid_pending and not section_uses(st.grid_tiles, st.grid_protos, _pal_changed_tiles, _pal_changed_ents):
			palette_stats[2] += 1
			continue
		st.dirty = true
		_has_dirty_sections = true
		_bump_serial(st)
		palette_stats[1] += 1
	if _pal_recheck.is_empty():
		_pal_changed_tiles = PackedInt32Array()
		_pal_changed_ents = PackedInt32Array()
	Probing.add("dh_palette_recheck", t0)


## Whether a section's grid holds any of the tile or entity ids (native scans).
static func section_uses(tiles: PackedInt32Array, protos: PackedInt32Array, tile_ids: PackedInt32Array, ent_ids: PackedInt32Array) -> bool:
	return bool(_nat().call("section_uses", tiles, protos, tile_ids, ent_ids))


func set_palette(p: Object) -> void:
	_palette = p
	for k in _sections:
		var st: SectionState = _sections[k]
		st.dirty = true
		_has_dirty_sections = true
		_bump_serial(st)


func set_cache(c: Object) -> void:
	_cache = c


func set_chunk(chunk: Object, region_rev := -1) -> void:
	if chunk == null:
		return
	var cx: int = int(chunk.cx)
	var cy: int = int(chunk.cy)
	var c := Vector2i(cx, cy)
	var before: Variant = _mem_chunks.get(c)
	_mem_chunks[c] = chunk
	_in_flight.erase(c)
	_missing_chunks.erase(c)
	_stale_chunks.erase(c)
	_requested_chunks.erase(c)
	if _cache != null and chunk is LodData.LodChunk and _cache.has_method("put_chunk"):
		var ld_chunk: LodData.LodChunk = chunk
		_cache.put_chunk(ld_chunk, region_rev)
		if region_rev >= 0:
			var r := LodCache.region_of(cx, cy)
			if int(_cached_region_revs.get(r, -1)) < region_rev:
				_cached_region_revs[r] = region_rev
	_has_dirty_sections = true
	_mark_chunk_dirty(cx, cy, settle and before != null and not _handoff_urgent.has(c))
	if before == null or before.tiles != chunk.tiles:  # (a building put there changes no shore)
		_mark_shore_neighbours(cx, cy)


func set_chunk_loaded(c: Vector2i, loaded: bool, instant := false, defer_frames := 0) -> void:
	if loaded:
		_handoff_urgent.erase(c)
		_takeover_ready_frame.erase(c)
		if _loaded_chunks.has(c):
			_pending_mask.erase(c)
			if instant and _mask_levels.has(c):
				_mask_levels.erase(c)
				_mask_dirty = true
				_mask_force_upload = true
				_lod0_vis_dirty = true
				_vis_note(c)
			return
		if defer_frames > 0 and not instant and handoff_guard:
			_pending_mask[c] = mini(int(_pending_mask.get(c, defer_frames)), defer_frames)
			return
		_pending_mask.erase(c)
		_loaded_chunks[c] = true
		if not instant and seam_fade:
			_mask_levels[c] = 0.05
		_mask_dirty = true
		_mask_force_upload = true
		_lod0_vis_dirty = true
		_vis_note(c)
	else:
		_pending_mask.erase(c)
		_takeover_ready_frame.erase(c)
		var had_fade := _mask_levels.erase(c)
		if _loaded_chunks.erase(c) or had_fade:
			if narrow_inval:
				_requested_chunks.erase(c)
			_mask_dirty = true
			_mask_force_upload = true
			_lod0_vis_dirty = true
			_vis_note(c)


## (--dh-vis-incremental) Chunk `c`'s level-0 section looked at by the next visibility pass.
func _vis_note(c: Vector2i) -> void:
	_vis_keys[Vector3i(0, floori(float(c.x) / 4.0), floori(float(c.y) / 4.0))] = true  # (as _retire_by_key keys it)


func finish_mask_fades() -> void:
	var promoted := false
	if not _pending_mask.is_empty():
		for c: Vector2i in _pending_mask.keys():
			_loaded_chunks[c] = true
			promoted = true
		_pending_mask.clear()
	if not _mask_levels.is_empty() or promoted:
		_mask_levels.clear()
		_mask_dirty = true
		_mask_force_upload = true
		_lod0_vis_dirty = true
		_vis_full = true


func _tick_pending_masks() -> void:
	if _pending_mask.is_empty():
		return
	for c: Vector2i in _pending_mask.keys():
		var left := int(_pending_mask[c]) - 1
		if left > 0:
			_pending_mask[c] = left
			continue
		_pending_mask.erase(c)
		if is_chunk_ready_cb.is_valid() and not bool(is_chunk_ready_cb.call(c)):
			continue
		if not _loaded_chunks.has(c):
			_loaded_chunks[c] = true
			if seam_fade:
				_mask_levels[c] = 0.05
			_mask_dirty = true
			_mask_force_upload = true
			_lod0_vis_dirty = true
			_vis_note(c)


func prepare_unload_takeover(c: Vector2i, rev: int = 0, tile_ids: PackedInt32Array = PackedInt32Array(),
		entities: Dictionary = {}, protos: Object = null, around: Array = []) -> void:
	set_chunk_loaded(c, false)
	if not handoff_guard or not enabled or radius_chunks <= 0:
		return
	_handoff_urgent[c] = Time.get_ticks_msec()
	if _get_chunk(c.x, c.y) == null and not _pending_bakes.has(c) and tile_ids.size() == CHUNK * CHUNK and protos != null:
		_baked_sig.erase(c)
		bake_world_chunk(c.x, c.y, rev, tile_ids, entities, protos, around)


func has_mesh_for_chunk(c: Vector2i) -> bool:
	if not enabled or radius_chunks <= 0:
		return false
	var sx0 := floori(float(c.x) / 4.0)
	var sy0 := floori(float(c.y) / 4.0)
	var k0 := Vector3i(0, sx0, sy0)
	if _sections.has(k0):
		var st0: SectionState = _sections[k0]
		if st0.node != null and is_instance_valid(st0.node):
			var lx := c.x - sx0 * 4
			var ly := c.y - sy0 * 4
			var bit := 1 << (ly * 4 + lx)
			if (st0.built_chunk_mask & bit) != 0:
				return true
	for l in range(1, 5):
		var sec := int(SECTION_CHUNKS[l])
		var kl := Vector3i(l, floori(float(c.x) / float(sec)), floori(float(c.y) / float(sec)))
		if _sections.has(kl):
			var stl: SectionState = _sections[kl]
			if stl.node != null and is_instance_valid(stl.node) and _get_chunk(c.x, c.y) != null:
				return true
	if retire_index:
		if _retire_by_key.is_empty():
			return false
		for l in 5:
			var sec_r := int(SECTION_CHUNKS[l])
			var lst: Variant = _retire_by_key.get(Vector3i(l, floori(float(c.x) / float(sec_r)), floori(float(c.y) / float(sec_r))))
			if lst == null:
				continue
			for entry: Dictionary in lst:
				if _retiree_covers(entry, c):
					return true
		return false
	for entry: Dictionary in _retiring:
		if _retiree_covers(entry, c):
			return true
	return false


## Whether retiring node `entry` still draws chunk `c` (visible, and its chunk built in it).
func _retiree_covers(entry: Dictionary, c: Vector2i) -> bool:
	var rect: Rect2i = entry["rect"]
	if not rect.has_point(c):
		return false
	var node: Variant = entry.get("node")
	if node == null or not is_instance_valid(node) or not (node as MeshInstance3D).visible:
		return false
	if int(entry.get("level", 1)) == 0:
		var local := c - rect.position
		var bit := 1 << (local.y * 4 + local.x)
		return (int(entry.get("chunk_mask", 0)) & bit) != 0
	return _get_chunk(c.x, c.y) != null


func _is_built_void_chunk(c: Vector2i) -> bool:
	var sx0 := floori(float(c.x) / 4.0)
	var sy0 := floori(float(c.y) / 4.0)
	var k0 := Vector3i(0, sx0, sy0)
	if _sections.has(k0):
		var st0: SectionState = _sections[k0]
		if st0.built_empty and not st0.dirty and not st0.building:
			var lx := c.x - sx0 * 4
			var ly := c.y - sy0 * 4
			var bit := 1 << (ly * 4 + lx)
			if (st0.built_chunk_mask & bit) != 0:
				return true
	return false


func covers_chunk(c: Vector2i) -> bool:
	return enabled and radius_chunks > 0 and not _loaded_chunks.has(c) and has_mesh_for_chunk(c)


func _is_in_dh_range(c: Vector2i) -> bool:
	if _layout_center.x == 0x7fffffff:
		return false
	return maxi(absi(c.x - _layout_center.x), absi(c.y - _layout_center.y)) <= radius_chunks


func _mask_unmasked_uploaded(c: Vector2i) -> bool:
	if _mask_centered and _mask_origin != _mask_origin_sent:
		return false
	return not mask_has_chunk(c)


func handoff_ready(c: Vector2i) -> bool:
	if not handoff_guard or not enabled or radius_chunks <= 0:
		return true
	if _missing_chunks.has(c) or not _is_in_dh_range(c):
		return true
	if _charted_known and not is_charted(c) and _get_chunk(c.x, c.y) == null and not _pending_bakes.has(c):
		return true
	if _loaded_chunks.has(c) or _pending_mask.has(c):
		return false
	var covered := has_mesh_for_chunk(c) or _is_built_void_chunk(c)
	if _takeover_ready_frame.has(c):
		return _update_frame > int(_takeover_ready_frame[c]) and _mask_unmasked_uploaded(c) and not _lod0_vis_dirty and covered
	if _handoff_urgent.has(c):
		return false
	return _mask_unmasked_uploaded(c) and not _lod0_vis_dirty and covered


func _update_takeover_ready() -> void:
	var now := Time.get_ticks_msec()
	for c: Vector2i in _handoff_urgent.keys():
		if _loaded_chunks.has(c) or _pending_mask.has(c):
			_handoff_urgent.erase(c)
			_takeover_ready_frame.erase(c)
			continue
		var covered := has_mesh_for_chunk(c) or _is_built_void_chunk(c)
		if _mask_unmasked_uploaded(c) and not _lod0_vis_dirty and covered:
			if not _takeover_ready_frame.has(c):
				_takeover_ready_frame[c] = _update_frame
			_handoff_urgent.erase(c)
		elif now - int(_handoff_urgent[c]) >= HANDOFF_URGENT_TTL_MSEC:
			_handoff_urgent.erase(c)
	if not _takeover_ready_frame.is_empty():
		for c: Vector2i in _takeover_ready_frame.keys():
			if _update_frame - int(_takeover_ready_frame[c]) > TAKEOVER_READY_KEEP_FRAMES:
				_takeover_ready_frame.erase(c)


func mask_level(c: Vector2i) -> float:
	if not _loaded_chunks.has(c):
		return 0.0
	return float(_mask_levels.get(c, 1.0))


func _tick_mask_fades(dt: float) -> void:
	if _mask_levels.is_empty():
		return
	var step := (maxf(dt, 0.0) / MASK_FADE_SECONDS) if seam_fade else 1.0
	if step <= 0.0:
		return
	for c: Vector2i in _mask_levels.keys():
		var lvl := float(_mask_levels[c])
		var next := minf(1.0, lvl + step)
		if lvl < 0.999 and next >= 0.999:
			_lod0_vis_dirty = true
			_vis_note(c)
		if next >= 1.0:
			_mask_levels.erase(c)
		else:
			_mask_levels[c] = next
		_mask_dirty = true


func mask_origin() -> Vector2i:
	return _mask_origin


func mask_has_chunk(c: Vector2i) -> bool:
	if _mask_image == null:
		return false
	var local := c - _mask_origin
	if local.x < 0 or local.y < 0 or local.x >= MASK_SIZE or local.y >= MASK_SIZE:
		return false
	return _mask_image.get_pixelv(local).r > 0.01


## `around`: the 3 x 3 chunks' tiles (WorldMirror.far_around), or empty.
func bake_world_chunk(cx: int, cy: int, rev: int, tile_ids: PackedInt32Array,
		entities: Dictionary, protos: Object, around: Array = []) -> void:
	if not enabled or radius_chunks <= 0 or protos == null:
		return
	if tile_ids.size() != CHUNK * CHUNK:
		return
	var c := Vector2i(cx, cy)
	var sig := Vector3i(rev, entities.size(), int(hash(tile_ids)))
	var kept_tiles := PackedInt32Array()
	if around.is_empty():
		_baked_shores.erase(c)
	else:
		# A shore: once with the neighbours there are (what is water can come to be known late, with a mod's), once more
		# when all of them are there, and not worse again when they go.
		var kinds: Variant = protos.get("tile_is_water")
		var own := int(hash([tile_ids, kinds]))
		var whole := not around.has(PackedInt32Array())
		sig.z = int(hash([around, kinds])) if whole else own
		if whole:
			_baked_shores[c] = own
		elif int(_baked_shores.get(c, 0)) == own and not _pending_bakes.has(c):
			var before: Vector3i = _baked_sig.get(c, Vector3i(-1, -1, -1))
			if before.x == sig.x and before.y == sig.y:
				return
			var known: Variant = _get_chunk(cx, cy)
			if known is LodData.LodChunk and (known as LodData.LodChunk).res == _base_res_for_quality():
				kept_tiles = (known as LodData.LodChunk).tiles
			else:
				_baked_shores.erase(c)
		else:
			_baked_shores.erase(c)
	if _baked_sig.has(c) and _baked_sig[c] == sig:
		return
	_baked_sig[c] = sig
	bakes_asked += 1

	var frame := Engine.get_process_frames()
	if frame != _bake_frame:
		_bake_frame = frame
		_bake_frame_usec = 0
	var tiles_copy := tile_ids.duplicate()
	var around_copy: Array = []
	for ids: PackedInt32Array in around:
		around_copy.append(ids.duplicate())
	if spike_slice:
		var t_pack := Time.get_ticks_usec()
		var packed: Array = _nat().call("pack_bake_entities_dict", entities)
		if _bake_jobs.size() < MAX_BAKE_JOBS and _bake_queue.is_empty() and _bake_frame_usec < BAKE_QUEUE_BUDGET_USEC:
			_dispatch_bake_job_packed(cx, cy, rev, tiles_copy, packed, protos, _surface_gen, around_copy, kept_tiles)
			_bake_frame_usec += Time.get_ticks_usec() - t_pack
			return
		_bake_frame_usec += Time.get_ticks_usec() - t_pack
		var had_p := _bake_queued.has(c)
		_bake_queued[c] = [cx, cy, rev, tiles_copy, packed, protos, _surface_gen, around_copy, kept_tiles, true]
		if not had_p:
			if _handoff_urgent.has(c):
				_bake_queue.push_front(c)
			else:
				_bake_queue.append(c)
		_pending_bakes[c] = true
		return
	var ent_values: Array = entities.values()
	if _bake_jobs.size() < MAX_BAKE_JOBS and _bake_queue.is_empty() and _bake_frame_usec < BAKE_QUEUE_BUDGET_USEC:
		var t0 := Time.get_ticks_usec()
		_dispatch_bake_job(cx, cy, rev, tiles_copy, ent_values, protos, _surface_gen, around_copy, kept_tiles)
		_bake_frame_usec += Time.get_ticks_usec() - t0
		return
	var had := _bake_queued.has(c)
	_bake_queued[c] = [cx, cy, rev, tiles_copy, ent_values, protos, _surface_gen, around_copy, kept_tiles]
	if not had:
		if _handoff_urgent.has(c):
			_bake_queue.push_front(c)
		else:
			_bake_queue.append(c)
	_pending_bakes[c] = true


func _dispatch_bake_job_packed(cx: int, cy: int, rev: int, tiles_copy: PackedInt32Array,
		packed: Array, protos: Object, gen: int, around: Array = [], kept_tiles := PackedInt32Array()) -> void:
	var c := Vector2i(cx, cy)
	LodData.LodChunk._bake_proto_tables_for(protos, null)
	var job := BakeJob.new()
	job.cx = cx
	job.cy = cy
	job.rev = rev
	job.gen = gen
	job.tile_ids = tiles_copy
	job.ent_pids = packed[0]
	job.ent_pos = packed[1]
	job.ent_dirs = packed[2]
	job.protos = protos
	job.target_res = _base_res_for_quality()
	job.around = around
	job.kept_tiles = kept_tiles
	_pending_bakes[c] = true
	var cb := Callable(job, "run")
	var tid := JobPool.task(cb, JobPool.FAR, "DH chunk bake", job, "dh")
	_bake_jobs.append([tid, job])


func _dispatch_bake_job(cx: int, cy: int, rev: int, tiles_copy: PackedInt32Array,
		ent_values: Array, protos: Object, gen: int, around: Array = [], kept_tiles := PackedInt32Array()) -> void:
	var packed: Array = _nat().call("pack_bake_entities", ent_values)
	_dispatch_bake_job_packed(cx, cy, rev, tiles_copy, packed, protos, gen, around, kept_tiles)


func _drain_bake_queue() -> void:
	if _bake_queue.is_empty() or _bake_jobs.size() >= MAX_BAKE_JOBS:
		return
	var t0 := Time.get_ticks_usec()
	var dispatched := 0
	while not _bake_queue.is_empty() and _bake_jobs.size() < MAX_BAKE_JOBS:
		if dispatched > 0 and Time.get_ticks_usec() - t0 >= BAKE_QUEUE_BUDGET_USEC:
			break
		var c: Vector2i = _bake_queue.pop_front()
		var item: Variant = _bake_queued.get(c)
		_bake_queued.erase(c)
		if not (item is Array):
			_pending_bakes.erase(c)
			continue
		var arr := item as Array
		if int(arr[6]) != _surface_gen:
			_pending_bakes.erase(c)
			continue
		if arr.size() > 9 and bool(arr[9]):
			_dispatch_bake_job_packed(int(arr[0]), int(arr[1]), int(arr[2]), arr[3] as PackedInt32Array, arr[4] as Array, arr[5] as Object, int(arr[6]), arr[7] as Array, arr[8] as PackedInt32Array)
		else:
			_dispatch_bake_job(int(arr[0]), int(arr[1]), int(arr[2]), arr[3] as PackedInt32Array, arr[4] as Array, arr[5] as Object, int(arr[6]), arr[7] as Array, arr[8] as PackedInt32Array)
		dispatched += 1


func handle(msg: Dictionary) -> void:
	if msg.is_empty():
		return
	if msg.has("si") and _surface_index >= 1 and int(msg.get("si", -1)) != _surface_index:
		return
	var t := str(msg.get("t", ""))
	if t == "lodm":
		var q := int(msg.get("q", 0))
		var part := maxi(1, int(msg.get("part", 1)))
		var parts := maxi(1, int(msg.get("parts", 1)))
		if part > parts or q < _map_q or (q == _map_q and _map_parts_received.has(part)):
			return
		if q != _map_q:
			_map_parts_received.clear()
			_map_q = q
			_map_parts_seen = 0
			_map_parts_total = parts
			_map_pending.clear()
			_map_pending_rows.clear()
		else:
			_map_parts_total = maxi(_map_parts_total, parts)
		var rows_v: Variant = msg.get("w")
		if rows_v is Array and not map_old:
			_add_map_rows(rows_v as Array)
		elif rows_v is Array:
			for row_v: Variant in rows_v as Array:
				if not (row_v is Array):
					continue
				var row := row_v as Array
				if row.size() < 3:
					continue
				var cy := int(row[0])
				var ri := 1
				while ri + 1 < row.size():
					var x0 := int(row[ri])
					var cnt := int(row[ri + 1])
					for dx in cnt:
						_map_pending[Vector2i(x0 + dx, cy)] = true
					ri += 2
		_map_parts_received[part] = true
		_last_map_activity = Time.get_ticks_msec()
		_map_parts_seen += 1
		if _map_parts_seen == _map_parts_total:
			_map_only_wait = MAP_IDLE_REFRESH_INTERVAL
		if _map_parts_seen >= _map_parts_total and not map_old:
			_finish_map_runs(spike_slice and is_inside_tree())
		elif _map_parts_seen >= _map_parts_total:
			var was_known := _charted_known
			var newly_charted: Array[Vector2i] = []
			if was_known:
				for c_v: Variant in _map_pending:
					if c_v is Vector2i and not _charted.has(c_v):
						newly_charted.append(c_v as Vector2i)
			_charted = _map_pending.duplicate()
			_map_pending.clear()
			_rebuild_charted_sections()
			_charted_known = true
			if not was_known:
				for k in _sections:
					var st: SectionState = _sections[k]
					st.complete = false
					st.scan_row = 0
					st.needs_missing_scan = true
			else:
				for nc in newly_charted:
					for l in 5:
						var sec := int(SECTION_CHUNKS[l])
						var sk := Vector3i(l, floori(float(nc.x) / float(sec)), floori(float(nc.y) / float(sec)))
						if _sections.has(sk):
							var sst: SectionState = _sections[sk]
							sst.complete = false
							sst.scan_row = 0
							sst.needs_missing_scan = true
	elif t == "lodr":
		var list_v: Variant = msg.get("l")
		if not (list_v is Array):
			return
		var list := list_v as Array
		var i := 0
		while i + 2 < list.size():
			var rx := int(list[i])
			var ry := int(list[i + 1])
			var rev := int(list[i + 2])
			var r := Vector2i(rx, ry)
			var uncounted := _uncounted_regions.erase(r)
			var named: bool = _countless_regions.get(r, false)
			_countless_regions.erase(r)
			var prev := int(_known_region_revs.get(r, _cached_region_revs.get(r, 0 if uncounted else -1)))
			_known_region_revs[r] = rev
			var changed := (prev >= 0 and rev != prev) or (_cached_region_revs.has(r) and int(_cached_region_revs[r]) != rev)
			if named and prev < 0:
				_first_counts[r] = 0
				_cached_region_revs[r] = rev
				if _cache != null and _cache.has_method("invalidate_region"):  # (the disk's copy is as old)
					_cache.invalidate_region(rx, ry, rev)
			elif changed:
				_first_counts.erase(r)
				if cache_slice:
					_queue_invalidation(rx, ry, rev)
				else:
					_invalidate_region(rx, ry, rev)
			i += 3
	elif t == "lod":
		_last_lod_rx_msec = Time.get_ticks_msec()
		if bool(msg.get("none", false)):
			if msg.has("cx") and msg.has("cy"):
				var mc := Vector2i(int(msg.get("cx", 0)), int(msg.get("cy", 0)))
				_in_flight.erase(mc)
				_missing_chunks[mc] = true
			return
		var ch := LodData.LodChunk.from_msg(msg)
		if ch != null:
			var r := LodCache.region_of(ch.cx, ch.cy)
			var known_rev := int(_known_region_revs.get(r, -1))
			set_chunk(ch, known_rev)
			if known_rev < 0 and int(_cached_region_revs.get(r, -1)) < 0 and not _countless_regions.has(r):
				_countless_regions[r] = false
			if _charted_known:
				var cc := Vector2i(ch.cx, ch.cy)
				if map_old:
					_charted[cc] = true
				elif not is_charted(cc):
					_charted_extra[cc] = true
				_mark_charted_section(cc)


func desired_camera_far() -> float:
	if not enabled or radius_chunks <= 0:
		return 2000.0
	return maxf(2000.0, float(radius_chunks) * float(CHUNK) * 1.45 + 256.0)


func set_fog_color(c: Color) -> void:
	_horizon_color = c
	_apply_material_params()


func _covered_by_inner(cam: Camera3D, cam_chunk: Vector2i) -> bool:
	if cam == null or cam.projection != Camera3D.PROJECTION_PERSPECTIVE or inner_chunks < 2:
		return false
	if not cam.is_inside_tree() or cam.get_viewport() == null:
		return false
	var vp := cam.get_viewport().get_visible_rect().size
	if vp.x <= 0.0 or vp.y <= 0.0:
		return false
	var hr: Vector2 = GroundHeight.lift_range()
	var y_lo: float = hr.x - 4.0
	var max_dist := float(inner_chunks - 1) * float(CHUNK)
	var min_c := Vector2i(0x7fffffff, 0x7fffffff)
	var max_c := Vector2i(-0x7fffffff, -0x7fffffff)
	var centre := Vector2(float(cam_chunk.x) * float(CHUNK) + float(CHUNK) * 0.5,
		float(cam_chunk.y) * float(CHUNK) + float(CHUNK) * 0.5)
	for corner: Vector2 in [Vector2.ZERO, Vector2(vp.x, 0.0), Vector2(0.0, vp.y), vp]:
		var ro := cam.project_ray_origin(corner)
		var rd := cam.project_ray_normal(corner)
		if rd.y >= -0.05 or ro.y <= y_lo:
			return false
		var t := (y_lo - ro.y) / rd.y
		if t <= 0.0:
			return false
		var hit := ro + rd * t
		if Vector2(hit.x, hit.z).distance_to(centre) > max_dist:
			return false
		var cx := floori(hit.x / float(CHUNK))
		var cy := floori(hit.z / float(CHUNK))
		min_c.x = mini(min_c.x, cx)
		min_c.y = mini(min_c.y, cy)
		max_c.x = maxi(max_c.x, cx)
		max_c.y = maxi(max_c.y, cy)
	min_c -= Vector2i(1, 1)
	max_c += Vector2i(1, 1)
	for cy in range(min_c.y, max_c.y + 1):
		for cx in range(min_c.x, max_c.x + 1):
			var cc := Vector2i(cx, cy)
			if not _loaded_chunks.has(cc) or _mask_levels.has(cc):
				return false
	return true


func update(cam: Camera3D, p_horizon_color: Color, p_night_level: float, p_is_space: bool,
		anchor_pos := Vector3.INF, allow_hide := false) -> void:
	_horizon_color = p_horizon_color
	_night_level = clampf(p_night_level, 0.0, 1.0)
	_is_space = p_is_space

	if not enabled or radius_chunks <= 0:
		visible = false
		_handoff_urgent.clear()
		_takeover_ready_frame.clear()
		_budget_waiting(&"lod_install", 0)
		if _was_streaming:
			_send_stop()
			_map_only_wait = 0.0
		if exploration_map and not p_is_space:
			_tick_map_only()
		if _cache != null:
			if _cache.has_method("poll_write"):
				_cache.poll_write()
			if _cache.has_method("poll_reads"):
				var regs_off: Variant = _cache.poll_reads()
				if regs_off is Array and not (regs_off as Array).is_empty():
					_on_cache_regions_loaded(regs_off as Array)
		return
	_update_frame += 1
	var tp := Time.get_ticks_usec() if Probing.on else 0  # (--stutter-probe: dh_* parts of main_dh)
	if _cache != null:
		if _cache.has_method("poll_write"):
			_cache.poll_write()
		if _cache.has_method("poll_reads"):
			var regs_on: Variant = _cache.poll_reads()
			if regs_on is Array and not (regs_on as Array).is_empty():
				_on_cache_regions_loaded(regs_on as Array)
	if not _pending_invalidations.is_empty():
		_drain_pending_invalidations()
		tp = _dh_prof("dh_inval", tp)
	_ensure_materials()
	_sync_water_tint()

	var cam_pos := Vector3.ZERO
	var frustum: Array[Plane] = []
	if cam != null:
		if cam.is_inside_tree():
			cam_pos = cam.global_position
			frustum = ViewPriority.planes(cam)
		else:
			cam_pos = cam.position
	var center_pos := anchor_pos if anchor_pos != Vector3.INF else cam_pos
	var cam_chunk := Vector2i(floori(center_pos.x / float(CHUNK)), floori(center_pos.z / float(CHUNK)))
	visible = not (ViewPriority.tight_cull and allow_hide and _covered_by_inner(cam, cam_chunk))
	var dt := get_process_delta_time() if is_inside_tree() else 0.016

	if ViewAhead.cut_recent() and _cut_seen != ViewAhead.last_cut_frame:
		# A cut (view_ahead.gd): the near edge's fades end and the sections' levels are looked at now.
		_cut_seen = ViewAhead.last_cut_frame
		finish_mask_fades()
		_sub_timer = LOD_SUB_INTERVAL
	tp = _dh_prof("dh_pre", tp)
	_tick_pending_masks()
	_tick_mask_fades(dt)
	_update_mask(cam_chunk, dt)
	_apply_material_params()
	tp = _dh_prof("dh_mask", tp)
	_poll_bake_jobs()
	_drain_bake_queue()
	tp = _dh_prof("dh_bake", tp)
	_sync_sections(cam_chunk, spike_slice)
	if sync_pending():
		_drain_pending_sync(SYNC_SLICE_USEC)
	if map_flag_pending():
		_drain_map_flag_queue(MAP_FLAG_SLICE_USEC)
	tp = _dh_prof("dh_sync", tp)
	# (dh_vis + dh_inst + dh_gc: what was one dh_install part.)
	_update_lod0_visibility()
	tp = _dh_prof("dh_vis", tp)
	_poll_and_install_meshes(false)
	tp = _dh_prof("dh_inst", tp)
	_gc_retiring()
	tp = _dh_prof("dh_gc", tp)
	if _lod0_vis_dirty:
		_update_lod0_visibility()
	tp = _dh_prof("dh_vis", tp)
	_update_takeover_ready()
	_recheck_palette_sections()
	tp = _dh_prof("dh_takeover", tp)
	_schedule_section_builds(center_pos, frustum)
	tp = _dh_prof("dh_schedule", tp)

	_sub_timer += dt
	if _sub_timer >= LOD_SUB_INTERVAL:
		_sub_timer = 0.0
		_drive_lod_sub(center_pos, frustum)
		tp = _dh_prof("dh_lod_sub", tp)

	_flush_timer += dt
	var flush_due := CACHE_FLUSH_RETRY_INTERVAL if (cache_slice and _flush_more) else CACHE_FLUSH_INTERVAL
	if _flush_timer >= flush_due:
		_flush_timer = 0.0
		_flush_cache_async()
		_trim_memory(cam_chunk)
		tp = _dh_prof("dh_flush", tp)



## A dh_* part of main_dh (Probing.on only): the time since `t0` added to `key`, the next part's start.
func _dh_prof(key: String, t0: int) -> int:
	if not Probing.on:
		return 0
	Probing.add(key, t0)
	return Time.get_ticks_usec()

func stats() -> Dictionary:
	var vis := 0
	var tris := 0
	var dirty_n := 0
	for k in _sections:
		var st: SectionState = _sections[k]
		if st.dirty:
			dirty_n += 1
		if st.node != null and st.node.visible:
			vis += 1
			tris += st.tri_count
	return {
		"enabled": enabled,
		"radius_chunks": radius_chunks,
		"quality": quality,
		"dropoff": dropoff,
		"sections": _sections.size(),
		"visible_sections": vis,
		"triangles": tris,
		"dirty": dirty_n,
		"building": _mesh_jobs.size(),
		"baking": _bake_jobs.size() + _bake_queue.size(),
		"loaded_masked": _loaded_chunks.size(),
		"cached_chunks": _mem_chunks.size(),
	}


func finish_all() -> void:
	if _pal_task >= 0:
		JobPool.let_go(_pal_task)
		_pal_task = -1
		_pal_job = null
	_pal_recheck.clear()
	_sched_list.clear()
	for entry in _mesh_jobs:
		var tid: int = int(entry[0])
		JobPool.let_go(tid)
	_mesh_jobs.clear()
	_ready_meshes.clear()
	for entry in _bake_jobs:
		var tid: int = int(entry[0])
		JobPool.let_go(tid)
	_bake_jobs.clear()
	_bake_queue.clear()
	_bake_queued.clear()
	_pending_bakes.clear()
	for k in _sections:
		var st: SectionState = _sections[k]
		st.building = false
		st.building_serial = -1
	_gc_pending = true  # sections no longer building may free retiring nodes
	if _cache != null:
		if _cache.has_method("wait_reads"):
			_cache.wait_reads()
		if _cache.has_method("wait_write"):
			_cache.wait_write()


# --- internals --------------------------------------------------------------------------------

func _configure_cache_from_palette() -> void:
	var ph := 1
	if _palette != null:
		var ph_v: Variant = _palette.get("proto_hash")
		if ph_v is int or ph_v is float:
			ph = int(ph_v)
	if _cache == null:
		_cache = LodCache.new()
	if _save_id != "" and _cache != null and _cache.has_method("configure"):
		_cache.configure(_save_id, _surface_index, ph)
		_cache_configured = true
		var tc := Time.get_ticks_usec() if Probing.on else 0
		if _cache.has_method("prune_disk_start"):
			_cache.prune_disk_start()
		elif _cache.has_method("prune_disk"):
			_cache.prune_disk()
		tc = _dh_prof("dh_cc_prune", tc)
		if _cache.has_method("region_revs"):
			var revs_v: Variant = _cache.region_revs()
			tc = _dh_prof("dh_cc_revs", tc)
			if revs_v is Dictionary:
				_cached_region_revs = (revs_v as Dictionary).duplicate()
				for r: Vector2i in _cached_region_revs:
					if int(_cached_region_revs[r]) < 0:
						_countless_regions[r] = false
				_mark_cached_regions_populated()
				tc = _dh_prof("dh_cc_mark", tc)


func _mark_cached_regions_populated() -> void:
	for r_v: Variant in _cached_region_revs:
		if not (r_v is Vector2i):
			continue
		var r := r_v as Vector2i
		var cx0 := r.x * LodCache.REGION
		var cy0 := r.y * LodCache.REGION
		for oy in [0, 4, 8, 12]:
			for ox in [0, 4, 8, 12]:
				_mark_populated(cx0 + ox, cy0 + oy)


func _on_cache_regions_loaded(regs: Array) -> void:
	if regs.is_empty():
		return
	for r_v: Variant in regs:
		if not (r_v is Vector2i):
			continue
		var r := r_v as Vector2i
		var x0 := r.x * LodCache.REGION
		var y0 := r.y * LodCache.REGION
		var x1 := x0 + LodCache.REGION
		var y1 := y0 + LodCache.REGION
		if _cache != null and _cache.has_method("get_chunk"):
			for cy in range(y0, y1):
				for cx in range(x0, x1):
					var c := Vector2i(cx, cy)
					if _mem_chunks.has(c):
						continue
					var ch: Variant = _cache.get_chunk(cx, cy)
					if ch != null:
						_mem_chunks[c] = ch
						_mark_populated(cx, cy)
		for l in 5:
			var sec := int(SECTION_CHUNKS[l])
			var sx0 := floori(float(x0) / float(sec))
			var sx1 := floori(float(x1 - 1) / float(sec))
			var sy0 := floori(float(y0) / float(sec))
			var sy1 := floori(float(y1 - 1) / float(sec))
			for sy in range(sy0, sy1 + 1):
				for sx in range(sx0, sx1 + 1):
					var key := Vector3i(l, sx, sy)
					if _sections.has(key):
						var st: SectionState = _sections[key]
						st.dirty = true
						st.has_data = true
						st.next_sub_msec = 0
						_has_dirty_sections = true
						_bump_serial(st)


func _is_cache_region_pending(c: Vector2i) -> bool:
	if not LodCache.async_io or _cache == null or not _cache_configured or _cached_region_revs.is_empty():
		return false
	if not _cache.has_method("is_region_loaded") or not _cache.has_method("request_region"):
		return false
	var r := LodCache.region_of(c.x, c.y)
	if not _cached_region_revs.has(r):
		return false
	if _cache.is_region_loaded(r.x, r.y):
		return false
	_cache.request_region(r.x, r.y)
	return not _cache.is_region_loaded(r.x, r.y)


func _section_has_pending_cache_reads(st: SectionState) -> bool:
	if not LodCache.async_io or _cache == null or not _cache_configured or _cached_region_revs.is_empty():
		return false
	if not _cache.has_method("is_region_loaded") or not _cache.has_method("request_region"):
		return false
	# (The chunks beside it that its shores depend on too: without them a strip on its edge would be lost for good.)
	var margin := _shore_margin(st.cell_tiles)
	var cx0 := st.sx * st.sec_chunks - margin
	var cy0 := st.sy * st.sec_chunks - margin
	var cx1 := cx0 + st.sec_chunks - 1 + margin * 2
	var cy1 := cy0 + st.sec_chunks - 1 + margin * 2
	var r0 := LodCache.region_of(cx0, cy0)
	var r1 := LodCache.region_of(cx1, cy1)
	var pending := false
	for ry in range(r0.y, r1.y + 1):
		for rx in range(r0.x, r1.x + 1):
			var r := Vector2i(rx, ry)
			if not _cached_region_revs.has(r):
				continue
			if not _cache.is_region_loaded(rx, ry):
				_cache.request_region(rx, ry)
				if not _cache.is_region_loaded(rx, ry):
					pending = true
	return pending


func _flush_cache() -> void:
	if _cache != null and _cache.has_method("flush_dirty"):
		_cache.flush_dirty()


func _flush_cache_async() -> void:
	if _cache == null:
		_flush_more = false
		return
	if _cache.has_method("flush_dirty_async"):
		_cache.flush_dirty_async()
		_flush_more = cache_slice and _cache.has_method("has_pending_flush") and bool(_cache.has_pending_flush())
	elif _cache.has_method("flush_dirty"):
		_cache.flush_dirty()
		_flush_more = false


## The cache's limit (lod_cache.gd trim): the chunks of the regions it lets go leave here too. Their regions count
## as cached from now on, so they are read from disk again before anything is asked of the game.
func _trim_memory(center: Vector2i) -> void:
	if _cache == null or not _cache_configured or not _cache.has_method("trim"):
		return
	for r: Vector2i in _cache.trim(center, radius_chunks + LodCache.REGION):
		_cached_region_revs[r] = maxi(0, int(_known_region_revs.get(r, _cached_region_revs.get(r, 0))))
		for cy in range(r.y * LodCache.REGION, (r.y + 1) * LodCache.REGION):
			for cx in range(r.x * LodCache.REGION, (r.x + 1) * LodCache.REGION):
				var c := Vector2i(cx, cy)
				_mem_chunks.erase(c)
				_baked_sig.erase(c)
				_baked_shores.erase(c)


func _queue_invalidation(rx: int, ry: int, new_rev: int) -> void:
	for entry_v: Variant in _pending_invalidations:
		var entry := entry_v as Array
		if int(entry[0]) == rx and int(entry[1]) == ry:
			entry[2] = new_rev
			return
	_pending_invalidations.append([rx, ry, new_rev])


func _drain_pending_invalidations() -> void:
	if _pending_invalidations.is_empty():
		return
	var item: Array = _pending_invalidations.pop_front()
	_invalidate_region(int(item[0]), int(item[1]), int(item[2]))


func _invalidate_region(rx: int, ry: int, new_rev: int) -> void:
	var r := Vector2i(rx, ry)
	_cached_region_revs[r] = new_rev
	var x0 := rx * LodCache.REGION
	var y0 := ry * LodCache.REGION
	var x1 := x0 + LodCache.REGION
	var y1 := y0 + LodCache.REGION
	var reg_ready: bool = _cache != null and ((not LodCache.async_io) or not _cache.has_method("is_region_loaded") or bool(_cache.is_region_loaded(rx, ry)))
	for cy in range(y0, y1):
		for cx in range(x0, x1):
			var c := Vector2i(cx, cy)
			if not _mem_chunks.has(c) and reg_ready and _cache.has_method("get_chunk"):
				var cached_ch: Variant = _cache.get_chunk(cx, cy)
				if cached_ch != null:
					_mem_chunks[c] = cached_ch
			if _mem_chunks.has(c):
				_stale_chunks[c] = true
			if cache_slice:
				_requested_chunks.erase(c)
				_missing_chunks.erase(c)
				_in_flight.erase(c)
				_baked_sig.erase(c)
		if _charted_known:
			_note_off_chart(cy, x0, x1)
	if _cache != null and _cache.has_method("invalidate_region"):
		_cache.invalidate_region(rx, ry, new_rev)
	if not cache_slice:
		for d: Dictionary in [_requested_chunks, _missing_chunks, _in_flight, _baked_sig]:
			for c_v: Variant in d.keys():
				if c_v is Vector2i:
					var c := c_v as Vector2i
					if c.x >= x0 and c.x < x1 and c.y >= y0 and c.y < y1:
						d.erase(c)
	_rescan_sections(x0, y0, x1, y1)


## The sections over chunks x0..x1-1, y0..y1-1 look again for what to ask for.
func _rescan_sections(x0: int, y0: int, x1: int, y1: int) -> void:
	for l in 5:
		var sec := int(SECTION_CHUNKS[l])
		var sx0 := floori(float(x0) / float(sec))
		var sx1 := floori(float(x1 - 1) / float(sec))
		var sy0 := floori(float(y0) / float(sec))
		var sy1 := floori(float(y1 - 1) / float(sec))
		for sy in range(sy0, sy1 + 1):
			for sx in range(sx0, sx1 + 1):
				var key := Vector3i(l, sx, sy)
				if _sections.has(key):
					var st: SectionState = _sections[key]
					st.complete = false
					st.scan_row = 0
					st.next_sub_msec = 0


## The nearest region of _first_counts: its held chunks are out of date, as many rows as this round has chunks left for.
func _take_first_counts(cam_pos: Vector3) -> void:
	var reg := LodCache.REGION
	var cam_reg := Vector2(cam_pos.x, cam_pos.z) / float(CHUNK * reg) - Vector2(0.5, 0.5)
	var r := Vector2i.ZERO
	var best := INF
	for q: Vector2i in _first_counts:
		var d := cam_reg.distance_squared_to(Vector2(q))
		if d < best:
			best = d
			r = q
	var x0 := r.x * reg
	for row in range(int(_first_counts[r]), reg):
		var cy := r.y * reg + row
		var held: Array[Vector2i] = []
		for cx in range(x0, x0 + reg):
			var c := Vector2i(cx, cy)
			if _mem_chunks.has(c):
				held.append(c)
		if held.size() > _off_chart_left:
			_first_counts[r] = row
			return
		for c in held:
			_stale_chunks[c] = true
			_requested_chunks.erase(c)
			_baked_sig.erase(c)
			# (Loaded ones are not asked for now, those off the chart are counted when _ask_off_chart asks.)
			_off_chart_left -= int(not _loaded_chunks.has(c) and is_charted(c))
		_note_off_chart(cy, x0, x0 + reg)
		_rescan_sections(x0, cy, x0 + reg, cy + 1)
	_first_counts.erase(r)


## Row `cy`'s stale chunks x0..x1-1 that our copy of the chart lacks go to _off_chart.
func _note_off_chart(cy: int, x0: int, x1: int) -> void:
	var gaps := PackedInt32Array([x0, x1])
	var row: Variant = _charted_rows.get(cy)
	if row != null:
		gaps = runs_subtract(x0, x1, row as PackedInt32Array)
	for i in range(0, gaps.size(), 2):
		for cx in range(gaps[i], gaps[i + 1]):
			var c := Vector2i(cx, cy)
			if _stale_chunks.has(c) and not is_charted(c):
				_off_chart[c] = true


func _build_palette(protos: Object, model_bakes: Dictionary) -> void:
	if protos == null:
		return
	# Duck-typed palette object passed directly in tests or callers.
	if protos.get("tile_colors") != null and protos.get("ent_top_colors") != null:
		_palette = protos
		return
	_palette = LodData.LodPalette.build(protos, model_bakes)
	_pal_tex_gen = TerrainTextures.generation
	_pal_bakes_n = model_bakes.size()


func _base_res_for_quality() -> int:
	var q_key := quality if QUALITY_CELL_TILES.has(quality) else "medium"
	var list: Array = QUALITY_CELL_TILES[q_key]
	return clampi(int(list[0]), 2, 32)


func set_pollution_far(tex: Texture2D, rect: Vector4, ver: int = -1) -> void:
	if ver >= 0 and ver == _far_pol_ver and tex == _far_pol_tex and rect == _far_pol_rect:
		return
	_far_pol_tex = tex
	_far_pol_rect = rect
	_far_pol_ver = ver
	_apply_pollution_far()


func _apply_pollution_far() -> void:
	if _solid_mat == null:
		return
	for m: ShaderMaterial in [_solid_mat, _solid_masked_mat, _water_mat, _water_masked_mat]:
		if m != null:
			m.set_shader_parameter(&"lod_far_pollution", _far_pol_tex)
			m.set_shader_parameter(&"lod_far_pollution_rect", _far_pol_rect)


func _ensure_materials() -> void:
	if _mask_image == null:
		_mask_image = Image.create(MASK_SIZE, MASK_SIZE, false, Image.FORMAT_R8)
		_mask_image.fill(Color.BLACK)
		_mask_texture = ImageTexture.create_from_image(_mask_image.duplicate() as Image)

	if _solid_mat == null:
		_solid_mat = ShaderMaterial.new()
		_solid_mat.shader = SolidShader
		_mat_params_dirty = true
	if _solid_masked_mat == null:
		_solid_masked_mat = ShaderMaterial.new()
		_solid_masked_mat.shader = SolidMaskedShader
		_solid_masked_mat.set_shader_parameter(&"loaded_mask", _mask_texture)
		_solid_masked_mat.set_shader_parameter(&"mask_size", float(MASK_SIZE))
		_solid_masked_mat.set_shader_parameter(&"mask_origin_chunk", Vector2(_mask_origin))
		_mask_origin_sent = Vector2i(0x7fffffff, 0)
		_mat_params_dirty = true
	if _water_mat == null:
		_water_mat = ShaderMaterial.new()
		_water_mat.shader = WaterShader
		_water_mat.set_shader_parameter(&"water_old", TerrainTextures.water_look_old())
		_mat_params_dirty = true
	if _water_masked_mat == null:
		_water_masked_mat = ShaderMaterial.new()
		_water_masked_mat.shader = WaterMaskedShader
		_water_masked_mat.set_shader_parameter(&"water_old", TerrainTextures.water_look_old())
		_water_masked_mat.set_shader_parameter(&"loaded_mask", _mask_texture)
		_water_masked_mat.set_shader_parameter(&"mask_size", float(MASK_SIZE))
		_water_masked_mat.set_shader_parameter(&"mask_origin_chunk", Vector2(_mask_origin))
		_mask_origin_sent = Vector2i(0x7fffffff, 0)
		_mat_params_dirty = true
	_apply_pollution_far()


func _sync_water_tint() -> void:
	var wm := Visuals.water_material()
	if wm == null:
		return
	var st: Variant = wm.get_shader_parameter(&"sky_tint")
	if st is Color:
		_sky_tint = st


func _apply_material_params() -> void:
	if _solid_mat == null:
		return
	if (not _mat_params_dirty
			and _horizon_color == _sent_horizon_color
			and _night_level == _sent_night_level
			and radius_chunks == _sent_radius_chunks
			and glow_enabled == _sent_glow_enabled
			and _is_space == _sent_is_space
			and _sky_tint == _sent_sky_tint):
		return
	_mat_params_dirty = false
	_sent_horizon_color = _horizon_color
	_sent_night_level = _night_level
	_sent_radius_chunks = radius_chunks
	_sent_glow_enabled = glow_enabled
	_sent_is_space = _is_space
	_sent_sky_tint = _sky_tint

	var fade_end := maxf(float(radius_chunks) * float(CHUNK), 256.0)
	var fade_start := minf(fade_end * 0.72, fade_end - 64.0)
	fade_start = maxf(fade_start, 64.0)
	var eff_glow := 1.0 if glow_enabled else 0.0
	var space_f := 1.0 if _is_space else 0.0

	for m: ShaderMaterial in [_solid_mat, _solid_masked_mat]:
		m.set_shader_parameter(&"horizon_color", _horizon_color)
		m.set_shader_parameter(&"fade_start", fade_start)
		m.set_shader_parameter(&"fade_end", fade_end)
		m.set_shader_parameter(&"night_level", _night_level)
		m.set_shader_parameter(&"glow_strength", eff_glow)
		m.set_shader_parameter(&"is_space", space_f)

	for m: ShaderMaterial in [_water_mat, _water_masked_mat]:
		m.set_shader_parameter(&"horizon_color", _horizon_color)
		m.set_shader_parameter(&"fade_start", fade_start)
		m.set_shader_parameter(&"fade_end", fade_end)
		m.set_shader_parameter(&"night_level", _night_level)
		m.set_shader_parameter(&"is_space", space_f)
		m.set_shader_parameter(&"sky_tint", _sky_tint)


func _update_mask(cam_chunk: Vector2i, dt: float = 0.0) -> void:
	var mid := _mask_origin + Vector2i(MASK_SIZE / 2, MASK_SIZE / 2)
	var recentered := false
	if not _mask_centered or absi(cam_chunk.x - mid.x) >= MASK_RECENTER or absi(cam_chunk.y - mid.y) >= MASK_RECENTER:
		_mask_origin = cam_chunk - Vector2i(MASK_SIZE / 2, MASK_SIZE / 2)
		_mask_centered = true
		_mask_dirty = true
		recentered = true
	if not _mask_dirty:
		return
	_mask_upload_timer += dt
	if not recentered and not _mask_force_upload and not _mask_levels.is_empty() and _mask_upload_timer < MASK_UPDATE_INTERVAL:
		return
	_mask_dirty = false
	_mask_force_upload = false
	_mask_upload_timer = 0.0
	var bytes: PackedByteArray = _nat().call("fill_mask_bytes", _mask_origin, MASK_SIZE, _loaded_chunks, _mask_levels)
	if bytes.size() != MASK_SIZE * MASK_SIZE:
		return
	# Fresh Image per upload so a separate render thread never reads an Image mutated in place.
	var img := Image.create_from_data(MASK_SIZE, MASK_SIZE, false, Image.FORMAT_R8, bytes)
	if img == null or img.is_empty():
		return
	_mask_image = img
	_mask_texture.update(img)
	if _mask_origin != _mask_origin_sent:
		_mask_origin_sent = _mask_origin
		var origin_v := Vector2(_mask_origin)
		for m: ShaderMaterial in [_solid_masked_mat, _water_masked_mat]:
			m.set_shader_parameter(&"mask_origin_chunk", origin_v)
			m.set_shader_parameter(&"mask_size", float(MASK_SIZE))


func _poll_bake_jobs() -> void:
	for i in range(_bake_jobs.size() - 1, -1, -1):
		var entry: Array = _bake_jobs[i]
		var tid: int = int(entry[0])
		if not JobPool.task_done(tid, "dh"):
			continue
		JobPool.task_finish(tid, "dh")
		_bake_jobs.remove_at(i)
		var job: BakeJob = entry[1]
		if job.gen == _surface_gen:
			_pending_bakes.erase(Vector2i(job.cx, job.cy))
			if job.result != null and not _is_known(job.result as LodData.LodChunk):
				set_chunk(job.result)
				var r := LodCache.region_of(job.cx, job.cy)
				if not _known_region_revs.has(r) and not _cached_region_revs.has(r):
					_uncounted_regions[r] = true


## Whether a baked chunk says just what the one in hand does: then nothing is written and no section made again.
func _is_known(ch: LodData.LodChunk) -> bool:
	var c := Vector2i(ch.cx, ch.cy)
	var known: Variant = _mem_chunks.get(c)
	if not known is LodData.LodChunk or _stale_chunks.has(c):
		return false
	var k: LodData.LodChunk = known
	return k.rev == ch.rev and k.res == ch.res and k.tiles == ch.tiles and k.protos == ch.protos and k.flags == ch.flags


func _bump_serial(st: SectionState) -> void:
	st.serial = _next_serial
	_next_serial += 1


func sync_pending() -> bool:
	return _sync_upd_at < _sync_pending_upd.size() or _sync_add_at < _sync_pending_add.size() or _sync_rem_at < _sync_pending_rem.size()


func _clear_pending_sync() -> void:
	_sync_pending_upd.clear()
	_sync_pending_add.clear()
	_sync_pending_rem.clear()
	_sync_upd_at = 0
	_sync_add_at = 0
	_sync_rem_at = 0


func _apply_sync_upd(u: Array) -> void:
	var st: SectionState = u[0]
	st.cell_tiles = float(u[1])
	st.grid_n = int(u[2])
	st.detail_tier = int(u[3])
	st.dirty = true
	_has_dirty_sections = true
	st.complete = false
	st.scan_row = 0
	st.needs_missing_scan = true
	st.next_sub_msec = 0
	_bump_serial(st)


func _apply_sync_add(a: Array) -> void:
	var st := SectionState.new()
	var k: Vector3i = a[0]
	st.key = k
	st.level = int(a[1])
	st.sx = int(a[2])
	st.sy = int(a[3])
	st.sec_chunks = int(a[4])
	st.cell_tiles = float(a[5])
	st.grid_n = int(a[6])
	st.detail_tier = int(a[7])
	st.dirty = true
	_has_dirty_sections = true
	st.has_data = bool(a[8]) or _populated_sections.has(k)
	_bump_serial(st)
	_sections[k] = st


func _apply_sync_rem(r: Array) -> void:
	var k: Vector3i = r[0]
	var st: SectionState = r[1]
	_bump_serial(st)
	if st.node != null and is_instance_valid(st.node):
		st.node.position.y = -0.02
		st.node.visible = true
		_retire_add({
			"node": st.node,
			"rect": Rect2i(st.sx * st.sec_chunks, st.sy * st.sec_chunks, st.sec_chunks, st.sec_chunks),
			"level": st.level,
			"chunk_mask": st.built_chunk_mask,
			"key": st.key,
		})
		st.node = null
	_sections.erase(k)


func _drain_pending_sync(budget_usec: int) -> void:
	if not sync_pending():
		return
	var t0 := Time.get_ticks_usec()
	var done := 0
	while _sync_upd_at < _sync_pending_upd.size():
		_apply_sync_upd(_sync_pending_upd[_sync_upd_at] as Array)
		_sync_upd_at += 1
		done += 1
		if budget_usec >= 0 and (done & 15) == 0 and Time.get_ticks_usec() - t0 >= budget_usec:
			break
	if _sync_upd_at >= _sync_pending_upd.size():
		while _sync_add_at < _sync_pending_add.size():
			_apply_sync_add(_sync_pending_add[_sync_add_at] as Array)
			_sync_add_at += 1
			done += 1
			if budget_usec >= 0 and (done & 15) == 0 and Time.get_ticks_usec() - t0 >= budget_usec:
				break
	if _sync_upd_at >= _sync_pending_upd.size() and _sync_add_at >= _sync_pending_add.size():
		while _sync_rem_at < _sync_pending_rem.size():
			_apply_sync_rem(_sync_pending_rem[_sync_rem_at] as Array)
			_sync_rem_at += 1
			done += 1
			if budget_usec >= 0 and (done & 15) == 0 and Time.get_ticks_usec() - t0 >= budget_usec:
				break
	if not sync_pending():
		_clear_pending_sync()
	if done > 0:
		_lod0_vis_dirty = true
		_vis_full = true
		_has_dirty_sections = true
		_gc_pending = true
		if not sync_pending():
			_gc_retiring()


func _sync_sections(cam_chunk: Vector2i, sliced := false) -> void:
	var eff_inner := clampi(inner_chunks, 0, MASK_SIZE / 2 - 4)
	if (_layout_radius == radius_chunks and _layout_inner == eff_inner
			and _layout_quality == quality and _layout_dropoff == dropoff
			and _layout_detail_lod == detail_lod_enabled and _layout_center.x != 0x7fffffff):
		if maxi(absi(cam_chunk.x - _layout_center.x), absi(cam_chunk.y - _layout_center.y)) < LAYOUT_HYSTERESIS:
			return
	if sync_pending():
		_drain_pending_sync(-1)
	_layout_center = cam_chunk
	_layout_radius = radius_chunks
	_layout_inner = eff_inner
	_layout_quality = quality
	_layout_dropoff = dropoff
	_layout_detail_lod = detail_lod_enabled

	var t_sw := Time.get_ticks_usec() if Probing.on and Probing.stamps_on else 0
	var diff: Array = _nat().call("sync_sections_diff", cam_chunk, radius_chunks, eff_inner, quality, dropoff,
		detail_lod_enabled, _sections, _populated_sections)
	var to_add: Array = diff[0]
	var to_upd: Array = diff[1]
	var to_rem: Array = diff[2]
	if sliced:
		_sync_pending_upd = to_upd
		_sync_pending_add = to_add
		_sync_pending_rem = to_rem
		_sync_upd_at = 0
		_sync_add_at = 0
		_sync_rem_at = 0
		return
	for u: Array in to_upd:
		_apply_sync_upd(u)
	for a: Array in to_add:
		_apply_sync_add(a)
	for r: Array in to_rem:
		_apply_sync_rem(r)
	_lod0_vis_dirty = true
	_vis_full = true
	_has_dirty_sections = true
	_gc_pending = true
	_gc_retiring()
	if t_sw > 0:
		var sw_count := to_upd.size() + to_add.size() + to_rem.size()
		if sw_count > 0:
			Probing.stamp_count("dh_level_sw", sw_count)
			Probing.stamp_add("dh_level_sw", t_sw)


func _retire_add(entry: Dictionary) -> void:
	_retiring.append(entry)
	var k: Vector3i = entry["key"]
	var lst: Variant = _retire_by_key.get(k)
	if lst == null:
		_retire_by_key[k] = [entry]
	else:
		(lst as Array).append(entry)


func _retire_remove_at(i: int) -> void:
	var entry: Dictionary = _retiring[i]
	_retiring.remove_at(i)
	var k: Variant = entry.get("key")
	var lst: Variant = _retire_by_key.get(k)
	if lst == null:
		return
	var arr := lst as Array
	for j in arr.size():
		if is_same(arr[j], entry):
			arr.remove_at(j)
			break
	if arr.is_empty():
		_retire_by_key.erase(k)


## Whether section `st` keeps a retiring node over it alive: no mesh of its own yet but data that will build one.
static func _section_blocks(st: SectionState) -> bool:
	if st.node != null and is_instance_valid(st.node):
		return false
	if not st.has_data:
		return false
	if st.built_empty and not st.dirty and not st.building:
		return false
	return true


## The old scan (--dh-retire-index=off): every section's rect tested against the retiree's.
func _retiree_ready_scan(rect: Rect2i) -> bool:
	return bool(_nat().call("retiree_ready_scan", rect, _sections))


## The indexed lookup: the sections over `entry`'s rect at each level by key, the last blocker first.
func _retiree_ready_indexed(entry: Dictionary) -> bool:
	return bool(_nat().call("retiree_ready_indexed", entry, _sections))


func _gc_retiring() -> void:
	if retire_index:
		# Only a section built, removed or stopped building can free one (_gc_pending set there).
		if not _gc_pending:
			return
		_gc_pending = false
	for i in range(_retiring.size() - 1, -1, -1):
		var entry: Dictionary = _retiring[i]
		var node: Variant = entry.get("node")
		if node == null or not is_instance_valid(node):
			_retire_remove_at(i)
			continue
		var ready := _retiree_ready_indexed(entry) if retire_index else _retiree_ready_scan(entry["rect"])
		if ready:
			FreeLater.node(node as MeshInstance3D)
			_retire_remove_at(i)


func _update_lod0_visibility() -> void:
	if not _lod0_vis_dirty:
		return
	_lod0_vis_dirty = false
	var was_inc := vis_incremental and not _vis_full and not _vis_keys.is_empty()
	_nat().call("lod0_visibility_scan", _sections, _loaded_chunks, _mask_levels,
		_vis_keys.keys() if was_inc else [], vis_incremental, _vis_full)
	_vis_keys.clear()
	if not was_inc:
		_vis_full = false


## A level-0 section's node hidden while all its chunks are loaded and done fading in.
func _set_lod0_visible(st: SectionState) -> void:
	var cx0 := st.sx * st.sec_chunks
	var cy0 := st.sy * st.sec_chunks
	var all_loaded := true
	for dy in st.sec_chunks:
		for dx in st.sec_chunks:
			var cc := Vector2i(cx0 + dx, cy0 + dy)
			if not _loaded_chunks.has(cc) or float(_mask_levels.get(cc, 1.0)) < 0.999:
				all_loaded = false
				break
		if not all_loaded:
			break
	st.node.visible = not all_loaded


func _find_urgent_ready_mesh_idx() -> int:
	if _handoff_urgent.is_empty():
		return -1
	for idx in _ready_meshes.size():
		var job: LodMesher = _ready_meshes[idx]
		var st: SectionState = _sections.get(job.key)
		if st != null and st.level == 0 and job.serial == st.serial:
			var cx0 := st.sx * st.sec_chunks
			var cy0 := st.sy * st.sec_chunks
			for uc: Vector2i in _handoff_urgent:
				if uc.x >= cx0 and uc.x < cx0 + st.sec_chunks and uc.y >= cy0 and uc.y < cy0 + st.sec_chunks:
					return idx
	return -1


func _section_has_active_worker(key: Vector3i, owner_serial: int = -1) -> bool:
	for entry: Array in _mesh_jobs:
		var j: LodMesher = entry[1]
		if j == null or j.key != key:
			continue
		if owner_serial < 0 or j.serial == owner_serial:
			return true
	return false


func _release_building_if_owner(st: SectionState, job_serial: int) -> bool:
	if not st.building:
		return false
	if st.building_serial >= 0 and st.building_serial != job_serial:
		return false
	if _section_has_active_worker(st.key, st.building_serial):
		return false
	st.building = false
	st.building_serial = -1
	return true


## An obsolete job's mesh still worth drawing until its replacement: the section shows none, and nothing newer was built.
func _is_first_mesh(st: SectionState, job: LodMesher) -> bool:
	return (st.node == null or not is_instance_valid(st.node)) and job.tri_count > 0 and job.serial > st.built_serial


## A finished job replaces the older ones of its section still waiting for budget.
func _drop_superseded_ready(job: LodMesher) -> void:
	for i in range(_ready_meshes.size() - 1, -1, -1):
		var old: LodMesher = _ready_meshes[i]
		if old.key == job.key and old.serial < job.serial:
			_ready_meshes.remove_at(i)


func _retire_blocked_obsolete_ready_meshes() -> void:
	for i in range(_ready_meshes.size() - 1, -1, -1):
		var job: LodMesher = _ready_meshes[i]
		if not _sections.has(job.key):
			_ready_meshes.remove_at(i)
			continue
		var st: SectionState = _sections[job.key]
		if job.serial == st.serial:
			continue
		# Only retire obsolete jobs that are blocking a dirty rebuild; leave non-building stale jobs intact
		# for ordinary budget handling and never clear a newer owner's building flag.
		if st.dirty and st.building and (st.building_serial < 0 or st.building_serial == job.serial) and not _section_has_active_worker(st.key, st.building_serial):
			if not _is_first_mesh(st, job):  # (else kept: drawn at the next budget, unless the rebuild is done first)
				_ready_meshes.remove_at(i)
			_release_building_if_owner(st, job.serial)
			_has_dirty_sections = true
			_gc_pending = true


## `run_gc` false: the caller frees retired nodes itself (update(), timed apart as dh_gc).
func _poll_and_install_meshes(run_gc := true) -> void:
	for i in range(_mesh_jobs.size() - 1, -1, -1):
		var entry: Array = _mesh_jobs[i]
		var tid: int = int(entry[0])
		if JobPool.task_done(tid, "dh"):
			JobPool.task_finish(tid, "dh")
			_mesh_jobs.remove_at(i)
			_drop_superseded_ready(entry[1])
			_ready_meshes.append(entry[1])
			_note_sampled_grid(entry[1])

	if _ready_meshes.is_empty():
		_budget_waiting(&"lod_install", 0)
		if run_gc:
			_gc_retiring()
		return

	var budget_usec := _budget_grant(&"lod_install")
	var t0 := Time.get_ticks_usec()
	if spike_slice and is_inside_tree() and budget_usec <= 0:
		_retire_blocked_obsolete_ready_meshes()
		var urgent_idx := _find_urgent_ready_mesh_idx()
		if urgent_idx >= 0:
			var ujob: LodMesher = _ready_meshes[urgent_idx]
			_ready_meshes.remove_at(urgent_idx)
			var ust: SectionState = _sections[ujob.key]
			_release_building_if_owner(ust, ujob.serial)
			if ust.dirty:
				_has_dirty_sections = true
			var uti := Time.get_ticks_usec()
			_install_section_mesh(ust, ujob)
			FrameBudget.note_item(&"lod_install", Time.get_ticks_usec() - uti)
			_gc_pending = true
		if run_gc:
			_gc_retiring()
		_budget_spent(&"lod_install", Time.get_ticks_usec() - t0, _ready_meshes.size())
		return
	var installed := 0
	for idx in _ready_meshes.size():
		if idx > 0 and Time.get_ticks_usec() - t0 >= budget_usec:
			break
		# (And not one more than fits: an install's typical cost counted before it, FrameBudget.item_est, --budget-predict.)
		if not FrameBudget.fits(t0, budget_usec, idx, FrameBudget.item_est(&"lod_install")):
			break
		var job: LodMesher = _ready_meshes[idx]
		installed += 1
		if not _sections.has(job.key):
			continue
		var st: SectionState = _sections[job.key]
		_release_building_if_owner(st, job.serial)
		if st.dirty:
			_has_dirty_sections = true
		var ti := Time.get_ticks_usec()
		if job.serial != st.serial:
			if _is_first_mesh(st, job):
				_install_section_mesh(st, job)
				FrameBudget.note_item(&"lod_install", Time.get_ticks_usec() - ti)
			continue
		_install_section_mesh(st, job)
		FrameBudget.note_item(&"lod_install", Time.get_ticks_usec() - ti)

	if installed > 0:
		_ready_meshes = _ready_meshes.slice(installed)
		_gc_pending = true  # a section built (or stopped building) may free a retiring node over it

	if run_gc:
		_gc_retiring()
	var spent_usec := Time.get_ticks_usec() - t0
	_budget_spent(&"lod_install", spent_usec, _ready_meshes.size())


func _install_section_mesh(st: SectionState, job: LodMesher) -> void:
	st.built_serial = job.serial
	if job.tri_count > 0:
		job.finish_mesh()
	if job.mesh == null or job.tri_count <= 0:
		st.built_empty = true
		st.built_chunk_mask = job.chunk_mask
		if not st.has_data:
			if st.node != null and is_instance_valid(st.node):
				FreeLater.node(st.node)
			st.node = null
			st.tri_count = 0
		return
	st.built_empty = false
	st.built_chunk_mask = job.chunk_mask

	var solid_m: Material = _solid_masked_mat if st.level == 0 else _solid_mat
	var water_m: Material = _water_masked_mat if st.level == 0 else _water_mat
	if job.solid_surface >= 0:
		job.mesh.surface_set_material(job.solid_surface, solid_m)
	if job.water_surface >= 0:
		job.mesh.surface_set_material(job.water_surface, water_m)

	if st.node == null or not is_instance_valid(st.node):
		var mi := MeshInstance3D.new()
		mi.name = "LOD_%d_%d_%d" % [st.level, st.sx, st.sy]
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		mi.position = Vector3(job.section_origin.x, 0.0, job.section_origin.y)
		add_child(mi)
		st.node = mi

	st.node.mesh = job.mesh
	st.tri_count = job.tri_count
	if spike_slice:
		GroundHeight.hold_mesh(st.node, job.aabb, 0)
	else:
		GroundHeight.hold_mesh(st.node)
	_lod0_vis_dirty = true
	if st.level == 0:
		_vis_keys[st.key] = true  # (a new node of a higher level is visible, as the full pass leaves it)


func _schedule_section_builds(cam_pos: Vector3, frustum: Array[Plane]) -> void:
	if not _has_dirty_sections or _palette == null or _mesh_jobs.size() >= MAX_BUILD_JOBS:
		return
	var candidates: Array = []
	var now_ms := Time.get_ticks_msec()
	if not palette_old:
		# The last sorted list, while it lasts: a full scan and sort at most every SCHED_RESORT_MSEC.
		while not _sched_list.is_empty():
			var head: SectionState = _sched_list[0]
			if head.dirty and head.has_data and not head.building and _sections.get(head.key) == head:
				break
			_sched_list.pop_front()
		if not _sched_list.is_empty() and now_ms - _sched_msec < SCHED_RESORT_MSEC and _handoff_urgent.size() == _sched_urgent_n:
			_dispatch_sections(_sched_list)
			return
	var scan: Array = _nat().call("schedule_scan", _sections, cam_pos, frustum, _handoff_urgent)
	candidates = scan[0]
	var any_building_dirty := bool(scan[1])

	if candidates.is_empty():
		if not any_building_dirty:
			_has_dirty_sections = false
		return

	if not palette_old:
		_sched_list = candidates
		_sched_msec = now_ms
		_sched_urgent_n = _handoff_urgent.size()
	_dispatch_sections(candidates)


## Mesh jobs for the first sections of `candidates` (best first) that may be built now.
func _dispatch_sections(candidates: Array) -> void:
	var dispatched := 0
	var t_sched := Time.get_ticks_usec()
	for st: SectionState in candidates:
		if _mesh_jobs.size() >= MAX_BUILD_JOBS or dispatched >= MAX_DISPATCH_PER_FRAME:
			break
		if dispatched > 0 and Time.get_ticks_usec() - t_sched >= SCHEDULE_BUDGET_USEC:
			break
		if not st.dirty or not st.has_data or st.building or _sections.get(st.key) != st:
			continue  # built meanwhile, or replaced since the list was sorted
		if st.settle_until > 0 and _settles(st):
			continue
		if _section_has_pending_cache_reads(st):
			continue
		var job := LodMesher.new()
		job.key = st.key
		job.serial = st.serial
		var span := float(st.sec_chunks * CHUNK)
		job.section_origin = Vector2(float(st.sx) * span, float(st.sy) * span)
		job.grid_n = st.grid_n
		job.cell_tiles = st.cell_tiles
		if sample_worker:
			_gather_section_rows(st, job)
		else:
			var grid := _sample_section_grid(st)
			job.tiles = grid[0]
			job.protos = grid[1]
			job.flags = grid[2]
			job.chunk_mask = int(grid[3])
		job.palette = _palette
		job.detail_tier = st.detail_tier if detail_lod_enabled else LodMesher.DETAIL_FULL
		job.max_quad_tiles = maxf(GroundHeight.tile_step() * 4.0, 4.0) if GroundHeight.is_on() else INF
		job.apart = buildings_apart and st.level == 0

		st.dirty = false
		st.building = true
		st.building_serial = job.serial
		st.grid_tiles = job.tiles
		st.grid_protos = job.protos
		st.grid_pending = sample_worker
		st.grid_pal = _palette
		var cb := Callable(job, "run")
		var tid := JobPool.task(cb, JobPool.FAR, "DH section mesh", job, "dh")
		_mesh_jobs.append([tid, job])
		dispatched += 1


## Whether a section with a picture still waits for finer chunks that are asked for and not there yet: for its own at
## level 0 (sixteen), at the coarser levels while any is on its way (theirs are hundreds: not looked through each frame).
func _settles(st: SectionState) -> bool:
	if st.node == null or _in_flight.is_empty() or Time.get_ticks_msec() >= st.settle_until:
		return false
	if st.level > 0:
		return true
	for y in st.sec_chunks:
		for x in st.sec_chunks:
			if _in_flight.has(Vector2i(st.sx * st.sec_chunks + x, st.sy * st.sec_chunks + y)):
				return true
	return false


func _gather_src(st: SectionState) -> Array:
	var side := st.sec_chunks
	if st.cell_tiles > float(CHUNK):
		side = maxi(side, st.grid_n * maxi(1, roundi(st.cell_tiles / float(CHUNK))))
	var nat := _nat()
	if _old_library:
		return nat.call("gather_section_src", _mem_chunks, _cache, st.sx * st.sec_chunks, st.sy * st.sec_chunks, side)
	return nat.call("gather_section_src", _mem_chunks, _cache, st.sx * st.sec_chunks, st.sy * st.sec_chunks, side, _shore_margin(st.cell_tiles))


## How many chunks round a section its cells' shores depend on: none where the cells are the chunks' own (their shores
## are kept already), else the cell beside its edge. That is enough though a strip may be three finer cells wider than a
## cell: one as wide as that fills more than half of some cell and needs no help, and of a narrower one that does, what
## lies past the edge ends within that cell (worked out for 32 and 64 tiles, where the margin is just one cell).
func _shore_margin(cell_tiles: float) -> int:
	if not _keeps_shores() or cell_tiles <= float(_base_res_for_quality()):
		return 0
	return maxi(1, roundi(cell_tiles / float(CHUNK)))


## (--dh-sample-worker) The section's chunk rows for its job to sample on the worker (LodMesher.sample_grid):
## the same chunks _sample_section_grid reads (_get_chunk, main-thread state), their arrays taken here and
## shared by reference, not copied: safe only because a stored LodChunk is never edited in place (lod_data.gd
## builds new ones), so the main thread may replace a chunk but must never write into one the worker reads.
func _gather_section_rows(st: SectionState, job: LodMesher) -> void:
	var g := _gather_src(st)
	var src: Array = g[0]
	var side := int(g[1])
	var any := bool(g[2])
	job.sample_side = side
	job.sample_sec_chunks = st.sec_chunks
	job.sample_level = st.level
	job.sample_margin = _shore_margin(st.cell_tiles)
	job.sample_shores = _keeps_shores()
	if any:
		LodMesher._native()
		job.sample_src = src
	else:
		# No chunk: the empty grid sample_grid would make, without a worker pass.
		var grid := LodMesher.sample_grid(st.grid_n, st.sec_chunks, st.cell_tiles, st.level, PackedByteArray(), [], 0)
		job.tiles = grid[0]
		job.protos = grid[1]
		job.flags = grid[2]
		job.chunk_mask = int(grid[3])


## (--dh-sample-worker) A finished job's grid becomes its section's last-built grid (palette rechecks).
func _note_sampled_grid(job: LodMesher) -> void:
	var st: SectionState = _sections.get(job.key)
	if st == null or job.serial != st.serial or not st.grid_pending:
		return
	st.grid_tiles = job.tiles
	st.grid_protos = job.protos
	st.grid_pending = false


func _sample_section_grid(st: SectionState) -> Array:
	var g := _gather_src(st)
	if not bool(g[2]):
		return LodMesher.sample_grid(st.grid_n, st.sec_chunks, st.cell_tiles, st.level, PackedByteArray(), [], 0)
	var ent_cat: PackedByteArray = _palette.ent_cat if _palette != null else PackedByteArray()
	var kinds: PackedByteArray = _palette.tile_kind if _keeps_shores() and _palette != null else PackedByteArray()
	return LodMesher.sample_grid(st.grid_n, st.sec_chunks, st.cell_tiles, st.level, ent_cat, g[0], int(g[1]), kinds, _shore_margin(st.cell_tiles))


func _get_chunk(cx: int, cy: int) -> Variant:
	var c := Vector2i(cx, cy)
	if _mem_chunks.has(c):
		return _mem_chunks[c]
	if _cache != null and _cache.has_method("get_chunk"):
		var ch: Variant = _cache.get_chunk(cx, cy)
		if ch != null:
			_mem_chunks[c] = ch
		return ch
	return null


## `finer`: the chunk had a picture before, so its sections may wait for the others asked for with it. The bridge reads a
## coast's chunks a few lines a tick, and every one that came had its whole section made again (sixteen chunks), most of
## them for nothing: the next chunk was there before the mesh was.
func _mark_chunk_dirty(cx: int, cy: int, finer := false) -> void:
	_mark_populated(cx, cy)
	var until := Time.get_ticks_msec() + SETTLE_MSEC if finer else 0
	for l in 5:
		var sec := int(SECTION_CHUNKS[l])
		var key := Vector3i(l, floori(float(cx) / float(sec)), floori(float(cy) / float(sec)))
		if _sections.has(key):
			var st: SectionState = _sections[key]
			if not st.dirty or not finer:
				st.settle_until = until
			st.dirty = true
			st.has_data = true
			st.next_sub_msec = 0
			_has_dirty_sections = true
			_bump_serial(st)


## The coarser sections beside a chunk with water on their edge are drawn again too: which cell shows a strip on the line
## between two sections depends on both (far_shore.h).
func _mark_shore_neighbours(cx: int, cy: int) -> void:
	if not _keeps_shores() or not (_palette is LodData.LodPalette):
		return
	var inner := Vector2i(posmod(cx, 8), posmod(cy, 8))
	if inner.x > 1 and inner.x < 6 and inner.y > 1 and inner.y < 6:
		return  # (inside every section: their sides are multiples of 8 chunks)
	var beside := {}
	for l in range(1, 5):
		var sec := int(SECTION_CHUNKS[l])
		var own := Vector3i(l, floori(float(cx) / float(sec)), floori(float(cy) / float(sec)))
		for d: Vector2i in TerrainMesher.NEIGHBOURS:
			# (a cell is two chunks at the most, so its neighbour begins at most two chunks away)
			var key := Vector3i(l, floori(float(cx + d.x * 2) / float(sec)), floori(float(cy + d.y * 2) / float(sec)))
			if key == own or beside.has(key) or not _sections.has(key):
				continue
			var st: SectionState = _sections[key]
			var m := _shore_margin(st.cell_tiles)
			if m > 0 and st.has_data and Rect2i(key.y * sec, key.z * sec, sec, sec).grow(m).has_point(Vector2i(cx, cy)):
				beside[key] = st
	if beside.is_empty():
		return
	var ch: Variant = _mem_chunks.get(Vector2i(cx, cy))
	if ch == null or not section_uses(ch.tiles, PackedInt32Array(), _palette_water(), PackedInt32Array()):
		return
	for st: SectionState in beside.values():
		st.dirty = true
		_has_dirty_sections = true
		_bump_serial(st)


var _water_ids := PackedInt32Array()
var _water_pal: Object = null


func _palette_water() -> PackedInt32Array:
	if _water_pal != _palette:
		_water_pal = _palette
		_water_ids = PackedInt32Array()
		var kinds: PackedByteArray = _palette.tile_kind
		for id in kinds.size():
			if kinds[id] == 1:
				_water_ids.append(id)
	return _water_ids


func _mark_populated(cx: int, cy: int) -> void:
	for l in 5:
		var sec := int(SECTION_CHUNKS[l])
		var key := Vector3i(l, floori(float(cx) / float(sec)), floori(float(cy) / float(sec)))
		_populated_sections[key] = true


func _bridge_node() -> Node:
	if is_inside_tree():
		return get_node_or_null("/root/Bridge")
	var tree := Engine.get_main_loop() as SceneTree
	if tree != null and tree.root != null:
		return tree.root.get_node_or_null("Bridge")
	return null


static func _snap_res(cell_tiles: float) -> int:
	if cell_tiles <= 2.5:
		return 2
	if cell_tiles <= 4.5:
		return 4
	if cell_tiles <= 8.5:
		return 8
	if cell_tiles <= 16.5:
		return 16
	return 32


func _send_stop() -> void:
	_was_streaming = false
	_handshake_sent = false
	_in_flight.clear()
	var bridge := _bridge_node()
	if bridge != null and bool(bridge.get("connected")) and bridge.has_method("send"):
		bridge.send({"t": "lod_sub", "act": "stop"})


func _build_revs_batch(rev_source: Dictionary, limit: int = 512) -> Array:
	if rev_source.is_empty():
		return []
	var rg: Array = []
	if not narrow_inval:
		for r_v: Variant in rev_source:
			if r_v is Vector2i:
				var r := r_v as Vector2i
				rg.append([r.x, r.y, int(rev_source[r])])
				if rg.size() >= limit:
					break
		return rg
	var n: int = rev_source.size()
	var start: int = _revs_cursor % n
	var idx: int = 0
	for r_v: Variant in rev_source:
		if idx < start:
			idx += 1
			continue
		if r_v is Vector2i:
			var r := r_v as Vector2i
			rg.append([r.x, r.y, int(rev_source[r])])
		idx += 1
		if rg.size() >= limit:
			break
	if rg.size() < limit and start > 0:
		idx = 0
		for r_v: Variant in rev_source:
			if idx >= start or rg.size() >= limit:
				break
			if r_v is Vector2i:
				var r := r_v as Vector2i
				rg.append([r.x, r.y, int(rev_source[r])])
			idx += 1
	_revs_cursor = (start + mini(limit, n)) % n
	return rg


## Reuse the bridge's compact chart runs. No depth requests, revision queries or mesh jobs.
func _tick_map_only() -> void:
	if not _charted_known and Time.get_ticks_msec() - _last_map_activity < FIRST_CHART_RETRY_MSEC:
		return
	_map_only_wait -= get_process_delta_time()
	if _map_only_wait > 0.0:
		return
	_map_only_wait = 1.0
	var bridge := _bridge_node()
	if bridge == null or not bridge.get("connected") or not bridge.get("world_ready") or not bridge.get("lod_supported"):
		return
	_request_chart(bridge)
	_map_only_wait = MAP_IDLE_REFRESH_INTERVAL if _charted_known else 0.0


func _request_chart(bridge: Node) -> void:
	_last_map_activity = Time.get_ticks_msec()
	_sub_q += 1
	var cmd := {"t": "lod_sub", "q": _sub_q, "act": "map"}
	if _surface_index >= 1:
		cmd["si"] = _surface_index
	bridge.send(cmd)


func _send_map_handshake(bridge: Node) -> void:
	_request_chart(bridge)
	if not _cached_region_revs.is_empty():
		var rg: Array = _build_revs_batch(_cached_region_revs, REVS_ASK_MAX)
		if not rg.is_empty():
			var r_cmd := {"t": "lod_sub", "q": _sub_q, "act": "revs", "rg": rg}
			if _surface_index >= 1:
				r_cmd["si"] = _surface_index
			bridge.send(r_cmd)
	_handshake_sent = true
	_was_streaming = true
	_map_timer = 0.0


static func _section_cell_step(st: SectionState) -> int:
	return maxi(1, roundi(st.cell_tiles / float(CHUNK)))


func _mark_charted_section(c: Vector2i) -> void:
	for l in 5:
		var sec := int(SECTION_CHUNKS[l])
		var k := Vector3i(l, floori(float(c.x) / float(sec)), floori(float(c.y) / float(sec)))
		if map_old:
			_charted_sections[k] = true
		else:
			_charted_sec_cache[k] = true


## Whether chunk `c` is charted, as the last map (and `lod` messages since) say.
func is_charted(c: Vector2i) -> bool:
	if map_old:
		return _charted.has(c)
	if _charted_extra.has(c):
		return true
	var row: Variant = _charted_rows.get(c.y)
	return row != null and runs_have(row as PackedInt32Array, c.x)


## Whether section `k` (level, sx, sy) holds a charted chunk.
func section_charted(k: Vector3i) -> bool:
	if map_old:
		return _charted_sections.has(k)
	var v: Variant = _charted_sec_cache.get(k)
	if v != null:
		return bool(v)
	var sec := int(SECTION_CHUNKS[k.x])
	var x0 := k.y * sec
	var found := false
	for cy in range(k.z * sec, k.z * sec + sec):
		var row: Variant = _charted_rows.get(cy)
		if row != null and runs_meet(row as PackedInt32Array, x0, x0 + sec):
			found = true
			break
	_charted_sec_cache[k] = found
	return found


## Half-open runs [x0, x1, ...] sorted: whether x is in one (binary search).
static func runs_have(runs: PackedInt32Array, x: int) -> bool:
	return bool(_nat().call("runs_have", runs, x))


## Whether any run meets [a, b).
static func runs_meet(runs: PackedInt32Array, a: int, b: int) -> bool:
	return bool(_nat().call("runs_meet", runs, a, b))


## [x0, x1) minus the runs: the parts of it not in them, as runs.
static func runs_subtract(x0: int, x1: int, runs: PackedInt32Array) -> PackedInt32Array:
	return _nat().call("runs_subtract", x0, x1, runs)


## One `lodm` part's rows, kept as runs (a row may go on in the next part).
func _add_map_rows(rows: Array) -> void:
	for row_v: Variant in rows:
		if not (row_v is Array):
			continue
		var row := row_v as Array
		if row.size() < 3:
			continue
		var cy := int(row[0])
		var runs: PackedInt32Array = _map_pending_rows.get(cy, PackedInt32Array())
		var ri := 1
		while ri + 1 < row.size():
			var x0 := int(row[ri])
			var cnt := int(row[ri + 1])
			if cnt > 0:
				runs.append_array([x0, x0 + cnt])
			ri += 2
		_map_pending_rows[cy] = runs


func map_flag_pending() -> bool:
	return _map_flag_at < _map_flag_queue.size()


func _drain_map_flag_queue(budget_usec: int) -> void:
	if not map_flag_pending():
		return
	var t0 := Time.get_ticks_usec()
	var done := 0
	var n := _map_flag_queue.size()
	while _map_flag_at < n:
		var k: Vector3i = _map_flag_queue[_map_flag_at]
		_map_flag_at += 1
		var st: SectionState = _sections.get(k)
		if st != null:
			st.complete = false
			st.scan_row = 0
			st.needs_missing_scan = true
		done += 1
		if budget_usec >= 0 and (done & 15) == 0 and Time.get_ticks_usec() - t0 >= budget_usec:
			return
	_map_flag_queue.clear()
	_map_flag_at = 0


## The map's last part came: its runs become the charted map; sections holding chunks charted since
## the last one are looked at again (all of them the first time), as the old per-chunk path did.
func _finish_map_runs(sliced := false) -> void:
	var was_known := _charted_known
	if spike_slice:
		var diff: Array = _nat().call("diff_map_runs", _map_pending_rows, _charted_rows, was_known, _sections)
		_charted_rows = diff[0]
		_map_pending_rows = {}
		_charted_extra.clear()
		_charted_sec_cache.clear()
		_charted_known = true
		var affected: Array = diff[1]
		if not affected.is_empty():
			_map_flag_queue.append_array(affected)
			if not sliced:
				_drain_map_flag_queue(-1)
		return
	for cy_v: Variant in _map_pending_rows:
		_map_pending_rows[cy_v] = _normalized_runs(_map_pending_rows[cy_v])
	if was_known:
		for cy_v: Variant in _map_pending_rows:
			var cy := int(cy_v)
			var new_runs: PackedInt32Array = _map_pending_rows[cy_v]
			var old_runs: PackedInt32Array = _charted_rows.get(cy, PackedInt32Array())
			for i in range(0, new_runs.size(), 2):
				var fresh := runs_subtract(new_runs[i], new_runs[i + 1], old_runs)
				for j in range(0, fresh.size(), 2):
					_flag_sections_in_run(cy, fresh[j], fresh[j + 1])
	_charted_rows = _map_pending_rows
	_map_pending_rows = {}
	_charted_extra.clear()
	_charted_sec_cache.clear()
	_charted_known = true
	if not was_known:
		for k in _sections:
			var st: SectionState = _sections[k]
			st.complete = false
			st.scan_row = 0
			st.needs_missing_scan = true


## Sections over row `cy`'s chunks x0..x1-1 at every level: their missing chunks asked for again.
func _flag_sections_in_run(cy: int, x0: int, x1: int) -> void:
	for l in 5:
		var sec := int(SECTION_CHUNKS[l])
		var sy := floori(float(cy) / float(sec))
		for sx in range(floori(float(x0) / float(sec)), floori(float(x1 - 1) / float(sec)) + 1):
			var sst: SectionState = _sections.get(Vector3i(l, sx, sy))
			if sst != null:
				sst.complete = false
				sst.scan_row = 0
				sst.needs_missing_scan = true


## Runs sorted and merged where they touch.
static func _normalized_runs(runs: PackedInt32Array) -> PackedInt32Array:
	return _nat().call("normalized_runs", runs)


func _rebuild_charted_sections() -> void:
	_charted_sections.clear()
	for c_v: Variant in _charted:
		if not (c_v is Vector2i):
			continue
		var c := c_v as Vector2i
		_charted_sections[Vector3i(0, floori(float(c.x) / 4.0), floori(float(c.y) / 4.0))] = true
	var l0_keys: Array = _charted_sections.keys()
	for k0_v: Variant in l0_keys:
		var k0 := k0_v as Vector3i
		var sx := k0.y
		var sy := k0.z
		for l in range(1, 5):
			var sh := l
			var lx := sx >> sh if sx >= 0 else -((-sx + (1 << sh) - 1) >> sh)
			var ly := sy >> sh if sy >= 0 else -((-sy + (1 << sh) - 1) >> sh)
			_charted_sections[Vector3i(l, lx, ly)] = true


func _collect_want_batch(bucket: Array, missing_only: bool, fixed_res: int, now: int) -> Array:
	var cache_on := (LodCache.async_io and _cache != null and _cache_configured and not _cached_region_revs.is_empty()
			and _cache.has_method("is_region_loaded") and _cache.has_method("request_region"))
	var cache_get := _cache != null and _cache.has_method("get_chunk")
	var budget := sub_scan_old_budget_usec if sub_scan_old else sub_scan_budget_usec
	var nat := _nat()
	if narrow_inval and nat.has_method("collect_want_batch_narrow"):
		return nat.call("collect_want_batch_narrow", bucket, missing_only, fixed_res, now, sub_scan_old, budget,
			_scan_resume, map_old, _charted_known, _charted, _charted_rows, _charted_extra,
			_missing_chunks, _stale_chunks, _requested_chunks, _in_flight, _mem_chunks,
			_cache, cache_on, cache_get, _cached_region_revs, _loaded_chunks)
	return nat.call("collect_want_batch", bucket, missing_only, fixed_res, now, sub_scan_old, budget,
		_scan_resume, map_old, _charted_known, _charted, _charted_rows, _charted_extra,
		_missing_chunks, _stale_chunks, _requested_chunks, _in_flight, _mem_chunks,
		_cache, cache_on, cache_get, _cached_region_revs)


func _drive_lod_sub(cam_pos: Vector3, frustum: Array[Plane]) -> void:
	var bridge := _bridge_node()
	if bridge == null or not bool(bridge.get("connected")) or not bool(bridge.get("world_ready")) or not bool(bridge.get("lod_supported")):
		return
	if not _handshake_sent:
		_send_map_handshake(bridge)
		return

	var now := Time.get_ticks_msec()
	var map_in_flight := _map_parts_total > 0 and _map_parts_seen < _map_parts_total
	# A busy startup can lose the entire UDP reply, even a one-page chart. Measure
	# silence in real time and let the first exploration map precede bulk terrain.
	if not _charted_known:
		if now - _last_map_activity >= FIRST_CHART_RETRY_MSEC:
			_request_chart(bridge)
		if exploration_map or map_in_flight:
			return
	elif map_in_flight:
		if now - _last_map_activity >= int(MAP_REFRESH_INTERVAL * 1000.0):
			_request_chart(bridge)
	else:
		_map_timer += LOD_SUB_INTERVAL
		var map_wait := MAP_IDLE_REFRESH_NARROW_INTERVAL if narrow_inval else MAP_IDLE_REFRESH_INTERVAL
		if _map_timer >= map_wait:
			_map_timer = 0.0
			_request_chart(bridge)

	_revs_timer += LOD_SUB_INTERVAL
	if _revs_timer >= REVS_REFRESH_INTERVAL:
		_revs_timer = 0.0
		_off_chart_left = OFF_CHART_ASK_MAX
		var rev_source := _known_region_revs if not _known_region_revs.is_empty() else _cached_region_revs
		@warning_ignore("integer_division")
		var room := mini(_uncounted_regions.size(), 64) + mini(_countless_regions.size(), REVS_ASK_MAX / 4)
		var rg: Array = _build_revs_batch(rev_source, REVS_ASK_MAX - room)
		for r: Vector2i in _uncounted_regions:
			if rg.size() < REVS_ASK_MAX and not rev_source.has(r):
				rg.append([r.x, r.y, 0])
		_name_countless(rg)
		if not rg.is_empty():
			var revs_cmd := {"t": "lod_sub", "q": _sub_q, "act": "revs", "rg": rg}
			if _surface_index >= 1:
				revs_cmd["si"] = _surface_index
			bridge.send(revs_cmd)

	for fc_v: Variant in _in_flight.keys():
		if now - int(_in_flight[fc_v]) >= 10000:
			_in_flight.erase(fc_v)
	var rx_timeout_msec: int = IN_FLIGHT_RX_NARROW_MSEC if narrow_inval else IN_FLIGHT_RX_MSEC
	if not _in_flight.is_empty():
		if now - _last_lod_rx_msec < rx_timeout_msec and now - _last_want_msec < 45000:
			if narrow_inval and _refining and now - maxi(_last_want_msec, _missing_looked_msec) >= MISSING_FIRST_MSEC:
				_missing_looked_msec = now
				_ask_missing_first(bridge, cam_pos, frustum, now)
			return
		_in_flight.clear()
	if not _off_chart.is_empty() and _ask_off_chart(bridge, now):
		return
	if not _first_counts.is_empty():
		_take_first_counts(cam_pos)

	var sub_prep: Array = _nat().call("drive_lod_sub_prepare", _sections, cam_pos, frustum, now,
		_charted_known, map_old, _charted_sections, _charted_rows, _charted_sec_cache)
	var outer_missing: Array = sub_prep[0]
	var near_missing: Array = sub_prep[1]
	var all_entries: Array = sub_prep[2]

	if all_entries.is_empty():
		return

	var missing := _missing_batch(outer_missing, near_missing, now)
	var chosen_res := int(missing[0])
	var batch: Array = missing[1]
	_refining = batch.is_empty()

	if batch.is_empty():
		var res_ref := _collect_want_batch(all_entries, false, -1, now)
		chosen_res = int(res_ref[0])
		batch = res_ref[1]

	if not batch.is_empty() and chosen_res >= 0:
		_send_lod_want(bridge, chosen_res, batch)
		_last_want_msec = now
		_last_lod_rx_msec = now
		_was_streaming = true


## The next batch of chunks that have no picture at all, [cells, chunks]: coarse ones, near and far in turn.
func _missing_batch(outer_missing: Array, near_missing: Array, now: int) -> Array:
	for i in 2:
		var far := _prefer_far_batch == (i == 0)
		var bucket := outer_missing if far else near_missing
		if bucket.is_empty():
			continue
		var got := _collect_want_batch(bucket, true, 32 if far else 16, now)
		if not (got[1] as Array).is_empty():
			_prefer_far_batch = not _prefer_far_batch
			return got
	return [-1, []]


## New ground came into reach while chunks with a picture are being made finer: it is asked for now, or it would stay
## bare until the last of those is there (seconds, with many players or a busy server). The bridge drops what it had
## still to send of them, so they are asked for again afterwards.
func _ask_missing_first(bridge: Node, cam_pos: Vector3, frustum: Array[Plane], now: int) -> void:
	var held: Array = _in_flight.keys()
	var prep: Array = _nat().call("drive_lod_sub_prepare", _sections, cam_pos, frustum, now,
		_charted_known, map_old, _charted_sections, _charted_rows, _charted_sec_cache)
	var missing := _missing_batch(prep[0], prep[1], now)
	if (missing[1] as Array).is_empty():
		return
	for c: Vector2i in held:
		_in_flight.erase(c)
		_requested_chunks.erase(c)
	_send_lod_want(bridge, int(missing[0]), missing[1])
	_refining = false
	_last_want_msec = now
	_last_lod_rx_msec = now


## Regions without a count, named with 0 in what is left of the question; a round further on when there are more.
func _name_countless(rg: Array) -> void:
	var all: Array = _countless_regions.keys()
	var n := mini(all.size(), REVS_ASK_MAX - rg.size())
	for i in n:
		var r: Vector2i = all[(_countless_cursor + i) % all.size()]
		if not _uncounted_regions.has(r):
			rg.append([r.x, r.y, 0])
		_countless_regions[r] = true
	_countless_cursor = (_countless_cursor + n) % all.size() if n < all.size() else 0


## Asks for a batch of _off_chart's chunks; whether it did. The server's answer puts them on the chart, or says `none`.
func _ask_off_chart(bridge: Node, now: int) -> bool:
	var batch: Array = []
	for c: Vector2i in _off_chart.keys():
		if not _stale_chunks.has(c) or _loaded_chunks.has(c) or _missing_chunks.has(c):
			_off_chart.erase(c)
		elif batch.size() < mini(LOD_SUB_BATCH, _off_chart_left) and now - int(_requested_chunks.get(c, -100000)) >= 10000:
			_requested_chunks[c] = now
			_in_flight[c] = now
			batch.append([c.x, c.y])
	if batch.is_empty():
		return false
	_off_chart_left -= batch.size()
	_refining = true
	_send_lod_want(bridge, _base_res_for_quality(), batch)
	_last_want_msec = now
	_last_lod_rx_msec = now
	_was_streaming = true
	return true


func _send_lod_want(bridge: Node, target_res: int, batch: Array) -> void:
	if bridge == null or not bridge.has_method("send") or batch.is_empty():
		return
	var cmd := {"t": "lod_sub", "q": _sub_q, "act": "want", "res": target_res, "c": batch}
	if _surface_index >= 1:
		cmd["si"] = _surface_index
	bridge.send(cmd)


func _clear_sections(exiting := false) -> void:
	_clear_pending_sync()
	_map_flag_queue.clear()
	_map_flag_at = 0
	var use_fl := not exiting and not is_queued_for_deletion() and Switches.pipe_warm_complete() and spike_slice
	for entry: Dictionary in _retiring:
		var node: Variant = entry.get("node")
		if node != null and is_instance_valid(node):
			var mi := node as MeshInstance3D
			if use_fl and mi.is_inside_tree():
				FreeLater.node(mi)
			else:
				mi.queue_free()
	_retiring.clear()
	_retire_by_key.clear()
	_gc_pending = true
	for k in _sections:
		var st: SectionState = _sections[k]
		_bump_serial(st)
		if st.node != null and is_instance_valid(st.node):
			if use_fl and st.node.is_inside_tree():
				FreeLater.node(st.node)
			else:
				st.node.queue_free()
	_sections.clear()
	_pending_invalidations.clear()
	_flush_more = false
	_lod0_vis_dirty = true
	_vis_full = true


static func _budget_grant(system: StringName) -> int:
	if FrameBudget.SYSTEMS.has(system):
		return FrameBudget.grant(system)
	return FALLBACK_INSTALL_USEC


static func _budget_spent(system: StringName, usec: int, waiting: int) -> void:
	if FrameBudget.SYSTEMS.has(system):
		FrameBudget.spent(system, usec, waiting)


static func _budget_waiting(system: StringName, n: int) -> void:
	if FrameBudget.SYSTEMS.has(system):
		FrameBudget.waiting(system, n)
