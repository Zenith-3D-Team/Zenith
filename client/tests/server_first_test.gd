extends SceneTree
## fix/load-stall: "Give the server the CPU first" takes the client's process to Normal on Windows, not BelowNormal
## (which starved the client while Factorio loaded a save: loads from the menu stood still 5-52 s);
## `--server-first-class=below` is the old class. Fails on the code before the fix (no server_first.gd; main.gd asked
## Windows for BelowNormal whenever the setting was on).
##
##   godot --headless --audio-driver Dummy --path client --log-file <abs> -s res://tests/server_first_test.gd

var fails := 0


func _ok(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	var path := "res://scripts/net/server_first.gd"
	_ok(ResourceLoader.exists(path), "server_first.gd exists")
	if ResourceLoader.exists(path):
		var sf: Script = load(path)
		_ok(str(sf.call("low_class", "")) == "Normal", "default (no switch): Normal")
		_ok(str(sf.call("low_class", "normal")) == "Normal", "normal: Normal")
		_ok(str(sf.call("low_class", "below")) == "BelowNormal", "below: BelowNormal (before)")
		_ok(str(sf.call("low_class", " Below ")) == "BelowNormal", "below, any case and spaces")
		_ok(str(sf.call("low_class", "junk")) == "Normal", "unknown: the default")
	# main.gd's Windows request takes its low class from server_first.gd, not a fixed BelowNormal.
	var src := FileAccess.get_file_as_string("res://scripts/main.gd")
	_ok(not src.contains("\"BelowNormal\" if low"), "main.gd no longer asks for a fixed BelowNormal")
	_ok(src.contains("ServerFirst.low_class(Settings.arg_value(\"--server-first-class=\"))"), "main.gd asks server_first.gd")
	# Owner: the client keeps its own priority while the server loads: off by default, and turned off once in
	# an older settings file (settings.gd _server_first_off_once).
	var st := FileAccess.get_file_as_string("res://scripts/menu/settings.gd")
	_ok(st.contains('"server_first": false,'), "Give the server the CPU first off by default")
	_ok(st.contains('_cfg.set_value("graphics", "server_first", false)'), "turned off once in older settings files")
	var reg := FileAccess.get_file_as_string("res://scripts/switches.gd")
	_ok(reg.contains("\"--server-first-class\""), "switch registered")
	print("server_first_test: %s (%d failed)" % ["PASS" if fails == 0 else "FAIL", fails])
	quit(1 if fails > 0 else 0)
