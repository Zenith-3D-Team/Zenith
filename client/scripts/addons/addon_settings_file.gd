extends Timer
## user://addon-settings.json: what each add-on's settings are, written down for programs that can't run an add-on's
## code: the Zenith launcher shows and changes them from it (docs/ADDONS.md). Zenith itself never reads it back but to
## see whether it changed.
##
##   {"format": 1, "addons": {"<id>": {"version", "settings": [AddonSettings.list()], "more_options": true when it
##   builds options of its own (api.ui.set_options)}}}
##
## JSON has one kind of number, so a choice whose value is a whole number says so: [label, value, "int"].
## An add-on that runs and declares nothing has an empty list. One that is off keeps its last entry; one that is no
## longer installed loses it.
##
## A child of addon_host.gd, which calls touch() when an add-on starts and when one declares a setting. The file is
## made once, WAIT after the last of them: gathering is the main thread's, the rest (reading, comparing, writing) a
## worker's.

const Workers := preload("res://scripts/world/workers.gd")
const AddonLoader := preload("res://scripts/addons/addon_loader.gd")
const SafeFile := preload("res://scripts/util/safe_file.gd")

const FORMAT := 1
const PATH := "user://addon-settings.json"
const WAIT := 2.0

## Another file (tests).
var path := PATH
## Files written, and what the last gathering and the last worker's part took (µs).
var writes := 0
var gather_usec := 0
var work_usec := 0

var _host
var _task := -1
var _result := {}


func _init(host = null) -> void:
	_host = host
	one_shot = true
	wait_time = WAIT
	process_mode = Node.PROCESS_MODE_ALWAYS
	ignore_time_scale = true
	timeout.connect(write_down)


## Something was declared: the file is made once nothing more was for WAIT seconds.
func touch() -> void:
	if is_inside_tree():
		start()


func write_down() -> void:
	if _host == null or (path == PATH and not AddonLoader.test_folders.is_empty()):
		return
	if _task >= 0:
		if not WorkerThreadPool.is_task_completed(_task):
			start()
			return
		settle()
	var at := Time.get_ticks_usec()
	var now := {}
	for m: Dictionary in _host.running():
		var api = m["object"]
		var entry := {"version": str(m["version"]), "settings": api.settings.list()}
		if api.ui._options_builder().is_valid():
			entry["more_options"] = true
		now[str(m["id"])] = entry
	var installed: Array = _host.addons.map(func(m: Dictionary) -> String: return str(m["id"]))
	gather_usec = Time.get_ticks_usec() - at
	if now.is_empty():
		return
	_result = {}
	_task = Workers.add(_work.bind(ProjectSettings.globalize_path(path), now, installed, _result), false, "add-on settings file")


## Waits for a write that is under way.
func settle() -> void:
	if _task < 0:
		return
	WorkerThreadPool.wait_for_task_completion(_task)
	_task = -1
	writes += int(bool(_result.get("wrote", false)))
	work_usec = int(_result.get("usec", 0))


func _exit_tree() -> void:
	settle()


static func _work(file: String, now: Dictionary, installed: Array, result: Dictionary) -> void:
	var at := Time.get_ticks_usec()
	var before := _read(file)
	var text := JSON.stringify(merged(before, now, installed), "\t", true, true)
	# Compared as read back: JSON makes every number a float.
	if JSON.parse_string(text) != before:
		result["wrote"] = _write(file, text + "\n")
	result["usec"] = Time.get_ticks_usec() - at


## The file's new content: `now` ({id: entry} of the running add-ons) over what it said of the others installed.
static func merged(before: Dictionary, now: Dictionary, installed: Array) -> Dictionary:
	var out := {}
	var kept: Variant = before.get("addons") if int(before.get("format", 0)) == FORMAT else null
	if kept is Dictionary:
		for id: Variant in kept:
			if installed.has(str(id)) and kept[id] is Dictionary:
				out[str(id)] = kept[id]
	for id: String in now:
		var entry: Dictionary = now[id]
		entry["settings"] = (entry["settings"] as Array).map(_plain)
		out[id] = entry
	return {"format": FORMAT, "addons": out}


static func _plain(def: Dictionary) -> Dictionary:
	if str(def["type"]) == "choice":
		def["choices"] = (def["choices"] as Array).map(func(c: Array) -> Array: return [c[0], c[1], "int"] if c[1] is int else [c[0], c[1]])
	return def


static func _read(file: String) -> Dictionary:
	if not FileAccess.file_exists(file):
		return {}
	var json := JSON.new()  # parse_string() would print an error for a broken file, which is just made again
	if json.parse(FileAccess.get_file_as_string(file)) != OK or not json.data is Dictionary:
		return {}
	var format: Variant = (json.data as Dictionary).get("format")
	return json.data if format is float or format is int else {}


## Beside it first, then in its place.
static func _write(file: String, text: String) -> bool:
	return SafeFile.write_text(file, text) == ""
