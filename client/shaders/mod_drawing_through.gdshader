shader_type spatial;
// The faint copy of a mod's drawing seen through buildings (mod_drawing.gdshader).
render_mode unshaded, blend_mix, depth_draw_never, depth_test_disabled, cull_disabled, shadows_disabled, fog_disabled;

#include "res://shaders/ground_height.gdshaderinc"

uniform float strength = 0.2;

void vertex() {
	VERTEX.y += ground_h((MODEL_MATRIX * vec4(VERTEX, 1.0)).xz);
}

void fragment() {
	ALBEDO = COLOR.rgb;
	ALPHA = COLOR.a * strength;
}
