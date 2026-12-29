extends Node3D
## Factorio's glow pictures on machines whose model shows less light than Factorio does, and on ores: a nuclear
## reactor's green windows, a centrifuge's drums (shining green in turn), the light round a furnace's and a boiler's
## fire, the oil refinery's and the crusher's lamps; what heat makes glow on reactors, heat exchangers and the heating
## tower; and uranium ore's breathing green light. The pictures are read from the player's install at run time.
##
## A machine's picture (working_light_picture, working_visualisations with draw_as_glow, heat_picture) is laid over
## whatever is drawn of it, as Factorio's camera sees it (shaders/glow_layer.gdshader). A model that brings a glowing
## part of its own (a pack's emissive material) gets no picture of its work: chunk_view.gd and anim.gd light that part.
## Heat pictures it gets all the same. An ore's (stages_effect) lies over each of its tiles (shaders/glow_ore.gdshader).
##
## Factorio has such a layer on these too, and they are not here:
## - their models glow by themselves: electric furnace, recycler, foundry, cryogenic plant, electromagnetic plant,
##   biochamber, agricultural tower, biolab, fusion reactor and generator, thruster, lightning rod and collector, big
##   mining drill's and asteroid collector's lamps, and the stone furnace, steel furnace, boiler, lab, beacon, silo,
##   accumulator and roboport of the packs that light them (with the recipe's colour for some, which isn't sent);
## - lab: FUE5's closed dome hides what Factorio's picture lights; it keeps the light in it (working_glow.gd);
## - rocket silo: the picture of its work falls beside FUE5's model (a third of it lands on it);
## - accumulator and roboport of FUE5's: their charging needs a state of its own, open;
## - status lamps (assembling machines, drills, furnaces) and the beacon: another chat's.
##
## working_glow.gd owns this node, says how far it reaches, and hands it each chunk's machines and ores as it looks
## through the chunk's entities itself. Everything is drawn by the shaders alone between two changes.
##
## `--glow-layers=old`: none of it, as before.

const ProtoDB := preload("res://scripts/world/protos.gd")
const SoundBank := preload("res://scripts/fx/sound_bank.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const ModelLods := preload("res://scripts/world/model_lods.gd")
const JobPool := preload("res://scripts/world/job_pool.gd")
const FrameBudget := preload("res://scripts/world/frame_budget.gd")
const FxPictures := preload("res://scripts/fx/fx_pictures.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const Switches := preload("res://scripts/switches.gd")
const MomentHold := preload("res://scripts/world/moment_hold.gd")
const LAYER_SHADER := preload("res://shaders/glow_layer.gdshader")
const ORE_SHADER := preload("res://shaders/glow_ore.gdshader")

## Seconds a stopped machine's glow takes to go, at the longest (glow_layer.gdshader fade).
const FADE_OUT := 1.2
const FADE_IN := 0.4
## Factorio's darkness at midnight on Nauvis.
const FULL_DARKNESS := 0.85
const HEAT_UNHEARD := 500.0  # anim.gd's
## How deep Factorio's "flicker" effect goes, as the fire cards' (working_glow.gd MACHINES).
const FLICKER := 0.35
## Before smoke, plumes and other see-through things (0 and more): they aren't in the depth buffer, and glow drawn after
## them would shine through a cloud in front of it.
const PRIORITY := -1
## The low box round an ore's tile the light is drawn in: every point it can fall on, the ground and the rocks, lies in
## it, so nothing is cut off however low the camera is (tools/test_glow_shaders.py). Its middle is anim_native.cpp's LIE.
const ORE_BOX := Vector3(2.0, 0.7, 2.4)
## Machines given a picture a frame, at most: arriving at a big smelter. They come out of the effects' share of the frame
## (frame_budget.gd), but for the first few where none waits.
const ADDS := 24
const ADDS_AT_ONCE := 2
## Seconds in which every chunk's machines are looked at once, a share of the chunks a frame.
const ROUND := 0.25
## Tiles a model may stand out over its tiles, and how high the box round it is without its own height.
const OVERHANG := 0.1
const TALL := 5.0

const REACTOR := "base/graphics/entity/nuclear-reactor/"
const EXCHANGER := "base/graphics/entity/heat-exchanger/heatex-"
const REFINERY := "base/graphics/entity/oil-refinery/"
const CRUSHER := "space-age/graphics/entity/crusher/crusher-"
const BOILER := "base/graphics/entity/boiler/boiler-"
const STEEL := "base/graphics/entity/steel-furnace/steel-furnace-"
## Prototype -> its glow pictures by direction (north, east, south, west; one: every direction), each a list of layers
## [file under the data folder, frame width, height, shift in tiles x, y] added to each other, numbers from its
## prototype (Factorio 2.1.28):
##   work                  while it works; frames, across, fps: an animated one's sheet (a single layer), at 1.0x
##   heat                  by its temperature
##   flicker               effect = "flicker"
##   sprite                [top, bottom] of the machine's own picture in tiles from its middle: a model that stands
##                         taller on the screen has the pictures fitted to its own height
##   fits                  [offset, scale] by direction for Zenith's own model (pack "placeholders"), whose hot parts
##                         stand higher on the screen than the picture's
const MACHINES := {
	"nuclear-reactor": {"work": [[[REACTOR + "reactor-lights-color.png", 320, 320, -0.03125, -0.1875]]],
		"heat": [[[REACTOR + "reactor-heated.png", 216, 256, 0.09375, -0.203125], [REACTOR + "reactor-pipes-heated.png", 320, 316, -0.015625, -0.140625]]],
		"sprite": [-2.703, 2.266]},
	"heating-tower": {"heat": [[["space-age/graphics/entity/heating-tower/heating-tower-glow.png", 168, 274, -0.046875, -0.75]]]},
	"heat-exchanger": {"heat": [
		[[EXCHANGER + "N-heated.png", 44, 96, -0.015625, 0.265625], [EXCHANGER + "N-glow.png", 194, 138, 0.0, -0.015625]],
		[[EXCHANGER + "E-heated.png", 80, 80, -0.65625, -0.40625], [EXCHANGER + "E-glow.png", 136, 202, -0.046875, -0.140625]],
		[[EXCHANGER + "S-heated.png", 28, 40, -0.03125, -0.9375], [EXCHANGER + "S-glow.png", 190, 158, 0.046875, 0.15625]],
		[[EXCHANGER + "W-heated.png", 64, 76, 0.71875, -0.40625], [EXCHANGER + "W-glow.png", 134, 230, 0.046875, -0.09375]]],
		"fits": [[0.235, 0.515], [0.54, 0.81], [1.02, 0.95], [0.54, 0.81]]},
	"centrifuge": {"work": [[["base/graphics/entity/centrifuge/centrifuge-ABC-light.png", 200, 262, -0.015625, -0.421875]]],
		"frames": 64, "across": 8, "fps": 60.0},
	"boiler": {"work": [[[BOILER + "N-light.png", 200, 173, -0.03125, -0.2109375]], [[BOILER + "E-light.png", 139, 244, 0.0078125, -0.40625]],
		[[BOILER + "S-light.png", 200, 162, 0.03125, 0.171875]], [[BOILER + "W-light.png", 136, 217, 0.0625, -0.1953125]]], "flicker": true},
	"stone-furnace": {"work": [[["base/graphics/entity/stone-furnace/stone-furnace-light.png", 106, 144, 0.0, 0.15625]]], "flicker": true},
	"steel-furnace": {"work": [[[STEEL + "working.png", 128, 150, 0.0, -0.15625], [STEEL + "glow.png", 60, 43, 0.03125, 0.640625]]], "flicker": true},
	"oil-refinery": {"work": [[[REFINERY + "north/oil-refinery-lights-north.png", 302, 248, -0.078125, -1.546875]],
		[[REFINERY + "east/oil-refinery-lights-east.png", 264, 178, -0.046875, -2.75]],
		[[REFINERY + "south/oil-refinery-lights-south.png", 236, 378, 0.609375, -0.8125]],
		[[REFINERY + "west/oil-refinery-lights-west.png", 238, 218, 0.046875, -1.953125]]], "flicker": true},
	"crusher": {"work": [[[CRUSHER + "vertical-light.png", 26, 28, 0.796875, 0.71875]], [[CRUSHER + "horizontal-light.png", 30, 28, 0.84375, 0.59375]],
		[[CRUSHER + "vertical-light.png", 26, 28, 0.796875, 0.71875]], [[CRUSHER + "horizontal-light.png", 30, 28, 0.84375, 0.59375]]]},
}
## Ore -> [sheet, frames across (variations), down (stages, richest first), size of one in tiles, min_effect_alpha,
## max_effect_alpha, effect_animation_period, its deviation] (resources.lua, 2.1.28).
const ORES := {
	"uranium-ore": ["base/graphics/entity/uranium-ore/uranium-ore-glow.png", 8, 8, 2.0, 0.2, 0.3, 5.0, 1.0],
}

## Not with Godot's fallback renderer (OpenGL): its depth and its instance data are of another kind.
static var enabled := Switches.value("--glow-layers") != "old" and RenderingServer.get_current_rendering_method() != "gl_compatibility"

var world: Node3D
## Factorio's darkness now (main.gd, from `sky`): 0 by day.
var darkness := 0.0

var _kinds := {}  # proto id -> [name, prototype type] of what has a layer here, null of the rest
var _machines := {}  # chunk -> Machines
var _turn: Array[Vector2i] = []  # the chunks still to be looked at in this round
var _owed := 0.0  # chunks' worth of the round not looked at yet
var _leaving := {}  # unit -> true: stopped, its light still going
var _refused := 0  # machines that found no room in a frame, this round and the last
var _refused_before := 0
var _dark := -1.0  # what the materials were last told of `darkness`
var _heat_serial := -1  # anim.gd's, when the ranges were last read
var _ores := {}  # chunk -> MultiMeshInstance3D
var _ore_bufs := {}  # chunk -> the buffer its ores are drawn from
var _ore_recs := {}  # chunk -> [ore records, the chunk's entities] waiting to be drawn
var _ore_held := {}  # the same of every chunk with ore
var _stages: Dictionary = ModelLibrary.staged_ores  # the ores' stage counts what is drawn goes by
var _batches := {}  # "proto|direction|mesh id" -> Batch
var _units := {}  # unit -> [Batch, index, direction, chunk]
var _packs := -1  # ModelPacks.version the batches' models are from
var _pictures := {}  # "proto|direction" -> Picture
var _native: Object = null
var _ore_materials := {}  # ore -> ShaderMaterial or null
var _clock := 0.0
var _focus := Vector2.ZERO
var _radius2 := 0.0
var _own := {}  # proto id -> true: its model glows by itself (an entity with a pack of its own is asked each time)


## A chunk's machines with a layer, and what was last done about each (anim_native.cpp glow_machine_changes).
class Machines:
	var recs: Array = []
	var units := PackedInt64Array()
	var at := PackedVector2Array()
	var ranges := PackedVector2Array()
	var was := PackedInt32Array()
	var near := false  # some were in reach


## The machines of one kind and model, facing one way.
class Batch:
	var key := ""
	var node: MultiMeshInstance3D
	var material: ShaderMaterial
	var box := Vector3.ONE  # tiles across, high and along, from half a tile under the ground to a tenth over the model's top
	var units := PackedInt64Array()
	var custom := PackedColorArray()
	var heat := PackedColorArray()  # r the share before, g now; b how fast its picture runs (1 = 1.0x), a its frame at _clock 0
	var frames := 1
	var fps := 0.0
	var at := PackedVector2Array()

	func put(i: int) -> void:
		var mm := node.multimesh
		mm.set_instance_transform(i, Transform3D(Basis.from_scale(box), Vector3(at[i].x, box.y * 0.5 - 0.5, at[i].y)))
		put_state(i)

	func put_state(i: int) -> void:
		node.multimesh.set_instance_custom_data(i, custom[i])
		node.multimesh.set_instance_color(i, heat[i])


## A machine's pictures for one direction (or an ore's sheet), read on a worker (the centrifuge's sheet is 1600 by
## 2096), and how high the models they go on stand on Factorio's screen.
class Picture:
	var task := -1
	var tried := false
	var homeless := false  # no Factorio folder was known when it was read
	var images: Array[Image] = [null, null]  # work, heat
	var textures: Array[Texture2D] = [null, null]
	var rects: Array[Vector4] = [Vector4(), Vector4()]
	var spans := {}  # Mesh -> its lowest and highest z less y

	func read(layers: Array, dir: String, mesh: Mesh, native: Object) -> void:
		if not tried:
			tried = true
			homeless = dir == ""
			for i in 2:
				if not (layers[i] as Array).is_empty() and dir != "":
					_read_one(i, layers[i], dir, native)
		if mesh != null:
			var span := Vector2(INF, -INF)
			for s in mesh.get_surface_count():
				var arrays := ModelLods.arrays_of(mesh, s)
				if not arrays.is_empty():
					var one: Vector2 = native.call(&"anim_screen_span", arrays[Mesh.ARRAY_VERTEX])
					span = Vector2(minf(span.x, one.x), maxf(span.y, one.y))
			spans[mesh] = span

	## One picture as it is (a sheet, whole), or several added to each other on one the size of them all.
	func _read_one(i: int, layers: Array, dir: String, native: Object) -> void:
		var parts: Array = []
		var lo := Vector2i(1 << 20, 1 << 20)
		var hi := -lo
		for layer: Array in layers:
			var path := dir.path_join(str(layer[0]))
			var image: Image = Image.load_from_file(path) if FileAccess.file_exists(path) else null
			if image == null:
				continue
			image.convert(Image.FORMAT_RGBA8)
			var size := Vector2i(int(layer[1]), int(layer[2]))
			var corner := Vector2i((Vector2(float(layer[3]), float(layer[4])) * 64.0 - Vector2(size) * 0.5).round())
			parts.append([image, corner])
			lo = Vector2i(mini(lo.x, corner.x), mini(lo.y, corner.y))
			hi = Vector2i(maxi(hi.x, corner.x + size.x), maxi(hi.y, corner.y + size.y))
		if parts.is_empty():
			return
		rects[i] = Vector4(lo.x, lo.y, hi.x - lo.x, hi.y - lo.y) / 64.0
		var out: Image = parts[0][0]
		if parts.size() > 1 or i == 1:
			var canvas := PackedByteArray()
			var wide := hi.x - lo.x
			var tall := hi.y - lo.y
			canvas.resize(wide * tall * 4)
			for part: Array in parts:
				var image: Image = part[0]
				var at: Vector2i = part[1] - lo
				canvas = native.call(&"glow_lay", canvas, wide, tall, image.get_data(), image.get_width(), image.get_height(), at.x, at.y)
			out = Image.create_from_data(wide, tall, false, Image.FORMAT_RGBA8, canvas)
		out.generate_mipmaps()
		images[i] = FxPictures.packed(out, false)  # (the ore's and the heat's colours count without their alpha)
		textures[i] = FxPictures.texture(images[i])


## (An older library, or none, can't put these pictures together: then as with --glow-layers=old.)
func _init() -> void:
	if enabled and NativeLibrary.is_old(_ensure_native(), &"glow_lay", "machines and ores show no glow pictures, as with --glow-layers=old"):
		enabled = false


## What of a chunk's entities is for this node: working_glow.gd asks once a prototype.
func kind(pid: int, protos: ProtoDB) -> Variant:
	if not enabled:
		return null
	if _kinds.has(pid):
		return _kinds[pid]
	if protos == null:
		return null
	var proto: ProtoDB.EntityProto = protos.entity(pid)
	if proto == null:
		return null
	var out: Variant = [proto.name, proto.type] if MACHINES.has(proto.name) or ORES.has(proto.name) else null
	_kinds[pid] = out
	return out


## A chunk's entities were gone through again: `found` are its records with a kind(), `all` all of them.
func set_chunk(c: Vector2i, found: Array, all: Dictionary) -> void:
	var machines: Array = []
	var ores: Array = []
	for rec in found:
		var k: Array = _kinds[int(rec.proto_id)]
		(ores if ORES.has(k[0]) else machines).append(rec)
	_put_machines(c, machines)
	if ores.is_empty():
		_drop_ore(c)
	else:
		_ore_recs[c] = [ores, all]
		_ore_held[c] = _ore_recs[c]
	_cover_neighbours(c, all)


func _put_machines(c: Vector2i, recs: Array) -> void:
	var before: Machines = _machines.get(c)
	if before == null and recs.is_empty():
		return
	var m := Machines.new()
	m.recs = recs
	var here := {}
	for rec in recs:
		here[int(rec.unit)] = true
		m.units.append(int(rec.unit))
		m.at.append(rec.pos)
		m.ranges.append(_range_of(rec))
		m.was.append(-2)
	if before != null:
		for unit in before.units:
			if not here.has(unit) and _units.has(unit) and _units[unit][3] == c:
				_remove(unit)
	if recs.is_empty():
		_machines.erase(c)
	else:
		m.near = true
		_machines[c] = m


## Where a machine's heat picture begins to show and is whole (anim.gd), nothing between them for one without.
func _range_of(rec) -> Vector2:
	var anim: Variant = world.get("animator") if world != null else null
	if anim == null or not anim.heat_shown() or not (MACHINES[_kinds[int(rec.proto_id)][0]] as Dictionary).has("heat"):
		return Vector2.ZERO
	return anim.heat_range(int(rec.proto_id))


## A building of this chunk that stands out over its edge covers ore tiles of the chunk beside it: those are packed again.
func _cover_neighbours(c: Vector2i, all: Dictionary) -> void:
	var beside := {}
	for y in range(-1, 2):
		for x in range(-1, 2):
			if (x != 0 or y != 0) and _ore_held.has(c + Vector2i(x, y)):
				beside[Vector2i(x, y)] = true
	if beside.is_empty():
		return
	var lo := Vector2(c) * 32.0
	var hi := lo + Vector2(32.0, 32.0)
	for rec in all.values():
		var box := _tiles_of(rec)
		if box.size == Vector2.ZERO or box.position.x >= lo.x and box.position.y >= lo.y and box.end.x <= hi.x and box.end.y <= hi.y:
			continue
		for d: Vector2i in beside:
			var n := c + d
			if not _ore_recs.has(n) and box.intersects(Rect2(Vector2(n) * 32.0, Vector2(32.0, 32.0))):
				_ore_recs[n] = _ore_held[n]


## The tiles an entity stands on; an empty box for ore and what has none.
func _tiles_of(rec) -> Rect2:
	var proto: ProtoDB.EntityProto = world.protos.entity(int(rec.proto_id)) if world != null and world.get("protos") != null else null
	if proto == null or proto.type == "resource":
		return Rect2()
	var size := Vector2(proto.tile_size)
	if (int(rec.dir) >> 2) % 2 == 1:
		size = Vector2(size.y, size.x)
	return Rect2(rec.pos - size * 0.5, size)


func reset() -> void:
	_refused = 0
	_refused_before = 0
	FrameBudget.effects(&"glow", 0)
	for c in _ores.keys():
		_drop_ore(c)
	_drop_machines()
	_machines.clear()
	_turn.clear()
	_ore_recs.clear()
	_ore_held.clear()
	_kinds.clear()
	for key in _pictures.keys():
		if (_pictures[key] as Picture).homeless and (_pictures[key] as Picture).task == -1:
			_pictures.erase(key)  # (Factorio's folder may be known by now)
			_ore_materials.erase(key)


func _exit_tree() -> void:
	FrameBudget.effects(&"glow", 0)
	for p: Picture in _pictures.values():
		if p.task != -1:
			JobPool.task_finish(p.task, "io")
			p.task = -1


func _drop_machines() -> void:
	for batch: Batch in _batches.values():
		batch.node.queue_free()
	_batches.clear()
	_units.clear()
	_leaving.clear()
	_own.clear()
	for m: Machines in _machines.values():
		m.was.fill(-2)
		m.near = true


## Lets go of the chunks the world has unloaded.
func _drop_gone() -> void:
	for held: Dictionary in [_machines, _ore_held, _ores]:
		for c: Vector2i in held.keys():
			if not world.chunks.has(c):
				_put_machines(c, [])
				_drop_ore(c)


## How many machines have a layer drawn now, and how many ore tiles.
func counts() -> Vector2i:
	var ores := 0
	for node: MultiMeshInstance3D in _ores.values():
		ores += node.multimesh.instance_count
	return Vector2i(_units.size(), ores)


## How dark it is, 0 to 1, for the light Factorio's added picture takes: its worth falls quickly at dusk (measured on
## its ore patches: at a darkness of 0.64 of midnight's it is midnight's already).
static func dusk(share: float) -> float:
	return smoothstep(0.0, 0.6, share)


## Light over one of a machine picture's: Factorio adds its (sRGB) values to the screen's, and over a sunlit machine that
## takes more light than in the dark.
static func day_gain(share: float) -> float:
	return lerpf(3.0, 1.0, dusk(share))


## The same for a heat picture, which Factorio doesn't add but lays on: by noon a heat pipe at 1000 degrees gains 0.6 of
## the light it shows at midnight (measured: 131 102 88 to 175 125 89).
static func heat_gain(share: float) -> float:
	return lerpf(0.6, 1.0, dusk(share))


## Light a unit of the ore sheet's added (sRGB) value is: 0.38 to 0.45 by noon, 0.15 to 0.18 at dusk, 0.16 to 0.2 at
## midnight on Factorio's five richest stages.
static func ore_gain(share: float) -> float:
	return lerpf(0.42, 0.165, dusk(share))


func _process(delta: float) -> void:
	if not MomentHold.on:
		_clock += delta
	if enabled and world != null:
		var ore: Variant = _next_ore() if not _ore_recs.is_empty() else null
		var waiting := _refused + _refused_before + (1 if ore != null else 0)
		var allow := FrameBudget.effects(&"glow", waiting)
		var t0 := Time.get_ticks_usec()
		_look(delta, ADDS if allow > 0 else (ADDS_AT_ONCE if waiting == 0 else 0), t0 + allow if allow > 0 else 0x7fffffffffff)
		if ore != null and allow > 0 and (Time.get_ticks_usec() - t0 < allow or _refused + _refused_before == 0):
			if _draw_ore(ore, _ore_recs[ore][0], _ore_recs[ore][1]):
				_ore_recs.erase(ore)
		if allow > 0:
			FrameBudget.effects_spent(&"glow", Time.get_ticks_usec() - t0, waiting)
	if _batches.is_empty() and _ores.is_empty():
		return
	RenderingServer.global_shader_parameter_set(&"f3d_glow_clock", _clock)
	var dark := clampf(darkness / FULL_DARKNESS, 0.0, 1.0)
	if dark == _dark:
		return
	_dark = dark
	for batch: Batch in _batches.values():
		_tell_dark(batch.material)
	for m in _ore_materials.values():
		if m != null:
			(m as ShaderMaterial).set_shader_parameter(&"daylight", ore_gain(dark))


## A machine's material is told how dark it is as it is made and when that changes: each number set sends it again whole.
func _tell_dark(material: ShaderMaterial) -> void:
	material.set_shader_parameter(&"daylight", day_gain(maxf(_dark, 0.0)))
	material.set_shader_parameter(&"heat_daylight", heat_gain(maxf(_dark, 0.0)))


## A few times a second (working_glow.gd _refresh): where the focus is and how far the glow reaches.
func refresh(focus: Vector2, radius: float) -> void:
	if not enabled or world == null:
		return
	_focus = focus
	_radius2 = radius * radius
	_drop_gone()
	if _packs != ModelLibrary.ModelPacks.version:
		_packs = ModelLibrary.ModelPacks.version
		_drop_machines()  # other models
	var anim: Variant = world.get("animator")
	if anim != null and int(anim.heat_serial) != _heat_serial:
		_heat_serial = int(anim.heat_serial)
		for m: Machines in _machines.values():
			for i in m.recs.size():
				m.ranges[i] = _range_of(m.recs[i])
	if not is_same(_stages, ModelLibrary.staged_ores):  # (the graphics list came: follow_ores() makes another)
		var before := _stages
		_stages = ModelLibrary.staged_ores
		if ORES.keys().any(func(ore: String) -> bool: return before.get(ore) != _stages.get(ore)):
			for c: Vector2i in _ore_held:
				_ore_recs[c] = _ore_held[c]
	if world.has_signal(&"machines_said") and not world.is_connected(&"machines_said", _on_machines_said):
		world.connect(&"machines_said", _on_machines_said)
	for unit in _leaving.keys():
		var at: Array = _units.get(unit, [])
		if at.is_empty():
			_leaving.erase(unit)
			continue
		var was: Color = (at[0] as Batch).custom[int(at[1])]
		if _clock - maxf(was.r, was.a) > FADE_OUT:
			_remove(unit)
	for c: Vector2i in _ores:
		(_ores[c] as MultiMeshInstance3D).visible = _chunk_distance2(c, focus) <= _radius2


## A share of the chunks a frame, each about once in ROUND seconds: the native library says which machines started,
## stopped, changed their heat, came into reach or left it, and only those are touched. `adds` of them are given a picture
## at most, and none after `until` (µs).
func _look(delta: float, adds: int, until: int) -> void:
	if _turn.is_empty():
		_refused_before = _refused
		_refused = 0
		_turn.assign(_machines.keys())
		_owed = 0.0
	if _turn.is_empty():
		return
	_owed += maxf(float(_machines.size()) * delta / ROUND, 1.0)
	var anim: Variant = world.get("animator")
	var temps: Dictionary = anim.heat_temps if anim != null else {}
	var radius := sqrt(_radius2)
	var far2 := (radius + 8.0) * (radius + 8.0)
	while _owed >= 1.0 and not _turn.is_empty():
		_owed -= 1.0
		var c: Vector2i = _turn.pop_back()
		var m: Machines = _machines.get(c)
		if m == null:
			continue
		var close := _chunk_distance2(c, _focus) <= far2
		if not close and not m.near:
			continue
		m.near = close
		var found: Array = _ensure_native().call(&"glow_machine_changes", m.units, m.at, m.ranges, m.was, world.entities, world.working,
			temps, _focus, radius, HEAT_UNHEARD)
		var now: PackedInt32Array = found[1]
		for i in found[0] as PackedInt32Array:
			var state := now[i]
			if state <= 0 and not _units.has(m.units[i]):
				continue  # nothing shown, nothing to show
			if state < 0:
				_remove(m.units[i])
			elif _units.has(m.units[i]) or adds > 0:
				if not _units.has(m.units[i]):
					adds = adds - 1 if Time.get_ticks_usec() < until else 0
				if not _write(m.recs[i], c, (state & 1) == 1, float(state >> 1) / 32.0):
					now[i] = -2  # its model or picture is still being made
			else:
				now[i] = -2  # in one of the next rounds
				_refused += 1
		m.was = now


static func _chunk_distance2(c: Vector2i, focus: Vector2) -> float:
	var lo := Vector2(c) * 32.0
	return focus.distance_squared_to(focus.clamp(lo, lo + Vector2(32.0, 32.0)))


## A machine's state put into its instance, which it is given if it has none; false when that has to wait.
func _write(rec, c: Vector2i, on: bool, heat: float) -> bool:
	var unit := int(rec.unit)
	var goal := 1.0 if on else 0.0
	if _units.has(unit) and int(_units[unit][2]) != int(rec.dir):
		_remove(unit)  # turned
	if not _units.has(unit):
		return _add(rec, c, goal, heat) if on or heat > 0.0 else true
	if on or heat > 0.0:
		_leaving.erase(unit)
	else:
		_leaving[unit] = true
	var at: Array = _units[unit]
	var batch: Batch = at[0]
	var i: int = at[1]
	var was := batch.custom[i]
	var hot := batch.heat[i]
	if was.b == goal and is_equal_approx(hot.g, heat):
		return true
	if was.b != goal and MomentHold.on:
		was = Color(_clock, goal, goal, was.a)  # (the clock stands: nothing would fade)
	elif was.b != goal:
		was.g = move_toward(was.g, was.b, (_clock - was.r) / (FADE_IN if was.b > was.g else FADE_OUT))
		was.r = _clock
		was.b = goal
	if not is_equal_approx(hot.g, heat):
		hot = Color(heat if MomentHold.on else lerpf(hot.r, hot.g, clampf(_clock - was.a, 0.0, 1.0)), heat, hot.b, hot.a)
		was.a = _clock
	batch.custom[i] = was
	batch.heat[i] = hot
	batch.put_state(i)
	return true


## False while its model or its picture is still being made.
func _add(rec, c: Vector2i, goal: float, heat: float) -> bool:
	if _own.has(int(rec.proto_id)) and not rec.extra.has(ModelLibrary.PACK_KEY):
		return true
	var kind_of: Array = _kinds[int(rec.proto_id)]
	var name := str(kind_of[0])
	var resolved := ModelLibrary.resolve_entity(name, str(kind_of[1]), rec.extra, rec.dir)
	if not resolved[0]:
		return false
	if resolved[1] == null:
		return true  # no model at all
	var spec: Dictionary = MACHINES[name]
	if not spec.has("heat") and glows(resolved[1], resolved[2]):
		if not rec.extra.has(ModelLibrary.PACK_KEY):
			_own[int(rec.proto_id)] = true
		return true  # it brings its own
	var side := (int(rec.dir) >> 2) % 4
	var mesh: Mesh = resolved[1]
	var key := "%s|%d|%d" % [name, side, mesh.get_instance_id()]
	var batch: Batch = _batches.get(key)
	if batch == null:
		var proto: ProtoDB.EntityProto = world.protos.entity(int(rec.proto_id))
		var read := _picture("%s|%d" % [name, side], layers_of(spec, side), mesh)
		if read == null:
			return false
		batch = _batch(name, spec, side, resolved, Vector2(proto.tile_size), rec, read)
		if batch == null:
			return true  # no picture of it (no Factorio folder)
		batch.key = key
		_batches[key] = batch
	var i := batch.units.size()
	batch.units.append(int(rec.unit))
	var held := MomentHold.on  # (then whole at once: the clock stands)
	batch.custom.append(Color(_clock, goal if held else 0.0, goal, _clock))
	batch.heat.append(Color(heat if held else 0.0, heat, _speed_of(int(rec.unit)), 0.0))
	batch.at.append(rec.pos)
	_units[int(rec.unit)] = [batch, i, int(rec.dir), c]
	var mm := batch.node.multimesh
	if mm.instance_count <= i:
		mm.instance_count = maxi(8, mm.instance_count * 2)  # (forgets what was in it)
		for k in i:
			batch.put(k)
	batch.put(i)
	mm.visible_instance_count = i + 1
	return true


## How fast a machine's picture runs: as its moving parts (world.gd `mst`), 1 where nothing was heard.
func _speed_of(unit: int) -> float:
	return int(world.second_of(unit)) / 16.0 if world.has_method(&"second_of") else 1.0


## The bridge said how fast machines run (an empty list: no more of any).
func _on_machines_said(list: Variant) -> void:
	if list.size() == 0:
		for unit: int in _units:
			_follow_speed(unit)
	for i in range(0, list.size() - 1, 2):
		if _units.has(int(list[i])):
			_follow_speed(int(list[i]))


func _follow_speed(unit: int) -> void:
	var batch: Batch = _units[unit][0]
	var i: int = _units[unit][1]
	var hot := batch.heat[i]
	var speed := _speed_of(unit) if batch.fps > 0.0 else hot.b
	if hot.b != speed:
		batch.heat[i] = Color(hot.r, hot.g, speed, start_frame(hot.a, _clock * batch.fps, hot.b, speed, batch.frames))
		batch.put_state(i)


## Where a picture must start at clock 0 to show at `speed` the frame it shows now, `ran` frames of 1.0x after it, having
## started at `from` with speed `was` (glow_layer.gdshader has the same sum).
static func start_frame(from: float, ran: float, was: float, speed: float, frames: int) -> float:
	return fposmod(from + ran * (was - speed), float(frames))


func _remove(unit: int) -> void:
	var at: Array = _units[unit]
	_units.erase(unit)
	_leaving.erase(unit)
	var batch: Batch = at[0]
	var i: int = at[1]
	var last := batch.units.size() - 1
	if i != last:
		batch.units[i] = batch.units[last]
		batch.custom[i] = batch.custom[last]
		batch.heat[i] = batch.heat[last]
		batch.at[i] = batch.at[last]
		_units[batch.units[i]][1] = i
		batch.put(i)
	batch.units.resize(last)
	batch.custom.resize(last)
	batch.heat.resize(last)
	batch.at.resize(last)
	batch.node.multimesh.visible_instance_count = last
	if last == 0:
		batch.node.queue_free()
		_batches.erase(batch.key)


## Whether a model has a part that glows by itself (a pack's emissive material): then its work needs no picture.
static func glows(mesh: Mesh, parts: Array) -> bool:
	if ModelLibrary.glows(mesh):
		return true
	for part in parts:
		if part != null and part.mesh != null and ModelLibrary.glows(part.mesh):
			return true
	return false


## The layers of a machine for one direction: [work, heat], each [] without.
static func layers_of(spec: Dictionary, side: int) -> Array:
	var out: Array = []
	for what: String in ["work", "heat"]:
		var sides: Array = spec.get(what, [])
		out.append(sides[side % sides.size()] if not sides.is_empty() else [])
	return out


func _batch(name: String, spec: Dictionary, side: int, resolved: Array, size: Vector2, rec, read: Picture) -> Batch:
	var mesh: Mesh = resolved[1]
	var show_work := read.textures[0] != null and not glows(mesh, resolved[2])
	if not show_work and read.textures[1] == null:
		return null
	var material := ShaderMaterial.new()
	material.shader = LAYER_SHADER
	material.render_priority = PRIORITY
	material.set_shader_parameter(&"has_picture", show_work)
	if show_work:
		material.set_shader_parameter(&"picture", read.textures[0])
		material.set_shader_parameter(&"picture_rect", read.rects[0])
	material.set_shader_parameter(&"has_heat", read.textures[1] != null)
	if read.textures[1] != null:
		material.set_shader_parameter(&"heat_picture", read.textures[1])
		material.set_shader_parameter(&"heat_rect", read.rects[1])
	var frames := int(spec.get("frames", 1))
	var across := int(spec.get("across", 1))
	material.set_shader_parameter(&"frames", float(frames))
	material.set_shader_parameter(&"grid", Vector2(across, ceilf(float(frames) / float(across))))
	material.set_shader_parameter(&"fps", float(spec.get("fps", 0.0)))
	material.set_shader_parameter(&"fade", Vector2(FADE_IN, FADE_OUT))
	material.set_shader_parameter(&"flicker", FLICKER if spec.get("flicker", false) else 0.0)
	var span: Vector2 = read.spans.get(mesh, Vector2.ZERO)
	if spec.has("sprite"):
		material.set_shader_parameter(&"fit_y", fit(span, float(spec["sprite"][0]), float(spec["sprite"][1])))
	elif spec.has("fits") and str(ModelLibrary.drawing_pack(name, str(_kinds[int(rec.proto_id)][1]), rec.extra, rec.dir).get("id", "")) == ModelLibrary.ModelPacks.LAST_ID:
		material.set_shader_parameter(&"fit_y", Vector2(float(spec["fits"][side][0]), float(spec["fits"][side][1])))
	var cube := BoxMesh.new()
	cube.size = Vector3.ONE
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.use_custom_data = true
	mm.mesh = cube
	_tell_dark(material)
	var batch := Batch.new()
	batch.material = material
	batch.frames = frames
	batch.fps = float(spec.get("fps", 0.0))
	# (Under the turned tiles of a machine two or more wide one way: its own size, turned.)
	var tiles := size if side % 2 == 0 else Vector2(size.y, size.x)
	var tall := mesh.get_aabb().end.y
	batch.box = Vector3(tiles.x + 2.0 * OVERHANG, clampf(tall if tall > 0.0 else TALL, 1.0, 2.0 * TALL) + 0.6, tiles.y + 2.0 * OVERHANG)
	batch.node = MultiMeshInstance3D.new()
	batch.node.name = StringName("Glow_%s_%d" % [name, side])
	batch.node.multimesh = mm
	batch.node.material_override = material
	batch.node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	batch.node.custom_aabb = AABB(Vector3(-1e5, -10, -1e5), Vector3(2e5, 80, 2e5))
	mm.custom_aabb = batch.node.custom_aabb
	add_child(batch.node)
	return batch


## What brings a model's height on Factorio's screen (`span`: z less y of its highest and lowest point) to its
## picture's, from `top` to `bottom`: offset and scale. Nothing for a model no taller than the picture.
static func fit(span: Vector2, top: float, bottom: float) -> Vector2:
	if not is_finite(span.x) or span.y - span.x <= bottom - top:
		return Vector2(0.0, 1.0)
	var by := (bottom - top) / (span.y - span.x)
	return Vector2(top - span.x * by, by)


func _drop_ore(c: Vector2i) -> void:
	_ore_recs.erase(c)
	_ore_held.erase(c)
	_ore_bufs.erase(c)
	if _ores.has(c):
		(_ores[c] as MultiMeshInstance3D).queue_free()
		_ores.erase(c)


## The chunk whose ores are to be drawn next, one a frame: the nearest within reach, null without.
func _next_ore() -> Variant:
	var best := _radius2
	var next: Variant = null
	for c: Vector2i in _ore_recs:
		var d := _chunk_distance2(c, _focus)
		if d <= best:
			best = d
			next = c
	return next


## False while its picture is being read. A chunk rebuilt with the same ores in the same stages keeps what it has.
func _draw_ore(c: Vector2i, recs: Array, all: Dictionary) -> bool:
	var name := str(_kinds[int(recs[0].proto_id)][0])  # (one glowing ore is all Factorio has; a chunk's first counts)
	var spec: Array = ORES[name]
	if _ore_picture(name) == null:
		return false
	var material := _ore_material(name)
	if material == null:
		return true
	var ores := PackedInt32Array()
	ores.resize(recs.size() * 3)
	for i in recs.size():
		var rec = recs[i]
		ores[i * 3] = rec.fixed.x
		ores[i * 3 + 1] = rec.fixed.y
		ores[i * 3 + 2] = int(rec.extra.get("a", 1000))
	var covers := PackedFloat32Array()
	# (What stands out over the edge from beside too, where the world can say.)
	var built: Array = world.entities_overlapping(Rect2(Vector2(c) * 32.0, Vector2(32.0, 32.0))) if world.has_method("entities_overlapping") else all.values()
	for rec in built:
		var box := _tiles_of(rec)
		if box.size != Vector2.ZERO:
			covers.append_array([box.position.x, box.position.y, box.end.x, box.end.y])
	var counts := PackedInt32Array(_stages.get(name, ModelLibrary.ORE_COUNTS))
	var buffer: PackedFloat32Array = _ensure_native().call(&"glow_ore_buffer", ores, counts, covers, c.x, c.y, int(spec[1]))
	if _ores.has(c) and _ore_bufs[c] == buffer:
		return true
	var node: MultiMeshInstance3D = _ores.get(c)
	if node == null:
		node = MultiMeshInstance3D.new()
		var low := BoxMesh.new()
		low.size = ORE_BOX
		var fresh := MultiMesh.new()
		fresh.transform_format = MultiMesh.TRANSFORM_3D
		fresh.use_custom_data = true
		fresh.mesh = low
		node.multimesh = fresh
		node.material_override = material
		node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		# The chunk, half a picture round it, and as high as an add-on's hills go.
		var lo := Vector2(c) * 32.0 - Vector2.ONE
		node.custom_aabb = AABB(Vector3(lo.x, -10.0, lo.y), Vector3(34.0, 80.0, 34.0))
		fresh.custom_aabb = node.custom_aabb
		add_child(node)
		_ores[c] = node
	if node.multimesh.instance_count != recs.size():
		node.multimesh.instance_count = recs.size()
	node.multimesh.buffer = buffer
	_ore_bufs[c] = buffer
	return true


func _ore_picture(name: String) -> Picture:
	var spec: Array = ORES[name]
	return _picture(name, [[[spec[0], 1024, 1024, 0.0, 0.0]], []], null)


func _ore_material(name: String) -> ShaderMaterial:
	if not _ore_materials.has(name):
		var spec: Array = ORES[name]
		var texture := _ore_picture(name).textures[0]
		var material: ShaderMaterial = null
		if texture != null:
			material = ShaderMaterial.new()
			material.shader = ORE_SHADER
			material.render_priority = PRIORITY
			material.set_shader_parameter(&"picture", texture)
			material.set_shader_parameter(&"grid", Vector2(float(spec[1]), float(spec[2])))
			material.set_shader_parameter(&"across", float(spec[3]))
			material.set_shader_parameter(&"alpha", Vector2(float(spec[4]), float(spec[5])))
			material.set_shader_parameter(&"period", Vector2(float(spec[6]), float(spec[7])))
			material.set_shader_parameter(&"daylight", ore_gain(maxf(_dark, 0.0)))
		_ore_materials[name] = material
	return _ore_materials[name]


func _ensure_native() -> Object:
	if _native == null and NativeLibrary.ensure() and ClassDB.class_exists(&"AnimNative"):
		_native = ClassDB.instantiate(&"AnimNative")
	return _native


## Pictures from the player's install (their textures null without one), and `mesh`'s height on the screen; null while
## a worker reads them.
func _picture(key: String, layers: Array, mesh: Mesh) -> Picture:
	var p: Picture = _pictures.get(key)
	if p == null:
		p = Picture.new()
		_pictures[key] = p
	if p.task != -1:
		if not JobPool.task_done(p.task, "io"):
			return null
		JobPool.task_finish(p.task, "io")
		p.task = -1
		for i in 2:
			if p.images[i] != null:
				if p.textures[i] == null:
					p.textures[i] = ImageTexture.create_from_image(p.images[i])
				p.images[i] = null
	if p.tried and (mesh == null or p.spans.has(mesh)):
		return p
	p.task = JobPool.task(p.read.bind(layers, SoundBank.data_dir(), mesh, _ensure_native()), JobPool.FAR, "Factorio glow picture", null, "io")
	return null
