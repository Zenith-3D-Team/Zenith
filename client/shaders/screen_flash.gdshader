shader_type canvas_item;
render_mode unshaded;
// Factorio's fullscreen flash (screen_flash.gd): the whole picture times `gain`, every channel alike.

uniform sampler2D screen : hint_screen_texture, repeat_disable, filter_nearest;
uniform float gain = 1.0;

void fragment() {
	COLOR = vec4(min(textureLod(screen, SCREEN_UV, 0.0).rgb * gain, vec3(1.0)), 1.0);
}
