extends RefCounted
## A cargo wagon's doors: the model's parts `anim_door_wagon_w` and `_e` (left and right, facing north).
## movers.gd asks here when they stand open and how they are drawn. In Factorio's pictures each leaf,
## half the roof and the slope under it, draws back from the middle of the roof and from the foot of the
## slope towards the shoulder between them: a leaf folds up across the wagon towards its own origin.
## A pack.json `slide` (or `angle` and `axis`) moves it that way instead, `time` sets its seconds.
## A wagon model without these parts (every pack's but Placeholders') has no doors to move.

const Switches := preload("res://scripts/switches.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")

const KINDS := {"door_wagon_w": true, "door_wagon_e": true}
const FOLDED := Vector3(0.14, 0.14, 1.0)  # how much is left of an open leaf, along the model's axes
const SECONDS := 1.0  # as long as event_sounds.gd leaves between the opening sound and the opened one

## --wagon-doors=off: they stay shut.
static var on := Switches.on("--wagon-doors")


## THE RULE: whether a train in this state (`tr`) has its wagons' doors open. The sounds go by it too.
## Not yet seen in Factorio: it could also be only while an inserter works (docs/FACTORIO-CHECKS.md, N9 10).
static func stands_open(train_state: String) -> bool:
	return train_state == "wait_station"


## The door leaves under a mover's node: [MeshInstance3D, AnimPart] each.
static func of(node: Node3D) -> Array:
	var out: Array = []
	if not on:
		return out
	for child in node.get_children():
		var part: ModelLibrary.AnimPart = child.get_meta("part") if child.has_meta("part") else null
		# A pack that gives a leaf a stroke of its own (spin, cycle) or none (still) keeps that.
		if part != null and KINDS.has(part.kind) and str(part.animation.get("mode", "default")) in ["default", "hatch"]:
			out.append([child, part])
	return out


## How far (0 to 1) `doors` are open after `delta` seconds more towards `goal`.
static func moved(doors: Array, at: float, goal: float, delta: float) -> float:
	var part: ModelLibrary.AnimPart = doors[0][1]
	return move_toward(at, goal, delta / float(part.animation.get("time", SECONDS)))


static func place(doors: Array, at: float) -> void:
	for d: Array in doors:
		(d[0] as MeshInstance3D).transform = placed(d[1], at)


static func placed(part: ModelLibrary.AnimPart, at: float) -> Transform3D:
	var share := at * float(part.animation.get("open", 1.0))
	if part.slide != Vector3.ZERO:
		return part.turned(share)
	if part.animation.has("angle"):
		return part.turned(share * float(part.animation["angle"]))
	var fold := Basis.from_scale(Vector3.ONE.lerp(FOLDED, clampf(share, 0.0, 1.0)))
	return part.pivot * Transform3D(fold, Vector3.ZERO) * part.pivot.affine_inverse()
