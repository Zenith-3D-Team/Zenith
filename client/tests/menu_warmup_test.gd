extends Node
## The dark menu after the boot screen's Skip (menu_warmup.gd, front_end.gd _show_background, --skip-menu):
## the menu opens on the dark fill + status line with no MenuBackground, the real ShaderWarmup resumes
## and advances, a game starting stops it (no mark_warmed, the skip's record kept), the menu again
## resumes it, its finish calls mark_warmed and brings the live MenuBackground in under the fading fill,
## then nothing of it is left; --skip-menu=live and a start without a skip show the backdrop at once.
## Run headless: godot --headless --audio-driver Dummy --path client --log-file <abs> res://tests/menu_warmup_test.tscn
## Prints "MENU WARMUP FAILS: N". RenderWarm returns null headless: its stage is passed straight through.

const TestEnv := preload("res://tests/test_env.gd")
const FrontEndScript := preload("res://scripts/menu/front_end.gd")
const MenuWarmup := preload("res://scripts/menu/menu_warmup.gd")
const ShaderWarmup := preload("res://scripts/world/shader_warmup.gd")
const Switches := preload("res://scripts/switches.gd")

var _fails := 0
var _frames := 0
var _phase := 0
var _phase_frame := 0
var _marks := 0
var _fe: Node = null
var _main: Node = null
var _warm: Node = null
var _done_at_stop := 0
var _fill: ColorRect = null


func _check(cond: bool, what: String) -> void:
	print(("ok   " if cond else "FAIL ") + what)
	if not cond:
		_fails += 1


func _skip_record() -> Dictionary:
	return {"shaders_left": true, "render_left": true, "include_all": true, "dirs": [], "warmup_ran": true}


func _ready() -> void:
	TestEnv.isolate("menu-warmup")
	_check(MenuWarmup.menu_mode(PackedStringArray()) == "dark", "--skip-menu defaults to dark")
	_check(MenuWarmup.menu_mode(PackedStringArray(["--skip-menu=live"])) == "live", "--skip-menu=live")
	_check(MenuWarmup.menu_mode(PackedStringArray(["--skip-menu=dark"])) == "dark", "--skip-menu=dark")
	_check(Switches.is_known("--skip-menu=live"), "--skip-menu is registered in switches.gd")
	var t := MenuWarmup.status_text(0.42, 100.0)
	_check(t == "Preparing shaders in the background: 42% (about 1m 40s)", "status text: %s" % t)
	_check(MenuWarmup.status_text(0.0, -1.0) == "Preparing shaders in the background: 0% (estimating…)", "status text before an ETA")
	_check(MenuWarmup.status_text(1.0, 3.0).contains("99% (about 3s)"), "status never says 100% while running")
	MenuWarmup.mark_warmed_override = func() -> void: _marks += 1
	Switches.set_test_args(PackedStringArray())
	ShaderWarmup.boot_skip = {}
	_check(not MenuWarmup.pending(), "nothing pending without a skip")
	ShaderWarmup.boot_skip = _skip_record()
	_check(MenuWarmup.pending(), "pending after a skip")

	_fe = FrontEndScript.new()
	add_child(_fe)
	var stand := GDScript.new()
	stand.source_code = "extends Node3D\nvar hud = null\nvar addons = null\nvar world = null\nvar rig = null\nvar avatar = null\nvar backdrop_recorder = null\nfunc set_game_input(_on: bool) -> void:\n\tpass\n"
	stand.reload()
	_main = stand.new()
	_main.name = "FakeMain"
	add_child(_main)
	_fe.main = _main


func _count_named(prefix: String) -> int:
	var n := 0
	for c in _main.find_children("*", "", true, false):
		if str(c.name).begins_with(prefix):
			n += 1
	return n


func _next(p: int) -> void:
	_phase = p
	_phase_frame = _frames


func _process(_d: float) -> void:
	_frames += 1
	if _frames > 20000:
		_check(false, "timed out in phase %d" % _phase)
		_end()
		return
	var in_phase := _frames - _phase_frame
	match _phase:
		0:
			if _frames == 2:
				_fe._show_background(true)
				_warm = _fe._menu_warm
				_check(_fe._background == null, "dark: no MenuBackground after a skip")
				_check(_warm != null and _warm.get_parent() == _main, "dark: the menu warm-up node is under main")
				_check(_count_named("MenuBackground") == 0, "dark: nothing named MenuBackground")
				_fill = _warm.get(&"fill") as ColorRect if _warm != null else null
				_check(_fill != null and _fill.color == Color8(26, 25, 26) and _fill.mouse_filter == Control.MOUSE_FILTER_IGNORE,
					"dark: the fill in the boot screen's colour, mouse passes through")
				var lbl := _warm.get(&"status_label") as Label if _warm != null else null
				_check(lbl != null and lbl.text.begins_with("Preparing shaders in the background: "), "dark: status line %s" % (lbl.text if lbl else "none"))
				var layer := _fill.get_parent() as CanvasLayer if _fill != null else null
				_check(layer != null and layer.layer < (_fe as CanvasLayer).layer, "dark: the fill is below the menu's layer")
				var sw := _warm.get(&"shader_warm") as Node if _warm != null else null
				_check(sw != null and sw.get_parent() != null, "dark: the real ShaderWarmup resumed")
				var cam := _warm.find_child("MenuWarmCamera", true, false) as Camera3D if _warm != null else null
				_check(cam != null, "dark: the warm-up has its own camera")
				_fe._show_background(true)
				_check(_fe._menu_warm == _warm, "a second show keeps the one warm-up")
				_next(1)
		1:
			# Early: --warm-ahead (the default) finishes the whole list in ~40 frames headless.
			if in_phase == 8:
				var sw := _warm.get(&"shader_warm") as Node
				_check(sw != null and maxi(int(sw.get(&"done_count")), int(sw.get(&"arrived_count"))) > 0 and not bool(sw.call(&"is_done")),
					"the warm-up advances (%s / %s)" % [sw.get(&"done_count") if sw else "-", sw.get(&"total_count") if sw else "-"])
				_done_at_stop = int(sw.get(&"done_count")) if sw else 0
				# A game starting: _enter_game calls _show_background(false).
				_fe._show_background(false)
				_check(_fe._menu_warm == null, "game start: the warm-up dropped")
				_check(_marks == 0, "game start: no mark_warmed")
				_check(MenuWarmup.pending(), "game start: the skip's record kept for the next menu")
				_check(_fe._background == null, "game start: no backdrop")
				_next(2)
		2:
			if in_phase == 3:
				_check(_count_named("MenuWarmup") == 0 and _count_named("ShaderWarmup") == 0 and _count_named("MenuWarm") == 0,
					"game start: nothing of the warm-up left")
				_check(not is_instance_valid(_warm), "game start: the warm-up node freed")
				# Back in the menu.
				_fe._show_background(true)
				_warm = _fe._menu_warm
				_check(_warm != null and _fe._background == null, "back in the menu: dark again, resumed")
				_next(3)
		3:
			if _warm != null and is_instance_valid(_warm) and str(_warm.get(&"stage")) == "fade":
				_check(_marks == 1, "finish: mark_warmed once")
				_check(not MenuWarmup.pending(), "finish: the skip's record cleared")
				_check(_fe._background != null and _fe._background.get_parent() == _main, "finish: the live MenuBackground shown")
				_check(_warm.find_child("MenuWarmCamera", true, false) == null, "finish: the warm-up camera gone")
				_check(_warm.get(&"status_label") == null, "finish: the status line gone")
				_fill = _warm.get(&"fill") as ColorRect
				_next(4)
		4:
			if in_phase == 2:
				_check(_fill != null and is_instance_valid(_fill) and _fill.modulate.a <= 1.0, "fade: the fill fading (%.2f)" % (_fill.modulate.a if _fill else -1.0))
			if not is_instance_valid(_warm):
				_check(_count_named("MenuWarm") == 0 and _count_named("ShaderWarmup") == 0, "after the fade: nothing of it left")
				_check(_fe._background != null, "after the fade: the backdrop stays")
				_fe._show_background(false)
				# --skip-menu=live: the backdrop straight away, as before.
				ShaderWarmup.boot_skip = _skip_record()
				Switches.set_test_args(PackedStringArray(["--skip-menu=live"]))
				_fe._show_background(true)
				_check(_fe._background != null and _fe._menu_warm == null, "--skip-menu=live: the backdrop at once")
				_fe._show_background(false)
				# No skip: as before.
				Switches.set_test_args(PackedStringArray())
				ShaderWarmup.boot_skip = {}
				_fe._show_background(true)
				_check(_fe._background != null and _fe._menu_warm == null, "no skip: the backdrop at once")
				_check(_marks == 1, "no further mark_warmed")
				_fe._show_background(false)
				_next(5)
		5:
			if in_phase == 3:
				_end()


func _end() -> void:
	MenuWarmup.mark_warmed_override = Callable()
	ShaderWarmup.boot_skip = {}
	Switches.reset_cache()
	print("MENU WARMUP FAILS: %d" % _fails)
	set_process(false)
	_fe.queue_free()
	_main.queue_free()
	await get_tree().process_frame
	get_tree().quit(1 if _fails > 0 else 0)
