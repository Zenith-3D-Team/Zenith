extends RefCounted
## The renderer's numbers for the debug overlay, the debug menu's Render tab and Settings' Recommend (draw
## calls, triangles, objects, video memory, a viewport's view and shadow passes, its measured CPU and GPU
## times), read without making the main thread wait for the render thread.
##
## With "Render on a separate thread" (thread model 2) every RenderingServer read from the main thread
## (get_rendering_info, viewport_get_render_info, Performance's RENDER_* monitors) waits for the render thread
## to finish its frame: 15 -> 76 ms frames (art-src stutter-live). Then the numbers are read ON the render thread
## (call_on_render_thread, where those calls answer at once) into a shared copy the main thread reads: a frame
## or two old. Otherwise (one thread) they are read directly, as before.
## `--render-reads=old`: read directly whatever the thread model (the old waits).

const Switches := preload("res://scripts/switches.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

static var _probes_nat: RefCounted = null


static func probes_native() -> RefCounted:
	if _probes_nat == null:
		NativeLibrary.ensure()
		if ClassDB.class_exists(&"DebugProbesNative"):
			_probes_nat = ClassDB.instantiate(&"DebugProbesNative")
	return _probes_nat


static func new_probes_native() -> RefCounted:
	NativeLibrary.ensure()
	if ClassDB.class_exists(&"DebugProbesNative"):
		return ClassDB.instantiate(&"DebugProbesNative")
	return null

static var old := Switches.has("--render-reads=old")
static var _mutex := Mutex.new()
## [values (Dictionary), whether a read is queued (Array of one bool)]: shared with the render thread's lambda.
static var _last := {}
static var _queued := [false]
static var _asked_usec := 0
## Reads made straight from the main thread while the renderer runs on its own (each waits for it): the
## stutter probe test's count.
static var main_thread_reads := 0


static func _count_main_read() -> void:
	if OS.get_thread_caller_id() == OS.get_main_thread_id() and not RenderingServer.is_on_render_thread():
		main_thread_reads += 1


static func _has_separate_render_thread_arg() -> bool:
	var args: PackedStringArray = OS.get_cmdline_args()
	for i in args.size():
		var a: String = args[i]
		if a == "--render-thread=separate" or a == "--render-thread separate":
			return true
		if a == "--render-thread" and i + 1 < args.size() and args[i + 1] == "separate":
			return true
	return false


## Whether the renderer runs on its own thread (reads from the main thread wait for it).
## Checks thread_model == 2 or `--render-thread separate` / `--render-thread=separate` on the command line,
## and falls back on the main thread to `not RenderingServer.is_on_render_thread()`.
static func threaded() -> bool:
	if int(ProjectSettings.get_setting("rendering/driver/threads/thread_model", 1)) == 2 or _has_separate_render_thread_arg():
		return true
	if OS.get_thread_caller_id() == OS.get_main_thread_id():
		return not RenderingServer.is_on_render_thread()
	return false


## The numbers: keys draws, prims, objects, vmem, tex_mem, buf_mem (bytes), pl_canvas, pl_mesh, pl_surface,
## pl_draw, pl_spec, view_draws, view_prims, shadow_draws, shadow_prims, gpu_ms, cpu_ms (the last six only
## with a valid `vp`). Threaded: the last ones read on the render thread
## (empty at first: use .get(key, 0)), a new read asked at most every `every` seconds. `force_copy`: the
## render-thread copy even under `--render-reads=old` (the stutter probe, so an A/B of that switch doesn't
## measure the probe's own reads).
static func read(vp: RID = RID(), every := 0.0, force_copy := false) -> Dictionary:
	if (old and not force_copy) or not threaded():
		return _read_now(vp)
	var now := Time.get_ticks_usec()
	var should_queue := false
	_mutex.lock()
	var out := _last.duplicate()
	if not bool(_queued[0]) and now - _asked_usec >= int(every * 1.0e6):
		_asked_usec = now
		_queued[0] = true
		should_queue = true
	_mutex.unlock()
	if should_queue:
		var last := _last
		var flag := _queued
		var mutex := _mutex
		var fn := func() -> void:
			var v := _read_now(vp)
			mutex.lock()
			last.merge(v, true)
			flag[0] = false
			mutex.unlock()
		RenderingServer.call_on_render_thread(fn)
	return out


static func _read_now(vp: RID) -> Dictionary:
	_count_main_read()
	var v := {
		"draws": RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME),
		"prims": RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME),
		"objects": RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_OBJECTS_IN_FRAME),
		"vmem": RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_VIDEO_MEM_USED),
		"tex_mem": RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TEXTURE_MEM_USED),
		"buf_mem": RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_BUFFER_MEM_USED),
		"pl_canvas": RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_PIPELINE_COMPILATIONS_CANVAS),
		"pl_mesh": RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_PIPELINE_COMPILATIONS_MESH),
		"pl_surface": RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_PIPELINE_COMPILATIONS_SURFACE),
		"pl_draw": RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_PIPELINE_COMPILATIONS_DRAW),
		"pl_spec": RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_PIPELINE_COMPILATIONS_SPECIALIZATION),
	}
	if vp.is_valid():
		v["view_draws"] = RenderingServer.viewport_get_render_info(vp,
			RenderingServer.VIEWPORT_RENDER_INFO_TYPE_VISIBLE, RenderingServer.VIEWPORT_RENDER_INFO_DRAW_CALLS_IN_FRAME)
		v["view_prims"] = RenderingServer.viewport_get_render_info(vp,
			RenderingServer.VIEWPORT_RENDER_INFO_TYPE_VISIBLE, RenderingServer.VIEWPORT_RENDER_INFO_PRIMITIVES_IN_FRAME)
		v["shadow_draws"] = RenderingServer.viewport_get_render_info(vp,
			RenderingServer.VIEWPORT_RENDER_INFO_TYPE_SHADOW, RenderingServer.VIEWPORT_RENDER_INFO_DRAW_CALLS_IN_FRAME)
		v["shadow_prims"] = RenderingServer.viewport_get_render_info(vp,
			RenderingServer.VIEWPORT_RENDER_INFO_TYPE_SHADOW, RenderingServer.VIEWPORT_RENDER_INFO_PRIMITIVES_IN_FRAME)
		v["gpu_ms"] = RenderingServer.viewport_get_measured_render_time_gpu(vp)
		v["cpu_ms"] = RenderingServer.viewport_get_measured_render_time_cpu(vp)
	return v


# --- The renderer's own steps (the spike log's render stages) ----------------------------------------------

## The stages a spike line names, in this order, and the renderer's step names (lower case, Godot 4.7's
## RENDER_TIMESTAMP marks, render_forward_clustered.cpp) that fall in each; a step in none is "rest" (setup,
## sky, GI, the 2D canvas, between viewports; the "screen space" steps, SSAO/SSIL/SSR's, count as post).
const STAGES := ["shadows", "pre-pass", "opaque", "motion", "transparent", "post", "rest"]
static var _steps_last: Array = []  # [[{step: gpu ms}, {step: cpu ms}, frame]], shared with the render thread
static var _steps_queued := [false]


## The renderer's steps of the last frame the GPU finished (a frame or two behind): [{step: gpu ms},
## {step: cpu ms}], each step named by the mark that starts it and summed over the frame's viewports;
## [] when Godot wasn't started with --gpu-profile (no marks), headless (no RenderingDevice), or nothing new.
## Threaded: read on the render thread (the RenderingDevice belongs to it) into a shared copy, one frame old.
## `force_copy` as read()'s.
static func steps(force_copy := false) -> Array:
	if (old and not force_copy) or not threaded():
		return _steps_now()
	var should_queue := false
	_mutex.lock()
	var out: Array = _steps_last[0] if not _steps_last.is_empty() else []
	if not bool(_steps_queued[0]):
		_steps_queued[0] = true
		should_queue = true
	_mutex.unlock()
	if should_queue:
		var last := _steps_last
		var flag := _steps_queued
		var mutex := _mutex
		var fn := func() -> void:
			var v := _steps_now()
			mutex.lock()
			if not v.is_empty():
				last.clear()
				last.append(v)
			flag[0] = false
			mutex.unlock()
		RenderingServer.call_on_render_thread(fn)
	return out


static var _steps_frame := -1


static func _steps_now() -> Array:
	_count_main_read()
	var rd := RenderingServer.get_rendering_device()
	if rd == null:
		return []
	var n := rd.get_captured_timestamps_count()
	if n <= 2 or int(rd.get_captured_timestamps_frame()) == _steps_frame:
		return []
	_steps_frame = int(rd.get_captured_timestamps_frame())
	var gpu := {}
	var cpu := {}
	for i in range(1, n):
		var step := rd.get_captured_timestamp_name(i - 1)
		var g := (rd.get_captured_timestamp_gpu_time(i) - rd.get_captured_timestamp_gpu_time(i - 1)) / 1.0e6  # ns
		var c := (rd.get_captured_timestamp_cpu_time(i) - rd.get_captured_timestamp_cpu_time(i - 1)) / 1.0e3  # µs
		gpu[step] = float(gpu.get(step, 0.0)) + g
		cpu[step] = float(cpu.get(step, 0.0)) + c
	return [gpu, cpu]


## A step's stage (STAGES).
static func stage_of(step: String) -> String:
	return probes_native().render_stage_of(step)


## `steps()`'s two tables summed by stage: [[stage, cpu ms, gpu ms]] in STAGES' order, every stage listed.
static func stages(gpu: Dictionary, cpu: Dictionary) -> Array:
	return probes_native().render_stages(gpu, cpu)
