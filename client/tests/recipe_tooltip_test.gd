extends SceneTree
## Headless check for recipe tooltips (recipe-tooltip):
## 1. recipe_ahead.gd asks for every recipe's products' item pages after join, at most two at a time,
##    items only (a fluid product left out once the index is known); once answered, a hover (pedia_data)
##    makes no request; a new mod-graphics fingerprint drops them and they are asked for again;
##    `--recipe-cache=off` (enabled = false) asks for nothing ahead.
## 2. info_text.gd: an item's tooltip lists its building's Health and resistances only where Factorio's
##    does (`hres`, else by type): a chest none, a turret and a wall theirs; `--recipe-tooltip=full`
##    (tooltip_full) and Factoriopedia (tooltip = false) every building's.
##
##   godot --headless --audio-driver Dummy --path client --log-file <abs> -s res://tests/recipe_tooltip_test.gd
## Prints "RECIPE TOOLTIP FAILS: 0" when all pass; quits with 1 otherwise.

const TestEnv := preload("res://tests/test_env.gd")
const Info := preload("res://scripts/ui/factorio/info_text.gd")
const PediaCache := preload("res://scripts/ui/factorio/pedia_cache.gd")
const RecipeAhead := preload("res://scripts/ui/factorio/recipe_ahead.gd")
# Loaded once the autoloads (Bridge) exist: preloads would compile before them.
var UiModel: Script
var EntityInfo: Script
var WorldMirror: Script
var ProtoDB: Script

var _passes := 0
var _fails := 0

const CHEST := {"stack": 50, "weight": 20000, "entity": {"type": "logistic-container", "hp": 350,
	"res": [["fire", 0, 90], ["impact", 0, 60]], "inv": 48, "size": [1, 1]}}
const TURRET := {"stack": 10, "entity": {"type": "ammo-turret", "hp": 400, "hres": 1, "res": [["physical", 0, 10]], "size": [2, 2]}}
const WALL_OLD := {"stack": 100, "entity": {"type": "wall", "hp": 350, "res": [["physical", 3, 20]], "size": [1, 1]}}
const ASSEMBLER := {"stack": 50, "entity": {"type": "assembling-machine", "hp": 300,
	"res": [["fire", 0, 70]], "etype": "electric", "energy": 75000, "drain": 2500,
	"poll": {"pollution": 4.0}, "craft": 0.5, "size": [3, 3]}}


func check(ok: bool, what: String) -> void:
	if ok:
		_passes += 1
	else:
		_fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	TestEnv.isolate("recipe_tooltip_test")
	UiModel = load("res://scripts/ui/factorio/ui_model.gd")
	EntityInfo = load("res://scripts/ui/factorio/entity_info.gd")
	WorldMirror = load("res://scripts/world/world.gd")
	ProtoDB = load("res://scripts/world/protos.gd")
	var give_up := func() -> void:
		print("FAIL: timed out (a script error in _run?)")
		quit(1)
	create_timer(60.0).timeout.connect(give_up)
	_run.call_deferred()


func _texts(lines: Array) -> String:
	var out: Array = []
	for l in lines:
		out.append(str(l[0]))
	return "|".join(PackedStringArray(out))


func _panel_text(panel: Node) -> String:
	var rows: Array[String] = []
	for row in (panel.get("_lines") as Node).get_children():
		var parts: Array[String] = []
		var stack: Array = [row]
		while not stack.is_empty():
			var n: Node = stack.pop_front()
			if n is Label:
				parts.append((n as Label).text)
			elif n is RichTextLabel:
				parts.append((n as RichTextLabel).get_parsed_text())
			var kids := n.get_children()
			kids.reverse()
			for c in kids:
				stack.push_front(c)
		rows.append("".join(PackedStringArray(parts)))
	return "|".join(PackedStringArray(rows))


func _model(fp: String) -> Object:
	var m: Object = UiModel.new()
	m.set_pedia_fingerprint(fp)
	m.pedia_index = [{"kind": "item", "name": "requester-chest"}, {"kind": "item", "name": "gun-turret"},
		{"kind": "item", "name": "stone-wall"}, {"kind": "fluid", "name": "heavy-oil"}]
	m.recipes = [{"name": "requester-chest", "products": [["requester-chest", 1]], "ingredients": [], "hand": true},
		{"name": "oil-processing", "products": [["heavy-oil", 30]], "ingredients": [], "hand": false},
		{"name": "gun-turret", "products": [["gun-turret", 1]], "ingredients": [], "hand": true},
		{"name": "stone-wall", "products": [["stone-wall", 1]], "ingredients": [], "hand": true}]
	return m


func _frames(n: int) -> void:
	for i in n:
		await process_frame


func _answer(m: Object, name: String, d: Dictionary) -> void:
	m.handle({"t": "pedia", "kind": "item", "name": name, "found": 1, "d": d})


func _asked(m: Object) -> Array:
	return (m.get("_pedia_asked") as Dictionary).keys()


func _run() -> void:
	PediaCache.enabled = false  # no disk cache in the test
	# --- 1. asked ahead, two at a time, items only ---
	var m := _model("fp-1")
	var ahead: Node = RecipeAhead.new(m)
	root.add_child(ahead)
	m.emit_signal("recipes_changed")
	await _frames(3)
	var asked := _asked(m)
	check(asked.size() == 2 and asked.has("item/requester-chest") and asked.has("item/gun-turret"),
		"the first two products asked for, in order, no more while unanswered: %s" % [asked])
	_answer(m, "requester-chest", CHEST)
	_answer(m, "gun-turret", TURRET)
	await _frames(3)
	asked = _asked(m)
	check(asked == ["item/stone-wall"], "the next asked as answers come, the fluid (heavy-oil) never: %s" % [asked])
	_answer(m, "stone-wall", WALL_OLD)
	await _frames(3)
	check(not ahead.busy() and _asked(m).is_empty() and RecipeAhead.asked_total == 3, "all three asked once (%d)" % RecipeAhead.asked_total)
	# A hover (Slot.info -> factorio_ui.item_info -> pedia_data): answered from the pages, no request.
	for hover in 2:
		check(not m.pedia_data("item", "requester-chest").is_empty() and _asked(m).is_empty(),
			"hover %d: the stats are there with no request" % (hover + 1))
	# --- a mod change (new fingerprint): pages dropped and asked for again ---
	m.set_pedia_fingerprint("fp-2")
	check(m.pedia_pages.is_empty(), "a new fingerprint drops the pages")
	await _frames(3)
	check(_asked(m).has("item/requester-chest") and RecipeAhead.asked_total == 5, "asked for again after a mod change: %s" % [_asked(m)])
	ahead.queue_free()
	# --- --recipe-cache=off: nothing ahead ---
	RecipeAhead.enabled = false
	var m2 := _model("fp-3")
	var off: Node = RecipeAhead.new(m2)
	root.add_child(off)
	m2.emit_signal("recipes_changed")
	await _frames(3)
	check(_asked(m2).is_empty(), "--recipe-cache=off asks for nothing ahead: %s" % [_asked(m2)])
	off.queue_free()
	RecipeAhead.enabled = true

	# --- 2. what the tooltip lists ---
	var chest := _texts(Info.item_lines(CHEST, true))
	check(not chest.contains("Health") and not chest.contains("Fire") and chest.contains("Stack size: 50")
		and chest.contains("Storage size: 48"), "a chest's tooltip: no health or resistances: %s" % chest)
	var turret := _texts(Info.item_lines(TURRET, true))
	check(turret.contains("Health: 400") and turret.contains("Physical"), "a turret's tooltip lists them: %s" % turret)
	check(_texts(Info.item_lines(WALL_OLD, true)).contains("Health: 350"), "a wall's page without hres (by type) lists them")
	check(_texts(Info.item_lines(CHEST)).contains("Health: 350"), "Factoriopedia (not a tooltip) still lists a chest's")
	Info.tooltip_full = true
	check(_texts(Info.item_lines(CHEST, true)).contains("Fire"), "--recipe-tooltip=full: the chest's as before")
	Info.tooltip_full = false
	var asm_tip := _texts(Info.item_lines(ASSEMBLER, true))
	check(asm_tip.contains("Pollution: 4/m") and not asm_tip.contains("Health") and not asm_tip.contains("Fire"),
		"Q7: assembler tooltip shows pollution and hides health/resistances: %s" % asm_tip)

	# --- 3. Q7: entity info panel hides health/resistances on undamaged non-combat buildings, shows pollution ---
	var world: Node = WorldMirror.new()
	root.add_child(world)
	world.protos = ProtoDB.new()
	world.protos.add_entities([
		[1, "assembling-machine-1", "assembling-machine", -1.4, -1.4, 1.4, 1.4, 160, 160, 160, 3, 3],
		[2, "gun-turret", "ammo-turret", -0.9, -0.9, 0.9, 0.9, 180, 80, 80, 2, 2],
	])
	var combat_script := GDScript.new()
	combat_script.source_code = "extends Node\nvar _health := {}\n"
	combat_script.reload()
	var combat_node: Node = combat_script.new()
	var player_script := GDScript.new()
	player_script.source_code = "extends Node\nvar world\nvar combat\n"
	player_script.reload()
	var player_node: Node = player_script.new()
	player_node.world = world
	player_node.combat = combat_node
	player_node.add_child(combat_node)
	root.add_child(player_node)
	var em: Object = UiModel.new()
	em.handle({"t": "pedia", "kind": "entity", "name": "assembling-machine-1", "found": 1, "d": ASSEMBLER["entity"]})
	em.handle({"t": "pedia", "kind": "entity", "name": "gun-turret", "found": 1, "d": TURRET["entity"]})
	var r_asm = WorldMirror.Rec.new()
	r_asm.key = 101
	r_asm.unit = 101
	r_asm.proto_id = 1
	r_asm.fixed = Vector2i(256, 0)
	r_asm.extra = {}
	world.entities[101] = r_asm
	world.working[101] = 1
	var r_turret = WorldMirror.Rec.new()
	r_turret.key = 102
	r_turret.unit = 102
	r_turret.proto_id = 2
	r_turret.fixed = Vector2i(512, 0)
	r_turret.extra = {}
	world.entities[102] = r_turret
	var panel: Node = EntityInfo.new()
	panel.model = em
	panel.player = player_node
	root.add_child(panel)
	await process_frame
	var full_was: bool = EntityInfo.full_tooltip
	EntityInfo.full_tooltip = false
	panel.show_entity(r_asm)
	var asm_panel := _panel_text(panel)
	check(asm_panel.contains("Pollution: 4/m") and not asm_panel.contains("Health:") and not asm_panel.contains("Fire:"),
		"Q7: undamaged assembler entity panel shows pollution, hides health/resistances: %s" % asm_panel)
	combat_node._health[101] = 0.5
	panel.show_entity(r_asm)
	var asm_dmg := _panel_text(panel)
	check(asm_dmg.contains("Health: 150/300") and not asm_dmg.contains("Fire:"),
		"Q7: damaged assembler entity panel shows current/max health, still hides resistances: %s" % asm_dmg)
	combat_node._health.erase(101)
	panel.show_entity(r_turret)
	var turret_panel := _panel_text(panel)
	check(turret_panel.contains("Health: 400/400") and turret_panel.contains("Physical:"),
		"Q7: turret entity panel lists health and resistances: %s" % turret_panel)
	EntityInfo.full_tooltip = true
	panel.show_entity(r_asm)
	var asm_full := _panel_text(panel)
	check(asm_full.contains("Health: 300/300") and asm_full.contains("Fire:"),
		"Q7: --entity-tooltip=full restores health and resistances on non-combat buildings: %s" % asm_full)
	EntityInfo.full_tooltip = full_was
	panel.queue_free()
	player_node.queue_free()
	world.queue_free()
	await process_frame
	check(PediaCache.VERSION >= 3, "Q7: PediaCache.VERSION bumped to invalidate caches without energy-source pollution (%d)" % PediaCache.VERSION)

	print("RECIPE TOOLTIP passes: %d" % _passes)
	print("RECIPE TOOLTIP FAILS: %d" % _fails)
	quit(1 if _fails > 0 else 0)
