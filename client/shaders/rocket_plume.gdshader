shader_type spatial;
// Volumetric supersonic rocket exhaust plume (rocket_vfx.gd): inner cyan-white Mach shock-diamond
// core + outer turbulent fiery combustion mantle with soft Fresnel edges and HDR bloom.
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, fog_disabled, shadows_disabled;

#include "res://shaders/noise.gdshaderinc"
#include "res://shaders/ground_height.gdshaderinc"

uniform float throttle = 0.0;
uniform float plume_length = 16.0;
uniform float is_core = 1.0;
uniform float launch_time = 0.0;

varying vec2 v_uv;
varying vec2 v_radial;

// Compression cells stay attached to the bell. Only the exhaust flows through them.
float compression(float f) {
	float phase = 6.283185 * (4.0 * f - 0.32) + 0.20 * sin(launch_time * 7.0 + f * 4.0);
	float wave = 0.5 + 0.5 * cos(phase);
	return wave * wave * smoothstep(0.0, 0.08, f) * (1.0 - smoothstep(0.48, 0.92, f));
}

void vertex() {
	v_uv = UV;
	float t = launch_time;
	vec3 pos = VERTEX;
	if (is_core <= 1.5) {
		float y_frac = clamp(-VERTEX.y, 0.0, 1.0);
		// Supersonic acoustic flutter & shear expansion along the plume tail.
		float flutter = 0.18 * y_frac * throttle * (1.0 - 0.45 * is_core);
		float angle = atan(VERTEX.z, VERTEX.x);
		float wave = sin(y_frac * 22.0 - t * 44.0 + angle * 2.0) + 0.5 * cos(y_frac * 35.0 - t * 61.0 - angle * 3.0);
		pos.y *= plume_length;
		float radial_grow = 1.0 + wave * flutter + (1.0 - is_core) * 0.22 * pow(y_frac, 1.3);
		pos.xz *= radial_grow * (1.0 - 0.32 * is_core * compression(y_frac));
	}
	v_radial = pos.xz;
	VERTEX = ground_lift_origin(pos, MODEL_MATRIX);
}

void fragment() {
	if (throttle <= 0.005) {
		discard;
	}
	if (is_core > 1.5) {
		// Nozzle-throat combustion glow: hill-lifted with soft Fresnel spherical falloff (no hard oval).
		float ndv = abs(dot(normalize(NORMAL), normalize(VIEW)));
		float glow = pow(ndv, 2.2) * clamp(throttle, 0.0, 1.4);
		vec3 glow_col = mix(vec3(2.4, 1.25, 0.42), vec3(3.2, 2.7, 1.85), ndv);
		ALBEDO = glow_col * glow;
		ALPHA = clamp(glow, 0.0, 1.0);
	} else {
		float t = launch_time;
		float y_frac = clamp(v_uv.y, 0.0, 1.0);

		// Soft view-angle Fresnel edge falloff: eliminates hard cone silhouettes from every angle.
		float ndotv = abs(dot(normalize(NORMAL), normalize(VIEW)));
		float edge_soft = pow(ndotv, mix(1.45, 2.15, is_core));

		// Sample around the circumference without an angular wrap seam.
		vec2 flow_uv = normalize(v_radial) * 1.7 + vec2(y_frac * 2.3, y_frac * 6.0 - t * 13.0);
		float turb_a = fbm3(flow_uv);
		float turb_b = vnoise(flow_uv * 2.4 + vec2(3.7, -t * 24.0));
		float turb = turb_a * 0.65 + turb_b * 0.35;

		// Ignition sputtering below ~35% throttle, locking into steady supersonic roar above.
		float sputter = mix(0.45 + 0.55 * smoothstep(0.25, 0.8, vnoise(vec2(t * 21.0, y_frac * 3.0))), 1.0,
			smoothstep(0.15, 0.65, throttle));

		// Lengthwise taper & turbulent flame breakup near the tail.
		float tail_cut = 1.0 - smoothstep(mix(0.45, 0.62, is_core) - 0.18 * (1.0 - turb), 1.0, y_frac);
		float density = edge_soft * tail_cut * sputter * throttle;

		vec3 col;
		if (is_core > 0.5) {
			float diamond = compression(y_frac);
			vec3 throat = vec3(2.9, 3.0, 3.5);
			vec3 mid = vec3(3.0, 2.25, 1.05);
			vec3 tip = vec3(2.1, 0.65, 0.12);
			col = mix(throat, mid, smoothstep(0.0, 0.35, y_frac));
			col = mix(col, tip, smoothstep(0.35, 0.95, y_frac));
			col += vec3(1.6, 1.5, 1.8) * diamond;
			density *= (0.78 + 0.45 * diamond + 0.25 * turb);
		} else {
			// Outer roaring combustion mantle.
			vec3 hot = vec3(2.3, 1.35, 0.36);
			vec3 warm = vec3(1.75, 0.55, 0.08);
			vec3 tail = vec3(1.05, 0.18, 0.02);
			col = mix(hot, warm, smoothstep(0.05, 0.45, y_frac));
			col = mix(col, tail, smoothstep(0.45, 0.95, y_frac));
			density *= (0.45 + 0.85 * turb) * 0.72;
		}

		ALBEDO = col * clamp(density, 0.0, 1.5);
		ALPHA = clamp(density, 0.0, 1.0);
	}
}
