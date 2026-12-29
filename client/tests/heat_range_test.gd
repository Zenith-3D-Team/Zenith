extends SceneTree
## The tiles a held or hovered heat source keeps from freezing (heat_range.gd).
##   godot --headless --path client -s res://tests/heat_range_test.gd

var fails := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _init() -> void:
	_run.call_deferred()


func _run() -> void:
	var range_script: GDScript = load("res://scripts/player/heat_range.gd")
	var protos = load("res://scripts/world/protos.gd").new()
	protos.add_entities([[1, "heat-pipe", "heat-pipe", -0.3, -0.3, 0.3, 0.3, 100, 100, 100, 1, 1],
		[2, "heating-tower", "reactor", -1.2, -1.2, 1.2, 1.2, 100, 100, 100, 3, 3],
		[3, "inserter", "inserter", -0.2, -0.2, 0.2, 0.2, 100, 100, 100, 1, 1]])
	check(not range_script.on, "off unless --heat-range=on")
	range_script.on = true
	var model = load("res://scripts/ui/factorio/ui_model.gd").new()
	model.handle({"t": "planet", "name": "aquilo", "heat": [[1, 1], [2, 1]]})
	var pipe: Array = range_script.marks(model, protos.entity(1), Vector2(10.5, 4.5), 0)
	check(pipe.size() == 1 and pipe[0]["rects"] == [Rect2(9, 3, 3, 3)], "a heat pipe marks the tiles within 1: %s" % [pipe])
	var tower: Array = range_script.marks(model, protos.entity(2), Vector2(10.5, 4.5), 0)
	check(tower.size() == 1 and tower[0]["rects"] == [Rect2(8, 2, 5, 5)], "a tower marks one tile round itself: %s" % [tower])
	check(range_script.marks(model, protos.entity(3), Vector2(10.5, 4.5), 0).is_empty(), "an inserter heats nothing")
	model.handle({"t": "planet", "name": "nauvis", "heat": [[1, 1], [2, 1]]})
	check(range_script.marks(model, protos.entity(1), Vector2(10.5, 4.5), 0).is_empty(), "no marks where nothing freezes")
	model.handle({"t": "fz", "l": [7]})
	check(range_script.marks(model, protos.entity(1), Vector2(10.5, 4.5), 0).size() == 1, "a mod's planet where something froze")
	range_script.on = false
	check(range_script.marks(model, protos.entity(1), Vector2(10.5, 4.5), 0).is_empty(), "--heat-range=off")
	# player_input.gd asks for both, the held and the hovered one.
	var source := FileAccess.get_file_as_string("res://scripts/player/player_input.gd")
	check(source.count("HeatRange.marks(") == 2, "held and hovered sources are marked")
	print("heat_range_test: %s" % ("PASS" if fails == 0 else "FAILS %d" % fails))
	quit(1 if fails else 0)
