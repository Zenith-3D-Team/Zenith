shader_type spatial;
render_mode unshaded, blend_add, depth_draw_never, cull_back, fog_disabled, world_vertex_coords;
// Disco Science's storm over a working lab (disco_storm.gd): the mod's sheet, added on, in the colour its pattern
// gives the lab's place. The patterns are the mod's (core/labColoring.lua, utils/colorMath.lua), worked out here so
// that nothing is updated per lab. The sheet is a dome painted for Factorio's slanted view, so it can't be drawn flat
// (it stood beside the 3D dome): it is wrapped on a dome of the lab's size, as strong as the way the eye looks through
// that dome is long, so nothing shows outside of it from anywhere. Per instance: the basis the dome's size, the origin
// the lab's place, INSTANCE_CUSTOM.x the frame it starts at, .y the lab's scale.

uniform sampler2D atlas : source_color, filter_linear_mipmap, repeat_disable;
uniform vec2 grid = vec2(11.0, 3.0);
uniform float frames = 33.0;
uniform vec3 colors[16];  // sRGB, the research's packs in order
uniform int count = 1;
uniform int pattern = 0;
uniform float tick = 0.0;  // what the colours go by
uniform float game_tick = 0.0;  // what the sheet goes by
uniform vec2 centre = vec2(0.0);  // the player
uniform bool sweep = true;  // the mod's "high quality": patterns over the ground

// What FSR 2.2 reads as its "reactive" mask is this alpha, as in glow_layer.gdshader: next to nothing, the light as
// much stronger (blend_add multiplies the two again), so the labs stay smoothed and don't shimmer.
const float FAINT = 0.0625;
// The mesh against the lab's dome (disco_storm.gd's): over it all round, though it has few corners.
const float OVER = 1.06;
// The painted dome in a frame of the sheet: 216x194 px, its middle at (108, 107), 95 px round, seen from 45 degrees.
const vec2 FRAME = vec2(216.0, 194.0);
const vec2 MIDDLE = vec2(108.0, 107.0);
const float ROUND = 95.0;
const float SLANT = 67.0;
// The mipmap read: the painted dome's struts (12 to 16 px wide) are gone, as the lab in front has its own.
const float SOFT = 4.0;

varying flat vec2 frame_at;
varying flat vec3 tint;
varying flat vec3 radii;
varying vec3 at_dome;  // from the lab's place
varying vec3 look;
#include "res://shaders/ground_height.gdshaderinc"

vec3 lab_color(vec2 at) {
	int n = max(count, 1);
	float t = tick / 40.0;
	float hardness = 1.5;
	if (sweep) {
		vec2 d = at - centre;
		if (pattern == 0) {
			t = length(d) / 8.0 + tick / 40.0;
		} else {
			hardness = 2.0;
			if (pattern == 1) {
				t = (atan(d.y, d.x) / PI * 0.5 + 0.5) * float(n) + tick / 30.0;
			} else if (pattern == 2) {
				t = abs(d.x) / 10.0 + tick / 30.0;
			} else if (pattern == 3) {
				t = abs(d.y) / 10.0 + tick / 30.0;
			} else if (pattern == 4) {
				t = abs(d.x + d.y) / 10.0 + tick / 30.0;
			} else {
				t = abs(floor(d.x / 9.0) + floor(d.y / 8.0)) + tick / 10.0;
				hardness = 5.0;
			}
		}
	}
	int i = int(t);
	return mix(colors[i % n], colors[(i + 1) % n], min((t - float(i)) * hardness, 1.0));
}

void vertex() {
	vec3 lab = MODEL_MATRIX[3].xyz;
	vec3 c = lab_color(lab.xz);
	tint = mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)), step(0.04045, c));
	float frame = mod(floor(game_tick / 3.0) + INSTANCE_CUSTOM.x, frames);
	frame_at = vec2(mod(frame, grid.x), floor(frame / grid.x));
	radii = vec3(MODEL_MATRIX[0].x, MODEL_MATRIX[1].y, MODEL_MATRIX[2].z) / OVER;
	at_dome = VERTEX - lab;
	lab.y += ground_h(lab.xz);
	VERTEX = lab + at_dome;
	if (PROJECTION_MATRIX[3][3] == 0.0) {
		look = VERTEX - CAMERA_POSITION_WORLD;
		tint *= smoothstep(OVER, 1.2, length((CAMERA_POSITION_WORLD - lab) / radii));  // (the camera in the lab: gone)
	} else {
		look = -INV_VIEW_MATRIX[2].xyz;
	}
}

void fragment() {
	// The way through the dome (in tiles, in the 3x3 lab's size), from where the eye's line meets it to its far side
	// or the ground.
	vec3 dir = normalize(look);
	vec3 o = at_dome / radii;
	vec3 d = dir / radii;
	float a = dot(d, d);
	float b = dot(o, d);
	float root = sqrt(max(b * b - a * (dot(o, o) - 1.0), 0.0));
	float from = (-b - root) / a;
	float to = (-b + root) / a;
	if (dir.y < 0.0) {
		to = min(to, -at_dome.y / dir.y);
	}
	float through = max(to - from, 0.0) / (radii.x / 1.48);
	vec3 n = o + d * from;  // on the round dome
	vec2 px = MIDDLE + vec2(n.x * ROUND, (n.z - max(n.y, 0.0)) * SLANT);
	vec4 t = textureLod(atlas, (frame_at + px / FRAME) / grid, SOFT);
	ALBEDO = t.rgb * tint * t.a * smoothstep(0.0, 0.6, through) / FAINT;
	ALPHA = FAINT;
}
