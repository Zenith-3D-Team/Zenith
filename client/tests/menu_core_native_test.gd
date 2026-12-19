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
	print("MENU CORE NATIVE FAILS: %d" % _fails)
	quit(1 if _fails > 0 else 0)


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
	_check(Settings.recommended_merged_materials("NVIDIA GeForce RTX 4080", 10.0, 5.0), "recommended_merged_materials")
	_check(Settings.models_cap(Settings.ITEM_MODELS_ALL) == -1 and Settings.models_cap(10) == 10, "models_cap")
	_check(Settings.parse_resolution("1920x1080") == Vector2i(1920, 1080), "parse_resolution")
	_check(absf(Settings.resolution_ratio("1280x720", Vector2i(2560, 1440)) - 0.5) < 1e-6, "resolution_ratio")
	_check(absf(Settings.render_scale_for(0.5, 0.5) - 0.25) < 1e-6, "render_scale_for")
	var f := Settings.followed("", Vector2i(1280, 720), true, Vector2i(1280, 720), false)
	_check(not bool(f["change"]), "followed default unchanged")


func _test_ui_helpers(nat: RefCounted) -> void:
	_check(nat.call("front_end_parse_address", "localhost:34200") == ["127.0.0.1", 34200], "parse_address localhost")
	_check(nat.call("front_end_parse_address", "[::1]:34201") == ["::1", 34201], "parse_address ipv6")
	_check(str(nat.call("settings_wrap_tooltip", "short|hello world foo bar", 12)) == "hello world\nfoo bar", "wrap_tooltip")
	_check(str(nat.call("settings_format_numeric", 1.2500, 0.05)) == "1.25", "format_numeric")
	_check(absf(float(nat.call("settings_parse_slider_input", "50%", 0.0, 1.0, 0.05, 100.0, false)) - 0.5) < 1e-6, "parse_slider_input")
	_check(str(nat.call("settings_slug", "Graphics / View!")) == "graphics___view", "slug")
	_check(nat.call("packs_picker_variants", "transport-belt", ["transport-belt", "transport-belt-start", "transport-belt-end"]) == ["transport-belt"], "picker_variants belt")
	_check(str(nat.call("packs_variant_label", "stone-wall", "stone-wall-ne")) == "Corner", "variant_label wall")
	_check(str(nat.call("packs_credit_line", {"info": {"author": "Bob", "licence": "© Bob, used with permission"}})) == "© Bob · used with permission", "credit_line")
	_check(nat.call("packs_filter_items", [{"name": "iron-plate"}, {"name": "copper-plate"}], "iron") == ["iron-plate"], "packs_filter_items")
	_check(nat.call("packs_filter_keys", PackedStringArray(["item:iron-plate", "technology:automation"]), "tech", true) == ["technology:automation"], "packs_filter_keys")
