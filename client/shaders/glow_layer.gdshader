// Factorio's own glow pictures laid over a machine's model (scripts/world/glow_layers.gd): a box round the machine is
// drawn, each pixel in it finds what the scene shows there (the depth buffer) and takes the picture's light at that
// point. The picture is put on as Factorio's camera sees the machine, from the south and 45 degrees up, where a point
// stands on the screen at its x and at its z less its height; so from that side it looks as in Factorio, and from any
// other it stays where it is on the model. Whatever is drawn of the machine takes it: turning parts, a simpler model
// further away, any pack's.
//
// INSTANCE_CUSTOM: r the moment (f3d_glow_clock) the machine started or stopped, g how bright it was then, b towards what
// (0 or 1), a the moment its heat changed. COLOR: r the heat's share (0 to 1) then, g now; b how fast its picture runs (1:
// as Factorio's at normal speed), a the frame it would have had at moment 0. Everything between two changes is worked out here.
shader_type spatial;
render_mode unshaded, blend_add, depth_draw_never, depth_test_disabled, cull_front, fog_disabled, shadows_disabled;

#include "res://shaders/ground_height.gdshaderinc"
#include "res://shaders/lamp_light.gdshaderinc"

uniform sampler2D depth_texture : hint_depth_texture, filter_nearest;
uniform sampler2D picture : source_color, filter_linear_mipmap, repeat_disable;  // the machine works
uniform bool has_picture = false;
uniform vec2 grid = vec2(1.0);  // frames across and down
uniform float frames = 1.0;
uniform float fps = 0.0;
uniform vec4 picture_rect = vec4(-1.0, -1.0, 2.0, 2.0);  // in tiles from the machine's middle: corner, size
uniform sampler2D heat_picture : source_color, filter_linear_mipmap, repeat_disable;  // it is hot
uniform bool has_heat = false;
uniform vec4 heat_rect = vec4(-1.0, -1.0, 2.0, 2.0);
uniform vec2 fit_y = vec2(0.0, 1.0);  // the model's height on the screen brought to the picture's: offset, scale
uniform float flicker = 0.0;  // Factorio's "flicker" effect: how deep
global uniform float f3d_glow_clock;  // seconds (glow_layers.gd)
uniform float daylight = 3.0;  // glow_layers.gd day_gain()
const float BY_DAY = 3.0;  // day_gain(0.0): under a lamp the machine is as bright as by day
uniform float heat_daylight = 0.6;  // glow_layers.gd heat_gain()
uniform vec2 fade = vec2(0.4, 1.2);  // seconds to come and to go

// Factorio lays a heated picture on tinted (0.5, 0.4, 0.3) and again as a light, which only takes the night away from
// it. What is seen of it at midnight, whole, as a share of its own light: 156 95 64 of 221 166 109 on a heat pipe.
const vec3 HEAT_SHOWN = vec3(0.46, 0.30, 0.33);
const float HEAT_EASE = 1.0;  // seconds; a temperature comes once a second
// What FSR 2.2 reads as its "reactive" mask is this alpha, added up in the target: at 1 it would stop smoothing all that
// the box covers. So the alpha is next to nothing and the light as much stronger; blend_add multiplies the two again.
const float FAINT = 0.0625;

varying flat vec3 middle;
varying flat vec3 reach;  // half the box across and along, and its height
varying flat vec2 level;  // working, heat
varying flat float frame;  // of an animated picture

void vertex() {
	reach = vec3(length(MODEL_MATRIX[0].xyz) * 0.5, length(MODEL_MATRIX[1].xyz) - 0.5, length(MODEL_MATRIX[2].xyz) * 0.5);
	middle = vec3(MODEL_MATRIX[3].x, 0.0, MODEL_MATRIX[3].z);
	float dt = max(f3d_glow_clock - INSTANCE_CUSTOM.r, 0.0);
	float step_by = dt / (INSTANCE_CUSTOM.b > INSTANCE_CUSTOM.g ? fade.x : fade.y);
	float seed = fract(middle.x * 0.37 + middle.z * 0.71) * 40.0;
	float dip = 1.0 - flicker * (0.5 + 0.5 * sin(f3d_glow_clock * 13.0 + seed) * sin(f3d_glow_clock * 7.3 + seed * 0.425));
	level = vec2((INSTANCE_CUSTOM.g + clamp(INSTANCE_CUSTOM.b - INSTANCE_CUSTOM.g, -step_by, step_by)) * dip,
		mix(COLOR.r, COLOR.g, clamp((f3d_glow_clock - INSTANCE_CUSTOM.a) / HEAT_EASE, 0.0, 1.0)));
	frame = floor(mod(f3d_glow_clock * fps * COLOR.b + COLOR.a, frames));
	VERTEX.y += ground_h(middle.xz) / max(length(MODEL_MATRIX[1].xyz), 0.001);
}

float inside(vec2 uv) {
	return step(0.0, uv.x) * step(uv.x, 1.0) * step(0.0, uv.y) * step(uv.y, 1.0);
}

void fragment() {
	float depth = texture(depth_texture, SCREEN_UV).r;
	vec4 seen_at = INV_PROJECTION_MATRIX * vec4(SCREEN_UV * 2.0 - 1.0, max(depth, 0.000001), 1.0);
	vec3 from_eye = seen_at.xyz / seen_at.w;
	// How the point moves from pixel to pixel is taken near the camera's own middle: far from the map's a position in
	// the world has too few digits left for it.
	vec3 across = dFdx(from_eye);
	vec3 down = dFdy(from_eye);
	vec3 p = (INV_VIEW_MATRIX * vec4(from_eye, 1.0)).xyz;
	float height = p.y - ground_h(p.xz);
	vec2 off = p.xz - middle.xz;
	// On the machine: over the ground, under the box's top, inside its sides. The sky (depth 0) is far outside.
	float on = step(abs(off.x), reach.x) * step(abs(off.y), reach.z) * smoothstep(0.02, 0.08, height) * step(height, reach.y);
	// What Factorio's camera can't see has no picture.
	vec3 n = normalize(cross(down, across) + vec3(0.0, 0.0, 0.000000001));
	vec3 to_eye = PROJECTION_MATRIX[3][3] > 0.5 ? vec3(0.0, 0.0, 1.0) : -from_eye;  // (orthographic: the same everywhere)
	n = dot(n, to_eye) < 0.0 ? -n : n;
	on *= smoothstep(0.02, 0.3, dot(mat3(INV_VIEW_MATRIX) * n, vec3(0.0, 0.70711, 0.70711)));
	vec2 screen = vec2(off.x, fit_y.x + (off.y - height) * fit_y.y);
	float lod = clamp(log2(max(max(length(across), length(down)) * 64.0, 1.0)), 0.0, 3.0);
	vec3 light = vec3(0.0);
	if (has_picture && on * level.x > 0.0) {
		vec2 uv = (screen - picture_rect.xy) / picture_rect.zw;
		vec2 cell = vec2(mod(frame, grid.x), floor(frame / grid.x));
		if (inside(uv) > 0.5) {
			vec4 t = textureLod(picture, (cell + clamp(uv, vec2(0.02), vec2(0.98))) / grid, lod);
			light += t.rgb * t.a * level.x * mix(daylight, BY_DAY, lamp_day_share(p.xz));
		}
	}
	if (has_heat && on * level.y > 0.0) {
		vec2 uv = (screen - heat_rect.xy) / heat_rect.zw;
		// The heat's share is one of the picture's (sRGB) values: of its light it is that to the power 2.2.
		if (inside(uv) > 0.5) {
			light += textureLod(heat_picture, uv, lod).rgb * HEAT_SHOWN * (pow(level.y, 2.2) * heat_daylight);
		}
	}
	ALBEDO = light * on / FAINT;
	ALPHA = FAINT;
}
