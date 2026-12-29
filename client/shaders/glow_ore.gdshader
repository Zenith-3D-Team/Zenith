// The glow lying over an ore (scripts/world/glow_layers.gd): Factorio's stages_effect, uranium ore's green light, a
// flat picture a tile of ore, breathing between min_effect_alpha and max_effect_alpha. It falls on the ground and the
// ore's rocks and on nothing that stands higher (the depth buffer says what a pixel shows): not on belts, their items
// or machines. Drawn as a low box (glow_layers.gd ORE_BOX) round all it can fall on. One MultiMesh a chunk, its buffer made at once (anim_native.cpp glow_ore_buffer); INSTANCE_CUSTOM: r the
// picture (variation), g its row (stage), b the ore's own share of 0 to 1, a how high the light reaches on its tile.
shader_type spatial;
render_mode unshaded, blend_add, depth_draw_never, depth_test_disabled, cull_front, fog_disabled, shadows_disabled;

#include "res://shaders/ground_height.gdshaderinc"

uniform sampler2D depth_texture : hint_depth_texture, filter_nearest;
uniform sampler2D picture : filter_linear_mipmap, repeat_disable;  // as it is, not brought to linear
uniform vec2 grid = vec2(8.0);
uniform float across = 2.0;  // tiles
uniform vec2 alpha = vec2(0.2, 0.3);
uniform vec2 period = vec2(5.0, 1.0);  // seconds from one end to the other, and how far an ore's own may be from that
global uniform float f3d_glow_clock;  // seconds (glow_layers.gd)
uniform float daylight = 0.42;  // glow_layers.gd ore_gain()

// Beside its own tile the light stays lower than a belt (0.19 and more).
const float BESIDE = 0.15;
// What FSR 2.2 reads as its "reactive" mask is this alpha, added up in the target: at 1 it would stop smoothing all that
// the boxes cover. So the alpha is next to nothing and the light as much stronger; blend_add multiplies the two again.
const float FAINT = 0.0625;

varying flat vec2 middle;
varying flat vec3 cell;  // column, row, strength
varying flat float rocks;

void vertex() {
	middle = MODEL_MATRIX[3].xz;
	float half_loop = max(period.x + period.y * (INSTANCE_CUSTOM.b * 2.0 - 1.0), 0.1);
	float along = f3d_glow_clock / (2.0 * half_loop) + INSTANCE_CUSTOM.b * 7.0;
	cell = vec3(INSTANCE_CUSTOM.rg, mix(alpha.x, alpha.y, 0.5 - 0.5 * cos(along * TAU)));
	rocks = INSTANCE_CUSTOM.a;
	VERTEX = ground_lift(VERTEX, MODEL_MATRIX);
}

void fragment() {
	float depth = texture(depth_texture, SCREEN_UV).r;
	vec4 seen_at = INV_PROJECTION_MATRIX * vec4(SCREEN_UV * 2.0 - 1.0, max(depth, 0.000001), 1.0);
	vec3 from_eye = seen_at.xyz / seen_at.w;
	float pixel = max(length(dFdx(from_eye)), length(dFdy(from_eye)));
	vec3 p = (INV_VIEW_MATRIX * vec4(from_eye, 1.0)).xyz;
	float height = p.y - ground_h(p.xz);
	vec2 off = p.xz - middle;
	float limit = max(abs(off.x), abs(off.y)) <= 0.5 ? rocks : BESIDE;
	// Rocks stand on the picture as Factorio draws it: higher up is further north.
	vec2 uv = vec2(off.x, off.y - max(height, 0.0)) / across + 0.5;
	float on = step(0.0, uv.x) * step(uv.x, 1.0) * step(0.0, uv.y) * step(uv.y, 1.0)
		* (1.0 - smoothstep(limit, limit + 0.03, height)) * step(-0.3, height);
	vec3 light = vec3(0.0);
	if (on > 0.0) {
		float lod = clamp(log2(max(pixel * 64.0, 1.0)), 0.0, 3.0);
		light = textureLod(picture, (cell.xy + clamp(uv, vec2(0.02), vec2(0.98))) / grid, lod).rgb * on * cell.z * daylight;
	}
	ALBEDO = light / FAINT;
	ALPHA = FAINT;
}
