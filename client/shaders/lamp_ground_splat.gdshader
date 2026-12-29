shader_type canvas_item;
// One lamp's circle of light in `lamp_lights.gd`'s map of the ground (`f3d_lamp_ground`): Factorio's own round picture,
// even in its middle and soft at its edge, times INSTANCE_CUSTOM: the light's share of the day, rgb a coloured one's a
// channel at a time, a a white lamp's. The circles add up, as in Factorio, white ones in the map's alpha, so that a warm
// tint can reach them alone; the shaders that read it stop at full day (lamp_light.gdshaderinc).
render_mode blend_add, unshaded;

uniform sampler2D light_picture : filter_linear, repeat_disable;

varying flat vec4 splat_data;

void vertex() {
	splat_data = INSTANCE_CUSTOM;
}

void fragment() {
	float here = texture(light_picture, UV).a;
	// blend_add adds colour times alpha to the colour and alpha times alpha to the alpha: a white lamp puts its share's
	// root there, a coloured one a 256th (a 65,536th in the end, nothing), its colour made up for it.
	if (splat_data.a > 0.0) {
		COLOR = vec4(0.0, 0.0, 0.0, sqrt(splat_data.a * here));
	} else {
		COLOR = vec4(splat_data.rgb * here * 256.0, 1.0 / 256.0);
	}
}
