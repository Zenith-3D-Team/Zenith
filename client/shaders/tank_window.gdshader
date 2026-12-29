shader_type spatial;
// The window in a storage tank's side (fluids_power.gd, --tank-window=on): a frame and recessed glass bent round
// the tank's wall, the fluid's level behind it. An instance's transform carries sizes, not a scale to draw by:
// x and y the glass's half width and height, z the wall's radius; its origin is on the wall's axis, at the
// window's middle. COLOR: the fluid, linear, and the frame's shade. INSTANCE_CUSTOM: the level gliding from r to g
// (below 0: never read) since b on the shader's clock, a: 1 its odd epochs' clock, 2 a gas (added up).
// The mesh is environment_native.cpp's fp_build_tank_window_mesh.
render_mode blend_mix, depth_draw_opaque, cull_back, diffuse_burley, specular_schlick_ggx;

#include "res://shaders/ground_height.gdshaderinc"
#include "res://shaders/lamp_light.gdshaderinc"
#include "res://shaders/pbr_env.gdshaderinc"

global uniform vec2 f3d_anim_time;
global uniform float f3d_look_model_fill;

uniform float frame = 0.1;  // the frame's width, tiles
uniform float glide = 1.1;  // seconds a level takes to its next reading

// Glass lower than this on the screen (pixels) isn't drawn.
const float MIN_PIXELS = 3.0;
// How far behind the glass the tank's inside is drawn, tiles: enough to look hollow, too little to misread the level.
const float INSIDE = 0.05;
const float RIVET = 0.022;
// The FUE5 tank's own wall colour (the middle of its texture there), linear.
const vec3 FRAME_COLOR = vec3(0.168, 0.130, 0.093);

varying vec2 at;  // tiles from the glass's middle, along the wall and up
varying flat vec2 half_size;
varying float part;  // 0 glass, 1 the frame's front, 2 its sides
varying vec3 out_dir;  // world space, as the next two
varying vec3 right_dir;
varying vec3 face_dir;
varying vec3 world_at;
varying flat vec4 paint;
varying flat float level;
varying flat float gas;

void vertex() {
	half_size = vec2(length(MODEL_MATRIX[0].xyz), length(MODEL_MATRIX[1].xyz));
	float radius = length(MODEL_MATRIX[2].xyz);
	at = VERTEX.xy * half_size + UV;
	part = UV2.x;
	float turn = at.x / radius;
	out_dir = vec3(sin(turn), 0.0, cos(turn));
	right_dir = vec3(out_dir.z, 0.0, -out_dir.x);
	face_dir = right_dir * NORMAL.x + vec3(0.0, NORMAL.y, 0.0) + out_dir * NORMAL.z;

	paint = COLOR;
	gas = step(1.5, INSTANCE_CUSTOM.a);
	float now = INSTANCE_CUSTOM.a - 2.0 * gas > 0.5 ? f3d_anim_time.y : f3d_anim_time.x;
	float age = now - INSTANCE_CUSTOM.b;
	level = mix(INSTANCE_CUSTOM.r, INSTANCE_CUSTOM.g, age < 0.0 ? 1.0 : clamp(age / max(glide, 0.001), 0.0, 1.0));

	vec3 middle = (VIEW_MATRIX * (MODEL_MATRIX * vec4(0.0, 0.0, 1.0, 1.0))).xyz;
	float away = PROJECTION_MATRIX[3][3] > 0.5 ? 1.0 : max(-middle.z, 0.01);
	if (half_size.y * abs(PROJECTION_MATRIX[1][1]) * VIEWPORT_SIZE.y < MIN_PIXELS * away) {
		VERTEX = vec3(0.0);
	} else {
		float from_axis = radius + VERTEX.z;
		VERTEX = vec3(out_dir.x * from_axis / half_size.x, at.y / half_size.y, out_dir.z * from_axis / radius);
		VERTEX = ground_lift(VERTEX, MODEL_MATRIX);
	}
	world_at = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

// What is seen through the glass at `p` (as `at`, half the glass's size `half_glass`, a pixel `px` tiles), the look
// moving `slide` tiles along the wall for each tile into the tank.
vec3 tank_inside(vec2 p, vec2 half_glass, float px, vec2 slide, vec3 base, float full, bool is_gas) {
	// Where that look meets the tank's inside.
	vec2 back = p - slide * INSIDE;
	float up = clamp(p.y / half_glass.y * 0.5 + 0.5, 0.0, 1.0);
	vec3 col = mix(vec3(0.085, 0.085, 0.055), vec3(0.042, 0.048, 0.034), smoothstep(0.0, 0.7, up));
	float t = f3d_anim_time.x;
	if (full < 0.0) {
		col = vec3(0.012, 0.013, 0.012);  // never read: dark glass, not an empty tank
	} else if (is_gas) {
		float a = sin(p.x * 21.0 + sin(p.y * 13.0 - t * 1.7) * 1.4) * sin(p.y * 17.0 - t * 2.6 + p.x * 6.0);
		float b = sin(p.x * 33.0 - t * 0.9 + p.y * 9.0) * sin(p.y * 27.0 - t * 3.7);
		float cloud = clamp(0.62 + 0.28 * a + 0.16 * b, 0.0, 1.0);
		col = mix(col, min(base * 1.5 + vec3(0.2), vec3(0.6)), cloud * clamp(full * 8.0, 0.0, 1.0) * mix(0.45, 0.85, full));
	} else if (full > 0.0) {
		float top = mix(-half_glass.y, half_glass.y, clamp(full, 0.03, 1.0));
		vec3 fluid = max(base, vec3(0.008, 0.008, 0.010));
		vec3 bright = fluid * 1.5 + vec3(0.06);
		float w1 = sin(p.x * 19.0 - t * 1.3 + sin(p.y * 31.0) * 0.8);
		float w2 = sin(p.y * 47.0 + sin(p.x * 11.0 - t * 0.7) * 1.3);
		vec3 body = mix(fluid, bright, 0.4 * smoothstep(0.15, 0.95, 0.5 + 0.3 * w1 + 0.3 * w2));
		float under = 1.0 - smoothstep(top - px, top + px, p.y);
		// Looked at from above, the fluid's surface shows as a thin lighter strip behind the glass.
		float surface = 1.0 - smoothstep(top - px, top + px, back.y);
		col = mix(col, mix(fluid, bright, 0.7), surface);
		col = mix(col, body, under);
	}
	// The glass sits deep in the frame: dark towards its edges and where the look ends on the opening's side.
	float edge = min(half_glass.x - abs(p.x), half_glass.y - abs(p.y));
	vec2 past = abs(back) - half_glass;
	float side = smoothstep(0.0, 0.015, max(past.x, past.y));
	return col * mix(0.4, 1.0, smoothstep(0.0, 0.05, edge)) * mix(1.0, 0.55, side);
}

void fragment() {
	vec3 normal = normalize(face_dir);
	if (part < 0.5) {
		vec3 to_eye = normalize((INV_VIEW_MATRIX * vec4(VIEW, 0.0)).xyz);
		vec2 slide = vec2(dot(to_eye, right_dir), to_eye.y) / max(dot(to_eye, out_dir), 0.3);
		ALBEDO = tank_inside(at, half_size, max(fwidth(at.y), 0.0005), slide, paint.rgb, level, gas > 0.5);
		ROUGHNESS = 0.2;
		METALLIC = 0.0;
		SPECULAR = 0.4;
	} else {
		float grime = 0.9 + 0.1 * sin(at.x * 41.0 + world_at.x) * sin(at.y * 29.0 + world_at.z);
		vec3 col = FRAME_COLOR * paint.a * grime;
		if (part < 1.5) {
			// Rivets: one in each corner, one between them above and below, two on each side.
			vec2 line = half_size + vec2(frame * 0.5);
			vec2 spot = vec2(round(at.x / line.x), round((at.y / line.y + 1.0) * 1.5) / 1.5 - 1.0);
			if (abs(spot.x) > 0.5 || abs(spot.y) > 0.9) {
				vec2 off = at - spot * line;
				float px = max(fwidth(at.y), 0.0005);
				float rivet = 1.0 - smoothstep(RIVET - px, RIVET + px, length(off));
				normal = normalize(normal + (right_dir * off.x + vec3(0.0, off.y, 0.0)) * (0.8 / RIVET) * rivet);
				col *= 1.0 + 0.5 * rivet;
			}
		} else {
			col *= 0.7;
		}
		ALBEDO = col;
		ROUGHNESS = 0.5;
		METALLIC = 0.4;
		SPECULAR = 0.5;
	}
	NORMAL = normalize((VIEW_MATRIX * vec4(normal, 0.0)).xyz);
	// Lit as the tank's own material is (factorio_material.gdshaderinc, a "pbr" pack): dark at night but for lamps.
	EMISSION = ALBEDO * f3d_look_model_fill * pbr_fill_share() * (0.35 + 0.65 * max(dot(NORMAL, VIEW), 0.0));
	EMISSION += f3d_lamp_tint.w > 0.5 ? LAMP_DAY_EMISSION : lamp_light_emission(ALBEDO, world_at.xz, world_at.y, normal.y);
}
