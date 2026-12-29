shader_type spatial;
// Additive camera-facing glow beacons for rail signals and chain signals (`signal_lights.gd`).
// Drawn in the transparent pass after screen-space grading so signals glow cleanly at any
// distance without sharpening ringing boxes or night blue-hour washout.
// A light's alpha says how it blinks (signal_lights.gd LAMPS): 1 always lit, 2 lit in the first half of the
// period and 3 in the second, on the clock machines' animations run on (anim.gd, an even clock of whole periods);
// 4 a machine's status lamp: always lit, with a solid lens that covers what is behind it, as the model's own lamp
// there may shine in a colour of its own while the machine works.
// A native library older than the blinking writes 1 for all: a train stop's lamps then glow steadily, in their colours.
render_mode unshaded, blend_premul_alpha, depth_draw_never, cull_disabled, fog_disabled;

global uniform vec2 f3d_anim_time;
uniform float forward_bias = 0.28;
uniform float half_period = 0.3333333; // TrainStopPrototype animation_ticks_per_frame: 20 ticks

varying vec4 glow_color;

void vertex() {
	glow_color = COLOR;
	float half_now = mod(floor(f3d_anim_time.x / half_period), 2.0);
	float lit = COLOR.a < 1.5 || COLOR.a > 3.5 ? 1.0 : 1.0 - abs(COLOR.a - 2.0 - half_now);
	vec4 at = MODEL_MATRIX[3];
	vec3 to_cam = INV_VIEW_MATRIX[3].xyz - at.xyz;
	float dist = length(to_cam);
	if (dist > 1e-4) {
		at.xyz += (to_cam / dist) * min(forward_bias, dist * 0.25);
	}
	vec2 size = vec2(length(MODEL_MATRIX[0].xyz), length(MODEL_MATRIX[1].xyz));
	float dist_scale = mix(1.0, 2.0, smoothstep(64.0, 320.0, dist));
	VERTEX = vec3(VERTEX.xy * size * dist_scale * step(0.5, lit), 0.0);
	MODELVIEW_MATRIX = VIEW_MATRIX * mat4(INV_VIEW_MATRIX[0], INV_VIEW_MATRIX[1], INV_VIEW_MATRIX[2], at);
}

void fragment() {
	vec2 p = UV * 2.0 - 1.0;
	float r2 = dot(p, p);
	if (r2 >= 1.0) {
		discard;
	}
	float core = exp(-r2 * 14.0);
	float halo = exp(-r2 * 4.5) * 0.16;
	float edge = 1.0 - r2;
	float glow = (core + halo) * edge * edge;
	float lens = glow_color.a > 3.5 ? 1.0 - smoothstep(0.35, 0.5, r2) : 0.0;
	ALBEDO = glow_color.rgb * max(glow * min(glow, 1.0), lens);
	ALPHA = lens;  // (0: only added to what is behind)
}
