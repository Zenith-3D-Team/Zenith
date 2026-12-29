extends SceneTree
## The model packs change while vehicles are driving (movers.gd models_changed): a car, a locomotive, a tank and a
## spidertron go from one pack to another, to the built-in models and back, with real files and the frames in between in
## which the new model is still loading. No script error, no rig left on meshes that are gone, and a clip starts again on
## the new model. The two packs are the starter pack's assembler as a car and a locomotive (it has a clip).
## godot --headless --audio-driver Dummy --path client -s res://tests/pack_change_vehicles_test.gd

const Library := preload("res://scripts/world/model_library.gd")
const Packs := preload("res://scripts/world/model_packs.gd")
const Movers := preload("res://scripts/world/movers.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")
const TestEnv := preload("res://tests/test_env.gd")

const DELTA := 1.0 / 60.0
## unit -> name, type, where it drives (y), and whether the test packs have a model with a clip for it
const STOCK := {1: ["car", "car", 0.0, true], 2: ["locomotive", "locomotive", 10.0, true], 3: ["tank", "car", 20.0, false],
	4: ["spidertron", "spider-vehicle", 30.0, false]}
const PERIODS := {"one": 2.0, "two": 5.0}  # the clip's seconds in each pack


class Errors:
	extends Logger
	var scripts: Array = []

	func _log_error(function: String, file: String, line: int, code: String, rationale: String, _editor: bool, type: int,
			_backtraces: Array[ScriptBacktrace]) -> void:
		if type == Logger.ERROR_TYPE_SCRIPT:
			scripts.append("%s:%d %s: %s %s" % [file.get_file(), line, function, code, rationale])


var fails := 0
var layer: Movers
var tick := 1000
var x := 0.0
var errors := Errors.new()


func _initialize() -> void:
	TestEnv.isolate("pack-change-vehicles")
	OS.add_logger(errors)
	_run.call_deferred()


func _check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _run() -> void:
	var packs := {"built in": []}
	for name: String in PERIODS:
		packs[name] = [_pack(name)]
	Library.ModelPacks.use(packs["one"])
	layer = Movers.new()
	layer.protos = ProtoDB.new()
	for unit: int in STOCK:
		var p := ProtoDB.EntityProto.new()
		p.id = unit
		p.name = STOCK[unit][0]
		p.type = STOCK[unit][1]
		layer.protos.entities[unit] = p
	root.add_child(layer)
	layer.set_process(false)
	layer.vehicles.set_process(false)
	if not layer.vehicles._ensure_native().has_method(&"vehicle_step_clips"):
		print("pack_change_vehicles_test: BLOCKED, rebuild AnimNative (vehicle_step_clips)")
		return _end(2)
	await _dressed("one", {})
	for name: String in ["two", "built in", "one"]:
		var old := {}
		for unit: int in STOCK:
			var rig: Variant = layer.vehicles._rigs.get(unit)
			old[unit] = rig.clips[0][0] if rig != null and not (rig.clips as Array).is_empty() else 0
		# As main.gd and the Model packs window do it (model_library.gd apply_packs), without the player's settings.
		Library.ModelPacks.use(packs[name])
		Library.choices_changed([], "*")
		layer.models_changed()
		for unit: int in STOCK:
			_check(not layer.vehicles._rigs.has(unit), "%s: the %s lets go of its old meshes" % [name, STOCK[unit][0]])
		await _dressed(name, old)
	_check(errors.scripts.is_empty(), "%d script errors, the first: %s" % [errors.scripts.size(), errors.scripts.slice(0, 2)])
	print("pack_change_vehicles_test: %s" % ("PASS" if fails == 0 else "%d FAILED" % fails))
	_end(0 if fails == 0 else 1)


func _end(code: int) -> void:
	OS.remove_logger(errors)
	layer.free()
	TestEnv.clean()
	quit(code)


## Drives until every vehicle has its model of pack `name`, then 60 frames more; what its rig and clip are then.
func _dressed(name: String, old: Dictionary) -> void:
	var frames := 0
	while frames < 3000 and (frames < 5 or not layer._waiting.is_empty() or layer._movers.size() < STOCK.size()):
		await _frame()
		frames += 1
	_check(layer._waiting.is_empty(), "%s: every vehicle has its model after %d frames" % [name, frames])
	var clip_from := x
	var loops := {}
	for unit: int in STOCK:
		loops[unit] = _loops(unit)
	for i in 60:
		await _frame()
	for unit: int in STOCK:
		var who := "%s: the %s" % [name, STOCK[unit][0]]
		var rig: Variant = layer.vehicles._rigs.get(unit)
		var clip := bool(STOCK[unit][3]) and PERIODS.has(name)
		_check((rig != null) == (clip or unit != 2), who + " has a rig (a train only for a clip)")
		if rig == null:
			continue
		for mi: Variant in rig.meshes:
			_check(is_instance_valid(mi) and (mi as Node).get_parent() == layer.node_of(unit), who + "'s rig holds the meshes it shows")
		_check((rig.clips as Array).size() == int(clip), who + "'s clip")
		if not clip or (rig.clips as Array).is_empty():
			continue
		var row: Array = rig.clips[0]
		_check(is_instance_id_valid(row[0]) and row[0] != old.get(unit, 0), who + "'s clip is the new model's")
		_check(is_equal_approx(row[2], 1.0 / float(PERIODS[name]) / 3.0), who + "'s clip has the new pack's speed: %.4f" % row[2])
		_check(float(loops[unit]) < 0.2, who + "'s clip starts again: %.3f" % loops[unit])
		var way := (x - clip_from) * float(row[2])
		_check(absf(fposmod(float(row[3]) - float(loops[unit]) + 0.5, 1.0) - 0.5 - way) < 0.05,
			who + "'s clip runs with the way driven: %.3f of a loop, %.3f expected" % [float(row[3]) - float(loops[unit]), way])


func _loops(unit: int) -> float:
	var rig: Variant = layer.vehicles._rigs.get(unit)
	return float(rig.clips[0][3]) if rig != null and not (rig.clips as Array).is_empty() else 0.0


## A frame of the game: everything a bit further east, at 1.5 tiles a second.
func _frame() -> void:
	tick += 1
	x += 0.025
	if tick % 2 == 0:
		var list: Array = []
		for unit: int in STOCK:
			list.append([unit, unit, int(x * 256.0), int(float(STOCK[unit][2]) * 256.0), 250])
		layer.handle({"t": "mv", "k": tick, "p": 2, "l": list})
	Library.poll()
	layer._process_movers(DELTA)
	layer.vehicles._animate(DELTA)
	await process_frame


func _pack(name: String) -> Dictionary:
	var starter := ProjectSettings.globalize_path("res://").path_join("../model-packs/starter").simplify_path()
	var dir := ProjectSettings.globalize_path("user://pack-change-" + name)
	DirAccess.make_dir_recursive_absolute(dir)
	var profile := {"parts": {"spin_gear": {"mode": "spin", "period": 2.0}, "baked": {"period": PERIODS[name]}}}
	for model: String in ["car", "locomotive"]:
		DirAccess.copy_absolute(starter.path_join("assembling-machine-1.glb"), dir.path_join(model + ".glb"))
	var info := FileAccess.open(dir.path_join("pack.json"), FileAccess.WRITE)
	info.store_string(JSON.stringify({"name": name, "animations": {"car": profile, "locomotive": profile}}))
	info.close()
	return Packs.folder_pack(dir, true)
