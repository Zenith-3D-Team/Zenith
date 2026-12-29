// Paving's borders as api.terrain.set_paving_borders draws them, shared by the raised stones (paving_border.gdshader)
// and the ground they stand on (terrain_common.gdshaderinc), which paints the same border where they are too far
// off. After Factorio's own edges: stone path's small rough stones, concrete's hewn blocks, refined concrete's
// neat ones between capped posts. Needs noise.gdshaderinc.

// x: how high the stones stand (tiles; 0: no borders of this kind), y 1 while on, z, w: the distance from the camera over
// which the stones sink into the painted border.
global uniform vec4 f3d_paving_border;

// By tier (2 stone path, 3 concrete, 4 refined concrete) less 2: a stone's usual length, how far a joint strays,
// the border's outer line and its width (tiles). STYLES in native/belt_sim/src/paving_border_native.cpp.
const vec4 BORDER_STYLE[3] = vec4[](vec4(0.35, 0.34, 0.014, 0.122), vec4(0.66, 0.32, 0.036, 0.176), vec4(1.0, 0.0, 0.032, 0.172));
const float BORDER_POST = 0.125;  // half a post's length
// A stone's own colour (linear).
const vec3 BORDER_COLOUR[3] = vec3[](vec3(0.142, 0.126, 0.102), vec3(0.150, 0.150, 0.149), vec3(0.205, 0.205, 0.198));

uint border_mix(uint h) {
	h ^= h >> 15u;
	h *= 0x2C1B3C6Du;
	h ^= h >> 12u;
	h *= 0x297A2D39u;
	return h ^ (h >> 15u);
}

float border_unit(uint h) {
	return float(h & 0xFFFFu) / 65536.0;
}

uint border_hash(int k, int line, int side) {
	return border_mix((uint(k) * 0x9E3779B1u) ^ (uint(line) * 0x85EBCA77u) ^ (uint(side + 1) * 0xC2B2AE3Du));
}

float border_joint(vec4 style, int k, int line, int side) {
	return (float(k) + 0.5 + style.y * (2.0 * border_unit(border_hash(k, line, side)) - 1.0)) * style.x;
}

// 1 near the camera, where the stones are drawn, 0 where the border is only painted.
float border_near(float dist) {
	return 1.0 - smoothstep(f3d_paving_border.z, f3d_paving_border.w, dist);
}

// How a stone's brightness differs from its neighbours'.
vec3 border_tint(int kind, float seed) {
	float other = fract(seed * 7.13);
	vec3 t = vec3(1.0 + (kind == 0 ? 0.44 : (kind == 1 ? 0.28 : 0.14)) * (seed - 0.5));
	// A few of the path's stones are mossy or rusty, some of the refined blocks warm.
	if (kind == 0) t *= other < 0.16 ? vec3(0.98, 1.06, 0.84) : (other > 0.86 ? vec3(1.10, 0.97, 0.88) : vec3(1.0));
	if (kind == 2) t *= other < 0.4 ? vec3(1.0, 1.0, 0.92) : vec3(1.0);
	return t;
}

// x: the shade on the paving just inside its border, 1 at the stones to 0; y: 1 on the strip outside the stones.
vec2 border_shade(int sides, int tier, vec2 f) {
	vec4 style = BORDER_STYLE[clamp(tier - 2, 0, 2)];
	float d = 9.0;
	if ((sides & 1) != 0) d = min(d, 1.0 - f.x);
	if ((sides & 2) != 0) d = min(d, f.x);
	if ((sides & 4) != 0) d = min(d, 1.0 - f.y);
	if ((sides & 8) != 0) d = min(d, f.y);
	return vec2(1.0 - smoothstep(style.z + style.w, style.z + style.w + 0.05, d), 1.0 - smoothstep(style.z - 0.006, style.z + 0.006, d));
}

// The painted border: xyz its colour, w how much of it covers the ground. `sides`: the 8 neighbours that are lower.
vec4 border_paint(int sides, int tier, vec2 f, vec2 origin, float pixel) {
	vec2 d = min(f, 1.0 - f);
	vec2 outward = step(vec2(0.5), f) * 2.0 - 1.0;
	bool x_side = (sides & (outward.x > 0.0 ? 1 : 2)) != 0;
	bool y_side = (sides & (outward.y > 0.0 ? 4 : 8)) != 0;
	bool inside = !x_side && !y_side;
	int diagonal = outward.y > 0.0 ? (outward.x > 0.0 ? 16 : 32) : (outward.x > 0.0 ? 64 : 128);
	if (inside && (sides & diagonal) == 0) return vec4(0.0);
	bool across = inside ? d.x > d.y : x_side && (!y_side || d.x < d.y);
	float foot = across ? d.x : d.y;
	int kind = clamp(tier - 2, 0, 2);
	vec4 style = BORDER_STYLE[kind];
	float edge = style.z + style.w;
	float aa = clamp(0.6 * pixel, 0.004, 0.2);
	float cover = 1.0 - smoothstep(edge - aa, edge + aa, foot);
	if (cover <= 0.0) return vec4(0.0);
	vec2 w = origin + f;
	float along = across ? w.y : w.x;
	int line = int(round(across ? origin.x + step(0.0, outward.x) : origin.y + step(0.0, outward.y)));
	int side = across ? (outward.x > 0.0 ? 0 : 1) : (outward.y > 0.0 ? 2 : 3);
	float gap;
	float seed;
	if (kind == 2) {
		float n = floor(along);
		float u = along - n;
		float mid = 0.5 + 0.09 * (border_unit(border_hash(int(n), line, side)) - 0.5);
		gap = min(abs(u - mid), abs(min(u, 1.0 - u) - BORDER_POST));
		seed = min(u, 1.0 - u) < BORDER_POST ? 0.95 : border_unit(border_hash(int(n) * 2 + (u > mid ? 1 : 0), line, side + 4));
	} else {
		int k = int(floor(along / style.x)) - 1;
		float a = border_joint(style, k, line, side);
		float b = border_joint(style, k + 1, line, side);
		if (along > b) {
			k += 1;
			a = b;
			b = border_joint(style, k + 1, line, side);
		}
		if (along > b) {
			k += 1;
			a = b;
			b = border_joint(style, k + 1, line, side);
		}
		gap = min(along - a, b - along);
		seed = border_unit(border_hash(k, line, side + 4));
	}
	float joint = (1.0 - smoothstep(0.008, 0.012 + aa, gap)) * min(1.0, 0.016 / aa);
	float outer = 1.0 - smoothstep(style.z, style.z + 0.03 + aa, foot);
	float grain = (vnoise(w * 27.0) - 0.5) * (1.0 - smoothstep(0.012, 0.05, pixel));
	vec3 c = BORDER_COLOUR[kind] * border_tint(kind, seed);
	c *= (1.0 + 0.35 * grain) * (1.0 - 0.6 * joint) * (1.0 - 0.45 * outer);
	return vec4(c, cover);
}
