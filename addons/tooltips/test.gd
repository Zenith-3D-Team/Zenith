extends SceneTree

const TestEnv := preload("res://tests/test_env.gd")
# Loaded once the autoloads exist: preloads would compile before them.
var EntityInfo: Script
var Kit: Script
var WorldMirror: Script
var ProtoDB: Script

var passes := 0
var fails := 0


func check(ok: bool, what: String) -> void:
	if ok:
		passes += 1
		print("PASS: ", what)
	else:
		fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	TestEnv.isolate("tooltips_test")
	EntityInfo = load("res://scripts/ui/factorio/entity_info.gd")
	Kit = load("res://scripts/ui/factorio/kit.gd")
	WorldMirror = load("res://scripts/world/world.gd")
	ProtoDB = load("res://scripts/world/protos.gd")
	var give_up := func() -> void:
		print("FAIL: timed out (a script error in _run?)")
		quit(1)
	create_timer(180.0).timeout.connect(give_up)
	_run.call_deferred()


var _world: Node


func _rec(unit: int, proto: int):
	var r = WorldMirror.Rec.new()
	r.key = unit
	r.unit = unit
	r.proto_id = proto
	r.fixed = Vector2i(unit * 256, 0)
	r.extra = {}
	_world.entities[unit] = r
	_world.working[unit] = 1
	return r


func _panel(model, player: Node):
	var info = EntityInfo.new()
	info.model = model
	info.player = player
	root.add_child(info)
	return info


## The first node in `info`'s lines whose label reads `text`.
func _label_node(info, text: String) -> Node:
	for l in info._lines.find_children("*", "Label", true, false):
		if (l as Label).text == text and not l.is_queued_for_deletion():
			return l
	return null


func _run() -> void:
	_world = WorldMirror.new()
	root.add_child(_world)
	_world.protos = ProtoDB.new()
	var stand := GDScript.new()
	stand.source_code = "extends Node\nvar world\nvar combat\nvar hovered\n"
	stand.reload()
	var player: Node = stand.new()
	player.world = _world
	root.add_child(player)
	Kit.icons_later = false
	_world.protos.add_entities([[4, "wooden-chest", "container", -0.35, -0.35, 0.35, 0.35, 110, 100, 90, 1, 1]])
	var host = load("res://scripts/addons/addon_host.gd").new()
	root.add_child(host)
	var loader = load("res://scripts/addons/addon_loader.gd")
	var folder: String = ProjectSettings.globalize_path(get_script().resource_path).get_base_dir().get_base_dir()
	var args := OS.get_cmdline_user_args()
	var found = loader.scan([[args[0] if not args.is_empty() and args[0].ends_with(".zip") else folder, "Zenith"]])
	var manifest: Dictionary = found.filter(func(m): return m.id == "tooltips").front()
	host.addons.append(manifest)
	check(host.start(manifest), "Tooltips loads %s" % manifest.get("error", ""))
	if manifest.has("node"):
		await _reference_machine(player, host, manifest)
		await _all_machines(player, host, manifest)
		await _cache_and_perf_checks(player, host, manifest)
	await process_frame
	print("Tooltips %d passed, %d failed" % [passes, fails])
	quit(int(fails > 0))


## Use deliberately scrambled inventory order, as returned by a live five-input machine.
func _reference_machine(player: Node, host, manifest) -> void:
	var model = load("res://scripts/ui/factorio/ui_model.gd").new()
	var owners = load("res://scripts/ui/factorio/mod_owners.gd")
	var before: Dictionary = owners.owners
	var enabled: int = owners.enabled_override
	owners.enabled_override = 1
	owners.set_rows([["base", ["space-age"], "entity", ["assembling-machine-3"]]])
	_world.protos.add_entities([[23, "assembling-machine-3", "assembling-machine", -1.4, -1.4, 1.4, 1.4, 160, 160, 160, 3, 3]])
	var rec = _rec(103, 23)
	var info = _panel(model, player)
	info.theme = Kit.theme()
	model.pedia_pages["entity/assembling-machine-3"] = {"found": true, "d": {"craft": 1.25, "hp": 400, "etype": "electric"}}
	info.show_entity(rec)
	var input := [["item", "processing-unit", 9000], ["item", "electric-engine-unit", 6000],
		["item", "low-density-structure", 4500], ["item", "speed-module", 15000], ["item", "efficiency-module", 15000]]
	var msg := {"t": "hinfo", "u": 103, "q": model._hinfo_q, "cs": 3750, "ms": 6667, "pr": 300,
		"reason": "item_ingredient_shortage", "st": "idle", "finished": 2, "last": "Player", "hp": 400, "maxhp": 400,
		"eff": {"sp": 2000, "co": 2800}, "rawq": -100, "pollution": 7600,
		"io": {"i": input, "o": [["item", "power-armor-mk2", 150]]},
		"inv": [["output", [["power-armor-mk2", 1]]], ["input", [["speed-module", 89], ["efficiency-module", 114],
			["processing-unit", 120], ["electric-engine-unit", 80], ["low-density-structure", 60]]]],
		"el": {"mx": 1437500, "mn": 12500, "e": 600, "b": 600}}
	msg.q = model._hinfo_q
	model.handle(msg)
	info.show_entity(rec)
	var fp = load("res://scripts/world/fluids_power.gd").new()
	fp.world = _world
	fp.input = player
	fp.model = model
	player.hovered = rec
	root.size = Vector2i(1920, 1080)
	root.add_child(fp)
	fp.set_process(false)
	fp._update_label()
	var cursor = fp._custom_cursor
	check(cursor != null and cursor.visible and cursor.craft.visible and cursor.craft._amounts.size() == 5
		and cursor.craft._stored[0].count.text == "1" and cursor.craft._amounts[0].count.text == "120"
		and cursor.craft._time.text == "6.7 s" and cursor.craft._percent.text == "30%", "five-input cursor and clock")
	var settings = manifest.object.settings
	settings.set_value("size_pct", 125, false)
	settings.set_value("output_counts", false, false)
	settings.set_value("progress", false, false)
	fp._update_label()
	cursor = fp._custom_cursor
	check(fp._tooltip_panel.scale.x == 1.25 and cursor.craft._stored[0].count.text == ""
		and not cursor.craft._progress.visible and cursor.craft._percent.visible, "live size, count and bar settings %s" % [[fp._tooltip_panel.scale, cursor.craft._stored[0].count.text, cursor.craft._progress.visible, cursor.craft._percent.visible, root.get_visible_rect().size]])
	root.size = Vector2i(220, 160)
	fp._update_label()
	var bounds := Rect2(fp._tooltip_panel.position, fp._tooltip_panel.size * fp._tooltip_panel.scale)
	check(Rect2(Vector2.ZERO, root.get_visible_rect().size).encloses(bounds), "small viewport clamps tooltip")
	root.size = Vector2i(1920, 1080)
	for frame in 5:
		await process_frame
	var lines := PackedStringArray()
	for label in info._lines.find_children("*", "Label", true, false):
		lines.append(label.text)
	var text := "".join(lines)
	check(info._title.text != "" and not info._icon.get_parent().visible and not info._pack_button.visible
		and text.contains("Item ingredient shortageCrafting speed: 3.75 (+200%)"), "machine title, status and effective speed")
	check(text.contains("Quality: 0% (-10%)Pollution: 7.6/mProducts finished: 2Contents:") and
		text.contains("Last user: PlayerHealth: 400/400Consumes electricityMax. consumption:1.43 MW (+280%) + 12.5 kWMin. consumption: 12.5 kWElectricity:"),
		"ordered machine details and separated drain: %s" % text)
	var rates = info._lines.find_child("RecipeRates0", true, false)
	var stock = info._lines.find_child("StoredItems0", true, false)
	var one_row: bool = rates != null and stock != null and rates.get_child_count() == 7 and stock.get_child_count() == 6
	check(info.size.y <= Kit.px(436) and absf(info._scroll.size.y - info._body.size.y) < 2,
		"the first layout fits the rows without blank space: %s" % info.size)
	check(one_row and info._body.get_combined_minimum_size().x <= Kit.px(248) and info._craft_bar == null,
		"five ingredients, arrow and output fit the side panel: %s" % info._body.get_combined_minimum_size())
	if one_row:
		var quantities: Array = []
		var speeds: Array = []
		for j in 6:
			var cell = stock.get_child(j)
			quantities.append(cell.count.text)
			speeds.append(rates.get_child(j if j < 5 else 6).count.text)
		check(quantities == ["120", "80", "60", "89", "114", "1"] and speeds == ["9", "6", "4.5", "15", "15", "0.15 /s"],
			"inventory follows recipe order and only output has /s: %s, %s" % [quantities, speeds])
	msg.inv[0][1][0][1] = 3
	msg.finished = 5
	msg.hp = 399
	msg.el.e = 300
	msg.reason = "working"
	msg.q = model._hinfo_q
	model.handle(msg)
	info.show_entity(rec)
	var bar = info._lines.find_child("Electricity", true, false)
	check(bar != null and bar.value == 500 and _label_node(info, "Working") != null and _label_node(info, " 399/400") != null
		and _label_node(info, " 5") != null and one_row and stock == info._lines.find_child("StoredItems0", true, false)
		and stock.get_child(5).count.text == "3", "new report updates counts, status, health and electricity in place")
	# Many inputs wrap with the arrow and product kept together. An unlabelled
	# fluid that only occurs as a product follows the solid output.
	msg.io.i = input + input
	msg.io.o.append(["fluid", "water", 1000])
	msg.fl = [{"fluid": "water", "amount": 25, "capacity": 100}]
	msg.q = model._hinfo_q
	model.handle(msg)
	info.show_entity(rec)
	var stored = info._lines.find_child("StoredItems0", true, false)
	check(info._body.get_combined_minimum_size().x <= Kit.px(248) and stored != null and stored.get_child_count() == 7
		and stored.get_child(5).count.text == "3" and stored.get_child(6).count.text == "25",
		"long recipes wrap and fluid products follow solid outputs")
	info.show_entity(_rec(104, 4))
	check(info._icon.get_parent().visible and info._lines.find_child("StoredItems0", true, false) == null,
		"leaving a machine restores the regular entity header")
	info.show_entity(rec)
	settings.set_value("last", false, false)
	info.show_entity(rec)
	check(_label_node(info, "Last user:") == null and not info._icon.get_parent().visible, "hide last user on stationary hover")
	model.hover_info = {"u": 103, "fseg": ["light-oil", 40, 40, 25]}
	fp._update_label()
	var fluid = fp._custom_cursor.fluids.get_child(0)
	check(fluid.count.text == "40/40", "compact fluid capacity without temperature")
	settings.set_value("capacity", false, false)
	settings.set_value("temperature", true, false)
	fp._update_label()
	fluid = fp._custom_cursor.fluids.get_child(0)
	check(fluid.count.text == "40 25\u00b0C", "custom fluid temperature and capacity")
	settings.set_value("fluids", false, false)
	fp._update_label()
	check(not fp._tooltip_panel.visible and not fp._label.visible, "disabling fluids in Tooltips hides cursor tooltip")
	settings.set_value("fluids", true, false)
	model.hover_info = {"u": 103}
	fp.heat[103] = 550
	fp._update_label()
	var heat_lbl: Node = fp._custom_cursor.fluids.get_child(0) if fp._custom_cursor.fluids.get_child_count() > 0 else null
	check(heat_lbl is Label and (heat_lbl as Label).text == "550\u00b0C", "heat-only hover shown by Tooltips when fluids enabled")
	fp.heat.erase(103)
	model.hover_info = {"u": 103, "fseg": ["light-oil", 40, 40, 25]}
	host.stop(manifest)
	fp._update_label()
	check(fp._custom_cursor == null and not fp._tooltip_panel.visible and not fp._label.visible and fp._tooltip_panel.scale == Vector2.ONE, "disabling Tooltips hides fluid cursor in base game")
	fp.queue_free()
	info.show_entity(rec)
	check(info._icon.get_parent().visible, "disabling restores stock header")
	info.queue_free()
	owners.owners = before
	owners.enabled_override = enabled


func _all_machines(player: Node, host, manifest) -> void:
	check(host.start(manifest), "Tooltips restarts for all-machines check")
	var model = load("res://scripts/ui/factorio/ui_model.gd").new()
	var info = _panel(model, player)
	info.theme = Kit.theme()
	var fp = load("res://scripts/world/fluids_power.gd").new()
	fp.world = _world
	fp.input = player
	fp.model = model
	root.size = Vector2i(1920, 1080)
	root.add_child(fp)
	fp.set_process(false)

	var settings = manifest.object.settings
	var addon_node = manifest.node
	for k in ["machines", "inputs", "input_counts", "output_counts", "speed", "progress", "time", "percent",
			"fluids", "capacity", "details", "status", "panel_speed", "rates", "quality", "pollution",
			"finished", "contents", "last", "health", "electricity"]:
		settings.set_value(k, true, false)
	settings.set_value("size_pct", 100, false)
	settings.set_value("buildings", true, false)
	check(addon_node.wants_hinfo("mining-drill") and addon_node.wants_hinfo("inserter") and addon_node.wants_hinfo("container") and not addon_node.wants_hinfo("transport-belt"),
		"wants_hinfo matches stationary machines and hinfo buildings while skipping local belts")
	settings.set_value("buildings", false, false)
	check(not addon_node.wants_hinfo("container"), "disabling options.buildings skips container hinfo")
	settings.set_value("buildings", true, false)

	var specs := [
		[30, "electric-mining-drill", "mining-drill", {"mine_speed": 0.5, "hp": 300, "etype": "electric"},
			{"cs": 500, "ms": 2000, "pr": 250, "ps": 500, "st": "working", "reason": "working", "io": {"i": [], "o": [["item", "iron-ore", 500]]}},
			"Mining speed: 0.5/s", "0.5/s", "2 s"],
		[31, "pumpjack", "mining-drill", {"mine_speed": 1.0, "hp": 200, "etype": "electric"},
			{"cs": 1000, "ms": 1000, "pr": 500, "ps": 1000, "st": "working", "reason": "working", "io": {"i": [], "o": [["fluid", "crude-oil", 15000]]},
				"fl": [{"fluid": "crude-oil", "amount": 80, "capacity": 100, "role": "output"}]},
			"Mining speed: 1.0/s", "15/s", "1 s"],
		[32, "lab", "lab", {"research": 1.0, "hp": 150, "etype": "electric"},
			{"cs": 1000, "ms": 10000, "pr": 400, "ps": 10, "st": "working", "reason": "working",
				"io": {"i": [["item", "automation-science-pack", 100]], "o": []},
				"inv": [["input", [["automation-science-pack", 4]]]]},
			"Research speed: 1", "", "10 s"],
		[33, "boiler", "boiler", {"hp": 200, "etype": "burner"},
			{"reason": "working", "st": "working", "bn": 500,
				"fl": [{"fluid": "water", "amount": 120, "capacity": 200, "role": "input"}, {"fluid": "steam", "amount": 90, "capacity": 200, "role": "output", "temperature": 165}],
				"inv": [["fuel", [["coal", 5]]]]},
			"Fuel left:", "165°C", "Fuel"],
		[34, "steam-engine", "generator", {"hp": 400, "power": 900000},
			{"reason": "working", "st": "working", "pw": {"out": 450000, "max": 900000},
				"fl": [{"fluid": "steam", "amount": 100, "capacity": 200, "role": "input", "temperature": 165}]},
			"Produces electricity", "450kW", "165°C"],
		[35, "nuclear-reactor", "reactor", {"hp": 500, "etype": "burner"},
			{"reason": "working", "st": "working", "bn": 400, "temp": [672, 1000],
				"inv": [["fuel", [["uranium-fuel-cell", 2]]], ["burnt", [["depleted-uranium-fuel-cell", 1]]]]},
			"Temperature: 672 / 1000 °C", "672°C", "Fuel"],
		[36, "solar-panel", "solar-panel", {"hp": 200, "power": 60000},
			{"reason": "working", "st": "working", "pw": {"out": 60000, "max": 60000}},
			"Produces electricity", "60kW", "Daylight"],
		[37, "accumulator", "accumulator", {"hp": 150},
			{"reason": "charging", "st": "working", "pw": {"e": 2500000, "b": 5000000, "out": 0}},
			"Charge: 2.5 MJ / 5 MJ", "2.5MJ", "Charging"],
		[38, "beacon", "beacon", {"hp": 200, "etype": "electric"},
			{"reason": "working", "st": "working", "de": 1500, "n": 4, "m": [["speed-module", 2]], "eff": {"sp": 400, "co": 1000},
				"el": {"e": 8000, "b": 8000, "mx": 480000, "mn": 0}},
			"Distribution effectivity: 150%", "4", "Working"],
		[39, "roboport", "roboport", {"hp": 500, "etype": "electric"},
			{"reason": "working", "st": "working", "ln": {"id": 1, "name": "Base", "log": [12, 20], "con": [5, 10], "ch": [2, 1]},
				"inv": [["robots", [["logistic-robot", 8]]], ["repair", [["repair-pack", 10]]]],
				"el": {"e": 50000, "b": 50000, "mx": 50000, "mn": 50000}},
			"Logistic network: Base", "8", "Base"],
		[40, "gun-turret", "ammo-turret", {"hp": 400, "range": 18, "tur": {"rate": 10, "cats": ["bullet"]}},
			{"reason": "working", "st": "working", "kills": 14, "inv": [["ammo", [["firearm-magazine", 12]]]]},
			"Kills: 14", "14", "12 ammo"],
		[41, "inserter", "inserter", {"hp": 150, "etype": "electric", "rot": 302.4},
			{"reason": "working", "st": "working", "held": ["iron-plate", 2], "el": {"e": 500, "b": 500, "mx": 13200, "mn": 400}},
			"Rotation speed: 302.4°/s", "", "Working"],
		[42, "offshore-pump", "offshore-pump", {"hp": 150},
			{"reason": "working", "st": "working", "cs": 1200000, "io": {"i": [], "o": [["fluid", "water", 1200000]]}},
			"Pumping speed: 1,200/s", "1.2k/s", "Working"],
	]

	var unit := 200
	for spec in specs:
		unit += 1
		var pid := int(spec[0])
		var pname := str(spec[1])
		var ptype := str(spec[2])
		var pedia: Dictionary = spec[3]
		pedia["type"] = ptype
		_world.protos.add_entities([[pid, pname, ptype, -1.0, -1.0, 1.0, 1.0, 120, 120, 120, 2, 2]])
		model.pedia_pages["entity/" + pname] = {"found": true, "d": pedia}
		var r = _rec(unit, pid)
		var msg := {"t": "hinfo", "u": unit}
		for k in spec[4]:
			msg[k] = spec[4][k]
		model._hinfo_q += 1
		msg["q"] = model._hinfo_q
		model.handle(msg)
		info.show_entity(r)
		var panel_lines := PackedStringArray()
		for lbl in info._lines.find_children("*", "Label", true, false):
			if not lbl.is_queued_for_deletion():
				panel_lines.append((lbl as Label).text)
		var panel_text := "".join(panel_lines)
		var want_panel := str(spec[5])
		check(not info._icon.get_parent().visible and panel_text.contains(want_panel),
			"%s side panel shows '%s': %s" % [pname, want_panel, panel_text])
		player.hovered = r
		fp._update_label()
		var cursor = fp._custom_cursor
		var left_txt: String = cursor.craft._stored[0].count.text if cursor != null and cursor.craft._stored.size() > 0 else ""
		var time_txt: String = cursor.craft._time.text if cursor != null and cursor.craft._time != null else ""
		var speed_txt: String = cursor.craft._speed.text if cursor != null and cursor.craft._speed != null else ""
		var want_left := str(spec[6])
		var want_time := str(spec[7])
		check(cursor != null and cursor.visible and cursor.craft.visible and left_txt == want_left and time_txt == want_time,
			"%s cursor shows left=%s (got %s), bar=%s (got %s), speed=%s" % [pname, want_left, left_txt, want_time, time_txt, speed_txt])

	# Wooden chest still falls back to stock header.
	info.show_entity(_rec(999, 4))
	check(info._icon.get_parent().visible, "wooden-chest keeps stock panel header")

	# Disabling options.machines hides machine cursor, disabling options.details restores stock panel.
	settings.set_value("machines", false, false)
	fp._update_label()
	check(not fp._tooltip_panel.visible, "disabling options.machines hides machine cursor")
	settings.set_value("details", false, false)
	info.show_entity(_rec(201, 30))
	check(info._icon.get_parent().visible, "disabling options.details restores stock panel for drill")

	# Transport belt tooltip is off by default; splitter remains on; enabling belts shows belt card.
	check(not bool(settings.value("belts")) and not bool(addon_node.options.get("belts", true)), "transport belt tooltip defaults to off")
	_world.protos.add_entities([
		[91, "express-transport-belt", "transport-belt", -0.5, -0.5, 0.5, 0.5, 220, 180, 60, 1, 1],
		[92, "splitter", "splitter", -1.0, -0.5, 1.0, 0.5, 220, 200, 60, 2, 1],
	])
	model.pedia_pages["entity/express-transport-belt"] = {"found": true, "d": {"belt": 45, "type": "transport-belt"}}
	model.pedia_pages["entity/splitter"] = {"found": true, "d": {"belt": 15, "type": "splitter"}}
	var belt_rec = _rec(981, 91)
	var splitter_rec = _rec(982, 92)
	player.hovered = belt_rec
	fp._update_label()
	check(not fp._tooltip_panel.visible, "transport-belt cursor tooltip is hidden when belts setting is off")
	player.hovered = splitter_rec
	fp._update_label()
	check(fp._tooltip_panel.visible and fp._custom_cursor != null and fp._custom_cursor.craft.visible,
		"splitter cursor tooltip stays visible with belts setting off")
	settings.set_value("belts", true, false)
	player.hovered = belt_rec
	fp._update_label()
	var belt_left: String = fp._custom_cursor.craft._stored[0].count.text if fp._custom_cursor != null and fp._custom_cursor.craft._stored.size() > 0 else ""
	var belt_bar: String = fp._custom_cursor.craft._time.text if fp._custom_cursor != null else ""
	check(fp._tooltip_panel.visible and fp._custom_cursor != null and fp._custom_cursor.craft.visible and belt_left == "45/s" and belt_bar == "Transport belt",
		"enabling belts shows transport-belt cursor card (left=%s, bar=%s)" % [belt_left, belt_bar])
	settings.set_value("belts", false, false)

	# Expanded building & Space Age cursor card checks (all 4 domains + single pooled scaffold).
	var craft_script = load("I:/Factorio 3D/addons/tooltips/craft_cursor.gd")
	var test_craft = craft_script.new()
	test_craft.options = {"inputs": true, "input_counts": true, "output_counts": true, "speed": true,
		"progress": true, "time": true, "percent": true, "capacity": true, "temperature": false}
	root.add_child(test_craft)
	var card_cases := [
		["rocket-silo", "rocket-silo", {"rk": {"p": 34, "n": 50, "s": "building_rocket"}, "cs": 1000, "io": {"i": [["item", "low-density-structure", 1]], "o": [["item", "rocket-part", 1]]}}, {}, {}, "34/50", "34 / 50"],
		["rocket-silo", "rocket-silo", {"rk": {"p": 50, "n": 50, "s": "rocket_ready", "a": 1, "w": 650000, "l": 1000000}, "inv": [["rocket", [["space-science-pack", 650]]]]}, {}, {}, "Auto", "Rocket ready"],
		["assembling-machine", "captive-biter-spawner", {"bn": 0, "hp": 180, "maxhp": 350, "inv": [["output", [["biter-egg", 3]]]]}, {"hp": 350}, {}, "3", "Starving"],
		["agricultural-tower", "agricultural-tower", {"ag": {"p": 12, "r": 4, "g": 650, "n": "yumako-tree"}, "inv": [["input", [["yumako-seed", 8]]], ["output", [["yumako", 20]]]]}, {}, {}, "4/12", "4/12 ready"],
		["asteroid-collector", "asteroid-collector", {"ac": {"u": 28, "c": 39, "a": 3, "f": ["metallic-asteroid-chunk"]}, "inv": [["output", [["metallic-asteroid-chunk", 16]]]]}, {}, {}, "28/39", "28 / 39"],
		["thruster", "thruster", {"fl": [{"fluid": "thruster-fuel", "amount": 800, "capacity": 1000}, {"fluid": "thruster-oxidizer", "amount": 400, "capacity": 1000}]}, {"th_min": [0.1, 10, 1.0], "th_max": [1.0, 120, 0.5]}, {}, "40%", "83% eff"],
		["resource", "iron-ore", {"ra": 4200}, {"mine": [["item", "iron-ore", 1]], "mtime": 1.0}, {}, "4.2k", "Iron ore"],
		["boiler", "heat-exchanger", {"temp": [410, 1000, 500], "fl": [{"fluid": "water", "amount": 100, "capacity": 200, "role": "input"}, {"fluid": "steam", "amount": 50, "capacity": 200, "role": "output", "temperature": 500}]}, {"energy": 10000000}, {}, "500°C", "410 / 500°C"],
		["fusion-reactor", "fusion-reactor", {"nb": 1000, "bn": 640, "fl": [{"fluid": "fluoroketone-cold", "amount": 80, "capacity": 100, "role": "input"}, {"fluid": "fusion-plasma", "amount": 50, "capacity": 100, "role": "output", "temperature": 2000000}], "inv": [["fuel", [["fusion-power-cell", 4]]]]}, {"energy": 100000000}, {}, "2M°C", "Fuel"],
		["fusion-generator", "fusion-generator", {"pw": {"out": 25000000, "max": 50000000}, "fl": [{"fluid": "fusion-plasma", "amount": 50, "capacity": 100, "role": "input", "temperature": 2000000}]}, {"power": 50000000}, {}, "25MW", "2M°C"],
		["heat-pipe", "heat-pipe", {"temp": [672, 1000]}, {}, {}, "672°C", "672 / 1000°C"],
		["heat-interface", "heat-interface", {"temp": [500, 1000], "hi": "at-least"}, {}, {}, "500°C", "500 / 1000°C"],
		["electric-pole", "substation", {"en": {"sat": 850, "dem": 17000000, "prod": 14450000, "cap": 20000000, "ae": 6000000, "ac": 10000000}}, {}, {}, "85%", "17MW / 20MW"],
		["electric-pole", "big-electric-pole", {"en": {"sat": 1000, "dem": 1400000000, "prod": 1400000000, "cap": 2100000000, "ae": 5000000000, "ac": 5000000000}}, {}, {}, "100%", "1.4GW / 2.1GW"],
		["roboport", "roboport", {"ln": {"id": 3, "log": [1450, 2000], "con": [600, 1200], "ch": [4, 2]}, "el": {"e": 80000000, "b": 100000000}}, {}, {}, "#3", "Charging"],
		["pipe", "pipe", {"pl": [340, 320], "ox": 1}, {}, {"fluid_rows": []}, "!", "Overextended 340/320"],
		["pump", "pump", {"cs": 1200000, "pflow": 400000, "pf": "heavy-oil"}, {}, {}, "400/s", "400/s / 1.2k/s"],
		["container", "iron-chest", {"slots": [12, 16, 32], "inv": [["chest", [["iron-plate", 500]]]]}, {"inv": 32}, {}, "500", "12/16 lim"],
		["logistic-container", "requester-chest", {"slots": [4, 48, 48], "ln": {"id": 2, "mode": "requester"}}, {}, {}, "#2", "4 / 48"],
		["linked-container", "linked-chest", {"lc_id": 7, "slots": [3, 16, 16]}, {}, {}, "#7", "3 / 16"],
		["cargo-bay", "cargo-bay", {"bay": "space-platform-hub", "slots": [18, 40, 40]}, {}, {}, "+20", "18 / 40"],
		["space-platform-hub", "space-platform-hub", {"plat": {"loc": "nauvis", "to": "vulcanus", "d": 420, "sp": 180}}, {}, {}, "", "Nauvis → Vulcanus"],
		["loader", "loader", {"lt": "i"}, {"belt": 15}, {}, "IN", "Input"],
		["transport-belt", "express-transport-belt", {}, {"belt": 45}, {"frozen": true}, "45/s", "Frozen"],
		["underground-belt", "fast-underground-belt", {"ug": [1, 4, 6]}, {"belt": 30}, {"extra": {"u": "i"}}, "IN", "Connected 4/6"],
		["splitter", "splitter", {}, {"belt": 15}, {"extra": {"spr": "lr", "ai": ["item", "iron-plate"]}}, "R", "Out R: Iron plate"],
		["train-stop", "train-stop", {"ts": {"c": 2, "lim": 2, "pri": 70}}, {}, {"extra": {"n": "Iron Drop"}}, "P:70", "Full"],
		["rail-chain-signal", "rail-chain-signal", {"sig": "half_open"}, {}, {}, "", "Partial"],
		["locomotive", "locomotive", {"bn": 500, "inv": [["fuel", [["coal", 10]]]]}, {}, {"train": {"dest": "Copper Mine", "speed": 1.0}}, "", "→ Copper Mine"],
		["artillery-wagon", "artillery-wagon", {"tur": {"auto": 1, "cap": 100}, "inv": [["ammo", [["artillery-shell", 60]]]]}, {}, {}, "60", "60 / 100"],
		["radar", "radar", {"rad": {"nr": 3, "sr": 14}, "pr": 400, "ms": 33300}, {}, {}, "7×7", "33.3 s"],
		["artillery-turret", "artillery-turret", {"kills": 25, "tur": {"auto": 0, "cap": 15}, "inv": [["ammo", [["artillery-shell", 10]]]]}, {"range": 224}, {}, "25", "Manual"],
		["wall", "stone-wall", {"hp": 210, "maxhp": 350}, {"hp": 350}, {}, "60%", "210 / 350"],
		["gate", "gate", {"hp": 350, "maxhp": 350}, {"hp": 350}, {"working": 2}, "OPEN", "Open"],
		["land-mine", "land-mine", {"mine": {"arm": 0, "left": 1200, "tot": 2000}}, {}, {}, "", "1.2 s"],
		["arithmetic-combinator", "arithmetic-combinator", {"cb": {"k": "a", "op": "*", "s1": "iron-plate", "c2": 2, "out": "copper-plate", "ov": 80}}, {}, {}, "*", "= 80"],
		["decider-combinator", "decider-combinator", {"cb": {"k": "d", "cn": 2, "c": {"s1": "iron-plate", "cmp": ">", "c": 10}, "o": "signal-green", "cp": 0, "act": 1}}, {}, {}, "×2", "Active"],
		["selector-combinator", "selector-combinator", {"cb": {"k": "s", "op": "select", "max": 1, "c1": 0}}, {}, {}, "↑", "Select"],
		["constant-combinator", "constant-combinator", {"cb": {"k": "c", "on": 1, "g": "Bus", "s": [["iron-plate", 100]]}}, {}, {}, "ON", "ON · Bus"],
		["lamp", "small-lamp", {"lp": {"ao": 1, "col": [255, 80, 40]}}, {}, {}, "ON", "On · Always"],
		["power-switch", "power-switch", {"sw": {"on": 0}}, {}, {}, "OFF", "OFF"],
		["display-panel", "display-panel", {"dp": {"text": "Main Bus", "icon": "iron-plate", "show": 1}}, {}, {}, "", "Always on"],
		["programmable-speaker", "programmable-speaker", {"spk": {"vol": 80, "mode": "global", "act": 1, "msg": "Low ammo"}}, {}, {}, "Glob", "Alert active"],
		["entity-ghost", "entity-ghost", {"ow": [["assembling-machine-3", 1]]}, {}, {"ghost_name": "assembling-machine-3", "have": 4}, "4", "On the way"],
	]
	for cc in card_cases:
		var m_info: Dictionary = cc[2]
		m_info["u"] = 900 + card_cases.find(cc)
		test_craft.present(m_info, "working", 1400, 0.0, str(cc[0]), str(cc[1]), cc[3], null, cc[4])
		var l_txt: String = test_craft._stored[0].count.text if test_craft._stored.size() > 0 else ""
		var b_txt: String = test_craft._time.text
		check(l_txt == str(cc[5]) and b_txt == str(cc[6]),
			"card %s: left=%s (want %s), bar=%s (want %s)" % [cc[1], l_txt, cc[5], b_txt, cc[6]])
	check(test_craft.craft_builds == 1, "expanded 44 building cards reuse 1 pooled scaffold (builds=%d)" % test_craft.craft_builds)
	# Verify electric pole shows % of total production (1.4GW / 2.1GW = 67%), not satisfaction 100%.
	test_craft.present({"u": 990, "en": {"sat": 1000, "dem": 1400000000, "prod": 1400000000, "cap": 2100000000, "ae": 5000000000, "ac": 5000000000}},
		"working", 1400, 0.0, "electric-pole", "big-electric-pole", {}, null, {})
	check(test_craft._percent.text == "67%" and test_craft._stored[0].count.text == "100%",
		"electric pole bar shows 67%% of total production while left badge keeps 100%% satisfaction (got %s / %s)" % [test_craft._percent.text, test_craft._stored[0].count.text])
	# Verify megabase roboport counts format compactly (1.4k/2k) without duplicating charging text.
	test_craft.present({"u": 991, "ln": {"id": 3, "log": [1450, 2000], "con": [600, 1200], "ch": [4, 2]}, "el": {"e": 80000000, "b": 100000000}},
		"working", 1400, 0.0, "roboport", "roboport", {}, null, {})
	check(test_craft._amounts.size() >= 2 and test_craft._amounts[0].count.text == "1.4k/2k" and test_craft._time.text == "Charging" and test_craft._speed.text == "4 (+2)",
		"megabase roboport formats compact bot counts and separates charging metric (%s | %s | %s)" % [
			test_craft._amounts[0].count.text if test_craft._amounts.size() > 0 else "",
			test_craft._time.text, test_craft._speed.text])
	test_craft.queue_free()

	host.stop(manifest)
	fp.queue_free()
	info.queue_free()


func _cache_and_perf_checks(player: Node, host, manifest) -> void:
	check(host.start(manifest), "Tooltips restarts for cache and perf checks")
	var stand := GDScript.new()
	stand.source_code = "extends Node\nvar world\nvar combat\nvar hovered\nvar hover_fast := false\nvar hover_running := false\n"
	stand.reload()
	var p: Node = stand.new()
	p.world = _world
	root.add_child(p)
	var model = load("res://scripts/ui/factorio/ui_model.gd").new()
	_world.protos.add_entities([[50, "assembling-machine-2", "assembling-machine", -1.4, -1.4, 1.4, 1.4, 160, 160, 160, 3, 3]])
	model.pedia_pages["entity/assembling-machine-2"] = {"found": true, "d": {"craft": 0.75, "hp": 350, "etype": "electric", "type": "assembling-machine"}}
	var fp = load("res://scripts/world/fluids_power.gd").new()
	fp.world = _world
	fp.input = p
	fp.model = model
	root.size = Vector2i(1920, 1080)
	root.add_child(fp)
	fp.set_process(false)
	var settings = manifest.object.settings
	for k in ["machines", "inputs", "input_counts", "output_counts", "speed", "progress", "time", "percent", "fluids"]:
		settings.set_value(k, true, false)
	settings.set_value("size_pct", 100, false)
	var r103 = _rec(501, 50)
	r103.extra = {"ai": ["recipe", "iron-gear-wheel"]}
	var r105 = _rec(502, 50)
	r105.extra = {"ai": ["recipe", "copper-cable"]}
	var h103 := {"t": "hinfo", "u": 501, "cs": 750, "ms": 667, "pr": 200, "ps": 1500, "st": "working", "reason": "working",
		"io": {"i": [["item", "iron-plate", 3000]], "o": [["item", "iron-gear-wheel", 1500]]},
		"inv": [["input", [["iron-plate", 8]]], ["output", [["iron-gear-wheel", 3]]]]}
	var h105 := {"t": "hinfo", "u": 502, "cs": 750, "ms": 667, "pr": 400, "ps": 1500, "st": "working", "reason": "working",
		"io": {"i": [["item", "copper-plate", 1500]], "o": [["item", "copper-cable", 3000]]},
		"inv": [["input", [["copper-plate", 4]]], ["output", [["copper-cable", 10]]]]}

	# 1. Cache hit: hover 501, reply; hover 502, reply; re-hover 501 -> instant hit, 0 new requests.
	p.hovered = r103
	fp._update_label()
	h103["q"] = model._hinfo_q
	model.handle(h103)
	fp._update_label()
	p.hovered = r105
	fp._update_label()
	h105["q"] = model._hinfo_q
	model.handle(h105)
	fp._update_label()
	var sent_before: int = model.hinfo_requests_sent
	var hits_before: int = model.hinfo_cache_hits
	p.hovered = r103
	fp._update_label()
	check(int(model.hover_info.get("u", 0)) == 501 and model.hinfo_cache_hits > hits_before and model.hinfo_requests_sent == sent_before,
		"re-hovering assembler 501 hits cache immediately with 0 new requests (hits=%d->%d sent=%d->%d)"
		% [hits_before, model.hinfo_cache_hits, sent_before, model.hinfo_requests_sent])

	# 2. Running motion gate & fast motion gate in fluids_power.
	model._hinfo_pending = false
	model._hinfo_sent_msec = -100000
	model._hinfo_burst_times.clear()
	fp._cursor_rebuilt_msec = Time.get_ticks_msec()
	var sent_run0: int = model.hinfo_requests_sent
	p.hover_running = true
	for i in 15:
		var rr = _rec(600 + i, 50)
		p.hovered = rr
		fp._update_label()
	var sent_run_delta: int = model.hinfo_requests_sent - sent_run0
	check(sent_run_delta <= 2, "running sweep across 15 assemblers throttles hinfo requests (%d sent)" % sent_run_delta)
	p.hover_running = false
	p.hover_fast = true
	var sent_fast0: int = model.hinfo_requests_sent
	p.hovered = _rec(650, 50)
	fp._update_label()
	check(model.hinfo_requests_sent == sent_fast0 and not fp._tooltip_panel.visible,
		"fast motion skips new hinfo send and hides cursor tooltip")
	p.hover_fast = false

	# 3. UPS governor backoff extends cache freshness beyond 1 s and burst-paces stationary sweeps.
	var bridge: Node = root.get_node("Bridge")
	var prev_rate: int = int(bridge.get("update_rate"))
	bridge.set("update_rate", 2)
	model._hinfo_cache[501]["at"] = Time.get_ticks_msec() - 1500
	var sent_ups0: int = model.hinfo_requests_sent
	p.hovered = r103
	fp._update_label()
	check(model.hinfo_requests_sent == sent_ups0 and int(model.hover_info.get("u", 0)) == 501,
		"UPS backoff keeps cached assembler fresh past 1 s without sending hinfo")
	model._hinfo_burst_times.clear()
	model._hinfo_sent_msec = -100000
	var sent_burst0: int = model.hinfo_requests_sent
	p.hover_running = false
	for i in 8:
		model._hinfo_pending = false
		p.hovered = _rec(680 + i, 50)
		fp._update_label()
	var sent_burst_delta: int = model.hinfo_requests_sent - sent_burst0
	check(sent_burst_delta <= 3,
		"UPS pressure burst-paces rapid stationary switches across 8 uncached assemblers (%d sent)" % sent_burst_delta)
	bridge.set("update_rate", prev_rate)

	# 3b. Stale-while-revalidate: switching from 502 to stale-cached 501 shows 501 immediately AND sends refresh.
	model._hinfo_unit = 502
	model._hinfo_msec = Time.get_ticks_msec()
	model._hinfo_pending = false
	model._hinfo_sent_msec = -100000
	model.hover_info = h105
	model._hinfo_cache[501]["at"] = Time.get_ticks_msec() - 1500
	var sent_swr0: int = model.hinfo_requests_sent
	p.hovered = r103
	fp._update_label()
	check(int(model.hover_info.get("u", 0)) == 501 and model.hinfo_requests_sent == sent_swr0 + 1,
		"stale-while-revalidate serves cached 501 immediately and sends background refresh")

	# 4. Cache invalidation on extra change and explicit invalidate_hover_info().
	model._hinfo_pending = false
	model._hinfo_sent_msec = -100000
	model._hinfo_burst_times.clear()
	r103.extra = {"ai": ["recipe", "electronic-circuit"]}
	var sent_inv0: int = model.hinfo_requests_sent
	p.hovered = r103
	fp._update_label()
	check(model.hinfo_requests_sent == sent_inv0 + 1, "changing rec.extra invalidates cached hinfo and re-requests")
	h103["q"] = model._hinfo_q
	model.handle(h103)
	model.invalidate_hover_info(501)
	model._hinfo_pending = false
	model._hinfo_sent_msec = -100000
	var sent_inv1: int = model.hinfo_requests_sent
	fp._update_label()
	check(model.hinfo_requests_sent == sent_inv1 + 1, "invalidate_hover_info(unit) forces fresh hinfo request")

	# 5. Pooled CraftCursor zero-rebuild check across 20 varied machine payloads.
	var cursor = fp._custom_cursor
	var samples := [
		{"u": 701, "cs": 750, "ms": 500, "pr": 100, "ps": 2000, "io": {"i": [["item", "iron-plate", 4000]], "o": [["item", "iron-gear-wheel", 2000]]}, "inv": [["input", [["iron-plate", 5]]], ["output", [["iron-gear-wheel", 2]]]]},
		{"u": 702, "cs": 3750, "ms": 6667, "pr": 300, "ps": 150, "io": {"i": [["item", "processing-unit", 9000], ["item", "electric-engine-unit", 6000], ["item", "low-density-structure", 4500], ["item", "speed-module", 15000], ["item", "efficiency-module", 15000]], "o": [["item", "power-armor-mk2", 150]]}, "inv": [["input", [["processing-unit", 12]]], ["output", [["power-armor-mk2", 1]]]]},
		{"u": 703, "cs": 1000, "ms": 1000, "pr": 500, "ps": 1000, "io": {"i": [], "o": [["fluid", "crude-oil", 15000]]}, "fl": [{"fluid": "crude-oil", "amount": 80, "capacity": 100, "role": "output"}]},
		{"u": 704, "reason": "working", "st": "working", "bn": 500, "fl": [{"fluid": "water", "amount": 120, "capacity": 200, "role": "input"}, {"fluid": "steam", "amount": 90, "capacity": 200, "role": "output"}], "inv": [["fuel", [["coal", 5]]]]},
	]
	cursor.craft.present(samples[0], "working", 1800, 0.016, "assembling-machine", "assembling-machine-2", {})
	var builds_before: int = cursor.craft.craft_builds
	var switch_us: Array[int] = []
	for i in 20:
		var t0 := Time.get_ticks_usec()
		var s: Dictionary = samples[i % samples.size()]
		var kind := "assembling-machine" if i % 4 < 2 else ("mining-drill" if i % 4 == 2 else "boiler")
		cursor.craft.present(s, "working", 1800, 0.016, kind, "assembling-machine-2", {})
		switch_us.append(Time.get_ticks_usec() - t0)
	switch_us.sort()
	var mid_ms: float = switch_us[switch_us.size() / 2] / 1000.0
	print("CraftCursor 20-switch median: %.3f ms (max %.3f ms), scaffold builds: %d" % [mid_ms, switch_us[-1] / 1000.0, cursor.craft.craft_builds])
	check(cursor.craft.craft_builds == builds_before and builds_before >= 1,
		"CraftCursor keeps single scaffold across 20 varied machine switches (builds=%d)" % cursor.craft.craft_builds)

	# 6. --hover-cache=off fallback sends a new request on re-hover.
	var prev_cache: bool = model.hover_cache
	model.hover_cache = false
	model._hinfo_pending = false
	model._hinfo_sent_msec = -100000
	model._hinfo_unit = 502
	model.hover_info = h105
	var sent_off0: int = model.hinfo_requests_sent
	p.hovered = r103
	fp._update_label()
	check(model.hinfo_requests_sent == sent_off0 + 1, "hover_cache=false sends fresh hinfo on re-hover")
	model.hover_cache = prev_cache

	# 7. Dropped hinfo retry (never stuck for full fresh_ms when no answer) + late-reply adoption.
	model._hinfo_unit = 810
	model._hinfo_msec = Time.get_ticks_msec() - 400
	model._hinfo_pending = false
	model.hover_info = {}
	model._hinfo_cache.erase(810)
	var sent_retry0: int = model.hinfo_requests_sent
	model.ask_hover_info_ex(810, 50, Vector2i(0, 0), false, 0)
	check(model.hinfo_requests_sent == sent_retry0 + 1, "missing hinfo answer retries after HINFO_RETRY_MSEC")
	var late_q: int = model._hinfo_q - 1
	model._hinfo_q += 2
	model.handle({"t": "hinfo", "q": late_q, "u": 810, "cs": 1250})
	check(int(model.hover_info.get("u", 0)) == 810 and int(model.hover_info.get("cs", 0)) == 1250,
		"late hinfo reply for active _hinfo_unit is adopted when no answer is shown yet")

	# 8. Mover/train hover via _selected_entity() when input.hovered is null.
	_world.protos.add_entities([[88, "locomotive", "locomotive", -1.0, -3.0, 1.0, 3.0, 200, 60, 60, 2, 6]])
	var loco_rec = _rec(888, 88)
	var mover_stand := GDScript.new()
	mover_stand.source_code = "extends Node\nvar world\nvar combat\nvar hovered = null\nvar sel = null\nvar hover_fast := false\nvar hover_running := false\nfunc _selected_entity():\n\treturn hovered if hovered != null else sel\n"
	mover_stand.reload()
	var mp: Node = mover_stand.new()
	mp.world = _world
	mp.sel = loco_rec
	root.add_child(mp)
	var prev_in = fp.input
	fp.input = mp
	model.trains = {1: {"state": "on_the_path", "dest": "Iron Outpost", "speed": 0.5}}
	model.train_of_unit = {888: 1}
	fp._update_label()
	check(fp._custom_cursor != null and fp._custom_cursor.visible and fp._custom_cursor.craft.visible
		and fp._custom_cursor.craft._time.text == "→ Iron Outpost",
		"hovering a locomotive via _selected_entity() shows train cursor card immediately (%s)" % (
			fp._custom_cursor.craft._time.text if fp._custom_cursor != null else "null"))
	fp.input = prev_in
	mp.queue_free()

	host.stop(manifest)
	fp.queue_free()
	p.queue_free()
