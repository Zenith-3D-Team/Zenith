shader_type spatial;
// The streaks behind thrown drops and pieces (sprite_fx.gd, Factorio's tail_length and tail_width): each instance a straight
// piece of the way one came, turned about that way to face the eye. The basis' x is the piece, from its older end on; its y's
// length how wide it is. COLOR is the streak's colour, INSTANCE_CUSTOM.x and .y how much of it is left at either end.
render_mode unshaded, blend_mix, depth_draw_never, cull_disabled, fog_disabled, shadows_disabled, skip_vertex_transform;

uniform float brightness = 1.0;
uniform vec3 scene_light = vec3(-1.0);  // as in fx_sprite.gdshaderinc

varying vec3 lit;
#include "res://shaders/ground_height.gdshaderinc"
#include "res://shaders/lamp_light.gdshaderinc"
#include "res://shaders/smoke_light.gdshaderinc"

void vertex() {
	vec3 along = MODEL_MATRIX[0].xyz;
	vec3 at = MODEL_MATRIX[3].xyz + along * VERTEX.x;
	lit = scene_light.x < 0.0 ? vec3(1.0) : smoke_light(scene_light, at);
	at.y += ground_h(at.xz);
	vec3 eye = PROJECTION_MATRIX[3][3] == 0.0 ? INV_VIEW_MATRIX[3].xyz - at : INV_VIEW_MATRIX[2].xyz;
	vec3 side = cross(along, eye);
	float far = length(side);
	side = far > 0.00001 ? side / far : INV_VIEW_MATRIX[0].xyz;
	at += side * VERTEX.y * length(MODEL_MATRIX[1].xyz);
	VERTEX = (VIEW_MATRIX * vec4(at, 1.0)).xyz;
	COLOR.a *= mix(INSTANCE_CUSTOM.x, INSTANCE_CUSTOM.y, UV.x);
}

void fragment() {
	ALBEDO = COLOR.rgb * brightness * lit;
	ALPHA = COLOR.a;
}
