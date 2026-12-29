extends SceneTree
## Tests `boot.tscn` and `boot.gd`:
## - `boot.gd` has zero top-level `preload()` calls for `.gdshader`, `main.gd`, `menu_kit.gd`, `kit.gd`, or `settings.gd`
## - `project.godot` uses `res://scenes/boot.tscn` as `run/main_scene`
## - `boot.gd` bypasses cleanly to `res://scenes/main.tscn` in headless / `--boot-screen=off`
## - UI construction, 3D rig, progress monotonicity, and `Main.booted_from_screen` default
##
## Run headless:
##   godot --headless --audio-driver Dummy --path client --log-file "<abs>/boot_screen_test.godot.log" -s res://tests/boot_screen_test.gd

const TestEnv := preload("res://tests/test_env.gd")
const Boot := preload("res://scripts/menu/boot.gd")
const ShaderRefresh := preload("res://scripts/menu/shader_refresh.gd")
const SafeDelete := preload("res://scripts/safe_delete.gd")

var _fails := 0
var _phase := 0
var _frames := 0
var _saw_main := false
var _handoff_probe: Node = null
var _handoff_dropped: Array[Node] = []
var _handoff_temp := ""
var _skip_probe: Node = null
var _fit_probe: Node = null
var _fit_frames := 0
var _skip_dropped: Array[Node] = []
var _skip_build_file := ""
var _skip_stamp := ""
var _skip_sw: GDScript = null


func _check(cond: bool, what: String) -> void:
	print(("ok   " if cond else "FAIL ") + what)
	if not cond:
		_fails += 1


func _initialize() -> void:
	TestEnv.isolate("boot-screen")
	_check_source_preloads()
	_check_project_and_main()
	_check_bypass_logic()
	_check_compile_mode_and_worker_cap()
	_check_duration_and_eta()
	_check_ui_and_rig()
	_check_boot_prepass_environment()
	_check_boot_prepass_lights()
	_check_first_start_line()
	_check_staged_state_machine()
	_check_warm_shaders_modes()
	_check_skip_flow()
	_check_pipeline_warm_and_addons_source()

	var packed := ResourceLoader.load("res://scenes/boot.tscn") as PackedScene
	_check(packed != null, "boot.tscn loads as PackedScene")
	if packed == null:
		_finish()
		return
	var inst := packed.instantiate()
	_check(inst != null and inst.name == "Boot" and inst is Node3D, "boot.tscn instantiates Node3D named Boot")
	_check(inst != null and inst.get_script() == Boot, "boot.tscn root uses boot.gd")
	if inst != null:
		inst.free()

	var err := change_scene_to_file("res://scenes/boot.tscn")
	_check(err == OK, "change_scene_to_file(boot.tscn) returns OK")
	if err != OK:
		_finish()


func _process(_delta: float) -> bool:
	if _fit_probe != null:
		_fit_frames += 1
		if _fit_frames >= 4:
			_check_box_fits()
	_frames += 1
	if _phase == 0:
		if current_scene != null and current_scene.scene_file_path == "res://scenes/main.tscn":
			_saw_main = true
			_check(true, "boot.tscn bypasses to main.tscn")
			var main_script := current_scene.get_script() as Script
			_check(main_script != null and not bool(main_script.get(&"booted_from_screen")),
				"bypassed main.tscn keeps booted_from_screen == false")
			unload_current_scene()
			_phase = 1
			_frames = 0
		elif _frames > 180:
			_check(false, "boot.tscn bypasses to main.tscn (timed out)")
			_finish()
			return true
	elif _phase == 1:
		if _frames >= 2:
			_start_handoff_probe()
			_phase = 2
			_frames = 0
	elif _phase == 2:
		if _handoff_probe == null or not is_instance_valid(_handoff_probe):
			_check(true, "Boot frees itself after FINISH frames")
			var all_dropped := true
			for n in _handoff_dropped:
				if is_instance_valid(n):
					all_dropped = false
			_check(all_dropped, "handoff frees BootCamera, BootSun, WarmHolder, and warmup nodes")
			_handoff_dropped.clear()
			_reset_refresh_overrides()
			if _handoff_temp != "":
				SafeDelete.remove_tree_checked(_handoff_temp)
				_handoff_temp = ""
			unload_current_scene()
			_phase = 3
			_frames = 0
		elif _frames > 20:
			_check(false, "Boot frees itself after FINISH frames (timed out)")
			_handoff_dropped.clear()
			_reset_refresh_overrides()
			if _handoff_temp != "":
				SafeDelete.remove_tree_checked(_handoff_temp)
				_handoff_temp = ""
			unload_current_scene()
			_phase = 3
			_frames = 0
	elif _phase == 3:
		if _frames >= 2:
			_start_skip_probe()
			_phase = 4
			_frames = 0
	elif _phase == 4:
		if _skip_probe == null or not is_instance_valid(_skip_probe) or _frames > 20:
			_check_skip_handoff_done()
			unload_current_scene()
			_phase = 5
			_frames = 0
	elif _phase == 5:
		if _frames >= 2:
			_finish()
			return true
	return false


func _check_source_preloads() -> void:
	var src := FileAccess.get_file_as_string("res://scripts/menu/boot.gd")
	_check(src != "", "boot.gd source is readable")
	var preloads: Array[String] = []
	for line in src.split("\n"):
		var t := line.strip_edges()
		if t.begins_with("#") or t.begins_with("##"):
			continue
		if "preload(" in t:
			preloads.append(t)
	_check(preloads.size() <= 2, "boot.gd has at most 2 top-level preload() calls (%d)" % preloads.size())
	var forbidden := [".gdshader", "main.gd", "menu_kit.gd", "kit.gd", "settings.gd"]
	for pat in forbidden:
		var found := false
		for p in preloads:
			if pat in p:
				found = true
		_check(not found, "boot.gd has zero preload() calls containing '%s'" % pat)
	var has_refresh := false
	var has_watchdog := false
	for p in preloads:
		if "shader_refresh.gd" in p:
			has_refresh = true
		if "stall_watchdog.gd" in p:
			has_watchdog = true
	_check(has_refresh and has_watchdog, "boot.gd preloads ShaderRefresh and StallWatchdog")


func _check_project_and_main() -> void:
	var entry := str(ProjectSettings.get_setting("application/run/main_scene", ""))
	_check(entry == "res://scenes/boot.tscn", "project.godot run/main_scene is res://scenes/boot.tscn (got '%s')" % entry)
	var main_script := load("res://scripts/main.gd") as Script
	_check(main_script != null, "main.gd loads cleanly")
	if main_script != null:
		_check(main_script.get(&"booted_from_screen") == false, "Main.booted_from_screen defaults to false")


func _check_bypass_logic() -> void:
	_check(Boot.should_bypass_for("headless", PackedStringArray()), "bypass true when DisplayServer is headless")
	_check(Boot.should_bypass_for("Windows", PackedStringArray(["--boot-screen=off"])),
		"bypass true when --boot-screen=off is passed")
	_check(Boot.should_bypass_for("x11", PackedStringArray(["--boot-screen=off", "--port=34201"])),
		"bypass true when --boot-screen=off is among args")
	_check(not Boot.should_bypass_for("Windows", PackedStringArray()),
		"bypass false for normal windowed launch")
	_check(not Boot.should_bypass_for("x11", PackedStringArray(["--shader-refresh=off"])),
		"bypass false without --boot-screen=off")


func _check_compile_mode_and_worker_cap() -> void:
	_check(Boot.compile_mode_for(PackedStringArray()) == "safe" and Boot.is_safe_compile_for(PackedStringArray()),
		"compile_mode defaults to safe")
	_check(Boot.compile_mode_for(PackedStringArray(["--shader-compile=fast"])) == "fast"
		and not Boot.is_safe_compile_for(PackedStringArray(["--shader-compile=fast"])),
		"--shader-compile=fast disables safe compile")
	_check(Boot.compile_mode_for(PackedStringArray(["--shader-compile=old"])) == "fast"
		and not Boot.is_safe_compile_for(PackedStringArray(["--shader-compile=old"])),
		"--shader-compile=old maps to legacy fast compile")

	const SettingsScript := preload("res://scripts/menu/settings.gd")
	_check(SettingsScript.worker_threads_cap(2) == 1, "worker_threads_cap(2) == 1")
	_check(SettingsScript.worker_threads_cap(4) == 2, "worker_threads_cap(4) == 2 (leaves 2 cores)")
	_check(SettingsScript.worker_threads_cap(8) == 6, "worker_threads_cap(8) == 6 (leaves 2 cores)")
	_check(SettingsScript.worker_threads_cap(16) == 11, "worker_threads_cap(16) == 11")
	_check(SettingsScript.worker_threads_cap(32) == 16, "worker_threads_cap(32) == 16 (capped at 16)")
	_check_shader_variants(SettingsScript)


## v032-shader-variants: project.godot compiles no VR versions and leaves the unused scene versions out (patch
## 0004); --shader-variants=all writes Godot's stock values to engine.cfg for the next start.
func _check_shader_variants(settings: GDScript) -> void:
	var project := ConfigFile.new()
	_check(project.load("res://project.godot") == OK, "project.godot reads as a ConfigFile")
	_check(not bool(project.get_value("xr", "shaders/enabled", false)),
		"project.godot: xr/shaders/enabled off (--xr-mode on turns the VR versions on for a VR run)")
	_check(int(project.get_value("rendering", "shader_compiler/disabled_scene_variants", 0)) == 15,
		"project.godot: disabled_scene_variants = 15 (lightmap, VoxelGI, material pass, SDF pass)")
	_check(settings.shader_variants_stock_for("all") and settings.shader_variants_stock_for(" ALL "),
		"--shader-variants=all asks for stock versions")
	_check(not settings.shader_variants_stock_for("") and not settings.shader_variants_stock_for("zenith"),
		"no --shader-variants (or another value) keeps Zenith's")
	var stock: ConfigFile = settings.engine_overrides(true)
	_check(bool(stock.get_value("xr", "shaders/enabled", false))
		and int(stock.get_value("rendering", "shader_compiler/disabled_scene_variants", -1)) == 0,
		"engine.cfg for --shader-variants=all: VR versions on, disabled_scene_variants 0")
	var own: ConfigFile = settings.engine_overrides(false)
	_check(not own.has_section_key("xr", "shaders/enabled")
		and not own.has_section_key("rendering", "shader_compiler/disabled_scene_variants")
		and own.has_section_key("threading", "worker_pool/max_threads"),
		"engine.cfg without it leaves the shader versions to project.godot")


func _check_duration_and_eta() -> void:
	_check(Boot.format_duration(0.0, false) == "0s", "format_duration elapsed 0s")
	_check(Boot.format_duration(65.9, false) == "1m 05s", "format_duration elapsed 1m 05s")
	_check(Boot.format_duration(3665.0, false) == "1h 01m", "format_duration elapsed 1h 01m")
	_check(Boot.format_duration(-1.0, true) == "estimating…", "format_duration ETA negative -> estimating…")
	_check(Boot.format_duration(0.4, true) == "< 1s", "format_duration ETA < 1s")
	_check(Boot.format_duration(12.6, true) == "~13s", "format_duration ETA ~13s")
	_check(Boot.format_duration(92.0, true) == "~1m 32s", "format_duration ETA ~1m 32s")
	_check(Boot.format_total_duration(4.26) == "4.3s", "format_total_duration <10s keeps tenths")
	_check(Boot.format_total_duration(65.9) == "1m 05s", "format_total_duration >=10s uses m/s")

	var eta_probe := Boot.new()
	eta_probe._cold_compile = true
	eta_probe._warm_start_msec = 1000
	eta_probe._eta_last_sample_msec = 1000
	eta_probe._eta_last_tick_msec = 1000
	# Before min readiness threshold: returns -1.0 (estimating…).
	_check(eta_probe._update_shader_eta(1200, 1, 5.0, 100.0) < 0.0,
		"ETA stays estimating before min sample threshold")
	# Once 2+ items and >= 0.8s elapsed: produces positive estimate.
	var e1 := eta_probe._update_shader_eta(2000, 2, 10.0, 100.0)
	_check(e1 > 5.0 and e1 < 20.0, "ETA estimates positive remaining seconds after initial batches (%.2fs)" % e1)
	# Between completions, counts down smoothly without dropping below 1s.
	var e2 := eta_probe._update_shader_eta(3000, 2, 10.0, 100.0)
	_check(e2 < e1 and e2 >= 1.0, "ETA counts down smoothly between completions (%.2fs -> %.2fs)" % [e1, e2])
	# Overtime stall (> 3s without completion) eases ETA upward instead of freezing at 1s.
	eta_probe._eta_sec = 1.0
	var e3 := eta_probe._update_shader_eta(7000, 2, 10.0, 100.0)
	_check(e3 > 1.0, "ETA eases upward when a batch stalls overtime (%.2fs > 1.0s)" % e3)
	eta_probe.free()


func _check_ui_and_rig() -> void:
	var probe := Boot.new()
	probe._setup_3d_rig()
	probe._build_ui()
	_check(probe._boot_cam != null and probe._boot_cam.current, "3D rig creates current Camera3D")
	_check(probe._boot_sun != null, "3D rig creates DirectionalLight3D")
	_check(probe._warm_holder != null, "3D rig creates WarmHolder Node3D")
	_check(probe._overlay != null and probe._overlay.layer == 100, "UI overlay CanvasLayer is on layer 100")
	_check(probe._status_label != null and probe._progress_bar != null and probe._detail_label != null
		and probe._time_label != null and probe._safety_label != null,
		"UI builds status label, progress bar, detail label, time label, and safety label")
	_check(probe._cancel_btn != null and probe._cancel_btn.text != "", "UI builds Cancel/Quit button")
	probe._set_progress(0.45, "Compiling shaders… (2 / 5)", "terrain.gdshader  •  4 pipelines", "Time: 1s  •  ETA: ~4s")
	_check(is_equal_approx(probe._progress_bar.value, 0.45), "progress bar updates to 0.45")
	_check("Time: 1s" in probe._time_label.text and "ETA: ~4s" in probe._time_label.text,
		"time label displays elapsed time and ETA (%s)" % probe._time_label.text)
	probe._set_progress(0.20, "Compiling shaders… (2 / 5)", "terrain.gdshader  •  4 pipelines")
	_check(is_equal_approx(probe._progress_bar.value, 0.45), "progress bar stays monotonic")
	probe._will_cold_compile = true
	probe._safe_compile = true
	probe._window_focused = true
	probe._update_safety_label()
	_check(probe._safety_label.visible and "safe to use other apps" in probe._safety_label.text,
		"safety label shows background priority notice during cold compile")
	probe._window_focused = false
	probe._update_safety_label()
	_check("reduced pace" in probe._safety_label.text,
		"safety label reflects unfocused reduced pace")
	probe.free()


## The boot's warm-up is drawn under Ambient occlusion, so each shader's depth pass with normals and roughness
## (what the world draws first) is built during the boot screen, not in the first frames after a join.
func _check_boot_prepass_environment() -> void:
	const SettingsScript := preload("res://scripts/menu/settings.gd")
	var was: Variant = SettingsScript.get_value("graphics", "ssao")
	for want: bool in [true, false]:
		SettingsScript.set_value("graphics", "ssao", want, false)
		var probe := Boot.new()
		probe._render_warm_script = load("res://scripts/world/render_warm.gd")
		if probe.has_method(&"_setup_prepass_env"):
			probe.call(&"_setup_prepass_env", SettingsScript)
		var found := probe.find_children("*", "WorldEnvironment", false, false)
		if want:
			_check(found.size() == 1 and (found[0] as WorldEnvironment).environment.ssao_enabled,
				"boot warm-up draws under Ambient occlusion when the setting is on (%d environments)" % found.size())
		else:
			_check(found.is_empty(), "boot warm-up adds no environment with Ambient occlusion off")
		probe.free()
	SettingsScript.set_value("graphics", "ssao", was, false)


## The boot's warm-up is drawn with a lamp that casts a dual paraboloid shadow, as the character's light does at night.
func _check_boot_prepass_lights() -> void:
	const SettingsScript := preload("res://scripts/menu/settings.gd")
	var probe := Boot.new()
	probe._render_warm_script = load("res://scripts/world/render_warm.gd")
	if probe.has_method(&"_setup_prepass_lights"):
		probe.call(&"_setup_prepass_lights", SettingsScript)
	var shadowed := 0
	for light: OmniLight3D in probe.find_children("*", "OmniLight3D", false, false):
		if light.shadow_enabled and light.omni_shadow_mode == OmniLight3D.SHADOW_DUAL_PARABOLOID:
			shadowed += 1
	_check(shadowed == 1, "boot warm-up draws a dual paraboloid lamp shadow (%d lights)" % shadowed)
	probe.free()


## The "takes longer" line: only while a start that compiles shaders is warming, and it fits 1280x720 at 1.5 times.
func _check_first_start_line() -> void:
	for state: int in Boot.State.values():
		var warming := state == Boot.State.WARM_SHADERS or state == Boot.State.WARM_RENDER
		_check(Boot.first_start_line_shown(true, state, false) == warming, "first-start line in state %d" % state)
		_check(not Boot.first_start_line_shown(false, state, false), "no line without compiling (state %d)" % state)
		_check(not Boot.first_start_line_shown(true, state, true), "no line after Skip (state %d)" % state)
		_check(not Boot.first_start_line_shown(false, state, false, Boot.LONG_WARM_SEC - 0.1), "no line on a quick warm start (state %d)" % state)
		_check(Boot.first_start_line_shown(false, state, false, Boot.LONG_WARM_SEC) == warming, "the line on a long warm start (state %d)" % state)
		_check(not Boot.first_start_line_shown(false, state, true, 60.0), "no line on a long warm start after Skip (state %d)" % state)

	_fit_probe = Boot.new()
	root.add_child(_fit_probe)
	_fit_probe.set_process(false)
	for child in _fit_probe.get_children():
		_fit_probe.remove_child(child)
		child.queue_free()
	_fit_probe._build_ui()
	_fit_probe._state = Boot.State.WARM_SHADERS
	_fit_probe._update_first_start_label()
	_check(not _fit_probe._first_start_label.visible, "a warm start begins without the line")
	_fit_probe._warm_state_msec = Time.get_ticks_msec() - int(Boot.LONG_WARM_SEC * 1000.0) - 1
	_fit_probe._update_first_start_label()
	_check(_fit_probe._first_start_label.visible, "a warm start that takes long says so")
	_fit_probe._compiles = true
	_fit_probe._state = Boot.State.WARM_SHADERS
	_fit_probe._update_first_start_label()
	_fit_probe._safety_label.visible = true
	_fit_probe._safety_label.text = Boot.safe_text("Windows")  # (the longest it says)
	_fit_probe._skip_warning.visible = true
	_check(_fit_probe._first_start_label.visible and _fit_probe._first_start_label.text == Boot.FIRST_START_TEXT,
		"the line shows while compiling")


## A few frames after _check_first_start_line, when the containers are laid out.
func _check_box_fits() -> void:
	var panel := _fit_probe.find_child("BootPanel", true, false) as Control
	var need := panel.size
	var logo := _fit_probe.find_child("Logo", true, false) as Control
	var label: Label = _fit_probe._first_start_label
	_check(need.y > 400.0 and logo != null and label.get_line_count() <= 2, "box is laid out, the line takes at most two (%s)" % str(need))
	_check(need.x <= 1280.0 / 1.5 and need.y <= 720.0 / 1.5,
		"box with the line and the Skip warning fits 1280x720 at 1.5 times (%s)" % str(need))
	root.remove_child(_fit_probe)
	_fit_probe.free()
	_fit_probe = null


func _check_staged_state_machine() -> void:
	var sw_script := GDScript.new()
	sw_script.source_code = """extends Node3D
static var handled_by_boot := false
static var mode := "loaded"
var done_count := 0
var total_count := 2
var current_label := "terrain"
func advance() -> void:
	done_count = mini(total_count, done_count + 1)
	current_label = "belt" if done_count >= 2 else "terrain"
func is_done() -> bool:
	return done_count >= total_count
func pipelines_compiled() -> int:
	return done_count * 3
static func begin_staged(parent: Node, _include_all: bool, _extra_dirs: Array = [], _budget_ms: int = 25) -> Node3D:
	var inst: Node3D = new()
	parent.add_child(inst)
	return inst
"""
	_check(sw_script.reload() == OK, "mock ShaderWarmup script compiles")

	var rw_script := GDScript.new()
	rw_script.source_code = """extends Node
static var done := false
var done_count := 0
var total_count := 3
var current_label := "Post-processing effects"
func advance() -> void:
	done_count = total_count
	current_label = "Alt-mode GPU icons"
func is_done() -> bool:
	return done_count >= total_count
static func begin_staged(parent: Node) -> Node:
	var inst: Node = new()
	parent.add_child(inst)
	return inst
"""
	_check(rw_script.reload() == OK, "mock RenderWarm script compiles")

	var probe := Boot.new()
	probe._setup_3d_rig()
	probe._build_ui()
	probe._shader_warmup_script = sw_script
	probe._render_warm_script = rw_script
	probe._state = Boot.State.WARM_SHADERS

	probe._step_warm_shaders()
	_check(probe._shader_warm != null, "WARM_SHADERS starts staged shader node")
	_check(("Compiling shaders…" in probe._status_label.text or "Warming shader cache…" in probe._status_label.text)
		and "(0 / 2)" in probe._status_label.text,
		"WARM_SHADERS updates status label (%s)" % probe._status_label.text)
	_check("terrain" in probe._detail_label.text and "0 pipelines" in probe._detail_label.text,
		"WARM_SHADERS updates detail label (%s)" % probe._detail_label.text)
	_check(is_equal_approx(probe._progress_bar.value, 0.30), "WARM_SHADERS starts bar at 0.30")

	probe._shader_warm.call(&"advance")
	probe._step_warm_shaders()
	_check(is_equal_approx(probe._progress_bar.value, 0.55), "WARM_SHADERS advances bar to 0.55")
	_check(probe._state == Boot.State.WARM_SHADERS, "WARM_SHADERS stays active until is_done()")

	probe._shader_warm.call(&"advance")
	probe._step_warm_shaders()
	_check(is_equal_approx(probe._progress_bar.value, 0.80), "WARM_SHADERS reaches 0.80 when done")
	_check(probe._state == Boot.State.WARM_RENDER, "WARM_SHADERS transitions to WARM_RENDER")

	probe._step_warm_render()
	_check(probe._render_warm != null, "WARM_RENDER starts staged render node")
	_check(probe._status_label.text == "Preparing renderer…", "WARM_RENDER updates status label")
	_check("Post-processing effects" in probe._detail_label.text, "WARM_RENDER updates detail label")

	probe._render_warm.call(&"advance")
	probe._step_warm_render()
	_check(is_equal_approx(probe._progress_bar.value, 0.95), "WARM_RENDER advances bar to 0.95")
	_check(probe._state == Boot.State.PRE_HANDOFF, "WARM_RENDER transitions to PRE_HANDOFF")

	probe._step_pre_handoff()
	_check(is_equal_approx(probe._progress_bar.value, 1.0), "PRE_HANDOFF paints 1.0 before main instantiates")
	_check(probe._status_label.text == "Starting Zenith…", "PRE_HANDOFF sets status to 'Starting Zenith…'")
	_check(probe._cancel_btn.disabled, "PRE_HANDOFF disables Cancel button")
	_check(probe._state == Boot.State.PRE_HANDOFF, "PRE_HANDOFF waits 1 frame to paint before HANDOFF")

	probe._state = Boot.State.APPLY_WINDOW
	probe._apply_window_frames = 0
	probe._step_apply_window()
	_check(probe._state == Boot.State.APPLY_WINDOW, "APPLY_WINDOW waits 2 frames")
	probe._step_apply_window()
	_check(probe._state == Boot.State.WARM_SHADERS, "APPLY_WINDOW transitions to WARM_SHADERS after 2 frames")

	probe._drop_node(probe._shader_warm)
	probe._drop_node(probe._render_warm)
	probe._drop_node(probe._warm_holder)
	probe._drop_node(probe._boot_cam)
	probe._drop_node(probe._boot_sun)
	probe._shader_warm = null
	probe._render_warm = null
	probe._warm_holder = null
	probe._boot_cam = null
	probe._boot_sun = null
	_check(true, "rig and warmup nodes drop cleanly")
	probe.free()


func _reset_refresh_overrides() -> void:
	ShaderRefresh.build_file_override = ""
	ShaderRefresh.cache_dirs_override = []
	ShaderRefresh.user_args_override = null
	ShaderRefresh.headless_override = -1
	ShaderRefresh.template_override = -1
	ShaderRefresh.baked_hash_file_override = ""
	ShaderRefresh.addon_roots_override = null
	ShaderRefresh.restart_runner_override = Callable()
	ShaderRefresh.driver_override = ""


func _write_text(path: String, text: String) -> void:
	var parent := path.get_base_dir()
	if parent != "" and not DirAccess.dir_exists_absolute(parent):
		DirAccess.make_dir_recursive_absolute(parent)
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f != null:
		f.store_string(text)
		f.close()


func _check_warm_shaders_modes() -> void:
	var tmp := OS.get_temp_dir().replace("\\", "/").path_join("zenith-tests/boot-modes-%d" % OS.get_process_id())
	SafeDelete.remove_tree_checked(tmp)
	var build_file := tmp.path_join("build-stamp.txt")
	var cache_dir := tmp.path_join("shader_cache")
	DirAccess.make_dir_recursive_absolute(cache_dir)

	ShaderRefresh.headless_override = 0
	ShaderRefresh.build_file_override = build_file
	ShaderRefresh.cache_dirs_override = [cache_dir]
	ShaderRefresh.addon_roots_override = []
	ShaderRefresh.user_args_override = PackedStringArray()
	# The stamp is per rendering driver (alt/d3d12-default): pin it, a headless run draws with no real driver;
	# a file without a driver= line, as these write, counts as warmed on Vulkan.
	ShaderRefresh.driver_override = "vulkan"

	var rec_sw := GDScript.new()
	rec_sw.source_code = """extends Node3D
static var handled_by_boot := false
static var mode := "loaded"
static var last_include_all := false
static var calls := 0
var done_count := 0
var total_count := 1
var current_label := "terrain"
func is_done() -> bool:
	return false
func pipelines_compiled() -> int:
	return 0
static func begin_staged(parent: Node, include_all: bool, _extra_dirs: Array = [], _budget_ms: int = 25) -> Node3D:
	last_include_all = include_all
	calls += 1
	var inst: Node3D = new()
	parent.add_child(inst)
	return inst
"""
	_check(rec_sw.reload() == OK, "recording ShaderWarmup mock compiles")

	# 1. Cold compile (missing build-stamp.txt -> needs_compile() == true -> include_all == true, "Compiling shaders…").
	var cold_probe := Boot.new()
	cold_probe._setup_3d_rig()
	cold_probe._build_ui()
	cold_probe._shader_warmup_script = rec_sw
	cold_probe._state = Boot.State.WARM_SHADERS
	cold_probe._step_warm_shaders()
	_check(bool(rec_sw.get(&"last_include_all")), "cold launch passes include_all=true to ShaderWarmup.begin_staged")
	_check(cold_probe._cold_compile and cold_probe._warmup_ran, "cold launch sets _cold_compile and _warmup_ran")
	_check(cold_probe._status_label.text.begins_with("Compiling shaders…"),
		"cold launch shows 'Compiling shaders…' (%s)" % cold_probe._status_label.text)
	cold_probe.free()

	# 2. Warm launch (matching stamp + warmed=1 + cache_dir -> include_all == false, "Warming shader cache…").
	var stamp := ShaderRefresh.build_stamp()
	_write_text(build_file, "stamp=%s\nwarmed=1\n" % stamp)
	rec_sw.set(&"last_include_all", true)
	var warm_probe := Boot.new()
	warm_probe._setup_3d_rig()
	warm_probe._build_ui()
	warm_probe._shader_warmup_script = rec_sw
	warm_probe._state = Boot.State.WARM_SHADERS
	warm_probe._step_warm_shaders()
	_check(not bool(rec_sw.get(&"last_include_all")), "warm launch passes include_all=false to ShaderWarmup.begin_staged")
	_check(not warm_probe._cold_compile and warm_probe._warmup_ran, "warm launch keeps _cold_compile=false and _warmup_ran=true")
	_check(warm_probe._status_label.text.begins_with("Warming shader cache…"),
		"warm launch shows 'Warming shader cache…' (%s)" % warm_probe._status_label.text)
	warm_probe.free()

	# 3. --warm-shaders=off (mode == "off"): skips begin_staged, keeps _warmup_ran=false, leaves warmed=0 on handoff.
	_write_text(build_file, "stamp=%s\nwarmed=0\n" % stamp)
	rec_sw.set(&"mode", "off")
	var calls_before: int = int(rec_sw.get(&"calls"))
	var off_probe := Boot.new()
	off_probe._setup_3d_rig()
	off_probe._build_ui()
	off_probe._shader_warmup_script = rec_sw
	off_probe._state = Boot.State.WARM_SHADERS
	off_probe._step_warm_shaders()
	_check(int(rec_sw.get(&"calls")) == calls_before, "--warm-shaders=off skips ShaderWarmup.begin_staged")
	_check(not off_probe._warmup_ran and off_probe._state == Boot.State.WARM_RENDER,
		"--warm-shaders=off leaves _warmup_ran=false and advances to WARM_RENDER")
	off_probe.free()

	# 4. --warm-shaders=cold (mode == "cold"): skips on warm launch, runs full compile when needs_compile() is true.
	_write_text(build_file, "stamp=%s\nwarmed=1\n" % stamp)
	rec_sw.set(&"mode", "cold")
	var cold_mode_calls: int = int(rec_sw.get(&"calls"))
	var cold_mode_warm := Boot.new()
	cold_mode_warm._setup_3d_rig()
	cold_mode_warm._build_ui()
	cold_mode_warm._shader_warmup_script = rec_sw
	cold_mode_warm._state = Boot.State.WARM_SHADERS
	cold_mode_warm._step_warm_shaders()
	_check(int(rec_sw.get(&"calls")) == cold_mode_calls,
		"--warm-shaders=cold skips ShaderWarmup.begin_staged when needs_compile() is false")
	_check(not cold_mode_warm._cold_compile and not cold_mode_warm._warmup_ran and cold_mode_warm._state == Boot.State.WARM_RENDER,
		"--warm-shaders=cold warm launch advances directly to WARM_RENDER")
	cold_mode_warm.free()

	_write_text(build_file, "stamp=%s\nwarmed=0\n" % stamp)
	rec_sw.set(&"last_include_all", false)
	var cold_mode_cold := Boot.new()
	cold_mode_cold._setup_3d_rig()
	cold_mode_cold._build_ui()
	cold_mode_cold._shader_warmup_script = rec_sw
	cold_mode_cold._state = Boot.State.WARM_SHADERS
	cold_mode_cold._step_warm_shaders()
	_check(int(rec_sw.get(&"calls")) == cold_mode_calls + 1 and bool(rec_sw.get(&"last_include_all")),
		"--warm-shaders=cold runs full include_all compile when needs_compile() is true")
	_check(cold_mode_cold._cold_compile and cold_mode_cold._warmup_ran
		and cold_mode_cold._status_label.text.begins_with("Compiling shaders…"),
		"--warm-shaders=cold cold launch sets _cold_compile, _warmup_ran, and 'Compiling shaders…'")
	cold_mode_cold.free()

	_reset_refresh_overrides()
	SafeDelete.remove_tree_checked(tmp)


func _start_handoff_probe() -> void:
	_handoff_temp = OS.get_temp_dir().replace("\\", "/").path_join("zenith-tests/boot-handoff-%d" % OS.get_process_id())
	SafeDelete.remove_tree_checked(_handoff_temp)
	var build_file := _handoff_temp.path_join("build-stamp.txt")
	var cache_dir := _handoff_temp.path_join("shader_cache")
	DirAccess.make_dir_recursive_absolute(cache_dir)

	ShaderRefresh.headless_override = 0
	ShaderRefresh.build_file_override = build_file
	ShaderRefresh.cache_dirs_override = [cache_dir]
	ShaderRefresh.addon_roots_override = []
	ShaderRefresh.user_args_override = PackedStringArray()
	# The stamp is per rendering driver (alt/d3d12-default): pin it, a headless run draws with no real driver;
	# a file without a driver= line, as these write, counts as warmed on Vulkan.
	ShaderRefresh.driver_override = "vulkan"
	var stamp := ShaderRefresh.build_stamp()
	_write_text(build_file, "stamp=%s\nwarmed=0\n" % stamp)

	var probe_script := GDScript.new()
	probe_script.source_code = """extends "res://scripts/menu/boot.gd"
func _ready() -> void:
	pass
"""
	_check(probe_script.reload() == OK, "Boot test subclass compiles")

	var sw_script := GDScript.new()
	sw_script.source_code = """extends Node3D
static var handled_by_boot := false
static var mode := "loaded"
static func begin_staged(parent: Node, _include_all: bool, _extra_dirs: Array = [], _budget_ms: int = 25) -> Node3D:
	var inst: Node3D = new()
	parent.add_child(inst)
	return inst
"""
	_check(sw_script.reload() == OK, "handoff mock ShaderWarmup compiles")

	var rw_script := GDScript.new()
	rw_script.source_code = """extends Node
static var done := false
static func begin_staged(parent: Node) -> Node:
	var inst: Node = new()
	parent.add_child(inst)
	return inst
"""
	_check(rw_script.reload() == OK, "handoff mock RenderWarm compiles")

	var mock_main_script := GDScript.new()
	mock_main_script.source_code = """extends Node
static var booted_from_screen := false
static var boot_priority_lowered := false
static var boot_priority_was := ""
var saw_booted_in_ready := false
var saw_priority_in_ready := false
var saw_priority_was := ""
func _ready() -> void:
	saw_booted_in_ready = booted_from_screen
	saw_priority_in_ready = boot_priority_lowered
	saw_priority_was = boot_priority_was
"""
	_check(mock_main_script.reload() == OK, "handoff mock Main script compiles")

	var dummy_main := Node.new()
	dummy_main.name = "MockMain"
	dummy_main.set_script(mock_main_script)
	var packed_main := PackedScene.new()
	var pack_err := packed_main.pack(dummy_main)
	dummy_main.free()
	_check(pack_err == OK, "mock Main PackedScene packs cleanly")

	# Verify _handoff() when _warmup_ran is false (e.g. --warm-shaders=off): sets handled_by_boot but keeps warmed=0.
	var un_probe: Node = probe_script.new()
	un_probe.name = "BootProbeUnwarmed"
	root.add_child(un_probe)
	un_probe.call(&"_setup_3d_rig")
	un_probe.call(&"_build_ui")
	un_probe.set(&"_shader_warmup_script", sw_script)
	un_probe.set(&"_render_warm_script", rw_script)
	un_probe.set(&"_main_packed", packed_main)
	un_probe.set(&"_warmup_ran", false)
	un_probe.call(&"_handoff")
	_check(bool(sw_script.get(&"handled_by_boot")), "_handoff() sets handled_by_boot=true even when _warmup_ran is false")
	_check(FileAccess.get_file_as_string(build_file) == "stamp=%s\nwarmed=0\n" % stamp,
		"_handoff() skips mark_warmed() when _warmup_ran is false")
	unload_current_scene()
	un_probe.free()
	sw_script.set(&"handled_by_boot", false)
	rw_script.set(&"done", false)
	mock_main_script.set(&"booted_from_screen", false)
	mock_main_script.set(&"boot_priority_lowered", false)
	mock_main_script.set(&"boot_priority_was", "")

	var prio_calls := {"count": 0, "target": ""}
	Boot.priority_runner_override = func(target_class: String) -> Dictionary:
		prio_calls["count"] = int(prio_calls["count"]) + 1
		prio_calls["target"] = target_class
		return {"done": true, "was": "AboveNormal", "now": target_class}

	var probe: Node = probe_script.new()
	probe.name = "BootProbe"
	root.add_child(probe)
	probe.call(&"_setup_3d_rig")
	probe.call(&"_build_ui")
	probe.set(&"_shader_warmup_script", sw_script)
	probe.set(&"_render_warm_script", rw_script)
	probe.set(&"_main_packed", packed_main)
	probe.set(&"_warmup_ran", true)
	probe.call(&"_begin_lower_priority")
	_check(int(prio_calls["count"]) == 1 and str(prio_calls["target"]) == "BelowNormal"
		and bool(probe.get(&"_priority_lowered")) and str(probe.get(&"_priority_was")) == "AboveNormal",
		"_begin_lower_priority() lowers to BelowNormal via runner override and records prior class")
	Boot.priority_runner_override = Callable()

	var warm_holder: Node3D = probe.get(&"_warm_holder") as Node3D
	var sw_node: Node3D = sw_script.call(&"begin_staged", warm_holder, false) as Node3D
	var rw_node: Node = rw_script.call(&"begin_staged", probe) as Node
	probe.set(&"_shader_warm", sw_node)
	probe.set(&"_render_warm", rw_node)

	_handoff_dropped = [
		probe.get(&"_boot_cam") as Node,
		probe.get(&"_boot_sun") as Node,
		warm_holder,
		sw_node,
		rw_node,
	]

	probe.call(&"_handoff")
	_handoff_probe = probe

	_check(bool(probe.get(&"_handed_off")), "_handoff() sets _handed_off = true")
	_check(int(probe.get(&"_state")) == Boot.State.FINISH, "_handoff() transitions to State.FINISH")
	_check(bool(sw_script.get(&"handled_by_boot")), "_handoff() sets ShaderWarmup.handled_by_boot = true")
	_check(bool(rw_script.get(&"done")), "_handoff() sets RenderWarm.done = true")
	_check(FileAccess.get_file_as_string(build_file) == "stamp=%s\nwarmed=1\ndriver=vulkan\nengine=%s\nvariants=%s\n" % [stamp, ShaderRefresh.engine_id(), ShaderRefresh.variants_id()],
		"_handoff() calls ShaderRefresh.mark_warmed() when _warmup_ran is true")
	var bar_fill: StyleBoxFlat = probe.get(&"_bar_fill_style") as StyleBoxFlat
	var cancel_btn: Button = probe.get(&"_cancel_btn") as Button
	var bar: ProgressBar = probe.get(&"_progress_bar") as ProgressBar
	var status_lbl: Label = probe.get(&"_status_label") as Label
	var time_lbl: Label = probe.get(&"_time_label") as Label
	_check(bar_fill != null and bar_fill.bg_color == Boot.BAR_FILL_GREEN, "_handoff() turns progress bar green")
	_check(cancel_btn != null and cancel_btn.disabled, "_handoff() disables Cancel button")
	_check(bar != null and is_equal_approx(bar.value, 1.0), "_handoff() sets progress bar to 1.0")
	_check(status_lbl != null and status_lbl.text == "Starting Zenith…", "_handoff() sets status to 'Starting Zenith…'")
	_check(time_lbl != null and time_lbl.text.begins_with("Total time: "),
		"_handoff() sets time label to Total time (%s)" % (time_lbl.text if time_lbl != null else ""))
	_check(current_scene != null and current_scene.name == "MockMain", "_handoff() sets current_scene to instantiated Main")
	_check(current_scene != null and bool(current_scene.get(&"saw_booted_in_ready")),
		"_handoff() sets Main.booted_from_screen = true BEFORE Main._ready() runs")
	_check(current_scene != null and bool(current_scene.get(&"saw_priority_in_ready"))
		and str(current_scene.get(&"saw_priority_was")) == "AboveNormal",
		"_handoff() forwards boot_priority_lowered and boot_priority_was BEFORE Main._ready() runs")


## The mock ShaderWarmup the skip checks use: advances on demand, records stop_staged().
func _skip_mock_shader_script() -> GDScript:
	var sw := GDScript.new()
	sw.source_code = """extends Node3D
static var handled_by_boot := false
static var mode := "loaded"
static var stopped := 0
var done_count := 0
var total_count := 4
var current_label := "terrain"
func advance() -> void:
	done_count = mini(total_count, done_count + 1)
func is_done() -> bool:
	return done_count >= total_count
func pipelines_compiled() -> int:
	return done_count * 3
func stop_staged() -> int:
	stopped += 1
	return 0
static func begin_staged(parent: Node, _include_all: bool, _extra_dirs: Array = [], _budget_ms: int = 25) -> Node3D:
	var inst: Node3D = new()
	parent.add_child(inst)
	return inst
"""
	_check(sw.reload() == OK, "skip mock ShaderWarmup compiles")
	return sw


func _skip_mock_render_script() -> GDScript:
	var rw := GDScript.new()
	rw.source_code = """extends Node
static var done := false
var done_count := 0
var total_count := 3
var current_label := "Post-processing effects"
func is_done() -> bool:
	return false
static func begin_staged(parent: Node) -> Node:
	var inst: Node = new()
	parent.add_child(inst)
	return inst
"""
	_check(rw.reload() == OK, "skip mock RenderWarm compiles")
	return rw


## Skip button, its stutter warning, Wait (ETA) / Esc, and the real skip (no handoff; that's phase 4).
func _check_skip_flow() -> void:
	_check(Boot.skip_allowed_for(PackedStringArray()), "Skip is allowed by default")
	_check(not Boot.skip_allowed_for(PackedStringArray(["--boot-skip=off"])), "--boot-skip=off hides Skip")
	_check(Boot.skip_wait_text(-1.0) == "Wait", "Wait alone while there's no ETA (%s)" % Boot.skip_wait_text(-1.0))
	_check(Boot.skip_wait_text(130.0) == "Wait (ETA ~2m 10s)", "Wait shows the ETA (%s)" % Boot.skip_wait_text(130.0))
	var src := FileAccess.get_file_as_string("res://scripts/switches.gd")
	_check("\"--boot-skip\": true" in src, "--boot-skip is registered in switches.gd")

	var sw := _skip_mock_shader_script()
	var rw := _skip_mock_render_script()
	var probe := Boot.new()
	probe._setup_3d_rig()
	probe._build_ui()
	probe._shader_warmup_script = sw
	probe._render_warm_script = rw
	_check(probe._skip_btn != null and probe._skip_btn.visible and probe._skip_btn.text == "Skip",
		"UI builds a visible Skip button")
	_check(probe._skip_btn.get_parent() == probe._cancel_btn.get_parent()
		and probe._skip_btn.get_index() == probe._cancel_btn.get_index() - 1, "Skip sits beside Cancel")
	_check(probe._skip_warning != null and not probe._skip_warning.visible, "stutter warning starts hidden")
	for st in [Boot.State.LOAD_MAIN, Boot.State.APPLY_WINDOW, Boot.State.PRE_HANDOFF, Boot.State.HANDOFF]:
		probe._state = st
		probe._update_skip_ui()
		_check(probe._skip_btn.disabled, "Skip disabled in state %d" % st)
		probe._on_skip_pressed()
		_check(not probe._skip_warning.visible and probe._state == st, "Skip press does nothing in state %d" % st)

	probe._state = Boot.State.WARM_SHADERS
	probe._step_warm_shaders()
	probe._update_skip_ui()
	_check(not probe._skip_btn.disabled, "Skip enabled while WARM_SHADERS runs")
	var sw_node: Node = probe._shader_warm
	probe._shader_warm.call(&"advance")
	probe._step_warm_shaders()
	probe._on_skip_pressed()
	_check(probe._skip_warning.visible, "first Skip shows the stutter warning")
	_check(probe._state == Boot.State.WARM_SHADERS and probe._shader_warm == sw_node and not probe._skipped,
		"first Skip doesn't change state or stop the warm-up")
	var warn_lbl := probe._skip_warning.get_node("SkipWarningLabel") as Label
	_check(warn_lbl != null and "stutters" in warn_lbl.text and "compile while you play" in warn_lbl.text,
		"warning text mentions stutters")
	_check(probe._skip_wait_btn != null and probe._skip_wait_btn.text.begins_with("Wait")
		and probe._skip_confirm_btn != null and probe._skip_confirm_btn.text == "Skip",
		"warning offers Wait and Skip (%s)" % probe._skip_wait_btn.text)
	probe._eta_sec = 130.0
	probe._update_skip_ui()
	_check(probe._skip_wait_btn.text == "Wait (ETA ~2m 10s)", "Wait shows the live ETA (%s)" % probe._skip_wait_btn.text)
	probe._eta_sec = 65.0
	probe._update_skip_ui()
	_check(probe._skip_wait_btn.text == "Wait (ETA ~1m 05s)", "Wait's ETA updates (%s)" % probe._skip_wait_btn.text)
	_check(probe._skip_btn.disabled, "main Skip disabled while the warning shows")
	var bar_before: float = probe._progress_bar.value
	probe._shader_warm.call(&"advance")
	probe._step_warm_shaders()
	_check(probe._progress_bar.value > bar_before, "bar keeps moving under the warning")

	probe._on_skip_wait()
	_check(not probe._skip_warning.visible and not probe._skip_btn.disabled, "Wait closes the warning")
	probe._shader_warm.call(&"advance")
	probe._step_warm_shaders()
	_check(probe._state == Boot.State.WARM_SHADERS and probe._shader_warm == sw_node and int(sw_node.get(&"done_count")) == 3,
		"warm-up carries on after Wait")

	probe._on_skip_pressed()
	var esc := InputEventKey.new()
	esc.keycode = KEY_ESCAPE
	esc.pressed = true
	_check(probe._handle_skip_key(esc) and not probe._skip_warning.visible and probe._state == Boot.State.WARM_SHADERS,
		"Esc in the warning = Wait")
	_check(not probe._handle_skip_key(esc), "Esc without the warning is not taken")

	probe._on_skip_confirm()
	_check(probe._state == Boot.State.WARM_SHADERS, "the warning's Skip does nothing while the warning is closed")
	var stopped_before: int = int(sw.get(&"stopped"))
	probe._on_skip_pressed()
	probe._on_skip_confirm()
	_check(probe._state == Boot.State.PRE_HANDOFF and probe._skipped, "second Skip goes to PRE_HANDOFF")
	_check(int(sw.get(&"stopped")) == stopped_before + 1, "second Skip stops the staged shader warm-up")
	_check(probe._shader_warm == null and sw_node.is_queued_for_deletion(), "second Skip drops the shader warm node")
	_check(not probe._skip_warning.visible and probe._skip_btn.disabled, "warning closed and Skip disabled after skipping")
	probe._step_pre_handoff()
	_check(probe._status_label.text == "Starting Zenith…" and probe._cancel_btn.disabled, "PRE_HANDOFF paints after skip")
	probe._drop_node(probe._warm_holder)
	probe._drop_node(probe._boot_cam)
	probe._drop_node(probe._boot_sun)
	probe.free()

	# Skip during WARM_RENDER drops the render node too.
	var rprobe := Boot.new()
	rprobe._setup_3d_rig()
	rprobe._build_ui()
	rprobe._render_warm_script = rw
	rprobe._state = Boot.State.WARM_RENDER
	rprobe._step_warm_render()
	var rw_node: Node = rprobe._render_warm
	_check(rw_node != null, "WARM_RENDER starts for the skip check")
	rprobe._update_skip_ui()
	_check(not rprobe._skip_btn.disabled, "Skip enabled while WARM_RENDER runs")
	rprobe._on_skip_pressed()
	rprobe._on_skip_confirm()
	_check(rprobe._state == Boot.State.PRE_HANDOFF and rprobe._render_warm == null and rw_node.is_queued_for_deletion(),
		"Skip in WARM_RENDER drops the render warm node and goes to PRE_HANDOFF")
	rprobe._drop_node(rprobe._warm_holder)
	rprobe._drop_node(rprobe._boot_cam)
	rprobe._drop_node(rprobe._boot_sun)
	rprobe.free()

	# --boot-skip=off: the button stays hidden even while warming.
	var off_probe := Boot.new()
	off_probe._skip_allowed = false
	off_probe._build_ui()
	off_probe._state = Boot.State.WARM_SHADERS
	off_probe._update_skip_ui()
	_check(not off_probe._skip_btn.visible, "--boot-skip=off hides Skip while warming")
	off_probe._on_skip_pressed()
	_check(not off_probe._skip_warning.visible, "--boot-skip=off: Skip can't open the warning")
	off_probe.free()


## A real skip through _process to Main: nodes freed, priority handed to Main (it restores it), warmed stays 0.
func _start_skip_probe() -> void:
	_handoff_temp = OS.get_temp_dir().replace("\\", "/").path_join("zenith-tests/boot-skip-%d" % OS.get_process_id())
	SafeDelete.remove_tree_checked(_handoff_temp)
	_skip_build_file = _handoff_temp.path_join("build-stamp.txt")
	var cache_dir := _handoff_temp.path_join("shader_cache")
	DirAccess.make_dir_recursive_absolute(cache_dir)
	ShaderRefresh.headless_override = 0
	ShaderRefresh.build_file_override = _skip_build_file
	ShaderRefresh.cache_dirs_override = [cache_dir]
	ShaderRefresh.addon_roots_override = []
	ShaderRefresh.user_args_override = PackedStringArray()
	ShaderRefresh.driver_override = "vulkan"
	_skip_stamp = ShaderRefresh.build_stamp()
	_write_text(_skip_build_file, "stamp=%s\nwarmed=0\n" % _skip_stamp)

	var probe_script := GDScript.new()
	probe_script.source_code = """extends "res://scripts/menu/boot.gd"
func _ready() -> void:
	pass
"""
	_check(probe_script.reload() == OK, "skip Boot subclass compiles")
	_skip_sw = _skip_mock_shader_script()
	var rw := _skip_mock_render_script()
	var mock_main_script := GDScript.new()
	mock_main_script.source_code = """extends Node
static var booted_from_screen := false
static var boot_priority_lowered := false
static var boot_priority_was := ""
var saw_priority_in_ready := false
var saw_priority_was := ""
func _ready() -> void:
	saw_priority_in_ready = boot_priority_lowered
	saw_priority_was = boot_priority_was
"""
	_check(mock_main_script.reload() == OK, "skip mock Main compiles")
	var dummy_main := Node.new()
	dummy_main.name = "SkipMain"
	dummy_main.set_script(mock_main_script)
	var packed_main := PackedScene.new()
	packed_main.pack(dummy_main)
	dummy_main.free()

	Boot.priority_runner_override = func(target_class: String) -> Dictionary:
		return {"done": true, "was": "Normal", "now": target_class}
	var probe: Node = probe_script.new()
	probe.name = "BootSkipProbe"
	root.add_child(probe)
	probe.call(&"_setup_3d_rig")
	probe.call(&"_build_ui")
	probe.set(&"_shader_warmup_script", _skip_sw)
	probe.set(&"_render_warm_script", rw)
	probe.set(&"_main_packed", packed_main)
	probe.set(&"_state", Boot.State.WARM_SHADERS)
	probe.call(&"_step_warm_shaders")
	probe.call(&"_begin_lower_priority")
	Boot.priority_runner_override = Callable()
	_check(bool(probe.get(&"_warmup_ran")) and bool(probe.get(&"_cold_compile")), "skip probe runs a cold warm-up")
	_check(bool(probe.get(&"_priority_lowered")), "skip probe lowered the priority")
	var sw_node := probe.get(&"_shader_warm") as Node
	_skip_dropped = [probe.get(&"_boot_cam") as Node, probe.get(&"_boot_sun") as Node,
		probe.get(&"_warm_holder") as Node, sw_node]
	probe.call(&"_on_skip_pressed")
	probe.call(&"_on_skip_confirm")
	_check(int(probe.get(&"_state")) == Boot.State.PRE_HANDOFF, "skip probe reaches PRE_HANDOFF")
	_skip_probe = probe


func _check_skip_handoff_done() -> void:
	_check(_skip_probe == null or not is_instance_valid(_skip_probe), "skipped Boot frees itself after handoff")
	var all_dropped := true
	for n in _skip_dropped:
		if is_instance_valid(n):
			all_dropped = false
	_check(all_dropped, "skip frees BootCamera, BootSun, WarmHolder, and the shader warm node")
	_skip_dropped.clear()
	_check(_skip_sw != null and bool(_skip_sw.get(&"handled_by_boot")), "skip sets ShaderWarmup.handled_by_boot")
	_check(FileAccess.get_file_as_string(_skip_build_file) == "stamp=%s\nwarmed=0\n" % _skip_stamp,
		"skip doesn't call mark_warmed() (warmed stays 0)")
	_check(ShaderRefresh.needs_compile(), "after a skip the next start warms again (needs_compile)")
	_check(current_scene != null and current_scene.name == "SkipMain", "skip hands off to Main")
	_check(current_scene != null and bool(current_scene.get(&"saw_priority_in_ready"))
		and str(current_scene.get(&"saw_priority_was")) == "Normal",
		"skip hands the lowered priority to Main, which restores it")
	_reset_refresh_overrides()
	if _handoff_temp != "":
		SafeDelete.remove_tree_checked(_handoff_temp)
		_handoff_temp = ""


func _check_pipeline_warm_and_addons_source() -> void:
	var PipelineWarm := load("res://scripts/world/pipeline_warm.gd") as Script
	_check(PipelineWarm != null, "PipelineWarm loads cleanly")
	if PipelineWarm != null:
		PipelineWarm.call(&"_read_args")
		var was_enabled := bool(PipelineWarm.get(&"enabled"))
		var was_hold := int(PipelineWarm.get(&"hold_msec"))
		var known_was: Dictionary = (PipelineWarm.get(&"_known") as Dictionary).duplicate()
		var ready_was: Dictionary = (PipelineWarm.get(&"_ready") as Dictionary).duplicate()
		var models_was: Dictionary = (PipelineWarm.get(&"_models") as Dictionary).duplicate()
		var extras_was: Dictionary = (PipelineWarm.get(&"_extras") as Dictionary).duplicate()
		var wait_was: Dictionary = (PipelineWarm.get(&"_extras_wait") as Dictionary).duplicate()
		var seen_was: Dictionary = (PipelineWarm.get(&"_seen_mesh") as Dictionary).duplicate()
		var pw_holder := Node3D.new()
		root.add_child(pw_holder)
		(PipelineWarm.get(&"_known") as Dictionary).clear()
		(PipelineWarm.get(&"_ready") as Dictionary).clear()
		(PipelineWarm.get(&"_models") as Dictionary).clear()
		(PipelineWarm.get(&"_extras") as Dictionary).clear()
		(PipelineWarm.get(&"_extras_wait") as Dictionary).clear()
		(PipelineWarm.get(&"_seen_mesh") as Dictionary).clear()
		PipelineWarm.set(&"enabled", true)
		PipelineWarm.set(&"hold_msec", 1000)
		PipelineWarm.call(&"attach", pw_holder)
		_check(int(PipelineWarm.call(&"blocking_pending_count")) == 0,
			"PipelineWarm.blocking_pending_count() starts at 0")
		var box_block := BoxMesh.new()
		var box_bg := BoxMesh.new()
		PipelineWarm.call(&"mesh_ready", box_block)
		_check(int(PipelineWarm.call(&"blocking_pending_count")) == 1 and int(PipelineWarm.call(&"pending_count")) == 1,
			"PipelineWarm.mesh_ready() increments blocking_pending_count() to 1")
		PipelineWarm.call(&"_mesh_ready", box_bg, null, GeometryInstance3D.SHADOW_CASTING_SETTING_ON, false)
		_check(int(PipelineWarm.call(&"pending_count")) == 2 and int(PipelineWarm.call(&"blocking_pending_count")) == 1,
			"non-blocking _mesh_ready() does not inflate blocking_pending_count()")
		PipelineWarm.call(&"attach", pw_holder)
		_check(int(PipelineWarm.call(&"blocking_pending_count")) == 0,
			"PipelineWarm.attach() clears blocking_pending_count() to 0")
		pw_holder.free()
		PipelineWarm.set(&"_known", known_was)
		PipelineWarm.set(&"_ready", ready_was)
		PipelineWarm.set(&"_models", models_was)
		PipelineWarm.set(&"_extras", extras_was)
		PipelineWarm.set(&"_extras_wait", wait_was)
		PipelineWarm.set(&"_seen_mesh", seen_was)
		PipelineWarm.set(&"enabled", was_enabled)
		PipelineWarm.set(&"hold_msec", was_hold)

	ShaderRefresh.reset_cache()
	_check(not ShaderRefresh._has_cached_stamp and not ShaderRefresh._has_cached_addon_dirs,
		"ShaderRefresh.reset_cache() clears boot test caches")
	var aw_src := FileAccess.get_file_as_string("res://scripts/menu/addons_window.gd")
	_check(aw_src != "" and not aw_src.contains("\\u0000") and aw_src.to_utf8_buffer().find(0) < 0,
		"addons_window.gd contains zero NUL / \\u0000")


func _finish() -> void:
	TestEnv.clean()
	print("BOOT SCREEN FAILS: %d" % _fails)
	quit(1 if _fails > 0 or not _saw_main else 0)
