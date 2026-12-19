// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once
// CinematicCameraNative: high-throughput C++ kernels for the Cinematic Camera add-on
// (AVI 1.0 MJPEG container chunk/index synthesis, critically damped spring & smoothing math,
// centripetal Catmull-Rom path precomputation & arc-length binary search, and mover tracking math).

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_int64_array.hpp>
#include <godot_cpp/variant/packed_vector3_array.hpp>
#include <godot_cpp/variant/string.hpp>
#include <godot_cpp/variant/vector2.hpp>
#include <godot_cpp/variant/vector3.hpp>

#include <cstdint>
#include <vector>

namespace godot {

class CinematicCameraNative : public RefCounted {
	GDCLASS(CinematicCameraNative, RefCounted)

private:
	struct PathPoint {
		Vector3 pos;
		double yaw = 0.0;
		double pitch = 0.0;
		double fov = 60.0;
	};
	struct SampleKey {
		int seg = 0;
		double u = 0.0;
	};

	std::vector<PathPoint> path_points_;
	std::vector<double> path_lengths_;
	std::vector<SampleKey> path_keys_;
	double path_total_ = 0.0;
	bool path_loop_ = false;

	void get_ctrl(int p_seg, PathPoint (&r_ctrl)[4]) const;
	static Vector3 cr_position(const PathPoint (&p_c)[4], double p_u);
	static double cr_scalar(double p_a, double p_b, double p_c, double p_e, double p_u);

protected:
	static void _bind_methods();

public:
	// --- AVI 1.0 MJPEG container helpers ---
	PackedByteArray avi_header_bytes(int p_width, int p_height, int p_fps) const;
	PackedByteArray avi_frame_chunk(const PackedByteArray &p_jpeg) const;
	PackedByteArray avi_idx1_bytes(const PackedInt32Array &p_index_pairs) const;

	// --- Smoothing / spring / look-at math ---
	double smooth_blend(double p_rate, double p_delta) const;
	double smooth_ease_in_out(double p_t) const;
	double smooth_ramp_distance(double p_t, double p_speed, double p_ramp) const;
	Vector2 smooth_ramped_move(double p_t, double p_length, double p_speed, double p_ramp) const;
	Array spring_step(const Vector3 &p_value, const Vector3 &p_velocity, bool p_started,
			const Vector3 &p_goal, double p_omega, double p_delta) const;
	Array pose_look_at(const Vector3 &p_pos, const Vector3 &p_at) const;

	// --- Centripetal Catmull-Rom path precomputation & arc-length sampling ---
	void path_clear();
	double path_build(const PackedVector3Array &p_pos, const PackedFloat32Array &p_yaw,
			const PackedFloat32Array &p_pitch, const PackedFloat32Array &p_fov, bool p_loop,
			int p_samples = 48);
	double path_total() const { return path_total_; }
	Array path_step_distance(double p_t, double p_speed, double p_ramp, bool p_loop) const;
	Dictionary path_sample_s(double p_s) const;

	// --- Tracking math & group clustering ---
	int track_nearest_idx(const PackedVector3Array &p_points, const Vector3 &p_at, double p_reach) const;
	Dictionary track_group_center(const PackedVector3Array &p_movers, const Vector3 &p_target, double p_reach,
			const Vector3 &p_target_vel, double p_heading) const;
	Array track_candidates_biters(const PackedInt64Array &p_units, const PackedVector3Array &p_positions,
			double p_group_reach) const;
	Dictionary track_solve_goal(const Vector3 &p_pos, const Vector3 &p_forward, const Vector3 &p_nose,
			double p_length, const String &p_placement, const Vector3 &p_fixed_spot, const String &p_kind,
			const Vector3 &p_target, const Vector3 &p_target_vel, double p_heading, double p_delta) const;
};

} // namespace godot
