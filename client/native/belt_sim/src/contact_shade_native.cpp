// SPDX-License-Identifier: GPL-3.0-or-later
#include "contact_shade_native.h"

#include <godot_cpp/classes/base_material3d.hpp>
#include <godot_cpp/classes/mesh.hpp>
#include <godot_cpp/classes/texture2d.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/aabb.hpp>
#include <godot_cpp/variant/basis.hpp>
#include <godot_cpp/variant/color.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_vector3_array.hpp>
#include <godot_cpp/variant/rect2.hpp>
#include <godot_cpp/variant/string.hpp>
#include <godot_cpp/variant/string_name.hpp>
#include <godot_cpp/variant/transform3d.hpp>
#include <godot_cpp/variant/variant.hpp>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <limits>
#include <unordered_map>
#include <vector>

using namespace godot;

namespace {

constexpr double FOOT_CELL = 0.25;
constexpr int MAX_FEET = 8;
constexpr double MAX_FOOT_POINTS = 2000000.0; // over them a model gets no feet: its ground edges are hundreds of tiles long
constexpr double FOOT_HEIGHT = 0.05;
constexpr double FLOATING = 0.12;
constexpr double REACH = 0.27;
constexpr double NEIGHBOUR_GAP = 2.0 * REACH;
constexpr double JOIN_SLACK = 0.03;

constexpr int MASK_SIZE = 64;
constexpr double MASK_MARGIN = 0.3;
constexpr double MASK_RANGE = 0.4;
constexpr double MASK_HEIGHT = 0.25;
constexpr double MASK_FALLOFF = 0.06;
constexpr double JOIN_EDGE = 0.15;
constexpr double JOIN_MAX = 2.6;
constexpr double UNDER = 0.5;

inline int64_t pack_i2(int32_t x, int32_t y) {
	return ((int64_t)x << 32) | (uint32_t)y;
}

inline int32_t floori_d(double v) {
	return (int32_t)std::floor(v);
}

inline int32_t ceili_d(double v) {
	return (int32_t)std::ceil(v);
}

inline int32_t roundi_d(double v) {
	return (int32_t)std::round(v);
}

inline double clampd(double v, double lo, double hi) {
	return v < lo ? lo : (v > hi ? hi : v);
}

struct CutEntry {
	int side;
	double line;
};

bool belt_surface_of(const Array &g) {
	if (g.is_empty()) {
		return false;
	}
	Variant keys_v = g[0];
	if (keys_v.get_type() != Variant::ARRAY) {
		return false;
	}
	Array keys = keys_v;
	if (keys.size() != 1 || keys[0].get_type() != Variant::ARRAY) {
		return false;
	}
	Array first_key = keys[0];
	if (first_key.is_empty() || first_key[0].get_type() != Variant::OBJECT) {
		return false;
	}
	Object *obj = first_key[0];
	BaseMaterial3D *base = Object::cast_to<BaseMaterial3D>(obj);
	if (base == nullptr) {
		return false;
	}
	return base->get_texture(BaseMaterial3D::TEXTURE_ALBEDO).is_valid() && base->get_name().to_lower().contains("belt_surface");
}

void rasterize_tris(const std::vector<float> &tris, double ox, double oz, double cell_x, double cell_y, int n, std::vector<float> &w) {
	w.assign((size_t)n * (size_t)n, 0.0f);
	for (size_t t = 0; t + 8 < tris.size(); t += 9) {
		double ax = ((double)tris[t] - ox) / cell_x - 0.5;
		double az = ((double)tris[t + 1] - oz) / cell_y - 0.5;
		double ah = (double)tris[t + 2];
		double bx = ((double)tris[t + 3] - ox) / cell_x - 0.5;
		double bz = ((double)tris[t + 4] - oz) / cell_y - 0.5;
		double bh = (double)tris[t + 5];
		double cx = ((double)tris[t + 6] - ox) / cell_x - 0.5;
		double cz = ((double)tris[t + 7] - oz) / cell_y - 0.5;
		double ch = (double)tris[t + 8];
		double den = (bz - cz) * (ax - cx) + (cx - bx) * (az - cz);
		if (std::abs(den) >= 2.0) {
			int x0 = std::max(ceili_d(std::min(ax, std::min(bx, cx))), 0);
			int x1 = std::min(floori_d(std::max(ax, std::max(bx, cx))), n - 1);
			int y0 = std::max(ceili_d(std::min(az, std::min(bz, cz))), 0);
			int y1 = std::min(floori_d(std::max(az, std::max(bz, cz))), n - 1);
			double inv = 1.0 / den;
			for (int y = y0; y <= y1; y++) {
				for (int x = x0; x <= x1; x++) {
					double b0 = ((bz - cz) * (x - cx) + (cx - bx) * (y - cz)) * inv;
					double b1 = ((cz - az) * (x - cx) + (ax - cx) * (y - cz)) * inv;
					double b2 = 1.0 - b0 - b1;
					if (b0 < -1e-4 || b1 < -1e-4 || b2 < -1e-4) {
						continue;
					}
					int idx = y * n + x;
					double f = 1.0 - clampd((b0 * ah + b1 * bh + b2 * ch) / MASK_HEIGHT, 0.0, 1.0);
					float f2 = (float)(f * f);
					if (f2 > w[idx]) {
						w[idx] = f2;
					}
				}
			}
			continue;
		}
		for (int e = 0; e < 3; e++) {
			double px = e == 0 ? ax : (e == 1 ? bx : cx);
			double pz = e == 0 ? az : (e == 1 ? bz : cz);
			double ph = e == 0 ? ah : (e == 1 ? bh : ch);
			double qx = e == 0 ? bx : (e == 1 ? cx : ax);
			double qz = e == 0 ? bz : (e == 1 ? cz : az);
			double qh = e == 0 ? bh : (e == 1 ? ch : ah);
			int steps = ceili_d(std::max(std::abs(qx - px), std::abs(qz - pz)) * 2.0) + 1;
			for (int k = 0; k <= steps; k++) {
				double f = (double)k / (double)steps;
				int x = roundi_d(px + (qx - px) * f);
				int y = roundi_d(pz + (qz - pz) * f);
				if (x >= 0 && y >= 0 && x < n && y < n) {
					double hh = 1.0 - clampd((ph + (qh - ph) * f) / MASK_HEIGHT, 0.0, 1.0);
					float h2 = (float)(hh * hh);
					int idx = y * n + x;
					if (h2 > w[idx]) {
						w[idx] = h2;
					}
				}
			}
		}
	}
}

PackedByteArray compute_distances(const float *w_in, int n, double cell_x, double cell_y, const std::vector<CutEntry> &cuts) {
	if (n <= 0) {
		return PackedByteArray();
	}
	const int total = n * n;
	std::vector<float> w_buf;
	const float *w = w_in;
	if (!cuts.empty()) {
		w_buf.assign(w_in, w_in + total);
		for (const CutEntry &c : cuts) {
			int edge = (c.side % 2 == 1) ? floori_d(c.line) : ceili_d(c.line);
			if (edge < 0) {
				edge = 0;
			} else if (edge >= n) {
				edge = n - 1;
			}
			for (int k = 0; k < n; k++) {
				for (int m = 0; m < n; m++) {
					bool past = (c.side % 2 == 1) ? ((double)m > c.line) : ((double)m < c.line);
					if (!past) {
						continue;
					}
					if (c.side < 2) {
						int dst = k * n + m;
						float src = w_in[k * n + edge];
						if (src > w_buf[dst]) {
							w_buf[dst] = src;
						}
					} else {
						int dst = m * n + k;
						float src = w_in[edge * n + k];
						if (src > w_buf[dst]) {
							w_buf[dst] = src;
						}
					}
				}
			}
		}
		w = w_buf.data();
	}

	const double inf = std::numeric_limits<double>::infinity();
	std::vector<double> cost(total, inf);
	std::vector<int> seed(total, -1);
	std::vector<double> dist(total, inf);
	for (int i = 0; i < total; i++) {
		if (w[i] > 0.0f) {
			double c = -MASK_FALLOFF * std::log((double)w[i]);
			if (c < MASK_RANGE) {
				cost[i] = c;
				seed[i] = i;
				dist[i] = c;
			}
		}
	}

	const double cx2 = cell_x * cell_x;
	const double cz2 = cell_y * cell_y;
	static const int forward[8] = { -1, 0, -1, -1, 0, -1, 1, -1 };
	static const int backward[8] = { 1, 0, 1, 1, 0, 1, -1, 1 };

	for (int sweep = 0; sweep < 2; sweep++) {
		bool back = (sweep == 1);
		const int *offs = back ? backward : forward;
		for (int yy = 0; yy < n; yy++) {
			int y = back ? (n - 1 - yy) : yy;
			for (int xx = 0; xx < n; xx++) {
				int x = back ? (n - 1 - xx) : xx;
				int i = y * n + x;
				double best = dist[i];
				if (best == 0.0) {
					continue;
				}
				int bs = seed[i];
				for (int k = 0; k < 8; k += 2) {
					int nx = x + offs[k];
					int ny = y + offs[k + 1];
					if (nx < 0 || ny < 0 || nx >= n || ny >= n) {
						continue;
					}
					int s = seed[ny * n + nx];
					if (s < 0 || s == bs) {
						continue;
					}
					int ddx = x - (s % n);
					int ddy = y - (s / n);
					double d = std::sqrt((double)(ddx * ddx) * cx2 + (double)(ddy * ddy) * cz2) + cost[s];
					if (d < best) {
						best = d;
						bs = s;
					}
				}
				dist[i] = best;
				seed[i] = bs;
			}
		}
	}

	PackedByteArray out;
	out.resize(total);
	uint8_t *out_w = out.ptrw();
	const double scale = 255.0 / MASK_RANGE;
	for (int i = 0; i < total; i++) {
		if (dist[i] < MASK_RANGE) {
			int v = roundi_d(dist[i] * scale);
			out_w[i] = (uint8_t)(v < 0 ? 0 : (v > 255 ? 255 : v));
		} else {
			out_w[i] = 255;
		}
	}
	for (const CutEntry &c : cuts) {
		for (int k = 0; k < n; k++) {
			for (int m = 0; m < n; m++) {
				bool past = (c.side % 2 == 1) ? ((double)m > c.line) : ((double)m < c.line);
				if (past) {
					out_w[c.side < 2 ? (k * n + m) : (m * n + k)] = 255;
				}
			}
		}
	}
	return out;
}

struct RingItem {
	double cx = 0.0;
	double cz = 0.0;
	double hx = 0.0;
	double hz = 0.0;
	double rim = 0.0;
	double patch = 0.0;
	double corner = 0.0;
	bool joins = false;
	bool is_mask = false;
	Transform3D quad;
	int64_t slot = 0;
	bool mask_joins = false;
};

struct RunKey {
	int axis;
	int64_t across_c;
	int64_t across_h;
	int64_t rim_q;

	bool operator==(const RunKey &o) const {
		return axis == o.axis && across_c == o.across_c && across_h == o.across_h && rim_q == o.rim_q;
	}
};

struct RunKeyHash {
	size_t operator()(const RunKey &k) const {
		uint64_t h = (uint64_t)k.axis * 14695981039346656037ULL;
		h = (h ^ (uint64_t)k.across_c) * 1099511628211ULL;
		h = (h ^ (uint64_t)k.across_h) * 1099511628211ULL;
		h = (h ^ (uint64_t)k.rim_q) * 1099511628211ULL;
		return (size_t)h;
	}
};

RingItem parse_ring(const Array &g) {
	RingItem r;
	int sz = (int)g.size();
	if (sz > 0) r.cx = (double)g[0];
	if (sz > 1) r.cz = (double)g[1];
	if (sz > 2) r.hx = (double)g[2];
	if (sz > 3) r.hz = (double)g[3];
	if (sz > 4) r.rim = (double)g[4];
	if (sz > 5) r.patch = (double)g[5];
	if (sz > 6) r.corner = (double)g[6];
	if (sz > 7) r.joins = (bool)g[7];
	if (sz > 8) {
		r.is_mask = true;
		r.quad = (Transform3D)g[8];
		r.slot = sz > 9 ? (int64_t)g[9] : 0;
		r.mask_joins = sz > 10 ? (bool)g[10] : false;
	}
	return r;
}

Array ring_to_array(const RingItem &r) {
	Array out;
	if (r.is_mask) {
		out.resize(11);
		out[0] = r.cx;
		out[1] = r.cz;
		out[2] = r.hx;
		out[3] = r.hz;
		out[4] = r.rim;
		out[5] = r.patch;
		out[6] = r.corner;
		out[7] = r.joins;
		out[8] = r.quad;
		out[9] = r.slot;
		out[10] = r.mask_joins;
	} else {
		out.resize(8);
		out[0] = r.cx;
		out[1] = r.cz;
		out[2] = r.hx;
		out[3] = r.hz;
		out[4] = r.rim;
		out[5] = r.patch;
		out[6] = r.corner;
		out[7] = r.joins;
	}
	return out;
}

std::vector<RingItem> join_rings(const std::vector<RingItem> &rings) {
	std::vector<RingItem> out;
	out.reserve(rings.size());
	std::unordered_map<RunKey, size_t, RunKeyHash> run_idx;
	std::vector<std::pair<int, std::vector<RingItem>>> runs;

	for (const RingItem &g : rings) {
		if (!g.joins || g.is_mask) {
			out.push_back(g);
			continue;
		}
		int axis = (g.hz >= g.hx) ? 1 : 0;
		double across_c = axis == 1 ? g.cx : g.cz;
		double across_h = axis == 1 ? g.hx : g.hz;
		RunKey key{ axis, roundi_d(across_c * 64.0), roundi_d(across_h * 64.0), roundi_d(g.rim * 64.0) };
		auto it = run_idx.find(key);
		if (it == run_idx.end()) {
			size_t idx = runs.size();
			run_idx[key] = idx;
			runs.push_back({ axis, { g } });
		} else {
			runs[it->second].second.push_back(g);
		}
	}

	for (auto &kv : runs) {
		int axis = kv.first;
		std::vector<RingItem> &list = kv.second;
		std::sort(list.begin(), list.end(), [axis](const RingItem &a, const RingItem &b) {
			double pa = axis == 0 ? a.cx : a.cz;
			double pb = axis == 0 ? b.cx : b.cz;
			return pa < pb;
		});
		RingItem cur = list[0];
		for (size_t i = 1; i < list.size(); i++) {
			const RingItem &g = list[i];
			double cur_c = axis == 0 ? cur.cx : cur.cz;
			double cur_h = axis == 0 ? cur.hx : cur.hz;
			double g_c = axis == 0 ? g.cx : g.cz;
			double g_h = axis == 0 ? g.hx : g.hz;
			double cur_end = cur_c + cur_h;
			double g_start = g_c - g_h;
			if (g_start <= cur_end + JOIN_SLACK) {
				double lo = cur_c - cur_h;
				double hi = std::max(cur_end, g_c + g_h);
				if (axis == 0) {
					cur.cx = (lo + hi) * 0.5;
					cur.hx = (hi - lo) * 0.5;
				} else {
					cur.cz = (lo + hi) * 0.5;
					cur.hz = (hi - lo) * 0.5;
				}
				cur.corner = std::min(cur.corner, g.corner);
			} else {
				out.push_back(cur);
				cur = g;
			}
		}
		out.push_back(cur);
	}
	return out;
}

std::vector<Color> compute_sides(const std::vector<RingItem> &rings) {
	std::unordered_map<int64_t, std::vector<int>> grid;
	grid.reserve(rings.size() * 4);
	for (int i = 0; i < (int)rings.size(); i++) {
		const RingItem &g = rings[i];
		int x0 = floori_d(g.cx - g.hx - NEIGHBOUR_GAP);
		int x1 = floori_d(g.cx + g.hx + NEIGHBOUR_GAP);
		int y0 = floori_d(g.cz - g.hz - NEIGHBOUR_GAP);
		int y1 = floori_d(g.cz + g.hz + NEIGHBOUR_GAP);
		for (int x = x0; x <= x1; x++) {
			for (int y = y0; y <= y1; y++) {
				grid[pack_i2(x, y)].push_back(i);
			}
		}
	}

	std::vector<Color> out(rings.size());
	std::vector<int> seen_stamp(rings.size(), -1);
	for (int i = 0; i < (int)rings.size(); i++) {
		const RingItem &g = rings[i];
		double s = g.rim;
		double side[4] = { s, s, s, s };
		int x0 = floori_d(g.cx - g.hx);
		int x1 = floori_d(g.cx + g.hx);
		int y0 = floori_d(g.cz - g.hz);
		int y1 = floori_d(g.cz + g.hz);
		for (int x = x0; x <= x1; x++) {
			for (int y = y0; y <= y1; y++) {
				auto it = grid.find(pack_i2(x, y));
				if (it == grid.end()) {
					continue;
				}
				for (int j : it->second) {
					if (j == i || seen_stamp[j] == i) {
						continue;
					}
					seen_stamp[j] = i;
					const RingItem &o = rings[j];
					if (o.rim <= 0.0) {
						continue;
					}
					double dx = std::abs(o.cx - g.cx) - o.hx - g.hx;
					double dz = std::abs(o.cz - g.cz) - o.hz - g.hz;
					if (g.is_mask && o.is_mask && g.mask_joins && o.mask_joins && dx < JOIN_SLACK && dz < JOIN_SLACK) {
						continue;
					}
					if (dx < NEIGHBOUR_GAP && dz < 0.0) {
						int k = (o.cx > g.cx) ? 0 : 1;
						double val = s * (0.5 + 0.5 * clampd(dx / NEIGHBOUR_GAP, 0.0, 1.0));
						if (val < side[k]) side[k] = val;
					} else if (dz < NEIGHBOUR_GAP && dx < 0.0) {
						int k = (o.cz > g.cz) ? 2 : 3;
						double val = s * (0.5 + 0.5 * clampd(dz / NEIGHBOUR_GAP, 0.0, 1.0));
						if (val < side[k]) side[k] = val;
					}
				}
			}
		}
		out[i] = Color((float)side[0], (float)side[1], (float)side[2], (float)side[3]);
	}
	return out;
}

inline void pack_instance(float *p, const Transform3D &t, const Color &col, const Color &cust) {
	p[0] = (float)t.basis.rows[0][0];
	p[1] = (float)t.basis.rows[0][1];
	p[2] = (float)t.basis.rows[0][2];
	p[3] = (float)t.origin.x;
	p[4] = (float)t.basis.rows[1][0];
	p[5] = (float)t.basis.rows[1][1];
	p[6] = (float)t.basis.rows[1][2];
	p[7] = (float)t.origin.y;
	p[8] = (float)t.basis.rows[2][0];
	p[9] = (float)t.basis.rows[2][1];
	p[10] = (float)t.basis.rows[2][2];
	p[11] = (float)t.origin.z;
	p[12] = col.r;
	p[13] = col.g;
	p[14] = col.b;
	p[15] = col.a;
	p[16] = cust.r;
	p[17] = cust.g;
	p[18] = cust.b;
	p[19] = cust.a;
}

} // namespace

void ContactShadeNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("feet_of", "groups"), &ContactShadeNative::feet_of);
	ClassDB::bind_method(D_METHOD("distances", "w_in", "n", "cell", "cuts"), &ContactShadeNative::distances);
	ClassDB::bind_method(D_METHOD("mask_of", "groups", "parts", "joins", "belt_under"), &ContactShadeNative::mask_of);
	ClassDB::bind_method(D_METHOD("silo_mask_of", "mesh", "hole_spec"), &ContactShadeNative::silo_mask_of);
	ClassDB::bind_method(D_METHOD("silo_feet_of", "mesh", "hole_spec"), &ContactShadeNative::silo_feet_of);
	ClassDB::bind_method(D_METHOD("joined", "rings"), &ContactShadeNative::joined);
	ClassDB::bind_method(D_METHOD("sides", "rings"), &ContactShadeNative::sides);
	ClassDB::bind_method(D_METHOD("prepare", "rings", "patch_reach"), &ContactShadeNative::prepare);
}

Array ContactShadeNative::feet_of(const Array &groups) const {
	double low = std::numeric_limits<double>::infinity();
	const int ng = (int)groups.size();
	std::vector<std::vector<uint8_t>> used_by(ng);
	for (int gi = 0; gi < ng; gi++) {
		Array g = groups[gi];
		Array a = g[1];
		PackedVector3Array v = a[Mesh::ARRAY_VERTEX];
		int nv = (int)v.size();
		const Vector3 *vp = v.ptr();
		std::vector<uint8_t> &used = used_by[gi];
		Variant idx_v = a[Mesh::ARRAY_INDEX];
		if (idx_v.get_type() == Variant::PACKED_INT32_ARRAY) {
			used.assign(nv, 0);
			PackedInt32Array idx = idx_v;
			int ni = (int)idx.size();
			const int32_t *ip = idx.ptr();
			for (int k = 0; k < ni; k++) {
				int32_t vi = ip[k];
				if (vi >= 0 && vi < nv) {
					used[vi] = 1;
				}
			}
		} else {
			used.assign(nv, 1);
		}
		for (int i = 0; i < nv; i++) {
			if (used[i] == 1 && (double)vp[i].y < low) {
				low = (double)vp[i].y;
			}
		}
	}
	if (low > FLOATING || !std::isfinite(low)) {
		return Array();
	}

	const double top = low + FOOT_HEIGHT;
	std::vector<Vector2> points;
	for (int gi = 0; gi < ng; gi++) {
		Array g = groups[gi];
		Array a = g[1];
		PackedVector3Array v = a[Mesh::ARRAY_VERTEX];
		int nv = (int)v.size();
		const Vector3 *vp = v.ptr();
		const std::vector<uint8_t> &used = used_by[gi];
		std::vector<uint8_t> on_ground(nv, 0);
		bool any = false;
		for (int i = 0; i < nv; i++) {
			if (used[i] == 1 && (double)vp[i].y <= top) {
				on_ground[i] = 1;
				any = true;
				points.push_back(Vector2(vp[i].x, vp[i].z));
			}
		}
		Variant idx_v = a[Mesh::ARRAY_INDEX];
		if (!any || idx_v.get_type() != Variant::PACKED_INT32_ARRAY) {
			continue;
		}
		PackedInt32Array ix = idx_v;
		int ni = (int)ix.size();
		const int32_t *ip = ix.ptr();
		for (int t = 0; t < ni - 2; t += 3) {
			int32_t t0 = ip[t], t1 = ip[t + 1], t2 = ip[t + 2];
			if ((int)on_ground[t0] + (int)on_ground[t1] + (int)on_ground[t2] < 2) {
				continue;
			}
			for (int e = 0; e < 3; e++) {
				int32_t i0 = ip[t + e];
				int32_t i1 = ip[t + (e + 1) % 3];
				if (on_ground[i0] == 0 || on_ground[i1] == 0) {
					continue;
				}
				Vector2 a2(vp[i0].x, vp[i0].z);
				Vector2 b2(vp[i1].x, vp[i1].z);
				const double wanted = (double)a2.distance_to(b2) / (FOOT_CELL * 0.5);
				if (!(wanted + (double)points.size() < MAX_FOOT_POINTS)) { // (not a number either)
					return Array();
				}
				int steps = (int)wanted;
				for (int k = 1; k < steps; k++) {
					points.push_back(a2.lerp(b2, (real_t)k / (real_t)steps));
				}
			}
		}
	}
	if (points.empty()) {
		return Array();
	}

	std::unordered_map<int64_t, int> cells;
	std::vector<int64_t> cell_keys;
	cells.reserve(points.size());
	for (const Vector2 &q : points) {
		int64_t key = pack_i2(floori_d((double)q.x / FOOT_CELL), floori_d((double)q.y / FOOT_CELL));
		if (cells.find(key) == cells.end()) {
			cells[key] = -1;
			cell_keys.push_back(key);
		}
	}

	int pieces = 0;
	std::vector<int64_t> stack;
	for (int64_t start : cell_keys) {
		if (cells[start] >= 0) {
			continue;
		}
		stack.clear();
		stack.push_back(start);
		cells[start] = pieces;
		while (!stack.empty()) {
			int64_t c = stack.back();
			stack.pop_back();
			int32_t cx = (int32_t)(c >> 32);
			int32_t cy = (int32_t)(c & 0xffffffff);
			for (int dx = -1; dx <= 1; dx++) {
				for (int dy = -1; dy <= 1; dy++) {
					int64_t nk = pack_i2(cx + dx, cy + dy);
					auto it = cells.find(nk);
					if (it != cells.end() && it->second < 0) {
						it->second = pieces;
						stack.push_back(nk);
					}
				}
			}
		}
		pieces++;
	}

	std::vector<std::vector<Vector2>> by_piece;
	if (pieces > MAX_FEET) {
		by_piece.push_back(std::move(points));
	} else {
		by_piece.resize(pieces);
		for (const Vector2 &q : points) {
			int k = cells[pack_i2(floori_d((double)q.x / FOOT_CELL), floori_d((double)q.y / FOOT_CELL))];
			by_piece[k].push_back(q);
		}
	}

	const double denom = 1.0 - 1.0 / std::sqrt(2.0);
	Array out;
	for (const std::vector<Vector2> &foot : by_piece) {
		if (foot.empty()) {
			continue;
		}
		double lox = std::numeric_limits<double>::infinity();
		double loy = std::numeric_limits<double>::infinity();
		double hix = -std::numeric_limits<double>::infinity();
		double hiy = -std::numeric_limits<double>::infinity();
		for (const Vector2 &q : foot) {
			if (q.x < lox) lox = q.x;
			if (q.y < loy) loy = q.y;
			if (q.x > hix) hix = q.x;
			if (q.y > hiy) hiy = q.y;
		}
		const double cx_arr[4] = { lox, hix, lox, hix };
		const double cy_arr[4] = { loy, loy, hiy, hiy };
		double gaps = 0.0;
		for (int ci = 0; ci < 4; ci++) {
			double near_sq = std::numeric_limits<double>::infinity();
			for (const Vector2 &q : foot) {
				double dx = (double)q.x - cx_arr[ci];
				double dy = (double)q.y - cy_arr[ci];
				double d2 = dx * dx + dy * dy;
				if (d2 < near_sq) {
					near_sq = d2;
				}
			}
			gaps += std::sqrt(near_sq);
		}
		double hx = (hix - lox) * 0.5;
		double hy = (hiy - loy) * 0.5;
		double max_r = std::max(std::min(hx, hy), 0.02);
		double radius = clampd(gaps * 0.25 / denom, 0.02, max_r);
		Array entry;
		entry.resize(2);
		entry[0] = Rect2((real_t)lox, (real_t)loy, (real_t)(hix - lox), (real_t)(hiy - loy));
		entry[1] = radius;
		out.append(entry);
	}
	return out;
}

PackedByteArray ContactShadeNative::distances(const PackedFloat32Array &w_in, int n, const Vector2 &cell, const Dictionary &cuts) const {
	if (n <= 0 || (int)w_in.size() < n * n) {
		return PackedByteArray();
	}
	std::vector<CutEntry> cut_vec;
	Array keys = cuts.keys();
	cut_vec.reserve(keys.size());
	for (int i = 0; i < (int)keys.size(); i++) {
		int side = (int)keys[i];
		double line = (double)cuts[keys[i]];
		cut_vec.push_back({ side, line });
	}
	return compute_distances(w_in.ptr(), n, (double)cell.x, (double)cell.y, cut_vec);
}

Array ContactShadeNative::mask_of(const Array &groups, const Array &parts, bool joins, bool belt_under) const {
	double low = std::numeric_limits<double>::infinity();
	for (int gi = 0; gi < (int)groups.size(); gi++) {
		Array g = groups[gi];
		Array a = g[1];
		PackedVector3Array v = a[Mesh::ARRAY_VERTEX];
		int nv = (int)v.size();
		const Vector3 *vp = v.ptr();
		Variant idx_v = a[Mesh::ARRAY_INDEX];
		if (idx_v.get_type() == Variant::PACKED_INT32_ARRAY) {
			PackedInt32Array idx = idx_v;
			int ni = (int)idx.size();
			const int32_t *ip = idx.ptr();
			for (int k = 0; k < ni; k++) {
				int32_t vi = ip[k];
				if (vi >= 0 && vi < nv && (double)vp[vi].y < low) {
					low = (double)vp[vi].y;
				}
			}
		} else {
			for (int i = 0; i < nv; i++) {
				if ((double)vp[i].y < low) {
					low = (double)vp[i].y;
				}
			}
		}
	}
	if (low > FLOATING || !std::isfinite(low)) {
		return Array();
	}

	std::vector<Array> all;
	all.reserve(groups.size() + parts.size() * 2);
	for (int gi = 0; gi < (int)groups.size(); gi++) {
		all.push_back(groups[gi]);
	}
	for (int pi = 0; pi < (int)parts.size(); pi++) {
		Array p = parts[pi];
		Array pg = p[2];
		for (int gi = 0; gi < (int)pg.size(); gi++) {
			all.push_back(pg[gi]);
		}
	}

	std::vector<float> tris;
	double lox = std::numeric_limits<double>::infinity();
	double loz = std::numeric_limits<double>::infinity();
	double hix = -std::numeric_limits<double>::infinity();
	double hiz = -std::numeric_limits<double>::infinity();
	double flox = std::numeric_limits<double>::infinity();
	double floz = std::numeric_limits<double>::infinity();
	double fhix = -std::numeric_limits<double>::infinity();
	double fhiz = -std::numeric_limits<double>::infinity();
	const double top = low + MASK_HEIGHT;
	const double foot_top = low + FOOT_HEIGHT;

	for (const Array &g : all) {
		Array a = g[1];
		PackedVector3Array v = a[Mesh::ARRAY_VERTEX];
		int nv = (int)v.size();
		const Vector3 *vp = v.ptr();
		Variant idx_v = a[Mesh::ARRAY_INDEX];
		bool has_idx = (idx_v.get_type() == Variant::PACKED_INT32_ARRAY);
		PackedInt32Array ix;
		const int32_t *ip = nullptr;
		int ni = nv;
		if (has_idx) {
			ix = idx_v;
			ni = (int)ix.size();
			ip = ix.ptr();
		}

		Variant norms_v = a[Mesh::ARRAY_NORMAL];
		PackedVector3Array norms;
		const Vector3 *np = nullptr;
		bool skip_under = false;
		if (!belt_under && belt_surface_of(g) && norms_v.get_type() == Variant::PACKED_VECTOR3_ARRAY) {
			norms = norms_v;
			if ((int)norms.size() == nv) {
				skip_under = true;
				np = norms.ptr();
			}
		}

		std::vector<uint8_t> near(nv, 0);
		for (int i = 0; i < nv; i++) {
			if ((double)vp[i].y <= top) {
				near[i] = 1;
			}
		}

		for (int t = 0; t < ni - 2; t += 3) {
			int32_t i0 = has_idx ? ip[t] : t;
			int32_t i1 = has_idx ? ip[t + 1] : (t + 1);
			int32_t i2 = has_idx ? ip[t + 2] : (t + 2);
			if (near[i0] + near[i1] + near[i2] == 0) {
				continue;
			}
			if (skip_under && ((double)np[i0].y + (double)np[i1].y + (double)np[i2].y) / 3.0 < -UNDER) {
				continue;
			}
			const int32_t tri_idx[3] = { i0, i1, i2 };
			for (int k = 0; k < 3; k++) {
				const Vector3 &p = vp[tri_idx[k]];
				if (p.x < lox) lox = p.x;
				if (p.z < loz) loz = p.z;
				if (p.x > hix) hix = p.x;
				if (p.z > hiz) hiz = p.z;
				if ((double)p.y <= foot_top) {
					if (p.x < flox) flox = p.x;
					if (p.z < floz) floz = p.z;
					if (p.x > fhix) fhix = p.x;
					if (p.z > fhiz) fhiz = p.z;
				}
				tris.push_back(p.x);
				tris.push_back(p.z);
				tris.push_back((float)((double)p.y - low));
			}
		}
	}

	if (tris.empty()) {
		return Array();
	}

	double rx = lox - MASK_MARGIN;
	double rz = loz - MASK_MARGIN;
	double rw = (hix - lox) + MASK_MARGIN * 2.0;
	double rh = (hiz - loz) + MASK_MARGIN * 2.0;
	Rect2 region((real_t)rx, (real_t)rz, (real_t)rw, (real_t)rh);
	const int n = MASK_SIZE;
	double cell_x = (double)region.size.x / (double)n;
	double cell_y = (double)region.size.y / (double)n;
	double ox = (double)region.position.x;
	double oz = (double)region.position.y;

	std::vector<float> w;
	rasterize_tris(tris, ox, oz, cell_x, cell_y, n, w);

	std::vector<CutEntry> no_cuts;
	PackedByteArray plain_bytes = compute_distances(w.data(), n, cell_x, cell_y, no_cuts);

	std::vector<CutEntry> cuts;
	if (joins && std::isfinite(flox) && std::min(fhix - flox, fhiz - floz) <= JOIN_MAX) {
		const double ends[4] = { flox, fhix, floz, fhiz };
		for (int side = 0; side < 4; side++) {
			double line = std::round(ends[side] * 2.0) * 0.5;
			if (std::abs(ends[side] - line) <= JOIN_EDGE) {
				int axis = side < 2 ? 0 : 1;
				double pos_ax = axis == 0 ? ox : oz;
				double cell_ax = axis == 0 ? cell_x : cell_y;
				cuts.push_back({ side, (line - pos_ax) / cell_ax - 0.5 });
			}
		}
	}
	PackedByteArray joined_bytes = cuts.empty() ? PackedByteArray() : compute_distances(w.data(), n, cell_x, cell_y, cuts);

	Array out;
	out.resize(3);
	out[0] = region;
	out[1] = plain_bytes;
	out[2] = joined_bytes;
	return out;
}

Array ContactShadeNative::silo_mask_of(const Ref<ArrayMesh> &mesh, const Vector3 &hole_spec) const {
	if (mesh.is_null()) {
		return Array();
	}
	const double hcx = (double)hole_spec.x;
	const double hcz = (double)hole_spec.y;
	const double clear_r = (double)hole_spec.z + 0.12;
	const double top = MASK_HEIGHT;

	std::vector<float> tris;
	double lox = std::numeric_limits<double>::infinity();
	double loz = std::numeric_limits<double>::infinity();
	double hix = -std::numeric_limits<double>::infinity();
	double hiz = -std::numeric_limits<double>::infinity();

	static const StringName s_f3d_arrays("f3d_arrays");
	Array meta_arr;
	if (mesh->has_meta(s_f3d_arrays)) {
		Variant mv = mesh->get_meta(s_f3d_arrays);
		if (mv.get_type() == Variant::ARRAY) {
			meta_arr = mv;
		}
	}

	const int sc = mesh->get_surface_count();
	for (int si = 0; si < sc; si++) {
		Array a = (si < (int)meta_arr.size()) ? Array(meta_arr[si]) : mesh->surface_get_arrays(si);
		if (a.is_empty() || a.size() <= Mesh::ARRAY_VERTEX || a[Mesh::ARRAY_VERTEX].get_type() != Variant::PACKED_VECTOR3_ARRAY) {
			continue;
		}
		PackedVector3Array v = a[Mesh::ARRAY_VERTEX];
		int nv = (int)v.size();
		const Vector3 *vp = v.ptr();
		Variant idx_v = (a.size() > Mesh::ARRAY_INDEX) ? a[Mesh::ARRAY_INDEX] : Variant();
		bool has_idx = (idx_v.get_type() == Variant::PACKED_INT32_ARRAY);
		PackedInt32Array ix;
		const int32_t *ip = nullptr;
		int ni = nv;
		if (has_idx) {
			ix = idx_v;
			ni = (int)ix.size();
			ip = ix.ptr();
		}

		std::vector<uint8_t> near(nv, 0);
		for (int i = 0; i < nv; i++) {
			double y = (double)vp[i].y;
			if (y >= -0.08 && y <= top) {
				near[i] = 1;
			}
		}

		for (int t = 0; t < ni - 2; t += 3) {
			int32_t i0 = has_idx ? ip[t] : t;
			int32_t i1 = has_idx ? ip[t + 1] : (t + 1);
			int32_t i2 = has_idx ? ip[t + 2] : (t + 2);
			if (near[i0] + near[i1] + near[i2] == 0) {
				continue;
			}
			const Vector3 &p0 = vp[i0];
			const Vector3 &p1 = vp[i1];
			const Vector3 &p2 = vp[i2];
			if (std::max(p0.y, std::max(p1.y, p2.y)) < -0.05f) {
				continue;
			}
			double cx = ((double)p0.x + (double)p1.x + (double)p2.x) / 3.0;
			double cz = ((double)p0.z + (double)p1.z + (double)p2.z) / 3.0;
			if (std::hypot(cx - hcx, cz - hcz) < clear_r) {
				continue;
			}
			const Vector3 *ps[3] = { &p0, &p1, &p2 };
			for (int k = 0; k < 3; k++) {
				const Vector3 &p = *ps[k];
				if (p.x < lox) lox = p.x;
				if (p.z < loz) loz = p.z;
				if (p.x > hix) hix = p.x;
				if (p.z > hiz) hiz = p.z;
				tris.push_back(p.x);
				tris.push_back(p.z);
				tris.push_back(std::max(p.y, 0.0f));
			}
		}
	}

	if (tris.empty()) {
		return Array();
	}

	Rect2 region((real_t)(lox - MASK_MARGIN), (real_t)(loz - MASK_MARGIN),
			(real_t)((hix - lox) + MASK_MARGIN * 2.0), (real_t)((hiz - loz) + MASK_MARGIN * 2.0));
	const int n = MASK_SIZE;
	double cell_x = (double)region.size.x / (double)n;
	double cell_y = (double)region.size.y / (double)n;
	double ox = (double)region.position.x;
	double oz = (double)region.position.y;

	std::vector<float> w;
	rasterize_tris(tris, ox, oz, cell_x, cell_y, n, w);

	for (int y = 0; y < n; y++) {
		double wz = oz + ((double)y + 0.5) * cell_y;
		for (int x = 0; x < n; x++) {
			double wx = ox + ((double)x + 0.5) * cell_x;
			if (std::hypot(wx - hcx, wz - hcz) < clear_r) {
				w[y * n + x] = 0.0f;
			}
		}
	}

	std::vector<CutEntry> no_cuts;
	PackedByteArray bytes = compute_distances(w.data(), n, cell_x, cell_y, no_cuts);
	uint8_t *bp = bytes.ptrw();
	for (int y = 0; y < n; y++) {
		double wz = oz + ((double)y + 0.5) * cell_y;
		for (int x = 0; x < n; x++) {
			double wx = ox + ((double)x + 0.5) * cell_x;
			if (std::hypot(wx - hcx, wz - hcz) < clear_r) {
				bp[y * n + x] = 255;
			}
		}
	}

	Array out;
	out.resize(3);
	out[0] = region;
	out[1] = bytes;
	out[2] = PackedByteArray();
	return out;
}

Array ContactShadeNative::silo_feet_of(const Ref<ArrayMesh> &mesh, const Vector3 &hole_spec) const {
	if (mesh.is_null()) {
		return Array();
	}
	const double hcx = (double)hole_spec.x;
	const double hcz = (double)hole_spec.y;
	const double min_r = (double)hole_spec.z + 0.05;

	double lox = std::numeric_limits<double>::infinity();
	double loz = std::numeric_limits<double>::infinity();
	double hix = -std::numeric_limits<double>::infinity();
	double hiz = -std::numeric_limits<double>::infinity();
	std::vector<Vector2> pts;

	static const StringName s_f3d_arrays("f3d_arrays");
	Array meta_arr;
	if (mesh->has_meta(s_f3d_arrays)) {
		Variant mv = mesh->get_meta(s_f3d_arrays);
		if (mv.get_type() == Variant::ARRAY) {
			meta_arr = mv;
		}
	}

	const int sc = mesh->get_surface_count();
	for (int si = 0; si < sc; si++) {
		Array a = (si < (int)meta_arr.size()) ? Array(meta_arr[si]) : mesh->surface_get_arrays(si);
		if (a.is_empty() || a.size() <= Mesh::ARRAY_VERTEX || a[Mesh::ARRAY_VERTEX].get_type() != Variant::PACKED_VECTOR3_ARRAY) {
			continue;
		}
		PackedVector3Array verts = a[Mesh::ARRAY_VERTEX];
		int nv = (int)verts.size();
		const Vector3 *vp = verts.ptr();
		for (int i = 0; i < nv; i++) {
			const Vector3 &p = vp[i];
			if (p.y < -0.05f || p.y > 0.15f) {
				continue;
			}
			if (std::hypot((double)p.x - hcx, (double)p.z - hcz) < min_r) {
				continue;
			}
			if (p.x < lox) lox = p.x;
			if (p.z < loz) loz = p.z;
			if (p.x > hix) hix = p.x;
			if (p.z > hiz) hiz = p.z;
			pts.push_back(Vector2(p.x, p.z));
		}
	}

	if (pts.empty()) {
		return Array();
	}

	const double cx_arr[4] = { lox, hix, lox, hix };
	const double cz_arr[4] = { loz, loz, hiz, hiz };
	double gaps = 0.0;
	for (int ci = 0; ci < 4; ci++) {
		double nearest = std::numeric_limits<double>::infinity();
		for (const Vector2 &q : pts) {
			double dx = (double)q.x - cx_arr[ci];
			double dz = (double)q.y - cz_arr[ci];
			double d2 = dx * dx + dz * dz;
			if (d2 < nearest) {
				nearest = d2;
			}
		}
		gaps += std::sqrt(nearest);
	}
	double hx = (hix - lox) * 0.5;
	double hz = (hiz - loz) * 0.5;
	double denom = 1.0 - 1.0 / std::sqrt(2.0);
	double radius = clampd(gaps * 0.25 / denom, 0.02, std::max(std::min(hx, hz), 0.02));
	Array entry;
	entry.resize(2);
	entry[0] = Rect2((real_t)lox, (real_t)loz, (real_t)(hix - lox), (real_t)(hiz - loz));
	entry[1] = radius;
	Array out;
	out.append(entry);
	return out;
}

Array ContactShadeNative::joined(const Array &rings) const {
	std::vector<RingItem> parsed;
	parsed.reserve(rings.size());
	for (int i = 0; i < (int)rings.size(); i++) {
		parsed.push_back(parse_ring(rings[i]));
	}
	std::vector<RingItem> res = join_rings(parsed);
	Array out;
	out.resize(res.size());
	for (int i = 0; i < (int)res.size(); i++) {
		out[i] = ring_to_array(res[i]);
	}
	return out;
}

Array ContactShadeNative::sides(const Array &rings) const {
	std::vector<RingItem> parsed;
	parsed.reserve(rings.size());
	for (int i = 0; i < (int)rings.size(); i++) {
		parsed.push_back(parse_ring(rings[i]));
	}
	std::vector<Color> res = compute_sides(parsed);
	Array out;
	out.resize(res.size());
	for (int i = 0; i < (int)res.size(); i++) {
		out[i] = res[i];
	}
	return out;
}

Dictionary ContactShadeNative::prepare(const Array &rings, double patch_reach) const {
	Dictionary out;
	if (rings.is_empty()) {
		out["empty"] = true;
		out["box_count"] = 0;
		out["box_buf"] = PackedFloat32Array();
		out["box_aabb"] = AABB();
		out["mask_count"] = 0;
		out["mask_buf"] = PackedFloat32Array();
		out["mask_aabb"] = AABB();
		return out;
	}
	if (patch_reach < 0.0) {
		patch_reach = REACH;
	}

	std::vector<RingItem> parsed;
	parsed.reserve(rings.size());
	for (int i = 0; i < (int)rings.size(); i++) {
		parsed.push_back(parse_ring(rings[i]));
	}
	std::vector<RingItem> joined_list = join_rings(parsed);
	std::vector<Color> all_sides = compute_sides(joined_list);

	std::vector<size_t> mask_idx;
	std::vector<size_t> box_idx;
	mask_idx.reserve(joined_list.size());
	box_idx.reserve(joined_list.size());
	for (size_t i = 0; i < joined_list.size(); i++) {
		if (joined_list[i].is_mask) {
			mask_idx.push_back(i);
		} else {
			box_idx.push_back(i);
		}
	}

	PackedFloat32Array mask_buf;
	AABB mask_aabb;
	const int mask_count = (int)mask_idx.size();
	if (mask_count > 0) {
		mask_buf.resize((int64_t)mask_count * 20);
		float *mp = mask_buf.ptrw();
		double mlox = std::numeric_limits<double>::infinity();
		double mloz = std::numeric_limits<double>::infinity();
		double mhix = -std::numeric_limits<double>::infinity();
		double mhiz = -std::numeric_limits<double>::infinity();
		static const Vector3 corners[4] = {
			Vector3(-1.0f, 0.0f, -1.0f),
			Vector3(1.0f, 0.0f, -1.0f),
			Vector3(-1.0f, 0.0f, 1.0f),
			Vector3(1.0f, 0.0f, 1.0f)
		};
		for (int i = 0; i < mask_count; i++) {
			size_t idx = mask_idx[i];
			const RingItem &g = joined_list[idx];
			pack_instance(mp + i * 20, g.quad, all_sides[idx], Color((float)(-1.0 - (double)g.slot), 0.0f, 0.0f, (float)g.patch));
			for (int ci = 0; ci < 4; ci++) {
				Vector3 w = g.quad.xform(corners[ci]);
				if (w.x < mlox) mlox = w.x;
				if (w.z < mloz) mloz = w.z;
				if (w.x > mhix) mhix = w.x;
				if (w.z > mhiz) mhiz = w.z;
			}
		}
		mask_aabb = AABB(Vector3((real_t)mlox, 0.0f, (real_t)mloz), Vector3((real_t)(mhix - mlox), 0.05f, (real_t)(mhiz - mloz)));
	}

	PackedFloat32Array box_buf;
	const int box_count = (int)box_idx.size();
	double lox = std::numeric_limits<double>::infinity();
	double loz = std::numeric_limits<double>::infinity();
	double hix = -std::numeric_limits<double>::infinity();
	double hiz = -std::numeric_limits<double>::infinity();
	if (box_count == 0) {
		lox = loz = hix = hiz = 0.0;
	} else {
		box_buf.resize((int64_t)box_count * 20);
		float *bp = box_buf.ptrw();
		for (int i = 0; i < box_count; i++) {
			size_t idx = box_idx[i];
			const RingItem &g = joined_list[idx];
			double reach = g.patch > 0.0 ? patch_reach : REACH;
			Transform3D t(Basis(), Vector3((real_t)g.cx, 0.0f, (real_t)g.cz));
			pack_instance(bp + i * 20, t, all_sides[idx], Color((float)g.hx, (float)g.hz, (float)g.corner, (float)g.patch));
			if (g.cx - g.hx - reach < lox) lox = g.cx - g.hx - reach;
			if (g.cz - g.hz - reach < loz) loz = g.cz - g.hz - reach;
			if (g.cx + g.hx + reach > hix) hix = g.cx + g.hx + reach;
			if (g.cz + g.hz + reach > hiz) hiz = g.cz + g.hz + reach;
		}
	}
	AABB box_aabb(Vector3((real_t)lox, 0.0f, (real_t)loz), Vector3((real_t)(hix - lox), 0.05f, (real_t)(hiz - loz)));

	out["empty"] = false;
	out["box_count"] = box_count;
	out["box_buf"] = box_buf;
	out["box_aabb"] = box_aabb;
	out["mask_count"] = mask_count;
	out["mask_buf"] = mask_buf;
	out["mask_aabb"] = mask_aabb;
	return out;
}
