shader_type spatial;
render_mode cull_disabled;

uniform sampler2D albedo_tex : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform bool use_albedo_tex = false;
uniform vec4 albedo_color : source_color = vec4(1.0);

uniform sampler2D orm_tex : hint_default_white, filter_linear_mipmap, repeat_enable;
uniform bool use_orm_tex = false;
uniform float metallic_val = 1.0;
uniform float roughness_val = 1.0;

uniform sampler2D normal_tex : hint_normal, filter_linear_mipmap, repeat_enable;
uniform bool use_normal_tex = false;

uniform sampler2D mask_tex : hint_default_black, filter_linear_mipmap, repeat_enable;
uniform bool use_mask_tex = false;
uniform vec4 char_color : source_color = vec4(0.869, 0.5, 0.13, 1.0);

uniform vec3 emission_color : source_color = vec3(0.0);
uniform float emission_energy = 0.0;

void fragment() {
	vec3 base = use_albedo_tex ? texture(albedo_tex, UV).rgb * albedo_color.rgb : albedo_color.rgb;
	if (use_mask_tex) {
		float m = texture(mask_tex, UV).r;
		base = mix(base, base * char_color.rgb, m);
	}
	ALBEDO = base;
	if (use_orm_tex) {
		vec3 orm = texture(orm_tex, UV).rgb;
		ROUGHNESS = orm.g * roughness_val;
		METALLIC = orm.b * metallic_val;
	} else {
		ROUGHNESS = roughness_val;
		METALLIC = metallic_val;
	}
	if (use_normal_tex) {
		NORMAL_MAP = texture(normal_tex, UV).rgb;
	}
	EMISSION = emission_color * emission_energy;
}
