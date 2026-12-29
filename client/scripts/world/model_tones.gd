extends RefCounted
## A model drawn brighter, darker or in another tint than its file, as its pack asks (pack.json "tones",
## docs/MODEL-PACK-STANDARD.md): the built-in packs' models were up to twice as bright as Factorio's sprites or half,
## and tools/look/model_tones.py works out from pictures of both games what makes up for it. The models' files stay as
## their makers left them. The gain is linear light, a channel each, on the shader's `model_tint`, so far chunks'
## bakes (far_chunks.gd _surface_params) have it too.
##
## "own_paint" in pack.json: Factorio doesn't lay the player's colour on this turret (the artillery turret's yellow is its
## own), so it isn't laid on the model either.
##
## --model-tones=old: every model as bright as its file says, as before (a turret's own paint stays its own).

const ModelPacks := preload("res://scripts/world/model_packs.gd")
const MaterialRows := preload("res://scripts/world/material_rows.gd")
const Switches := preload("res://scripts/switches.gd")

static var old := Switches.value("--model-tones") == "old"


## The mesh, the moving parts (ModelLibrary.AnimPart) and the arm (`rig`, ModelLibrary._rigs) of a model just made from `source`, given its pack's tone. The
## materials are this model's own: nothing else draws with them yet.
static func prepare(mesh: Mesh, parts: Array, rig: Dictionary, source: String, file: String) -> void:
	var gain := Vector3.ONE if old else ModelPacks.tone(source, file)
	var keeps := ModelPacks.own_paint(source, file)
	if gain == Vector3.ONE and not keeps:
		return
	var meshes: Array = [mesh] + (rig.get("meshes", []) as Array)
	for part: RefCounted in parts:
		meshes.append(part.get("mesh"))
	for m: Mesh in meshes:
		if m == null:
			continue
		for i in m.get_surface_count():
			_give(m.surface_get_material(i) as ShaderMaterial, tint(gain), keeps)


## A gain as the colour that `model_tint` (source_color) turns back into it.
static func tint(gain: Vector3) -> Color:
	return Color(gain.x, gain.y, gain.z).linear_to_srgb()


static func _give(material: ShaderMaterial, colour: Color, keeps: bool) -> void:
	if material == null:
		return
	# A merged material's rows are asked for their colours by the far chunks; the shader reads the model's own.
	for m: ShaderMaterial in [material] + MaterialRows.rows(material):
		m.set_shader_parameter(&"model_tint", colour)
		if keeps:
			m.set_shader_parameter(&"use_turret_mask", true)  # with no mask of its own: painted nowhere
