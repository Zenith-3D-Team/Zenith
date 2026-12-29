// The coast's shape: how far it strays from the tiles' edge, and the bank a land tile by the water bends down to the
// wet shelf. Shared by the ground (terrain_common.gdshaderinc, TERRAIN_SHORE) and the border stones that
// follow it down (paving_border.gdshader); native/belt_sim/src/paving_border_native.cpp has the same to know
// where the stones end. Needs noise.gdshaderinc.

// The shore (textured only): how far the coast strays from the tile edge, and the width of the
// wet rim between the ground and the water.
uniform float coast_wander = 0.55;
uniform float rim = 0.14;
// --shore-bank=old: old flat shelf with full ground_lift and unclamped top land cut (Q4).
uniform bool shore_bank_old = false;

// Where the coast runs, as an offset from the tiles' land/water edge (see the fragment).
float coast(vec2 w) {
	return coast_wander * (2.0 * fbm3(w * 0.45 + 11.3) - 1.0) + 0.1 * (vnoise(w * 3.1 + 2.9) - 0.5);
}

// Polynomial smooth minimum: rounds the corners where two edges' distances meet.
float smin(float a, float b, float k) {
	float h = clamp(0.5 + 0.5 * (b - a) / k, 0.0, 1.0);
	return mix(b, a, h) - k * h * (1.0 - h);
}

// Like mask_distance, but with rounded corners: for the outline of a shore.
float smooth_distance(int mask, vec2 f) {
	float d = 9.0;
	float k = 0.45;
	if ((mask & 1) != 0) d = smin(d, 1.0 - f.x, k);
	if ((mask & 2) != 0) d = smin(d, f.x, k);
	if ((mask & 4) != 0) d = smin(d, 1.0 - f.y, k);
	if ((mask & 8) != 0) d = smin(d, f.y, k);
	// A corner next to a side that is already in counts for nothing more, and would only dent the
	// outline at every tile corner through smin.
	if ((mask & 16) != 0 && (mask & 5) == 0) d = smin(d, length(1.0 - f), k);
	if ((mask & 32) != 0 && (mask & 6) == 0) d = smin(d, length(vec2(f.x, 1.0 - f.y)), k);
	if ((mask & 64) != 0 && (mask & 9) == 0) d = smin(d, length(vec2(1.0 - f.x, f.y)), k);
	if ((mask & 128) != 0 && (mask & 10) == 0) d = smin(d, length(f), k);
	return d;
}

// Edge-consistent smooth_distance for shore bank vertex displacement: fades smin out near d = 1.0
// so far-side tile edges never pull shared seams apart.
float smin_bank(float a, float b, float k) {
	float ke = k * clamp((0.98 - max(a, b)) / 0.2, 0.0, 1.0);
	if (ke <= 0.0001) {
		return min(a, b);
	}
	return smin(a, b, ke);
}

float smooth_distance_bank(int mask, vec2 f) {
	float d = 9.0;
	float k = 0.45;
	if ((mask & 1) != 0) d = smin_bank(d, 1.0 - f.x, k);
	if ((mask & 2) != 0) d = smin_bank(d, f.x, k);
	if ((mask & 4) != 0) d = smin_bank(d, 1.0 - f.y, k);
	if ((mask & 8) != 0) d = smin_bank(d, f.y, k);
	if ((mask & 16) != 0 && (mask & 5) == 0) d = smin_bank(d, length(1.0 - f), k);
	if ((mask & 32) != 0 && (mask & 6) == 0) d = smin_bank(d, length(vec2(f.x, 1.0 - f.y)), k);
	if ((mask & 64) != 0 && (mask & 9) == 0) d = smin_bank(d, length(vec2(1.0 - f.x, f.y)), k);
	if ((mask & 128) != 0 && (mask & 10) == 0) d = smin_bank(d, length(f), k);
	return d;
}

// A land tile's bank at `f` (0-1 in it), `w` in the world: x its height (0 to -0.19), y how much of the hills'
// lift it keeps, z how far across the tiles' water edge the point is (negative: on the land).
vec3 shore_bank(int mask, vec2 w, vec2 f) {
	float c = coast(w);
	float t = -smooth_distance_bank(mask, f);
	float bank_margin = 0.255 + 0.145 * clamp(-c / 0.15, 0.0, 1.0);
	float bank_end = max(min(c, 0.0) - bank_margin, -0.94);
	float bank_start = max(bank_end - 0.125, -0.99);
	float bank_s = smoothstep(bank_start, bank_end, t);
	return vec3(mix(0.0, -0.19, bank_s), 1.0 - bank_s, t);
}

// Where the ground is cut off, as smooth_distance's negative (see terrain_common's fragment).
float shore_cut(float c) {
	return shore_bank_old ? (c - rim) : min(c - rim, -0.02);
}

// --- the filled shore (terrain_mesher.gd shore_fill) ---
// Factorio's shore lies in the water tiles: the land beside one is drawn about half a tile over it, a corner between
// two land sides is filled up to a slant, a corner of land alone gets a small slant of its own
// (base/graphics/terrain/water-transitions, the masks). So a strip of land that runs slantwise stays whole, and
// a slanting shore is one straight line. tests/shore_line_test.gd runs these lines as GDScript: one plain
// statement a line.

// What is left of a water tile between two shores: this far over the line in its middle, a channel 0.44 tile wide.
const float SHORE_NARROW = 0.4;

// shore line {
// How far `f` (0-1 in a water tile) is past the shore, tiles: -0.5 at the land, 0 on the line. `land`: the tile's land
// neighbours, E W S N SE SW NE NW. The value at the tile's corners, the middles of its sides and its own middle,
// straight between them; each of those on a side comes out the same from the tile across it, so the line has no steps.
float shore_line(int land, vec2 f) {
	bool e = (land & 1) != 0;
	bool w = (land & 2) != 0;
	bool s = (land & 4) != 0;
	bool n = (land & 8) != 0;
	bool se = e || s || (land & 16) != 0;
	bool sw = w || s || (land & 32) != 0;
	bool ne = e || n || (land & 64) != 0;
	bool nw = w || n || (land & 128) != 0;
	bool side = e || w || s || n;
	bool lone = (se && !e && !s) || (sw && !w && !s) || (ne && !e && !n) || (nw && !w && !n);
	float at_se = 0.5;
	float at_sw = 0.5;
	float at_ne = 0.5;
	float at_nw = 0.5;
	if (se) at_se = -0.5;
	if (sw) at_sw = -0.5;
	if (ne) at_ne = -0.5;
	if (nw) at_nw = -0.5;
	float at_e = 0.5;
	float at_w = 0.5;
	float at_s = 0.5;
	float at_n = 0.5;
	if (ne || se) at_e = 0.0;
	if (nw || sw) at_w = 0.0;
	if (sw || se) at_s = 0.0;
	if (nw || ne) at_n = 0.0;
	if (ne && se) at_e = SHORE_NARROW;
	if (nw && sw) at_w = SHORE_NARROW;
	if (sw && se) at_s = SHORE_NARROW;
	if (nw && ne) at_n = SHORE_NARROW;
	if (e) at_e = -0.5;
	if (w) at_w = -0.5;
	if (s) at_s = -0.5;
	if (n) at_n = -0.5;
	float middle = 0.5;
	if (side) middle = 0.0;
	if ((e || w) && (s || n)) middle = -0.5;
	if (side && lone) middle = SHORE_NARROW;
	if ((e && w) || (s && n)) middle = SHORE_NARROW;
	if (e && w && s && n) middle = 0.5;
	float gx = f.x * 2.0;
	float gy = f.y * 2.0;
	float x0 = min(gx, 1.0);
	float x1 = max(gx - 1.0, 0.0);
	float north = mix(mix(at_nw, at_n, x0), at_ne, x1);
	float centre = mix(mix(at_w, middle, x0), at_e, x1);
	float south = mix(mix(at_sw, at_s, x0), at_se, x1);
	return mix(mix(north, centre, min(gy, 1.0)), south, max(gy - 1.0, 0.0));
}
// } shore line

// How far the shore strays from that line: never over 0.25, so a strip keeps its whole tiles (the ground's cut,
// `rim` before it, stays short of -0.5) and a channel its water (SHORE_NARROW).
float shore_wander(vec2 w) {
	return 0.2 * (2.0 * fbm3(w * 0.45 + 11.3) - 1.0) + 0.1 * (vnoise(w * 3.1 + 2.9) - 0.5);
}

// The bank on a water tile by the land, as shore_bank's: down from the land's own height at the tiles' edge.
vec3 shore_fill_bank(int land, vec2 w, vec2 f) {
	float c = shore_wander(w);
	float t = shore_line(land, f);
	float dip = smoothstep(max(min(c - 0.3, -0.2), -0.5), c - 0.1, t);
	return vec3(-0.19 * dip, 1.0 - dip, t);
}

// 1 where paving's border stones stand, falling to 0 where they have gone under the ground before its cut
// (`c` the coast there, `t` smooth_distance's negative).
float shore_stones(float c, float t) {
	float cut = shore_cut(c);
	return 1.0 - smoothstep(cut - 0.13, cut - 0.02, t);
}
