extends SceneTree
## Faults of the entity window under the player's mouse and keys (audit F123, F124, F125), each on the real
## window script: a click kept while a state rebuilds the window, the recipe chooser gone after a pick by
## search, and a condition menu that a state doesn't take away.
##   godot --headless --audio-driver Dummy --path client --log-file <abs> -s res://tests/window_input_test.gd
## One part alone: `-- --part=click|chooser|menu`.

const TestEnv := preload("res://tests/test_env.gd")
var MachineScreen: Script
var ProtoDB: Script
var EntityPanels: Script
var ScheduleEditor: Script

var fails := 0
var _box: HBoxContainer


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
	print("PASS: " if ok else "FAIL: ", what)


func _initialize() -> void:
	TestEnv.isolate("window_input_test")
	MachineScreen = load("res://scripts/ui/factorio/machine_screen.gd")
	ProtoDB = load("res://scripts/world/protos.gd")
	EntityPanels = load("res://scripts/ui/factorio/entity_panels.gd")
	ScheduleEditor = load("res://scripts/ui/factorio/schedule_editor.gd")
	create_timer(120.0).timeout.connect(func() -> void:
		print("FAIL: timed out (a script error?)")
		quit(1))
	_run.call_deferred()


## A new window in a row of its own, once the circuit window has docked beside it.
func _screen():
	if _box != null:
		_box.free()
	root.size = Vector2i(1920, 1080)  # headless has a tiny window: the gear would be scrolled out of it
	_box = HBoxContainer.new()
	root.add_child(_box)
	var screen = MachineScreen.new()
	screen.protos = ProtoDB.new()
	_box.add_child(screen)
	await _frames(2)
	screen.unit = 5
	return screen


func _frames(n := 3) -> void:
	for i in n:
		await process_frame


## The left button at `at`: Input's own state too, which a window asks whether it is still down.
func _mouse(at: Vector2, pressed: bool) -> void:
	var ev := InputEventMouseButton.new()
	ev.button_index = MOUSE_BUTTON_LEFT
	ev.button_mask = MOUSE_BUTTON_MASK_LEFT if pressed else 0
	ev.pressed = pressed
	ev.position = at
	ev.global_position = at
	Input.parse_input_event(ev.duplicate())
	Input.flush_buffered_events()
	root.push_input(ev, true)


func _move(at: Vector2) -> void:
	var ev := InputEventMouseMotion.new()
	ev.position = at
	ev.global_position = at
	root.push_input(ev, true)


func _click_over_update() -> void:
	var screen = await _screen()
	var msg := {"u": 5, "kind": "crafter", "recipe": "iron-gear-wheel", "status": "working", "rl": []}
	screen.handle(msg)
	await _frames()
	var gear: Button = screen.find_child("ChangeRecipe", true, false)
	check(gear != null, "the window has its gear button")
	if gear == null:
		return
	var heard := [0]
	gear.pressed.connect(func() -> void: heard[0] += 1)
	var at := gear.get_global_rect().get_center()
	_move(at)
	_mouse(at, true)
	msg["status"] = "item_ingredient_shortage"
	screen.handle(msg)
	await _frames()
	check(is_instance_valid(gear) and not gear.is_queued_for_deletion(), "a state while the button is down leaves it there")
	_mouse(at, false)
	await _frames()
	check(heard[0] == 1 and screen.choosing_recipe(), "... and the click arrives")

	screen = await _screen()
	msg = {"u": 5, "kind": "container", "status": "working", "cc": {"w": 1, "f": {"circuit_enable_disable": false}}, "sig": {"r": []}}
	screen.handle(msg)
	await _frames()
	var dock = screen.circuit_dock
	var held: Node = dock._circuit_frame.get_child(0) if dock._circuit_frame.get_child_count() > 0 else null
	check(held != null and dock.visible, "the circuit window is beside it")
	if held == null:
		return
	at = (held as Control).get_global_rect().get_center()
	_move(at)
	_mouse(at, true)
	msg["sig"] = {"r": [["iron-plate", 2]]}
	screen.handle(msg)
	await _frames()
	check(is_instance_valid(held) and not held.is_queued_for_deletion(), "new signals while the button is down leave the circuit window")
	_mouse(at, false)
	screen.handle(msg)
	await _frames()
	check(not is_instance_valid(held), "... and the next state draws them")


func _chooser_after_search() -> void:
	var screen = await _screen()
	var msg := {"u": 5, "kind": "crafter", "status": "no_recipe",
		"rl": [["iron-gear-wheel", "intermediate-products", "c", "d", "a", 1]]}
	screen.handle(msg)
	await _frames()
	check(screen.choosing_recipe() and screen.focus_search("gear"), "typing over the chooser starts a search")
	await _frames()
	var slot: Control = null
	for s in screen.find_children("*", "Control", true, false):
		if s.has_signal("clicked") and s.is_visible_in_tree() and not s.is_queued_for_deletion():
			slot = s
			break
	check(slot != null, "the recipe is shown")
	if slot == null:
		return
	slot.clicked.emit(MOUSE_BUTTON_LEFT, false)
	# The mod's answer.
	msg["recipe"] = "iron-gear-wheel"
	msg["status"] = "working"
	screen.handle(msg)
	await _frames()
	check(not screen.choosing_recipe() and screen.find_child("ChooserSearch", true, false) == null
		and screen.find_child("ChangeRecipe", true, false) != null, "the pick closes the chooser and shows the machine")


func _condition_menu() -> void:
	var holder := Control.new()
	root.add_child(holder)
	var add: MenuButton = ScheduleEditor.menu_button("+ Add wait condition", ["Time passed", "Inactivity"])
	holder.add_child(add)
	await _frames()
	check(not EntityPanels.choosing(holder), "a closed condition menu holds nothing")
	add.show_popup()
	await _frames()
	check(add.get_popup().visible and EntityPanels.choosing(holder), "an open condition menu is a choice the window waits for")
	holder.queue_free()


func _run() -> void:
	var part := ""
	for a in OS.get_cmdline_user_args():
		part = a.trim_prefix("--part=")
	if part == "" or part == "click":
		await _click_over_update()
	if part == "" or part == "chooser":
		await _chooser_after_search()
	if part == "" or part == "menu":
		await _condition_menu()
	TestEnv.clean()
	print("window_input_test: %d failures" % fails)
	quit(1 if fails > 0 else 0)
