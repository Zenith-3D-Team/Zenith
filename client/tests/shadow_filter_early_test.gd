extends SceneTree
## The sun's soft shadow filter is set before the loading screen's warm-up, and the game's start sets nothing after it:
## Godot throws every scene pipeline away at each call (sun_shadows.gd --shadow-filter-early).
##   godot --headless --path client --script res://tests/shadow_filter_early_test.gd

const Settings := preload("res://scripts/menu/settings.gd")
const Boot := preload("res://scripts/menu/boot.gd")
const SunShadows := preload("res://scripts/world/sun_shadows.gd")


## Counts what Godot prints as an error.
class Errors extends Logger:
	var _lock := Mutex.new()
	var _seen := PackedStringArray()

	func _log_error(_function: String, _file: String, _line: int, code: String, rationale: String,
			_editor_notify: bool, _error_type: int, _script_backtrace: Array[ScriptBacktrace]) -> void:
		_lock.lock()
		_seen.append(rationale if rationale != "" else code)
		_lock.unlock()

	func take() -> PackedStringArray:
		_lock.lock()
		var out := _seen
		_seen = PackedStringArray()
		_lock.unlock()
		return out


var _failed := 0


func _initialize() -> void:
	_run()


func _check(ok: bool, what: String) -> void:
	print(("ok   " if ok else "FAIL ") + what)
	if not ok:
		_failed += 1


## The loading screen itself, until its warm-up would begin (headless it is passed over, so its script goes on a node that
## is ready already).
func _check_boot() -> void:
	Settings.set_value("graphics", "shadows", "ultra", false)
	Settings.set_value("graphics", "look", "factorio", false)
	SunShadows.prepare_filter("low", "factorio", PackedStringArray())
	var boot := Node3D.new()
	root.add_child(boot)
	boot.set_script(Boot)
	boot.set_process(false)
	boot.call(&"_open")
	var before := SunShadows.filter_calls
	var until := Time.get_ticks_msec() + 120000
	while int(boot.get(&"_state")) == Boot.State.LOAD_MAIN and Time.get_ticks_msec() < until:
		await process_frame
		boot.call(&"_step")
	_check(int(boot.get(&"_state")) == Boot.State.APPLY_WINDOW and SunShadows.filter_calls == before + 1
		and SunShadows._rs_filter == SunShadows.ULTRA_FILTER, "the loading screen sets the player's filter before its warm-up")
	auto_accept_quit = true
	boot.free()


## A game's start as main.gd and looks.gd do it: the calls to the renderer it takes.
func _start(q: String, sun_size: float) -> int:
	var before := SunShadows.filter_calls
	var sun := DirectionalLight3D.new()
	root.add_child(sun)
	var ss := SunShadows.new()
	ss.sun = sun
	ss.start_with(q)
	root.add_child(ss)
	ss.set_look(0.0)  # the look before is taken off
	ss.set_look(sun_size)
	ss.apply_quality(q)
	ss.set_look(0.0)  # the settings put the look on again
	ss.set_look(sun_size)
	await process_frame
	await process_frame
	ss.queue_free()
	sun.queue_free()
	await process_frame
	return SunShadows.filter_calls - before


func _run() -> void:
	await process_frame
	var none := PackedStringArray()
	Settings.set_value("addon_soft_one", "pcss", true, false)
	Settings.set_value("addon_hard", "pcss", false, false)
	for q: String in ["low", "medium", "high", "ultra", "off"]:
		for look: String in ["factorio", "hard/look", "soft-one/look"]:
			var size := 1.4 if look == "soft-one/look" else 0.0
			SunShadows.prepare_filter(q, look, none)
			var want := SunShadows.filter_for(q, size > 0.0)
			_check(SunShadows._rs_filter == want, "%s, %s: set on the loading screen" % [q, look])
			var calls := await _start(q, size)
			_check(calls == 0 and SunShadows._rs_filter == want, "%s, %s: the start sets nothing more (%d calls)" % [q, look, calls])
	var errors := Errors.new()
	OS.add_logger(errors)
	SunShadows.prepare_filter("ultra", "never-saved/look", none)
	OS.remove_logger(errors)
	var printed := errors.take()
	_check(printed.is_empty() and SunShadows._rs_filter == SunShadows.ULTRA_FILTER, "a look whose add-on has nothing saved: no error (%s)" % ", ".join(printed))
	await _check_boot()
	SunShadows.prepare_filter("ultra", "factorio", PackedStringArray(["--look=soft-one/look"]))
	_check(SunShadows._rs_filter == SunShadows.PCSS_MAX_FILTER, "--look= wins over the saved look")
	# The menu's backdrop on a card that doesn't keep up (Low), then the game: nothing set, Low's edge as wide as before.
	SunShadows.prepare_filter("high", "factorio", none)
	var before := SunShadows.filter_calls
	var menu := SunShadows.new()
	menu.sun = DirectionalLight3D.new()
	root.add_child(menu.sun)
	root.add_child(menu)
	menu.keep_filter(SunShadows.prepared(), "low")
	menu.apply_quality("low")
	await process_frame
	await process_frame
	_check(SunShadows.filter_calls == before and is_equal_approx(menu.sun.shadow_blur * 2.0, 1.5), "the menu's Low keeps the filter: %d calls, blur %.3f" % [SunShadows.filter_calls - before, menu.sun.shadow_blur])
	menu.sun.queue_free()
	menu.queue_free()
	_check(await _start("high", 0.0) == 0, "a game after the menu sets nothing")
	# A quality that changes in a game is still set, once.
	_check(await _start("low", 0.0) == 1 and SunShadows._rs_filter == SunShadows.filter_for("low", false), "another quality: one call")
	SunShadows.filter_early = false
	SunShadows.prepare_filter("ultra", "factorio", none)
	_check(SunShadows._rs_filter == SunShadows.filter_for("low", false), "--shadow-filter-early=off: nothing on the loading screen")
	_check(await _start("ultra", 0.0) > 0 and SunShadows._rs_filter == SunShadows.ULTRA_FILTER, "off: set as the game starts")
	print("SHADOW_FILTER_EARLY_TEST %s" % ("failed" if _failed else "done"))
	quit(1 if _failed else 0)
