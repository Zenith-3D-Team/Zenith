shader_type spatial;
// The depth of a see-through rock (passing_asteroids.gd), written just before the rock is drawn over it:
// a pixel blends its nearest side only, never its far side or another bump of it as well. Draws no colour.

render_mode blend_mix, depth_draw_always, cull_back, unshaded, shadows_disabled;

void vertex() {
	VERTEX *= 0.998;  // just inside the surface drawn next, whatever that shader's rounding
}

void fragment() {
	ALBEDO = vec3(0.0);
	ALPHA = 0.0;
}
