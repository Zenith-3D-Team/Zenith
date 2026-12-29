extends SceneTree
## A settings.cfg with values of another type than Zenith writes (edited by hand, or by another tool): a quoted "false" is
## off, a quoted number is that number, and what can't be read is the default. Every setting is still of its own type, so
## nothing at the start stops on it, and the file keeps what it holds until the player changes that setting.
##   godot --headless --audio-driver Dummy --path client -s res://tests/settings_types_test.gd
## Prints "SETTINGS TYPES FAILS: 0" when all pass; quits with 1 otherwise.

const TestEnv := preload("res://tests/test_env.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const UiSettings := preload("res://scripts/ui/ui_settings.gd")
const AddonLoader := preload("res://scripts/addons/addon_loader.gd")
const AddonSettings := preload("res://scripts/addons/addon_settings.gd")

const FILE := "user://settings-types-test.cfg"

var _fails := 0


func _check(cond: bool, what: String) -> void:
	if not cond:
		_fails += 1
		print("FAIL: ", what)


## `values`: section -> {key: value}, read as at a start.
func _start(values: Dictionary, marks := true) -> void:
	var cfg := ConfigFile.new()
	if marks:
		for key in ["migrated", "ssao_off", "belt_auto", "mod_anim_off", "full_screen_resolution", "resolution_real", "grass_preset",
				"wind_volume", "server_first_off", "cliff_wall_off", "dual_distance_migrated", Settings.ADDONS_OFF_BY_DEFAULT, Settings.LOOKS_LEFT_DOWNLOAD]:
			cfg.set_value("meta", key, true)
	for section: String in values:
		for key: String in values[section]:
			cfg.set_value(section, key, values[section][key])
	cfg.save(FILE)
	Settings.use_file(FILE)


func _number(v: Variant) -> bool:
	return v is int or v is float


func _initialize() -> void:
	TestEnv.isolate("settings_types_test")
	_start({"graphics": {"pack_decoratives": "false", "decor_models": "true", "vsync": " False ", "clouds": "0", "ssao": 0, "smoke_plumes": "maybe",
			"view_radius": "7", "render_scale": "0.5", "smoke_amount": "a lot", "entity_radius": [1], "antialiasing": 5, "look": {}, "resolution": "1280x720"},
		"interface": {"pack_icons": "true", "ui_scale": 1.25, "addon_recommend_done": "x"},
		"sound": {"ambient_on": "false", "wind_on": []},
		"alerts": {"disabled": "none", "muted": ["fire"]},
		"addons": {"one": "false", "two": "true", "three": "perhaps", "four": true},
		"addon_t": {"on": "false"},
		"map": {"minimap": "false", "minimap_size": "300", "show_tags": [], "minimap_zoom": "wide"}})
	var expected := {"graphics": {"pack_decoratives": false, "decor_models": true, "vsync": false, "clouds": false, "ssao": false, "smoke_plumes": true,
			"view_radius": 7, "render_scale": 0.5, "smoke_amount": 1.0, "entity_radius": 128, "antialiasing": "5", "look": "factorio", "resolution": "1280x720"},
		"interface": {"pack_icons": true, "ui_scale": "1.25", "addon_recommend_done": []},
		"sound": {"ambient_on": false},
		"alerts": {"disabled": [], "muted": ["fire"]},
		"addons": {"one": false, "two": true, "four": true}}
	for section: String in expected:
		for key: String in expected[section]:
			var got: Variant = Settings.get_value(section, key)
			var want: Variant = expected[section][key]
			_check(typeof(got) == typeof(want) and got == want, "[%s] %s: %s, not %s" % [section, key, var_to_str(got), var_to_str(want)])
	_check(not Settings.has_value("sound", "wind_on") and not Settings.has_value("addons", "three"), "one that can't be read counts as not set")
	var three := {"id": "three", "source": "user"}
	_check(AddonLoader.state_of(three) == "default" and not AddonLoader.enabled(three) and not AddonLoader.enabled({"id": "one", "source": "user"}),
		"an add-on isn't switched on by it")
	var ui = UiSettings.new()
	for pair: Array in [["map/minimap", false], ["map/minimap_size", 300], ["map/show_tags", true], ["map/minimap_zoom", 1.0]]:
		var got: Variant = ui.get_value(pair[0])
		_check(typeof(got) == typeof(pair[1]) and got == pair[1], "%s: %s" % [pair[0], var_to_str(got)])
	_check(AddonSettings._clean({"type": "bool", "default": true}, "false") == false, "an add-on's own switch too")

	# A start changes nothing in the file; the player's change does, that setting alone.
	var on_disk := func(section: String, key: String) -> Variant:
		var cfg := ConfigFile.new()
		cfg.load(FILE)
		return cfg.get_value(section, key, null)
	_check(on_disk.call("graphics", "smoke_plumes") is String, "the file is as it was")
	Settings.set_value("graphics", "pack_decoratives", true)
	_check(on_disk.call("graphics", "pack_decoratives") is bool and on_disk.call("graphics", "smoke_amount") is String, "only what is changed is written")

	# Every setting there is, each with every wrong type, the marks of what is done once too.
	for wrong: Variant in ["", "x", "false", 3, 2.5, true, [1, "a"], {"a": 1}, Vector2(1, 2), Color.RED, PackedStringArray(["a"])]:
		var all := {"meta": {}, "sound": {"ambient_on": wrong}, "addons": {"some": wrong}, "new_game": {"settings": wrong, "seed": wrong, "host": wrong},
			"controls": {"jump": wrong}}
		for key in ["migrated", "ssao_off", "belt_auto", "mod_anim_off", "full_screen_resolution", "resolution_real", "grass_preset", "wind_volume",
				"server_first_off", "cliff_wall_off", "dual_distance_migrated", Settings.ADDONS_OFF_BY_DEFAULT, Settings.LOOKS_LEFT_DOWNLOAD, Settings.LOOKS_SHOWN]:
			all["meta"][key] = wrong
		for section: String in Settings.DEFAULTS:
			for key: String in Settings.DEFAULTS[section]:
				if not all.has(section):
					all[section] = {}
				all[section][key] = wrong
		_start(all, false)
		var other: Array[String] = []
		for section: String in Settings.DEFAULTS:
			for key: String in Settings.DEFAULTS[section]:
				var got: Variant = Settings.get_value(section, key)
				var want: Variant = Settings.DEFAULTS[section][key]
				if typeof(got) != typeof(want) and not (_number(got) and _number(want)):
					other.append("%s/%s" % [section, key])
		_check(other.is_empty(), "with %s everywhere, of another type: %s" % [var_to_str(wrong), other])
		_check(Settings.get_value("addons", "some") == null or Settings.get_value("addons", "some") is bool, "an add-on's switch with " + var_to_str(wrong))
	print("SETTINGS TYPES FAILS: %d" % _fails)
	quit(1 if _fails > 0 else 0)
