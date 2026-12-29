shader_type spatial;
// The wires of the entity under the mouse (wires.gd highlight): the wire's own colour mixed with white,
// not lit, drawn a little thicker than the wire it covers.
render_mode cull_disabled, unshaded, shadows_disabled;

#include "res://shaders/ground_height.gdshaderinc"

uniform float white = 0.5;
uniform float grow = 0.006;  // tiles

void vertex() {
	VERTEX = ground_lift(VERTEX + NORMAL * grow, MODEL_MATRIX);
}

void fragment() {
	ALBEDO = mix(COLOR.rgb, vec3(1.0), white);
}
