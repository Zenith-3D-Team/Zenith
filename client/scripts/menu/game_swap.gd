extends RefCounted
## Swapping between the 3D client and the normal game, on the same running world (C7): one key
## here ("Show in Factorio", Ctrl+F9) brings Factorio's window to the front, or starts Factorio
## joined to the server this client started; the mod's own key in Factorio (the same Ctrl+F9,
## "Show in Zenith") sends `raise` back, and the client comes to the front. Nothing reloads: the
## server keeps running, and while the player is in the real game the bridge drives their character
## (puppet.lua), so both windows show the same character.
##
## Windows refuses SetForegroundWindow to a process that isn't in front, so a hidden PowerShell
## does it with the usual Alt-key tap first.

const Paths := preload("res://scripts/menu/paths.gd")

const FOCUS_PS := """param([int]$Id, [string]$Name)
Add-Type @'
using System; using System.Runtime.InteropServices;
public class ZenithWin {
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int c);
  [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
  [DllImport("user32.dll")] public static extern void keybd_event(byte b, byte s, uint f, UIntPtr e);
}
'@
if ($Id -gt 0) { $p = Get-Process -Id $Id -ErrorAction SilentlyContinue }
else { $p = Get-Process -Name $Name -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowHandle -ne 0 } | Select-Object -First 1 }
if (-not $p -or $p.MainWindowHandle -eq 0) { exit 2 }
$h = $p.MainWindowHandle
if ([ZenithWin]::IsIconic($h)) { [ZenithWin]::ShowWindow($h, 9) | Out-Null }
[ZenithWin]::keybd_event(0x12, 0, 0, [UIntPtr]::Zero)
[ZenithWin]::SetForegroundWindow($h) | Out-Null
[ZenithWin]::keybd_event(0x12, 0, 2, [UIntPtr]::Zero)
exit 0
"""

## Minimises Factorio's window (to spare its drawing while Zenith shows the game). Started and
## not waited for: PowerShell takes a few hundred milliseconds to start.
const MINIMIZE_PS := """Add-Type @'
using System; using System.Runtime.InteropServices;
public class ZenithMin { [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int c); }
'@
Start-Sleep -Milliseconds 300
Get-Process -Name factorio -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowHandle -ne 0 } |
	ForEach-Object { [ZenithMin]::ShowWindow($_.MainWindowHandle, 6) | Out-Null }
"""

## The Factorio this client started to join its server, if it's still running.
static var _game_pid := -1

## The window-focusing script (_focus): started and never waited for, since the main thread blocked
## in OS.execute until PowerShell and everything holding its output had gone, and the window froze
## ("Not Responding") whenever that took long. poll() reads its answer; past FOCUS_TIMEOUT_MSEC it
## is ended and taken as "no window".
const FOCUS_TIMEOUT_MSEC := 8000
static var _focus_pid := -1
static var _focus_started := 0
static var _focus_then := Callable()  # exit code -> a line for the HUD ("" for none)


## Brings Factorio's window forward, or starts Factorio joined to `game_port` (the server this
## client started; 0 when the client connected to a game it didn't start). `remote_host`: the server
## runs on that PC (through its relay), so a Factorio window here is one the player joined it with,
## and there is none to start. The answer comes from poll() a moment later (the focusing script runs
## on its own); returns a line for the HUD's message when there is one at once.
static func show_factorio(game_port: int, remote_host := "") -> String:
	if _focus_pid > 0:
		return ""  # the last press is still being answered
	var started := _game_pid > 0 and OS.is_process_running(_game_pid)
	var then := func(code: int) -> String: return _after_focus(code, started, game_port, remote_host)
	if not _focus(_game_pid if started else 0, "factorio", then):
		return _after_focus(1, started, game_port, remote_host)
	return ""


## Once a frame (front_end.gd): the focusing script's answer, a line for the HUD ("" for none, or
## while it still runs).
static func poll() -> String:
	if _focus_pid <= 0:
		return ""
	var code := -1
	if OS.is_process_running(_focus_pid):
		if Time.get_ticks_msec() - _focus_started < FOCUS_TIMEOUT_MSEC:
			return ""
		OS.kill(_focus_pid)
	else:
		code = OS.get_process_exit_code(_focus_pid)
	_focus_pid = -1
	var then := _focus_then
	_focus_then = Callable()
	return str(then.call(code)) if then.is_valid() else ""


## Whether a focusing script is running (tests).
static func focusing() -> bool:
	return _focus_pid > 0


## What a press does once the focusing script answered: nothing more when a window came forward.
static func _after_focus(code: int, started: bool, game_port: int, remote_host := "") -> String:
	if code == 0:
		return ""
	if started:
		return "Factorio is running: switch to its window"  # never a second one (no wmctrl off Windows)
	if remote_host != "":
		return ("The server runs on %s: to play it in Factorio, join it there (Multiplayer > Connect to address, %s and "
			+ "the server's game port, 34197 unless it was changed); Ctrl+F9 in it comes back here") % [remote_host, remote_host]
	if game_port <= 0:
		return "No Factorio window to show: start Factorio and join this game (or play it in single-player with --enable-lua-udp)"
	var exe := Paths.factorio_exe()
	if exe == "" or not FileAccess.file_exists(exe):
		return "Factorio wasn't found: set its folder in Settings → Factorio"
	_game_pid = OS.create_process(exe, ["--mp-connect", "127.0.0.1:%d" % game_port])
	if _game_pid <= 0:
		_game_pid = -1
		return "Couldn't start Factorio"
	if Paths.factorio_player_name() == "":
		# (The bridge knows Zenith's player by the name its Factorio joins with: the hello's `pn`, L13.)
		return "Starting Factorio, joining this game as a player of its own (its player name wasn't found): Ctrl+F9 there comes back to 3D"
	return "Starting Factorio, joining this game: Ctrl+F9 there comes back to 3D"


## The mod's `raise`: the player pressed "Show in Zenith" in the real game. Factorio's window is
## minimised after, unless the player turned that off (Settings → Other).
static func show_client(minimize_game := true) -> void:
	if DisplayServer.window_get_mode() == DisplayServer.WINDOW_MODE_MINIMIZED:
		var tree := Engine.get_main_loop() as SceneTree
		var root: Window = tree.root if tree != null else null
		if root != null:
			var settings_script: GDScript = load("res://scripts/menu/settings.gd")
			if settings_script != null:
				settings_script.apply_window(root)
		if DisplayServer.window_get_mode() == DisplayServer.WINDOW_MODE_MINIMIZED:
			DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_WINDOWED)
	DisplayServer.window_move_to_foreground()
	if _focus_pid <= 0:
		_focus(OS.get_process_id(), "", Callable())  # its answer isn't needed: poll() only tidies up
	if minimize_game:
		minimize_factorio()


## Factorio's window minimised (Windows only), without waiting.
static func minimize_factorio() -> void:
	if OS.get_name() != "Windows":
		return
	var script := _script_file("minimize_factorio.ps1", MINIMIZE_PS)
	if script != "":
		OS.create_process("powershell.exe", ["-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass",
			"-WindowStyle", "Hidden", "-File", script.replace("/", "\\")])


## How to start this client, for the launcher beside Factorio (server/factorio-with-zenith.ps1):
## Ctrl+F9 in a Factorio with no Zenith connected starts what was run last. Written at start-up.
static func write_launch_info() -> void:
	if not _played_here():
		return
	install_launcher()
	var args: Array = []
	if not OS.has_feature("template"):
		args = ["--path", ProjectSettings.globalize_path("res://")]  # an editor build runs the project
	var info := {"exe": OS.get_executable_path(), "args": args,
		"dir": OS.get_executable_path().get_base_dir(), "pid": OS.get_process_id()}
	var f := FileAccess.open("user://launch.json", FileAccess.WRITE)
	if f != null:
		f.store_string(JSON.stringify(info, "  "))


## Only a Zenith someone plays: test and probe runs (headless, muted with the dummy audio driver)
## and session worktrees' copies would leave Ctrl+F9 starting them instead.
static func _played_here() -> bool:
	var cmd := OS.get_cmdline_args()
	var i := cmd.find("--audio-driver")
	var muted := i >= 0 and i + 1 < cmd.size() and cmd[i + 1] == "Dummy"
	# (A worktree is a source checkout: an exported build ("template") in a folder named so is played.)
	var worktree := not OS.has_feature("template") and ProjectSettings.globalize_path("res://").contains("/worktrees/")
	return not (DisplayServer.get_name() == "headless" or muted or worktree)


## The start script and what it loads (server/), installed together in a folder of the player's own user folder.
const START_FILES := ["factorio-with-zenith.ps1", "core_split.ps1"]
const START_DIR := "factorio-start"
## What the player is told when the old place's script can't be brought up to date (%s: that place).
const SHARED_BLOCKED := "Zenith can't update the start script at %s: the file can't be written, or belongs to another Windows account.\n\nIf you start Zenith from Factorio with Ctrl+F9, open Settings > Other, press Copy launch options, paste the line into Factorio's launch options in Steam and restart Factorio."
## Why the last install_launcher() left the old place as it was ("" it didn't).
static var start_problem := ""
## Stands where start lines from before point, and hands on to the player's own copy.
## Without one for this Windows account, Factorio starts as it would without the line.
const FORWARD_PS := """# Zenith: the start script is installed whole, in the player's own folder; this hands on to it.
# Written by Zenith each time it starts.
param([Parameter(ValueFromRemainingArguments = $true)] [string[]] $Command)
$own = Join-Path $env:APPDATA "Godot\\app_userdata\\Zenith\\factorio-start\\factorio-with-zenith.ps1"
if (Test-Path -LiteralPath $own) { & $own @Command; exit }
if (-not $Command) { exit 1 }
$rest = @($Command | Select-Object -Skip 1 | ForEach-Object { if ($_ -match '\\s') { '"' + $_ + '"' } else { $_ } })
if ($rest.Count) { Start-Process -FilePath $Command[0] -ArgumentList ($rest -join " ") -Wait } else { Start-Process -FilePath $Command[0] -Wait }
"""


## The place start lines have named before, the same on every PC (C:\ProgramData\Zenith). Windows only ("" elsewhere).
static func launcher_path() -> String:
	if OS.get_name() != "Windows":
		return ""
	var base := OS.get_environment("ProgramData")
	if base == "":
		base = "C:\\ProgramData"
	return base + "\\Zenith\\factorio-with-zenith.ps1"


## The player's own start script (in `dir`, else START_DIR of Zenith's user folder).
static func own_launcher_path(dir := "") -> String:
	var at := dir if dir != "" else OS.get_user_data_dir().path_join(START_DIR)
	return at.path_join(START_FILES[0])


## Factorio's Steam launch options for Ctrl+F9 in Factorio: the start script, then Factorio's own command. On
## Windows the player's own copy, or the old place while there is none.
static func launch_options() -> String:
	var script := launcher_path()
	if script == "":
		script = Paths.repo_dir().path_join("server/factorio-with-zenith.ps1")
	elif FileAccess.file_exists(own_launcher_path()):
		script = own_launcher_path().replace("/", "\\")
	return "powershell -ExecutionPolicy Bypass -WindowStyle Hidden -File \"%s\" %%command%%" % script


## Copies this Zenith's start script and what it loads into the player's own folder when they differ (a new
## version brings its own), then puts the hand-on script at launcher_path(), so a start line that names that
## keeps working. The old place is left alone until the own copy is whole. Returns what to tell the player when the
## old place can't be written ("" otherwise).
static func install_launcher(shared := "", own_dir := "") -> String:
	start_problem = ""
	var dest := shared if shared != "" else launcher_path()
	if dest == "":
		return ""
	var own := own_launcher_path(own_dir).get_base_dir()
	for file_name: String in START_FILES:
		var src := Paths.repo_dir().path_join("server").path_join(file_name)
		if not FileAccess.file_exists(src) or not _put(own.path_join(file_name), FileAccess.get_file_as_string(src)):
			return ""
	# (Opened for writing as well: a file that already reads right may still be another account's.)
	if not _put(dest, FORWARD_PS) or FileAccess.open(dest, FileAccess.READ_WRITE) == null:
		start_problem = SHARED_BLOCKED % dest
	return start_problem


## start_problem, once per player: "" when there is none or it was said before.
static func take_start_problem(own_dir := "") -> String:
	var told := own_launcher_path(own_dir).get_base_dir().path_join("shared-told")
	if start_problem == "" or FileAccess.file_exists(told) or not _put(told, start_problem):
		return ""
	return start_problem


## `text` at `path`, written only when it differs; false when it couldn't be.
static func _put(path: String, text: String) -> bool:
	if FileAccess.file_exists(path) and FileAccess.get_file_as_string(path) == text:
		return true
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return false
	f.store_string(text)
	f.close()
	return true


static func _script_file(file_name: String, text: String) -> String:
	var script := OS.get_user_data_dir().path_join(file_name)
	if not FileAccess.file_exists(script) or FileAccess.get_file_as_string(script) != text:
		var f := FileAccess.open(script, FileAccess.WRITE)
		if f == null:
			return ""
		f.store_string(text)
		f.close()
	return script


## Starts the script that brings a window forward; `then` gets its exit code (0 when the window came
## forward) from poll(). False when it couldn't be started. Off Windows the window is found by its
## class name with wmctrl, whatever the process.
static func _focus(pid: int, process_name: String, then: Callable) -> bool:
	var exe := "powershell.exe"
	var args: Array = []
	if OS.get_name() != "Windows":
		if process_name == "":
			return false
		exe = "sh"
		args = ["-c", "command -v wmctrl >/dev/null && wmctrl -x -a %s" % process_name]
	else:
		var script := _script_file("focus_window.ps1", FOCUS_PS)
		if script == "":
			return false
		args = ["-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-WindowStyle", "Hidden",
			"-File", script.replace("/", "\\"), "-Id", str(pid), "-Name", process_name if process_name != "" else "none"]
	var started := OS.create_process(exe, args)
	if started <= 0:
		return false
	_focus_pid = started
	_focus_started = Time.get_ticks_msec()
	_focus_then = then
	return true
