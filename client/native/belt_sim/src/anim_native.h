#pragma once
// SPDX-License-Identifier: GPL-3.0-or-later
// AnimNative: C++ hot-path engine for world/anim.gd, world/turrets.gd, world/collectors.gd,
// and world/vehicle_anim.gd.
//
// Owns:
// - anim.gd: per-entity animation state (spin, glow, cycle, rock, bob, linear, strike, worms),
//   per-group custom-data & 16-float MultiMesh buffer packing, epoch migration, and sliced sweep.
// - turrets.gd: prototype configs, turret state store, batch head yaw/pitch/fold/recoil step,
//   and MultiMesh transform packing.
// - collectors.gd: asteroid collector Bezier arm kinematics, per-arm pose cache, and extra-arm /
//   group MultiMesh transform packing.
// - vehicle_anim.gd: tank track closed-loop contour & MultiMesh cleat packing, chassis spring
//   physics, and spidertron/pentapod leg stepping & 2-bone IK.

#include <godot_cpp/classes/multi_mesh.hpp>
#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/color.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_color_array.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_float64_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_int64_array.hpp>
#include <godot_cpp/variant/packed_vector2_array.hpp>
#include <godot_cpp/variant/packed_vector3_array.hpp>
#include <godot_cpp/variant/rid.hpp>
#include <godot_cpp/variant/string.hpp>
#include <godot_cpp/variant/transform3d.hpp>
#include <godot_cpp/variant/variant.hpp>
#include <godot_cpp/variant/vector2.hpp>
#include <godot_cpp/variant/vector3.hpp>
#include <godot_cpp/templates/hash_map.hpp>

#include <cstdint>
#include <string>
#include <unordered_map>
#include <vector>

namespace godot {

class AnimNative : public RefCounted {
	GDCLASS(AnimNative, RefCounted)

public:
	// anim.gd constants
	static constexpr int KIND_GLOW = 0;
	static constexpr int KIND_WORM = 1;
	static constexpr int KIND_TURRET = 2;
	static constexpr int KIND_COLLECTOR = 3;
	static constexpr int KIND_STILL = 4;
	static constexpr int KIND_TIMED = 5;
	static constexpr int KIND_LIT = 6;
	static constexpr int KIND_SWITCH = 7;
	static constexpr int KIND_HATCH = 8;
	static constexpr int KIND_ROBOPORT = 9;
	static constexpr int KIND_GATE = 10;

	static constexpr int STATE_REPORTED = 1;
	static constexpr int STATE_ARM = 2;
	static constexpr int STATE_HEAT = 3;

	static constexpr int SWITCHED_OFF = 5;
	static constexpr int SILO_OPENING = 2;
	static constexpr int SILO_RISING = 3;
	static constexpr int SILO_UP = 4;
	static constexpr int SILO_CLOSING = 5;

	static constexpr int GATE_CLOSED = 0;
	static constexpr int GATE_OPENING = 1;
	static constexpr int GATE_OPENED = 2;
	static constexpr int GATE_CLOSING = 3;

	static constexpr double SPIN_UP = 0.35;
	static constexpr double SPIN_DOWN = 0.9;
	static constexpr double GLOW_UP = 0.25;
	static constexpr double GLOW_DOWN = 0.9;
	static constexpr double EPOCH_SEC = 1800.0;
	static constexpr double STRIKE_RISE = 0.4;
	static constexpr double STRIKE_FADE = 2.5;
	static constexpr double STRIKE_GONE = 4.0;

	// collectors.gd part types
	static constexpr int COL_PART_HEAD = 0;
	static constexpr int COL_PART_CLAW_L = 1;
	static constexpr int COL_PART_CLAW_R = 2;
	static constexpr int COL_PART_LINK = 3;

private:
	// --- anim.gd state store ---
	struct MotionState {
		bool started = false;
		bool always = false;
		bool stateful = true;
		bool on = false;
		bool glowing = false;
		double at = 0.0;
		double speed = 0.0;
		double dist = 0.0;
		double glow = 0.0;
	};

	struct LinState {
		double at = 0.0;
		double amount = 0.0;
		bool open = false;
	};

	struct AnimEntityState {
		bool used = false;
		Variant key;
		uint32_t key_hash = 0;
		int32_t sweep_pos = -1;
		MotionState motion;
		bool has_rollers = false;
		MotionState rollers;
		std::unordered_map<std::string, LinState> lin;
		double strike_at = -1e9;
		bool has_target = false;
		bool target_val = false;
		double looked = -1e9;
		double activity = -1.0;
		double idle_timer = 0.0;
		double yaw = 0.0;
	};

	std::vector<AnimEntityState> anim_states_;
	std::vector<int32_t> free_anim_slots_;
	std::vector<int32_t> active_anim_slots_;
	std::unordered_map<int64_t, int32_t> anim_int_map_;
	HashMap<String, int32_t> anim_str_map_;
	std::unordered_map<int64_t, double> wounds_;
	int32_t native_sweep_idx_ = 0;

	int32_t get_or_create_anim_slot(const Variant &p_key);
	int32_t find_anim_slot(const Variant &p_key) const;
	void erase_anim_slot(int32_t slot);

	static double motion_speed_at(const MotionState &m, double t);
	static double motion_dist_at(const MotionState &m, double t);
	static double motion_glow_at(const MotionState &m, double t);
	static void motion_change(MotionState &m, double t, bool on_now, bool glowing_now);
	static bool motion_at_rest(const MotionState &m);
	static double lin_amount(const LinState &l, double rate, double phase, double t);

	Color write_anim_instance(int32_t slot, int kind, int64_t unit, uint8_t stateful_src,
			uint8_t hint_sg, bool has_part, const std::string &part_kind, double part_rate,
			double part_phase, bool always, bool roller, bool scatter, bool is_silo_door,
			int lit_mask, bool woundable, const Dictionary &working, const Dictionary &arm_working,
			const Dictionary &heat_working, const Dictionary &world_entities, const Dictionary &gd_wounds,
			double time, int epoch, int &writes_acc);

	// --- turrets.gd state store ---
	struct TurretCfg {
		double rot = 0.015;
		double prep = 0.08;
		double fold = 0.08;
		double cooldown = 6.0;
		bool omni = false;
		bool relative = false;
		bool vehicle = false;
		bool torso = false;
		bool is_artillery = false;
		double drop = 0.0;
		double back = 0.0;
		double squeeze = 1.0;
		double pitch = 0.0;
		double recoil_dist = 0.0;
		double recoil_time = 0.1;
	};

	struct TurretEntry {
		bool used = false;
		int64_t unit = 0;
		std::string name;
		TurretCfg cfg;
		bool cfg_set = false;
		bool vehicle = false;
		double yaw = 0.0;
		double goal = 0.0;
		bool seen = false;
		int gun = 1;
		double fold = 0.0;
		Vector3 target = Vector3(0.0f, 0.0f, 0.0f);
		double target_seen = -1000.0;
		double next_shot = 0.0;
		double since_shot = 100.0;
		int launcher = 0;
		Vector3 muzzle = Vector3(0.0f, 0.0f, 0.0f);
		Vector2 at = Vector2(1e20f, 1e20f);
		Vector3 forward = Vector3(0.0f, 0.0f, -1.0f);
		double heard = 0.0;
		int fired = 0;
		std::vector<double> shots;
	};

	std::unordered_map<std::string, TurretCfg> turret_cfgs_;
	std::unordered_map<int64_t, int32_t> turret_map_;
	std::vector<TurretEntry> turrets_;
	std::vector<int32_t> free_turret_slots_;

	int32_t get_or_create_turret(int64_t unit);
	int32_t find_turret(int64_t unit) const;
	uint8_t advance_turret_entry(TurretEntry &st, double delta, double clock, double base_turns);
	static Transform3D compute_turret_pose(double yaw, double fold, const Transform3D &pivot,
			const Transform3D &pivot_inv, const Vector3 &size, bool head_front_left,
			double drop, double back, double squeeze, double pitch, double recoil_dist,
			double recoil_time, double since_shot);

	// --- collectors.gd Bezier arm cache & extra packing ---
	struct CollectorArmCache {
		bool used = false;
		Transform3D key_base;
		Vector3 key_head = Vector3(1e20f, 1e20f, 1e20f);
		double key_open = -1.0;
		Vector3 p_head;
		double p_len = 0.0;
		Vector3 p_c1;
		Vector3 p_c2;
		Vector3 p_tangent = Vector3(0.0f, 0.0f, -1.0f);
		Vector3 world_tangent = Vector3(0.0f, 0.0f, -1.0f);
		Transform3D part_cache[27];
		uint8_t part_valid[27] = { 0 };
	};

	std::vector<CollectorArmCache> collector_arms_;
	std::vector<int32_t> free_collector_arms_;
	PackedFloat32Array collector_buf_;

	static int collector_part_slot(int part_type, int link_index);
	static void compute_collector_pose(const Transform3D &base, const Vector3 &head_world,
			Vector3 &out_head, double &out_len, Vector3 &out_c1, Vector3 &out_c2,
			Vector3 &out_tangent, Vector3 &out_world_tangent);
	static Transform3D eval_collector_part(const Vector3 &head, double length, const Vector3 &c1,
			const Vector3 &c2, const Vector3 &tangent, double open, int part_type, int link_index,
			const Transform3D &pivot, const Transform3D &pivot_inv);

	// --- vehicle_anim.gd tank contour & spidertron legs ---
	struct TrackSeg {
		bool is_line = true;
		double len = 0.0;
		Vector2 p0;
		Vector2 p1;
		double angle = 0.0;
		double cx = 0.0;
		double cy = 0.0;
		double r = 0.0;
		double a0 = 0.0;
		double a1 = 0.0;
	};

	bool track_contour_ready_ = false;
	std::vector<TrackSeg> track_segs_;
	double track_perim_ = 0.0;
	PackedFloat32Array track_buf_;

	void ensure_track_contour();
	Vector3 sample_track(double s);

	struct SpiderLeg {
		Vector3 hip0;
		Vector3 knee0;
		Vector3 foot0;
		Vector3 rest;
		int group = 1;
		double knee_rise = 1.25;
		Vector3 foot;
		Vector3 from;
		Vector3 to;
		double step = -1.0;
		uint64_t upper_id = 0;
		uint64_t lower_id = 0;
	};

	struct SpiderRig {
		bool used = false;
		double knee_at = 0.4;
		double step_size = 1.0;
		double size = 1.0;
		int stepping_group = 0;
		bool placed = false;
		std::vector<SpiderLeg> legs;
	};

	std::vector<SpiderRig> spider_rigs_;
	std::vector<int32_t> free_spider_rigs_;

protected:
	static void _bind_methods();

public:
	// --- anim.gd API ---
	void anim_reset();
	int anim_state_count() const;
	void anim_ensure_key(const Variant &p_key);
	void anim_set_wound(int64_t p_unit, double p_packed);
	void anim_clear_wounds();
	double anim_dist_at(const Variant &p_key, double p_time) const;
	Array anim_get_linear(const Variant &p_key, const String &p_part_kind, double p_time,
			double p_rate, double p_phase, bool p_apply, bool p_open);
	void anim_set_linear(const Variant &p_key, const String &p_part_kind, double p_at,
			double p_amount, bool p_open);
	void anim_set_strike(const Variant &p_key, double p_time);

	// Packs custom data (and upright bases if stride > 0) for all instances in a chunk group.
	// Returns [writes_done: int, updated_customs: PackedColorArray, updated_buf: PackedFloat32Array].
	Array anim_place_group(int p_kind, const Array &p_keys, const PackedInt64Array &p_units,
			const PackedByteArray &p_stateful, const PackedByteArray &p_hint_sg, const Array &p_bases,
			PackedColorArray p_customs, const Dictionary &p_working, const Dictionary &p_arm_working,
			const Dictionary &p_heat_working, const Dictionary &p_world_entities, const Dictionary &p_gd_wounds,
			bool p_has_part, const String &p_part_kind, double p_part_rate, double p_part_phase,
			bool p_always, bool p_roller, bool p_scatter, bool p_upright, bool p_is_silo_door,
			int p_lit_mask, bool p_woundable, double p_time, int p_epoch,
			const Ref<MultiMesh> &p_mm, PackedFloat32Array p_buf, int p_stride, int p_custom_off);

	// Writes custom data for selected instance indices (state_changed / strike).
	// Returns [writes_done: int, updated_customs: PackedColorArray, updated_buf: PackedFloat32Array].
	Array anim_write_indices(const PackedInt32Array &p_indices, int p_kind, const Array &p_keys,
			const PackedInt64Array &p_units, const PackedByteArray &p_stateful, const PackedByteArray &p_hint_sg,
			PackedColorArray p_customs, const Dictionary &p_working, const Dictionary &p_arm_working,
			const Dictionary &p_heat_working, const Dictionary &p_world_entities, const Dictionary &p_gd_wounds,
			bool p_has_part, const String &p_part_kind, double p_part_rate, double p_part_phase,
			bool p_always, bool p_roller, bool p_scatter, bool p_is_silo_door, int p_lit_mask,
			bool p_woundable, double p_time, int p_epoch, const Ref<MultiMesh> &p_mm,
			PackedFloat32Array p_buf, int p_stride, int p_custom_off);

	// Batch worm update for a chunk group. Returns updated customs.
	PackedColorArray anim_step_worms(const Array &p_keys, const PackedInt64Array &p_units,
			const Array &p_bases, Array p_drawn, PackedColorArray p_customs, const Ref<MultiMesh> &p_mm,
			const Vector2 &p_focus, double p_range1, double p_range2, double p_worm_override,
			double p_delta, bool p_attacks_reported, const Dictionary &p_attack_targets,
			const Dictionary &p_gd_wounds);

	// Batch gate update for a chunk group. Returns [writes_done, updated_customs].
	Array anim_step_gates(const Array &p_keys, const PackedInt64Array &p_units,
			const Array &p_bases, const PackedByteArray &p_stateful, PackedColorArray p_customs,
			const Ref<MultiMesh> &p_mm, const Dictionary &p_working, const String &p_part_kind,
			double p_part_rate, double p_part_phase, double p_time, int p_epoch,
			const Vector2 &p_me, bool p_gate_guess, bool p_do_look, const PackedByteArray &p_near_flags,
			bool p_woundable, const Dictionary &p_gd_wounds);

	// Batch roboport/chest hatch update for a chunk group. Returns [writes_done, updated_customs].
	Array anim_step_roboports(const Array &p_keys, const PackedInt64Array &p_units,
			const PackedByteArray &p_stateful, PackedColorArray p_customs, const Ref<MultiMesh> &p_mm,
			const Dictionary &p_working, const String &p_part_kind, double p_part_rate, double p_part_phase,
			double p_time, int p_epoch, double p_look_threshold, const PackedByteArray &p_near_flags,
			const PackedByteArray &p_looked_now, bool p_woundable, const Dictionary &p_gd_wounds);

	// Batch hatch update (silo doors & cargo hatches). Returns [writes_done, updated_customs].
	Array anim_step_hatches(const Array &p_keys, const PackedInt64Array &p_units,
			const PackedByteArray &p_stateful, PackedColorArray p_customs, const Ref<MultiMesh> &p_mm,
			const Dictionary &p_working, const String &p_part_kind, double p_part_rate, double p_part_phase,
			double p_time, int p_epoch, const PackedByteArray &p_open_flags, bool p_woundable,
			const Dictionary &p_gd_wounds);

	// Sliced stale-state cleanup (--anim-sweep=old uses p_usec=0 or anim_cleanup_all).
	// Returns [still_going: bool, next_at: int, next_stage: int, removed_int_keys: PackedInt64Array].
	Array anim_sweep_some(const Dictionary &p_entities, Array p_state_keys, Dictionary p_states,
			Dictionary p_wounds, Dictionary p_wound_groups, int p_sweep_at, int p_sweep_stage,
			Array p_sweep_wounds, Array p_sweep_wound_groups, int p_usec);

	// One-shot full cleanup (--anim-sweep=old). Returns removed_int_keys (PackedInt64Array).
	PackedInt64Array anim_cleanup_all(const Dictionary &p_entities, Array p_state_keys,
			Dictionary p_states, Dictionary p_wounds, Dictionary p_wound_groups);

	// --- turrets.gd API ---
	void turret_clear();
	void turret_forget(int64_t p_unit);
	int turret_count() const;
	bool turret_has(int64_t p_unit) const;
	void turret_register_cfg(const String &p_name, double p_rot, double p_prep, double p_fold,
			double p_cooldown, bool p_omni, bool p_relative, bool p_vehicle, bool p_torso,
			bool p_is_artillery, double p_drop, double p_back, double p_squeeze, double p_pitch,
			double p_recoil_dist, double p_recoil_time);
	void turret_set_proto(int64_t p_unit, const String &p_name, bool p_vehicle);
	PackedInt64Array turret_handle_states(const Array &p_list, double p_clock, bool p_ammo_fire_guard,
			double p_target_hold, double p_fold_delay, double p_report_seconds, int p_max_queued);
	void turret_handle_fire(int64_t p_unit, const Vector3 &p_target, double p_clock);
	Transform3D turret_pose(double p_yaw, double p_fold, const Transform3D &p_pivot,
			const Transform3D &p_pivot_inv, const Vector3 &p_size, bool p_head_front_left,
			double p_drop, double p_back, double p_squeeze, double p_pitch,
			double p_recoil_dist, double p_recoil_time, double p_since_shot) const;
	Array turret_step_one(int64_t p_unit, const String &p_model, const Transform3D &p_base,
			const Transform3D &p_pivot, const Transform3D &p_pivot_inv, const Vector3 &p_size,
			bool p_head_front_left, const Vector3 &p_muzzle_local, double p_delta, double p_clock);
	// Batch step & MultiMesh transform packing for chunk turret groups.
	// Returns packed pairs [unit0, event_mask0, ...] for turrets that raised/folded/fired.
	PackedInt64Array turrets_step_group(const PackedInt64Array &p_units, const Array &p_bases,
			Array p_drawn, const Ref<MultiMesh> &p_mm, const String &p_model, const Transform3D &p_pivot,
			const Transform3D &p_pivot_inv, const Vector3 &p_size, bool p_head_front_left,
			const Vector3 &p_muzzle_local, double p_delta, double p_clock, const Vector3 &p_clip = Vector3(), Array p_colors = Array());
	int turret_advance_only(int64_t p_unit, double p_delta, double p_clock, double p_base_turns);
	// State accessors for TurretState GDScript facade
	Dictionary turret_get_snapshot(int64_t p_unit) const;
	void turret_set_scalar(int64_t p_unit, int p_field, double p_val);
	void turret_set_vec3(int64_t p_unit, int p_field, const Vector3 &p_val);
	PackedFloat64Array turret_get_shots(int64_t p_unit) const;
	void turret_set_shots(int64_t p_unit, const PackedFloat64Array &p_shots);
	PackedInt64Array turret_all_units() const;

	// --- collectors.gd API ---
	int collector_add_arm();
	void collector_remove_arm(int p_arm_id);
	void collector_clear_arms();
	Vector3 collector_arm_update_pose(int p_arm_id, const Transform3D &p_base,
			const Vector3 &p_head_world, double p_open, bool p_cache_on);
	Transform3D collector_arm_part_xform(int p_arm_id, const Transform3D &p_base,
			const Vector3 &p_head_world, double p_open, int p_part_type, int p_link_index,
			const Transform3D &p_pivot, const Transform3D &p_pivot_inv, bool p_cache_on);
	PackedVector3Array collector_pack_group(const PackedInt32Array &p_arm_ids, const Array &p_bases,
			const PackedVector3Array &p_heads, const PackedFloat64Array &p_opens, Array p_drawn,
			const Ref<MultiMesh> &p_mm, int p_part_type, int p_link_index, const Transform3D &p_pivot,
			const Transform3D &p_pivot_inv, bool p_cache_on);
	void collector_flush_extra(const Ref<MultiMesh> &p_mm, const Array &p_xforms, const Array &p_customs,
			Array p_last_xforms, Array p_last_customs, bool p_cache_on);
	Array collector_step_arm_motion(int p_state, const Vector3 &p_head, const Vector3 &p_goal,
			const Vector3 &p_rest, double p_open, double p_speed, double p_delta,
			bool p_has_fixed, bool p_moving, bool p_folded_known, double p_head_radius);

	// --- vehicle_anim.gd API ---
	double track_perimeter();
	Vector3 track_sample(double p_s);
	Vector3 track_pack_mm(const Ref<MultiMesh> &p_mm, double p_track_x, double p_travel, int p_count);
	void vehicle_step_parts(const Array &p_parts, double p_delta, double p_fan_turns, const Transform3D &p_chassis) const;
	Array vehicle_step_chassis(double p_forward_accel, double p_lat_accel, double p_delta,
			double p_stiffness, double p_damping, double p_pitch_gain, double p_roll_gain,
			double p_max_pitch, double p_max_roll, double p_heave, double p_pivot_y,
			double p_pitch, double p_pitch_vel, double p_roll, double p_roll_vel) const;
	int spider_add_rig(double p_knee_at, double p_step_size, double p_size,
			const PackedVector3Array &p_hip0s, const PackedVector3Array &p_knee0s,
			const PackedVector3Array &p_foot0s, const PackedVector3Array &p_rests,
			const PackedInt32Array &p_groups, const PackedFloat64Array &p_knee_rises,
			const PackedInt64Array &p_upper_ids, const PackedInt64Array &p_lower_ids);
	void spider_remove_rig(int p_rig_id);
	void spider_clear_rigs();
	PackedVector3Array spider_step_and_ik(int p_rig_id, const Transform3D &p_xf,
			const Vector3 &p_velocity, double p_delta, const PackedVector2Array &p_mod_feet,
			bool p_fresh, double p_bob);
	Transform3D spider_segment(const Vector3 &p_a0, const Vector3 &p_b0,
			const Vector3 &p_a1, const Vector3 &p_b1) const;
};

} // namespace godot
