extends SceneTree
## A rebuilt chunk's wires: only a record with a red or green wire is looked at for a connector box. Most records
## have other extras and neither; a copper wire ("w") has no box either.
##
##   godot --headless --path client -s res://tests/wires_box_test.gd

const TestWatchdog := preload("res://tests/test_watchdog.gd")


func _initialize() -> void:
	TestWatchdog.watch(self)
	_run.call_deferred()


func _run() -> void:
	var W: GDScript = load("res://scripts/world/world.gd")
	var Counting: GDScript = load("res://tests/wires_box_counting.gd")
	var failures := 0
	if not Counting.connector_boxes or Counting._native() == null or not Counting._native().has_method(&"build_connectors"):
		print("SKIP no connector boxes here")
		quit(0)
		return
	var world: Node3D = W.new()
	world.protos.add_entities([[1, "iron-chest", "container", -0.5, -0.5, 0.5, 0.5, 1, 1, 1, 1, 1]])
	var chunk: Node3D = load("res://scripts/world/chunk_view.gd").new()
	world.chunks[Vector2i.ZERO] = chunk
	var extras: Array = [{"s": 1}, {"s": 1}, {"s": 1}, {"r": [5]}, {"g": [4]}, {"w": [2]}]
	for i in extras.size():
		var rec = W.Rec.new()
		rec.unit = i + 1
		rec.key = rec.unit
		rec.proto_id = 1
		rec.pos = Vector2(i + 0.5, 0.5)
		rec.extra = extras[i]
		world.entities[rec.unit] = rec
		chunk.entities[rec.unit] = rec
	var wires: Node3D = Counting.new()
	wires.world = world
	root.add_child(wires)
	wires.set_process(false)
	wires._rebuild(Vector2i.ZERO)
	var ok: bool = wires.asked == 2
	print("PASS " if ok else "FAIL ", "asked for a box: the 2 records with a red or green wire, of 6: %d" % wires.asked)
	failures += 0 if ok else 1
	wires.free()
	world.free()
	chunk.free()
	print("%d failure(s)" % failures)
	quit(1 if failures > 0 else 0)
