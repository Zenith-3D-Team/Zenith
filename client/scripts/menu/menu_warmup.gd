extends Node3D
## After the boot screen's Skip (`boot.gd` `_skip_warmup`), the main menu opens on a dark background
## instead of the live factory (`menu_background.gd` needs nearly all the world's shaders, which would
## then compile on the main thread, blocking, ~20 s), and this node carries the warm-up on there:
## `ShaderWarmup.begin_staged` again with the boot's items (what Godot's cache already holds is quick),
## a small per-frame budget, then `RenderWarm` if the skip came before it, drawn the way the boot screen
## draws them: in front of a camera of its own in the main view, under an opaque fill (the boot screen's
## colour) that hides them. A quiet line at the bottom says how far it is. When it finishes:
## `ShaderRefresh.mark_warmed()`, `warmed` is emitted (front_end.gd shows the live backdrop) and the fill
## fades out over FADE_SEC, then the node frees itself. `stop()` (a game starting) ends it at once: what
## compiled stays in Godot's cache, the next menu visit resumes, the next start warms the rest.
## `--skip-menu=live`: front_end.gd never makes it (the live backdrop at once, as before).

const ShaderWarmup := preload("res://scripts/world/shader_warmup.gd")
const RenderWarm := preload("res://scripts/world/render_warm.gd")
const ShaderRefresh := preload("res://scripts/menu/shader_refresh.gd")
const StallWatchdog := preload("res://scripts/debug/stall_watchdog.gd")
const Kit := preload("res://scripts/ui/factorio/kit.gd")

const BG_COLOR := Color8(26, 25, 26)  # boot.gd BG_COLOR
const HINT_TEXT := Color8(148, 146, 142)  # boot.gd HINT_TEXT
## GDScript time a frame the shader warm-up may spend in the menu (the boot screen's is 16 ms).
const BUDGET_MS := 5
const FADE_SEC := 1.0
const ETA_MIN_SEC := 2.0
## Below the front end's layer (20): the fill is behind the menu's pages.
const LAYER := 19

signal warmed

## The test's stand-in for ShaderRefresh.mark_warmed (it does nothing headless).
static var mark_warmed_override: Callable = Callable()

var stage := "shaders"  # "shaders", "render", "fade", "done", "stopped"
var fill: ColorRect = null
var status_label: Label = null
var shader_warm: Node3D = null
var render_warm: Node = null

var _resume: Dictionary = {}
var _layer: CanvasLayer = null
var _cam: Camera3D = null
var _sun: DirectionalLight3D = null
var _holder: Node3D = null
var _start_msec := 0
var _eta_sec := -1.0
var _fade := 0.0
var _focused := true


## True when the boot screen's Skip left a warm-up for the menu to finish.
static func pending() -> bool:
	return not ShaderWarmup.boot_skip.is_empty()


## "--skip-menu=dark" (default) or "live".
static func menu_mode(user_args: PackedStringArray) -> String:
	for a in user_args:
		if a.begins_with("--skip-menu="):
			return "live" if a.substr(12).to_lower() == "live" else "dark"
	return "dark"


## "Preparing shaders in the background: 42% (about 1m 40s)".
static func status_text(fraction: float, eta_sec: float) -> String:
	var pct := clampi(int(floor(clampf(fraction, 0.0, 1.0) * 100.0)), 0, 99)
	var tail := "estimating…"
	if eta_sec >= 0.0:
		var s := maxi(1, int(round(eta_sec)))
		if s < 60:
			tail = "about %ds" % s
		elif s < 3600:
			tail = "about %dm %02ds" % [s / 60, s % 60]
		else:
			tail = "about %dh %02dm" % [s / 3600, (s % 3600) / 60]
	return "Preparing shaders in the background: %d%% (%s)" % [pct, tail]


func _ready() -> void:
	name = "MenuWarmup"
	_resume = ShaderWarmup.boot_skip.duplicate()
	_start_msec = Time.get_ticks_msec()
	_build_ui()
	_cam = Camera3D.new()
	_cam.name = "MenuWarmCamera"
	add_child(_cam)
	_cam.look_at_from_position(Vector3(0, 0, 2), Vector3.ZERO, Vector3.UP)
	_cam.make_current()
	_sun = DirectionalLight3D.new()
	_sun.name = "MenuWarmSun"
	_sun.rotation_degrees = Vector3(-45, 30, 0)
	add_child(_sun)
	_holder = Node3D.new()
	_holder.name = "WarmHolder"
	add_child(_holder)
	if bool(_resume.get("shaders_left", true)):
		var dirs: Array = _resume.get("dirs", [])
		shader_warm = ShaderWarmup.begin_staged(_holder, bool(_resume.get("include_all", false)), dirs, BUDGET_MS)
		StallWatchdog.mark("menu warm: shaders resumed")
	else:
		_begin_render()
	_update_status()


func _build_ui() -> void:
	_layer = CanvasLayer.new()
	_layer.name = "MenuWarmLayer"
	_layer.layer = LAYER
	add_child(_layer)
	fill = ColorRect.new()
	fill.name = "DarkFill"
	fill.color = BG_COLOR
	fill.mouse_filter = Control.MOUSE_FILTER_IGNORE
	fill.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_layer.add_child(fill)
	status_label = Label.new()
	status_label.name = "WarmStatus"
	status_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	status_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	status_label.add_theme_color_override("font_color", HINT_TEXT)
	status_label.add_theme_font_size_override("font_size", Kit.px(13))
	status_label.anchor_left = 0.0
	status_label.anchor_right = 1.0
	status_label.anchor_top = 1.0
	status_label.anchor_bottom = 1.0
	# One line above the version and credits lines (front_end.gd _show_main_menu).
	status_label.offset_top = -Kit.px(58)
	status_label.offset_bottom = -Kit.px(36)
	_layer.add_child(status_label)


func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT or what == NOTIFICATION_APPLICATION_FOCUS_IN:
		_focused = what == NOTIFICATION_APPLICATION_FOCUS_IN
		if shader_warm != null and is_instance_valid(shader_warm):
			shader_warm.set(&"background_throttle", not _focused)


func _begin_render() -> void:
	stage = "render"
	if bool(_resume.get("render_left", true)):
		render_warm = RenderWarm.begin_staged(_holder, true)
	StallWatchdog.mark("menu warm: renderer")


## The whole warm-up's share done (shaders 0..0.9, renderer 0.9..1).
func progress_fraction() -> float:
	if stage == "shaders":
		var f := 0.0
		if shader_warm != null and is_instance_valid(shader_warm):
			f = float(shader_warm.call(&"progress_fraction"))
		return 0.9 * f if bool(_resume.get("render_left", true)) else f
	if stage == "render":
		var r := 0.0
		if render_warm != null and is_instance_valid(render_warm):
			r = float(int(render_warm.get(&"done_count"))) / float(maxi(1, int(render_warm.get(&"total_count"))))
		else:
			r = 1.0
		return 0.9 + 0.1 * r if bool(_resume.get("shaders_left", true)) else r
	return 1.0


static var eta_rises := OS.get_cmdline_user_args().has("--boot-countdown=old")


func eta_sec() -> float:
	return _eta_sec


func _update_eta() -> void:
	var elapsed := float(Time.get_ticks_msec() - _start_msec) / 1000.0
	var f := progress_fraction()
	if elapsed < ETA_MIN_SEC or f <= 0.01:
		return
	var target := elapsed * (1.0 - f) / f
	var next := target if _eta_sec < 0.0 else lerpf(maxf(0.0, _eta_sec - get_process_delta_time()), target, 0.1)
	# Q3x: the time left only counts down (`--boot-countdown=old`: it follows the estimate up, as before).
	_eta_sec = next if _eta_sec < 0.0 or eta_rises else minf(_eta_sec, next)


func _update_status() -> void:
	if status_label != null:
		status_label.text = status_text(progress_fraction(), _eta_sec)


func _process(delta: float) -> void:
	match stage:
		"shaders":
			if shader_warm == null or not is_instance_valid(shader_warm) or bool(shader_warm.call(&"is_done")):
				_drop(shader_warm)
				shader_warm = null
				_begin_render()
			else:
				StallWatchdog.mark("menu warm: shader " + str(shader_warm.get(&"current_label")))
		"render":
			if render_warm == null or not is_instance_valid(render_warm) or bool(render_warm.call(&"is_done")):
				_drop(render_warm)
				render_warm = null
				_finish()
				return
			StallWatchdog.mark("menu warm: render " + str(render_warm.get(&"current_label")))
		"fade":
			_fade += delta
			if fill != null:
				fill.modulate.a = clampf(1.0 - _fade / FADE_SEC, 0.0, 1.0)
			if _fade >= FADE_SEC:
				stage = "done"
				set_process(false)
				queue_free()
			return
		_:
			return
	_update_eta()
	_update_status()


func _finish() -> void:
	ShaderWarmup.boot_skip = {}
	if bool(_resume.get("warmup_ran", true)):
		if mark_warmed_override.is_valid():
			mark_warmed_override.call()
		else:
			ShaderRefresh.mark_warmed()
	print("[menu] background shader warm-up finished in %.1fs" % (float(Time.get_ticks_msec() - _start_msec) / 1000.0))
	StallWatchdog.mark("menu warm: done")
	_drop_rig()
	if status_label != null:
		status_label.queue_free()
		status_label = null
	stage = "fade"
	_fade = 0.0
	warmed.emit()


## A game starting: no more items, the node goes at once; no mark_warmed (the menu resumes next time,
## from the renderer when the shaders had finished).
func stop() -> void:
	if stage == "done" or stage == "stopped":
		return
	var was := stage
	var pct := progress_fraction() * 100.0
	stage = "stopped"
	set_process(false)
	if shader_warm != null and is_instance_valid(shader_warm) and shader_warm.has_method(&"stop_staged"):
		shader_warm.call(&"stop_staged")
	if was == "render" and not ShaderWarmup.boot_skip.is_empty():
		ShaderWarmup.boot_skip["shaders_left"] = false
	_drop(shader_warm)
	shader_warm = null
	_drop(render_warm)
	render_warm = null
	_drop_rig()
	if was == "shaders" or was == "render":
		print("[menu] background shader warm-up stopped (%s, %.0f%%): the rest next time" % [was, pct])
		StallWatchdog.mark("menu warm: stopped")
	if get_parent() != null:
		get_parent().remove_child(self)
	queue_free()


func _drop_rig() -> void:
	_drop(_holder)
	_holder = null
	_drop(_cam)
	_cam = null
	_drop(_sun)
	_sun = null


func _drop(node: Node) -> void:
	if node == null or not is_instance_valid(node):
		return
	if node.get_parent() != null:
		node.get_parent().remove_child(node)
	node.queue_free()
