// SPDX-License-Identifier: GPL-3.0-or-later
#include "sfx_native.h"

#include <godot_cpp/classes/audio_stream_player3d.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/basis.hpp>
#include <godot_cpp/variant/vector2.hpp>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <vector>

using namespace godot;

namespace {

inline double smooth_d(double from, double to, double s) {
	const double x = std::clamp((s - from) / (to - from), 0.0, 1.0);
	return x * x * (3.0 - 2.0 * x);
}

inline double linear_to_db_d(double v) {
	return std::log(std::max(v, 0.0001)) * 8.6858896380650365530225783783321;
}

} // namespace

int SfxNative::curve_id_from_string(const String &p_curve) {
	if (p_curve.is_empty()) {
		return CURVE_DEFAULT;
	}
	if (p_curve == "none") {
		return CURVE_NONE;
	}
	if (p_curve == "exponential") {
		return CURVE_EXPONENTIAL;
	}
	if (p_curve == "logarithmic") {
		return CURVE_LOGARITHMIC;
	}
	if (p_curve == "cosine") {
		return CURVE_COSINE;
	}
	if (p_curve == "S-curve") {
		return CURVE_S;
	}
	return CURVE_DEFAULT;
}

double SfxNative::gain_of_id(const Vector3 &pos, const Vector3 &ear_origin, const Vector3 &here, bool spatial,
		double zoom_height, double reach, int curve_id) {
	if (spatial) {
		const double r = std::max(reach, 0.05);
		const double d = (double)ear_origin.distance_to(pos);
		const double x = d / (AUDIBLE_DISTANCE * SPATIAL_RANGE * r);
		if (x >= 1.0) {
			return 0.0;
		}
		if (curve_id == CURVE_NONE) {
			return 1.0;
		}
		return std::min(1.0, SPATIAL_REF * std::sqrt(r) / std::max(d, 0.001)) * (1.0 - smooth_d(0.6, 1.0, x));
	}
	const Vector2 fv((real_t)((double)pos.x - (double)here.x), (real_t)((double)pos.z - (double)here.z));
	const double flat = (double)fv.length();
	const double d = std::sqrt(flat * flat + zoom_height * zoom_height);
	const double x = d / (AUDIBLE_DISTANCE * std::max(reach, 0.05));
	if (x >= 1.0) {
		return 0.0;
	}
	switch (curve_id) {
		case CURVE_NONE:
			return 1.0;
		case CURVE_EXPONENTIAL:
			return std::pow(1.0 - x, 3.0);
		case CURVE_LOGARITHMIC:
			return 1.0 - std::log(1.0 + 9.0 * x) / std::log(10.0);
		case CURVE_COSINE:
			return 0.5 + 0.5 * std::cos(Math_PI * x);
		case CURVE_S:
			return 1.0 - smooth_d(0.0, 1.0, x);
		default:
			return std::pow(1.0 - x, 1.5);
	}
}

double SfxNative::gain_of(const Vector3 &pos, const Vector3 &ear_origin, const Vector3 &here, bool spatial,
		double zoom_height, double reach, const String &curve) {
	return gain_of_id(pos, ear_origin, here, spatial, zoom_height, reach, curve_id_from_string(curve));
}

double SfxNative::filter_of(const Vector3 &pos, const Transform3D &ear, double heard) {
	const Vector3 to = pos - ear.origin;
	const double d = (double)to.length();
	double loss = std::min(AIR_MAX_DB, d * AIR_DB_PER_TILE);
	if (d > 0.5) {
		const Vector3 dir = to / (real_t)d;
		loss += REAR_DB * std::max(0.0, (double)(ear.basis.inverse().xform(dir)).z);
	}
	return std::clamp(-loss / std::max(1.0 - std::min(heard, 1.0), 0.05), -80.0, 0.0);
}

double SfxNative::doppler_of(const Vector3 &pos, const Vector3 &vel, const Vector3 &ear_origin, const Vector3 &listener_vel) {
	const Vector3 to = pos - ear_origin;
	if ((double)to.length() < 0.5) {
		return 1.0;
	}
	const double apart = (double)(vel - listener_vel).dot(to.normalized());
	return std::clamp(SPEED_OF_SOUND / std::max(SPEED_OF_SOUND + apart, 1.0), DOPPLER_MIN, DOPPLER_MAX);
}

double SfxNative::gain(const Vector3 &pos, const Vector3 &ear_origin, const Vector3 &here, bool spatial, double zoom_height,
		double reach, const String &curve) const {
	return gain_of(pos, ear_origin, here, spatial, zoom_height, reach, curve);
}

double SfxNative::filter_db(const Vector3 &pos, const Transform3D &ear, double heard) const {
	return filter_of(pos, ear, heard);
}

Vector3 SfxNative::voice(const Vector3 &pos, const Vector3 &vel, double scale, double reach, const String &curve,
		const Transform3D &ear, const Vector3 &here, const Vector3 &listener_vel, double zoom_height, bool spatial) const {
	const double heard = scale * gain_of(pos, ear.origin, here, spatial, zoom_height, reach, curve);
	const double db = linear_to_db_d(heard);
	if (!spatial) {
		return Vector3((real_t)db, 0.0f, 1.0f);
	}
	return Vector3((real_t)db, (real_t)filter_of(pos, ear, heard), (real_t)doppler_of(pos, vel, ear.origin, listener_vel));
}

PackedInt32Array SfxNative::playing(const Array &players) const {
	PackedInt32Array out;
	const int64_t n = players.size();
	for (int64_t i = 0; i < n; i++) {
		AudioStreamPlayer3D *p = Object::cast_to<AudioStreamPlayer3D>((Object *)players[i]);
		if (p != nullptr && p->is_playing()) {
			out.push_back((int32_t)i);
		}
	}
	return out;
}

double SfxNative::distance_gain(const Vector3 &p_pos, const Vector3 &p_here, double p_zoom_height,
		double p_reach, int p_curve_id) const {
	return gain_of_id(p_pos, Vector3(), p_here, false, p_zoom_height, p_reach, p_curve_id);
}

double SfxNative::spatial_gain(const Vector3 &p_pos, const Vector3 &p_ear_origin,
		double p_reach, int p_curve_id) const {
	return gain_of_id(p_pos, p_ear_origin, Vector3(), true, 0.0, p_reach, p_curve_id);
}

double SfxNative::doppler(const Vector3 &p_pos, const Vector3 &p_vel,
		const Vector3 &p_ear_origin, const Vector3 &p_listener_vel) const {
	return doppler_of(p_pos, p_vel, p_ear_origin, p_listener_vel);
}

double SfxNative::shape_filter_db(const Vector3 &p_pos, const Transform3D &p_ear, double p_heard) const {
	return filter_of(p_pos, p_ear, p_heard);
}

PackedFloat32Array SfxNative::step_shots(const Transform3D &p_ear, const Vector3 &p_here,
		double p_zoom_height, bool p_spatial_on, const PackedByteArray &p_playing,
		const PackedVector3Array &p_pos, const PackedFloat32Array &p_vol,
		const PackedFloat32Array &p_reach, const PackedInt32Array &p_curve) const {
	const int64_t n = std::min(std::min(p_playing.size(), p_pos.size()),
			std::min(p_vol.size(), std::min(p_reach.size(), p_curve.size())));
	PackedFloat32Array out;
	out.resize(n * 2);
	float *dst = out.ptrw();
	const uint8_t *play = p_playing.ptr();
	const Vector3 *pos = p_pos.ptr();
	const float *vol = p_vol.ptr();
	const float *reach = p_reach.ptr();
	const int32_t *curve = p_curve.ptr();

	for (int64_t i = 0; i < n; ++i) {
		if (play[i] == 0) {
			dst[i * 2] = -80.0f;
			dst[i * 2 + 1] = -24.0f;
			continue;
		}
		const double heard = (double)vol[i] * gain_of_id(pos[i], p_ear.origin, p_here, p_spatial_on, p_zoom_height, (double)reach[i], curve[i]);
		dst[i * 2] = (float)linear_to_db_d(heard);
		dst[i * 2 + 1] = p_spatial_on ? (float)filter_of(pos[i], p_ear, heard) : -24.0f;
	}
	return out;
}

PackedFloat64Array SfxNative::step_loops(double p_delta, int64_t p_now_msec, const Transform3D &p_ear,
		const Vector3 &p_here, const Vector3 &p_listener_vel, double p_zoom_height, bool p_spatial_on,
		const PackedByteArray &p_active, const PackedByteArray &p_wanted,
		const PackedFloat64Array &p_gains, const PackedFloat64Array &p_volumes,
		const PackedFloat64Array &p_fade_in, const PackedFloat64Array &p_fade_out,
		const PackedFloat64Array &p_reaches, const PackedInt32Array &p_curves,
		const PackedVector3Array &p_src, const PackedVector3Array &p_vel,
		const PackedInt64Array &p_seen_msec, const PackedVector3Array &p_cur_pos) const {
	int64_t n = p_active.size();
	n = std::min(n, p_wanted.size());
	n = std::min(n, p_gains.size());
	n = std::min(n, p_volumes.size());
	n = std::min(n, p_fade_in.size());
	n = std::min(n, p_fade_out.size());
	n = std::min(n, p_reaches.size());
	n = std::min(n, p_curves.size());
	n = std::min(n, p_src.size());
	n = std::min(n, p_vel.size());
	n = std::min(n, p_seen_msec.size());
	n = std::min(n, p_cur_pos.size());
	PackedFloat64Array out;
	if (n <= 0) {
		return out;
	}
	out.resize(n * 7);
	double *dst = out.ptrw();
	const uint8_t *active = p_active.ptr();
	const uint8_t *wanted = p_wanted.ptr();
	const double *gains = p_gains.ptr();
	const double *vols = p_volumes.ptr();
	const double *fin = p_fade_in.ptr();
	const double *fout = p_fade_out.ptr();
	const double *reaches = p_reaches.ptr();
	const int32_t *curves = p_curves.ptr();
	const Vector3 *srcs = p_src.ptr();
	const Vector3 *vels = p_vel.ptr();
	const int64_t *seens = p_seen_msec.ptr();
	const Vector3 *cur_pos = p_cur_pos.ptr();

	for (int64_t i = 0; i < n; ++i) {
		double *o = dst + i * 7;
		if (active[i] == 0) {
			o[0] = 0.0;
			continue;
		}
		double g = gains[i];
		if (wanted[i] != 0) {
			g = std::min(1.0, g + p_delta / std::max(fin[i], 1e-6));
		} else {
			g -= p_delta / std::max(fout[i], 1e-6);
			if (g <= 0.0) {
				o[0] = -1.0;
				continue;
			}
		}
		Vector3 pos = cur_pos[i];
		if (p_spatial_on && vels[i] != Vector3()) {
			const real_t dt = (real_t)std::min(static_cast<double>(p_now_msec - seens[i]) / 1000.0, 0.5);
			pos = srcs[i] + vels[i] * dt;
		}
		const double heard = (g * vols[i]) * gain_of_id(pos, p_ear.origin, p_here, p_spatial_on, p_zoom_height, reaches[i], curves[i]);
		o[0] = g;
		o[1] = (double)pos.x;
		o[2] = (double)pos.y;
		o[3] = (double)pos.z;
		o[4] = linear_to_db_d(heard);
		o[5] = p_spatial_on ? filter_of(pos, p_ear, heard) : -24.0;
		o[6] = p_spatial_on ? doppler_of(pos, vels[i], p_ear.origin, p_listener_vel) : 1.0;
	}
	return out;
}

PackedInt32Array SfxNative::score_and_select_loops(const PackedVector3Array &p_pos, const PackedFloat32Array &p_vol,
		const PackedFloat32Array &p_reach, const PackedInt32Array &p_curve,
		const PackedInt32Array &p_group_ids, const PackedInt32Array &p_per_group_limit,
		const PackedByteArray &p_playing, const PackedByteArray &p_own,
		const Transform3D &p_ear, const Vector3 &p_here, double p_zoom_height,
		bool p_spatial_on, bool p_pool_on, int p_max_loops) const {
	const int64_t n = std::min(std::min(p_pos.size(), p_vol.size()),
			std::min(std::min(p_reach.size(), p_curve.size()),
					std::min(std::min(p_group_ids.size(), p_per_group_limit.size()),
							std::min(p_playing.size(), p_own.size()))));
	struct Scored {
		double loudness;
		int32_t idx;
	};
	std::vector<Scored> scored;
	scored.reserve(static_cast<size_t>(n));
	const Vector3 *pos = p_pos.ptr();
	const float *vol = p_vol.ptr();
	const float *reach = p_reach.ptr();
	const int32_t *curve = p_curve.ptr();
	const int32_t *gids = p_group_ids.ptr();
	const int32_t *glim = p_per_group_limit.ptr();
	const uint8_t *play = p_playing.ptr();
	const uint8_t *own = p_own.ptr();

	for (int64_t i = 0; i < n; ++i) {
		const double g = gain_of_id(pos[i], p_ear.origin, p_here, p_spatial_on, p_zoom_height, (double)reach[i], curve[i]);
		if (g <= 0.0) {
			continue;
		}
		double loudness = (double)vol[i] * g * (play[i] != 0 ? KEEP_BONUS : 1.0);
		if (p_pool_on && own[i] != 0) {
			loudness += 1000.0;
		}
		scored.push_back(Scored{loudness, static_cast<int32_t>(i)});
	}

	std::sort(scored.begin(), scored.end(), [](const Scored &a, const Scored &b) {
		if (a.loudness != b.loudness) {
			return a.loudness > b.loudness;
		}
		return a.idx < b.idx;
	});

	const int asked = static_cast<int>(scored.size());
	int novoice = 0;
	int cut = 0;
	std::unordered_map<int32_t, int> per_group;
	std::vector<int32_t> chosen;
	chosen.reserve(static_cast<size_t>(std::max(p_max_loops, 0)));

	for (const Scored &sc : scored) {
		if (static_cast<int>(chosen.size()) >= p_max_loops) {
			novoice += 1;
			continue;
		}
		const int32_t idx = sc.idx;
		const int32_t grp = gids[idx];
		int limit = glim[idx];
		if (limit <= 0) {
			limit = 4; // DEFAULT_PER_PROTOTYPE
		}
		int &cnt = per_group[grp];
		if (cnt >= limit && !(p_pool_on && own[idx] != 0)) {
			cut += 1;
			continue;
		}
		cnt += 1;
		chosen.push_back(idx);
	}

	PackedInt32Array out;
	out.resize(3 + static_cast<int64_t>(chosen.size()));
	out.set(0, asked);
	out.set(1, novoice);
	out.set(2, cut);
	for (size_t k = 0; k < chosen.size(); ++k) {
		out.set(3 + static_cast<int64_t>(k), chosen[k]);
	}
	return out;
}

int SfxNative::select_pool_voice(int p_bus_id, int p_priority, double p_loudness, bool p_own, int64_t p_now_msec,
		const PackedByteArray &p_playing, const PackedInt32Array &p_bus_ids,
		const PackedInt32Array &p_priorities, const PackedByteArray &p_owns,
		const PackedInt64Array &p_started, const PackedFloat32Array &p_lengths,
		const PackedFloat32Array &p_volumes, const PackedFloat32Array &p_reaches,
		const PackedInt32Array &p_curves, const PackedVector3Array &p_pos,
		const PackedInt32Array &p_budgets, int p_newest_wins_bus_id,
		const Transform3D &p_ear, const Vector3 &p_here, double p_zoom_height, bool p_spatial_on) const {
	int64_t n = p_playing.size();
	n = std::min(n, p_bus_ids.size());
	n = std::min(n, p_priorities.size());
	n = std::min(n, p_owns.size());
	n = std::min(n, p_started.size());
	n = std::min(n, p_lengths.size());
	n = std::min(n, p_volumes.size());
	n = std::min(n, p_reaches.size());
	n = std::min(n, p_curves.size());
	n = std::min(n, p_pos.size());
	if (n <= 0 || p_bus_id < 0 || p_bus_id >= p_budgets.size()) {
		return -1;
	}
	const uint8_t *play = p_playing.ptr();
	const int32_t *buses = p_bus_ids.ptr();
	const int32_t *prios = p_priorities.ptr();
	const uint8_t *owns = p_owns.ptr();
	const int64_t *started = p_started.ptr();
	const float *lengths = p_lengths.ptr();
	const float *vols = p_volumes.ptr();
	const float *reaches = p_reaches.ptr();
	const int32_t *curves = p_curves.ptr();
	const Vector3 *pos = p_pos.ptr();
	const int32_t *budgets = p_budgets.ptr();
	const int64_t nb = p_budgets.size();

	std::vector<int> used(static_cast<size_t>(nb), 0);
	for (int64_t i = 0; i < n; ++i) {
		if (play[i] != 0) {
			const int b = buses[i];
			if (b >= 0 && b < static_cast<int>(nb)) {
				used[static_cast<size_t>(b)] += 1;
			}
		} else {
			return static_cast<int>(i);
		}
	}

	const int budget = budgets[p_bus_id];
	const int in_bus = used[static_cast<size_t>(p_bus_id)];

	int weakest = -1;
	double weakest_now = 0.0;
	int weakest_over = -1;
	double weakest_over_now = 0.0;
	int weakest_bus = -1;
	double weakest_bus_now = 0.0;

	auto gives_way = [&](int a_idx, double a_now, int b_idx, double b_now) -> bool {
		if (prios[a_idx] != prios[b_idx]) {
			return prios[a_idx] > prios[b_idx];
		}
		return a_now < b_now;
	};

	for (int64_t i = 0; i < n; ++i) {
		if (owns[i] != 0) {
			continue;
		}
		const double progress = std::clamp(
				static_cast<double>(p_now_msec - started[i]) / 1000.0 / std::max((double)lengths[i], 0.05),
				0.0, 1.0);
		const double heard_base = (double)vols[i] * gain_of_id(pos[i], p_ear.origin, p_here, p_spatial_on, p_zoom_height, (double)reaches[i], curves[i]);
		const double heard = heard_base * (1.0 - progress);
		const int idx = static_cast<int>(i);
		if (weakest < 0 || gives_way(idx, heard, weakest, weakest_now)) {
			weakest = idx;
			weakest_now = heard;
		}
		const int b = buses[i];
		if (b == p_bus_id) {
			if (weakest_bus < 0 || gives_way(idx, heard, weakest_bus, weakest_bus_now)) {
				weakest_bus = idx;
				weakest_bus_now = heard;
			}
		} else if (b >= 0 && b < static_cast<int>(nb) && used[static_cast<size_t>(b)] > budgets[b]) {
			if (weakest_over < 0 || gives_way(idx, heard, weakest_over, weakest_over_now)) {
				weakest_over = idx;
				weakest_over_now = heard;
			}
		}
	}

	if (p_own) {
		return weakest;
	}
	if (in_bus < budget && weakest_over >= 0) {
		return weakest_over;
	}
	if (p_bus_id == p_newest_wins_bus_id && weakest_bus >= 0 && in_bus >= budget) {
		return weakest_bus;
	}
	if (weakest_bus < 0) {
		return -1;
	}
	if (p_priority < prios[weakest_bus] || (p_priority == prios[weakest_bus] && p_loudness > weakest_bus_now)) {
		return weakest_bus;
	}
	return -1;
}

int SfxNative::select_shot_voice(int p_bus_id, int p_priority, double p_loudness,
		const PackedByteArray &p_playing, const PackedInt32Array &p_bus_ids,
		const PackedInt32Array &p_priorities, const PackedInt64Array &p_started,
		const PackedFloat32Array &p_volumes, const PackedFloat32Array &p_reaches,
		const PackedInt32Array &p_curves, const PackedVector3Array &p_pos,
		int p_bus_limit, bool p_newest_wins,
		const Transform3D &p_ear, const Vector3 &p_here, double p_zoom_height, bool p_spatial_on) const {
	int64_t n = p_playing.size();
	n = std::min(n, p_bus_ids.size());
	n = std::min(n, p_priorities.size());
	n = std::min(n, p_started.size());
	n = std::min(n, p_volumes.size());
	n = std::min(n, p_reaches.size());
	n = std::min(n, p_curves.size());
	n = std::min(n, p_pos.size());
	if (n <= 0) {
		return -1;
	}
	const uint8_t *play = p_playing.ptr();
	const int32_t *buses = p_bus_ids.ptr();
	const int32_t *prios = p_priorities.ptr();
	const int64_t *started = p_started.ptr();
	const float *vols = p_volumes.ptr();
	const float *reaches = p_reaches.ptr();
	const int32_t *curves = p_curves.ptr();
	const Vector3 *pos = p_pos.ptr();

	std::vector<double> heards(static_cast<size_t>(n), 0.0);
	auto outranks = [&](int a_idx, int b_idx) -> bool {
		if (prios[a_idx] != prios[b_idx]) {
			return prios[a_idx] < prios[b_idx];
		}
		return heards[static_cast<size_t>(a_idx)] > heards[static_cast<size_t>(b_idx)];
	};

	int in_bus = 0;
	int oldest_bus = -1;
	int weakest_bus = -1;
	int weakest = -1;
	int free_idx = -1;

	for (int64_t i = 0; i < n; ++i) {
		const int idx = static_cast<int>(i);
		if (play[i] == 0) {
			if (free_idx < 0) {
				free_idx = idx;
			}
			continue;
		}
		heards[static_cast<size_t>(i)] = (double)vols[i] * gain_of_id(pos[i], p_ear.origin, p_here, p_spatial_on, p_zoom_height, (double)reaches[i], curves[i]);
		if (buses[i] == p_bus_id) {
			in_bus += 1;
			if (oldest_bus < 0 || started[i] < started[oldest_bus]) {
				oldest_bus = idx;
			}
			if (weakest_bus < 0 || outranks(weakest_bus, idx)) {
				weakest_bus = idx;
			}
		}
		if (weakest < 0 || outranks(weakest, idx)) {
			weakest = idx;
		}
	}

	int victim = -1;
	if (in_bus >= p_bus_limit) {
		if (p_newest_wins) {
			return oldest_bus;
		}
		victim = weakest_bus;
	} else if (free_idx >= 0) {
		return free_idx;
	} else {
		victim = weakest;
	}
	if (victim < 0) {
		return -1;
	}
	if (p_priority < prios[victim] || (p_priority == prios[victim] && p_loudness > heards[static_cast<size_t>(victim)])) {
		return victim;
	}
	return -1;
}

PackedFloat32Array SfxNative::check_aggregate(int64_t p_key_hash, int p_max_count, bool p_count_already_playing,
		double p_progress_threshold, bool p_remove, double p_volume_reduction_rate,
		double p_loudness, int64_t p_now_msec, const PackedByteArray &p_playing,
		const PackedInt64Array &p_key_hashes, const PackedByteArray &p_owns,
		const PackedInt64Array &p_started, const PackedFloat32Array &p_lengths,
		const PackedFloat32Array &p_volumes, const PackedFloat32Array &p_reaches,
		const PackedInt32Array &p_curves, const PackedVector3Array &p_pos,
		const Transform3D &p_ear, const Vector3 &p_here, double p_zoom_height, bool p_spatial_on) const {
	PackedFloat32Array res;
	res.resize(2);
	res.set(0, 1.0f);
	res.set(1, -1.0f);
	if (p_max_count <= 0) {
		return res;
	}
	int64_t n = p_playing.size();
	n = std::min(n, p_key_hashes.size());
	n = std::min(n, p_owns.size());
	n = std::min(n, p_started.size());
	n = std::min(n, p_lengths.size());
	n = std::min(n, p_volumes.size());
	n = std::min(n, p_reaches.size());
	n = std::min(n, p_curves.size());
	n = std::min(n, p_pos.size());
	const uint8_t *play = p_playing.ptr();
	const int64_t *keys = p_key_hashes.ptr();
	const uint8_t *owns = p_owns.ptr();
	const int64_t *started = p_started.ptr();
	const float *lengths = p_lengths.ptr();
	const float *vols = p_volumes.ptr();
	const float *reaches = p_reaches.ptr();
	const int32_t *curves = p_curves.ptr();
	const Vector3 *pos = p_pos.ptr();

	int count = 0;
	int quietest = -1;
	double quietest_now = 0.0;

	for (int64_t i = 0; i < n; ++i) {
		if (play[i] == 0 || keys[i] != p_key_hash) {
			continue;
		}
		const int64_t age_ms = p_now_msec - started[i];
		const double len = std::max((double)lengths[i], 0.05);
		if (age_ms <= 17 || (p_count_already_playing && (static_cast<double>(age_ms) / 1000.0 / len) < p_progress_threshold)) {
			count += 1;
			if (p_loudness >= 0.0 && owns[i] == 0) {
				const double progress = std::clamp(static_cast<double>(age_ms) / 1000.0 / len, 0.0, 1.0);
				const double heard_base = (double)vols[i] * gain_of_id(pos[i], p_ear.origin, p_here, p_spatial_on, p_zoom_height, (double)reaches[i], curves[i]);
				const double heard = heard_base * (1.0 - progress);
				if (quietest < 0 || heard < quietest_now) {
					quietest = static_cast<int>(i);
					quietest_now = heard;
				}
			}
		}
	}
	if (count < p_max_count) {
		return res;
	}
	if (p_remove) {
		if (quietest >= 0 && p_loudness > quietest_now * 1.25) {
			res.set(0, 1.0f);
			res.set(1, static_cast<float>(quietest));
			return res;
		}
		res.set(0, 0.0f);
		return res;
	}
	res.set(0, (float)std::pow(static_cast<double>(count - p_max_count) + 2.0, -p_volume_reduction_rate));
	return res;
}

// --- fx.gd top-K machine spatial scanner --------------------------------------------------------

void SfxNative::fx_scan_begin(float p_focus_x, float p_focus_y, float p_smoke_range, float p_hear_range) {
	fx_focus_x_ = p_focus_x;
	fx_focus_y_ = p_focus_y;
	fx_smoke_range_ = p_smoke_range;
	fx_hear_sq_ = p_hear_range * p_hear_range;
	fx_kept_.clear();
	fx_buckets_.clear();
}

int SfxNative::fx_scan_push_machine(int64_t p_unit, float p_x, float p_y, int p_proto_id,
		bool p_working, bool p_playing, int p_cap) {
	const float dx = p_x - fx_focus_x_;
	const float dy = p_y - fx_focus_y_;
	if (std::abs(dx) > fx_smoke_range_ || std::abs(dy) > fx_smoke_range_) {
		return 0;
	}
	const float d2 = dx * dx + dy * dy;
	if (d2 >= fx_hear_sq_) {
		return 1; // in smoke range, outside hearing
	}
	if (p_playing) {
		fx_kept_.push_back(p_unit);
		return 2;
	}
	const uint64_t bkey = (static_cast<uint64_t>(static_cast<uint32_t>(p_proto_id)) << 1) | (p_working ? 1ULL : 0ULL);
	std::vector<MachineCand> &arr = fx_buckets_[bkey];
	if (static_cast<int>(arr.size()) < p_cap) {
		arr.push_back(MachineCand{d2, p_unit});
	} else if (!arr.empty()) {
		size_t worst_i = 0;
		float worst_d2 = arr[0].d2;
		for (size_t j = 1; j < arr.size(); ++j) {
			if (arr[j].d2 > worst_d2) {
				worst_d2 = arr[j].d2;
				worst_i = j;
			}
		}
		if (d2 < worst_d2) {
			arr[worst_i] = MachineCand{d2, p_unit};
		}
	}
	return 2;
}

PackedInt64Array SfxNative::fx_scan_get_kept() const {
	PackedInt64Array out;
	out.resize(static_cast<int64_t>(fx_kept_.size()));
	if (!fx_kept_.empty()) {
		std::copy(fx_kept_.begin(), fx_kept_.end(), out.ptrw());
	}
	return out;
}

PackedInt64Array SfxNative::fx_scan_get_bucketed() const {
	size_t total = 0;
	for (const auto &kv : fx_buckets_) {
		total += kv.second.size();
	}
	PackedInt64Array out;
	out.resize(static_cast<int64_t>(total));
	int64_t k = 0;
	for (const auto &kv : fx_buckets_) {
		for (const MachineCand &c : kv.second) {
			out.set(k++, c.unit);
		}
	}
	return out;
}

void SfxNative::fx_scan_clear() {
	fx_kept_.clear();
	fx_buckets_.clear();
}

// --- fx.gd tracked mover spatial scanner --------------------------------------------------------

void SfxNative::mover_track(int64_t p_unit, int p_proto_id, float p_x, float p_y, int64_t p_now_msec) {
	auto it = movers_.find(p_unit);
	if (it == movers_.end()) {
		TrackedMover m;
		m.proto_id = p_proto_id;
		m.x = p_x;
		m.y = p_y;
		m.scan_x = p_x;
		m.scan_y = p_y;
		m.speed = 0.0f;
		m.seen_msec = p_now_msec;
		movers_.emplace(p_unit, m);
	} else {
		it->second.proto_id = p_proto_id;
		it->second.x = p_x;
		it->second.y = p_y;
		it->second.seen_msec = p_now_msec;
	}
}

void SfxNative::mover_clear() {
	movers_.clear();
	mover_pruned_.resize(0);
	mover_active_units_.resize(0);
	mover_active_protos_.resize(0);
	mover_active_data_.resize(0);
}

int SfxNative::mover_scan(float p_focus_x, float p_focus_y, float p_hearing, float p_biter_range,
		int64_t p_stale_msec, float p_elapsed) {
	mover_pruned_.resize(0);
	mover_active_units_.resize(0);
	mover_active_protos_.resize(0);
	mover_active_data_.resize(0);
	if (movers_.empty()) {
		return 0;
	}
	const float inv_elapsed = p_elapsed > 0.0001f ? (1.0f / p_elapsed) : 1000.0f;
	const float hear_sq = p_hearing * p_hearing;
	const float biter_sq = p_biter_range * p_biter_range;

	int active = 0;
	for (auto it = movers_.begin(); it != movers_.end();) {
		TrackedMover &m = it->second;
		if (m.seen_msec < p_stale_msec) {
			mover_pruned_.push_back(it->first);
			it = movers_.erase(it);
			continue;
		}
		const float mdx = m.x - m.scan_x;
		const float mdy = m.y - m.scan_y;
		const float inst_spd = std::sqrt(mdx * mdx + mdy * mdy) * inv_elapsed;
		m.speed = m.speed + (inst_spd - m.speed) * 0.6f;
		m.scan_x = m.x;
		m.scan_y = m.y;

		const float fx = m.x - p_focus_x;
		const float fy = m.y - p_focus_y;
		const float d_sq = fx * fx + fy * fy;
		if (d_sq <= hear_sq) {
			mover_active_units_.push_back(it->first);
			mover_active_protos_.push_back(m.proto_id);
			const int64_t off = static_cast<int64_t>(active) * 4;
			mover_active_data_.resize(off + 4);
			mover_active_data_.set(off + 0, m.x);
			mover_active_data_.set(off + 1, m.y);
			mover_active_data_.set(off + 2, m.speed);
			mover_active_data_.set(off + 3, d_sq < biter_sq ? 1.0f : 0.0f);
			active += 1;
		}
		++it;
	}
	return active;
}

void SfxNative::_bind_methods() {
	ClassDB::bind_static_method("SfxNative", D_METHOD("curve_id_from_string", "curve"), &SfxNative::curve_id_from_string);

	// Per-voice API (HEAD / sfx_native_test)
	ClassDB::bind_method(D_METHOD("gain", "pos", "ear_origin", "here", "spatial", "zoom_height", "reach", "curve"), &SfxNative::gain);
	ClassDB::bind_method(D_METHOD("filter_db", "pos", "ear", "heard"), &SfxNative::filter_db);
	ClassDB::bind_method(D_METHOD("voice", "pos", "vel", "scale", "reach", "curve", "ear", "here", "listener_vel", "zoom_height", "spatial"),
			&SfxNative::voice);
	ClassDB::bind_method(D_METHOD("playing", "players"), &SfxNative::playing);

	// Curve-id math API
	ClassDB::bind_method(D_METHOD("distance_gain", "pos", "here", "zoom_height", "reach", "curve_id"), &SfxNative::distance_gain);
	ClassDB::bind_method(D_METHOD("spatial_gain", "pos", "ear_origin", "reach", "curve_id"), &SfxNative::spatial_gain);
	ClassDB::bind_method(D_METHOD("doppler", "pos", "vel", "ear_origin", "listener_vel"), &SfxNative::doppler);
	ClassDB::bind_method(D_METHOD("shape_filter_db", "pos", "ear", "heard"), &SfxNative::shape_filter_db);

	// Batch per-frame updates
	ClassDB::bind_method(D_METHOD("step_shots", "ear", "here", "zoom_height", "spatial_on",
								 "playing", "pos", "vol", "reach", "curve"),
			&SfxNative::step_shots);
	ClassDB::bind_method(D_METHOD("step_loops", "delta", "now_msec", "ear", "here", "listener_vel",
								 "zoom_height", "spatial_on", "active", "wanted", "gains", "volumes",
								 "fade_in", "fade_out", "reaches", "curves", "src", "vel", "seen_msec", "cur_pos"),
			&SfxNative::step_loops);

	// Loop source scoring & voice selection
	ClassDB::bind_method(D_METHOD("score_and_select_loops", "pos", "vol", "reach", "curve",
								 "group_ids", "per_group_limit", "playing", "own",
								 "ear", "here", "zoom_height", "spatial_on", "pool_on", "max_loops"),
			&SfxNative::score_and_select_loops);
	ClassDB::bind_method(D_METHOD("select_pool_voice", "bus_id", "priority", "loudness", "own", "now_msec",
								 "playing", "bus_ids", "priorities", "owns", "started", "lengths",
								 "volumes", "reaches", "curves", "pos", "budgets", "newest_wins_bus_id",
								 "ear", "here", "zoom_height", "spatial_on"),
			&SfxNative::select_pool_voice);
	ClassDB::bind_method(D_METHOD("select_shot_voice", "bus_id", "priority", "loudness",
								 "playing", "bus_ids", "priorities", "started", "volumes",
								 "reaches", "curves", "pos", "bus_limit", "newest_wins",
								 "ear", "here", "zoom_height", "spatial_on"),
			&SfxNative::select_shot_voice);
	ClassDB::bind_method(D_METHOD("check_aggregate", "key_hash", "max_count", "count_already_playing",
								 "progress_threshold", "remove", "volume_reduction_rate", "loudness",
								 "now_msec", "playing", "key_hashes", "owns", "started", "lengths",
								 "volumes", "reaches", "curves", "pos", "ear", "here", "zoom_height", "spatial_on"),
			&SfxNative::check_aggregate);

	// fx.gd scanners
	ClassDB::bind_method(D_METHOD("fx_scan_begin", "focus_x", "focus_y", "smoke_range", "hear_range"), &SfxNative::fx_scan_begin);
	ClassDB::bind_method(D_METHOD("fx_scan_push_machine", "unit", "x", "y", "proto_id", "working", "playing", "cap"),
			&SfxNative::fx_scan_push_machine);
	ClassDB::bind_method(D_METHOD("fx_scan_get_kept"), &SfxNative::fx_scan_get_kept);
	ClassDB::bind_method(D_METHOD("fx_scan_get_bucketed"), &SfxNative::fx_scan_get_bucketed);
	ClassDB::bind_method(D_METHOD("fx_scan_clear"), &SfxNative::fx_scan_clear);

	ClassDB::bind_method(D_METHOD("mover_track", "unit", "proto_id", "x", "y", "now_msec"), &SfxNative::mover_track);
	ClassDB::bind_method(D_METHOD("mover_clear"), &SfxNative::mover_clear);
	ClassDB::bind_method(D_METHOD("mover_scan", "focus_x", "focus_y", "hearing", "biter_range", "stale_msec", "elapsed"),
			&SfxNative::mover_scan);
	ClassDB::bind_method(D_METHOD("mover_get_pruned"), &SfxNative::mover_get_pruned);
	ClassDB::bind_method(D_METHOD("mover_get_active_units"), &SfxNative::mover_get_active_units);
	ClassDB::bind_method(D_METHOD("mover_get_active_protos"), &SfxNative::mover_get_active_protos);
	ClassDB::bind_method(D_METHOD("mover_get_active_data"), &SfxNative::mover_get_active_data);
}
