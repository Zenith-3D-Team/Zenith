shader_type spatial;
render_mode blend_mix, cull_back, diffuse_burley, specular_schlick_ggx;
#include "res://shaders/lamp_light.gdshaderinc"
// A dead biter's or spitter's puddle, coming and going as Factorio's ground patch does (biter-animations.lua:
// ground_patch_fade_in_delay 50 ticks, fade_in_speed 0.002 a tick, fade_out_start 3000, fade_out_duration 1200).
// INSTANCE_CUSTOM: x when it fell (creatures.gd's clock, seconds), y 1 when it fades, 0 when it only lies there.
uniform sampler2D sheet : source_color, filter_linear_mipmap_anisotropic, repeat_disable;
uniform vec4 tint : source_color = vec4(1.0);
uniform float clock = 0.0;
const float FADE_IN_DELAY = 50.0 / 60.0;
const float FADE_IN = 0.002 * 60.0;
const float FADE_OUT_START = 50.0;
const float FADE_OUT = 20.0;
varying flat float shown;

void vertex() {
	float age = clock - INSTANCE_CUSTOM.x;
	float fade = clamp((age - FADE_IN_DELAY) * FADE_IN, 0.0, 1.0) * (1.0 - clamp((age - FADE_OUT_START) / FADE_OUT, 0.0, 1.0));
	shown = mix(1.0, fade, step(0.5, INSTANCE_CUSTOM.y));
}

void fragment() {
	vec4 c = texture(sheet, UV) * tint;
	ALBEDO = c.rgb;
	ALPHA = c.a * shown;
	ROUGHNESS = 0.35;  // still wet
	EMISSION += LAMP_DAY_EMISSION;
}
