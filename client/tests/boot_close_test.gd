extends SceneTree
## Closing on the loading screen (boot.gd, menu/exit_guard.gd, world/workers.gd): no new pipelines, a line on the screen, a
## wait for the ones Godot's workers still have, then the end; and what happens when they don't get done. Minimised, the
## warm-up stands still.
## Run headless: godot --headless --audio-driver Dummy --path client --log-file "<abs>" -s res://tests/boot_close_test.gd

const TestEnv := preload("res://tests/test_env.gd")
const ExitGuard := preload("res://scripts/menu/exit_guard.gd")
const Workers := preload("res://scripts/world/workers.gd")


class Gate extends RefCounted:
	var open := false


var _fails := 0
var _ended: Array[String] = []
var _gate := Gate.new()
var _tasks := PackedInt64Array()
var _frames := 0
var _probe: Node = null
var _crossed: Node = null
var _asked_cross := false
var _ended_well := false


func _check(cond: bool, what: String) -> void:
	print(("ok   " if cond else "FAIL ") + what)
	if not cond:
		_fails += 1


func _initialize() -> void:
	TestEnv.isolate("boot-close")
	ExitGuard.end_override = func(why: String) -> void: _ended.append(why)


func _process(_delta: float) -> bool:
	if not _asked_cross:  # (a freed _crossed is null again)
		_asked_cross = true
		_close_by_cross()
		return false
	if _frames == 0:
		if not _check_cross():
			return false
	_frames += 1
	if _frames == 1:
		_fill_queue()
		_check_minimised()
		_check_wait_then_cut_off()
		_check_asked_again()
		_check_shutdown_with_tasks_left()
		_probe = _closing_probe()
		_gate.open = true
		return false
	_probe.call(&"_step")
	if int(_probe.get(&"_state")) != int(_probe.State.DONE) and _frames < 2000:
		return false
	_check(int(_probe.get(&"_state")) == int(_probe.State.DONE), "the workers done: the screen ends by itself")
	_check(_ended.size() == 3, "the workers done: Godot ends as usual, nothing cut off")
	for id in _tasks:
		WorkerThreadPool.wait_for_task_completion(id)
	_check(Workers.settle(2000), "nothing left waiting afterwards")
	_probe.free()
	TestEnv.clean()
	_ended_well = true
	print("BOOT CLOSE FAILS: %d" % _fails)
	quit(1 if _fails > 0 else 0)
	return false


## Godot ends the frame a close was taken for the program's end: nothing after it runs.
func _finalize() -> void:
	if not _ended_well:
		print("FAIL the test ended early: the window's cross ended Godot before the closing screen")
		quit(1)


## As Window does for the cross and Alt+F4: every node is told, then the signal Godot itself listens to.
func _close_by_cross() -> void:
	_crossed = _make_probe()
	_crossed.set(&"_state", _crossed.State.LOAD_MAIN)
	_crossed.call(&"_open")
	_crossed.set_process(false)
	root.propagate_notification(Node.NOTIFICATION_WM_CLOSE_REQUEST)
	root.close_requested.emit()


## The frame after. True once the main scene that _open() asked for has arrived.
func _check_cross() -> bool:
	if _crossed.name != &"Checked":
		_crossed.name = &"Checked"
		_check(int(_crossed.get(&"_state")) == int(_crossed.State.CLOSING), "the window's cross: the closing screen, Godot goes on")
		ExitGuard._disarm()
	if ResourceLoader.load_threaded_get_status("res://scenes/main.tscn") == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
		return false
	_crossed.free()
	Workers.closing = false
	Workers.quitting = false
	var over := _make_probe()
	auto_accept_quit = false
	var packed := PackedScene.new()
	var plain := Node.new()
	packed.pack(plain)
	plain.free()
	over.set(&"_main_packed", packed)
	over.call(&"_handoff")
	_check(auto_accept_quit, "handed over: a game without a menu still ends by the cross")
	over.free()
	_check_fallback()
	_check_guard()
	return true


func _check_fallback() -> void:
	var probe := _make_probe()
	auto_accept_quit = false
	probe.call(&"_fallback_to_main")
	_check(auto_accept_quit and probe.has_meta("changed"), "no main scene to hand over to: it is changed to, and the cross ends Godot again")
	probe.free()


func _check_guard() -> void:
	var saved_was := Workers.saved
	Workers.saved = true
	_check(not ExitGuard._waits(9000, 8000), "the guard: everything saved, its time is up")
	var gate := Gate.new()
	var id := Workers.add(func() -> void:
		while not gate.open:
			OS.delay_msec(2))
	_check(ExitGuard._waits(9000, 8000) and not ExitGuard._waits(ExitGuard.SAVES_MSEC, 8000), "a file still being written has until SAVES_MSEC")
	gate.open = true
	WorkerThreadPool.wait_for_task_completion(id)
	var stuck := Gate.new()
	var read := Workers.add_droppable(func() -> void:
		while not stuck.open:
			OS.delay_msec(2))
	_check(not ExitGuard._waits(9000, 8000) and Workers.must_finish() == 0, "a model read that sticks holds nothing up")
	stuck.open = true
	WorkerThreadPool.wait_for_task_completion(read)
	Workers.saved = saved_was


## Stands in for the pipelines a first start asked for: more low-priority tasks than run at once.
func _fill_queue() -> void:
	var gate := _gate
	var work := func() -> void:
		while not gate.open:
			OS.delay_msec(2)
	for i in OS.get_processor_count() * 2:
		_tasks.append(Workers.add_frame(work, false, "test"))


func _make_probe() -> Node:
	var ps := GDScript.new()
	ps.source_code = "extends \"res://scripts/menu/boot.gd\"\nfunc _ready() -> void:\n\tset_process(false)\n"
	ps.source_code += "func _change_to_main() -> void:\n\tset_meta(\"changed\", true)\n"
	ps.reload()
	var probe: Node = ps.new()
	root.add_child(probe)
	probe.call(&"_build_ui")
	var holder := Node3D.new()
	probe.add_child(holder)
	var shaders := Node3D.new()
	holder.add_child(shaders)
	var render := Node.new()
	probe.add_child(render)
	var vp := SubViewport.new()
	vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	render.add_child(vp)
	probe.set(&"_warm_holder", holder)
	probe.set(&"_shader_warm", shaders)
	probe.set(&"_render_warm", render)
	probe.set(&"_state", probe.State.WARM_SHADERS)
	return probe


func _closing_probe() -> Node:
	var probe := _make_probe()
	probe.call(&"_quit_requested")
	return probe


func _check_minimised() -> void:
	var probe := _make_probe()
	var shaders: Node = probe.get(&"_shader_warm")
	probe.call(&"_hold_warmups_while", true)
	_check(not shaders.can_process() and not (probe.get(&"_render_warm") as Node).can_process(), "minimised: both warm-ups stand still")
	probe.call(&"_hold_warmups_while", false)
	_check(shaders.can_process(), "back again: they go on")
	probe.free()


func _check_wait_then_cut_off() -> void:
	var probe := _closing_probe()
	var closing := int(probe.State.CLOSING)
	_check(int(probe.get(&"_state")) == closing, "a close during the warm-up waits instead of ending right away")
	_check(Workers.closing and Workers.quitting, "work of no use any more is left out from here")
	var render: Node = probe.get(&"_render_warm")
	_check((probe.get(&"_shader_warm") as Node).process_mode == Node.PROCESS_MODE_DISABLED
		and render.process_mode == Node.PROCESS_MODE_DISABLED, "both warm-ups stand still: no new pipelines")
	_check(not (probe.get(&"_warm_holder") as Node3D).visible
		and (render.get_child(0) as SubViewport).render_target_update_mode == SubViewport.UPDATE_DISABLED,
		"their objects are drawn no more")
	_check((probe.get(&"_status_label") as Label).text == "Closing Zenith…", "the screen says it is closing")
	for i in 5:
		probe.call(&"_step")
	_check(int(probe.get(&"_state")) == closing and _ended.is_empty(), "it goes on waiting while a worker is busy")
	probe.set(&"_closing_msec", Time.get_ticks_msec() - ExitGuard.BOOT_MSEC)
	probe.call(&"_step")
	_check(_ended.size() == 1 and int(probe.get(&"_state")) == int(probe.State.DONE),
		"past the limit it is ended at once, not left to Godot's shutdown")
	probe.free()


func _check_asked_again() -> void:
	var probe := _closing_probe()
	_check(_ended.size() == 1, "the first close only waits")
	probe.call(&"_quit_requested")
	_check(_ended.size() == 2, "closing again ends it at once")
	probe.free()


func _check_shutdown_with_tasks_left() -> void:
	ExitGuard.tree_ended()
	_check(_ended.size() == 3, "any quit with tasks still waiting after the wait is ended at once")
