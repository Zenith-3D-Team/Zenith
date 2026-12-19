// SPDX-License-Identifier: GPL-3.0-or-later
#include "creature_mesh_slice_native.h"

#include <godot_cpp/classes/mesh.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/color.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_color_array.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_float64_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_vector2_array.hpp>
#include <godot_cpp/variant/packed_vector3_array.hpp>
#include <godot_cpp/variant/vector2.hpp>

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

constexpr double SPLIT_HEAD_Z = -0.42;
constexpr double SPLIT_ABDOMEN_Z = 0.36;
constexpr double WORM_HEAD_Y = 2.55;
constexpr double WORM_ABDOMEN_Y = 1.25;

struct WeldKey {
	int32_t x;
	int32_t y;
	int32_t z;
	bool operator==(const WeldKey &o) const { return x == o.x && y == o.y && z == o.z; }
};

struct WeldKeyHash {
	size_t operator()(const WeldKey &k) const {
		uint64_t h = (uint64_t)(uint32_t)k.x * 73856093ULL;
		h ^= (uint64_t)(uint32_t)k.y * 19349663ULL;
		h ^= (uint64_t)(uint32_t)k.z * 83492791ULL;
		h ^= h >> 33;
		h *= 0xff51afd7ed558ccdULL;
		h ^= h >> 33;
		return (size_t)h;
	}
};

struct Edge {
	int32_t a;
	int32_t b;
};

inline uint64_t edge_key(int32_t a, int32_t b) {
	return ((uint64_t)(uint32_t)a << 32) | (uint64_t)(uint32_t)b;
}

struct EdgeSet {
	std::vector<Edge> list;
	std::unordered_set<uint64_t> keys;

	void add(int32_t a, int32_t b) {
		if (a == b) {
			return;
		}
		const uint64_t k = edge_key(a, b);
		if (keys.insert(k).second) {
			list.push_back({ a, b });
		}
	}

	bool has(int32_t a, int32_t b) const {
		return keys.find(edge_key(a, b)) != keys.end();
	}
};

int32_t weld_point(const Vector3 &p, double inv_weld, std::unordered_map<WeldKey, int32_t, WeldKeyHash> &weld_map,
		std::vector<Vector3> &weld_pos) {
	const WeldKey key{
		(int32_t)std::llround((double)p.x * inv_weld),
		(int32_t)std::llround((double)p.y * inv_weld),
		(int32_t)std::llround((double)p.z * inv_weld)
	};
	auto it = weld_map.find(key);
	if (it != weld_map.end()) {
		return it->second;
	}
	const int32_t id = (int32_t)weld_pos.size();
	weld_map.emplace(key, id);
	weld_pos.push_back(p);
	return id;
}

template <typename PackedT>
Variant slice_typed_attr(const PackedT &arr, const int32_t *picked, int64_t pn, int64_t vert_count) {
	const int64_t sz = arr.size();
	if (vert_count <= 0) {
		return Variant();
	}
	const int64_t stride = sz / vert_count;
	if (stride <= 0 || stride * vert_count != sz) {
		return Variant();
	}
	PackedT out;
	out.resize(pn * stride);
	const auto *sp = arr.ptr();
	auto *dp = out.ptrw();
	for (int64_t i = 0; i < pn; i++) {
		const int64_t si = (int64_t)picked[i] * stride;
		const int64_t di = i * stride;
		for (int64_t k = 0; k < stride; k++) {
			dp[di + k] = sp[si + k];
		}
	}
	return out;
}

Variant slice_vertex_array(const Variant &src, const int32_t *picked, int64_t pn, int64_t vert_count) {
	if (vert_count <= 0) {
		return Variant();
	}
	switch (src.get_type()) {
		case Variant::PACKED_FLOAT32_ARRAY:
			return slice_typed_attr<PackedFloat32Array>(src, picked, pn, vert_count);
		case Variant::PACKED_BYTE_ARRAY:
			return slice_typed_attr<PackedByteArray>(src, picked, pn, vert_count);
		case Variant::PACKED_INT32_ARRAY:
			return slice_typed_attr<PackedInt32Array>(src, picked, pn, vert_count);
		case Variant::PACKED_FLOAT64_ARRAY:
			return slice_typed_attr<PackedFloat64Array>(src, picked, pn, vert_count);
		default:
			return Variant();
	}
}

Dictionary slice_one_surface(int64_t s, int64_t fmt, const Array &src, const PackedVector3Array &v_arr,
		const Variant &uv_raw, const PackedInt32Array &picked, const Vector3 &centroid) {
	const int64_t vn = v_arr.size();
	const int64_t pn = picked.size();
	const Vector3 *vp = v_arr.ptr();
	const int32_t *pp = picked.ptr();

	Array dst;
	dst.resize(Mesh::ARRAY_MAX);

	for (int64_t i = 0; i < pn; i++) {
		if (pp[i] < 0 || pp[i] >= vn) {
			return Dictionary();
		}
	}

	PackedVector3Array out_v;
	out_v.resize(pn);
	Vector3 *ovp = out_v.ptrw();
	for (int64_t i = 0; i < pn; i++) {
		ovp[i] = vp[pp[i]] - centroid;
	}
	dst[Mesh::ARRAY_VERTEX] = out_v;

	if (src.size() > Mesh::ARRAY_NORMAL && src[Mesh::ARRAY_NORMAL].get_type() == Variant::PACKED_VECTOR3_ARRAY) {
		const PackedVector3Array sn = src[Mesh::ARRAY_NORMAL];
		if (sn.size() == vn) {
			PackedVector3Array out_n;
			out_n.resize(pn);
			const Vector3 *snp = sn.ptr();
			Vector3 *onp = out_n.ptrw();
			for (int64_t i = 0; i < pn; i++) {
				onp[i] = snp[pp[i]];
			}
			dst[Mesh::ARRAY_NORMAL] = out_n;
		}
	}

	if (src.size() > Mesh::ARRAY_TANGENT && src[Mesh::ARRAY_TANGENT].get_type() == Variant::PACKED_FLOAT32_ARRAY) {
		const PackedFloat32Array st = src[Mesh::ARRAY_TANGENT];
		if (st.size() == vn * 4) {
			PackedFloat32Array out_t;
			out_t.resize(pn * 4);
			const float *stp = st.ptr();
			float *otp = out_t.ptrw();
			for (int64_t i = 0; i < pn; i++) {
				const int64_t si = (int64_t)pp[i] * 4;
				const int64_t di = i * 4;
				otp[di] = stp[si];
				otp[di + 1] = stp[si + 1];
				otp[di + 2] = stp[si + 2];
				otp[di + 3] = stp[si + 3];
			}
			dst[Mesh::ARRAY_TANGENT] = out_t;
		}
	}

	if (src.size() > Mesh::ARRAY_COLOR && src[Mesh::ARRAY_COLOR].get_type() == Variant::PACKED_COLOR_ARRAY) {
		const PackedColorArray sc = src[Mesh::ARRAY_COLOR];
		if (sc.size() == vn) {
			PackedColorArray out_c;
			out_c.resize(pn);
			const Color *scp = sc.ptr();
			Color *ocp = out_c.ptrw();
			for (int64_t i = 0; i < pn; i++) {
				ocp[i] = scp[pp[i]];
			}
			dst[Mesh::ARRAY_COLOR] = out_c;
		}
	}

	if (uv_raw.get_type() == Variant::PACKED_VECTOR2_ARRAY) {
		const PackedVector2Array uv_arr = uv_raw;
		if (uv_arr.size() == vn) {
			PackedVector2Array out_uv;
			out_uv.resize(pn);
			const Vector2 *uvp = uv_arr.ptr();
			Vector2 *ouvp = out_uv.ptrw();
			for (int64_t i = 0; i < pn; i++) {
				ouvp[i] = uvp[pp[i]];
			}
			dst[Mesh::ARRAY_TEX_UV] = out_uv;
		}
	}

	if (src.size() > Mesh::ARRAY_TEX_UV2 && src[Mesh::ARRAY_TEX_UV2].get_type() == Variant::PACKED_VECTOR2_ARRAY) {
		const PackedVector2Array suv2 = src[Mesh::ARRAY_TEX_UV2];
		if (suv2.size() == vn) {
			PackedVector2Array out_uv2;
			out_uv2.resize(pn);
			const Vector2 *suv2p = suv2.ptr();
			Vector2 *ouv2p = out_uv2.ptrw();
			for (int64_t i = 0; i < pn; i++) {
				ouv2p[i] = suv2p[pp[i]];
			}
			dst[Mesh::ARRAY_TEX_UV2] = out_uv2;
		}
	}

	static constexpr int custom_slots[6] = {
		Mesh::ARRAY_CUSTOM0, Mesh::ARRAY_CUSTOM1, Mesh::ARRAY_CUSTOM2, Mesh::ARRAY_CUSTOM3,
		Mesh::ARRAY_BONES, Mesh::ARRAY_WEIGHTS
	};
	for (int ci : custom_slots) {
		if (src.size() > ci && src[ci].get_type() != Variant::NIL) {
			const Variant copied = slice_vertex_array(src[ci], pp, pn, vn);
			if (copied.get_type() != Variant::NIL) {
				dst[ci] = copied;
			}
		}
	}

	Dictionary piece;
	piece["s"] = s;
	piece["fmt"] = fmt & ~(int64_t)Mesh::ARRAY_FORMAT_INDEX;
	piece["arrays"] = dst;
	return piece;
}

std::vector<int32_t> trace_chain(int32_t start_v, const std::unordered_map<int32_t, std::vector<int32_t>> &adj,
		std::unordered_set<uint64_t> &used, int32_t max_steps) {
	std::vector<int32_t> chain;
	chain.push_back(start_v);
	int32_t cur = start_v;
	for (int32_t step = 0; step < max_steps; step++) {
		auto it = adj.find(cur);
		if (it == adj.end()) {
			break;
		}
		int32_t picked = -1;
		for (int32_t nxt : it->second) {
			const uint64_t ek = edge_key(cur, nxt);
			if (used.find(ek) == used.end()) {
				used.insert(ek);
				picked = nxt;
				break;
			}
		}
		if (picked < 0) {
			break;
		}
		chain.push_back(picked);
		cur = picked;
		if (cur == start_v) {
			break;
		}
	}
	return chain;
}

void emit_cap_tri_oriented(const Vector3 &center, const Vector3 &pa, const Vector3 &pb, const Vector3 &outward,
		bool flip, std::vector<Vector3> &cap_v, std::vector<Vector3> &cap_n,
		std::vector<Color> &cap_c, std::vector<Vector2> &cap_uv) {
	Vector3 v1 = flip ? pb : pa;
	Vector3 v2 = flip ? pa : pb;
	const Vector3 cr = (v1 - center).cross(v2 - center);
	if (cr.length_squared() < 1e-12f) {
		return;
	}
	cap_v.push_back(center);
	cap_v.push_back(v1);
	cap_v.push_back(v2);
	cap_n.push_back(outward);
	cap_n.push_back(outward);
	cap_n.push_back(outward);
	cap_c.push_back(Color(0.72f, 0.72f, 0.72f, 0.70f));
	cap_c.push_back(Color(1.0f, 1.0f, 1.0f, 0.95f));
	cap_c.push_back(Color(1.0f, 1.0f, 1.0f, 0.95f));
	cap_uv.push_back(Vector2(0.0f, 0.0f));
	cap_uv.push_back(Vector2(0.0f, 0.0f));
	cap_uv.push_back(Vector2(0.0f, 0.0f));
}

void cap_cut_loops(const std::vector<Edge> &cut_edges, const std::vector<Vector3> &weld_pos, const Vector3 &centroid,
		const Vector3 &outward, double scale, std::vector<Vector3> &cap_v, std::vector<Vector3> &cap_n,
		std::vector<Color> &cap_c, std::vector<Vector2> &cap_uv) {
	std::unordered_map<int32_t, std::vector<int32_t>> adj;
	std::unordered_map<int32_t, int32_t> indeg;
	std::unordered_map<int32_t, int32_t> outdeg;
	std::vector<int32_t> outdeg_order;

	for (const Edge &e : cut_edges) {
		adj[e.a].push_back(e.b);
		if (outdeg.find(e.a) == outdeg.end()) {
			outdeg_order.push_back(e.a);
		}
		outdeg[e.a] += 1;
		indeg[e.b] += 1;
	}

	std::unordered_set<uint64_t> used;
	std::vector<std::vector<int32_t>> closed_loops;
	std::vector<std::vector<int32_t>> open_chains;
	const int32_t max_steps = (int32_t)cut_edges.size() + 2;

	for (int32_t start_v : outdeg_order) {
		while (outdeg[start_v] > indeg[start_v]) {
			std::vector<int32_t> chain = trace_chain(start_v, adj, used, max_steps);
			if (chain.size() < 2) {
				break;
			}
			outdeg[start_v] -= 1;
			if (chain.size() >= 4 && chain.front() == chain.back()) {
				closed_loops.push_back(std::move(chain));
			} else {
				open_chains.push_back(std::move(chain));
			}
		}
	}

	for (const Edge &e : cut_edges) {
		if (used.find(edge_key(e.a, e.b)) != used.end()) {
			continue;
		}
		std::vector<int32_t> chain = trace_chain(e.a, adj, used, max_steps);
		if (chain.size() >= 4 && chain.front() == chain.back()) {
			closed_loops.push_back(std::move(chain));
		} else if (chain.size() >= 2) {
			open_chains.push_back(std::move(chain));
		}
	}

	const Vector3 bulge = outward * (float)(0.006 * scale);
	for (const std::vector<int32_t> &loop : closed_loops) {
		const size_t n = loop.size() - 1;
		Vector3 center(0.0f, 0.0f, 0.0f);
		for (size_t j = 0; j < n; j++) {
			center += weld_pos[(size_t)loop[j]];
		}
		center = center / (float)n + bulge - centroid;
		double loop_dot = 0.0;
		for (size_t j = 0; j < n; j++) {
			const Vector3 pa = weld_pos[(size_t)loop[j]] - centroid;
			const Vector3 pb = weld_pos[(size_t)loop[j + 1]] - centroid;
			loop_dot += (double)(pa - center).cross(pb - center).dot(outward);
		}
		const bool flip = loop_dot > 0.0;
		for (size_t j = 0; j < n; j++) {
			const Vector3 pa = weld_pos[(size_t)loop[j]] - centroid;
			const Vector3 pb = weld_pos[(size_t)loop[j + 1]] - centroid;
			emit_cap_tri_oriented(center, pa, pb, outward, flip, cap_v, cap_n, cap_c, cap_uv);
		}
	}

	if (!open_chains.empty()) {
		Vector3 center(0.0f, 0.0f, 0.0f);
		size_t count = 0;
		for (const std::vector<int32_t> &ch : open_chains) {
			for (int32_t vid : ch) {
				center += weld_pos[(size_t)vid];
				count += 1;
			}
		}
		center = center / (float)std::max<size_t>(count, 1) + bulge - centroid;
		double fan_dot = 0.0;
		for (const std::vector<int32_t> &ch : open_chains) {
			for (size_t j = 0; j + 1 < ch.size(); j++) {
				const Vector3 pa = weld_pos[(size_t)ch[j]] - centroid;
				const Vector3 pb = weld_pos[(size_t)ch[j + 1]] - centroid;
				fan_dot += (double)(pa - center).cross(pb - center).dot(outward);
			}
		}
		const bool flip = fan_dot > 0.0;
		for (const std::vector<int32_t> &ch : open_chains) {
			for (size_t j = 0; j + 1 < ch.size(); j++) {
				const Vector3 pa = weld_pos[(size_t)ch[j]] - centroid;
				const Vector3 pb = weld_pos[(size_t)ch[j + 1]] - centroid;
				emit_cap_tri_oriented(center, pa, pb, outward, flip, cap_v, cap_n, cap_c, cap_uv);
			}
		}
		std::vector<uint8_t> used_starts(open_chains.size(), 0);
		for (size_t ci = 0; ci < open_chains.size(); ci++) {
			const std::vector<int32_t> &ch_end = open_chains[ci];
			const Vector3 &end_p = weld_pos[(size_t)ch_end.back()];
			int best_j = -1;
			float best_d = std::numeric_limits<float>::infinity();
			for (size_t cj = 0; cj < open_chains.size(); cj++) {
				if (used_starts[cj]) {
					continue;
				}
				const std::vector<int32_t> &ch_start = open_chains[cj];
				const float d = end_p.distance_squared_to(weld_pos[(size_t)ch_start.front()]);
				if (d < best_d) {
					best_d = d;
					best_j = (int)cj;
				}
			}
			if (best_j >= 0) {
				used_starts[(size_t)best_j] = 1;
				const std::vector<int32_t> &ch_next = open_chains[(size_t)best_j];
				const Vector3 pa = end_p - centroid;
				const Vector3 pb = weld_pos[(size_t)ch_next.front()] - centroid;
				emit_cap_tri_oriented(center, pa, pb, outward, flip, cap_v, cap_n, cap_c, cap_uv);
			}
		}
	}
}

Variant cut_cap_arrays(int target_part, const EdgeSet part_edges[3], const std::vector<Vector3> &weld_pos,
		const Vector3 &centroid, double scale, double head_cut, double abd_cut, bool y_axis) {
	struct CutSpec {
		int other_part;
		double cut_pos;
		Vector3 outward;
	};
	std::vector<CutSpec> cuts;
	if (y_axis) {
		if (target_part == 0) {
			cuts.push_back({ 1, head_cut, Vector3(0.0f, -1.0f, 0.0f) });
		} else if (target_part == 1) {
			cuts.push_back({ 0, head_cut, Vector3(0.0f, 1.0f, 0.0f) });
			cuts.push_back({ 2, abd_cut, Vector3(0.0f, -1.0f, 0.0f) });
		} else if (target_part == 2) {
			cuts.push_back({ 1, abd_cut, Vector3(0.0f, 1.0f, 0.0f) });
		}
	} else {
		if (target_part == 0) {
			cuts.push_back({ 1, head_cut, Vector3(0.0f, 0.0f, 1.0f) });
		} else if (target_part == 1) {
			cuts.push_back({ 0, head_cut, Vector3(0.0f, 0.0f, -1.0f) });
			cuts.push_back({ 2, abd_cut, Vector3(0.0f, 0.0f, 1.0f) });
		} else if (target_part == 2) {
			cuts.push_back({ 1, abd_cut, Vector3(0.0f, 0.0f, -1.0f) });
		}
	}

	std::vector<Vector3> cap_v;
	std::vector<Vector3> cap_n;
	std::vector<Color> cap_c;
	std::vector<Vector2> cap_uv;
	const EdgeSet &mine = part_edges[target_part];

	for (const CutSpec &spec : cuts) {
		const EdgeSet &theirs = part_edges[spec.other_part];
		std::vector<Edge> cut_edges;
		for (const Edge &e : mine.list) {
			if (theirs.has(e.b, e.a)) {
				cut_edges.push_back(e);
			}
		}
		if (cut_edges.empty()) {
			const double cut_tol = 0.18 * scale;
			for (const Edge &e : mine.list) {
				if (!mine.has(e.b, e.a)) {
					const Vector3 &va = weld_pos[(size_t)e.a];
					const Vector3 &vb = weld_pos[(size_t)e.b];
					const double mid_coord = ((double)(y_axis ? (va.y + vb.y) : (va.z + vb.z))) * 0.5;
					if (std::abs(mid_coord - spec.cut_pos) <= cut_tol) {
						cut_edges.push_back(e);
					}
				}
			}
		}
		if (cut_edges.empty()) {
			continue;
		}
		cap_cut_loops(cut_edges, weld_pos, centroid, spec.outward, scale, cap_v, cap_n, cap_c, cap_uv);
	}

	if (cap_v.empty()) {
		return Variant();
	}

	PackedVector3Array pv;
	pv.resize((int64_t)cap_v.size());
	std::copy(cap_v.begin(), cap_v.end(), pv.ptrw());

	PackedVector3Array pn;
	pn.resize((int64_t)cap_n.size());
	std::copy(cap_n.begin(), cap_n.end(), pn.ptrw());

	PackedColorArray pc;
	pc.resize((int64_t)cap_c.size());
	std::copy(cap_c.begin(), cap_c.end(), pc.ptrw());

	PackedVector2Array puv;
	puv.resize((int64_t)cap_uv.size());
	std::copy(cap_uv.begin(), cap_uv.end(), puv.ptrw());

	Array dst;
	dst.resize(Mesh::ARRAY_MAX);
	dst[Mesh::ARRAY_VERTEX] = pv;
	dst[Mesh::ARRAY_NORMAL] = pn;
	dst[Mesh::ARRAY_COLOR] = pc;
	dst[Mesh::ARRAY_TEX_UV] = puv;
	return dst;
}

struct SurfaceSliceInput {
	int64_t s;
	int64_t fmt;
	Array src;
	PackedVector3Array v_arr;
	Variant uv_raw;
	PackedInt32Array picked;
};

} // namespace

Variant CreatureMeshSliceNative::leg_plan(const Array &p_surfaces, int p_limb_idx) const {
	std::vector<SurfaceSliceInput> per_surface;
	const float inf_f = std::numeric_limits<float>::infinity();
	Vector3 vmin(inf_f, inf_f, inf_f);
	Vector3 vmax(-inf_f, -inf_f, -inf_f);
	int64_t total_verts = 0;

	for (int64_t si = 0; si < p_surfaces.size(); si++) {
		if (p_surfaces[si].get_type() != Variant::ARRAY && p_surfaces[si].get_type() != Variant::DICTIONARY) {
			continue;
		}
		const Dictionary info = p_surfaces[si];
		const Array src = info["src"];
		if (src.size() <= Mesh::ARRAY_TEX_UV ||
				src[Mesh::ARRAY_VERTEX].get_type() != Variant::PACKED_VECTOR3_ARRAY ||
				src[Mesh::ARRAY_TEX_UV].get_type() != Variant::PACKED_VECTOR2_ARRAY) {
			continue;
		}
		const PackedVector3Array v_arr = src[Mesh::ARRAY_VERTEX];
		const PackedVector2Array uv_arr = src[Mesh::ARRAY_TEX_UV];
		const int64_t vn = v_arr.size();
		if (uv_arr.size() != vn) {
			continue;
		}
		const Vector3 *vp = v_arr.ptr();
		const Vector2 *uvp = uv_arr.ptr();

		PackedInt32Array idx_arr;
		bool has_idx = false;
		const int32_t *ip = nullptr;
		int64_t n_idx = vn;
		if (src.size() > Mesh::ARRAY_INDEX && src[Mesh::ARRAY_INDEX].get_type() == Variant::PACKED_INT32_ARRAY) {
			idx_arr = src[Mesh::ARRAY_INDEX];
			if (!idx_arr.is_empty()) {
				has_idx = true;
				ip = idx_arr.ptr();
				n_idx = idx_arr.size();
			}
		}

		std::vector<int32_t> picked;
		for (int64_t k = 0; k + 2 < n_idx; k += 3) {
			const int32_t i0 = has_idx ? ip[k] : (int32_t)k;
			const int32_t i1 = has_idx ? ip[k + 1] : (int32_t)(k + 1);
			const int32_t i2 = has_idx ? ip[k + 2] : (int32_t)(k + 2);
			if (i0 < 0 || i0 >= vn || i1 < 0 || i1 >= vn || i2 < 0 || i2 >= vn) {
				continue;
			}
			if ((int)std::round(uvp[i0].x) - 1 == p_limb_idx &&
					(int)std::round(uvp[i1].x) - 1 == p_limb_idx &&
					(int)std::round(uvp[i2].x) - 1 == p_limb_idx) {
				picked.push_back(i0);
				picked.push_back(i1);
				picked.push_back(i2);
				vmin = vmin.min(vp[i0]).min(vp[i1]).min(vp[i2]);
				vmax = vmax.max(vp[i0]).max(vp[i1]).max(vp[i2]);
				total_verts += 3;
			}
		}

		if (!picked.empty()) {
			PackedInt32Array p_arr;
			p_arr.resize((int64_t)picked.size());
			std::copy(picked.begin(), picked.end(), p_arr.ptrw());
			per_surface.push_back({ (int64_t)info["s"], (int64_t)info["fmt"], src, v_arr, Variant(uv_arr), p_arr });
		}
	}

	if (total_verts == 0 || per_surface.empty()) {
		return Variant();
	}

	const Vector3 centroid = (vmin + vmax) * 0.5f;
	Array pieces;
	pieces.resize((int64_t)per_surface.size());
	for (size_t i = 0; i < per_surface.size(); i++) {
		const SurfaceSliceInput &si = per_surface[i];
		pieces[(int64_t)i] = slice_one_surface(si.s, si.fmt, si.src, si.v_arr, si.uv_raw, si.picked, centroid);
	}

	Dictionary out;
	out["centroid"] = centroid;
	out["pieces"] = pieces;
	out["cap"] = Variant();
	return out;
}

Variant CreatureMeshSliceNative::part_plan(const Array &p_surfaces, int p_target_part, double p_scale, bool p_is_worm) const {
	if (p_target_part < 0 || p_target_part > 2) {
		return Variant();
	}
	const double head_cut = (p_is_worm ? WORM_HEAD_Y : SPLIT_HEAD_Z) * p_scale;
	const double abd_cut = (p_is_worm ? WORM_ABDOMEN_Y : SPLIT_ABDOMEN_Z) * p_scale;
	const double inv_weld = 500.0 / std::max(p_scale, 0.1);

	std::vector<SurfaceSliceInput> per_surface;
	const float inf_f = std::numeric_limits<float>::infinity();
	Vector3 vmin(inf_f, inf_f, inf_f);
	Vector3 vmax(-inf_f, -inf_f, -inf_f);
	int64_t total_verts = 0;

	std::unordered_map<WeldKey, int32_t, WeldKeyHash> weld_map;
	std::vector<Vector3> weld_pos;
	EdgeSet part_edges[3];

	for (int64_t si = 0; si < p_surfaces.size(); si++) {
		if (p_surfaces[si].get_type() != Variant::DICTIONARY) {
			continue;
		}
		const Dictionary info = p_surfaces[si];
		const Array src = info["src"];
		if (src.size() <= Mesh::ARRAY_TEX_UV ||
				src[Mesh::ARRAY_VERTEX].get_type() != Variant::PACKED_VECTOR3_ARRAY ||
				src[Mesh::ARRAY_TEX_UV].get_type() != Variant::PACKED_VECTOR2_ARRAY) {
			continue;
		}
		const PackedVector3Array v_arr = src[Mesh::ARRAY_VERTEX];
		const PackedVector2Array uv_arr = src[Mesh::ARRAY_TEX_UV];
		const int64_t vn = v_arr.size();
		if (uv_arr.size() != vn) {
			continue;
		}
		const Vector3 *vp = v_arr.ptr();
		const Vector2 *uvp = uv_arr.ptr();

		PackedInt32Array idx_arr;
		bool has_idx = false;
		const int32_t *ip = nullptr;
		int64_t n_idx = vn;
		if (src.size() > Mesh::ARRAY_INDEX && src[Mesh::ARRAY_INDEX].get_type() == Variant::PACKED_INT32_ARRAY) {
			idx_arr = src[Mesh::ARRAY_INDEX];
			if (!idx_arr.is_empty()) {
				has_idx = true;
				ip = idx_arr.ptr();
				n_idx = idx_arr.size();
			}
		}

		std::vector<int32_t> picked;
		for (int64_t k = 0; k + 2 < n_idx; k += 3) {
			const int32_t i0 = has_idx ? ip[k] : (int32_t)k;
			const int32_t i1 = has_idx ? ip[k + 1] : (int32_t)(k + 1);
			const int32_t i2 = has_idx ? ip[k + 2] : (int32_t)(k + 2);
			if (i0 < 0 || i0 >= vn || i1 < 0 || i1 >= vn || i2 < 0 || i2 >= vn) {
				continue;
			}
			if ((int)std::round(uvp[i0].x) != 0 ||
					(int)std::round(uvp[i1].x) != 0 ||
					(int)std::round(uvp[i2].x) != 0) {
				continue;
			}
			const Vector3 &p0 = vp[i0];
			const Vector3 &p1 = vp[i1];
			const Vector3 &p2 = vp[i2];
			int tri_part;
			if (p_is_worm) {
				const double cy = ((double)p0.y + (double)p1.y + (double)p2.y) / 3.0;
				tri_part = (cy >= head_cut) ? 0 : ((cy > abd_cut) ? 1 : 2);
			} else {
				const double cz = ((double)p0.z + (double)p1.z + (double)p2.z) / 3.0;
				tri_part = (cz <= head_cut) ? 0 : ((cz < abd_cut) ? 1 : 2);
			}
			const int32_t w0 = weld_point(p0, inv_weld, weld_map, weld_pos);
			const int32_t w1 = weld_point(p1, inv_weld, weld_map, weld_pos);
			const int32_t w2 = weld_point(p2, inv_weld, weld_map, weld_pos);
			part_edges[tri_part].add(w0, w1);
			part_edges[tri_part].add(w1, w2);
			part_edges[tri_part].add(w2, w0);
			if (tri_part == p_target_part) {
				picked.push_back(i0);
				picked.push_back(i1);
				picked.push_back(i2);
				vmin = vmin.min(p0).min(p1).min(p2);
				vmax = vmax.max(p0).max(p1).max(p2);
				total_verts += 3;
			}
		}

		if (!picked.empty()) {
			PackedInt32Array p_arr;
			p_arr.resize((int64_t)picked.size());
			std::copy(picked.begin(), picked.end(), p_arr.ptrw());
			per_surface.push_back({ (int64_t)info["s"], (int64_t)info["fmt"], src, v_arr, Variant(uv_arr), p_arr });
		}
	}

	if (total_verts == 0 || per_surface.empty()) {
		return Variant();
	}

	const Vector3 centroid = (vmin + vmax) * 0.5f;
	Array pieces;
	pieces.resize((int64_t)per_surface.size());
	for (size_t i = 0; i < per_surface.size(); i++) {
		const SurfaceSliceInput &si = per_surface[i];
		pieces[(int64_t)i] = slice_one_surface(si.s, si.fmt, si.src, si.v_arr, si.uv_raw, si.picked, centroid);
	}

	Dictionary out;
	out["centroid"] = centroid;
	out["pieces"] = pieces;
	out["cap"] = cut_cap_arrays(p_target_part, part_edges, weld_pos, centroid, p_scale, head_cut, abd_cut, p_is_worm);
	return out;
}

Array CreatureMeshSliceNative::sliced_arrays(const Array &p_per_surface, const Vector3 &p_centroid) const {
	Array out;
	out.resize(p_per_surface.size());
	for (int64_t i = 0; i < p_per_surface.size(); i++) {
		const Dictionary entry = p_per_surface[i];
		out[i] = slice_one_surface(
				(int64_t)entry["s"],
				(int64_t)entry["fmt"],
				entry["src"],
				entry["v"],
				entry["uv"],
				entry["picked"],
				p_centroid);
	}
	return out;
}

void CreatureMeshSliceNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("leg_plan", "surfaces", "limb_idx"), &CreatureMeshSliceNative::leg_plan);
	ClassDB::bind_method(D_METHOD("part_plan", "surfaces", "target_part", "scale", "is_worm"), &CreatureMeshSliceNative::part_plan);
	ClassDB::bind_method(D_METHOD("sliced_arrays", "per_surface", "centroid"), &CreatureMeshSliceNative::sliced_arrays);
}
