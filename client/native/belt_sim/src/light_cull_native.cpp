// SPDX-License-Identifier: GPL-3.0-or-later
#include "light_cull_native.h"

#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/math.hpp>

#include <algorithm>
#include <cmath>
#include <limits>

using namespace godot;

namespace {

constexpr double LIGHT_MIN_DENOM = 1e-4;
constexpr double TAU_VAL = 6.28318530717958647692;
constexpr double DIRECTION_STEP_RAD = TAU_VAL / 16.0;

inline bool pt_in_frustum(const float *p_f, int p_plane_count, float p_x, float p_y, float p_z, float p_margin) {
	for (int i = 0; i < p_plane_count; i++) {
		const float *pl = p_f + (int64_t)i * 4;
		if (pl[0] * p_x + pl[1] * p_y + pl[2] * p_z + pl[3] > p_margin) {
			return false;
		}
	}
	return true;
}

inline double smooth_fade_calc(double p_lo, double p_hi, double p_d) {
	if (p_d <= p_lo) {
		return 1.0;
	}
	if (p_d >= p_hi || p_hi <= p_lo) {
		return 0.0;
	}
	const double t = (p_d - p_lo) / std::max(p_hi - p_lo, 1e-6);
	return 1.0 - t * t * (3.0 - 2.0 * t);
}

inline double clampd(double p_v, double p_lo, double p_hi) {
	return p_v < p_lo ? p_lo : (p_v > p_hi ? p_hi : p_v);
}

inline float clampf_val(float p_v, float p_lo, float p_hi) {
	return p_v < p_lo ? p_lo : (p_v > p_hi ? p_hi : p_v);
}

inline double lerpd(double p_a, double p_b, double p_t) {
	return p_a + (p_b - p_a) * p_t;
}

inline double move_toward_d(double p_from, double p_to, double p_delta) {
	if (std::abs(p_to - p_from) <= p_delta) {
		return p_to;
	}
	return p_from + (p_to > p_from ? p_delta : -p_delta);
}

struct CandItem {
	int32_t idx;
	float d2;
	int32_t bucket;
};

} // namespace

PackedFloat32Array LightCullNative::build_frustum(const TypedArray<Plane> &p_planes, const Vector3 &p_ahead) const {
	PackedFloat32Array out;
	const int n = p_planes.size();
	std::vector<float> tmp;
	tmp.reserve((size_t)n * 4);
	for (int i = 0; i < n; i++) {
		const Variant v = p_planes[i];
		if (v.get_type() != Variant::PLANE) {
			continue;
		}
		const Plane p = v;
		if (p.normal.length_squared() < 0.0001f) {
			continue;
		}
		const float s = (p.distance_to(p_ahead) <= 0.0f) ? 1.0f : -1.0f;
		tmp.push_back(s * p.normal.x);
		tmp.push_back(s * p.normal.y);
		tmp.push_back(s * p.normal.z);
		tmp.push_back(-s * p.d);
	}
	out.resize((int64_t)tmp.size());
	if (!tmp.empty()) {
		std::copy(tmp.begin(), tmp.end(), out.ptrw());
	}
	return out;
}

bool LightCullNative::point_in_frustum(const PackedFloat32Array &p_frustum, const Vector3 &p_pt, double p_margin) const {
	const int planes = (int)(p_frustum.size() / 4);
	if (planes <= 0) {
		return true;
	}
	return pt_in_frustum(p_frustum.ptr(), planes, (float)p_pt.x, (float)p_pt.y, (float)p_pt.z, (float)p_margin);
}

double LightCullNative::smooth_fade(double p_lo, double p_hi, double p_d) const {
	return smooth_fade_calc(p_lo, p_hi, p_d);
}

Color LightCullNative::glow_tint(const Color &p_c, const Color &p_glow_color) const {
	const Color g = p_glow_color.srgb_to_linear();
	const Color l = p_c.srgb_to_linear();
	const float gg = std::max(g.g, (float)LIGHT_MIN_DENOM);
	const float gb = std::max(g.b, (float)LIGHT_MIN_DENOM);
	return Color(l.r, l.g * g.r / gg, l.b * g.r / gb, 1.0f);
}

int LightCullNative::cull_lamps(const PackedVector2Array &p_pos, const Vector2 &p_focus, double p_detail_dist,
		double p_near2, double p_margin, double p_light_height, int p_max_bulbs,
		bool p_use_frustum, const PackedFloat32Array &p_frustum) {
	const int n = (int)p_pos.size();
	if (n <= 0 || p_max_bulbs <= 0) {
		order_.resize(0);
		d2_.resize(0);
		buckets_.resize(0);
		return 0;
	}
	const Vector2 *pos = p_pos.ptr();
	const int planes = (int)(p_frustum.size() / 4);
	const bool use_planes = p_use_frustum && planes > 0;
	const float *fptr = use_planes ? p_frustum.ptr() : nullptr;

	const double det2 = std::isinf(p_detail_dist) ? std::numeric_limits<double>::infinity() : (p_detail_dist * p_detail_dist);
	const float fx = (float)p_focus.x;
	const float fy = (float)p_focus.y;
	const float lh = (float)p_light_height;
	const float margin = (float)p_margin;

	std::vector<CandItem> near_items;
	std::vector<CandItem> far_items;
	near_items.reserve((size_t)n);

	for (int i = 0; i < n; i++) {
		const float dx = pos[i].x - fx;
		const float dy = pos[i].y - fy;
		const float d2 = dx * dx + dy * dy;
		if ((double)d2 <= det2) {
			int32_t b = 0;
			if (use_planes && (double)d2 > p_near2) {
				if (!pt_in_frustum(fptr, planes, pos[i].x, lh, pos[i].y, margin)) {
					b = 1;
				}
			}
			near_items.push_back({i, d2, b});
		} else {
			far_items.push_back({i, d2, 2});
		}
	}

	auto cmp = [](const CandItem &a, const CandItem &b) {
		if (a.bucket != b.bucket) {
			return a.bucket < b.bucket;
		}
		return a.d2 < b.d2;
	};
	std::stable_sort(near_items.begin(), near_items.end(), cmp);

	if (!far_items.empty() && (int)(near_items.size() + far_items.size()) > p_max_bulbs) {
		if (use_planes) {
			for (CandItem &fe : far_items) {
				const Vector2 &fp = pos[fe.idx];
				if (!pt_in_frustum(fptr, planes, fp.x, lh, fp.y, margin)) {
					fe.bucket = 3;
				}
			}
		}
		std::stable_sort(far_items.begin(), far_items.end(), cmp);
	}

	const int total = (int)(near_items.size() + far_items.size());
	const int lit = std::min(total, p_max_bulbs);
	order_.resize(lit);
	d2_.resize(lit);
	buckets_.resize(lit);
	int32_t *ord_w = order_.ptrw();
	float *d2_w = d2_.ptrw();
	int32_t *b_w = buckets_.ptrw();

	const int near_n = (int)near_items.size();
	for (int k = 0; k < lit; k++) {
		const CandItem &it = (k < near_n) ? near_items[(size_t)k] : far_items[(size_t)(k - near_n)];
		ord_w[k] = it.idx;
		d2_w[k] = it.d2;
		b_w[k] = it.bucket;
	}
	return lit;
}

int LightCullNative::pack_lamps(const PackedVector2Array &p_pos, const PackedColorArray &p_colors,
		const PackedByteArray &p_flags, const PackedFloat32Array &p_heights,
		const PackedFloat64Array &p_params) {
	if (p_params.size() < 28) {
		bulb_aabb_ = AABB();
		spots_.resize(0);
		tints_.resize(0);
		real_weights_.resize(0);
		light_visible_.resize(0);
		lamp_splat_pos_.resize(0);
		lamp_splat_col_.resize(0);
		lamp_splat_rng_.resize(0);
		return 0;
	}

	const double *P = p_params.ptr();
	const float glow_share = (float)P[0];
	const float light_share = (float)P[1];
	const double detail_distance = P[2];
	const float glass_height = (float)P[3];
	const float light_height = (float)P[4];
	const float light_range = (float)P[5];
	const float colored_range = (float)P[6];
	const float far_light_range = (float)P[7];
	const float far_colored_range = (float)P[8];
	const Color glow_color((float)P[9], (float)P[10], (float)P[11], 1.0f);
	const float dim_glow = (float)P[12];
	const Color light_color((float)P[13], (float)P[14], (float)P[15], 1.0f);
	const float light_energy = (float)P[16];
	const float dim_light_energy = (float)P[17];
	const double fade_frac = P[18];
	const float near_ground_gain = (float)P[19];
	const float lightmap_gain = (float)P[20];
	const int max_lights = std::max(0, (int)P[21]);
	const int mm_cap = std::max(0, (int)P[22]);
	const bool full_detail = P[23] > 0.5;
	const bool legacy_lights = P[24] > 0.5;
	const bool far_lights_enabled = P[25] > 0.5;
	const bool tight_cull = P[26] > 0.5;
	const bool use_old_radius = P[27] > 0.5;

	const int cand_n = (int)std::min(p_pos.size(), p_flags.size());
	const int col_n = (int)p_colors.size();
	const int lit = (int)std::min<int64_t>(order_.size(), std::min(p_heights.size(), std::min(d2_.size(), buckets_.size())));

	spots_.resize(lit);
	tints_.resize(lit);
	real_weights_.resize(lit);
	light_visible_.resize(max_lights);
	light_pos_.resize(max_lights);
	light_col_.resize(max_lights);
	light_energy_.resize(max_lights);
	light_range_.resize(max_lights);
	if (max_lights > 0) {
		std::fill(light_visible_.ptrw(), light_visible_.ptrw() + max_lights, 0);
	}

	lamp_splat_pos_.resize(0);
	lamp_splat_col_.resize(0);
	lamp_splat_rng_.resize(0);

	if (lit <= 0 || cand_n <= 0) {
		bulb_aabb_ = AABB();
		return 0;
	}

	const int64_t need_floats = (int64_t)std::max(mm_cap, lit) * 16;
	if (bulb_buf_.size() != need_floats) {
		bulb_buf_.resize(need_floats);
	}

	const Vector2 *pos_ptr = p_pos.ptr();
	const Color *col_ptr = p_colors.ptr();
	const uint8_t *flg_ptr = p_flags.ptr();
	const float *h_ptr = p_heights.ptr();
	const int32_t *ord_ptr = order_.ptr();
	const float *d2_ptr = d2_.ptr();
	const int32_t *b_ptr = buckets_.ptr();

	float *buf_w = bulb_buf_.ptrw();
	Vector3 *spots_w = spots_.ptrw();
	Color *tints_w = tints_.ptrw();
	float *rw_w = real_weights_.ptrw();

	const Color glow_lin = glow_color.srgb_to_linear();
	const float gg = std::max(glow_lin.g, (float)LIGHT_MIN_DENOM);
	const float gb = std::max(glow_lin.b, (float)LIGHT_MIN_DENOM);

	float min_x = std::numeric_limits<float>::infinity();
	float min_y = std::numeric_limits<float>::infinity();
	float min_z = std::numeric_limits<float>::infinity();
	float max_x = -std::numeric_limits<float>::infinity();
	float max_y = -std::numeric_limits<float>::infinity();
	float max_z = -std::numeric_limits<float>::infinity();

	for (int i = 0; i < lit; i++) {
		const int32_t idx = ord_ptr[i];
		if (idx < 0 || idx >= cand_n) {
			spots_w[i] = Vector3();
			tints_w[i] = Color();
			rw_w[i] = 0.0f;
			continue;
		}
		const Vector2 &pos = pos_ptr[idx];
		const uint8_t fl = flg_ptr[idx];
		const bool is_dim = (fl & 1) != 0;
		const bool is_col = (fl & 2) != 0 && idx < col_n;

		const float wx = pos.x;
		const float wy = glass_height + h_ptr[i];
		const float wz = pos.y;
		spots_w[i] = Vector3(wx, wy, wz);

		Color tint(1.0f, 1.0f, 1.0f, 1.0f);
		if (is_col) {
			const Color l = col_ptr[idx].srgb_to_linear();
			tint = Color(l.r, l.g * glow_lin.r / gg, l.b * glow_lin.r / gb, 1.0f);
		}
		if (is_dim) {
			tint = Color(tint.r * dim_glow, tint.g * dim_glow, tint.b * dim_glow, tint.a);
		}
		const Color c_out(tint.r * glow_share, tint.g * glow_share, tint.b * glow_share, tint.a);
		tints_w[i] = c_out;
		rw_w[i] = 0.0f;

		float *o = buf_w + (int64_t)i * 16;
		o[0] = 1.0f; o[1] = 0.0f; o[2] = 0.0f; o[3] = wx;
		o[4] = 0.0f; o[5] = 1.0f; o[6] = 0.0f; o[7] = wy;
		o[8] = 0.0f; o[9] = 0.0f; o[10] = 1.0f; o[11] = wz;
		o[12] = c_out.r; o[13] = c_out.g; o[14] = c_out.b; o[15] = c_out.a;

		min_x = std::min(min_x, wx);
		min_y = std::min(min_y, wy);
		min_z = std::min(min_z, wz);
		max_x = std::max(max_x, wx);
		max_y = std::max(max_y, wy);
		max_z = std::max(max_z, wz);
	}
	if (min_x <= max_x) {
		bulb_aabb_ = AABB(Vector3(min_x - 2.0f, min_y - 2.0f, min_z - 2.0f),
				Vector3((max_x - min_x) + 4.0f, (max_y - min_y) + 4.0f, (max_z - min_z) + 4.0f));
	} else {
		bulb_aabb_ = AABB();
	}

	double in_view_cut = detail_distance;
	if (!legacy_lights && !full_detail && far_lights_enabled && lit > max_lights && max_lights > 0) {
		const int last_idx = std::min(lit, max_lights) - 1;
		if (b_ptr[last_idx] == 0 && b_ptr[max_lights] == 0) {
			in_view_cut = std::min(detail_distance, std::max(std::sqrt((double)d2_ptr[last_idx]), 16.0));
		}
	}
	const int max_bucket = (tight_cull && !full_detail && !legacy_lights) ? 0 : 1;

	uint8_t *lv_w = light_visible_.ptrw();
	Vector3 *lp_w = light_pos_.ptrw();
	Color *lc_w = light_col_.ptrw();
	float *le_w = light_energy_.ptrw();
	float *lr_w = light_range_.ptrw();

	const float dy_light = light_height - glass_height;
	const int light_slots = std::min(lit, max_lights);
	for (int i = 0; i < light_slots; i++) {
		const int32_t idx = ord_ptr[i];
		if (idx < 0 || idx >= cand_n) {
			continue;
		}
		if (!(full_detail || legacy_lights || b_ptr[i] <= max_bucket)) {
			continue;
		}
		const uint8_t fl = flg_ptr[idx];
		const bool is_dim = (fl & 1) != 0;
		const bool is_col = (fl & 2) != 0 && idx < col_n;
		const float lamp_e = is_dim ? dim_light_energy : light_energy;
		const float base_e = lamp_e * light_share;
		float rw = 1.0f;
		if (far_lights_enabled && !legacy_lights && !full_detail) {
			const double dist = std::sqrt((double)d2_ptr[i]);
			const double cut = (b_ptr[i] == 0) ? in_view_cut : detail_distance;
			rw = (float)smooth_fade_calc(cut * (1.0 - fade_frac), cut, dist);
		}
		if (rw <= 0.01f) {
			rw_w[i] = 0.0f;
			continue;
		}
		rw_w[i] = rw;
		lv_w[i] = 1;
		lp_w[i] = spots_w[i] + Vector3(0.0f, dy_light, 0.0f);
		le_w[i] = base_e * rw;
		lc_w[i] = is_col ? col_ptr[idx] : light_color;
		lr_w[i] = is_col ? colored_range : light_range;
	}

	if (far_lights_enabled && !legacy_lights) {
		const Color white_lin = light_color.srgb_to_linear();
		const float far_white_rng = use_old_radius ? light_range : far_light_range;
		const float far_col_rng = use_old_radius ? colored_range : far_colored_range;

		std::vector<Vector2> sp_pos;
		std::vector<Color> sp_col;
		std::vector<float> sp_rng;
		sp_pos.reserve((size_t)lit);
		sp_col.reserve((size_t)lit);
		sp_rng.reserve((size_t)lit);

		for (int i = 0; i < lit; i++) {
			const int32_t idx = ord_ptr[i];
			if (idx < 0 || idx >= cand_n) {
				continue;
			}
			const uint8_t fl = flg_ptr[idx];
			const bool is_dim = (fl & 1) != 0;
			const bool is_col = (fl & 2) != 0 && idx < col_n;
			const float rw = rw_w[i];
			const float fw = 1.0f - rw;
			const Color lin_col = is_col ? col_ptr[idx].srgb_to_linear() : white_lin;
			const float rng = is_col ? far_col_rng : far_white_rng;
			const float lamp_e = is_dim ? dim_light_energy : light_energy;
			if (fw > 0.01f) {
				const float e = lamp_e * light_share * fw * lightmap_gain;
				if (e > 0.005f) {
					sp_pos.push_back(pos_ptr[idx]);
					sp_col.push_back(Color(lin_col.r * e, lin_col.g * e, lin_col.b * e, 1.0f));
					sp_rng.push_back(rng);
				}
			}
			if (rw > 0.01f) {
				const float near_e = lamp_e * light_share * rw * near_ground_gain;
				if (near_e > 0.005f) {
					sp_pos.push_back(pos_ptr[idx]);
					sp_col.push_back(Color(lin_col.r * near_e, lin_col.g * near_e, lin_col.b * near_e, 1.0f));
					sp_rng.push_back(-rng);
				}
			}
		}

		const int64_t sn = (int64_t)sp_pos.size();
		lamp_splat_pos_.resize(sn);
		lamp_splat_col_.resize(sn);
		lamp_splat_rng_.resize(sn);
		if (sn > 0) {
			std::copy(sp_pos.begin(), sp_pos.end(), lamp_splat_pos_.ptrw());
			std::copy(sp_col.begin(), sp_col.end(), lamp_splat_col_.ptrw());
			std::copy(sp_rng.begin(), sp_rng.end(), lamp_splat_rng_.ptrw());
		}
	}

	return lit;
}

int LightCullNative::pack_lightmap_splats(const PackedVector2Array &p_extra_pos, const PackedColorArray &p_extra_col,
		const PackedFloat32Array &p_extra_energy, const PackedFloat32Array &p_extra_rng,
		const Vector2 &p_origin, double p_step, int p_map_size, double p_lightmap_gain) {
	const double step = std::max(p_step, LIGHT_MIN_DENOM);
	const float fsize = (float)p_map_size;

	const int lamp_n = (int)std::min(lamp_splat_pos_.size(), std::min(lamp_splat_col_.size(), lamp_splat_rng_.size()));
	const int extra_n = (int)std::min(p_extra_pos.size(), std::min(p_extra_col.size(), std::min(p_extra_energy.size(), p_extra_rng.size())));

	std::vector<Vector2> out_cpx;
	std::vector<float> out_rpx;
	std::vector<Color> out_cust;
	out_cpx.reserve((size_t)(lamp_n + extra_n));
	out_rpx.reserve((size_t)(lamp_n + extra_n));
	out_cust.reserve((size_t)(lamp_n + extra_n));

	auto try_keep = [&](const Vector2 &pos, const Color &lin_rgb, float signed_rng) {
		const float cx = (float)((pos.x - p_origin.x) / step);
		const float cy = (float)((pos.y - p_origin.y) / step);
		const float rpx = (float)(std::abs((double)signed_rng) / step);
		if (cx + rpx < 0.0f || cx - rpx > fsize || cy + rpx < 0.0f || cy - rpx > fsize) {
			return;
		}
		out_cpx.push_back(Vector2(cx, cy));
		out_rpx.push_back(rpx);
		out_cust.push_back(Color(lin_rgb.r, lin_rgb.g, lin_rgb.b, signed_rng));
	};

	const Vector2 *lp = lamp_splat_pos_.ptr();
	const Color *lc = lamp_splat_col_.ptr();
	const float *lr = lamp_splat_rng_.ptr();
	for (int i = 0; i < lamp_n; i++) {
		try_keep(lp[i], lc[i], lr[i]);
	}

	const Vector2 *ep = p_extra_pos.ptr();
	const Color *ec = p_extra_col.ptr();
	const float *ee = p_extra_energy.ptr();
	const float *er = p_extra_rng.ptr();
	for (int i = 0; i < extra_n; i++) {
		const float e = ee[i] * (float)p_lightmap_gain;
		if (e <= 0.005f) {
			continue;
		}
		const Color gc = ec[i].srgb_to_linear();
		try_keep(ep[i], Color(gc.r * e, gc.g * e, gc.b * e, 1.0f), er[i]);
	}

	const int64_t kept_n = (int64_t)out_cpx.size();
	kept_cpx_.resize(kept_n);
	kept_rpx_.resize(kept_n);
	kept_custom_.resize(kept_n);
	if (kept_n > 0) {
		std::copy(out_cpx.begin(), out_cpx.end(), kept_cpx_.ptrw());
		std::copy(out_rpx.begin(), out_rpx.end(), kept_rpx_.ptrw());
		std::copy(out_cust.begin(), out_cust.end(), kept_custom_.ptrw());
	}
	return (int)kept_n;
}

int LightCullNative::add_machine_lamps(const PackedInt64Array &p_units, const PackedVector3Array &p_spots,
		const PackedInt32Array &p_rows, const PackedInt32Array &p_table, int p_codes, const Dictionary &p_states) {
	const int64_t n = std::min(p_units.size(), std::min(p_spots.size(), p_rows.size()));
	const int64_t *units = p_units.ptr();
	const Vector3 *spots = p_spots.ptr();
	const int32_t *rows = p_rows.ptr();
	const int32_t *table = p_table.ptr();
	for (int64_t i = 0; i < n && p_codes > 0; i++) {
		const int64_t v = p_states.get(units[i], -1);
		const int code = (int)(v & 255);
		if (v < 0 || code == 255) {
			continue; // never heard of, or without a status
		}
		const int64_t at = (int64_t)rows[i] + std::min(code, p_codes - 1);
		if (at < 0 || at >= p_table.size() || table[at] < 0) {
			continue;
		}
		machine_pos_.push_back(spots[i]);
		machine_color_.push_back(table[at]);
	}
	return (int)machine_pos_.size();
}

int LightCullNative::cull_and_pack_signals(const PackedVector3Array &p_pos, const PackedInt32Array &p_state,
		const PackedColorArray &p_state_colors_lin, const PackedColorArray &p_state_colors_srgb,
		const PackedFloat64Array &p_params, const PackedFloat32Array &p_frustum) {
	std::vector<Vector3> all_pos;
	std::vector<int32_t> all_state;
	all_pos.swap(machine_pos_);
	all_state.swap(machine_color_);
	if (p_params.size() < 17) {
		bulb_aabb_ = AABB();
		spots_.resize(0);
		tints_.resize(0);
		real_weights_.resize(0);
		light_visible_.resize(0);
		return 0;
	}
	const double *P = p_params.ptr();
	const float fx = (float)P[0];
	const float fy = (float)P[1];
	const double detail_distance = P[2];
	const double near2 = P[3];
	const float margin = (float)P[4];
	const float glow_share = (float)P[5];
	const float light_share = (float)P[6];
	const double night = P[7];
	const float light_energy = (float)P[8];
	const double fade_frac = P[9];
	const int max_glows = std::max(0, (int)P[10]);
	const int max_lights = std::max(0, (int)P[11]);
	const int mm_cap = std::max(0, (int)P[12]);
	const bool full_detail = P[13] > 0.5;
	const bool legacy_lights = P[14] > 0.5;
	const bool tight_cull = P[15] > 0.5;
	const bool omni_lights_enabled = P[16] > 0.5;

	int n = (int)std::min(p_pos.size(), p_state.size());
	if (p_params.size() >= 18) {
		n = std::min(n, std::max(0, (int)P[17]));
	}
	const Vector3 *pos_ptr = p_pos.ptr();
	const int32_t *st_ptr = p_state.ptr();
	if (!all_pos.empty()) {
		all_pos.insert(all_pos.begin(), pos_ptr, pos_ptr + n);
		all_state.insert(all_state.begin(), st_ptr, st_ptr + n);
		n = (int)all_pos.size();
		pos_ptr = all_pos.data();
		st_ptr = all_state.data();
	}
	const int col_lin_n = (int)p_state_colors_lin.size();
	const int col_srgb_n = (int)p_state_colors_srgb.size();
	if (n <= 0 || max_glows <= 0 || col_lin_n <= 0) {
		bulb_aabb_ = AABB();
		spots_.resize(0);
		tints_.resize(0);
		real_weights_.resize(0);
		light_visible_.resize(0);
		return 0;
	}

	const int planes = (int)(p_frustum.size() / 4);
	const bool use_planes = !legacy_lights && !full_detail && planes > 0;
	const float *fptr = use_planes ? p_frustum.ptr() : nullptr;
	const double det2 = std::isinf(detail_distance) ? std::numeric_limits<double>::infinity() : (detail_distance * detail_distance);

	std::vector<CandItem> near_items;
	std::vector<CandItem> far_items;
	near_items.reserve((size_t)n);

	for (int i = 0; i < n; i++) {
		const Vector3 &wpos = pos_ptr[i];
		const float dx = wpos.x - fx;
		const float dz = wpos.z - fy;
		const float d2 = dx * dx + dz * dz;
		if ((double)d2 <= det2) {
			int32_t b = 0;
			if (use_planes && (double)d2 > near2) {
				if (!pt_in_frustum(fptr, planes, wpos.x, wpos.y, wpos.z, margin)) {
					b = 1;
				}
			}
			near_items.push_back({i, d2, b});
		} else {
			far_items.push_back({i, d2, 2});
		}
	}

	auto cmp = [](const CandItem &a, const CandItem &b) {
		if (a.bucket != b.bucket) {
			return a.bucket < b.bucket;
		}
		return a.d2 < b.d2;
	};
	std::stable_sort(near_items.begin(), near_items.end(), cmp);

	if (!far_items.empty() && (int)(near_items.size() + far_items.size()) > max_glows) {
		if (use_planes) {
			for (CandItem &fe : far_items) {
				const Vector3 &wp = pos_ptr[fe.idx];
				if (!pt_in_frustum(fptr, planes, wp.x, wp.y, wp.z, margin)) {
					fe.bucket = 3;
				}
			}
		}
		std::stable_sort(far_items.begin(), far_items.end(), cmp);
	}

	const int total = (int)(near_items.size() + far_items.size());
	const int lit = std::min(total, max_glows);
	const int near_n = (int)near_items.size();

	spots_.resize(lit);
	tints_.resize(lit);
	real_weights_.resize(lit);

	const int64_t need_floats = (int64_t)std::max(mm_cap, lit) * 16;
	if (bulb_buf_.size() != need_floats) {
		bulb_buf_.resize(need_floats);
	}

	float *buf_w = bulb_buf_.ptrw();
	Vector3 *spots_w = spots_.ptrw();
	Color *tints_w = tints_.ptrw();
	float *rw_w = real_weights_.ptrw();
	const Color *clin = p_state_colors_lin.ptr();

	float min_x = std::numeric_limits<float>::infinity();
	float min_y = std::numeric_limits<float>::infinity();
	float min_z = std::numeric_limits<float>::infinity();
	float max_x = -std::numeric_limits<float>::infinity();
	float max_y = -std::numeric_limits<float>::infinity();
	float max_z = -std::numeric_limits<float>::infinity();

	std::vector<CandItem> ordered((size_t)lit);
	for (int i = 0; i < lit; i++) {
		const CandItem &it = (i < near_n) ? near_items[(size_t)i] : far_items[(size_t)(i - near_n)];
		ordered[(size_t)i] = it;
		const Vector3 &wpos = pos_ptr[it.idx];
		const int st = std::clamp(st_ptr[it.idx], 0, col_lin_n - 1);
		const Color &lin = clin[st];
		// (The colour's alpha isn't a colour: how the light blinks, for signal_glow.gdshader.)
		const Color tint(lin.r * glow_share, lin.g * glow_share, lin.b * glow_share, lin.a);
		spots_w[i] = wpos;
		tints_w[i] = tint;
		rw_w[i] = 0.0f;

		float *o = buf_w + (int64_t)i * 16;
		o[0] = 1.0f; o[1] = 0.0f; o[2] = 0.0f; o[3] = wpos.x;
		o[4] = 0.0f; o[5] = 1.0f; o[6] = 0.0f; o[7] = wpos.y;
		o[8] = 0.0f; o[9] = 0.0f; o[10] = 1.0f; o[11] = wpos.z;
		o[12] = tint.r; o[13] = tint.g; o[14] = tint.b; o[15] = tint.a;

		min_x = std::min(min_x, wpos.x);
		min_y = std::min(min_y, wpos.y);
		min_z = std::min(min_z, wpos.z);
		max_x = std::max(max_x, wpos.x);
		max_y = std::max(max_y, wpos.y);
		max_z = std::max(max_z, wpos.z);
	}
	if (lit > 0 && min_x <= max_x) {
		bulb_aabb_ = AABB(Vector3(min_x - 2.0f, min_y - 2.0f, min_z - 2.0f),
				Vector3((max_x - min_x) + 4.0f, (max_y - min_y) + 4.0f, (max_z - min_z) + 4.0f));
	} else {
		bulb_aabb_ = AABB();
	}

	light_visible_.resize(max_lights);
	light_pos_.resize(max_lights);
	light_col_.resize(max_lights);
	light_energy_.resize(max_lights);
	if (max_lights > 0) {
		std::fill(light_visible_.ptrw(), light_visible_.ptrw() + max_lights, 0);
	}

	if (omni_lights_enabled && max_lights > 0 && col_srgb_n > 0) {
		// The nearest lights that may be real ones, and one more to tell whether there are too many. A glow only (its
		// srgb alpha 0: a train stop's, a machine's) takes no real light's place.
		const Color *csrgb = p_state_colors_srgb.ptr();
		std::vector<int> real;
		for (int i = 0; i < lit && (int)real.size() <= max_lights; i++) {
			if (csrgb[std::clamp(st_ptr[ordered[(size_t)i].idx], 0, col_srgb_n - 1)].a >= 0.5f) {
				real.push_back(i);
			}
		}
		const int slots = std::min((int)real.size(), max_lights);
		double in_view_cut = detail_distance;
		if (!legacy_lights && !full_detail && (int)real.size() > max_lights) {
			const CandItem &last = ordered[(size_t)real[(size_t)max_lights - 1]];
			if (last.bucket == 0 && ordered[(size_t)real[(size_t)max_lights]].bucket == 0) {
				in_view_cut = std::min(detail_distance, std::max(std::sqrt((double)last.d2), 16.0));
			}
		}
		const int max_bucket = tight_cull ? 0 : 1;
		uint8_t *lv_w = light_visible_.ptrw();
		Vector3 *lp_w = light_pos_.ptrw();
		Color *lc_w = light_col_.ptrw();
		float *le_w = light_energy_.ptrw();

		for (int slot = 0; slot < slots && night > 0.01; slot++) {
			const int i = real[(size_t)slot];
			const CandItem &it = ordered[(size_t)i];
			const int st = std::clamp(st_ptr[it.idx], 0, col_srgb_n - 1);
			if (!(full_detail || it.bucket <= max_bucket)) {
				continue;
			}
			float rw = 1.0f;
			if (!full_detail && !legacy_lights) {
				const double dist = std::sqrt((double)it.d2);
				const double cut = (it.bucket == 0) ? in_view_cut : detail_distance;
				rw = (float)smooth_fade_calc(cut * (1.0 - fade_frac), cut, dist);
			}
			if (rw <= 0.01f) {
				rw_w[i] = 0.0f;
				continue;
			}
			rw_w[i] = rw;
			lv_w[slot] = 1;
			lp_w[slot] = pos_ptr[it.idx] + Vector3(0.0f, 0.18f, 0.0f);
			lc_w[slot] = csrgb[st];
			le_w[slot] = light_energy * light_share * rw;
		}
	}

	return lit;
}

int LightCullNative::step_working_glow(const PackedByteArray &p_on, const PackedByteArray &p_hidden,
		const PackedInt32Array &p_dirs, const PackedVector2Array &p_pos,
		const PackedVector3Array &p_offsets, const PackedInt32Array &p_sheet_idx,
		const PackedFloat32Array &p_card_w, const PackedColorArray &p_col,
		const PackedFloat32Array &p_base_energy, const PackedFloat32Array &p_flicker,
		const PackedFloat32Array &p_seeds, const PackedFloat32Array &p_levels,
		const PackedFloat32Array &p_ground_h, const PackedFloat32Array &p_sheet_aspect,
		const PackedInt32Array &p_sheet_frames, const PackedFloat32Array &p_sheet_fps,
		const PackedInt32Array &p_sheet_mm_caps, const PackedFloat64Array &p_params,
		const PackedFloat32Array &p_frustum) {
	if (p_params.size() < 16) {
		wg_alive_indices_.resize(0);
		wg_alive_levels_.resize(0);
		wg_far_pos_.resize(0);
		wg_far_col_.resize(0);
		wg_far_energy_.resize(0);
		light_visible_.resize(0);
		return 0;
	}

	const double *P = p_params.ptr();
	const double delta = P[0];
	const double clock = P[1];
	const float fx = (float)P[2];
	const float fy = (float)P[3];
	const double eff_r = P[4];
	const double keep_r2 = P[5];
	const double fade_in = std::max(P[6], LIGHT_MIN_DENOM);
	const double fade_out = std::max(P[7], LIGHT_MIN_DENOM);
	const double lab_loop = std::max(P[8], LIGHT_MIN_DENOM);
	const double fade_frac = P[9];
	// P[10] far_splat_range kept by caller
	const int max_lights = std::max(0, (int)P[11]);
	const bool full_detail = P[12] > 0.5;
	const bool legacy_lights = P[13] > 0.5;
	const bool tight_cull = P[14] > 0.5;
	const bool use_frustum = P[15] > 0.5;

	int64_t n = p_on.size();
	n = std::min(n, p_hidden.size());
	n = std::min(n, p_dirs.size());
	n = std::min(n, p_pos.size());
	n = std::min(n, p_offsets.size());
	n = std::min(n, p_sheet_idx.size());
	n = std::min(n, p_card_w.size());
	n = std::min(n, p_col.size());
	n = std::min(n, p_base_energy.size());
	n = std::min(n, p_flicker.size());
	n = std::min(n, p_seeds.size());
	n = std::min(n, p_levels.size());
	n = std::min(n, p_ground_h.size());

	int64_t num_sheets = p_sheet_aspect.size();
	num_sheets = std::min(num_sheets, p_sheet_frames.size());
	num_sheets = std::min(num_sheets, p_sheet_fps.size());
	num_sheets = std::min(num_sheets, p_sheet_mm_caps.size());

	if ((int64_t)wg_sheet_bufs_.size() != num_sheets) {
		wg_sheet_bufs_.resize((size_t)num_sheets);
	}
	wg_sheet_counts_.resize(num_sheets);
	wg_sheet_caps_.resize(num_sheets);

	std::vector<std::vector<float>> tmp_sheets((size_t)num_sheets);

	std::vector<int32_t> alive_idx;
	std::vector<float> alive_lvl;
	alive_idx.reserve((size_t)n);
	alive_lvl.reserve((size_t)n);

	struct WgLit {
		float d2;
		Vector3 pos;
		Color col;
		float energy;
		uint8_t vis;
	};
	std::vector<WgLit> lit;
	lit.reserve((size_t)n);

	const uint8_t *on_ptr = p_on.ptr();
	const uint8_t *hid_ptr = p_hidden.ptr();
	const int32_t *dir_ptr = p_dirs.ptr();
	const Vector2 *pos_ptr = p_pos.ptr();
	const Vector3 *off_ptr = p_offsets.ptr();
	const int32_t *sidx_ptr = p_sheet_idx.ptr();
	const float *cw_ptr = p_card_w.ptr();
	const Color *col_ptr = p_col.ptr();
	const float *en_ptr = p_base_energy.ptr();
	const float *fl_ptr = p_flicker.ptr();
	const float *sd_ptr = p_seeds.ptr();
	const float *lvl_ptr = p_levels.ptr();
	const float *gh_ptr = p_ground_h.ptr();

	const float *asp_ptr = p_sheet_aspect.ptr();
	const int32_t *frm_ptr = p_sheet_frames.ptr();
	const float *fps_ptr = p_sheet_fps.ptr();
	const int32_t *cap_ptr = p_sheet_mm_caps.ptr();

	const int planes = (int)(p_frustum.size() / 4);
	const bool do_frustum = use_frustum && !legacy_lights && !full_detail && planes > 0;
	const float *fptr = do_frustum ? p_frustum.ptr() : nullptr;

	for (int64_t i = 0; i < n; i++) {
		const bool is_on = on_ptr[i] != 0;
		const double step_amt = delta / (is_on ? fade_in : fade_out);
		const float level = (float)move_toward_d((double)lvl_ptr[i], is_on ? 1.0 : 0.0, step_amt);
		if (level <= 0.0f && !is_on) {
			continue;
		}
		alive_idx.push_back((int32_t)i);
		alive_lvl.push_back(level);

		if (hid_ptr[i] != 0) {
			continue;
		}

		// Basis(UP, -dir * TAU/16) * offset = rotate around Y by yaw
		const double yaw = -(double)dir_ptr[i] * DIRECTION_STEP_RAD;
		const double cy = std::cos(yaw);
		const double sy = std::sin(yaw);
		const Vector3 &off = off_ptr[i];
		const double rx = cy * (double)off.x + sy * (double)off.z;
		const double ry = (double)off.y;
		const double rz = -sy * (double)off.x + cy * (double)off.z;
		const float atx = pos_ptr[i].x + (float)rx;
		const float aty = (float)ry;
		const float atz = pos_ptr[i].y + (float)rz;

		const double seed = (double)sd_ptr[i];
		// Below 0: a steady light (the centrifuge's); 0 without a card pulses as a lab does.
		const double flicker = 1.0 - std::max((double)fl_ptr[i], 0.0) * (0.5 + 0.5 * std::sin(clock * 13.0 + seed * 40.0) * std::sin(clock * 7.3 + seed * 17.0));

		const int sidx = sidx_ptr[i];
		if (sidx >= 0 && sidx < (int)num_sheets) {
			const float w = cw_ptr[i];
			const float h = w * asp_ptr[sidx];
			const double frames_d = std::max((double)frm_ptr[sidx], 1.0);
			const float frame = (float)Math::fposmod(clock * (double)fps_ptr[sidx] + seed * 97.0, frames_d);
			const float cx = atx;
			const float cy_c = aty + h * 0.3f;
			const float cz = atz;
			const float a = level * (float)flicker;

			std::vector<float> &sb = tmp_sheets[(size_t)sidx];
			const size_t base = sb.size();
			sb.resize(base + 20);
			sb[base + 0] = w;   sb[base + 1] = 0.0f; sb[base + 2] = 0.0f; sb[base + 3] = cx;
			sb[base + 4] = 0.0f; sb[base + 5] = h;   sb[base + 6] = 0.0f; sb[base + 7] = cy_c;
			sb[base + 8] = 0.0f; sb[base + 9] = 0.0f; sb[base + 10] = 1.0f; sb[base + 11] = cz;
			sb[base + 12] = 1.0f; sb[base + 13] = 1.0f; sb[base + 14] = 1.0f; sb[base + 15] = a;
			sb[base + 16] = frame; sb[base + 17] = 0.0f; sb[base + 18] = 0.0f; sb[base + 19] = 0.0f;
		}

		double energy = (double)en_ptr[i] * (double)level;
		if (sidx < 0 && fl_ptr[i] >= 0.0f) {
			energy *= 0.6 + 0.4 * std::sin((clock / lab_loop + seed) * TAU_VAL);
		} else {
			energy *= flicker;
		}

		const Vector3 lp(atx, aty + gh_ptr[i], atz);
		const float dx = atx - fx;
		const float dz = atz - fy;
		const float d2 = dx * dx + dz * dz;
		uint8_t vis = 1;
		if (do_frustum && (double)d2 > keep_r2) {
			vis = pt_in_frustum(fptr, planes, lp.x, lp.y, lp.z, 6.0f) ? 1 : 0;
		}
		lit.push_back({d2, lp, col_ptr[i], (float)energy, vis});
	}

	const int64_t alive_n = (int64_t)alive_idx.size();
	wg_alive_indices_.resize(alive_n);
	wg_alive_levels_.resize(alive_n);
	if (alive_n > 0) {
		std::copy(alive_idx.begin(), alive_idx.end(), wg_alive_indices_.ptrw());
		std::copy(alive_lvl.begin(), alive_lvl.end(), wg_alive_levels_.ptrw());
	}

	int32_t *sc_w = wg_sheet_counts_.ptrw();
	int32_t *scap_w = wg_sheet_caps_.ptrw();
	for (int64_t s = 0; s < num_sheets; s++) {
		const std::vector<float> &src = tmp_sheets[(size_t)s];
		const int cnt = (int)(src.size() / 20);
		sc_w[s] = cnt;
		int cap = std::max(0, cap_ptr[s]);
		if (cap < cnt) {
			cap = std::max(cnt * 2, 16);
		}
		scap_w[s] = cap;
		if (cnt > 0) {
			const int64_t need = (int64_t)cap * 20;
			if (wg_sheet_bufs_[(size_t)s].size() != need) {
				wg_sheet_bufs_[(size_t)s].resize(need);
			}
			std::copy(src.begin(), src.end(), wg_sheet_bufs_[(size_t)s].ptrw());
		}
	}

	std::stable_sort(lit.begin(), lit.end(), [](const WgLit &x, const WgLit &y) {
		if (x.vis != y.vis) {
			return x.vis > y.vis;
		}
		return x.d2 < y.d2;
	});

	const int lit_n = (int)lit.size();
	double cut_d = eff_r;
	if (!legacy_lights && !full_detail && lit_n > max_lights && max_lights > 0) {
		if (lit[(size_t)(max_lights - 1)].vis != 0 && lit[(size_t)max_lights].vis != 0) {
			cut_d = std::min(eff_r, std::max(std::sqrt((double)lit[(size_t)(max_lights - 1)].d2), 16.0));
		}
	}

	light_visible_.resize(max_lights);
	light_pos_.resize(max_lights);
	light_col_.resize(max_lights);
	light_energy_.resize(max_lights);
	if (max_lights > 0) {
		std::fill(light_visible_.ptrw(), light_visible_.ptrw() + max_lights, 0);
	}
	uint8_t *lv_w = light_visible_.ptrw();
	Vector3 *lp_w = light_pos_.ptrw();
	Color *lc_w = light_col_.ptrw();
	float *le_w = light_energy_.ptrw();

	std::vector<Vector2> far_p;
	std::vector<Color> far_c;
	std::vector<float> far_e;
	far_p.reserve((size_t)lit_n);
	far_c.reserve((size_t)lit_n);
	far_e.reserve((size_t)lit_n);

	for (int i = 0; i < lit_n; i++) {
		const WgLit &it = lit[(size_t)i];
		float rw = 0.0f;
		if (i < max_lights && (!tight_cull || full_detail || legacy_lights || it.vis != 0)) {
			if (full_detail || legacy_lights) {
				rw = 1.0f;
			} else {
				const double d = std::sqrt((double)it.d2);
				rw = (float)smooth_fade_calc(cut_d * (1.0 - fade_frac), cut_d, d);
			}
			if (rw > 0.01f) {
				lv_w[i] = 1;
				lp_w[i] = it.pos + Vector3(0.0f, 0.3f, 0.25f);
				lc_w[i] = it.col;
				le_w[i] = it.energy * rw;
			} else {
				rw = 0.0f;
			}
		}
		const float fw = 1.0f - rw;
		if (fw > 0.02f && !legacy_lights && !full_detail) {
			far_p.push_back(Vector2(it.pos.x, it.pos.z));
			far_c.push_back(it.col);
			far_e.push_back(it.energy * fw);
		}
	}

	const int64_t far_n = (int64_t)far_p.size();
	wg_far_pos_.resize(far_n);
	wg_far_col_.resize(far_n);
	wg_far_energy_.resize(far_n);
	if (far_n > 0) {
		std::copy(far_p.begin(), far_p.end(), wg_far_pos_.ptrw());
		std::copy(far_c.begin(), far_c.end(), wg_far_col_.ptrw());
		std::copy(far_e.begin(), far_e.end(), wg_far_energy_.ptrw());
	}

	return lit_n;
}

Vector2 LightCullNative::shadow_ground_depths(const PackedVector3Array &p_origins, const PackedVector3Array &p_rays,
		const Vector3 &p_cam_pos, const Vector3 &p_forward, double p_cam_near,
		double p_ground_y, double p_below) const {
	const int n = (int)std::min(p_origins.size(), p_rays.size());
	double nearest = std::numeric_limits<double>::infinity();
	double furthest = 0.0;
	const double low = p_ground_y - p_below;
	const Vector3 *org = p_origins.ptr();
	const Vector3 *ray = p_rays.ptr();
	const double near_clamp = std::max(p_cam_near, 0.0);

	for (int i = 0; i < n; i++) {
		const Vector3 &o = org[i];
		const Vector3 &r = ray[i];
		if ((double)o.y <= p_ground_y || (double)r.y > -0.02) {
			furthest = std::numeric_limits<double>::infinity();
			nearest = std::min(nearest, near_clamp);
			continue;
		}
		const double inv_ry = 1.0 / (double)r.y;
		const Vector3 hit = o + r * (float)((p_ground_y - (double)o.y) * inv_ry);
		nearest = std::min(nearest, (double)(hit - p_cam_pos).dot(p_forward));
		const Vector3 far_hit = o + r * (float)((low - (double)o.y) * inv_ry);
		furthest = std::max(furthest, (double)(far_hit - p_cam_pos).dot(p_forward));
	}
	return Vector2((float)nearest, (float)furthest);
}

double LightCullNative::shadow_texels_per_tile(const Vector3 &p_cam_pos, const Basis &p_cam_basis, bool p_is_ortho,
		double p_fov, double p_cam_size, double p_near, double p_far, double p_aspect,
		double p_shadow_dist, int p_shadow_mode, double p_split1, double p_split3,
		int p_atlas_size, bool p_last) const {
	const double d = p_shadow_dist;
	const bool one = (p_shadow_mode == 0); // DirectionalLight3D::SHADOW_ORTHOGONAL == 0
	const bool two = (p_shadow_mode == 1); // SHADOW_PARALLEL_2_SPLITS == 1
	double start = p_near;
	double end = one ? d : d * p_split1;
	if (p_last && !one) {
		start = d * (two ? p_split1 : p_split3);
		end = d;
	}
	if (p_is_ortho) {
		const double span = p_far - p_near;
		end = one ? p_far : (p_near + span * p_split1);
		if (p_last && !one) {
			start = p_near + span * (two ? p_split1 : p_split3);
			end = p_far;
		}
	}
	const double t = std::tan(Math::deg_to_rad(p_fov * 0.5));
	Vector3 pts[8];
	int k = 0;
	const double zs[2] = {start, end};
	for (int zi = 0; zi < 2; zi++) {
		const double z = zs[zi];
		const double h = p_is_ortho ? (p_cam_size * 0.5) : (z * t);
		for (int sxi = -1; sxi <= 1; sxi += 2) {
			for (int syi = -1; syi <= 1; syi += 2) {
				pts[k++] = p_cam_pos + p_cam_basis.xform(Vector3((float)(sxi * h * p_aspect), (float)(syi * h), (float)(-z)));
			}
		}
	}
	Vector3 centre;
	for (int i = 0; i < 8; i++) {
		centre += pts[i] * 0.125f;
	}
	double r = 0.0;
	for (int i = 0; i < 8; i++) {
		r = std::max(r, (double)centre.distance_to(pts[i]));
	}
	return (double)p_atlas_size * (one ? 1.0 : 0.5) / (2.0 * std::max(r, 0.001));
}

double LightCullNative::shadow_distance_for(double p_furthest, double p_cap, double p_current, double p_fade,
		bool p_old_fit) const {
	const double fade = std::max(p_fade, LIGHT_MIN_DENOM);
	const double need = std::min(p_furthest / fade, p_cap);
	double step = p_old_fit ? 32.0 : 12.0;
	while (step < need && step < p_cap) {
		step *= 1.15;
	}
	step = std::min(Math::snapped(step, 0.1), p_cap);
	if (p_current > 0.0 && step < p_current && need > (p_current / 1.15) * 0.9 && p_current <= p_cap) {
		return p_current;
	}
	return step;
}

bool LightCullNative::shadow_reaches_far(const Vector2 &p_depths, double p_distance, bool p_now) const {
	if (!std::isfinite((double)p_depths.y) && p_depths.y > 0.0f) {
		return true;
	}
	return p_distance > (double)p_depths.x * (p_now ? 3.5 : 4.0);
}

Vector3 LightCullNative::shadow_split_fractions(const Vector2 &p_depths, double p_distance, int p_splits, double p_at) const {
	if ((!std::isfinite((double)p_depths.y) && p_depths.y > 0.0f) || p_distance <= 0.0) {
		return Vector3(0.1f, 0.2f, 0.5f);
	}
	const double start = clampd((double)p_depths.x / p_distance, 0.0, 0.9);
	const double end = clampd((double)p_depths.y / p_distance, start + 0.05, 1.0);
	if (p_splits == 2) {
		return Vector3((float)lerpd(start, end, p_at), 0.2f, 0.5f);
	}
	return Vector3((float)lerpd(start, end, 0.25), (float)lerpd(start, end, 0.5), (float)lerpd(start, end, 0.75));
}

Vector3 LightCullNative::shadow_ortho_split_ends(const Vector2 &p_depths, double p_reach, double p_near, int p_splits) const {
	if (p_splits <= 2) {
		return Vector3((float)p_reach, (float)p_reach, (float)p_reach);
	}
	double start = p_near;
	if (std::isfinite((double)p_depths.x) && p_reach > 0.0) {
		start = clampd(std::floor((double)p_depths.x / p_reach * 8.0) / 8.0 * p_reach, p_near, p_reach);
	}
	return Vector3((float)lerpd(start, p_reach, 1.0 / 3.0), (float)lerpd(start, p_reach, 2.0 / 3.0), (float)p_reach);
}

Vector3 LightCullNative::shadow_ortho_fractions(const Vector3 &p_ends, double p_near, double p_far) const {
	const double span = std::max(p_far - p_near, 0.001);
	const double a = clampd(((double)p_ends.x - p_near) / span, 0.0, 1.0);
	const double b = clampd(((double)p_ends.y - p_near) / span, a, 1.0);
	const double c = clampd(((double)p_ends.z - p_near) / span, b, 1.0);
	return Vector3((float)a, (float)b, (float)c);
}

double LightCullNative::shadow_blur_for(double p_edge_tiles, double p_texels_a_tile, int p_filter) const {
	double radius = 2.0;
	switch (p_filter) {
		case 0: radius = 1.0; break; // SHADOW_QUALITY_HARD
		case 1: radius = 1.5; break; // SHADOW_QUALITY_SOFT_VERY_LOW
		case 2: radius = 2.0; break; // SHADOW_QUALITY_SOFT_LOW
		case 3: radius = 2.0; break; // SHADOW_QUALITY_SOFT_MEDIUM
		case 4: radius = 3.0; break; // SHADOW_QUALITY_SOFT_HIGH
		case 5: radius = 4.0; break; // SHADOW_QUALITY_SOFT_ULTRA
		default: radius = 2.0; break;
	}
	return clampd(p_edge_tiles * p_texels_a_tile, 1.0, radius) / radius;
}

PackedFloat32Array LightCullNative::get_wg_sheet_buf(int p_sheet) const {
	if (p_sheet < 0 || p_sheet >= (int)wg_sheet_bufs_.size()) {
		return PackedFloat32Array();
	}
	return wg_sheet_bufs_[(size_t)p_sheet];
}

int LightCullNative::get_wg_sheet_count(int p_sheet) const {
	if (p_sheet < 0 || p_sheet >= (int)wg_sheet_counts_.size()) {
		return 0;
	}
	return wg_sheet_counts_[p_sheet];
}

int LightCullNative::get_wg_sheet_cap(int p_sheet) const {
	if (p_sheet < 0 || p_sheet >= (int)wg_sheet_caps_.size()) {
		return 0;
	}
	return wg_sheet_caps_[p_sheet];
}

void LightCullNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("build_frustum", "planes", "ahead"), &LightCullNative::build_frustum);
	ClassDB::bind_method(D_METHOD("point_in_frustum", "frustum", "pt", "margin"), &LightCullNative::point_in_frustum);
	ClassDB::bind_method(D_METHOD("smooth_fade", "lo", "hi", "d"), &LightCullNative::smooth_fade);
	ClassDB::bind_method(D_METHOD("glow_tint", "c", "glow_color"), &LightCullNative::glow_tint);

	ClassDB::bind_method(D_METHOD("look_lut_ratio", "day", "table", "film"), &LightCullNative::look_lut_ratio, DEFVAL(PackedFloat64Array()));
	ClassDB::bind_method(D_METHOD("look_lut_gain", "ratio"), &LightCullNative::look_lut_gain);
	ClassDB::bind_method(D_METHOD("look_lut_build", "day", "a", "b", "t", "gain", "saturation", "contrast", "size", "film"), &LightCullNative::look_lut_build, DEFVAL(PackedFloat64Array()));
	ClassDB::bind_method(D_METHOD("pack_lamp_ground", "pos", "colors", "flags", "intensity", "dim_intensity", "radius",
			"extra_pos", "extra_col", "extra_energy", "extra_rng", "left", "noon", "origin", "step", "map_size"), &LightCullNative::pack_lamp_ground);

	ClassDB::bind_method(D_METHOD("cull_lamps", "pos", "focus", "detail_dist", "near2", "margin",
			"light_height", "max_bulbs", "use_frustum", "frustum"), &LightCullNative::cull_lamps);
	ClassDB::bind_method(D_METHOD("pack_lamps", "pos", "colors", "flags", "heights", "params"), &LightCullNative::pack_lamps);
	ClassDB::bind_method(D_METHOD("pack_lightmap_splats", "extra_pos", "extra_col", "extra_energy", "extra_rng",
			"origin", "step", "map_size", "lightmap_gain"), &LightCullNative::pack_lightmap_splats);

	ClassDB::bind_method(D_METHOD("add_machine_lamps", "units", "spots", "rows", "table", "codes", "states"),
			&LightCullNative::add_machine_lamps);
	ClassDB::bind_method(D_METHOD("cull_and_pack_signals", "pos", "state", "state_colors_lin", "state_colors_srgb",
			"params", "frustum"), &LightCullNative::cull_and_pack_signals);

	ClassDB::bind_method(D_METHOD("step_working_glow", "on", "hidden", "dirs", "pos", "offsets", "sheet_idx",
			"card_w", "col", "base_energy", "flicker", "seeds", "levels", "ground_h",
			"sheet_aspect", "sheet_frames", "sheet_fps", "sheet_mm_caps", "params", "frustum"),
			&LightCullNative::step_working_glow);

	ClassDB::bind_method(D_METHOD("shadow_ground_depths", "origins", "rays", "cam_pos", "forward", "cam_near",
			"ground_y", "below"), &LightCullNative::shadow_ground_depths);
	ClassDB::bind_method(D_METHOD("shadow_texels_per_tile", "cam_pos", "cam_basis", "is_ortho", "fov", "cam_size",
			"near", "far", "aspect", "shadow_dist", "shadow_mode", "split1", "split3", "atlas_size", "last"),
			&LightCullNative::shadow_texels_per_tile);
	ClassDB::bind_method(D_METHOD("shadow_distance_for", "furthest", "cap", "current", "fade", "old_fit"),
			&LightCullNative::shadow_distance_for);
	ClassDB::bind_method(D_METHOD("shadow_reaches_far", "depths", "distance", "now"),
			&LightCullNative::shadow_reaches_far);
	ClassDB::bind_method(D_METHOD("shadow_split_fractions", "depths", "distance", "splits", "at"),
			&LightCullNative::shadow_split_fractions);
	ClassDB::bind_method(D_METHOD("shadow_ortho_split_ends", "depths", "reach", "near", "splits"),
			&LightCullNative::shadow_ortho_split_ends);
	ClassDB::bind_method(D_METHOD("shadow_ortho_fractions", "ends", "near", "far"),
			&LightCullNative::shadow_ortho_fractions);
	ClassDB::bind_method(D_METHOD("shadow_blur_for", "edge_tiles", "texels_a_tile", "filter"),
			&LightCullNative::shadow_blur_for);

	ClassDB::bind_method(D_METHOD("get_order"), &LightCullNative::get_order);
	ClassDB::bind_method(D_METHOD("get_d2"), &LightCullNative::get_d2);
	ClassDB::bind_method(D_METHOD("get_buckets"), &LightCullNative::get_buckets);
	ClassDB::bind_method(D_METHOD("get_bulb_buf"), &LightCullNative::get_bulb_buf);
	ClassDB::bind_method(D_METHOD("get_bulb_aabb"), &LightCullNative::get_bulb_aabb);
	ClassDB::bind_method(D_METHOD("get_spots"), &LightCullNative::get_spots);
	ClassDB::bind_method(D_METHOD("get_tints"), &LightCullNative::get_tints);
	ClassDB::bind_method(D_METHOD("get_real_weights"), &LightCullNative::get_real_weights);

	ClassDB::bind_method(D_METHOD("get_light_visible"), &LightCullNative::get_light_visible);
	ClassDB::bind_method(D_METHOD("get_light_pos"), &LightCullNative::get_light_pos);
	ClassDB::bind_method(D_METHOD("get_light_col"), &LightCullNative::get_light_col);
	ClassDB::bind_method(D_METHOD("get_light_energy"), &LightCullNative::get_light_energy);
	ClassDB::bind_method(D_METHOD("get_light_range"), &LightCullNative::get_light_range);

	ClassDB::bind_method(D_METHOD("get_kept_cpx"), &LightCullNative::get_kept_cpx);
	ClassDB::bind_method(D_METHOD("get_kept_rpx"), &LightCullNative::get_kept_rpx);
	ClassDB::bind_method(D_METHOD("get_kept_custom"), &LightCullNative::get_kept_custom);

	ClassDB::bind_method(D_METHOD("get_wg_alive_indices"), &LightCullNative::get_wg_alive_indices);
	ClassDB::bind_method(D_METHOD("get_wg_alive_levels"), &LightCullNative::get_wg_alive_levels);
	ClassDB::bind_method(D_METHOD("get_wg_sheet_buf", "sheet"), &LightCullNative::get_wg_sheet_buf);
	ClassDB::bind_method(D_METHOD("get_wg_sheet_count", "sheet"), &LightCullNative::get_wg_sheet_count);
	ClassDB::bind_method(D_METHOD("get_wg_sheet_cap", "sheet"), &LightCullNative::get_wg_sheet_cap);
	ClassDB::bind_method(D_METHOD("get_wg_far_pos"), &LightCullNative::get_wg_far_pos);
	ClassDB::bind_method(D_METHOD("get_wg_far_col"), &LightCullNative::get_wg_far_col);
	ClassDB::bind_method(D_METHOD("get_wg_far_energy"), &LightCullNative::get_wg_far_energy);
}
