shader_type spatial;
// Carpet grass near the character in 3D (decoratives.gd): Factorio's wide patches of short blades
// (green-carpet-grass and the like, about 4 tiles across) stood up as clumps of blades, the way shipped
// games draw grass: one shared mesh of crossed cards, instanced, shaped here. Each instance is one patch,
// as its flat picture; the mesh is a row of clumps, two crossed cards each, and which piece of the
// picture each clump shows is in `cells` (a row per variant, made from the picture's plant by
// decoratives.gd). A clump is a band of the picture about half a tile wide and tall, stood up on its
// southern edge: a pixel d tiles north of that edge rises d / cot(48 degrees), so from Factorio's camera
// the east-west card covers what the flat picture showed and from any lower angle the blades stand.
// The north-south card, edge-on from Factorio's angle, is the clump seen from the side.
// Cut out with alpha to coverage (smooth edges under MSAA, held still by TAA) and written to depth, so
// clumps hide each other in the right order. Further from the character fewer clumps stand (each its own
// threshold), the rest lie back onto the picture, and past the range they are gone: the flat picture
// under them is all there is. Wind bends the tops by a scrolling noise texture; normals bent up, so the
// blades light softly, like the ground they grow from; no shadows cast (decoratives.gd).
// INSTANCE_CUSTOM is the patch's (u start, u width, v height, 1 + its root): its variant is
// u start * `variants`. A clump's slot past the variant's last is empty and makes no triangle.
render_mode cull_disabled, specular_disabled;

#include "res://shaders/ground_height.gdshaderinc"
#include "res://shaders/decorative_grass.gdshaderinc"
#include "res://shaders/decor_mask.gdshaderinc"
#define LAMP_ON_GROUND
#include "res://shaders/lamp_light.gdshaderinc"
#include "res://shaders/picture_gain.gdshaderinc"

uniform sampler2D atlas : source_color, filter_linear_mipmap_anisotropic, repeat_disable;
uniform float picture_gain = PICTURE_GAIN;  // as the ground's pictures; 1 with --ground-plants=old (decoratives.gd)
// Per variant (row) and clump (column): (u, v, width, height) of its piece of the picture, 0 to 1.
uniform sampler2D cells : filter_nearest, repeat_disable;
uniform float variants = 1.0;
// Pack meadow atlas: overhead painting above four upright bunches. (clump count, height)
// is zero for the normal carpet path, which uses the original picture's occupied cells.
uniform vec2 meadow = vec2(0.0);
// How much taller than Factorio's own picture implies the blades stand (1: exactly).
uniform float stretch = 1.1;
instance uniform float clip_ground = 0.0;
instance uniform float few_pieces = 0.0;  // decorative_grass.gdshaderinc pieces_grow
// Seamless noise (decoratives.gd): gusts drift over the meadow as it scrolls.
uniform sampler2D wind_noise : filter_linear, repeat_enable;

// cot(FACTORIO_PITCH 48 degrees), as decorative_grass.gdshader: height h shows h * this north.
const float RAY_SOUTH = 0.9;
// Of the range (f3d_grass.z): every clump stands inside dense_frac, sparse_frac of them at the range's
// end. --grass-opt=old (decorative_carpet_old.gdshader) keeps 0.45 and 0.35.
uniform float dense_frac = 0.30;
uniform float sparse_frac = 0.20;
// Tiles a noise texel spans, and how fast the gusts travel (texture widths a second), and which way.
const float WIND_SCALE = 0.02;
const vec2 WIND_DRIFT = vec2(0.035, 0.02);
// How much of a blade's height the wind may push its top over.
const float WIND_BEND = 0.35;

varying float rise;  // 0 at the root, 1 at the card's top
varying float fade;  // 1 standing, down to 0 as it lies back and goes
varying float level;  // as decorative_flat.gdshader: fades out on steep ground
varying vec4 region;  // the clump's piece of the atlas, so mipmaps don't pull in its neighbours
varying vec3 face;  // xz is the clump's horizontal normal, y is its ripeness
varying vec2 ground_at;
varying float v_wilt;

float carpet_hash(vec2 p) {
	return fract(sin(dot(p, vec2(12.9898, 78.233))) * 43758.5453);
}

// Hash whole tile coordinates and a clump number, independent of the camera, time and LOD.
vec3 meadow_hash(vec2 tile, float slot) {
	vec3 p = fract(vec3(tile, slot) * vec3(0.1031, 0.11369, 0.13787));
	p += dot(p, p.yzx + 19.19);
	return fract((p.xxy + p.yzz) * p.zyx);
}

void vertex() {
	vec2 at = MODEL_MATRIX[3].xz;
	ground_at = at;
	bool extended = f3d_grass.z > GRASS_NEAR_RANGE;
	float range_at = distance(at, f3d_grass.xy);
	float lod = extended ? grass_lod(range_at) : 0.0;
	float grow = extended ? long_grass_grow(range_at) : grass_grow(at);
	grow *= pieces_grow(float(INSTANCE_ID), few_pieces, range_at);
	bool retained = UV.y > 0.5;
	// Thin individual clumps at staggered distances so a ring of grass
	// doesn't all lie flat together. This seed is shared by all four corners.
	if (!retained && lod > 0.0) {
		float start = 0.68 * fract(dot(at, vec2(0.43, 0.61)) + UV.x * 0.618034);
		grow *= 1.0 - smoothstep(start, start + 0.32, lod);
	} else if (extended && UV.y > 1.5) {
		// As clumps overlap in the distance, thin every other spray. The
		// first one in each patch always survives to the range fade.
		grow *= 1.0 - smoothstep(32.0, 80.0, range_at);
	}
	rise = 0.0;
	fade = 0.0;
	level = 1.0;
	v_wilt = 0.0;
	region = vec4(0.0);
	face = vec3(0.0, 0.0, 1.0);
	vec2 size = vec2(MODEL_MATRIX[0].x, MODEL_MATRIX[2].z);  // the picture in tiles
	bool scattered = meadow.x > 0.0;
	vec4 cell;
	vec2 root;
	vec2 axis = vec2(1.0, 0.0);
	vec3 randoms = vec3(0.0);
	if (grow <= 0.0) {
		// Near chunks straddle the fade. Skip root selection and sampling for
		// the many cards there that have already given way to the coarse mesh.
		cell = vec4(0.0);
		root = vec2(0.0);
	} else if (scattered) {
		// A rotated, jittered sunflower distribution. Shift and stretch the whole patch as
		// well as the individual roots, preserving the same seed for both sides of a bunch.
		vec3 patch_seed = meadow_hash(at, 0.0);
		randoms = meadow_hash(at, UV.x + 1.0);
		float angle = UV.x * 2.399963 + patch_seed.x * 6.283185 + (randoms.x - 0.5) * 0.78;
		float radius = sqrt((UV.x + 0.5) / meadow.x) * (0.32 + 0.14 * randoms.y);
		root = (patch_seed.yz - 0.5) * 0.15 + vec2(cos(angle), sin(angle)) * radius;
		float yaw = randoms.z * 3.141593;
		axis = vec2(cos(yaw), sin(yaw));
		// UVs below are in overhead-picture units. Its height is 3/4 of the atlas.
		cell = vec4(floor(randoms.y * 4.0) * 0.25, 1.0, 0.25, 1.0 / 3.0);
	} else {
		int variant = clamp(int(INSTANCE_CUSTOM.x * variants + 0.5), 0, int(variants) - 1);
		cell = texelFetch(cells, ivec2(int(UV.x + 0.5), variant), 0);
		root = vec2(cell.x + 0.5 * cell.z, cell.y + cell.w) - 0.5;
	}
	vec2 seed = at + root * size;
	if (grow > 0.0) v_wilt = foliage_wilt_at(seed);
	float w = clamp(v_wilt, 0.0, 1.0);
	// Distance-based density: further out fewer clumps stand, each dropping out at its own distance.
	float reach = distance(seed, f3d_grass.xy) / clamp(f3d_grass.z, 1.0, GRASS_NEAR_RANGE);
	float keep = mix(1.0, sparse_frac, smoothstep(dense_frac, 1.0, reach)) * mix(1.0, 0.52, w);
	if (retained) keep = mix(keep, 1.08, lod);
	float r0 = scattered ? fract(randoms.x * 11.51 + randoms.z) : carpet_hash(seed + 1.93);
	// The clump's root tile (one mask read; the four corners' reads it replaces only caught a clump
	// leaning a tile over concrete or a building, and cost five reads a vertex).
	bool blocked = clip_ground > 0.5 && grow > 0.0 && cell.z > 0.0 && decor_blocked(seed);
	if (grow <= 0.0 || cell.z <= 0.0 || r0 > keep || blocked) {
		VERTEX = vec3(0.0);  // past the range, thinned out, an empty slot or by a building: nothing to rasterise
	} else {
		float s = VERTEX.x;  // across the card, 0 to 1
		float t = VERTEX.y;  // down the picture, 0 the cell's north edge, 1 its southern (the root)
		bool crossed = VERTEX.z > 0.5;
		float across = (s - 0.5) * cell.z * size.x;
		float d = (1.0 - t) * cell.w * size.y;  // tiles north of the root in the flat picture
		vec3 variation = scattered ? fract(randoms.zxy * vec3(7.27, 5.31, 3.41)) :
			vec3(carpet_hash(seed), carpet_hash(seed + 7.31), carpet_hash(seed + 3.17));
		float r1 = variation.x;
		float r2 = variation.y;
		float r3 = variation.z;
		if (scattered) {
			across = (s - 0.5) * (meadow.x > 8.0 ? 0.78 : 0.59) * (0.76 + 0.46 * r2);
			d = (1.0 - t) * meadow.y;
		}
		// One wider spray replaces a cross. Turn the surviving card towards the
		// camera without moving its roots. The distant pass uses no wind texture.
		if (lod > 0.0 && retained) {
			// Fold towards the nearer end of the span. Mixing opposite axes
			// directly would give every west-facing patch zero width halfway.
			vec2 right = INV_VIEW_MATRIX[0].xz;
			if (dot(axis, right) < 0.0) right = -right;
			axis = normalize(mix(axis, right, lod));
			across *= 1.0 + 0.80 * lod;
		}
		// A clump about to drop out lies down first, so none pops.
		float g = grow * smoothstep(0.0, 0.08, keep - r0);
		float h = d / RAY_SOUTH * stretch * (0.75 + 0.5 * r1) * g * mix(1.0, 0.32, w);
		vec2 perpendicular = vec2(-axis.y, axis.x);
		vec2 off = (crossed ? perpendicular : axis) * across;
		off.y -= d * (1.0 - g);  // lying back onto its place in the picture
		if (w > 0.001) {
			off += (vec2(r2, r3) - 0.5) * mix(0.5, 1.60, w) * max(h, 0.05 * w) * (1.0 - t);  // wilted: lying over
		} else {
			off += (vec2(r2, r3) - 0.5) * 0.5 * h;  // each clump leans its own way a little
		}
		if (f3d_grass_wind > 0.5 && lod < 1.0) {
			// Gusts from the noise drifting over the meadow, mostly with the wind's way, a flutter on top.
			vec2 p = seed * WIND_SCALE + TIME * WIND_DRIFT;
			float gust = textureLod(wind_noise, p, 0.0).r;
			float cross_gust = textureLod(wind_noise, p * 1.7 + vec2(0.37, 0.71), 0.0).r - 0.5;
			vec2 way = normalize(WIND_DRIFT);
			vec2 push = way * gust + vec2(-way.y, way.x) * 0.8 * cross_gust;
			push += 0.15 * vec2(sin(TIME * 4.1 + r1 * 6.28), cos(TIME * 3.3 + r2 * 6.28));
			off += push * WIND_BEND * mix(1.0, 0.22, w) * h * (1.0 - t) * (1.0 - lod);
		}
		if (lod > 0.0 && f3d_grass_wind > 0.5) {
			off.x += sin(dot(seed, vec2(0.39, 0.22)) + TIME * 1.6) * 0.1 * h * lod;
		}
		// The base of the painted blades is at 88% down the sprite. Remove the flat
		// decal's render offset and bury that transparent margin, even on short grass.
		float base_y = scattered ? -MODEL_MATRIX[3].y - 0.15 * meadow.y * g : 0.004;
		VERTEX = vec3(root.x + off.x / size.x, h + base_y, root.y + off.y / size.y);
		rise = 1.0 - t;
		fade = g;
		vec2 facing = crossed ? axis : perpendicular;
		// A tuft curves around its roots. Use the same colour seed on both
		// halves and taper the arc as the distant single card takes over.
		float ripe = 0.0;
		if (scattered) {
			facing += (crossed ? perpendicular : axis) * (s - 0.5) * (1.0 - lod);
			ripe = (r3 - 0.5) * (1.0 - t);
		}
		face = vec3(facing.x, ripe, facing.y);
		float u = crossed ? 1.0 - s : s;
		vec2 q = vec2(cell.x + u * cell.z, cell.y + t * cell.w);
		UV = vec2(INSTANCE_CUSTOM.x + q.x * INSTANCE_CUSTOM.y, q.y * INSTANCE_CUSTOM.z);
		region = vec4(INSTANCE_CUSTOM.x + cell.x * INSTANCE_CUSTOM.y, cell.y * INSTANCE_CUSTOM.z,
			INSTANCE_CUSTOM.x + (cell.x + cell.z) * INSTANCE_CUSTOM.y, (cell.y + cell.w) * INSTANCE_CUSTOM.z);
		level = ground_n((MODEL_MATRIX * vec4(VERTEX, 1.0)).xz).y;
		ground_at = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xz;
		VERTEX = ground_lift(VERTEX, MODEL_MATRIX);
	}
}

void fragment() {
	vec2 half_texel = 0.5 / vec2(textureSize(atlas, 0));
	vec4 c = texture(atlas, clamp(UV, region.xy + half_texel, region.zw - half_texel));
	// The pictures' baked shadows are pure black; they stay on the ground with the flat picture. The
	// plant itself is never that dark.
	float blade = c.a * smoothstep(0.002, 0.016, max(c.r, max(c.g, c.b))) * mix(1.0, 0.80, clamp(v_wilt, 0.0, 1.0));
	// A clear root beside a rail can still lean across its sleepers. Clip
	// the displaced span, including the wider camera-facing distant cards.
	if (clip_ground > 0.5 && decor_blocked(ground_at)) blade = 0.0;
	// Darker at the root, a little lighter at the tips: the height reads from any angle.
	vec3 tint = vec3(1.0) + face.y * vec3(0.29, 0.06, -0.17);
	ALBEDO = wilt_plant_albedo(c.rgb * picture_gain * tint * mix(0.65, 1.12, clamp(rise, 0.0, 1.0)), v_wilt, ground_at);
	EMISSION = lamp_light_emission(ALBEDO, ground_at, rise * 0.35, 0.9);
	// Bent up: lit nearly as the ground is, with a little of the card's own facing, on either side.
	vec3 n = vec3(face.x, 0.0, face.z) * (FRONT_FACING ? 1.0 : -1.0);
	NORMAL = normalize((VIEW_MATRIX * vec4(normalize(mix(n, vec3(0.0, 1.0, 0.0), 0.8)), 0.0)).xyz);
	// Lying back or on steep ground the blades thin out under the cut, rather than fading.
	ALPHA = blade * smoothstep(0.0, 0.5, fade) * smoothstep(0.75, 0.9, level);
	ALPHA_SCISSOR_THRESHOLD = 0.35;
	// Alpha to coverage with MSAA: thin blades' edges spread over the pixel's samples instead of
	// switching on or off, so they shimmer less as the camera moves.
	ALPHA_ANTIALIASING_EDGE = 0.35;
	ALPHA_TEXTURE_COORDINATE = UV * vec2(textureSize(atlas, 0));
}
