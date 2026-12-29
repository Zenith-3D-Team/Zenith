// Sprite-sheet cards for effects (smoke, steam, flashes, explosions, scorch marks), drawn from
// one MultiMesh per sheet. Per instance: COLOR is the tint and opacity; INSTANCE_CUSTOM.x the
// frame in the sheet, .z the card's spin. The instance basis carries the card's size.

uniform sampler2D atlas : source_color, filter_linear_mipmap, repeat_disable;
uniform vec2 grid = vec2(1.0, 1.0);  // frames across and down
uniform bool billboard = true;  // false: lies as the instance transform says (decals)
uniform float brightness = 1.0;  // dims smoke at night; flashes keep 1
// What the night leaves of noon's light on smoke and whatever else doesn't shine itself (scene_light.gd smoke_light,
// linear); lamps bring the day back (smoke_light.gdshaderinc). Negative (sprite_fx.gd doesn't set it): not lit so.
uniform vec3 scene_light = vec3(-1.0);

// Factorio draws its explosions over the ground; here the ground would cut off the lower part of a card standing in it.
// True (sprite_fx.gd): it doesn't. False: as everything else that is drawn with these cards.
uniform bool uncut = false;

varying vec2 frame_uv;
varying vec3 lit;
#include "res://shaders/ground_height.gdshaderinc"
#include "res://shaders/lamp_light.gdshaderinc"
#include "res://shaders/smoke_light.gdshaderinc"

void vertex() {
	lit = scene_light.x < 0.0 ? vec3(1.0) : smoke_light(scene_light, MODEL_MATRIX[3].xyz);
	float frame = floor(INSTANCE_CUSTOM.x + 0.001);
	vec2 cell = vec2(mod(frame, grid.x), floor(frame / grid.x));
	frame_uv = (cell + UV) / grid;
	if (billboard) {
		vec2 size = vec2(length(MODEL_MATRIX[0].xyz), length(MODEL_MATRIX[1].xyz));
		float c = cos(INSTANCE_CUSTOM.z);
		float s = sin(INSTANCE_CUSTOM.z);
		vec2 v = VERTEX.xy * size;
		VERTEX = vec3(v.x * c - v.y * s, v.x * s + v.y * c, 0.0);
		vec4 at = MODEL_MATRIX[3];
		float above = at.y;
		at.y += ground_h(at.xz);
		MODELVIEW_MATRIX = VIEW_MATRIX * mat4(INV_VIEW_MATRIX[0], INV_VIEW_MATRIX[1], INV_VIEW_MATRIX[2], at);
		// How far the card's lowest point is under the ground, and how far nearer to the eye its line of sight goes into
		// the ground. Only the depth moves there: the picture stays where it is.
		vec4 view = MODELVIEW_MATRIX * vec4(VERTEX, 1.0);
		vec4 clip = PROJECTION_MATRIX * view;
		vec3 low = -0.5 * (abs(s) * size.x + abs(c) * size.y) * INV_VIEW_MATRIX[1].xyz;
		float under = -(low.y + above);
		if (uncut && under > 0.0) {
			bool perspective = PROJECTION_MATRIX[3][3] == 0.0;
			vec3 sight = perspective ? normalize(at.xyz + low - INV_VIEW_MATRIX[3].xyz) : -INV_VIEW_MATRIX[2].xyz;
			float pull = under / max(-sight.y, 0.02) * dot(sight, -INV_VIEW_MATRIX[2].xyz);
			view.z = min(view.z + pull, view.z * 0.1);
			vec4 nearer = PROJECTION_MATRIX * view;
			clip.z = nearer.z / nearer.w * clip.w;
		}
		POSITION = clip;
	} else {
		VERTEX = ground_lift(VERTEX, MODEL_MATRIX);
		// (Once a shader writes POSITION it must on every path: Godot no longer does.)
		POSITION = PROJECTION_MATRIX * MODELVIEW_MATRIX * vec4(VERTEX, 1.0);
	}
}

void fragment() {
	vec4 t = texture(atlas, frame_uv) * COLOR;
	ALBEDO = t.rgb * brightness * lit;
	ALPHA = t.a;
}
