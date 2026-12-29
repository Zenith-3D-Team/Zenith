extends RefCounted
## A train's lights at its two ends by night (movers.gd): red at the rear of a moving one, blue at both ends of a
## standing one, and headlights only where a locomotive leads. Factorio gives every carriage of rolling stock red
## `back_light`s and blue `stand_by_light`s, 0.6 tiles either side and 3.5 along, above darkness 0.3, and locomotives
## a `front_light`. Red and blue are glow cards (vehicle_lights.gd's glare: seen from the side they shine to), no
## real lights. Which end is which comes from `tr`: the carriages front first, and the speed's sign.

const Switches := preload("res://scripts/switches.gd")
const Wire := preload("res://scripts/util/wire.gd")
const VehicleLights := preload("res://scripts/world/vehicle_lights.gd")
const GroundHeight := preload("res://scripts/world/ground_height.gd")

enum { NONE, HEAD, REAR, STAND_BY }

const COLOURS := {REAR: Color(1.0, 0.1, 0.05), STAND_BY: Color(0.05, 0.2, 1.0)}
const WHITE := 0.12  # how much of white is mixed into them, for the hot middle
const ACROSS := 0.6
const HEIGHT := 1.1
const AHEAD := 3.55  # at the buffers of the models, 3.5 long either way
const SIZE := 0.9

## --train-rear-lights=off: no red and blue lights, and every locomotive's headlights lit, as before.
static var on := Switches.on("--train-rear-lights")

## The place has to be worked out again before the next frame: a carriage got its model, or night fell.
var due := false
var _trains: Array = []  # the last `tr`
var _beam := 0.0
var _lit := {}  # unit -> [the lamps at its own front, at its own back], a Node3D or null each
var _dark := {}  # units of the locomotives whose headlights are out


## THE RULE: what an outer end of a train shows. `leads`: the end the train moves towards.
## Not yet seen in Factorio, only likely: its data has the lights, not when they show (docs/FACTORIO-CHECKS.md, N9 9).
static func end_light(moving: bool, leads: bool) -> int:
	if not moving:
		return STAND_BY
	return HEAD if leads else REAR


func heard(trains: Array, movers: Dictionary) -> void:
	_trains = trains
	place(movers)


## `beam`: how much lamps show (Avatar.beam of the night).
func set_beam(beam: float) -> void:
	if (beam > 0.01) != (_beam > 0.01):
		due = true
	_beam = beam
	for unit in _lit:
		_shine(_lit[unit])


## Whether this locomotive's headlights are out: it doesn't lead a moving train. One `tr` doesn't tell of keeps them.
func dark(unit: int) -> bool:
	return _dark.has(unit)


## The lamps under a carriage's node (its model is made anew: they stay).
func lamps_of(unit: int) -> Array:
	return _lit.get(unit, [])


## The carriage is gone, its lamps with its node.
func gone(unit: int) -> void:
	_lit.erase(unit)


func clear() -> void:
	_trains = []
	_lit.clear()
	_dark.clear()


## Puts every train's lights where they belong. `movers`: unit -> movers.gd Mover.
func place(movers: Dictionary) -> void:
	due = false
	_dark.clear()
	var want := {}  # unit -> [light at its own front, at its own back]
	for r in _trains:
		if not (r is Array) or r.size() < 7:
			continue
		var units := Wire.array(r[6])
		if units.is_empty():
			continue
		for u in units:
			_dark[int(u)] = true
		var speed := int(r[3])
		var last := units.size() - 1
		for back in 2:
			var unit := int(units[last if back == 1 else 0])
			var m: Variant = movers.get(unit)
			if m == null or not is_instance_valid(m.node):
				continue
			var light := end_light(speed != 0, (speed > 0) == (back == 0))
			var inner: Variant = movers.get(int(units[last - 1 if back == 1 else 1])) if last > 0 else null
			var side := 0 if _front_is_outside(m, inner, back == 0, speed) else 1
			if light == HEAD and side == 0:
				_dark.erase(unit)
			if light == REAR or light == STAND_BY:
				var sides: Array = want.get(unit, [NONE, NONE])
				sides[side] = light
				want[unit] = sides
	if _beam <= 0.01:
		want.clear()
	for unit in _lit.keys():
		if not want.has(unit):
			for lamps in _lit[unit]:
				_drop(lamps)
			_lit.erase(unit)
	for unit in want:
		var m = movers[unit]
		var pair: Array = _lit.get(unit, [null, null])
		for side in 2:
			var light := int(want[unit][side])
			if pair[side] != null and (not is_instance_valid(pair[side]) or int(pair[side].get_meta("light")) != light):
				_drop(pair[side])
				pair[side] = null
			if pair[side] == null and light != NONE:
				pair[side] = _make(light, side)
				m.node.add_child(pair[side])
		_lit[unit] = pair
		_shine(pair)
		lift(m)


## Whether the end carriage `m` has its own front at the outside of the train. `inner`: its neighbour, null when it
## has none or none is known. `first`: it is the front of the train.
static func _front_is_outside(m, inner: Variant, first: bool, speed: int) -> bool:
	var yaw: float = m.yaw_goal
	var forward := Vector3(-sin(yaw), 0.0, -cos(yaw))
	if inner != null:
		return forward.dot(m.target - inner.target) >= 0.0
	# One carriage alone: by the way it moves, for its train's front can be either end of it.
	var way := forward.dot(m.target - m.from)
	if speed == 0 or absf(way) < 0.001:
		return first
	return (way > 0.0) == ((speed > 0) == first)


## Two lamps shining out of the carriage's own front (`side` 0) or back.
static func _make(light: int, side: int) -> Node3D:
	var rig := Node3D.new()
	rig.name = "EndLights%d" % side
	rig.set_meta("light", light)
	rig.rotation.y = PI * side
	var quad := QuadMesh.new()
	quad.size = Vector2.ONE
	for x: float in [-ACROSS, ACROSS]:
		var card := MeshInstance3D.new()
		card.mesh = quad
		card.material_override = VehicleLights.glare_material(COLOURS[light], WHITE)
		card.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		card.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
		card.position = Vector3(x, HEIGHT, -AHEAD)
		card.scale = Vector3(SIZE, SIZE, SIZE)
		rig.add_child(card)
	return rig


static func _drop(lamps: Variant) -> void:
	if lamps != null and is_instance_valid(lamps):
		lamps.free()


func _shine(pair: Array) -> void:
	for lamps in pair:
		if lamps != null and is_instance_valid(lamps):
			for card: MeshInstance3D in lamps.get_children():
				card.set_instance_shader_parameter("glow", clampf(_beam, 0.0, 1.0))


## Up onto an add-on's hills, as the model is lifted in its shader.
func lift(m) -> void:
	var pair: Array = _lit.get(m.unit, [])
	for side in pair.size():
		if pair[side] != null and is_instance_valid(pair[side]):
			var at: Vector3 = m.node.transform * Vector3(0.0, 0.0, AHEAD * (2 * side - 1))
			pair[side].position.y = GroundHeight.at(at.x, at.z)
