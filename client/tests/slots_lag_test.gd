extends SceneTree
## Headless check for the `slots` message's cost (fix/slots-lag): holding F on a belt sends the
## character's inventory slots again and again, and the owner's spike log had one `slots` taking
## ~155 ms of the frame. Feeds a realistic message (110 main slots with stacks, filters, blueprint
## icons, the other roles) to the whole HUD with ~600 recipes, times the message and each
## `inventory_changed` listener, window shut and open, with `--slots-coalesce` on and off.
##
##   godot --headless --audio-driver Dummy --path client --log-file <abs> -s res://tests/slots_lag_test.gd

const TestEnv := preload("res://tests/test_env.gd")
var Hud: Script
var UiModel: Script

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
	TestEnv.isolate("slots_lag_test")
	Hud = load("res://scripts/ui/hud.gd")
	UiModel = load("res://scripts/ui/factorio/ui_model.gd")
	var give_up := func() -> void:
		print("FAIL: timed out (a script error in _run?)")
		quit(1)
	create_timer(300.0).timeout.connect(give_up)
	_run.call_deferred()


const ITEMS := ["iron-plate", "copper-plate", "steel-plate", "iron-gear-wheel", "copper-cable",
	"electronic-circuit", "advanced-circuit", "processing-unit", "transport-belt", "fast-transport-belt",
	"inserter", "fast-inserter", "wooden-chest", "iron-chest", "stone", "coal", "iron-ore", "copper-ore",
	"stone-brick", "pipe", "engine-unit", "plastic-bar", "sulfur", "battery", "small-electric-pole"]


## About as many recipes as Space Age has, each from two or three of the items above.
func _recipes() -> Array:
	var list: Array = []
	for i in 600:
		var a: String = ITEMS[i % ITEMS.size()]
		var b: String = ITEMS[(i * 7 + 3) % ITEMS.size()]
		var c: String = ITEMS[(i * 11 + 5) % ITEMS.size()]
		var name: String = "recipe-%03d" % i if i >= ITEMS.size() else str(ITEMS[i])
		list.append({"name": name, "group": ["logistics", "production", "intermediate-products", "combat"][i % 4],
			"subgroup": "sub-%02d" % (i % 30), "order": "a%03d" % i, "energy": 0.5,
			"ingredients": [[a, 1 + i % 3], [b, 2], [c, 1]], "products": [[name, 1]]})
	return list


## A full main inventory: stacks of the items above, a few blueprints, the other roles.
func _message(step: int) -> Dictionary:
	var main: Array = []
	for i in 110:
		if i % 9 == 8:
			main.append(0)
		else:
			main.append([ITEMS[(i + (step % 3)) % ITEMS.size()], 1 + (i * 13 + step) % 100])
	var lists := {"main": main, "guns": [["submachine-gun", 1], 0, 0], "ammo": [["firearm-magazine", 50 + step % 10], 0, 0],
		"armor": [["modular-armor", 1]], "trash": [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]}
	return {"t": "slots", "l": lists, "fl": [[5, "iron-plate"], [6, "copper-plate"]], "ic": [[1, [["signal", "virtual", "signal-A"]]]]}


func _run() -> void:
	var player_src := GDScript.new()
	player_src.source_code = "extends Node\nvar cursor_item := \"\"\nvar cursor_slot := 0\nfunc hold(i: String, slot := 0) -> void:\n\tcursor_item = i\n\tcursor_slot = slot\nvar cursor_tool := \"\"\nvar reselect_slot := 0\nfunc hold_tool(t: String) -> void:\n\tcursor_tool = t\n"
	player_src.reload()
	var player: Node = player_src.new()
	root.add_child(player)
	var hud = Hud.new()
	root.add_child(hud)
	await process_frame
	var ui = hud.ui
	ui.player = player
	var m = ui.model
	m.set_recipe_details(_recipes())
	m.set_quickbar(ITEMS.slice(0, 8))  # a quickbar of the items the slots hold (counts shown on it)
	m.handle(_message(0))
	for i in 5:
		await process_frame

	for open in [false, true]:
		if open != ui.is_open():
			ui.toggle_inventory()
			for i in 3:
				await process_frame
		_listener_times(m, open)
		for on in [false, true]:
			UiModel.slots_coalesce = on
			await _message_times(m, open, on)
	UiModel.slots_coalesce = true

	# The coalesced path ends with the same model, counts, craftable counts and window as the old one
	# (the inventory window is open here: its crafting grid shows the craftable counts).
	UiModel.slots_coalesce = false
	m.handle(_message(41))
	var old_counts: Dictionary = m.counts.duplicate()
	var old_slots: Array = m.main_slots.duplicate(true)
	var old_craft := _craftable(m)
	var old_grid := _grid(ui)
	var old_bar := _bar(ui)
	UiModel.slots_coalesce = true
	m.handle(_message(40))
	await process_frame
	await process_frame
	m.handle(_message(41))
	check(m.main_slots == old_slots, "coalesced: the model's slots are the last message's at once")
	check(m.counts == old_counts, "coalesced: the counts are the last message's at once")
	await process_frame
	await process_frame
	check(_craftable(m) == old_craft, "coalesced: the craftable counts after the frame are the old path's")
	check(_grid(ui) == old_grid and not old_grid.is_empty(), "coalesced: the crafting grid after the frame is the old path's (%d cells)" % old_grid.size())
	check(_bar(ui) == old_bar, "coalesced: the quickbar after the frame is the old path's")
	var heard := [0, 0]
	var note := func() -> void: heard[0] += 1
	var arrived := func() -> void: heard[1] += 1
	m.inventory_changed.connect(note)
	m.inventory_arrived.connect(arrived)
	m.handle(_message(42))
	m.handle(_message(43))
	m.handle(_message(44))
	check(heard[0] == 0, "coalesced: inventory_changed not sent inside the message")
	check(heard[1] == 3, "coalesced: inventory_arrived inside each message (L2's spends) (%d)" % heard[1])
	await process_frame
	await process_frame
	check(heard[0] == 1, "coalesced: three messages in a frame -> one inventory_changed (%d)" % heard[0])
	m.handle(_message(46))
	m.flush_inventory()
	check(heard[0] == 2, "coalesced: flush_inventory() sends it at once")
	await process_frame
	check(heard[0] == 2, "coalesced: and the frame's end doesn't again")
	UiModel.slots_coalesce = false
	m.handle(_message(45))
	check(heard[0] == 4, "old (--slots-coalesce=off): inventory_changed twice inside the message (%d)" % (heard[0] - 2))
	m.inventory_changed.disconnect(note)
	m.inventory_arrived.disconnect(arrived)
	UiModel.slots_coalesce = true

	print("slots_lag_test: %d passed, %d failed" % [passes, fails])
	quit(1 if fails > 0 else 0)


func _craftable(m) -> Dictionary:
	var out := {}
	for r in m.recipes:
		out[str(r["name"])] = int(r["craftable"])
	return out


## The open inventory's crafting grid as drawn: recipe, count, red.
func _grid(ui) -> Array:
	var out: Array = []
	var grid: Node = ui.window._crafting._grid
	for c in grid.get_children():
		if c.has_meta("recipe"):
			out.append([str(c.get_meta("recipe")), c.count, c.theme_type_variation])
	return out


func _bar(ui) -> Array:
	var out: Array = []
	for s in ui.quickbar._slots:
		out.append([s.item, s.count])
	return out


## Each listener of inventory_changed timed on its own (median of 9).
func _listener_times(m, open: bool) -> void:
	var parts: Array = []
	for c in m.inventory_changed.get_connections():
		var cb: Callable = c["callable"]
		var times: Array = []
		for i in 9:
			m.handle(_message(i + 1))  # new slots; the emit inside it (old path) runs everything
			var t0 := Time.get_ticks_usec()
			cb.call()
			times.append(Time.get_ticks_usec() - t0)
		times.sort()
		var obj = cb.get_object()
		var who := "%s.%s" % [(obj.get_script().resource_path.get_file() if obj and obj.get_script() else str(obj)), cb.get_method()]
		parts.append([times[4], who])
	parts.sort()
	parts.reverse()
	var line := ""
	for p in parts:
		line += "%s %.2f ms, " % [p[1], p[0] / 1000.0]
	print("listeners (window %s): %s" % ["open" if open else "shut", line])


## The message as the bridge's handler sees it, then the frame after (where coalesced work runs).
func _message_times(m, open: bool, on: bool) -> void:
	var msg_us: Array = []
	var frame_us: Array = []  # the frame's slots work: both messages and the flush
	var emits := [0]
	var note := func() -> void: emits[0] += 1
	m.inventory_changed.connect(note)
	for i in 12:
		var t0 := Time.get_ticks_usec()
		m.handle(_message(100 + i))
		m.handle(_message(200 + i))  # two in a frame, as with F held
		msg_us.append((Time.get_ticks_usec() - t0) / 2)
		m.flush_inventory()  # the frame's-end flush (nothing waits with the switch off), timed here
		frame_us.append(Time.get_ticks_usec() - t0)
		await process_frame
	m.inventory_changed.disconnect(note)
	msg_us.sort()
	frame_us.sort()
	print("slots_coalesce=%s window %s: a slots message %.2f ms (median), a frame's slots work (2 messages + flush) %.2f ms, inventory_changed %d for 24 messages in 12 frames"
		% ["on" if on else "off", "open" if open else "shut", msg_us[6] / 1000.0, frame_us[6] / 1000.0, emits[0]])
	if on:
		check(msg_us[6] < 2000, "coalesced, window %s: a slots message under 2 ms (%.2f)" % ["open" if open else "shut", msg_us[6] / 1000.0])
		check(emits[0] <= 12, "coalesced, window %s: at most one inventory_changed a frame (%d)" % ["open" if open else "shut", emits[0]])
