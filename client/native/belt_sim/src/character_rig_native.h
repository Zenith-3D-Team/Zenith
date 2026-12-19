// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once
// CharacterRigNative: native engine for character_pose.gd (16-bone Wube rig FK),
// character_anim.gd (skeleton state machine, 2-bone leg IK, Hermite swing curves, add-on layer),
// avatar.gd (sample ring interpolation, angled-walk smoothing, flashlight cone/mask, jetpack math),
// and camera_rig.gd (spring/zoom/orbit/follow, ground-clearance pitch/back bisection, modifier math).

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/basis.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_float64_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_string_array.hpp>
#include <godot_cpp/variant/packed_vector2_array.hpp>
#include <godot_cpp/variant/packed_vector3_array.hpp>
#include <godot_cpp/variant/string.hpp>
#include <godot_cpp/variant/string_name.hpp>
#include <godot_cpp/variant/transform3d.hpp>
#include <godot_cpp/variant/typed_array.hpp>
#include <godot_cpp/variant/vector2.hpp>
#include <godot_cpp/variant/vector3.hpp>
#include <godot_cpp/variant/vector4.hpp>

#include <cstdint>
#include <string>
#include <unordered_map>
#include <vector>

namespace godot {

class CharacterRigNative : public RefCounted {
	GDCLASS(CharacterRigNative, RefCounted)

public:
	static constexpr int MAX_SHADER_BONES = 16;

	enum AirState {
		AIR_GROUND = 0,
		AIR_TAKE_OFF = 1,
		AIR_IN_AIR = 2,
		AIR_LANDING = 3,
	};

private:
	// --- 16-bone Wube rig FK (character_pose.gd) ---
	struct BoneDef {
		String name;
		int parent = -1;
		Vector3 head;
		Vector3 tail;
		bool has_joint_limit = false;
		Vector3 joint_min;
		Vector3 joint_max;
	};
	std::vector<BoneDef> bones;
	std::unordered_map<std::string, int> bone_index;
	std::vector<Vector3> bone_turns;
	std::vector<Transform3D> bone_skins;
	Vector3 root_offset;
	Basis body_turn;
	Vector3 body_pivot;

	// Cached standard bone indices (-1 when not in rig)
	int idx_root = -1;
	int idx_spine = -1;
	int idx_head = -1;
	int idx_upper_arm_r = -1;
	int idx_upper_arm_l = -1;
	int idx_forearm_r = -1;
	int idx_forearm_l = -1;
	int idx_thigh_r = -1;
	int idx_thigh_l = -1;
	int idx_shin_r = -1;
	int idx_shin_l = -1;

	// Cached leg geometry from rig
	bool geo_valid = false;
	double geo_l1 = 0.35;
	double geo_l2 = 0.39;
	double geo_a_tr = 0.0;
	double geo_a_sr = 0.0;
	double geo_a_tl = 0.0;
	double geo_a_sl = 0.0;
	double geo_hip = 0.82;
	double geo_foot = 0.08;

	// --- CharacterAnim state machine (character_anim.gd) ---
	bool anim_running = false;
	bool anim_mining = false;
	bool anim_aiming = false;
	bool anim_firing = false;
	double anim_aim_twist = 0.0;
	bool anim_dead = false;
	bool anim_mech = false;
	Vector3 anim_extra_offset;
	bool anim_flying = false;
	double anim_flight_height = 0.0;
	bool anim_descending = false;

	bool out_pickaxe_shown = false;
	bool out_gun_shown = false;
	int out_footfalls = 0;
	bool out_right_foot = true;
	bool out_mine_strike_hit = false;
	double out_thrust = 0.0;
	int out_air_state = AIR_GROUND;

	double st_t = 0.0;
	double st_run_phase = 0.0;
	double st_mine_clock = 0.0;
	double st_combat = 0.0;
	double st_fall = 0.0;
	double st_w_run = 0.0;
	double st_w_mine = 0.0;
	double st_w_aim = 0.0;
	double st_w_ready = 0.0;
	double st_twist = 0.0;
	double st_recoil = 0.0;
	double st_kick = 1.0;
	bool st_kicked = false;
	double st_speed = 0.0;
	double st_accel = 0.0;
	double st_gait = 0.0;
	double st_phase_rate = 0.0;
	bool st_was_running = false;
	double st_settle = 0.0;
	double st_duty = 0.2;
	double st_air_t = 0.0;
	double st_lift = 0.0;

	struct PoseLayerEntry {
		int bone = -1;
		Vector3 turn;
		double weight = 0.0;
		bool replace = false;
	};
	std::vector<PoseLayerEntry> pose_layer;

	// --- Avatar interpolation & angled-walk smoothing (avatar.gd) ---
	struct SamplePoint {
		double k = 0.0;
		Vector3 spot;
		double angle = -1.0;
	};
	std::vector<SamplePoint> av_samples;
	double av_drawn_angle = -1.0;
	Vector3 av_offset;
	Vector3 av_last_goal;
	bool av_smooth_set = false;
	double av_line_yaw = 0.0;
	bool av_has_line_yaw = false;
	double av_line_tick = -1.0;

	// --- GroundHeight field copy (camera_rig.gd) ---
	struct Field {
		PackedByteArray data;
		int64_t channels = 1;
		double ox = 0.0;
		double oz = 0.0;
		double step = 1.0;
		int64_t sx = 0;
		int64_t sz = 0;
		bool ok = false;
	};
	Field gh_field;
	Field gh_prev;
	bool gh_on = false;
	double gh_mix = 1.0;
	static double sample_field_in(const Field &p_f, double p_x, double p_z);
	double ground_at_internal(double p_x, double p_z) const;

	// --- CameraRig follow/clearance/zoom state (camera_rig.gd) ---
	double cam_ground_pitch = 0.0;
	double cam_ground_back = 0.0;
	Vector3 cam_last_goal = Vector3(1e30f, 1e30f, 1e30f);
	bool cam_has_last_goal = false;
	double cam_goal_y = 0.0;
	Vector3 cam_glide;
	Vector3 cam_zoom_shift;
	Vector3 cam_zoom_shift_goal;
	Vector3 cam_zoom_shift_from = Vector3(1e30f, 1e30f, 1e30f);
	bool cam_has_zoom_from = false;

	// Outputs of camera_step()
	Vector3 cam_out_global_pos;
	Transform3D cam_out_local_xform;
	Transform3D cam_out_base_xform;
	double cam_out_yaw = 45.0;
	double cam_out_pitch = 50.0;
	double cam_out_distance = 30.0;
	double cam_out_settle_pitch = 0.0;
	bool cam_out_has_settle_pitch = false;
	double cam_out_fov = 35.0;
	double cam_out_ortho_size = 19.5;
	bool cam_out_use_ortho = false;
	bool cam_out_mod_shown = false;

	// Member StringNames (avoid function-local static StringName)
	StringName sn_data;
	StringName sn_gain;
	StringName sn_pos;
	StringName sn_rot_y;
	StringName sn_clear_zoom;
	StringName sn_move;
	StringName sn_shift_goal;
	StringName sn_shift_from;
	StringName sn_has_hit;

	void cache_bone_indices();
	void ensure_geometry();
	double loop_length() const;
	void air_step(double p_delta);
	void settle_phase(double p_delta);
	void apply_idle(double p_body, double p_upper);
	void apply_run(double p_w, double p_upper);
	void apply_fly();
	void apply_crouch(double p_c, double p_w);
	void apply_mine(double p_w, double p_legs);
	void apply_gun(double p_w, bool p_aimed);
	void apply_die(double p_k);
	void apply_mech_idle(double p_body, double p_upper);
	void apply_mech_mine(double p_w, double p_legs);
	void apply_mech_gun(double p_aim, double p_ready);
	void apply_pose_layer(double p_k);

	struct GaitData {
		double g = 1.0;
		double duty = 0.2;
		double stride = 0.6;
		double centre = 0.04;
		double drop = 0.0;
		double hip = 0.82;
		double foot = 0.08;
		double l1 = 0.35;
		double l2 = 0.39;
		Vector2 td;
		Vector2 off;
		double thigh_keys[4][2];
		double bend_keys[5][2];
	};
	GaitData build_gait() const;
	Vector2 gait_bounce(const GaitData &p_q, double p_u) const;
	Vector2 gait_leg(const GaitData &p_q, double p_u, double p_body_y) const;
	double gait_body_y(const GaitData &p_q, double p_u) const;

	bool cam_clear_at(const Vector3 &p_global_pos, const Vector3 &p_body, double p_yaw, double p_dist, double p_pitch) const;
	double cam_pitch_needed(const Vector3 &p_global_pos, const Vector3 &p_body, double p_yaw, double p_dist, double p_pitch) const;
	bool cam_near_clear(const Vector3 &p_global_pos, double p_yaw, double p_pitch, double p_dist, double p_near,
			const Vector2 &p_vp_size, double p_back, bool p_ground_on) const;
	double cam_back_needed(const Vector3 &p_global_pos, double p_yaw, double p_pitch, double p_dist, double p_near,
			const Vector2 &p_vp_size, bool p_ground_on) const;

protected:
	static void _bind_methods();

public:
	CharacterRigNative();

	// --- CharacterPose API ---
	bool pose_setup(const PackedStringArray &p_names, const PackedInt32Array &p_parents,
			const PackedVector3Array &p_heads, const PackedVector3Array &p_tails);
	void pose_clear();
	void pose_add(int p_idx, const Vector3 &p_turn, double p_amount = 1.0);
	void pose_add_name(const String &p_name, const Vector3 &p_turn, double p_amount = 1.0);
	void pose_set_root(const Vector3 &p_root_offset, const Basis &p_body_turn, const Vector3 &p_body_pivot);
	void pose_compute();
	TypedArray<Vector4> pose_rows() const;
	Vector3 pose_point(int p_idx, const Vector3 &p_rest) const;
	Transform3D pose_frame(int p_idx, const Transform3D &p_rest) const;
	Vector3 pose_head_of(int p_idx) const;
	Vector3 pose_tail_of(int p_idx) const;
	int pose_bone_index(const String &p_name) const;
	int pose_bone_count() const { return (int)bones.size(); }
	PackedVector3Array pose_turns() const;
	void pose_set_turns(const PackedVector3Array &p_turns);
	Array pose_skins() const;

	// --- CharacterAnim API ---
	void set_anim_inputs(bool p_running, bool p_mining, bool p_aiming, bool p_firing,
			double p_aim_twist, bool p_dead, bool p_mech, const Vector3 &p_extra_offset,
			bool p_flying, double p_flight_height, bool p_descending);
	void set_pose_layer(const PackedInt32Array &p_bones, const PackedVector3Array &p_turns,
			const PackedFloat32Array &p_weights, const PackedByteArray &p_replace);
	void anim_kick(double p_strength = 1.0);
	TypedArray<Vector4> anim_step(double p_delta, double p_distance);

	bool get_pickaxe_shown() const { return out_pickaxe_shown; }
	bool get_gun_shown() const { return out_gun_shown; }
	int get_footfalls() const { return out_footfalls; }
	bool get_right_foot() const { return out_right_foot; }
	bool get_mine_strike_hit() const { return out_mine_strike_hit; }
	void set_mine_strike_hit(bool p_v) { out_mine_strike_hit = p_v; }
	double get_thrust() const { return out_thrust; }
	int get_air_state() const { return out_air_state; }
	double get_run_phase() const { return st_run_phase; }
	void set_run_phase(double p_v) { st_run_phase = p_v; }
	double get_fall() const { return st_fall; }
	void set_fall(double p_v) { st_fall = p_v; }
	void set_weights(double p_run, double p_mine, double p_aim, double p_ready) {
		st_w_run = p_run;
		st_w_mine = p_mine;
		st_w_aim = p_aim;
		st_w_ready = p_ready;
	}
	double drawn_lift() const { return anim_flight_height * st_lift; }
	double air_weight() const;
	Vector3 get_root_offset() const { return root_offset; }
	Basis get_body_turn() const { return body_turn; }
	Vector3 get_body_pivot() const { return body_pivot; }
	double get_w_run() const { return st_w_run; }
	double get_w_mine() const { return st_w_mine; }
	double get_w_aim() const { return st_w_aim; }
	double get_w_ready() const { return st_w_ready; }
	double get_speed() const { return st_speed; }
	double get_air_t() const { return st_air_t; }
	double get_duty() const { return st_duty; }
	double get_gait() const { return st_gait; }
	void set_gait(double p_v) { st_gait = p_v; }
	double get_loop_length() const { return loop_length(); }

	static Vector2 leg_ik(double p_l1, double p_l2, double p_x, double p_y);
	static double hermite_curve(const PackedVector2Array &p_keys, double p_s);

	// --- Avatar API ---
	void avatar_snap(const Vector3 &p_pos);
	// Returns: -1 cleared (k < 0), 0 updated last, 1 appended, 2 game went back (reset clock).
	int avatar_sample(double p_k, const Vector3 &p_at, double p_angle);
	int avatar_sample_count() const { return (int)av_samples.size(); }
	Vector3 avatar_drawn_target(double p_drawn_tick, const Vector3 &p_target);
	Vector3 avatar_along_line(const Vector3 &p_goal, double p_delta);
	double avatar_drawn_speed(double p_drawn_tick, const Vector3 &p_facing) const;
	// Combined per-frame position + yaw step; returns [x, y, z, rot_y].
	PackedFloat64Array avatar_follow_step(const Vector3 &p_pos, double p_rot_y, double p_delta,
			double p_drawn_tick, const Vector3 &p_target, bool p_firing, bool p_has_aim_target,
			const Vector3 &p_aim_target, bool p_walking, double p_yaw_goal);
	double avatar_facing_yaw(bool p_has_a, double p_a_val, int p_d_val, double p_k, bool p_walking);
	void avatar_clear_line_yaw();
	static double avatar_body_yaw(bool p_firing, bool p_has_aim_target, const Vector3 &p_aim_target,
			const Vector3 &p_pos, double p_yaw_goal, bool p_walking);
	static Vector3 avatar_cap_lift(const Vector3 &p_v);
	static Vector3 avatar_own_frame(const Vector3 &p_v, double p_rot_y);
	static double avatar_step_onto_ease(double p_stand, double p_goal, double p_delta);
	static double avatar_aim_flashlight_yaw(const Vector3 &p_cam_ahead, double p_global_rot_y);
	static Vector2 avatar_beam_uv(const Vector3 &p_p);
	static double avatar_beam_spot_light(const Vector3 &p_p, const Vector3 &p_normal);
	static PackedByteArray avatar_cone_picture_pixels(int p_side);
	static double avatar_cone_at(const PackedByteArray &p_data, int p_side, double p_ahead, double p_across);
	Dictionary avatar_beam_mask_pixels(const PackedByteArray &p_data, int p_side, int p_mask_size) const;
	// Returns 12 floats: [rx,ry,rz, fl_r_y,fl_r_scale, lx,ly,lz, fl_l_y,fl_l_scale, emit_flag, vis_flag]
	PackedFloat32Array avatar_jets_compute(const Transform3D &p_global_xform, double p_lift, double p_burn,
			bool p_first_person, int64_t p_ticks_msec) const;

	// --- CameraRig API ---
	void set_field(const Array &p_state);
	void set_field_mix(double p_mix) { gh_mix = p_mix; }
	double ground_at(double p_x, double p_z) const { return ground_at_internal(p_x, p_z); }
	void camera_reset_ground();
	void camera_snap(const Vector3 &p_global_pos, bool p_focus_fix, bool p_in_cinematic);
	void camera_clear_zoom_shift();
	Dictionary camera_zoom_toward(const Vector3 &p_global_pos, const Vector3 &p_ray_orig, const Vector3 &p_ray_dir,
			double p_before, double p_ratio, bool p_in_remote, double p_dist_now, double p_dist_goal,
			const Vector3 &p_target_pos);
	void camera_step(double p_delta, bool p_target_valid, const Vector3 &p_target_pos,
			const Vector3 &p_target_lifted, double p_view_lift, bool p_has_target_lift,
			bool p_in_cinematic, bool p_in_remote, bool p_first_person,
			bool p_ortho, bool p_remote_ortho, bool p_fp_ortho,
			bool p_focus_fix, bool p_follow_hills, bool p_ground_on, double p_ground_mix,
			double p_yaw_deg, double p_yaw_goal, double p_pitch_deg, double p_cine_pitch,
			double p_settle_pitch, bool p_has_settle_pitch, double p_dist, double p_dist_goal,
			double p_look_yaw, double p_look_pitch, const Vector2 &p_vp_size, double p_cam_near,
			bool p_mod_on, bool p_mod_shown, const Vector3 &p_mod_offset, const Vector3 &p_mod_turn,
			double p_mod_fov, bool p_vr_active, bool p_zoom_same_target, const Vector3 &p_global_pos);

	Vector3 get_cam_global_pos() const { return cam_out_global_pos; }
	Transform3D get_cam_local_xform() const { return cam_out_local_xform; }
	Transform3D get_cam_base_xform() const { return cam_out_base_xform; }
	double get_cam_yaw() const { return cam_out_yaw; }
	double get_cam_pitch() const { return cam_out_pitch; }
	double get_cam_distance() const { return cam_out_distance; }
	double get_cam_settle_pitch() const { return cam_out_settle_pitch; }
	bool get_cam_has_settle_pitch() const { return cam_out_has_settle_pitch; }
	double get_cam_fov() const { return cam_out_fov; }
	double get_cam_ortho_size() const { return cam_out_ortho_size; }
	bool get_cam_use_ortho() const { return cam_out_use_ortho; }
	bool get_cam_mod_shown() const { return cam_out_mod_shown; }
	double get_cam_shown_pitch() const;
	Vector3 get_cam_zoom_shift() const { return cam_zoom_shift; }
	double get_cam_ground_pitch() const { return cam_ground_pitch; }
	double get_cam_ground_back() const { return cam_ground_back; }

	Transform3D camera_own_view(bool p_target_valid, const Vector3 &p_target_pos, const Vector3 &p_target_lifted,
			double p_view_lift, bool p_has_target_lift, bool p_in_remote, bool p_first_person,
			bool p_focus_fix, double p_look_yaw, double p_look_pitch, double p_yaw_goal,
			double p_pitch_deg, double p_dist_goal, const Vector3 &p_global_pos) const;
	static Vector3 camera_ground_forward(const Basis &p_basis);
	static Vector3 camera_ground_right(const Basis &p_basis);
	static double camera_factorio_distance(double p_viewport_h);
};

} // namespace godot
