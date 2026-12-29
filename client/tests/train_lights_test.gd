extends SceneTree
## Lights of the railway, machines' status lamps and the artillery flare: a train stop's two lamps by its state and how
## they blink, a machine's lamp by its status (signal_lights.gd, signal_glow.gdshader), red and blue lights at trains' ends and which headlights are out
## (train_lights.gd, movers.gd), and the flare lying on the ground (weapon_fx.gd).
##   godot --headless --audio-driver Dummy --path client --log-file <abs> -s res://tests/train_lights_test.gd

const TestEnv := preload("res://tests/test_env.gd")
const TrainLights := preload("res://scripts/world/train_lights.gd")
const ModGraphics := preload("res://scripts/world/mod_graphics.gd")
const FrameBudget := preload("res://scripts/world/frame_budget.gd")

# Loaded in _run, once the autoloads are there.
var SignalLights: Script
var WorldMirror: Script
var Movers: Script
var WeaponFx: Script
var SpriteFx: Script
var fails := 0


func _initialize() -> void:
	TestEnv.isolate("train-lights-test")
	_run.call_deferred()


func _check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _run() -> void:
	SignalLights = load("res://scripts/world/signal_lights.gd")
	WorldMirror = load("res://scripts/world/world.gd")
	Movers = load("res://scripts/world/movers.gd")
	WeaponFx = load("res://scripts/fx/weapon_fx.gd")
	SpriteFx = load("res://scripts/fx/sprite_fx.gd")
	_stops()
	_walls()
	_machines()
	_model_lamps()
	_machine_places()
	_trains()
	_flare()
	await process_frame
	print("train_lights_test: %s" % ("PASS" if fails == 0 else "%d FAILED" % fails))
	TestEnv.clean()
	quit(0 if fails == 0 else 1)


## The lamps drawn: how each blinks (its colour's alpha), and how many are red.
func _lamps(sigs: Node3D) -> Array:
	FrameBudget.test_next_frame()
	sigs._process(SignalLights.REFRESH)
	var how: Array = []
	var red := 0
	for c: Color in sigs._tints:
		how.append(int(c.a))
		red += int(c.g < c.r * 0.2)
	how.sort()
	return [how, red]


func _stops() -> void:
	_check(SignalLights.stop_lights, "stops' lights are on by default")
	var holder := Node3D.new()
	root.add_child(holder)
	var w: Node3D = WorldMirror.new()
	holder.add_child(w)
	w.set_process(false)
	w.protos.add_entities([[6, "train-stop", "train-stop", -0.9, -0.9, 0.9, 0.9, 180, 40, 40, 2, 2]])
	w.chunks[Vector2i.ZERO] = load("res://scripts/world/chunk_view.gd").new()
	w._add([500, 6, 16 * 256, 16 * 256, 0, {"n": "Iron"}])
	var sigs: Node3D = SignalLights.new()
	sigs.protos = w.protos
	sigs.world = w
	holder.add_child(sigs)
	sigs.set_process(false)
	sigs._on_entities_changed(Vector2i.ZERO)
	# Which lamps a state shows: 1 steady, 2 lit in the first half of the period, 3 in the second.
	var want := {0: [[], 0], 1: [[1, 1], 0], 2: [[2, 3], 0], 3: [[2, 2], 0], 4: [[2, 2], 2], 5: [[], 0]}
	_check(_lamps(sigs) == [[], 0], "a stop never heard of shows none")
	for state: int in want:
		w.handle({"t": "st", "l": [500, state]})
		w.flush_states()
		var got := _lamps(sigs)
		_check(got == want[state], "state %d: %s, wanted %s" % [state, got, want[state]])
	# Where they are: the model's two lamps, turned with it.
	w.handle({"t": "st", "l": [500, 1]})
	w.flush_states()
	_lamps(sigs)
	var at: Array = [sigs._spots[0], sigs._spots[1]]
	at.sort()
	var pack: Dictionary = load("res://scripts/world/model_library.gd").drawing_pack("train-stop", "train-stop", {"n": "Iron"}, 0)
	var lamps: Array = SignalLights.stop_lamps(str(pack.get("id", "")))
	_check(SignalLights.stop_lamps("builtin:fue5") != SignalLights.stop_lamps("another"), "a pack has places of its own")
	_check((at[0] as Vector3).is_equal_approx(Vector3(16, 0, 16) + lamps[0])
		and (at[1] as Vector3).is_equal_approx(Vector3(16, 0, 16) + lamps[1]), "a stop facing north has them west of it: %s" % [at])
	# The blink itself is the shader's: nothing is written again while the stop's state stays.
	_lamps(sigs)
	var kept: int = sigs.refreshes_kept
	_lamps(sigs)
	_check(sigs.refreshes_kept == kept + 1, "a stop whose state stays is not drawn again")
	var code := FileAccess.get_file_as_string("res://shaders/signal_glow.gdshader")
	_check(code.contains("f3d_anim_time") and code.contains("COLOR.a"), "the shader blinks by the colour's alpha on the animations' clock")
	_check(code.contains("blend_premul_alpha") and code.contains("ALPHA = lens"), "only a machine's lens covers what is behind it")
	# 200 stops stay far under the glows' cap.
	var states: Array = []
	for i in 200:
		w._add([1000 + i, 6, (i % 16) * 512, (i / 16) * 512, 4 * (i % 4), {"n": "Iron"}])
		states.append_array([1000 + i, 2])
	sigs._on_entities_changed(Vector2i.ZERO)
	w.handle({"t": "st", "l": states})
	w.flush_states()
	_lamps(sigs)
	_check(sigs.lit_count() == 402 and sigs.max_glows >= 402, "201 stops, 402 lamps: %d" % sigs.lit_count())
	# Another model comes in: chunks with a stop are read again a few a frame, not all at once.
	for i in 400:
		sigs._stop_chunks[Vector2i(i, 0)] = true
		w.chunks[Vector2i(i, 0)] = w.chunks[Vector2i.ZERO]
	sigs._models = Vector3i(-2, -2, -2)
	FrameBudget.test_next_frame()
	sigs._look_at_models()
	var waiting: int = sigs._redo.size()
	_check(int(FrameBudget.used.get(&"effects", 0)) > 0, "chunks are read again in the effects' slice of the frame")
	_check(waiting > 0 and waiting < 400, "400 chunks of 201 stops: %d wait for the next frames" % waiting)
	var frames := 0
	while not sigs._redo.is_empty() and frames < 400:
		sigs._timer = -1.0
		FrameBudget.test_next_frame()
		sigs._process(0.0)
		frames += 1
	_check(sigs._redo.is_empty(), "and all are read in the end, without a refresh between")
	for i in range(1, 400):
		w.chunks.erase(Vector2i(i, 0))
	SignalLights.stop_lights = false
	sigs.reset()
	sigs._on_entities_changed(Vector2i.ZERO)
	_check(_lamps(sigs) == [[], 0], "--stop-lights=off: none")
	SignalLights.stop_lights = true
	holder.queue_free()


## A wired wall beside a gate: a light on the gate's side, green while it opens or is open.
func _walls() -> void:
	var holder := Node3D.new()
	root.add_child(holder)
	var w: Node3D = WorldMirror.new()
	holder.add_child(w)
	w.set_process(false)
	w.protos.add_entities([[7, "stone-wall", "wall", -0.5, -0.5, 0.5, 0.5, 200, 200, 190, 1, 1],
		[8, "gate", "gate", -0.5, -0.5, 0.5, 0.5, 128, 128, 128, 1, 1]])
	for c: Vector2i in [Vector2i.ZERO, Vector2i(1, 0)]:
		w.chunks[c] = load("res://scripts/world/chunk_view.gd").new()
	# A wall, a gate east of it in the next chunk, a wall on its other side; another pair without a wire.
	w._add([600, 7, 31 * 256 + 128, 10 * 256 + 128, 0, {"r": [602]}])
	w._add([601, 8, 32 * 256 + 128, 10 * 256 + 128, 4, {}])
	w._add([602, 7, 33 * 256 + 128, 10 * 256 + 128, 0, {"r": [600]}])
	w._add([603, 7, 10 * 256 + 128, 10 * 256 + 128, 0, {}])
	w._add([604, 8, 11 * 256 + 128, 10 * 256 + 128, 4, {}])
	w._add([605, 7, 20 * 256 + 128, 10 * 256 + 128, 0, {"g": [600]}])
	var sigs: Node3D = SignalLights.new()
	sigs.protos = w.protos
	sigs.world = w
	holder.add_child(sigs)
	sigs.set_process(false)
	sigs.focus = Vector2(32, 10)
	for c: Vector2i in w.chunks:
		sigs._on_entities_changed(c)
	_check(_lamps(sigs) == [[], 0], "none by a gate never heard of")
	w.handle({"t": "st", "l": [601, 0, 604, 0]})
	w.flush_states()
	_check(_lamps(sigs) == [[1, 1], 2], "a shut gate: both walls red, none on a wall without a wire or a gate")
	for state in [[1, 0], [2, 0], [3, 2], [0, 2]]:
		w.handle({"t": "st", "l": [601, state[0]]})
		w.flush_states()
		var got := _lamps(sigs)
		_check(got == [[1, 1], state[1]], "gate state %d: %s, red wanted %d" % [state[0], got, state[1]])
	var at: Array = [sigs._spots[0], sigs._spots[1]]
	at.sort()
	_check(is_equal_approx(at[0].x, 31.5 + 0.375) and is_equal_approx(at[1].x, 33.5 - 0.375) and is_equal_approx(at[0].z, 10.5) and at[0].y > 0.3,
		"each on its wall's top, on the gate's side: %s" % [at])
	SignalLights.wall_lights = false
	sigs.reset()
	for c: Vector2i in w.chunks:
		sigs._on_entities_changed(c)
	_check(_lamps(sigs) == [[], 0], "--wall-lights=off: none")
	SignalLights.wall_lights = true
	holder.queue_free()


## What a status lamp shows: "" none, else its colour.
func _colour(sigs: Node3D) -> String:
	FrameBudget.test_next_frame()
	sigs._process(SignalLights.REFRESH)
	if sigs._tints.is_empty():
		return ""
	var c: Color = sigs._tints[0]
	return ("red" if c.g < 0.01 else "yellow") if c.r > 0.01 else "green"


func _machines() -> void:
	var red := [1, 0, 0, 1]
	var yellow := [1, 1, 0, 1]
	var ents_were := ModGraphics.ents
	var holder := Node3D.new()
	root.add_child(holder)
	var w: Node3D = WorldMirror.new()
	holder.add_child(w)
	w.set_process(false)
	w.protos.add_entities([
		[8, "electric-mining-drill", "mining-drill", -1.5, -1.5, 1.5, 1.5, 180, 180, 40, 3, 3],
		[9, "assembling-machine-1", "assembling-machine", -1.5, -1.5, 1.5, 1.5, 180, 180, 40, 3, 3]])
	w.chunks[Vector2i.ZERO] = load("res://scripts/world/chunk_view.gd").new()
	w._add([700, 8, 8 * 256, 8 * 256, 0, {}])
	w._add([701, 9, 12 * 256, 8 * 256, 0, {}])
	w._add([0, 8, 16 * 256, 8 * 256, 0, {}])
	var sigs: Node3D = SignalLights.new()
	sigs.protos = w.protos
	sigs.world = w
	holder.add_child(sigs)
	sigs.set_process(false)
	# (Made here: in the game the chunk is drawn again, with entities_changed, once a model comes.)
	load("res://scripts/world/model_library.gd").mesh_for_entity("electric-mining-drill", "mining-drill", {}, 0)
	ModGraphics.ents = {}
	sigs._on_entities_changed(Vector2i.ZERO)
	w.handle({"t": "mst", "l": [700, 16 * 256, 701, 16 * 256]})
	_check(_colour(sigs) == "", "no lamp without the graphics list")
	# The list comes after the machines. Its colours: idle, no ore, full, input missing, disabled, no power, working, low power.
	ModGraphics.ents = {"electric-mining-drill": {"st": {"c": [red, red, yellow, red, yellow, [0, 0, 0, 0], [0, 1, 0, 1], yellow],
		"p": [51, -96, 77, -64, 51, 51, -77, -64]}}, "assembling-machine-1": {}}
	ModGraphics.generation += 1
	_check(_colour(sigs) == "green" and sigs.lit_count() == 1, "the drill alone has a lamp, green while it works: %d" % sigs.lit_count())
	var bright: float = sigs._tints[0].g
	_check(sigs._tints[0].a == SignalLights.SOLID, "a solid lens, over the lamp the model itself has")
	sigs.darkness = 1.0
	_check(_colour(sigs) == "green" and is_equal_approx(sigs._tints[0].g, bright) and bright > 0.5, "as bright by day as by night: %.2f" % bright)
	sigs.darkness = 0.0
	var want := {0: "green", 1: "red", 2: "red", 3: "yellow", 4: "red", 5: "yellow", 6: "", 7: "yellow", 8: "red", 13: "red", 40: "red", 255: ""}
	for code: int in want:
		w.handle({"t": "mst", "l": [700, code + 16 * 256]})
		var got := _colour(sigs)
		_check(got == want[code], "status %d: %s, wanted %s" % [code, got, want[code]])
	_colour(sigs)
	var kept: int = sigs.refreshes_kept
	_colour(sigs)
	_check(sigs.refreshes_kept == kept + 1, "nothing is drawn again while no status changes")
	w.handle({"t": "mst", "l": []})
	_check(_colour(sigs) == "", "none once the bridge says no more of machines")
	# On the model's own lamp, turned with it.
	w.handle({"t": "mst", "l": [700, 16 * 256]})
	_colour(sigs)
	var pack := str(load("res://scripts/world/model_library.gd").drawing_pack("electric-mining-drill", "mining-drill", {}, 0).get("id", ""))
	var known: Dictionary = SignalLights.MACHINE_LAMPS.get(pack, {})
	_check(known.has("electric-mining-drill"), "the pack that draws the electric drill has its lamp's place: %s" % pack)
	if known.has("electric-mining-drill"):
		var p: Vector3 = known["electric-mining-drill"]
		_check((sigs._spots[0] as Vector3).is_equal_approx(Vector3(8, 0, 8) + p), "facing north: %s" % sigs._spots[0])
		var east: Vector3 = SignalLights.machine_lamp(w.protos.entity(8), 4, {}, Vector3(8, 0, 8))
		_check(east.is_equal_approx(Vector3(8.0 - p.z, p.y, 8.0 + p.x)), "facing east: %s" % east)
	# Many machines stay under the glows' cap.
	var states: Array = []
	for i in 300:
		w._add([2000 + i, 8, (i % 10) * 768, (i / 10) * 256, 0, {}])
		states.append_array([2000 + i, 3 + 16 * 256])
	sigs._on_entities_changed(Vector2i.ZERO)
	w.handle({"t": "mst", "l": states})
	_colour(sigs)
	_check(sigs.lit_count() == 301, "301 drills, 301 lamps: %d" % sigs.lit_count())
	var glows: int = sigs.max_glows
	sigs.max_glows = 100
	_colour(sigs)
	_check(sigs.lit_count() == 100, "never more than the cap: %d" % sigs.lit_count())
	sigs.max_glows = glows
	SignalLights.machine_lamps = false
	sigs.reset()
	sigs._on_entities_changed(Vector2i.ZERO)
	_check(_colour(sigs) == "", "--machine-state=old: none")
	SignalLights.machine_lamps = true
	ModGraphics.ents = ents_were
	ModGraphics.generation += 1
	holder.queue_free()


## A model with a lamp of its own (Placeholders' big drill) has that part lit in the status colour, and no round glow.
func _model_lamps() -> void:
	var models: GDScript = load("res://scripts/world/model_library.gd")
	var ents_were := ModGraphics.ents
	var holder := Node3D.new()
	root.add_child(holder)
	var w: Node3D = WorldMirror.new()
	holder.add_child(w)
	w.set_process(false)
	w.protos.add_entities([[10, "big-mining-drill", "mining-drill", -2.5, -2.5, 2.5, 2.5, 180, 180, 40, 5, 5]])
	w.chunks[Vector2i.ZERO] = load("res://scripts/world/chunk_view.gd").new()
	w._add([900, 10, 8 * 256, 8 * 256, 0, {}])
	w._add([901, 10, 20 * 256, 8 * 256, 4, {}])
	var sigs: Node3D = SignalLights.new()
	sigs.protos = w.protos
	sigs.world = w
	holder.add_child(sigs)
	sigs.set_process(false)
	var lamp: Array = models.lamp_of(models.mesh_for("big-mining-drill"))
	var box := AABB()
	if not lamp.is_empty():
		box = AABB(lamp[Mesh.ARRAY_VERTEX][0], Vector3.ZERO)
		for v: Vector3 in lamp[Mesh.ARRAY_VERTEX]:
			box = box.expand(v)
	_check(not lamp.is_empty() and box.size.length() < 0.5, "the model keeps its lamp part, and only that")
	var green := [0, 1, 0, 1]
	ModGraphics.ents = {"big-mining-drill": {"st": {"c": [green, green, green, green, green, [0, 0, 0, 0], green, green]}}}
	ModGraphics.generation += 1
	w.handle({"t": "mst", "l": [900, 16 * 256, 901, 16 * 256]})
	_colour(sigs)
	_check(_colour(sigs) == "green" and sigs.lit_count() == 2, "both drills' lamps, green: %d" % sigs.lit_count())
	_check(sigs._glows.multimesh.visible_instance_count == 0, "and no round glow: %d" % sigs._glows.multimesh.visible_instance_count)
	var known: Vector3 = (SignalLights.LAMP_STANDS["builtin:placeholders"]["big-mining-drill"] as AABB).get_center()
	var lit: Array = sigs.model_lamps()
	for at: Vector3 in [Vector3(8, 0, 8) + known, Vector3(20.0 - known.z, known.y, 8.0 + known.x)]:
		_check(lit.any(func(box: AABB) -> bool: return box.grow(0.1).has_point(at)), "on the front beam, turned with the drill: %s of %s" % [at, lit])
	_check(lit.all(func(box: AABB) -> bool: return box.size.length() < 0.5), "every direction's lamp stays little: %s" % [lit])
	var kept: PackedVector3Array = models.lamp_of(models.mesh_for("big-mining-drill"))[Mesh.ARRAY_VERTEX]
	var after := AABB(kept[0], Vector3.ZERO)
	for v: Vector3 in kept:
		after = after.expand(v)
	_check(after.is_equal_approx(box), "building the lamps leaves the model's kept lamp as it was: %s, %s before" % [after, box])
	w.handle({"t": "mst", "l": [900, 6 + 16 * 256, 901, 6 + 16 * 256]})
	_check(_colour(sigs) == "" and sigs.lit_count() == 0, "without power the model's lamp is left as it is")
	SignalLights.lamp_on_model = false
	sigs.reset()
	sigs._on_entities_changed(Vector2i.ZERO)
	w.handle({"t": "mst", "l": [900, 16 * 256, 901, 16 * 256]})
	_colour(sigs)
	_check(sigs.model_lamps().is_empty() and sigs._glows.multimesh.visible_instance_count == 2, "--lamp-on-model=off: the round glows")
	SignalLights.lamp_on_model = true
	ModGraphics.ents = ents_were
	ModGraphics.generation += 1
	holder.queue_free()


## A model of unknown shape: over the place the picture shows, as high as Factorio's two drills have theirs.
func _machine_places() -> void:
	var electric := {"p": [51, -96, 77, -64, 51, 51, -77, -64]}
	var big := {"p": [-64, -170, 134, -77, -64, 20, -134, -77]}
	for quarter in 4:
		for row: Array in [[electric, Vector2(3, 3)], [big, Vector2(5, 5)]]:
			var p: Array = row[0]["p"]
			var at: Vector3 = SignalLights._lamp_by_picture(row[0], quarter, row[1], false, Vector3.ZERO)
			_check(is_equal_approx(at.x, p[quarter * 2] / 64.0) and is_equal_approx(at.z - at.y, p[quarter * 2 + 1] / 64.0),
				"on the picture's lamp, facing %d: %s" % [quarter, at])
			_check(at.y >= 0.2 and at.y <= row[1].x * 0.25 and absf(at.z) <= row[1].y * 0.5, "on the building, facing %d: %s" % [quarter, at])
	var layer := {"n": [["lamp.png", 0, 0, 32, 32, 0.5, 0.5, -0.5, null]]}
	var by_layer: Vector3 = SignalLights._lamp_by_picture(layer, 2, Vector2(2, 2), false, Vector3.ZERO)
	_check(is_equal_approx(by_layer.x, 0.5) and is_equal_approx(by_layer.z - by_layer.y, -0.5), "without a light, where the picture is: %s" % by_layer)


func _carriage(layer: Node3D, unit: int, type: String, z: float, yaw: float) -> Variant:
	var m = Movers.Mover.new()
	m.unit = unit
	m.type = type
	m.on_rails = true
	m.node = Node3D.new()
	layer.add_child(m.node)
	m.node.position = Vector3(0.0, 0.0, z)
	m.node.rotation.y = yaw
	m.target = Vector3(0.0, 0.0, z)
	m.from = m.target
	m.yaw_goal = yaw
	layer._movers[unit] = m
	return m


## [light at its own front, at its own back] of a carriage.
func _ends(layer: Node3D, unit: int) -> Array:
	var out := [TrainLights.NONE, TrainLights.NONE]
	var pair: Array = layer.train_lights.lamps_of(unit)
	for side in pair.size():
		if pair[side] != null:
			out[side] = int(pair[side].get_meta("light"))
			_check(pair[side].get_child_count() == 2 and pair[side].get_parent() == layer._movers[unit].node, "two lamps on the carriage")
			var z: float = (pair[side].transform * (pair[side].get_child(0) as Node3D).position).z
			_check(signf(z) == (-1.0 if side == 0 else 1.0), "at the end they shine out of: %.1f" % z)
	return out


func _hear(layer: Node3D, units: Array, speed: int) -> void:
	layer.handle_trains({"t": "tr", "l": [[7, "on_the_path", 0, speed, 0, "", units]]})


func _count_lights(node: Node) -> int:
	var n := int(node is Light3D)
	for child in node.get_children():
		n += _count_lights(child)
	return n


func _trains() -> void:
	var none := [TrainLights.NONE, TrainLights.NONE]
	_check(TrainLights.on, "trains' end lights are on by default")
	var layer: Node3D = Movers.new()
	root.add_child(layer)
	layer.set_process(false)
	# North is -Z: a locomotive with two wagons behind it, all facing north.
	var loco = _carriage(layer, 1, "locomotive", 0.0, 0.0)
	_carriage(layer, 2, "cargo-wagon", 7.0, 0.0)
	_carriage(layer, 3, "cargo-wagon", 14.0, 0.0)
	_hear(layer, [1, 2, 3], 500)
	_check(_ends(layer, 1) == none and _ends(layer, 3) == none, "none by day")
	layer.set_night(1.0)
	layer.train_lights.place(layer._movers)
	var before := _count_lights(layer)
	_check(_ends(layer, 1) == none and _ends(layer, 2) == none and _ends(layer, 3) == [TrainLights.NONE, TrainLights.REAR],
		"moving: red on the last wagon's back only: %s %s %s" % [_ends(layer, 1), _ends(layer, 2), _ends(layer, 3)])
	_check(not layer._headlights_out(1), "the leading locomotive has its headlights on")
	var card: MeshInstance3D = layer.train_lights.lamps_of(3)[1].get_child(0)
	_check(is_equal_approx(float(card.get_instance_shader_parameter("glow")), 1.0), "lit at night")
	_hear(layer, [1, 2, 3], -500)
	_check(_ends(layer, 1) == [TrainLights.REAR, TrainLights.NONE] and _ends(layer, 3) == none, "backwards: red on the locomotive's front")
	_check(layer._headlights_out(1), "and its headlights are out")
	_hear(layer, [1, 2, 3], 0)
	_check(_ends(layer, 1) == [TrainLights.STAND_BY, TrainLights.NONE] and _ends(layer, 3) == [TrainLights.NONE, TrainLights.STAND_BY],
		"standing: blue at both ends")
	_check(layer._headlights_out(1), "no headlights standing")
	layer.driven = 1
	_check(not layer._headlights_out(1), "but those of the one the character sits in")
	layer.driven = 0
	# A second locomotive at the other end, facing out: it leads the train back.
	var tail = _carriage(layer, 4, "locomotive", 21.0, PI)
	_hear(layer, [1, 2, 3, 4], -500)
	_check(_ends(layer, 1) == [TrainLights.REAR, TrainLights.NONE] and _ends(layer, 3) == none and _ends(layer, 4) == none
		and not layer._headlights_out(4), "the locomotive at the other end leads it back")
	_hear(layer, [1, 2, 3, 4], 500)
	_check(_ends(layer, 4) == [TrainLights.REAR, TrainLights.NONE] and layer._headlights_out(4), "and shows red out of its own front behind it")
	# One locomotive alone, by the way it moves: its train's front can be either end of it.
	loco.from = loco.target + Vector3(0.0, 0.0, 1.0)
	_hear(layer, [1], -500)
	_check(_ends(layer, 1) == [TrainLights.NONE, TrainLights.REAR] and not layer._headlights_out(1), "alone and driving forwards")
	_check(_count_lights(layer) == before, "no real lights for any of it")
	tail.node.free()
	layer._movers.erase(4)
	_hear(layer, [], 0)
	_check(_ends(layer, 1) == none and not layer._headlights_out(1), "a train no longer heard of: none")
	layer.set_night(0.0)
	_hear(layer, [1, 2, 3], 0)
	_check(_ends(layer, 1) == none, "none by day")
	TrainLights.on = false
	layer.train_lights.clear()  # (a switch of the start: it never goes off with trains heard of)
	layer.set_night(1.0)
	_hear(layer, [1, 2, 3], 0)
	_check(_ends(layer, 1) == none and not layer._headlights_out(1), "--train-rear-lights=off: as before")
	TrainLights.on = true
	for unit: int in layer._movers:
		layer._movers[unit].node.free()
	layer._movers.clear()
	layer.free()


func _flare() -> void:
	var sprites: Node3D = SpriteFx.new()
	root.add_child(sprites)
	var w: Node3D = WeaponFx.new()
	root.add_child(w)
	w.set_process(false)
	w.sprites = sprites
	# Its picture is Factorio's: a stand-in under the name _pool gives it (no install in a test).
	var layer: Array = WeaponFx.FLARE_LAYER
	var key := "%s@%s:%dx%d:%d%s%s" % [str(layer[0]), str(layer[10]), int(layer[1]), int(layer[2]), int(layer[3]), "", "f"]
	sprites.add_pool(key, ImageTexture.create_from_image(Image.create(4, 4, false, Image.FORMAT_RGBA8)), Vector2.ONE, 1, 1.0, false, false, true, 8)
	w._pools[key] = key
	var fire := [8, "fire-flame", 0, 0, -1]
	w.handle({"t": "gf", "l": [9, "artillery-flare", 10 * 256, 20 * 256, -1] + fire, "si": 1, "fl": [9, 2560, 5120]})
	_check(w._ground.has(9) and w._ground[9].cards.size() == 1, "a flare lies on the ground: %s" % [w._ground.keys()])
	if w._ground.has(9) and w._ground[9].cards.size() == 1:
		var card = w._ground[9].cards[0][0]
		_check(card.pos.is_equal_approx(Vector3(10.0, 0.04, 20.0)) and is_equal_approx(card.size0, 258.0 / 32.0), "where it was thrown, as big as Factorio's")
		_check(not w._ground[9].fire, "it doesn't burn")
	w._update_ground(0.1)
	w.handle({"t": "gf", "l": fire})
	w._update_ground(0.5)
	_check(not w._ground.has(9), "gone once it is no longer listed")
	WeaponFx.flares_on = false
	w.handle({"t": "gf", "l": [10, "artillery-flare", 0, 0, -1]})
	_check(not w._ground.has(10), "--artillery-flares=off: none")
	WeaponFx.flares_on = true
	w.free()
	sprites.free()
