extends Node
## AMD FSR Upscaling ("AMD FSR 4.1" fsr4, "AMD FSR 3.1" fsr3) drawing a window's 3D through Zenith's engine hook with
## AMD's own runtime (client/native/upscalers/src/fsr_upscaler.*, FSR 4 plan step 4). Settings.apply_window_scales
## asks for it (use / stop); everything else about Upscaling (the menu, greyed reasons, FSR 2.2 fallback) is
## upscalers.gd's. One host per window, a child of it, so AMD's context is freed with the scene tree at exit,
## before the renderer goes.
##
## Switches: --fsr-driver-version=on lets AMD's driver supply a newer FSR than vendor/amd's (off: pinned to the
## shipped 4.1.2 / 3.1.6); --fsr-debug turns on AMD's input checking (messages in the log); --fsr-barriers=direct
## hands Godot's enhanced-barrier layouts to AMD as states instead of the COMMON bridge (window-test fallback);
## --upscaler-mv=raw hands Godot's velocity buffer over as it is, its unwritten (-1, -1) pixels (everything that
## didn't move) not filled in from depth and the camera first (motion_fill.h; before alt/upscaler-fix: blur, flicker);
## --fsr-ortho-depth=persp|raw selects orthographic depth handling (default persp).

const Upscalers := preload("res://scripts/menu/upscalers.gd")
const Switches := preload("res://scripts/switches.gd")

const NODE_NAME := "ZenithFsrHost"
## Viewport.SCALING_3D_MODE_CUSTOM (patch 0001): by number, stock Godot has no such constant.
const SCALING_3D_MODE_CUSTOM := 6
## Frames after which a host that hasn't dispatched once gives up (FSR 2.2 for the rest of the run).
const GIVE_UP_FRAMES := 120

## Set once AMD FSR failed this run (attach, context or dispatch): Settings draws with FSR 2.2 until restart.
static var broken := false
static var broken_why := ""

## The hosts by their window's instance id (a host joins its window's children deferred: the window may be busy).
static var _hosts: Dictionary = {}

var upscaler: Object = null
var _vp: Viewport = null
var _frames := 0
var _watch := {}


## Whether AMD FSR can draw this run: the extension built with AMD's SDK, the engine hook active (Zenith's Godot on
## Direct3D 12 with a rendering device) and vendor/amd's DLLs loading.
static func can_run() -> bool:
	if broken or not ClassDB.class_exists(Upscalers.FSR_CLASS):
		return false
	return bool(ClassDB.class_call_static(Upscalers.FSR_CLASS, "available")) and Upscalers.amd_runtime_loads()


## Draws root's 3D through AMD FSR `value` (fsr4 / fsr3) at render `scale`, `sharpness` 0..1; true when it does.
## Call before setting root.scaling_3d_scale (the jitter phase count follows the scale).
static func use(root: Viewport, value: String, scale: float, sharpness: float) -> bool:
	if root == null or not can_run():
		return false
	var host = _host(root, true)
	return host._use(root, value, scale, sharpness)


## Stops AMD FSR on root, the viewport left in `next_mode` (the caller then sets the one it wants).
static func stop(root: Viewport, next_mode := Viewport.SCALING_3D_MODE_BILINEAR) -> void:
	var host = _host(root, false)
	if host != null:
		host._stop(next_mode)


## Whether AMD FSR draws root now.
static func running(root: Viewport) -> bool:
	var host = _host(root, false)
	return host != null and host.upscaler != null and bool(host.upscaler.call("is_attached"))


## The native side's counters ({} when not running): frames, dispatched, failures, version_created...
static func stats(root: Viewport) -> Dictionary:
	var host = _host(root, false)
	if host == null or host.upscaler == null:
		return {}
	var s: Variant = host.upscaler.call("stats")
	return s if s is Dictionary else {}


static func _host(root: Viewport, make: bool) -> Node:
	if root == null:
		return null
	var id := root.get_instance_id()
	var host: Node = _hosts.get(id) if _hosts.has(id) and is_instance_valid(_hosts[id]) else null
	if host == null and make:
		host = (load("res://scripts/menu/fsr_host.gd") as GDScript).new()
		host.name = NODE_NAME
		_hosts[id] = host
		root.add_child.call_deferred(host)
	return host


func _use(vp: Viewport, value: String, scale: float, sharpness: float) -> bool:
	var version := str(Upscalers.FSR_VERSION.get(value, "3.1"))
	if upscaler == null:
		upscaler = ClassDB.instantiate(Upscalers.FSR_CLASS)
		if upscaler == null:
			return false
	upscaler.call("set_version", version)
	upscaler.call("set_sharpness", clampf(sharpness, 0.0, 1.0))
	upscaler.call("set_driver_version", Switches.on("--fsr-driver-version", false))
	upscaler.call("set_debug_checking", Switches.has("--fsr-debug"))
	upscaler.call("set_auto_exposure", Switches.on("--fsr-auto-exposure", true))
	upscaler.call("set_reactive_max", float(Switches.value("--fsr-reactive-max")) if Switches.value("--fsr-reactive-max") != "" else 0.5)
	upscaler.call("set_reactive", Switches.on("--fsr-reactive", true))
	upscaler.call("set_experiment", int(Switches.value("--fsr-exp")) if Switches.value("--fsr-exp") != "" else 0)
	upscaler.call("set_barrier_mode", 1 if Switches.value("--fsr-barriers") == "direct" else 0)
	upscaler.call("set_fill_motion_vectors", Switches.value("--upscaler-mv") != "raw")
	if upscaler.has_method("set_ortho_depth_mode"):
		upscaler.call("set_ortho_depth_mode", 1 if Switches.value("--fsr-ortho-depth") == "raw" else 0)
	if not bool(upscaler.call("is_attached")):
		if vp == null or not bool(upscaler.call("attach", vp, Upscalers.amd_dir())):
			_fail("AMD FSR couldn't attach to the window")
			return false
		_frames = 0
		_watch.clear()
		print("Upscaling: AMD FSR %s through the engine hook (AMD's runtime from %s)" % [version, Upscalers.amd_dir()])
		print("Upscaling: AMD FSR settings: auto exposure %s, reactive mask %s, motion vectors %s, barriers %s, --fsr-exp %s" % [Switches.on("--fsr-auto-exposure", true), Switches.on("--fsr-reactive", true), "raw" if Switches.value("--upscaler-mv") == "raw" else "filled", "direct" if Switches.value("--fsr-barriers") == "direct" else "bridge", Switches.value("--fsr-exp") if Switches.value("--fsr-exp") != "" else "0"])
	else:
		_watch["streak"] = 0
	upscaler.call("set_render_scale", scale)
	_vp = vp
	set_process(true)
	return true


## Leaves the custom mode first (for `next_mode`, Bilinear when that is the custom one again), then detaches: the
## viewport's upscaler cleared while it is still in the custom mode had Godot ask the cleared one for its jitter
## phase count ("Parameter "viewport_upscaler" is null" at each stop).
func _stop(next_mode := Viewport.SCALING_3D_MODE_BILINEAR) -> void:
	if upscaler != null and bool(upscaler.call("is_attached")):
		if _vp != null and is_instance_valid(_vp) and int(_vp.scaling_3d_mode) == SCALING_3D_MODE_CUSTOM:
			_vp.scaling_3d_mode = Viewport.SCALING_3D_MODE_BILINEAR if int(next_mode) == SCALING_3D_MODE_CUSTOM else next_mode
		upscaler.call("detach")
	_watch.clear()
	set_process(false)


func _fail(why: String) -> void:
	if not broken:
		broken = true
		broken_why = why
		print("Upscaling: %s: FSR 2.2 this run" % why)


func _fallback(why: String, s: Dictionary) -> void:
	print("Upscaling: %s fallback stats=%s" % [why, s])
	_fail(why)
	_stop(Viewport.SCALING_3D_MODE_FSR2)
	var settings: GDScript = load("res://scripts/menu/settings.gd")
	if _vp is Window:
		settings.apply_window_scales(_vp as Window)


## Gives up (FSR 2.2 for the run) when AMD's context can't be made, nothing has been dispatched at startup,
## or mid-play dispatch stalls/fails across consecutive 30-frame checks (--upscaler-watchdog=off: startup only).
func _process(_delta: float) -> void:
	if upscaler == null or not bool(upscaler.call("is_attached")):
		set_process(false)
		return
	_frames += 1
	if _frames % 30 != 0:
		return
	var raw: Variant = upscaler.call("stats")
	var s: Dictionary = raw if raw is Dictionary else {}
	var dispatched := int(s.get("dispatched", 0))
	var active_frames := int(s.get("frames", 0)) - int(s.get("skipped_tiny", 0))
	if bool(s.get("create_failed", false)) or (dispatched == 0 and _frames >= GIVE_UP_FRAMES and active_frames > 0):
		_fallback("AMD FSR stopped (%s)" % str(s.get("problem", "nothing drawn")), s)
		return
	if not Upscalers.watchdog_enabled():
		if dispatched > 0:
			set_process(false)
		return
	var mid_why := Upscalers.watchdog_step(_watch, s, "dispatched", "AMD FSR", "skipped_tiny")
	if mid_why != "":
		_fallback(mid_why, s)


func _exit_tree() -> void:
	_stop()
	upscaler = null
	for id: Variant in _hosts.keys():
		if _hosts[id] == self:
			_hosts.erase(id)
