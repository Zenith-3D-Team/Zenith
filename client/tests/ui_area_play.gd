extends "res://tests/ui_test_base.gd"
## UI test sections: play.

func _cursor_count() -> void:
	var mode_was := Input.mouse_mode
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	var cs := CursorStack.new()
	add_child(cs)
	cs.debug_at = Vector2(200, 200)
	cs.item = "big-electric-pole"
	cs.count = 12
	cs.over_gui = false
	cs.over_world_too = false  # player_input.gd: the held building's ghost shows
	await get_tree().process_frame
	await get_tree().process_frame
	var over_ghost: bool = cs.count_shown() and not cs.shown() and cs._drawn
	cs.over_world_too = true  # an item that can't be built, or over nothing
	await get_tree().process_frame
	await get_tree().process_frame
	var icon: bool = cs.shown() and cs._drawn
	cs.over_world_too = false
	cs.over_gui = true
	await get_tree().process_frame
	await get_tree().process_frame
	var over_window: bool = cs.shown() and not cs.count_shown() and cs._drawn
	cs.over_gui = false
	cs.count = 0
	await get_tree().process_frame
	await get_tree().process_frame
	var empty_hand: bool = not cs.count_shown() and not cs._drawn
	cs.count = 12
	CursorStack.count_fix = false
	await get_tree().process_frame
	await get_tree().process_frame
	var old_none: bool = not cs.count_shown() and not cs._drawn
	CursorStack.count_fix = true
	check(over_ghost and icon and over_window and empty_hand,
		"L7: over the held building's ghost the hand's count is drawn by the pointer (the icon over windows and where no ghost shows; none for an empty hand)")
	check(old_none, "L7: --cursor-count=old draws nothing over the ghost, as before")
	cs.queue_free()
	Input.mouse_mode = mode_was


## L2's and L7's leftovers (the owner's playtest video). L7: an item picked from the quickbar was held
## with no stack in particular and the cursor counted all of it in the inventory; Factorio's cursor
## holds one stack (the hand on its slot) and refills from the inventory as it empties: the key takes a
## stack (the biggest, as the pipette), builds name its slot (`hs`) so that stack pays, the count is
## the stack's, the next stack comes into the hand when it runs out, Q puts it back, a click on a slot
## puts it down. L2: the quickbar and the inventory's slots count the builds sent out at once, as the
## cursor did, and get them back when the game refuses one. --hand-stack=all, --slot-counts=report: as
## before.


func _hand_stack(hud: Hud) -> void:
	var ui = hud.ui
	var m: UiModel = ui.model
	var world := WorldMirror.new()
	world.pick_build_usec = 1 << 40  # the whole pick index at once (see _predictions)
	world.protos.add_entities([[1, "wooden-chest", "container", -0.35, -0.35, 0.35, 0.35, 120, 90, 60, 1, 1]])
	world.protos.item_places = {"wooden-chest": "wooden-chest"}
	world.chunks[Vector2i.ZERO] = ChunkView.new()
	var until_models := Time.get_ticks_msec() + 120000
	while Time.get_ticks_msec() < until_models and not ModelLibrary.entity_ready("wooden-chest", "container", {}, 0):
		ModelLibrary.poll()
		await get_tree().process_frame
	var chest: ProtoDB.EntityProto = world.protos.entity(1)
	var pred := Predicted.new()
	pred.world = world
	add_child(pred)
	var input := PlayerInput.new()
	input.world = world
	input.hud = hud
	input.predicted = pred
	input.drag.pi = input
	var heard_sig: Signal = m.inventory_arrived if m.get_script().slots_coalesce else m.inventory_changed  # as main.gd (fix/slots-lag)
	heard_sig.connect(pred.inventory_heard)
	var stub := GDScript.new()
	stub.source_code = "extends Node\nvar cursor_item := \"\"\nvar cursor_slot := 0\nvar cursor_tool := \"\"\nvar cursor_quality := \"normal\"\nvar reselect_slot := 0\nvar predicted\nfunc hold(i: String, slot := 0) -> void:\n\tif i != cursor_item:\n\t\tcursor_quality = \"normal\"\n\tcursor_item = i\n\tcursor_slot = slot\n"
	stub.reload()
	var holder: Node = stub.new()
	holder.predicted = pred
	var player_was = ui.player
	var hand_was: Dictionary = ui.hand
	var had: Array = m.main_slots
	var had_slots := m.has_slots
	var had_counts: Dictionary = m.counts.duplicate()
	var had_qb: Array = m.quickbar.duplicate()
	var sorting: bool = ui.auto_sort
	var tick0 := Bridge.server_tick
	hud.screen.close()
	ui.close_all()
	ui.auto_sort = false
	ui.player = holder
	ui.hand = {}
	m.quickbar_upper = 0
	var qb: Array = []
	qb.resize(100)
	qb.fill("")
	qb[0] = "wooden-chest"
	m.handle({"t": "qb", "p": 1, "sel": 0, "held": "", "l": qb})
	var stock := func(a: int, b: int, c: int) -> void:
		var chests := func(n: int): return ["wooden-chest", n] if n > 0 else 0
		m.handle({"t": "slots", "l": {"main": [chests.call(a), ["iron-plate", 10], chests.call(b), chests.call(c), 0, 0, 0, 0, 0, 0]}})
	stock.call(3, 5, 2)
	sent()
	# L7: the key takes one stack, the biggest (slot 3's 5 of the 10).
	ui._quickbar_key(0)
	check(holder.cursor_item == "wooden-chest" and ui.held_slot() == 3 and ui.hand_count() == 5 and ui.cursor_count() == 5 and nothing_sent(),
		"L7: a quickbar key takes one stack into the hand, not all of the item (slot %d, %d at the cursor of 10)" % [ui.held_slot(), ui.cursor_count()])
	ui.toggle_inventory()
	await get_tree().process_frame
	await get_tree().process_frame
	var grid: Node = ui.window._grid
	check(ui.window.hand_slot == ["main", 3, 0] and grid.get_child(2).hand and ui.cursor.count == 5 and ui.quickbar._slots[0].count == 10,
		"L7: its slot shows Factorio's hand, the cursor the stack's count, the quickbar all 10: %s" % [ui.window.hand_slot])
	# Builds from it: the hand's stack pays, then the stack the cursor refills from (the first of it).
	input.cursor_item = "wooden-chest"
	Bridge.server_tick = tick0
	input.drag.begin("wooden-chest", chest, Vector2(0.5, 0.5), false)
	for x in range(1, 5):
		input.drag.update(Vector2(x + 0.5, 0.5))
	var count5: int = ui.cursor_count()
	var slot5: int = ui.build_slot()
	for x in range(5, 7):
		input.drag.update(Vector2(x + 0.5, 0.5))
	input.drag.end()
	var named: Array = input.drag.sent.map(func(c: Dictionary) -> int: return int(c.get("hs", 0)))
	check(named == [3, 3, 3, 3, 3, 1, 1],
		"L7: each build names the held stack's slot (hs), then the stack the cursor refills from: %s" % [named])
	check(count5 == 3 and slot5 == 1 and ui.cursor_count() == 1,
		"L7: with its stack used up the cursor shows the next stack (3 after 5 built: %d, then %d)" % [count5, ui.cursor_count()])
	# L2: the quickbar and the inventory's slots count the 7 builds out at once; the inventory heard has 10 still.
	await get_tree().process_frame
	await get_tree().process_frame
	var bar: int = ui.quickbar._slots[0].count
	var shown: Array = m.shown_main_slots()
	check(m.count_of("wooden-chest") == 10 and m.shown_count_of("wooden-chest") == 3 and bar == 3,
		"L2: the quickbar counts the builds sent out at once (10 heard, 7 sent: %d)" % bar)
	check((shown[2] as Dictionary).is_empty() and int(shown[0]["count"]) == 1 and int(shown[3]["count"]) == 2 and int(shown[1]["count"]) == 10
		and grid.get_child(2).item == "" and grid.get_child(0).hand and grid.get_child(3).count == 2 and ui.window.hand_slot == ["main", 1, 0],
		"L2: the inventory's slots too: the hand's stack gone, the hand on the stack it refilled from, the others as they were: %s" % [shown.slice(0, 4)])
	UiModel.shown_fix = false
	ui._push_spent("wooden-chest")
	var bar_old: int = ui.quickbar._slots[0].count
	var old_same: bool = m.shown_main_slots() == m.main_slots and m.shown_count_of("wooden-chest") == 10
	UiModel.shown_fix = true
	ui._push_spent("wooden-chest")
	check(bar_old == 10 and old_same, "L2: --slot-counts=report: the quickbar and the slots wait for the report, as before (%d)" % bar_old)
	# The game builds them and reports: nothing spent, the hand on the stack the cursor refilled from.
	var unit := 950
	for c in input.drag.sent:
		unit += 1
		var e := [unit, 1, int(c["x"]), int(c["y"]), 0]
		pred.heard_add(e)
		world._add(e)
	pred._on_entities_changed(Vector2i.ZERO)
	stock.call(1, 0, 2)
	await get_tree().process_frame
	check(pred.unpaid("wooden-chest") == 0 and ui.held_slot() == 1 and ui.cursor_count() == 1 and m.shown_main_slots() == m.main_slots
		and ui.quickbar._slots[0].count == 3 and ui.window.hand_slot == ["main", 1, 0],
		"L7: after the report the hand is on the stack the cursor refilled from (slot %d, %d)" % [ui.held_slot(), ui.cursor_count()])
	# A build the game refuses: its item comes back to the slots and the quickbar.
	Bridge.server_tick = tick0
	input.drag.begin("wooden-chest", chest, Vector2(30.5, 0.5), false)
	input.drag.end()
	await get_tree().process_frame
	var spent_one: bool = ui.cursor_count() == 2 and ui.build_slot() == 4 and ui.quickbar._slots[0].count == 2 and (m.shown_main_slots()[0] as Dictionary).is_empty()
	Bridge.server_tick = tick0 + Predicted.REFUSED_TICKS
	pred._spends[0].msec -= Predicted.REFUSED_MSEC
	pred._process(0.0)
	await get_tree().process_frame
	check(spent_one and ui.cursor_count() == 1 and ui.build_slot() == 1 and ui.quickbar._slots[0].count == 3 and int(m.shown_stack_at(1).get("count", 0)) == 1,
		"L2: a build the game refuses gives its item back to the slots, the quickbar and the hand (sent: %s, back: %d)" % [spent_one, ui.quickbar._slots[0].count])
	# Q puts the stack back (it never left its slot); a click on a slot puts it down there.
	Bridge.server_tick = tick0
	sent()
	ui.clear_cursor()
	check(holder.cursor_item == "" and ui.hand.is_empty() and nothing_sent(), "L7: Q puts the held stack back: the hand gone, nothing moved")
	ui._quickbar_key(0)
	var again: int = ui.held_slot()
	click_main(ui, 6)
	var mv := sent_one("move")
	check(again == 4 and int(mv.get("fi", 0)) == 4 and int(mv.get("ti", 0)) == 6 and mv.get("from") == "main" and holder.cursor_item == "",
		"L7: a click on an empty slot puts the held stack down there: %s" % [mv])
	# The cursor's quality is its stack's; another quality asked for (Ctrl+wheel, the pipette) takes a stack of it.
	m.handle({"t": "slots", "l": {"main": [["wooden-chest", 4], ["wooden-chest", 6, "rare"], 0, 0]}})
	# The pin has no quality, so the key holds the normal stack, not the bigger rare one.
	ui._quickbar_key(0)
	var normal: bool = ui.held_slot() == 1 and holder.cursor_quality == "normal"
	ui.hand_quality_changed("rare")
	var rare: bool = ui.held_slot() == 2
	ui.clear_cursor()
	ui.pick_from_inventory("wooden-chest", "rare")
	check(rare and normal and ui.held_slot() == 2 and holder.cursor_quality == "rare",
		"L7: the cursor's quality is the held stack's; asked for another, a stack of that quality comes into the hand")
	# With no normal stack left the pin holds the item alone at normal quality, as before L7.
	ui.clear_cursor()
	m.handle({"t": "slots", "l": {"main": [0, ["wooden-chest", 6, "rare"], 0, 0]}})
	ui._quickbar_key(0)
	check(holder.cursor_item == "wooden-chest" and ui.hand.is_empty() and holder.cursor_quality == "normal",
		"L7: a pin with only another quality left holds the item alone, normal, as before L7 (hand %s, %s)" % [ui.hand, holder.cursor_quality])
	ui.clear_cursor()
	# --hand-stack=all: the item with no stack, all of it counted, as before.
	stock.call(3, 5, 2)
	FactorioUi.stack_hand = false
	ui._quickbar_key(0)
	var all_held: bool = holder.cursor_item == "wooden-chest" and ui.hand.is_empty() and ui.hand_count() == 10 and ui.build_slot() == 0
	FactorioUi.stack_hand = true
	check(all_held, "L7: --hand-stack=all: the quickbar's item with no stack in the hand, all 10 counted, as before")
	ui.clear_cursor()
	heard_sig.disconnect(pred.inventory_heard)
	Bridge.server_tick = tick0
	ui.close_all()
	ui.player = player_was
	ui.hand = hand_was
	ui.auto_sort = sorting
	m.main_slots = had
	m.counts = had_counts
	m.has_slots = had_slots
	m._shown = []
	m.set_spent({})
	m.quickbar = had_qb
	m.quickbar_changed.emit()
	holder.free()
	input.free()
	pred.queue_free()
	await get_tree().process_frame
	sent()


## L7, the testing agent's cases beside _hand_stack: tiles (`tile`), capsules (`throw`) and Z (`drop`) name the
## held stack's slot; a quickbar key with the inventory open takes a stack too; a pinned item with none left is
## held alone (no stack, nothing named); and the quickbar's pin (no quality) holds a normal stack while one is
## there, as before L7. Each but the last fails with --hand-stack=all.


func _hand_stack_more(hud: Hud) -> void:
	var ui = hud.ui
	var m: UiModel = ui.model
	var input := PlayerInput.new()
	input.hud = hud
	input.drag.pi = input
	input.tile_brush.pi = input
	input.capsule_aim.pi = input
	var stub := GDScript.new()
	stub.source_code = "extends Node\nvar cursor_item := \"\"\nvar cursor_slot := 0\nvar cursor_tool := \"\"\nvar cursor_quality := \"normal\"\nvar reselect_slot := 0\nvar predicted\nfunc hold(i: String, slot := 0) -> void:\n\tif i != cursor_item:\n\t\tcursor_quality = \"normal\"\n\tcursor_item = i\n\tcursor_slot = slot\n"
	stub.reload()
	var holder: Node = stub.new()
	var player_was = ui.player
	var hand_was: Dictionary = ui.hand
	var had: Array = m.main_slots
	var had_slots := m.has_slots
	var had_counts: Dictionary = m.counts.duplicate()
	var had_qb: Array = m.quickbar.duplicate()
	var had_uses: Dictionary = m.item_uses.duplicate(true)
	var sorting: bool = ui.auto_sort
	hud.screen.close()
	ui.close_all()
	ui.auto_sort = false
	ui.player = holder
	ui.hand = {}
	m.quickbar_upper = 0
	m.handle({"t": "iuse", "part": 1, "parts": 1, "l": [["concrete", "t", "concrete", "", [1]], ["grenade", "c", "throw", 15, 6.5]]})
	var qb: Array = []
	qb.resize(100)
	qb.fill("")
	qb[0] = "concrete"
	qb[1] = "grenade"
	qb[2] = "transport-belt"
	qb[3] = "iron-chest"
	m.handle({"t": "qb", "p": 1, "sel": 0, "held": "", "l": qb})
	m.handle({"t": "slots", "l": {"main": [["concrete", 40], ["concrete", 100], ["grenade", 5], ["grenade", 10],
		["transport-belt", 10], ["transport-belt", 30, "rare"], 0, 0, 0, 0]}})
	sent()
	var per_switch := {}
	for on in [true, false]:
		FactorioUi.stack_hand = on
		var r := {}
		ui.clear_cursor()
		ui._quickbar_key(0)
		input.cursor_item = holder.cursor_item
		r["concrete_slot"] = ui.held_slot()
		input.tile_brush.size = 1
		input.tile_brush._last_paint = Vector2(-999, -999)
		input.tile_brush._timer = 0.0
		input.tile_brush.paint("concrete", Vector2(4.5, 3.5), false, 1.0)
		r["tile"] = sent_one("tile")
		ui.clear_cursor()
		ui._quickbar_key(1)
		input.cursor_item = holder.cursor_item
		r["grenade_slot"] = ui.held_slot()
		input.capsule_aim._next_msec = 0  # (the capsule's cooldown, held across clicks)
		input.capsule_aim.hold("grenade", Vector2(3, 3), 1.0)
		r["throw"] = sent_one("throw")
		input.has_ground = true
		input.ground = Vector2(1.5, 1.5)
		input._drop_timer = 0.0
		Input.action_press("drop_item")
		input._update_drop(1.0)
		Input.action_release("drop_item")
		r["drop"] = sent_one("drop")
		# The inventory open: the key still takes a stack (K18's path: a pinned slot's key picks).
		ui.clear_cursor()
		ui.toggle_inventory()
		await get_tree().process_frame
		ui._quickbar_key(0)
		r["open_slot"] = ui.held_slot()
		r["open_item"] = holder.cursor_item
		ui.close_all()
		await get_tree().process_frame
		# A pin with none of it in the inventory: the item alone, as a ghost cursor builds.
		ui.clear_cursor()
		ui._quickbar_key(3)
		r["none"] = [holder.cursor_item, ui.hand.is_empty(), ui.build_slot(), ui.hand_count()]
		# Two qualities: the quickbar's pin has none, so it is the normal one (before L7 the cursor stayed normal).
		ui.clear_cursor()
		ui._quickbar_key(2)
		r["belt"] = [ui.held_slot(), str(holder.cursor_quality)]
		# A stack picked from the inventory: L7 gives the cursor its quality; --hand-stack=all leaves the
		# cursor's quality alone, as before L7 (the pipette sets its own after).
		ui.clear_cursor()
		ui.pick_from_inventory("transport-belt", "rare")
		r["pick_q"] = str(holder.cursor_quality)
		ui.clear_cursor()
		per_switch[on] = r
	FactorioUi.stack_hand = true
	var on_r: Dictionary = per_switch[true]
	var off_r: Dictionary = per_switch[false]
	check(int(on_r["concrete_slot"]) == 2 and int(on_r["tile"].get("hs", 0)) == 2 and not off_r["tile"].has("hs"),
		"L7: tiles are laid out of the held stack (`tile` hs %s; --hand-stack=all: none, %s)" % [on_r["tile"].get("hs"), off_r["tile"].get("hs")])
	check(int(on_r["grenade_slot"]) == 4 and int(on_r["throw"].get("hs", 0)) == 4 and not off_r["throw"].has("hs"),
		"L7: a capsule is thrown out of the held stack (`throw` hs %s; --hand-stack=all: none)" % [on_r["throw"].get("hs")])
	check(int(on_r["drop"].get("hs", 0)) == 4 and on_r["drop"].get("item") == "grenade" and off_r["drop"].get("item") == "grenade" and not off_r["drop"].has("hs"),
		"L7: Z drops out of the held stack (`drop` hs %s; --hand-stack=all: none)" % [on_r["drop"].get("hs")])
	check(int(on_r["open_slot"]) == 2 and on_r["open_item"] == "concrete" and int(off_r["open_slot"]) == 0 and off_r["open_item"] == "concrete",
		"L7: with the inventory open a quickbar key takes one stack too (slot %d; --hand-stack=all %d)" % [on_r["open_slot"], off_r["open_slot"]])
	check(on_r["none"] == ["iron-chest", true, 0, 0] and off_r["none"] == ["iron-chest", true, 0, 0],
		"L7: a pinned item with none left is held alone, nothing named for the bridge: %s" % [on_r["none"]])
	check(on_r["belt"] == [5, "normal"] and off_r["belt"][1] == "normal",
		"L7: a quickbar pin (no quality) holds a normal stack while there is one, not the bigger rare one: %s (--hand-stack=all: %s)" % [on_r["belt"], off_r["belt"]])
	check(on_r["pick_q"] == "rare" and off_r["pick_q"] == "normal",
		"L7: a stack picked up gives the cursor its quality; --hand-stack=all leaves it as before L7 (%s, off %s)" % [on_r["pick_q"], off_r["pick_q"]])
	ui.clear_cursor()
	ui.close_all()
	ui.player = player_was
	ui.hand = hand_was
	ui.auto_sort = sorting
	m.main_slots = had
	m.counts = had_counts
	m.has_slots = had_slots
	m.item_uses = had_uses
	m._shown = []
	m.set_spent({})
	m.quickbar = had_qb
	m.quickbar_changed.emit()
	holder.free()
	input.free()
	await get_tree().process_frame
	sent()


## N3: in a car, tank or spidertron the tool bar shows the vehicle's guns over their ammo (`guns`
## with `v`), the selected one pressed; a click uses the vehicle's gun, a held stack goes into its
## ammo (`vammo`); out of it the character's three come back.


func _vehicle_guns(hud: Hud) -> void:
	var ui = hud.ui
	var m = ui.model
	var w = ui.weapons
	ui.close_all()
	ui.hand = {}
	m.other_slots["guns"] = [{"item": "pistol", "count": 1}, {"item": "submachine-gun", "count": 1}, {"item": "shotgun", "count": 1}]
	m.other_slots["ammo"] = [{"item": "firearm-magazine", "count": 100}, {}, {"item": "shotgun-shell", "count": 12}]
	hud.set_guns(3, [["pistol", "firearm-magazine", 100], ["submachine-gun", "", 0], ["shotgun", "shotgun-shell", 12]])
	await get_tree().process_frame
	check(w._guns.size() == 3 and w._guns[2].item == "shotgun" and w._guns[2].button_pressed, "N3: on foot the character's guns, the shotgun in use")
	hud.set_guns(2, [["vehicle-machine-gun", "piercing-rounds-magazine", 20, 7, 10], ["tank-cannon", "cannon-shell", 5, 1, 1],
		["tank-flamethrower", "", 0, 0, 0]], 77)
	await get_tree().process_frame
	check(w.shown_vehicle == 77 and w._guns.size() == 3 and w._guns[0].item == "vehicle-machine-gun" and w._guns[1].item == "tank-cannon"
		and w._guns[2].item == "tank-flamethrower", "N3: in a tank the tool bar shows its three guns")
	check(w._ammo[0].item == "piercing-rounds-magazine" and w._ammo[0].count == 20 and w._ammo[1].item == "cannon-shell"
		and w._ammo[2].item == "", "N3: and their ammo with counts, not the character's")
	check(w._guns[1].button_pressed and not w._guns[0].button_pressed and w._ammo[1].button_pressed, "N3: the vehicle's selected gun is pressed")
	sent()
	w._guns[0].clicked.emit(MOUSE_BUTTON_LEFT, false)
	check(int(sent_one("gun").get("i", 0)) == 1, "N3: clicking a vehicle gun uses it")
	var hand_was: Dictionary = ui.hand
	ui.hand = {"role": "main", "index": 1, "n": 0, "unit": 0, "item": "piercing-rounds-magazine"}
	var held_was: String = ui.player.cursor_item
	ui.player.cursor_item = "piercing-rounds-magazine"
	w._ammo[0].clicked.emit(MOUSE_BUTTON_LEFT, false)
	var mv := sent_one("move")
	check(mv.get("from") == "main" and mv.get("to") == "vammo" and int(mv.get("ti", 0)) == 1, "N3: a held stack goes into the vehicle's ammo slot: %s" % mv)
	ui.hand = hand_was
	ui.player.cursor_item = held_was
	hud.set_guns(1, [["spidertron-rocket-launcher-1", "rocket", 10], ["spidertron-rocket-launcher-2", "", 0],
		["spidertron-rocket-launcher-3", "", 0], ["spidertron-rocket-launcher-4", "", 0]], 78)
	await get_tree().process_frame
	check(w._guns.size() == 4 and w._guns[3].item == "spidertron-rocket-launcher-4" and w._ammo[0].count == 10, "N3: a spidertron's four rocket launchers")
	hud.set_guns(3, [["pistol", "firearm-magazine", 100], ["submachine-gun", "", 0], ["shotgun", "shotgun-shell", 12]])
	await get_tree().process_frame
	check(w.shown_vehicle == 0 and w._guns.size() == 3 and w._guns[0].item == "pistol" and w._ammo[2].item == "shotgun-shell"
		and w._guns[2].button_pressed, "N3: out of the vehicle the character's guns come back")
	m.other_slots.erase("guns")
	m.other_slots.erase("ammo")
	sent()


## The tenth play-test list's quickbar, as Factorio 2.1's (its wiki's Quickbar page, the changelog, its
## interface settings, where "Set quickbar filter by clicking with item" is off by default): K17 a
## slot's key, or a click on it, with its item already in the hand puts the hand back, however the item
## came there, a ghost cursor too; K18 neither a key nor a click on a pinned slot changes what it
## holds, the inventory open or not: only a click on an empty slot pins the held item.


func _quickbar_hand(hud: Hud, player: Node) -> void:
	var ui = hud.ui
	var m = ui.model
	hud.screen.close()
	ui.close_all()
	ui.hand = {}
	player.cursor_item = ""
	ui.window.hovered_item = ""
	var sorting: bool = ui.auto_sort
	ui.auto_sort = false
	m.quickbar_upper = 0
	# The bridge keeps the quickbar: a pin goes to it as `qb_set` and comes back in its next `qb`.
	var qb: Array = []
	qb.resize(100)
	qb.fill("")
	qb[1] = "wooden-chest"  # slot 2
	qb[2] = "transport-belt"  # slot 3
	qb[4] = "iron-plate"  # slot 5
	qb[6] = "stone-furnace"  # slot 7: none in the inventory
	qb[10] = "copper-plate"  # page 2, the second row's first slot
	m.handle({"t": "qb", "p": 1, "sel": 0, "held": "", "l": qb})
	m.handle({"t": "slots", "l": {"main": [["transport-belt", 50], ["wooden-chest", 10], ["iron-plate", 60], ["copper-plate", 20],
		0, 0, 0, 0, 0, 0]}})
	await get_tree().process_frame
	sent()
	var before: Array = m.quickbar.duplicate()
	# What would change the quickbar or move a stack: none of it may be sent.
	var touched := func() -> Array:
		return sent().filter(func(c: Dictionary) -> bool: return ["qb_set", "drop", "move", "xfer", "put"].has(str(c.get("t", ""))))
	var press := func(k: Key) -> void:
		key(k)
		await get_tree().process_frame
	for open in [false, true]:
		var where := " (inventory open)" if open else ""
		if open:
			ui.toggle_inventory()
			await get_tree().process_frame
			get_viewport().gui_release_focus()
		await press.call(KEY_3)
		# L7: one stack of them, the hand on its slot (not the item alone with every belt counted).
		check(player.cursor_item == "transport-belt" and ui.held_slot() == 1, "K17: 3 puts slot 3's belts in the hand" + where)
		await press.call(KEY_3)
		var moved: Array = touched.call()
		check(player.cursor_item == "" and ui.hand.is_empty() and m.count_of("transport-belt") == 50 and moved.is_empty() and m.quickbar == before,
			"K17: 3 again empties the hand: the belts stay in the inventory, nothing dropped or moved, the quickbar as it was%s: %s" % [where, moved])
		await press.call(KEY_2)
		await press.call(KEY_3)
		check(player.cursor_item == "transport-belt" and touched.call().is_empty() and m.quickbar == before,
			"K17: 3 with slot 2's chest in the hand takes slot 3's belts instead, as before" + where)
		await press.call(KEY_3)
		check(player.cursor_item == "", "K17: and 3 puts them back" + where)
		await press.call(KEY_7)
		check(player.cursor_item == "stone-furnace", "K17: 7 with no furnaces in the inventory: a ghost cursor" + where)
		await press.call(KEY_7)
		check(player.cursor_item == "", "K17: 7 again puts the ghost cursor away too" + where)
		# K18: slot 2 holds the chest; picking it and then slot 5 leaves both slots as they were.
		await press.call(KEY_2)
		await press.call(KEY_5)
		moved = touched.call()
		check(player.cursor_item == "iron-plate" and moved.is_empty() and m.quickbar == before,
			"K18: 2 then 5: the plates in the hand, slot 2 still the chest and slot 5 still the plates%s: %s %s" % [where, moved, m.quickbar])
		ui._on_quickbar_clicked(1, MOUSE_BUTTON_LEFT)
		check(player.cursor_item == "wooden-chest", "K18: a click on slot 2 with the plates in the hand picks the chest" + where)
		ui._on_quickbar_clicked(4, MOUSE_BUTTON_LEFT)
		moved = touched.call()
		check(player.cursor_item == "iron-plate" and moved.is_empty() and m.quickbar == before,
			"K18: then a click on slot 5 picks the plates, neither slot changed%s: %s" % [where, moved])
		ui._on_quickbar_clicked(4, MOUSE_BUTTON_LEFT)
		check(player.cursor_item == "" and touched.call().is_empty(), "K17: a click on the slot of what the hand holds puts it back" + where)
		ui._on_second_quickbar_clicked(0, MOUSE_BUTTON_LEFT)
		check(player.cursor_item == "copper-plate" and touched.call().is_empty(), "K18: the second row's slot picks its item, not pinned over" + where)
		ui._on_quickbar_clicked(1, MOUSE_BUTTON_LEFT)
		ui._on_second_quickbar_clicked(0, MOUSE_BUTTON_LEFT)
		check(player.cursor_item == "copper-plate" and touched.call().is_empty() and m.quickbar == before,
			"K18: a click on the second row with the chest in the hand picks the copper, slot 2 kept" + where)
		ui._on_second_quickbar_clicked(0, MOUSE_BUTTON_LEFT)
		check(player.cursor_item == "", "K17: and on it again puts the hand back" + where)
	# The item in the hand from an inventory slot, not the quickbar: its key puts it back the same way.
	click_main(ui, 1)
	await get_tree().process_frame
	check(player.cursor_item == "transport-belt" and ui.held_slot() == 1, "K17: belts picked up from inventory slot 1")
	await press.call(KEY_3)
	await get_tree().process_frame
	check(player.cursor_item == "" and ui.hand.is_empty() and ui.window.hand_slot.is_empty() and touched.call().is_empty(),
		"K17: 3 puts belts picked up from a slot back into it (the hand's mark gone, nothing sent)")
	# Over a pinned slot the hovered item doesn't pin either; over an empty one it does (quick pipette).
	ui.window.hovered_item = "copper-plate"
	await press.call(KEY_2)
	check(player.cursor_item == "wooden-chest" and touched.call().is_empty() and m.quickbar == before,
		"K18: 2 with the copper hovered picks slot 2's chest, the slot kept")
	await press.call(KEY_4)
	var pins: Array = sent().filter(func(c: Dictionary) -> bool: return c.get("t") == "qb_set" and c.get("item") == "copper-plate")
	check(pins.any(func(c: Dictionary) -> bool: return int(c.get("i", 0)) == 4) and player.cursor_item == "wooden-chest",
		"an empty slot's key pins the hovered item (Factorio's quick pipette): %s" % [pins])
	ui.window.hovered_item = ""
	m.handle({"t": "qb", "p": 1, "sel": 0, "held": "", "l": qb})
	await press.call(KEY_4)
	check(player.cursor_item == "wooden-chest" and touched.call().is_empty() and m.quickbar == before,
		"K18: an empty slot's key with the chest in the hand pins nothing")
	ui._on_quickbar_clicked(3, MOUSE_BUTTON_LEFT)
	pins = sent().filter(func(c: Dictionary) -> bool: return c.get("t") == "qb_set" and c.get("item") == "wooden-chest")
	check(pins.any(func(c: Dictionary) -> bool: return int(c.get("i", 0)) == 4), "a click on an empty slot pins the held item: %s" % [pins])
	m.handle({"t": "qb", "p": 1, "sel": 0, "held": "", "l": qb})
	ui.close_all()
	ui.hand = {}
	player.cursor_item = ""
	ui.auto_sort = sorting
	await get_tree().process_frame
	sent()


## B1, Factorio 2.1.21's quick pipette over the world: a quickbar key on an empty slot runs the
## pipette on the entity under the mouse (a ghost's entity too) and pins its item to the slot; ore,
## a window under the mouse, the setting off or --quick-pipette=window pin nothing. Before B1 only an
## item hovered in a window was pinned.


func _quick_pipette_world(hud: Hud) -> void:
	var ui = hud.ui
	var m: UiModel = ui.model
	var world := WorldMirror.new()
	world.protos.add_entities([[1, "wooden-chest", "container", -0.35, -0.35, 0.35, 0.35, 120, 90, 60, 1, 1],
		[2, "iron-ore", "resource", -0.35, -0.35, 0.35, 0.35, 120, 90, 60, 1, 1],
		[3, "entity-ghost", "entity-ghost", -0.35, -0.35, 0.35, 0.35, 120, 90, 60, 1, 1]])
	world.protos.item_places = {"wooden-chest": "wooden-chest"}
	world.chunks[Vector2i.ZERO] = ChunkView.new()
	world._add([91, 1, 2 * 256 + 128, 2 * 256 + 128, 4, {"q": "rare"}])
	world._add([92, 2, 4 * 256 + 128, 2 * 256 + 128, 0])
	world._add([93, 3, 6 * 256 + 128, 2 * 256 + 128, 8, {"gh": 1}])
	var input := PlayerInput.new()
	input.world = world
	input.hud = hud
	input.drag.pi = input
	input.tile_brush.pi = input
	var player_was = ui.player
	var hand_was: Dictionary = ui.hand
	var had_qb: Array = m.quickbar.duplicate()
	var sorting: bool = ui.auto_sort
	hud.screen.close()
	ui.close_all()
	ui.auto_sort = false
	ui.player = input
	ui.hand = {}
	ui.window.hovered_item = ""
	m.quickbar_upper = 0
	var qb: Array = []
	qb.resize(100)
	qb.fill("")
	qb[0] = "transport-belt"
	m.handle({"t": "qb", "p": 1, "sel": 0, "held": "", "l": qb})
	m.handle({"t": "slots", "l": {"main": [["transport-belt", 10], ["wooden-chest", 5], 0, 0]}})
	sent()
	var pinned := func() -> Array:
		var pins: Array = []
		for c: Dictionary in sent():
			if c.get("t") == "qb_set" and str(c.get("item", "")) != "":
				pins.append([int(c.get("i", 0)), str(c.get("item"))])
		return pins
	input.over_gui = false
	input.hovered = world.entities[91]
	ui._quickbar_key(3)
	var got: Array = pinned.call()
	check(got == [[4, "wooden-chest"]] and input.cursor_item == "wooden-chest" and input.build_dir == 4 and input.cursor_quality == "rare",
		"B1: an empty slot's key over a chest pipettes it (held, turned its way, its quality) and pins it to the slot: %s %s" % [got, input.cursor_item])
	m.handle({"t": "qb", "p": 1, "sel": 0, "held": "", "l": qb})
	ui.clear_cursor()
	input.hovered = world.entities[93]
	ui._quickbar_key(5)
	got = pinned.call()
	check(got == [[6, "wooden-chest"]] and input.cursor_item == "wooden-chest", "B1: over a ghost, its entity's item: %s" % [got])
	m.handle({"t": "qb", "p": 1, "sel": 0, "held": "", "l": qb})
	ui.clear_cursor()
	input.hovered = world.entities[92]
	ui._quickbar_key(3)
	check(pinned.call().is_empty() and input.cursor_item == "", "B1: over ore (no item builds it) nothing is pinned or held")
	input.hovered = world.entities[91]
	input.over_gui = true
	ui._quickbar_key(3)
	check(pinned.call().is_empty() and input.cursor_item == "", "B1: over a window with no item hovered nothing is pinned")
	input.over_gui = false
	FactorioUi.quick_pipette_world = false
	ui._quickbar_key(3)
	FactorioUi.quick_pipette_world = true
	check(pinned.call().is_empty() and input.cursor_item == "", "B1: --quick-pipette=window: the world isn't pipetted, as before")
	Settings.set_value("interface", "quick_pipette", false)
	ui._quickbar_key(3)
	ui.window.hovered_item = "iron-plate"
	ui._quickbar_key(3)
	ui.window.hovered_item = ""
	Settings.set_value("interface", "quick_pipette", true)
	check(pinned.call().is_empty() and input.cursor_item == "", "B1: Quick pipette off (Settings, Interface): an empty slot's key does nothing")
	ui._quickbar_key(0)
	check(input.cursor_item == "transport-belt" and pinned.call().is_empty(), "B1: a pinned slot's key still takes its own item over a chest")
	ui.clear_cursor()
	input.hovered = null
	ui.player = player_was
	ui.hand = hand_was
	ui.auto_sort = sorting
	m.quickbar = had_qb
	m.quickbar_changed.emit()
	input.free()
	await get_tree().process_frame
	sent()


## I4 / Q21, type to search: off by default so letters and Shift combos over the inventory never
## steal focus; search is FOCUS_CLICK (no Tab/Shift+Tab focus) while Ctrl+F / focus_search() and
## Enter leaving the field always work. With `--type-search=on`, typing a plain letter (never Shift)
## over the crafting tab or recipe chooser starts its search.


func _type_search(hud: Hud) -> void:
	var ui = hud.ui
	var crafting = ui.window._crafting
	var hover_was: Vector2 = ui._hover_at
	var hovering_was: bool = ui._hovering
	var type_search_was: bool = CraftingPanel.type_search
	hud.screen.close()
	ui.close_all()
	crafting.search.text = ""
	crafting.search.visible = false
	ui.window.open_crafting(true)
	await get_tree().process_frame
	await get_tree().process_frame
	var letter := func(code: Key, ch: String, shift := false) -> void:
		var ev := InputEventKey.new()
		ev.physical_keycode = code
		ev.keycode = code
		ev.unicode = ch.unicode_at(0) if ch != "" else 0
		ev.shift_pressed = shift
		ev.pressed = true
		get_viewport().push_input(ev)
		await get_tree().process_frame
	var over: Rect2 = ui.window._crafting_frame.get_global_rect()
	ui._hovering = true
	ui._hover_at = over.get_center()
	# Q21 default: type_search is off, Shift+W / Shift+Tab / letters do not focus search.
	check(not CraftingPanel.type_search and crafting.search.focus_mode == Control.FOCUS_CLICK,
		"Q21: type_search defaults off and search uses FOCUS_CLICK")
	await letter.call(KEY_I, "i")
	await letter.call(KEY_W, "W", true)
	await letter.call(KEY_TAB, "", true)
	check(crafting.search.text == "" and not crafting.search.has_focus(),
		"Q21: letters, Shift+W and Shift+Tab over crafting do not focus search by default: '%s'" % crafting.search.text)
	# Explicit focus_search (Ctrl+F) works and Enter still releases focus with type_search off.
	crafting.focus_search()
	await get_tree().process_frame
	await letter.call(KEY_I, "i")
	var focused_explicit: bool = crafting.search.visible and crafting.search.has_focus() and crafting.search.text == "i"
	key(KEY_ENTER)
	await get_tree().process_frame
	check(focused_explicit and not crafting.search.has_focus() and crafting.search.text == "i",
		"Q21: focus_search focuses search and Enter releases focus even with type_search off (%s)" % [focused_explicit])
	crafting.search.text = ""
	crafting.search.visible = false
	crafting._fill_grid()
	# --type-search=on restores type-to-search while still ignoring Shift.
	CraftingPanel.type_search = true
	ui._hover_at = Vector2(1, 1) if not over.has_point(Vector2(1, 1)) else get_viewport().get_visible_rect().size - Vector2(1, 1)
	await letter.call(KEY_I, "i")
	check(crafting.search.text == "" and not crafting.search.has_focus(), "I4: a letter with the mouse over the world isn't a search")
	ui._hover_at = over.get_center()
	await letter.call(KEY_E, "e")
	await letter.call(KEY_W, "w")
	await letter.call(KEY_I, "I", true)
	check(crafting.search.text == "" and not crafting.search.has_focus(),
		"I4/Q21: E, W and Shift+I over the crafting tab do not start search: '%s'" % crafting.search.text)
	await letter.call(KEY_I, "i")
	var started: bool = crafting.search.visible and crafting.search.has_focus() and crafting.search.text == "i"
	await letter.call(KEY_R, "r")
	check(started and crafting.search.text == "ir" and crafting.search.has_focus(),
		"I4: --type-search=on: a letter over the crafting tab starts its search, the next keys go on in it: '%s'" % crafting.search.text)
	key(KEY_ENTER)
	await get_tree().process_frame
	check(not crafting.search.has_focus() and crafting.search.text == "ir" and crafting.search.visible, "I4: Enter leaves the search field, its text kept (2.1.7)")
	# Another text field (the chat's) has the keys: the letter is its.
	var other := LineEdit.new()
	ui.add_child(other)
	other.grab_focus()
	await letter.call(KEY_G, "g")
	check(other.text == "g" and crafting.search.text == "ir" and not crafting.search.has_focus(), "I4: typing in another text field doesn't start the search")
	other.queue_free()
	await get_tree().process_frame
	crafting.search.text = ""
	crafting.search.visible = false
	crafting._fill_grid()
	ui.close_all()
	await get_tree().process_frame
	# The recipe chooser (an assembler with no recipe): its own search.
	var screen: MachineScreen = hud.screen
	screen.request(607, {"t": "open", "u": 607, "p": 0, "x": 0, "y": 0})
	screen.handle({"t": "gui", "u": 607, "p": 0, "kind": "crafter", "inv": {}, "recipe": "", "rl": ["iron-gear-wheel", "inserter"]})
	screen._picking = true
	screen._rebuild_now()
	await get_tree().process_frame
	await get_tree().process_frame
	sent()
	var box: LineEdit = screen.find_child("ChooserSearch", true, false)
	check(box != null and box.focus_mode == Control.FOCUS_CLICK, "Q21: ChooserSearch uses FOCUS_CLICK")
	ui._hover_at = screen.get_global_rect().get_center()
	await letter.call(KEY_G, "g")
	var chose: bool = box != null and box.visible and box.has_focus() and box.text == "g" and str(screen.get_meta("chooser_search", "")) == "g"
	key(KEY_ENTER)
	await get_tree().process_frame
	check(chose and box != null and not box.has_focus() and box.text == "g", "I4: a letter over the recipe chooser starts its search; Enter leaves it (%s)" % [chose])
	if box != null:
		box.text = ""
		box.text_changed.emit("")
	screen.close()
	CraftingPanel.type_search = type_search_was
	ui._hover_at = hover_was
	ui._hovering = hovering_was
	await get_tree().process_frame
	sent()


## The owner's ninth play-test list: the hand refilled after a Ctrl+click (J3), the character
## window's Crafting and Logistics tabs, Logistics only once researched (J7, J8), the inventory
## sorting itself (J12), a long crafting queue's "+N" (J13), the recipe tooltip in an assembler's
## chooser and its red lines (J14, J16), and the technology screen opening on its technology (J17).


func _ninth_list(hud: Hud, player: Node) -> void:
	var ui = hud.ui
	var m = ui.model
	var screen: MachineScreen = hud.screen
	screen.close()
	ui.close_all()
	ui.hand = {}
	player.cursor_item = ""
	await get_tree().process_frame
	sent()
	var row10 := func(first: Array) -> Array:
		var out: Array = first.duplicate()
		while out.size() < 10:
			out.append(0)
		return out

	# --- J3: a Ctrl+click that empties the hand takes the next stack into it ------------------------
	m.handle({"t": "slots", "l": {"main": row10.call([["coal", 50], ["iron-plate", 100], ["coal", 30]])}})
	ui.toggle_inventory()
	click_main(ui, 1)
	await get_tree().process_frame
	ui.close_all()
	check(player.cursor_item == "coal" and ui.hand.get("index") == 1 and ui.held_slot() == 1, "J3: a stack of coal in the hand, from slot 1")
	ui.fast_transfer_sent("coal", Vector3.ZERO)
	m.handle({"t": "slots", "l": {"main": row10.call([0, ["iron-plate", 100], ["coal", 30]])}})
	await get_tree().process_frame
	check(player.cursor_item == "coal" and ui.hand.get("index") == 3 and ui.hand_count() == 30 and ui.held_slot() == 3,
		"J3: the Ctrl+click emptied it: the next stack of coal comes into the hand (%s, %d)" % [ui.hand, ui.hand_count()])
	ui.fast_transfer_sent("coal", Vector3.ZERO)
	m.handle({"t": "slots", "l": {"main": row10.call([0, ["iron-plate", 100], 0])}})
	await get_tree().process_frame
	check(player.cursor_item == "" and ui.hand.is_empty(), "J3: with no coal left the hand empties (no ghost cursor, I1)")

	# --- J7, J8: Crafting and Logistics tabs, Logistics once researched -----------------------------
	var w = ui.window
	m.char_logistics = false
	m.logistics_changed.emit()
	w.show_tab("Crafting")
	ui.toggle_inventory()
	await get_tree().process_frame
	check(not w._tabs_row.visible and w._crafting_caption.visible and w._crafting_caption.text == "Crafting"
		and w._crafting.is_visible_in_tree(), "J8: before the research the right half is Crafting alone, under its title")
	w.show_tab("Logistics")
	check(w.current_tab() == "Crafting" and not w._logistics.is_visible_in_tree(), "J8: and has no Logistics tab to open")
	m.handle({"t": "clog", "on": 1, "trash": 0, "l": [["iron-plate", 100, -1]]})
	await get_tree().process_frame
	check(m.char_logistics and w._tabs_row.is_visible_in_tree() and not w._crafting_caption.visible
		and (w._tab_buttons["Crafting"] as Button).button_pressed and not (w._tab_buttons["Logistics"] as Button).button_pressed,
		"J7: once researched (the bridge's first clog) the title is Factorio's Crafting and Logistics tabs, Crafting chosen")
	var crafting_size: Vector2 = w._crafting_frame.get_combined_minimum_size()
	(w._tab_buttons["Logistics"] as Button).pressed.emit()
	await get_tree().process_frame
	check(is_equal_approx(w._crafting_frame.get_combined_minimum_size().x, crafting_size.x),
		"J7: both tabs as wide, so switching doesn't move the window (%s, %s)" % [crafting_size, w._crafting_frame.get_combined_minimum_size()])
	check(w.current_tab() == "Logistics" and w._logistics.is_visible_in_tree() and not w._crafting.is_visible_in_tree()
		and (w._tab_buttons["Logistics"] as Button).button_pressed and _find_checkbox(w._logistics, "Personal logistics") != null,
		"J7: the Logistics tab shows the character's logistics in Crafting's place")
	check(w._crafting_frame.is_ancestor_of(w._logistics) and w.get("_logistics_frame") == null,
		"J7: on the right half, not a part of its own between the inventory and crafting")
	w.focus_search()
	check(w.current_tab() == "Crafting" and w._crafting.is_visible_in_tree(), "J7: Ctrl+F goes back to Crafting for its search")
	w._crafting.search.text = ""
	w._crafting.search.visible = false
	w._crafting.search.release_focus()
	ui.close_all()

	# --- J12: the main inventory sorts itself -----------------------------------------------------
	ui.auto_sort = true
	ui._sort_hold_until = 0
	ui._sort_due = false
	ui._sort_pending = false
	var sorts := func() -> Array: return sent().filter(func(c: Dictionary) -> bool: return c.get("t") == "sort")
	sent()
	m.handle({"t": "slots", "l": {"main": row10.call([["iron-plate", 10], 0, ["coal", 5]])}})
	ui._sort_sent_ms = -100000
	await get_tree().process_frame
	var asked: Array = sorts.call()
	check(asked.size() == 1 and asked[0].get("inv") == "main", "J12: the inventory changed with no window open: the bridge is asked to sort it")
	m.handle({"t": "slots", "l": {"main": row10.call([["coal", 5], ["iron-plate", 10]])}})  # its answer
	ui._sort_sent_ms = -100000
	await get_tree().process_frame
	check(sorts.call().is_empty(), "J12: the sorted answer asks for nothing more")
	ui.toggle_inventory()
	m.handle({"t": "slots", "l": {"main": row10.call([0, ["iron-plate", 10], 0, 0, ["coal", 5]])}})
	ui._sort_sent_ms = -100000
	await get_tree().process_frame
	check(sorts.call().size() == (0 if Switches.has("--auto-sort-open=old") else 1),
		"J12: inventory sorts even while the window is open (unless --auto-sort-open=old)")
	ui.close_all()
	await get_tree().process_frame
	m.handle({"t": "slots", "l": {"main": row10.call([["coal", 5], ["iron-plate", 10]])}})
	ui.toggle_inventory()
	click_main(ui, 1)
	ui.close_all()
	m.handle({"t": "slots", "l": {"main": row10.call([["coal", 5], ["iron-plate", 10], 0, ["wood", 4]])}})
	ui._sort_sent_ms = -100000
	await get_tree().process_frame
	check(player.cursor_item == "coal" and sorts.call().is_empty(), "J12: not while the hand holds one of its stacks (sorting would move it)")
	ui.clear_cursor()
	ui._sort_sent_ms = -100000
	await get_tree().process_frame
	check(sorts.call().size() == 1, "J12: and once the hand is empty again")
	# Bug #19: a sort answer that still has a gap re-triggers sorting if counts match.
	m.handle({"t": "slots", "l": {"main": row10.call([["coal", 5], 0, ["iron-plate", 10], ["wood", 4]])}})
	ui._sort_sent_ms = -100000
	await get_tree().process_frame
	check(sorts.call().size() == 1, "#19: a sort answer with a gap still schedules a re-sort")
	# A5: nor while a window writes a blueprint back to its slot, new contents are selected for one, or a new one is on its way.
	var in_use := {
		"a blueprint's window": [func() -> void: ui.planners.edit({"blueprint": {"item": "blueprint", "entities": [{"entity_number": 1, "name": "wooden-chest", "position": {"x": 0.5, "y": 0.5}}]}},
			{"kind": "slot", "slot": 4}),
			func() -> void: ui.planners.bp_window.close()],
		"a new blueprint on its way": [func() -> void: ui.hold_sorting(), func() -> void: ui._sort_hold_until = 0],
	}
	for what: String in in_use:
		m.handle({"t": "slots", "l": {"main": row10.call([["coal", 5], ["iron-plate", 10], ["wood", 4]])}})
		in_use[what][0].call()
		sent()
		ui._sort_due = true
		ui._sort_pending = false
		ui._sort_sent_ms = -100000
		ui._auto_sort()
		var held_back: bool = sorts.call().is_empty()
		in_use[what][1].call()
		ui._auto_sort()
		check(held_back and sorts.call().size() == 1, "A5: no sorting under %s, and at once after it" % what)
	ui._sort_pending = false
	ui._sort_due = false
	ui.auto_sort = false

	# --- Batch 3 C12: All-inventory auto-sort (trash, chest, cargo, trunk) ------------------------
	check(bool(Settings.DEFAULTS["interface"].get("auto_sort_inventory", false))
		and bool(Settings.DEFAULTS["interface"].get("auto_sort_containers", false)),
		"C12: Settings defaults enable auto_sort_inventory and auto_sort_containers")
	var was_auto_containers: bool = ui.auto_sort_containers
	ui.auto_sort_containers = true
	ui._trash_sent_ms = -100000
	m.handle({"t": "slots", "l": {"main": row10.call([["iron-plate", 5]]), "trash": [0, ["wood", 3]]}})
	await get_tree().process_frame
	var trash_sorts: Array = sorts.call().filter(func(c: Dictionary) -> bool: return str(c.get("inv", "")) == "trash")
	check(trash_sorts.size() == 1, "C12: character trash gap triggers sort inv='trash': %s" % [trash_sorts])
	ui.screen.request(520, {"t": "open", "u": 520, "p": 0, "x": 0, "y": 0})
	ui.screen.handle({"t": "gui", "u": 520, "p": 0, "kind": "container", "name": "wooden-chest",
		"inv": {"chest": {}}, "slots": {"chest": [0, ["iron-plate", 4]]}})
	await get_tree().process_frame
	var chest_sorts: Array = sorts.call().filter(func(c: Dictionary) -> bool: return str(c.get("inv", "")) == "chest" and int(c.get("u", 0)) == 520)
	check(chest_sorts.size() == 1, "C12: open chest gap triggers sort inv='chest': %s" % [chest_sorts])
	ui.screen.request(521, {"t": "open", "u": 521, "p": 0, "x": 0, "y": 0})
	ui.screen.handle({"t": "gui", "u": 521, "p": 0, "kind": "train", "name": "cargo-wagon",
		"inv": {"cargo": {}}, "slots": {"cargo": [0, ["coal", 4]]}, "bar": 2})
	await get_tree().process_frame
	var cargo_sorts: Array = sorts.call().filter(func(c: Dictionary) -> bool: return str(c.get("inv", "")) == "cargo" and int(c.get("u", 0)) == 521)
	check(cargo_sorts.size() == 1, "C12: open cargo-wagon gap triggers sort inv='cargo': %s" % [cargo_sorts])
	ui.screen.request(522, {"t": "open", "u": 522, "p": 0, "x": 0, "y": 0})
	ui.screen.handle({"t": "gui", "u": 522, "p": 0, "kind": "vehicle", "name": "car",
		"inv": {"trunk": {}}, "slots": {"trunk": [0, ["stone", 2]]}})
	await get_tree().process_frame
	var trunk_sorts: Array = sorts.call().filter(func(c: Dictionary) -> bool: return str(c.get("inv", "")) == "trunk" and int(c.get("u", 0)) == 522)
	check(trunk_sorts.size() == 1, "C12: open car trunk gap triggers sort inv='trunk': %s" % [trunk_sorts])
	ui.auto_sort_containers = false
	m.handle({"t": "slots", "l": {"main": row10.call([["iron-plate", 5]]), "trash": [0, ["coal", 2]]}})
	ui.screen.handle({"t": "gui", "u": 520, "p": 0, "kind": "container", "name": "wooden-chest",
		"inv": {"chest": {}}, "slots": {"chest": [0, ["copper-plate", 4]]}})
	await get_tree().process_frame
	check(sorts.call().is_empty(), "C12: auto_sort_containers=false suppresses container and trash auto-sorts")
	ui.screen.close()
	ui.auto_sort_containers = was_auto_containers

	# --- Batch 3 C2: 1 s orange new-item slot flash preserved across sort & --inv-slot-flash=off --
	var fm := UiModel.new()
	fm.set_inventory_slots([["iron-plate", 5], 0, 0, 0], 4)
	var first_load_hl := fm.main_highlight_until(1)
	fm.set_inventory_slots([["iron-plate", 5], 0, ["copper-plate", 3], 0], 4)
	var added_hl := fm.main_highlight_until(3)
	fm.set_inventory_slots([["copper-plate", 3], ["iron-plate", 5], 0, 0], 4)
	var sorted_new_hl := fm.main_highlight_until(1)
	var sorted_old_hl := fm.main_highlight_until(3)
	check(first_load_hl == 0 and added_hl > 0 and sorted_new_hl > 0 and sorted_old_hl == 0,
		"C2: new item flashes 1s and flash moves with stack across sort (init=%d add=%d moved=%d old=%d)" % [first_load_hl, added_hl, sorted_new_hl, sorted_old_hl])
	var hl_slot := Slot.new()
	var was_flash := Slot.slot_flash
	Slot.slot_flash = true
	hl_slot.set_highlight(Time.get_ticks_msec() + 900)
	var flash_on := hl_slot.highlight_until > 0 and hl_slot.is_processing()
	Slot.slot_flash = false
	hl_slot.set_highlight(Time.get_ticks_msec() + 900)
	var flash_off := hl_slot.highlight_until == 0
	check(flash_on and flash_off, "C2: Slot.set_highlight honours --inv-slot-flash=off (%s, %s)" % [flash_on, flash_off])
	Slot.slot_flash = was_flash
	hl_slot.free()

	# --- Batch 2 #1: UI item move/pickup SFX & --inv-move-sfx=off -------------------------------
	const Sfx := preload("res://scripts/fx/sfx.gd")
	var sfx_stub_script := GDScript.new()
	sfx_stub_script.source_code = "extends Node\nvar played := []\nfunc play_flat(path: String, volume: float, kind := \"\", bus := \"UI\") -> void:\n\tplayed.append([path, volume, kind, bus])\n"
	sfx_stub_script.reload()
	var sfx_stub: Node = sfx_stub_script.new()
	var was_sfx = Sfx.instance
	var was_move_sfx := FactorioUi.inv_move_sfx
	Sfx.instance = sfx_stub
	FactorioUi.inv_move_sfx = true
	m.handle({"t": "slots", "l": {"main": row10.call([["iron-plate", 10], 0, 0])}})
	ui.toggle_inventory()
	await get_tree().process_frame
	sfx_stub.played.clear()
	ui._on_character_slot("main", 1, MOUSE_BUTTON_LEFT, false, false)
	var pick_sfx_count: int = sfx_stub.played.size()
	ui._on_character_slot("main", 2, MOUSE_BUTTON_LEFT, false, false)
	var put_sfx_count: int = sfx_stub.played.size() - pick_sfx_count
	ui._on_character_slot("main", 1, MOUSE_BUTTON_LEFT, false, false)
	sfx_stub.played.clear()
	ui.clear_cursor()
	var clear_sfx_count: int = sfx_stub.played.size()
	FactorioUi.inv_move_sfx = false
	sfx_stub.played.clear()
	ui._on_character_slot("main", 2, MOUSE_BUTTON_LEFT, false, false)
	ui._on_character_slot("main", 1, MOUSE_BUTTON_LEFT, false, false)
	var off_sfx_count: int = sfx_stub.played.size()
	check(pick_sfx_count >= 1 and put_sfx_count >= 1 and clear_sfx_count >= 1 and off_sfx_count == 0,
		"B2#1: inventory pick/move/clear play UI SFX and --inv-move-sfx=off silences them (pick=%d put=%d clear=%d off=%d)" % [pick_sfx_count, put_sfx_count, clear_sfx_count, off_sfx_count])
	FactorioUi.inv_move_sfx = was_move_sfx
	Sfx.instance = was_sfx
	sfx_stub.free()
	ui.clear_cursor()
	ui.close_all()
	sent()

	# --- Bug #4 + Batch 2 #6/#7/#8: LimitButton clear-and-reselect, hover preview, Esc/RMB, barred move ---
	var chest_slots := []
	for i in 10:
		chest_slots.append({})
	m.handle({"t": "slots", "l": {"main": row10.call([["iron-plate", 5], ["copper-plate", 5], ["coal", 5]])}})
	ui.screen.request(501, {"t": "open", "u": 501, "p": 0, "x": 0, "y": 0})
	ui.screen.handle({"t": "gui", "u": 501, "p": 0, "kind": "container", "name": "wooden-chest",
		"inv": {"chest": {}}, "slots": {"chest": chest_slots}, "bar": 2})
	await get_tree().process_frame
	var limit_btn := ui.screen.find_child("LimitButton", true, false) as Slot
	var chest_grid_node := limit_btn.get_parent() if limit_btn != null else null
	check(limit_btn != null and chest_grid_node != null and chest_grid_node.get_child(10) == limit_btn,
		"#4: container LimitButton is placed after the last slot (index 10), not at bar=2")
	sent()
	if limit_btn != null:
		limit_btn.clicked.emit(MOUSE_BUTTON_LEFT, false)
		var first_bar_cmds: Array = sent().filter(func(c: Dictionary) -> bool: return c.get("t") == "set_bar")
		check(ui.screen._setting_bar and first_bar_cmds.size() == 1 and int(first_bar_cmds[0].get("n", -1)) == 10,
			"#4 + B2#8: first LMB on LimitButton with bar=2 clears to 10 immediately AND enters bar-setting mode: %s" % [first_bar_cmds])
		# B2#7: live mouse-hover red barred preview and Esc / RMB cancel (re-fetch grid after _rebuild_now).
		var grid_fn := func() -> Control:
			var lb := ui.screen.find_child("LimitButton", true, false) as Slot
			return lb.get_parent() if lb != null else null
		var g_hover: Control = grid_fn.call()
		ui.screen.set_bar_hover(4)
		var prev_ok: bool = g_hover != null and not (g_hover.get_child(2) as Slot).blocked and (g_hover.get_child(3) as Slot).blocked
		var esc := InputEventKey.new()
		esc.pressed = true
		esc.physical_keycode = KEY_ESCAPE
		ui.screen._unhandled_key_input(esc)
		var g_esc: Control = grid_fn.call()
		var esc_ok: bool = not ui.screen._setting_bar and g_esc != null and not (g_esc.get_child(3) as Slot).blocked
		check(prev_ok and esc_ok, "B2#7: live hover previews red barred slots and Esc cancels without changing limit (%s, %s)" % [prev_ok, esc_ok])
		var limit_btn2 := ui.screen.find_child("LimitButton", true, false) as Slot
		if limit_btn2 != null:
			limit_btn2.clicked.emit(MOUSE_BUTTON_LEFT, false)
		ui.screen.set_bar_hover(6)
		var g_rmb: Control = grid_fn.call()
		if g_rmb != null:
			(g_rmb.get_child(5) as Slot).clicked.emit(MOUSE_BUTTON_RIGHT, false)
		check(not ui.screen._setting_bar and sent().filter(func(c: Dictionary) -> bool: return c.get("t") == "set_bar").is_empty(),
			"B2#7: RMB cancels bar-setting without sending set_bar")
		# Select limit bar = 4 (clicking slot index 5) and test B2#6 manual move into barred slot 7.
		var limit_btn3 := ui.screen.find_child("LimitButton", true, false) as Slot
		if limit_btn3 != null:
			limit_btn3.clicked.emit(MOUSE_BUTTON_LEFT, false)
		var g_pick: Control = grid_fn.call()
		if g_pick != null:
			(g_pick.get_child(4) as Slot).clicked.emit(MOUSE_BUTTON_LEFT, false)
		var pick_bar_cmds: Array = sent().filter(func(c: Dictionary) -> bool: return c.get("t") == "set_bar")
		var g_barred: Control = grid_fn.call()
		check(not ui.screen._setting_bar and pick_bar_cmds.size() == 1 and int(pick_bar_cmds[0].get("n", -1)) == 4
			and g_barred != null and (g_barred.get_child(5) as Slot).blocked,
			"B2#7: clicking slot 5 sets bar=4 and marks slots 5+ blocked: %s" % [pick_bar_cmds])
		ui._on_character_slot("main", 1, MOUSE_BUTTON_LEFT, false, false)
		sent()
		if g_barred != null:
			(g_barred.get_child(6) as Slot).clicked.emit(MOUSE_BUTTON_LEFT, false)
		var barred_moves: Array = sent().filter(func(c: Dictionary) -> bool: return c.get("t") == "move" and str(c.get("to", "")) == "chest" and int(c.get("ti", 0)) == 7)
		check(barred_moves.size() == 1, "B2#6: manual click into barred chest slot 7 sends move command: %s" % [barred_moves])
		ui.clear_cursor()
		sent()

	# --- Bug #11: Shift+LMB drag transfers multiple same-side slots without Godot DnD ---
	var test_slot := Slot.new()
	test_slot.drag_item = "iron-plate"
	Slot.spreading = false
	check(test_slot._get_drag_data(Vector2.ZERO) != null, "#11: normal slot drag returns preview")
	Slot.spreading = true
	check(test_slot._get_drag_data(Vector2.ZERO) == null, "#11: Slot.spreading suppresses Godot DnD hijack")
	Slot.spreading = false
	test_slot.free()
	m.handle({"t": "slots", "l": {"main": row10.call([["iron-plate", 5], ["copper-plate", 5], ["coal", 5]])}})
	ui.toggle_inventory()
	await get_tree().process_frame
	sent()
	ui._on_character_slot("main", 1, MOUSE_BUTTON_LEFT, true, false)
	var s2 := Slot.new()
	s2.slot_role = "main"
	s2.slot_index = 2
	var s3 := Slot.new()
	s3.slot_role = "main"
	s3.slot_index = 3
	var s_opp := Slot.new()
	s_opp.slot_role = "chest"
	s_opp.slot_index = 1
	ui._shift_drag_to(s2)
	ui._shift_drag_to(s2)  # duplicate visit ignored
	ui._shift_drag_to(s3)
	ui._shift_drag_to(s_opp)  # opposite side ignored
	ui._end_shift_drag()
	var xfers: Array = sent().filter(func(c: Dictionary) -> bool: return c.get("t") == "xfer")
	check(xfers.size() == 3 and xfers.map(func(c: Dictionary) -> int: return int(c.get("fi", 0))) == [1, 2, 3],
		"#11: Shift+LMB drag transfers each same-side slot once and ignores opposite side: %s" % [xfers])
	for n in [s2, s3, s_opp]:
		n.free()
	ui.close_all()
	await get_tree().process_frame

	# --- Bug #13: clickable inserter hand and transport-belt lane slots ---
	ui.screen.request(502, {"t": "open", "u": 502, "p": 0, "x": 0, "y": 0})
	ui.screen.handle({"t": "gui", "u": 502, "p": 0, "kind": "inserter", "name": "inserter", "ins": {"h": ["iron-plate", 2]}})
	await get_tree().process_frame
	var ins_hand := ui.screen.find_child("Hand", true, false) as Slot
	check(ins_hand != null and ins_hand.slot_role == "hand" and ins_hand.slot_index == 1 and ins_hand.item == "iron-plate",
		"#13: inserter Hand slot has role=hand, index=1, item=iron-plate")
	sent()
	if ins_hand != null:
		ins_hand.clicked.emit(MOUSE_BUTTON_LEFT, true)
	var hand_xfers: Array = sent().filter(func(c: Dictionary) -> bool: return c.get("t") == "xfer" and c.get("from") == "hand")
	check(hand_xfers.size() == 1 and int(hand_xfers[0].get("u", 0)) == 502,
		"#13: Shift+click on inserter Hand emits xfer from=hand: %s" % [hand_xfers])
	var had_screen_protos: Variant = ui.screen.protos
	if ui.screen.protos == null:
		ui.screen.protos = ProtoDB.new()
	if ui.screen.protos.entities_by_name.get("transport-belt") == null:
		ui.screen.protos.add_entities([[503, "transport-belt", "transport-belt", -0.5, -0.5, 0.5, 0.5, 100, 140, 200, 1, 1]])
	var belt_proto: ProtoDB.EntityProto = ui.screen.protos.entities_by_name.get("transport-belt")
	var belt_pid: int = belt_proto.id if belt_proto != null else 0
	ui.screen.request(503, {"t": "open", "u": 503, "p": belt_pid, "x": 0, "y": 0})
	ui.screen.handle({"t": "gui", "u": 503, "p": belt_pid, "kind": "other", "name": "transport-belt",
		"bl": [[{"name": "iron-plate", "count": 1}], [{"name": "copper-plate", "count": 1}]]})
	await get_tree().process_frame
	var b1 := ui.screen.find_child("belt_1_1", true, false) as Slot
	var b2 := ui.screen.find_child("belt_2_1", true, false) as Slot
	check(b1 != null and b1.item == "iron-plate" and b2 != null and b2.item == "copper-plate",
		"#13: transport-belt screen populates clickable lane slots from gui.bl")
	sent()
	if b2 != null:
		b2.clicked.emit(MOUSE_BUTTON_LEFT, true)
	var belt_xfers: Array = sent().filter(func(c: Dictionary) -> bool: return c.get("t") == "xfer" and c.get("from") == "belt_2")
	check(belt_xfers.size() == 1 and int(belt_xfers[0].get("u", 0)) == 503,
		"#13: Shift+click on belt_2_1 emits xfer from=belt_2: %s" % [belt_xfers])
	ui.close_all()
	ui.screen.protos = had_screen_protos
	await get_tree().process_frame

	# --- Bug #9: fluid/machine-only recipes appear in crafting tab with hand=false and refuse hand craft ---
	var had_hc: Array = m.hand_categories.duplicate()
	var had_rdet: Array = m._rdet.duplicate()
	m.handle({"t": "rdet", "part": 1, "parts": 1, "hc": ["crafting"], "l": [
		["iron-gear-wheel", 0.5, ["crafting"], "intermediate-products", "d", "intermediate-product", "a", "a", [["item", "iron-plate", 2]], [["item", "iron-gear-wheel", 1]]],
		["oil-processing", 5.0, ["oil-processing"], "intermediate-products", "d", "fluid-recipes", "a", "b", [["fluid", "crude-oil", 100]], [["fluid", "petroleum-gas", 55]]],
	]})
	var oil_rec: Dictionary = m.recipe("oil-processing")
	var gear_rec: Dictionary = m.recipe("iron-gear-wheel")
	check(not oil_rec.is_empty() and not bool(oil_rec.get("hand", true)) and bool(gear_rec.get("hand", false)),
		"#9: rdet.hc marks hand=true for crafting and hand=false for oil-processing")
	ui.toggle_inventory()
	await get_tree().process_frame
	var find_slot_by_item := func(root_n: Node, target_item: String) -> Slot:
		var stack_q: Array = [root_n]
		while not stack_q.is_empty():
			var n: Node = stack_q.pop_back()
			if n is Slot and (str(n.get_meta("recipe", "")) == target_item or (n as Slot).item == target_item):
				return n as Slot
			for ch in n.get_children():
				stack_q.append(ch)
		return null
	var oil_slot: Slot = find_slot_by_item.call(ui.window, "oil-processing")
	check(oil_slot != null and oil_slot.ghost and oil_slot.count == -1,
		"#9: machine-only recipe appears in crafting panel as ghost with no count")
	sent()
	if oil_slot != null:
		oil_slot.clicked.emit(MOUSE_BUTTON_LEFT, false)
	check(sent().filter(func(c: Dictionary) -> bool: return c.get("t") == "craft").is_empty(),
		"#9: clicking machine-only recipe sends no craft command")
	ui.close_all()
	await get_tree().process_frame
	m.hand_categories = had_hc
	m._rdet = had_rdet
	m._apply_recipe_details()

	# --- J13: a crafting queue longer than its row ------------------------------------------------
	var q = ui.craft_queue
	var root: Control = hud.get_child(0)  # laid out at 1280x720, as _layout does
	root.anchor_right = 0.0
	root.anchor_bottom = 0.0
	root.size = Vector2(1280, 720)
	var many: Array = []
	for i in 30:
		many.append([i + 1, "iron-gear-wheel", 1, 0])
	m.handle({"t": "cq", "pr": 0, "l": many})
	await get_tree().process_frame
	await get_tree().process_frame
	var fit: int = q._fit
	var shown: int = q._slots.filter(func(s: Slot) -> bool: return s.visible).size()
	var rest := 30 - (fit - 1)
	check(fit >= 2 and fit < 30 and shown == fit - 1 and q.more_button.visible and q.more_button.text == "+%d" % rest,
		"J13: the row holds what fits (%d), ending in \"+%d\": %d shown, %s" % [fit, rest, shown, q.more_button.text])
	check(q.get_global_rect().end.x <= ui.quickbar.frame.get_global_rect().position.x + 0.5, "J13: the row stays clear of the quickbar")
	check(not q.more_panel.visible, "J13: the rest stays shut until asked for")
	# The headless window is too small to move the mouse there: the button is told it is entered, as
	# the viewport does.
	q.more_button.notification(Control.NOTIFICATION_MOUSE_ENTER)
	await get_tree().process_frame
	check(q.more_panel.visible, "J13: the mouse on \"+N\" opens the rest")
	q.more_button.notification(Control.NOTIFICATION_MOUSE_EXIT)
	await get_tree().process_frame
	check(not q.more_panel.visible, "J13: and moving away shuts it")
	q.more_button.button_pressed = true
	await get_tree().process_frame
	var panel_rect: Rect2 = q.more_panel.get_global_rect()
	var rows: int = ceili(rest / float(fit))
	var lowest: Control = q.more_panel.get_child(rows - 1)
	var first_rest: Slot = lowest.get_child(0)
	check(q.pinned and q.more_panel.visible and absf(panel_rect.end.y - q.get_global_rect().position.y) <= 1.0
		and q._more_slots.filter(func(s: Slot) -> bool: return s.visible).size() == rest and int(first_rest.get_meta("index", 0)) == fit,
		"J13: a click holds the rest open upwards over the row, the next entry (%d) nearest it: %s over %s" % [fit, panel_rect, q.get_global_rect()])
	first_rest.clicked.emit(MOUSE_BUTTON_LEFT, false)
	var cancel := sent_one("cancel_craft")
	check(int(cancel.get("i", 0)) == fit and int(cancel.get("n", 0)) == 1, "J13: a craft held open there is cancelled by a click: %s" % cancel)
	m.handle({"t": "cq", "pr": 0, "l": [[1, "iron-gear-wheel", 1, 0]]})
	await get_tree().process_frame
	check(not q.more_button.visible and not q.more_panel.visible and not q.pinned, "J13: a queue that fits its row has no \"+N\" and nothing held open")
	m.handle({"t": "cq", "pr": 0, "l": []})
	root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	# --- J16: which lines of a recipe's tooltip are red ---------------------------------------------
	m.set_recipe_details([
		{"name": "iron-gear-wheel", "energy": 0.5, "ingredients": [["iron-plate", 2]], "products": [["iron-gear-wheel", 1]]},
		{"name": "copper-cable", "energy": 0.5, "ingredients": [["copper-plate", 1]], "products": [["copper-cable", 2]]},
		{"name": "electronic-circuit", "energy": 0.5, "ingredients": [["iron-plate", 1], ["copper-cable", 3]], "products": [["electronic-circuit", 1]]},
		{"name": "inserter", "energy": 0.5, "ingredients": [["electronic-circuit", 1], ["iron-gear-wheel", 1], ["iron-plate", 1]],
			"products": [["inserter", 1]]}])
	var red := func(lines: Array) -> Array:
		return lines.filter(func(l: Array) -> bool: return l.size() > 2 and l[2] is Color and (l[2] as Color).is_equal_approx(Kit.RED_TEXT)).map(
			func(l: Array) -> String: return str(l[0]))
	m.set_inventory_slots([["iron-plate", 4], ["copper-plate", 2]], 10)
	var tip: Array = CraftingPanel.recipe_tip_lines(m, m.recipe("inserter"))
	var texts: Array = tip.map(func(l: Array) -> String: return str(l[0]))
	check(red.call(tip).is_empty() and texts.has("1 × Electronic circuit") and texts.has("1 × Iron gear wheel") and texts.has("4 × Iron plate"),
		"J16: ingredients craftable from the plates held aren't red; Total raw has all it needs: %s" % [texts])
	m.set_inventory_slots([["iron-plate", 3], ["copper-plate", 2]], 10)
	tip = CraftingPanel.recipe_tip_lines(m, m.recipe("inserter"))
	check(red.call(tip) == ["0/1 × Iron plate", "3/4 × Iron plate"],
		"J16: the plates go to the circuit and the gear first: the plate itself is red (have/need), and Total raw's plates: %s" % [red.call(tip)])
	m.set_inventory_slots([["copper-plate", 2]], 10)
	tip = CraftingPanel.recipe_tip_lines(m, m.recipe("electronic-circuit"))
	check(red.call(tip) == ["0/1 × Iron plate", "0/1 × Iron plate"],
		"J16: cable made from the copper held isn't red; the missing plate is, and in Total raw: %s" % [red.call(tip)])

	# --- J14: an assembler's recipe chooser has Factorio's recipe tooltip ---------------------------
	m.handle({"t": "pedia", "kind": "recipe", "name": "plastic-bar", "found": 1,
		"d": {"ing": [["fluid", "petroleum-gas", 20], ["item", "coal", 1]], "prod": [["item", "plastic-bar", 2]], "time": 1}})
	screen.request(606, {"t": "open", "u": 606, "p": 0, "x": 0, "y": 0})
	sent()
	screen.handle({"t": "gui", "u": 606, "p": 0, "kind": "crafter", "inv": {}, "recipe": "", "rl": ["plastic-bar", "inserter", "sulfur"]})
	screen._picking = true
	screen._rebuild_now()
	await get_tree().process_frame
	var plastic: Slot = _find_slot_tip(screen, Kit.recipe_name("plastic-bar") + " (Recipe)")
	var plastic_lines: Array = plastic.tip_fn.call() if plastic != null and plastic.tip_fn.is_valid() else []
	var ptexts: Array = plastic_lines.map(func(l: Array) -> String: return str(l[0]))
	check(ptexts.has("Ingredients:") and ptexts.has("20 × Petroleum gas") and ptexts.has("1 × Coal") and ptexts.has("Products:")
		and ptexts.has("2 × Plastic bar") and ptexts.any(func(t: String) -> bool: return t.ends_with("Crafting time"))
		and red.call(plastic_lines).is_empty() and plastic._make_custom_tooltip("") != null,
		"J14: a recipe in the chooser has Factorio's recipe tooltip from its Factoriopedia page: %s" % [ptexts])
	var ins: Slot = _find_slot_tip(screen, Kit.recipe_name("inserter") + " (Recipe)")
	var itexts: Array = (ins.tip_fn.call() as Array).map(func(l: Array) -> String: return str(l[0])) if ins != null else []
	check(itexts.has("Total raw:") and itexts.has("1 × Electronic circuit") and not itexts.any(func(t: String) -> bool: return t.contains("/")),
		"J14: a hand recipe's from its details, with Total raw, nothing red (an assembler doesn't craft from the inventory): %s" % [itexts])
	var sulfur: Slot = _find_slot_tip(screen, Kit.recipe_name("sulfur") + " (Recipe)")
	if sulfur != null:
		sulfur.mouse_entered.emit()
	var pages := sent().filter(func(c: Dictionary) -> bool: return c.get("t") == "pedia" and c.get("kind") == "recipe")
	var asked_page: Dictionary = pages[0] if pages.size() == 1 else {}
	check(asked_page.get("name") == "sulfur",
		"J14: a recipe not known yet: its page is asked for as the mouse comes on it: %s" % asked_page)
	screen.close()
	sent()

	# --- J17: the technology screen opens on its technology, scrolled to it -------------------------
	var chain: Array = []
	for i in 12:
		chain.append(["t%d" % i, "a%02d" % i, [] if i == 0 else ["t%d" % (i - 1)], [["automation-science-pack", 1]], 10, 10,
			2 if i < 10 else 1, ""])
	m.handle({"t": "techs", "part": 1, "parts": 1, "l": chain})
	m.handle({"t": "rs", "cur": "t11", "pr": 100, "q": []})
	var r = ui.research
	r.selected = "t3"
	var shown_at := func(tech: String) -> bool:
		var s: Control = r._tree_slots.get(tech)
		var view := Rect2(Vector2(r._tree_scroll.scroll_horizontal, r._tree_scroll.scroll_vertical), r._tree_scroll.size)
		return s != null and view.encloses(Rect2(s.position, s.size))
	ui.close_all()
	key(KEY_T)
	for i in 4:
		await get_tree().process_frame
	check(r.is_open() and r.selected == "t11" and r._tree_scroll.scroll_vertical > 0 and shown_at.call("t11"),
		"J17: T opens on the research in progress, the tree scrolled to it, not at its top (%d)" % r._tree_scroll.scroll_vertical)
	m.handle({"t": "rs", "cur": "", "pr": 0, "q": []})
	r.select("t10")
	ui.close_all()
	await get_tree().process_frame
	key(KEY_T)
	for i in 4:
		await get_tree().process_frame
	check(r.selected == "t10" and r._tree_scroll.scroll_vertical > 0 and shown_at.call("t10"),
		"J17: with nothing researched, on the technology looked at last (still to be researched, L9), scrolled to it")
	ui.close_all()
	await get_tree().process_frame
	ui.pedia.open_technology.emit("t6")
	for i in 4:
		await get_tree().process_frame
	check(r.is_open() and r.selected == "t6" and shown_at.call("t6"), "J17: a Factoriopedia link opens it on that technology")
	r.select("t1")
	for i in 3:
		await get_tree().process_frame
	r.select("t11")
	for i in 4:
		await get_tree().process_frame
	check(shown_at.call("t11"), "J17: from a short tree to a technology deep in a tall one: scrolled to it (the old scroll range clamped it)")
	ui.close_all()
	await get_tree().process_frame


## The eleventh list's technology screen. L9: with nothing researched, T opens on the technology looked at
## last only while it is still to be researched; a researched one (the research just finished) gave way to the
## first available and the list opens at its top, not scrolled down to the researched ones (--research-open=last
## as before). L12: Start research / Add to queue on a technology whose prerequisites aren't researched sends
## `research` (the bridge queues the missing ones first), its tooltip naming them; greyed with Factorio's reason
## when a missing one is unlocked by doing its task or the queue's seven can't hold them (--research-chain=off
## greys it as before). The queue's places count Factorio's research_queue, which starts with the research in
## progress (the second in the queue was numbered 3). The owner: such a technology is drawn orange (Factorio's
## conditionally_available_technology_slot) in the list, the tree, the details and the queue, a full queue
## not turning it red; trigger-blocked ones stay red, available yellow, researched green; with
## --research-chain=off none is orange, and --research-orange=factorio keeps Factorio's own rule.


func _research_open_queue(hud: Hud) -> void:
	var ui = hud.ui
	var m = ui.model
	var r = ui.research
	var saved_techs: Dictionary = m.techs.duplicate(true)
	ui.close_all()
	await get_tree().process_frame
	var recs: Array = []
	var pack := [["automation-science-pack", 1]]
	for i in 70:
		recs.append(["r-done-%02d" % i, "z%02d" % i, [], pack, 10, 10, 2, ""])
	recs.append(["r-avail-a", "b1", [], pack, 10, 10, 1, ""])
	recs.append(["r-avail-b", "b2", [], pack, 10, 10, 1, ""])
	recs.append(["r-trigtech", "b3", [], [], 1, 0, 1, "craft-item"])
	recs.append(["r-locked", "c1", ["r-avail-a"], pack, 10, 10, 0, ""])
	recs.append(["r-deep", "c2", ["r-locked", "r-avail-b", "r-done-03"], pack, 10, 10, 0, ""])
	recs.append(["r-needs-trig", "c3", ["r-trigtech"], pack, 10, 10, 0, ""])
	recs.append(["r-trig-locked", "c4", ["r-avail-a"], [], 1, 0, 0, "craft-item"])
	recs.append(["r-past-trig", "c5", ["r-needs-trig"], pack, 10, 10, 0, ""])
	m.handle({"t": "techs", "part": 1, "parts": 1, "l": recs})
	m.handle({"t": "rs", "cur": "", "pr": 0, "q": []})
	key(KEY_T)
	for i in 3:
		await get_tree().process_frame
	r.select("r-done-69")
	for i in 4:
		await get_tree().process_frame
	var scrolled_down: int = r._list_scroll.scroll_vertical
	check(r.is_open() and r.selected == "r-done-69" and scrolled_down > 0,
		"L9: a researched technology selected brings the list down to it (%d)" % scrolled_down)
	ui.close_all()
	await get_tree().process_frame
	key(KEY_T)
	for i in 4:
		await get_tree().process_frame
	check(r.is_open() and r.selected == "r-avail-a" and r._list_scroll.scroll_vertical == 0,
		"L9: with nothing researched, T opens on the first available, not the researched one looked at last, the list at its top (%s, %d)"
		% [r.selected, r._list_scroll.scroll_vertical])
	r.select("r-locked")
	ui.close_all()
	await get_tree().process_frame
	key(KEY_T)
	for i in 4:
		await get_tree().process_frame
	check(r.selected == "r-locked", "L9: one looked at last that is still to be researched stays (J17): %s" % r.selected)
	r.select("r-done-69")
	ui.close_all()
	await get_tree().process_frame
	r.open_on_researched = true
	key(KEY_T)
	for i in 4:
		await get_tree().process_frame
	check(r.selected == "r-done-69" and r._list_scroll.scroll_vertical > 0,
		"L9: --research-open=last opens on the researched one, the list down there, as before")
	r.open_on_researched = false

	# --- L12: queueing a technology whose prerequisites aren't researched ---------------------------
	# Drawn orange where Start research can queue it with what it needs.
	var cond: int = r._slots["r-locked"].CONDITIONAL
	var drawn := func(slots: Dictionary, names: Array) -> Array:
		var out: Array = []
		for t in names:
			out.append(int(slots[t].state) if slots.has(t) else -1)
		return out
	var list_states: Array = drawn.call(r._slots, ["r-locked", "r-deep", "r-needs-trig", "r-trig-locked", "r-past-trig",
		"r-avail-a", "r-trigtech", "r-done-00"])
	check(list_states == [cond, cond, 0, 0, 0, 1, 1, 2],
		"orange in the list for the queueable ones, red behind a trigger technology (and one itself), yellow and green unchanged: %s" % [list_states])
	check(r._slots["r-locked"].theme_type_variation == "FTechConditional" and r._slots["r-needs-trig"].theme_type_variation == "FTechUnavailable"
		and r._slots["r-avail-a"].theme_type_variation == "FTechAvailable" and r._slots["r-done-00"].theme_type_variation == "FTechResearched",
		"each drawn with its own technology_slot style: %s" % r._slots["r-locked"].theme_type_variation)
	var rows := []
	for n in ["tech_conditional", "tech_conditional_hover", "tech_conditional_selected", "tech_band_conditional"]:
		var layers: Array = Kit._layers(n)
		rows.append(layers[-1]["at"] if not layers.is_empty() else [])
	check(rows == [[296, 153], [312, 153], [330, 153], [347, 153]],
		"its images are Factorio's conditionally_available_technology_slot: slot, hovered, highlighted, ingredients band: %s" % [rows])
	if GuiAssets.available():
		var atlas: Image = GuiAssets.atlas()
		var hue := func(y: int) -> float:
			return atlas.get_pixel(304, y + 8).h
		var red_h: float = hue.call(170)
		check(atlas.get_pixel(405, 161).is_equal_approx(r._slots["r-locked"].STRIP[cond])
			and atlas.get_pixel(389, 161).is_equal_approx(r._slots["r-locked"].BADGE[cond]),
			"its strip and level badge are the atlas's level_range_band and level_band on that row: %s %s"
			% [atlas.get_pixel(405, 161), atlas.get_pixel(389, 161)])
		check(hue.call(153) > (red_h if red_h < 0.5 else red_h - 1.0) and hue.call(153) < hue.call(136),
			"and that row's slot is orange, between the red and the yellow ones (hue %.3f, red %.3f, yellow %.3f)"
			% [hue.call(153), red_h, hue.call(136)])
	r.select("r-deep")
	for i in 2:
		await get_tree().process_frame
	var tree_states: Array = drawn.call(r._tree_slots, ["r-deep", "r-locked", "r-avail-a", "r-avail-b", "r-done-03"])
	check(tree_states == [cond, cond, 1, 1, 2] and r._big != null and r._big.state == cond,
		"orange in the tree and on the details' big card: %s, %s" % [tree_states, r._big.state if r._big != null else "no card"])
	r.select("r-past-trig")
	for i in 2:
		await get_tree().process_frame
	tree_states = drawn.call(r._tree_slots, ["r-past-trig", "r-needs-trig", "r-trigtech"])
	check(tree_states == [0, 0, 1] and r._big.state == 0,
		"red in the tree and the details where a trigger technology is on the way: %s" % [tree_states])
	var start_button := func() -> Button:
		for b: Node in r._details.find_children("*", "Button", true, false):
			if (b as Button).text in ["Start research", "Add to queue"]:
				return b as Button
		return null
	check(r.missing_prerequisites("r-deep") == ["r-avail-b", "r-avail-a", "r-locked"],
		"L12: what r-deep waits for, each after its own, by order (a researched one left out): %s" % [r.missing_prerequisites("r-deep")])
	sent()
	r.select("r-deep")
	for i in 2:
		await get_tree().process_frame
	var b: Button = start_button.call()
	var names := ", ".join(PackedStringArray([r.title_of("r-avail-b"), r.title_of("r-avail-a"), r.title_of("r-locked")]))
	check(b != null and b.text == "Start research" and not b.disabled and b.tooltip_text == "Queues first: " + names,
		"L12: Start research on a locked technology, its tooltip naming what it queues first: %s" % (b.tooltip_text if b != null else "no button"))
	if b != null:
		b.pressed.emit()
	var cmd := sent_one("research")
	check(cmd.get("name") == "r-deep", "L12: and it sends `research` (the bridge queues the missing ones first): %s" % cmd)
	# Factorio's research_queue starts with the research in progress.
	m.handle({"t": "rs", "cur": "r-avail-b", "pr": 100, "q": ["r-avail-b", "r-avail-a"]})
	for i in 2:
		await get_tree().process_frame
	check(r._place("r-avail-b") == 1 and r._place("r-avail-a") == 2 and r.missing_prerequisites("r-deep") == ["r-locked"],
		"L12: the second in Factorio's queue is place 2 (was 3); only what isn't queued is missing: %d %d %s"
		% [r._place("r-avail-b"), r._place("r-avail-a"), r.missing_prerequisites("r-deep")])
	m.handle({"t": "rs", "cur": "r-avail-b", "pr": 100, "q": ["r-avail-a"]})
	check(r._place("r-avail-a") == 2, "L12: and a queue without the current one (the mock's) still counts it")
	for i in 2:
		await get_tree().process_frame
	b = start_button.call()
	check(b != null and b.text == "Add to queue" and not b.disabled, "L12: Add to queue while one is being researched")
	m.handle({"t": "rs", "cur": "r-avail-b", "pr": 100, "q": ["r-avail-b", "x1", "x2", "x3", "x4", "x5"]})
	for i in 2:
		await get_tree().process_frame
	b = start_button.call()
	check(b != null and b.disabled and b.tooltip_text == "Research queue full",
		"L12: greyed when the queue's seven can't hold it and what it needs: %s" % (b.tooltip_text if b != null else "no button"))
	check(r._slots["r-deep"].state == cond and r._big.state == cond, "and still orange: a full queue doesn't turn the tree red")
	m.handle({"t": "rs", "cur": "r-avail-a", "pr": 100, "q": ["r-avail-a", "r-locked"]})
	for i in 2:
		await get_tree().process_frame
	var queued_slot = r._queue_box.get_node_or_null("Queue_r-locked")
	check(queued_slot != null and queued_slot.state == cond and r._queue_box.get_node("Queue_r-avail-a").state == 1,
		"a queued one waiting for the one before it is orange in the queue too: %s" % (queued_slot.state if queued_slot != null else "none"))
	r.orange_factorio = true
	r.refresh()
	list_states = drawn.call(r._slots, ["r-locked", "r-deep", "r-needs-trig", "r-avail-a"])
	check(list_states == [cond, 0, 0, 1],
		"--research-orange=factorio: orange only where every prerequisite is researched or queued (Factorio's queue rule): %s" % [list_states])
	r.orange_factorio = false
	m.handle({"t": "rs", "cur": "", "pr": 0, "q": []})
	r.select("r-needs-trig")
	for i in 2:
		await get_tree().process_frame
	b = start_button.call()
	check(b != null and b.disabled and b.tooltip_text == "Research %s first: it is unlocked by doing its task" % r.title_of("r-trigtech"),
		"L12: greyed when a missing one is unlocked by doing its task (Factorio queues no trigger technology): %s"
		% (b.tooltip_text if b != null else "no button"))
	r.research_chain = false
	r.select("r-deep")
	for i in 2:
		await get_tree().process_frame
	r._details_sig = ""
	r.refresh()
	b = start_button.call()
	check(b != null and b.disabled and b.tooltip_text == "Research the required technologies first",
		"L12: --research-chain=off greys it as before")
	list_states = drawn.call(r._slots, ["r-locked", "r-deep", "r-needs-trig", "r-avail-a", "r-done-00"])
	check(list_states == [0, 0, 0, 1, 2] and r._big.state == 0, "and draws nothing orange (none of them can be queued then): %s" % [list_states])
	r.research_chain = true
	var window_before := get_window().size
	get_window().size = Vector2i(1920, 1080)  # (64 x 64 without a screen: a mouse outside it hovers nothing)
	for i in 4:
		await get_tree().process_frame
	await _research_queue_clicks(r, m)
	await _research_queue_drag(hud, r, m)
	get_window().size = window_before
	sent()
	ui.close_all()
	m.techs = saved_techs
	m.techs_rev += 1
	m.handle({"t": "rs", "cur": "", "pr": 0, "q": []})
	await get_tree().process_frame


## Shift+click and double-click queue a technology and leave the selection, history and view as they were (the first
## click of a double-click moves the tree, so the second lands on another slot); a queue slot under the mouse has a red
## remove button. --research-queue-clicks=off: a click only selects. Mouse events through the viewport, told first that
## the mouse is in it: headless no window says so, and Godot then hovers nothing, and a Button not hovered takes no press.
func _research_queue_clicks(r, m) -> void:
	get_viewport().notification(NOTIFICATION_VP_MOUSE_ENTER)
	var move := func(at: Vector2) -> void:
		var ev := InputEventMouseMotion.new()
		ev.position = at
		ev.global_position = at
		get_viewport().push_input(ev, true)
		for i in 3:
			await get_tree().process_frame
	var press := func(at: Vector2, shift := false, double := false) -> void:
		await move.call(at)
		for down: bool in [true, false]:
			var ev := InputEventMouseButton.new()
			ev.button_index = MOUSE_BUTTON_LEFT
			ev.position = at
			ev.global_position = at
			ev.pressed = down
			ev.shift_pressed = shift
			ev.double_click = double and down
			get_viewport().push_input(ev, true)
		for i in 4:
			await get_tree().process_frame
	var middle := func(c: Control) -> Vector2:
		return c.get_global_rect().get_center()
	var asked := func() -> Array:
		return sent().filter(func(c: Dictionary) -> bool: return str(c["t"]).begins_with("research")).map(
			func(c: Dictionary) -> String: return "%s %s" % [c["t"], c["name"]])
	var answered := func(tech: String) -> void:
		m.handle({"t": "rs", "cur": tech, "pr": 0, "q": [tech]})
		m.handle({"t": "rs", "cur": "", "pr": 0, "q": []})
		for i in 12:
			await get_tree().process_frame
	m.handle({"t": "rs", "cur": "", "pr": 0, "q": []})
	r.select("r-locked")
	for i in 12:
		await get_tree().process_frame
	asked.call()
	await press.call(middle.call(r._tree_slots["r-avail-a"]), true)
	var got: Array = asked.call()
	check(got == ["research r-avail-a"] and r.selected == "r-locked", "Shift+click in the tree queues it, the selection stays: %s, %s" % [got, r.selected])
	var again: Vector2 = middle.call(r._tree_slots["r-avail-a"])
	await press.call(again, true, true)
	if r._asked.has("r-avail-a"):
		r._asked["r-avail-a"] = Time.get_ticks_msec() + 60000  # a busy PC's frames may outlast ASK_AGAIN_MS
	await press.call(again, true)
	got = asked.call()
	check(got.is_empty(), "a second and third fast Shift+click before the answer send nothing: %s" % [got])
	await answered.call("r-avail-a")
	await press.call(again, true)
	got = asked.call()
	check(got == ["research r-avail-a"], "once it was queued and taken out, Shift+click sends it again: %s" % [got])
	await answered.call("r-avail-a")
	await press.call(middle.call(r._slots["r-avail-b"]), true)
	got = asked.call()
	check(got == ["research r-avail-b"] and r.selected == "r-locked", "and in the list: %s, %s" % [got, r.selected])
	await press.call(middle.call(r._slots["r-trigtech"]), true)
	got = asked.call()
	check(got.is_empty() and r.selected == "r-locked", "Shift+click on a trigger technology does nothing: %s" % [got])
	var tip := func(t: String) -> bool:
		return str(r._slot_tip(t)).contains("Shift+click or double-click: add to queue")
	check(tip.call("r-avail-a") and not tip.call("r-trigtech") and not tip.call("r-done-00"),
		"the tooltip says what Shift+click and double-click do, on a technology they can queue")
	for slots: Dictionary in [r._tree_slots, r._slots]:
		var history: Array = r._history.duplicate()
		var view := Vector2(r._tree_scroll.scroll_horizontal, r._tree_scroll.scroll_vertical)
		var at: Vector2 = middle.call(slots["r-avail-a"])
		await press.call(at)
		check(r.selected == "r-avail-a" and asked.call().is_empty(), "a click selects it and sends nothing: %s" % r.selected)
		await press.call(at, false, true)
		for i in 12:
			await get_tree().process_frame
		got = asked.call()
		check(got == ["research r-avail-a"], "a double-click sends one `research`, of the technology first clicked: %s" % [got])
		check(r.selected == "r-locked" and r._history == history and r._tree_slots.has("r-locked")
			and view.is_equal_approx(Vector2(r._tree_scroll.scroll_horizontal, r._tree_scroll.scroll_vertical)),
			"and the selection, its history and the tree's view are as before: %s" % r.selected)
		await answered.call("r-avail-a")

	m.handle({"t": "rs", "cur": "r-avail-a", "pr": 100, "q": ["r-avail-a", "r-locked"]})
	for i in 3:
		await get_tree().process_frame
	for t: String in ["r-locked", "r-avail-a"]:
		var slot = r._queue_box.get_node("Queue_" + t)
		var remove: Button = slot.remove_button
		check(not remove.visible, "no remove button on %s without the mouse" % t)
		await move.call(middle.call(slot))
		check(remove.visible and remove.size == Kit.pxv(32, 20) and slot.get_global_rect().encloses(remove.get_global_rect()),
			"the mouse on it shows the red button, 32x20, inside the slot: %s %s" % [remove.visible, remove.get_rect()])
		await move.call(middle.call(remove))
		check(remove.visible, "and it stays with the mouse on it")
		await press.call(middle.call(remove))
		got = asked.call()
		check(got == ["research_cancel " + t] and r.selected == "r-locked", "it takes %s out of the queue, selecting nothing: %s" % [t, got])
		await move.call(Vector2.ZERO)
		check(not remove.visible, "it goes with the mouse")

	r.queue_clicks = false
	m.handle({"t": "rs", "cur": "r-avail-b", "pr": 0, "q": ["r-avail-b"]})
	for i in 3:
		await get_tree().process_frame
	check(r._queue_box.get_node("Queue_r-avail-b").remove_button == null, "--research-queue-clicks=off: no remove button")
	var spot: Vector2 = middle.call(r._slots["r-avail-a"])
	await press.call(spot, true)
	await press.call(spot)
	await press.call(spot, false, true)
	got = asked.call()
	check(got.is_empty() and r.selected == "r-avail-a", "--research-queue-clicks=off: Shift+click and double-click only select: %s" % [got])
	check(not tip.call("r-avail-a"), "and the tooltip doesn't offer them")
	r.queue_clicks = true
	get_viewport().notification(NOTIFICATION_VP_MOUSE_EXIT)


## The queue's handle, under the mouse as the red button, drags a technology to another place, as Factorio's: shown moved
## at once, `research_move` sent, the bridge's `rs` the last word. Not where one would come before what it needs.
func _research_queue_drag(hud: Hud, r, m) -> void:
	var vp := get_viewport()
	vp.notification(NOTIFICATION_VP_MOUSE_ENTER)
	var move := func(at: Vector2, held := false) -> void:
		var ev := InputEventMouseMotion.new()
		ev.position = at
		ev.global_position = at
		ev.relative = Vector2(20, 0)
		ev.button_mask = MOUSE_BUTTON_MASK_LEFT if held else 0
		vp.push_input(ev, true)
		await get_tree().process_frame
		await get_tree().process_frame
	var button := func(at: Vector2, down: bool) -> void:
		var ev := InputEventMouseButton.new()
		ev.button_index = MOUSE_BUTTON_LEFT
		ev.button_mask = MOUSE_BUTTON_MASK_LEFT if down else 0
		ev.position = at
		ev.global_position = at
		ev.pressed = down
		vp.push_input(ev, true)
		for i in 3:
			await get_tree().process_frame
	var shown := func() -> Array:
		return r._queue_box.get_children().filter(func(c: Node) -> bool: return c.has_meta("tech")).map(func(c: Node) -> String: return c.get_meta("tech"))
	var handle_at := func(t: String) -> Vector2:
		return r._queue_box.get_node("Queue_" + t).get_global_rect().position + Kit.pxv(20, 90)
	var drag := func(t: String, to: Vector2) -> void:
		await move.call(handle_at.call(t))
		await button.call(handle_at.call(t), true)
		await move.call(handle_at.call(t) + Vector2(20, 0), true)
		await move.call(to, true)
		await button.call(to, false)
	var moves := func() -> Array:
		return sent().filter(func(c: Dictionary) -> bool: return str(c["t"]).begins_with("research")).map(
			func(c: Dictionary) -> String: return "%s %s %d" % [c["t"], c["name"], int(c.get("to", 0))])
	var one := func(name: String, to: int) -> Array:
		return ["research_move %s %d" % [name, to]]
	var old := {"t": "rs", "cur": "r-avail-a", "pr": 100, "q": ["r-avail-a", "r-locked", "r-avail-b"]}
	m.techs["r-avail-b"]["saved"] = 0.25
	m.handle(old)
	for i in 3:
		await get_tree().process_frame
	moves.call()
	var slot = r._queue_box.get_node("Queue_r-avail-b")
	check(not slot.drag_handle.visible, "no handle without the mouse")
	await move.call(slot.get_global_rect().get_center())
	check(slot.drag_handle.visible and slot.remove_button.visible and slot.drag_handle.size == Kit.pxv(40, 20)
		and slot.get_global_rect().encloses(slot.drag_handle.get_global_rect())
		and not slot.drag_handle.get_global_rect().intersects(slot.remove_button.get_global_rect()),
		"the mouse on it shows the handle, 40x20, beside the red button: %s" % slot.drag_handle.get_rect())
	var selected: String = r.selected
	await drag.call("r-avail-b", r._queue_box.get_node("Queue_r-avail-a").get_global_rect().get_center())
	var got: Array = moves.call()
	check(got == one.call("r-avail-b", 1), "the third dropped on the first sends one research_move to 1: %s" % [got])
	check(shown.call() == ["r-avail-b", "r-avail-a", "r-locked"] and r._queue_box.get_child(0).progress == 0.25 and r.selected == selected,
		"and is drawn first at once, with its own progress, selecting nothing: %s %s" % [shown.call(), r._queue_box.get_child(0).progress])
	# An older bridge doesn't know the command: its next `rs` has the old order.
	m.handle(old)
	for i in 3:
		await get_tree().process_frame
	check(shown.call() == ["r-avail-a", "r-locked", "r-avail-b"] and m.research == "r-avail-a", "an `rs` with the old order puts it back: %s" % [shown.call()])
	await drag.call("r-avail-a", r._queue_box.get_child(5).get_global_rect().get_center())
	got = moves.call()
	check(got.is_empty() and shown.call() == ["r-avail-a", "r-locked", "r-avail-b"],
		"what another needs isn't dropped behind it: %s %s" % [got, shown.call()])
	var words: String = r.LocaleNames.core_text("gui-technology-queue.cannot-move-because-of-prerequisite")
	var said: Array = hud._messages.get_children() + [hud._refusal]  # (a refusal shows at the pointer, or among the messages)
	check(said.any(func(l: Node) -> bool: return l is Label and (l.text == words or (words == "" and "first" in l.text))),
		"and the player is told why")
	await drag.call("r-locked", r._queue_box.get_child(5).get_global_rect().get_center())
	got = moves.call()
	check(got == one.call("r-locked", 3), "dropped on an empty place it is last: %s" % [got])
	# The queue changes while the mouse is held: the name counts, not the place.
	m.handle(old)
	for i in 3:
		await get_tree().process_frame
	await move.call(handle_at.call("r-avail-b"))
	await button.call(handle_at.call("r-avail-b"), true)
	await move.call(handle_at.call("r-avail-b") + Vector2(20, 0), true)
	m.handle({"t": "rs", "cur": "r-avail-b", "pr": 0, "q": ["r-avail-b", "r-avail-a", "r-locked"]})
	await get_tree().process_frame
	var second: Vector2 = r._queue_box.get_node("Queue_r-avail-a").get_global_rect().get_center()
	await move.call(second, true)
	await button.call(second, false)
	got = moves.call()
	check(got == one.call("r-avail-b", 2), "an `rs` during the drag: the one dragged goes where it was dropped: %s" % [got])
	# An infinite technology queued twice has one slot here and two places in the game's queue.
	m.handle({"t": "rs", "cur": "r-avail-a", "pr": 0, "q": ["r-avail-a", "r-avail-a", "r-avail-b", "r-locked"]})
	await get_tree().process_frame
	moves.call()
	r.move_in_queue("r-locked", "r-avail-b")
	got = moves.call()
	check(got == one.call("r-locked", 3), "places are counted in the game's queue, doubles too: %s" % [got])
	r.queue_clicks = false
	m.handle({"t": "rs", "cur": "r-avail-b", "pr": 0, "q": ["r-avail-b"]})
	await get_tree().process_frame
	check(r._queue_box.get_node("Queue_r-avail-b").drag_handle == null, "--research-queue-clicks=off: no handle")
	r.queue_clicks = true
	await move.call(Vector2.ZERO)
	vp.notification(NOTIFICATION_VP_MOUSE_EXIT)


## M7: the Model packs window (model_packs_window.gd, Minecraft's resource packs screen for models):
## the packs in Available (off) and Selected (on, the top winning), a new zip on top, the built-in
## packs under the folder's, Factorio's (the install's pictures) last, Placeholders moving and
## switching like the rest; ▶ puts a pack on top of Selected, ◀
## takes one out, ▲ ▼ order them, each saved in settings.cfg and used at once (ModelPacks.find);
## a pack's models listed by family with a search box; a model's preview made (its pack's model,
## read on a worker), which pack is in use, every pack's version to look at; Use takes the family
## from the pack shown whatever the order (settings.cfg choices, the library's source at once),
## By the order and Reset choices give it back.
## The Factorio pack in the Model packs window (with an install): its entities' pictures in Models by
## family with Factorio's icons, one shown as its card framed face on, Play greyed ("a picture, not a
## model"), its card beside another pack's model (View, Select, the order), a picture's four directions
## in the variant picker; its items as icon cards; the install's icons filled over frames.


func _play(hud: Hud, player: Node) -> void:
	var ui = hud.ui
	var m = ui.model
	sent()
	player.cursor_item = ""
	ui.close_all()

	# --- the cursor stack: pick up, put down, split, swap, put back --------------------------
	m.handle({"t": "slots", "l": {"main": [["transport-belt", 50], ["iron-plate", 100], 0, 0, 0, 0, 0, 0, 0, 0],
		"guns": [["pistol", 1], ["submachine-gun", 1], 0], "ammo": [["firearm-magazine", 10], 0, 0], "armor": [0]}})
	ui.toggle_inventory()
	click_main(ui, 1)
	await get_tree().process_frame
	check(player.cursor_item == "transport-belt" and ui.hand.get("index") == 1, "click picks the stack up")
	check(ui.hand_count() == 50 and ui.cursor.item == "transport-belt" and ui.cursor.count == 50, "the cursor shows the stack and its count")
	check(ui.window._grid.get_child(0).hand, "its slot shows Factorio's hand")
	click_main(ui, 5)
	var mv := sent_one("move")
	check(mv.get("from") == "main" and mv.get("fi") == 1 and mv.get("to") == "main" and mv.get("ti") == 5 and int(mv.get("n", -1)) == 0,
		"click on an empty slot moves the stack there")
	check(player.cursor_item == "" and ui.hand.is_empty(), "and empties the cursor")
	click_main(ui, 2, MOUSE_BUTTON_RIGHT)
	check(player.cursor_item == "iron-plate" and int(ui.hand.get("n", 0)) == 50 and ui.hand_count() == 50, "right click picks up half")
	await get_tree().process_frame
	var half_slot: Slot = ui.window._grid.get_child(1)
	check(not half_slot.hand and ui.window.hand_slot.is_empty(),
		"a split leaves no hand on its slot (2.1.23: hand_location nil), the rest shows as a stack")
	click_main(ui, 6)
	mv = sent_one("move")
	check(mv.get("fi") == 2 and mv.get("ti") == 6 and int(mv.get("n", 0)) == 50, "and puts down only that half")
	click_main(ui, 1)
	click_main(ui, 2)
	check(sent_one("move").is_empty(), "a stack onto another item: nothing moves (2.1.23 puts the held stack back in its hand slot)")
	check(player.cursor_item == "iron-plate" and ui.hand.get("index") == 2, "and picks up the clicked one, the hand on its slot")
	ui.hand = {}
	player.cursor_item = ""
	click_main(ui, 1)
	click_main(ui, 3, MOUSE_BUTTON_RIGHT)
	mv = sent_one("move")
	check(int(mv.get("n", 0)) == 1 and player.cursor_item == "transport-belt", "right click with a stack drops one and keeps holding")
	click_main(ui, 1)
	check(player.cursor_item == "" and sent_one("move").is_empty(), "click on its own slot puts it back")
	click_main(ui, 1)
	key(KEY_Q)  # player_input.gd's Q isn't here; holding nothing must drop the hand too
	player.cursor_item = ""
	await get_tree().process_frame
	check(ui.hand.is_empty(), "the hand is forgotten when the cursor is emptied elsewhere")
	click_main(ui, 1)
	m.handle({"t": "slots", "l": {"main": [0, ["iron-plate", 100], 0, 0, ["transport-belt", 30], 0, 0, 0, 0, 0]}})
	await get_tree().process_frame
	check(ui.hand.get("index") == 5 and ui.hand_count() == 30, "a used-up stack refills the cursor from another one")
	ui.hand = {}
	player.cursor_item = ""

	# --- a machine screen: moves by slot, Shift transfers, status, fluids --------------------
	var screen: MachineScreen = hud.screen
	screen.unit = 77
	screen.target = {}  # (an earlier section opened one from the map: rv 1 would make this chest a remote one too)
	screen.handle({"t": "gui", "u": 77, "p": 0, "kind": "container", "inv": {"chest": [["coal", 10]]},
		"slots": {"chest": [["coal", 10], 0, 0, 0]}, "status": "working"})
	await get_tree().process_frame
	check(screen.is_open() and ui.window.is_open(), "a chest's screen opens beside the inventory")
	screen.slot_clicked.emit("chest", 1, "coal", 10, MOUSE_BUTTON_LEFT, false, false)
	# I7: Factorio's cursor owns a stack taken from a chest (it stays held when the window closes);
	# the bridge's character has no cursor, so the stack moves into the first free inventory slot at
	# once and is held from there.
	mv = sent_one("move")
	check(player.cursor_item == "coal" and ui.hand.get("role") == "main" and int(ui.hand.get("index", 0)) == 1
		and ui.can_build_from_hand(), "click picks up a chest stack, held from the first free inventory slot as an inventory stack (I7): %s" % [ui.hand])
	check(mv.get("from") == "chest" and mv.get("fi") == 1 and mv.get("to") == "main" and mv.get("ti") == 1 and int(mv.get("u", 0)) == 77,
		"and moves it into that slot at once: %s" % [mv])
	click_main(ui, 7)
	mv = sent_one("move")
	check(mv.get("from") == "main" and mv.get("fi") == 1 and mv.get("to") == "main" and mv.get("ti") == 7 and player.cursor_item == "",
		"a click on another inventory slot puts it down there: %s" % [mv])
	click_main(ui, 2, MOUSE_BUTTON_LEFT, true)
	var put := sent_one("xfer")
	check(put.get("from") == "main" and put.get("fi") == 2 and put.get("k") == "stack" and int(put.get("u", 0)) == 77,
		"Shift+click moves that inventory stack into the machine (xfer stack)")
	click_main(ui, 2, MOUSE_BUTTON_LEFT, false, true)
	check(sent_one("xfer").get("k") == "all", "Ctrl+click moves all of that item (xfer all)")
	click_main(ui, 4, MOUSE_BUTTON_LEFT, false, true)
	var everything := sent_one("xfer")
	check(everything.get("k") == "all" and everything.get("fi") == 4, "Ctrl+click on an empty slot moves everything")
	click_main(ui, 4, MOUSE_BUTTON_LEFT, true)
	check(sent_one("xfer").is_empty(), "Shift+click on an empty slot does nothing")
	# F6: a screen opened from the remote view out of reach (`far`): a module held and clicked into
	# a module slot is asked for (modreq with the slot), right click takes the request back, and the
	# requested module shows faintly in its slot (mrq).
	m.handle({"t": "iuse", "part": 1, "parts": 1, "l": [["speed-module", "m", "speed"]]})
	screen.handle({"t": "gui", "u": 77, "p": 0, "kind": "lab", "inv": {"input": [], "modules": []},
		"slots": {"input": [0, 0], "modules": [0, 0]}, "far": 1, "mrq": ["", "speed-module"]})
	await get_tree().process_frame
	ui.hand = {}
	player.cursor_item = "speed-module"
	sent()
	screen.slot_clicked.emit("modules", 1, "", 0, MOUSE_BUTTON_LEFT, false, false)
	var asked := sent_one("modreq")
	screen.slot_clicked.emit("modules", 2, "", 0, MOUSE_BUTTON_RIGHT, false, false)
	var unasked := sent_one("modreq")
	var faint := 0
	for n in screen.find_children("*", "", true, false):
		if n.get("filter_item") == "speed-module":
			faint += 1
	check(m.is_module("speed-module") and not m.is_module("coal") and asked.get("item") == "speed-module" and int(asked.get("s", 0)) == 1
		and not asked.has("q")
		and int(asked.get("u", 0)) == 77 and int(unasked.get("clr", 0)) == 1 and int(unasked.get("s", 0)) == 2 and faint == 1,
		"far screen: a held module asks for itself in a module slot, right click cancels, requests show (F6): %s %s %d" % [asked, unasked, faint])
	player.cursor_item = ""
	screen.handle({"t": "gui", "u": 77, "p": 0, "kind": "container", "inv": {"chest": [["coal", 10]]},
		"slots": {"chest": [["coal", 10], 0, 0, 0]}, "status": "working"})
	await get_tree().process_frame
	sent()
	screen.slot_clicked.emit("chest", 1, "coal", 10, MOUSE_BUTTON_LEFT, true, false)
	var take := sent_one("xfer")
	check(take.get("from") == "chest" and take.get("fi") == 1 and take.get("k") == "stack" and int(take.get("u", 0)) == 77,
		"Shift+click takes that machine stack")
	click_main(ui, 2)
	screen.slot_clicked.emit("chest", 3, "", 0, MOUSE_BUTTON_LEFT, false, false)
	mv = sent_one("move")
	check(mv.get("from") == "main" and mv.get("fi") == 2 and mv.get("to") == "chest" and mv.get("ti") == 3 and int(mv.get("u", 0)) == 77,
		"an inventory stack goes into a chosen chest slot")
	check(MachineScreen.status_text("no_ingredients") == "No ingredients" and MachineScreen.status_text("full_output") == "Output full",
		"status names read like Factorio's")
	check(MachineScreen.status_color("working") == "green" and MachineScreen.status_color("no_power") == "red"
		and MachineScreen.status_color("low_power") == "yellow", "status dots are green, red or yellow")
	screen.handle({"t": "gui", "u": 77, "p": 0, "kind": "furnace", "inv": {"input": [["iron-ore", 5]], "fuel": [["coal", 2]], "output": []},
		"slots": {"input": [["iron-ore", 5]], "fuel": [["coal", 2]], "output": [0]}, "status": "no_fuel", "pw": 400,
		"fb": [["water", 150, 200, 15]], "recipe": "iron-plate", "pr": 300})
	await get_tree().process_frame
	var texts := _texts(screen)
	check(texts.has("No fuel") and texts.has("30%") and not texts.has("Energy") and not texts.has("Fluids"),
		"a furnace shows its status and progress, and no energy or fluid rows (as in Factorio)")
	var furnace_sig: String = screen._sig
	screen.handle({"t": "gui", "u": 77, "p": 0, "kind": "furnace", "inv": {"input": [["iron-ore", 5]], "fuel": [["coal", 2]], "output": []},
		"slots": {"input": [["iron-ore", 5]], "fuel": [["coal", 2]], "output": [0]}, "status": "no_fuel", "pw": 950,
		"fb": [["water", 150, 200, 15]], "recipe": "iron-plate", "pr": 310})
	check(screen._sig == furnace_sig, "a screen isn't rebuilt when only its buffer's fill (pw, not drawn) changes")
	# The furnace's fuel picked up: a machine stack in the cursor.
	screen.slot_clicked.emit("fuel", 1, "coal", 2, MOUSE_BUTTON_LEFT, false, false)
	await get_tree().process_frame
	var held_fuel: bool = player.cursor_item == "coal" and ui.hand.get("role") == "main"
	key(KEY_ESCAPE)
	await get_tree().process_frame
	check(not screen.is_open() and not ui.is_open() and sent_one("close").size() > 0, "Esc closes the machine and the window and tells the mod")
	# I7: moved into a free inventory slot as it was picked up, it stays in the hand.
	check(held_fuel and player.cursor_item == "coal" and ui.hand.get("role") == "main",
		"a machine stack in the cursor stays held when its screen closes (I7; held from the inventory: %s)" % held_fuel)
	ui.clear_cursor()
	player.cursor_item = ""

	# --- production windows laid out as Factorio's (production_panels.gd) ----------------------
	var old_protos = screen.protos
	var pp := ProtoDB.new()
	pp.add_entities([[1, "assembling-machine-2", "assembling-machine", -1.5, -1.5, 1.5, 1.5, 1, 1, 1, 3, 3],
		[2, "pumpjack", "mining-drill", -1.5, -1.5, 1.5, 1.5, 1, 1, 1, 3, 3],
		[3, "nuclear-reactor", "reactor", -2.5, -2.5, 2.5, 2.5, 1, 1, 1, 5, 5],
		[4, "heat-exchanger", "boiler", -1.5, -1, 1.5, 1, 1, 1, 1, 3, 2],
		[5, "lab", "lab", -1.5, -1.5, 1.5, 1.5, 1, 1, 1, 3, 3],
		[6, "requester-chest", "logistic-container", -0.5, -0.5, 0.5, 0.5, 1, 1, 1, 1, 1],
		[7, "recycler", "furnace", -1, -2, 1, 2, 1, 1, 1, 2, 4]])
	screen.protos = pp
	screen.request(78, {"t": "open", "u": 78, "p": 1, "x": 0, "y": 0})
	sent()
	var asm_msg := {"t": "gui", "u": 78, "p": 1, "kind": "crafter", "recipe": "electronic-circuit", "pr": 870,
		"inv": {"input": [["iron-plate", 5]], "output": [["electronic-circuit", 24]], "modules": []},
		"slots": {"input": [["iron-plate", 5], 0], "output": [["electronic-circuit", 24]], "modules": [0, 0]},
		"rd": {"i": [["item", "iron-plate", 1], ["item", "copper-cable", 3]], "o": [["item", "electronic-circuit", 1]], "e": 0.5},
		"pb": 80, "bp": 400, "status": "item_ingredient_shortage", "rl": ["electronic-circuit", "iron-gear-wheel", "inserter"],
		"rg": [["intermediate-products", "c", "b x", "e"], ["intermediate-products", "c", "b x", "c"], ["logistics", "a", "c inserter", "b"]],
		"ql": ["normal", "uncommon"]}
	screen.handle(asm_msg)
	await get_tree().process_frame
	texts = _texts(screen)
	check(texts.has(Kit.recipe_name("electronic-circuit")) and texts.has("87%") and ui.window._char_frame.visible,
		"an assembler: the recipe row with its name, the progress bar's %, beside the inventory")
	var cable := _find_slot_tip(screen, Kit.pretty("copper-cable"))
	var circuit := _find_slot_tip(screen, Kit.pretty("electronic-circuit"))
	check(cable != null and cable.theme_type_variation == "FRedSlot" and cable.filter_item == "copper-cable",
		"a missing ingredient is a red slot with its ghost")
	check(circuit != null and circuit.theme_type_variation == "FYellowSlot", "a product waiting in the output is gold")
	check(MachineScreen.status_color("item_ingredient_shortage") == "red", "ingredient shortage has Factorio's red dot")
	var bonus_bars := screen.find_children("*", "ProgressBar", true, false).filter(func(b): return (b as ProgressBar).tooltip_text.begins_with("Productivity"))
	check(bonus_bars.size() == 1, "the purple productivity bar under the progress bar")
	var gear: Button = screen.find_child("ChangeRecipe", true, false)
	check(gear != null, "the gear button changes the recipe")
	if gear != null:
		gear.pressed.emit()
	await get_tree().process_frame
	check(screen.choosing_recipe() and not screen.shows_inventory() and screen.title_text() == "Select a recipe for assembling"
		and not ui.window._char_frame.visible, "the gear opens Factorio's recipe chooser as a window of its own")
	var tabs := screen.find_children("*", "Button", true, false).filter(func(b): return (b as Button).theme_type_variation == "FTab")
	check(tabs.size() == 2, "the chooser has a tab per item group")
	key(KEY_F, false, true)
	await get_tree().process_frame
	var chooser_search: LineEdit = screen.find_child("ChooserSearch", true, false)
	check(chooser_search != null and chooser_search.visible and chooser_search.has_focus(), "Ctrl+F focuses the chooser's search")
	if chooser_search != null:
		chooser_search.text = "inserter"
		chooser_search.text_changed.emit("inserter")
	await get_tree().process_frame
	check(_find_slot_tip(screen, Kit.recipe_name("inserter") + " (Recipe)") != null and _find_slot_tip(screen, Kit.recipe_name("electronic-circuit") + " (Recipe)") == null,
		"typing filters the recipes across every group")
	if chooser_search != null:
		var esc := InputEventKey.new()
		esc.physical_keycode = KEY_ESCAPE
		esc.keycode = KEY_ESCAPE
		esc.pressed = true
		chooser_search.gui_input.emit(esc)
	await get_tree().process_frame
	check(chooser_search != null and chooser_search.text == "" and _find_slot_tip(screen, Kit.recipe_name("electronic-circuit") + " (Recipe)") != null,
		"Esc clears the search")
	var uncommon := screen.find_children("*", "Button", true, false).filter(func(b): return (b as Button).tooltip_text == Kit.pretty("uncommon").capitalize())
	if not uncommon.is_empty():
		(uncommon[0] as Button).pressed.emit()
	await get_tree().process_frame
	var gear_slot := _find_slot_tip(screen, Kit.recipe_name("iron-gear-wheel") + " (Recipe)")
	if gear_slot != null:
		gear_slot.clicked.emit(MOUSE_BUTTON_LEFT, false)
	var sr := sent_one("set_recipe")
	check(sr.get("recipe") == "iron-gear-wheel" and sr.get("q") == "uncommon" and not screen.choosing_recipe(),
		"picking a recipe sets it with the ingredient quality and goes back to the machine")
	asm_msg.erase("recipe")
	asm_msg.erase("rd")
	screen.handle(asm_msg)
	await get_tree().process_frame
	check(screen.choosing_recipe() and screen.title_text() == "Select a recipe for assembling",
		"an assembler without a recipe opens as the chooser, as in Factorio")

	screen.request(79, {"t": "open", "u": 79, "p": 2, "x": 0, "y": 0})
	screen.handle({"t": "gui", "u": 79, "p": 2, "kind": "other", "inv": {"modules": []}, "slots": {"modules": [0, 0]},
		"mp": 450, "mt": "crude-oil", "mr": 430, "pb": 300, "bp": 750, "status": "waiting_for_space_in_destination"})
	await get_tree().process_frame
	texts = _texts(screen)
	check(texts.has("45%") and texts.has("4.3/s") and texts.has("Target full"), "a pumpjack: mining %, its yield per second")
	screen.handle({"t": "gui", "u": 79, "p": 2, "kind": "other", "inv": {"modules": []}, "slots": {"modules": [0, 0]},
		"mp": 900, "mt": "crude-oil", "mr": 430, "pb": 300, "bp": 750, "status": "working"})
	check(_texts(screen).has("90%"), "the mining bar follows mp without a rebuild")

	screen.request(80, {"t": "open", "u": 80, "p": 3, "x": 0, "y": 0})
	screen.handle({"t": "gui", "u": 80, "p": 3, "kind": "other", "inv": {"fuel": [["uranium-fuel-cell", 1]], "burnt": []},
		"slots": {"fuel": [["uranium-fuel-cell", 1]], "burnt": [0]}, "bn": 400, "tc": 67215, "temp": 672, "tmax": 1000})
	await get_tree().process_frame
	check(_texts(screen).has("Temperature: 672.15 °C") and screen.find_child("BurnerBar", true, false) != null,
		"a reactor: the fuel row with its burner bar, the temperature bar")
	screen.request(81, {"t": "open", "u": 81, "p": 4, "x": 0, "y": 0})
	screen.handle({"t": "gui", "u": 81, "p": 4, "kind": "other", "inv": {}, "tc": 50010, "temp": 500, "tmax": 1000,
		"fb": [["water", 200, 200, 15]]})
	await get_tree().process_frame
	check(not screen.shows_inventory() and not ui.window._char_frame.visible and not _texts(screen).has("Fluids"),
		"a heat exchanger opens compact, without fluid rows")

	var lab_model = screen.model
	var lab_had := [lab_model.research, lab_model.research_progress, lab_model.research_finished, lab_model.research_finished_level]
	lab_model.handle({"t": "rs", "cur": "", "pr": 0, "q": []})
	screen.request(82, {"t": "open", "u": 82, "p": 5, "x": 0, "y": 0})
	screen.handle({"t": "gui", "u": 82, "p": 5, "kind": "lab", "inv": {"input": [["automation-science-pack", 3]]},
		"slots": {"input": [["automation-science-pack", 3], 0]}, "li": ["automation-science-pack", "logistic-science-pack"]})
	await get_tree().process_frame
	var ghost_pack := screen.find_children("*", "Button", true, false).filter(func(b): return b.get("filter_item") == "logistic-science-pack")
	check(ghost_pack.size() == 1, "a lab's empty pack slot shows the pack's ghost")

	# The lab's research box: the research in progress; after it finished with none started, Factorio's
	# "<name> finished. Press T." with its icon and a full bar (ours said "No research in progress").
	var lab_gui := {"t": "gui", "u": 82, "p": 5, "kind": "lab", "inv": {"input": [["automation-science-pack", 3]]},
		"slots": {"input": [["automation-science-pack", 3], 0]}, "li": ["automation-science-pack", "logistic-science-pack"]}
	lab_model.handle({"t": "rs", "cur": "automation", "pr": 500, "q": []})
	screen.handle(lab_gui)
	await get_tree().process_frame
	check(_texts(screen).has(Kit.tech_name("automation")) and _texts(screen).has("50%"), "a lab's box names the research in progress with its share")
	lab_model.handle({"t": "rdone", "k": 900, "r": 1, "tick": 899, "l": [["automation", 0]]})
	lab_model.handle({"t": "rs", "cur": "", "pr": 0, "q": []})
	screen.handle(lab_gui)
	await get_tree().process_frame
	var lab_done := "%s finished. Press T." % Kit.tech_name("automation")
	check(_texts(screen).has(lab_done) and _texts(screen).has("100%") and not _texts(screen).has("No research in progress. Press T."),
		"a lab's box after a research finished: Factorio's \"%s\", a full bar: %s" % [lab_done, _texts(screen).filter(func(t): return "Press" in t or "%" in t)])
	lab_model.handle({"t": "rdone", "k": 950, "r": 1, "tick": 949, "l": [["mining-productivity-3", 7]]})
	screen.handle(lab_gui)
	await get_tree().process_frame
	check(_texts(screen).has("%s finished. Press T." % Kit.tech_level_name("mining-productivity-3", 7)), "a levelled research finished is named with its level")
	ProductionPanels.lab_finished = false
	screen.handle(lab_gui)
	await get_tree().process_frame
	var lab_old := _texts(screen).has("No research in progress. Press T.")
	ProductionPanels.lab_finished = true
	lab_model.handle({"t": "rs", "cur": "logistics", "pr": 0, "q": []})
	screen.handle(lab_gui)
	await get_tree().process_frame
	check(lab_old and lab_model.research_finished == "" and _texts(screen).has(Kit.tech_name("logistics")) and not _texts(screen).has(lab_done),
		"--lab-finished=old: \"No research in progress\" as before; the next research started replaces the finished line")
	lab_model.research = lab_had[0]
	lab_model.research_progress = lab_had[1]
	lab_model.research_finished = lab_had[2]
	lab_model.research_finished_level = lab_had[3]

	screen.request(83, {"t": "open", "u": 83, "p": 6, "x": 0, "y": 0})
	screen.handle({"t": "gui", "u": 83, "p": 6, "kind": "container", "inv": {"chest": [], "trash": []},
		"slots": {"chest": [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0], "trash": [0, 0]}, "bar": 12,
		"lg": {"mode": "requester", "requests": []},
		"lc": {"tu": 0, "rb": 0, "sec": [{"i": 1, "g": "", "on": 1, "m": 1, "man": 1, "f": [["iron-plate", "", 100, -1, "", -1]]}]},
		"lgs": ["Mall", "Science"]})
	await get_tree().process_frame
	var limit_x: Node = screen.find_child("LimitButton", true, false)
	check(limit_x != null and limit_x.get_parent() is GridContainer and limit_x.get_index() == 12,
		"the chest's red X sits in the grid, in the cell after the last slot")
	check(_texts(screen).has("Normal") and _texts(screen).has("Logistic requests") and _texts(screen).has("[No group assigned]")
		and _texts(screen).has("Trash slots"), "a requester chest: Normal, Logistic requests, its sections, trash slots")
	var trash_box := _find_checkbox(screen, "Trash unrequested")
	if trash_box != null:
		trash_box.button_pressed = true
	check(sent_one("set_chest_logistics").get("tu") == 1, "Trash unrequested sends set_chest_logistics")
	var buffers := _find_checkbox(screen, "Request from buffer chests")
	if buffers != null:
		buffers.button_pressed = true
	check(sent_one("set_chest_logistics").get("rb") == 1, "Request from buffer chests too")
	var pencil: Button = screen.find_child("GroupButton", true, false)
	if pencil != null:
		pencil.pressed.emit()
	var group_box: LineEdit = screen.find_child("GroupName", true, false)
	check(group_box != null and group_box.is_visible_in_tree(), "the section's pencil opens its group picker")
	check(group_box != null and group_box.has_node("LogisticGroupIconButton"), "its name box has the icon button")
	if group_box != null:
		group_box.text = "Mall"
		group_box.text_submitted.emit("Mall")
	var sg := sent_one("set_section")
	check(sg.get("g") == "Mall" and sg.get("i") == 1, "a group name puts the section in that group")

	screen.request(84, {"t": "open", "u": 84, "p": 7, "x": 0, "y": 0})
	var outs: Array = []
	for i in 12:
		outs.append(0)
	outs[0] = ["iron-plate", 3]
	screen.handle({"t": "gui", "u": 84, "p": 7, "kind": "furnace", "inv": {"input": [], "output": [["iron-plate", 3]]},
		"slots": {"input": [0], "output": outs, "modules": [0, 0, 0, 0]}})
	await get_tree().process_frame
	var out_grid := screen.find_children("*", "GridContainer", true, false).filter(func(gr): return (gr as GridContainer).columns == 6)
	check(_texts(screen).has("No recipe set") and out_grid.size() == 1 and out_grid[0].get_child_count() == 12,
		"the recycler shows all 12 outputs, 6 x 2")
	screen.close_local()
	screen.protos = old_protos
	sent()

	# --- crafting: Factorio's clicks, the queue in the corner ---------------------------------
	m.set_recipe_details([{"name": "iron-gear-wheel", "group": "intermediate-products", "ingredients": [["iron-plate", 2]],
		"products": [["iron-gear-wheel", 1]], "energy": 0.5, "craftable": 50}], ["intermediate-products"])
	ui.toggle_inventory()
	await get_tree().process_frame
	var recipe_slot = _find_recipe_slot(ui, "iron-gear-wheel")
	check(recipe_slot != null, "the recipe is in the crafting grid")
	if recipe_slot != null:
		recipe_slot.clicked.emit(MOUSE_BUTTON_RIGHT, false)
		check(int(sent_one("craft").get("n", 0)) == 5, "right click crafts 5")
		recipe_slot.clicked.emit(MOUSE_BUTTON_LEFT, true)
		check(int(sent_one("craft").get("n", 0)) == 50, "Shift+click crafts as many as possible")
	Bridge.server_tick += 10  # late enough for this `cq` to include the clicks above
	m.handle({"t": "cq", "pr": 500, "l": [[1, "iron-gear-wheel", 3, 0], [2, "transport-belt", 2, 0]]})
	await get_tree().process_frame
	var q = ui.craft_queue
	check(q._slots.size() >= 2 and q._slots[0].visible and q._slots[1].visible and q._slots[0].count == 3, "the crafting queue shows each entry")
	check(q._slots[0].progress > 0.0 and q._slots[1].progress < 0.0, "the first has the progress pie (moving: _craft_pie checks where): %s" % q._slots[0].progress)
	q._slots[1].clicked.emit(MOUSE_BUTTON_LEFT, false)
	var cancel := sent_one("cancel_craft")
	check(int(cancel.get("i", 0)) == 2 and int(cancel.get("n", 0)) == 1, "click cancels one")
	q._slots[0].clicked.emit(MOUSE_BUTTON_RIGHT, false)
	check(int(sent_one("cancel_craft").get("n", 0)) == 5, "right click cancels five")
	m.handle({"t": "cq", "pr": 0, "l": []})
	await get_tree().process_frame
	check(not q._slots[0].visible, "an empty queue shows nothing")
	ui.close_all()

	# --- weapons and health -------------------------------------------------------------------
	hud.set_guns(1, [["pistol", "firearm-magazine", 10], ["submachine-gun", "", 0], ["", "", 0]])
	m.other_slots.erase("guns")
	m.other_slots.erase("ammo")
	m.guns_changed.emit()
	var w = ui.weapons
	check(w._guns[0].item == "pistol" and w._guns[0].button_pressed and w._ammo[0].count == 10, "the weapon slots show the selected gun and its ammo")
	check(w._guns[1].item == "submachine-gun" and not w._guns[1].button_pressed and w._ammo[1].item == "", "and the others")
	w._guns[1].clicked.emit(MOUSE_BUTTON_LEFT, false)
	check(int(sent_one("gun").get("i", 0)) == 2, "clicking a gun uses it")
	var gin := PlayerInput.new()
	gin.hud = hud
	gin._next_gun()
	check(sent_one("gun").is_empty(), "Next weapon skips a gun with no ammo (Factorio: the weapon to change to must have ammo)")
	hud.set_guns(1, [["pistol", "firearm-magazine", 10], ["submachine-gun", "firearm-magazine", 5], ["", "", 0]])
	gin._next_gun()
	gin.free()
	check(int(sent_one("gun").get("i", 0)) == 2, "and takes one that has")
	# P5: weapon_hud slot roles, s.ctrl, Shift/Ctrl clicks, _slot_under, staging into main + Q return,
	# and role-aware swap fallback when main is full (--weapon-slot-pick=old restores old).
	var saved_main: Array = m.main_slots.duplicate(true)
	var saved_other: Dictionary = m.other_slots.duplicate(true)
	m.handle({"t": "slots", "l": {
		"main": [["submachine-gun", 1], 0, 0, 0, 0, 0, 0, 0, 0, 0],
		"guns": [["pistol", 1], ["shotgun", 1], 0],
		"ammo": [["firearm-magazine", 10], 0, 0],
		"armor": [["heavy-armor", 1]],
	}})
	hud.set_guns(1, [["pistol", "firearm-magazine", 10], ["shotgun", "", 0], ["", "", 0]])
	await get_tree().process_frame
	check(w._armor.slot_role == "armor" and w._armor.slot_index == 1
		and w._guns[0].slot_role == "guns" and w._guns[0].slot_index == 1
		and w._ammo[0].slot_role == "ammo" and w._ammo[0].slot_index == 1,
		"P5: weapon_hud sets slot_role and slot_index on armor, guns, and ammo")
	check(ui._slot_under(w._ammo[0].get_global_rect().get_center()) == w._ammo[0]
		and ui._slot_under(w._armor.get_global_rect().get_center()) == w._armor,
		"P5: factorio_ui._slot_under finds slots inside weapons HUD")
	sent()
	w._guns[0].clicked.emit(MOUSE_BUTTON_LEFT, true)
	var xfer_shift := sent_one("xfer")
	check(xfer_shift.get("from") == "guns" and int(xfer_shift.get("fi", 0)) == 1 and xfer_shift.get("k") == "stack",
		"P5: Shift+LMB on weapon_hud gun sends xfer stack: %s" % xfer_shift)
	w._guns[0].ctrl = true
	w._guns[0].clicked.emit(MOUSE_BUTTON_LEFT, false)
	w._guns[0].ctrl = false
	var xfer_ctrl := sent_one("xfer")
	check(xfer_ctrl.get("from") == "guns" and int(xfer_ctrl.get("fi", 0)) == 1 and xfer_ctrl.get("k") == "all",
		"P5: Ctrl+LMB via s.ctrl on weapon_hud gun sends xfer all: %s" % xfer_ctrl)
	# Normal pickup from ammo stages into free main slot (slot 2) and remembers origin; Q returns it.
	w._ammo[0].clicked.emit(MOUSE_BUTTON_LEFT, false)
	var mv_stage := sent_one("move")
	check(mv_stage.get("from") == "ammo" and int(mv_stage.get("fi", 0)) == 1 and mv_stage.get("to") == "main" and int(mv_stage.get("ti", 0)) == 2
		and player.cursor_item == "firearm-magazine" and ui.hand.get("origin") == ["ammo", 1],
		"P5: picking up ammo stages into free main slot with origin remembered: %s %s" % [mv_stage, ui.hand])
	m.handle({"t": "slots", "l": {
		"main": [["submachine-gun", 1], ["firearm-magazine", 10], 0, 0, 0, 0, 0, 0, 0, 0],
		"guns": [["pistol", 1], ["shotgun", 1], 0],
		"ammo": [0, 0, 0],
		"armor": [["heavy-armor", 1]],
	}})
	await get_tree().process_frame
	check(not ui.hand.has("await") and ui.hand.get("origin") == ["ammo", 1],
		"P5: _check_hand clears await and retains origin: %s" % [ui.hand])
	ui.clear_cursor()
	var mv_ret := sent_one("move")
	check(mv_ret.get("from") == "main" and int(mv_ret.get("fi", 0)) == 2 and mv_ret.get("to") == "ammo" and int(mv_ret.get("ti", 0)) == 1
		and player.cursor_item == "" and ui.hand.is_empty(),
		"P5: Q/clear_cursor returns staged stack to origin slot: %s" % mv_ret)
	# Full main inventory: pickup keeps hand in ammo/guns/armor, weapon_hud marks hand, and swap fallback works.
	var full_main: Array = [["submachine-gun", 1]]
	for _k in range(9):
		full_main.append(["iron-plate", 10])
	m.handle({"t": "slots", "l": {
		"main": full_main,
		"guns": [["pistol", 1], ["shotgun", 1], 0],
		"ammo": [["firearm-magazine", 10], 0, 0],
		"armor": [["heavy-armor", 1]],
	}})
	await get_tree().process_frame
	sent()
	w._ammo[0].clicked.emit(MOUSE_BUTTON_LEFT, false)
	await get_tree().process_frame
	check(sent_one("move").is_empty() and ui.hand.get("role") == "ammo" and ui.held_slot() == 1 and ui.held_role() == "ammo"
		and w._ammo[0].hand,
		"P5: full main keeps hand in ammo, sets held_slot/held_role, and marks weapon_hud hand: %s" % [ui.hand])
	ui.toggle_inventory()
	await get_tree().process_frame
	click_main(ui, 1)
	var mv_swap_out := sent_one("move")
	check(mv_swap_out.get("from") == "ammo" and int(mv_swap_out.get("fi", 0)) == 1 and mv_swap_out.get("to") == "main" and int(mv_swap_out.get("ti", 0)) == 1,
		"P5: role-aware swap fallback swaps ammo hand onto main slot: %s" % mv_swap_out)
	ui.clear_cursor()
	sent()
	click_main(ui, 1)
	w._guns[0].clicked.emit(MOUSE_BUTTON_LEFT, false)
	var mv_swap_in := sent_one("move")
	check(mv_swap_in.get("from") == "main" and int(mv_swap_in.get("fi", 0)) == 1 and mv_swap_in.get("to") == "guns" and int(mv_swap_in.get("ti", 0)) == 1,
		"P5: holding main gun and clicking weapon_hud gun swaps into guns slot: %s" % mv_swap_in)
	ui.clear_cursor()
	ui.close_all()
	# --weapon-slot-pick=old keeps picked-up ammo in ammo without staging to free main.
	m.handle({"t": "slots", "l": {
		"main": [["submachine-gun", 1], 0, 0, 0, 0, 0, 0, 0, 0, 0],
		"guns": [["pistol", 1], ["shotgun", 1], 0],
		"ammo": [["firearm-magazine", 10], 0, 0],
		"armor": [["heavy-armor", 1]],
	}})
	await get_tree().process_frame
	sent()
	var UiScript = ui.get_script()
	var was_wpick: bool = UiScript.weapon_slot_pick
	UiScript.weapon_slot_pick = false
	w._ammo[0].clicked.emit(MOUSE_BUTTON_LEFT, false)
	check(sent_one("move").is_empty() and ui.hand.get("role") == "ammo",
		"P5: --weapon-slot-pick=old skips staging into main: %s" % [ui.hand])
	UiScript.weapon_slot_pick = was_wpick
	ui.clear_cursor()
	m.other_slots.clear()
	m.other_slots.merge(saved_other)
	m.main_slots = saved_main
	m.handle({"t": "slots", "l": {"main": saved_main, "guns": m.slots_of("guns"), "ammo": m.slots_of("ammo"), "armor": m.slots_of("armor")}})
	await get_tree().process_frame
	sent()
	hud.set_health(100, 250)
	check(hud.health_bar.visible and hud.health_bar.value == 100, "the health bar shows while hurt")
	hud.set_health(250, 250)
	check(not hud.health_bar.visible, "and hides at full health")
	hud.set_mining(40)
	check(hud.mining_bar.visible and hud.mining_bar.get_parent() == ui.quickbar, "mining progress sits over the quickbar")
	hud.set_mining(-1)

	# --- technologies (T) ---------------------------------------------------------------------
	m.handle({"t": "techs", "part": 1, "parts": 1, "l": [
		["automation", "a", [], [["automation-science-pack", 1]], 10, 10, 2, ""],
		["electronics", "b", ["automation"], [["automation-science-pack", 1]], 30, 15, 1, ""],
		["logistics-2", "c", ["electronics"], [["automation-science-pack", 1], ["logistic-science-pack", 1]], 200, 30, 0, ""]]})
	m.handle({"t": "rs", "cur": "", "pr": 0, "q": []})
	ui.research.selected = ""  # an earlier check selected "automation"
	key(KEY_T)
	await get_tree().process_frame
	await get_tree().process_frame
	var r = ui.research
	check(r.is_open() and ui.is_open(), "T opens the technology screen")
	check(r._slots.size() == 3 and r.selected == "electronics", "every technology is in the tree; an available one is selected")
	check(r._tree_slots["logistics-2"].position.y > r._tree_slots["electronics"].position.y and r._tree_slots["electronics"].position.y > r._tree_slots["automation"].position.y,
		"the tree: what it needs above the selected technology, what needs it below")
	check(r._list.get_child(0) == r._slots["electronics"] and r._list.get_child(2) == r._slots["automation"],
		"the list of technologies: available first, researched last")
	var start: Button = _find_button(r, "Start research")
	check(start != null and not start.disabled, "an available technology can be started")
	if start != null:
		start.pressed.emit()
		check(sent_one("research").get("name") == "electronics", "Start research sends it")
	m.handle({"t": "rs", "cur": "electronics", "pr": 400, "q": []})
	await get_tree().process_frame
	check(r._slots["electronics"].progress > 0.39 and r._slots["electronics"].queue_place == 1, "its slot shows the progress")
	var cancel_button: Button = _find_button(r, "Cancel research")
	check(cancel_button != null, "the research in progress can be cancelled")
	if cancel_button != null:
		cancel_button.pressed.emit()
		check(sent_one("research_cancel").get("name") == "electronics", "Cancel research sends it")
	# Issue #7: a trigger technology (2.x's red science: craft a lab) has no Start research button.
	var three := [["automation", "a", [], [["automation-science-pack", 1]], 10, 10, 2, ""],
		["electronics", "b", ["automation"], [["automation-science-pack", 1]], 30, 15, 1, ""],
		["logistics-2", "c", ["electronics"], [["automation-science-pack", 1], ["logistic-science-pack", 1]], 200, 30, 0, ""]]
	m.handle({"t": "techs", "part": 1, "parts": 1, "l": three + [["red-science", "d", ["automation"], [], 1, 0, 1, "craft-item"]]})
	m.handle({"t": "rs", "cur": "", "pr": 0, "q": []})
	r.select("red-science")
	await get_tree().process_frame
	check(_find_button(r, "Start research") == null and _find_button(r, "Add to queue") == null,
		"a trigger technology can't be started, as in Factorio")
	m.handle({"t": "techs", "part": 1, "parts": 1, "l": three})
	m.handle({"t": "rs", "cur": "electronics", "pr": 400, "q": []})
	await get_tree().process_frame
	r.select("logistics-2")
	await get_tree().process_frame
	start = _find_button(r, "Add to queue")
	# L12: a technology whose prerequisites are being researched or queued can be queued behind them, as in
	# Factorio (it was greyed before); --research-chain=off keeps the old rule.
	if r.research_chain:
		check(start != null and not start.disabled, "a technology whose prerequisite is being researched can be queued behind it")
	else:
		check(start != null and start.disabled, "a technology that isn't available yet can't be queued")
	ui.toggle_inventory()
	check(not ui.is_open(), "E closes the technology screen")
	key(KEY_T)
	await get_tree().process_frame
	key(KEY_T)
	await get_tree().process_frame
	check(not r.is_open(), "T again closes it")

	# --- keys that mustn't reach buttons, and the mouse over windows --------------------------
	ui.toggle_inventory()
	click_main(ui, 2)
	await get_tree().process_frame
	check(get_viewport().gui_get_focus_owner() == null, "nothing in the UI takes keyboard focus (Space, Enter, Tab, arrows stay game keys)")
	ui.close_all()
	ui.hand = {}
	player.cursor_item = ""
	check(not ui.mouse_over_gui() or DisplayServer.get_name() != "headless", "no window under a headless mouse")

	# --- tooltips and scale --------------------------------------------------------------------
	var tip = Kit.tooltip("Iron plate", [["100", "iron-plate"], ["Red", "", Kit.RED_TEXT]])
	check(tip is Control and tip.get_child_count() == 3, "a Factorio tooltip has its title and lines")
	tip.free()
	check(Kit.scale_for(720) == 0.75 and Kit.scale_for(899) == 0.75 and Kit.scale_for(900) == 1.0 and Kit.scale_for(0) == 1.0 and Kit.scale_for(1080) == 1.0 and Kit.scale_for(1440) == 1.25 and Kit.scale_for(1659) == 1.5
		and Kit.scale_for(2160) == 2.0, "UI scale like Factorio's: 1280x720 75%, 1600x900 and 1080p 100%, 2880x1659 150%")
	await _item_sounds_w4(hud, player)



## Blueprints and planners: Factorio's exchange strings, the library (B) with its books, search,
## moves and import, taking records into the cursor, the blueprint, book and planner windows and
## what they write back, the mod's undo entries, the selection highlight and quality cycling.


func _first_person_aim(hud: Hud) -> void:
	const G := preload("res://scripts/world/ground_height.gd")
	G.clear()
	var vp := SubViewport.new()
	vp.size = Vector2i(640, 360)
	vp.render_target_update_mode = SubViewport.UPDATE_DISABLED
	add_child(vp)
	var rig := CameraRig.new()
	vp.add_child(rig)
	await get_tree().process_frame  # its default view's deferred toggles
	if not rig.first_person:
		rig.toggle_first_person()
	var world := WorldMirror.new()
	world.pick_build_usec = 1 << 40  # the whole pick index at once (see _predictions)
	# Names without models: the boxes are the placeholders' heights (visuals.gd), whatever is read.
	world.protos.add_entities([
		[1, "fp-test-assembler", "assembling-machine", -1.5, -1.5, 1.5, 1.5, 120, 120, 120, 3, 3],
		[2, "fp-test-chest", "container", -0.5, -0.5, 0.5, 0.5, 200, 180, 0, 1, 1],
		[3, "fp-test-belt", "transport-belt", -0.5, -0.5, 0.5, 0.5, 200, 180, 0, 1, 1],
	])
	world.chunks[Vector2i.ZERO] = ChunkView.new()
	world._add([901, 1, 10 * 256 + 128, 7 * 256 + 128, 0])  # an assembler, its south face at y = 9
	world._add([902, 2, 20 * 256 + 128, 9 * 256 + 128, 0])  # a chest
	world._add([903, 3, 20 * 256 + 128, 7 * 256 + 128, 0])  # a belt behind it
	var machine: WorldMirror.Rec = world.entities[901]
	var chest: WorldMirror.Rec = world.entities[902]
	var belt: WorldMirror.Rec = world.entities[903]
	var input := PlayerInput.new()
	input.world = world
	input.hud = hud
	input.rig = rig
	input.tile_brush.pi = input
	input.cursor_item = ""
	input.fp_pick_models = true
	var look := func(at: Vector3, yaw: float, pitch: float) -> void:
		rig.global_position = at
		rig._look_yaw = yaw
		rig._look_pitch = pitch
		rig._process(0.0)
		input._update_ground()
	# Standing two tiles south of the assembler's face, looking level north at it.
	look.call(Vector3(10.5, 0, 11.0), 0.0, 0.0)
	var inside := Rect2(9, 6, 3, 3).has_point(input.ground)
	var unit_of := func(r: WorldMirror.Rec) -> String: return str(r.unit) if r != null else "nothing"
	check(input.hovered == machine and input.has_ground and inside,
		"K7: first person, looking level at a machine two tiles off selects it (hovered %s, cursor at %s)" % [unit_of.call(input.hovered), input.ground])
	# Looking down past a chest: the ray meets the ground on the belt behind it (3.5 tiles off).
	var past := rad_to_deg(atan(CameraRig.EYE_HEIGHT / 3.5))
	look.call(Vector3(20.5, 0, 11.0), 0.0, past)
	var ground_pt = rig.ground_point(rig.aim_position())
	check(ground_pt != null and Rect2(20, 7, 1, 1).has_point(Vector2(ground_pt.x, ground_pt.z)) and world.pick(Vector2(ground_pt.x, ground_pt.z)) == belt,
		"(the ray meets the ground on the belt behind the chest)")
	check(input.hovered == chest and Rect2(20, 9, 1, 1).has_point(input.ground),
		"K7: a belt behind a chest isn't picked through the chest: the chest is (hovered %s)" % unit_of.call(input.hovered))
	sent()
	input._rmb_down = true
	input._update_mining(0.0)
	var mines: Array = sent().filter(func(c: Dictionary) -> bool: return c.get("t") == "mine")
	check(mines.size() == 1 and int(mines[0].get("u", 0)) == 902, "K7: the right button mines the chest looked at, not the belt behind it: %s" % [mines])
	input._rmb_down = false
	input._update_mining(0.0)
	sent()
	# A car behind the chest (further along the ray than what it met) isn't hovered; one in front is.
	var car_behind := [77, 9, Vector2i.ZERO, Vector2(20.5, 6.0), Vector2.ONE, 0.0, 6.0]
	var car_front := [78, 9, Vector2i.ZERO, Vector2(20.5, 10.5), Vector2.ONE, 0.0, 0.5]
	check(input._nearer_than_aim(car_behind).is_empty() and input._nearer_than_aim(car_front) == car_front,
		"K7: a vehicle counts only in front of what the ray met")
	# Holding something: on the machine's side it goes just out from the face; on the chest's top, where the ray met it.
	input.cursor_item = "fp-test-chest"
	look.call(Vector3(10.5, 0, 11.0), 0.0, 0.0)
	var beside := input.build_point()
	check(input.hovered == null and not input._aim.is_empty(), "with something held nothing is hovered, as before, but the aim still decides where it goes")
	input.cursor_item = "fp-test-assembler"
	var beside_big := input.build_point()
	check(beside.is_equal_approx(Vector2(10.5, 9.5)) and absf(beside_big.y - 10.5) < 0.001,
		"K7: a held chest goes on the tile in front of the machine's face (%s), a held assembler as far out as it reaches (%s)" % [beside, beside_big])
	look.call(Vector3(20.5, 0, 11.0), 0.0, past)
	check(input.build_point() == input.ground, "on the chest's top the held entity stays where the ray met it (fast-replace, or red)")
	input.cursor_item = ""
	# Looking down at a belt with nothing in front: the belt, as before.
	look.call(Vector3(20.5, 0, 6.0), 180.0, rad_to_deg(atan(CameraRig.EYE_HEIGHT / 1.5)))
	check(input.hovered == belt, "looking down at a belt with nothing before it picks the belt")
	# Hills: the boxes stand on the ground under them, as the models do.
	var hill := Image.create(32, 32, false, Image.FORMAT_RF)
	hill.fill(Color(3.0, 0.0, 0.0))
	G.set_field(hill, Vector2(-64, -64), 4.0)
	G.flush()  # the grid job is waited for (--gh-async-grid applies it a few frames on)
	look.call(Vector3(10.5, 3.0, 11.0), 0.0, 0.0)
	check(input.hovered == machine, "K7: on a 3-tile hill, looking level at the machine standing on it picks it")
	G.clear()
	# --fp-pick=ground: the ground point picks, as before K7.
	input.fp_pick_models = false
	look.call(Vector3(10.5, 0, 11.0), 0.0, 0.0)
	var level_old := input.hovered
	look.call(Vector3(20.5, 0, 11.0), 0.0, past)
	check(level_old == null and input.hovered == belt and input._aim.is_empty(),
		"--fp-pick=ground: a level look picks nothing and the belt behind the chest is picked, as before")
	input.fp_pick_models = true
	rig.toggle_first_person()
	input._update_ground()
	check(input._aim.is_empty(), "out of first person the ray pick stays off")
	hud.ui.set_selected(null)
	input.free()
	var cv0: ChunkView = world.chunks[Vector2i.ZERO]
	world.chunks.clear()
	cv0.free()
	world.free()
	vp.queue_free()
	await get_tree().process_frame


## Step 6 (add-on API 1.7): an add-on's camera taken with take({"input": false, "aim": "center"})
## aims the player's controls at the middle of the screen (camera_rig.gd aims_center): looking level
## at a machine from the add-on's camera hovers it (the mouse's ray, as before, met nothing there); a
## camera modifier's offset cuts first person's pick reach by its length, so a moved eye never picks
## further than the player's own; and the mouse no longer turns the hidden first-person view while an
## add-on has the camera.


func _center_aim(hud: Hud) -> void:
	const G := preload("res://scripts/world/ground_height.gd")
	G.clear()
	var vp := SubViewport.new()
	vp.size = Vector2i(640, 360)
	vp.render_target_update_mode = SubViewport.UPDATE_DISABLED
	add_child(vp)
	var rig := CameraRig.new()
	vp.add_child(rig)
	await get_tree().process_frame  # its default view's deferred toggles
	if rig.first_person:
		rig.toggle_first_person()
	var world := WorldMirror.new()
	world.pick_build_usec = 1 << 40
	world.protos.add_entities([
		[1, "ca-test-assembler", "assembling-machine", -1.5, -1.5, 1.5, 1.5, 120, 120, 120, 3, 3],
		[2, "ca-test-chest", "container", -0.5, -0.5, 0.5, 0.5, 200, 180, 0, 1, 1],
	])
	world.chunks[Vector2i.ZERO] = ChunkView.new()
	world._add([911, 1, 10 * 256 + 128, 7 * 256 + 128, 0])  # an assembler, its south face at y = 9
	var machine: WorldMirror.Rec = world.entities[911]
	var input := PlayerInput.new()
	input.world = world
	input.hud = hud
	input.rig = rig
	input.tile_brush.pi = input
	input.cursor_item = ""
	input.fp_pick_models = true
	var unit_of := func(r: WorldMirror.Rec) -> String: return str(r.unit) if r != null else "nothing"
	# An add-on's camera two tiles south of the face, at eye height, looking level north at it.
	var shot := Transform3D(Basis.IDENTITY, Vector3(10.5, CameraRig.EYE_HEIGHT, 11.0))
	rig.take_over()
	rig.camera.global_transform = shot
	input._update_ground()
	var plain := [rig.aims_center(), input.hovered]
	rig.hand_back()
	rig.take_over(true)
	rig.camera.global_transform = shot
	input._update_ground()
	check(not plain[0] and plain[1] != machine and rig.aims_center() and input.hovered == machine and Rect2(9, 6, 3, 3).has_point(input.ground),
		"aim center: an add-on's camera with aim center hovers the machine on its centre ray (without: %s), cursor at %s" % [unit_of.call(plain[1]), input.ground])
	# The mouse doesn't turn the hidden first-person view while an add-on has the camera.
	rig.hand_back()
	rig.toggle_first_person()
	rig.take_over(true)
	var yaw0 := rig._look_yaw
	var motion := InputEventMouseMotion.new()
	motion.relative = Vector2(40, 0)
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	var captured := Input.mouse_mode == Input.MOUSE_MODE_CAPTURED
	input._unhandled_input(motion)
	var yaw_taken := rig._look_yaw
	rig.hand_back()
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	input._unhandled_input(motion)
	var yaw_own := rig._look_yaw
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	if captured:
		check(yaw_taken == yaw0 and yaw_own != yaw0, "aim center: the mouse turns first person's view only while no add-on has the camera: %s %s %s" % [yaw0, yaw_taken, yaw_own])
	else:
		print("(the mouse can't be captured headless: the mouse look check is left out)")
	rig._look_yaw = yaw0
	# First person's pick reach with a modifier: a chest whose face is 64.5 tiles off is out of reach;
	# an offset of 1.5 forward brings the eye to 63 from it, still out of reach (64 less 1.5).
	var picks := {}
	for d: float in [63.5, 65.0]:
		world._add([920, 2, int((-40.5 + d) * 256), int(16.5 * 256), 0])
		for o: float in [0.0, 1.5]:
			rig.set_modifier(Vector3(0, 0, -o), Vector3.ZERO, 0.0)
			rig.global_position = Vector3(-40.5, 0, 16.5)
			rig._look_yaw = -90.0
			rig._look_pitch = rad_to_deg(atan2(CameraRig.EYE_HEIGHT - 0.4, d))
			rig._process(0.0)
			input._aim_from(rig.aim_position(), null)
			picks["%s@%s" % [d, o]] = not input._aim.is_empty()
		world._remove(920)
	var reach_cut := rig.modifier_reach()
	rig.set_modifier(Vector3.ZERO, Vector3.ZERO, 0.0)
	rig._process(0.0)
	check(picks == {"63.5@0.0": true, "63.5@1.5": true, "65.0@0.0": false, "65.0@1.5": false} and is_equal_approx(reach_cut, 1.5),
		"aim center: a 1.5-tile modifier cuts the pick's reach by 1.5 (AIM_RANGE %d): the eye moved closer picks nothing the player's own eye couldn't: %s" % [PlayerInput.AIM_RANGE, picks])
	rig.toggle_first_person()
	hud.ui.set_selected(null)
	input.free()
	var cv0: ChunkView = world.chunks[Vector2i.ZERO]
	world.chunks.clear()
	cv0.free()
	world.free()
	vp.queue_free()
	await get_tree().process_frame


## K23: a finished research (`rdone`) plays Factorio's research_completed chime once a tick however many
## finished, writes "<icon> <name> researched." in the console for each (an infinite one at the level
## it finished), and the research panel shows the last one's icon and "<name> finished. Press T." until
## the next research starts.


## The scenario's goal (`goal`) at the top left, in the words of the campaign's own locale, until it is empty.
func _goal_text(hud: Hud) -> void:
	const ItemIcons := preload("res://scripts/world/item_icons.gd")
	const LocaleNames := preload("res://scripts/world/locale_names.gd")
	var ui = hud.ui
	var m = ui.model
	var g = ui.goal_frame
	var data := ProjectSettings.globalize_path("user://goal_text_test")
	var write := func(path: String, text: String) -> void:
		DirAccess.make_dir_recursive_absolute(data.path_join(path).get_base_dir())
		var file := FileAccess.open(data.path_join(path), FileAccess.WRITE)
		file.store_string(text)
		file.close()
	write.call("core/locale/en/core.cfg", "[gui-goal-description]\ntitle=T-objective\n[control-keys]\nmouse-button-2=T-right\n")
	write.call("base/campaigns/tut/level-01/locale/en/level.cfg", "goal-ore=T-mine __1__\\nT-now\n[more]\ndeep=T-deep\n")
	write.call("base/campaigns/tut/locale/en/all.cfg", "goal-shared=T-shared\ngoal-keys=__CONTROL_MOVE__, __CONTROL__mine__, __CONTROL__open-character-gui__, __CONTROL__confirm-gui__, __CONTROL__no-key__\n")
	write.call("base/scenarios/supply/locale/en/supply.cfg", "goal-ore=T-supply __1__\n")
	ItemIcons.factorio_data_dir()
	var was_dir: String = ItemIcons.data_dir
	var was_language: String = LocaleNames.language
	ItemIcons.data_dir = data
	LocaleNames.language = "en"
	LocaleNames.forget_texts()
	ui.close_all()
	check(not g.visible, "no goal, no frame")
	check(m.handle({"t": "goal", "text": ["goal-ore", 5], "lv": "level-01", "cp": "tut"}) and g.visible and g.text == "T-mine 5\nT-now",
		"`goal` shows the campaign's own text with its number: %s" % g.text)
	await get_tree().process_frame
	ui.layout()
	await get_tree().process_frame
	ui.layout()
	check(_texts(g) == ["T-objective", "T-mine 5\nT-now"], "under Factorio's title: %s" % [_texts(g)])
	check(g.get_index() < ui.window.get_index(), "under every window")
	check(g.position.x == Kit.px(8) and g.position.y >= Kit.px(56), "at the top left, under the button row: %s" % g.position)
	var kept: Node = g.get_child(0)
	m.handle({"t": "goal", "text": ["goal-ore", 5], "lv": "level-01", "cp": "tut"})
	check(g.get_child(0) == kept, "said again: not built again")
	for row: Array in [[["goal-shared"], "level-01", "tut", "T-shared"], [["more.deep"], "level-01", "tut", "T-deep"],
			[["goal-ore", 2], "supply", "", "T-supply 2"], ["Plain", "mine", "", "Plain"]]:
		m.handle({"t": "goal", "text": row[0], "lv": row[1], "cp": row[2]})
		check(g.text == row[3], "%s of %s %s: %s" % [row[0], row[2], row[1], g.text])
	m.handle({"t": "goal", "text": ["goal-ore", 5], "lv": "../campaigns/tut/level-01", "cp": ""})
	check(g.text == "" and not g.visible, "a level's name can't leave its folder, and a text that isn't found isn't shown: %s" % g.text)
	m.handle({"t": "goal", "text": "Plain", "lv": "mine"})
	m.handle({"t": "goal", "text": ["", ["goal-shared"], " ", ["goal-gone"]], "lv": "level-01", "cp": "tut"})
	check(g.text == "" and not g.visible, "nor is one with a part that isn't found: %s" % g.text)
	m.handle({"t": "goal", "text": ["goal-keys"], "lv": "level-01", "cp": "tut"})
	var keys: Array = Array(str(_texts(g).back()).split(", "))
	var e_key: String = Controls.keys_text("open_screen").get_slice(" / ", 0)
	check(keys.slice(-4) == ["T-right", e_key, e_key, "no-key"] and not g.text.contains("__") and str(keys[0]).begins_with(Controls.keys_text("move_up").get_slice(" / ", 0)),
		"controls are the keys to press in Zenith: %s" % [keys])
	m.handle({"t": "goal", "text": "word ".repeat(200), "lv": "mine"})
	await get_tree().process_frame
	check(g.get_combined_minimum_size().x <= Kit.px(564), "a long line wraps at Factorio's width: %s" % g.get_combined_minimum_size())
	m.handle({"t": "goal", "text": "", "lv": "mine"})
	ui.layout()
	check(not g.visible and g.text == "", "an empty text takes it away")
	m.handle({"t": "goal", "text": "Plain", "lv": "mine"})
	m.goal_changed.emit({})
	check(not g.visible, "a new game's welcome forgets it")
	g.enabled = false
	m.handle({"t": "goal", "text": "Plain", "lv": "mine"})
	ui.layout()
	check(not g.visible, "--goal-text=off: nothing")
	g.enabled = true
	ItemIcons.data_dir = was_dir
	LocaleNames.language = was_language
	LocaleNames.forget_texts()


func _win_screen(hud: Hud) -> void:
	const ItemIcons := preload("res://scripts/world/item_icons.gd")
	const LocaleNames := preload("res://scripts/world/locale_names.gd")
	const Sfx := preload("res://scripts/fx/sfx.gd")
	var ui = hud.ui
	var m = ui.model
	var w = ui.win_screen
	# An install of its own, with other words than Factorio's.
	var data := ProjectSettings.globalize_path("user://win_screen_test")
	var write := func(path: String, text: String) -> void:
		DirAccess.make_dir_recursive_absolute(data.path_join(path).get_base_dir())
		var file := FileAccess.open(data.path_join(path), FileAccess.WRITE)
		file.store_string(text)
		file.close()
	write.call("core/locale/en/core.cfg", "[other]\nvictory=no\n[gui-game-finished]\nvictory=T-won\nlost=T-lost\ntime-played=T-time\ncontinue=T-go\n")
	write.call("base/scenarios/freeplay/locale/en/freeplay.cfg", "victory-message=[font=default-bold]T-base[/font]\\nT-more\n"
		+ "victory-message-space-age=T-space\nvictory-bullet-point-1=T-one\nvictory-bullet-point-4=T-four\nvictory-final-message=T-end\n")
	write.call("base/script/freeplay/none", "")
	Image.create(4, 6, false, Image.FORMAT_RGBA8).save_png(data.path_join("base/script/freeplay/victory.png"))
	ItemIcons.factorio_data_dir()
	var was_dir: String = ItemIcons.data_dir
	var was_language: String = LocaleNames.language
	ItemIcons.data_dir = data
	LocaleNames.language = "en"
	LocaleNames.forget_texts()
	var ears := GDScript.new()
	ears.source_code = "extends Node\nvar played := []\nfunc utility(name: String, pos: Variant = null, kind := \"\") -> bool:\n\tplayed.append(name)\n\treturn true\n"
	ears.reload()
	var heard: Node = ears.new()
	var was_sfx = Sfx.instance
	Sfx.instance = heard
	ui.close_all()
	check(m.handle({"t": "won", "k": 5, "r": 9, "w": 1, "played": 60 * 3725, "sa": 0, "lv": "freeplay"}) and w.is_open(), "`won` shows the win screen")
	await get_tree().process_frame
	var said: Array = _texts(w)
	check(said == ["T-won", "T-base\nT-more", "• T-one", "• T-four", "T-end", "T-time: 1:02:05", "T-go"],
		"in the install's words: title, message, points, closing line, time played, Continue: %s" % [said])
	check(w.find_child("Picture", true, false) != null, "with freeplay's picture")
	check(heard.played == ["game_won"], "and plays game_won once: %s" % [heard.played])
	check(w.mouse_filter == Control.MOUSE_FILTER_STOP, "the world behind takes no clicks")
	_find_button(w, "T-go").pressed.emit()
	check(not w.is_open(), "Continue closes it")
	for code: Key in [KEY_E, KEY_ENTER]:
		m.handle({"t": "won", "w": 1, "played": 0, "sa": 1, "lv": "freeplay"})
		said = _texts(w)
		check(said.has("T-space") and not said.has("T-base\nT-more"), "Space Age's message with it: %s" % [said])
		key(code)
		await get_tree().process_frame
		check(not w.is_open() and not ui.is_open(), "%s presses Continue, and nothing else" % OS.get_keycode_string(code))
	# Under the Esc menu (main.gd set_game_input) Enter and E are the menu's.
	var keys_were: bool = ui.is_processing_unhandled_input()
	m.handle({"t": "won", "w": 1, "played": 0, "sa": 1, "lv": "freeplay"})
	ui.set_game_keys(false)
	for code: Key in [KEY_E, KEY_ENTER]:
		key(code)
		await get_tree().process_frame
		check(w.is_open(), "%s under a menu leaves the win screen open" % OS.get_keycode_string(code))
	ui.set_game_keys(true)
	key(KEY_ENTER)
	await get_tree().process_frame
	check(not w.is_open(), "and closes it once the menu is gone")
	ui.set_process_unhandled_input(keys_were)
	ui.close_all()
	m.handle({"t": "won", "w": 1, "played": 0, "sa": 0, "lv": "sandbox"})
	check(_texts(w) == ["T-won", "T-time: 0:00:00", "T-go"] and w.find_child("Picture", true, false) == null,
		"another scenario: the title without freeplay's words: %s" % [_texts(w)])
	heard.played.clear()
	m.handle({"t": "won", "w": 0, "played": 0, "sa": 0, "lv": "freeplay"})
	check(_texts(w) == ["T-lost", "T-time: 0:00:00", "T-go"] and heard.played == ["game_lost"], "lost: its title and sound: %s %s" % [_texts(w), heard.played])
	w.confirm()
	ItemIcons.data_dir = ""
	LocaleNames.forget_texts()
	m.handle({"t": "won", "w": 1, "played": 0, "sa": 0, "lv": "freeplay"})
	check(_texts(w) == ["You won", "Time played: 0:00:00", "Continue"], "without an install: our words: %s" % [_texts(w)])
	w.confirm()
	heard.played.clear()
	w.enabled = false
	m.handle({"t": "won", "w": 1, "played": 0, "sa": 0, "lv": "freeplay"})
	check(not w.is_open() and heard.played.is_empty(), "--win-screen=off: nothing")
	w.enabled = true
	# A client that doesn't know a message (an older one and `won`) leaves it alone.
	check(not m.handle({"t": "won_later", "k": 6, "r": 10}) and not w.is_open(), "an unknown message is dropped")
	Sfx.instance = was_sfx
	heard.free()
	ItemIcons.data_dir = was_dir
	LocaleNames.language = was_language
	LocaleNames.forget_texts()


func _research_done(hud: Hud) -> void:
	var ui = hud.ui
	var m = ui.model
	var r = ui.research_hud
	var chimes := [0]
	var was_chime: Callable = ui.research_chime
	ui.research_chime = func() -> void: chimes[0] += 1
	var saved_techs: Dictionary = m.techs.duplicate(true)
	var lines_at_start: int = m.chat_log.size()
	var lines_before := lines_at_start
	var plain := {"order": "a", "prerequisites": [], "ingredients": [], "count": 10, "seconds": 10.0, "state": 1, "trigger": "",
		"effects": [], "level": 1, "max_level": 1, "trigger_detail": [], "saved": 0.0, "formula": ""}
	m.techs["automation"] = plain.duplicate()
	m.techs["logistics"] = plain.duplicate()
	var infinite: Dictionary = plain.duplicate()
	infinite["level"] = 7
	infinite["max_level"] = -1
	m.techs["mining-productivity-3"] = infinite
	m.techs_rev += 1
	m.handle({"t": "rs", "cur": "automation", "pr": 990, "q": []})
	await get_tree().process_frame
	check(r._name.text == Kit.tech_name("automation") and r._percent.text == "99%", "K23: researching automation, 99%%: %s" % r._name.text)

	m.handle({"t": "rdone", "k": 900, "r": 1, "tick": 899, "l": [["automation", 0]]})
	await get_tree().process_frame
	check(chimes[0] == 1, "K23: a finished research plays the chime once: %d" % chimes[0])
	var added: Array = m.chat_log.slice(lines_before)
	check(added.size() == 1 and str(added[0][0]) == "" and str(added[0][1]) == "[technology=automation] %s researched." % Kit.tech_name("automation"),
		"K23: its console line is Factorio's technology-researched, the technology's icon and name: %s" % [added])
	var tokens: Array = RichText.parse(str(added[0][1])) if added.size() == 1 else []
	check(not tokens.is_empty() and tokens[0]["t"] == "icon" and tokens[0]["kind"] == "technology" and tokens[0]["name"] == "automation",
		"K23: the line starts with the technology's icon: %s" % [tokens])
	check(m.research == "" and r.finished == "automation" and r._name.text == "%s finished. Press T." % Kit.tech_name("automation")
		and r._percent.text == "100%" and not r._hint.visible,
		"K23: the research panel says it finished (before the next rs): %s, %s" % [r._name.text, r._percent.text])
	var icon: Texture2D = GuiAssets.tech_icon("automation")
	check(r._icon.texture == icon or icon == null, "K23: with the technology's icon: %s" % r._icon.texture)
	var shown: bool = ui.chat._lines.get_child_count() > 0 and (ui.chat._lines.get_child(ui.chat._lines.get_child_count() - 1) as RichTextLabel).get_parsed_text().ends_with("researched.")
	check(shown, "K23: the console shows the line")
	m.handle({"t": "rs", "cur": "", "pr": 0, "q": []})
	await get_tree().process_frame
	check(r.finished == "automation" and r._name.text.ends_with("finished. Press T."), "K23: it stays after rs says nothing is researched: %s" % r._name.text)

	# Two in one tick: one chime, a line each; an infinite one with the level it finished.
	m.handle({"t": "rs", "cur": "mining-productivity-3", "pr": 999, "q": []})
	await get_tree().process_frame
	check(r._name.text == Kit.tech_level_name("mining-productivity-3", 7), "K23: an infinite research in progress at its level: %s" % r._name.text)
	lines_before = m.chat_log.size()
	m.handle({"t": "rdone", "k": 1200, "r": 2, "tick": 1199, "l": [["logistics", 0], ["mining-productivity-3", 7]]})
	m.handle({"t": "rdone", "k": 1200, "r": 3, "tick": 1199, "l": [["automation", 0]]})  # the same tick, another message
	await get_tree().process_frame
	added = m.chat_log.slice(lines_before)
	var mining := Kit.tech_level_name("mining-productivity-3", 7)
	check(chimes[0] == 2, "K23: several in one tick chime once (Factorio 2.0.34): %d chimes in all" % chimes[0])
	check(added.size() == 3 and str(added[0][1]) == "[technology=logistics] %s researched." % Kit.tech_name("logistics")
		and str(added[1][1]) == "[technology=mining-productivity-3] %s researched." % mining and mining.ends_with(" 7"),
		"K23: each gets its line, the infinite one with its level: %s" % [added])
	check(r.finished == "automation", "K23: the panel shows the last one: %s" % r.finished)
	m.handle({"t": "rdone", "k": 1300, "r": 4, "tick": 1299, "l": [["mining-productivity-3", 8]], "n": 4})
	await get_tree().process_frame
	check(chimes[0] == 3 and r.finished == "mining-productivity-3" and r._name.text == "%s finished. Press T." % Kit.tech_level_name("mining-productivity-3", 8)
		and str(m.chat_log[-1][1]) == "4 more technologies researched.",
		"K23: an infinite one finished: its level in the panel; n's rest in one line: %s / %s" % [r._name.text, m.chat_log[-1][1]])
	m.handle({"t": "rs", "cur": "logistics", "pr": 0, "q": []})
	await get_tree().process_frame
	check(r.finished == "" and r._name.text == Kit.tech_name("logistics"), "K23: the next research clears it: %s" % r._name.text)
	# Something else finishing (a trigger technology) while a research runs: chime and line, the panel
	# keeps the research in progress.
	m.handle({"t": "rdone", "k": 1350, "r": 5, "tick": 1349, "l": [["automation", 0]]})
	await get_tree().process_frame
	check(chimes[0] == 4 and m.research == "logistics" and r._name.text == Kit.tech_name("logistics")
		and str(m.chat_log[-1][1]).ends_with(" researched."), "K23: another technology finishing keeps the research in progress: %s" % r._name.text)
	# A bridge before `rdone`: its msg with `tech` is said the same way (main.gd turns it into an rdone
	# with the message's k).
	m.handle({"t": "rs", "cur": "", "pr": 0, "q": []})
	m.handle({"t": "rdone", "k": 1400, "l": [["automation", 0]]})
	await get_tree().process_frame
	check(chimes[0] == 5 and r.finished == "automation", "K23: an rdone without its own tick chimes by k")
	m.handle({"t": "rdone", "l": [[]], "tick": 1500})
	m.handle({"t": "rdone", "l": "x", "tick": 1501})
	check(chimes[0] == 5, "K23: an rdone naming nothing plays nothing")

	ui.research_chime = was_chime
	m.chat_log.resize(mini(m.chat_log.size(), lines_at_start))
	m.handle({"t": "rs", "cur": "", "pr": 0, "q": []})
	m.techs.clear()
	m.techs.merge(saved_techs)
	m.techs_rev += 1
	r.finished = ""
	r.finished_level = 0
	await get_tree().process_frame


## The latency layer (FFF #83): what is built shows at once, before the game confirms it, and
## goes when the game's entity is drawn or the game has moved on without it.
## J20 and J27: what the character mines goes from the world on the bridge's `mnd` (the tick it is mined,
## ahead of its `del`), a record of it coming before the `del` (read before the mining) is left out, and
## its items fly to the character; a drill with nothing left to mine has Factorio's resources-depleted
## icon over it, not a button on the alert bar.


func _mining_feedback(hud: Hud) -> void:
	var ui = hud.ui
	var m: UiModel = ui.model
	var world := WorldMirror.new()
	world.protos.add_entities([
		[1, "transport-belt", "transport-belt", -0.5, -0.5, 0.5, 0.5, 200, 180, 0, 1, 1],
		[2, "tree-01", "tree", -0.5, -0.5, 0.5, 0.5, 60, 120, 60, 1, 1],
		[3, "electric-mining-drill", "mining-drill", -1.5, -1.5, 1.5, 1.5, 120, 120, 120, 3, 3],
	])
	world.chunks[Vector2i.ZERO] = ChunkView.new()
	world._add([90, 1, 4 * 256 + 128, 4 * 256 + 128, 4])
	world._add([0, 2, 6 * 256 + 128, 4 * 256 + 128, 0])
	var tree_key = WorldMirror.static_key(2, 6 * 256 + 128, 4 * 256 + 128)
	check(world.entities.has(90) and world.entities.has(tree_key), "J20: a belt and a tree in the world")
	world._dirty.clear()
	var belt_mnd := {"t": "mnd", "u": 90, "p": 1, "x": 4 * 256 + 128, "y": 4 * 256 + 128, "g": 1,
		"l": [["transport-belt", 1], ["iron-plate", 3]]}
	world.mined(belt_mnd)
	ui.mined(belt_mnd)
	check(not world.entities.has(90) and world._dirty.has(Vector2i.ZERO),
		"J20: the mined belt leaves the world on `mnd`, its chunk drawn again, without waiting for the `del`")
	var flights: Array = ui.flying._flights
	check(flights.size() >= 2 and str(flights[-2][0]) == "transport-belt" and str(flights[-1][0]) == "iron-plate"
		and str(flights[-1][1]) == "+3" and str(flights[-1][3]) == "character" and flights[-1][2] is Vector3,
		"J20: the belt and the items it carried fly from where it was to the character: %s" % [flights.slice(-2)])
	flights.clear()  # (the test's avatar has no ground for "character" to land on)
	world._add([90, 1, 4 * 256 + 128, 4 * 256 + 128, 4])
	check(not world.entities.has(90), "J20: a record of it read before the mining (a snapshot or `upd` ahead of the `del`) is left out")
	world.handle({"t": "del", "u": 90, "p": 1, "x": 4 * 256 + 128, "y": 4 * 256 + 128})
	check(not world._mined_early.has(90), "J20: its `del` ends that")
	world._add([90, 1, 4 * 256 + 128, 4 * 256 + 128, 4])
	check(world.entities.has(90), "J20: after the `del` a record of that unit is taken again")
	var ore_mnd := {"t": "mnd", "u": 0, "p": 2, "x": 6 * 256 + 128, "y": 4 * 256 + 128, "g": 0, "l": [["wood", 4]]}
	world.mined(ore_mnd)
	check(world.entities.has(tree_key), "J20: `g` 0 (ore mined a unit at a time) leaves the entity")
	world.mined({"t": "mnd", "u": 0, "p": 2, "x": 6 * 256 + 128, "y": 4 * 256 + 128, "g": 1, "l": [["wood", 4]]})
	check(not world.entities.has(tree_key), "J20: a tree (no unit number) goes by its prototype and place")
	for cv in world.chunks.values():
		cv.free()
	world.free()

	# --- J27: a drill with nothing left to mine ------------------------------------------------------
	check(AlertIconsScript.DRAWN.has("depleted") and str(AlertIconsScript.DRAWN["depleted"][0]) == "resources-depleted-icon.png",
		"J27: the depleted drill's icon is Factorio's resources-depleted-icon.png")
	var icons := AlertIconsScript.new()
	add_child(icons)
	var fake_world := GDScript.new()
	fake_world.source_code = "extends RefCounted\nvar entities := {}\n"
	fake_world.reload()
	var fw = fake_world.new()
	var drill_rec := WorldMirror.Rec.new()
	drill_rec.key = 31
	drill_rec.unit = 31
	drill_rec.pos = Vector2(12, 8)
	fw.entities[31] = drill_rec
	icons.world = fw
	icons.show_alerts({"depleted": [{"position": Vector2(12, 8), "si": 1, "unit": 31}]}, 1)
	check(icons.shown.get("depleted") == 1 and is_equal_approx((icons.placed["depleted"][0] as Vector3).x, 12.0),
		"J27: the icon over the drill, where the world draws it: %s" % [icons.placed.get("depleted")])
	icons.world = null
	icons.queue_free()
	m.handle({"t": "al", "l": [["depleted", 1, [[12 * 256, 8 * 256, 1, "electric-mining-drill", 31, "no_minable_resources"]]]]})
	await get_tree().process_frame
	var bar_button = ui.alerts._buttons.get("depleted")
	check(bar_button == null or not bar_button.visible, "J27: no button on the alert bar (Factorio has no alert for it)")
	m.handle({"t": "al", "l": []})
	await get_tree().process_frame


## Issue #24: the right button held on something out of the character's reach (ore past its
## resource reach, a furnace past its reach) sends the `mine` (the bridge says "Out of reach") but gives
## no swing hint, so fx.gd plays no swing sound, sparks or dust; within reach the hint is as before;
## the bridge's "Out of reach" stops a swing the client let start and keeps it stopped on that target
## until the character moves; `--mine-reach-check=off` swings at anything, as before.


func _mine_reach(hud: Hud) -> void:
	var m: UiModel = hud.ui.model
	var had_info: Dictionary = m.character_info
	m.character_info = {}  # Factorio 2.1's base reach until `cinfo`: 10, resources 2.7
	var world := WorldMirror.new()
	world.pick_build_usec = 1 << 40  # the whole pick index at once (see _predictions): the sections run in one frame
	world.protos.add_entities([
		[1, "iron-ore", "resource", -0.5, -0.5, 0.5, 0.5, 100, 120, 140, 1, 1],
		[2, "stone-furnace", "furnace", -0.5, -0.5, 0.5, 0.5, 60, 120, 60, 1, 1],
	])
	world.chunks[Vector2i.ZERO] = ChunkView.new()
	world._add([0, 1, 5 * 256 + 128, 128, 0])  # ore 5 tiles off: past 2.7 to its edge
	world._add([0, 1, 2 * 256 + 128, 128, 0])  # ore 2 tiles off: in reach
	world._add([0, 2, 14 * 256 + 128, 128, 0])  # a furnace 14 tiles off: past 10
	world._add([0, 2, 8 * 256 + 128, 128, 0])  # a furnace 8 tiles off
	var input := PlayerInput.new()
	input.world = world
	input.hud = hud
	input.tile_brush.pi = input
	input.cursor_item = ""
	var body := Avatar.new()
	body.position = Vector3(0.5, 0.0, 0.5)
	input.avatar = body
	input.has_ground = true
	var none := Vector2(INF, INF)
	var press := func(at: Vector2) -> Vector2:
		input.ground = at
		input._rmb_down = true
		input._mine_timer = 0.0
		input._update_mining(0.016)
		return body.mining_for_sound()
	var release := func() -> void:
		input._rmb_down = false
		input._update_mining(0.016)
	sent()
	var far_ore: Vector2 = press.call(Vector2(5.5, 0.5))
	var far_mines: Array = sent().filter(func(c: Dictionary) -> bool: return c.get("t") == "mine")
	check(far_ore == none and far_mines.size() == 1,
		"issue #24: ore 5 tiles off (past its 2.7 reach): the `mine` is sent, no swing: %s %s" % [far_ore, far_mines])
	var near_ore: Vector2 = press.call(Vector2(2.5, 0.5))
	check(near_ore == Vector2(2.5, 0.5), "issue #24: ore 2 tiles off swings on the click, as before: %s" % near_ore)
	release.call()
	var far_tree: Vector2 = press.call(Vector2(14.5, 0.5))
	release.call()
	var near_tree: Vector2 = press.call(Vector2(8.5, 0.5))
	check(far_tree == none and near_tree == Vector2(8.5, 0.5),
		"issue #24: a furnace 14 tiles off doesn't swing, one 8 off does (reach 10): %s %s" % [far_tree, near_tree])
	# The bridge refuses (its reach is the real character's): the swing stops and stays stopped.
	input.heard_message("Out of reach")
	var refused := body.mining_for_sound()
	var held: Vector2 = press.call(Vector2(8.5, 0.5))
	check(refused == none and held == none,
		"issue #24: the bridge's \"Out of reach\" stops the swing, held on the same target it stays stopped: %s %s" % [refused, held])
	body.position = Vector3(1.5, 0.0, 0.5)
	var moved: Vector2 = press.call(Vector2(8.5, 0.5))
	check(moved == Vector2(8.5, 0.5), "issue #24: the character moving tries it again: %s" % moved)
	release.call()
	# A bigger reach from `cinfo` (bonuses): the ore 5 off is in reach.
	m.character_info = {"reach": 100, "rreach": 40}
	var bonus_ore: Vector2 = press.call(Vector2(5.5, 0.5))
	release.call()
	check(bonus_ore == Vector2(5.5, 0.5), "issue #24: the reach from `cinfo` counts (resource reach 4): %s" % bonus_ore)
	m.character_info = {}
	# Refusals for other reasons (can_hand_mine): uranium in reach, swept across three tiles. The first
	# tile's swing stops on "This needs a mining drill" and no later tile of it swings; iron ore in the
	# same hold still does; let go and pressed again, uranium is tried again.
	world.protos.add_entities([[3, "uranium-ore", "resource", -0.5, -0.5, 0.5, 0.5, 80, 200, 40, 1, 1],
		[4, "foreign-chest", "container", -0.5, -0.5, 0.5, 0.5, 200, 180, 0, 1, 1]])
	for x in [1, 2, 3]:
		world._add([0, 3, x * 256 + 128, 2 * 256 + 128, 0])
	world._add([95, 4, 4 * 256 + 128, 4 * 256 + 128, 0])
	var swept: Array = []
	swept.append(press.call(Vector2(1.5, 2.5)))
	input.heard_message("This needs a mining drill")
	swept.append(body.mining_for_sound())
	swept.append(press.call(Vector2(2.5, 2.5)))
	swept.append(press.call(Vector2(3.5, 2.5)))
	var iron_after: Vector2 = press.call(Vector2(2.5, 0.5))
	check(swept[0] == Vector2(1.5, 2.5) and swept.slice(1).all(func(v: Vector2) -> bool: return v == none)
		and iron_after == Vector2(2.5, 0.5),
		"issue #24: \"This needs a mining drill\" stops the swing on uranium and the sweep over the patch stays silent; iron ore still swings: %s %s" % [swept, iron_after])
	release.call()
	var uranium_again: Vector2 = press.call(Vector2(2.5, 2.5))
	# "Can't mine that" (another force's chest): stopped on that target, the character moving changes nothing.
	var chest_first: Vector2 = press.call(Vector2(4.5, 4.5))
	input.heard_message("Can't mine that")
	body.position = Vector3(2.0, 0.0, 0.5)
	var chest_held: Vector2 = press.call(Vector2(4.5, 4.5))
	release.call()
	body.position = Vector3(1.5, 0.0, 0.5)
	check(uranium_again == Vector2(2.5, 2.5) and chest_first == Vector2(4.5, 4.5) and chest_held == none,
		"issue #24: uranium is tried again after a release; \"Can't mine that\" stops the swing on that chest, moving or not: %s %s %s" % [uranium_again, chest_first, chest_held])
	check(PlayerInput.MINE_REFUSALS.has("This needs a pump or drill") and PlayerInput.MINE_REFUSALS.size() == 4,
		"issue #24: every reason can_hand_mine refuses with is known: %s" % [PlayerInput.MINE_REFUSALS.keys()])
	press.call(Vector2(4.5, 4.5))
	input.heard_message("Your permission group \"Default\" doesn't allow this: Begin mining", true)
	var forbidden_now := body.mining_for_sound()
	var forbidden_next: Vector2 = press.call(Vector2(2.5, 2.5))
	release.call()
	var forbidden_after: Vector2 = press.call(Vector2(4.5, 4.5))
	release.call()
	check(forbidden_now == none and forbidden_next == none and forbidden_after == Vector2(4.5, 4.5),
		"permissions: a forbidden hand mine stops the swing at everything until the button is let go: %s %s %s" % [forbidden_now, forbidden_next, forbidden_after])
	# --mine-reach-check=off: uranium swept swings throughout, as before.
	PlayerInput.mine_reach_check = false
	var old_swept: Array = []
	old_swept.append(press.call(Vector2(1.5, 2.5)))
	input.heard_message("This needs a mining drill")
	old_swept.append(press.call(Vector2(2.5, 2.5)))
	old_swept.append(press.call(Vector2(3.5, 2.5)))
	release.call()
	PlayerInput.mine_reach_check = true
	check(old_swept == [Vector2(1.5, 2.5), Vector2(2.5, 2.5), Vector2(3.5, 2.5)],
		"issue #24: --mine-reach-check=off swings over the uranium patch throughout, as before: %s" % [old_swept])
	# --mine-reach-check=off: the swing at anything clicked, the refusal changing nothing (the bug).
	PlayerInput.mine_reach_check = false
	var old_far: Vector2 = press.call(Vector2(14.5, 0.5))
	input.heard_message("Out of reach")
	var old_refused := body.mining_for_sound()
	release.call()
	PlayerInput.mine_reach_check = true
	check(old_far == Vector2(14.5, 0.5) and old_refused == Vector2(14.5, 0.5),
		"issue #24: --mine-reach-check=off swings at a tree out of reach and through the refusal, as before: %s %s" % [old_far, old_refused])
	sent()
	input.avatar = null
	body.free()
	input.free()
	m.character_info = had_info
	for cv in world.chunks.values():
		cv.free()
	world.free()


## Issue #24, the testing agent's cases: rocks (the resource reach, 2.7, as the game has it), a building
## and a vehicle out of reach and in it; the reported case, the button held while the mouse sweeps
## across an out-of-reach ore patch (each tile a new target, the bridge refusing each), silent
## throughout and still sending `mine`; the sweep coming onto ore in reach swings; walking into reach
## while holding on a refused target swings, a step still out of it doesn't; the edge (in reach to
## the ore's collision box, as the game measures, out just past it); the switch off is the old way.


## The reach to the collision box (`eprops` `cb`), by kind, and Factorio's orange-red corners past it.
func _hand_reach_edges(input: Node, hud: Hud, world: Node, body: Node3D) -> void:
	var m: UiModel = hud.ui.model
	world.protos.add_entities([
		[21, "tree-01", "tree", -0.9, -2.2, 0.9, 0.6, 60, 120, 60, 1, 1],
		[22, "jellystem", "plant", -1.2, -3.2, 1.2, 0.8, 60, 120, 60, 2, 2],
		[23, "assembling-machine-1", "assembling-machine", -1.5, -1.5, 1.5, 1.5, 60, 120, 60, 3, 3],
	])
	var had: Dictionary = m.eprops
	m.eprops = {21: {"x": {"cb": [-0.4, -0.4, 0.4, 0.4]}}, 22: {"x": {"cb": [-0.8, -0.8, 0.8, 0.8]}},
		23: {"x": {"cb": [-1.2, -1.2, 1.2, 1.2]}}}
	body.position = Vector3(0.5, 0.0, 0.5)
	for row: Array in [[21, 2.7 + 0.4, "a tree"], [22, 2.7 + 0.8, "a plant"], [23, 10.0 + 1.2, "a machine"]]:
		var proto = world.protos.entity(int(row[0]))
		var edge: float = 0.5 + float(row[1])
		check(input.hand_in_reach(proto, Vector2(edge - 0.05, 0.5), 0) and not input.hand_in_reach(proto, Vector2(edge + 0.05, 0.5), 0),
			"%s is in reach up to %.1f tiles to its middle and not past it" % [row[2], row[1]])
	# The corners: yellow within reach, orange-red past it, yellow again on walking up with the mouse still.
	var tree := WorldMirror.Rec.new()
	tree.proto_id = 21
	tree.pos = Vector2(8.5, 0.5)
	var was_hovered = input.hovered
	input.hovered = tree
	check(input._hovered_too_far(), "a tree 8 tiles off is out of reach")
	body.position = Vector3(6.5, 0.0, 0.5)
	check(not input._hovered_too_far(), "not once the character stands by it")
	body.position = Vector3(0.5, 0.0, 0.5)
	hud.ui.remote = true
	check(not input._hovered_too_far(), "nothing is out of reach in the remote view")
	hud.ui.remote = false
	tree.extra = {"gh": 23}
	check(not input._hovered_too_far(), "nor a ghost")
	tree.extra = {}
	# A wagon lying east to west, 6 tiles long: reached at its end, not by its middle.
	input.hovered = null
	var wagon := [77, 24, Vector2i(14 * 256, 128), Vector2(14.0, 0.5), Vector2(1.0, 3.0), PI / 2.0, 0.0, 0.0]
	world.protos.add_entities([[24, "cargo-wagon", "cargo-wagon", -1.0, -3.0, 1.0, 3.0, 60, 60, 60, 2, 6]])
	check(not input.mover_in_reach([77, 24, wagon[2], Vector2(14.0, 0.5), wagon[4], 0.0]), "a wagon across the way, its side 12.5 tiles off, is out of reach")
	check(not input.mover_in_reach(wagon), "one along it whose end is 10.5 off too")
	wagon[3] = Vector2(13.0, 0.5)
	check(input.mover_in_reach(wagon), "9.5 off it is reached, its middle 12.5 away")
	input.hovered_mover = wagon
	check(not input._hovered_too_far(), "its corners are yellow")
	wagon[3] = Vector2(20.0, 0.5)
	check(input._hovered_too_far(), "and orange-red further off")
	input.hovered_mover = []
	input.hovered = tree
	PlayerInput.hand_reach = false
	check(not input._hovered_too_far(), "--hand-reach=old: the corners stay yellow")
	PlayerInput.hand_reach = true
	input.hovered = was_hovered
	m.eprops = had
	check(Color(PlayerInput.CursorOverlay.NOT_ALLOWED, 1.0).is_equal_approx(Color8(255, 94, 0)), "Factorio's not_allowed orange-red")


func _mine_reach_more(hud: Hud) -> void:
	var m: UiModel = hud.ui.model
	var had_info: Dictionary = m.character_info
	m.character_info = {}
	var world := WorldMirror.new()
	world.pick_build_usec = 1 << 40  # the whole pick index at once (see _predictions): the sections run in one frame
	world.protos.add_entities([
		[1, "iron-ore", "resource", -0.5, -0.5, 0.5, 0.5, 100, 120, 140, 1, 1],
		[3, "huge-rock", "simple-entity", -1.0, -1.0, 1.0, 1.0, 90, 90, 90, 2, 2],
		[4, "wooden-chest", "container", -0.35, -0.35, 0.35, 0.35, 120, 90, 40, 1, 1],
		[8, "car", "car", -0.7, -1.0, 0.7, 1.0, 1, 1, 1, 2, 2],
	])
	world.chunks[Vector2i.ZERO] = ChunkView.new()
	world.chunks[Vector2i(0, -1)] = ChunkView.new()
	for i in 5:  # an ore patch 5 to 9 tiles east (all past 2.7)
		world._add([0, 1, (5 + i) * 256 + 128, 128, 0])
	world._add([0, 1, 3 * 256 + 128, 4 * 256 + 128, 0])  # ore about 5 off at (3.5, 4.5): 3 east, 4 south
	world._add([0, 1, 2 * 256 + 128, 2 * 256 + 128, 0])  # ore 2.8 off at (2.5, 2.5): in reach
	world._add([0, 3, 3 * 256, -2 * 256, 0])  # a huge rock at (3, -2): its corner 2.1 off
	world._add([0, 3, 4 * 256, 10 * 256, 0])  # another at (4, 10): 8.9 off
	world._add([0, 3, 13 * 256, 12 * 256, 0])  # a huge rock at (13, 12): 17 off
	world._add([0, 4, 128, 10 * 256 + 128, 0])  # a chest at (0.5, 10.5): its edge 9.65 off
	world._add([0, 4, 128, -12 * 256 - 128, 0])  # a chest at (0.5, -12.5): 13 off
	var input := PlayerInput.new()
	input.world = world
	input.hud = hud
	input.tile_brush.pi = input
	input.cursor_item = ""
	var body := Avatar.new()
	body.position = Vector3(0.5, 0.0, 0.5)
	input.avatar = body
	input.has_ground = true
	var none := Vector2(INF, INF)
	var press := func(at: Vector2) -> Vector2:
		input.ground = at
		input._rmb_down = true
		input._mine_timer = 0.0
		input._update_mining(0.016)
		return body.mining_for_sound()
	var release := func() -> void:
		input._rmb_down = false
		input._update_mining(0.016)
	var mines := func() -> Array:
		return sent().filter(func(c: Dictionary) -> bool: return c.get("t") == "mine")
	sent()
	var rock_near: Vector2 = press.call(Vector2(3.0, -2.0))
	release.call()
	var rock_ten: Vector2 = press.call(Vector2(4.0, 10.0))
	release.call()
	var rock_far: Vector2 = press.call(Vector2(13.0, 12.0))
	release.call()
	check(rock_near == Vector2(3.0, -2.0) and rock_ten == none and rock_far == none,
		"issue #24 (test): a huge rock within 2.7 of its edge swings, one 8.9 off and one 17 off don't: %s %s %s" % [rock_near, rock_ten, rock_far])
	PlayerInput.hand_reach = false
	rock_ten = press.call(Vector2(4.0, 10.0))
	release.call()
	PlayerInput.hand_reach = true
	check(rock_ten == Vector2(4.0, 10.0), "--hand-reach=old: the rock 8.9 off swings, as before: %s" % rock_ten)
	var chest_near: Vector2 = press.call(Vector2(0.5, 10.5))
	release.call()
	mines.call()
	var chest_far: Vector2 = press.call(Vector2(0.5, -12.5))
	var chest_far_mines: Array = mines.call()
	release.call()
	check(chest_near == Vector2(0.5, 10.5) and chest_far == none and chest_far_mines.size() == 1,
		"issue #24 (test): a chest 9.65 off swings, one 13 off doesn't but its `mine` goes: %s %s %s" % [chest_near, chest_far, chest_far_mines])
	_hand_reach_edges(input, hud, world, body)
	# A vehicle (a mover, picked before the world's records): by its own middle.
	var cars := MoverLayer.new()
	input.movers = cars
	input.hovered_mover = [9401, 8, Vector2i(13 * 256 + 128, 128), Vector2(13.5, 0.5), Vector2(0.7, 1.0), 0.0]
	mines.call()
	var car_far: Vector2 = press.call(Vector2(13.5, 0.5))
	var car_mines: Array = mines.call()
	release.call()
	input.hovered_mover = [9402, 8, Vector2i(6 * 256 + 128, 6 * 256 + 128), Vector2(6.5, 6.5), Vector2(0.7, 1.0), 0.0]
	var car_near: Vector2 = press.call(Vector2(6.5, 6.5))
	release.call()
	input.hovered_mover = []
	input.movers = null
	cars.free()
	check(car_far == none and car_near == Vector2(6.5, 6.5) and car_mines.size() == 1 and int(car_mines[0].get("u", 0)) == 9401,
		"issue #24 (test): a car 13 off doesn't swing (its `mine` goes), one 8.5 off does: %s %s %s" % [car_far, car_near, car_mines])
	# The reported case: the button held, the mouse sweeping across the patch (each tile a new target
	# sent at once, J26), the bridge answering each `mine` with "Out of reach": silent every frame.
	mines.call()
	var heard := []
	var sweep_mines := 0
	input._rmb_down = true
	input._mine_timer = 0.0
	for step in 60:
		input.ground = Vector2(5.0 + step * 0.075, 0.5 + 0.2 * sin(step * 0.5))
		input._update_mining(0.016)
		heard.append(body.mining_for_sound())
		var got: Array = mines.call()
		sweep_mines += got.size()
		if not got.is_empty():
			input.heard_message("Out of reach")
			heard.append(body.mining_for_sound())
	var loud := heard.filter(func(v: Vector2) -> bool: return v != none)
	check(loud.is_empty() and sweep_mines >= 5,
		"issue #24 (test): held across an out-of-reach ore patch, 60 frames over 5 tiles: no swing in any frame (%d `mine` sent): %s" % [sweep_mines, loud])
	input.ground = Vector2(2.5, 2.5)
	input._update_mining(0.016)
	var swept_near := body.mining_for_sound()
	check(swept_near == Vector2(2.5, 2.5), "issue #24 (test): the held sweep onto ore 2.8 off swings at once: %s" % swept_near)
	release.call()
	# Held on ore 5 off and refused: a 0.3 step still out of reach stays silent; walking into reach swings.
	press.call(Vector2(5.5, 0.5))
	input.heard_message("Out of reach")
	body.position = Vector3(0.8, 0.0, 0.5)
	input._update_mining(0.2)
	var stepped := body.mining_for_sound()
	body.position = Vector3(3.0, 0.0, 0.5)
	input._update_mining(0.2)
	var walked_in := body.mining_for_sound()
	release.call()
	check(stepped == none and walked_in == Vector2(5.5, 0.5),
		"issue #24 (test): held on refused ore, a step still out of reach is silent, walking into reach swings: %s %s" % [stepped, walked_in])
	# The edge: resource reach 2.5 from `cinfo`, to the ore's collision box 0.1 before its middle at 5.5.
	m.character_info = {"reach": 100, "rreach": 25}
	body.position = Vector3(2.91, 0.0, 0.5)
	var edge: Vector2 = press.call(Vector2(5.5, 0.5))
	release.call()
	body.position = Vector3(2.89, 0.0, 0.5)
	var past: Vector2 = press.call(Vector2(5.5, 0.5))
	release.call()
	check(edge == Vector2(5.5, 0.5) and past == none,
		"issue #24 (test): ore within the reach to its edge swings (the game mines it), a hair further doesn't: %s %s" % [edge, past])
	m.character_info = {}
	body.position = Vector3(0.5, 0.0, 0.5)
	# The switch off: the same sweep swings throughout (the reported bug).
	PlayerInput.mine_reach_check = false
	var old_loud := 0
	input._rmb_down = true
	input._mine_timer = 0.0
	for step in 20:
		input.ground = Vector2(5.0 + step * 0.2, 0.5)
		input._update_mining(0.016)
		if not mines.call().is_empty():
			input.heard_message("Out of reach")
		if body.mining_for_sound() != none:
			old_loud += 1
	release.call()
	PlayerInput.mine_reach_check = true
	check(old_loud == 20, "issue #24 (test): --mine-reach-check=off: the sweep across the patch swings every frame, as reported: %d of 20" % old_loud)
	sent()
	input.avatar = null
	body.free()
	input.free()
	m.character_info = had_info
	for cv in world.chunks.values():
		cv.free()
	world.free()


## Issue #18: what F takes (`pku`): an item off the ground is hidden at once; one off a belt leaves the simulated
## lane on the game's tick by the inserters' own take (pick_up.gd: an `ie` pick by no inserter, the item of its
## kind nearest where the game had it), the item behind it staying; a stack taken in part stays; every kind flies
## from where the nearest of it was to the character with what was got.


func _pick_up(hud: Hud) -> void:
	var ui = hud.ui
	var msg := {"t": "pku", "k": 2005, "l": [
		["iron-gear-wheel", 1, roundi(1.906 * 256), 10 * 256, 9, 801, 0, 2],
		["iron-plate", 1, 30 * 256 + 64, 40 * 256 + 64, 0, 0, 0, 1],
		["copper-plate", 2, roundi(3.5 * 256), 10 * 256, 25, 805, 1, 3],
		["iron-gear-wheel", 3, roundi(4.5 * 256), 10 * 256, 33, 806, 0, 2]]}
	var takes: Dictionary = PickUpScript.belt_takes(msg)
	var tl: Array = takes.get("l", [])
	check(str(takes.get("t", "")) == "ie" and int(takes.get("k", 0)) == 2005 and tl.size() == 18
		and tl.slice(0, 9) == [1, 0, 2005, 1, 2, 0, roundi(1.906 * 256), 10 * 256, 1]
		and tl.slice(9, 18) == [1, 0, 2005, 2, 2, 0, roundi(4.5 * 256), 10 * 256, 4],
		"issue #18: what F took off belts goes to the belt layer as picks by no inserter (unit 0), each its own, on its belt; a stack taken in part isn't: %s" % [tl])
	var spots: Array[Vector2i] = PickUpScript.ground_spots(msg)
	check(spots.size() == 1 and spots[0] == Vector2i(30 * 256 + 64, 40 * 256 + 64), "issue #18: and what it took off the ground is where it lay: %s" % [spots])
	# Five yellow belts in a row along +x at y 10 (belt u from x = u to u + 1), lane 1 each, as _belt_sim's: a gear
	# 0.25 from the first belt's exit and a plate half a tile behind it, read on tick 2000. On 2005 F took the gear
	# where the game had it then (40 on: line position 24, x 1.906).
	var _v1_belts_0: Array = _v1_belt_begin()
	var was_cull: bool = BeltItemsScript.Job.view_cull
	BeltItemsScript.Job.view_cull = false
	var items = BeltItemsScript.new()
	add_child(items)
	items._sync = true
	var lm: Array = []
	for u in range(1, 6):
		lm.append_array(_bs_lane(u * 8 + 1, 1, 256, 8, u + 1.0, 10.0, u, 10.0))
	_bs_feed(items, 2000, {"lm": lm, "sl": [9, 2000, 2, 801, 2, 64, 1, 804, 1, 192, 1]})
	var k := 2000
	for f in 3:
		k += 1
		_bs_feed(items, k, {}, 1)
	items.handle(takes)
	for f in 90:
		k += 1
		_bs_feed(items, k, {}, 1)
	var uids: PackedInt64Array = items._state.sim.items_state()[0]
	check(not uids.has(801) and uids.has(804) and not items.has_item(801) and items.has_item(804),
		"issue #18: the gear F took leaves the simulated belt, the plate behind it stays: %s" % [uids])
	items.queue_free()
	BeltItemsScript.Job.view_cull = was_cull
	_v1_belt_end(_v1_belts_0)
	# The ground's item hidden at once, as main.gd does with each spot.
	var protos := ProtoDB.new()
	protos.add_items([[1, "iron-plate"], [2, "iron-gear-wheel"], [3, "copper-plate"]])
	var gi_layer := GroundItemsScript.new()
	gi_layer.protos = protos
	add_child(gi_layer)
	gi_layer.handle({"t": "gi", "k": 5, "part": 1, "parts": 1, "l": [1, 30 * 256 + 64, 40 * 256 + 64, 1, 31 * 256, 40 * 256]})
	for at in PickUpScript.ground_spots(msg):
		gi_layer.take(at)
	check(gi_layer.count() == 1 and gi_layer.item_at(Vector2(30.25, 40.25)).is_empty(),
		"issue #18: an item F took off the ground is hidden at once, the other stays")
	gi_layer.queue_free()
	# Each kind flies once, from the nearest of it, with all of it that was got.
	var flights: Array = ui.flying._flights
	flights.clear()
	ui.picked(msg)
	check(flights.size() == 3 and str(flights[0][0]) == "iron-gear-wheel" and str(flights[0][1]) == "+4"
		and str(flights[1][0]) == "iron-plate" and str(flights[1][1]) == "+1" and str(flights[2][0]) == "copper-plate"
		and str(flights[2][1]) == "+2" and str(flights[0][3]) == "character" and flights[0][2] is Vector3
		and (flights[0][2] as Vector3).is_equal_approx(Vector3(488.0 / 256.0, 0.25, 10.0)),
		"issue #18: each kind F took flies to the character, from the nearest of it, with its count: %s" % [flights])
	flights.clear()
	_pick_up_stop(hud, msg)


## The owner: "when picking items off the belt seems to pickup for almost a second after you let go". F let go sends
## `pickup_stop` (the bridge kept a pickup 30 ticks after the last one; --pickup-stop=off sends nothing), and a belt
## item a `pku` names hides from the drawn belt in the belt layer's next job, as it starts flying (`hu`), not when
## the drawn clock reaches the take (--pickup-hide-now=off); belt_sim.gd's records and BeltDrawNative's alike.


func _pick_up_stop(hud: Hud, msg: Dictionary) -> void:
	var input := PlayerInput.new()
	input.hud = hud
	var was_stop: bool = input.pickup_stop
	for stop in [true, false]:
		input.pickup_stop = stop
		sent()
		Input.action_press("pick_up")
		input._update_pickup(0.2)
		input._update_pickup(0.2)
		Input.action_release("pick_up")
		input._update_pickup(0.016)
		input._update_pickup(0.016)
		var ts: Array = sent().map(func(c: Dictionary) -> String: return str(c.get("t", "")))
		if stop:
			check(ts == ["pickup", "pickup", "pickup_stop"], "pickup_stop: F's release sends pickup_stop once: %s" % [ts])
		else:
			check(ts == ["pickup", "pickup"], "pickup_stop: --pickup-stop=off sends nothing on release, as before: %s" % [ts])
	input.pickup_stop = was_stop
	# F read with exactly its modifiers (issue #26's round): Ctrl+F (search) and Alt+F (the personal roboport) held
	# send no pickup, F alone does; --pickup-exact=off picks up under them too, as before. The tree is paused while
	# the keys go in, so the HUD doesn't answer them too (Ctrl+F would open the search and take the keyboard).
	var key := func(code: int, down: bool, ctrl := false, alt := false) -> void:
		var ev := InputEventKey.new()
		ev.physical_keycode = code as Key
		ev.keycode = code as Key
		ev.pressed = down
		ev.ctrl_pressed = ctrl
		ev.alt_pressed = alt
		var was_paused := get_tree().paused
		get_tree().paused = true
		Input.parse_input_event(ev)
		Input.flush_buffered_events()
		get_tree().paused = was_paused
	var was_exact: bool = input.pickup_exact
	var typing_before: bool = hud.ui.typing()
	var states: Array = []
	for exact in [true, false]:
		input.pickup_exact = exact
		var got: Array = []
		for m in [[KEY_CTRL, true, false], [KEY_ALT, false, true], [0, false, false]]:
			if m[0] != 0:
				key.call(int(m[0]), true, m[1], m[2])
			key.call(KEY_F, true, m[1], m[2])
			states.append([Input.is_action_pressed("pick_up"), Input.is_action_pressed("pick_up", true), hud.ui.typing()])
			sent()
			input._update_pickup(0.2)
			got.append(sent().filter(func(c: Dictionary) -> bool: return c.get("t", "") == "pickup").size())
			key.call(KEY_F, false, m[1], m[2])
			if m[0] != 0:
				key.call(int(m[0]), false)
			input._update_pickup(0.2)
		if exact:
			check(got == [0, 0, 1], "pick up exact: Ctrl+F and Alt+F held send no pickup, F alone does: %s" % [got])
		else:
			check(got == [1, 1, 1], "pick up exact: --pickup-exact=off picks up under Ctrl and Alt too, as before: %s" % [got])
	input.pickup_exact = was_exact
	check(not typing_before and not hud.ui.typing(), "pick up exact: the keys reached no text box (typing before, after: %s, %s; each press's [loose, exact, typing]: %s)"
		% [typing_before, hud.ui.typing(), states])
	sent()
	input.free()
	# The hide: the gear F took (801, the game's id) at 2005 while the drawn clock is behind it.
	var _v1_belts_1: Array = _v1_belt_begin()
	var was_cull: bool = BeltItemsScript.Job.view_cull
	var was_gd: bool = BeltItemsScript.State.force_gd
	var was_now: bool = PickUpScript.hide_now
	BeltItemsScript.Job.view_cull = false
	var sims := [true]
	if ClassDB.class_exists("BeltSimNative"):
		sims.append(false)
	for now in [true, false]:
		for force_gd in sims:
			BeltItemsScript.State.force_gd = force_gd
			PickUpScript.hide_now = now
			var takes: Dictionary = PickUpScript.belt_takes(msg)
			var items = BeltItemsScript.new()
			add_child(items)
			items._sync = true
			var lm: Array = []
			for u in range(1, 6):
				lm.append_array(_bs_lane(u * 8 + 1, 1, 256, 8, u + 1.0, 10.0, u, 10.0))
			_bs_feed(items, 1990, {"lm": lm, "sl": [9, 1990, 2, 801, 2, 64 + 80, 1, 804, 1, 192 + 80, 1]})
			for k in range(1991, 2000):
				_bs_feed(items, k, {}, 1)
			var shown := items.has_item(801)
			items.handle(takes)
			_bs_feed(items, 2000, {}, 1)
			var drawn: float = items._drawn
			var h: float = items.hide_of(801)
			var what := "%s, %s" % ["belt_sim.gd" if force_gd else "BeltDrawNative", "on" if now else "off"]
			if now:
				check(shown and takes.get("hu", []) == [801, 806] and drawn < 2005.0 and h >= 0.0 and h <= drawn and items.hide_of(804) < 0.0,
					"pickup_stop (%s): a belt item F took hides in the next job, before the drawn clock (%.1f) reaches the take (2005): from %.1f; the one behind not" % [what, drawn, h])
			else:
				check(not takes.has("hu") and (h < 0.0 or h > drawn),
					"pickup_stop (%s): --pickup-hide-now=off: not before the drawn clock (%.1f) reaches the take, as before: %.1f" % [what, drawn, h])
			items.queue_free()
	# A packed lane the lattice draws: F's take (no inserter) makes its hole from the drawn tick, where the item was
	# then (a moving lane's slot a step a tick further back), as an inserter's take's hole is made at its own tick;
	# an inserter's take, and F's with --pickup-hide-now=off, at the take's tick as before.
	var lat_gs := GDScript.new()
	lat_gs.source_code = "extends RefCounted\nvar v := {}\nfunc drawn_speed(key: int) -> int:\n\treturn int(v.get(key, -1))\n"
	lat_gs.reload()
	for now in [true, false]:
		PickUpScript.hide_now = now
		var job = BeltItemsScript.Job.new()
		job.state = BeltItemsScript.State.new()
		var lat = lat_gs.new()
		lat.v = {17: 0, 25: 8}
		job.state.lattice = lat
		job.fold_tick = 1990.4
		job._take_holes({"hand_why": PackedInt32Array([0, 0, 0, 0]), "hand_tick": PackedInt64Array([2005, 2005, 2005, 2005]),
			"hand_key": PackedInt64Array([17, 25, 33, 25]), "hand_pos": PackedInt32Array([100, 100, 100, 100]),
			"hand_ins": PackedInt64Array([0, 0, 0, 99])})
		var want: Array = [[17, 1990, 100], [25, 1990, 100 + 8 * 15], [33, 2005, 100], [25, 2005, 100]] if now \
			else [[17, 2005, 100], [25, 2005, 100], [33, 2005, 100], [25, 2005, 100]]
		check(job.holes == want, "pickup_stop (%s): F's takes' lattice holes from the drawn tick (a standing lane's place, a moving lane's 15 ticks back), not on a lane the lattice doesn't draw or for an inserter: %s" % ["on" if now else "off", job.holes])
	PickUpScript.hide_now = was_now
	BeltItemsScript.State.force_gd = was_gd
	BeltItemsScript.Job.view_cull = was_cull
	_v1_belt_end(_v1_belts_1)
	_pick_up_stop_edges(hud, msg)


## The owner's F case at its edges (belts-pickup-test): F tapped inside one 0.15 s repeat; F let go while a text box
## has the keyboard; and the drawn belt: how many frames a `pku`'d item stays drawn with --pickup-hide-now on and off,
## nothing the game kept hidden (a stack taken in part, `left` 1; an item no `pku` names), in every pair of
## simulation and records twins (belt_sim.gd with its records, the C++ with BeltDrawNative, the C++ with
## --belt-draw-native=off).


func _pick_up_stop_edges(hud: Hud, msg: Dictionary) -> void:
	var input := PlayerInput.new()
	input.hud = hud
	var was_stop: bool = input.pickup_stop
	input.pickup_stop = true
	sent()
	Input.action_press("pick_up")
	input._update_pickup(0.016)
	Input.action_release("pick_up")
	input._update_pickup(0.016)
	input._update_pickup(0.016)
	var ts: Array = sent().map(func(c: Dictionary) -> String: return str(c.get("t", "")))
	check(ts == ["pickup", "pickup_stop"], "pickup_stop: F tapped inside one repeat: one pickup, one stop: %s" % [ts])
	Input.action_press("pick_up")
	input._update_pickup(0.016)
	ts = sent().map(func(c: Dictionary) -> String: return str(c.get("t", "")))
	check(ts == ["pickup"], "pickup_stop: pressed again straight after the stop, it picks at once: %s" % [ts])
	# F held, then a text box takes the keyboard (F still down): the pickup stops, once.
	var box := LineEdit.new()
	hud.ui.add_child(box)
	box.grab_focus()
	input._update_pickup(0.016)
	input._update_pickup(0.2)
	var typing: bool = hud.ui.typing()
	ts = sent().map(func(c: Dictionary) -> String: return str(c.get("t", "")))
	check(typing and ts == ["pickup_stop"], "pickup_stop: F held as a text box takes the keyboard: the pickup stops, once (typing %s): %s" % [typing, ts])
	Input.action_release("pick_up")
	input._update_pickup(0.2)
	box.release_focus()
	box.queue_free()
	ts = sent().map(func(c: Dictionary) -> String: return str(c.get("t", "")))
	check(ts.is_empty(), "pickup_stop: and F let go after that sends nothing more: %s" % [ts])
	# A stop with no pickup sent (F never pressed): nothing.
	input._update_pickup(0.2)
	check(nothing_sent(), "pickup_stop: no F, no stop")
	input.pickup_stop = was_stop
	input.free()
	# The drawn belt: 801 (gear, lane 9) and 806 (gear, lane 33) taken whole, 805 (copper, lane 25) taken in part
	# (left 1), 804 (plate, lane 9) not named.
	var _v1_belts_2: Array = _v1_belt_begin()
	var was_cull: bool = BeltItemsScript.Job.view_cull
	var was_gd: bool = BeltItemsScript.State.force_gd
	var was_dn: bool = BeltItemsScript.State.draw_native
	var was_now: bool = PickUpScript.hide_now
	BeltItemsScript.Job.view_cull = false
	var twins := [[true, true]]
	if ClassDB.class_exists("BeltSimNative"):
		twins.append([false, true])
		twins.append([false, false])
	var frames_seen := {}
	for now in [true, false]:
		for tw in twins:
			BeltItemsScript.State.force_gd = tw[0]
			BeltItemsScript.State.draw_native = tw[1]
			PickUpScript.hide_now = now
			var takes: Dictionary = PickUpScript.belt_takes(msg)
			var items = BeltItemsScript.new()
			add_child(items)
			items._sync = true
			var lm: Array = []
			for u in range(1, 6):
				lm.append_array(_bs_lane(u * 8 + 1, 1, 256, 8, u + 1.0, 10.0, u, 10.0))
			_bs_feed(items, 1990, {"lm": lm, "sl": [9, 1990, 2, 801, 2, 64 + 80, 1, 804, 1, 192 + 80, 1,
				25, 1990, 1, 805, 3, 64 + 80, 3, 33, 1990, 1, 806, 2, 64 + 80, 3]})
			for k in range(1991, 2000):
				_bs_feed(items, k, {}, 1)
			var native_draw: bool = items._state.draw != null
			items.handle(takes)
			var k := 2000
			var first := -1
			var kept_ok := true
			for f in 60:
				_bs_feed(items, k, {}, 1)
				k += 1
				var h: float = items.hide_of(801)
				if first < 0 and (not items.has_item(801) or (h >= 0.0 and h <= items._drawn)):
					first = f
				# (Off the drawn belt the taken stack 805 left on its belt and the plate behind stay drawn.)
				var h4: float = items.hide_of(804)
				var h5: float = items.hide_of(805)
				if items.has_item(804) and h4 >= 0.0 and h4 <= items._drawn:
					kept_ok = false
				if items.has_item(805) and h5 >= 0.0 and h5 <= items._drawn:
					kept_ok = false
			var what := "%s sim, %s records, %s" % ["GDScript" if tw[0] else "C++", "C++" if native_draw else "GDScript",
				"on" if now else "off"]
			frames_seen[what] = first
			print("  pickup_stop edges: %s: the taken item drawn %d frame(s) after its pku" % [what, first])
			check(kept_ok, "pickup_stop (%s): nothing the game kept (a stack taken in part, an item not named) is hidden" % what)
			if now:
				check(first == 0, "pickup_stop (%s): the item F took is gone from the drawn belt in the next frame: %d" % [what, first])
			else:
				check(first > 0, "pickup_stop (%s): off, it stays drawn until the drawn clock reaches the take: %d" % [what, first])
			items.queue_free()
	PickUpScript.hide_now = was_now
	BeltItemsScript.State.force_gd = was_gd
	BeltItemsScript.State.draw_native = was_dn
	BeltItemsScript.Job.view_cull = was_cull
	_v1_belt_end(_v1_belts_2)


## v032-snd-w4: the items' own sounds and Factorio's item utility sounds, through a stand-in Sfx that records
## them ("flat": play_ui's path, volume and bus; "util": play_utility's name and position). The items' sounds
## are set here (ItemSounds.set_sound), never read from an install: a put-down stack plays its drop_sound, the
## armour slot armor_insert / armor_remove, the armour grid and a blueprint's / planner's window their item's
## open and close, a finished craft crafting_finished once (not for an intermediate or a cancel), F on the
## Effects bus, Z drop_item where it dropped, a new / deleted planner item_spawned / item_deleted, the copy
## tool its own pick sound; `--inv-move-sfx=off` as before.
func _item_sounds_w4(hud: Hud, player: Node) -> void:
	const Sfx := preload("res://scripts/fx/sfx.gd")
	const ItemSounds := preload("res://scripts/fx/item_sounds.gd")
	const ShortcutBar := preload("res://scripts/ui/factorio/shortcut_bar.gd")
	var ui = hud.ui
	var m = ui.model
	var pl = ui.planners
	var stub_script := GDScript.new()
	stub_script.source_code = "extends Node\nvar played := []\nfunc play_flat(path: String, volume: float, kind := \"\", bus := \"UI\") -> void:\n\tplayed.append([\"flat\", path, roundi(volume * 100.0), bus])\nfunc utility(name: String, pos: Variant = null, kind := \"\") -> bool:\n\tplayed.append([\"util\", name, pos])\n\treturn true\n"
	stub_script.reload()
	var stub: Node = stub_script.new()
	var was_sfx = Sfx.instance
	var was_move: bool = ui.inv_move_sfx
	var was_on := ItemSounds.sounds_on
	Sfx.instance = stub
	ui.inv_move_sfx = true
	ItemSounds.sounds_on = true
	var given := [["drop", "iron-plate", ["base/sound/w4-drop.ogg", 0.5]], ["move", "iron-plate", ["base/sound/w4-move.ogg", 0.6]],
		["pick", "iron-plate", ["base/sound/w4-pick.ogg", 0.7]], ["open", "blueprint", ["base/sound/w4-item-open.ogg", 1.0]],
		["close", "blueprint", ["base/sound/w4-item-close.ogg", 1.0]], ["open", "deconstruction-planner", ["base/sound/w4-item-open.ogg", 1.0]],
		["close", "deconstruction-planner", ["base/sound/w4-item-close.ogg", 1.0]], ["open", "power-armor-mk2", ["base/sound/w4-armor-open.ogg", 0.8]],
		["close", "power-armor-mk2", ["base/sound/w4-armor-close.ogg", 0.8]], ["pick", "copy-paste-tool", ["base/sound/w4-copy-cursor.ogg", 1.0]]]
	for g: Array in given:
		ItemSounds.set_sound(str(g[0]), str(g[1]), g[2])
	ui.close_all()
	ui.hand = {}
	player.cursor_item = ""

	# A stack put down plays its drop_sound; the pick its pick_sound.
	m.handle({"t": "slots", "l": {"main": [["iron-plate", 10], 0, ["power-armor-mk2", 1], 0], "armor": [0]}})
	ui.toggle_inventory()
	await get_tree().process_frame
	stub.played.clear()
	click_main(ui, 1)
	click_main(ui, 2)
	check(stub.played == [["flat", "base/sound/w4-pick.ogg", 70, "UI"], ["flat", "base/sound/w4-drop.ogg", 50, "UI"]],
		"W4: a stack picked up plays its pick_sound, put down its drop_sound: %s" % [stub.played])
	m.handle({"t": "slots", "l": {"main": [0, ["iron-plate", 10], ["power-armor-mk2", 1], 0], "armor": [0]}})
	ui.hand = {}
	player.cursor_item = ""
	stub.played.clear()
	click_main(ui, 2, MOUSE_BUTTON_LEFT, true)
	ui._end_shift_drag()
	check(stub.played.size() == 1 and stub.played[0][1] == "base/sound/w4-move.ogg",
		"W4: a Shift+click transfer keeps the move sound: %s" % [stub.played])

	# The armour slot: armor_insert in, armor_remove out.
	ui.hand = {}
	player.cursor_item = ""
	stub.played.clear()
	click_main(ui, 3)
	ui._on_character_slot("armor", 1, MOUSE_BUTTON_LEFT, false, false)
	check(stub.played.size() == 2 and stub.played[1] == ["util", "armor_insert", null],
		"W4: armour put into its slot plays armor_insert: %s" % [stub.played])
	m.handle({"t": "slots", "l": {"main": [0, ["iron-plate", 10], 0, 0], "armor": [["power-armor-mk2", 1]]}})
	ui.hand = {}
	player.cursor_item = ""
	stub.played.clear()
	ui._on_character_slot("armor", 1, MOUSE_BUTTON_LEFT, false, false)
	check(stub.played == [["util", "armor_remove", null]], "W4: armour taken out of its slot plays armor_remove: %s" % [stub.played])
	ui.hand = {}
	player.cursor_item = ""
	stub.played.clear()
	ui._on_character_slot("armor", 1, MOUSE_BUTTON_LEFT, true, false)
	check(stub.played == [["util", "armor_remove", null]], "W4: Shift+click on the armour plays armor_remove: %s" % [stub.played])

	# The armour's grid: its armour's open and close.
	m.handle({"t": "eq", "kind": "char", "u": 77, "w": 10, "h": 10, "l": []})
	stub.played.clear()
	ui._on_character_slot("armor", 1, MOUSE_BUTTON_RIGHT, false, false)
	await get_tree().process_frame
	var grid_open: Array = stub.played.duplicate()
	stub.played.clear()
	ui.window.open_armor(false)
	await get_tree().process_frame
	check(grid_open == [["flat", "base/sound/w4-armor-open.ogg", 80, "UI"]] and stub.played == [["flat", "base/sound/w4-armor-close.ogg", 80, "UI"]],
		"W4: the armour's grid plays the armour's open_sound and close_sound: %s, %s" % [grid_open, stub.played])
	ui.close_all()

	# A blueprint's and a planner's windows: their item's open and close, once each.
	stub.played.clear()
	pl.edit(BpString.empty("blueprint"), {"kind": "library", "path": [0]})
	var bp_open: Array = stub.played.duplicate()
	stub.played.clear()
	pl.bp_window.close()
	var bp_close: Array = stub.played.duplicate()
	stub.played.clear()
	ui.window.open_crafting(true)
	pl.edit(BpString.empty("deconstruction_planner"), {"kind": "slot", "slot": 2})
	await get_tree().process_frame
	var dp_open: Array = stub.played.duplicate()
	stub.played.clear()
	pl.escape()
	check(bp_open == [["flat", "base/sound/w4-item-open.ogg", 100, "UI"]] and bp_close == [["flat", "base/sound/w4-item-close.ogg", 100, "UI"]]
		and dp_open == [["flat", "base/sound/w4-item-open.ogg", 100, "UI"]] and stub.played == [["flat", "base/sound/w4-item-close.ogg", 100, "UI"]],
		"W4: a blueprint's and a planner's windows play item-open / item-close: %s %s %s %s" % [bp_open, bp_close, dp_open, stub.played])
	ui.close_all()

	# A finished craft: crafting_finished once; not an intermediate's, not a cancelled one.
	ui.craft_queue._cancel_at = -10000  # the earlier sections' cancels
	stub.played.clear()
	m.handle({"t": "cq", "pr": 500, "l": [[1, "iron-gear-wheel", 2, 0]]})
	m.handle({"t": "cq", "pr": 500, "l": [[1, "iron-gear-wheel", 1, 0]]})
	var mid: Array = stub.played.duplicate()
	m.handle({"t": "cq", "pr": 0, "l": []})
	m.handle({"t": "cq", "pr": 0, "l": []})
	var done: Array = stub.played.duplicate()
	stub.played.clear()
	m.handle({"t": "cq", "pr": 500, "l": [[1, "iron-gear-wheel", 1, 1], [2, "inserter", 1, 0]]})
	m.handle({"t": "cq", "pr": 0, "l": [[1, "inserter", 1, 0]]})
	var inter: Array = stub.played.duplicate()
	ui.craft_queue._cancel_at = Time.get_ticks_msec()
	m.handle({"t": "cq", "pr": 0, "l": []})
	check(mid.is_empty() and done == [["util", "crafting_finished", null]] and inter.is_empty() and stub.played.is_empty(),
		"W4: crafting_finished once as an entry finishes, not for an intermediate nor a cancel: %s %s %s %s" % [mid, done, inter, stub.played])
	ui.craft_queue._cancel_at = -10000

	# F pickup on the Effects bus; Z drop_item where it dropped.
	stub.played.clear()
	ui._pick_sound_msec = -100000
	ui.picked({"t": "pku", "l": [["iron-plate", 3, 256, 512]]})
	ui.item_dropped("iron-plate", Vector2(3, 4))
	check(stub.played == [["flat", "base/sound/w4-pick.ogg", 70, "Effects"], ["util", "drop_item", Vector2(3, 4)]],
		"W4: F's pick sound on the Effects bus, Z's drop_item at the drop: %s" % [stub.played])

	# New and deleted planners, the copy tool's pick sound.
	stub.played.clear()
	ShortcutBar._item_sound("blueprint")
	ShortcutBar._item_sound("copy")
	ShortcutBar._item_sound("undo")
	pl._on_deleted({"kind": "slot", "slot": 1})
	check(stub.played == [["util", "item_spawned", null], ["flat", "base/sound/w4-copy-cursor.ogg", 100, "UI"], ["util", "item_deleted", null]],
		"W4: a new planner item_spawned, the copy tool its pick_sound, a deleted planner item_deleted: %s" % [stub.played])

	# --inv-move-sfx=off: the move sound on a put-down, nothing else of W4's.
	ui.inv_move_sfx = false
	ItemSounds.sounds_on = false
	m.handle({"t": "slots", "l": {"main": [["iron-plate", 10], 0, 0, 0], "armor": [0]}})
	ui.hand = {}
	player.cursor_item = ""
	stub.played.clear()
	click_main(ui, 1)
	click_main(ui, 2)
	var off_put: Array = stub.played.duplicate()
	stub.played.clear()
	m.handle({"t": "cq", "pr": 500, "l": [[1, "iron-gear-wheel", 1, 0]]})
	m.handle({"t": "cq", "pr": 0, "l": []})
	ShortcutBar._item_sound("blueprint")
	pl.edit(BpString.empty("blueprint"), {"kind": "library", "path": [0]})
	pl.bp_window.close()
	ui.item_dropped("iron-plate", Vector2(3, 4))
	check(off_put.is_empty() and stub.played.is_empty(), "W4: --inv-move-sfx=off: none of W4's sounds (%s, %s)" % [off_put, stub.played])

	for g: Array in given:
		ItemSounds.set_sound(str(g[0]), str(g[1]), [])
	ui.inv_move_sfx = was_move
	ItemSounds.sounds_on = was_on
	Sfx.instance = was_sfx
	stub.free()
	ui.hand = {}
	player.cursor_item = ""
	ui.close_all()

## I1, copy and paste inventory filters: Shift+right click on an empty slot of the inventory (or an open
## cargo wagon) copies its filter, Shift+left click on an empty slot pastes it (filter_copy / filter_paste,
## the mod keeps the filter); on a stack Shift+click is still its transfer; not with a stack picked up;
## --inv-filter-copy=off: neither.
func _inv_filter_copy(hud: Hud) -> void:
	var ui = hud.ui
	var m: UiModel = ui.model
	var hand_was: Dictionary = ui.hand
	var sorting: bool = ui.auto_sort
	ui.auto_sort = false
	ui.hand = {}
	m.handle({"t": "slots", "l": {"main": [["iron-plate", 10], 0, 0, 0]}, "fl": [[2, "copper-plate"]]})
	sent()
	click_main(ui, 2, MOUSE_BUTTON_RIGHT, true)
	click_main(ui, 3, MOUSE_BUTTON_LEFT, true)
	var cmds := sent().filter(func(c: Dictionary) -> bool: return str(c.get("t", "")).begins_with("filter_"))
	check(cmds.size() == 2 and cmds[0].get("t") == "filter_copy" and cmds[0].get("inv") == "main" and int(cmds[0].get("i", 0)) == 2
		and cmds[1].get("t") == "filter_paste" and int(cmds[1].get("i", 0)) == 3 and not cmds[1].has("u"),
		"I1: Shift+right click on an empty slot copies its filter, Shift+left click on another pastes it: %s" % [cmds])
	click_main(ui, 1, MOUSE_BUTTON_LEFT, true)
	var on_stack: Array = sent()
	check(on_stack.any(func(c: Dictionary) -> bool: return c.get("t") == "xfer") and not on_stack.any(func(c: Dictionary) -> bool: return str(c.get("t", "")).begins_with("filter_")),
		"I1: on a stack Shift+click is still its transfer: %s" % [on_stack])
	ui._end_shift_drag()
	ui.hand = {"role": "main", "index": 1, "n": 0}
	click_main(ui, 3, MOUSE_BUTTON_LEFT, true)
	check(not sent().any(func(c: Dictionary) -> bool: return str(c.get("t", "")).begins_with("filter_")), "I1: not with a stack picked up")
	ui.hand = {}
	ui._end_shift_drag()
	# An open cargo wagon's empty slot, both ways.
	var unit_was: int = hud.screen.unit
	hud.screen.unit = 4321
	ui._on_machine_slot("cargo", 2, "", 0, MOUSE_BUTTON_RIGHT, true, false)
	ui._end_shift_drag()
	ui._on_machine_slot("cargo", 3, "", 0, MOUSE_BUTTON_LEFT, true, false)
	ui._end_shift_drag()
	ui._on_machine_slot("cargo", 4, "iron-plate", 5, MOUSE_BUTTON_LEFT, true, false)
	ui._end_shift_drag()
	hud.screen.unit = unit_was
	var on_wagon := sent().filter(func(c: Dictionary) -> bool: return str(c.get("t", "")).begins_with("filter_"))
	check(on_wagon.size() == 2 and on_wagon[0].get("t") == "filter_copy" and on_wagon[0].get("inv") == "cargo" and int(on_wagon[0].get("i", 0)) == 2
		and int(on_wagon[0].get("u", 0)) == 4321 and on_wagon[1].get("t") == "filter_paste" and int(on_wagon[1].get("i", 0)) == 3,
		"I1: and on an open cargo wagon's empty slots (with its unit), not on its stacks: %s" % [on_wagon])
	FactorioUi.inv_filter_copy = false
	click_main(ui, 2, MOUSE_BUTTON_RIGHT, true)
	ui._end_shift_drag()
	FactorioUi.inv_filter_copy = true
	check(not sent().any(func(c: Dictionary) -> bool: return str(c.get("t", "")).begins_with("filter_")), "I1: --inv-filter-copy=off: no copy or paste")
	ui.hand = hand_was
	ui.auto_sort = sorting
	m.handle({"t": "slots", "l": {"main": [0, 0, 0, 0]}})
	sent()


## I2, hover highlight (Factorio 2.1.8: "Hovering fixed item slot highlights items in inventory"):
## while the mouse is on an assembler's ingredient (or product) slot, or a hand-crafting recipe, the
## stacks of that item in the inventory beside it are lit, steadily; a slot rebuilt under the mouse
## keeps it, one the mouse isn't on (gone, or left unseen) ends it; --inv-hover-highlight=off: nothing.
func _hover_highlight(hud: Hud) -> void:
	var ui = hud.ui
	var m: UiModel = ui.model
	var screen: MachineScreen = hud.screen
	var old_protos = screen.protos
	var pp := ProtoDB.new()
	pp.add_entities([[1, "assembling-machine-2", "assembling-machine", -1.5, -1.5, 1.5, 1.5, 1, 1, 1, 3, 3]])
	screen.protos = pp
	screen.close()
	ui.close_all()
	m.handle({"t": "slots", "l": {"main": [["iron-plate", 50], ["copper-cable", 20], ["iron-plate", 7], 0, ["electronic-circuit", 3], 0]}})
	screen.request(79, {"t": "open", "u": 79, "p": 1, "x": 0, "y": 0})
	sent()
	var msg := {"t": "gui", "u": 79, "p": 1, "kind": "crafter", "recipe": "electronic-circuit", "pr": 100,
		"inv": {"input": [["iron-plate", 5]], "output": []}, "slots": {"input": [["iron-plate", 5], 0], "output": [0]},
		"rd": {"i": [["item", "iron-plate", 1], ["item", "copper-cable", 3]], "o": [["item", "electronic-circuit", 1]], "e": 0.5}}
	screen.handle(msg)
	await get_tree().process_frame
	var lit := func() -> Array:
		var out: Array = []
		for i in ui.window._grid.get_child_count():
			if (ui.window._grid.get_child(i) as Slot).hover_lit:
				out.append(i + 1)
		return out
	var plate: Slot = _find_slot_tip(screen, Kit.pretty("iron-plate"))
	var cable: Slot = _find_slot_tip(screen, Kit.pretty("copper-cable"))
	var circuit: Slot = _find_slot_tip(screen, Kit.pretty("electronic-circuit"))
	check(plate != null and cable != null and circuit != null and lit.call().is_empty(), "I2: an assembler's ingredient and product slots; nothing lit yet")
	if plate == null or cable == null or circuit == null:
		screen.close()
		screen.protos = old_protos
		return
	plate.mouse_entered.emit()
	check(lit.call() == [1, 3], "I2: hovering an assembler's ingredient slot lights its item's stacks in the inventory: %s" % [lit.call()])
	cable.mouse_entered.emit()
	check(lit.call() == [2], "I2: and an empty one (its ghost) its own: %s" % [lit.call()])
	cable.mouse_exited.emit()
	check(lit.call().is_empty() and m.hover_items.is_empty(), "I2: leaving the slot ends it")
	circuit.mouse_entered.emit()
	check(lit.call() == [5], "I2: the product slot too: %s" % [lit.call()])
	circuit.mouse_exited.emit()
	plate.mouse_entered.emit()
	m.handle({"t": "slots", "l": {"main": [["iron-plate", 49], ["copper-cable", 20], ["iron-plate", 7], 0, ["electronic-circuit", 3], 0]}})
	check(lit.call() == [1, 3], "I2: the inventory changing keeps the lit stacks: %s" % [lit.call()])
	msg["slots"] = {"input": [["iron-plate", 4], 0], "output": [0]}
	msg["inv"] = {"input": [["iron-plate", 4]], "output": []}
	screen.handle(msg)
	var plate2: Slot = _find_slot_tip(screen, Kit.pretty("iron-plate"))
	check(plate2 != null and plate2 != plate and m.hover_owner == plate2 and lit.call() == [1, 3],
		"I2: the screen rebuilt under the mouse (its contents changed): the new slot keeps the highlight")
	# Headless, the mouse is on none of them: the frame's check ends it, as a slot left unseen would.
	for f in 3:
		await get_tree().process_frame
	check(lit.call().is_empty() and m.hover_items.is_empty(), "I2: a hover the mouse isn't on any more ends by itself")
	screen.close()
	ui.close_all()
	screen.protos = old_protos
	# A hand-crafting recipe: its ingredients.
	m.handle({"t": "rdet", "part": 1, "parts": 1, "l": [["iron-gear-wheel", 0.5, ["crafting"], "intermediate-products", "c",
		"intermediate-product", "a", "a", [["item", "iron-plate", 2]], [["item", "iron-gear-wheel", 1]]]]})
	ui.window.open_crafting(true)
	var crafting = ui.window._crafting
	crafting.search.text = "iron-gear"
	crafting._fill_grid()
	await get_tree().process_frame
	var gear: Node = _find_recipe_slot(ui, "iron-gear-wheel")
	if gear != null:
		gear.mouse_entered.emit()
	check(gear != null and lit.call() == [1, 3], "I2: hovering a hand-crafting recipe lights its ingredients in the inventory: %s" % [lit.call()])
	if gear != null:
		gear.mouse_exited.emit()
	check(lit.call().is_empty(), "I2: and leaving it ends it")
	Slot.hover_highlight = false
	crafting._fill_grid()
	gear = _find_recipe_slot(ui, "iron-gear-wheel")
	if gear != null:
		gear.mouse_entered.emit()
	Slot.hover_highlight = true
	check(lit.call().is_empty() and m.hover_items.is_empty(), "I2: --inv-hover-highlight=off: nothing is lit")
	m.clear_hover_items()
	crafting.search.text = ""
	crafting._fill_grid()
	ui.close_all()
	m.handle({"t": "slots", "l": {"main": [0, 0, 0, 0]}})
	sent()


## I3, blueprint-library records on the quickbar: a record taken from the blueprint library and clicked
## onto an empty quickbar slot is pinned there (qb_set's rec; the mod sends it back in qb's rec); its slot
## shows the record (its icons, no count) and pressing it puts that record in the cursor (pressing again
## puts it back); a record moved in the library is still found, one gone shows faded; right click clears
## it; a blueprint from the inventory still pins its item; --quickbar-records=off: the item, as before.
func _quickbar_records(hud: Hud, player: Node) -> void:
	var ui = hud.ui
	var m = ui.model
	var pl = ui.planners
	hud.screen.close()
	ui.close_all()
	ui.hand = {}
	player.cursor_item = ""
	var sorting: bool = ui.auto_sort
	ui.auto_sort = false
	var lib_path_was: String = BpLibrary.save_path
	BpLibrary.save_path = "user://test-quickbar-records-library.json"
	DirAccess.remove_absolute(BpLibrary.save_path)
	pl.library.load_file()
	var smelter := BpString.empty("blueprint")
	BpString.body(smelter)["label"] = "Smelter"
	BpString.set_icons(smelter, [["item", "stone-furnace"]])
	pl.library.add([], BpString.empty("deconstruction_planner"))
	pl.library.add([], smelter)
	var qb: Array = []
	qb.resize(100)
	qb.fill("")
	m.handle({"t": "qb", "p": 1, "sel": 0, "held": "", "l": qb})
	m.handle({"t": "slots", "l": {"main": [["blueprint", 1], 0, 0, 0]}})
	sent()
	# Taken from the library (Factorio's click on a record): the mod's cursor stack, held from there.
	var take_mine := func(path: Array) -> void:
		pl.take({"kind": "library", "path": path})
		var w := sent_one("bp_set")
		m.handle({"t": "bp_ok", "q": int(w.get("q", 0)), "i": -1, "item": "blueprint"})
	take_mine.call([1])
	check(player.cursor_item == "blueprint" and player.cursor_slot == -1 and pl.held_pin().get("label") == "Smelter",
		"I3: a record taken from the library is held as one: %s" % [pl.held_pin()])
	ui._on_quickbar_clicked(2, MOUSE_BUTTON_LEFT)
	var pin := sent_one("qb_set")
	var rec: Dictionary = pin.get("rec", {}) if pin.get("rec") is Dictionary else {}
	check(int(pin.get("i", 0)) == 3 and pin.get("item") == "" and rec.get("src") == "mine" and (rec.get("path", []) as Array).map(func(v: Variant) -> int: return int(v)) == [1]
		and rec.get("item") == "blueprint" and rec.get("label") == "Smelter" and rec.get("ic") == [["item", "stone-furnace"]],
		"I3: clicking an empty quickbar slot with it pins the record (qb_set rec): %s" % [pin])
	m.handle({"t": "qb", "p": 1, "sel": 0, "held": "", "l": qb, "rec": [{"i": 3, "src": "mine", "path": [1], "item": "blueprint",
		"label": "Smelter", "ic": [["item", "stone-furnace"]]}]})
	await get_tree().process_frame
	var s: Slot = ui.quickbar._slots[2]
	check(s.item == "blueprint" and s.count == -1 and s.tip_title == "Smelter" and s.record_icons == [["item", "stone-furnace"]]
		and not s.ghost and s.button_pressed,
		"I3: the slot shows the record (its name, icons, no count), pressed while held: %s %d %s %s" % [s.item, s.count, s.tip_title, s.button_pressed])
	ui._quickbar_key(2)
	check(player.cursor_item == "", "I3: its key while it is held puts it back")
	ui._quickbar_key(2)
	var again := sent_one("bp_set")
	check(int(again.get("i", 0)) == -1 and BpString.label(BpString.decode(str(again.get("s", "")))) == "Smelter",
		"I3: pressing the slot takes the record into the cursor (bp_set -1): %s" % [again.get("i")])
	m.handle({"t": "bp_ok", "q": int(again.get("q", 0)), "i": -1, "item": "blueprint"})
	check(player.cursor_item == "blueprint" and pl.holds_pin(m.quickbar_record_at(2)), "I3: and holds it")
	ui.clear_cursor()
	pl.library.move([], 1, 0)
	await get_tree().process_frame
	ui._quickbar_key(2)
	again = sent_one("bp_set")
	check(BpString.label(BpString.decode(str(again.get("s", "")))) == "Smelter" and not ui.quickbar._slots[2].ghost,
		"I3: a record moved in the library is still found")
	m.handle({"t": "bp_ok", "q": int(again.get("q", 0)), "i": -1, "item": "blueprint"})
	ui.clear_cursor()
	pl.library.remove([], 0)
	await get_tree().process_frame
	ui._quickbar_key(2)
	check(ui.quickbar._slots[2].ghost and sent_one("bp_set").is_empty() and player.cursor_item == "",
		"I3: one gone from the library shows faded and takes nothing")
	ui._on_quickbar_clicked(2, MOUSE_BUTTON_RIGHT)
	var cleared := sent_one("qb_set")
	check(int(cleared.get("i", 0)) == 3 and cleared.get("item") == "" and not cleared.has("rec"), "I3: right click clears the slot: %s" % [cleared])
	# A game library record, by its index.
	m.handle({"t": "bpl", "src": "game", "who": "", "l": [[1, "blueprint-book", "Rails", [["item", "rail"]]]]})
	pl.take({"kind": "game", "ix": 1, "item": "blueprint-book"})
	var brec := sent_one("bp_rec")
	m.handle({"t": "bp_ok", "q": int(brec.get("q", 0)), "i": -1, "item": "blueprint-book"})
	ui._on_quickbar_clicked(4, MOUSE_BUTTON_MIDDLE)
	pin = sent_one("qb_set")
	rec = pin.get("rec", {}) if pin.get("rec") is Dictionary else {}
	check(int(pin.get("i", 0)) == 5 and rec.get("src") == "game" and int(rec.get("ix", 0)) == 1 and rec.get("label") == "Rails",
		"I3: a game library record pins by its index (middle click on an empty slot too): %s" % [pin])
	m.handle({"t": "qb", "p": 1, "sel": 0, "held": "", "l": qb, "rec": [{"i": 5, "src": "game", "ix": 1, "item": "blueprint-book",
		"label": "Rails", "ic": [["item", "rail"]]}]})
	ui.clear_cursor()
	ui._quickbar_key(4)
	brec = sent_one("bp_rec")
	check(brec.get("src") == "game" and int(brec.get("ix", 0)) == 1 and int(brec.get("to", 0)) == -1, "I3: and its key takes it (bp_rec to -1): %s" % [brec])
	m.handle({"t": "bp_ok", "q": int(brec.get("q", 0)), "i": -1, "item": "blueprint-book"})
	ui.clear_cursor()
	# A blueprint from the inventory pins its item, as before.
	ui._on_character_slot("main", 1, MOUSE_BUTTON_LEFT, false, false)
	ui._on_quickbar_clicked(6, MOUSE_BUTTON_LEFT)
	pin = sent_one("qb_set")
	check(int(pin.get("i", 0)) == 7 and pin.get("item") == "blueprint" and not pin.has("rec"), "I3: a blueprint from the inventory pins its item: %s" % [pin])
	ui.clear_cursor()
	# --quickbar-records=off: a record held pins its item; record slots aren't shown.
	UiModel.quickbar_records = false
	take_mine.call([0])
	ui._on_quickbar_clicked(7, MOUSE_BUTTON_LEFT)
	pin = sent_one("qb_set")
	ui.quickbar.refresh()
	var off_slot: Slot = ui.quickbar._slots[4]
	UiModel.quickbar_records = true
	check(pin.get("item") == "blueprint" and not pin.has("rec") and off_slot.item == "", "I3: --quickbar-records=off: the item is pinned, records not shown: %s" % [pin])
	ui.clear_cursor()
	m.handle({"t": "qb", "p": 1, "sel": 0, "held": "", "l": qb})
	# The client's own quickbar (a mod without one) keeps a record too, in its file.
	m.server_quickbar = false
	var saved_was: String = UiModel.save_path
	UiModel.save_path = "user://test-quickbar-records.cfg"
	m.pin_record(1, 8, {"src": "mine", "path": [0], "item": "blueprint", "label": "Smelter", "ic": []})
	var other := UiModel.new()
	var kept: Dictionary = other.quickbar_record(1, 8)
	m.unpin(8)
	check(kept.get("label") == "Smelter" and m.quickbar_record(1, 8).is_empty(), "I3: the client's own quickbar keeps a record in its file, and unpins it: %s" % [kept])
	DirAccess.remove_absolute(UiModel.save_path)
	UiModel.save_path = saved_was
	m.handle({"t": "qb", "p": 1, "sel": 0, "held": "", "l": qb})
	DirAccess.remove_absolute(BpLibrary.save_path)
	BpLibrary.save_path = lib_path_was
	pl.library.load_file()
	ui.auto_sort = sorting
	m.handle({"t": "slots", "l": {"main": [0, 0, 0, 0]}})
	sent()


## "trash" is the character's own trash slots or the open building's: a move or Shift+click says which (`fc`, `tc`), so
## the stack held is the one that goes. (A stack of the character's trash clicked into a chest did not move, or the
## requester chest's own trash went instead.)
func _whose_trash(hud: Hud, player: Node) -> void:
	var ui = hud.ui
	var m = ui.model
	var screen: MachineScreen = hud.screen
	screen.close()
	ui.close_all()
	ui.hand = {}
	player.cursor_item = ""
	var sorting: bool = ui.auto_sort
	ui.auto_sort = false
	m.handle({"t": "slots", "l": {"main": [0, 0, 0], "trash": [["iron-plate", 20], 0, 0]}})
	screen.unit = 79
	screen.target = {}
	screen.handle({"t": "gui", "u": 79, "p": 0, "kind": "container", "inv": {"chest": [], "trash": [["copper-plate", 7]]},
		"slots": {"chest": [0, 0, 0, 0], "trash": [0, ["copper-plate", 7]]}, "status": "working"})
	await get_tree().process_frame
	var hold_own := func() -> void:
		ui._spread = {}
		ui.hand = {}
		player.cursor_item = ""
		ui._on_character_slot("trash", 1, MOUSE_BUTTON_LEFT, false, false)
		sent()
	hold_own.call()
	check(ui.hand.get("role") == "trash" and int(ui.hand.get("unit", -1)) == 0 and player.cursor_item == "iron-plate",
		"a stack picked up from the character's trash slots is held there: %s" % [ui.hand])
	ui._on_machine_slot("chest", 1, "", 0, MOUSE_BUTTON_LEFT, false, false)
	var mv := sent_one("move")
	check(mv.get("from") == "trash" and int(mv.get("fi", 0)) == 1 and mv.get("to") == "chest" and int(mv.get("u", 0)) == 79
		and int(mv.get("fc", 0)) == 1 and not mv.has("tc"), "into the open building it goes as the character's own (fc): %s" % [mv])
	# Dragged on over two more slots: between the building's slots nothing is the character's, the rest goes back to its trash.
	ui._spread_to("chest", 2, 79)
	var across := sent_one("move")
	ui._spread_to("chest", 3, 79)
	var back := sent().filter(func(c: Dictionary) -> bool: return c.get("t") == "move" and c.get("to") == "trash")
	check(across.get("from") == "chest" and not across.has("fc") and not across.has("tc") and back.size() == 1
		and int(back[0].get("n", 0)) == 2 and int(back[0].get("tc", 0)) == 1 and not back[0].has("fc")
		and ui.hand.get("role") == "trash" and int(ui.hand.get("unit", -1)) == 0,
		"a left drag from there: what doesn't divide goes back to the character's trash (tc): %s, %s" % [across, back])
	hold_own.call()
	ui._on_machine_slot("chest", 1, "", 0, MOUSE_BUTTON_RIGHT, false, false)
	ui._spread_to("chest", 2, 79)
	var ones := sent().filter(func(c: Dictionary) -> bool: return c.get("t") == "move" and int(c.get("fc", 0)) == 1 and int(c.get("n", 0)) == 1)
	check(ones.size() == 2, "a right click and a right drag put in one each of it: %s" % [ones])
	hold_own.call()
	ui._on_machine_slot("trash", 1, "", 0, MOUSE_BUTTON_LEFT, false, false)
	mv = sent_one("move")
	check(mv.get("to") == "trash" and int(mv.get("fc", 0)) == 1 and not mv.has("tc"),
		"the building's trash slot of the same number is another slot: %s" % [mv])
	check(ui._spread.is_empty() and ui.hand.is_empty(), "and no drag goes on from it, which would split the character's stack: %s" % [ui._spread])
	# A right drag over the building's slot with the hand's own number puts one in there too, and none into the hand's own.
	m.handle({"t": "slots", "l": {"main": [0, 0, 0], "trash": [["iron-plate", 20], 0, 0]}})
	screen.handle({"t": "gui", "u": 79, "p": 0, "kind": "container", "inv": {"chest": [], "trash": []},
		"slots": {"chest": [0, 0, 0, 0], "trash": [0, 0, 0]}, "status": "working"})
	hold_own.call()
	ui._on_machine_slot("trash", 2, "", 0, MOUSE_BUTTON_RIGHT, false, false)
	ui._spread_to("trash", 1, 79)
	ui._spread_to("trash", 1, 79)
	ui._spread_to("trash", 1, 0)
	ones = sent().filter(func(c: Dictionary) -> bool: return c.get("t") == "move")
	check(ones.size() == 2 and int(ones[1].get("fi", 0)) == 1 and int(ones[1].get("ti", 0)) == 1 and int(ones[1].get("n", 0)) == 1
		and int(ones[1].get("fc", 0)) == 1 and not ones[1].has("tc"), "a right drag tells the two slots of one number apart: %s" % [ones])
	screen.handle({"t": "gui", "u": 79, "p": 0, "kind": "container", "inv": {"chest": [], "trash": [["copper-plate", 7]]},
		"slots": {"chest": [0, 0, 0, 0], "trash": [0, ["copper-plate", 7]]}, "status": "working"})
	ui.hand = {}
	player.cursor_item = ""
	ui._spread = {}
	ui._on_character_slot("trash", 1, MOUSE_BUTTON_LEFT, true, false)
	var own_shift := sent_one("xfer")
	ui._end_shift_drag()
	ui._on_machine_slot("trash", 2, "copper-plate", 7, MOUSE_BUTTON_LEFT, true, false)
	var its_shift := sent_one("xfer")
	ui._end_shift_drag()
	check(own_shift.get("from") == "trash" and int(own_shift.get("fc", 0)) == 1 and its_shift.get("from") == "trash" and not its_shift.has("fc"),
		"Shift+click says whose trash too: %s, %s" % [own_shift, its_shift])
	# With a full inventory the building's stack stays in its slot while held, and goes into the character's trash (tc).
	m.handle({"t": "slots", "l": {"main": [["coal", 50], ["coal", 50], ["coal", 50]], "trash": [["iron-plate", 20], 0, 0]}})
	ui.hand = {}
	player.cursor_item = ""
	ui._on_machine_slot("trash", 2, "copper-plate", 7, MOUSE_BUTTON_LEFT, false, false)
	sent()
	ui._on_character_slot("trash", 2, MOUSE_BUTTON_LEFT, false, false)
	mv = sent_one("move")
	check(mv.get("from") == "trash" and mv.get("to") == "trash" and int(mv.get("u", 0)) == 79 and int(mv.get("tc", 0)) == 1 and not mv.has("fc"),
		"the building's trash into the character's slot of the same number: %s" % [mv])
	ui._spread = {}
	ui.hand = {}
	player.cursor_item = ""
	screen.close()
	ui.close_all()
	ui.auto_sort = sorting
	sent()


## In the remote view an item the character carries asks for a delivery like any other in the cursor, and only a right
## click with an empty hand orders something taken out. (A carried module was refused, "Hold a module to ask for it
## here", and a right click with carried coal had the robots empty the fuel slot.)
func _remote_hands(hud: Hud, player: Node) -> void:
	var ui = hud.ui
	var m = ui.model
	var screen: MachineScreen = hud.screen
	screen.close()
	ui.close_all()
	ui.hand = {}
	player.cursor_item = ""
	var sorting: bool = ui.auto_sort
	ui.auto_sort = false
	Bridge.role_requests = true  # (a welcome of a test before this one may have been an old bridge's)
	m.handle({"t": "iuse", "part": 1, "parts": 1, "l": [["speed-module", "m", "speed"]]})
	m.handle({"t": "slots", "l": {"main": [["speed-module", 5], ["coal", 30], 0, 0]}})
	screen.unit = 80
	screen.target = {"u": 80, "rv": 1}
	screen.handle({"t": "gui", "u": 80, "p": 0, "kind": "furnace", "inv": {"input": [], "fuel": [["coal", 20]], "output": [], "modules": [["speed-module", 1]]},
		"slots": {"input": [0], "fuel": [["coal", 20]], "output": [0], "modules": [0, ["speed-module", 1]]}, "status": "working", "far": 1, "mrq": ["", ""]})
	await get_tree().process_frame
	ui._select_item("speed-module")
	sent()
	check(ui.hand.get("role") == "main" and player.cursor_item == "speed-module", "a carried module comes into the hand from its slot: %s" % [ui.hand])
	ui._on_machine_slot("modules", 1, "", 0, MOUSE_BUTTON_LEFT, false, false)
	var asked := sent_one("modreq")
	check(asked.get("item") == "speed-module" and int(asked.get("s", 0)) == 1 and not asked.has("rm") and not asked.has("clr"),
		"remote view: a carried module clicked into an empty module slot is asked for: %s" % [asked])
	ui._on_machine_slot("modules", 2, "speed-module", 1, MOUSE_BUTTON_RIGHT, false, false)
	check(sent().filter(func(c: Dictionary) -> bool: return c.get("t") == "modreq" or c.get("t") == "move").is_empty(),
		"a right click with a module held has none taken out")
	ui.hand = {}
	player.cursor_item = ""
	ui._select_item("coal")
	sent()
	ui._on_machine_slot("fuel", 1, "coal", 20, MOUSE_BUTTON_RIGHT, false, false)
	asked = sent_one("modreq")
	check(asked.get("item") == "coal" and asked.get("role") == "fuel" and int(asked.get("n", 0)) == 1 and not asked.has("rm"),
		"a right click with carried coal on the fuel slot asks for one more: %s" % [asked])
	ui._on_machine_slot("fuel", 1, "coal", 20, MOUSE_BUTTON_LEFT, false, false)
	var both := sent()
	asked = {}
	for c: Dictionary in both:
		if c.get("t") == "modreq":
			asked = c
	check(asked.get("item") == "coal" and int(asked.get("n", 0)) > 1 and not asked.has("rm")
		and both.filter(func(c: Dictionary) -> bool: return c.get("t") == "move").is_empty() and player.cursor_item == "coal",
		"a left click asks for a stack, and nothing leaves the inventory: %s" % [both])
	ui.hand = {}
	player.cursor_item = ""
	ui._on_machine_slot("fuel", 1, "coal", 20, MOUSE_BUTTON_RIGHT, false, false)
	asked = sent_one("modreq")
	check(int(asked.get("rm", 0)) == 1 and asked.get("role") == "fuel", "a right click with an empty hand has the stack taken out: %s" % [asked])
	# A bridge before 0.3.4 reads no role: it would take any slot for a module's. Its welcome has no `wid`.
	var save_was := [Bridge.cache_id, Bridge.save_id]
	Bridge._name_save({"t": "welcome", "mod": "0.3.3", "sid": "7-100"})
	ui._on_machine_slot("fuel", 1, "coal", 20, MOUSE_BUTTON_RIGHT, false, false)
	m.request_slot({"u": 80}, "input", 1, "coal", "normal", 5)
	m.request_slot({"u": 80}, "input", 1, "", "normal", 0, true)
	check(sent().filter(func(c: Dictionary) -> bool: return c.get("t") == "modreq").is_empty(), "a bridge before 0.3.4 is asked nothing about a slot that isn't a module's")
	ui._on_machine_slot("modules", 2, "speed-module", 1, MOUSE_BUTTON_RIGHT, false, false)
	asked = sent_one("modreq")
	check(int(asked.get("s", 0)) == 2 and not asked.has("role"), "and still about a module's: %s" % [asked])
	Bridge._name_save({"t": "welcome", "mod": "0.3.4", "sid": "7-100", "wid": "7-100"})
	ui._on_machine_slot("fuel", 1, "coal", 20, MOUSE_BUTTON_RIGHT, false, false)
	asked = sent_one("modreq")
	check(asked.get("role") == "fuel", "one that names the save knows roles: %s" % [asked])
	Bridge.cache_id = save_was[0]
	Bridge.save_id = save_was[1]
	# A building in reach opened from the map: a stack taken out of it by hand goes back by hand.
	screen.handle({"t": "gui", "u": 80, "p": 0, "kind": "container", "inv": {"chest": [["iron-ore", 10]]},
		"slots": {"chest": [["iron-ore", 10], 0, 0, 0]}, "status": "working", "far": 1})
	sent()
	ui._on_machine_slot("chest", 1, "iron-ore", 10, MOUSE_BUTTON_LEFT, false, false)
	var out := sent_one("move")
	ui._on_machine_slot("chest", 2, "", 0, MOUSE_BUTTON_LEFT, false, false)
	both = sent()
	check(out.get("from") == "chest" and out.get("to") == "main" and both.size() == 1 and both[0].get("t") == "move"
		and both[0].get("from") == "main" and both[0].get("to") == "chest" and int(both[0].get("ti", 0)) == 2,
		"a stack taken out of the building by hand goes back by hand, no delivery is ordered: %s, %s" % [out, both])
	# Still held when that window closes, it is carried like any other: opened again from afar, the click asks for a delivery.
	ui._spread = {}
	ui.hand = {}
	player.cursor_item = ""
	ui._on_machine_slot("chest", 1, "iron-ore", 10, MOUSE_BUTTON_LEFT, false, false)
	var took := int(ui.hand.get("took", 0))
	m.handle({"t": "slots", "l": {"main": [["speed-module", 5], ["coal", 30], ["iron-ore", 10], 0]}})
	ui._check_hand("iron-ore")
	var kept := int(ui.hand.get("took", 0))
	screen.close()
	ui._check_hand("iron-ore")
	screen.unit = 80
	screen.target = {"u": 80, "rv": 1}
	screen.handle({"t": "gui", "u": 80, "p": 0, "kind": "container", "inv": {"chest": []},
		"slots": {"chest": [0, 0, 0, 0]}, "status": "working", "far": 1})
	sent()
	ui._on_machine_slot("chest", 2, "", 0, MOUSE_BUTTON_LEFT, false, false)
	both = sent().filter(func(c: Dictionary) -> bool: return c.get("t") == "modreq" or c.get("t") == "move")
	check(took == 80 and kept == 80 and player.cursor_item == "iron-ore" and both.size() == 1 and both[0].get("t") == "modreq"
		and both[0].get("item") == "iron-ore" and int(both[0].get("s", 0)) == 2,
		"held past its window's closing, it asks for a delivery there: %d, %d, %s" % [took, kept, both])
	ui._spread = {}
	ui.hand = {}
	player.cursor_item = ""
	screen.target = {}
	screen.close()
	ui.close_all()
	ui.auto_sort = sorting
	sent()
