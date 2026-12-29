extends RefCounted
## Starting the programs a world needs: Factorio and what helps it. As OS.create_process, OS.execute, OS.is_process_running and
## OS.kill, which it uses itself except on Windows with a native library that has ProgramsNative: there a Zenith that was
## started inside another program's job can start programs too, which Godot 4.8 then can't (programs_native.h).
##
## A program started here has to be asked about and ended here: Godot doesn't know its number. Any other number goes to Godot.

const NativeLibrary := preload("res://scripts/native_library.gd")
const NATIVE_CLASS := &"ProgramsNative"

static var _nat: RefCounted = null
## Ends a program Godot started; tests put a stand-in here.
static var end_now: Callable = func(pid: int) -> void: OS.kill(pid)


static func _native() -> RefCounted:
	if _nat == null:
		NativeLibrary.ensure()
		if ClassDB.class_exists(NATIVE_CLASS):
			_nat = ClassDB.instantiate(NATIVE_CLASS)
	return _nat


## The program's number, -1 when it didn't start.
static func start(exe: String, args: PackedStringArray) -> int:
	var nat := _native()
	if nat == null:
		return OS.create_process(exe, args)
	var pid := int(nat.call("start", exe, args))
	if pid <= 0:
		print("programs: %s didn't start: %s" % [exe, nat.call("error")])
	return pid


## Off Windows, OS.execute puts the program and each argument between double quotes, with nothing escaped, and hands that one
## text to a shell (drivers/unix/os_unix.cpp). With these four characters escaped, names reach programs as they are.
static func as_given(text: String) -> String:
	return text.replace("\\", "\\\\").replace("\"", "\\\"").replace("$", "\\$").replace("`", "\\`")


## Waits for its end: its exit code, -1 when it didn't start. What it wrote is added to `output` as one text, `errors` with its
## error output.
static func run(exe: String, args: PackedStringArray, output: Array = [], errors := false) -> int:
	var nat := _native()
	if nat == null:
		if OS.get_name() == "Windows":
			return OS.execute(exe, args, output, errors)
		var quoted := PackedStringArray()
		for arg in args:
			quoted.append(as_given(arg))
		return OS.execute(as_given(exe), quoted, output, errors)
	var done: Dictionary = nat.call("run", exe, args, errors)
	output.append(str(done["output"]))
	if str(done["why"]) != "":
		print("programs: %s didn't start: %s" % [exe, done["why"]])
	return int(done["code"])


static func running(pid: int) -> bool:
	if pid <= 0:
		return false
	var nat := _native()
	if nat != null and bool(nat.call("knows", pid)):
		return bool(nat.call("running", pid))
	return OS.is_process_running(pid)


## Nothing for 0 or below, which is no program's number: off Windows it would end a group of programs or all the player has.
static func stop(pid: int) -> void:
	if pid <= 0:
		return
	var nat := _native()
	if nat != null and bool(nat.call("knows", pid)):
		nat.call("kill", pid)
	else:
		end_now.call(pid)
