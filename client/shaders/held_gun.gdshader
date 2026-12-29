shader_type spatial;
render_mode cull_disabled;
#include "res://shaders/lamp_light.gdshaderinc"

// A held gun whose base colour texture holds linear values (character_gltf.gd LINEAR_COLOR): read as it is, where
// glTF's own material would decode it as sRGB and draw it nearly black.
uniform sampler2D albedo_tex : filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D orm_tex : hint_default_white, filter_linear_mipmap_anisotropic, repeat_enable;
// The same pictures where the file's sampler asks for texel by texel (model_textures.gd set_nearest).
uniform bool albedo_nearest = false;
uniform sampler2D albedo_tex_nearest : filter_nearest_mipmap_anisotropic, repeat_enable;
uniform bool orm_nearest = false;
uniform sampler2D orm_tex_nearest : hint_default_white, filter_nearest_mipmap_anisotropic, repeat_enable;
uniform sampler2D normal_tex : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;

void fragment() {
	vec4 base = albedo_nearest ? texture(albedo_tex_nearest, UV) : texture(albedo_tex, UV);
	ALBEDO = base.rgb;
	ALPHA = base.a;
	ALPHA_SCISSOR_THRESHOLD = 0.5;
	vec3 orm = orm_nearest ? texture(orm_tex_nearest, UV).rgb : texture(orm_tex, UV).rgb;
	ROUGHNESS = orm.g;
	METALLIC = orm.b;
	NORMAL_MAP = texture(normal_tex, UV).rgb;
	EMISSION = LAMP_DAY_EMISSION;
}
