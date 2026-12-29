extends Node
## Recipes the surface's conditions forbid (`rdet` sc, `planet`): faded in the crafting panel and in a machine's recipe
## chooser, their click refused, the conditions in tooltips; by hand judged by the character's own surface while the
## remote view shows another. An older bridge (no sc) forbids nothing.
##   godot --headless --audio-driver Dummy --path client res://tests/recipe_conditions_test.tscn

const CraftingPanel := preload("res://scripts/ui/factorio/crafting_panel.gd")
const Info := preload("res://scripts/ui/factorio/info_text.gd")
const Kit := preload("res://scripts/ui/factorio/kit.gd")
const LocaleNames := preload("res://scripts/world/locale_names.gd")
const ProductionPanels := preload("res://scripts/ui/factorio/production_panels.gd")
const Slot := preload("res://scripts/ui/factorio/slot.gd")
const SurfaceConditions := preload("res://scripts/ui/factorio/surface_conditions.gd")
const TestEnv := preload("res://tests/test_env.gd")
const UiModel := preload("res://scripts/ui/factorio/ui_model.gd")

const GROUND := {"gravity": 10.0, "pressure": 1000.0, "magnetic-field": 90.0}
const SPACE := {"gravity": 0.0, "pressure": 0.0, "magnetic-field": 0.0}

var fails := 0


## Stands where the HUD does: what a refused click says.
class Hud extends Control:
	var said: Array = []
	var model = null
	var _last := {}

	func show_message(text: String) -> void:
		said.append(text)


func check(ok: bool, what: String) -> void:
	print(("ok   " if ok else "FAIL ") + what)
	if not ok:
		fails += 1


func _ready() -> void:
	TestEnv.isolate("recipe-conditions-test")
	_run.call_deferred()


func _run() -> void:
	_texts()
	await _pickers()
	print("RECIPE CONDITIONS FAILS: %d" % fails)
	TestEnv.clean()
	get_tree().quit(1 if fails > 0 else 0)


func _planet(props: Dictionary, more := {}) -> Dictionary:
	var msg := {"t": "planet", "name": "nauvis", "props": props, "heat": [], "nb": []}
	msg.merge(more, true)
	return msg


func _rdet(sc: Variant) -> Dictionary:
	var msg := {"t": "rdet", "part": 1.0, "parts": 1.0, "hc": ["crafting"], "l": [
		["ground-thing", 0.5, ["crafting"], "logistics", "b", "x", "a", "a", [["item", "iron-plate", 1.0]], [["item", "ground-thing", 1.0]]],
		["space-thing", 0.5, ["crafting"], "logistics", "b", "x", "a", "b", [["item", "iron-plate", 1.0]], [["item", "space-thing", 1.0]]],
		["free-thing", 0.5, ["crafting"], "logistics", "b", "x", "a", "c", [["item", "iron-plate", 1.0]], [["item", "free-thing", 1.0]]]]}
	if sc != null:
		msg["sc"] = sc
	return msg


func _texts() -> void:
	check(SurfaceConditions.range_text(["pressure", 1000.0, 1000.0]) == SurfaceConditions.amount("pressure", 1000.0)
		and SurfaceConditions.amount("pressure", 1000.0) == "1000 hPa", "one value: %s" % SurfaceConditions.range_text(["pressure", 1000.0, 1000.0]))
	check(SurfaceConditions.range_text(["gravity", 0.1, 1e9]) == "≥ 0.1 m/s²" and SurfaceConditions.range_text(["gravity", -1e9, 5.0]) == "≤ 5 m/s²",
		"an open side")
	check(SurfaceConditions.range_text(["magnetic-field", 10.0, 99.0]) == "10 % – 99 %", "the magnetic field is in %%: %s"
		% SurfaceConditions.range_text(["magnetic-field", 10.0, 99.0]))
	if LocaleNames.core_text("cancel") + LocaleNames.core_text("tooltip-category.effect") != "":  # (an install to read)
		check(LocaleNames.core_text("surface-condition-too-low") != "", "a core text before the file's first section is found")
		for title: String in ["crafting-surface-conditions", "construction-surface-conditions"]:
			var words := LocaleNames.core_text("tooltip-category." + title)
			check(words != "" and SurfaceConditions.heading(title) == words, "the heading is Factorio's: %s" % SurfaceConditions.heading(title))
		var reason := SurfaceConditions.recipe_reason("iron-plate", [["gravity", 0.0, 0.0]], GROUND)
		var high := LocaleNames.core_text("surface-condition-too-high").replace("__1__", SurfaceConditions.property_name("gravity"))
		check(high != "" and reason.ends_with(" " + high) and not reason.contains("__"), "and the refusal: %s" % reason)
	var car := {"type": "car", "hp": 450, "sc": [["gravity", 0.1, 1e9]]}
	var texts := func(lines: Array) -> Array: return lines.map(func(l: Array) -> String: return str(l[0]))
	var heading := SurfaceConditions.heading("construction-surface-conditions")
	var tip: Array = texts.call(Info.item_lines({"stack": 1, "entity": car}, true))
	check(tip.has(heading) and tip.any(func(t: String) -> bool: return t.ends_with(": ≥ 0.1 m/s²")), "a building's tooltip lists its conditions: %s" % [tip])
	check(not texts.call(Info.item_lines({"stack": 1, "entity": {"type": "car", "hp": 450}}, true)).has(heading), "one without has none")


func _pickers() -> void:
	var hud := Hud.new()
	add_child(hud)
	var model := UiModel.new()
	hud.model = model
	model.handle(_rdet({"ground-thing": [["gravity", 0.1, 1e9]], "space-thing": [["gravity", 0.0, 0.0]]}))
	model.handle(_planet(SPACE))
	var panel := CraftingPanel.new()
	panel.model = model
	hud.add_child(panel)
	await get_tree().process_frame
	check(_faded(panel._grid) == ["ground-thing"], "without gravity the crafting panel fades what needs it: %s" % [_faded(panel._grid)])
	_find(panel._grid, "ground-thing").clicked.emit(MOUSE_BUTTON_LEFT, false)
	check(hud.said.size() == 1 and model.cant_craft_reason("ground-thing", true) == str(hud.said[0]), "and a click says why: %s" % [hud.said])
	var picked: Array = []
	var chooser := _chooser(hud, picked)
	check(_faded(chooser) == ["ground-thing"], "a machine's recipe chooser too: %s" % [_faded(chooser)])
	_find(chooser, "ground-thing").clicked.emit(MOUSE_BUTTON_LEFT, false)
	check(picked.is_empty() and hud.said.size() == 2, "its click sets nothing and says why")
	var holds := _chooser(hud, picked, "ground-thing")
	check(_find(holds, "ground-thing").button_pressed, "a machine that holds a forbidden recipe already shows it as its own")
	_find(holds, "ground-thing").button_pressed = false
	check(_find(holds, "ground-thing").button_pressed, "after a refused click too")
	_find(chooser, "free-thing").clicked.emit(MOUSE_BUTTON_LEFT, false)
	check(picked == ["free-thing"], "another recipe is picked: %s" % [picked])
	var tip: Array = CraftingPanel.recipe_tip_lines(model, model.recipe("ground-thing")).filter(func(l: Array) -> bool: return str(l[0]).ends_with(": ≥ 0.1 m/s²"))
	check(tip.size() == 1 and tip[0][2] == Kit.RED_TEXT, "the tooltip has the condition, red where the surface fails it: %s" % [tip])
	check(not CraftingPanel.recipe_tip_lines(model, model.recipe("free-thing")).any(func(l: Array) -> bool:
		return str(l[0]) == SurfaceConditions.heading("crafting-surface-conditions")), "a recipe without conditions has no such lines")

	model.handle(_planet(GROUND))
	check(_faded(panel._grid) == ["space-thing"], "on a planet with gravity the panel fades the other one: %s" % [_faded(panel._grid)])
	check(_faded(_chooser(hud, picked)) == ["space-thing"], "and so does the chooser")

	# The remote view on a platform: the machine there, but the character still stands on the planet.
	model.viewed_si = 7
	model.handle(_planet(SPACE))
	check(_faded(panel._grid) == ["space-thing"] and _faded(_chooser(hud, picked)) == ["ground-thing"],
		"the remote view elsewhere: by hand the character's surface counts, in a machine the one on show")
	model.viewed_si = 0
	model.handle(_planet(SPACE, {"ic": 1}))
	check(_faded(panel._grid).is_empty() and _faded(_chooser(hud, picked)).is_empty(), "a surface without conditions (ic) forbids nothing")
	model.handle(_planet(SPACE))
	model.handle(_rdet(null))
	check(_faded(panel._grid).is_empty() and _faded(_chooser(hud, picked)).is_empty(), "nor does an older bridge's list")

	model.handle(_planet(GROUND, {"nb": [[42.0, "lightning", 1.0, 1e9]]}))
	var words := LocaleNames.core_text("cant-build-reason.surface-lightnings-required")
	check(model.cant_build_reason(42) != "" and (words == "" or model.cant_build_reason(42) == words),
		"a lightning rod without lightning: %s" % model.cant_build_reason(42))
	hud.queue_free()
	await get_tree().process_frame


func _chooser(hud: Hud, picked: Array, current := "") -> Control:
	var noop := func(_x: String) -> void: pass
	var done := func() -> void: pass
	var pick := func(name: String) -> void: picked.append(name)
	var chooser := ProductionPanels.recipe_chooser(hud, ["ground-thing", "space-thing", "free-thing"],
		[["logistics", "b", "x", "a"], ["logistics", "b", "x", "b"], ["logistics", "b", "x", "c"]], current, "", noop, pick, "normal", noop, done)
	hud.add_child(chooser)
	return chooser


func _find(under: Node, recipe: String) -> Slot:
	for c in under.find_children("*", "Button", true, false):
		if c is Slot and (c as Slot).item == recipe:
			return c
	return null


func _faded(under: Node) -> Array:
	var out: Array = []
	for c in under.find_children("*", "Button", true, false):
		if c is Slot and (c as Slot).ghost:
			out.append((c as Slot).item)
	out.sort()
	return out
