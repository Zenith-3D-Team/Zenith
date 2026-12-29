extends RefCounted
## A plain lit material (shaders/plain_lit.gdshader) for the world's odd parts without a model or picture: a colour times
## the mesh's or MultiMesh's own colours. Not a StandardMaterial3D, which stays dark under lamps (lamp_lights.gd).

const SHADER := preload("res://shaders/plain_lit.gdshader")
## far_chunks.gd reads a material's vertices by these (_surface_params), with factorio_material's defaults for what it
## doesn't find; here a vertex colour is a colour and nothing else.
const AS_IT_IS := {"part_data": 0.0, "vertex_data": 0.0, "desaturate": 0.0, "value": 1.0}


static func make(color := Color.WHITE, roughness := 0.85, metallic := 0.0) -> ShaderMaterial:
	var m := ShaderMaterial.new()
	m.shader = SHADER
	m.set_shader_parameter("albedo", color)
	m.set_shader_parameter("roughness", roughness)
	m.set_shader_parameter("metallic", metallic)
	for key: String in AS_IT_IS:
		m.set_shader_parameter(key, AS_IT_IS[key])
	return m
