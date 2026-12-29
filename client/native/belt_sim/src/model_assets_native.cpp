// SPDX-License-Identifier: GPL-3.0-or-later
#include "model_assets_native.h"

#include "model_check_native.h"

#include <godot_cpp/classes/json.hpp>
#include <godot_cpp/classes/mesh.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/basis.hpp>
#include <godot_cpp/variant/color.hpp>
#include <godot_cpp/variant/packed_color_array.hpp>
#include <godot_cpp/variant/packed_float64_array.hpp>
#include <godot_cpp/variant/packed_int64_array.hpp>
#include <godot_cpp/variant/packed_string_array.hpp>
#include <godot_cpp/variant/packed_vector2_array.hpp>
#include <godot_cpp/variant/packed_vector3_array.hpp>
#include <godot_cpp/variant/quaternion.hpp>
#include <godot_cpp/variant/vector3.hpp>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <limits>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <vector>

using namespace godot;

namespace {

constexpr double PI_D = 3.14159265358979323846;
constexpr double SKIN_FPS = 30.0;
constexpr double SKIN_MAX_FPS = 60.0;
constexpr int SKIN_MAX_FRAMES = 4096;
constexpr int SKIN_OLD_MAX_FRAMES = 512;
constexpr double SKIN_SNAP = 0.866;
constexpr double SKIN_STILL = 0.0005;
constexpr int64_t SKIN_MAX_BYTES = 268435456; // of the bones' picture: 1365 bones at the most frames
constexpr float LOD_MAX_CELLS = 64.0f; // of a belt piece's grid, along each side: 16 tiles

constexpr float CAP_MAX_SIZE = 0.25f;
constexpr int CAP_MAX_CORNERS = 12;
constexpr float CAP_FLAT = 0.004f;
constexpr float CAP_UPRIGHT = 0.1f;
constexpr float CAP_ACROSS = 0.9f;
constexpr float CAP_WELD = 0.0001f;

constexpr float RET_UP = 0.5f;
constexpr float RET_GAP = 0.1f;
constexpr float RET_FLOOR = 0.006f;
constexpr float RET_SHADE = 0.7f;

inline int clamp_i(int v, int lo, int hi) {
	return v < lo ? lo : (v > hi ? hi : v);
}

inline float clamp_f(float v, float lo, float hi) {
	return v < lo ? lo : (v > hi ? hi : v);
}

inline double clamp_d(double v, double lo, double hi) {
	return v < lo ? lo : (v > hi ? hi : v);
}

inline uint32_t read_u32_le(const uint8_t *p) {
	return static_cast<uint32_t>(p[0]) | (static_cast<uint32_t>(p[1]) << 8) |
			(static_cast<uint32_t>(p[2]) << 16) | (static_cast<uint32_t>(p[3]) << 24);
}

template <typename ArrT>
Variant remap_packed_impl(const ArrT &src, const int32_t *picks, int pick_count, int src_vert_count) {
	if (src_vert_count <= 0) {
		return src;
	}
	const int64_t sz = src.size();
	const int64_t stride = sz / src_vert_count;
	if (stride <= 0 || sz < static_cast<int64_t>(src_vert_count) * stride) {
		return src;
	}
	ArrT dst;
	dst.resize(static_cast<int64_t>(pick_count) * stride);
	const auto *sp = src.ptr();
	auto *dp = dst.ptrw();
	for (int k = 0; k < pick_count; k++) {
		const int32_t pick = picks[k];
		if (pick < 0 || pick >= src_vert_count) {
			continue;
		}
		for (int64_t e = 0; e < stride; e++) {
			dp[static_cast<int64_t>(k) * stride + e] = sp[static_cast<int64_t>(pick) * stride + e];
		}
	}
	return dst;
}

Variant remap_vertex_attribute(const Variant &p_src, const int32_t *p_picks, int p_pick_count, int p_src_vert_count) {
	switch (p_src.get_type()) {
		case Variant::PACKED_VECTOR3_ARRAY:
			return remap_packed_impl<PackedVector3Array>(p_src, p_picks, p_pick_count, p_src_vert_count);
		case Variant::PACKED_VECTOR2_ARRAY:
			return remap_packed_impl<PackedVector2Array>(p_src, p_picks, p_pick_count, p_src_vert_count);
		case Variant::PACKED_COLOR_ARRAY:
			return remap_packed_impl<PackedColorArray>(p_src, p_picks, p_pick_count, p_src_vert_count);
		case Variant::PACKED_FLOAT32_ARRAY:
			return remap_packed_impl<PackedFloat32Array>(p_src, p_picks, p_pick_count, p_src_vert_count);
		case Variant::PACKED_BYTE_ARRAY:
			return remap_packed_impl<PackedByteArray>(p_src, p_picks, p_pick_count, p_src_vert_count);
		case Variant::PACKED_INT32_ARRAY:
			return remap_packed_impl<PackedInt32Array>(p_src, p_picks, p_pick_count, p_src_vert_count);
		case Variant::PACKED_FLOAT64_ARRAY:
			return remap_packed_impl<PackedFloat64Array>(p_src, p_picks, p_pick_count, p_src_vert_count);
		case Variant::PACKED_INT64_ARRAY:
			return remap_packed_impl<PackedInt64Array>(p_src, p_picks, p_pick_count, p_src_vert_count);
		default:
			return p_src;
	}
}

template <typename ArrT>
Variant append_packed_impl(const ArrT &a, const ArrT &b) {
	ArrT out = a;
	out.append_array(b);
	return out;
}

Variant append_vertex_attribute(const Variant &p_a, const Variant &p_b) {
	if (p_a.get_type() != p_b.get_type()) {
		return p_a;
	}
	switch (p_a.get_type()) {
		case Variant::PACKED_VECTOR3_ARRAY:
			return append_packed_impl<PackedVector3Array>(p_a, p_b);
		case Variant::PACKED_VECTOR2_ARRAY:
			return append_packed_impl<PackedVector2Array>(p_a, p_b);
		case Variant::PACKED_COLOR_ARRAY:
			return append_packed_impl<PackedColorArray>(p_a, p_b);
		case Variant::PACKED_FLOAT32_ARRAY:
			return append_packed_impl<PackedFloat32Array>(p_a, p_b);
		case Variant::PACKED_BYTE_ARRAY:
			return append_packed_impl<PackedByteArray>(p_a, p_b);
		case Variant::PACKED_INT32_ARRAY:
			return append_packed_impl<PackedInt32Array>(p_a, p_b);
		case Variant::PACKED_FLOAT64_ARRAY:
			return append_packed_impl<PackedFloat64Array>(p_a, p_b);
		case Variant::PACKED_INT64_ARRAY:
			return append_packed_impl<PackedInt64Array>(p_a, p_b);
		default:
			return p_a;
	}
}

bool extract_custom2_rows(const Array &p_arrays, int p_vert_count, std::vector<float> &r_rows) {
	r_rows.clear();
	if (p_arrays.size() <= Mesh::ARRAY_CUSTOM2 || p_vert_count <= 0) {
		return false;
	}
	const Variant &c2 = p_arrays[Mesh::ARRAY_CUSTOM2];
	if (c2.get_type() == Variant::NIL) {
		return false;
	}
	if (c2.get_type() == Variant::PACKED_FLOAT32_ARRAY) {
		const PackedFloat32Array arr = c2;
		const int stride = static_cast<int>(arr.size()) / p_vert_count;
		if (stride < 1) {
			return false;
		}
		r_rows.resize(static_cast<size_t>(p_vert_count));
		const float *p = arr.ptr();
		for (int k = 0; k < p_vert_count; k++) {
			r_rows[static_cast<size_t>(k)] = p[k * stride];
		}
		return true;
	}
	if (c2.get_type() == Variant::PACKED_BYTE_ARRAY) {
		const PackedByteArray arr = c2;
		const int stride = static_cast<int>(arr.size()) / p_vert_count;
		if (stride < 1) {
			return false;
		}
		r_rows.resize(static_cast<size_t>(p_vert_count));
		const uint8_t *p = arr.ptr();
		for (int k = 0; k < p_vert_count; k++) {
			r_rows[static_cast<size_t>(k)] = static_cast<float>(p[k * stride]);
		}
		return true;
	}
	return false;
}

// --- Skin helpers ---

struct SkinTrack {
	std::vector<float> times;
	std::vector<float> values;
	int interp = 0; // 0 = LINEAR, 1 = STEP, 2 = CUBICSPLINE
	double length = 0.0;
	bool valid = false;
};

struct SkinNodeTracks {
	SkinTrack translation;
	SkinTrack rotation;
	SkinTrack scale;
};

int parse_interp(const String &s) {
	if (s == "STEP") {
		return 1;
	}
	if (s == "CUBICSPLINE") {
		return 2;
	}
	return 0;
}

std::vector<float> read_gltf_floats(const Array &p_accessors, const Array &p_views, const PackedByteArray &p_bin,
		int p_index) {
	std::vector<float> out;
	if (p_index < 0 || p_index >= p_accessors.size()) {
		return out;
	}
	const Variant acc_v = p_accessors[p_index];
	if (acc_v.get_type() != Variant::DICTIONARY) {
		return out;
	}
	const Dictionary acc = acc_v;
	if (static_cast<int>(acc.get("componentType", 5126)) != 5126 || !acc.has("bufferView")) {
		return out;
	}
	const int bv_idx = static_cast<int>(acc["bufferView"]);
	if (bv_idx < 0 || bv_idx >= p_views.size()) {
		return out;
	}
	const Variant bv_v = p_views[bv_idx];
	if (bv_v.get_type() != Variant::DICTIONARY) {
		return out;
	}
	const Dictionary view = bv_v;
	const String type_str = acc.get("type", "SCALAR");
	int width = 1;
	if (type_str == "VEC2") {
		width = 2;
	} else if (type_str == "VEC3") {
		width = 3;
	} else if (type_str == "VEC4") {
		width = 4;
	} else if (type_str == "MAT4") {
		width = 16;
	}
	const int elem_count = std::max(0, static_cast<int>(acc.get("count", 0)));
	const int64_t total_floats = static_cast<int64_t>(elem_count) * static_cast<int64_t>(width);
	const int64_t view_off = static_cast<int64_t>(view.get("byteOffset", 0));
	const int64_t acc_off = static_cast<int64_t>(acc.get("byteOffset", 0));
	const int64_t stride = static_cast<int64_t>(view.get("byteStride", 0));
	const int64_t bin_sz = p_bin.size();
	if (elem_count <= 0 || view_off < 0 || acc_off < 0 || view_off > bin_sz || acc_off > bin_sz - view_off) {
		return out;
	}
	const int64_t start = view_off + acc_off;
	if (start >= bin_sz || stride < 0 || stride > bin_sz) {
		return out;
	}
	const int64_t elem_bytes = static_cast<int64_t>(width) * 4;
	const uint8_t *bp = p_bin.ptr();
	if (stride == 0 || stride == elem_bytes) {
		if (total_floats > (bin_sz - start) / 4) {
			return out;
		}
		const int64_t bytes_needed = total_floats * 4;
		out.resize(static_cast<size_t>(total_floats));
		std::memcpy(out.data(), bp + start, static_cast<size_t>(bytes_needed));
		return out;
	}
	if (stride < elem_bytes) {
		return out;
	}
	const int64_t rem = bin_sz - start - elem_bytes;
	if (rem < 0 || rem / stride + 1 < static_cast<int64_t>(elem_count)) {
		return out;
	}
	out.resize(static_cast<size_t>(total_floats));
	for (int e = 0; e < elem_count; e++) {
		std::memcpy(out.data() + static_cast<size_t>(e) * width, bp + start + static_cast<int64_t>(e) * stride,
				static_cast<size_t>(width) * 4);
	}
	return out;
}

Transform3D mat4_from_floats(const float *m, size_t size, size_t o) {
	if (o + 16 > size) {
		return Transform3D();
	}
	return Transform3D(
			Basis(Vector3(m[o], m[o + 1], m[o + 2]),
					Vector3(m[o + 4], m[o + 5], m[o + 6]),
					Vector3(m[o + 8], m[o + 9], m[o + 10])),
			Vector3(m[o + 12], m[o + 13], m[o + 14]));
}

void sample_track(const SkinTrack &ch, double t, int width, bool quat, float out_v[4]) {
	for (int c = 0; c < 4; c++) {
		out_v[c] = 0.0f;
	}
	if (!ch.valid || ch.times.empty()) {
		return;
	}
	if (ch.length > 0.0 && t > ch.length) {
		t = std::fmod(t, ch.length);
	}
	const bool cubic = (ch.interp == 2);
	const int stride = width * (cubic ? 3 : 1);
	const int off = cubic ? width : 0;
	const int n = static_cast<int>(ch.times.size());
	int k = 0;
	while (k + 1 < n && static_cast<double>(ch.times[k + 1]) <= t) {
		k++;
	}
	const size_t base_a = static_cast<size_t>(k) * stride + off;
	if (base_a + width > ch.values.size()) {
		return;
	}
	for (int c = 0; c < width; c++) {
		out_v[c] = ch.values[base_a + c];
	}
	if (k + 1 >= n || ch.interp == 1 || t <= static_cast<double>(ch.times[k])) {
		return;
	}
	const size_t base_b = static_cast<size_t>(k + 1) * stride + off;
	if (base_b + width > ch.values.size()) {
		return;
	}
	const double dt = std::max(static_cast<double>(ch.times[k + 1]) - static_cast<double>(ch.times[k]), 1e-6);
	const float u = static_cast<float>(clamp_d((t - static_cast<double>(ch.times[k])) / dt, 0.0, 1.0));
	float b[4] = { 0.0f, 0.0f, 0.0f, 0.0f };
	for (int c = 0; c < width; c++) {
		b[c] = ch.values[base_b + c];
	}
	if (quat) {
		Quaternion qa(out_v[0], out_v[1], out_v[2], out_v[3]);
		Quaternion qb(b[0], b[1], b[2], b[3]);
		const Quaternion q = qa.normalized().slerp(qb.normalized(), u);
		out_v[0] = q.x;
		out_v[1] = q.y;
		out_v[2] = q.z;
		out_v[3] = q.w;
		return;
	}
	for (int c = 0; c < width; c++) {
		out_v[c] = out_v[c] + (b[c] - out_v[c]) * u;
	}
}

struct ParsedNode {
	bool has_matrix = false;
	float matrix[16] = {};
	Vector3 pos = Vector3(0.0f, 0.0f, 0.0f);
	Quaternion rot = Quaternion(0.0f, 0.0f, 0.0f, 1.0f);
	Vector3 scl = Vector3(1.0f, 1.0f, 1.0f);
	int parent = -1;
	bool has_mesh = false;
	bool has_skin = false;
	String name;
};

Transform3D local_node_xform(const ParsedNode &node, const SkinNodeTracks *track, double t) {
	const bool no_track = (track == nullptr) || (!track->translation.valid && !track->rotation.valid && !track->scale.valid);
	if (node.has_matrix && no_track) {
		return mat4_from_floats(node.matrix, 16, 0);
	}
	Vector3 pos = node.pos;
	Quaternion rot = node.rot;
	Vector3 scl = node.scl;
	if (track != nullptr) {
		float tmp[4];
		if (track->translation.valid) {
			sample_track(track->translation, t, 3, false, tmp);
			pos = Vector3(tmp[0], tmp[1], tmp[2]);
		}
		if (track->rotation.valid) {
			sample_track(track->rotation, t, 4, true, tmp);
			rot = Quaternion(tmp[0], tmp[1], tmp[2], tmp[3]).normalized();
		}
		if (track->scale.valid) {
			sample_track(track->scale, t, 3, false, tmp);
			scl = Vector3(tmp[0], tmp[1], tmp[2]);
		}
	}
	return Transform3D(Basis(rot) * Basis::from_scale(scl), pos);
}

Transform3D global_node_xform(const std::vector<ParsedNode> &nodes, const std::vector<SkinNodeTracks> &tracks,
		bool use_tracks, int i, double t, std::vector<Transform3D> &cache, std::vector<uint8_t> &has_cache,
		int depth = 0) {
	if (i < 0 || i >= static_cast<int>(nodes.size()) || depth > 256) {
		return Transform3D();
	}
	if (has_cache[i]) {
		return cache[i];
	}
	const SkinNodeTracks *tr = (use_tracks && i < static_cast<int>(tracks.size())) ? &tracks[i] : nullptr;
	const Transform3D local = local_node_xform(nodes[i], tr, t);
	Transform3D out = local;
	const int p = nodes[i].parent;
	if (p >= 0 && p < static_cast<int>(nodes.size())) {
		out = global_node_xform(nodes, tracks, use_tracks, p, t, cache, has_cache, depth + 1) * local;
	}
	cache[i] = out;
	has_cache[i] = 1;
	return out;
}

bool skin_same(const Transform3D &a, const Transform3D &b) {
	return (a.origin - b.origin).length() < SKIN_STILL &&
			(a.basis.get_column(0) - b.basis.get_column(0)).length() < SKIN_STILL &&
			(a.basis.get_column(1) - b.basis.get_column(1)).length() < SKIN_STILL &&
			(a.basis.get_column(2) - b.basis.get_column(2)).length() < SKIN_STILL;
}

bool collect_joint_bounds(const Array &p_groups, int p_joints, bool p_filter_used,
		std::vector<uint8_t> &r_has_box, std::vector<Vector3> &r_bmin, std::vector<Vector3> &r_bmax) {
	if (p_joints <= 0) {
		return false;
	}
	r_has_box.assign(static_cast<size_t>(p_joints), 0);
	r_bmin.assign(static_cast<size_t>(p_joints), Vector3());
	r_bmax.assign(static_cast<size_t>(p_joints), Vector3());
	for (int gi = 0; gi < p_groups.size(); gi++) {
		const Variant gv = p_groups[gi];
		if (gv.get_type() != Variant::ARRAY) {
			continue;
		}
		const Array g = gv;
		if (g.size() < 2 || g[1].get_type() != Variant::ARRAY) {
			continue;
		}
		const Array arrays = g[1];
		if (arrays.size() <= Mesh::ARRAY_CUSTOM3) {
			continue;
		}
		if (arrays[Mesh::ARRAY_VERTEX].get_type() != Variant::PACKED_VECTOR3_ARRAY ||
				arrays[Mesh::ARRAY_CUSTOM3].get_type() != Variant::PACKED_FLOAT32_ARRAY) {
			continue;
		}
		const PackedVector3Array verts = arrays[Mesh::ARRAY_VERTEX];
		const PackedFloat32Array weights = arrays[Mesh::ARRAY_CUSTOM3];
		const int vn = static_cast<int>(verts.size());
		if (vn == 0 || weights.size() != static_cast<int64_t>(vn) * 4) {
			continue;
		}
		std::vector<uint8_t> used;
		if (p_filter_used && arrays.size() > Mesh::ARRAY_INDEX &&
				arrays[Mesh::ARRAY_INDEX].get_type() == Variant::PACKED_INT32_ARRAY) {
			const PackedInt32Array idx = arrays[Mesh::ARRAY_INDEX];
			if (!idx.is_empty()) {
				used.assign(static_cast<size_t>(vn), 0);
				const int32_t *ip = idx.ptr();
				for (int ii = 0; ii < idx.size(); ii++) {
					const int vi = ip[ii];
					if (vi >= 0 && vi < vn) {
						used[static_cast<size_t>(vi)] = 1;
					}
				}
			}
		}
		const Vector3 *vp = verts.ptr();
		const float *wp = weights.ptr();
		for (int v = 0; v < vn; v++) {
			if (!used.empty() && used[static_cast<size_t>(v)] == 0) {
				continue;
			}
			const Vector3 p = vp[v];
			for (int k = 0; k < 4; k++) {
				const float enc = wp[v * 4 + k];
				const float fl = std::floor(enc);
				const float w = enc - fl;
				if (w <= 0.01f) {
					continue;
				}
				const int j = static_cast<int>(fl);
				if (j < 0 || j >= p_joints) {
					continue;
				}
				if (r_has_box[static_cast<size_t>(j)] == 0) {
					r_has_box[static_cast<size_t>(j)] = 1;
					r_bmin[static_cast<size_t>(j)] = p;
					r_bmax[static_cast<size_t>(j)] = p;
				} else {
					r_bmin[static_cast<size_t>(j)] = r_bmin[static_cast<size_t>(j)].min(p);
					r_bmax[static_cast<size_t>(j)] = r_bmax[static_cast<size_t>(j)].max(p);
				}
			}
		}
	}
	return true;
}

// --- Belt LOD helpers ---

constexpr int LOD_BUCKETS = 12;

struct LodTri {
	Vector3 a, b, c;
	int s = 0;
	int row = 0;
	bool has_uv = false;
	Vector2 uva, uvb, uvc;
};

struct LodCell {
	bool valid = false;
	float h = 0.0f;
	int s = 0;
	int row = 0;
};

struct LodSurfaceData {
	Array src;
	PackedVector3Array verts;
	PackedVector3Array normals;
	PackedColorArray colors;
	PackedVector2Array uvs;
	std::vector<float> rows;
	bool has_normals = false;
	bool has_colors = false;
	bool has_uv = false;
	std::vector<uint8_t> belt_rows;
};

struct LodBuilder {
	const LodSurfaceData &surf;
	std::vector<Vector3> verts;
	std::vector<Vector3> normals;
	std::vector<int32_t> picks;
	std::vector<Color> shading;
	std::vector<Vector2> interp_uvs;
	std::vector<int32_t> indices;

	explicit LodBuilder(const LodSurfaceData &p_surf) : surf(p_surf) {}

	Color mean_shading(const Vector3 *p, int count, int row) const {
		if (!surf.has_colors) {
			return Color(-1.0f, -1.0f, -1.0f, -1.0f);
		}
		float lox = std::numeric_limits<float>::infinity();
		float loz = std::numeric_limits<float>::infinity();
		float hix = -std::numeric_limits<float>::infinity();
		float hiz = -std::numeric_limits<float>::infinity();
		for (int i = 0; i < count; i++) {
			lox = std::min(lox, p[i].x);
			loz = std::min(loz, p[i].z);
			hix = std::max(hix, p[i].x);
			hiz = std::max(hiz, p[i].z);
		}
		const Vector3 *sv = surf.verts.ptr();
		const Color *sc = surf.colors.ptr();
		const int vn = static_cast<int>(surf.verts.size());
		const bool check_rows = !surf.rows.empty();
		double sr = 0.0, sg = 0.0, sb = 0.0, sa = 0.0;
		int n = 0;
		for (int k = 0; k < vn; k++) {
			if (check_rows && static_cast<int>(surf.rows[static_cast<size_t>(k)] + 0.5f) != row) {
				continue;
			}
			const Vector3 &v = sv[k];
			if (v.x < lox || v.x > hix || v.z < loz || v.z > hiz) {
				continue;
			}
			const Color &col = sc[k];
			sr += col.r;
			sg += col.g;
			sb += col.b;
			sa += col.a;
			n++;
		}
		if (n <= 0) {
			return Color(-1.0f, -1.0f, -1.0f, -1.0f);
		}
		const float inv = 1.0f / static_cast<float>(n);
		return Color(static_cast<float>(sr) * inv, static_cast<float>(sg) * inv,
				static_cast<float>(sb) * inv, static_cast<float>(sa) * inv);
	}

	int32_t nearest(const Vector3 &at, const Vector3 &normal, int row) const {
		const Vector3 *sv = surf.verts.ptr();
		const Vector3 *sn = surf.has_normals ? surf.normals.ptr() : nullptr;
		const int vn = static_cast<int>(surf.verts.size());
		const bool check_rows = !surf.rows.empty();
		int32_t best = 0;
		float best_d = std::numeric_limits<float>::infinity();
		for (int pass = 0; pass < 2; pass++) {
			for (int k = 0; k < vn; k++) {
				if (check_rows && static_cast<int>(surf.rows[static_cast<size_t>(k)] + 0.5f) != row) {
					continue;
				}
				if (pass == 0 && sn != nullptr && sn[k].dot(normal) < 0.5f) {
					continue;
				}
				const float d = sv[k].distance_squared_to(at);
				if (d < best_d) {
					best_d = d;
					best = k;
				}
			}
			if (best_d < std::numeric_limits<float>::infinity()) {
				break;
			}
		}
		return best;
	}

	int32_t emit_verts(const Vector3 *p, int count, const Vector3 &normal, int row,
			const Vector2 *uvs_in, const uint8_t *uv_valid) {
		const int32_t base = static_cast<int32_t>(verts.size());
		const Color mean = (normal.y > 0.5f) ? mean_shading(p, count, row) : Color(-1.0f, -1.0f, -1.0f, -1.0f);
		const Color *sc = surf.has_colors ? surf.colors.ptr() : nullptr;
		const Vector2 *su = surf.has_uv ? surf.uvs.ptr() : nullptr;
		for (int k = 0; k < count; k++) {
			verts.push_back(p[k]);
			normals.push_back(normal);
			const int32_t pick = nearest(p[k], normal, row);
			picks.push_back(pick);
			if (mean.a >= 0.0f) {
				shading.push_back(mean);
			} else if (sc != nullptr && pick < surf.colors.size()) {
				shading.push_back(sc[pick]);
			} else {
				shading.push_back(Color(1.0f, 1.0f, 1.0f, 1.0f));
			}
			if (su != nullptr) {
				if (uvs_in != nullptr && uv_valid != nullptr && uv_valid[k] != 0) {
					interp_uvs.push_back(uvs_in[k]);
				} else if (pick < surf.uvs.size()) {
					interp_uvs.push_back(su[pick]);
				} else {
					interp_uvs.push_back(Vector2());
				}
			}
		}
		return base;
	}

	void quad(const Vector3 &p0, const Vector3 &p1, const Vector3 &p2, const Vector3 &p3,
			const Vector3 &normal, int row, const Vector2 *uvs_in = nullptr, const uint8_t *uv_valid = nullptr) {
		const Vector3 p[4] = { p0, p1, p2, p3 };
		const int32_t base = emit_verts(p, 4, normal, row, uvs_in, uv_valid);
		const bool flip = (p1 - p0).cross(p2 - p0).dot(normal) > 0.0f;
		const int32_t i1 = flip ? 2 : 1;
		const int32_t i2 = flip ? 1 : 2;
		indices.push_back(base);
		indices.push_back(base + i1);
		indices.push_back(base + i2);
		const int32_t j1 = flip ? 3 : 2;
		const int32_t j2 = flip ? 2 : 3;
		indices.push_back(base);
		indices.push_back(base + j1);
		indices.push_back(base + j2);
	}

	void tri(const Vector3 &p0, const Vector3 &p1, const Vector3 &p2, const Vector3 &normal, int row) {
		const Vector3 p[3] = { p0, p1, p2 };
		const int32_t base = emit_verts(p, 3, normal, row, nullptr, nullptr);
		const bool flip = (p1 - p0).cross(p2 - p0).dot(normal) > 0.0f;
		indices.push_back(base);
		indices.push_back(base + (flip ? 2 : 1));
		indices.push_back(base + (flip ? 1 : 2));
	}

	Array finish_arrays() const {
		if (indices.empty()) {
			return Array();
		}
		Array out;
		out.resize(Mesh::ARRAY_MAX);
		const int vcount = static_cast<int>(verts.size());
		PackedVector3Array pv;
		pv.resize(vcount);
		std::memcpy(pv.ptrw(), verts.data(), static_cast<size_t>(vcount) * sizeof(Vector3));
		PackedVector3Array pn;
		pn.resize(vcount);
		std::memcpy(pn.ptrw(), normals.data(), static_cast<size_t>(vcount) * sizeof(Vector3));
		PackedInt32Array pi;
		pi.resize(static_cast<int64_t>(indices.size()));
		std::memcpy(pi.ptrw(), indices.data(), indices.size() * sizeof(int32_t));
		out[Mesh::ARRAY_VERTEX] = pv;
		out[Mesh::ARRAY_NORMAL] = pn;
		out[Mesh::ARRAY_INDEX] = pi;

		const int src_count = static_cast<int>(surf.verts.size());
		const int slots[8] = {
			Mesh::ARRAY_TANGENT, Mesh::ARRAY_COLOR, Mesh::ARRAY_TEX_UV, Mesh::ARRAY_TEX_UV2,
			Mesh::ARRAY_CUSTOM0, Mesh::ARRAY_CUSTOM1, Mesh::ARRAY_CUSTOM2, Mesh::ARRAY_CUSTOM3
		};
		for (int slot : slots) {
			if (slot >= surf.src.size() || src_count <= 0) {
				continue;
			}
			const Variant &from = surf.src[slot];
			if (from.get_type() == Variant::NIL) {
				continue;
			}
			out[slot] = remap_vertex_attribute(from, picks.data(), vcount, src_count);
		}
		if (out[Mesh::ARRAY_COLOR].get_type() != Variant::NIL) {
			PackedColorArray pc;
			pc.resize(vcount);
			std::memcpy(pc.ptrw(), shading.data(), static_cast<size_t>(vcount) * sizeof(Color));
			out[Mesh::ARRAY_COLOR] = pc;
		}
		if (out[Mesh::ARRAY_TEX_UV].get_type() != Variant::NIL && static_cast<int>(interp_uvs.size()) == vcount) {
			PackedVector2Array pu;
			pu.resize(vcount);
			std::memcpy(pu.ptrw(), interp_uvs.data(), static_cast<size_t>(vcount) * sizeof(Vector2));
			out[Mesh::ARRAY_TEX_UV] = pu;
		}
		return out;
	}
};

struct LodGrid {
	int nx = 0;
	int nz = 0;
	bool walls_along = false;
	std::vector<Vector2> corners; // (nx+1) * (nz+1), indexed [i * (nz+1) + j]

	const Vector2 &at(int i, int j) const {
		return corners[static_cast<size_t>(i) * static_cast<size_t>(nz + 1) + static_cast<size_t>(j)];
	}
};

struct LodCornerKey {
	int ci, cj, s, row;
	bool operator==(const LodCornerKey &o) const {
		return ci == o.ci && cj == o.cj && s == o.s && row == o.row;
	}
};

struct LodCornerKeyHash {
	size_t operator()(const LodCornerKey &k) const {
		uint64_t h = static_cast<uint64_t>(static_cast<uint32_t>(k.ci));
		h = h * 1315423911ULL + static_cast<uint64_t>(static_cast<uint32_t>(k.cj));
		h = h * 2654435761ULL + static_cast<uint64_t>(static_cast<uint32_t>(k.s));
		h = h * 2246822519ULL + static_cast<uint64_t>(static_cast<uint32_t>(k.row));
		return static_cast<size_t>(h);
	}
};

struct LodCornerVal {
	float h = 0.0f;
	bool has_uv = false;
	Vector2 uv;
};

struct LodContext {
	AABB box;
	std::vector<LodSurfaceData> surfaces;
	std::vector<LodTri> tris;
	std::vector<int> buckets[LOD_BUCKETS * LOD_BUCKETS];
	std::unordered_map<LodCornerKey, LodCornerVal, LodCornerKeyHash> corner_cache;

	bool is_belt(int s, int row) const {
		if (s < 0 || s >= static_cast<int>(surfaces.size())) {
			return false;
		}
		const auto &br = surfaces[static_cast<size_t>(s)].belt_rows;
		return row >= 0 && row < static_cast<int>(br.size()) && br[static_cast<size_t>(row)] != 0;
	}

	int bucket_of(const Vector2 &p) const {
		const float sx = std::max(box.size.x, 0.001f);
		const float sz = std::max(box.size.z, 0.001f);
		const float u = (p.x - box.position.x) / sx;
		const float v = (p.y - box.position.z) / sz;
		if (u < 0.0f || u > 1.0f || v < 0.0f || v > 1.0f) {
			return -1;
		}
		const int bu = std::min(static_cast<int>(u * LOD_BUCKETS), LOD_BUCKETS - 1);
		const int bv = std::min(static_cast<int>(v * LOD_BUCKETS), LOD_BUCKETS - 1);
		return bu * LOD_BUCKETS + bv;
	}

	bool top_ex(const Vector2 &p, int filter_s, int filter_row,
			float &r_y, int &r_s, int &r_row, bool &r_has_uv, Vector2 &r_uv) const {
		const int bucket = bucket_of(p);
		if (bucket < 0) {
			return false;
		}
		bool found = false;
		float best_y = -std::numeric_limits<float>::infinity();
		for (int ti : buckets[bucket]) {
			const LodTri &tri = tris[static_cast<size_t>(ti)];
			if (filter_s >= 0 && (tri.s != filter_s || tri.row != filter_row)) {
				continue;
			}
			const Vector3 &a = tri.a;
			const Vector3 &b = tri.b;
			const Vector3 &c = tri.c;
			const float d = (b.x - a.x) * (c.z - a.z) - (c.x - a.x) * (b.z - a.z);
			if (std::fabs(d) < 1e-9f) {
				continue;
			}
			const float l1 = ((p.x - a.x) * (c.z - a.z) - (c.x - a.x) * (p.y - a.z)) / d;
			const float l2 = ((b.x - a.x) * (p.y - a.z) - (p.x - a.x) * (b.z - a.z)) / d;
			if (l1 < -1e-5f || l2 < -1e-5f || l1 + l2 > 1.0f + 1e-5f) {
				continue;
			}
			const float y = a.y + l1 * (b.y - a.y) + l2 * (c.y - a.y);
			if (!found || y > best_y) {
				found = true;
				best_y = y;
				r_y = y;
				r_s = tri.s;
				r_row = tri.row;
				r_has_uv = tri.has_uv;
				if (tri.has_uv) {
					const float w1 = clamp_f(l1, 0.0f, 1.0f);
					const float w2 = clamp_f(l2, 0.0f, 1.0f - w1);
					const float w0 = 1.0f - w1 - w2;
					r_uv = tri.uva * w0 + tri.uvb * w1 + tri.uvc * w2;
				}
			}
		}
		return found;
	}

	LodCell sample_cell(const Vector2 &p00, const Vector2 &p10, const Vector2 &p11, const Vector2 &p01) const {
		struct Hit {
			float y;
			int s;
			int row;
		};
		Hit hits[9];
		int nhits = 0;
		const float uv_pts[3] = { 1.0f / 6.0f, 0.5f, 5.0f / 6.0f };
		for (int ui = 0; ui < 3; ui++) {
			const float u = uv_pts[ui];
			const Vector2 top_e = p00.lerp(p10, u);
			const Vector2 bot_e = p01.lerp(p11, u);
			for (int vi = 0; vi < 3; vi++) {
				const Vector2 p = top_e.lerp(bot_e, uv_pts[vi]);
				float y = 0.0f;
				int s = 0, row = 0;
				bool has_uv = false;
				Vector2 uv;
				if (top_ex(p, -1, -1, y, s, row, has_uv, uv)) {
					hits[nhits++] = Hit{ y, s, row };
				}
			}
		}
		if (nhits < 4) {
			return LodCell{};
		}
		int best_s = -1, best_row = -1, best_cnt = -1;
		for (int i = 0; i < nhits; i++) {
			int cnt = 0;
			for (int j = 0; j < nhits; j++) {
				if (hits[j].s == hits[i].s && hits[j].row == hits[i].row) {
					cnt++;
				}
			}
			// Match GDScript insertion-order first-seen tie breaking.
			bool seen_earlier = false;
			for (int j = 0; j < i; j++) {
				if (hits[j].s == hits[i].s && hits[j].row == hits[i].row) {
					seen_earlier = true;
					break;
				}
			}
			if (!seen_earlier && (best_s < 0 || cnt > best_cnt)) {
				best_cnt = cnt;
				best_s = hits[i].s;
				best_row = hits[i].row;
			}
		}
		float heights[9];
		int nh = 0;
		for (int i = 0; i < nhits; i++) {
			if (hits[i].s == best_s && hits[i].row == best_row) {
				heights[nh++] = hits[i].y;
			}
		}
		std::sort(heights, heights + nh);
		const float h = is_belt(best_s, best_row) ? heights[nh - 1] : heights[nh / 2];
		return LodCell{ true, h, best_s, best_row };
	}

	float belt_half_width(float fallback) const {
		float w = 0.0f;
		for (const LodTri &t : tris) {
			if (is_belt(t.s, t.row)) {
				w = std::max(w, std::fabs(t.a.x));
				w = std::max(w, std::fabs(t.b.x));
				w = std::max(w, std::fabs(t.c.x));
			}
		}
		return (w > 0.2f && w < 0.49f) ? w : fallback;
	}

	LodCornerVal corner_sample(int ci, int cj, int s, int row, const Vector2 &p, float fallback,
			const std::vector<LodCell> &cells, int nx, int nz) {
		const LodCornerKey key{ ci, cj, s, row };
		auto it = corner_cache.find(key);
		if (it != corner_cache.end()) {
			return it->second;
		}
		const bool is_b = is_belt(s, row);
		float dir_y = 0.0f;
		int dummy_s = 0, dummy_row = 0;
		bool dir_has_uv = false;
		Vector2 dir_uv;
		const bool has_direct = top_ex(p, s, row, dir_y, dummy_s, dummy_row, dir_has_uv, dir_uv);
		bool has_uv = dir_has_uv;
		Vector2 uv = dir_uv;
		float h = std::numeric_limits<float>::quiet_NaN();
		const Vector2 box_end(box.position.x + box.size.x, box.position.z + box.size.z);
		if (is_b) {
			float best_h = has_direct ? dir_y : -std::numeric_limits<float>::infinity();
			const Vector2 offs[4] = {
				Vector2(0.025f, 0.0f), Vector2(-0.025f, 0.0f),
				Vector2(0.0f, 0.025f), Vector2(0.0f, -0.025f)
			};
			for (int k = 0; k < 4; k++) {
				const Vector2 q(clamp_f(p.x + offs[k].x, box.position.x, box_end.x),
						clamp_f(p.y + offs[k].y, box.position.z, box_end.y));
				float hy = 0.0f;
				bool huv = false;
				Vector2 uv2;
				if (top_ex(q, s, row, hy, dummy_s, dummy_row, huv, uv2) && hy > best_h) {
					best_h = hy;
					if (!has_uv && huv) {
						has_uv = true;
						uv = uv2;
					}
				}
			}
			if (best_h > -std::numeric_limits<float>::infinity()) {
				h = best_h;
			}
		} else if (has_direct) {
			h = dir_y;
		} else {
			float hits[8];
			int nh = 0;
			const Vector2 offs[8] = {
				Vector2(0.035f, 0.0f), Vector2(-0.035f, 0.0f),
				Vector2(0.0f, 0.035f), Vector2(0.0f, -0.035f),
				Vector2(0.035f, 0.035f), Vector2(-0.035f, 0.035f),
				Vector2(0.035f, -0.035f), Vector2(-0.035f, -0.035f)
			};
			for (int k = 0; k < 8; k++) {
				const Vector2 q(clamp_f(p.x + offs[k].x, box.position.x, box_end.x),
						clamp_f(p.y + offs[k].y, box.position.z, box_end.y));
				float hy = 0.0f;
				bool huv = false;
				Vector2 uv2;
				if (top_ex(q, s, row, hy, dummy_s, dummy_row, huv, uv2)) {
					hits[nh++] = hy;
					if (!has_uv && huv) {
						has_uv = true;
						uv = uv2;
					}
				}
			}
			if (nh > 0) {
				std::sort(hits, hits + nh);
				h = hits[nh / 2];
			}
		}
		if (std::isnan(h)) {
			double sum = 0.0;
			int n = 0;
			for (int di = -1; di <= 0; di++) {
				for (int dj = -1; dj <= 0; dj++) {
					const int ii = ci + di;
					const int jj = cj + dj;
					if (ii >= 0 && ii < nx && jj >= 0 && jj < nz) {
						const LodCell &c = cells[static_cast<size_t>(ii) * static_cast<size_t>(nz) + static_cast<size_t>(jj)];
						if (c.valid && c.s == s && c.row == row) {
							sum += static_cast<double>(c.h);
							n++;
						}
					}
				}
			}
			h = (n > 0) ? static_cast<float>(sum / static_cast<double>(n)) : fallback;
		}
		const LodCornerVal res{ h, has_uv, uv };
		corner_cache.emplace(key, res);
		return res;
	}
};

LodGrid make_rect_grid(const std::vector<float> &xs, const std::vector<float> &zs, bool walls_along) {
	LodGrid g;
	g.nx = static_cast<int>(xs.size()) - 1;
	g.nz = static_cast<int>(zs.size()) - 1;
	g.walls_along = walls_along;
	g.corners.resize(xs.size() * zs.size());
	for (size_t i = 0; i < xs.size(); i++) {
		for (size_t j = 0; j < zs.size(); j++) {
			g.corners[i * zs.size() + j] = Vector2(xs[i], zs[j]);
		}
	}
	return g;
}

LodGrid make_lod_grid(const LodContext &ctx, const String &kind, bool mid) {
	const float x0 = ctx.box.position.x;
	const float x1 = ctx.box.position.x + ctx.box.size.x;
	const float z0 = ctx.box.position.z;
	const float z1 = ctx.box.position.z + ctx.box.size.z;
	const float bed = ctx.belt_half_width(0.415f);
	if (!mid) {
		if (kind == "s") {
			return make_rect_grid({ x0, -bed, bed, x1 }, { z0, z1 }, false);
		}
		if (kind == "l" || kind == "r") {
			const float side = (kind == "l") ? 1.0f : -1.0f;
			const Vector2 centre(-0.5f * side, -0.5f);
			const float radii[4] = { 0.02f, 0.5f - bed, 0.5f + bed, std::max(x1 - x0, z1 - z0) };
			LodGrid g;
			g.nx = 3;
			g.nz = 6;
			g.walls_along = false;
			g.corners.resize(4 * 7);
			for (int i = 0; i < 4; i++) {
				for (int k = 0; k < 7; k++) {
					const float a = (static_cast<float>(k) / 6.0f) * static_cast<float>(PI_D) * 0.5f;
					g.corners[static_cast<size_t>(i) * 7 + static_cast<size_t>(k)] =
							centre + Vector2(std::cos(a) * side, std::sin(a)) * radii[i];
				}
			}
			return g;
		}
		if (kind == "u") {
			return make_rect_grid({ x0, x0 + 0.13f, x1 - 0.13f, x1 },
					{ z0, -0.3f, -0.1f, 0.1f, 0.32f, 0.43f, z1 }, true);
		}
		const int n = std::max(2, static_cast<int>(std::min(std::round((x1 - x0) / 0.25f), LOD_MAX_CELLS)));
		const int m = std::max(2, static_cast<int>(std::min(std::round((z1 - z0) / 0.25f), LOD_MAX_CELLS)));
		std::vector<float> xs(static_cast<size_t>(n + 1));
		std::vector<float> zs(static_cast<size_t>(m + 1));
		for (int k = 0; k <= n; k++) {
			xs[static_cast<size_t>(k)] = x0 + (x1 - x0) * (static_cast<float>(k) / static_cast<float>(n));
		}
		for (int k = 0; k <= m; k++) {
			zs[static_cast<size_t>(k)] = z0 + (z1 - z0) * (static_cast<float>(k) / static_cast<float>(m));
		}
		return make_rect_grid(xs, zs, true);
	}
	if (kind == "s") {
		const float rail_l = x0 + (-bed - x0) * 0.5f;
		const float rail_r = bed + (x1 - bed) * 0.5f;
		std::vector<float> zs(9);
		for (int k = 0; k < 9; k++) {
			zs[static_cast<size_t>(k)] = z0 + (z1 - z0) * (static_cast<float>(k) / 8.0f);
		}
		return make_rect_grid({ x0, rail_l, -bed, 0.0f, bed, rail_r, x1 }, zs, false);
	}
	if (kind == "l" || kind == "r") {
		const float side = (kind == "l") ? 1.0f : -1.0f;
		const Vector2 centre(-0.5f * side, -0.5f);
		const float r_out = std::max(x1 - x0, z1 - z0);
		const float radii[6] = { 0.02f, 0.5f - bed, 0.5f, 0.5f + bed, (0.5f + bed) + (r_out - (0.5f + bed)) * 0.5f, r_out };
		LodGrid g;
		g.nx = 5;
		g.nz = 12;
		g.walls_along = false;
		g.corners.resize(6 * 13);
		for (int i = 0; i < 6; i++) {
			for (int k = 0; k < 13; k++) {
				const float a = (static_cast<float>(k) / 12.0f) * static_cast<float>(PI_D) * 0.5f;
				g.corners[static_cast<size_t>(i) * 13 + static_cast<size_t>(k)] =
						centre + Vector2(std::cos(a) * side, std::sin(a)) * radii[i];
			}
		}
		return g;
	}
	if (kind == "u") {
		const float cheek = 0.13f;
		return make_rect_grid({ x0, x0 + cheek, -0.24f, 0.0f, 0.24f, x1 - cheek, x1 },
				{ z0, -0.40f, -0.28f, -0.15f, -0.02f, 0.12f, 0.26f, 0.36f, 0.44f, z1 }, true);
	}
	const int n = clamp_i(static_cast<int>(std::round((x1 - x0) / 0.20f)), 4, 10);
	const int m = clamp_i(static_cast<int>(std::round((z1 - z0) / 0.20f)), 3, 5);
	std::vector<float> xs(static_cast<size_t>(n + 1));
	std::vector<float> zs(static_cast<size_t>(m + 1));
	for (int k = 0; k <= n; k++) {
		xs[static_cast<size_t>(k)] = x0 + (x1 - x0) * (static_cast<float>(k) / static_cast<float>(n));
	}
	for (int k = 0; k <= m; k++) {
		zs[static_cast<size_t>(k)] = z0 + (z1 - z0) * (static_cast<float>(k) / static_cast<float>(m));
	}
	return make_rect_grid(xs, zs, true);
}

inline Vector3 v3_xz(const Vector2 &p, float y) {
	return Vector3(p.x, y, p.y);
}

void emit_flat_wall(LodBuilder &b, const LodCell &cell, const Vector2 &e0, const Vector2 &e1, const Vector2 &mid,
		const std::vector<LodCell> &cells, int nx, int nz, int ni, int nj) {
	float low = 0.0f;
	if (ni >= 0 && ni < nx && nj >= 0 && nj < nz) {
		const LodCell &nc = cells[static_cast<size_t>(ni) * static_cast<size_t>(nz) + static_cast<size_t>(nj)];
		if (nc.valid) {
			low = nc.h;
		}
	}
	const float h = cell.h;
	if (low >= h - 0.005f) {
		return;
	}
	const Vector2 edge = e1 - e0;
	Vector2 out2 = Vector2(edge.y, -edge.x).normalized();
	if (out2.dot((e0 + e1) * 0.5f - mid) < 0.0f) {
		out2 = -out2;
	}
	b.quad(v3_xz(e0, low), v3_xz(e1, low), v3_xz(e1, h), v3_xz(e0, h),
			Vector3(out2.x, 0.0f, out2.y), cell.row);
}

void emit_mid_wall(LodContext &ctx, LodBuilder &b, const LodCell &cell, const Vector2 &e0, const Vector2 &e1,
		const Vector2 &mid, float ha0, float ha1, int ci0, int cj0, int ci1, int cj1,
		const std::vector<LodCell> &cells, int nx, int nz, int ni, int nj) {
	float hb0 = 0.0f;
	float hb1 = 0.0f;
	if (ni >= 0 && ni < nx && nj >= 0 && nj < nz) {
		const LodCell &nc = cells[static_cast<size_t>(ni) * static_cast<size_t>(nz) + static_cast<size_t>(nj)];
		if (nc.valid) {
			if (nc.s == cell.s && nc.row == cell.row) {
				return;
			}
			hb0 = ctx.corner_sample(ci0, cj0, nc.s, nc.row, e0, nc.h, cells, nx, nz).h;
			hb1 = ctx.corner_sample(ci1, cj1, nc.s, nc.row, e1, nc.h, cells, nx, nz).h;
		}
	}
	if (hb0 >= ha0 - 0.005f && hb1 >= ha1 - 0.005f) {
		return;
	}
	const float low0 = std::min(hb0, ha0);
	const float low1 = std::min(hb1, ha1);
	const Vector2 edge = e1 - e0;
	Vector2 out2 = Vector2(edge.y, -edge.x).normalized();
	if (out2.dot((e0 + e1) * 0.5f - mid) < 0.0f) {
		out2 = -out2;
	}
	const Vector3 n3(out2.x, 0.0f, out2.y);
	if (ha0 - low0 > 0.002f && ha1 - low1 > 0.002f) {
		b.quad(v3_xz(e0, low0), v3_xz(e1, low1), v3_xz(e1, ha1), v3_xz(e0, ha0), n3, cell.row);
	} else if (ha0 - low0 > 0.002f) {
		b.tri(v3_xz(e0, low0), v3_xz(e1, ha1), v3_xz(e0, ha0), n3, cell.row);
	} else if (ha1 - low1 > 0.002f) {
		b.tri(v3_xz(e0, ha0), v3_xz(e1, low1), v3_xz(e1, ha1), n3, cell.row);
	}
}

// --- Belt Caps helpers ---

struct WeldKey {
	int64_t x, y, z;
	bool operator==(const WeldKey &o) const { return x == o.x && y == o.y && z == o.z; }
};

struct WeldKeyHash {
	size_t operator()(const WeldKey &k) const {
		uint64_t h = static_cast<uint64_t>(k.x) * 73856093ULL;
		h ^= static_cast<uint64_t>(k.y) * 19349663ULL;
		h ^= static_cast<uint64_t>(k.z) * 83492791ULL;
		return static_cast<size_t>(h);
	}
};

inline uint64_t edge_key_u64(int a, int b) {
	const uint32_t lo = static_cast<uint32_t>(std::min(a, b));
	const uint32_t hi = static_cast<uint32_t>(std::max(a, b));
	return (static_cast<uint64_t>(lo) << 32) | static_cast<uint64_t>(hi);
}

Vector3 loop_newell_normal(const std::vector<Vector3> &corners, const std::vector<int> &loop) {
	Vector3 s(0.0f, 0.0f, 0.0f);
	const size_t n = loop.size();
	for (size_t i = 0; i < n; i++) {
		const Vector3 &p = corners[static_cast<size_t>(loop[i])];
		const Vector3 &q = corners[static_cast<size_t>(loop[(i + 1) % n])];
		s += Vector3((p.y - q.y) * (p.z + q.z), (p.z - q.z) * (p.x + q.x), (p.x - q.x) * (p.y + q.y));
	}
	return (s.length_squared() > 1e-14f) ? s.normalized() : Vector3(0.0f, 0.0f, 0.0f);
}

bool loop_small_flat(const std::vector<Vector3> &corners, const std::vector<int> &loop, const Vector3 &normal) {
	if (loop.empty()) {
		return false;
	}
	Vector3 lo = corners[static_cast<size_t>(loop[0])];
	Vector3 hi = lo;
	Vector3 mid(0.0f, 0.0f, 0.0f);
	for (int w : loop) {
		const Vector3 &c = corners[static_cast<size_t>(w)];
		lo = lo.min(c);
		hi = hi.max(c);
		mid += c;
	}
	mid /= static_cast<float>(loop.size());
	const Vector3 sz = hi - lo;
	if (std::max(sz.x, std::max(sz.y, sz.z)) > CAP_MAX_SIZE) {
		return false;
	}
	for (int w : loop) {
		if (std::fabs((corners[static_cast<size_t>(w)] - mid).dot(normal)) > CAP_FLAT) {
			return false;
		}
	}
	return true;
}

// --- Belt Return helpers ---

Array subset_arrays(const Array &p_arrays, const PackedInt32Array &p_idx, const std::vector<int> &p_tris) {
	const PackedVector3Array verts = p_arrays[Mesh::ARRAY_VERTEX];
	const int count = static_cast<int>(verts.size());
	const int32_t *ip = p_idx.ptr();
	const int idx_sz = static_cast<int>(p_idx.size());
	std::vector<int32_t> remap(static_cast<size_t>(count), -1);
	std::vector<int32_t> order;
	PackedInt32Array out_idx;
	out_idx.resize(static_cast<int64_t>(p_tris.size()) * 3);
	int32_t *oip = out_idx.ptrw();
	int oi = 0;
	for (int t : p_tris) {
		if (t < 0 || t + 2 >= idx_sz) {
			return Array();
		}
		for (int k = 0; k < 3; k++) {
			const int32_t v = ip[t + k];
			if (v < 0 || v >= count) {
				return Array();
			}
			if (remap[static_cast<size_t>(v)] < 0) {
				remap[static_cast<size_t>(v)] = static_cast<int32_t>(order.size());
				order.push_back(v);
			}
			oip[oi++] = remap[static_cast<size_t>(v)];
		}
	}
	Array out;
	out.resize(Mesh::ARRAY_MAX);
	const int order_count = static_cast<int>(order.size());
	for (int type = 0; type < Mesh::ARRAY_MAX; type++) {
		if (type == Mesh::ARRAY_INDEX || type >= p_arrays.size()) {
			continue;
		}
		const Variant &src = p_arrays[type];
		if (src.get_type() == Variant::NIL) {
			continue;
		}
		out[type] = remap_vertex_attribute(src, order.data(), order_count, count);
	}
	out[Mesh::ARRAY_INDEX] = out_idx;
	return out;
}

} // namespace

ModelAssetsNative::ModelAssetsNative() {
	k_rest = String("rest");
	k_node_joints = String("node_joints");
	k_animated = String("animated");
	k_joints = String("joints");
	k_names = String("names");
	k_binds = String("binds");
	k_joint_parents = String("joint_parents");
	k_mesh_xform = String("mesh_xform");
	k_frames = String("frames");
	k_duration = String("duration");
	k_fps = String("fps");
	k_snap = String("snap");
	k_image = String("image");
	k_moving = String("moving");
	k_bytes = String("bytes");
	k_doc = String("doc");
	k_bin_at = String("bin_at");
	k_bin_len = String("bin_len");
	k_nearest = String("nearest");
	k_factors = String("factors");
	k_images = String("images");
	k_count = String("count");
	k_arrays = String("arrays");
	k_log = String("log");
}

// --- model_skin.gd ---

double ModelAssetsNative::skin_frame_rate(double p_spacing, bool p_old_anim) const {
	if (p_old_anim || p_spacing <= 0.0 || std::isinf(p_spacing) || std::isnan(p_spacing)) {
		return SKIN_FPS;
	}
	const double raw = 1.0 / p_spacing;
	const double snapped = std::round(raw / 0.01) * 0.01;
	return clamp_d(snapped, SKIN_FPS, SKIN_MAX_FPS);
}

double ModelAssetsNative::skin_turned(const Transform3D &p_a, const Transform3D &p_b) const {
	double c = 1.0;
	for (int i = 0; i < 3; i++) {
		const Vector3 x = p_a.basis.get_column(i);
		const Vector3 y = p_b.basis.get_column(i);
		const double l = static_cast<double>(x.length()) * static_cast<double>(y.length());
		if (l > 1e-8) {
			c = std::min(c, static_cast<double>(x.dot(y)) / l);
		}
	}
	return c;
}

Transform3D ModelAssetsNative::skin_shown(const Transform3D &p_a, const Transform3D &p_b, double p_u,
		double p_snap) const {
	double u = p_u;
	if (skin_turned(p_a, p_b) < p_snap) {
		u = (u < 0.5) ? 0.0 : 1.0;
	}
	const real_t uf = static_cast<real_t>(u);
	return Transform3D(
			Basis(p_a.basis.get_column(0).lerp(p_b.basis.get_column(0), uf),
					p_a.basis.get_column(1).lerp(p_b.basis.get_column(1), uf),
					p_a.basis.get_column(2).lerp(p_b.basis.get_column(2), uf)),
			p_a.origin.lerp(p_b.origin, uf));
}

PackedFloat32Array ModelAssetsNative::skin_pack(const PackedInt32Array &p_bones, const PackedFloat32Array &p_weights,
		int p_count) const {
	PackedFloat32Array out;
	if (p_count <= 0) {
		return out;
	}
	out.resize(static_cast<int64_t>(p_count) * 4);
	float *op = out.ptrw();
	std::memset(op, 0, static_cast<size_t>(p_count) * 4 * sizeof(float));
	const int64_t n = std::min(p_bones.size(), p_weights.size());
	const int per = static_cast<int>(p_bones.size() / std::max(p_count, 1));
	const int32_t *bp = p_bones.ptr();
	const float *wp = p_weights.ptr();
	for (int v = 0; v < p_count; v++) {
		for (int k = 0; k < 4; k++) {
			if (k < per) {
				const int64_t idx = static_cast<int64_t>(v) * per + k;
				if (idx >= 0 && idx < n) {
					op[v * 4 + k] = static_cast<float>(bp[idx]) + clamp_f(wp[idx], 0.0f, 1.0f) * 0.999f;
				}
			}
		}
	}
	return out;
}

bool ModelAssetsNative::skin_moves(const PackedByteArray &p_moving, const PackedInt32Array &p_bones,
		const PackedFloat32Array &p_weights, int p_v) const {
	if (p_v < 0) {
		return false;
	}
	const int64_t n = std::min(p_bones.size(), p_weights.size());
	const int64_t msz = p_moving.size();
	const int32_t *bp = p_bones.ptr();
	const float *wp = p_weights.ptr();
	const uint8_t *mp = p_moving.ptr();
	for (int k = 0; k < 4; k++) {
		const int64_t i = static_cast<int64_t>(p_v) * 4 + k;
		if (i < n && wp[i] > 0.01f) {
			const int32_t b = bp[i];
			if (b >= 0 && b < msz && mp[b] == 1) {
				return true;
			}
		}
	}
	return false;
}

void ModelAssetsNative::skin_pose(Array p_arrays, const Array &p_rest) const {
	if (p_arrays.size() <= Mesh::ARRAY_WEIGHTS) {
		return;
	}
	if (p_arrays[Mesh::ARRAY_BONES].get_type() != Variant::PACKED_INT32_ARRAY ||
			p_arrays[Mesh::ARRAY_WEIGHTS].get_type() != Variant::PACKED_FLOAT32_ARRAY ||
			p_arrays[Mesh::ARRAY_VERTEX].get_type() != Variant::PACKED_VECTOR3_ARRAY) {
		return;
	}
	const PackedInt32Array bones = p_arrays[Mesh::ARRAY_BONES];
	const PackedFloat32Array weights = p_arrays[Mesh::ARRAY_WEIGHTS];
	PackedVector3Array verts = p_arrays[Mesh::ARRAY_VERTEX];
	const int vn = static_cast<int>(verts.size());
	if (vn <= 0 || bones.size() != static_cast<int64_t>(vn) * 4 || weights.size() < static_cast<int64_t>(vn) * 4) {
		return;
	}
	const bool has_normals = p_arrays[Mesh::ARRAY_NORMAL].get_type() == Variant::PACKED_VECTOR3_ARRAY &&
			static_cast<PackedVector3Array>(p_arrays[Mesh::ARRAY_NORMAL]).size() == vn;
	PackedVector3Array normals = has_normals ? static_cast<PackedVector3Array>(p_arrays[Mesh::ARRAY_NORMAL]) : PackedVector3Array();

	std::vector<Transform3D> rest_vec;
	rest_vec.reserve(static_cast<size_t>(p_rest.size()));
	for (int i = 0; i < p_rest.size(); i++) {
		rest_vec.push_back(static_cast<Transform3D>(p_rest[i]));
	}
	const int rn = static_cast<int>(rest_vec.size());
	const int32_t *bp = bones.ptr();
	const float *wp = weights.ptr();
	Vector3 *vp = verts.ptrw();
	Vector3 *np = has_normals ? normals.ptrw() : nullptr;
	for (int v = 0; v < vn; v++) {
		Vector3 p(0.0f, 0.0f, 0.0f);
		Vector3 n(0.0f, 0.0f, 0.0f);
		float total = 0.0f;
		const Vector3 vv = vp[v];
		const Vector3 vnrm = np ? np[v] : Vector3();
		for (int k = 0; k < 4; k++) {
			const float w = wp[v * 4 + k];
			const int32_t b = bp[v * 4 + k];
			if (w <= 0.0f || b < 0 || b >= rn) {
				continue;
			}
			const Transform3D &m = rest_vec[static_cast<size_t>(b)];
			p += m.xform(vv) * w;
			if (np) {
				n += m.basis.xform(vnrm) * w;
			}
			total += w;
		}
		if (total > 0.0f) {
			vp[v] = p / total;
			if (np) {
				np[v] = (n.length_squared() > 1e-16f) ? n.normalized() : Vector3();
			}
		}
	}
	p_arrays[Mesh::ARRAY_VERTEX] = verts;
	if (has_normals) {
		p_arrays[Mesh::ARRAY_NORMAL] = normals;
	}
}

AABB ModelAssetsNative::skin_box_of(const Ref<Image> &p_image, int p_frames, const PackedByteArray &p_moving,
		const AABB &p_rest) const {
	AABB box = p_rest;
	if (p_image.is_null() || p_image->is_empty() || p_frames <= 0 || p_image->get_format() != Image::FORMAT_RGBAF) {
		return box;
	}
	const int w = p_image->get_width();
	const int h = p_image->get_height();
	const int frames = std::min(p_frames, h);
	const int jcount = std::min(static_cast<int>(p_moving.size()), w / 3);
	const PackedByteArray data = p_image->get_data();
	if (data.size() < static_cast<int64_t>(w) * static_cast<int64_t>(h) * 16) {
		return box;
	}
	const float *px = reinterpret_cast<const float *>(data.ptr());
	const uint8_t *mp = p_moving.ptr();
	for (int f = 0; f < frames; f++) {
		const size_t row_off = static_cast<size_t>(f) * static_cast<size_t>(w) * 4;
		for (int j = 0; j < jcount; j++) {
			if (mp[j] == 0) {
				continue;
			}
			const float *r0 = px + row_off + static_cast<size_t>(j * 3) * 4;
			const float *r1 = r0 + 4;
			const float *r2 = r0 + 8;
			const Transform3D m(
					Basis(Vector3(r0[0], r1[0], r2[0]),
							Vector3(r0[1], r1[1], r2[1]),
							Vector3(r0[2], r1[2], r2[2])),
					Vector3(r0[3], r1[3], r2[3]));
			box = box.merge(m.xform(p_rest));
		}
	}
	return box;
}

double ModelAssetsNative::skin_peak_y(const Ref<Image> &p_image, int p_frames, int p_joints,
		const Array &p_groups) const {
	double best = -std::numeric_limits<double>::infinity();
	if (p_image.is_null() || p_image->is_empty() || p_frames <= 0 || p_joints <= 0 ||
			p_image->get_format() != Image::FORMAT_RGBAF) {
		return best;
	}
	std::vector<uint8_t> has_box;
	std::vector<Vector3> bmin, bmax;
	if (!collect_joint_bounds(p_groups, p_joints, true, has_box, bmin, bmax)) {
		return best;
	}
	const int w = p_image->get_width();
	const int h = p_image->get_height();
	const int frames = std::min(p_frames, h);
	const int joints = std::min(p_joints, w / 3);
	const PackedByteArray data = p_image->get_data();
	if (data.size() < static_cast<int64_t>(w) * static_cast<int64_t>(h) * 16) {
		return best;
	}
	const float *px = reinterpret_cast<const float *>(data.ptr());
	const int step = std::max(1, frames / 120);
	int frame = 0;
	while (frame < frames) {
		const size_t row_off = static_cast<size_t>(frame) * static_cast<size_t>(w) * 4;
		for (int j = 0; j < joints; j++) {
			if (has_box[static_cast<size_t>(j)] == 0) {
				continue;
			}
			const float *r1 = px + row_off + static_cast<size_t>(j * 3 + 1) * 4;
			const Vector3 &lo = bmin[static_cast<size_t>(j)];
			const Vector3 &hi = bmax[static_cast<size_t>(j)];
			const double py = static_cast<double>(r1[0]) * (r1[0] >= 0.0f ? hi.x : lo.x) +
					static_cast<double>(r1[1]) * (r1[1] >= 0.0f ? hi.y : lo.y) +
					static_cast<double>(r1[2]) * (r1[2] >= 0.0f ? hi.z : lo.z) +
					static_cast<double>(r1[3]);
			best = std::max(best, py);
		}
		if (frame == frames - 1) {
			break;
		}
		frame = std::min(frame + step, frames - 1);
	}
	return best;
}

PackedFloat32Array ModelAssetsNative::skin_drill_down_frames(const Ref<Image> &p_image, int p_frames, int p_joints,
		const Array &p_groups) const {
	PackedFloat32Array out;
	if (p_image.is_null() || p_image->is_empty() || p_frames <= 1 || p_joints <= 0 ||
			p_image->get_format() != Image::FORMAT_RGBAF) {
		return out;
	}
	std::vector<uint8_t> has_box;
	std::vector<Vector3> bmin, bmax;
	if (!collect_joint_bounds(p_groups, p_joints, false, has_box, bmin, bmax)) {
		return out;
	}
	const int w = p_image->get_width();
	const int h = p_image->get_height();
	const int frames = std::min(p_frames, h);
	const int joints = std::min(p_joints, w / 3);
	const PackedByteArray data = p_image->get_data();
	if (data.size() < static_cast<int64_t>(w) * static_cast<int64_t>(h) * 16) {
		return out;
	}
	const float *px = reinterpret_cast<const float *>(data.ptr());
	std::vector<double> j_min(static_cast<size_t>(joints), std::numeric_limits<double>::infinity());
	std::vector<double> j_max(static_cast<size_t>(joints), -std::numeric_limits<double>::infinity());
	double overall_min = std::numeric_limits<double>::infinity();
	for (int j = 0; j < joints; j++) {
		if (has_box[static_cast<size_t>(j)] == 0) {
			continue;
		}
		const Vector3 &lo = bmin[static_cast<size_t>(j)];
		const Vector3 &hi = bmax[static_cast<size_t>(j)];
		for (int f = 0; f < frames; f++) {
			const float *r1 = px + (static_cast<size_t>(f) * static_cast<size_t>(w) + static_cast<size_t>(j * 3 + 1)) * 4;
			const double y_lo = static_cast<double>(r1[0]) * (r1[0] >= 0.0f ? lo.x : hi.x) +
					static_cast<double>(r1[1]) * (r1[1] >= 0.0f ? lo.y : hi.y) +
					static_cast<double>(r1[2]) * (r1[2] >= 0.0f ? lo.z : hi.z) +
					static_cast<double>(r1[3]);
			j_min[static_cast<size_t>(j)] = std::min(j_min[static_cast<size_t>(j)], y_lo);
			j_max[static_cast<size_t>(j)] = std::max(j_max[static_cast<size_t>(j)], y_lo);
		}
		overall_min = std::min(overall_min, j_min[static_cast<size_t>(j)]);
	}
	int best_j = -1;
	double best_travel = 0.0;
	for (int j = 0; j < joints; j++) {
		if (has_box[static_cast<size_t>(j)] == 0) {
			continue;
		}
		const double travel = j_max[static_cast<size_t>(j)] - j_min[static_cast<size_t>(j)];
		if (travel > 0.08 && j_min[static_cast<size_t>(j)] <= overall_min + 1.25 && travel > best_travel) {
			best_travel = travel;
			best_j = j;
		}
	}
	if (best_j < 0 || best_travel <= 0.08) {
		return out;
	}
	out.resize(frames);
	float *op = out.ptrw();
	const Vector3 &lo_b = bmin[static_cast<size_t>(best_j)];
	const Vector3 &hi_b = bmax[static_cast<size_t>(best_j)];
	const double min_y = j_min[static_cast<size_t>(best_j)];
	for (int f = 0; f < frames; f++) {
		const float *r1 = px + (static_cast<size_t>(f) * static_cast<size_t>(w) + static_cast<size_t>(best_j * 3 + 1)) * 4;
		const double y_f = static_cast<double>(r1[0]) * (r1[0] >= 0.0f ? lo_b.x : hi_b.x) +
				static_cast<double>(r1[1]) * (r1[1] >= 0.0f ? lo_b.y : hi_b.y) +
				static_cast<double>(r1[2]) * (r1[2] >= 0.0f ? lo_b.z : hi_b.z) +
				static_cast<double>(r1[3]);
		const double hv = clamp_d((y_f - min_y) / best_travel, 0.0, 1.0);
		const double tv = clamp_d((hv - 0.18) / (0.45 - 0.18), 0.0, 1.0);
		op[f] = static_cast<float>(1.0 - tv * tv * (3.0 - 2.0 * tv));
	}
	return out;
}

Dictionary ModelAssetsNative::skin_bake(const Dictionary &p_doc, const PackedByteArray &p_bin, bool p_old_anim) const {
	Dictionary out;
	const Array skins = p_doc.get("skins", Array());
	const Array anims = p_doc.get("animations", Array());
	const Array raw_nodes = p_doc.get("nodes", Array());
	const Array accessors = p_doc.get("accessors", Array());
	const Array buffer_views = p_doc.get("bufferViews", Array());
	const int n_nodes = raw_nodes.size();
	std::vector<ParsedNode> nodes(static_cast<size_t>(n_nodes));
	for (int i = 0; i < n_nodes; i++) {
		if (raw_nodes[i].get_type() != Variant::DICTIONARY) {
			continue;
		}
		const Dictionary nd = raw_nodes[i];
		ParsedNode &pn = nodes[static_cast<size_t>(i)];
		pn.has_mesh = nd.has("mesh");
		pn.has_skin = nd.has("skin");
		pn.name = nd.get("name", "");
		if (nd.has("matrix") && nd["matrix"].get_type() == Variant::ARRAY) {
			const Array ma = nd["matrix"];
			if (ma.size() >= 16) {
				pn.has_matrix = true;
				for (int m = 0; m < 16; m++) {
					pn.matrix[m] = static_cast<float>(static_cast<double>(ma[m]));
				}
			}
		}
		if (nd.has("translation") && nd["translation"].get_type() == Variant::ARRAY) {
			const Array tr = nd["translation"];
			if (tr.size() >= 3) {
				pn.pos = Vector3(static_cast<real_t>(static_cast<double>(tr[0])),
						static_cast<real_t>(static_cast<double>(tr[1])),
						static_cast<real_t>(static_cast<double>(tr[2])));
			}
		}
		if (nd.has("rotation") && nd["rotation"].get_type() == Variant::ARRAY) {
			const Array ro = nd["rotation"];
			if (ro.size() >= 4) {
				pn.rot = Quaternion(static_cast<real_t>(static_cast<double>(ro[0])),
						static_cast<real_t>(static_cast<double>(ro[1])),
						static_cast<real_t>(static_cast<double>(ro[2])),
						static_cast<real_t>(static_cast<double>(ro[3])));
			}
		}
		if (nd.has("scale") && nd["scale"].get_type() == Variant::ARRAY) {
			const Array sc = nd["scale"];
			if (sc.size() >= 3) {
				pn.scl = Vector3(static_cast<real_t>(static_cast<double>(sc[0])),
						static_cast<real_t>(static_cast<double>(sc[1])),
						static_cast<real_t>(static_cast<double>(sc[2])));
			}
		}
	}
	for (int i = 0; i < n_nodes; i++) {
		if (raw_nodes[i].get_type() != Variant::DICTIONARY) {
			continue;
		}
		const Dictionary nd = raw_nodes[i];
		const Array children = nd.get("children", Array());
		for (int c = 0; c < children.size(); c++) {
			const int ci = static_cast<int>(children[c]);
			if (ci >= 0 && ci < n_nodes) {
				nodes[static_cast<size_t>(ci)].parent = i;
			}
		}
	}

	bool overlaps = false;
	Array active_anims = anims;
	if (anims.size() > 1) {
		std::unordered_set<std::string> seen;
		for (int ai = 0; ai < anims.size() && !overlaps; ai++) {
			if (anims[ai].get_type() != Variant::DICTIONARY) {
				continue;
			}
			const Dictionary anim = anims[ai];
			const Array chans = anim.get("channels", Array());
			for (int ci = 0; ci < chans.size(); ci++) {
				if (chans[ci].get_type() != Variant::DICTIONARY) {
					continue;
				}
				const Dictionary ch = chans[ci];
				const Dictionary target = ch.get("target", Dictionary());
				if (!target.has("node")) {
					continue;
				}
				const int tn = static_cast<int>(target["node"]);
				const String tp = target.get("path", "");
				const std::string key = std::to_string(tn) + ":" + std::string(tp.utf8().get_data());
				if (!seen.insert(key).second) {
					overlaps = true;
					break;
				}
			}
		}
		if (overlaps) {
			Dictionary picked;
			for (int ai = 0; ai < anims.size(); ai++) {
				if (anims[ai].get_type() == Variant::DICTIONARY) {
					const Dictionary anim = anims[ai];
					if (static_cast<String>(anim.get("name", "")) == "Idle1") {
						picked = anim;
						break;
					}
				}
			}
			if (picked.is_empty()) {
				for (int ai = 0; ai < anims.size(); ai++) {
					if (anims[ai].get_type() != Variant::DICTIONARY) {
						continue;
					}
					const Dictionary anim = anims[ai];
					const Array smp_list = anim.get("samplers", Array());
					const Array chans = anim.get("channels", Array());
					bool has_dur = false;
					for (int ci = 0; ci < chans.size(); ci++) {
						if (chans[ci].get_type() != Variant::DICTIONARY) {
							continue;
						}
						const Dictionary ch = chans[ci];
						const int si = static_cast<int>(ch.get("sampler", -1));
						if (si < 0 || si >= smp_list.size() || smp_list[si].get_type() != Variant::DICTIONARY) {
							continue;
						}
						const Dictionary smp = smp_list[si];
						const std::vector<float> ts = read_gltf_floats(accessors, buffer_views, p_bin,
								static_cast<int>(smp.get("input", -1)));
						if (!ts.empty() && ts.back() > 0.0f) {
							has_dur = true;
							break;
						}
					}
					if (has_dur) {
						picked = anim;
						break;
					}
				}
			}
			if (!picked.is_empty()) {
				active_anims = Array();
				active_anims.append(picked);
			}
		}
	}

	std::vector<SkinNodeTracks> tracks(static_cast<size_t>(n_nodes));
	double duration = 0.0;
	double spacing = std::numeric_limits<double>::infinity();
	for (int ai = 0; ai < active_anims.size(); ai++) {
		if (active_anims[ai].get_type() != Variant::DICTIONARY) {
			continue;
		}
		const Dictionary anim = active_anims[ai];
		const Array samplers = anim.get("samplers", Array());
		const Array chans = anim.get("channels", Array());
		double length = 0.0;
		struct TempChan {
			int node;
			String path;
			SkinTrack track;
		};
		std::vector<TempChan> parsed_chans;
		for (int ci = 0; ci < chans.size(); ci++) {
			if (chans[ci].get_type() != Variant::DICTIONARY) {
				continue;
			}
			const Dictionary ch = chans[ci];
			const Dictionary target = ch.get("target", Dictionary());
			if (!target.has("node")) {
				continue;
			}
			const int target_node = static_cast<int>(target["node"]);
			if (target_node < 0 || target_node >= n_nodes) {
				continue;
			}
			const int si = static_cast<int>(ch.get("sampler", -1));
			if (si < 0 || si >= samplers.size() || samplers[si].get_type() != Variant::DICTIONARY) {
				continue;
			}
			const Dictionary smp = samplers[si];
			std::vector<float> times = read_gltf_floats(accessors, buffer_views, p_bin,
					static_cast<int>(smp.get("input", -1)));
			if (times.empty()) {
				continue;
			}
			std::vector<float> values = read_gltf_floats(accessors, buffer_views, p_bin,
					static_cast<int>(smp.get("output", -1)));
			length = std::max(length, static_cast<double>(times.back()));
			for (size_t k = 1; k < times.size(); k++) {
				const double dt = static_cast<double>(times[k]) - static_cast<double>(times[k - 1]);
				if (dt > 1e-5) {
					spacing = std::min(spacing, dt);
				}
			}
			TempChan tc;
			tc.node = target_node;
			tc.path = target.get("path", "");
			tc.track.times = std::move(times);
			tc.track.values = std::move(values);
			tc.track.interp = parse_interp(smp.get("interpolation", "LINEAR"));
			tc.track.valid = true;
			parsed_chans.push_back(std::move(tc));
		}
		for (auto &tc : parsed_chans) {
			tc.track.length = length;
			SkinNodeTracks &nt = tracks[static_cast<size_t>(tc.node)];
			if (tc.path == "translation") {
				nt.translation = std::move(tc.track);
			} else if (tc.path == "rotation") {
				nt.rotation = std::move(tc.track);
			} else if (tc.path == "scale") {
				nt.scale = std::move(tc.track);
			}
		}
		duration = std::max(duration, length);
	}

	std::vector<int> joints;
	std::vector<Transform3D> inv_binds;
	Transform3D mesh_xform;
	if (!skins.is_empty() && skins[0].get_type() == Variant::DICTIONARY) {
		const Dictionary skin = skins[0];
		const Array raw_joints = skin.get("joints", Array());
		std::vector<float> m;
		if (skin.has("inverseBindMatrices")) {
			m = read_gltf_floats(accessors, buffer_views, p_bin, static_cast<int>(skin["inverseBindMatrices"]));
		}
		joints.reserve(static_cast<size_t>(raw_joints.size()));
		inv_binds.reserve(static_cast<size_t>(raw_joints.size()));
		for (int j = 0; j < raw_joints.size(); j++) {
			joints.push_back(static_cast<int>(raw_joints[j]));
			inv_binds.push_back(mat4_from_floats(m.data(), m.size(), static_cast<size_t>(j) * 16));
		}
		std::vector<Transform3D> tmp_cache(static_cast<size_t>(n_nodes));
		std::vector<uint8_t> tmp_has(static_cast<size_t>(n_nodes), 0);
		for (int i = 0; i < n_nodes; i++) {
			if (nodes[static_cast<size_t>(i)].has_skin && nodes[static_cast<size_t>(i)].has_mesh) {
				mesh_xform = global_node_xform(nodes, tracks, false, i, 0.0, tmp_cache, tmp_has);
				break;
			}
		}
	}
	const Transform3D unmesh = mesh_xform.affine_inverse();
	const bool animated = (duration >= 1.5 / SKIN_FPS) && !overlaps;

	auto animated_chain = [&](int idx) -> bool {
		int cur = idx;
		for (int step = 0; step < n_nodes + 1 && cur >= 0 && cur < n_nodes; step++) {
			const SkinNodeTracks &tr = tracks[static_cast<size_t>(cur)];
			if (tr.translation.valid || tr.rotation.valid || tr.scale.valid) {
				return true;
			}
			cur = nodes[static_cast<size_t>(cur)].parent;
		}
		return false;
	};

	Dictionary node_joints;
	std::vector<int> node_list;
	if (animated) {
		for (int i = 0; i < n_nodes; i++) {
			if (nodes[static_cast<size_t>(i)].has_mesh && !nodes[static_cast<size_t>(i)].has_skin && animated_chain(i)) {
				node_joints[i] = static_cast<int>(joints.size() + node_list.size());
				node_list.push_back(i);
			}
		}
	}
	if (joints.empty() && node_list.empty()) {
		return out;
	}

	std::vector<Transform3D> rest_cache(static_cast<size_t>(n_nodes));
	std::vector<uint8_t> rest_has(static_cast<size_t>(n_nodes), 0);
	Array rest;
	for (size_t j = 0; j < joints.size(); j++) {
		const Transform3D g = global_node_xform(nodes, tracks, overlaps, joints[j], 0.0, rest_cache, rest_has);
		rest.append(unmesh * g * inv_binds[j]);
	}
	PackedStringArray names;
	std::vector<int> joint_of(static_cast<size_t>(n_nodes), -1);
	for (size_t j = 0; j < joints.size(); j++) {
		const int jn = joints[j];
		if (jn >= 0 && jn < n_nodes) {
			joint_of[static_cast<size_t>(jn)] = static_cast<int>(j);
			names.append(nodes[static_cast<size_t>(jn)].name);
		} else {
			names.append(String());
		}
	}
	PackedInt32Array joint_parents;
	joint_parents.resize(static_cast<int64_t>(joints.size()));
	int32_t *jpp = joint_parents.ptrw();
	for (size_t j = 0; j < joints.size(); j++) {
		int up = -1;
		int cur = joints[j];
		for (int step = 0; step < n_nodes + 1 && cur >= 0 && cur < n_nodes; step++) {
			cur = nodes[static_cast<size_t>(cur)].parent;
			if (cur >= 0 && cur < n_nodes && joint_of[static_cast<size_t>(cur)] >= 0) {
				up = joint_of[static_cast<size_t>(cur)];
				break;
			}
		}
		jpp[j] = up;
	}
	Array binds_arr;
	for (const Transform3D &ib : inv_binds) {
		binds_arr.append(ib);
	}
	const int count = static_cast<int>(joints.size() + node_list.size());
	out[k_rest] = rest;
	out[k_node_joints] = node_joints;
	out[k_animated] = false;
	out[k_joints] = count;
	out[k_names] = names;
	out[k_binds] = binds_arr;
	out[k_joint_parents] = joint_parents;
	out[k_mesh_xform] = mesh_xform;
	if (!animated) {
		return out;
	}

	std::vector<Transform3D> node_rest;
	node_rest.reserve(node_list.size());
	for (int ni : node_list) {
		node_rest.push_back(global_node_xform(nodes, tracks, false, ni, 0.0, rest_cache, rest_has).affine_inverse());
	}
	const double fps = skin_frame_rate(spacing, p_old_anim);
	const int max_f = p_old_anim ? SKIN_OLD_MAX_FRAMES : SKIN_MAX_FRAMES;
	const int frames = clamp_i(static_cast<int>(std::ceil(duration * fps - 0.01)) + 1, 2, max_f);
	const int tex_w = count * 3;
	const int64_t image_bytes = static_cast<int64_t>(tex_w) * static_cast<int64_t>(frames) * 16;
	if (image_bytes > SKIN_MAX_BYTES) {
		return out; // (drawn still)
	}
	PackedByteArray img_bytes;
	img_bytes.resize(image_bytes);
	float *px = reinterpret_cast<float *>(img_bytes.ptrw());

	std::vector<Transform3D> first(static_cast<size_t>(count));
	PackedByteArray moving;
	moving.resize(count);
	uint8_t *mp = moving.ptrw();
	std::memset(mp, 0, static_cast<size_t>(count));

	std::vector<Transform3D> f_cache(static_cast<size_t>(n_nodes));
	std::vector<uint8_t> f_has(static_cast<size_t>(n_nodes), 0);

	for (int f = 0; f < frames; f++) {
		const double t = duration * static_cast<double>(f) / static_cast<double>(frames - 1);
		std::fill(f_has.begin(), f_has.end(), 0);
		const size_t row_off = static_cast<size_t>(f) * static_cast<size_t>(tex_w) * 4;
		for (int j = 0; j < count; j++) {
			Transform3D m;
			if (j < static_cast<int>(joints.size())) {
				m = global_node_xform(nodes, tracks, true, joints[static_cast<size_t>(j)], t, f_cache, f_has) *
						inv_binds[static_cast<size_t>(j)] * unmesh;
			} else {
				const size_t k = static_cast<size_t>(j - static_cast<int>(joints.size()));
				m = global_node_xform(nodes, tracks, true, node_list[k], t, f_cache, f_has) * node_rest[k];
			}
			for (int r = 0; r < 3; r++) {
				float *tp = px + row_off + static_cast<size_t>(j * 3 + r) * 4;
				tp[0] = static_cast<float>(m.basis.rows[r][0]);
				tp[1] = static_cast<float>(m.basis.rows[r][1]);
				tp[2] = static_cast<float>(m.basis.rows[r][2]);
				tp[3] = static_cast<float>(m.origin[r]);
			}
			if (f == 0) {
				first[static_cast<size_t>(j)] = m;
			} else if (mp[j] == 0 && !skin_same(m, first[static_cast<size_t>(j)])) {
				mp[j] = 1;
			}
		}
	}
	bool any = false;
	for (int j = 0; j < count; j++) {
		if (mp[j] == 1) {
			any = true;
			break;
		}
	}
	if (!any) {
		return out;
	}
	Ref<Image> image = Image::create_from_data(tex_w, frames, false, Image::FORMAT_RGBAF, img_bytes);
	out[k_animated] = true;
	out[k_frames] = frames;
	out[k_duration] = duration;
	out[k_fps] = fps;
	out[k_snap] = p_old_anim ? -2.0 : SKIN_SNAP;
	out[k_image] = image;
	out[k_moving] = moving;
	return out;
}

// --- model_textures.gd ---

int ModelAssetsNative::tex_source(const Variant &p_tex) const {
	if (p_tex.get_type() != Variant::DICTIONARY) {
		return -1;
	}
	const Dictionary td = p_tex;
	if (td.has("extensions") && td["extensions"].get_type() == Variant::DICTIONARY) {
		const Dictionary exts = td["extensions"];
		if (exts.has("EXT_texture_webp") && exts["EXT_texture_webp"].get_type() == Variant::DICTIONARY) {
			const Dictionary webp = exts["EXT_texture_webp"];
			if (webp.has("source")) {
				return static_cast<int>(webp["source"]);
			}
		}
	}
	return static_cast<int>(td.get("source", -1));
}

namespace {

/// Whether picture `pic` of `doc` is a part of the file's own binary chunk and names nothing else: the only pictures
/// read from it here. Godot's reader takes a `uri` before a view, and gltf_check counts what the reader takes.
bool in_own_chunk(const Dictionary &doc, const Dictionary &pic) {
	if (pic.has("uri") || !pic.has("bufferView")) {
		return false;
	}
	const Array buffers = doc.get("buffers", Array());
	if (!buffers.is_empty() && buffers[0].get_type() == Variant::DICTIONARY && Dictionary(buffers[0]).has("uri")) {
		return false;
	}
	const Array views = doc.get("bufferViews", Array());
	const int v = static_cast<int>(pic["bufferView"]);
	if (v < 0 || v >= views.size() || views[v].get_type() != Variant::DICTIONARY) {
		return false;
	}
	return static_cast<int>(Dictionary(views[v]).get("buffer", 0)) == 0;
}

} // namespace

bool ModelAssetsNative::tex_can_wire(const Dictionary &p_doc, int p_bin_at, bool p_webp_wire) const {
	if (p_doc.is_empty() || p_bin_at < 0) {
		return false;
	}
	const Array exts_used = p_doc.get("extensionsUsed", Array());
	for (int i = 0; i < exts_used.size(); i++) {
		const String e = exts_used[i];
		if (e == "KHR_materials_pbrSpecularGlossiness" || e == "KHR_texture_basisu" || e == "MSFT_texture_dds") {
			return false;
		}
		if (e == "EXT_texture_webp" && !p_webp_wire) {
			return false;
		}
	}
	const Array pictures = p_doc.get("images", Array());
	for (int i = 0; i < pictures.size(); i++) {
		if (pictures[i].get_type() != Variant::DICTIONARY) {
			return false;
		}
		const Dictionary pic = pictures[i];
		if (!in_own_chunk(p_doc, pic)) {
			return false;
		}
		const String mime = pic.get("mimeType", "");
		const bool ok_mime = (mime == "image/png" || mime == "image/jpeg" || (p_webp_wire && mime == "image/webp"));
		if (!ok_mime) {
			return false;
		}
	}
	const Array textures = p_doc.get("textures", Array());
	for (int i = 0; i < textures.size(); i++) {
		const int src = tex_source(textures[i]);
		if (src < 0 || src >= pictures.size()) {
			return false;
		}
	}
	return true;
}

Dictionary ModelAssetsNative::tex_parse_glb(const PackedByteArray &p_bytes) const {
	Dictionary out;
	const int64_t sz = p_bytes.size();
	if (sz < 20) {
		return out;
	}
	const uint8_t *bp = p_bytes.ptr();
	if (read_u32_le(bp) != 0x46546C67u) {
		return out;
	}
	const uint32_t json_len = read_u32_le(bp + 12);
	if (20 + static_cast<int64_t>(json_len) > sz) {
		return out;
	}
	const String json_str = String::utf8(reinterpret_cast<const char *>(bp + 20), static_cast<int>(json_len));
	const Variant doc_v = JSON::parse_string(json_str);
	if (doc_v.get_type() != Variant::DICTIONARY) {
		return out;
	}
	const int64_t at = 20 + static_cast<int64_t>(json_len);
	int64_t bin_at = -1;
	int64_t bin_len = 0;
	if (at + 8 <= sz) {
		const int64_t raw_blen = static_cast<int64_t>(read_u32_le(bp + at));
		bin_len = std::min(raw_blen, sz - at - 8);
		bin_at = at + 8;
	}
	out[k_bytes] = p_bytes;
	out[k_doc] = doc_v;
	out[k_bin_at] = static_cast<int>(bin_at);
	out[k_bin_len] = static_cast<int>(bin_len);
	return out;
}

Dictionary ModelAssetsNative::gltf_check(const Dictionary &p_doc, const PackedByteArray &p_bytes, int64_t p_bin_at, int64_t p_bin_len) const {
	return zenith::gltf_check(p_doc, p_bytes, p_bin_at, p_bin_len);
}

Dictionary ModelAssetsNative::tex_extract_glb_images(const Dictionary &p_doc, const PackedByteArray &p_bytes,
		int p_bin_at, bool p_with_pictures) const {
	Dictionary out;
	Dictionary nearest;
	Array factors;
	Dictionary images;

	const Array mats = p_doc.get("materials", Array());
	for (int i = 0; i < mats.size(); i++) {
		if (mats[i].get_type() == Variant::DICTIONARY) {
			const Dictionary md = mats[i];
			factors.append(md.get("emissiveFactor", Variant()));
		} else {
			factors.append(Variant());
		}
	}
	if (p_with_pictures && p_bin_at >= 0) {
		const Array samplers = p_doc.get("samplers", Array());
		const Array textures = p_doc.get("textures", Array());
		for (int i = 0; i < textures.size(); i++) {
			const int src = tex_source(textures[i]);
			if (src < 0 || textures[i].get_type() != Variant::DICTIONARY) {
				continue;
			}
			const Dictionary td = textures[i];
			if (!td.has("sampler")) {
				continue;
			}
			const int si = static_cast<int>(td["sampler"]);
			if (si >= 0 && si < samplers.size() && samplers[si].get_type() == Variant::DICTIONARY) {
				const Dictionary sd = samplers[si];
				const int mag = static_cast<int>(sd.get("magFilter", 0));
				if (mag == 9728 || mag == 9984 || mag == 9986) {
					nearest[src] = true;
				}
			}
		}
		const Array views = p_doc.get("bufferViews", Array());
		const Array pictures = p_doc.get("images", Array());
		const int64_t bsz = p_bytes.size();
		for (int src = 0; src < pictures.size(); src++) {
			if (pictures[src].get_type() != Variant::DICTIONARY) {
				continue;
			}
			const Dictionary pic = pictures[src];
			if (!in_own_chunk(p_doc, pic)) {
				continue;
			}
			const int bv_idx = static_cast<int>(pic["bufferView"]);
			const Dictionary view = views[bv_idx];
			const int64_t start = static_cast<int64_t>(p_bin_at) + static_cast<int64_t>(view.get("byteOffset", 0));
			const int64_t blen = static_cast<int64_t>(view.get("byteLength", 0));
			if (start < 0 || blen < 0 || start + blen > bsz) {
				continue;
			}
			Array entry;
			entry.append(p_bytes.slice(start, start + blen));
			entry.append(static_cast<String>(pic.get("mimeType", "")));
			images[src] = entry;
		}
	}
	out[k_nearest] = nearest;
	out[k_factors] = factors;
	out[k_images] = images;
	return out;
}

Array ModelAssetsNative::tex_pixel_counts(const Ref<Image> &p_img) const {
	Array out;
	if (p_img.is_null() || p_img->is_empty()) {
		out.append(1.0);
		out.append(false);
		return out;
	}
	const int64_t pixels = static_cast<int64_t>(p_img->get_width()) * static_cast<int64_t>(p_img->get_height());
	if (pixels <= 0) {
		out.append(1.0);
		out.append(false);
		return out;
	}
	Ref<Image> src = p_img;
	Image::Format fmt = src->get_format();
	if (fmt != Image::FORMAT_RGBA8 && fmt != Image::FORMAT_RGB8) {
		Ref<Image> copy = src->duplicate();
		if (copy.is_null() || copy->is_empty()) {
			out.append(1.0);
			out.append(false);
			return out;
		}
		if (copy->is_compressed()) {
			copy->decompress();
		}
		copy->convert(Image::FORMAT_RGBA8);
		src = copy;
		fmt = Image::FORMAT_RGBA8;
	}
	const PackedByteArray data = src->get_data();
	const uint8_t *bp = data.ptr();
	if (fmt == Image::FORMAT_RGB8) {
		const int64_t n = std::min(pixels, data.size() / 3);
		bool all_black = true;
		for (int64_t i = 0; i < n; i++) {
			if ((bp[i * 3] | bp[i * 3 + 1] | bp[i * 3 + 2]) != 0) {
				all_black = false;
				break;
			}
		}
		out.append(1.0);
		out.append(all_black);
		return out;
	}
	const int64_t n = std::min(pixels, data.size() / 4);
	int64_t opaque = 0;
	bool all_black = true;
	for (int64_t i = 0; i < n; i++) {
		const size_t o = static_cast<size_t>(i) * 4;
		if (bp[o + 3] == 255) {
			opaque++;
		}
		if ((bp[o] | bp[o + 1] | bp[o + 2]) != 0) {
			all_black = false;
		}
	}
	const double share = clamp_d(static_cast<double>(opaque) / static_cast<double>(std::max<int64_t>(n, 1)), 0.0, 1.0);
	out.append(share);
	out.append(all_black);
	return out;
}

int64_t ModelAssetsNative::tex_mip_bytes(int p_w, int p_h, int p_bpp) const {
	if (p_w <= 0 || p_h <= 0 || p_bpp <= 0) {
		return 0;
	}
	int64_t w = p_w;
	int64_t h = p_h;
	int64_t total = 0;
	while (true) {
		total += w * h * p_bpp;
		if (w == 1 && h == 1) {
			return total;
		}
		w = std::max<int64_t>(w >> 1, 1);
		h = std::max<int64_t>(h >> 1, 1);
	}
}

Ref<Image> ModelAssetsNative::tex_make_small_rgba8(const Ref<Image> &p_img, int p_size) const {
	if (p_img.is_null() || p_img->is_empty() || p_size <= 0) {
		return Ref<Image>();
	}
	Ref<Image> small = p_img->duplicate();
	if (small.is_null() || small->is_empty()) {
		return Ref<Image>();
	}
	if (small->is_compressed()) {
		if (small->decompress() != OK) {
			return Ref<Image>();
		}
	}
	if (small->get_format() != Image::FORMAT_RGBA8) {
		small->convert(Image::FORMAT_RGBA8);
	}
	if (small->get_width() != p_size || small->get_height() != p_size) {
		small->resize(p_size, p_size, Image::INTERPOLATE_BILINEAR);
	}
	return small;
}

Rect2i ModelAssetsNative::tex_alpha_bounds_rgba8(const Ref<Image> &p_img, int p_alpha_threshold) const {
	if (p_img.is_null() || p_img->is_empty()) {
		return Rect2i();
	}
	Ref<Image> src = p_img;
	if (src->is_compressed() || src->get_format() != Image::FORMAT_RGBA8) {
		Ref<Image> copy = src->duplicate();
		if (copy.is_null() || copy->is_empty()) {
			return Rect2i();
		}
		if (copy->is_compressed() && copy->decompress() != OK) {
			return Rect2i();
		}
		if (copy->get_format() != Image::FORMAT_RGBA8) {
			copy->convert(Image::FORMAT_RGBA8);
		}
		src = copy;
	}
	const int w = src->get_width();
	const int h = src->get_height();
	const PackedByteArray data = src->get_data();
	if (data.size() < static_cast<int64_t>(w) * static_cast<int64_t>(h) * 4) {
		return Rect2i();
	}
	const uint8_t *bp = data.ptr();
	int min_x = w, min_y = h, max_x = -1, max_y = -1;
	for (int y = 0; y < h; y++) {
		for (int x = 0; x < w; x++) {
			const size_t o = (static_cast<size_t>(y) * static_cast<size_t>(w) + static_cast<size_t>(x)) * 4;
			if (static_cast<int>(bp[o + 3]) >= p_alpha_threshold) {
				min_x = std::min(min_x, x);
				min_y = std::min(min_y, y);
				max_x = std::max(max_x, x);
				max_y = std::max(max_y, y);
			}
		}
	}
	if (max_x < min_x || max_y < min_y) {
		return Rect2i();
	}
	return Rect2i(min_x, min_y, max_x - min_x + 1, max_y - min_y + 1);
}

// --- belt_lods.gd ---

Array ModelAssetsNative::belt_lod_build(const String &p_kind, bool p_mid, const AABB &p_box, const Array &p_surfaces,
		const Array &p_belt_rows) const {
	Array out;
	const int sc = p_surfaces.size();
	if (sc <= 0) {
		return out;
	}
	LodContext ctx;
	ctx.box = p_box;
	ctx.surfaces.resize(static_cast<size_t>(sc));
	for (int s = 0; s < sc; s++) {
		LodSurfaceData &sd = ctx.surfaces[static_cast<size_t>(s)];
		if (p_surfaces[s].get_type() != Variant::ARRAY) {
			continue;
		}
		sd.src = p_surfaces[s];
		if (sd.src.size() < Mesh::ARRAY_MAX || sd.src[Mesh::ARRAY_VERTEX].get_type() != Variant::PACKED_VECTOR3_ARRAY) {
			continue;
		}
		sd.verts = sd.src[Mesh::ARRAY_VERTEX];
		const int vn = static_cast<int>(sd.verts.size());
		if (sd.src[Mesh::ARRAY_NORMAL].get_type() == Variant::PACKED_VECTOR3_ARRAY) {
			sd.normals = sd.src[Mesh::ARRAY_NORMAL];
			sd.has_normals = (sd.normals.size() == vn);
		}
		if (sd.src[Mesh::ARRAY_COLOR].get_type() == Variant::PACKED_COLOR_ARRAY) {
			sd.colors = sd.src[Mesh::ARRAY_COLOR];
			sd.has_colors = (sd.colors.size() == vn);
		}
		if (sd.src[Mesh::ARRAY_TEX_UV].get_type() == Variant::PACKED_VECTOR2_ARRAY) {
			sd.uvs = sd.src[Mesh::ARRAY_TEX_UV];
			sd.has_uv = (sd.uvs.size() == vn);
		}
		extract_custom2_rows(sd.src, vn, sd.rows);
		if (s < p_belt_rows.size() && p_belt_rows[s].get_type() == Variant::ARRAY) {
			const Array br = p_belt_rows[s];
			sd.belt_rows.resize(static_cast<size_t>(br.size()), 0);
			for (int r = 0; r < br.size(); r++) {
				sd.belt_rows[static_cast<size_t>(r)] = static_cast<bool>(br[r]) ? 1 : 0;
			}
		}

		// Index upward-facing triangles
		PackedInt32Array idx;
		bool has_idx = false;
		if (sd.src[Mesh::ARRAY_INDEX].get_type() == Variant::PACKED_INT32_ARRAY) {
			idx = sd.src[Mesh::ARRAY_INDEX];
			has_idx = !idx.is_empty();
		}
		const int count = has_idx ? static_cast<int>(idx.size()) : vn;
		const Vector3 *vp = sd.verts.ptr();
		const int32_t *ip = has_idx ? idx.ptr() : nullptr;
		const Vector2 *uvp = sd.has_uv ? sd.uvs.ptr() : nullptr;
		const float sx = std::max(ctx.box.size.x, 0.001f);
		const float sz = std::max(ctx.box.size.z, 0.001f);
		for (int t = 0; t <= count - 3; t += 3) {
			const int ia = has_idx ? ip[t] : t;
			const int ib = has_idx ? ip[t + 1] : t + 1;
			const int ic = has_idx ? ip[t + 2] : t + 2;
			if (ia < 0 || ia >= vn || ib < 0 || ib >= vn || ic < 0 || ic >= vn) {
				continue;
			}
			const Vector3 &a = vp[ia];
			const Vector3 &b = vp[ib];
			const Vector3 &c = vp[ic];
			if (std::fabs((b - a).cross(c - a).y) < 1e-7f) {
				continue;
			}
			const int row = sd.rows.empty() ? 0 : static_cast<int>(sd.rows[static_cast<size_t>(ia)]);
			const int ti = static_cast<int>(ctx.tris.size());
			LodTri tri;
			tri.a = a;
			tri.b = b;
			tri.c = c;
			tri.s = s;
			tri.row = row;
			tri.has_uv = sd.has_uv;
			if (sd.has_uv) {
				tri.uva = uvp[ia];
				tri.uvb = uvp[ib];
				tri.uvc = uvp[ic];
			}
			ctx.tris.push_back(tri);
			const float lox = std::min(a.x, std::min(b.x, c.x));
			const float loz = std::min(a.z, std::min(b.z, c.z));
			const float hix = std::max(a.x, std::max(b.x, c.x));
			const float hiz = std::max(a.z, std::max(b.z, c.z));
			const int u0 = clamp_i(static_cast<int>((lox - ctx.box.position.x) / sx * LOD_BUCKETS), 0, LOD_BUCKETS - 1);
			const int u1 = clamp_i(static_cast<int>((hix - ctx.box.position.x) / sx * LOD_BUCKETS), 0, LOD_BUCKETS - 1);
			const int v0 = clamp_i(static_cast<int>((loz - ctx.box.position.z) / sz * LOD_BUCKETS), 0, LOD_BUCKETS - 1);
			const int v1 = clamp_i(static_cast<int>((hiz - ctx.box.position.z) / sz * LOD_BUCKETS), 0, LOD_BUCKETS - 1);
			for (int u = u0; u <= u1; u++) {
				for (int v = v0; v <= v1; v++) {
					ctx.buckets[u * LOD_BUCKETS + v].push_back(ti);
				}
			}
		}
	}

	const LodGrid grid = make_lod_grid(ctx, p_kind, p_mid);
	std::vector<LodCell> cells(static_cast<size_t>(grid.nx) * static_cast<size_t>(grid.nz));
	for (int i = 0; i < grid.nx; i++) {
		for (int j = 0; j < grid.nz; j++) {
			cells[static_cast<size_t>(i) * static_cast<size_t>(grid.nz) + static_cast<size_t>(j)] =
					ctx.sample_cell(grid.at(i, j), grid.at(i + 1, j), grid.at(i + 1, j + 1), grid.at(i, j + 1));
		}
	}

	std::vector<LodBuilder> builders;
	builders.reserve(static_cast<size_t>(sc));
	for (int s = 0; s < sc; s++) {
		builders.emplace_back(ctx.surfaces[static_cast<size_t>(s)]);
	}

	const Vector3 UP(0.0f, 1.0f, 0.0f);
	if (!p_mid) {
		for (int i = 0; i < grid.nx; i++) {
			for (int j = 0; j < grid.nz; j++) {
				const LodCell &cell = cells[static_cast<size_t>(i) * static_cast<size_t>(grid.nz) + static_cast<size_t>(j)];
				if (!cell.valid) {
					continue;
				}
				LodBuilder &b = builders[static_cast<size_t>(cell.s)];
				const Vector2 &p00 = grid.at(i, j);
				const Vector2 &p10 = grid.at(i + 1, j);
				const Vector2 &p11 = grid.at(i + 1, j + 1);
				const Vector2 &p01 = grid.at(i, j + 1);
				b.quad(v3_xz(p00, cell.h), v3_xz(p10, cell.h), v3_xz(p11, cell.h), v3_xz(p01, cell.h), UP, cell.row);
				const Vector2 mid = (p00 + p10 + p11 + p01) * 0.25f;
				emit_flat_wall(b, cell, p00, p01, mid, cells, grid.nx, grid.nz, i - 1, j);
				emit_flat_wall(b, cell, p10, p11, mid, cells, grid.nx, grid.nz, i + 1, j);
				if (grid.walls_along || j > 0) {
					emit_flat_wall(b, cell, p00, p10, mid, cells, grid.nx, grid.nz, i, j - 1);
				}
				if (grid.walls_along || j < grid.nz - 1) {
					emit_flat_wall(b, cell, p01, p11, mid, cells, grid.nx, grid.nz, i, j + 1);
				}
			}
		}
	} else {
		for (int i = 0; i < grid.nx; i++) {
			for (int j = 0; j < grid.nz; j++) {
				const LodCell &cell = cells[static_cast<size_t>(i) * static_cast<size_t>(grid.nz) + static_cast<size_t>(j)];
				if (!cell.valid) {
					continue;
				}
				LodBuilder &b = builders[static_cast<size_t>(cell.s)];
				const Vector2 &p00 = grid.at(i, j);
				const Vector2 &p10 = grid.at(i + 1, j);
				const Vector2 &p11 = grid.at(i + 1, j + 1);
				const Vector2 &p01 = grid.at(i, j + 1);
				const LodCornerVal c00 = ctx.corner_sample(i, j, cell.s, cell.row, p00, cell.h, cells, grid.nx, grid.nz);
				const LodCornerVal c10 = ctx.corner_sample(i + 1, j, cell.s, cell.row, p10, cell.h, cells, grid.nx, grid.nz);
				const LodCornerVal c11 = ctx.corner_sample(i + 1, j + 1, cell.s, cell.row, p11, cell.h, cells, grid.nx, grid.nz);
				const LodCornerVal c01 = ctx.corner_sample(i, j + 1, cell.s, cell.row, p01, cell.h, cells, grid.nx, grid.nz);
				const Vector3 v00 = v3_xz(p00, c00.h);
				const Vector3 v10 = v3_xz(p10, c10.h);
				const Vector3 v11 = v3_xz(p11, c11.h);
				const Vector3 v01 = v3_xz(p01, c01.h);
				Vector3 n = (v10 - v00).cross(v01 - v00).normalized();
				if (n.length_squared() < 0.5f) {
					n = UP;
				} else if (n.y < 0.0f) {
					n = -n;
				}
				const Vector2 uvs_in[4] = { c00.uv, c10.uv, c11.uv, c01.uv };
				const uint8_t uv_valid[4] = {
					c00.has_uv ? uint8_t(1) : uint8_t(0),
					c10.has_uv ? uint8_t(1) : uint8_t(0),
					c11.has_uv ? uint8_t(1) : uint8_t(0),
					c01.has_uv ? uint8_t(1) : uint8_t(0)
				};
				b.quad(v00, v10, v11, v01, n, cell.row, uvs_in, uv_valid);
				const Vector2 mid = (p00 + p10 + p11 + p01) * 0.25f;
				emit_mid_wall(ctx, b, cell, p00, p01, mid, c00.h, c01.h, i, j, i, j + 1, cells, grid.nx, grid.nz, i - 1, j);
				emit_mid_wall(ctx, b, cell, p10, p11, mid, c10.h, c11.h, i + 1, j, i + 1, j + 1, cells, grid.nx, grid.nz, i + 1, j);
				if (grid.walls_along || j > 0) {
					emit_mid_wall(ctx, b, cell, p00, p10, mid, c00.h, c10.h, i, j, i + 1, j, cells, grid.nx, grid.nz, i, j - 1);
				}
				if (grid.walls_along || j < grid.nz - 1) {
					emit_mid_wall(ctx, b, cell, p01, p11, mid, c01.h, c11.h, i, j + 1, i + 1, j + 1, cells, grid.nx, grid.nz, i, j + 1);
				}
			}
		}
	}

	for (int s = 0; s < sc; s++) {
		out.append(builders[static_cast<size_t>(s)].finish_arrays());
	}
	return out;
}

// --- belt_caps.gd ---

Dictionary ModelAssetsNative::belt_cap_arrays(const Array &p_arrays, bool p_collect_log) const {
	Dictionary res;
	res[k_count] = 0;
	if (p_arrays.size() < Mesh::ARRAY_MAX || p_arrays[Mesh::ARRAY_VERTEX].get_type() != Variant::PACKED_VECTOR3_ARRAY) {
		return res;
	}
	const PackedVector3Array verts = p_arrays[Mesh::ARRAY_VERTEX];
	const int count = static_cast<int>(verts.size());
	if (count < 3) {
		return res;
	}
	PackedInt32Array idx;
	if (p_arrays[Mesh::ARRAY_INDEX].get_type() == Variant::PACKED_INT32_ARRAY &&
			!static_cast<PackedInt32Array>(p_arrays[Mesh::ARRAY_INDEX]).is_empty()) {
		idx = p_arrays[Mesh::ARRAY_INDEX];
	} else {
		idx.resize(count);
		int32_t *ip = idx.ptrw();
		for (int i = 0; i < count; i++) {
			ip[i] = i;
		}
	}
	const Vector3 *vp = verts.ptr();
	const int32_t *ip = idx.ptr();
	const int idx_sz = static_cast<int>(idx.size());

	// Weld by position.
	std::vector<int> weld(static_cast<size_t>(count), 0);
	std::unordered_map<WeldKey, int, WeldKeyHash> at;
	std::vector<Vector3> corner;
	at.reserve(static_cast<size_t>(count));
	for (int v = 0; v < count; v++) {
		const Vector3 &p = vp[v];
		if (!std::isfinite(p.x) || !std::isfinite(p.y) || !std::isfinite(p.z)) {
			return res;
		}
		const WeldKey key{
			static_cast<int64_t>(std::llround(p.x / CAP_WELD)),
			static_cast<int64_t>(std::llround(p.y / CAP_WELD)),
			static_cast<int64_t>(std::llround(p.z / CAP_WELD))
		};
		auto it = at.find(key);
		if (it == at.end()) {
			const int w = static_cast<int>(corner.size());
			at.emplace(key, w);
			corner.push_back(p);
			weld[static_cast<size_t>(v)] = w;
		} else {
			weld[static_cast<size_t>(v)] = it->second;
		}
	}

	struct EdgeFirst {
		int a, b, va, vb, t;
	};
	std::unordered_map<uint64_t, int> uses;
	std::unordered_map<uint64_t, EdgeFirst> first;
	std::vector<uint64_t> edge_order;
	for (int t = 0; t <= idx_sz - 3; t += 3) {
		for (int k = 0; k < 3; k++) {
			const int va = ip[t + k];
			const int vb = ip[t + (k + 1) % 3];
			if (va < 0 || va >= count || vb < 0 || vb >= count) {
				return res;
			}
			const int a = weld[static_cast<size_t>(va)];
			const int b = weld[static_cast<size_t>(vb)];
			if (a == b) {
				continue;
			}
			const uint64_t ek = edge_key_u64(a, b);
			auto uit = uses.find(ek);
			if (uit == uses.end()) {
				uses.emplace(ek, 1);
				first.emplace(ek, EdgeFirst{ a, b, va, vb, t });
				edge_order.push_back(ek);
			} else {
				uit->second += 1;
			}
		}
	}

	struct NextStep {
		int a, vb, va, t;
	};
	std::unordered_map<int, NextStep> next;
	std::unordered_set<int> forked;
	std::vector<int> next_order;
	for (uint64_t ek : edge_order) {
		if (uses[ek] != 1) {
			continue;
		}
		const EdgeFirst &f = first[ek];
		if (next.find(f.b) != next.end()) {
			forked.insert(f.b);
		} else {
			next_order.push_back(f.b);
		}
		next[f.b] = NextStep{ f.a, f.vb, f.va, f.t };
	}
	if (next.empty()) {
		return res;
	}

	bool has_normals = false;
	PackedVector3Array normals;
	if (p_arrays[Mesh::ARRAY_NORMAL].get_type() == Variant::PACKED_VECTOR3_ARRAY) {
		normals = p_arrays[Mesh::ARRAY_NORMAL];
		has_normals = (normals.size() == count);
	}
	const Vector3 *np = has_normals ? normals.ptr() : nullptr;

	std::unordered_set<int> seen;
	struct CapSpec {
		std::vector<int> src;
		Vector3 normal;
	};
	std::vector<CapSpec> caps;
	PackedStringArray log_lines;

	for (int start : next_order) {
		if (seen.find(start) != seen.end()) {
			continue;
		}
		std::vector<int> loop;
		std::vector<int> src;
		std::vector<int> tris;
		int cur = start;
		bool closed = false;
		while (static_cast<int>(loop.size()) <= CAP_MAX_CORNERS + 1) {
			auto nit = next.find(cur);
			if (seen.find(cur) != seen.end() || forked.find(cur) != forked.end() || nit == next.end()) {
				closed = (cur == start && !loop.empty());
				break;
			}
			seen.insert(cur);
			const NextStep &step = nit->second;
			loop.push_back(cur);
			src.push_back(step.vb);
			tris.push_back(step.t);
			cur = step.a;
		}
		if (p_collect_log && !loop.empty()) {
			Vector3 lo = corner[static_cast<size_t>(loop[0])];
			Vector3 hi = lo;
			for (int w : loop) {
				lo = lo.min(corner[static_cast<size_t>(w)]);
				hi = hi.max(corner[static_cast<size_t>(w)]);
			}
			log_lines.append(String("loop of ") + String::num_int64(static_cast<int64_t>(loop.size())) +
					(closed ? String("") : String(" (open)")) + String(", from ") + String(lo) + String(" to ") + String(hi));
		}
		if (!closed || loop.size() < 3 || static_cast<int>(loop.size()) > CAP_MAX_CORNERS) {
			continue;
		}
		const Vector3 normal = loop_newell_normal(corner, loop);
		if (normal == Vector3(0.0f, 0.0f, 0.0f) || std::fabs(normal.y) >= CAP_UPRIGHT ||
				!loop_small_flat(corner, loop, normal)) {
			continue;
		}
		bool stands = true;
		float facing = 0.0f;
		float worst = 0.0f;
		for (int t : tris) {
			const Vector3 fn = (vp[ip[t + 1]] - vp[ip[t]]).cross(vp[ip[t + 2]] - vp[ip[t]]);
			if (fn.length_squared() < 1e-14f) {
				continue;
			}
			const Vector3 fnn = fn.normalized();
			const float d = std::fabs(fnn.dot(normal));
			worst = std::max(worst, d);
			if (d >= CAP_ACROSS) {
				stands = false;
			}
			if (np != nullptr) {
				facing += fnn.dot(np[ip[t]] + np[ip[t + 1]] + np[ip[t + 2]]);
			}
		}
		if (p_collect_log) {
			log_lines.append(String("   normal ") + String(normal) + String(", faces across: ") +
					(stands ? String("true") : String("false")) + String(" (") + String::num(worst, 3) + String(")"));
		}
		if (stands) {
			caps.push_back(CapSpec{ std::move(src), normal * (facing > 0.0f ? 1.0f : -1.0f) });
		}
	}

	if (p_collect_log) {
		res[k_log] = log_lines;
	}
	if (caps.empty()) {
		return res;
	}

	std::vector<int32_t> order;
	std::vector<Vector3> new_normals;
	PackedInt32Array out_idx = idx;
	for (const CapSpec &c : caps) {
		const int base = count + static_cast<int>(order.size());
		for (int v : c.src) {
			order.push_back(v);
			new_normals.push_back(c.normal);
		}
		const int sn = static_cast<int>(c.src.size());
		for (int i = 1; i < sn - 1; i++) {
			out_idx.append(base);
			out_idx.append(base + i);
			out_idx.append(base + i + 1);
		}
	}

	const int added = static_cast<int>(order.size());
	const int new_count = count + added;
	std::vector<int32_t> full_picks(static_cast<size_t>(new_count));
	for (int i = 0; i < count; i++) {
		full_picks[static_cast<size_t>(i)] = i;
	}
	for (int i = 0; i < added; i++) {
		full_picks[static_cast<size_t>(count + i)] = order[static_cast<size_t>(i)];
	}

	Array out_arrays = p_arrays.duplicate();
	for (int type = 0; type < Mesh::ARRAY_MAX; type++) {
		if (type == Mesh::ARRAY_INDEX) {
			continue;
		}
		const Variant &data = out_arrays[type];
		if (data.get_type() == Variant::NIL) {
			continue;
		}
		out_arrays[type] = remap_vertex_attribute(data, full_picks.data(), new_count, count);
	}
	if (out_arrays[Mesh::ARRAY_NORMAL].get_type() == Variant::PACKED_VECTOR3_ARRAY) {
		PackedVector3Array nn = out_arrays[Mesh::ARRAY_NORMAL];
		if (nn.size() >= new_count) {
			Vector3 *nnp = nn.ptrw();
			for (int i = 0; i < added; i++) {
				nnp[count + i] = new_normals[static_cast<size_t>(i)];
			}
			out_arrays[Mesh::ARRAY_NORMAL] = nn;
		}
	}
	if (out_arrays[Mesh::ARRAY_TANGENT].get_type() == Variant::PACKED_FLOAT32_ARRAY) {
		PackedFloat32Array tn = out_arrays[Mesh::ARRAY_TANGENT];
		if (tn.size() >= static_cast<int64_t>(new_count) * 4) {
			float *tnp = tn.ptrw();
			for (int i = 0; i < added; i++) {
				const Vector3 &nrm = new_normals[static_cast<size_t>(i)];
				const Vector3 ref = (std::fabs(nrm.y) < 0.9f) ? Vector3(0.0f, 1.0f, 0.0f) : Vector3(1.0f, 0.0f, 0.0f);
				const Vector3 tan = nrm.cross(ref).normalized();
				const size_t base_t = static_cast<size_t>(count + i) * 4;
				tnp[base_t] = tan.x;
				tnp[base_t + 1] = tan.y;
				tnp[base_t + 2] = tan.z;
				tnp[base_t + 3] = 1.0f;
			}
			out_arrays[Mesh::ARRAY_TANGENT] = tn;
		}
	}
	out_arrays[Mesh::ARRAY_INDEX] = out_idx;

	res[k_count] = static_cast<int>(caps.size());
	res[k_arrays] = out_arrays;
	return res;
}

// --- belt_return.gd ---

Vector2 ModelAssetsNative::belt_return_uv_fit(const Array &p_arrays, int p_shape, bool p_runs_east) const {
	if (p_arrays.size() <= Mesh::ARRAY_TEX_UV ||
			p_arrays[Mesh::ARRAY_VERTEX].get_type() != Variant::PACKED_VECTOR3_ARRAY ||
			p_arrays[Mesh::ARRAY_TEX_UV].get_type() != Variant::PACKED_VECTOR2_ARRAY) {
		return Vector2();
	}
	const PackedVector3Array verts = p_arrays[Mesh::ARRAY_VERTEX];
	const PackedVector2Array uvs = p_arrays[Mesh::ARRAY_TEX_UV];
	const int vn = static_cast<int>(verts.size());
	if (vn == 0 || uvs.size() != vn) {
		return Vector2();
	}
	std::vector<int> top;
	if (p_arrays[Mesh::ARRAY_NORMAL].get_type() == Variant::PACKED_VECTOR3_ARRAY) {
		const PackedVector3Array normals = p_arrays[Mesh::ARRAY_NORMAL];
		if (normals.size() == vn) {
			const Vector3 *np = normals.ptr();
			for (int v = 0; v < vn; v++) {
				if (np[v].y > RET_UP) {
					top.push_back(v);
				}
			}
		}
	}
	if (top.size() < 3) {
		top.clear();
		top.reserve(static_cast<size_t>(vn));
		for (int v = 0; v < vn; v++) {
			top.push_back(v);
		}
	}
	const Vector3 *vp = verts.ptr();
	const Vector2 *uvp = uvs.ptr();
	const double n = static_cast<double>(top.size());
	double ms = 0.0;
	double mux = 0.0;
	double muy = 0.0;
	std::vector<double> ss;
	ss.reserve(top.size());
	const double side = (p_shape == 1) ? 1.0 : -1.0;
	for (int v : top) {
		const Vector3 &p = vp[v];
		double along = p_runs_east ? static_cast<double>(p.x) : static_cast<double>(-p.z);
		if (p_shape > 0) {
			const double dx = static_cast<double>(p.x) + 0.5 * side;
			const double dy = static_cast<double>(p.z) + 0.5;
			along = std::atan2(-dy, dx * side) / (PI_D * 0.5) + 0.5;
		}
		ss.push_back(along);
		ms += along;
		mux += static_cast<double>(uvp[v].x);
		muy += static_cast<double>(uvp[v].y);
	}
	ms /= n;
	mux /= n;
	muy /= n;
	double var_s = 0.0;
	double cov_x = 0.0;
	double cov_y = 0.0;
	for (size_t k = 0; k < top.size(); k++) {
		const double ds = ss[k] - ms;
		var_s += ds * ds;
		const Vector2 &uv = uvp[top[k]];
		cov_x += ds * (static_cast<double>(uv.x) - mux);
		cov_y += ds * (static_cast<double>(uv.y) - muy);
	}
	if (var_s > 1e-6) {
		return Vector2(static_cast<real_t>(cov_x / var_s), static_cast<real_t>(cov_y / var_s));
	}
	return Vector2();
}

Vector4 ModelAssetsNative::belt_return_cover(const Array &p_arrays, int p_shape) const {
	if (p_arrays.size() <= Mesh::ARRAY_NORMAL ||
			p_arrays[Mesh::ARRAY_VERTEX].get_type() != Variant::PACKED_VECTOR3_ARRAY ||
			p_arrays[Mesh::ARRAY_NORMAL].get_type() != Variant::PACKED_VECTOR3_ARRAY) {
		return Vector4();
	}
	const PackedVector3Array verts = p_arrays[Mesh::ARRAY_VERTEX];
	const PackedVector3Array normals = p_arrays[Mesh::ARRAY_NORMAL];
	const int vn = static_cast<int>(verts.size());
	if (vn == 0 || normals.size() != vn) {
		return Vector4();
	}
	const Vector3 *vp = verts.ptr();
	const Vector3 *np = normals.ptr();
	float low = std::numeric_limits<float>::infinity();
	float lo = std::numeric_limits<float>::infinity();
	float hi = -std::numeric_limits<float>::infinity();
	const float side = (p_shape == 1) ? 1.0f : -1.0f;
	for (int v = 0; v < vn; v++) {
		if (np[v].y <= RET_UP) {
			continue;
		}
		const Vector3 &p = vp[v];
		low = std::min(low, p.y);
		float lat = std::fabs(p.x);
		if (p_shape > 0) {
			lat = (Vector2(p.x, p.z) - Vector2(-0.5f * side, -0.5f)).length();
		}
		lo = std::min(lo, lat);
		hi = std::max(hi, lat);
	}
	if (std::isinf(low)) {
		return Vector4();
	}
	if (p_shape == 0) {
		lo = 0.0f;
	}
	return Vector4(low, lo, hi, 1.0f);
}

Variant ModelAssetsNative::belt_return_build(const Array &p_arrays, int p_shape) const {
	if (p_arrays.size() < Mesh::ARRAY_MAX ||
			p_arrays[Mesh::ARRAY_VERTEX].get_type() != Variant::PACKED_VECTOR3_ARRAY ||
			p_arrays[Mesh::ARRAY_NORMAL].get_type() != Variant::PACKED_VECTOR3_ARRAY) {
		return Variant();
	}
	const PackedVector3Array verts = p_arrays[Mesh::ARRAY_VERTEX];
	const PackedVector3Array normals = p_arrays[Mesh::ARRAY_NORMAL];
	const int vn = static_cast<int>(verts.size());
	if (vn == 0 || normals.size() != vn) {
		return Variant();
	}
	PackedInt32Array idx;
	if (p_arrays[Mesh::ARRAY_INDEX].get_type() == Variant::PACKED_INT32_ARRAY &&
			!static_cast<PackedInt32Array>(p_arrays[Mesh::ARRAY_INDEX]).is_empty()) {
		idx = p_arrays[Mesh::ARRAY_INDEX];
	} else {
		idx.resize(vn);
		int32_t *ip = idx.ptrw();
		for (int i = 0; i < vn; i++) {
			ip[i] = i;
		}
	}
	const Vector3 *vp = verts.ptr();
	const Vector3 *np = normals.ptr();
	const int32_t *ip = idx.ptr();
	const int idx_sz = static_cast<int>(idx.size());

	std::vector<int> top;
	std::vector<int> under;
	float top_low = std::numeric_limits<float>::infinity();
	float top_high = -std::numeric_limits<float>::infinity();
	for (int t = 0; t <= idx_sz - 3; t += 3) {
		const int a = ip[t];
		const int b = ip[t + 1];
		const int c = ip[t + 2];
		if (a < 0 || a >= vn || b < 0 || b >= vn || c < 0 || c >= vn) {
			return Variant();
		}
		const float up = (np[a].y + np[b].y + np[c].y) / 3.0f;
		if (up > RET_UP) {
			top.push_back(t);
			top_low = std::min(top_low, std::min(vp[a].y, std::min(vp[b].y, vp[c].y)));
			top_high = std::max(top_high, std::max(vp[a].y, std::max(vp[b].y, vp[c].y)));
		} else if (up < -RET_UP) {
			under.push_back(t);
		}
	}
	if (top.empty()) {
		return Variant();
	}
	std::vector<int> own;
	for (int t : under) {
		const float my = std::max(vp[ip[t]].y, std::max(vp[ip[t + 1]].y, vp[ip[t + 2]].y));
		if (my < top_low - RET_GAP) {
			own.push_back(t);
		}
	}
	Array out;
	if (!own.empty()) {
		out = subset_arrays(p_arrays, idx, own);
		if (out.is_empty()) {
			return Variant();
		}
		PackedVector3Array on = out[Mesh::ARRAY_NORMAL];
		Vector3 *onp = on.ptrw();
		for (int i = 0; i < on.size(); i++) {
			onp[i] = -onp[i];
		}
		out[Mesh::ARRAY_NORMAL] = on;
		PackedInt32Array oi = out[Mesh::ARRAY_INDEX];
		int32_t *oip = oi.ptrw();
		for (int t = 0; t <= static_cast<int>(oi.size()) - 3; t += 3) {
			std::swap(oip[t + 1], oip[t + 2]);
		}
		out[Mesh::ARRAY_INDEX] = oi;
	} else {
		out = subset_arrays(p_arrays, idx, top);
		if (out.is_empty() || out[Mesh::ARRAY_TEX_UV].get_type() != Variant::PACKED_VECTOR2_ARRAY) {
			return Variant();
		}
		const Vector2 along = belt_return_uv_fit(out, p_shape, false);
		if (along.length_squared() < 1e-8f) {
			return Variant();
		}
		const Vector2 dir = along.normalized();
		PackedVector2Array out_uvs = out[Mesh::ARRAY_TEX_UV];
		const int uvn = static_cast<int>(out_uvs.size());
		Vector2 *uvp = out_uvs.ptrw();
		Vector2 mid(0.0f, 0.0f);
		for (int i = 0; i < uvn; i++) {
			mid += uvp[i];
		}
		mid /= static_cast<float>(std::max(uvn, 1));
		for (int i = 0; i < uvn; i++) {
			uvp[i] -= dir * (2.0f * (uvp[i] - mid).dot(dir));
		}
		out[Mesh::ARRAY_TEX_UV] = out_uvs;
		const float plane = (top_high + RET_FLOOR) * 0.5f;
		PackedVector3Array out_verts = out[Mesh::ARRAY_VERTEX];
		PackedVector3Array out_norms = out[Mesh::ARRAY_NORMAL];
		const int ovn = static_cast<int>(out_verts.size());
		Vector3 *ovp = out_verts.ptrw();
		Vector3 *onp = out_norms.ptrw();
		for (int i = 0; i < ovn; i++) {
			const Vector3 p = ovp[i];
			ovp[i] = Vector3(p.x, 2.0f * plane - p.y, p.z);
			onp[i] = Vector3(-onp[i].x, onp[i].y, -onp[i].z);
		}
		out[Mesh::ARRAY_VERTEX] = out_verts;
		out[Mesh::ARRAY_NORMAL] = out_norms;
	}
	if (out[Mesh::ARRAY_COLOR].get_type() == Variant::PACKED_COLOR_ARRAY) {
		PackedColorArray colors = out[Mesh::ARRAY_COLOR];
		Color *cp = colors.ptrw();
		for (int i = 0; i < colors.size(); i++) {
			cp[i].a = RET_SHADE;
		}
		out[Mesh::ARRAY_COLOR] = colors;
	}
	return out;
}

Array ModelAssetsNative::belt_return_joined(const Array &p_arrays, const Array &p_ret, bool p_first) const {
	Array out;
	out.resize(Mesh::ARRAY_MAX);
	if (p_arrays.size() < Mesh::ARRAY_MAX || p_ret.size() < Mesh::ARRAY_MAX ||
			p_arrays[Mesh::ARRAY_VERTEX].get_type() != Variant::PACKED_VECTOR3_ARRAY) {
		return out;
	}
	const int base = static_cast<int>(static_cast<PackedVector3Array>(p_arrays[Mesh::ARRAY_VERTEX]).size());
	for (int type = 0; type < Mesh::ARRAY_MAX; type++) {
		if (type == Mesh::ARRAY_INDEX || p_arrays[type].get_type() == Variant::NIL) {
			continue;
		}
		out[type] = append_vertex_attribute(p_arrays[type], p_ret[type]);
	}
	PackedInt32Array idx;
	if (p_arrays[Mesh::ARRAY_INDEX].get_type() == Variant::PACKED_INT32_ARRAY &&
			!static_cast<PackedInt32Array>(p_arrays[Mesh::ARRAY_INDEX]).is_empty()) {
		idx = p_arrays[Mesh::ARRAY_INDEX];
	} else {
		idx.resize(base);
		int32_t *ip = idx.ptrw();
		for (int i = 0; i < base; i++) {
			ip[i] = i;
		}
	}
	PackedInt32Array back;
	if (p_ret[Mesh::ARRAY_INDEX].get_type() == Variant::PACKED_INT32_ARRAY) {
		const PackedInt32Array ridx = p_ret[Mesh::ARRAY_INDEX];
		back.resize(ridx.size());
		const int32_t *rp = ridx.ptr();
		int32_t *bp = back.ptrw();
		for (int i = 0; i < ridx.size(); i++) {
			bp[i] = base + rp[i];
		}
	}
	if (p_first) {
		back.append_array(idx);
		idx = back;
	} else {
		idx.append_array(back);
	}
	out[Mesh::ARRAY_INDEX] = idx;
	return out;
}

Array ModelAssetsNative::mirror_surface(const Array &p_arrays) const {
	Array out = p_arrays.duplicate();
	if (out.size() < Mesh::ARRAY_MAX || out[Mesh::ARRAY_VERTEX].get_type() != Variant::PACKED_VECTOR3_ARRAY) {
		return out;
	}
	PackedVector3Array verts = out[Mesh::ARRAY_VERTEX];
	const int64_t n = verts.size();
	Vector3 *v = verts.ptrw();
	for (int64_t i = 0; i < n; i++) {
		v[i].x = -v[i].x;
	}
	out[Mesh::ARRAY_VERTEX] = verts;
	if (out[Mesh::ARRAY_NORMAL].get_type() == Variant::PACKED_VECTOR3_ARRAY) {
		PackedVector3Array norms = out[Mesh::ARRAY_NORMAL];
		Vector3 *w = norms.ptrw();
		for (int64_t i = 0; i < norms.size(); i++) {
			w[i].x = -w[i].x;
		}
		out[Mesh::ARRAY_NORMAL] = norms;
	}
	if (out[Mesh::ARRAY_TANGENT].get_type() == Variant::PACKED_FLOAT32_ARRAY) {
		// The tangent is mirrored, and cross(normal, tangent) turns over with it: the sign too.
		PackedFloat32Array tangs = out[Mesh::ARRAY_TANGENT];
		float *w = tangs.ptrw();
		for (int64_t i = 0; i + 3 < tangs.size(); i += 4) {
			w[i] = -w[i];
			w[i + 3] = -w[i + 3];
		}
		out[Mesh::ARRAY_TANGENT] = tangs;
	}
	// CUSTOM0: how much Factorio's camera sees of the vertex with the model facing north, east, south and west
	// (factorio_material.gdshaderinc); mirrored, east and west change places.
	const Variant seen = out[Mesh::ARRAY_CUSTOM0];
	if (seen.get_type() == Variant::PACKED_FLOAT32_ARRAY) {
		PackedFloat32Array c = seen;
		if (n > 0 && c.size() == n * 4) {
			float *w = c.ptrw();
			for (int64_t i = 0; i < n; i++) {
				std::swap(w[i * 4 + 1], w[i * 4 + 3]);
			}
			out[Mesh::ARRAY_CUSTOM0] = c;
		}
	} else if (seen.get_type() == Variant::PACKED_BYTE_ARRAY) {
		PackedByteArray c = seen;
		const int64_t unit = n > 0 ? c.size() / (n * 4) : 0;
		if (unit > 0 && c.size() == n * 4 * unit) {
			uint8_t *w = c.ptrw();
			for (int64_t i = 0; i < n; i++) {
				uint8_t *at = w + i * 4 * unit;
				std::swap_ranges(at + unit, at + 2 * unit, at + 3 * unit);
			}
			out[Mesh::ARRAY_CUSTOM0] = c;
		}
	}
	PackedInt32Array index;
	if (out[Mesh::ARRAY_INDEX].get_type() == Variant::PACKED_INT32_ARRAY) {
		index = out[Mesh::ARRAY_INDEX];
	}
	if (index.is_empty()) {
		index.resize(n);
		int32_t *w = index.ptrw();
		for (int64_t i = 0; i < n; i++) {
			w[i] = (int32_t)i;
		}
	}
	int32_t *w = index.ptrw();
	for (int64_t i = 0; i + 2 < index.size(); i += 3) {
		std::swap(w[i + 1], w[i + 2]);
	}
	out[Mesh::ARRAY_INDEX] = index;
	return out;
}

Ref<Image> ModelAssetsNative::mirror_bake(const Ref<Image> &p_image) const {
	if (p_image.is_null() || p_image->is_empty()) {
		return p_image;
	}
	const int w = p_image->get_width() / 3 * 3;
	const int h = p_image->get_height();
	if (p_image->get_format() == Image::FORMAT_RGBAF && !p_image->has_mipmaps()) {
		PackedByteArray data = p_image->get_data();
		const int64_t row = (int64_t)p_image->get_width() * 4;
		if (data.size() == row * h * (int64_t)sizeof(float)) {
			float *f = reinterpret_cast<float *>(data.ptrw());
			for (int y = 0; y < h; y++) {
				for (int x = 0; x < w; x++) {
					// A bone's matrix as three rows (r, g, b its axes, a its place): mirrored before and after.
					float *c = f + y * row + (int64_t)x * 4;
					if (x % 3 == 0) {
						c[1] = -c[1];
						c[2] = -c[2];
						c[3] = -c[3];
					} else {
						c[0] = -c[0];
					}
				}
			}
			return Image::create_from_data(p_image->get_width(), h, false, Image::FORMAT_RGBAF, data);
		}
	}
	Ref<Image> out = p_image->duplicate();
	for (int y = 0; y < h; y++) {
		for (int x = 0; x < w; x++) {
			const Color c = out->get_pixel(x, y);
			out->set_pixel(x, y, x % 3 == 0 ? Color(c.r, -c.g, -c.b, -c.a) : Color(-c.r, c.g, c.b, c.a));
		}
	}
	return out;
}

void ModelAssetsNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("version"), &ModelAssetsNative::version);

	ClassDB::bind_method(D_METHOD("skin_frame_rate", "spacing", "old_anim"),
			&ModelAssetsNative::skin_frame_rate, DEFVAL(false));
	ClassDB::bind_method(D_METHOD("skin_turned", "a", "b"), &ModelAssetsNative::skin_turned);
	ClassDB::bind_method(D_METHOD("skin_shown", "a", "b", "u", "snap"), &ModelAssetsNative::skin_shown);
	ClassDB::bind_method(D_METHOD("skin_pack", "bones", "weights", "count"), &ModelAssetsNative::skin_pack);
	ClassDB::bind_method(D_METHOD("skin_moves", "moving", "bones", "weights", "v"),
			&ModelAssetsNative::skin_moves);
	ClassDB::bind_method(D_METHOD("skin_pose", "arrays", "rest"), &ModelAssetsNative::skin_pose);
	ClassDB::bind_method(D_METHOD("skin_box_of", "image", "frames", "moving", "rest"),
			&ModelAssetsNative::skin_box_of);
	ClassDB::bind_method(D_METHOD("skin_peak_y", "image", "frames", "joints", "groups"),
			&ModelAssetsNative::skin_peak_y);
	ClassDB::bind_method(D_METHOD("skin_drill_down_frames", "image", "frames", "joints", "groups"),
			&ModelAssetsNative::skin_drill_down_frames);
	ClassDB::bind_method(D_METHOD("skin_bake", "doc", "bin", "old_anim"),
			&ModelAssetsNative::skin_bake, DEFVAL(false));

	ClassDB::bind_method(D_METHOD("tex_source", "tex"), &ModelAssetsNative::tex_source);
	ClassDB::bind_method(D_METHOD("tex_can_wire", "doc", "bin_at", "webp_wire"),
			&ModelAssetsNative::tex_can_wire, DEFVAL(true));
	ClassDB::bind_method(D_METHOD("tex_parse_glb", "bytes"), &ModelAssetsNative::tex_parse_glb);
	ClassDB::bind_method(D_METHOD("gltf_check", "doc", "bytes", "bin_at", "bin_len"), &ModelAssetsNative::gltf_check);
	ClassDB::bind_method(D_METHOD("tex_extract_glb_images", "doc", "bytes", "bin_at", "with_pictures"),
			&ModelAssetsNative::tex_extract_glb_images, DEFVAL(true));
	ClassDB::bind_method(D_METHOD("tex_pixel_counts", "img"), &ModelAssetsNative::tex_pixel_counts);
	ClassDB::bind_method(D_METHOD("tex_mip_bytes", "w", "h", "bpp"), &ModelAssetsNative::tex_mip_bytes);
	ClassDB::bind_method(D_METHOD("tex_make_small_rgba8", "img", "size"),
			&ModelAssetsNative::tex_make_small_rgba8, DEFVAL(64));
	ClassDB::bind_method(D_METHOD("tex_alpha_bounds_rgba8", "img", "alpha_threshold"),
			&ModelAssetsNative::tex_alpha_bounds_rgba8, DEFVAL(1));

	ClassDB::bind_method(D_METHOD("belt_lod_build", "kind", "mid", "box", "surfaces", "belt_rows"),
			&ModelAssetsNative::belt_lod_build);
	ClassDB::bind_method(D_METHOD("belt_cap_arrays", "arrays", "collect_log"),
			&ModelAssetsNative::belt_cap_arrays, DEFVAL(false));

	ClassDB::bind_method(D_METHOD("belt_return_uv_fit", "arrays", "shape", "runs_east"),
			&ModelAssetsNative::belt_return_uv_fit, DEFVAL(false));
	ClassDB::bind_method(D_METHOD("belt_return_cover", "arrays", "shape"),
			&ModelAssetsNative::belt_return_cover);
	ClassDB::bind_method(D_METHOD("belt_return_build", "arrays", "shape"),
			&ModelAssetsNative::belt_return_build);
	ClassDB::bind_method(D_METHOD("belt_return_joined", "arrays", "ret", "first"),
			&ModelAssetsNative::belt_return_joined, DEFVAL(true));
	ClassDB::bind_method(D_METHOD("wreck_soot", "broken", "rows", "target", "keeps", "spread", "cell", "seed"),
			&ModelAssetsNative::wreck_soot);
	ClassDB::bind_method(D_METHOD("mirror_surface", "arrays"), &ModelAssetsNative::mirror_surface);
	ClassDB::bind_method(D_METHOD("mirror_bake", "image"), &ModelAssetsNative::mirror_bake);
}

// --- model_library.gd, remnants ---

namespace {

struct SootRow {
	Color colour;
	PackedByteArray pixels;
	int width = 0;
	int height = 0;
	float share = 0.0f;
	float held = 1.0f;
	Color tint;
};

struct SootSurface {
	int64_t key = 0;
	Array arrays;
	PackedVector3Array verts;
	PackedInt32Array index;
	PackedColorArray had;
	PackedFloat32Array row_of;
	std::vector<SootRow> rows;
	std::vector<float> own; // each triangle's brightness, area from above, wanted brightness
	std::vector<float> area;
	std::vector<float> want;

	const SootRow &row(int p_vertex) const {
		const int r = p_vertex < row_of.size() ? (int)row_of[p_vertex] : 0;
		return rows[(size_t)clamp_i(r, 0, (int)rows.size() - 1)];
	}
};

inline double soot_luminance(double r, double g, double b) {
	return 0.2126 * r + 0.7152 * g + 0.0722 * b;
}

// 0 to 1 from a piece's place, the same everywhere.
inline double soot_random(int64_t p_x, int64_t p_z, int64_t p_seed) {
	uint64_t h = (uint64_t)p_x * 0x9E3779B97F4A7C15ull ^ (uint64_t)p_z * 0xC2B2AE3D27D4EB4Full ^ (uint64_t)p_seed * 0x165667B19E3779F9ull;
	h ^= h >> 30;
	h *= 0xBF58476D1CE4E5B9ull;
	h ^= h >> 27;
	h *= 0x94D049BB133111EBull;
	h ^= h >> 31;
	return (double)(h >> 11) / 9007199254740992.0;
}

// CUSTOM1 of a vertex (factorio_material.gdshaderinc: linear, a quarter of it, the share a quarter too; older files as
// they are): alpha the share, 0 without.
Color soot_part(const Variant &p_custom, int p_vertex) {
	Color c(0, 0, 0, 0);
	if (p_custom.get_type() == Variant::PACKED_FLOAT32_ARRAY) {
		const PackedFloat32Array f = p_custom;
		if (f.size() >= p_vertex * 4 + 4) {
			c = Color(f[p_vertex * 4], f[p_vertex * 4 + 1], f[p_vertex * 4 + 2], f[p_vertex * 4 + 3]);
		}
	} else if (p_custom.get_type() == Variant::PACKED_BYTE_ARRAY) {
		const PackedByteArray b = p_custom;
		if (b.size() >= p_vertex * 4 + 4) {
			c = Color(b[p_vertex * 4] / 255.0f, b[p_vertex * 4 + 1] / 255.0f, b[p_vertex * 4 + 2] / 255.0f, b[p_vertex * 4 + 3] / 255.0f);
		}
	}
	const float headroom = c.a <= 0.2501f ? 4.0f : 1.0f;
	return Color(std::max(c.r, 0.0f) * headroom, std::max(c.g, 0.0f) * headroom, std::max(c.b, 0.0f) * headroom, clamp_f(c.a * headroom, 0.0f, 1.0f));
}

} // namespace

Dictionary ModelAssetsNative::wreck_soot(const Dictionary &p_broken, const Array &p_rows, double p_target, double p_keeps,
		double p_spread, double p_cell, int64_t p_seed) const {
	Dictionary out;
	std::vector<SootSurface> surfaces;
	double sum = 0.0;
	double area = 0.0;
	const Array keys = p_broken.keys();
	for (int k = 0; k < keys.size(); k++) {
		SootSurface s;
		s.key = keys[k];
		s.arrays = p_broken[keys[k]];
		if (s.arrays.size() < Mesh::ARRAY_MAX || s.key < 0 || s.key >= p_rows.size()) {
			continue;
		}
		s.verts = s.arrays[Mesh::ARRAY_VERTEX];
		s.index = s.arrays[Mesh::ARRAY_INDEX];
		const Array rows = p_rows[s.key];
		for (int i = 0; i < rows.size(); i++) {
			const Array r = rows[i];
			if (r.size() < 7) {
				continue;
			}
			SootRow row;
			row.colour = r[0];
			row.pixels = r[1];
			row.width = r[2];
			row.height = r[3];
			row.share = r[4];
			row.held = r[5];
			row.tint = r[6];
			if (row.width <= 0 || row.height <= 0 || row.pixels.size() < (int64_t)row.width * row.height * 4) {
				row.width = 0;
			}
			s.rows.push_back(row);
		}
		if (s.rows.empty() || s.verts.is_empty() || s.index.size() < 3) {
			continue;
		}
		PackedVector2Array uv;
		if (s.arrays[Mesh::ARRAY_TEX_UV].get_type() == Variant::PACKED_VECTOR2_ARRAY) {
			uv = s.arrays[Mesh::ARRAY_TEX_UV];
		}
		if (s.arrays[Mesh::ARRAY_COLOR].get_type() == Variant::PACKED_COLOR_ARRAY) {
			s.had = s.arrays[Mesh::ARRAY_COLOR];
		}
		if (s.rows.size() > 1 && s.arrays[Mesh::ARRAY_CUSTOM2].get_type() == Variant::PACKED_FLOAT32_ARRAY) {
			s.row_of = s.arrays[Mesh::ARRAY_CUSTOM2];
		}
		const Variant custom = s.arrays[Mesh::ARRAY_CUSTOM1];
		const int n = s.verts.size();
		const Vector3 *vp = s.verts.ptr();
		const int32_t *ip = s.index.ptr();
		const int tris = s.index.size() / 3;
		s.own.assign(tris, 0.0f);
		s.area.assign(tris, 0.0f);
		s.want.assign(tris, 0.0f);
		for (int t = 0; t < tris; t++) {
			const int a = ip[t * 3], b = ip[t * 3 + 1], c = ip[t * 3 + 2];
			if (a < 0 || b < 0 || c < 0 || a >= n || b >= n || c >= n) {
				continue;
			}
			const SootRow &row = s.row(a);
			Color shown = row.colour;
			if (row.width > 0 && uv.size() == n) {
				const Vector2 at = (uv[a] + uv[b] + uv[c]) / 3.0f;
				const int px = clamp_i((int)((at.x - std::floor(at.x)) * row.width), 0, row.width - 1);
				const int py = clamp_i((int)((at.y - std::floor(at.y)) * row.height), 0, row.height - 1);
				const uint8_t *pix = row.pixels.ptr() + ((int64_t)py * row.width + px) * 4;
				const Color texel = Color(pix[0] / 255.0f, pix[1] / 255.0f, pix[2] / 255.0f).srgb_to_linear();
				shown = Color(shown.r * texel.r, shown.g * texel.g, shown.b * texel.b);
			} else if (row.share > 0.0f) {
				const Color part = soot_part(custom, a);
				shown = shown.lerp(Color(part.r, part.g, part.b, shown.a), clamp_f(part.a * row.share, 0.0f, 1.0f));
			}
			double y = soot_luminance(shown.r * row.tint.r, shown.g * row.tint.g, shown.b * row.tint.b);
			if (s.had.size() == n) {
				y *= soot_luminance(s.had[a].r, s.had[a].g, s.had[a].b);
			}
			const Vector3 u = vp[b] - vp[a];
			const Vector3 v = vp[c] - vp[a];
			s.own[t] = (float)std::max(y, 0.001);
			s.area[t] = (float)std::max(std::abs((double)u.x * v.z - (double)v.x * u.z) * 0.5, 1e-6);
			sum += (double)s.own[t] * s.area[t];
			area += s.area[t];
		}
		surfaces.push_back(s);
	}
	if (area <= 0.0) {
		return out;
	}
	const double mean = sum / area;
	double total = 0.0;
	for (SootSurface &s : surfaces) {
		const Vector3 *vp = s.verts.ptr();
		const int32_t *ip = s.index.ptr();
		for (size_t t = 0; t < s.own.size(); t++) {
			if (s.own[t] <= 0.0f) {
				continue;
			}
			const Vector3 c = (vp[ip[t * 3]] + vp[ip[t * 3 + 1]] + vp[ip[t * 3 + 2]]) / 3.0f;
			const double soot = soot_random((int64_t)std::floor(c.x / p_cell), (int64_t)std::floor(c.z / p_cell), p_seed) * 2.0 - 1.0;
			s.want[t] = (float)(std::pow(s.own[t] / mean, p_keeps) * std::exp(p_spread * soot));
			total += (double)s.want[t] * s.area[t];
		}
	}
	const double scale = p_target * area / std::max(total, 1e-9);
	for (const SootSurface &s : surfaces) {
		const int n = s.verts.size();
		const int32_t *ip = s.index.ptr();
		// A vertex has the mean of its triangles'.
		std::vector<double> share((size_t)n, 0.0);
		std::vector<double> weight((size_t)n, 0.0);
		for (size_t t = 0; t < s.own.size(); t++) {
			if (s.own[t] <= 0.0f) {
				continue;
			}
			const double held = std::max((double)s.row(ip[t * 3]).held, 0.05);
			const double gain = std::min((double)s.want[t] * scale / s.own[t] / held, 1.0);
			for (int k = 0; k < 3; k++) {
				share[(size_t)ip[t * 3 + k]] += gain * s.area[t];
				weight[(size_t)ip[t * 3 + k]] += s.area[t];
			}
		}
		PackedColorArray tint;
		tint.resize(n);
		Color *w = tint.ptrw();
		for (int v = 0; v < n; v++) {
			const Color had = s.had.size() == n ? s.had[v] : Color(1, 1, 1, 1);
			const float g = weight[(size_t)v] > 0.0 ? (float)(share[(size_t)v] / weight[(size_t)v]) : 1.0f;
			w[v] = Color(had.r * g, had.g * g, had.b * g, had.a);
		}
		out[s.key] = tint;
	}
	return out;
}
