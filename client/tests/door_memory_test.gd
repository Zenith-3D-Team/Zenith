extends Node3D
## Doors not looked at lately are forgotten (event_sounds.gd _open); those looked at are kept.

const EventSounds := preload("res://scripts/fx/event_sounds.gd")
var fails := 0


func check(cond: bool, msg: String) -> void:
	if not cond:
		fails += 1
		print("FAIL: %s" % msg)


func _ready() -> void:
	_run.call_deferred()


func _run() -> void:
	var sounds := EventSounds.new()
	var now := 100000
	for i in 300:
		sounds._open[i] = [false, 0]
	sounds._open["near"] = [true, now]
	sounds._forget_doors(now)
	check(sounds._open.size() == 1 and sounds._open.has("near"), "old doors are dropped, a seen one kept: %d" % sounds._open.size())
	sounds.free()
	await get_tree().process_frame
	print("door_memory_test: %d failed" % fails)
	get_tree().quit(1 if fails > 0 else 0)
