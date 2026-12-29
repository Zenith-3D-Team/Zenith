extends Node3D
## Asteroid collectors' arms as Factorio moves them (F3): each arm's grabber head flies straight
## at an asteroid chunk in the collector's catch circle at the arm's speed, closes on it, and is
## pulled back in with it; the chain of links strings out behind the head, bending from the
## intake towards it.
##
## 2.1.23 shows scripts nothing of the arms (collectors.lua), so the head's target is picked here
## as Factorio does from the chunks the mod sends (`ach`, ui_model.asteroid_chunks): one its
## filters take inside the circle (collection_radius 7.5 round a point 5 tiles in front), the
## nearest; the head reaches it after distance / speed, which is when the game takes the chunk
## (measured: 0.2 tiles a tick from the collector, back to 1.5 tiles from its centre). The mod's
## `acol` gives each collector's arms, speed, filters and whether its arms move, and `g` the
## chunks really caught: an arm that went for another one turns to the caught one at double
## speed, so the picture never disagrees with the game for long.
##
## All of that and the transforms of every part are worked out in C++ (CollectorArmsNative,
## native/belt_sim/src/collector_arms_native.cpp). anim.gd hands over the groups of the model's arm
## parts near the player (anim_reach_collector_*: head, two fingers, 24 links) once a frame
## (step_groups). Collectors of better quality have more arms: the first is the model's own parts,
## the others are drawn here with the same meshes, one MultiMesh a part. This script keeps the
## nodes, reads the messages and passes on the sounds.

const ModelLibrary := preload("res://scripts/world/model_library.gd")
const Rockets := preload("res://scripts/world/rockets.gd")
const Switches := preload("res://scripts/switches.gd")
const SoundNotes := preload("res://scripts/fx/sound_notes.gd")
const Wire := preload("res://scripts/util/wire.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

const HEAD_RADIUS := 0.6     # the head grabs a chunk this close (head_collection_radius)
const CHUNK_HEIGHT := Rockets.CHUNK_HEIGHT
const CHUNK_SCALE := Rockets.CHUNK_SCALE
## Where the head rests in the model (tools/models/space_platform.py HEAD_REST in Blender's x, y, z).
const HEAD_REST := Vector3(0.02, 1.15, -1.5)
const LINKS := 24
const LINK_PREFIX := "reach_collector_link_"

## `--collector-cache=off`: every part's transform worked out from scratch each frame and every extra arm's
## instance written each frame, as before. On (the default): an arm's parts are worked out and written only
## when its head, fingers or collector moved. Same transforms either way.
static var cache_on: bool = Switches.on("--collector-cache")

## CollectorArmsNative.Event
const NEW_ARM := 0
const SET_OUT := 1
const GRABBED := 2
const BROUGHT := 3

var model   # ui_model.gd: asteroid_chunks
var world   # world.gd: working states, for collectors no `acol` has described yet

var _collectors := {}  # unit -> [MeshInstance3D per arm: the chunk it holds]
var _time := 0.0
## Extra arms (quality collectors): ModelLibrary.AnimPart -> [its number in _nat, MultiMesh]
var _extra := {}
var _carried := {}  # each chunk name an arm has held -> its mesh this frame
var _nat: RefCounted = null
## A test's own clock instead of Time.get_ticks_msec(), so that two layers can be compared (-1: the real one).
var test_msec := -1


func _init() -> void:
	_ensure_native()


func _ensure_native() -> RefCounted:
	if _nat == null and NativeLibrary.ensure() and ClassDB.class_exists(&"CollectorArmsNative"):
		_nat = ClassDB.instantiate(&"CollectorArmsNative")
		_nat.set_chunk_height(CHUNK_HEIGHT)
	return _nat


func _ready() -> void:
	if model != null and model.has_signal("asteroid_chunks_changed"):
		model.asteroid_chunks_changed.connect(_on_chunks)


func reset() -> void:
	for held: Array in _collectors.values():
		for h: Node in held:
			h.queue_free()
	_collectors.clear()
	if _ensure_native() != null:
		_nat.reset()


## `acol`: the collectors' arms, speeds, filters and whether they move (`l`); chunks caught (`g`).
func handle(msg: Dictionary) -> void:
	var nat := _ensure_native()
	if msg.has("l"):
		var seen := PackedInt64Array()
		for r in Wire.array(msg.get("l")):
			if not (r is Array and r.size() >= 5):
				continue
			var unit := int(r[0])
			var filters := PackedStringArray()
			for f in Wire.array(r[4]):
				filters.append(str(f))
			# (r[3]: 1 its arms move, 0 they stand where they are, 2 switched off: they go home and stay there, G10)
			nat.set_collector(unit, int(r[1]), int(r[2]) / 1000.0 * 60.0, int(r[3]) == 1, int(r[3]) == 2, filters)
			if not _collectors.has(unit):
				_collectors[unit] = []
			seen.append(unit)
		for unit in nat.forget_others(seen):
			for h: Node in _collectors.get(unit, []):
				h.queue_free()
			_collectors.erase(unit)
	for g in Wire.array(msg.get("g")):
		if g is Array and g.size() >= 4:
			_tell_clock()
			nat.caught(int(g[0]), str(g[1]), Vector2(int(g[2]), int(g[3])) / 256.0)


## anim.gd, once a frame: moves the arms of the collectors in these groups (Anim.Group, one a part and
## world chunk) on and places all their parts.
func step_groups(groups: Array, delta: float) -> void:
	var nat := _ensure_native()
	var parts: Array = []
	parts.resize(groups.size())
	for i in groups.size():
		var group = groups[i]
		if group.arms == null:
			group.arms = _parts_of(group)
		parts[i] = group.arms
	_tell_clock()
	_after(nat.step_groups(parts, delta, Engine.get_process_frames(), world.working if world != null else {}))


## One group alone (tests).
func step_group(group, delta: float) -> void:
	step_groups([group], delta)


## Moves a collector's arms on by `delta` seconds with nothing to draw them on (tests).
func advance(unit: int, base: Transform3D, delta: float) -> void:
	_tell_clock()
	_after(_ensure_native().advance(unit, base, delta, Engine.get_process_frames(), world.working if world != null else {}))


## Where an arm's head is (world), for tests and looking at.
func head_of(unit: int, arm := 0) -> Vector3:
	return _ensure_native().arm_head(unit, arm)


## An arm's state: "idle", "reach" or "back", and what it holds ("" for nothing).
func arm_state(unit: int, arm := 0) -> Array:
	var state: int = _ensure_native().arm_state(unit, arm)
	return ["", ""] if state < 0 else [["idle", "reach", "back"][state], _nat.arm_carry(unit, arm)]


## Where an arm has a part of the model now (model space, after the collector's own transform), for tests.
func part_of_arm(unit: int, arm: int, part: ModelLibrary.AnimPart) -> Transform3D:
	return _ensure_native().arm_part(unit, arm, slot_of(part.kind), part.pivot)


## Which of an arm's parts a part's kind names: 0 the head, 1 and 2 the fingers, 3 to 26 the links from the
## head back; -1 none of them.
static func slot_of(kind: String) -> int:
	if kind == "reach_collector_head":
		return 0
	if kind.begins_with("reach_collector_claw_"):
		return 1 if kind.ends_with("_l") else 2
	if kind.begins_with(LINK_PREFIX):
		return 3 + kind.unicode_at(kind.length() - 1) - "a".unicode_at(0)
	return -1


func _process(delta: float) -> void:
	_time += delta
	if _ensure_native() != null:
		_nat.set_cache(cache_on)
		_nat.idle(Engine.get_process_frames())


# --- between the messages, the nodes and the arms -----------------------------------------------

func _tell_clock() -> void:
	_nat.set_clock(_time, test_msec if test_msec >= 0 else Time.get_ticks_msec())
	if model != null:
		_nat.set_chunks(model.asteroid_chunks, int(model.asteroid_chunks_msec))


func _on_chunks() -> void:
	_tell_clock()
	_nat.chunks_changed(model.asteroid_chunks, int(model.asteroid_chunks_msec))


## A group of anim.gd's as the arms' library keeps it (Group.arms).
func _parts_of(group) -> RefCounted:
	var part: ModelLibrary.AnimPart = group.part
	var slot := slot_of(part.kind)
	if not _extra.has(part):
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.use_custom_data = true
		mm.mesh = part.mesh
		var mmi := MultiMeshInstance3D.new()
		mmi.multimesh = mm
		add_child(mmi)
		_extra[part] = [_nat.add_extra(mm, slot, part.pivot), mm]
	var parts: RefCounted = ClassDB.instantiate(&"CollectorPartsNative")
	parts.setup(group.mm, group.drawn, slot, int(_extra[part][0]), part.pivot, group.units, group.bases, group.customs)
	return parts


## What step_groups() and advance() of the library say happened, then the chunks the arms hold.
func _after(told: Array) -> void:
	if not told.is_empty():
		var events: PackedInt64Array = told[0]
		var places: PackedVector3Array = told[1]
		for i in places.size():
			var unit := events[i * 3]
			var arm := events[i * 3 + 1]
			match events[i * 3 + 2]:
				NEW_ARM:
					_new_arm(unit, arm)
				SET_OUT:
					SoundNotes.note_unit(unit, "ae", places[i])
				GRABBED:
					_carried[_nat.arm_carry(unit, arm)] = null
					SoundNotes.note_unit(unit, "mu", places[i])
					SoundNotes.note_unit(unit, "ar", places[i])
				BROUGHT:
					SoundNotes.note_unit(unit, "de", places[i])
	for chunk: String in _carried:  # (a handful of names; their models are read in the background)
		_carried[chunk] = Rockets.chunk_visual(chunk)
	_nat.place_held(_carried, Rockets.CHUNK_AXIS, CHUNK_SCALE)


func _new_arm(unit: int, arm: int) -> void:
	var held := MeshInstance3D.new()
	held.visible = false
	held.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(held)
	if not _collectors.has(unit):
		_collectors[unit] = []
	(_collectors[unit] as Array).append(held)
	_nat.set_held(unit, arm, held)
