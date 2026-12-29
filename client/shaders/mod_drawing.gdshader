shader_type spatial;
// Mods' drawings in the world (scripts/world/mod_drawings.gd): flat colour, no light or shadow, lifted by the hills.
// Hidden by what stands over them; those not drawn on the ground also show faintly through (mod_drawing_through).
render_mode unshaded, blend_mix, depth_draw_never, cull_disabled, shadows_disabled, fog_disabled;

#include "res://shaders/ground_height.gdshaderinc"

void vertex() {
	VERTEX.y += ground_h((MODEL_MATRIX * vec4(VERTEX, 1.0)).xz);
}

void fragment() {
	ALBEDO = COLOR.rgb;
	ALPHA = COLOR.a;
}
