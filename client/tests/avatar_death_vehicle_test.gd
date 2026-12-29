extends SceneTree
## A character that dies in a vehicle sits in nothing (avatar.gd left_by_death): no "Enter: get out" hint,
## driving keys or vehicle lights while dead. Run headless:
##   godot --headless --path client -s res://tests/avatar_death_vehicle_test.gd
## Prints "AVATAR DEATH VEHICLE FAILS: 0" when all pass; quits with 1 otherwise.

const Avatar := preload("res://scripts/player/avatar.gd")


func _initialize() -> void:
	var avatar = Avatar.new()
	avatar.vehicle = 7
	avatar.passenger = true
	avatar.vehicle_heading = 1.0
	avatar.left_by_death()
	var fails := 0 if avatar.vehicle == 0 and not avatar.passenger and is_nan(avatar.vehicle_heading) else 1
	avatar.free()
	print("AVATAR DEATH VEHICLE FAILS: %d" % fails)
	quit(1 if fails > 0 else 0)
