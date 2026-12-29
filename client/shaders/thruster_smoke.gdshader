shader_type spatial;
// Reuse the plume's rings in a second pass. Cool vapour can veil the stars
// without adding another bright flame or requiring per-engine particles.
render_mode unshaded, blend_mix, depth_draw_never, cull_back, fog_disabled, shadows_disabled;

#include "res://shaders/thruster_common.gdshaderinc"

global uniform bool f3d_thruster_smoke;
uniform float smoke_density : hint_range(0.0, 1.0) = 0.57;
// Keep the expanded sleeve inside ModelLibrary.THRUSTER_SMOKE_BOUNDS.
const float TRAIL_START = 5.0;
const float TRAIL_END = 30.0;
const float SPEED = 17.0;
varying flat vec3 exhaust_axis;
varying flat float travel;
varying vec3 radial;
varying float along;
varying float opacity;

void vertex() {
	vec3 delta = VERTEX - MOUTH;
	float axial = dot(delta, AXIS);
	along = clamp(axial / EXHAUST_LENGTH, 0.0, 1.0);
	vec3 arm = delta - AXIS * axial;
	vec3 outward = arm / max(length(arm), 0.0001);
	exhaust_axis = normalize(mat3(MODELVIEW_MATRIX) * AXIS);
	radial = mat3(MODELVIEW_MATRIX) * outward;
	float distance_aft = mix(TRAIL_START, TRAIL_END, along);
	travel = (f3d_anim_time.x + 5.0 * hash12(MODEL_MATRIX[3].xz + 0.71)) * SPEED;

	// Hide the sleeve looking straight through the nozzle or flying inside it.
	vec3 eye = -(MODELVIEW_MATRIX * vec4(MOUTH, 1.0)).xyz;
	float rear = dot(eye, exhaust_axis);
	float side = length(eye - rear * exhaust_axis);
	float visible = smoothstep(0.10, 0.42, side / max(abs(rear), 0.001))
		* smoothstep(2.6, 4.0, side) * exhaust_lod();
	// Both ends off means the entire ramp is cold. Collapse the whole mesh
	// together so the last cloud keeps moving aft as the jet retracts.
	float peak = max(burn_level(INSTANCE_CUSTOM, TRAIL_START / SPEED),
		burn_level(INSTANCE_CUSTOM, TRAIL_END / SPEED));
	if (!f3d_thruster_smoke || peak <= 0.14 || visible <= 0.0) {
		VERTEX = MOUTH;
		opacity = 0.0;
	} else {
		VERTEX = MOUTH + AXIS * distance_aft + outward * mix(1.24, 2.6, along);
		opacity = visible * smoothstep(0.14, 0.92, burn_level(INSTANCE_CUSTOM, distance_aft / SPEED));
	}
}

void fragment() {
	vec3 across = cross(exhaust_axis, VIEW);
	float impact = dot(radial, across) / max(length(across), 0.001);
	// Advect the large billows and their torn edges down the same axis as
	// the flame. Warp only the density, keeping the nozzle alignment fixed.
	float flow = mix(TRAIL_START, TRAIL_END, along) - travel;
	vec2 p = vec2(impact * (1.28 + along), flow * 0.39);
	// Let the large curls overtake the fine filaments as they spread.
	float roll = vnoise(p * 0.71 + along * vec2(1.65, 0.95)) - 0.5;
	float cloud = fbm3(p + vec2(roll * 1.58, roll * 0.81));
	float r = abs(impact + roll * (0.26 + 0.48 * along));
	float body = 1.0 - smoothstep(0.04, 0.68 + cloud * 0.44, r);
	float density = smoothstep(0.28, 0.78, cloud + body * 0.17 - along * 0.09);
	float envelope = smoothstep(0.0, 0.18, along) * (1.0 - smoothstep(0.32, 1.0, along));
	vec3 tint = mix(vec3(0.28, 0.25, 0.42), vec3(0.17, 0.21, 0.26), smoothstep(0.03, 0.34, along));
	ALBEDO = tint * (0.48 + cloud);
	ALPHA = smoke_density * opacity * envelope * body * density * (1.0 - smoothstep(0.78, 0.98, abs(impact)));
}
