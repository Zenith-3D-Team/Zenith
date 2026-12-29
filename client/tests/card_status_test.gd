extends SceneTree
## Headless check of the card's state line and temperature (entity_info.gd, `--entity-status`): the words and the lamp
## come from the bridge's `reason`, as in the machine's window; what the game gives no state (a gate) has no line; a
## heat pipe asks for its answer and shows its temperature. With `-- --entity-status=old` it fails.
##
##   godot --headless --audio-driver Dummy --path client --log-file <abs> -s res://tests/card_status_test.gd

const TestWatchdog := preload("res://tests/test_watchdog.gd")
const TestEnv := preload("res://tests/test_env.gd")
# Loaded once the autoloads exist: preloads would compile before them.
var EntityInfo: Script
var MachineScreen: Script
var ProductionPanels: Script
var GuiAssets: Script
var WorldMirror: Script
var ProtoDB: Script

var passes := 0
var fails := 0
var _world: Node


class HoverModel:
	var hover_info := {}
	var map_patch := {}
	var asked: Array = []

	func pedia_data(_kind: String, name: String) -> Dictionary:
		return {"hp": 100, "etype": "electric"} if name == "inserter" else {"hp": 100}

	func ask_hover_info(unit: int, _proto: int, _fixed: Vector2i) -> void:
		asked.append(unit)

	func count_of(_item: String) -> int:
		return 0


func check(ok: bool, what: String) -> void:
	if ok:
		passes += 1
		print("PASS: ", what)
	else:
		fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	TestWatchdog.watch(self)
	TestEnv.isolate("card_status_test")
	EntityInfo = load("res://scripts/ui/factorio/entity_info.gd")
	MachineScreen = load("res://scripts/ui/factorio/machine_screen.gd")
	ProductionPanels = load("res://scripts/ui/factorio/production_panels.gd")
	GuiAssets = load("res://scripts/ui/factorio/gui_assets.gd")
	WorldMirror = load("res://scripts/world/world.gd")
	ProtoDB = load("res://scripts/world/protos.gd")
	_run.call_deferred()


func _rec(unit: int, proto: int, working: int):
	var r = WorldMirror.Rec.new()
	r.key = unit
	r.unit = unit
	r.proto_id = proto
	r.fixed = Vector2i(unit * 256, 0)
	r.extra = {}
	_world.entities[unit] = r
	if working >= 0:
		_world.working[unit] = working
	return r


## The card's state line: its words, or "" when it has none.
func _state(info) -> String:
	return info._status.text if info._status.get_parent().visible else ""


func _lines(info) -> String:
	var out := PackedStringArray()
	for l in info._lines.find_children("*", "Label", true, false):
		if not l.is_queued_for_deletion():
			out.append((l as Label).text)
	return " ".join(out).replace("  ", " ")


func _run() -> void:
	_world = WorldMirror.new()
	root.add_child(_world)
	_world.protos = ProtoDB.new()
	var stand := GDScript.new()
	stand.source_code = "extends Node\nvar world\nvar combat\n"
	stand.reload()
	var player: Node = stand.new()
	player.world = _world
	root.add_child(player)
	var rows: Array = []
	var kinds := [["assembling-machine-2", "assembling-machine"], ["accumulator", "accumulator"], ["small-lamp", "lamp"],
		["rail-signal", "rail-signal"], ["gate", "gate"], ["gun-turret", "ammo-turret"], ["requester-chest", "logistic-container"],
		["steel-chest", "container"], ["heat-pipe", "heat-pipe"], ["nuclear-reactor", "reactor"], ["inserter", "inserter"],
		["cargo-bay", "cargo-bay"], ["cargo-wagon", "cargo-wagon"], ["locomotive", "locomotive"]]
	for i in kinds.size():
		rows.append([i + 1, kinds[i][0], kinds[i][1], -0.5, -0.5, 0.5, 0.5, 130, 130, 130, 1, 1])
	_world.protos.add_entities(rows)
	var model := HoverModel.new()
	var info = EntityInfo.new()
	info.model = model
	info.player = player
	root.add_child(info)
	await process_frame
	# [prototype, `st`, the game's status, the words, the lamp]
	var cases := [[1, 0, "full_output", "Output full", "red"], [1, 1, "working", "Working", "green"],
		[1, 0, "item_ingredient_shortage", "Item ingredient shortage", "red"], [1, 0, "frozen", "Frozen", "red"],
		[1, 0, "marked_for_deconstruction", "Marked for deconstruction", "red"], [1, 1, "low_power", "Low power", "yellow"],
		[2, 0, "fully_charged", "Fully charged", "green"], [2, 2, "discharging", "Discharging", "green"],
		[3, 0, "turned_off_during_daytime", "Turned off during daytime", "yellow"], [3, 0, "no_power", "No power", "red"],
		[4, 3, "working", "Working", "green"], [4, 1, "not_connected_to_rail", "Not connected to rail", "red"],
		[5, 0, "", "", ""], [5, 2, "", "", ""], [6, -1, "no_ammo", "No ammo", "red"], [6, -1, "working", "Working", "green"],
		[7, -1, "out_of_logistic_network", "Out of logistic network", "red"], [7, -1, "normal", "", ""], [8, -1, "normal", "", ""],
		[13, -1, "normal", "", ""], [14, -1, "normal", "", ""], [14, -1, "no_fuel", "No fuel", "red"], [12, -1, "normal", "", ""], [12, -1, "not_connected_to_hub_or_pad", "Not connected to hub or landing pad", "yellow"],
		[11, -1, "waiting_for_source_items", "Waiting for source items", "yellow"]]
	var wrong: Array = []
	var unasked: Array = []
	for i in cases.size():
		var c: Array = cases[i]
		var r = _rec(100 + i, int(c[0]), int(c[1]))
		model.hover_info = {"u": r.unit, "at": 1000 + i, "hp": 100, "maxhp": 100}
		if c[2] != "":
			model.hover_info["reason"] = c[2]
		if c[2] == "marked_for_deconstruction":
			r.extra = {"d": 1}
		info.show_entity(r)
		if _state(info) != c[3]:
			wrong.append([kinds[int(c[0]) - 1][0], c[2], _state(info)])
		elif c[3] != "" and info._dot.texture != GuiAssets.status_dot(c[4]):
			wrong.append([kinds[int(c[0]) - 1][0], c[2], "lamp"])
		if c[3] != "" and MachineScreen.status_text(c[2]) != c[3]:
			wrong.append([c[2], "the window says", MachineScreen.status_text(c[2])])
		if not model.asked.has(r.unit):
			unasked.append(kinds[int(c[0]) - 1][0])
		if c[2] == "marked_for_deconstruction" and _lines(info).contains("Marked for"):
			wrong.append("marked for deconstruction said twice")
	check(wrong.is_empty(), "the card's state is the window's, word and lamp: %s" % [wrong])
	check(unasked.has("rail-signal") == false and unasked.has("gate") == false, "signals and gates are asked about: %s" % [unasked])
	model.hover_info = {}
	info.show_entity(_rec(299, 5, 0))
	check(not info._status.get_parent().visible, "a gate keeps no room for a state it never has")
	# In another language, when the install has it.
	var names: Script = load("res://scripts/world/locale_names.gd")
	names._sections = {"entity-status": {"full-output": "Ausgang voll", "waiting-for-rocket-to-arrive": "Wartet"},
		"gui-rocket-silo": {"travel-to-space": "[img=entity/character] Reisen"}}
	names._loaded = true
	names._mods_loaded = -1
	check(MachineScreen.status_text("full_output") == "Ausgang voll" and MachineScreen.status_text("waiting_for_rockets_to_arrive") == "Wartet"
		and MachineScreen.status_text("no_fuel") == "No fuel" and names.words("gui-rocket-silo.travel-to-space", "x") == "Reisen",
		"states and buttons in the player's language, English where it has no word")
	names._sections = {}
	names._loaded = false
	# Until the answer comes: no wrong word; with an older bridge that names no reason, the old words.
	var full = _rec(300, 1, 0)
	model.hover_info = {}
	info.show_entity(full)
	check(_state(info) == "" and info._status.get_parent().visible, "a standing machine keeps the line's room empty until the reason comes")
	model.hover_info = {"u": 300, "at": 5000, "el": {"e": 1.0, "b": 2.0, "mx": 3.0, "mn": 1.0}}
	info.show_entity(full)
	check(_state(info) == "Not working", "an older bridge without reasons: the old words ('%s')" % _state(info))
	# Heat.
	var pipe = _rec(310, 9, -1)
	model.hover_info = {"u": 310, "at": 6000, "maxhp": 200, "reason": "working", "temp": [656, 1000], "tc": 65613}
	info.show_entity(pipe)
	check(model.asked.has(310) and _lines(info).contains("Temperature: 656.13 °C"), "a heat pipe's card asks and shows its temperature: %s" % _lines(info))
	model.hover_info = {"u": 310, "at": 7000, "maxhp": 200, "reason": "working", "temp": [500, 1000]}
	info.show_entity(pipe)
	check(_lines(info).contains("Temperature: 500.00 °C"), "an older bridge's whole degrees: %s" % _lines(info))
	var reactor = _rec(311, 10, 1)
	model.hover_info = {"u": 311, "at": 8000, "maxhp": 500, "reason": "working", "temp": [1000, 1000], "tc": 100000}
	info.show_entity(reactor)
	check(_lines(info).contains("Temperature: 1.0 k°C"), "a reactor at its most, as the game's window writes it: %s" % _lines(info))
	# A finished craft waiting for room: the bar stays full (the wrap to 0 % was the fault).
	var plant = _rec(320, 1, 0)
	model.hover_info = {"u": 320, "at": 9000, "maxhp": 300, "reason": "full_output", "st": "full", "pr": 1000, "ps": 1000}
	info.show_entity(plant)
	await process_frame
	info.show_entity(plant)
	check(info._craft_bar != null and is_equal_approx(info._craft_bar.value, 1000.0),
		"a finished craft with its output full shows 100 %% (%s)" % [info._craft_bar.value if info._craft_bar != null else null])
	info.queue_free()
	player.queue_free()
	_world.queue_free()
	await process_frame
	print("CARD STATUS: %d passed, %d failed" % [passes, fails])
	TestEnv.clean()
	quit(1 if fails > 0 else 0)
