// See paving_border_native.h.
// GPL-3.0, like the rest of Zenith.
#include "paving_border_native.h"

#include <algorithm>
#include <cmath>
#include <cstring>

#include <godot_cpp/classes/mesh.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_vector2_array.hpp>
#include <godot_cpp/variant/packed_vector3_array.hpp>

namespace godot {

namespace {

constexpr int SIZE = 32;
constexpr int REFINED = 4;
constexpr float NORMAL_HEIGHT = 0.045f;
constexpr float FOOT = -0.25f;
constexpr float TALLEST = 1.3f; // no stone's corner over this
constexpr double POST_HALF = 0.125;
// On a tag's tier: the shader lays the stone on the bank whole, on one plane. Such a stone is within one quarter of a
// tile by the water each way and has both its ends.
constexpr float WHOLE = 2048.0f;
// E W S N, as the ground's masks.
constexpr int OUT_X[4] = { 1, -1, 0, 0 };
constexpr int OUT_Z[4] = { 0, 0, 1, -1 };

// step, jitter: paving_border.gdshaderinc has the same two (and `out`, `width`).
struct Style {
	double step; // a stone's usual length (tiles)
	double jitter; // how far a joint strays, of a step
	double shortest; // no stone shorter than this at a run's end
	double gap;
	float out; // the outer face from the tile's edge
	float width;
	float out_rough; // how far the outer line strays
	float in_rough;
	float corner; // the corner stone's reach from the tile's corner
	float bevel; // the outer top edge cut off, across (0: none)
	float batter; // how much a face leans in over its height
};
constexpr Style STYLES[3] = {
	{ 0.35, 0.34, 0.11, 0.024, 0.014f, 0.122f, 0.034f, 0.040f, 0.160f, 0.0f, 0.014f },
	{ 0.66, 0.32, 0.20, 0.020, 0.036f, 0.176f, 0.022f, 0.036f, 0.262f, 0.024f, 0.008f },
	{ 1.0, 0.0, 0.10, 0.014, 0.032f, 0.172f, 0.003f, 0.003f, 0.252f, 0.030f, 0.004f },
};

inline uint32_t mix(uint32_t h) {
	h ^= h >> 15;
	h *= 0x2C1B3C6Du;
	h ^= h >> 12;
	h *= 0x297A2D39u;
	h ^= h >> 15;
	return h;
}

// (border_hash in paving_border.gdshaderinc)
inline uint32_t place_hash(int32_t k, int32_t line, int32_t side) {
	return mix((uint32_t)k * 0x9E3779B1u ^ (uint32_t)line * 0x85EBCA77u ^ (uint32_t)(side + 1) * 0xC2B2AE3Du);
}

inline float unit(uint32_t h) {
	return (float)(h & 0xFFFFu) / 65536.0f;
}

struct Rand {
	uint32_t h;
	float next() {
		h = mix(h + 0x9E3779B9u);
		return unit(h);
	}
	float signed_next() { return next() * 2.0f - 1.0f; }
};

inline double joint(const Style &s, int32_t k, int32_t line, int32_t side) {
	return ((double)k + 0.5 + s.jitter * (2.0 * (double)unit(place_hash(k, line, side)) - 1.0)) * s.step;
}

// --- the coast, as terrain_common.gdshaderinc and noise.gdshaderinc work it out --------------------------------

inline float fract(float v) {
	return v - std::floor(v);
}

float hash12(float x, float y) {
	x -= 4096.0f * std::floor(x / 4096.0f);
	y -= 4096.0f * std::floor(y / 4096.0f);
	float a = fract(x * 0.1031f);
	float b = fract(y * 0.1031f);
	float c = a;
	const float d = a * (b + 33.33f) + b * (c + 33.33f) + c * (a + 33.33f);
	a += d;
	b += d;
	c += d;
	return fract((a + b) * c);
}

float vnoise(float x, float y) {
	const float ix = std::floor(x), iy = std::floor(y);
	const float fx = x - ix, fy = y - iy;
	const float ux = fx * fx * (3.0f - 2.0f * fx), uy = fy * fy * (3.0f - 2.0f * fy);
	const float a = hash12(ix, iy), b = hash12(ix + 1.0f, iy), c = hash12(ix, iy + 1.0f), d = hash12(ix + 1.0f, iy + 1.0f);
	return a + (b - a) * ux + (c - a) * uy + (a - b - c + d) * ux * uy;
}

float fbm3(float x, float y) {
	float v = 0.5f * vnoise(x, y);
	float nx = (0.8f * x - 0.6f * y) * 2.03f, ny = (0.6f * x + 0.8f * y) * 2.03f;
	v += 0.3f * vnoise(nx, ny);
	x = (0.8f * nx - 0.6f * ny) * 2.01f;
	y = (0.6f * nx + 0.8f * ny) * 2.01f;
	return v + 0.2f * vnoise(x, y);
}

float smin_bank(float a, float b) {
	const float t = std::min(std::max((0.98f - std::max(a, b)) / 0.2f, 0.0f), 1.0f);
	const float k = 0.45f * t;
	if (k <= 0.0001f) {
		return std::min(a, b);
	}
	const float h = std::min(std::max(0.5f + 0.5f * (b - a) / k, 0.0f), 1.0f);
	return b + (a - b) * h - k * h * (1.0f - h);
}

float bank_distance(int mask, float x, float y) {
	float d = 9.0f;
	const float ex = 1.0f - x, ey = 1.0f - y;
	if (mask & 1) d = smin_bank(d, ex);
	if (mask & 2) d = smin_bank(d, x);
	if (mask & 4) d = smin_bank(d, ey);
	if (mask & 8) d = smin_bank(d, y);
	if ((mask & 16) && !(mask & 5)) d = smin_bank(d, std::hypot(ex, ey));
	if ((mask & 32) && !(mask & 6)) d = smin_bank(d, std::hypot(x, ey));
	if ((mask & 64) && !(mask & 9)) d = smin_bank(d, std::hypot(ex, y));
	if ((mask & 128) && !(mask & 10)) d = smin_bank(d, std::hypot(x, y));
	return d;
}

// (terrain's smooth_distance: `bank_distance` without the fade towards the tile's far side)
float cut_distance(int mask, float x, float y) {
	float d = 9.0f;
	const auto add = [&](float b) {
		const float h = std::min(std::max(0.5f + 0.5f * (b - d) / 0.45f, 0.0f), 1.0f);
		d = b + (d - b) * h - 0.45f * h * (1.0f - h);
	};
	const float ex = 1.0f - x, ey = 1.0f - y;
	if (mask & 1) add(ex);
	if (mask & 2) add(x);
	if (mask & 4) add(ey);
	if (mask & 8) add(y);
	if ((mask & 16) && !(mask & 5)) add(std::hypot(ex, ey));
	if ((mask & 32) && !(mask & 6)) add(std::hypot(x, ey));
	if ((mask & 64) && !(mask & 9)) add(std::hypot(ex, y));
	if ((mask & 128) && !(mask & 10)) add(std::hypot(x, y));
	return d;
}

float coast(double wx, double wz) {
	const float x = (float)wx, z = (float)wz;
	return 0.55f * (2.0f * fbm3(x * 0.45f + 11.3f, z * 0.45f + 11.3f) - 1.0f) + 0.1f * (vnoise(x * 3.1f + 2.9f, z * 3.1f + 2.9f) - 0.5f);
}

// Whether there still is paving at a point of a tile by the water, before its ragged cut.
bool on_land(const PavingBorderInput &in, int mask, double wx, double wz, float fx, float fz) {
	if (mask == 0) {
		return true;
	}
	const float t = -cut_distance(mask, fx, fz);
	const float c = coast(wx, wz);
	return in.shore_ragged ? t < std::min(c - 0.14f, -0.02f) - 0.01f : t < c - 0.14f - 0.03f;
}

// Whether the bank has started to dip there (shore_bank in shore_bank.gdshaderinc).
bool dips(const PavingBorderInput &in, int mask, double wx, double wz, float fx, float fz) {
	if (mask == 0 || !in.shore_ragged) {
		return false;
	}
	const float c = coast(wx, wz);
	const float margin = 0.255f + 0.145f * std::min(std::max(-c / 0.15f, 0.0f), 1.0f);
	const float bank_end = std::max(std::min(c, 0.0f) - margin, -0.94f);
	return -bank_distance(mask, fx, fz) > std::max(bank_end - 0.125f, -0.99f) + 0.004f;
}

// --- faces ----------------------------------------------------------------------------------------------------

struct Point {
	Vector3 at;
	Vector2 ends;
	Vector2 sides;
};

struct Tag {
	float seed;
	float tier;
	float out_x;
	float out_z;
};

void face(PavingBorderMesh &m, const Point *p, int n, const Vector3 &towards, const Tag &tag) {
	const Vector3 scale(1.0f, NORMAL_HEIGHT, 1.0f);
	const Vector3 a = p[0].at * scale;
	Vector3 normal = (p[1].at * scale - a).cross(p[2].at * scale - a);
	if (n > 3 && normal.length_squared() < 1e-16f) {
		normal = (p[2].at * scale - a).cross(p[3].at * scale - a);
	}
	const bool turned = normal.dot(towards) > 0.0f; // a front face's corners go round clockwise
	normal = normal.normalized();
	if (!turned) {
		normal = -normal;
	}
	const int32_t v = (int32_t)m.verts.size();
	for (int i = 0; i < n; ++i) {
		m.verts.push_back(p[i].at);
		m.normals.push_back(normal);
		m.ends.push_back(p[i].ends);
		m.sides.push_back(p[i].sides);
		m.custom0.insert(m.custom0.end(), { tag.seed, tag.tier, tag.out_x, tag.out_z });
	}
	for (int i = 2; i < n; ++i) {
		m.indices.push_back(v);
		m.indices.push_back(turned ? v + i : v + i - 1);
		m.indices.push_back(turned ? v + i - 1 : v + i);
	}
}

// A tile's edge: `along` (world, growing) and `in` (tiles inwards from the edge) to the chunk's own space.
struct Edge {
	int side;
	int32_t line; // the edge's own world coordinate
	double origin; // the chunk's corner along it
	double line_local;

	Vector3 at(double along, float in, float y) const {
		const float a = (float)(along - origin);
		const float l = (float)line_local;
		switch (side) {
			case 0: return Vector3(l - in, y, a);
			case 1: return Vector3(l + in, y, a);
			case 2: return Vector3(a, y, l - in);
			default: return Vector3(a, y, l + in);
		}
	}
	Vector3 out() const { return Vector3((float)OUT_X[side], 0.0f, (float)OUT_Z[side]); }
	Vector3 forward() const { return side < 2 ? Vector3(0, 0, 1) : Vector3(1, 0, 0); }
};

// A stone's shape across the edge at one end: how far its faces are in, and how high.
struct Section {
	float out;
	float inner;
	float high;
	float high_in;
};

inline Section between(const Section &a, const Section &b, double t) {
	const float k = (float)std::min(std::max(t, 0.0), 1.0);
	return { a.out + (b.out - a.out) * k, a.inner + (b.inner - a.inner) * k, a.high + (b.high - a.high) * k,
		a.high_in + (b.high_in - a.high_in) * k };
}

int profile(const Style &s, const Section &c, Vector2 *p) {
	int n = 0;
	p[n++] = Vector2(c.out, FOOT);
	if (s.bevel > 0.0f) {
		p[n++] = Vector2(c.out + s.batter, c.high * 0.62f);
	}
	p[n++] = Vector2(c.out + s.batter + s.bevel, c.high);
	p[n++] = Vector2(c.inner - 0.014f, c.high_in);
	p[n++] = Vector2(c.inner, FOOT);
	return n;
}

// The part [p0, p1] of a stone that runs from `from` to `to`; `cap0`, `cap1`: it ends there, with a face.
void stone(PavingBorderMesh &m, const Style &s, const Edge &e, const Tag &tag, const Section &a, const Section &b,
		double nominal0, double nominal1, double p0, double p1, bool cap0, bool cap1) {
	Vector2 q[2][5];
	const double span = std::max(nominal1 - nominal0, 0.01);
	const int n = profile(s, between(a, b, (p0 - nominal0) / span), q[0]);
	profile(s, between(a, b, (p1 - nominal0) / span), q[1]);
	const double from = cap0 ? p0 : std::min(nominal0, p0 - 0.1);
	const double to = cap1 ? p1 : std::max(nominal1, p1 + 0.1);
	Point pt[2][5];
	for (int k = 0; k < 2; ++k) {
		const double along = k == 0 ? p0 : p1;
		for (int i = 0; i < n; ++i) {
			pt[k][i] = { e.at(along, q[k][i].x, q[k][i].y), Vector2((float)(along - from), (float)(to - along)),
				Vector2(q[k][i].x - q[k][0].x, q[k][n - 1].x - q[k][i].x) };
		}
	}
	const Vector3 out = e.out();
	const Vector3 up(0, 1, 0);
	for (int i = 0; i + 1 < n && p1 > p0; ++i) {
		const Point quad[4] = { pt[0][i], pt[1][i], pt[1][i + 1], pt[0][i + 1] };
		face(m, quad, 4, i == 0 ? out : (i + 2 == n ? -out : up), tag);
	}
	if (cap0) {
		face(m, pt[0], n, -e.forward(), tag);
	}
	if (cap1) {
		face(m, pt[1], n, e.forward(), tag);
	}
}

// A stone on a footprint of its own (corners, posts): `foot` a convex outline in the chunk's space.
void block(PavingBorderMesh &m, const Vector2 *foot, int n, const Vector2 &middle, float high, float bevel, float batter,
		const Tag &tag, const Vector2 &lo, const Vector2 &hi) {
	Point ring[3][6];
	const int rings = bevel > 0.0f ? 3 : 2;
	for (int r = 0; r < rings; ++r) {
		const float in = r == 0 ? 0.0f : (r == rings - 1 ? batter + bevel : batter);
		const float y = r == 0 ? FOOT : (r == rings - 1 ? high : high * 0.66f);
		for (int i = 0; i < n; ++i) {
			// (Each corner in from both its sides.)
			const Vector2 d0 = (foot[i] - foot[(i + n - 1) % n]).normalized();
			const Vector2 d1 = (foot[(i + 1) % n] - foot[i]).normalized();
			Vector2 n0(d0.y, -d0.x), n1(d1.y, -d1.x);
			if (n0.dot(middle - foot[i]) < 0.0f) {
				n0 = -n0;
				n1 = -n1;
			}
			const Vector2 at = foot[i] + (n0 + n1) * (in / (1.0f + n0.dot(n1)));
			const bool along_x = tag.out_z != 0.0f;
			const float a = along_x ? at.x : at.y, a0 = along_x ? lo.x : lo.y, a1 = along_x ? hi.x : hi.y;
			const float c = along_x ? at.y : at.x, c0 = along_x ? lo.y : lo.x, c1 = along_x ? hi.y : hi.x;
			const bool grows = (along_x ? tag.out_z : tag.out_x) > 0.0f;
			ring[r][i] = { Vector3(at.x, y, at.y), Vector2(a - a0, a1 - a), grows ? Vector2(c1 - c, c - c0) : Vector2(c - c0, c1 - c) };
		}
	}
	for (int r = 0; r + 1 < rings; ++r) {
		for (int i = 0; i < n; ++i) {
			const int j = (i + 1) % n;
			const Point quad[4] = { ring[r][i], ring[r][j], ring[r + 1][j], ring[r + 1][i] };
			const Vector2 away = (foot[i] + foot[j]) * 0.5f - middle;
			face(m, quad, 4, Vector3(away.x, 0.02f, away.y), tag);
		}
	}
	face(m, ring[rings - 1], n, Vector3(0, 1, 0), tag);
}

// --- a tile ---------------------------------------------------------------------------------------------------

enum End { CORNER, GOES_ON, STOPS };

// Where a run along a tile's edge goes on past one end of the tile.
End end_of(const PavingBorderInput &in, int tx, int tz, int side, int step_x, int step_z) {
	const int own = in.tier(tx, tz);
	const int next = in.tier(tx + step_x, tz + step_z);
	if (next != 0 && next < own) {
		return CORNER;
	}
	if (next == own) {
		const int beyond = in.tier(tx + step_x + OUT_X[side], tz + step_z + OUT_Z[side]);
		if (beyond != 0 && beyond < own) {
			return GOES_ON;
		}
	}
	return STOPS;
}

struct Builder {
	const PavingBorderInput &in;
	PavingBorderMesh &out;

	bool land(int tx, int tz, double lx, double lz) const {
		return on_land(in, in.wet(tx, tz), (double)in.x0 + lx, (double)in.z0 + lz, (float)(lx - tx), (float)(lz - tz));
	}

	// Whether the ground bends in the `i`th quarter of a tile's edge: the ground's grid there, 4 x 4 a wet tile.
	bool bends(int tx, int tz, int side, int i) const {
		const int mask = in.wet(tx, tz);
		if (mask == 0) {
			return false;
		}
		for (int k = 0; k < 4; ++k) {
			const float along = 0.25f * (float)(i + (k & 1)), deep = 0.25f * (float)(k >> 1);
			const float across = side == 0 || side == 2 ? 1.0f - deep : deep;
			const float fx = side < 2 ? across : along, fz = side < 2 ? along : across;
			if (dips(in, mask, (double)(in.x0 + tx) + fx, (double)(in.z0 + tz) + fz, fx, fz)) {
				return true;
			}
		}
		return false;
	}

	bool land_square(int tx, int tz, const Vector2 &lo, const Vector2 &hi) const {
		if (in.hole((double)in.x0 + (lo.x + hi.x) * 0.5, (double)in.z0 + (lo.y + hi.y) * 0.5)) {
			return false;
		}
		return in.wet(tx, tz) == 0 ||
				(land(tx, tz, lo.x, lo.y) && land(tx, tz, hi.x, lo.y) && land(tx, tz, lo.x, hi.y) && land(tx, tz, hi.x, hi.y));
	}

	// The corner stone in the tile's corner towards (cx, cz), each -1 or 1. `outer`: its two sides are bare.
	void corner(int tx, int tz, int cx, int cz, bool outer) {
		const int tier = in.tier(tx, tz);
		const Style &s = STYLES[tier - 2];
		Rand r{ place_hash(in.x0 + tx + (cx > 0), in.z0 + tz + (cz > 0), 7 + (cx > 0) + 2 * (cz > 0)) };
		const float seed = r.next();
		const float rough = tier == REFINED ? 0.0f : 0.016f;
		const float near_x = 0.006f + rough * r.next(), near_z = 0.006f + rough * r.next();
		const float far_x = s.corner - rough * r.next(), far_z = s.corner - rough * r.next();
		const float px = (float)tx + (cx > 0 ? 1.0f : 0.0f), pz = (float)tz + (cz > 0 ? 1.0f : 0.0f);
		const float ax = px - (float)cx * near_x, bx = px - (float)cx * far_x;
		const float az = pz - (float)cz * near_z, bz = pz - (float)cz * far_z;
		const Vector2 lo(std::min(ax, bx), std::min(az, bz)), hi(std::max(ax, bx), std::max(az, bz));
		if (!land_square(tx, tz, lo, hi)) {
			return;
		}
		// Factorio cuts an outer corner off; a post keeps nearly all of its own.
		const float cut = !outer ? 0.0f : (tier == REFINED ? 0.036f : 0.36f * s.corner);
		Vector2 foot[6];
		int n = 0;
		if (cut > 0.0f) {
			foot[n++] = Vector2(ax - (float)cx * cut, az);
			foot[n++] = Vector2(ax, az - (float)cz * cut);
		} else {
			foot[n++] = Vector2(ax, az);
		}
		foot[n++] = Vector2(ax, bz);
		foot[n++] = Vector2(bx, bz);
		foot[n++] = Vector2(bx, az);
		const float high = tier == REFINED ? 1.28f : 1.0f + 0.16f * r.next();
		block(out, foot, n, (lo + hi) * 0.5f, high, s.bevel, s.batter, { seed, (float)tier + (tier == REFINED ? 0.25f : 0.0f) + (in.shore_ragged && in.wet(tx, tz) != 0 ? WHOLE : 0.0f), 0.0f, (float)cz }, lo, hi);
	}

	void post(int tx, int tz, const Edge &e, double line, int tier) {
		const Vector3 a = e.at(line - POST_HALF, 0.004f, 0.0f), b = e.at(line + POST_HALF, 0.238f, 0.0f);
		const Vector2 lo(std::min(a.x, b.x), std::min(a.z, b.z)), hi(std::max(a.x, b.x), std::max(a.z, b.z));
		const Vector2 foot[4] = { lo, Vector2(hi.x, lo.y), hi, Vector2(lo.x, hi.y) };
		const uint32_t h = place_hash((int32_t)std::llround(line), e.line, e.side + 16);
		block(out, foot, 4, (lo + hi) * 0.5f, 1.26f + 0.04f * unit(h), 0.026f, 0.004f,
				{ unit(mix(h)), (float)tier + 0.25f, (float)OUT_X[e.side], (float)OUT_Z[e.side] }, lo, hi);
	}

	void edge(int tx, int tz, int side) {
		const int tier = in.tier(tx, tz);
		const Style &s = STYLES[tier - 2];
		const bool along_z = side < 2;
		const int sx = along_z ? 0 : 1, sz = along_z ? 1 : 0;
		Edge e;
		e.side = side;
		const int local_line = along_z ? tx + (side == 0) : tz + (side == 2);
		e.line = local_line + (along_z ? in.x0 : in.z0);
		e.line_local = local_line;
		const int32_t base = along_z ? in.z0 : in.x0;
		e.origin = base;
		const int32_t n = base + (along_z ? tz : tx);
		const End end0 = end_of(in, tx, tz, side, -sx, -sz);
		const End end1 = end_of(in, tx, tz, side, sx, sz);
		double p0 = (double)n + (end0 == CORNER ? (double)s.corner : 0.0);
		double p1 = (double)n + 1.0 - (end1 == CORNER ? (double)s.corner : 0.0);
		bool open0 = end0 == GOES_ON;
		bool open1 = end1 == GOES_ON;
		auto dry = [&](double along, int over) {
			const Vector3 a = e.at(along, 0.02f, 0.0f), b = e.at(along, 0.2f, 0.0f);
			const int ox = tx + sx * over, oz = tz + sz * over;
			return land(ox, oz, a.x, a.z) && land(ox, oz, b.x, b.z);
		};
		const bool wet = in.wet(tx, tz) != 0;
		if (wet) {
			// Its longest stretch before the paving is cut off.
			const int parts = 64;
			double best0 = 0.0, best1 = -1.0, start = p0;
			bool run = false;
			for (int i = 0; i <= parts; ++i) {
				const double a = p0 + (p1 - p0) * (double)i / parts;
				const bool good = dry(a, 0);
				if (good && !run) {
					start = a;
				}
				if (good && a - start > best1 - best0) {
					best0 = start;
					best1 = a;
				}
				run = good;
			}
			if (best1 - best0 < 0.05) {
				return;
			}
			open0 = open0 && best0 == p0;
			open1 = open1 && best1 == p1;
			p0 = best0;
			p1 = best1;
		}
		// By the water a stone crosses the tiles' line only where both have room for it and lie level (the same test
		// from either).
		if (open0 && (wet || in.wet(tx - sx, tz - sz) != 0)) {
			open0 = dry(n, -1) && dry(n - 0.06, -1) && dry(n, 0) && dry(n + 0.06, 0) &&
					!bends(tx - sx, tz - sz, side, 3) && !bends(tx, tz, side, 0);
		}
		if (open1 && (wet || in.wet(tx + sx, tz + sz) != 0)) {
			open1 = dry(n + 1.0, 0) && dry(n + 0.94, 0) && dry(n + 1.0, 1) && dry(n + 1.06, 1) &&
					!bends(tx, tz, side, 3) && !bends(tx + sx, tz + sz, side, 0);
		}
		const Tag tag = { 0.0f, (float)tier, (float)OUT_X[side], (float)OUT_Z[side] };
		if (wet) {
			bool bent[4];
			bool any = false;
			for (int i = 0; i < 4; ++i) {
				bent[i] = p0 < n + 0.25 * (i + 1) && p1 > n + 0.25 * i && bends(tx, tz, side, i);
				any = any || bent[i];
			}
			if (any) {
				down_bank(tx, tz, e, n, p0, p1, open0, open1, bent, tag);
				return;
			}
		}
		if (tier == REFINED) {
			refined(tx, tz, e, n, p0, p1, open0, open1, tag);
			return;
		}
		int32_t k = (int32_t)std::floor(p0 / s.step) - 2;
		while (joint(s, k + 1, e.line, side) <= p0 + (open0 ? 0.0 : s.shortest)) {
			++k;
		}
		double from = p0;
		bool cap0 = !open0;
		while (from < p1) {
			double to = joint(s, k + 1, e.line, side);
			bool cap1 = true;
			if (to >= p1 - (open1 ? 0.0 : s.shortest)) {
				to = p1;
				cap1 = !open1;
			}
			one(tx, tz, s, e, tag, k, from, to, cap0, cap1);
			from = to;
			cap0 = true;
			++k;
		}
	}

	// A tile's edge whose ground bends towards the water: there a stone to each quarter of the tile, so each lies on
	// one flat piece of the ground; the usual ones on what is level.
	void down_bank(int tx, int tz, const Edge &e, int32_t n, double p0, double p1, bool open0, bool open1, const bool bent[4], Tag tag) {
		constexpr double LEAST = 0.04;
		const Style &s = STYLES[(int)tag.tier - 2];
		const bool neat = (int)tag.tier == REFINED;
		std::vector<double> cuts;
		for (int i = 1; i < 4; ++i) {
			const double at = (double)n + 0.25 * i;
			if (!bent[i - 1] && !bent[i]) {
				continue;
			}
			if (at > p1 - LEAST && at < p1) {
				p1 = at; // (a crumb at the paving's cut)
			} else if (at < p0 + LEAST && at > p0) {
				p0 = at;
			} else if (at > p0 && at < p1) {
				cuts.push_back(at);
			}
		}
		if (neat && open0) {
			post(tx, tz, e, n, REFINED);
		}
		const double from0 = neat && open0 ? p0 + POST_HALF - 0.012 : p0;
		const double to1 = neat && open1 ? p1 - (POST_HALF - 0.012) : p1;
		// The usual joints, where no other is near.
		const size_t fixed = cuts.size();
		const auto usual = [&](double at) {
			const double off = at - (double)n;
			if (at < from0 + (open0 && !neat ? 0.02 : s.shortest) || at > to1 - (open1 && !neat ? 0.02 : s.shortest) ||
					bent[std::min(std::max((int)std::floor(off * 4.0), 0), 3)]) {
				return;
			}
			for (size_t i = 0; i < fixed; ++i) {
				if (std::abs(cuts[i] - at) < s.shortest) {
					return;
				}
			}
			cuts.push_back(at);
		};
		if (neat) {
			usual((double)n + 0.5 + 0.09 * ((double)unit(place_hash(n, e.line, e.side)) - 0.5));
		} else {
			for (int32_t k = (int32_t)std::floor(p0 / s.step) - 2; joint(s, k, e.line, e.side) < p1; ++k) {
				usual(joint(s, k, e.line, e.side));
			}
		}
		cuts.push_back(to1);
		std::sort(cuts.begin(), cuts.end());
		double from = from0;
		for (const double to : cuts) {
			const double mid = (from + to) * 0.5;
			const bool cap0 = from > from0 || !open0, cap1 = to < to1 || !open1;
			if (to - from < 0.02) {
				continue;
			}
			if (!in.hole(hole_x(e, mid), hole_z(e, mid))) {
				const bool level = !bent[std::min(std::max((int)std::floor((mid - (double)n) * 4.0), 0), 3)];
				if (level && !neat) {
					// (The stone that is usually here, cut to its room; its neighbour tile has the same one.)
					int32_t k = (int32_t)std::floor(mid / s.step) - 2;
					while (joint(s, k + 1, e.line, e.side) <= mid) {
						++k;
					}
					one(tx, tz, s, e, tag, k, from, to, cap0, cap1);
				} else {
					Rand r{ place_hash((int32_t)std::llround(from * 64.0), e.line, e.side + 32) };
					tag.seed = r.next();
					// (On a bank none is lower than 0.9: the shader's stone_rest counts on that to hide the ground's folds.)
					const float low = level ? 0.86f : 0.9f;
					const float high = low + (neat ? 0.94f - low : (tag.tier == 2.0f ? 1.12f - low : 1.08f - low)) * r.next();
					const float o = std::max(s.out + s.out_rough * r.signed_next() * 0.5f, 0.002f);
					const float w = s.out + s.width + s.in_rough * r.signed_next() * 0.5f;
					const Section a = { o, w, high, high };
					const double g = s.gap * 0.5;
					Tag laid = tag;
					laid.tier += level ? 0.0f : WHOLE;
					stone(out, s, e, laid, a, a, from, to, from + (cap0 ? g : 0.0), to - (cap1 ? g : 0.0), cap0, cap1);
				}
			}
			from = to;
		}
	}

	// The stone of joint `k`, or the part of it between `from` and `to`.
	void one(int tx, int tz, const Style &s, const Edge &e, Tag tag, int32_t k, double from, double to, bool cap0, bool cap1) {
		if (in.hole(hole_x(e, (from + to) * 0.5), hole_z(e, (from + to) * 0.5))) {
			return;
		}
		Rand r{ place_hash(k, e.line, e.side + 4) };
		tag.seed = r.next();
		const bool wide = tag.tier == 3.0f && r.next() < 0.2f;
		const float high = wide ? 1.24f : (tag.tier == 2.0f ? 0.68f + 0.50f * r.next() : 0.84f + 0.24f * r.next());
		const float out0 = wide ? 0.004f : s.out + s.out_rough * r.signed_next() * 0.5f;
		const float inner = s.out + s.width + s.in_rough * r.signed_next() * 0.5f + (wide ? 0.014f : 0.0f);
		const float yaw = (wide ? 0.0f : 0.4f) * s.out_rough * r.signed_next();
		const float slope = 0.10f * r.signed_next();
		const float lean = tag.tier == 2.0f ? 0.20f * r.signed_next() : 0.08f * r.signed_next();
		const auto top = [&](float tilt) { return std::min(high * (1.0f + tilt), TALLEST); };
		const Section a = { std::max(out0 + yaw, 0.002f), inner + yaw, top(-slope), top(-slope - lean) };
		const Section b = { std::max(out0 - yaw, 0.002f), inner - yaw, top(slope), top(slope - lean) };
		const double g = s.gap * (0.35 + 0.3 * (double)r.next());
		double lo = from + (cap0 ? g : 0.0), hi = to - (cap1 ? g : 0.0);
		if (hi < lo) {
			// (Less of the stone here than the joint takes: only its end face, on the tile's line.)
			if (cap0) {
				lo = hi = to;
			} else {
				hi = lo;
			}
		}
		stone(out, s, e, tag, a, b, joint(s, k, e.line, e.side), joint(s, k + 1, e.line, e.side), lo, hi, cap0, cap1);
	}

	double hole_x(const Edge &e, double along) const {
		return e.side < 2 ? (double)e.line : along;
	}
	double hole_z(const Edge &e, double along) const {
		return e.side < 2 ? along : (double)e.line;
	}

	// Two blocks a tile between posts on the tiles' lines.
	void refined(int tx, int tz, const Edge &e, int32_t n, double p0, double p1, bool open0, bool open1, Tag tag) {
		const Style &s = STYLES[2];
		if (open0 && !in.hole(hole_x(e, n), hole_z(e, n))) {
			post(tx, tz, e, n, REFINED);
		}
		// (Under the posts' edges, so no end faces are needed there.)
		const double tuck = POST_HALF - 0.012;
		double from = open0 ? p0 + tuck : p0;
		const double end = open1 ? p1 - tuck : p1;
		const double mid = (double)n + 0.5 + 0.09 * ((double)unit(place_hash(n, e.line, e.side)) - 0.5);
		for (int i = 0; i < 2; ++i) {
			double to = i == 0 ? mid : end;
			if (i == 0 && (mid - from < s.shortest || end - mid < s.shortest)) {
				continue;
			}
			if (to <= from) {
				break;
			}
			if (!in.hole(hole_x(e, (from + to) * 0.5), hole_z(e, (from + to) * 0.5))) {
				Rand r{ place_hash(n * 2 + i, e.line, e.side + 4) };
				tag.seed = r.next();
				const float high = 0.86f + 0.08f * r.next();
				const float o = s.out + s.out_rough * r.signed_next(), w = s.out + s.width + s.in_rough * r.signed_next();
				const Section a = { o, w, high, high };
				const bool cap0 = i == 1 || !open0, cap1 = to < end || !open1;
				const double g = s.gap * 0.5;
				stone(out, s, e, tag, a, a, from, to, from + (cap0 ? g : 0.0), to - (cap1 ? g : 0.0), cap0, cap1);
			}
			from = to;
		}
	}
};

} // namespace

namespace {

// Marks the corners on tiles by the water with their tile's mask: the shader takes those down the bank.
void mark_banks(const PavingBorderInput &in, PavingBorderMesh &m) {
	std::vector<int16_t> masks((SIZE + 2) * (SIZE + 2), -1);
	for (size_t i = 0; i < m.verts.size(); ++i) {
		const int x = std::min(std::max((int)std::floor(m.verts[i].x), -1), SIZE);
		const int z = std::min(std::max((int)std::floor(m.verts[i].z), -1), SIZE);
		int16_t &mask = masks[(z + 1) * (SIZE + 2) + x + 1];
		if (mask < 0) {
			mask = (int16_t)in.wet(x, z);
		}
		m.custom0[i * 4 + 1] += 8.0f * (float)mask;
	}
}

} // namespace

void paving_border_build(const PavingBorderInput &in, PavingBorderMesh &out) {
	Builder b{ in, out };
	for (int tz = 0; tz < SIZE; ++tz) {
		for (int tx = 0; tx < SIZE; ++tx) {
			const int own = in.tier(tx, tz);
			if (own < 2) {
				continue;
			}
			bool bare[4];
			for (int side = 0; side < 4; ++side) {
				const int other = in.tier(tx + OUT_X[side], tz + OUT_Z[side]);
				bare[side] = other != 0 && other < own;
				if (bare[side]) {
					b.edge(tx, tz, side);
				}
			}
			for (int cz = -1; cz <= 1; cz += 2) {
				for (int cx = -1; cx <= 1; cx += 2) {
					const bool x_bare = bare[cx > 0 ? 0 : 1], z_bare = bare[cz > 0 ? 2 : 3];
					if (x_bare && z_bare) {
						b.corner(tx, tz, cx, cz, true);
						continue;
					}
					// Round a corner of the lower ground: where the runs of the two tiles beside it meet.
					const int beyond = in.tier(tx + cx, tz + cz);
					if (beyond != 0 && beyond < own && in.tier(tx + cx, tz) == own && in.tier(tx, tz + cz) == own) {
						b.corner(tx, tz, cx, cz, false);
					}
				}
			}
			out.colors.resize(out.verts.size(), in.tint ? in.tint(tx, tz) : Color(1.0f, 1.0f, 1.0f, 1.0f));
		}
	}
	if (in.shore_ragged) {
		mark_banks(in, out);
	}
}

int paving_border_rank(const String &name) {
	const String n = name.trim_prefix("frozen-");
	if (n == "stone-path") {
		return 2;
	}
	if (n == "refined-concrete" || n.begins_with("refined-hazard-concrete-") || n.ends_with("-refined-concrete")) {
		return 4;
	}
	return n == "concrete" || n.begins_with("hazard-concrete-") ? 3 : 0;
}

namespace {

template <typename P, typename T>
P packed(const std::vector<T> &src) {
	P dst;
	dst.resize((int64_t)src.size());
	std::memcpy(dst.ptrw(), src.data(), src.size() * sizeof(T));
	return dst;
}

} // namespace

Array PavingBorderMesh::to_arrays() const {
	Array a;
	if (indices.empty()) {
		return a;
	}
	a.resize(Mesh::ARRAY_MAX);
	a[Mesh::ARRAY_VERTEX] = packed<PackedVector3Array>(verts);
	a[Mesh::ARRAY_NORMAL] = packed<PackedVector3Array>(normals);
	a[Mesh::ARRAY_COLOR] = packed<PackedColorArray>(colors);
	a[Mesh::ARRAY_TEX_UV] = packed<PackedVector2Array>(ends);
	a[Mesh::ARRAY_TEX_UV2] = packed<PackedVector2Array>(sides);
	a[Mesh::ARRAY_CUSTOM0] = packed<PackedFloat32Array>(custom0);
	a[Mesh::ARRAY_INDEX] = packed<PackedInt32Array>(indices);
	return a;
}

} // namespace godot
