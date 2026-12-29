extends SceneTree
## A stack picked out of a chest goes to a free inventory slot that takes it (audit F068): Factorio's
## transfer_stack refuses a slot filtered for another item.
##   godot --headless --audio-driver Dummy --path client --log-file <abs> -s res://tests/pick_free_slot_test.gd

const TestEnv := preload("res://tests/test_env.gd")
var FactorioUi: Script
var MachineScreen: Script

var fails := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
	print("PASS: " if ok else "FAIL: ", what)


func _initialize() -> void:
	TestEnv.isolate("pick_free_slot_test")
	FactorioUi = load("res://scripts/ui/factorio/factorio_ui.gd")
	MachineScreen = load("res://scripts/ui/factorio/machine_screen.gd")
	create_timer(120.0).timeout.connect(func() -> void:
		print("FAIL: timed out (a script error?)")
		quit(1))
	_run.call_deferred()


func _run() -> void:
	var stand := GDScript.new()
	stand.source_code = "extends Node\nvar cursor_quality = null\nvar cursor_item := \"\"\nfunc hold(item) -> void:\n\tcursor_item = item\n"
	stand.reload()
	var ui = FactorioUi.new()
	ui.player = stand.new()
	ui.screen = MachineScreen.new()
	ui.screen.unit = 7
	ui.screen._last = {"slots": {"chest": [{"item": "iron-plate", "count": 50}]}}
	var full := {"item": "coal", "count": 1}
	var cases := [
		[{2: "firearm-magazine"}, 3, "past a slot filtered for something else"],
		[{2: "iron-plate"}, 3, "an unfiltered slot before one filtered for it (the filter may be for another quality)"],
		[{2: "coal", 3: "iron-plate", 4: "coal"}, 3, "into the slot filtered for it when no unfiltered one is free"],
		[{}, 2, "into the first free slot without filters"],
		[{2: "coal", 3: "coal", 4: "coal"}, 0, "stays in the chest when no free slot takes it"],
	]
	for c in cases:
		ui.model.main_slots = [full.duplicate(), {}, {}, {}]
		ui.model.has_slots = true
		ui.model.main_filters = c[0]
		ui._pick_up("chest", 1, 7, "iron-plate", 0, 50)
		var went: int = int(ui.hand["index"]) if ui.hand.get("role") == "main" else 0
		check(went == c[1], "%s: slot %d, expected %d" % [c[2], went, c[1]])
	ui.screen.free()
	ui.player.free()
	ui.free()
	TestEnv.clean()
	print("pick_free_slot_test: %d failures" % fails)
	quit(1 if fails > 0 else 0)
