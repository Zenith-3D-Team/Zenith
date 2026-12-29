extends Node
## Test tool (tools/bench/fps_caps/compare.py), never shipped: one client session walks the same small loop again and
## again, each time under another frame cap, V-Sync setting and known extra load, and writes what the frames cost.
##   --caps-plan=<file.json>  [{"name", "cap", "vsync", "busy_ms", "scale"}, ...], --caps-out=<file.jsonl>,
##   --caps-warm=<s> (after the world is there), --caps-settle=<s>, --caps-leg=<s> (a segment walks four legs)
## busy_ms: the main thread works that much longer each frame. scale: the 3D picture's render scale (the card's load).

const Probing := preload("res://scripts/debug/probing.gd")
## Render times come from its copy made on the render thread: read from here, each read waits for that thread and the
## debug build logs a warning with a backtrace (200 ms frames, the first run of this tool).
const RenderStats := preload("res://scripts/debug/render_stats.gd")
## Slower than this over a whole segment, the run says nothing about caps: it stops.
const MIN_FPS := 30.0

var _plan: Array = []
var _out: FileAccess = null
var _warm := 30.0
var _settle := 2.0
var _leg := 2.5
var _at := -1
var _time := 0.0
var _left := 0.0
var _last_usec := 0
var _prev_usec := 0
var _cpu0 := 0
var _tick0 := 0
var _usec0 := 0
var _unix0 := 0.0
var _measuring := false
var _frames := PackedFloat32Array()
var _gpu := PackedFloat32Array()
var _rcpu := PackedFloat32Array()
var _vp := RID()
var _scale := 1.0


func addon_start(_api) -> void:
	set_process(false)
	var plan := ""
	var out := ""
	for arg in OS.get_cmdline_user_args():
		var v := arg.get_slice("=", 1)
		if arg.begins_with("--caps-plan="):
			plan = v
		elif arg.begins_with("--caps-out="):
			out = v
		elif arg.begins_with("--caps-warm="):
			_warm = float(v)
		elif arg.begins_with("--caps-settle="):
			_settle = float(v)
		elif arg.begins_with("--caps-leg="):
			_leg = float(v)
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(plan)) if plan != "" else null
	if out == "" or not (parsed is Array):
		return
	_plan = parsed
	_out = FileAccess.open(out, FileAccess.WRITE)
	_vp = get_viewport().get_viewport_rid()
	_scale = get_viewport().scaling_3d_scale
	RenderingServer.viewport_set_measure_render_time(_vp, true)
	set_process(true)


func _process(_delta: float) -> void:
	if not Bridge.world_ready:
		return
	# (the real time: Godot's own delta is cut short on slow frames)
	var at_usec := Time.get_ticks_usec()
	var delta := (at_usec - _prev_usec) / 1.0e6 if _prev_usec > 0 else 0.0
	_prev_usec = at_usec
	if _at < 0:
		_warm -= delta
		if _warm <= 0.0:
			_scale = get_viewport().scaling_3d_scale
			_begin()
		return
	var seg: Dictionary = _plan[_at]
	var busy := float(seg.get("busy_ms", 0.0))
	if busy > 0.0:
		var until := Time.get_ticks_usec() + int(busy * 1000.0)
		while Time.get_ticks_usec() < until:
			pass
	var now := Time.get_ticks_usec()
	if _measuring:
		_frames.append((now - _last_usec) / 1000.0)
		var render := RenderStats.read(_vp, 0.0, true)
		_gpu.append(float(render.get("gpu_ms", 0.0)))
		_rcpu.append(float(render.get("cpu_ms", 0.0)))
	_last_usec = now
	_time += delta
	_left -= delta
	if not _measuring:
		if _time >= _settle:
			_measuring = true
			_time = 0.0
			_cpu0 = Probing.thread_cpu_usec()
			_tick0 = Bridge.newest_tick
			_usec0 = now
			_unix0 = Time.get_unix_time_from_system()
		return
	if _left <= 0.0:  # (east, south, west, north: every segment ends where it began)
		_left = 0.2
		Bridge.send({"t": "walk", "d": [4, 8, 12, 0][mini(int(_time / _leg), 3)]})
	if _time >= _leg * 4.0:
		_finish(seg, now)


func _begin() -> void:
	_at += 1
	if _at >= _plan.size():
		Bridge.send({"t": "walk", "d": -1})
		_out.close()
		set_process(false)
		get_tree().quit()
		return
	var seg: Dictionary = _plan[_at]
	_time = 0.0
	_left = 0.0
	_measuring = false
	_frames.clear()
	_gpu.clear()
	_rcpu.clear()
	Engine.max_fps = int(seg.get("cap", 0))
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_ENABLED if bool(seg.get("vsync", false)) else DisplayServer.VSYNC_DISABLED)
	get_viewport().scaling_3d_scale = _scale * float(seg.get("scale", 1.0))
	Bridge.send({"t": "walk", "d": -1})


func _finish(seg: Dictionary, now: int) -> void:
	var secs := (now - _usec0) / 1.0e6
	var rec := seg.duplicate()
	rec.merge({"secs": secs, "ups": (Bridge.newest_tick - _tick0) / secs, "from": _unix0, "to": Time.get_unix_time_from_system(),
		"main_cpu_ms": (Probing.thread_cpu_usec() - _cpu0) / 1000.0 / maxf(_frames.size(), 1.0), "max_fps_now": Engine.max_fps,
		"vsync_now": DisplayServer.window_get_vsync_mode(), "screen_hz": DisplayServer.screen_get_refresh_rate(),
		"render_thread": "separate" if RenderStats.threaded() else "safe", "main_reads": RenderStats.main_thread_reads,
		"frames": Array(_frames), "gpu": Array(_gpu), "render_cpu": Array(_rcpu)})
	_out.store_line(JSON.stringify(rec))
	_out.flush()
	print("[fps-caps] %d/%d %s: %d frames in %.1f s; render thread %s, render times read by waiting for it: %d" % [
		_at + 1, _plan.size(), seg.get("name", ""), _frames.size(), secs, rec["render_thread"], rec["main_reads"]])
	if _frames.size() / secs < MIN_FPS:
		print("[fps-caps] INVALID: %.1f fps, the run stops" % (_frames.size() / secs))
		_out.close()
		set_process(false)
		get_tree().quit()
		return
	_begin()
