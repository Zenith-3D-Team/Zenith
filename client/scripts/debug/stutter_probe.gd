extends Node
## --stutter-probe=<out.json>[@route]: walks the character along a fixed route and records every
## frame's length and what ran in it on the main thread (D6: stutters while moving on big worlds):
## models made for their first appearance (model_library.gd), level-of-detail work (model_lods.gd),
## chunk entity rebuilds, terrain applied, messages handled, the renderer's own CPU and GPU time,
## all scripts' _process together, and which of the game's nodes took it (markers between them).
## The first WARMUP seconds after the world is ready are kept apart as "load" (most models appear
## then); then it walks, writes the frames and a summary to the file, prints the summary and quits.
## Run it windowed: the costs that stall the GPU don't show headless. Against the mock's --busy base
## the default route walks from the start south through the factory, east along it and back north.

const Settings := preload("res://scripts/menu/settings.gd")
const Probing := preload("res://scripts/debug/probing.gd")
const NatureLooks := preload("res://scripts/world/nature_looks.gd")
const Switches := preload("res://scripts/switches.gd")
const OpaqueFade := preload("res://scripts/world/opaque_fade.gd")
const ViewPriority := preload("res://scripts/world/view_priority.gd")
const GroundHeight := preload("res://scripts/world/ground_height.gd")
const WARMUP := 15.0
## --probe-warmup=<s>: a longer warm-up (a big save at long distances takes a while to load); with
## --probe-variants the variants also wait until no chunk is left to build (or 3 minutes).
## When the measured time began, in seconds since the client started (the clock of the `[governor]` lines).
var _walk_from := -1.0
var _warmup: float = float(Settings.arg_value("--probe-warmup=")) if Settings.has_arg("--probe-warmup=") else WARMUP
## --probe-shots=<dir>: with --probe-variants, a screenshot of each variant once it has settled.
var _shots_dir: String = Settings.arg_value("--probe-shots=") if Settings.has_arg("--probe-shots=") else ""
## [direction (Factorio's 16-way, -1 stands still), seconds]
const ROUTES := {
	"busy": [[8, 28.0], [4, 12.0], [0, 20.0]],
	# Up and down the owner's main bus (x -370 to -127 at 60 UPS, y -20 and -8) at exoskeleton speed, for the video's B-roll.
	"bus": [[4, 6.0], [8, 0.3], [12, 6.0], [0, 0.3], [4, 6.0], [8, 0.3], [12, 6.0], [0, 0.3], [4, 6.0], [8, 0.3], [12, 6.0], [0, 0.3], [4, 6.0], [8, 0.3], [12, 6.0], [0, 0.3], [4, 6.0], [8, 0.3], [12, 6.0], [0, 0.3]],
	"short": [[8, 6.0]],
	# Two laps of a loop round where it joined, at whatever speed the character runs: on the owner's
	# save its exoskeletons take it about 30 tiles a second (0.51 a tick), so each lap crosses
	# 150-300 tiles of the base each way and new chunks come in all the time ("While moving",
	# docs/PERFORMANCE-AUDIT.md).
	"fast": [[4, 5.0], [8, 3.0], [12, 10.0], [0, 6.0], [4, 10.0], [8, 3.0], [12, 5.0],
		[4, 5.0], [8, 3.0], [12, 10.0], [0, 6.0], [4, 10.0], [8, 3.0], [12, 5.0]],
	# Back and forth along the busy belts, a few tiles each way: walking, while what is drawn stays
	# inside a square tools/belt_path_check.py records (belt items' accuracy while moving).
	"sway": [[4, 0.35], [12, 0.35], [4, 0.35], [12, 0.35], [4, 0.35], [12, 0.35], [4, 0.35], [12, 0.35],
		[4, 0.35], [12, 0.35], [4, 0.35], [12, 0.35], [4, 0.35], [12, 0.35], [4, 0.35], [12, 0.35],
		[4, 0.35], [12, 0.35], [4, 0.35], [12, 0.35], [4, 0.35], [12, 0.35], [4, 0.35], [12, 0.35],
		[4, 0.35], [12, 0.35], [4, 0.35], [12, 0.35], [4, 0.35], [12, 0.35], [4, 0.35], [12, 0.35],
		[4, 0.35], [12, 0.35], [4, 0.35], [12, 0.35], [4, 0.35], [12, 0.35], [4, 0.35], [12, 0.35],
		[4, 0.35], [12, 0.35], [4, 0.35], [12, 0.35], [4, 0.35], [12, 0.35], [4, 0.35], [12, 0.35],
		[4, 0.35], [12, 0.35], [4, 0.35], [12, 0.35], [4, 0.35], [12, 0.35], [4, 0.35], [12, 0.35],
		[4, 0.35], [12, 0.35], [4, 0.35], [12, 0.35], [4, 0.35], [12, 0.35], [4, 0.35], [12, 0.35],
		[4, 0.35], [12, 0.35], [4, 0.35], [12, 0.35], [4, 0.35], [12, 0.35], [4, 0.35], [12, 0.35],
		[4, 0.35], [12, 0.35], [4, 0.35], [12, 0.35], [4, 0.35], [12, 0.35], [4, 0.35], [12, 0.35],
		[4, 0.35], [12, 0.35], [4, 0.35], [12, 0.35], [4, 0.35], [12, 0.35], [4, 0.35], [12, 0.35],
		[4, 0.35], [12, 0.35], [4, 0.35], [12, 0.35], [4, 0.35], [12, 0.35], [4, 0.35], [12, 0.35],
		[4, 0.35], [12, 0.35], [4, 0.35], [12, 0.35], [4, 0.35], [12, 0.35], [4, 0.35], [12, 0.35],
		[4, 0.35], [12, 0.35], [4, 0.35], [12, 0.35], [4, 0.35], [12, 0.35], [4, 0.35], [12, 0.35],
		[4, 0.35], [12, 0.35], [4, 0.35], [12, 0.35], [4, 0.35], [12, 0.35], [4, 0.35], [12, 0.35]],
	"stand": [[-1, 30.0]],  # stands where it joined: the steady cost of a busy view
	"stand12": [[-1, 12.0]],  # a short stand that fits inside one belt_truth save run (about 19 s)
	# Walks 8 s south into the mock's --busy factory, then stands 25 s (with --camera=0,50,140: the furthest
	# default zoom over a busy base, zoom_lod.gd; --probe-unload --probe-unload-walk count what is drawn).
	"busystand": [[8, 8.0], [-1, 25.0]],
	# The join itself: stands 90 s from the world being ready (pass --probe-warmup=0 so every frame
	# of the first load is in the frames), and notes when the view was fully drawn (JOIN line).
	# With --probe-stay the client goes on after writing the file (belt_view_check keeps scoring).
	"join": [[-1, 90.0]],
	"stand75": [[-1, 75.0]],  # the same for longer (docs/PERFORMANCE-AUDIT.md: averages over a minute or more)
	"stand120": [[-1, 120.0]],  # (tools/belt_view_check.py --client-arg: the frames of a whole scored run, --probe-stay)
	"fight": [[-1, 150.0]],  # stands while tools/attack_wave.py sends enemies at a defended wall
	"variants": [[-1, 7200.0]],  # stands until --probe-variants has gone through its list
	# L14: a screenshot zoomed far out (SHOT_LEG: the camera taken up as the Cinematic camera's free
	# camera flies, api.view.screenshot as its F12 takes one), then 10 s standing from when it ended:
	# the frames while the shot's far chunks are let go. The shot's own frames are kept apart ("shot").
	"shot": [[-2, 0.0], [-1, 10.0]],
	# The owner's stutter when the camera moves fast (the character stands): the view spun round
	# (SPIN_LEG), zoomed all the way out and back in (ZOOM_LEG), then the camera taken off the character
	# and flown fast across the base and back as a free camera does (PAN_LEG), and given back.
	"pan": [[-1, 3.0], [-3, 6.0], [-1, 2.0], [-4, 6.0], [-1, 2.0], [-5, 12.0], [-1, 5.0]],
	# P4 (owner: "it takes like 5 seconds after looking away from a dense area to gain FPS"): stands
	# looking at where it joined, turns the view half round in one frame (TURN_LEG) and stands looking
	# away, turns back and stands again. With the unload census (--probe-unload, on for this route) each
	# frame says what is still drawn outside the view and past the render distance.
	"turn": [[-1, 8.0], [-6, 10.0], [-6, 8.0]],
	# Laps as "fast" does, then standing: what the laps left drawn behind (trailing chunks, warm ones,
	# their levels of detail) and how soon it goes.
	"laps": [[4, 5.0], [8, 3.0], [12, 10.0], [0, 6.0], [4, 10.0], [8, 3.0], [12, 5.0], [-1, 10.0]],
	# cam-spike F0: the camera taken as the Cinematic camera's free camera has it (focus ahead of the camera,
	# the view cone) and flown: level at --probe-fly-speed (FLY_LEG), a climb to FLY_TOP (FLY_CLIMB), a half-turn
	# of the look up there (FLY_LOOK), down again (FLY_DESCEND) and back level, a blend of BLEND_TILES (FLY_BLEND,
	# eased as the add-on's blend to a far shot), the glide back to where it began (FLY_GLIDE, 1.4 s as the
	# add-on's), a real cut of CUT_TILES (FLY_CUT), and the camera given back (FLY_HAND: a cut back to the character).
	"fly": [[-1, 3.0], [-7, 6.0], [-8, 3.0], [-9, 2.0], [-10, 3.0], [-7, 6.0], [-11, 4.5], [-12, 2.0], [-13, 1.4],
		[-12, 2.0], [-14, 3.0], [-15, 4.0]],
	# Far-view P0.5: out east 15 s, brief 1 s pause, west 15 s back to the start, 1 s settle (32 s total).
	# The return leg proves caching (chunk rebuilds, sheet bakes, stalls split out vs return).
	"outback": [[4, 15.0], [-1, 1.0], [12, 15.0], [-1, 1.0]],
}
const OUTBACK_LEG_NAMES := ["0 out", "1 turn", "2 return", "3 settle"]
## Route "pan"'s legs: degrees a second the view turns, the zoom out-and-back, and the free camera's
## speed (tiles a second, about the Cinematic camera's fast fly) out from where it was taken and back.
const SPIN_LEG := -3
const ZOOM_LEG := -4
const PAN_LEG := -5
const TURN_LEG := -6
const SPIN_RATE := 240.0
const PAN_SPEED := 60.0
## Route "fly"'s legs (cam-spike F0).
const FLY_LEG := -7
const FLY_CLIMB := -8
const FLY_LOOK := -9
const FLY_DESCEND := -10
const FLY_BLEND := -11
const FLY_HOLD := -12
const FLY_GLIDE := -13
const FLY_CUT := -14
const FLY_HAND := -15
const LEG_NAMES := {-1: "stand", -2: "shot", -3: "spin", -4: "zoom", -5: "pan", -6: "turn", -7: "fly", -8: "climb",
	-9: "look", -10: "descend", -11: "blend", -12: "hold", -13: "glide", -14: "cut", -15: "hand back"}
## --probe-fly-speed=<tiles a second>: the level legs' speed (64; the free camera's fastest is 128).
var fly_speed: float = float(Settings.arg_value("--probe-fly-speed=")) if Settings.has_arg("--probe-fly-speed=") else 64.0
const FLY_HEIGHT := 40.0
const FLY_TOP := 300.0
const FLY_PITCH := 30.0  # degrees below the horizon
const BLEND_TILES := 1500.0
const CUT_TILES := 400.0
var _fly_eye := Vector3.INF
var _fly_yaw := 0.0  # 0 looks east (+x), PI/2 south (+z)
var _fly_from := Vector3.ZERO
var _fly_yaw_from := 0.0
var _fly_blend_from := Vector3.ZERO
## The camera where the world saw it this frame (the probe moves it last in the frame), for `cam_v`.
var _cam_prev := Vector3.INF
var _cpu_prev := -1
var _cuts_before := 0
var _cam_t := 0.0
var _cam_from := Vector2.ZERO
var _zoom_from := 0.0
const WALK_REPEAT := 0.15
## A leg that takes a screenshot (route "shot"): --probe-shot-camera=<height>,<pitch>[,hand] puts the
## camera that many tiles over the character looking that many degrees down (default 250, 22: past
## the horizon, so the shot asks for thousands of chunks); `hand` gives the camera back to the
## player's view the moment the shot ends (an F12 from the normal view), else it stays up there.
const SHOT_LEG := -2
var _shot_frames: Array = []
var _turned_at := -1.0
## --probe-unload (on for routes "turn" and "laps"): each frame the chunks loaded, drawn, drawn past the square,
## kept past the square, hidden behind the camera and waiting to go; with --probe-unload-walk every
## UNLOAD_CENSUS_FRAMES frames a walk of what is drawn (visible in the tree) counting its instances in the view,
## outside it, and past the render distance, the triangles in view and casting shadows by owner.
var _unload_census := Switches.has("--probe-unload")
const UNLOAD_CENSUS_FRAMES := 6
## --probe-unload-walk: the walk of what is drawn too (slow on a big view: its frames have "census_ms"; leave it
## out when timing frames).
var _census_walk := Switches.has("--probe-unload-walk")
var _census_last := {}
## --probe-frame-sleep=<ms>: the main thread waits this long each frame, as a dense base's slow frames would
## (the frame-counted slices then take as many seconds as they would there).
var _frame_sleep: int = int(Settings.arg_value("--probe-frame-sleep=")) if Settings.has_arg("--probe-frame-sleep=") else 0
var _shot_state := 0  # 0 not begun, 1 being taken, 2 done

var world  # world.gd
var out_path := ""

var _route: Array = []
var _route_name := "busy"
var _leg := 0
var _leg_left := 0.0
var _walk_timer := 0.0
var _warm := 0.0
var _last_usec := 0
## Per frame: [ms, model ms, lods ms, rebuild ms, terrain ms, handle ms, render cpu ms, gpu ms,
## models made, x, y, tick, all _process ms, physics ms, {node: _process ms}, GPU pipelines compiled,
## draw calls, primitives, {what is alive: count} (fights: creatures, corpses, effect cards, sounds),
## {phase: ms}, [view and shadow draws and primitives], and with --gpu-profile {render step: GPU ms},
## {render step: CPU ms} (_pass_times)]
var _frames: Array = []
var _load_frames: Array = []  # the same, for the first WARMUP seconds after the world is ready
var _before := {}
var _names_seen := 0
var _done := false
## --probe-variants (with a standing route): instead of one long stand, steps through VARIANTS of
## the render settings, VARIANT_SETTLE + VARIANT_MEASURE seconds each, and prints each one's frame
## and GPU time (its price, against "base"). Pass --probe-render-times with the separate thread.
var _variants := Switches.has("--probe-variants") or Settings.has_arg("--probe-variants=")
## --probe-variants=a,b: only these (and "base" first).
var _variant_list: Array = VARIANTS if not Settings.has_arg("--probe-variants=") else ["base"] + Array(Settings.arg_value("--probe-variants=").split(","))
var _variant := -1
var _variant_time := 0.0
var _variant_frames: Array = []
var _variant_results: Array = []
var _variant_steps: Array = []  # [variant, {render step: GPU ms p50}] with --gpu-profile
var _hidden: Array = []  # nodes a variant hid, shown again after it
var VARIANT_SETTLE := 3.0
var VARIANT_MEASURE := 8.0
## --probe-ab=<n>: each variant n times, each time between two of "base", so a slow drift of the
## scene or the graphics card's clocks cancels out (tools: compare each to the bases beside it).
## --probe-timing=<settle>,<measure>: seconds per step.
const VARIANTS := ["base", "ssao off", "ssao low", "shadows off", "shadow atlas 4096", "shadow distance 100",
	"shadow 2 splits", "hard shadows", "lod low", "decoratives off", "trees hidden", "walls hidden", "belts hidden", "terrain hidden", "entities hidden", "base again"]
## The render settings as they were before the first variant, which each variant goes back to.
var _base := {}
var _uncast: Array = []  # nodes a "... no shadow" variant stopped casting, cast again after it
var _shot := false  # this variant's screenshot (--probe-shots) is taken


## With the render thread on its own (project setting thread_model 2) the renderer's measured times
## can only be read by waiting for that thread, which would make every frame wait: they're left
## out there (-1), unless --probe-render-times asks for them anyway.
const RenderStats := preload("res://scripts/debug/render_stats.gd")
const RtMarks := preload("res://scripts/debug/rt_marks.gd")
var _times: bool = (ProjectSettings.get_setting("rendering/driver/threads/thread_model", 1) != 2 if Switches.has("--probe-render-reads=old")
	else not RenderStats.threaded()) or Switches.has("--probe-render-times")
## walk-t1: with the render thread on its own the probe reads nothing of the renderer's on the main thread
## (each read waits for that thread, and Godot's debug build logs a warning with a backtrace for each, 3-10 ms
## apiece: the walk's 63 ms frames were the probe measuring itself, walk-stutter-rd2): the passes and the
## renderer's steps come from RenderStats' render-thread copy (a frame or two old), and a stamp queued on the
## render thread at the end of each frame's scripts gives the frame's `rt_lag` (how long that thread took to
## reach it: what the engine's sync, the frame's `flush`, waits for). `--probe-render-reads=old`: the passes
## and steps read on the main thread as before, no stamp. `--render-reads=old` leaves the probe on the copy.
var _rt_copy: bool = RenderStats.threaded() and not Switches.has("--probe-render-reads=old")
## Renderer reads this probe made on the main thread (the old way): the probe test's count.
static var main_reads := 0


func _render_cpu(vp: RID) -> float:
	if not _times:
		return -1.0
	main_reads += 1
	return RenderingServer.viewport_get_measured_render_time_cpu(vp)


func _render_gpu(vp: RID) -> float:
	if not _times:
		return -1.0
	main_reads += 1
	return RenderingServer.viewport_get_measured_render_time_gpu(vp)


## The render-thread stamp: [queued usec, ran usec (0 until it has), the render thread's id, reported (0/1)],
## shared with the lambda that runs there (static: nothing of the probe's own is touched on that thread).
static var _rt_stamp := [0, 0, 0, 1]
static var _rt_mutex := Mutex.new()


## Queues the stamp on the render thread unless the last one hasn't run yet (no pile-up while it is behind).
static func queue_rt_stamp() -> void:
	_rt_mutex.lock()
	# (a stamp that ran but isn't reported yet is kept too, so a late one is never lost)
	var pending := int(_rt_stamp[0]) > 0 and (int(_rt_stamp[1]) < int(_rt_stamp[0]) or int(_rt_stamp[3]) == 0)
	if not pending:
		_rt_stamp[0] = Time.get_ticks_usec()
		_rt_stamp[1] = 0
		_rt_stamp[3] = 0
	_rt_mutex.unlock()
	if pending:
		return
	var stamp := _rt_stamp
	var mutex := _rt_mutex
	var fn := func() -> void:
		var t := Time.get_ticks_usec()
		mutex.lock()
		stamp[1] = t
		stamp[2] = OS.get_thread_caller_id()
		mutex.unlock()
	RenderingServer.call_on_render_thread(fn)


## The stamp's part of a frame's phases: `rt_lag` ms once it ran (reported once), `rt_behind` 1 while the
## render thread still hasn't reached it a frame or more later (a guard: on Godot 4.7 RenderingServer::sync()
## drains the whole queue before each draw, so a stamp always runs within its frame and this stays 0).
static func rt_phase(out: Dictionary) -> void:
	_rt_mutex.lock()
	var queued := int(_rt_stamp[0])
	var ran := int(_rt_stamp[1])
	var reported := int(_rt_stamp[3]) == 1
	if ran >= queued and queued > 0:
		_rt_stamp[3] = 1
	_rt_mutex.unlock()
	if queued <= 0 or reported:
		return
	if ran >= queued:
		out["rt_lag"] = snappedf((ran - queued) / 1000.0, 0.01)
	else:
		out["rt_behind"] = 1


## The render thread's id as the stamp saw it (0 before the first stamp ran).
static func render_thread_id() -> int:
	_rt_mutex.lock()
	var id := int(_rt_stamp[2])
	_rt_mutex.unlock()
	return id


## Notes when the frame's _process calls start (first of all nodes), so the probe (last) knows how
## long every script's _process took together.
class FrameStart extends Node:
	var at := 0
	## A render-thread mark (rt_marks.gd) after the subtree before it: "s:<subtree>".
	var rt_name := &""

	func _ready() -> void:
		process_priority = -1000

	func _process(_delta: float) -> void:
		at = Time.get_ticks_usec()
		if rt_name != &"" and RtMarks.on:
			RtMarks.mark(rt_name)


var _start := FrameStart.new()
## Markers after each child of the game's node and of main (tree order is process order at one
## priority): the time between two is the subtree's _process. [marker, the subtree's name]
var _marks: Array = []


## When this probe's _process ended last frame and when the renderer started and finished drawing
## after it (RenderingServer's frame_pre_draw and frame_post_draw): the time from the end of
## _process to the draw is deferred calls and freed nodes, the draw is the renderer's whole frame
## on the main thread (not only the viewport's measured time), the rest is presenting and input.
var _end_usec := 0
var _pf_usec := 0
var _phys_usec := 0
var _deferred_usec := 0
var _pre_usec := 0
var _post_usec := 0
var _world_prof := {}
var _cards_prof := {}
## Godot's five pipeline counters last frame, apart (the frame's `pipelines` adds them up): `pl_draw`
## are the ones a draw waited for, `pl_surface` those an instance's first surface cache started
## (pipeline_warm.gd's, out of view), `pl_spec` the specialised ones made in the background.
const PIPELINE_MONITORS := {"pl_canvas": Performance.PIPELINE_COMPILATIONS_CANVAS, "pl_mesh": Performance.PIPELINE_COMPILATIONS_MESH,
	"pl_surface": Performance.PIPELINE_COMPILATIONS_SURFACE, "pl_draw": Performance.PIPELINE_COMPILATIONS_DRAW,
	"pl_spec": Performance.PIPELINE_COMPILATIONS_SPECIALIZATION}
var _pipelines_before := {}
const MAX_DIAG_SCAN_NODES := 3000
const MAX_DIAG_HINTS := 8
var _seen_pipe_sigs := {}
var _pipe_spike_events := 0
var _probing_prof := {}
var _probing_counts := {}
## --probe-stamps=off: turns off per-frame diagnostic stamps so paired runs can compare probe overhead.
var _stamps := Switches.on("--probe-stamps", true)
## --probe-pso-diag: walks up to MAX_DIAG_SCAN_NODES nodes on frames with new pipeline compiles
## to log shader/vertex-format signatures (expensive on big scenes; off by default).
var _pso_diag := Switches.on("--probe-pso-diag", false)
## Row 0.7: deterministic world-snapped 9x9 ground pop-in grid (32-tile spacing, >0.25 tile jump).
const POP_GROUND_SPACING := 32.0
const POP_GROUND_HALF := 4
const POP_GROUND_THRESHOLD := 0.25
var _pop_ground_prev := {}  # Vector2i(gx, gz) -> float height on the previous frame
var _pop_ground_jumps_total := 0
var _pop_ground_jump_frames := 0
var _pop_ground_max_jump := 0.0
var _shots := 0
var _nodes := 0
var _merged: Array = []
## The join (route "join"): seconds since the world was ready when the world had nothing left to
## build and every wanted chunk was drawn (settled), when the belts' first load (`bs` ld) ended, and
## when both held (fully drawn); -1 while not yet.
var _elapsed := 0.0
var _settled_at := -1.0
var _belt_done_at := -1.0
var _drawn_at := -1.0
var _stay := Switches.has("--probe-stay")
var _main_script: Script = null


func _ready() -> void:
	process_priority = 1000  # last in the frame: the counters hold this frame's work
	Probing.on = true  # the world, animator, far chunks and bridge keep their timings from now
	Probing.stamps_on = _stamps
	_probing_counts = Probing.counts.duplicate() if _stamps else {}
	# --probe-lines=<n>: headless, the window counted as <n> lines (16:9) for what goes by the size on screen
	# (levels of detail, far merges: tools/bench/zoom_lod_census.py); a headless window is 64 lines.
	if Settings.has_arg("--probe-lines=") and DisplayServer.get_name() == "headless":
		var n := maxi(int(Settings.arg_value("--probe-lines=")), 64)
		get_tree().root.size = Vector2i(n * 16 / 9, n)
	if Settings.has_arg("--probe-timing="):
		var t := Settings.arg_value("--probe-timing=").split(",")
		VARIANT_SETTLE = float(t[0])
		VARIANT_MEASURE = float(t[1])
	if Settings.has_arg("--probe-ab="):
		var n := int(Settings.arg_value("--probe-ab="))
		var list: Array = ["base"]
		for v in _variant_list.slice(1):
			for i in n:
				list.append_array([v, "base"])
		_variant_list = list
	add_child(_start)
	RenderingServer.frame_pre_draw.connect(_on_frame_pre_draw)
	get_tree().process_frame.connect(_on_process_frame)
	get_tree().physics_frame.connect(_on_physics_frame)
	RenderingServer.frame_post_draw.connect(_on_frame_post_draw)
	if _rt_copy and Switches.on("--probe-rt-marks", false):
		# Render-thread marks (rt_marks.gd): where that thread's time goes, for its stalls. Asked for only: they
		# cost the walk ~1 ms of p99 (night-perf iteration 9), so the usual probe runs stay comparable.
		RtMarks.on = true
		RenderingServer.frame_pre_draw.connect(_on_rt_frame_pre_draw)
		get_tree().process_frame.connect(_on_rt_process_frame)
	_add_marks.call_deferred()


func _on_frame_pre_draw() -> void:
	_pre_usec = Time.get_ticks_usec()


func _on_process_frame() -> void:
	_pf_usec = Time.get_ticks_usec()


func _on_physics_frame() -> void:
	if _phys_usec <= _end_usec:
		_phys_usec = Time.get_ticks_usec()


func _on_frame_post_draw() -> void:
	_post_usec = Time.get_ticks_usec()


func _on_rt_frame_pre_draw() -> void:
	RtMarks.draw_queued()


func _on_rt_process_frame() -> void:
	RtMarks.frame_started()


func _on_deep_physics_frame() -> void:
	if _obj_phys == 0:
		_obj_phys = int(Performance.get_monitor(Performance.OBJECT_COUNT))


func _on_deep_process_frame() -> void:
	var n := int(Performance.get_monitor(Performance.OBJECT_COUNT))
	_obj_phys_delta = n - _obj_phys if _obj_phys != 0 else 0
	_obj_tail_delta = (_obj_phys if _obj_phys != 0 else n) - _obj_end
	_obj_phys = 0


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE and _start != null and is_instance_valid(_start) and _start.get_parent() == null:
		_start.free()
		_start = null


func _exit_tree() -> void:
	Probing.stamps_on = false
	if RenderingServer.frame_pre_draw.is_connected(_on_frame_pre_draw):
		RenderingServer.frame_pre_draw.disconnect(_on_frame_pre_draw)
	if RenderingServer.frame_pre_draw.is_connected(_on_rt_frame_pre_draw):
		RenderingServer.frame_pre_draw.disconnect(_on_rt_frame_pre_draw)
	if RenderingServer.frame_post_draw.is_connected(_on_frame_post_draw):
		RenderingServer.frame_post_draw.disconnect(_on_frame_post_draw)
	var tree := get_tree()
	if tree != null:
		if tree.process_frame.is_connected(_on_process_frame):
			tree.process_frame.disconnect(_on_process_frame)
		if tree.process_frame.is_connected(_on_rt_process_frame):
			tree.process_frame.disconnect(_on_rt_process_frame)
		if tree.process_frame.is_connected(_on_deep_process_frame):
			tree.process_frame.disconnect(_on_deep_process_frame)
		if tree.physics_frame.is_connected(_on_physics_frame):
			tree.physics_frame.disconnect(_on_physics_frame)
		if tree.physics_frame.is_connected(_on_deep_physics_frame):
			tree.physics_frame.disconnect(_on_deep_physics_frame)
	for e: Array in _marks:
		var mark: Node = e[0] as Node
		if mark != null and is_instance_valid(mark):
			var parent := mark.get_parent()
			if parent != null and is_instance_valid(parent):
				if parent.has_meta("deep_mark"):
					parent.remove_meta("deep_mark")
				parent.remove_child.call_deferred(mark)
			mark.queue_free()
	_marks.clear()


## --probe-deep (R&D, run-spikes): a mark as the first (internal) child of every scripted node with a
## _process, so each frame's time is split by script, not by main's children; new nodes are found by
## a rescan every DEEP_RESCAN frames (its own cost is the frame's `probe_scan`).
var _deep := Switches.has("--probe-deep")
const DEEP_RESCAN := 240
var _deep_scan_ms := 0.0
var _obj_phys := 0
var _obj_pf := 0
var _obj_end := 0
var _obj_phys_delta := 0
var _obj_tail_delta := 0


func _deep_scan() -> void:
	var t0 := Time.get_ticks_usec()
	var stack: Array = [get_tree().root]
	var root_path := str(world.get_parent().get_parent().get_path())
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		if n is FrameStart or n == self:
			continue
		for c in n.get_children():
			stack.append(c)
		if n.get_script() == null or not n.has_method("_process") or n.has_meta("deep_mark"):
			continue
		n.set_meta("deep_mark", true)
		var mark := FrameStart.new()
		n.add_child(mark, false, Node.INTERNAL_MODE_FRONT)
		mark.process_priority = n.process_priority
		var label := str(n.get_path()).replace(root_path + "/", "")
		var sp: String = (n.get_script() as Script).resource_path.get_file()
		# numbered siblings (chunks, cards) fold into one label by their script
		_marks.append([mark, _digitless(label) + " <" + sp + ">"])
	_deep_scan_ms = (Time.get_ticks_usec() - t0) / 1000.0
	if Engine.get_process_frames() % (DEEP_RESCAN * 20) == 0:
		print("STUTTER deep marks %d, scan %.1f ms" % [_marks.size(), _deep_scan_ms])


func _add_marks() -> void:
	world.track_latency = true
	var game: Node = world.get_parent()
	if _deep:
		_deep_scan()
		get_tree().physics_frame.connect(_on_deep_physics_frame)
		get_tree().process_frame.connect(_on_deep_process_frame)
	for parent in ([] if _deep else [game.get_parent(), game]):
		for child in parent.get_children():
			if child is FrameStart:
				continue
			var mark := FrameStart.new()
			mark.name = "StutterMark"
			parent.add_child(mark)
			parent.move_child(mark, child.get_index() + 1)
			mark.process_priority = 0
			_marks.append([mark, str(child.name)])
			mark.rt_name = StringName("s:" + str(child.name))
	for child in ([] if _deep else world.get_children()):
		if child.name == "Animator":
			var before := FrameStart.new()
			world.add_child(before)
			world.move_child(before, child.get_index())
			before.process_priority = 0
			_marks.append([before, "World itself"])
			before.rt_name = &"s:World itself"  # world.gd and its children before the animator
			var mark := FrameStart.new()
			world.add_child(mark)
			world.move_child(mark, child.get_index() + 1)
			mark.process_priority = 0
			_marks.append([mark, "Animator"])
			mark.rt_name = &"s:Animator"  # world.gd's own _process runs before its children
	# Scripts that run after every priority-0 node (fx.gd at 2; sun_shadows.gd and vehicle_anim.gd
	# at 10): marks between the priorities split them from the rest.
	for p in ([[1, "rest at priority 0 (unscripted nodes)"]] if _deep else [[1, "rest at priority 0"], [3, "fx.gd (priority 2)"], [999, "sun_shadows.gd, vehicle_anim.gd (priority 10)"]]):
		var late := FrameStart.new()
		late.name = "StutterMarkLate"
		add_child(late)
		late.process_priority = int(p[0])
		_marks.append([late, str(p[1])])
		late.rt_name = StringName("s:" + str(p[1]).left(12))
	var spec := out_path.split("@")
	out_path = spec[0]
	_route_name = spec[1] if spec.size() > 1 else "busy"
	_route = ROUTES.get(_route_name, ROUTES["busy"])
	if spec.size() > 1 and spec[1] in ["turn", "laps"]:
		_unload_census = true
	if Settings.has_arg("--probe-shot-after="):  # route "shot": seconds after it ended (10)
		_route = _route.duplicate(true)
		_route[-1][1] = float(Settings.arg_value("--probe-shot-after="))
	RenderingServer.viewport_set_measure_render_time(get_viewport().get_viewport_rid(), _times)


func _counters(rs: Dictionary = {}) -> Dictionary:
	const ModelLibrary := preload("res://scripts/world/model_library.gd")
	const ModelLods := preload("res://scripts/world/model_lods.gd")
	var pipelines := 0
	var pipes_draw := 0
	var pipes_spec := 0
	var pipes_mesh := 0
	var tex_mem := 0
	var buf_mem := 0
	var rt_ready := not _rt_copy
	if _rt_copy:
		rt_ready = rs.has("tex_mem")
		if Probing.stamps_on and rt_ready:
			var pl_canvas := int(rs.get("pl_canvas", 0))
			var pl_mesh := int(rs.get("pl_mesh", 0))
			var pl_surface := int(rs.get("pl_surface", 0))
			var pl_draw := int(rs.get("pl_draw", 0))
			var pl_spec := int(rs.get("pl_spec", 0))
			pipelines = pl_canvas + pl_mesh + pl_surface + pl_draw + pl_spec
			pipes_draw = pl_draw
			pipes_spec = pl_spec
			pipes_mesh = pl_mesh + pl_surface
			tex_mem = int(rs.get("tex_mem", 0))
			buf_mem = int(rs.get("buf_mem", 0))
	elif Probing.stamps_on:
		for m in [Performance.PIPELINE_COMPILATIONS_CANVAS, Performance.PIPELINE_COMPILATIONS_MESH, Performance.PIPELINE_COMPILATIONS_SURFACE,
				Performance.PIPELINE_COMPILATIONS_DRAW, Performance.PIPELINE_COMPILATIONS_SPECIALIZATION]:
			pipelines += int(Performance.get_monitor(m))
		pipes_draw = int(Performance.get_monitor(Performance.PIPELINE_COMPILATIONS_DRAW))
		pipes_spec = int(Performance.get_monitor(Performance.PIPELINE_COMPILATIONS_SPECIALIZATION))
		pipes_mesh = int(Performance.get_monitor(Performance.PIPELINE_COMPILATIONS_MESH)) + int(Performance.get_monitor(Performance.PIPELINE_COMPILATIONS_SURFACE))
		tex_mem = int(Performance.get_monitor(Performance.RENDER_TEXTURE_MEM_USED))
		buf_mem = int(Performance.get_monitor(Performance.RENDER_BUFFER_MEM_USED))
	# Of those, the ones compiled at draw time (the renderer waits for them) and ahead of it (when a mesh
	# or surface is made, and the specialized ones in the background), and the GPU memory textures and
	# buffers take: a frame's uploads (render thread) show as a step.
	return {"pipelines": pipelines, "model": ModelLibrary.load_usec, "lods": ModelLods.main_usec, "rebuild": world.entity_build_usec,
		"terrain": world.terrain_build_usec, "handle": int(Bridge.stats.get("handle_usec", 0)), "loads": ModelLibrary.loads,
		"pipes_draw": pipes_draw,
		"pipes_spec": pipes_spec,
		"pipes_mesh": pipes_mesh,
		"tex_mem": tex_mem,
		"buf_mem": buf_mem,
		"rt_ready": rt_ready}


func _process(delta: float) -> void:
	if _done or world == null or not Bridge.world_ready:
		return
	if _frame_sleep > 0:
		OS.delay_msec(_frame_sleep)
	if _unload_census and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE  # (a probe in first person leaves the real mouse alone)
	var now := Time.get_ticks_usec()
	var vp := get_viewport().get_viewport_rid()
	var rs: Dictionary = RenderStats.read(vp, 0.0, true) if _rt_copy else {}
	if _rt_copy and rs.has("vmem"):
		_vmem_mb = int(rs.get("vmem", 0)) / 1048576
	var c := _counters(rs)
	if _before.is_empty():
		_last_usec = now
		_before = c
		return
	var walking := _warm >= _warmup and (not _variants or _settled() or _warm > 180.0)
	if walking and _walk_from < 0.0:
		_walk_from = now / 1000000.0
	if walking and _frames.is_empty():
		world.drawn_latency.clear()  # what appears while it walks, not while it joined
		# --probe-trace=<ticks>: the bridge logs each module's time per tick from here (f3dtrace
		# lines in Factorio's log), asked through the console, so single-player needs no RCON.
		if Settings.has_arg("--probe-trace="):
			Bridge.send({"t": "cmd", "id": 9999, "text": "/f3d-profile trace %d" % int(Settings.arg_value("--probe-trace="))})
	var shooting := false
	var leg_now := _leg
	var cam_seen := _camera_pos()
	if not walking:
		_warm += delta
	elif _leg >= _route.size():
		_finish()
		return
	elif int(_route[_leg][0]) == SHOT_LEG:
		shooting = true
		if _shot_leg():
			_leg += 1
	else:
		var code := int(_route[_leg][0])
		if _leg_left <= 0.0:
			_leg_left = float(_route[_leg][1])
			_walk_timer = 0.0
			_cam_t = 0.0
		if code <= SPIN_LEG:
			if code == TURN_LEG and _cam_t == 0.0:
				_turned_at = _elapsed
				print("STUTTER turn at %.2f s" % _elapsed)
			_camera_leg(code, delta, float(_route[_leg][1]))
			_walk_timer = INF  # the character stands
		_walk_timer -= delta
		if _walk_timer <= 0.0:
			Bridge.send({"t": "walk", "d": int(_route[_leg][0])})
			_walk_timer = WALK_REPEAT
		_leg_left -= delta
		if _leg_left <= 0.0:
			_leg += 1
			if _leg >= _route.size():
				Bridge.send({"t": "walk", "d": -1})
	if walking and _variants:
		_step_variant(delta)
	var f: Vector2 = world.focus()
	var phases := _phases(rs)
	_fly_phases(phases, leg_now, cam_seen, delta)
	_sample_ground_pop(f, phases, walking and not shooting)
	var rt_deltas_ok := (not _rt_copy) or (bool(_before.get("rt_ready", false)) and bool(c.get("rt_ready", false)))
	var d_pipelines: int = (int(c.get("pipelines", 0)) - int(_before.get("pipelines", 0))) if rt_deltas_ok else 0
	if Probing.stamps_on and rt_deltas_ok:
		for k in ["pipes_draw", "pipes_spec", "pipes_mesh"]:
			if c[k] != _before[k]:
				phases[k] = c[k] - _before[k]
		if d_pipelines > 0 and _pso_diag:
			_pipeline_spike_diag(d_pipelines, phases)
		for k in ["tex_mem", "buf_mem"]:
			if absi(c[k] - _before[k]) >= 262144:  # 0.25 MB
				phases[k] = snappedf((c[k] - _before[k]) / 1048576.0, 0.01)
	var total_draws: int = int(rs.get("draws", 0)) if _rt_copy else int(Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME))
	var total_prims: int = int(rs.get("prims", 0)) if _rt_copy else int(Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME))
	(_shot_frames if shooting else _frames if walking else _load_frames).append([(now - _last_usec) / 1000.0, (c["model"] - _before["model"]) / 1000.0,
		(c["lods"] - _before["lods"]) / 1000.0, (c["rebuild"] - _before["rebuild"]) / 1000.0,
		(c["terrain"] - _before["terrain"]) / 1000.0, (c["handle"] - _before["handle"]) / 1000.0,
		_render_cpu(vp), _render_gpu(vp),
		c["loads"] - _before["loads"], snappedf(f.x, 0.1), snappedf(f.y, 0.1), Bridge.server_tick,
		(now - _start.at) / 1000.0, Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS) * 1000.0, _segments(),
		d_pipelines, total_draws, total_prims, _alive(), phases, _passes(vp, rs)] + _pass_times())
	_last_usec = now
	_before = c
	if _deep:
		if Engine.get_process_frames() % DEEP_RESCAN == 0:
			_marks = _marks.filter(func(e: Array) -> bool: return is_instance_valid(e[0]))
			_deep_scan()
		_obj_end = int(Performance.get_monitor(Performance.OBJECT_COUNT))
	_end_usec = Time.get_ticks_usec()
	if _rt_copy:
		queue_rt_stamp()
		RtMarks.mark(&"frame_end")
	(func() -> void: _deferred_usec = Time.get_ticks_usec()).call_deferred()
	_elapsed += delta
	if _settled_at < 0.0 and _settled() and world.undrawn() == 0:
		_settled_at = _elapsed
	var bi: Node = world.get_parent().get_node_or_null("BeltItems")
	if bi != null:
		var done := int(bi.get("load_done_msec")) > 0
		if done and _belt_done_at < 0.0:
			_belt_done_at = _elapsed
		elif not done and _belt_done_at >= 0.0:
			_belt_done_at = -1.0  # (the bridge loads again)
			_drawn_at = -1.0
	if _drawn_at < 0.0 and _settled_at >= 0.0 and _belt_done_at >= 0.0:
		_drawn_at = _elapsed


## Route "shot": the camera up (--probe-shot-camera), the screenshot asked for as the Cinematic
## camera's F12 does (no file written: a picture of 16 pixels stands in for the window's), and true
## once it has ended. The camera stays up after, as the free camera does, unless `hand`.
func _shot_leg() -> bool:
	var main: Node = world.get_parent().get_parent()
	var addons = main.get("addons")
	var rig = main.get("rig")
	if addons == null or rig == null:
		return true
	var spec := (Settings.arg_value("--probe-shot-camera=") if Settings.has_arg("--probe-shot-camera=") else "250,22").split(",")
	if _shot_state == 0:
		var height := float(spec[0])
		var pitch := deg_to_rad(float(spec[1]) if spec.size() > 1 else 22.0)
		rig.take_over()
		var f: Vector2 = world.focus()
		var cam: Camera3D = rig.camera
		var at := Vector3(f.x, height, f.y + height / tan(pitch))
		cam.global_transform = Transform3D(Basis(), at).looking_at(Vector3(f.x, 0.0, f.y))
		addons.test_capture = func(_size: Vector2i) -> Image: return Image.create(16, 16, false, Image.FORMAT_RGB8)
		# Framed as a 1920 x 1080 picture whatever the window (headless it is 64 x 64).
		var target: String = addons.screenshot("user://probe-shots/shot.png", {"size": Vector2i(1920, 1080)})
		print("STUTTER shot: camera %.0f tiles up at %.0f degrees, %s" % [height, rad_to_deg(pitch), target])
		_shot_state = 1
		_shot_t0 = Time.get_ticks_msec()
		return false
	if addons.screenshot_busy():
		var sp: Dictionary = world.shot_progress()
		if not sp.is_empty() and int(sp.get("total", 0)) > _shot_total:
			_shot_total = int(sp["total"])
			print("STUTTER shot: %d chunks in its view (cover %s, window %s, fov %.0f)" % [_shot_total, str(world._cover_rect),
				str(get_viewport().get_visible_rect().size), (rig.camera as Camera3D).fov])
		return false
	_shot_state = 2
	print("STUTTER shot ended after %.1f s; chunks loaded %d, being let go %d" % [
		(Time.get_ticks_msec() - _shot_t0) / 1000.0, world.chunks.size(), world._unloaded.size()])
	if spec.size() > 2 and spec[2] == "hand":
		rig.hand_back()
	return true


## Route "pan": moves the view as the leg says, `length` seconds long; the free camera is given back
## when its leg ends.
func _camera_leg(code: int, delta: float, length: float) -> void:
	var rig = world.get_parent().get_parent().get("rig")
	if rig == null:
		return
	var first := _cam_t == 0.0
	_cam_t += delta
	var f := clampf(_cam_t / length, 0.0, 1.0)
	if code <= FLY_LEG:
		_fly_leg(rig, code, first, f, delta)
		return
	match code:
		TURN_LEG:
			if first:
				if rig.first_person:  # (--camera=first-person: the eyes turn)
					rig.set("_look_yaw", float(rig.get("_look_yaw")) + 180.0)
				else:
					rig.rotate_free(180.0)  # (goal and shown yaw both: the whole turn this frame)
		SPIN_LEG:
			rig.rotate_free(SPIN_RATE * delta)
		ZOOM_LEG:
			if first:
				_zoom_from = rig._distance_goal
			var out := 1.0 - absf(f * 2.0 - 1.0)  # 0 -> 1 -> 0
			rig._distance_goal = lerpf(_zoom_from, rig.max_distance, out)
		PAN_LEG:
			if first:
				rig.take_over()
				_cam_from = world.focus()
			# East for half the leg, back west for the other half, at PAN_SPEED.
			var x := PAN_SPEED * length * 0.5 * (1.0 - absf(f * 2.0 - 1.0))
			var ground := _cam_from + Vector2(x, 0.0)
			rig.taken_focus = ground
			var eye := Vector3(ground.x, 25.0, ground.y + 22.0)
			rig.camera.global_transform = Transform3D(Basis.IDENTITY, eye).looking_at(Vector3(ground.x, 0.0, ground.y), Vector3.UP)
			if _leg_left - delta <= 0.0:
				rig.hand_back()


## cam-spike F0, each frame: the leg (index in the route), the camera's speed (tiles a second, 3D) and height
## as the world saw it, a cut (view_ahead.gd), the levels of detail switched, and the main thread's CPU ms
## (JobPoolNative.thread_cpu_usec: a wall-long frame with little CPU was the thread stood still, not working).
func _fly_phases(out: Dictionary, leg: int, cam: Vector3, delta: float) -> void:
	const ViewAhead := preload("res://scripts/world/view_ahead.gd")
	out["leg"] = leg
	if cam != Vector3.INF and _cam_prev != Vector3.INF and delta > 0.0:
		out["cam_v"] = snappedf(cam.distance_to(_cam_prev) / delta, 0.1)
	if cam != Vector3.INF:
		out["cam_y"] = snappedf(cam.y, 0.1)
	_cam_prev = cam
	if ViewAhead.cuts != _cuts_before:
		out["cut"] = ViewAhead.cuts - _cuts_before
		_cuts_before = ViewAhead.cuts
	if int(world.lod_switches) > 0:
		out["lod_sw"] = int(world.lod_switches)
	var cpu := thread_cpu_usec()
	if cpu >= 0 and _cpu_prev >= 0:
		out["cpu"] = snappedf((cpu - _cpu_prev) / 1000.0, 0.01)
	_cpu_prev = cpu


## The calling thread's CPU time in µs (user + kernel), or -1 without the native library.
static func thread_cpu_usec() -> int:
	return Probing.thread_cpu_usec()


## Row 0.7: samples a deterministic world-snapped 9x9 grid at 32-tile spacing around `focus` via
## GroundHeight.at() (CPU only, zero GPU readbacks) and counts points whose height jumped more than
## POP_GROUND_THRESHOLD (0.25 tile) from the previous frame at the exact same world grid point.
func _sample_ground_pop(focus: Vector2, phases: Dictionary, record_totals: bool) -> void:
	if not Probing.stamps_on:
		return
	if not GroundHeight.is_on():
		if not _pop_ground_prev.is_empty():
			_pop_ground_prev.clear()
		return
	var cx := floori(focus.x / POP_GROUND_SPACING)
	var cz := floori(focus.y / POP_GROUND_SPACING)
	var cur := {}
	var jumps := 0
	var frame_max := 0.0
	for dz in range(-POP_GROUND_HALF, POP_GROUND_HALF + 1):
		var gz := cz + dz
		var wz := float(gz) * POP_GROUND_SPACING
		for dx in range(-POP_GROUND_HALF, POP_GROUND_HALF + 1):
			var gx := cx + dx
			var key := Vector2i(gx, gz)
			var h := GroundHeight.at(float(gx) * POP_GROUND_SPACING, wz)
			cur[key] = h
			if _pop_ground_prev.has(key):
				var d := absf(h - float(_pop_ground_prev[key]))
				if d > POP_GROUND_THRESHOLD:
					jumps += 1
					if d > frame_max:
						frame_max = d
	_pop_ground_prev = cur
	if jumps > 0:
		phases["pop_ground_jumps"] = jumps
		phases["pop_ground_max"] = snappedf(frame_max, 0.001)
		if record_totals:
			_pop_ground_jumps_total += jumps
			_pop_ground_jump_frames += 1
			if frame_max > _pop_ground_max_jump:
				_pop_ground_max_jump = frame_max


func _camera_pos() -> Vector3:
	var cam := get_viewport().get_camera_3d() if is_inside_tree() else null
	return cam.global_position if cam != null else Vector3.INF


## The route's legs by name (route "fly" / "outback": the per-leg summary of tools/bench/walk_bench.py).
func leg_names() -> Array:
	if _route_name == "outback" and _route.size() == OUTBACK_LEG_NAMES.size():
		return OUTBACK_LEG_NAMES.duplicate()
	var out: Array = []
	for i in _route.size():
		out.append("%d %s" % [i, LEG_NAMES.get(int(_route[i][0]), "walk %d" % int(_route[i][0]))])
	return out


## Route "fly" (cam-spike F0): the camera as the Cinematic camera's free camera flies it. Its eye and look
## from the leg's start (`first`), `f` of the way through, `delta` this frame; the focus ahead of the
## camera on the ground and the view cone as the add-on host sets them for an add-on camera.
func _fly_leg(rig, code: int, first: bool, f: float, delta: float) -> void:
	if code == FLY_HAND:
		if first and rig.taken():
			rig.hand_back()
		return
	if _fly_eye == Vector3.INF or not rig.taken():
		rig.take_over()
		var at: Vector2 = world.focus()
		_fly_eye = Vector3(at.x, FLY_HEIGHT, at.y)
		_fly_yaw = 0.0
		_fly_blend_from = _fly_eye
	if first:
		_fly_from = _fly_eye
		_fly_yaw_from = _fly_yaw
		if code == FLY_BLEND:
			_fly_blend_from = _fly_eye
	if code != FLY_HOLD:
		var pose: Dictionary = RenderStats.probes_native().fly_step_pose(code, f, delta, fly_speed,
			_fly_eye, _fly_from, _fly_blend_from, _fly_yaw, _fly_yaw_from)
		_fly_eye = pose.get("eye", _fly_eye) as Vector3
		_fly_yaw = float(pose.get("yaw", _fly_yaw))
	var look := Vector3(cos(_fly_yaw), 0.0, sin(_fly_yaw)) * cos(deg_to_rad(FLY_PITCH)) + Vector3.DOWN * sin(deg_to_rad(FLY_PITCH))
	var xf := Transform3D(Basis.looking_at(look, Vector3.UP), _fly_eye)
	rig.camera.global_transform = xf
	_fly_shot(code, f)
	var er: Variant = world.get("focus_radius")
	rig.taken_focus = ViewPriority.addon_focus_point(xf, float(er) if er != null else 96.0)
	rig.taken_cone = true


## --probe-fly-shot=<dir> (probe only, night-perf iteration 11's pop-in check): route `fly` saves the window at
## fixed points of the eased blend (the same spot each run): 60% through (`blend60.png`) and where it ends, at the
## hold's start (`blend_end.png`), and 0.5 s into the hold (`hold05.png`). Each read waits for the renderer, so
## such a run's frames are not for numbers.
var _fly_shot_dir: String = Settings.arg_value("--probe-fly-shot=") if Settings.has_arg("--probe-fly-shot=") else ""
var _fly_shots_done := {}


func _fly_shot(code: int, f: float) -> void:
	if _fly_shot_dir == "":
		return
	var name := ""
	if code == FLY_BLEND and f >= 0.6:
		name = "blend60"
	elif code == FLY_HOLD and f >= 0.25:
		name = "hold05"
	elif code == FLY_HOLD:
		name = "blend_end"
	if name == "" or _fly_shots_done.has(name):
		return
	_fly_shots_done[name] = true
	DirAccess.make_dir_recursive_absolute(_fly_shot_dir)
	var img := get_viewport().get_texture().get_image()
	if img != null:
		img.save_png(_fly_shot_dir.path_join(name + ".png"))
		print("[probe] fly shot %s at eye %s" % [name, _fly_eye])


var _shot_t0 := 0
var _free_drawn := [0, 0]
var _shot_total := 0


## Draw calls and primitives of the view and of the shadow passes: [view draws, view prims,
## shadow draws, shadow prims].
## The renderer's video memory in use (MB, render-thread copy): the frame's `vmem_mb` (rt_marks' stall study).
var _vmem_mb := 0


func _passes(vp: RID, rs: Dictionary = {}) -> Array:
	if _rt_copy:
		var v: Dictionary = rs if not rs.is_empty() else RenderStats.read(vp, 0.0, true)
		_vmem_mb = int(v.get("vmem", 0)) / 1048576
		return [int(v.get("view_draws", 0)), int(v.get("view_prims", 0)), int(v.get("shadow_draws", 0)), int(v.get("shadow_prims", 0))]
	main_reads += 4
	return [RenderingServer.viewport_get_render_info(vp, RenderingServer.VIEWPORT_RENDER_INFO_TYPE_VISIBLE, RenderingServer.VIEWPORT_RENDER_INFO_DRAW_CALLS_IN_FRAME),
		RenderingServer.viewport_get_render_info(vp, RenderingServer.VIEWPORT_RENDER_INFO_TYPE_VISIBLE, RenderingServer.VIEWPORT_RENDER_INFO_PRIMITIVES_IN_FRAME),
		RenderingServer.viewport_get_render_info(vp, RenderingServer.VIEWPORT_RENDER_INFO_TYPE_SHADOW, RenderingServer.VIEWPORT_RENDER_INFO_DRAW_CALLS_IN_FRAME),
		RenderingServer.viewport_get_render_info(vp, RenderingServer.VIEWPORT_RENDER_INFO_TYPE_SHADOW, RenderingServer.VIEWPORT_RENDER_INFO_PRIMITIVES_IN_FRAME)]


## With Godot started with --gpu-profile the renderer marks every step of its frame (Godot's own
## visual profiler reads the same marks): [{step: GPU ms}, {step: render CPU ms}], the step named by
## the mark that starts it, summed over the frame's viewports; [] without the flag. The marks read
## are the last frame the GPU finished, a frame or two behind this one.
var _rd: RenderingDevice
var _ts_frame := -1


func _pass_times() -> Array:
	if _rt_copy:
		return _pass_times_copy()
	main_reads += 1
	if _rd == null:
		_rd = RenderingServer.get_rendering_device()
	if _rd == null:
		return []
	var n := _rd.get_captured_timestamps_count()
	if n <= 2 or _rd.get_captured_timestamps_frame() == _ts_frame:
		return []
	_ts_frame = _rd.get_captured_timestamps_frame()
	var gpu := {}
	var cpu := {}
	for i in range(1, n):
		var step := _rd.get_captured_timestamp_name(i - 1)
		if step.begins_with("vp_"):
			step = step.get_slice("_", 0) + "_" + step.get_slice("_", 1)
		var g := (_rd.get_captured_timestamp_gpu_time(i) - _rd.get_captured_timestamp_gpu_time(i - 1)) / 1.0e6  # ns
		var c := (_rd.get_captured_timestamp_cpu_time(i) - _rd.get_captured_timestamp_cpu_time(i - 1)) / 1.0e3  # µs
		gpu[step] = snappedf(float(gpu.get(step, 0.0)) + g, 0.001)
		cpu[step] = snappedf(float(cpu.get(step, 0.0)) + c, 0.001)
	return [gpu, cpu]


var _steps_seen: Array = []


## _pass_times from RenderStats.steps()' render-thread copy: the same tables (viewports' steps folded, snapped),
## [] until a new frame's arrive (each frame's steps counted once).
func _pass_times_copy() -> Array:
	var got := RenderStats.steps(true)
	if got.size() < 2 or is_same(got, _steps_seen):
		return []
	_steps_seen = got
	return RenderStats.probes_native().fold_render_steps(got)


## What the run's engine ran with (walk_bench.py keeps it in its summary): the rendering driver and method, the
## render thread (as RenderStats tells it), the worker pool's cap (-1: Godot's default, all cores) beside the
## processor count, and the 3D scaling the viewport ended with (mode, scale).
func engine_record() -> Dictionary:
	var vp := get_viewport()
	return {"driver": RenderingServer.get_current_rendering_driver_name(), "method": RenderingServer.get_current_rendering_method(),
		"render_thread": "separate" if RenderStats.threaded() else "safe",
		"worker_pool_max_threads": int(ProjectSettings.get_setting("threading/worker_pool/max_threads", -1)),
		"processors": OS.get_processor_count(),
		"scaling_3d_mode": int(vp.scaling_3d_mode) if vp != null else -1, "scaling_3d_scale": snappedf(vp.scaling_3d_scale, 0.001) if vp != null else 0.0,
		"probe_reads": "old" if not _rt_copy and Switches.has("--probe-render-reads=old") else "copy" if _rt_copy else "main (one thread)"}


## Whether the world has nothing left to build: chunks, their MultiMeshes, terrain.
func _settled() -> bool:
	return world._dirty.is_empty() and world._pending.is_empty() and world.terrain_queue_size() == 0 \
		and not preload("res://scripts/world/model_lods.gd").busy()


## Where the last frame's time outside _process went, and world.gd's parts and chunk_view.gd's
## counters this frame: {name: ms or count}.
func _phases(rs: Dictionary = {}) -> Dictionary:
	var out := {}
	if _end_usec > 0 and _pre_usec > _end_usec and _post_usec > _pre_usec:
		out["flush"] = snappedf((_pre_usec - _end_usec) / 1000.0, 0.01)
		out["draw"] = snappedf((_post_usec - _pre_usec) / 1000.0, 0.01)
		out["present"] = snappedf((_start.at - _post_usec) / 1000.0, 0.01)
	elif _rt_copy and _end_usec > 0 and _pre_usec > _end_usec and _start.at >= _pre_usec:
		# With the render thread on its own its post-draw (emitted there) often comes after the next frame has
		# begun: the engine's sync wait (`flush`) is still the main thread's, so it is kept without the draw.
		out["flush"] = snappedf((_pre_usec - _end_usec) / 1000.0, 0.01)
	# The frame's start to the first _process: SceneTree's process_frame handlers (coroutines awaiting
	# it, ground_height.gd's walk) and the message queue's flush; from the last _process to that start:
	# freed nodes, physics, the draw.
	if _end_usec > 0 and _pf_usec > _end_usec and _start.at >= _pf_usec:
		out["pre_process"] = snappedf((_start.at - _pf_usec) / 1000.0, 0.01)
		out["after_process"] = snappedf((_pf_usec - _end_usec) / 1000.0, 0.01)
		if _deferred_usec > _end_usec and _deferred_usec <= _pf_usec:
			out["ap_deferred"] = snappedf((_deferred_usec - _end_usec) / 1000.0, 0.01)
			var to := _phys_usec if _phys_usec > _deferred_usec and _phys_usec <= _pf_usec else _pf_usec
			out["ap_delete_timers_draw"] = snappedf((to - _deferred_usec) / 1000.0, 0.01)
			if to != _pf_usec:
				out["ap_physics"] = snappedf((_pf_usec - to) / 1000.0, 0.01)
	if _rt_copy:
		rt_phase(out)
		RtMarks.phase(out)
		RtMarks.jobs_phase(out)
		if RtMarks.on and _vmem_mb > 0:
			out["vmem_mb"] = _vmem_mb
	if _deep:
		out["objs_phys"] = _obj_phys_delta  # objects made (+) or freed (-) in the physics part of the frame's start
		out["objs_tail"] = _obj_tail_delta  # and between the last _process and it (deferred calls, the delete queue)
		out["objs"] = int(Performance.get_monitor(Performance.OBJECT_COUNT))
		if _deep_scan_ms > 0.0:
			out["probe_scan"] = snappedf(_deep_scan_ms, 0.01)
			_deep_scan_ms = 0.0
	for k in world.prof:
		var ms := (int(world.prof[k]) - int(_world_prof.get(k, 0))) / 1000.0
		if ms > 0.05:
			out["w_" + str(k)] = snappedf(ms, 0.01)
	_world_prof = world.prof.duplicate()
	if Probing.stamps_on:
		if _rt_copy:
			if rs.has("pl_draw"):
				for k: String in PIPELINE_MONITORS:
					var n := int(rs.get(k, 0))
					if _pipelines_before.has(k) and n > int(_pipelines_before[k]):
						out[k] = n - int(_pipelines_before[k])
					_pipelines_before[k] = n
		else:
			for k: String in PIPELINE_MONITORS:
				var n := int(Performance.get_monitor(PIPELINE_MONITORS[k]))
				if _pipelines_before.has(k) and n > int(_pipelines_before[k]):
					out[k] = n - int(_pipelines_before[k])
				_pipelines_before[k] = n
	const PipelineWarm := preload("res://scripts/world/pipeline_warm.gd")
	if PipelineWarm.pending_count() > 0:
		out["warming"] = PipelineWarm.pending_count()
	# The item kinds' (belt and ground items) main-thread parts (item_cards.gd prof): w_ic_<key>.
	const ItemCards := preload("res://scripts/world/item_cards.gd")
	for k in ItemCards.prof:
		var ms := (int(ItemCards.prof[k]) - int(_cards_prof.get(k, 0))) / 1000.0
		if ms > 0.05:
			out["w_ic_" + str(k)] = snappedf(ms, 0.01)
	_cards_prof = ItemCards.prof.duplicate()
	# The once-a-join work spread over frames (probing.gd prof: movers' mv_*, decoratives' dc_*, ground
	# items' gi_*, terrain textures' tt_*): w_<key>.
	for k in Probing.prof:
		var ms := (int(Probing.prof[k]) - int(_probing_prof.get(k, 0))) / 1000.0
		if ms > 0.05:
			out["w_" + str(k)] = snappedf(ms, 0.01)
	_probing_prof = Probing.prof.duplicate()
	if Probing.stamps_on:
		for k in Probing.counts:
			var cur := int(Probing.counts[k])
			var d_cnt := cur - int(_probing_counts.get(k, 0))
			if d_cnt != 0:
				out["pc_" + str(k)] = d_cnt
				_probing_counts[k] = cur
	# What waits: chunks to build, chunks with MultiMeshes still to add (and how many), terrain.
	out["q_dirty"] = world._dirty.size()
	out["q_pending"] = world._pending.size()
	var wants := 0
	for c in world._pending:
		var cv = world.chunks.get(c)
		if cv != null:
			wants += cv.pending.size()
	out["q_wants"] = wants
	out["q_terrain"] = world.terrain_queue_size()
	# Chunk streaming (world.gd): chunks wanted round the focus but not asked for yet, chunks
	# waiting to be freed, and (when world.gd has them) the queues of its spread-out work.
	out["q_unasked"] = maxi(world._wanted.size() - world._subscribed.size(), 0)
	out["q_free"] = world._unloaded.size()
	# Of them, those still drawn and their nodes (what the renderer still draws of chunks let go: L14),
	# looked at every 15th frame (its own cost would show in the frames).
	if Engine.get_process_frames() % 15 == 0:
		_free_drawn = [0, 0]
		for cv in world._unloaded:
			if is_instance_valid(cv) and (cv as Node3D).visible:
				_free_drawn[0] += 1
				_free_drawn[1] += (cv as Node).get_child_count()
	out["q_free_drawn"] = _free_drawn[0]
	out["q_free_drawn_nodes"] = _free_drawn[1]
	if world.has_method("stream_queues"):
		var queues: Dictionary = world.stream_queues()
		for k in queues:
			out["q_" + str(k)] = queues[k]
	# A --screenshot saved this frame (main.gd): its GPU read-back and PNG are the harness's, not the game's.
	if _main_script == null:
		_main_script = load("res://scripts/main.gd") as Script
	if _main_script != null:
		var shots := int(_main_script.get(&"screenshots"))
		if shots != _shots:
			_shots = shots
			out["shot"] = 1
	out["q_messages"] = Bridge.waiting_count()
	out["q_messages_ms"] = Bridge.waiting_msec()  # how long the oldest of them has waited
	out["q_undrawn"] = world.undrawn()
	out["q_near_undrawn"] = world.near_undrawn
	# The sliced systems' books this frame (frame_budget.gd): {system: [µs used, µs granted, waiting]}.
	out["fb"] = preload("res://scripts/world/frame_budget.gd").snapshot()
	# The frame's other scripts as the budget measured them (µs), and Godot's TIME_PROCESS beside it.
	out["fb_other"] = preload("res://scripts/world/frame_budget.gd").other_usec
	out["time_process"] = snappedf(Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0, 0.01)
	var nodes := int(Performance.get_monitor(Performance.OBJECT_NODE_COUNT))
	out["nodes_delta"] = nodes - _nodes
	_nodes = nodes
	var counters: Dictionary = preload("res://scripts/world/chunk_view.gd").counters
	for k in counters:
		if int(counters[k]) != 0:
			out["c_" + str(k)] = counters[k]
	counters.clear()
	return out


## What a fight leaves alive this frame: enemies drawn, corpses, effect cards, sounds, nodes.
func _alive() -> Dictionary:
	var game: Node = world.get_parent()
	var out := {"nodes": int(Performance.get_monitor(Performance.OBJECT_NODE_COUNT)), "objects": int(Performance.get_monitor(Performance.OBJECT_COUNT))}
	if _variants and _variant >= 0 and _variant < _variant_list.size():
		out["variant"] = str(_variant_list[_variant])  # tools/perf_audit.py --variants splits the frames by it
		out["settled"] = _variant_time > VARIANT_SETTLE * (4.0 if str(_variant_list[_variant]).begins_with("preset") else 1.0)
	# Far chunks merged and their triangles (far_chunks.gd), looked at once a second.
	if Engine.get_process_frames() % 60 == 0 or _merged.is_empty():
		_merged = world.far_chunks.census()
	out["merged"] = _merged[0]
	out["merged_tris"] = _merged[1]
	var movers: Node = game.get_node_or_null("Movers")
	if movers != null:
		out["movers"] = movers.count()
		out["creatures"] = movers.creatures.count()
		out["corpses"] = movers.creatures.corpse_count()
	var fx: Node = game.get_parent().get("fx") if game.get_parent() != null else null
	if fx != null:
		out["cards"] = fx.sprites.count()
		out["sounds"] = fx.sfx.busy_shots()
		out["flying"] = fx.weapons.flying_count()
		out["ground"] = fx.weapons.ground_count()
		out["beams"] = fx.weapons.beam_count()
		out["ms_sprites"] = int(fx.sprites.get("process_usec") if fx.sprites.get("process_usec") != null else 0) / 1000.0
		out["ms_weapons"] = int(fx.weapons.get("process_usec") if fx.weapons.get("process_usec") != null else 0) / 1000.0
	if movers != null:
		out["ms_creatures"] = int(movers.creatures.get("process_usec") if movers.creatures.get("process_usec") != null else 0) / 1000.0
		# Movers by kind (movers.gd's own loop, robots' buffers, vehicles' rigs) and how many attack.
		out["ms_movers"] = movers.process_usec / 1000.0
		out["ms_robots"] = movers.robots.draw_usec / 1000.0
		out["ms_vehicles"] = movers.vehicles.process_usec / 1000.0
		out["robots"] = movers.robots.count()
		out["attacking"] = int(movers.creatures.get("attacking") if movers.creatures.get("attacking") != null else 0)
		var parts = movers.creatures.get("parts_usec")
		if parts is Dictionary:
			for k in parts:
				out["ms_cr_" + str(k)] = int(parts[k]) / 1000.0
		out["cr_layers"] = int(movers.creatures.get("layers_seen") if movers.creatures.get("layers_seen") != null else 0)
	if _unload_census:
		_unload_counts(out)
	return out


## The unload census (--probe-unload): cheap counts every frame, the walk of what is drawn every
## UNLOAD_CENSUS_FRAMES frames (the frame that walked has "census_ms").
func _unload_counts(out: Dictionary) -> void:
	out["t_turn"] = snappedf(_elapsed - _turned_at, 0.001) if _turned_at >= 0.0 else -1.0
	out["u_chunks"] = world.chunks.size()
	var sun_l = world.get("sun")
	if sun_l is DirectionalLight3D:
		var sl := sun_l as DirectionalLight3D
		out["sun"] = [snappedf(sl.directional_shadow_max_distance, 0.1), int(sl.directional_shadow_mode), snappedf(sl.directional_shadow_split_1, 0.01),
			snappedf(sl.directional_shadow_split_2, 0.01), snappedf(sl.directional_shadow_split_3, 0.01)]
	out["u_casters"] = int(world.get("shadow_casters"))
	var fc = world.far_chunks
	if fc != null:
		# Far merging's queues: [decide pass left, asked, gathering, waiting, merging, bakes queued + running]
		out["u_far_q"] = [(fc.get("_pass_todo") as Array).size() - int(fc.get("_pass_next")), (fc.get("_asked") as Array).size(),
			(fc.get("_collecting") as Array).size(), (fc.get("_waiting") as Array).size(), (fc.get("_merging") as Array).size(),
			(fc.get("_bake_queue") as Array).size() + (fc.get("_baking") as Array).size()]
		var snap := preload("res://scripts/world/frame_budget.gd").snapshot()
		for k in ["far_decide", "far_collect", "far_install", "lods", "unload"]:
			if snap.has(k):
				out["fb_" + k] = snap[k]
		out["fb_pool"] = snap["pool"]
	out["u_warm"] = (world.get("_warm") as Dictionary).size()
	out["u_unloaded"] = (world.get("_unloaded") as Array).size()
	out["u_unloaded_drawn"] = world.unloaded_drawn()
	var bc = world.behind_cull
	out["u_bc_hidden"] = bc.hidden_count()
	out["u_bc_to_hide"] = (bc.get("_to_hide") as Dictionary).size()
	out["u_bc_to_show"] = (bc.get("_to_show") as Dictionary).size()
	for k in ["u_fast_hidden", "u_fast_freeing"]:
		var v = world.get(k)
		if v != null:
			out[k] = int(v)
	var vis := 0
	var past := 0
	var sq: Rect2i = world.square_chunks()
	for c: Vector2i in world.chunks:
		if (world.chunks[c] as Node3D).visible:
			vis += 1
			if sq.size.x > 0 and not sq.has_point(c):
				past += 1
	out["u_chunks_drawn"] = vis
	out["u_past_drawn"] = past  # drawn past the square (the render distance)
	if not _census_walk:
		return
	if Engine.get_process_frames() % UNLOAD_CENSUS_FRAMES == 0 or _census_last.is_empty():
		var t0 := Time.get_ticks_usec()
		_census_last = _drawn_census()
		_census_last["census_ms"] = (Time.get_ticks_usec() - t0) / 1000.0
		out["census_ms"] = _census_last["census_ms"]
	for k in _census_last:
		if k != "census_ms":
			out[k] = _census_last[k]


## What is drawn now: instances (a MultiMesh's visible ones, 1 a mesh) in the camera's view, outside
## it, and past the render distance (further from the focus than the square of loaded chunks), with
## the outside ones by the world's child they hang under.
func _drawn_census() -> Dictionary:
	var cam := get_viewport().get_camera_3d()
	if cam == null:
		return {}
	var planes: Array[Plane] = cam.get_frustum()
	var probe_pt := cam.global_position - cam.global_transform.basis.z * 10.0
	var flip := 1.0
	for pl in planes:
		if pl.is_point_over(probe_pt):
			flip = -1.0  # (planes facing in)
			break
	var f: Vector2 = world.focus()
	var reach := (float(world.view_radius) + 0.5) * 32.0
	var in_inst := 0
	var out_inst := 0
	var out_nodes := 0
	var far_inst := 0
	var by: Dictionary = {}
	var tri_by: Dictionary = {}
	var cast_by: Dictionary = {}
	var dc_by: Dictionary = {}
	var root: Node = world.get_parent()
	var stack: Array = [[root, ""]]
	while not stack.is_empty():
		var e: Array = stack.pop_back()
		var n: Node = e[0]
		var tag: String = e[1]
		for ch in n.get_children():
			if ch is Node3D:
				if not (ch as Node3D).visible:
					continue
				var t := tag if tag != "" else str(ch.name)
				if t.begins_with("@"):
					t = ch.get_class()
				if ch is GeometryInstance3D:
					var gi := ch as GeometryInstance3D
					var count := 1
					if gi is MultiMeshInstance3D:
						var mm := (gi as MultiMeshInstance3D).multimesh
						if mm == null:
							count = 0
						else:
							count = mm.visible_instance_count if mm.visible_instance_count >= 0 else mm.instance_count
					if count > 0 and gi.cast_shadow != GeometryInstance3D.SHADOW_CASTING_SETTING_OFF:
						var smesh: Mesh = (gi as MultiMeshInstance3D).multimesh.mesh if gi is MultiMeshInstance3D else (gi as MeshInstance3D).mesh if gi is MeshInstance3D else null
						var ssub := t + "/" + str(gi.name).left(14)
						cast_by[ssub] = int(cast_by.get(ssub, 0)) + _mesh_tris(smesh) * count
					if count > 0:
						var box: AABB = gi.global_transform * gi.get_aabb()
						var outside := false
						for pl in planes:
							var nrm := pl.normal * flip
							var d := pl.d * flip
							# The box's corner furthest against the plane's normal.
							var p := box.position + Vector3(box.size.x if nrm.x < 0.0 else 0.0, box.size.y if nrm.y < 0.0 else 0.0, box.size.z if nrm.z < 0.0 else 0.0)
							if nrm.dot(p) > d:
								outside = true
								break
						if outside:
							out_inst += count
							out_nodes += 1
							by[t] = int(by.get(t, 0)) + count
						else:
							in_inst += count
							var mesh: Mesh = (gi as MultiMeshInstance3D).multimesh.mesh if gi is MultiMeshInstance3D else (gi as MeshInstance3D).mesh if gi is MeshInstance3D else null
							var tris := _mesh_tris(mesh)
							var sub := t + "/" + str(gi.get_parent().name if gi.get_parent() != null and t != str(gi.get_parent().name) else gi.name).left(14)
							tri_by[sub] = int(tri_by.get(sub, 0)) + tris * count
							var dkey := t + "/" + _digitless(str(gi.name))
							dc_by[dkey] = int(dc_by.get(dkey, 0)) + (mesh.get_surface_count() if mesh != null else 1)
						var cen := box.get_center()
						var gap := maxf(absf(cen.x - f.x) - box.size.x * 0.5, absf(cen.z - f.y) - box.size.z * 0.5)
						if gap > reach and box.size.x < 2000.0:
							far_inst += count
				stack.append([ch, t])
			elif not (ch is CanvasItem) and not (ch is CanvasLayer):
				stack.append([ch, tag])
	var nat := RenderStats.probes_native()
	var top: Array = nat.sort_top_counts(by, 6)
	var tri_top: Array = nat.sort_top_counts(tri_by, 8)
	var cast_top: Array = nat.sort_top_counts(cast_by, 8)
	var cast_total := 0
	for k in cast_by:
		cast_total += int(cast_by[k])
	var tri_total := 0
	for k in tri_by:
		tri_total += int(tri_by[k])
	var dc_total := 0
	for k in dc_by:
		dc_total += int(dc_by[k])
	var dc_top: Array = nat.sort_top_counts(dc_by, 10)
	var zs: Dictionary = world.far_chunks.zoom_state() if world.far_chunks != null and world.far_chunks.has_method("zoom_state") else {}
	return {"c_zoom": zs, "c_fade": OpaqueFade.stats(), "c_by_cam": world.lod_by_camera, "c_cam_d": snappedf(ViewPriority.camera_zoom_distance(cam, f), 0.1),
		"c_in_tris": tri_total, "c_in_dc": dc_total, "c_lines": get_viewport().get_visible_rect().size.y,
		"c_in_dc_by": dc_top, "c_cast_tris": cast_total, "c_cast_by": cast_top, "c_in": in_inst, "c_out": out_inst, "c_out_nodes": out_nodes, "c_far": far_inst, "c_out_by": top, "c_in_tris_by": tri_top}


var _tris_cache := {}


static func _digitless(n: String) -> String:
	return RenderStats.probes_native().digitless(n)


## Triangles in `mesh`'s surfaces (its full detail), cached by the mesh.
func _mesh_tris(mesh: Mesh) -> int:
	if mesh == null:
		return 0
	var id := mesh.get_instance_id()
	if _tris_cache.has(id):
		return int(_tris_cache[id])
	var n := 0
	if mesh is ArrayMesh or mesh is PrimitiveMesh:
		for i in mesh.get_surface_count():
			var arr := mesh.surface_get_arrays(i)
			var idx = arr[Mesh.ARRAY_INDEX]
			n += (idx.size() if idx != null else (arr[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()) / 3
	_tris_cache[id] = n
	return n


func _step_variant(delta: float) -> void:
	_variant_time += delta
	# A preset changes the view distance: chunks come and go for a while first.
	var settle := VARIANT_SETTLE * (4.0 if _variant >= 0 and str(_variant_list[_variant]).begins_with("preset") else 1.0)
	# The screenshot reads the frame back from the GPU, a slow frame: taken before measuring.
	if _variant >= 0 and _variant_time > settle - 0.5 and not _shot and _shots_dir != "":
		_shot = true
		var img := get_viewport().get_texture().get_image()
		img.save_png(_shots_dir.path_join("%02d-%s.png" % [_variant, str(_variant_list[_variant]).replace(" ", "_").replace("+", "_").replace("/", "_")]))
	if _variant >= 0 and _variant_time > settle and _frames.size() > 0:
		_variant_frames.append(_frames[_frames.size() - 1])
	if _variant >= 0 and _variant_time < settle + VARIANT_MEASURE:
		return
	if _variant >= 0:
		var s := summarize(_variant_frames)
		var col := func(k: int) -> Array: return _variant_frames.filter(func(r: Array) -> bool: return r.size() > 20).map(func(r: Array) -> float: return float(r[20][k]))
		_variant_results.append([_variant_list[_variant], s["p50"], s["p99"], s["gpu_p50"], s["render_cpu_p50"], s["draw_calls_p50"], s["primitives_p50"],
			pct(col.call(0), 0.5), pct(col.call(1), 0.5), pct(col.call(2), 0.5), pct(col.call(3), 0.5), world.shadow_casters])
		_variant_steps.append([_variant_list[_variant], _step_medians(_variant_frames)])
		_set_variant(_variant_list[_variant], false)
	_variant += 1
	if _variant == 0:
		_census()
	_variant_time = 0.0
	_variant_frames = []
	_shot = false
	if _variant >= _variant_list.size():
		for r in _variant_results:
			print("VARIANT %-34s frame p50 %5.1f p99 %5.1f ms | gpu p50 %5.2f ms | render cpu p50 %5.2f ms | draw calls %d | primitives %d | view draws %d prims %d | shadow draws %d prims %d | casting chunks %d" % r)
		for r in _variant_steps:
			if not (r[1] as Dictionary).is_empty():
				print("VARIANT GPU %-30s %s" % [r[0], JSON.stringify(r[1])])
		_leg = _route.size()
		return
	_set_variant(_variant_list[_variant], true)


## Each render step's GPU time, median over these frames (--gpu-profile; {} without it): steps over 0.05 ms.
func _step_medians(frames: Array) -> Dictionary:
	return RenderStats.probes_native().step_medians(frames)


## The models in the loaded chunks by triangles drawn at full detail (instances x triangles).
func _census() -> void:
	const ModelLibrary := preload("res://scripts/world/model_library.gd")
	var names := {}
	for model in ModelLibrary._cache:
		if ModelLibrary._cache[model] != null:
			names[ModelLibrary._cache[model]] = model
	var by := {}
	var planes := get_viewport().get_camera_3d().get_frustum()
	for cv in world.chunks.values():
		var box := AABB(Vector3(cv.coord.x * 32.0, 0.0, cv.coord.y * 32.0), Vector3(32, 16, 32))
		var seen := true
		for p: Plane in planes:
			var inner := Vector3(box.position.x if p.normal.x > 0.0 else box.end.x, box.position.y if p.normal.y > 0.0 else box.end.y,
				box.position.z if p.normal.z > 0.0 else box.end.z)
			seen = seen and not p.is_point_over(inner)
		if not seen:
			continue
		for mmi in cv._instances:
			if mmi.multimesh == null or mmi.multimesh.mesh == null or not mmi.visible:
				continue
			var mesh: Mesh = mmi.multimesh.mesh
			var tris := 0
			for i in mesh.get_surface_count():
				var arrays: Array = preload("res://scripts/world/model_lods.gd").arrays_of(mesh, i) if mesh.has_meta(&"f3d_arrays") else []
				if not arrays.is_empty():
					var idx = arrays[Mesh.ARRAY_INDEX]
					tris += (idx as PackedInt32Array).size() / 3 if idx != null else (arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array).size() / 3
			var key := str(names.get(mesh, ""))
			if key == "":
				var mat: Material = mmi.material_override if mmi.material_override != null else mesh.surface_get_material(0)
				key = "%s/%s/%s" % [mesh.get_class(), mesh.resource_name, mat.resource_name if mat != null else "-"]
			var e: Array = by.get(key, [0, tris])
			e[0] += mmi.multimesh.visible_instance_count if mmi.multimesh.visible_instance_count >= 0 else mmi.multimesh.instance_count
			by[key] = e
	var rows := by.keys().map(func(k) -> Array: return [k, by[k][0], by[k][1], by[k][0] * by[k][1]])
	rows.sort_custom(func(a: Array, b: Array) -> bool: return a[3] > b[3])
	for r in rows.slice(0, 25):
		print("CENSUS (chunks in view) %-34s instances %6d x %6d triangles = %9d" % r)


## The sun's shadow atlas and soft filter as sun_shadows.gd set them (Godot can't be asked).
func _atlas_now() -> int:
	var fitter: Node = world.get_parent().get_node_or_null("SunShadows")
	if fitter == null:
		return Settings.shadow_size()
	if fitter.legacy:
		return int(fitter.LEGACY_ATLAS[fitter.quality])
	return int(fitter.atlas) if int(fitter.atlas) > 0 else int(fitter.spec["atlas"])


func _soft_now() -> int:
	var fitter: Node = world.get_parent().get_node_or_null("SunShadows")
	if fitter == null or fitter.legacy:
		return RenderingServer.SHADOW_QUALITY_SOFT_LOW
	return int(fitter.filter_now())


## "soft hard / very_low / low / medium / high / ultra": Godot's soft filter for this step, put back
## after. Through sun_shadows.gd when it fits the shadows, so the fitted blur is worked out for this
## filter's radius, not the preset's (else a radius-2 filter kept a blur meant for radius 3: another
## edge). Whether it took.
func _filter_variant(fitter: Node, name: String, on: bool) -> bool:
	if not name.begins_with("soft "):
		return false
	var q := ["hard", "very_low", "low", "medium", "high", "ultra"].find(name.get_slice(" ", 1))
	if fitter != null and not fitter.legacy:
		fitter.set_filter_override(q if on else -1)
		var sun: DirectionalLight3D = fitter.sun
		if sun != null:
			print("VARIANT %s %s: filter %d, blur %.3f, texels a tile %.1f" % [name, "on" if on else "off",
				int(fitter.filter_now()), sun.shadow_blur, float(fitter.texels)])
	else:
		RenderingServer.directional_soft_shadow_filter_set_quality(q if on else int(_base.get("soft", RenderingServer.SHADOW_QUALITY_SOFT_LOW)))
	return true


## "sun size <degrees>", "pancake <tiles>", "blur <x>", "edge <tiles>": sun_shadows.gd's soft shadows
## for this step (the sun's size, PCSS when above 0; the PCSS pancake; a fixed blur in place of the
## fitted one, 0 fitted; the edge's radius on the ground), each put back after. Whether it took.
func _soft_variant(fitter: Node, name: String, on: bool) -> bool:
	const SunShadows := preload("res://scripts/world/sun_shadows.gd")
	var keys := {"sun size ": "sun_size", "pancake ": "pancake", "blur ": "blur_override", "edge ": "edge"}
	for prefix: String in keys:
		if not name.begins_with(prefix):
			continue
		if fitter == null:
			return true
		var key: String = keys[prefix]
		var value := float(name.substr(prefix.length()))
		if not _base.has(key):
			_base[key] = SunShadows.pcss_pancake if key == "pancake" else float(fitter.get(key))
		var v: float = value if on else float(_base[key])
		if key == "pancake":
			SunShadows.pcss_pancake = maxf(v, 0.1)
		else:
			fitter.set(key, v)
		fitter.apply_atlas(false)
		fitter._fit(true)
		fitter.apply_soft(true)
		var sun: DirectionalLight3D = world.sun
		print("VARIANT %s %s: sun size %.2f, blur %.3f, pancake %.1f, texels a tile %.1f" % [name, "on" if on else "off",
			sun.light_angular_distance, sun.shadow_blur, sun.directional_shadow_pancake_size, float(fitter.texels)])
		return true
	return false


func _set_variant(name: String, on: bool) -> void:
	var sun: DirectionalLight3D = world.sun
	var env: Environment = get_viewport().find_world_3d().environment
	if _base.is_empty():
		_base = {"distance": sun.directional_shadow_max_distance, "mode": sun.directional_shadow_mode, "blend": sun.directional_shadow_blend_splits,
			"split1": sun.directional_shadow_split_1, "split2": sun.directional_shadow_split_2, "split3": sun.directional_shadow_split_3,
			"fade": sun.directional_shadow_fade_start, "ssao": env.ssao_enabled, "atlas": _atlas_now(),
			"shadows": sun.shadow_enabled, "soft": _soft_now(),
			"lod": str(Settings.get_value("graphics", "lod_quality"))}
	var fitter: Node = world.get_parent().get_node_or_null("SunShadows")
	# The variants that set the sun's shadows themselves: the fitting (sun_shadows.gd) waits meanwhile.
	for prefix in ["shadow distance ", "shadow 2 splits", "shadow 4 splits", "splits ", "blend splits", "no blend splits"]:
		if name.begins_with(prefix) and fitter != null:
			fitter.set_process(not on and not fitter.legacy)
	# "a+b": both at once.
	if name.contains("+"):
		var parts := Array(name.split("+"))
		if not on:
			parts.reverse()
		for part: String in parts:
			_set_variant(part.strip_edges(), on)
		return
	# "fit [quality] key=value ...": sun_shadows.gd fitting the shadows to the view with that
	# quality's settings (high when none is named), these changed.
	if name.begins_with("fit"):
		if fitter == null:
			return
		if on:
			var words := Array(name.split(" ", false)).slice(1)
			var q: String = words.pop_front() if not words.is_empty() and fitter.QUALITY.has(words[0]) else "high"
			var s: Dictionary = (fitter.spec_for(q) as Dictionary).duplicate()
			for kv: String in words:
				s[kv.get_slice("=", 0)] = float(kv.get_slice("=", 1))
			fitter.apply_spec(s)
			fitter.set_process(true)
		else:
			fitter.apply_quality(fitter.quality)
		return
	# "legacy render": the shadows and levels of detail as they were before sun_shadows.gd
	# (--legacy-render for a whole run).
	if name == "legacy render":
		const ModelLods := preload("res://scripts/world/model_lods.gd")
		if fitter == null:
			return
		if on:
			fitter.apply_legacy()
			get_viewport().mesh_lod_threshold = float(ModelLods.LEGACY_THRESHOLDS.get(str(_base["lod"]), 2.0))
		else:
			fitter.apply_quality(fitter.quality)
			ModelLods.apply_quality(str(_base["lod"]), get_viewport())
		return
	# The Level of detail setting's two parts on their own: the view's pixels of error, and the far
	# shadow stand-ins' lod_bias.
	if name.begins_with("lod threshold "):
		if not _base.has("threshold"):
			_base["threshold"] = get_viewport().mesh_lod_threshold
		get_viewport().mesh_lod_threshold = float(name.get_slice(" ", 2)) if on else float(_base["threshold"])
		return
	if name.begins_with("lod bias "):
		const ModelLods := preload("res://scripts/world/model_lods.gd")
		if not _base.has("bias"):
			_base["bias"] = ModelLods.lod_bias
		ModelLods.lod_bias = float(name.get_slice(" ", 2)) if on else float(_base["bias"])
		return
	# "lod lines 0": levels of detail, shadow stand-ins and SSAO counted in every real line, as before
	# 0.2.1; "lod lines 1080" on 1080 (model_lods.gd max_lines).
	if name.begins_with("lod lines "):
		const ModelLods := preload("res://scripts/world/model_lods.gd")
		if not _base.has("lines"):
			_base["lines"] = ModelLods.max_lines
		ModelLods.max_lines = float(name.get_slice(" ", 2)) if on else float(_base["lines"])
		ModelLods.fit_lines(get_viewport())
		return
	if name.begins_with("shadow distance "):
		sun.directional_shadow_max_distance = float(name.get_slice(" ", 2)) if on else float(_base["distance"])
		return
	# sun_shadows.gd's --soft-shadow-atlas for this step ("soft shadow atlas 0": the quality's own map,
	# as before it was on by default; 4096: at most 4096) while the sun has an angular size (a look's soft
	# shadows); nothing changes without one.
	if name.begins_with("soft shadow atlas "):
		if fitter != null:
			const SunShadows := preload("res://scripts/world/sun_shadows.gd")
			if not _base.has("soft_cap"):
				_base["soft_cap"] = SunShadows.soft_atlas_cap
			SunShadows.soft_atlas_cap = maxi(int(name.get_slice(" ", 3)), 0) if on else int(_base["soft_cap"])
			fitter.apply_atlas(true)
			print("VARIANT %s: atlas %d" % [name, fitter.atlas])
		return
	if name.begins_with("shadow atlas "):
		RenderingServer.directional_shadow_atlas_set_size(int(name.get_slice(" ", 2)) if on else int(_base["atlas"]), true)
		return
	if name.begins_with("splits "):  # "splits 0.05/0.15/0.4": the split distances as fractions
		var f := name.get_slice(" ", 1).split("/")
		sun.directional_shadow_split_1 = float(f[0]) if on else float(_base["split1"])
		sun.directional_shadow_split_2 = float(f[1]) if on and f.size() > 1 else float(_base["split2"])
		sun.directional_shadow_split_3 = float(f[2]) if on and f.size() > 2 else float(_base["split3"])
		return
	if _soft_variant(fitter, name, on):
		return
	if _filter_variant(fitter, name, on):
		return
	if name.ends_with(" no shadow"):
		if not on:
			for node in _uncast:
				if is_instance_valid(node):
					(node as GeometryInstance3D).cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
			_uncast.clear()
			if name.begins_with("terrain") or name.begins_with("far chunks"):
				world._shadow_key = []
			return
		var game: Node = world.get_parent()
		var roots: Array = []
		match name.trim_suffix(" no shadow"):
			"arms": roots = [game.get_node_or_null("InserterArms")]
			"items": roots = [game.get_node_or_null("BeltItems"), game.get_node_or_null("GroundItems")]
			"wires": roots = [game.get_node_or_null("Wires")]
			"movers": roots = [game.get_node_or_null("Movers")]
			"terrain":
				for cv in world.chunks.values():
					if cv._terrain != null and cv._terrain.cast_shadow != GeometryInstance3D.SHADOW_CASTING_SETTING_OFF:
						cv._terrain.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
						_uncast.append(cv._terrain)
			"far chunks":
				for cv in world.chunks.values():
					if cv.shadow_tier == preload("res://scripts/world/chunk_view.gd").SHADOWS_FAR:
						cv.set_shadow_tier(preload("res://scripts/world/chunk_view.gd").SHADOWS_NONE)
		for root in roots:
			if root == null:
				continue
			for node in root.find_children("*", "GeometryInstance3D", true, false):
				if (node as GeometryInstance3D).cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_ON:
					(node as GeometryInstance3D).cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
					_uncast.append(node)
		print("VARIANT %s: %d nodes stop casting" % [name, _uncast.size()])
		return
	match name:
		"leaf atlas off":  # the shader's own leaves on every tree (nature_looks.gd), the atlas's cost
			NatureLooks.show_atlas(not on)
		"ssao off":
			env.ssao_enabled = not on
		"ssil off":
			if not _base.has("ssil"):
				_base["ssil"] = env.ssil_enabled
			env.ssil_enabled = false if on else bool(_base["ssil"])
		"ssil on":
			if not _base.has("ssil"):
				_base["ssil"] = env.ssil_enabled
			env.ssil_enabled = true if on else bool(_base["ssil"])
		"taa on", "taa off":
			var vp := get_viewport()
			if not _base.has("taa"):
				_base["taa"] = vp.use_taa
			vp.use_taa = (name == "taa on") if on else bool(_base["taa"])
		"grade off":
			const Looks := preload("res://scripts/world/looks.gd")
			if Looks.active != null:
				for n: MeshInstance3D in Looks.active._pass_nodes:
					if is_instance_valid(n):
						n.visible = not on
		"ssao low":
			RenderingServer.environment_set_ssao_quality(RenderingServer.ENV_SSAO_QUALITY_LOW if on else RenderingServer.ENV_SSAO_QUALITY_MEDIUM, true, 0.5, 2, 50.0, 300.0)
		"ssao very low":
			RenderingServer.environment_set_ssao_quality(RenderingServer.ENV_SSAO_QUALITY_VERY_LOW if on else RenderingServer.ENV_SSAO_QUALITY_MEDIUM, true, 0.5, 2, 50.0, 300.0)
		"ssao full size":
			RenderingServer.environment_set_ssao_quality(RenderingServer.ENV_SSAO_QUALITY_MEDIUM, not on, 0.5, 2, 50.0, 300.0)
		"ssao on":
			env.ssao_enabled = on or bool(_base["ssao"])
		"ssao factorio":  # Zenith's own SSAO (Settings.apply_ssao), on
			Settings.apply_ssao(env, on or bool(_base["ssao"]))
		"ssao factorio low":  # the same at low quality
			Settings.apply_ssao(env, on or bool(_base["ssao"]))
			if on:
				RenderingServer.environment_set_ssao_quality(RenderingServer.ENV_SSAO_QUALITY_LOW, true, 0.5, 2, Settings.SSAO_FADE.x, Settings.SSAO_FADE.y)
		"contact off":  # contact shading's rings (contact_shade.gd)
			preload("res://scripts/world/contact_shade.gd").set_enabled(not on, world.chunks.values())
		"shadow 4 splits":
			sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS if on else int(_base["mode"])
		"blend splits":
			sun.directional_shadow_blend_splits = on or bool(_base["blend"])
		"no blend splits":
			sun.directional_shadow_blend_splits = not on and bool(_base["blend"])
		"lod high":
			Settings.set_value("graphics", "lod_quality", "high" if on else str(_base["lod"]), false)
		"shadows off":
			sun.shadow_enabled = not on and bool(_base["shadows"])
		"shadow atlas 4096":
			RenderingServer.directional_shadow_atlas_set_size(4096 if on else Settings.shadow_size(), true)
		"shadow distance 100":
			sun.directional_shadow_max_distance = 100.0 if on else 150.0
		"shadow 2 splits":
			sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_2_SPLITS if on else int(_base["mode"])
		"hard shadows":
			RenderingServer.directional_soft_shadow_filter_set_quality(RenderingServer.SHADOW_QUALITY_HARD if on else int(_base["soft"]))
		# Godot's depth pre-pass, where nothing forces it (SSAO does). Measures nothing useful: in a
		# running game it stops the terrain and models being drawn at all (seen in 4.7.2); set
		# rendering/driver/depth_prepass/enable in an override.cfg for a whole run instead.
		"prepass off":
			ProjectSettings.set_setting("rendering/driver/depth_prepass/enable", not on)
		# AMD FSR 2.2 (Viewport.SCALING_3D_MODE_FSR2) at the scale given, or the current one for plain "fsr2".
		# It replaces TAA, MSAA and screen-space AA, so those are saved and held off while it is on.
		"fsr2", "fsr2 0.5", "fsr2 0.67", "fsr2 0.75", "fsr2 1.0":
			var vp := get_viewport()
			if not _base.has("scale"):
				_base["scale"] = vp.scaling_3d_scale
				_base["scale_mode"] = vp.scaling_3d_mode
			if not _base.has("fsr2_aa"):
				_base["fsr2_aa"] = [vp.use_taa, vp.msaa_3d, vp.screen_space_aa, vp.fsr_sharpness]
			if on:
				vp.use_taa = false
				vp.msaa_3d = Viewport.MSAA_DISABLED
				vp.screen_space_aa = Viewport.SCREEN_SPACE_AA_DISABLED
				vp.scaling_3d_mode = Viewport.SCALING_3D_MODE_FSR2
				vp.fsr_sharpness = Settings.fsr_sharpness_value()
				if name != "fsr2":
					vp.scaling_3d_scale = float(name.get_slice(" ", 1))
			else:
				var saved: Array = _base["fsr2_aa"]
				vp.scaling_3d_mode = int(_base["scale_mode"]) as Viewport.Scaling3DMode
				vp.scaling_3d_scale = float(_base["scale"])
				vp.use_taa = bool(saved[0])
				vp.msaa_3d = int(saved[1]) as Viewport.MSAA
				vp.screen_space_aa = int(saved[2]) as Viewport.ScreenSpaceAA
				vp.fsr_sharpness = float(saved[3])
			var looks_fsr2 = load("res://scripts/world/looks.gd")
			if looks_fsr2.active != null:
				looks_fsr2.active.sync_pre_aa(vp)
		"render scale 0.5", "render scale 0.75", "fsr 0.5", "fsr 0.75":
			var vp := get_viewport()
			if not _base.has("scale"):
				_base["scale"] = vp.scaling_3d_scale
				_base["scale_mode"] = vp.scaling_3d_mode
			if on:
				var s := 0.5 if name.ends_with("0.5") else 0.75
				vp.scaling_3d_mode = Viewport.SCALING_3D_MODE_FSR if name.begins_with("fsr") else Viewport.SCALING_3D_MODE_BILINEAR
				vp.scaling_3d_scale = s
			else:
				vp.scaling_3d_mode = int(_base["scale_mode"]) as Viewport.Scaling3DMode
				vp.scaling_3d_scale = float(_base["scale"])
		"fxaa off":
			get_viewport().screen_space_aa = Viewport.SCREEN_SPACE_AA_DISABLED if on else Viewport.SCREEN_SPACE_AA_FXAA
		"clouds off":
			Settings.set_value("graphics", "clouds", not on, false)
		"minimap hidden", "alerts hidden", "quickbar hidden", "entity info hidden":
			var script_name: String = {"minimap hidden": "minimap.gd", "alerts hidden": "alerts.gd", "quickbar hidden": "quickbar.gd",
				"entity info hidden": "entity_info.gd"}[name]
			for c in get_tree().root.find_children("*", "CanvasItem", true, false):
				var sc: Script = c.get_script()
				if sc != null and sc.resource_path.get_file() == script_name:
					(c as CanvasItem).visible = not on
		"ui hidden":
			for c in get_tree().root.find_children("*", "CanvasLayer", true, false):
				(c as CanvasLayer).visible = not on
		"lod low":
			Settings.set_value("graphics", "lod_quality", "low" if on else str(_base["lod"]), false)
		"decoratives off":
			Settings.set_value("graphics", "decoratives", not on, false)
		"relief off":  # the ground's bumps and crevices (terrain.gdshader ground_relief)
			const Visuals := preload("res://scripts/world/visuals.gd")
			if on:
				Visuals.set_terrain_param(&"ground_relief", false)
			else:
				Visuals.set_ground_relief(str(_base["lod"]) != "low")
		"tree shadows off":
			const ModelLibrary := preload("res://scripts/world/model_library.gd")
			var tree_meshes := {}
			for model in ModelLibrary._cache:
				var m = ModelLibrary._cache[model]
				if m is Mesh and (str(model).begins_with("tree-") or str(model).begins_with("dead-") or str(model).begins_with("dry-")):
					tree_meshes[m] = true
			for cv in world.chunks.values():
				for pair in cv._shadow_pairs:
					if tree_meshes.has((pair[0] as MultiMeshInstance3D).multimesh.mesh):
						(pair[1] as MultiMeshInstance3D).visible = not on
				for mmi in cv._instances:
					if mmi.multimesh != null and tree_meshes.has(mmi.multimesh.mesh) and on:
						mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			if not on:
				for cv in world.chunks.values():
					cv._apply_shadows()
		"preset low", "preset medium", "preset ultra":
			Settings.apply_preset(name.trim_prefix("preset ") if on else "high")
		"trees hidden", "walls hidden", "belts hidden", "all belts hidden", "inserters hidden", "terrain hidden", "entities hidden":
			const ModelLibrary := preload("res://scripts/world/model_library.gd")
			if not on:
				for node in _hidden:
					if is_instance_valid(node):
						(node as GeometryInstance3D).visible = true
				_hidden.clear()
				return
			var trees := {}
			var prefixes: Array = {"trees hidden": ["tree-", "dead-", "dry-"], "walls hidden": ["stone-wall"], "belts hidden": ["transport-belt"],
				"all belts hidden": ["transport-belt", "fast-transport-belt", "express-transport-belt", "turbo-transport-belt", "underground-belt",
					"fast-underground-belt", "express-underground-belt", "turbo-underground-belt"],
				"inserters hidden": ["inserter", "burner-inserter", "fast-inserter", "long-handed-inserter", "bulk-inserter", "stack-inserter"]}.get(name, [])
			for model in ModelLibrary._cache:
				for prefix: String in prefixes:
					if str(model).begins_with(prefix):
						trees[ModelLibrary._cache[model]] = true
			for cv in world.chunks.values():
				var nodes: Array = []
				if name == "terrain hidden":
					nodes = [cv._terrain] if cv._terrain != null else []
				else:
					for mmi in cv._instances:
						if name == "entities hidden" or (mmi.multimesh != null and trees.has(mmi.multimesh.mesh)):
							nodes.append(mmi)
				for node: GeometryInstance3D in nodes:
					if node.visible:
						node.visible = false
						_hidden.append(node)
			print("VARIANT %s hides %d nodes (%d meshes matched)" % [name, _hidden.size(), trees.size()])


## This frame's subtrees taking over SEGMENT_MIN_MS: {name: ms}. A marker sits right after its
## subtree, so the time from the marker before it (in time) to it is that subtree's; "before" is
## everything up to the first marker (autoloads such as Bridge, and main itself).
## --probe-fine: subtrees over 0.005 ms, kept to 0.01 ms (an average frame's breakdown), not only
## those over 0.1 ms.
var SEGMENT_MIN_MS := 0.005 if Switches.has("--probe-fine") else 0.1


func _segments() -> Dictionary:
	var raw: Array = []
	for e: Array in _marks:
		if is_instance_valid(e[0]):
			var mark: FrameStart = e[0]
			if mark.at >= _start.at:
				raw.append([mark.at, str(e[1])])
	return RenderStats.probes_native().segments_from_marks(raw, _start.at, SEGMENT_MIN_MS, _deep)


static func pct(a: Array, p: float) -> float:
	return RenderStats.probes_native().pct(a, p)


## The summary of a run's frames (also used by the UI test on made-up frames).
static func summarize(frames: Array) -> Dictionary:
	return RenderStats.probes_native().summarize_frames(frames)


## Every 5 seconds of the run: frame and script times, draw calls and the most of each thing alive,
## so a fight's cost shows as it builds up and after.
static func _print_windows(frames: Array) -> void:
	for line: String in RenderStats.probes_native().format_windows(frames):
		print(line)


## Route "shot": each second after the shot ended, its frames, the worst, those over 50 ms, the chunks
## still being let go at its end and the world's parts that took most of it (w_ keys, ms).
static func _print_seconds(frames: Array) -> void:
	for line: String in RenderStats.probes_native().format_seconds(frames):
		print(line)


func _finish() -> void:
	_done = true
	Probing.stamps_on = false
	var merged: Array = world.far_chunks.census()
	print("FAR merged chunks %d, %d triangles, %d far; worker %.0f ms, main %.0f ms" % [merged[0], merged[1], merged[2],
		world.far_chunks.worker_usec / 1000.0, world.far_chunks.main_usec / 1000.0])
	var seen: Array = world.far_chunks.view_census()
	print("FAR in view: %d merged meshes, %d surfaces of far chunks' own MultiMeshes, %d of near chunks'" % seen)
	for row: Array in world.far_chunks.models().slice(0, 25):
		print("FAR model %-36s instances %6d x %5d triangles = %8d" % [row[0], row[1], row[2], int(row[1]) * int(row[2])])
	var phases := {"load": summarize(_load_frames), "walk": summarize(_frames)}
	if not _shot_frames.is_empty():
		phases["shot"] = summarize(_shot_frames)
		_print_seconds(_frames)
	var lat: Array = world.drawn_latency
	var lstats: Dictionary = RenderStats.probes_native().compute_latency_stats(lat, _load_frames, _frames)
	print("STUTTER chunks drawn while walking %d: wanted to drawn p50 %.0f p99 %.0f worst %.0f ms; came within 2 chunks of the focus still not drawn %d, from then: p50 %.0f p99 %.0f worst %.0f ms; still not drawn at the end %d; overruns %s" % [
		int(lstats.get("lat_n", 0)), float(lstats.get("lat_p50", 0.0)), float(lstats.get("lat_p99", 0.0)), float(lstats.get("lat_worst", 0.0)),
		int(lstats.get("near_n", 0)), float(lstats.get("near_p50", 0.0)), float(lstats.get("near_p99", 0.0)), float(lstats.get("near_worst", 0.0)),
		world.undrawn(), JSON.stringify(preload("res://scripts/world/frame_budget.gd").overruns)])
	# The bridge's queue (bridge.gd _drain): messages read but not handled yet, and how long the oldest
	# of them had waited, each frame; and the frames whose slice was raised for it (--message-catchup).
	for phase in ["load", "walk"]:
		var ms_stats: Dictionary = lstats.get("load_msg" if phase == "load" else "walk_msg", {})
		print("STUTTER messages waiting %s: p50 %.0f p99 %.0f most %.0f; the oldest had waited p50 %.0f p99 %.0f most %.0f ms" % [
			phase, float(ms_stats.get("c50", 0.0)), float(ms_stats.get("c99", 0.0)), float(ms_stats.get("cmax", 0.0)),
			float(ms_stats.get("a50", 0.0)), float(ms_stats.get("a99", 0.0)), float(ms_stats.get("amax", 0.0))])
	print("STUTTER messages caught up (their whole slice for having waited over %d ms) in %d frames (--message-catchup %s)" % [
		Bridge.catchup_usec / 1000, int(preload("res://scripts/world/frame_budget.gd").catchups.get(&"messages", 0)), "on" if Bridge.message_catchup else "off"])
	var bi: Node = world.get_parent().get_node_or_null("BeltItems")
	var join := {"settled_s": snappedf(_settled_at, 0.01), "belt_load_done_s": snappedf(_belt_done_at, 0.01), "drawn_s": snappedf(_drawn_at, 0.01),
		"elapsed_s": snappedf(_elapsed, 0.01), "belt_stats": bi.stats.duplicate() if bi != null else {}, "belt_flags": bi.flags_text() if bi != null else ""}
	print("JOIN settled (chunks, terrain, models) at %.1f s, belt first load done at %.1f s, fully drawn at %.1f s (of %.1f s; -1: not yet)" % [
		_settled_at, _belt_done_at, _drawn_at, _elapsed])
	var pop_counters := {
		"ground_jumps": _pop_ground_jumps_total,
		"ground_jump_frames": _pop_ground_jump_frames,
		"ground_max_jump": snappedf(_pop_ground_max_jump, 0.001),
		"ground_threshold": POP_GROUND_THRESHOLD,
		"ground_spacing": POP_GROUND_SPACING,
		"ground_grid": POP_GROUND_HALF * 2 + 1,
	}
	var text := JSON.stringify({"summary": phases, "frames": _frames, "load_frames": _load_frames, "variants": _variant_results, "latency": lat,
		"frame_budget": "shared" if preload("res://scripts/world/frame_budget.gd").shared else "separate", "join": join,
		"setup": preload("res://scripts/debug/run_profile.gd").last, "engine": engine_record(), "legs": leg_names(),
		"world_view_radius": int(world.view_radius) if world != null else -1,
		"route_kind": _route_name, "pop_counters": pop_counters, "fly_speed": fly_speed, "clock": {"walk_from_s": snappedf(_walk_from, 0.01), "walk_to_s": snappedf(Time.get_ticks_usec() / 1000000.0, 0.01)}})
	var f := FileAccess.open(out_path, FileAccess.WRITE)
	if f != null:
		f.store_string(text)
		f.close()
	for phase in phases:
		var summary: Dictionary = phases[phase]
		print("STUTTER %s: frames %d | p50 %.1f p99 %.1f worst %.1f ms | over 16.7 ms %d, over 33 ms %d, over 50 ms %d | main ms total %s | in slow frames %s" % [
			phase, summary["frames"], summary["p50"], summary["p99"], summary["worst"], summary["over16"], summary["over33"], summary["over50"],
			JSON.stringify(summary["main_ms_total"]), JSON.stringify(summary["main_ms_in_frames_over_33"])])
		print("STUTTER %s: _process p50 %.2f p99 %.2f ms | render cpu p50 %.2f ms | gpu p50 %.2f p99 %.2f ms | draw calls p50 %d | primitives p50 %d" % [
			phase, summary["process_p50"], summary["process_p99"], summary["render_cpu_p50"], summary["gpu_p50"], summary["gpu_p99"],
			summary["draw_calls_p50"], summary["primitives_p50"]])
		print("STUTTER %s: _process by subtree in frames over 33 ms: %s" % [phase, JSON.stringify(summary["segments_in_frames_over_33"])])
		print("STUTTER %s worst frames [ms, models, lods, rebuild, terrain, handle, render cpu, gpu, models made, x, y, tick, all process, physics, {node: ms}, pipelines]:" % phase)
		for r in summary["worst_frames"].slice(0, 8):
			print("  ", JSON.stringify(r))
	_print_windows(_frames)
	var by_type: Array = Bridge.handle_usec.keys().map(func(k) -> Array: return [snappedf(Bridge.handle_usec[k] / 1000.0, 0.1), k])
	by_type.sort_custom(func(a: Array, b: Array) -> bool: return a[0] > b[0])
	print("STUTTER message handling by type, ms over the whole run: %s" % JSON.stringify(by_type.slice(0, 16)))
	const ModelLibrary := preload("res://scripts/world/model_library.gd")
	var slow := ModelLibrary.slowest.duplicate()
	slow.sort_custom(func(a: Array, b: Array) -> bool: return a[0] > b[0])
	var slow_msgs: Array = Bridge.slow_messages.duplicate()
	slow_msgs.sort_custom(func(a: Array, b: Array) -> bool: return a[0] > b[0])
	print("STUTTER messages over 8 ms to handle (ms, type, bytes), %d: %s" % [slow_msgs.size(), JSON.stringify(slow_msgs.slice(0, 15))])
	print("STUTTER messages over 8 ms by type: %s" % JSON.stringify(Bridge.slow_counts))
	var vmem_mb: float = float(_vmem_mb) if _rt_copy else Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED) / 1048576.0
	print("STUTTER memory: static %.0f MB, video %.0f MB" % [Performance.get_monitor(Performance.MEMORY_STATIC) / 1048576.0, vmem_mb])
	print("SLOWEST models made on the main thread (ms, name), %d over 2 ms:" % slow.size())
	for r in slow.slice(0, 12):
		print("  ", r)
	var lods: Array = preload("res://scripts/world/model_lods.gd").slowest.duplicate()
	lods.sort_custom(func(a: Array, b: Array) -> bool: return a[0] > b[0])
	print("SLOWEST level-of-detail finishes on the main thread (ms, model, surfaces, kind), %d over 2 ms: %s" % [lods.size(), JSON.stringify(lods.slice(0, 12))])
	# --probe-stay: the client goes on after the summary (a run harness ends it: belt_view_check's screenshots
	# and capture tail come after the probe's route).
	if _stay:
		print("STUTTER written to %s; staying (--probe-stay)" % out_path)
		return
	preload("res://scripts/menu/exit_guard.gd").arm()
	get_tree().quit()


static func _pipe_format_tag(fmt: int) -> String:
	var tag := ""
	if fmt & Mesh.ARRAY_FORMAT_VERTEX:
		tag += "V"
	if fmt & Mesh.ARRAY_FORMAT_NORMAL:
		tag += "N"
	if fmt & Mesh.ARRAY_FORMAT_TANGENT:
		tag += "T"
	if fmt & Mesh.ARRAY_FORMAT_COLOR:
		tag += "C"
	if fmt & Mesh.ARRAY_FORMAT_TEX_UV:
		tag += "U"
	if fmt & Mesh.ARRAY_FORMAT_TEX_UV2:
		tag += "U2"
	if fmt & (0xFFF << Mesh.ARRAY_FORMAT_CUSTOM_BASE):
		tag += "+CS"
	if fmt & Mesh.ARRAY_FORMAT_INDEX:
		tag += "+I"
	if fmt & Mesh.ARRAY_FLAG_COMPRESS_ATTRIBUTES:
		tag += "+COMP"
	return tag if tag != "" else "fmt0"


static func _pipe_mat_label(mat: Material) -> String:
	if mat == null:
		return "default"
	if mat is ShaderMaterial:
		var sh: Shader = (mat as ShaderMaterial).shader
		if sh == null:
			return "ShaderMaterial(null)"
		if sh.resource_path != "":
			return sh.resource_path.get_file()
		if sh.resource_name != "":
			return sh.resource_name
		return "dyn#%d" % sh.get_instance_id()
	return mat.get_class()


static func _pipe_shadow_tag(cs: GeometryInstance3D.ShadowCastingSetting) -> String:
	if cs == GeometryInstance3D.SHADOW_CASTING_SETTING_OFF:
		return "sh0"
	if cs == GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY:
		return "shO"
	if cs == GeometryInstance3D.SHADOW_CASTING_SETTING_DOUBLE_SIDED:
		return "sh2"
	return "sh1"


## Collects scene-side shader/material/vertex-format diagnostics ONLY on frames where `pipelines > 0`
## (zero work and zero allocations when `dp <= 0`, zero RenderingServer sync reads).
func _pipeline_spike_diag(dp: int, phases: Dictionary, root_override: Node = null) -> void:
	_pipe_spike_events += 1
	const PipelineWarm := preload("res://scripts/world/pipeline_warm.gd")
	const RenderWarm := preload("res://scripts/world/render_warm.gd")
	var pw_state: Dictionary = PipelineWarm.debug_state()
	var scan_root: Node = root_override
	if scan_root == null and world != null and is_instance_valid(world):
		scan_root = world.get_parent() if world.get_parent() != null else world
	var belt_tex := 0
	var new_hints: Array = []
	var scanned := 0
	if scan_root != null and is_instance_valid(scan_root):
		var bi: Node = scan_root.get_node_or_null("BeltItems")
		if bi != null:
			var cards: Variant = bi.get("cards")
			if cards != null:
				var rt: Variant = cards.get("record_tex")
				if rt != null:
					belt_tex = int(rt)
		var stack: Array[Node] = [scan_root]
		while not stack.is_empty() and scanned < MAX_DIAG_SCAN_NODES:
			var cur: Node = stack.pop_back()
			if not is_instance_valid(cur):
				continue
			if cur is Node3D and not (cur as Node3D).visible:
				continue
			scanned += 1
			if cur is GeometryInstance3D:
				var gi := cur as GeometryInstance3D
				var is_mm := gi is MultiMeshInstance3D
				var mm: MultiMesh = (gi as MultiMeshInstance3D).multimesh if is_mm else null
				var mesh: Mesh = mm.mesh if mm != null else ((gi as MeshInstance3D).mesh if gi is MeshInstance3D else null)
				if mesh != null:
					var sh_tag := _pipe_shadow_tag(gi.cast_shadow)
					var mode_tag := ("mm" + ("c" if mm != null and mm.use_colors else "")) if is_mm else "mi"
					var parent_name: String = str(gi.get_parent().name) if gi.get_parent() != null else ""
					var ctx := ("|v2" if belt_tex == 2 and parent_name.begins_with("Belt") else "")
					var surf_cap := mini(mesh.get_surface_count(), 6)
					for si in surf_cap:
						var mat: Material = gi.material_override if gi.material_override != null else mesh.surface_get_material(si)
						var fmt: int = (mesh as ArrayMesh).surface_get_format(si) if mesh is ArrayMesh else 0
						var sig := "%s|%s|%s|%s%s" % [_pipe_mat_label(mat), _pipe_format_tag(fmt), sh_tag, mode_tag, ctx]
						if not _seen_pipe_sigs.has(sig):
							_seen_pipe_sigs[sig] = true
							if new_hints.size() < MAX_DIAG_HINTS:
								new_hints.append("%s(%s)" % [sig, parent_name])
			var children: Array[Node] = cur.get_children()
			for i in children.size():
				stack.append(children[i])
	var diag := {
		"delta": dp,
		"event": _pipe_spike_events,
		"pl_draw": int(phases.get("pl_draw", 0)),
		"pl_surface": int(phases.get("pl_surface", 0)),
		"pl_spec": int(phases.get("pl_spec", 0)),
		"pl_mesh": int(phases.get("pl_mesh", 0)),
		"pl_canvas": int(phases.get("pl_canvas", 0)),
		"rw_done": RenderWarm.done,
		"rw_finished": RenderWarm.finished,
		"pw": pw_state,
		"belt_tex": belt_tex,
		"new_sigs": new_hints,
		"scanned": scanned,
		"total_sigs": _seen_pipe_sigs.size(),
	}
	phases["pso_diag"] = diag
	print("STUTTER pso +%d (draw=%d surf=%d spec=%d mesh=%d) | rw=%s/%s pw=%d/%d ex=%d | new=%s" % [
		dp, int(diag["pl_draw"]), int(diag["pl_surface"]), int(diag["pl_spec"]), int(diag["pl_mesh"]),
		str(RenderWarm.done), str(RenderWarm.finished), int(pw_state.get("pending", 0)),
		int(pw_state.get("models_held", 0)), int(pw_state.get("extras_waiting", 0)), JSON.stringify(new_hints)])
