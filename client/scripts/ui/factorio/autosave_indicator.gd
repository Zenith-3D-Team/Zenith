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

static var enabled := Switches.on("--autosave-indicator")

## -> String: the server log to watch, "" for none (main.gd: the menu's server's, or a local one's).
var log_path := Callable()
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


func _ready() -> void:
	set_process(enabled)


func _process(_delta: float) -> void:
	var now := Time.get_ticks_msec()
	if now < _next_poll:
		return
	_next_poll = now + POLL_MSEC
	poll(now)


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
	var state := scan(text, saving, save_name)
	if int(state[2]) > 0:
		_since = now
		_hide_at = now + MIN_SHOW_MSEC  # a quick save is still seen
	saving = bool(state[0])
	save_name = str(state[1])
	_label.text = TEXT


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


## A local server's log when it is the one on `port` (its arguments name `--enable-lua-udp <port>`), else "".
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
