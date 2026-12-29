shader_type spatial;
// A single open nozzle shell. Look through its cross section along the
// view ray to find the hot core, so orbiting the ship never reveals cards.
render_mode unshaded, blend_add, depth_draw_never, cull_back, fog_disabled, shadows_disabled;

#include "res://shaders/thruster_common.gdshaderinc"

uniform bool activity_glow = true;

varying flat vec3 exhaust_axis;
varying flat float heat;
varying flat float phase;
varying flat float stern;
varying flat vec3 eye;
varying vec3 radial;
varying float along;

void vertex() {
	heat = smoothstep(0.14, 0.96, burn_level(INSTANCE_CUSTOM, 0.0));
	phase = f3d_anim_time.x + 5.0 * hash12(MODEL_MATRIX[3].xz + 0.71);
	vec3 delta = VERTEX - MOUTH;
	float axial = dot(delta, AXIS);
	vec3 arm = delta - AXIS * axial;
	along = max(axial, 0.0) / EXHAUST_LENGTH;
	exhaust_axis = normalize(mat3(MODELVIEW_MATRIX) * AXIS);
	radial = mat3(MODELVIEW_MATRIX) * (arm / max(length(arm), 0.0001));
	float flutter = sin(along * 37.0 - phase * 43.0 + arm.x * 3.0) +
		0.52 * sin(along * 53.0 - phase * 67.0 + arm.y * 5.0);
	// Looking up the nozzle, ripples on the far end would overlap each other
	// as bright rings. Blend to a smooth end cap using one angle per engine.
	eye = -(MODELVIEW_MATRIX * vec4(MOUTH, 1.0)).xyz;
	float rear = dot(eye, exhaust_axis);
	float off_axis = length(eye - rear * exhaust_axis);
	stern = 1.0 - smoothstep(0.075, 0.32, off_axis / max(0.001, rear));
	arm = mix(arm, arm / max(length(arm), 0.0001) * (1.59 - 1.56 * along), stern);
	arm *= mix(0.45, 1.0, heat) * (1.0 + flutter * along * 0.105 * (1.0 - stern));
	float reach = (0.12 + 0.88 * heat) * (1.0 - 0.85 * stern);
	// Keep the tip in front of a camera flying into the jet.
	if (rear > 0.0) {
		float limit = max(0.02, (rear - 0.65) / EXHAUST_LENGTH);
		reach = mix(min(reach, limit), reach, smoothstep(1.8, 2.7, off_axis));
	}
	// Anchor the roots inside the mouth. Collapse at idle before rasterization.
	VERTEX = heat <= 0.0 ? MOUTH : MOUTH + AXIS * (min(axial, 0.0) +
		max(axial, 0.0) * reach) + arm;
}

void fragment() {
	vec3 across = cross(exhaust_axis, VIEW);
	float side = length(across);
	float impact = dot(radial, across) / max(side, 0.001);
	float u = along;
	// Advect the wide eddies and thin filaments together. Keep the gas
	// centred at the lip and let the shear layer wander downstream.
	float flow = u - phase * 1.95;
	float roll = vnoise(vec2(impact * 3.2 + phase * 0.33, flow * 5.0)) - 0.5;
	float streaks = vnoise(vec2(impact * 18.0 + roll, flow * 8.0)) - 0.5;
	float shear = roll * 0.62 + streaks * 0.38;
	float r = abs(impact + roll * (0.06 + u * 0.42));
	float edge = 1.0 - smoothstep(0.32 + 0.35 * shear, 0.99, abs(impact));
	float fade = 1.0 - smoothstep(0.19 + shear * 0.32, 1.0, u);
	// A short incandescent needle pinches in near the mouth. The later
	// compression cells dissipate into a broader, cooler exhaust.
	float cells = u * (3.1 + 1.6 * u) + 0.032 * sin(phase * 7.0) + shear * 0.12;
	float waist = abs(fract(cells) - 0.5) * 2.0;
	float core = 1.0 - smoothstep(0.025, 0.14 + 0.37 * waist + shear * 0.12, r);
	float mantle = 1.0 - smoothstep(0.10, 0.52 + 0.26 * waist + shear * 0.29, r);
	float hot = exp2(-u * 6.5) * (1.0 + streaks * 0.44);
	float cooling = smoothstep(0.02, 0.48, u + shear * 0.13);
	vec3 haze = mix(vec3(0.22, 0.038, 0.13), vec3(0.026, 0.074, 0.23), cooling);
	vec3 flame = mix(vec3(1.42, 0.26, 0.025), vec3(0.15, 0.12, 0.46), cooling);
	vec3 light = haze * (0.88 + shear * 1.32) + flame * mantle * fade * (0.91 + streaks * 0.72);
	light += vec3(1.34, 1.38, 1.05) * hot * core;
	float coverage = edge * fade;
	if (stern > 0.0) {
		// Intersect the sightline with the bell plane, independent of which
		// triangle it hits. The end-on core stays centred on the throat.
		float depth = dot(eye, exhaust_axis) / max(dot(VIEW, exhaust_axis), 0.001);
		float radius = length(eye - VIEW * depth) / (1.59 * mix(0.45, 1.0, heat));
		float disc = 1.0 - smoothstep(0.24, 0.98, radius);
		vec3 glow = vec3(0.47, 0.062, 0.13) + vec3(2.3, 1.6, 1.05) * exp2(-8.0 * radius * radius);
		float total = mix(coverage, disc, stern);
		light = mix(light * coverage, glow * disc, stern) / max(0.001, total);
		coverage = total;
	}
	ALBEDO = light;
	ALPHA = coverage * heat * exhaust_lod();
}
