shader_type spatial;
// Grass and low plants near the character in 3D (decoratives.gd): the decorative's own flat picture on
// a small grid, shaped here, so there is no mesh or data per picture. A tuft is a fountain: the grid's
// middle point sits on the plant's root and the rest rises round it and droops, as blades arch out of
// a clump. A bush or carpet rises where the picture has most plant (a blurred read of its alpha, from
// the atlas's own mipmaps). Points rise along Factorio's camera ray, so from Factorio's angle the plant
// covers exactly what the picture shows and from any other it has height. It is one sheet that doesn't
// overlap itself, so from above each pixel is drawn once. Cut out with alpha to coverage in the opaque pass
// (as decorative_carpet.gdshader; MSAA smooths the edges, TAA holds them still), written to depth, with
// no specular: the plants' sheen is nearly zero anyway. --grass-opt=old: the blended copy
// (decorative_grass_old.gdshader).
// INSTANCE_CUSTOM is (u start, u width, v height, 1 + the root packed by decoratives.gd).
render_mode cull_disabled, specular_disabled;

#include "res://shaders/ground_height.gdshaderinc"
#include "res://shaders/decorative_grass.gdshaderinc"
#include "res://shaders/decor_mask.gdshaderinc"
#define LAMP_ON_GROUND
#include "res://shaders/lamp_light.gdshaderinc"
#include "res://shaders/picture_gain.gdshaderinc"

uniform sampler2D atlas : source_color, filter_linear_mipmap_anisotropic, repeat_disable;
uniform float picture_gain = PICTURE_GAIN;  // as the ground's pictures; 1 with --ground-plants=old (decoratives.gd)
uniform float height = 0.3;  // tiles, where the picture is thickest
uniform float mass_lod = 3.0;  // the mipmap as coarse as the grid
uniform bool tuft = true;  // a fountain from its root, or lumps where the plant is thick
uniform bool long_grass = false;
instance uniform float clip_ground = 0.0;
instance uniform float few_pieces = 0.0;  // decorative_grass.gdshaderinc pieces_grow

// cot(FACTORIO_PITCH 48 degrees): a point raised h moves this far south along Factorio's camera ray.
const float RAY_SOUTH = 0.9;

varying float level;  // as decorative_flat.gdshader: fades out on steep ground
varying float rise;  // 0 at the ground, 1 at the top
varying float grow;
varying float v_wilt;
varying vec2 ground_at;

void vertex() {
	vec2 at = MODEL_MATRIX[3].xz;
	ground_at = at;
	bool extended = long_grass && f3d_grass.z > GRASS_NEAR_RANGE;
	float range_at = distance(at, f3d_grass.xy);
	float lod = extended ? grass_lod(range_at) : 0.0;
	grow = extended ? long_grass_grow(range_at) : grass_grow(at);
	grow *= pieces_grow(float(INSTANCE_ID), few_pieces, range_at);
	v_wilt = foliage_wilt_at(at);
	float w = clamp(v_wilt, 0.0, 1.0);
	level = 1.0;
	rise = 0.0;
	if (grow <= 0.0) {
		VERTEX = vec3(0.0);  // past the range: nothing to rasterise, the flat picture is there
	} else {
		vec2 mesh_uv = UV;
		if (tuft && lod < 1.0) {
			// The grid bent so its middle point falls on the root, then a ring at half way, then the edge.
			float packed = fract(INSTANCE_CUSTOM.w) * 64.0;
			vec2 root = vec2(floor(packed), floor(fract(packed) * 64.0 + 0.5)) / 63.0;
			vec2 side = step(0.5, UV);
			vec2 ring = abs(UV - 0.5) * 2.0;
			mesh_uv = mix(root * (1.0 - ring), root + (1.0 - root) * ring, side);
			float r = max(ring.x, ring.y);
			float droop = mix(0.3, 0.90, w);
			rise = smoothstep(0.0, 0.5, r) * (1.0 - droop * smoothstep(mix(0.5, 0.35, w), 1.0, r));
		}
		if (tuft || lod > 0.0) {
			mesh_uv = mix(mesh_uv, UV, lod);
			VERTEX.xz = mesh_uv - 0.5;
		}
		UV = vec2(INSTANCE_CUSTOM.x + mesh_uv.x * INSTANCE_CUSTOM.y, mesh_uv.y * INSTANCE_CUSTOM.z);
		if (!tuft && lod < 1.0) {
			float mass = textureLod(atlas, UV, mass_lod).a;
			vec2 edge = min(mesh_uv, 1.0 - mesh_uv);
			rise = (1.0 - exp(-5.0 * mass)) * smoothstep(0.0, 0.16, min(edge.x, edge.y));
		}
		// Grid points aren't all the same height, so no two clumps are the same shape.
		float lump = lod < 1.0 ? fract(sin(dot(mesh_uv * 13.0 + at, vec2(12.9898, 78.233))) * 43758.5453) : 0.5;
		rise *= 0.75 + 0.5 * lump;
		// At distance the entire patch is a single tilted quad. Its corners
		// match the outer corners of the high resolution grid at the handoff.
		rise = mix(rise, 1.0 - mesh_uv.y, lod);
		float h = height * rise * grow * mix(1.0, 0.34, w);
		vec2 size = vec2(MODEL_MATRIX[0].x, MODEL_MATRIX[2].z);
		vec2 sway = vec2(0.0);
		if (f3d_grass_wind > 0.01) {
			float ww = clamp(f3d_grass_wind, 0.0, 3.0);
			float t = TIME * 1.6 + at.x * 0.35 + at.y * 0.21 + mesh_uv.x * 1.3 * (1.0 - lod);
			sway.x = sin(t) * ww;
			if (lod < 1.0) {
				float gust = max(ww - 1.0, 0.0) * 0.28 * sin(t * 2.1 + at.x * 0.12 - at.y * 0.09);
				sway += vec2(gust, sin(t * 0.73 + 1.7) * ww + gust * 0.6) * (1.0 - lod);
			}
			sway *= (0.07 * h * mix(rise, 1.0, lod)) * mix(1.0, 0.22, w);
		}
		w *= 1.0 - lod;
		VERTEX.x += (sway.x + (lump - 0.5) * 0.24 * w * rise) / size.x;
		VERTEX.z += (h * RAY_SOUTH + sway.y + (fract(lump * 7.3) - 0.5) * 0.24 * w * rise) / size.y;
		VERTEX.y += h + 0.004;
		level = ground_n((MODEL_MATRIX * vec4(VERTEX, 1.0)).xz).y;
		ground_at = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xz;
		VERTEX = ground_lift(VERTEX, MODEL_MATRIX);
	}
}

void fragment() {
	vec4 c = texture(atlas, UV);
	// The pictures' baked shadows are pure black and part see-through; they stay on the ground with
	// the flat picture. The plant itself is never that dark.
	float blade = c.a * smoothstep(0.002, 0.016, max(c.r, max(c.g, c.b))) * mix(1.0, 0.78, clamp(v_wilt, 0.0, 1.0));
	if (clip_ground > 0.5 && decor_blocked(ground_at)) blade = 0.0;
	// Darker at the root, a little lighter at the tips: the height reads from any angle.
	ALBEDO = wilt_plant_albedo(c.rgb * picture_gain * mix(1.0, mix(0.7, 1.12, clamp(rise, 0.0, 1.0)), grow), v_wilt, ground_at);
	EMISSION = lamp_light_emission(ALBEDO, ground_at, rise * height, 0.85);
	// Lit as the flat picture, from straight up, on whichever side the view sees.
	NORMAL = normalize((VIEW_MATRIX * vec4(0.0, 1.0, 0.0, 0.0)).xyz);
	ALPHA = blade * smoothstep(0.0, 0.4, grow) * smoothstep(0.75, 0.9, level);
	ALPHA_SCISSOR_THRESHOLD = 0.25;
	// Alpha to coverage with MSAA, as the carpet: edges spread over the pixel's samples.
	ALPHA_ANTIALIASING_EDGE = 0.25;
	ALPHA_TEXTURE_COORDINATE = UV * vec2(textureSize(atlas, 0));
}
