extends RefCounted
## --belt-truth-log=<file> (tools/belt_truth.py, testing only): what the client draws of belt items, every frame,
## from the last layer before the GPU, against which the tool measures the game's own items.
##
## The records and lattice pages, the paths and the lattice mask that belt_items.gd uploads to the GPU are handed
## to an evaluator of its own (a second belt_mv.gd, the shader's twin, C++ BeltMvNative where the library is
## loaded) as they are uploaded; each frame it places every slot of every kind (all distance bands) on the drawn
## clock the shaders get that frame, as belt_path.gdshaderinc would. A line a frame:
##   {"f": frame, "ms": msec, "t": drawn tick (absolute), "c": clock as the shaders get it, "st": the frame's game ticks, "vr": [x0, z0, x1, z1]
##    the shaders' item view rect, "k": [[item name, path (0 records, 1 lattice), kind shown (0 its model still
##    loading), [x, z, ...] in 1/256 tile], ...]}
## Only slots the shader shows (not hidden, not masked, not handed over, not under the ground) inside the
## --belt-truth-rect rectangles (Factorio x0,y0,x1,y1;... with a 1-tile margin; none = everything) are written.
## Each job applied also writes the simulation's rewrites of lane item lists (BeltSimNative.take_rewrites):
##   {"rw": [tick, key, cause, result, n before, n after, (uid, place) before..., (uid, place) after..., ...]}
## and the frame it was applied in.
##
## --belt-truth-cmd=<file>: a file the tool appends commands to, read every few frames:
##   shot	<png>            the window as it is now
##   burst	<dir>	<n>        the next n frames, one png each
##   switch	<name>=<value>   a live switch, as the debug menu sets it (BeltTruthLog.switch_hook)
##   log	on|off             frames written or not (with a command file the log starts off; rewrites too)
##   rects	<x0,y0,x1,y1;...>  the rectangles written from now on
##   ready                    a line saying whether the view has loaded (BeltTruthLog.ready_hook; the tool's wait)
##   zdrop	<item>	<x>	<y>      a Z drop of the item at that place (Factorio tiles) through the client's own Z
##                            path (BeltTruthLog.drop_hook: player_input.gd _truth_drop; tools/belt_truth.py's zdrop-loop)
##   fpick	on|off             F held or let go through the client's own F path (BeltTruthLog.pick_hook: player_input.gd
##                            _truth_pick; tools/belt_truth.py's station F, v2-own-actions)
##   newlog	<path>            the draw log goes on in another file (the frame count and the rewrites' side file start again),
##                            as a fresh client's would (--session shared: each replay pass its own log)
##   quiet	<ms>              a line {"quiet": [frames, frames slower than <ms>, slowest ms]} over the last 120 frames, whether the
##                            log is on or not (tools/belt_truth.py --session shared: a switch flip or a teleport must not
##                            leave its stutter in the window measured next)
##   rejoin                   leave the server and join it again in this process (Bridge.rejoin): a switch that changes the hello
##   restart	[<sends path>]   (a fixture's replay) the recording again from its first frame in this client (Bridge.replay_restart); the
##                            commands waiting for a tick (`at`) wait for the new world (reset()) before they count
##   at	<tick>	<command...>     one of the above on the first frame drawn at or past that game tick (a fixture's
##                            replay, tools/belt_truth.py --fixture: toggles and screenshots on the same ticks each run)

const Workers := preload("res://scripts/world/workers.gd")
const BeltMv := preload("res://scripts/world/belt_mv.gd")
const BeltBlur := preload("res://scripts/world/belt_blur.gd")
const ItemCards := preload("res://scripts/world/item_cards.gd")
const Probing := preload("res://scripts/debug/probing.gd")
const BeltVerifyStats := preload("res://scripts/world/belt_verify_stats.gd")
const RenderStats := preload("res://scripts/debug/render_stats.gd")

const STRIDE := 16
## The Lines engine's rewrite causes (10 + the wire's outcome, lines_v2_wire.h; belt_truth_compare.py CAUSES): the
## readout names `v2.<name>`. 21 (a piece set, EV_PIECE_SET) is the plan's `v2-piece`, no outcome number of its own yet.
const V2_CAUSES := {11: "port", 12: "shift", 13: "whole", 17: "fate", 18: "hold", 19: "relabel", 20: "back", 21: "piece"}
const CMD_EVERY := 6  # frames between reads of the command file

## Set by whoever can turn a live switch by name (debug menu): (name: String, value: String) -> String (what it did).
static var switch_hook := Callable()
## `ready`: a line {"ready": {...}, "f": frame} from belt_items.gd's _truth_ready (the tool's world-loaded wait).
static var ready_hook := Callable()
## `restart`: (sends path: String) -> bool, Bridge.replay_restart (set by belt_items.gd).
static var restart_hook := Callable()
## `rejoin`: () -> bool, Bridge.rejoin (set by belt_items.gd).
static var rejoin_hook := Callable()
## `zdrop`: (item: String, x: float, y: float) -> String, player_input.gd's _truth_drop (the key's Z path).
static var drop_hook := Callable()
## `fpick`: (on: bool) -> String, player_input.gd's _truth_pick (F held as the key holds it).
static var pick_hook := Callable()
## (v2-own-actions) The client's game clock this frame (belt_items.gd's GameClock tick: the game's tick now as the client
## runs it on from the messages), written as "g": how late a drawn change is against the game, not against the drawn tick.
static var live_tick := -1.0

var mv: BeltMv
var _f: FileAccess
## (round 14) v2's rewrites as raw int64 beside the log (`<log>.rw.bin`); the log's line names [offset, count]
var _rwf: FileAccess
var _rw_path := ""
var _rw_off := 0
var _rects: Array[Rect2] = []
var _rec := {}  # kind key -> instances drawn (the MultiMesh's visible count: slots past it are stale)
var _lat := {}
var _frame := 0
var _cmd_path := ""
var _cmd_pos := 0
var _burst_dir := ""
var _burst_left := 0
var _burst_no := 0
var _burst_crop := Rect2i()  # the part of the window a burst saves (none: all of it)
var _names := {}  # kind key -> item name
var _on := true
var _due: Array = []  # [[tick, words]] (at), by tick
## False from a `restart` until the new world's reset(): the old world's drawn tick would fire every `at` at once.
var _armed := true
var _path := ""
## The wall time (usec) of each of the last QUIET_FRAMES frames' starts, a ring (`quiet`).
const QUIET_FRAMES := 120
var _quiet_ring := PackedInt64Array()
var _quiet_at := 0
## (belt_items.gd) When its _process started this frame.
var process_start_usec := 0
## (belt_items.gd, v2 only) The wall msec at the end of the belt _process, taken before v2's frame is finished at frame_pre_draw: "ms" is
## stamped there as v1's is (a start-to-start cadence), not after every script and the renderer wait of the whole frame
## (`--belt-truth-stamp=draw` = before: that jitter counted as slow frames, 0.7-1.2% v2 vs 0.4-0.6% v1 at an even 16.7 ms cadence).
var stamp_msec := -1
static var stamp_process := "--belt-truth-stamp=draw" not in OS.get_cmdline_user_args()
## (v2-bus-frozen) --belt-truth-v2-tick=clock|drawn (testing, v2 only; default clock = as before): `drawn` stamps a v2 frame's
## `t` with the tick v2 presented and keeps the game's drawn clock in `tc`, so a replay scores the
## picture against the game at the tick it shows. Not for live runs while v2 lags: the game's truth is recorded for the
## measured window only, so frames stamped 20 s back find nothing to compare. `t2` (every v2 frame) holds the lag either way.
static var v2_tick_drawn := "--belt-truth-v2-tick=drawn" in (OS.get_cmdline_args() + OS.get_cmdline_user_args())
## The frame's game time in ticks as the drawn clock was given it (delta x the clock's rate; a replay's recorded delta): "st".
var frame_step := 0.0
var _rect_floats := PackedFloat32Array()  # (the rectangles for BeltMvNative.drawn_points)
## --belt-truth-log-items=off (tools/belt_truth.py --client-log frames): each frame's number, wall time and drawn tick
## only, without item positions or simulation rewrites.
var items_on := true
## --belt-truth-shots-async=off: screenshots saved on the main thread, as before.
var shots_async := true
## (lt-frame-gate) --belt-truth-shots-gpu-async=off: a screenshot read back with Viewport.get_image(), which makes the
## main thread wait for the render thread and the GPU to finish (a 30-45 ms frame at every shot on the laptop, about
## 0.45% of the gate's frames); on (default) the window's texture is copied by RenderingDevice.texture_get_data_async on
## the render thread and the PNG made and written on a worker when the copy arrives, no frame waits.
var shots_gpu_async := true
## (Belt v2, PROGRESS.md#belt-v2-draw) The Lines engine's drawing (belt_lines_draw.gd), set by whoever draws lines on
## v2: each frame its instances as placed in the MultiMesh buffers the shaders get (its CPU path: an instance is where
## its item is drawn), inside the rectangles, go into the same "k" list (path 0, as simulated items), and "v2" says how
## many of the frame's points are v2's. Unset (v1 only): the frame lines as before.
var v2_draw: Object = null
var v2_adapter: RefCounted = null  # (v2-bus-frozen) the adapter, for the t2 entry's newest update and held count
var coverage_hook := Callable()
## belt_items.gd's timed parts (µs) since the last line, written as `p` (which part made a slow frame).
var parts := {}


func part(key: String, usec: int) -> void:
	parts[key] = int(parts.get(key, 0)) + usec


func _set_rects(rects: String) -> void:
	_rect_floats = PackedFloat32Array()
	_rects.clear()
	for part in rects.split(";", false):
		var v := part.split_floats(",")
		if v.size() == 4:
			_rects.append(Rect2(minf(v[0], v[2]) - 1.0, minf(v[1], v[3]) - 1.0, absf(v[2] - v[0]) + 2.0, absf(v[3] - v[1]) + 2.0))
	for r in _rects:
		_rect_floats.append_array(PackedFloat32Array([r.position.x, r.position.y, r.end.x, r.end.y]))


func _init(path: String, rects: String, cmd: String) -> void:
	if timing:
		_pre_cb = _on_frame_pre_draw
		_post_cb = _on_frame_post_draw
		RenderingServer.frame_pre_draw.connect(_pre_cb)
		RenderingServer.frame_post_draw.connect(_post_cb)
	if timing or frame_stamp_start:
		var tree := Engine.get_main_loop() as SceneTree
		if tree != null:
			_pf_cb = _on_process_frame
			tree.process_frame.connect(_pf_cb)
	mv = BeltMv.new()
	mv.band_cap = 2
	_f = FileAccess.open(path, FileAccess.WRITE)
	_path = path
	_rw_path = path + ".rw.bin"
	_cmd_path = cmd
	_on = cmd == ""
	_set_rects(rects)
	if _f != null:
		_f.store_line(JSON.stringify({"hello": 1, "native": mv.has_native(), "rects": rects}))


static func from_args(args: PackedStringArray) -> RefCounted:
	var path := ""
	var rects := ""
	var cmd := ""
	for a in args:
		if a.begins_with("--belt-truth-log="):
			path = a.substr(17)
		elif a.begins_with("--belt-truth-rect="):
			rects = a.substr(18)
		elif a.begins_with("--belt-truth-cmd="):
			cmd = a.substr(17)
	if path == "":
		return null
	var log: RefCounted = new(path, rects, cmd)
	log.set("items_on", not args.has("--belt-truth-log-items=off"))
	log.set("shots_async", not args.has("--belt-truth-shots-async=off"))
	log.set("shots_gpu_async", not args.has("--belt-truth-shots-gpu-async=off"))
	log.set("cmd_thread", not args.has("--belt-truth-cmd-thread=off"))
	return log


# --- the uploads, as belt_items.gd makes them --------------------------------------------------------

func rec_pages(p: Dictionary) -> void:
	mv.update_rec_pages(p)


func lat_pages(p: Dictionary) -> void:
	mv.update_lat_pages(p)


func paths(img: Image) -> void:
	mv.update_paths(img)


func mask(tiles: Array, on: bool) -> void:
	mv.update_mask(tiles, on)


func mask_on(on: bool) -> void:
	mv.set_mask_on(on)


func rec_kind(key: int, base: int, n: int, cap: int) -> void:
	_rec[key] = n
	mv.set_rec_kind(key, base, n, cap)


func lat_kind(key: int, base: int, n: int, cap: int) -> void:
	_lat[key] = n * 2  # (two instances a slot: the slot and its pre-roll copy, belt_mv.gd)
	mv.set_lat_kind(key, base, n, cap)


func reset() -> void:
	mv.reset()
	_rec.clear()
	_lat.clear()
	_armed = true
	if _f != null:
		_f.store_line(JSON.stringify({"reset": _frame}))


## A job applied: the simulation's lane rewrites since the last (native simulation only).
func applied(sim: Object, tick: float) -> void:
	# Frame timing does not need lane snapshots. The verify HUD can still
	# consume correction counts without writing the raw items to disk.
	if not items_on and not BeltVerifyStats.on:
		return
	if _f == null or sim == null or not sim.has_method(&"take_rewrites"):
		return
	if not bool(sim.call("get_rewrite_log_on")):
		sim.call("set_rewrite_log_on", true)
		return
	var rw: PackedInt64Array = sim.call("take_rewrites")
	if items_on and rw.size() > 0 and _on:
		# (round 14) the numbers go raw to the side file: the bus's scoped replays log up to 83,000 a frame, and
		# Array() + JSON.stringify of them took ~3 ms of the very frame the log measures (belt_truth_compare reads both)
		if _rwf == null:
			_rwf = FileAccess.open(_rw_path, FileAccess.WRITE)
		if _rwf != null:
			_rwf.store_buffer(rw.to_byte_array())
			_f.store_line('{"f": %d, "rwb": [%d, %d], "t": %s}' % [_frame, _rw_off, rw.size(), JSON.stringify(tick)])
			_rw_off += rw.size()
	if sim.get_class() == "BeltLinesNative" and BeltVerifyStats.on:
		applied_v2(rw)  # (only the readout uses the counts)


## (belt v2, M2 plan 2.8 / P5) Rewrite entries of the Lines engine's corrections, flat as parse_rewrites reads them
## ([tick, lane key, cause, result, nb, na, (uid, pos) x nb, (uid, pos) x na]), counted by cause for the readout
## (`v2.fate`, `v2.hold`, `v2.back`, `v2.relabel`, `v2.piece`, `v2.port`, `v2.shift`, `v2.whole`; BeltVerifyStats) whether
## while the truth log runs. Called from applied() for a BeltLinesNative; returns the counts by cause.
static func applied_v2(rw: PackedInt64Array) -> Dictionary:
	var by := {}
	var i := 0
	while i + 5 < rw.size():
		var cause := int(rw[i + 2])
		by[cause] = int(by.get(cause, 0)) + 1
		i += 6 + 2 * int(rw[i + 4]) + 2 * int(rw[i + 5])
	if BeltVerifyStats.on:
		for cause: int in by:
			BeltVerifyStats.add("v2." + V2_CAUSES.get(cause, "cause%d" % cause), float(by[cause]))
	return by


# --- every frame ---------------------------------------------------------------------------------------

func frame(drawn: float, clock: float, vrect: Vector4, aabb: AABB, cards: Node, lat_cards: Node) -> void:
	_frame += 1
	if _cmd_path != "":
		if _quiet_ring.is_empty():
			_quiet_ring.resize(QUIET_FRAMES)
		_quiet_ring[_quiet_at % QUIET_FRAMES] = Time.get_ticks_usec()
		_quiet_at += 1
	if _f == null:
		return
	if _cmd_path != "" and _frame % CMD_EVERY == 0:
		var t_cmd := Time.get_ticks_usec()
		if cmd_thread:
			_read_cmds_async()
		else:
			_read_cmds()
		if timing:
			part("truth_cmds", Time.get_ticks_usec() - t_cmd)
	while _armed and not _due.is_empty() and drawn >= float(_due[0][0]):
		var due_words: PackedStringArray = _due.pop_front()[1]
		_run_cmd(due_words)
	if not _on:
		return
	if not items_on:
		# (--belt-truth-log-items=off) Frame times only: the harness's own cost measured without the item log.
		var sample := {"f": _frame, "ms": _frame_ms() if frame_stamp_start else Time.get_ticks_msec(), "us_t": Time.get_ticks_usec(), "t": drawn, "c": clock, "st": frame_step, "k": []}
		if v2_draw != null:
			sample["presented"] = v2_draw.get("presented_tick")
			sample["surface"] = BeltBlur.belt_surface_time
			var square: Vector3 = v2_draw.get("presented_square")
			sample["square"] = [square.x, square.y, square.z]
		_f.store_line(JSON.stringify(sample))
		return
	var t0 := Time.get_ticks_usec()
	mv.step(clock, vrect, null, null, aabb, true)
	var t1 := Time.get_ticks_usec()
	var kinds: Array = []
	if mv.has_native():
		for pass_lat in [false, true]:
			var keys: Dictionary = _lat if pass_lat else _rec
			var target: Node = lat_cards if pass_lat else cards
			for key: int in keys:
				var npts: PackedInt32Array = mv._native.call("drawn_points", pass_lat, key, int(keys[key]), _rect_floats)
				if not npts.is_empty():
					kinds.append([_name(key, target), 1 if pass_lat else 0, 1 if _shown(target, key) else 0, Array(npts)])
	# "us": [this frame's belt_items._process before the log, the evaluation, the collection] in microseconds
	# (the log's own cost, so a slow frame can be told from one the log made slow).
	var line := {"f": _frame, "ms": _frame_ms(), "us_t": Time.get_ticks_usec(), "t": drawn, "c": clock,
		"vr": [vrect.x, vrect.y, vrect.z, vrect.w], "us": [t0 - process_start_usec, t1 - t0, Time.get_ticks_usec() - t1],
		"fps": Engine.get_frames_per_second(), "st": frame_step, "k": kinds}
	if live_tick >= 0.0:
		line["g"] = live_tick
	if v2_draw != null:
		line["v2"] = _v2_kinds(kinds)
		if coverage_hook.is_valid():
			line["coverage"] = coverage_hook.call(_rects)
		# (v2-bus-frozen) the tick v2 drew this frame at (after its clamps) and the tick its tables were captured at
		var nat2: Object = v2_draw.get("native")
		# [drawn, captured, the engine's tick, the newest update routed, updates held for the worker, jobs pending]
		# A pending job can already have a newer target while truth_points returns the last upload.
		var pt := float(v2_draw.call("get_presented_tick")) if v2_draw.has_method("get_presented_tick") else float(v2_draw.get("presented_tick"))
		var sq: Vector3 = v2_draw.call("get_presented_square") if v2_draw.has_method("get_presented_square") else v2_draw.get("presented_square")
		line["presented"] = pt
		line["square"] = [sq.x, sq.y, sq.z]
		line["requested"] = v2_draw.get("last_drawn")
		line["points_tick"] = v2_draw.get("truth_tick")
		line["surface"] = BeltBlur.belt_surface_time
		var t2 := [pt, int(nat2.call("captured_tick")) if nat2 != null else -1]
		if v2_adapter != null and v2_adapter.get("eng") != null:
			var e2: Object = v2_adapter.get("eng")
			t2.append(int(e2.call("tick_done")) if e2.has_method("tick_done") else -1)
			t2.append(int(v2_adapter.get("newest")))
			t2.append((v2_adapter.get("_held") as Array).size())
			t2.append(int((e2.call("async_stats") as Dictionary).get("pending", -1)) if e2.has_method("async_stats") else -1)
		line["t2"] = t2
		if v2_uids and nat2 != null and v2_adapter != null:
			var cn: Dictionary = v2_adapter.get("counters")
			# [patches, patch fallbacks, whole rebuilds, the adapter's generation (a new one re-attaches the drawing)]
			var c2 := [int(cn.get("patches", 0)), int(cn.get("patch_fallbacks", 0)), int(cn.get("rebuilds", 0)),
					int(v2_adapter.get("generation"))]
			line["c2"] = c2
			var pn := int(c2[0]) + int(c2[2]) + int(c2[3]) * 1000
			if _v2_patches_seen >= 0 and pn != _v2_patches_seen:
				_v2_uid_left = 90
			if _v2_uid_left > 0 and nat2.has_method("stats"):
				var ds: Dictionary = nat2.call("stats")
				# the drawing's [patch rehomes, rehomes skipped, items rehomed, partial resyncs, rewinds, ghost blocks,
				# entries put on no block, ghost lines live]
				line["rh"] = [int(ds.get("patch_rehomes", 0)), int(ds.get("patch_rehome_skips", 0)),
						int(ds.get("patch_rehome_items", 0)), int(ds.get("resyncs_partial", -1)), int(ds.get("rewinds_seen", -1)),
						int(ds.get("patch_ghost_blocks", -1)), int(ds.get("patch_rehome_gone", -1)), int(ds.get("ghost_lines_live", -1))]
			_v2_patches_seen = pn
			if _v2_uid_left > 0:
				_v2_uid_left -= 1
				line["u2"] = _v2_uid_rows(nat2, float(t2[0]))
		var ld := float(t2[0])
		if v2_tick_drawn and is_finite(ld) and ld > 0.0:
			line["tc"] = drawn
			line["t"] = ld
	stamp_msec = -1
	line["fx"] = _frame_fx()
	line["ub"] = ItemCards.upload_bytes  # (round 15) item buffer bytes to the renderer since the last line
	if timing:
		# (round 18, --belt-truth-timing) where a frame's wall time goes: `tp` = [this frame's process start, the last frame's
		# pre_draw and post_draw] in microseconds on one clock; `cpu` = the main thread's CPU microseconds since the last line
		# (a long frame with little CPU was blocked, not working; the OS counts it in 15.6 ms steps)
		line["tp"] = [process_start_usec, _pre_us, _post_us, _pf_us, _end_mark.at if _end_mark != null else 0]
		_rt_mx.lock()
		line["rt"] = [_rt[0], _rt[1]]
		_rt_mx.unlock()
		var cpu_now := Probing.thread_cpu_usec()
		line["cpu"] = cpu_now - _cpu_prev if _cpu_prev >= 0 and cpu_now >= 0 else -1
		_cpu_prev = cpu_now
	ItemCards.upload_bytes = 0
	if not parts.is_empty():
		line["p"] = parts
		parts = {}
	_f.store_line(JSON.stringify(line))
	if _burst_left > 0:
		_burst_left -= 1
		_burst_no += 1
		_shot(_burst_dir.path_join("burst_%04d_f%d.png" % [_burst_no, _frame]), _burst_crop)


## (round 15) The whole frame beside the belts' parts, so a slow frame can be put on the CPU or the GPU: [the last
## frame's process ms (every script), physics ms, the renderer's CPU ms and GPU ms for the main viewport (measured
## from the first frame logged), draw calls, primitives in the frame].
## --belt-truth-gpu: also the renderer's CPU/GPU times (measuring them costs frames: v1 1 -> 3-6% slow on the bus)
static var fx_gpu := "--belt-truth-gpu" in OS.get_cmdline_user_args()
## (v2-rebuild-frame) --belt-truth-v2-uids: every frame's line "c2" has the v2 adapter's [patches, patch fallbacks, whole
## rebuilds, generation]; for 90 frames after any of them changes, "u2" has every v2 item the drawing's GPU tables place
## inside the rectangles as [uid, line, place, x, z, shown] (place -1: drawn between two lines or far apart on one,
## lerped in the world), from BeltLinesDrawNative.gpu_eval_items_at at the drawn tick
static var v2_uids := "--belt-truth-v2-uids" in OS.get_cmdline_user_args()
var _v2_patches_seen := -1
var _v2_uid_left := 0
var _fx_vp := RID()
var _cpu_prev := -1
static var timing := "--belt-truth-timing" in OS.get_cmdline_user_args()
var _pre_us := 0
var _post_us := 0
var _pre_cb := Callable()
var _post_cb := Callable()
## (lt-frame-gate) this frame's start (SceneTree.process_frame, before any _process): `tp`'s 4th entry, so a frame's
## scripts (start to pre_draw) and its draw wait (pre_draw to post_draw) are apart
var _pf_us := 0
var _pf_cb := Callable()


func _on_process_frame() -> void:
	_pf_us = Time.get_ticks_usec()
	if timing:
		_rt_stamp(1)
		if _end_mark == null:
			_end_mark = EndMark.new()
			_end_mark.name = "BeltTruthEndMark"
			(Engine.get_main_loop() as SceneTree).root.add_child.call_deferred(_end_mark)


## (lt-frame-gate) --belt-truth-frame-stamp=start|old: a line's "ms" (what the gate's frame times are made from) is the
## frame's start (SceneTree.process_frame) in microseconds as a float (start = default); `old` = as before, whole
## milliseconds stamped where belt_items.gd's _process ran (or ended, v2): mid-frame, so every change in the scripts
## before it moved the stamp, and a 20.1 ms frame could read as 21 (on the laptop's bus 4.4% of frames "slow" against
## 2.5% of frame starts over 20.8 ms in the same run).
static var frame_stamp_start := "--belt-truth-frame-stamp=old" not in OS.get_cmdline_user_args()


func _frame_ms() -> float:
	if frame_stamp_start and _pf_us > 0:
		return snappedf(_pf_us / 1000.0, 0.001)
	return float(stamp_msec if (stamp_process and stamp_msec >= 0) else Time.get_ticks_msec())


## (--belt-truth-timing) the last node to _process each frame: `tp`'s 5th entry, the end of the frame's scripts.
class EndMark extends Node:
	var at := 0

	func _ready() -> void:
		process_priority = 1 << 30

	func _process(_delta: float) -> void:
		at = Time.get_ticks_usec()


var _end_mark: EndMark = null


## (lt-frame-gate) The render thread's own clock, `rt` in the line: [when it reached the last frame's draw (the
## commands queued before it done), when it had drawn it (a stamp queued as the next frame starts runs after the
## draw)], in the main thread's usec; with the render thread on its own (thread model 2) only, else [0, 0].
var _rt := [0, 0]
var _rt_mx := Mutex.new()


func _rt_stamp(i: int) -> void:
	if not RenderStats.threaded():
		return
	var rt := _rt
	var mx := _rt_mx
	var fn := func() -> void:
		var t := Time.get_ticks_usec()
		mx.lock()
		rt[i] = t
		mx.unlock()
	RenderingServer.call_on_render_thread(fn)


func _on_frame_pre_draw() -> void:
	_pre_us = Time.get_ticks_usec()
	_rt_stamp(0)


func _on_frame_post_draw() -> void:
	_post_us = Time.get_ticks_usec()
func _frame_fx() -> Array:
	var tree := Engine.get_main_loop() as SceneTree
	if fx_gpu and not _fx_vp.is_valid() and tree != null:
		_fx_vp = tree.root.get_viewport_rid()
		RenderingServer.viewport_set_measure_render_time(_fx_vp, true)
	var rc := RenderingServer.viewport_get_measured_render_time_cpu(_fx_vp) if _fx_vp.is_valid() else -1.0
	var rg := RenderingServer.viewport_get_measured_render_time_gpu(_fx_vp) if _fx_vp.is_valid() else -1.0
	return [snappedf(Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0, 0.01),
		snappedf(Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS) * 1000.0, 0.01), snappedf(rc, 0.01), snappedf(rg, 0.01),
		RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME),
		RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME)]


## [uid, line, place, x, z, shown, ...] of the v2 items in the rectangles at drawn tick `t` (flat, rounded).
func _v2_uid_rows(nat2: Object, t: float) -> Array:
	var out: Array = []
	if not nat2.has_method("gpu_eval_items_at"):
		return out
	var a: PackedFloat64Array = nat2.call("gpu_eval_items_at", t, PackedInt64Array())
	var i := 0
	while i + 6 < a.size():
		var x := a[i + 3]
		var z := a[i + 5]
		var inside := _rects.is_empty()
		for r in _rects:
			if r.has_point(Vector2(x, z)):
				inside = true
				break
		if inside:
			out.append_array([int(a[i]), int(a[i + 1]), snappedf(a[i + 2], 0.01), snappedf(x, 0.001), snappedf(z, 0.001), int(a[i + 6])])
		i += 7
	return out


## The v2 drawing's points this frame appended to `kinds`; how many.
func _v2_kinds(kinds: Array) -> int:
	var n := 0
	for k: Array in v2_draw.call("truth_points", _rect_floats):
		var key: int = k[0]
		var pts: PackedInt32Array = k[1]
		kinds.append([v2_draw.call("item_name", key), 0, 1 if v2_draw.call("kind_shown", key) else 0, Array(pts)])
		n += pts.size() / 2
	return n


func _name(key: int, target: Node) -> String:
	if _names.has(key):
		return _names[key]
	var nm := str(ItemCards.item_of(key))
	if target != null and "protos" in target and target.protos != null:
		var s: String = target.protos.item_name(ItemCards.item_of(key))
		if s != "":
			nm = s
			_names[key] = nm
	return nm


## Whether the kind's MultiMesh is shown (a kind whose model is still being read is hidden: item_cards.gd _kind).
func _shown(target: Node, key: int) -> bool:
	if target == null or not ("_kinds" in target):
		return true
	var mmi = target._kinds.get(key)
	return mmi == null or (mmi as Node3D).visible


static var _shot_tasks_mutex := Mutex.new()
static var _shot_tasks: Array[int] = []


static func _track_shot_task(tid: int) -> void:
	if tid < 0:
		return
	_shot_tasks_mutex.lock()
	var kept: Array[int] = []
	for id: int in _shot_tasks:
		if not WorkerThreadPool.is_task_completed(id):
			kept.append(id)
	kept.append(tid)
	_shot_tasks = kept
	_shot_tasks_mutex.unlock()


static func _wait_shot_tasks() -> void:
	while true:
		_shot_tasks_mutex.lock()
		var pending := _shot_tasks.duplicate()
		_shot_tasks.clear()
		_shot_tasks_mutex.unlock()
		if pending.is_empty():
			break
		for tid: int in pending:
			WorkerThreadPool.wait_for_task_completion(tid)


func _shot(path: String, crop := Rect2i()) -> void:
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null:
		return
	if shots_gpu_async and shots_async and RenderingServer.get_rendering_device() != null:
		var vp_tex := tree.root.get_texture()
		if vp_tex != null:
			DirAccess.make_dir_recursive_absolute(path.get_base_dir())
			RenderingServer.call_on_render_thread(_rt_shot_request.bind(vp_tex.get_rid(), path, crop))
			if _f != null:
				_f.store_line(JSON.stringify({"shot": path, "f": _frame, "rb_us": 0} if timing else {"shot": path, "f": _frame}))
			return
	var t_rb := Time.get_ticks_usec()
	var img := tree.root.get_texture().get_image()
	var rb_us := Time.get_ticks_usec() - t_rb  # (round 18) the main thread's readback wait, in the shot's line
	if img != null:
		if crop.has_area():
			img = img.get_region(crop)
		DirAccess.make_dir_recursive_absolute(path.get_base_dir())
		if shots_async:
			# (the PNG written on a worker: on the main thread a 1280x720 shot was a 120 ms frame every 4 s, which
			# the run then measured as the client's own stutter; --belt-truth-shots-async=off = before)
			var save_png := func() -> void: img.save_png(path)
			_track_shot_task(Workers.add(save_png, false, "belt truth shot"))
		else:
			img.save_png(path)
		if _f != null:
			_f.store_line(JSON.stringify({"shot": path, "f": _frame, "rb_us": rb_us} if timing else {"shot": path, "f": _frame}))


## (render thread) The window texture's copy asked for; its bytes come to _rt_shot_done a frame or two later.
static func _rt_shot_request(vp_rid: RID, path: String, crop := Rect2i()) -> void:
	var rd := RenderingServer.get_rendering_device()
	if rd == null or not vp_rid.is_valid():
		return
	var rd_tex := RenderingServer.texture_get_rd_texture(vp_rid)
	if not rd_tex.is_valid():
		return
	var fmt := rd.texture_get_format(rd_tex)
	var bgra := fmt.format == RenderingDevice.DATA_FORMAT_B8G8R8A8_UNORM or fmt.format == RenderingDevice.DATA_FORMAT_B8G8R8A8_SRGB
	var rgba := fmt.format == RenderingDevice.DATA_FORMAT_R8G8B8A8_UNORM or fmt.format == RenderingDevice.DATA_FORMAT_R8G8B8A8_SRGB
	if not bgra and not rgba:
		push_warning("BeltTruthLog: screenshot of an unexpected format %d" % fmt.format)
		return
	rd.texture_get_data_async(rd_tex, 0, _rt_shot_done.bind(int(fmt.width), int(fmt.height), bgra, path, crop))


## (render thread) The copy arrived: the image is made and saved on a worker.
static func _rt_shot_done(bytes: PackedByteArray, w: int, h: int, bgra: bool, path: String, crop := Rect2i()) -> void:
	var save := func() -> void: shot_save(bytes, w, h, bgra, path, crop)
	_track_shot_task(Workers.add(save, false, "belt truth shot"))


## Raw RGBA8/BGRA8 window bytes to an RGB PNG (any thread).
static func shot_save(bytes: PackedByteArray, w: int, h: int, bgra: bool, path: String, crop := Rect2i()) -> bool:
	if w <= 0 or h <= 0 or bytes.size() != w * h * 4:
		return false
	if bgra:
		# (B and R swapped, natively: a loop over the pixels took so long that a burst's later frames were never saved.
		# BGRA backwards is ARGB; from its second byte on that reads RGB and the next pixel's A, which is dropped below)
		bytes = bytes.duplicate()
		bytes.bswap32()
		bytes = bytes.slice(1)
		bytes.append(255)
	var img := Image.create_from_data(w, h, false, Image.FORMAT_RGBA8, bytes)
	if img == null:
		return false
	if crop.has_area():
		img = img.get_region(crop)
	img.convert(Image.FORMAT_RGB8)
	return img.save_png(path) == OK


## (lt-frame-gate) --belt-truth-cmd-thread=off: the command file opened and read on the main thread every CMD_EVERY
## frames, as before (2.2 ms a read on the laptop, every 6th frame: the gate's own recorder made about a third of
## its slow frames); on (default): read on a worker, the main thread only runs what it found.
var cmd_thread := true
var _cmd_task := -1
## [new text (complete lines) or "", the file position after it]; written by the worker, read once it is done
var _cmd_box := ["", 0]


func _read_cmds_async() -> void:
	if _cmd_task >= 0:
		if not WorkerThreadPool.is_task_completed(_cmd_task):
			return
		WorkerThreadPool.wait_for_task_completion(_cmd_task)
		_cmd_task = -1
		var text := str(_cmd_box[0])
		if text != "" and int(_cmd_box[1]) > _cmd_pos:
			_cmd_pos = int(_cmd_box[1])
			_run_cmd_text(text)
		return
	_cmd_box = ["", _cmd_pos]
	var box := _cmd_box
	var path := _cmd_path
	var from := _cmd_pos
	var job := func() -> void:
		var r := read_cmd_file(path, from)
		box[0] = r[0]
		box[1] = r[1]
	_cmd_task = Workers.add(job, false, "belt truth commands")


## [complete new lines of the command file from byte `from` (or ""), the position after them] (any thread).
static func read_cmd_file(path: String, from: int) -> Array:
	var cf := FileAccess.open(path, FileAccess.READ)
	if cf == null or cf.get_length() <= from:
		return ["", from]
	cf.seek(from)
	var text := cf.get_buffer(cf.get_length() - from).get_string_from_utf8()
	var last_nl := text.rfind("\n")
	if last_nl < 0:
		return ["", from]
	return [text.substr(0, last_nl), from + text.substr(0, last_nl + 1).to_utf8_buffer().size()]


func _read_cmds() -> void:
	var r := read_cmd_file(_cmd_path, _cmd_pos)
	if str(r[0]) == "":
		return
	_cmd_pos = int(r[1])
	_run_cmd_text(str(r[0]))


func _run_cmd_text(text: String) -> void:
	for line in text.split("\n", false):
		var w := line.strip_edges().split("	", false)
		if w.is_empty():
			continue
		if w[0] == "at" and w.size() >= 3:
			var at_tick := float(w[1])
			var i := _due.size()
			while i > 0 and float(_due[i - 1][0]) > at_tick:
				i -= 1
			_due.insert(i, [at_tick, w.slice(2)])
			continue
		_run_cmd(w)
	if _f != null:
		_f.flush()
		if _rwf != null:
			_rwf.flush()


func _run_cmd(w: PackedStringArray) -> void:
	if w[0] == "shot" and w.size() >= 2:
		_shot(w[1])
	elif w[0] == "burst" and w.size() >= 3:
		_burst_dir = w[1]
		_burst_left = int(w[2])
		var part := w[3].split_floats(",") if w.size() > 3 else PackedFloat64Array()
		_burst_crop = Rect2i(int(part[0]), int(part[1]), int(part[2]), int(part[3])) if part.size() == 4 else Rect2i()
	elif w[0] == "log" and w.size() >= 2:
		_on = w[1] == "on"
		if _f != null:
			_f.store_line(JSON.stringify({"log": w[1], "f": _frame}))
	elif w[0] == "rects" and w.size() >= 2:
		_set_rects(w[1])
	elif w[0] == "ready":
		if _f != null:
			_f.store_line(JSON.stringify({"ready": ready_hook.call() if ready_hook.is_valid() else {}, "f": _frame}))
	elif w[0] == "quiet" and w.size() >= 2:
		if _f != null:
			_f.store_line(JSON.stringify({"quiet": _quiet_of(float(w[1])), "f": _frame}))
	elif w[0] == "newlog" and w.size() >= 2:
		_new_log(w[1])
	elif w[0] == "rejoin":
		var did_rejoin := rejoin_hook.is_valid() and bool(rejoin_hook.call())
		if _f != null:
			_f.store_line(JSON.stringify({"rejoin": did_rejoin, "f": _frame}))
	elif w[0] == "restart":
		var did_restart := false
		if restart_hook.is_valid():
			did_restart = bool(restart_hook.call(w[1] if w.size() >= 2 else ""))
		if did_restart:
			_armed = false  # (until the new world's reset(): the old drawn tick would fire every waiting `at`)
		if _f != null:
			_f.store_line(JSON.stringify({"restart": did_restart, "f": _frame}))
	elif w[0] == "zdrop" and w.size() >= 4:
		var said := "no drop hook"
		if drop_hook.is_valid():
			said = str(drop_hook.call(w[1], float(w[2]), float(w[3])))
		if _f != null:
			_f.store_line(JSON.stringify({"zdrop": [w[1], float(w[2]), float(w[3])], "did": said, "f": _frame}))
	elif w[0] == "fpick" and w.size() >= 2:
		var said_p := "no pick hook"
		if pick_hook.is_valid():
			said_p = str(pick_hook.call(w[1] == "on"))
		if _f != null:
			_f.store_line(JSON.stringify({"fpick": w[1], "did": said_p, "f": _frame}))
	elif w[0] == "switch" and w.size() >= 2:
		var name := w[1].get_slice("=", 0)
		var value := w[1].get_slice("=", 1)
		var did := "no switch hook"
		if switch_hook.is_valid():
			did = str(switch_hook.call(name, value))
		if _f != null:
			_f.store_line(JSON.stringify({"switch": w[1], "did": did, "f": _frame}))


## `quiet`: [frames counted, frames over `slow_ms`, the slowest in ms] of the frames since the ring filled up (at most the last 120).
func _quiet_of(slow_ms: float) -> Array:
	var n := mini(_quiet_at, QUIET_FRAMES) - 1
	if n < 1:
		return [0, 0, 0.0]
	var slow := 0
	var worst := 0.0
	var first := _quiet_at - n - 1
	for i in n:
		var ms := float(_quiet_ring[(first + i + 1) % QUIET_FRAMES] - _quiet_ring[(first + i) % QUIET_FRAMES]) / 1000.0
		worst = maxf(worst, ms)
		if ms > slow_ms:
			slow += 1
	return [n, slow, snappedf(worst, 0.1)]


## `newlog`: the draw log in a file of its own from here (a replay pass's), the frame count and the side file starting
## again, the commands waiting for a tick dropped (the new pass's come after), logging off until `log on`.
func _new_log(path: String) -> void:
	if _rwf != null:
		_rwf.flush()
		_rwf.close()
		_rwf = null
	if _f != null:
		_f.flush()
		_f.close()
	_f = FileAccess.open(path, FileAccess.WRITE)
	_path = path
	_rw_path = path + ".rw.bin"
	_rw_off = 0
	_frame = 0
	_due.clear()
	_on = false
	if _f != null:
		_f.store_line(JSON.stringify({"hello": 1, "native": mv.has_native(), "rects": ""}))


func close() -> void:
	if _cmd_task >= 0:
		WorkerThreadPool.wait_for_task_completion(_cmd_task)
		_cmd_task = -1
	if _pre_cb.is_valid() and RenderingServer.frame_pre_draw.is_connected(_pre_cb):
		RenderingServer.frame_pre_draw.disconnect(_pre_cb)
	_pre_cb = Callable()
	if _post_cb.is_valid() and RenderingServer.frame_post_draw.is_connected(_post_cb):
		RenderingServer.frame_post_draw.disconnect(_post_cb)
	_post_cb = Callable()
	var tree := Engine.get_main_loop() as SceneTree
	if _pf_cb.is_valid() and tree != null and tree.process_frame.is_connected(_pf_cb):
		tree.process_frame.disconnect(_pf_cb)
	_pf_cb = Callable()
	_wait_shot_tasks()
	if _end_mark != null and is_instance_valid(_end_mark):
		_end_mark.queue_free()
	_end_mark = null
	if _rwf != null:
		_rwf.flush()
		_rwf.close()
		_rwf = null
	if _f != null:
		_f.flush()
		_f.close()
		_f = null
