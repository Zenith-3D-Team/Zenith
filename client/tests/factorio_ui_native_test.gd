extends SceneTree
## Unit & parity checks for FactorioUiNative across all 10 HUD, preview, slot, and panel modules.
##
##   godot --headless --audio-driver Dummy --path client --log-file <abs> -s res://tests/factorio_ui_native_test.gd

const TestEnv := preload("res://tests/test_env.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const Slot := preload("res://scripts/ui/factorio/slot.gd")
const Kit := preload("res://scripts/ui/factorio/kit.gd")

var _passes := 0
var _fails := 0


func check(ok: bool, what: String) -> void:
	if ok:
		_passes += 1
	else:
		_fails += 1
		print("FAIL: ", what)


func _approx(a: float, b: float, eps := 1e-4) -> bool:
	return absf(a - b) <= eps


func _initialize() -> void:
	TestEnv.isolate("factorio_ui_native_test")
	var give_up := func() -> void:
		print("FAIL: timed out")
		quit(1)
	create_timer(120.0).timeout.connect(give_up)
	_run.call_deferred()


func _run() -> void:
	NativeLibrary.ensure()
	check(ClassDB.class_exists(&"FactorioUiNative"), "FactorioUiNative class registered")
	var nat: RefCounted = ClassDB.instantiate(&"FactorioUiNative") if ClassDB.class_exists(&"FactorioUiNative") else null
	check(nat != null, "FactorioUiNative instantiated")
	if nat == null:
		quit(1)
		return

	_test_slot(nat)
	_test_hud(nat)
	_test_space_map(nat)
	_test_trains(nat)
	_test_stats(nat)
	_test_prod(nat)
	_test_preview_anim_turret(nat)
	await _test_preview_camera(nat)
	_test_factorio_ui(nat)

	print("factorio_ui_native_test: %d passed, %d failed" % [_passes, _fails])
	quit(0 if _fails == 0 else 1)


func _test_slot(nat: RefCounted) -> void:
	var c0: Color = nat.slot_freshness_color(0.0)
	var c5: Color = nat.slot_freshness_color(0.5)
	var c1: Color = nat.slot_freshness_color(1.0)
	check(c0.is_equal_approx(Color(0.9, 0.2, 0.15)), "slot freshness 0.0 red")
	check(c5.is_equal_approx(Color(1.0, 0.85, 0.2)), "slot freshness 0.5 yellow")
	check(c1.is_equal_approx(Color(0.35, 0.85, 0.3)), "slot freshness 1.0 green")
	check(Slot.freshness_color(0.25).is_equal_approx(nat.slot_freshness_color(0.25)), "slot.gd freshness_color parity")

	check(nat.slot_quality_color("rare", Color.GRAY).is_equal_approx(Color(0.25, 0.58, 1.0)), "slot quality rare color")
	check(nat.slot_quality_color("normal", Color.GRAY).is_equal_approx(Color.GRAY), "slot quality fallback")

	var lines: Array = Slot.extra_lines({"quality": "epic", "freshness": 0.75})
	check(lines.size() == 2, "slot extra_lines count")
	check(str((lines[0] as Array)[0]) == "Quality: Epic", "slot extra_lines quality")
	check(str((lines[1] as Array)[0]) == "Freshness: 75%", "slot extra_lines freshness")

	check(Slot.hand_left_of(["main", 1, 10], {"count": 25}) == 15, "slot hand_left_of partial")
	check(Slot.hand_left_of(["main", 1, 0], {"count": 25}) == -1, "slot hand_left_of whole")

	var pie: PackedVector2Array = Slot.pie_points(Rect2(0, 0, 40, 40), 0.5)
	check(pie.size() >= 5 and pie[0].is_equal_approx(Vector2(20, 20)), "slot pie_points 0.5")

	var draws1: Array = nat.slot_record_icon_draws([[1, "iron-plate"]], Rect2(0, 0, 32, 32))
	check(draws1.size() == 1 and str((draws1[0] as Dictionary)["name"]) == "iron-plate", "slot record icon single")
	var draws4: Array = nat.slot_record_icon_draws([[1, "a"], [2, "b"], [3, "c"], [4, "d"], [5, "e"]], Rect2(0, 0, 32, 32))
	check(draws4.size() == 4, "slot record icons capped at 4")

	var extra: Dictionary = nat.slot_parse_extra({"quality": "rare", "freshness": 0.5, "durability": 0.9, "icons": [[1, "x"]]})
	check(str(extra["quality"]) == "rare" and _approx(float(extra["freshness"]), 0.5) and (extra["icons"] as Array).size() == 1, "slot parse_extra")


func _test_hud(nat: RefCounted) -> void:
	var hs: Dictionary = nat.hud_health_state(100, 250, -1.0)
	check(bool(hs["visible"]) and int(hs["max_value"]) == 250 and str(hs["tooltip"]) == "Health: 100 / 250" and bool(hs["update_color"]), "hud health state hurt")
	var hs_full: Dictionary = nat.hud_health_state(250, 250, 1.0)
	check(not bool(hs_full["visible"]) and not bool(hs_full["update_color"]), "hud health state full")

	var ss: Dictionary = nat.hud_shield_state(40, 100)
	check(bool(ss["visible"]) and int(ss["max_value"]) == 100 and str(ss["tooltip"]) == "Shield: 40 / 100", "hud shield state")
	var es: Dictionary = nat.hud_energy_state(50.0, 200.0)
	check(bool(es["visible"]) and str(es["tooltip"]) == "Energy: 25%", "hud energy state")

	check(str(nat.hud_short_key("Ctrl+Comma")) == "Ctrl+,", "hud short key Ctrl+Comma")
	check(str(nat.hud_short_key("Kp Add")) == "Numpad +", "hud short key Kp Add")
	check(str(nat.hud_short_label("Free camera (extra)")) == "free camera", "hud short label lowercases non-acronym")
	check(str(nat.hud_short_label("UI scale (big)")) == "UI scale", "hud short label keeps acronym")

	check(bool(nat.hud_in_a_row(PackedStringArray(["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"]))), "hud in_a_row 1-0")
	check(not bool(nat.hud_in_a_row(PackedStringArray(["1", "Q"]))), "hud in_a_row false")
	check(str(nat.hud_range_text("Shift+1", "Shift+0")) == "Shift+1-0", "hud range_text shared modifier")

	var sections := [
		["", [{"a": ["toggle_help"], "w": "hide [help]"}]],
		["Move", [{"a": ["move_up", "move_down"], "j": "", "w": "walk"}, {"a": ["qb1", "qb2"], "r": true, "w": "bar"}]]
	]
	var akeys := {"toggle_help": "F1", "move_up": "W", "move_down": "S", "qb1": "1", "qb2": "2"}
	var fmt: Dictionary = nat.hud_format_help(sections, akeys, "82c8ff", "ffe6c0")
	check(str(fmt["text"]).contains("F1: hide [help]") and str(fmt["text"]).contains("WS: walk"), "hud help plain text")
	check(str(fmt["full_bbcode"]).contains("hide [lb]help]") and not str(fmt["scroll_bbcode"]).is_empty(), "hud help bbcode")
	check(str(fmt["scroll_bbcode"]).contains("Wheel here"), "hud help scroll hint")
	check((fmt["actions"] as Array).size() == 5, "hud help actions")


func _test_space_map(nat: RefCounted) -> void:
	var locs := [
		{"name": "nauvis", "position": Vector2(0, 0), "type": "planet", "magnitude": 1.0, "unlocked": true},
		{"name": "vulcanus", "position": Vector2(15, 0), "type": "planet", "magnitude": 1.2, "unlocked": true},
	]
	var conns := [{"from": "nauvis", "to": "vulcanus", "length": 15000, "danger": 0.2}]
	var fit: Dictionary = nat.space_fit_view(locs, Vector2(1280, 720), 1.0, 3.2)
	check(bool(fit["valid"]) and float(fit["view_scale"]) > 0.0, "space_fit_view valid")
	var vs: float = float(fit["view_scale"])
	var vc: Vector2 = fit["view_center"] as Vector2
	var scr: Vector2 = nat.space_to_screen(Vector2(15, 0), Vector2(1280, 720), vc, vs)
	var back: Vector2 = nat.space_to_map(scr, Vector2(1280, 720), vc, vs)
	check(back.distance_to(Vector2(15, 0)) < 0.01, "space_to_screen / space_to_map roundtrip")

	check(str(nat.space_km(15000)) == "15 000" and str(nat.space_km(-1234)) == "-1 234", "space km formatting")
	check(str(nat.space_danger_text(0.1)) == "Low" and str(nat.space_danger_text(0.3)) == "Medium" and str(nat.space_danger_text(0.8)) == "High", "space danger_text")

	var ends: PackedVector2Array = nat.space_route_ends(locs[0], locs[1], Vector2(1280, 720), vc, vs, 1.0, 3.2)
	check(ends.size() == 2, "space_route_ends")
	var segs: PackedVector2Array = nat.space_dashed_segments(Vector2.ZERO, Vector2(50, 0), 8.0, 6.0)
	check(segs.size() >= 6 and segs.size() % 2 == 0, "space_dashed_segments pairs")

	var plats := {
		1: {"loc": "nauvis", "n": "P1"},
		2: {"loc": "nauvis", "n": "P2"},
		3: {"from": "nauvis", "to": "vulcanus", "d": 500, "n": "P3"},
	}
	var spots: Array = nat.space_platform_spots(plats, locs, Vector2(1280, 720), vc, vs, 1.0, 3.2)
	check(spots.size() == 2, "space_platform_spots stacked + moving")
	var picked_planet: Dictionary = nat.space_pick(nat.space_to_screen(Vector2.ZERO, Vector2(1280, 720), vc, vs),
		spots, locs, conns, 0, Vector2(1280, 720), vc, vs, 1.0, 3.2)
	check(str(picked_planet.get("planet", "")) == "nauvis", "space_pick planet")
	var spot0_pos: Vector2 = (spots[0] as Array)[0] as Vector2
	var picked_plat: Dictionary = nat.space_pick(spot0_pos, spots, locs, conns, 0, Vector2(1280, 720), vc, vs, 1.0, 3.2)
	check(picked_plat.has("platform"), "space_pick platform")

	var z: Dictionary = nat.space_zoom_at(Vector2(640, 360), 1.5, Vector2(1280, 720), vc, vs)
	check(_approx(float(z["view_scale"]), clampf(vs * 1.5, 0.5, 400.0)), "space_zoom_at scale")


func _test_trains(nat: RefCounted) -> void:
	var t1 := {"si": 1, "stop": "Iron", "group": "G1", "state": "on_the_path", "dist": 42, "manual": false, "route_n": 2, "route": ["Mine", "Iron"]}
	var t2 := {"si": 1, "stop": "", "group": "", "state": "manual_control", "manual": true, "route_n": 0, "route": []}
	var t3 := {"si": 2, "stop": "Copper", "group": "G2", "state": "wait_station", "manual": false, "route_n": 0, "route": []}
	check(str(nat.trains_route_text(t1, "Manual mode", "[Empty]", " → ")) == "Mine → Iron", "trains route_text arrow")
	check(str(nat.trains_route_text(t2, "Manual mode", "[Empty]", " → ")) == "Manual mode", "trains route_text manual")
	check(str(nat.trains_route_text(t3, "Manual mode", "[Empty]", " → ")) == "[Empty]", "trains route_text empty")
	check(str(nat.trains_state_text(t1, true, false, "34,181,255")).contains("Heading to Iron [42m]"), "trains state_text")
	check(str(nat.trains_state_text(t1, true, true, "34,181,255")).contains("[color=34,181,255][42m][/color]"), "trains state_text rich dist")

	var filtered: Array = nat.trains_filter([t1, t2, t3], 1, "mine", true, true)
	check(filtered.size() == 1 and str((filtered[0] as Dictionary)["stop"]) == "Iron", "trains_filter by route and si")
	var grouped: Array = nat.trains_group_entries([t1, t2], "Trains", true, "", [], "Manual mode", "[Empty]", " → ", Callable())
	check(grouped.size() == 2 and str((grouped[1] as Array)[0]) == "Manual mode", "trains_group_entries manual last")
	var st_res: Dictionary = nat.trains_station_entries([t1], [{"name": "Iron", "si": 1, "stops": 3}, {"name": "Far", "si": 2, "stops": 1}], 1, "", Callable())
	check((st_res["entries"] as Array).size() == 1 and int(((st_res["entries"] as Array)[0] as Array)[1]) == 3, "trains_station_entries")


func _test_stats(nat: RefCounted) -> void:
	check(nat.stats_axis_span(60) == [60.0, "s"], "stats axis_span 60s")
	check(nat.stats_axis_span(3600) == [60.0, "m"], "stats axis_span 1h")
	check(nat.stats_axis_span(36000) == [10.0, "h"], "stats axis_span 10h")
	check(str(nat.stats_short_value(1500.0, "")) == "1.5k", "stats short_value count")
	check(str(nat.stats_short_value(60000.0, "W")) == "1 kW", "stats short_value watts")

	var layout: Dictionary = nat.stats_graph_layout(Rect2(0, 0, 400, 200), [["iron", [10.0, 20.0, 40.0]]], {"iron": Color.RED}, "", 5, 1.0)
	check(_approx(float(layout["top"]), 40.0) and (layout["polylines"] as Array).size() == 1, "stats_graph_layout")

	var rows := [["copper", 10.0, 5.0, 100.0, 50.0], ["iron", 30.0, 20.0, 80.0, 60.0]]
	var sorted: Array = nat.stats_sorted_rows(rows, 0, false)
	check(str((sorted[0] as Array)[0]) == "iron", "stats_sorted_rows busiest first")
	var busiest: PackedStringArray = nat.stats_busiest(rows, false, 10)
	check(busiest.size() == 2 and busiest[0] == "iron", "stats_busiest")
	var summary: Dictionary = nat.stats_electric_summary([], rows, [["acc", 0, 5000.0]])
	check(str(summary["acc_text"]).contains("5 kJ"), "stats_electric_summary fallback")
	check(str(nat.stats_value_text(2400.0, 0, "item", false)) == "2.4k/m", "stats_value_text rate")
	var total: String = str(nat.stats_value_text(5.0e9, 0, "fluid", true))
	check(total == "5000M", "stats_value_text: a total past 32 bits (%s)" % total)


func _test_prod(nat: RefCounted) -> void:
	check(str(nat.prod_format_num(2.500)) == "2.5" and str(nat.prod_format_num(3.0)) == "3", "prod_format_num")
	check(str(nat.prod_weight_text(500.0)) == "500 g", "prod_weight_text g")
	check(str(nat.prod_weight_text(2500.0)) == "2.5 kg", "prod_weight_text kg")
	check(str(nat.prod_weight_text(1500000.0)) == "1.5 ton", "prod_weight_text ton")
	check(_approx(float(nat.prod_have_amount([], [["water", 40.0], ["water", 15.0]], "fluid", "water")), 55.0), "prod_have_amount fluid")
	check(int(nat.prod_slot_of(true, [{}, {"item": "iron-plate", "count": 4}], "iron-plate")) == 2, "prod_slot_of match")
	check(int(nat.prod_slot_of(true, [{}, {"item": "copper-plate", "count": 4}], "iron-plate")) == 1, "prod_slot_of empty fallback")

	var cam_fit: Dictionary = nat.prod_fit_preview_camera(AABB(Vector3(-1, 0, -1), Vector3(2, 2, 2)), Vector2(400, 180), Vector2(2, 2), 180, 32.0)
	check(float(cam_fit["cam_size"]) > 0.0 and float(cam_fit["cam_far"]) > 10.0, "prod_fit_preview_camera")
	var tower := PackedVector3Array([Vector3(0, 0, 0), Vector3(1, 0, 0), Vector3(0, 2, 0), Vector3(1, 3, 0), Vector3(0, 3, 0), Vector3(1, 2, 0)])
	check(nat.prod_triangles_above(tower, PackedInt32Array([0, 1, 2, 2, 5, 3, 1, 4, 3]), 1.0) == PackedInt32Array([2, 5, 3])
		and nat.prod_triangles_above(tower, PackedInt32Array(), 1.0) == PackedInt32Array([3, 4, 5]), "prod_triangles_above keeps what is wholly above")

	var sorted: Dictionary = nat.prod_sort_recipes(["r2", "r1"], [["g1", "a", "s2", "02"], ["g1", "a", "s1", "01"]])
	var srows: Array = sorted["rows"] as Array
	check(str((srows[0] as Array)[0]) == "r1", "prod_sort_recipes order")
	var filtered: Array = nat.prod_filter_recipes(srows, "", "g1", 1, 10, Callable())
	check(filtered.size() == 11 and str(filtered[0]) == "r1" and str(filtered[1]) == "" and str(filtered[10]) == "r2", "prod_filter_recipes subgroup padding")


func _test_preview_anim_turret(nat: RefCounted) -> void:
	var sig: Dictionary = nat.anim_signal_step(0.0, 1.5, 1.0, PackedInt32Array([1, 2, 4]), 1, true)
	check(int(sig["state"]) == 2 and bool(sig["changed"]), "anim_signal_step")
	var arm: Dictionary = nat.anim_arm_step(0.0, 0.0, 0.5, 60.0, 0.5, 1.0, true, 0.0, 0.25, 0.0, 0.0, 0.0, 0.01, 6.0, false)
	check(_approx(float(arm["clock"]), 30.0) and bool(arm["moving"]) and bool(arm["moving_changed"]), "anim_arm_step")

	check(_approx(float(nat.turret_orientation(Vector3(1.0, 0.0, 0.0))), 0.25), "turret_orientation east = 0.25")
	var rep: Dictionary = nat.turret_step_report(0.0, 0.1, 1.0, 6.0, 0.035, 6.0, Transform3D.IDENTITY, Vector3(0, 0, -5), false, true, 0.0, 0.1, 6.0, 0.0)
	check(bool(rep["send_ts"]) and int(rep["shots"]) == 1, "turret_step_report aimed shot")
	var flyers: Array = [[1, "rocket", Vector2(0, 0), Vector2(1, 0), 0.5, 0.1]]
	var fres: Dictionary = nat.turret_step_flyers(flyers, 0, 2.0 / 60.0)
	check(int(fres["tick"]) == 2 and (fres["ended"] as Array).size() == 3, "turret_step_flyers reaches target")


func _test_preview_camera(nat: RefCounted) -> void:
	var vp := SubViewport.new()
	vp.size = Vector2i(320, 240)
	var cam := Camera3D.new()
	cam.fov = 30.0
	vp.add_child(cam)
	root.add_child(vp)
	await process_frame

	var box := AABB(Vector3(-0.5, 0.0, -0.5), Vector3(1.0, 1.5, 1.0))
	var frame: Dictionary = nat.preview_frame_math(box, 30.0, Vector2(320, 240), 40.0, 40.0, Vector2.ZERO, 0.9, 1.0, 0.9, 16, false, 0.0, 3.0, Transform3D.IDENTITY)
	cam.transform = frame["cam_transform"] as Transform3D
	cam.near = float(frame["cam_near"])
	cam.far = float(frame["cam_far"])
	var holder_pos: Vector3 = frame["holder_pos"] as Vector3
	var nat_rect: Rect2 = nat.preview_box_on_screen(box, Transform3D.IDENTITY, holder_pos, 0.3, cam.global_transform, 30.0, Vector2(320, 240))
	var turn := Transform3D(Basis(Vector3.UP, 0.3), Vector3.ZERO) * Transform3D(Basis.IDENTITY, holder_pos)
	var gd_rect := Rect2()
	for i in 8:
		var at := cam.unproject_position(turn * box.get_endpoint(i))
		gd_rect = Rect2(at, Vector2.ZERO) if i == 0 else gd_rect.expand(at)
	check(nat_rect.position.distance_to(gd_rect.position) < 0.05 and nat_rect.size.distance_to(gd_rect.size) < 0.05, "preview_box_on_screen parity with Camera3D.unproject_position")
	vp.queue_free()

	var p2: Vector2 = nat.preview_pan_delta(Vector2(10, -5), Vector2.ZERO, 240.0, 5.0, 1.0, 30.0)
	check(p2.x < 0.0 and p2.y < 0.0, "preview_pan_delta")
	var orb: Dictionary = nat.preview_orbit_step(Vector2(10, 200), 40.0, 0.4, 5.0, 85.0)
	check(_approx(float(orb["tilt"]), 85.0), "preview_orbit_step clamps tilt")
	check(_approx(float(nat.preview_zoom_step(1.0, 10.0, 0.35, 3.0)), 3.0), "preview_zoom_step clamps max")


func _test_factorio_ui(nat: RefCounted) -> void:
	var counts: Dictionary = nat.ui_slot_counts([{"item": "iron-plate", "count": 10}, {"item": "iron-plate", "count": 5, "quality": "rare"}])
	check(int(counts["iron-plate\tnormal"]) == 10 and int(counts["iron-plate\trare"]) == 5, "ui_slot_counts")
	check(bool(nat.ui_has_gap([{}, {"item": "x", "count": 1}], "main", {}, [])), "ui_has_gap true")
	check(not bool(nat.ui_has_gap([{}, {"item": "x", "count": 1}], "main", {1: "x"}, [])), "ui_has_gap ignores filtered slot")

	var needs := PackedVector2Array([Vector2(80, 160), Vector2(120, 120), Vector2(160, 80)])
	var fit: Dictionary = nat.ui_fit_shortcuts(Rect2(0, 0, 200, 180), needs, 8, 44.0)
	check(int(fit["cols"]) >= 2 and float(fit["scale"]) > 0.1, "ui_fit_shortcuts")

	var bot: Dictionary = nat.ui_layout_bottom(Vector2(1920, 1080), Vector2(200, 100), Vector2(400, 88), 200.0, 8.0)
	check((bot["quickbar_pos"] as Vector2).is_equal_approx(Vector2(760, 992)), "ui_layout_bottom")

	var sp: Dictionary = nat.ui_spread_even(10, [["main", 1]], [10], ["main", 5], "main", 2, true)
	check(not bool(sp["skip"]) and (sp["moves"] as Array).size() == 1 and int(sp["rest"]) == 0, "ui_spread_even splits evenly")

	var picked: Array = nat.ui_group_picked([["coal", 2, 256, 512], ["coal", 3, 512, 512], ["stone", 1, 0, 0]])
	check(picked.size() == 2 and int((picked[0] as Array)[1]) == 5 and (picked[0] as Array)[2].is_equal_approx(Vector3(1.0, 0.25, 2.0)), "ui_group_picked")
