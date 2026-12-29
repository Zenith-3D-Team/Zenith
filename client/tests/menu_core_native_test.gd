extends SceneTree
## Unit tests for MenuCoreNative and its menu/settings/mod/save/map-gen/RCON callers.
## Run headless:
##   godot --headless --audio-driver Dummy --path client -s res://tests/menu_core_native_test.gd

const NativeLibrary := preload("res://scripts/native_library.gd")
const Rcon := preload("res://scripts/menu/rcon.gd")
const FactorioSettings := preload("res://scripts/menu/factorio_settings.gd")
const ModChoices := preload("res://scripts/menu/mod_choices.gd")
const Saves := preload("res://scripts/menu/saves.gd")
const MapGen := preload("res://scripts/menu/map_gen.gd")
const CoreSplit := preload("res://scripts/menu/core_split.gd")
const Paths := preload("res://scripts/menu/paths.gd")
const Settings := preload("res://scripts/menu/settings.gd")

var _fails := 0


func _check(cond: bool, what: String) -> void:
	if not cond:
		_fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	NativeLibrary.ensure()
	_check(ClassDB.class_exists(&"MenuCoreNative"), "MenuCoreNative registered")
	var nat: RefCounted = ClassDB.instantiate(&"MenuCoreNative")
	_check(nat != null, "MenuCoreNative instantiated")
	if nat != null:
		_test_rcon(nat)
		_test_factorio_settings(nat)
		_test_mod_choices(nat)
		_test_saves(nat)
		_test_map_gen(nat)
		_test_core_split(nat)
		_test_paths_and_settings(nat)
		_test_ui_helpers(nat)
	_test_unix_factorio_search()
	_finish.call_deferred()


func _finish() -> void:
	await process_frame
	_test_later_notes()
	print("MENU CORE NATIVE FAILS: %d" % _fails)
	quit(1 if _fails > 0 else 0)


## A setting the game, the world or the server reads only at its start says so on the settings page, in both
## layouts. The server's and the engine's are found in their sources, so a new one can't be forgotten.
const LATER_WORDS := ["from the next server start", "from the next start", "from the next game", "Needs restart", "after a restart"]
const LATER_ALSO := ["factorio/server_data", "factorio/core_split", "graphics/ssao", "sound/max_voices", "camera/default_view"]


func _test_later_notes() -> void:
	var re := RegEx.new()
	re.compile("get_value\\(\"(factorio|graphics)\", \"(\\w+)\"")
	var sources: String = load("res://scripts/menu/server_launcher.gd").source_code
	var settings_source: String = load("res://scripts/menu/settings.gd").source_code.replace("\r", "")
	for head: String in ["static func engine_overrides(", "static func renderer(", "static func apply_merged_materials("]:
		var at := settings_source.find(head)
		_check(at >= 0, "later notes: settings.gd has " + head)
		if at >= 0:
			var end := settings_source.find("\nstatic func ", at + 1)
			sources += settings_source.substr(at, end - at)
	var keys := {}
	for m: RegExMatch in re.search_all(sources):
		keys[m.get_string(1) + "-" + m.get_string(2)] = true
	for k: String in LATER_ALSO:
		keys[k.replace("/", "-")] = true
	var window: Node = load("res://scripts/menu/settings_window.gd").new()
	root.add_child(window)
	var builders := {"Graphics": "_graphics_legacy", "Sound": "_sound_legacy", "Other": "_other_legacy",
		"Camera": "_camera_legacy", "Factorio": "_factorio_legacy"}
	for old: bool in [false, true]:
		var shown := {}
		for tab: String in builders:
			window.open_tab(tab)
			if old:
				var pane: Node = window.get("_pane")
				for c in pane.get_children():
					pane.remove_child(c)
					c.queue_free()
				window.call(builders[tab])
			for k: String in keys:
				var c := window.find_child(k, true, false) as Control
				if c == null:
					continue
				shown[k] = true
				var text := c.tooltip_text + " " + str(c.get_meta(&"base_tooltip", ""))
				var title: Variant = c.get_meta(&"row_title", null)
				if title is Control:
					text += " " + (title as Control).tooltip_text
				# The note beside the control (old layout): in its box, or the box round a slider's box.
				var row: Node = c.get_parent()
				while row is BoxContainer:
					for n in row.get_children():
						if n is Label:
							text += " " + (n as Label).text
					row = row.get_parent() if row.get_parent() is HBoxContainer else null
				text = text.replace("\n", " ")
				_check(LATER_WORDS.any(func(w: String) -> bool: return text.contains(w)),
					"later notes: %s says when it applies (%s layout)" % [k, "old" if old else "card"])
		for k: String in ["factorio-autosave_interval", "factorio-autosave_slots", "factorio-verbose_logging",
				"factorio-port_base", "factorio-server_data", "graphics-merged_materials", "graphics-render_thread"]:
			_check(shown.has(k), "later notes: %s was found on the page (%s layout)" % [k, "old" if old else "card"])
	window.queue_free()


func _test_rcon(nat: RefCounted) -> void:
	var pkt: PackedByteArray = nat.call("rcon_encode_packet", 42, 2, "/status")
	_check(pkt.size() == 4 + 4 + 4 + 7 + 2, "rcon encode size")
	var popped: Dictionary = nat.call("rcon_try_pop_packet", pkt)
	_check(bool(popped.get("ok", false)), "rcon pop ok")
	_check(int(popped.get("id", 0)) == 42, "rcon pop id")
	_check(int(popped.get("kind", 0)) == 2, "rcon pop kind")
	_check(str(popped.get("body", "")) == "/status", "rcon pop body")
	_check(int(popped.get("consumed", 0)) == pkt.size(), "rcon pop consumed")

	# Truncated packet
	var partial: PackedByteArray = pkt.slice(0, pkt.size() - 1)
	var p2: Dictionary = nat.call("rcon_try_pop_packet", partial)
	_check(not bool(p2.get("ok", false)) and not p2.has("error"), "rcon partial waits")

	# Invalid negative/huge size
	var bad := PackedByteArray([5, 0, 0, 0, 0, 0, 0, 0, 0])
	var p3: Dictionary = nat.call("rcon_try_pop_packet", bad)
	_check(not bool(p3.get("ok", false)) and p3.has("error"), "rcon rejects size < 10")
	var huge := PackedByteArray([0xff, 0xff, 0xff, 0x7f, 0, 0, 0, 0])
	var p4: Dictionary = nat.call("rcon_try_pop_packet", huge)
	_check(not bool(p4.get("ok", false)) and p4.has("error"), "rcon rejects huge size")

	# Relay headers
	var r_ok: Dictionary = nat.call("rcon_parse_relay_header", "ZRC1extra".to_ascii_buffer())
	_check(str(r_ok.get("state", "")) == "ok" and int(r_ok.get("consumed", 0)) == 4, "relay ok")
	var r_bad: Dictionary = nat.call("rcon_parse_relay_header", "HTTP".to_ascii_buffer())
	_check(str(r_bad.get("state", "")) == "not_relay", "relay not_relay")
	var msg := "busy".to_utf8_buffer()
	var refused := PackedByteArray()
	refused.append_array("ZRL!".to_ascii_buffer())
	refused.append_array(PackedByteArray([0, 0, 0, msg.size()]))
	refused.append_array(msg)
	var r_ref: Dictionary = nat.call("rcon_parse_relay_header", refused)
	_check(str(r_ref.get("state", "")) == "refused" and str(r_ref.get("reason", "")) == "busy", "relay refused")


func _test_factorio_settings(nat: RefCounted) -> void:
	var ini := """
[general]
locale=de
; locale=en
[sound]
master-volume=0.35
[graphics]
show-clouds=false
full-screen=true
color-filter=protanopia
[interface]
ui-scale-mode=custom
custom-ui-scale=1.22
train-visualization-length=99
[controls]
move-up=W
"""
	var parsed: Dictionary = FactorioSettings.parse(ini)
	_check(str(parsed.get("general/locale", "")) == "de", "ini locale")
	_check(not parsed.has("controls/move-up"), "ini skips controls")
	var vals: Dictionary = FactorioSettings.values_from(ini)
	_check(absf(float(vals["sound"]["master"]) - 0.35) < 1e-6, "ini volume")
	_check(vals["graphics"]["clouds"] == false, "ini bool")
	_check(str(vals["graphics"]["window_mode"]) == "fullscreen", "ini fullscreen")
	_check(str(vals["graphics"]["color_filter"]) == "protanopia", "ini color filter")
	_check(str(vals["interface"]["ui_scale"]) == "1.25", "ini ui_scale nearest")
	_check(int(vals["interface"]["train_vis_length"]) == 12, "ini wagons clamped")
	_check(str(vals["general"]["locale"]) == "de", "ini general locale")


func _test_mod_choices(nat: RefCounted) -> void:
	_check(ModChoices.newer("1.10.0", "1.9.3"), "version 1.10.0 > 1.9.3")
	_check(not ModChoices.newer("1.2.0", "1.2.0"), "version equal")
	_check(ModChoices.highest(["1.0.0", "1.10.0", "1.9.3"]) == "1.10.0", "highest version")
	var deps := ModChoices.dependencies({"dependencies": ["base >= 2.0", "? helper", "! clash", "(?) opt", "~ req", "+ rec"]})
	_check(deps.size() == 6, "deps count")
	_check(deps[0] == ["", "base"], "dep required")
	_check(deps[2] == ["!", "clash"], "dep incompatible")
	_check(deps[5] == ["+", "rec"], "dep recommended")

	var states: Dictionary = nat.call("mod_parse_states", "", '{"mods":[{"name":"base","enabled":true},{"name":"foo","enabled":true,"version":"1.0.0"},{"name":"bar","enabled":true}]}')
	_check(bool(states.get("bar", false)) and not states.has("foo"), "synced mod-list skips versioned")

	var have: Dictionary = nat.call("mod_scan_folder_names", PackedStringArray(["a_1.0.0.zip", "factorio-3d-bridge_0.1.0.zip"]), PackedStringArray(["b_2.0.0"]), {}, "/mods")
	_check(have.has("a") and have.has("b") and not have.has("factorio-3d-bridge"), "scan folder names")

	var infos := {
		"a": {"dependencies": ["b"]},
		"b": {"dependencies": []},
		"c": {"dependencies": ["! a"]},
	}
	var running := {}
	var res: Dictionary = nat.call("mod_resolve_add_to", running, ["a", "c"], have, infos)
	var added: Array = res["added"]
	var left_out: Array = res["left_out"]
	_check(added.has("a") and added.has("b"), "add_to closure")
	_check(left_out.size() == 1, "add_to conflict left_out")


func _test_saves(nat: RefCounted) -> void:
	_check(Saves.clean_name("  My Save!.zip ") == "My Save", "clean_name")
	_check(str(nat.call("saves_when_text", 1700000000, 1700000000, 0)).begins_with("Today "), "when Today")
	_check(str(nat.call("saves_when_text", 1700000000 - 86400, 1700000000, 0)).begins_with("Yesterday "), "when Yesterday")
	var sorted: Array = nat.call("saves_sort_entries", [{"name": "b"}, {"name": "A"}], [{"modified": 10}, {"modified": 50}])
	_check(str(sorted[0]["name"]) == "A" and int(sorted[2]["modified"]) == 50, "saves sort entries")


func _test_map_gen(nat: RefCounted) -> void:
	var stripped := MapGen.strip_comments({"_comment": "hi", "a": {"_x": 1, "b": 2}})
	_check(not stripped.has("_comment") and int(stripped["a"]["b"]) == 2 and not stripped["a"].has("_x"), "strip_comments")
	var merged := MapGen.merged({"a": {"x": 1, "y": 2}}, {"a": {"y": 3}, "z": 4})
	_check(int(merged["a"]["x"]) == 1 and int(merged["a"]["y"]) == 3 and int(merged["z"]) == 4, "merged")
	var s := {}
	MapGen.set_value(s, "gen/autoplace_controls/iron-ore/richness", 2.0)
	_check(float(MapGen.get_value(s, "gen/autoplace_controls/iron-ore/richness", 0.0)) == 2.0, "get/set_value")
	_check(MapGen.percent(0.0) == "None" and MapGen.percent(1.5) == "150%", "percent")
	_check(int(nat.call("map_gen_diff_count", {"a": 1.0}, {"a": 1.0 + 1e-12})) == 0, "diff epsilon")
	_check(int(nat.call("map_gen_diff_count", {"a": 1.0}, {"a": 2.0})) == 1, "diff changed")


func _test_core_split(nat: RefCounted) -> void:
	var p := CoreSplit.parse_classes("0:1,1:1,2:0,3:0")
	var m := CoreSplit.split_mask(p["classes"], p["many"])
	_check(bool(m["ok"]) and int(m["big"]) == 3 and int(m["all"]) == 15, "core_split mask")
	var lc := CoreSplit.linux_classes({0: 5000, 1: 5000, 2: 3000})
	_check(int(lc[0]) == 1 and int(lc[2]) == 0, "core_split linux_classes")
	var w := {}
	_check(not CoreSplit.watch_step(w, 0.0, true, 0), "watch_step grace")


func _test_paths_and_settings(nat: RefCounted) -> void:
	_check(Paths.read_data_dir("/f/bin/x64/factorio.exe").ends_with("/f/data"), "read_data_dir")
	_check(bool(nat.call("paths_parse_config_path_cfg", "use-system-read-write-data-directories=false\n")), "config-path.cfg")
	_check(Settings.recommended_preset(16, "NVIDIA GeForce RTX 4080") == "ultra", "recommended_preset ultra")
	_check(Settings.recommended_preset(8, "AMD Custom GPU 0405 (RADV VANGOGH)") == "low", "recommended_preset: Steam Deck")
	_check(Settings.recommended_preset(8, "AMD Custom GPU 0405") == "high", "recommended_preset: the same chip's Windows name as before")
	_check(Settings.recommended_merged_materials("NVIDIA GeForce RTX 4080", 10.0, 5.0), "recommended_merged_materials")
	_check(Settings.models_cap(Settings.ITEM_MODELS_ALL) == -1 and Settings.models_cap(10) == 10, "models_cap")
	_check(Settings.parse_resolution("1920x1080") == Vector2i(1920, 1080), "parse_resolution")
	_check(absf(Settings.resolution_ratio("1280x720", Vector2i(2560, 1440)) - 0.5) < 1e-6, "resolution_ratio")
	_check(absf(Settings.render_scale_for(0.5, 0.5) - 0.25) < 1e-6, "render_scale_for")
	var f := Settings.followed("", Vector2i(1280, 720), true, Vector2i(1280, 720), false)
	_check(not bool(f["change"]), "followed default unchanged")


## The Linux search on made-up folders (also on Windows: it only reads files under the home it is given).
func _test_unix_factorio_search() -> void:
	var root := OS.get_user_data_dir().path_join("factorio_search_test_%d" % Time.get_ticks_usec())
	var home := root.path_join("home")
	var steam := home.path_join(".local/share/Steam")
	var library := root.path_join("sdcard")
	var flatpak := home.path_join(".var/app/com.valvesoftware.Steam/.local/share/Steam")
	var windows_one := steam.path_join("steamapps/common/Factorio/bin/x64/factorio.exe")
	var on_card := library.path_join("steamapps/common/Factorio/bin/x64/factorio")
	var in_flatpak := flatpak.path_join("steamapps/common/Factorio/bin/x64/factorio")
	var made: Array[String] = []
	_make(windows_one, "", made)
	_check(Paths.unix_factorio_exe(home) == "", "a factorio.exe is not taken on Linux")
	_check(Paths.only_proton(home), "only the Proton one is said")
	_make(in_flatpak, "", made)
	_check(Paths.unix_factorio_exe(home) == in_flatpak, "Steam from Flatpak is found")
	_check(not Paths.only_proton(home), "with a native one there is no Proton complaint")
	_make(steam.path_join("steamapps/libraryfolders.vdf"), "\"path\"\t\t\"%s\"" % library, made)
	_make(on_card, "", made)
	_check(Paths.unix_factorio_exe(home) == on_card, "a library of the usual Steam comes before Flatpak's")
	made.reverse()
	for file in made:
		DirAccess.remove_absolute(file)
		var dir := file.get_base_dir()
		while dir.begins_with(root) and DirAccess.remove_absolute(dir) == OK:
			dir = dir.get_base_dir()


func _make(file: String, text: String, made: Array[String]) -> void:
	DirAccess.make_dir_recursive_absolute(file.get_base_dir())
	var f := FileAccess.open(file, FileAccess.WRITE)
	f.store_string(text)
	f.close()
	made.append(file)


func _test_ui_helpers(nat: RefCounted) -> void:
	_check(nat.call("front_end_parse_address", "localhost:34200") == ["127.0.0.1", 34200], "parse_address localhost")
	_check(nat.call("front_end_parse_address", "[::1]:34201") == ["::1", 34201], "parse_address ipv6")
	_check(str(nat.call("settings_wrap_tooltip", "short|hello world foo bar", 12)) == "hello world\nfoo bar", "wrap_tooltip")
	_check(str(nat.call("settings_format_numeric", 1.2500, 0.05)) == "1.25", "format_numeric")
	_check(absf(float(nat.call("settings_parse_slider_input", "50%", 0.0, 1.0, 0.05, 100.0, false)) - 0.5) < 1e-6, "parse_slider_input")
	_check(absf(float(nat.call("settings_parse_slider_input", "45°", 0.0, 90.0, 1.0, 1.0, false)) - 45.0) < 1e-6, "parse_slider_input degrees")
	# The settings window's signs were once saved through the wrong code page, which leaves these three letters.
	var window: GDScript = load("res://scripts/menu/settings_window.gd")
	var shown: String = window.addon_number_text(45.0, {"unit": "°", "max": 90.0})
	_check(shown == "45°", "addon_number_text degrees: " + shown)
	for letter: int in [0xc2, 0xc3, 0xe2]:
		_check(not window.source_code.contains(char(letter)), "settings_window.gd's text is not garbled (%x)" % letter)
	_check(str(nat.call("settings_slug", "Graphics / View!")) == "graphics___view", "slug")
	_check(nat.call("packs_picker_variants", "transport-belt", ["transport-belt", "transport-belt-start", "transport-belt-end"]) == ["transport-belt"], "picker_variants belt")
	_check(str(nat.call("packs_variant_label", "stone-wall", "stone-wall-ne")) == "Corner", "variant_label wall")
	_check(str(nat.call("packs_credit_line", {"info": {"author": "Bob", "licence": "© Bob, used with permission"}})) == "© Bob · used with permission", "credit_line")
	_check(nat.call("packs_filter_items", [{"name": "iron-plate"}, {"name": "copper-plate"}], "iron") == ["iron-plate"], "packs_filter_items")
	_check(nat.call("packs_filter_keys", PackedStringArray(["item:iron-plate", "technology:automation"]), "tech", true) == ["technology:automation"], "packs_filter_keys")
