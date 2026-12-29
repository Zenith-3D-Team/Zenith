extends SceneTree
## Factorio's glow pictures on models without a glow (scripts/world/glow_layers.gd), uranium ore's light, and what heat
## makes glow by degree (scripts/world/anim.gd heat_changed). Without a Factorio install: made-up pictures stand in
## for its own.
##
##   godot --headless --path client -s res://tests/glow_layers_test.gd

const TestWatchdog := preload("res://tests/test_watchdog.gd")
const Anim := preload("res://scripts/world/anim.gd")
const GlowLayers := preload("res://scripts/world/glow_layers.gd")
const FrameBudget := preload("res://scripts/world/frame_budget.gd")
const MomentHold := preload("res://scripts/world/moment_hold.gd")
const FxPictures := preload("res://scripts/fx/fx_pictures.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")
const HEAT_PIPE := 1
const EXCHANGER := 2
const REACTOR := 3
const TOWER := 4
const CENTRIFUGE := 5
const ORE := 6
const IRON := 7
const BELT := 8

var WorldMirror: GDScript = null  # these need the autoloads, which come after this script
var WorkingGlow: GDScript = null
var FluidsPower: GDScript = null
var failures := 0


class Rec:
	var pos := Vector2.ZERO
	var fixed := Vector2i.ZERO
	var proto_id := 1
	var dir := 0
	var extra := {}
	var unit := 0
	var key: Variant = 0
	var chunk := Vector2i.ZERO


class StubChunk:
	var entities := {}
	var anim_groups: Array = []
	var anim_tick_groups: Array = []


class StubWorld extends Node3D:
	signal entities_changed(chunk: Vector2i)
	signal machines_said(list: Variant)
	var speeds := {}  # unit -> sixteenths
	var entities := {}
	var chunks := {}
	var working := {}
	var protos: ProtoDB
	var animator: Node
	var at := Vector2(16.0, 16.0)

	func focus() -> Vector2:
		return at

	func second_of(unit: int) -> int:
		return int(speeds.get(unit, 16))

	func chunk_of(p: Vector2) -> Vector2i:
		return Vector2i((p / 32.0).floor())


func check(cond: bool, what: String) -> void:
	print("PASS " if cond else "FAIL ", what)
	if not cond:
		failures += 1


func _initialize() -> void:
	WorldMirror = load("res://scripts/world/world.gd")
	WorkingGlow = load("res://scripts/world/working_glow.gd")
	FluidsPower = load("res://scripts/world/fluids_power.gd")
	TestWatchdog.watch(self)
	_run.call_deferred()


func _run() -> void:
	var world := StubWorld.new()
	root.add_child(world)
	world.protos = ProtoDB.new()
	world.protos.add_entities([[HEAT_PIPE, "heat-pipe", "heat-pipe", -0.5, -0.5, 0.5, 0.5, 1, 1, 1, 1, 1],
		[EXCHANGER, "heat-exchanger", "boiler", -1.5, -1.0, 1.5, 1.0, 1, 1, 1, 3, 2],
		[REACTOR, "nuclear-reactor", "reactor", -2.5, -2.5, 2.5, 2.5, 1, 1, 1, 5, 5],
		[TOWER, "heating-tower", "reactor", -1.5, -1.5, 1.5, 1.5, 1, 1, 1, 3, 3],
		[CENTRIFUGE, "centrifuge", "assembling-machine", -1.5, -1.5, 1.5, 1.5, 1, 1, 1, 3, 3],
		[ORE, "uranium-ore", "resource", -0.5, -0.5, 0.5, 0.5, 1, 1, 1, 1, 1],
		[IRON, "iron-ore", "resource", -0.5, -0.5, 0.5, 0.5, 1, 1, 1, 1, 1],
		[BELT, "transport-belt", "transport-belt", -0.5, -0.5, 0.5, 0.5, 1, 1, 1, 1, 1]])
	world.chunks[Vector2i.ZERO] = StubChunk.new()
	var anim := Anim.new()
	anim.world = world
	world.animator = anim
	root.add_child(anim)
	_heat(world, anim)
	await _layers(world, anim)
	_fit()
	_old_library(world)
	print("%d failure(s)" % failures)
	quit(1 if failures > 0 else 0)


func _add(world: StubWorld, unit: int, proto: int, pos: Vector2, extra := {}) -> Rec:
	var rec := Rec.new()
	rec.unit = unit
	rec.key = unit
	rec.proto_id = proto
	rec.pos = pos
	rec.fixed = Vector2i(pos * 256.0)
	rec.extra = extra
	world.entities[unit] = rec
	world.chunks[Vector2i.ZERO].entities[unit] = rec
	return rec


func _glow_group(world: StubWorld, anim: Anim, rec: Rec, type: String) -> Anim.Group:
	var group := Anim.Group.new()
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_custom_data = true
	mm.instance_count = 1
	group.mm = mm
	group.keys.append(rec.key)
	group.units.append(rec.unit)
	group.bases.append(Transform3D())
	group.stateful.append(Anim.state_source(type))
	group.hint_sg.append(0)
	group.customs.append(Anim.custom_for(rec, 1.0))
	Anim.place(group, anim, world.working)
	world.chunks[Vector2i.ZERO].anim_groups.append(group)
	return group


## What the model shader makes of an instance's state once it has settled (factorio_material.gdshaderinc anim_glow).
static func _settled(group: Anim.Group) -> float:
	var flags := floori(-group.customs[0].b - 1.0)
	if flags & 4 == 0:
		return 0.0
	var eighths := flags >> 12  # (above the machine's speed, 16 to 4080)
	return 1.0 if eighths == 0 else pow(float(eighths) / 8.0, 2.2)


## A library from before the glow pictures and the heat by degree: heat lights a pipe whole or not at all, no pictures.
func _old_library(world: StubWorld) -> void:
	var unit := 51
	_add(world, unit, HEAT_PIPE, Vector2(30.5, 30.5))
	var groups: Array = world.chunks[Vector2i.ZERO].anim_groups
	world.chunks[Vector2i.ZERO].anim_groups = []
	var was := Anim.heat_whole
	var anim := Anim.new()
	anim.world = world
	anim._nat = RefCounted.new()
	anim.heat_changed({unit: 349})
	check(anim.heat_working.is_empty() and Anim.heat_whole and not Anim.heat_shown(), "an older library: a pipe under 350 degrees is dark, no heated pictures")
	anim.heat_changed({unit: 350})
	check(anim.heat_working == {unit: 1}, "and lit whole from there: %s" % anim.heat_working)
	anim.heat_changed({})
	check(anim.heat_working.is_empty(), "dark again when no longer heard")
	anim.free()
	Anim.heat_whole = was
	world.chunks[Vector2i.ZERO].anim_groups = groups
	var shown := GlowLayers.enabled
	GlowLayers.enabled = true
	GlowLayers.new().free()
	check(GlowLayers.enabled, "the glow pictures stay on with a library that has them")
	check(NativeLibrary.is_old(RefCounted.new(), &"glow_lay", "nothing (a test)") and NativeLibrary.is_old(null, &"glow_lay", ""), "an object without the method is an older library's, none at all too")
	GlowLayers.enabled = shown


func _heat(world: StubWorld, anim: Anim) -> void:
	var pipe := _glow_group(world, anim, _add(world, 11, HEAT_PIPE, Vector2(2.5, 2.5)), "heat-pipe")
	var exchanger := _glow_group(world, anim, _add(world, 12, EXCHANGER, Vector2(8.5, 3.0)), "boiler")
	var reactor := _glow_group(world, anim, _add(world, 13, REACTOR, Vector2(20.5, 8.5)), "reactor")
	world.working[12] = 1
	anim.state_changed(world.entities[12])
	check(_settled(pipe) == 0.0 and is_equal_approx(_settled(exchanger), pow(0.25, 2.2)), "no temperature heard: a heat pipe is dark, a working heat exchanger glows as at 500 degrees")
	var fluids: Node3D = FluidsPower.new()
	# (fluids_power.gd takes only the real world: one outside the scene, with this test's animator.)
	var heard : Node3D = WorldMirror.new()
	var own: Anim = heard.animator
	heard.animator = anim
	fluids.world = heard
	var pipes: Array[float] = []
	var exchangers: Array[float] = []
	var k := 0
	for t: int in [300, 350, 400, 700, 1000]:
		k += 1
		fluids.handle({"t": "ht", "k": k, "part": 1, "parts": 1, "l": [11, t, 12, t, 13, t], "hr": [TOWER, 50, 1000]})
		pipes.append(_settled(pipe))
		exchangers.append(_settled(exchanger))
	check(pipes[0] == 0.0 and pipes[1] == 0.0 and pipes[2] > 0.0 and pipes[2] < pipes[3] and pipes[3] < pipes[4] and pipes[4] == 1.0,
		"a heat pipe glows by degree at 300, 350, 400, 700 and 1000: %s" % [pipes])
	check(exchangers == pipes, "a heat exchanger glows by its heat too: %s" % [exchangers])
	check(_settled(reactor) == 0.0, "a reactor's glowing part is its working light, not its heat")
	var before := pipe.customs[0]
	k += 1
	fluids.handle({"t": "ht", "k": k, "part": 1, "parts": 1, "l": [11, 990, 12, 1000, 13, 1000]})
	check(pipe.customs[0] == before, "a few degrees inside the same eighth write nothing")
	check(anim.heat_range(TOWER) == Vector2(50.0, 1000.0) and anim.heat_range(HEAT_PIPE) == Vector2(350.0, 1000.0), "the bridge's hr: the heating tower glows from 50 degrees")
	k += 1
	fluids.handle({"t": "ht", "k": k, "part": 1, "parts": 1, "l": []})
	check(_settled(pipe) == 1.0 and _settled(exchanger) == 1.0, "walked out of the bridge's radius: each keeps the last heat heard")
	k += 1
	fluids.handle({"t": "ht", "k": k, "part": 1, "parts": 3, "l": [11, 600], "hr": [HEAT_PIPE, 100, 600]})
	fluids.handle({"t": "ht", "k": k, "part": 3, "parts": 3, "l": [12, 400]})
	check(anim.heat_range(HEAT_PIPE) == Vector2(100.0, 600.0) and _settled(pipe) == 1.0, "hr in the first of three parts counts, for pipes already known too")
	check(fluids.heat == {11: 600, 12: 400}, "a lost part leaves what it held as it was: %s" % fluids.heat)
	anim.set_heat_range(HEAT_PIPE, Anim.HEAT_RANGE)
	# Edges between eighths: 7/8 begins at 878 degrees, and is only left five below or above.
	var steps: Array[int] = []
	for t: int in [900, 879, 876, 874, 872, 876, 881, 884]:
		k += 1
		fluids.handle({"t": "ht", "k": k, "part": 1, "parts": 1, "l": [11, t]})
		steps.append(floori(-pipe.customs[0].b - 1.0) >> 12)
	check(steps == [7, 7, 7, 7, 6, 6, 6, 7], "a pipe wavering about an edge keeps its step: %s" % [steps])
	# A heat exchanger never heard of glows as at 500 degrees while it works, dark when it doesn't.
	var far := _glow_group(world, anim, _add(world, 14, EXCHANGER, Vector2(28.5, 3.0)), "boiler")
	var idle := _settled(far)
	world.working[14] = 1
	anim.state_changed(world.entities[14])
	check(idle == 0.0 and is_equal_approx(_settled(far), pow(0.25, 2.2)), "an exchanger too far to be heard: %.3f idle, %.3f working" % [idle, _settled(far)])
	var ask := func(was: Array, working: Dictionary, temps: Dictionary, focus: Vector2) -> Array:
		return ClassDB.instantiate(&"AnimNative").call(&"glow_machine_changes", PackedInt64Array([13, 14]), PackedVector2Array([Vector2(20.5, 8.5), Vector2(28.5, 3.0)]),
			PackedVector2Array([Vector2.ZERO, Vector2(350.0, 1000.0)]), PackedInt32Array(was), world.entities, working, temps, focus, 40.0, 500.0)
	var first: Array = ask.call([-2, -2], {13: 1, 14: 1}, {}, Vector2.ZERO)
	check(first[0] == PackedInt32Array([0, 1]) and first[1] == PackedInt32Array([1, 1 + 2 * 7]), "their pictures: a working one, and one as at 500 degrees: %s" % [first])
	check(ask.call([1, 15], {13: 1, 14: 1}, {}, Vector2.ZERO)[0].is_empty(), "nothing changed: nothing to do")
	check(ask.call([1, 15], {14: 0}, {14: 1000}, Vector2.ZERO)[1] == PackedInt32Array([0, 64]), "one stopped, one stopped but hot")
	check(ask.call([1, -1], {13: 1, 14: 1}, {}, Vector2(68.3, 8.5))[1] == PackedInt32Array([1, -1]) and ask.call([1, 15], {13: 1, 14: 1}, {}, Vector2(69.0, 8.5))[0] == PackedInt32Array([0]),
		"at the edge of the radius a shown one stays for 8 tiles more")
	world.entities.erase(14)
	world.chunks[Vector2i.ZERO].entities.erase(14)
	anim._prune_heat()
	check(not anim.heat_working.has(14) and anim.heat_temps.has(11), "an entity that is gone is forgotten")
	Anim.heat_glow = true
	anim.heat_whole = true
	anim._heat_kinds.clear()
	k += 1
	fluids.handle({"t": "ht", "k": k, "part": 1, "parts": 1, "l": [11, 400, 12, 100]})
	check(_settled(pipe) == 1.0 and _settled(exchanger) == 1.0 and not Anim.heat_shown(),
		"--heat-glow=onoff: a heat pipe whole from 350 degrees, an exchanger by its work, a reactor's picture none")
	k += 1
	fluids.handle({"t": "ht", "k": k, "part": 1, "parts": 1, "l": []})
	check(_settled(pipe) == 0.0, "and dark when no longer heard")
	anim.heat_whole = false
	anim.heat_working.clear()
	anim.heat_temps = {}
	anim._heat_kinds.clear()
	fluids.free()
	heard.animator = own
	heard.free()


func _picture(key: String, layers: GlowLayers, spec: Dictionary) -> void:
	var p := GlowLayers.Picture.new()
	p.tried = true
	for i in 2:
		if spec.has(["work", "heat"][i]):
			var image := Image.create(64, 64, false, Image.FORMAT_RGBA8)
			image.fill(Color.GREEN)
			p.textures[i] = ImageTexture.create_from_image(image)
			p.rects[i] = Vector4(-1.0, -1.0, 2.0, 2.0)
	layers._pictures[key] = p


## A frame of the glow and of its layers (the engine's own frames count for nothing here).
func _frame(glow: Node3D, delta: float) -> void:
	FrameBudget.test_next_frame()
	glow._process(delta)
	glow.layers._process(delta)


func _layers(world: StubWorld, anim: Anim) -> void:
	var glow: Node3D = WorkingGlow.new()
	glow.world = world
	root.add_child(glow)
	var layers: GlowLayers = glow.layers
	for name: String in GlowLayers.MACHINES:
		for side in 4:
			_picture("%s|%d" % [name, side], layers, GlowLayers.MACHINES[name])
	_picture("uranium-ore", layers, {"work": true})
	world.entities.erase(12)
	world.chunks[Vector2i.ZERO].entities.erase(12)
	_add(world, 21, CENTRIFUGE, Vector2(10.5, 20.5))
	for i in 5:
		_add(world, 30 + i, ORE, Vector2(20.5 + i, 25.5), {"a": 20000 if i == 0 else 60})
	_add(world, 40, IRON, Vector2(20.5, 28.5))
	_add(world, 41, BELT, Vector2(24.5, 25.5))
	world.entities_changed.emit(Vector2i.ZERO)
	# Models are made as they are asked for: until those here are there.
	var until := Time.get_ticks_msec() + 20000
	for pid: int in [REACTOR, CENTRIFUGE]:
		var proto := world.protos.entity(pid)
		while Time.get_ticks_msec() < until and not ModelLibrary.resolve_entity(proto.name, proto.type, {}, 0)[0]:
			ModelLibrary.poll()
			await process_frame
	world.working[13] = 1
	world.working[21] = 1
	anim.heat_changed({13: 1000})
	while Time.get_ticks_msec() < until and layers.counts() != Vector2i(2, 5):
		_frame(glow, WorkingGlow.REFRESH)
		await process_frame
	check(layers.counts() == Vector2i(2, 5), "a burning reactor and a working centrifuge have their pictures, five tiles of uranium ore theirs, iron ore none: %s" % layers.counts())
	if layers.counts().x != 2:
		return
	var custom := func(unit: int) -> Color:
		var at: Array = layers._units[unit]
		return (at[0] as GlowLayers.Batch).custom[at[1]]
	var heat := func(unit: int) -> float:
		var at: Array = layers._units[unit]
		return (at[0] as GlowLayers.Batch).heat[at[1]].g
	check(custom.call(13).b == 1.0 and heat.call(13) == 1.0 and heat.call(21) == 0.0, "the reactor is hot (%s), the centrifuge has no heat" % heat.call(13))
	var reactor_material := (layers._units[13][0] as GlowLayers.Batch).material
	var shrunk: Vector2 = reactor_material.get_shader_parameter(&"fit_y")
	check(reactor_material.render_priority < 0 and (layers._ores.values()[0] as MultiMeshInstance3D).material_override.render_priority < 0, "drawn before smoke, which has 0 and more")
	check(shrunk.y > 0.5 and shrunk.y < 1.0, "the reactor's model is taller than Factorio's picture: the picture is stretched over it (%.2f)" % shrunk.y)
	var ore: MultiMeshInstance3D = layers._ores.values()[0]
	var buffer: PackedFloat32Array = layers._ore_bufs[Vector2i.ZERO]
	check(ore.multimesh.instance_count == 5 and buffer.size() == 80 and buffer[3] == 20.5 and buffer[11] == 25.5 and buffer[13] == 0.0 and buffer[29] == 7.0,
		"rich ore takes the first row of the sheet, 60 left the eighth")
	check(is_equal_approx(buffer[15], 0.36) and is_equal_approx(buffer[79], 0.15), "the light reaches the rich rocks' height, on a tile with a belt less than the belt's (%.2f, %.2f)" % [buffer[15], buffer[79]])
	world.entities_changed.emit(Vector2i.ZERO)
	_frame(glow, WorkingGlow.REFRESH)
	check(layers._ores.values()[0] == ore and layers._ore_recs.is_empty(), "a chunk rebuilt with the same ores keeps what is drawn")
	# The game's graphics list says other stages for the ore: its rocks and its light go by the same ones.
	var stages := ModelLibrary.staged_ores
	ModelLibrary.staged_ores = stages.duplicate()
	ModelLibrary.staged_ores["uranium-ore"] = [70000, 60, 50, 40, 30, 20, 10, 5]
	_frame(glow, WorkingGlow.REFRESH)
	buffer = layers._ore_bufs[Vector2i.ZERO]
	check(buffer[13] == 1.0 and buffer[29] == 1.0, "another graphics list: its ore stages are the light's too (%s, %s)" % [buffer[13], buffer[29]])
	ModelLibrary.staged_ores = stages
	_frame(glow, WorkingGlow.REFRESH)
	check(layers._ore_bufs[Vector2i.ZERO][29] == 7.0, "and back")
	_speed(world, glow, layers)
	_pause(world, glow, layers, custom)
	var lit := false
	for l: OmniLight3D in glow._lights:
		lit = lit or l.visible and l.light_color.is_equal_approx(Color.GREEN)
	check(lit, "a working centrifuge lights the ground green")
	var energies := {}
	for i in 8:
		_frame(glow, 0.2)
		for l: OmniLight3D in glow._lights:
			if l.visible and l.light_color.is_equal_approx(Color.GREEN):
				energies[snappedf(l.light_energy, 0.001)] = true
	var last: Array = energies.keys()
	check(not last.is_empty() and is_equal_approx(float(last[-1]), 0.6), "and steadily, not breathing as a lab's: %s" % [last])
	glow.darkness = 0.85
	_frame(glow, 0.01)
	check(is_equal_approx(float(reactor_material.get_shader_parameter(&"daylight")), 1.0), "the shaders are told how dark it is")
	check(is_equal_approx(GlowLayers.ore_gain(0.0), 0.42) and is_equal_approx(GlowLayers.ore_gain(0.64), 0.165) and is_equal_approx(GlowLayers.ore_gain(1.0), 0.165), "ore: by dusk as much light as at midnight")
	world.working[13] = 0
	world.working[21] = 0
	anim.heat_changed({13: 200})
	_frame(glow, WorkingGlow.REFRESH)
	check(custom.call(13).b == 0.0 and custom.call(13).g == 1.0 and heat.call(13) == 0.0, "stopped and cooled: the light starts to go from whole (%s)" % custom.call(13))
	for i in 12:
		_frame(glow, WorkingGlow.REFRESH)
	check(layers.counts() == Vector2i(0, 5) and layers._batches.is_empty(), "and nothing is drawn of either any more")
	world.at = Vector2(5000.0, 5000.0)
	world.working[21] = 1
	_frame(glow, WorkingGlow.REFRESH)
	check(layers.counts().x == 0, "nor of a working one far from the focus")
	world.at = Vector2(16.0, 16.0)
	var kept := world.chunks
	world.chunks = {}
	_frame(glow, WorkingGlow.REFRESH)
	check(layers.counts() == Vector2i.ZERO and layers._machines.is_empty() and layers._ore_bufs.is_empty(), "an unloaded chunk's are let go")
	world.chunks = kept
	GlowLayers.enabled = false
	glow.reset()
	_frame(glow, WorkingGlow.REFRESH)
	check(layers.counts() == Vector2i.ZERO, "--glow-layers=old: none of it")
	GlowLayers.enabled = true
	_many(world, glow, layers)
	glow.queue_free()
	await process_frame


## The centrifuge's picture runs as fast as the machine (`mst`), and goes on from the frame it shows.
func _speed(world: StubWorld, glow: Node3D, layers: GlowLayers) -> void:
	var hot := func() -> Color:
		var at: Array = layers._units[21]
		return (at[0] as GlowLayers.Batch).heat[at[1]]
	# (glow_layer.gdshader's sum)
	var shows := func() -> float:
		return fposmod(layers._clock * 60.0 * hot.call().b + hot.call().a, 64.0)
	var worst := 0.0
	for sixteenths: int in [32, 8, 255, 16]:
		_frame(glow, 0.137)
		var before: float = shows.call()
		world.speeds[21] = sixteenths
		world.machines_said.emit([21, 256 * sixteenths, 999, 256 * sixteenths])
		worst = maxf(worst, absf(wrapf(shows.call() - before, -32.0, 32.0)))
		check(hot.call().b == sixteenths / 16.0, "the light of a centrifuge at %d/16 runs at that: %s" % [sixteenths, hot.call().b])
	check(worst < 0.01, "and doesn't jump as its speed changes: %.4f frames" % worst)
	world.speeds[21] = 32
	world.machines_said.emit([21, 256 * 32])
	world.speeds.clear()
	world.machines_said.emit([])
	check(hot.call().b == 1.0, "the bridge says no more of machines: at 1.0x")
	var reactor: Array = layers._units[13]
	check((reactor[0] as GlowLayers.Batch).heat[reactor[1]].a == 0.0, "a still picture has no frame to start from")


## While the Esc menu pauses the game (moment_hold.gd) nothing flickers, runs or fades; what changes shows at once.
func _pause(world: StubWorld, glow: Node3D, layers: GlowLayers, custom: Callable) -> void:
	var clocks := [layers._clock, glow._clock]
	MomentHold.on = true
	world.working[13] = 0
	_frame(glow, WorkingGlow.REFRESH)
	check([layers._clock, glow._clock] == clocks, "paused: the glow's clocks stand")
	check(custom.call(13).g == 0.0 and custom.call(13).b == 0.0, "one told to have stopped is dark, not left lit: %s" % custom.call(13))
	world.working[13] = 1
	_frame(glow, WorkingGlow.REFRESH)
	check(custom.call(13).g == 1.0, "one that started is whole at once: %s" % custom.call(13))
	MomentHold.on = false
	_frame(glow, WorkingGlow.REFRESH)
	check(layers._clock > clocks[0] and glow._clock > clocks[1], "and they go on")


## Arriving at a hundred centrifuges beside ten chunks of ore, while the frame is full and while it isn't.
func _many(world: StubWorld, glow: Node3D, layers: GlowLayers) -> void:
	for i in 100:
		_add(world, 1000 + i, CENTRIFUGE, Vector2(1.5 + i % 10 * 3, 1.5 + i / 10 * 3))
		world.working[1000 + i] = 1
	world.entities_changed.emit(Vector2i.ZERO)
	for full: bool in [false, true]:
		glow.reset()
		var most := 0
		var frames := 0
		var before := 0
		while frames < 900 and layers.counts().x < 100:
			FrameBudget.test_next_frame()
			if full:
				FrameBudget.grant(&"build")
				FrameBudget.spent(&"build", 20000, 50)
			glow._process(1.0 / 60.0)
			layers._process(1.0 / 60.0)
			most = maxi(most, layers.counts().x - before)
			before = layers.counts().x
			frames += 1
		check(layers.counts().x >= 100 and most <= GlowLayers.ADDS, "a hundred at once: %d a frame at most, all after %d frames%s" % [most, frames, " of a full budget" if full else ""])
	FrameBudget.spent(&"build", 0, 0)
	FrameBudget.effects(&"glow", 0)
	check(int(FrameBudget.queued.get(&"effects", 0)) == 0, "then nothing waits")


func _fit() -> void:
	for name: String in GlowLayers.MACHINES:
		for side in 4:
			var both := GlowLayers.layers_of(GlowLayers.MACHINES[name], side)
			check(both.size() == 2 and not (both[0].is_empty() and both[1].is_empty()), "%s has a picture facing %d" % [name, side])
	var lay: Object = ClassDB.instantiate(&"AnimNative")
	var canvas := PackedByteArray()
	canvas.resize(2 * 1 * 4)
	canvas = lay.call(&"glow_lay", canvas, 2, 1, PackedByteArray([200, 100, 0, 255, 255, 255, 255, 0]), 2, 1, 0, 0)
	canvas = lay.call(&"glow_lay", canvas, 2, 1, PackedByteArray([100, 100, 100, 128]), 1, 1, 0, 0)
	check(canvas == PackedByteArray([250, 150, 50, 255, 0, 0, 0, 255]), "layers are added by their alpha: %s" % canvas)
	# Their pictures go to the card in BC3 where they are whole blocks; the colours stay though the alpha is nothing.
	var sheet := Image.create(64, 32, false, Image.FORMAT_RGBA8)
	sheet.fill(Color(0.0, 0.5, 0.0, 0.0))
	sheet.generate_mipmaps()
	var small := FxPictures.packed(sheet, false)
	check(small.get_format() == Image.FORMAT_DXT5 and small.has_mipmaps() and small.get_data_size() * 3 < sheet.get_data_size(), "a sheet in BC3: %d bytes of %d" % [small.get_data_size(), sheet.get_data_size()])
	small.decompress()
	check(absf(small.get_pixel(30, 10).g - 0.5) < 0.03, "its light is there still: %s" % small.get_pixel(30, 10))
	var odd := Image.create(62, 32, false, Image.FORMAT_RGBA8)
	odd.generate_mipmaps()
	check(FxPictures.packed(odd) == odd, "one that isn't whole blocks goes as it is")
	check(GlowLayers.fit(Vector2(-2.0, 1.0), -2.5, 2.0) == Vector2(0.0, 1.0), "a model no taller than the picture is left as it is")
	var f := GlowLayers.fit(Vector2(-4.0, 2.0), -2.0, 2.0)
	check(is_equal_approx(f.x + -4.0 * f.y, -2.0) and is_equal_approx(f.x + 2.0 * f.y, 2.0), "a taller one's top and bottom come to the picture's")
	var native: Object = ClassDB.instantiate(&"AnimNative")
	check(native.call(&"anim_screen_span", PackedVector3Array([Vector3(0, 3, 0), Vector3(1, 0, 2)])) == Vector2(-3.0, 2.0), "a model's height on Factorio's screen")
