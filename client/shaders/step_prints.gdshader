shader_type spatial;
// Boot prints of the character (scripts/fx/step_marks.gd), one MultiMesh ring: a sole pressed into the
// ground, or the water or dirt a sole leaves on a hard floor. They only darken and lighten the ground already
// drawn (blend_mul, as contact_shade.gdshader), so they take its colour, texture and light, day or night.
// Laid on the hills like vehicle_tracks.gdshader.
// MODEL_MATRIX's origin y: when it was made (a full float everywhere). INSTANCE_CUSTOM: y its life (s), z the kind
// (1 pressed, 2 water, 3 dirt; negative the left foot), w how wet. COLOR: r its strength (over 1 on rough ground), g how many times the sole's size.
render_mode skip_vertex_transform, unshaded, blend_mul, depth_draw_never, cull_disabled, shadows_disabled, fog_disabled;

#include "res://shaders/ground_height.gdshaderinc"
#include "res://shaders/noise.gdshaderinc"

// Towards the sun (sky.gd).
global uniform vec3 f3d_exp_sun_dir;

uniform float now = 0.0;

const float CLOCK_WRAP = 10000.0;
// The card, a little larger than the 0.17 x 0.34 tile sole for its rim.
const vec2 CARD = vec2(0.26, 0.44);

varying vec2 v_p;  // on the sole, tiles: x to the outer side, y to the toe
varying vec3 v_along;  // world directions of v_p's axes
varying vec3 v_across;
varying flat vec4 v_look;  // how much is left, 0 pressed or 1 water or 2 dirt, how wet, strength
varying flat vec2 v_seed;
varying flat float v_bold;  // 1: a print larger than the sole, with a soft shade round it (busy ground hides a plain one)

void vertex() {
	vec4 c = INSTANCE_CUSTOM;
	float age = mod(now - MODEL_MATRIX[3].y + CLOCK_WRAP, CLOCK_WRAP);
	age = age > CLOCK_WRAP * 0.5 ? 0.0 : age;
	if (c.y <= 0.001 || age >= c.y) {
		VERTEX = vec3(0.0);
		POSITION = vec4(2.0, 2.0, 2.0, 1.0);
	} else {
		float outer = c.z >= 0.0 ? 1.0 : -1.0;
		float left_on = abs(c.z) - 1.0;
		vec2 at = VERTEX.xy * CARD * COLOR.g;
		vec3 origin = MODEL_MATRIX[3].xyz;
		vec3 world = origin + mat3(MODEL_MATRIX) * vec3(at.x, 0.0, -at.y);
		v_p = vec2(at.x * outer, at.y) / COLOR.g;
		v_across = mat3(MODEL_MATRIX) * vec3(outer, 0.0, 0.0);
		v_along = mat3(MODEL_MATRIX) * vec3(0.0, 0.0, -1.0);
		// Factorio's: whole until its last 125 of 600 ticks. Water dries away all along, a large print slower.
		float t = age / c.y;
		v_bold = step(1.01, COLOR.g);
		v_look = vec4(left_on > 0.5 && left_on < 1.5 ? 1.0 - (v_bold > 0.5 ? t * t : t) : 1.0 - smoothstep(0.79, 1.0, t), left_on, c.w, COLOR.r);
		v_seed = origin.xz;
		world.y = ground_h(world.xz) + 0.024;
		vec3 to_cam = INV_VIEW_MATRIX[3].xyz - world;
		world += to_cam / max(length(to_cam), 0.001) * 0.02;
		VERTEX = (VIEW_MATRIX * vec4(world, 1.0)).xyz;
		POSITION = PROJECTION_MATRIX * vec4(VERTEX, 1.0);
	}
}

float ellipse(vec2 p, vec2 at, vec2 r) {
	return (length((p - at) / r) - 1.0) * min(r.x, r.y);
}

float join(float a, float b, float k) {
	float h = clamp(0.5 + 0.5 * (b - a) / k, 0.0, 1.0);
	return mix(b, a, h) - k * h * (1.0 - h);
}

// Distance to the sole's edge (tiles, inside below 0): heel, waist, ball, the toe leaning inward.
float sole(vec2 p) {
	float heel = ellipse(p, vec2(-0.004, -0.112), vec2(0.056, 0.058));
	float waist = ellipse(p, vec2(0.006, -0.03), vec2(0.054, 0.090));
	float ball = ellipse(p, vec2(0.004, 0.058), vec2(0.081, 0.078));
	float toe = ellipse(p, vec2(-0.010, 0.108), vec2(0.062, 0.062));
	return join(join(heel, waist, 0.03), join(ball, toe, 0.03), 0.03);
}

// The ground's height round the print: down inside with the tread's bars left standing, a low rim outside.
float relief(vec2 p, float d) {
	float inside = 1.0 - smoothstep(-0.010, 0.004, d);
	float rim = (1.0 - smoothstep(0.008, 0.034, d)) * smoothstep(-0.006, 0.006, d);
	float bars = smoothstep(-0.25, 0.35, sin(p.y * 178.0 + abs(p.x) * 26.0));
	float waist = 1.0 - smoothstep(0.012, 0.030, abs(p.y + 0.038));  // the arch barely touches
	float tread = bars * (1.0 - waist) * (1.0 - smoothstep(-0.020, -0.008, d));
	return rim * 0.55 - inside * (1.0 - 0.45 * waist) * (0.72 + 0.28 * (1.0 - tread));
}

void fragment() {
	if (v_look.x <= 0.001) {
		discard;
	}
	float grain = vnoise((v_p + v_seed) * 95.0) - 0.5;
	vec2 p = v_p + vec2(grain, vnoise((v_p.yx - v_seed) * 80.0) - 0.5) * 0.010;
	float d = sole(p);
	float wet = v_look.z;
	// Far off, where a pixel covers the tread, the detail goes and the shape stays.
	float near = 1.0 - smoothstep(0.006, 0.022, fwidth(v_p.y));
	float light = 1.0;
	vec3 stain = vec3(1.0);
	if (v_look.y > 1.5) {
		// Dry dirt off the sole: brown, broken up, the tread's bars in it.
		float patchy = vnoise((v_p + v_seed) * 30.0);
		float bars = mix(1.0, smoothstep(-0.7, 0.1, sin(p.y * 178.0 + abs(p.x) * 26.0)), near * 0.5);
		light = 1.0 - (1.0 - smoothstep(-0.010, 0.004, d)) * mix(0.65, 1.0, bars) * mix(0.70, 0.95, patchy) * v_look.x * v_look.w;
		light *= 1.0 - 0.38 * (1.0 - smoothstep(-0.005, 0.045, d)) * v_look.x;
		stain = vec3(0.90, 1.0, 1.10);
	} else if (v_look.y > 0.5) {
		// Dries from the edge in, in patches.
		float patchy = vnoise((v_p + v_seed) * 38.0);
		float left = v_look.x * v_look.w;
		float film = 1.0 - smoothstep(-0.010, 0.004, d + (1.0 - left) * 0.045 * patchy);
		float bars = mix(1.0, smoothstep(-0.7, 0.1, sin(p.y * 178.0 + abs(p.x) * 26.0)), near * 0.55);
		light = max(1.0 - film * bars * mix(0.60, 0.78, v_bold) * smoothstep(0.0, 0.35, left), 0.0);
	} else {
		float h = relief(p, d);
		const float APART = 0.004;
		vec2 slope = vec2(relief(p + vec2(APART, 0.0), sole(p + vec2(APART, 0.0))) - h,
			relief(p + vec2(0.0, APART), sole(p + vec2(0.0, APART))) - h) / APART;
		// 0.012 tile deep, its sides turned to the sun lighter and away from it darker; wet, more so.
		vec3 sun = normalize(f3d_exp_sun_dir);
		vec3 tilt = -(v_across * slope.x + v_along * slope.y) * 0.012;
		float lit = dot(tilt, vec3(sun.x, 0.0, sun.z)) / max(sun.y, 0.4) * smoothstep(0.0, 0.15, sun.y);
		light = 1.0 - max(-h, 0.0) * mix(0.46, 0.58, wet) + max(h, 0.0) * mix(0.10, 0.02, wet);
		light += clamp(lit * mix(0.30, 0.42, wet), -0.30, 0.38) * mix(0.35, 1.0, near);
		light = mix(1.0, light * (1.0 + 0.16 * grain * step(h, 0.0)), v_look.x * v_look.w);
	}
	if (v_look.y < 1.5) {
		light *= 1.0 - 0.34 * v_bold * (1.0 - smoothstep(-0.005, 0.045, d)) * v_look.x;
	}
	light = max(light, v_bold * (0.22 + 0.78 * light));  // the ground still shows in a large print: not black under cloud
	ALBEDO = max(vec3(1.0) - (1.0 - light) * stain, vec3(0.0));
}
