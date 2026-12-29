shader_type spatial;
// The coast: the quads terrain_mesher.gd puts in TerrainMesher.shore (a land tile with a water neighbour, the
// wet shelf under it and the shelf over the water beside it). Ragged coast, wet rim and shelf are cut with
// `discard`, which is why they are a surface of their own: the interior ground, terrain.gdshader, has none.
// The same code as the interior with the coast's parts in (terrain_common.gdshaderinc, TERRAIN_SHORE).

render_mode cull_back;

#define TERRAIN_SHORE

// --- the bank's earth ---
// Each layer's bank down to the water, from the ground's own transition picture in the player's Factorio (terrain_textures.gd
// _bank_colour), linear; a how far it reaches into the land when it faces south, tiles, negative for a beach's, which is
// much the same all round; 0: none (the ground only darkens, as with --water-look=old).
uniform vec4 tile_bank[96];

// The ground's colour with the bank's earth over it. It only knows the shore line it is given, so it lies along either
// (--shore-line). `wx`, `wy`: the world's change over a pixel, across and down. `edge`: how far the place is past the line
// (terrain_common.gdshaderinc's t), its change across and down, and where the land ends and the wet shelf, `shelf` wide,
// begins. `inland` where on that scale the bank must have ended. `gain` the ground's texture_gain, `grain` two noises, broad and fine. Factorio shows a bank that faces south
// whole, the sides at about a third and one that faces north as a lip (its transition pictures: 0.194, 0.07, 0.038).
vec3 shore_earth(vec3 ground, int layer, vec2 wx, vec2 wy, vec4 edge, float inland, float shelf, float gain, vec2 grain) {
	if (layer < 0 || tile_bank[layer].a == 0.0) {
		return ground;
	}
	// Which way the water is: the slope of t over the world (its sign apart, the determinant only scales it).
	float det = wx.x * wy.y - wy.x * wx.y;
	vec2 to_water = vec2(edge.y * wy.y - edge.z * wx.y, edge.z * wx.x - edge.y * wy.x) * (det < 0.0 ? -1.0 : 1.0);
	float south = to_water.y / max(length(to_water), 1e-12);
	bool beach = tile_bank[layer].a < 0.0;
	float deep = beach ? -tile_bank[layer].a : tile_bank[layer].a * (south > 0.0 ? mix(0.36, 1.0, south) : mix(0.36, 0.2, -south));
	deep = min(deep, max(edge.w - inland - 0.05, 0.01));
	float d = edge.x - edge.w + 0.36 * deep * (grain.x - 0.5);
	float earth = smoothstep(-deep - 0.02, -deep + 0.02, d);
	if (!beach) earth *= mix(1.0, smoothstep(-1.0, 0.3, south), smoothstep(-0.01, 0.01, d));
	// Lit at its upper edge, dark at its foot (measured on both, against the picture's average).
	vec2 light = beach ? vec2(1.2, 0.55) : vec2(2.2, 1.0);
	vec3 c = tile_bank[layer].rgb * gain * mix(light.x, light.y, smoothstep(-deep, shelf, d)) * (0.75 + 0.5 * grain.y);
	return mix(ground, c, earth);
}

#include "res://shaders/terrain_common.gdshaderinc"
