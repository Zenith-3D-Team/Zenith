// SPDX-License-Identifier: GPL-3.0-or-later
#include "far_bake_native.h"
#include "dict_set.h"

#include <godot_cpp/classes/image.hpp>
#include <godot_cpp/classes/importer_mesh.hpp>
#include <godot_cpp/classes/mesh.hpp>
#include <godot_cpp/classes/time.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/object.hpp>
#include <godot_cpp/variant/color.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/rect2.hpp>
#include <godot_cpp/variant/string_name.hpp>
#include <godot_cpp/variant/vector2i.hpp>
#include <godot_cpp/variant/vector3i.hpp>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <limits>
#include <unordered_map>
#include <unordered_set>
#include <utility>
#include <vector>

using namespace godot;

namespace {

constexpr int FAR_CHUNK = 32;
constexpr double FAR_NEAR_FOCUS = 40.0;
constexpr double LEAF_MEAN = 0.85;

struct Key3 {
	int32_t x;
	int32_t y;
	int32_t z;
	bool operator==(const Key3 &o) const { return x == o.x && y == o.y && z == o.z; }
};

struct Key3Hash {
	size_t operator()(const Key3 &k) const noexcept {
		uint64_t h = (uint64_t)(uint32_t)k.x * 73856093ULL;
		h ^= (uint64_t)(uint32_t)k.y * 19349663ULL;
		h ^= (uint64_t)(uint32_t)k.z * 83492791ULL;
		h ^= h >> 33;
		h *= 0xff51afd7ed558ccdULL;
		h ^= h >> 33;
		return (size_t)h;
	}
};

struct Vec2iHash {
	size_t operator()(const Vector2i &v) const noexcept {
		uint64_t h = (uint64_t)(uint32_t)v.x * 0x9e3779b97f4a7c15ULL;
		h ^= (uint64_t)(uint32_t)v.y * 0xbf58476d1ce4e5b9ULL;
		h ^= h >> 30;
		h *= 0xbf58476d1ce4e5b9ULL;
		h ^= h >> 27;
		return (size_t)h;
	}
};

inline double clampd(double v, double lo, double hi) {
	return v < lo ? lo : (v > hi ? hi : v);
}

inline float clampf_v(float v, float lo, float hi) {
	return v < lo ? lo : (v > hi ? hi : v);
}

inline int32_t clampi_v(int32_t v, int32_t lo, int32_t hi) {
	return v < lo ? lo : (v > hi ? hi : v);
}

inline double lerpd(double a, double b, double t) {
	return a + (b - a) * t;
}

inline int posmod_i(int a, int m) {
	int r = a % m;
	return r < 0 ? r + m : r;
}

struct SurfParam {
	bool empty = true;
	Color albedo = Color(0.2f, 0.2f, 0.2f);
	Color tint = Color(1.0f, 1.0f, 1.0f);
	double part_share = 0.0;
	bool vertex_data = false;
	double desaturate = 0.0;
	double value = 1.0;
	double ao_strength = 1.0;
	double light = 1.0;
	double metallic = 0.0;
	bool pbr = false;
	Vector2 pbr_light = Vector2(1.0f, 1.0f);
	Ref<Image> tex;
};

SurfParam parse_surf_param(const Dictionary &p) {
	SurfParam sp;
	if (p.is_empty()) {
		return sp;
	}
	sp.empty = false;
	sp.albedo = p.get("albedo", Color(0.2f, 0.2f, 0.2f));
	sp.tint = p.get("tint", Color(1.0f, 1.0f, 1.0f));
	const bool part_colors = (bool)p.get("part_colors", true);
	const double part_data = (double)p.get("part_data", 0.0);
	sp.part_share = part_colors ? part_data : 0.0;
	sp.vertex_data = (double)p.get("vertex_data", 0.0) > 0.5;
	sp.desaturate = (double)p.get("desaturate", 0.0);
	sp.value = (double)p.get("value", 1.0);
	sp.ao_strength = (double)p.get("ao_strength", 1.0);
	sp.light = (double)p.get("light", 1.0);
	sp.metallic = (double)p.get("metallic", 0.0);
	sp.pbr = (bool)p.get("pbr", false);
	sp.pbr_light = p.get("pbr_light", Vector2(1.0f, 1.0f));
	Variant tv = p.get("tex", Variant());
	if (tv.get_type() == Variant::OBJECT) {
		sp.tex = Ref<Image>(Object::cast_to<Image>(tv));
	}
	return sp;
}

class TexSampler {
public:
	explicit TexSampler(const Ref<Image> &img) :
			_img(img) {
		if (_img.is_valid()) {
			_w = _img->get_width();
			_h = _img->get_height();
			if (_w > 0 && _h > 0 && (int64_t)_w * (int64_t)_h <= 1048576) {
				_seen.assign((size_t)_w * (size_t)_h, 0);
				_cache.resize((size_t)_w * (size_t)_h);
			}
		}
	}

	Vector3 sample(const Vector2 &at) {
		if (_w <= 0 || _h <= 0 || !_img.is_valid()) {
			return Vector3(0.0f, 0.0f, 0.0f);
		}
		const int px = posmod_i((int)std::floor((double)at.x * (double)_w), _w);
		const int py = posmod_i((int)std::floor((double)at.y * (double)_h), _h);
		const size_t idx = (size_t)py * (size_t)_w + (size_t)px;
		if (!_seen.empty()) {
			if (_seen[idx]) {
				return _cache[idx];
			}
			const Color c = _img->get_pixel(px, py).srgb_to_linear();
			const Vector3 v(c.r, c.g, c.b);
			_cache[idx] = v;
			_seen[idx] = 1;
			return v;
		}
		const Color c = _img->get_pixel(px, py).srgb_to_linear();
		return Vector3(c.r, c.g, c.b);
	}

private:
	Ref<Image> _img;
	int _w = 0;
	int _h = 0;
	std::vector<uint8_t> _seen;
	std::vector<Vector3> _cache;
};

void compute_texture_colours(const Ref<Image> &tex, const PackedVector2Array &uv,
		const PackedInt32Array &idx, bool has_idx, std::vector<Vector3> &out_rgb) {
	const int64_t n = uv.size();
	out_rgb.assign((size_t)n, Vector3(0.0f, 0.0f, 0.0f));
	if (n <= 0 || !tex.is_valid()) {
		return;
	}
	std::vector<int32_t> counts((size_t)n, 0);
	const Vector2 *uv_p = uv.ptr();
	const int32_t *idx_p = has_idx ? idx.ptr() : nullptr;
	const int64_t count = has_idx ? idx.size() : n;
	TexSampler sampler(tex);

	for (int64_t t = 0; t + 2 < count; t += 3) {
		const int32_t a = has_idx ? idx_p[t] : (int32_t)t;
		const int32_t b = has_idx ? idx_p[t + 1] : (int32_t)(t + 1);
		const int32_t c = has_idx ? idx_p[t + 2] : (int32_t)(t + 2);
		if (a < 0 || a >= n || b < 0 || b >= n || c < 0 || c >= n) {
			continue;
		}
		const Vector2 middle = (uv_p[a] + uv_p[b] + uv_p[c]) / 3.0f;
		const Vector3 at_middle = sampler.sample(middle);
		const int32_t vs[3] = { a, b, c };
		for (int k = 0; k < 3; k++) {
			const int32_t v = vs[k];
			const Vector3 s = (sampler.sample(uv_p[v].lerp(middle, 0.5f)) + at_middle) * 0.5f;
			out_rgb[(size_t)v] += s;
			counts[(size_t)v] += 1;
		}
	}
	for (int64_t v = 0; v < n; v++) {
		if (counts[(size_t)v] > 0) {
			out_rgb[(size_t)v] /= (float)counts[(size_t)v];
		} else {
			out_rgb[(size_t)v] = sampler.sample(uv_p[v]);
		}
	}
}

void append_surface(const Array &s,
		std::vector<Vector3> &all_verts,
		std::vector<Vector3> &all_normals,
		std::vector<Color> &all_colors,
		std::vector<int32_t> &all_idx) {
	if (s.size() < 6 || s[0].get_type() != Variant::PACKED_VECTOR3_ARRAY || s[5].get_type() != Variant::ARRAY) {
		return;
	}
	const PackedVector3Array src = s[0];
	const int64_t n = src.size();
	if (n <= 0) {
		return;
	}
	const Array params_arr = s[5];
	const int32_t param_count = (int32_t)params_arr.size();
	if (param_count <= 0) {
		return;
	}
	const int32_t base = (int32_t)all_verts.size();
	const Vector3 *src_p = src.ptr();
	all_verts.insert(all_verts.end(), src_p, src_p + n);

	PackedVector3Array normals;
	bool has_normals = false;
	if (s[1].get_type() == Variant::PACKED_VECTOR3_ARRAY) {
		normals = s[1];
		if (normals.size() == n) {
			has_normals = true;
		}
	}
	const Vector3 *norm_p = has_normals ? normals.ptr() : nullptr;
	if (has_normals) {
		all_normals.insert(all_normals.end(), norm_p, norm_p + n);
	} else {
		all_normals.insert(all_normals.end(), (size_t)n, Vector3(0.0f, 1.0f, 0.0f));
	}

	std::vector<SurfParam> params((size_t)param_count);
	int32_t first_non_empty = -1;
	for (int32_t i = 0; i < param_count; i++) {
		if (params_arr[i].get_type() == Variant::DICTIONARY) {
			params[(size_t)i] = parse_surf_param(params_arr[i]);
			if (!params[(size_t)i].empty && first_non_empty < 0) {
				first_non_empty = i;
			}
		}
	}
	const int32_t last = param_count - 1;

	PackedFloat32Array rows;
	bool has_rows = false;
	if (s.size() > 6 && s[6].get_type() == Variant::PACKED_FLOAT32_ARRAY) {
		rows = s[6];
		if (rows.size() == n) {
			has_rows = true;
		}
	}
	const float *rows_p = has_rows ? rows.ptr() : nullptr;

	PackedInt32Array idx_arr;
	bool has_idx = false;
	if (s[4].get_type() == Variant::PACKED_INT32_ARRAY) {
		idx_arr = s[4];
		if (!idx_arr.is_empty()) {
			has_idx = true;
		}
	}
	if (has_idx) {
		const int64_t ic = idx_arr.size();
		const int32_t *ip = idx_arr.ptr();
		all_idx.reserve(all_idx.size() + (size_t)ic);
		for (int64_t t = 0; t + 2 < ic; t += 3) {
			const int32_t v0 = ip[t];
			const int32_t r = (has_rows && v0 >= 0 && v0 < n) ? clampi_v((int32_t)rows_p[v0], 0, last) : 0;
			if (params[(size_t)r].empty) {
				continue;
			}
			all_idx.push_back(v0 + base);
			all_idx.push_back(ip[t + 1] + base);
			all_idx.push_back(ip[t + 2] + base);
		}
	} else {
		all_idx.reserve(all_idx.size() + (size_t)n);
		for (int64_t k = 0; k + 2 < n; k += 3) {
			const int32_t r = has_rows ? clampi_v((int32_t)rows_p[k], 0, last) : 0;
			if (params[(size_t)r].empty) {
				continue;
			}
			all_idx.push_back((int32_t)k + base);
			all_idx.push_back((int32_t)k + 1 + base);
			all_idx.push_back((int32_t)k + 2 + base);
		}
	}

	PackedColorArray vcol;
	bool has_vcol = false;
	if (s[2].get_type() == Variant::PACKED_COLOR_ARRAY) {
		vcol = s[2];
		if (vcol.size() == n) {
			has_vcol = true;
		}
	}
	const Color *vcol_p = has_vcol ? vcol.ptr() : nullptr;

	PackedFloat32Array c1;
	bool has_c1 = false;
	if (s[3].get_type() == Variant::PACKED_FLOAT32_ARRAY) {
		c1 = s[3];
		if (c1.size() == n * 4) {
			has_c1 = true;
		}
	}
	const float *c1_p = has_c1 ? c1.ptr() : nullptr;

	std::vector<Vector3> tex_rgb;
	if (!params[0].empty && params[0].tex.is_valid() && s.size() > 7 && s[7].get_type() == Variant::PACKED_VECTOR2_ARRAY) {
		const PackedVector2Array uv = s[7];
		if (uv.size() == n) {
			compute_texture_colours(params[0].tex, uv, idx_arr, has_idx, tex_rgb);
		}
	}

	int32_t cur_row = -1;
	const SurfParam *sp = &params[0];
	all_colors.reserve(all_colors.size() + (size_t)n);

	for (int64_t v = 0; v < n; v++) {
		const int32_t r = has_rows ? clampi_v((int32_t)rows_p[v], 0, last) : 0;
		if (r != cur_row) {
			cur_row = r;
			sp = &params[(size_t)r];
			if (sp->empty && first_non_empty >= 0) {
				sp = &params[(size_t)first_non_empty];
			}
		}
		const bool tinted = sp->vertex_data && has_vcol;
		Vector3 rgb(sp->albedo.r, sp->albedo.g, sp->albedo.b);
		double pc = 0.0;
		if (!tex_rgb.empty()) {
			rgb *= tex_rgb[(size_t)v];
			pc = 1.0;
		} else if (sp->pbr) {
			pc = 1.0;
		} else if (sp->part_share > 0.0 && has_c1) {
			const double a = (double)c1_p[v * 4 + 3];
			const bool headroom = a <= 0.2501;
			pc = clampd(headroom ? (a / 0.25) : a, 0.0, 1.0) * sp->part_share;
			const Vector3 pcol = Vector3(c1_p[v * 4], c1_p[v * 4 + 1], c1_p[v * 4 + 2]) * (float)(headroom ? 4.0 : 1.0);
			rgb = rgb.lerp(pcol, (float)pc);
		}
		double ao = 1.0;
		if (tinted) {
			const Color &c = vcol_p[v];
			rgb *= Vector3(c.r, c.g, c.b);
			ao = (double)c.a;
		}
		rgb *= Vector3(sp->tint.r, sp->tint.g, sp->tint.b);
		const double lum = (double)rgb.dot(Vector3(0.299f, 0.587f, 0.114f));
		rgb = rgb.lerp(Vector3((float)lum, (float)lum, (float)lum), (float)(sp->desaturate * (1.0 - pc)))
				* (float)lerpd(sp->value, 1.0, pc);
		const double shade = sp->ao_strength > 1.0 ? std::pow(ao, sp->ao_strength) : lerpd(1.0, ao, sp->ao_strength);
		rgb *= (float)(lerpd(1.0, shade, 0.65) * sp->light);
		double metal = clampd(sp->metallic * lerpd(1.0, 0.1, pc), 0.0, 1.0);
		if (sp->pbr && pc > 0.0) {
			const double up = has_normals ? clampd((double)norm_p[v].y, 0.0, 1.0) : 1.0;
			rgb *= (float)lerpd((double)sp->pbr_light.x, (double)sp->pbr_light.y, up);
			pc = 0.0;
		}
		const double packed = (double)(std::llround(pc * 15.0) + 16LL * std::llround(metal * 15.0)) / 255.0;
		all_colors.push_back(Color(
				(float)std::sqrt(clampd((double)rgb.x, 0.0, 1.0)),
				(float)std::sqrt(clampd((double)rgb.y, 0.0, 1.0)),
				(float)std::sqrt(clampd((double)rgb.z, 0.0, 1.0)),
				(float)packed));
	}
}

void simplify_levels_pick(const std::vector<Vector3> &src, const std::vector<Vector3> &src_normals,
		const std::vector<int32_t> &idx, double simplify_error, int min_triangles,
		std::vector<int32_t> &out_idx) {
	if ((int64_t)(idx.size() / 3) < (int64_t)min_triangles) {
		out_idx = idx;
		return;
	}
	const int64_t vn = (int64_t)src.size();
	const int64_t in = (int64_t)idx.size();

	// Weld positions on 1/1024-tile grid (ModelLodsMath.weld).
	std::unordered_map<Key3, int32_t, Key3Hash> weld_of;
	weld_of.reserve((size_t)vn);
	std::vector<Vector3> wv;
	wv.reserve((size_t)vn);
	std::vector<int32_t> remap((size_t)vn);
	for (int64_t k = 0; k < vn; k++) {
		const Vector3 &p = src[(size_t)k];
		const Key3 key{
			(int32_t)std::round(p.x * 1024.0f),
			(int32_t)std::round(p.y * 1024.0f),
			(int32_t)std::round(p.z * 1024.0f)
		};
		auto it = weld_of.find(key);
		int32_t at;
		if (it == weld_of.end()) {
			at = (int32_t)wv.size();
			weld_of.emplace(key, at);
			wv.push_back(p);
		} else {
			at = it->second;
		}
		remap[(size_t)k] = at;
	}
	const int64_t wn = (int64_t)wv.size();

	PackedVector3Array p_wv;
	p_wv.resize(wn);
	if (wn > 0) {
		std::copy(wv.begin(), wv.end(), p_wv.ptrw());
	}
	PackedInt32Array p_wi;
	p_wi.resize(in);
	int32_t *wi_p = p_wi.ptrw();
	for (int64_t k = 0; k < in; k++) {
		const int32_t vi = idx[(size_t)k];
		wi_p[k] = (vi >= 0 && vi < vn) ? remap[(size_t)vi] : 0;
	}

	// Winding (ModelLodsMath.winding).
	double total_wind = 0.0;
	const int64_t wlimit = std::min<int64_t>(in, 3000) - 2;
	for (int64_t t = 0; t < wlimit; t += 3) {
		const int32_t a = idx[(size_t)t];
		const int32_t b = idx[(size_t)t + 1];
		const int32_t c = idx[(size_t)t + 2];
		if (a < 0 || a >= vn || b < 0 || b >= vn || c < 0 || c >= vn) {
			continue;
		}
		total_wind += (double)(src[(size_t)b] - src[(size_t)a]).cross(src[(size_t)c] - src[(size_t)a])
				.dot(src_normals[(size_t)a] + src_normals[(size_t)b] + src_normals[(size_t)c]);
	}
	const float sign = total_wind >= 0.0 ? 1.0f : -1.0f;

	// Smooth normals (ModelLodsMath.smooth_normals).
	std::vector<Vector3> nsums((size_t)wn, Vector3(0.0f, 0.0f, 0.0f));
	for (int64_t t = 0; t + 2 < in; t += 3) {
		const int32_t i0 = wi_p[t];
		const int32_t i1 = wi_p[t + 1];
		const int32_t i2 = wi_p[t + 2];
		if (i0 < 0 || i0 >= wn || i1 < 0 || i1 >= wn || i2 < 0 || i2 >= wn) {
			continue;
		}
		const Vector3 face = (wv[(size_t)i1] - wv[(size_t)i0]).cross(wv[(size_t)i2] - wv[(size_t)i0]) * sign;
		nsums[(size_t)i0] += face;
		nsums[(size_t)i1] += face;
		nsums[(size_t)i2] += face;
	}
	PackedVector3Array p_wn;
	p_wn.resize(wn);
	Vector3 *wn_p = p_wn.ptrw();
	const Vector3 up(0.0f, 1.0f, 0.0f);
	for (int64_t i = 0; i < wn; i++) {
		const Vector3 &s = nsums[(size_t)i];
		wn_p[i] = s.length_squared() > 0.0f ? s.normalized() : up;
	}

	Array arrays;
	arrays.resize(Mesh::ARRAY_MAX);
	arrays[Mesh::ARRAY_VERTEX] = p_wv;
	arrays[Mesh::ARRAY_NORMAL] = p_wn;
	arrays[Mesh::ARRAY_INDEX] = p_wi;

	Ref<ImporterMesh> im;
	im.instantiate();
	im->add_surface(Mesh::PRIMITIVE_TRIANGLES, arrays);
	im->generate_lods(180.0f, 180.0f, Array());

	const int32_t lod_cnt = im->get_surface_lod_count(0);
	if (lod_cnt <= 0) {
		out_idx = idx;
		return;
	}
	std::vector<std::pair<double, int32_t>> levels;
	levels.reserve((size_t)lod_cnt);
	for (int32_t l = 0; l < lod_cnt; l++) {
		levels.push_back({ (double)im->get_surface_lod_size(0, l), l });
	}
	std::stable_sort(levels.begin(), levels.end(),
			[](const std::pair<double, int32_t> &a, const std::pair<double, int32_t> &b) {
				return a.first < b.first;
			});

	int32_t chosen_l = -1;
	for (const auto &lv : levels) {
		if (lv.first <= simplify_error) {
			chosen_l = lv.second;
		}
	}
	if (chosen_l < 0) {
		out_idx = idx;
		return;
	}

	const PackedInt32Array lod = im->get_surface_lod_indices(0, chosen_l);
	const int64_t ln = lod.size();
	const int32_t *lp = lod.ptr();

	// CSR owners list per welded vertex in ascending original-vertex order.
	std::vector<int32_t> head((size_t)wn, -1);
	std::vector<int32_t> next((size_t)vn, -1);
	for (int64_t k = vn - 1; k >= 0; k--) {
		const int32_t w = remap[(size_t)k];
		if (w >= 0 && w < wn) {
			next[(size_t)k] = head[(size_t)w];
			head[(size_t)w] = (int32_t)k;
		}
	}

	out_idx.resize((size_t)ln);
	const float neg_inf = -std::numeric_limits<float>::infinity();
	for (int64_t t = 0; t + 2 < ln; t += 3) {
		const int32_t w0 = lp[t];
		const int32_t w1 = lp[t + 1];
		const int32_t w2 = lp[t + 2];
		if (w0 < 0 || w0 >= wn || w1 < 0 || w1 >= wn || w2 < 0 || w2 >= wn) {
			out_idx[(size_t)t] = 0;
			out_idx[(size_t)t + 1] = 0;
			out_idx[(size_t)t + 2] = 0;
			continue;
		}
		const Vector3 face = (wv[(size_t)w1] - wv[(size_t)w0]).cross(wv[(size_t)w2] - wv[(size_t)w0]) * sign;
		const int32_t ws[3] = { w0, w1, w2 };
		for (int k = 0; k < 3; k++) {
			const int32_t first = head[(size_t)ws[k]];
			int32_t best = first >= 0 ? first : 0;
			if (first >= 0 && next[(size_t)first] >= 0) {
				float best_fit = neg_inf;
				for (int32_t v = first; v >= 0; v = next[(size_t)v]) {
					const float fit = src_normals[(size_t)v].dot(face);
					if (fit > best_fit) {
						best_fit = fit;
						best = v;
					}
				}
			}
			out_idx[(size_t)t + (size_t)k] = best;
		}
	}
}

void cluster_into_vec(const std::vector<Vector3> &src, const std::vector<Color> &cols,
		const std::vector<int32_t> &idx, double cluster_cell,
		PackedVector3Array &out_verts, PackedColorArray &out_colors, PackedInt32Array &out_indices) {
	const int64_t vn = (int64_t)src.size();
	const int64_t in = (int64_t)idx.size();
	std::vector<int32_t> map((size_t)vn, -1);
	std::unordered_map<Key3, int32_t, Key3Hash> of_cell;
	of_cell.reserve((size_t)vn / 2 + 1);
	std::vector<Vector3> sums;
	std::vector<Vector3> tints;
	std::vector<float> alphas;
	std::vector<int32_t> counts;
	const bool use_cell = cluster_cell > 0.0;
	const float cell_f = (float)cluster_cell;

	for (int64_t i = 0; i < in; i++) {
		const int32_t k = idx[(size_t)i];
		if (k < 0 || k >= vn || map[(size_t)k] >= 0) {
			continue;
		}
		Key3 key;
		if (use_cell) {
			const Vector3 q = src[(size_t)k] / cell_f;
			key = Key3{ (int32_t)std::floor(q.x), (int32_t)std::floor(q.y), (int32_t)std::floor(q.z) };
		} else {
			key = Key3{ k, 0, 0 };
		}
		auto it = of_cell.find(key);
		int32_t at;
		if (it == of_cell.end()) {
			at = (int32_t)counts.size();
			of_cell.emplace(key, at);
			sums.push_back(Vector3(0.0f, 0.0f, 0.0f));
			tints.push_back(Vector3(0.0f, 0.0f, 0.0f));
			alphas.push_back(cols[(size_t)k].a);
			counts.push_back(0);
		} else {
			at = it->second;
		}
		map[(size_t)k] = at;
		sums[(size_t)at] += src[(size_t)k];
		tints[(size_t)at] += Vector3(cols[(size_t)k].r, cols[(size_t)k].g, cols[(size_t)k].b);
		counts[(size_t)at] += 1;
	}

	std::vector<int32_t> used(counts.size(), -1);
	std::unordered_set<Key3, Key3Hash> seen;
	seen.reserve((size_t)in / 3 + 1);
	std::vector<Vector3> ov;
	std::vector<Color> oc;
	std::vector<int32_t> oi;
	ov.reserve(counts.size());
	oc.reserve(counts.size());
	oi.reserve((size_t)in);

	for (int64_t t = 0; t + 2 < in; t += 3) {
		const int32_t ia = idx[(size_t)t];
		const int32_t ib = idx[(size_t)t + 1];
		const int32_t ic = idx[(size_t)t + 2];
		if (ia < 0 || ia >= vn || ib < 0 || ib >= vn || ic < 0 || ic >= vn) {
			continue;
		}
		const int32_t a = map[(size_t)ia];
		const int32_t b = map[(size_t)ib];
		const int32_t c = map[(size_t)ic];
		if (a == b || b == c || a == c || a < 0 || b < 0 || c < 0) {
			continue;
		}
		Key3 key;
		if (a < b && a < c) {
			key = Key3{ a, b, c };
		} else if (b < c) {
			key = Key3{ b, c, a };
		} else {
			key = Key3{ c, a, b };
		}
		if (!seen.insert(key).second) {
			continue;
		}
		const int32_t vs[3] = { a, b, c };
		for (int k = 0; k < 3; k++) {
			const int32_t v = vs[k];
			if (used[(size_t)v] < 0) {
				used[(size_t)v] = (int32_t)ov.size();
				const float nf = (float)counts[(size_t)v];
				ov.push_back(sums[(size_t)v] / nf);
				const Vector3 rgb = tints[(size_t)v] / nf;
				oc.push_back(Color(rgb.x, rgb.y, rgb.z, alphas[(size_t)v]));
			}
			oi.push_back(used[(size_t)v]);
		}
	}

	out_verts.resize((int64_t)ov.size());
	if (!ov.empty()) {
		std::copy(ov.begin(), ov.end(), out_verts.ptrw());
	}
	out_colors.resize((int64_t)oc.size());
	if (!oc.empty()) {
		std::copy(oc.begin(), oc.end(), out_colors.ptrw());
	}
	out_indices.resize((int64_t)oi.size());
	if (!oi.empty()) {
		std::copy(oi.begin(), oi.end(), out_indices.ptrw());
	}
}

Color sqrt_color(const Vector3 &rgb, double factor, double alpha) {
	return Color(
			(float)std::sqrt(clampd((double)rgb.x * factor, 0.0, 1.0)),
			(float)std::sqrt(clampd((double)rgb.y * factor, 0.0, 1.0)),
			(float)std::sqrt(clampd((double)rgb.z * factor, 0.0, 1.0)),
			(float)clampd(alpha, 0.0, 1.0));
}

void emit_puff(const Vector3 &mid, float rx, float ry, float rz, double yaw, const Vector3 &rgb, double pc,
		std::vector<Vector3> &cv, std::vector<Color> &cc, std::vector<int32_t> &ci) {
	const int32_t base = (int32_t)cv.size();
	const float c = (float)std::cos(yaw);
	const float s = (float)std::sin(yaw);
	cv.push_back(mid + Vector3(0.0f, ry, 0.0f));
	cv.push_back(mid + Vector3(0.0f, -ry, 0.0f));
	cv.push_back(mid + Vector3(rx * c, 0.0f, rx * s));
	cv.push_back(mid + Vector3(-rz * s, 0.0f, rz * c));
	cv.push_back(mid + Vector3(-rx * c, 0.0f, -rx * s));
	cv.push_back(mid + Vector3(rz * s, 0.0f, -rz * c));
	const Color top_col = sqrt_color(rgb, 1.08, pc);
	const Color mid_col = sqrt_color(rgb, 1.0, pc);
	const Color bot_col = sqrt_color(rgb, 0.78, pc);
	cc.push_back(top_col);
	cc.push_back(bot_col);
	cc.push_back(mid_col);
	cc.push_back(mid_col);
	cc.push_back(mid_col);
	cc.push_back(mid_col);
	const int32_t tris[24] = {
		base, base + 2, base + 3,
		base, base + 3, base + 4,
		base, base + 4, base + 5,
		base, base + 5, base + 2,
		base + 1, base + 3, base + 2,
		base + 1, base + 4, base + 3,
		base + 1, base + 5, base + 4,
		base + 1, base + 2, base + 5
	};
	ci.insert(ci.end(), tris, tris + 24);
}

void bake_crown_impl(const Array &p_crown_surfaces, double p_simplify_error,
		double p_cell, double p_crown_cell, int p_min_triangles,
		PackedVector3Array &out_verts, PackedColorArray &out_colors, PackedInt32Array &out_indices) {
	struct CardAccum {
		Vector3 mid_sum;
		Vector3 rgb_sum;
		double pc_sum;
		double half_sum;
		int count;
	};
	struct CardItem {
		Vector3 center;
		Vector3 col_lin;
		double pc;
		double half;
	};

	std::unordered_map<Key3, size_t, Key3Hash> card_slot;
	std::vector<CardAccum> card_accums;

	std::vector<Vector3> solid_verts;
	std::vector<Vector3> solid_normals;
	std::vector<Color> solid_colors;
	std::vector<int32_t> solid_idx;

	const int64_t surf_n = p_crown_surfaces.size();
	for (int64_t si_k = 0; si_k < surf_n; si_k++) {
		if (p_crown_surfaces[si_k].get_type() != Variant::ARRAY) {
			continue;
		}
		const Array s = p_crown_surfaces[si_k];
		std::vector<Vector3> sv;
		std::vector<Vector3> sn;
		std::vector<Color> sc;
		std::vector<int32_t> si;
		append_surface(s, sv, sn, sc, si);
		const int64_t svn = (int64_t)sv.size();
		if (svn <= 0 || si.empty()) {
			continue;
		}
		PackedVector2Array uvs;
		bool has_uvs = false;
		if (s.size() > 7 && s[7].get_type() == Variant::PACKED_VECTOR2_ARRAY) {
			uvs = s[7];
			if (uvs.size() == svn) {
				has_uvs = true;
			}
		}
		const Vector2 *uv_p = has_uvs ? uvs.ptr() : nullptr;
		const bool all_core = (s.size() > 8) ? (bool)s[8] : false;
		const int32_t solid_base = (int32_t)solid_verts.size();
		bool used_solid = false;

		const int64_t sin = (int64_t)si.size();
		for (int64_t t = 0; t + 2 < sin; t += 3) {
			const int32_t i0 = si[(size_t)t];
			const int32_t i1 = si[(size_t)t + 1];
			const int32_t i2 = si[(size_t)t + 2];
			if (i0 < 0 || i0 >= svn || i1 < 0 || i1 >= svn || i2 < 0 || i2 >= svn) {
				continue;
			}
			if (!all_core && has_uvs && uv_p[i0].x >= -0.5f) {
				const Vector3 &p0 = sv[(size_t)i0];
				const Vector3 &p1 = sv[(size_t)i1];
				const Vector3 &p2 = sv[(size_t)i2];
				Vector3 mid = (p0 + p1 + p2) / 3.0f;
				double half = (double)(p1 - p0).length() * 0.35;
				const Vector2 d1 = uv_p[i1] - uv_p[i0];
				const Vector2 d2 = uv_p[i2] - uv_p[i0];
				const float det = d1.x * d2.y - d1.y * d2.x;
				if (std::abs(det) > 1e-8f) {
					const Vector3 ax = ((p1 - p0) * d2.y - (p2 - p0) * d1.y) / det;
					const Vector3 ay = ((p2 - p0) * d1.x - (p1 - p0) * d2.x) / det;
					mid = p0 - ax * (uv_p[i0].x - 0.5f) - ay * (uv_p[i0].y - 0.5f);
					half = 0.5 * (double)ax.length();
				}
				Vector3 rgb(0.0f, 0.0f, 0.0f);
				double pc_sum = 0.0;
				const int32_t vis[3] = { i0, i1, i2 };
				for (int k = 0; k < 3; k++) {
					const Color &c = sc[(size_t)vis[k]];
					rgb += Vector3(c.r * c.r, c.g * c.g, c.b * c.b);
					pc_sum += (double)(std::llround((double)c.a * 255.0) & 15LL) / 15.0;
				}
				const Vector3 q = mid * 200.0f;
				const Key3 key{
					(int32_t)std::round(q.x),
					(int32_t)std::round(q.y),
					(int32_t)std::round(q.z)
				};
				auto it = card_slot.find(key);
				if (it == card_slot.end()) {
					card_slot.emplace(key, card_accums.size());
					card_accums.push_back(CardAccum{ mid, rgb / 3.0f, pc_sum / 3.0, half, 1 });
				} else {
					CardAccum &e = card_accums[it->second];
					e.mid_sum += mid;
					e.rgb_sum += rgb / 3.0f;
					e.pc_sum += pc_sum / 3.0;
					e.half_sum += half;
					e.count += 1;
				}
			} else {
				if (!used_solid) {
					solid_verts.insert(solid_verts.end(), sv.begin(), sv.end());
					solid_normals.insert(solid_normals.end(), sn.begin(), sn.end());
					solid_colors.insert(solid_colors.end(), sc.begin(), sc.end());
					used_solid = true;
				}
				solid_idx.push_back(i0 + solid_base);
				solid_idx.push_back(i1 + solid_base);
				solid_idx.push_back(i2 + solid_base);
			}
		}
	}

	if (!card_accums.empty()) {
		const float inf_f = std::numeric_limits<float>::infinity();
		Vector3 lo(inf_f, inf_f, inf_f);
		Vector3 hi(-inf_f, -inf_f, -inf_f);
		std::vector<CardItem> cards;
		cards.reserve(card_accums.size());
		for (const CardAccum &e : card_accums) {
			const float nf = (float)e.count;
			const Vector3 center = e.mid_sum / nf;
			const Vector3 col_lin = (e.rgb_sum / nf) * (float)LEAF_MEAN;
			cards.push_back(CardItem{ center, col_lin, e.pc_sum / (double)e.count, e.half_sum / (double)e.count });
			lo = lo.min(center);
			hi = hi.max(center);
		}
		const Vector3 span = hi - lo;
		const float step = (float)std::max((double)std::max({ span.x, span.y, span.z }) * 0.30, std::max(p_crown_cell, 1e-4));

		struct Bucket {
			Key3 ck;
			std::vector<size_t> items;
		};
		std::unordered_map<Key3, size_t, Key3Hash> bucket_slot;
		std::vector<Bucket> buckets;
		for (size_t i = 0; i < cards.size(); i++) {
			const Vector3 q = cards[i].center / step;
			const Key3 ck{ (int32_t)std::floor(q.x), (int32_t)std::floor(q.y), (int32_t)std::floor(q.z) };
			auto it = bucket_slot.find(ck);
			if (it == bucket_slot.end()) {
				bucket_slot.emplace(ck, buckets.size());
				buckets.push_back(Bucket{ ck, { i } });
			} else {
				buckets[it->second].items.push_back(i);
			}
		}

		std::vector<size_t> kept;
		if (buckets.size() <= 6) {
			for (size_t i = 0; i < buckets.size(); i++) {
				kept.push_back(i);
			}
		} else {
			for (size_t i = 0; i < buckets.size(); i++) {
				if (buckets[i].items.size() >= 4) {
					kept.push_back(i);
				}
			}
			if (kept.empty()) {
				for (size_t i = 0; i < buckets.size(); i++) {
					kept.push_back(i);
				}
			}
		}

		std::vector<Vector3> cv;
		std::vector<Color> cc;
		std::vector<int32_t> ci;
		cv.reserve(kept.size() * 6);
		cc.reserve(kept.size() * 6);
		ci.reserve(kept.size() * 24);
		for (size_t bi : kept) {
			const Bucket &b = buckets[bi];
			Vector3 blo(inf_f, inf_f, inf_f);
			Vector3 bhi(-inf_f, -inf_f, -inf_f);
			Vector3 col_sum(0.0f, 0.0f, 0.0f);
			double pc_total = 0.0;
			double half_total = 0.0;
			for (size_t idx_c : b.items) {
				const CardItem &card = cards[idx_c];
				blo = blo.min(card.center);
				bhi = bhi.max(card.center);
				col_sum += card.col_lin;
				pc_total += card.pc;
				half_total += card.half;
			}
			const double cnt = (double)b.items.size();
			const Vector3 mid = (blo + bhi) * 0.5f;
			const float pad = (float)std::max((half_total / cnt) * 0.75, 0.35);
			const float rx = (bhi.x - blo.x) * 0.5f + pad;
			const float ry = (bhi.y - blo.y) * 0.5f + pad;
			const float rz = (bhi.z - blo.z) * 0.5f + pad;
			const uint64_t hx = (uint64_t)(int64_t)b.ck.x * 73856093ULL;
			const uint64_t hy = (uint64_t)(int64_t)b.ck.y * 19349663ULL;
			const uint64_t hz = (uint64_t)(int64_t)b.ck.z * 83492791ULL;
			const double yaw = (double)((hx ^ hy ^ hz) & 255ULL) / 256.0 * 0.7854;
			emit_puff(mid, rx, ry, rz, yaw, col_sum / (float)cnt, pc_total / cnt, cv, cc, ci);
		}
		out_verts.resize((int64_t)cv.size());
		if (!cv.empty()) {
			std::copy(cv.begin(), cv.end(), out_verts.ptrw());
		}
		out_colors.resize((int64_t)cc.size());
		if (!cc.empty()) {
			std::copy(cc.begin(), cc.end(), out_colors.ptrw());
		}
		out_indices.resize((int64_t)ci.size());
		if (!ci.empty()) {
			std::copy(ci.begin(), ci.end(), out_indices.ptrw());
		}
	} else if (!solid_idx.empty()) {
		std::vector<int32_t> chosen_idx;
		simplify_levels_pick(solid_verts, solid_normals, solid_idx, p_simplify_error, p_min_triangles, chosen_idx);
		cluster_into_vec(solid_verts, solid_colors, chosen_idx, std::max(p_cell, 0.35),
				out_verts, out_colors, out_indices);
		Color *cp = out_colors.ptrw();
		const int64_t cn = out_colors.size();
		for (int64_t k = 0; k < cn; k++) {
			cp[k].a = (float)(std::llround((double)cp[k].a * 255.0) & 15LL) / 15.0f;
		}
	}
}

inline Vector2i circle_row_run_3d(double cx, double cy, double cz, double y_lo, double y_hi, double thresh, int ry) {
	const double dy = cy < y_lo ? (y_lo - cy) : (cy > y_hi ? (cy - y_hi) : 0.0);
	const double z0 = (double)(ry * FAR_CHUNK);
	const double dz = cz < z0 ? (z0 - cz) : (cz > z0 + (double)FAR_CHUNK ? (cz - (z0 + (double)FAR_CHUNK)) : 0.0);
	const double r2 = thresh * thresh - dy * dy - dz * dz;
	if (r2 < 0.0) {
		return Vector2i(1, 0);
	}
	const double rx = std::sqrt(r2);
	return Vector2i(
			(int32_t)std::ceil((cx - rx) / (double)FAR_CHUNK) - 1,
			(int32_t)std::floor((cx + rx) / (double)FAR_CHUNK));
}

void enqueue_span(const Dictionary &row, int ry, int x0, int x1,
		std::unordered_set<Vector2i, Vec2iHash> &queued, Array &todo) {
	if (x0 > x1 || row.is_empty()) {
		return;
	}
	if ((int64_t)(x1 - x0 + 1) <= row.size()) {
		for (int x = x0; x <= x1; x++) {
			if (row.has((int64_t)x)) {
				const Vector2i c(x, ry);
				if (queued.insert(c).second) {
					todo.append(c);
				}
			}
		}
	} else {
		const Array xs = row.keys();
		const int64_t n = xs.size();
		for (int64_t i = 0; i < n; i++) {
			const int x = (int)(int64_t)xs[i];
			if (x >= x0 && x <= x1) {
				const Vector2i c(x, ry);
				if (queued.insert(c).second) {
					todo.append(c);
				}
			}
		}
	}
}

} // namespace

Dictionary FarBakeNative::bake(const Array &p_surfaces, const Array &p_crown_surfaces,
		double p_simplify_error, double p_cell, double p_crown_cell,
		double p_cell_coarse, int p_min_triangles) const {
	const int64_t t0 = Time::get_singleton()->get_ticks_usec();

	PackedVector3Array verts;
	PackedColorArray colors;
	PackedInt32Array indices;
	PackedVector3Array coarse_verts;
	PackedColorArray coarse_colors;
	PackedInt32Array coarse_indices;
	PackedVector3Array crown_verts;
	PackedColorArray crown_colors;
	PackedInt32Array crown_indices;

	if (!p_surfaces.is_empty()) {
		std::vector<Vector3> all_verts;
		std::vector<Vector3> all_normals;
		std::vector<Color> all_colors;
		std::vector<int32_t> all_idx;
		const int64_t sn = p_surfaces.size();
		for (int64_t i = 0; i < sn; i++) {
			if (p_surfaces[i].get_type() == Variant::ARRAY) {
				append_surface(p_surfaces[i], all_verts, all_normals, all_colors, all_idx);
			}
		}
		if (!all_verts.empty() && !all_idx.empty()) {
			std::vector<int32_t> chosen_idx;
			simplify_levels_pick(all_verts, all_normals, all_idx, p_simplify_error, p_min_triangles, chosen_idx);
			cluster_into_vec(all_verts, all_colors, chosen_idx, p_cell, verts, colors, indices);

			if (!indices.is_empty()) {
				const int64_t vn = verts.size();
				const int64_t in = indices.size();
				std::vector<Vector3> cv(verts.ptr(), verts.ptr() + vn);
				std::vector<Color> cc(colors.ptr(), colors.ptr() + colors.size());
				std::vector<int32_t> ci(indices.ptr(), indices.ptr() + in);
				cluster_into_vec(cv, cc, ci, std::max(p_cell * 4.0, p_cell_coarse),
						coarse_verts, coarse_colors, coarse_indices);
			}
		}
	}

	if (!p_crown_surfaces.is_empty()) {
		bake_crown_impl(p_crown_surfaces, p_simplify_error, p_cell, p_crown_cell, p_min_triangles,
				crown_verts, crown_colors, crown_indices);
	}

	Dictionary out;
	out["verts"] = verts;
	out["colors"] = colors;
	out["indices"] = indices;
	out["coarse_verts"] = coarse_verts;
	out["coarse_colors"] = coarse_colors;
	out["coarse_indices"] = coarse_indices;
	out["crown_verts"] = crown_verts;
	out["crown_colors"] = crown_colors;
	out["crown_indices"] = crown_indices;
	out["usec"] = Time::get_singleton()->get_ticks_usec() - t0;
	return out;
}

Array FarBakeNative::cluster_into(const PackedVector3Array &p_verts, const PackedColorArray &p_colors,
		const PackedInt32Array &p_indices, double p_cell) const {
	PackedVector3Array ov;
	PackedColorArray oc;
	PackedInt32Array oi;
	if (!p_verts.is_empty() && p_colors.size() == p_verts.size() && !p_indices.is_empty()) {
		std::vector<Vector3> sv(p_verts.ptr(), p_verts.ptr() + p_verts.size());
		std::vector<Color> sc(p_colors.ptr(), p_colors.ptr() + p_colors.size());
		std::vector<int32_t> si(p_indices.ptr(), p_indices.ptr() + p_indices.size());
		cluster_into_vec(sv, sc, si, p_cell, ov, oc, oi);
	}
	Array out;
	out.resize(3);
	out[0] = ov;
	out[1] = oc;
	out[2] = oi;
	return out;
}

Dictionary FarBakeNative::bake_crown(const Array &p_crown_surfaces, double p_simplify_error,
		double p_cell, double p_crown_cell, int p_min_triangles) const {
	PackedVector3Array cv;
	PackedColorArray cc;
	PackedInt32Array ci;
	if (!p_crown_surfaces.is_empty()) {
		bake_crown_impl(p_crown_surfaces, p_simplify_error, p_cell, p_crown_cell, p_min_triangles, cv, cc, ci);
	}
	Dictionary out;
	out["crown_verts"] = cv;
	out["crown_colors"] = cc;
	out["crown_indices"] = ci;
	return out;
}

Dictionary FarBakeNative::diff_annulus_runs(const Dictionary &p_rows, const Dictionary &p_prev_runs,
		const Vector3 &p_at, const Vector2 &p_focus,
		double p_from, double p_full, double p_coarse_from, double p_coarse_full,
		double p_near_focus, double p_near_slack,
		bool p_far_coarse, bool p_close_merge, bool p_collect,
		const Dictionary &p_world_chunks, const Array &p_added) const {
	struct CircleSpec {
		const char *key;
		double cx, cy, cz, y_lo, y_hi, thresh;
		bool active;
	};
	const CircleSpec specs[6] = {
		{ "from", (double)p_at.x, (double)p_at.y, (double)p_at.z, 0.0, 8.0, p_from, true },
		{ "full", (double)p_at.x, (double)p_at.y, (double)p_at.z, 0.0, 8.0, p_full, true },
		{ "coarse_from", (double)p_at.x, (double)p_at.y, (double)p_at.z, 0.0, 8.0, p_coarse_from, p_far_coarse },
		{ "coarse_full", (double)p_at.x, (double)p_at.y, (double)p_at.z, 0.0, 8.0, p_coarse_full, p_far_coarse },
		{ "near", (double)p_focus.x, 0.0, (double)p_focus.y, 0.0, 0.0, p_near_focus, !p_close_merge },
		{ "far_focus", (double)p_focus.x, 0.0, (double)p_focus.y, 0.0, 0.0, p_near_focus + p_near_slack, !p_close_merge }
	};

	Dictionary prev_dicts[6];
	Dictionary next_dicts[6];
	for (int k = 0; k < 6; k++) {
		if (specs[k].active && p_prev_runs.has(specs[k].key)) {
			Variant pv = p_prev_runs[specs[k].key];
			if (pv.get_type() == Variant::DICTIONARY) {
				set_dict(prev_dicts[k], pv);
			}
		}
	}

	std::unordered_set<Vector2i, Vec2iHash> queued_set;
	Array todo;
	const Array ry_keys = p_rows.keys();
	const int64_t rn = ry_keys.size();
	if (p_collect) {
		queued_set.reserve((size_t)rn * 4 + 16);
	}

	const Vector2i empty_run(1, 0);
	for (int64_t ri = 0; ri < rn; ri++) {
		const Variant &ry_v = ry_keys[ri];
		const int ry = (int)(int64_t)ry_v;
		Dictionary row;
		bool row_loaded = false;

		for (int k = 0; k < 6; k++) {
			if (!specs[k].active) {
				continue;
			}
			const Vector2i now_run = circle_row_run_3d(
					specs[k].cx, specs[k].cy, specs[k].cz, specs[k].y_lo, specs[k].y_hi, specs[k].thresh, ry);
			next_dicts[k][ry_v] = now_run;
			if (!p_collect) {
				continue;
			}
			const Vector2i was_run = prev_dicts[k].has(ry_v) ? (Vector2i)prev_dicts[k][ry_v] : empty_run;
			if (now_run == was_run) {
				continue;
			}
			if (!row_loaded) {
				set_dict(row, p_rows[ry_v]);
				row_loaded = true;
			}
			const bool was_empty = was_run.x > was_run.y;
			const bool now_empty = now_run.x > now_run.y;
			if (was_empty) {
				enqueue_span(row, ry, now_run.x - 1, now_run.y + 1, queued_set, todo);
			} else if (now_empty) {
				enqueue_span(row, ry, was_run.x - 1, was_run.y + 1, queued_set, todo);
			} else if (was_run.y < now_run.x || now_run.y < was_run.x) {
				enqueue_span(row, ry, was_run.x - 1, was_run.y + 1, queued_set, todo);
				enqueue_span(row, ry, now_run.x - 1, now_run.y + 1, queued_set, todo);
			} else {
				const int lo0 = std::min(was_run.x, now_run.x) - 1;
				const int hi0 = std::max(was_run.x, now_run.x) + 1;
				const int lo1 = std::min(was_run.y, now_run.y) - 1;
				const int hi1 = std::max(was_run.y, now_run.y) + 1;
				if (hi0 >= lo1 - 1) {
					enqueue_span(row, ry, lo0, hi1, queued_set, todo);
				} else {
					enqueue_span(row, ry, lo0, hi0, queued_set, todo);
					enqueue_span(row, ry, lo1, hi1, queued_set, todo);
				}
			}
		}
	}

	if (p_collect && !p_added.is_empty()) {
		const int64_t an = p_added.size();
		for (int64_t i = 0; i < an; i++) {
			const Vector2i ac = p_added[i];
			if (p_world_chunks.has(ac) && queued_set.insert(ac).second) {
				todo.append(ac);
			}
		}
	}

	Dictionary runs_out;
	for (int k = 0; k < 6; k++) {
		runs_out[specs[k].key] = next_dicts[k];
	}
	Dictionary queued_out;
	for (const Vector2i &c : queued_set) {
		queued_out[c] = true;
	}
	Dictionary out;
	out["runs"] = runs_out;
	out["todo"] = todo;
	out["queued"] = queued_out;
	return out;
}

Dictionary FarBakeNative::decide_slice(const Array &p_todo, int p_pass_next, int p_stop,
		const Dictionary &p_world_chunks,
		const Vector3 &p_at, const Vector2 &p_focus,
		const PackedVector3Array &p_points, const PackedVector2Array &p_looks,
		const Dictionary &p_cfg, int64_t p_until_usec) const {
	const bool enabled = (bool)p_cfg.get("enabled", true);
	const double merge_from = (double)p_cfg.get("merge_from", 0.0);
	const double from = (double)p_cfg.get("from", 128.0);
	const double full = (double)p_cfg.get("full", 104.0);
	const double coarse_from = (double)p_cfg.get("coarse_from", 358.4);
	const double coarse_full = (double)p_cfg.get("coarse_full", 281.6);
	const double near_focus_lim = (double)p_cfg.get("near_focus", FAR_NEAR_FOCUS);
	const double near_slack = (double)p_cfg.get("near_slack", 12.0);
	const bool ortho = (bool)p_cfg.get("ortho", false);
	const bool ortho_far = (bool)p_cfg.get("ortho_far", false);
	const bool far_coarse = (bool)p_cfg.get("far_coarse", true);
	const bool incremental = (bool)p_cfg.get("incremental", false);
	const bool close_merge = merge_from > 0.0 && merge_from < FAR_NEAR_FOCUS;

	const StringName sn_far("far");
	const StringName sn_coarse("coarse");
	const int64_t pts_n = p_points.size();
	const Vector3 *pts_p = p_points.ptr();
	const int64_t looks_n = p_looks.size();
	const Vector2 *looks_p = p_looks.ptr();
	const double inf_d = std::numeric_limits<double>::infinity();
	const Vector2 chunk_sz((float)FAR_CHUNK, (float)FAR_CHUNK);
	const Vector3 box_sz((float)FAR_CHUNK, 8.0f, (float)FAR_CHUNK);

	Array transitions;
	int64_t far_add = 0;
	const int stop = (int)std::min<int64_t>(p_stop, p_todo.size());
	int idx = std::max(0, p_pass_next);
	int processed = 0;
	Time *time_sing = Time::get_singleton();

	while (idx < stop) {
		if (p_until_usec > 0 && processed > 0 && (processed & 63) == 0 && time_sing->get_ticks_usec() >= p_until_usec) {
			break;
		}
		processed += 1;
		const Vector2i c = p_todo[idx];
		idx += 1;

		const Variant cv_v = p_world_chunks.get(c, Variant());
		if (cv_v.get_type() != Variant::OBJECT) {
			continue;
		}
		Object *cv = cv_v;
		if (cv == nullptr) {
			continue;
		}
		const Variant s_v = cv->get(sn_far);
		if (s_v.get_type() != Variant::OBJECT) {
			continue;
		}
		Object *s = s_v;
		if (s == nullptr) {
			continue;
		}
		const bool s_far = (bool)s->get(sn_far);
		const bool s_coarse = (bool)s->get(sn_coarse);

		const Vector2 rect_pos((float)(c.x * FAR_CHUNK), (float)(c.y * FAR_CHUNK));
		const Vector2 rect_end = rect_pos + chunk_sz;
		const Vector3 lo(rect_pos.x, 0.0f, rect_pos.y);
		const Vector3 hi = lo + box_sz;

		double d = (double)p_at.distance_to(p_at.clamp(lo, hi));
		double near_focus = (double)p_focus.distance_to(p_focus.clamp(rect_pos, rect_end));
		for (int64_t pi = 0; pi < pts_n; pi++) {
			const Vector3 &pp = pts_p[pi];
			d = std::min(d, (double)pp.distance_to(pp.clamp(lo, hi)));
		}
		for (int64_t li = 0; li < looks_n; li++) {
			const Vector2 &pl = looks_p[li];
			near_focus = std::min(near_focus, (double)pl.distance_to(pl.clamp(rect_pos, rect_end)));
		}
		if (close_merge) {
			near_focus = inf_d;
		}

		bool far = s_far;
		if (!enabled || near_focus < near_focus_lim) {
			far = false;
		} else if (ortho) {
			far = ortho_far && near_focus > near_focus_lim + near_slack;
		} else if (d > from && near_focus > near_focus_lim + near_slack) {
			far = true;
		} else if (d < full) {
			far = false;
		}

		if (!incremental && far) {
			far_add += 1;
		}

		bool want_coarse = false;
		if (far && far_coarse && !ortho) {
			if (d > coarse_from) {
				want_coarse = true;
			} else if (d < coarse_full) {
				want_coarse = false;
			} else {
				want_coarse = s_coarse;
			}
		}

		if (far == s_far) {
			if (far && want_coarse != s_coarse) {
				Array tr;
				tr.resize(5);
				tr[0] = cv_v;
				tr[1] = s_v;
				tr[2] = 2;
				tr[3] = want_coarse;
				tr[4] = c;
				transitions.append(tr);
			}
			continue;
		}

		Array tr;
		tr.resize(5);
		tr[0] = cv_v;
		tr[1] = s_v;
		tr[2] = far ? 1 : 0;
		tr[3] = want_coarse;
		tr[4] = c;
		transitions.append(tr);
	}

	Dictionary out;
	out["next"] = idx;
	out["far_add"] = far_add;
	out["transitions"] = transitions;
	return out;
}

Array FarBakeNative::sort_far_priority(const Array &p_entries, const Vector2 &p_focus) const {
	const int64_t n = p_entries.size();
	if (n <= 1) {
		return p_entries.duplicate();
	}
	struct Keyed {
		int64_t idx;
		bool valid;
		bool urgent;
		float dist2;
	};
	const StringName sn_far("far");
	const StringName sn_coord("coord");
	const StringName sn_covers("covers");
	const StringName sn_full("full");

	std::vector<Keyed> items;
	items.reserve((size_t)n);
	for (int64_t i = 0; i < n; i++) {
		const Variant &ev = p_entries[i];
		if (ev.get_type() != Variant::ARRAY) {
			items.push_back(Keyed{ i, false, false, 0.0f });
			continue;
		}
		const Array entry = ev;
		Object *cv = entry.is_empty() ? nullptr : entry[0].get_validated_object();
		if (cv == nullptr) {
			items.push_back(Keyed{ i, false, false, 0.0f });
			continue;
		}
		const Variant s_v = cv->get(sn_far);
		bool urgent = false;
		if (s_v.get_type() == Variant::OBJECT) {
			Object *s = s_v;
			if (s != nullptr) {
				urgent = !(bool)s->get(sn_covers) && !(bool)s->get(sn_full);
			}
		}
		const Vector2i coord = cv->get(sn_coord);
		const Vector2 diff((float)(coord.x * FAR_CHUNK) - p_focus.x, (float)(coord.y * FAR_CHUNK) - p_focus.y);
		items.push_back(Keyed{ i, true, urgent, diff.length_squared() });
	}

	std::stable_sort(items.begin(), items.end(), [](const Keyed &a, const Keyed &b) {
		if (!a.valid || !b.valid) {
			return a.valid && !b.valid;
		}
		if (a.urgent != b.urgent) {
			return a.urgent;
		}
		return a.dist2 < b.dist2;
	});

	Array out;
	out.resize(n);
	for (int64_t i = 0; i < n; i++) {
		out[i] = p_entries[items[(size_t)i].idx];
	}
	return out;
}

// --- Tree impostors (--tree-impostor-atlas) --------------------------------------------------------
namespace {

// The camera's pitch the pictures are taken at (radians).
constexpr float IMP_ELEVATION = 0.70f;
constexpr int IMP_SUPER = 2;

struct ImpTri {
	Vector3 p[3];
	Vector3 n[3];
	Vector3 rgb[3]; // linear
	Vector2 uv[3];
	bool leaf = false;
	bool card = false; // a leaf card: cut to the round spray leaf_cut casts
};

void imp_collect(const Array &p_surfaces, bool p_leaf, std::vector<ImpTri> &out) {
	for (int64_t si = 0; si < p_surfaces.size(); si++) {
		if (p_surfaces[si].get_type() != Variant::ARRAY) {
			continue;
		}
		const Array s = p_surfaces[si];
		std::vector<Vector3> v, n;
		std::vector<Color> c;
		std::vector<int32_t> idx;
		append_surface(s, v, n, c, idx);
		const int64_t vn = (int64_t)v.size();
		PackedVector2Array uvs;
		if (p_leaf && s.size() > 7 && s[7].get_type() == Variant::PACKED_VECTOR2_ARRAY) {
			uvs = s[7];
		}
		const bool has_uv = uvs.size() == vn && vn > 0;
		const bool all_core = s.size() > 8 && (bool)s[8];
		for (size_t t = 0; t + 2 < idx.size(); t += 3) {
			ImpTri tri;
			bool ok = true;
			for (int k = 0; k < 3; k++) {
				const int32_t i = idx[t + (size_t)k];
				if (i < 0 || i >= vn || i >= (int64_t)c.size()) {
					ok = false;
					break;
				}
				tri.p[k] = v[(size_t)i];
				tri.n[k] = n[(size_t)i];
				const Color &q = c[(size_t)i]; // (square roots of linear)
				tri.rgb[k] = Vector3(q.r * q.r, q.g * q.g, q.b * q.b);
				tri.uv[k] = has_uv ? uvs[i] : Vector2(-1.0f, -1.0f);
			}
			if (!ok) {
				continue;
			}
			tri.leaf = p_leaf;
			tri.card = p_leaf && has_uv && !all_core && tri.uv[0].x >= -0.5f;
			out.push_back(tri);
		}
	}
}

// noise.gdshaderinc hash12, as lod_mesher_native.cpp picks a tree's leaf colour.
double imp_hash12(float px_in, float py_in) {
	const auto wrap = [](double v, double by) { return v - std::floor(v / by) * by; };
	double x = wrap(wrap((double)px_in, 4096.0) * 0.1031, 1.0);
	double y = wrap(wrap((double)py_in, 4096.0) * 0.1031, 1.0);
	double z = x;
	const double d = x * (y + 33.33) + y * (z + 33.33) + z * (x + 33.33);
	x += d;
	y += d;
	z += d;
	return wrap((x + y) * z, 1.0);
}

uint8_t imp_byte(float v) {
	return (uint8_t)std::lround(std::min(std::max(v, 0.0f), 1.0f) * 255.0f);
}

// One view into `color` and `normal` (tile * tile * 4 bytes each). Colour: square root of linear, A the
// share of the pixel covered. Normal: view space * 0.5 + 0.5, A the share of it that is leaf.
void imp_view(const std::vector<ImpTri> &tris, const Vector3 &centre, float half, float yaw, int tile,
		uint8_t *color, uint8_t *normal) {
	const float ce = std::cos(IMP_ELEVATION), se = std::sin(IMP_ELEVATION);
	const float sa = std::sin(yaw), ca = std::cos(yaw);
	const Vector3 toward(ce * sa, se, ce * ca);
	const Vector3 right(ca, 0.0f, -sa);
	const Vector3 up(-se * sa, ce, -se * ca);
	const int w = tile * IMP_SUPER;
	const size_t px = (size_t)w * (size_t)w;
	std::vector<float> depth(px, -1.0e30f);
	std::vector<Vector3> col(px), nor(px);
	std::vector<uint8_t> hit(px, 0); // 0 none, 1 wood, 2 leaf
	const float scale = (float)w / (2.0f * half);
	for (const ImpTri &t : tris) {
		float x[3], y[3], d[3];
		for (int k = 0; k < 3; k++) {
			const Vector3 r = t.p[k] - centre;
			x[k] = ((float)r.dot(right) + half) * scale;
			y[k] = (half - (float)r.dot(up)) * scale;
			d[k] = (float)r.dot(toward);
		}
		const float area = (x[1] - x[0]) * (y[2] - y[0]) - (x[2] - x[0]) * (y[1] - y[0]);
		if (std::fabs(area) < 1.0e-6f) {
			continue;
		}
		const int x0 = std::max(0, (int)std::floor(std::min(x[0], std::min(x[1], x[2]))));
		const int x1 = std::min(w - 1, (int)std::ceil(std::max(x[0], std::max(x[1], x[2]))));
		const int y0 = std::max(0, (int)std::floor(std::min(y[0], std::min(y[1], y[2]))));
		const int y1 = std::min(w - 1, (int)std::ceil(std::max(y[0], std::max(y[1], y[2]))));
		for (int py = y0; py <= y1; py++) {
			for (int qx = x0; qx <= x1; qx++) {
				const float sx = (float)qx + 0.5f, sy = (float)py + 0.5f;
				const float b1 = ((sx - x[0]) * (y[2] - y[0]) - (x[2] - x[0]) * (sy - y[0])) / area;
				const float b2 = ((x[1] - x[0]) * (sy - y[0]) - (sx - x[0]) * (y[1] - y[0])) / area;
				const float b0 = 1.0f - b1 - b2;
				if (b0 < 0.0f || b1 < 0.0f || b2 < 0.0f) {
					continue;
				}
				const float z = b0 * d[0] + b1 * d[1] + b2 * d[2];
				const size_t at = (size_t)py * (size_t)w + (size_t)qx;
				if (z <= depth[at]) {
					continue;
				}
				if (t.card) {
					const Vector2 uv = t.uv[0] * b0 + t.uv[1] * b1 + t.uv[2] * b2;
					const float du = (float)uv.x - 0.5f, dv = (float)uv.y - 0.5f;
					if (du * du + dv * dv > 0.25f) {
						continue;
					}
				}
				depth[at] = z;
				col[at] = t.rgb[0] * b0 + t.rgb[1] * b1 + t.rgb[2] * b2;
				Vector3 nm = (t.n[0] * b0 + t.n[1] * b1 + t.n[2] * b2).normalized();
				if (nm.dot(toward) < 0.0f) {
					nm = -nm;
				}
				if (t.leaf) {
					// Leaf cards point anywhere: mostly the crown's own roundness lights them.
					const Vector3 round = (t.p[0] * b0 + t.p[1] * b1 + t.p[2] * b2 - centre).normalized();
					nm = (nm * 0.4f + round * 0.6f).normalized();
				}
				nor[at] = Vector3(nm.dot(right), nm.dot(up), nm.dot(toward));
				hit[at] = t.leaf ? 2 : 1;
			}
		}
	}
	for (int ty = 0; ty < tile; ty++) {
		for (int tx = 0; tx < tile; tx++) {
			Vector3 c, n;
			int covered = 0, leaves = 0;
			for (int j = 0; j < IMP_SUPER; j++) {
				for (int i = 0; i < IMP_SUPER; i++) {
					const size_t at = (size_t)(ty * IMP_SUPER + j) * (size_t)w + (size_t)(tx * IMP_SUPER + i);
					if (hit[at] == 0) {
						continue;
					}
					c += col[at];
					n += nor[at];
					covered++;
					leaves += hit[at] == 2 ? 1 : 0;
				}
			}
			const size_t o = ((size_t)ty * (size_t)tile + (size_t)tx) * 4;
			const float inv = covered > 0 ? 1.0f / (float)covered : 0.0f;
			c *= inv;
			n = covered > 0 ? n.normalized() : Vector3(0.0f, 0.0f, 1.0f);
			color[o] = imp_byte(std::sqrt(std::max((float)c.x, 0.0f)));
			color[o + 1] = imp_byte(std::sqrt(std::max((float)c.y, 0.0f)));
			color[o + 2] = imp_byte(std::sqrt(std::max((float)c.z, 0.0f)));
			color[o + 3] = imp_byte((float)covered / (float)(IMP_SUPER * IMP_SUPER));
			normal[o] = imp_byte((float)n.x * 0.5f + 0.5f);
			normal[o + 1] = imp_byte((float)n.y * 0.5f + 0.5f);
			normal[o + 2] = imp_byte((float)n.z * 0.5f + 0.5f);
			normal[o + 3] = imp_byte((float)leaves * inv);
		}
	}
	// Spread colours into the empty pixels, so the mipmaps don't darken the edges.
	std::vector<uint8_t> filled((size_t)tile * (size_t)tile);
	for (size_t i = 0; i < filled.size(); i++) {
		filled[i] = color[i * 4 + 3] > 0;
	}
	for (int pass = 0; pass < 6; pass++) {
		std::vector<uint8_t> next = filled;
		for (int ty = 0; ty < tile; ty++) {
			for (int tx = 0; tx < tile; tx++) {
				const size_t at = (size_t)ty * (size_t)tile + (size_t)tx;
				if (filled[at]) {
					continue;
				}
				const int around[4][2] = { { tx - 1, ty }, { tx + 1, ty }, { tx, ty - 1 }, { tx, ty + 1 } };
				for (const auto &a : around) {
					if (a[0] < 0 || a[1] < 0 || a[0] >= tile || a[1] >= tile) {
						continue;
					}
					const size_t from = (size_t)a[1] * (size_t)tile + (size_t)a[0];
					if (!filled[from]) {
						continue;
					}
					std::memcpy(color + at * 4, color + from * 4, 3);
					std::memcpy(normal + at * 4, normal + from * 4, 4);
					next[at] = 1;
					break;
				}
			}
		}
		filled.swap(next);
	}
}

} // namespace

extern "C" const char zenith_source_mark[]; // source_mark.gen.cpp, written by SConstruct

// Part of the pictures' cache key: new with every change of the library's sources, so a changed baker never
// reads pictures an older one made, with no number to raise by hand. (Not the build's time: the same sources
// give the same library, and the Linux and macOS builds refuse __DATE__.)
String FarBakeNative::impostor_version() const {
	return String(zenith_source_mark);
}

Dictionary FarBakeNative::impostor(const Array &p_surfaces, const Array &p_crown_surfaces, int p_views, int p_tile) const {
	Dictionary out;
	if (p_views < 1 || p_views > 32 || p_tile < 8 || p_tile > 256) {
		return out;
	}
	std::vector<ImpTri> tris;
	imp_collect(p_surfaces, false, tris);
	imp_collect(p_crown_surfaces, true, tris);
	if (tris.empty()) {
		return out;
	}
	Vector3 lo = tris[0].p[0], hi = tris[0].p[0];
	for (const ImpTri &t : tris) {
		for (int k = 0; k < 3; k++) {
			lo = lo.min(t.p[k]);
			hi = hi.max(t.p[k]);
		}
	}
	// On the model's own upright axis (x = z = 0), so a turned tree stays where it stands.
	const Vector3 centre(0.0f, (lo.y + hi.y) * 0.5f, 0.0f);
	const float ce = std::cos(IMP_ELEVATION), se = std::sin(IMP_ELEVATION);
	float half = 0.05f;
	for (const ImpTri &t : tris) {
		for (int k = 0; k < 3; k++) {
			const Vector3 r = t.p[k] - centre;
			const float reach = std::sqrt((float)(r.x * r.x + r.z * r.z));
			half = std::max(half, std::max(reach, std::fabs((float)r.y) * ce + reach * se));
		}
	}
	const size_t one = (size_t)p_tile * (size_t)p_tile * 4;
	PackedByteArray color, normal;
	color.resize((int64_t)(one * (size_t)p_views));
	normal.resize((int64_t)(one * (size_t)p_views));
	for (int v = 0; v < p_views; v++) {
		const float yaw = (float)v * 6.28318530718f / (float)p_views;
		imp_view(tris, centre, half, yaw, p_tile, color.ptrw() + one * (size_t)v, normal.ptrw() + one * (size_t)v);
	}
	out["color"] = color;
	out["normal"] = normal;
	out["center_y"] = (double)centre.y;
	out["half"] = (double)half;
	return out;
}

// The quads that stand for trees in a far merge. p_trees: [layer, center_y, half, leaf tints, transforms]
// a model. A tree that has lost much of its leaves, or is charred, keeps its puffs: its transform comes
// back in "rest" (one Array a model). The per-tree tint, grey and pollution place are worked out as
// LodMesherNative::merge does for the puff crowns.
Dictionary FarBakeNative::impostor_quads(const Array &p_trees) const {
	PackedVector3Array verts;
	PackedVector2Array uv, uv2;
	PackedColorArray colors;
	PackedFloat32Array custom;
	PackedInt32Array indices;
	Array rest;
	float max_half = 0.0f;
	for (int64_t m = 0; m < p_trees.size(); m++) {
		const Array g = p_trees[m];
		const int layer = (int)g[0];
		const float center_y = (float)(double)g[1];
		const float half = (float)(double)g[2];
		const PackedVector3Array leaf = g[3];
		const Array xforms = g[4];
		Array left;
		for (int64_t xi = 0; xi < xforms.size(); xi++) {
			const Transform3D xf = xforms[xi];
			const float look_y = (float)xf.basis.rows[1][2];
			const int look = look_y > 0.0f && look_y < 0.00013f ? (int)(look_y * 1073741824.0f + 0.5f) : 0;
			// (tree_state.gdshaderinc tree_gone's first step: past a fifth of the leaves gone, puffs.)
			const bool bare = look > 0 && (((look >> 9) & 15) > 2 || (float)xf.origin.y == look_y);
			if (bare) {
				left.push_back(xf);
				continue;
			}
			const float ox = xf.origin.x, oz = xf.origin.z;
			Color tint(1.0f, 1.0f, 1.0f, 0.0f);
			if (leaf.size() > 0) {
				const float hx = ox * 3.17f + 0.5f, hz = oz * 3.17f + 0.5f;
				const double seed = imp_hash12(hx, hz);
				double f = seed * 13.37 + 0.21;
				f -= std::floor(f);
				int ti = (int)(f * (double)leaf.size());
				if (look > 0) {
					ti = (look >> 1) & 255;
				}
				ti = std::min(std::max(ti, 0), (int)leaf.size() - 1);
				const Vector3 lt = leaf[ti];
				tint.r = std::sqrt(std::max((float)lt.x, 0.0f));
				tint.g = std::sqrt(std::max((float)lt.y, 0.0f));
				tint.b = std::sqrt(std::max((float)lt.z, 0.0f));
			}
			tint.a = look > 0 ? (float)((look >> 13) & 15) / 15.0f : 0.0f;
			const Vector3 sx(xf.basis.rows[0][0], xf.basis.rows[1][0], xf.basis.rows[2][0]);
			const Vector3 sz(xf.basis.rows[0][2], 0.0f, xf.basis.rows[2][2]);
			// (rows[1][2], in the z column, carries the look: the yaw leaves it out.)
			const Vector3 sy(xf.basis.rows[0][1], xf.basis.rows[1][1], xf.basis.rows[2][1]);
			const float wide = (float)sx.length();
			const float scale = std::max(wide, (float)sy.length());
			const float yaw = std::atan2((float)sz.x, (float)sz.z);
			const Vector3 at = xf.origin + Vector3(0.0f, center_y * (float)sy.length(), 0.0f);
			const float h = half * scale;
			max_half = std::max(max_half, h);
			const int32_t base = (int32_t)verts.size();
			for (int k = 0; k < 4; k++) {
				verts.push_back(at);
				uv.push_back(Vector2(k == 1 || k == 2 ? 1.0f : -1.0f, k >= 2 ? 1.0f : -1.0f));
				uv2.push_back(Vector2(look > 0 ? ox + 4.0e6f : ox, oz));
				colors.push_back(tint);
				custom.push_back((float)layer);
				custom.push_back(yaw);
				custom.push_back(h);
				custom.push_back(0.0f);
			}
			const int32_t tri[6] = { 0, 2, 1, 0, 3, 2 };
			for (int k = 0; k < 6; k++) {
				indices.push_back(base + tri[k]);
			}
		}
		rest.push_back(left);
	}
	Dictionary out;
	out["v"] = verts;
	out["uv"] = uv;
	out["uv2"] = uv2;
	out["c"] = colors;
	out["custom"] = custom;
	out["i"] = indices;
	out["rest"] = rest;
	out["half"] = (double)max_half;
	return out;
}

void FarBakeNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("impostor", "surfaces", "crown_surfaces", "views", "tile"), &FarBakeNative::impostor);
	ClassDB::bind_method(D_METHOD("impostor_version"), &FarBakeNative::impostor_version);
	ClassDB::bind_method(D_METHOD("impostor_quads", "trees"), &FarBakeNative::impostor_quads);
	ClassDB::bind_method(D_METHOD("bake", "surfaces", "crown_surfaces", "simplify_error", "cell", "crown_cell", "cell_coarse", "min_triangles"),
			&FarBakeNative::bake, DEFVAL(0.8), DEFVAL(200));
	ClassDB::bind_method(D_METHOD("cluster_into", "verts", "colors", "indices", "cell"),
			&FarBakeNative::cluster_into);
	ClassDB::bind_method(D_METHOD("bake_crown", "crown_surfaces", "simplify_error", "cell", "crown_cell", "min_triangles"),
			&FarBakeNative::bake_crown, DEFVAL(200));
	ClassDB::bind_method(D_METHOD("diff_annulus_runs", "rows", "prev_runs", "at", "focus", "from", "full",
								 "coarse_from", "coarse_full", "near_focus", "near_slack",
								 "far_coarse", "close_merge", "collect", "world_chunks", "added"),
			&FarBakeNative::diff_annulus_runs);
	ClassDB::bind_method(D_METHOD("decide_slice", "todo", "pass_next", "stop", "world_chunks", "at", "focus",
								 "points", "looks", "cfg", "until_usec"),
			&FarBakeNative::decide_slice);
	ClassDB::bind_method(D_METHOD("sort_far_priority", "entries", "focus"),
			&FarBakeNative::sort_far_priority);
}
