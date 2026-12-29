extends SceneTree
## Machines move what Factorio's move (factorio_motion.gd, --machine-motion).
const Anim := preload("res://scripts/world/anim.gd")
const Library := preload("res://scripts/world/model_library.gd")
const ModelSkin := preload("res://scripts/world/model_skin.gd")
const FactorioMotion := preload("res://scripts/world/factorio_motion.gd")
var failures := 0


func _initialize() -> void:
	_run.call_deferred()


func _check(ok: bool, what: String) -> void:
	if not ok:
		printerr("FAIL ", what)
		failures += 1


func _mode(model: String, kind: String) -> String:
	var part := Library.AnimPart.new()
	part.model = model
	part.kind = kind
	return Anim._mode(part)


func _still() -> void:
	for model in ["boiler", "heat-exchanger", "solar-panel", "nuclear-reactor", "storage-tank"]:
		for kind in ["baked", "spin_flywheel", "gear_new"]:
			_check(_mode(model, kind) == "still", "%s %s stands still" % [model, kind])
		_check(_mode(model, "lit_charge") == "default", model + " still lights its lit parts")
	_check(_mode("steam-engine", "baked") == "default", "the steam engine moves")
	FactorioMotion.on = false
	_check(_mode("boiler", "baked") == "default", "old: the boiler moves")
	FactorioMotion.on = true


func _lab() -> void:
	_check(_mode("lab", "baked") == "still", "the lab turns nothing")
	_check(FactorioMotion.glow_style("", "lab_discharge") == "lab", "lab lights pulse")
	_check(FactorioMotion.glow_style("windows", "glass") == "lab", "anim_glow_windows pulses")
	_check(FactorioMotion.glow_style("", "biolab_bulb") == "", "the biolab's own glow stays")
	var lit := StandardMaterial3D.new()
	lit.resource_name = "lab_discharge"
	lit.emission_enabled = true
	var out := Library._factorio(lit, false, false, false) as ShaderMaterial
	_check(float(out.get_shader_parameter("glow_pulse")) > 0.0, "the lab's material pulses")
	FactorioMotion.on = false
	_check(FactorioMotion.glow_style("", "lab_discharge") == "", "old: steady")
	_check(_mode("lab", "baked") == "default", "old: the lab turns")
	FactorioMotion.on = true


## The height a bone is carried to, lowest less highest over the loop.
func _travel(bake: Dictionary, nodes: Array, bone: String) -> float:
	var joint: int = FactorioMotion.joint_names(bake, nodes).find(bone)
	_check(joint >= 0, bone + " is a bone")
	var image: Image = bake["image"]
	var low := INF
	var high := -INF
	for frame in image.get_height():
		var height := FactorioMotion.travel_at(image, joint, frame, FactorioMotion._rest_point(bake, nodes, joint))
		low = minf(low, height)
		high = maxf(high, height)
	return high - low


## The big mining drill: Placeholders' own sends its cutter down itself, timed with the ore its wheel lifts, and is
## left alone. The same drill with that dig taken out is one whose head only turns: the client sends that down.
func _drill() -> void:
	var path := "res://assets/models/packs/placeholders/big-mining-drill.glb"
	var nodes: Array = ModelSkin._read(path)["doc"]["nodes"]
	var bake := ModelSkin.bake(path)
	var own := _travel(bake, nodes, "DrillCutter")
	_check(own > FactorioMotion.PLUNGE * 0.5 and own < 0.5, "the drill digs itself (%.2f)" % own)
	_check(_travel(bake, nodes, "DrillHead") < 0.2, "and is left alone")
	var still := bake.duplicate()
	still["image"] = (bake["image"] as Image).duplicate()
	for bone in ["DrillHead", "DrillCutter"]:
		var joint: int = FactorioMotion.joint_names(still, nodes).find(bone)
		var at := FactorioMotion._rest_point(still, nodes, joint)
		var image: Image = still["image"]
		for frame in image.get_height():
			var row := image.get_pixel(joint * 3 + 1, frame)
			row.a -= FactorioMotion.travel_at(image, joint, frame, at) - at.y
			image.set_pixel(joint * 3 + 1, frame, row)
	FactorioMotion.on = false
	FactorioMotion.plunge(still, "big-mining-drill", nodes)
	for bone in ["DrillHead", "DrillCutter"]:
		_check(_travel(still, nodes, bone) < 0.2, "old: " + bone + " stays up")
	FactorioMotion.on = true
	FactorioMotion.plunge(still, "big-mining-drill", nodes)
	for bone in ["DrillHead", "DrillCutter"]:
		_check(_travel(still, nodes, bone) > 0.5, bone + " plunges")


func _run() -> void:
	_still()
	_lab()
	_drill()
	print("machine_motion_test: %d failures" % failures)
	quit(1 if failures else 0)
