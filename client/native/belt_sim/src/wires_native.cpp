// SPDX-License-Identifier: GPL-3.0-or-later
#include "wires_native.h"
#include "dict_set.h"
#include "belt_native_common.h"

#include <godot_cpp/classes/mesh.hpp>
#include <godot_cpp/classes/node3d.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_vector2_array.hpp>
#include <godot_cpp/variant/string_name.hpp>
#include <godot_cpp/variant/vector2.hpp>
#include <godot_cpp/variant/vector2i.hpp>
#include <godot_cpp/variant/vector3.hpp>
#include <godot_cpp/variant/vector3i.hpp>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <unordered_map>
#include <unordered_set>
#include <vector>

using namespace godot;

namespace {

constexpr double PI_D = 3.14159265358979323846;
constexpr double TAU_D = 2.0 * PI_D;

constexpr int WIRE_SEGMENTS = 12;
constexpr double WIRE_SAG_PER_TILE = 0.045;
constexpr double WIRE_RADIUS[3] = { 0.022, 0.016, 0.016 };

constexpr int LANE_STRIDE = 16;
constexpr double LANE_DEF = 0.234;
constexpr double LANE_PILE = 0.07;
constexpr double LANE_LAYER_STEP = 0.006;
constexpr double LANE_TILE = 256.0;
constexpr double LANE_CURVE_SAME = 2.0;
constexpr int64_t VARIANT_STEP = 1LL << 20;
constexpr double PILE_TURN = 0.45;

inline int64_t pack_i2(int32_t x, int32_t y) {
	return ((int64_t)x << 32) | (uint32_t)y;
}

inline int64_t tile_pack(int32_t x, int32_t y) {
	return (((int64_t)x & 0xffffffffLL) << 32) ^ ((int64_t)y & 0xffffffffLL);
}

inline int32_t floori_d(double v) {
	return (int32_t)std::floor(v);
}

void append_tube_line(const Vector3 *pts, int n, double radius, const Color &color,
		std::vector<Vector3> &verts, std::vector<Vector3> &normals,
		std::vector<Color> &colors, std::vector<int32_t> &indices) {
	if (n <= 0) {
		return;
	}
	const int32_t start = (int32_t)verts.size();
	const Vector3 up_ref(0.0f, 1.0f, 0.0f);
	const Vector3 right_ref(1.0f, 0.0f, 0.0f);
	for (int i = 0; i < n; i++) {
		int i_next = i + 1 < n ? i + 1 : n - 1;
		int i_prev = i - 1 > 0 ? i - 1 : 0;
		Vector3 along = (pts[i_next] - pts[i_prev]).normalized();
		Vector3 side = along.cross(up_ref);
		if (side.length_squared() < 0.0001f) {
			side = right_ref;
		}
		side = side.normalized();
		Vector3 up = side.cross(along).normalized();
		for (int k = 0; k < 3; k++) {
			double angle = TAU_D * (double)k / 3.0;
			real_t ca = (real_t)std::cos(angle);
			real_t sa = (real_t)std::sin(angle);
			Vector3 out = side * ca + up * sa;
			verts.push_back(pts[i] + out * (real_t)radius);
			normals.push_back(out);
			colors.push_back(color);
		}
	}
	for (int i = 0; i < n - 1; i++) {
		for (int k = 0; k < 3; k++) {
			int32_t a = start + i * 3 + k;
			int32_t b = start + i * 3 + (k + 1) % 3;
			int32_t c = a + 3;
			int32_t d = b + 3;
			indices.push_back(a);
			indices.push_back(c);
			indices.push_back(b);
			indices.push_back(b);
			indices.push_back(c);
			indices.push_back(d);
		}
	}
}

// The box from `lo` to `hi` without its underside.
void append_box(const Vector3 &lo, const Vector3 &hi, const Color &color,
		std::vector<Vector3> &verts, std::vector<Vector3> &normals,
		std::vector<Color> &colors, std::vector<int32_t> &indices) {
	// Each side's normal and the way along it to the right as seen from outside; up is their cross product.
	const Vector3 sides[5][2] = {
		{ Vector3(0, 1, 0), Vector3(1, 0, 0) },
		{ Vector3(0, 0, 1), Vector3(1, 0, 0) },
		{ Vector3(0, 0, -1), Vector3(-1, 0, 0) },
		{ Vector3(1, 0, 0), Vector3(0, 0, -1) },
		{ Vector3(-1, 0, 0), Vector3(0, 0, 1) },
	};
	const Vector3 mid = (lo + hi) * 0.5f;
	const Vector3 half = (hi - lo) * 0.5f;
	for (const Vector3(&side)[2] : sides) {
		const int32_t start = (int32_t)verts.size();
		const Vector3 up = side[0].cross(side[1]);
		for (int k = 0; k < 4; k++) {
			const real_t u = (k == 1 || k == 2) ? 1.0f : -1.0f;
			const real_t v = k >= 2 ? 1.0f : -1.0f;
			verts.push_back(mid + (side[0] + side[1] * u + up * v) * half);
			normals.push_back(side[0]);
			colors.push_back(color);
		}
		for (int32_t k : { 0, 2, 1, 0, 3, 2 }) { // clockwise from outside
			indices.push_back(start + k);
		}
	}
}

Array pack_tube_arrays(const std::vector<Vector3> &verts, const std::vector<Vector3> &normals,
		const std::vector<Color> &colors, const std::vector<int32_t> &indices) {
	if (verts.empty()) {
		return Array();
	}
	const int64_t nv = (int64_t)verts.size();
	const int64_t ni = (int64_t)indices.size();
	PackedVector3Array pv, pn;
	PackedColorArray pc;
	PackedInt32Array pi;
	pv.resize(nv);
	pn.resize(nv);
	pc.resize(nv);
	pi.resize(ni);
	std::memcpy(pv.ptrw(), verts.data(), (size_t)nv * sizeof(Vector3));
	std::memcpy(pn.ptrw(), normals.data(), (size_t)nv * sizeof(Vector3));
	std::memcpy(pc.ptrw(), colors.data(), (size_t)nv * sizeof(Color));
	if (ni > 0) {
		std::memcpy(pi.ptrw(), indices.data(), (size_t)ni * sizeof(int32_t));
	}
	Array arrays;
	arrays.resize(Mesh::ARRAY_MAX);
	arrays[Mesh::ARRAY_VERTEX] = pv;
	arrays[Mesh::ARRAY_NORMAL] = pn;
	arrays[Mesh::ARRAY_COLOR] = pc;
	arrays[Mesh::ARRAY_INDEX] = pi;
	return arrays;
}

void read_int_list(const Variant &v, std::vector<int64_t> &out) {
	out.clear();
	switch (v.get_type()) {
		case Variant::PACKED_INT32_ARRAY: {
			PackedInt32Array a = v;
			int n = (int)a.size();
			const int32_t *p = a.ptr();
			out.resize(n);
			for (int i = 0; i < n; i++) {
				out[i] = (int64_t)p[i];
			}
			break;
		}
		case Variant::PACKED_INT64_ARRAY: {
			PackedInt64Array a = v;
			int n = (int)a.size();
			const int64_t *p = a.ptr();
			out.assign(p, p + n);
			break;
		}
		case Variant::ARRAY: {
			Array a = v;
			int n = (int)a.size();
			out.resize(n);
			for (int i = 0; i < n; i++) {
				out[i] = (int64_t)a[i];
			}
			break;
		}
		default:
			break;
	}
}

Vector2 curve_point(const Vector2 &at, int d, int way, int lane, double f, double lane_off, double blend) {
	static const double AHEADS_X[4] = { 0.0, 1.0, 0.0, -1.0 };
	static const double AHEADS_Y[4] = { -1.0, 0.0, 1.0, 0.0 };
	static const double RIGHTS_X[4] = { 1.0, 0.0, -1.0, 0.0 };
	static const double RIGHTS_Y[4] = { 0.0, 1.0, 0.0, -1.0 };

	int t = way > 0 ? ((d + 3) & 3) : ((d + 1) & 3);
	double cx = (double)at.x - AHEADS_X[t] * 0.5 + AHEADS_X[d] * 0.5;
	double cy = (double)at.y - AHEADS_Y[t] * 0.5 + AHEADS_Y[d] * 0.5;
	double lo = (lane == 1) ? lane_off : -lane_off;
	double vx = (double)at.x - AHEADS_X[t] * 0.5 + RIGHTS_X[t] * lo - cx;
	double vy = (double)at.y - AHEADS_Y[t] * 0.5 + RIGHTS_Y[t] * lo - cy;
	double a = std::atan2(vy, vx) + (double)way * f * PI_D * 0.5;
	double r = std::hypot(vx, vy);
	if (blend > 0.0 && lane_off != LANE_DEF) {
		double ldef = (lane == 1) ? LANE_DEF : -LANE_DEF;
		double rtx = (double)at.x - AHEADS_X[t] * 0.5 + RIGHTS_X[t] * ldef - cx;
		double rty = (double)at.y - AHEADS_Y[t] * 0.5 + RIGHTS_Y[t] * ldef - cy;
		double rt = std::hypot(rtx, rty);
		if (std::abs(rt - r) * LANE_TILE >= LANE_CURVE_SAME) {
			double s = std::sin(PI_D * f);
			r += std::min(blend, 1.0) * (rt - r) * (s * s);
		}
	}
	return Vector2((real_t)(cx + std::cos(a) * r), (real_t)(cy + std::sin(a) * r));
}

inline double turn_for_seed(int64_t place, int copy, double max_yaw) {
	double yaw = ((double)beltn::posmod((int64_t)beltn::hash_int(place), 2001) / 1000.0 - 1.0) * max_yaw;
	return yaw + PILE_TURN * (double)copy;
}

PackedInt64Array build_belt_tiles_vec(const std::vector<int64_t> &l) {
	std::vector<int64_t> keys;
	keys.reserve(l.size() / 5);
	for (size_t i = 0; i + 4 < l.size(); i += 5) {
		if (l[i + 3] != 0 || l[i + 4] != 0) {
			int32_t x = floori_d((double)l[i] / 256.0);
			int32_t y = floori_d((double)l[i + 1] / 256.0);
			keys.push_back(tile_pack(x, y));
		}
	}
	std::sort(keys.begin(), keys.end());
	PackedInt64Array out;
	out.resize((int64_t)keys.size());
	if (!keys.empty()) {
		std::memcpy(out.ptrw(), keys.data(), keys.size() * sizeof(int64_t));
	}
	return out;
}

PackedByteArray build_far_tile_mask(const Vector2i &chunk, const std::vector<int64_t> &l) {
	PackedByteArray mask;
	for (size_t i = 0; i + 4 < l.size(); i += 5) {
		if ((l[i + 3] == 0 && l[i + 4] == 0) ||
				(l[i] & 255) != 128 || (l[i + 1] & 255) != 128) {
			continue;
		}
		const int64_t x = floori_d((double)l[i] / 256.0) - (int64_t)chunk.x * 32;
		const int64_t y = floori_d((double)l[i + 1] / 256.0) - (int64_t)chunk.y * 32;
		if (x >= 0 && x < 32 && y >= 0 && y < 32) {
			if (mask.is_empty()) {
				mask.resize(32 * 32);
				mask.fill(0);
			}
			mask.set(y * 32 + x, 128);
		}
	}
	return mask;
}

PackedInt32Array build_far_splitters(const std::vector<int64_t> &l) {
	std::vector<int32_t> pts;
	for (size_t i = 0; i + 4 < l.size(); i += 5) {
		if (l[i + 3] == 0 && l[i + 4] == 0) {
			continue;
		}
		if ((l[i] & 255) != 128 || (l[i + 1] & 255) != 128) {
			pts.push_back((int32_t)l[i]);
			pts.push_back((int32_t)l[i + 1]);
		}
	}
	PackedInt32Array out;
	if (!pts.empty()) {
		out.resize((int64_t)pts.size());
		std::memcpy(out.ptrw(), pts.data(), pts.size() * sizeof(int32_t));
	}
	return out;
}

inline bool chunk_is_visible(const Variant &v) {
	if (v.get_type() == Variant::BOOL) {
		return (bool)v;
	}
	if (v.get_type() == Variant::OBJECT) {
		Object *obj = v;
		Node3D *n3 = Object::cast_to<Node3D>(obj);
		return n3 != nullptr && n3->is_visible();
	}
	return false;
}

Dictionary build_lanes_internal(const std::vector<int64_t> &l, const std::vector<int64_t> &counts,
		double height, const std::vector<int64_t> &piles,
		const std::unordered_map<int64_t, double> *steps_map,
		const std::unordered_map<int64_t, int> &curves_map,
		const std::unordered_map<int64_t, int> &variants_map,
		double lane_off, double curve_blend, double max_yaw) {
	std::unordered_map<int64_t, std::vector<float>> by_item;
	int row = 0;
	for (size_t i = 0; i + 4 < l.size(); i += 5) {
		int32_t fx = (int32_t)l[i];
		int32_t fy = (int32_t)l[i + 1];
		int32_t dir = (int32_t)l[i + 2];
		Vector2 at((real_t)((double)fx / 256.0), (real_t)((double)fy / 256.0));
		double a = (double)dir / 16.0 * TAU_D;
		Vector2 right((real_t)std::cos(a), (real_t)std::sin(a));
		Vector2 ahead((real_t)std::sin(a), (real_t)(-std::cos(a)));
		int turn_way = 0;
		auto cit = curves_map.find(pack_i2(fx, fy));
		if (cit != curves_map.end()) {
			turn_way = cit->second;
		}
		for (int lane = 0; lane < 2; lane++) {
			int64_t item = l[i + 3 + lane];
			if (item == 0) {
				continue;
			}
			int64_t cidx = (int64_t)row * 2 + lane;
			int n = 1;
			if (cidx < (int64_t)counts.size()) {
				n = (int)std::clamp<int64_t>(counts[cidx], 1, 4);
			}
			int high = 1;
			if (cidx < (int64_t)piles.size()) {
				high = (int)std::clamp<int64_t>(piles[cidx], 1, 4);
			}
			double step = LANE_PILE;
			if (steps_map != nullptr) {
				auto sit = steps_map->find(item);
				if (sit != steps_map->end()) {
					step = sit->second;
				}
			}
			int nv = 0;
			auto vit = variants_map.find(item);
			if (vit != variants_map.end()) {
				nv = vit->second;
			}
			Vector2 side = at + right * (real_t)(lane == 1 ? lane_off : -lane_off);
			for (int j = 0; j < n; j++) {
				double frac = ((double)j + 0.5) / (double)n;
				Vector2 p = (turn_way != 0)
						? curve_point(at, (dir >> 2) & 3, turn_way, lane, frac, lane_off, curve_blend)
						: (side + ahead * (real_t)(frac - 0.5));
				int64_t place = (int64_t)Variant(Vector3i(fx, fy, lane * 4 + j)).hash();
				int64_t key = item;
				if (nv >= 2) {
					key = item + beltn::lattice_variant(place, 0, nv) * VARIANT_STEP;
				}
				std::vector<float> &buf = by_item[key];
				size_t o = buf.size();
				buf.resize(o + (size_t)high * LANE_STRIDE, 0.0f);
				for (int h = 0; h < high; h++) {
					size_t k = o + (size_t)h * LANE_STRIDE;
					double a2 = turn_for_seed(place, h, max_yaw);
					float c = (float)std::cos(a2);
					float sn = (float)std::sin(a2);
					buf[k] = c;
					buf[k + 2] = sn;
					buf[k + 3] = (float)p.x;
					buf[k + 5] = 1.0f;
					buf[k + 7] = (float)(height + LANE_LAYER_STEP * (double)(j % 2) + step * (double)h);
					buf[k + 8] = -sn;
					buf[k + 10] = c;
					buf[k + 11] = (float)p.y;
					buf[k + 12] = (float)at.x;
					buf[k + 13] = (float)at.y;
				}
			}
		}
		row++;
	}

	Dictionary out;
	for (const auto &kv : by_item) {
		PackedFloat32Array pf;
		pf.resize((int64_t)kv.second.size());
		if (!kv.second.empty()) {
			std::memcpy(pf.ptrw(), kv.second.data(), kv.second.size() * sizeof(float));
		}
		out[kv.first] = pf;
	}
	return out;
}

std::unordered_map<int64_t, int> parse_curves_map(const Dictionary &curves) {
	std::unordered_map<int64_t, int> out;
	if (curves.is_empty()) {
		return out;
	}
	Array ks = curves.keys();
	out.reserve(ks.size());
	for (int i = 0; i < (int)ks.size(); i++) {
		Vector2i p = ks[i];
		out[pack_i2(p.x, p.y)] = (int)curves[ks[i]];
	}
	return out;
}

std::unordered_map<int64_t, double> parse_steps_map(const Dictionary &steps) {
	std::unordered_map<int64_t, double> out;
	if (steps.is_empty()) {
		return out;
	}
	Array ks = steps.keys();
	out.reserve(ks.size());
	for (int i = 0; i < (int)ks.size(); i++) {
		out[(int64_t)ks[i]] = (double)steps[ks[i]];
	}
	return out;
}

std::unordered_map<int64_t, int> parse_variants_map(const Dictionary &variants) {
	std::unordered_map<int64_t, int> out;
	if (variants.is_empty()) {
		return out;
	}
	Array ks = variants.keys();
	out.reserve(ks.size());
	for (int i = 0; i < (int)ks.size(); i++) {
		out[(int64_t)ks[i]] = (int)variants[ks[i]];
	}
	return out;
}

Array compose_one(const Variant &raw_var, const Dictionary &loc) {
	std::vector<int64_t> l, counts, piles;
	if (raw_var.get_type() == Variant::ARRAY) {
		Array raw = raw_var;
		if (raw.size() >= 3) {
			read_int_list(raw[0], l);
			read_int_list(raw[1], counts);
			read_int_list(raw[2], piles);
		}
	}

	if (loc.is_empty()) {
		PackedInt32Array pl, pc, ph;
		pl.resize((int64_t)l.size());
		pc.resize((int64_t)counts.size());
		ph.resize((int64_t)piles.size());
		int32_t *plw = pl.ptrw();
		int32_t *pcw = pc.ptrw();
		int32_t *phw = ph.ptrw();
		for (size_t i = 0; i < l.size(); i++) plw[i] = (int32_t)l[i];
		for (size_t i = 0; i < counts.size(); i++) pcw[i] = (int32_t)counts[i];
		for (size_t i = 0; i < piles.size(); i++) phw[i] = (int32_t)piles[i];
		Array res;
		res.resize(3);
		res[0] = pl;
		res[1] = pc;
		res[2] = ph;
		return res;
	}

	std::unordered_set<int64_t> loc_keys;
	Array loc_k = loc.keys();
	loc_keys.reserve(loc_k.size());
	for (int i = 0; i < (int)loc_k.size(); i++) {
		Vector2i p = loc_k[i];
		loc_keys.insert(pack_i2(p.x, p.y));
	}

	std::vector<int32_t> nl, nc, nh;
	nl.reserve(l.size() + loc.size() * 5);
	nc.reserve(counts.size() + loc.size() * 2);
	nh.reserve(piles.size() + loc.size() * 2);
	bool stacked = false;
	bool has_h = (piles.size() == counts.size() && !piles.empty());
	for (size_t i = 0; i + 4 < l.size(); i += 5) {
		if (loc_keys.find(pack_i2((int32_t)l[i], (int32_t)l[i + 1])) != loc_keys.end()) {
			continue;
		}
		size_t j = (i / 5) * 2;
		for (int k = 0; k < 5; k++) {
			nl.push_back((int32_t)l[i + k]);
		}
		nc.push_back(j < counts.size() ? (int32_t)counts[j] : 1);
		nc.push_back(j + 1 < counts.size() ? (int32_t)counts[j + 1] : 1);
		// (check the length before reading: the lists can be shorter than the belts)
		int32_t h0 = has_h && j < piles.size() ? (int32_t)piles[j] : 1;
		int32_t h1 = has_h && j + 1 < piles.size() ? (int32_t)piles[j + 1] : 1;
		nh.push_back(h0);
		nh.push_back(h1);
		if (has_h && (h0 > 1 || h1 > 1)) {
			stacked = true;
		}
	}

	Array loc_vals = loc.values();
	for (int i = 0; i < (int)loc_vals.size(); i++) {
		Array e = loc_vals[i];
		if ((int64_t)e[3] == 0 && (int64_t)e[4] == 0) {
			continue;
		}
		for (int k = 0; k < 5; k++) {
			nl.push_back((int32_t)(int64_t)e[k]);
		}
		nc.push_back((int32_t)(int64_t)e[5]);
		nc.push_back((int32_t)(int64_t)e[6]);
		int32_t h0 = (int32_t)(int64_t)e[7];
		int32_t h1 = (int32_t)(int64_t)e[8];
		nh.push_back(h0);
		nh.push_back(h1);
		if (h0 > 1 || h1 > 1) {
			stacked = true;
		}
	}

	PackedInt32Array pl, pc, ph;
	pl.resize((int64_t)nl.size());
	pc.resize((int64_t)nc.size());
	if (!nl.empty()) std::memcpy(pl.ptrw(), nl.data(), nl.size() * sizeof(int32_t));
	if (!nc.empty()) std::memcpy(pc.ptrw(), nc.data(), nc.size() * sizeof(int32_t));
	if (stacked) {
		ph.resize((int64_t)nh.size());
		if (!nh.empty()) std::memcpy(ph.ptrw(), nh.data(), nh.size() * sizeof(int32_t));
	}
	Array res;
	res.resize(3);
	res[0] = pl;
	res[1] = pc;
	res[2] = ph;
	return res;
}

struct SlotKey {
	int32_t x;
	int32_t y;
	int slot;
	bool operator==(const SlotKey &o) const {
		return x == o.x && y == o.y && slot == o.slot;
	}
};

struct SlotKeyHash {
	size_t operator()(const SlotKey &k) const {
		uint64_t h = (uint64_t)(uint32_t)k.x * 14695981039346656037ULL;
		h = (h ^ (uint64_t)(uint32_t)k.y) * 1099511628211ULL;
		h = (h ^ (uint64_t)(uint32_t)k.slot) * 1099511628211ULL;
		return (size_t)h;
	}
};

struct RawChunkIndex {
	bool loaded = false;
	std::vector<int64_t> l;
	std::vector<int64_t> cs;
	std::vector<int64_t> hs;
	bool has_h = false;
	std::unordered_map<int64_t, size_t> pos_to_i;
};

} // namespace

void WiresNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("build_wires", "starts", "ends", "kinds"), &WiresNative::build_wires);
	ClassDB::bind_method(D_METHOD("build_connectors", "points"), &WiresNative::build_connectors);
	ClassDB::bind_method(D_METHOD("build_line", "points", "radius", "color"), &WiresNative::build_line);
	ClassDB::bind_method(D_METHOD("belt_tiles", "l"), &WiresNative::belt_tiles);
	ClassDB::bind_method(D_METHOD("far_tile_mask", "chunk", "l"), &WiresNative::far_tile_mask);
	ClassDB::bind_method(D_METHOD("far_splitters", "l"), &WiresNative::far_splitters);
	ClassDB::bind_method(D_METHOD("build_lanes", "l", "counts", "height", "piles", "steps", "curves", "variants", "lane_off", "curve_blend", "max_yaw"), &WiresNative::build_lanes);
	ClassDB::bind_method(D_METHOD("build_batch", "msgs", "height", "steps", "curves", "variants", "lane_off", "curve_blend", "max_yaw", "far_variants", "proxy_lod2"), &WiresNative::build_batch);
	ClassDB::bind_method(D_METHOD("compose_far_mask", "tile_masks", "splitters", "chunk_nodes", "held", "sq", "far_reach"), &WiresNative::compose_far_mask);
	ClassDB::bind_method(D_METHOD("compose_chunk", "raw", "loc"), &WiresNative::compose_chunk);
	ClassDB::bind_method(D_METHOD("take_snapshots", "snap", "world_chunks", "raw", "local", "ask", "snap_fast"), &WiresNative::take_snapshots);
}

Array WiresNative::build_wires(const PackedVector3Array &starts, const PackedVector3Array &ends, const PackedInt32Array &kinds) const {
	int n = (int)std::min(starts.size(), std::min(ends.size(), kinds.size()));
	if (n <= 0) {
		return Array();
	}
	const Color colors[3] = {
		Color(0.72f, 0.4f, 0.12f),
		Color(0.78f, 0.1f, 0.06f),
		Color(0.12f, 0.62f, 0.12f)
	};
	const Vector3 *sp = starts.ptr();
	const Vector3 *ep = ends.ptr();
	const int32_t *kp = kinds.ptr();

	std::vector<Vector3> verts, normals;
	std::vector<Color> cols;
	std::vector<int32_t> indices;
	verts.reserve((size_t)n * (WIRE_SEGMENTS + 1) * 3);
	normals.reserve((size_t)n * (WIRE_SEGMENTS + 1) * 3);
	cols.reserve((size_t)n * (WIRE_SEGMENTS + 1) * 3);
	indices.reserve((size_t)n * WIRE_SEGMENTS * 18);

	Vector3 pts[WIRE_SEGMENTS + 1];
	for (int i = 0; i < n; i++) {
		int k = kp[i];
		if (k < 0 || k > 2) {
			k = 0;
		}
		const Vector3 &a = sp[i];
		const Vector3 &b = ep[i];
		double sag = (double)a.distance_to(b) * WIRE_SAG_PER_TILE;
		for (int s = 0; s <= WIRE_SEGMENTS; s++) {
			double t = (double)s / (double)WIRE_SEGMENTS;
			Vector3 p = a.lerp(b, (real_t)t);
			p.y -= (real_t)(sag * 4.0 * t * (1.0 - t));
			pts[s] = p;
		}
		append_tube_line(pts, WIRE_SEGMENTS + 1, WIRE_RADIUS[k], colors[k], verts, normals, cols, indices);
	}
	return pack_tube_arrays(verts, normals, cols, indices);
}

Array WiresNative::build_connectors(const PackedVector3Array &points) const {
	const Color foot(0.1f, 0.1f, 0.11f);
	const Color body(0.78f, 0.52f, 0.08f);
	std::vector<Vector3> verts, normals;
	std::vector<Color> cols;
	std::vector<int32_t> indices;
	const size_t n = (size_t)points.size();
	verts.reserve(n * 40);
	normals.reserve(n * 40);
	cols.reserve(n * 40);
	indices.reserve(n * 60);
	const Vector3 *pp = points.ptr();
	for (size_t i = 0; i < n; i++) {
		append_box(pp[i] + Vector3(-0.14f, -0.02f, -0.11f), pp[i] + Vector3(0.14f, 0.03f, 0.11f), foot, verts, normals, cols, indices);
		append_box(pp[i] + Vector3(-0.11f, 0.03f, -0.08f), pp[i] + Vector3(0.11f, 0.12f, 0.08f), body, verts, normals, cols, indices);
	}
	return pack_tube_arrays(verts, normals, cols, indices);
}

Array WiresNative::build_line(const PackedVector3Array &points, double radius, const Color &color) const {
	if (points.is_empty()) {
		return Array();
	}
	std::vector<Vector3> verts, normals;
	std::vector<Color> cols;
	std::vector<int32_t> indices;
	append_tube_line(points.ptr(), (int)points.size(), radius, color, verts, normals, cols, indices);
	return pack_tube_arrays(verts, normals, cols, indices);
}

PackedInt64Array WiresNative::belt_tiles(const Variant &l_var) const {
	std::vector<int64_t> l;
	read_int_list(l_var, l);
	return build_belt_tiles_vec(l);
}

PackedByteArray WiresNative::far_tile_mask(const Vector2i &chunk, const Variant &l_var) const {
	std::vector<int64_t> l;
	read_int_list(l_var, l);
	return build_far_tile_mask(chunk, l);
}

PackedInt32Array WiresNative::far_splitters(const Variant &l_var) const {
	std::vector<int64_t> l;
	read_int_list(l_var, l);
	return build_far_splitters(l);
}

Dictionary WiresNative::build_lanes(const Variant &l_var, const Variant &counts_var, double height,
		const Variant &piles_var, const Variant &steps_var, const Dictionary &curves,
		const Dictionary &variants, double lane_off, double curve_blend, double max_yaw) const {
	std::vector<int64_t> l, counts, piles;
	read_int_list(l_var, l);
	read_int_list(counts_var, counts);
	read_int_list(piles_var, piles);
	bool has_steps = (steps_var.get_type() == Variant::DICTIONARY);
	std::unordered_map<int64_t, double> steps_map;
	if (has_steps) {
		steps_map = parse_steps_map(steps_var);
	}
	std::unordered_map<int64_t, int> curves_map = parse_curves_map(curves);
	std::unordered_map<int64_t, int> variants_map = parse_variants_map(variants);
	return build_lanes_internal(l, counts, height, piles,
			has_steps ? &steps_map : nullptr, curves_map, variants_map,
			lane_off, curve_blend, max_yaw);
}

Array WiresNative::build_batch(const Array &msgs, double height, const Variant &steps_var,
		const Dictionary &curves, const Dictionary &variants, double lane_off,
		double curve_blend, double max_yaw, bool far_variants, bool proxy_lod2) const {
	bool has_steps = (steps_var.get_type() == Variant::DICTIONARY);
	std::unordered_map<int64_t, double> steps_map;
	if (has_steps) {
		steps_map = parse_steps_map(steps_var);
	}
	std::unordered_map<int64_t, int> curves_map = parse_curves_map(curves);
	std::unordered_map<int64_t, int> variants_map;
	if (far_variants) {
		variants_map = parse_variants_map(variants);
	}
	static const std::unordered_map<int64_t, int> empty_variants;

	Array results;
	results.resize(msgs.size());
	std::vector<int64_t> l, counts, piles;
	for (int mi = 0; mi < (int)msgs.size(); mi++) {
		Array m = msgs[mi];
		bool use_3d = m.size() > 4 ? (bool)m[4] : true;
		bool use_steps = use_3d || proxy_lod2;
		read_int_list(m[1], l);
		read_int_list(m[2], counts);
		read_int_list(m[3], piles);
		Dictionary built = build_lanes_internal(l, counts, height, piles,
				(use_steps && has_steps) ? &steps_map : nullptr,
				curves_map,
				(use_3d && far_variants) ? variants_map : empty_variants,
				lane_off, curve_blend, max_yaw);
		Array entry;
		entry.resize(7);
		entry[0] = m[0];
		entry[1] = built;
		entry[2] = use_steps ? steps_var : Variant();
		entry[3] = use_3d;
		entry[4] = build_belt_tiles_vec(l);
		entry[5] = build_far_tile_mask(Vector2i(m[0]), l);
		entry[6] = build_far_splitters(l);
		results[mi] = entry;
	}
	return results;
}

PackedByteArray WiresNative::compose_far_mask(const Dictionary &tile_masks, const Dictionary &splitters,
		const Dictionary &chunk_nodes, const Dictionary &held, const Vector3 &sq, double far_reach) const {
	const int32_t mask_size = (sq.z > 224.0f) ? 1024 : 512;
	const int32_t half = mask_size / 2;
	const double sq_x = (double)(float)sq.x;
	const double sq_y = (double)(float)sq.y;
	const double sq_z = (double)(float)sq.z;
	const int32_t cx_centre = (int32_t)std::floor(sq_x / 32.0);
	const int32_t cy_centre = (int32_t)std::floor(sq_y / 32.0);

	PackedByteArray buf;
	buf.resize((int64_t)mask_size * (int64_t)mask_size);
	uint8_t *dst = buf.ptrw();
	std::memset(dst, 0, (size_t)mask_size * (size_t)mask_size);

	Array mask_keys = tile_masks.keys();
	for (int i = 0; i < (int)mask_keys.size(); i++) {
		Variant ck = mask_keys[i];
		if (ck.get_type() != Variant::VECTOR2I || held.has(ck)) {
			continue;
		}
		if (!chunk_is_visible(chunk_nodes.get(ck, Variant()))) {
			continue;
		}
		Variant mv = tile_masks[ck];
		if (mv.get_type() != Variant::PACKED_BYTE_ARRAY) {
			continue;
		}
		PackedByteArray cm = mv;
		if (cm.size() != 1024) {
			continue;
		}
		Vector2i c = ck;
		const int32_t dx = (c.x - cx_centre) * 32 + half;
		const int32_t dy = (c.y - cy_centre) * 32 + half;
		const int32_t x0 = std::max<int32_t>(0, dx);
		const int32_t x1 = std::min<int32_t>(mask_size, dx + 32);
		const int32_t y0 = std::max<int32_t>(0, dy);
		const int32_t y1 = std::min<int32_t>(mask_size, dy + 32);
		if (x0 >= x1 || y0 >= y1) {
			continue;
		}
		const uint8_t *src = cm.ptr();
		const int32_t copy_w = x1 - x0;
		const int32_t src_x0 = x0 - dx;
		for (int32_t y = y0; y < y1; y++) {
			std::memcpy(dst + (size_t)y * (size_t)mask_size + x0,
					src + (size_t)(y - dy) * 32 + src_x0,
					(size_t)copy_w);
		}
	}

	const int32_t ox = cx_centre * 32 - half;
	const int32_t oy = cy_centre * 32 - half;
	const bool check_far = (sq.z >= 0.0f) && (far_reach > sq_z);
	Array sp_keys = splitters.keys();
	for (int i = 0; i < (int)sp_keys.size(); i++) {
		Variant ck = sp_keys[i];
		if (ck.get_type() != Variant::VECTOR2I || held.has(ck)) {
			continue;
		}
		if (!chunk_is_visible(chunk_nodes.get(ck, Variant()))) {
			continue;
		}
		Variant sv = splitters[ck];
		if (sv.get_type() != Variant::PACKED_INT32_ARRAY) {
			continue;
		}
		PackedInt32Array sp = sv;
		const int n = (int)sp.size();
		const int32_t *spp = sp.ptr();
		for (int j = 0; j + 1 < n; j += 2) {
			const int32_t fx = spp[j];
			const int32_t fy = spp[j + 1];
			const double bx = (double)fx / 256.0;
			const double by = (double)fy / 256.0;
			const double adx = std::abs(bx - sq_x);
			const double ady = std::abs(by - sq_y);
			const bool far_owns = check_far && (std::max(adx, ady) >= sq_z) && (std::hypot(adx, ady) <= far_reach);
			const uint8_t val = far_owns ? 255 : 0;
			const int32_t tx0 = ((fx & 255) == 128) ? floori_d((double)fx / 256.0) : floori_d((double)(fx - 128) / 256.0);
			const int32_t tx1 = ((fx & 255) == 128) ? tx0 : floori_d((double)(fx + 128) / 256.0);
			const int32_t ty0 = ((fy & 255) == 128) ? floori_d((double)fy / 256.0) : floori_d((double)(fy - 128) / 256.0);
			const int32_t ty1 = ((fy & 255) == 128) ? ty0 : floori_d((double)(fy + 128) / 256.0);
			for (int32_t ty = ty0; ty <= ty1; ty++) {
				const int32_t py = ty - oy;
				if (py < 0 || py >= mask_size) {
					continue;
				}
				for (int32_t tx = tx0; tx <= tx1; tx++) {
					const int32_t px = tx - ox;
					if (px >= 0 && px < mask_size) {
						dst[(size_t)py * (size_t)mask_size + px] = val;
					}
				}
			}
		}
	}
	return buf;
}

Array WiresNative::compose_chunk(const Variant &raw_var, const Dictionary &loc) const {
	return compose_one(raw_var, loc);
}

Dictionary WiresNative::take_snapshots(const PackedInt64Array &snap, const Dictionary &world_chunks,
		const Dictionary &raw, const Dictionary &local, const Dictionary &ask, bool snap_fast) const {
	static const StringName s_entities("entities");
	static const StringName s_chunk("chunk");
	static const StringName s_fixed("fixed");
	static const StringName s_dir("dir");

	Dictionary local_mut = local;
	Dictionary ask_mut = ask;
	const int n = (int)snap.size();
	const int64_t *sp = snap.ptr();

	std::unordered_map<int64_t, std::vector<Dictionary>> near_of;
	std::unordered_map<int64_t, RawChunkIndex> raw_idx_map;
	std::unordered_map<int64_t, Dictionary> loc_cache;
	std::unordered_map<int64_t, Vector2i> touched_vec;
	std::unordered_set<SlotKey, SlotKeyHash> set_now;

	auto get_near = [&](const Vector2i &c) -> const std::vector<Dictionary> & {
		int64_t ck = pack_i2(c.x, c.y);
		auto it = near_of.find(ck);
		if (it != near_of.end()) {
			return it->second;
		}
		std::vector<Dictionary> &vec = near_of[ck];
		static const int offs[3] = { 0, -1, 1 };
		for (int dy : offs) {
			for (int dx : offs) {
				Variant cv_v = world_chunks.get(Vector2i(c.x + dx, c.y + dy), Variant());
				if (cv_v.get_type() == Variant::OBJECT) {
					Object *cv = cv_v;
					if (cv != nullptr) {
						Variant ents_v = cv->get(s_entities);
						if (ents_v.get_type() == Variant::DICTIONARY) {
							vec.push_back(ents_v);
						}
					}
				}
			}
		}
		return vec;
	};

	auto find_rec_slow = [&](const Vector2i &c, int64_t unit) -> Object * {
		static const int offs[3] = { 0, -1, 1 };
		for (int dy : offs) {
			for (int dx : offs) {
				Variant cv_v = world_chunks.get(Vector2i(c.x + dx, c.y + dy), Variant());
				if (cv_v.get_type() == Variant::OBJECT) {
					Object *cv = cv_v;
					if (cv != nullptr) {
						Variant ents_v = cv->get(s_entities);
						if (ents_v.get_type() == Variant::DICTIONARY) {
							Dictionary ents = ents_v;
							Variant r_v = ents.get(unit, Variant());
							if (r_v.get_type() == Variant::OBJECT) {
								Object *rec = r_v;
								if (rec != nullptr) {
									return rec;
								}
							}
						}
					}
				}
			}
		}
		return nullptr;
	};

	auto get_raw_index = [&](const Vector2i &cc) -> const RawChunkIndex & {
		int64_t ck = pack_i2(cc.x, cc.y);
		auto it = raw_idx_map.find(ck);
		if (it != raw_idx_map.end()) {
			return it->second;
		}
		RawChunkIndex &ri = raw_idx_map[ck];
		ri.loaded = true;
		Variant rv = raw.get(cc, Variant());
		if (rv.get_type() == Variant::ARRAY) {
			Array ra = rv;
			if (ra.size() >= 3) {
				read_int_list(ra[0], ri.l);
				read_int_list(ra[1], ri.cs);
				read_int_list(ra[2], ri.hs);
				ri.has_h = (ri.hs.size() == ri.cs.size() && !ri.hs.empty());
				ri.pos_to_i.reserve(ri.l.size() / 5);
				for (size_t i = 0; i + 4 < ri.l.size(); i += 5) {
					ri.pos_to_i[pack_i2((int32_t)ri.l[i], (int32_t)ri.l[i + 1])] = i;
				}
			}
		}
		return ri;
	};

	for (int i = 0; i < n - 6; i += 7) {
		int64_t key = sp[i];
		int64_t kind = sp[i + 1];
		int32_t cx = floori_d((double)sp[i + 2] / 8192.0);
		int32_t cy = floori_d((double)sp[i + 3] / 8192.0);
		Vector2i c(cx, cy);
		int64_t item = sp[i + 4];
		if (key <= 0) {
			continue;
		}
		int64_t unit = (key - 1) >> 3;
		int64_t line = key - (unit << 3);
		int slot = -1;
		if (kind == 6) {
			slot = (line == 5 || line == 7 || line == 3) ? 0 : ((line == 6 || line == 8 || line == 4) ? 1 : -1);
		} else if (line == 1 || line == 2) {
			slot = (int)line - 1;
		}
		if (slot < 0) {
			continue;
		}
		Object *rec = nullptr;
		if (snap_fast) {
			if (item < 0) {
				if (world_chunks.has(c)) {
					ask_mut[c] = true;
				}
				continue;
			}
			const std::vector<Dictionary> &near = get_near(c);
			for (const Dictionary &ents : near) {
				Variant r_v = ents.get(unit, Variant());
				if (r_v.get_type() == Variant::OBJECT) {
					rec = r_v;
					if (rec != nullptr) {
						break;
					}
				}
			}
		} else {
			rec = find_rec_slow(c, unit);
		}
		if (item < 0 || rec == nullptr) {
			if (world_chunks.has(c)) {
				ask_mut[c] = true;
			}
			continue;
		}

		Vector2i cc = rec->get(s_chunk);
		Vector2i fixed = rec->get(s_fixed);
		int64_t dir = (int64_t)rec->get(s_dir);
		int64_t cck = pack_i2(cc.x, cc.y);
		Dictionary loc;
		auto lcit = loc_cache.find(cck);
		if (lcit != loc_cache.end()) {
			loc = lcit->second;
		} else {
			Variant lv = local_mut.get(cc, Variant());
			if (lv.get_type() == Variant::DICTIONARY) {
				set_dict(loc, lv);
			} else {
				local_mut[cc] = loc;
			}
			loc_cache[cck] = loc;
		}

		Array e;
		Variant ev = loc.get(fixed, Variant());
		if (ev.get_type() == Variant::ARRAY) {
			e = ev;
		}
		if (e.is_empty()) {
			const RawChunkIndex &ri = get_raw_index(cc);
			auto pit = ri.pos_to_i.find(pack_i2(fixed.x, fixed.y));
			e.resize(10);
			if (pit != ri.pos_to_i.end()) {
				size_t idx = pit->second;
				size_t j = (idx / 5) * 2;
				e[0] = fixed.x;
				e[1] = fixed.y;
				e[2] = ri.l[idx + 2];
				e[3] = ri.l[idx + 3];
				e[4] = ri.l[idx + 4];
				e[5] = j < ri.cs.size() ? ri.cs[j] : 1;
				e[6] = j + 1 < ri.cs.size() ? ri.cs[j + 1] : 1;
				e[7] = ri.has_h && j < ri.hs.size() ? ri.hs[j] : 1;
				e[8] = ri.has_h && j + 1 < ri.hs.size() ? ri.hs[j + 1] : 1;
				e[9] = unit;
			} else {
				e[0] = fixed.x;
				e[1] = fixed.y;
				e[2] = dir;
				e[3] = 0;
				e[4] = 0;
				e[5] = 0;
				e[6] = 0;
				e[7] = 1;
				e[8] = 1;
				e[9] = unit;
			}
			loc[fixed] = e;
		}

		SlotKey sk{ fixed.x, fixed.y, slot };
		if (item == 0 && set_now.find(sk) != set_now.end()) {
			continue;
		}
		if (item != 0) {
			set_now.insert(sk);
		}
		e[2] = dir;
		e[3 + slot] = item;
		e[5 + slot] = (item != 0) ? sp[i + 5] : 0;
		e[7 + slot] = (item != 0) ? sp[i + 6] : 1;
		touched_vec[cck] = cc;
	}

	Dictionary composed;
	for (const auto &kv : touched_vec) {
		const Vector2i &cc = kv.second;
		Variant rv = raw.get(cc, Variant());
		Dictionary loc = loc_cache[kv.first];
		if (loc.is_empty()) {
			local_mut.erase(cc);
		}
		composed[cc] = compose_one(rv, loc);
	}
	return composed;
}
