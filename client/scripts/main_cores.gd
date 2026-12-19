extends RefCounted
## `--main-cores=big|off` (default off): the client's busiest threads on a hybrid CPU's big cores. The
## logic (the switch's value, which CPU sets are big, the log line) is MainCoresNative's (C++); this only
## calls it where a thread starts: the main thread (Bridge's _ready), the render thread (thread model 2,
## through RenderingServer.call_on_render_thread) and the belt draw job's thread (belt_items.gd). With
## `off`, with one core class, off Windows or without the native library nothing is changed (= before).
## On a Ryzen AI 9 HX 370 laptop the main thread (about 14.6 of 16.7 ms busy) often ran on a small core:
## steering it and the render thread from outside took slow frames (over 20.8 ms) from 4.4% to 1.9%.
## The server half is menu/core_split.gd (Factorio on the big cores).

const Switches := preload("res://scripts/switches.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const RenderStats := preload("res://scripts/debug/render_stats.gd")

const CLASS := &"MainCoresNative"

## Threads asked onto the big cores this run (main / render / belt job): what the test counts.
static var thread_calls := 0
static var _mode := -1
static var _line := ""


## On the main thread, once a run (Bridge's _ready): the main thread, then the render thread when it has
## its own. Returns the log line printed ("" without the native library).
static func start() -> String:
	if _mode >= 0:
		return _line
	if not NativeLibrary.ensure() or not ClassDB.class_exists(CLASS):
		_mode = 0
		return ""
	_mode = int(ClassDB.class_call_static(CLASS, &"mode_of", Switches.value("--main-cores", "off")))
	var ids: PackedInt32Array = PackedInt32Array()
	var threads := PackedStringArray()
	if _mode != 0:
		ids = ClassDB.class_call_static(CLASS, &"big_ids")
		if not ids.is_empty():
			threads.append("main")
			_prefer()
			if RenderStats.threaded():
				threads.append("render")
				var fn := func() -> void:
					_prefer()
				RenderingServer.call_on_render_thread(fn)
			threads.append("belt job")
	_line = str(ClassDB.class_call_static(CLASS, &"log_line", _mode, threads, ids))
	print(_line)
	return _line


## At the start of a thread of ours that should run on the big cores (the belt draw job). Nothing with
## `off` or before start() ran.
static func thread_started() -> void:
	if _mode > 0:
		_prefer()


static func _prefer() -> void:
	thread_calls += 1
	ClassDB.class_call_static(CLASS, &"prefer_big_cores_current_thread")


## Tests only: forget this run's choice so start() reads the switch again.
static func reset_for_test() -> void:
	_mode = -1
	_line = ""
	thread_calls = 0
