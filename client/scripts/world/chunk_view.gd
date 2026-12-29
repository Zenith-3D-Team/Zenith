extends Node3D
## One 32x32-tile chunk: a terrain mesh plus its static entities, drawn with one MultiMesh per
## model (or per placeholder shape). Rebuilt whenever its contents change. A model's moving
## parts get a MultiMesh each, which the model shader (or anim.gd) moves between rebuilds (anim_groups).

const FreeLater := preload("res://scripts/world/free_later.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")
const Visuals := preload("res://scripts/world/visuals.gd")
const Probing := preload("res://scripts/debug/probing.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const Anim := preload("res://scripts/world/anim.gd")
const TerrainMesher := preload("res://scripts/world/terrain_mesher.gd")
const ModelLods := preload("res://scripts/world/model_lods.gd")
const OpaqueFade := preload("res://scripts/world/opaque_fade.gd")
const FarChunks := preload("res://scripts/world/far_chunks.gd")
const GroundHeight := preload("res://scripts/world/ground_height.gd")
const BeltLods := preload("res://scripts/world/belt_lods.gd")
const SpriteStandins := preload("res://scripts/world/sprite_standins.gd")
const ContactShade := preload("res://scripts/world/contact_shade.gd")
const PipelineWarm := preload("res://scripts/world/pipeline_warm.gd")
const NatureLooks := preload("res://scripts/world/nature_looks.gd")
const PipeCovers := preload("res://scripts/world/pipe_covers.gd")
const BuildingJoins := preload("res://scripts/world/building_joins.gd")
const ViewPriority := preload("res://scripts/world/view_priority.gd")
const CliffWall := preload("res://scripts/world/cliff_wall.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const Switches := preload("res://scripts/switches.gd")
const ZoomLod := preload("res://scripts/world/zoom_lod.gd")
const Wire := preload("res://scripts/util/wire.gd")
const JobPool := preload("res://scripts/world/job_pool.gd")
const RecordScan := preload("res://scripts/world/record_scan.gd")

const SIZE := 32
## Entity types whose models get a per-entity random turn and size (see _model_transform).
const VARIED_TYPES := {"tree": true, "simple-entity": true, "resource": true}
## How far up its model a train stop's paint starts: Factorio paints only the top (its mask over the
## girder above the rails), which on FUE5's model starts at 3 of its 4.76 tiles.
const PAINT_FROM := 0.63
## --train-paint=old: old top-only multiply tint for train stops instead of chroma-masked paint (Q20).
static var old_train_paint := Switches.value("--train-paint") == "old"
## Static entity types that read `extra.col` into per-colour MultiMeshes (H21, P8).
const TURRET_PAINT_TYPES := {
	"ammo-turret": true,
	"electric-turret": true,
	"fluid-turret": true,
	"artillery-turret": true,
}
const PAINTED_STATIC_TYPES := {
	"train-stop": true,
	"ammo-turret": true,
	"electric-turret": true,
	"fluid-turret": true,
	"artillery-turret": true,
}
## --turret-color=off: draw turrets in their model's default paint instead of player/force colour (P8).
static var turret_color := Switches.on("--turret-color")


static func is_painted_type(proto_type: String) -> bool:
	return proto_type == "train-stop" or (turret_color and TURRET_PAINT_TYPES.has(proto_type))
## --build-rec-cache=off: resolve every entity's model, transform, and moving parts fresh on every
## rebuild instead of reusing the static lookup cached on Rec.
static var build_rec_cache := Switches.on("--build-rec-cache")
## --chunk-mm-worker=off: pack MultiMesh buffers, instance bounds, and contact-shade rings on the main
## thread as before rather than in a WorkerThreadPool task when total instances >= WORKER_MIN_INSTANCES.
static var chunk_mm_worker := Switches.on("--chunk-mm-worker")
const COLLECT_SLICE := 512
const WALK_COLLECT_SLICE := 128
## --build-walk-slice=off: walk records in slices of 512 instead of 128 in ChunkView._walk_records().
static var walk_collect_slice := Switches.on("--build-walk-slice")
## --build-prep-deadline=off: allow collect_entities() to start wants/prep or world.gd to run inline job.run()
## after `until` has already expired instead of yielding cleanly to the next frame.
static var prep_deadline := Switches.on("--build-prep-deadline")
## --build-slice-tight=on (perf/stream-a): the records' pass checks its deadline every 4 slow records (_walk_rec; one is
## 100-300 µs: models asked for, the shape cache filled) instead of every 16, and world.gd starts a chunk's first build
## after the frame's first only while its typical cost fits (FrameBudget.item_est "build:first"). Off (the default):
## as before. The A/B in tests/chunk_in_bench.gd was a wash under load (worst `build` frame 35.1/34.4 ms on vs
## 38.6/29.6 off, two interleaved runs each): the long slices are the first build's own records, not the one more.
## --build-finish-slice=off: run _refresh_lists, ContactShade, FarChunks.built, and _apply_shadows in one un-sliced block.
static var finish_slice := Switches.on("--build-finish-slice")
## Main-thread trim step 2 (`--native-main-trim=on|off`, default on): safe-interval LOD metadata & waiting-chunk notifications.
static var native_main_trim := Switches.on("--native-main-trim")
static var slice_tight := Switches.on("--build-slice-tight", false)
## --walk-shape=off: a record the record cache doesn't hold (a chunk's first build) always resolved by _walk_rec,
## as before. On (perf-w4-walk), with --native-collect: a table of shape key (ChunkBuildNative.shape_key: proto
## id, dir and the extra values that pick the model, its variant) -> template ([mesh, parts, transform and rings
## at the origin, is_belt, belt kind]), filled where _walk_rec fills the record cache and kept per
## ModelLibrary.generation, protos and ModelPacks.version; collect_rows makes such a record's row from it.
static var walk_shape := Switches.on("--walk-shape")
static var _shapes := {}  # shape key -> template (cleared, never replaced: collect_rows' ctx holds it)
static var _shape_counts := {}  # base shape key -> its variant count
## --tree-shape=off: a tree a build hasn't cached (a chunk's first build) always resolved by _walk_rec, as before
## (trees are VARIED_TYPES: each one's transform is its own, so no --walk-shape template). On (night-perf
## iteration 4), with --walk-shape: shape key -> tree template ([mesh, parts, NatureLooks' ready shapes or null]),
## filled where _walk_rec fills the record cache; collect_rows makes a tree's transform from its `fixed` hash as
## _model_transform does (NatureLooks.placed, else the plain yaw and size) and its row from the template.
static var tree_shape := Switches.on("--tree-shape")
static var _tree_shapes := {}  # shape key -> tree template (cleared with _shapes, never replaced: ctx holds it)
## Basis(Vector3.UP, yaw)'s four turning values for each of _model_transform's 65,536 yaws, made by the engine's own
## sin/cos (ours in the DLL differ in the last bit for ~0.2% of yaws), on a job after the first tree template; trees
## stay in GDScript until it is in (yaw_table()).
static var _yaw_table := PackedFloat32Array()
static var _yaw_job := -1
static var _yaw_hold: YawTable = null


class YawTable:
	extends RefCounted
	var out := PackedFloat32Array()

	func make() -> void:
		var t := PackedFloat32Array()
		t.resize(65536 * 4)
		for i in 65536:
			var b := Basis(Vector3.UP, float(i) / 65536.0 * TAU)  # (as _model_transform and NatureLooks.placed)
			t[i * 4] = b.x.x
			t[i * 4 + 1] = b.z.x
			t[i * 4 + 2] = b.x.z
			t[i * 4 + 3] = b.z.z
		out = t


## The yaw table once made (empty until then; the first call starts its job). `now`: made here if not yet (tests).
static func yaw_table(now := false) -> PackedFloat32Array:
	if not _yaw_table.is_empty():
		return _yaw_table
	if _yaw_hold == null:
		_yaw_hold = YawTable.new()
		if now:
			_yaw_hold.make()
		else:
			_yaw_job = JobPool.submit(Callable(_yaw_hold, &"make"), JobPool.FAR, "yaw table", _yaw_hold)
	if _yaw_job >= 0:
		if now:
			JobPool.wait(_yaw_job)
		if not JobPool.is_done(_yaw_job):
			return _yaw_table
		JobPool.release(_yaw_job)
		_yaw_job = -1
	_yaw_table = _yaw_hold.out
	return _yaw_table
static var _shapes_stamp: Array = []
static var _shape_nat: Object = null
static var _shape_nat_tried := false
## collect_rows' prototype rows (_proto_row; ChunkBuildNative ROW_*).
const ROW_SKIP := 1
const ROW_SLOW := 2
const ROW_SWITCHABLE := 4
const ROW_PIPE_GROUND := 8
const ROW_DRILL := 16
const ROW_ORE := 32
## --native-walk-ext=off: rocks, ore tiles (a plain one from a template, a staged one's scattered rocks), and the
## records with pipe covers or belt ends a build hasn't cached all walked by _walk_rec, as before. On (perf audit
## S5a), with --native-collect and --walk-shape: collect_rows makes their rows too (rocks and plain ores from the
## tree templates, ModelLibrary.ore_rock_places in C++, the record's own model for a record with pieces, which
## _walk_extras then adds); the same lists, transforms bit for bit.
static var native_walk_ext := Switches.on("--native-walk-ext")
## --native-walk-extras=off: restores legacy GDScript _walk_extras for pipe covers and belt ends, legacy shape_base_of
## (without ignoring spr/mi/dpm or exposing allow_cb/allow_col to _note_shape), record-cache bypass for covers/belt ends/
## open underground pipes, and legacy build deadline checks. On (default, Experimental, owner zenith, graduate 0.4.0):
## handles covers and belt ends natively inside ChunkBuildNative.collect_rows via pre-resolved piece tables and enforces
## frame deadlines inside ext_extras, wants assembly, and world.gd _rebuild_dirty.
static var native_walk_extras := Switches.on("--native-walk-extras")
## --build-walk-worker (opt-in, off by default: its review fixes landed, but paired runs measured no gain over
## main-thread collect_rows): off = collect_rows' part of a build's records' pass on the main thread. On (walk-t5):
## the chunk's records read once into a ChunkWalkNative (snapshot, main), the rows made on a job thread (JobPool, NEAR)
## while the frame goes on, then merged into the lists slice by slice in the order collect_rows keeps (main, C++),
## the records it doesn't take walked by _walk_rec between as before. A record changed while the job ran (its
## cache_gen), new models or prototypes, or a new build: that slice and the rest walked live as before. The packing
## job (ChunkPrepJob.run) goes on the job pool too (world.gd), off Godot's pool.
static var build_walk_worker := Switches.on("--build-walk-worker", false)
## Fewer records than this: walked on the main thread (a job's frame of waiting not worth it).
const WALK_JOB_MIN := 64
## Walk jobs at once at most (a chunk past it walks on the main thread meanwhile).
const WALK_JOBS_MAX := 8
static var _walk_jobs_live := 0
## world.gd: this build walks on the main thread (a live edit's build: no frame of waiting).
var walk_inline := false
## The walk job this chunk's build waits for (-1: none).
var _walk_id := -1
var _walked := false  # a records' pass of the native collect ran for this chunk (_walk_job_ok)
var _walk_frame := 0  # Engine.get_process_frames() when its walk job was handed over
## A walk or packing job not started this many frames after it was handed over runs on the main thread
## (a 1-thread pool busy with model reads: near chunks don't queue behind them).
const WALK_STUCK_FRAMES := 2
const WORKER_MIN_INSTANCES := 48
const CHUNK_PREP_JOBS := 4


static func prep_job_limit() -> int:
	return clampi(OS.get_processor_count() - 2, CHUNK_PREP_JOBS, 8)

var coord := Vector2i.ZERO
## The world's planet_looks.gd (null in a bare test chunk), and how often it changed what is drawn here.
var looks: RefCounted = null
var looks_rev := 0
var tile_ids := PackedInt32Array()
## False until the chunk's snapshot has arrived (or the chunk doesn't exist on the server).
var loaded := false
## True once both ground and initial entity visuals (or fallback timeout) are ready to reveal cleanly.
var revealed := false
## True while its ground shows map colours for tiles whose pictures are still being read (world.gd builds it again).
var map_coloured := false
## True once it has shown itself whole (world.gd square_shown): a busy base's chunk is built again all the time after.
var whole_once := false
var _terrain_held := false
## True while this chunk displays optimistic cached data ahead of server confirmation.
var optimistic := false
var created_msec := Time.get_ticks_msec()
## When the chunk's tiles first arrived and its ground was first drawn (0: not yet).
var tiles_msec := 0
var drawn_msec := 0

var entities := {}  # key -> WorldMirror.Rec
## Raised whenever its tiles or entities change (decoratives.gd builds its mask of ground no
## decorative may cover again only when this moved).
var content_rev := 0
var build_serial := 0
var _prep_pending: ChunkPrepJob
var _held_prep: ChunkPrepJob
var alt := {}  # key -> WorldMirror.Rec: those with an Alt-mode icon (extra.ai, issue #9)
## world.gd pick()'s index of `entities` by PICK_CELL square: built when first needed, emptied
## whenever an entity comes or goes. [protos count it was built with, {cell: [[rec, rect, area]]}];
## while being built a slice a frame, [protos count, grid so far, the records, the next one].
var pick_grid: Array = []
## world.gd's joins (heat joints, buffer stops), or null.
var joins: BuildingJoins = null
## world.gd rail_height()'s index of the chunk's rails and ramps: [content_rev, frame built, {cell: entries}].
var rail_grid: Array = []
## The snapshot being received: how many `ents` parts its header announced (-1 before any
## header), and which have arrived.
var parts_expected := -1
var parts_got := {}

## Anim.Group per moving part and per glowing model, for anim.gd.
var anim_groups: Array = []
## The groups of anim_groups anim.gd's _process ticks (kinds from KIND_WORM, but not still/timed/lit/switch), kept beside it
## (--anim-tick-groups).
var anim_tick_groups: Array = []
## Keys of entities drawn as placeholders, whose colour shows the working state (a state
## change needs a rebuild; models show it through anim_groups instead).
## Contract: always assign a new Dictionary (never mutate in-place) so the setter keeps
## world._placeholder_chunks in sync.
var _wait_world: Object = null
var placeholder_keys := {}:
	set(v):
		placeholder_keys = v
		if _wait_world != null and not retired:
			_wait_world.call(&"note_chunk_placeholders", coord, not placeholder_keys.is_empty())
## True when something here wasn't drawn because its model is still being made on a worker thread
## (ModelLibrary.ready): world.gd draws the chunk again once models become ready. Ghosts, wires and
## the like set it too, as they are drawn again with the chunk (entities_changed).
var waiting_models := false:
	set(v):
		if waiting_models == v:
			return
		waiting_models = v
		if _wait_world != null and not retired:
			_wait_world.call(&"note_chunk_waiting", coord, v)
## Its entities have been built since the chunk came (world.gd _built), whatever is in line for it now.
var built_once := false
## Far from the camera, the buildings are one merged mesh (far_chunks.gd).
var far := FarChunks.State.new()
## Its cliffs as one generated wall (cliff_wall.gd, --cliff-wall=on), and how many cliffs its last build read.
var wall := CliffWall.State.new()
var cliff_count := 0
## Belts drawn mid-detail or small on screen are drawn with their stand-ins (belt_lods.gd, which sets belt_lod).
## 0=full, 1=mid, 2=flat; `belt_flat` mirrors (belt_lod == 2) for existing callers.
## belt_bounds: round this chunk's belts; belt_waiting: a belt was drawn whole as its stand-in was
## still being made (belt_lods.gd builds the chunk again once it is).
var belt_lod := 0
var belt_flat := false:
	set(v):
		belt_flat = v
		if v:
			belt_lod = BeltLods.TIER_FLAT
		elif belt_lod == BeltLods.TIER_FLAT:
			belt_lod = BeltLods.TIER_FULL
var belt_bounds := AABB()
var belt_waiting := false
## Belt models drawn here -> how many moving parts each has (hidden with the model when mid/flat), and
## per model [[the model's and its parts' MultiMeshes], its flat stand-in's MultiMesh or null, its mid stand-in's MultiMesh or null].
var _belt_models := {}
var _belt_pairs: Array = []
var _mid_mmis := {}
var _flat_mmis := {}
## Belts and loaders a network can switch off (a wire, or off now), so drawn with custom data:
## unit -> [[MultiMesh, instance, stopped], ...] (the model, its stand-in, a line's end pieces), for set_belt_off.
var _switches := {}
## Scattered ore's rock models drawn here (ModelLibrary.ore_rocks) -> how many of their instances are
## every tile's first rock (they come first: rank by rank), what a far chunk shows (thin_ore).
var _ore_near := {}

var _terrain: MeshInstance3D
## The raised border stones along its paving's edges (TerrainMesher.borders), a child of _terrain with shadows, which
## the ground has none of; its mesh is kept with the ground's as BORDERS_META.
var _terrain_borders: MeshInstance3D
const BORDERS_META := &"f3d_borders"
## The rings of contact shading round the buildings' feet (contact_shade.gd), or null.
var contact_node: MultiMeshInstance3D
## How this chunk's things cast shadows (world.gd _update_shadow_casters): through the models'
## stand-ins (model_lods.gd), which simplify only below a pixel of error near the character
## (SHADOWS_NEAR) and sooner further out (SHADOWS_FAR), or not at all beyond where their shadows
## could fall on ground the sun's shadow map covers (SHADOWS_NONE). The shadow pass draws every
## caster in the light's long box, so far chunks cost as much there as near ones.
enum { SHADOWS_NONE, SHADOWS_FAR, SHADOWS_NEAR }
## The shadow stand-ins' GeometryInstance3D.lod_bias in SHADOWS_NEAR chunks (_apply_shadows).
const NEAR_SHADOW_LOD_BIAS := 4.0
var shadow_tier := SHADOWS_NEAR
## Only the menu's backdrop sets these (menu_background.gd _save_as_menu), 1 and 0 in a game: how many times a game's
## error its models' levels may show, and the stand-ins' lod_bias as a share of the setting's (0: as below).
static var levels_lighter := 1.0
static var shadows_share := 0.0
## --shadow-small=old: every model casts at every tier, as before. On (default): models under
## FLAT_TOP tiles high cast nothing, and under FAR_SMALL_TOP nothing in SHADOWS_FAR chunks
## (too_low_to_cast), fewer draw calls in the sun's shadow pass (the owner's 1,353).
static var shadow_small := not (Switches.has("--shadow-small=old"))
## `--inserter-shadows=old`: cull inserter shadows beyond NEAR_SHADOW_RINGS on High/Ultra too.
static var keep_inserter_shadows := not (Switches.has("--inserter-shadows=old"))
## `--near-tree-real-shadows=off`: use tree crown stand-ins on SHADOWS_NEAR chunks too, as before.
static var near_tree_real_shadows := not (Switches.has("--near-tree-real-shadows=off"))
const FLAT_TOP := 0.08
const FAR_SMALL_TOP := 0.55
## Mesh's instance id -> the top of its box with its moving parts' reach (too_low_to_cast), kept for good: meshes
## are few and their boxes don't change.
static var _tops := {}
static var _inserter_meshes := {}  # Mesh instance id -> true
## [model's MultiMeshInstance3D, its shadow stand-in's (shown while it is ready), the proxy]
var _shadow_pairs: Array = []
var _proxy_generation := -1
var _lod_bias := -1.0
var _lod_quality := ""
## Models drawn here with levels of detail (model_lods.gd): their MultiMeshInstance3D -> LodState.
## Each chunk picks its models' levels itself (update_lods), by the size of a screen pixel at its
## nearest point, rather than by Godot's mesh LODs: those switched at one distance either way and
## without a fade, so a chunk's chests and inserters popped as the camera moved.
var _lods := {}
## The tiles of error allowed at the chunk's nearest point when its levels were last looked at
## (looked at again once that changes by LOD_LOOK_AGAIN), and ModelLods.level_generation then.
var _lod_allowed := -1.0
var _lod_generation := -1
var _lod_fading := 0
var _lod_safe_min := 0.0
var _lod_safe_max := -1.0
var _lod_safe_sig := Vector4.ZERO


static func current_lod_sig() -> Vector4:
	return Vector4(ModelLods.lod_threshold, ModelLods.distance_scale,
		(1.0 if ModelLods.scale_untextured else 0.0) + (2.0 if ModelLods.heavy_lods else 0.0),
		float(ModelLibrary.generation))


func _notification(what: int) -> void:
	if what == NOTIFICATION_VISIBILITY_CHANGED and _wait_world != null and not retired:
		_wait_world.call(&"note_chunk_visible", coord, visible)


func _notify_lod_world() -> void:
	if _wait_world != null and not retired:
		_wait_world.call(&"note_chunk_lod", self)
## Set by world.gd while it looks at a chunk just shown again (behind_cull.gd): a switch then needs
## no cross-fade, as nothing of the chunk was on screen to fade from.
var lod_snap := false
## Set by far_chunks.gd while the chunk cross-fades to or from its merged mesh (--zoom-lod): a level
## switch then takes no cross-fade of its own (both would drive the same f3d_lod_fade).
var merge_fading := false
## Set when update_lods stopped early on its per-frame switch cap, so world.gd resumes this chunk
## next frame; lod_last_switches counts the level switches made in that call.
var lod_partial := false
var lod_last_switches := 0
const LOD_LOOK_AGAIN := 0.03
## How high a chunk's buildings reach, for its nearest point to the camera (tiles).
const LOD_HEIGHT := 12.0
## --zoom-lod in normal play (world.gd _update_lods): levels are measured from the camera, and chunks within
## ZoomLod.NEAR_GUARD tiles of `zoom_guard_focus` (the character) take the finer of that and the measure
## before (from `zoom_guard_at` with `zoom_guard_per_tile` / `zoom_guard_flat`), so close views keep their detail.
static var zoom_guard_on := false
static var zoom_guard_focus := Vector2.ZERO
static var zoom_guard_at := Vector3.ZERO
static var zoom_guard_per_tile := -1.0
static var zoom_guard_flat := -1.0
## --lod-cpu-copy=off: read `mm.buffer` back from RenderingServer on LOD cross-fades as before.
static var lod_cpu_copy := Switches.on("--lod-cpu-copy")
## A cross-fade's copy (the level before, its own MultiMesh of the chunk's instances) handed to
## free_later.gd when the fade ends instead of freed there: every fade a band crossing started ends
## in the same frame, so a view's hundreds of copies were freed in one frame (unload_burst_perf_test,
## headless: 200 copies of 400 instances, that frame 1.2 ms -> 0.8 ms, the copies then freed 1 ms a
## frame; the renderer's buffer frees, not measured headless, go with them). `--lod-fade-free-later=off`:
## freed as the fade ends, as before.
static var lod_fade_free_later := Switches.on("--lod-fade-free-later")
## --render-reads=old: a LOD switch with no CPU copy of its instances reads them back from the RenderingServer
## (`mm.buffer`, `get_instance_transform`) as before; else it switches without the cross-fade (each read waits for
## the render thread when it runs on its own: frames of 15 -> 76 ms).
static var lod_no_readback := not Switches.has("--render-reads=old")
## --lod-mesh-touch=off: skip re-writing instance 0's transform after a LOD `MultiMesh.mesh` swap
## (Godot 4.7 Forward+ FSR2/TAA motion-vector workaround).
static var lod_mesh_touch := Switches.on("--lod-mesh-touch")
## --lod-fade-moving=off: keep cross-fading LOD transitions even while moving fast.
static var lod_fade_moving := Switches.on("--lod-fade-moving")
const LOD_SNAP_SPEED := 12.0
## cam-spike F3: cross-fades a level switch may still start (each a MultiMesh copy, its buffer and a node for the
## renderer); 0: the rest switch plain; -1: no cap (world.gd sets it each frame, `--lod-snap-motion=flat` -1).
static var fade_budget := -1
## How a MultiMesh here was last filled (its meta MM_FILL): from a buffer (`_fill_buffer`, no copy of it
## in the engine) or instance by instance (`_fill`, the engine keeps a CPU copy). A per-instance write
## or a `mesh =` on one filled from a buffer makes Godot read the buffer back from the graphics card
## (`_multimesh_make_local` / `_multimesh_set_mesh` -> `buffer_get_data`: the frame so far submitted and
## waited for), and a `buffer =` on one filled by instance uploads it twice from then on. Default: a
## MultiMesh changing from one way to the other is emptied first (`instance_count = 0`: a fresh buffer,
## nothing to read back) and a mesh swap on a buffer-filled one re-sends the buffer kept here.
## --mm-writes=instance: as before (the engine reads back or keeps both copies; counted under
## `mm_buf_instance_writes` / `mm_buf_mesh_readbacks`).
static var mm_buffer_writes := not Switches.has("--mm-writes=instance")
## --mm-lod-buf=off: static MultiMeshes of models with levels of detail are filled instance by instance as before
## (default: from a buffer, re-sent on a level swap, never read back).
static var mm_lod_buf := Switches.on("--mm-lod-buf")
const MM_FILL := &"f3d_fill"
const FILL_BUFFER := 1
const FILL_INSTANCE := 2


## After a re-allocation (`instance_count` 0 -> n): the engine clips its visible count to the instance count on
## each allocation, so 0 left it at 0 while the resource still reports the old one; a thinned MultiMesh
## (_thin) would draw nothing until its count changed. Sends the resource's again (perf-fix-r1).
static func _resend_visible(mm: MultiMesh, n: int) -> void:
	if mm.visible_instance_count >= 0:
		mm.visible_instance_count = mini(mm.visible_instance_count, n)
		count("mm_visible_resends")


static func _filled_by_buffer(mm: MultiMesh) -> bool:
	return int(mm.get_meta(MM_FILL, 0)) == FILL_BUFFER and mm.instance_count > 0


## Floats an instance takes in this MultiMesh's buffer (TRANSFORM_3D: 12, colour and custom data 4 each).
static func _stride(mm: MultiMesh) -> int:
	return (12 if mm.transform_format == MultiMesh.TRANSFORM_3D else 8) + (4 if mm.use_colors else 0) + (4 if mm.use_custom_data else 0)


static func should_snap_for_speed(speed_tiles_per_sec: float) -> bool:
	return lod_fade_moving and speed_tiles_per_sec > LOD_SNAP_SPEED


class LodState:
	var model: Mesh
	var level := 0  # 0: the model itself; k: ModelLods.levels(model)[k - 1]
	## While a switch cross-fades: the level before, drawn by a copy of the MultiMesh, and the
	## seconds left.
	var fade: MultiMeshInstance3D
	var fade_left := 0.0
	var from_apply := false
	var xforms: Array = []
	var colors: Array = []
	var custom := false
	var group: Anim.Group
	var switches: Array = []
	var buffer := PackedFloat32Array()
	## The paint the last apply gave its node (f3d_paint, f3d_paint_from): the cross-fade's copy takes it from
	## here, not by asking the renderer (get_instance_shader_parameter waits for the render thread).
	var paint := Color(1.0, 1.0, 1.0, 0.0)
	var paint_from := -1000.0
	var frost := 0.0
## Each tile's texture slot (x + 64 * y), kept between rebuilds: it depends only on this chunk's
## tiles and their pictures, and neighbours arriving rebuild the terrain several times. Empty:
## work them out again (terrain_mesher.gd).
var slots := PackedInt32Array()
## Goes up with every change of tile_ids: a ground job's slots are for the tiles it was started with.
var tiles_rev := 0
var _instances: Array[MultiMeshInstance3D] = []
## The MultiMeshes drawn now by what they draw (Want.key), and the models' shadow stand-ins by
## model: kept from one build to the next and filled again.
var _nodes := {}
var _shadows := {}
## What the last build still has to add (Want), taken in world.gd's order of chunks.
var pending: Array = []
## Shadow stand-ins not made yet: only chunks with some redo their shadows when more are ready.
var _unready := 0
## What chunks did this frame, for --stutter-probe (which empties it; kept only while it runs):
## {name: count}.
static var counters := {}
## Under an orthographic camera (Factorio's view, the map's remote view) the shadow stand-ins cast
## nothing in Godot 4.7 (checked against the mock: no building shadows; the models' own do), so
## the models cast their own there (world.gd sets it from the camera).
static var no_stand_ins := false
var _no_stand_ins := false


static func count(key: String, n := 1) -> void:
	if Probing.on:
		counters[key] = int(counters.get(key, 0)) + n


func set_tiles_rle(rle: Array) -> void:
	tile_ids.resize(SIZE * SIZE)
	var i := 0
	var n := 0
	while i + 1 < rle.size() and n < SIZE * SIZE:
		var id := int(rle[i])
		var count := int(rle[i + 1])
		for _k in count:
			if n >= SIZE * SIZE:
				break
			tile_ids[n] = id
			n += 1
		i += 2
	loaded = true
	slots = PackedInt32Array()
	tiles_rev += 1
	content_rev += 1


## set_tiles_rle's result, decoded already (message_decode.gd, on the bridge's parsing thread).
func set_tiles(ids: PackedInt32Array) -> void:
	tile_ids = ids
	loaded = true
	slots = PackedInt32Array()
	tiles_rev += 1
	content_rev += 1


func set_tile(local: Vector2i, id: int) -> void:
	if tile_ids.size() == SIZE * SIZE:
		tile_ids[local.y * SIZE + local.x] = id
		slots = PackedInt32Array()
		tiles_rev += 1
		content_rev += 1


func mark_missing() -> void:
	tile_ids = PackedInt32Array()
	loaded = true
	content_rev += 1


func clear_entities() -> void:
	entities.clear()
	alt.clear()
	pick_grid = []
	content_rev += 1
	draw_lists = null
	build_serial += 1
	_prep_pending = null
	_held_prep = null


func start_snapshot(parts: int) -> void:
	parts_expected = parts
	parts_got.clear()
	snapshot_msec = Time.get_ticks_msec()


## When the snapshot being received started (world.gd builds the chunk once its last part is in).
var snapshot_msec := 0


func got_part(part: int) -> void:
	# A part we already have means a new snapshot started and its header was lost.
	if parts_got.has(part):
		parts_expected = -1
		parts_got.clear()
	parts_got[part] = true


## Some of the snapshot is known to be missing: a part, or the header in front of parts that came.
func is_incomplete() -> bool:
	if parts_expected < 0:
		return not parts_got.is_empty()
	return parts_got.size() < parts_expected


## Whether the ground drawn is the simpler one of far chunks (TerrainMesher.coarse, world.gd COARSE_FROM).
var ground_coarse := false

## The chunk's baked flat decoratives drawn by the ground's own shader (decoratives.gd, terrain_common.gdshaderinc):
## the land and shore surfaces of the terrain mesh, and the chunk's own copies of their materials that
## carry the sheet. Set on the MeshInstance3D, never on the mesh: a kept mesh is shared with other builds.
var _land_surface_idx := -1
var _shore_surface_idx := -1
var _decor_sheet_tex: ImageTexture
var _decor_raised_shade := 0.0
var _decor_chunk_origin := Vector2.ZERO
var _decor_shown := true
var _decor_land_mat: ShaderMaterial
var _decor_shore_mat: ShaderMaterial


func set_terrain_held(held: bool) -> void:
	_terrain_held = held
	if _terrain != null:
		_terrain.visible = not held


## Whether the chunk's tiles are still the ones `job` was started with.
func terrain_current(job: TerrainMesher) -> bool:
	return job.tiles_rev < 0 or job.tiles_rev == tiles_rev


## Shows the terrain a TerrainMesher job built for this chunk (on a worker thread, see world.gd).
func apply_terrain(job: TerrainMesher) -> void:
	slots = job.slots if job.missing.is_empty() and terrain_current(job) else PackedInt32Array()
	ground_coarse = job.coarse
	var mesh := ArrayMesh.new()
	var t0 := Time.get_ticks_usec() if Probing.on else 0
	_land_surface_idx = -1
	_shore_surface_idx = -1
	if job.land.has_faces():
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, job.land.arrays(), [], {}, TerrainMesher.TerrainSurface.FORMAT)
		mesh.surface_set_material(mesh.get_surface_count() - 1, Visuals.terrain_material())
		_land_surface_idx = mesh.get_surface_count() - 1
	if job.shore.has_faces():
		# The coast, with its own shader: it cuts the shore with `discard`, which the land's has none of.
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, job.shore.arrays(), [], {}, TerrainMesher.TerrainSurface.FORMAT)
		mesh.surface_set_material(mesh.get_surface_count() - 1, Visuals.terrain_shore_material())
		_shore_surface_idx = mesh.get_surface_count() - 1 if Visuals.terrain_shore_material() != Visuals.terrain_material() else -1
	if job.water.has_faces():
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, job.water.arrays(), [], {}, TerrainMesher.TerrainSurface.FORMAT)
		mesh.surface_set_material(mesh.get_surface_count() - 1, Visuals.water_material())
	if Probing.on:
		Probing.add("ta_surfaces", t0)
		t0 = Time.get_ticks_usec()
	if _terrain == null:
		_terrain = MeshInstance3D.new()
		# Flat ground shades nothing worth a shadow pass (0.14-0.5 ms of GPU on the owner's save).
		_terrain.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_terrain.layers = Visuals.GROUND_LAYER
		add_child(_terrain)
	_terrain.visible = not _terrain_held
	_terrain.mesh = mesh
	if not job.borders.is_empty():
		var stones := ArrayMesh.new()
		stones.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, job.borders, [], {}, TerrainMesher.BORDER_FORMAT)
		stones.surface_set_material(0, Visuals.paving_border_material())
		mesh.set_meta(BORDERS_META, stones)
	_show_borders(mesh)
	if Probing.on:
		Probing.add("ta_mesh_set", t0)
		t0 = Time.get_ticks_usec()
	GroundHeight.hold_mesh(_terrain)  # on hills, room for their lift
	_reapply_decor_sheet()
	if Probing.on:
		Probing.add("ta_hold", t0)
	if drawn_msec == 0:
		drawn_msec = Time.get_ticks_msec()


func _show_borders(mesh: ArrayMesh) -> void:
	var stones: ArrayMesh = mesh.get_meta(BORDERS_META) if mesh.has_meta(BORDERS_META) else null
	if stones == null:
		if _terrain_borders != null:
			FreeLater.node(_terrain_borders)
			_terrain_borders = null
		return
	if _terrain_borders == null:
		_terrain_borders = MeshInstance3D.new()
		_terrain_borders.position = Vector3(coord.x * SIZE, 0.0, coord.y * SIZE)
		_terrain_borders.layers = Visuals.GROUND_LAYER
		# (The stones themselves are gone at PAVING_BORDER_FADE.y; measured from the chunk's middle here.)
		_terrain_borders.visibility_range_end = Visuals.PAVING_BORDER_FADE.y + SIZE * 0.75
		_terrain.add_child(_terrain_borders)
	_terrain_borders.mesh = stones
	GroundHeight.hold_mesh(_terrain_borders)


## A terrain mesh kept from an earlier build of the same ground (world.gd's terrain cache): shared,
## not copied; nothing changes a mesh once it is drawn.
func apply_kept_terrain(mesh: ArrayMesh, kept_slots: PackedInt32Array, coarse := false) -> void:
	slots = kept_slots
	ground_coarse = coarse
	if _terrain == null:
		_terrain = MeshInstance3D.new()
		_terrain.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_terrain.layers = Visuals.GROUND_LAYER
		add_child(_terrain)
	_terrain.visible = not _terrain_held
	_terrain.mesh = mesh
	_show_borders(mesh)
	_find_ground_surfaces(mesh)
	GroundHeight.hold_mesh(_terrain)  # on hills, room for their lift
	_reapply_decor_sheet()
	if drawn_msec == 0:
		drawn_msec = Time.get_ticks_msec()


## Which of a kept mesh's surfaces are the ground's land and shore (by material).
func _find_ground_surfaces(mesh: ArrayMesh) -> void:
	_land_surface_idx = -1
	_shore_surface_idx = -1
	var land_mat := Visuals.terrain_material()
	var shore_mat := Visuals.terrain_shore_material()
	for i in mesh.get_surface_count():
		var m := mesh.surface_get_material(i)
		if m == land_mat:
			_land_surface_idx = i
		elif m == shore_mat:
			_shore_surface_idx = i


## Whether the chunk's ground can draw its decorative sheet itself: its full (not far) terrain is drawn, with
## a land surface, and not --terrain-opt=old (whose one shader has no sheet).
func can_composite_decor() -> bool:
	return not Visuals.terrain_opt_old and _terrain != null and _terrain.mesh != null and not ground_coarse and _land_surface_idx >= 0


func has_decor_sheet() -> bool:
	return _decor_sheet_tex != null


## The ground draws `tex` (decoratives.gd's baked sheet for this chunk, `origin` its north-west corner in
## tiles) with `raised_shade` for the plants under their 3D copies. False (nothing set) when it can't now.
func set_decor_sheet(tex: ImageTexture, raised_shade: float, origin: Vector2) -> bool:
	if tex == null or not can_composite_decor():
		clear_decor_sheet()
		return false
	_decor_sheet_tex = tex
	_decor_raised_shade = raised_shade
	_decor_chunk_origin = origin
	_apply_decor_sheet()
	return true


## Hides the composited sheet while the chunk's decoratives are out of range or behind the camera (it follows
## decoratives.gd's chunk node), shows it again.
func set_decor_sheet_visible(shown: bool) -> void:
	if shown == _decor_shown:
		return
	_decor_shown = shown
	for m in [_decor_land_mat, _decor_shore_mat]:
		if m != null:
			(m as ShaderMaterial).set_shader_parameter(&"has_decor_sheet", shown)


func clear_decor_sheet() -> void:
	_decor_sheet_tex = null
	if _decor_land_mat == null and _decor_shore_mat == null:
		return
	_decor_land_mat = null
	_decor_shore_mat = null
	_clear_surface_overrides()


func _clear_surface_overrides() -> void:
	if _terrain != null and _terrain.mesh != null:
		for i in _terrain.mesh.get_surface_count():
			_terrain.set_surface_override_material(i, null)


## The terrain mesh was replaced: the sheet goes on its new surfaces, or off if it can't be drawn there.
func _reapply_decor_sheet() -> void:
	if _decor_land_mat != null or _decor_shore_mat != null:
		_clear_surface_overrides()  # a mesh swap keeps the old surfaces' overrides by index
	if _decor_sheet_tex == null:
		return
	if can_composite_decor():
		_apply_decor_sheet()
	else:
		clear_decor_sheet()


func _apply_decor_sheet() -> void:
	if _decor_land_mat == null:
		_decor_land_mat = Visuals.make_chunk_terrain_material(Visuals.terrain_material())
	_set_decor_params(_decor_land_mat)
	_terrain.set_surface_override_material(_land_surface_idx, _decor_land_mat)
	if _shore_surface_idx >= 0:
		if _decor_shore_mat == null:
			_decor_shore_mat = Visuals.make_chunk_terrain_material(Visuals.terrain_shore_material())
		_set_decor_params(_decor_shore_mat)
		_terrain.set_surface_override_material(_shore_surface_idx, _decor_shore_mat)
	else:
		_decor_shore_mat = null


func _set_decor_params(m: ShaderMaterial) -> void:
	m.set_shader_parameter(&"decor_sheet", _decor_sheet_tex)
	m.set_shader_parameter(&"decor_chunk_origin", _decor_chunk_origin)
	m.set_shader_parameter(&"decor_raised_shade", _decor_raised_shade)
	m.set_shader_parameter(&"has_decor_sheet", _decor_shown)


func terrain_mesh() -> ArrayMesh:
	return _terrain.mesh as ArrayMesh if _terrain != null else null


func clear_terrain() -> void:
	if _terrain != null:
		FreeLater.node(_terrain)  # hidden now, freed in a later frame's slice
		_terrain = null
		_terrain_borders = null  # (its child)
	_land_surface_idx = -1
	_shore_surface_idx = -1
	_decor_sheet_tex = null
	_decor_land_mat = null
	_decor_shore_mat = null


func set_shadow_tier(tier: int) -> void:
	if tier == shadow_tier and _lod_bias == ModelLods.lod_bias and _lod_quality == ModelLods.quality_name and _no_stand_ins == no_stand_ins:
		if _proxy_generation == ModelLods.generation:
			return
		# More stand-ins are ready somewhere: only a chunk waiting for one has anything to change.
		_proxy_generation = ModelLods.generation
		if _unready == 0:
			return
	shadow_tier = tier
	_apply_shadows()


## Sets each MultiMesh's shadow casting for the tier and the stand-ins ready now. Only what changes
## is set: Godot passes every such setting on to the renderer, which then works the instance out
## again, and setting them all on every chunk whenever another stand-in was ready made 40-55 ms
## frames on a big base.
func _apply_shadows() -> void:
	if retired:
		return
	_apply_belt_lod()
	_proxy_generation = ModelLods.generation
	_lod_bias = ModelLods.lod_bias
	_lod_quality = ModelLods.quality_name
	_no_stand_ins = no_stand_ins
	var cast := _cast(shadow_tier != SHADOWS_NONE)
	FarChunks.set_cast(self, cast)
	# Godot picks a stand-in's LOD in the shadow pass as in the view: by the main camera's distance,
	# in screen pixels of error (Viewport.mesh_lod_threshold / lod_bias). So a fixed bias keeps the
	# shadows' error a fixed size on screen at every zoom, and far things simplify by themselves.
	# Round the character the stand-ins are finer still (NEAR_SHADOW_LOD_BIAS, or the Level of detail
	# setting's own when that is finer).
	var bias := maxf(NEAR_SHADOW_LOD_BIAS, ModelLods.lod_bias) if shadow_tier == SHADOWS_NEAR else ModelLods.lod_bias
	if shadows_share > 0.0:
		bias = ModelLods.lod_bias * shadows_share
	var stood_in := {}
	var quiet := {}  # (shadow_small) too low to cast at this tier: neither it nor its stand-in casts
	if shadow_small and shadow_tier != SHADOWS_NONE:
		var belts := {}
		for bp: Array in _belt_pairs:
			for m in bp[0]:
				belts[m] = true
			if bp[1] != null:
				belts[bp[1]] = true
			if bp.size() > 2 and bp[2] != null:
				belts[bp[2]] = true
		# Bodies only (keyed by their Mesh): a moving part's mesh can sit low in its own space and
		# be drawn high by its instances.
		for key in _nodes:
			if not (key is Mesh):
				continue
			var mmi: MultiMeshInstance3D = _nodes[key]
			if not belts.has(mmi) and too_low_to_cast(key, shadow_tier):
				quiet[mmi] = true
	_unready = 0
	for pair in _shadow_pairs:
		var ready := ModelLods.is_ready(pair[2])
		if not ready:
			_unready += 1
		var near_real_tree := near_tree_real_shadows and shadow_tier == SHADOWS_NEAR and ModelLods.has_crown(pair[2])
		var stand_in := shadow_tier != SHADOWS_NONE and ready and not no_stand_ins and not near_real_tree and not quiet.has(pair[0]) and not FarChunks.hides(self, pair[0]) and (pair[0] as MultiMeshInstance3D).visible
		var proxy_mmi: MultiMeshInstance3D = pair[1]
		if proxy_mmi.visible != stand_in:
			proxy_mmi.visible = stand_in
		if proxy_mmi.lod_bias != bias:
			proxy_mmi.lod_bias = bias
		if stand_in:
			stood_in[pair[0]] = true
	for mmi in _instances:
		_set_cast(mmi, GeometryInstance3D.SHADOW_CASTING_SETTING_OFF if stood_in.has(mmi) or quiet.has(mmi) else cast)


## Whether a model (a MultiMesh's body) reaches too little above the ground for its shadow to be worth a
## draw in the shadow pass at this tier (shadow_small): under FLAT_TOP everywhere (decals, plates,
## rails' ties: their shadow is under themselves), under FAR_SMALL_TOP in SHADOWS_FAR chunks (past
## the ring round the character a half-tile-high thing's shadow is a few pixels, but each kind of
## model costs a draw call in the shadow map all the same). Belts are left out by the caller (their
## shadows going was seen and reported). The top is the model's box with its moving parts' reach.
static func too_low_to_cast(mesh: Mesh, tier: int, proto_type := "") -> bool:
	if mesh == null:
		return false
	var id := mesh.get_instance_id()
	if keep_inserter_shadows and (ModelLods.quality_name == "high" or ModelLods.quality_name == "ultra") \
			and (proto_type == "inserter" or _inserter_meshes.has(id)):
		return false
	var top: float = _tops.get(id, NAN)
	if is_nan(top):
		top = _mesh_box(mesh).end.y
		_tops[id] = top
	if top < FLAT_TOP:
		return true
	return tier == SHADOWS_FAR and top < FAR_SMALL_TOP


## belt_lods.gd: draws this chunk's belts at `tier` (0=full, 1=mid, 2=flat).
func set_belt_lod(tier: int) -> void:
	var clamped := clampi(tier, BeltLods.TIER_FULL, BeltLods.TIER_FLAT)
	if clamped == belt_lod or retired:
		return
	belt_lod = clamped
	belt_flat = clamped == BeltLods.TIER_FLAT
	_apply_shadows()


## belt_lods.gd: draws this chunk's belts with their stand-ins (flat) or whole.
func set_belt_flat(flat: bool) -> void:
	set_belt_lod(BeltLods.TIER_FLAT if flat else BeltLods.TIER_FULL)


func _apply_belt_flat() -> void:
	_apply_belt_lod()


static func _belt_mmi_ready(mmi: MultiMeshInstance3D) -> bool:
	if mmi == null or not is_instance_valid(mmi):
		return false
	var mm := mmi.multimesh
	if mm == null or mm.mesh == null or mm.mesh.get_surface_count() <= 0:
		return false
	return mm.instance_count > 0


## Shows each belt model's full meshes (and moving parts), mid stand-in, or flat stand-in by belt_lod.
## A pair the merged far mesh hides now (far_chunks.gd) is left as it is: that shows its hidden
## ones again and then calls _apply_shadows.
func _apply_belt_lod() -> void:
	for pair in _belt_pairs:
		var fulls: Array = pair[0]
		# Untyped until checked: a typed variable can't even take a freed node (retire() clears the
		# pairs first, so this is the second line of defence).
		var flat_node = pair[1]
		var mid_node = pair[2] if pair.size() > 2 else null
		if typeof(flat_node) == TYPE_OBJECT and not is_instance_valid(flat_node):
			continue  # (a freed node compares equal to null, so the type says a node was there)
		if typeof(mid_node) == TYPE_OBJECT and not is_instance_valid(mid_node):
			continue
		if not fulls.all(func(m) -> bool: return is_instance_valid(m)):
			continue
		var flat_mmi: MultiMeshInstance3D = flat_node
		var mid_mmi: MultiMeshInstance3D = mid_node
		if flat_mmi != null and FarChunks.hides(self, flat_mmi):
			continue
		if mid_mmi != null and FarChunks.hides(self, mid_mmi):
			continue
		if fulls.any(func(m: MultiMeshInstance3D) -> bool: return FarChunks.hides(self, m)):
			continue
		var flat_ready := _belt_mmi_ready(flat_mmi) if BeltLods.edge_guard else (flat_mmi != null)
		var mid_ready := _belt_mmi_ready(mid_mmi) if BeltLods.edge_guard else (mid_mmi != null)
		var show_flat := false
		var show_mid := false
		var show_full := false
		if belt_lod == BeltLods.TIER_FLAT:
			if flat_ready:
				show_flat = true
			elif BeltLods.edge_guard:
				# Keep the previous visible belt LOD mesh visible until the async FLAT replacement is installed.
				var was_full: bool = fulls.any(func(m: MultiMeshInstance3D) -> bool: return m.visible)
				if mid_ready and mid_mmi.visible:
					show_mid = true
				elif was_full and not fulls.is_empty():
					show_full = true
				elif mid_ready:
					show_mid = true
				else:
					show_full = true
			elif mid_ready:
				show_mid = true
			else:
				show_full = true
		elif belt_lod == BeltLods.TIER_MID:
			if mid_ready:
				show_mid = true
			elif BeltLods.edge_guard:
				# Keep the previous visible belt LOD mesh visible until the async MID replacement is installed.
				if flat_ready and flat_mmi.visible:
					show_flat = true
				else:
					show_full = true
			else:
				show_full = true
		else:
			show_full = true
		for m: MultiMeshInstance3D in fulls:
			if m.visible != show_full:
				m.visible = show_full
		if mid_mmi != null and mid_mmi.visible != show_mid:
			mid_mmi.visible = show_mid
		if flat_mmi != null and flat_mmi.visible != show_flat:
			flat_mmi.visible = show_flat


func _exit_tree() -> void:
	BeltLods.untrack(self)


## True once world.gd has let this chunk go (unloaded, or every chunk on a surface change). It is
## then freed over the next frames a child at a time (world.gd _free_unloaded).
var retired := false


## world.gd lets this chunk go: nothing may reach its MultiMeshes any more, since they are freed one
## by one before the chunk itself. Belt levels of detail went on setting a retired chunk's belts flat
## or full and met freed ones ("previously freed instance" in _apply_belt_lod, changing surface).
func retire() -> void:
	retired = true
	_wait_world = null
	_walk_end(_walk_id)  # (its coroutine never resumes: the job let go here, on the main thread)
	_prep_pending = null
	_held_prep = null
	draw_lists = null
	BeltLods.untrack(self)
	_belt_pairs.clear()
	_mid_mmis.clear()
	_flat_mmis.clear()
	_shadow_pairs.clear()
	_instances.clear()


static func _set_cast(node: GeometryInstance3D, setting: GeometryInstance3D.ShadowCastingSetting) -> void:
	if node.cast_shadow != setting:
		node.cast_shadow = setting


static func _cast(on: bool) -> GeometryInstance3D.ShadowCastingSetting:
	return GeometryInstance3D.SHADOW_CASTING_SETTING_ON if on else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF


## Whether there's ground to see, or the chunk has none (not generated on the server).
func has_ground() -> bool:
	return _terrain != null or (loaded and tile_ids.is_empty())


## How many new MultiMeshes the chunks built in one frame may still add, counted in their meshes'
## surfaces (world.gd refills one each frame and hands it to each chunk it builds). Godot takes on a
## MultiMesh that starts being drawn at about 0.1 ms of the renderer's time, outside any script,
## and a busy chunk has 60-150 of them: several chunks arriving in one frame made 40-90 ms frames
## while walking on a big base. What doesn't fit waits in `pending` for the next frames.
class Budget:
	var left := 0

	func _init(n: int) -> void:
		left = n


## One MultiMesh a build wants: its key in _nodes and what it draws.
class Want:
	var key  # the model's Mesh, [model, part index] for a moving part, "box" or "cone" for placeholders
	var mesh: Mesh
	var xforms: Array
	var colors: Array = []
	var material: Material
	var custom := false
	var switches: Array = []  # [instance, unit] of those a network can switch off (_switches)
	var recs: Array = []  # [rec, proto type] per instance, for its anim group
	var part: ModelLibrary.AnimPart
	var group := false  # handed to anim.gd (glowing models and moving parts)
	## The first of a model's MultiMeshes (its parts and stand-in follow): a build may stop for the
	## frame before it, never between a model and its parts, which share instance order.
	var starts := false
	var paint := Color(1.0, 1.0, 1.0, 0.0)  # a train stop's colour (_painted_wants; a == 0 unpainted)
	var paint_from := -1000.0
	var frost := 0.0  # frozen machines' (planet_looks.gd)
	var buf := PackedFloat32Array()
	var stride := 12
	var custom_off := 12
	var with_colors := false
	var upright := false
	var use_buf := false
	var pack_lod_buf := false
	var compute_bounds := false
	var bounds_done := false
	var mesh_box := AABB()
	var body_bounds := AABB()
	var shadow_proxy: Mesh
	var shadow_key: Variant
	var shadow_box := AABB()
	var shadow_buf := PackedFloat32Array()
	var shadow_bounds := AABB()
	var shadow_bounds_done := false


class ChunkPrepJob:
	var coord := Vector2i.ZERO
	var serial := 0
	var task_id := -1
	var pooled := false  # task_id is a JobPool job (--build-walk-worker), else a WorkerThreadPool task
	var frame := 0  # Engine.get_process_frames() when handed over (pooled: still queued WALK_STUCK_FRAMES on, run here)
	var wants: Array[Want] = []
	var wanted := {}
	var rings: Array = []
	var patch_reach := 0.0
	var merged: Variant
	var placeholder_keys := {}
	var ore_near := {}
	var belt_models := {}
	var has_belts := false
	var belt_bounds := AABB()
	var waiting_models := false
	var belt_waiting := false
	var total_instances := 0
	var contact_prep: ContactShade.Prepared
	var done := false

	static var _chunk_native: Object  # a stateless ChunkBuildNative, shared by the worker threads
	static var _chunk_native_tried := false
	static var _chunk_native_mutex := Mutex.new()

	static func chunk_native() -> Object:
		_chunk_native_mutex.lock()
		if not _chunk_native_tried:
			_chunk_native_tried = true
			if OS.get_thread_caller_id() == OS.get_main_thread_id():
				NativeLibrary.ensure()
			if ClassDB.class_exists(&"ChunkBuildNative"):
				_chunk_native = ClassDB.instantiate(&"ChunkBuildNative")
		var out: Object = _chunk_native
		_chunk_native_mutex.unlock()
		return out

	static func pack_buffer(xforms: Array, colors: Array, custom: bool, upright: bool) -> PackedFloat32Array:
		var nat: Object = chunk_native()
		return nat.pack_buffer(xforms, colors, custom, upright) if nat != null else PackedFloat32Array()

	static func box_bounds(box: AABB, xforms: Array) -> AABB:
		var nat: Object = chunk_native()
		return nat.box_bounds(box, xforms) if nat != null else AABB()

	func run() -> void:
		for w: Want in wants:
			var n: int = w.xforms.size()
			if n > 0:
				if w.use_buf or w.pack_lod_buf:
					w.buf = pack_buffer(w.xforms, w.colors, w.custom, w.upright)
				if w.compute_bounds or w.use_buf:
					w.body_bounds = box_bounds(w.mesh_box, w.xforms)
					w.bounds_done = true
			if w.shadow_proxy != null:
				if n > 0:
					w.shadow_buf = pack_buffer(w.xforms, [], false, false)
					w.shadow_bounds = box_bounds(w.shadow_box, w.xforms)
					w.shadow_bounds_done = true
		contact_prep = ContactShade.prepare(rings, patch_reach)
		done = true


## Packs MultiMesh instance rows (3x4 transform, optional color, optional zeroed custom data).
static func pack_multimesh_buffer(xforms: Array, colors: Array, custom: bool, upright := false) -> PackedFloat32Array:
	return ChunkPrepJob.pack_buffer(xforms, colors, custom, upright)


## Rebuilds the entity MultiMeshes. `working` maps unit numbers to machine working state;
## `anim` (anim.gd) gives moving parts their current angle and glows their current activity.
## A MultiMesh drawn before is filled again in place (nothing new for the renderer to take on);
## new ones are added within `budget` (none: all at once), the rest by add_pending().
## With `until_usec` (a Time.get_ticks_usec() deadline) a build that runs past it stops part-way
## (`building`) and carries on where it was when world.gd calls resume_build(): a busy chunk's records
## took up to 10-24 ms in one frame while walking (docs/PERFORMANCE-AUDIT.md 4.7). The MultiMeshes
## drawn before stay until it is done.
func build_entities(protos: ProtoDB, working: Dictionary, anim: Anim = null, budget: Budget = null, until_usec := 0) -> void:
	await collect_entities(protos, working, until_usec)
	if _prep_pending == null:
		return
	var job := _prep_pending
	_prep_pending = null
	if chunk_mm_worker:
		job.run()
	await apply_prepared(job, working, anim, budget, until_usec)


## What a build's records' pass made for one side of the far merge: `keep` is drawn near and far, `merge`
## (FarChunks.merges true) only while the chunk isn't merged.
class DrawPart:
	var by_model := {}  # Mesh -> Array of Transform3D
	var recs_by_model := {}  # Mesh -> Array of [rec, proto type]
	var parts_by_model := {}  # Mesh -> Array of ModelLibrary.AnimPart
	var painted := {}  # [Mesh, Color] -> [Array of Transform3D, Array of [rec, proto type], parts]
	var cap_parts := {}  # belt end pieces' moving parts: [Mesh, index] -> [Array of Transform3D, Array of [rec, proto type], part]
	var cards := {}  # sprite stand-in Mesh -> Array of Transform3D
	var card_colors := {}  # sprite stand-in Mesh -> Array of Color (running, phase)
	var boxes: Array[Transform3D] = []
	var box_colors: Array[Color] = []
	var cones: Array[Transform3D] = []
	var cone_colors: Array[Color] = []
	var placeholder_keys := {}
	var rings: Array = []  # contact_shade.gd collect()
	var switchable := {}  # keys of belts and loaders a network can switch off
	var belt_kinds := {}  # belt Mesh -> its stand-in's kind (belt_lods.gd)
	var belt_lo := Vector2.INF
	var belt_hi := -Vector2.INF
	var waiting := false  # a model or picture of it still being made

	func is_empty() -> bool:
		return by_model.is_empty() and painted.is_empty() and cap_parts.is_empty() and cards.is_empty() \
			and boxes.is_empty() and cones.is_empty() and placeholder_keys.is_empty() and rings.is_empty() \
			and switchable.is_empty() and belt_kinds.is_empty()

	## Both sides as one (new Arrays where both have a model; neither side changed).
	static func joined(a: DrawPart, b: DrawPart) -> DrawPart:
		if b.is_empty():
			return a
		if a.is_empty():
			return b
		var out := DrawPart.new()
		out.by_model = a.by_model.duplicate()
		out.recs_by_model = a.recs_by_model.duplicate()
		out.parts_by_model = a.parts_by_model.duplicate()
		for m in b.by_model:
			if out.by_model.has(m):
				out.by_model[m] = (out.by_model[m] as Array) + (b.by_model[m] as Array)
				out.recs_by_model[m] = (out.recs_by_model[m] as Array) + (b.recs_by_model[m] as Array)
			else:
				out.by_model[m] = b.by_model[m]
				out.recs_by_model[m] = b.recs_by_model[m]
				out.parts_by_model[m] = b.parts_by_model[m]
		out.painted = a.painted.duplicate()
		for k in b.painted:
			if out.painted.has(k):
				var ea: Array = out.painted[k]
				var eb: Array = b.painted[k]
				out.painted[k] = [(ea[0] as Array) + (eb[0] as Array), (ea[1] as Array) + (eb[1] as Array), ea[2]]
			else:
				out.painted[k] = b.painted[k]
		out.cap_parts = a.cap_parts.duplicate()
		for k in b.cap_parts:
			if out.cap_parts.has(k):
				var ca: Array = out.cap_parts[k]
				var cb: Array = b.cap_parts[k]
				out.cap_parts[k] = [(ca[0] as Array) + (cb[0] as Array), (ca[1] as Array) + (cb[1] as Array), ca[2]]
			else:
				out.cap_parts[k] = b.cap_parts[k]
		out.cards = a.cards.duplicate()
		out.card_colors = a.card_colors.duplicate()
		for c in b.cards:
			if out.cards.has(c):
				out.cards[c] = (out.cards[c] as Array) + (b.cards[c] as Array)
				out.card_colors[c] = (out.card_colors[c] as Array) + (b.card_colors[c] as Array)
			else:
				out.cards[c] = b.cards[c]
				out.card_colors[c] = b.card_colors[c]
		out.boxes = a.boxes + b.boxes
		out.box_colors = a.box_colors + b.box_colors
		out.cones = a.cones + b.cones
		out.cone_colors = a.cone_colors + b.cone_colors
		out.placeholder_keys = a.placeholder_keys.merged(b.placeholder_keys)
		out.rings = a.rings + b.rings
		out.switchable = a.switchable.merged(b.switchable)
		out.belt_kinds = a.belt_kinds.merged(b.belt_kinds)
		out.belt_lo = a.belt_lo.min(b.belt_lo)
		out.belt_hi = a.belt_hi.max(b.belt_hi)
		out.waiting = a.waiting or b.waiting
		return out


## A build's records' pass (collect_cache), kept on the chunk (`draw_lists`) with what it was made from.
class DrawLists:
	var keep := DrawPart.new()
	var merge := DrawPart.new()
	var waiting := false  # a model still being made, merged or not
	var ore_near := {}
	var wall_cells: Array = []  # cliff_wall.gd cell()s: Nauvis's cliffs drawn as one wall
	var cliffs := 0
	## For the far gather (far_chunks.gd fill_from_lists): each record drawn with a model of its own, by
	## model: their transforms, their type and moving parts; and the records it reads one by one.
	var far_xf := {}
	var far_type := {}
	var far_parts := {}
	var far_slow: Array = []
	## What it was made from (ChunkView.lists_valid).
	var rev := -1
	var content_rev := -1
	var generation := -1
	var cards_generation := -1
	var cards_in_use := false
	var protos_id := 0
	var quality := ""
	var wall_on := false
	var warm_on := false
	var w_off := {}  # unit -> whether the state read was SWITCHED_OFF (switchable belts)
	var w_on := {}  # unit -> whether it read as working (placeholders' colour, cards' running)

	func complete() -> bool:
		return not (waiting or keep.waiting or merge.waiting)

	## A record drawn with `mesh` as its own model, for the far gather; one whose model another type
	## (or other moving parts) shares goes to far_slow.
	func far_note(mesh: Mesh, ptype: String, xform: Transform3D, parts: Array, rec) -> void:
		var t = far_type.get(mesh)
		if t == null:
			far_type[mesh] = ptype
			far_xf[mesh] = [xform]
			far_parts[mesh] = parts
		elif t == ptype and (is_same(far_parts[mesh], parts) or far_parts[mesh] == parts):
			(far_xf[mesh] as Array).append(xform)
		else:
			far_slow.append(rec)


## The last build's records' pass (collect_cache), or null.
var draw_lists: DrawLists
## Goes up when world.gd builds the chunk for a change in what it holds (not for its view alone).
var draw_rev := 0


## Whether `draw_lists` still hold what a records' pass would make now. `working` null: not asked
## (the far gather reads no states).
func lists_valid(protos: ProtoDB, working) -> bool:
	var l := draw_lists
	if l == null or l.rev != draw_rev or l.content_rev != content_rev or l.generation != ModelLibrary.generation \
			or l.protos_id != protos.get_instance_id() or l.cards_generation != SpriteStandins.generation \
			or l.cards_in_use != SpriteStandins.in_use() or l.quality != ModelLods.quality_name \
			or l.wall_on != CliffWall.on or l.warm_on != PipelineWarm.enabled:
		return false
	if working != null:
		var w: Dictionary = working
		for unit in l.w_off:
			if (int(w.get(unit, 0)) == Anim.SWITCHED_OFF) != bool(l.w_off[unit]):
				return false
		for unit in l.w_on:
			if (int(w.get(unit, 0)) == 1) != bool(l.w_on[unit]):
				return false
	return true


func _stamp_lists(l: DrawLists, protos: ProtoDB) -> void:
	l.rev = draw_rev
	l.content_rev = content_rev
	l.generation = ModelLibrary.generation
	l.protos_id = protos.get_instance_id()
	l.cards_generation = SpriteStandins.generation
	l.cards_in_use = SpriteStandins.in_use()
	l.quality = ModelLods.quality_name
	l.wall_on = CliffWall.on
	l.warm_on = PipelineWarm.enabled


## Reads entity records and resolves models/Wants on the main thread, storing the resulting
## ChunkPrepJob in `_prep_pending` so a worker (or inline run()) can pack buffers before apply_prepared().
## `reuse` (world.gd, a build for the view alone): the records' pass kept from the last build stands
## while it is valid (collect_cache, lists_valid).
func collect_entities(protos: ProtoDB, working: Dictionary, until_usec := 0, reuse := false) -> void:
	_until = until_usec
	build_serial += 1
	var my_serial := build_serial
	_prep_pending = null
	_held_prep = null
	pending.clear()

	ChunkPrepJob.chunk_native()  # made here on the main thread, before a worker packs with it
	var merged := FarChunks.skips(self)
	var lists: DrawLists
	if reuse and FarChunks.collect_cache and lists_valid(protos, working):
		lists = draw_lists
		count("lists_kept")
	else:
		lists = DrawLists.new()
		_stamp_lists(lists, protos)
		var whole := FarChunks.collect_cache
		var done: int = await _walk_records(lists, protos, working, merged and not whole, whole, my_serial)
		if done < 0:
			return
		count("lists_walked")
		if whole and lists.complete():
			draw_lists = lists
		elif whole:
			draw_lists = null
		cliff_count = lists.cliffs
		if not lists.wall_cells.is_empty():
			lists.wall_cells.sort_custom(func(a: Array, b: Array) -> bool: return int(a[3]) < int(b[3]))
		if _until > 0 and done > (0 if native_walk_extras else 16) and Time.get_ticks_usec() > _until:
			await _wait_for_more()  # the records are read: the MultiMeshes next time
			if retired or my_serial != build_serial:
				return
	cliff_count = lists.cliffs
	if not lists.wall_cells.is_empty() or wall.sig != 0:
		CliffWall.want(self, lists.wall_cells)
	var side: DrawPart = lists.keep if merged else DrawPart.joined(lists.keep, lists.merge)
	var by_model: Dictionary = side.by_model
	var recs_by_model: Dictionary = side.recs_by_model
	var parts_by_model: Dictionary = side.parts_by_model
	var painted: Dictionary = side.painted
	var frosted := {}
	if looks != null:
		var split: Array = looks.split_frozen(by_model, recs_by_model, parts_by_model, painted)
		by_model = split[0]
		recs_by_model = split[1]
		painted = split[2]
		frosted = split[3]
	var belt_kinds: Dictionary = side.belt_kinds
	var col_waiting_models: bool = lists.waiting or lists.keep.waiting or (not merged and lists.merge.waiting)
	var col_belt_models := {}
	var col_belt_waiting := false
	var t_wants := Time.get_ticks_usec()
	var wants: Array[Want] = []
	var model_i := 0
	for model in by_model:
		if native_walk_extras and _until > 0 and model_i > 0 and Time.get_ticks_usec() > _until:
			count("us_build_wants", Time.get_ticks_usec() - t_wants)
			await _wait_for_more()
			if retired or my_serial != build_serial:
				return
			t_wants = Time.get_ticks_usec()
		model_i += 1
		var model_recs: Array = recs_by_model[model]
		if not model_recs.is_empty() and str(model_recs[0][1]) == "inserter" and model is Mesh:
			_inserter_meshes[(model as Mesh).get_instance_id()] = true
		var glows := ModelLibrary.glows(model)
		var switches := _switches_in(model_recs, side.switchable)
		var places: Array = by_model[model]
		if looks != null and not model_recs.is_empty() and str(model_recs[0][1]) == "plant":
			places = looks.grown(places)
		var whole_want := _want(model, model, places, [], null, glows or not switches.is_empty(), model_recs, null, glows)
		whole_want.switches = switches
		whole_want.starts = true
		wants.append(whole_want)
		var parts: Array = parts_by_model[model]
		for i in parts.size():
			var part: ModelLibrary.AnimPart = parts[i]
			wants.append(_want([model, i], part.mesh, places, [], null, true, recs_by_model[model], part, true))
		# A turret with no bridge colour still inherits the player's current colour.
		if turret_color and not model_recs.is_empty() and TURRET_PAINT_TYPES.has(str(model_recs[0][1])):
			for j in range(wants.size() - parts.size() - 1, wants.size()):
				wants[j].paint = Color.WHITE
				wants[j].paint_from = -2000.0
		if belt_kinds.has(model):
			col_belt_models[model] = parts.size()
			var flat := BeltLods.stand_in(model, belt_kinds[model])
			if flat != null:
				var flat_want := _want([model, BeltLods.FLAT], flat, by_model[model], [], null, not switches.is_empty(), [], null, false)
				flat_want.switches = switches
				wants.append(flat_want)
			elif BeltLods.coming(model):
				col_belt_waiting = true
			if BeltLods.mid_enabled:
				var mid := BeltLods.mid_stand_in(model, belt_kinds[model])
				if mid != null:
					var mid_want := _want([model, BeltLods.MID], mid, by_model[model], [], null, not switches.is_empty(), [], null, false)
					mid_want.switches = switches
					wants.append(mid_want)
				elif BeltLods.coming_mid(model):
					col_belt_waiting = true
	for paint_key: Array in painted:
		wants.append_array(_painted_wants(paint_key, painted[paint_key]))
	for frost_key: Array in frosted:
		for w: Want in _painted_wants(frost_key, frosted[frost_key]):
			w.frost = 1.0
			wants.append(w)
	for key: Array in side.cap_parts:
		var entry: Array = side.cap_parts[key]
		var cap_part: ModelLibrary.AnimPart = entry[2]
		wants.append(_want(key, cap_part.mesh, entry[0], [], null, true, entry[1], cap_part, true))
	for card in side.cards:
		wants.append(_want(["card", card], card, side.cards[card], side.card_colors[card], null, false, [], null, false))
	if not side.boxes.is_empty():
		wants.append(_want("box", Visuals.box_mesh(), side.boxes, side.box_colors, Visuals.instance_material(), false, [], null, false))
	if not side.cones.is_empty():
		wants.append(_want("cone", Visuals.cone_mesh(), side.cones, side.cone_colors, Visuals.instance_material(), false, [], null, false))
	if native_walk_extras and _until > 0 and not wants.is_empty() and Time.get_ticks_usec() > _until:
		count("us_build_wants", Time.get_ticks_usec() - t_wants)
		await _wait_for_more()
		if retired or my_serial != build_serial:
			return
		t_wants = Time.get_ticks_usec()
	var wanted := {}
	var total_instances := 0
	var hold_ground := GroundHeight.holding()
	var w_i := 0
	var w_count := wants.size()
	for w in wants:
		wanted[w.key] = true
		if w.part == null and (w.key is String or (w.key is Array and w.key[0] is String)):
			w.starts = true  # cards, boxes, cones
		Anim.setup_part(w.part)  # main thread only: updates shared part bounds before worker packs
		w.upright = w.part != null and w.part.upright
		w.with_colors = not w.colors.is_empty()
		w.stride = 12 + (4 if w.with_colors else 0) + (4 if w.custom else 0)
		w.custom_off = 12 + (4 if w.with_colors else 0)
		var has_lods := _want_has_lods(w)
		_buf_mode(w, has_lods)
		w.compute_bounds = hold_ground and (ViewPriority.tight_cull or not w.group)
		if w.compute_bounds or w.use_buf:
			w.mesh_box = _mesh_box(w.mesh)
		var smodel: Mesh = w.mesh if _is_body(w) else (w.mesh if ModelLods.part_rests(w.part) else null)
		if smodel == null and ModelLods.part_has_levels(w.part):
			ModelLods.proxy_for(w.mesh)  # (asks for its levels; its shadow stays its own)
		if smodel != null:
			w.shadow_proxy = ModelLods.proxy_for(smodel)
			if w.shadow_proxy != null:
				w.shadow_key = w.key
				w.shadow_box = smodel.get_aabb()
		total_instances += w.xforms.size()
		w_i += 1
		if native_walk_extras and _until > 0 and w_i < w_count and (w_i & 7) == 0 and Time.get_ticks_usec() > _until:
			count("us_build_wants", Time.get_ticks_usec() - t_wants)
			await _wait_for_more()
			if retired or my_serial != build_serial:
				return
			hold_ground = GroundHeight.holding()
			t_wants = Time.get_ticks_usec()
	self.waiting_models = col_waiting_models
	belt_waiting = col_belt_waiting
	count("us_build_wants", Time.get_ticks_usec() - t_wants)

	var job := ChunkPrepJob.new()
	job.coord = coord
	job.serial = my_serial
	job.wants = wants
	job.wanted = wanted
	job.rings = side.rings
	job.patch_reach = ContactShade.patch_ring_reach()
	job.merged = merged
	job.placeholder_keys = side.placeholder_keys
	job.ore_near = lists.ore_near
	job.belt_models = col_belt_models
	job.has_belts = not col_belt_models.is_empty()
	if job.has_belts:
		job.belt_bounds = AABB(Vector3(side.belt_lo.x - 1.0, 0.0, side.belt_lo.y - 1.0), Vector3(side.belt_hi.x - side.belt_lo.x + 2.0, 1.0, side.belt_hi.y - side.belt_lo.y + 2.0))
	job.waiting_models = col_waiting_models
	job.belt_waiting = col_belt_waiting
	job.total_instances = total_instances
	if prep_deadline and _until > 0 and Time.get_ticks_usec() > _until:
		await _wait_for_more()
		if retired or my_serial != build_serial:
			return
	_prep_pending = job


## The records' pass of a build into `lists`: returns how many records it looked at, or -1 when a newer
## build (or the chunk's retirement) took over while it waited for more time. `filter_merged`: those a
## merged chunk leaves out are left out here (as before collect_cache). `whole`: none left out, each into
## `lists.keep` or `lists.merge`, and what the far gather needs noted.
func _walk_records(lists: DrawLists, protos: ProtoDB, working: Dictionary, filter_merged: bool, whole: bool, my_serial: int) -> int:
	var keep := lists.keep
	var mergeable := lists.merge
	var scattered := {}  # ore rock Mesh -> per rank, Array of [Transform3D, rec]
	var done := 0
	var t_recs := Time.get_ticks_usec()  # (--stutter-probe: the records' pass and the MultiMeshes' as c_us_*)
	var recs: Array = entities.values()
	var nat: Object = ChunkPrepJob.chunk_native()
	if nat == null:
		return 0
	var ctx: Array = [ModelLibrary.generation, working, PipelineWarm._seen_mesh, {}, _proto_row.bind(protos), Callable(FarChunks, &"merges")]
	var ext_scattered: Dictionary = scattered  # (--native-walk-ext: collect_rows adds the ore rocks of the tiles it takes)
	var ext_extras: Array = []
	var extras_ctx: Variant = null
	var shapes_on := _shapes_native() != null
	if shapes_on:
		_shape_tables(protos)
		ctx.append_array([_shapes, _shape_counts, 0])  # (collect_rows adds its hits to ctx[8])
		var ext_nat: Object = nat if (native_walk_ext and nat.has_method(&"walk_ext")) else null
		if ext_nat != null:
			# (ctx[9..12]: collect_rows only; the walk job's ctx stops at its shapes) trees' and rocks' templates, the yaw
			# table (empty until made: the ore rocks and trees wait for it), the ore rocks' list, the pieces still to add.
			yaw_table()
			ctx.append_array([_tree_shapes, _yaw_table, ext_scattered, ext_extras])
			if native_walk_extras and nat.has_method(&"walk_extras"):
				extras_ctx = [_get_dir_bases(), ModelLibrary.BELT_END_FACING, {}, _cover_row.bind(protos), {}, _belt_end_row.bind(protos)]
		elif tree_shape and not _tree_shapes.is_empty() and not yaw_table().is_empty():
			ctx.append_array([_tree_shapes, _yaw_table, null, null])
		else:
			ctx.append_array([null, null, null, null])
	else:
		ctx.append_array([null, null, 0, null, null, null, null])
	ctx.append_array([build_rec_cache, whole, filter_merged, turret_color, extras_ctx])

	var kp: Array = [keep.by_model, keep.recs_by_model, keep.parts_by_model, keep.switchable, keep.belt_kinds, keep.rings, keep.belt_lo, keep.belt_hi, keep.painted, keep.cap_parts]
	var mp: Array = [mergeable.by_model, mergeable.recs_by_model, mergeable.parts_by_model, mergeable.switchable, mergeable.belt_kinds, mergeable.rings, mergeable.belt_lo, mergeable.belt_hi, mergeable.painted, mergeable.cap_parts]
	var fp: Array = [lists.w_off, lists.far_xf, lists.far_type, lists.far_parts, lists.far_slow]
	var n: int = recs.size()
	# --build-walk-worker (walk-t5): the rows made on a job thread from a snapshot of the records, merged below.
	var walk: Object = null
	var walk_stamp: Array = []
	if whole and build_rec_cache and _walk_job_ok(n):
		var t_snap := Time.get_ticks_usec()
		_walk_end(_walk_id)  # (an earlier build's, superseded while it waited)
		walk = ClassDB.instantiate(&"ChunkWalkNative")
		walk_stamp = _walk_stamp(protos, shapes_on)
		var wctx: Array = ctx.slice(0, 6)
		if shapes_on:
			wctx.append_array(_shape_copies())  # (the job reads copies: main adds templates while it runs)
		# Read a slice at a time, the deadline between (a 5,000-record chunk was ~10 ms in one call).
		var s_at := 0
		while s_at < n:
			var s_to := mini(s_at + collect_slice(), n)
			walk.snapshot(recs, wctx, s_at, s_to)
			s_at = s_to
			if _until > 0 and s_at < n and Time.get_ticks_usec() > _until:
				count("us_walk_snap", Time.get_ticks_usec() - t_snap)
				count("us_build_recs", Time.get_ticks_usec() - t_recs)
				await _wait_for_more()
				if retired or my_serial != build_serial:
					walk.unmark()
					return -1
				t_recs = Time.get_ticks_usec()
				t_snap = t_recs
		var id := JobPool.submit(Callable(walk, &"run"), JobPool.NEAR, "chunk walk", walk)
		_walk_id = id
		_walk_frame = Engine.get_process_frames()
		_walk_jobs_live += 1
		count("us_walk_snap", Time.get_ticks_usec() - t_snap)
		count("walk_jobs")
		count("walk_job_recs", int(walk.size()))
		if _until > 0:
			while not JobPool.is_done(id):
				if _walk_stuck():
					JobPool.wait(id)  # still queued (behind model reads on a small pool): run here now
					count("walk_inline")
					break
				count("us_build_recs", Time.get_ticks_usec() - t_recs)
				await _wait_for_more()  # (world.gd resumes it once the job is done: walk_waiting)
				if retired or my_serial != build_serial:
					_walk_end(id)
					walk.unmark()  # (the job done or not: only the records read)
					return -1
				t_recs = Time.get_ticks_usec()
		else:
			var t_wait := Time.get_ticks_usec()
			JobPool.wait(id)  # no deadline (tests, benches): done now
			count("us_walk_wait", Time.get_ticks_usec() - t_wait)
			t_recs += Time.get_ticks_usec() - t_wait
		_walk_end(id)
		if not walk.has_run() or not _walk_same(protos, shapes_on, walk_stamp):
			walk.unmark()
			walk = null  # new models, prototypes or packs while it ran: every slice walked live, as before
			count("walk_stale")
	var extras_stamp: Array = []
	if extras_ctx != null:
		extras_stamp = [ModelLibrary.generation, ModelLibrary.layout_generation, ModelLibrary.ModelPacks.version, ModelLibrary.ModelPacks.is_ready(), PipeCovers.enabled]
	var at := 0
	while at < n:
		var to := mini(at + collect_slice(), n)
		# Read live right before each slice, as _walk_rec reads them: models or a pack choice may have landed
		# in a wait or in the slow records' _walk_rec since the last one.
		if int(ctx[0]) != ModelLibrary.generation:
			(ctx[3] as Dictionary).clear()  # proto rows (ores' rock meshes, ready state) went stale with the models
		if extras_ctx != null:
			var cur_extras_stamp: Array = [ModelLibrary.generation, ModelLibrary.layout_generation, ModelLibrary.ModelPacks.version, ModelLibrary.ModelPacks.is_ready(), PipeCovers.enabled]
			if cur_extras_stamp != extras_stamp:
				((extras_ctx as Array)[2] as Dictionary).clear()
				((extras_ctx as Array)[4] as Dictionary).clear()
				extras_stamp = cur_extras_stamp
		ctx[0] = ModelLibrary.generation
		ctx[2] = PipelineWarm._seen_mesh
		if shapes_on:
			_shape_tables(protos)  # (cleared in place when the models changed)
		var t_nat := Time.get_ticks_usec() if Probing.on else 0
		var slow: PackedInt32Array
		if walk != null and not _walk_same(protos, shapes_on, walk_stamp):
			walk.unmark()
			walk = null
			count("walk_stale")
		if walk != null:
			var t_merge := Time.get_ticks_usec()
			slow = walk.merge(at, to, [working, PipelineWarm._seen_mesh, ctx[5]], kp, mp, fp)
			if walk.failed():
				walk = null  # a record of this slice changed since the snapshot: this slice and the rest live
				count("walk_stale")
			count("us_walk_merge", Time.get_ticks_usec() - t_merge)
		if walk == null:
			slow = nat.collect_rows(recs, at, to, ctx, kp, mp, fp)
		if Probing.on:
			count("us_walk_native", Time.get_ticks_usec() - t_nat)
			count("walk_slow_recs", slow.size())
		keep.belt_lo = kp[6]
		keep.belt_hi = kp[7]
		mergeable.belt_lo = mp[6]
		mergeable.belt_hi = mp[7]
		if not ext_extras.is_empty():
			var ext_n: int = ext_extras.size()
			var ext_k := 0
			var ext_every := 3 if slice_tight else 15
			for e: Array in ext_extras:
				var defer_mask: int = int(e[3]) if e.size() >= 4 else 15
				_walk_extras(e[0], e[1], int(e[2]) == 1, whole, lists, protos, defer_mask)
				ext_k += 1
				if native_walk_extras and _until > 0 and ext_k < ext_n and (ext_k & ext_every) == 0 and Time.get_ticks_usec() > _until:
					count("us_build_recs", Time.get_ticks_usec() - t_recs)
					await _wait_for_more()
					if retired or my_serial != build_serial:
						if walk != null:
							walk.unmark()
						return -1
					t_recs = Time.get_ticks_usec()
			count("walk_ext_extras", ext_n)
			ext_extras.clear()
		if native_walk_extras and _until > 0 and not slow.is_empty() and Time.get_ticks_usec() > _until:
			count("us_build_recs", Time.get_ticks_usec() - t_recs)
			await _wait_for_more()
			if retired or my_serial != build_serial:
				if walk != null:
					walk.unmark()
				return -1
			t_recs = Time.get_ticks_usec()
		var k := 0
		var every := 3 if slice_tight else 15
		for i in slow:
			var t_sl := Time.get_ticks_usec() if Probing.on else 0
			_walk_rec(recs[i], lists, protos, working, filter_merged, whole, scattered)
			if Probing.on:
				_probe_slow(recs[i], protos, t_sl)
			k += 1
			if _until > 0 and (k & every) == 0 and Time.get_ticks_usec() > _until:
				count("us_build_recs", Time.get_ticks_usec() - t_recs)
				await _wait_for_more()
				if retired or my_serial != build_serial:
					return -1
				t_recs = Time.get_ticks_usec()
		kp[6] = keep.belt_lo
		kp[7] = keep.belt_hi
		mp[6] = mergeable.belt_lo
		mp[7] = mergeable.belt_hi
		done += to - at
		at = to
		if _until > 0 and at < n and Time.get_ticks_usec() > _until:
			count("us_build_recs", Time.get_ticks_usec() - t_recs)
			await _wait_for_more()
			if retired or my_serial != build_serial:
				return -1
			t_recs = Time.get_ticks_usec()
	count("native_collect_recs", n)
	if shapes_on:
		count("walk_shape_hits", int(ctx[8]) + (int(walk.hits()) if walk != null else 0))
	count("us_build_recs", Time.get_ticks_usec() - t_recs)
	_finish_scattered(lists, scattered)
	return done


static func _finish_scattered(lists: DrawLists, scattered: Dictionary) -> void:
	var keep := lists.keep
	for rock: Mesh in scattered:
		if not keep.by_model.has(rock):
			keep.by_model[rock] = []
			keep.recs_by_model[rock] = []
			keep.parts_by_model[rock] = []
		var ranks: Array = scattered[rock]
		for rank in ranks.size():
			for entry: Array in ranks[rank]:
				keep.by_model[rock].append(entry[0])
				keep.recs_by_model[rock].append([entry[1], "resource"])
			if rank == 0:
				lists.ore_near[rock] = (keep.by_model[rock] as Array).size()


## Whether this build's records' pass goes to a walk job (--build-walk-worker; walk-t5): a chunk's first.
func _walk_job_ok(n: int) -> bool:
	var first := not _walked
	_walked = true
	# Only a chunk's first walk (coming into view: its records new, mostly shape hits); later ones (a change, its
	# records cached) are as cheap on the main thread as the snapshot and merge, and needn't wait a frame.
	if not first or not build_walk_worker or walk_inline or n < WALK_JOB_MIN or _walk_jobs_live >= WALK_JOBS_MAX:
		return false
	if not JobPool.native():
		return false  # (--job-pool=off: a WorkerThreadPool task can't be let go before it ends)
	if not _walk_class_tried:
		_walk_class_tried = true
		_walk_class = ClassDB.class_exists(&"ChunkWalkNative")  # an older DLL: as before
	return _walk_class


static var _walk_class := false
static var _walk_class_tried := false


## What a walk job's rows were made from: the models, the shape tables' stamp (_shape_tables replaces it when they
## change) and the pipelines known warm (a new save's); _walk_same says whether it still holds.
func _walk_stamp(protos: ProtoDB, shapes_on: bool) -> Array:
	if shapes_on:
		_shape_tables(protos)
	return [ModelLibrary.generation, _shapes_stamp if shapes_on else null, PipelineWarm._seen_mesh]


func _walk_same(protos: ProtoDB, shapes_on: bool, stamp: Array) -> bool:
	var now := _walk_stamp(protos, shapes_on)
	return int(now[0]) == int(stamp[0]) and is_same(now[1], stamp[1]) and is_same(now[2], stamp[2])


## Copies of the shape tables for a walk job ([shapes, counts]), made again only when they changed: templates are
## only added (_note_shape, counted in _shapes_rev) or the tables emptied (_shape_tables), so a copy handed to a job
## is never changed after.
static func _shape_copies() -> Array:
	if _copy_rev != _shapes_rev or _copy_sizes != Vector2i(_shapes.size(), _shape_counts.size()):
		_shapes_copy = _shapes.duplicate()
		_counts_copy = _shape_counts.duplicate()
		_copy_rev = _shapes_rev
		_copy_sizes = Vector2i(_shapes.size(), _shape_counts.size())
	return [_shapes_copy, _counts_copy]


static var _shapes_rev := 0
static var _shapes_copy := {}
static var _counts_copy := {}
static var _copy_rev := -1
static var _copy_sizes := Vector2i(-1, -1)


## Lets the walk job `id` go (main thread): a running one is dropped once done (JobPool.release).
func _walk_end(id: int) -> void:
	if id < 0 or id != _walk_id:
		return
	JobPool.release(id)
	_walk_id = -1
	_walk_jobs_live -= 1


## world.gd: this chunk's build waits for its walk job, not yet done (it isn't resumed, and costs no build budget).
func walk_waiting() -> bool:
	return _walk_id >= 0 and not JobPool.is_done(_walk_id) and not _walk_stuck()


## The walk job still queued WALK_STUCK_FRAMES frames after it was handed over: the build runs it on the main thread.
func _walk_stuck() -> bool:
	return Engine.get_process_frames() - _walk_frame >= WALK_STUCK_FRAMES and not JobPool.started(_walk_id)


## A record's part of the records' pass (_walk_records; collect_rows hands those it doesn't take here).
func _walk_rec(rec, lists: DrawLists, protos: ProtoDB, working: Dictionary, filter_merged: bool, whole: bool, scattered: Dictionary) -> void:
	var keep := lists.keep
	var mergeable := lists.merge
	var proto: ProtoDB.EntityProto = protos.entity(rec.proto_id)
	if proto == null or rec.extra.has("gh") or rec.extra.has("tg") or ModelLibrary.hidden(proto.name):
		return  # ghosts (and tile ghosts) are drawn by ghosts.gd
	if rec.extra.has("hid"):
		return  # a belt the build of an underground pair mines, until the game says so (predicted.gd clear_run)
	if proto.type == "cliff":
		lists.cliffs += 1
		if CliffWall.covers(proto.name, rec.extra):
			var wcell := CliffWall.cell(rec.pos, rec.fixed, str(rec.extra["co"]))
			if not wcell.is_empty():
				lists.wall_cells.append(wcell)
				# (Its piece still loaded: a far merge draws it, far_chunks.gd.)
				ModelLibrary.resolve_entity(proto.name, proto.type, rec.extra, rec.dir)
				if whole:
					lists.far_slow.append(rec)
				return
	if ModelLibrary.REMNANT_TYPES.has(proto.type):
		var remnant := _remnant(protos, proto, rec)
		if remnant.is_empty():
			lists.waiting = true
			return
		var rmesh: Mesh = remnant[0]
		var rp := keep
		if whole:
			lists.far_slow.append(rec)
			if FarChunks.merges(proto.type, rmesh):
				rp = mergeable
		elif filter_merged and FarChunks.merges(proto.type, rmesh):
			return
		if not PipelineWarm.mesh_ready(rmesh):
			rp.waiting = true  # its pipelines compiling (pipeline_warm.gd): drawn in a moment
			return
		if not rp.by_model.has(rmesh):
			rp.by_model[rmesh] = []
			rp.recs_by_model[rmesh] = []
			rp.parts_by_model[rmesh] = []
		rp.by_model[rmesh].append(remnant[1])
		rp.recs_by_model[rmesh].append([rec, proto.type])
		return
	if proto.type == "resource" and ModelLibrary.ore_staged(proto.name):
		var rocks: Variant = ModelLibrary.ore_rocks(proto.name)
		if rocks == null:
			lists.waiting = true
			return
		if not (rocks as Array).is_empty():
			if whole:
				lists.far_slow.append(rec)
			if not _scatter_ore(rec, proto.name, rocks, scattered):
				lists.waiting = true
			return
	var under_open: bool = proto.type == "pipe-to-ground" and (int(rec.extra.get("pc", 0)) & (1 << ((int(rec.dir) >> 2) & 3))) == 0
	var has_rec_cache: bool = "cache_gen" in rec
	if build_rec_cache and has_rec_cache and int(rec.cache_gen) == ModelLibrary.generation and rec.cache_mesh != null \
			and not rec.extra.has("cb") and not (rec.extra.has("fa") and proto.type == "mining-drill") \
			and not (is_painted_type(proto.type) and rec.extra.has("col")) \
			and ((native_walk_extras and native_walk_ext) or (rec.covers == 0 and rec.belt_ends == 0 and not under_open)):
		var cmesh: Mesh = rec.cache_mesh
		var cp := keep
		if whole:
			if FarChunks.merges(proto.type, cmesh):
				cp = mergeable
		elif filter_merged and FarChunks.merges(proto.type, cmesh):
			return
		if not PipelineWarm.model_ready(cmesh, proto.name, proto.type, rec.extra, rec.dir):
			cp.waiting = true
			return
		if not cp.by_model.has(cmesh):
			cp.by_model[cmesh] = []
			cp.recs_by_model[cmesh] = []
			cp.parts_by_model[cmesh] = rec.cache_parts
		var cxform: Transform3D = rec.cache_xform
		cp.by_model[cmesh].append(cxform)
		cp.recs_by_model[cmesh].append([rec, proto.type])
		if ModelLibrary.resolve_memo and rec.cache_rings is Array:
			cp.rings.append_array(rec.cache_rings)  # its contact rings, as the build that resolved it made them
		else:
			ContactShade.collect(cp.rings, proto.name, proto.type, cmesh, cxform, proto.box_min, proto.box_max, Vector2(proto.tile_size))
		if Anim.SWITCHABLE_TYPES.has(proto.type) and not rec.extra.has("r") and not rec.extra.has("g"):
			var c_off := int(working.get(rec.unit, 0)) == Anim.SWITCHED_OFF
			if whole:
				lists.w_off[rec.unit] = c_off
			if c_off:
				cp.switchable[rec.key] = true
		elif Anim.SWITCHABLE_TYPES.has(proto.type):
			cp.switchable[rec.key] = true
		if rec.cache_is_belt:
			cp.belt_kinds[cmesh] = rec.cache_belt_kind
			cp.belt_lo = cp.belt_lo.min(rec.pos)
			cp.belt_hi = cp.belt_hi.max(rec.pos)
		if rec.covers != 0 or under_open:
			if _add_covers(rec, proto, cxform, cp.by_model, cp.recs_by_model, cp.parts_by_model):
				cp.waiting = true
		if rec.belt_ends != 0:
			if _add_belt_ends(rec, proto, cxform, cp.by_model, cp.recs_by_model, cp.parts_by_model, cp.cap_parts):
				cp.waiting = true
		if whole and cp == mergeable:  # (the far gather reads only what merges)
			if rec.belt_ends != 0:
				lists.far_slow.append(rec)
			else:
				lists.far_note(cmesh, proto.type, cxform, rec.cache_parts, rec)
		return
	var t_ready := Time.get_ticks_usec() if Probing.on else 0
	var resolved := ModelLibrary.resolve_entity(proto.name, proto.type, rec.extra, rec.dir)
	if Probing.on:
		Probing.add("cb_ready", t_ready)  # (--stutter-probe: the models asked for, w_cb_ready)
	if not resolved[0]:
		lists.waiting = true  # nothing drawn until its model is made (no placeholder popping up)
		return
	var mesh: Mesh = resolved[1]
	var p := keep
	if whole:
		if FarChunks.merges(proto.type, mesh):
			p = mergeable
	elif filter_merged and FarChunks.merges(proto.type, mesh):
		return
	if mesh != null and not PipelineWarm.model_ready(mesh, proto.name, proto.type, rec.extra, rec.dir):
		p.waiting = true  # its pipelines compiling (pipeline_warm.gd): drawn in a moment, not in a frozen frame
		return
	if mesh != null and is_painted_type(proto.type) and rec.extra.get("col") is Array and rec.extra["col"].size() >= 3:
		var col: Array = rec.extra["col"]
		var paint_key := [mesh, Color8(int(col[0]), int(col[1]), int(col[2]))]
		if not p.painted.has(paint_key):
			p.painted[paint_key] = [[], [], resolved[2]]
		var pxform := _model_transform(proto, rec)
		p.painted[paint_key][0].append(pxform)
		p.painted[paint_key][1].append([rec, proto.type])
		if whole and p == mergeable:
			lists.far_note(mesh, proto.type, pxform, resolved[2], rec)
		if native_walk_extras and native_walk_ext and build_rec_cache and has_rec_cache \
				and not VARIED_TYPES.has(proto.type) and not rec.extra.has(ModelLibrary.PACK_KEY) \
				and PipelineWarm._seen_mesh.has(mesh):
			_note_shape(rec, proto, protos, mesh, resolved[2], false, "")
		return
	if mesh != null:
		var mparts: Array = resolved[2]
		var mxform: Transform3D = _model_transform(proto, rec)
		if not p.by_model.has(mesh):
			p.by_model[mesh] = []
			p.recs_by_model[mesh] = []
			p.parts_by_model[mesh] = mparts
		p.by_model[mesh].append(mxform)
		p.recs_by_model[mesh].append([rec, proto.type])
		var own_rings: Array = []
		ContactShade.collect(own_rings, proto.name, proto.type, mesh, mxform, proto.box_min, proto.box_max, Vector2(proto.tile_size))
		p.rings.append_array(own_rings)
		if Anim.SWITCHABLE_TYPES.has(proto.type) and not rec.extra.has("r") and not rec.extra.has("g"):
			var m_off := int(working.get(rec.unit, 0)) == Anim.SWITCHED_OFF
			if whole:
				lists.w_off[rec.unit] = m_off
			if m_off:
				p.switchable[rec.key] = true
		elif Anim.SWITCHABLE_TYPES.has(proto.type):
			p.switchable[rec.key] = true
		var is_belt: bool = BeltLods.TYPES.has(proto.type)
		var belt_kind: String = BeltLods.kind_of(proto.type, rec.extra) if is_belt else ""
		if is_belt:
			p.belt_kinds[mesh] = belt_kind
			p.belt_lo = p.belt_lo.min(rec.pos)
			p.belt_hi = p.belt_hi.max(rec.pos)
		if build_rec_cache and has_rec_cache and not rec.extra.has("cb") \
				and not (rec.extra.has("fa") and proto.type == "mining-drill") \
				and ((native_walk_extras and native_walk_ext) or (rec.covers == 0 and rec.belt_ends == 0 and not under_open)):
			rec.cache_gen = ModelLibrary.generation
			rec.cache_mesh = mesh
			rec.cache_parts = mparts
			rec.cache_xform = mxform
			rec.cache_is_belt = is_belt
			rec.cache_belt_kind = belt_kind
			rec.cache_rings = own_rings
			rec.cache_row = [mesh, mparts, mxform, is_belt, belt_kind, own_rings]
			if not VARIED_TYPES.has(proto.type) and not rec.extra.has(ModelLibrary.PACK_KEY) \
					and ((native_walk_extras and native_walk_ext) or not (is_painted_type(proto.type) and rec.extra.has("col"))) \
					and PipelineWarm._seen_mesh.has(mesh):
				_note_shape(rec, proto, protos, mesh, mparts, is_belt, belt_kind)
			elif not is_belt and not rec.extra.has(ModelLibrary.PACK_KEY) \
					and rec.covers == 0 and rec.belt_ends == 0 and not under_open \
					and (tree_shape and proto.type == "tree" or native_walk_ext and (proto.type == "simple-entity" \
					or proto.type == "resource" and not ModelLibrary.ore_staged(proto.name))) \
					and PipelineWarm._seen_mesh.has(mesh):
				_note_tree_shape(rec, proto, protos, mesh, mparts)
		elif native_walk_ext and build_rec_cache and has_rec_cache and not VARIED_TYPES.has(proto.type) \
				and not rec.extra.has(ModelLibrary.PACK_KEY) \
				and ((native_walk_extras and native_walk_ext) or not (is_painted_type(proto.type) and rec.extra.has("col"))) \
				and PipelineWarm._seen_mesh.has(mesh):
			# A record with covers, belt ends, cb, fa, or an open end: its own row's template as any (collect_rows adds its row).
			_note_shape(rec, proto, protos, mesh, mparts, is_belt, belt_kind)
		if rec.extra.has("cb"):
			if _add_cargo_pieces(rec, mxform, p.by_model, p.recs_by_model, p.parts_by_model):
				p.waiting = true
		if rec.extra.has("fa") and proto.type == "mining-drill":
			if _add_wet(rec, proto, mxform, p.by_model, p.recs_by_model, p.parts_by_model):
				p.waiting = true
		if rec.covers != 0 or under_open:
			if _add_covers(rec, proto, mxform, p.by_model, p.recs_by_model, p.parts_by_model, lists if whole and p == mergeable else null):
				p.waiting = true
		if rec.belt_ends != 0:
			if _add_belt_ends(rec, proto, mxform, p.by_model, p.recs_by_model, p.parts_by_model, p.cap_parts):
				p.waiting = true
		if whole and p == mergeable:
			if rec.extra.has("cb") or rec.belt_ends != 0:
				lists.far_slow.append(rec)  # (cargo pieces and belt ends: far_chunks.gd _gather)
			else:
				lists.far_note(mesh, proto.type, mxform, mparts, rec)
		return
	# No model: the entity's own picture from the bridge's list (a mod's building), else a box.
	if whole:
		lists.far_slow.append(rec)
		lists.w_on[rec.unit] = int(working.get(rec.unit, 0)) == 1
	var t_card := Time.get_ticks_usec() if Probing.on else 0
	var card := SpriteStandins.card(proto.name, rec.dir, proto.size(), proto.type) if proto.type != "resource" else null
	if Probing.on:
		Probing.add("cb_card", t_card)
	if card == null and SpriteStandins.coming(proto.name, rec.dir):
		p.waiting = true  # drawn once its picture is composed, not as a box first
		return
	if card != null and not PipelineWarm.mesh_ready(card, Switches.pipe_warm_complete()):
		p.waiting = true
		return
	if card == null and proto.type != "resource" and SpriteStandins.in_use():
		return  # with a graphics list, no boxes or cones: only pictures (owner's choice)
	p.placeholder_keys[rec.key] = true
	var height := Visuals.height_for(proto)
	if proto.type == "resource":
		height = Visuals.resource_height(int(rec.extra.get("a", 1000)))
	if card != null:
		if not p.cards.has(card):
			p.cards[card] = []
			p.card_colors[card] = []
		p.cards[card].append(SpriteStandins.transform(rec.pos))
		# Animated while the machine works (or always, for what isn't a machine); trees stay still.
		var running: bool = not VARIED_TYPES.has(proto.type) and (int(working.get(rec.unit, 0)) == 1 or not SpriteStandins.WORKING_TYPES.has(proto.type))
		p.card_colors[card].append(SpriteStandins.instance_color(running, rec.pos))
		return  # the picture alone: it casts its own shadow (a box under it read as a slab)
	var color := ModelLibrary.NEUTRAL_COLOR if ModelLibrary.NEUTRAL_PROTOS.has(proto.name) else proto.color
	if working.get(rec.unit, 0) == 1:
		color = color.lightened(0.35)
	var xform := Visuals.placeholder_transform(proto, rec.pos, rec.dir, height)
	if Visuals.is_cone(proto):
		p.cones.append(xform)
		p.cone_colors.append(color)
	else:
		p.boxes.append(xform)
		p.box_colors.append(color)


## ChunkBuildNative with the shape keys (--walk-shape, perf-w4-walk), or null (switched off, or an older DLL).
static func _shapes_native() -> Object:
	if not walk_shape:
		return null
	if not _shape_nat_tried:
		_shape_nat_tried = true
		var nat: Object = ChunkPrepJob.chunk_native()
		if nat != null and nat.has_method(&"shape_key") and nat.has_method(&"collect_rows"):
			_shape_nat = nat
	return _shape_nat


## The shape tables emptied (in place) when what made their templates changed: the models (generation, and the
## layout: placed()'s sources found again), the prototypes (the DB, and its version: world.protos is one ProtoDB
## that a new welcome clears and refills, maybe under other ids) or the packs (their variants, a pack's readiness).
static func _shape_tables(protos: ProtoDB) -> void:
	var stamp := [ModelLibrary.generation, ModelLibrary.layout_generation, protos.get_instance_id(), protos.version,
			ModelLibrary.ModelPacks.version, ModelLibrary.ModelPacks.is_ready(), ContactShade.nature_enabled, ContactShade.box_shape]
	if stamp != _shapes_stamp:
		_shapes.clear()
		_shape_counts.clear()
		_tree_shapes.clear()
		_shapes_stamp = stamp
		_shapes_rev += 1


## A resolved record's shape template kept for collect_rows (_walk_rec, where it fills the record cache): its
## transform (ModelLibrary.placed) and contact rings made at the origin, which collect_rows moves to a record's
## place. Nothing for a record whose extra holds a key that may change its model (shape_base -1).
static func _note_shape(rec, proto: ProtoDB.EntityProto, protos: ProtoDB, mesh: Mesh, parts: Array, is_belt: bool, belt_kind: String) -> void:
	var nat := _shapes_native()
	if nat == null:
		return
	var wx: bool = native_walk_extras and native_walk_ext and nat.has_method(&"walk_extras")
	var allow_col: bool = wx and is_painted_type(proto.type)
	var base: int = nat.shape_base(rec, false, true, allow_col, true) if wx else nat.shape_base(rec)
	if base < 0:
		return
	_shape_tables(protos)
	var n := ModelLibrary.variant_count(proto.name, proto.type, rec.extra, rec.dir)
	var key: int = nat.shape_key(rec, n, false, true, allow_col, true) if wx else nat.shape_key(rec, n)
	if key < 0 or _shapes.has(key):
		return
	_shape_counts[base] = n
	_shapes_rev += 1
	var x0 := _placed(proto, rec, Vector3.ZERO)
	var rings0: Array = []
	ContactShade.collect(rings0, proto.name, proto.type, mesh, x0, proto.box_min, proto.box_max, Vector2(proto.tile_size))
	_shapes[key] = [mesh, parts, x0, is_belt, belt_kind, rings0]


static var _dir_bases: Array = []


## The 16 direction turn bases built by the engine's Basis(Vector3.UP, Wire.direction_yaw(d)) for bit-identical native pieces.
static func _get_dir_bases() -> Array:
	if _dir_bases.is_empty():
		_dir_bases.resize(16)
		for d in 16:
			_dir_bases[d] = Basis(Vector3.UP, Wire.direction_yaw(d))
	return _dir_bases


## --native-walk-extras: resolves a record's pipe cover mesh for collect_rows' piece table.
## Returns Mesh when ready and warm, null when no cover applies, or false while loading/warming (defer to _walk_extras).
static func _cover_row(rec, pid: int, protos: ProtoDB) -> Variant:
	var proto: ProtoDB.EntityProto = protos.entity(pid)
	if proto == null:
		return null
	var name := PipeCovers.model_for(ModelLibrary.drawing_pack(proto.name, proto.type, rec.extra, rec.dir), proto.name)
	if name == "":
		return null
	if not ModelLibrary.ready(name):
		return false
	if name.begins_with(PipeCovers.ENDING + "@") and not ModelLibrary.ready(PipeCovers.STRAIGHT + name.substr(PipeCovers.ENDING.length())):
		return false
	var made := PipeCovers.cover(name, func(n: String) -> Mesh: return ModelLibrary.mesh_for(n))
	if made.is_empty():
		return null
	var mesh: Mesh = made[0]
	if not PipelineWarm.mesh_ready(mesh):
		return false
	return mesh


## --native-walk-extras: resolves a prototype's belt-end start/end piece meshes and moving parts for collect_rows.
## Returns [start_state, start_mesh, start_parts, end_state, end_mesh, end_parts] (0=none, 1=ready, 2=not ready, 3=unknown).
static func _belt_end_row(pid: int, need_mask: int, protos: ProtoDB) -> Array:
	var proto: ProtoDB.EntityProto = protos.entity(pid)
	if proto == null:
		return [0, null, [], 0, null, []]
	var family := ModelLibrary.belt_end_family(proto.name, proto.type)
	var out: Array = [0, null, [], 0, null, []]
	var ends: Array = [[0, 1, "-start"], [3, 2, "-end"]]
	for item: Array in ends:
		var base_i: int = int(item[0])
		var bit: int = int(item[1])
		var suffix: String = str(item[2])
		if ModelLibrary._source("transport-belt" + suffix) == "":
			continue
		var piece: String = family + suffix
		if ModelLibrary._cache.has(piece):
			var mesh: Mesh = ModelLibrary.mesh_for(piece)
			if mesh != null:
				out[base_i] = 1
				out[base_i + 1] = mesh
				out[base_i + 2] = ModelLibrary.parts_for(piece)
		elif (need_mask & bit) != 0:
			if not ModelLibrary.ready(piece):
				out[base_i] = 2
			else:
				var mesh: Mesh = ModelLibrary.mesh_for(piece)
				if mesh != null:
					out[base_i] = 1
					out[base_i + 1] = mesh
					out[base_i + 2] = ModelLibrary.parts_for(piece)
		else:
			out[base_i] = 3
	return out


## --native-walk-ext: what _walk_rec adds after a record's own model for a record collect_rows took without it: the
## pipe covers and the belt end pieces (`xform` the model's transform, `merged` the side its model is on, `mask` the
## deferred piece bits: 1=cb, 2=fa, 4=covers, 8=belt_ends).
func _walk_extras(rec, xform: Transform3D, merged: bool, whole: bool, lists: DrawLists, protos: ProtoDB, mask: int = 15) -> void:
	var proto: ProtoDB.EntityProto = protos.entity(rec.proto_id)
	var p := lists.merge if merged else lists.keep
	if (mask & 1) != 0 and rec.extra.has("cb"):
		if _add_cargo_pieces(rec, xform, p.by_model, p.recs_by_model, p.parts_by_model):
			p.waiting = true
	if (mask & 2) != 0 and rec.extra.has("fa") and proto.type == "mining-drill":
		if _add_wet(rec, proto, xform, p.by_model, p.recs_by_model, p.parts_by_model):
			p.waiting = true
	if (mask & 4) != 0:
		var under_open: bool = proto.type == "pipe-to-ground" and (int(rec.extra.get("pc", 0)) & (1 << ((int(rec.dir) >> 2) & 3))) == 0
		if rec.covers != 0 or under_open:
			if _add_covers(rec, proto, xform, p.by_model, p.recs_by_model, p.parts_by_model, lists if whole and merged else null):
				p.waiting = true
	if (mask & 8) != 0 and rec.belt_ends != 0:
		if _add_belt_ends(rec, proto, xform, p.by_model, p.recs_by_model, p.parts_by_model, p.cap_parts):
			p.waiting = true



## --tree-shape: a resolved tree's template kept for collect_rows (_walk_rec, where it fills the record cache):
## its mesh, parts and NatureLooks' shapes ([cum, shapes], or null: the plain yaw and size), from which
## collect_rows makes each tree's own transform as _model_transform does. Trees have no contact rings.
static func _note_tree_shape(rec, proto: ProtoDB.EntityProto, protos: ProtoDB, mesh: Mesh, parts: Array) -> void:
	var nat := _shapes_native()
	if nat == null or not nat.has_method(&"tree_xform"):
		return  # (an older DLL: _walk_rec)
	var ore: bool = proto.type == "resource"
	if ore and not nat.has_method(&"walk_ext"):
		return
	var base: int = nat.shape_base(rec, ore) if ore else nat.shape_base(rec)
	if base < 0:
		return
	_shape_tables(protos)
	var n := ModelLibrary.variant_count(proto.name, proto.type, rec.extra, rec.dir)
	var key: int = nat.shape_key(rec, n, ore) if ore else nat.shape_key(rec, n)
	if key < 0 or _tree_shapes.has(key):
		return
	_shape_counts[base] = n
	_shapes_rev += 1
	# [mesh, parts, NatureLooks' shapes, 1 for an ore tile (its own transform from the amount), contact template]
	_tree_shapes[key] = [mesh, parts, null, 1] if ore else [mesh, parts, NatureLooks.ready_shapes(proto.name), 0,
			ContactShade.tree_template(proto.name, proto.type, mesh, proto.box_min, proto.box_max, Vector2(proto.tile_size))]


## --native-walk-ext: a staged ore's scattered rocks as collect_rows makes them: [rocks, stage counts, rocks a stage, sizes
## a stage, spread], or null (a rock not made or its pipelines compiling, no rocks, another density): _walk_rec.
static func _ore_table(ore: String) -> Variant:
	if ModelLibrary.ore_density != "factorio" or not ModelLibrary.ore_staged(ore):
		return null
	var rocks: Variant = ModelLibrary.ore_rocks(ore)
	if not rocks is Array or (rocks as Array).is_empty():
		return null
	for rock: Mesh in rocks:
		if not PipelineWarm.mesh_ready(rock):
			return null
	var counts: Array = ModelLibrary.staged_ores[ore]
	if counts.size() < 2 or ModelLibrary.ORE_ROCKS.size() < counts.size() or ModelLibrary.ORE_SIZES.size() < counts.size():
		return null
	return [rocks, counts, ModelLibrary.ORE_ROCKS, ModelLibrary.ORE_SIZES, ModelLibrary.ORE_SPREAD]


## collect_rows' row of a prototype id: [flags, type] (ROW_*; ChunkBuildNative).

static func _proto_row(id: int, protos: ProtoDB) -> Array:
	var proto: ProtoDB.EntityProto = protos.entity(id)
	if proto == null or ModelLibrary.hidden(proto.name):
		return [ROW_SKIP, ""]
	var flags := 0
	if proto.type == "cliff" or ModelLibrary.REMNANT_TYPES.has(proto.type) or (proto.type == "resource" and ModelLibrary.ore_staged(proto.name)):
		flags |= ROW_SLOW
		if native_walk_ext and proto.type == "resource":
			var tab: Variant = _ore_table(proto.name)
			if tab != null:
				return [flags | ROW_ORE, proto.type, tab]  # (still ROW_SLOW: a walk without this switch leaves it to _walk_rec)
	if Anim.SWITCHABLE_TYPES.has(proto.type):
		flags |= ROW_SWITCHABLE
	if proto.type == "pipe-to-ground":
		flags |= ROW_PIPE_GROUND
	if proto.type == "mining-drill":
		flags |= ROW_DRILL
	return [flags, proto.type]


## Applies a completed ChunkPrepJob (whose MultiMesh buffers, bounds, and ContactShade matrices
## were packed off-thread or inline) within the frame deadline and MultiMesh creation budget.
func apply_prepared(job: ChunkPrepJob, working: Dictionary, anim: Anim = null, budget: Budget = null, until_usec := 0) -> void:
	if job == null or retired or job.serial != build_serial:
		return
	_until = until_usec
	anim_groups.clear()
	anim_tick_groups.clear()
	self.placeholder_keys = job.placeholder_keys
	_ore_near = job.ore_near
	_belt_models = job.belt_models
	_switches.clear()
	pending.clear()
	self.waiting_models = job.waiting_models
	belt_waiting = job.belt_waiting
	if not job.has_belts or retired:
		BeltLods.untrack(self)
	else:
		belt_bounds = job.belt_bounds
		BeltLods.track(self)
	for key in _nodes.keys():
		if not job.wanted.has(key):
			_drop(key)
	var t_apply := Time.get_ticks_usec()
	var applied := 0
	var listed := false
	for w in job.wants:
		# The MultiMeshes stop at the deadline too (between models): filling a busy chunk's 60-150
		# ran to the end whatever it cost, 171 overruns a laps run, the worst 11 ms against a 6 ms
		# grant (client-cpu.md 6). Those filled stay drawn with the new instances, the rest with the old.
		if apply_deadline and _until > 0 and w.starts and applied > 0 and Time.get_ticks_usec() > _until:
			count("us_build_apply", Time.get_ticks_usec() - t_apply)
			if not listed:
				listed = true
				_refresh_lists()  # none of the dropped ones left in the lists while it waits
			await _wait_for_more()
			if retired or job.serial != build_serial:
				return
			t_apply = Time.get_ticks_usec()
			applied = 0
		if budget == null or budget.left > 0 or _nodes.has(w.key):
			if chunk_mm_worker:
				_apply_prepared(w, working, anim, budget)
			else:
				_apply(w, working, anim, budget)
			applied += 1
		else:
			pending.append(w)
	count("us_build_apply", Time.get_ticks_usec() - t_apply)
	if apply_deadline and _until > 0 and applied > 0 and Time.get_ticks_usec() > _until:
		if not listed:
			_refresh_lists()
		await _wait_for_more()  # the lists, shadows and contact rings next time
		if retired or job.serial != build_serial:
			return
	if finish_slice:
		var total_finish_us := 0
		t_apply = Time.get_ticks_usec()
		_refresh_lists()
		var dt_lists := Time.get_ticks_usec() - t_apply
		total_finish_us += dt_lists
		count("us_bf_lists", dt_lists)
		if apply_deadline and _until > 0 and Time.get_ticks_usec() > _until:
			await _wait_for_more()
			if retired or job.serial != build_serial:
				return
		var t_cs := Time.get_ticks_usec()
		if job.contact_prep != null:
			contact_node = ContactShade.apply_prepared(self, contact_node, job.contact_prep)
		else:
			contact_node = ContactShade.apply(self, contact_node, job.rings)
		var dt_cs := Time.get_ticks_usec() - t_cs
		total_finish_us += dt_cs
		count("us_bf_contact", dt_cs)
		if apply_deadline and _until > 0 and Time.get_ticks_usec() > _until:
			await _wait_for_more()
			if retired or job.serial != build_serial:
				return
		var t_fc := Time.get_ticks_usec()
		FarChunks.built(self, job.merged)
		var dt_fc := Time.get_ticks_usec() - t_fc
		total_finish_us += dt_fc
		count("us_bf_far", dt_fc)
		var t_sh := Time.get_ticks_usec()
		_apply_shadows()
		var dt_sh := Time.get_ticks_usec() - t_sh
		total_finish_us += dt_sh
		count("us_bf_shadows", dt_sh)
		count("us_build_finish", total_finish_us)
	else:
		t_apply = Time.get_ticks_usec()
		_refresh_lists()
		_apply_shadows()
		if job.contact_prep != null:
			contact_node = ContactShade.apply_prepared(self, contact_node, job.contact_prep)
		else:
			contact_node = ContactShade.apply(self, contact_node, job.rings)
		FarChunks.built(self, job.merged)
		count("us_build_finish", Time.get_ticks_usec() - t_apply)


## A build part-way through (build_entities' until_usec) waits for this, with a new deadline.
signal _more_time
## Walk records slice size (--build-walk-slice=off restores 512).
static func collect_slice() -> int:
	return WALK_COLLECT_SLICE if walk_collect_slice else COLLECT_SLICE


## Builds stop at their deadline between models' MultiMeshes too, not only in the records' pass
## (`--build-apply-deadline=off`: the MultiMeshes all filled in one go, as before).
static var apply_deadline := Switches.on("--build-apply-deadline")
## True while a build waits part-way through for resume_build().
var building := false
var _until := 0


func _wait_for_more() -> void:
	building = true
	await _more_time
	building = false


## Lets a build part-way through carry on until `until_usec`.
func resume_build(until_usec: int) -> void:
	if building:
		_until = until_usec
		_more_time.emit()


## Adds MultiMeshes a build left for later, within `budget` (and optional `until_usec` deadline). True once none are left.
func add_pending(working: Dictionary, anim: Anim, budget: Budget, until_usec := 0) -> bool:
	if pending.is_empty():
		return true
	var did := false
	while not pending.is_empty() and budget.left > 0:
		if did and until_usec > 0 and Time.get_ticks_usec() > until_usec:
			break
		var w: Want = pending.pop_front()
		if chunk_mm_worker:
			_apply_prepared(w, working, anim, budget)
		else:
			_apply(w, working, anim, budget)
		did = true
	_refresh_lists()
	_apply_shadows()
	FarChunks.built(self, null)
	return pending.is_empty()


## Train stops wearing the colour `key` (H21): a MultiMesh of their own per colour in the chunk, its
## colour an instance uniform. INSTANCE_CUSTOM has no room for it: a glowing model's instances fill
## all four channels with anim.gd's timing. A chunk rarely holds more than a stop or two.
func _painted_wants(key: Array, entry: Array) -> Array[Want]:
	var model: Mesh = key[0]
	var glows := ModelLibrary.glows(model)
	var out: Array[Want] = [_want(key, model, entry[0], [], null, glows, entry[1], null, glows)]
	out[0].starts = true
	var parts: Array = entry[2]
	for i in parts.size():
		var part: ModelLibrary.AnimPart = parts[i]
		out.append(_want([model, key[1], i], part.mesh, entry[0], [], null, true, entry[1], part, true))
	var pcol: Color = key[1]
	var paint := Color(pcol.r, pcol.g, pcol.b, 1.0)
	var is_turret := false
	if entry.size() >= 2 and entry[1] is Array and not (entry[1] as Array).is_empty():
		var first_pair: Variant = (entry[1] as Array)[0]
		if first_pair is Array and first_pair.size() >= 2:
			is_turret = TURRET_PAINT_TYPES.has(str(first_pair[1]))
	var pfrom := -2000.0 if is_turret else (model.get_aabb().end.y * PAINT_FROM if old_train_paint else -1000.0)
	for w in out:
		w.paint = paint
		w.paint_from = pfrom
	return out


func _want(key, mesh: Mesh, xforms: Array, colors: Array, material: Material, custom: bool, recs: Array,
		part: ModelLibrary.AnimPart, group: bool) -> Want:
	var w := Want.new()
	w.key = key
	w.mesh = mesh
	OpaqueFade.want_mesh(mesh)  # (its twin for the cross-fades is built now, on a job: --opaque-early-z)
	w.xforms = xforms
	w.colors = colors
	w.material = material
	w.custom = custom
	w.recs = recs
	w.part = part
	w.group = group
	return w


## Whether a Want draws models' bodies: keyed by the model, or by [model, colour] for painted ones (turrets, train stops),
## which until 0.3.4 had no stand-in and cast their whole mesh's shadow.
static func _is_body(w: Want) -> bool:
	return w.part == null and (w.key is Mesh or (w.key is Array and w.key.size() == 2 and w.key[0] is Mesh and w.key[1] is Color))


## Draws a Want: into its MultiMesh from before, or a new one (taken from `budget`).
func _apply(w: Want, working: Dictionary, anim: Anim, budget: Budget) -> void:
	var mmi: MultiMeshInstance3D = _nodes.get(w.key)
	if mmi == null:
		mmi = _new_mmi(w.material)
		_nodes[w.key] = mmi
		FarChunks.added(self, w.key, mmi)  # --zoom-lod: no pop-in over a merged mesh
		if budget != null:
			budget.left -= maxi(w.mesh.get_surface_count(), 1)
		count("mmi")
		count("surfaces", w.mesh.get_surface_count())
	Anim.setup_part(w.part)  # its bounds over its whole motion, before the MultiMesh takes them
	_fill(mmi.multimesh, _lod_mesh(mmi, w), w.xforms, w.colors, w.custom)
	_thin(mmi.multimesh, w.key if w.part == null else null)
	# On hills the bounds grow in height only by what they lift (ground_height.gd), not every way.
	# Parts anim.gd moves on the CPU (turret heads turning) keep the MultiMesh's own bounds, which
	# follow them, and the margin.
	if GroundHeight.holding() and (ViewPriority.tight_cull or not w.group):
		GroundHeight.cull_box(mmi, _bounds(_mesh_box(w.mesh), w.xforms))
	else:
		GroundHeight.cull_box(mmi, AABB())
	if w.paint.a > 0.0:
		mmi.set_instance_shader_parameter("f3d_paint", w.paint)
		mmi.set_instance_shader_parameter("f3d_paint_from", w.paint_from)
	if not w.switches.is_empty() and not w.group:
		_draw_switches(w, mmi.multimesh, working)
	if w.frost > 0.0:
		mmi.set_instance_shader_parameter("f3d_frost", w.frost)
	count("instances", w.xforms.size())
	var group: Anim.Group = null
	if w.group:
		group = _add_group(mmi.multimesh, w.part, w.xforms, w.recs, working, anim)
	var st: LodState = _lods.get(mmi)
	if st != null:
		st.from_apply = true
		st.xforms = w.xforms
		st.colors = w.colors
		st.custom = w.custom
		st.group = group
		st.switches = w.switches if not w.group else []
		st.buffer = PackedFloat32Array()
		st.paint = w.paint
		st.paint_from = w.paint_from
		st.frost = w.frost
	if _is_body(w):
		_shadow_proxy(w.mesh, w.xforms, budget, w.key)
	elif ModelLods.part_rests(w.part):
		# Its stand-in casts its shadow at rest, as a body's does (asking for it makes its levels too):
		# rollers turning in a belt's shadow can't be seen, and the part's own shadow at full detail was
		# most of the shadow pass's triangles on a base of a modeller's belts.
		_shadow_proxy(w.mesh, w.xforms, budget, w.key)
	elif ModelLods.part_has_levels(w.part):
		ModelLods.proxy_for(w.mesh)


func _fill_buffer(mm: MultiMesh, mesh: Mesh, n: int, with_colors: bool, custom: bool, buf: PackedFloat32Array, bounds := AABB()) -> void:
	if mm.transform_format != MultiMesh.TRANSFORM_3D or mm.use_colors != with_colors or mm.use_custom_data != custom:
		mm.instance_count = 0
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.use_colors = with_colors
		mm.use_custom_data = custom
	var kind := int(mm.get_meta(MM_FILL, 0))
	if mm_buffer_writes and kind == FILL_INSTANCE and mm.instance_count == n and n > 0 and not buf.is_empty():
		mm.instance_count = 0  # drops the engine's CPU copy, which every `buffer =` would fill too
		count("mm_fill_flips")
	var kept := mm.instance_count == n  # not re-allocated: the last buffer is still set
	if not kept:
		mm.instance_count = n
		_resend_visible(mm, n)
	mm.custom_aabb = AABB(bounds.position, bounds.size.max(Vector3(0.01, 0.01, 0.01))) if n > 0 else AABB()
	if mm.mesh != mesh:
		if kind == FILL_BUFFER and n > 0 and kept:
			# Still holds the last buffer: the swap would read it back to work out its bounds.
			if mm_buffer_writes and not buf.is_empty():
				mm.instance_count = 0
				mm.mesh = mesh
				mm.instance_count = n
				_resend_visible(mm, n)
			else:
				count("mm_buf_mesh_readbacks")
		mm.mesh = mesh
	if n > 0 and not buf.is_empty():
		mm.buffer = buf
	mm.set_meta(MM_FILL, FILL_BUFFER)


## --stutter-probe: a slow record's _walk_rec time by its type (w_sl_<type>), night-perf iteration 3.
static func _probe_slow(rec, protos: ProtoDB, t0: int) -> void:
	var pr: ProtoDB.EntityProto = protos.entity(rec.proto_id) if rec != null else null
	Probing.add("sl_" + (pr.type if pr != null else "?"), t0)


func _apply_prepared(w: Want, working: Dictionary, anim: Anim, budget: Budget) -> void:
	var t_ap := Time.get_ticks_usec() if Probing.on else 0
	var mmi: MultiMeshInstance3D = _nodes.get(w.key)
	if mmi == null:
		mmi = _new_mmi(w.material)
		Probing.add("ap_new", t_ap)
		_nodes[w.key] = mmi
		FarChunks.added(self, w.key, mmi)  # --zoom-lod: no pop-in over a merged mesh
		if budget != null:
			budget.left -= maxi(w.mesh.get_surface_count(), 1)
		count("mmi")
		count("surfaces", w.mesh.get_surface_count())
	var group: Anim.Group = null
	var st_buf := PackedFloat32Array()
	if not w.use_buf:
		# MultiMeshes mutated per-instance or on LOD mesh switch keep CPU data_cache.
		var t_f := Time.get_ticks_usec() if Probing.on else 0
		_fill(mmi.multimesh, _lod_mesh(mmi, w), w.xforms, w.colors, w.custom)
		Probing.add("ap_fill_g" if w.group else ("ap_fill_s" if not w.switches.is_empty() else "ap_fill_l"), t_f)
		_thin(mmi.multimesh, w.key if w.part == null else null)
		if w.compute_bounds:
			if not w.bounds_done and not w.xforms.is_empty():
				w.body_bounds = ChunkPrepJob.box_bounds(w.mesh_box, w.xforms)
				w.bounds_done = true
			GroundHeight.cull_box(mmi, w.body_bounds)
		else:
			GroundHeight.cull_box(mmi, AABB())
		if w.paint.a > 0.0:
			mmi.set_instance_shader_parameter("f3d_paint", w.paint)
			mmi.set_instance_shader_parameter("f3d_paint_from", w.paint_from)
		if not w.switches.is_empty() and not w.group:
			_draw_switches(w, mmi.multimesh, working)
		if w.group:
			var t_g := Time.get_ticks_usec() if Probing.on else 0
			group = _add_group(mmi.multimesh, w.part, w.xforms, w.recs, working, anim)
			Probing.add("ap_group", t_g)
		if w.pack_lod_buf:
			if w.buf.is_empty() and not w.xforms.is_empty():
				w.buf = ChunkPrepJob.pack_buffer(w.xforms, w.colors, w.custom, w.upright)
			st_buf = w.buf
	else:
		if w.buf.is_empty() and not w.xforms.is_empty():
			w.buf = ChunkPrepJob.pack_buffer(w.xforms, w.colors, w.custom, w.upright)
		if not w.bounds_done and not w.xforms.is_empty():
			if w.mesh_box.size == Vector3.ZERO:
				w.mesh_box = _mesh_box(w.mesh)
			w.body_bounds = ChunkPrepJob.box_bounds(w.mesh_box, w.xforms)
			w.bounds_done = true
		_fill_buffer(mmi.multimesh, _lod_mesh(mmi, w), w.xforms.size(), w.with_colors, w.custom, w.buf, w.body_bounds)
		_thin(mmi.multimesh, w.key if w.part == null else null)
		GroundHeight.cull_box(mmi, w.body_bounds if w.compute_bounds else AABB())
		if w.paint.a > 0.0:
			mmi.set_instance_shader_parameter("f3d_paint", w.paint)
			mmi.set_instance_shader_parameter("f3d_paint_from", w.paint_from)
		st_buf = w.buf
	if w.frost > 0.0:
		mmi.set_instance_shader_parameter("f3d_frost", w.frost)
	count("instances", w.xforms.size())
	Probing.add("ap_buf" if w.use_buf else "ap_fill", t_ap)
	var st: LodState = _lods.get(mmi)
	if st != null:
		st.from_apply = true
		st.xforms = w.xforms
		st.colors = w.colors
		st.custom = w.custom
		st.group = group
		st.switches = w.switches if not w.group else []
		st.buffer = st_buf
		st.paint = w.paint
		st.paint_from = w.paint_from
		st.frost = w.frost
	if w.shadow_proxy != null:
		_shadow_proxy_buf(w, budget)


## [instance, unit] of the records in `recs` a network can switch off.
static func _switches_in(recs: Array, switchable: Dictionary) -> Array:
	var out: Array = []
	if not switchable.is_empty():
		for i in recs.size():
			if switchable.has(recs[i][0].key):
				out.append([i, recs[i][0].unit])
	return out


## A MultiMesh with switchable belts: each instance running or stood still as its belt is now. (A
## model that glows has its instances' data from anim.gd, which says so itself.)
func _draw_switches(w: Want, mm: MultiMesh, working: Dictionary) -> void:
	for i in w.xforms.size():
		mm.set_instance_custom_data(i, Color(0.0, 0.0, 0.0, 0.0))
	for s: Array in w.switches:
		if not _switches.has(s[1]):
			_switches[s[1]] = []
		var stopped := int(working.get(s[1], 0)) == Anim.SWITCHED_OFF
		_switches[s[1]].append([mm, s[0], stopped])
		if stopped:
			mm.set_instance_custom_data(s[0], Anim.BELT_STOPPED)


## A belt or loader stops or runs again, in place. False when it isn't drawn to do that.
func set_belt_off(unit: int, off: bool) -> bool:
	var at: Array = _switches.get(unit, [])
	for s: Array in at:
		if _filled_by_buffer(s[0] as MultiMesh):
			count("mm_buf_instance_writes")
		(s[0] as MultiMesh).set_instance_custom_data(s[1], Anim.BELT_STOPPED if off else Color(0.0, 0.0, 0.0, 0.0))
		s[2] = off
	return not at.is_empty()


func _new_mmi(material: Material) -> MultiMeshInstance3D:
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	var mmi := MultiMeshInstance3D.new()
	mmi.multimesh = mm
	mmi.cast_shadow = _cast(shadow_tier != SHADOWS_NONE)
	if material != null:
		mmi.material_override = material
	add_child(mmi)
	return mmi


## Fills a MultiMesh with these instances, keeping its buffer when the count stays the same.
static func _fill(mm: MultiMesh, mesh: Mesh, xforms: Array, colors: Array, custom: bool) -> void:
	var with_colors := not colors.is_empty()
	if mm.use_colors != with_colors or mm.use_custom_data != custom:
		mm.instance_count = 0  # the formats change only while it is empty
		mm.use_colors = with_colors
		mm.use_custom_data = custom
	if _filled_by_buffer(mm):
		if mm_buffer_writes:
			# A fresh buffer before the mesh and the writes below: nothing of the last one to read back.
			mm.instance_count = 0
			count("mm_fill_flips")
		else:
			if mm.mesh != mesh:
				count("mm_buf_mesh_readbacks")
			if mm.instance_count == xforms.size():
				count("mm_buf_instance_writes", xforms.size())
	if mm.custom_aabb != AABB():
		mm.custom_aabb = AABB()
	if mm.mesh != mesh:
		mm.mesh = mesh
	if mm.instance_count != xforms.size():
		mm.instance_count = xforms.size()
		_resend_visible(mm, xforms.size())
	mm.set_meta(MM_FILL, FILL_INSTANCE)
	for i in xforms.size():
		mm.set_instance_transform(i, xforms[i])
		if with_colors:
			mm.set_instance_color(i, colors[i])


func _drop(key) -> void:
	var mmi: Node = _nodes.get(key)
	if mmi != null:
		var st: LodState = _lods.get(mmi)
		if st != null:
			_end_fade(mmi as MultiMeshInstance3D, st)
			_lods.erase(mmi)
			_lod_safe_max = -1.0
			if _lods.is_empty():
				lod_partial = false
				lod_last_switches = 0
			_notify_lod_world()
		if far != null and not far.hidden.is_empty():
			far.hidden.erase(mmi)  # far_chunks.gd's list of MultiMeshes hidden behind the merged mesh
		mmi.free()
	_nodes.erase(key)
	var shadow: Node = _shadows.get(key)
	if shadow != null:
		shadow.free()
	_shadows.erase(key)


## How a Want's MultiMesh is filled: from the packed buffer (a model with levels of detail too, with --mm-lod-buf: a level
## swap sends the kept buffer again, _switch_level) unless it holds a moving group or switchable belts; with the switch off
## a model with levels is filled instance by instance and only its buffer kept (`pack_lod_buf`).
static func _buf_mode(w: Want, has_lods: bool) -> void:
	w.use_buf = not w.group and w.switches.is_empty() and (not has_lods or mm_lod_buf)
	w.pack_lod_buf = not w.group and w.switches.is_empty() and has_lods and not mm_lod_buf


static func _want_has_lods(w: Want) -> bool:
	return not ((w.part != null and not ModelLods.part_has_levels(w.part)) or not (w.mesh is ArrayMesh) or w.key is String)


## The mesh a Want's MultiMesh draws: for a model with levels of detail, the level its chunk is at
## (a build keeps it, so filling the MultiMesh again doesn't pop it back to the whole model).
func _lod_mesh(mmi: MultiMeshInstance3D, w: Want) -> Mesh:
	if not _want_has_lods(w):
		return w.mesh
	var st: LodState = _lods.get(mmi)
	if st == null or st.model != w.mesh:
		if st != null:
			_end_fade(mmi, st)
		st = LodState.new()
		st.model = w.mesh
		_lods[mmi] = st
		_lod_allowed = -1.0  # look at the levels again
		_lod_safe_max = -1.0
		_notify_lod_world()
	var levels := ModelLods.levels(st.model)
	if st.level > levels.size():
		st.level = 0
	return st.model if st.level == 0 else levels[st.level - 1][0]


## Picks each model's level of detail for the camera (world.gd, every frame): `allowed_per_tile`
## is the tiles of error the view allows per tile of distance from the camera (Level of detail's
## pixels times a pixel's size there), or `allowed_flat` the tiles allowed wherever (an
## orthographic view; < 0 in perspective). Measured to the chunk's nearest point, so no model in it
## is nearer than its level was made for. Also moves cross-fades on by `delta`. When
## `switch_budget >= 0`, stops after that many level switches and sets `lod_partial` without
## updating `_lod_allowed` so the caller finishes this chunk on the next frame.
func update_lods(camera: Vector3, allowed_per_tile: float, allowed_flat: float, delta: float, switch_budget := -1) -> void:
	lod_last_switches = 0
	if _lods.is_empty():
		lod_partial = false
		return
	if _lod_fading > 0:
		_advance_fades(delta)
	var allowed := lod_allowed(camera, allowed_per_tile, allowed_flat)
	if not lod_partial and _lod_generation == ModelLods.level_generation and _lod_allowed > 0.0 \
			and absf(allowed - _lod_allowed) <= _lod_allowed * LOD_LOOK_AGAIN:
		return
	lod_partial = false
	var calc_safe := native_main_trim
	var safe_min := 0.0
	var safe_max := INF
	for mmi: MultiMeshInstance3D in _lods:
		var st: LodState = _lods[mmi]
		var levels := ModelLods.levels(st.model)
		var level := ModelLods.level_for(levels, st.level, allowed)
		if level != st.level:
			if switch_budget >= 0 and lod_last_switches >= switch_budget:
				lod_partial = true
				_lod_safe_max = -1.0
				_notify_lod_world()
				return
			_switch_level(mmi, st, level, levels)
			lod_last_switches += 1
		if calc_safe:
			if st.level > 0 and st.level <= levels.size():
				safe_min = maxf(safe_min, ModelLods.switch_error(levels[st.level - 1]))
			if st.level < levels.size():
				safe_max = minf(safe_max, ModelLods.switch_error(levels[st.level]) * ModelLods.HYSTERESIS)
	_lod_allowed = maxf(allowed, 1e-6)
	_lod_generation = ModelLods.level_generation
	if calc_safe:
		_lod_safe_min = safe_min
		_lod_safe_max = safe_max if safe_max > safe_min else -1.0
		_lod_safe_sig = current_lod_sig()
	else:
		_lod_safe_max = -1.0
	_notify_lod_world()


## The tiles of error allowed at the chunk's nearest point (up to LOD_HEIGHT) from `camera` (see update_lods).
func allowed_at(camera: Vector3, allowed_per_tile: float, allowed_flat: float) -> float:
	if allowed_flat >= 0.0:
		return allowed_flat
	var x0 := coord.x * SIZE
	var z0 := coord.y * SIZE
	var dx := maxf(maxf(x0 - camera.x, camera.x - (x0 + SIZE)), 0.0)
	var dz := maxf(maxf(z0 - camera.z, camera.z - (z0 + SIZE)), 0.0)
	var dy := maxf(camera.y - LOD_HEIGHT, 0.0) if camera.y > 0.0 else -camera.y
	return sqrt(dx * dx + dy * dy + dz * dz) * allowed_per_tile * levels_lighter


## The tiles of error update_lods allows here: from `camera`, and within --zoom-lod's guard round the
## character no more than the character-anchored measure allows.
func lod_allowed(camera: Vector3, allowed_per_tile: float, allowed_flat: float) -> float:
	var allowed := allowed_at(camera, allowed_per_tile, allowed_flat)
	if zoom_guard_on and guarded():
		allowed = minf(allowed, allowed_at(zoom_guard_at, zoom_guard_per_tile, zoom_guard_flat))
	return allowed


## Whether the chunk is within ZoomLod.NEAR_GUARD tiles of the character (--zoom-lod's guard).
func guarded() -> bool:
	var x0 := float(coord.x * SIZE)
	var z0 := float(coord.y * SIZE)
	var dx := maxf(maxf(x0 - zoom_guard_focus.x, zoom_guard_focus.x - (x0 + SIZE)), 0.0)
	var dz := maxf(maxf(z0 - zoom_guard_focus.y, zoom_guard_focus.y - (z0 + SIZE)), 0.0)
	return dx * dx + dz * dz <= ZoomLod.NEAR_GUARD * ZoomLod.NEAR_GUARD


## Moves active cross-fades on by `delta` without switching any model's level (world.gd _lod_fades).
func advance_lod_fades(delta: float) -> void:
	if _lod_fading > 0:
		_advance_fades(delta)


## Draws the model at `level`, the level before fading out over ModelLods.FADE_SECONDS through a
## copy of the MultiMesh (the same instances, so the same states), the new one fading in.
func _switch_level(mmi: MultiMeshInstance3D, st: LodState, level: int, levels: Array) -> void:
	var mm := mmi.multimesh
	var before := mm.mesh
	_end_fade(mmi, st)
	st.level = level
	var to: Mesh = st.model if level == 0 else levels[level - 1][0]
	if _filled_by_buffer(mm):
		if mm_buffer_writes and st.buffer.size() == mm.instance_count * _stride(mm):
			# Filled from a buffer: a new one with the mesh, the kept buffer sent again (it is the touch too).
			var n := mm.instance_count
			mm.instance_count = 0
			mm.mesh = to
			mm.instance_count = n
			_resend_visible(mm, n)
			mm.buffer = st.buffer
			count("mm_buf_resends")
		else:
			count("mm_buf_mesh_readbacks")
			mm.mesh = to
			if lod_mesh_touch:
				_touch_after_mesh_swap(mm, st)
	else:
		mm.mesh = to
		if lod_mesh_touch and mm.instance_count > 0:
			_touch_after_mesh_swap(mm, st)
	if lod_snap or merge_fading:
		return
	if ModelLods.FADE_SECONDS <= 0.0 or ModelLods.full_detail or not mmi.visible or not mmi.is_inside_tree() or mm.instance_count == 0 or before == null:
		return
	if fade_budget == 0:
		count("lod_fades_capped")
		return  # (this frame's cross-fades started: switched at once)
	if fade_budget > 0:
		fade_budget -= 1
	var copy := MultiMesh.new()
	copy.transform_format = mm.transform_format
	if lod_cpu_copy and not st.buffer.is_empty() and st.group == null and st.switches.is_empty():
		copy.use_colors = mm.use_colors
		copy.use_custom_data = mm.use_custom_data
		copy.instance_count = mm.instance_count
		copy.custom_aabb = mm.custom_aabb
		copy.mesh = before
		copy.buffer = st.buffer
		copy.set_meta(MM_FILL, FILL_BUFFER)  # (filled from a buffer: a twin swap of it goes by the kept buffer)
		count("lod_cpu_copies")
	elif lod_cpu_copy and st.from_apply:
		var xforms: Array = _lod_xforms(st)
		_fill(copy, before, xforms, st.colors, st.custom)
		if st.custom:
			if st.group != null:
				for i in mini(copy.instance_count, st.group.customs.size()):
					copy.set_instance_custom_data(i, st.group.customs[i])
			else:
				for i in copy.instance_count:
					copy.set_instance_custom_data(i, Color(0.0, 0.0, 0.0, 0.0))
				for s: Array in st.switches:
					for entry: Array in _switches.get(s[1], []):
						if entry[0] == mm and int(entry[1]) == int(s[0]) and bool(entry[2]):
							copy.set_instance_custom_data(int(s[0]), Anim.BELT_STOPPED)
							break
		count("lod_cpu_copies")
	elif lod_no_readback:
		count("lod_readbacks_skipped")
		return  # no CPU copy: switched at once, not read back for a cross-fade
	else:
		copy.use_colors = mm.use_colors
		copy.use_custom_data = mm.use_custom_data
		copy.mesh = before
		copy.instance_count = mm.instance_count
		var data := mm.buffer
		if not data.is_empty():
			copy.buffer = data
		count("lod_buffer_readbacks")
	copy.visible_instance_count = mm.visible_instance_count
	var node := MultiMeshInstance3D.new()
	node.multimesh = copy
	node.material_override = mmi.material_override
	# The level fading in casts the shadow; two would darken it.
	node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	node.custom_aabb = mmi.custom_aabb
	node.extra_cull_margin = mmi.extra_cull_margin
	node.layers = mmi.layers
	if lod_no_readback:
		if st.paint.a > 0.0:  # as the apply set it on `mmi`
			node.set_instance_shader_parameter(&"f3d_paint", st.paint)
			node.set_instance_shader_parameter(&"f3d_paint_from", st.paint_from)
		if st.frost > 0.0:
			node.set_instance_shader_parameter(&"f3d_frost", st.frost)
	else:  # --render-reads=old: asked from the renderer, as before
		for param in [&"f3d_paint", &"f3d_paint_from", &"f3d_frost"]:
			var value: Variant = mmi.get_instance_shader_parameter(param)
			if value != null:
				node.set_instance_shader_parameter(param, value)
	node.set_instance_shader_parameter(&"f3d_lod_fade", 2.0)
	count("lod_fades")  # (a cross-fade copy and node made: the stutter probe's fly legs, cam-spike F3)
	add_child(node)
	mmi.set_instance_shader_parameter(&"f3d_lod_fade", 0.0)
	OpaqueFade.begin(node, _twin_swap_cb.bind(st))  # both levels draw with the whole shader while they fade: per instance (--opaque-early-z)
	OpaqueFade.begin(mmi, _twin_swap_cb.bind(st))
	st.fade = node
	st.fade_left = ModelLods.FADE_SECONDS
	_lod_fading += 1


static func _lod_xforms(st: LodState) -> Array:
	if st == null:
		return []
	if st.group != null:
		return st.group.drawn if not st.group.drawn.is_empty() else st.group.bases
	return st.xforms


## Re-writes instance 0's transform on the same frame as `mm.mesh = ...`: in Godot 4.7 Forward+
## with motion vectors (FSR2 or TAA), swapping `MultiMesh.mesh` without touching an instance that
## frame causes a later `set_instance_custom_data` / `set_instance_transform` (e.g.
## Anim.state_changed on working buildings or splitters) to zero every instance's transform.
static func _touch_after_mesh_swap(mm: MultiMesh, st: LodState) -> void:
	var xforms: Array = _lod_xforms(st)
	var xf0: Transform3D
	if not xforms.is_empty():
		xf0 = xforms[0] as Transform3D
	elif lod_no_readback:
		var b := st.buffer if st != null else PackedFloat32Array()
		if b.size() < 12:
			return  # no CPU copy of instance 0: not read back from the renderer
		# A TRANSFORM_3D buffer's row-major 3x4: basis columns' x, origin x; then y; then z.
		xf0 = Transform3D(Vector3(b[0], b[4], b[8]), Vector3(b[1], b[5], b[9]), Vector3(b[2], b[6], b[10]),
			Vector3(b[3], b[7], b[11]))
	else:
		xf0 = mm.get_instance_transform(0)
	if _filled_by_buffer(mm):
		count("mm_buf_instance_writes")
	mm.set_instance_transform(0, xf0)
	count("lod_mesh_touches")


## A level of detail is cross-fading here.
func lod_fading() -> bool:
	return _lod_fading > 0


## Ends every level cross-fade here at once (far_chunks.gd: a merge's cross-fade uses the same
## f3d_lod_fade on these MultiMeshes).
func end_lod_fades() -> void:
	if _lod_fading <= 0:
		return
	for mmi: MultiMeshInstance3D in _lods:
		_end_fade(mmi, _lods[mmi])


func _advance_fades(delta: float) -> void:
	for mmi: MultiMeshInstance3D in _lods:
		var st: LodState = _lods[mmi]
		if st.fade == null:
			continue
		st.fade_left -= delta
		if st.fade_left <= 0.0 or not mmi.visible:
			_end_fade(mmi, st)
			continue
		var shown := 1.0 - st.fade_left / ModelLods.FADE_SECONDS
		mmi.set_instance_shader_parameter(&"f3d_lod_fade", shown)
		st.fade.set_instance_shader_parameter(&"f3d_lod_fade", 2.0 + shown)


## A fade's twin mesh (opaque_fade.gd) on a MultiMesh's renderer side, or the MultiMesh's own mesh back (`to` null),
## without the MultiMesh object changing (its mesh, count, custom AABB). Never a readback:
##   a CPU copy of the instance buffer (the LodState's): the way _switch_level does it, allocate 0, set the mesh,
##     allocate again, send the kept buffer (that is the touch too);
##   instances written one by one: the mesh set, then the touch from the CPU transforms;
##   no CPU copy: false, and the fade keeps the opaque shader (counted by opaque_fade.gd).
func twin_swap(node: Node, to: Mesh, st_in: Variant = null) -> bool:
	var m := node as MultiMeshInstance3D
	var mm: MultiMesh = m.multimesh if m != null else null
	if mm == null or mm.instance_count == 0:
		return false
	var st: LodState = st_in if st_in != null else _lods.get(m)
	var target: Mesh = to if to != null else mm.mesh
	if st == null or target == null:
		return false
	var rid := mm.get_rid()
	var n := mm.instance_count
	if mm_buffer_writes and _filled_by_buffer(mm) and st.buffer.size() == n * _stride(mm):
		var vis := mm.visible_instance_count
		var fmt := int(mm.transform_format)
		RenderingServer.multimesh_allocate_data(rid, 0, fmt, mm.use_colors, mm.use_custom_data)
		RenderingServer.multimesh_set_mesh(rid, target.get_rid())
		RenderingServer.multimesh_allocate_data(rid, n, fmt, mm.use_colors, mm.use_custom_data)
		if vis >= 0:
			RenderingServer.multimesh_set_visible_instances(rid, mini(vis, n))
		RenderingServer.multimesh_set_buffer(rid, st.buffer)
		count("fade_twin_buffer_swaps")
		return true
	if _filled_by_buffer(mm):
		return false  # filled from a buffer we hold no copy of: the swap would read it back
	RenderingServer.multimesh_set_mesh(rid, target.get_rid())
	if lod_mesh_touch:
		_touch_after_mesh_swap(mm, st)
	return true


var _twin_swap_cb := twin_swap


func _end_fade(mmi: MultiMeshInstance3D, st: LodState) -> void:
	if st.fade == null:
		return
	OpaqueFade.end(st.fade, false)  # (freed next: not put back)
	if is_instance_valid(mmi):
		OpaqueFade.end(mmi)
	if lod_fade_free_later:
		FreeLater.node(st.fade)  # hidden now, its MultiMesh copy freed in a later frame's slice
	else:
		st.fade.free()
	st.fade = null
	_lod_fading -= 1
	if _lod_fading <= 0:
		_notify_lod_world()
	if is_instance_valid(mmi):
		mmi.set_instance_shader_parameter(&"f3d_lod_fade", 1.0)


## The level each model here is drawn at (for tests): Mesh -> level.
func lod_levels() -> Dictionary:
	var out := {}
	for mmi in _lods:
		out[(_lods[mmi] as LodState).model] = (_lods[mmi] as LodState).level
	return out


## _instances and _shadow_pairs from the MultiMeshes drawn now.
func _refresh_lists() -> void:
	_instances.clear()
	if retired:
		_belt_pairs.clear()
		_mid_mmis.clear()
		_flat_mmis.clear()
		_shadow_pairs.clear()
		return
	for key in _nodes:
		_instances.append(_nodes[key])
	_belt_pairs.clear()
	_mid_mmis.clear()
	_flat_mmis.clear()
	for model in _belt_models:
		var fulls: Array = []
		if _nodes.has(model):
			fulls.append(_nodes[model])
		for i in int(_belt_models[model]):
			if _nodes.has([model, i]):
				fulls.append(_nodes[[model, i]])
		var flat_mmi: MultiMeshInstance3D = _nodes.get([model, BeltLods.FLAT])
		if flat_mmi != null:
			_flat_mmis[flat_mmi] = true
			# A flat belt casts its own shadow (its bed and rails are the belt's height): the full
			# model and its stand-in are hidden while it shows, and belts went shadowless once the view
			# was pulled back a little past the default zoom (BeltLods.FLAT_BELOW).
			flat_mmi.cast_shadow = _cast(shadow_tier != SHADOWS_NONE)
		var mid_mmi: MultiMeshInstance3D = _nodes.get([model, BeltLods.MID])
		if mid_mmi != null:
			_mid_mmis[mid_mmi] = true
			mid_mmi.cast_shadow = _cast(shadow_tier != SHADOWS_NONE)
		_belt_pairs.append([fulls, flat_mmi, mid_mmi])
	_shadow_pairs.clear()
	for key in _shadows:
		var proxy_mmi: MultiMeshInstance3D = _shadows[key]
		_shadow_pairs.append([_nodes[key], proxy_mmi, proxy_mmi.multimesh.mesh])


## A cargo bay's edge pieces on its 2x2 cells (ModelLibrary.cargo_pieces, extra.cb from world.gd),
## drawn unturned like Factorio's connection tileset. True while some piece's model is being made.
func _add_cargo_pieces(rec, base: Transform3D, by_model: Dictionary, recs_by_model: Dictionary, parts_by_model: Dictionary) -> bool:
	var waiting := false
	for place in ModelLibrary.cargo_places(int(rec.extra["cb"]), base.origin):
		if not ModelLibrary.ready(place[0]):
			waiting = true
			continue
		var mesh := ModelLibrary.mesh_for(place[0])
		if mesh == null:
			continue
		if not by_model.has(mesh):
			by_model[mesh] = []
			recs_by_model[mesh] = []
			parts_by_model[mesh] = []
		by_model[mesh].append(Transform3D(Basis(), place[1]))
		recs_by_model[mesh].append([rec, "cargo-bay"])
	return waiting


## A drill's fluid part (ModelLibrary.wet_model: `<drill>-wet`, while the resource under it needs fluid) over the
## drill at its own place. True while its model is being made.
func _add_wet(rec, proto: ProtoDB.EntityProto, base: Transform3D, by_model: Dictionary, recs_by_model: Dictionary, parts_by_model: Dictionary) -> bool:
	var name := ModelLibrary.wet_model(proto.name, proto.type, rec.extra, rec.dir)
	if name == "":
		return false
	if not ModelLibrary.ready(name):
		return true
	var mesh := ModelLibrary.mesh_for(name)
	if mesh == null:
		return false
	if not PipelineWarm.mesh_ready(mesh):
		return true
	if not by_model.has(mesh):
		by_model[mesh] = []
		recs_by_model[mesh] = []
		parts_by_model[mesh] = ModelLibrary.parts_for(name)
	by_model[mesh].append(base)
	recs_by_model[mesh].append([rec, proto.type])
	return false


## Pipe covers (pipe_covers.gd) on a machine's connections with nothing connected (its record's `covers`,
## world.gd _cover), from the pack that draws it. True while the cover is being made.
func _add_covers(rec, proto: ProtoDB.EntityProto, base: Transform3D, by_model: Dictionary, recs_by_model: Dictionary, parts_by_model: Dictionary,
		far: DrawLists = null) -> bool:
	var waits := false
	if int(rec.covers) & ~BuildingJoins.FLUID_MASK != 0:
		waits = _add_joints(rec, proto, by_model, recs_by_model, parts_by_model, far)
		if int(rec.covers) & BuildingJoins.FLUID_MASK == 0 and proto.type != "pipe-to-ground":
			return waits
	return _add_pipe_covers(rec, proto, base, by_model, recs_by_model, parts_by_model) or waits


## Its heat joints and buffer stops (building_joins.gd pieces), also into `far`'s lists when the record's own model is
## merged far away. True while one of their models is being made.
func _add_joints(rec, proto: ProtoDB.EntityProto, by_model: Dictionary, recs_by_model: Dictionary, parts_by_model: Dictionary,
		far: DrawLists) -> bool:
	if joins == null:
		return false
	var waits := false
	for piece: Array in joins.pieces(rec, proto):
		var name: String = piece[0]
		if not ModelLibrary.ready(name):
			waits = true
			continue
		var mesh := ModelLibrary.mesh_for(name)
		if mesh == null:
			BuildingJoins.say_missing(name)
			continue
		if not PipelineWarm.mesh_ready(mesh):
			waits = true
			continue
		var parts := ModelLibrary.parts_for(name)
		if not by_model.has(mesh):
			by_model[mesh] = []
			recs_by_model[mesh] = []
			parts_by_model[mesh] = parts
		by_model[mesh].append(piece[1])
		recs_by_model[mesh].append([rec, str(piece[2])])
		# (Never through far_note's other way out, far_slow: the record would be read, and drawn, a second time.)
		if far != null and (not far.far_type.has(mesh) or (far.far_type[mesh] == piece[2] and far.far_parts[mesh] == parts)):
			far.far_note(mesh, str(piece[2]), piece[1], parts, rec)
	return waits


func _add_pipe_covers(rec, proto: ProtoDB.EntityProto, base: Transform3D, by_model: Dictionary, recs_by_model: Dictionary, parts_by_model: Dictionary) -> bool:
	var name := PipeCovers.model_for(ModelLibrary.drawing_pack(proto.name, proto.type, rec.extra, rec.dir), proto.name)
	if name == "":
		return false
	if not ModelLibrary.ready(name):
		return true
	if name.begins_with(PipeCovers.ENDING + "@") and not ModelLibrary.ready(PipeCovers.STRAIGHT + name.substr(PipeCovers.ENDING.length())):
		return true
	var made := PipeCovers.cover(name, func(n: String) -> Mesh: return ModelLibrary.mesh_for(n))
	if made.is_empty():
		return false
	var mesh: Mesh = made[0]
	if not PipelineWarm.mesh_ready(mesh):
		return true
	if not by_model.has(mesh):
		by_model[mesh] = []
		recs_by_model[mesh] = []
		parts_by_model[mesh] = []
	# At the entity's position, turned by rec.dir (not base.basis, which stays north on FACING_MODELS entities).
	var ports: Array = rec.cover_ports
	var cover_mask := int(rec.covers) & BuildingJoins.FLUID_MASK
	var at := Transform3D(Basis(Vector3.UP, Wire.direction_yaw(rec.dir)), Vector3(rec.pos.x, base.origin.y, rec.pos.y))
	if proto.type == "pipe-to-ground":
		ports = PipeCovers.ports_for_underground()
		cover_mask = 1
	for place: Transform3D in PipeCovers.places(ports, cover_mask, at):
		by_model[mesh].append(place)
		recs_by_model[mesh].append([rec, proto.type])
	return false


## An ore tile's rocks (ModelLibrary.ore_rock_places) into `scattered`, per model and rank. False while a
## rock's pipelines are being compiled (pipeline_warm.gd): drawn in a moment, the tile whole.
func _scatter_ore(rec, ore: String, rocks: Array, scattered: Dictionary) -> bool:
	for rock: Mesh in rocks:
		if not PipelineWarm.mesh_ready(rock):
			return false
	var places := ModelLibrary.ore_rock_places(rec.fixed, Vector3(rec.pos.x, 0.0, rec.pos.y), int(rec.extra.get("a", 1000)), rocks.size(), ore)
	for rank in places.size():
		var rock: Mesh = rocks[int(places[rank][0])]
		if not scattered.has(rock):
			scattered[rock] = []
		var ranks: Array = scattered[rock]
		while ranks.size() <= rank:
			ranks.append([])
		(ranks[rank] as Array).append([places[rank][1], rec])
	return true


## A far chunk shows one rock an ore tile (its scattered ore's first rank), a near one all: in place, no build
## (far_chunks.gd, when the chunk goes far or comes near).
func thin_ore() -> void:
	for rock: Mesh in _ore_near:
		for table: Dictionary in [_nodes, _shadows]:
			var mmi: MultiMeshInstance3D = table.get(rock)
			if mmi != null:
				_thin(mmi.multimesh, rock)


## Sets a MultiMesh's visible count: a scattered ore model's (`key`) in a far chunk its first rank's.
func _thin(mm: MultiMesh, key: Variant) -> void:
	var shown := -1
	if key is Mesh and _ore_near.has(key) and far.far:
		shown = mini(int(_ore_near[key]), mm.instance_count)
	if mm.visible_instance_count != shown:
		mm.visible_instance_count = shown


## A modeller's pieces where a line of belts begins or ends (belt_ends on its record, from world.gd), on a
## belt, each half of a splitter and an underground's open end. True while some piece's model is being made.
## A piece's moving parts go in `cap_parts` ([piece mesh, part index] -> [transforms, records]) rather than
## with its mesh, so a part the entity's own model already has there (a splitter's rollers) is left out on
## that entity alone.
func _add_belt_ends(rec, proto: ProtoDB.EntityProto, base: Transform3D, by_model: Dictionary, recs_by_model: Dictionary, parts_by_model: Dictionary, cap_parts: Dictionary) -> bool:
	var waiting := false
	var host_parts := ModelLibrary.parts_for_entity(proto.name, proto.type, rec.extra, rec.dir)
	var inverse := base.affine_inverse()
	for place: Array in ModelLibrary.belt_end_places(proto.name, proto.type, rec.dir, rec.pos, rec.belt_ends, base.origin.y):
		var piece: String = place[0]
		if not ModelLibrary.ready(piece):
			waiting = true
			continue
		var mesh := ModelLibrary.mesh_for(piece)
		if mesh == null:
			continue
		var at: Transform3D = place[1]
		if not by_model.has(mesh):
			by_model[mesh] = []
			recs_by_model[mesh] = []
			parts_by_model[mesh] = []
		by_model[mesh].append(at)
		recs_by_model[mesh].append([rec, proto.type])
		var parts := ModelLibrary.parts_for(piece)
		for i in parts.size():
			if ModelLibrary.part_doubled(parts[i], inverse * at, host_parts):
				continue
			var key := [mesh, i]
			if not cap_parts.has(key):
				cap_parts[key] = [[], [], parts[i]]
			cap_parts[key][0].append(at)
			cap_parts[key][1].append([rec, proto.type])
	return waiting


## The model's shadow stand-in at the same places, cast in place of the model's own shadow once ready
## (or a modeller's baked moving part's, kept under its `key`).
func _shadow_proxy(model: Mesh, xforms: Array, budget: Budget, key: Variant = null) -> void:
	var proxy := ModelLods.proxy_for(model)
	if proxy == null:
		return
	if key == null:
		key = model  # a body's MultiMesh is keyed by its model; a moving part's by [model, part]
	var mmi: MultiMeshInstance3D = _shadows.get(key)
	if mmi == null:
		count("shadow_mmi")
		# Each surface its own stand-in material (a tree's crown its leaf one: ModelLods.leaf_material()).
		mmi = _new_mmi(null)
		mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY
		mmi.visible = false
		_shadows[key] = mmi
		if budget != null:
			budget.left -= 1
	_fill(mmi.multimesh, proxy, xforms, [], false)
	_thin(mmi.multimesh, key)
	# The proxy may still be empty: give it the model's bounds so it isn't culled once filled (and
	# room for the hills' lift, ground_height.gd).
	GroundHeight.cull_box(mmi, _bounds(model.get_aabb(), xforms))


func _shadow_proxy_buf(w: Want, budget: Budget) -> void:
	var key: Variant = w.shadow_key
	var mmi: MultiMeshInstance3D = _shadows.get(key)
	if mmi == null:
		count("shadow_mmi")
		mmi = _new_mmi(null)
		mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY
		mmi.visible = false
		_shadows[key] = mmi
		if budget != null:
			budget.left -= 1
	if w.shadow_buf.is_empty() and not w.xforms.is_empty():
		w.shadow_buf = ChunkPrepJob.pack_buffer(w.xforms, [], false, false)
	if not w.shadow_bounds_done and not w.xforms.is_empty():
		w.shadow_bounds = ChunkPrepJob.box_bounds(w.shadow_box, w.xforms)
		w.shadow_bounds_done = true
	_fill_buffer(mmi.multimesh, w.shadow_proxy, w.xforms.size(), false, false, w.shadow_buf, w.shadow_bounds)
	_thin(mmi.multimesh, key)
	GroundHeight.cull_box(mmi, w.shadow_bounds)


## A mesh's bounds with what its moving parts reach (anim.gd gives a part's mesh bounds over its
## whole motion as its custom AABB, which get_aabb() leaves out).
static func _mesh_box(mesh: Mesh) -> AABB:
	var box := mesh.get_aabb()
	var am := mesh as ArrayMesh
	if am != null and am.custom_aabb.size != Vector3.ZERO:
		box = box.merge(am.custom_aabb)
	return box


## The box round every instance of a mesh with bounds `box`: worked out here rather than asked of
## the MultiMesh, which waits for the render thread when that runs on its own.
static func _bounds(box: AABB, xforms: Array) -> AABB:
	return ChunkPrepJob.box_bounds(box, xforms)


## The remnants many buildings leave; the bridge names a building behind them only for a mod's own.
const SHARED_REMNANTS := {"small-remnants": true, "medium-remnants": true, "big-remnants": true}
static var mod_wrecks := Switches.value("--mod-effects") != "off"


## A remnant's [mesh, transform]: the model of what died (extra.rm), broken, turned the way it
## faced; else rubble the size of it, turned at random. [] while the model is still being made.
func _remnant(protos: ProtoDB, proto: ProtoDB.EntityProto, rec) -> Array:
	var src: ProtoDB.EntityProto = protos.entity(int(rec.extra.get("rm", 0)))
	var at := Vector3(rec.pos.x, 0.0, rec.pos.y)
	if src != null and not mod_wrecks and SHARED_REMNANTS.has(proto.name):
		src = null  # (--mod-effects=off: shared remnants are rubble, also a mod building's)
	if src != null:
		var variant := ModelLibrary.model_name(src.name, src.type, {}, rec.dir)
		if not ModelLibrary.remnant_ready(variant, src.name):
			return []
		var mesh := ModelLibrary.remnant_mesh(variant, src.name)
		if mesh == null:
			if not ModelLibrary.remnant_ready(src.name):
				return []
			mesh = ModelLibrary.remnant_mesh(src.name)
		if mesh != null:
			var yaw := Visuals.direction_yaw(ModelLibrary.turn_dir(src.type, rec.dir, {}, src.name))
			return [mesh, Transform3D(Basis(Vector3.UP, yaw), at)]
	var size := (src if src != null else proto).size().clamp(Vector2(0.6, 0.6), Vector2(8.0, 8.0))
	var turn := float(hash(rec.fixed) & 0xffff) / 65536.0 * TAU
	return [ModelLibrary.rubble_mesh(), Transform3D(Basis(Vector3.UP, turn) * Basis.from_scale(Vector3(size.x, 1.0, size.y)), at)]


## How deep an armed land mine sits, one's own and an enemy's (tiles; the model is 0.21 high, its foot ring 0.06 and
## its plate the top 0.035), as Factorio's pictures of them show (mine_arming.gd). --mine-arming=off: 0.
const MINE_ARMED := 0.06
const MINE_ENEMY_ARMED := 0.172
static var mine_arming := Switches.on("--mine-arming")


static func _placed(proto: ProtoDB.EntityProto, rec, at: Vector3) -> Transform3D:
	if mine_arming and proto.type == "land-mine" and RecordScan.ready():
		var left := int(rec.extra.get("lm", 0))
		at.y -= MINE_ARMED if left == 0 else (MINE_ENEMY_ARMED if left == -1 else 0.0)
	return ModelLibrary.placed(proto.name, proto.type, rec.dir, rec.extra, at)


## Where a model instance goes. Trees, rocks and ore tiles have no meaningful direction, so
## each gets its own turn and size from a hash of its position (stable across rebuilds and
## sessions); otherwise a forest looks stamped from one mould. Richer ore tiles stand taller.
func _model_transform(proto: ProtoDB.EntityProto, rec) -> Transform3D:
	var at := Vector3(rec.pos.x, 0.0, rec.pos.y)
	if not VARIED_TYPES.has(proto.type):
		return _placed(proto, rec, at)
	var h := hash(rec.fixed)
	var tv := int(rec.extra.get("tv", -1)) if proto.type == "tree" else -1  # (how the game draws the tree)
	if proto.type != "resource":
		# Nauvis's trees and rocks: Factorio's variations, sizes and fallen trees (nature_looks.gd).
		var looks: Variant = NatureLooks.placed(proto.name, h, at, tv)
		if looks != null:
			return looks
	var yaw := float(h & 0xffff) / 65536.0 * TAU
	var size := 0.9 + 0.2 * float((h >> 16) & 0xff) / 255.0
	var height := size
	if proto.type == "resource":
		var amount := maxf(float(rec.extra.get("a", 1000)), 1.0)
		height *= 0.6 + 0.6 * clampf(log(amount) / log(10000.0), 0.0, 1.0)
	return NatureLooks.stamp(Transform3D(Basis(Vector3.UP, yaw) * Basis.from_scale(Vector3(size, height, size)), at), tv)


func _build_group(part: ModelLibrary.AnimPart, xforms: Array, recs: Array) -> Anim.Group:
	var group := Anim.Group.new()
	group.part = part
	var upright: bool = part != null and part.upright
	for i in xforms.size():
		var rec = recs[i][0]
		var base: Transform3D = xforms[i]
		if upright:
			base = Transform3D(Basis.IDENTITY, base.origin)
		group.keys.append(rec.key)
		group.units.append(rec.unit)
		group.bases.append(base)
		group.stateful.append(Anim.state_source(str(recs[i][1])))
		group.hint_sg.append(clampi(int(rec.extra.get("sg", 0)), 0, 255))
		var custom := Anim.custom_for(rec, 1.0)
		if upright:
			custom.b = 0.0  # its sprite is drawn facing north
		group.customs.append(custom)
	return group


## A moving part's or glowing model's instances, handed to anim.gd, which sets them to where their
## entities' states have them now (most move in the shader from there).
func _add_group(mm: MultiMesh, part: ModelLibrary.AnimPart, xforms: Array, recs: Array, working: Dictionary, anim: Anim) -> Anim.Group:
	var t_gb := Time.get_ticks_usec() if Probing.on else 0
	var group := _build_group(part, xforms, recs)
	Probing.add("ap_gbuild", t_gb)
	group.mm = mm
	Anim.place(group, anim, working)
	anim_groups.append(group)
	if Anim.is_ticked_kind(group.kind):
		anim_tick_groups.append(group)
	return group
