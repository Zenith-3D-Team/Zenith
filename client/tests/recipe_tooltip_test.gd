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

var _passes := 0
var _fails := 0

const CHEST := {"stack": 50, "weight": 20000, "entity": {"type": "logistic-container", "hp": 350,
	"res": [["fire", 0, 90], ["impact", 0, 60]], "inv": 48, "size": [1, 1]}}
const TURRET := {"stack": 10, "entity": {"type": "ammo-turret", "hp": 400, "hres": 1, "res": [["physical", 0, 10]], "size": [2, 2]}}
const WALL_OLD := {"stack": 100, "entity": {"type": "wall", "hp": 350, "res": [["physical", 3, 20]], "size": [1, 1]}}


func check(ok: bool, what: String) -> void:
	if ok:
		_passes += 1
	else:
		_fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	TestEnv.isolate("recipe_tooltip_test")
	UiModel = load("res://scripts/ui/factorio/ui_model.gd")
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

	print("RECIPE TOOLTIP passes: %d" % _passes)
	print("RECIPE TOOLTIP FAILS: %d" % _fails)
	quit(1 if _fails > 0 else 0)
