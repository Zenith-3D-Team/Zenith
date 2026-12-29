shader_type spatial;
// Upgrade planner mark drawn over an entity: target prototype icon, green upgrade arrow,
// and optional quality badge in the bottom-left corner composited onto one billboard quad.
render_mode unshaded, blend_mix, depth_test_disabled, depth_draw_never, cull_disabled, shadows_disabled;

#include "res://shaders/ground_height.gdshaderinc"

uniform sampler2D icon : source_color, filter_linear_mipmap, repeat_disable;
uniform sampler2D arrow : source_color, filter_linear_mipmap, repeat_disable;
uniform sampler2D quality_icon : source_color, filter_linear_mipmap, repeat_disable;
uniform bool has_icon = false;
uniform bool has_quality = false;
// How much higher than wide the quad and the arrow's picture are (1: squeezed into a square, as the upgrade mark is);
// the middle of the icon and badge on it (xy) and how wide the icon is (z).
uniform float tall = 1.0;
uniform vec3 frame = vec3(0.5, 0.5, 0.72);

void vertex() {
	// Billboard, keeping the instance's scale.
	mat4 m = MODEL_MATRIX;
	m[3].y += ground_h(m[3].xz);
	MODELVIEW_MATRIX = VIEW_MATRIX * mat4(INV_VIEW_MATRIX[0], INV_VIEW_MATRIX[1], INV_VIEW_MATRIX[2], m[3]);
	MODELVIEW_MATRIX = MODELVIEW_MATRIX * mat4(vec4(length(m[0].xyz), 0.0, 0.0, 0.0), vec4(0.0, length(m[1].xyz), 0.0, 0.0), vec4(0.0, 0.0, length(m[2].xyz), 0.0), vec4(0.0, 0.0, 0.0, 1.0));
	MODELVIEW_NORMAL_MATRIX = mat3(MODELVIEW_MATRIX);
}

vec4 blend_over(vec4 top, vec4 bottom) {
	float a = top.a + bottom.a * (1.0 - top.a);
	vec3 rgb = (a > 0.0001) ? (top.rgb * top.a + bottom.rgb * bottom.a * (1.0 - top.a)) / a : vec3(0.0);
	return vec4(rgb, a);
}

void fragment() {
	vec4 out_c = vec4(0.0);
	vec2 sq = (UV - frame.xy) * vec2(1.0, tall) + vec2(0.5); // a square's UV round the icon
	if (has_icon) {
		// Target prototype icon centered inside the green arrow frame.
		vec2 iuv = (sq - vec2(0.5)) / frame.z + vec2(0.5);
		if (iuv.x >= 0.0 && iuv.x <= 1.0 && iuv.y >= 0.0 && iuv.y <= 1.0) {
			vec4 ic = texture(icon, iuv);
			// Soft dark backdrop disk behind the target icon so it reads clearly over bright machinery.
			float d = length(sq - vec2(0.5)) * 0.72 / frame.z;
			float bg_a = (1.0 - smoothstep(0.40, 0.46, d)) * 0.45 * ic.a;
			out_c = blend_over(ic, vec4(0.04, 0.08, 0.04, bg_a));
		}
		// Green upgrade arrow tucked in the upper-right / rim so target remains readable.
		vec2 auv = (UV - vec2(0.5)) / 0.92 + vec2(0.5);
		if (auv.x >= 0.0 && auv.x <= 1.0 && auv.y >= 0.0 && auv.y <= 1.0) {
			vec4 ac = texture(arrow, auv);
			ac.a *= 0.85;
			out_c = blend_over(ac, out_c);
		}
	} else {
		out_c = texture(arrow, UV);
	}
	if (has_quality) {
		// Quality badge in the bottom-left corner.
		vec2 quv = (sq - vec2(0.08, 0.56)) / 0.36;
		if (quv.x >= 0.0 && quv.x <= 1.0 && quv.y >= 0.0 && quv.y <= 1.0) {
			vec4 qc = texture(quality_icon, quv);
			out_c = blend_over(qc, out_c);
		}
	}
	ALBEDO = out_c.rgb;
	ALPHA = out_c.a;
}
