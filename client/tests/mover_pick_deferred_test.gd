extends SceneTree
## movers.gd pick_ray with --movers-dress-new: a mover whose dressing is put off keeps its node out of the tree until
## _dress_some, and global_transform of such a node is the identity (an engine error per call). The pick skips it, so
## a ray at the origin hits no deferred car piled there. Headless; waits for the car model as the game does.
##
##   godot --headless --audio-driver Dummy --path client --log-file <abs> -s res://tests/mover_pick_deferred_test.gd

const Movers := preload("res://scripts/world/movers.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")

class StubWorld extends Node3D:
	signal entities_changed(chunk: Vector2i)
	var entities := {}
	var chunks := {}

	func rail_height(_point: Vector2, was: float) -> float:
		return was

var layer
var frames := 0
var started := false


func _initialize() -> void:
	ModelLibrary.configure_from_command_line()
	var protos := ProtoDB.new()
	var p := ProtoDB.EntityProto.new()
	p.id = 1
	p.name = "car"
	p.type = "car"
	p.box_min = Vector2(-1.0, -1.0)
	p.box_max = Vector2(1.0, 1.0)
	protos.entities[1] = p
	var world := StubWorld.new()
	root.add_child(world)
	layer = Movers.new()
	layer.protos = protos
	layer.world = world
	layer.dress_new_budget = true
	layer.build_new_budget = false  # made at once, only the dressing put off
	root.add_child(layer)
	layer.set_process(false)
	process_frame.connect(_frame)


func _frame() -> void:
	ModelLibrary.poll()
	frames += 1
	layer._process_movers(1.0 / 60.0)
	if not started:
		if frames == 1:
			layer.handle({"t": "mv", "k": 100, "p": 2, "l": [[1, 1, 128, 128, 0]]})
		if layer._waiting.is_empty() and frames > 10 and layer.count() > 0:
			started = true
			Movers.dress_usec = 1  # every mover after this one is put off
			var list: Array = []
			for i in 30:
				list.append([100 + i, 1, 128, 128, 0])  # all piled at (0.5, 0.5), the origin's corner
			layer.handle({"t": "mv", "k": 101, "p": 2, "l": list})
			layer._end_frame()
			_check()  # now: the next frame's _dress_some would dress them
		elif frames > 900:
			print("mover_pick_deferred_test: SKIPPED, the car model did not load")
			quit(0)
		return


func _check() -> void:
	var deferred := 0
	for u in layer._node_movers:
		if not layer._node_movers[u].node.is_inside_tree():
			deferred += 1
	if deferred == 0:
		print("mover_pick_deferred_test: FAIL, nothing was put off (dress_usec 1)")
		quit(1)
		return
	# A ray straight down at the origin: the one dressed car sits at 0.5, 0.5 too, so aim at -40 where only an
	# identity-transform deferred car (box -1..1 at 0,0) could be hit... then at the origin itself.
	var hit: Array = layer.pick_ray(Vector3(0.0, 10.0, 0.0), Vector3.DOWN, ["car"])
	var tree_hit: bool = true
	if not hit.is_empty():
		var m = layer._node_movers.get(int(hit[0]))
		tree_hit = m != null and m.node.is_inside_tree()
	print("mover_pick_deferred_test: %d put off, ray at the origin hit %s" % [deferred, str(hit.slice(0, 1))])
	if not tree_hit:
		print("mover_pick_deferred_test: FAIL, a deferred mover was picked")
		quit(1)
		return
	print("mover_pick_deferred_test: OK")
	quit(0)
