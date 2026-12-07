extends Node
## Edge cases of the dark menu after the boot screen's Skip (menu_warmup.gd), beside menu_warmup_test.gd:
## skip in the renderer stage, a skip where the boot never ran the shader warm-up (no mark_warmed), a stop
## during the renderer stage then a resume (shaders not redone), a game start during the 1 s fade, a menu
## backdrop rebuild while dark, --boot-screen=off, and nothing left behind.
## Run headless: godot --headless --audio-driver Dummy --path client --log-file <abs> res://tests/menu_warmup_edge_test.tscn
## Prints "MENU WARMUP EDGE FAILS: N". RenderWarm returns null headless: a stub node stands in for it where a stage must be held.
## Steps wait on conditions (the warm-up's stage, nothing left behind), each with a generous frame cap
## (WAIT_CAP), never on a fixed frame count, so a busy PC (slower shader items, long frames) can't change
## the result; the 1 s fade's game start happens the frame the fade is seen. Between cases and before
## quitting it also waits for the backdrop's model reads on worker threads (pumping ModelLibrary.poll(), as
## the backdrop would), then waits for workers the way main.gd's _exit_tree does: Godot crashes or hangs on
## its way out with a task still running (seen once in five runs on a busy PC before this).

const FrontEndScript := preload("res://scripts/menu/front_end.gd")
const MenuWarmup := preload("res://scripts/menu/menu_warmup.gd")
const ShaderWarmup := preload("res://scripts/world/shader_warmup.gd")
const Switches := preload("res://scripts/switches.gd")
const TestEnv := preload("res://tests/test_env.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const ModelLods := preload("res://scripts/world/model_lods.gd")
const ItemModels := preload("res://scripts/world/item_models.gd")
const BeltLods := preload("res://scripts/world/belt_lods.gd")
const CliffWall := preload("res://scripts/world/cliff_wall.gd")

const WAIT_CAP := 20000  # frames one wait may take before it fails
const TOTAL_CAP := 120000  # frames for the whole test

var _fails := 0
var _step_frames := 0
var _frames := 0
var _marks := 0
var _fe: Node = null
var _main: Node = null
var _steps: Array = []
var _step := 0
var _wait := 0
var _warm: Node = null
var _stub: Node = null
var _lod_proxy: ArrayMesh = null


func _check(cond: bool, what: String) -> void:
	print(("ok   " if cond else "FAIL ") + what)
	if not cond:
		_fails += 1


func _rec(shaders_left: bool, ran: bool) -> Dictionary:
	return {"shaders_left": shaders_left, "render_left": true, "include_all": true, "dirs": [], "warmup_ran": ran}


func _count(prefix: String) -> int:
	var n := 0
	for c in get_tree().root.find_children("*", "", true, false):
		if str(c.name).begins_with(prefix):
			n += 1
	return n


func _leftover_names() -> String:
	var out := []
	for c in get_tree().root.find_children("*", "", true, false):
		var n := str(c.name)
		for p in ["ShaderWarmup", "RenderWarm", "MenuWarmup", "MenuWarmLayer", "MenuWarmCamera", "MenuWarmSun", "DarkFill", "WarmHolder"]:
			if n.begins_with(p):
				out.append("%s(%s)" % [n, c.get_parent().name if c.get_parent() else "-"])
	return ", ".join(out)


## What keeps _wait_clean waiting besides leftover nodes: the front end's warm-up, ModelLibrary's
## reads/remnants/packs, ModelLods' queued and running jobs.
func _busy_names() -> String:
	var out := []
	if _fe._menu_warm != null:
		out.append("menu_warm")
	if not ModelLibrary._jobs.is_empty():
		out.append("ModelLibrary jobs %d %s" % [ModelLibrary._jobs.size(), str(ModelLibrary._jobs.keys().slice(0, 6))])
	if not ModelLibrary._remnant_jobs.is_empty():
		out.append("ModelLibrary remnants %d" % ModelLibrary._remnant_jobs.size())
	if not ModelLibrary.ModelPacks.is_ready():
		out.append("ModelPacks not ready")
	if not ModelLods._queue.is_empty() or not ModelLods._running.is_empty():
		var names := []
		for e: Array in ModelLods._queue + ModelLods._running:
			var m: Variant = e[e.size() - 1]
			names.append(str((m as Mesh).resource_name) if m is Mesh else "?")
		out.append("ModelLods queued %d running %d %s" % [ModelLods._queue.size(), ModelLods._running.size(), str(names.slice(0, 6))])
	return ", ".join(out) if not out.is_empty() else "none"


func _leftovers() -> int:
	return _count("ShaderWarmup") + _count("RenderWarm") + _count("MenuWarmup") + _count("MenuWarmLayer") + _count("MenuWarmCamera") + _count("MenuWarmSun") + _count("DarkFill") + _count("WarmHolder")


func _ready() -> void:
	TestEnv.isolate("menu-warmup-edge")
	MenuWarmup.mark_warmed_override = func() -> void: _marks += 1
	Switches.set_test_args(PackedStringArray())
	ShaderWarmup.boot_skip = {}
	_fe = FrontEndScript.new()
	add_child(_fe)
	var stand := GDScript.new()
	stand.source_code = "extends Node3D\nvar hud = null\nvar addons = null\nvar world = null\nvar rig = null\nvar avatar = null\nvar backdrop_recorder = null\nfunc set_game_input(_on: bool) -> void:\n\tpass\n"
	stand.reload()
	_main = stand.new()
	_main.name = "FakeMain"
	add_child(_main)
	_fe.main = _main
	var st := GDScript.new()
	st.source_code = "extends Node\nvar done_count := 1\nvar total_count := 3\nvar current_label := \"stub\"\nfunc is_done() -> bool:\n\treturn false\n"
	st.reload()
	_stub = st.new()
	_stub.name = "RenderWarmStub"
	_steps = [
		_a_render_stage, _wait_finished, _a_check, _wait_clean,
		_b_not_ran, _wait_finished, _b_check, _wait_clean,
		_c_hold_render, _c_stop, _wait_clean, _c_resume, _wait_finished, _c_check, _wait_clean,
		_d_fade_start, _d_game_start_in_fade, _wait_clean,
		_e_dark_rebuild, _wait_finished, _e_check, _wait_clean,
		_f_boot_screen_off, _wait_clean,
	]


func _process(_d: float) -> void:
	_frames += 1
	if _frames > TOTAL_CAP:
		_check(false, "timed out in step %d" % _step)
		_end()
		return
	if _wait > 0:
		_wait -= 1
		return
	if _step >= _steps.size():
		_end()
		return
	_step_frames += 1
	if _step_frames > WAIT_CAP:
		_check(false, "step %d waited %d frames (leftovers: %s; busy: %s)" % [_step, WAIT_CAP, _leftover_names(), _busy_names()])
		_end()
		return
	var f: Callable = _steps[_step]
	var r: Variant = f.call()
	if r == null or r == true:
		_step += 1
		_step_frames = 0


## Waits until every warm-up, fill and rig node of the case before is gone (freed, not only queued).
func _wait_clean() -> Variant:
	if _fe._background == null:
		# Nobody else makes the finished reads once the backdrop is gone, nor its world's LOD and
		# shadow stand-in jobs (world.gd's _update_shadow_casters polls ModelLods; its _exit_tree's
		# finish_all() waits for running ones but leaves them, and the queued, for the next world).
		ModelLibrary.poll()
		ModelLods.poll()
	if _leftovers() == 0 and _fe._menu_warm == null and not ModelLibrary.busy() and not ModelLods.busy():
		return null
	return false


# A. Skip in the renderer stage: the menu goes straight to its renderer stage, no shader warm-up.
func _a_render_stage() -> Variant:
	ShaderWarmup.boot_skip = _rec(false, true)
	_fe._show_background(true)
	_warm = _fe._menu_warm
	_check(_warm != null and _warm.get(&"shader_warm") == null, "A: no shader warm-up node when no shaders are left")
	_check(str(_warm.get(&"stage")) == "render", "A: straight to the renderer stage")
	_check(_fe._background == null, "A: dark meanwhile")
	return null


func _wait_finished() -> Variant:
	if _warm != null and is_instance_valid(_warm) and str(_warm.get(&"stage")) in ["fade", "done"]:
		return null
	if _warm == null or not is_instance_valid(_warm):
		return null
	return false


func _a_check() -> Variant:
	_check(_marks == 1, "A: finished, mark_warmed once")
	_check(_fe._background != null, "A: live backdrop shown at the finish")
	_check(not MenuWarmup.pending(), "A: record cleared")
	_fe._show_background(false)
	return null


# B. The boot never ran the shader warm-up (--warm-shaders=off): finishes without mark_warmed.
func _b_not_ran() -> Variant:
	_check(_leftovers() == 0, "B: nothing left from A (%s)" % _leftover_names())
	ShaderWarmup.boot_skip = _rec(true, false)
	_fe._show_background(true)
	_warm = _fe._menu_warm
	_check(_warm != null and _warm.get(&"shader_warm") != null, "B: shaders resumed")
	return null


func _b_check() -> Variant:
	_check(_marks == 1, "B: no mark_warmed when the boot's warm-up never ran (marks %d)" % _marks)
	_check(_fe._background != null, "B: backdrop shown anyway")
	_check(not MenuWarmup.pending(), "B: record cleared")
	_fe._show_background(false)
	# As a backdrop chunk asking its shadow stand-in in its last frame (chunk_view.gd): a ModelLods
	# job left queued with no world to poll it (1 run in 5-6 hung here for ever before the test pumped it).
	var sphere := SphereMesh.new()
	sphere.radial_segments = 24
	sphere.rings = 12
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, sphere.get_mesh_arrays())
	_lod_proxy = ModelLods.proxy_for(mesh)
	_check(_lod_proxy != null and ModelLods.busy(), "B: a stand-in job left queued after the backdrop went")
	return null


# C. Stop during the renderer stage, then resume: the shaders are not redone.
func _c_hold_render() -> Variant:
	_check(_leftovers() == 0, "C: nothing left from B (%s)" % _leftover_names())
	_check(_lod_proxy != null and ModelLods.is_ready(_lod_proxy), "C: B's queued stand-in made by the wait")
	ShaderWarmup.boot_skip = _rec(false, true)
	_fe._show_background(true)
	_warm = _fe._menu_warm
	_warm.set(&"render_warm", _stub)
	_warm.add_child(_stub)
	_check(str(_warm.get(&"stage")) == "render", "C: in the renderer stage, held by the stub")
	_wait = 5
	return null


func _c_stop() -> Variant:
	_check(str(_warm.get(&"stage")) == "render", "C: still held after 5 frames")
	var marks := _marks
	ShaderWarmup.boot_skip["shaders_left"] = true  # a stop in the renderer stage must clear this itself
	_fe._show_background(false)
	_check(_fe._menu_warm == null, "C: stopped, dropped")
	_check(_marks == marks, "C: no mark_warmed on a stop")
	_check(MenuWarmup.pending() and not bool(ShaderWarmup.boot_skip.get("shaders_left", true)), "C: record kept, shaders_left false")
	return null


func _c_resume() -> Variant:
	_check(_leftovers() == 0, "C: nothing left after the stop (%s)" % _leftover_names())
	_fe._show_background(true)
	_warm = _fe._menu_warm
	_check(_warm != null and _warm.get(&"shader_warm") == null, "C: resumed without a shader warm-up (not redone)")
	return null


func _c_check() -> Variant:
	_check(_marks == 2, "C: finish after resume marks warmed (marks %d)" % _marks)
	_fe._show_background(false)
	return null


# D. A game start during the 1 s fade: the fill is gone at once.
func _d_fade_start() -> Variant:
	_check(_leftovers() == 0, "D: nothing left from C (%s)" % _leftover_names())
	ShaderWarmup.boot_skip = _rec(false, true)
	_fe._show_background(true)
	_warm = _fe._menu_warm
	return null


func _d_game_start_in_fade() -> Variant:
	if _warm == null or not is_instance_valid(_warm):
		_check(false, "D: the warm-up went before its fade was seen")
		return null
	var st := str(_warm.get(&"stage"))
	if st == "shaders" or st == "render":
		return false
	_check(st == "fade", "D: in the fade (stage %s)" % st)
	_check(_main.find_child("DarkFill", true, false) != null, "D: fill present during the fade")
	var marks := _marks
	_fe._show_background(false)
	_check(_main.find_child("DarkFill", true, false) == null and _main.find_child("MenuWarmup", true, false) == null, "D: fill and node gone at once on a game start")
	_check(_fe._background == null and _fe._menu_warm == null, "D: no backdrop, no warm-up")
	_check(_marks == marks, "D: no second mark_warmed")
	return null


# E. A backdrop rebuild ("Use" in the menu's backdrop picker) while dark: nothing crashes, the backdrop shows after the finish.
func _e_dark_rebuild() -> Variant:
	_check(_leftovers() == 0, "E: nothing left from D (%s)" % _leftover_names())
	ShaderWarmup.boot_skip = _rec(true, true)
	_fe._show_background(true)
	_warm = _fe._menu_warm
	_fe._rebuild_background()
	_check(_fe._menu_warm == _warm and _fe._background == null, "E: rebuild while dark leaves the dark menu alone")
	_fe._rebuild_background()
	return null


func _e_check() -> Variant:
	_check(_fe._background != null, "E: the backdrop shows after the finish")
	_fe._rebuild_background()
	_check(_fe._background != null, "E: rebuild with a backdrop still works")
	_fe._show_background(false)
	return null


# F. --boot-screen=off leaves no skip record: the backdrop at once.
func _f_boot_screen_off() -> Variant:
	_check(_leftovers() == 0, "F: nothing left from E (%s)" % _leftover_names())
	Switches.set_test_args(PackedStringArray(["--boot-screen=off"]))
	ShaderWarmup.boot_skip = {}
	_fe._show_background(true)
	_check(_fe._background != null and _fe._menu_warm == null, "F: --boot-screen=off: the backdrop at once")
	_fe._show_background(false)
	return null


func _end() -> void:
	MenuWarmup.mark_warmed_override = Callable()
	ShaderWarmup.boot_skip = {}
	Switches.reset_cache()
	set_process(false)
	_check(_fe._menu_warm == null, "end: no warm-up held by the front end")
	# As main.gd's _exit_tree: no task left on a worker when Godot quits.
	ModelLibrary.ModelPacks.wait()
	ItemModels.wait_all()
	ModelLibrary.wait_prune()
	ModelLods.finish_all()
	BeltLods.wait_running()
	CliffWall.wait_running()
	print("MENU WARMUP EDGE FAILS: %d" % _fails)
	get_tree().quit(1 if _fails > 0 else 0)
