// SPDX-License-Identifier: GPL-3.0-or-later
#include "world_assets_native.h"

#include <godot_cpp/classes/mesh.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/math.hpp>
#include <godot_cpp/variant/basis.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_vector3_array.hpp>
#include <godot_cpp/variant/vector3i.hpp>
#include <godot_cpp/variant/vector4i.hpp>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <limits>
#include <vector>

namespace godot {

namespace {

constexpr double PI_VAL = 3.14159265358979323846;
constexpr double TAU_VAL = 6.28318530717958647692;
constexpr double PIPE_INSIDES_WELD = 0.0005;
constexpr double PIPE_COVERS_SAME = 0.0005;
constexpr int VARIANT_MAX = 99;

struct Vec3iKey {
	int32_t x, y, z;
	bool operator==(const Vec3iKey &o) const { return x == o.x && y == o.y && z == o.z; }
	bool operator<(const Vec3iKey &o) const {
		if (x != o.x) return x < o.x;
		if (y != o.y) return y < o.y;
		return z < o.z;
	}
};

struct TriKey {
	Vec3iKey a, b, c;
	bool operator==(const TriKey &o) const { return a == o.a && b == o.b && c == o.c; }
};

struct TriKeyHash {
	size_t operator()(const TriKey &k) const noexcept {
		auto h3 = [](const Vec3iKey &v) -> size_t {
			size_t h = std::hash<int32_t>{}(v.x);
			h ^= std::hash<int32_t>{}(v.y) + 0x9e3779b97f4a7c15ULL + (h << 6) + (h >> 2);
			h ^= std::hash<int32_t>{}(v.z) + 0x9e3779b97f4a7c15ULL + (h << 6) + (h >> 2);
			return h;
		};
		size_t h = h3(k.a);
		h ^= h3(k.b) + 0x9e3779b97f4a7c15ULL + (h << 6) + (h >> 2);
		h ^= h3(k.c) + 0x9e3779b97f4a7c15ULL + (h << 6) + (h >> 2);
		return h;
	}
};

struct Vec4iKey {
	int32_t x, y, z, w;
	bool operator==(const Vec4iKey &o) const { return x == o.x && y == o.y && z == o.z && w == o.w; }
};

struct Vec4iKeyHash {
	size_t operator()(const Vec4iKey &k) const noexcept {
		size_t h = std::hash<int32_t>{}(k.x);
		h ^= std::hash<int32_t>{}(k.y) + 0x9e3779b97f4a7c15ULL + (h << 6) + (h >> 2);
		h ^= std::hash<int32_t>{}(k.z) + 0x9e3779b97f4a7c15ULL + (h << 6) + (h >> 2);
		h ^= std::hash<int32_t>{}(k.w) + 0x9e3779b97f4a7c15ULL + (h << 6) + (h >> 2);
		return h;
	}
};

TriKey make_tri_key(const Vec3iKey &a, const Vec3iKey &b, const Vec3iKey &c) {
	if (b < a && b < c) {
		return TriKey{b, c, a};
	}
	if (c < a && c < b) {
		return TriKey{c, a, b};
	}
	return TriKey{a, b, c};
}

TriKey reverse_tri_key(const TriKey &k) {
	return make_tri_key(k.a, k.c, k.b);
}

Vec3iKey quantize_vec(const Vector3 &p, double scale) {
	double qx = std::round(double(p.x) / scale);
	double qy = std::round(double(p.y) / scale);
	double qz = std::round(double(p.z) / scale);
	int32_t ix = std::isfinite(qx) ? static_cast<int32_t>(std::clamp(qx, -2e9, 2e9)) : 0;
	int32_t iy = std::isfinite(qy) ? static_cast<int32_t>(std::clamp(qy, -2e9, 2e9)) : 0;
	int32_t iz = std::isfinite(qz) ? static_cast<int32_t>(std::clamp(qz, -2e9, 2e9)) : 0;
	return Vec3iKey{ix, iy, iz};
}

bool is_builtin_pack_dict(const Dictionary &p) {
	Variant k = p.get("kind", Variant());
	return k.get_type() == Variant::STRING && String(k) == "builtin";
}

int builtin_order_index(const String &id) {
	String trimmed = id.trim_prefix("builtin:");
	if (trimmed == "fue5") return 0;
	if (trimmed == "wube3dp") return 1;
	if (trimmed == "placeholders") return 2;
	if (trimmed == "factorio") return 3;
	return -1;
}

double dominant_plate_z(const Array &ending_surfaces, const std::vector<std::pair<int, PackedInt32Array>> &kept,
		const Basis &basis, double fallback_z, double max_z) {
	constexpr double BUCKET = 0.005;
	std::unordered_map<int, double> neg_area;
	std::unordered_map<int, double> any_area;
	std::unordered_map<int, double> z_sum;
	std::unordered_map<int, double> w_sum;
	for (const auto &entry : kept) {
		int s = entry.first;
		if (s < 0 || s >= ending_surfaces.size()) continue;
		Array surf = ending_surfaces[s];
		if (surf.size() <= Mesh::ARRAY_VERTEX || surf[Mesh::ARRAY_VERTEX].get_type() != Variant::PACKED_VECTOR3_ARRAY) continue;
		PackedVector3Array pos = surf[Mesh::ARRAY_VERTEX];
		PackedVector3Array nor;
		if (surf.size() > Mesh::ARRAY_NORMAL && surf[Mesh::ARRAY_NORMAL].get_type() == Variant::PACKED_VECTOR3_ARRAY) {
			nor = surf[Mesh::ARRAY_NORMAL];
		}
		const bool has_nor = (nor.size() == pos.size());
		const PackedInt32Array &picked = entry.second;
		const int pcount = picked.size();
		const int vcount = pos.size();
		for (int t = 0; t <= pcount - 3; t += 3) {
			int i0 = picked[t], i1 = picked[t + 1], i2 = picked[t + 2];
			if (i0 < 0 || i0 >= vcount || i1 < 0 || i1 >= vcount || i2 < 0 || i2 >= vcount) continue;
			Vector3 p0 = basis.xform(pos[i0]);
			Vector3 p1 = basis.xform(pos[i1]);
			Vector3 p2 = basis.xform(pos[i2]);
			double cz = (double(p0.z) + double(p1.z) + double(p2.z)) / 3.0;
			if (!std::isfinite(cz) || cz > max_z) continue;
			Vector3 cr = (p1 - p0).cross(p2 - p0);
			double cr_len = cr.length();
			if (cr_len <= 1e-8 || std::abs(double(cr.z)) <= 0.7 * cr_len) continue;
			double area = 0.5 * cr_len;
			bool faces_neg = false;
			if (has_nor) {
				Vector3 avg_n = basis.xform(nor[i0] + nor[i1] + nor[i2]);
				faces_neg = avg_n.z < 0.0f;
			} else {
				faces_neg = (p2 - p0).cross(p1 - p0).z < 0.0f;
			}
			double bz = std::round(cz / BUCKET);
			int bucket = std::isfinite(bz) ? static_cast<int>(std::clamp(bz, -1e8, 1e8)) : 0;
			any_area[bucket] += area;
			z_sum[bucket] += cz * area;
			w_sum[bucket] += area;
			if (faces_neg) {
				neg_area[bucket] += area;
			}
		}
	}
	const auto &table = !neg_area.empty() ? neg_area : any_area;
	if (table.empty()) return fallback_z;
	double max_a = -1.0;
	for (const auto &kv : table) {
		max_a = std::max(max_a, kv.second);
	}
	int best_b = std::numeric_limits<int>::max();
	for (const auto &kv : table) {
		if (kv.second >= max_a * 0.50 && kv.first < best_b) {
			best_b = kv.first;
		}
	}
	auto wit = w_sum.find(best_b);
	if (wit == w_sum.end() || wit->second <= 0.0) return fallback_z;
	return z_sum[best_b] / wit->second;
}

bool cap_detail_inward(const Array &ending_surfaces, const std::vector<std::pair<int, PackedInt32Array>> &kept,
		const Basis &basis, double plate_z) {
	double plate_area = 0.0;
	double out_area = 0.0;
	double in_area = 0.0;
	for (const auto &entry : kept) {
		int s = entry.first;
		if (s < 0 || s >= ending_surfaces.size()) continue;
		Array surf = ending_surfaces[s];
		if (surf.size() <= Mesh::ARRAY_VERTEX || surf[Mesh::ARRAY_VERTEX].get_type() != Variant::PACKED_VECTOR3_ARRAY) continue;
		PackedVector3Array pos = surf[Mesh::ARRAY_VERTEX];
		const PackedInt32Array &picked = entry.second;
		const int pcount = picked.size();
		const int vcount = pos.size();
		for (int t = 0; t <= pcount - 3; t += 3) {
			int i0 = picked[t], i1 = picked[t + 1], i2 = picked[t + 2];
			if (i0 < 0 || i0 >= vcount || i1 < 0 || i1 >= vcount || i2 < 0 || i2 >= vcount) continue;
			Vector3 p0 = basis.xform(pos[i0]);
			Vector3 p1 = basis.xform(pos[i1]);
			Vector3 p2 = basis.xform(pos[i2]);
			Vector3 n = (p1 - p0).cross(p2 - p0);
			double nlen = n.length();
			if (nlen <= 1e-8 || std::abs(double(n.z)) <= 0.7 * nlen) continue;
			double area = 0.5 * nlen;
			double cz = (double(p0.z) + double(p1.z) + double(p2.z)) / 3.0;
			if (std::abs(cz - plate_z) <= 0.005) {
				plate_area += area;
			} else if (cz < plate_z - 0.005) {
				out_area += area;
			} else {
				in_area += area;
			}
		}
	}
	return out_area < 0.001 && in_area > 0.005 && plate_area > 0.0 && in_area < plate_area * 0.45;
}

Array only_mesh_arrays(const Array &arrays, const PackedInt32Array &picked) {
	Array out;
	out.resize(Mesh::ARRAY_MAX);
	if (arrays.size() <= Mesh::ARRAY_VERTEX) return out;
	Variant pv = arrays[Mesh::ARRAY_VERTEX];
	if (pv.get_type() != Variant::PACKED_VECTOR3_ARRAY) return out;
	PackedVector3Array pos = pv;
	const int vcount = pos.size();
	const int pcount = picked.size();
	if (vcount <= 0 || pcount <= 0) return out;

	PackedInt32Array remap;
	remap.resize(vcount);
	remap.fill(-1);
	int32_t *remap_w = remap.ptrw();

	std::vector<int32_t> order;
	order.reserve(pcount);
	PackedInt32Array out_idx;
	out_idx.resize(pcount);
	int32_t *out_idx_w = out_idx.ptrw();

	for (int i = 0; i < pcount; ++i) {
		int v = picked[i];
		if (v < 0 || v >= vcount) {
			out_idx_w[i] = 0;
			continue;
		}
		if (remap_w[v] < 0) {
			remap_w[v] = static_cast<int32_t>(order.size());
			order.push_back(v);
		}
		out_idx_w[i] = remap_w[v];
	}

	const int ocount = static_cast<int>(order.size());
	PackedVector3Array out_pos;
	out_pos.resize(ocount);
	Vector3 *out_pos_w = out_pos.ptrw();
	const Vector3 *pos_r = pos.ptr();
	for (int i = 0; i < ocount; ++i) {
		out_pos_w[i] = pos_r[order[i]];
	}
	out[Mesh::ARRAY_VERTEX] = out_pos;

	auto copy_vec3 = [&](int attr) {
		if (arrays.size() <= attr || arrays[attr].get_type() != Variant::PACKED_VECTOR3_ARRAY) return;
		PackedVector3Array src = arrays[attr];
		if (src.size() != vcount) return;
		PackedVector3Array dst;
		dst.resize(ocount);
		Vector3 *dst_w = dst.ptrw();
		const Vector3 *src_r = src.ptr();
		for (int i = 0; i < ocount; ++i) dst_w[i] = src_r[order[i]];
		out[attr] = dst;
	};
	copy_vec3(Mesh::ARRAY_NORMAL);

	if (arrays.size() > Mesh::ARRAY_TANGENT && arrays[Mesh::ARRAY_TANGENT].get_type() == Variant::PACKED_FLOAT32_ARRAY) {
		PackedFloat32Array src = arrays[Mesh::ARRAY_TANGENT];
		if (src.size() == vcount * 4) {
			PackedFloat32Array dst;
			dst.resize(ocount * 4);
			float *dst_w = dst.ptrw();
			const float *src_r = src.ptr();
			for (int i = 0; i < ocount; ++i) {
				int b = order[i] * 4;
				int d = i * 4;
				dst_w[d] = src_r[b];
				dst_w[d + 1] = src_r[b + 1];
				dst_w[d + 2] = src_r[b + 2];
				dst_w[d + 3] = src_r[b + 3];
			}
			out[Mesh::ARRAY_TANGENT] = dst;
		}
	}

	if (arrays.size() > Mesh::ARRAY_COLOR && arrays[Mesh::ARRAY_COLOR].get_type() == Variant::PACKED_COLOR_ARRAY) {
		PackedColorArray src = arrays[Mesh::ARRAY_COLOR];
		if (src.size() == vcount) {
			PackedColorArray dst;
			dst.resize(ocount);
			Color *dst_w = dst.ptrw();
			const Color *src_r = src.ptr();
			for (int i = 0; i < ocount; ++i) dst_w[i] = src_r[order[i]];
			out[Mesh::ARRAY_COLOR] = dst;
		}
	}

	auto copy_vec2 = [&](int attr) {
		if (arrays.size() <= attr || arrays[attr].get_type() != Variant::PACKED_VECTOR2_ARRAY) return;
		PackedVector2Array src = arrays[attr];
		if (src.size() != vcount) return;
		PackedVector2Array dst;
		dst.resize(ocount);
		Vector2 *dst_w = dst.ptrw();
		const Vector2 *src_r = src.ptr();
		for (int i = 0; i < ocount; ++i) dst_w[i] = src_r[order[i]];
		out[attr] = dst;
	};
	copy_vec2(Mesh::ARRAY_TEX_UV);
	copy_vec2(Mesh::ARRAY_TEX_UV2);

	out[Mesh::ARRAY_INDEX] = out_idx;
	return out;
}

Color sample_image_nearest(const Ref<Image> &img, int w, int h, const Vector2 &uv) {
	double ux = std::fmod(double(uv.x), 1.0);
	if (ux < 0.0) ux += 1.0;
	double vy = std::fmod(double(uv.y), 1.0);
	if (vy < 0.0) vy += 1.0;
	double fx = ux * double(w);
	double fy = vy * double(h);
	int px = std::isfinite(fx) ? std::clamp(static_cast<int>(fx), 0, w - 1) : 0;
	int py = std::isfinite(fy) ? std::clamp(static_cast<int>(fy), 0, h - 1) : 0;
	return img->get_pixel(px, py);
}

int posmod_int(int a, int m) {
	int r = a % m;
	return r < 0 ? r + m : r;
}

Vector2 dir_vec_16(int dir) {
	double yaw = -double(dir) / 16.0 * TAU_VAL;
	// CursorOverlay.dir_vector(dir).round(): Vector2(0, -1).rotated(-yaw) -> wait:
	// In 2D Godot: Vector2(sin(-yaw), -cos(-yaw))? Let's match Basis(UP, yaw) * (0,0,-1):
	// Vector3(0,0,-1).rotated(UP, yaw) = (-sin(yaw), 0, -cos(yaw)) -> (-sin(-dir/16*TAU), -cos(-dir/16*TAU)) = (sin(dir/16*TAU), -cos(dir/16*TAU))
	double ang = double(dir) / 16.0 * TAU_VAL;
	return Vector2(std::round(std::sin(ang)), std::round(-std::cos(ang)));
}

} // namespace

std::string WorldAssetsNative::to_utf8(const String &p_str) {
	CharString cs = p_str.utf8();
	return std::string(cs.get_data(), cs.length());
}

std::string WorldAssetsNative::to_lower_ascii_or_utf8(const String &p_str) {
	return to_utf8(p_str.to_lower());
}

int WorldAssetsNative::safe_int(double p_v) {
	if (!std::isfinite(p_v)) return 0;
	double c = std::clamp(p_v, -2147483648.0, 2147483647.0);
	return static_cast<int>(c);
}

String WorldAssetsNative::canonical_pack_id(const String &p_id) {
	if (p_id.begins_with("zip:")) {
		String lower = p_id.trim_prefix("zip:").to_lower();
		if (lower == "default.zip") {
			return "zip:Zenith.zip";
		}
	}
	return p_id;
}

bool WorldAssetsNative::is_numbered_proto_utf8(const std::string &p_s) const {
	std::lock_guard<std::mutex> lock(tables_mutex_);
	return numbered_protos_.find(p_s) != numbered_protos_.end();
}

// --- ModelPacks ---

void WorldAssetsNative::set_pack_tables(const Dictionary &p_numbered_protos, const Dictionary &p_known_names) {
	std::unordered_set<std::string> np;
	Array np_keys = p_numbered_protos.keys();
	np.reserve(np_keys.size());
	for (int i = 0; i < np_keys.size(); ++i) {
		np.insert(to_utf8(String(np_keys[i])));
	}
	std::unordered_set<std::string> kn;
	Array kn_keys = p_known_names.keys();
	kn.reserve(kn_keys.size());
	for (int i = 0; i < kn_keys.size(); ++i) {
		kn.insert(to_utf8(String(kn_keys[i])));
	}
	std::lock_guard<std::mutex> lock(tables_mutex_);
	numbered_protos_ = std::move(np);
	known_names_ = std::move(kn);
}

void WorldAssetsNative::set_known_names(const Dictionary &p_known_names) {
	std::unordered_set<std::string> kn;
	Array kn_keys = p_known_names.keys();
	kn.reserve(kn_keys.size());
	for (int i = 0; i < kn_keys.size(); ++i) {
		kn.insert(to_utf8(String(kn_keys[i])));
	}
	std::lock_guard<std::mutex> lock(tables_mutex_);
	known_names_ = std::move(kn);
}

String WorldAssetsNative::variant_base(const String &p_name) const {
	std::string f = to_lower_ascii_or_utf8(p_name);
	size_t slash_pos = f.rfind('/');
	int slash = (slash_pos == std::string::npos) ? -1 : static_cast<int>(slash_pos);
	size_t at_pos = f.rfind('-');
	int at = (at_pos == std::string::npos) ? -1 : static_cast<int>(at_pos);
	if (at <= slash + 1 || at == static_cast<int>(f.size()) - 1) {
		return "";
	}
	for (size_t i = static_cast<size_t>(at + 1); i < f.size(); ++i) {
		if (f[i] < '0' || f[i] > '9') {
			return "";
		}
	}
	std::string bare = f.substr(static_cast<size_t>(slash + 1));
	if (is_numbered_proto_utf8(bare)) {
		return "";
	}
	return String::utf8(f.substr(0, static_cast<size_t>(at)).c_str());
}

Array WorldAssetsNative::variants_in(const Dictionary &p_names, const String &p_name, bool p_gaps) const {
	String key = p_name.to_lower();
	Array out;
	if (p_names.has(key)) {
		out.append(key);
	}
	if (!p_gaps && !p_names.has(key + "-1")) {
		return out;
	}
	std::lock_guard<std::mutex> lock(tables_mutex_);
	for (int i = 1; i <= VARIANT_MAX; ++i) {
		String v = key + "-" + String::num_int64(i);
		if (p_names.has(v)) {
			int slash = v.rfind("/");
			String bare = (slash >= 0) ? v.substr(slash + 1) : v;
			if (numbered_protos_.find(to_utf8(bare)) == numbered_protos_.end()) {
				out.append(v);
			}
		}
	}
	return out;
}

String WorldAssetsNative::alias_name(const String &p_name, const Dictionary &p_aliases) const {
	if (p_aliases.is_empty()) {
		return p_name;
	}
	int slash = p_name.rfind("/");
	String kind = (slash >= 0) ? p_name.substr(0, slash + 1) : String();
	String bare = (slash >= 0) ? p_name.substr(slash + 1) : p_name;
	String best;
	Array keys = p_aliases.keys();
	for (int i = 0; i < keys.size(); ++i) {
		String from = String(keys[i]);
		if ((bare == from || bare.begins_with(from + "-")) && from.length() > best.length()) {
			best = from;
		}
	}
	if (best.is_empty()) {
		return p_name;
	}
	return kind + String(p_aliases[best]) + bare.substr(best.length());
}

Dictionary WorldAssetsNative::aliased_map(const Dictionary &p_names, const Dictionary &p_aliases) const {
	if (p_aliases.is_empty()) {
		return p_names;
	}
	Dictionary out;
	Array keys = p_names.keys();
	for (int i = 0; i < keys.size(); ++i) {
		String name = String(keys[i]);
		String to = alias_name(name, p_aliases);
		if (to != name && p_names.has(to)) {
			to = name;
		}
		if (!out.has(to)) {
			out[to] = p_names[name];
		}
	}
	return out;
}

String WorldAssetsNative::pack_family(const String &p_name) const {
	static const std::pair<const char *, const char *> PREFIX_FAMILIES[] = {
		{"cargo-bay-", "cargo-bay"},
		{"inserter-arm-basic-", "inserter"},
		{"inserter-arm-long-", "long-handed-inserter"},
		{"inserter-arm-bulk-", "bulk-inserter"},
		{"inserter-arm-stack-", "stack-inserter"},
		{"character-", "character"},
		{"demolisher-", "demolisher"},
		{"pump-wagon-arm-", "pump"},
	};
	static const std::pair<const char *, const char *> PART_FAMILIES[] = {
		{"rocket-silo-rocket", "rocket-silo"},
		{"cargo-pod-container", "cargo-pod"},
		{"small-stomper-shell", "small-stomper-pentapod"},
		{"medium-stomper-shell", "medium-stomper-pentapod"},
		{"big-stomper-shell", "big-stomper-pentapod"},
		{"rail-ending", "straight-rail"},
		{"elevated-rail-ending", "elevated-straight-rail"},
	};
	static const char *ALWAYS_SUFFIXES[] = {
		"-entrance", "-output", "-input", "-sides", "-outer", "-inner", "-exit"
	};
	static const char *SUFFIXES[] = {
		"-straight-vertical-single", "-straight-horizontal", "-corner-down-right", "-straight-vertical",
		"-corner-down-left", "-corner-up-right", "-corner-up-left", "-gate-single-n", "-gate-single-e",
		"-gate-single-s", "-gate-single-w", "-ending-right", "-ending-down", "-ending-left",
		"-curve-right", "-curve-left", "-ending-up", "-t-right", "-t-down", "-t-left", "-gate-ns",
		"-gate-ew", "-gate-n", "-gate-e", "-gate-s", "-gate-w", "-sparse", "-attack", "-corpse",
		"-window", "-cross", "-pylon", "-start", "-south", "-t-up", "-east", "-west", "-rich",
		"-fill", "-wet", "-nesw", "-nes", "-nsw", "-esw", "-new", "-old", "-thin", "-end", "-ne", "-nw",
		"-ns", "-es", "-ew", "-sw", "-n", "-e", "-s", "-w", "-1", "-2", "-3"
	};

	std::string f = to_lower_ascii_or_utf8(p_name);
	for (const auto &pf : PREFIX_FAMILIES) {
		size_t plen = std::strlen(pf.first);
		if (f.size() >= plen && f.compare(0, plen, pf.first) == 0) {
			return String(pf.second);
		}
	}
	for (const auto &pt : PART_FAMILIES) {
		if (f == pt.first) {
			return String(pt.second);
		}
	}
	String base = variant_base(String::utf8(f.c_str()));
	if (!base.is_empty()) {
		f = to_utf8(base);
	}

	std::lock_guard<std::mutex> lock(tables_mutex_);
	bool again = true;
	while (again) {
		again = false;
		for (const char *s : ALWAYS_SUFFIXES) {
			size_t slen = std::strlen(s);
			if (f.size() > slen && f.compare(f.size() - slen, slen, s) == 0) {
				f.resize(f.size() - slen);
				again = true;
				break;
			}
		}
		if (again) continue;
		for (const char *s : SUFFIXES) {
			size_t slen = std::strlen(s);
			if (f.size() > slen && f.compare(f.size() - slen, slen, s) == 0) {
				std::string cand = f.substr(0, f.size() - slen);
				if (known_names_.find(cand) != known_names_.end()) {
					f = std::move(cand);
					again = true;
					break;
				}
			}
		}
	}
	return String::utf8(f.c_str());
}

Array WorldAssetsNative::ordered_packs(const Array &p_found, const Array &p_order, const Array &p_off) const {
	Dictionary by_id;
	for (int i = 0; i < p_found.size(); ++i) {
		Dictionary p = p_found[i];
		by_id[p["id"]] = p;
	}
	std::unordered_set<std::string> listed;
	for (int i = 0; i < p_order.size(); ++i) {
		listed.insert(to_utf8(canonical_pack_id(String(p_order[i]))));
	}
	std::vector<Variant> added; // (a sort moves them: dict_set.h)
	std::vector<Variant> builtin_added;
	for (int i = 0; i < p_found.size(); ++i) {
		Dictionary p = p_found[i];
		if (listed.find(to_utf8(String(p["id"]))) != listed.end()) {
			continue;
		}
		if (is_builtin_pack_dict(p)) {
			builtin_added.push_back(p);
		} else {
			added.push_back(p);
		}
	}
	std::sort(added.begin(), added.end(), [](const Variant &p_a, const Variant &p_b) {
		const Dictionary a = p_a;
		const Dictionary b = p_b;
		return String(a["title"]).naturalnocasecmp_to(String(b["title"])) < 0;
	});
	std::sort(builtin_added.begin(), builtin_added.end(), [](const Variant &p_a, const Variant &p_b) {
		const Dictionary a = p_a;
		const Dictionary b = p_b;
		return builtin_order_index(String(a["id"])) < builtin_order_index(String(b["id"]));
	});

	Array out;
	std::unordered_set<std::string> seen;
	for (const Variant &v : added) {
		const Dictionary p = v;
		out.append(p.duplicate());
		seen.insert(to_utf8(String(p["id"])));
	}
	for (int i = 0; i < p_order.size(); ++i) {
		String key = canonical_pack_id(String(p_order[i]));
		std::string skey = to_utf8(key);
		if (by_id.has(key) && seen.find(skey) == seen.end()) {
			Dictionary d = by_id[key];
			out.append(d.duplicate());
			seen.insert(skey);
		}
	}
	for (const Variant &v : builtin_added) {
		const Dictionary p = v;
		out.append(p.duplicate());
	}
	std::unordered_set<std::string> off_ids;
	for (int i = 0; i < p_off.size(); ++i) {
		off_ids.insert(to_utf8(canonical_pack_id(String(p_off[i]))));
	}
	for (int i = 0; i < out.size(); ++i) {
		Dictionary p = out[i];
		p["on"] = off_ids.find(to_utf8(String(p["id"]))) == off_ids.end();
	}
	return out;
}

bool WorldAssetsNative::pack_provides(const Dictionary &p_models, const String &p_name) const {
	if (p_models.is_empty()) return false;
	String key = p_name.to_lower();
	if (p_models.has(key)) return true;
	String key1 = key + "-1";
	if (p_models.has(key1) && !is_numbered_proto_utf8(to_utf8(key1))) {
		return true;
	}
	if (key != "iron-ore" && key != "copper-ore" && key != "coal" && key != "stone" && key != "uranium-ore") {
		return false;
	}
	if (p_models.has(key + "-rich") || p_models.has(key + "-sparse") || p_models.has(key + "-1")) {
		return true;
	}
	return false;
}

// --- ItemModels ---

Array WorldAssetsNative::compact_lod_arrays(const Array &p_arrays, const PackedInt32Array &p_idx) const {
	Array out;
	out.resize(Mesh::ARRAY_MAX);
	if (p_arrays.size() <= Mesh::ARRAY_VERTEX || p_arrays[Mesh::ARRAY_VERTEX].get_type() != Variant::PACKED_VECTOR3_ARRAY) {
		return out;
	}
	PackedVector3Array verts = p_arrays[Mesh::ARRAY_VERTEX];
	const int count = verts.size();
	const int icount = p_idx.size();
	if (count <= 0 || icount <= 0) {
		out[Mesh::ARRAY_VERTEX] = PackedVector3Array();
		out[Mesh::ARRAY_INDEX] = PackedInt32Array();
		return out;
	}

	PackedInt32Array new_of;
	new_of.resize(count);
	new_of.fill(-1);
	int32_t *new_of_w = new_of.ptrw();

	std::vector<int32_t> used;
	used.reserve(std::min(count, icount));
	PackedInt32Array out_idx;
	out_idx.resize(icount);
	int32_t *out_idx_w = out_idx.ptrw();
	const int32_t *idx_r = p_idx.ptr();

	for (int k = 0; k < icount; ++k) {
		int32_t v = idx_r[k];
		if (v < 0 || v >= count) {
			out_idx_w[k] = 0;
			continue;
		}
		if (new_of_w[v] < 0) {
			new_of_w[v] = static_cast<int32_t>(used.size());
			used.push_back(v);
		}
		out_idx_w[k] = new_of_w[v];
	}

	const int ucount = static_cast<int>(used.size());
	PackedVector3Array out_verts;
	out_verts.resize(ucount);
	Vector3 *ov_w = out_verts.ptrw();
	const Vector3 *v_r = verts.ptr();
	for (int k = 0; k < ucount; ++k) ov_w[k] = v_r[used[k]];
	out[Mesh::ARRAY_VERTEX] = out_verts;

	if (p_arrays.size() > Mesh::ARRAY_NORMAL && p_arrays[Mesh::ARRAY_NORMAL].get_type() == Variant::PACKED_VECTOR3_ARRAY) {
		PackedVector3Array sn = p_arrays[Mesh::ARRAY_NORMAL];
		if (sn.size() == count) {
			PackedVector3Array out_norms;
			out_norms.resize(ucount);
			Vector3 *on_w = out_norms.ptrw();
			const Vector3 *sn_r = sn.ptr();
			for (int k = 0; k < ucount; ++k) on_w[k] = sn_r[used[k]];
			out[Mesh::ARRAY_NORMAL] = out_norms;
		}
	}
	if (p_arrays.size() > Mesh::ARRAY_COLOR && p_arrays[Mesh::ARRAY_COLOR].get_type() == Variant::PACKED_COLOR_ARRAY) {
		PackedColorArray sc = p_arrays[Mesh::ARRAY_COLOR];
		if (sc.size() == count) {
			PackedColorArray out_cols;
			out_cols.resize(ucount);
			Color *oc_w = out_cols.ptrw();
			const Color *sc_r = sc.ptr();
			for (int k = 0; k < ucount; ++k) oc_w[k] = sc_r[used[k]];
			out[Mesh::ARRAY_COLOR] = out_cols;
		}
	}
	if (p_arrays.size() > Mesh::ARRAY_TEX_UV && p_arrays[Mesh::ARRAY_TEX_UV].get_type() == Variant::PACKED_VECTOR2_ARRAY) {
		PackedVector2Array su = p_arrays[Mesh::ARRAY_TEX_UV];
		if (su.size() == count) {
			PackedVector2Array out_uvs;
			out_uvs.resize(ucount);
			Vector2 *ou_w = out_uvs.ptrw();
			const Vector2 *su_r = su.ptr();
			for (int k = 0; k < ucount; ++k) ou_w[k] = su_r[used[k]];
			out[Mesh::ARRAY_TEX_UV] = out_uvs;
		}
	}
	out[Mesh::ARRAY_INDEX] = out_idx;
	return out;
}

Array WorldAssetsNative::weld_for_lod(const Array &p_arrays, const PackedColorArray &p_cols_override, bool p_split_normals) const {
	Array out;
	out.resize(Mesh::ARRAY_MAX);
	if (p_arrays.size() <= Mesh::ARRAY_INDEX ||
		p_arrays[Mesh::ARRAY_VERTEX].get_type() != Variant::PACKED_VECTOR3_ARRAY ||
		p_arrays[Mesh::ARRAY_NORMAL].get_type() != Variant::PACKED_VECTOR3_ARRAY ||
		p_arrays[Mesh::ARRAY_INDEX].get_type() != Variant::PACKED_INT32_ARRAY) {
		return out;
	}
	PackedVector3Array verts = p_arrays[Mesh::ARRAY_VERTEX];
	PackedVector3Array norms = p_arrays[Mesh::ARRAY_NORMAL];
	PackedInt32Array idx = p_arrays[Mesh::ARRAY_INDEX];
	const int vcount = verts.size();
	if (vcount <= 0 || norms.size() != vcount) return out;

	bool has_cols = !p_cols_override.is_empty();
	PackedColorArray src_cols = p_cols_override;
	if (!has_cols && p_arrays.size() > Mesh::ARRAY_COLOR && p_arrays[Mesh::ARRAY_COLOR].get_type() == Variant::PACKED_COLOR_ARRAY) {
		PackedColorArray c_arr = p_arrays[Mesh::ARRAY_COLOR];
		if (c_arr.size() == vcount) {
			has_cols = true;
			src_cols = c_arr;
		}
	}

	std::unordered_map<Vec4iKey, int32_t, Vec4iKeyHash> weld;
	weld.reserve(vcount);
	std::vector<Vector3> w_verts;
	std::vector<Vector3> w_norms;
	std::vector<Color> w_cols;
	std::vector<int> counts;
	w_verts.reserve(vcount);
	w_norms.reserve(vcount);
	counts.reserve(vcount);
	if (has_cols) w_cols.reserve(vcount);

	std::vector<int32_t> remap(vcount, 0);
	const Vector3 *v_r = verts.ptr();
	const Vector3 *n_r = norms.ptr();
	const Color *c_r = has_cols ? src_cols.ptr() : nullptr;

	for (int i = 0; i < vcount; ++i) {
		const Vector3 &p = v_r[i];
		const Vector3 &n = n_r[i];
		int32_t sector = 0;
		if (p_split_normals) {
			sector = (n.y > 0.5f) ? 1 : ((n.y < -0.5f) ? -1 : 0);
		}
		Vec3iKey q = quantize_vec(p, 0.0001);
		Vec4iKey key{q.x, q.y, q.z, sector};
		auto it = weld.find(key);
		if (it == weld.end()) {
			int32_t at = static_cast<int32_t>(w_verts.size());
			weld.emplace(key, at);
			w_verts.push_back(p);
			w_norms.push_back(n);
			counts.push_back(1);
			if (has_cols) {
				const Color &c = c_r[i];
				w_cols.push_back(Color(c.r, c.g, c.b, 1.0f));
			}
			remap[i] = at;
		} else {
			int32_t at = it->second;
			w_norms[at] += n;
			counts[at] += 1;
			if (has_cols) {
				const Color &c = c_r[i];
				w_cols[at] = Color(w_cols[at].r + c.r, w_cols[at].g + c.g, w_cols[at].b + c.b, 1.0f);
			}
			remap[i] = at;
		}
	}

	const int wcount = static_cast<int>(w_verts.size());
	PackedVector3Array out_verts;
	out_verts.resize(wcount);
	PackedVector3Array out_norms;
	out_norms.resize(wcount);
	PackedColorArray out_cols;
	if (has_cols) out_cols.resize(wcount);

	Vector3 *ov_w = out_verts.ptrw();
	Vector3 *on_w = out_norms.ptrw();
	Color *oc_w = has_cols ? out_cols.ptrw() : nullptr;

	for (int i = 0; i < wcount; ++i) {
		ov_w[i] = w_verts[i];
		on_w[i] = (w_norms[i].length_squared() > 1e-12f) ? w_norms[i].normalized() : Vector3(0.0f, 1.0f, 0.0f);
		if (has_cols) {
			if (counts[i] > 1) {
				float inv = 1.0f / float(counts[i]);
				oc_w[i] = Color(w_cols[i].r * inv, w_cols[i].g * inv, w_cols[i].b * inv, 1.0f);
			} else {
				oc_w[i] = w_cols[i];
			}
		}
	}

	const int icount = idx.size();
	const int32_t *idx_r = idx.ptr();
	std::vector<int32_t> w_idx_vec;
	w_idx_vec.reserve(icount);
	for (int t = 0; t <= icount - 3; t += 3) {
		int i0 = idx_r[t], i1 = idx_r[t + 1], i2 = idx_r[t + 2];
		if (i0 < 0 || i0 >= vcount || i1 < 0 || i1 >= vcount || i2 < 0 || i2 >= vcount) continue;
		int32_t ia = remap[i0];
		int32_t ib = remap[i1];
		int32_t ic = remap[i2];
		if (ia != ib && ib != ic && ic != ia) {
			w_idx_vec.push_back(ia);
			w_idx_vec.push_back(ib);
			w_idx_vec.push_back(ic);
		}
	}
	PackedInt32Array out_idx;
	out_idx.resize(static_cast<int>(w_idx_vec.size()));
	if (!w_idx_vec.empty()) {
		std::memcpy(out_idx.ptrw(), w_idx_vec.data(), w_idx_vec.size() * sizeof(int32_t));
	}

	out[Mesh::ARRAY_VERTEX] = out_verts;
	out[Mesh::ARRAY_NORMAL] = out_norms;
	if (has_cols) out[Mesh::ARRAY_COLOR] = out_cols;
	out[Mesh::ARRAY_INDEX] = out_idx;
	return out;
}

PackedColorArray WorldAssetsNative::bake_uv_colors(const Array &p_arrays, const Ref<Image> &p_img, const Color &p_mean) const {
	if (p_arrays.size() <= Mesh::ARRAY_TEX_UV ||
		p_arrays[Mesh::ARRAY_VERTEX].get_type() != Variant::PACKED_VECTOR3_ARRAY ||
		p_arrays[Mesh::ARRAY_TEX_UV].get_type() != Variant::PACKED_VECTOR2_ARRAY ||
		p_arrays[Mesh::ARRAY_INDEX].get_type() != Variant::PACKED_INT32_ARRAY) {
		return PackedColorArray();
	}
	PackedVector3Array v_arr = p_arrays[Mesh::ARRAY_VERTEX];
	PackedVector2Array uv_arr = p_arrays[Mesh::ARRAY_TEX_UV];
	PackedInt32Array idx = p_arrays[Mesh::ARRAY_INDEX];
	const int verts_count = v_arr.size();
	if (verts_count <= 0 || uv_arr.size() != verts_count) return PackedColorArray();

	bool has_img = p_img.is_valid() && !p_img->is_empty();
	int w = has_img ? p_img->get_width() : 0;
	int h = has_img ? p_img->get_height() : 0;
	if (w <= 0 || h <= 0) has_img = false;

	bool has_cols = false;
	PackedColorArray src_cols;
	if (p_arrays.size() > Mesh::ARRAY_COLOR && p_arrays[Mesh::ARRAY_COLOR].get_type() == Variant::PACKED_COLOR_ARRAY) {
		src_cols = p_arrays[Mesh::ARRAY_COLOR];
		if (src_cols.size() == verts_count) has_cols = true;
	}

	std::vector<float> sum_r(verts_count, 0.0f);
	std::vector<float> sum_g(verts_count, 0.0f);
	std::vector<float> sum_b(verts_count, 0.0f);
	std::vector<float> sum_w(verts_count, 0.0f);

	const Vector3 *v_r = v_arr.ptr();
	const Vector2 *uv_r = uv_arr.ptr();
	const int32_t *idx_r = idx.ptr();
	const int icount = idx.size();

	if (has_img && icount >= 3) {
		for (int t = 0; t <= icount - 3; t += 3) {
			int ia = idx_r[t], ib = idx_r[t + 1], ic = idx_r[t + 2];
			if (ia < 0 || ia >= verts_count || ib < 0 || ib >= verts_count || ic < 0 || ic >= verts_count) continue;
			float area = std::max(0.5f * (v_r[ib] - v_r[ia]).cross(v_r[ic] - v_r[ia]).length(), 1e-6f);
			Vector2 uvc = (uv_r[ia] + uv_r[ib] + uv_r[ic]) / 3.0f;
			int vis[3] = {ia, ib, ic};
			for (int vi : vis) {
				Color px_c = sample_image_nearest(p_img, w, h, uv_r[vi] * 0.5f + uvc * 0.5f);
				if (px_c.a > 0.05f) {
					Color tc = px_c.srgb_to_linear();
					sum_r[vi] += tc.r * area;
					sum_g[vi] += tc.g * area;
					sum_b[vi] += tc.b * area;
					sum_w[vi] += area;
				}
			}
		}
	}

	PackedColorArray out;
	out.resize(verts_count);
	Color *out_w = out.ptrw();
	const Color *sc_r = has_cols ? src_cols.ptr() : nullptr;

	for (int k = 0; k < verts_count; ++k) {
		Color tc = p_mean;
		if (sum_w[k] > 0.0f) {
			float inv = 1.0f / sum_w[k];
			tc = Color(sum_r[k] * inv, sum_g[k] * inv, sum_b[k] * inv, 1.0f);
		} else if (has_img) {
			Color c = sample_image_nearest(p_img, w, h, uv_r[k]);
			if (c.a > 0.05f) {
				tc = c.srgb_to_linear();
			}
		}
		if (has_cols) {
			const Color &vc = sc_r[k];
			out_w[k] = Color(vc.r * tc.r, vc.g * tc.g, vc.b * tc.b, 1.0f);
		} else {
			out_w[k] = Color(tc.r, tc.g, tc.b, 1.0f);
		}
	}
	return out;
}

// --- Looks ---

Variant WorldAssetsNative::looks_from_json(const Variant &p_v) const {
	if (p_v.get_type() == Variant::DICTIONARY) {
		Dictionary d = p_v;
		Dictionary out;
		Array keys = d.keys();
		for (int i = 0; i < keys.size(); ++i) {
			const Variant &k = keys[i];
			out[k] = looks_from_json(d[k]);
		}
		if (out.has("tonemap")) {
			out["tonemap"] = safe_int(double(out["tonemap"]));
		}
		return out;
	}
	if (p_v.get_type() == Variant::ARRAY) {
		Array arr = p_v;
		int n = arr.size();
		if (n == 2 && (arr[0].get_type() == Variant::FLOAT || arr[0].get_type() == Variant::INT)) {
			return Vector2(float(double(arr[0])), float(double(arr[1])));
		}
		if ((n == 3 || n == 4) && (arr[0].get_type() == Variant::FLOAT || arr[0].get_type() == Variant::INT)) {
			float a = (n == 4) ? float(double(arr[3])) : 1.0f;
			return Color(float(double(arr[0])), float(double(arr[1])), float(double(arr[2])), a);
		}
		Array out;
		out.resize(n);
		for (int i = 0; i < n; ++i) {
			out[i] = looks_from_json(arr[i]);
		}
		return out;
	}
	return p_v;
}

Variant WorldAssetsNative::blend_look_row(const Array &p_row, double p_t, bool p_morning) const {
	if (p_row.size() < 3) return Variant();
	Variant target = (p_morning && p_row[2].get_type() != Variant::NIL) ? p_row[2] : p_row[1];
	if (target.get_type() == Variant::NIL) {
		return p_row[0];
	}
	const Variant &a = p_row[0];
	if (a.get_type() == Variant::COLOR && target.get_type() == Variant::COLOR) {
		return Color(a).lerp(Color(target), float(p_t));
	}
	if (a.get_type() == Variant::VECTOR2 && target.get_type() == Variant::VECTOR2) {
		return Vector2(a).lerp(Vector2(target), float(p_t));
	}
	if (a.get_type() == Variant::VECTOR3 && target.get_type() == Variant::VECTOR3) {
		return Vector3(a).lerp(Vector3(target), float(p_t));
	}
	double da = double(a);
	double db = double(target);
	return da + (db - da) * p_t;
}

Array WorldAssetsNative::env_halves(const Color &p_amb_color, double p_amb_energy, const Color &p_sun_lin,
		const Vector3 &p_to_sun, const Dictionary &p_look) const {
	Color amb = p_amb_color.srgb_to_linear() * float(p_amb_energy);
	Color on_ground = p_sun_lin * std::max(float(p_to_sun.y), 0.0f);
	Color g(0.25f, 0.23f, 0.19f, 1.0f);
	Variant gv = p_look.get("env_ground", Variant());
	if (gv.get_type() == Variant::COLOR) {
		g = Color(gv);
	}
	Array out;
	out.append(Vector3(amb.r, amb.g, amb.b));
	out.append(Vector3(g.r * (on_ground.r + amb.r), g.g * (on_ground.g + amb.g), g.b * (on_ground.b + amb.b)));
	return out;
}

// --- PipeInsides ---

bool WorldAssetsNative::pipe_insides_wanted(const String &p_file_name, bool p_enabled) const {
	if (!p_enabled) return false;
	if (p_file_name == "electric-mining-drill-wet" || p_file_name.ends_with("-mining-drill-wet")) {
		return true;
	}
	if (!p_file_name.contains("pipe")) return false;
	return p_file_name.ends_with("-window")
		|| p_file_name.contains("pipe-ending-")
		|| p_file_name.ends_with("pipe-straight-vertical-single")
		|| p_file_name.contains("pipe-to-ground")
		|| p_file_name.ends_with("pipe-cover");
}

int WorldAssetsNative::pipe_insides_add(Array p_arrays, const AABB &p_glass_box) const {
	if (p_arrays.size() <= Mesh::ARRAY_INDEX) return 0;
	Variant v_var = p_arrays[Mesh::ARRAY_VERTEX];
	if (v_var.get_type() != Variant::PACKED_VECTOR3_ARRAY) return 0;
	PackedVector3Array verts = v_var;
	const int count = verts.size();
	if (count < 3) return 0;

	PackedInt32Array idx;
	if (p_arrays[Mesh::ARRAY_INDEX].get_type() == Variant::PACKED_INT32_ARRAY &&
		!PackedInt32Array(p_arrays[Mesh::ARRAY_INDEX]).is_empty()) {
		idx = p_arrays[Mesh::ARRAY_INDEX];
	} else {
		idx.resize(count);
		int32_t *iw = idx.ptrw();
		for (int i = 0; i < count; ++i) iw[i] = i;
	}
	const int tri_count = idx.size() / 3;
	if (tri_count <= 0) return 0;

	const Vector3 *v_r = verts.ptr();
	const int32_t *idx_r = idx.ptr();

	std::vector<Vec3iKey> qverts(count);
	for (int v = 0; v < count; ++v) {
		qverts[v] = quantize_vec(v_r[v], PIPE_INSIDES_WELD);
	}

	std::unordered_set<TriKey, TriKeyHash> seen;
	seen.reserve(tri_count);
	for (int t = 0; t < tri_count; ++t) {
		int i0 = idx_r[t * 3], i1 = idx_r[t * 3 + 1], i2 = idx_r[t * 3 + 2];
		if (i0 < 0 || i0 >= count || i1 < 0 || i1 >= count || i2 < 0 || i2 >= count) continue;
		const Vec3iKey &qa = qverts[i0];
		const Vec3iKey &qb = qverts[i1];
		const Vec3iKey &qc = qverts[i2];
		if (qa == qb || qb == qc || qa == qc) continue;
		seen.insert(make_tri_key(qa, qb, qc));
	}
	int pairs = 0;
	for (int t = 0; t < tri_count; ++t) {
		int i0 = idx_r[t * 3], i1 = idx_r[t * 3 + 1], i2 = idx_r[t * 3 + 2];
		if (i0 < 0 || i0 >= count || i1 < 0 || i1 >= count || i2 < 0 || i2 >= count) continue;
		const Vec3iKey &qa = qverts[i0];
		const Vec3iKey &qb = qverts[i1];
		const Vec3iKey &qc = qverts[i2];
		if (qa == qb || qb == qc || qa == qc) continue;
		if (seen.find(make_tri_key(qa, qc, qb)) != seen.end()) {
			pairs += 1;
		}
	}
	if (pairs * 4 >= tri_count) {
		return 0;
	}

	if (p_glass_box.size != Vector3()) {
		AABB mesh_box(v_r[0], Vector3());
		for (int v = 1; v < count; ++v) mesh_box.expand_to(v_r[v]);
		bool horizontal = mesh_box.size.x >= mesh_box.size.z;
		Vector3 gb_end = p_glass_box.get_end();
		double span_lo = (horizontal ? p_glass_box.position.x : p_glass_box.position.z) - 0.02;
		double span_hi = (horizontal ? gb_end.x : gb_end.z) + 0.02;
		double cy = std::max(double(gb_end.y) - 0.36, 0.0);
		int inward_tris = 0;
		for (int t = 0; t < tri_count; ++t) {
			int i0 = idx_r[t * 3], i1 = idx_r[t * 3 + 1], i2 = idx_r[t * 3 + 2];
			if (i0 < 0 || i0 >= count || i1 < 0 || i1 >= count || i2 < 0 || i2 >= count) continue;
			const Vector3 &a = v_r[i0];
			const Vector3 &b = v_r[i1];
			const Vector3 &c = v_r[i2];
			Vector3 cent = (a + b + c) / 3.0f;
			double along = horizontal ? cent.x : cent.z;
			if (along < span_lo || along > span_hi || cent.y > gb_end.y) continue;
			Vector3 fn = (c - a).cross(b - a);
			double len_sq = fn.length_squared();
			if (len_sq < 1e-14) continue;
			fn /= float(std::sqrt(len_sq));
			Vector2 rad(horizontal ? cent.z : cent.x, float(double(cent.y) - cy));
			double r = rad.length();
			if (r <= 0.05) continue;
			Vector2 n2(horizontal ? fn.z : fn.x, fn.y);
			if (n2.dot(rad / float(r)) < -0.35f) {
				inward_tris += 1;
				if (inward_tris >= 4) return 0;
			}
		}
	}

	for (int t = 0; t < Mesh::ARRAY_MAX; ++t) {
		if (t == Mesh::ARRAY_INDEX || p_arrays[t].get_type() == Variant::NIL) continue;
		Variant data = p_arrays[t];
		if (t == Mesh::ARRAY_NORMAL && data.get_type() == Variant::PACKED_VECTOR3_ARRAY) {
			PackedVector3Array nsrc = data;
			if (nsrc.size() != count) continue;
			PackedVector3Array ndst;
			ndst.resize(count * 2);
			Vector3 *nw = ndst.ptrw();
			const Vector3 *nr = nsrc.ptr();
			for (int i = 0; i < count; ++i) {
				nw[i] = nr[i];
				nw[count + i] = -nr[i];
			}
			p_arrays[Mesh::ARRAY_NORMAL] = ndst;
		} else if (t == Mesh::ARRAY_TANGENT && data.get_type() == Variant::PACKED_FLOAT32_ARRAY &&
				   PackedFloat32Array(data).size() == count * 4) {
			PackedFloat32Array tsrc = data;
			PackedFloat32Array tdst;
			tdst.resize(count * 8);
			float *tw = tdst.ptrw();
			const float *tr = tsrc.ptr();
			for (int i = 0; i < count; ++i) {
				int base = i * 4;
				int b2 = (count + i) * 4;
				tw[base] = tr[base];
				tw[base + 1] = tr[base + 1];
				tw[base + 2] = tr[base + 2];
				tw[base + 3] = tr[base + 3];
				tw[b2] = -tr[base];
				tw[b2 + 1] = -tr[base + 1];
				tw[b2 + 2] = -tr[base + 2];
				tw[b2 + 3] = tr[base + 3];
			}
			p_arrays[Mesh::ARRAY_TANGENT] = tdst;
		} else if (data.get_type() == Variant::PACKED_VECTOR3_ARRAY) {
			PackedVector3Array src = data;
			PackedVector3Array copy = src.duplicate();
			copy.append_array(src);
			p_arrays[t] = copy;
		} else if (data.get_type() == Variant::PACKED_VECTOR2_ARRAY) {
			PackedVector2Array src = data;
			PackedVector2Array copy = src.duplicate();
			copy.append_array(src);
			p_arrays[t] = copy;
		} else if (data.get_type() == Variant::PACKED_COLOR_ARRAY) {
			PackedColorArray src = data;
			PackedColorArray copy = src.duplicate();
			copy.append_array(src);
			p_arrays[t] = copy;
		} else if (data.get_type() == Variant::PACKED_FLOAT32_ARRAY) {
			PackedFloat32Array src = data;
			PackedFloat32Array copy = src.duplicate();
			copy.append_array(src);
			p_arrays[t] = copy;
		} else if (data.get_type() == Variant::PACKED_INT32_ARRAY) {
			PackedInt32Array src = data;
			PackedInt32Array copy = src.duplicate();
			copy.append_array(src);
			p_arrays[t] = copy;
		} else if (data.get_type() == Variant::PACKED_BYTE_ARRAY) {
			PackedByteArray src = data;
			PackedByteArray copy = src.duplicate();
			copy.append_array(src);
			p_arrays[t] = copy;
		}
	}

	PackedInt32Array out_idx;
	out_idx.resize(tri_count * 6);
	int32_t *ow = out_idx.ptrw();
	for (int t = 0; t < tri_count; ++t) {
		int s = t * 3;
		int d = tri_count * 3 + s;
		int32_t a = idx_r[s];
		int32_t b = idx_r[s + 1];
		int32_t c = idx_r[s + 2];
		ow[s] = a;
		ow[s + 1] = b;
		ow[s + 2] = c;
		ow[d] = a + count;
		ow[d + 1] = c + count;
		ow[d + 2] = b + count;
	}
	p_arrays[Mesh::ARRAY_INDEX] = out_idx;
	return tri_count;
}

// --- PipeCovers ---

Array WorldAssetsNative::pipe_cover_ports(const Variant &p_fb, const String &p_type, int p_fa) const {
	Array out;
	if (p_fb.get_type() != Variant::ARRAY) return out;
	if (p_type == "mining-drill" && (p_fa & 1) == 0) return out;
	bool crafter = (p_type == "assembling-machine" || p_type == "furnace");
	Array fb = p_fb;
	for (int i = 0; i < fb.size(); ++i) {
		if (fb[i].get_type() != Variant::ARRAY) continue;
		Array c = fb[i];
		if (c.size() < 3) continue;
		if (crafter) {
			String flow = (c.size() > 3) ? String(c[3]) : String("b");
			bool used = ((p_fa & 1) != 0 && flow != "o") || ((p_fa & 2) != 0 && flow != "i");
			if (!used) continue;
		}
		Array entry;
		entry.append(Vector2(float(double(c[0])), float(double(c[1]))));
		entry.append(safe_int(double(c[2])));
		entry.append(i);
		out.append(entry);
	}
	return out;
}

Array WorldAssetsNative::pipe_cover_places(const Array &p_port_list, int p_covers, const Transform3D &p_base) const {
	Array out;
	for (int i = 0; i < p_port_list.size(); ++i) {
		Array port = p_port_list[i];
		if (port.size() < 3) continue;
		int bit = safe_int(double(port[2]));
		if (bit < 0 || bit >= 31 || (p_covers & (1 << bit)) == 0) continue;
		Vector2 at = port[0];
		int dir = safe_int(double(port[1]));
		double yaw = -double(dir) / 16.0 * TAU_VAL;
		Transform3D local(Basis(Vector3(0, 1, 0), float(yaw)), Vector3(at.x, 0.0f, at.y));
		out.append(p_base * local);
	}
	return out;
}

Array WorldAssetsNative::pipe_cover_extract_cap(const Array &p_ending_surfaces, const Array &p_straight_surfaces,
		bool p_ending_doubled_hint, bool p_flush_edge, double p_cap_edge_z) const {
	std::unordered_map<TriKey, int, TriKeyHash> known;
	std::unordered_set<TriKey, TriKeyHash> straight_dir_set;

	auto read_tris = [](const Array &surf, PackedVector3Array &pos, PackedInt32Array &idx, int &count) -> bool {
		if (surf.size() <= Mesh::ARRAY_VERTEX || surf[Mesh::ARRAY_VERTEX].get_type() != Variant::PACKED_VECTOR3_ARRAY) return false;
		pos = surf[Mesh::ARRAY_VERTEX];
		if (surf.size() > Mesh::ARRAY_INDEX && surf[Mesh::ARRAY_INDEX].get_type() == Variant::PACKED_INT32_ARRAY) {
			idx = surf[Mesh::ARRAY_INDEX];
		}
		count = idx.is_empty() ? pos.size() : idx.size();
		return count >= 3;
	};

	auto tri_key_at = [](const Vector3 *pr, const int32_t *ir, int icount, int vcount, int t) -> TriKey {
		int i0 = (icount > 0) ? ir[t] : t;
		int i1 = (icount > 0) ? ir[t + 1] : t + 1;
		int i2 = (icount > 0) ? ir[t + 2] : t + 2;
		i0 = std::clamp(i0, 0, vcount - 1);
		i1 = std::clamp(i1, 0, vcount - 1);
		i2 = std::clamp(i2, 0, vcount - 1);
		return make_tri_key(quantize_vec(pr[i0], PIPE_COVERS_SAME),
			quantize_vec(pr[i1], PIPE_COVERS_SAME),
			quantize_vec(pr[i2], PIPE_COVERS_SAME));
	};

	for (int s = 0; s < p_straight_surfaces.size(); ++s) {
		PackedVector3Array pos;
		PackedInt32Array idx;
		int count = 0;
		if (!read_tris(p_straight_surfaces[s], pos, idx, count)) continue;
		const Vector3 *pr = pos.ptr();
		const int32_t *ir = idx.is_empty() ? nullptr : idx.ptr();
		int icount = idx.size();
		int vcount = pos.size();
		for (int t = 0; t <= count - 3; t += 3) {
			TriKey key = tri_key_at(pr, ir, icount, vcount, t);
			known[key] += 1;
			straight_dir_set.insert(key);
		}
	}

	bool straight_has_rev = false;
	for (const TriKey &k : straight_dir_set) {
		if (straight_dir_set.find(reverse_tri_key(k)) != straight_dir_set.end()) {
			straight_has_rev = true;
			break;
		}
	}

	bool ending_doubled = p_ending_doubled_hint;
	if (!ending_doubled && !straight_has_rev && !straight_dir_set.empty()) {
		std::unordered_set<TriKey, TriKeyHash> ending_dir_set;
		for (int s = 0; s < p_ending_surfaces.size(); ++s) {
			PackedVector3Array pos;
			PackedInt32Array idx;
			int count = 0;
			if (!read_tris(p_ending_surfaces[s], pos, idx, count)) continue;
			const Vector3 *pr = pos.ptr();
			const int32_t *ir = idx.is_empty() ? nullptr : idx.ptr();
			int icount = idx.size();
			int vcount = pos.size();
			for (int t = 0; t <= count - 3; t += 3) {
				ending_dir_set.insert(tri_key_at(pr, ir, icount, vcount, t));
			}
		}
		int matched_fwd = 0, matched_both = 0;
		for (const TriKey &k : straight_dir_set) {
			if (ending_dir_set.find(k) != ending_dir_set.end()) {
				matched_fwd += 1;
				if (ending_dir_set.find(reverse_tri_key(k)) != ending_dir_set.end()) {
					matched_both += 1;
				}
			}
		}
		if (matched_fwd > 0 && matched_both * 10 >= matched_fwd * 9) {
			ending_doubled = true;
		}
	}

	if (ending_doubled) {
		for (int s = 0; s < p_straight_surfaces.size(); ++s) {
			PackedVector3Array pos;
			PackedInt32Array idx;
			int count = 0;
			if (!read_tris(p_straight_surfaces[s], pos, idx, count)) continue;
			const Vector3 *pr = pos.ptr();
			const int32_t *ir = idx.is_empty() ? nullptr : idx.ptr();
			int icount = idx.size();
			int vcount = pos.size();
			for (int t = 0; t <= count - 3; t += 3) {
				TriKey rkey = reverse_tri_key(tri_key_at(pr, ir, icount, vcount, t));
				known[rkey] += 1;
			}
		}
	}

	std::vector<std::pair<int, PackedInt32Array>> kept;
	AABB box;
	bool any = false;

	for (int s = 0; s < p_ending_surfaces.size(); ++s) {
		PackedVector3Array pos;
		PackedInt32Array idx;
		int count = 0;
		if (!read_tris(p_ending_surfaces[s], pos, idx, count)) continue;
		const Vector3 *pr = pos.ptr();
		const int32_t *ir = idx.is_empty() ? nullptr : idx.ptr();
		int icount = idx.size();
		int vcount = pos.size();
		std::vector<int32_t> picked_vec;
		for (int t = 0; t <= count - 3; t += 3) {
			TriKey key = tri_key_at(pr, ir, icount, vcount, t);
			auto it = known.find(key);
			if (it != known.end() && it->second > 0) {
				it->second -= 1;
				continue;
			}
			for (int k = 0; k < 3; ++k) {
				int v = std::clamp((icount > 0) ? ir[t + k] : (t + k), 0, vcount - 1);
				picked_vec.push_back(v);
				if (any) {
					box.expand_to(pr[v]);
				} else {
					box = AABB(pr[v], Vector3());
					any = true;
				}
			}
		}
		if (!picked_vec.empty()) {
			PackedInt32Array picked;
			picked.resize(static_cast<int>(picked_vec.size()));
			std::memcpy(picked.ptrw(), picked_vec.data(), picked_vec.size() * sizeof(int32_t));
			kept.emplace_back(s, picked);
		}
	}

	if (!any) {
		AABB end_box;
		bool end_first = true;
		for (int s = 0; s < p_ending_surfaces.size(); ++s) {
			Array surf = p_ending_surfaces[s];
			if (surf.size() <= Mesh::ARRAY_VERTEX || surf[Mesh::ARRAY_VERTEX].get_type() != Variant::PACKED_VECTOR3_ARRAY) continue;
			PackedVector3Array pos = surf[Mesh::ARRAY_VERTEX];
			const Vector3 *pr = pos.ptr();
			for (int i = 0; i < pos.size(); ++i) {
				if (end_first) {
					end_box = AABB(pr[i], Vector3());
					end_first = false;
				} else {
					end_box.expand_to(pr[i]);
				}
			}
		}
		if (!end_first) {
			bool horiz = end_box.size.x > end_box.size.z;
			Vector3 eb_end = end_box.get_end();
			double lo = horiz ? end_box.position.x : end_box.position.z;
			double hi = horiz ? eb_end.x : eb_end.z;
			bool close_is_lo = std::abs(hi) >= std::abs(lo);
			double edge = close_is_lo ? lo : hi;
			for (int s = 0; s < p_ending_surfaces.size(); ++s) {
				PackedVector3Array pos;
				PackedInt32Array idx;
				int count = 0;
				if (!read_tris(p_ending_surfaces[s], pos, idx, count)) continue;
				const Vector3 *pr = pos.ptr();
				const int32_t *ir = idx.is_empty() ? nullptr : idx.ptr();
				int icount = idx.size();
				int vcount = pos.size();
				std::vector<int32_t> picked_vec;
				for (int t = 0; t <= count - 3; t += 3) {
					int vs[3] = {
						std::clamp((icount > 0) ? ir[t] : t, 0, vcount - 1),
						std::clamp((icount > 0) ? ir[t + 1] : t + 1, 0, vcount - 1),
						std::clamp((icount > 0) ? ir[t + 2] : t + 2, 0, vcount - 1)
					};
					bool inside = true;
					for (int k = 0; k < 3; ++k) {
						double coord = horiz ? pr[vs[k]].x : pr[vs[k]].z;
						if ((close_is_lo && coord > edge + 0.15) || (!close_is_lo && coord < edge - 0.15)) {
							inside = false;
							break;
						}
					}
					if (!inside) continue;
					for (int k = 0; k < 3; ++k) {
						picked_vec.push_back(vs[k]);
						if (any) box.expand_to(pr[vs[k]]);
						else { box = AABB(pr[vs[k]], Vector3()); any = true; }
					}
				}
				if (!picked_vec.empty()) {
					PackedInt32Array picked;
					picked.resize(static_cast<int>(picked_vec.size()));
					std::memcpy(picked.ptrw(), picked_vec.data(), picked_vec.size() * sizeof(int32_t));
					kept.emplace_back(s, picked);
				}
			}
		}
	}

	if (!any) return Array();

	Vector3 axial_sum(0, 0, 0);
	int axial_count = 0;
	Vector3 cent_sum(0, 0, 0);
	int cent_count = 0;
	for (const auto &entry : kept) {
		Array surf = p_ending_surfaces[entry.first];
		PackedVector3Array pos = surf[Mesh::ARRAY_VERTEX];
		const Vector3 *pr = pos.ptr();
		const int32_t *pk = entry.second.ptr();
		for (int t = 0; t <= entry.second.size() - 3; t += 3) {
			const Vector3 &p0 = pr[pk[t]];
			const Vector3 &p1 = pr[pk[t + 1]];
			const Vector3 &p2 = pr[pk[t + 2]];
			Vector3 cent = (p0 + p1 + p2) / 3.0f;
			cent_sum += cent;
			cent_count += 1;
			Vector3 n = (p1 - p0).cross(p2 - p0);
			double nlen = n.length();
			if (nlen > 1e-8 && (std::abs(double(n.x)) > 0.5 * nlen || std::abs(double(n.z)) > 0.5 * nlen)) {
				axial_sum += cent;
				axial_count += 1;
			}
		}
	}
	Vector3 mid = (axial_count > 0) ? (axial_sum / float(axial_count))
		: ((cent_count > 0) ? (cent_sum / float(cent_count)) : box.get_center());
	double turn = 0.0;
	if (std::abs(double(mid.x)) > std::abs(double(mid.z))) {
		turn = (mid.x < 0.0f) ? (PI_VAL / 2.0) : (-PI_VAL / 2.0);
	} else if (mid.z > 0.0f) {
		turn = PI_VAL;
	}
	Basis basis(Vector3(0, 1, 0), float(turn));

	double rot_min_z = std::numeric_limits<double>::infinity();
	double rot_max_z = -std::numeric_limits<double>::infinity();
	for (const auto &entry : kept) {
		Array surf = p_ending_surfaces[entry.first];
		PackedVector3Array pos = surf[Mesh::ARRAY_VERTEX];
		const Vector3 *pr = pos.ptr();
		const int32_t *pk = entry.second.ptr();
		for (int i = 0; i < entry.second.size(); ++i) {
			double rz = basis.xform(pr[pk[i]]).z;
			rot_min_z = std::min(rot_min_z, rz);
			rot_max_z = std::max(rot_max_z, rz);
		}
	}

	double plate_z = dominant_plate_z(p_ending_surfaces, kept, basis, rot_min_z, rot_min_z + 0.35);
	if (rot_max_z - rot_min_z > 0.30) {
		double max_cap_z = std::max(rot_min_z + 0.25, plate_z + 0.14);
		std::vector<std::pair<int, PackedInt32Array>> trimmed;
		double new_min_z = std::numeric_limits<double>::infinity();
		for (const auto &entry : kept) {
			Array surf = p_ending_surfaces[entry.first];
			PackedVector3Array pos = surf[Mesh::ARRAY_VERTEX];
			const Vector3 *pr = pos.ptr();
			const int32_t *pk = entry.second.ptr();
			std::vector<int32_t> keep_tris;
			for (int t = 0; t <= entry.second.size() - 3; t += 3) {
				int v0 = pk[t], v1 = pk[t + 1], v2 = pk[t + 2];
				double z0 = basis.xform(pr[v0]).z;
				double z1 = basis.xform(pr[v1]).z;
				double z2 = basis.xform(pr[v2]).z;
				if (z0 <= max_cap_z && z1 <= max_cap_z && z2 <= max_cap_z) {
					keep_tris.push_back(v0);
					keep_tris.push_back(v1);
					keep_tris.push_back(v2);
					new_min_z = std::min(new_min_z, std::min(z0, std::min(z1, z2)));
				}
			}
			if (!keep_tris.empty()) {
				PackedInt32Array kt;
				kt.resize(static_cast<int>(keep_tris.size()));
				std::memcpy(kt.ptrw(), keep_tris.data(), keep_tris.size() * sizeof(int32_t));
				trimmed.emplace_back(entry.first, kt);
			}
		}
		kept = std::move(trimmed);
		rot_min_z = new_min_z;
	}

	if (kept.empty() || !std::isfinite(rot_min_z)) {
		return Array();
	}
	plate_z = dominant_plate_z(p_ending_surfaces, kept, basis, rot_min_z, std::numeric_limits<double>::infinity());
	if (p_flush_edge && cap_detail_inward(p_ending_surfaces, kept, basis, plate_z)) {
		basis = Basis(Vector3(0, 1, 0), float(PI_VAL)) * basis;
		double flip_min_z = std::numeric_limits<double>::infinity();
		for (const auto &entry : kept) {
			Array surf = p_ending_surfaces[entry.first];
			PackedVector3Array pos = surf[Mesh::ARRAY_VERTEX];
			const Vector3 *pr = pos.ptr();
			const int32_t *pk = entry.second.ptr();
			for (int i = 0; i < entry.second.size(); ++i) {
				flip_min_z = std::min(flip_min_z, double(basis.xform(pr[pk[i]]).z));
			}
		}
		plate_z = dominant_plate_z(p_ending_surfaces, kept, basis, flip_min_z, std::numeric_limits<double>::infinity());
	}

	double target_z = p_cap_edge_z;
	double straight_min_z = std::numeric_limits<double>::infinity();
	for (int s = 0; s < p_straight_surfaces.size(); ++s) {
		Array surf = p_straight_surfaces[s];
		if (surf.size() <= Mesh::ARRAY_VERTEX || surf[Mesh::ARRAY_VERTEX].get_type() != Variant::PACKED_VECTOR3_ARRAY) continue;
		PackedVector3Array spos = surf[Mesh::ARRAY_VERTEX];
		const Vector3 *spr = spos.ptr();
		for (int i = 0; i < spos.size(); ++i) {
			straight_min_z = std::min(straight_min_z, double(basis.xform(spr[i]).z));
		}
	}
	if (std::isfinite(straight_min_z) && straight_min_z < -0.50 && straight_min_z >= -0.60) {
		target_z = std::min(target_z, straight_min_z - 0.005);
	}
	float shift_z = p_flush_edge ? float(target_z - plate_z) : 0.0f;

	Array out;
	for (const auto &entry : kept) {
		int s = entry.first;
		Array arrays = only_mesh_arrays(p_ending_surfaces[s], entry.second);
		PackedVector3Array pos = arrays[Mesh::ARRAY_VERTEX];
		Vector3 *pw = pos.ptrw();
		for (int i = 0; i < pos.size(); ++i) {
			Vector3 p = basis.xform(pw[i]);
			p.z += shift_z;
			pw[i] = p;
		}
		arrays[Mesh::ARRAY_VERTEX] = pos;
		if (arrays[Mesh::ARRAY_NORMAL].get_type() == Variant::PACKED_VECTOR3_ARRAY) {
			PackedVector3Array nor = arrays[Mesh::ARRAY_NORMAL];
			Vector3 *nw = nor.ptrw();
			for (int i = 0; i < nor.size(); ++i) nw[i] = basis.xform(nw[i]);
			arrays[Mesh::ARRAY_NORMAL] = nor;
		}
		if (arrays[Mesh::ARRAY_TANGENT].get_type() == Variant::PACKED_FLOAT32_ARRAY) {
			PackedFloat32Array tan = arrays[Mesh::ARRAY_TANGENT];
			float *tw = tan.ptrw();
			for (int i = 0; i <= tan.size() - 4; i += 4) {
				Vector3 v = basis.xform(Vector3(tw[i], tw[i + 1], tw[i + 2]));
				tw[i] = v.x;
				tw[i + 1] = v.y;
				tw[i + 2] = v.z;
			}
			arrays[Mesh::ARRAY_TANGENT] = tan;
		}
		pipe_insides_add(arrays, AABB());
		Array item;
		item.append(s);
		item.append(arrays);
		out.append(item);
	}
	return out;
}

// --- DecorSheetBaker ---

Dictionary WorldAssetsNative::decor_bgra_to_rgba_and_check(const PackedByteArray &p_bytes, int p_width, int p_height, bool p_swap_bgra) const {
	Dictionary res;
	if (p_width <= 0 || p_height <= 0) {
		res["empty"] = true;
		res["data"] = PackedByteArray();
		return res;
	}
	int64_t expected64 = static_cast<int64_t>(p_width) * static_cast<int64_t>(p_height) * 4;
	if (expected64 <= 0 || expected64 > 256LL * 1024LL * 1024LL || p_bytes.size() != expected64) {
		res["empty"] = true;
		res["data"] = PackedByteArray();
		return res;
	}
	int expected = static_cast<int>(expected64);
	PackedByteArray data;
	bool any_visible = false;
	if (p_swap_bgra) {
		data.resize(expected);
		uint8_t *w = data.ptrw();
		const uint8_t *r = p_bytes.ptr();
		for (int i = 0; i < expected; i += 4) {
			w[i] = r[i + 2];
			w[i + 1] = r[i + 1];
			w[i + 2] = r[i];
			w[i + 3] = r[i + 3];
			if (w[i + 3] != 0) any_visible = true;
		}
	} else {
		data = p_bytes;
		const uint8_t *r = data.ptr();
		for (int i = 0; i < expected; i += 4) {
			if (r[i + 3] != 0) {
				any_visible = true;
				break;
			}
		}
	}
	res["empty"] = !any_visible;
	res["data"] = data;
	return res;
}

// --- UpsGovernor ---

Array WorldAssetsNative::governor_order(bool p_last, bool p_v2, bool p_fullsim) const {
	struct StepDef { const char *knob; double val; bool is_int; };
	static const StepDef STEPS_V1[] = {
		{"rate", 1, true}, {"rate", 2, true}, {"map", 2.0, false}, {"rate", 3, true},
		{"entity", 128, true}, {"updates", 3000, true}, {"far", 96, true}, {"map", 4.0, false},
		{"entity", 96, true}, {"updates", 1500, true}, {"far", 64, true}, {"entity", 64, true},
		{"view", 7, true}, {"far", 32, true}, {"view", 5, true}, {"fps", 45, true}
	};
	static const StepDef STEPS_V2[] = {
		{"rate", 1, true}, {"rate", 2, true}, {"map", 2.0, false}, {"near", 96, true},
		{"rate", 3, true}, {"entity", 128, true}, {"updates", 3000, true}, {"near", 64, true},
		{"map", 4.0, false}, {"entity", 96, true}, {"updates", 1500, true}, {"near", 48, true},
		{"entity", 64, true}, {"view", 7, true}, {"view", 5, true}, {"fps", 45, true},
		{"far", 96, true}, {"far", 64, true}, {"far", 32, true}
	};

	std::vector<StepDef> base;
	if (p_fullsim) {
		base.push_back({"fullsim", 0.5, false});
		base.push_back({"fullsim", 0.0, false});
	}
	if (p_v2) {
		for (const auto &s : STEPS_V2) base.push_back(s);
	} else {
		for (const auto &s : STEPS_V1) base.push_back(s);
	}

	auto to_arr = [](const StepDef &s) {
		Array pair;
		pair.append(String(s.knob));
		if (s.is_int) pair.append(static_cast<int>(s.val));
		else pair.append(s.val);
		return pair;
	};

	Array out;
	if (!p_last) {
		for (const auto &s : base) out.append(to_arr(s));
		return out;
	}
	std::vector<StepDef> belts;
	for (const auto &s : base) {
		if (std::strcmp(s.knob, "far") == 0 || std::strcmp(s.knob, "updates") == 0) {
			belts.push_back(s);
		} else {
			out.append(to_arr(s));
		}
	}
	for (const auto &s : belts) out.append(to_arr(s));
	return out;
}

double WorldAssetsNative::governor_limit_with(const String &p_knob, double p_now, double p_value) const {
	if (p_knob == "map" || p_knob == "rate") {
		return std::max(p_now, p_value);
	}
	if (p_knob == "fps" && p_now <= 0.0) {
		return p_value;
	}
	return std::min(p_now, p_value);
}

double WorldAssetsNative::governor_measure_ups(const Array &p_samples, double p_clock, double p_window, bool p_governor_v2) const {
	const int n = p_samples.size();
	if (n < 2) return 0.0;
	int from = n - 1;
	while (from > 0) {
		Array s = p_samples[from];
		if (p_clock - double(s[0]) >= p_window) break;
		from -= 1;
	}
	Array first = p_samples[from];
	Array last = p_samples[n - 1];
	double secs = double(last[0]) - double(first[0]);
	if (secs < p_window * 0.9 || secs <= 0.0) return 0.0;

	bool prev_stalled = false;
	for (int i = from + 1; i < n; ++i) {
		Array cur = p_samples[i];
		Array prev = p_samples[i - 1];
		double dt = double(cur[0]) - double(prev[0]);
		if (safe_int(double(cur[1])) <= safe_int(double(prev[1]))) {
			if (p_governor_v2) {
				if (dt > 0.6 || (prev_stalled && dt >= 0.25)) return 0.0;
				prev_stalled = (dt >= 0.25);
			} else if (dt > 0.2) {
				return 0.0;
			}
		} else {
			prev_stalled = false;
		}
	}
	return double(safe_int(double(last[1])) - safe_int(double(first[1]))) / secs;
}

// --- Predicted ---

Dictionary WorldAssetsNative::predicted_unpaid_counts(const PackedStringArray &p_items) const {
	Dictionary out;
	for (int i = 0; i < p_items.size(); ++i) {
		const String &item = p_items[i];
		out[item] = safe_int(double(out.get(item, 0))) + 1;
	}
	return out;
}

int WorldAssetsNative::predicted_find_spend_idx(const PackedVector2Array &p_positions, const PackedInt32Array &p_proto_ids,
		const PackedByteArray &p_built_flags, int p_proto_id, const Vector2 &p_pos) const {
	int n = std::min({p_positions.size(), p_proto_ids.size(), p_built_flags.size()});
	const Vector2 *pr = p_positions.ptr();
	const int32_t *idr = p_proto_ids.ptr();
	const uint8_t *br = p_built_flags.ptr();
	for (int i = 0; i < n; ++i) {
		if (br[i] == 0 && idr[i] == p_proto_id && pr[i].distance_squared_to(p_pos) < 0.01f) {
			return i;
		}
	}
	return -1;
}

PackedInt32Array WorldAssetsNative::predicted_prune_spends(const PackedInt32Array &p_ticks, const PackedInt32Array &p_msecs,
		const PackedByteArray &p_built_flags, int p_server_tick, int p_now_msec,
		int p_refused_ticks, int p_refused_msec, int p_give_up_msec) const {
	int n = std::min({p_ticks.size(), p_msecs.size(), p_built_flags.size()});
	const int32_t *tr = p_ticks.ptr();
	const int32_t *mr = p_msecs.ptr();
	const uint8_t *br = p_built_flags.ptr();
	std::vector<int32_t> keep;
	keep.reserve(n);
	for (int i = 0; i < n; ++i) {
		int age = p_now_msec - mr[i];
		bool drop = (age >= p_give_up_msec) || (br[i] == 0 && (p_server_tick - tr[i] >= p_refused_ticks) && age >= p_refused_msec);
		if (!drop) {
			keep.push_back(i);
		}
	}
	PackedInt32Array out;
	out.resize(static_cast<int>(keep.size()));
	if (!keep.empty()) {
		std::memcpy(out.ptrw(), keep.data(), keep.size() * sizeof(int32_t));
	}
	return out;
}

// --- UndergroundPairs ---

Vector2 WorldAssetsNative::underground_dir_vec(int p_dir) const {
	return dir_vec_16(p_dir);
}

Dictionary WorldAssetsNative::underground_tunnel_mark(const Vector2 &p_at, const Vector2 &p_flow, const Color &p_colour, bool p_arrow) const {
	Dictionary d;
	d["k"] = "tunnel";
	d["at"] = p_at;
	d["dir"] = p_flow;
	d["c"] = p_colour;
	d["arrow"] = p_arrow;
	return d;
}

Dictionary WorldAssetsNative::underground_removed_mark(const Vector2 &p_at, const Vector2 &p_flow, const Color &p_colour, const Color &p_arrow_colour, bool p_arrow) const {
	Dictionary d;
	d["k"] = "unbuilt";
	d["at"] = p_at;
	d["dir"] = p_flow;
	d["c"] = p_colour;
	d["ca"] = p_arrow_colour;
	d["arrow"] = p_arrow;
	return d;
}

int WorldAssetsNative::underground_pipe_across_mask(const Vector2 &p_way) const {
	return (p_way.y == 0.0f) ? 5 : 10;
}

bool WorldAssetsNative::underground_side_load_matches(const String &p_type, const Vector2 &p_n_pos, int p_n_dir, const String &p_extra_u, const Vector2 &p_at) const {
	Vector2 f = dir_vec_16(p_n_dir);
	if (p_type == "transport-belt" || p_type == "lane-splitter") {
		return (p_n_pos + f).distance_squared_to(p_at) < 0.01f;
	}
	if (p_type == "underground-belt") {
		return p_extra_u == "o" && (p_n_pos + f).distance_squared_to(p_at) < 0.01f;
	}
	if (p_type == "splitter") {
		Vector2 across(-f.y * 0.5f, f.x * 0.5f);
		return (p_n_pos + f + across).distance_squared_to(p_at) < 0.01f ||
			(p_n_pos + f - across).distance_squared_to(p_at) < 0.01f;
	}
	if (p_type == "loader" || p_type == "loader-1x1" || p_type == "linked-belt") {
		Vector2 d = p_at - p_n_pos;
		return d.length() < 1.6f && d.normalized().distance_squared_to(f) < 0.01f;
	}
	return false;
}

// --- VisualTurns ---

bool WorldAssetsNative::visual_turn_eligible(const String &p_proto_type, const Vector2i &p_tile_size, const Dictionary &p_x) const {
	if (p_tile_size.x != p_tile_size.y) return false;
	static const char *TYPES[] = {
		"furnace", "assembling-machine", "lab", "container", "logistic-container", "linked-container",
		"infinity-container", "radar", "beacon", "roboport", "solar-panel", "accumulator", "rocket-silo",
		"reactor", "agricultural-tower", "cargo-landing-pad", "lightning-attractor", "electric-energy-interface",
		"ammo-turret", "electric-turret", "artillery-turret"
	};
	bool in_types = false;
	std::string t = to_utf8(p_proto_type);
	for (const char *cand : TYPES) {
		if (t == cand) {
			in_types = true;
			break;
		}
	}
	if (!in_types) return false;
	if (t == "furnace" || t == "assembling-machine") {
		return !p_x.has("fb") && !p_x.has("vp");
	}
	if (t == "ammo-turret" || t == "electric-turret" || t == "artillery-turret") {
		return !p_x.has("tbd") && !p_x.has("fb");
	}
	return true;
}

int WorldAssetsNative::visual_turn_claim_idx(const Array &p_entries, int p_proto_id, const Vector2 &p_pos, int p_now_msec, int p_max_age_msec) const {
	for (int i = 0; i < p_entries.size(); ++i) {
		Array e = p_entries[i];
		if (e.size() < 4) continue;
		if (p_now_msec - safe_int(double(e[3])) > p_max_age_msec) continue;
		if (safe_int(double(e[0])) == p_proto_id && Vector2(e[1]).distance_squared_to(p_pos) < 0.04f) {
			return i;
		}
	}
	return -1;
}

Array WorldAssetsNative::visual_turn_drop_stale(const Array &p_entries, int p_now_msec, int p_max_age_msec) const {
	Array out;
	for (int i = 0; i < p_entries.size(); ++i) {
		Array e = p_entries[i];
		if (e.size() < 4) continue;
		if (p_now_msec - safe_int(double(e[3])) <= p_max_age_msec) {
			out.append(e);
		}
	}
	return out;
}

void WorldAssetsNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_pack_tables", "numbered_protos", "known_names"), &WorldAssetsNative::set_pack_tables);
	ClassDB::bind_method(D_METHOD("set_known_names", "known_names"), &WorldAssetsNative::set_known_names);
	ClassDB::bind_method(D_METHOD("variant_base", "name"), &WorldAssetsNative::variant_base);
	ClassDB::bind_method(D_METHOD("variants_in", "names", "name", "gaps"), &WorldAssetsNative::variants_in, DEFVAL(false));
	ClassDB::bind_method(D_METHOD("alias_name", "name", "aliases"), &WorldAssetsNative::alias_name);
	ClassDB::bind_method(D_METHOD("aliased_map", "names", "aliases"), &WorldAssetsNative::aliased_map);
	ClassDB::bind_method(D_METHOD("pack_family", "name"), &WorldAssetsNative::pack_family);
	ClassDB::bind_method(D_METHOD("ordered_packs", "found", "order", "off"), &WorldAssetsNative::ordered_packs);
	ClassDB::bind_method(D_METHOD("pack_provides", "models", "name"), &WorldAssetsNative::pack_provides);

	ClassDB::bind_method(D_METHOD("compact_lod_arrays", "arrays", "idx"), &WorldAssetsNative::compact_lod_arrays);
	ClassDB::bind_method(D_METHOD("weld_for_lod", "arrays", "cols_override", "split_normals"), &WorldAssetsNative::weld_for_lod, DEFVAL(true));
	ClassDB::bind_method(D_METHOD("bake_uv_colors", "arrays", "img", "mean"), &WorldAssetsNative::bake_uv_colors);

	ClassDB::bind_method(D_METHOD("looks_from_json", "v"), &WorldAssetsNative::looks_from_json);
	ClassDB::bind_method(D_METHOD("blend_look_row", "row", "t", "morning"), &WorldAssetsNative::blend_look_row);
	ClassDB::bind_method(D_METHOD("env_halves", "amb_color", "amb_energy", "sun_lin", "to_sun", "look"), &WorldAssetsNative::env_halves);

	ClassDB::bind_method(D_METHOD("pipe_insides_wanted", "file_name", "enabled"), &WorldAssetsNative::pipe_insides_wanted);
	ClassDB::bind_method(D_METHOD("pipe_insides_add", "arrays", "glass_box"), &WorldAssetsNative::pipe_insides_add, DEFVAL(AABB()));

	ClassDB::bind_method(D_METHOD("pipe_cover_ports", "fb", "type", "fa"), &WorldAssetsNative::pipe_cover_ports);
	ClassDB::bind_method(D_METHOD("pipe_cover_places", "port_list", "covers", "base"), &WorldAssetsNative::pipe_cover_places);
	ClassDB::bind_method(D_METHOD("pipe_cover_extract_cap", "ending_surfaces", "straight_surfaces", "ending_doubled_hint", "flush_edge", "cap_edge_z"), &WorldAssetsNative::pipe_cover_extract_cap);

	ClassDB::bind_method(D_METHOD("decor_bgra_to_rgba_and_check", "bytes", "width", "height", "swap_bgra"), &WorldAssetsNative::decor_bgra_to_rgba_and_check);

	ClassDB::bind_method(D_METHOD("governor_order", "last", "v2", "fullsim"), &WorldAssetsNative::governor_order);
	ClassDB::bind_method(D_METHOD("governor_limit_with", "knob", "now", "value"), &WorldAssetsNative::governor_limit_with);
	ClassDB::bind_method(D_METHOD("governor_measure_ups", "samples", "clock", "window", "governor_v2"), &WorldAssetsNative::governor_measure_ups);

	ClassDB::bind_method(D_METHOD("predicted_unpaid_counts", "items"), &WorldAssetsNative::predicted_unpaid_counts);
	ClassDB::bind_method(D_METHOD("predicted_find_spend_idx", "positions", "proto_ids", "built_flags", "proto_id", "pos"), &WorldAssetsNative::predicted_find_spend_idx);
	ClassDB::bind_method(D_METHOD("predicted_prune_spends", "ticks", "msecs", "built_flags", "server_tick", "now_msec", "refused_ticks", "refused_msec", "give_up_msec"), &WorldAssetsNative::predicted_prune_spends);

	ClassDB::bind_method(D_METHOD("underground_dir_vec", "dir"), &WorldAssetsNative::underground_dir_vec);
	ClassDB::bind_method(D_METHOD("underground_tunnel_mark", "at", "flow", "colour", "arrow"), &WorldAssetsNative::underground_tunnel_mark, DEFVAL(true));
	ClassDB::bind_method(D_METHOD("underground_removed_mark", "at", "flow", "colour", "arrow_colour", "arrow"), &WorldAssetsNative::underground_removed_mark, DEFVAL(true));
	ClassDB::bind_method(D_METHOD("underground_pipe_across_mask", "way"), &WorldAssetsNative::underground_pipe_across_mask);
	ClassDB::bind_method(D_METHOD("underground_side_load_matches", "type", "n_pos", "n_dir", "extra_u", "at"), &WorldAssetsNative::underground_side_load_matches);

	ClassDB::bind_method(D_METHOD("visual_turn_eligible", "proto_type", "tile_size", "x"), &WorldAssetsNative::visual_turn_eligible);
	ClassDB::bind_method(D_METHOD("visual_turn_claim_idx", "entries", "proto_id", "pos", "now_msec", "max_age_msec"), &WorldAssetsNative::visual_turn_claim_idx);
	ClassDB::bind_method(D_METHOD("visual_turn_drop_stale", "entries", "now_msec", "max_age_msec"), &WorldAssetsNative::visual_turn_drop_stale);
}

} // namespace godot
