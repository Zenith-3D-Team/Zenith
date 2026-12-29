// SPDX-License-Identifier: GPL-3.0-or-later
#include "plume_sort_native.h"

#include <godot_cpp/core/class_db.hpp>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <vector>

using namespace godot;

namespace {
constexpr float kTau = 6.28318530717958647692f;

inline double clampd(double v, double lo, double hi) { return v < lo ? lo : (v > hi ? hi : v); }
inline double maxd(double a, double b) { return a > b ? a : b; }
inline float clampf_val(float v, float lo, float hi) { return v < lo ? lo : (v > hi ? hi : v); }
inline float lerpf_val(float a, float b, float t) { return a + (b - a) * t; }

// A puff of a prototype's smoke source (machine_plumes.gd STYLE_SOURCE): it moves and ends by the prototype's numbers.
inline bool is_source_style(double p_style) { return p_style > 0.39 && p_style < 0.46; }
// Puffs of one source alive at once; past it they are fewer and denser (a power plant's engines at full load: 187 each).
constexpr float kSourceAlive = 48.0f;
// Whatever the budget says, a source keeps this many, or as many as it has; and at this distance (tiles) it is thinned
// twice as hard as one beside the player.
constexpr float kSourceLeast = 5.0f;
constexpr float kSourceNear = 24.0f;

inline int64_t pack_handle(int32_t slot, uint32_t gen) {
	return (static_cast<int64_t>(slot) << 32) | static_cast<int64_t>(gen);
}

inline uint32_t bump_gen(uint32_t g) {
	g += 1u;
	return g == 0u ? 1u : g;
}
} // namespace

inline float PlumeSortNative::randf_unit() {
	uint32_t x = rng_state_;
	x ^= x << 13;
	x ^= x >> 17;
	x ^= x << 5;
	rng_state_ = x;
	return static_cast<float>(x & 0x00FFFFFFu) * (1.0f / 16777216.0f);
}

inline float PlumeSortNative::randf_range(float lo, float hi) {
	return lo + (hi - lo) * randf_unit();
}

int PlumeSortNative::sort(const PackedFloat32Array &p_slots, const PackedInt32Array &p_live, const PackedFloat64Array &p_params, int p_out_slots) {
	const int64_t slot_n = p_slots.size() / STRIDE;
	if (p_params.size() < 14 || p_out_slots <= 0) {
		live_.resize(0);
		sorted_.resize(0);
		return 0;
	}
	const float *S = p_slots.ptr();
	const double *P = p_params.ptr();
	const float cam_x = (float)P[0], cam_y = (float)P[1], cam_z = (float)P[2];
	const float fwd_x = (float)P[3], fwd_y = (float)P[4], fwd_z = (float)P[5];
	const float wxz_x = (float)P[6], wxz_y = (float)P[7];
	const double h_s = P[8], spd_s = P[9], wind_b = P[10], pol_mult = P[11], sim_time = P[12], cfg_wind_bend = P[13];

	// Live list: ascending slot order (the GDScript's loop order), no repeats.
	std::vector<int32_t> ids(p_live.ptr(), p_live.ptr() + p_live.size());
	std::sort(ids.begin(), ids.end());
	ids.erase(std::unique(ids.begin(), ids.end()), ids.end());

	std::vector<int32_t> keep;
	std::vector<int32_t> live_idx;
	std::vector<float> live_depth;
	keep.reserve(ids.size());
	live_idx.reserve(ids.size());
	live_depth.reserve(ids.size());
	double min_d = INFINITY, max_d = -INFINITY;
	for (int32_t i : ids) {
		if (i < 0 || i >= slot_n) {
			continue;
		}
		const float *s = S + (int64_t)i * STRIDE;
		const double life = s[8];
		if (s[15] <= 0.001f || life <= 0.001) {
			continue; // dead; a new write appends the slot again
		}
		const double age_raw = sim_time - (double)s[16];
		const bool is_dust = (double)s[17] >= 0.85;
		const bool is_source = is_source_style((double)s[17]);
		// Longest life any setting gives (height 2.5 over rise speed 0.3), so a puff dropped here is gone for good.
		if (age_raw >= (is_dust || is_source ? life : life * 8.4)) {
			continue;
		}
		keep.push_back(i);
		const double eff_life = is_dust || is_source ? life : ((life * clampd(h_s * pol_mult, 0.40, 2.50)) / spd_s);
		if (age_raw < -0.05 || age_raw >= eff_life) {
			continue;
		}
		// _puff_world_pos
		const double age = maxd(age_raw, 0.0);
		const double vx = s[1], vy = s[5], vz = s[9];
		const double wind_s = s[2];
		const double accel_y = s[6];
		float px, py, pz;
		if (is_dust) {
			const double drag_t = (1.0 - std::exp(-age * 1.8)) / 1.8;
			const double y_off = maxd(0.0, vy * drag_t - 0.14 * age * age);
			const double wind_d = wind_s * 0.35 * age * maxd(cfg_wind_bend, 0.25);
			px = s[3] + (float)(vx * drag_t + (double)wxz_x * wind_d);
			py = s[7] + (float)y_off;
			pz = s[11] + (float)(vz * drag_t + (double)wxz_y * wind_d);
		} else if (is_source) {
			// accel_y holds what a tick leaves of the rise (vertical_speed_slowdown).
			const double k = clampd(accel_y, 0.0, 1.0);
			const double rise = k < 0.99999 ? (1.0 - std::pow(k, age * 60.0)) / (60.0 * (1.0 - k)) : age;
			const double w_d = wind_s * wind_b * age;
			px = s[3] + (float)((double)wxz_x * w_d + vx * age);
			py = s[7] + (float)(vy * spd_s * rise);
			pz = s[11] + (float)((double)wxz_y * w_d + vz * age);
		} else {
			const double eff_pos = (life * clampd(h_s, 0.40, 2.50)) / spd_s;
			const double t = clampd(age / maxd(eff_pos, 0.001), 0.0, 1.0);
			const double y_off = vy * spd_s * age + 0.5 * accel_y * spd_s * age * age;
			const double w_fac = wind_s * wind_b * std::pow(t, 1.45) * (1.8 + y_off * 0.42);
			px = s[3] + (float)((double)wxz_x * w_fac + vx * age);
			py = s[7] + (float)y_off;
			pz = s[11] + (float)((double)wxz_y * w_fac + vz * age);
		}
		const float dx = px - cam_x, dy = py - cam_y, dz = pz - cam_z;
		const float d = dx * fwd_x + dy * fwd_y + dz * fwd_z;
		if ((double)d < -3.0) {
			continue;
		}
		live_idx.push_back(i);
		live_depth.push_back(d);
		if ((double)d < min_d) {
			min_d = d;
		}
		if ((double)d > max_d) {
			max_d = d;
		}
	}

	live_.resize((int64_t)keep.size());
	if (!keep.empty()) {
		std::copy(keep.begin(), keep.end(), live_.ptrw());
	}
	const int live_n = (int)live_idx.size();
	sorted_.resize(live_n);
	if (live_n == 0) {
		return 0;
	}

	constexpr int BUCKETS = 512;
	const double span = maxd(max_d - min_d, 0.001);
	const double inv_span = (double)(BUCKETS - 1) / span;
	std::vector<int32_t> bucket(live_n);
	std::vector<int32_t> offsets(BUCKETS, 0);
	for (int j = 0; j < live_n; j++) {
		// Bucket 0 = farthest (largest depth), BUCKETS - 1 = nearest.
		int b = (int)((max_d - (double)live_depth[j]) * inv_span);
		b = b < 0 ? 0 : (b > BUCKETS - 1 ? BUCKETS - 1 : b);
		bucket[j] = b;
		offsets[b] += 1;
	}
	int acc = 0;
	for (int b = 0; b < BUCKETS; b++) {
		const int c = offsets[b];
		offsets[b] = acc;
		acc += c;
	}
	int32_t *sorted = sorted_.ptrw();
	for (int j = 0; j < live_n; j++) {
		sorted[offsets[bucket[j]]++] = live_idx[j];
	}

	const int64_t need = (int64_t)p_out_slots * STRIDE;
	if (out_.size() != need) {
		out_.resize(need);
	}
	float *O = out_.ptrw();
	const int n = (int)std::min<int64_t>(live_n, p_out_slots);
	for (int k = 0; k < n; k++) {
		const float *s = S + (int64_t)sorted[k] * STRIDE;
		std::copy(s, s + STRIDE, O + (int64_t)k * STRIDE);
	}
	return n;
}

// --- Emitter lifecycle & stepping ---------------------------------------------------------------

PlumeSortNative::PlumeEmitter *PlumeSortNative::resolve_emitter(int64_t p_handle) {
	if (p_handle < 0) {
		return nullptr;
	}
	const int32_t slot = static_cast<int32_t>(p_handle >> 32);
	const uint32_t gen = static_cast<uint32_t>(p_handle & 0xFFFFFFFFLL);
	if (slot < 0 || slot >= static_cast<int32_t>(emitters_.size()) || gen == 0u) {
		return nullptr;
	}
	PlumeEmitter &e = emitters_[static_cast<size_t>(slot)];
	if (e.active_pos < 0 || e.gen != gen) {
		return nullptr;
	}
	return &e;
}

const PlumeSortNative::PlumeEmitter *PlumeSortNative::resolve_emitter_const(int64_t p_handle) const {
	if (p_handle < 0) {
		return nullptr;
	}
	const int32_t slot = static_cast<int32_t>(p_handle >> 32);
	const uint32_t gen = static_cast<uint32_t>(p_handle & 0xFFFFFFFFLL);
	if (slot < 0 || slot >= static_cast<int32_t>(emitters_.size()) || gen == 0u) {
		return nullptr;
	}
	const PlumeEmitter &e = emitters_[static_cast<size_t>(slot)];
	if (e.active_pos < 0 || e.gen != gen) {
		return nullptr;
	}
	return &e;
}

int64_t PlumeSortNative::emitter_upsert(int64_t p_handle, const String &p_key, int p_unit, int p_kind,
		float p_style_kind, float p_spread, float p_r0, float p_r1, float p_life,
		float p_vy, float p_radial_kick, float p_wind_scale, float p_rise_accel,
		float p_swirl_amp, float p_rate, float p_ember, const Color &p_tint,
		bool p_working, float p_idle_target, float p_ramp_up, float p_wind_down,
		const PackedVector3Array &p_vents) {
	PlumeEmitter *existing = resolve_emitter(p_handle);
	int64_t out_handle = p_handle;
	if (existing == nullptr) {
		int32_t slot = -1;
		if (!emitter_free_.empty()) {
			slot = emitter_free_.back();
			emitter_free_.pop_back();
		} else {
			slot = static_cast<int32_t>(emitters_.size());
			emitters_.emplace_back();
		}
		PlumeEmitter &e = emitters_[static_cast<size_t>(slot)];
		e.gen = bump_gen(e.gen);
		e.active_pos = static_cast<int32_t>(emitter_active_.size());
		emitter_active_.push_back(slot);
		e.key = p_key;
		e.unit = p_unit;
		e.kind = static_cast<uint8_t>(p_kind);
		e.due = p_kind == 1 ? (randf_unit() * 0.25f) : (randf_unit() * 0.5f);
		e.activity = p_kind == 1 ? 0.35f : (p_working ? 0.15f : 0.20f);
		e.vent_idx = 0;
		existing = &e;
		out_handle = pack_handle(slot, e.gen);
	}
	existing->style_kind = p_style_kind;
	existing->spread = p_spread;
	existing->r0 = p_r0;
	existing->r1 = p_r1;
	existing->life = p_life;
	existing->vy = p_vy;
	existing->radial_kick = p_radial_kick;
	existing->wind_scale = p_wind_scale;
	existing->rise_accel = p_rise_accel;
	existing->swirl_amp = p_swirl_amp;
	existing->rate = p_rate;
	existing->ember = p_ember;
	existing->tr = p_tint.r;
	existing->tg = p_tint.g;
	existing->tb = p_tint.b;
	existing->ta = p_tint.a;
	existing->working = p_working;
	existing->idle_target = p_idle_target;
	existing->ramp_up = p_ramp_up;
	existing->wind_down = p_wind_down;
	const int64_t vn = p_vents.size();
	existing->vents.resize(static_cast<size_t>(vn));
	for (int64_t i = 0; i < vn; ++i) {
		existing->vents[static_cast<size_t>(i)] = p_vents[i];
	}
	return out_handle;
}

void PlumeSortNative::emitter_set_off(int64_t p_handle, float p_idle_target) {
	PlumeEmitter *e = resolve_emitter(p_handle);
	if (e == nullptr) {
		return;
	}
	e->working = false;
	e->idle_target = p_idle_target;
}

void PlumeSortNative::emitter_remove(int64_t p_handle) {
	PlumeEmitter *e = resolve_emitter(p_handle);
	if (e == nullptr) {
		return;
	}
	const int32_t slot = static_cast<int32_t>(p_handle >> 32);
	const int32_t ap = e->active_pos;
	const int32_t last_slot = emitter_active_.back();
	emitter_active_[static_cast<size_t>(ap)] = last_slot;
	emitters_[static_cast<size_t>(last_slot)].active_pos = ap;
	emitter_active_.pop_back();
	e->active_pos = -1;
	e->gen = bump_gen(e->gen);
	e->vents.clear();
	emitter_free_.push_back(slot);
}

void PlumeSortNative::emitter_clear() {
	emitters_.clear();
	emitter_active_.clear();
	emitter_free_.clear();
	emitted_puffs_.resize(0);
	erased_keys_.resize(0);
	cap_need_ = 0;
}

float PlumeSortNative::emitter_activity(int64_t p_handle) const {
	const PlumeEmitter *e = resolve_emitter_const(p_handle);
	return e != nullptr ? e->activity : 0.0f;
}

void PlumeSortNative::emitter_set_activity(int64_t p_handle, float p_activity) {
	PlumeEmitter *e = resolve_emitter(p_handle);
	if (e != nullptr) {
		e->activity = p_activity;
	}
}

void PlumeSortNative::set_source_budget(float p_x, float p_z, float p_tiles2) {
	budget_x_ = p_x;
	budget_z_ = p_z;
	budget_ = p_tiles2;
}

// Shares the budget out: every source its own puffs while they fit; past it the far ones lose theirs first, by one factor
// for all that falls off with distance. Leaves how many each may have alive in its `alive`.
void PlumeSortNative::share_budget(float p_rate_scale) {
	struct Want {
		PlumeEmitter *e;
		float n, area, weight;
	};
	std::vector<Want> wants;
	double whole = 0.0;
	float farthest = 1.0f;
	for (int32_t slot : emitter_active_) {
		PlumeEmitter &e = emitters_[static_cast<size_t>(slot)];
		if (e.kind != 2 || !e.working || e.vents.empty()) {
			continue;
		}
		Want w;
		w.e = &e;
		w.n = std::min(e.rate * p_rate_scale * e.life, kSourceAlive);
		// The mean area of a puff's quad over its life: it grows for `ember` of it, then stays.
		const float grown = 4.0f * e.r1 * e.r1;
		const float growing = 4.0f * (e.r0 * e.r0 + e.r0 * e.r1 + e.r1 * e.r1) / 3.0f;
		w.area = grown + (growing - grown) * clampf_val(e.ember, 0.0f, 1.0f);
		const float dx = (e.vents[0].x - budget_x_) / kSourceNear;
		const float dz = (e.vents[0].z - budget_z_) / kSourceNear;
		w.weight = 1.0f / (1.0f + dx * dx + dz * dz);
		farthest = std::max(farthest, 1.0f / w.weight);
		e.alive = w.n;
		whole += static_cast<double>(w.n) * w.area;
		wants.push_back(w);
	}
	if (budget_ <= 0.0f || whole <= budget_) {
		return;
	}
	const auto left = [](const Want &p_w, float p_k) {
		return std::max(std::min(p_w.n, kSourceLeast), p_w.n * std::min(1.0f, p_k * p_w.weight));
	};
	float lo = 0.0f, hi = farthest;
	for (int i = 0; i < 16; i++) {
		const float k = 0.5f * (lo + hi);
		double sum = 0.0;
		for (const Want &w : wants) {
			sum += static_cast<double>(left(w, k)) * w.area;
		}
		(sum > budget_ ? hi : lo) = k;
	}
	for (const Want &w : wants) {
		w.e->alive = left(w, lo);
	}
}

int PlumeSortNative::step_emitters(float p_delta, float p_sim_time, bool p_cfg_enabled,
		float p_cfg_opacity_scale, float p_cfg_rate_scale, float p_cfg_drill_dust_scale,
		const PackedInt64Array &p_plunge_handles, const PackedFloat32Array &p_plunge_vals) {
	erased_keys_.resize(0);
	emitted_puffs_.resize(0);
	cap_need_ = 0;
	if (emitter_active_.empty()) {
		return 0;
	}

	const int64_t pn = std::min(p_plunge_handles.size(), p_plunge_vals.size());
	std::vector<int32_t> to_erase;
	int emitted_count = 0;
	constexpr int PUFF_STRIDE = 21;
	share_budget(p_cfg_rate_scale);

	for (int32_t slot : emitter_active_) {
		PlumeEmitter &e = emitters_[static_cast<size_t>(slot)];
		if (e.kind == 2) {
			// A prototype's smoke source: starts and stops with its machine, every puff by the prototype's numbers.
			if (!e.working || !p_cfg_enabled || p_cfg_opacity_scale <= 0.01f) {
				to_erase.push_back(slot);
				continue;
			}
			e.activity = 1.0f;
			const float want = e.rate * p_cfg_rate_scale;
			if (want <= 0.0f || e.life <= 0.0f || e.vents.empty()) {
				continue;
			}
			// Fewer puffs are denser. In full for those that would lie on each other anyway; what the budget takes is
			// made up for by half only, or a long trail became a row of balls.
			const float most = kSourceAlive / e.life;
			const float rate = std::min(want, std::max(e.alive, 0.01f) / e.life);
			const float stacked = std::max(1.0f, want / most) * std::sqrt(std::max(1.0f, std::min(want, most) / rate));
			const float alpha = stacked > 1.0f ? 1.0f - std::pow(1.0f - clampf_val(e.ta, 0.0f, 0.98f), stacked) : e.ta;
			cap_need_ += static_cast<int>(std::ceil(rate * e.life));
			e.due -= p_delta * rate;
			while (e.due <= 0.0f) {
				e.due += randf_range(0.82f, 1.18f);
				const Vector3 vent = e.vents[static_cast<size_t>(e.vent_idx % static_cast<int32_t>(e.vents.size()))];
				e.vent_idx += 1;
				const int64_t off = static_cast<int64_t>(emitted_count) * PUFF_STRIDE;
				emitted_puffs_.resize(off + PUFF_STRIDE);
				float *dst = emitted_puffs_.ptrw() + off;
				dst[0] = e.r0;
				dst[1] = randf_range(-0.06f, 0.06f);
				dst[2] = e.wind_scale;
				dst[3] = vent.x + randf_range(-e.spread, e.spread);
				dst[4] = e.r1;
				dst[5] = std::max(0.0f, e.vy + randf_range(-e.radial_kick, e.radial_kick));
				dst[6] = e.rise_accel;
				dst[7] = vent.y;
				dst[8] = e.life;
				dst[9] = randf_range(-0.06f, 0.06f);
				dst[10] = e.swirl_amp;
				dst[11] = vent.z + randf_range(-e.spread, e.spread);
				dst[12] = e.tr;
				dst[13] = e.tg;
				dst[14] = e.tb;
				dst[15] = alpha;
				dst[16] = p_sim_time;
				dst[17] = e.style_kind;
				dst[18] = e.ember;
				dst[19] = randf_unit();
				dst[20] = e.life;
				emitted_count += 1;
			}
			continue;
		}
		const float target = e.working ? 1.0f : e.idle_target;
		if (e.activity < target) {
			e.activity = std::min(target, e.activity + p_delta / std::max(e.ramp_up, 0.05f));
		} else if (e.activity > target) {
			e.activity = std::max(target, e.activity - p_delta / std::max(e.wind_down, 0.05f));
		}

		if (!e.working && e.activity <= 0.002f) {
			to_erase.push_back(slot);
			continue;
		}
		if (e.kind == 1 && (!p_cfg_enabled || p_cfg_drill_dust_scale <= 0.01f)) {
			to_erase.push_back(slot);
			continue;
		}
		if (e.kind == 0 && (!p_cfg_enabled || p_cfg_opacity_scale <= 0.01f)) {
			continue;
		}

		const float rate_mult = e.kind == 1 ? p_cfg_drill_dust_scale : p_cfg_rate_scale;
		float plunge = 1.0f;
		if (e.kind == 1 && pn > 0) {
			const int64_t h = pack_handle(slot, e.gen);
			for (int64_t pi = 0; pi < pn; ++pi) {
				if (p_plunge_handles[pi] == h) {
					plunge = p_plunge_vals[pi];
					break;
				}
			}
		}
		const float act_rate = (e.kind == 0 ? (0.30f + 0.70f * e.activity) : e.activity) * plunge;
		const float eff_rate = e.rate * rate_mult * act_rate;
		if (eff_rate <= 0.01f) {
			continue;
		}

		cap_need_ += static_cast<int>(std::ceil(eff_rate * e.life));
		e.due -= p_delta * eff_rate;
		while (e.due <= 0.0f) {
			e.due += randf_range(0.82f, 1.18f);
			if (e.vents.empty()) {
				continue;
			}
			const float act = clampf_val(e.activity, 0.0f, 1.0f);
			const Vector3 vent = e.vents[static_cast<size_t>(e.vent_idx % static_cast<int32_t>(e.vents.size()))];
			e.vent_idx += 1;

			const float scale_act = lerpf_val(0.45f, 1.0f, act);
			const float speed_act = lerpf_val(0.45f, 1.0f, act);
			const float alpha_act = std::pow(act, 0.80f);

			float bx = vent.x, by = vent.y, bz = vent.z;
			float vx = 0.0f, vy = 0.0f, vz = 0.0f;
			if (e.kind == 1) {
				const float ang = randf_unit() * kTau;
				const float dist = randf_range(e.spread * 0.25f, e.spread);
				const float cs = std::cos(ang);
				const float sn = std::sin(ang);
				bx = vent.x + cs * dist;
				by = vent.y;
				bz = vent.z + sn * dist;
				const float kick = e.radial_kick * randf_range(0.75f, 1.25f) * speed_act;
				vx = cs * kick;
				vy = e.vy * randf_range(0.80f, 1.20f) * speed_act;
				vz = sn * kick;
			} else {
				bx = vent.x + randf_range(-0.04f, 0.04f);
				by = vent.y;
				bz = vent.z + randf_range(-0.04f, 0.04f);
				vx = randf_range(-0.08f, 0.08f);
				vy = e.vy * randf_range(0.86f, 1.16f) * speed_act;
				vz = randf_range(-0.08f, 0.08f);
			}

			const float r0 = e.r0 * scale_act * randf_range(0.90f, 1.12f);
			const float r1 = e.r1 * scale_act * randf_range(0.88f, 1.15f);
			const float life = e.life * randf_range(0.90f, 1.12f);
			const float alpha = clampf_val(e.ta * alpha_act, 0.0f, 1.0f);

			const int64_t off = static_cast<int64_t>(emitted_count) * PUFF_STRIDE;
			emitted_puffs_.resize(off + PUFF_STRIDE);
			float *dst = emitted_puffs_.ptrw() + off;
			dst[0] = r0;
			dst[1] = vx;
			dst[2] = e.wind_scale;
			dst[3] = bx;
			dst[4] = r1;
			dst[5] = vy;
			dst[6] = e.rise_accel;
			dst[7] = by;
			dst[8] = life;
			dst[9] = vz;
			dst[10] = e.swirl_amp;
			dst[11] = bz;
			dst[12] = e.tr;
			dst[13] = e.tg;
			dst[14] = e.tb;
			dst[15] = alpha;
			dst[16] = p_sim_time;
			dst[17] = e.style_kind;
			dst[18] = e.ember * act;
			dst[19] = randf_unit();
			dst[20] = life;
			emitted_count += 1;
		}
	}

	if (!to_erase.empty()) {
		erased_keys_.resize(static_cast<int64_t>(to_erase.size()));
		for (size_t i = 0; i < to_erase.size(); ++i) {
			const int32_t slot = to_erase[i];
			PlumeEmitter &e = emitters_[static_cast<size_t>(slot)];
			erased_keys_.set(static_cast<int64_t>(i), e.key);
			const int32_t ap = e.active_pos;
			const int32_t last_slot = emitter_active_.back();
			emitter_active_[static_cast<size_t>(ap)] = last_slot;
			emitters_[static_cast<size_t>(last_slot)].active_pos = ap;
			emitter_active_.pop_back();
			e.active_pos = -1;
			e.gen = bump_gen(e.gen);
			e.vents.clear();
			emitter_free_.push_back(slot);
		}
	}
	return emitted_count;
}

// --- Nearby chunk scan & top-K selection --------------------------------------------------------

void PlumeSortNative::scan_begin(float p_focus_x, float p_focus_y, float p_r_sq,
		bool p_unlimited, bool p_only_working, int p_max_b) {
	scan_cands_.clear();
	scan_fx_ = p_focus_x;
	scan_fy_ = p_focus_y;
	scan_r_sq_ = p_r_sq;
	scan_unlimited_ = p_unlimited;
	scan_only_working_ = p_only_working;
	scan_max_b_ = p_max_b;
}

void PlumeSortNative::scan_push_chunk(const PackedInt32Array &p_units, const PackedFloat32Array &p_pos_xy,
		const PackedInt32Array &p_prios, const PackedByteArray &p_working) {
	const int64_t n = std::min(std::min(p_units.size(), p_prios.size()),
			std::min(p_pos_xy.size() / 2, p_working.size()));
	if (n <= 0) {
		return;
	}
	const int32_t *units = p_units.ptr();
	const float *pos = p_pos_xy.ptr();
	const int32_t *prios = p_prios.ptr();
	const uint8_t *work = p_working.ptr();

	for (int64_t i = 0; i < n; ++i) {
		if (work[i] == 0 || (scan_only_working_ && work[i] != 1)) {
			continue;
		}
		const float dx = pos[i * 2] - scan_fx_;
		const float dy = pos[i * 2 + 1] - scan_fy_;
		const float d_sq = dx * dx + dy * dy;
		if (!scan_unlimited_ && d_sq > scan_r_sq_) {
			continue;
		}
		ScanCand c;
		c.prio = std::max<int32_t>(0, std::min<int32_t>(63, prios[i]));
		const double qs = static_cast<double>(d_sq) * 16.0;
		c.qdist = qs >= 2147483647.0 ? 0x7FFFFFFFu : static_cast<uint32_t>(static_cast<int64_t>(qs));
		c.idx = static_cast<int32_t>(scan_cands_.size());
		c.unit = units[i];
		scan_cands_.push_back(c);
	}
}

PackedInt32Array PlumeSortNative::scan_select() {
	PackedInt32Array out;
	const size_t n = scan_cands_.size();
	if (n == 0) {
		return out;
	}
	size_t keep = n;
	if (scan_max_b_ > 0 && static_cast<int>(n) > scan_max_b_) {
		keep = static_cast<size_t>(scan_max_b_);
		auto cmp = [](const ScanCand &a, const ScanCand &b) {
			if (a.prio != b.prio) {
				return a.prio > b.prio;
			}
			if (a.qdist != b.qdist) {
				return a.qdist < b.qdist;
			}
			return a.idx < b.idx;
		};
		std::nth_element(scan_cands_.begin(), scan_cands_.begin() + static_cast<ptrdiff_t>(keep), scan_cands_.end(), cmp);
		std::sort(scan_cands_.begin(), scan_cands_.begin() + static_cast<ptrdiff_t>(keep), cmp);
	}
	out.resize(static_cast<int64_t>(keep));
	int32_t *dst = out.ptrw();
	for (size_t i = 0; i < keep; ++i) {
		dst[i] = scan_cands_[i].unit;
	}
	return out;
}

PackedInt32Array PlumeSortNative::scan_select_arrays(const PackedInt32Array &p_prios,
		const PackedFloat32Array &p_d_sqs, int p_max_b) {
	PackedInt32Array out;
	const size_t n = static_cast<size_t>(std::min(p_prios.size(), p_d_sqs.size()));
	if (n == 0) {
		return out;
	}
	std::vector<ScanCand> cands(n);
	const int32_t *prios = p_prios.ptr();
	const float *dsqs = p_d_sqs.ptr();
	for (size_t i = 0; i < n; ++i) {
		cands[i].prio = prios[i];
		const double qs = static_cast<double>(dsqs[i]) * 16.0;
		cands[i].qdist = qs >= 2147483647.0 ? 0x7FFFFFFFu : static_cast<uint32_t>(static_cast<int64_t>(qs));
		cands[i].idx = static_cast<int32_t>(i);
		cands[i].unit = static_cast<int32_t>(i);
	}
	size_t keep = n;
	if (p_max_b > 0 && static_cast<int>(n) > p_max_b) {
		keep = static_cast<size_t>(p_max_b);
	}
	auto cmp = [&dsqs](const ScanCand &a, const ScanCand &b) {
		if (a.prio != b.prio) {
			return a.prio > b.prio;
		}
		const float da = dsqs[a.idx];
		const float db = dsqs[b.idx];
		if (da != db) {
			return da < db;
		}
		return a.idx < b.idx;
	};
	if (keep < n) {
		std::nth_element(cands.begin(), cands.begin() + static_cast<ptrdiff_t>(keep), cands.end(), cmp);
	}
	std::sort(cands.begin(), cands.begin() + static_cast<ptrdiff_t>(keep), cmp);
	out.resize(static_cast<int64_t>(keep));
	int32_t *dst = out.ptrw();
	for (size_t i = 0; i < keep; ++i) {
		dst[i] = cands[i].idx;
	}
	return out;
}

void PlumeSortNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("has_sources"), &PlumeSortNative::has_sources);
	ClassDB::bind_method(D_METHOD("set_source_budget", "x", "z", "tiles2"), &PlumeSortNative::set_source_budget);
	ClassDB::bind_method(D_METHOD("sort", "slots", "live", "params", "out_slots"), &PlumeSortNative::sort);
	ClassDB::bind_method(D_METHOD("get_out"), &PlumeSortNative::get_out);
	ClassDB::bind_method(D_METHOD("get_live"), &PlumeSortNative::get_live);
	ClassDB::bind_method(D_METHOD("get_sorted"), &PlumeSortNative::get_sorted);

	ClassDB::bind_method(D_METHOD("emitter_upsert", "handle", "key", "unit", "kind", "style_kind", "spread",
								 "r0", "r1", "life", "vy", "radial_kick", "wind_scale", "rise_accel",
								 "swirl_amp", "rate", "ember", "tint", "working", "idle_target",
								 "ramp_up", "wind_down", "vents"),
			&PlumeSortNative::emitter_upsert);
	ClassDB::bind_method(D_METHOD("emitter_set_off", "handle", "idle_target"), &PlumeSortNative::emitter_set_off);
	ClassDB::bind_method(D_METHOD("emitter_remove", "handle"), &PlumeSortNative::emitter_remove);
	ClassDB::bind_method(D_METHOD("emitter_clear"), &PlumeSortNative::emitter_clear);
	ClassDB::bind_method(D_METHOD("emitter_activity", "handle"), &PlumeSortNative::emitter_activity);
	ClassDB::bind_method(D_METHOD("emitter_set_activity", "handle", "activity"), &PlumeSortNative::emitter_set_activity);
	ClassDB::bind_method(D_METHOD("step_emitters", "delta", "sim_time", "cfg_enabled", "cfg_opacity_scale",
								 "cfg_rate_scale", "cfg_drill_dust_scale", "plunge_handles", "plunge_vals"),
			&PlumeSortNative::step_emitters);
	ClassDB::bind_method(D_METHOD("get_emitted_puffs"), &PlumeSortNative::get_emitted_puffs);
	ClassDB::bind_method(D_METHOD("get_erased_keys"), &PlumeSortNative::get_erased_keys);
	ClassDB::bind_method(D_METHOD("get_cap_need"), &PlumeSortNative::get_cap_need);

	ClassDB::bind_method(D_METHOD("scan_begin", "focus_x", "focus_y", "r_sq", "unlimited", "only_working", "max_b"),
			&PlumeSortNative::scan_begin);
	ClassDB::bind_method(D_METHOD("scan_push_chunk", "units", "pos_xy", "prios", "working"),
			&PlumeSortNative::scan_push_chunk);
	ClassDB::bind_method(D_METHOD("scan_select"), &PlumeSortNative::scan_select);
	ClassDB::bind_method(D_METHOD("scan_select_arrays", "prios", "d_sqs", "max_b"),
			&PlumeSortNative::scan_select_arrays);
}
