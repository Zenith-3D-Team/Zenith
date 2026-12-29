// SPDX-License-Identifier: GPL-3.0-or-later
#include "model_lod_native.h"

#include <godot_cpp/classes/mesh.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_color_array.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_float64_array.hpp>
#include <godot_cpp/variant/packed_int64_array.hpp>
#include <godot_cpp/variant/packed_vector2_array.hpp>
#include <godot_cpp/variant/packed_vector4_array.hpp>
#include <godot_cpp/variant/vector2.hpp>
#include <godot_cpp/variant/vector3.hpp>
#include <godot_cpp/variant/vector3i.hpp>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <limits>
#include <unordered_map>
#include <unordered_set>
#include <utility>
#include <vector>

using namespace godot;

namespace {

constexpr float KEEP_PARTS = 3.0f;
constexpr float BOUNDS_SLACK = 1.5f;
constexpr double COPLANAR_EPS = 0.003;
constexpr double PI_D = 3.14159265358979323846;
constexpr double TAU_D = PI_D * 2.0;

struct Key4 {
	int32_t x;
	int32_t y;
	int32_t z;
	int32_t w;
	bool operator==(const Key4 &o) const { return x == o.x && y == o.y && z == o.z && w == o.w; }
};

struct Key4Hash {
	size_t operator()(const Key4 &k) const {
		uint64_t h = (uint64_t)(uint32_t)k.x * 73856093ULL;
		h ^= (uint64_t)(uint32_t)k.y * 19349663ULL;
		h ^= (uint64_t)(uint32_t)k.z * 83492791ULL;
		h ^= (uint64_t)(uint32_t)k.w * 2654435761ULL;
		h ^= h >> 33;
		h *= 0xff51afd7ed558ccdULL;
		h ^= h >> 33;
		return (size_t)h;
	}
};

struct Key3 {
	int32_t x;
	int32_t y;
	int32_t z;
	bool operator==(const Key3 &o) const { return x == o.x && y == o.y && z == o.z; }
};

struct Key3Hash {
	size_t operator()(const Key3 &k) const {
		uint64_t h = (uint64_t)(uint32_t)k.x * 73856093ULL;
		h ^= (uint64_t)(uint32_t)k.y * 19349663ULL;
		h ^= (uint64_t)(uint32_t)k.z * 83492791ULL;
		h ^= h >> 33;
		h *= 0xff51afd7ed558ccdULL;
		h ^= h >> 33;
		return (size_t)h;
	}
};

inline double fposmod_d(double x, double y) {
	double v = std::fmod(x, y);
	if ((v < 0.0 && y > 0.0) || (v > 0.0 && y < 0.0)) {
		v += y;
	}
	if (v == 0.0) {
		v = 0.0;
	}
	return v;
}

inline int32_t uf_root(std::vector<int32_t> &up, int32_t k) {
	while (up[k] != k) {
		up[k] = up[up[k]];
		k = up[k];
	}
	return k;
}

inline bool aabb_close(const AABB &a, const AABB &b, float slack) {
	const Vector3 d1 = (a.position - b.position).abs();
	const Vector3 d2 = (a.get_end() - b.get_end()).abs();
	return std::max({ d1.x, d1.y, d1.z }) <= slack && std::max({ d2.x, d2.y, d2.z }) <= slack;
}

struct CoplanarTri {
	Vector3 a;
	Vector3 b;
	Vector3 c;
	Vector3 n;
	float area;
	float d;
	int32_t surf;
	int32_t t;
	bool flipped;
};

inline bool point_inside_tri(const Vector3 &p, const Vector3 &a, const Vector3 &b, const Vector3 &c) {
	const Vector3 v0 = c - a;
	const Vector3 v1 = b - a;
	const Vector3 v2 = p - a;
	const double d00 = (double)v0.dot(v0);
	const double d01 = (double)v0.dot(v1);
	const double d11 = (double)v1.dot(v1);
	const double den = d00 * d11 - d01 * d01;
	if (std::abs(den) < 1e-14) {
		return false;
	}
	const double d02 = (double)v0.dot(v2);
	const double d12 = (double)v1.dot(v2);
	const double u = (d11 * d02 - d01 * d12) / den;
	const double w = (d00 * d12 - d01 * d02) / den;
	return u > 0.02 && w > 0.02 && (u + w) < 0.98;
}

inline bool tri_overlap(const CoplanarTri &ti, const CoplanarTri &tj) {
	const CoplanarTri *pairs[2][2] = { { &ti, &tj }, { &tj, &ti } };
	for (int p = 0; p < 2; p++) {
		const CoplanarTri &a = *pairs[p][0];
		const CoplanarTri &b = *pairs[p][1];
		const Vector3 centre = (a.a + a.b + a.c) / 3.0f;
		const Vector3 pts[4] = {
			a.a * 0.6f + centre * 0.4f,
			a.b * 0.6f + centre * 0.4f,
			a.c * 0.6f + centre * 0.4f,
			centre
		};
		for (int k = 0; k < 4; k++) {
			if (point_inside_tri(pts[k], b.a, b.b, b.c)) {
				return true;
			}
		}
	}
	return false;
}

inline bool tri_within(const CoplanarTri &a, const CoplanarTri &b) {
	const Vector3 centre = (a.a + a.b + a.c) / 3.0f;
	const Vector3 pts[4] = {
		a.a * 0.9f + centre * 0.1f,
		a.b * 0.9f + centre * 0.1f,
		a.c * 0.9f + centre * 0.1f,
		centre
	};
	for (int k = 0; k < 4; k++) {
		if (!point_inside_tri(pts[k], b.a, b.b, b.c)) {
			return false;
		}
	}
	return true;
}

struct FightsResult {
	double total = 0.0;
	std::vector<uint8_t> surf_on;
	std::vector<std::vector<uint8_t>> covered_tris;
	bool any_covered = false;
};

FightsResult compute_fights(const Array &p_surfaces, const Array &p_indices) {
	FightsResult res;
	const int64_t surf_n = std::min(p_surfaces.size(), p_indices.size());
	res.surf_on.assign((size_t)surf_n, 0);
	res.covered_tris.resize((size_t)surf_n);

	std::vector<CoplanarTri> tris;
	std::vector<std::vector<int32_t>> bucket_lists;
	std::vector<Key4> bucket_keys;
	std::unordered_map<Key4, size_t, Key4Hash> bucket_lookup;

	for (int64_t i = 0; i < surf_n; i++) {
		if (p_surfaces[i].get_type() != Variant::ARRAY || p_indices[i].get_type() != Variant::PACKED_INT32_ARRAY) {
			continue;
		}
		const Array s = p_surfaces[i];
		if (s.is_empty() || s[0].get_type() != Variant::PACKED_VECTOR3_ARRAY) {
			continue;
		}
		const PackedVector3Array v = s[0];
		const PackedInt32Array idx = p_indices[i];
		const int64_t vn = v.size();
		const int64_t in = idx.size();
		const Vector3 *vp = v.ptr();
		const int32_t *ip = idx.ptr();
		res.covered_tris[(size_t)i].assign((size_t)(in / 3), 0);

		for (int64_t t = 0; t + 2 < in; t += 3) {
			const int32_t ia = ip[t];
			const int32_t ib = ip[t + 1];
			const int32_t ic = ip[t + 2];
			if (ia < 0 || ia >= vn || ib < 0 || ib >= vn || ic < 0 || ic >= vn) {
				continue;
			}
			const Vector3 &a = vp[ia];
			const Vector3 &b = vp[ib];
			const Vector3 &c = vp[ic];
			Vector3 n = (b - a).cross(c - a);
			const float area = n.length() * 0.5f;
			if ((double)area < 1e-6) {
				continue;
			}
			n = n.normalized();
			const bool flipped = (double)n.x < -1e-6 ||
					(std::abs((double)n.x) <= 1e-6 && ((double)n.y < -1e-6 || (std::abs((double)n.y) <= 1e-6 && n.z < 0.0f)));
			if (flipped) {
				n = -n;
			}
			const float d = n.dot(a);
			const Key4 key{
				(int32_t)std::llround((double)n.x * 50.0),
				(int32_t)std::llround((double)n.y * 50.0),
				(int32_t)std::llround((double)n.z * 50.0),
				(int32_t)std::llround((double)d / COPLANAR_EPS)
			};
			auto it = bucket_lookup.find(key);
			size_t bi;
			if (it == bucket_lookup.end()) {
				bi = bucket_lists.size();
				bucket_lookup.emplace(key, bi);
				bucket_keys.push_back(key);
				bucket_lists.emplace_back();
			} else {
				bi = it->second;
			}
			bucket_lists[bi].push_back((int32_t)tris.size());
			tris.push_back({ a, b, c, n, area, d, (int32_t)i, (int32_t)t, flipped });
		}
	}

	std::vector<int32_t> cand;
	for (size_t bi = 0; bi < bucket_lists.size(); bi++) {
		const std::vector<int32_t> &here = bucket_lists[bi];
		const Key4 &k = bucket_keys[bi];
		const Key4 next_k{ k.x, k.y, k.z, k.w + 1 };
		auto nit = bucket_lookup.find(next_k);

		cand.assign(here.begin(), here.end());
		if (nit != bucket_lookup.end()) {
			const std::vector<int32_t> &nxt = bucket_lists[nit->second];
			cand.insert(cand.end(), nxt.begin(), nxt.end());
		}
		if (cand.size() < 2) {
			continue;
		}
		const size_t here_cap = std::min<size_t>(here.size(), 256);
		const size_t cand_cap = std::min<size_t>(cand.size(), 256);
		for (size_t p = 0; p < here_cap; p++) {
			const CoplanarTri &ti = tris[(size_t)here[p]];
			for (size_t q = p + 1; q < cand_cap; q++) {
				const CoplanarTri &tj = tris[(size_t)cand[q]];
				if (std::abs((double)tj.d - (double)ti.d) >= COPLANAR_EPS) {
					continue;
				}
				if (tri_overlap(ti, tj)) {
					res.total += (double)std::min(ti.area, tj.area);
					res.surf_on[(size_t)ti.surf] = 1;
					res.surf_on[(size_t)tj.surf] = 1;
					if (ti.flipped == tj.flipped) {
						const CoplanarTri &small = (ti.area <= tj.area) ? ti : tj;
						const CoplanarTri &big = (&small == &ti) ? tj : ti;
						const size_t big_ti = (size_t)(big.t / 3);
						const size_t small_ti = (size_t)(small.t / 3);
						if (!res.covered_tris[(size_t)big.surf][big_ti] && tri_within(small, big)) {
							res.covered_tris[(size_t)small.surf][small_ti] = 1;
							res.any_covered = true;
						}
					}
				}
			}
		}
	}
	return res;
}

template <typename PackedT>
Variant copy_packed_strided(const PackedT &arr, int64_t vert_count, const int32_t *used, int64_t used_n) {
	const int64_t n = arr.size();
	if (vert_count <= 0 || n == 0 || n % vert_count != 0) {
		return arr;
	}
	const int64_t stride = n / vert_count;
	PackedT dst;
	dst.resize(used_n * stride);
	const auto *src_p = arr.ptr();
	auto *dst_p = dst.ptrw();
	for (int64_t j = 0; j < used_n; j++) {
		const int64_t from = (int64_t)used[j] * stride;
		const int64_t to = j * stride;
		for (int64_t s = 0; s < stride; s++) {
			dst_p[to + s] = src_p[from + s];
		}
	}
	return dst;
}

void copy_attributes_impl(const Array &p_arrays, int64_t vert_count, const int32_t *used, int64_t used_n, Array &out) {
	const int64_t arr_n = std::min<int64_t>(p_arrays.size(), Mesh::ARRAY_MAX);
	for (int64_t a = 0; a < arr_n; a++) {
		if (a == Mesh::ARRAY_INDEX || out[a].get_type() != Variant::NIL) {
			continue;
		}
		const Variant &src = p_arrays[a];
		switch (src.get_type()) {
			case Variant::NIL:
				break;
			case Variant::PACKED_VECTOR3_ARRAY:
				out[a] = copy_packed_strided<PackedVector3Array>(src, vert_count, used, used_n);
				break;
			case Variant::PACKED_VECTOR2_ARRAY:
				out[a] = copy_packed_strided<PackedVector2Array>(src, vert_count, used, used_n);
				break;
			case Variant::PACKED_COLOR_ARRAY:
				out[a] = copy_packed_strided<PackedColorArray>(src, vert_count, used, used_n);
				break;
			case Variant::PACKED_FLOAT32_ARRAY:
				out[a] = copy_packed_strided<PackedFloat32Array>(src, vert_count, used, used_n);
				break;
			case Variant::PACKED_INT32_ARRAY:
				out[a] = copy_packed_strided<PackedInt32Array>(src, vert_count, used, used_n);
				break;
			case Variant::PACKED_BYTE_ARRAY:
				out[a] = copy_packed_strided<PackedByteArray>(src, vert_count, used, used_n);
				break;
			case Variant::PACKED_FLOAT64_ARRAY:
				out[a] = copy_packed_strided<PackedFloat64Array>(src, vert_count, used, used_n);
				break;
			case Variant::PACKED_INT64_ARRAY:
				out[a] = copy_packed_strided<PackedInt64Array>(src, vert_count, used, used_n);
				break;
			case Variant::PACKED_VECTOR4_ARRAY:
				out[a] = copy_packed_strided<PackedVector4Array>(src, vert_count, used, used_n);
				break;
			default:
				out[a] = src;
				break;
		}
	}
}

struct PuffItem {
	Vector3 center;
	float half;
	float seed;
};

void emit_octahedron(const Vector3 &mid, float rx, float ry, float rz, float yaw, float seed, float kind,
		std::vector<Vector3> &out_v, std::vector<Vector2> &out_uv) {
	const float c = std::cos(yaw);
	const float s = std::sin(yaw);
	const Vector3 corners[6] = {
		mid + Vector3(0.0f, ry, 0.0f),
		mid + Vector3(0.0f, -ry, 0.0f),
		mid + Vector3(rx * c, 0.0f, rx * s),
		mid + Vector3(-rz * s, 0.0f, rz * c),
		mid + Vector3(-rx * c, 0.0f, -rx * s),
		mid + Vector3(rz * s, 0.0f, -rz * c)
	};
	static constexpr int faces[24] = {
		0, 2, 3, 0, 3, 4, 0, 4, 5, 0, 5, 2,
		1, 3, 2, 1, 4, 3, 1, 5, 4, 1, 2, 5
	};
	const Vector2 uv(seed, kind);
	for (int k = 0; k < 24; k++) {
		out_v.push_back(corners[faces[k]]);
		out_uv.push_back(uv);
	}
}

void cluster_and_emit_puffs(const std::vector<PuffItem> &items, int target, float pad_scale, float min_pad, float kind,
		std::vector<Vector3> &out_v, std::vector<Vector2> &out_uv) {
	std::vector<std::vector<PuffItem>> clusters;
	clusters.push_back(items);
	const float inf_f = std::numeric_limits<float>::infinity();
	while ((int)clusters.size() < target) {
		int best_idx = -1;
		float best_span = 0.0f;
		int best_axis = 0;
		float best_mid = 0.0f;
		for (size_t ci = 0; ci < clusters.size(); ci++) {
			const std::vector<PuffItem> &cl = clusters[ci];
			if (cl.size() < 2) {
				continue;
			}
			Vector3 lo(inf_f, inf_f, inf_f);
			Vector3 hi(-inf_f, -inf_f, -inf_f);
			for (const PuffItem &item : cl) {
				lo = lo.min(item.center);
				hi = hi.max(item.center);
			}
			const Vector3 sz = hi - lo;
			const int axis = (int)sz.max_axis_index();
			const float span = sz[axis];
			if (span > best_span) {
				best_span = span;
				best_idx = (int)ci;
				best_axis = axis;
				best_mid = (lo[axis] + hi[axis]) * 0.5f;
			}
		}
		if (best_idx < 0) {
			break;
		}
		std::vector<PuffItem> src = std::move(clusters[(size_t)best_idx]);
		std::vector<PuffItem> left;
		std::vector<PuffItem> right;
		left.reserve(src.size());
		right.reserve(src.size());
		for (const PuffItem &item : src) {
			if (item.center[best_axis] <= best_mid) {
				left.push_back(item);
			} else {
				right.push_back(item);
			}
		}
		if (left.empty() || right.empty()) {
			const size_t half_n = src.size() / 2;
			left.assign(src.begin(), src.begin() + (ptrdiff_t)half_n);
			right.assign(src.begin() + (ptrdiff_t)half_n, src.end());
		}
		clusters[(size_t)best_idx] = std::move(left);
		clusters.push_back(std::move(right));
	}

	for (size_t ci = 0; ci < clusters.size(); ci++) {
		const std::vector<PuffItem> &cl = clusters[ci];
		Vector3 blo(inf_f, inf_f, inf_f);
		Vector3 bhi(-inf_f, -inf_f, -inf_f);
		double half_sum = 0.0;
		float puff_seed = 0.0f;
		for (const PuffItem &item : cl) {
			blo = blo.min(item.center);
			bhi = bhi.max(item.center);
			half_sum += (double)item.half;
			if (std::abs(puff_seed) < 1e-5f && std::abs(item.seed) > 1e-5f) {
				puff_seed = item.seed;
			}
		}
		if (std::abs(puff_seed) < 1e-5f) {
			puff_seed = (float)(ci + 1) * 0.197f;
		}
		const float avg_half = (float)(half_sum / (double)cl.size());
		const float pad = std::max(avg_half * pad_scale, min_pad);
		const float rx = std::max((bhi.x - blo.x) * 0.5f + pad, min_pad);
		const float ry = std::max((bhi.y - blo.y) * 0.5f + pad, min_pad);
		const float rz = std::max((bhi.z - blo.z) * 0.5f + pad, min_pad);
		emit_octahedron((blo + bhi) * 0.5f, rx, ry, rz, (float)ci * 0.3927f, puff_seed, kind, out_v, out_uv);
	}
}

// A swept tube: its rings from one open end to the other, each ring's corners in order round it, corner j
// of one ring beside corner j of the next. The last ring may be a single point.
using TubeRings = std::vector<std::vector<int32_t>>;

inline uint64_t edge_key(int32_t a, int32_t b) {
	return ((uint64_t)(uint32_t)a << 32) | (uint64_t)(uint32_t)b;
}

inline float segment_distance(const Vector3 &p, const Vector3 &a, const Vector3 &b) {
	const Vector3 d = b - a;
	const float len2 = d.length_squared();
	const float t = len2 > 1e-12f ? std::clamp((p - a).dot(d) / len2, 0.0f, 1.0f) : 0.0f;
	return (p - (a + d * t)).length();
}

// `ring` in the order its own edges run, or empty when they are not one plain loop.
std::vector<int32_t> loop_order(const std::vector<int32_t> &ring, const std::unordered_map<int32_t, std::vector<int32_t>> &near) {
	const std::unordered_set<int32_t> in_ring(ring.begin(), ring.end());
	std::vector<int32_t> out;
	int32_t before = -1;
	int32_t at = ring[0];
	do {
		int32_t next = -1;
		int count = 0;
		for (const int32_t n : near.at(at)) {
			if (in_ring.count(n) > 0) {
				count++;
				if (n != before && (next < 0 || n < next)) {
					next = n;
				}
			}
		}
		if (count != 2 || next < 0 || out.size() >= ring.size()) {
			return {};
		}
		out.push_back(at);
		before = at;
		at = next;
	} while (at != ring[0]);
	return out.size() == ring.size() ? out : std::vector<int32_t>();
}

// The rings of one connected part, or empty when it is no plain tube.
TubeRings tube_rings(const Vector3 *verts, const std::vector<int32_t> &tris) {
	std::unordered_set<uint64_t> edges;
	std::unordered_map<int32_t, std::vector<int32_t>> near;
	for (size_t t = 0; t + 2 < tris.size(); t += 3) {
		for (int e = 0; e < 3; e++) {
			const int32_t a = tris[t + e];
			const int32_t b = tris[t + (e + 1) % 3];
			if (a == b || !edges.insert(edge_key(a, b)).second) {
				return {}; // a degenerate face, or two faces on one side of an edge
			}
			for (const auto &[from, to] : { std::pair(a, b), std::pair(b, a) }) {
				std::vector<int32_t> &list = near[from];
				if (std::find(list.begin(), list.end(), to) == list.end()) {
					list.push_back(to);
				}
			}
		}
	}
	// The first open end, in the direction its faces run.
	std::unordered_map<int32_t, int32_t> open_next;
	int32_t start = std::numeric_limits<int32_t>::max();
	for (size_t t = 0; t + 2 < tris.size(); t += 3) {
		for (int e = 0; e < 3; e++) {
			const int32_t a = tris[t + e];
			const int32_t b = tris[t + (e + 1) % 3];
			if (edges.count(edge_key(b, a)) == 0) {
				if (!open_next.emplace(a, b).second) {
					return {};
				}
				start = std::min(start, a);
			}
		}
	}
	if (open_next.empty()) {
		return {};
	}
	TubeRings rings(1);
	int32_t at = start;
	do {
		rings[0].push_back(at);
		const auto it = open_next.find(at);
		if (it == open_next.end() || rings[0].size() > open_next.size()) {
			return {};
		}
		at = it->second;
	} while (at != start);
	const size_t sides = rings[0].size();
	if (sides < 3) {
		return {};
	}

	std::unordered_set<int32_t> used(rings[0].begin(), rings[0].end());
	size_t faces = 0;
	while (used.size() < near.size()) {
		const std::vector<int32_t> &last = rings.back();
		std::vector<int32_t> found;
		for (const int32_t k : last) {
			for (const int32_t n : near[k]) {
				if (used.insert(n).second) {
					found.push_back(n);
				}
			}
		}
		if (found.size() == 1 && used.size() == near.size()) {
			faces += sides;
			rings.push_back(found);
			break;
		}
		if (found.size() != sides) {
			return {};
		}
		const std::vector<int32_t> loop = loop_order(found, near);
		if (loop.empty()) {
			return {};
		}
		// The turn and direction that lay each corner beside the last ring's.
		float best = std::numeric_limits<float>::infinity();
		std::vector<int32_t> aligned(sides);
		for (size_t turn = 0; turn < sides; turn++) {
			for (const size_t step : { (size_t)1, sides - 1 }) {
				float sum = 0.0f;
				for (size_t j = 0; j < sides; j++) {
					sum += (verts[loop[(turn + j * step) % sides]] - verts[last[j]]).length_squared();
				}
				if (sum < best) {
					best = sum;
					for (size_t j = 0; j < sides; j++) {
						aligned[j] = loop[(turn + j * step) % sides];
					}
				}
			}
		}
		faces += sides * 2;
		rings.push_back(aligned);
	}
	if (rings.size() < 2 || faces * 3 != tris.size()) {
		return {};
	}
	return rings;
}

// The fewest triangles found for a tube, between corners of its own, with none of its vertices more than
// `error` from them. Empty: not even all its sides will do.
std::vector<int32_t> thin_tube(const Vector3 *verts, const TubeRings &rings, float error) {
	const size_t count = rings.size();
	const size_t around = rings[0].size();
	std::vector<Vector3> centre;
	std::vector<float> radius;
	for (const std::vector<int32_t> &ring : rings) {
		Vector3 mid;
		for (const int32_t k : ring) {
			mid += verts[k];
		}
		mid /= (float)ring.size();
		float widest = 0.0f;
		for (const int32_t k : ring) {
			widest = std::max(widest, (verts[k] - mid).length());
		}
		centre.push_back(mid);
		radius.push_back(widest);
	}
	// The thinner end is drawn to one of its corners when it is thin enough: the others lie up to twice its
	// radius from that one.
	const size_t thin_end = radius.back() <= radius.front() ? count - 1 : 0;
	const bool pointed = rings[thin_end].size() == 1 || radius[thin_end] * 2.0f <= error;
	const auto is_point = [&](size_t r) { return pointed && r == thin_end; };

	std::vector<int32_t> best;
	for (size_t sides = 3; sides <= around; sides++) {
		const auto corner = [&](size_t r, size_t i) {
			return is_point(r) ? rings[r][0] : rings[r][((i % sides) * around + sides / 2) / sides];
		};
		// Whether ring m lies within `error` of the sides drawn from ring a to ring b.
		std::vector<Vector3> outline(sides);
		const auto fits = [&](size_t a, size_t b, size_t m) {
			const Vector3 along = centre[b] - centre[a];
			const float len2 = along.length_squared();
			const float t = m == a ? 0.0f : (m == b ? 1.0f : (len2 > 1e-12f ? std::clamp((centre[m] - centre[a]).dot(along) / len2, 0.0f, 1.0f) : 0.0f));
			for (size_t i = 0; i < sides; i++) {
				outline[i] = verts[corner(a, i)].lerp(verts[corner(b, i)], t);
			}
			for (const int32_t k : rings[m]) {
				float nearest = std::numeric_limits<float>::infinity();
				for (size_t i = 0; i < sides && nearest > error; i++) {
					nearest = std::min(nearest, segment_distance(verts[k], outline[i], outline[(i + 1) % sides]));
				}
				if (nearest > error) {
					return false;
				}
			}
			return true;
		};
		std::vector<size_t> kept = { 0 };
		while (kept.back() + 1 < count) {
			const size_t a = kept.back();
			size_t next = 0;
			for (size_t b = count - 1; b > a && next == 0; b--) {
				bool all = true;
				for (size_t m = a; m <= b && all; m++) {
					all = fits(a, b, m);
				}
				next = all ? b : 0;
			}
			if (next == 0) {
				break;
			}
			kept.push_back(next);
		}
		if (kept.back() + 1 < count) {
			continue; // too few sides for this error
		}
		std::vector<int32_t> out;
		for (size_t s = 0; s + 1 < kept.size(); s++) {
			const size_t a = kept[s];
			const size_t b = kept[s + 1];
			for (size_t i = 0; i < sides; i++) {
				if (!is_point(a)) {
					out.insert(out.end(), { corner(a, i), corner(a, i + 1), corner(b, i + 1) });
				}
				if (!is_point(b)) {
					out.insert(out.end(), { corner(a, i), corner(b, i + 1), corner(b, i) });
				}
			}
		}
		if (best.empty() || out.size() < best.size()) {
			best = std::move(out);
		}
	}
	return best;
}

struct SortedCard {
	Vector3 center;
	int32_t layer;
	double angle;
	std::vector<int32_t> tris;
};

} // namespace

Array ModelLodNative::weld_positions(const Array &p_surfaces, const Variant &p_rows) const {
	const bool has_rows = p_rows.get_type() == Variant::PACKED_FLOAT32_ARRAY;
	PackedFloat32Array rows_arr;
	bool by_row = false;
	const float *rows_ptr = nullptr;
	int64_t rows_n = 0;
	if (has_rows) {
		rows_arr = p_rows;
		rows_n = rows_arr.size();
		if (rows_n > 0) {
			by_row = true;
			rows_ptr = rows_arr.ptr();
		}
	}

	std::unordered_map<Key4, int32_t, Key4Hash> weld_of;
	std::vector<Vector3> verts;
	std::vector<int32_t> idx;
	std::vector<int32_t> remap;

	for (int64_t si = 0; si < p_surfaces.size(); si++) {
		if (p_surfaces[si].get_type() != Variant::ARRAY) {
			continue;
		}
		const Array s = p_surfaces[si];
		if (s.size() < 3 || s[0].get_type() != Variant::PACKED_VECTOR3_ARRAY) {
			continue;
		}
		const PackedVector3Array src = s[0];
		const int64_t vn = src.size();
		const Vector3 *vp = src.ptr();
		const size_t remap_base = remap.size();
		remap.resize(remap_base + (size_t)vn);
		int32_t *local = remap.data() + remap_base;

		for (int64_t k = 0; k < vn; k++) {
			const Vector3 &p = vp[k];
			const int32_t kx = (int32_t)std::round(p.x * 1024.0f);
			const int32_t ky = (int32_t)std::round(p.y * 1024.0f);
			const int32_t kz = (int32_t)std::round(p.z * 1024.0f);
			const int32_t kr = (by_row && k < rows_n) ? (int32_t)rows_ptr[k] : 0;
			const Key4 key{ kx, ky, kz, kr };
			auto it = weld_of.find(key);
			int32_t at;
			if (it == weld_of.end()) {
				at = (int32_t)verts.size();
				weld_of.emplace(key, at);
				verts.push_back(p);
			} else {
				at = it->second;
			}
			local[k] = at;
		}

		if (s[2].get_type() == Variant::NIL) {
			idx.reserve(idx.size() + (size_t)vn);
			for (int64_t k = 0; k < vn; k++) {
				idx.push_back(local[k]);
			}
		} else if (s[2].get_type() == Variant::PACKED_INT32_ARRAY) {
			const PackedInt32Array s_idx = s[2];
			const int64_t in = s_idx.size();
			const int32_t *ip = s_idx.ptr();
			idx.reserve(idx.size() + (size_t)in);
			for (int64_t k = 0; k < in; k++) {
				const int32_t vi = ip[k];
				idx.push_back((vi >= 0 && vi < vn) ? local[vi] : 0);
			}
		}
	}

	PackedVector3Array out_v;
	out_v.resize((int64_t)verts.size());
	if (!verts.empty()) {
		std::copy(verts.begin(), verts.end(), out_v.ptrw());
	}
	PackedInt32Array out_i;
	out_i.resize((int64_t)idx.size());
	if (!idx.empty()) {
		std::copy(idx.begin(), idx.end(), out_i.ptrw());
	}
	PackedInt32Array out_r;
	out_r.resize((int64_t)remap.size());
	if (!remap.empty()) {
		std::copy(remap.begin(), remap.end(), out_r.ptrw());
	}

	Array out;
	out.resize(3);
	out[0] = out_v;
	out[1] = out_i;
	out[2] = out_r;
	return out;
}

double ModelLodNative::winding(const PackedVector3Array &p_verts, const Variant &p_normals, const Variant &p_idx) const {
	if (p_normals.get_type() != Variant::PACKED_VECTOR3_ARRAY) {
		return -1.0;
	}
	const PackedVector3Array n = p_normals;
	const int64_t vn = p_verts.size();
	if (n.size() != vn) {
		return -1.0;
	}
	const Vector3 *vp = p_verts.ptr();
	const Vector3 *np = n.ptr();
	const bool has_idx = p_idx.get_type() == Variant::PACKED_INT32_ARRAY;
	PackedInt32Array idx_arr;
	const int32_t *ip = nullptr;
	int64_t count = vn;
	if (has_idx) {
		idx_arr = p_idx;
		count = idx_arr.size();
		ip = idx_arr.ptr();
	}
	const int64_t limit = std::min<int64_t>(count, 3000) - 2;
	double total = 0.0;
	for (int64_t t = 0; t < limit; t += 3) {
		const int32_t a = has_idx ? ip[t] : (int32_t)t;
		const int32_t b = has_idx ? ip[t + 1] : (int32_t)(t + 1);
		const int32_t c = has_idx ? ip[t + 2] : (int32_t)(t + 2);
		if (a < 0 || a >= vn || b < 0 || b >= vn || c < 0 || c >= vn) {
			continue;
		}
		total += (double)(vp[b] - vp[a]).cross(vp[c] - vp[a]).dot(np[a] + np[b] + np[c]);
	}
	return total >= 0.0 ? 1.0 : -1.0;
}

PackedVector3Array ModelLodNative::smooth_normals(const PackedVector3Array &p_verts, const PackedInt32Array &p_idx, double p_sign) const {
	const int64_t vn = p_verts.size();
	const int64_t in = p_idx.size();
	const Vector3 *vp = p_verts.ptr();
	const int32_t *ip = p_idx.ptr();
	const float sign_f = (float)p_sign;

	std::vector<Vector3> sums((size_t)vn, Vector3(0.0f, 0.0f, 0.0f));
	for (int64_t t = 0; t + 2 < in; t += 3) {
		const int32_t i0 = ip[t];
		const int32_t i1 = ip[t + 1];
		const int32_t i2 = ip[t + 2];
		if (i0 < 0 || i0 >= vn || i1 < 0 || i1 >= vn || i2 < 0 || i2 >= vn) {
			continue;
		}
		const Vector3 &a = vp[i0];
		const Vector3 face = (vp[i1] - a).cross(vp[i2] - a) * sign_f;
		sums[(size_t)i0] += face;
		sums[(size_t)i1] += face;
		sums[(size_t)i2] += face;
	}

	PackedVector3Array out;
	out.resize(vn);
	Vector3 *op = out.ptrw();
	const Vector3 up(0.0f, 1.0f, 0.0f);
	for (int64_t i = 0; i < vn; i++) {
		const Vector3 &s = sums[(size_t)i];
		op[i] = s.length_squared() > 0.0f ? s.normalized() : up;
	}
	return out;
}

PackedInt32Array ModelLodNative::remap_simplified_vertices(const PackedVector3Array &p_verts, const Variant &p_src_normals,
		const PackedInt32Array &p_remap, const PackedInt32Array &p_lod, double p_sign) const {
	const int64_t wn = p_verts.size();
	const int64_t rn = p_remap.size();
	const int64_t ln = p_lod.size();
	if (wn <= 0 || rn <= 0 || ln <= 0) {
		return PackedInt32Array();
	}

	const Vector3 *vp = p_verts.ptr();
	const int32_t *rp = p_remap.ptr();
	const int32_t *lp = p_lod.ptr();

	bool has_normals = false;
	PackedVector3Array norm_arr;
	const Vector3 *np = nullptr;
	if (p_src_normals.get_type() == Variant::PACKED_VECTOR3_ARRAY) {
		norm_arr = p_src_normals;
		if (norm_arr.size() == rn) {
			has_normals = true;
			np = norm_arr.ptr();
		}
	}

	// Linked-list CSR in ascending original-vertex order (push backwards so head visits lowest index first).
	std::vector<int32_t> head((size_t)wn, -1);
	std::vector<int32_t> next((size_t)rn, -1);
	for (int64_t k = rn - 1; k >= 0; k--) {
		const int32_t w = rp[k];
		if (w >= 0 && w < wn) {
			next[(size_t)k] = head[(size_t)w];
			head[(size_t)w] = (int32_t)k;
		}
	}

	PackedInt32Array mapped;
	mapped.resize(ln);
	int32_t *mp = mapped.ptrw();
	const float sign_f = (float)p_sign;
	const float neg_inf = -std::numeric_limits<float>::infinity();

	for (int64_t t = 0; t + 2 < ln; t += 3) {
		const int32_t w0 = lp[t];
		const int32_t w1 = lp[t + 1];
		const int32_t w2 = lp[t + 2];
		if (w0 < 0 || w0 >= wn || w1 < 0 || w1 >= wn || w2 < 0 || w2 >= wn) {
			mp[t] = 0;
			mp[t + 1] = 0;
			mp[t + 2] = 0;
			continue;
		}
		const Vector3 face = (vp[w1] - vp[w0]).cross(vp[w2] - vp[w0]) * sign_f;
		const int32_t ws[3] = { w0, w1, w2 };
		for (int k = 0; k < 3; k++) {
			const int32_t first = head[(size_t)ws[k]];
			int32_t best = first >= 0 ? first : 0;
			if (has_normals && first >= 0 && next[(size_t)first] >= 0) {
				float best_fit = neg_inf;
				for (int32_t v = first; v >= 0; v = next[(size_t)v]) {
					const float fit = np[v].dot(face);
					if (fit > best_fit) {
						best_fit = fit;
						best = v;
					}
				}
			}
			mp[t + k] = best;
		}
	}
	return mapped;
}

Dictionary ModelLodNative::analyze_parts(const PackedVector3Array &p_verts, const PackedInt32Array &p_idx) const {
	const int64_t vn = p_verts.size();
	const int64_t in = p_idx.size();
	const Vector3 *vp = p_verts.ptr();
	const int32_t *ip = p_idx.ptr();

	std::vector<int32_t> up((size_t)vn);
	for (int64_t k = 0; k < vn; k++) {
		up[(size_t)k] = (int32_t)k;
	}
	for (int64_t t = 0; t + 2 < in; t += 3) {
		for (int k = 0; k < 2; k++) {
			const int32_t i0 = ip[t + k];
			const int32_t i1 = ip[t + k + 1];
			if (i0 < 0 || i0 >= vn || i1 < 0 || i1 >= vn) {
				continue;
			}
			const int32_t a = uf_root(up, i0);
			const int32_t b = uf_root(up, i1);
			if (a != b) {
				up[(size_t)std::max(a, b)] = std::min(a, b);
			}
		}
	}

	PackedInt32Array part_of;
	part_of.resize(vn);
	part_of.fill(-1);
	int32_t *pp = part_of.ptrw();

	std::vector<uint8_t> used((size_t)vn, 0);
	for (int64_t i = 0; i < in; i++) {
		const int32_t k = ip[i];
		if (k >= 0 && k < vn) {
			used[(size_t)k] = 1;
		}
	}

	std::vector<AABB> boxes;
	AABB whole;
	bool first = true;
	const Vector3 zero_v(0.0f, 0.0f, 0.0f);

	for (int64_t k = 0; k < vn; k++) {
		if (!used[(size_t)k]) {
			continue;
		}
		const int32_t r = uf_root(up, (int32_t)k);
		if (pp[r] < 0) {
			pp[r] = (int32_t)boxes.size();
			boxes.push_back(AABB(vp[k], zero_v));
		}
		const int32_t p = pp[r];
		pp[k] = p;
		boxes[(size_t)p].expand_to(vp[k]);
		if (first) {
			whole = AABB(vp[k], zero_v);
			first = false;
		} else {
			whole.expand_to(vp[k]);
		}
	}

	Array boxes_arr;
	boxes_arr.resize((int64_t)boxes.size());
	for (size_t i = 0; i < boxes.size(); i++) {
		boxes_arr[(int64_t)i] = boxes[i];
	}

	Dictionary out;
	out["part_of"] = part_of;
	out["boxes"] = boxes_arr;
	out["whole"] = whole;
	return out;
}

bool ModelLodNative::parts_kept_by(const PackedVector3Array &p_verts, const PackedInt32Array &p_part_of, const Array &p_boxes,
		const AABB &p_whole, const PackedInt32Array &p_lod, double p_error, const PackedInt32Array &p_remap) const {
	const int64_t vn = p_verts.size();
	const int64_t pn = p_boxes.size();
	if (p_part_of.size() != vn) {
		return false;
	}
	const Vector3 *vp = p_verts.ptr();
	const int32_t *pp = p_part_of.ptr();
	const int32_t *lp = p_lod.ptr();
	const int64_t ln = p_lod.size();
	const bool use_remap = !p_remap.is_empty();
	const int32_t *rp = use_remap ? p_remap.ptr() : nullptr;
	const int64_t rn = p_remap.size();

	std::vector<AABB> kept((size_t)pn);
	std::vector<uint8_t> seen((size_t)pn, 0);
	AABB all;
	bool first = true;
	const Vector3 zero_v(0.0f, 0.0f, 0.0f);

	for (int64_t i = 0; i < ln; i++) {
		int32_t k = lp[i];
		if (use_remap) {
			if (k < 0 || k >= rn) {
				continue;
			}
			k = rp[k];
		}
		if (k < 0 || k >= vn) {
			continue;
		}
		const int32_t p = pp[k];
		if (p < 0 || p >= pn) {
			continue;
		}
		if (!seen[(size_t)p]) {
			seen[(size_t)p] = 1;
			kept[(size_t)p] = AABB(vp[k], zero_v);
		} else {
			kept[(size_t)p].expand_to(vp[k]);
		}
		if (first) {
			all = AABB(vp[k], zero_v);
			first = false;
		} else {
			all.expand_to(vp[k]);
		}
	}

	const float slack = BOUNDS_SLACK * (float)p_error;
	if (first || !aabb_close(all, p_whole, slack)) {
		return false;
	}
	const float keep_min = KEEP_PARTS * (float)p_error;
	for (int64_t p = 0; p < pn; p++) {
		const AABB box = p_boxes[p];
		if (std::max({ box.size.x, box.size.y, box.size.z }) < keep_min) {
			continue;
		}
		if (!seen[(size_t)p] || !aabb_close(kept[(size_t)p], box, slack)) {
			return false;
		}
	}
	return true;
}

PackedInt32Array ModelLodNative::simplify_tubes(const PackedVector3Array &p_verts, const PackedInt32Array &p_idx, double p_error) const {
	const int64_t vn = p_verts.size();
	const int64_t tn = p_idx.size() / 3;
	const Vector3 *vp = p_verts.ptr();
	const int32_t *ip = p_idx.ptr();
	for (int64_t i = 0; i < tn * 3; i++) {
		if (ip[i] < 0 || ip[i] >= vn) {
			return p_idx;
		}
	}

	std::vector<int32_t> up((size_t)vn);
	for (int64_t k = 0; k < vn; k++) {
		up[(size_t)k] = (int32_t)k;
	}
	for (int64_t t = 0; t < tn; t++) {
		for (int k = 1; k < 3; k++) {
			const int32_t a = uf_root(up, ip[t * 3]);
			const int32_t b = uf_root(up, ip[t * 3 + k]);
			if (a != b) {
				up[(size_t)std::max(a, b)] = std::min(a, b);
			}
		}
	}
	std::vector<std::vector<int32_t>> parts; // in the order their first faces come
	std::unordered_map<int32_t, size_t> part_at;
	for (int64_t t = 0; t < tn; t++) {
		const size_t p = part_at.emplace(uf_root(up, ip[t * 3]), parts.size()).first->second;
		if (p == parts.size()) {
			parts.emplace_back();
		}
		parts[p].insert(parts[p].end(), ip + t * 3, ip + t * 3 + 3);
	}

	std::vector<int32_t> out;
	out.reserve((size_t)tn * 3);
	for (const std::vector<int32_t> &part : parts) {
		const TubeRings rings = tube_rings(vp, part);
		const std::vector<int32_t> thin = rings.empty() ? std::vector<int32_t>() : thin_tube(vp, rings, (float)p_error);
		const std::vector<int32_t> &use = thin.empty() || thin.size() >= part.size() ? part : thin;
		out.insert(out.end(), use.begin(), use.end());
	}
	PackedInt32Array res;
	res.resize((int64_t)out.size());
	std::copy(out.begin(), out.end(), res.ptrw());
	return res;
}

Array ModelLodNative::fights(const Array &p_surfaces, const Array &p_indices) const {
	const FightsResult res = compute_fights(p_surfaces, p_indices);
	Dictionary on_dict;
	Dictionary covered_dict;
	const size_t surf_n = res.surf_on.size();
	for (size_t i = 0; i < surf_n; i++) {
		if (res.surf_on[i]) {
			on_dict[(int64_t)i] = true;
		}
		const std::vector<uint8_t> &cov = res.covered_tris[i];
		Dictionary per_tri;
		for (size_t ti = 0; ti < cov.size(); ti++) {
			if (cov[ti]) {
				per_tri[(int64_t)(ti * 3)] = true;
			}
		}
		if (!per_tri.is_empty()) {
			covered_dict[(int64_t)i] = per_tri;
		}
	}

	Array out;
	out.resize(3);
	out[0] = res.total;
	out[1] = on_dict;
	out[2] = covered_dict;
	return out;
}

Array ModelLodNative::without_covered(const Array &p_surfaces, const Array &p_indices) const {
	const FightsResult res = compute_fights(p_surfaces, p_indices);
	if (!res.any_covered) {
		return p_indices;
	}
	const int64_t n = p_indices.size();
	Array out;
	out.resize(n);
	for (int64_t i = 0; i < n; i++) {
		if (p_indices[i].get_type() != Variant::PACKED_INT32_ARRAY) {
			out[i] = p_indices[i];
			continue;
		}
		const PackedInt32Array idx = p_indices[i];
		if ((size_t)i >= res.covered_tris.size()) {
			out[i] = idx;
			continue;
		}
		const std::vector<uint8_t> &drop = res.covered_tris[(size_t)i];
		bool any_drop = false;
		for (uint8_t d : drop) {
			if (d) {
				any_drop = true;
				break;
			}
		}
		if (!any_drop) {
			out[i] = idx;
			continue;
		}
		const int64_t in = idx.size();
		const int32_t *ip = idx.ptr();
		std::vector<int32_t> kept;
		kept.reserve((size_t)in);
		for (int64_t t = 0; t + 2 < in; t += 3) {
			const size_t ti = (size_t)(t / 3);
			if (ti < drop.size() && drop[ti]) {
				continue;
			}
			kept.push_back(ip[t]);
			kept.push_back(ip[t + 1]);
			kept.push_back(ip[t + 2]);
		}
		PackedInt32Array kept_arr;
		kept_arr.resize((int64_t)kept.size());
		if (!kept.empty()) {
			std::copy(kept.begin(), kept.end(), kept_arr.ptrw());
		}
		out[i] = kept_arr;
	}
	return out;
}

double ModelLodNative::surface_area(const Array &p_surfaces, const Array &p_indices) const {
	double area = 0.0;
	const int64_t n = std::min(p_surfaces.size(), p_indices.size());
	for (int64_t i = 0; i < n; i++) {
		if (p_surfaces[i].get_type() != Variant::ARRAY || p_indices[i].get_type() != Variant::PACKED_INT32_ARRAY) {
			continue;
		}
		const Array s = p_surfaces[i];
		if (s.is_empty() || s[0].get_type() != Variant::PACKED_VECTOR3_ARRAY) {
			continue;
		}
		const PackedVector3Array v = s[0];
		const PackedInt32Array idx = p_indices[i];
		const int64_t vn = v.size();
		const int64_t in = idx.size();
		const Vector3 *vp = v.ptr();
		const int32_t *ip = idx.ptr();
		for (int64_t t = 0; t + 2 < in; t += 3) {
			const int32_t i0 = ip[t];
			const int32_t i1 = ip[t + 1];
			const int32_t i2 = ip[t + 2];
			if (i0 < 0 || i0 >= vn || i1 < 0 || i1 >= vn || i2 < 0 || i2 >= vn) {
				continue;
			}
			area += (double)(vp[i1] - vp[i0]).cross(vp[i2] - vp[i0]).length() * 0.5;
		}
	}
	return area;
}

Array ModelLodNative::compact_surface(const Array &p_arrays, const PackedInt32Array &p_idx) const {
	Array out;
	out.resize(Mesh::ARRAY_MAX);
	if (p_arrays.size() <= Mesh::ARRAY_VERTEX || p_arrays[Mesh::ARRAY_VERTEX].get_type() != Variant::PACKED_VECTOR3_ARRAY) {
		return out;
	}
	const PackedVector3Array verts = p_arrays[Mesh::ARRAY_VERTEX];
	const int64_t count = verts.size();
	const int64_t in = p_idx.size();
	const int32_t *ip = p_idx.ptr();

	std::vector<int32_t> new_of((size_t)count, -1);
	std::vector<int32_t> used;
	used.reserve((size_t)std::min(count, in));
	PackedInt32Array out_idx;
	out_idx.resize(in);
	int32_t *op = out_idx.ptrw();

	for (int64_t k = 0; k < in; k++) {
		const int32_t v = ip[k];
		if (v < 0 || v >= count) {
			op[k] = 0;
			continue;
		}
		if (new_of[(size_t)v] < 0) {
			new_of[(size_t)v] = (int32_t)used.size();
			used.push_back(v);
		}
		op[k] = new_of[(size_t)v];
	}

	copy_attributes_impl(p_arrays, count, used.data(), (int64_t)used.size(), out);
	out[Mesh::ARRAY_INDEX] = out_idx;
	return out;
}

Dictionary ModelLodNative::build_crown_hull(const Array &p_crown_surfaces) const {
	std::unordered_map<Key3, size_t, Key3Hash> card_lookup;
	struct CardAccum {
		Vector3 mid_sum;
		float half_sum;
		int32_t count;
		float seed;
	};
	std::vector<CardAccum> card_accums;
	std::vector<PuffItem> solid_items;

	const float inf_f = std::numeric_limits<float>::infinity();
	Vector3 core_lo(inf_f, inf_f, inf_f);
	Vector3 core_hi(-inf_f, -inf_f, -inf_f);
	int32_t core_count = 0;
	float core_seed = 0.37f;

	for (int64_t ei = 0; ei < p_crown_surfaces.size(); ei++) {
		if (p_crown_surfaces[ei].get_type() != Variant::ARRAY) {
			continue;
		}
		const Array entry = p_crown_surfaces[ei];
		if (entry.size() < 2 || entry[0].get_type() != Variant::ARRAY) {
			continue;
		}
		const Array arrays = entry[0];
		const bool all_core = (bool)entry[1];
		if (arrays.size() < Mesh::ARRAY_MAX || arrays[Mesh::ARRAY_VERTEX].get_type() != Variant::PACKED_VECTOR3_ARRAY) {
			continue;
		}
		const PackedVector3Array verts = arrays[Mesh::ARRAY_VERTEX];
		const int64_t vn = verts.size();
		const Vector3 *vp = verts.ptr();

		PackedVector2Array uvs;
		bool has_uvs = false;
		const Vector2 *uvp = nullptr;
		if (arrays[Mesh::ARRAY_TEX_UV].get_type() == Variant::PACKED_VECTOR2_ARRAY) {
			uvs = arrays[Mesh::ARRAY_TEX_UV];
			if (uvs.size() == vn) {
				has_uvs = true;
				uvp = uvs.ptr();
			}
		}

		PackedVector2Array seeds;
		bool has_seeds = false;
		const Vector2 *sp = nullptr;
		if (arrays[Mesh::ARRAY_TEX_UV2].get_type() == Variant::PACKED_VECTOR2_ARRAY) {
			seeds = arrays[Mesh::ARRAY_TEX_UV2];
			if (seeds.size() == vn) {
				has_seeds = true;
				sp = seeds.ptr();
			}
		}

		bool has_idx = false;
		PackedInt32Array idx_arr;
		const int32_t *ip = nullptr;
		int64_t in = vn;
		if (arrays[Mesh::ARRAY_INDEX].get_type() == Variant::PACKED_INT32_ARRAY) {
			idx_arr = arrays[Mesh::ARRAY_INDEX];
			has_idx = true;
			ip = idx_arr.ptr();
			in = idx_arr.size();
		}

		for (int64_t t = 0; t + 2 < in; t += 3) {
			const int32_t i0 = has_idx ? ip[t] : (int32_t)t;
			const int32_t i1 = has_idx ? ip[t + 1] : (int32_t)(t + 1);
			const int32_t i2 = has_idx ? ip[t + 2] : (int32_t)(t + 2);
			if (i0 < 0 || i0 >= vn || i1 < 0 || i1 >= vn || i2 < 0 || i2 >= vn) {
				continue;
			}
			int kind = all_core ? 1 : 0;
			if (!all_core && has_uvs) {
				const float u0 = uvp[i0].x;
				kind = (u0 < -1.5f) ? 2 : ((u0 < -0.5f) ? 1 : 0);
			}
			const float seed = has_seeds ? sp[i0].y : 0.0f;
			const Vector3 &p0 = vp[i0];
			const Vector3 &p1 = vp[i1];
			const Vector3 &p2 = vp[i2];

			if (kind == 1) {
				core_lo = core_lo.min(p0).min(p1).min(p2);
				core_hi = core_hi.max(p0).max(p1).max(p2);
				if (core_count == 0 && std::abs(seed) > 1e-5f) {
					core_seed = seed;
				}
				core_count += 1;
			} else if (kind == 2) {
				const Vector3 mid = (p0 + p1 + p2) / 3.0f;
				const float half = std::max((p1 - p0).length(), std::max((p2 - p0).length(), (p2 - p1).length())) * 0.35f;
				solid_items.push_back({ mid, half, seed });
			} else {
				Vector3 mid = (p0 + p1 + p2) / 3.0f;
				float half = std::max((p1 - p0).length(), (p2 - p0).length()) * 0.35f;
				if (has_uvs) {
					const Vector2 &uv0 = uvp[i0];
					const Vector2 d1 = uvp[i1] - uv0;
					const Vector2 d2 = uvp[i2] - uv0;
					const float det = d1.x * d2.y - d1.y * d2.x;
					if (std::abs(det) > 1e-8f) {
						const Vector3 ax = ((p1 - p0) * d2.y - (p2 - p0) * d1.y) / det;
						const Vector3 ay = ((p2 - p0) * d1.x - (p1 - p0) * d2.x) / det;
						mid = p0 - ax * (uv0.x - 0.5f) - ay * (uv0.y - 0.5f);
						half = 0.5f * ax.length();
					}
				}
				const Key3 key{
					(int32_t)std::round(mid.x * 200.0f),
					(int32_t)std::round(mid.y * 200.0f),
					(int32_t)std::round(mid.z * 200.0f)
				};
				auto it = card_lookup.find(key);
				if (it == card_lookup.end()) {
					card_lookup.emplace(key, card_accums.size());
					card_accums.push_back({ mid, half, 1, seed });
				} else {
					CardAccum &g = card_accums[it->second];
					g.mid_sum += mid;
					g.half_sum += half;
					g.count += 1;
				}
			}
		}
	}

	std::vector<Vector3> out_v;
	std::vector<Vector2> out_uv;

	if (!card_accums.empty()) {
		std::vector<PuffItem> cards;
		cards.reserve(card_accums.size());
		for (const CardAccum &g : card_accums) {
			const float cnt = (float)g.count;
			cards.push_back({ g.mid_sum / cnt, g.half_sum / cnt, g.seed });
		}
		const size_t n = cards.size();
		const int target = (n >= 24) ? 8 : ((n >= 14) ? 6 : ((n >= 6) ? 4 : ((n >= 3) ? 2 : 1)));
		cluster_and_emit_puffs(cards, target, 0.45f, 0.10f, 0.0f, out_v, out_uv);
	}

	if (core_count > 0) {
		const Vector3 cmid = (core_lo + core_hi) * 0.5f;
		const float crx = std::max((core_hi.x - core_lo.x) * 0.5f, 0.12f);
		const float cry = std::max((core_hi.y - core_lo.y) * 0.5f, 0.12f);
		const float crz = std::max((core_hi.z - core_lo.z) * 0.5f, 0.12f);
		emit_octahedron(cmid, crx, cry, crz, 0.3927f, core_seed, 1.0f, out_v, out_uv);
	}

	if (!solid_items.empty()) {
		const size_t sn = solid_items.size();
		const int starget = (sn >= 24) ? 8 : ((sn >= 14) ? 6 : ((sn >= 6) ? 4 : ((sn >= 3) ? 2 : 1)));
		cluster_and_emit_puffs(solid_items, starget, 0.50f, 0.10f, 2.0f, out_v, out_uv);
	}

	PackedVector3Array pv;
	pv.resize((int64_t)out_v.size());
	if (!out_v.empty()) {
		std::copy(out_v.begin(), out_v.end(), pv.ptrw());
	}
	PackedVector2Array puv;
	puv.resize((int64_t)out_uv.size());
	if (!out_uv.empty()) {
		std::copy(out_uv.begin(), out_uv.end(), puv.ptrw());
	}

	Dictionary res;
	res["v"] = pv;
	res["uv"] = puv;
	return res;
}

Dictionary ModelLodNative::build_crown_arrays(const Array &p_arrays, bool p_all_core, bool p_decimate_cards, bool p_quad_shadows) const {
	std::vector<Vector3> out_v;
	std::vector<Vector2> out_uv;

	if (p_arrays.size() >= Mesh::ARRAY_MAX && p_arrays[Mesh::ARRAY_VERTEX].get_type() == Variant::PACKED_VECTOR3_ARRAY) {
		const PackedVector3Array verts = p_arrays[Mesh::ARRAY_VERTEX];
		const int64_t vn = verts.size();
		const Vector3 *vp = verts.ptr();

		PackedVector2Array uvs;
		bool has_uvs = false;
		const Vector2 *uvp = nullptr;
		if (p_arrays[Mesh::ARRAY_TEX_UV].get_type() == Variant::PACKED_VECTOR2_ARRAY) {
			uvs = p_arrays[Mesh::ARRAY_TEX_UV];
			if (uvs.size() == vn) {
				has_uvs = true;
				uvp = uvs.ptr();
			}
		}

		PackedVector2Array seeds;
		bool has_seeds = false;
		const Vector2 *sp = nullptr;
		if (p_arrays[Mesh::ARRAY_TEX_UV2].get_type() == Variant::PACKED_VECTOR2_ARRAY) {
			seeds = p_arrays[Mesh::ARRAY_TEX_UV2];
			if (seeds.size() == vn) {
				has_seeds = true;
				sp = seeds.ptr();
			}
		}

		bool has_idx = false;
		PackedInt32Array idx_arr;
		const int32_t *ip = nullptr;
		int64_t in = vn;
		if (p_arrays[Mesh::ARRAY_INDEX].get_type() == Variant::PACKED_INT32_ARRAY) {
			idx_arr = p_arrays[Mesh::ARRAY_INDEX];
			has_idx = true;
			ip = idx_arr.ptr();
			in = idx_arr.size();
		}

		int64_t card_tri = 0;
		const float scale = p_decimate_cards ? 0.985f : 0.77f;

		for (int64_t t = 0; t + 2 < in; t += 3) {
			const int32_t k0 = has_idx ? ip[t] : (int32_t)t;
			const int32_t k1 = has_idx ? ip[t + 1] : (int32_t)(t + 1);
			const int32_t k2 = has_idx ? ip[t + 2] : (int32_t)(t + 2);
			if (k0 < 0 || k0 >= vn || k1 < 0 || k1 >= vn || k2 < 0 || k2 >= vn) {
				continue;
			}
			float kind = p_all_core ? 1.0f : 0.0f;
			if (!p_all_core && has_uvs) {
				const float u0 = uvp[k0].x;
				kind = (u0 < -1.5f) ? 2.0f : ((u0 < -0.5f) ? 1.0f : 0.0f);
			}
			int64_t card_id = 0;
			int64_t tri_in_card = 0;
			if (kind == 0.0f) {
				card_id = card_tri / 2;
				tri_in_card = card_tri & 1;
				card_tri += 1;
				if (p_decimate_cards && (card_id & 1) == 1) {
					continue;
				}
			}
			const float seed = has_seeds ? sp[k0].y : 0.0f;
			Vector3 p[3] = { vp[k0], vp[k1], vp[k2] };

			bool emitted_poly = false;
			if (kind == 0.0f && has_uvs) {
				const Vector3 e1 = p[1] - p[0];
				const Vector3 e2 = p[2] - p[0];
				const Vector2 d1 = uvp[k1] - uvp[k0];
				const Vector2 d2 = uvp[k2] - uvp[k0];
				const float det = d1.x * d2.y - d1.y * d2.x;
				if (std::abs(det) > 1e-8f) {
					const Vector3 ax = (e1 * d2.y - e2 * d1.y) / det;
					const Vector3 ay = (e2 * d1.x - e1 * d2.x) / det;
					const Vector2 &uv0 = uvp[k0];
					const Vector3 middle = p[0] - ax * (uv0.x - 0.5f) - ay * (uv0.y - 0.5f);
					if (!p_quad_shadows) {
						if (tri_in_card == 1) {
							continue;
						}
						const int sides = 6 + ((int)(card_id + (int64_t)std::floor((double)seed * 31.0)) & 1);
						const double theta0 = fposmod_d((double)seed * 13.37 + (double)card_id * 0.7, TAU_D);
						const double sign_det = (det > 0.0f) ? 1.0 : -1.0;
						Vector3 pts[7];
						for (int i = 0; i < sides; i++) {
							const double ang = theta0 + (double)i * (TAU_D / (double)sides) * sign_det;
							const double h = fposmod_d(std::sin(((double)seed + (double)card_id * 0.13) * 91.7 + (double)i * 37.3) * 43758.5453, 1.0);
							const float rad = (float)((0.42 + 0.07 * h) * (double)scale);
							pts[i] = middle + ax * ((float)std::cos(ang) * rad) + ay * ((float)std::sin(ang) * rad);
						}
						const Vector2 uv_pair(seed, kind);
						for (int i = 1; i < sides - 1; i++) {
							out_v.push_back(pts[0]);
							out_v.push_back(pts[i]);
							out_v.push_back(pts[i + 1]);
							out_uv.push_back(uv_pair);
							out_uv.push_back(uv_pair);
							out_uv.push_back(uv_pair);
						}
						emitted_poly = true;
					} else {
						for (int c = 0; c < 3; c++) {
							p[c] = middle + (p[c] - middle) * scale;
						}
					}
				}
			}
			if (!emitted_poly) {
				const Vector2 uv_pair(seed, kind);
				for (int c = 0; c < 3; c++) {
					out_v.push_back(p[c]);
					out_uv.push_back(uv_pair);
				}
			}
		}
	}

	PackedVector3Array pv;
	pv.resize((int64_t)out_v.size());
	if (!out_v.empty()) {
		std::copy(out_v.begin(), out_v.end(), pv.ptrw());
	}
	PackedVector2Array puv;
	puv.resize((int64_t)out_uv.size());
	if (!out_uv.empty()) {
		std::copy(out_uv.begin(), out_uv.end(), puv.ptrw());
	}

	Dictionary res;
	res["v"] = pv;
	res["uv"] = puv;
	return res;
}

Dictionary ModelLodNative::parse_tree_cards(const Array &p_arrays, const PackedInt32Array &p_index) const {
	Dictionary out;
	if (p_arrays.size() < Mesh::ARRAY_MAX || p_arrays[Mesh::ARRAY_VERTEX].get_type() != Variant::PACKED_VECTOR3_ARRAY) {
		out["centers"] = PackedVector3Array();
		out["starts"] = PackedInt32Array();
		out["tris"] = PackedInt32Array();
		out["non_card"] = PackedInt32Array();
		return out;
	}

	const PackedVector3Array verts = p_arrays[Mesh::ARRAY_VERTEX];
	const int64_t vn = verts.size();
	const Vector3 *vp = verts.ptr();

	PackedVector2Array uvs;
	bool has_uvs = false;
	const Vector2 *uvp = nullptr;
	if (p_arrays[Mesh::ARRAY_TEX_UV].get_type() == Variant::PACKED_VECTOR2_ARRAY) {
		uvs = p_arrays[Mesh::ARRAY_TEX_UV];
		if (uvs.size() == vn) {
			has_uvs = true;
			uvp = uvs.ptr();
		}
	}

	const int64_t in = p_index.size();
	const int32_t *ip = p_index.ptr();

	struct CardGroup {
		Vector3 mid_sum;
		int32_t count;
		std::vector<int32_t> tris;
	};
	std::unordered_map<Key3, size_t, Key3Hash> group_lookup;
	std::vector<CardGroup> groups;
	std::vector<int32_t> non_card;

	for (int64_t t = 0; t + 2 < in; t += 3) {
		const int32_t i0 = ip[t];
		const int32_t i1 = ip[t + 1];
		const int32_t i2 = ip[t + 2];
		if (i0 < 0 || i0 >= vn || i1 < 0 || i1 >= vn || i2 < 0 || i2 >= vn) {
			continue;
		}
		if (has_uvs && uvp[i0].x < -0.5f) {
			non_card.push_back(i0);
			non_card.push_back(i1);
			non_card.push_back(i2);
			continue;
		}
		const Vector3 &p0 = vp[i0];
		const Vector3 &p1 = vp[i1];
		const Vector3 &p2 = vp[i2];
		Vector3 mid = (p0 + p1 + p2) / 3.0f;
		if (has_uvs) {
			const Vector2 &uv0 = uvp[i0];
			const Vector2 d1 = uvp[i1] - uv0;
			const Vector2 d2 = uvp[i2] - uv0;
			const float det = d1.x * d2.y - d1.y * d2.x;
			if (std::abs(det) > 1e-8f) {
				const Vector3 ax = ((p1 - p0) * d2.y - (p2 - p0) * d1.y) / det;
				const Vector3 ay = ((p2 - p0) * d1.x - (p1 - p0) * d2.x) / det;
				mid = p0 - ax * (uv0.x - 0.5f) - ay * (uv0.y - 0.5f);
			}
		}
		const Key3 key{
			(int32_t)std::round(mid.x * 200.0f),
			(int32_t)std::round(mid.y * 200.0f),
			(int32_t)std::round(mid.z * 200.0f)
		};
		auto it = group_lookup.find(key);
		if (it == group_lookup.end()) {
			group_lookup.emplace(key, groups.size());
			CardGroup g;
			g.mid_sum = mid;
			g.count = 1;
			g.tris = { i0, i1, i2 };
			groups.push_back(std::move(g));
		} else {
			CardGroup &g = groups[it->second];
			g.mid_sum += mid;
			g.count += 1;
			g.tris.push_back(i0);
			g.tris.push_back(i1);
			g.tris.push_back(i2);
		}
	}

	float ymin = std::numeric_limits<float>::infinity();
	for (CardGroup &g : groups) {
		g.mid_sum = g.mid_sum / (float)g.count;
		if (!g.mid_sum.is_finite()) {
			g.mid_sum = Vector3(); // (the cards are sorted by their middles, so each has to be a number)
		}
		ymin = std::min(ymin, g.mid_sum.y);
	}

	std::vector<SortedCard> cards;
	cards.reserve(groups.size());
	for (CardGroup &g : groups) {
		const Vector3 c = g.mid_sum;
		SortedCard sc;
		sc.center = c;
		sc.layer = (int32_t)std::floor(((double)c.y - (double)ymin) / 0.6);
		sc.angle = std::atan2((double)c.z, (double)c.x);
		sc.tris = std::move(g.tris);
		cards.push_back(std::move(sc));
	}

	std::sort(cards.begin(), cards.end(), [](const SortedCard &a, const SortedCard &b) {
		if (a.layer != b.layer) {
			return a.layer < b.layer;
		}
		if (a.angle != b.angle) {
			return a.angle < b.angle;
		}
		if (a.center.y != b.center.y) {
			return a.center.y < b.center.y;
		}
		if (a.center.x != b.center.x) {
			return a.center.x < b.center.x;
		}
		return a.center.z < b.center.z;
	});

	PackedVector3Array centers;
	centers.resize((int64_t)cards.size());
	Vector3 *cp = centers.ptrw();

	PackedInt32Array starts;
	starts.resize((int64_t)cards.size() + 1);
	int32_t *sp = starts.ptrw();

	int64_t total_tris = 0;
	for (size_t i = 0; i < cards.size(); i++) {
		cp[i] = cards[i].center;
		sp[i] = (int32_t)total_tris;
		total_tris += (int64_t)cards[i].tris.size();
	}
	sp[cards.size()] = (int32_t)total_tris;

	PackedInt32Array tris_arr;
	tris_arr.resize(total_tris);
	int32_t *tp = tris_arr.ptrw();
	for (size_t i = 0; i < cards.size(); i++) {
		const std::vector<int32_t> &ct = cards[i].tris;
		std::copy(ct.begin(), ct.end(), tp + sp[i]);
	}

	PackedInt32Array nc_arr;
	nc_arr.resize((int64_t)non_card.size());
	if (!non_card.empty()) {
		std::copy(non_card.begin(), non_card.end(), nc_arr.ptrw());
	}

	out["centers"] = centers;
	out["starts"] = starts;
	out["tris"] = tris_arr;
	out["non_card"] = nc_arr;
	return out;
}

PackedInt32Array ModelLodNative::pick_tree_cards(int p_card_count, int p_step, int p_min_cards) const {
	PackedInt32Array out;
	if (p_card_count <= 0) {
		return out;
	}
	if (p_card_count <= p_min_cards || p_step <= 1) {
		out.resize(p_card_count);
		int32_t *op = out.ptrw();
		for (int i = 0; i < p_card_count; i++) {
			op[i] = i;
		}
		return out;
	}
	std::vector<int32_t> kept;
	kept.reserve((size_t)((p_card_count + p_step - 1) / p_step));
	for (int k = 0; k < p_card_count; k++) {
		if (k % p_step == 0) {
			kept.push_back(k);
		}
	}
	if ((int)kept.size() >= p_min_cards) {
		out.resize((int64_t)kept.size());
		std::copy(kept.begin(), kept.end(), out.ptrw());
		return out;
	}
	out.resize(p_min_cards);
	int32_t *op = out.ptrw();
	for (int j = 0; j < p_min_cards; j++) {
		op[j] = (int32_t)((int64_t)j * (int64_t)p_card_count / (int64_t)p_min_cards);
	}
	return out;
}

Array ModelLodNative::build_tree_card_surface(const Array &p_arrays, const PackedVector3Array &p_centers,
		const PackedInt32Array &p_starts, const PackedInt32Array &p_tris,
		const PackedInt32Array &p_kept, double p_scale, const PackedInt32Array &p_core_idx) const {
	Array out;
	out.resize(Mesh::ARRAY_MAX);
	if (p_arrays.size() <= Mesh::ARRAY_VERTEX || p_arrays[Mesh::ARRAY_VERTEX].get_type() != Variant::PACKED_VECTOR3_ARRAY) {
		return out;
	}

	const PackedVector3Array src_verts = p_arrays[Mesh::ARRAY_VERTEX];
	const int64_t count = src_verts.size();
	const Vector3 *vp = src_verts.ptr();
	const Vector3 *cp = p_centers.ptr();
	const int64_t cn = p_centers.size();
	const int32_t *sp = p_starts.ptr();
	const int64_t sn = p_starts.size();
	const int32_t *tp = p_tris.ptr();
	const int64_t tn = p_tris.size();
	const int32_t *kp = p_kept.ptr();
	const int64_t kn = p_kept.size();
	const float scale_f = (float)p_scale;

	std::vector<int32_t> used;
	std::vector<Vector3> out_pos;
	std::vector<int32_t> out_idx;
	std::unordered_map<int32_t, int32_t> local_map;

	for (int64_t i = 0; i < kn; i++) {
		const int32_t ci = kp[i];
		if (ci < 0 || ci >= cn || (int64_t)ci + 1 >= sn) {
			continue;
		}
		const Vector3 &center = cp[ci];
		const int32_t s0 = std::max<int32_t>(0, sp[ci]);
		const int32_t s1 = std::min<int32_t>((int32_t)tn, sp[ci + 1]);
		local_map.clear();
		for (int32_t ti = s0; ti < s1; ti++) {
			const int32_t orig = tp[ti];
			if (orig < 0 || orig >= count) {
				continue;
			}
			auto it = local_map.find(orig);
			int32_t dst_i;
			if (it == local_map.end()) {
				dst_i = (int32_t)used.size();
				local_map.emplace(orig, dst_i);
				used.push_back(orig);
				out_pos.push_back(center + (vp[orig] - center) * scale_f);
			} else {
				dst_i = it->second;
			}
			out_idx.push_back(dst_i);
		}
	}

	if (!p_core_idx.is_empty()) {
		local_map.clear();
		const int64_t core_n = p_core_idx.size();
		const int32_t *core_p = p_core_idx.ptr();
		for (int64_t i = 0; i < core_n; i++) {
			const int32_t orig = core_p[i];
			if (orig < 0 || orig >= count) {
				continue;
			}
			auto it = local_map.find(orig);
			int32_t dst_i;
			if (it == local_map.end()) {
				dst_i = (int32_t)used.size();
				local_map.emplace(orig, dst_i);
				used.push_back(orig);
				out_pos.push_back(vp[orig]);
			} else {
				dst_i = it->second;
			}
			out_idx.push_back(dst_i);
		}
	}

	PackedVector3Array pos_arr;
	pos_arr.resize((int64_t)out_pos.size());
	if (!out_pos.empty()) {
		std::copy(out_pos.begin(), out_pos.end(), pos_arr.ptrw());
	}
	PackedInt32Array idx_arr;
	idx_arr.resize((int64_t)out_idx.size());
	if (!out_idx.empty()) {
		std::copy(out_idx.begin(), out_idx.end(), idx_arr.ptrw());
	}

	out[Mesh::ARRAY_VERTEX] = pos_arr;
	copy_attributes_impl(p_arrays, count, used.data(), (int64_t)used.size(), out);
	out[Mesh::ARRAY_INDEX] = idx_arr;
	return out;
}

void ModelLodNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("weld_positions", "surfaces", "rows"), &ModelLodNative::weld_positions, DEFVAL(Variant()));
	ClassDB::bind_method(D_METHOD("winding", "verts", "normals", "idx"), &ModelLodNative::winding);
	ClassDB::bind_method(D_METHOD("smooth_normals", "verts", "idx", "sign"), &ModelLodNative::smooth_normals, DEFVAL(-1.0));
	ClassDB::bind_method(D_METHOD("remap_simplified_vertices", "verts", "src_normals", "remap", "lod", "sign"), &ModelLodNative::remap_simplified_vertices);
	ClassDB::bind_method(D_METHOD("analyze_parts", "verts", "idx"), &ModelLodNative::analyze_parts);
	ClassDB::bind_method(D_METHOD("parts_kept_by", "verts", "part_of", "boxes", "whole", "lod", "error", "remap"),
			&ModelLodNative::parts_kept_by, DEFVAL(PackedInt32Array()));
	ClassDB::bind_method(D_METHOD("simplify_tubes", "verts", "idx", "error"), &ModelLodNative::simplify_tubes);
	ClassDB::bind_method(D_METHOD("fights", "surfaces", "indices"), &ModelLodNative::fights);
	ClassDB::bind_method(D_METHOD("without_covered", "surfaces", "indices"), &ModelLodNative::without_covered);
	ClassDB::bind_method(D_METHOD("surface_area", "surfaces", "indices"), &ModelLodNative::surface_area);
	ClassDB::bind_method(D_METHOD("compact_surface", "arrays", "idx"), &ModelLodNative::compact_surface);
	ClassDB::bind_method(D_METHOD("build_crown_hull", "crown_surfaces"), &ModelLodNative::build_crown_hull);
	ClassDB::bind_method(D_METHOD("build_crown_arrays", "arrays", "all_core", "decimate_cards", "quad_shadows"), &ModelLodNative::build_crown_arrays);
	ClassDB::bind_method(D_METHOD("parse_tree_cards", "arrays", "index"), &ModelLodNative::parse_tree_cards);
	ClassDB::bind_method(D_METHOD("pick_tree_cards", "card_count", "step", "min_cards"), &ModelLodNative::pick_tree_cards);
	ClassDB::bind_method(D_METHOD("build_tree_card_surface", "arrays", "centers", "starts", "tris", "kept", "scale", "core_idx"),
			&ModelLodNative::build_tree_card_surface);
}
