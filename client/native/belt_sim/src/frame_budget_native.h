#pragma once
// SPDX-License-Identifier: GPL-3.0-or-later
// Native port of client/scripts/world/frame_budget.gd.

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/string.hpp>
#include <godot_cpp/variant/string_name.hpp>

#include <array>
#include <cstdint>

namespace godot {

class FrameBudgetNative : public RefCounted {
	GDCLASS(FrameBudgetNative, RefCounted)

public:
	static constexpr int N_SYS = 24;
	static constexpr int64_t TARGET_USEC = 16667;
	static constexpr int64_t RESERVE_USEC = 5000;
	static constexpr int64_t POOL_MIN = 3000;
	static constexpr int64_t POOL_MAX = 6000;
	static constexpr int64_t POOL_IDLE = 10000;
	static constexpr int64_t NEAR_PRIORITY = 3;
	static constexpr int64_t LOW_RESERVE = 1000;
	static constexpr int64_t STARVE_FRAMES = 20;
	static constexpr int64_t MIN_SLICE = 500;
	static constexpr int64_t OVERRUN_SLACK = 1000;
	static constexpr int64_t REDUCE_TOTAL = 2500;
	static constexpr int64_t FLOOR_TOTAL_MAX = 3500;
	static constexpr int64_t REDUCER_RESERVE_MIN = 1500;
	static constexpr double ITEM_EMA = 0.1;
	static constexpr int64_t JOINT_USEC = 3500;
	static constexpr int64_t JOINT_FLOOR_MESSAGES = 1000;
	static constexpr int64_t JOINT_FLOOR_BUILD = 500;
	static constexpr int64_t BOOST_TARGET_USEC = 50000;
	static constexpr int64_t BOOST = 6;

	enum SysIdx {
		SYS_MESSAGES = 0,
		SYS_STATES = 1,
		SYS_TERRAIN = 2,
		SYS_BLUEPRINT = 3,
		SYS_BUILD = 4,
		SYS_HYDRATE = 5,
		SYS_MODELS = 6,
		SYS_UNLOAD = 7,
		SYS_SHADOWS = 8,
		SYS_LODS = 9,
		SYS_BELT_LODS = 10,
		SYS_PICK = 11,
		SYS_DECORATIVES = 12,
		SYS_CLIFF_WALL = 13,
		SYS_LANES = 14,
		SYS_WIRES = 15,
		SYS_PIPELINES = 16,
		SYS_FAR_DECIDE = 17,
		SYS_FAR_COLLECT = 18,
		SYS_FAR_INSTALL = 19,
		SYS_LOD_INSTALL = 20,
		SYS_ANIM_MIGRATE = 21,
		SYS_MOVER_MIGRATE = 22,
		SYS_EFFECTS = 23
	};

	struct SysInfo {
		int64_t prio;
		int64_t slice;
		int64_t floor;
	};

private:
	std::array<StringName, N_SYS> sys_names_;
	std::array<int64_t, N_SYS> used_arr_{};
	std::array<bool, N_SYS> has_used_{};
	std::array<int64_t, N_SYS> granted_arr_{};
	std::array<bool, N_SYS> has_granted_{};
	std::array<int64_t, N_SYS> queued_arr_{};
	std::array<bool, N_SYS> has_queued_{};
	std::array<int64_t, N_SYS> last_use_arr_{};
	std::array<bool, N_SYS> has_last_use_{};
	std::array<int64_t, N_SYS> starved_arr_{};
	std::array<int64_t, N_SYS> overruns_arr_{};
	std::array<int64_t, N_SYS> catchups_arr_{};
	std::array<bool, N_SYS> joint_clipped_arr_{};

	Dictionary queued_;
	bool queued_exposed_ = false;
	Dictionary item_ema_;

	bool shared_ = true;
	bool belts_first_ = true;
	bool far_priority_boost_ = true;
	bool far_urgent_ = false;
	bool hard_cap_ = true;
	bool reduce_floors_ = true;
	bool floor_cap_ = true;
	bool spent_aware_ = true;
	bool predict_ = true;
	bool stream_joint_ = true;
	bool boost_ = false;
	bool test_no_deadline_ = false;
	bool measure_frame_ = true;

	int64_t reduce_used_ = 0;
	int64_t starve_granted_frame_ = -1;
	int64_t floor_used_ = 0;
	int64_t test_spent_other_usec_ = -1;
	int64_t joint_defers_ = 0;

	int64_t frame_ = -1;
	int64_t pool_ = POOL_MAX;
	int64_t frame_start_ = 0;
	int64_t used_total_ = 0;
	double other_ema_ = 6000.0;
	int64_t last_frame_used_ = 0;
	int64_t test_other_usec_ = -1;
	int64_t end_usec_ = 0;
	int64_t end_frame_ = -1;
	int64_t other_usec_ = -1;

	int _sys_index(const StringName &p_system) const;
	SysInfo _sys(int p_idx) const;
	int64_t _target() const;
	int64_t _other_over() const;
	void _sync_queued_from_dict();
	void _roll();
	static String _item_key(const StringName &p_system, const String &p_kind);

public:
	FrameBudgetNative();

	void frame_end();
	int64_t grant(const StringName &p_system, int64_t p_scale = 1, bool p_behind = false);
	bool joint_defer(const StringName &p_system, int64_t p_start, int64_t p_allow, int64_t p_est);
	void joint_went(const StringName &p_system);
	int64_t item_est(const StringName &p_system, const String &p_kind = String()) const;
	void note_item(const StringName &p_system, int64_t p_usec, const String &p_kind = String());
	bool fits(int64_t p_start, int64_t p_allow, int64_t p_done, int64_t p_est) const;
	void spent(const StringName &p_system, int64_t p_usec, int64_t p_waiting);
	void waiting(const StringName &p_system, int64_t p_n);
	Dictionary snapshot();
	void test_next_frame();
	void reset();

	Dictionary get_used() const;
	Dictionary get_granted() const;
	Dictionary get_queued();
	Dictionary get_overruns() const;
	Dictionary get_catchups() const;
	Dictionary get_joint_clipped() const;
	Dictionary get_item_ema() const { return item_ema_; }
	void set_item_ema(const Dictionary &p_v) { item_ema_ = p_v; }

	bool get_shared() const { return shared_; }
	void set_shared(bool p_v) { shared_ = p_v; }
	bool get_belts_first() const { return belts_first_; }
	void set_belts_first(bool p_v) { belts_first_ = p_v; }
	bool get_far_priority_boost() const { return far_priority_boost_; }
	void set_far_priority_boost(bool p_v) { far_priority_boost_ = p_v; }
	bool get_far_urgent() const { return far_urgent_; }
	void set_far_urgent(bool p_v) { far_urgent_ = p_v; }
	bool get_hard_cap() const { return hard_cap_; }
	void set_hard_cap(bool p_v) { hard_cap_ = p_v; }
	bool get_reduce_floors() const { return reduce_floors_; }
	void set_reduce_floors(bool p_v) { reduce_floors_ = p_v; }
	bool get_floor_cap() const { return floor_cap_; }
	void set_floor_cap(bool p_v) { floor_cap_ = p_v; }
	bool get_spent_aware() const { return spent_aware_; }
	void set_spent_aware(bool p_v) { spent_aware_ = p_v; }
	bool get_predict() const { return predict_; }
	void set_predict(bool p_v) { predict_ = p_v; }
	bool get_stream_joint() const { return stream_joint_; }
	void set_stream_joint(bool p_v) { stream_joint_ = p_v; }
	bool get_boost() const { return boost_; }
	void set_boost(bool p_v) { boost_ = p_v; }
	bool get_test_no_deadline() const { return test_no_deadline_; }
	void set_test_no_deadline(bool p_v) { test_no_deadline_ = p_v; }
	bool get_measure_frame() const { return measure_frame_; }
	void set_measure_frame(bool p_v) { measure_frame_ = p_v; }

	int64_t get_test_spent_other_usec() const { return test_spent_other_usec_; }
	void set_test_spent_other_usec(int64_t p_v) { test_spent_other_usec_ = p_v; }
	int64_t get_test_other_usec() const { return test_other_usec_; }
	void set_test_other_usec(int64_t p_v) { test_other_usec_ = p_v; }
	int64_t get_pool() const { return pool_; }
	void set_pool(int64_t p_v) { pool_ = p_v; }
	int64_t get_used_total() const { return used_total_; }
	void set_used_total(int64_t p_v) { used_total_ = p_v; }
	int64_t get_other_usec() const { return other_usec_; }
	void set_other_usec(int64_t p_v) { other_usec_ = p_v; }
	double get_other_ema() const { return other_ema_; }
	void set_other_ema(double p_v) { other_ema_ = p_v; }
	int64_t get_frame() const { return frame_; }
	void set_frame(int64_t p_v) { frame_ = p_v; }
	int64_t get_frame_start() const { return frame_start_; }
	void set_frame_start(int64_t p_v) { frame_start_ = p_v; }
	int64_t get_end_frame() const { return end_frame_; }
	void set_end_frame(int64_t p_v) { end_frame_ = p_v; }
	int64_t get_end_usec() const { return end_usec_; }
	void set_end_usec(int64_t p_v) { end_usec_ = p_v; }

protected:
	static void _bind_methods();
};

} // namespace godot
