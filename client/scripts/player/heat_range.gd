extends RefCounted
## The tiles a heat source keeps from freezing, marked while one is held or pointed at, on a planet
## where machines freeze. The reach is the prototype's heating radius (`planet.heat`), counted from the
## edge of the entity.

const Switches := preload("res://scripts/switches.gd")
const CursorOverlay := preload("res://scripts/player/cursor_overlay.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")

## --heat-range=on shows them. Off by default: nothing in Factorio's data speaks of such an area.
static var on := Switches.value("--heat-range") == "on"
const FILL := Color(1.0, 0.45, 0.12, 0.2)


## Whether machines freeze here. The bridge doesn't say it of a planet, so: Aquilo, and wherever
## something has frozen (a mod's cold planet).
static func freezes(model) -> bool:
	return str(model.planet.get("name", "")) == "aquilo" or not (model.frozen as Dictionary).is_empty()


## The marks for a source of `proto` at `pos`, turned to `dir`; [] when it heats nothing here.
static func marks(model, proto: ProtoDB.EntityProto, pos: Vector2, dir: int) -> Array:
	if not on or proto == null or not model.heating_radius.has(proto.id) or not freezes(model):
		return []
	var size := Vector2(proto.tile_size)
	if dir == 4 or dir == 12:
		size = Vector2(size.y, size.x)
	var radius := float(model.heating_radius[proto.id])
	return [CursorOverlay.cover([Rect2(pos - size * 0.5, size).grow(radius)], FILL)]
