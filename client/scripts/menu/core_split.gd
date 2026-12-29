extends Node
## Splits the CPU cores between Factorio and Zenith for a server the menu starts on this PC. On a hybrid
## CPU (cores of more than one efficiency class: big and small) Windows put Factorio's main thread on a
## small core beside Zenith's load: on a Ryzen AI 9 HX 370 laptop the game's tick went from 12.6 to 16.6 ms
## with a client attached. In a window on a bus save: no split 51.2 UPS / 48 fps; Factorio on the big
## cores and Zenith on the small ones 56.4 UPS; Factorio on the big cores and Zenith anywhere 59.1 UPS /
## 60 fps, the best, and what Auto does. Zenith itself is never restricted.
##
## Settings > Other > Server > "Split CPU cores between Factorio and Zenith" (`factorio/core_split`,
## "auto" / "off"); `--core-split=auto|off` for one run, off = before (wherever the OS puts it).
## Remote and dedicated servers are left alone: only server_launcher.gd's own process is touched.
##
## Windows: a hidden PowerShell (not waited for: the game starts meanwhile) reads the CPU sets once a run
## (GetSystemCpuSetInformation's EfficiencyClass per logical CPU, by an inline C# Add-Type, ~1.3 s) and sets
## the server's ProcessorAffinity to the highest class's CPUs (~0.4 s). Linux: cpufreq's top speed per CPU
## (cpuinfo_max_freq) and `taskset`. macOS: off. server/core_split.ps1 is the launchers' copy of the rule.
##
## Fallback: when the affinity can't be set (refused, the process gone, no taskset) or, with the split on,
## the server's UPS stays under 55 for 10 s (after 30 s of the world ready, so a join's dip doesn't count),
## every CPU is given back and a one-time notice says so (Factorio's dialog; "Don't show again" is
## `factorio/core_split_notice`). Nothing to split (one core class, one big core, over 64 CPUs) only logs.
## Every outcome logs one `[core-split]` line.

const Programs := preload("res://scripts/menu/programs.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const Notice := preload("res://scripts/ui/factorio/core_split_notice.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const NATIVE_CLASS := &"MenuCoreNative"

static var _nat: RefCounted = null


static func _native() -> RefCounted:
	if _nat == null:
		NativeLibrary.ensure()
		if ClassDB.class_exists(NATIVE_CLASS):
			_nat = ClassDB.instantiate(NATIVE_CLASS)
	return _nat

const UPS_FLOOR := 55.0
const UPS_LOW_SEC := 10.0
const UPS_GRACE_SEC := 30.0
const UPS_WINDOW_SEC := 2.0
const ANSWER_MSEC := 15000
## Linux: a CPU whose top speed is under this share of the fastest's is a small one.
const LINUX_SMALL_SHARE := 0.85

## Query: the CPU sets as "classes lp:class,..." ("many" for processor groups past the first). -Mask:
## the process's affinity, "ok <now>" or "error <why>" (every CPU put back on a refusal, -All).
const PS_SCRIPT := """param([int]$ProcessId = 0, [string]$Mask = "", [string]$All = "", [switch]$Query)
if ($Query) {
  Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices; using System.Text;
public static class ZenithCpuSets {
  [DllImport("kernel32.dll", SetLastError = true)]
  static extern bool GetSystemCpuSetInformation(IntPtr info, uint len, out uint ret, IntPtr proc, uint flags);
  public static string Classes() {
    uint n;
    GetSystemCpuSetInformation(IntPtr.Zero, 0, out n, IntPtr.Zero, 0);
    if (n == 0) return "";
    IntPtr buf = Marshal.AllocHGlobal((int)n);
    try {
      if (!GetSystemCpuSetInformation(buf, n, out n, IntPtr.Zero, 0)) return "";
      StringBuilder sb = new StringBuilder();
      bool many = false;
      int off = 0;
      while (off + 19 <= n) {
        int size = Marshal.ReadInt32(buf, off);
        int group = Marshal.ReadInt16(buf, off + 12);
        int lp = Marshal.ReadByte(buf, off + 14);
        int eff = Marshal.ReadByte(buf, off + 18);
        if (group != 0) many = true;
        else { if (sb.Length > 0) sb.Append(','); sb.Append(lp).Append(':').Append(eff); }
        off += Math.Max(size, 1);
      }
      if (many) sb.Append(",many");
      return sb.ToString();
    } finally { Marshal.FreeHGlobal(buf); }
  }
}
'@
  'classes ' + [ZenithCpuSets]::Classes()
  exit 0
}
try {
  $p = Get-Process -Id $ProcessId -ErrorAction Stop
  $p.ProcessorAffinity = [IntPtr][int64]$Mask
  $p.Refresh()
  'ok ' + [int64]$p.ProcessorAffinity
} catch {
  $why = $_.Exception.Message
  if ($All -ne "") { try { (Get-Process -Id $ProcessId -ErrorAction Stop).ProcessorAffinity = [IntPtr][int64]$All } catch { } }
  'error ' + $why
}
"""

## The Windows CPU sets' text, read once a run ("" not yet).
static var _classes_text := ""

## idle, asking, applied, skipped, failed, undone, off.
var state := "idle"
## What was decided or happened, for the log, the notice and tests.
var why := ""
var big_mask := 0
var all_mask := 0
## The notice's text once shown (tests).
var notice_text := ""
## Tests set this to read UPS from fake samples instead of the Bridge (Callable returning [ready, tick]).
var sample_source := Callable()
var _pid := -1
var _watch := {}
var _timer: Timer
var _layer: CanvasLayer
static var _notice_shown := false


## The mode for this run: --core-split=auto|off, else the setting ("auto" by default).
static func mode() -> String:
	var arg := Settings.arg_value("--core-split=")
	if arg == "auto" or arg == "off":
		return arg
	var v := str(Settings.get_value("factorio", "core_split"))
	return "off" if v == "off" else "auto"


## "lp:class,..." (from the CPU sets) -> {"classes": {lp: class}, "many": bool}.
static func parse_classes(text: String) -> Dictionary:
	var nat := _native()
	if nat != null:
		return nat.call("core_split_parse_classes", text)
	var classes := {}
	var many := false
	for part: String in text.strip_edges().split(",", false):
		if part == "many":
			many = true
			continue
		var kv := part.split(":")
		if kv.size() == 2 and kv[0].is_valid_int() and kv[1].is_valid_int() and int(kv[0]) < 64:
			classes[int(kv[0])] = int(kv[1])
	return {"classes": classes, "many": many}


## Linux: {cpu: cpuinfo_max_freq} -> {cpu: class}: 1 for CPUs within LINUX_SMALL_SHARE of the fastest, 0 below.
static func linux_classes(freqs: Dictionary) -> Dictionary:
	var nat := _native()
	if nat != null:
		return nat.call("core_split_linux_classes", freqs, LINUX_SMALL_SHARE)
	var top := 0
	for f in freqs.values():
		top = maxi(top, int(f))
	var out := {}
	for cpu in freqs:
		out[int(cpu)] = 1 if float(freqs[cpu]) >= top * LINUX_SMALL_SHARE else 0
	return out


## {lp: class} -> {"ok", "big", "all", "why"}: Factorio on the highest class's CPUs, when there is more than
## one class and at least two CPUs in the highest; every CPU otherwise (server/core_split.ps1: the same rule).
static func split_mask(classes: Dictionary, many := false) -> Dictionary:
	var nat := _native()
	if nat != null:
		return nat.call("core_split_mask", classes, many)
	var all := 0
	for lp in classes:
		all |= 1 << int(lp)
	if many:
		return {"ok": false, "big": 0, "all": all, "why": "more than 64 logical CPUs"}
	if classes.is_empty():
		return {"ok": false, "big": 0, "all": all, "why": "no CPU information"}
	var top := -1
	var kinds := {}
	for c in classes.values():
		top = maxi(top, int(c))
		kinds[int(c)] = true
	if kinds.size() < 2:
		return {"ok": false, "big": 0, "all": all, "why": "one core class (not a hybrid CPU)"}
	var big := 0
	var n := 0
	for lp in classes:
		if int(classes[lp]) == top:
			big |= 1 << int(lp)
			n += 1
	if n < 2:
		return {"ok": false, "big": big, "all": all, "why": "only one big core"}
	return {"ok": true, "big": big, "all": all, "why": ""}


## One UPS sample a second into the watch (a Dictionary kept between calls): true once the split should be
## undone, the UPS under UPS_FLOOR for UPS_LOW_SEC with the world ready UPS_GRACE_SEC. A game whose ticks
## don't move (paused) and a world not ready reset it.
static func watch_step(w: Dictionary, now: float, ready: bool, tick: int) -> bool:
	var nat := _native()
	if nat != null:
		return bool(nat.call("core_split_watch_step", w, now, ready, tick, UPS_FLOOR, UPS_LOW_SEC, UPS_GRACE_SEC, UPS_WINDOW_SEC))
	if not ready:
		w.clear()
		return false
	if not w.has("ready_at"):
		w["ready_at"] = now
		w["times"] = []
		w["ticks"] = []
	var times: Array = w["times"]
	var ticks: Array = w["ticks"]
	times.append(now)
	ticks.append(tick)
	while times.size() > 2 and now - float(times[0]) > UPS_WINDOW_SEC:
		times.remove_at(0)
		ticks.remove_at(0)
	var span := now - float(times[0])
	if now - float(w["ready_at"]) < UPS_GRACE_SEC or span < 1.0:
		return false
	var moved := int(ticks[-1]) - int(ticks[0])
	w["ups"] = moved / span
	if moved <= 0 or float(w["ups"]) >= UPS_FLOOR:
		w.erase("low_since")
		return false
	if not w.has("low_since"):
		w["low_since"] = now
	return now - float(w["low_since"]) >= UPS_LOW_SEC


func _ready() -> void:
	name = "CoreSplit"
	_timer = Timer.new()
	_timer.ignore_time_scale = true  # (a paused game's clock stands, menu_pause.gd)
	_timer.wait_time = 1.0
	_timer.timeout.connect(_tick)
	add_child(_timer)


## The menu started a server (process `pid`): split the cores if Auto and the CPU is hybrid. Doesn't wait
## for Windows' answer.
func apply(pid: int) -> void:
	stop()
	_pid = pid
	big_mask = 0
	all_mask = 0
	why = ""
	if mode() == "off":
		_done("off", "off (Settings > Other > Server, or --core-split): the server runs wherever the OS puts it")
		return
	match OS.get_name():
		"Windows":
			_apply_windows(pid)
		"Linux", "FreeBSD", "NetBSD", "OpenBSD", "BSD":
			_apply_linux(pid)
		_:
			_done("skipped", "skipped: %s has no CPU affinity setting Zenith can use" % OS.get_name())


## The server stopped: no more watching (its affinity went with it).
func stop() -> void:
	_pid = -1
	_watch = {}
	if _timer != null:
		_timer.stop()
	if state in ["asking", "applied"]:
		state = "idle"


func _apply_windows(pid: int) -> void:
	state = "asking"
	var started := Time.get_ticks_msec()
	if _classes_text == "":
		var out := await _powershell(["-Query"])
		if not out.begins_with("classes "):
			if _pid == pid:
				_done("skipped", "skipped: the CPU sets couldn't be read (%s)" % out.trim_prefix("error ").strip_edges())
			return
		_classes_text = out.trim_prefix("classes ").strip_edges()
	if _pid != pid:
		return
	var parsed := parse_classes(_classes_text)
	var m := split_mask(parsed["classes"], parsed["many"])
	all_mask = int(m["all"])
	if not m["ok"]:
		_done("skipped", "skipped: %s" % m["why"])
		return
	big_mask = int(m["big"])
	var out := await _powershell(["-ProcessId", str(pid), "-Mask", str(big_mask), "-All", str(all_mask)])
	if _pid != pid:
		return
	if out.begins_with("ok ") and int(out.trim_prefix("ok ")) == big_mask:
		_applied(Time.get_ticks_msec() - started)
	else:
		var reason := "PowerShell gave no answer"
		if out.begins_with("error "):
			reason = out.trim_prefix("error ").strip_edges()
		elif out.begins_with("ok "):
			reason = "Windows kept the mask %s" % _hex(int(out.trim_prefix("ok ")))
		_fail(reason)


func _apply_linux(pid: int) -> void:
	var freqs := {}
	var dir := DirAccess.open("/sys/devices/system/cpu")
	if dir != null:
		for d: String in dir.get_directories():
			if d.begins_with("cpu") and d.substr(3).is_valid_int():
				var f := FileAccess.open("/sys/devices/system/cpu/%s/cpufreq/cpuinfo_max_freq" % d, FileAccess.READ)
				if f != null:
					var t := f.get_as_text().strip_edges()
					if t.is_valid_int():
						freqs[int(d.substr(3))] = int(t)
	var m := split_mask(linux_classes(freqs))
	all_mask = int(m["all"])
	if not m["ok"]:
		_done("skipped", "skipped: %s" % ("no cpufreq top speeds" if freqs.is_empty() else m["why"]))
		return
	big_mask = int(m["big"])
	var started := Time.get_ticks_msec()
	var out: Array = []
	var code := OS.execute("taskset", ["-a", "-p", "%x" % big_mask, str(pid)], out, true)
	if code == 0:
		_applied(Time.get_ticks_msec() - started)
	else:
		_fail("taskset failed (%d): %s" % [code, "".join(out).strip_edges()])


func _applied(msec: int) -> void:
	_done("applied", "applied: Factorio (pid %d) on CPUs %s of %s, Zenith on every core (%d ms)" % [_pid, _hex(big_mask), _hex(all_mask), msec])
	_watch = {}
	if _timer != null and is_inside_tree():
		_timer.start()


func _fail(reason: String) -> void:
	if OS.get_name() != "Windows" and all_mask != 0 and _pid > 0:
		OS.execute("taskset", ["-a", "-p", "%x" % all_mask, str(_pid)], [], true)
	_done("failed", "undone: couldn't set the server's CPUs (%s), every core given back" % reason)
	show_notice("Zenith couldn't put Factorio on this PC's fast cores (%s), so it runs on every core as before." % reason)


## The split is on and the server's UPS stays low: give Factorio every core back.
func undo(reason: String) -> void:
	if state != "applied":
		return
	if _timer != null:
		_timer.stop()
	if _pid > 0 and all_mask != 0:
		if OS.get_name() == "Windows":
			_powershell(["-ProcessId", str(_pid), "-Mask", str(all_mask)])  # its answer isn't needed
		else:
			OS.execute("taskset", ["-a", "-p", "%x" % all_mask, str(_pid)], [], true)
	_done("undone", "undone: %s, every core given back to Factorio" % reason)
	show_notice(("With Factorio on this PC's fast cores the game ran under %d UPS for %d seconds, so Zenith gave it "
		+ "every core back for this game.") % [int(UPS_FLOOR), int(UPS_LOW_SEC)])


func _tick() -> void:
	if state != "applied" or _pid <= 0:
		_timer.stop()
		return
	if not Programs.running(_pid):
		stop()
		return
	var ready := false
	var tick := 0
	if sample_source.is_valid():
		var s: Array = sample_source.call()
		ready = bool(s[0])
		tick = int(s[1])
	else:
		var bridge := get_node_or_null("/root/Bridge")
		if bridge == null:
			return
		ready = bool(bridge.get("world_ready")) and bool(bridge.call("server_on_this_pc"))
		tick = int(bridge.get("newest_tick"))
	if watch_step(_watch, Time.get_ticks_msec() / 1000.0, ready, tick):
		undo("the server ran at %.1f UPS, under %d for %d s" % [float(_watch.get("ups", 0.0)), int(UPS_FLOOR), int(UPS_LOW_SEC)])


func _done(new_state: String, text: String) -> void:
	state = new_state
	why = text
	print("[core-split] ", text)


## The one-time notice in Factorio's dialog style, unless "Don't show again" was ticked (or one was shown
## this run, or there is no window to show it in).
func show_notice(what: String) -> void:
	notice_text = what + "\n\nSettings > Other > Server > Split CPU cores between Factorio and Zenith turns this off."
	if _notice_shown or not bool(Settings.get_value("factorio", "core_split_notice")) or not is_inside_tree():
		return
	_notice_shown = true
	if _layer == null:
		_layer = CanvasLayer.new()
		_layer.layer = 120
		add_child(_layer)
	var n := Notice.new()
	n.text = notice_text
	_layer.add_child(n)


static func _hex(mask: int) -> String:
	return "0x%x" % mask


## Runs the PowerShell part with `args`; its one line back ("" when it couldn't run or gave no answer).
func _powershell(args: Array) -> String:
	var path := ProjectSettings.globalize_path("user://core_split.ps1")
	if not FileAccess.file_exists(path) or FileAccess.get_file_as_string(path) != PS_SCRIPT:
		var f := FileAccess.open(path, FileAccess.WRITE)
		if f == null:
			return "error couldn't write %s" % path.get_file()
		f.store_string(PS_SCRIPT)
		f.close()
	var job := OS.execute_with_pipe("powershell.exe", ["-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", path.replace("/", "\\")] + args, false)
	if job.is_empty():
		return "error PowerShell couldn't be started"
	var pid := int(job.get("pid", -1))
	var io: FileAccess = job.get("stdio")
	var started := Time.get_ticks_msec()
	var out := ""
	while true:
		await get_tree().create_timer(0.1, true, false, true).timeout
		var running := OS.is_process_running(pid)
		for _i in 16:
			var line := io.get_line() if io != null else ""
			if line == "":
				break
			out += line
		if not running:
			break
		if Time.get_ticks_msec() - started > ANSWER_MSEC:
			Programs.stop(pid)
			return "error no answer in %d s" % (ANSWER_MSEC / 1000)
	return out.strip_edges()
