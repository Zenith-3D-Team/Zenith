extends SceneTree
## The first join after shaders were compiled keeps its loading screen (front_end.gd settle_hold).
##   godot --headless --audio-driver Dummy --path client --log-file "<abs>/join_settle.log" -s res://tests/join_settle_test.gd

var FrontEnd: GDScript  # loaded once the autoloads are there (front_end.gd names Bridge)

var _fails := 0


func _check(cond: bool, what: String) -> void:
	print(("ok   " if cond else "FAIL ") + what)
	if not cond:
		_fails += 1


## Frames of 100 ms from t = 1000 until the screen lifts; `busy_until` = a new pipeline every frame up to then,
## `long_at` = one frame of 5.7 s there. Returns the ms held.
func _held(busy_until: int, long_at: int) -> int:
	var fe: Node = FrontEnd.new()
	var t := 1000
	var pipes := 0
	while t < 200000:
		if t - 1000 <= busy_until:
			pipes += 1
		if not fe.settle_hold(t, pipes):
			break
		t += 5700 if t - 1000 == long_at else 100
	fe.free()
	return t - 1000


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	FrontEnd = load("res://scripts/menu/front_end.gd")
	_check(_held(0, -1) == FrontEnd.SETTLE_MIN_MSEC, "quiet from the start: the minimum")
	var late: int = _held(0, 9000)
	_check(late >= 9000 + 5700 + FrontEnd.SETTLE_QUIET_MSEC - 100, "a long frame restarts the quiet time (%d)" % late)
	var busy: int = _held(14000, -1)
	_check(busy >= 14000 + FrontEnd.SETTLE_QUIET_MSEC - 100 and busy <= 17200, "pipelines still compiling: waited for (%d)" % busy)
	_check(_held(1000000, -1) == FrontEnd.SETTLE_MAX_MSEC, "never past the limit")
	var src := FileAccess.get_file_as_string("res://scripts/menu/front_end.gd")
	var body := src.substr(src.find("func _update_connecting"))
	var hold := body.find("settle_hold(")
	_check(hold > body.find("join_left()") and hold < body.find("_hide_progress()"),
		"the join holds after the models and before the screen is lifted")
	var main_script := load("res://scripts/main.gd") as Script
	_check(main_script.get(&"boot_compiled") == false, "a warm start (boot_compiled false) doesn't wait")
	_check(FileAccess.get_file_as_string("res://scripts/menu/boot.gd").contains("\"boot_compiled\", _compiles and not _skipped"),
		"the boot screen hands the flag to the game")
	print("JOIN SETTLE FAILS: ", _fails)
	quit(1 if _fails > 0 else 0)
