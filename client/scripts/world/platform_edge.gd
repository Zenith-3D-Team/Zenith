extends Node3D
## What becomes of a space platform's edge (hull.lua, docs/PROTOCOL.md `ptd` and `pej`): cracks over the foundation
## tiles that lost health, darker and wider the more they lost, and the items thrown overboard, which drift away from
## where an inserter dropped them until they vanish. Tiles that are gone come as changed chunks (world.gd).
##
## Where the items are is worked out in C++ (OverboardNative); without it none are drawn.
## --platform-damage=off: no cracks. --platform-overboard=off: no drifting items. Both off: as before.

const ProtoDB := preload("res://scripts/world/protos.gd")
const ItemCards := preload("res://scripts/world/item_cards.gd")
const ItemModels := preload("res://scripts/world/item_models.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const Switches := preload("res://scripts/switches.gd")
const GameClock := preload("res://scripts/world/game_clock.gd")
const Wire := preload("res://scripts/util/wire.gd")
const CracksShader := preload("res://shaders/platform_cracks.gdshader")

const CRACK_HEIGHT := 0.012  # over the deck, under what stands on it
const ITEM_HEIGHT := 0.05
const TILE_HEALTH := 50.0    # what `ptd` counts the lost health against

static var cracks_on := Switches.on("--platform-damage")
static var items_on := Switches.on("--platform-overboard")

var protos: ProtoDB:
	set(value):
		protos = value
		_cards.protos = value
var world   # world.gd: the surface shown
## The game's tick by what is played (the menu's backdrop, backdrop_layers.gd); -1: the game's own, Bridge's.
var played_tick := -1

var _cards := ItemCards.new()
var _nat: RefCounted = null
var _cracks := MultiMeshInstance3D.new()
var _clock := GameClock.new()
## The cracks drawn: [x, z, damage (0 to 1), ...] (a headless MultiMesh keeps nothing to look at).
var cracks := PackedFloat32Array()


func _ready() -> void:
	_cards.name = "Items"
	add_child(_cards)
	var quad := PlaneMesh.new()
	quad.size = Vector2.ONE
	var mat := ShaderMaterial.new()
	mat.shader = CracksShader
	quad.material = mat
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_custom_data = true
	mm.mesh = quad
	_cracks.name = "Cracks"
	_cracks.multimesh = mm
	_cracks.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_cracks)
	set_process(false)


func reset() -> void:
	_cards.reset()
	_cracks.multimesh.instance_count = 0
	cracks.clear()
	if _nat != null:
		_nat.clear()
	set_process(false)


func handle(msg: Dictionary) -> void:
	if world != null and int(msg.get("si", -1)) != int(world.surface_index):
		return  # (said before the client's world went elsewhere)
	match str(msg.get("t", "")):
		"ptd":
			if cracks_on:
				_draw_cracks(Wire.array(msg.get("l")))
		"pej":
			if items_on and (Bridge.world_ready or played_tick >= 0):
				_take_items(Wire.array(msg.get("l")))


## [x, y, lost health, ...]: all the damaged tiles there are.
func _draw_cracks(l: Array) -> void:
	var mm := _cracks.multimesh
	mm.instance_count = l.size() / 3
	cracks.clear()
	for i in mm.instance_count:
		var x := int(l[i * 3])
		var y := int(l[i * 3 + 1])
		var damage := int(l[i * 3 + 2]) / TILE_HEALTH
		cracks.append_array([x + 0.5, y + 0.5, damage])
		mm.set_instance_transform(i, Transform3D(Basis.IDENTITY, Vector3(x + 0.5, CRACK_HEIGHT, y + 0.5)))
		mm.set_instance_custom_data(i, Color(damage, posmod(x * 73 + y * 179, 251) / 251.0, 0.0, 0.0))


func crack_count() -> int:
	return _cracks.multimesh.instance_count


## [[item id, x, y, vx, vy, born, ends], ...]: new ones, and now and then all of them again.
func _take_items(l: Array) -> void:
	if _nat == null and NativeLibrary.ensure() and ClassDB.class_exists(&"OverboardNative"):
		_nat = ClassDB.instantiate(&"OverboardNative")
	if _nat == null:
		return
	for r in l:
		if not (r is Array and r.size() >= 7):
			continue
		var x := int(r[1])
		var y := int(r[2])
		var seed := ItemModels.ModelPacks.variant_seed(Vector2i(x, y)) + int(r[5])
		_nat.put(_cards.variant_key(int(r[0]), seed), Vector2(x, y) / 256.0, Vector2(int(r[3]), int(r[4])) / 256.0,
			int(r[5]), int(r[6]), ItemCards.turn_for(x * 92821 + y + int(r[5])))
	if not is_processing() and _nat.count() > 0:
		_clock = GameClock.new()
		set_process(true)


func item_count() -> int:
	return _nat.count() if _nat != null else 0


func _process(delta: float) -> void:
	var newest: int = played_tick if played_tick >= 0 else Bridge.server_tick
	if newest > _clock.newest:
		_clock.heard(newest)
	step(_clock.advance(delta))


## Draws the items where they are at `tick`.
func step(tick: float) -> void:
	var places: Dictionary = _nat.step(tick, ITEM_HEIGHT)
	_cards.draw(places, _nat.turns())
	if _nat.count() == 0:
		set_process(false)
