extends Node
## What stays behind when another world is loaded (the welcome path, main.gd forget_last_world) and what
## the same world keeps after a reconnect; the map's panning while a text field has the keyboard, and map
## answers that come late.
##   godot --headless --audio-driver Dummy --path client res://tests/map_world_test.tscn

const TestEnv := preload("res://tests/test_env.gd")
const UiModel := preload("res://scripts/ui/factorio/ui_model.gd")
const Alerts := preload("res://scripts/ui/factorio/alerts.gd")
const AlertsConfig := preload("res://scripts/ui/factorio/alerts_config.gd")
const MapView := preload("res://scripts/ui/factorio/map_view.gd")
const MapCache := preload("res://scripts/ui/factorio/map_cache.gd")
const ModGui := preload("res://scripts/ui/factorio/mod_gui.gd")

var fails := 0
# Loaded at run time, after the autoloads (Bridge).
var Main: Script
var UpsGovernor: Script


class FakeUi:
	var map_view: Node
	var alerts: Node
	var mod_gui: Node


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)
	else:
		print("ok: ", what)


func _ready() -> void:
	_run.call_deferred()


func _run() -> void:
	TestEnv.isolate("map-world-test")
	Main = load("res://scripts/main.gd")
	UpsGovernor = load("res://scripts/world/ups_governor.gd")
	await _test_governor()
	await _test_new_world()
	await _test_mod_windows()
	_test_map_surface()
	_test_welcome_forgets()
	await _test_pan()
	await _test_late_answers()
	await _test_disabled()
	# (the checks)
	TestEnv.clean()
	print("map_world_test: %s" % ("PASS" if fails == 0 else "FAIL (%d)" % fails))
	get_tree().quit(1 if fails > 0 else 0)


## A governor holding a heavy world back.
func _held_governor() -> Node:
	var g: Node = UpsGovernor.new()
	add_child(g)
	g.set_process(false)
	g.level = 3
	g._caps = {"entity": 64.0}
	g._active[0] = true
	g.budget = 60
	g._no_gain_until = 500.0
	g._skip = {2: [900.0, 600.0]}
	return g


func _test_governor() -> void:
	var g := _held_governor()
	Main.forget_last_world(true, FakeUi.new(), g)
	check(g.level == 3 and g.budget == 60 and g._caps.size() == 1 and g._skip.size() == 1,
		"the same world again keeps what the governor holds back: level %d, budget %d" % [g.level, g.budget])
	Main.forget_last_world(false, FakeUi.new(), g)
	check(g.level == 0 and g.budget == UpsGovernor.BUDGET_DEFAULT and g._caps.is_empty() and g._skip.is_empty()
		and g._no_gain_until < 0.0 and not g._active.has(true),
		"another world starts unthrottled: level %d, budget %d, held %s" % [g.level, g.budget, g._caps])
	g.queue_free()


func _map(m) -> Node:
	var v: Node = MapView.new()
	v.cache = MapCache.new(m)
	v.model = m
	v.character = func() -> Array: return [Vector2.ZERO, 0.0]
	v.size = Vector2(800, 600)
	add_child(v)
	return v


func _al(m, a: Node, units: Array) -> void:
	var list: Array = []
	for u in units:
		list.append({"position": Vector2(u, 0), "si": 1, "name": "inserter", "unit": u, "subject": ""})
	m.alerts = [] if units.is_empty() else [{"kind": "destroyed", "entities": list, "count": units.size()}]
	m.alerts_known = true
	a._refresh()


func _test_new_world() -> void:
	var m := UiModel.new()
	var ui := FakeUi.new()
	ui.map_view = _map(m)
	ui.alerts = Alerts.new()
	ui.alerts.model = m
	add_child(ui.alerts)
	var beeps := [0]
	ui.alerts.alert_beep = func() -> void: beeps[0] += 1
	var v: Node = ui.map_view
	await get_tree().process_frame
	_al(m, ui.alerts, [1])
	v.history.push({"si": 0, "at": Vector2(10, 10), "zoom": 1.0})
	v.history.push({"si": 0, "at": Vector2(900, 900), "zoom": 1.0})
	v._patch_edges = PackedVector2Array([Vector2.ZERO, Vector2.ONE])
	Main.forget_last_world(true, ui, null)
	check(ui.alerts.map_marks().size() == 1 and ui.alerts.last_seen.has("destroyed") and v.history.entries.size() == 2
		and v._patch_edges.size() == 2, "the same world again keeps its alerts, the map's history and patch")
	v.planner._queue.append({"t": "build"})  # (a long line drawn on its map, still going out)
	Bridge.work_budget = {"q": 5}  # (the last world's load report)
	Main.forget_last_world(false, ui, null)
	check(Bridge.work_budget.is_empty(), "another world: not busy with the last one's load")
	check(v.planner._queue.is_empty(), "another world: the last one's map plans are not sent into it")
	check(ui.alerts.map_marks().is_empty() and ui.alerts.last_seen.is_empty() and not ui.alerts._buttons["destroyed"].visible,
		"another world: the last one's alert buttons, marks and times are gone (%s)" % [ui.alerts.last_seen])
	check(v.history.entries.is_empty() and not v.history.can(-1) and v._patch_edges.is_empty(),
		"another world: no back to the last one's places, no patch outline (%d places)" % v.history.entries.size())
	_al(m, ui.alerts, [7])
	check(beeps[0] == 0, "another world: the alerts already there don't sound on joining (%d beeps)" % beeps[0])
	ui.alerts.queue_free()
	v.queue_free()


func _test_mod_windows() -> void:
	var settings = load("res://scripts/menu/settings.gd")
	settings.set_value("interface", "mod_windows", true)
	var ui := FakeUi.new()
	ui.mod_gui = ModGui.new()
	ui.mod_gui.model = UiModel.new()
	add_child(ui.mod_gui)
	ui.mod_gui.handle({"t": "mgui", "ids": [3], "l": [{"i": 3, "r": "screen", "at": [10, 10], "e": {"t": "frame", "a": [{"t": "label", "c": "Old"}]}}]})
	Main.forget_last_world(true, ui, null)
	check(ui.mod_gui.count() == 1, "the same world again keeps the mods' windows")
	Main.forget_last_world(false, ui, null)
	check(ui.mod_gui.count() == 0, "another world: the last one's mod windows are gone (%d)" % ui.mod_gui.count())
	ui.mod_gui.queue_free()


func _test_map_surface() -> void:
	var m := UiModel.new()
	m.character_si = 1
	m.map_si = 3
	m.map_tags.append({"id": 1, "position": Vector2.ZERO, "text": "old", "icon_type": "", "icon_name": ""})
	m.new_welcome({}, true)
	check(m.map_si == 3 and m.map_tags.size() == 1, "the same world again keeps the map's surface and tags")
	m.new_welcome({}, false)
	check(m.map_si == 0 and m.map_tags.is_empty(),
		"another world: the map shows the character's surface, without the last one's tags (si %d)" % m.map_si)


func _test_pan() -> void:
	var v := _map(UiModel.new())
	await get_tree().process_frame
	if not InputMap.has_action("move_right"):
		InputMap.add_action("move_right")
	Input.action_press("move_right")
	check(v._pan_input() == Vector2.RIGHT, "the movement keys pan the map")
	for field: Control in [LineEdit.new(), TextEdit.new()]:
		add_child(field)
		field.grab_focus()
		check(v._pan_input() == Vector2.ZERO, "typing in a %s doesn't pan the map (%s)" % [field.get_class(), v._pan_input()])
		field.queue_free()
		await get_tree().process_frame
	Input.action_release("move_right")
	v.queue_free()


func _test_late_answers() -> void:
	var m := UiModel.new()
	var v := _map(m)
	var picks := [0]
	v.entity_picked.connect(func(_u: int, _p: int, _f: Vector2i) -> void: picks[0] += 1)
	v.open(true)
	await get_tree().process_frame
	var clicked := Vector2(500, 200)
	var asked: Vector2 = v.screen_to_tiles(clicked)
	v.right_click(clicked)
	var q: int = v._unghost.keys()[0]
	v.centre += Vector2(300, 100)
	m.unghost_answered.emit(q, 0)
	check(v.dialog.is_open() and v._tag_at.distance_to(asked) < 0.01,
		"a tag asked for before panning goes where the click was: %s, clicked %s" % [v._tag_at, asked])
	v.dialog.close()
	v.right_click(clicked)
	q = v._unghost.keys()[0]
	v.click_entity(clicked)
	var pick_q: int = v._click_q
	v.show_surface(5, false)
	m.unghost_answered.emit(q, 0)
	m.picked.emit(pick_q, 12, 1, Vector2i.ZERO)
	check(not v.dialog.is_open() and picks[0] == 0 and v._unghost.is_empty(),
		"another surface shown: the late answers open nothing (dialog %s, windows %d)" % [v.dialog.is_open(), picks[0]])
	v.queue_free()


func _test_disabled() -> void:
	var m := UiModel.new()
	var a: Node = Alerts.new()
	a.model = m
	add_child(a)
	a.alert_beep = func() -> void: pass
	var ac: Node = AlertsConfig.new()
	ac.alerts = a
	_al(m, a, [1])
	ac.set_flag("Entity destroyed", "disabled", true)
	check(a.map_marks().is_empty() and not a._buttons["destroyed"].visible, "a kind disabled leaves the bar at once")
	ac.set_flag("Entity destroyed", "disabled", false)
	check(a.map_marks().size() == 1 and a._buttons["destroyed"].visible, "and comes back at once when enabled")
	ac.queue_free()
	a.queue_free()


## The welcome is what calls forget_last_world. Main needs a whole game to run one, so its source is looked at.
func _test_welcome_forgets() -> void:
	var src: String = Main.source_code.replace("\r", "")
	var from := src.find("\nfunc _on_welcome(")
	var body := src.substr(from, src.find("\nfunc ", from + 1) - from)
	check(from >= 0 and body.contains("\n\tforget_last_world(same_save, hud.ui, ups_governor)\n"),
		"a welcome forgets what was remembered of another world (_on_welcome calls forget_last_world)")
