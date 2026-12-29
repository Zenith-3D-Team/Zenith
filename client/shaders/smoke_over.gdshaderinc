// A see-through colour laid over the picture as Factorio does it: in screen brightness. Godot blends in linear light,
// where the same opacity covers too little of a bright ground and shows light smoke too strongly. The answer goes with
// blend_premul_alpha: the colour already multiplied, linear, and how much of what is behind it hides. It is right where
// what is behind is as bright as grass by day and as light sand or snow, and near it between and below: smoke lightens
// the first and darkens the second, as in Factorio. By night both only have to be dimmed alike.
const float SMOKE_GRASS = 0.28;
const float SMOKE_SNOW = 0.80;

vec4 smoke_over(vec3 srgb, float opacity) {
	vec3 own = srgb * opacity;
	float grass = pow(SMOKE_GRASS, 2.2);
	float snow = pow(SMOKE_SNOW, 2.2);
	vec3 on_grass = pow(vec3((1.0 - opacity) * SMOKE_GRASS) + own, vec3(2.2));
	vec3 on_snow = pow(vec3((1.0 - opacity) * SMOKE_SNOW) + own, vec3(2.2));
	float keep = clamp(dot(on_snow - on_grass, vec3(1.0 / 3.0)) / (snow - grass), 0.0, 1.0);
	return vec4(max(on_grass - vec3(keep * grass), vec3(0.0)), 1.0 - keep);
}
