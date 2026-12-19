extends Control
## The autosave indicator (H1): while the server autosaves, a small "Saving the map" box shows top
## centre, as Factorio tells a multiplayer client its server is saving. The Lua API has no event for
## an autosave, so this reads the headless server's own log (factorio-current.log), whose lines
## Factorio 2.1.24 writes as
##   62.124 Info AppManager.cpp:335: Saving to _autosave1 (blocking).
##   62.207 Info AppManagerStates.cpp:2131: Saving finished
## Only where that log is this client's server's: one started from the menu (server_launcher.gd), or
## a local server (server/run-server.ps1) whose log names the bridge port this client is on. A server
## on another PC (or behind the relay) and hybrid single-player (Factorio's own window shows its own)
## get none. Only the log's new bytes are read, every POLL_MSEC; shown at least MIN_SHOW_MSEC so a
## small map's quick save is seen; given up after STUCK_MSEC without "Saving finished".
## Off with --autosave-indicator=off.
##
## The log is read on a job thread (job_pool.gd, FAR lane): opening the server's log, a file another process
## is writing, took 0.4-3.7 ms alone and 7-18 ms in a walk on the laptop (stutter probe, --probe-deep), four
## times a second. main.gd's log_spec says which log; the job opens it, reads what is new and, for a local
## server, checks every LOCAL_CHECK_MSEC whose log it is; the main thread only takes the lines.
## `--autosave-poll=main`: read on the main thread every poll, as before.

const Kit := preload("res://scripts/ui/factorio/kit.gd")
const Switches := preload("res://scripts/switches.gd")
const Paths := preload("res://scripts/menu/paths.gd")

const POLL_MSEC := 250
const MIN_SHOW_MSEC := 1200
const STUCK_MSEC := 10 * 60 * 1000
## Factorio's wording (core.cfg [multiplayer] saving-map).
const TEXT := "Saving the map"
## How much of a local server's log head is read to see whose it is (its "Program arguments" line).
const HEAD_BYTES := 4096
## How often the job looks again whose log a local server's is.
const LOCAL_CHECK_MSEC := 5000
const JobPool := preload("res://scripts/world/job_pool.gd")

## --autosave-poll=main: the log read on the main thread (poll()), as before.
static var on_job := not Switches.has("--autosave-poll=main")

static var enabled := Switches.on("--autosave-indicator")

## Fired when a watched server autosave finishes ("Saving finished") with its name (`_autosave1`).
signal autosave_finished(autosave_name: String)

## -> String: the server log to watch, "" for none (main.gd: the menu's server's, or a local one's).
var log_path := Callable()
## -> String, for the job: a log's path, "local|<port>|<log path>" (local_spec()) for a local server's log if
## its head names that bridge port, or "" for none (main.gd's _server_log_spec, resolved on the main thread).
## Unset: log_path, called on the main thread.
var log_spec := Callable()
## The server is autosaving now (as the log says).
var saving := false
## The save it writes (`_autosave1`).
var save_name := ""

var _box: PanelContainer
var _label: Label
var _path := ""
var _offset := -1
var _partial := ""
var _since := 0
var _hide_at := 0
var _next_poll := 0
var _read := LogRead.new()
var _job := -1


## One read of the log on a job thread. Main sets `spec`, `offset` and `now` and leaves it alone until the
## job is done; the job sets `path`, `length` and `text` (the bytes from `offset`, when the log has more).
class LogRead extends RefCounted:
	var spec := ""
	var offset := -1
	var now := 0
	var path := ""
	var length := -1
	var text := ""
	var _local_key := ""
	var _local_path := ""
	var _local_at := -1000000
	var names_port := Callable()  # log_names_port (a static func: only the file, no Settings or Paths)

	func run() -> void:
		path = spec
		if spec.begins_with("local|"):
			if spec != _local_key or now - _local_at >= LOCAL_CHECK_MSEC:
				_local_key = spec
				_local_at = now
				var parts := spec.split("|", true, 2)
				var named := parts.size() == 3 and names_port.is_valid() and bool(names_port.call(parts[2], int(parts[1])))
				_local_path = parts[2] if named else ""
			path = _local_path
		length = -1
		text = ""
		if path == "":
			return
		var f := FileAccess.open(path, FileAccess.READ)
		if f == null:
			return
		length = f.get_length()
		if offset >= 0 and length > offset:
			f.seek(offset)
			text = f.get_buffer(length - offset).get_string_from_utf8()


func _init() -> void:
	name = "AutosaveIndicator"
	set_anchors_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	theme = Kit.theme()
	_box = PanelContainer.new()
	_box.add_theme_stylebox_override("panel", Kit.style("tooltip"))
	_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_box.anchor_left = 0.5
	_box.anchor_right = 0.5
	_box.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_box.offset_top = Kit.px(12)
	_label = Label.new()
	_label.text = TEXT
	_label.theme_type_variation = "FSmallLabel"
	_box.add_child(_label)
	add_child(_box)
	_box.visible = false
	_read.names_port = Callable(get_script(), &"log_names_port")


func _ready() -> void:
	set_process(enabled)


func _process(_delta: float) -> void:
	var now := Time.get_ticks_msec()
	if now < _next_poll:
		return
	_next_poll = now + POLL_MSEC
	if on_job:
		poll_job(now)
	else:
		poll(now)


## A read still running is let go, not waited for (a stalled open would hold the exit): the job holds `_read`
## (submit's hold), so it finishes on its own.
func _exit_tree() -> void:
	if _job >= 0:
		JobPool.release(_job)
		_job = -1


## The job way: takes the last read if it is done, and starts the next. A read still running is left for the
## next poll (the box waits a poll, at most 0.25 s, never the frame).
func poll_job(now: int) -> void:
	if _job >= 0:
		if not JobPool.is_done(_job):
			return
		JobPool.wait(_job)
		_job = -1
		_take(_read.path, _read.length, _read.text, now)
	var spec := str(log_spec.call()) if log_spec.is_valid() else (str(log_path.call()) if log_path.is_valid() else "")
	_read.spec = spec
	_read.offset = _offset if _read.path == _path else -1
	_read.now = now
	_job = JobPool.submit(Callable(_read, &"run"), JobPool.FAR, "autosave log", _read)


## A read's result: `p` the log ("" none), `n` its length (-1 unreadable), `text` its bytes from _offset.
func _take(p: String, n: int, text: String, now: int) -> void:
	if p != _path:
		_path = p
		_offset = -1
		_partial = ""
		saving = false
	if p != "" and n >= 0:
		if _offset < 0 or n < _offset:
			_offset = n
		elif n > _offset:
			var all := _partial + text
			_offset = n
			var cut := all.rfind("\n")
			_partial = all.substr(cut + 1) if cut >= 0 else all
			if cut >= 0:
				feed(all.substr(0, cut), now)
	if saving and now - _since > STUCK_MSEC:
		saving = false
	_box.visible = saving or now < _hide_at


## Reads what the log has added since the last poll and shows or hides the box.
func poll(now: int) -> void:
	var p := str(log_path.call()) if log_path.is_valid() else ""
	if p != _path:
		_path = p
		_offset = -1
		_partial = ""
		saving = false
	if p != "":
		var f := FileAccess.open(p, FileAccess.READ)
		if f != null:
			var n := f.get_length()
			if _offset < 0 or n < _offset:
				_offset = n  # what was there before is an earlier run's, or long done (a new log starts over)
			elif n > _offset:
				f.seek(_offset)
				var text := _partial + f.get_buffer(n - _offset).get_string_from_utf8()
				_offset = n
				var cut := text.rfind("\n")
				_partial = text.substr(cut + 1) if cut >= 0 else text
				if cut >= 0:
					feed(text.substr(0, cut), now)
	if saving and now - _since > STUCK_MSEC:
		saving = false
	_box.visible = saving or now < _hide_at


## Takes whole log lines: an autosave starting or finishing.
func feed(text: String, now: int) -> void:
	var was_saving := saving
	var state := scan(text, saving, save_name)
	var begun := int(state[2])
	if begun > 0:
		_since = now
		_hide_at = now + MIN_SHOW_MSEC  # a quick save is still seen
	saving = bool(state[0])
	save_name = str(state[1])
	_label.text = TEXT
	if (was_saving or begun > 0) and not saving and save_name != "" and text.contains("Saving finished"):
		autosave_finished.emit(save_name)


## [saving, save name, autosaves begun] after these log lines, from `was` and `name`: "Saving to _autosave<n> ..."
## starts an autosave (a save by name, /server-save or the Esc menu's, isn't one), "Saving finished"
## or a failed save ends it.
static func scan(text: String, was: bool, name: String) -> Array:
	var on := was
	var n := name
	var begun := 0
	for line in text.split("\n", false):
		var at := line.find("Saving to ")
		if at >= 0:
			var rest := line.substr(at + 10)
			var end := rest.find(" ")
			var target := rest.substr(0, end) if end >= 0 else rest.trim_suffix(".")
			if target.begins_with("_autosave"):
				on = true
				n = target
				begun += 1
		elif on and (line.contains("Saving finished") or (line.contains("aving") and (line.contains("failed") or line.contains("Error")))):
			on = false
	return [on, n, begun]


## The job's spec for a local server's log: "local|<port>|<data dir>/factorio-current.log", "" for a server
## on another PC. Main thread only (data_dir from Paths.server_data_dir()).
static func local_spec(host: String, port: int, data_dir: String) -> String:
	if host != "127.0.0.1" and host != "localhost" and host != "::1":
		return ""
	return "local|%d|%s" % [port, data_dir.path_join("factorio-current.log")]


## A local server's log when it is the one on `port` (its arguments name `--enable-lua-udp <port>`), else "".
## Main thread only (Paths.server_data_dir()): --autosave-poll=main's way.
static func local_log_for(host: String, port: int) -> String:
	if host != "127.0.0.1" and host != "localhost" and host != "::1":
		return ""
	var p := Paths.server_data_dir().path_join("factorio-current.log")
	return p if log_names_port(p, port) else ""


static func log_names_port(path: String, port: int) -> bool:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return false
	var head := f.get_buffer(mini(HEAD_BYTES, f.get_length())).get_string_from_utf8()
	return head.contains("\"--enable-lua-udp\" \"%d\"" % port)
