extends Node3D
## Headless checks of a space platform's damaged foundation and what drifts away from it (platform_edge.gd,
## OverboardNative), and of deleting, bringing back and renaming a platform (platform_windows.gd, platform_panel.gd,
## the hub's name row in space_panels.gd, the map's list of surfaces in map_view.gd).

const PlatformEdge := preload("res://scripts/world/platform_edge.gd")
const PlatformPanel := preload("res://scripts/ui/factorio/platform_panel.gd")
const PlatformWindows := preload("res://scripts/ui/factorio/platform_windows.gd")
const SpacePanels := preload("res://scripts/ui/factorio/space_panels.gd")
const MapView := preload("res://scripts/ui/factorio/map_view.gd")
const MapCache := preload("res://scripts/ui/factorio/map_cache.gd")
const UiModel := preload("res://scripts/ui/factorio/ui_model.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")
const TestEnv := preload("res://tests/test_env.gd")

const IRON := 7


class FakeWorld:
	var surface_index := 5


class FakeScreen:
	extends Node
	var unit := 9
	var platform_windows: Control = null
	var picker: Control = null
	var _last := {}


var passes := 0
var fails := 0


func check(cond: bool, msg: String) -> void:
	if cond:
		passes += 1
	else:
		fails += 1
		print("FAIL: %s" % msg)


func _ready() -> void:
	_run.call_deferred()


func _run() -> void:
	TestEnv.isolate("platform_edge")
	Bridge.capture = []
	Bridge.bind_error = OK
	_test_cracks()
	_test_drift()
	_test_drift_memory()
	_test_windows()
	_test_hub()
	_test_map_list()
	TestEnv.clean()
	await get_tree().process_frame
	print("platform_edge_test: %d passed, %d failed" % [passes, fails])
	get_tree().quit(1 if fails > 0 else 0)


func _sent(t: String) -> Array:
	var out: Array = []
	for text in Bridge.capture:
		var msg = JSON.parse_string(text)
		if msg is Dictionary and msg.get("t", "") == t:
			out.append(msg)
	Bridge.capture.clear()
	return out


func _edge() -> PlatformEdge:
	var edge := PlatformEdge.new()
	var protos := ProtoDB.new()
	protos.add_items([[IRON, "iron-plate"]])
	edge.protos = protos
	edge.world = FakeWorld.new()
	add_child(edge)
	return edge


func _test_cracks() -> void:
	var edge := _edge()
	edge.handle({"t": "ptd", "si": 5, "l": [3, 2, 25, -4, -7, 49]})
	check(edge.crack_count() == 2, "a crack a damaged tile: %d" % edge.crack_count())
	check(edge.cracks == PackedFloat32Array([3.5, 2.5, 0.5, -3.5, -6.5, 0.98]),
		"in the middle of its tile, by how much of its health it lost: %s" % [edge.cracks])
	edge.handle({"t": "ptd", "si": 6, "l": []})
	check(edge.crack_count() == 2, "another surface's list is not this one's")
	edge.handle({"t": "ptd", "si": 5, "l": {}})
	check(edge.crack_count() == 0, "an empty list (Lua writes {}) mends them all")
	edge.handle({"t": "ptd", "si": 5, "l": [3, 2, 25]})
	edge.reset()
	check(edge.crack_count() == 0, "and so does another world")
	PlatformEdge.cracks_on = false
	edge.handle({"t": "ptd", "si": 5, "l": [3, 2, 25]})
	check(edge.crack_count() == 0, "--platform-damage=off: none")
	PlatformEdge.cracks_on = true
	edge.free()


func _test_drift() -> void:
	var was: bool = Bridge.world_ready
	Bridge.world_ready = true
	var edge := _edge()
	edge.set_process(false)
	var row := [IRON, 2432, 256, 77, -15, 1000, 2500]
	edge.handle({"t": "pej", "si": 5, "l": [row]})
	check(edge._nat != null, "the library has OverboardNative")
	if edge._nat == null:
		Bridge.world_ready = was
		return
	edge.set_process(false)
	edge.handle({"t": "pej", "si": 5, "l": [row, [IRON, 2432, 768, 77, 0, 1060, 2560]]})
	check(edge.item_count() == 2, "an item said again is the same one: %d" % edge.item_count())
	var at := func(tick: float) -> Array:
		var out: Array = []
		for spots: Array in (edge._nat.step(tick, 0.0) as Dictionary).values():
			out.append_array(spots)
		return out
	var born: Array = at.call(1000.0)
	check(born.size() == 1 and (born[0] as Vector3).is_equal_approx(Vector3(9.5, 0, 1)), "launched where the game says, on its tick: %s" % [born])
	# 60 ticks on: each tick the movement is 0.999 of the last (Factorio's ejected_item_friction).
	var want := 0.0
	var v := 77.0 / 256.0 / 60.0
	for i in 60:
		want += v
		v *= 0.999
	var later: Array = at.call(1060.0)
	check(later.size() == 2 and absf((later[0] as Vector3).x - 9.5 - want) < 0.001 and (later[0] as Vector3).z < 1.0,
		"after a second it has drifted %.4f tiles: %s" % [want, later])
	edge.step(1500.0)
	check(edge._cards.visible_item_count() == 2, "both are drawn: %d" % edge._cards.visible_item_count())
	edge.step(2500.0)
	check(edge.item_count() == 1, "the first vanishes on its tick")
	edge.step(3000.0)
	check(edge.item_count() == 0 and edge._cards.visible_item_count() == 0 and not edge.is_processing(), "then the last, and nothing is worked out")
	PlatformEdge.items_on = false
	edge.handle({"t": "pej", "si": 5, "l": [row]})
	check(edge.item_count() == 0, "--platform-overboard=off: none")
	PlatformEdge.items_on = true
	edge.free()
	Bridge.world_ready = was


## What step() handed out last must go: it runs every frame while anything drifts.
func _test_drift_memory() -> void:
	if not ClassDB.class_exists(&"OverboardNative"):
		return  # (_test_drift said so)
	var nat: RefCounted = ClassDB.instantiate(&"OverboardNative")
	for i in 200:
		nat.put(IRON + i % 4, Vector2(i, 1), Vector2(0.3, 0.0), 1000, 100000, 0.0)
	check(nat.count() == 200, "200 items: %d" % nat.count())
	var steps := func(n: int) -> void:
		for i in n:
			var places: Dictionary = nat.step(1001.0 + i % 500, 0.0)
			if places.size() != 4 or nat.turns().size() != 4:
				check(false, "four kinds, their places and turns: %d, %d" % [places.size(), nat.turns().size()])
				return
	steps.call(200)
	var grown: Array[float] = []  # (three times, the least counts: other threads take memory meanwhile, a leak is in each)
	for i in 3:
		var before := Performance.get_monitor(Performance.MEMORY_STATIC)
		steps.call(3000)
		grown.append(Performance.get_monitor(Performance.MEMORY_STATIC) - before if before > 0.0 else INF)
	check(grown.min() < 65536.0, "3000 steps keep nothing: %s bytes more" % [grown])
	# All of them said again are known; one that is gone is not, nor is any after clear().
	var fresh := 0
	for i in 200:
		fresh += int(nat.put(IRON + i % 4, Vector2(i, 1), Vector2(0.3, 0.0), 1000, 100000, 0.0))
	check(fresh == 0 and nat.count() == 200, "said again: none is new: %d" % fresh)
	check(nat.put(IRON, Vector2(0, 1), Vector2(0.3, 0.0), 1001, 2000, 0.0) and nat.put(IRON + 1, Vector2(0, 1), Vector2(0.3, 0.0), 1000, 2000, 0.0)
		and nat.put(IRON, Vector2(0, 2), Vector2(0.3, 0.0), 1000, 2000, 0.0) and nat.put(IRON, Vector2(0, 1), Vector2(0.4, 0.0), 1000, 2000, 0.0),
		"another tick, kind, place or speed is another item")
	nat.step(2000.0, 0.0)
	check(nat.count() == 200 and nat.put(IRON, Vector2(0, 2), Vector2(0.3, 0.0), 1000, 3000, 0.0), "one that is gone is forgotten: %d" % nat.count())
	nat.clear()
	check(nat.count() == 0 and nat.turns().is_empty() and nat.put(IRON, Vector2(0, 1), Vector2(0.3, 0.0), 1000, 100000, 0.0), "clear() forgets all")


const RECORD := {"i": 2, "n": "Orbiter", "loc": "nauvis", "st": "paused", "sp": 0.0, "pa": 1, "hub": 9}


func _plat(l: Array, dl = null, on := 0) -> Dictionary:
	var msg := {"t": "plat", "on": on, "here": "nauvis", "dest": [], "l": l, "k": 6000}
	if dl != null:
		msg["dl"] = dl
		msg["dt"] = 18000
	return msg


func _windows() -> Array:
	var panel := PlatformPanel.new()
	add_child(panel)
	var windows := PlatformWindows.new()
	add_child(windows)
	windows.panel = panel
	return [panel, windows]


func _press(windows: Control, node_name: String) -> bool:
	var b := windows.find_child(node_name, true, false) as Button
	if b == null or b.disabled:
		return false
	b.pressed.emit()
	return true


func _test_windows() -> void:
	var pair := _windows()
	var panel: PlatformPanel = pair[0]
	var windows: PlatformWindows = pair[1]
	var told: Array = []
	panel.deletion_ordered.connect(func(n: String, by: String) -> void: told.append([n, by]))
	panel.handle(_plat([RECORD]))
	check(not windows.can_edit(), "a bridge without `dl` can't delete platforms")
	windows.ask(2, "Orbiter")
	check(not windows.is_open(), "and nothing is asked")
	panel.handle(_plat([RECORD], {}))
	check(windows.can_edit() and panel.deleting.is_empty(), "with `dl` it can, an empty one from Lua ({}) too")
	_sent("plat_del")
	windows.ask(2, "Orbiter")
	var text := windows.find_child("Text", true, false) as Label
	check(windows.asks() and text != null and text.text.contains("5 minutes") and _sent("plat_del").is_empty(),
		"deleting asks first and says how long it can be undone: %s" % [text.text if text != null else ""])
	check(_press(windows, "Cancel") and not windows.is_open() and _sent("plat_del").is_empty(), "Back sends nothing")
	windows.ask(2, "Orbiter")
	check(_press(windows, "Confirm") and not windows.is_open(), "Confirm closes the question")
	var asked := _sent("plat_del")
	check(asked.size() == 1 and int(asked[0]["i"]) == 2 and not asked[0].has("c"), "and orders it: %s" % [asked])
	windows.ask(2, "Orbiter")
	Bridge.server_tick = 6000
	panel.handle(_plat([], [[2, "Orbiter", 17940, "Mia"]]))
	check(not windows.is_open(), "the question goes when somebody else deleted it")
	check(told == [["Orbiter", "Mia"]] and panel.platforms.is_empty(), "the chat hears of it once: %s" % [told])
	panel.handle(_plat([], [[2, "Orbiter", 17880, "Mia"]]))
	check(told.size() == 1, "not with every message")
	check(PlatformWindows.deleted_line("Orbiter", "Mia").contains("Orbiter") and PlatformWindows.deleted_line("Orbiter", "Mia").contains("Mia"), "with its name and by whom")
	windows.open_deleted()
	var line := windows.find_child("Platform2", true, false)
	check(windows.is_open() and not windows.asks() and line != null, "the window of the deleted platforms lists it")
	check(line != null and (line.get_child(1) as Label).text == "4:58" and (line.get_child(2) as Label).text == "Mia", "with the time left and who removed it")
	Bridge.server_tick = 6000 + 17880 - 60
	windows._process(0.0)
	check(line != null and (line.get_child(1) as Label).text == "0:01", "the time runs with the game's tick")
	check(_press(windows, "CancelDeletion"), "it has Cancel deletion")
	asked = _sent("plat_del")
	check(asked.size() == 1 and int(asked[0]["i"]) == 2 and int(asked[0].get("c", 0)) == 1, "which brings it back: %s" % [asked])
	panel.handle(_plat([RECORD], []))
	check(windows.find_child("Platform2", true, false) == null and windows.is_open(), "once it is back the window is empty")
	panel.reset()
	check(not windows.can_edit(), "another world: nothing to delete until its `plat` came")
	panel.handle(_plat([], [[3, "Old", 100, "Mia"]]))
	check(told.size() == 1, "one being deleted already when this client came is no news")
	check(PlatformWindows.clock_text(18000) == "5:00" and PlatformWindows.clock_text(3600 * 60 + 61) == "1:00:02" and PlatformWindows.clock_text(-5) == "0:00", "clock_text")
	check(PlatformWindows.clean_name("  a\tb\n ") == "ab" and PlatformWindows.clean_name("ä".repeat(60)).to_utf8_buffer().size() == 100
		and PlatformWindows.clean_name(" ") == "", "clean_name: what the bridge takes")
	Bridge.server_tick = 0
	windows.free()
	panel.free()


func _hub(screen: FakeScreen, n: String) -> Control:
	screen._last = {"hub": {"i": 2, "n": n, "st": "paused", "loc": "nauvis"}}
	return SpacePanels._platform_state(screen, screen._last["hub"])


func _test_hub() -> void:
	var pair := _windows()
	var panel: PlatformPanel = pair[0]
	var windows: PlatformWindows = pair[1]
	var screen := FakeScreen.new()
	screen.platform_windows = windows
	add_child(screen)
	panel.handle(_plat([RECORD]))
	var old := _hub(screen, "Orbiter")
	check(old.find_child("RenamePlatform", true, false) == null and old.find_child("DeletePlatform", true, false) == null, "an older bridge: the hub has neither button")
	old.free()
	panel.handle(_plat([RECORD], []))
	var box := _hub(screen, "[item=iron-plate] run")
	add_child(box)
	var field := box.find_child("PlatformNameField", true, false) as LineEdit
	var label := box.find_child("PlatformName", true, false) as Label
	check(field != null and not field.visible and _press(box, "RenamePlatform") and field.visible and not label.visible
		and field.text == "[item=iron-plate] run", "the pencil puts the name, rich text and all, in a text box")
	_sent("plat_name")
	field.text_submitted.emit("Orbiter 2 ")
	var named := _sent("plat_name")
	check(named.size() == 1 and int(named[0]["i"]) == 2 and named[0]["n"] == "Orbiter 2" and label.visible and label.text == "Orbiter 2",
		"Enter sends the new name: %s" % [named])
	_press(box, "RenamePlatform")
	field.text_submitted.emit("   ")
	check(_sent("plat_name").is_empty() and label.visible, "an empty one isn't sent")
	SpacePanels.refresh(screen, {"hub": {"i": 2, "n": "Third", "st": "paused", "loc": "nauvis"}})
	check(label.text == "Third", "a name somebody else gave shows")
	check(_press(box, "DeletePlatform") and windows.asks(), "the bin asks")
	windows.close()
	panel.handle(_plat([RECORD], [], 2))
	var aboard := _hub(screen, "Orbiter")
	var bin := aboard.find_child("DeletePlatform", true, false) as Button
	check(bin != null and bin.disabled, "with the character on the platform the bin is grey")
	aboard.free()
	box.free()
	screen.free()
	windows.free()
	panel.free()


func _test_map_list() -> void:
	var pair := _windows()
	var panel: PlatformPanel = pair[0]
	var windows: PlatformWindows = pair[1]
	var view := MapView.new()
	view.model = UiModel.new()
	view.cache = MapCache.new(view.model)
	add_child(view)
	view.platforms = panel
	view.platform_windows = windows
	var list := [{"si": 1, "name": "nauvis", "planet": "nauvis", "platform": "", "pf": 0},
		{"si": 4, "name": "platform-2", "planet": "", "platform": "Orbiter", "pf": 2}]
	view.model.map_surfaces = list
	panel.handle(_plat([RECORD]))
	view.refresh_surfaces()
	check(view.surfaces_panel.find_child("DeletePlatform", true, false) == null and view.surfaces_panel.find_child("DeletedPlatforms", true, false) == null,
		"an older bridge: the list has no bin")
	panel.handle(_plat([RECORD], []))
	view.refresh_surfaces()
	var row := view.surfaces_panel.find_child("Surface4", true, false)
	var bin := row.find_child("DeletePlatform", true, false) as Button if row != null else null
	check(bin != null and view.surfaces_panel.find_children("DeletePlatform", "Button", true, false).size() == 1, "a platform's row has a bin, a planet's none")
	if bin != null:
		bin.pressed.emit()
	check(windows.asks(), "and it asks")
	windows.close()
	# On board its bin is grey, and free again as soon as the character left, before the next `plat`.
	panel.list_changed.connect(view.refresh_surfaces)
	panel.handle(_plat([RECORD], [], 2))
	bin = view.surfaces_panel.find_child("DeletePlatform", true, false) as Button
	check(bin != null and bin.disabled, "on board the platform's bin is grey")
	panel.surface_changed(0, "nauvis")
	bin = view.surfaces_panel.find_child("DeletePlatform", true, false) as Button
	check(bin != null and not bin.disabled, "and free again when the character has left")
	var undelete := view.surfaces_panel.find_child("DeletedPlatforms", true, false) as Button
	check(undelete != null and undelete.theme_type_variation == &"", "beside Add space platform stands the button to the deleted ones")
	panel.handle(_plat([], [[2, "Orbiter", 18000, "Mia"]]))
	view.refresh_surfaces()
	undelete = view.surfaces_panel.find_child("DeletedPlatforms", true, false) as Button
	check(undelete != null and undelete.theme_type_variation == &"FGreenButton", "green while there are any")
	view.free()
	windows.free()
	panel.free()
