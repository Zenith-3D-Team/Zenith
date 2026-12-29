extends RefCounted
## Machines move what Factorio's sprites move, told by the model's and its nodes' names so that any
## pack's model gets it. --machine-motion=old: every model plays all the motion it has, as before.
const Switches := preload("res://scripts/switches.gd")
## Machines Factorio draws standing still (fire, glow and steam only): every moving part stays at rest.
const STILL := {"boiler": true, "heat-exchanger": true, "solar-panel": true, "nuclear-reactor": true,
	"storage-tank": true,
	# The lab turns nothing: its lights pulse (glow_style).
	"lab": true}

static var on := Switches.value("--machine-motion", "on") != "old"


## Whether this part of `model` stays at rest. Lit parts still light up.
static func stands_still(model: String, kind: String) -> bool:
	return on and STILL.has(model.get_slice("@", 0)) and not kind.begins_with("lit_")


## The glow style (ModelLibrary.GLOW_STYLES) of an emissive material or an `anim_glow_<glow>` node that
## has none of its own: the lab's lights pulse, by the node name anim_glow_windows or a material named lab_*.
static func glow_style(glow: String, material: String) -> String:
	if on and (glow == "windows" or material.begins_with("lab_")):
		return "lab"
	return ""


## How far the big mining drill's head sinks into the ground each loop, tiles (about what Factorio's
## big-mining-drill-drill sheet shows).
const PLUNGE := 0.6
## The bones that sink, by their names without case or underscores.
const PLUNGE_NODES := ["drillhead", "drillcutter"]


## The big mining drill's head goes down and up once a loop: added to its bones' height in the baked
## frames (`bake`: model_skin.gd's, 3 texels a joint, a row a frame). A model that already sends one of
## them down itself is left alone; a small bob of its own (the cutter's) goes on. `nodes`: the
## file's, for a drill moved as plain objects (`node_joints`).
static func plunge(bake: Dictionary, model: String, nodes: Array = []) -> void:
	var image: Image = bake.get("image")
	if not on or image == null or not model.begins_with("big-mining-drill"):
		return
	var names := joint_names(bake, nodes)
	var frames := image.get_height()
	var parts := PackedInt32Array()
	for joint in names.size():
		var node := names[joint].to_lower().replace("_", "")
		if not PLUNGE_NODES.any(func(prefix: String) -> bool: return node.begins_with(prefix)):
			continue
		var low := INF
		var high := -INF
		var at := _rest_point(bake, nodes, joint)
		for frame in frames:
			var height := travel_at(image, joint, frame, at)
			low = minf(low, height)
			high = maxf(high, height)
		if high - low > PLUNGE * 0.5:
			return
		parts.append(joint)
	for joint in parts:
		var x := joint * 3 + 1
		for frame in frames:
			var row := image.get_pixel(x, frame)
			row.a -= PLUNGE * (0.5 - 0.5 * cos(TAU * frame / frames))
			image.set_pixel(x, frame, row)


## Every joint's name: the bones', then the moved objects'.
static func joint_names(bake: Dictionary, nodes: Array) -> PackedStringArray:
	var names: PackedStringArray = (bake.get("names", PackedStringArray()) as PackedStringArray).duplicate()
	var of_node: Dictionary = bake.get("node_joints", {})
	names.resize(maxi(names.size(), int(bake.get("joints", 0))))
	for node: int in of_node:
		if node < nodes.size():
			names[int(of_node[node])] = str((nodes[node] as Dictionary).get("name", ""))
	return names


## How high a joint's own origin (at rest at `at`) stands in a frame: a part that only turns stays where it is.
static func travel_at(image: Image, joint: int, frame: int, at: Vector3) -> float:
	var row := image.get_pixel(joint * 3 + 1, frame)
	return row.r * at.x + row.g * at.y + row.b * at.z + row.a


## Where a joint's origin is at rest: a bone's by its bind matrix, an object's by its node's place.
static func _rest_point(bake: Dictionary, nodes: Array, joint: int) -> Vector3:
	var binds: Array = bake.get("binds", [])
	if joint < binds.size():
		return (binds[joint] as Transform3D).affine_inverse().origin
	var of_node: Dictionary = bake.get("node_joints", {})
	var node: Variant = of_node.find_key(joint)
	var at := Vector3.ZERO
	while node != null and int(node) < nodes.size():
		at = _node_transform(nodes[int(node)]) * at
		var parent: Variant = null
		for i in nodes.size():
			if (nodes[i] as Dictionary).get("children", []).any(func(c: Variant) -> bool: return int(c) == int(node)):
				parent = i
				break
		node = parent
	return at


static func _node_transform(node: Dictionary) -> Transform3D:
	var t: Array = node.get("translation", [0, 0, 0])
	var r: Array = node.get("rotation", [0, 0, 0, 1])
	var s: Array = node.get("scale", [1, 1, 1])
	return Transform3D(Basis(Quaternion(r[0], r[1], r[2], r[3]).normalized()) * Basis.from_scale(Vector3(s[0], s[1], s[2])),
		Vector3(t[0], t[1], t[2]))
