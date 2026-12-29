extends Node3D
## What sticks to a creature, a character or a vehicle (`sk`, docs/PROTOCOL.md): the flames of a burning biter, the
## slowdown capsule's swirl, a spitter's acid. Factorio keeps them as entities of type "sticker" and scatters their
## animation over the owner's sticker_box, `stickers_per_square_meter` (15) of them; so here, over its body as the
## camera sees it, following it. Which picture, how big and how fast: data/weapon_fx.json `sk` and `sb`, written from
## Factorio's prototypes by tools/weapon_fx_index.py; the sheets come from the player's install. One MultiMesh a kind,
## packed by the native library (MoversNative.pack_stickers). --stickers=off: none, and the bridge isn't asked.
##
## A burning creature lights nothing round it: Factorio's StickerPrototype has no light (its fire-sticker's animation is
## only `draw_as_glow`: the flame itself drawn again as light, so night doesn't dim it, as `glow` does here). The light
## in a flamethrower fight comes from the fires on the ground and the stream (weapon_fx.gd, fx/combat_lights.gd).

const Switches := preload("res://scripts/switches.gd")
const JobPool := preload("res://scripts/world/job_pool.gd")
const SoundBank := preload("res://scripts/fx/sound_bank.gd")
const SPRITE_SHADER := preload("res://shaders/fx_sprite.gdshader")
const SceneLight := preload("res://scripts/fx/scene_light.gd")
const SmokeStore := preload("res://scripts/world/smoke_store.gd")

const PER_TILE := 15.0
const MOST_CARDS := 14  # on one owner
const ROOM := 64  # cards of one kind a MultiMesh starts with
## Ticks without a list before the last one no longer counts (they come every 15 while anything is stuck).
const STALE_TICKS := 90.0
const CHARACTER_TOP := 1.7

static var on := Switches.value("--stickers") != "off"


## One layer of one kind of sticker.
class Layer:
	var spec: Array  # weapon_fx.json's layer
	var mmi: MultiMeshInstance3D  # null until its atlas is made
	var frames := 1
	var glow := false
	var tint := Color.WHITE
	var brightness := -1.0
	var light := -Vector3.ONE  # the shader's own: not lit so


## One kind's owners as the last list had them, for pack_stickers: a place and six numbers each.
class Owners:
	var units := PackedInt64Array()
	var feet := PackedVector3Array()
	var numbers := PackedFloat32Array()
	var counts := PackedInt32Array()
	var cards := 0


var movers: Node3D  # movers.gd
var avatar: Node3D  # avatar.gd
var weapons: Node  # fx/weapon_fx.gd: the data and the atlases

var _heard := -1.0  # the tick of the last list
var _stuck := {}  # name -> Owners
var _burning := {}  # unit -> the name of the fire sticker on it
var _kinds := {}  # name -> Array[Layer] ([] for one without a picture)
var _jobs := []  # [Layer, task, result]
var _store: RefCounted = null
var _store_asked := false


## {t: "sk", k, l: [unit, sticker, ticks left, ...], n: [name, ...]}: all of them near the focus. A sticker is the number
## of its name in `n` (from 1), or without `n` the name itself (a bridge that doesn't know hello `skn`).
func handle(msg: Dictionary) -> void:
	if not on:
		return
	_heard = float(msg.get("k", 0))
	_stuck.clear()
	_burning.clear()
	var l = msg.get("l")
	if not (l is Array):
		return
	var names = msg.get("n")
	for i in range(0, l.size() - 2, 3):
		var unit := int(l[i])
		var name := ""
		if l[i + 1] is String:
			name = l[i + 1]
		elif names is Array and int(l[i + 1]) >= 1 and int(l[i + 1]) <= names.size():
			name = str(names[int(l[i + 1]) - 1])
		if name == "" or _layers_of(name).is_empty():
			continue
		var owners: Owners = _stuck.get(name)
		if owners == null:
			owners = Owners.new()
			_stuck[name] = owners
		if _add(owners, unit, name, float(l[i + 2])) and int(weapons.data["sk"][name].get("fire", 0)) == 1:
			_burning[unit] = name


## Whether the flames on `unit` are drawn here, so fx.gd leaves out its own guess at a burning body: not while their
## picture is still being cut, nor without the player's install or the native library.
func burns(unit: int) -> bool:
	return _burning.has(unit) and _packs() and _heard >= 0.0 and movers.clock.tick - _heard <= STALE_TICKS \
		and _kinds[_burning[unit]].any(func(layer: Layer) -> bool: return layer.mmi != null)


func clear() -> void:
	_heard = -1.0
	_stuck.clear()
	_burning.clear()


## The movers' record store, which packs the cards; false without the native library or with one from before them.
func _packs() -> bool:
	if not _store_asked and movers != null:
		_store_asked = true
		var store: RefCounted = movers.records.store()
		if store != null and store.has_method(&"pack_stickers"):
			_store = store
	return _store != null


func _layers_of(name: String) -> Array:
	if _kinds.has(name):
		return _kinds[name]
	if weapons == null:
		return []
	var layers: Array = []
	var rec: Dictionary = weapons.data.get("sk", {}).get(name, {})
	var variations: Array = rec.get("a", [])
	for spec: Array in (variations[0] if not variations.is_empty() else []):
		var layer := Layer.new()
		layer.spec = spec
		layer.glow = int(spec[11]) == 1
		layer.tint = straight(spec[9])
		layers.append(layer)
		_start(layer)
	_kinds[name] = layers
	return layers


## Factorio's tint is laid on with its colour as it is and its alpha only hiding what is behind (a flame of 0.5 grey at
## 0.18 is mostly light added); a card's colour is multiplied by its alpha, so it is divided by it here.
static func straight(tint: Variant) -> Color:
	if not (tint is Array) or tint.size() < 4:
		return Color.WHITE
	var a := maxf(float(tint[3]), 0.01)
	return Color(float(tint[0]) / a, float(tint[1]) / a, float(tint[2]) / a, a)


## The layer's frames cut into an atlas from the player's install, on a worker thread.
func _start(layer: Layer) -> void:
	var dir: String = SoundBank.data_dir()
	if dir == "":
		return
	var result: Array = []
	_jobs.append([layer, JobPool.task(weapons._atlas.bind(dir, layer.spec, result), JobPool.FAR, "sticker atlas", result, "tex"), result])


func _finish_jobs() -> void:
	for i in range(_jobs.size() - 1, -1, -1):
		var job: Array = _jobs[i]
		if not JobPool.task_done(job[1], "tex"):
			continue
		JobPool.task_finish(job[1], "tex")
		_jobs.remove_at(i)
		var made: Array = job[2]
		if made.is_empty():
			continue
		var layer: Layer = job[0]
		layer.frames = maxi(int(made[2]), 1)
		var material := ShaderMaterial.new()
		material.shader = SPRITE_SHADER
		material.set_shader_parameter(&"atlas", made[0])
		material.set_shader_parameter(&"grid", made[1])
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.use_colors = true
		mm.use_custom_data = true
		mm.mesh = QuadMesh.new()
		mm.instance_count = ROOM
		mm.visible_instance_count = 0
		layer.mmi = MultiMeshInstance3D.new()
		layer.mmi.multimesh = mm
		layer.mmi.position.y = -float(layer.spec[7][1])  # the picture's own shift, up
		layer.mmi.material_override = material
		layer.mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(layer.mmi)


func _exit_tree() -> void:
	for job: Array in _jobs:
		JobPool.task_finish(job[1], "tex")
	_jobs.clear()


func _process(_delta: float) -> void:
	if not _jobs.is_empty():
		_finish_jobs()
	if _kinds.is_empty() or not _packs():
		return
	var cam := get_viewport().get_camera_3d()
	var elapsed: float = movers.clock.tick - _heard
	var stale := cam == null or _heard < 0.0 or elapsed > STALE_TICKS
	for name: String in _kinds:
		var owners: Owners = null if stale else _stuck.get(name)
		_draw(_kinds[name], owners, cam, elapsed)


func _draw(layers: Array, owners: Owners, cam: Camera3D, elapsed: float) -> void:
	var cards := owners.cards if owners != null else 0
	var slots := PackedInt32Array()
	if cards > 0:
		slots = movers.drawn_slots(owners.units, owners.feet)
		if avatar != null and avatar.unit != 0:
			var own := owners.units.find(avatar.unit)
			if own >= 0:
				slots[own] = -1
				owners.feet[own] = avatar.position + avatar.lifted()
	for layer: Layer in layers:
		if layer.mmi == null:
			continue
		var mm := layer.mmi.multimesh
		if cards > 0:
			if mm.instance_count < cards:
				mm.instance_count = cards * 2
			var spec := layer.spec
			var size := Vector2(float(spec[1]), float(spec[2])) * float(spec[6]) / 32.0
			RenderingServer.multimesh_set_buffer(mm.get_rid(), _store.pack_stickers(owners.feet, slots, owners.numbers, owners.counts,
				cam.global_position, size, layer.tint, layer.frames, movers.clock.tick * float(spec[5]), elapsed, mm.instance_count))
			var light := SceneLight.left  # (as the effects' cards, sprite_fx.gd _dim)
			var by_light := not layer.glow and SmokeStore.enabled
			var bright := 1.0 if layer.glow or by_light else lerpf(1.0, 0.3, float(weapons.sprites.night))
			if by_light and light != layer.light:
				layer.light = light
				(layer.mmi.material_override as ShaderMaterial).set_shader_parameter(&"scene_light", light)
			if bright != layer.brightness:
				layer.brightness = bright
				(layer.mmi.material_override as ShaderMaterial).set_shader_parameter(&"brightness", bright)
		if mm.visible_instance_count != cards:
			mm.visible_instance_count = cards


## Adds `unit` with a sticker `name` to `owners`: where on it the cards lie and how many; false when it isn't here.
func _add(owners: Owners, unit: int, name: String, left: float) -> bool:
	var top := CHARACTER_TOP
	var owner_name := "character"
	var girth := 0.2  # half its width: the cards lie on the side the camera sees, not inside the body
	var box: Array = []
	if avatar == null or unit != avatar.unit:
		var proto = movers.protos.entity(movers.proto_of(unit)) if movers.protos != null and movers.proto_of(unit) != 0 else null
		if proto == null:
			return false
		top = maxf(movers.top_of(unit), 0.3)
		owner_name = proto.name
		girth = proto.size().x * 0.5
		box = [proto.box_min.x * 0.5, proto.box_min.y * 0.5, proto.box_max.x * 0.5, proto.box_max.y * 0.5]
	box = weapons.data.get("sb", {}).get(owner_name, box)
	if box.size() < 4:
		return false
	var width := float(box[2]) - float(box[0])
	var n := 1 if int(weapons.data["sk"][name].get("one", 0)) == 1 else cards_on(width * (float(box[3]) - float(box[1])))
	owners.units.append(unit)
	owners.feet.append(Vector3.ZERO)
	owners.numbers.append_array(PackedFloat32Array([width * 0.5, top * 0.15, top * 0.8, float(unit % 1009), left, girth]))
	owners.counts.append(n)
	owners.cards += n
	return true


## How many cards Factorio scatters over a sticker box of `area` tiles.
static func cards_on(area: float) -> int:
	return clampi(roundi(area * PER_TILE), 1, MOST_CARDS)
