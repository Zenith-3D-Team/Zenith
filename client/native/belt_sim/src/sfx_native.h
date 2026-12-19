#pragma once
// SPDX-License-Identifier: GPL-3.0-or-later
// SfxNative: C++17 hot-loop acceleration for sfx.gd and fx.gd.
// Owns:
// - Distance attenuation (Factorio curves + spatial 3D inverse-distance, exact double-precision parity)
// - Air absorption / rear head-shadow LPF dB math & Doppler pitch math
// - Per-voice helpers (gain, filter_db, doppler, voice, playing) and batch per-frame updates (step_shots, step_loops)
// - Loop source scoring & per-group cap selection + one-shot voice pool / aggregation selection
// - fx.gd top-K spatial machine scanner & tracked mover spatial filter

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_float64_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_int64_array.hpp>
#include <godot_cpp/variant/packed_vector3_array.hpp>
#include <godot_cpp/variant/string.hpp>
#include <godot_cpp/variant/transform3d.hpp>
#include <godot_cpp/variant/vector3.hpp>

#include <cstdint>
#include <unordered_map>
#include <vector>

namespace godot {

class SfxNative : public RefCounted {
	GDCLASS(SfxNative, RefCounted)

public:
	enum CurveId {
		CURVE_DEFAULT = 0,
		CURVE_NONE = 1,
		CURVE_EXPONENTIAL = 2,
		CURVE_LOGARITHMIC = 3,
		CURVE_COSINE = 4,
		CURVE_S = 5,
	};

	static constexpr double AUDIBLE_DISTANCE = 40.0;
	static constexpr double SPATIAL_REF = 5.0;
	static constexpr double SPATIAL_RANGE = 1.25;
	static constexpr double SHELF_HZ = 3000.0;
	static constexpr double AIR_DB_PER_TILE = 0.3;
	static constexpr double AIR_MAX_DB = 18.0;
	static constexpr double REAR_DB = 5.0;
	static constexpr double SPEED_OF_SOUND = 343.0;
	static constexpr double DOPPLER_MIN = 0.75;
	static constexpr double DOPPLER_MAX = 1.35;
	static constexpr double KEEP_BONUS = 1.4;

private:
	// fx.gd top-K machine scanner
	struct MachineCand {
		float d2 = 0.0f;
		int64_t unit = 0;
	};
	float fx_focus_x_ = 0.0f;
	float fx_focus_y_ = 0.0f;
	float fx_smoke_range_ = 45.0f;
	float fx_hear_sq_ = 1600.0f;
	std::vector<int64_t> fx_kept_;
	std::unordered_map<uint64_t, std::vector<MachineCand>> fx_buckets_;

	// fx.gd tracked mover scanner
	struct TrackedMover {
		int32_t proto_id = 0;
		float x = 0.0f;
		float y = 0.0f;
		float scan_x = 0.0f;
		float scan_y = 0.0f;
		float speed = 0.0f;
		int64_t seen_msec = 0;
	};
	std::unordered_map<int64_t, TrackedMover> movers_;
	PackedInt64Array mover_pruned_;
	PackedInt64Array mover_active_units_;
	PackedInt32Array mover_active_protos_;
	PackedFloat32Array mover_active_data_; // [x, y, speed, in_biter_range]

protected:
	static void _bind_methods();

public:
	static int curve_id_from_string(const String &p_curve);

	// Exact double-precision hearing math helpers (shared by per-voice & batch APIs)
	static double gain_of(const Vector3 &pos, const Vector3 &ear_origin, const Vector3 &here, bool spatial,
			double zoom_height, double reach, const String &curve);
	static double gain_of_id(const Vector3 &pos, const Vector3 &ear_origin, const Vector3 &here, bool spatial,
			double zoom_height, double reach, int curve_id);
	static double filter_of(const Vector3 &pos, const Transform3D &ear, double heard);
	static double doppler_of(const Vector3 &pos, const Vector3 &vel, const Vector3 &ear_origin, const Vector3 &listener_vel);

	// Per-voice API (HEAD / sfx_native_test compatibility)
	double gain(const Vector3 &pos, const Vector3 &ear_origin, const Vector3 &here, bool spatial, double zoom_height,
			double reach, const String &curve) const;
	double filter_db(const Vector3 &pos, const Transform3D &ear, double heard) const;
	Vector3 voice(const Vector3 &pos, const Vector3 &vel, double scale, double reach, const String &curve,
			const Transform3D &ear, const Vector3 &here, const Vector3 &listener_vel, double zoom_height, bool spatial) const;
	PackedInt32Array playing(const Array &players) const;

	// Curve-id math API (weapon_sfx_native_test & batch helpers)
	double distance_gain(const Vector3 &p_pos, const Vector3 &p_here, double p_zoom_height,
			double p_reach, int p_curve_id) const;
	double spatial_gain(const Vector3 &p_pos, const Vector3 &p_ear_origin,
			double p_reach, int p_curve_id) const;
	double doppler(const Vector3 &p_pos, const Vector3 &p_vel,
			const Vector3 &p_ear_origin, const Vector3 &p_listener_vel) const;
	double shape_filter_db(const Vector3 &p_pos, const Transform3D &p_ear, double p_heard) const;

	// Batch per-frame updates for sfx.gd _process
	PackedFloat32Array step_shots(const Transform3D &p_ear, const Vector3 &p_here,
			double p_zoom_height, bool p_spatial_on, const PackedByteArray &p_playing,
			const PackedVector3Array &p_pos, const PackedFloat32Array &p_vol,
			const PackedFloat32Array &p_reach, const PackedInt32Array &p_curve) const;

	PackedFloat64Array step_loops(double p_delta, int64_t p_now_msec, const Transform3D &p_ear,
			const Vector3 &p_here, const Vector3 &p_listener_vel, double p_zoom_height, bool p_spatial_on,
			const PackedByteArray &p_active, const PackedByteArray &p_wanted,
			const PackedFloat64Array &p_gains, const PackedFloat64Array &p_volumes,
			const PackedFloat64Array &p_fade_in, const PackedFloat64Array &p_fade_out,
			const PackedFloat64Array &p_reaches, const PackedInt32Array &p_curves,
			const PackedVector3Array &p_src, const PackedVector3Array &p_vel,
			const PackedInt64Array &p_seen_msec, const PackedVector3Array &p_cur_pos) const;

	// Loop source scoring & selection (set_loops)
	PackedInt32Array score_and_select_loops(const PackedVector3Array &p_pos, const PackedFloat32Array &p_vol,
			const PackedFloat32Array &p_reach, const PackedInt32Array &p_curve,
			const PackedInt32Array &p_group_ids, const PackedInt32Array &p_per_group_limit,
			const PackedByteArray &p_playing, const PackedByteArray &p_own,
			const Transform3D &p_ear, const Vector3 &p_here, double p_zoom_height,
			bool p_spatial_on, bool p_pool_on, int p_max_loops) const;

	// One-shot voice selection (_pool_voice & _shot_voice)
	int select_pool_voice(int p_bus_id, int p_priority, double p_loudness, bool p_own, int64_t p_now_msec,
			const PackedByteArray &p_playing, const PackedInt32Array &p_bus_ids,
			const PackedInt32Array &p_priorities, const PackedByteArray &p_owns,
			const PackedInt64Array &p_started, const PackedFloat32Array &p_lengths,
			const PackedFloat32Array &p_volumes, const PackedFloat32Array &p_reaches,
			const PackedInt32Array &p_curves, const PackedVector3Array &p_pos,
			const PackedInt32Array &p_budgets, int p_newest_wins_bus_id,
			const Transform3D &p_ear, const Vector3 &p_here, double p_zoom_height, bool p_spatial_on) const;

	int select_shot_voice(int p_bus_id, int p_priority, double p_loudness,
			const PackedByteArray &p_playing, const PackedInt32Array &p_bus_ids,
			const PackedInt32Array &p_priorities, const PackedInt64Array &p_started,
			const PackedFloat32Array &p_volumes, const PackedFloat32Array &p_reaches,
			const PackedInt32Array &p_curves, const PackedVector3Array &p_pos,
			int p_bus_limit, bool p_newest_wins,
			const Transform3D &p_ear, const Vector3 &p_here, double p_zoom_height, bool p_spatial_on) const;

	PackedFloat32Array check_aggregate(int64_t p_key_hash, int p_max_count, bool p_count_already_playing,
			double p_progress_threshold, bool p_remove, double p_volume_reduction_rate,
			double p_loudness, int64_t p_now_msec, const PackedByteArray &p_playing,
			const PackedInt64Array &p_key_hashes, const PackedByteArray &p_owns,
			const PackedInt64Array &p_started, const PackedFloat32Array &p_lengths,
			const PackedFloat32Array &p_volumes, const PackedFloat32Array &p_reaches,
			const PackedInt32Array &p_curves, const PackedVector3Array &p_pos,
			const Transform3D &p_ear, const Vector3 &p_here, double p_zoom_height, bool p_spatial_on) const;

	// fx.gd top-K machine spatial scanner
	void fx_scan_begin(float p_focus_x, float p_focus_y, float p_smoke_range, float p_hear_range);
	int fx_scan_push_machine(int64_t p_unit, float p_x, float p_y, int p_proto_id,
			bool p_working, bool p_playing, int p_cap);
	PackedInt64Array fx_scan_get_kept() const;
	PackedInt64Array fx_scan_get_bucketed() const;
	void fx_scan_clear();

	// fx.gd mover spatial scanner
	void mover_track(int64_t p_unit, int p_proto_id, float p_x, float p_y, int64_t p_now_msec);
	void mover_clear();
	int mover_scan(float p_focus_x, float p_focus_y, float p_hearing, float p_biter_range,
			int64_t p_stale_msec, float p_elapsed);
	PackedInt64Array mover_get_pruned() const { return mover_pruned_; }
	PackedInt64Array mover_get_active_units() const { return mover_active_units_; }
	PackedInt32Array mover_get_active_protos() const { return mover_active_protos_; }
	PackedFloat32Array mover_get_active_data() const { return mover_active_data_; }
};

} // namespace godot
