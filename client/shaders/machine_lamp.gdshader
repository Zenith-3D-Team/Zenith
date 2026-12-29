shader_type spatial;
// A machine's status lamp on the model's own lamp part (signal_lights.gd): the part drawn again, a little larger, over
// the model's, in the colour of what the machine is doing, as bright by day as by night. In the pass signal_glow.gdshader's
// lens is drawn in, and lifted on hills vertex by vertex as the model under it is.
render_mode unshaded, blend_premul_alpha, depth_draw_always, cull_back, fog_disabled;

#include "res://shaders/ground_height.gdshaderinc"

uniform float gain = 1.6;

void vertex() {
	VERTEX = ground_lift(VERTEX, MODEL_MATRIX);
}

void fragment() {
	// Brighter where it faces the viewer: a lit lens, not a flat cut-out.
	float facing = clamp(dot(normalize(NORMAL), VIEW), 0.0, 1.0);
	ALBEDO = COLOR.rgb * gain * mix(0.55, 1.15, facing);
	ALPHA = 1.0;
}
