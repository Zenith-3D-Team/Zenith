extends SceneTree
## Two Zeniths on one PC (or the launcher beside one) share settings.cfg: a save here puts only what was changed here
## into the file as it stands, so the other's keys, graphics and add-ons stay. "The other" writes the file as it would.
##   godot --headless --audio-driver Dummy --path client -s res://tests/settings_shared_test.gd
## Prints "SETTINGS SHARED FAILS: 0" when all pass; quits with 1 otherwise.

const TestEnv := preload("res://tests/test_env.gd")
const Settings := preload("res://scripts/menu/settings.gd")

const AddonLoader := preload("res://scripts/addons/addon_loader.gd")

const FILE := "user://settings.cfg"

var _fails := 0


func _check(cond: bool, what: String) -> void:
	if not cond:
		_fails += 1
		print("FAIL: ", what)


func _on_disk() -> ConfigFile:
	var cfg := ConfigFile.new()
	cfg.load(FILE)
	return cfg


## The other Zenith saves: `values` [[section, key, value]] over the file as it is, null takes the key out.
func _other(values: Array) -> void:
	var cfg := _on_disk()
	for v: Array in values:
		cfg.set_value(v[0], v[1], v[2])
	cfg.save(FILE)


## The first start of a newer Zenith while another program holds the file: nothing of it is known, so no one-time change is
## made in it, and none is marked as made; the next start makes them.
func _locked_at_the_start(spare: bool) -> void:
	var cfg := ConfigFile.new()
	for key in ["migrated", "ssao_off", "belt_auto", "mod_anim_off", "full_screen_resolution", "resolution_real", "grass_preset", "wind_volume",
			"server_first_off", "dual_distance_migrated"]:
		cfg.set_value("meta", key, true)
	cfg.set_value("graphics", "server_first", true)
	cfg.set_value("graphics", "distant_horizon_manual", false)
	cfg.set_value("graphics", "cliff_wall", true)
	cfg.set_value("graphics", "shadows", "low")
	cfg.set_value("addons", "off-one", false)
	cfg.save(FILE)
	if spare:
		# (from before the last changes: the start that made them began with it)
		var older := ConfigFile.new()
		older.set_value("graphics", "shadows", "low")
		older.save(FILE + Settings.SafeFile.SPARE)
	elif FileAccess.file_exists(FILE + Settings.SafeFile.SPARE):
		DirAccess.remove_absolute(FILE + Settings.SafeFile.SPARE)
	var before := FileAccess.get_file_as_string(FILE)
	Settings.SafeFile.untold()
	Settings.SafeFile.locked_for_test = Settings.SafeFile.real_path(FILE)
	Settings.unreadable_for_test = true
	Settings.use_file(FILE)
	AddonLoader._migrate_once([{"id": "off-one", "source": "user"}])
	Settings.SafeFile.locked_for_test = ""
	Settings.unreadable_for_test = false
	Settings.flush_save()
	_check(FileAccess.get_file_as_string(FILE) == before, "held by another program at the start (spare copy %s): the file stays as it is:\n%s" % [spare, FileAccess.get_file_as_string(FILE)])
	_check(Settings.SafeFile.untold().size() == 1, "and the player is told")
	Settings.set_value("sound", "master", 0.7)
	var now := _on_disk()
	_check(is_equal_approx(float(now.get_value("sound", "master", 0.0)), 0.7) and now.get_value("graphics", "server_first") == true
		and now.get_value("addons", "off-one") == false and now.get_value("graphics", "cliff_wall", null) == true
		and not now.has_section_key("meta", "cliff_wall_off") and not now.has_section_key("meta", Settings.ADDONS_OFF_BY_DEFAULT),
		"what is changed in that session is saved, and only that:\n" + now.encode_to_text())
	Settings.use_file(FILE)
	AddonLoader._migrate_once([{"id": "off-one", "source": "user"}])
	now = _on_disk()
	_check(not now.has_section_key("graphics", "cliff_wall") and now.get_value("meta", "cliff_wall_off", false) == true
		and now.get_value("graphics", "server_first") == true and now.get_value("addons", "off-one") == false
		and now.has_section_key("meta", Settings.ADDONS_OFF_BY_DEFAULT), "the next start makes the one-time changes:\n" + now.encode_to_text())


## Settings.cfg was deleted and a folder of the very old "Factorio 3D" is still there: only what isn't here comes from it.
func _older_folder() -> void:
	var here := OS.get_user_data_dir()
	var old := here.get_base_dir().path_join("Factorio 3D")
	DirAccess.make_dir_recursive_absolute(old)
	for file: String in ["blueprints.json", "quickbar.cfg", "sound.cfg", "settings.cfg"]:
		FileAccess.open(old.path_join(file), FileAccess.WRITE).store_string("older")
	for file: String in ["blueprints.json", "quickbar.cfg"]:
		FileAccess.open(here.path_join(file), FileAccess.WRITE).store_string("today's")
	DirAccess.remove_absolute(here.path_join("settings.cfg"))
	Settings.SafeFile.untold()
	Settings.copy_old_user_folder()
	var text := func(file: String) -> String: return FileAccess.get_file_as_string(here.path_join(file)) if FileAccess.file_exists(here.path_join(file)) else ""
	_check(text.call("blueprints.json") == "today's" and text.call("quickbar.cfg") == "today's", "today's files stay as they are")
	_check(text.call("sound.cfg") == "older" and text.call("settings.cfg") == "older", "what isn't here comes from the older folder")
	_check(Settings.SafeFile.untold().is_empty(), "with nothing said about it")


func _initialize() -> void:
	TestEnv.isolate("settings-shared-test")
	Settings.use_file(FILE)
	Settings.set_value("sound", "master", 0.9)
	Settings.set_value("graphics", "shadows", "high")
	Settings.set_value("graphics", "vsync", false)
	Settings.set_value("model_packs", "order", ["a", "b"])
	Settings.bind("build", [KEY_B, 0])

	# The other one rebinds keys, changes graphics, add-ons and packs; here only the volume changes.
	_other([["controls", "pipette", "J,"], ["graphics", "shadows", "low"], ["graphics", "vsync", null],
		["addons", "night-lamps", true], ["model_packs", "order", ["b", "a"]]])
	Settings.set_value("sound", "master", 0.4)
	var now := _on_disk()
	_check(is_equal_approx(float(now.get_value("sound", "master")), 0.4), "what was changed here is in the file")
	_check(now.get_value("controls", "pipette", "") == "J," and now.get_value("graphics", "shadows") == "low"
		and now.get_value("addons", "night-lamps", false) == true and now.get_value("model_packs", "order") == ["b", "a"],
		"the other's keys, graphics, add-ons and packs stay:\n" + now.encode_to_text())
	_check(not now.has_section_key("graphics", "vsync"), "what the other put back to its default stays so")
	_check(now.has_section_key("controls", "build"), "and the rest of the file")
	_check(Settings.get_value("graphics", "shadows") == "high", "this Zenith goes on as it was until its next start")

	# Again, and saves that change nothing: still nothing of the other's is put back.
	Settings.set_value("sound", "master", 0.5)
	Settings.save()
	_check(_on_disk().get_value("graphics", "shadows") == "low" and is_equal_approx(float(_on_disk().get_value("sound", "master")), 0.5),
		"nor by the saves after that one")

	# Put back to the default here: gone from the file, the other's bindings not.
	Settings.bind("build", [])
	_check(not _on_disk().has_section_key("controls", "build") and _on_disk().get_value("controls", "pipette", "") == "J,",
		"a key put back to its default here leaves the file, the other's key stays")

	# The same setting changed in both: the last one is it.
	Settings.set_value("graphics", "shadows", "ultra")
	_check(_on_disk().get_value("graphics", "shadows") == "ultra", "the same setting changed here later: this one's")

	# A list changed in place, then saved.
	var order: Array = Settings.get_value("model_packs", "order")
	order.append("c")
	Settings.set_value("model_packs", "order", order)
	_check(_on_disk().get_value("model_packs", "order") == ["a", "b", "c"], "a list changed in place counts as changed")

	# A save a moment later (Alt-mode) and at the end of the program.
	_other([["interface", "message_delay", 17]])
	Settings.set_value("interface", "alt_mode", not bool(Settings.get_value("interface", "alt_mode")))
	Settings.flush_save()
	now = _on_disk()
	_check(int(now.get_value("interface", "message_delay", 0)) == 17 and now.get_value("interface", "alt_mode") == Settings.get_value("interface", "alt_mode"),
		"the same for a save that waited")

	# engine.cfg, read by Godot at the next start, follows the file and not this Zenith's older choices.
	_other([["graphics", "renderer", "vulkan"]])
	Settings.set_value("graphics", "render_thread", false)
	var engine := ConfigFile.new()
	engine.load(Settings.ENGINE_OVERRIDES)
	_check(engine.get_value("rendering", "rendering_device/driver.windows", "") == "vulkan"
		and int(engine.get_value("rendering", "driver/threads/thread_model", 0)) == Settings.THREAD_SAFE,
		"the next start gets the other's renderer and this one's render thread:\n" + engine.encode_to_text())
	_check(Settings.renderer() == "d3d12", "and this Zenith keeps its own meanwhile")

	# A file that is damaged or gone gets everything known here.
	for gone: bool in [false, true]:
		if gone:
			DirAccess.remove_absolute(FILE)
		else:
			FileAccess.open(FILE, FileAccess.WRITE).store_string("[sound]\n\nmaster=\"")
		Settings.set_value("sound", "master", 0.6 if gone else 0.7)
		now = _on_disk()
		_check(now.get_value("graphics", "shadows", "") == "ultra" and is_equal_approx(float(now.get_value("sound", "master", 0.0)), 0.6 if gone else 0.7),
			"%s: written whole" % ("gone" if gone else "damaged"))

	# The next start reads both.
	_other([["graphics", "shadows", "medium"]])
	Settings.use_file(FILE)
	_check(Settings.get_value("graphics", "shadows") == "medium" and is_equal_approx(float(Settings.get_value("sound", "master")), 0.6),
		"the next start has the changes of both")

	# Picked here at the value it has here already: still the player's choice, whole presets too.
	Settings.apply_preset("high")
	var low: Array = []
	for key: String in Settings.PRESETS["low"]:
		low.append(["graphics", key, Settings.PRESETS["low"][key]])
	_other(low)
	Settings.apply_preset("ultra")
	now = _on_disk()
	var mixed := PackedStringArray()
	for key: String in Settings.PRESETS["ultra"]:
		if now.get_value("graphics", key) != Settings.PRESETS["ultra"][key]:
			mixed.append("%s %s" % [key, now.get_value("graphics", key)])
	_check(mixed.is_empty(), "High here, Low in the other, then Ultra here: all of Ultra: %s" % [mixed])
	_other([["graphics", "shadows", "low"]])
	Settings.set_value("graphics", "shadows", "ultra")
	_check(_on_disk().get_value("graphics", "shadows") == "ultra", "one setting picked again at the value shown")
	_other([["graphics", "shadows", "low"]])
	Settings.set_value("sound", "master", 0.2)
	_check(_on_disk().get_value("graphics", "shadows") == "low", "once: what the other picks after that stays")

	# Put back to the default here, where only the other had changed it.
	_other([["graphics", "render_scale", 0.5], ["controls", "drop_item", "J,"]])
	Settings.reset_value("graphics", "render_scale")
	Settings.bind("drop_item", [])
	now = _on_disk()
	_check(not now.has_section_key("graphics", "render_scale") and not now.has_section_key("controls", "drop_item"),
		"a setting and a key only the other had changed, put back to their defaults here, leave the file")
	var saves := Settings.disk_saves
	Settings.reset_value("graphics", "render_scale")
	_other([["graphics", "render_scale", 0.6]])
	Settings.set_value("sound", "master", 0.3)
	_check(Settings.disk_saves == saves + 1 and is_equal_approx(float(_on_disk().get_value("graphics", "render_scale", 0.0)), 0.6),
		"nothing to put back: nothing saved, and what the other sets later stays")

	# The file is there but another program has it open: nothing is written over what can't be read, the player is told,
	# and the next save that can has both.
	_other([["graphics", "shadows", "medium"], ["graphics", "clouds", false], ["interface", "message_delay", 21]])
	Settings._cfg.erase_section_key("graphics", "clouds")
	Settings.save()
	_other([["graphics", "clouds", false]])
	var before := FileAccess.get_file_as_string(FILE)
	Settings.SafeFile.untold()
	Settings.unreadable_for_test = true
	Settings.set_value("sound", "master", 0.1)
	Settings.reset_value("graphics", "clouds")
	_check(FileAccess.get_file_as_string(FILE) == before and Settings._save_pending, "a file that can't be read is left as it is")
	_check(Settings.SafeFile.untold().size() == 1, "and the player is told")
	Settings.unreadable_for_test = false
	Settings.flush_save()  # (at the end of the program)
	now = _on_disk()
	_check(is_equal_approx(float(now.get_value("sound", "master")), 0.1) and now.get_value("graphics", "shadows") == "medium"
		and int(now.get_value("interface", "message_delay", 0)) == 21 and not now.has_section_key("graphics", "clouds"),
		"read again: this one's changes and the other's:\n" + now.encode_to_text())
	_locked_at_the_start(false)
	_locked_at_the_start(true)
	_older_folder()
	TestEnv.clean()
	print("SETTINGS SHARED FAILS: ", _fails)
	quit(1 if _fails > 0 else 0)
