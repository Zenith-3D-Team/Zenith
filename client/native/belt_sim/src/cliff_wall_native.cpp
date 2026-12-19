// SPDX-License-Identifier: GPL-3.0-or-later
#include "cliff_wall_native.h"

#include <godot_cpp/classes/mesh.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/basis.hpp>
#include <godot_cpp/variant/color.hpp>
#include <godot_cpp/variant/packed_color_array.hpp>
#include <godot_cpp/variant/packed_vector2_array.hpp>
#include <godot_cpp/variant/packed_vector3_array.hpp>
#include <godot_cpp/variant/vector2.hpp>
#include <godot_cpp/variant/vector3.hpp>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <utility>
#include <vector>

using namespace godot;

namespace {

constexpr double PI_D = 3.14159265358979323846;
constexpr double TAU_D = 2.0 * PI_D;
constexpr double HEIGHT = 2.5;
constexpr double DECK_Y = 2.0;
constexpr double JOINT_W = 0.3;
constexpr double EDGE_WEAR = 0.3;
constexpr int APRON = 6;
constexpr int BODY_FROM = 3;
constexpr int LEVELS = 3;
constexpr int RINGS[LEVELS] = { 16, 8, 4 };

struct V2 {
	double x;
	double y;
};

constexpr V2 PROFILE[10] = {
	{ -1.50, 0.00 }, { -1.00, 0.20 }, { -0.55, 0.52 }, { -0.25, 0.70 },
	{  0.10, 0.72 }, {  0.40, 0.42 }, {  0.64, 0.14 }, {  1.05, 0.05 },
	{  1.58, 0.00 }, {  2.25, -0.04 }
};

constexpr V2 DECK[6] = {
	{  0.10,  1.20 },
	{  0.02,  2.02 },
	{ -0.48,  2.00 },
	{ -1.05,  1.94 },
	{ -1.62,  1.80 },
	{ -2.28, -0.30 }
};

constexpr V2 JOINT[5] = {
	{ -0.32, -0.03 }, { 0.58, -0.03 }, { 0.34, 0.8 }, { 0.14, 0.86 }, { -0.32, 0.82 }
};

constexpr V2 EDGE_OFF[4] = {
	{ 0.0, -2.0 }, { 2.0, 0.0 }, { 0.0, 2.0 }, { -2.0, 0.0 }
};

inline double clampd(double v, double lo, double hi) {
	return v < lo ? lo : (v > hi ? hi : v);
}

inline double wrapd(double value, double mn, double mx) {
	double range = mx - mn;
	return std::abs(range) < 1e-15 ? mn : value - range * std::floor((value - mn) / range);
}

inline double smooth(double a0, double b, double x) {
	double t = clampd((x - a0) / (b - a0), 0.0, 1.0);
	return t * t * (3.0 - 2.0 * t);
}

inline int64_t seed_of(int64_t x, int64_t y, int64_t salt) {
	int64_t h = (x * 73856093LL) ^ (y * 19349663LL) ^ (salt * 83492791LL);
	h = (h ^ (h >> 13)) * 1274126177LL;
	return (h ^ (h >> 16)) & 0x7fffffffffffLL;
}

inline int64_t edge_seed(double px, double py) {
	return seed_of((int64_t)std::round(px * 2.0), (int64_t)std::round(py * 2.0), 2);
}

struct Rng {
	uint64_t state = 0;
	uint64_t inc = (1442695040888963407ULL << 1) | 1ULL;

	void seed(uint64_t s) {
		state = 0;
		randi();
		state += s;
		randi();
	}

	uint32_t randi() {
		uint64_t old = state;
		state = old * 6364136223846793005ULL + inc;
		uint32_t xorshifted = (uint32_t)(((old >> 18u) ^ old) >> 27u);
		uint32_t rot = (uint32_t)(old >> 59u);
		return (xorshifted >> rot) | (xorshifted << ((32u - rot) & 31u));
	}

	double randf() {
		return (double)randi() / 4294967296.0;
	}

	double randf_range(double from, double to) {
		return from + (to - from) * randf();
	}
};

inline Rng make_rng(int64_t s0, int64_t salt) {
	Rng r;
	r.seed((uint64_t)seed_of(s0 & 0xffffffLL, s0 >> 24, salt));
	return r;
}

struct CellPath {
	int kind = 0;
	Vector2 a;
	Vector2 d;
	Vector2 corner;
	double a0 = 0.0;
	double sweep = 0.0;
	double length = 4.0;
	bool joint_start = true;
	bool joint_end = true;
	Vector2 start_edge;
	Vector2 end_edge;

	CellPath(const Vector2 &centre, int from, int to) {
		if (from >= 0 && from < 4) {
			start_edge = centre + Vector2((real_t)EDGE_OFF[from].x, (real_t)EDGE_OFF[from].y);
		}
		if (to >= 0 && to < 4) {
			end_edge = centre + Vector2((real_t)EDGE_OFF[to].x, (real_t)EDGE_OFF[to].y);
		}
		if (from < 0) {
			kind = 3;
			d = Vector2((real_t)EDGE_OFF[to].x, (real_t)EDGE_OFF[to].y) * 0.5f;
			a = centre - d;
			length = 3.0;
			joint_start = false;
		} else if (to < 0) {
			kind = 2;
			d = -Vector2((real_t)EDGE_OFF[from].x, (real_t)EDGE_OFF[from].y) * 0.5f;
			a = start_edge;
			length = 3.0;
			joint_end = false;
		} else if ((from + 2) % 4 == to) {
			kind = 0;
			a = start_edge;
			d = (end_edge - start_edge) * 0.25f;
			length = 4.0;
		} else {
			kind = 1;
			corner = centre + Vector2((real_t)(EDGE_OFF[from].x + EDGE_OFF[to].x), (real_t)(EDGE_OFF[from].y + EDGE_OFF[to].y));
			Vector2 v0 = start_edge - corner;
			Vector2 v1 = end_edge - corner;
			a0 = std::atan2((double)v0.y, (double)v0.x);
			sweep = wrapd(std::atan2((double)v1.y, (double)v1.x) - a0, -PI_D, PI_D);
			length = PI_D;
		}
	}

	Vector2 point(double t) const {
		if (kind == 1) {
			double ang = a0 + sweep * t;
			return corner + Vector2((real_t)(2.0 * std::cos(ang)), (real_t)(2.0 * std::sin(ang)));
		}
		return a + d * (real_t)(length * t);
	}

	Vector2 tangent(double t) const {
		if (kind == 1) {
			double ang = a0 + sweep * t;
			double sg = sweep > 0.0 ? 1.0 : (sweep < 0.0 ? -1.0 : 0.0);
			return Vector2((real_t)(-std::sin(ang) * sg), (real_t)(std::cos(ang) * sg));
		}
		return d;
	}

	double scale(double t) const {
		if (kind == 2) {
			return 1.0 - smooth(0.35, 1.0, t);
		}
		if (kind == 3) {
			return smooth(0.0, 0.65, t);
		}
		return 1.0;
	}

	Vector2 right(double t) const {
		Vector2 tg = tangent(t);
		return Vector2(-tg.y, tg.x);
	}

	Vector3 frame(double t, double r, double z) const {
		Vector2 tg = tangent(t);
		Vector2 pt = point(t);
		double px = (double)pt.x + (double)(-tg.y) * r;
		double py = (double)pt.y + (double)(tg.x) * r;
		return Vector3((real_t)px, (real_t)z, (real_t)py);
	}
};

struct Builder {
	std::vector<Vector3> verts;
	std::vector<Vector3> normals;
	std::vector<Color> colors;
	std::vector<Vector2> uv2;

	int triangles() const {
		return (int)(verts.size() / 3);
	}

	void tri(Vector3 p0, Vector3 p1, Vector3 p2, const Vector3 &hint, const Color &color, double edge, double part) {
		Vector3 n = (p2 - p0).cross(p1 - p0);
		if (n.length_squared() < 1e-12f) {
			return;
		}
		if (n.dot(hint) < 0.0f) {
			std::swap(p1, p2);
			n = -n;
		}
		n.normalize();
		const Vector3 ps[3] = { p0, p1, p2 };
		for (int k = 0; k < 3; k++) {
			const Vector3 &p = ps[k];
			verts.push_back(p);
			normals.push_back(n);
			double h = clampd((double)p.y / HEIGHT, 0.0, 1.0);
			double lit = 0.42 + 0.58 * std::min(1.0, 0.24 + 0.38 * h + 0.18 * std::max(0.0, (double)n.y));
			colors.push_back(Color((float)(color.r * lit), (float)(color.g * lit), (float)(color.b * lit), 1.0f));
			uv2.push_back(Vector2((real_t)edge, (real_t)part));
		}
	}

	void quad(const Vector3 &p0, const Vector3 &p1, const Vector3 &p2, const Vector3 &p3,
			const Vector3 &hint, const Color &color, double edge = 0.0, double part = 0.5) {
		tri(p0, p1, p2, hint, color, edge, part);
		tri(p0, p2, p3, hint, color, edge, part);
	}

	void poly(const Vector3 *ps, int count, const Vector3 &hint, const Color &color, double edge = 0.0, double part = 0.5) {
		for (int k = 1; k < count - 1; k++) {
			tri(ps[0], ps[k], ps[k + 1], hint, color, edge, part);
		}
	}

	Array to_arrays() const {
		if (verts.empty()) {
			return Array();
		}
		const int64_t n = (int64_t)verts.size();
		PackedVector3Array pv, pn;
		PackedColorArray pc;
		PackedVector2Array pu;
		pv.resize(n);
		pn.resize(n);
		pc.resize(n);
		pu.resize(n);
		std::memcpy(pv.ptrw(), verts.data(), (size_t)n * sizeof(Vector3));
		std::memcpy(pn.ptrw(), normals.data(), (size_t)n * sizeof(Vector3));
		std::memcpy(pc.ptrw(), colors.data(), (size_t)n * sizeof(Color));
		std::memcpy(pu.ptrw(), uv2.data(), (size_t)n * sizeof(Vector2));
		Array out;
		out.resize(Mesh::ARRAY_MAX);
		out[Mesh::ARRAY_VERTEX] = pv;
		out[Mesh::ARRAY_NORMAL] = pn;
		out[Mesh::ARRAY_COLOR] = pc;
		out[Mesh::ARRAY_TEX_UV2] = pu;
		return out;
	}
};

inline double profile_r_amp(int k) {
	if (k >= 7) {
		return 0.26;
	}
	return (k == 6) ? 0.18 : 0.10;
}

inline double deck_r_amp(int k) {
	if (k == 0) {
		return 0.0;
	}
	if (k == 1) {
		return 0.10;
	}
	if (k == 2) {
		return 0.16;
	}
	return (k == 5) ? 0.20 : 0.24;
}

inline double deck_z_amp(int k) {
	if (k == 0 || k == 5) {
		return 0.0;
	}
	return (k == 1 || k == 2) ? 0.10 : 0.08;
}

void edge_jitter(const Vector2 &p, double out_h[10], double out_r[10]) {
	Rng rng;
	rng.seed((uint64_t)edge_seed(p.x, p.y));
	for (int k = 0; k < 10; k++) {
		out_h[k] = (PROFILE[k].y <= 0.0) ? 0.0 : rng.randf_range(-0.1, 0.1);
		double ra = profile_r_amp(k);
		out_r[k] = rng.randf_range(-ra, ra);
	}
}

void deck_edge_jitter(const Vector2 &p, double out_r[6], double out_z[6]) {
	Rng rng;
	rng.seed((uint64_t)(edge_seed(p.x, p.y) ^ 0x2c2cLL));
	for (int k = 0; k < 6; k++) {
		double ra = deck_r_amp(k);
		double za = deck_z_amp(k);
		out_r[k] = ra > 0.0 ? rng.randf_range(-ra, ra) : 0.0;
		out_z[k] = za > 0.0 ? rng.randf_range(-za, za) : 0.0;
	}
}

inline double hash_tint(int64_t seed, int a, int b) {
	int64_t h = seed_of(seed & 0xffffffLL, (seed >> 24) ^ ((int64_t)a * 131LL + (int64_t)b), 9);
	return 0.90 + 0.18 * ((double)(h & 0xffffLL) / 65535.0);
}

inline Color scale_rgb(const Color &c, double k) {
	return Color((float)(c.r * k), (float)(c.g * k), (float)(c.b * k), (float)c.a);
}

void build_body(Builder &out, const CellPath &path, int64_t cell_seed, int level, const Color &rock, const Color &scree) {
	const int fine = RINGS[0];
	const int n = RINGS[level];
	const int every = fine / n;
	Rng rng = make_rng(cell_seed, 3);
	std::vector<double> inner_h((size_t)(fine + 1) * 10);
	std::vector<double> inner_r((size_t)(fine + 1) * 10);
	for (int i = 0; i <= fine; i++) {
		for (int k = 0; k < 10; k++) {
			inner_h[(size_t)i * 10 + k] = (PROFILE[k].y <= 0.0) ? 0.0 : rng.randf_range(-0.1, 0.1);
			double ra = profile_r_amp(k);
			inner_r[(size_t)i * 10 + k] = rng.randf_range(-ra, ra);
		}
	}
	double sh[10] = {}, sr[10] = {};
	double eh[10] = {}, er[10] = {};
	if (path.joint_start) {
		edge_jitter(path.start_edge, sh, sr);
	}
	if (path.joint_end) {
		edge_jitter(path.end_edge, eh, er);
	}

	const int ring_count = n + 1;
	std::vector<Vector3> rings((size_t)ring_count * 10);
	int ridx = 0;
	for (int i = 0; i <= fine; i += every) {
		double t = (double)i / (double)fine;
		double s = path.scale(t);
		double reach = 0.35 + 0.65 * s;
		double e0 = path.joint_start ? (1.0 - smooth(0.0, 0.12, t)) : 0.0;
		double e1 = path.joint_end ? (1.0 - smooth(0.0, 0.12, 1.0 - t)) : 0.0;
		double ei = std::max(0.0, 1.0 - e0 - e1);
		for (int k = 0; k < 10; k++) {
			double w_h = inner_h[(size_t)i * 10 + k] * ei + (e0 > 0.0 ? sh[k] * e0 : 0.0) + (e1 > 0.0 ? eh[k] * e1 : 0.0);
			double w_r = inner_r[(size_t)i * 10 + k] * ei + (e0 > 0.0 ? sr[k] * e0 : 0.0) + (e1 > 0.0 ? er[k] * e1 : 0.0);
			double h = PROFILE[k].y;
			double z = 0.0;
			if (h > 0.0) {
				z = std::max(0.0, h * HEIGHT * s * (1.0 + w_h));
			} else if (k == 8) {
				z = -0.02;
			} else {
				z = -0.10;
			}
			rings[(size_t)ridx * 10 + k] = path.frame(t, PROFILE[k].x * reach + w_r * reach, z);
		}
		ridx++;
	}

	const Color scree6 = scale_rgb(scree, 0.92);
	const Color scree7 = scale_rgb(scree, 0.76);
	const Color scree8 = scale_rgb(scree, 0.60);
	for (int j = 0; j < ring_count - 1; j++) {
		double t = ((double)j + 0.5) / (double)(ring_count - 1);
		Vector2 r = path.right(t);
		const Vector3 *ra = &rings[(size_t)j * 10];
		const Vector3 *rb = &rings[(size_t)(j + 1) * 10];
		for (int k = BODY_FROM; k < 9; k++) {
			double dr = PROFILE[k + 1].x - PROFILE[k].x;
			double dz = PROFILE[k + 1].y - PROFILE[k].y;
			Vector3 hint((real_t)(r.x * -dz), (real_t)dr, (real_t)(r.y * -dz));
			const Color &base_c = (k < APRON) ? rock : ((k == 6) ? scree6 : ((k == 7) ? scree7 : scree8));
			Color qcol = scale_rgb(base_c, hash_tint(cell_seed, j, k));
			out.quad(ra[k], ra[k + 1], rb[k + 1], rb[k], hint, qcol, 0.0, 0.85);
		}
	}
}

void build_deck(Builder &out, const CellPath &path, int64_t cell_seed, int level, const Color &rock, const Color &scree, const Color &crest) {
	const int fine = RINGS[0];
	const int n = RINGS[level];
	const int every = fine / n;
	Rng rng = make_rng(cell_seed, 8);
	std::vector<double> inner_r((size_t)(fine + 1) * 6);
	std::vector<double> inner_z((size_t)(fine + 1) * 6);
	for (int i = 0; i <= fine; i++) {
		for (int k = 0; k < 6; k++) {
			double ra = deck_r_amp(k);
			double za = deck_z_amp(k);
			inner_r[(size_t)i * 6 + k] = ra > 0.0 ? rng.randf_range(-ra, ra) : 0.0;
			inner_z[(size_t)i * 6 + k] = za > 0.0 ? rng.randf_range(-za, za) : 0.0;
		}
	}
	double sr[6] = {}, sz[6] = {};
	double er[6] = {}, ez[6] = {};
	if (path.joint_start) {
		deck_edge_jitter(path.start_edge, sr, sz);
	}
	if (path.joint_end) {
		deck_edge_jitter(path.end_edge, er, ez);
	}

	const int ring_count = n + 1;
	std::vector<Vector3> rings((size_t)ring_count * 6);
	int ridx = 0;
	for (int i = 0; i <= fine; i += every) {
		double t = (double)i / (double)fine;
		double s = path.scale(t);
		double reach = 0.35 + 0.65 * s;
		double e0 = path.joint_start ? (1.0 - smooth(0.0, 0.14, t)) : 0.0;
		double e1 = path.joint_end ? (1.0 - smooth(0.0, 0.14, 1.0 - t)) : 0.0;
		double ei = std::max(0.0, 1.0 - e0 - e1);
		for (int k = 0; k < 6; k++) {
			double jr = inner_r[(size_t)i * 6 + k] * ei + (e0 > 0.0 ? sr[k] * e0 : 0.0) + (e1 > 0.0 ? er[k] * e1 : 0.0);
			double jz = inner_z[(size_t)i * 6 + k] * ei + (e0 > 0.0 ? sz[k] * e0 : 0.0) + (e1 > 0.0 ? ez[k] * e1 : 0.0);
			double y = DECK[k].y;
			double z = y < 0.0 ? y : clampd((y + jz) * s, -0.30, HEIGHT * 1.15);
			rings[(size_t)ridx * 6 + k] = path.frame(t, DECK[k].x * reach + jr * reach, z);
		}
		ridx++;
	}

	const Color band_cols[5] = {
		scale_rgb(rock, 0.85),
		scale_rgb(crest, 0.90),
		scale_rgb(rock, 0.82),
		scale_rgb(scree, 0.78),
		scale_rgb(scree, 0.62)
	};
	for (int j = 0; j < ring_count - 1; j++) {
		double t = ((double)j + 0.5) / (double)(ring_count - 1);
		Vector2 r = path.right(t);
		const Vector3 *ra = &rings[(size_t)j * 6];
		const Vector3 *rb = &rings[(size_t)(j + 1) * 6];
		for (int k = 0; k < 5; k++) {
			Vector3 hint(0.0f, 1.0f, 0.0f);
			if (k == 0) {
				hint = Vector3(r.x, 0.2f, r.y);
			} else if (k == 4) {
				hint = Vector3(-r.x, 1.0f, -r.y);
			}
			Color qcol = scale_rgb(band_cols[k], hash_tint(cell_seed ^ 0x41LL, j, k));
			out.quad(ra[k], ra[k + 1], rb[k + 1], rb[k], hint, qcol, 0.0, 0.7);
		}
	}
}

void build_joint(Builder &out, const CellPath &path, bool at_start, const Color &rock) {
	double t = at_start ? 0.0 : 1.0;
	Vector2 edge = at_start ? path.start_edge : path.end_edge;
	int64_t eseed = edge_seed(edge.x, edge.y);
	Rng rng;
	rng.seed((uint64_t)(eseed ^ 0x5a5aLL));
	double tall = rng.randf_range(0.86, 1.06);
	double lean = rng.randf_range(-0.08, 0.08);
	Vector2 tangent = path.tangent(t);
	Vector2 right = path.right(t);
	Vector2 p = path.point(t);
	double inward = at_start ? JOINT_W : -JOINT_W;
	const double alongs[2] = { 0.0, inward };
	Vector3 rows[2][5];
	Vector3 centre;
	for (int ri = 0; ri < 2; ri++) {
		Vector2 q = p + tangent * (real_t)alongs[ri];
		for (int k = 0; k < 5; k++) {
			double r = JOINT[k].x + lean * JOINT[k].y;
			Vector2 q2 = q + right * (real_t)r;
			double h = JOINT[k].y;
			rows[ri][k] = Vector3(q2.x, (real_t)(h > 0.0 ? h * HEIGHT * tall : h), q2.y);
			centre += rows[ri][k];
		}
	}
	centre /= 10.0f;
	Color col(rock.r * 0.92f, rock.g * 0.92f, rock.b * 0.92f, rock.a * 0.92f);
	double part = (double)(eseed % 1000) / 1000.0;
	for (int k = 0; k < 5; k++) {
		int kn = (k + 1) % 5;
		Vector3 mid = (rows[0][k] + rows[0][kn] + rows[1][k] + rows[1][kn]) * 0.25f;
		out.quad(rows[0][k], rows[0][kn], rows[1][kn], rows[1][k], mid - centre, col, 0.0, part);
	}
	Vector3 t3 = Vector3(tangent.x, 0.0f, tangent.y) * (at_start ? 1.0f : -1.0f);
	out.poly(rows[0], 5, -t3, col, 0.0, part);
	out.poly(rows[1], 5, t3, col, 0.0, part);
}

void build_block(Builder &out, const CellPath &path, double a, double b, double r_back, double r_front,
		double lean, double h, Rng &rng, const Color &color) {
	double L = path.length;
	double ins = rng.randf_range(0.0, 0.05) * (b - a);
	double mid = (a + b) * 0.5 + rng.randf_range(-0.15, 0.15) * (b - a);
	double bulge = rng.randf_range(0.0, 0.09);
	double cham = rng.randf_range(0.05, 0.16);
	double yaw = rng.randf_range(-0.07, 0.07);
	double hl = h * rng.randf_range(0.86, 1.08);
	double hr = h * rng.randf_range(0.86, 1.08);
	double hb = rng.randf_range(0.92, 1.02);
	double hm = (rng.randf() < 0.5) ? (std::max(hl, hr) * rng.randf_range(1.0, 1.06)) : ((hl + hr) * 0.5);
	double tint = rng.randf_range(0.82, 1.05);
	double part = rng.randf();

	auto at = [&](double s, double r, double z) -> Vector3 {
		return path.frame(clampd(s / L, 0.0, 1.0), r, z);
	};

	const double fronts[3] = { r_front - yaw, r_front + bulge, r_front + yaw };
	const double heights[3] = { hl, hm, hr };
	const double alongs_base[3] = { a, mid, b };
	const double alongs_top[3] = { a + ins, mid, b - ins };
	Vector3 base_f[3], top_f[3], cap_f[3];
	Vector3 centre;
	for (int k = 0; k < 3; k++) {
		base_f[k] = at(alongs_base[k], fronts[k], -0.06);
		top_f[k] = at(alongs_top[k], fronts[k] - lean, heights[k] - cham);
		cap_f[k] = at(alongs_top[k], fronts[k] - lean - cham * 0.8, heights[k]);
		centre += base_f[k] + top_f[k];
	}
	Vector3 base_b[2] = { at(a, r_back, -0.06), at(b, r_back, -0.06) };
	Vector3 top_b[2] = { at(a + ins, r_back, hl * hb), at(b - ins, r_back, hr * hb) };
	centre += base_b[0] + base_b[1] + top_b[0] + top_b[1];
	centre /= 10.0f;

	Color c((float)(color.r * tint), (float)(color.g * tint), (float)(color.b * tint), (float)(color.a * tint));
	for (int k = 0; k < 2; k++) {
		out.quad(base_f[k], base_f[k + 1], top_f[k + 1], top_f[k], (base_f[k] + top_f[k + 1]) * 0.5f - centre, c, 0.0, part);
		out.quad(top_f[k], top_f[k + 1], cap_f[k + 1], cap_f[k], (top_f[k] + cap_f[k + 1]) * 0.5f - centre, c, EDGE_WEAR, part);
	}
	Vector3 cap[5] = { cap_f[0], cap_f[1], cap_f[2], top_b[1], top_b[0] };
	out.poly(cap, 5, Vector3(0.0f, 1.0f, 0.0f), c, 0.0, part);
	out.quad(base_b[0], base_b[1], top_b[1], top_b[0], (base_b[0] + top_b[1]) * 0.5f - centre, c, 0.0, part);
	Vector3 side_l[5] = { base_b[0], base_f[0], top_f[0], cap_f[0], top_b[0] };
	out.poly(side_l, 5, (base_b[0] + base_f[0] + top_b[0]) / 3.0f - centre, c, 0.0, part);
	Vector3 side_r[5] = { base_f[2], base_b[1], top_b[1], cap_f[2], top_f[2] };
	out.poly(side_r, 5, (base_b[1] + base_f[2] + top_b[1]) / 3.0f - centre, c, 0.0, part);
}

void build_blocks(Builder &out, const CellPath &path, int64_t cell_seed, const Color &rock) {
	Rng rng = make_rng(cell_seed, 4);
	double L = path.length;
	double start = path.joint_start ? JOINT_W : 0.0;
	double end = path.joint_end ? (L - JOINT_W) : L;
	double ph1 = rng.randf_range(0.0, TAU_D);
	double ph2 = rng.randf_range(0.0, TAU_D);
	double a = start;
	while (a < end - 0.05) {
		double u = rng.randf();
		double w = 0.3 + 0.7 * (u * u);
		double b = (end - (a + w) < 0.3) ? end : (a + w);
		double tm = (a + b) * 0.5 / L;
		double s = path.scale(tm);
		double jit = rng.randf_range(-0.1, 0.1);
		bool notch = rng.randf() < 0.25;
		double notch_k = rng.randf_range(0.6, 0.76);
		double front_k = rng.randf_range(0.4, 0.66);
		double lean_k = rng.randf_range(0.18, 0.32);
		Rng brng;
		brng.seed(rng.randi());
		if (s >= 0.12) {
			double reach = 0.35 + 0.65 * s;
			double slow = 0.86 + 0.08 * std::sin(TAU_D * tm * L / 3.1 + ph1) + 0.05 * std::sin(TAU_D * tm * L / 1.3 + ph2);
			double h = HEIGHT * s * (slow + jit);
			if (notch) {
				h *= notch_k;
			}
			build_block(out, path, a, b, -0.34 * reach, front_k * reach, lean_k * reach, h, brng, rock);
		}
		a = b;
	}
}

void build_front_blocks(Builder &out, const CellPath &path, int64_t cell_seed, const Color &rock) {
	Rng rng = make_rng(cell_seed, 5);
	double L = path.length;
	double start = path.joint_start ? JOINT_W : 0.0;
	double end = path.joint_end ? (L - JOINT_W) : L;
	double lo = std::max(start, 0.4);
	double hi = std::min(end, L - 0.4);
	int n = std::max(1, (int)(L / 1.3));
	Color front_col(rock.r * 0.8f, rock.g * 0.8f, rock.b * 0.8f, rock.a * 0.8f);
	for (int i = 0; i < n; i++) {
		double w = rng.randf_range(0.3, 0.6);
		double a = lo + (hi - lo - w) * ((double)i + rng.randf_range(0.1, 0.9)) / (double)n;
		double front_k = rng.randf_range(0.85, 1.05);
		double lean = rng.randf_range(0.06, 0.14);
		double hk = rng.randf_range(0.22, 0.45);
		Rng brng;
		brng.seed(rng.randi());
		double tm = (a + w * 0.5) / L;
		double s = path.scale(tm);
		if (s < 0.3) {
			continue;
		}
		double reach = 0.35 + 0.65 * s;
		build_block(out, path, a, a + w, 0.3 * reach, front_k * reach, lean, HEIGHT * s * hk, brng, front_col);
	}
}

bool inside_cell(const CellPath &path, const Vector2 &q, double margin) {
	if (path.joint_start && (double)(q - path.point(0.0)).dot(path.tangent(0.0)) < margin) {
		return false;
	}
	if (path.joint_end && (double)(q - path.point(1.0)).dot(path.tangent(1.0)) > -margin) {
		return false;
	}
	return true;
}

void build_rock_chunk(Builder &out, const Vector3 &at, double size, const Vector3 &squash, Rng &rng, const Color &color) {
	constexpr int SIDES = 6;
	double yaw = rng.randf_range(0.0, TAU_D);
	double tilt_x = rng.randf_range(-0.14, 0.14);
	double tilt_z = rng.randf_range(-0.14, 0.14);
	Basis basis = Basis(Vector3(0.0f, 1.0f, 0.0f), (real_t)yaw)
		* Basis(Vector3(1.0f, 0.0f, 0.0f), (real_t)tilt_x)
		* Basis(Vector3(0.0f, 0.0f, 1.0f), (real_t)tilt_z);
	Vector3 base[SIDES];
	Vector3 cap[SIDES];
	Vector3 cap_center(0.0f, 0.0f, 0.0f);
	double peak_h = rng.randf_range(0.75, 1.15);
	for (int k = 0; k < SIDES; k++) {
		double a = ((double)k / (double)SIDES) * TAU_D + rng.randf_range(-0.22, 0.22);
		double rb = rng.randf_range(0.72, 1.18);
		double rt = rb * rng.randf_range(0.45, 0.80);
		double ht = rng.randf_range(0.65, 1.08);
		Vector3 vb((real_t)(std::cos(a) * rb), -0.35f, (real_t)(std::sin(a) * rb));
		Vector3 vt((real_t)(std::cos(a) * rt), (real_t)ht, (real_t)(std::sin(a) * rt));
		base[k] = at + basis.xform(vb * squash * (real_t)size);
		cap[k] = at + basis.xform(vt * squash * (real_t)size);
		cap_center += cap[k];
	}
	cap_center /= (real_t)SIDES;
	Vector3 apex = cap_center + basis.xform(Vector3((real_t)rng.randf_range(-0.18, 0.18), (real_t)(peak_h * 0.28), (real_t)rng.randf_range(-0.18, 0.18)) * squash * (real_t)size);
	double tint = rng.randf_range(0.84, 1.06);
	Color col = scale_rgb(color, tint);
	double part = rng.randf();
	for (int k = 0; k < SIDES; k++) {
		int kn = (k + 1) % SIDES;
		Vector3 side_mid = (base[k] + base[kn] + cap[k] + cap[kn]) * 0.25f;
		out.quad(base[k], base[kn], cap[kn], cap[k], side_mid - at, col, (k & 1) == 0 ? EDGE_WEAR * 0.65 : 0.0, part);
		out.tri(cap[k], cap[kn], apex, Vector3(0.0f, 1.0f, 0.0f), col, 0.0, part);
	}
}

void build_crest_stones(Builder &out, const CellPath &path, int64_t cell_seed, const Color &rock, const Color &crest) {
	Rng rng = make_rng(cell_seed, 6);
	double L = path.length;
	int n = std::max(3, (int)(L / 0.75));
	for (int i = 0; i < n; i++) {
		double tm = (0.35 + (L - 0.7) * ((double)i + rng.randf_range(0.12, 0.88)) / (double)n) / L;
		double rk = rng.randf_range(-1.10, -0.18);
		double size_k = rng.randf_range(0.22, 0.44);
		bool use_crest = (rng.randf() < 0.45);
		Rng srng;
		srng.seed(rng.randi());
		double s = path.scale(tm);
		if (s < 0.3) {
			continue;
		}
		double r = rk * (0.35 + 0.65 * s);
		double size = size_k * s;
		Vector3 at = path.frame(tm, r, DECK_Y * s - 0.08);
		if (inside_cell(path, Vector2(at.x, at.z), size * 1.4 + 0.05)) {
			Color base_c = use_crest ? scale_rgb(crest, rng.randf_range(0.80, 0.96)) : scale_rgb(rock, rng.randf_range(0.84, 1.02));
			build_rock_chunk(out, at, size, Vector3(1.55f, 0.52f, 1.15f), srng, base_c);
		}
	}
}

void build_scree_stones(Builder &out, const CellPath &path, int64_t cell_seed, const Color &rock, const Color &scree) {
	Rng rng = make_rng(cell_seed, 7);
	double L = path.length;
	int n = std::max(4, (int)(L * 2.4));
	for (int i = 0; i < n; i++) {
		double tm = (0.3 + (L - 0.6) * ((double)i + rng.randf()) / (double)n) / L;
		bool boulder = (i % 3 == 0);
		double rk = boulder ? rng.randf_range(0.60, 1.05) : rng.randf_range(1.00, 1.65);
		double size = boulder ? rng.randf_range(0.16, 0.30) : rng.randf_range(0.08, 0.16);
		double z = boulder ? rng.randf_range(0.03, 0.05) : rng.randf_range(0.02, 0.04);
		Rng srng;
		srng.seed(rng.randi());
		double s = path.scale(tm);
		if (s < 0.2) {
			continue;
		}
		Vector3 at = path.frame(tm, rk * (0.35 + 0.65 * s), z);
		if (inside_cell(path, Vector2(at.x, at.z), size * 1.4 + 0.05)) {
			Color base_c = boulder ? scale_rgb(rock, rng.randf_range(0.76, 0.95)) : scale_rgb(scree, rng.randf_range(0.78, 0.98));
			build_rock_chunk(out, at, size, Vector3(1.30f, boulder ? 0.72f : 0.56f, 1.05f), srng, base_c);
		}
	}
}

void append_cell(Builder &out, const Array &c, int level, const Color &rock, const Color &scree, const Color &crest) {
	if (c.size() < 4) {
		return;
	}
	Vector2 pos = c[0];
	int from = (int)c[1];
	int to = (int)c[2];
	int64_t cell_seed = (int64_t)c[3];
	CellPath path(pos, from, to);
	build_body(out, path, cell_seed, level, rock, scree);
	build_deck(out, path, cell_seed, level, rock, scree, crest);
	if (path.joint_start) {
		build_joint(out, path, true, rock);
	}
	if (path.joint_end) {
		build_joint(out, path, false, rock);
	}
	build_blocks(out, path, cell_seed, rock);
	if (level <= 1) {
		build_front_blocks(out, path, cell_seed, rock);
		build_crest_stones(out, path, cell_seed, rock, crest);
	}
	if (level == 0) {
		build_scree_stones(out, path, cell_seed, rock, scree);
	}
}

} // namespace

void CliffWallNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("build_cells", "cells", "level"), &CliffWallNative::build_cells);
	ClassDB::bind_method(D_METHOD("build_job", "cells"), &CliffWallNative::build_job);
}

Array CliffWallNative::build_cells(const Array &cells, int level) const {
	if (level < 0 || level >= LEVELS || cells.is_empty()) {
		return Array();
	}
	const Color rock = Color(95.0f / 255.0f, 69.0f / 255.0f, 42.0f / 255.0f).srgb_to_linear();
	const Color scree = Color(72.0f / 255.0f, 53.0f / 255.0f, 33.0f / 255.0f).srgb_to_linear();
	const Color crest = Color(108.0f / 255.0f, 83.0f / 255.0f, 55.0f / 255.0f).srgb_to_linear();
	Builder out;
	for (int i = 0; i < (int)cells.size(); i++) {
		append_cell(out, cells[i], level, rock, scree, crest);
	}
	return out.to_arrays();
}

Dictionary CliffWallNative::build_job(const Array &cells) const {
	const Color rock = Color(95.0f / 255.0f, 69.0f / 255.0f, 42.0f / 255.0f).srgb_to_linear();
	const Color scree = Color(72.0f / 255.0f, 53.0f / 255.0f, 33.0f / 255.0f).srgb_to_linear();
	const Color crest = Color(108.0f / 255.0f, 83.0f / 255.0f, 55.0f / 255.0f).srgb_to_linear();
	Array arrays;
	arrays.resize(LEVELS);
	int triangles = 0;
	for (int level = 0; level < LEVELS; level++) {
		Builder out;
		for (int i = 0; i < (int)cells.size(); i++) {
			append_cell(out, cells[i], level, rock, scree, crest);
		}
		if (level == 0) {
			triangles = out.triangles();
		}
		arrays[level] = out.to_arrays();
	}
	Dictionary res;
	res["arrays"] = arrays;
	res["triangles"] = triangles;
	return res;
}
