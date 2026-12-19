extends SceneTree
## Tests --main-cores=big|off (MainCoresNative + main_cores.gd): the big-core split from a faked class
## table, the switch's value, the log line, and that `off` asks no thread onto any core.
##   godot --headless --audio-driver Dummy --path client -s res://tests/main_cores_test.gd

const NativeLibrary := preload("res://scripts/native_library.gd")
const Switches := preload("res://scripts/switches.gd")
const MainCores := preload("res://scripts/main_cores.gd")

const CLASS := &"MainCoresNative"

var fails := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _call(method: StringName, a: Variant = null, b: Variant = null, c: Variant = null) -> Variant:
	if c != null:
		return ClassDB.class_call_static(CLASS, method, a, b, c)
	if a != null:
		return ClassDB.class_call_static(CLASS, method, a)
	return ClassDB.class_call_static(CLASS, method)


func _initialize() -> void:
	check(NativeLibrary.ensure(), "native library loads")
	check(ClassDB.class_exists(CLASS), "MainCoresNative is registered")
	if ClassDB.class_exists(CLASS):
		_test_split()
		_test_mode_and_line()
		_test_off_calls_nothing()
		_test_big()
	Switches.reset_cache()
	MainCores.reset_for_test()
	print("MAIN CORES FAILS: %d" % fails)
	quit(1 if fails > 0 else 0)


func _test_split() -> void:
	# Two classes (a laptop: 0-7 big at class 1, 8-11 small at class 0; CPU set ids start at 256).
	var two := {256: 1, 257: 1, 258: 0, 259: 0, 260: 1}
	var got: PackedInt32Array = _call(&"split_ids", two)
	check(got == PackedInt32Array([256, 257, 260]), "two classes -> the higher's ids, sorted (%s)" % got)
	var one := {256: 0, 257: 0, 258: 0}
	got = _call(&"split_ids", one)
	check(got.is_empty(), "one class -> empty (%s)" % got)
	var three := {256: 2, 257: 1, 258: 0, 259: 2, 260: 1}
	got = _call(&"split_ids", three)
	check(got == PackedInt32Array([256, 259]), "three classes -> the highest's (%s)" % got)
	got = _call(&"split_ids", {})
	check(got.is_empty(), "no CPUs -> empty")
	var classes: Dictionary = _call(&"cpu_classes")
	if OS.get_name() == "Windows":
		check(not classes.is_empty(), "cpu_classes reads this PC's CPU sets")
		check(classes.size() == OS.get_processor_count(), "one CPU set a logical CPU (%d vs %d)" % [classes.size(), OS.get_processor_count()])
	var big: PackedInt32Array = _call(&"big_ids")
	check(big == _call(&"split_ids", classes), "big_ids = split_ids(cpu_classes)")


func _test_mode_and_line() -> void:
	check(int(_call(&"mode_of", "off")) == 0, "off -> 0")
	check(int(_call(&"mode_of", " OFF ")) == 0, "OFF -> 0")
	check(int(_call(&"mode_of", "big")) == 1, "big -> 1")
	check(int(_call(&"mode_of", "")) == 0, "not given -> off")
	var threads := PackedStringArray(["main", "render", "belt job"])
	var ids := PackedInt32Array([256, 257])
	check(str(_call(&"log_line", 0, threads, ids)) == "[main-cores] off", "log line off")
	check(str(_call(&"log_line", 1, threads, PackedInt32Array())) == "[main-cores] skipped: one core class", "log line one class")
	var line := str(_call(&"log_line", 1, threads, ids))
	check(line == "[main-cores] big: main, render, belt job on CPU sets [256, 257]", "log line big (%s)" % line)


func _test_off_calls_nothing() -> void:
	Switches.set_test_args(PackedStringArray(["--main-cores=off"]))
	MainCores.reset_for_test()
	var line := MainCores.start()
	MainCores.thread_started()
	check(line == "[main-cores] off", "off logs off (%s)" % line)
	check(MainCores.thread_calls == 0, "off asks no thread onto the big cores (%d)" % MainCores.thread_calls)


func _test_big() -> void:
	Switches.set_test_args(PackedStringArray(["--main-cores=big"]))
	MainCores.reset_for_test()
	var line := MainCores.start()
	var big: PackedInt32Array = _call(&"big_ids")
	if big.is_empty():
		check(line == "[main-cores] skipped: one core class", "one class: skipped (%s)" % line)
		check(MainCores.thread_calls == 0, "one class: no thread asked")
	else:
		check(line.begins_with("[main-cores] big: main"), "big line (%s)" % line)
		check(MainCores.thread_calls >= 1, "main thread asked")
		var before := MainCores.thread_calls
		MainCores.thread_started()
		check(MainCores.thread_calls == before + 1, "a started thread asked too")
		# The call itself goes through on Windows (this thread here, then cleared again).
		check(bool(_call(&"prefer_big_cores_current_thread")), "SetThreadSelectedCpuSets accepted")
		check(bool(_call(&"clear_current_thread")), "cleared again")
	print(line)
