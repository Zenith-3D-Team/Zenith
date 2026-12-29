extends SceneTree
## Unit & parity checks for UiCoreNative across all 15 UI core data/codec/layout modules.
##
##   godot --headless --audio-driver Dummy --path client --log-file <abs> -s res://tests/ui_core_native_test.gd

const TestEnv := preload("res://tests/test_env.gd")
const UiCore := preload("res://scripts/ui/factorio/ui_core_native.gd")
const BpString := preload("res://scripts/ui/factorio/bp_string.gd")
const RichText := preload("res://scripts/ui/factorio/rich_text.gd")
const Info := preload("res://scripts/ui/factorio/info_text.gd")
const ModOwners := preload("res://scripts/ui/factorio/mod_owners.gd")
const PediaCache := preload("res://scripts/ui/factorio/pedia_cache.gd")
const UiSkins := preload("res://scripts/ui/factorio/ui_skins.gd")
const UiSounds := preload("res://scripts/ui/factorio/ui_sounds.gd")

var SmoothBar: Script
var Pins: Script
var PinsHud: Script
var MapSearch: Script

var _passes := 0
var _fails := 0


func check(ok: bool, what: String) -> void:
	if ok:
		_passes += 1
	else:
		_fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	TestEnv.isolate("ui_core_native_test")
	SmoothBar = load("res://scripts/ui/factorio/smooth_bar.gd")
	Pins = load("res://scripts/ui/factorio/pins.gd")
	PinsHud = load("res://scripts/ui/factorio/pins_hud.gd")
	MapSearch = load("res://scripts/ui/factorio/map_search.gd")
	var give_up := func() -> void:
		print("FAIL: timed out")
		quit(1)
	create_timer(120.0).timeout.connect(give_up)
	_run.call_deferred()


func _run() -> void:
	var nat := UiCore.get_instance()
	check(nat != null and ClassDB.class_exists(&"UiCoreNative"), "UiCoreNative class registered and instantiated")
	if nat == null:
		quit(1)
		return

	_test_bp_string(nat)
	_test_rich_text(nat)
	_test_info_text()
	_test_smooth_bar()
	await _test_pins_and_unproject(nat)
	_test_mod_owners()
	_test_pedia_and_recipe_ahead(nat)
	_test_planner_helpers(nat)
	_test_map_search(nat)
	_test_ui_skins(nat)
	_test_ui_sounds()
	_test_research_dag(nat)
	_test_ui_model(nat)

	print("ui_core_native_test: %d passed, %d failed" % [_passes, _fails])
	TestEnv.clean()
	quit(1 if _fails > 0 else 0)


func _test_bp_string(nat: RefCounted) -> void:
	var bp := {
		"blueprint": {
			"item": "blueprint",
			"label": "Test BP",
			"version": 562949953421312,
			"icons": [{"signal": {"name": "transport-belt"}, "index": 1}],
			"entities": [
				{"entity_number": 1, "name": "transport-belt", "position": {"x": 0.5, "y": 0.5}},
				{"entity_number": 2, "name": "inserter", "position": {"x": 1.5, "y": 0.5}},
			],
			"tiles": [{"name": "stone-path", "position": {"x": 0, "y": 0}}],
			"wires": [[1, 1, 2, 1]],
		}
	}
	var encoded := BpString.encode(bp)
	check(encoded.begins_with("0") and encoded.length() > 10, "bp_encode produces 0-prefixed exchange string")
	var decoded := BpString.decode(encoded)
	check(BpString.kind(decoded) == "blueprint" and BpString.label(decoded) == "Test BP", "bp_decode roundtrip matches kind and label")
	check(BpString.version_of(decoded) == 562949953421312, "bp version_of preserves 64-bit integer")
	var comps := BpString.components(decoded)
	check(comps.size() == 3, "bp_components counts entities and tiles")
	BpString.remove_component(decoded, "inserter", "entity")
	check((BpString.body(decoded)["entities"] as Array).size() == 1 and (BpString.body(decoded)["wires"] as Array).is_empty(),
		"bp_remove_component removes entity and dangling wires")
	var planner := {"upgrade_planner": {"item": "upgrade-planner", "settings": {"mappers": [{"from": {"name": "transport-belt"}, "to": {"name": "fast-transport-belt"}}]}}}
	check(BpString.upgrade(decoded, planner) == 1 and str(BpString.body(decoded)["entities"][0]["name"]) == "fast-transport-belt",
		"bp_upgrade maps entity names")
	var rare := {"blueprint": {"item": "blueprint", "entities": [{"entity_number": 1, "name": "inserter"},
		{"entity_number": 2, "name": "inserter", "quality": "rare"}]}}
	var by_quality := {"upgrade_planner": {"settings": {"mappers": [{"from": {"name": "inserter", "quality": "uncommon", "comparator": ">"},
		"to": {"name": "fast-inserter", "quality": "epic"}}]}}}
	var ents: Array = BpString.body(rare)["entities"]
	check(BpString.upgrade(rare, by_quality) == 1, "bp_upgrade takes only the quality a rule names")
	ents = BpString.body(rare)["entities"]
	check(str(ents[0]["name"]) == "inserter" and str(ents[1]["name"]) == "fast-inserter" and str(ents[1]["quality"]) == "epic",
		"and gives the rule's quality: %s" % [ents])

	# A soft line break pasted from Word is a vertical tab, which Godot writes as \v and nobody can read.
	var word := {"blueprint": {"item": "blueprint", "label": "Word", "description": "one\u000btwo \\v \\\\v"}}
	var back := BpString.decode(BpString.encode(word))
	check(BpString.description(back) == "one\u000btwo \\v \\\\v", "a vertical tab goes through an exchange string: " + str(back))

	# Invalid inputs / malformed UTF-8 / bad zlib / bad base64
	check(nat.bp_decode("").is_empty(), "bp_decode rejects empty string")
	check(nat.bp_decode("1eJw=").is_empty(), "bp_decode rejects non-0 version")
	check(nat.bp_decode("0!!!not_base64!!!").is_empty(), "bp_decode rejects invalid base64")
	check(nat.bp_decode("0AAAAAAAA").is_empty(), "bp_decode rejects non-zlib bytes")
	var bad_utf8 := PackedByteArray([0xFF, 0xFE, 0x80]).compress(FileAccess.COMPRESSION_DEFLATE)
	check(nat.bp_decode("0" + Marshalls.raw_to_base64(bad_utf8)).is_empty(), "bp_decode rejects invalid UTF-8 inside zlib")
	var non_bp := JSON.stringify({"foo": 1}).to_utf8_buffer().compress(FileAccess.COMPRESSION_DEFLATE)
	check(nat.bp_decode("0" + Marshalls.raw_to_base64(non_bp)).is_empty(), "bp_decode rejects JSON without blueprint kind")


func _test_rich_text(nat: RefCounted) -> void:
	var s := "[font=default-bold]Hi[/font] [color=255,0,128]X[/color][color=#00ff00]Y[/color][.color][img=fluid/water][item=iron-plate,quality=epic][gps=10,-20,vulcanus][train=5][bogus=1]"
	var toks: Array = RichText.parse(s)
	check(toks.size() == 10, "rich_parse token count (%d)" % toks.size())
	check(str(toks[0]["font"]) == "bold" and str(toks[0]["s"]) == "Hi", "rich_parse font tag")
	check(toks[2]["color"] == Color(1.0, 0.0, 128.0 / 255.0), "rich_parse 0-255 color")
	check(toks[3]["color"] == Color(0.0, 1.0, 0.0), "rich_parse hex color")
	check(str(toks[4]["s"]) == "[.color]", "rich_parse [.color] stays literal")
	check(toks[5]["kind"] == "fluid" and toks[5]["name"] == "water", "rich_parse img=fluid/water")
	check(toks[6]["quality"] == "epic", "rich_parse item quality")
	check(toks[7]["t"] == "gps" and toks[7]["at"] == Vector2(10, -20) and toks[7]["surface"] == "vulcanus", "rich_parse gps")
	check(toks[8]["t"] == "train" and int(toks[8]["id"]) == 5, "rich_parse train")
	check(str(toks[9]["s"]) == "[bogus=1]", "rich_parse leaves unknown tags literal")
	for tag: Array in [["[shortcut=give-copper-wire]", "shortcut", "give-copper-wire"], ["[tip=z-dropping]", "tip", "z-dropping"],
			["[space-age]", "space-age", "space-age"], ["[armor=Alice]", "armor", "Alice"], ["[special-item=0eNq/x+A==]", "special-item", "0eNq/x+A=="],
			["[space-platform=3]", "space-platform", "3"], ["[achievement=minions]", "achievement", "minions"], ["[img=item.iron-plate]", "item", "iron-plate"]]:
		var one: Array = RichText.parse("a" + str(tag[0]) + "b")
		check(one.size() == 3 and one[1]["t"] == "icon" and one[1]["kind"] == tag[1] and one[1]["name"] == tag[2], "rich_parse %s: %s" % [tag[0], one])
	var hover: Array = RichText.parse("[color=#00ff00][tooltip=Iron, hot,item-name.iron-plate][/color]")
	check(hover.size() == 1 and hover[0]["t"] == "text" and hover[0]["s"] == "Iron, hot" and hover[0].get("tip") == "item-name.iron-plate"
		and hover[0]["color"] == Color(0.0, 1.0, 0.0), "rich_parse tooltip: its text, split at the last comma, with the key: %s" % [hover])
	var before := Performance.get_monitor(Performance.MEMORY_STATIC)
	for i in 4096:
		nat.rich_parse("[tooltip=Iron,item-name.iron-plate]")
	var growth := Performance.get_monitor(Performance.MEMORY_STATIC) - before
	check(growth < 65536, "rich_parse keeps nothing of a tooltip: %d bytes more" % int(growth))
	check(RichText.has_tags("[tooltip=Iron,item-name.iron-plate]") and not RichText.parse("plain")[0].has("tip"), "a tooltip alone is a tag; plain text has no tip")
	check(RichText.plain("[tooltip=Iron,item-name.iron-plate] [special-item=0eNq]") == "Iron [Blueprint]", "rich_plain: a tooltip's text, a blueprint by its kind")
	for raw in ["[tooltip=Iron]", "[tooltip=,a.b]", "[shortcut]", "[tip=]"]:
		check(RichText.parse(raw).size() == 1 and RichText.parse(raw)[0]["s"] == raw, "rich_parse leaves %s as written" % raw)
	check(RichText.has_tags("[item=coal]") and not RichText.has_tags("plain [unknown]"), "rich_has_tags distinguishes known vs unknown")
	check(RichText.gps_of("gps:12.5,-3.5,gleba") == [Vector2(12.5, -3.5), "gleba"], "rich_gps_of parses meta")
	check(nat.rich_color_of("bad") == null, "rich_color_of returns null on invalid")


func _test_info_text() -> void:
	check(Info.num(3.0) == "3" and Info.num(3.50) == "3.5" and Info.num(1.234) == "1.23", "info_num trims decimals")
	check(Info.watts(150000.0) == "150 kW" and Info.joules(4e6) == "4 MJ", "info_si formats watts/joules")
	check(Info.seconds(45.0) == "45s" and Info.seconds(125.0) == "2m 5s" and Info.seconds(3720.0) == "1h 2m", "info_seconds")
	check(Info.amount_text(2.0) == "2 × " and Info.amount_text(1.0, [0.5, 1.0, 1.0]) == "50% × " and Info.amount_text(1.0, [1.0, 2.0, 5.0]) == "2-5 × ", "info_amount_text")
	var chest := {"stack": 50, "entity": {"type": "container", "hp": 100, "res": [["fire", 0, 90]]}}
	check(not Info.tooltip_health(chest["entity"]), "info_tooltip_health skips container")
	Info.tooltip_full = true
	check(Info.tooltip_health(chest["entity"]), "info_tooltip_health respects --recipe-tooltip=full")
	Info.tooltip_full = false
	check(Info.trigger_text(["craft-item", "iron-gear-wheel", 10], "") == "Craft 10 × Iron gear wheel", "info_trigger_text")
	check(Info.effect_line(["unlock-circuit-network", ""])[0] == "Unlocks circuit network.", "info_effect_line static modifier")


func _test_smooth_bar() -> void:
	SmoothBar.clock_ms = 10000
	SmoothBar.tick_now = 600
	var bar: RefCounted = SmoothBar.new(true, 1000, false)
	bar.report(0.2, 0.5, true)
	check(is_equal_approx(float(bar.value), 0.2), "smooth_bar initial report")
	SmoothBar.clock_ms = 1200
	SmoothBar.tick_now = 612
	var v: float = bar.advance(0.2)
	check(is_equal_approx(v, 0.3), "smooth_bar advances at given rate (%.3f)" % v)
	SmoothBar.clock_ms = 1500
	SmoothBar.tick_now = 630
	bar.report(0.9, 0.5, true) # jump > SNAP
	check(is_equal_approx(bar.value, 0.9), "smooth_bar snaps when gap > SNAP")
	bar.report(0.5, 0.5, false)
	check(is_equal_approx(bar.value, 0.5), "smooth_bar stops & sets value when not running")
	# A finished craft with no room for its product (measured in 2.1.28: full_output at 1): it stands there.
	bar.report(1.0, 0.5, false)
	check(is_equal_approx(bar.advance(0.016), 1.0) and is_equal_approx(bar.advance(0.5), 1.0),
		"smooth_bar: a craft finished and waiting stays full (%.3f)" % bar.value)
	bar.report(1.0, 0.5, true)
	check(float(bar.advance(0.016)) < 0.1, "smooth_bar: a running craft comes round to 0 (%.3f)" % bar.value)
	SmoothBar.clock_ms = -1
	SmoothBar.tick_now = -1


func _test_pins_and_unproject(nat: RefCounted) -> void:
	check(Pins.distance_text(42.4) == "42 m" and Pins.distance_text(1550.0) == "1.6 km", "pins_distance_text")
	var list := [
		{"i": 1, "at": Vector2(10.0, 20.0), "si": 1, "u": 0, "m": false, "h": 0.0, "lbl": "Base", "av": true, "pd": 16},
		{"i": 2, "at": Vector2(50.0, 60.0), "si": 1, "u": 77, "m": true, "h": 1.0, "lbl": "Car", "av": true, "pd": 16},
	]
	check(int(nat.pins_place_near(list, Vector2(10.4, 19.6), 1, 1.0).get("i", 0)) == 1, "pins_place_near finds close place")
	check(nat.pins_apply_pinp(list, [[77, 2560, -512, 2]], []) and false or list[1]["at"] == Vector2(10, -2), "pins_apply_pinp updates unit position")
	check(nat.pins_apply_pinp(list, [], [77]) and list.size() == 1, "pins_apply_pinp removes gone mover")
	check(PinsHud.edge_point(Rect2(0, 0, 1000, 500), Vector2(5000, 250), 50) == Vector2(950, 250), "pins_edge_point clamps east")

	# 3D->2D unprojection parity against real Camera3D
	var vp := SubViewport.new()
	vp.size = Vector2i(800, 600)
	var cam := Camera3D.new()
	vp.add_child(cam)
	root.add_child(vp)
	cam.position = Vector3(0, 20, 10)
	cam.look_at(Vector3.ZERO)
	await process_frame
	for pt in [Vector3.ZERO, Vector3(5, 0, -4), Vector3(-12, 2, 3), Vector3(0, 0, 200)]:
		var expect_behind := cam.is_position_behind(pt)
		var res: Array = nat.pins_unproject_3d(cam.global_transform, cam.get_camera_projection(), cam.near, Transform2D.IDENTITY, Vector2(800, 600), pt)
		check(bool(res[1]) == (not expect_behind), "pins_unproject_3d behind parity for %s" % str(pt))
		if not expect_behind:
			var expect_2d := cam.unproject_position(pt)
			check((res[0] as Vector2).distance_to(expect_2d) < 0.05, "pins_unproject_3d coords parity for %s (%s vs %s)" % [str(pt), str(res[0]), str(expect_2d)])
	# Pack HUD batch test with mismatched parallel array sizes (must clamp safely)
	var packed: Dictionary = nat.pins_pack_hud(
		list + [{"i": 9, "at": Vector2(1000, 0), "si": 1, "u": 0, "m": false, "h": 0.0, "lbl": "Far", "av": true, "pd": 16}],
		1, true, Vector2.ZERO,
		PackedVector2Array([Vector2(0, 0)]), PackedFloat64Array([0.0]),
		false, PackedVector2Array(), cam.global_transform, cam.get_camera_projection(), cam.near,
		Transform2D.IDENTITY, Vector2(800, 600), 1.0)
	check(bool(packed.get("drew", false)) and (packed["hits"] as Array).size() == 1, "pins_pack_hud clamps parallel arrays safely")
	vp.queue_free()
	await process_frame


func _test_mod_owners() -> void:
	ModOwners.set_rows([["base", ["space-age"], "entity", ["foundry"]]])
	ModOwners._titles = {"base": "Base mod", "space-age": "Space Age"}
	ModOwners.enabled_override = 1
	check(ModOwners.text("entity", "foundry") == "Base mod › Space Age", "mod_owners formats chain")
	ModOwners.enabled_override = -1
	ModOwners._titles = {}


func _test_pedia_and_recipe_ahead(nat: RefCounted) -> void:
	check(PediaCache.is_cacheable_kind("item") and not PediaCache.is_cacheable_kind("recipe") and not PediaCache.is_cacheable_kind("technology"),
		"pedia_is_cacheable_kind filters force kinds")
	var valid: Dictionary = nat.pedia_validate_payload({"v": 2, "fp": "abc", "groups": [], "index": [], "pages": {"item/a": {"found": true}, "recipe/b": {"found": true}}}, 2, "abc")
	check((valid["pages"] as Dictionary).has("item/a") and not (valid["pages"] as Dictionary).has("recipe/b"), "pedia_validate_payload strips uncacheable pages")
	var q: PackedStringArray = nat.recipe_ahead_queue(
		[{"name": "slow", "hand": false, "products": [["b", 1]]}, {"name": "fast", "hand": true, "products": [["a", 1], ["fluid-x", 10]]}],
		[{"kind": "item", "name": "a"}, {"kind": "item", "name": "b"}, {"kind": "fluid", "name": "fluid-x"}],
		{})
	check(Array(q) == ["a", "b"], "recipe_ahead_queue prioritizes hand recipes and filters fluids (%s)" % [q])


func _test_planner_helpers(nat: RefCounted) -> void:
	var parts: PackedStringArray = nat.planner_split_parts("abcdefghij", 4)
	check(Array(parts) == ["abcd", "efgh", "ij"], "planner_split_parts")
	check(nat.planner_join_parts({2: "ef", 1: "abcd", 3: "gh"}) == "abcdefgh", "planner_join_parts sorts keys")
	check(nat.planner_unlocked_qualities([["normal", 0, true], ["uncommon", 1, false], ["rare", 2, true]]) == ["normal", "rare"],
		"planner_unlocked_qualities")


func _test_map_search(nat: RefCounted) -> void:
	check(MapSearch.clean("  Iron Plate  ") == "iron plate", "map_search_clean")
	var edges: PackedVector2Array = MapSearch.cell_edges({Vector2i(0, 0): true, Vector2i(1, 0): true})
	check(edges.size() == 12, "map_search_cell_edges emits 6 outer segments = 12 verts (%d)" % edges.size())
	var msg := {
		"p": [["iron-gear-wheel", 0, 0, 2, [0, 0, 2]]],
		"res": [["iron-ore", 2560, 0, 500, [0, 1, 2]]],
		"st": [["[item=iron-plate] Drop", 5120, 2560]],
	}
	var found: Array = nat.map_search_unpack_found(msg, Callable(), Callable(), Callable())
	var built: Dictionary = nat.map_search_build(found, [{"position": Vector2(0.5, 0.5), "text": "Gears", "icon_name": "iron-gear-wheel"}],
		"gear", Vector2.ZERO, {}, Callable(), Callable())
	var results: Array = built["results"]
	check(results.size() == 3 and str(results[0]["kind"]) == "p" and str(results[0]["label"]) == "Gears",
		"map_search_build merges overlapping tag into production group")


func _test_ui_skins(nat: RefCounted) -> void:
	check(nat.ui_skin_resolve("auto", "cozy-cottage", "", "", {"cozy": true}) == "cozy", "ui_skin_resolve from look_id")
	check(nat.ui_skin_resolve("midnight", "cozy", "", "cell-shaded", {"midnight": true, "cell-shaded": true}) == "cell-shaded",
		"ui_skin_resolve CLI override")
	var cb: PackedByteArray = nat.ui_skin_checkbox_rgba8(16, 3, 2, Color(0.1, 0.2, 0.3, 1.0), Color(0.8, 0.8, 0.8, 1.0), true, Color(1, 1, 1, 1))
	check(cb.size() == 16 * 16 * 4, "ui_skin_checkbox_rgba8 byte size")
	check(cb[3] == 0, "ui_skin_checkbox_rgba8 outer corner transparent")
	var bev: PackedByteArray = nat.ui_skin_bevel_rgba8(10, 10, 1, Color.GRAY, Color.WHITE, Color.BLACK, Color.RED)
	check(bev.size() == 10 * 10 * 4 and bev[0] == 255 and bev[1] == 0, "ui_skin_bevel_rgba8 draws border")
	check(nat.ui_skin_rounded_rect_rgba8(0, 10, 2, 1, Color.WHITE, Color.BLACK).is_empty(), "ui_skin rejects invalid size")


func _test_ui_sounds() -> void:
	var lua := """
data:extend({
{
	type = "gui-style",
	name = "default",
	-- { unbalanced comment brace
	button = {
		type = "button_style",
		left_click_sound = {{ filename = "__core__/sound/gui-click.ogg", volume = 0.7 }},
		note = "-- keep inside string"
	},
	my_btn = {
		type = "button_style",
		parent = "button",
		left_click_sound = {}
	},
	dropdown = {
		type = "dropdown_style",
		opened_sound = "__core__/sound/gui-menu-small.wav"
	},
	slider_style = {
		type = "slider_style",
		button = {
			type = "button_style",
			left_click_sound = {{ filename = "__core__/sound/gui-slider.ogg", volume = 0.5 }}
		}
	}
}
})
"""
	var parsed := UiSounds.parse(lua)
	check(parsed.has("button") and parsed["button"]["click"]["path"] == "core/sound/gui-click.ogg" and is_equal_approx(float(parsed["button"]["click"]["volume"]), 0.7),
		"ui_sounds_parse_lua parses click table & volume")
	check(parsed.has("my_btn") and parsed["my_btn"]["parent"] == "button" and (parsed["my_btn"]["click"] as Dictionary).is_empty(),
		"ui_sounds_parse_lua preserves empty {} silence")
	check(parsed.has("dropdown") and parsed["dropdown"]["opened"]["path"] == "core/sound/gui-menu-small.wav",
		"ui_sounds_parse_lua parses opened_sound string")
	check(parsed.has("slider_style") and parsed["slider_style"]["click"]["path"] == "core/sound/gui-slider.ogg",
		"ui_sounds_parse_lua extracts nested button sub-style sound")


func _test_research_dag(nat: RefCounted) -> void:
	var techs := {
		"a": {"order": "b", "prerequisites": [], "state": 2, "trigger": "", "essential": true, "effects": []},
		"b": {"order": "a", "prerequisites": ["a"], "state": 1, "trigger": "", "essential": true, "effects": [["unlock-recipe", "fast-belt"]]},
		"trig": {"order": "c", "prerequisites": ["b"], "state": 0, "trigger": "craft-item", "essential": true, "effects": []},
		"after_trig": {"order": "d", "prerequisites": ["trig"], "state": 0, "trigger": "", "essential": false, "effects": []},
		"c": {"order": "e", "prerequisites": ["b"], "state": 0, "trigger": "", "essential": true, "effects": []},
	}
	var sorted: PackedStringArray = nat.research_sorted_techs(techs)
	check(Array(sorted) == ["b", "a", "trig", "after_trig", "c"], "research_sorted_techs sorts by order (%s)" % [sorted])
	var list_ord: PackedStringArray = nat.research_list_order(techs, sorted, true, "after_trig")
	check(Array(list_ord) == ["b", "trig", "after_trig", "c", "a"], "research_list_order essential+selected (%s)" % [list_ord])
	var missing: PackedStringArray = nat.research_missing_prerequisites(techs, "c", PackedStringArray())
	check(Array(missing) == ["b"], "research_missing_prerequisites")
	var blocked: Dictionary = nat.research_chain_blocked_map(techs)
	check(bool(blocked["after_trig"]) and not bool(blocked["c"]), "research_chain_blocked_map")
	check(nat.research_slot_state(techs, "c", true, false, PackedStringArray(), blocked) == 3, "research_slot_state conditional")
	check(nat.research_slot_state(techs, "after_trig", true, false, PackedStringArray(), blocked) == 0, "research_slot_state blocked by trigger")
	var layout: Dictionary = nat.research_build_tree_layout(techs, sorted, "b", false, Vector2(72, 100), Vector2(136, 200),
		Vector2(5, 25), Vector2(48, 40), Vector2(1300, 900), 1.0)
	check(not bool(layout["empty"]) and (layout["placed"] as Array).size() == 4 and (layout["lines"] as Array).size() == 3,
		"research_build_tree_layout builds DAG positions & routed lines")

	# Cycle safety check
	var cyc := {
		"x": {"order": "a", "prerequisites": ["y"], "state": 0, "trigger": "", "essential": true},
		"y": {"order": "b", "prerequisites": ["x"], "state": 0, "trigger": "", "essential": true},
	}
	var cyc_blk: Dictionary = nat.research_chain_blocked_map(cyc)
	check(cyc_blk.size() == 2, "research_chain_blocked_map survives cycles")


func _test_ui_model(nat: RefCounted) -> void:
	var prev := [{"item": "iron-plate", "count": 10}, {}]
	var prev_hl := PackedInt32Array([0, 0])
	var next: Array = nat.ui_slot_dicts([["iron-plate", 15, "uncommon"], ["copper-plate", 5]], 3)
	var diff: Dictionary = nat.ui_diff_slots(prev, prev_hl, next, true, 5000)
	check((diff["highlights"] as PackedInt32Array)[0] == 6000 and int((diff["counts"] as Dictionary)["copper-plate"]) == 5,
		"ui_diff_slots tracks highlights and sums counts")

	var spent_res: Array = nat.ui_spend_from_slots(
		[{"item": "transport-belt", "count": 2, "quality": "normal"}, {"item": "transport-belt", "count": 5, "quality": "normal"}],
		{"transport-belt": 3}, 1, "transport-belt", "normal")
	check(int(spent_res[1]) == 2 and int((spent_res[0] as Array)[1]["count"]) == 4,
		"ui_spend_from_slots depletes hand slot and refills to slot 2")

	var recipes := [
		{"name": "iron-gear-wheel", "hand": true, "server_craftable": -1, "energy": 0.5, "ingredients": [["iron-plate", 2]], "products": [["iron-gear-wheel", 1]], "craftable": -1},
		{"name": "transport-belt", "hand": true, "server_craftable": -1, "energy": 0.5, "ingredients": [["iron-plate", 1], ["iron-gear-wheel", 1]], "products": [["transport-belt", 2]], "craftable": -1},
	]
	nat.ui_update_craftable(recipes, {"iron-plate": 5, "iron-gear-wheel": 1})
	check(int(recipes[0]["craftable"]) == 2 and int(recipes[1]["craftable"]) == 1, "ui_update_craftable updates in place")
	var raw: Dictionary = nat.ui_total_raw("transport-belt", recipes, {}, 32)
	check(bool(raw["expanded"]) and is_equal_approx(float(raw["items"]["iron-plate"]), 3.0) and is_equal_approx(float(raw["time"]), 1.0),
		"ui_total_raw expands intermediates")
	var shorts: Dictionary = nat.ui_short_ingredients(recipes[1], recipes, {"iron-plate": 3}, 32)
	check(shorts.is_empty(), "ui_short_ingredients crafts intermediate from plates")

	var borders: PackedVector2Array = nat.ui_territory_borders([[0, 0, 1, 0]])
	check(borders.size() == 12, "ui_territory_borders emits 6 segments = 12 verts")
	check(nat.ui_patch_has({"o": [[10, 5, 3]]}, Vector2i(7, 10)) and not nat.ui_patch_has({"o": [[10, 5, 3]]}, Vector2i(8, 10)),
		"ui_patch_has run bounds")
	var robo: Dictionary = nat.ui_roboport_chunks(PackedInt32Array([16 * 256, 16 * 256, 25 * 256, 50 * 256]))
	check((robo["chunks"] as Dictionary).has(Vector2i(0, 0)), "ui_roboport_chunks covers center chunk")
