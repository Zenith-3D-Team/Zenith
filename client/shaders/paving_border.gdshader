shader_type spatial;
// The raised stones along paving's edges (api.terrain.set_paving_borders; made by native/belt_sim/src/
// paving_border_native.cpp with the chunk's ground). Heights in the mesh are in border heights, so the height setting
// needs no new mesh. Their texture is worked out here, as the painted border's always was: Factorio's art isn't used.
//   UV    tiles from the stone's start and end along the edge, UV2 from its outer and inner side
//   CUSTOM0  the stone's own random number, its tier (2 stone path, 3 concrete, 4 refined, + 0.25 a post, + 8 times
//            its tile's water neighbours, E W S N SE SW NE NW, + 2048 if it is laid whole on a bank), which way is
//            out (x, z)
//   COLOR  Factorio's tint of a coloured floor, sRGB (white: none)

render_mode cull_back;

#include "res://shaders/noise.gdshaderinc"
#include "res://shaders/ground_height.gdshaderinc"
#define LAMP_ON_GROUND
#include "res://shaders/lamp_light.gdshaderinc"
// The fill light on an upright side over that on a top (looks.gd FILL_PITCH, FILL_YAW: cos x cos / sin). f3d_lamp_shape has it in
// both, but it leaves these stones out (Visuals.GROUND_LAYER).
const float FILL_ON_SIDE = 1.3420;
#include "res://shaders/weather_surface.gdshaderinc"
#include "res://shaders/paving_border.gdshaderinc"
#include "res://shaders/shore_bank.gdshaderinc"

global uniform float f3d_look_ground_specular;
global uniform float f3d_look_ao_direct;
uniform float ssao_on_sunlight = 0.85;

varying vec3 world_pos;
varying vec3 face_normal;
varying flat vec4 stone;
varying float height;  // in border heights

// The ground's own height at a point: along the two triangles its tile is drawn with, so no foot shows over a bend.
float tile_height(vec2 xz) {
	if (f3d_ground_on < 0.5) return 0.0;
	vec2 o = floor(xz);
	vec2 f = xz - o;
	float a = ground_h(o);
	float c = ground_h(o + vec2(1.0));
	if (f.x >= f.y) {
		float b = ground_h(o + vec2(1.0, 0.0));
		return a + f.x * (b - a) + f.y * (c - b);
	}
	float d = ground_h(o + vec2(0.0, 1.0));
	return a + f.y * (d - a) + f.x * (c - d);
}

// The same on a tile by the water, whose ground is drawn as a grid of 4 x 4 that bends down the bank. `o` its corner in
// the world, `f` the place in it. The slope comes with it: (height, d/dx, d/dz).
vec3 bank_height(int mask, vec2 o, vec2 f) {
	vec2 cell = min(floor(f * 4.0), 3.0);
	vec2 g = f * 4.0 - cell;
	vec2 step_b = g.x >= g.y ? vec2(1.0, 0.0) : vec2(0.0, 1.0);
	vec2 at[3] = vec2[](cell * 0.25, (cell + step_b) * 0.25, (cell + 1.0) * 0.25);
	float h[3];
	for (int i = 0; i < 3; i++) {
		vec3 bank = shore_bank(mask, o + at[i], at[i]);
		h[i] = bank.x + ground_h(o + at[i]) * bank.y;
	}
	vec2 slope = g.x >= g.y ? vec2(h[1] - h[0], h[2] - h[1]) : vec2(h[2] - h[1], h[1] - h[0]);
	return vec3(h[0] + dot(slope, g), slope * 4.0);
}

// whole stones {
// A stone on a dipping bank never bends: it is laid whole on one plane. Its corners each work out the same plane, from
// the stone's own rectangle. tests/paving_borders_test.gd runs these functions as they are written here: keep to
// declarations and a return, one to a line.

// The stone a corner at `at` belongs to: its middle, and half its size each way.
vec4 stone_rect(vec2 at, vec2 ends, vec2 sides, vec2 out_way) {
	vec2 along = vec2(abs(out_way.y), abs(out_way.x));
	vec2 mid = at + along * (ends.y - ends.x) * 0.5 + out_way * (sides.x - sides.y) * 0.5;
	vec2 size = along * (ends.x + ends.y) * 0.5 + vec2(along.y, along.x) * (sides.x + sides.y) * 0.5;
	return vec4(mid.x, mid.y, size.x, size.y);
}

// The ground under it: its grid is 4 x 4 a tile, each square halved from its north-west to its south-east. `f` in the
// tile at `o`: the height there of the plane nearest the square's four corners, its slope (x, z), and how far the
// corners are off it (north-west and south-east up, the others down).
vec4 stone_ground(int mask, vec2 o, vec2 f) {
	vec2 cell = vec2(min(floor(f.x * 4.0), 3.0), min(floor(f.y * 4.0), 3.0)) * 0.25;
	vec2 f10 = cell + vec2(0.25, 0.0);
	vec2 f01 = cell + vec2(0.0, 0.25);
	vec2 f11 = cell + vec2(0.25, 0.25);
	vec3 b00 = shore_bank(mask, o + cell, cell);
	vec3 b10 = shore_bank(mask, o + f10, f10);
	vec3 b01 = shore_bank(mask, o + f01, f01);
	vec3 b11 = shore_bank(mask, o + f11, f11);
	float h00 = b00.x + ground_h(o + cell) * b00.y;
	float h10 = b10.x + ground_h(o + f10) * b10.y;
	float h01 = b01.x + ground_h(o + f01) * b01.y;
	float h11 = b11.x + ground_h(o + f11) * b11.y;
	vec2 slope = vec2(h10 - h00 + h11 - h01, h01 - h00 + h11 - h10) * 2.0;
	float middle = (h00 + h10 + h01 + h11) * 0.25;
	return vec4(middle + dot(slope, f - cell - vec2(0.125, 0.125)), slope.x, slope.y, (h00 + h11 - h10 - h01) * 0.25);
}

// How far west of the square's fold `f` is, in squares (0 on it).
float off_fold(vec2 f) {
	return (f.x - min(floor(f.x * 4.0), 3.0) * 0.25 - f.y + min(floor(f.y * 4.0), 3.0) * 0.25) * 4.0;
}

// The ground's own height `d` from there, `fold` being off_fold there.
float ground_by(vec4 ground, float fold, vec2 d) {
	return ground.x + ground.y * d.x + ground.z * d.y + ground.w * (1.0 - 2.0 * abs(fold + (d.x - d.y) * 4.0));
}

// From a stone's middle, at `f` in its tile, to the line `inwards` from the tile's edge.
vec2 row_side(vec2 f, vec2 out_way, float inwards) {
	return out_way * (0.5 - dot(out_way, f - vec2(0.5, 0.5)) - inwards);
}

// The plane a stone lies on: at its middle, and its slope (x, z). It runs from joint to joint, at each as high as the
// higher side of the row there, and is level across the row. The next stone ends on the same line, so it is as high
// there from side to side, and a row goes down a bank without a step.
// `way` along the row, `half_long` from the stone's middle to its end (the joint is in the middle of the gap), `outer`
// and `inner` to the row's sides (the same for every stone of the row).
vec3 stone_plane(vec4 ground, float fold, vec2 way, float half_long, vec2 outer, vec2 inner) {
	float reach = half_long + 0.01;
	float start = max(ground_by(ground, fold, outer - way * reach), ground_by(ground, fold, inner - way * reach));
	float end = max(ground_by(ground, fold, outer + way * reach), ground_by(ground, fold, inner + way * reach));
	vec2 slope = way * (end - start) * 0.5 / reach;
	return vec3((start + end) * 0.5, slope.x, slope.y);
}

// How far the ground is over that plane, `d` from the stone's middle.
float ground_over(vec4 ground, float fold, vec3 plane, vec2 d) {
	return ground_by(ground, fold, d) - plane.x - plane.y * d.x - plane.z * d.y;
}

// How far off its plane the stone stands: x its top, up only where the ground would still come through it, y its foot,
// down to the lowest ground under it. The ground is furthest off at the stone's corners and where the fold goes in and out.
// (On a hill's cliff no lift would do; there a little of the ground may show, rather than a stone stand out like a fin.)
vec2 stone_rest(vec4 ground, float fold, vec3 plane, vec2 size, float hide) {
	float c0 = ground_over(ground, fold, plane, vec2(0.0, 0.0) - size);
	float c1 = ground_over(ground, fold, plane, vec2(size.x, -size.y));
	float c2 = ground_over(ground, fold, plane, vec2(-size.x, size.y));
	float c3 = ground_over(ground, fold, plane, size);
	float from = max(-size.x, -size.y - fold * 0.25);
	float to = max(min(size.x, size.y - fold * 0.25), from);
	float crosses = step(from, min(size.x, size.y - fold * 0.25));
	float c4 = mix(c0, ground_over(ground, fold, plane, vec2(from, from + fold * 0.25)), crosses);
	float c5 = mix(c0, ground_over(ground, fold, plane, vec2(to, to + fold * 0.25)), crosses);
	float up = max(max(max(c0, c1), max(c2, c3)), max(c4, c5));
	float down = min(min(min(c0, c1), min(c2, c3)), min(c4, c5));
	return vec2(clamp(up - hide, 0.0, hide * 0.5), min(down, 0.0));
}

// A corner's height: `d` from the stone's middle, `y` its own in border heights.
// (Faded out, `close` 0, all of it is under the ground.)
float stone_height(vec3 plane, vec2 rest, vec2 d, float y, float tall, float close) {
	float stands = mix(rest.y, rest.x, step(0.0, y) * close);
	return plane.x + plane.y * d.x + plane.z * d.y + stands + y * tall;
}
// } whole stones

void vertex() {
	stone = CUSTOM0;
	int code = int(stone.y);
	int water = (code >> 3) & 255;
	bool whole = code >= 2048;
	stone.y -= float((code >> 3) << 3);
	height = VERTEX.y;
	vec3 at = (MODEL_MATRIX * vec4(VERTEX.x, 0.0, VERTEX.z, 1.0)).xyz;
	vec4 rect = stone_rect(VERTEX.xz, UV, UV2, stone.zw);
	// (A whole stone fades out as one.)
	vec2 place = whole ? at.xz + rect.xy - VERTEX.xz : at.xz;
	// The camera looked through, also while the sun's shadow map is drawn.
	float close = border_near(distance(vec3(place.x, ground_h(place), place.y), MAIN_CAM_INV_VIEW_MATRIX[3].xyz));
	float tall = f3d_paving_border.x * close;
	vec3 hill = ground_n(at.xz);
	vec2 slope = -hill.xz / hill.y;
	if (f3d_paving_border.y < 0.5) {
		VERTEX = vec3(0.0);  // nothing to draw
	} else if (whole) {
		vec2 f = rect.xy - floor(rect.xy);
		vec4 ground = stone_ground(water, place - f, f);
		float fold = off_fold(f);
		// (None is lower than 0.9 border heights: down_bank in paving_border_native.cpp.)
		float hide = 0.78 * f3d_paving_border.x;
		vec4 style = BORDER_STYLE[clamp(int(stone.y) - 2, 0, 2)];
		vec3 plane = stone_plane(ground, fold, abs(stone.wz), dot(abs(stone.wz), rect.zw), row_side(f, stone.zw, style.z),
				row_side(f, stone.zw, style.z + style.w));
		slope = plane.yz;
		vec2 rest = stone_rest(ground, fold, plane, rect.zw, hide);
		VERTEX.y = stone_height(plane, rest, VERTEX.xz - rect.xy, VERTEX.y, tall, close) - 0.02 * (1.0 - smoothstep(0.0, 0.1, close));
	} else if (water != 0) {
		// Down the bank with the paving, and under it where that is cut off, so the row ends in the water's edge.
		vec2 corner = floor(VERTEX.xz);
		vec2 f = VERTEX.xz - corner;
		vec3 ground = bank_height(water, at.xz - f, f);
		slope = ground.yz;
		float sink = 1.0 - shore_stones(coast(at.xz), -smooth_distance(water, f));
		VERTEX.y = (VERTEX.y - 1.3 * sink) * tall + ground.x - 0.02 * (1.0 - smoothstep(0.0, 0.1, close));
	} else {
		// (Where the painted border has taken over, just under the ground.)
		VERTEX.y = VERTEX.y * tall + tile_height(at.xz) - 0.02 * (1.0 - smoothstep(0.0, 0.1, close));
	}
	world_pos = vec3(at.x, height * tall, at.z);
	// The mesh's normals are for stones 0.045 high.
	vec3 n = NORMAL;
	n.xz *= tall / 0.045;
	n = normalize(n);
	n = normalize(vec3(n.x - n.y * slope.x, n.y, n.z - n.y * slope.y));
	NORMAL = n;
	face_normal = n;
}

void fragment() {
	int kind = clamp(int(round(stone.y)) - 2, 0, 2);
	bool post = fract(stone.y) > 0.1;
	float seed = stone.x;
	vec3 n = normalize(face_normal);
	float top = smoothstep(0.55, 0.9, n.y);
	vec2 w = world_pos.xz;
	// Faces take the texture on down their side.
	vec2 p = w + world_pos.y * vec2(1.7, -1.3) + seed * 31.0;
	float pixel = max(length(dFdx(world_pos)), length(dFdy(world_pos)));
	float fine = 1.0 - smoothstep(0.006, 0.030, pixel);
	float mid = 1.0 - smoothstep(0.02, 0.09, pixel);
	vec3 grain = noised(p * 61.0);
	vec3 lump = noised(p * (kind == 2 ? 19.0 : 13.0) + 7.7);
	float wear = vnoise(w * 2.3 + 4.1);
	float end = min(UV.x, UV.y);
	float inner = UV2.y;
	float outer = UV2.x;

	vec3 c = BORDER_COLOUR[kind] * border_tint(kind, seed) * pow(COLOR.rgb, vec3(2.2));
	float rough_k = kind == 2 ? 0.55 : 1.0;
	c *= 1.0 + rough_k * (0.42 * fine * (grain.x - 0.5) + 0.50 * mid * (lump.x - 0.5)) + 0.16 * (wear - 0.5);
	// Pits and chips, fewer on the neat blocks.
	float pit = smoothstep(0.70, 0.84, vnoise(p * 34.0 + 3.3)) * fine * rough_k;
	c *= 1.0 - 0.34 * pit;
	// Worn, lighter edges along the top, and grime in the joints and at the foot.
	float worn = 1.0 - smoothstep(0.0, 0.030, abs(outer - (kind == 0 ? 0.014 : 0.030)));
	c *= 1.0 + 0.20 * top * worn * mid;
	if (post) {
		// A cap: lighter round its edge, and a shade lighter than the blocks.
		float cap = min(min(outer, inner), end);
		c *= 1.08 + 0.26 * (1.0 - smoothstep(0.0, 0.016, abs(cap - 0.030))) * mid - 0.10 * smoothstep(0.034, 0.05, cap) * mid;
	}
	float joint = 1.0 - smoothstep(0.0, 0.026, end + 0.010 * (lump.x - 0.5));
	c *= 1.0 - 0.42 * joint * mid;
	c *= 1.0 - 0.22 * (1.0 - smoothstep(0.0, 0.026, inner)) * top;
	float low = 1.0 - smoothstep(0.0, 0.75, height);
	c *= 1.0 - (1.0 - top) * mix(0.18, 0.62, low);

	// The tops aren't quite flat: lumps, and shoulders rounded to the sides and ends.
	vec2 out_way = stone.zw;
	vec2 along_way = abs(out_way.yx);
	float round_k = kind == 0 ? 0.75 : (kind == 1 ? 0.40 : 0.16);
	float r_side = kind == 0 ? 0.042 : 0.026;
	vec2 tilt = vec2(0.0);
	tilt += out_way * (1.0 - smoothstep(0.0, r_side, outer - 0.012)) * round_k;
	tilt -= out_way * (1.0 - smoothstep(0.0, r_side, inner - 0.010)) * round_k;
	tilt += along_way * ((1.0 - smoothstep(0.0, 0.03, UV.y)) - (1.0 - smoothstep(0.0, 0.03, UV.x))) * round_k;
	vec2 grad = rough_k * (0.0042 * 61.0 * fine * grain.yz * 0.55 + 0.024 * 13.0 * mid * lump.yz * 0.55);
	n = normalize(n + (vec3(tilt.x, 0.0, tilt.y) * top - vec3(grad.x, 0.0, grad.y)) * mix(0.5, 1.0, top) * mid);

	ALBEDO = c;
	ROUGHNESS = 0.86;
	SPECULAR = 0.3;
	METALLIC = 0.0;
	EMISSION = vec3(0.0);
	if (f3d_weather_wet.x > 0.001) {
		// Rain darkens and glosses them with the paving; water runs off, so no puddles stand on them.
		float wet = clamp(f3d_weather_wet.x, 0.0, 1.0);
		ALBEDO *= 1.0 - clamp(f3d_weather_puddle.z, 0.0, 1.0) * 0.30 * wet;
		ROUGHNESS = mix(ROUGHNESS, 0.30, wet * 0.78 * mix(0.6, 1.0, top));
		SPECULAR = max(SPECULAR, 0.42 * wet);
	}
	// (Under Factorio's lamps each side as its own day: the tops are flat ground's, the sides get less.)
	float side_day = f3d_lamp_shape.x - (f3d_lamp_shape.y - 1.0) * FILL_ON_SIDE;
	EMISSION = lamp_light_emission(ALBEDO, w, max(world_pos.y, 0.0), top) * (f3d_lamp_tint.w > 0.5 ? mix(side_day, 1.0, top) : 1.0);
	SPECULAR *= f3d_look_ground_specular;
	AO = (1.0 - 0.45 * (1.0 - top) * low) * (1.0 - 0.3 * joint * mid);
	AO_LIGHT_AFFECT = ssao_on_sunlight * f3d_look_ao_direct;
	NORMAL = normalize((VIEW_MATRIX * vec4(n, 0.0)).xyz);
}
