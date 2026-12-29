shader_type spatial;
// A ghost (or the build preview) of a building Zenith draws as its picture card (sprite_standins.gd):
// the picture's shape in the ghost's translucent tint (ghost.gdshader), its light and dark kept so
// the building still reads, cut out where the picture is see-through, seen from both sides and
// lifted onto an add-on's hills as the card itself is (sprite_card.gdshader).
render_mode unshaded, blend_mix, depth_draw_always, cull_disabled, shadows_disabled;

#include "res://shaders/ground_height.gdshaderinc"
#include "res://shaders/ghost_look.gdshaderinc"

uniform sampler2D picture : source_color, filter_linear_mipmap;
uniform vec4 tint : source_color = vec4(0.58, 0.68, 1.0, 0.42);

void vertex() {
	float h = ground_h(MODEL_MATRIX[3].xz);
	if (h != 0.0) {
		VERTEX += ground_up_in(MODEL_MATRIX, h);
	}
}

void fragment() {
	vec4 c = texture(picture, UV);
	if (c.a < 0.5) {
		discard;
	}
	float shade = dot(c.rgb, vec3(0.299, 0.587, 0.114));
	if (ghost_blue(tint)) {
		// The picture itself, so Factorio's own ghost: its brightness as the screen shows it.
		ALBEDO = ghost_rgb(pow(dot(c.rgb, vec3(0.2126, 0.7152, 0.0722)), 1.0 / 2.2));
		ALPHA = GHOST_ALPHA;
	} else {
		ALBEDO = tint.rgb * (0.6 + 0.6 * shade);
		ALPHA = tint.a;
	}
}
