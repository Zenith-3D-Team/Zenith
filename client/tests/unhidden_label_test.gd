extends Node3D
## A display panel unhidden again (world.gd hide_record tells only ghost_hidden) gets its label back.

const WorldMirror := preload("res://scripts/world/world.gd")
const ChunkView := preload("res://scripts/world/chunk_view.gd")
const DisplayPanels := preload("res://scripts/world/display_panels.gd")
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
	world.protos.add_entities([[51, "display-panel", "display-panel", -0.5, -0.5, 0.5, 0.5, 120, 120, 120, 1, 1]])
	world.chunks[Vector2i.ZERO] = ChunkView.new()
	world._add([701, 51, 3 * 256 + 128, 3 * 256 + 128, 0, {"dpm": ["item", "iron-plate", "Iron", 1]}])
	var panels := DisplayPanels.new()
	panels.world = world
	add_child(panels)
	panels._sync_world()
	var r: WorldMirror.Rec = world.entities[701]
	r.extra["hid"] = 1
	world.hide_record(r)
	panels._panels[Vector2i.ZERO] = panels._find(Vector2i.ZERO)
	r.extra.erase("hid")
	world.hide_record(r)
	check(not panels._panels.has(Vector2i.ZERO), "unhidden, its chunk is looked at again")
	check(panels._find(Vector2i.ZERO).size() == 1, "and its message is found")
	panels.queue_free()
	world.queue_free()
	await get_tree().process_frame
	print("unhidden_label_test: %d failed" % fails)
	get_tree().quit(1 if fails > 0 else 0)
