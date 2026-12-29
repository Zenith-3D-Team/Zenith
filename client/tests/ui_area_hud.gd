extends "res://tests/ui_test_base.gd"
## UI test sections: hud.
const SignalKit := preload("res://scripts/ui/factorio/signal_kit.gd")
const Sfx := preload("res://scripts/fx/sfx.gd")
const SpacePanels := preload("res://scripts/ui/factorio/space_panels.gd")
const CraftingPanelScript := preload("res://scripts/ui/factorio/crafting_panel.gd")
const ModelPreviewScript := preload("res://scripts/ui/factorio/model_preview.gd")
const ModView := preload("res://scripts/ui/factorio/mod_view.gd")

func _hud(hud: Hud, player: Node) -> void:
	var ui = hud.ui
	var m = ui.model
	ui.close_all()
	ui.open_map(false)
	player.cursor_item = ""
	ui.hand = {}
	sent()
	for i in 3:
		await get_tree().process_frame

	# --- top right: research, side menu, minimap ------------------------------------------------
	var view: Vector2 = ui.size
	var menu: Rect2 = ui.side_menu.get_global_rect()
	check(is_equal_approx(menu.end.x, view.x) and is_zero_approx(menu.position.y), "the side menu sits flush in the top-right corner: %s" % menu)
	check(is_equal_approx(menu.size.x, Kit.px(256)), "it is slot_window_frame's 8 + 240 + 8 wide: %s" % menu.size.x)
	check(menu.encloses(ui.research_hud.get_global_rect()), "the research panel is in it")
	check(not ui.minimap.visible or menu.encloses(ui.minimap.get_global_rect().grow(-0.5)), "the minimap sits in it, under the buttons")
	check(ui.research_hud.get_global_rect().end.y < ui.minimap.get_global_rect().position.y, "research above the minimap")
	if ui.minimap.visible:  # owner's #7: the frame sat up and to the left of its place
		var slot_rect: Rect2 = ui.side_menu.minimap_slot.get_global_rect()
		var map_rect: Rect2 = ui.minimap._frame.get_global_rect()
		check(map_rect.size.x == ui.minimap.side_px() and ui.minimap.size == map_rect.size, "the minimap's Control is its frame's size: %s, %s" % [ui.minimap.size, map_rect])
		check(absf(map_rect.get_center().x - slot_rect.get_center().x) <= 1.0 and is_equal_approx(map_rect.position.y, slot_rect.position.y)
			and is_equal_approx(map_rect.size.y, slot_rect.size.y), "the minimap fills its place in the side menu: %s in %s" % [map_rect, slot_rect])
	check(ui.entity_info.global_position.y >= menu.end.y, "the entity info goes under the side menu")
	check(ui.side_menu.button("production") != null and ui.side_menu.button("mute") != null and SideMenu.BUTTONS.size() == 10,
		"Factorio's ten side menu buttons")
	ui._on_side_button("production")
	await get_tree().process_frame
	check(ui.stats.is_open() and sent_one("stats").get("kind") == "item", "the production button opens production statistics")
	ui.stats.visible = false
	ui._on_side_button("logistic_networks")
	check(ui.networks.is_open(), "the logistic networks button opens them")
	ui.networks.open(false)
	var was_on := bool(FxSettings.enabled.get("master", true))
	ui._on_side_button("mute")
	check(bool(FxSettings.enabled.get("master", true)) != was_on, "the speaker button mutes all sounds")
	await get_tree().process_frame
	check(ui.side_menu.button("mute").has_meta("muted") == was_on, "and shows the muted speaker")
	ui._on_side_button("mute")
	check(bool(FxSettings.enabled.get("master", true)) == was_on, "and unmutes them")
	var tip = ui.side_menu.button("production")._make_custom_tooltip("Production statistics (P)")
	check(tip != null and _texts(tip).has("P") and _texts(tip).has("Production statistics"), "side buttons have Factorio's tooltip, the key apart: %s" % [_texts(tip) if tip != null else []])
	if tip != null:
		tip.free()

	var saved_techs: Dictionary = m.techs.duplicate(true)
	var tech := {"order": "a", "prerequisites": [], "ingredients": [], "count": 10, "seconds": 10.0, "state": 1, "trigger": "",
		"effects": [], "level": 1, "max_level": 1, "trigger_detail": [], "saved": 0.0, "formula": ""}
	m.techs["automation"] = tech.duplicate()
	m.techs_rev += 1
	m.handle({"t": "rs", "cur": "automation", "pr": 100, "q": []})
	m.handle({"t": "rs", "cur": "", "pr": 0, "q": []})  # cancelled, not finished
	await get_tree().process_frame
	var r = ui.research_hud
	check(r._hint.visible and "".join(_texts(r._hint)).begins_with("Press T to start"), "no research: \"Press T to start a new research.\": %s" % [_texts(r._hint)])
	m.handle({"t": "rs", "cur": "automation", "pr": 370, "q": []})
	await get_tree().process_frame
	check(not r._hint.visible and r._name.visible and r._percent.text == "37%", "researching: the name, the bar and the percentage: %s" % r._percent.text)
	m.techs["automation"]["state"] = 2
	m.techs_rev += 1
	m.handle({"t": "rs", "cur": "", "pr": 0, "q": []})
	await get_tree().process_frame
	check(r.finished == "automation" and r._name.text.ends_with("finished. Press T.") and r._percent.text == "100%",
		"a finished research says so until the next starts: %s" % r._name.text)
	m.handle({"t": "rs", "cur": "automation", "pr": 0, "q": []})
	check(r.finished == "", "the next research clears it")
	m.techs["automation"]["ingredients"] = [["automation-science-pack", 1]]
	m.techs_rev += 1
	var now := Time.get_ticks_msec()
	r._samples.clear()
	r.note_progress(now - 30000, "automation", 2.0)
	r.note_progress(now - 10, "automation", 4.0)
	var rtip = r._make_custom_tooltip("Technologies (T)")
	var rtexts: Array = _texts(rtip)
	check(rtexts.has("Science production information") and rtexts.has("Progress:") and rtexts.has("× 10")
		and rtexts.has("Science per minute:"), "the research tooltip is Factorio's science production information: %s" % [rtexts])
	check(absf(r.rate_now("automation") - 4.0) < 0.1, "science per minute from the progress seen: %s" % r.rate_now("automation"))
	check(r.duration(1446) == "24m6s", "Factorio's remaining time format")
	rtip.free()
	m.techs.clear()
	m.techs.merge(saved_techs)
	m.techs_rev += 1

	# --- the shortcut bar: every shortcut, the chooser -------------------------------------------
	var bar = ui.shortcuts
	for name in ["import", "book", "green-wire", "red-wire"]:
		check(bar.button(name) != null, "Factorio's %s shortcut is on the bar" % name)
	check(not bar.button("spidertron").visible and not bar.button("artillery").visible, "the remotes stay off the bar until researched")
	check(not bar.button("copy").visible and not bar.button("blueprint").visible and not bar.button("red-wire").visible and not bar.button("copper-wire").visible and bar.button("alt").visible,
		"shortcuts.lua's technology_to_unlock: copy, blueprints and the wires stay off the bar until their technology is researched, Alt-mode has none")
	bar.update_unlocks({"spidertron": {"state": 2}})
	check(bar.button("spidertron").visible, "a researched remote shows")
	bar.update_unlocks({"construction-robotics": {"state": 2}, "electronics": {"state": 2}, "circuit-network": {"state": 1}})
	check(bar.button("copy").visible and bar.button("decon").visible and bar.button("copper-wire").visible and not bar.button("red-wire").visible and not bar.button("spidertron").visible,
		"construction-robotics shows copy and the planners, electronics copper wire, an available circuit-network no wires, an unresearched remote leaves again")
	bar.update_unlocks({"construction-robotics": {"state": 2}, "electronics": {"state": 2}, "circuit-network": {"state": 2}})
	bar._expand.button_pressed = true
	await get_tree().process_frame
	check(bar.chooser_open() and bar._expand.button_pressed, "the ⋮ button opens the shortcut chooser")
	var copy_box: CheckBox = bar._rows["copy"][1]
	check(copy_box.button_pressed and bar._rows["artillery"][1].disabled, "rows: ticked when shown, greyed out when not researched")
	var shown: int = bar.shown_count()
	copy_box.button_pressed = false
	await get_tree().process_frame
	check(not bar.button("copy").visible and bar.shown_count() == shown - 1, "unticking a shortcut takes it off the bar")
	var hidden = Settings.get_value("interface", "hidden_shortcuts")
	check(hidden is Array and (hidden as Array).has("copy"), "and the choice is kept in the settings")
	copy_box.button_pressed = true
	check(bar.button("copy").visible, "ticking it puts it back")
	bar._filter("wire")
	check(bar._rows["red-wire"][0].visible and not bar._rows["undo"][0].visible, "the chooser's search filters its rows")
	bar._filter("")
	key(KEY_ESCAPE)
	await get_tree().process_frame
	check(not bar.chooser_open(), "Esc closes the chooser")
	ui._on_shortcut("import")
	check(ui.planners._string_box.visible and ui.planners._string_mode == "import", "Import string opens the import box")
	ui.planners._string_box.visible = false
	# Mods' shortcuts (`mshort`): one that gives a blueprint does what Zenith's does, a mod's own says to use Factorio.
	m.handle({"t": "mshort", "part": 1, "parts": 1, "s": [["m-print", "spawn-item", "blueprint", "", 0, ["", "Print"], ""],
		["m-lua", "lua", "", "", 0, ["", "Overlay"], ""]], "hk": {}})
	player.cursor_tool = ""
	(bar.button("mod:m-print") as Button).pressed.emit()
	check(player.cursor_tool == "blueprint", "a mod's shortcut that gives a blueprint holds one: %s" % player.cursor_tool)
	player.cursor_tool = ""
	(bar.button("mod:m-lua") as Button).pressed.emit()
	check(player.cursor_tool == "" and _texts(hud._messages).has("Use in Factorio (Ctrl+F9)"), "one only the mod can answer says where to use it")
	m.forget_mod_shortcuts()
	check(bar.button("mod:m-lua") == null, "a new welcome takes the mods' shortcuts off the bar")
	# Owner: no see-through fade of trees and buildings in the way (the tall-entities toggle is gone).
	check(bar.button("tall") == null and not Settings.DEFAULTS["interface"].has("hide_tall")
		and not FileAccess.get_file_as_string("res://shaders/factorio_material.gdshaderinc").contains("f3d_fade"),
		"no tall-entities fade: no shortcut, no setting, nothing in the model shader")
	var order: Array = []
	for sc in bar.SHORTCUTS:
		order.append(str(sc[0]))
	check(order.slice(order.find("upgrade"), order.find("red-wire") + 1) == ["upgrade", "roboport", "exoskeleton", "copper-wire", "green-wire", "red-wire"],
		"the shortcuts in Factorio's order: planners, the equipment toggles, copper, green, red wire: %s" % [order])
	check(bar.button("red-wire").theme_type_variation == "FPageButton" and bar.button("green-wire").theme_type_variation == "FPageButton",
		"the wire shortcuts are plain grey buttons, as Factorio's")
	# The fake player has PlayerInput's undo and redo stacks.
	(ui.player.get("_redo") as Array).append({"t": "rotate"})
	await get_tree().process_frame
	var redo_lit: bool = not bar.button("redo").disabled
	(ui.player.get("_redo") as Array).clear()
	await get_tree().process_frame
	check(redo_lit and bar.button("redo").disabled, "redo is greyed with nothing to redo, lit with something")
	sent()

	# --- the side menu's windows: bonuses, achievements, alerts settings, tips and tricks ---------
	for which in ["bonuses", "achievements", "alerts", "tips"]:
		ui._on_side_button(which)
		await get_tree().process_frame
		var w = {"bonuses": ui.bonuses, "achievements": ui.achievements, "alerts": ui.alerts_config, "tips": ui.tips}[which]
		check(w.is_open(), "the side menu's %s button opens its window" % which)
		ui._on_side_button(which)
		check(not w.is_open(), "and closes it again")
	ui.open_global("bonuses")
	ui.open_global("tips")
	check(ui.tips.is_open() and not ui.bonuses.is_open(), "one game-wide window at a time")
	if not ui.tips.tips().is_empty():
		var first := str(ui.tips.tips()[0][0])
		ui.tips.select(first)
		check(ui.tips.find_child("Tip_" + first, true, false) != null and ui.tips.selected == first, "a tip is listed and can be selected")
	else:
		print("skip selecting a tip: no Factorio install (the tips come from it)")
	ui.close_all()
	check(not ui.tips.is_open(), "Esc / close_all closes the tips")
	ui.chat.console.run("/permissions")
	check(ui.permissions.is_open(), "/permissions opens the permissions window, as in Factorio")
	ui.close_all()

	# --- quickbar tooltips, the ammo bar, the minimap's hover ---------------------------------------
	var qslot = ui.quickbar._slots[0]
	ui.quickbar._show(qslot, "iron-plate", "1")
	var qtip = qslot._make_custom_tooltip("")
	var qtexts: Array = _texts(qtip)
	check(qtexts.has("Middle-click") and qtexts.has(" to clear shortcut."), "a pinned quickbar slot's tooltip: the item, then \"Middle-click to clear shortcut.\": %s" % [qtexts])
	qtip.free()
	ui.quickbar._show(qslot, "", "1")
	check(qslot._make_custom_tooltip("") == null, "an empty quickbar slot has no tooltip, as Factorio's")
	m.quickbar[3] = "iron-plate"
	ui._on_quickbar_clicked(3, MOUSE_BUTTON_MIDDLE)
	check(sent().any(func(c) -> bool: return str(c.get("t", "")) == "qb_set") or str(m.quickbar[3]) == "", "middle-click clears a quickbar slot")
	m.set_guns(1, [["pistol", "firearm-magazine", 10, 4, 10], ["", "", 0, 0, 0], ["", "", 0, 0, 0]])
	await get_tree().process_frame
	var ammo_slot = ui.weapons._ammo[0]
	check(is_equal_approx(ammo_slot.ammo_bar, 0.4) and ammo_slot.tip_lines[0][0] == "Ammo: 4/10",
		"the ammo slot's green bar and \"Ammo: 4/10\" from the magazine's rounds: %s %s" % [ammo_slot.ammo_bar, ammo_slot.tip_lines])
	m.set_guns(1, [["pistol", "firearm-magazine", 10, 10, 10], ["", "", 0, 0, 0], ["", "", 0, 0, 0]])
	await get_tree().process_frame
	check(ammo_slot.ammo_bar >= 1.0, "a full magazine has no bar")
	var mtip = ui.minimap._area._make_custom_tooltip(ui.minimap._area.tooltip_text)
	var mtexts: Array = []
	for row in mtip.get_children():
		mtexts += _texts(row)
	check(mtexts.has("Map") and mtexts.has("Shift + Mouse wheel"), "the minimap's tooltip: Map (M) and Shift + Mouse wheel to zoom: %s" % [mtexts])
	mtip.free()
	var zoom_was := float(ui.minimap.settings.get_value("map/minimap_zoom"))
	var wheel := InputEventMouseButton.new()
	wheel.button_index = MOUSE_BUTTON_WHEEL_UP
	wheel.pressed = true
	ui.minimap._on_area_input(wheel)
	check(is_equal_approx(float(ui.minimap.settings.get_value("map/minimap_zoom")), zoom_was), "the wheel alone doesn't zoom the minimap")
	wheel.shift_pressed = true
	ui.minimap._on_area_input(wheel)
	var zoom_shift := float(ui.minimap.settings.get_value("map/minimap_zoom"))
	check(zoom_shift > zoom_was, "Shift + wheel does")
	wheel.alt_pressed = true
	ui.minimap._on_area_input(wheel)
	check(float(ui.minimap.settings.get_value("map/minimap_zoom")) > zoom_shift, "and Shift + Alt + wheel")
	ui.minimap.settings.set_value("map/minimap_zoom", zoom_was)
	check(ui.minimap.find_children("*", "BaseButton", true, false).is_empty(), "the minimap has no zoom buttons, as Factorio's")

	# --- the character's logistic sections and colour -----------------------------------------------
	m.handle({"t": "clog", "on": 1, "trash": 0, "l": [["iron-plate", 100, -1]], "lgs": ["Main"],
		"sec": [{"i": 1, "g": "Main", "on": 1, "m": 1, "man": 1, "f": [["iron-plate", "normal", 100, -1, "", -1]]},
			{"i": 2, "g": "", "on": 0, "m": 1, "man": 1, "f": []}]})
	m.handle({"t": "ccol", "c": [10, 20, 200]})
	ui.window.open_crafting(true)
	ui.window.show_tab("Logistics")  # J7: the right half's second tab
	await get_tree().process_frame
	await get_tree().process_frame
	var lg = ui.window._logistics
	var secs = lg.find_child("Sections", true, false)
	check(secs != null and _all_texts(secs).has("Main") and _all_texts(secs).has("[No group assigned]") and _all_texts(secs).has("Add section"),
		"the character's logistics show each section with its group, and Add section: %s" % [_all_texts(secs) if secs != null else []])
	sent()
	var add_button: Button = null
	for b in secs.find_children("*", "Button", true, false):
		if (b as Button).text == "Add section":
			add_button = b
	add_button.pressed.emit()
	var add_cmd := sent_one("set_section")
	check(add_cmd.get("u") == 0 and add_cmd.get("i") == 0, "Add section sends set_section for the character (u 0): %s" % add_cmd)
	var swatch: ColorPickerButton = ui.window.find_child("ColorSwatch", true, false)
	check(swatch != null and swatch.color.is_equal_approx(Color8(10, 20, 200)), "the colour button shows the character's colour (ccol)")
	swatch.color = Color8(255, 0, 0)
	swatch.popup_closed.emit()
	var col_cmd := sent_one("set_char_color")
	check(col_cmd.get("c") == [255.0, 0.0, 0.0] or col_cmd.get("c") == [255, 0, 0], "a colour picked goes to the bridge: %s" % col_cmd)
	ui.close_all()

	# --- the quickbar's page chooser --------------------------------------------------------------
	var qb = ui.quickbar
	# As in Factorio, the page in use (keys 1-0) is the top row, the second page below it; their
	# page buttons the same way round (it was the bottom row).
	var top_row: Control = qb._slots[0].get_parent()
	var second_row: Control = qb._second[0].get_parent()
	check(top_row.get_index() == 0 and second_row.get_index() == 1 and qb._pages[1].get_index() == 0
		and qb._pages[0].get_index() == 1 and top_row.get_global_rect().position.y < second_row.get_global_rect().position.y,
		"the quickbar's page in use is its top row, as in Factorio: %s %s" % [top_row.get_global_rect(), second_row.get_global_rect()])
	qb._pages[0].pressed.emit()
	await get_tree().process_frame
	check(qb.chooser_open() and qb._chooser_row == 0, "a page button opens the page chooser for its row")
	check(qb._chooser_pages.size() == 10 and str(qb._chooser_pages[10].text) == "0", "ten pages, 0 for the tenth")
	await get_tree().process_frame
	var cr: Rect2 = qb.chooser.get_global_rect()
	var fr: Rect2 = qb.frame.get_global_rect()
	check(is_equal_approx(cr.position.x, fr.position.x) and (cr.end.y <= fr.position.y + 0.5 or is_zero_approx(cr.position.y)),
		"the chooser sits over the quickbar, on its left edge (or at the top when there's no room): %s %s" % [cr, fr])
	qb.pick_page(7)
	check(m.quickbar_upper_page() == 7 and not qb.chooser_open(), "picking a page shows it in that row and closes the chooser")
	check(str(qb._pages[0].text) == "7", "the second row's button says 7")
	qb.open_chooser(1, true)
	qb.pick_page(4)
	check(not m.server_quickbar or sent_one("qb_page").get("p") == 4, "the top row (the page in use) asks the mod for its page")
	m.quickbar_upper = 0
	qb.refresh()
	qb.open_chooser(1, true)
	key(KEY_ESCAPE)
	await get_tree().process_frame
	check(not qb.chooser_open(), "Esc closes the page chooser")
	sent()

	# --- the character screen ----------------------------------------------------------------------
	ui.window.open_crafting(true)
	await get_tree().process_frame
	await get_tree().process_frame
	var w = ui.window
	check(not w._sort_button.visible, "no sort button: Factorio 2.1 sorts by itself")
	var color_buttons := _all_buttons(w._char_frame).filter(func(b: Button) -> bool: return b.tooltip_text == "Color" and b.is_visible_in_tree())
	check(color_buttons.size() == 2, "the colour picker and colour buttons over the inventory")
	check(w._stripes.is_visible_in_tree(), "the empty striped rows under the slots")
	var crafting = w._crafting
	check(crafting.search.get_parent() is HBoxContainer and crafting.search.get_parent() != crafting, "the recipe search sits in Crafting's title bar")
	check(crafting._tabs.columns <= CraftingPanel.TABS_PER_ROW, "group tabs wrap at five a row")
	if m.has_signal("logistics_changed"):
		m.set("char_requests", [{"item": "iron-plate", "min": 50, "max": -1}])
		m.set("char_requests_on", true)
		m.set("char_logistics", true)
		w.show_tab("Logistics")
		w._logistics_sig = "-"
		w._refresh_logistics()
		check(_find_checkbox(w._logistics, "Personal logistics") != null and _find_checkbox(w._logistics, "Trash unrequested") != null,
			"Personal logistics and Trash unrequested, Factorio's labels")
		check(_find_button(w._logistics, "Add section") != null and _texts(w._logistics).has("Main"), "the Main section and Add section")
		# With logistic sections the switches send alone: a flat list would merge an item two sections request.
		m.set("char_sections", [{"i": 1, "g": "", "on": 1, "m": 1, "man": 1, "f": [["iron-plate", "normal", 100, 200, "", -1]]},
			{"i": 2, "g": "", "on": 1, "m": 1, "man": 1, "f": [["iron-plate", "normal", 10, -1, "", -1]]}])
		w._logistics_sig = "-"
		w._refresh_logistics()
		sent()
		var trash_box := _find_checkbox(w._logistics, "Trash unrequested")
		if trash_box != null:
			trash_box.button_pressed = true
		var sw := sent_one("set_char_requests")
		check(sw.get("trash") == 1 and not sw.has("l"), "Trash unrequested with sections sends the switch only, no flat request list: %s" % [sw])
		# "Add a request" answered by the picker after the tab was redrawn (its sections holder freed): the owner's
		# repeated `space_panels.gd:350` error (_default_stack_size on Nil) and no request; now it is sent.
		var holder: Node = null
		for c in w._logistics.get_children():
			if c.get("_last") is Dictionary and c.get("model") != null:  # character_window.gd CharacterSections
				holder = c
		var fake_picker := AnswerPicker.new()
		var add_slot: Control = null
		if holder != null:
			holder.set("picker", fake_picker)
			holder.set("held_item", Callable())
			for b in _all_slots(holder):
				if b.tooltip_text.begins_with("Add a request") or str(b.get("tip_title")) == "Add a request":
					add_slot = b
					break
		check(add_slot != null, "the sections holder's empty request slot")
		if add_slot != null:
			add_slot.clicked.emit(MOUSE_BUTTON_LEFT, false)
			w._logistics_sig = "-"
			w._refresh_logistics()
			await get_tree().process_frame
			check(not is_instance_valid(holder), "the holder freed by the redraw")
			sent()
			if fake_picker.answer.is_valid():
				fake_picker.answer.call("item", "copper-plate")
			var asked := sent().filter(func(msg: Dictionary) -> bool: return JSON.stringify(msg).contains("copper-plate"))
			var want := SpacePanels._stack_size_of(m, "copper-plate")
			var row: Array = []
			if asked.size() == 1:
				for req in asked[0].get("f", []):
					if req is Array and str(req[0]) == "copper-plate":
						row = req
			check(fake_picker.answer.is_valid() and row.size() >= 3 and int(row[2]) == want and want > 0,
				"a request picked after the tab was redrawn is still sent with the stack size (%d): %s" % [want, asked])
		m.set("char_sections", null)
	ui.close_all()

	# --- recipe tooltips, chat ----------------------------------------------------------------------
	var lines: Array = CraftingPanel.recipe_tip_lines(m, {"ingredients": [["iron-plate", 2]], "energy": 0.5,
		"products": [["iron-gear-wheel", 1]]})
	var heads := lines.map(func(l: Array) -> String: return str(l[0]))
	check(heads.has("Ingredients:") and heads.has("Products:") and heads.any(func(t: String) -> bool: return t.ends_with("Crafting time")),
		"Factorio's recipe tooltip: ingredients, crafting time, products: %s" % [heads])
	# Batch 3 C11: recipe "Made in:" machine icon rows from rdet.cm.
	var saved_cm: Dictionary = m.category_machines.duplicate(true)
	m.category_machines = {"oil-processing": ["oil-refinery"], "crafting-with-fluid": ["assembling-machine-2", "assembling-machine-3"]}
	var oil_rec := {"name": "basic-oil-processing", "ingredients": [["crude-oil", 100]], "energy": 5.0,
		"products": [["petroleum-gas", 45]], "hand": false, "categories": ["oil-processing"]}
	var made_list: Array = m.made_in(oil_rec)
	var oil_lines: Array = CraftingPanel.recipe_tip_lines(m, oil_rec, true)
	var icon_line: Array = []
	for ln in oil_lines:
		if ln is Array and ln.size() > 3 and str(ln[3]) == "icons":
			icon_line = ln
			break
	var tip_small := Kit.tooltip("Oil", [icon_line])
	var small_rects := tip_small.find_children("*", "TextureRect", true, false)
	var nine_machines := ["m1", "m2", "m3", "m4", "m5", "m6", "m7", "m8", "m9"]
	var tip_grid := Kit.tooltip("Many", [["Made in:", nine_machines, Kit.DISABLED_TEXT, "icons"]])
	var grids := tip_grid.find_children("*", "GridContainer", true, false)
	check(made_list == ["oil-refinery"] and icon_line.size() >= 4 and str(icon_line[0]) == "Made in:"
		and small_rects.size() == 1 and grids.size() == 1 and (grids[0] as GridContainer).columns == 8,
		"C11: recipe tooltip renders 'Made in:' machine icon rows (HBox<=8, Grid8>8): made=%s line=%s rects=%d grids=%d" % [made_list, icon_line, small_rects.size(), grids.size()])
	tip_small.free()
	tip_grid.free()
	m.category_machines = saved_cm
	ui.chat.open()
	await get_tree().process_frame
	check(ui.chat.backdrop_shown and ui.chat._input.placeholder_text == "", "the open console: a dark backdrop, a plain input line")
	check(ui.chat.get_global_rect().end.x >= ui.quickbar.frame.get_global_rect().end.x - 1.0, "as wide as the HUD up to the quickbar's right edge")
	ui.chat.close()
	await get_tree().process_frame
	check(not ui.chat.backdrop_shown, "closed: no backdrop")
	sent()

	# H3: Shift+wheel horizontal scroll in scroll panes (switch on and --shift-wheel-hscroll=off).
	# Keep the test scroll pane within the headless root viewport (64x64) so gui_get_hovered_control() resolves.
	var h3_frame := PanelContainer.new()
	h3_frame.position = Vector2.ZERO
	h3_frame.mouse_filter = Control.MOUSE_FILTER_STOP
	ui.add_child(h3_frame)
	var h3_scroll := ScrollContainer.new()
	h3_scroll.custom_minimum_size = Vector2(48, 36)
	h3_frame.add_child(h3_scroll)
	var h3_row := HBoxContainer.new()
	h3_scroll.add_child(h3_row)
	var h3_preview := ModelPreviewScript.new()
	h3_preview.custom_minimum_size = Vector2(24, 32)
	h3_preview.interactive = true
	h3_preview.shown_mesh = BoxMesh.new()
	h3_row.add_child(h3_preview)
	var h3_wide := Button.new()
	h3_wide.custom_minimum_size = Vector2(200, 32)
	h3_wide.text = "WideH3"
	h3_row.add_child(h3_wide)
	await get_tree().process_frame
	await get_tree().process_frame

	var push_wheel := func(at: Vector2, idx: int, shift: bool) -> void:
		var mm := InputEventMouseMotion.new()
		mm.position = at
		mm.global_position = at
		get_viewport().push_input(mm)
		var ev := InputEventMouseButton.new()
		ev.button_index = idx
		ev.pressed = true
		ev.shift_pressed = shift
		ev.position = at
		ev.global_position = at
		ev.factor = 1.0
		get_viewport().push_input(ev)

	var h3_input := PlayerInput.new()
	var h3_rig := CameraRig.new()
	h3_input.hud = hud
	h3_input.rig = h3_rig
	var preview_center: Vector2 = h3_preview.get_global_rect().get_center()
	var btn_center: Vector2 = Vector2(h3_scroll.get_global_rect().position.x + 40.0, h3_scroll.get_global_rect().get_center().y)
	var cam_was: float = h3_rig._distance_goal
	var preview_zoom_was: float = h3_preview.zoom
	push_wheel.call(preview_center, MOUSE_BUTTON_WHEEL_DOWN, true)
	var hovered_after_preview: bool = ui.shift_wheel_leaks(false)
	await get_tree().process_frame
	check(h3_scroll.scroll_horizontal > 0 and is_equal_approx(h3_preview.zoom, preview_zoom_was)
		and hovered_after_preview,
		"H3: Shift+wheel over interactive ModelPreview inside horizontal ScrollContainer scrolls pane sideways without zooming preview: h=%d zoom=%.2f hscroll=%s" % [
			h3_scroll.scroll_horizontal, h3_preview.zoom, hovered_after_preview])

	# Edge suppression: at scroll_horizontal == 0, Shift+wheel UP must not leak to PlayerInput camera zoom or held blueprint book.
	h3_scroll.scroll_horizontal = 0
	await get_tree().process_frame
	cam_was = h3_rig._distance_goal
	push_wheel.call(btn_center, MOUSE_BUTTON_WHEEL_UP, true)
	var edge_ev := InputEventMouseButton.new()
	edge_ev.button_index = MOUSE_BUTTON_WHEEL_UP
	edge_ev.pressed = true
	edge_ev.shift_pressed = true
	edge_ev.position = btn_center
	edge_ev.global_position = btn_center
	h3_input._mouse_button(edge_ev)
	await get_tree().process_frame
	check(h3_scroll.scroll_horizontal == 0 and is_equal_approx(h3_rig._distance_goal, cam_was),
		"H3: Shift+wheel at left edge of horizontal ScrollContainer does not leak to PlayerInput camera zoom: cam=%.2f vs %.2f" % [
			h3_rig._distance_goal, cam_was])

	# Minimap Shift+wheel still zooms when not over a horizontal ScrollContainer.
	var mm_zoom_was := float(ui.minimap.settings.get_value("map/minimap_zoom"))
	if ui.minimap.visible:
		push_wheel.call(ui.minimap._area.get_global_rect().get_center(), MOUSE_BUTTON_WHEEL_UP, true)
		var mm_hscroll: bool = ui.shift_wheel_leaks(true)
		await get_tree().process_frame
		check(float(ui.minimap.settings.get_value("map/minimap_zoom")) > mm_zoom_was and not mm_hscroll,
			"H3: minimap Shift+wheel zoom still works outside ScrollContainer")
		ui.minimap.settings.set_value("map/minimap_zoom", mm_zoom_was)

	# Switch off: --shift-wheel-hscroll=off restores ModelPreview Shift+wheel zoom capture and edge leak.
	Kit.shift_wheel_hscroll = false
	h3_scroll.scroll_horizontal = 0
	await get_tree().process_frame
	preview_zoom_was = h3_preview.zoom
	push_wheel.call(preview_center, MOUSE_BUTTON_WHEEL_UP, true)
	await get_tree().process_frame
	check(h3_scroll.scroll_horizontal == 0 and h3_preview.zoom < preview_zoom_was,
		"H3: --shift-wheel-hscroll=off lets ModelPreview capture Shift+wheel zoom again: h=%d zoom=%.2f->%.2f" % [
			h3_scroll.scroll_horizontal, preview_zoom_was, h3_preview.zoom])
	cam_was = h3_rig._distance_goal
	push_wheel.call(btn_center, MOUSE_BUTTON_WHEEL_UP, true)
	h3_input._mouse_button(edge_ev)
	var off_hscroll: bool = ui.shift_wheel_leaks(true)
	await get_tree().process_frame
	check(h3_rig._distance_goal < cam_was and not off_hscroll,
		"H3: --shift-wheel-hscroll=off restores edge-leak to camera zoom: %.2f->%.2f" % [cam_was, h3_rig._distance_goal])
	Kit.shift_wheel_hscroll = true
	# A vertical-only pane inside the sideways one that still has room to scroll the way the notch goes is not
	# a leak: the guard must leave that notch to it. Without room it is swallowed, as before.
	var h3_in := ScrollContainer.new()
	h3_in.custom_minimum_size = Vector2(40, 20)
	h3_in.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	var h3_col := VBoxContainer.new()
	var h3_tall := Button.new()
	h3_tall.custom_minimum_size = Vector2(30, 100)
	h3_col.add_child(h3_tall)
	h3_in.add_child(h3_col)
	h3_row.add_child(h3_in)
	await get_tree().process_frame
	await get_tree().process_frame
	h3_in.scroll_vertical = 0
	check(Kit.shift_wheel_leaks(h3_tall, true) and not Kit.shift_wheel_leaks(h3_tall, false),
		"H3: Shift+wheel over a vertical pane inside a sideways one: swallowed up at its top (no room), left to it down (room)")
	h3_in.scroll_vertical = 100000
	await get_tree().process_frame
	check(not Kit.shift_wheel_leaks(h3_tall, true) and Kit.shift_wheel_leaks(h3_tall, false),
		"H3: ... and the other way round at its bottom")
	h3_rig.free()
	h3_input.free()
	h3_frame.queue_free()
	await get_tree().process_frame


## The mouse on an alert button: an arrow at the screen's edge to each of its entities off the screen.
func _alert_hover(ui, m, ammo: Button) -> void:
	var said: Array = m.alerts.duplicate(true)
	var layer = ui.alert_arrows
	check(not layer.visible and not layer.is_processing(), "no alert hovered: the arrows' layer is hidden and idle")
	var camera_was := get_viewport().get_camera_3d()
	var cam := Camera3D.new()
	add_child(cam)
	cam.position = Vector3(0, 30, 20)
	cam.rotation_degrees = Vector3(-55, 0, 0)
	cam.make_current()
	layer.size = Vector2(1280, 720)  # (the headless window is 64x64)
	# One entity where the middle of the screen meets the ground, two far off to its left and right.
	var ground: Vector3 = Plane(Vector3.UP, 0.0).intersects_ray(cam.global_position, -cam.global_transform.basis.z)
	var mid := Vector2(ground.x, ground.z)
	var right := Vector2(cam.global_transform.basis.x.x, cam.global_transform.basis.x.z).normalized() * 900.0
	var si_was := int(m.character_si)
	m.character_si = 1  # known, as in a game: with none every surface counts as the shown one
	var si := 1
	var entry := func(at: Vector2, unit: int, on: int) -> Array: return [roundi(at.x * 256.0), roundi(at.y * 256.0), on, "stone-wall", unit]
	m.handle({"t": "al", "l": [["no_ammo", 1, [entry.call(mid + right, 20, si)]],
		["destroyed", 4, [entry.call(mid, 21, si), entry.call(mid + right, 22, si), entry.call(mid - right, 23, si), entry.call(mid - right, 24, si + 7)]]]})
	await get_tree().process_frame
	var wall: Button = ui.alerts._buttons.get("destroyed")
	wall.mouse_entered.emit()
	for i in 2:
		await get_tree().process_frame
	var frame := Rect2(Vector2.ZERO, layer.size)
	var xs: Array = layer.arrows.map(func(a: Dictionary) -> float: return a["at"].x)
	xs.sort()
	check(xs.size() == 2 and xs[0] < 100.0 and xs[1] > frame.size.x - 100.0
		and layer.arrows.all(func(a: Dictionary) -> bool: return frame.has_point(a["at"])),
		"hovering an alert: an arrow at the edge to each entity off the screen, none to the one on it or on another surface: %s" % [layer.arrows])
	check(layer.arrows.all(func(a: Dictionary) -> bool:
		var out := Vector2.UP.rotated(float(a["angle"]))
		return out.dot((a["at"] as Vector2) - frame.get_center()) > 0.0), "the arrows point outwards")
	# Straight to the next button, and its enter told before the last one's exit.
	ammo.mouse_entered.emit()
	wall.mouse_exited.emit()
	for i in 2:
		await get_tree().process_frame
	check(ui.alerts.hovered_kind == "no_ammo" and layer.arrows.size() == 1, "the next button's entities take over: %s" % [layer.arrows])
	ammo.mouse_exited.emit()
	for i in 2:
		await get_tree().process_frame
	check(layer.arrows.is_empty() and not layer.visible and not layer.is_processing(), "leaving the button takes the arrows away")
	ui.alerts.hover_on = false
	wall.mouse_entered.emit()
	for i in 2:
		await get_tree().process_frame
	check(layer.arrows.is_empty() and not layer.visible and ui.alerts.hovered_kind == "", "--alert-hover=off: no arrows")
	ui.alerts.hover_on = true
	wall.mouse_entered.emit()
	m.handle({"t": "al", "l": []})
	for i in 2:
		await get_tree().process_frame
	check(ui.alerts.hovered_kind == "" and not layer.visible, "the hovered alert ended: its arrows go too")
	layer.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	cam.free()
	if camera_was != null:
		camera_was.make_current()
	m.character_si = si_was
	m.alerts = said
	m.alerts_changed.emit()
	await get_tree().process_frame


## The information windows: the alert bar (`al`: buttons, counts, tooltips, clicking through the
## entities, icons in the world), Factoriopedia (its key, Alt+click, the index's tabs and grid, pages,
## links, history), item tooltips' stats, the logistic networks window (L), the statistics' tabs,
## surfaces and graphs, rich text in the chat (icons, colours, gps links and pings) and the
## technology screen's details (effects, trigger tasks, infinite levels).


func _info(hud: Hud, player: Node) -> void:
	var ui = hud.ui
	var m = ui.model
	ui.close_all()
	player.cursor_item = ""
	sent()

	# --- alerts -----------------------------------------------------------------------------------
	m.handle({"t": "al", "l": [["no_ammo", 3, [[2560, 0, 1, "gun-turret", 11], [5120, 0, 1, "gun-turret", 12]]],
		["no_material", 1, [[0, 2560, 1, "transport-belt", 13, "transport-belt"]]],
		["output_full", 929, [[7680, 0, 1, "assembling-machine-1", 14]]]]})
	for i in 2:
		await get_tree().process_frame
	var ammo: Button = ui.alerts._buttons.get("no_ammo")
	check(ammo != null and ammo.visible and ammo.get("count") == 3 and ammo.text == "" and ui.alerts._buttons.has("no_material")
		and (ammo.get("picture") != null or GuiAssets.core_sprite("icons/alerts/ammo-icon-red.png") == null),
		"al: a button per kind of alert, with its picture and its count drawn in the corner (not Godot's text over the icon)")
	var full: Button = ui.alerts._buttons.get("output_full")
	check((full == null or not full.visible) and not ui.alerts._lists.has("output_full"),
		"output full (not a Factorio alert) is left off the bar by default")
	var tip: Array = ui.alerts.tooltip_lines("no_ammo")
	check(str(tip[0][0]) == "3 turrets just ran out of ammunition." and str(tip[1][0]).ends_with("× 2") and str(tip[1][1]) == "gun-turret"
		and str(tip[2][0]) == "and 1 more", "the alert's tooltip says it in Factorio's words and lists the entities: %s" % [tip])
	check(str(ui.alerts.tooltip_lines("no_material")[1][0]).contains("needs"), "a ghost's alert says what it needs")
	Alerts.overview_on = false  # (as with --alert-click=old: a press looks at the place; the overview has its own checks below)
	var looked: Array = []
	var catch := func(at: Vector2) -> void: looked.append(at)
	ui.alerts.show_at.connect(catch)
	ammo.pressed.emit()
	ammo.pressed.emit()
	ammo.pressed.emit()
	ui.alerts.show_at.disconnect(catch)
	check(looked == [Vector2(10, 0), Vector2(20, 0), Vector2(10, 0)], "clicking an alert looks at its entities one after another: %s" % [looked])
	Alerts.overview_on = true
	check(ui.alerts._icons != null and ui.alerts._icons.shown.get("no_ammo") == 2 and ui.alerts._icons.shown.get("no_material") == 1,
		"alert icons over the entities in the world: %s" % [ui.alerts._icons.shown if ui.alerts._icons != null else null])
	await _alert_hover(ui, m, ammo)
	# Owner's G19: icons only over entities the 3D world holds. The mod's lists are seconds old, so a
	# building mined since (or one on a surface the world doesn't show) left its icon on empty ground.
	var fake_world := GDScript.new()
	fake_world.source_code = "extends RefCounted\nvar entities := {}\n"
	fake_world.reload()
	var fake_movers := GDScript.new()
	fake_movers.source_code = "extends RefCounted\nfunc position_of(unit: int) -> Variant:\n\treturn Vector3(30, 0, 4) if unit == 77 else null\n"
	fake_movers.reload()
	var icons = ui.alerts._icons
	var fw = fake_world.new()
	var turret_rec := WorldMirror.Rec.new()
	turret_rec.key = 11
	turret_rec.unit = 11
	turret_rec.pos = Vector2(10, 0)
	fw.entities[11] = turret_rec
	icons.world = fw
	icons.movers = fake_movers.new()
	m.handle({"t": "al", "l": [["no_ammo", 2, [[2560, 0, 1, "gun-turret", 11], [5120, 0, 1, "gun-turret", 12]]],
		["no_fuel", 1, [[9000, 9000, 1, "burner-mining-drill", 99]]],
		["train_fuel", 1, [[7680, 1024, 1, "locomotive", 77, "5"]]]]})
	await get_tree().process_frame
	check(icons.shown.get("no_ammo") == 1 and icons.shown.get("no_fuel") == 0 and icons.shown.get("train_fuel") == 1,
		"alert icons are drawn only over entities the world has (a mined drill's goes, a train's follows its locomotive): %s" % [icons.shown])
	check(icons.placed.get("train_fuel", []).size() == 1 and (icons.placed["train_fuel"][0] as Vector3).x == 30.0,
		"the train's icon is over the locomotive where it is drawn: %s" % [icons.placed.get("train_fuel")])
	# U4b: what lacks nutrients or food has their icon, not the fuel one; none of it on the alert bar.
	for unit: int in [21, 22, 23]:
		var machine := WorldMirror.Rec.new()
		machine.key = unit
		machine.unit = unit
		machine.pos = Vector2(unit, 0)
		fw.entities[unit] = machine
	var unfed := {"t": "al", "l": [["no_fuel", 3, [[5376, 0, 1, "biochamber", 21, "nutrients"],
		[5632, 0, 1, "captive-biter-spawner", 22, "food"], [5888, 0, 1, "stone-furnace", 23, "no_fuel"]]]]}
	m.handle(unfed)
	await get_tree().process_frame
	var by_kind: Array = ["no_nutrients", "no_food", "no_fuel"].map(func(k: String) -> Array:
		return icons.placed.get(k, []).map(func(at: Vector3) -> float: return at.x))
	check(by_kind == [[21.0], [22.0], [23.0]], "U4b: nutrients, food and fuel, each its own icon: %s" % [by_kind])
	check(not ui.alerts.KINDS.has("no_nutrients") and not ui.alerts.KINDS.has("no_food") and ui.alerts.map_marks().is_empty(),
		"U4b: neither is on the alert bar or the maps")
	AlertIconsScript.warnings_on = false
	icons.show_alerts(icons._last_lists, icons._last_si)
	check(icons.shown.get("no_fuel") == 3 and icons.shown.get("no_nutrients") == 0 and icons.shown.get("no_food") == 0,
		"U4b: --warning-icons=old: the fuel icon over all three: %s" % [icons.shown])
	AlertIconsScript.warnings_on = true
	# O4 (FFF-395): a train's state over its locomotive, from `tr`: "No path" flashing always, "Destination
	# full" steady and only in Alt-mode; the alert list's no-path icon isn't drawn twice.
	var state_movers := GDScript.new()
	state_movers.source_code = "extends RefCounted\nfunc position_of(unit: int) -> Variant:\n\treturn {77: Vector3(30, 0, 4), 88: Vector3(50, 0, 4)}.get(unit)\n"
	state_movers.reload()
	icons.movers = state_movers.new()
	m.handle({"t": "tr", "l": [[5, "no_path", 0, 0, 0, "", [77, 78]], [6, "destination_full", 0, 0, 0, "", [88]],
		[7, "on_the_path", 0, 250, 0, "Iron", [99]], [8, "destination_full", 0, 0, 0, "", [404]]]})
	m.handle({"t": "al", "l": [["train_path", 1, [[7680, 1024, 1, "locomotive", 77]]]]})
	await get_tree().process_frame
	var full_mesh := icons._meshes.get("train_destination_full") as MultiMeshInstance3D
	var path_mesh := icons._meshes.get("train_no_path") as MultiMeshInstance3D
	var path_blinks: bool = path_mesh != null and float((path_mesh.material_override as ShaderMaterial).get_shader_parameter("blink_period")) > 0.0
	var full_steady: bool = full_mesh != null and float((full_mesh.material_override as ShaderMaterial).get_shader_parameter("blink_period")) == 0.0
	check(icons.shown.get("train_no_path") == 1 and (icons.placed["train_no_path"][0] as Vector3).x == 30.0 and path_blinks
		and icons.shown.get("train_destination_full") == 1 and (icons.placed["train_destination_full"][0] as Vector3).x == 50.0 and full_steady
		and icons.shown.get("train_path") == 0,
		"O4: no path (flashing) and destination full (steady) over the trains' front carriages, from tr; the alert's no-path icon not again: %s" % [icons.shown])
	var alt_was: bool = ui.alt_mode
	ui.set_alt_mode(false)
	var hidden_off: bool = full_mesh != null and not full_mesh.visible and path_mesh.visible
	ui.set_alt_mode(true)
	var shown_on: bool = full_mesh != null and full_mesh.visible and path_mesh.visible
	ui.set_alt_mode(alt_was)
	check(hidden_off and shown_on, "O4: destination full only in Alt-mode (FFF-395), no path always")
	m.handle({"t": "tr", "l": []})
	icons.movers = fake_movers.new()
	var fuel_button = ui.alerts._buttons.get("no_fuel")
	check((fuel_button == null or not fuel_button.visible) and icons.shown.has("no_fuel"),
		"no fuel is an icon over the entity, not on the alert bar, as in Factorio (H5)")
	# Owner: low power over random machines. Factorio draws its blinking no-power icon only for no
	# power; a brownout (low_power) has no icon, nor does `pw`'s "not connected" (the alerts' unplugged
	# icon covers it). Factorio draws the 64-pixel picture at half size: one tile.
	var pwld := WorldMirror.new()
	for u in [41, 42, 43]:
		var prec := WorldMirror.Rec.new()
		prec.key = u
		prec.unit = u
		prec.pos = Vector2(u, 0)
		pwld.entities[u] = prec
	var power := FluidsPowerScript.new()
	add_child(power)
	power.world = pwld
	power.handle({"t": "pw", "k": 7, "part": 1, "parts": 1, "l": [41, 0, 42, 1, 43, 2]})
	await get_tree().process_frame
	var picon: Transform3D = power.icon_spots[0] if power.icon_spots.size() > 0 else Transform3D()
	check(power.icon_count() == 1 and is_equal_approx(picon.origin.x, 41.0) and is_equal_approx(picon.basis.x.length(), 1.0)
		and power.power_state(42) == FluidsPowerScript.LOW_POWER and power.has_no_power(43),
		"the no-power icon only over the machine with no power, one tile wide; low power and not connected get none: %d %s %s" % [power.icon_count(), picon, power.unpowered])
	power.world = null
	power.queue_free()
	pwld.free()
	# Alerts over tall/animated models, ghosts and inserters sit above the full model height (body + parts + arm).
	var pj_name := "pumpjack@builtin:placeholders"
	var pj_mesh: Mesh = ModelLibrary.mesh_for(pj_name)
	var pj_top := ModelLibrary.top_for(pj_name)
	check(pj_mesh != null and pj_top > pj_mesh.get_aabb().end.y + 0.5,
		"model_library records full animated model top above static body for pumpjack: top=%.2f static=%.2f"
		% [pj_top, pj_mesh.get_aabb().end.y if pj_mesh != null else -1.0])
	var aw := WorldMirror.new()
	aw.protos.add_entities([
		[101, "pumpjack", "mining-drill", -1.5, -1.5, 1.5, 1.5, 120, 120, 120, 3, 3],
		[102, "entity-ghost", "entity-ghost", -1.5, -1.5, 1.5, 1.5, 120, 120, 120, 3, 3],
		[103, "inserter", "inserter", -0.4, -0.4, 0.4, 0.4, 200, 160, 40, 1, 1],
		[104, "test-delayed-model", "container", -0.5, -0.5, 0.5, 0.5, 100, 100, 100, 1, 1],
	])
	var apj := WorldMirror.Rec.new()
	apj.key = 501
	apj.unit = 501
	apj.proto_id = 101
	apj.pos = Vector2(5, 6)
	apj.extra = {ModelLibrary.PACK_KEY: "builtin:placeholders"}
	var agh := WorldMirror.Rec.new()
	agh.key = 503
	agh.unit = 503
	agh.proto_id = 102
	agh.pos = Vector2(9, 6)
	agh.extra = {"gh": 101, ModelLibrary.PACK_KEY: "builtin:placeholders"}
	var ains := WorldMirror.Rec.new()
	ains.key = 504
	ains.unit = 504
	ains.proto_id = 103
	ains.pos = Vector2(12, 6)
	var adel := WorldMirror.Rec.new()
	adel.key = 502
	adel.unit = 502
	adel.proto_id = 104
	adel.pos = Vector2(15, 6)
	aw.entities[501] = apj
	aw.entities[503] = agh
	aw.entities[504] = ains
	aw.entities[502] = adel
	var apower := FluidsPowerScript.new()
	add_child(apower)
	apower.world = aw
	apower.handle({"t": "pw", "k": 1, "part": 1, "parts": 1, "l": [501, 0]})
	await get_tree().process_frame
	var apicon: Transform3D = apower.icon_spots[0] if apower.icon_spots.size() > 0 else Transform3D()
	var ghost_top := apower.entity_top(agh)
	var ins_top := apower.entity_top(ains)
	check(is_equal_approx(apower.entity_top(apj), pj_top)
		and apicon.origin.y - 0.5 * FluidsPowerScript.ICON_SIZE > pj_top
		and is_equal_approx(ghost_top, pj_top) and ins_top >= 1.15,
		"no-power icons, ghosts and inserters clear the full animated model height: pj=%.2f icon_y=%.2f ghost=%.2f ins=%.2f"
		% [pj_top, apicon.origin.y, ghost_top, ins_top])
	var aicons := AlertIconsScript.new()
	add_child(aicons)
	aicons.world = aw
	aicons.show_alerts({"no_fuel": [{"position": Vector2(5, 6), "si": 1, "unit": 501}],
		"depleted": [{"position": Vector2(15, 6), "si": 1, "unit": 502}]}, 1)
	var nf_y := (aicons.placed["no_fuel"][0] as Vector3).y
	var dep_before := (aicons.placed["depleted"][0] as Vector3).y
	adel.proto_id = 101
	adel.extra = {ModelLibrary.PACK_KEY: "builtin:placeholders"}
	ModelLibrary.generation += 1
	aicons._process(0.016)
	var dep_after := (aicons.placed["depleted"][0] as Vector3).y
	check(nf_y - 0.5 * AlertIconsScript.SIZE > pj_top and dep_after > dep_before + 1.5,
		"AlertIcons clears animated parts and refreshes when ModelLibrary.generation advances: nf=%.2f dep %.2f->%.2f"
		% [nf_y, dep_before, dep_after])
	# U4b: frozen, a turret without fluid and a roboport recharging, from `mst`; not over what has an alert's icon.
	aw.protos.add_entities([[105, "flamethrower-turret", "fluid-turret", -1, -1.5, 1, 1.5, 120, 120, 120, 2, 3],
		[106, "roboport", "roboport", -2, -2, 2, 2, 120, 120, 120, 4, 4]])
	var aport: WorldMirror.Rec
	for of: Array in [[505, 105, Vector2(20, 6)], [506, 106, Vector2(30, 6)]]:
		aport = WorldMirror.Rec.new()
		aport.key = of[0]
		aport.unit = of[0]
		aport.proto_id = of[1]
		aport.pos = of[2]
		if aport.unit == 505:
			aw.entities[505] = aport
	var status_x := func() -> Array:
		aicons._process(0.6)
		return ["frozen", "no_fluid", "recharging"].map(func(k: String) -> Array:
			return aicons.placed.get(k, []).map(func(at: Vector3) -> float: return at.x))
	var one := 16 * 256
	aw._on_machine_states([501, 9 + one, 504, 13 + one, 505, 13 + one, 506, 16 + one])
	var first: Array = status_x.call()
	check(first == [[], [20.0], []], "U4b: fluid icon over the turret only, none over the frozen drill with a fuel icon or a roboport not here: %s" % [first])
	aicons.show_alerts({}, 1)
	aw.entities[506] = aport
	aw.entities_changed.emit(Vector2i.ZERO)
	var then: Array = status_x.call()
	check(then == [[5.0], [20.0], [30.0]], "U4b: the frozen icon once the alert's is gone, the roboport's once it is here: %s" % [then])
	var frozen_mm := (aicons._meshes["frozen"] as MultiMeshInstance3D).multimesh
	# A mark a rewrite would take away (writing a kind puts its count back). Not a transform: the headless renderer keeps none.
	var frozen_count := frozen_mm.instance_count
	frozen_mm.instance_count = frozen_count + 2
	aw._on_machine_states([501, 9 + one])
	aicons._process(0.6)
	check(frozen_mm.instance_count == frozen_count + 2, "U4b: an `mst` that moves no icon writes none again")
	frozen_mm.instance_count = frozen_count
	var frozen_paint := (aicons._meshes["frozen"] as MultiMeshInstance3D).material_override as ShaderMaterial
	check(float(frozen_paint.get_shader_parameter("blink_period")) > 0.0 and ["frozen", "no_fluid", "recharging"].all(
		func(k: String) -> bool: return not ui.alerts.KINDS.has(k)), "U4b: they blink, and none is on the alert bar")
	aw._on_machine_states([501, one, 504, one, 505, one, 506, 7 + one])
	var working_again: Array = status_x.call()
	check(working_again == [[], [], []] and aw.machine_warned.is_empty(), "U4b: gone when it works again, or is only low on power: %s" % [working_again])
	# The only one warned of is removed: its icon goes though no `mst` comes.
	aw._on_machine_states([505, 13 + one])
	var before: Array = status_x.call()
	aw.handle({"t": "del", "k": 1, "r": 1, "u": 505})
	var after: Array = status_x.call()
	check(before == [[], [20.0], []] and after == [[], [], []], "U4b: a removed turret's icon goes with it: %s %s" % [before, after])
	AlertIconsScript.warnings_on = false
	var old_icons := AlertIconsScript.new()
	add_child(old_icons)
	old_icons.world = aw
	aw._on_machine_states([501, 9 + one])
	old_icons._process(0.6)
	check(not old_icons.placed.has("frozen"), "U4b: --warning-icons=old: none of them")
	AlertIconsScript.warnings_on = true
	old_icons.world = null
	old_icons.queue_free()
	aicons.world = null
	aicons.queue_free()
	apower.world = null
	apower.queue_free()
	aw.free()
	var ModelSkinScript = load("res://scripts/world/model_skin.gd")
	var bimg := Image.create_empty(9, 2, false, Image.FORMAT_RGBAF)
	for f in 2:
		bimg.set_pixel(0 * 3 + 1, f, Color(0.0, 1.0, 0.0, 0.0))
		bimg.set_pixel(1 * 3 + 1, f, Color(0.0, 1.0, 0.0, 1.5 if f == 1 else 0.0))
		bimg.set_pixel(2 * 3 + 1, f, Color(0.0, 0.0, -1.0, 0.3) if f == 1 else Color(0.0, 1.0, 0.0, 0.0))
	var barr := []
	barr.resize(Mesh.ARRAY_MAX)
	barr[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3(0.0, 0.5, 0.0), Vector3(0.0, 1.0, 0.0), Vector3(0.0, 0.3, -0.2)])
	barr[Mesh.ARRAY_CUSTOM3] = PackedFloat32Array([0.999, 0.0, 0.0, 0.0, 1.999, 0.0, 0.0, 0.0, 2.999, 0.0, 0.0, 0.0])
	var peak := float(ModelSkinScript.peak_y({"image": bimg, "frames": 2, "joints": 3}, [[[], barr, 0]]))
	check(absf(peak - 2.5) < 0.05, "ModelSkin.peak_y measures tight animated bone peak without box inflation: %.3f" % peak)
	icons.world = null
	icons.movers = null
	# Owner's #18: an alert on another surface opens that surface's map, centred on it.
	var si_was: int = m.character_si
	m.character_si = 1
	m.handle({"t": "al", "l": [["no_ammo", 1, [[40 * 256, 8 * 256, 3, "gun-turret", 21]]]]})
	await get_tree().process_frame
	Alerts.overview_on = false  # (--alert-click=old: at once, as a click in the overview does)
	ui.alerts._buttons.get("no_ammo").pressed.emit()
	Alerts.overview_on = true
	check(ui.map_open() and m.map_si == 3 and ui.map_view.centre == Vector2(40, 8) and not ui.map_view.following,
		"clicking an alert on another surface shows it on that surface's map: si %d at %s" % [m.map_si, ui.map_view.centre])
	ui.open_map(false)
	m.character_si = si_was
	m.handle({"t": "al", "l": []})
	await get_tree().process_frame
	check(not ammo.visible and ui.alerts._icons.shown.get("no_ammo") == 0, "alerts that ended go away")

	# --- F1, F2, F3: the character's tabs -------------------------------------------------------------
	var logistics_was = m.char_logistics
	m.char_logistics = true
	for f in [[KEY_F1, "Logistics"], [KEY_F3, "Crafting"], [KEY_F2, "Character"]]:
		key(f[0])
		check(ui.window.is_open() and ui.window.current_tab() == f[1], "%s opens the character's %s: %s" % [OS.get_keycode_string(f[0]), f[1], ui.window.current_tab()])
	ui.close_all()
	ui.trains_window.open(true)
	key(KEY_F1)
	check(ui.window.current_tab() == "Logistics" and ui.window.is_open() and not ui.trains_window.is_open(), "F1 with another window open: the character's in its place")
	ui.window.show_tab("Crafting")
	ui.close_all()
	m.char_logistics = logistics_was

	# --- the train overview's key, the second quickbar's -----------------------------------------------
	key(KEY_O)
	var trains_open: bool = ui.trains_window.is_open()
	key(KEY_O)
	check(trains_open and not ui.trains_window.is_open(), "O opens and closes the train overview")
	var page_was: int = m.quickbar_page
	Settings.bind("next_quickbar", [KEY_F7])
	Settings.bind("previous_quickbar", [KEY_F9])
	key(KEY_F7)
	var page_next: int = m.quickbar_page
	key(KEY_F9)
	key(KEY_F9)
	check(not m.server_quickbar or (page_next == page_was % 10 + 1 and m.quickbar_page == (page_was + 8) % 10 + 1),
		"next and previous quickbar, bound: %d, %d, %d" % [page_was, page_next, m.quickbar_page])
	m.select_quickbar_page(page_was)
	for action in ["next_quickbar", "previous_quickbar"]:
		Settings.bind(action, [])

	# --- Factoriopedia ----------------------------------------------------------------------------
	m._pedia_index_asked = -10000  # _parity's ItemPicker open may have asked within the 3 s throttle
	sent()
	Settings.bind("toggle_factoriopedia", [KEY_F7])
	key(KEY_F7)
	await get_tree().process_frame
	check(ui.pedia.is_open() and sent().any(func(c) -> bool: return c.get("t") == "pedia_index"), "its key, once bound, opens Factoriopedia and asks for its index")
	m.handle({"t": "pidx", "part": 1, "parts": 2, "g": [["logistics", "a"], ["intermediate-products", "c"], ["technologies", "zzz"]],
		"l": [["item", "transport-belt", "logistics", "belt", "a"], ["item", "wooden-chest", "logistics", "storage", "a"]]})
	m.handle({"t": "pidx", "part": 2, "parts": 2, "l": [["item", "iron-plate", "intermediate-products", "raw-material", "a"],
		["recipe", "basic-oil-processing", "intermediate-products", "fluid-recipes", "a"], ["technology", "automation", "technologies", "technologies", "a"]]})
	await get_tree().process_frame
	var tab_buttons: Array = ui.pedia._tabs.get_children().filter(func(c) -> bool: return c is Button)
	check(m.pedia_index.size() == 5 and tab_buttons.size() == 2 and ui.pedia._tabs.get_child_count() == 6 and ui.pedia.grid_rows().size() == 2
		and ui.pedia.grid_rows()[0].get_child_count() == 10,
		"the index's groups are tabs (technologies have none; the row filled), the group's things rows by subgroup, ten wide (%d tabs, %d rows)" % [tab_buttons.size(), ui.pedia.grid_rows().size()])
	ui.pedia._search.text = "iron"
	ui.pedia._fill_grid()
	check(ui.pedia.grid_rows().size() == 1 and ui.pedia.row_things(ui.pedia.grid_rows()[0]).size() == 1, "search finds things across every group")
	ui.pedia._search.text = ""
	ui.pedia._fill_grid()
	ui.open_pedia("entity", "transport-belt")
	check(ui.pedia.kind == "item" and ui.pedia.thing == "transport-belt" and m._pedia_asked.has("item/transport-belt"),
		"an entity an item builds opens the item's page (as Factoriopedia does), asked for: %s" % [m._pedia_asked.keys()])
	var pin_btn := ui.pedia.find_child("Pin", true, false) as Button
	check(pin_btn != null and not pin_btn.disabled, "Factoriopedia's Pin button is enabled")
	if pin_btn != null:
		pin_btn.pressed.emit()
		pin_btn.pressed.emit()
		check(ui.pinned_pages.size() == 1 and ui.pinned_pages[0].thing == "transport-belt" and ui.pinned_pages[0].is_inside_tree(),
			"Pin pins the shown page to the screen as one small panel (pinning it again adds none)")
		ui.pedia.open(false)
		check(ui.pinned_pages[0].visible, "the pinned panel stays when Factoriopedia is closed")
		ui.pinned_pages[0].find_child("Open", true, false).pressed.emit()
		check(ui.pedia.is_open() and ui.pedia.thing == "transport-belt", "its name opens the full page")
		var pinned_panel: Control = ui.pinned_pages[0]
		var xs: Array = pinned_panel.find_children("*", "Button", true, false).filter(func(c) -> bool: return c.name != "Open")
		xs[xs.size() - 1].pressed.emit()
		check(ui.pinned_pages.is_empty(), "its close button unpins it")
	m.handle({"t": "pedia", "kind": "item", "name": "transport-belt", "found": 1, "d": {"stack": 100, "made": ["transport-belt"],
		"used": ["fast-transport-belt", "underground-belt"], "entity": {"type": "transport-belt", "hp": 150, "belt": 15, "res": [["fire", 0, 90]]}}})
	m.handle({"t": "pedia", "kind": "recipe", "name": "transport-belt", "found": 1, "d": {"ing": [["item", "iron-plate", 1], ["item", "iron-gear-wheel", 1]],
		"prod": [["item", "transport-belt", 2]], "time": 0.5, "made_in": ["assembling-machine-1"], "unlocked": ["logistics"]}})
	for i in 3:
		await get_tree().process_frame
	var texts: Array = _texts(ui.pedia._page)
	check(texts.has("Stack size:") and texts.has(" 100") and texts.has("Speed:") and texts.has("Base health:") and texts.has("Used in")
		and texts.has("Ingredients") and texts.has("Products") and texts.has("Made in") and texts.has("0.5 s") and texts.has(" Crafting time")
		and texts.has("Iron gear wheel") and texts.has("Resistances") and ui.pedia._page_title.text == "Transport belt (Recipe/Item/Entity)",
		"the page as Factoriopedia's: title with every kind, stats box, Ingredients / time / Products, Made in, Used in: %s %s" % [ui.pedia._page_title.text, texts])
	check(ui.pedia._page.find_child("Tech_logistics", true, false) != null, "Unlocked by shows the technology's card")
	var links: Array = []
	_collect(ui.pedia._page, links)
	var used: Array = links.filter(func(b) -> bool: return b.thing == "underground-belt")
	check(not used.is_empty(), "what it's used in links to those pages")
	if not used.is_empty():
		used[0].pressed.emit()
	check(ui.pedia.thing == "underground-belt" and not ui.pedia._back.disabled, "a link opens its page; back is possible")
	ui.pedia._back.pressed.emit()
	check(ui.pedia.thing == "transport-belt" and not ui.pedia._forward.disabled, "back goes to the last page, forward is possible")
	m.handle({"t": "pedia", "kind": "item", "name": "coal", "found": 1, "d": {"stack": 50, "fuel": 4000000, "fcat": ["chemical"]}})
	var info: Array = ui.item_info("coal")
	check(info.has(["Fuel value: 4 MJ"]) and info.has(["Stack size: 50"]), "item tooltips get Factorio's stats (fuel value, stack size): %s" % [info])
	m.handle({"t": "pedia", "kind": "item", "name": "rocket-fuel", "found": 1, "d": {"stack": 10, "fuel": 100000000, "fcat": ["chemical"], "facc": 1.8, "ftop": 1.15}})
	info = ui.item_info("rocket-fuel")
	check(info.has(["Vehicle acceleration: 180%"]) and info.has(["Vehicle top speed: 115%"]) and not ui.item_info("coal").any(func(l) -> bool: return str(l[0]).begins_with("Vehicle")),
		"a fuel's acceleration and top speed multipliers are listed when not 100%%: %s" % [info])
	m.handle({"t": "pedia", "kind": "item", "name": "firearm-magazine", "found": 1, "d": {"stack": 200, "ammo": "bullet", "mag": 10, "dmg": [["physical", 5]]}})
	m.handle({"t": "pedia", "kind": "item", "name": "heavy-armor", "found": 1, "d": {"stack": 1, "res": [["physical", 6, 30], ["fire", 0, 30]], "bonus": 0}})
	info = ui.item_info("firearm-magazine")
	check(info.has(["Magazine size: 10"]) and info.has(["Damage: 5 Physical"]) and info.has(["Ammo category: Bullet"]),
		"ammo's tooltip: category, magazine size, damage: %s" % [info])
	check(ui.item_info("heavy-armor").any(func(l) -> bool: return str(l[0]).contains("Physical: 6/30%")),
		"armour's tooltip lists its resistances: %s" % [ui.item_info("heavy-armor")])
	m.handle({"t": "pedia", "kind": "recipe", "name": "uranium-processing", "found": 1, "d": {"ing": [["item", "uranium-ore", 10]], "time": 12,
		"prod": [["item", "uranium-235", 0.007], ["item", "uranium-238", 0.993]], "prod_detail": [[0.007, 1, 1], [0.993, 1, 1]], "made_in": ["centrifuge"]}})
	m.handle({"t": "pedia", "kind": "entity", "name": "huge-rock", "found": 1, "d": {"type": "simple-entity", "hp": 2000, "mtime": 3,
		"mine": [["item", "stone", 37], ["item", "coal", 37]], "mine_detail": [[1, 24, 50], [1, 24, 50]]}})
	ui.pedia.show_page("recipe", "uranium-processing")
	ui.pedia.show_page("entity", "huge-rock")
	for i in 3:
		await get_tree().process_frame
	check(_texts(ui.pedia._page).has("24-50 × "), "a rock's mining results give the amount range, not the average: %s" % [_texts(ui.pedia._page)])
	ui.pedia.show_page("recipe", "uranium-processing")
	for i in 3:
		await get_tree().process_frame
	check(_texts(ui.pedia._page).has("0.7% × ") and _texts(ui.pedia._page).has("99.3% × "),
		"a recipe's products give their chance (0.7%% Uranium-235), not the average: %s" % [_texts(ui.pedia._page)])
	# Red slots for locked entries while unresearched things are visible, tile picture, and space connection page.
	m.handle({"t": "plock", "part": 1, "parts": 1, "hide": 0, "all": 1, "l": [["item", "wooden-chest"], ["recipe", "basic-oil-processing"]]})
	await get_tree().process_frame
	var red_ok := false
	for r in ui.pedia.grid_rows():
		for b in ui.pedia.row_things(r):
			if b.thing == "wooden-chest":
				red_ok = b.theme_type_variation == "FRedSlotButton"
	check(red_ok, "locked entries use FRedSlotButton when unresearched things are shown")
	m.handle({"t": "pedia", "kind": "tile", "name": "grass-1", "found": 1, "d": {"walk": 1.0, "color": [0.3, 0.45, 0.2]}})
	ui.pedia.show_page("tile", "grass-1")
	await get_tree().process_frame
	check(ui.pedia._page.find_child("Picture", true, false) != null, "tile page shows a tile swatch Picture")
	m.handle({"t": "pedia", "kind": "space-connection", "name": "nauvis-vulcanus", "found": 1,
		"d": {"from": "nauvis", "to": "vulcanus", "length": 15000,
			"spawns": [["item", "metallic-asteroid-chunk", [[0.1, 0.01], [0.9, 0.02]]]]}})
	ui.pedia.show_page("space-connection", "nauvis-vulcanus")
	await get_tree().process_frame
	var route_texts: Array = _texts(ui.pedia._page)
	check(ui.pedia._page.find_child("SpawnGraph", true, false) != null and route_texts.has("Length:") and route_texts.has(" 15k km")
		and route_texts.has("Asteroids") and route_texts.has("Connections"),
		"space connection page shows stats, asteroid spawn graph, asteroids and planet links: %s" % [route_texts])
	key(KEY_F7)
	Settings.bind("toggle_factoriopedia", [])
	await get_tree().process_frame
	check(not ui.pedia.is_open(), "the key again closes it")
	# Alt+click on an inventory slot opens its page.
	var slots_were := [m.main_slots, m.counts, m.has_slots]
	m.set_inventory_slots([["iron-plate", 60]], 10)
	ui.toggle_inventory()
	await get_tree().process_frame
	await get_tree().process_frame
	var slot: Control = _find_slot_item(ui.window, "iron-plate")
	if slot != null:
		# What _input does with the hovered control (the GUI's hover itself isn't reliable in a
		# headless run: it depended on what earlier sections did).
		check(ui.alt_click(slot), "Alt+click on a slot is taken")
		await get_tree().process_frame
	check(slot != null and ui.pedia.is_open() and ui.pedia.thing == "iron-plate" and player.cursor_item == "",
		"Alt+click on an inventory slot opens its Factoriopedia page (and picks nothing up)")
	ui.close_all()
	m.main_slots = slots_were[0]
	m.counts = slots_were[1]
	m.has_slots = slots_were[2]
	m._shown = []

	# --- logistic networks (L) --------------------------------------------------------------------
	# A player with a camera rig, so the remote view can start.
	var rig_script := GDScript.new()
	rig_script.source_code = "extends Node3D\nvar target: Node3D = null\n"
	rig_script.reload()
	var rp_script := GDScript.new()
	rp_script.source_code = "extends Node\nvar rig: Node3D = null\nvar avatar: Node3D = null\nvar cursor_item := \"\"\nvar cursor_tool := \"\"\n"
	rp_script.reload()
	var real_player = ui.player
	var rig_player: Node = rp_script.new()
	var world_holder := Node3D.new()
	add_child(world_holder)
	rig_player.rig = rig_script.new()
	rig_player.avatar = Node3D.new()
	world_holder.add_child(rig_player.rig)
	world_holder.add_child(rig_player.avatar)
	add_child(rig_player)
	ui.player = rig_player
	sent()
	key(KEY_L)
	await get_tree().process_frame
	await get_tree().process_frame
	check(ui.networks.is_open() and sent_one("lnets").size() > 0, "L opens the logistic networks window and asks for them")
	m.handle({"t": "lnets", "l": [[4, 1, "nauvis", [998, 1000], [201, 201], 34, 22, 138, 108, 2560, 512, ""],
		[9, 4, "vulcanus", [10, 12], [0, 5], 2, 1, 3, 1, 0, 0, "[item=iron-plate] Mall"]]})
	m.handle({"t": "lnet", "id": 4, "found": 1, "log": [998, 1000], "con": [201, 201], "items": [["stone", 17750], ["copper-cable", 9600]]})
	await get_tree().process_frame
	var net_texts := _texts(ui.networks)
	var robots_slot = ui.networks.find_child("Member_logistic-robot", true, false)
	check(ui.networks.selected == 4 and ui.networks._items.get_child(1).get("item") == "copper-cable" and robots_slot != null and robots_slot.count == 1000
		and robots_slot.tip_title == "Logistic robots: 998 / 1000 available" and net_texts.any(func(t) -> bool: return str(t).begins_with("[Iron plate] Mall")),
		"every network with its robots, the selected one's items: %s" % [net_texts.slice(0, 12)])
	var looks: Array = []
	var catch_net := func(at: Vector2, si: int) -> void: looks.append([at, si])
	ui.networks.show_at.connect(catch_net)
	(ui.networks.find_child("LookAtIt", true, false) as Button).pressed.emit()
	ui.networks.show_at.disconnect(catch_net)
	check(looks == [[Vector2(10, 2), 1]], "Look at it goes to a roboport of the network: %s" % [looks])
	await get_tree().process_frame
	check(ui.map_view.is_open() and not ui.remote and ui.remote_frame.visible and ui.remote_frame.networks_open and not ui.map_view.surfaces_panel.visible
		and not (ui.remote_frame.title_bar.find_child("Search", true, false) as Control).visible,
		"as in Factorio it opens on the map: the frame's title bar without search, its frames where the Surfaces panel was")
	check(ui.map_view.layers.force_logistic and ui.map_view.centre == Vector2(10, 2),
		"the map is centred on the network with its logistic area shown: %s" % [ui.map_view.centre])
	ui.networks.open(true)
	key(KEY_L)
	await get_tree().process_frame
	await get_tree().process_frame
	check(not ui.networks.is_open() and not ui.map_view.is_open() and not ui.map_view.layers.force_logistic, "L again closes it, and the map it opened")
	key(KEY_L)
	await get_tree().process_frame
	await get_tree().process_frame
	ui.remote_frame.close_requested.emit()
	await get_tree().process_frame
	await get_tree().process_frame
	check(not ui.networks.is_open() and not ui.map_view.is_open() and not ui.remote, "the frame's close closes the networks window and the map")
	var map_was: bool = ui.get_script().networks_map
	ui.get_script().networks_map = false
	key(KEY_L)
	await get_tree().process_frame
	await get_tree().process_frame
	check(ui.networks.is_open() and ui.remote and not ui.map_view.is_open(), "--networks-map=off: over the remote view, as before")
	key(KEY_L)
	await get_tree().process_frame
	await get_tree().process_frame
	ui.get_script().networks_map = map_was
	ui.player = real_player
	rig_player.queue_free()
	world_holder.queue_free()

	# --- statistics: tabs, surfaces, graphs ------------------------------------------------------
	sent()
	key(KEY_P)
	await get_tree().process_frame
	sent()
	check(ui.stats._tabs.get_child_count() == 5 and ui.stats._scales.get_child_count() == 9,
		"production statistics has Factorio's tabs (Items, Fluids, Buildings, Pollution, Kills) and nine time scales (5s ... All)")
	_find_button(ui.stats, "Pollution").pressed.emit()
	var ask := sent_one("stats")
	check(ask.get("kind") == "pollution" and ask.get("g") == [], "the Pollution tab asks for pollution with graph lines: %s" % [ask])
	m.handle({"t": "stats", "kind": "pollution", "prec": ask.get("prec", 2), "si": 1, "l": [["boiler", 30.0, 0.0, 1800, 0], ["grass-1", 0.0, 20.0, 0, 1200]],
		"gr": [["boiler", [1, 2, 3], [0, 0, 0]], ["grass-1", [0, 0, 0], [5, 4, 3]]]})
	await get_tree().process_frame
	var side0: Node = ui.stats._sides[0]["grid"]
	var side1: Node = ui.stats._sides[1]["grid"]
	check(ui.stats._in_graph.lines.size() == 2 and ui.stats._colors.size() == 2 and side0.find_child("Row_boiler", false, false) != null
		and side0.find_child("Row_grass-1", false, false) == null and side1.find_child("Row_grass-1", false, false) != null,
		"two panels, each with a graph line per drawn row and its own rows (produced left, consumed right)")
	sent()
	(ui.stats._sides[0]["universe"] as CheckBox).button_pressed = true
	check(sent_one("stats").get("si") == 0 and (ui.stats._sides[1]["universe"] as CheckBox).button_pressed,
		"Universe statistics asks for every surface's statistics (both panels' boxes follow)")
	(ui.stats._sides[0]["universe"] as CheckBox).button_pressed = false
	sent()
	var row_boiler: Control = side0.find_child("Row_boiler", false, false)
	var click := InputEventMouseButton.new()
	click.button_index = MOUSE_BUTTON_LEFT
	click.pressed = true
	row_boiler.gui_input.emit(click)
	check(not (sent_one("stats").get("g", []) as Array).has("boiler"), "clicking a drawn row takes its line away")
	sent()
	(ui.stats._sides[0]["box"].find_child("Reset", true, false) as Button).pressed.emit()
	check(ui.stats.graph_names.is_empty() and (sent_one("stats").get("g", []) as Array).has("boiler"), "reset draws the busiest again")
	sent()
	(ui.stats._scales.get_child(8) as Button).pressed.emit()
	check(sent_one("stats").get("prec") == 9 and ui.stats.prec == ui.stats.ALL, "All asks for prec 9 (rows by all-time totals)")
	m.handle({"t": "stats", "kind": "pollution", "prec": 9, "si": 1, "l": [["boiler", 30.0, 0.0, 1800, 0]], "gr": []})
	await get_tree().process_frame
	check(_texts(ui.stats._sides[0]["grid"]).has("1.8k"), "All shows the all-time totals: %s" % [_texts(ui.stats._sides[0]["grid"])])
	ui.stats.toggle_search()
	ui.stats._search_box.text = "nothing like it"
	ui.stats._search_box.text_changed.emit(ui.stats._search_box.text)
	check(ui.stats._sides[0]["grid"].find_child("Row_boiler", false, false) == null, "the search hides rows that don't match")
	ui.stats.toggle_search()
	(ui.stats._scales.get_child(0) as Button).pressed.emit()
	ui.stats.visible = false
	ui.stats.toggle("electric", {"u": 9})
	await get_tree().process_frame
	check(ui.stats._title.text == "Electric network info" and ui.stats._summary.visible and not ui.stats._tabs.visible
		and ui.stats._sides[2]["box"].visible, "a pole opens Electric network info: summary bars, no tabs, three panels")
	m.handle({"t": "stats", "kind": "electric", "prec": ui.stats.prec, "l": [["steam-engine", 0.0, 540.0, 0, 32400],
		["inserter", 540.0, 0.0, 792, 0]], "st": [["accumulator", 1000, 5000000]],
		"sgr": [["accumulator", [1000000, 2000000, 3000000]]]})
	await get_tree().process_frame
	var acc_graph: Control = ui.stats._sides[2]["graph"]
	check(_texts(ui.stats).has("9 W / 9 W") and _texts(ui.stats).has("5 MJ") and ui.stats._sides[2]["grid"].find_child("Row_accumulator", false, false) != null
		and acc_graph.lines.size() == 1 and acc_graph.lines[0][0] == "accumulator" and acc_graph.unit == "J",
		"satisfaction, the accumulators' charge, their rows and storage graph: %s (%d lines)" % [_texts(ui.stats._summary), acc_graph.lines.size()])
	sent()
	var row_acc: Control = ui.stats._sides[2]["grid"].find_child("Row_accumulator", false, false)
	row_acc.gui_input.emit(click)
	check(not (sent_one("stats").get("sg", []) as Array).has("accumulator"), "clicking an accumulator row takes its line away")
	sent()
	(ui.stats._sides[2]["box"].find_child("Reset", true, false) as Button).pressed.emit()
	check(ui.stats.storage_graph_names.is_empty() and (sent_one("stats").get("sg", []) as Array).has("accumulator"),
		"accumulator panel reset draws the busiest accumulators again")
	m.handle({"t": "stats", "kind": "electric", "prec": ui.stats.prec, "l": [["steam-engine", 0.0, 540.0, 0, 32400]],
		"st": [], "sgr": [], "ef": [500, 1000, 500, 2000, 2500000, 5000000]})
	await get_tree().process_frame
	check(_texts(ui.stats).has("30 kW / 60 kW") and _texts(ui.stats).has("30 kW / 120 kW") and _texts(ui.stats).has("2.5 MJ / 5 MJ")
		and is_equal_approx((ui.stats._bars["Satisfaction"][0] as ProgressBar).value, 0.5),
		"the summary bars from the network's last update (flow_last_tick): %s" % [_texts(ui.stats._summary)])
	# Quality choice in production statistics: All (separate), All (merged), and unlocked qualities.
	m.handle({"t": "quals", "l": [["normal", 0, 1], ["uncommon", 1, 1], ["rare", 2, 1]]})
	ui.stats.visible = false
	ui.stats.toggle("item")
	await get_tree().process_frame
	var qopt := ui.stats._sides[0]["quality"] as OptionButton
	check(qopt.visible and qopt.item_count == 5 and qopt.get_item_text(0) == "All (separate)" and qopt.get_item_text(1) == "All (merged)",
		"quality dropdown offers All (separate), All (merged), and unlocked qualities: %d" % qopt.item_count)
	sent()
	ui.stats.set_quality("uncommon")
	var qask := sent_one("stats")
	check(qask.get("q") == "uncommon" and (ui.stats._sides[1]["quality"] as OptionButton).selected == qopt.selected,
		"picking a quality asks with q and syncs both panels: %s" % [qask])
	m.handle({"t": "stats", "kind": "item", "prec": ui.stats.prec, "q": "uncommon", "si": 1,
		"l": [["iron-plate@uncommon", 12.0, 0.0, 720, 0]], "gr": [["iron-plate@uncommon", [10, 12], [0, 0]]]})
	await get_tree().process_frame
	var urow: Control = ui.stats._sides[0]["grid"].find_child("Row_iron-plate_uncommon", false, false)
	var uslot: Control = urow.find_children("*", "Button", true, false)[0] if urow != null else null
	check(urow != null and uslot != null and uslot.get("quality") == "uncommon",
		"non-normal quality row renders with its quality badge")
	ui.stats.set_quality("separate")
	_find_button(ui.stats, "Fluids").pressed.emit()
	check(not (ui.stats._sides[0]["quality"] as OptionButton).visible, "Fluids tab hides the quality dropdown")
	ui.stats.visible = false

	# --- the game-wide windows: bonuses, alerts configuration, achievements, permissions -----------
	sent()
	ui.open_global("bonuses")
	check(ui.bonuses.is_open() and sent_one("bonuses").get("t") == "bonuses", "the Bonuses window asks for the force's bonuses")
	m.handle({"t": "bonus", "l": [["inserter_stack_size_bonus", 1, ["inserter"]], ["worker_robots_speed_modifier", 0.35, ["logistic-robot", "construction-robot"]],
		["worker_robots_storage_bonus", 1, ["logistic-robot", "construction-robot"]], ["ammo_damage:bullet", 0.8, ["firearm-magazine"]],
		["turret_attack:gun-turret", 0.4, ["gun-turret"]]]})
	await get_tree().process_frame
	var bt := _texts(ui.bonuses)
	check(bt.has("Inserter capacity: +1") and bt.has("Movement speed: +35%\nCargo capacity: +1") and bt.has("Damage: +80%")
		and bt.has("Damage: +40%\n(Stacks with ammo bonuses)") and ui.bonuses._grid.get_child_count() % 4 == 0,
		"bonuses in Factorio's words, the same things' bonuses in one cell, four to a row: %s" % [bt])
	m.handle({"t": "bonus", "l": [["character_running_speed_modifier", 0.2, []], ["character_build_distance_bonus", 2, []], ["maximum_following_robot_count", 5, ["defender-capsule"]],
		["character_trash_slot_count", 10, []], ["recipe_productivity:steel-plate", 0.2, ["steel-plate"]],
		["recipe_productivity:plastic-bar", 0.2, ["plastic-bar"]], ["recipe_productivity:rocket-fuel", 0.1, ["rocket-fuel"]]]})
	await get_tree().process_frame
	bt = _texts(ui.bonuses)
	var joined := "\n".join(PackedStringArray(bt))
	var bcells: Array = ui.bonuses.cells()
	var prod_cells: Array = bcells.filter(func(c: Dictionary) -> bool: return bool(c.get("recipes", false)))
	check(joined.contains("Walking speed: +20%") and joined.contains("Build distance: +2") and joined.contains("Follower robot count: +5")
		and joined.contains("Logistic trash slots: +10") and joined.contains("Productivity: +20%") and joined.contains("Productivity: +10%")
		and prod_cells.size() == 2 and int(prod_cells[0]["pct"]) == 20 and (prod_cells[0]["icons"] as Array).size() == 2,
		"walking speed, build distance, follower robots, trash slots and merged recipe productivity bonuses: %s" % [bt])
	ui.bonuses.search = "steel"
	ui.bonuses.rebuild()
	check(_texts(ui.bonuses).has("Productivity: +20%") and not _texts(ui.bonuses).has("Productivity: +10%"),
		"Bonuses search matches recipe names inside recipe productivity cells")
	ui.bonuses.search = ""
	m.handle({"t": "bonus", "l": []})
	await get_tree().process_frame
	check(_texts(ui.bonuses).has("No bonuses researched yet."), "an empty Bonuses window says so (gui-bonus.no-bonuses)")
	ui.open_global("bonuses")
	check(not ui.bonuses.is_open(), "its toggle closes it")
	ui.open_global("alerts")
	var ac = ui.alerts_config
	check(ac.is_open() and ac._table.get_child_count() == 5 * (1 + ac.TYPES.size()), "Alerts configuration: Icon, Name, Muted, Disabled, Latest for every alert type")
	(ac.find_child("SortName", true, false) as Button).pressed.emit()
	await get_tree().process_frame
	check(ac.sort_by == "Name" and ac.rows()[0][1][0] == "Asteroid collector blocked", "clicking Name sorts by name")
	ac.set_flag("Entity destroyed", "disabled", true)
	check(ui.alerts.hidden_kinds.has("destroyed"), "a disabled alert leaves the alert bar")
	ac.set_flag("Entity destroyed", "disabled", false)
	check(not ui.alerts.hidden_kinds.has("destroyed"), "and comes back")
	# /alerts <enable | disable | mute | unmute> <alert> (core locale alert-muted ... available-alerts) does what the boxes do.
	var con = ui.chat.console
	check(ac.KEYS.size() == ac.TYPES.size(), "/alerts: a game name for every alert type")
	check(await con.run("/alerts disable entity_destroyed") == "Alert type entity_destroyed has been disabled." and ui.alerts.hidden_kinds.has("destroyed"),
		"/alerts disable hides the alert like the Disabled box")
	check(await con.run("/alerts disable entity_destroyed") == "Alert type entity_destroyed is already disabled.", "/alerts: already disabled")
	check(await con.run("/alerts enable entity_destroyed") == "Alert type entity_destroyed has been enabled." and not ui.alerts.hidden_kinds.has("destroyed"), "/alerts enable")
	check(await con.run("/alerts enable entity_destroyed") == "Alert type entity_destroyed isn't disabled.", "/alerts: isn't disabled")
	check(await con.run("/alerts mute turret_out_of_ammo") == "Alert type turret_out_of_ammo has been muted." and ui.alerts.muted_kinds.has("no_ammo"), "/alerts mute")
	check(await con.run("/alerts mute turret_out_of_ammo") == "Alert type turret_out_of_ammo is already muted.", "/alerts: already muted")
	check(await con.run("/alerts unmute turret_out_of_ammo") == "Alert type turret_out_of_ammo has been unmuted." and not ui.alerts.muted_kinds.has("no_ammo"), "/alerts unmute")
	check(await con.run("/alerts unmute turret_out_of_ammo") == "Alert type turret_out_of_ammo isn't muted.", "/alerts: isn't muted")
	check((await con.run("/alerts mute nonsense")).begins_with("Available alerts: entity_destroyed,"), "/alerts with an unknown alert lists them")
	# The alert sound (Factorio's alert_destroyed beep): when something is destroyed; not when a turret runs out
	# of ammunition (owner), unless --alert-sounds=ammo, then once; not for what was there already, not for damage,
	# not when muted or disabled.
	var bar = ui.alerts
	# (Testing) The default, with no --alert-sounds switch: only destroyed sounds.
	if not ("--alert-sounds=ammo" in OS.get_cmdline_user_args()):
		check(Alerts.sound_kinds == ["destroyed"], "alert sound: by default only destroyed beeps, not no_ammo: %s" % [Alerts.sound_kinds])
	else:
		check(Alerts.sound_kinds.has("no_ammo"), "alert sound: --alert-sounds=ammo puts the ammunition beep back: %s" % [Alerts.sound_kinds])
	var beeps := [0]
	var was_beep: Callable = bar.alert_beep
	bar.alert_beep = func() -> void: beeps[0] += 1
	var had_alerts: Array = m.alerts.duplicate(true)
	bar._sound_primed = false
	bar._sounded = {}
	var al := func(rows: Array) -> void:
		bar._sound_msec = -100000  # (each update a second or more after the last)
		m.handle({"t": "al", "l": rows})
	var wall := [2560, 0, 1, "stone-wall", 0]
	var wall2 := [2816, 0, 1, "stone-wall", 0]
	var turret := [5120, 0, 1, "gun-turret", 71]
	al.call([["destroyed", 1, [wall]]])
	check(beeps[0] == 0, "alert sound: none for the alerts already there when the client joins: %d" % beeps[0])
	al.call([["destroyed", 1, [wall]], ["attack", 1, [[0, 0, 1, "stone-wall", 5]]]])
	check(beeps[0] == 0, "alert sound: none for something being damaged, nor for the same destroyed entity again: %d" % beeps[0])
	al.call([["destroyed", 3, [wall, wall2, [3072, 0, 1, "stone-wall", 0]]]])
	check(beeps[0] == 1, "alert sound: one beep when more is destroyed, however many at once: %d" % beeps[0])
	al.call([["destroyed", 3, [wall, wall2, [3072, 0, 1, "stone-wall", 0]]], ["no_ammo", 1, [turret]]])
	check(beeps[0] == 1, "alert sound: none when a turret runs out of ammunition (owner): %d" % beeps[0])
	al.call([["destroyed", 3, [wall, wall2, [3072, 0, 1, "stone-wall", 0]]]])
	var was_kinds: Array = Alerts.sound_kinds
	Alerts.sound_kinds = Alerts.SOUND_KINDS_AMMO
	al.call([["destroyed", 3, [wall, wall2, [3072, 0, 1, "stone-wall", 0]]], ["no_ammo", 1, [turret]]])
	al.call([["destroyed", 3, [wall, wall2, [3072, 0, 1, "stone-wall", 0]]], ["no_ammo", 1, [turret]]])
	check(beeps[0] == 2, "alert sound: --alert-sounds=ammo beeps once when a turret runs out of ammunition, not again while it stays empty: %d" % beeps[0])
	ac.set_flag("Turret out of ammunition", "muted", true)
	al.call([["no_ammo", 2, [turret, [7680, 0, 1, "gun-turret", 72]]]])
	check(bar.muted_kinds == ["no_ammo"] and beeps[0] == 2, "alert sound: a kind muted in the Alerts configuration makes none: %s %d" % [bar.muted_kinds, beeps[0]])
	ac.set_flag("Turret out of ammunition", "muted", false)
	Alerts.sound_kinds = was_kinds
	ac.set_flag("Entity destroyed", "disabled", true)
	al.call([["destroyed", 1, [[9000, 0, 1, "stone-wall", 0]]]])
	ac.set_flag("Entity destroyed", "disabled", false)
	check(beeps[0] == 2, "alert sound: nor one that is disabled: %d" % beeps[0])
	Alerts.sounds_on = false
	al.call([["destroyed", 1, [[9500, 0, 1, "stone-wall", 0]]]])
	Alerts.sounds_on = true
	var silent: int = beeps[0]
	al.call([["destroyed", 1, [[9900, 0, 1, "stone-wall", 0]]]])
	check(silent == 2 and beeps[0] == 3, "alert sound: --alert-sounds=off is silent as before; on, the next destroyed entity beeps: %d %d" % [silent, beeps[0]])
	check(ac.TYPES.any(func(t: Array) -> bool: return t[0] == "Pipeline overextended" and t[2] == "pipeline"),
		"Alerts configuration: Pipeline overextended is the bar's pipeline alert (its Disabled and Latest work)")
	# M7: right click on an alert button mutes that kind. A Zenith extra, off by default: `--alert-rmb-mute=on`.
	var said_m7: Array = []
	var on_m7_say := func(txt: String) -> void: said_m7.append(txt)
	bar.say.connect(on_m7_say)
	al.call([["destroyed", 1, [[10100, 0, 1, "stone-wall", 0]]]])
	await get_tree().process_frame
	var d_btn: Alerts.AlertButton = bar._buttons.get("destroyed")
	var rmb_mute := InputEventMouseButton.new()
	rmb_mute.button_index = MOUSE_BUTTON_RIGHT
	rmb_mute.pressed = true
	var was_rmb: bool = Alerts.rmb_mute_on
	# Default (no switch): nothing changes.
	var muted_start: Array = ac.muted().duplicate()
	Alerts.rmb_mute_on = false
	bar.refresh_muted()
	d_btn.gui_input.emit(rmb_mute)
	var tip_off: Array = bar.tooltip_lines("destroyed")
	check(not bar.muted_kinds.has("destroyed") and not ac.muted().has("Entity destroyed") and not d_btn.muted and said_m7.is_empty()
		and not tip_off.any(func(l: Array) -> bool: return str(l[0]).begins_with("Right-click:") or str(l[0]).begins_with("Muted")),
		"M7: default (off): right-click does nothing, no Right-click/Muted lines, no mark, no message: %s" % [tip_off])
	Alerts.rmb_mute_on = true
	bar.refresh_muted()
	d_btn.gui_input.emit(rmb_mute)
	check(bar.muted_kinds.has("destroyed") and ac.muted().has("Entity destroyed")
		and d_btn.visible and d_btn.muted and said_m7 == ["Muted: Entity destroyed"],
		"M7: --alert-rmb-mute=on: right-click on destroyed mutes it once, keeps the button visible/marked, saves it & says: %s %s" % [bar.muted_kinds, said_m7])
	check(ac.muted().count("Entity destroyed") == 1 and bar.muted_kinds.count("destroyed") == 1, "M7: one path, no double toggle")
	var tip_muted: Array = bar.tooltip_lines("destroyed")
	check(tip_muted.any(func(l: Array) -> bool: return str(l[0]) == "Muted (alert sound off)")
		and tip_muted.any(func(l: Array) -> bool: return str(l[0]) == "Right-click: unmute"),
		"M7: muted alert tooltip shows muted state & unmute hint: %s" % [tip_muted])
	var before_muted_beep: int = beeps[0]
	al.call([["destroyed", 2, [[10100, 0, 1, "stone-wall", 0], [10200, 0, 1, "stone-wall", 0]]]])
	check(beeps[0] == before_muted_beep, "M7: alert muted by right-click makes no beep: %d vs %d" % [beeps[0], before_muted_beep])
	said_m7.clear()
	d_btn.gui_input.emit(rmb_mute)
	check(not bar.muted_kinds.has("destroyed") and not ac.muted().has("Entity destroyed")
		and not d_btn.muted and said_m7 == ["Unmuted: Entity destroyed"],
		"M7: second right-click unmutes alert and syncs AlertsConfig: %s %s" % [bar.muted_kinds, said_m7])
	var tip_unmuted: Array = bar.tooltip_lines("destroyed")
	check(tip_unmuted.any(func(l: Array) -> bool: return str(l[0]) == "Right-click: mute"),
		"M7: unmuted alert tooltip shows Right-click: mute: %s" % [tip_unmuted])
	# Every muteable kind has a TYPES row and a KINDS entry; a KINDS kind without a row is refused, nothing saved.
	var type_kinds: Array = ac.muteable_kinds()
	var rows_ok := true
	for tk in type_kinds:
		rows_ok = rows_ok and Alerts.KINDS.has(tk)
	check(rows_ok and bar.muteable_kinds == type_kinds, "M7: every muteable kind is an alert bar kind: %s" % [type_kinds])
	var refused_ok := true
	for kk in Alerts.KINDS.keys():
		var has_row: bool = type_kinds.has(kk)
		var before_muted: Array = ac.muted().duplicate()
		said_m7.clear()
		var did: bool = bar.toggle_mute(str(kk))
		refused_ok = refused_ok and did == has_row and (has_row or (ac.muted() == before_muted and said_m7.is_empty() and not bar.muted_kinds.has(kk)))
		if did:
			bar.toggle_mute(str(kk))  # back
	check(refused_ok and ac.muted() == muted_start, "M7: each KINDS key either has a TYPES row (muted and saved) or is refused unsaved: %s" % [ac.muted()])
	Alerts.rmb_mute_on = was_rmb
	bar.refresh_muted()
	bar.say.disconnect(on_m7_say)
	# Programmable speakers' alerts (`custom`): a button for each icon and message, on the maps only with "Show icon on map".
	var spk_a := [2560, 0, 1, "programmable-speaker", 81, "Out of coal", ["item", "coal"], 1]
	var spk_b := [2816, 0, 1, "programmable-speaker", 82, "Out of coal", ["item", "coal"], 0]
	var spk_c := [3072, 0, 2, "programmable-speaker", 83, "50% | full", "", 1]
	var spk_d := [3328, 0, 1, "programmable-speaker", 84, "Out of coal", ["item", "coal", "rare"], 1]
	al.call([["no_ammo", 1, [turret]], ["custom", 6, [spk_a, spk_b, spk_c, spk_d]]])
	var coal: Alerts.AlertButton = bar._buttons.get("custom|coal||Out of coal")
	var full_note: Alerts.AlertButton = bar._buttons.get("custom|||50% | full")
	check(coal != null and coal.visible and coal.count == 2 and coal.picture == Kit.item_icon("coal") and full_note != null and full_note.count == 1
		and bar._buttons.has("custom|coal|rare|Out of coal"),
		"speakers' alerts: one button for the two alike with their icon, one for each other, by quality too: %s" % [bar._buttons.keys()])
	check(str(bar.tooltip_lines("custom|||50% | full")[0][0]) == "50% | full", "its tooltip says its message: %s" % [bar.tooltip_lines("custom|||50% | full")])
	check(bar.unlisted() == 2, "those past the 40 listed are counted: %d" % bar.unlisted())
	check(bar.map_marks().filter(func(d: Dictionary) -> bool: return str(d["kind"]).begins_with("custom")).size() == 3, "only those with Show icon on map are on the maps")
	# A click opens Factorio 2.0's Alert overview (FFF-400's picture): over the bar, by planet, a line for each group with its
	# sentence, its pin on the left. It asks the bridge, whose lines hold every kind on every surface.
	var over = ui.alert_overview
	sent()
	coal.pressed.emit()
	await get_tree().process_frame
	check(over.is_open() and _texts(over).has("Alert overview"), "a click on an alert opens the Alert overview: %s" % [_texts(over)])
	check(sent().any(func(c: Dictionary) -> bool: return c.get("t") == "alov"), "which asks the bridge for its lines")
	check(over.by_surface().map(func(x: Array) -> int: return (x[1] as Array).size()).reduce(func(p: int, q: int) -> int: return p + q) == 4,
		"until it answers, or beside an older one, the bar's own alerts: %s" % [over.by_surface()])
	check(absf(over.get_global_rect().end.y - bar.global_position.y) < 2.0 or over.position.y == 0.0, "the window stands on the alert bar: %s %s" % [over.get_global_rect(), bar.global_position])
	var had_surfaces: Array = m.map_surfaces.duplicate(true)
	m.handle({"t": "surfs", "l": [[1, "nauvis", "nauvis", "", 0], [2, "fulgora", "fulgora", "", 0]]})
	m.handle({"t": "alov", "m": 7, "l": [["no_material", 1, 12, 0, 0, 0, [["stone-wall", 12]]], ["no_material", 2, 101, 90000, 0, 0, [["stone-wall", 101]]],
		["no_material", 2, 144, 2560, 5120, 0, [["stone-wall", 100], ["gate", 44]]], ["no_ammo", 2, 1, 0, 0, 71, [["gun-turret", 1]]],
		["custom", 2, 1, 2560, 0, 81, [["programmable-speaker", 1]], "Out of coal", ["item", "coal"]], ["output_full", 2, 9, 0, 0, 0, []]]})
	await get_tree().process_frame
	var on_fulgora: Array = over.by_surface().filter(func(x: Array) -> bool: return int(x[0]) == 2)
	var fulgora: Array = on_fulgora[0][1].map(func(x: Dictionary) -> String: return Alerts.sentence_of(str(x["kind"]), int(x["count"])))
	check(fulgora == ["1 turret just ran out of ammunition.", "Out of coal", "144 entities are missing the material for construction.",
		"101 entities are missing the material for construction."], "a planet's groups with Factorio's sentences, the biggest first, no kind the bar hasn't: %s" % [fulgora])
	check(_texts(over).has("and 7 more"), "and how many are in no line: %s" % [_texts(over)])
	var alert_lines: Array = over.find_children("Alert", "Button", true, false).filter(func(b: Node) -> bool: return not b.is_queued_for_deletion())
	var alert_line: Button = alert_lines.filter(func(b: Button) -> bool: return b.text.begins_with("144 "))[0]
	check(alert_line.get_meta("what") == [["%s × 100" % Kit.entity_name("stone-wall"), "stone-wall"], ["%s × 44" % Kit.entity_name("gate"), "gate"]],
		"pointed at, what the group is made of: %s" % [alert_line.get_meta("what")])
	check(alert_line.get_index() == 1 and alert_line.get_parent().get_child(0).name == "Pin", "the pin stands left of the line")
	var pins_were: int = over.pins.list.size()
	(alert_line.get_parent().get_node("Pin") as Button).pressed.emit()
	var pinned: Dictionary = over.pins.place_near(Vector2(10, 20), 2)
	check(over.pins.list.size() == pins_were + 1 and not pinned.is_empty(), "it pins the group's place on that planet")
	over.pins.remove(int(pinned["i"]))
	var went_to: Array = []
	var on_look := func(at: Vector2) -> void: went_to.append(at)
	bar.show_at.disconnect(ui.remote_view)
	bar.show_at.connect(on_look)
	bar.look_at_entry({"position": Vector2(10, 0), "si": 0})
	check(went_to == [Vector2(10, 0)], "a click on a line looks at its place: %s" % [went_to])
	al.call([["no_ammo", 1, [turret]]])
	await get_tree().process_frame
	check(not bar._buttons.has("custom|coal||Out of coal"), "gone again with the alert")
	m.alert_lines_msec = 0
	m.handle({"t": "surfs", "l": had_surfaces.map(func(s: Dictionary) -> Array: return [s["si"], s["name"], s["planet"], s["platform"], s["pf"]])})
	# The groups the client makes itself follow the bridge's rule: chunks that touch are one, a chunk between parts them.
	var spots: Array = [Vector2(1, 1), Vector2(33, 1), Vector2(65, 33), Vector2(130, 1)]
	var made: Array = over.groups_of(spots.map(func(p: Vector2) -> Array: return ["attack", {"position": p, "si": 0, "name": "gate", "unit": 5}]), 1)
	check(made.map(func(g: Dictionary) -> Array: return [g["count"], g["si"], g["unit"]]) == [[3, 1, 0], [1, 1, 5]], "groups: %s" % [made])
	over.open(false)
	ac.set_flag("Custom alert", "disabled", true)
	al.call([["custom", 1, [spk_a]]])
	check(not bar._buttons.has("custom|coal||Out of coal"), "Custom alert disabled in the configuration: no button")
	ac.set_flag("Custom alert", "disabled", false)
	Alerts.overview_on = false
	al.call([["no_ammo", 1, [turret]]])
	var on_look_far := func(at: Vector2, si: int) -> void: went_to.append([at, si])
	bar.show_on_surface.connect(on_look_far)
	went_to.clear()
	(bar._buttons["no_ammo"] as Button).pressed.emit()
	check(went_to.size() == 1 and not over.is_open(), "--alert-click=old: a click looks at the place, no window")
	Alerts.overview_on = true
	bar.show_on_surface.disconnect(on_look_far)
	bar.show_at.disconnect(on_look)
	bar.show_at.connect(ui.remote_view)
	bar.alert_beep = was_beep
	m.alerts = had_alerts
	m.alerts_changed.emit()
	ac.open(false)
	ui.open_global("achievements")
	check(ui.achievements.is_open() and str(ui.achievements._earned.text).begins_with("Earned 0 of"), "Achievements: the progress line (modded: none earned)")
	ui.achievements.open(false)
	sent()
	ui.open_global("permissions")
	check(sent_one("perms").get("t") == "perms", "the Permissions window asks for the groups")
	m.handle({"t": "perms", "me": "", "l": [["Default", ["Alice", "Bob"]], ["Admin", ["Carol"]]]})
	await get_tree().process_frame
	var pw = ui.permissions
	check(pw.selected == "Default" and (pw.find_child("Row_Default", true, false) as Button).theme_type_variation == "FListItemSelected"
		and pw._members.get_child_count() == 2, "the first group is selected, its players listed")
	(pw.find_child("Row_Admin", true, false) as Button).pressed.emit()
	await get_tree().process_frame
	check(pw.selected == "Admin" and _texts(pw._members) == ["Carol"], "clicking a group shows its players")
	key(KEY_ESCAPE)
	await get_tree().process_frame
	check(not pw.is_open(), "Esc closes the permissions window")

	# --- rich text and the chat ----------------------------------------------------------------------
	check(RichText.plain("[item=iron-plate] for [color=1,0,0]Alice[/color] at [gps=10,-5]") == "[Iron plate] for Alice at [10, -5]",
		"rich text without its tags: %s" % RichText.plain("[item=iron-plate] for [color=1,0,0]Alice[/color] at [gps=10,-5]"))
	var plat_label := RichText.label("[planet=vulcanus] smelter")
	check(RichText.parse("[planet=vulcanus] smelter")[0]["t"] == "icon" and plat_label.get_parsed_text().contains("smelter"),
		"a platform name with [planet=vulcanus] is drawn with the planet's icon (the platform panel's rows)")
	plat_label.free()
	var toks: Array = RichText.parse("[font=default-bold]A[/font][color=red]B[/color][train=5][unknown=x]")
	check(toks.size() == 4 and toks[0]["font"] == "bold" and toks[1]["color"] == RichText.COLORS["red"] and toks[2]["t"] == "train"
		and toks[3]["s"] == "[unknown=x]", "fonts, colours, trains; unknown tags stay as written: %s" % [toks])
	var pings: int = m.live_pings().size()
	m.handle({"t": "chat", "from": "Alice", "c": [1, 0.5, 0], "text": "Iron at [gps=10,-5,nauvis] [item=iron-plate] [color=red]now[/color]"})
	await get_tree().process_frame
	var line: RichTextLabel = ui.chat._lines.get_child(ui.chat._lines.get_child_count() - 1)
	check(line.get_parsed_text().begins_with("Alice: Iron at ") and line.get_parsed_text().contains("[10, -5]") and m.live_pings().size() == pings + 1,
		"a chat line in rich text: the name, icons, colours, the gps link; it pings the map: %s" % line.get_parsed_text())
	var gps_seen: Array = []
	var catch_gps := func(at: Vector2, _s: String, clicked: bool) -> void: gps_seen.append([at, clicked])
	ui.chat.gps.connect(catch_gps)
	line.meta_clicked.emit("gps:10,-5,nauvis")
	ui.chat.gps.disconnect(catch_gps)
	check(gps_seen == [[Vector2(10, -5), true]], "clicking a gps link looks there")

	# The line's icon button: the picked icon's tag goes in at the caret, the text and the open chat stay.
	ui.chat.open()
	await get_tree().process_frame
	await get_tree().process_frame
	var chat_icon := ui.chat.find_child("ChatIconButton", true, false) as Button
	check(chat_icon != null and chat_icon.get_parent() == ui.chat._input, "the chat line has the icon button in it")
	var room: Texture2D = ui.chat._input.right_icon
	check(room != null and room.get_width() == Kit.px(24) and room.get_image().is_invisible(), "text stays off the button, with nothing drawn for it")
	if chat_icon != null:
		ui.chat._input.text = "ab"
		ui.chat._input.caret_column = 1
		chat_icon.pressed.emit()
		await get_tree().process_frame
		await get_tree().process_frame
		check(ui.picker.is_open() and ui.picker._kinds == ["item", "fluid", "virtual"] and ui.chat.is_open(), "it opens the chooser over the open chat")
		var chosen: Callable = ui.picker._callback  # as a slot's click does it
		ui.picker.close()
		chosen.call("item", "iron-plate")
		await get_tree().process_frame
		check(ui.chat._input.text == "a[item=iron-plate]b" and ui.chat._input.has_focus() and ui.chat.is_open(),
			"the pick goes in at the caret and the line has the keyboard again: %s" % ui.chat._input.text)
		chat_icon.pressed.emit()
		await get_tree().process_frame
		await get_tree().process_frame
		ui.picker._search.release_focus()  # Enter in the search
		check(ui.typing(), "with the search left the keys are still not the game's while a text waits for the icon")
		var closed: bool = ui.escape()
		await get_tree().process_frame
		check(closed and not ui.picker.is_open() and ui.chat.is_open() and ui.chat._input.has_focus() and ui.chat._input.text == "a[item=iron-plate]b",
			"Esc closes the chooser first and gives the line the keyboard back")
	ui.chat.close()
	# The other listed boxes, the switch, and no half tag in a full box.
	var Logic := preload("res://scripts/ui/factorio/logic_kit.gd")
	check(ui.map_view.dialog.text_field.has_node("MapTagIconButton"), "a map tag's name has it")
	check(ui.planners.bp_window._sub["edit"].has_node("BlueprintNameIconButton") and ui.planners.bp_window._description.has_node("BlueprintDescriptionIconButton"),
		"a blueprint's name and description have it")
	var small := LineEdit.new()
	small.max_length = 10
	small.text = "Copper"
	add_child(small)
	Logic.icon_textbox(small, ui, "map_tag")
	small.get_node("MapTagIconButton").get_meta("put").call("item", "iron-plate")
	check(small.text == "Copper", "a tag that doesn't fit isn't cut off: %s" % small.text)
	small.free()
	Logic.rich_text_button = false
	var bare := LineEdit.new()
	Logic.icon_textbox(bare, ui, "chat")
	check(bare.get_child_count() == 0, "--rich-text-button=off: no icon button")
	bare.free()
	Logic.rich_text_button = true
	m.players.append({"name": "Armoured", "armor": "power-armor"})
	check(RichText.icon("armor", "Armoured") == Kit.item_icon("power-armor") and RichText.icon("armor", "Nobody") == null,
		"[armor=player]: the armour that player wears")
	m.players.pop_back()

	# --- the technology screen's details -------------------------------------------------------------
	m.handle({"t": "techs", "part": 1, "parts": 1, "l": [
		["automation", "a", [], [["automation-science-pack", 1]], 10, 10, 2, "", [["unlock-recipe", "assembling-machine-1", 0]], 1, 1, [], 0, ""],
		["steam-power", "a", [], [], 1, 0, 1, "craft-item", [["unlock-recipe", "boiler", 0]], 1, 1, ["craft-item", "iron-plate", 50], 0, ""],
		["mining-productivity-3", "b", ["automation"], [["automation-science-pack", 1]], 1000, 60, 1, "", [["mining-drill-productivity-bonus", "", 0.1]],
			7, -1, [], 250, "1000*(L - 2)"],
		["automation-2", "c", ["automation"], [["automation-science-pack", 1]], 40, 10, 1, "", [], 1, 1, [], 0, ""],
		["automation-3", "d", ["automation-2"], [["automation-science-pack", 1]], 60, 10, 0, "", [], 1, 1, [], 0, ""],
		["logistics-2", "e", ["automation-3"], [["automation-science-pack", 1]], 80, 10, 0, "", [], 1, 1, [], 0, ""],
		["logistics-3", "f", ["logistics-2"], [["automation-science-pack", 1]], 100, 10, 0, "", [], 1, 1, [], 0, ""],
		["rocket-silo", "g", ["logistics-3"], [["automation-science-pack", 1]], 120, 10, 0, "", [], 1, 1, [], 0, ""]]})
	ui.open_research(true)
	ui.research.select("mining-productivity-3")
	await get_tree().process_frame
	await get_tree().process_frame
	var rt := _texts(ui.research)
	# Effects in Factorio's own words come from its locale files; without an install (CI's runners) the plain
	# fallback is drawn ("Mining drill productivity bonus: +10%"), checked instead.
	var Locale := preload("res://scripts/world/locale_names.gd")
	Locale._load()
	var have_locale := Locale._lookup("modifier-description", "laboratory-speed") != ""
	var mining_fx := "Mining productivity: +10%" if have_locale else "Mining drill productivity bonus: +10%"
	check(rt.has("Mining productivity 7 (Available)") and rt.has("Infinite technology: each level costs more") and rt.has("Units: 1000*(L - 2) (L: the level)")
		and rt.has("25% researched before it was stopped") and rt.any(func(t) -> bool: return str(t) == mining_fx),
		"an infinite technology by its level, its formula, kept progress and bonus: %s" % [rt.filter(func(t) -> bool: return str(t) != "").slice(0, 30)])
	var fx := func(e: Array) -> String: return str(load("res://scripts/ui/factorio/info_text.gd").effect_line(e)[0])
	if not have_locale:
		check(fx.call(["ammo-damage", "bullet", 0.1]) == "Ammo damage (Bullet): +10%" and fx.call(["laboratory-speed", "", 0.2]) == "Laboratory speed: +20%",
			"technology effects without Factorio's locale: the effect's own words, rates in percent: %s" % [[fx.call(["ammo-damage", "bullet", 0.1]), fx.call(["laboratory-speed", "", 0.2])]])
		print("skip technology effects in Factorio's [modifier-description] words: no Factorio install (its locale)")
	else:
		check(fx.call(["ammo-damage", "bullet", 0.1]) == "Bullet damage: +10%" and fx.call(["turret-attack", "gun-turret", 0.25]) == "Gun turret damage: +25%"
			and fx.call(["gun-speed", "cannon-shell", 0.2]) == "Cannon shell shooting speed: +20%" and fx.call(["laboratory-speed", "", 0.2]) == "Lab research speed: +20%"
			and fx.call(["bulk-inserter-capacity-bonus", "", 1.0]) == "Bulk inserter capacity: +1" and fx.call(["maximum-following-robots-count", "", 5.0]) == "Maximum following robots: +5"
			and fx.call(["unlock-circuit-network", "", 0.0]) == "Unlocks circuit network." and fx.call(["worker-robot-storage", "", 1.0]) == "Worker robot capacity: +1",
			"technology effects in Factorio's [modifier-description] words: counts plain, rates in percent: %s" % [[fx.call(["ammo-damage", "bullet", 0.1]), fx.call(["turret-attack", "gun-turret", 0.25]), fx.call(["unlock-circuit-network", "", 0.0]), fx.call(["laboratory-speed", "", 0.2])]])
	ui.research.select("steam-power")
	await get_tree().process_frame
	await get_tree().process_frame
	rt = _texts(ui.research)
	check(rt.has("Craft 50 × Iron plate") and rt.has("Effects"), "a trigger technology's task and what it unlocks")
	ui.research.select("automation")
	await get_tree().process_frame
	await get_tree().process_frame
	check(ui.research._tree_slots.has("mining-productivity-3") and ui.research._tree_slots["mining-productivity-3"].position.y > ui.research._tree_slots["automation"].position.y
		and ui.research._tree_slots["automation"].size.x > ui.research._tree_slots["mining-productivity-3"].size.x,
		"the tree centres on the selected technology, drawn large, with what needs it below")
	check(ui.research._tree_slots.has("automation-2") and ui.research._tree_slots.has("automation-3")
		and ui.research._tree_slots.has("logistics-2") and ui.research._tree_slots.has("logistics-3")
		and not ui.research._tree_slots.has("rocket-silo")
		and ui.research._tree_slots["automation-3"].position.y > ui.research._tree_slots["automation-2"].position.y
		and ui.research._tree_slots["logistics-3"].position.y > ui.research._tree_slots["logistics-2"].position.y,
		"the technology tree shows four rows of successors below the selected technology: %s" % [ui.research._tree_slots.keys()])
	ui.research.tree_rows_old = true
	ui.research._tree_key = ""
	ui.research.refresh()
	check(ui.research._tree_slots.has("automation-2") and not ui.research._tree_slots.has("automation-3"),
		"--research-tree-rows=old shows only direct successors below")
	ui.research.tree_rows_old = false
	ui.research._tree_key = ""
	ui.research.refresh()
	ui.research.go_back()
	check(ui.research.selected == "steam-power", "back goes to the technology selected before")
	ui.research.go_forward()
	check(ui.research.selected == "automation", "and forward again")
	ui.research._search.text = "boiler"
	ui.research._refresh_tree()
	check(ui.research._slots["steam-power"].modulate.a == 1.0 and ui.research._slots["automation"].modulate.a < 1.0,
		"the technology search finds what unlocks a recipe; the rest dims")
	ui.research._search.text = ""
	ui.close_all()


func _collect(node: Node, out: Array) -> void:
	for c in node.get_children():
		if c.get("thing") != null and c is Button:
			out.append(c)
		_collect(c, out)


func _find_slot_item(node: Node, item: String) -> Control:
	for c in node.get_children():
		if c is Button and c.get("item") == item and (c as Control).is_visible_in_tree():
			return c
		var found := _find_slot_item(c, item)
		if found != null:
			return found
	return null


## Mods' windows (mgui, mod_gui.gd): built from the tree, placed, a click says to use Factorio,
## gone when the bridge no longer lists them.


## Stands in for Zenith's item picker: choose() says what was asked and picks at once.
class PickerStub extends Node:
	var opened: Callable

	func choose(kinds: Array, callback: Callable, _title := "") -> void:
		opened.call(kinds, callback)


func _mod_windows(hud: Hud) -> void:
	var mg = hud.ui.mod_gui
	# Off by default (owner: not usable yet): a mod's window isn't drawn.
	Settings.reset_value("interface", "mod_windows")
	mg.handle({"t": "mgui", "ids": [3], "l": [{"i": 3, "r": "screen", "at": [10, 10], "e": {"t": "frame", "a": [{"t": "label", "c": "Off"}]}}]})
	check(mg.count() == 0, "mod windows: off by default, a mod's window isn't drawn")
	Settings.set_value("interface", "mod_windows", true)
	var said := []
	var keep: Callable = mg.message
	mg.message = func(t: String) -> void: said.append(t)
	mg.handle({"t": "mgui", "ids": [5, 6], "l": [
		{"i": 5, "r": "screen", "at": [100, 50], "e": {"t": "frame", "c": ["", "Mod ", "info"], "d": "vertical", "a": [
			{"t": "label", "c": "Hello from a mod"},
			{"t": "table", "cc": 2, "a": [{"t": "sprite-button", "sp": "item/iron-plate", "nu": 3}, {"t": "button", "c": "Go"}]}]}},
		{"i": 6, "r": "top", "e": {"t": "sprite-button", "sp": "informatron", "c": "I"}}]})
	await get_tree().process_frame
	check(mg.count() == 2, "mod windows: a screen window and a top button are built (%d)" % mg.count())
	var window: Control = mg._windows[5]["node"]
	var texts := _texts(window)
	check(texts.has("Mod info") and texts.has("Hello from a mod") and texts.has("Go"),
		"mod windows: the frame's localised caption, its label and button are drawn: %s" % [texts])
	check(window.position.is_equal_approx(Vector2(100, 50) * Kit.scale_for(mg.get_viewport_rect().size.y)),
		"mod windows: a screen window sits where the mod put it (%s)" % window.position)
	var go: Button = window.find_children("*", "Button", true, false).filter(func(b): return b.text == "Go")[0]
	go.pressed.emit()
	check(said.size() == 1 and said[0].contains("Ctrl+F9"), "mod windows: pressing a mod's button says to use it in Factorio: %s" % [said])
	# With Factorio's window size and UI scale (`ds`), a button maps to Factorio's pixels: the
	# window where the mod put it at Factorio's scale, the button just inside its corner.
	mg.handle({"t": "mgui", "ids": [5, 6], "l": [], "ds": [1920, 1080, 1.5]})
	var zs := Kit.scale_for(mg.get_viewport_rect().size.y)
	var r := go.get_global_rect()
	var aim := r.position + Vector2(minf(r.size.x * 0.5, 10.0 * zs), minf(r.size.y * 0.5, 10.0 * zs))
	var want := Vector2(100, 50) * 1.5 + (aim - window.global_position) * (1.5 / zs)
	check(mg.factorio_point(go).is_equal_approx(want) and mg.display == [1920.0, 1080.0, 1.5],
		"mod windows: a button's place in Factorio's window (%s, want %s)" % [mg.factorio_point(go), want])
	mg.handle({"t": "mgui", "ids": [5, 6, 7], "l": [{"i": 7, "r": "screen", "at": [300, 50], "e": {"t": "frame", "a": [{"t": "slider", "v": 3, "mn": 1, "mx": 10}]}}]})
	await get_tree().process_frame
	var slider := (mg._windows[7]["node"] as Control).find_children("*", "HSlider", true, false)[0] as HSlider
	check(slider.min_value == 1.0 and slider.max_value == 10.0 and slider.value == 3.0, "mod windows: a slider shows its value in its range (%s in %s..%s)" % [slider.value, slider.min_value, slider.max_value])
	# A mod's textfield is typed in here: each change goes to the bridge (`mset`, on_gui_text_changed there), and the
	# bridge's next reading of the window, a letter behind a fast typist, doesn't undo what was typed or take the focus.
	mg.handle({"t": "mgui", "ids": [5, 6, 7, 11], "l": [{"i": 11, "r": "screen", "at": [300, 300], "e": {"t": "frame", "ix": 11, "a": [
		{"t": "textfield", "ix": 12, "n": "field", "tx": "ab"}, {"t": "textfield", "ix": 13, "n": "locked", "tx": "x", "en": false}, {"t": "textfield", "tx": "no index"}]}}]})
	await get_tree().process_frame
	var tf := mg._windows[11]["node"].find_children("field", "LineEdit", true, false)[0] as LineEdit
	var locked := mg._windows[11]["node"].find_children("locked", "LineEdit", true, false)[0] as LineEdit
	check(tf.editable and not locked.editable and tf.text == "ab", "mod windows: a textfield with an index can be typed in, a disabled one can't")
	mg.sets_sent.clear()
	tf.text = "abc"
	tf.text_changed.emit("abc")
	check(mg.sets_sent == [[12, "abc"]], "mod windows: typing in a mod's textfield is sent to the bridge: %s" % [mg.sets_sent])
	tf.text = "abcd"
	tf.text_changed.emit("abcd")
	tf.grab_focus()
	tf.caret_column = 4
	var focus_ok := tf.has_focus()
	var seen := tf.is_visible_in_tree()
	# the bridge read it when it had heard "abc" only
	mg.handle({"t": "mgui", "ids": [5, 6, 7, 11], "l": [{"i": 11, "r": "screen", "at": [300, 300], "e": {"t": "frame", "ix": 11, "a": [
		{"t": "textfield", "ix": 12, "n": "field", "tx": "abc"}]}}]})
	await get_tree().process_frame
	var tf2 := mg._windows[11]["node"].find_children("field", "LineEdit", true, false)[0] as LineEdit
	check(tf2 != tf and tf2.text == "abcd" and tf2.has_focus() and tf2.caret_column == 4,
		"mod windows: the bridge's reading of what it had heard keeps the typed text, the focus and the caret (%s, focus %s, before %s, visible %s)" % [tf2.text, tf2.has_focus(), focus_ok, seen])
	mg.handle({"t": "mgui", "ids": [5, 6, 7, 11], "l": [{"i": 11, "r": "screen", "at": [300, 300], "e": {"t": "frame", "ix": 11, "a": [
		{"t": "textfield", "ix": 12, "n": "field", "tx": ""}]}}]})
	await get_tree().process_frame
	var tf3 := mg._windows[11]["node"].find_children("field", "LineEdit", true, false)[0] as LineEdit
	check(tf3.text == "", "mod windows: a text the mod set (not one heard from here) replaces what was typed (%s)" % [tf3.text])
	# Checkbox, radio button, drop-down, list-box and slider: each change goes to the bridge as the value Factorio's event carries.
	mg.handle({"t": "mgui", "ids": [5, 6, 7, 14], "l": [{"i": 14, "r": "screen", "at": [500, 300], "e": {"t": "frame", "ix": 14, "a": [
		{"t": "checkbox", "ix": 15, "n": "box", "c": "Tick", "s": true}, {"t": "radiobutton", "ix": 16, "n": "radio", "s": false},
		{"t": "drop-down", "ix": 17, "n": "drop", "it": ["a", "b", "c"], "si": 2}, {"t": "list-box", "ix": 18, "n": "list", "it": ["x", "y"], "si": 1},
		{"t": "slider", "ix": 19, "n": "slide", "v": 2, "mn": 0, "mx": 10, "stp": 1}, {"t": "checkbox", "n": "plain", "s": false}]}}]})
	await get_tree().process_frame
	var w14: Control = mg._windows[14]["node"]
	var box := w14.find_children("box", "CheckBox", true, false)[0] as CheckBox
	var radio := w14.find_children("radio", "CheckBox", true, false)[0] as CheckBox
	var drop := w14.find_children("drop", "OptionButton", true, false)[0] as OptionButton
	var rows := w14.find_children("list", "ItemList", true, false)[0] as ItemList
	var slide := w14.find_children("slide", "HSlider", true, false)[0] as HSlider
	check(box.button_pressed and drop.selected == 1 and drop.item_count == 3 and rows.is_selected(0) and slide.value == 2.0 and slide.editable and slide.step == 1.0,
		"mod windows: checkbox, drop-down, list-box and slider show the mod's values")
	mg.sets_sent.clear()
	box.button_pressed = false
	radio.button_pressed = true
	radio.button_pressed = false
	check(mg.sets_sent == [[15, false], [16, true]] and radio.button_pressed, "mod windows: a checkbox and a radio button send their state, a radio button is never switched off: %s" % [mg.sets_sent])
	mg.sets_sent.clear()
	drop.select(2)
	drop.item_selected.emit(2)
	rows.select(1)
	rows.item_selected.emit(1)
	slide.value = 7
	check(mg.sets_sent == [[17, 3], [18, 2], [19, 7.0]], "mod windows: a drop-down and a list-box send the 1-based index, a slider its value: %s" % [mg.sets_sent])
	mg.handle({"t": "mgui", "ids": [5, 6, 7, 14, 21], "l": [{"i": 21, "r": "screen", "at": [600, 300], "e": {"t": "frame", "ix": 21, "a": [
		{"t": "switch", "ix": 22, "n": "sw", "s": "left", "lc": "Off", "rc": "On"}, {"t": "choose-elem-button", "ix": 23, "n": "pick", "et": "signal", "ev": "signal-A", "evt": "virtual"}]}}]})
	await get_tree().process_frame
	var sw_buttons := (mg._windows[21]["node"].find_children("sw", "HBoxContainer", true, false)[0] as Control).get_children()
	mg.sets_sent.clear()
	(sw_buttons[1] as Button).pressed.emit()
	check(sw_buttons.size() == 2 and (sw_buttons[0] as Button).button_pressed and mg.sets_sent == [[22, "right"]],
		"mod windows: a switch's side is clicked to set it: %s" % [mg.sets_sent])
	# A choose-elem-button opens Zenith's picker; the pick goes to the bridge (a signal as {type, name}).
	var picked_kinds := []
	var fake_picker := AnswerPicker.new()
	fake_picker.opened = func(kinds: Array, cb: Callable) -> void:
		picked_kinds.append(kinds)
		cb.call("virtual", "signal-B")
	mg.picker = fake_picker
	var pick_button := mg._windows[21]["node"].find_children("pick", "Button", true, false)[0] as Button
	mg.sets_sent.clear()
	pick_button.pressed.emit()
	fake_picker.free()
	mg.picker = null
	check(picked_kinds == [SignalKit.kinds("mod_button")] and mg.sets_sent == [[23, {"type": "virtual", "name": "signal-B"}]],
		"mod windows: a choose-elem-button opens the picker for a signal's kinds: %s %s" % [picked_kinds, mg.sets_sent])
	# A minimap, a camera and an entity preview: a picture of the size the mod gave each, what the mod put on it over it,
	# and the same picture kept when the window is built again.
	var views := func(label: String) -> Dictionary:
		return {"t": "mgui", "ids": [5, 6, 7, 14, 21, 30], "l": [{"i": 30, "r": "screen", "at": [10, 10], "e": {"t": "frame", "ix": 30, "a": [
			{"t": "label", "ix": 31, "c": label},
			{"t": "minimap", "ix": 32, "n": "mini", "sz": [90, 90, 80, 80], "po": [256, 256], "sf": 1, "zm": 1, "a": [{"t": "label", "ix": 33, "c": "Train 7"}]},
			{"t": "camera", "ix": 34, "n": "cam", "sz": [120, 120, 60, 60], "po": [256, 256], "sf": 1, "zm": 0.5},
			{"t": "entity-preview", "ix": 35, "n": "look", "sz": [50, 50, 50, 50], "ent": "inserter"}]}}]}
	mg.handle(views.call("one"))
	await get_tree().process_frame
	var w30: Control = mg._windows[30]["node"]
	var part := func(n: String) -> Control: return (mg._windows[30]["node"] as Control).find_children(n, "PanelContainer", true, false)[0]
	check(part.call("mini").size.is_equal_approx(Kit.pxv(90, 80)) and part.call("cam").size.is_equal_approx(Kit.pxv(120, 60))
		and part.call("look").size.is_equal_approx(Kit.pxv(50, 50)), "mod windows: a minimap, camera and preview are as big as the mod made them (%s, %s, %s)" % [part.call("mini").size, part.call("cam").size, part.call("look").size])
	check(_texts(part.call("mini")).has("Train 7") and part.call("mini").get_child(0) is ModView and not part.call("mini").get_child(0).camera
		and part.call("cam").get_child(0).camera and part.call("look").get_child(0) is ModelPreviewScript, "mod windows: each is drawn, with what the mod put on it")
	var kept: Control = part.call("cam").get_child(0)
	var kept_preview: Control = part.call("look").get_child(0)
	mg.handle(views.call("two"))
	await get_tree().process_frame
	check(mg._windows[30]["node"] != w30 and part.call("cam").get_child(0) == kept and part.call("look").get_child(0) == kept_preview and mg._views.is_empty(),
		"mod windows: a window built again keeps its pictures")
	# A newer tree held back while the player drags is built when they let go.
	mg._held[14] = {"i": 14, "r": "screen", "at": [500, 300], "e": {"t": "frame", "ix": 14, "a": [{"t": "slider", "ix": 19, "n": "slide", "v": 4, "mn": 0, "mx": 10}]}}
	mg._process(0.0)
	check(mg._windows[14]["node"] != w14 and mg._held.is_empty(), "mod windows: a held window is built once nothing is being dragged")
	var top_button: Control = mg._windows[6]["node"]
	check(mg.factorio_point(top_button).x >= 0.0, "mod windows: a top button maps too")
	Settings.set_value("interface", "mod_clicks", false)
	go.pressed.emit()
	Settings.reset_value("interface", "mod_clicks")
	check(said.size() == 2 and mg.forwarded.is_empty(), "mod windows: with clicks in Factorio off, the button says to use Factorio")
	# The click helper's answers (read every frame while clicks wait): a click done says nothing,
	# one with no Factorio window to click (or an error) says to use Factorio.
	mg.heard(PackedStringArray(["ok front=other minimised=False"]))
	check(said.size() == 2, "mod windows: a click done in Factorio says nothing more")
	mg.heard(PackedStringArray(["none"]))
	check(said.size() == 3 and said[2].contains("Ctrl+F9"), "mod windows: a click with no Factorio window says to use Factorio")
	check(preload("res://scripts/ui/factorio/factorio_clicks.gd").poll().is_empty(), "mod windows: no helper, nothing to read")
	# Dragging its title bar moves it, and the move outlasts the bridge's next placement.
	var bar: Control = window.find_children("*", "HBoxContainer", true, false).filter(func(b): return b.has_meta("drag_handle"))[0]
	check(Kit.drag_target(bar) == window, "mod windows: the title bar drags its own window")
	var before := window.position
	Kit.move_window(window, Vector2(30, 20))
	mg._place()
	check(window.position.is_equal_approx(before + Vector2(30, 20)), "mod windows: a dragged window stays where it was dragged (%s -> %s)" % [before, window.position])
	var cw: Control = hud.ui.window
	var cw_bar: Control = cw.find_children("*", "HBoxContainer", true, false).filter(func(b): return b.has_meta("drag_handle"))[0]
	check(Kit.drag_target(cw_bar) == cw._center, "windows: the character window's title drags the whole window")
	var LocaleNames := preload("res://scripts/world/locale_names.gd")
	check(LocaleNames._plurals("__plural_for_parameter__1__{1=day|rest=days}__", [1]) == "day"
		and LocaleNames._plurals("__plural_for_parameter__1__{1=day|rest=days}__", [3]) == "days"
		and LocaleNames.localise(["", "a", 2, "b"]) == "a2b", "locale: plural forms and joined strings")
	# A refusal in Factorio's own words (`msg` `ls`): the install's text, else the English beside it.
	check(LocaleNames.said({"text": "Out of reach"}) == "Out of reach"
		and LocaleNames.said({"text": "Chest is in the way", "ls": ["", "Coffre", " bloque"]}) == "Coffre bloque"
		and LocaleNames.said({"text": "Plain", "ls": ["cant-build-reason.no-such-reason", ["no.name"]]}) == "Plain"
		and LocaleNames.said({"text": "Plain", "ls": ["", "x ", ["no-section.no-name"]]}) == "Plain",
		"locale: a refusal shows Factorio's words, its English where they can't be read")
	# A refusal by a permission group (`msg` with `pm`): Factorio's name for the action where the locale has one.
	LocaleNames._load()
	var perm_names = LocaleNames._sections.get("gui-permissions-names")
	LocaleNames._sections["gui-permissions-names"] = {"BeginMining": "Bergbau"}
	var refused := "Your permission group \"A: b\" doesn't allow this: begin mining, build"
	check(LocaleNames.refused_actions(refused, ["begin_mining", "build"]) == "Your permission group \"A: b\" doesn't allow this: Bergbau, build",
		"permissions: a refused action by Factorio's name, one it has none for in plain words")
	check(LocaleNames.refused_actions("Another text", ["build"]) == "Another text" and LocaleNames.refused_actions(refused, []) == refused,
		"permissions: a text that doesn't end with the actions stays")
	LocaleNames._sections["gui-permissions-names"] = perm_names if perm_names != null else {}
	# A button the bridge can press itself (ck: Informatron's, through its remote interface) goes to
	# the bridge as `mpress`, never clicked in Factorio's window (owner: those clicks missed). A label
	# Factorio wraps (ml) wraps at its maximal width (mw), rich text too, instead of running off the screen.
	var long_text := "A long paragraph [item=iron-plate] that Factorio wraps at the label's width. " .repeat(6)
	mg.handle({"t": "mgui", "ids": [6, 7], "l": [
		{"i": 7, "r": "screen", "at": [100, 50], "e": {"t": "frame", "ix": 7, "d": "vertical", "a": [
			{"t": "label", "ix": 71, "ml": true, "mw": 400, "c": long_text},
			{"t": "button", "ix": 72, "c": "Page two", "ck": true}]}}]})
	await get_tree().process_frame
	var info: Control = mg._windows[7]["node"]
	var page_b: Button = info.find_children("*", "Button", true, false).filter(func(b): return b.text == "Page two")[0]
	var before_forwarded: int = mg.forwarded.size()
	page_b.pressed.emit()
	check(mg.pressed_by_bridge == [72] and mg.forwarded.size() == before_forwarded,
		"mod windows: a ck button is sent to the bridge (mpress %s), not clicked in Factorio" % [mg.pressed_by_bridge])
	var para: Control = info.find_children("*", "RichTextLabel", true, false)[0] if not info.find_children("*", "RichTextLabel", true, false).is_empty() else null
	var zs7 := Kit.scale_for(mg.get_viewport_rect().size.y)
	check(para != null and (para as RichTextLabel).autowrap_mode != TextServer.AUTOWRAP_OFF and info.size.x < 600.0 * zs7,
		"mod windows: a long rich text label wraps at its width (window %.0f px wide)" % info.size.x)
	# Informatron rebuilds its window on every page: the new one (another index, the same name) keeps
	# the old one's place until Factorio places it, instead of jumping to the top left (owner).
	var view7 := mg.get_viewport_rect().size
	mg.handle({"t": "mgui", "ids": [6, 7], "l": [{"i": 7, "r": "screen", "at": [300, 200], "e": {"t": "frame", "n": "informatron", "a": [{"t": "label", "c": "Page one"}]}}]})
	await get_tree().process_frame
	var held_at: Vector2 = mg._windows[7]["node"].position
	mg.handle({"t": "mgui", "ids": [6, 8], "l": [{"i": 8, "r": "screen", "at": [0, 0], "e": {"t": "frame", "n": "informatron", "a": [{"t": "label", "c": "Page two"}]}}]})
	await get_tree().process_frame
	check(mg._windows.has(8) and mg._windows[8]["node"].position.is_equal_approx(held_at),
		"mod windows: a rebuilt window of the same name keeps its place (%s, was %s)" % [mg._windows[8]["node"].position if mg._windows.has(8) else null, held_at])
	mg.handle({"t": "mgui", "ids": [6, 8], "l": [{"i": 8, "r": "screen", "at": [300, 200], "e": {"t": "frame", "n": "informatron", "a": [{"t": "label", "c": "Page two"}]}}]})
	await get_tree().process_frame
	check(not mg._windows[8].has("hold"), "mod windows: once Factorio places it, the bridge's place is used again")
	# A window at 0, 0 that wasn't one before (the mod centres it, Factorio hasn't yet) is drawn centred.
	mg.handle({"t": "mgui", "ids": [6, 9], "l": [{"i": 9, "r": "screen", "at": [0, 0], "e": {"t": "frame", "n": "other", "a": [{"t": "label", "c": "Centred"}]}}]})
	await get_tree().process_frame
	await get_tree().process_frame
	var c9: Control = mg._windows[9]["node"]
	check(c9.position.is_equal_approx(((view7 - c9.size) / 2.0).floor()), "mod windows: a window at 0, 0 is drawn centred (%s in %s)" % [c9.position, view7])
	# Taller than Zenith's window: its content scrolls, the window stays on the screen.
	var tall_rows: Array = []
	for k in 80:
		tall_rows.append({"t": "label", "c": "Row %d" % k})
	mg.handle({"t": "mgui", "ids": [6, 10], "l": [{"i": 10, "r": "screen", "at": [10, 10], "e": {"t": "frame", "n": "tall", "a": tall_rows}}]})
	await get_tree().process_frame
	await get_tree().process_frame
	var tall: Control = mg._windows[10]["node"]
	var tall_scroll: ScrollContainer = tall.find_children("*", "ScrollContainer", true, false)[0]
	var tall_inner: Control = tall_scroll.get_child(0)
	check(tall_scroll.custom_minimum_size.y <= maxf(view7.y - Kit.px(120), Kit.px(120)) + 0.5 and tall_inner.get_combined_minimum_size().y > tall_scroll.custom_minimum_size.y,
		"mod windows: a window taller than the screen scrolls (%.0f of its %.0f px shown, screen %.0f)" % [tall_scroll.custom_minimum_size.y, tall_inner.get_combined_minimum_size().y, view7.y])
	# Factorio lays a window out by its styles (owner: Informatron's came out a thin strip): a fixed
	# height (sz) makes the window that tall, a stretched scroll pane (vs) fills it.
	mg.handle({"t": "mgui", "ids": [6, 12], "l": [{"i": 12, "r": "screen", "at": [10, 10], "e": {"t": "frame", "n": "styled", "sz": [0, 0, 40, 40], "a": [
		{"t": "scroll-pane", "vs": true, "a": [{"t": "label", "c": "Inside"}]}]}}]})
	await get_tree().process_frame
	await get_tree().process_frame
	var styled: Control = mg._windows[12]["node"]
	var want_h := minf(Kit.px(40), view7.y - Kit.px(80))
	var pane: ScrollContainer = styled.find_children("*", "ScrollContainer", true, false).filter(func(c): return c.name == "scroll-pane")[0]
	check(styled.custom_minimum_size.y >= want_h - 0.5 and pane.size_flags_vertical == Control.SIZE_EXPAND_FILL,
		"mod windows: a style's fixed height sizes the window (%.0f, want %.0f) and a stretched pane fills it" % [styled.custom_minimum_size.y, want_h])
	# Space Exploration's watermark: a frame clicks go through, the size of the screen: no panel, faint,
	# its text in the bottom-right corner, the mouse never stopped by it.
	mg.handle({"t": "mgui", "ids": [6, 11], "l": [{"i": 11, "r": "screen", "at": [0, 0], "e": {"t": "frame", "n": "se_watermark_string_frame", "ig": true, "fs": true, "d": "horizontal",
		"a": [{"t": "label", "n": "se_watermark_string_label", "c": "SE 0.7.64 T602"}]}}]})
	await get_tree().process_frame
	await get_tree().process_frame
	var wm: Control = mg._windows[11]["node"]
	var wm_label: Control = wm.find_children("*", "Label", true, false)[0]
	check(wm.find_children("*", "PanelContainer", true, false).is_empty() and wm.mouse_filter == Control.MOUSE_FILTER_IGNORE
		and wm_label.mouse_filter == Control.MOUSE_FILTER_IGNORE and wm.size.is_equal_approx(view7)
		and absf(wm_label.get_global_rect().end.x - wm.get_global_rect().end.x) < 4.0 and absf(wm_label.get_global_rect().end.y - wm.get_global_rect().end.y) < 4.0,
		"mod windows: a full-screen frame clicks go through is drawn as a watermark in the bottom-right corner (%s)" % wm_label.get_global_rect())
	mg.handle({"t": "mgui", "ids": [6], "l": []})
	await get_tree().process_frame
	check(mg.count() == 1 and not mg._windows.has(5), "mod windows: a window the bridge no longer lists goes")
	mg.handle({"t": "mgui", "ids": [], "l": []})
	Settings.reset_value("interface", "mod_windows")
	# The hello says whether they are drawn (mg), so the bridge reads them only for a client that does.
	var was_windows: bool = Bridge.mod_windows
	var hellos: Array = []
	for says: bool in [false, true]:
		Bridge.mod_windows = says
		sent()
		Bridge._send_hello()
		for text in Bridge.capture:
			var hello = JSON.parse_string(text)
			if hello is Dictionary and hello.get("t", "") == "hello":
				hellos.append(int(hello.get("mg", -1)))
		Bridge.capture.clear()
	Bridge.mod_windows = was_windows
	check(hellos == [0, 1], "the hello says whether mods' windows are wanted (mg): %s" % [hellos])
	# L13: and the account this PC's Factorio plays under (pn) when it is known, whose player takes this character.
	var was_player: String = Bridge.factorio_player
	var names: Array = []
	for player: String in ["", "zen"]:
		Bridge.factorio_player = player
		sent()
		Bridge._send_hello()
		for text in Bridge.capture:
			var hello = JSON.parse_string(text)
			if hello is Dictionary and hello.get("t", "") == "hello":
				names.append(str(hello.get("pn", "-")))
		Bridge.capture.clear()
	Bridge.factorio_player = was_player
	check(names == ["-", "zen"], "L13: the hello names its Factorio's player (pn) only when it is known: %s" % [names])
	mg.message = keep


## Windows held to Zenith's height (owner: a modded storehouse ran off the bottom) and the
## top-left Factorio button (Ctrl+F9's swap, owner).


func _window_bounds(hud: Hud) -> void:
	var screen: MachineScreen = hud.ui.screen
	var tall := Control.new()
	tall.custom_minimum_size = Vector2(Kit.px(400), 5000)
	screen._columns.add_child(tall)
	screen._fit_to_window()
	var cap := maxf(Kit.px(200), screen.get_viewport_rect().size.y - Kit.px(MachineScreen.WINDOW_ROOM))
	check(screen._fit.custom_minimum_size.y <= cap + 0.5 and screen._fit.get_child(0) == screen._columns,
		"windows: a machine screen taller than Zenith's window is held to it and scrolls (%.0f of %.0f, room %.0f)" % [screen._fit.custom_minimum_size.y, 5000.0, cap])
	tall.queue_free()
	await get_tree().process_frame
	screen._fit_to_window()
	var button: Button = hud.ui.factorio_button
	var keep: Callable = hud.ui.show_factorio
	hud.ui.show_factorio = Callable()
	await get_tree().process_frame
	check(button != null and not button.visible, "the Factorio button is hidden outside a game")
	var pressed := [0]
	hud.ui.show_factorio = func() -> void: pressed[0] += 1
	await get_tree().process_frame
	button.pressed.emit()
	check(button.visible and pressed[0] == 1 and button.position.is_equal_approx(Kit.pxv(8, 8)),
		"the Factorio button sits at the top left in a game and does what Ctrl+F9 does")
	# The status text (Waiting for Factorio on ...) began under the button.
	var line: Label = hud.status
	var text_was := line.text
	var overlay_was: bool = hud.ui.debug_overlay
	hud.ui.debug_overlay = true
	line.text = "Waiting for Factorio on 127.0.0.1:34200\nStart it with --enable-lua-udp 34200"
	for i in 2:
		await get_tree().process_frame
	check(line.visible and not line.get_global_rect().intersects(button.get_global_rect()),
		"the status text is clear of the Factorio button: %s and %s" % [line.get_global_rect(), button.get_global_rect()])
	hud.ui.show_factorio = Callable()
	for i in 2:
		await get_tree().process_frame
	check(is_equal_approx(line.position.x, Kit.px(12)), "without the button it is back at the edge: %.0f" % line.position.x)
	line.text = text_was
	line.reset_size()  # (a label doesn't shrink by itself: _layout found it wide)
	hud.ui.debug_overlay = overlay_was
	hud.ui.show_factorio = keep
	await _focus_never_blocks()


## Ctrl+F9's window-focusing script runs on its own: the main thread blocked in OS.execute until it
## (and anything holding its output) had gone, and Zenith froze. Asked for a process nothing has, it
## answers "no window" a moment later through poll(), and the press returned at once.


func _focus_never_blocks() -> void:
	const GameSwap := preload("res://scripts/menu/game_swap.gd")
	var got := [-99]
	var answer := func(code: int) -> String:
		got[0] = code
		return "answered"
	var t0 := Time.get_ticks_msec()
	var started: bool = GameSwap._focus(0, "zenith-test-no-such-process", answer)
	var start_ms := Time.get_ticks_msec() - t0
	var said := ""
	while said == "" and GameSwap.focusing() and Time.get_ticks_msec() - t0 < GameSwap.FOCUS_TIMEOUT_MSEC + 2000:
		await get_tree().process_frame
		said = GameSwap.poll()
	check(started and start_ms < 500 and said == "answered" and got[0] != 0 and not GameSwap.focusing(),
		"Ctrl+F9: the focusing script is started, not waited for (%d ms), and answers later (exit %d)" % [start_ms, got[0]])


## K7: first person picks what the crosshair is on (aim_pick.gd), as a shooter does, not where its
## ray meets the ground: looking level at a machine two tiles off selects it (a level look meets no
## ground, so the old pick found nothing), a belt behind a chest isn't picked through the chest (the
## old pick took the belt the ray landed on) and the right button mines the chest, a vehicle behind
## what the ray met isn't hovered, a held entity goes beside the face looked at, the boxes stand on
## the hills, and --fp-pick=ground (fp_pick_models off) picks from the ground point as before.


func _layout(hud: Hud) -> void:
	var ui = hud.ui
	var root: Control = hud.get_child(0)
	ui.close_all()
	ui.open_map(false)
	ui.debug_overlay = true
	ui.model.handle({"t": "rs", "cur": "automation", "pr": 250, "q": []})
	ui.model.handle({"t": "cq", "pr": 300, "l": [[1, "iron-gear-wheel", 3, 0], [2, "transport-belt", 2, 0]]})
	ui.model.handle({"t": "al", "l": [["no_power", 3, [[0, 0, 1, "assembling-machine-1", 5]]]]})
	hud.cursor_label.text = "12 km/h · WASD drive · Enter: get out"
	var had_help := bool(Settings.get_value("interface", "show_help"))
	Settings.set_value("interface", "show_help", true)
	hud.help.visible = true
	var platforms := PanelContainer.new()  # stands in for main.gd's platform panel
	platforms.custom_minimum_size = Kit.pxv(300, 140)
	hud.add_child(platforms)
	ui.platform_panel = platforms
	root.anchor_right = 0.0
	root.anchor_bottom = 0.0
	var pieces := {"debug line": ui.status_label, "research": ui.research_hud, "platforms": platforms, "minimap": ui.minimap,
		"quickbar": ui.quickbar, "weapons": ui.weapons, "shortcuts": ui.shortcuts, "alerts": ui.alerts,
		"crafting queue": ui.craft_queue, "driving line": hud.cursor_label, "help": hud.help}
	for window in [Vector2(1280, 720), Vector2(1626, 971), Vector2(1920, 1080), Vector2(2560, 1440)]:
		for ui_scale in [Kit.scale_for(window.y), 2.0]:
			var view: Vector2 = (window / (ui_scale / Kit.scale)).floor()
			root.size = view
			for i in 4:
				await get_tree().process_frame
			var where := "%dx%d at %d%%" % [window.x, window.y, roundi(ui_scale * 100.0)]
			var rects := {}
			for piece in pieces:
				var c: Control = pieces[piece]
				if c.is_visible_in_tree() and c.self_modulate.a > 0.0:
					rects[piece] = c.get_global_rect()
			check(rects.size() == pieces.size() or (ui_scale > 1.25 and rects.size() == pieces.size() - 1 and not rects.has("help")),
				"%s: every piece shows (missing: %s)" % [where, ", ".join(pieces.keys().filter(func(p): return not rects.has(p)))])
			if window.y >= 1080 and ui_scale == Kit.scale_for(window.y):
				# F1's help whole at 1080p and up (it scrolls in less room): owner, "keep it fitting on screen".
				check(not hud.help.scroll_active and rects.has("help"), "%s: the whole help fits, no scrolling (%s, font %d)"
					% [where, hud.help.size, hud.help.get_theme_font_size("normal_font_size")])
			var screen := Rect2(Vector2.ZERO, view)
			var names: Array = rects.keys()
			# Half a pixel in from each edge, never below nothing: a piece under a pixel wide grew
			# a negative size, an engine error each time (87 a run).
			var inner := func(r: Rect2) -> Rect2:
				return Rect2(r.position + Vector2(0.5, 0.5), (r.size - Vector2.ONE).max(Vector2.ZERO))
			for i in names.size():
				var a: Rect2 = rects[names[i]]
				check(screen.encloses(inner.call(a)), "%s: %s %s on screen (%s)" % [where, names[i], a, view])
				for j in range(i + 1, names.size()):
					var b: Rect2 = rects[names[j]]
					check(not inner.call(a).intersects(inner.call(b)), "%s: %s %s and %s %s apart" % [where, names[i], a, names[j], b])
			# F2: on a platform its panel sits right under the minimap, against the right edge, or
			# beside it when the shortcut bar would have no room.
			var side: Rect2 = ui.side_menu.get_global_rect()
			var pr: Rect2 = rects.get("platforms", Rect2())
			var below := absf(pr.position.y - side.end.y) < 1.0 and absf(pr.end.x - view.x) < 1.0
			var beside := absf(pr.position.y - side.position.y) < 1.0 and pr.end.x <= side.position.x
			check(below or beside,
				"%s: the platform panel sits under the minimap (F2): %s by %s" % [where, pr, side])
	root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	ui.platform_panel = null
	platforms.queue_free()
	# The help panel: off by default (Factorio has none) and hidden while a window is open.
	check(Settings.DEFAULTS["interface"]["show_help"] == false, "the help panel is off by default")
	ui.window.open_crafting(true)
	await get_tree().process_frame
	await get_tree().process_frame
	check(not hud.help.visible, "the help panel hides while a window is open")
	ui.close_all()
	# It names the keys bound now (Settings → Controls, or Factorio's own), not the defaults.
	var drop_was := "%s: drop" % Hud._key("drop_item")
	var help_was := str(hud.help.get_meta("full_text", ""))
	Settings.bind("drop_item", [KEY_J])
	await get_tree().process_frame
	await get_tree().process_frame
	var help_rebound := str(hud.help.get_meta("full_text", ""))
	Settings.bind("drop_item", [])
	await get_tree().process_frame
	await get_tree().process_frame
	check(help_was.contains(drop_was) and help_rebound.contains("J: drop") and not help_rebound.contains(drop_was)
		and str(hud.help.get_meta("full_text", "")).contains(drop_was),  # (F1 hides it only when bound to that: _help)
		"the help (F1) names the keys bound now: %s, J once rebound, back after reset" % drop_was)
	Settings.set_value("interface", "show_help", had_help)
	ui.debug_overlay = false


## The map view's title, the Remote view frame's caption, was half under the Show in Factorio button,
## which stood at the top left over the title bar (found testing with the owner's settings): in the
## remote view the button goes under the title bar, and the Surfaces panel and the logistic networks'
## frames under the button, at every window size and UI scale (the root's size stands in for the scale,
## as in _layout); outside the remote view it stays in the corner. Fails on the old layout.


func _map_title(hud: Hud) -> void:
	var ui = hud.ui
	var root: Control = hud.get_child(0)
	ui.close_all()
	var show_was: Callable = ui.show_factorio
	ui.show_factorio = func() -> void: pass
	ui.model.handle({"t": "surfs", "l": [[1, "nauvis", "nauvis", "", 0], [3, "vulcanus", "vulcanus", "", 0], [5, "platform-1", "", "Orbiter", 1]]})
	ui.open_map(true)
	root.anchor_right = 0.0
	root.anchor_bottom = 0.0
	var button: Button = ui.factorio_button
	var frame = ui.remote_frame
	var inner := func(r: Rect2) -> Rect2:
		return Rect2(r.position + Vector2(0.5, 0.5), (r.size - Vector2.ONE).max(Vector2.ZERO))
	for window in [Vector2(1280, 720), Vector2(1600, 900), Vector2(1920, 1080), Vector2(2560, 1440)]:
		for ui_scale in [0.75, Kit.scale_for(window.y), 1.5, 2.0]:
			var view: Vector2 = (window / (ui_scale / Kit.scale)).floor()
			root.size = view
			for i in 3:
				await get_tree().process_frame
			var where := "%dx%d at %d%%" % [window.x, window.y, roundi(ui_scale * 100.0)]
			var b: Rect2 = button.get_global_rect()
			var title: Rect2 = frame.title_label.get_global_rect()
			var bar: Rect2 = frame.title_bar.get_global_rect()
			var surfaces: Rect2 = ui.map_view.surfaces_panel.get_global_rect()
			var row_top: float = ui.networks._frames_row.global_position.y
			check(button.visible and frame.visible and ui.map_view.surfaces_panel.visible
				and not inner.call(b).intersects(inner.call(title)) and not inner.call(b).intersects(inner.call(bar))
				and not inner.call(b).intersects(inner.call(surfaces)) and row_top >= b.end.y and b.position.x >= 0.0,
				"%s: the map view's title %s and its bar %s clear of the Show in Factorio button %s, the Surfaces panel %s and the networks' frames (%.0f) under it (shown: %s %s %s)"
				% [where, title, bar, b, surfaces, row_top, button.visible, frame.visible, ui.map_view.surfaces_panel.visible])
	ui.open_map(false)
	await get_tree().process_frame
	await get_tree().process_frame
	check(button.position.is_equal_approx(Kit.pxv(8, 8)) and not frame.visible, "out of the remote view the button is back in the corner")
	root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	ui.show_factorio = show_was
	await get_tree().process_frame


## Settings > Interface > Show FPS/UPS (fps_ups.gd): Factorio's show-fps text "FPS/UPS = 23.6/23.6", off
## by default and then hidden and not processed; on, shown just left of the top right corner (research,
## side menu) at its top, its figures one decimal from the frames and ticks over a second.
func _fps_ups(hud: Hud) -> void:
	var ui = hud.ui
	var label: Label = ui.fps_ups
	check(label != null, "fps_ups: the label exists")
	if label == null:
		return
	var had := bool(Settings.get_value("interface", "show_fps_ups"))
	check(Settings.DEFAULTS["interface"]["show_fps_ups"] == false, "fps_ups: off by default")
	Settings.set_value("interface", "show_fps_ups", false)
	await get_tree().process_frame
	check(not label.visible and not label.is_processing(), "fps_ups: off, hidden and not processed")
	Settings.set_value("interface", "show_fps_ups", true)
	for i in 3:
		await get_tree().process_frame
	check(label.visible and label.is_processing(), "fps_ups: on, shown and processed")
	check(label.text == "FPS/UPS = 0.0/0.0", "fps_ups: starts at 0.0/0.0 (got %s)" % label.text)
	check(label.get_theme_font("font") == Kit.font("regular") and label.get_theme_font_size("font_size") == Kit.px(14),
		"fps_ups: Factorio's default font, 14")
	ui._layout_changed()
	await get_tree().process_frame
	await get_tree().process_frame
	var r := label.get_global_rect()
	var menu: Rect2 = ui.side_menu.get_global_rect()
	check(r.end.x <= menu.position.x + 0.5 and r.end.x >= menu.position.x - Kit.px(16) and absf(r.position.y - menu.position.y) <= Kit.px(8),
		"fps_ups: right edge just left of the side menu, at its top (%s vs %s)" % [r, menu])
	# A second of 60 frames and 45 ticks: 60.0 / 45.0; under a second nothing changes.
	label.tick_source = func() -> int: return 1000
	label._restart(10000)
	label._since_frames = 500
	label._since_tick = 1000
	label.sample(10500, 530, 1030)
	check(label.text == "FPS/UPS = 0.0/0.0", "fps_ups: no new text under a second (got %s)" % label.text)
	label.sample(11000, 560, 1045)
	check(label.text == "FPS/UPS = 60.0/45.0", "fps_ups: one decimal, averaged over the second (got %s)" % label.text)
	label.sample(12250, 635, 1120)
	check(label.text == "FPS/UPS = 60.0/60.0", "fps_ups: next second's figures (got %s)" % label.text)
	check(label.format(23.6, 23.64) == "FPS/UPS = 23.6/23.6", "fps_ups: Factorio's format")
	label.tick_source = Callable()
	Settings.set_value("interface", "show_fps_ups", had)
	await get_tree().process_frame
	check(label.visible == had, "fps_ups: back as it was")


## F1's help (hud.gd): every control bound now is in it under its key; an add-on's controls under the
## add-on while it is loaded, those of its camera apart; the debug menu only where the testing tools
## are; and when it doesn't fit, it scrolls with the wheel over it instead of losing lines.


func _help(hud: Hud) -> void:
	var ui = hud.ui
	ui.close_all()
	var had_help := bool(Settings.get_value("interface", "show_help"))
	Settings.set_value("interface", "show_help", true)
	hud.refresh_help()
	check(not Hud.help_text().contains("hide help"), "no key to hide it by default: none named")
	Settings.bind("toggle_help", [KEY_F7])
	var text := Hud.help_text()
	var named := Hud.help_actions()
	var missing: Array = []
	for action in Settings.bindable_actions():
		var shown := Hud._key(str(action))
		var page := str(action).begins_with("quickbar_page_")
		var row := ""  # the quickbar's ten as "1-0" or "Shift+1-0"
		if str(action).begins_with("quickbar_"):
			row = Hud._range("quickbar_page_1" if page else "quickbar_1", "quickbar_page_10" if page else "quickbar_10")
		if shown != "" and (not named.has(action) or not (text.contains(shown) or (row != "" and text.contains(row)))):
			missing.append("%s (%s)" % [action, shown])
	check(missing.is_empty(), "the help names every control bound now (missing: %s)" % ", ".join(missing))
	check(text.begins_with("%s: hide help" % Hud._key("toggle_help")), "with a key bound its first line says how to hide it")
	Settings.bind("toggle_help", [])
	check(text.contains("Shift+1-0: quickbar page") and text.contains("1-0: quickbar") and text.contains("WASD: walk")
		and text.contains("Ctrl+Numpad + / Ctrl+Numpad - / Ctrl+Numpad 0: UI scale") and text.contains("Numpad + / Numpad -: tile area"),
		"keys read short: ranges, WASD, the numpad (%s)" % text.replace("\n", " | "))
	var bbcode := str(hud.help.get_meta("full_bbcode", ""))
	check(bbcode.contains("[color=#%s]" % Kit.KEY_TEXT.to_html(false)) and bbcode.contains("[b][color=#%s]Moving and camera" % Kit.CAPTION.to_html(false)),
		"keys in Factorio's hint blue, headings in its caption colour")
	# The debug menu (Ctrl+F12) is a testing tool: only in a build that has them.
	var dev_was: int = Settings.dev_tools_override
	Settings.dev_tools_override = 0
	check(not Hud.help_actions().has("debug_menu") and not Hud.help_text().contains("debug menu"), "a public build's help has no debug menu")
	Settings.dev_tools_override = 1
	check(Hud.help_actions().has("debug_menu") and Hud.help_text().contains("debug menu") == (Hud._key("debug_menu") != ""),
		"a dev build's help has the debug menu under its key")
	Settings.dev_tools_override = dev_was
	# An add-on's controls (api.keys: ControlsInfo.extra, Settings.contexts) while it is loaded.
	var toggle := "addon_help_test__toggle"
	var fly := "addon_help_test__fly"
	ControlsInfo.extra[toggle] = ["Help Test", "Toggle the thing (as it says)"]
	Settings.add_action(toggle, [KEY_F10 | KEY_MASK_SHIFT], "global")
	ControlsInfo.extra[fly] = ["Help Test", "Fly forward"]
	Settings.add_action(fly, [KEY_I], "help_test:camera")
	await get_tree().process_frame
	await get_tree().process_frame
	var with_addon := str(hud.help.get_meta("full_text", ""))
	var camera_at := with_addon.find("With its camera:")
	check(with_addon.contains("Help Test (add-on)\nShift+F10: toggle the thing") and camera_at > 0
		and with_addon.find("I: fly forward") > camera_at, "an add-on's keys show under it, its camera's apart: %s"
		% with_addon.substr(with_addon.find("Help Test")).replace("\n", " | "))
	for action in [toggle, fly]:
		Settings.remove_action(action)
		ControlsInfo.extra.erase(action)
	await get_tree().process_frame
	await get_tree().process_frame
	check(not str(hud.help.get_meta("full_text", "")).contains("Help Test"), "and are gone with the add-on")
	# Too little room: the panel takes the room and scrolls, a line at a time to its last.
	var w := float(Kit.px(ui.HELP_WIDTH))
	ui._help_fit = []
	ui._fit_help(Rect2(Vector2(8, 8), Vector2(w, Kit.px(160))))
	check(hud.help.scroll_active and hud.help.self_modulate.a > 0.0 and absf(hud.help.size.y - Kit.px(160)) < 0.5,
		"too little room: the help scrolls in it (%s)" % hud.help.size)
	ui.scroll_help_lines(3)
	var moved: float = hud.help.get_v_scroll_bar().value
	check(ui.help_top == 3 and moved > 0.0, "three lines down: %d, %.0f px" % [ui.help_top, moved])
	ui.scroll_help_lines(100000)
	var last: int = ui.help_top
	ui.scroll_help_lines(-100000)
	check(last > 3 and ui.help_top == 0 and hud.help.get_v_scroll_bar().value == 0.0, "to its last line (%d) and back to the top" % last)
	# Room enough: all of it, no scroll bar.
	ui._help_fit = []
	ui._fit_help(Rect2(Vector2(8, 8), Vector2(w, Kit.px(3000))))
	check(not hud.help.scroll_active and hud.help.size.y < Kit.px(3000) and hud.help.size.y > Kit.px(160),
		"room enough: all of it, no scroll bar (%.0f px)" % hud.help.size.y)
	ui._help_fit = []
	Settings.set_value("interface", "show_help", had_help)


## A picture of the HUD in a busy state: inventory with a stack in the cursor, the crafting queue,
## weapons, the health bar and a message.


func _esc_tooltip() -> void:
	var EscTooltip = load("res://scripts/ui/esc_tooltip.gd")
	var sv := SubViewport.new()
	sv.size = Vector2i(400, 300)
	sv.gui_embed_subwindows = true
	add_child(sv)
	var resender: Node = EscTooltip.new()
	sv.add_child(resender)
	var catcher := EscCatcher.new()
	sv.add_child(catcher)
	var b := Button.new()
	b.text = "Add to queue"
	b.disabled = true
	b.tooltip_text = "Research queue full"
	b.position = Vector2(100, 100)
	b.size = Vector2(120, 30)
	b.focus_mode = Control.FOCUS_NONE
	sv.add_child(b)
	for i in 2:
		await get_tree().process_frame
	sv.notification(NOTIFICATION_VP_MOUSE_ENTER)
	var esc := func() -> void:
		var ev := InputEventKey.new()
		ev.physical_keycode = KEY_ESCAPE
		ev.keycode = KEY_ESCAPE
		ev.pressed = true
		sv.push_input(ev)
		for i in 3:
			await get_tree().process_frame
	# The mouse comes onto the button and rests until its tooltip is up.
	var rest := func(at: Vector2) -> bool:
		var motion := InputEventMouseMotion.new()
		motion.position = at
		motion.global_position = at
		sv.push_input(motion)
		var limit := Time.get_ticks_msec() + 4000
		while EscTooltip.showing(sv) == null and Time.get_ticks_msec() < limit:
			await get_tree().process_frame
		return EscTooltip.showing(sv) != null
	resender.enabled = true
	await esc.call()
	check(catcher.seen == 1 and resender.resent == 0, "Esc with no tooltip up goes on as ever, sent once (%d seen, %d sent again)" % [catcher.seen, resender.resent])
	var up: bool = await rest.call(Vector2(150, 110))
	check(up, "the mouse resting on a button brings up Godot's tooltip, found as the one showing")
	resender.enabled = false
	await esc.call()
	check(catcher.seen == 1 and EscTooltip.showing(sv) == null,
		"--esc-tooltip=old: Godot spends that Esc on hiding the tooltip and nothing else sees it (%d seen)" % catcher.seen)
	# Over 5 pixels on: Godot 4.8 brings a tooltip an Esc hid back only then (4.7 after any move).
	up = await rest.call(Vector2(165, 115))
	resender.enabled = true
	await esc.call()
	check(up and catcher.seen == 2 and resender.resent == 1 and EscTooltip.showing(sv) == null,
		"Esc with a tooltip showing hides it and still reaches the windows' Esc, once (%d seen, %d sent again)" % [catcher.seen, resender.resent])
	await esc.call()
	check(catcher.seen == 3 and resender.resent == 1, "the next Esc, the tooltip gone, isn't sent twice (%d seen)" % catcher.seen)
	# A slot's tooltip is Godot's too, with Zenith's own box in it (Slot._make_custom_tooltip): the inventory with
	# the mouse resting on an item.
	var slot := Slot.new()
	slot.position = Vector2(100, 200)
	slot.set_stack("iron-plate", 5)
	slot.set_tip("Iron plate", [["A plate"]])
	sv.add_child(slot)
	for i in 2:
		await get_tree().process_frame
	up = await rest.call(slot.position + slot.size * 0.5)
	await esc.call()
	check(up and catcher.seen == 4 and resender.resent == 2 and EscTooltip.showing(sv) == null,
		"a slot's tooltip the same: Esc with it showing still reaches the windows' Esc (%s up, %d seen, %d sent again)" % [up, catcher.seen, resender.resent])
	sv.queue_free()


class EscCatcher extends Node:
	var seen := 0

	func _unhandled_input(event: InputEvent) -> void:
		var key := event as InputEventKey
		if key != null and key.pressed and key.physical_keycode == KEY_ESCAPE:
			seen += 1


## The controls when the sections started (Settings.bindable_actions), for _nothing_left_behind.


func _picture(hud: Hud, player: Node) -> void:
	var ui = hud.ui
	var bg := ColorRect.new()
	bg.color = Color(0.45, 0.55, 0.35)
	bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	bg.show_behind_parent = true
	hud.get_child(0).add_child(bg)
	hud.get_child(0).move_child(bg, 0)
	ui.model.set_inventory_slots([["transport-belt", 50], ["iron-plate", 7], ["coal", 20]], 80)
	ui.model.handle({"t": "cq", "pr": 300, "l": [[1, "iron-gear-wheel", 3, 0], [2, "transport-belt", 2, 0]]})
	ui.model.pin(0, "transport-belt")
	ui.model.pin(1, "inserter")
	ui.toggle_inventory()
	click_main(ui, 1)
	hud.set_health(120, 250)
	hud.set_mining(60)
	hud.show_message("Out of reach")
	ui._hover_at = get_viewport().get_visible_rect().size * Vector2(0.5, 0.35)
	ui._hover()
	ui.cursor.over_world_too = true  # no world here to say whether a ghost shows
	await get_tree().create_timer(0.5).timeout
	await RenderingServer.frame_post_draw
	get_viewport().get_texture().get_image().save_png(OS.get_cmdline_user_args()[-1])


## Another mod's planet: its icon from the bridge's graphics list (here the fixture mod's) on the
## space map, the platform panel and the statistics, and below a platform once the solar system
## (`smap`) says it is a planet (a platform also stops at places that aren't, such as the edge).


func _all_texts(node: Node) -> Array:
	var out: Array = []
	for child in node.find_children("*", "", true, false):
		if child is Label:
			out.append((child as Label).text)
		elif child is Button:
			out.append((child as Button).text)
	return out


## The child of `parent` that holds `node` (itself, when it is one).


func _alt_sequences() -> void:
	# The layouts alone, in tiles from the machine's centre (x right, y down).
	var asm_row := ["m", 0, 0.7, 0.5, 4, 2, 1.1, -0.1]
	var near := func(got: Array, want: Array) -> bool:
		if got.size() != want.size():
			return false
		for i in got.size():
			if absf(float(got[i]) - float(want[i])) > 0.001:
				return false
		return true
	var four: Array = AltOverlay.sequence_cells(4, asm_row)
	var xs: Array = four.map(func(c): return (c[0] as Vector2).x)
	var on_row := func(c) -> bool:
		return is_equal_approx((c[0] as Vector2).y, 0.7) and is_equal_approx(float(c[1]), 0.5)
	check(four.size() == 4 and near.call(xs, [-0.825, -0.275, 0.275, 0.825]) and four.all(on_row),
		"K1: four modules in an assembling machine 3: one row 0.7 tiles below its centre, 0.55 apart, 0.5 tiles each: %s" % [four])
	var box := Rect2(-1.5, -1.5, 3, 3)
	var lab_packs := ["l", 0, 0, 0.5, 6, 2, 0.909, -0.1]
	var lab_mods := ["m", 0, 0.9, 0.5, 4, 2, 1.1, -0.1]
	var packs: Array = AltOverlay.sequence_cells(7, lab_packs)
	var mods: Array = AltOverlay.sequence_cells(2, lab_mods)
	var rects: Array[Rect2] = []
	for c in packs + mods:
		rects.append(Rect2((c[0] as Vector2) - Vector2(c[1], c[1]) * 0.5, Vector2(c[1], c[1])))
	var inside := rects.all(func(r: Rect2): return box.encloses(r))
	var pack_bottom := 0.0
	for i in 7:
		pack_bottom = maxf(pack_bottom, rects[i].end.y)
	check(packs.size() == 7 and is_equal_approx((packs[0][0] as Vector2).y, -0.1) and is_equal_approx((packs[5][0] as Vector2).y, -0.1)
		and is_equal_approx((packs[6][0] as Vector2).x, 0.0) and absf((packs[6][0] as Vector2).y - (-0.1 + 0.4545)) < 0.001
		and absf((packs[0][0] as Vector2).x + 2.5 * 0.4545) < 0.001,
		"K2: a lab's seven packs: six in the first row lifted 0.1, the seventh centred under them, 0.4545 apart: %s" % [packs])
	check(inside and pack_bottom < rects[7].position.y and is_equal_approx((mods[0][0] as Vector2).y, 0.9),
		"K2: the lab's packs and its modules' row under them fit in its 3 x 3 without overlapping: %.3f < %.3f" % [pack_bottom, rects[7].position.y])
	var base_lab: Array = AltOverlay.sequence_cells(7, ["l", 0, 0, 0.5, 4, 2, 0.909, -0.1])
	check(near.call(base_lab.slice(4).map(func(c): return (c[0] as Vector2).x), [-0.4545, 0.0, 0.4545]),
		"K2: the base game's lab, four a row: the last three centred")
	check(AltOverlay.sequence_cells(9, asm_row).size() == 8
		and (AltOverlay.sequence_cells(1, asm_row)[0][0] as Vector2).is_equal_approx(Vector2(0, 0.7)),
		"K1: no more than a row's icons times its rows; one alone on the shift")
	# Drawn: from above, the rows round each machine's centre on the screen, its own icon by ids.
	var holder := Node3D.new()
	add_child(holder)
	var w := WorldMirror.new()
	holder.add_child(w)
	w.protos.add_entities([[21, "assembling-machine-3", "assembling-machine", -1.5, -1.5, 1.5, 1.5, 150, 150, 150, 3, 3],
		[22, "lab", "lab", -1.5, -1.5, 1.5, 1.5, 150, 150, 150, 3, 3],
		[23, "beacon", "beacon", -1.5, -1.5, 1.5, 1.5, 150, 150, 150, 3, 3]])
	w.chunks[Vector2i.ZERO] = ChunkView.new()
	w._add([960, 21, 5 * 256 + 128, 5 * 256 + 128, 0, {"ai": ["recipe", "iron-gear-wheel"]}])
	w._add([961, 22, 12 * 256 + 128, 5 * 256 + 128, 0])
	w._add([962, 23, 19 * 256 + 128, 5 * 256 + 128, 0])
	var gs := GDScript.new()
	gs.source_code = "extends Node3D\nvar world\nvar rig\nvar camera: Camera3D\nvar first_person := false\nvar hovered\nvar eprops := {}\n"
	gs.reload()
	var rig: Node3D = gs.new()
	rig.camera = Camera3D.new()
	rig.add_child(rig.camera)
	holder.add_child(rig)
	var fake_player: Node3D = gs.new()
	fake_player.world = w
	fake_player.rig = rig
	var fake_model: Node3D = gs.new()  # only its eprops are read
	fake_model.eprops = {21: {"x": {"ids": [0, -0.3, 1], "isq": [asm_row]}}, 22: {"x": {"isq": [lab_mods, lab_packs]}},
		23: {"x": {"isq": [["m", 0, 0, 0.5, 2, 2, 1.1, -0.3]]}}}
	var overlay := AltOverlay.new()
	overlay.model = fake_model
	overlay.player = fake_player
	overlay.on = true
	add_child(overlay)
	rig.camera.position = Vector3(12.5, 40, 5.5)
	rig.camera.look_at(Vector3(12.5, 0, 5.5), Vector3(0, 0, -1))
	var turns_before: int = Bridge.alt_contents
	Bridge.set_alt_contents(true)
	var seven: Array = ["automation-science-pack", "logistic-science-pack", "military-science-pack", "chemical-science-pack",
		"production-science-pack", "utility-science-pack", "space-science-pack"]
	w.handle({"t": "am", "g": Bridge.alt_contents, "l": [[960, ["speed-module-3", ["speed-module-3", "rare"], "productivity-module-3",
		"productivity-module-3"]], [961, ["speed-module", "speed-module"], seven], [962, ["speed-module-3", "speed-module-3"]]]})
	w.handle({"t": "am", "g": Bridge.alt_contents + 5, "l": [[961]]})
	alt_collect(overlay)
	check(overlay.drawn == 1 + 4 + 9 and (w.alt_machines_now().get(961, []) as Array).size() == 2,
		"K1, K2: the recipe, four modules, seven packs and two modules drawn; the beacon's not while the mouse is off it: %d" % overlay.drawn)
	var anchor := func(x: float) -> Vector2:
		return rig.camera.unproject_position(Vector3(x, Visuals.height_for(w.protos.entity(21)), 5.5))
	var module_rects: Array = overlay._icons.get(Kit.item_icon("productivity-module-3"), [])
	var recipe_rects: Array = overlay._icons.get(Kit.item_icon("iron-gear-wheel"), [])
	var asm_at: Vector2 = anchor.call(5.5)
	var ok_rows := module_rects.size() == 2 and recipe_rects.size() == 1
	if ok_rows:
		var m0: Rect2 = module_rects[0]
		var rc: Rect2 = recipe_rects[0]
		# Tiles as drawn: the recipe icon is ICON_TILES across (held to its 8-80 px, the rows with it).
		var per_tile: float = rc.size.x / AltOverlay.ICON_TILES
		ok_rows = absf((m0.get_center().y - asm_at.y) / per_tile - 0.7) < 0.05 and absf(m0.size.x / per_tile - 0.5) < 0.05 \
			and absf((rc.get_center().y - asm_at.y) / per_tile + 0.3) < 0.05 and rc.end.y < m0.position.y
	check(ok_rows, "K1: on the screen the modules' row sits 0.7 tiles under the machine's centre, its recipe 0.3 over it (ids), apart: %s %s" % [module_rects, recipe_rects])
	var rare := Slot.quality_icon("rare")
	check(rare == null or (overlay._marks.get(rare, []) as Array).size() == 1,
		"K1: a rare module carries its quality's mark (when the install has the picture)")
	fake_player.hovered = w.entities[962]
	alt_collect(overlay)
	check(overlay.drawn == 1 + 4 + 9 + 2, "K1: the beacon's modules with the mouse on it, as Factorio 2.1 draws them: %d" % overlay.drawn)
	fake_player.hovered = null
	rig.first_person = true
	rig.camera.position = Vector3(12.5, 1.6, 14)
	rig.camera.look_at(Vector3(12.5, 1.0, 5.5))
	alt_collect(overlay)
	var shown_quads := overlay._quads.filter(func(q): return q.visible)
	check(overlay.drawn == 1 + 4 + 9 and shown_quads.size() == overlay.drawn + overlay._marks_3d,
		"K1, K2: first person draws them as depth-tested quads (C9), quality marks besides: %d %d" % [overlay.drawn, shown_quads.size()])
	rig.first_person = false
	rig.camera.position = Vector3(12.5, 40, 5.5)
	rig.camera.look_at(Vector3(12.5, 0, 5.5), Vector3(0, 0, -1))
	w.handle({"t": "am", "g": Bridge.alt_contents, "l": [[960], [961, 0, seven.slice(0, 2)]]})
	alt_collect(overlay)
	var cleared := overlay.drawn
	Bridge.set_alt_contents(false)
	alt_collect(overlay)
	check(cleared == 1 + 2 and overlay.drawn == 1 and w.alt_machines_now().is_empty(),
		"K1, K2: [unit] clears a machine's icons, 0 leaves a lab its packs alone, Alt-mode off draws none of them: %d %d" % [cleared, overlay.drawn])
	if turns_before > 0:
		Bridge.set_alt_contents(true)
	overlay.on = false
	overlay._process(0.0)
	overlay.queue_free()
	holder.queue_free()
	# Batch 3 C6: Fluid-input-only assembler omits spare output arrow (both from fb and fc, and turns 'b' into inward arrow).
	var fb_c6 := {"fb": [[0, -1, 0, "i"], [0, 1, 8, "o"]]}
	var arr_in_fb: Array = AltArrowsScript.arrows_for("assembling-machine", fb_c6, Vector2(5.5, 5.5), 0, 1, [])
	var fluid_in_fb := arr_in_fb.filter(func(a: Array) -> bool: return int(a[0]) == AltArrowsScript.FLUID or int(a[0]) == AltArrowsScript.FLUID_BOTH)
	var fc_c6 := [[0, -1, 0, "i", "water"], [0, 1, 8, "o", ""]]
	var arr_in_fc: Array = AltArrowsScript.arrows_for("assembling-machine", fb_c6, Vector2(5.5, 5.5), 0, 1, fc_c6)
	var fluid_in_fc := arr_in_fc.filter(func(a: Array) -> bool: return int(a[0]) == AltArrowsScript.FLUID or int(a[0]) == AltArrowsScript.FLUID_BOTH)
	var arr_both_as_in: Array = AltArrowsScript.arrows_for("assembling-machine", {"fb": [[0, -1, 0, "b"]]}, Vector2(5.5, 5.5), 0, 1, [[0, -1, 0, "b", "water"]])
	check(fluid_in_fb.size() == 1 and (fluid_in_fb[0][2] as Vector2).is_equal_approx(Vector2(0, 1))
		and fluid_in_fc.size() == 1 and (fluid_in_fc[0][2] as Vector2).is_equal_approx(Vector2(0, 1))
		and arr_both_as_in.any(func(a: Array) -> bool: return int(a[0]) == AltArrowsScript.FLUID and (a[2] as Vector2).is_equal_approx(Vector2(0, 1)))
		and not arr_both_as_in.any(func(a: Array) -> bool: return int(a[0]) == AltArrowsScript.FLUID_BOTH),
		"C6: fluid-input-only assembler (fa=1) omits spare output arrow and converts 'b' to inward arrow: fb=%s fc=%s both=%s" % [fluid_in_fb, fluid_in_fc, arr_both_as_in])


## K1's leftover: Alt-mode draws an ammo turret's ammo and a locomotive's fuel, one icon a filled
## slot, where the prototype's icons_positioning puts them (2.1's gun turret: its ammo a quarter tile
## over its centre, two a row; its locomotive: its fuel 0.3 under, three a row). A locomotive is a
## mover: its icons are drawn where it is drawn now and go with it. --alt-ammo-fuel=off draws neither.


func _alt_stock() -> void:
	var ammo_row := ["a", 0, -0.25, 0.5, 2, 1, 1.1, -0.1]
	var fuel_row := ["f", 0, 0.3, 0.5, 3, 4, 1.1, -0.1]
	var one: Array = AltOverlay.sequence_cells(1, ammo_row)
	var two: Array = AltOverlay.sequence_cells(2, ammo_row)
	check(one.size() == 1 and (one[0][0] as Vector2).is_equal_approx(Vector2(0, -0.25)) and is_equal_approx(float(one[0][1]), 0.5)
		and two.size() == 2 and absf((two[0][0] as Vector2).x + 0.275) < 0.001 and absf((two[1][0] as Vector2).x - 0.275) < 0.001
		and AltOverlay.sequence_cells(3, ammo_row).size() == 2,
		"K1: a gun turret's ammo: one kind 0.25 tiles over its centre at half a tile, two side by side, never a third: %s %s" % [one, two])
	var three: Array = AltOverlay.sequence_cells(3, fuel_row)
	check(three.size() == 3 and three.all(func(c): return is_equal_approx((c[0] as Vector2).y, 0.3))
		and absf((three[0][0] as Vector2).x + 0.55) < 0.001 and absf((three[2][0] as Vector2).x - 0.55) < 0.001,
		"K1: a locomotive's three fuel slots: one row 0.3 tiles under its centre: %s" % [three])
	var holder := Node3D.new()
	add_child(holder)
	var w := WorldMirror.new()
	holder.add_child(w)
	w.protos.add_entities([[31, "gun-turret", "ammo-turret", -1.0, -1.0, 1.0, 1.0, 150, 150, 150, 2, 2],
		[32, "locomotive", "locomotive", -1.0, -3.0, 1.0, 3.0, 150, 150, 150, 2, 6],
		[33, "cargo-wagon", "cargo-wagon", -1.0, -3.0, 1.0, 3.0, 150, 150, 150, 2, 6]])
	w.chunks[Vector2i.ZERO] = ChunkView.new()
	w._add([970, 31, 6 * 256, 6 * 256, 0])
	w._add([971, 31, 10 * 256, 6 * 256, 0])
	var trains := MoverLayer.new()
	trains.protos = w.protos
	holder.add_child(trains)
	trains.handle({"t": "mv", "k": 1, "l": [[980, 32, 16 * 256, 6 * 256, 0]]})
	trains._process(1.0 / 60.0)
	var gs := GDScript.new()
	gs.source_code = "extends Node3D\nvar world\nvar rig\nvar camera: Camera3D\nvar first_person := false\nvar hovered\nvar movers\nvar eprops := {}\n"
	gs.reload()
	var rig: Node3D = gs.new()
	rig.camera = Camera3D.new()
	rig.add_child(rig.camera)
	holder.add_child(rig)
	var fake_player: Node3D = gs.new()
	fake_player.world = w
	fake_player.rig = rig
	fake_player.movers = trains
	var fake_model: Node3D = gs.new()  # only its eprops are read
	fake_model.eprops = {31: {"x": {"isq": [ammo_row]}}, 32: {"x": {"isq": [fuel_row]}}, 33: {"x": {"isq": [["c", 0, 0, 0.5, 4, 1, 1.1, -0.1]]}}}
	var overlay := AltOverlay.new()
	overlay.model = fake_model
	overlay.player = fake_player
	overlay.on = true
	add_child(overlay)
	rig.camera.position = Vector3(11, 40, 6)
	rig.camera.look_at(Vector3(11, 0, 6), Vector3(0, 0, -1))
	var turns_before: int = Bridge.alt_contents
	var loco_icons_before: bool = Bridge.loco_fuel_icons
	Bridge.loco_fuel_icons = true  # the old way (--loco-fuel-icons=on); off by default, checked below
	Bridge.set_alt_contents(true)
	w.handle({"t": "am", "g": Bridge.alt_contents, "l": [[970, 0, ["firearm-magazine"]], [980, 0, ["coal", ["wood", "rare"]]]]})
	alt_collect(overlay)
	var ammo_rects: Array = overlay._icons.get(Kit.item_icon("firearm-magazine"), [])
	var coal_rects: Array = overlay._icons.get(Kit.item_icon("coal"), [])
	var wood_rects: Array = overlay._icons.get(Kit.item_icon("wood"), [])
	check(overlay.drawn == 3 and ammo_rects.size() == 1 and coal_rects.size() == 1 and wood_rects.size() == 1,
		"K1: the loaded turret's magazine and the locomotive's two fuels drawn, nothing over the empty turret: %d" % overlay.drawn)
	var turret_at: Vector2 = rig.camera.unproject_position(Vector3(6, Visuals.height_for(w.protos.entity(31)), 6))
	var loco_3d: Vector3 = trains.position_of(980)
	var loco_at: Vector2 = rig.camera.unproject_position(loco_3d + Vector3(0, Visuals.height_for(w.protos.entity(32)), 0))
	var placed := ammo_rects.size() == 1 and coal_rects.size() == 1 and wood_rects.size() == 1
	if placed:
		var a: Rect2 = ammo_rects[0]
		var c: Rect2 = coal_rects[0]
		var d: Rect2 = wood_rects[0]
		# A cell is half a tile across: twice its side is a tile on the screen.
		var per_tile: float = a.size.x / 0.5
		placed = absf(a.get_center().x - turret_at.x) < 1.0 and absf((a.get_center().y - turret_at.y) / per_tile + 0.25) < 0.05 \
			and absf((c.get_center().y - loco_at.y) / per_tile - 0.3) < 0.05 and absf((d.get_center().y - loco_at.y) / per_tile - 0.3) < 0.05 \
			and absf((c.get_center().x - loco_at.x) / per_tile + 0.275) < 0.05 and absf((d.get_center().x - loco_at.x) / per_tile - 0.275) < 0.05
	check(placed, "K1: on the screen the ammo sits 0.25 tiles over the turret's centre, the fuel 0.3 under the locomotive's, side by side: %s %s %s (turret %s, locomotive %s)"
		% [ammo_rects, coal_rects, wood_rects, turret_at, loco_at])
	var rare := Slot.quality_icon("rare")
	check(rare == null or (overlay._marks.get(rare, []) as Array).size() == 1, "K1: rare fuel carries its quality's mark (when the install has the picture)")
	# The locomotive drives on: its icons go with it.
	var before_x: float = (coal_rects[0] as Rect2).get_center().x if coal_rects.size() == 1 else 0.0
	for i in 40:
		trains.handle({"t": "mv", "k": 2 + i, "l": [[980, 32, (16 * 256) + 26 * (i + 1), 6 * 256, 0]]})
		trains._process(1.0 / 60.0)
	alt_collect(overlay)
	coal_rects = overlay._icons.get(Kit.item_icon("coal"), [])
	var moved: Vector3 = trains.position_of(980)
	var moved_at: Vector2 = rig.camera.unproject_position(moved + Vector3(0, Visuals.height_for(w.protos.entity(32)), 0))
	check(moved.x > loco_3d.x + 1.0 and coal_rects.size() == 1 and (coal_rects[0] as Rect2).get_center().x > before_x + 1.0
		and absf(((coal_rects[0] as Rect2).get_center().x - moved_at.x) / ((coal_rects[0] as Rect2).size.x / 0.5) + 0.275) < 0.05,
		"K1: the fuel icons follow the locomotive as it is drawn (%.2f -> %.2f tiles): %s" % [loco_3d.x, moved.x, coal_rects])
	# First person: depth-tested quads, as the machines' rows.
	rig.first_person = true
	rig.camera.position = Vector3(11, 1.6, 16)
	rig.camera.look_at(Vector3(11, 1.0, 6))
	alt_collect(overlay)
	var shown_quads := overlay._quads.filter(func(q): return q.visible)
	check(overlay.drawn == 3 and shown_quads.size() == overlay.drawn + overlay._marks_3d,
		"K1: first person draws them as quads too: %d %d" % [overlay.drawn, shown_quads.size()])
	rig.first_person = false
	rig.camera.position = Vector3(11, 40, 6)
	rig.camera.look_at(Vector3(11, 0, 6), Vector3(0, 0, -1))
	# The switch: neither drawn, whatever the bridge sent.
	AltOverlay.ammo_fuel = false
	alt_collect(overlay)
	var off_drawn := overlay.drawn
	AltOverlay.ammo_fuel = true
	alt_collect(overlay)
	check(off_drawn == 0 and overlay.drawn == 3, "K1: --alt-ammo-fuel=off draws no ammo or fuel, as before: %d, on %d" % [off_drawn, overlay.drawn])
	# Wagon items (owner): a cargo wagon's kinds in one row of half-tile cells, following it; the locomotive's fuel
	# gone unless --loco-fuel-icons=on.
	trains.handle({"t": "mv", "k": 60, "l": [[981, 33, 16 * 256, 12 * 256, 0]]})
	trains._process(1.0 / 60.0)
	w.handle({"t": "am", "g": Bridge.alt_contents, "l": [[981, 0, ["iron-plate", "coal", "stone"]]]})
	alt_collect(overlay)
	var plate_rects: Array = overlay._icons.get(Kit.item_icon("iron-plate"), [])
	var wagon_3d: Vector3 = trains.position_of(981)
	var wagon_at: Vector2 = rig.camera.unproject_position(wagon_3d + Vector3(0, Visuals.height_for(w.protos.entity(33)), 0))
	check(plate_rects.size() == 1 and absf(((plate_rects[0] as Rect2).get_center().x - wagon_at.x) / ((plate_rects[0] as Rect2).size.x / 0.5) + 0.55) < 0.05
		and absf((plate_rects[0] as Rect2).get_center().y - wagon_at.y) < 1.0 and overlay.drawn == 6,
		"wagon items: a cargo wagon's three kinds drawn in a row over it (with the 3 already there): %d %s at %s" % [overlay.drawn, plate_rects, wagon_at])
	Bridge.loco_fuel_icons = false
	alt_collect(overlay)
	check(overlay.drawn == 4 and not overlay._icons.has(Kit.item_icon("wood")) and (overlay._icons.get(Kit.item_icon("iron-plate"), []) as Array).size() == 1,
		"wagon items: with --loco-fuel-icons off (default) the locomotive's fuel icons are gone, the wagon's stay: %d" % overlay.drawn)
	Bridge.loco_fuel_icons = true
	trains.remove(981)
	# A turret that ran out is cleared; the locomotive gone from the movers takes its icons with it.
	w.handle({"t": "am", "g": Bridge.alt_contents, "l": [[970], [971, 0, [["piercing-rounds-magazine", "rare"]]]]})
	alt_collect(overlay)
	var swapped := overlay.drawn == 3 and (overlay._icons.get(Kit.item_icon("piercing-rounds-magazine"), []) as Array).size() == 1 \
		and not overlay._icons.has(Kit.item_icon("firearm-magazine"))
	trains.remove(980)
	alt_collect(overlay)
	check(swapped and trains.proto_id_of(980) == 0 and overlay.drawn == 1,
		"K1: [unit] clears a turret out of ammo, another's shows; a locomotive that left takes its icons: %d" % overlay.drawn)
	Bridge.loco_fuel_icons = loco_icons_before
	Bridge.set_alt_contents(false)
	if turns_before > 0:
		Bridge.set_alt_contents(true)
	overlay.on = false
	overlay._process(0.0)
	overlay.queue_free()
	holder.queue_free()


## The owner: "the alt crafting items are stacked backwards, should be closest first not highest": in
## the angled view a north-south line of assemblers' recipe icons overlapped up the screen with the
## farthest drawn in front. Where Alt-mode's icons overlap, the one nearest the camera is drawn last
## (in front): recipes, a lab's two rows of packs (its lower row over the upper) and a turret's ammo
## before it, in the angled view, Factorio's view zoomed out (orthographic, icons held at their 8
## pixels) and first person (quads nearer the camera). --alt-icon-order=old: in the order found.


func _alt_icon_order() -> void:
	var holder := Node3D.new()
	add_child(holder)
	var w := WorldMirror.new()
	holder.add_child(w)
	w.protos.add_entities([[41, "assembling-machine-2", "assembling-machine", -1.5, -1.5, 1.5, 1.5, 150, 150, 150, 3, 3],
		[42, "lab", "lab", -1.5, -1.5, 1.5, 1.5, 150, 150, 150, 3, 3],
		[43, "gun-turret", "ammo-turret", -1.0, -1.0, 1.0, 1.0, 150, 150, 150, 2, 2]])
	w.chunks[Vector2i.ZERO] = ChunkView.new()
	# The assemblers south first: found first, so the old order draws the farthest last, on top.
	for k in 5:
		w._add([990 + k, 41, 20 * 256 + 128, (17 - 3 * k) * 256 + 128, 0, {"ai": ["recipe", "logistic-science-pack"]}])
	w._add([996, 42, 12 * 256 + 128, 5 * 256 + 128, 0])
	w._add([997, 43, 12 * 256 + 128, 7 * 256, 0])
	var gs := GDScript.new()
	gs.source_code = "extends Node3D\nvar world\nvar rig\nvar camera: Camera3D\nvar first_person := false\nvar hovered\nvar movers\nvar eprops := {}\n"
	gs.reload()
	var rig: Node3D = gs.new()
	rig.camera = Camera3D.new()
	rig.add_child(rig.camera)
	holder.add_child(rig)
	var fake_player: Node3D = gs.new()
	fake_player.world = w
	fake_player.rig = rig
	var fake_model: Node3D = gs.new()  # only its eprops are read
	fake_model.eprops = {42: {"x": {"isq": [["l", 0, 0, 0.5, 4, 2, 0.909, -0.1]]}},
		43: {"x": {"isq": [["a", 0, -0.25, 0.5, 2, 1, 1.1, -0.1]]}}}
	var overlay := AltOverlay.new()
	overlay.model = fake_model
	overlay.player = fake_player
	overlay.on = true
	add_child(overlay)
	var turns_before: int = Bridge.alt_contents
	Bridge.set_alt_contents(true)
	var six: Array = ["automation-science-pack", "logistic-science-pack", "military-science-pack", "chemical-science-pack",
		"production-science-pack", "utility-science-pack"]
	# The turret first, the lab after: the old order draws the lab's packs (behind) over its ammo.
	w.handle({"t": "am", "g": Bridge.alt_contents, "l": [[997, 0, ["firearm-magazine"]], [996, 0, six]]})
	# [overlapping pairs of icons at different depths, those drawn with the farther one in front].
	var judge := func() -> Array:
		alt_collect(overlay)
		var icons := overlay.paint_list().filter(func(e): return e[0] == "i")
		var pairs := 0
		var wrong := 0
		for a in icons.size():
			for b in range(a + 1, icons.size()):
				var ra: Rect2 = icons[a][2]
				var rb: Rect2 = icons[b][2]
				if not ra.intersects(rb):
					continue
				var da: float = icons[a][3]
				var db: float = icons[b][3]
				if absf(da - db) > 0.01:
					pairs += 1
					if db > da:  # b drawn after a but farther off
						wrong += 1
		return [pairs, wrong]
	# The lab's lower row over its upper: drawn after it (one machine, one depth: the order found).
	var rows_ok := func() -> bool:
		var icons := overlay.paint_list().filter(func(e): return e[0] == "i")
		var top_at := -1
		var low_at := -1
		for i in icons.size():
			if icons[i][1] == Kit.item_icon("automation-science-pack"):
				top_at = i
			elif icons[i][1] == Kit.item_icon("production-science-pack"):
				low_at = i
		return top_at >= 0 and low_at > top_at
	var views := {
		"angled": func() -> void:
			rig.camera.projection = Camera3D.PROJECTION_PERSPECTIVE
			rig.camera.position = Vector3(16, 6, 24)
			rig.camera.look_at(Vector3(16, 1, 7)),
		"Factorio's view zoomed out": func() -> void:
			rig.camera.projection = Camera3D.PROJECTION_ORTHOGONAL
			rig.camera.size = 260.0
			var pitch := deg_to_rad(48.0)
			rig.camera.position = Vector3(16, 0, 10) + Vector3(0, sin(pitch), cos(pitch)) * 100.0
			rig.camera.look_at(Vector3(16, 0, 10)),
	}
	var cap_before: int = AltOverlay.layer_cap
	for run in ["angled", "Factorio's view zoomed out", "angled, over the layering cap", "Factorio's view zoomed out, over the layering cap"]:
		var view := str(run).trim_suffix(", over the layering cap")
		# Over the cap: one list farthest first, no layers.
		AltOverlay.layer_cap = 0 if run != view else cap_before
		(views[view] as Callable).call()
		AltOverlay.icon_order = true
		var got: Array = judge.call()
		var lab_rows: bool = rows_ok.call()
		# The layers kept for an unchanged view and icons give the same order.
		var kept_same: bool = overlay.paint_list() == (func() -> Array:
			alt_collect(overlay)
			return overlay.paint_list()).call()
		# The turret's ammo overlaps the lab's packs behind it, and is drawn after them.
		var ammo_over := false
		var icons := overlay.paint_list().filter(func(e): return e[0] == "i")
		for i in icons.size():
			if icons[i][1] != Kit.item_icon("firearm-magazine"):
				continue
			for j in i:
				if six.any(func(n): return Kit.item_icon(n) == icons[j][1]) and (icons[i][2] as Rect2).intersects(icons[j][2]):
					ammo_over = true
		AltOverlay.icon_order = false
		var old: Array = judge.call()
		AltOverlay.icon_order = true
		check(int(got[0]) >= 4 and int(got[1]) == 0 and lab_rows and ammo_over and kept_same and overlay.drawn == 5 + 6 + 1
			and overlay._flat == (run != view),
			"alt icon order, %s: where icons overlap the nearer is drawn in front (%d overlapping pairs, %d the wrong way), the lab's lower row after its upper (%s), the turret's ammo over the lab's packs (%s), kept alike (%s)"
			% [run, got[0], got[1], lab_rows, ammo_over, kept_same])
		check(int(old[1]) > 0, "alt icon order, %s: --alt-icon-order=old draws a farther icon over a nearer one (%d of %d), as the owner saw"
			% [run, old[1], old[0]])
	AltOverlay.layer_cap = cap_before
	# First person: quads, which Godot's transparent pass sorts by the distance from the camera less
	# each one's sorting_offset (perspective; renderer_rd's _fill_render_list): a machine's lower row
	# sorts nearer than its upper, looking level at the lab and from below looking up over it.
	rig.camera.projection = Camera3D.PROJECTION_PERSPECTIVE
	rig.first_person = true
	var lab_quads := func() -> Array:
		alt_collect(overlay)
		var top_q: MeshInstance3D = null
		var low_q: MeshInstance3D = null
		for q: MeshInstance3D in overlay._quads:
			if not q.visible:
				continue
			var tex = (q.material_override as ShaderMaterial).get_shader_parameter("icon")
			if tex == Kit.item_icon("automation-science-pack"):
				top_q = q
			elif tex == Kit.item_icon("production-science-pack"):
				low_q = q
		if top_q == null or low_q == null:
			return [-1.0, -1.0]
		var sorted_at := func(q: MeshInstance3D) -> float:
			return rig.camera.global_position.distance_to(q.global_position) - q.sorting_offset
		return [sorted_at.call(top_q), sorted_at.call(low_q)]
	var fp_views := {"level": [Vector3(12.5, 1.6, 14), Vector3(12.5, 1.0, 5.5)],
		"looking up over the icons": [Vector3(12.5, 0.3, 8), Vector3(12.5, 6.0, 4.0)]}
	var old_wrong := 0
	for v in fp_views:
		rig.camera.position = fp_views[v][0]
		rig.camera.look_at(fp_views[v][1])
		var fp: Array = lab_quads.call()
		AltOverlay.icon_order = false
		var fp_old: Array = lab_quads.call()
		AltOverlay.icon_order = true
		if float(fp_old[1]) >= float(fp_old[0]):
			old_wrong += 1
		check(float(fp[1]) > 0.0 and float(fp[1]) < float(fp[0]) - 0.0005,
			"alt icon order, first person, %s: the lab's lower row sorts nearer the camera than its upper, so drawn in front: %s (old %s)"
			% [v, fp, fp_old])
	check(old_wrong > 0, "alt icon order, first person: --alt-icon-order=old sorts the upper row in front from below (%d view)" % old_wrong)
	rig.first_person = false
	Bridge.set_alt_contents(false)
	if turns_before > 0:
		Bridge.set_alt_contents(true)
	overlay.on = false
	overlay._process(0.0)
	overlay.queue_free()
	holder.queue_free()


## Alt-mode's icon order (testing agent): the layers kept for an unchanged view must follow every change
## of the icons (a recipe changed, two recipes swapped, a machine built or mined, a chest's contents, a
## module's quality) and of the camera (a small move), drawing exactly this frame's icons, as a fresh
## layering would; over the layering cap (a big base in Factorio's view zoomed out) nothing is missing
## and the nearer still in front; first person looking down from above, the lab's lower row in front.


func _alt_icon_order_kept() -> void:
	var holder := Node3D.new()
	add_child(holder)
	var w := WorldMirror.new()
	holder.add_child(w)
	w.protos.add_entities([[41, "assembling-machine-2", "assembling-machine", -1.5, -1.5, 1.5, 1.5, 150, 150, 150, 3, 3],
		[42, "lab", "lab", -1.5, -1.5, 1.5, 1.5, 150, 150, 150, 3, 3],
		[9, "wooden-chest", "container", -0.35, -0.35, 0.35, 0.35, 150, 120, 80, 1, 1]])
	for cx in range(-1, 3):
		for cy in range(-1, 3):
			w.chunks[Vector2i(cx, cy)] = ChunkView.new()
	for k in 5:
		w._add([1990 + k, 41, 20 * 256 + 128, (17 - 3 * k) * 256 + 128, 0, {"ai": ["recipe", "logistic-science-pack"]}])
	w._add([1996, 42, 12 * 256 + 128, 5 * 256 + 128, 0])
	w._add([1998, 9, 20 * 256 + 128, 19 * 256 + 128, 0])
	var gs := GDScript.new()
	gs.source_code = "extends Node3D\nvar world\nvar rig\nvar camera: Camera3D\nvar first_person := false\nvar hovered\nvar movers\nvar eprops := {}\n"
	gs.reload()
	var rig: Node3D = gs.new()
	rig.camera = Camera3D.new()
	rig.add_child(rig.camera)
	holder.add_child(rig)
	var fake_player: Node3D = gs.new()
	fake_player.world = w
	fake_player.rig = rig
	var fake_model: Node3D = gs.new()
	fake_model.eprops = {42: {"x": {"isq": [["l", 0, 0, 0.5, 4, 2, 0.909, -0.1], ["m", 0, 0.9, 0.5, 4, 2, 1.1, -0.1]]}}}
	var overlay := AltOverlay.new()
	overlay.model = fake_model
	overlay.player = fake_player
	overlay.on = true
	add_child(overlay)
	var turns_before: int = Bridge.alt_contents
	Bridge.set_alt_contents(true)
	AltOverlay.icon_order = true
	var cap_before: int = AltOverlay.layer_cap
	w.handle({"t": "am", "g": Bridge.alt_contents, "l": [[1996, [["speed-module", "rare"]], ["automation-science-pack", "logistic-science-pack"]]]})
	w.handle({"t": "ac", "g": Bridge.alt_contents, "l": [[1998, "stone"]]})
	rig.camera.projection = Camera3D.PROJECTION_PERSPECTIVE
	rig.camera.position = Vector3(16, 6, 24)
	rig.camera.look_at(Vector3(16, 1, 7))
	# The icons drawn, as [texture, rect] sorted, against this frame's own (overlay._e_*), and against a
	# fresh layering of the same frame: kept layers must draw neither stale nor missing icons.
	var drawn_set := func() -> Array:
		var out := []
		for e in overlay.paint_list():
			if e[0] == "i" or e[0] == "m":
				out.append("%s %d %s" % [e[0], (e[1] as Texture2D).get_instance_id(), e[2]])
		out.sort()
		return out
	var frame_set := func() -> Array:
		var out := []
		for i in overlay._e_tex.size():
			out.append("i %d %s" % [overlay._e_tex[i].get_instance_id(), overlay._e_rect[i]])
			if overlay._e_mark[i] != null:
				out.append("m %d %s" % [(overlay._e_mark[i] as Texture2D).get_instance_id(), overlay._e_mark_rect[i]])
		out.sort()
		return out
	var kept_matches := func(what: String) -> void:
		alt_collect(overlay)
		var kept: Array = overlay.paint_list()
		var kept_set: Array = drawn_set.call()
		var mine: Array = frame_set.call()
		overlay._layers_key = []
		alt_collect(overlay)
		var fresh: Array = overlay.paint_list()
		check(kept_set == mine and kept == fresh and not mine.is_empty(),
			"alt icon order, kept layers after %s: this frame's icons drawn (%d), none stale or missing, as a fresh layering (%s)"
			% [what, mine.size(), kept == fresh])
	alt_collect(overlay)
	alt_collect(overlay)
	kept_matches.call("nothing changed")
	w._add([1992, 41, 20 * 256 + 128, 11 * 256 + 128, 0, {"ai": ["recipe", "automation-science-pack"]}])
	alt_collect(overlay)  # a frame between, so the next is judged against kept layers
	kept_matches.call("a recipe changed")
	w._add([1991, 41, 20 * 256 + 128, 14 * 256 + 128, 0, {"ai": ["recipe", "automation-science-pack"]}])
	w._add([1992, 41, 20 * 256 + 128, 11 * 256 + 128, 0, {"ai": ["recipe", "logistic-science-pack"]}])
	alt_collect(overlay)
	kept_matches.call("two recipes swapped between neighbours")
	w._add([1999, 41, 20 * 256 + 128, 20 * 256 + 128, 0, {"ai": ["recipe", "electronic-circuit"]}])
	kept_matches.call("a machine built")
	w._remove(1993)
	kept_matches.call("a machine mined")
	w.handle({"t": "ac", "g": Bridge.alt_contents, "l": [[1998, "coal"]]})
	kept_matches.call("a chest's contents changed")
	w.handle({"t": "am", "g": Bridge.alt_contents, "l": [[1996, [["speed-module", "epic"]], ["automation-science-pack", "logistic-science-pack"]]]})
	kept_matches.call("a module's quality changed")
	rig.camera.position += Vector3(0.01, 0, 0)
	kept_matches.call("the camera moved a hundredth of a tile")
	# Over the cap for real: a big base of machines in Factorio's view zoomed out, icons held at their
	# smallest so most overlap. Every icon drawn, and none behind a farther one.
	var recipes := ["iron-gear-wheel", "electronic-circuit", "copper-cable", "transport-belt", "inserter", "pipe"]
	var unit := 3000
	for gx in 30:
		for gy in 30:
			w._add([unit, 41, (gx * 3 - 30) * 256 + 128, (gy * 3 - 30) * 256 + 128, 0, {"ai": ["recipe", recipes[unit % recipes.size()]]}])
			unit += 1
	rig.camera.projection = Camera3D.PROJECTION_ORTHOGONAL
	rig.camera.size = 260.0
	var pitch := deg_to_rad(48.0)
	rig.camera.position = Vector3(16, 0, 10) + Vector3(0, sin(pitch), cos(pitch)) * 100.0
	rig.camera.look_at(Vector3(16, 0, 10))
	alt_collect(overlay)  # the icons loaded from the install first
	var icons := overlay.paint_list().filter(func(e): return e[0] == "i")
	var wrong := 0
	var pairs := 0
	for a in icons.size():
		var ra: Rect2 = icons[a][2]
		for b in range(a + 1, icons.size()):
			if absf(float(icons[a][3]) - float(icons[b][3])) > 0.01 and ra.intersects(icons[b][2]):
				pairs += 1
				if float(icons[b][3]) > float(icons[a][3]):
					wrong += 1
	check(overlay._flat and icons.size() == overlay._e_tex.size() and icons.size() >= 900 and pairs > 100 and wrong == 0,
		"alt icon order, %d icons over the layering cap (%d): every one drawn (%d), %d overlapping pairs, %d the wrong way"
		% [overlay._e_tex.size(), AltOverlay.layer_cap, icons.size(), pairs, wrong])
	# Cost (printed, headless): a frame's collect with the order made again (walking), kept (standing)
	# and the old order, in Factorio's view zoomed out (most icons overlap) and the angled view.
	var timed := func(rebuild: bool) -> float:
		var total := 0
		for k in 5:
			if rebuild:
				overlay._layers_key = []
			var t0 := Time.get_ticks_usec()
			alt_collect(overlay)
			total += Time.get_ticks_usec() - t0
		return total / 5000.0
	for cap in [cap_before, 100000]:
		AltOverlay.layer_cap = cap
		for v in ["zoomed out", "angled"]:
			if v == "angled":
				rig.camera.projection = Camera3D.PROJECTION_PERSPECTIVE
				rig.camera.position = Vector3(16, 25, 45)
				rig.camera.look_at(Vector3(16, 0, 5))
			else:
				rig.camera.projection = Camera3D.PROJECTION_ORTHOGONAL
				rig.camera.position = Vector3(16, 0, 10) + Vector3(0, sin(pitch), cos(pitch)) * 100.0
				rig.camera.look_at(Vector3(16, 0, 10))
			alt_collect(overlay)
			var made: float = timed.call(true)
			var kept: float = timed.call(false)
			AltOverlay.icon_order = false
			var old: float = timed.call(false)
			AltOverlay.icon_order = true
			print("alt icon order cost (headless, %s, %d icons, cap %d, %s): collect %.2f ms with the order made, %.2f kept, %.2f old"
				% [v, overlay._e_tex.size(), cap, "flat" if overlay._flat else "%d layers" % overlay._layers_used, made, kept, old])
	# The same in a 1920 x 1080 window, Factorio's view at the furthest default zoom (140) and further
	# (260), with fewer machines in view: the layering's cost grows with how many icons overlap.
	var window_before := get_window().size
	get_window().size = Vector2i(1920, 1080)
	AltOverlay.layer_cap = 100000
	for keep in [909, 600, 300]:
		for u in range(3000 + keep, unit):
			w._remove(u)
		for size in [140.0, 260.0]:
			rig.camera.projection = Camera3D.PROJECTION_ORTHOGONAL
			rig.camera.size = size
			rig.camera.position = Vector3(16, 0, 10) + Vector3(0, sin(pitch), cos(pitch)) * 100.0
			rig.camera.look_at(Vector3(16, 0, 10))
			alt_collect(overlay)
			var made: float = timed.call(true)
			var kept: float = timed.call(false)
			AltOverlay.icon_order = false
			var old: float = timed.call(false)
			AltOverlay.icon_order = true
			print("alt icon order cost (headless, %s, Factorio's view size %d, %d icons, %d layers): collect %.2f ms with the order made, %.2f kept, %.2f old"
				% [overlay.get_viewport_rect().size, size, overlay._e_tex.size(), overlay._layers_used, made, kept, old])
	# Quality marks: a farther icon's mark must not be drawn over a nearer icon that covers it. The
	# grid's assemblers get a rare module each (a module row, its mark) and are looked at zoomed out.
	fake_model.eprops[41] = {"x": {"isq": [["m", 0, 0.7, 0.5, 4, 2, 1.1, -0.1]]}}
	# The mark's picture is the install's (Slot.quality_icon): without one (CI) a stand-in, so the
	# marks are still made and their order checked.
	var mark_standin := Slot.quality_icon("rare") == null
	if mark_standin:
		var img := Image.create(8, 8, false, Image.FORMAT_RGBA8)
		img.fill(Color(0.2, 0.5, 1.0))
		Slot._quality_icons["rare"] = ImageTexture.create_from_image(img)
	var with_modules := []
	for u in range(3000, 3000 + 300):
		with_modules.append([u, [["speed-module", "rare"]]])
	w.handle({"t": "am", "g": Bridge.alt_contents, "l": with_modules})
	rig.camera.size = 260.0
	rig.camera.position = Vector3(16, 0, 10) + Vector3(0, sin(pitch), cos(pitch)) * 100.0
	rig.camera.look_at(Vector3(16, 0, 10))
	var marks_over := func() -> int:
		overlay._layers_key = []
		alt_collect(overlay)
		# --alt-incremental builds at most ALT_VIEW_BUDGET_USEC of chunks in view a frame: settle first.
		for _f in 50:
			if not overlay._inc_view_left:
				break
			alt_collect(overlay)
		var list: Array = overlay.paint_list()
		var owner_depth := {}
		for i in overlay._e_tex.size():
			if overlay._e_mark[i] != null:
				owner_depth[overlay._e_mark_rect[i]] = overlay._e_depth[i]
		var bad := 0
		for pm in list.size():
			if list[pm][0] != "m":
				continue
			var d: float = owner_depth.get(list[pm][2], -1.0)
			for pi in pm:
				if list[pi][0] == "i" and float(list[pi][3]) < d - 0.01 and (list[pm][2] as Rect2).intersects(list[pi][2]):
					bad += 1
					break
		return bad
	for cap in [100000, cap_before]:
		AltOverlay.layer_cap = cap
		var bad: int = marks_over.call()
		var marks := overlay.paint_list().filter(func(e): return e[0] == "m").size()
		if cap != cap_before:
			check(marks >= 300 and bad == 0, "alt icon order, layered: no quality mark drawn over a nearer icon (%d of %d marks)" % [bad, marks])
		else:
			# Printed, not checked: over the cap the marks are all drawn last (a testing note for the coder).
			print("alt icon order, over the layering cap (%d icons, flat %s): %d of %d quality marks drawn over a nearer icon"
				% [overlay._e_tex.size(), overlay._flat, bad, marks])
	fake_model.eprops.erase(41)
	if mark_standin:
		Slot._quality_icons.erase("rare")
	get_window().size = window_before
	rig.camera.projection = Camera3D.PROJECTION_ORTHOGONAL
	rig.camera.position = Vector3(16, 0, 10) + Vector3(0, sin(pitch), cos(pitch)) * 100.0
	rig.camera.look_at(Vector3(16, 0, 10))
	AltOverlay.layer_cap = cap_before
	for u in range(3000, unit):
		w._remove(u)
	# First person from above, looking down on the lab: its lower row still sorts in front.
	rig.camera.projection = Camera3D.PROJECTION_PERSPECTIVE
	rig.first_person = true
	rig.camera.position = Vector3(12.5, 9.0, 9.0)
	rig.camera.look_at(Vector3(12.5, 1.0, 5.5))
	alt_collect(overlay)
	var top_q: MeshInstance3D = null
	var low_q: MeshInstance3D = null
	var module_q: MeshInstance3D = null
	for q: MeshInstance3D in overlay._quads:
		if not q.visible:
			continue
		var tex = (q.material_override as ShaderMaterial).get_shader_parameter("icon")
		if tex == Kit.item_icon("automation-science-pack"):
			top_q = q
		elif tex == Kit.item_icon("logistic-science-pack"):
			low_q = q
		elif tex == Kit.item_icon("speed-module"):
			module_q = q
	var sorted_at := func(q: MeshInstance3D) -> float:
		return rig.camera.global_position.distance_to(q.global_position) - q.sorting_offset
	check(top_q != null and low_q != null and float(sorted_at.call(low_q)) < float(sorted_at.call(top_q)),
		"alt icon order, first person from above: the lab's second pack (after its first) sorts nearer the camera: %s / %s"
		% [sorted_at.call(top_q) if top_q != null else -1.0, sorted_at.call(low_q) if low_q != null else -1.0])
	if top_q != null and module_q != null:
		print("alt icon order, first person from above: the lab's first pack sorts at %.9f, its module row (another row, below) at %.9f"
			% [sorted_at.call(top_q), sorted_at.call(module_q)])
	rig.first_person = false
	Bridge.set_alt_contents(false)
	if turns_before > 0:
		Bridge.set_alt_contents(true)
	overlay.on = false
	overlay._process(0.0)
	overlay.queue_free()
	holder.queue_free()


func _alt_robot_items() -> void:
	var holder := Node3D.new()
	add_child(holder)
	var w := WorldMirror.new()
	holder.add_child(w)
	w.protos.add_items([[1, "iron-plate"]])
	w.protos.add_entities([[5, "logistic-robot", "logistic-robot", -0.2, -0.2, 0.2, 0.2, 1, 1, 1, 1, 1]])
	var movers := MoverLayer.new()
	movers.protos = w.protos
	movers.eprops = {5: {"x": {"spd": 0.05, "low": 0.2}}}
	holder.add_child(movers)
	movers.handle_robots({"t": "rb", "k": 100, "part": 1, "parts": 1, "p": 20, "sm": 1000,
		"u": [800, 5, 100, 12 * 256, 5 * 256, 20 * 256, 5 * 256, 0, 0, 250, 8]})
	movers._process(1.0 / 60.0)

	var gs := GDScript.new()
	gs.source_code = "extends Node3D\nvar world\nvar rig\nvar camera: Camera3D\nvar first_person := false\nvar hovered\nvar movers\nvar remote_fog\n"
	gs.reload()
	var rig: Node3D = gs.new()
	rig.camera = Camera3D.new()
	rig.add_child(rig.camera)
	holder.add_child(rig)
	rig.camera.position = Vector3(12.5, 25.0, 15.0)
	rig.camera.look_at(Vector3(12.5, 1.5, 5.0), Vector3(0, 1, 0))

	var fake_player: Node3D = gs.new()
	fake_player.world = w
	fake_player.rig = rig
	fake_player.movers = movers

	var ui_m := UiModel.new()
	ui_m.handle({"t": "rc", "l": [800, 1, 4], "q": [800, "rare"]})
	var rc_entry: Variant = ui_m.robot_cargo.get(800)
	check(rc_entry is Dictionary and int((rc_entry as Dictionary).get("item_id", 0)) == 1
		and int((rc_entry as Dictionary).get("count", 0)) == 4
		and str((rc_entry as Dictionary).get("quality", "")) == "rare"
		and ui_m.robot_cargo_rev > 0,
		"UiModel parses rc with item_id, count, quality, and increments robot_cargo_rev: %s" % [rc_entry])

	var mark_standin := false
	if Slot.quality_icon("rare") == null:
		var qimg := Image.create(4, 4, false, Image.FORMAT_RGBA8)
		qimg.fill(Color.CYAN)
		Slot._quality_icons["rare"] = ImageTexture.create_from_image(qimg)
		mark_standin = true

	var overlay := AltOverlay.new()
	overlay.model = ui_m
	overlay.player = fake_player
	overlay.on = true
	add_child(overlay)
	overlay._process(1.0 / 60.0)
	alt_collect(overlay)
	var paint := overlay.paint_list()
	var has_mark := paint.any(func(e): return e[0] == "m")
	check(overlay.drawn >= 1 and has_mark,
		"AltOverlay draws carried item icon and quality mark for flying robot: drawn=%d mark=%s" % [overlay.drawn, has_mark])

	var rq_before := overlay.redraws_queued
	for _i in 10:
		movers._process(1.0 / 60.0)
	overlay._process(1.0 / 60.0)
	check(overlay.redraws_queued > rq_before,
		"AltOverlay queues live redraw when robot carrying cargo moves: %d -> %d" % [rq_before, overlay.redraws_queued])

	AltOverlay.robot_items = false
	alt_collect(overlay)
	check(overlay.drawn == 0, "AltOverlay hides carried robot icons when --alt-robot-items=off: drawn=%d" % overlay.drawn)
	AltOverlay.robot_items = true

	rig.first_person = true
	rig.camera.position = Vector3(12.5, 4.0, 9.0)
	rig.camera.look_at(Vector3(12.5, 1.5, 5.0))
	alt_collect(overlay)
	check(overlay.drawn >= 1, "AltOverlay 3D path places quad for carried robot item: drawn=%d" % overlay.drawn)
	rig.first_person = false

	ui_m.handle({"t": "rc", "l": []})
	alt_collect(overlay)
	check(overlay.drawn == 0, "AltOverlay clears robot cargo icons when empty rc arrives: drawn=%d" % overlay.drawn)

	if mark_standin:
		Slot._quality_icons.erase("rare")
	overlay.on = false
	overlay._process(0.0)
	overlay.queue_free()
	holder.queue_free()


## Turrets (turrets.gd) from the mod's turret states: folded until a target comes, raised at
## Factorio's preparing_speed, turned at its rotation_speed, shots no faster than the cooldown, a
## laser's beam, folded again after the target has gone.


## Factorio's GUI clicks (ui_sounds.gd, --ui-clicks): style.lua read with parents, type defaults, `{}`
## for none and a switch's button sub-style; then real controls of the in-game windows clicked through
## the hook with a recording player: a tab plays gui-tab, an item-group tab gui-square-button-large, a recipe slot the inventory-slot-button sound
## at its 0.6, an inventory slot nothing, a right click nothing, a checkbox once even with its code's
## own call, the close X the tool button; a menu's Back back_button's (gui-click), not gui-back; chat
## and players' console sounds; old/off silent. Then, with the install there, the real style.lua's.
func _ui_clicks(hud: Hud) -> void:
	var ui = hud.ui
	var US: GDScript = load("res://scripts/ui/factorio/ui_sounds.gd")
	var SB: GDScript = load("res://scripts/fx/sound_bank.gd")
	ui.close_all()
	var fake := "data:extend({\n  {\n    type = \"gui-style\",\n    name = \"default\",\n    button =\n    {\n      type = \"button_style\",\n      -- a comment with a { brace\n      left_click_sound = \"__core__/sound/gui-click.ogg\"\n    },\n    slot =\n    {\n      type = \"button_style\",\n      parent = \"button\",\n      default_graphical_set = { base = {position = {0, 0}, size = 80} },\n      left_click_sound = { filename = \"__core__/sound/gui-inventory-slot-button.ogg\", volume = 0.6 }\n    },\n    slot_button = { type = \"button_style\", parent = \"slot\" },\n    red_slot_button = { type = \"button_style\", parent = \"slot_button\" },\n    inventory_slot = { type = \"button_style\", parent = \"slot\", left_click_sound = {} },\n    back_button = { type = \"button_style\", parent = \"dialog_button\" },\n    dialog_button = { type = \"button_style\", font = \"x\" },\n    frame_action_button = { type = \"button_style\", left_click_sound = {{ filename = \"__core__/sound/gui-tool-button.ogg\", volume = 1 }} },\n    tab = { type = \"tab_style\", left_click_sound = \"__core__/sound/gui-tab.ogg\" },\n    filter_group_tab = { type = \"button_style\", left_click_sound = { filename = \"__core__/sound/gui-square-button-large.ogg\" } },\n    checkbox = { type = \"checkbox_style\", left_click_sound = { filename = \"__core__/sound/gui-checkbox-click.ogg\" } },\n    switch =\n    {\n      type = \"switch_style\",\n      default_background = {position = {0, 96}, size = {64, 32}},\n      button = { type = \"button_style\", left_click_sound = { filename = \"__core__/sound/gui-switch.ogg\", volume = 0.7 } }\n    },\n    dropdown = { type = \"dropdown_style\", opened_sound = { filename = \"__core__/sound/gui-dropdown-open.ogg\" } }\n  }\n})\n"
	var parsed: Dictionary = US.parse(fake)
	check(parsed.size() == 13 and parsed["slot"]["parent"] == "button" and parsed["inventory_slot"]["click"] == {}
		and parsed["slot"]["click"] == {"path": "core/sound/gui-inventory-slot-button.ogg", "volume": 0.6}
		and parsed["switch"]["click"] == {"path": "core/sound/gui-switch.ogg", "volume": 0.7}
		and parsed["frame_action_button"]["click"]["path"] == "core/sound/gui-tool-button.ogg"
		and not parsed["slot_button"].has("click") and parsed["dropdown"]["opened"]["path"] == "core/sound/gui-dropdown-open.ogg",
		"ui clicks: style.lua's styles, parents and sounds read (a brace in a comment, {} none, {{...}}, a switch's button): %s" % [parsed.keys()])
	# The hook's table from the made-up file, whatever the install has.
	US.reset()
	US._styles = parsed
	US._loaded_from = SB.data_dir()
	check(US.style_sound("red_slot_button") == {"path": "core/sound/gui-inventory-slot-button.ogg", "volume": 0.6}
		and US.style_sound("back_button")["path"] == "core/sound/gui-click.ogg" and US.style_sound("inventory_slot").is_empty()
		and US.style_sound("nonexistent").is_empty(),
		"ui clicks: through parents (red_slot_button -> slot), a parentless style's type default (back_button -> dialog_button -> button), {} none")
	var heard: Array = []
	var was_player: Callable = US.player
	US.player = func(s: Dictionary) -> void: heard.append(s)
	var was_mode := str(US.mode)
	US.mode = "on"
	var frame_end := func() -> void:
		await get_tree().process_frame
		await get_tree().process_frame
	var files := func() -> Array:
		return heard.map(func(s: Dictionary) -> String: return str(s.get("path", s.get("utility", ""))).get_file())
	var before := int(US.played)
	ui.toggle_inventory()
	await frame_end.call()
	var tab: Button = null
	var group_tab: Button = null
	var close_x: Button = null
	var inv_slot: Button = null
	var stack: Array = [ui.window]
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		if n is Button:
			var v := str((n as Button).theme_type_variation)
			if v == "FTab" and str(n.name) == "CraftingTab":  # the window's Crafting / Logistics tabs: Factorio's tab
				tab = n
			elif v == "FFrameAction" and close_x == null and n.is_visible_in_tree():
				close_x = n
			elif v == "FSlot" and str(n.get("slot_role")) == "main" and inv_slot == null and n.is_visible_in_tree():
				inv_slot = n
		if n.get_script() == CraftingPanelScript and group_tab == null:
			# The crafting groups' tab as crafting_panel.gd makes it (the test's model has one group: none shown).
			group_tab = n.call("_tab", "logistics")
			ui.add_child(group_tab)
		stack.append_array(n.get_children())
	var recipe: Node = null  # any recipe slot (red or not: red_slot_button inherits slot_button; the sections before change the recipes)
	stack = [ui.window]
	while not stack.is_empty() and recipe == null:
		var n: Node = stack.pop_back()
		if n is Button and n.has_meta("recipe") and str((n as Button).theme_type_variation) in ["FSlotButton", "FRedSlotButton"] and not n.is_queued_for_deletion():
			recipe = n
		stack.append_array(n.get_children())
	check(tab != null and group_tab != null and group_tab.has_meta("_ui_click_hooked") and close_x != null and inv_slot != null and recipe != null and recipe.has_meta("_ui_click_hooked")
		and tab.has_meta("_ui_click_hooked"), "ui clicks: the character window's tab, frame action X, inventory and recipe slots are hooked: %s" % [
		[tab, group_tab, close_x, inv_slot, recipe, recipe.has_meta("_ui_click_hooked") if recipe != null else null, US._roots]])
	if tab == null or group_tab == null or close_x == null or inv_slot == null or recipe == null:
		US.player = was_player
		US.mode = was_mode
		US.reset()
		return
	tab.pressed.emit()
	await frame_end.call()
	check(files.call() == ["gui-tab.ogg"], "ui clicks: a tab plays gui-tab: %s" % [heard])
	heard.clear()
	recipe.pressed.emit()
	await frame_end.call()
	check(heard.size() == 1 and str(heard[0].get("path")).ends_with("gui-inventory-slot-button.ogg") and is_equal_approx(float(heard[0].get("volume")), 0.6),
		"ui clicks: a recipe slot plays gui-inventory-slot-button at 0.6: %s" % [heard])
	heard.clear()
	inv_slot.pressed.emit()
	await frame_end.call()
	check(heard.is_empty(), "ui clicks: an inventory slot plays no click (inventory_slot's {}): %s" % [heard])
	var right := InputEventMouseButton.new()
	right.button_index = MOUSE_BUTTON_RIGHT
	right.pressed = true
	recipe.gui_input.emit(right)
	recipe.pressed.emit()
	await frame_end.call()
	check(heard.is_empty(), "ui clicks: a right click on a recipe slot plays no click: %s" % [heard])
	var left := InputEventMouseButton.new()
	left.button_index = MOUSE_BUTTON_LEFT
	left.pressed = true
	recipe.gui_input.emit(left)
	heard.clear()
	close_x.pressed.emit()
	await frame_end.call()
	check(files.call() == ["gui-tool-button.ogg"], "ui clicks: the frame action X plays gui-tool-button: %s" % [heard])
	heard.clear()
	var box := CheckBox.new()
	box.pressed.connect(func() -> void: Sfx.play_ui("gui-checkbox-click"))  # as the menus' own code does
	ui.add_child(box)
	box.pressed.emit()
	box.toggled.emit(true)
	await frame_end.call()
	check(files.call() == ["gui-checkbox-click.ogg"], "ui clicks: a checkbox plays once, not twice (its code's own call merged): %s" % [heard])
	heard.clear()
	var silent := Button.new()
	silent.set_meta("ui_click", "")
	var own := Button.new()
	own.set_meta("ui_click", "utility:list_box_click")
	ui.add_child(silent)
	ui.add_child(own)
	silent.pressed.emit()
	await frame_end.call()
	own.pressed.emit()
	await frame_end.call()
	check(heard == [{"utility": "list_box_click"}], "ui clicks: a control opts out or names its own: %s" % [heard])
	heard.clear()
	var sw = load("res://scripts/ui/factorio/switch.gd").new()
	ui.add_child(sw)
	sw.pick("right")
	await frame_end.call()
	check(heard == [{"path": "core/sound/gui-switch.ogg", "volume": 0.7}], "ui clicks: a switch plays its button's gui-switch at 0.7: %s" % [heard])
	heard.clear()
	# A menu's Back (menu_kit.gd's dialog row) with the menus' own gui-back call: back_button's sound.
	var back := Button.new()
	back.theme_type_variation = "FBackButton"
	back.pressed.connect(func() -> void: Sfx.play_ui("gui-back"))
	ui.add_child(back)
	back.pressed.emit()
	await frame_end.call()
	check(files.call() == ["gui-click.ogg"], "ui clicks: a menu's Back plays back_button's gui-click, not gui-back: %s" % [heard])
	heard.clear()
	Sfx.play_ui("gui-back")  # alone (a key): through the table too
	await frame_end.call()
	check(files.call() == ["gui-click.ogg"], "ui clicks: an explicit gui-back alone plays back_button's: %s" % [heard])
	heard.clear()
	# Chat and the players' console lines.
	var m = ui.model
	US._players_seen = false  # the sections before may have had players of their own
	m.handle({"t": "chat", "from": "someone", "text": "hello"})
	m.handle({"t": "pl", "me": 1, "l": [[1, "me", 1, 0, 0, 0, 0, "nauvis", 0, 0, ""], [2, "other", 0, 0, 0, 0, 0, "nauvis", 0, 0, ""]]})
	m.handle({"t": "pl", "me": 1, "l": [[1, "me", 1, 0, 0, 0, 0, "nauvis", 0, 0, ""], [2, "other", 1, 0, 0, 0, 0, "nauvis", 0, 0, ""]]})
	m.handle({"t": "pl", "me": 1, "l": [[1, "me", 1, 0, 0, 0, 0, "nauvis", 0, 0, ""], [2, "other", 0, 0, 0, 0, 0, "nauvis", 0, 0, ""]]})
	check(files.call() == ["console_message", "console_player_joined", "console_player_left"],
		"ui clicks: a chat line, a player joining and leaving play the console sounds: %s" % [heard])
	heard.clear()
	m.console_line("[technology=automation] researched")  # the game's own line: no sender, its own sounds elsewhere
	await frame_end.call()
	check(heard.is_empty(), "ui clicks: the game's own console line (no sender) plays no console_message: %s" % [heard])
	check(int(US.played) > before, "ui clicks: the in-game clicks counted rise from %d to %d" % [before, US.played])
	heard.clear()
	US.mode = "old"
	tab.pressed.emit()
	check(not US.takes("gui-click"), "ui clicks: --ui-clicks=old leaves the menus' own calls to Sfx")
	await frame_end.call()
	US.mode = "off"
	recipe.pressed.emit()
	check(US.takes("gui-back"), "ui clicks: --ui-clicks=off silences the menus' own calls too")
	m.handle({"t": "chat", "from": "someone", "text": "hello"})
	await frame_end.call()
	check(heard.is_empty(), "ui clicks: old and off play nothing in the windows: %s" % [heard])
	US.mode = "on"
	heard.clear()
	if is_instance_valid(group_tab):  # last: picking a group may rebuild the recipe slots
		group_tab.pressed.emit()
		await frame_end.call()
	check(files.call() == ["gui-square-button-large.ogg"], "ui clicks: an item-group tab plays filter_group_tab's gui-square-button-large: %s" % [heard])
	for c in [box, silent, own, sw, back, group_tab]:
		c.queue_free()
	ui.close_all()
	# The player's install's own style.lua, when it is there.
	US.reset()
	if SB.data_dir() != "" and FileAccess.file_exists(SB.data_dir().path_join(US.FILE)):
		check(US.style_sound("slot_button") == {"path": "core/sound/gui-inventory-slot-button.ogg", "volume": 0.6}
			and US.style_sound("inventory_slot").is_empty() and US.style_sound("tool_equip_ammo_slot").is_empty()
			and US.style_sound("back_button")["path"] == "core/sound/gui-click.ogg"
			and US.style_sound("frame_action_button")["path"] == "core/sound/gui-tool-button.ogg"
			and US.style_sound("tab")["path"] == "core/sound/gui-tab.ogg" and US.style_sound("technology_slot")["path"] == "core/sound/gui-square-button-large.ogg"
			and US.style_sound("filter_group_tab")["path"] == "core/sound/gui-square-button-large.ogg"
			and US.style_sound("switch") == {"path": "core/sound/gui-switch.ogg", "volume": 0.7}
			and US.style_sound("slider")["path"] == "core/sound/gui-slider.ogg" and US.opened_sound("dropdown")["path"] == "core/sound/gui-dropdown-open.ogg",
			"ui clicks: the install's style.lua gives Factorio's sounds (slot_button 0.6, inventory/weapon slots none, back_button gui-click...)")
		for v: String in US.VARIATIONS:
			var st := str(US.VARIATIONS[v])
			check(st.begins_with("utility:") or US._styles.has(st), "ui clicks: %s's style %s is in the install's style.lua" % [v, st])
	else:
		print("ui clicks: no Factorio install, its style.lua not checked")
	US.player = was_player
	US.mode = was_mode


class AnswerPicker extends Node:
	var answer := Callable()
	var opened := Callable()

	func choose(types: Array, cb: Callable) -> void:
		answer = cb
		if opened.is_valid():
			opened.call(types, cb)


static func _all_slots(n: Node) -> Array:
	var out: Array = []
	if n.has_signal(&"clicked") and n is Control:
		out.append(n)
	for c in n.get_children():
		out.append_array(_all_slots(c))
	return out
