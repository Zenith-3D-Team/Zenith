extends RefCounted
## The colour of cars, tanks and spidertrons (`vc`, docs/PROTOCOL.md). Factorio draws them bare and lays a mask over the
## parts a colour shows on, tinted with LuaEntity.color. Here the same parts of the model take it: factorio_material's
## vehicle paint, for the cells of the model's picture named below, or a whole textured material named MATERIAL in any
## pack's model. A model with neither (a mod's vehicle) stays as it is. --vehicle-paint=old: bare, as before.

const ModelLibrary := preload("res://scripts/world/model_library.gd")
const Switches := preload("res://scripts/switches.gd")

## A pack's material of this name is painted all over.
const MATERIAL := "vehicle_paint"
const ALL_CELLS := 0xFFFF
const BUILT_IN := "builtin:placeholders"
## The built-in models share one 4 by 4 picture of materials each: the cells (bit = row * 4 + column) that lie where
## Factorio's mask does, and how much lighter than the picture they are painted (the car's mask is white enamel, its
## model's plates grey: 140 against 97 in a red car's red). Car: the plates over the wheels, bonnet and sides
## (car-mask-*.png). Tank: turret and side plates and the rusty trim (tank-base-mask, tank-turret-mask). Spidertron:
## shell, hatch and leg covers (spidertron-body-mask and the legs' masks), its pistons and eyes left out.
const CELLS := {
	"car": [1 << 8, 1.45],
	"tank": [1 << 0 | 1 << 8, 1.0],
	"spidertron": [1 << 4 | 1 << 5, 1.0],
}
const TYPES := {"car": true, "spider-vehicle": true}
## f3d_paint_from says it is a vehicle's paint, and how much of it is colour: FROM - alpha * ALPHA_SPAN.
const FROM := -3000.0
const ALPHA_SPAN := 100.0

static var old := Switches.value("--vehicle-paint") == "old"


static func handles(type: String) -> bool:
	return not old and TYPES.has(type)


## Tells the materials of `mesh` (model `name`'s body or one of its parts) which of their picture is painted. They are
## the model's own, shared by every vehicle of the kind: the colour itself is each vehicle's.
static func mark(name: String, mesh: Mesh) -> void:
	if mesh == null:
		return
	var built_in: bool = CELLS.has(name) and str(ModelLibrary._drawing_pack_of(name).get("id", "")) == BUILT_IN
	for i in mesh.get_surface_count():
		var m := mesh.surface_get_material(i) as ShaderMaterial
		if m == null:
			continue
		if m.resource_name.to_lower().begins_with(MATERIAL):
			m.set_shader_parameter(&"vehicle_paint_cells", ALL_CELLS)
		elif built_in:
			var spec: Array = CELLS[name]
			m.set_shader_parameter(&"vehicle_paint_cells", int(spec[0]))
			m.set_shader_parameter(&"vehicle_paint_gain", float(spec[1]))


## `f3d_paint_from` for a colour laid on with `alpha` (0 to 1).
static func from_alpha(alpha: float) -> float:
	return FROM - clampf(alpha, 0.0, 1.0) * ALPHA_SPAN


## A `vc` record's colour (0xRRGGBB or -1, alpha 0-255), alpha 0 for none.
static func unpack(rgb: int, alpha: int) -> Color:
	if rgb < 0:
		return Color(1.0, 1.0, 1.0, 0.0)
	return Color8((rgb >> 16) & 255, (rgb >> 8) & 255, rgb & 255, clampi(alpha, 0, 255))
