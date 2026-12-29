shader_type spatial;
// A combinator's display (combinator_displays.gd): a flat panel with one of Factorio's display pictures, whose
// coloured dots shine while it has power. INSTANCE_CUSTOM: the picture's layer, 1 while lit, the panel's height in
// picture heights (the rows above and below the picture are the empty display's, layer 0).
render_mode cull_back;

#include "res://shaders/ground_height.gdshaderinc"
#include "res://shaders/lamp_light.gdshaderinc"

uniform sampler2DArray symbols : source_color, filter_linear_mipmap, repeat_enable;
uniform float reach = 128.0;
uniform float shine = 1.5;

varying flat vec3 shown;

void vertex() {
	shown = INSTANCE_CUSTOM.xyz;
	VERTEX = ground_lift(VERTEX, MODEL_MATRIX);
	if (distance(MODEL_MATRIX[3].xyz, CAMERA_POSITION_WORLD) > reach) {
		VERTEX = vec3(0.0);
	}
}

void fragment() {
	float row = (UV.y - 0.5) * shown.z + 0.5;
	float layer = (row >= 0.0 && row <= 1.0) ? shown.x : 0.0;
	vec3 dots = texture(symbols, vec3(UV.x, row, layer)).rgb;
	float colour = max(dots.r, max(dots.g, dots.b)) - min(dots.r, min(dots.g, dots.b));
	float lit = shown.y * smoothstep(0.06, 0.25, colour);
	ALBEDO = dots * (1.0 - lit);
	ROUGHNESS = 0.55;
	EMISSION = dots * lit * shine;
	EMISSION += LAMP_DAY_EMISSION;
}
