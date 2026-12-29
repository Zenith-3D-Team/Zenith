shader_type spatial;
// Far chunks' trees as pictures (--tree-impostor-atlas, tree_impostor.gd): one quad a tree, facing the
// camera, showing the baked side nearest to where it is seen from. VERTEX is the tree's middle, UV the
// corner (-1..1), UV2 its place for the pollution, COLOR its leaf tint (square roots; a = grey, as
// LodMesherNative.merge's crowns), CUSTOM0 (first atlas layer, the tree's yaw, half the quad's side).
// The leaves (normal atlas a) take the tint and die by pollution; the wood keeps its baked colour.
// shadows_disabled: the quad casts shadows but takes none (the light's quad would shade half of the camera's).

render_mode blend_mix, depth_draw_opaque, cull_disabled, diffuse_burley, specular_schlick_ggx, skip_vertex_transform, shadows_disabled;

global uniform float f3d_tree_matte;  // looks.gd: 0 = --tree-sheen=old

#include "res://shaders/noise.gdshaderinc"
#include "res://shaders/ground_height.gdshaderinc"
#include "res://shaders/pollution.gdshaderinc"
#include "res://shaders/lamp_light.gdshaderinc"

uniform sampler2DArray imp_color : filter_linear_mipmap, repeat_disable;
uniform sampler2DArray imp_normal : filter_linear_mipmap, repeat_disable;

global uniform float f3d_look_model_fill;

// TreeImpostor.VIEWS.
#define IMP_VIEWS 8.0

varying flat float layer;
varying flat float leaf_dying;
varying vec2 tile_uv;
varying vec3 world_pos;
global uniform float f3d_time;
instance uniform float f3d_lod_fade = 1.0;
#define F3D_ZFADE_SECONDS 0.4

void vertex() {
	vec2 origin = UV2;
	float seed = hash12(origin * 3.17 + 0.5);
	leaf_dying = clamp(pollution_at(origin).x * 1.3 - 0.3 * seed, 0.0, 1.0);
	vec3 middle = ground_lift(VERTEX, MODEL_MATRIX);
	world_pos = (MODEL_MATRIX * vec4(middle, 1.0)).xyz;
	vec3 to_camera = PROJECTION_MATRIX[3][3] == 0.0 ? INV_VIEW_MATRIX[3].xyz - world_pos : INV_VIEW_MATRIX[2].xyz;
	float angle = atan(to_camera.x, to_camera.z) - CUSTOM0.y;
	layer = CUSTOM0.x + mod(floor(angle / (TAU / IMP_VIEWS) + 0.5), IMP_VIEWS);
	tile_uv = vec2(0.5 + 0.5 * UV.x, 0.5 - 0.5 * UV.y);
	VERTEX = (MODELVIEW_MATRIX * vec4(middle, 1.0)).xyz + vec3(UV * CUSTOM0.z, 0.0);
	NORMAL = vec3(0.0, 0.0, 1.0);
}

void fragment() {
	// A far chunk's merge cross-fading (zoom_lod.gd), as far_tree_crown.gdshader.
	if (f3d_lod_fade != 1.0 && !IN_SHADOW_PASS) {
		float lod_fade = f3d_lod_fade;
		if (lod_fade >= 10.0) {
			lod_fade = clamp(mod(f3d_time - (lod_fade - 10.0) + 3600.0, 3600.0) / F3D_ZFADE_SECONDS, 0.0, 1.0);
		} else if (lod_fade <= -10.0) {
			lod_fade = 2.0 + clamp(mod(f3d_time - (-lod_fade - 10.0) + 3600.0, 3600.0) / F3D_ZFADE_SECONDS, 0.0, 1.0);
		}
		int bx = int(FRAGCOORD.x) & 3;
		int by = int(FRAGCOORD.y) & 3;
		int ba = bx ^ by;
		int bayer = ((ba & 1) << 3) | ((by & 1) << 2) | (ba & 2) | ((by & 2) >> 1);
		float d = (float(bayer) + 0.5) / 16.0;
		if (lod_fade < 1.5 ? d >= lod_fade : d < lod_fade - 2.0) {
			discard;
		}
	}
	vec4 picture = texture(imp_color, vec3(tile_uv, layer));
	// (The mipmaps thin a crown's coverage: a low threshold keeps it whole far out.)
	if (picture.a < 0.35) {
		discard;
	}
	vec4 baked = texture(imp_normal, vec3(tile_uv, layer));
	float leaf = step(0.5, baked.a);
	if (leaf > 0.5 && leaf_dying >= 0.85) {
		discard;
	}
	vec3 col = picture.rgb * mix(vec3(1.0), COLOR.rgb, leaf);
	col *= col;
	float lum = dot(col, vec3(0.3, 0.59, 0.11));
	col = mix(col, vec3(lum), COLOR.a * leaf);
	float dying = leaf_dying * leaf;
	if (dying > 0.0) {
		vec3 grey = mix(col, vec3(lum), smoothstep(0.0, 0.45, dying));
		col = mix(grey, lum * vec3(1.2, 0.98, 0.66), smoothstep(0.3, 0.8, dying));
	}
	NORMAL = normalize(baked.rgb * 2.0 - 1.0);
	float up = clamp((INV_VIEW_MATRIX * vec4(NORMAL, 0.0)).y, 0.0, 1.0);
	ALBEDO = col;
	EMISSION = ALBEDO * f3d_look_model_fill * (0.35 + 0.65 * max(dot(NORMAL, VIEW), 0.0));
	EMISSION += lamp_light_emission(ALBEDO, world_pos.xz, world_pos.y, up);
	ROUGHNESS = mix(0.85, 1.0, f3d_tree_matte);
	METALLIC = 0.0;
	SPECULAR = mix(0.2, 0.05, f3d_tree_matte);
}
