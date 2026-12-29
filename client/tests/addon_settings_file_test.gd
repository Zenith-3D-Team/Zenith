extends Node
## user://addon-settings.json (scripts/addons/addon_settings_file.gd), what the Zenith launcher shows add-ons' settings
## from: written once for many declarations, not at all when nothing changed; an add-on that is off keeps its entry, one
## no longer installed loses it; a broken file is made again. Exits with 1 if a check fails.
##
##   godot --headless --audio-driver Dummy --log-file <abs> --path client res://tests/addon_settings_file_test.tscn

const AddonHost := preload("res://scripts/addons/addon_host.gd")
const SettingsFile := preload("res://scripts/addons/addon_settings_file.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const Controls := preload("res://scripts/player/controls.gd")
const TestEnv := preload("res://tests/test_env.gd")

const ALPHA := """extends Node
func addon_start(api) -> void:
	var s = api.settings
	s.add("count", "number", 8, "Count", {"min": 1, "max": 40, "unit": "tiles", "section": "One", "note": "How many"})
	s.add("blur", "number", 0.35, "Blur", {"min": 0.05, "max": 1.0, "step": 0.05})
	s.add("on", "bool", true, "On")
	s.add("size", "choice", 0, "Size", {"choices": [["Small", 0], ["Half", 0.5], ["Named", "x"]]})
	s.add("folder", "text", "", "Folder", {"placeholder": "none"})
	for i in 200:
		s.add("many_%d" % i, "bool", false, "Many")
	api.ui.set_options(func(_box) -> void: pass)
"""
const BETA := """extends Node
func addon_start(_api) -> void:
	pass
"""

var fails := 0
var checks := 0
var _folder := ""


func check(ok: bool, what: String) -> void:
	checks += 1
	fails += int(not ok)
	print("ok    " if ok else "FAIL  ", what)


func _addon(id: String, version: String, code: String) -> void:
	var dir := _folder.path_join(id)
	DirAccess.make_dir_recursive_absolute(dir)
	FileAccess.open(dir.path_join("addon.json"), FileAccess.WRITE).store_string(JSON.stringify(
		{"id": id, "name": id, "version": version, "api": 1.1, "entry": "main.gd"}))
	FileAccess.open(dir.path_join("main.gd"), FileAccess.WRITE).store_string(code)


func _read(file: String) -> Dictionary:
	var out: Variant = JSON.parse_string(FileAccess.get_file_as_string(file))
	return out if out is Dictionary else {}


## A new host over the folder, as at Zenith's start, until its file is settled.
func _run(file: String) -> Array:
	var host := AddonHost.new()
	host.autoload = false
	add_child(host)
	var out: SettingsFile = host._settings_file
	out.path = file
	out.wait_time = 0.2
	host.load_all([[_folder, "test"]])
	await out.timeout
	out.settle()
	return [host, out]


func _end(host: Node) -> void:
	host.queue_free()
	await host.tree_exited


func _ready() -> void:
	TestEnv.isolate("addon-settings-file-test")
	Settings.use_file("user://test-settings.cfg")
	Controls.define()
	_folder = ProjectSettings.globalize_path("user://some-addons")
	var file := "user://written.json"
	_addon("alpha-one", "1.2.0", ALPHA)
	_addon("beta", "0.1.0", BETA)
	_addon("gone", "0.1.0", BETA)
	_addon("sleeper", "0.1.0", BETA)
	for id in ["alpha-one", "beta"]:
		Settings.set_value("addons", id, true)
	for id in ["gone", "sleeper"]:
		Settings.set_value("addons", id, false)
	var old := {"version": "0.0.9", "settings": [{"id": "x", "type": "bool", "label": "X", "section": "", "note": "", "default": true}]}
	FileAccess.open(file, FileAccess.WRITE).store_string(JSON.stringify({"format": 1, "addons": {"sleeper": old, "gone": old, "never-there": old, "beta": old}}))
	for f in ["addon.json", "main.gd"]:
		DirAccess.remove_absolute(_folder.path_join("gone").path_join(f))

	var made: Array = await _run(file)
	var out: SettingsFile = made[1]
	check(out.writes == 1, "205 declarations write the file once: %d" % out.writes)
	print("      gathering %d us on the main thread, the worker's part %d us" % [out.gather_usec, out.work_usec])
	var data := _read(file)
	var addons: Dictionary = data.get("addons", {})
	check(int(data.get("format", 0)) == 1 and addons.size() == 3, "the add-ons there are: %s" % [addons.keys()])
	check(addons.get("sleeper") == old, "one that is off keeps its last entry")
	check(not addons.has("gone") and not addons.has("never-there"), "one no longer installed loses it")
	check((addons.get("beta", {}) as Dictionary).get("settings") == [] and not addons["beta"].has("more_options"), "one that declares nothing says so")
	var alpha: Dictionary = addons.get("alpha-one", {})
	var defs: Array = alpha.get("settings", [])
	check(alpha.get("version") == "1.2.0" and alpha.get("more_options") == true and defs.size() == 205, "its version, that it has options of its own, and its settings")
	check(defs[0] == {"id": "count", "type": "number", "label": "Count", "section": "One", "note": "How many", "min": 1.0, "max": 40.0,
		"step": 1.0, "unit": "tiles", "max_label": "", "integer": true, "default": 8.0}, "a number as declared: %s" % [defs[0]])
	check(defs[3]["choices"] == [["Small", 0.0, "int"], ["Half", 0.5], ["Named", "x"]], "a choice says which values are whole numbers: %s" % [defs[3]["choices"]])

	# The same again: nothing is written, also with the entry of an add-on that is off now read back from JSON.
	var stamp := FileAccess.get_sha256(file)
	var host: AddonHost = made[0]
	host.set_enabled("alpha-one", false)
	out.write_down()
	out.settle()
	check(out.writes == 1 and FileAccess.get_sha256(file) == stamp, "switching an add-on off changes nothing")
	host.set_enabled("alpha-one", true)
	await out.timeout
	out.settle()
	check(out.writes == 1, "nor does switching it on again")
	await _end(host)
	made = await _run(file)
	check(made[1].writes == 0, "nor another start")
	# A setting declared later comes in; the values themselves don't touch the file.
	host = made[0]
	out = made[1]
	var api = host.find("beta")["object"]
	api.settings.add("late", "bool", false, "Late")
	await out.timeout
	out.settle()
	check(out.writes == 1 and _read(file)["addons"]["beta"]["settings"].size() == 1, "one declared later is written down")
	api.settings.set_value("late", true)
	check(out.is_stopped() and api.settings.value("late") == true, "changing a value asks for nothing")
	await _end(host)

	for broken: String in ["{\"format\": 1, \"addons\": {", "[]", "{\"format\": 1, \"addons\": 3}", "{\"format\": []}", ""]:
		FileAccess.open(file, FileAccess.WRITE).store_string(broken)
		made = await _run(file)
		check(made[1].writes == 1 and (_read(file)["addons"] as Dictionary).size() == 2, "a broken file is made again: %s" % broken)
		await _end(made[0])
	check(DirAccess.get_files_at("user://").size() == 2, "nothing is left beside it: %s" % [DirAccess.get_files_at("user://")])
	TestEnv.clean()
	print("%d checks, FAILS: %d" % [checks, fails])
	get_tree().quit(1 if fails > 0 else 0)
