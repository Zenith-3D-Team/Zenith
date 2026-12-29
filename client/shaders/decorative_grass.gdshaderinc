// How far a decorative near the character has risen into 3D (decoratives.gd, decorative_grass.gdshader):
// 1 inside Settings > Graphics > 3D grass's range, 0 past it, easing over its last GRASS_EASE tiles and
// as the camera zooms out. The flat picture and its raised copy read the same number, so one melts
// into the other with no pop. A per-instance value, from the instance's own place.

#include "res://shaders/pollution.gdshaderinc"

global uniform vec4 f3d_grass;  // the character's x, z, the range (tiles; 0: off), the zoom's fade
global uniform float f3d_grass_wind;  // 1 with wind, 0 still
global uniform vec4 f3d_look_foliage_wilt;  // amount, dynamic_mode, sensitivity, floor

const float GRASS_EASE = 10.0;
const float GRASS_NEAR_RANGE = 50.0;

// Long ranges are for grass only. Flat shading, mesh plants and bushes retain
// the usual footprint. At long range the ground colour fills between clumps.
float long_grass_grow(float range_at) {
	return f3d_grass.w * (1.0 - smoothstep(f3d_grass.z - 22.0, f3d_grass.z, range_at));
}

// The near chunk retains both representations until every patch has finished
// this transition. Both meshes share the exact same surviving vertices.
float grass_lod(float range_at) {
	return smoothstep(11.0, 23.0, range_at);
}

float grass_grow(vec2 xz) {
	if (f3d_grass.z <= 0.0 || f3d_grass.w <= 0.0) {
		return 0.0;
	}
	float grass_reach = min(f3d_grass.z, GRASS_NEAR_RANGE);
	return f3d_grass.w * (1.0 - smoothstep(grass_reach - GRASS_EASE, grass_reach, distance(xz, f3d_grass.xy)));
}

// How much of a tile's further pieces (decoratives.gd PIECES_FAR) stands: all of it near by, none past half the
// range (GRASS_NEAR_RANGE at most), each going at its own distance. `few`: the first instances, one piece a tile's
// worth of them, stand as they are; 0: all do.
float pieces_grow(float id, float few, float range_at) {
	if (few <= 0.0 || id < few) {
		return 1.0;
	}
	float grass_reach = min(f3d_grass.z, GRASS_NEAR_RANGE);
	float from = grass_reach * (0.25 + 0.15 * fract(id * 0.618034));
	return 1.0 - smoothstep(from, from + grass_reach * 0.1, range_at);
}

// The ground plants' surface (owner: grass turned white with the sun low behind it). Godot's Fresnel
// brings most of the sun's highlight back at grazing angles unless F0 (0.16 x specular^2) is tiny, and
// a back-lit plant's half vector points straight up its bent-up normal, so specular 0.5 lit the blades
// with a white sheen brighter than their own colour. Kept low and fully rough, as the ground under them
// (terrain_textures.gd SURFACES). --grass-backlight=old (decoratives.gd): 0.2.2's.
uniform bool old_sheen = false;
const float PLANT_SPECULAR = 0.05;

float plant_specular() {
	return old_sheen ? 0.5 : PLANT_SPECULAR;
}

float plant_roughness(float old_roughness) {
	return old_sheen ? old_roughness : 1.0;
}

float foliage_wilt_at(vec2 xz) {
	if (f3d_look_foliage_wilt.x <= 0.001) {
		return 0.0;
	}
	if (f3d_look_foliage_wilt.y < 0.5) {
		return clamp(f3d_look_foliage_wilt.x, 0.0, 1.5);
	}
	vec3 pv = pollution_vol_at(xz);
	float p = max(pv.x * 1.25, max(pv.y * 1.15, pv.z * 0.70)) * max(f3d_look_foliage_wilt.z, 0.01);
	float dyn = smoothstep(0.03, 0.50, p);
	return clamp(max(dyn, f3d_look_foliage_wilt.w) * f3d_look_foliage_wilt.x, 0.0, 1.5);
}

vec3 wilt_plant_albedo(vec3 rgb, float wilt, vec2 xz) {
	if (wilt <= 0.001) {
		return rgb;
	}
	float w = clamp(wilt, 0.0, 1.0);
	float over = max(wilt - 1.0, 0.0);
	float lum = dot(rgb, vec3(0.2126, 0.7152, 0.0722));
	float greenness = clamp((rgb.g - rgb.b) * 3.4 + max(rgb.g - rgb.r * 0.84, 0.0) * 4.8, 0.0, 1.0);
	float scorch_var = 0.5 + 0.5 * sin(xz.x * 0.43 + xz.y * 0.37) * cos(xz.x * 0.19 - xz.y * 0.51);
	vec3 dead_straw = vec3(0.16, 0.11, 0.064);
	vec3 dead_char = vec3(0.048, 0.038, 0.030);
	float l_norm = clamp(lum / 0.22, 0.18, 1.45);
	vec3 parched = mix(dead_straw, dead_char, clamp(scorch_var * 0.58 + over * 0.45, 0.0, 1.0)) * l_norm;
	float shift = clamp(mix(0.55, 0.97, greenness) * w + over * 0.30, 0.0, 1.0);
	vec3 out_rgb = mix(rgb, parched, shift);
	float dim = mix(1.0, clamp(0.65 - over * 0.22, 0.35, 0.90), w * (0.45 + greenness * 0.55));
	return max(out_rgb * dim, vec3(0.0));
}
