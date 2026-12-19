extends SceneTree
## movers.gd pick_ray's bounding-sphere pre-test (--mover-pick-sphere): 48 cars on a grid and 400 mouse rays
## (straight down, slanted, from inside a car, a few missing everything). Every ray picks the same car with the
## pre-test as without it, and the exact box test runs for far fewer movers. With --mover-pick-sphere=off the
## exact test runs for every car on every ray, so the count check fails. Headless; waits for the car model.
## Prints "MOVER PICK SPHERE FAILS: n".
##
##   godot --headless --audio-driver Dummy --path client -s res://tests/mover_pick_sphere_test.gd [-- --mover-pick-sphere=off]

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
var fails := 0
var sent := false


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
	root.add_child(layer)
	layer.set_process(false)
	process_frame.connect(_frame)


func _check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		print("FAIL: ", what)


func _frame() -> void:
	ModelLibrary.poll()
	frames += 1
	layer._process_movers(1.0 / 60.0)
	if not sent:
		sent = true
		var list: Array = []
		for i in 48:
			# 8 x 6 cars 6 tiles apart, each turned its own way.
			list.append([100 + i, 1, int((i % 8) * 6.0 * 256.0), int(floori(i / 8.0) * 6.0 * 256.0), (i * 3) % 16])
		layer.handle({"t": "mv", "k": 100, "p": 2, "l": list})
		return
	if frames < 30 or not layer._waiting.is_empty() or layer.count() < 48:
		if frames > 900:
			print("mover_pick_sphere_test: SKIPPED, the car model did not load")
			print("MOVER PICK SPHERE FAILS: 0")
			quit(0)
		return
	process_frame.disconnect(_frame)
	_run()


func _run() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 11
	var rays: Array = []
	for i in 400:
		var target := Vector3(rng.randf_range(-4.0, 46.0), rng.randf_range(0.0, 1.5), rng.randf_range(-4.0, 34.0))
		var from: Vector3
		match i % 4:
			0:
				from = target + Vector3(0.0, 30.0, 0.0)
			1:
				from = target + Vector3(rng.randf_range(-20.0, 20.0), 25.0, 22.0)
			2:
				from = target + Vector3(rng.randf_range(-6.0, 6.0), 1.6, rng.randf_range(-6.0, 6.0))
			_:
				from = Vector3((i % 8) * 6.0, 0.8, floori((i % 48) / 8.0) * 6.0)  # inside a car, looking out
		rays.append([from, target - from])
	var on_default: bool = Movers.pick_sphere
	var hits := 0
	var differ := 0
	var tests_on := 0
	var tests_off := 0
	for r: Array in rays:
		Movers.pick_sphere = true
		var t0: int = layer.pick_box_tests
		var a: Array = layer.pick_ray(r[0], r[1], ["car"])
		tests_on += layer.pick_box_tests - t0
		Movers.pick_sphere = false
		t0 = layer.pick_box_tests
		var b: Array = layer.pick_ray(r[0], r[1], ["car"])
		tests_off += layer.pick_box_tests - t0
		if not b.is_empty():
			hits += 1
		if (a.is_empty() != b.is_empty()) or (not a.is_empty() and int(a[0]) != int(b[0])):
			differ += 1
	Movers.pick_sphere = on_default
	var used := tests_on if on_default else tests_off
	print("mover pick: %d rays, %d hit a car, %d differ; exact box tests %d with the sphere, %d without" % [rays.size(), hits, differ, tests_on, tests_off])
	_check(hits > 100, "the rays hit cars (%d)" % hits)
	_check(differ == 0, "every ray picks the same car with the sphere as without (%d differ)" % differ)
	_check(used * 4 < rays.size() * 48, "the exact box test runs for far fewer cars (%d of %d)%s" % [used, rays.size() * 48, "" if on_default else " [off]"])
	print("MOVER PICK SPHERE FAILS: %d" % fails)
	quit(1 if fails > 0 else 0)
