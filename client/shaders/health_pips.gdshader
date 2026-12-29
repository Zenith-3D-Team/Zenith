shader_type spatial;
// Factorio's health and shield bars over the world (combat.gd): a quad a bar, cut into its pips here, each a black frame
// of one of its seven pixels round five of colour (core graphics/health-bar-pips.png, whose colours these are). Drawn
// over everything, riding on the hills. INSTANCE_CUSTOM: pips, how many are filled, the colour (0 red, 1 yellow, 2 green,
// 3 the shield's blue).
render_mode unshaded, blend_mix, depth_test_disabled, depth_draw_never, cull_disabled, shadows_disabled, fog_disabled;

#include "res://shaders/ground_height.gdshaderinc"

uniform vec3 red : source_color = vec3(1.0, 0.0, 0.0);
uniform vec3 yellow : source_color = vec3(1.0, 0.847, 0.0);
uniform vec3 green : source_color = vec3(0.298, 1.0, 0.0);
uniform vec3 blue : source_color = vec3(0.0, 0.502, 1.0);
uniform vec3 empty : source_color = vec3(0.502, 0.502, 0.502);

varying flat vec3 bar;

void vertex() {
	bar = INSTANCE_CUSTOM.xyz;
	VERTEX = ground_lift(VERTEX, MODEL_MATRIX);
}

// How much of a pixel `wide` across at `x` (in pips) is inside the pip's five coloured sevenths.
float inside(float x, float wide) {
	float d = 2.5 / 7.0 - abs(fract(x) - 0.5);
	return clamp(d / max(wide, 0.0001) + 0.5, 0.0, 1.0);
}

void fragment() {
	float x = UV.x * bar.x;
	float in_x = inside(x, fwidth(x));
	float in_y = inside(clamp(UV.y, 0.0001, 0.9999), fwidth(UV.y));
	vec3 colour = empty;
	if (floor(x) < bar.y) {
		colour = bar.z < 0.5 ? red : (bar.z < 1.5 ? yellow : (bar.z < 2.5 ? green : blue));
	}
	// Far off, where a pip is under two pixels, its frame no longer shows: the bar's mean brightness stays.
	float far = smoothstep(0.5, 1.0, fwidth(x));
	ALBEDO = colour * mix(in_x * in_y, 0.55, far);
	ALPHA = 1.0;
}
