shader_type spatial;
render_mode unshaded, cull_disabled, depth_draw_never, blend_premul_alpha, fog_disabled, shadows_disabled;

// The standing effects of oil fields, geysers, chimneys and lava fires (Factorio's stateless_visualisation), drawn from
// the player's own pictures: one MultiMesh for each layer of an effect (standing_fx.gd), nothing worked out on the CPU.
// Instance: the transform's origin is where the thing stands (y the height over the ground); its columns are the card's
// offset (x east, y up, z south, tiles), its speed (tiles a second), and scale, time offset (s), a number of its own.

#include "res://shaders/ground_height.gdshaderinc"
#include "res://shaders/lamp_light.gdshaderinc"
#include "res://shaders/smoke_light.gdshaderinc"
#include "res://shaders/smoke_over.gdshaderinc"

uniform sampler2D atlas : filter_linear_mipmap, repeat_disable;  // as stored: smoke_over wants screen colours
uniform vec4 cell = vec4(0.0, 0.0, 1.0, 1.0);  // the first frame's corner and a frame's size, parts of the picture
uniform float line = 1.0;  // frames a line
uniform float frames = 1.0;
uniform float fps = 15.0;
uniform vec2 size = vec2(1.0);  // tiles
uniform vec2 shift = vec2(0.0);  // tiles, y down the screen
uniform vec4 tint = vec4(1.0);  // premultiplied, as Factorio's
uniform float glow = 0.0;  // 1: shines by night
uniform float lies = 0.0;  // 1: flat on the ground
uniform float period = 0.0;  // s; 0: stands all the time
uniform float probability = 1.0;
uniform vec3 growing = vec3(1.0, 1.0, 1.0);  // scale at the beginning, at the end, the share of the period it takes
uniform vec2 fades = vec2(0.0);  // shares of the period
uniform vec3 slowing = vec3(1.0);  // what a tick leaves of the speed: east, up, south
uniform float wind = 0.0;  // tiles a second
uniform vec3 wind_dir = vec3(0.92, 0.0, 0.39);
global uniform float f3d_standing_now;  // s
uniform float reach = 100.0;  // tiles from the camera's focus to where they are gone
global uniform vec3 f3d_standing_focus;
uniform vec3 scene_light = vec3(1.0);  // scene_light.gd

varying float v_a;
varying vec3 v_light;
varying vec2 v_uv;

float s_hash(vec2 p) {
	vec3 p3 = fract(vec3(p.xyx) * 0.1031);
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.x + p3.y) * p3.z);
}

float way(float k, float age) {
	return k < 0.99999 ? (1.0 - pow(max(k, 0.0), age * 60.0)) / (60.0 * (1.0 - k)) : age;
}

void vertex() {
	vec3 at = MODEL_MATRIX[3].xyz;
	vec3 off = MODEL_MATRIX[0].xyz;
	vec3 vel = MODEL_MATRIX[1].xyz;
	float scale = MODEL_MATRIX[2].x;
	float own = MODEL_MATRIX[2].z;
	float time = f3d_standing_now + MODEL_MATRIX[2].y;
	float age = 0.0;
	v_a = 1.0;
	if (period > 0.0) {
		float turn = floor(time / period);
		age = time - turn * period;
		float p = age / period;
		if (probability < 1.0 && s_hash(vec2(own * 613.0, mod(turn, 1021.0))) >= probability) {
			v_a = 0.0;
		}
		scale *= mix(growing.x, growing.y, growing.z > 0.001 ? min(p / growing.z, 1.0) : 1.0);
		v_a *= fades.x > 0.001 ? min(p / fades.x, 1.0) : 1.0;
		v_a *= fades.y > 0.001 ? min((1.0 - p) / fades.y, 1.0) : 1.0;
	}
	float ground = ground_h(at.xz);
	at.y += ground;
	at += off + vec3(vel.x * way(slowing.x, age), vel.y * way(slowing.y, age), vel.z * way(slowing.z, age)) + wind_dir * (wind * age);
	v_a *= 1.0 - smoothstep(reach * 0.82, reach, length(at.xz - f3d_standing_focus.xz));
	if (v_a <= 0.002) {
		POSITION = vec4(0.0, 0.0, 2.0, 1.0);
		v_uv = vec2(0.0);
		v_light = vec3(0.0);
	} else {
		float frame = floor(mod((period > 0.0 ? age : time) * fps + own * frames, frames));
		v_uv = cell.xy + (vec2(mod(frame, line), floor(frame / line)) + UV) * cell.zw;
		// A standing card faces the camera, but leans up out of the ground seen from straight above.
		vec3 right = lies > 0.5 ? vec3(1.0, 0.0, 0.0) : normalize(INV_VIEW_MATRIX[0].xyz);
		vec3 up = lies > 0.5 ? vec3(0.0, 0.0, -1.0) : normalize(INV_VIEW_MATRIX[1].xyz + vec3(0.0, 0.6, 0.0));
		vec3 p = at + (right * (VERTEX.x * size.x + shift.x) + up * (VERTEX.y * size.y - shift.y)) * scale;
		vec4 view = VIEW_MATRIX * vec4(p, 1.0);
		vec4 clip = PROJECTION_MATRIX * view;
		if (lies < 0.5) {
			// The ground doesn't cut its foot: only the depth comes nearer.
			view.z = min(view.z + 0.6 * scale, view.z * 0.1);
			vec4 nearer = PROJECTION_MATRIX * view;
			clip.z = nearer.z / nearer.w * clip.w;
		}
		POSITION = clip;
		v_light = vec3(1.0);
		if (glow < 0.5) {
			v_light = smoke_light(scene_light, vec3(at.x, max(at.y - ground, 0.0), at.z));
		}
	}
}

void fragment() {
	vec4 t = texture(atlas, v_uv);
	float a = t.a * tint.a * v_a;
	if (a <= 0.002) {
		discard;
	}
	vec4 over = smoke_over(t.rgb * tint.rgb / max(tint.a, 0.01), a);
	ALBEDO = over.rgb * v_light;
	ALPHA = over.a;
}
