// Land tiles and the banks down to the water: everything terrain.gdshader (interior ground) and
// terrain_shore.gdshader (the coast) share. terrain_shore.gdshader defines TERRAIN_SHORE before including this.
//
// With a Factorio install (`textured`): each tile shows its variant of Factorio's own tile picture
// (a layer of `tiles`, slot in UV; see terrain_textures.gd), and up to three higher neighbouring
// tile types spread over its edges with a ragged, noisy mask, like Factorio's transitions. CUSTOM0
// = (own layer or -1, lower spreading layer, upper spreading layer, mask A + 256 * mask B + 65536 * curb).
// For a four-material corner, bits 7+ of Y and Z hold layer C + 1 and its mask respectively.
// C is the lowest priority. The legacy two-layer format needs no extra decode. The
// masks being which of the 8 neighbours carry that type (bits: E W S N SE SW NE NW). CUSTOM1.x is
// the same kind of mask for water neighbours (a wet rim along the bank), CUSTOM1.z 1 on a player's
// floor (smoother than natural ground). COLOR tints the texture. CUSTOM1.y of a tile's top also holds, with raised
// paving borders alone, 4 * the mask of its higher paved neighbours + 1024 * its own rank (terrain_mesher_native.h).
//
// Without (or for a tile with no picture): the tile's map colour (COLOR) broken up by
// world-space noise, so any tile type gets detail without a texture.
//
// Why two shaders: the coast is cut back with `discard` (a wet rim, the shelf under the land, the shelf
// over the water). A shader that can discard cannot use hardware early depth, and its depth pre-pass has
// to run the whole fragment shader to know what is cut. About 98% of the ground never touches the coast, so
// terrain_mesher.gd puts the coast's quads in a surface of their own (TerrainMesher.shore, drawn with
// terrain_shore.gdshader) and everything else here has no `discard` at all. --terrain-opt=old: one
// surface and the single terrain_old.gdshader (with the original value noise) for all of it.
//
// The noise is worked out where it is used and no earlier: a textured tile's albedo needs one octave, its
// bump one gradient (the two a bare tile's grit needs are only worked out there), a transition's ragged edge
// two octaves. (Measured: reading it from a noise texture instead cost more than the arithmetic.)

#include "res://shaders/noise.gdshaderinc"
#include "res://shaders/ground_height.gdshaderinc"
#define LAMP_ON_GROUND
#include "res://shaders/lamp_light.gdshaderinc"
#include "res://shaders/picture_gain.gdshaderinc"
#include "res://shaders/decor_mask.gdshaderinc"
#include "res://shaders/decorative_grass.gdshaderinc"
#include "res://shaders/weather_surface.gdshaderinc"
#include "res://shaders/paving_border.gdshaderinc"
#include "res://shaders/shore_bank.gdshaderinc"

uniform float detail = 1.0;
uniform float bump = 1.0;
// How dark the joins between tiles are. Kept faint: Factorio's ground has no visible grid, but a
// hint of one helps read distances in 3D. Not drawn on textured ground, whose variants show it.
uniform float tile_edge = 0.04;
// How much of SSAO darkens the ground's direct (sun) light (Godot's AO_LIGHT_AFFECT; SSAO always
// darkens its ambient light). The ground's own occlusion is only its picture's crevices (`crevice`).
uniform float ssao_on_sunlight = 0.85;

// The look's share of the ground's specular (looks.gd "ground_specular"): the sky's reflection on
// the ground is what washed its colours out, so the Factorio look leaves it out.
global uniform float f3d_look_ground_specular;
// The look's share of SSAO and the ground's crevices on its sunlight (looks.gd "ao_direct"; 1: ssao_on_sunlight).
global uniform float f3d_look_ao_direct;
uniform bool textured = false;
// The chunk's baked flat decoratives (decoratives.gd, decor_sheet_baker.gd) drawn into the ground itself
// instead of a blended sheet over it: a surface of the chunk's own material (chunk_view.gd
// set_decor_sheet). The sheet is the chunk's 32 x 32 tiles, straight alpha, sRGB colour; it is skipped
// where `has_decor_sheet` is off (no sheet, out of Decoratives' range, behind the camera) or the
// `f3d_decor_composite_on` global is 0 (Settings > Decoratives off). --decor-composite=off: sheets over the
// ground, as before.
global uniform float f3d_decor_composite_on;
uniform bool has_decor_sheet = false;
uniform sampler2D decor_sheet : source_color, filter_linear_mipmap_anisotropic, repeat_disable;
uniform vec2 decor_chunk_origin = vec2(0.0);  // the chunk's north-west corner, world tiles
uniform float decor_raised_shade = 0.0;  // how much darker the pictures lie under their raised 3D grass
// (Repeating: the filter reads over the edge of a slot into the next one, at the layer's own edge into the opposite one.
// Every slot holds this ground with the border its variants share, so tiles join without a line. Held half a texel
// inside its slot, each tile ended in a hard step, seen close up.)
uniform sampler2DArray tiles : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
// Per layer: first slot row, variant width and height in tiles, variant count.
uniform vec4 tile_info[96];  // terrain_textures.gd MAX_LAYERS
// Companion linear PBR maps packed per active PBR tile: RG = XY normal, B = roughness, A = height.
uniform bool has_tile_pbr = false;
uniform sampler2DArray tiles_pbr : filter_linear_mipmap_anisotropic, repeat_enable;
// Per albedo layer: (pbr_layer or -1, flags: 1=normal 2=height 4=roughness, normal_strength, height_strength)
uniform vec4 tile_pbr[96];
uniform float pbr_normal_scale = 0.75;
uniform float pbr_parallax = 0.025;
uniform bool tile_finish = true;
// Factorio shows its tile pictures unlit; under this scene's sun and sky they come out brighter,
// so they are toned down to match (the models' sprites use the same 0.8).
uniform float texture_gain = PICTURE_GAIN;  // picture_gain.gdshaderinc: the decoratives' too
uniform vec4 tile_edge_tint[96];  // Factorio's tint of a coloured floor, for the border round it; a 0: not said
// How far (in tiles) a higher tile's edge reaches into its neighbour, and how soft it is.
uniform float reach = 0.4;
uniform float softness = 0.07;
uniform float raggedness = 1.0;
// Natural ground fades over its neighbour across most of a tile, as Factorio's transition masks do
// (base/graphics/terrain/masks: half is left 0.52 tile in for the dirts' transition-1, 0.66 for the grasses' -3, 0.61
// for the sands' -4; the pair below is at most 0.09 off any of the three, on average). --ground-edges=old: the line above, `softness` wide.
uniform bool soft_edges = true;
// --shore-corners=old: the shelf over the water cut by the rounded distance, as before (Q4).
uniform bool shore_corners_old = false;

// How rough the ground is: natural ground fully matte, so the sky and a low sun don't glaze it
// (owner's I8), a player's floor (concrete, paths) a little smoother, with some sheen.
uniform float ground_roughness = 1.0;
uniform float floor_roughness = 0.8;
uniform float ground_specular = 0.15;
uniform float floor_specular = 0.3;
// Each tile's own roughness and specular by family (terrain_textures.gd SURFACES, CUSTOM1.w); off
// (--ground-rough=off) the two values above. surface_roughness_add shifts every tile's roughness (the
// debug menu's Lighting slider "Ground roughness").
uniform bool per_tile_surface = true;
uniform float surface_roughness_add = 0.0;
// The tile picture's brightness as height (tiles per unit of linear luminance): its stones and
// clods tilt the normal. Floors get floor_relief of it (concrete's joints and pits, not rubble).
uniform float relief_height = 0.03;
uniform float floor_relief = 0.4;
// Micro-shadowing: how much darker a pixel in the picture's crevices gets, sky light and (through
// AO_LIGHT_AFFECT) sunlight both. Godot takes the darker of this and SSAO, so round buildings,
// where SSAO is darker, nothing changes.
uniform float crevice = 0.3;
// The relief and crevices at all (visuals.gd set_ground_relief: off at Level of detail Low), and
// whether they stop where the mipmaps have already blurred them away (RELIEF_SHARP, RELIEF_GONE).
uniform bool ground_relief = true;
uniform bool relief_fades = true;
// EXPERIMENT (exp/brick-depth): stone path's bricks given depth from Factorio's own picture. Height = the
// picture's brightness against its neighbourhood (dark grout sunk, light stones raised), stepped through along the
// view (parallax occlusion), with the sun's shadow from the stones into the grout and a normal from the height.
uniform bool brick_depth = true;
// X is height range in tiles. Negative selects an authored, seamless height field (absolute
// magnitude) with Y the height anchored at the ground plane. Zero disables tracing.
// Positive uses brightness-based POM. For the latter Y is the
// brightness / neighbourhood at or under which it is lowest, z at or over which highest, w the material block's
// size in tiles (concrete's) or 0 for the variant rows' 4 / 2 / 1.
uniform vec4 tile_depth[96];
// Per layer: x encoded height source layer (0: own layer, >0: layer index + 1, <0: skip POM),
// y sampling profile (0 broad, 1 crisp, 2 concrete, 3 fitted slab atlas), z apparent paving thickness,
// w soil (+1), cobbles (-1), orbital steel (-2) or ordinary (0).
uniform vec4 tile_depth_src[96];
uniform float depth_scale = 1.0;
uniform float brick_normal = 1.0;
uniform float brick_shadow = 0.6;
uniform float brick_ao = 0.6;
// Shadow and AO strength grow with the tile's depth up to this depth (stone path 0.045); 0 = full strength at any depth.
uniform float depth_ref = 0.045;
global uniform vec3 f3d_exp_sun_dir;

const vec2 SLOT = vec2(1.0 / 32.0, 1.0 / 16.0);
// One texel of a tile picture, in tiles (terrain_textures.gd: 64 pixels a tile).
const float RELIEF_TEXEL = 1.0 / 64.0;
// The picture's texels a pixel covers (along its finer direction) where the relief starts to fade and
// where it is gone. Its slope is two neighbouring texels' difference: once a pixel spans a few texels
// the mip it reads has averaged them, so the slope and the crevices are nearly flat anyway, and the
// three extra reads (paid again in the depth pre-pass with SSAO) are skipped there. Faded, not cut, so
// no line shows across the ground where they stop.
const float RELIEF_SHARP = 1.5;
const float RELIEF_GONE = 3.0;

float luma(vec3 c) {
	return dot(c, vec3(0.2126, 0.7152, 0.0722));
}

float brick_height(int layer, vec2 uvq, float lod, float lo, float hi, float lod_bias) {
	float l = luma(textureLod(tiles, vec3(uvq, float(layer)), max(lod + lod_bias, 0.0)).rgb);
	float a = luma(textureLod(tiles, vec3(uvq, float(layer)), max(lod + 2.5, 3.2)).rgb);
	return smoothstep(lo, hi, l / max(a, 0.002));
}

// A place past the edge of its variant block (n tiles, `at` in tiles), read at the block's opposite edge: Factorio's
// variants of one ground share their border, so that is what lies there whichever variant is next.
vec2 block_wrap(vec2 at, float n) {
	return at - n * floor(at / n);
}

varying vec3 world_pos;
varying vec3 world_normal;
varying flat vec4 layers;
varying flat vec4 masks;
varying flat vec2 tile_origin;
// The hills' slope here (ground_height.gdshaderinc), world space; straight up on flat ground.
varying vec3 hill_normal;
// How near a cliff the ground is, 0-1 (ground_height.gdshaderinc's third channel, from an add-on such as
// Terrain Elevation), times |f3d_cliff_tint|: bare rock and dirt there (--cliff-ground-tint=off: 0; negative,
// --cliff-scree-look=old: the even band, not ragged).
varying float cliff_near;
global uniform float f3d_cliff_tint;
// Factorio's cliffs' lower layer (the scree at their foot): its mean colour #61492f, linear.
const vec3 CLIFF_SCREE = vec3(0.120, 0.0666, 0.0284);

#ifdef TERRAIN_SHORE
// On CUSTOM1.x: the quad lies on a water tile and the mask is of its land neighbours (shore_bank.gdshaderinc,
// "the filled shore"); without it a land tile's mask of water neighbours, or an old shelf over the water.
const int SHORE_FILL = 256;
// From this bit on the same: paving laid over natural ground there, only as far as its own tiles' shore (their mask).
const int SHORE_PART = 9;

// One land tile's smooth_distance (above) at `g`, a point in that tile's own frame (0-1 inside it, past
// 0 or 1 outside), with water on the sides named; negative outside the tile on a side with water.
float shore_land_distance(vec2 g, bool n, bool s, bool w, bool e) {
	float d = 9.0;
	float k = 0.45;
	if (e) d = smin(d, 1.0 - g.x, k);
	if (w) d = smin(d, g.x, k);
	if (s) d = smin(d, 1.0 - g.y, k);
	if (n) d = smin(d, g.y, k);
	return d;
}

// How far a point of a water tile is from the land, as the land tiles round it measure it (their
// smooth_distance carried over their edge, the nearest of them), so the shelf over the water and the
// land's own cut meet in one line on every edge and rounded corner (Q4). `land`: the water tile's land
// neighbours (E W S N SE SW NE NW); a land neighbour's water sides are the ones this tile sees.
float shore_water_distance(int land, vec2 f) {
	bool le = (land & 1) != 0;
	bool lw = (land & 2) != 0;
	bool ls = (land & 4) != 0;
	bool ln = (land & 8) != 0;
	bool lse = (land & 16) != 0;
	bool lsw = (land & 32) != 0;
	bool lne = (land & 64) != 0;
	bool lnw = (land & 128) != 0;
	float t = 9.0;
	if (ls) t = min(t, -shore_land_distance(f - vec2(0.0, 1.0), true, false, !lsw, !lse));
	if (ln) t = min(t, -shore_land_distance(f - vec2(0.0, -1.0), false, true, !lnw, !lne));
	if (le) t = min(t, -shore_land_distance(f - vec2(1.0, 0.0), !lne, !lse, true, false));
	if (lw) t = min(t, -shore_land_distance(f - vec2(-1.0, 0.0), !lnw, !lsw, false, true));
	// A diagonal neighbour only by its corner, where both its sides towards this tile are water (a land side
	// neighbour carries the line of a side they share).
	if (lse && !le && !ls) t = min(t, -shore_land_distance(f - vec2(1.0, 1.0), !le, false, !ls, false));
	if (lsw && !lw && !ls) t = min(t, -shore_land_distance(f - vec2(-1.0, 1.0), !lw, false, false, !ls));
	if (lne && !le && !ln) t = min(t, -shore_land_distance(f - vec2(1.0, -1.0), false, !le, !ln, false));
	if (lnw && !lw && !ln) t = min(t, -shore_land_distance(f - vec2(-1.0, -1.0), false, !lw, false, !ln));
	return t;
}
#endif

// A floor's border has the floor's tint.
vec3 border_paint_tint(int layer) {
	return layer >= 0 && tile_edge_tint[layer].a > 0.5 ? tile_edge_tint[layer].rgb : vec3(1.0);
}

void vertex() {
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	world_normal = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
	layers = CUSTOM0;
	masks = CUSTOM1;
	tile_origin = UV2;
	// Hills: the vertex lifted by the ground under it. world_pos stays flat, so the tile pictures,
	// noise and banks are worked out as before.
	hill_normal = ground_n(world_pos.xz);
#ifdef TERRAIN_SHORE
	int vkind = int(round(CUSTOM1.y)) & 3;
	int wet_mask = int(round(CUSTOM1.x));
	if (!shore_bank_old && vkind == 2) {
		// SHELF_OVER_WATER stays flush at SHELF_Y above flat water.
	} else if ((wet_mask & SHORE_FILL) != 0) {
		// The land drawn over a water tile's edge: level with the land tile there, down to the shelf at the shore.
		vec2 f_v = clamp(world_pos.xz - tile_origin, 0.0, 1.0);
		vec3 bank = shore_fill_bank(wet_mask, world_pos.xz, f_v);
		VERTEX.y = bank.x - (vkind == 1 ? 0.002 : 0.0) + ((wet_mask >> SHORE_PART) != 0 ? 0.002 : 0.0);
		VERTEX = mix(VERTEX, ground_lift(VERTEX, MODEL_MATRIX), bank.y);
	} else if (!shore_bank_old && wet_mask != 0 && (vkind == 0 || vkind == 1)) {
		// Keep shore land (vkind 0) and wet shelf (vkind 1) geometrically continuous down to
		// SHELF_Y (-0.19) and mask ground_lift equally on water-touching corners (Q4).
		vec2 f_v = clamp(world_pos.xz - tile_origin, 0.0, 1.0);
		vec3 bank = shore_bank(wet_mask, world_pos.xz, f_v);
		VERTEX.y = (vkind == 1) ? (bank.x - 0.002 * (1.0 - smoothstep(-0.01, 0.0, bank.z))) : bank.x;
		VERTEX = mix(VERTEX, ground_lift(VERTEX, MODEL_MATRIX), bank.y);
	} else {
		VERTEX = ground_lift(VERTEX, MODEL_MATRIX);
	}
#else
	VERTEX = ground_lift(VERTEX, MODEL_MATRIX);
#endif
	cliff_near = f3d_cliff_tint != 0.0 && f3d_ground_on > 0.5 ? ground_cliff_near(world_pos.xz) * abs(f3d_cliff_tint) : 0.0;
}

// Distance from `f` (position in the tile) to the nearest neighbour named in `mask`.
float mask_distance(int mask, vec2 f) {
	float d = 9.0;
	if ((mask & 1) != 0) d = min(d, 1.0 - f.x);
	if ((mask & 2) != 0) d = min(d, f.x);
	if ((mask & 4) != 0) d = min(d, 1.0 - f.y);
	if ((mask & 8) != 0) d = min(d, f.y);
	if ((mask & 16) != 0) d = min(d, length(1.0 - f));
	if ((mask & 32) != 0) d = min(d, length(vec2(f.x, 1.0 - f.y)));
	if ((mask & 64) != 0) d = min(d, length(vec2(1.0 - f.x, f.y)));
	if ((mask & 128) != 0) d = min(d, length(f));
	return d;
}

// `soft_edges`: tiles from the higher ground where it starts to thin and where it is gone, and how much of the
// ragged offset is left in it.
const float SOFT_FULL = 0.12;
const float SOFT_GONE = 1.03;
const float SOFT_RAGGED = 0.5;

// How much of a higher neighbour shows d tiles from it, with the ragged offset n. Always all
// of it at the shared edge and none a tile away, so it joins up with the tiles on either side.
float spread_weight(float d, float n, bool soft) {
	float wgt = soft ? 1.0 - smoothstep(SOFT_FULL, SOFT_GONE, d + SOFT_RAGGED * n) :
		1.0 - smoothstep(reach - softness, reach + softness, d + n);
	wgt = max(wgt, 1.0 - smoothstep(0.0, 0.08, d));
	return wgt * (1.0 - smoothstep(0.85, 0.98, d));
}

// The paved top stays at the factory's contact plane. Project the thickness down from its
// exposed sides, so the wall widens towards a low camera. The same world-space noise on
// both sides of a chunk boundary breaks up the stone lip. XY slope, Z wall, W light.
vec4 paving_lip(int sides, vec2 f, vec2 w, vec3 to_eye, float rise, float pixel,
		vec2 paving_profile, out vec3 side_sample) {
	side_sample = vec3(0.0);
	vec2 outward = step(vec2(0.5), f) * 2.0 - 1.0;
	vec2 d = min(f, 1.0 - f);
	bool x_side = (sides & (outward.x > 0.0 ? 1 : 2)) != 0;
	bool y_side = (sides & (outward.y > 0.0 ? 4 : 8)) != 0;
	// At an inside corner both direct neighbours are paved. The diagonal soil still
	// exposes a wedge where the ray passes through both edges before it reaches the top.
	bool inside = !x_side && !y_side;
	int diagonal = outward.y > 0.0 ? (outward.x > 0.0 ? 16 : 32) : (outward.x > 0.0 ? 64 : 128);
	if (inside && (sides & diagonal) == 0) return vec4(0.0, 0.0, 0.0, 1.0);
	if (!inside && !x_side) d.x = 1.0;
	if (!inside && !y_side) d.y = 1.0;
	float foot = inside ? max(d.x, d.y) : min(d.x, d.y);
	if (foot > 0.30) return vec4(0.0, 0.0, 0.0, 1.0);
	float stone = paving_profile.y;
	float wear = vnoise(w * 11.0) - 0.5;
	float crown = smoothstep(0.08, 0.78, paving_profile.x);
	float height = rise * mix(1.0 + 0.09 * wear, 0.43 + 0.63 * crown + 0.29 * wear, stone);
	vec2 shift = height * clamp(to_eye.xz / max(to_eye.y, 0.24), vec2(-3.0), vec2(3.0));
	vec2 wall = max(outward * shift, vec2(0.0));
	vec2 edge = d - wall;
	float dist = inside ? max(edge.x, edge.y) : min(edge.x, edge.y);
	float bevel = mix(0.014, 0.026, stone);
	float aa = clamp(0.6 * pixel, 0.004, 0.025);
	float side = 1.0 - smoothstep(-aa, aa, dist);
	float roll = 1.0 - smoothstep(-aa, bevel + aa, dist);
	float contact = 1.0 - smoothstep(0.0, 0.023 + aa, foot);
	// Select the first crossing for an outside corner, the last crossing for an inside
	// corner. Sample a shallow bevel, keeping the stone's tangent detail around the heel.
	vec2 crossing = d / max(wall, vec2(aa));
	float x = smoothstep(-0.08, 0.08, crossing.y - crossing.x);
	if (inside) x = 1.0 - x;
	else if (!x_side || !y_side) x = x_side ? 1.0 : 0.0;
	vec2 normal_xz = outward * vec2(x, 1.0 - x);
	float rise_fraction = clamp(mix(crossing.y, crossing.x, x), 0.0, 1.0);
	vec2 sample_f = f - 0.68 * shift * (1.0 - rise_fraction);
	side_sample.xy = (sample_f - f) * SLOT;
	// Use the actual slab height under the paint. Soil reaches farther into
	// open joints than across a block face, with wear continuous across chunks.
	float weather = 0.60 + 0.80 * vnoise(w * 3.5) + 0.46 * wear;
	float joint = 1.0 - crown;
	float apron = 0.077 + 0.142 * joint;
	if (stone == 0.0) {
		// Broad pockets of encroaching earth break up a long, straight slab run.
		apron = paving_profile.x < 0.0 ? 0.036 : 0.066 + 0.17 * vnoise(w * 1.6) + 0.15 * joint;
	}
	side_sample.z = min(0.29, apron * weather + aa);
	float light = (1.0 - 0.38 * contact) * (1.0 - side * (0.13 - 0.15 * wear));
	light += 0.10 * (roll - side);
	return vec4(-normal_xz * (0.64 * roll + 0.78 * side), side, light);
}

// A long coping block and a short key meet once per tile. Use the nearest
// exposed axis at outer corners, the farther axis for a diagonal-only return.
// The projected outer face grows at low angles while the factory plane stays level.
// xy = slope, z = linear stone value, w = coverage including its contact shadow.
vec4 concrete_curb(int sides, vec2 f, vec2 w, vec3 eye, float pixel) {
	vec2 d = min(f, 1.0 - f);
	if (min(d.x, d.y) > 0.32) return vec4(0.0);
	vec2 outward = step(vec2(0.5), f) * 2.0 - 1.0;
	bool x_side = (sides & (outward.x > 0.0 ? 1 : 2)) != 0;
	bool y_side = (sides & (outward.y > 0.0 ? 4 : 8)) != 0;
	bool inside = !x_side && !y_side;
	int diagonal = outward.y > 0.0 ? (outward.x > 0.0 ? 16 : 32) : (outward.x > 0.0 ? 64 : 128);
	if (inside && (sides & diagonal) == 0) return vec4(0.0);
	bool across = inside ? d.x > d.y : x_side && (!y_side || d.x < d.y);
	vec2 axis = across ? vec2(outward.x, 0.0) : vec2(0.0, outward.y);
	float foot = across ? d.x : d.y;
	if (foot > 0.32) return vec4(0.0);
	float aa = clamp(0.55 * pixel, 0.003, 0.035);
	float view = dot(eye.xz, axis) * hill_normal.y / max(dot(eye, hill_normal), 0.30);
	float wall = 0.022 + 0.032 * clamp(view, 0.0, 3.0);
	float along = across ? w.y : w.x;
	float grain = vnoise(w * 53.0) - 0.5;
	float wear = vnoise(w * 11.0) - 0.5;
	float t = foot - wall + 0.011 * wear + 0.005 * grain;
	float width = 0.132;
	float coverage = 1.0 - smoothstep(width + 0.007 - aa, width + 0.027 + aa, t);
	float outer = 1.0 - smoothstep(-aa, 0.014 + aa, t);
	float inner = smoothstep(width - 0.016 - aa, width + aa, t);
	float u = fract(along + 0.08 + 0.007 * wear);
	float gap = min(min(u, 1.0 - u), abs(u - 0.16));
	// A corner uses a single mitred cap instead of two clipped half keys.
	if (inside || (x_side && y_side)) gap = abs((across ? d.y : d.x) - 0.20);
	float joint = (1.0 - smoothstep(0.004, 0.013 + aa, gap)) * min(1.0, 0.012 / aa);
	float heel = smoothstep(0.0, 0.017 + aa, foot);
	float tone = 0.194 + 0.066 * wear + 0.094 * grain - 0.024 * (1.0 - step(0.16, u));
	tone *= (1.0 - 0.67 * joint) * (1.0 - 0.71 * inner) * (1.0 - 0.54 * outer) * (0.33 + 0.67 * heel);
	float slope = 0.57 * inner - 0.90 * outer;
	return vec4(axis * slope, tone, coverage);
}

// A layer's texture at a world position, for where it spreads beyond its own tiles: the variant
// for each block of the world from a hash, so it doesn't repeat every few tiles.
vec2 layer_uv(int layer, vec2 w) {
	vec4 info = tile_info[layer];
	vec2 size = max(info.yz, vec2(1.0));
	vec2 block = floor(w / size);
	float v = floor(hash12(block + float(layer) * 37.0) * max(info.w, 1.0));
	float per_row = floor(32.0 / size.x);
	vec2 slot = vec2(mod(v, per_row) * size.x, info.x + floor(v / per_row) * size.y);
	return (slot + (w - block * size)) * SLOT;
}

// Trace above and below the median slab level so the high edge hides the low one.
// Both painted and unpainted surfaces walk the same height field.
vec2 trace_relief(int idx, vec2 uv, float depth, float anchor, vec4 ray) {
	if (ray.z <= 0.0 || dot(ray.xy, ray.xy) < 0.0025) return uv;
	vec2 offset = ray.xy * (depth * ray.z) * SLOT;
	// Stop at the first surface crossing, then interpolate between the last two samples.
	// At grazing angles the projected trace is longer. Cap both its travel and sample cost.
	// Walk by projected texel length. A shallow plate needs fewer reads
	// than deep, broken ground at the same camera angle.
	float travel = length(ray.xy) * depth * ray.z / RELIEF_TEXEL;
	float steps = tile_finish ? clamp(ceil(3.0 + travel * 1.25), 4.0, 9.0) :
		mix(4.0, 9.0, min(1.0, length(ray.xy) * 0.4));
	float stride = 1.0 / steps;
	float z = 1.0;
	float gap = 1.0;
	for (int i = 0; i <= 9; i++) {
		vec2 at = uv + offset * (z - anchor);
		float delta = z - textureLod(tiles_pbr, vec3(at, float(idx)), ray.w).a;
		if (delta <= 0.0) {
			z = min(1.0, z + stride * (-delta) / max(gap - delta, 0.0001));
			break;
		}
		gap = delta;
		z -= stride;
	}
	return uv + offset * (z - anchor);
}

// A single repeating material is duplicated across the atlas. Start between
// two copies, so neither a tile nor the repeat clamps the ray or its mip taps.
vec2 relief_uv(int layer, int idx, vec2 w, float depth, vec4 ray, float grain, out vec2 hit) {
	vec2 size = tile_info[layer].yz;
	vec2 uv = (mod(w + 0.5 * size, size) + 0.5 * size) * SLOT;
	vec2 at = trace_relief(idx, uv, depth, tile_depth[layer].y, ray);
	hit = w + (at - uv) / SLOT;
	// A mild S-curve on the interpolation weights sharpens small facets
	// during magnification. Keep the actual height trace linear and unwarped.
	if (grain > 0.0) {
		vec2 pixel = SLOT * RELIEF_TEXEL;
		vec2 f = fract(at / pixel - 0.5);
		at += (f * f * (3.0 - 2.0 * f) - f) * pixel * (0.58 * grain);
	}
	return at;
}

// Resolve grains smaller than the 64 texels per tile only at close range.
// The unwrapped POM hit keeps the finish fixed to the stone while orbiting.
// Low, rough recesses hold dust, exposed grains catch a sharper glint.
void surface_grain(vec2 hit, float amount, float scale, inout vec3 colour, inout vec4 ps) {
	if (amount <= 0.0) return;
	const mat2 turn = mat2(vec2(0.8, 0.6), vec2(-0.6, 0.8));
	vec3 grit = noised(turn * hit * 87.0);
	float strength = amount * min(scale, 1.0) * mix(0.45, 1.0, smoothstep(0.36, 0.88, ps.b));
	vec2 slope = grit.yz * turn;
	if (amount > 0.78) {
		// Scattered bright grains and tiny pits appear only inside the
		// closest mip. Rotate the second octave to avoid a regular weave.
		vec3 fine = noised(hit * turn * 157.0);
		float fade = smoothstep(0.78, 1.0, amount);
		grit.x += (fine.x - 0.5) * fade * 0.88;
		slope += (turn * fine.yz) * fade * 0.82;
	}
	float grain = (grit.x - 0.5) * strength;
	colour *= 1.0 + 0.54 * grain;
	ps.rg += slope * vec2(-0.092, 0.092) * strength;
	ps.b = clamp(ps.b - 0.19 * grain, 0.04, 1.0);
}

// Grazing sunlight catches the far side of a stone. Probe a short distance up the
// light ray, independent of the viewing angle, with a bias against self-shadow acne.
float relief_light(int idx, vec2 uv, float h, float depth, vec4 ray) {
	vec3 sun = f3d_exp_sun_dir;
	float up = dot(sun, hill_normal);
	if (ray.z <= 0.0 || up <= 0.025 || dot(sun.xz, sun.xz) < 0.01) return 1.0;
	vec2 stride = sun.xz * (hill_normal.y * depth / max(up, 0.18)) * SLOT;
	float horizon = 0.0;
	for (int i = 1; i <= 3; i++) {
		float lift = float(i * (i + 1)) * 0.044;
		float blocker = textureLod(tiles_pbr, vec3(uv + stride * lift, float(idx)), ray.w).a;
		horizon = max(horizon, blocker - h - lift);
	}
	return 1.0 - 0.46 * ray.z * smoothstep(0.025, 0.18, horizon) * smoothstep(0.025, 0.2, up);
}

// Keep the same colour, height, normals and contact shading when a material crosses
// into a neighbour's transition mask. XY slope, Z roughness, W roughness weight.
struct GroundFootprint {
	vec2 dx;
	vec2 dy;
	vec4 ray;
	float sharp;
	float tint;
	float ragged;
	float soil_reach;
	float grain;
	bool soft;
};

float spread_layer(int layer, float d, vec2 w, GroundFootprint ground,
		inout vec3 colour, inout vec4 surface, inout float cavity) {
	vec2 dx = ground.dx;
	vec2 dy = ground.dy;
	vec4 ray = ground.ray;
	float sharp = ground.sharp;
	bool joint = tile_depth_src[layer].z > 0.0;
	float weight;
	if (joint) {
		weight = d < 0.12 ? ray.z : 0.0;
	} else if (ground.soil_reach >= 0.0) {
		if (d >= ground.soil_reach) return 0.0;
		weight = (1.0 - smoothstep(0.0, ground.soil_reach, d)) * sharp;
	} else {
		weight = spread_weight(d, ground.ragged, ground.soft);
	}
	if (weight <= 0.0) return 0.0;
	vec4 pm = has_tile_pbr ? tile_pbr[layer] : vec4(-1.0);
	int idx = int(round(pm.x));
	int flags = int(round(pm.y));
	float depth = -tile_depth[layer].x;
	bool trace = idx >= 0 && depth > 0.0;
	vec2 hit = w;
	vec2 uv = trace ? relief_uv(layer, idx, w, depth, ray, ground.grain, hit) : layer_uv(layer, w);
	vec3 c = textureGrad(tiles, vec3(uv, float(layer)), dx * SLOT, dy * SLOT).rgb * texture_gain;
	if (trace) c *= ground.tint;
	float pocket = 0.0;
	if (idx >= 0) {
		vec4 ps = textureGrad(tiles_pbr, vec3(uv, float(idx)), dx * SLOT, dy * SLOT);
		if (trace && flags == 7) surface_grain(hit, ground.grain, pm.w, c, ps);
		if (joint) {
			// Let the crowns finish across the paving joint, stopping sooner in the
			// mortar. Use the actual parallax hit to keep the rounded profile in view.
			float crown = smoothstep(0.14, 0.84, ps.a);
			float reach_stone = 0.021 + 0.074 * crown;
			float bevel = smoothstep(reach_stone - 0.021, reach_stone + 0.021, d);
			weight *= 1.0 - bevel;
			c *= 1.0 - 0.28 * bevel;
		}
		if (trace && ground_relief && sharp > 0.0) {
			c *= relief_light(idx, uv, ps.a, depth, ray);
			float local_h = textureLod(tiles_pbr, vec3(uv, float(idx)), 2.5).a;
			pocket = sharp * smoothstep(0.015, 0.20, local_h - ps.a);
		}
		if ((flags & 1) != 0) {
			vec2 xy = ps.rg * 2.0 - 1.0;
			float nz = sqrt(max(1.0 - dot(xy, xy), 0.04));
			surface.xy = mix(surface.xy, vec2(-xy.x, xy.y) / nz * pbr_normal_scale * pm.z * sharp, weight);
		} else {
			surface.xy *= 1.0 - weight;
		}
		if ((flags & 4) != 0) {
			surface.z = mix(surface.z < 0.0 ? ps.b : surface.z, ps.b, weight);
			surface.w = mix(surface.w, 1.0, weight);
		} else {
			surface.w *= 1.0 - weight;
		}
	} else {
		surface.xy *= 1.0 - weight;
		surface.w *= 1.0 - weight;
	}
	colour = mix(colour, c, weight);
	cavity = mix(cavity, pocket, weight);
	return weight;
}

// Fittings are part of the land mesh. Their local UVs run from the mounting
// flange to the foot. Fade small grooves before they start to alias.
vec3 deck_fitting(vec2 uv, float panel, vec2 pixel, vec3 pos) {
	vec2 edge = min(uv, vec2(1.0) - uv);
	float f = min(edge.x, edge.y);
	float aa = clamp(min(pixel.x, pixel.y), 0.008, 0.4);
	float detail_weight = 1.0 - smoothstep(0.045, 0.26, aa);
	if (detail_weight <= 0.0) return vec3(0.61);
	vec2 p = vec2(pos.x + pos.z, pos.y);
	float oxide = vnoise(p * 23.0);
	float light = 0.34 + 0.61 * smoothstep(0.0, 0.10, f);
	light += 0.55 * (1.0 - smoothstep(0.0, 0.022 + aa, abs(f - 0.048)));
	float pin = length(edge - vec2(0.10, 0.078));
	light *= 1.0 - 0.7 * (1.0 - smoothstep(0.026, 0.049 + aa, pin));
	light += 1.25 * (1.0 - smoothstep(0.008, 0.020 + aa, pin));
	if (panel > 3.5) {
		float band = 1.0 - smoothstep(0.04, 0.06 + aa, abs(edge.y - 0.145));
		float width = 2.0 * uv.x - 1.0;
		float shaft = max(0.08, 1.0 - width * width);
		float joint = smoothstep(0.28, 0.30 + aa, uv.y) * smoothstep(0.21, 0.25 + aa, edge.y);
		light = shaft * (0.82 + 0.28 * cos(uv.y * 80.0) + 1.10 * band);
		light += joint * (1.87 * exp2(-22.0 * abs(width + 0.26)) - 0.4 * shaft);
	} else if (panel > 1.5) {
		float inset = min(edge.x - 0.132, min(uv.y - 0.20, 0.87 - uv.y));
		float rib = smoothstep(0.17, 0.78, fract(uv.y * 9.0));
		float r = length(uv - vec2(0.48, 0.54));
		float boss = 1.0 - smoothstep(0.018, 0.047 + aa, abs(r - 0.215));
		float cap = 0.21 + 0.95 * boss + 0.63 * (1.0 - smoothstep(0.11, 0.145 + aa, r));
		light = mix(light, panel < 2.5 ? 0.12 + 0.83 * rib : cap, smoothstep(0.0, 0.02 + aa, inset));
		light += step(0.76, uv.x) * step(uv.x, 0.87) * step(uv.y, 0.20) * 1.8;
	}
	vec3 rust = mix(vec3(0.69, 0.44, 0.29), vec3(1.23, 1.24, 1.25), oxide);
	return mix(vec3(0.61), rust * light, detail_weight) * (1.0 - 0.42 * uv.y);
}

// A shadowed cable run behind the projecting machinery. World projection
// keeps it continuous across neighbouring tiles and streamed chunks.
void orbital_rim(vec3 pos, vec3 normal_ws, float pixel, out vec3 colour,
		out vec3 lighting, out vec3 bevel, out float grain) {
	vec3 tangent_ws = vec3(normal_ws.z, 0.0, -normal_ws.x);
	float run = dot(pos, tangent_ws);
	float u = fract(run);
	float h = clamp(1.0 + pos.y / 0.6, 0.0, 1.0);
	float aa = clamp(pixel * 0.55, 0.002, 0.085);
	float span = abs(u - 0.5);
	float flange_d = min(h, 1.0 - h) * 0.6;
	float flange = 1.0 - smoothstep(0.091 - aa, 0.091 + aa, flange_d);
	float post = smoothstep(0.445 - aa, 0.445 + aa, span);
	float diagonal = (h - 0.19) * 0.60 - (0.48 - span) * 0.78;
	float brace = 1.0 - smoothstep(0.026 - aa, 0.026 + aa, abs(diagonal));
	float steel = max(post, max(brace * 0.81, flange));
	float seed = hash12(vec2(floor(run), dot(pos.xz, normal_ws.xz)));
	vec3 plate = mix(vec3(0.079, 0.086, 0.088), vec3(0.136, 0.116, 0.094), seed);
	colour = mix(vec3(0.012, 0.015, 0.018), plate, steel);
	float channel = abs(h - 0.54 + 0.23 * (1.0 - span * span * 4.0)) * 0.6;
	float pipe = 1.0 - smoothstep(0.013 - aa, 0.013 + aa, abs(channel - 0.028));
	colour = mix(colour, vec3(0.19, 0.078, 0.033), pipe * (1.0 - steel));
	float trim = 1.0 - smoothstep(0.012 - aa, 0.012 + aa, abs(flange_d - 0.072));
	colour += vec3(0.051) * trim;
	float tag = (1.0 - smoothstep(0.103 - aa, 0.103 + aa, span)) * step(0.57, seed);
	colour = mix(colour, vec3(0.23, 0.109, 0.038), tag * flange);
	float lamp = (1.0 - smoothstep(0.052 - aa, 0.052 + aa, span)) *
		(1.0 - smoothstep(0.022 - aa, 0.022 + aa, abs(h - 0.75) * 0.6));
	lighting = vec3(1.04, 0.19, 0.06) * lamp * step(0.7, seed);
	float fine = 1.0 - smoothstep(0.025, 0.14, pixel);
	colour = mix(vec3(0.091, 0.097, 0.102), colour, 0.35 + 0.65 * fine);
	lighting *= fine;
	float crown = trim * sign(h - 0.5) + brace * diagonal * 18.0 * (1.0 - flange);
	bevel = normalize(normal_ws + fine * (tangent_ws * (u - 0.5) * post + vec3(0.0, 0.54 * crown, 0.0)));
	grain = mix(0.81, 0.46, steel);
}

void fragment() {
	// Banks are vertical, so height goes into the noise coordinates or the noise would streak.
	vec2 p = world_pos.xz + world_pos.y * vec2(1.7, -1.3);
	float top = step(0.5, world_normal.y);
	vec2 w = world_pos.xz;
	vec2 dx = dFdx(w);
	vec2 dy = dFdy(w);
	// Position within the tile, from the tile's own corner: fract(w) would put a column of pixels
	// on each tile edge into the neighbouring tile and draw a line there.
	vec2 f = clamp(w - tile_origin, 0.0, 1.0);
	vec2 wt = tile_origin + clamp(f, 0.001, 0.999);
	// Where the chunk's decorative sheet is read: PlaneMesh's UV, (world - chunk corner) / 32, derivatives
	// taken here where the control flow is uniform.
	vec2 sheet_uv = (w - decor_chunk_origin) / 32.0;
	vec2 sheet_dx = dFdx(sheet_uv);
	vec2 sheet_dy = dFdy(sheet_uv);

	int own = int(round(layers.x));
	if (own == -2) top = 0.0; // The lids of the edge fittings never take ground detail.
#ifdef TERRAIN_SHORE
	int kind = int(round(masks.y)) & 3;  // 0 ground or bank, 1 shelf under ground, 2 shelf over water
	bool shore = textured && top > 0.5 && kind > 0;
	vec4 bank_edge = vec4(-9.0, 0.0, 0.0, 0.0);  // for shore_earth: t, its change over a pixel, the ground's cut
#endif
	// A player's floor (concrete, stone path, refined concrete, platform foundations: terrain_mesher.gd
	// FLOOR), which stays smoother and shinier than natural ground.
	float is_floor = step(0.5, masks.z);
	vec2 duv_x = dFdx(UV);
	vec2 duv_y = dFdy(UV);
	vec3 albedo;
	float bump_scale = bump;
	float field_tint = 1.0;
	// The tile picture's own relief (luminance per tile, east and south) and how deep in a crevice of
	// it this pixel is (0 to 1): see below.
	vec2 relief = vec2(0.0);
	vec2 pbr_grad = vec2(0.0);
	float pbr_rough = -1.0;
	float pbr_rough_w = 0.0;
	float cavity = 0.0;
	vec2 brick_grad = vec2(0.0);
	float brick_lit = 1.0;
	float brick_occ = 0.0;
	vec2 paving_profile = vec2(-1.0, 0.0); // height at the POM hit, cobblestone flag
	vec2 paving_uv = vec2(0.0);
	// The noise's tilt of the normal (the picture's relief is added to it at the end).
	vec2 noise_grad = vec2(0.0);
	// VIEW accounts for Terrain Elevation's vertex lift. Use the footprint and distance
	// together, since a low camera can see close detail and the horizon in the same shot.
	vec4 ray = vec4(0.0);
	float grain_weight = 0.0;
	bool trace_ground = textured && has_tile_pbr && top > 0.5 && ground_relief && brick_depth;
#ifdef TERRAIN_SHORE
	trace_ground = trace_ground && !shore;
#endif
	if (trace_ground) {
		vec2 texels = vec2(length(dx), length(dy)) / RELIEF_TEXEL;
		float footprint = max(texels.x, texels.y);
		// Limit grazing blur without treating a nearly edge-on surface as sharp.
		// Only the height ray uses this mip. Colour and normals stay anisotropic.
		float mip_span = tile_finish ? max(min(texels.x, texels.y), footprint * 0.62) : footprint;
		float fade = tile_finish ? smoothstep(0.60, 1.55, mip_span) : smoothstep(0.45, 1.35, footprint);
		float near_weight = (1.0 - fade) * (1.0 - smoothstep(9.0, 22.0, length(VERTEX)));
		if (tile_finish) grain_weight = clamp(detail, 0.0, 1.0) * (1.0 - smoothstep(0.24, 0.72, footprint));
		vec3 eye = (INV_VIEW_MATRIX * vec4(VIEW, 0.0)).xyz;
		vec2 slope = eye.xz * hill_normal.y / max(dot(eye, hill_normal), 0.32);
		ray = vec4(slope, near_weight, log2(max(mip_span, 1.0)));
	}
	if (own == -2) {
		albedo = deck_fitting(UV, masks.y, abs(duv_x) + abs(duv_y), world_pos);
	} else if (textured && own >= 0) {
#ifdef TERRAIN_SHORE
		if (kind == 2) {
			albedo = textureGrad(tiles, vec3(layer_uv(own, wt), float(own)), dx * SLOT, dy * SLOT).rgb * texture_gain;
		} else
#endif
		{
			vec2 uv = UV;
			float sharp = 1.0;
			if (relief_fades) {
				sharp = 1.0 - smoothstep(RELIEF_SHARP, RELIEF_GONE, min(length(dx), length(dy)) / RELIEF_TEXEL);
			}
			vec4 pm = (has_tile_pbr && top > 0.5) ? tile_pbr[own] : vec4(-1.0);
			int pbr_idx = int(round(pm.x));
			int pbr_flags = int(round(pm.y));
			vec4 td = tile_depth[own];
			vec4 tds = tile_depth_src[own];
			if (tds.y > 2.5 && !brick_depth) pbr_idx = -1;
			bool fitted = tds.y > 2.5 && pbr_idx >= 0 && td.x > 0.0;
			bool continuous = pbr_idx >= 0 && td.x < 0.0;
			// Whole concrete blocks stay legible after grass and grit become subpixel.
			// Keep the shorter trace for soil spreading onto a slab and for cobbles.
			bool concrete = fitted || (continuous && tds.y > 1.5 && tds.z > 0.0 && tds.w == 0.0);
			vec4 surface_ray = ray;
			if (trace_ground && concrete) {
				float texels = max(length(dx), length(dy)) / RELIEF_TEXEL;
				surface_ray.z = 1.0 - max(smoothstep(1.0, 2.1, texels), smoothstep(14.0, 30.0, length(VERTEX)));
			}
			float span = concrete ? abs(td.x) * depth_scale : -td.x;
			vec2 hit_point = w;
			if (continuous) {
				uv = relief_uv(own, pbr_idx, w, span, surface_ray, grain_weight, hit_point);
			} else if (fitted) {
				// The installed sheet holds eight independent variants. Keep the ray
				// inside its own 8x8 block but let it cross all internal tile edges.
				vec2 cell = floor(round(UV / SLOT - f) / td.w) * td.w;
				vec2 start = (cell + 0.5 * RELIEF_TEXEL) * SLOT;
				vec2 end_uv = (cell + td.w - 0.5 * RELIEF_TEXEL) * SLOT;
				vec2 room = max(min(uv - start, end_uv - uv), vec2(0.0)) / SLOT;
				vec2 limit = room / max(abs(surface_ray.xy) * span * 0.54, vec2(0.0001));
				surface_ray.z = min(surface_ray.z, min(limit.x, limit.y));
				uv = trace_relief(pbr_idx, uv, span, 0.54, surface_ray);
			} else if (pbr_idx >= 0 && (pbr_flags & 2) != 0 && ground_relief && sharp > 0.0) {
				float h0 = textureGrad(tiles_pbr, vec3(uv, float(pbr_idx)), duv_x, duv_y).a;
				vec3 vdir = normalize(INV_VIEW_MATRIX[3].xyz - world_pos);
				vec2 shift = clamp(vdir.xz / max(vdir.y, 0.35), vec2(-1.5), vec2(1.5)) * (h0 - 0.5) * pbr_parallax * pm.w * sharp;
				uv = UV + shift * SLOT;
			}
			int hlayer = tds.x < -0.5 ? -1 : (tds.x > 0.5 ? int(round(tds.x - 1.0)) : own);
			float deep = td.x * depth_scale;
			bool brick = !fitted && brick_depth && ground_relief && top > 0.5 && deep > 0.0 && sharp > 0.0 && hlayer >= 0;
			if (brick) {
				bool crisp = tds.y > 0.5;
				bool slab = tds.y > 1.5;
				float lod_bias = crisp ? -0.35 : 0.6;
				vec2 tex_sz = vec2(textureSize(tiles, 0).xy);
				float lod = max(0.0, log2(max(length(duv_x * tex_sz), length(duv_y * tex_sz))));
				vec3 vdir = slab ? (INV_VIEW_MATRIX * vec4(VIEW, 0.0)).xyz : normalize(INV_VIEW_MATRIX[3].xyz - world_pos);
				// The variant block this tile is part of (terrain_textures.gd: rows 0-7 4x4 variants, 8-9 2x2, 10 1x1),
				// so the parallax runs on across the block's tiles, and over its edge at the opposite one (block_wrap).
				vec2 corner = round((UV - f * SLOT) / SLOT);
				float n = td.w > 0.5 ? td.w : (corner.y < 7.5 ? 4.0 : (corner.y < 9.5 ? 2.0 : 1.0));
				vec2 bo = floor((corner + 0.01) / n) * n;
				vec2 fb = corner - bo + f;  // position in the block, tiles
				// The block position moves this far (tiles) per unit of depth (0 top .. 1 grout bottom), away from the camera.
				float dk = depth_ref > 0.0 ? clamp(deep / depth_ref, 0.0, 1.0) : 1.0;
				vec2 per = -vdir.xz / max(vdir.y, 0.25) * deep * sharp;
				float steps = mix(28.0, 10.0, clamp(vdir.y, 0.0, 1.0));
				if (slab) {
					// Keep the ray tangent to elevated terrain. About two steps
					// per projected texel preserve the narrow joint at grazing angles.
					per = -vdir.xz * hill_normal.y / max(dot(vdir, hill_normal), 0.25) * deep * sharp;
					steps = clamp(ceil(3.0 + 2.0 * length(per) / RELIEF_TEXEL), 4.0, 16.0);
				}
				float dstep = 1.0 / steps;
				vec2 pb = fb;
				float depth = 0.0;
				float surf = 1.0 - brick_height(hlayer, (bo + pb) * SLOT, lod, td.y, td.z, lod_bias);
				float prev_depth = 0.0, prev_surf = surf;
				for (int i = 0; i < 32; i++) {
					if (depth >= surf || float(i) >= steps) break;
					prev_depth = depth; prev_surf = surf;
					depth += dstep;
					pb = block_wrap(fb + per * depth, n);
					surf = 1.0 - brick_height(hlayer, (bo + pb) * SLOT, lod, td.y, td.z, lod_bias);
				}
				// Refine between the last two steps where the ray crossed the surface.
				float a0 = prev_surf - prev_depth, a1 = surf - depth;
				float t = clamp(a0 / max(a0 - a1, 1e-4), 0.0, 1.0);
				float hit = mix(prev_depth, depth, t);
				pb = block_wrap(fb + per * hit, n);
				uv = (bo + pb) * SLOT;
				float h = 1.0 - hit;
				// Normal from the height around the hit (one texel-ish, wider when zoomed out; tighter on 1-2px concrete seams).
				float e = crisp ? (exp2(max(lod - 0.35, 0.0)) / 64.0 * 0.5 + 0.5 / 64.0) : (exp2(lod) / 64.0 * 1.5 + 1.0 / 64.0);
				float hx = brick_height(hlayer, (bo + block_wrap(pb + vec2(e, 0.0), n)) * SLOT, lod, td.y, td.z, lod_bias);
				float hx2 = brick_height(hlayer, (bo + block_wrap(pb - vec2(e, 0.0), n)) * SLOT, lod, td.y, td.z, lod_bias);
				float hy = brick_height(hlayer, (bo + block_wrap(pb + vec2(0.0, e), n)) * SLOT, lod, td.y, td.z, lod_bias);
				float hy2 = brick_height(hlayer, (bo + block_wrap(pb - vec2(0.0, e), n)) * SLOT, lod, td.y, td.z, lod_bias);
				brick_grad = vec2(hx - hx2, hy - hy2) / (2.0 * e) * deep * brick_normal * sharp;
				// The sun's shadow: walk from the hit towards the sun; a stone above the ray shades it.
				vec3 sd = normalize(f3d_exp_sun_dir);
				float sun_up = slab ? dot(sd, hill_normal) : sd.y;
				if (sun_up > 0.02 && brick_shadow > 0.0 && (!slab || hit > 0.001)) {
					vec2 sper = sd.xz * (slab ? hill_normal.y : 1.0) / max(sun_up, 0.2) * deep;
					float occl = 0.0;
					float taps = slab ? 4.0 : 8.0;
					for (int k = 1; k <= 8; k++) {
						if (float(k) > taps) break;
						float up = hit * float(k) / taps;
						float dd = hit - up;  // the ray's depth there
						vec2 ps = block_wrap(pb + sper * up, n);
						float ss = 1.0 - brick_height(hlayer, (bo + ps) * SLOT, lod, td.y, td.z, lod_bias);
						occl = max(occl, smoothstep(0.0, 0.08, dd - ss));
					}
					brick_lit = 1.0 - brick_shadow * dk * occl * sharp;
				}
				brick_occ = brick_ao * dk * smoothstep(0.15, 0.85, 1.0 - h) * sharp;
			}
			vec3 c0 = textureGrad(tiles, vec3(uv, float(own)), duv_x, duv_y).rgb;
			albedo = c0 * texture_gain;
			if (brick) {
				// nothing more: the bricks' own relief is above
			} else if (pbr_idx >= 0) {
				vec4 ps = textureGrad(tiles_pbr, vec3(uv, float(pbr_idx)), duv_x, duv_y);
				if (continuous && pbr_flags == 7) surface_grain(hit_point, grain_weight, pm.w, albedo, ps);
				if ((continuous || fitted) && is_floor > 0.5) {
					paving_profile = vec2(ps.a, step(0.5, -tds.w));
					paving_uv = uv;
				}
				if ((pbr_flags & 1) != 0) {
					vec2 nxy = ps.rg * 2.0 - 1.0;
					float nz = sqrt(max(1.0 - dot(nxy, nxy), 0.04));
					pbr_grad = vec2(-nxy.x, nxy.y) / nz * pbr_normal_scale * pm.z * sharp;
					if (concrete) pbr_grad *= ground_relief ? depth_scale * brick_normal : 0.0;
				}
				if ((pbr_flags & 2) != 0 && ground_relief && sharp > 0.0) {
					if ((pbr_flags & 1) == 0) {
						vec2 sgn = vec2(f.x < 0.5 ? 1.0 : -1.0, f.y < 0.5 ? 1.0 : -1.0);
						vec2 step_uv = sgn * RELIEF_TEXEL * SLOT;
						float hx = textureGrad(tiles_pbr, vec3(uv + vec2(step_uv.x, 0.0), float(pbr_idx)), duv_x, duv_y).a;
						float hy = textureGrad(tiles_pbr, vec3(uv + vec2(0.0, step_uv.y), float(pbr_idx)), duv_x, duv_y).a;
						relief = sharp * sgn * vec2(hx - ps.a, hy - ps.a) / RELIEF_TEXEL * pm.w;
					}
					if (continuous || fitted) {
						float light = relief_light(pbr_idx, uv, ps.a, span, surface_ray);
						float local_h = textureLod(tiles_pbr, vec3(uv, float(pbr_idx)), 2.5).a;
						cavity = sharp * smoothstep(0.015, 0.20, local_h - ps.a);
						if (fitted) {
							float scale = depth_ref > 0.0 ? min(span / depth_ref, 1.0) : 1.0;
							brick_lit = mix(1.0, light, clamp(2.0 * brick_shadow * scale, 0.0, 1.0));
							cavity *= clamp(2.0 * brick_ao * scale, 0.0, 1.0);
						} else {
							albedo *= light;
						}
						if (concrete) {
							// Reuse the neighbourhood tap. Only the lower side of a
							// height change gets contact shade, independent of paint.
							float step_down = max(0.0, local_h - ps.a) * span;
							brick_lit *= 1.0 - 0.48 * brick_ao * surface_ray.z * smoothstep(0.0006, 0.005, step_down);
						}
					} else {
						float h_around = textureGrad(tiles_pbr, vec3(uv, float(pbr_idx)), duv_x * 8.0, duv_y * 8.0).a;
						cavity = sharp * smoothstep(0.01, 0.14, (h_around - ps.a) * pm.w);
					}
				}
				if ((pbr_flags & 4) != 0) {
					pbr_rough = ps.b;
					pbr_rough_w = 1.0;
				}
			} else if (hlayer >= 0 && top > 0.5 && ground_relief && (relief_height > 0.0 || crevice > 0.0) && sharp > 0.0) {
				// Micro detail from the picture itself, no textures of our own (owner's I8: the ground
				// looked too shiny and flat): its brightness taken as height, light stones raised and
				// dark gaps sunk, as Factorio paints them. One texel east and south (inwards, so the
				// samples stay in the tile's slot) give the slope; mipmapping blurs it away as the
				// view zooms out, so it fades by itself and never shimmers (and past RELIEF_GONE isn't
				// read). Three mips up is the neighbourhood's average brightness: a pixel darker than
				// that lies in a crevice.
				vec2 sgn = vec2(f.x < 0.5 ? 1.0 : -1.0, f.y < 0.5 ? 1.0 : -1.0);
				vec2 step_uv = sgn * RELIEF_TEXEL * SLOT;
				// With tracing off, derive the small bumps from the same slab.
				// Reuse the colour sample everywhere except over a coat of paint.
				float l0 = luma(c0);
				if (hlayer != own) l0 = luma(textureGrad(tiles, vec3(uv, float(hlayer)), duv_x, duv_y).rgb);
				float lx = luma(textureGrad(tiles, vec3(uv + vec2(step_uv.x, 0.0), float(hlayer)), duv_x, duv_y).rgb);
				float ly = luma(textureGrad(tiles, vec3(uv + vec2(0.0, step_uv.y), float(hlayer)), duv_x, duv_y).rgb);
				relief = sharp * sgn * vec2(lx - l0, ly - l0) / RELIEF_TEXEL;
				float around = luma(textureGrad(tiles, vec3(uv, float(hlayer)), duv_x * 8.0, duv_y * 8.0).rgb);
				cavity = sharp * smoothstep(0.01, 0.12, around - l0);
			}
		}
		// A whisper of broad variation keeps large fields from looking printed (patches a few tiles across).
		field_tint = 1.0 + detail * 0.12 * (vnoise(p * 0.06) - 0.5);
		albedo *= field_tint;
		bump_scale *= 0.35 * mix(1.0, 0.5, is_floor);
		if (top > 0.5 && bump_scale > 0.001) {
			// Height = 0.065 * noise, one octave where a bare tile's has two: its gradient tilts the normal
			// (chain rule: the noise is sampled at p * 1.3, so its gradient scales too).
			noise_grad = bump_scale * noised(p * 1.3).yz * (1.3 * 0.065);
		}
	} else {
		float broad = fbm3(p * 0.06);  // patches a few tiles across
		vec3 mid = noised(p * 0.9);
		vec3 fine = noised(p * 4.3 + 31.7);
		// Height = 0.06 * mid + 0.015 * fine; the gradient tilts the normal. Chain rule: the
		// noise is sampled at p * scale, so its gradient scales too.
		noise_grad = bump_scale * (mid.yz * 0.9 * 0.06 + fine.yz * 4.3 * 0.015);
		// Grit: small dark and light specks where the finest noise is at its extremes.
		float grit = vnoise(p * 11.0 + 5.1);
		float shade = 1.0 + detail * (0.36 * (broad - 0.5) + 0.16 * (mid.x - 0.5) + 0.12 * (fine.x - 0.5)
			+ 0.10 * (smoothstep(0.7, 0.95, grit) - 1.0 + smoothstep(0.05, 0.3, grit)));
		// A slight warm/cool drift over large areas, like dry and damp ground.
		vec3 tint = mix(vec3(0.95, 1.0, 1.06), vec3(1.06, 1.0, 0.92), vnoise(p * 0.018 + 7.3));
		tint = mix(vec3(1.0), tint, detail);
		if (!textured) {
			vec2 e = abs(fract(world_pos.xz) - 0.5);
			shade *= 1.0 - tile_edge * top * smoothstep(0.43, 0.5, max(e.x, e.y));
		}
		albedo = vec3(shade) * tint;
	}
	albedo *= COLOR.rgb;

	float roughness = 0.95;
#ifdef TERRAIN_SHORE
	// The coast (textured only): a line wandering up to `coast_wander` tiles either side of the
	// tiles' land/water edge, so it doesn't follow the grid. `t` is the signed distance across
	// that edge, negative on the land side; the coast is where t = c. The ground stops `rim`
	// short of it, a wet shelf just above the water fills the rim, and water (also drawn under
	// the land tiles along the shore) the rest.
	if (shore) {
		int smask = int(round(masks.x));
		bool fill = (smask & SHORE_FILL) != 0;
		// The shelf over the water by the land tiles' own rounded distance carried across the edge (Q4,
		// shore_water_distance), so the coast is one line over the tiles; smooth_distance of the water tile's
		// own mask left dark wet wedges by every step of a diagonal shore (--shore-corners=old).
		float c;
		float t;
		if (fill) {
			c = shore_wander(w);
			t = shore_line(smask, f);
		} else {
			c = coast(w);
			float d = kind == 2 && !shore_corners_old ? shore_water_distance(smask, f) : smooth_distance(smask, f);
			t = kind == 2 ? d : -d;
		}
		bank_edge = vec4(t, dFdx(t), dFdy(t), c - rim);  // (before any discard: the slope needs all four pixels)
		if (t > c) discard;
		if (fill) {
			if (t < c - rim - 0.01) discard;
			// The grounds that fade over this one on the bank go on over its wet foot.
			int bits = int(round(layers.w)) & 65535;
			if (bits != 0) {
				float n = raggedness * (0.65 * vnoise(w * 1.5 + 3.7) + 0.35 * vnoise(w * 4.2 + 9.2) - 0.5);
				int la = int(round(layers.y)) & 127;
				int lb = int(round(layers.z)) & 127;
				if ((bits & 255) != 0) {
					float over = spread_weight(mask_distance(bits & 255, f), n, soft_edges);
					albedo = mix(albedo, textureGrad(tiles, vec3(layer_uv(la, wt), float(la)), dx * SLOT, dy * SLOT).rgb * texture_gain, over);
				}
				if ((bits >> 8) != 0) {
					float over = spread_weight(mask_distance(bits >> 8, f), n, soft_edges);
					albedo = mix(albedo, textureGrad(tiles, vec3(layer_uv(lb, wt), float(lb)), dx * SLOT, dy * SLOT).rgb * texture_gain, over);
				}
			}
		} else if (!shore_bank_old && kind == 1) {
			float top_c = min(c - rim, -0.02);
			if (t < top_c - 0.01) discard;
		}
		float wet = smoothstep(c - rim, c, t);
		albedo *= mix(vec3(0.68, 0.66, 0.62), vec3(0.45, 0.47, 0.47), wet);
		roughness = mix(0.75, 0.4, wet);
	} else if (textured && top > 0.5) {
#else
	if (textured && top > 0.5) {
#endif
#ifdef TERRAIN_SHORE
		// The ragged line Factorio's transition masks draw: blotches about a tile across with
		// a finer fringe.
		int wet_mask = int(round(masks.x));
		if (wet_mask != 0) {
			float t;
			float top_c;
			float damp = 0.25;
			if ((wet_mask & SHORE_FILL) != 0) {
				t = shore_line(wet_mask, f);
				top_c = shore_wander(w) - rim;
				bank_edge = vec4(t, dFdx(t), dFdy(t), top_c);
				int part = wet_mask >> SHORE_PART;
				if (part != 0 && shore_line(part, f) > top_c) discard;
				// (Gone at the land tile's edge, which has none.)
				damp *= smoothstep(-0.5, -0.38, t);
			} else {
				// Clamp inland so y = 0 land always finishes over the sloped SHELF_UNDER_LAND (Q4).
				t = -smooth_distance(wet_mask, f);
				top_c = shore_cut(coast(w));
				bank_edge = vec4(t, dFdx(t), dFdy(t), top_c);
			}
			if (t > top_c) discard;
			// Damp ground along the edge.
			albedo *= 1.0 - damp * (1.0 - smoothstep(0.0, 0.3, top_c - t));
		}
#endif
		int bits = int(round(layers.w));
		int curb_mask = ground_relief ? (bits >> 16) : 0;
		int packed = bits & 65535;
		int mask_a = packed & 255;
		int mask_b = (packed >> 8) & 255;
		int la = int(round(layers.y));
		int lb = int(round(layers.z));
		int lc = -1;
		int mask_c = 0;
		if (la >= 128) {
			lc = (la >> 7) - 1;
			mask_c = lb >> 7;
			la &= 127;
			lb &= 127;
		}
		// A floor uses the native transition masks to locate its exposed sides.
		// Only an opted-in soil can soften the edge of a floor.
		float soil_reach = -1.0;
		float edge_sharp = relief_fades ? (1.0 - smoothstep(RELIEF_SHARP, RELIEF_GONE, min(length(dx), length(dy)) / RELIEF_TEXEL)) : 1.0;
		if (packed != 0 && own >= 0 && is_floor > 0.5 && tile_depth_src[own].z > 0.0) {
			soil_reach = 0.0;
			int sides = 0;
			if (la >= 0 && tile_depth_src[la].w > 0.5) sides |= mask_a;
			if (lb >= 0 && tile_depth_src[lb].w > 0.5) sides |= mask_b;
			if (lc >= 0 && tile_depth_src[lc].w > 0.5) sides |= mask_c;
			if (curb_mask != 0) {
				// Let loose soil lap onto the foot of the curb. Stop cobbles
				// before the coping and avoid drawing a second wall below it.
				mask_a &= sides;
				mask_b &= sides;
				mask_c &= sides;
				if (sides != 0) soil_reach = 0.032 + 0.035 * vnoise(w * 4.0);
			} else if (ground_relief && edge_sharp > 0.0 && sides != 0) {
				vec3 to_eye = (INV_VIEW_MATRIX * vec4(VIEW, 0.0)).xyz;
				vec3 side_sample;
				vec4 lip = paving_lip(sides, f, w, to_eye, tile_depth_src[own].z, max(length(dx), length(dy)),
					paving_profile, side_sample);
				float face = lip.z * edge_sharp;
				// Painted hazard tiles expose their backing slab along the side.
				if (face > 0.0) {
					int backing = int(round(tile_depth_src[own].x)) - 1;
					vec2 side_uv = tile_depth[own].x < 0.0 ? paving_uv + side_sample.xy :
						UV + (clamp(f + side_sample.xy / SLOT, vec2(0.008), vec2(0.992)) - f) * SLOT;
					vec3 side_coords = vec3(side_uv, float(backing >= 0 ? backing : own));
					albedo = mix(albedo, textureGrad(tiles, side_coords, duv_x, duv_y).rgb * texture_gain, face);
				}
				soil_reach = side_sample.z;
				pbr_grad *= 1.0 - 0.6 * face;
				brick_lit = mix(brick_lit, 1.0, 0.7 * face) * mix(1.0, lip.w, edge_sharp);
				brick_grad = brick_grad * (1.0 - 0.85 * face) + lip.xy * edge_sharp;
				brick_occ *= 1.0 - 0.65 * face;
			}
			// Retain the narrow soil apron and the separate path-to-slab joint.
			if (la < 0 || tile_depth_src[la].z <= 0.0) mask_a &= sides;
			if (lb < 0 || tile_depth_src[lb].z <= 0.0) mask_b &= sides;
			if (lc < 0 || tile_depth_src[lc].z <= 0.0) mask_c &= sides;
			packed = 0;
		}
		float n = 0.0;
		if (packed != 0) {
			// Two octaves (not fbm3's three and a fringe) about as wide, centred on 0.
			n = raggedness * (0.65 * vnoise(w * 1.5 + 3.7) + 0.35 * vnoise(w * 4.2 + 9.2) - 0.5);
		}
		// The own picture's relief and crevices fade where a neighbour's picture covers it.
		float own_share = 1.0;
		GroundFootprint ground = GroundFootprint(dx, dy, ray, edge_sharp, field_tint, n, soil_reach, grain_weight,
			soft_edges && is_floor < 0.5);
		vec4 surface = vec4(pbr_grad, pbr_rough, pbr_rough_w);
		if (lc >= 0 && mask_c != 0) {
			own_share *= 1.0 - spread_layer(lc, mask_distance(mask_c, f),
				tile_depth[lc].x < 0.0 ? w : wt, ground, albedo, surface, cavity);
		}
		if (la >= 0 && mask_a != 0) {
			own_share *= 1.0 - spread_layer(la, mask_distance(mask_a, f),
				tile_depth[la].x < 0.0 ? w : wt, ground, albedo, surface, cavity);
		}
		if (lb >= 0 && mask_b != 0) {
			own_share *= 1.0 - spread_layer(lb, mask_distance(mask_b, f),
				tile_depth[lb].x < 0.0 ? w : wt, ground, albedo, surface, cavity);
		}
		pbr_grad = surface.xy;
		pbr_rough = surface.z;
		pbr_rough_w = surface.w;
		relief *= own_share;
		brick_grad *= own_share;
		brick_lit = mix(1.0, brick_lit, own_share);
		// A soft contact shadow where the soil laps over the foot of the paving.
		// Apply once even at a corner with multiple overlapping soil layers.
		if (soil_reach > 0.0) {
			brick_lit *= 1.0 - 0.64 * own_share * (1.0 - own_share) * edge_sharp;
		}
		brick_occ *= own_share;
		if (f3d_paving_border.y > 0.5) {
			// Raised borders: the ground under and beside the stones, and the border painted where they are too far off.
			int border = int(round(masks.y)) >> 2;
			float near = border_near(length(VERTEX));
			float pixel = max(length(dx), length(dy));
			float stones = near;
#ifdef TERRAIN_SHORE
			int bank = int(round(masks.x));
			if (bank != 0) stones *= smoothstep(0.3, 0.9, shore_stones(coast(w), -smooth_distance(bank, f)));
#endif
			if ((bits >> 16) != 0) {
				vec4 paint = border_paint(bits >> 16, border >> 8, f, tile_origin, pixel);
				// Dark between and under the stones, a little shade on the paving behind them.
				vec2 beside = border_shade(bits >> 16, border >> 8, f);
				float cover = paint.w * (1.0 - near);
				float bed = max(paint.w, beside.x) * stones;
				albedo = mix(albedo, paint.rgb * border_paint_tint(own) * field_tint, cover);
				albedo *= 1.0 - mix(0.72, 0.36, beside.y) * paint.w * stones;
				brick_lit *= 1.0 - 0.30 * bed;
				paint.w = max(cover, paint.w * stones);  // (past the last stone the paving shows)
				pbr_grad *= 1.0 - paint.w;
				relief *= 1.0 - paint.w;
				brick_grad *= 1.0 - paint.w;
				brick_occ *= 1.0 - paint.w;
				brick_lit = mix(brick_lit, 1.0, cover);
				cavity *= 1.0 - paint.w;
			}
			if ((border & 255) != 0) {
				// Factorio's soft shadow outside a border.
				float d = mask_distance(border & 255, f);
				float shade = 1.0 - smoothstep(-0.02, 0.20, d);
				brick_lit *= 1.0 - 0.52 * shade * shade * min(f3d_paving_border.x / 0.045, 1.4);
			}
		} else if (curb_mask != 0 && edge_sharp > 0.0) {
			vec3 eye = (INV_VIEW_MATRIX * vec4(VIEW, 0.0)).xyz;
			vec4 curb = concrete_curb(curb_mask, f, w, eye, max(length(dx), length(dy)));
			float cover = curb.w * edge_sharp * (0.38 + 0.62 * own_share);
			albedo = mix(albedo, vec3(1.02, 1.0, 0.97) * curb.z * texture_gain * border_paint_tint(own) * field_tint, cover);
			pbr_grad *= 1.0 - cover;
			relief *= 1.0 - cover;
			brick_grad = mix(brick_grad, curb.xy, cover);
			brick_lit = mix(brick_lit, 1.0, cover);
			brick_occ *= 1.0 - cover;
			cavity *= 1.0 - cover;
		}
		// Natural ground's matte, a floor's smoother (the wet shore above keeps its own).
		roughness = mix(ground_roughness, floor_roughness, is_floor);
	} else if (top > 0.5) {
		roughness = mix(ground_roughness, floor_roughness, is_floor);
	}
	float specular = mix(ground_specular, floor_specular, is_floor);
	// The tile family's own (the wet shore keeps its own roughness above).
#ifdef TERRAIN_SHORE
	if (per_tile_surface && masks.w > 0.5 && !shore) {
#else
	if (per_tile_surface && masks.w > 0.5) {
#endif
		roughness = clamp(floor(masks.w) * 0.01 + surface_roughness_add, 0.0, 1.0);
		specular = fract(masks.w);
	}
#ifdef TERRAIN_SHORE
	if (pbr_rough_w > 0.001 && !shore) {
#else
	if (pbr_rough_w > 0.001) {
#endif
		roughness = mix(roughness, clamp(pbr_rough + surface_roughness_add, 0.0, 1.0), pbr_rough_w);
	}

	// Bare rock and dirt by a cliff, as Factorio's cliffs' lower layer lies pale on the ground at their
	// foot: towards the scree's colour, keeping the picture's light and dark; not on a player's floor.
	float scree_near = cliff_near;
	vec3 scree_rgb = CLIFF_SCREE;
	if (f3d_cliff_tint > 0.0 && cliff_near > 0.001) {
		// Ragged scree, not an even band: patches with a broken edge where the channel fades (it is
		// smooth over the field's 2-tile texels), stones' light and dark, and the colour between the
		// sprites' scree and the wall's apron (#7a6040).
		float n1 = vnoise(world_pos.xz * 0.9 + 4.1);
		float n2 = vnoise(world_pos.xz * 3.7 + 17.3);
		float near_r = cliff_near / f3d_cliff_tint;
		scree_near = f3d_cliff_tint * smoothstep(0.2, 0.75, near_r + (0.65 * n1 + 0.35 * n2 - 0.5) * 0.9);
		scree_rgb = mix(CLIFF_SCREE, vec3(0.195, 0.117, 0.051), n1) * (0.8 + 0.4 * n2);
	}
	float scree_k = top * scree_near * (1.0 - is_floor);
#ifdef TERRAIN_SHORE
	scree_k *= kind == 0 ? 1.0 : 0.0;
#endif
	if (scree_k > 0.001) {
		float lum = dot(albedo, vec3(0.2126, 0.7152, 0.0722));
		albedo = mix(albedo, scree_rgb * clamp(lum / 0.073, 0.6, 1.5), scree_k);
		roughness = mix(roughness, 1.0, scree_k);
	}

#ifdef TERRAIN_SHORE
	// The bank's earth (terrain_shore.gdshader), over the grounds that spread here too.
	if (bank_edge.x > -9.0 && own >= 0 && tile_bank[own].a != 0.0) {
		vec2 grain = vec2(vnoise(w * 5.0 + 3.7), vnoise(vec2(w.x * 11.0, w.y * 7.0) + 9.1));
		// (The filled shore's ground begins at the land tile's edge, which has no bank: gone by there.)
		float inland = (int(round(masks.x)) & SHORE_FILL) != 0 ? -0.5 : -1.0;
		albedo = shore_earth(albedo, own, dx, dy, bank_edge, inland, rim, texture_gain, grain);
	}
#endif

	// The decoratives lying on the ground (not on banks or the shelves under and over the water): over the
	// ground's picture, cut where a floor or building covers them, faded out on steep hills, darkened under
	// their raised 3D copies, as decorative_sheet.gdshader draws them, but lit with the ground (the plants'
	// own roughness and specular where they cover it, and no relief or crevices of the picture below).
	bool decor_here = top > 0.5;
#ifdef TERRAIN_SHORE
	decor_here = decor_here && kind == 0;
#endif
	if (decor_here && has_decor_sheet && f3d_decor_composite_on > 0.5 && !decor_blocked(w)) {
		vec4 ds = textureGrad(decor_sheet, sheet_uv, sheet_dx, sheet_dy);
		float da = ds.a * smoothstep(0.75, 0.9, hill_normal.y);
		float grown = decor_raised_shade > 0.0 ? grass_grow(w) : 0.0;
		float w_decor = foliage_wilt_at(w);
		vec3 ds_col = wilt_plant_albedo(ds.rgb * (1.0 - decor_raised_shade * grown), w_decor, w);
		da *= mix(1.0, 0.74, clamp(w_decor, 0.0, 1.0));
		albedo = mix(albedo, ds_col, da);
		roughness = mix(roughness, 1.0, da);
		specular = mix(specular, plant_specular(), da);
		relief *= 1.0 - da;
		pbr_grad *= 1.0 - da;
		cavity *= 1.0 - da;
		noise_grad *= 1.0 - da;
	}

	ALBEDO = albedo * brick_lit;
	EMISSION = vec3(0.0);
	ROUGHNESS = roughness;
	METALLIC = 0.0;
	SPECULAR = specular * f3d_look_ground_specular;
	// SSAO darkens the ground's sunlight too, not only the sky's light: Factorio paints the shade
	// round a building's foot whatever the light. Without it Godot took a quarter of SSAO to direct
	// light here (the environment's light affect times its AO channel affect, 0.5 x 0.5), and the
	// ground round the buildings, nearly all lit by the sun, showed almost none. The picture's own
	// crevices are the ground's occlusion (Godot takes the darker of it and SSAO).
	AO = (1.0 - crevice * mix(1.0, 0.5, is_floor) * cavity) * (1.0 - brick_occ);
	AO_LIGHT_AFFECT = ssao_on_sunlight * f3d_look_ao_direct;

	if (own == -2) {
		METALLIC = 0.57;
		ROUGHNESS = 0.58;
	} else if (textured && own >= 0 && tile_depth_src[own].w < -1.5) {
		METALLIC = 0.35;
		if (top < 0.5) {
			vec3 bevel;
			float pixel = max(length(dFdx(world_pos)), length(dFdy(world_pos)));
			orbital_rim(world_pos, world_normal, pixel, ALBEDO, EMISSION, bevel, ROUGHNESS);
			NORMAL = normalize((VIEW_MATRIX * vec4(bevel, 0.0)).xyz);
			METALLIC = 0.64;
			AO = 1.0;
		}
	}
	if (top > 0.5) {
		// The noise's tilt, then the picture's own relief.
		vec2 grad = noise_grad + pbr_grad + brick_grad;
		grad += relief * relief_height * mix(1.0, floor_relief, is_floor);
		if (f3d_weather_wet.x > 0.001 || f3d_weather_wet.z > 0.001) {
			weather_apply_ground(w, hill_normal, cavity, is_floor, length(VERTEX), ALBEDO, ROUGHNESS, SPECULAR, grad, EMISSION, vec3(0.45, 0.52, 0.62));
		}
		vec3 nrm = normalize(hill_normal + vec3(-grad.x, 0.0, -grad.y));
		NORMAL = normalize((VIEW_MATRIX * vec4(nrm, 0.0)).xyz);
	}
	// (Here, where the colour is final: rain darkens it above.)
	EMISSION += lamp_light_emission(ALBEDO, world_pos.xz, max(world_pos.y, 0.0), top);
}
