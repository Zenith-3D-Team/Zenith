extends Node3D
## Listing a chunk's working lights looks at the machines that may glow, not at its belts.

const WorldMirror := preload("res://scripts/world/world.gd")
const ChunkView := preload("res://scripts/world/chunk_view.gd")
const WorkingGlow := preload("res://scripts/world/working_glow.gd")
var fails := 0


func check(cond: bool, msg: String) -> void:
	if not cond:
		fails += 1
		print("FAIL: %s" % msg)


func _ready() -> void:
	_run.call_deferred()


func _run() -> void:
	var world := WorldMirror.new()
	add_child(world)
	var machine: String = WorkingGlow.MACHINES.keys()[0]
	world.protos.add_entities([[60, "transport-belt", "transport-belt", -0.5, -0.5, 0.5, 0.5, 120, 120, 120, 1, 1],
		[61, machine, "furnace", -0.5, -0.5, 0.5, 0.5, 120, 120, 120, 1, 1]])
	world.chunks[Vector2i.ZERO] = ChunkView.new()
	for i in 50:
		world._add([800 + i, 60, (i % 25) * 256 + 128, (10 + i / 25) * 256 + 128, 0])
	world._add([701, 61, 3 * 256 + 128, 3 * 256 + 128, 0])
	var glow := WorkingGlow.new()
	glow.world = world
	glow.protos = world.protos
	add_child(glow)
	glow._refresh()
	check(glow._chunk_machines.get(Vector2i.ZERO, []).size() == 1, "the machine is listed")
	check(glow.records_read == 1, "only the machine is looked at: %d of 51" % glow.records_read)
	glow.queue_free()
	world.queue_free()
	await get_tree().process_frame
	print("glow_listing_test: %d failed" % fails)
	get_tree().quit(1 if fails > 0 else 0)
