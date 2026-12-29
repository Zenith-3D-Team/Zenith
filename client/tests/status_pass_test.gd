extends Node3D
## An `mst` with no machine to mark makes no pass over the status icons (alert_icons.gd).

const WorldMirror := preload("res://scripts/world/world.gd")
const AlertIcons := preload("res://scripts/ui/factorio/alert_icons.gd")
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
	var icons := AlertIcons.new()
	icons._status_world = world
	icons._show_statuses()
	check(icons.status_passes == 0, "nothing to mark, nothing gone through: %d" % icons.status_passes)
	icons.free()
	world.queue_free()
	await get_tree().process_frame
	print("status_pass_test: %d failed" % fails)
	get_tree().quit(1 if fails > 0 else 0)
