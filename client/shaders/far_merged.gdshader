shader_type spatial;
// Far chunks' buildings merged into one mesh each (far_chunks.gd): every model's colour is baked
// into its vertices from the same rules factorio_material.gdshaderinc applies (part colours,
// palette greying, baked occlusion), so one material draws them all. What is left here is what
// depends on the light and the view: flat faces, the part colours' top and side balance, a little
// grime from the ground.
//
// COLOR.rgb: the colour's square root (8 bits a channel keep dark paint smooth that way).
// COLOR.a: 16 * metallic step + part-colour step, each 0-15 (far_chunks.gd Bake).

render_mode blend_mix, depth_draw_opaque, cull_back, diffuse_burley, specular_schlick_ggx;

#include "res://shaders/ground_height.gdshaderinc"
#include "res://shaders/lamp_light.gdshaderinc"

uniform vec2 part_light = vec2(0.95, 0.6);
uniform vec3 grime_color : source_color = vec3(0.13, 0.11, 0.09);
uniform float ground_grime = 0.3;
uniform float ground_grime_height = 0.45;
// On for the trees' and plants' own surface (far_chunks.gd nature_material): matte as near trees; buildings keep the old values.
uniform bool nature = false;
// On for the surface of models on the low ground (far_chunks.gd low_material: cliffs' rock), lifted as near.
uniform bool ground_low = false;

varying vec3 world_pos;
global uniform float f3d_time;
instance uniform float f3d_lod_fade = 1.0;
#define F3D_ZFADE_SECONDS 0.4

void vertex() {
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	VERTEX = ground_lift_low(VERTEX, MODEL_MATRIX, ground_low);
}

global uniform float f3d_tree_matte;  // looks.gd: 0 = --tree-sheen=old
global uniform float f3d_look_model_fill;  // looks.gd "model_fill", as factorio_material's (0 by default)
global uniform vec4 f3d_weather_wet;
global uniform vec4 f3d_weather_puddle;

void fragment() {
#ifndef F3D_NO_DISCARD
	// A far chunk's merge or unmerge cross-fading (zoom_lod.gd): the same 4x4 screen door and timed
	// f3d_lod_fade values as factorio_material.gdshaderinc. Shadows stay whole. (Left out of the opaque
	// variant, opaque_fade.gd: a shader that can discard has no early-Z; the fade swaps this one in.)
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
#endif
	vec3 col = clamp(COLOR.rgb, 0.0, 1.0);
	col *= col;
	float packed = floor(clamp(COLOR.a, 0.0, 1.0) * 255.0 + 0.5);
	float pc = mod(packed, 16.0) / 15.0;
	float metal = floor(packed / 16.0) / 15.0;
	float ground = 1.0 - smoothstep(0.0, ground_grime_height, world_pos.y);
	col = mix(col, grime_color, ground_grime * ground);
	// Flat shading from the faces themselves: the merged meshes carry no normals (clustered
	// vertices are shared by faces turned every way), and Factorio's buildings are boxy.
	// At an MSAA edge, or on a face clustering collapsed, the slopes can be parallel or zero: no normal from them.
	vec3 face = cross(dFdx(VERTEX), dFdy(VERTEX));
	vec3 n = dot(face, face) > 1e-20 ? normalize(face) : vec3(0.0, 0.0, 1.0);
	NORMAL = dot(n, VERTEX) > 0.0 ? -n : n;
	float up = clamp((INV_VIEW_MATRIX * vec4(NORMAL, 0.0)).y, 0.0, 1.0);
	ALBEDO = col * mix(1.0, mix(part_light.x, part_light.y, up), pc);
	EMISSION = ALBEDO * f3d_look_model_fill * (0.35 + 0.65 * max(dot(NORMAL, VIEW), 0.0));
	// Trunks and plants merge into a surface of their own (nature on): matte as the near trees
	// (factorio_material.gdshaderinc); buildings keep their values.
	float matte = nature ? f3d_tree_matte * (1.0 - pc) * (1.0 - metal) : 0.0;
	ROUGHNESS = mix(mix(0.65, 0.85, pc), 1.0, matte);
	METALLIC = metal;
	SPECULAR = mix(mix(0.5, 0.2, pc), 0.05, matte);
	if (f3d_weather_wet.y > 0.001) {
		float wet = clamp(f3d_weather_wet.y, 0.0, 1.0);
		ALBEDO *= 1.0 - clamp(f3d_weather_puddle.z, 0.0, 1.0) * 0.2 * wet;
		ROUGHNESS = mix(ROUGHNESS, 0.26, wet * 0.7);
		SPECULAR = max(SPECULAR, 0.45 * wet);
	}
	EMISSION += f3d_lamp_tint.w > 0.5 ? LAMP_DAY_EMISSION : lamp_light_emission(ALBEDO, world_pos.xz, world_pos.y, up);
}
