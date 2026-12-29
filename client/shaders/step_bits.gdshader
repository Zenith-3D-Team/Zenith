shader_type spatial;
// What the character's steps throw up (scripts/fx/step_marks.gd), one MultiMesh ring flown here: grit,
// dust, leaf flecks, water drops, and the flat ring of a foot in a puddle.
// INSTANCE_CUSTOM: y its life (s), z its size (tiles), w the kind (step_marks.gd).
// MODEL_MATRIX isn't a turn: column 0 is the velocity (tiles a second), column 1's x when it was
// made (a full float everywhere; custom data is a half float in Compatibility), column 2's y a random 0 to 1.
render_mode skip_vertex_transform, cull_disabled, depth_draw_never, blend_mix;

#include "res://shaders/noise.gdshaderinc"
#include "res://shaders/lamp_light.gdshaderinc"

uniform float now = 0.0;

const float CLOCK_WRAP = 10000.0;
const float GRAVITY = 9.0;

varying vec2 v_q;  // -1 to 1 across the card
varying flat vec4 v_color;
varying flat vec3 v_look;  // kind, how far through its life, random

void vertex() {
	vec4 c = INSTANCE_CUSTOM;
	float age = mod(now - MODEL_MATRIX[1].x + CLOCK_WRAP, CLOCK_WRAP);
	age = age > CLOCK_WRAP * 0.5 ? 0.0 : age;
	if (c.y <= 0.001 || age >= c.y) {
		VERTEX = vec3(0.0);
		POSITION = vec4(2.0, 2.0, 2.0, 1.0);
	} else {
		float t = age / c.y;
		float seed = MODEL_MATRIX[2].y;
		vec3 vel = MODEL_MATRIX[0].xyz;
		vec3 at = MODEL_MATRIX[3].xyz;
		vec3 cam_x = INV_VIEW_MATRIX[0].xyz;
		vec3 cam_y = INV_VIEW_MATRIX[1].xyz;
		vec3 cam_z = INV_VIEW_MATRIX[2].xyz;
		vec3 across = cam_x;
		vec3 along = cam_y;
		vec2 half_size = vec2(c.z * 0.5);
		vec3 n = normalize(cam_z * 0.5 + vec3(0.0, 0.8, 0.0));
		float fade = 1.0;
		if (c.w > 3.5) {  // the ring, flat on the water
			across = vec3(1.0, 0.0, 0.0);
			along = vec3(0.0, 0.0, -1.0);
			half_size *= mix(0.25, 1.0, sqrt(t));
			fade = (1.0 - t) * (1.0 - t);
			n = vec3(0.0, 1.0, 0.0);
		} else if (c.w > 0.5 && c.w < 1.5) {  // dust: slows, hangs and spreads
			at += vel * (1.0 - exp(-4.0 * age)) / 4.0;
			half_size *= 0.55 + 1.1 * sqrt(t);
			float a = seed * TAU + (seed - 0.5) * t;
			across = cam_x * cos(a) + cam_y * sin(a);
			along = cam_y * cos(a) - cam_x * sin(a);
			fade = smoothstep(0.0, 0.12, t) * (1.0 - t) * (1.0 - t);
			at += cam_z * half_size.y;  // in front of the ground, which would cut the card off in a line
		} else {
			float g = c.w > 1.5 && c.w < 2.5 ? GRAVITY * 0.55 : GRAVITY;  // leaves flutter
			float landed = 2.0 * vel.y / g;
			float fly = min(age, landed);
			at += vec3(vel.x * fly, vel.y * fly - 0.5 * g * fly * fly, vel.z * fly);
			if (c.w > 2.5) {  // drops: drawn out along their flight, gone where they land
				vec3 v = vec3(vel.x, vel.y - g * fly, vel.z);
				along = normalize(v - cam_z * dot(v, cam_z) + cam_y * 0.001);
				across = normalize(cross(along, cam_z));
				half_size *= vec2(0.75, 0.9 + 0.55 * length(v));
				fade = age < landed ? 1.0 : 0.0;
			} else {
				float a = seed * TAU + fly * (seed - 0.5) * 24.0;
				across = cam_x * cos(a) + cam_y * sin(a);
				along = cam_y * cos(a) - cam_x * sin(a);
				if (c.w > 1.5) {
					half_size *= vec2(0.38, 1.0) * vec2(0.35 + 0.65 * abs(cos(fly * 11.0 + seed * 9.0)), 1.0);
				}
				fade = 1.0 - smoothstep(0.75, 1.0, t);
			}
		}
		// Never thinner than about a pixel, but fainter instead: no sparkle from far off. (abs: Godot's
		// projection is flipped in y on Vulkan and D3D12.)
		if (c.w < 0.5 || (c.w > 1.5 && c.w < 3.5)) {
			float dist = max(-(VIEW_MATRIX * vec4(at, 1.0)).z, 0.01);
			float px = (PROJECTION_MATRIX[3][3] > 0.5 ? 1.0 : dist) / (abs(PROJECTION_MATRIX[1][1]) * VIEWPORT_SIZE.y);
			vec2 grown = max(half_size, vec2(px));
			fade *= clamp(half_size.x * half_size.y / (grown.x * grown.y), 0.0, 1.0);
			half_size = grown;
		}
		vec3 world = at + across * VERTEX.x * 2.0 * half_size.x + along * VERTEX.y * 2.0 * half_size.y;
		v_q = VERTEX.xy * 2.0;
		v_color = vec4(COLOR.rgb, COLOR.a * fade);
		v_look = vec3(c.w, t, seed);
		NORMAL = (VIEW_MATRIX * vec4(n, 0.0)).xyz;
		VERTEX = (VIEW_MATRIX * vec4(world, 1.0)).xyz;
		POSITION = PROJECTION_MATRIX * vec4(VERTEX, 1.0);
	}
}

void fragment() {
	float r = length(v_q);
	float a = v_color.a;
	ALBEDO = v_color.rgb;
	ROUGHNESS = 0.95;
	SPECULAR = 0.1;
	if (v_look.x > 3.5) {
		float soft = 0.05 + 0.10 * v_look.y;
		a *= (1.0 - smoothstep(0.0, soft, abs(r - 0.84))) + 0.35 * (1.0 - smoothstep(0.0, soft, abs(r - 0.52)));
		ROUGHNESS = 0.3;
		SPECULAR = 0.35;
	} else if (v_look.x > 2.5) {
		a *= 1.0 - smoothstep(0.45, 1.0, r);
		ROUGHNESS = 0.3;
		SPECULAR = 0.4;
	} else if (v_look.x > 1.5) {
		a *= 1.0 - smoothstep(0.7, 1.0, abs(v_q.x) + v_q.y * v_q.y);
	} else if (v_look.x > 0.5) {
		float n = vnoise(v_q * 2.2 + v_look.z * 37.0);
		a *= 1.0 - smoothstep(0.0, 1.0, r + (n - 0.5) * 0.7);
	} else {
		float edge = 0.78 + 0.2 * sin(atan(v_q.y, v_q.x) * 3.0 + v_look.z * 19.0);
		a *= 1.0 - smoothstep(edge - 0.2, edge, r);
		ALBEDO *= 0.8 + 0.35 * v_q.y;
	}
	if (a < 0.004) {
		discard;
	}
	ALPHA = a;
	EMISSION += LAMP_DAY_EMISSION;
}
