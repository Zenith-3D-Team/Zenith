shader_type spatial;
// What Zenith draws without a model or picture of its own (scripts/world/plain_lit.gd): placeholder boxes and cones,
// rubble, stumps, the silo's lift, tank windows. A plain colour times the vertex's or instance's, as a StandardMaterial3D
// with vertex colours draws it, and with the lamps' light, which those can't have.
render_mode diffuse_burley, specular_schlick_ggx;

#include "res://shaders/lamp_light.gdshaderinc"

uniform vec4 albedo : source_color = vec4(1.0);
uniform float roughness : hint_range(0.0, 1.0) = 0.85;
uniform float metallic : hint_range(0.0, 1.0) = 0.0;

void fragment() {
	ALBEDO = albedo.rgb * COLOR.rgb;
	ROUGHNESS = roughness;
	METALLIC = metallic;
	EMISSION += LAMP_DAY_EMISSION;
}
