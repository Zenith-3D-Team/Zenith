extends Node
## QOL E2 and E5 on the client. E2: Factorio's "Toggle entity" control (unbound, Factorio's name and
## config.ini key) sends `toggle_entity` for the entity or rolling stock under the mouse, nothing with
## --toggle-entity=off. E5: `phist` gives tooltips their "Base mod › Space Age" line (items, recipes,
## technologies, Factoriopedia's slots and page, the hovered entity's panel), none for the base mod's
## own or with "Show mod owners in tooltips" off; Factoriopedia's "Show unresearched" asks the save's
## choice on opening, sends the new one when pressed, and hides what `plock` lists.
##   godot --headless --audio-driver Dummy --path client res://tests/qol_entity_e_test.tscn

const ModOwners := preload("res://scripts/ui/factorio/mod_owners.gd")
const Factoriopedia := preload("res://scripts/ui/factorio/factoriopedia.gd")
const UiModel := preload("res://scripts/ui/factorio/ui_model.gd")
const Slot := preload("res://scripts/ui/factorio/slot.gd")
const TechSlot := preload("res://scripts/ui/factorio/tech_slot.gd")
const CraftingPanel := preload("res://scripts/ui/factorio/crafting_panel.gd")
const EntityInfo := preload("res://scripts/ui/factorio/entity_info.gd")
const Controls := preload("res://scripts/player/controls.gd")
const ControlsInfo := preload("res://scripts/menu/controls_info.gd")
const FactorioKeys := preload("res://scripts/player/factorio_keys.gd")
const FactorioSettings := preload("res://scripts/menu/factorio_settings.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const PlayerInput := preload("res://scripts/player/player_input.gd")
const WorldMirror := preload("res://scripts/world/world.gd")
const ChunkView := preload("res://scripts/world/chunk_view.gd")
const TestEnv := preload("res://tests/test_env.gd")
const Kit := preload("res://scripts/ui/factorio/kit.gd")

var fails := 0


func check(ok: bool, what: String) -> void:
	print(("ok   " if ok else "FAIL ") + what)
	if not ok:
		fails += 1


func _ready() -> void:
	TestEnv.isolate("qol-entity-e-test")
	_run.call_deferred()


## Every label's text under a node, in order.
func _texts(node: Node, out: Array = []) -> Array:
	if node is Label:
		out.append((node as Label).text)
	for c in node.get_children():
		_texts(c, out)
	return out


## The first label coloured as the mod owners' line under a node, or null.
func _owner_label(node: Node) -> Label:
	if node is Label and (node as Label).has_theme_color_override("font_color") \
			and (node as Label).get_theme_color("font_color") == ModOwners.COLOR:
		return node
	for c in node.get_children():
		var l := _owner_label(c)
		if l != null:
			return l
	return null


func _sent(kind: String) -> Array:
	var out: Array = []
	for text in Bridge.capture:
		var cmd: Variant = JSON.parse_string(str(text))
		if cmd is Dictionary and str(cmd.get("t", "")) == kind:
			out.append(cmd)
	return out


func _run() -> void:
	var capture_was = Bridge.capture
	var bind_was: int = Bridge.bind_error
	Bridge.capture = []
	Bridge.bind_error = OK
	_toggle_entity()
	_mod_owners()
	await _pedia()
	Bridge.capture = capture_was
	Bridge.bind_error = bind_was
	ModOwners.enabled_override = -1
	# The panels' icons are read on worker threads (Kit.icon_into): done before quitting (else a crash on quit).
	for i in 600:
		Kit.poll_icons()
		if Kit._icon_jobs.is_empty():
			break
		await get_tree().process_frame
	TestEnv.clean()
	print("FAILS: %d" % fails)
	get_tree().quit(1 if fails else 0)


func _toggle_entity() -> void:
	var entry: Array = []
	for e in Controls.LIST:
		if e[0] == "toggle_entity":
			entry = e
	check(entry.size() == 2 and (entry[1] as Array).is_empty(), "E2: a toggle_entity control, unbound by default as Factorio's")
	check(FactorioKeys.ACTIONS.get("toggle-entity") == "toggle_entity", "E2: Factorio's toggle-entity key (config.ini) binds it")
	check(ControlsInfo.name_of("toggle_entity") == "Toggle entity", "E2: Settings → Controls names it as Factorio does: %s" % ControlsInfo.name_of("toggle_entity"))
	var world := WorldMirror.new()
	world.protos.add_entities([[5, "constant-combinator", "constant-combinator", -0.35, -0.35, 0.35, 0.35, 120, 90, 60, 1, 1]])
	world.chunks[Vector2i.ZERO] = ChunkView.new()
	world._add([71, 5, 3 * 256 + 128, 2 * 256 + 128, 0])
	var input := PlayerInput.new()
	input.world = world
	Bridge.capture.clear()
	input.hovered = null
	input._toggle_entity()
	check(_sent("toggle_entity").is_empty(), "E2: nothing under the mouse, nothing sent")
	input.hovered = world.entities[71]
	input._toggle_entity()
	var got := _sent("toggle_entity")
	check(got.size() == 1 and int(got[0]["u"]) == 71 and int(got[0]["p"]) == 5 and int(got[0]["x"]) == 3 * 256 + 128 and int(got[0]["y"]) == 2 * 256 + 128,
		"E2: over a combinator it sends toggle_entity with the entity's unit, prototype and place: %s" % [got])
	var was := PlayerInput.toggle_entity_on
	PlayerInput.toggle_entity_on = false
	Bridge.capture.clear()
	input._toggle_entity()
	check(_sent("toggle_entity").is_empty(), "E2: --toggle-entity=off: the key does nothing")
	PlayerInput.toggle_entity_on = was
	input.free()
	world.free()


func _mod_owners() -> void:
	check(bool(Settings.DEFAULTS["interface"].get(ModOwners.SETTING, false)) and FactorioSettings.MAP.get("interface/show-mod-owners-in-tooltips") == ["interface", ModOwners.SETTING, "bool"],
		"E5: \"Show mod owners in tooltips\" is on by default and follows Factorio's config.ini")
	var vals := FactorioSettings.values_from("[interface]\nshow-mod-owners-in-tooltips=false\n")
	check(vals.get("interface", {}).get(ModOwners.SETTING) == false, "E5: ... turned off there, off here: %s" % [vals])
	ModOwners.enabled_override = 1
	# As the bridge sends it (mod_owners.lua; two parts, an empty table for "nothing changed" as table_to_json writes it).
	ModOwners.handle({"t": "phist", "part": 1, "parts": 2, "l": [["base", ["space-age"], "entity", ["assembling-machine-2"]],
		["space-age", {}, "item", ["tungsten-plate", "foundry"]]]})
	check(ModOwners.owners.is_empty(), "E5: phist is taken once its last part is in")
	ModOwners.handle({"t": "phist", "part": 2, "parts": 2, "l": [["base", ["quality", "space-age"], "recipe", ["iron-gear-wheel"]],
		["space-age", {}, "technology", ["foundry"]], ["space-age", {}, "entity", ["foundry"]]]})
	ModOwners._titles = {"base": "Base mod", "space-age": "Space Age", "quality": "Quality"}
	check(ModOwners.text("entity", "assembling-machine-2") == "Base mod › Space Age" and ModOwners.text("item", "tungsten-plate") == "Space Age"
		and ModOwners.text("recipe", "iron-gear-wheel") == "Base mod › Quality › Space Age",
		"E5: the mod that made it, then those that changed it: %s | %s" % [ModOwners.text("entity", "assembling-machine-2"), ModOwners.text("recipe", "iron-gear-wheel")])
	check(ModOwners.text("item", "iron-plate") == "" and ModOwners.text("entity", "iron-chest") == "", "E5: the base mod's own unchanged things have no line")
	var lead := ModOwners.lead("item", "tungsten-plate", [["Stack size: 50"]])
	check(lead.size() == 2 and lead[0] == ["Space Age", "", ModOwners.COLOR] and lead[1] == ["Stack size: 50"], "E5: the line goes first, in Factorio's blue: %s" % [lead])
	var plain := [["Stack size: 50"]]
	check(ModOwners.lead("item", "iron-plate", plain) == plain, "E5: nothing to say, the lines as they were")
	ModOwners._titles = {}
	if ModOwners.LocaleNames.localise(["?", ["mod-name.space-age"]]) != "":
		check(ModOwners.title_of("space-age") == "Space Age" and ModOwners.title_of("base") == "Base mod",
			"E5: with Factorio's install, the mods' locale names them: %s, %s" % [ModOwners.title_of("base"), ModOwners.title_of("space-age")])
	ModOwners._titles = {"base": "Base mod", "space-age": "Space Age", "quality": "Quality"}

	var slot := Slot.new()
	slot.item = "tungsten-plate"
	slot.set_tip("Tungsten plate", [["Stack size: 50"]])
	var box: Control = slot._make_custom_tooltip("")
	check(box != null and _texts(box).has("Space Age") and _owner_label(box) != null, "E5: an item slot's tooltip has the line: %s" % [_texts(box) if box != null else []])
	var recipe_lines := CraftingPanel.recipe_tip_lines(UiModel.new(), {"name": "iron-gear-wheel", "ingredients": [["iron-plate", 2]], "products": [["iron-gear-wheel", 1]], "energy": 0.5}, false)
	check(not recipe_lines.is_empty() and str(recipe_lines[0][0]) == "Base mod › Quality › Space Age", "E5: a recipe tooltip starts with it: %s" % [recipe_lines.slice(0, 2)])
	var tech := TechSlot.new()
	tech.tech = "foundry"
	var tbox: Control = tech._make_custom_tooltip("")
	check(_texts(tbox).has("Space Age"), "E5: a technology's tooltip has it: %s" % [_texts(tbox)])
	ModOwners.enabled_override = 0
	var off_box: Control = slot._make_custom_tooltip("")
	check(not _texts(off_box).has("Space Age") and ModOwners.text("entity", "assembling-machine-2") == "",
		"E5: \"Show mod owners in tooltips\" off (or --mod-owners=off): no line")
	ModOwners.enabled_override = 1
	for c in [box, tbox, off_box]:
		c.free()
	slot.free()
	tech.free()

	# The hovered entity's panel: the line first under the title.
	var world := WorldMirror.new()
	world.protos.add_entities([[7, "foundry", "assembling-machine", -2.4, -2.4, 2.4, 2.4, 120, 90, 60, 5, 5],
		[8, "iron-chest", "container", -0.35, -0.35, 0.35, 0.35, 120, 90, 60, 1, 1]])
	world.chunks[Vector2i.ZERO] = ChunkView.new()
	world._add([81, 7, 10 * 256, 10 * 256, 0])
	world._add([82, 8, 2 * 256 + 128, 2 * 256 + 128, 0])
	var stand := GDScript.new()
	stand.source_code = "extends Node\nvar world\nvar combat\n"
	stand.reload()
	var p: Node = stand.new()
	p.world = world
	add_child(p)
	var pack_was: bool = EntityInfo.show_pack
	EntityInfo.show_pack = false  # no model pack symbol: its preview's loads outlive a short test (a crash on quit)
	var einfo = EntityInfo.new()
	add_child(einfo)
	einfo.player = p
	einfo.show_entity(world.entities[81])
	var first: Array = _texts(einfo._lines.get_child(0)) if einfo._lines.get_child_count() > 0 else []
	check(einfo.visible and first == ["Space Age"] and _owner_label(einfo._lines.get_child(0)) != null,
		"E5: the hovered entity's panel puts the line first: %s" % [_texts(einfo._lines)])
	einfo.show_entity(world.entities[82])
	check(not _texts(einfo._lines).has("Base mod"), "E5: a base mod chest's panel has none: %s" % [_texts(einfo._lines)])
	einfo.queue_free()
	p.queue_free()
	world.free()
	EntityInfo.show_pack = pack_was


func _pedia() -> void:
	var m := UiModel.new()
	var fp := Factoriopedia.new()
	fp.model = m
	add_child(fp)
	var button := fp.find_child("ShowUnresearched", true, false) as Button
	check(button != null and button.toggle_mode and button.button_pressed and not button.disabled and button.tooltip_text == "Show unresearched",
		"E5: Factoriopedia's title bar has Factorio's \"Show unresearched\" toggle, pressed: everything shown")
	m.handle({"t": "pidx", "part": 1, "parts": 1, "g": [["intermediate-products", "c"], ["technologies", "zzz"]],
		"l": [["item", "iron-plate", "intermediate-products", "raw-material", "a"], ["item", "tungsten-plate", "intermediate-products", "raw-material", "b"],
			["recipe", "basic-oil-processing", "intermediate-products", "fluid-recipes", "a"], ["technology", "automation", "technologies", "technologies", "a"]]})
	Bridge.capture.clear()
	fp.open(true)
	var asks := _sent("pedia_locked")
	check(asks.size() == 1 and not asks[0].has("hide"), "E5: opening it asks the save's choice: %s" % [asks])
	await get_tree().process_frame
	var shown := func() -> Array:
		var out: Array = []
		for row in fp.grid_rows():
			for b in fp.row_things(row):
				out.append(b.thing)
		return out
	check(shown.call() == ["iron-plate", "tungsten-plate", "basic-oil-processing"], "E5: everything listed while shown: %s" % [shown.call()])
	Bridge.capture.clear()
	button.button_pressed = false
	asks = _sent("pedia_locked")
	check(asks.size() == 1 and int(asks[0].get("hide", -1)) == 1 and fp.hide_locked, "E5: releasing it tells the bridge to hide: %s" % [asks])
	m.handle({"t": "plock", "part": 1, "parts": 1, "hide": 1, "l": [["item", "tungsten-plate"], ["recipe", "basic-oil-processing"], ["technology", "automation"]]})
	check(shown.call() == ["iron-plate"], "E5: what plock lists as locked is left out: %s" % [shown.call()])
	m.handle({"t": "plock", "part": 1, "parts": 1, "hide": 0, "l": []})
	check(button.button_pressed and not fp.hide_locked and shown.call().size() == 3, "E5: the save's choice back to shown: the button pressed, all listed")
	m.handle({"t": "plock", "part": 1, "parts": 1, "hide": 1, "l": [["item", "tungsten-plate"]]})
	check(not button.button_pressed and shown.call() == ["iron-plate", "basic-oil-processing"], "E5: a save that hides: the button released on opening")

	# The page: the line atop it.
	m.handle({"t": "pedia", "kind": "item", "name": "iron-plate", "found": 1, "d": {"stack": 100}})
	m.handle({"t": "pedia", "kind": "item", "name": "tungsten-plate", "found": 1, "d": {"stack": 50}})
	fp.show_page("item", "tungsten-plate")
	check(_owner_label(fp._page) != null and _owner_label(fp._page).text == "Space Age", "E5: a Space Age item's page says so atop it: %s" % [_texts(fp._page)])
	fp.show_page("item", "iron-plate")
	check(_owner_label(fp._page) == null, "E5: a base mod item's page has no line")

	var was := Factoriopedia.unresearched_toggle
	Factoriopedia.unresearched_toggle = false
	var fp_off := Factoriopedia.new()
	fp_off.model = UiModel.new()
	add_child(fp_off)
	Bridge.capture.clear()
	fp_off.open(true)
	var off_button := fp_off.find_child("ShowUnresearched", true, false) as Button
	check(off_button.disabled and off_button.button_pressed and _sent("pedia_locked").is_empty(),
		"E5: --pedia-unresearched=off: the button greyed and pressed, nothing asked")
	Factoriopedia.unresearched_toggle = was
	fp_off.queue_free()
	fp.queue_free()
	await get_tree().process_frame
