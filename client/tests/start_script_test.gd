extends SceneTree
## The Factorio start script Zenith installs (game_swap.gd): whole, in the player's own folder, with what it loads; at
## the old place a script that hands on to it, so a start line that names the old place keeps working. Runs the
## hand-on script with a stand-in for the player's own; never Steam or Factorio.
##
##   godot --headless --audio-driver Dummy --path client --log-file <abs> -s res://tests/start_script_test.gd

const TestWatchdog := preload("res://tests/test_watchdog.gd")

var fails := 0
var checks := 0


func check(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	TestWatchdog.watch(self)
	_run.call_deferred()


func _run() -> void:
	if OS.get_name() != "Windows":
		print("start_script_test: SKIP (Windows only)")
		quit(0)
		return
	var swap: Script = load("res://scripts/menu/game_swap.gd")
	var paths: Script = load("res://scripts/menu/paths.gd")
	var base := OS.get_user_data_dir().path_join("start-script-test %d é" % OS.get_process_id())
	var old := base.path_join("shared/Zenith/factorio-with-zenith.ps1")
	var appdata := base.path_join("appdata")
	var own := appdata.path_join("Godot/app_userdata/Zenith").path_join(swap.START_DIR)
	check(OS.get_user_data_dir().ends_with("Godot/app_userdata/Zenith"), "the hand-on script names Zenith's user folder")
	# What a version before left: the start script alone at the old place.
	DirAccess.make_dir_recursive_absolute(old.get_base_dir())
	FileAccess.open(old, FileAccess.WRITE).store_string("# the script of before\n")
	swap.install_launcher(old, own)
	for file_name: String in ["factorio-with-zenith.ps1", "core_split.ps1"]:
		var src: String = paths.repo_dir().path_join("server").path_join(file_name)
		check(FileAccess.get_file_as_string(own.path_join(file_name)) == FileAccess.get_file_as_string(src),
			"%s is in the player's own folder" % file_name)
	check(FileAccess.get_file_as_string(old) == swap.FORWARD_PS, "the old script is replaced by the one that hands on")
	check(not FileAccess.file_exists(old.get_base_dir().path_join("core_split.ps1")), "nothing else is put at the old place")
	var options: String = swap.launch_options()
	check(options.ends_with("%command%") and options.contains("factorio-with-zenith.ps1"), "the launch options: %s" % options)

	# The hand-on script, run: the own script (a stand-in here) gets the command as it is.
	var got := base.path_join("got.txt")
	FileAccess.open(own.path_join("factorio-with-zenith.ps1"), FileAccess.WRITE).store_string(
		"param([Parameter(ValueFromRemainingArguments = $true)] [string[]] $Command)\n"
		+ "Set-Content -LiteralPath (Join-Path $env:APPDATA '..\\got.txt') -Value $Command -Encoding UTF8\n")
	var was := OS.get_environment("APPDATA")
	OS.set_environment("APPDATA", appdata.replace("/", "\\"))
	var out: Array = []
	var args := ["-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", old.replace("/", "\\")]
	var code := OS.execute("powershell.exe", args + ["C:\\Games\\A B\\factorio.exe", "--enable-lua-udp", "34200"], out, true)
	var lines := FileAccess.get_file_as_string(got).trim_prefix(char(0xfeff)).replace("\r", "").strip_edges().split("\n")
	check(code == 0 and Array(lines) == ["C:\\Games\\A B\\factorio.exe", "--enable-lua-udp", "34200"],
		"the old line reaches the own script: %d %s %s" % [code, lines, out])
	# No copy for this account: the program named is started as it is (cmd.exe here, told to leave a file).
	DirAccess.remove_absolute(own.path_join("factorio-with-zenith.ps1"))
	var mark := base.path_join("started.txt").replace("/", "\\")
	code = OS.execute("powershell.exe", args + ["cmd.exe", "/c", "type", "nul", ">", mark], out, true)
	check(code == 0 and FileAccess.file_exists(mark), "without one, the game still starts: %d %s" % [code, out])
	OS.set_environment("APPDATA", was)

	# A shared script that can't be written (another account's): said, once, and nothing else changes.
	swap.install_launcher(old, own)
	check(swap.start_problem == "", "nothing to say when the old place was written")
	FileAccess.open(old, FileAccess.WRITE).store_string("# another's\n")
	FileAccess.set_read_only_attribute(old, true)
	var said: String = swap.install_launcher(old, own)
	check(said.contains("Copy launch options") and said.contains(old), "the player is told what to do: %s" % said)
	check(swap.take_start_problem(own) == said and swap.take_start_problem(own) == "", "once")
	FileAccess.set_read_only_attribute(old, false)

	_wipe(base)
	print("start_script_test: %s (%d checks, %d failed)" % ["PASS" if fails == 0 else "FAIL", checks, fails])
	quit(0 if fails == 0 else 1)


## The test's own folder, file by file.
func _wipe(dir: String) -> void:
	for d in DirAccess.get_directories_at(dir):
		_wipe(dir.path_join(d))
	for f in DirAccess.get_files_at(dir):
		DirAccess.remove_absolute(dir.path_join(f))
	DirAccess.remove_absolute(dir)
