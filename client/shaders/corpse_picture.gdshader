shader_type spatial;
// Factorio's picture of a corpse that is only a splash, flat on the ground (corpse_pictures.gd): lit as the flat decoratives'
// pictures are (decorative_flat.gdshader), with no gleam, which would wash its colours out.
render_mode blend_mix, depth_draw_never, cull_back, specular_disabled;

#include "res://shaders/ground_height.gdshaderinc"
#define LAMP_ON_GROUND
#include "res://shaders/lamp_light.gdshaderinc"
#include "res://shaders/picture_gain.gdshaderinc"

uniform sampler2D sheet : source_color, filter_linear_mipmap_anisotropic, repeat_disable;
uniform bool on_ground = false;  // its node stands on an add-on's hills already (api.creatures.make_ragdoll_node)
// As factorio_material's, set by api.creatures: an add-on's corpse rotting away (0-1) and burnt (0-1).
uniform float rig_decay = 0.0;
uniform float rig_burn = 0.0;
varying vec2 ground_at;

void vertex() {
	ground_at = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xz;
	VERTEX = ground_lift(VERTEX, MODEL_MATRIX);
	if (on_ground) {
		VERTEX -= ground_up_in(MODEL_MATRIX, ground_h(MODEL_MATRIX[3].xz));
	}
}

void fragment() {
	vec4 c = texture(sheet, UV);
	ALBEDO = c.rgb * PICTURE_GAIN * mix(1.0, 0.15, rig_burn);
	EMISSION = lamp_light_emission(ALBEDO, ground_at, 0.0, 1.0);
	ALPHA = c.a * (1.0 - smoothstep(0.45, 1.0, rig_decay));
}
