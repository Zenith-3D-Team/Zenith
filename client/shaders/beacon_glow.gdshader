shader_type spatial;
// A beacon's glow (beacon_lights.gd), facing the camera, in its modules' colours (COLOR, linear). Blended, not added: the
// middle covers the model's own lamp, whose colour is one for all. COLOR.a 1: the model has electricity on its mast
// (beacon_light.gdshader), and near the camera the glow is soft and goes up with its pulse; far off, and on every other
// model (COLOR.a 0), it stands steady over the lamp.
render_mode unshaded, blend_mix, depth_draw_never, cull_disabled, fog_disabled, shadows_disabled;

#include "res://shaders/ground_height.gdshaderinc"
#include "res://shaders/beacon_pulse.gdshaderinc"

uniform float reach = 128.0;
uniform float energy = 1.4;

varying flat float strength;

void vertex() {
	vec4 at = MODEL_MATRIX[3];
	float near = COLOR.a * (1.0 - beacon_thin(at.xyz, CAMERA_POSITION_WORLD));
	float u = beacon_cycle(at.xyz);
	float steady = 1.0 - near;
	float pulse = near * 0.45 * beacon_bright(u);
	strength = steady + pulse;
	// At the height of what gives its light: on the pulse near by, over the lamp far off or between two pulses (no jump).
	at.y = mix(at.y, beacon_height(u), pulse / max(strength, 0.0001));
	at.y += ground_h(at.xz);
	vec3 to_camera = CAMERA_POSITION_WORLD - at.xyz;
	float away = length(to_camera);
	at.xyz += to_camera / max(away, 0.001) * min(0.2, away * 0.25);  // clear of the mast
	MODELVIEW_MATRIX = VIEW_MATRIX * mat4(INV_VIEW_MATRIX[0], INV_VIEW_MATRIX[1], INV_VIEW_MATRIX[2], at);
	if (away > reach) {
		VERTEX = vec3(0.0);
	}
}

void fragment() {
	float r2 = dot(UV * 2.0 - 1.0, UV * 2.0 - 1.0);
	float edge = max(1.0 - r2, 0.0);
	ALBEDO = COLOR.rgb * energy;
	ALPHA = min(exp(-r2 * 45.0) + exp(-r2 * 5.0) * 0.4, 1.0) * edge * edge * strength;
}
