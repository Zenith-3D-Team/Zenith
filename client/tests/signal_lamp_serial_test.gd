extends SceneTree
## Status lamps: a kept refresh (--signal-skip-same) stays kept through the bridge's `mst` unless a machine with a lamp
## changed its status. `mst` comes about twice a second on a working base, for any machine. Both kinds of lamp: the
## round glow, and the one on a model that has a lamp part of its own.
##
##   godot --headless --path client -s res://tests/signal_lamp_serial_test.gd

const TestWatchdog := preload("res://tests/test_watchdog.gd")
const ModGraphics := preload("res://scripts/world/mod_graphics.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")

var failures := 0


func _initialize() -> void:
	TestWatchdog.watch(self)
	_run.call_deferred()


func _check(cond: bool, what: String) -> void:
	print("PASS " if cond else "FAIL ", what)
	if not cond:
		failures += 1


func _run() -> void:
	_drill("electric-mining-drill", 3, false)
	_drill("big-mining-drill", 5, true)
	print("%d failure(s)" % failures)
	quit(1 if failures > 0 else 0)


func _drill(name: String, size: int, on_model: bool) -> void:
	var W: GDScript = load("res://scripts/world/world.gd")
	var Signals: GDScript = load("res://scripts/world/signal_lights.gd")
	Signals.lamp_on_model = on_model
	# (Made here: in the game the chunk is drawn again, with entities_changed, once a model comes.)
	load("res://scripts/world/model_library.gd").mesh_for_entity(name, "mining-drill", {}, 0)
	var white := [1, 1, 1, 1]
	ModGraphics.ents = {name: {"st": {"c": [white, white, white, white, white, white, white, white],
		"p": [0, 0, 0, 0, 0, 0, 0, 0]}}}
	var world: Node3D = W.new()
	var half := size * 0.5
	world.protos.add_entities([[1, name, "mining-drill", -half, -half, half, half, 1, 1, 1, size, size]])
	var chunk: Node3D = load("res://scripts/world/chunk_view.gd").new()
	world.chunks[Vector2i.ZERO] = chunk
	var rec = W.Rec.new()
	rec.unit = 700
	rec.key = 700
	rec.proto_id = 1
	rec.pos = Vector2(half, half)
	world.entities[700] = rec
	chunk.entities[700] = rec
	var sigs: Node3D = Signals.new()
	sigs.world = world
	sigs.protos = world.protos
	root.add_child(sigs)
	sigs.set_process(false)
	sigs._on_entities_changed(Vector2i.ZERO)
	_check(sigs._machines.has(Vector2i.ZERO) != on_model, "%s: the drill has its lamp %s" % [name, "on its model" if on_model else "as a round glow"])
	world._on_machine_states([700, 16 * 256])
	var drawn: Array = sigs._inputs_now(null)
	world._on_machine_states([9, 1 + 16 * 256])
	_check(sigs._inputs_now(null) == drawn, "a machine without a lamp said: nothing to draw again")
	world._on_machine_states([700, 16 * 256])
	_check(sigs._inputs_now(null) == drawn, "the same status again: nothing to draw again")
	world._on_machine_states([700, 3 + 16 * 256])
	var changed: Array = sigs._inputs_now(null)
	_check(changed != drawn, "another status: drawn again")
	world._on_machine_states([])
	_check(sigs._inputs_now(null) != changed, "no more of machines: drawn again")
	sigs.free()
	world.free()
	chunk.free()
	Signals.lamp_on_model = true
	ModGraphics.ents = {}
