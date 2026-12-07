extends SceneTree
## Headless check for the inventory's first-open work (v032 first-open, task E):
## 1. crafting_panel.gd: a recipes_changed whose shown recipes are the same (groups, tab, search and that
##    tab's names, subgroups and icons) restyles the grid's slots in place, and the grid then equals a
##    full rebuild (`--crafting-rebuild=old`) cell for cell: kind, recipe, icon, count, red, ghost, tip.
##    The same slot instances stay; a new recipe, another tab or a search still builds it again.
## 2. character_window.gd + crafting_panel.gd: the 110 inventory slots and the recipe grid are made in
##    slices while the window is shut (`--inventory-prebuild=off`: at the first open), and the open
##    after that adds no nodes and shows the model as it stands.
##
##   godot --headless --audio-driver Dummy --path client --log-file <abs> -s res://tests/inventory_first_open_test.gd

const TestEnv := preload("res://tests/test_env.gd")
# Loaded once the autoloads (Bridge) exist: preloads would compile before them.
var UiModel: Script
var CharacterWindow: Script
var CraftingPanel: Script
var MachineScreen: Script
var Slot: Script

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
	TestEnv.isolate("inventory_first_open_test")
	UiModel = load("res://scripts/ui/factorio/ui_model.gd")
	CharacterWindow = load("res://scripts/ui/factorio/character_window.gd")
	CraftingPanel = load("res://scripts/ui/factorio/crafting_panel.gd")
	MachineScreen = load("res://scripts/ui/factorio/machine_screen.gd")
	Slot = load("res://scripts/ui/factorio/slot.gd")
	var give_up := func() -> void:
		print("FAIL: timed out (a script error in _run?)")
		quit(1)
	create_timer(120.0).timeout.connect(give_up)
	_run.call_deferred()


## Two groups, several subgroups (rows padded), a hand-craftable and a machine-only recipe.
func _recipes(counts: Dictionary, extra := false, machine_only := "") -> Array:
	var list: Array = []
	var specs := [
		["iron-gear-wheel", "intermediate-products", "intermediate-product", [["iron-plate", 2]]],
		["copper-cable", "intermediate-products", "intermediate-product", [["copper-plate", 1]]],
		["electronic-circuit", "intermediate-products", "intermediate-product", [["iron-plate", 1], ["copper-cable", 3]]],
		["engine-unit", "intermediate-products", "engine", [["iron-gear-wheel", 1], ["steel-plate", 1]]],
		["wooden-chest", "logistics", "storage", [["wood", 2]]],
		["iron-chest", "logistics", "storage", [["iron-plate", 8]]],
		["transport-belt", "logistics", "belt", [["iron-plate", 1], ["iron-gear-wheel", 1]]],
		["inserter", "logistics", "inserter", [["electronic-circuit", 1], ["iron-gear-wheel", 1], ["iron-plate", 1]]],
	]
	if extra:
		specs.append(["steel-chest", "logistics", "storage", [["steel-plate", 8]]])
	var order := 0
	for spec in specs:
		order += 1
		var name: String = spec[0]
		var d := {"name": name, "group": spec[1], "subgroup": spec[2], "order": "a%02d" % order,
			"energy": 0.5, "ingredients": spec[3], "products": [[name, 1]], "craftable": int(counts.get(name, 0))}
		if name == machine_only:
			d["hand"] = false
		list.append(d)
	return list


## The grid as drawn: one entry per cell.
func _snapshot(panel) -> Array:
	var out: Array = []
	for c in panel._grid.get_children():
		if is_instance_of(c, Slot) and c.has_meta("recipe"):
			out.append([str(c.get_meta("recipe")), c.item, c.count, c.theme_type_variation, c.ghost, c.tip_title, c.tip_fn.is_valid()])
		else:
			out.append(["empty", c.get_class()])
	return out


func _ids(panel) -> Array:
	var out: Array = []
	for c in panel._grid.get_children():
		out.append(c.get_instance_id())
	return out


func _tab_ids(panel) -> Array:
	var out: Array = []
	for c in panel._tabs.get_children():
		out.append(c.get_instance_id())
	return out


## The grid's look after a full rebuild of the same model (as `--crafting-rebuild=old`).
func _reference(panel) -> Array:
	CraftingPanel.keep_grid = false
	panel._rebuild()
	var snap := _snapshot(panel)
	CraftingPanel.keep_grid = true
	return snap


func _count_nodes(n: Node) -> int:
	var total := 1
	for c in n.get_children():
		total += _count_nodes(c)
	return total


func _paths(n: Node, prefix := "") -> Array:
	var out: Array = [prefix + n.get_class() + ":" + str(n.get_index())]
	for c in n.get_children():
		out.append_array(_paths(c, out[0] + "/"))
	return out


func _frames(n: int) -> void:
	for i in n:
		await process_frame


func _run() -> void:
	# As in the game: the window is made at start, before the bridge's data, then join sends it.
	var m = UiModel.new()
	var screen = MachineScreen.new()
	screen.model = m
	var w = CharacterWindow.new()
	w.model = m
	w.screen = screen
	root.add_child(w)
	var panel = w._crafting
	await process_frame
	check(not w.visible, "the window starts shut")
	var slots: Array = []
	for i in 110:
		slots.append(["iron-plate", 50] if i < 12 else [])
	m.set_inventory_slots(slots, 110)
	m.set_recipe_details(_recipes({"iron-gear-wheel": 25, "copper-cable": 0, "iron-chest": 6}), ["intermediate-products", "logistics"])
	check(w.prebuilding() or panel.prebuilding(), "a hidden first build starts after join (recipes and slots known)")
	var frames := 0
	while (w.prebuilding() or panel.prebuilding()) and frames < 60:
		await process_frame
		frames += 1
	check(not w.prebuilding() and not panel.prebuilding(), "the hidden build ends (%d frames)" % frames)
	check(frames >= 2, "in slices, not one frame (%d frames)" % frames)
	check(w._grid.get_child_count() == 110, "110 inventory slots made while shut (%d)" % w._grid.get_child_count())
	check(panel._grid.get_child_count() > 0 and panel._grid_sig != "", "the recipe grid made while shut (%d cells)" % panel._grid.get_child_count())

	# Counts change while shut, as play does (`craftable`, `inv` end in recipes_changed / inventory_changed).
	m.set_recipe_details(_recipes({"iron-gear-wheel": 3, "copper-cable": 40, "iron-chest": 6}), ["intermediate-products", "logistics"])
	slots[0] = ["copper-plate", 7]
	m.set_inventory_slots(slots, 110)
	var nodes_before := _count_nodes(w)
	var paths_before := _paths(w)
	var grid_ids := _ids(panel)
	var inv_ids: Array = []
	for c in w._grid.get_children():
		inv_ids.append(c.get_instance_id())
	w.open_crafting(true)
	await _frames(2)
	check(panel.is_visible_in_tree(), "the crafting tab shows")
	var nodes_after := _count_nodes(w)
	check(nodes_after == nodes_before, "the first open after the hidden build adds no nodes (%d -> %d)" % [nodes_before, nodes_after])
	if nodes_after != nodes_before:
		for path in _paths(w).filter(func(x: String) -> bool: return not paths_before.has(x)):
			print("  new node: ", path)
	check(_ids(panel) == grid_ids, "the open keeps the hidden build's recipe cells")
	var same_inv := true
	for i in w._grid.get_child_count():
		same_inv = same_inv and w._grid.get_child(i).get_instance_id() == inv_ids[i]
	check(same_inv, "the open keeps the hidden build's inventory slots")
	check(w._grid.get_child(0).item == "copper-plate" and w._grid.get_child(0).count == 7, "inventory slots show the model as it stands at the open")
	var shown := _snapshot(panel)
	check(shown == _reference(panel), "the grid at the open equals a full rebuild (counts changed while shut)")

	# In place: same shown recipes, other counts / a recipe now machine-only.
	var states := [
		[{"iron-gear-wheel": 0, "copper-cable": 1, "iron-chest": 0}, ""],
		[{"iron-gear-wheel": 99, "electronic-circuit": 4, "engine-unit": 2}, ""],
		[{"iron-gear-wheel": 5}, "copper-cable"],
	]
	for s in states:
		var ids := _ids(panel)
		var tabs := _tab_ids(panel)
		m.set_recipe_details(_recipes(s[0], false, s[1]), ["intermediate-products", "logistics"])
		check(_ids(panel) == ids, "counts changed %s: the same slot instances" % [s[0]])
		check(_tab_ids(panel) == tabs, "counts changed: the same tab buttons")
		var snap := _snapshot(panel)
		check(snap == _reference(panel), "counts changed %s %s: the same grid as a rebuild" % [s[0], s[1]])
	# An inventory change only.
	slots[1] = ["iron-gear-wheel", 3]
	m.set_inventory_slots(slots, 110)
	check(_snapshot(panel) == _reference(panel), "an inventory change: the same grid as a rebuild")

	# Another tab: built again.
	var ids0 := _ids(panel)
	var tab_logistics: Button = null
	for t in panel._tabs.get_children():
		if str(t.get_meta("group", "")) == "logistics":
			tab_logistics = t
	check(tab_logistics != null, "a Logistics tab")
	if tab_logistics != null:
		tab_logistics.pressed.emit()
		check(_ids(panel) != ids0 and panel._group == "logistics", "another tab builds the grid again")
		check(tab_logistics.button_pressed, "its tab pressed")
		var snap_tab := _snapshot(panel)
		check(snap_tab == _reference(panel), "the other tab's grid equals a rebuild")
		var has_chest := snap_tab.any(func(e: Array) -> bool: return e[0] == "iron-chest")
		check(has_chest, "the Logistics tab shows its recipes")
		# A new recipe in the shown tab: built again.
		var ids1 := _ids(panel)
		m.set_recipe_details(_recipes({"iron-chest": 2}, true), ["intermediate-products", "logistics"])
		check(_ids(panel) != ids1, "a new recipe in the shown tab builds the grid again")
		var snap_new := _snapshot(panel)
		check(snap_new.any(func(e: Array) -> bool: return e[0] == "steel-chest"), "the new recipe is in the grid")
		check(snap_new == _reference(panel), "with the new recipe: the same grid as a rebuild")
	# A search: built again, and the same as a rebuild.
	var ids2 := _ids(panel)
	panel.search.text = "chest"
	panel.search.text_changed.emit("chest")
	check(_ids(panel) != ids2, "a search builds the grid again")
	var snap_s := _snapshot(panel)
	check(snap_s == _reference(panel), "the search's grid equals a rebuild")
	check(snap_s.filter(func(e: Array) -> bool: return e[0] != "empty").size() == 3, "three chests match")

	# Shut, a change, opened again: in place.
	panel.search.text = ""
	panel.search.text_changed.emit("")
	w.open_crafting(false)
	await _frames(1)
	var ids3 := _ids(panel)
	m.set_recipe_details(_recipes({"iron-chest": 9, "steel-chest": 1}, true), ["intermediate-products", "logistics"])
	check(panel._rebuild_stale, "shut: a change only marks it stale")
	w.open_crafting(true)
	await _frames(1)
	check(_ids(panel) == ids3, "a later open with only counts changed keeps the cells")
	check(_snapshot(panel) == _reference(panel), "and equals a rebuild")

	# --crafting-rebuild=old: every change builds the grid again.
	CraftingPanel.keep_grid = false
	var ids4 := _ids(panel)
	m.set_recipe_details(_recipes({"iron-chest": 1}, true), ["intermediate-products", "logistics"])
	check(_ids(panel) != ids4, "--crafting-rebuild=old: a count change builds the grid again, as before")
	CraftingPanel.keep_grid = true

	# --inventory-prebuild=off: nothing made while shut.
	w.queue_free()
	await _frames(1)
	CraftingPanel.prebuild = false
	var m2 = UiModel.new()
	var screen2 = MachineScreen.new()
	screen2.model = m2
	var w2 = CharacterWindow.new()
	w2.model = m2
	w2.screen = screen2
	root.add_child(w2)
	await process_frame
	var start_slots: int = w2._grid.get_child_count()
	m2.set_inventory_slots(slots, 110)
	m2.set_recipe_details(_recipes({}), ["intermediate-products", "logistics"])
	await _frames(4)
	check(not w2.prebuilding() and not w2._crafting.prebuilding(), "--inventory-prebuild=off: no hidden build")
	check(w2._grid.get_child_count() == start_slots and start_slots < 110 and not w2._crafting._built_recipes, "--inventory-prebuild=off: slots and grid made at the first open, as before (%d slots shut)" % start_slots)
	w2.open_crafting(true)
	await _frames(1)
	check(w2._grid.get_child_count() == 110 and w2._crafting._grid.get_child_count() > 0, "--inventory-prebuild=off: the open builds them")
	CraftingPanel.prebuild = true
	w2.queue_free()
	await _frames(1)

	print("inventory_first_open_test: %d passed, %d failed" % [passes, fails])
	quit(1 if fails > 0 else 0)
