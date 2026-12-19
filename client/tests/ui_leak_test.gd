extends Node
## Normal-operation UI accumulation & teardown leak regression test:
## Repeatedly opens/closes FactorioUI machine screens, builds/frees tooltips, switches map surfaces,
## opens/closes CharacterWindow, and rebuilds Hud across 30 cycles, measuring Performance object/node/
## resource counters after frames settle to catch accumulating runtime leaks vs teardown leaks.
##   godot --headless --audio-driver Dummy --path client res://tests/ui_leak_test.tscn

const Hud := preload("res://scripts/ui/hud.gd")
const Kit := preload("res://scripts/ui/factorio/kit.gd")
const MapView := preload("res://scripts/ui/factorio/map_view.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")
const WorldMirror := preload("res://scripts/world/world.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const TestEnv := preload("res://tests/test_env.gd")
const Pins := preload("res://scripts/ui/factorio/pins.gd")
const BeltLods := preload("res://scripts/world/belt_lods.gd")
const ModelLods := preload("res://scripts/world/model_lods.gd")
const FarChunks := preload("res://scripts/world/far_chunks.gd")
const VehicleAnim := preload("res://scripts/world/vehicle_anim.gd")
const BeltLaneLayer := preload("res://scripts/world/belt_lanes.gd")
const Pollution := preload("res://scripts/world/pollution.gd")
const MapCache := preload("res://scripts/ui/factorio/map_cache.gd")
const UiModel := preload("res://scripts/ui/factorio/ui_model.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

const WARM_CYCLES := 5
const TOTAL_CYCLES := 30

var fails := 0


func check(ok: bool, what: String) -> void:
	print(("ok   " if ok else "FAIL ") + what)
	if not ok:
		fails += 1


func _ready() -> void:
	TestEnv.isolate("ui-leak-test")
	_run.call_deferred()


func _metrics() -> Dictionary:
	return {
		"obj": int(Performance.get_monitor(Performance.OBJECT_COUNT)),
		"node": int(Performance.get_monitor(Performance.OBJECT_NODE_COUNT)),
		"res": int(Performance.get_monitor(Performance.OBJECT_RESOURCE_COUNT)),
	}


func _settle(frames := 4) -> void:
	for _i in frames:
		await get_tree().process_frame


func _make_player() -> Node:
	var gs := GDScript.new()
	gs.source_code = "extends Node\nvar cursor_item := \"\"\nvar cursor_slot := 0\nvar cursor_tool := \"\"\nvar reselect_slot := 0\nvar _undo: Array = []\nvar _redo: Array = []\nfunc hold(i: String, slot := 0) -> void:\n\tcursor_item = i\n\tcursor_slot = slot\nfunc hold_tool(t: String) -> void:\n\tcursor_tool = t\n"
	gs.reload()
	return gs.new()


func _setup_hud(hud: Hud, player: Node, protos: ProtoDB) -> void:
	var ui := hud.ui
	ui.player = player
	ui.auto_sort = false
	ui.auto_sort_containers = false
	hud.screen.protos = protos
	var m := ui.model
	m.handle({"t": "slots", "l": {"main": [["iron-plate", 60], ["copper-plate", 40], ["transport-belt", 50], ["electronic-circuit", 10], 0, 0]}})
	m.handle({"t": "rdet", "part": 1, "parts": 1, "hc": ["crafting"], "l": [
		["iron-gear-wheel", 0.5, ["crafting"], "intermediate-products", "c", "intermediate-product", "a", "a",
			[["item", "iron-plate", 2]], [["item", "iron-gear-wheel", 1]]],
		["electronic-circuit", 0.5, ["crafting"], "intermediate-products", "c", "intermediate-product", "a", "b",
			[["item", "iron-plate", 1], ["item", "copper-cable", 3]], [["item", "electronic-circuit", 1]]],
	]})
	m.handle({"t": "techs", "part": 1, "parts": 1, "l": [
		["automation", "a", [], [["automation-science-pack", 1]], 10, 10.0, 1, ""]
	]})
	m.handle({"t": "rs", "cur": "automation", "pr": 250, "q": []})
	m.handle({"t": "surfs", "cur": 0, "l": [
		[0, "nauvis", "planet", "nauvis", 0],
		[1, "vulcanus", "planet", "vulcanus", 1],
	]})


func _run() -> void:
	Bridge.capture = []
	Bridge.bind_error = OK

	var protos := ProtoDB.new()
	protos.add_entities([
		[1, "assembling-machine-2", "assembling-machine", -1.5, -1.5, 1.5, 1.5, 1, 1, 1, 3, 3],
		[2, "lab", "lab", -1.5, -1.5, 1.5, 1.5, 1, 1, 1, 2, 0],
		[3, "steel-chest", "container", -0.5, -0.5, 0.5, 0.5, 1, 1, 1, 0, 0],
		[4, "decider-combinator", "decider-combinator", -0.5, -1.0, 0.5, 1.0, 1, 1, 1, 0, 0],
	])
	var player := _make_player()
	add_child(player)

	# 1. Long-lived HUD: repeatedly open/close machine screens, hover tooltips, inventory, map/surface switch.
	var hud := Hud.new()
	add_child(hud)
	await _settle(2)
	_setup_hud(hud, player, protos)
	await _settle(2)

	var warm_hud := {}
	var rec := WorldMirror.Rec.new()
	rec.unit = 101
	rec.key = 101
	rec.proto_id = 1
	rec.pos = Vector2(5.5, 5.5)

	for cycle in TOTAL_CYCLES:
		var ui := hud.ui
		# Open & close crafter screen
		hud.screen.request(101, {"t": "open", "u": 101, "p": 1, "x": 0, "y": 0})
		hud.screen.handle({"t": "gui", "u": 101, "p": 1, "kind": "crafter", "recipe": "electronic-circuit", "pr": 200,
			"inv": {"input": [["iron-plate", 5]], "output": [["electronic-circuit", 2]]},
			"slots": {"input": [["iron-plate", 5], 0], "output": [["electronic-circuit", 2]]},
			"rd": {"i": [["item", "iron-plate", 1], ["item", "copper-cable", 3]], "o": [["item", "electronic-circuit", 1]], "e": 0.5}})
		await get_tree().process_frame
		hud.screen.close()

		# Open & close lab screen
		hud.screen.request(102, {"t": "open", "u": 102, "p": 2, "x": 0, "y": 0})
		hud.screen.handle({"t": "gui", "u": 102, "p": 2, "kind": "lab",
			"inv": {"input": [["automation-science-pack", 3]]},
			"slots": {"input": [["automation-science-pack", 3], 0]},
			"li": ["automation-science-pack", "logistic-science-pack"]})
		await get_tree().process_frame
		hud.screen.close()

		# Open & close chest screen
		hud.screen.request(103, {"t": "open", "u": 103, "p": 3, "x": 0, "y": 0})
		hud.screen.handle({"t": "gui", "u": 103, "p": 3, "kind": "container",
			"inv": {"chest": [["iron-plate", 10]]}, "slots": {"chest": [["iron-plate", 10], 0, 0, 0]}, "bar": 4})
		await get_tree().process_frame
		hud.screen.close()

		# Open & close CharacterWindow + tabs
		ui.toggle_inventory()
		await get_tree().process_frame
		ui.close_all()

		# Hover tooltips & entity info
		var side_tip := ui.side_menu.button("production")._make_custom_tooltip("Production statistics (P)")
		if side_tip != null:
			side_tip.free()
		var r_tip := ui.research_hud._make_custom_tooltip("Technologies (T)")
		if r_tip != null:
			r_tip.free()
		var k_tip := Kit.tooltip("Iron plate", [["Crafted in:", "Smelting"]])
		k_tip.free()
		ui.entity_info.show_entity(rec, Vector2(100, 100), false, false)
		await get_tree().process_frame
		ui.entity_info.show_entity(null, Vector2.INF, false, false)

		# Map open + surface switch + close
		ui.open_map(true)
		ui.map_view.show_surface(1)
		await get_tree().process_frame
		ui.map_view.show_surface(0)
		await get_tree().process_frame
		ui.open_map(false)

		Bridge.capture.clear()
		if cycle == WARM_CYCLES - 1:
			await _settle(4)
			warm_hud = _metrics()

	await _settle(4)
	var end_hud := _metrics()
	print("HUD ops warm=%s end=%s" % [warm_hud, end_hud])
	check(end_hud["node"] <= warm_hud["node"] + 4,
		"UI operations across %d cycles do not leak nodes (warm=%d, end=%d)" % [TOTAL_CYCLES - WARM_CYCLES, warm_hud["node"], end_hud["node"]])
	check(end_hud["obj"] <= warm_hud["obj"] + 16,
		"UI operations across %d cycles do not leak objects (warm=%d, end=%d)" % [TOTAL_CYCLES - WARM_CYCLES, warm_hud["obj"], end_hud["obj"]])
	check(end_hud["res"] <= warm_hud["res"] + 4,
		"UI operations across %d cycles do not leak resources (warm=%d, end=%d)" % [TOTAL_CYCLES - WARM_CYCLES, warm_hud["res"], end_hud["res"]])

	hud.queue_free()
	await _settle(4)

	# 2. Repeated HUD teardown & rebuild cycles.
	var warm_rebuild := {}
	for cycle in 25:
		var h := Hud.new()
		add_child(h)
		await get_tree().process_frame
		_setup_hud(h, player, protos)
		h.ui.toggle_inventory()
		await get_tree().process_frame
		h.ui.open_map(true)
		await get_tree().process_frame
		h.ui.open_map(false)
		h.ui.close_all()
		h.queue_free()
		await _settle(3)
		Bridge.capture.clear()
		if cycle == 4:
			warm_rebuild = _metrics()

	await _settle(4)
	var end_rebuild := _metrics()
	print("HUD rebuilds warm=%s end=%s" % [warm_rebuild, end_rebuild])
	check(end_rebuild["node"] <= warm_rebuild["node"] + 4,
		"HUD rebuild across 20 cycles does not leak nodes (warm=%d, end=%d)" % [warm_rebuild["node"], end_rebuild["node"]])
	check(end_rebuild["obj"] <= warm_rebuild["obj"] + 16,
		"HUD rebuild across 20 cycles does not leak objects (warm=%d, end=%d)" % [warm_rebuild["obj"], end_rebuild["obj"]])
	check(end_rebuild["res"] <= warm_rebuild["res"] + 4,
		"HUD rebuild across 20 cycles does not leak resources (warm=%d, end=%d)" % [warm_rebuild["res"], end_rebuild["res"]])

	# 3. Standalone MapView creation & free without entering tree (regression check for hud_qol_test teardown leak).
	var before_mv := _metrics()
	for _i in 10:
		var mv := MapView.new()
		mv.size = Vector2(800.0, 600.0)
		mv.free()
	await _settle(2)
	var after_mv := _metrics()
	print("MapView standalone before=%s after=%s" % [before_mv, after_mv])
	check(after_mv["node"] <= before_mv["node"],
		"Standalone MapView.free() leaks 0 nodes (%d -> %d)" % [before_mv["node"], after_mv["node"]])
	check(after_mv["obj"] <= before_mv["obj"],
		"Standalone MapView.free() leaks 0 objects (%d -> %d)" % [before_mv["obj"], after_mv["obj"]])

	await _test_pins_lods_and_immutable_images()

	player.queue_free()
	await _settle(3)
	TestEnv.clean()
	print("FAILS: %d" % fails)
	get_tree().quit(1 if fails > 0 else 0)


func _test_pins_lods_and_immutable_images() -> void:
	# 1. Pins.close() disconnects Bridge.message_received (constant connection count across cycles).
	var conn_base: int = Bridge.message_received.get_connections().size()
	for _i in 10:
		var p := Pins.new()
		check(Bridge.message_received.get_connections().size() == conn_base + 1,
			"Pins._init() connects Bridge.message_received once")
		p.close()
	check(Bridge.message_received.get_connections().size() == conn_base,
		"Pins.close() keeps Bridge.message_received connection count constant (%d)" % conn_base)

	# 2. BeltLods / ModelLods / FarChunks / VehicleAnim forget_mesh()
	var m_test := BoxMesh.new()
	var m_si_flat := ArrayMesh.new()
	var m_si_mid := ArrayMesh.new()
	BeltLods._stand_ins[m_test] = m_si_flat
	BeltLods._mid_stand_ins[m_test] = m_si_mid
	BeltLods._ready[m_si_flat] = true
	BeltLods._ready[m_si_mid] = true
	BeltLods.forget_mesh(m_test)
	check(not BeltLods._stand_ins.has(m_test) and not BeltLods._mid_stand_ins.has(m_test)
		and not BeltLods._ready.has(m_si_flat) and not BeltLods._ready.has(m_si_mid),
		"BeltLods.forget_mesh() clears stand-ins and _ready entries")

	var m_proxy := ArrayMesh.new()
	ModelLods._proxies[m_test] = m_proxy
	ModelLods._ready[m_proxy] = true
	ModelLods._crown_proxies[m_proxy] = true
	ModelLods._view_only[m_test] = ArrayMesh.new()
	ModelLods._lod_copies[m_test] = ArrayMesh.new()
	ModelLods._levels[m_test] = []
	ModelLods._part_textured[m_test] = true
	ModelLods.forget_mesh(m_test)
	check(not ModelLods._proxies.has(m_test) and not ModelLods._ready.has(m_proxy)
		and not ModelLods._crown_proxies.has(m_proxy) and not ModelLods._view_only.has(m_test)
		and not ModelLods._lod_copies.has(m_test) and not ModelLods._levels.has(m_test)
		and not ModelLods._part_textured.has(m_test),
		"ModelLods.forget_mesh() clears proxies, view copies, levels, and ready entries")

	FarChunks._bakes[m_test] = {"ok": true}
	FarChunks._bakeable[m_test] = true
	FarChunks._low[m_test] = true
	FarChunks.forget_mesh(m_test)
	check(not FarChunks._bakes.has(m_test) and not FarChunks._bakeable.has(m_test) and not FarChunks._low.has(m_test),
		"FarChunks.forget_mesh() clears _bakes, _bakeable, and _low")

	VehicleAnim._cleat_cache[m_test] = ArrayMesh.new()
	VehicleAnim.forget_mesh(m_test)
	check(not VehicleAnim._cleat_cache.has(m_test), "VehicleAnim.forget_mesh() clears _cleat_cache")

	# 3. Immutable Image creation in MapCache.flush(), Pollution._write(), and BeltLanes._sync_far_mask().
	var ui_m := UiModel.new()
	var mc := MapCache.new(ui_m)
	var page: Array = mc.call("_page", Vector2i.ZERO)
	mc.set("_dirty", {Vector2i.ZERO: true})
	mc.flush()
	var mc_tex := page[1] as ImageTexture
	check(mc_tex != null, "MapCache.flush() creates ImageTexture")
	if mc_tex != null:
		var uploaded_before: Image = mc_tex.get_image()
		(page[0] as Image).set_pixel(0, 0, Color(1.0, 0.0, 1.0, 1.0))
		check(uploaded_before != page[0] and uploaded_before.get_pixel(0, 0) != Color(1.0, 0.0, 1.0, 1.0),
			"MapCache.flush() uploads immutable duplicate Image (post-flush mutation of page[0] does not leak)")

	if NativeLibrary.ensure() and ClassDB.class_exists(&"PollutionNative"):
		var pol := Pollution.new()
		pol.call("_write")
		var pol_tex := pol.get("_texture") as ImageTexture
		var pol_base := pol.get("_image") as Image
		check(pol_tex != null and pol.get("_upload_imgs") == null,
			"Pollution._write() creates texture without shared mutable _upload_imgs")
		if pol_tex != null and pol_base != null:
			pol_base.set_pixel(0, 0, Color(1.0, 0.25, 0.0, 1.0))
			var tex_img: Image = pol_tex.get_image()
			check(tex_img != pol_base and tex_img.get_pixel(0, 0) != Color(1.0, 0.25, 0.0, 1.0),
				"Pollution._write() uploads immutable duplicate Image")
		pol.free()

	if NativeLibrary.ensure() and ClassDB.class_exists(&"WiresNative"):
		var bl := BeltLaneLayer.new()
		add_child(bl)
		bl.covered = Vector3(0.0, 0.0, 16.0)
		bl.distance = 64
		bl.v2_far_yield = true
		var mask_buf := PackedByteArray()
		mask_buf.resize(1024)
		mask_buf[0] = 1
		bl.set("_packed_far", {Vector2i.ZERO: mask_buf})
		bl.set("_chunks", {Vector2i.ZERO: true})
		bl.set("_packed_dirty", true)
		bl.call("_sync_far_mask")
		var far_img1 := bl.get("_far_image") as Image
		var far_tex1 := bl.get("_far_texture") as ImageTexture
		bl.set("_packed_dirty", true)
		bl.call("_sync_far_mask")
		var far_img2 := bl.get("_far_image") as Image
		var far_tex2 := bl.get("_far_texture") as ImageTexture
		check(far_img1 != null and far_img2 != null and far_img1 != far_img2
			and far_tex1 != null and far_tex2 == far_tex1,
			"BeltLanes._sync_far_mask() allocates fresh immutable Image per upload instead of mutating _far_image")
		bl.queue_free()
		await _settle(2)
