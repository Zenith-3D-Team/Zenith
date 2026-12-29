extends Node3D
## Belt items of the Lines engine (v2, REDESIGN 2.7, PROGRESS.md#belt-v2-draw): draws the items of the lines a
## stepped BeltLinesNative holds, at one drawn clock. The tables and the evaluation are C++ (BeltLinesDrawNative):
## an item record is written when an item appears, leaves or changes block, a block's keyframe when its motion
## changes, so a full line flowing or standing writes nothing; each frame the evaluator places every item of the
## lines drawn and fills ItemCards' MultiMesh buffers, one MultiMesh a kind (and model variant) as v1's motion-vector
## path does (`belt_base = -2`): the same meshes, materials, lift, piles, one facing, LOD bands picked by the shaders
## where each item is drawn (full model / merged / box), shadows and contact rims.
##
## The adapter (belt_items.gd, `--belt-engine=v2`) calls:
##   attach(engine)                       a stepped BeltLinesNative of one surface (again after it is built anew)
##   set_pieces(meta) / set_height(h)     the pieces' lane meta as v1's drawing gets them (belt_lane_inset.gd
##                                        shifted to the pack's lane offset), the items' height
##   frame(line_ids, drawn_tick, camera,  every frame, after stepping the engine: the lines on v2 in the draw
##         view)                          window, the drawn tick (the one belt clock, absolute ticks) and the ground
##                                        rect in view (tiles x0, z0, x1, z1; none: no culling)
##   clear()                              nothing drawn, tables emptied (a surface change, v2 switched off)
##
## --belt-v2-draw=gpu (default): places every item on the GPU from incremental layered tables (belt_lines_v2_gpu.gd,
## belt_lines_draw_gpu.cpp, belt_lines_v2.gdshaderinc) through ItemCards (`record_tex = 2`); `--belt-v2-draw=cpu`
## evaluates buffers on the CPU worker pool (`belt_base = -2`).

const Workers := preload("res://scripts/world/workers.gd")
const Probing := preload("res://scripts/debug/probing.gd")
const ItemCards := preload("res://scripts/world/item_cards.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const BeltLinesV2Gpu := preload("res://scripts/world/belt_lines_v2_gpu.gd")
const Switches := preload("res://scripts/switches.gd")

const LOD_EVERY := 0.25  # seconds between ItemCards.update_distance_lod calls (as belt_items.gd's _lod_timer)

## "gpu" (default) or "cpu" (--belt-v2-draw=cpu).
var mode := "gpu":
	set(value):
		if playback or live:
			value = "cpu"  # (--belt-v2-playback and --belt-playback=live fill the CPU path's buffers)
		if value == mode:
			return
		mode = value
		_apply_mode()
## --belt-v2-playback=<file> (Experimental, a side-by-side test): inside the file's recording the items are drawn between
## its readings (tools/belt_playback_make.py) instead of where v2 predicts them, on the CPU path (belt_lines_draw_playback.cpp).
var playback := false
## --belt-playback=live (Experimental, group belt-playback): items on the lanes the bridge reads drawn between two readings,
## the rest by v2, on the CPU path (belt_lines_draw_live.cpp). Set by play_live().
var live := false
var playback_reached := -1  # the newest game tick the client was given (belt_items.gd): no later reading is used
const PLAYBACK_LOG_EVERY := 600
## (round 21) --belt-v2-first-capture=worker|old: the first capture after an attach (a whole engine's records: 100-300 ms at a
## station's start) runs on the engine's worker as an empty job; frames until it is in draw nothing (old = on the main thread)
var first_capture_worker := true
var _first_queued := false
var _first_done := false
var _has_drawn := false
## (round 24) --belt-v2-post-budget=<ms>|off: _frame_post stops giving a kind that is not drawn yet its first buffer once the
## frame's uploads took this long (4); the native frame lists every kind every frame, so it comes with the next one
## (off = all at once, as before: 995 ms at a station's start)
var post_budget_us := 4000
## --belt-v2-aabb-hold=on|off: a kind's MultiMesh bounds stay as sent while its items' bounds lie inside them (grown by
## 16 tiles when they leave, let go when 4x too large); v2's tight bounds changed every frame (a custom_aabb write and
## a shadow-cache invalidation per kind each frame, v1 sends one fixed box)
var aabb_hold := true
## --belt-v2-capture-skip=on|off: main-thread capture() uses try_lock and early-exits when the engine hasn't changed;
## off = before (blocking tables_mx_ lock + full prune_all/capture_impl each frame).
static var capture_skip := true
## --belt-v2-capture-async=on|off: once an initial snapshot is captured, dirty captures are kicked to the engine worker
## instead of running capture_impl() synchronously on the main thread (eliminates 2-6 ms v2d_capture_main spikes).
static var capture_async := true
## Mirrors BeltV2.lockfree_status (pushed by belt_items.gd): first_capture_worker reads tick_done() without sync().
var lockfree_status := true
## Main-thread µs by step of the last frame_begin / frame_end / _frame_post (name -> µs, summed until belt_items.gd takes them
## with take_parts() each frame: the spike line's bi_v2d_<name>, every step, no threshold)
var parts := {}


static func read_flags(args: PackedStringArray) -> void:
	capture_skip = true
	capture_async = true
	for a in args:
		if a == "--belt-v2-capture-skip=off":
			capture_skip = false
		elif a == "--belt-v2-capture-skip=on":
			capture_skip = true
		elif a == "--belt-v2-capture-async=off":
			capture_async = false
		elif a == "--belt-v2-capture-async=on":
			capture_async = true


func _pt(name: String, t0: int) -> void:
	if Probing.on:
		parts[name] = int(parts.get(name, 0)) + Time.get_ticks_usec() - t0


func take_parts() -> Dictionary:
	var p := parts
	parts = {}
	return p
## --belt-v2-cull=off: every line in the bridge's square evaluated and uploaded each frame (before); on (default): only
## the lines with a piece inside the ground rect in view (the items' shader view rect, belt_items.gd, plus CULL_MARGIN),
## and the buffers uploaded without hashing them first (they change every frame while items move).
var cull := true
const CULL_MARGIN := 4.0
## The item prototypes (belt_items.gd hands its own; ItemCards needs it for names, models and variants).
var protos: Object = null:
	set(value):
		protos = value
		if _cards != null:
			_cards.protos = value
## --belt-v2-capture=old: a line the engine laid again (a correction) is taken into the tables with a hash lookup per
## item, a hash set of the line and a search per draw block (before: 2-3 ms captures after an update); fast (default):
## its records found from the last time it was laid, its gone items by a walk beside the new list, its draw blocks by
## index (BeltLinesDrawNative.set_fast_capture: the same tables).
var fast_capture := true
## --belt-v2-chunk=<n>|old: item records a chunk of the frame's evaluation (BeltLinesDrawNative.set_chunk), 1024 by
## default so a view of a few thousand items is spread over the worker pool; old = 16384 (before: such a view was one
## chunk, evaluated on the main thread alone).
var chunk := 1024
## --belt-v2-capture-yield=off: frame() waits for the engine worker's whole capture of an update (round 5: about 200
## waits in 30 s, up to 4.7 ms); on (default): the capture lets a waiting frame in at its next tick boundary (the tables
## complete past the drawn clock; resyncs still hold), so a frame waits for at most one tick's capture.
var capture_yield := true
## --belt-v2-yield-resync=off: with capture-yield, a capture resyncing after a rewind held the lock throughout and its
## backward sweep too (round 6: about half of frame()'s waits for the worker were in resyncs); on (default): it lets a
## waiting frame in there as well once what it re-lays is past the drawn clock + 3 ticks, and in every sweep.
var yield_resync := true
## --belt-v2-frame-skip=off: frame() waits while the engine worker's capture holds the tables (round 11/12 at the bus:
## 50 waits in 30 s, 14 ms mean, up to 41 ms, most in resyncs); on (default): that frame's update is skipped and the
## last frame's buffers stay drawn, so the main thread never waits for the worker (BeltLinesDrawNative.set_frame_skip).
var frame_skip := true
## --belt-v2-draw-snap=on|off (default on): capture publishes a quad-buffered immutable EvalSnap/GeoSnap so CPU frame()
## and GPU gpu_frame() (with --belt-v2-gpu-snap=on) and truth_points() never acquire tables_mx_ (0 frame skips, 0 lock waits).
var draw_snap := true:
	set(value):
		if value == draw_snap:
			return
		draw_snap = value
		if native != null and native.has_method("set_draw_snap"):
			_join()
			_pending = false
			_pend_gpu = false
			_pend_gpu_ok = false
			_pend_gpu_prep = {}
			_last_uploaded = true
			native.call("set_draw_snap", value)
## --belt-v2-gpu-snap=on|off (default on): v2 GPU mode reads lock-free immutable EvalSnap/GeoSnap instead of tables_mx_.
var gpu_snap := true:
	set(value):
		if value == gpu_snap:
			return
		gpu_snap = value
		if native != null and native.has_method("set_gpu_snap"):
			_join()
			_pending = false
			_pend_gpu = false
			_pend_gpu_ok = false
			_pend_gpu_prep = {}
			_last_uploaded = true
			native.call("set_gpu_snap", value)
## --belt-v2-gpu-smooth=exact|analytic (default exact): exact SmoothState-driven active smoothing on GPU snapshot vs legacy analytical KF packing.
var gpu_smooth_exact := true:
	set(value):
		if value == gpu_smooth_exact:
			return
		gpu_smooth_exact = value
		if native != null and native.has_method("set_gpu_smooth_exact"):
			_join()
			_pending = false
			_pend_gpu = false
			_pend_gpu_ok = false
			_pend_gpu_prep = {}
			_last_uploaded = true
			native.call("set_gpu_smooth_exact", value)
## --belt-v2-defer-setters=off (round 18): the main thread's setters (set_pieces, update_pieces, set_height, set_curve_blend,
## set_kind) wait for the tables' lock, which a pool frame whose chunks are starved on a small PC, or the engine worker's
## lane-changing update, holds for up to seconds (the join's 5.9 s `v2_patch_async` on 4 threads); on (default): they are
## queued and applied by the next holder of the lock.
var defer_setters := true
## --belt-v2-meta-relay=on|off (items-move, default on): a lane-changing update's new pieces get their geometry when their
## meta arrives, which the C++ adapter (run_v2_sync / run_patch_async) hands over only after the engine's patch has laid
## them; off = before: those pieces kept no geometry, their items drawn nowhere near the belt (walking into belts away from
## where the game was joined showed none).
var meta_relay := true
## --belt-v2-skip-same=on (round 18, default off: on the bus the buffers change every frame, 1.67 vs 1.76 MB a frame): every kind's whole item buffer (1.7 MB a frame on the bus, v1: 7 KB) is uploaded every frame (off);
## on: the pool thread hashes each buffer and a kind whose buffer is the last one sent is put with ItemCards' change
## flag 0, as v1's steady kinds are, so nothing is uploaded for it.
var skip_same := false
## --belt-v2-frame-index=off: frame() walks every item record the tables hold (round 12 at the bus: 54,000 records for
## 9,700 drawn) and reads every engine line for its key and culling; on (default): an index built after each capture on
## the capturing thread lists each line's records, pieces and the lines consolidate needs, so frame() evaluates the drawn
## lines' records only, in the same order (the same buffers bit for bit; BeltLinesDrawNative.set_frame_index).
var frame_index := true
## --belt-v2-resync=all: after a rewind every line was truncated and laid again from the lowest tick it reached (round 7:
## most of frame()'s remaining waits for the worker, every update with a read older than the engine's tick rewinds);
## touched (default): only the lines an event changed in the engine's past and the lines joined to them (the replay of
## every other line is exactly what the tables hold: the engine is deterministic), none when nothing changed.
var resync_touched := true
## --belt-v2-resync-prune=on|off (default on): prune zombie records left on surviving DBlocks after resync at R
## (items that left a relaid line at or before R while other items kept their old DBlock alive).
var resync_prune := true
## --belt-v2-relabel-resync=on|off (default off): undo relabels after R when resync truncates past them,
## and keep cross-line relabel partners together in partial resyncs so pre-relabel UIDs match.
var relabel_resync := false
## --belt-v2-patch-rehome=on|off (v2-build-flicker, default on): after a --belt-v2-patch (a belt built or mined) the
## drawing's records before it move onto the lines the patch made (the same piece's new line and offset), so frames
## still drawing ticks before the patch show both sides of the change where they were; off = before (those ticks drawn
## from the old lines' places on the new lines: one side not drawn, or drawn packed on a new belt, for the clock's lag).
var patch_rehome := true
## --belt-v2-draw-jump=<tiles>|lerp (v2-rebuild-frame, default 0.5): a frame between two ticks blends an item's two
## world points when they are on different lines; where they are farther apart than this (a relabel or re-lay moving
## the item's id by whole places on one tick, as the bridge's re-read after a belt is built or mined does), the frame
## draws the nearer tick's point instead of a point in between. `lerp` (= 0) = before: for the one frame drawing that
## tick, most of the line was drawn sheared between its two layouts. C++ (CPU and GPU mirror) and the shader alike.
var draw_jump := 0.5
var draw_jump_hold := true
## --belt-blend-limit=on|off (default on): a frame between two ticks blends an item along its line only over a step belt
## motion explains (forward the line's speed and a correction of up to 32 on it but under one slot, backward a correction of up to 40, in 1/256 tile); a longer one is records of alike items changing places
## on a standing lane, and they stay at the first tick's place till the next. off = before: any step up to 128, so a
## stretch of the lane flashed aside for one frame. The shader reads the limit from f3d_v2_lines (belt_lines_draw_gpu.cpp).
var blend_limit := true
## --belt-v2-rehome-partial=on|off (v2-rebuild-frame, default on): --belt-v2-patch-rehome also on a partial resync. The
## client's every capture is one (the reads rewind the engine), so the re-home never ran in game: after a belt was mined or
## placed a whole line was drawn on its new layout from its old places, over other items, for the drawn clock's lag
## (about 17 frames, the line looking empty). off = before (re-home on full resyncs only, as Belt Lab's engine has).
var rehome_partial := true
## --belt-v2-gone-ghost=on|off (v2-underground-relay, default on): a patch taking pieces away (a belt mined, belts replaced
## by an underground pair) is captured at the engine's tick, ~15-20 ticks ahead of the drawn clock, and the re-home put
## the records' earlier entries on those pieces on no block, so the items there vanished that long before the game took
## them (station R's underground toggle: 24 items, 18 frames). On: they stay on a ghost copy of their old line (old
## geometry) until the re-lay's tick. Snapshot draws only (--belt-v2-gpu-snap, default on). off = before.
var gone_ghost := true
## --belt-v2-turn-ghost=on|off (v2-underground-relay, default off: no change seen on rotate in the window or the Lab; with --belt-v2-gone-ghost): a belt turned with R keeps
## its piece (same unit), so the re-home put its items' earlier entries on the turned geometry, drawn turned for the drawn
## clock's lag before the game turned it. On: a piece whose geometry changed is drawn from the ghost of its old line until
## the re-lay's tick. off = before.
var turn_ghost := false
## (--belt-v2-frame-lean=off: round 8, every frame the culled set worked out, every draw block pruned and consolidated)
## frame()'s overhead once a drawn tick: the culled set kept while lines, view and pieces are the same.
var frame_lean := true
## (round 17) --belt-v2-frame-wait=always: with --belt-v2-frame-thread the native frame was a low-priority pool task and
## frame_end() waited for it; on 4 threads (the Second PC; `belt_truth.py --affinity 4` here) the low-priority threads
## were busy with other jobs and the task started up to 0.5 s late (its own run under 4 ms), so the main thread stood
## (A/W 1% low 17/29 fps). never (default): the task is high priority and nothing waits for it: frame_end() uploads it
## only when done, else the last frame's buffers stay drawn and it is uploaded at the first frame_end() after it ends;
## no new frame is begun while one runs.
var frame_nowait := true
## (--belt-v2-draw-back=old: round 8, a correction putting a drawn item behind where it was drawn is a step back; hold,
## the default: held where it was till its line catches it up, after 60 ticks a slide back of 1/128 tile a tick)
var back_hold := true
## (--belt-v2-draw-back-cap=<n>, default 16 under strict smooth mode; 56/256 legacy) maximum backward jump (1/256 tile) held by draw-back.
var back_cap := 16.0
var _back_cap_explicit := false
## (--belt-v2-ease=off: M1's jump, M2 plan 2.8) a correction putting a drawn item AHEAD of where it was drawn is caught up
## at no more than twice its line's step a tick (30 ticks at most, 1.5 tile at most, then it snaps); on, the default.
var ease := true
## (--belt-v2-sweep=old: round 8, a line the engine saved twice in one tick laid from its last save, a mid-tick state, so
## the tick before it drawn wrong after a resync) first, the default: from its first save, as the engine's rewind.
var sweep_first := true
## (v2-worker-cost) --belt-v2-line-at-index=off: the capture's slow path rebuilds a line's past state by walking every
## undo record of every line from the engine's tick (before); on (default): from a per-line index of those records built
## once a capture. Same tables either way.
var line_at_index := true
## The CPU retains 12 transitions and feeds the shader four at a time. On overflow, keep the interval
## the display clock still needs. With --belt-v2-hist-keep=off, the oldest entry goes first.
var hist_keep := true
## (--belt-v2-dead-line=old: before, an item whose history entry at the drawn tick is on a line the engine no longer has (a restitch
## took it, the drawn clock still reads before it) was drawn at x = -place/256, z = line, nowhere near its belt, till the clock passed the
## restitch; hold, the default: the next entry stands in, the item waits at its first place)
var dead_line_hold := true
## Set by the truth log (belt_truth_log.gd v2_draw): the last frame's drawn clock.
## (round 15) --belt-v2-frame-thread=on|off: the native frame (placing the drawn lines' items, ~0.8 ms on the bus) runs
## on a pool thread from frame_begin() while the main thread goes on with the frame's other work, and frame_end()
## (belt_items.gd, at RenderingServer.frame_pre_draw) waits for it and uploads; off = all of it inside frame(), before
var frame_thread := true
var _frame_thread_flag := true
## 1 = fixed-depth 1-frame async GPU pipeline (stage N+1 while frame_pre_draw applies N); 0 = lockstep depth-0.
## Initialized from BeltLinesDrawNative C++ CLI parsing (default 1 when frame_thread=on, 0 otherwise).
var pipe_depth := -1:
	set(value):
		pipe_depth = value
		if native != null and native.has_method("set_pipe_depth"):
			native.call("set_pipe_depth", value)
var _present_clock: RefCounted = null
## --belt-v2-gpu-thread=on|off (default on): runs BeltLinesDrawNative.gpu_frame() on WorkerThreadPool
## via frame_begin()/frame_end() (unless --belt-v2-frame-thread=off); off = synchronous main-thread gpu_frame().
var gpu_thread := Switches.on("--belt-v2-gpu-thread"):
	set(value):
		gpu_thread = value
		if mode == "gpu":
			frame_thread = _frame_thread_flag and gpu_thread
## --belt-v2-gpu-fast-fetch=on|off (default on): trimmed shader texelFetch + cached textureSize in belt_lines_v2.gdshaderinc / item_contact.gdshader.
var gpu_fast_fetch := Switches.on("--belt-v2-gpu-fast-fetch"):
	set(value):
		gpu_fast_fetch = value
		RenderingServer.global_shader_parameter_set(&"f3d_v2_fast_fetch", 1.0 if gpu_fast_fetch else 0.0)
## --belt-v2-gpu-variants=close|all (default close): collapse Band 1 & Band 2 variant index to 0 in C++.
var gpu_vars_all := Switches.value("--belt-v2-gpu-variants", "close") == "all":
	set(value):
		gpu_vars_all = value
		if native != null and native.has_method("set_gpu_vars_all"):
			native.call("set_gpu_vars_all", value)
## --belt-v2-gpu-tight-bounds=on|off (default on): per-kind AABB instead of whole-square gpu_up_bounds_.
var gpu_tight_bounds := Switches.on("--belt-v2-gpu-tight-bounds"):
	set(value):
		gpu_tight_bounds = value
		if native != null and native.has_method("set_gpu_tight_bounds"):
			native.call("set_gpu_tight_bounds", value)
## --belt-v2-gpu-compact=tight|legacy (default tight): tighter GpuKind slot compaction threshold & 30-frame cooldown.
var gpu_compact_tight := Switches.value("--belt-v2-gpu-compact", "tight") != "legacy":
	set(value):
		gpu_compact_tight = value
		if native != null and native.has_method("set_gpu_compact_tight"):
			native.call("set_gpu_compact_tight", value)
## --belt-v2-gpu-fastpath=on|off (default on): incremental drawn_changed delta (no blanket force_full or bounds_dirty) and cached Step 7 mv_on slots/copies.
var gpu_fastpath := Switches.on("--belt-v2-gpu-fastpath"):
	set(value):
		if value == gpu_fastpath:
			return
		gpu_fastpath = value
		if native != null:
			_join()
			native.set_meta(&"gpu_fastpath", value)
			if native.has_method("set_gpu_compact_tight"):
				native.call("set_gpu_compact_tight", gpu_compact_tight)
## --belt-v2-stats-fast=on|off (default on): O(1) live_items/live_blocks in stats(), retries next frame if
## tables_mx_ is contended instead of printing zeros, and prints the 3 summary lines in one flush; off = old scan + 3x print.
var stats_fast := Switches.on("--belt-v2-stats-fast"):
	set(value):
		stats_fast = value
		if native != null and native.has_method("set_stats_fast"):
			native.call("set_stats_fast", value)
## --belt-v2-log-periodic=on|off (default off): emit 30 s mid-run [belt-v2-draw] print();
## off = emit summary once on shutdown (_exit_tree) to avoid 2.5-4 ms Windows stdout/log flush spikes mid-run.
var log_periodic := Switches.on("--belt-v2-log-periodic", false)
## --belt-v2-gpu-shadow=on|off (Diagnostic, default off): enable GPU shadow-state auditing.
var gpu_shadow_on := false
var gpu_job_cfg := true
var gpu_presented_truth := true
var seam_hold := true
## --belt-v2-mv-fast=on|off (Compatibility, default on): fast C++ MV buffer packing on GPU path.
var gpu_mv_fast := true
## --belt-v2-snap-delta=on|off (Experimental, default on): incremental delta snapshot publishing.
var snap_delta := true
## --belt-v2-gpu-worker=cpp|wtp (Compatibility, default cpp): use dedicated C++ worker thread vs WorkerThreadPool.
var gpu_worker_wtp := false
var _shutdown_logged := false
## (round 15, test) --belt-v2-upload-every=<n>: item buffers handed to the renderer every n-th frame only (1 = every frame)
var upload_every := 1
var last_drawn := 0.0
## last_drawn is the requested sample. Keep the visible tick unchanged on late or skipped uploads.
var presented_tick := -1.0
## Resolve the near square only after the draw clock has chosen its sample. A pool frame can
## finish several frames later, so its far mask travels with its buffers until upload.
var square_at_tick: Callable
var _sample_square := Vector3(0.0, 0.0, -1.0)
var presented_square := Vector3(0.0, 0.0, -1.0)
## (v2-bus-frozen) --belt-v2-draw-clock=follow|old (default follow; old = before): with --belt-v2-async the drawn tick was
## the game's drawn clock cut to the tick the tables were captured at. Whenever the engine's worker was behind (on the bus
## always: it fell 15-45 s behind) every frame drew at exactly the captured tick, the engine's newest, where every
## splitter input's hold from the newest reads is still open, so the lines into splitters and all behind them stood, and
## the drawing moved only in steps when a capture came. follow: the drawn tick runs at the game's clock less a delay that
## follows how far ahead of the tables (less --belt-v2-draw-edge) that clock has been over the last 120 frames.
## Keep half the edge in reserve for late captures. The other half keeps us away from the newest open holds.
var follow_clock := true
## (v2-bus-frozen) --belt-v2-draw-edge=<ticks> (default 12, with --belt-v2-draw-clock=follow): target distance
## behind the captured tick. The tables' first tick takes precedence while the history fills.
var draw_edge := 12.0:
	set(value):
		draw_edge = value
		if _present_clock != null:
			_present_clock.set("draw_edge", value)
## (v2-bus-holes) --belt-v2-draw-floor=tables|old (default tables; old = before): when the tables are laid whole again
## (a new engine generation's attach after a rebuild or a patch fallback, or a capture that starts them over) every
## item's history starts at that capture's tick and nothing is drawn before it, while the follow clock was still
## its 12-25 ticks behind: every v2 item on the map vanished until the clock got there (whole areas gone and back).
## tables: the drawn tick is never before the tables' first tick (BeltLinesDrawNative.tables_from).
var draw_floor := true:
	set(value):
		draw_floor = value
		if _present_clock != null:
			_present_clock.set("draw_floor", value)
## (v2-bus-holes) --belt-v2-draw-catchup=<ticks>|off (default 12; off = before): the follow clock's delay came down
## at most a quarter tick a frame, so after a join or reconnect (the engine's worker far behind at first, then
## caught up) the drawn tick sat hundreds of ticks behind the tables for about 20 s. Now a delay over the one wanted
## by more than this many ticks is dropped to it at once (one jump forward); smaller drifts slew as before.
var draw_catchup := 12.0:
	set(value):
		draw_catchup = value
		if _present_clock != null:
			_present_clock.set("draw_catchup", value)
var _fc_delay := 0.0
var _fc_target := -1.0e18
var _fc_last := -1.0e18
var _fc_floor := -1.0e18  # the first captured tick of these tables: nothing is kept before it
var _fc_ct := -1.0e18
var _fc_need := PackedFloat64Array()
var _fc_i := 0
const FC_WINDOW := 120  # frames the delay's peak is taken over
const FC_SLEW := 0.25  # maximum ordinary delay correction per frame, in ticks
const FC_RATE := 0.125  # also limit it to 1/8 of the incoming tick step, even above 60 fps
## (--belt-v2-async, set by belt_items.gd) The engine's worker captures into the tables after each update; capture()
## here skips while it runs and the items are drawn at most at the tick the tables hold (frame() waits only while the
## worker captures, never while it observes).
var async_skip := false:
	set(value):
		async_skip = value
		if native != null and native.has_method("set_async_skip"):
			native.call("set_async_skip", value)

var native: RefCounted = null
var _frames_n := 0  # (async_skip) frames drawn, and of them clamped to the tables' tick (log every 30 s)
var _clamped_n := 0
var _clamped_ticks := 0.0
var _clamp_log_msec := 0
var _clamp_log_init := false
## (the 30 s line) main-thread time of frame() by part, microseconds: [native capture + frame, the uploads, the LOD
## pass, the whole call] summed, the whole call's worst, and frames whose whole call took over 1 ms
var _t_sum := PackedInt64Array([0, 0, 0, 0])
var _t_max := 0
var _t_over1 := 0
var _engine: RefCounted = null
var _cards: Node = null
var _last_truth: Array = []  # last truth_points() answer (returned on a late/un-uploaded pool frame)
var truth_tick := -1.0  # tick of that answer, which can lag presented_tick during consecutive late uploads
var _last_uploaded := true  # false while an async frame_begin() task has not yet uploaded to MultiMeshes
var _lod_timer := LOD_EVERY
var _bounds := AABB()
var _v2_gpu: RefCounted = null


func _init() -> void:
	name = "BeltLinesDraw"
	var cli_args: PackedStringArray = OS.get_cmdline_args() + Switches.args()
	gpu_shadow_on = Switches.on_in(cli_args, "--belt-v2-gpu-shadow", false)
	gpu_mv_fast = Switches.on_in(cli_args, "--belt-v2-mv-fast", true)
	snap_delta = Switches.on_in(cli_args, "--belt-v2-snap-delta", true)
	gpu_worker_wtp = Switches.value_in(cli_args, "--belt-v2-gpu-worker", "cpp") == "wtp"
	# (round 15) the user args after `--` too: a launcher's (belt_truth.py) switches never reached this loop before
	for a in cli_args:
		if a.begins_with("--belt-v2-draw="):
			mode = a.substr(15)
		elif a == "--belt-v2-cull=off":
			cull = false
		elif a == "--belt-v2-cull=on":
			cull = true
		elif a == "--belt-v2-capture=old":
			fast_capture = false
		elif a == "--belt-v2-capture=fast":
			fast_capture = true
		elif a == "--belt-v2-capture-yield=off":
			capture_yield = false
		elif a == "--belt-v2-capture-yield=on":
			capture_yield = true
		elif a == "--belt-v2-yield-resync=off":
			yield_resync = false
		elif a == "--belt-v2-yield-resync=on":
			yield_resync = true
		elif a == "--belt-v2-draw-clock=old":
			follow_clock = false
		elif a == "--belt-v2-draw-clock=follow":
			follow_clock = true
		elif a == "--belt-v2-draw-catchup=off":
			draw_catchup = -1.0
		elif a.begins_with("--belt-v2-draw-catchup="):
			draw_catchup = maxf(1.0, float(a.get_slice("=", 1)))
		elif a == "--belt-v2-draw-floor=old":
			draw_floor = false
		elif a == "--belt-v2-draw-floor=tables":
			draw_floor = true
		elif a.begins_with("--belt-v2-draw-edge="):
			draw_edge = maxf(0.0, float(a.get_slice("=", 1)))
		elif a == "--belt-v2-frame-skip=off":
			frame_skip = false
		elif a == "--belt-v2-frame-skip=on":
			frame_skip = true
		elif a == "--belt-v2-draw-snap=off":
			draw_snap = false
		elif a == "--belt-v2-draw-snap=on":
			draw_snap = true
		elif a == "--belt-v2-gpu-snap=off":
			gpu_snap = false
		elif a == "--belt-v2-gpu-snap=on":
			gpu_snap = true
		elif a == "--belt-v2-gpu-smooth=analytic":
			gpu_smooth_exact = false
		elif a == "--belt-v2-gpu-smooth=exact":
			gpu_smooth_exact = true
		elif a == "--belt-v2-capture-skip=off":
			capture_skip = false
		elif a == "--belt-v2-capture-skip=on":
			capture_skip = true
		elif a == "--belt-v2-capture-async=off":
			capture_async = false
		elif a == "--belt-v2-capture-async=on":
			capture_async = true
		elif a == "--belt-v2-lockfree-status=off":
			lockfree_status = false
		elif a == "--belt-v2-lockfree-status=on":
			lockfree_status = true
		elif a == "--belt-v2-skip-same=off":
			skip_same = false
		elif a == "--belt-v2-skip-same=on":
			skip_same = true
		elif a == "--belt-v2-aabb-hold=off":
			aabb_hold = false
		elif a == "--belt-v2-aabb-hold=on":
			aabb_hold = true
		elif a == "--belt-v2-post-budget=off":
			post_budget_us = 0
		elif a.begins_with("--belt-v2-post-budget="):
			post_budget_us = int(float(a.substr(22)) * 1000.0)
		elif a == "--belt-v2-first-capture=old":
			first_capture_worker = false
		elif a == "--belt-v2-first-capture=worker":
			first_capture_worker = true
		elif a == "--belt-v2-defer-setters=off":
			defer_setters = false
		elif a == "--belt-v2-defer-setters=on":
			defer_setters = true
		elif a == "--belt-v2-meta-relay=off":
			meta_relay = false
		elif a == "--belt-v2-meta-relay=on":
			meta_relay = true
		elif a == "--belt-v2-frame-index=off":
			frame_index = false
		elif a == "--belt-v2-frame-index=on":
			frame_index = true
		elif a == "--belt-v2-resync=all":
			resync_touched = false
		elif a == "--belt-v2-resync=touched":
			resync_touched = true
		elif a == "--belt-v2-resync-prune=off":
			resync_prune = false
		elif a == "--belt-v2-resync-prune=on":
			resync_prune = true
		elif a == "--belt-v2-relabel-resync=off":
			relabel_resync = false
		elif a == "--belt-v2-relabel-resync=on":
			relabel_resync = true
		elif a == "--belt-v2-patch-rehome=off" or a == "--belt-v2-patch-rehome=old":
			patch_rehome = false
		elif a == "--belt-v2-patch-rehome=on":
			patch_rehome = true
		elif a == "--belt-v2-rehome-partial=off" or a == "--belt-v2-rehome-partial=old":
			rehome_partial = false
		elif a == "--belt-v2-rehome-partial=on":
			rehome_partial = true
		elif a == "--belt-v2-gone-ghost=off" or a == "--belt-v2-gone-ghost=old":
			gone_ghost = false
		elif a == "--belt-v2-gone-ghost=on":
			gone_ghost = true
		elif a == "--belt-v2-turn-ghost=off" or a == "--belt-v2-turn-ghost=old":
			turn_ghost = false
		elif a == "--belt-v2-turn-ghost=on":
			turn_ghost = true
		elif a.begins_with("--belt-v2-draw-jump="):
			var jv := a.get_slice("=", 1)
			draw_jump = 0.0 if jv == "lerp" or jv == "old" or jv == "off" else maxf(0.0, jv.to_float())
		elif a == "--belt-v2-jump-hold=off" or a == "--belt-v2-jump-hold=old":
			draw_jump_hold = false
		elif a == "--belt-v2-jump-hold=on":
			draw_jump_hold = true
		elif a == "--belt-blend-limit=off" or a == "--belt-blend-limit=old":
			blend_limit = false
		elif a == "--belt-blend-limit=on":
			blend_limit = true
		elif a == "--belt-v2-frame-lean=off":
			frame_lean = false
		elif a == "--belt-v2-frame-lean=on":
			frame_lean = true
		elif a == "--belt-v2-ease=off":
			ease = false
		elif a == "--belt-v2-ease=on":
			ease = true
		elif a == "--belt-v2-draw-back=old":
			back_hold = false
		elif a == "--belt-v2-draw-back=hold":
			back_hold = true
		elif a.begins_with("--belt-v2-draw-back-cap="):
			back_cap = maxf(0.0, a.substr(24).to_float())
			_back_cap_explicit = true
		elif a == "--belt-v2-line-at-index=off" or a == "--belt-v2-line-at-index=on":
			line_at_index = a.ends_with("=on")
		elif a == "--belt-v2-sweep=old":
			sweep_first = false
		elif a == "--belt-v2-sweep=first":
			sweep_first = true
		elif a == "--belt-v2-dead-line=old":
			dead_line_hold = false
		elif a == "--belt-v2-dead-line=hold":
			dead_line_hold = true
		elif a == "--belt-v2-hist-keep=off":
			hist_keep = false
		elif a == "--belt-v2-hist-keep=on":
			hist_keep = true
		elif a.begins_with("--belt-v2-upload-every="):
			upload_every = maxi(1, a.substr(23).to_int())
		elif a == "--belt-v2-frame-thread=off":
			_frame_thread_flag = false
			frame_thread = false
		elif a == "--belt-v2-frame-thread=on":
			_frame_thread_flag = true
			frame_thread = true
		elif a == "--belt-v2-gpu-thread=off":
			gpu_thread = false
		elif a == "--belt-v2-gpu-thread=on":
			gpu_thread = true
		elif a == "--belt-v2-gpu-fast-fetch=off":
			gpu_fast_fetch = false
		elif a == "--belt-v2-gpu-fast-fetch=on":
			gpu_fast_fetch = true
		elif a == "--belt-v2-gpu-variants=all":
			gpu_vars_all = true
		elif a == "--belt-v2-gpu-variants=close":
			gpu_vars_all = false
		elif a == "--belt-v2-gpu-tight-bounds=off":
			gpu_tight_bounds = false
		elif a == "--belt-v2-gpu-tight-bounds=on":
			gpu_tight_bounds = true
		elif a == "--belt-v2-gpu-compact=legacy":
			gpu_compact_tight = false
		elif a == "--belt-v2-gpu-compact=tight":
			gpu_compact_tight = true
		elif a == "--belt-v2-gpu-fastpath=off":
			gpu_fastpath = false
		elif a == "--belt-v2-gpu-fastpath=on":
			gpu_fastpath = true
		elif a == "--belt-v2-stats-fast=off":
			stats_fast = false
		elif a == "--belt-v2-stats-fast=on":
			stats_fast = true
		elif a == "--belt-v2-log-periodic=off":
			log_periodic = false
		elif a == "--belt-v2-log-periodic=on":
			log_periodic = true
		elif a == "--belt-v2-frame-wait=always":
			frame_nowait = false
		elif a == "--belt-v2-frame-wait=never":
			frame_nowait = true
		elif a == "--belt-v2-chunk=old":
			chunk = 16384
		elif a.begins_with("--belt-v2-chunk="):
			chunk = maxi(256, a.substr(16).to_int())
	if NativeLibrary.ensure() and ClassDB.class_exists("BeltPresentClock"):
		_ensure_present_clock()
	if NativeLibrary.ensure() and ClassDB.class_exists("BeltLinesDrawNative"):
		native = ClassDB.instantiate("BeltLinesDrawNative")
		if native.has_method("set_fast_capture"):
			native.call("set_fast_capture", fast_capture)
		if native.has_method("set_chunk"):
			native.call("set_chunk", chunk)
		if native.has_method("set_capture_yield"):
			native.call("set_capture_yield", capture_yield)
		if native.has_method("set_frame_skip"):
			native.call("set_frame_skip", frame_skip)
		if native.has_method("set_draw_snap"):
			native.call("set_draw_snap", draw_snap)
		if native.has_method("set_gpu_snap"):
			native.call("set_gpu_snap", gpu_snap)
		if native.has_method("set_gpu_smooth_exact"):
			native.call("set_gpu_smooth_exact", gpu_smooth_exact)
		if native.has_method("set_capture_skip"):
			native.call("set_capture_skip", capture_skip)
		if native.has_method("set_skip_same"):
			native.call("set_skip_same", skip_same)
		if native.has_method("set_defer_setters"):
			native.call("set_defer_setters", defer_setters)
		if native.has_method("set_meta_relay"):
			native.call("set_meta_relay", meta_relay)
		if native.has_method("set_frame_index"):
			native.call("set_frame_index", frame_index)
		if native.has_method("set_yield_resync"):
			native.call("set_yield_resync", yield_resync)
		if native.has_method("set_resync_touched"):
			native.call("set_resync_touched", resync_touched)
		if native.has_method("set_resync_prune"):
			native.call("set_resync_prune", resync_prune)
		if native.has_method("set_relabel_resync"):
			native.call("set_relabel_resync", relabel_resync)
		if native.has_method("set_patch_rehome"):
			native.call("set_patch_rehome", patch_rehome)
		if native.has_method("set_rehome_partial"):
			native.call("set_rehome_partial", rehome_partial)
		if native.has_method("set_gone_ghost"):
			native.call("set_gone_ghost", gone_ghost)
		if native.has_method("set_turn_ghost"):
			native.call("set_turn_ghost", turn_ghost)
		if native.has_method("set_draw_jump"):
			native.call("set_draw_jump", draw_jump)
		if native.has_method("set_draw_jump_hold"):
			native.call("set_draw_jump_hold", draw_jump_hold)
		if native.has_method("set_blend_limit"):
			native.call("set_blend_limit", blend_limit)
		RenderingServer.global_shader_parameter_set(&"f3d_v2_jump", -draw_jump if draw_jump_hold else draw_jump)
		RenderingServer.global_shader_parameter_set(&"f3d_v2_fast_fetch", 1.0 if gpu_fast_fetch else 0.0)
		if native.has_method("set_gpu_vars_all"):
			native.call("set_gpu_vars_all", gpu_vars_all)
		if native.has_method("set_gpu_tight_bounds"):
			native.call("set_gpu_tight_bounds", gpu_tight_bounds)
		native.set_meta(&"gpu_fastpath", gpu_fastpath)
		if native.has_method("set_gpu_compact_tight"):
			native.call("set_gpu_compact_tight", gpu_compact_tight)
		if native.has_method("set_frame_lean"):
			native.call("set_frame_lean", frame_lean)
		if native.has_method("set_back_hold"):
			native.call("set_back_hold", back_hold)
		if _back_cap_explicit and native.has_method("set_back_cap"):
			native.call("set_back_cap", back_cap)
		elif native.has_method("get_back_cap"):
			back_cap = float(native.call("get_back_cap"))
		if native.has_method("set_ease"):
			native.call("set_ease", ease)
		if pipe_depth >= 0 and native.has_method("set_pipe_depth"):
			native.call("set_pipe_depth", pipe_depth)
		elif native.has_method("get_pipe_depth_explicit") and bool(native.call("get_pipe_depth_explicit")):
			pipe_depth = int(native.call("get_pipe_depth"))
		if native.has_method("set_sweep_first"):
			native.call("set_sweep_first", sweep_first)
		if native.has_method("set_line_at_index"):
			native.call("set_line_at_index", line_at_index)
		if native.has_method("set_hist_keep"):
			native.call("set_hist_keep", hist_keep)
		if native.has_method("set_dead_hold"):
			native.call("set_dead_hold", dead_line_hold)
		if native.has_method("set_stats_fast"):
			native.call("set_stats_fast", stats_fast)
		if native.has_method("set_gpu_shadow_on"):
			native.call("set_gpu_shadow_on", gpu_shadow_on)
		if native.has_method("set_gpu_job_cfg"):
			native.call("set_gpu_job_cfg", gpu_job_cfg)
		if native.has_method("set_gpu_presented_truth"):
			native.call("set_gpu_presented_truth", gpu_presented_truth)
		if native.has_method("set_seam_hold"):
			native.call("set_seam_hold", seam_hold)
		if native.has_method("set_gpu_mv_fast"):
			native.call("set_gpu_mv_fast", gpu_mv_fast)
		if native.has_method("set_snap_delta"):
			native.call("set_snap_delta", snap_delta)
		if native.has_method("set_gpu_worker_wtp"):
			native.call("set_gpu_worker_wtp", gpu_worker_wtp)
	_load_playback(Switches.value_in(cli_args, "--belt-v2-playback", ""))
	_cards = ItemCards.new()
	_cards.name = "Cards"
	_cards.protos = protos
	_cards.belt_footprints = true
	_cards.contact = true
	_cards.casts_shadow = false
	_cards.render_layers = ItemCards.BELT_LAYER
	_cards.allow_lod = true
	_cards.split_bands = true
	_cards.use_shadow_proxy = true
	_cards.mv_no_hash = cull
	_cards.defer_dress_budget_usec = 1500
	if native != null and native.has_method("gpu_mv_buf"):
		var mv_getter: Callable = func(id: int) -> PackedFloat32Array:
			return native.call("gpu_mv_buf", id) as PackedFloat32Array
		_cards.mv_buf_getter = mv_getter
	add_child(_cards)
	_apply_mode()


func _load_playback(path: String) -> void:
	if path == "" or native == null or not native.has_method("load_playback"):
		return
	if not bool(native.call("load_playback", path)):
		push_error("--belt-v2-playback: %s is not a playback file: Belt v2 draws as ever" % path)
		return
	playback = true
	draw_snap = true
	mode = "cpu"
	print("[playback] %s" % path)


## (--belt-playback=live) The readings (a BeltPlaybackLive) drawn beside v2's items from now on. Before the first frame.
func play_live(source: RefCounted) -> void:
	if source == null or native == null or not native.has_method("set_playback_live"):
		return
	native.call("set_playback_live", source)
	live = true
	draw_snap = true
	mode = "cpu"


func _exit_tree() -> void:
	_join()
	if native != null and native.has_method("gpu_worker_stop"):
		native.call("gpu_worker_stop")
	if not log_periodic and not _shutdown_logged and async_skip and _frames_n > 0 and native != null:
		_shutdown_logged = true
		_emit_stats_log(Time.get_ticks_msec(), true)
	clear()


## Whether the first capture has completed and at least one frame has been drawn since attach/clear.
func has_first_done() -> bool:
	return _has_drawn and (not _first_queued or _first_done)


func _apply_mode() -> void:
	if _cards == null:
		return
	_join()
	_pending = false
	_pend_gpu = false
	_pend_gpu_ok = false
	_pend_gpu_prep = {}
	_last_uploaded = true
	_reset_pipe_state()
	var want_proxy := mode == "gpu"
	if not want_proxy and _v2_gpu != null:
		_v2_gpu.call("clear")
	if bool(_cards.get("use_shadow_proxy")) != want_proxy:
		_cards.set("use_shadow_proxy", want_proxy)
		if int(_cards.call("kind_count")) > 0:
			_cards.call("reset")
	if mode == "gpu":
		frame_thread = _frame_thread_flag and gpu_thread
		_cards.record_tex = 2
		if native != null and native.has_method("set_gpu_mode"):
			native.call("set_gpu_mode", true)
		if _v2_gpu == null and native != null:
			_v2_gpu = BeltLinesV2Gpu.new(native, _cards, Callable(), _clear_kinds_sent)
	else:
		frame_thread = _frame_thread_flag
		_cards.record_tex = 0
		if native != null and native.has_method("set_gpu_mode"):
			native.call("set_gpu_mode", false)


func _clear_kinds_sent() -> void:
	if native != null:
		native.call("reset_cpu_post", false)


## Environmental state from belt_items.gd (MV active, LOD anchor, shadows) for GPU and CPU modes.
func set_env(mv_on: bool, anchor: Vector3, use_char: bool, casts_shadow: bool, shadow_ref: Vector3, shadow_within: float) -> void:
	if _v2_gpu != null:
		_v2_gpu.call("set_env", mv_on, anchor, use_char, casts_shadow, shadow_ref, shadow_within)
	elif _cards != null:
		if bool(_cards.get("casts_shadow")) != casts_shadow:
			_cards.set("casts_shadow", casts_shadow)
		if shadow_ref != Vector3.INF and shadow_within >= 0.0:
			_cards.call("update_shadow_cam", shadow_ref, shadow_within)


## Applies live debug-menu changes to item rendering / LOD settings.
func apply_debug_item_settings(rebuild_kinds := false) -> void:
	_join()
	_pending = false
	_pend_gpu = false
	_pend_gpu_ok = false
	_pend_gpu_prep = {}
	_last_uploaded = true
	_reset_pipe_state()
	if rebuild_kinds:
		_cards.reset()
	if native != null:
		native.call("reset_cpu_post", rebuild_kinds)
	if _v2_gpu != null:
		_v2_gpu.call("apply_debug_item_settings", rebuild_kinds)
	_lod_timer = LOD_EVERY


## Whether v2 can draw here (the native library is there).
func available() -> bool:
	return native != null


func _ensure_present_clock() -> RefCounted:
	if _present_clock == null and NativeLibrary.ensure() and ClassDB.class_exists("BeltPresentClock"):
		_present_clock = ClassDB.instantiate("BeltPresentClock")
		_present_clock.set("draw_edge", draw_edge)
		_present_clock.set("draw_catchup", draw_catchup)
		_present_clock.set("draw_floor", draw_floor)
	return _present_clock


func set_clock_align(on: bool) -> void:
	var pc := _ensure_present_clock()
	if pc != null:
		pc.call("set_clock_align", on)


func get_clock_align() -> bool:
	var pc := _ensure_present_clock()
	if pc != null:
		return bool(pc.call("get_clock_align"))
	return true


func compute_direct_clock_target(game_tick: float, game_gap: float, margin := 12.0) -> float:
	var pc := _ensure_present_clock()
	if pc != null:
		return float(pc.call("compute_direct_target", game_tick, game_gap, margin))
	return game_tick - game_gap - margin if game_tick >= 0.0 else -1.0


func set_pipe_depth(depth: int) -> void:
	pipe_depth = clampi(depth, 0, 1)


func get_pipe_depth() -> int:
	return _effective_pipe_depth()


func _effective_pipe_depth() -> int:
	if not frame_thread:
		return 0
	if pipe_depth >= 0:
		return clampi(pipe_depth, 0, 1)
	if native != null and native.has_method("get_pipe_depth"):
		return clampi(int(native.call("get_pipe_depth")), 0, 1)
	return 1


func _use_gpu_pipe_1() -> bool:
	return mode == "gpu" and _v2_gpu != null and _v2_gpu != native and frame_thread and _effective_pipe_depth() == 1 and native != null and native.has_method("gpu_stage_frame_meta")


func _use_cpp_gpu_worker() -> bool:
	return not gpu_worker_wtp and native != null and native.has_method("gpu_worker_submit") and native.has_method("gpu_worker_ready") and native.has_method("gpu_worker_wait")


func set_smooth_mode(mode_val: Variant) -> void:
	if native != null and native.has_method("set_smooth_mode"):
		native.call("set_smooth_mode", mode_val)
		if native.has_method("get_back_cap"):
			back_cap = float(native.call("get_back_cap"))


func get_smooth_mode() -> String:
	if native != null and native.has_method("get_smooth_mode"):
		return str(native.call("get_smooth_mode"))
	return "strict"


func get_presented_tick() -> float:
	if native != null and _v2_gpu != native and mode == "gpu" and native.has_method("get_presented_tick"):
		var pt := float(native.call("get_presented_tick"))
		if pt >= 0.0:
			return pt
	return presented_tick


func get_presented_square() -> Vector3:
	if native != null and _v2_gpu != native and mode == "gpu" and native.has_method("get_presented_square"):
		var pt := float(native.call("get_presented_tick"))
		if pt >= 0.0:
			return native.call("get_presented_square") as Vector3
	return presented_square


func is_attach_pending() -> bool:
	return native != null and native.has_method("is_attach_pending") and bool(native.call("is_attach_pending"))


func _reset_pipe_state() -> void:
	_pipe_in_flight = false
	_pipe_task_cpp = false
	_pipe_task_ok = false
	_pipe_task_prep = {}
	_pipe_task_cam = null
	_pipe_task_t = -1.0
	_pipe_task_sq = Vector3(0.0, 0.0, -1.0)
	_pipe_task_seq = 0
	_pipe_queued = false
	_pipe_queued_ok = false
	_pipe_queued_prep = {}
	_pipe_queued_cam = null
	_pipe_queued_tick = -1.0
	_pipe_queued_sq = Vector3(0.0, 0.0, -1.0)


func attach(engine: RefCounted) -> void:
	_join()
	_presented_at_begin = false
	_truth_rects = null
	_pending = false
	_pend_gpu = false
	_pend_gpu_ok = false
	_pend_gpu_prep = {}
	_last_uploaded = true
	_reset_pipe_state()
	_engine = engine
	if native != null:
		if native.has_method("set_capture_skip"):
			native.call("set_capture_skip", capture_skip)
		native.call("attach", engine)
	var pend := is_attach_pending()
	if not pend or not _has_drawn:
		_first_queued = false
		_first_done = false
		_has_drawn = false
		presented_tick = -1.0
		presented_square = Vector3(0.0, 0.0, -1.0)
		if mode == "gpu" and _v2_gpu != null:
			_v2_gpu.call("on_attach")
		_last_truth = []
		truth_tick = -1.0
		if _present_clock != null:
			_present_clock.call("reset")


func set_pieces(meta: PackedInt64Array) -> void:
	if not defer_setters:
		_join()
	if native != null:
		native.call("set_pieces", meta)


## (M2 step 6) The meta of the pieces an engine patch changes (the others' stay).
func update_pieces(meta: PackedInt64Array) -> void:
	if not defer_setters:
		_join()
	if native != null and native.has_method("update_pieces"):
		native.call("update_pieces", meta)


func set_height(h: float) -> void:
	if not defer_setters:
		_join()
	if native != null:
		native.call("set_height", h)


func set_curve_blend(b: float) -> void:
	if not defer_setters:
		_join()
	if native != null:
		native.call("set_curve_blend", b)


func clear() -> void:
	_join()
	_presented_at_begin = false
	_truth_rects = null
	_pending = false
	_pend_gpu = false
	_pend_gpu_ok = false
	_pend_gpu_prep = {}
	_last_uploaded = true
	_reset_pipe_state()
	_first_queued = false
	_first_done = false
	_has_drawn = false
	presented_tick = -1.0
	presented_square = Vector3(0.0, 0.0, -1.0)
	_last_truth = []
	truth_tick = -1.0
	if _present_clock != null:
		_present_clock.call("reset")
	if native != null:
		native.call("clear_cpu_post", _cards)
		native.call("clear")
	if _v2_gpu != null:
		_v2_gpu.call("clear")


## Every frame: the tables brought to the engine's tick, then the items of `line_ids` placed at `drawn_tick`.
## The last frame()'s main-thread parts (µs): capture, the native frame, the uploads, the LOD (belt_items.gd's truth log parts).
var last_us := PackedInt64Array([0, 0, 0, 0])
var _tf0 := 0
var _tfc := 0
var _tf1 := 0
var _tnat0 := 0
var _task := -1
var _task_cpp := false
var _pending := false
var _presented_at_begin := false
var _truth_rects: Variant = null
var _pend_changed: Array = []
var _pend_camera: Camera3D = null
var _pend_gpu := false
var _pend_gpu_prep: Dictionary = {}
var _pend_gpu_ok := false
var _pend_tick := -1.0
var _pend_sq := Vector3(0.0, 0.0, -1.0)
var _pipe_task := -1
var _pipe_task_cpp := false
var _pipe_in_flight := false
var _pipe_task_ok := false
var _pipe_task_prep: Dictionary = {}
var _pipe_task_cam: Camera3D = null
var _pipe_task_t := -1.0
var _pipe_task_sq := Vector3(0.0, 0.0, -1.0)
var _pipe_task_seq := 0
var _pipe_begin_seq := 0
var _pipe_queued := false
var _pipe_queued_ok := false
var _pipe_queued_prep: Dictionary = {}
var _pipe_queued_cam: Camera3D = null
var _pipe_queued_tick := -1.0
var _pipe_queued_sq := Vector3(0.0, 0.0, -1.0)
var _late_n := 0  # (round 17) frame_end()s that found the pool frame still running (nothing waited, last buffers kept)
var _late_run := 0
var _late_run_max := 0
var _begin_skips := 0  # frame_begin()s skipped as the last pool frame still ran
var _task_t0 := 0  # usec the pool frame was added
var _task_start_max := 0  # longest wait for a pool thread to start it (usec)


## (frame's first half) Capture, clamp, view; NAN: nothing more to do this frame (no native, or the gpu path drew).
func _frame_pre(line_ids: PackedInt64Array, drawn_tick: float, view: Vector4) -> float:
	if native == null or _engine == null:
		return NAN
	_tf0 = Time.get_ticks_usec()
	if playback:
		native.call("set_playback_reached", playback_reached)
		var ps: Dictionary = native.call("playback_stats")
		if int(ps["frames"]) > 0 and int(ps["frames"]) % PLAYBACK_LOG_EVERY == 0:
			print("[playback] %s" % ps)
	if _first_queued and not _first_done:
		# (the worker's first capture runs: no frame, no capture, nothing on the tables' lock from the main thread)
		if bool(_engine.call("busy")):
			_pt("first_wait", _tf0)
			return NAN
		_first_done = true
	if first_capture_worker and async_skip and not _first_queued and _engine.has_method("observe_wire_async") 			and int(native.call("captured_tick")) <= -1000000000 and not bool(_engine.call("busy")):
		# (the tables are empty: the worker's job steps nothing and captures them, set_capture's hook after it)
		_first_queued = true
		var cur_tick := int(_engine.call("tick_done")) if lockfree_status and _engine.has_method("tick_done") else int(_engine.call("tick"))
		_engine.call("observe_wire_async", [], maxi(cur_tick, 0))
		_engine.call("kick")
		_pt("first_queue", _tf0)
		return NAN
	if capture_async and async_skip and _engine.has_method("observe_wire_async") and native.has_method("needs_capture") \
			and int(native.call("captured_tick")) > -1000000000:
		if not bool(_engine.call("busy")) and bool(native.call("needs_capture")):
			var cur_tick := int(_engine.call("tick_done")) if lockfree_status and _engine.has_method("tick_done") else int(_engine.call("tick"))
			_engine.call("observe_wire_async", [], maxi(cur_tick, 0))
			_engine.call("kick")
		_tfc = Time.get_ticks_usec()
		Probing.add("v2d_capture_main", _tf0)
		_pt("capture", _tf0)
	else:
		native.call("capture")
		_tfc = Time.get_ticks_usec()
		Probing.add("v2d_capture_main", _tf0)
		_pt("capture", _tf0)
	if async_skip:
		var ct := int(native.call("captured_tick"))
		_frames_n += 1
		if follow_clock and ct > -1000000000:
			var tf := -1.0e18
			if draw_floor and native.has_method("tables_from"):
				var tfi := int(native.call("tables_from"))
				if tfi > -1000000000:
					tf = float(tfi)
			drawn_tick = follow_tick(drawn_tick, float(ct), tf)
		if ct > -1000000000 and drawn_tick > float(ct):
			_clamped_n += 1
			_clamped_ticks += drawn_tick - float(ct)
			drawn_tick = float(ct)
		if log_periodic:
			var now := Time.get_ticks_msec()
			if not _clamp_log_init:
				_clamp_log_init = true
				_clamp_log_msec = now - 20000  # (the first line 10 s in: a short run still has one)
			elif now - _clamp_log_msec >= 30000:
				_emit_stats_log(now, false)
	var tsv := Time.get_ticks_usec()
	_pt("pre_clamp", _tfc)
	last_drawn = drawn_tick
	if square_at_tick.is_valid():
		_sample_square = square_at_tick.call(drawn_tick)
		set_draw_square(_sample_square)
	if cull and view.x > -1.0e5 and native.has_method("set_view"):
		native.call("set_view", view.x - CULL_MARGIN, view.y - CULL_MARGIN, view.z + CULL_MARGIN, view.w + CULL_MARGIN)
	elif native.has_method("clear_view"):
		native.call("clear_view")
	_pt("set_view", tsv)
	var tcb := Time.get_ticks_usec()
	_cards.begin()
	_pt("cards_begin", tcb)
	return drawn_tick


## (--belt-v2-draw-clock=follow) The tick to draw at for the game's drawn clock `target` with the tables captured at `ct`:
## Follow the peak of target - (ct - draw_edge) over FC_WINDOW frames. A late capture can consume half
## the buffer while the clock slows down. Never extrapolate past the captured tables.
## `tables_from` (--belt-v2-draw-floor=tables): the first tick the tables hold; the drawn tick is never before it.
func follow_tick(target: float, ct: float, tables_from := -1.0e18) -> float:
	var pc := _ensure_present_clock()
	if pc != null:
		pc.set("draw_edge", draw_edge)
		pc.set("draw_catchup", draw_catchup)
		pc.set("draw_floor", draw_floor)
		var pt := float(pc.call("follow", target, ct, tables_from))
		_fc_delay = float(pc.call("get_delay")) if pc.has_method("get_delay") else 0.0
		_fc_target = target
		_fc_last = pt
		_fc_ct = ct
		return pt
	if ct < _fc_ct or ct - _fc_ct > 600.0:
		_fc_floor = ct
	_fc_ct = ct
	var lim := maxf(ct - draw_edge, minf(_fc_floor, ct))
	var ceiling := maxf(lim, ct - draw_edge * 0.5)
	var need := target - lim
	var step := maxf(0.0, target - _fc_target)
	_fc_target = target
	if _fc_need.size() != FC_WINDOW:
		_fc_need.resize(FC_WINDOW)
		_fc_need.fill(need)
		_fc_delay = maxf(0.0, need)
		_fc_i = 0
	_fc_need[_fc_i] = need
	_fc_i = (_fc_i + 1) % FC_WINDOW
	var peak := need
	for v: float in _fc_need:
		peak = maxf(peak, v)
	var want := maxf(0.0, peak)
	if absf(want - _fc_delay) > 600.0 or (draw_catchup > 0.0 and _fc_delay - want > draw_catchup):
		_fc_delay = want
	else:
		var rate := clampf(absf(want - _fc_delay) / maxf(1.0, draw_edge), FC_RATE * 0.25, FC_RATE)
		var slew := minf(FC_SLEW, rate * step)
		_fc_delay += clampf(want - _fc_delay, -slew, slew)
	var t := target - _fc_delay
	if t > ceiling:
		t = ceiling
		_fc_delay = target - t
	if t < _fc_last and _fc_last <= ceiling and _fc_last - t < 600.0:
		t = _fc_last
	if tables_from > -1.0e17 and t < tables_from:
		t = minf(tables_from, ct)
	_fc_last = t
	return t


func _emit_stats_log(now: int, force: bool) -> bool:
	var tsl := Time.get_ticks_usec()
	var st: Dictionary = native.call("stats")
	if stats_fast and st.is_empty() and not force:
		_pt("stats_log", tsl)
		return false
	_clamp_log_msec = now
	var l1 := "[belt-v2-draw] frames %d, drawn at the tables' tick (the worker's update not in yet) %d, %.2f ticks each; frame() %.3f ms mean, worst %.2f, over 1 ms %d, waits for the worker's capture %d (%.2f ms mean, worst %.2f; %d in resyncs; capture yields %d, %d of them in resyncs), frames skipped for it %d (longest run %d), items drawn in the last frame %d" % [
		_frames_n, _clamped_n, _clamped_ticks / maxf(1.0, float(_clamped_n)),
		float(st.get("eval_us", 0)) / 1000.0 / maxf(1.0, float(st.get("frames", 0))), float(st.get("frame_max_us", 0)) / 1000.0,
		int(st.get("frames_over_1ms", 0)), int(st.get("lock_waits", 0)),
		float(st.get("lock_wait_us", 0)) / 1000.0 / maxf(1.0, float(st.get("lock_waits", 0))),
		float(st.get("lock_wait_max_us", 0)) / 1000.0, int(st.get("lock_waits_resync", 0)), int(st.get("capture_yields", 0)), int(st.get("capture_yields_resync", 0)),
		int(st.get("frame_skips", 0)), int(st.get("frame_skip_run_max", 0)), int(st.get("items_drawn", 0))]
	var nfr := maxf(1.0, float(st.get("frames", 0)))
	var l2 := "[belt-v2-draw] native frame by phase (ms mean): prep %.3f, evaluate %.3f, join %.3f, consolidate %.3f (%d); records live %d, blocks live %d, evaluated %d; index builds %d (%.3f ms mean, capturing thread)" % [
		float(st.get("phase_prep_us", 0)) / 1000.0 / nfr, float(st.get("phase_eval_us", 0)) / 1000.0 / nfr,
		float(st.get("phase_join_us", 0)) / 1000.0 / nfr, float(st.get("phase_consolidate_us", 0)) / 1000.0 / nfr,
		int(st.get("phase_consolidate_n", 0)), int(st.get("live_items", 0)), int(st.get("live_blocks", 0)), int(st.get("eval_records", 0)),
		int(st.get("index_builds", 0)), float(st.get("index_us", 0)) / 1000.0 / maxf(1.0, float(st.get("index_builds", 0)))]
	if bool(st.get("draw_snap", false)):
		var sp := int(st.get("snap_publishes", 0))
		l2 += "; draw_snap %d (%.3f ms mean)" % [sp, float(st.get("snap_us", 0)) / 1000.0 / maxf(1.0, float(sp))]
	var rz := int(st.get("resync_zombies", 0))
	if rz > 0:
		l2 += "; resync_zombies %d" % rz
	var nf := maxf(1.0, float(_frames_n))
	var l3 := "[belt-v2-draw] main thread a frame (ms mean): native %.3f, uploads %.3f, LOD %.3f, all %.3f; worst %.2f, over 1 ms %d; pool frame late %d (longest run %d), begins skipped %d, its start waited up to %.2f ms" % [
		_t_sum[0] / 1000.0 / nf, _t_sum[1] / 1000.0 / nf, _t_sum[2] / 1000.0 / nf, _t_sum[3] / 1000.0 / nf,
		_t_max / 1000.0, _t_over1, _late_n, _late_run_max, _begin_skips, _task_start_max / 1000.0]
	if stats_fast:
		print("\n".join([l1, l2, l3]))
	else:
		print(l1)
		print(l2)
		print(l3)
	_late_n = 0
	_late_run_max = 0
	_begin_skips = 0
	_task_start_max = 0
	_t_sum = PackedInt64Array([0, 0, 0, 0])
	_t_max = 0
	_t_over1 = 0
	_frames_n = 0
	_clamped_n = 0
	_clamped_ticks = 0.0
	native.call("reset_stats")
	_pt("stats_log", tsl)
	return true


func _record_gpu_us(us: PackedInt64Array) -> void:
	var cap_us := _tfc - _tf0
	var nat_us := int(us[0]) if us.size() > 0 else 0
	var up_us := int(us[1]) if us.size() > 1 else 0
	var lod_us := int(us[2]) if us.size() > 2 else 0
	var all := cap_us + nat_us + up_us + lod_us
	last_us = PackedInt64Array([cap_us, nat_us, up_us, lod_us])
	_t_sum[0] += cap_us + nat_us
	_t_sum[1] += up_us
	_t_sum[2] += lod_us
	_t_sum[3] += all
	_t_max = maxi(_t_max, all)
	_t_over1 += 1 if all > 1000 else 0


func _mark_presented(tick := -1.0, square := Vector3(0.0, 0.0, -1.0)) -> void:
	presented_tick = tick if tick >= 0.0 else last_drawn
	presented_square = square if square.z >= 0.0 or tick >= 0.0 else _sample_square
	_has_drawn = true
	_last_uploaded = true
	if _present_clock != null:
		_present_clock.call("mark_presented", presented_tick)


## `cam`: the camera the frame was staged for, a frame ago with the pipeline, and it may be freed by now (hence untyped).
func _apply_staged_gpu(staged_ok: bool, cam: Variant, prep: Dictionary, wait_us: int, fallback_tick: float, fallback_sq: Vector3) -> bool:
	if not staged_ok or (typeof(cam) == TYPE_OBJECT and not is_instance_valid(cam)):
		if native != null and _v2_gpu != native and native.has_method("gpu_apply_staged"):
			native.call("gpu_apply_staged", _cards, false, 0, 0.0, 0.0)
		_last_uploaded = false
		return false
	var tpo := Time.get_ticks_usec()
	var us: PackedInt64Array = _v2_gpu.call("apply_staged", staged_ok, cam, prep, wait_us)
	_pt("gpu_apply", tpo)
	if bool(_v2_gpu.get("last_skipped")):
		_last_uploaded = false
		return false
	var pt := fallback_tick
	var psq := fallback_sq
	if native != null and _v2_gpu != native and native.has_method("get_presented_tick"):
		var cpt := float(native.call("get_presented_tick"))
		if cpt >= 0.0:
			pt = cpt
			psq = native.call("get_presented_square") as Vector3
	_mark_presented(pt, psq)
	_record_gpu_us(us)
	return true


func _run_gpu_frame(line_ids: PackedInt64Array, t: float, camera: Camera3D) -> bool:
	var tgf := Time.get_ticks_usec()
	var us: PackedInt64Array
	if _v2_gpu != native and native != null and native.has_method("gpu_stage_frame_meta"):
		var prep: Dictionary = _v2_gpu.call("prepare_frame", camera, get_process_delta_time())
		if prep.is_empty():
			_pt("gpu_frame", tgf)
			_last_uploaded = false
			return false
		var t0 := Time.get_ticks_usec()
		var ok := bool(native.call("gpu_stage_frame_meta", line_ids, t, bool(prep["want_mv"]), int(prep["mv_band"]), _sample_square))
		var dt_us := Time.get_ticks_usec() - t0
		if not _apply_staged_gpu(ok, camera, prep, dt_us, t, _sample_square):
			_pt("gpu_frame", tgf)
			return false
		_pt("gpu_frame", tgf)
		return true
	us = _v2_gpu.call("frame", line_ids, t, camera, get_process_delta_time())
	_pt("gpu_frame", tgf)
	if bool(_v2_gpu.get("last_skipped")):
		_last_uploaded = false
		return false
	_mark_presented(last_drawn, _sample_square)
	_record_gpu_us(us)
	return true


func frame(line_ids: PackedInt64Array, drawn_tick: float, camera: Camera3D, view := Vector4(-1.0e6, -1.0e6, 1.0e6, 1.0e6)) -> void:
	_presented_at_begin = false
	_join()
	_pending = false
	_pend_gpu = false
	_reset_pipe_state()
	if native != null and _v2_gpu != native and native.has_method("gpu_clear_staged"):
		native.call("gpu_clear_staged")
	var t := _frame_pre(line_ids, drawn_tick, view)
	if is_nan(t):
		return
	if mode == "gpu" and _v2_gpu != null:
		_run_gpu_frame(line_ids, t, camera)
		return
	_tnat0 = Time.get_ticks_usec()
	var changed: Array = native.call("frame", line_ids, t)
	_tf1 = Time.get_ticks_usec()
	_frame_post(changed, camera)
	_mark_presented()


func _consume_pipe_queued_at_begin(tfb: int) -> void:
	var q_ok := _pipe_queued_ok
	var q_prep := _pipe_queued_prep
	var q_cam := _pipe_queued_cam
	var q_t := _pipe_queued_tick
	var q_sq := _pipe_queued_sq
	_pipe_queued = false
	_pipe_queued_ok = false
	_pipe_queued_prep = {}
	_pipe_queued_cam = null
	_late_run = 0
	var tfl := Time.get_ticks_usec()
	_presented_at_begin = _apply_staged_gpu(q_ok, q_cam, q_prep, 0, q_t, q_sq)
	if _presented_at_begin and _truth_rects != null:
		truth_points(_truth_rects)
		_truth_rects = null
	Probing.add("v2d_finish_late", tfl)
	_pt("finish_late", tfl)
	_pt("begin_consume_queued", tfb)


## (--belt-v2-frame-thread / --belt-v2-gpu-thread) First half of frame() now and native frame/gpu_frame on a pool thread; frame_end() finishes.
func frame_begin(line_ids: PackedInt64Array, drawn_tick: float, camera: Camera3D, view := Vector4(-1.0e6, -1.0e6, 1.0e6, 1.0e6)) -> void:
	var tfb := Time.get_ticks_usec()
	_presented_at_begin = false
	if _use_gpu_pipe_1():
		_pipe_begin_seq += 1
		if _pipe_in_flight:
			var pipe_done := bool(native.call("gpu_worker_ready")) if _pipe_task_cpp else (_pipe_task < 0 or WorkerThreadPool.is_task_completed(_pipe_task))
			if not pipe_done:
				_begin_skips += 1
				_pt("begin_skip", tfb)
				_pt("begin_total", tfb)
				return
			if _pipe_queued:
				# Headless or skipped frame_end(): consume the staged frame before promoting the completed worker task.
				_consume_pipe_queued_at_begin(tfb)
			if _pipe_task_cpp:
				native.call("gpu_worker_wait")
				_pipe_task_cpp = false
			elif _pipe_task >= 0:
				WorkerThreadPool.wait_for_task_completion(_pipe_task)
				_pipe_task = -1
			_pipe_in_flight = false
			_pipe_queued = true
			_pipe_queued_ok = _pipe_task_ok
			_pipe_queued_prep = _pipe_task_prep
			_pipe_queued_cam = _pipe_task_cam
			_pipe_queued_tick = _pipe_task_t
			_pipe_queued_sq = _pipe_task_sq
			_pipe_task_prep = {}
			_pipe_task_cam = null
			_pipe_task_ok = false
		elif _pipe_queued:
			_consume_pipe_queued_at_begin(tfb)
		var t_p1 := _frame_pre(line_ids, drawn_tick, view)
		if is_nan(t_p1):
			_pt("begin_total", tfb)
			return
		var tprep1 := Time.get_ticks_usec()
		var prep1: Dictionary = _v2_gpu.call("prepare_frame", camera, get_process_delta_time())
		_pt("gpu_prep", tprep1)
		if prep1.is_empty():
			_pt("begin_total", tfb)
			return
		_pipe_task_cam = camera
		_pipe_task_prep = prep1
		_pipe_task_t = t_p1
		_pipe_task_sq = _sample_square
		_pipe_task_ok = false
		_pipe_task_seq = _pipe_begin_seq
		_pipe_in_flight = true
		_task_t0 = Time.get_ticks_usec()
		var tat1 := Time.get_ticks_usec()
		if _use_cpp_gpu_worker():
			_pipe_task_cpp = true
			_pipe_task_ok = bool(native.call("gpu_worker_submit", line_ids, t_p1, bool(prep1["want_mv"]), int(prep1["mv_band"]), _sample_square))
		else:
			_pipe_task_cpp = false
			_pipe_task = Workers.add_frame(
				_pipe_run_gpu.bind(line_ids, t_p1, bool(prep1["want_mv"]), int(prep1["mv_band"]), _sample_square),
				frame_nowait, "belt v2 gpu pipe")
		_pt("add_task", tat1)
		_pt("begin_total", tfb)
		return
	if frame_nowait and _pending:
		var task_done := bool(native.call("gpu_worker_ready")) if _task_cpp else (_task < 0 or WorkerThreadPool.is_task_completed(_task))
		if not task_done:
			_begin_skips += 1  # (the last one still running: no new frame, frame_end() uploads it once done)
			_pt("begin_skip", tfb)
			_pt("begin_total", tfb)
			return
		var tfl := Time.get_ticks_usec()
		_presented_at_begin = _finish()
		# The next worker mutates the point tables. Snapshot the visible sample
		# first, but only when a truth recorder has requested points.
		if _presented_at_begin and _truth_rects != null:
			truth_points(_truth_rects)
			_truth_rects = null
		Probing.add("v2d_finish_late", tfl)
		_pt("finish_late", tfl)
	var tj0 := Time.get_ticks_usec()
	_join()
	Probing.add("v2d_join", tj0)
	_pt("join", tj0)
	_pending = false
	_pend_gpu = false
	var t := _frame_pre(line_ids, drawn_tick, view)
	if is_nan(t):
		_pt("begin_total", tfb)
		return
	if mode == "gpu" and _v2_gpu != null:
		if not frame_thread:
			_run_gpu_frame(line_ids, t, camera)
			_pt("begin_total", tfb)
			return
		var tprep := Time.get_ticks_usec()
		var prep: Dictionary = _v2_gpu.call("prepare_frame", camera, get_process_delta_time())
		_pt("gpu_prep", tprep)
		if prep.is_empty():
			_pt("begin_total", tfb)
			return
		_pend_camera = camera
		_pend_gpu = true
		_pend_gpu_prep = prep
		_pend_gpu_ok = false
		_pend_tick = t
		_pend_sq = _sample_square
		_pending = true
		_last_uploaded = false
		_task_t0 = Time.get_ticks_usec()
		var tat := Time.get_ticks_usec()
		if _use_cpp_gpu_worker():
			_task_cpp = true
			_pend_gpu_ok = bool(native.call("gpu_worker_submit", line_ids, t, bool(prep["want_mv"]), int(prep["mv_band"]), _sample_square))
		else:
			_task_cpp = false
			_task = Workers.add_frame(
				_frame_run_gpu.bind(line_ids, t, bool(prep["want_mv"]), int(prep["mv_band"]), _sample_square),
				frame_nowait, "belt v2 gpu frame")
		_pt("add_task", tat)
		_pt("begin_total", tfb)
		return
	_pend_camera = camera
	_pend_changed = []
	_pending = true
	_last_uploaded = false
	_task_t0 = Time.get_ticks_usec()
	var tat := Time.get_ticks_usec()
	_task = Workers.add_frame(_frame_run.bind(line_ids, t), frame_nowait, "belt v2 frame")
	_pt("add_task", tat)
	_pt("begin_total", tfb)


func _frame_run(line_ids: PackedInt64Array, t: float) -> void:
	var w := Time.get_ticks_usec() - _task_t0
	if w > _task_start_max:
		_task_start_max = w
	_pend_changed = native.call("frame", line_ids, t)


func _frame_run_gpu(line_ids: PackedInt64Array, t: float, want_mv: bool, mv_band: int, req_sq := Vector3(0.0, 0.0, -1.0)) -> void:
	var w := Time.get_ticks_usec() - _task_t0
	if w > _task_start_max:
		_task_start_max = w
	if native.has_method("gpu_stage_frame_meta"):
		_pend_gpu_ok = bool(native.call("gpu_stage_frame_meta", line_ids, t, want_mv, mv_band, req_sq))
	else:
		_pend_gpu_ok = bool(native.call("gpu_stage_frame", line_ids, t, want_mv, mv_band))


func _pipe_run_gpu(line_ids: PackedInt64Array, t: float, want_mv: bool, mv_band: int, req_sq := Vector3(0.0, 0.0, -1.0)) -> void:
	var w := Time.get_ticks_usec() - _task_t0
	if w > _task_start_max:
		_task_start_max = w
	_pipe_task_ok = bool(native.call("gpu_stage_frame_meta", line_ids, t, want_mv, mv_band, req_sq))


## Report one presentation per display frame, including a late upload at frame_begin.
func frame_end() -> bool:
	var tfe := Time.get_ticks_usec()
	var r := _frame_end()
	_pt("end_total", tfe)
	return r


func _frame_end() -> bool:
	if _use_gpu_pipe_1():
		if _presented_at_begin:
			_presented_at_begin = false
			_late_run = 0
			return true
		if _pipe_queued:
			var q_ok := _pipe_queued_ok
			var q_prep := _pipe_queued_prep
			var q_cam := _pipe_queued_cam
			var q_t := _pipe_queued_tick
			var q_sq := _pipe_queued_sq
			_pipe_queued = false
			_pipe_queued_ok = false
			_pipe_queued_prep = {}
			_pipe_queued_cam = null
			_late_run = 0
			return _apply_staged_gpu(q_ok, q_cam, q_prep, 0, q_t, q_sq)
		if _pipe_in_flight and _pipe_task_seq < _pipe_begin_seq:
			var pipe_done := bool(native.call("gpu_worker_ready")) if _pipe_task_cpp else (_pipe_task < 0 or WorkerThreadPool.is_task_completed(_pipe_task))
			if not pipe_done:
				_late_n += 1
				_late_run += 1
				_late_run_max = maxi(_late_run_max, _late_run)
				_last_uploaded = false
				return false
			var tw1 := Time.get_ticks_usec()
			if _pipe_task_cpp:
				native.call("gpu_worker_wait")
				_pipe_task_cpp = false
			elif _pipe_task >= 0:
				WorkerThreadPool.wait_for_task_completion(_pipe_task)
				_pipe_task = -1
			_pipe_in_flight = false
			_late_run = 0
			var ok1 := _pipe_task_ok
			var prep1 := _pipe_task_prep
			var cam1 := _pipe_task_cam
			var t1 := _pipe_task_t
			var sq1 := _pipe_task_sq
			_pipe_task_ok = false
			_pipe_task_prep = {}
			_pipe_task_cam = null
			return _apply_staged_gpu(ok1, cam1, prep1, Time.get_ticks_usec() - tw1, t1, sq1)
		return false
	if _presented_at_begin:
		# Keep the newly staged job for the next display. Uploading both now
		# would erase a whole step of motion before the renderer sees it.
		_presented_at_begin = false
		_late_run = 0
		return true
	if not _pending:
		return false
	if frame_nowait:
		var task_done := bool(native.call("gpu_worker_ready")) if _task_cpp else (_task < 0 or WorkerThreadPool.is_task_completed(_task))
		if not task_done:
			_late_n += 1
			_late_run += 1
			_late_run_max = maxi(_late_run_max, _late_run)
			_last_uploaded = false
			return false
	_late_run = 0
	return _finish()


func _finish() -> bool:
	var tw := Time.get_ticks_usec()
	_join()
	_pt("finish_join", tw)
	_pending = false
	_tnat0 = tw  # (last_us[1]: the main thread's wait for it, not the pool thread's time)
	_tf1 = Time.get_ticks_usec()
	if _pend_gpu:
		_pend_gpu = false
		var staged_ok := _pend_gpu_ok
		var prep := _pend_gpu_prep
		var cam := _pend_camera
		var pt_tick := _pend_tick
		var pt_sq := _pend_sq
		_pend_gpu_ok = false
		_pend_gpu_prep = {}
		_pend_camera = null
		if _v2_gpu == native:
			if not staged_ok:
				_last_uploaded = false
				return false
			var tpo := Time.get_ticks_usec()
			var us: PackedInt64Array = _v2_gpu.call("apply_staged", staged_ok, cam, prep, _tf1 - _tnat0)
			_pt("gpu_apply", tpo)
			if bool(_v2_gpu.get("last_skipped")):
				_last_uploaded = false
				return false
			_mark_presented()
			_record_gpu_us(us)
			return true
		return _apply_staged_gpu(staged_ok, cam, prep, _tf1 - _tnat0, pt_tick, pt_sq)
	var tpo := Time.get_ticks_usec()
	_frame_post(_pend_changed, _pend_camera)
	_pt("post", tpo)
	_pend_changed = []
	_mark_presented()
	return true


func _join() -> void:
	if _task >= 0:
		WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1
	if _task_cpp and native != null and native.has_method("gpu_worker_wait"):
		native.call("gpu_worker_wait")
	_task_cpp = false
	if _pipe_task >= 0:
		WorkerThreadPool.wait_for_task_completion(_pipe_task)
		_pipe_task = -1
		_pipe_in_flight = false
	if _pipe_task_cpp:
		if native != null and native.has_method("gpu_worker_wait"):
			native.call("gpu_worker_wait")
		_pipe_task_cpp = false
		_pipe_in_flight = false


func _frame_post(changed: Array, camera: Camera3D) -> void:
	var tp0 := Time.get_ticks_usec()
	var res: Array = native.call("post_frame_cpu", changed, _cards, aabb_hold, skip_same, upload_every, post_budget_us)
	var t_kind := int(res[0])
	var t_put := int(res[1])
	var deferred := int(res[2])
	if int(res[3]) != 0:
		_bounds = res[4] as AABB
	if Probing.on:
		Probing.add("v2d_post_kinds", tp0)
		Probing.prof["v2d_kind_info"] = int(Probing.prof.get("v2d_kind_info", 0)) + t_kind
		Probing.prof["v2d_put_mv"] = int(Probing.prof.get("v2d_put_mv", 0)) + t_put
		parts["kind_info"] = int(parts.get("kind_info", 0)) + t_kind
		parts["put_mv"] = int(parts.get("put_mv", 0)) + t_put
		Probing.prof["v2d_deferred_kinds"] = int(Probing.prof.get("v2d_deferred_kinds", 0)) + deferred * 1000
	var tf2 := Time.get_ticks_usec()
	_lod_timer += get_process_delta_time()
	if camera != null and is_instance_valid(camera) and _lod_timer >= LOD_EVERY:
		_lod_timer = 0.0
		var vp := camera.get_viewport()
		var vp_h := vp.get_visible_rect().size.y if vp != null else 1080.0
		var tl0 := Time.get_ticks_usec()
		_cards.update_distance_lod(camera, vp_h, _bounds, camera.global_position, false)
		Probing.add("v2d_lod", tl0)
		_pt("lod", tl0)
	var tf3 := Time.get_ticks_usec()
	# (main thread only: with --belt-v2-frame-thread the native part is the wait for the pool thread)
	var all := (_tfc - _tf0) + (_tf1 - _tnat0) + (tf3 - _tf1)
	last_us = PackedInt64Array([_tfc - _tf0, _tf1 - _tnat0, tf2 - _tf1, tf3 - tf2])
	_t_sum[0] += (_tfc - _tf0) + (_tf1 - _tnat0)
	_t_sum[1] += tf2 - _tf1
	_t_sum[2] += tf3 - tf2
	_t_sum[3] += all
	_t_max = maxi(_t_max, all)
	_t_over1 += 1 if all > 1000 else 0


## [[item kind key, PackedInt32Array x, z in 1/256 tile], ...] of the presented frame, inside `rects` (belt_truth_log.gd).
func truth_points(rects: PackedFloat32Array) -> Array:
	_truth_rects = rects
	if native == null:
		return []
	if mode == "gpu" and _v2_gpu != null and _v2_gpu != native and native.has_method("get_presented_tick"):
		var pt := float(native.call("get_presented_tick"))
		if pt < 0.0:
			return []
		var res_shadow: Array = native.call("truth_points", rects)
		_last_truth = res_shadow
		truth_tick = pt
		return res_shadow
	if not _last_uploaded or (_task >= 0 and not WorkerThreadPool.is_task_completed(_task)) or (_task_cpp and native.has_method("gpu_worker_ready") and not bool(native.call("gpu_worker_ready"))):
		return _last_truth
	_join()
	var res: Array = native.call("truth_points", rects)
	_last_truth = res
	truth_tick = presented_tick
	return res


## Whether a kind key's MultiMesh is shown (its model read: ItemCards hides it until then).
func kind_shown(key: int) -> bool:
	var mmi: Variant = _cards._kinds.get(key)
	return mmi == null or (mmi as Node3D).visible


func item_name(key: int) -> String:
	if protos != null and protos.has_method(&"item_name"):
		var s: String = protos.call(&"item_name", ItemCards.item_of(key))
		if s != "":
			return s
	return str(ItemCards.item_of(key))


## Visible item instance count rendered by v2's cards (CPU or GPU).
func item_count() -> int:
	return _cards.visible_item_count() if _cards != null else 0


func captured_tick() -> int:
	if native == null or not native.has_method("captured_tick"):
		return -1000000000
	return int(native.call("captured_tick"))


func set_draw_square(sq: Vector3) -> void:
	if native == null:
		return
	if sq.z >= 0.0 and native.has_method("set_draw_square"):
		native.call("set_draw_square", sq.x, sq.y, sq.z)
	elif native.has_method("clear_draw_square"):
		native.call("clear_draw_square")


func clear_draw_square() -> void:
	if native != null and native.has_method("clear_draw_square"):
		native.call("clear_draw_square")


func set_seam_hold_state(outer_sq: Vector3, ready_chunks: PackedInt32Array) -> void:
	if native != null and native.has_method("set_seam_hold_state"):
		native.call("set_seam_hold_state", outer_sq, ready_chunks)


func clear_seam_hold_state() -> void:
	if native != null and native.has_method("clear_seam_hold_state"):
		native.call("clear_seam_hold_state")


## Where item `uid` is drawn at `tick` (or presented_tick when tick < 0), or null if absent / underground.
func item_position(uid: int, tick := -1.0) -> Variant:
	if native == null or not native.has_method("item_position"):
		return null
	if tick < 0.0 and (not _has_drawn or presented_tick < 0.0):
		return null
	var t := tick if tick >= 0.0 else presented_tick
	if t < 0.0:
		return null
	return native.call("item_position", uid, t)
