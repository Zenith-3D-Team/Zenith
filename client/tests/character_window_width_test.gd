extends SceneTree
## The character window's inventory column is as wide as its ten slots (and the scroll bar, when there is one), as
## Factorio's: what stands under and over it (the planet's surface properties, a long title) fits into that width.
##
##   godot --headless --audio-driver Dummy --path client --log-file <abs> -s res://tests/character_window_width_test.gd

const TestEnv := preload("res://tests/test_env.gd")
# Loaded once the autoloads (Bridge) exist: preloads would compile before them.
var UiModel: Script
var CharacterWindow: Script
var MachineScreen: Script
var Kit: Script

var passes := 0
var fails := 0


func check(ok: bool, what: String) -> void:
	if ok:
		passes += 1
	else:
		fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	TestEnv.isolate("character_window_width_test")
	UiModel = load("res://scripts/ui/factorio/ui_model.gd")
	CharacterWindow = load("res://scripts/ui/factorio/character_window.gd")
	MachineScreen = load("res://scripts/ui/factorio/machine_screen.gd")
	Kit = load("res://scripts/ui/factorio/kit.gd")
	create_timer(120.0).timeout.connect(func() -> void:
		print("FAIL: timed out (a script error in _run?)")
		quit(1))
	_run.call_deferred()


func _frames(n: int) -> void:
	for i in n:
		await process_frame


func _run() -> void:
	for scale: float in [0.5, 1.0, 1.25, 2.0]:
		await _at(scale)
	print("character_window_width_test: %d passed, %d failed" % [passes, fails])
	quit(1 if fails > 0 else 0)


func _planet(m, name: String) -> void:
	m.planet = {"name": name, "props": {"gravity": 40, "pressure": 4000, "magnetic-field": 99, "solar-power": 400}, "day": 25200}
	m.planet_changed.emit()


## The empty room right of the slots, in pixels.
func _strip(w) -> float:
	var bar: VScrollBar = w._inv_scroll.get_v_scroll_bar()
	return w._inv_scroll.size.x - w._grid.size.x - (bar.size.x if bar.visible else 0.0)


func _at(scale: float) -> void:
	Kit.scale = scale
	Kit._theme = null
	Kit._styles.clear()
	var m = UiModel.new()
	var screen = MachineScreen.new()
	screen.model = m
	var w = CharacterWindow.new()
	w.model = m
	w.screen = screen
	w.theme = Kit.theme()
	root.add_child(w)
	await process_frame
	w.open_crafting(true)
	var ten := float(Kit.px(Kit.SLOT) * Kit.COLUMNS)
	# 80 slots are eight rows, 110 (toolbelt, armour) eleven; past twelve rows (200) they scroll.
	for size: int in [80, 110, 200]:
		var slots: Array = []
		for i in size:
			slots.append([])
		m.set_inventory_slots(slots, size)
		for name: String in ["nauvis", "a planet with a very long name, longer than the ten slots of the inventory are wide", "space"]:
			_planet(m, name)
			await _frames(4)
			var at := "scale %s, %d slots, %s" % [scale, size, name.left(12)]
			var scrolls: bool = w._inv_scroll.get_v_scroll_bar().visible
			check(scrolls == (size > 120), "%s: the scroll bar %s" % [at, scrolls])
			check(absf(w._grid.size.x - ten) < 1.5, "%s: ten slots across: %s" % [at, w._grid.size.x])
			check(absf(_strip(w)) < 1.5, "%s: no empty strip right of the slots: %s px" % [at, _strip(w)])
	# The surface properties are all there, each inside the panel.
	var rows: GridContainer = null
	for g: GridContainer in w._char_frame.find_children("*", "GridContainer", true, false):
		if g != w._grid and g.is_visible_in_tree():
			rows = g
	check(rows != null and rows.get_child_count() == 10, "scale %s: five properties with their values" % scale)
	if rows != null:
		var out := rows.get_children().filter(func(c: Control) -> bool: return c.get_global_rect().end.x > w._char_frame.get_global_rect().end.x + 0.5)
		check(out.is_empty(), "scale %s: none sticks out of the window" % scale)
	# A long title (an entity's, an opened item's) doesn't widen the column either.
	var side := Control.new()
	var long := "An assembling machine from a mod with a name far too long for the inventory's ten slots"
	w.show_side(side, long)
	await _frames(4)
	check(absf(_strip(w)) < 1.5, "scale %s: a long title leaves no strip: %s px" % [scale, _strip(w)])
	check(w._char_caption.size.x > ten * 0.5, "scale %s: and still shows: %s px" % [scale, w._char_caption.size.x])
	check(w._char_caption.tooltip_text == long and w._char_caption.mouse_filter == Control.MOUSE_FILTER_PASS, "scale %s: the cut title is whole in its tooltip" % scale)
	w.set_side_title(side, "Chest")
	check(w._char_caption.tooltip_text == "", "scale %s: a whole title has none" % scale)
	w.queue_free()
	side.queue_free()
	await _frames(1)
