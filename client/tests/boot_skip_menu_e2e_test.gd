extends Node
## End to end, boot side: the boot screen's Skip (real ShaderWarmup, forced cold, temp build file) -> hand-off -> a FrontEnd over a stand-in main
## opens dark (no MenuBackground, warm-up resumed), finishes with the real ShaderRefresh.mark_warmed (build file warmed=1), then nothing is left.
## Run headless: godot --headless --audio-driver Dummy --path client --log-file <abs> res://tests/boot_skip_menu_e2e_test.tscn
## `skip`: a few frames of real warm-up, Skip -> warning -> Skip again; warmed stays 0.
## `full`: no skip, waits for the real warm-up to finish; warmed becomes 1.
## Prints "BOOT SKIP MENU E2E FAILS: N". RenderWarm.begin_staged returns null headless, so the renderer phase isn't covered.

const Boot := preload("res://scripts/menu/boot.gd")
const ShaderRefresh := preload("res://scripts/menu/shader_refresh.gd")
const FrontEndScript := preload("res://scripts/menu/front_end.gd")
const MenuWarmup := preload("res://scripts/menu/menu_warmup.gd")
const SafeDelete := preload("res://scripts/safe_delete.gd")

var _fails := 0
var _mode := "skip"
var _probe: Node = null
var _temp := ""
var _build_file := ""
var _stamp := ""
var _frames := 0
var _phase := 0
var _dropped: Array = []
var _sw_script: Script = null
var _fe: Node = null
var _main: Node = null
var _warm: Node = null
var _p3 := 0


func _check(cond: bool, what: String) -> void:
	print(("ok   " if cond else "FAIL ") + what)
	if not cond:
		_fails += 1


func _ready() -> void:
	var args := OS.get_cmdline_user_args()
	_temp = OS.get_temp_dir().replace("\\", "/").path_join("zenith-tests/boot-skip-menu-e2e-%d" % OS.get_process_id())
	DirAccess.make_dir_recursive_absolute(_temp.path_join("shader_cache"))
	_build_file = _temp.path_join("build-stamp.txt")
	ShaderRefresh.headless_override = 0
	ShaderRefresh.build_file_override = _build_file
	ShaderRefresh.cache_dirs_override = [_temp.path_join("shader_cache")]
	ShaderRefresh.addon_roots_override = []
	ShaderRefresh.user_args_override = PackedStringArray()
	ShaderRefresh.driver_override = "vulkan"
	_stamp = ShaderRefresh.build_stamp()
	var f := FileAccess.open(_build_file, FileAccess.WRITE)
	f.store_string("stamp=%s\nwarmed=0\n" % _stamp)
	f.close()
	_check(ShaderRefresh.needs_compile(), "forced cold: needs_compile before")

	var ps := GDScript.new()
	ps.source_code = "extends \"res://scripts/menu/boot.gd\"\nfunc _ready() -> void:\n\tpass\n"
	ps.reload()
	var ms := GDScript.new()
	ms.source_code = "extends Node\n"
	ms.reload()
	var dm := Node.new()
	dm.name = "RealMain"
	dm.set_script(ms)
	var packed := PackedScene.new()
	packed.pack(dm)
	dm.free()
	_sw_script = ResourceLoader.load(Boot.SHADER_WARMUP_PATH) as Script
	_probe = ps.new()
	_probe.name = "BootRealProbe"
	add_child(_probe)
	_probe.call(&"_setup_3d_rig")
	_probe.call(&"_build_ui")
	_probe.set(&"_safe_compile", true)
	_probe.set(&"_shader_warmup_script", _sw_script)
	_probe.set(&"_render_warm_script", ResourceLoader.load(Boot.RENDER_WARM_PATH))
	_probe.set(&"_main_packed", packed)
	_probe.set(&"_state", Boot.State.WARM_SHADERS)


func _process(_d: float) -> void:
	_frames += 1
	if _frames > 30000:
		_check(false, "timed out in phase %d (probe state %s)" % [_phase, str(_probe.get(&"_state")) if is_instance_valid(_probe) else "freed"])
		_end()
		return
	match _phase:
		0:
			if _frames >= 12 and _probe.get(&"_shader_warm") != null and int(_probe.get(&"_state")) == Boot.State.WARM_SHADERS:
				var w := _probe.get(&"_shader_warm") as Node
				_check(w != null and not bool(w.call(&"is_done")), "boot warm-up running")
				_probe.call(&"_on_skip_pressed")
				_probe.call(&"_on_skip_confirm")
				_check(bool(_probe.get(&"_skipped")), "skipped")
				_phase = 1
		1:
			if not is_instance_valid(_probe):
				_check(FileAccess.get_file_as_string(_build_file).contains("warmed=0"), "after skip: build file warmed=0")
				_check(MenuWarmup.pending(), "after hand-off: the skip's record is pending")
				_fe = FrontEndScript.new()
				add_child(_fe)
				var stand := GDScript.new()
				stand.source_code = "extends Node3D\nvar hud = null\nvar addons = null\nvar world = null\nvar rig = null\nvar avatar = null\nvar backdrop_recorder = null\nfunc set_game_input(_on: bool) -> void:\n\tpass\n"
				stand.reload()
				_main = stand.new()
				_main.name = "FakeMain"
				add_child(_main)
				_fe.main = _main
				_fe._show_background(true)
				_warm = _fe._menu_warm
				_check(_warm != null and _fe._background == null, "menu opens dark: warm-up node, no MenuBackground")
				_check(_main.find_children("MenuBackground", "", true, false).is_empty(), "no MenuBackground node under main")
				var sw := _warm.get(&"shader_warm") as Node if _warm != null else null
				_check(sw != null, "menu's ShaderWarmup resumed (shaders were left)")
				_phase = 2
				_p3 = _frames
		2:
			if _warm != null and is_instance_valid(_warm) and str(_warm.get(&"stage")) == "fade":
				_check(FileAccess.get_file_as_string(_build_file).contains("warmed=1"), "finish: real mark_warmed wrote warmed=1")
				_check(not ShaderRefresh.needs_compile(), "finish: needs_compile false")
				_check(not MenuWarmup.pending(), "finish: record cleared")
				_check(_fe._background != null, "finish: live backdrop made")
				_phase = 3
			elif _frames - _p3 > 25000:
				_check(false, "menu warm-up never finished")
				_end()
		3:
			if not is_instance_valid(_warm):
				var left := 0
				for c in get_tree().root.find_children("*", "", true, false):
					var n := str(c.name)
					if n.begins_with("ShaderWarmup") or n.begins_with("RenderWarm") or n.begins_with("MenuWarm") or n.begins_with("DarkFill"):
						left += 1
				_check(left == 0, "after the fade: no warm-up/fill nodes left (%d)" % left)
				_end()


func _end() -> void:
	if _sw_script != null:
		_sw_script.set(&"boot_skip", {})
	if _fe != null and is_instance_valid(_fe):
		_fe.queue_free()
	if _main != null and is_instance_valid(_main):
		_main.queue_free()
	SafeDelete.remove_tree_checked(_temp)
	print("BOOT SKIP MENU E2E FAILS: %d" % _fails)
	set_process(false)
	get_tree().quit(1 if _fails > 0 else 0)
