extends Node
## Mods' shortcut buttons on the shortcut bar and in its chooser, their hotkeys in Settings > Controls
## (`mshort`, `mshst`), and the minimaps and cameras of mods' windows (mod_view.gd).
##   godot --headless --audio-driver Dummy --path client res://tests/mod_shortcuts_test.tscn

const ModShortcuts := preload("res://scripts/ui/factorio/mod_shortcuts.gd")
const ShortcutBar := preload("res://scripts/ui/factorio/shortcut_bar.gd")
const ModView := preload("res://scripts/ui/factorio/mod_view.gd")
const ControlsInfo := preload("res://scripts/menu/controls_info.gd")
const UiModel := preload("res://scripts/ui/factorio/ui_model.gd")
const TestEnv := preload("res://tests/test_env.gd")

var fails := 0


## The little of world.gd, a chunk of it and map_cache.gd that a view asks.
class FakeChunk:
	var revealed := true


class FakeWorld extends Node:
	var chunks := {}
	var _pip_at := Vector2.INF
	var released := 0

	func set_pip_area(at: Vector2, _r: int) -> void:
		_pip_at = at

	func release_pip_area() -> void:
		released += 1


class FakeCache:
	var asked: Array = []

	func ask_spot(chunks: Rect2i) -> void:
		asked.append(chunks)

	func draw(_canvas: CanvasItem, _area: Rect2, _centre: Vector2, _scale: float) -> void:
		pass


func check(ok: bool, what: String) -> void:
	print(("ok   " if ok else "FAIL ") + what)
	if not ok:
		fails += 1


func _ready() -> void:
	TestEnv.isolate("mod-shortcuts-test")
	_run.call_deferred()


func _run() -> void:
	await _bar()
	_controls()
	await _views()
	TestEnv.clean()
	print("FAILS: %d" % fails)
	get_tree().quit(1 if fails else 0)


func _bar() -> void:
	var model := UiModel.new()
	var bar := ShortcutBar.new()
	add_child(bar)
	model.mod_shortcuts_changed.connect(bar.update_mods)
	var pressed: Array = []
	bar.pressed.connect(func(n: String) -> void: pressed.append(n))
	var own := bar.count()
	model.handle({"t": "mshort", "part": 1, "parts": 2, "s": [
		["m-print", "spawn-item", "blueprint", "", 0.0, ["", "Quick print"], ""],
		["m-tool", "spawn-item", "m-own-tool", "", 0.0, ["", "Own tool"], ""]], "hk": {}})
	check(bar.count() == own, "nothing before the last part")
	model.handle({"t": "mshort", "part": 2, "parts": 2, "s": [
		["m-overlay", "lua", "", "logistics", 1.0, ["", "Overlay"], "m-key"],
		["m-alt", "toggle-alt-mode", "", "", 0.0, ["", "Other alt"], ""]],
		"hk": [["m-key", "CONTROL + SHIFT + G", "", ["", "Show the overlay"]], ["m-linked", "", "rotate", ["", "Linked"]]]})
	check(bar.count() == own + 4 and bar.button("mod:m-print").visible and bar.button("mod:m-tool").visible, "the mods' shortcuts join the bar")
	bar._refresh_chooser()  # (as the list of shortcuts opens)
	check(not bar.button("mod:m-overlay").visible and bar._rows["mod:m-overlay"][1].disabled, "one with a technology stays off it until that is researched")
	bar.update_unlocks({"logistics": {"state": 2}})
	check(bar.button("mod:m-overlay").visible, "researched, it shows")
	check(bar.button("mod:m-print").tooltip_text == "Quick print", "one Zenith can do itself: its name (%s)" % bar.button("mod:m-print").tooltip_text)
	check(bar.button("mod:m-overlay").tooltip_text == "Overlay (Control + Shift + G)\nUse in Factorio (Ctrl+F9)",
		"one only Factorio can press says so, with its hotkey: %s" % bar.button("mod:m-overlay").tooltip_text)
	check(bar.button("mod:m-tool").tooltip_text.ends_with("Use in Factorio (Ctrl+F9)"), "a mod's own tool too")
	var overlay: Button = bar.button("mod:m-overlay")
	model.handle({"t": "mshst", "l": [["m-overlay", 1.0, 1.0]]})
	check(overlay.button_pressed and not overlay.disabled, "one switched on is drawn pressed")
	overlay.button_pressed = false
	overlay.pressed.emit()
	check(pressed == ["mod:m-overlay"] and overlay.button_pressed, "a click tells its name and doesn't pretend it switched")
	model.handle({"t": "mshst", "l": [["m-overlay", 0.0, 0.0]]})
	check(overlay.disabled and not overlay.button_pressed, "one the mod made unavailable is greyed out")
	bar.set_on("alt", true)
	check(bar.button("mod:m-alt").button_pressed, "a mod's Alt-mode button follows Alt-mode")
	bar.button("alt").button_pressed = false  # as a click does before Alt-mode itself changes
	bar.set_on("alt", false)
	check(not bar.button("mod:m-alt").button_pressed, "and a click on Zenith's own")
	bar.choose("mod:m-print", false)
	check(not bar.button("mod:m-print").visible, "the chooser takes one off the bar")
	bar.open_chooser(true)
	check(bar._rows["mod:m-tool"][1].text == "Own tool" and bar._rows["mod:m-tool"][0].is_inside_tree(), "and lists them after Factorio's")
	bar._filter("quick")
	check(bar._rows["mod:m-print"][0].visible and not bar._rows["mod:m-tool"][0].visible, "its search finds them")
	bar._filter("")
	bar.open_chooser(false)
	bar.move_shortcut("mod:m-tool", 0)
	check(bar.ordered_names()[0] == "mod:m-tool" and bar._order[0] == bar.button("mod:m-tool") and bar._rows["mod:m-tool"][0].get_index() == 0,
		"a row dragged to the top leads the bar and the list")
	var bar3 := ShortcutBar.new()
	add_child(bar3)
	check(bar3.ordered_names()[0] == "mod:m-tool" and bar3.ordered_names()[1] == "alt", "and the order is kept")
	bar3.queue_free()
	bar.move_shortcut("mod:m-tool", bar.count())
	check(bar.ordered_names()[0] == "alt" and bar.ordered_names().back() == "mod:m-tool", "dragged down again")
	var press := InputEventMouseButton.new()
	press.button_index = MOUSE_BUTTON_LEFT
	press.pressed = true
	bar.open_chooser(true)
	bar._grip_input(press, "alt")
	bar.open_chooser(false)
	check(bar._dragging == "", "a chooser closed mid-drag lets the row go")
	bar._grip_input(press, "alt")
	bar._grip_input(InputEventMouseMotion.new(), "alt")
	check(bar._dragging == "" and bar.ordered_names()[0] == "alt", "a motion without the button drags nothing")
	var bar2 := ShortcutBar.new()
	add_child(bar2)
	check(bar2.count() == own + 4 and not bar2.button("mod:m-print").visible, "a bar made later has them, and the choice is kept")
	bar2.queue_free()
	model.forget_mod_shortcuts()
	check(bar.count() == own and bar.button("mod:m-print") == null and bar._rows.size() == own, "another game's welcome takes them away")
	ModShortcuts.enabled = false
	model.handle({"t": "mshort", "part": 1, "parts": 1, "s": [["m-print", "lua", "", "", 0.0, "Print", ""]], "hk": {}})
	check(bar.count() == own, "--mod-shortcuts=off: none")
	ModShortcuts.enabled = true
	bar.choose("mod:m-print", true)
	bar.queue_free()
	await get_tree().process_frame


func _controls() -> void:
	ModShortcuts.clear()
	check(not ControlsInfo.groups().has(ControlsInfo.MODS_GROUP), "no mods' hotkeys: no group of them")
	ModShortcuts.handle({"t": "mshort", "part": 1, "parts": 1, "s": {}, "hk": [
		["m-key", "CONTROL + G", "", ["", "Show the overlay"]], ["m-linked", "", "rotate", ["", "Linked"]], ["m-none", "", "", ["no-such.key"]]]})
	var rows: Array = ControlsInfo.fixed_rows(ControlsInfo.MODS_GROUP)
	check(ControlsInfo.groups().back() == ControlsInfo.MODS_GROUP and rows.size() == 2, "the mods' hotkeys last, without one linked to a control of Factorio's: %s" % [rows])
	check(rows[0][1] == "Show the overlay" and rows[0][2] == "Default: Control + G" and str(rows[0][3]).contains("Works in Factorio only"), "its name, default key and the note")
	check(rows[1][1] == "m-none" and rows[1][2] == "Default: unbound", "a name no locale has: the prototype's")
	ModShortcuts.clear()


func _views() -> void:
	var world := FakeWorld.new()
	add_child(world)
	world.chunks[Vector2i(0, 0)] = FakeChunk.new()
	world.chunks[Vector2i(3, 0)] = FakeChunk.new()
	var cache := FakeCache.new()
	var shown := {"world": world, "movers": null, "si": 1, "cache": cache, "map_si": 1, "me": [Vector2(1, 1), 0.0]}
	var a := _view({"t": "camera", "po": [2560.0, 2560.0], "sf": 1.0, "zm": 1.0}, shown)
	var b := _view({"t": "camera", "po": [25600.0, 256.0], "sf": 1.0, "zm": 1.0}, shown)
	var c := _view({"t": "minimap", "po": [256.0, 256.0], "sf": 1.0, "zm": 1.0}, shown)
	var d := _view({"t": "minimap", "po": [256.0, 256.0], "sf": 2.0, "zm": 1.0}, shown)
	var e := _view({"t": "camera", "po": [256000.0, 256.0], "sf": 1.0, "zm": 1.0}, shown)
	for v: ModView in [a, b, c, d, e]:
		v._process(0.1)
	check(ModView.live.get_ref() == a and world._pip_at == Vector2(10, 10), "one camera moves, the ground round it loaded (%s)" % world._pip_at)
	check(a.taken == 1 and b.taken == 1 and a._cam.projection == Camera3D.PROJECTION_ORTHOGONAL, "both cameras show the world")
	for i in 4:
		await get_tree().process_frame
		a._process(0.1)
		b._process(0.1)
	check(a.taken >= 5 and b.taken == 1, "the second is a still (%d and %d pictures)" % [a.taken, b.taken])
	check(c._holder == null and not c._note.visible and not cache.asked.is_empty(), "a minimap is the map, asked for")
	check(d._note.visible and d._note.text.contains("Ctrl+F9"), "another surface's says to use Factorio")
	check(e.taken == 0 and not e._note.visible, "a camera where the world isn't loaded shows the map")
	remove_child(b)
	add_child(b)
	check(b._vp.render_target_update_mode != SubViewport.UPDATE_DISABLED, "(its container switches the picture on as it comes into the tree)")
	b._process(0.0)
	check(b._vp.render_target_update_mode == SubViewport.UPDATE_DISABLED and b.taken == 1, "a still stays one in a rebuilt window")
	# A rebuilt window: the view leaves the tree and comes back, its loaded ground with it.
	remove_child(a)
	add_child(a)
	a._process(0.1)
	check(world.released == 1 and ModView.live.get_ref() == a and world._pip_at == Vector2(10, 10), "taken over into a rebuilt window, it goes on")
	# The train window's camera has the square: it is left alone, and not let go for it.
	world._pip_at = Vector2(500, 500)
	a._process(0.1)
	remove_child(a)
	check(world._pip_at == Vector2(500, 500) and world.released == 1, "another view's loaded ground is left alone")
	b._process(0.1)
	check(ModView.live.get_ref() == b, "the moving one closed, the next moves")
	for v: ModView in [a, b, c, d, e]:
		v.queue_free()
	world.queue_free()
	await get_tree().process_frame


func _view(element: Dictionary, shown: Dictionary) -> ModView:
	var v := ModView.new()
	v.seen = func() -> Dictionary: return shown
	v.show_element(element)
	add_child(v)
	v.size = Vector2(64, 64)
	v.set_process(false)
	return v
