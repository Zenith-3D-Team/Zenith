shader_type spatial;
render_mode cull_back;

#include "res://shaders/ground_height.gdshaderinc"
#include "res://shaders/lamp_light.gdshaderinc"

uniform sampler2D atlas : source_color, filter_linear_mipmap, repeat_disable;
uniform float reach = 60.0;

varying flat vec3 lamp;

void vertex() {
	lamp = INSTANCE_CUSTOM.rgb * INSTANCE_CUSTOM.a;
	VERTEX = ground_lift(VERTEX, MODEL_MATRIX);
	if (distance(MODEL_MATRIX[3].xyz, CAMERA_POSITION_WORLD) > reach) {
		VERTEX = vec3(0.0);
	}
}

void fragment() {
	vec3 enamel = texture(atlas, UV).rgb * mix(vec3(1.0), COLOR.rgb, UV2.x);
	ALBEDO = mix(enamel, vec3(0.015, 0.021, 0.026), UV2.y);
	ROUGHNESS = mix(0.48, 0.24, UV2.y);
	METALLIC = 0.44 * (1.0 - UV2.x - UV2.y);
	EMISSION = lamp * UV2.y * (0.55 + 0.85 * max(dot(NORMAL, VIEW), 0.0));
	EMISSION += LAMP_DAY_EMISSION;
}
