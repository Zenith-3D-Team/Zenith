shader_type spatial;
// A combinator's activity light (combinator_displays.gd): a small cyan glow that faces the camera, on its lens.
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, fog_disabled, shadows_disabled;

#include "res://shaders/ground_height.gdshaderinc"

uniform vec3 colour : source_color = vec3(0.0, 0.95, 1.0);
uniform float reach = 128.0;

void vertex() {
	vec4 at = MODEL_MATRIX[3];
	at.y += ground_h(at.xz);
	vec3 to_camera = CAMERA_POSITION_WORLD - at.xyz;
	float away = length(to_camera);
	at.xyz += to_camera / max(away, 0.001) * min(0.08, away * 0.25);  // clear of the lens
	MODELVIEW_MATRIX = VIEW_MATRIX * mat4(INV_VIEW_MATRIX[0], INV_VIEW_MATRIX[1], INV_VIEW_MATRIX[2], at);
	if (away > reach) {
		VERTEX = vec3(0.0);
	}
}

void fragment() {
	float r2 = dot(UV * 2.0 - 1.0, UV * 2.0 - 1.0);
	float edge = max(1.0 - r2, 0.0);
	ALBEDO = colour * (exp(-r2 * 12.0) + exp(-r2 * 4.0) * 0.25) * edge * edge;
}
