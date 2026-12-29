extends SceneTree
## programs.gd: programs started by the native library (Windows) are started, read, watched and ended as Godot does it. In a job
## that nothing may leave, where Godot can't: tools/test_programs_start.py.

const Programs := preload("res://scripts/menu/programs.gd")
const ServerLauncher := preload("res://scripts/menu/server_launcher.gd")


## Says it runs, whatever its number is.
class NoNumber extends ServerLauncher:
	func is_running() -> bool:
		return true


var passes := 0
var fails := 0


func check(ok: bool, what: String) -> void:
	if ok:
		passes += 1
	else:
		fails += 1
		print("FAIL: " + what)


## A number of 0 or below is no program: off Windows it would end a whole group, or everything the player runs.
func _no_number() -> void:
	var ended: Array = []
	var real := Programs.end_now
	Programs.end_now = func(pid: int) -> void: ended.append(pid)
	for pid in [-1, 0, -5]:
		Programs.stop(pid)
		check(not Programs.running(pid), "%d is no program that runs" % pid)
	check(ended.is_empty(), "no program has a number of 0 or below: nothing is ended: %s" % [ended])
	for pid in [-1, 0]:
		var l := NoNumber.new()
		l.pid = pid
		l.kill_now()
		l.pid = pid
		root.add_child(l)
		root.remove_child(l)  # (as Zenith closes)
		l.free()
	check(ended.is_empty(), "nor by a server without one: %s" % [ended])
	Programs.stop(999999999)
	check(ended == [999999999], "any other number is asked to end: %s" % [ended])
	Programs.end_now = real


func _initialize() -> void:
	_no_number()
	var windows := OS.get_name() == "Windows"
	var nat := Programs._native()
	if windows and nat == null:
		print("programs_test: the native library has no ProgramsNative; rebuild it. Godot's own functions are tested instead")
	var shell := "cmd.exe" if windows else "/bin/sh"
	var flag := "/c" if windows else "-c"
	# Its end, its number, being ended.
	var out: Array = []
	check(Programs.run(shell, [flag, "exit 7"], out) == 7, "an exit code")
	check(Programs.run(shell, [flag, "exit"]) == 0, "an exit code of 0, nothing to read into")
	var pid := Programs.start(shell, [flag, "exit 3"])
	check(pid > 0 and await _ended(pid), "a program beside Zenith ends, and is seen to")
	check(not Programs.running(pid), "and stays ended")
	pid = Programs.start("ping" if windows else "sleep", ["-n", "60", "127.0.0.1"] if windows else ["60"])
	check(pid > 0 and Programs.running(pid), "one that goes on is running")
	if nat != null:
		check(not OS.is_process_running(pid) and bool(nat.call("knows", pid)), "(Godot doesn't know it: it has to be asked for here)")
	Programs.stop(pid)
	check(not Programs.running(pid) and await _gone(pid), "stopped, it is gone")
	pid = OS.create_process(shell, [flag, "exit"])
	check(pid > 0 and await _ended(pid), "one started by Godot is seen to end too")
	check(not Programs.running(999999999), "a number nobody has")
	# What isn't there.
	if nat != null:
		check(Programs.start("no-such-program-zenith.exe", []) == -1 and str(nat.call("error")) != "", "a program that isn't there: -1 and why")
		check(Programs.run("no-such-program-zenith.exe", [], out) == -1, "the same waited for")
	if windows:
		# Read as Godot reads it, and quoted as it quotes.
		for args: Array in [["plain"], ["with space"], ["a", "b c", "d"], ["say \"hi\""], ["\"quoted\""], ["C:\\My Games\\x\\"], ["Déjà vu"], ["Ünser (2)"], ["it's"],
				["a;b"], ["50%"], ["--x=1 2"], ["tab\there"], [""]]:
			var theirs: Array = []
			var ours: Array = []
			var a := OS.execute("cmd.exe", ["/c", "echo"] + args, theirs, true)
			var b := Programs.run("cmd.exe", ["/c", "echo"] + args, ours, true)
			check(a == b and theirs == ours, "as Godot: %s: %d %s, %d %s" % [args, a, theirs, b, ours])
		for errors in [false, true]:
			var theirs: Array = []
			var ours: Array = []
			OS.execute("cmd.exe", ["/c", "dir no-such-folder-zenith"], theirs, errors)
			Programs.run("cmd.exe", ["/c", "dir no-such-folder-zenith"], ours, errors)
			check(theirs == ours, "the error output %s: %s %s" % ["read" if errors else "left out", theirs, ours])
		out = []
		check(Programs.run("cmd.exe", ["/c", "for /L %i in (1,1,3000) do @echo line %i of many, more than a pipe holds"], out) == 0 and str(out[0]).contains("line 3000 of"), "a long output is read whole")
		# Names no code page has reach the program.
		var folder := OS.get_temp_dir().path_join("zenith-tests/programs-%d Ün 世界 & (2)" % OS.get_process_id())
		DirAccess.make_dir_recursive_absolute(folder.get_base_dir())
		check(Programs.run("cmd.exe", ["/c", "mkdir", folder.replace("/", "\\")]) == 0 and DirAccess.dir_exists_absolute(folder), "accents and other scripts")
		# A program in such a folder, by its whole path.
		var copied := folder.path_join("a program.exe")
		DirAccess.copy_absolute(OS.get_environment("SystemRoot").path_join("System32/whoami.exe"), copied)
		out = []
		check(Programs.run(copied, [], out) == 0 and str(out[0]).strip_edges() != "", "a program whose path has spaces, accents and other scripts")
		DirAccess.remove_absolute(copied)
		DirAccess.remove_absolute(folder)
	if nat != null:
		var line := func(exe: String, args: Array) -> String: return str(ClassDB.class_call_static(&"ProgramsNative", &"command_line", exe, PackedStringArray(args)))
		check(line.call("C:/Program Files/Factorio/bin/../factorio.exe", ["--config", "D:\\a b\\c.ini", "say \"x\"", "\"x\"", ""]) \
			== "\"C:\\Program Files\\Factorio\\factorio.exe\" --config \"D:\\a b\\c.ini\" \"say \"x\"\" \"x\" ", "the line Windows gets")
		check(line.call("cmd.exe", ["/c"]) == "cmd.exe /c", "a name alone stays a name")
	print("programs_test: %d passed, %d failed" % [passes, fails])
	quit(1 if fails > 0 else 0)


func _ended(pid: int) -> bool:
	for i in 500:
		if not Programs.running(pid):
			return true
		await create_timer(0.02).timeout
	return false


## By the system's own list.
func _gone(pid: int) -> bool:
	for i in 100:
		var out: Array = []
		if OS.get_name() == "Windows":
			OS.execute("tasklist", ["/FI", "PID eq %d" % pid, "/NH"], out)
			if not "".join(out).contains(" %d " % pid):
				return true
		elif OS.execute("/bin/sh", ["-c", "kill -0 %d" % pid], out) != 0:
			return true
		await create_timer(0.05).timeout
	return false
