extends RefCounted
## What the model reader (model_library.gd, on its job threads) and vehicle_clips.gd both ask about a
## vehicle's clip. A file of its own, since vehicle_clips.gd needs model_library.gd.

const Switches := preload("res://scripts/switches.gd")

## `--vehicle-clips=off`: a clip stands still on vehicles, and takes wheels it moves away from them.
static var clips := Switches.on("--vehicle-clips")


## Whether movers.gd or vehicle_anim.gd moves an `anim_` object of this name by the vehicle's own
## driving: it then keeps that motion when a clip moves it too. Only vehicles have such parts.
static func driven(node_name: String) -> bool:
	if not clips:
		return false
	var kind := node_name.trim_prefix("anim_")
	return kind.begins_with("wheel") or kind.begins_with("steer_front") or kind.begins_with("tread")
