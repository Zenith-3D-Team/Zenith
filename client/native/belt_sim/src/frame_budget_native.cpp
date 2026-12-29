// SPDX-License-Identifier: GPL-3.0-or-later
#include "frame_budget_native.h"

#include <godot_cpp/classes/engine.hpp>
#include <godot_cpp/classes/performance.hpp>
#include <godot_cpp/classes/time.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/array.hpp>

#include <algorithm>

using namespace godot;

namespace {

constexpr FrameBudgetNative::SysInfo BASE_SYSTEMS[FrameBudgetNative::N_SYS] = {
	{0, 4000, 1000}, // messages
	{1, 2000, 300},  // states
	{1, 3000, 500},  // terrain
	{1, 3000, 1000}, // blueprint
	{2, 6000, 1500}, // build
	{2, 2500, 500},  // hydrate
	{3, 4000, 500},  // models
	{4, 2500, 800},  // unload
	{5, 1000, 300},  // shadows
	{5, 2000, 600},  // lods
	{5, 800, 0},     // belt_lods
	{5, 1500, 0},    // pick
	{6, 3000, 0},    // decoratives
	{6, 1500, 0},    // cliff_wall
	{6, 2000, 0},    // lanes
	{7, 1500, 0},    // wires
	{6, 2000, 300},  // pipelines
	{7, 1000, 0},    // far_decide
	{8, 1000, 0},    // far_collect
	{8, 1500, 0},    // far_install
	{8, 1200, 0},    // lod_install
	{9, 300, 0},     // anim_migrate
	{9, 300, 0},     // mover_migrate
	{6, 1500, 500},  // effects
};

constexpr int64_t REDUCER_VALS[FrameBudgetNative::N_SYS] = {
	0,   // messages
	0,   // states
	0,   // terrain
	0,   // blueprint
	0,   // build
	0,   // hydrate
	0,   // models
	0,   // unload
	300, // shadows
	600, // lods
	300, // belt_lods
	0,   // pick
	0,   // decoratives
	0,   // cliff_wall
	0,   // lanes
	0,   // wires
	0,   // pipelines
	400, // far_decide
	400, // far_collect
	400, // far_install
	0,   // lod_install
	0,   // anim_migrate
	0,   // mover_migrate
	0,   // effects
};

constexpr const char *SYS_STRINGS[FrameBudgetNative::N_SYS] = {
	"messages",
	"states",
	"terrain",
	"blueprint",
	"build",
	"hydrate",
	"models",
	"unload",
	"shadows",
	"lods",
	"belt_lods",
	"pick",
	"decoratives",
	"cliff_wall",
	"lanes",
	"wires",
	"pipelines",
	"far_decide",
	"far_collect",
	"far_install",
	"lod_install",
	"anim_migrate",
	"mover_migrate",
	"effects",
};

} // namespace

FrameBudgetNative::FrameBudgetNative() {
	for (int i = 0; i < N_SYS; i++) {
		sys_names_[i] = StringName(SYS_STRINGS[i]);
	}
}

int FrameBudgetNative::_sys_index(const StringName &p_system) const {
	for (int i = 0; i < N_SYS; i++) {
		if (sys_names_[i] == p_system) {
			return i;
		}
	}
	return -1;
}

FrameBudgetNative::SysInfo FrameBudgetNative::_sys(int p_idx) const {
	if (belts_first_ && p_idx == SYS_LANES) {
		return {0, 2000, 500};
	}
	if (far_priority_boost_ && far_urgent_ && (p_idx == SYS_FAR_COLLECT || p_idx == SYS_FAR_INSTALL)) {
		return {2, 2000, 600};
	}
	return BASE_SYSTEMS[p_idx];
}

int64_t FrameBudgetNative::_target() const {
	if (boost_) {
		return BOOST_TARGET_USEC;
	}
	const int32_t max_fps = Engine::get_singleton()->get_max_fps();
	if (max_fps >= 30 && max_fps < 60) {
		return (int64_t)(1.0e6 / (double)max_fps);
	}
	return TARGET_USEC;
}

int64_t FrameBudgetNative::_other_over() const {
	if (test_spent_other_usec_ < 0 && (test_no_deadline_ || test_other_usec_ >= 0)) {
		return 0;
	}
	const int64_t spent_other = (test_spent_other_usec_ >= 0)
		? test_spent_other_usec_
		: ((int64_t)Time::get_singleton()->get_ticks_usec() - frame_start_ - used_total_);
	return std::max<int64_t>(spent_other - (int64_t)other_ema_, 0);
}

void FrameBudgetNative::_sync_queued_from_dict() {
	for (int i = 0; i < N_SYS; i++) {
		const Variant v = queued_.get(sys_names_[i], 0);
		queued_arr_[i] = (int64_t)v;
		has_queued_[i] = queued_.has(sys_names_[i]);
	}
}

void FrameBudgetNative::_roll() {
	const int64_t f = (int64_t)Engine::get_singleton()->get_process_frames();
	if (f == frame_) {
		return;
	}
	if (queued_exposed_) {
		_sync_queued_from_dict();
	}
	double other = 0.0;
	bool sampled = true;
	if (test_other_usec_ >= 0) {
		other = (double)test_other_usec_;
	} else if (!measure_frame_) {
		other = Performance::get_singleton()->get_monitor(Performance::TIME_PROCESS) * 1.0e6 - (double)last_frame_used_;
	} else if (frame_ >= 0 && end_frame_ == frame_ && end_usec_ > frame_start_) {
		other = (double)(end_usec_ - frame_start_ - used_total_);
		other_usec_ = (int64_t)other;
	} else {
		sampled = false;
	}
	frame_ = f;
	frame_start_ = (int64_t)Time::get_singleton()->get_ticks_usec();
	if (sampled) {
		const double clamped_other = std::max(other, 0.0);
		other_ema_ = other_ema_ + (clamped_other - other_ema_) * 0.1;
	}
	const int64_t target = _target();
	bool busy = false;
	for (int i = 0; i < N_SYS; i++) {
		if (queued_arr_[i] > 0 && BASE_SYSTEMS[i].prio <= 3) {
			busy = true;
			break;
		}
	}
	const int64_t max_pool = (busy ? POOL_MAX : POOL_IDLE) * (boost_ ? BOOST : 1);
	const int64_t raw_pool = (int64_t)((double)(target - RESERVE_USEC) - other_ema_);
	pool_ = std::clamp(raw_pool, POOL_MIN, max_pool);
	last_frame_used_ = used_total_;
	used_total_ = 0;
	reduce_used_ = 0;
	floor_used_ = 0;
	used_arr_.fill(0);
	has_used_.fill(false);
	granted_arr_.fill(0);
	has_granted_.fill(false);
	joint_clipped_arr_.fill(false);
}

void FrameBudgetNative::frame_end() {
	end_frame_ = (int64_t)Engine::get_singleton()->get_process_frames();
	end_usec_ = (int64_t)Time::get_singleton()->get_ticks_usec();
}

int64_t FrameBudgetNative::grant(const StringName &p_system, int64_t p_scale, bool p_behind) {
	_roll();
	if (queued_exposed_) {
		_sync_queued_from_dict();
	}
	const int idx = _sys_index(p_system);
	if (idx < 0) {
		return 0;
	}
	const SysInfo sy = _sys(idx);
	const int64_t boost_mult = boost_ ? BOOST : 1;
	const int64_t own = sy.slice * p_scale * boost_mult;
	if (!shared_) {
		granted_arr_[idx] = own;
		has_granted_[idx] = true;
		return own;
	}
	const int64_t prio = sy.prio;
	int64_t reserve = 0;
	bool low_waits = false;
	for (int i = 0; i < N_SYS; i++) {
		if (queued_arr_[i] <= 0) {
			continue;
		}
		const SysInfo s_info = _sys(i);
		if (s_info.prio < prio && !has_used_[i]) {
			const int64_t lu = has_last_use_[i] ? last_use_arr_[i] : s_info.slice;
			reserve += std::min(lu, s_info.slice);
		} else if (s_info.prio > NEAR_PRIORITY) {
			low_waits = true;
		}
	}
	if (prio <= NEAR_PRIORITY && low_waits) {
		reserve += LOW_RESERVE;
	}
	int64_t left = pool_ - used_total_ - reserve;
	if (!test_no_deadline_) {
		const int64_t now_usec = (int64_t)Time::get_singleton()->get_ticks_usec();
		left = std::min(left, frame_start_ + _target() - RESERVE_USEC - now_usec - reserve);
	}
	if (spent_aware_) {
		left -= _other_over();
	}
	int64_t g = std::min(left, own);
	const int64_t base_g = (g >= MIN_SLICE) ? g : 0;
	const bool cap_floors = floor_cap_ && hard_cap_ && !p_behind && idx != SYS_MESSAGES;
	int64_t norm_floor_left = 0;
	if (cap_floors) {
		const int64_t red_reserve = reduce_floors_ ? std::max<int64_t>(REDUCER_RESERVE_MIN - reduce_used_, 0) : 0;
		norm_floor_left = std::max<int64_t>(FLOOR_TOTAL_MAX - floor_used_ - red_reserve, 0);
	}
	bool is_starved = false;
	if (g < MIN_SLICE) {
		g = 0;
		if (queued_arr_[idx] > 0) {
			const int64_t n = starved_arr_[idx] + 1;
			starved_arr_[idx] = n;
			if (n >= STARVE_FRAMES) {
				is_starved = true;
				g = MIN_SLICE;
			}
		}
	}
	const int64_t red_val = REDUCER_VALS[idx];
	const bool reducer = reduce_floors_ && red_val > 0 && queued_arr_[idx] > 0 && reduce_used_ < REDUCE_TOTAL;
	if (hard_cap_ && !p_behind && prio > 4 && idx != SYS_PIPELINES) {
		const int64_t cap_left = std::max<int64_t>(pool_ - used_total_, 0);
		if (is_starved && g >= MIN_SLICE) {
			if (starve_granted_frame_ == frame_ || used_total_ >= pool_ + MIN_SLICE || (cap_floors && norm_floor_left < MIN_SLICE)) {
				g = 0;
			} else {
				starve_granted_frame_ = frame_;
			}
		} else {
			const int64_t fl = std::min(sy.floor * p_scale, cap_left);
			if (fl >= MIN_SLICE) {
				g = std::max(g, fl);
			}
			if (g > cap_left) {
				g = (cap_left >= MIN_SLICE) ? cap_left : 0;
			}
		}
	} else {
		int64_t fl = sy.floor * p_scale;
		if (cap_floors && fl > g) {
			fl = g + std::min(fl - g, norm_floor_left);
		}
		g = std::max(g, fl);
	}
	if (cap_floors && g > base_g) {
		int64_t norm_add = g - base_g;
		if (norm_add > norm_floor_left) {
			g = base_g + norm_floor_left;
			norm_add = norm_floor_left;
		}
		floor_used_ += norm_add;
	}
	if (reducer) {
		int64_t red_left = REDUCE_TOTAL - reduce_used_;
		if (cap_floors) {
			red_left = std::min(red_left, std::max<int64_t>(FLOOR_TOTAL_MAX - floor_used_, 0));
		}
		const int64_t rf = std::min(red_val * p_scale, red_left);
		const int64_t add = std::max<int64_t>(rf - g, 0);
		g += add;
		reduce_used_ += add;
		if (cap_floors) {
			floor_used_ += add;
		}
	}
	if (p_behind) {
		const int64_t slice = sy.slice * boost_mult;
		if (g < slice) {
			g = slice;
			catchups_arr_[idx] += 1;
		}
	}
	if (stream_joint_ && !p_behind && !boost_ && (idx == SYS_MESSAGES || idx == SYS_BUILD)) {
		const int other_idx = (idx == SYS_MESSAGES) ? SYS_BUILD : SYS_MESSAGES;
		const int64_t first_used = has_used_[other_idx] ? used_arr_[other_idx] : 0;
		if (first_used > 0) {
			const int64_t jfloor = (idx == SYS_MESSAGES) ? JOINT_FLOOR_MESSAGES : JOINT_FLOOR_BUILD;
			const int64_t cap = std::max(JOINT_USEC - first_used, jfloor);
			if (g > cap) {
				if (!joint_clipped_arr_[idx]) {
					pool_ -= (g - cap);
				}
				g = cap;
				joint_clipped_arr_[idx] = true;
			}
		}
	}
	if (g > 0) {
		starved_arr_[idx] = 0;
	}
	const int64_t prev_g = has_granted_[idx] ? granted_arr_[idx] : 0;
	granted_arr_[idx] = std::max(prev_g, g);
	has_granted_[idx] = true;
	return g;
}

bool FrameBudgetNative::joint_defer(const StringName &p_system, int64_t p_start, int64_t p_allow, int64_t p_est) {
	if (!stream_joint_ || p_est <= 0) {
		return false;
	}
	const int idx = _sys_index(p_system);
	if (idx < 0 || !joint_clipped_arr_[idx]) {
		return false;
	}
	if ((int64_t)Time::get_singleton()->get_ticks_usec() - p_start + p_est <= p_allow) {
		return false;
	}
	if (joint_defers_ >= STARVE_FRAMES) {
		joint_defers_ = 0;
		return false;
	}
	joint_defers_ += 1;
	return true;
}

void FrameBudgetNative::joint_went(const StringName & /*p_system*/) {
	joint_defers_ = 0;
}

String FrameBudgetNative::_item_key(const StringName &p_system, const String &p_kind) {
	if (p_kind.is_empty()) {
		return String(p_system);
	}
	return String(p_system) + ":" + p_kind;
}

int64_t FrameBudgetNative::item_est(const StringName &p_system, const String &p_kind) const {
	if (!predict_ || item_ema_.is_empty()) {
		return 0;
	}
	const String key = _item_key(p_system, p_kind);
	return (int64_t)(double)item_ema_.get(key, 0.0);
}

void FrameBudgetNative::note_item(const StringName &p_system, int64_t p_usec, const String &p_kind) {
	if (!predict_) {
		return;
	}
	const String key = _item_key(p_system, p_kind);
	const double was = (double)item_ema_.get(key, -1.0);
	const double u = (double)p_usec;
	if (was < 0.0) {
		item_ema_[key] = u;
	} else if (u > was) {
		item_ema_[key] = was + (u - was) * 0.5;
	} else {
		item_ema_[key] = was + (u - was) * ITEM_EMA;
	}
}

bool FrameBudgetNative::fits(int64_t p_start, int64_t p_allow, int64_t p_done, int64_t p_est) const {
	if (p_done <= 0) {
		return true;
	}
	return (int64_t)Time::get_singleton()->get_ticks_usec() - p_start + p_est <= p_allow;
}

void FrameBudgetNative::spent(const StringName &p_system, int64_t p_usec, int64_t p_waiting) {
	_roll();
	const int idx = _sys_index(p_system);
	if (idx < 0) {
		return;
	}
	used_arr_[idx] += p_usec;
	has_used_[idx] = true;
	used_total_ += p_usec;
	queued_arr_[idx] = p_waiting;
	has_queued_[idx] = true;
	if (queued_exposed_) {
		queued_[sys_names_[idx]] = p_waiting;
	}
	if (p_waiting > 0 || p_usec > 0) {
		last_use_arr_[idx] = p_usec;
		has_last_use_[idx] = true;
	}
	const int64_t g = has_granted_[idx] ? granted_arr_[idx] : _sys(idx).slice;
	if (p_usec > g + OVERRUN_SLACK) {
		overruns_arr_[idx] += 1;
	}
}

void FrameBudgetNative::waiting(const StringName &p_system, int64_t p_n) {
	const int idx = _sys_index(p_system);
	if (idx < 0) {
		return;
	}
	queued_arr_[idx] = p_n;
	has_queued_[idx] = true;
	if (queued_exposed_) {
		queued_[sys_names_[idx]] = p_n;
	}
}

Dictionary FrameBudgetNative::snapshot() {
	if (queued_exposed_) {
		_sync_queued_from_dict();
	}
	Dictionary out;
	out["pool"] = pool_;
	for (int i = 0; i < N_SYS; i++) {
		const int64_t u = has_used_[i] ? used_arr_[i] : 0;
		const int64_t q = queued_arr_[i];
		if (u > 0 || q > 0) {
			Array arr;
			arr.resize(3);
			arr[0] = u;
			arr[1] = has_granted_[i] ? granted_arr_[i] : 0;
			arr[2] = q;
			out[sys_names_[i]] = arr;
		}
	}
	return out;
}

void FrameBudgetNative::test_next_frame() {
	frame_ = -1;
}

void FrameBudgetNative::reset() {
	frame_ = -1;
	starve_granted_frame_ = -1;
	reduce_used_ = 0;
	floor_used_ = 0;
	far_urgent_ = false;
	joint_defers_ = 0;
	used_total_ = 0;
	last_frame_used_ = 0;
	other_ema_ = 6000.0;
	test_spent_other_usec_ = -1;
	end_frame_ = -1;
	other_usec_ = -1;
	pool_ = POOL_MAX;

	used_arr_.fill(0);
	has_used_.fill(false);
	granted_arr_.fill(0);
	has_granted_.fill(false);
	queued_arr_.fill(0);
	has_queued_.fill(false);
	last_use_arr_.fill(0);
	has_last_use_.fill(false);
	starved_arr_.fill(0);
	overruns_arr_.fill(0);
	catchups_arr_.fill(0);
	joint_clipped_arr_.fill(false);

	queued_.clear();
	queued_exposed_ = false;
	item_ema_.clear();
}

Dictionary FrameBudgetNative::get_used() const {
	Dictionary out;
	for (int i = 0; i < N_SYS; i++) {
		if (has_used_[i]) {
			out[sys_names_[i]] = used_arr_[i];
		}
	}
	return out;
}

Dictionary FrameBudgetNative::get_granted() const {
	Dictionary out;
	for (int i = 0; i < N_SYS; i++) {
		if (has_granted_[i]) {
			out[sys_names_[i]] = granted_arr_[i];
		}
	}
	return out;
}

Dictionary FrameBudgetNative::get_queued() {
	if (!queued_exposed_) {
		queued_.clear();
		for (int i = 0; i < N_SYS; i++) {
			if (has_queued_[i]) {
				queued_[sys_names_[i]] = queued_arr_[i];
			}
		}
		queued_exposed_ = true;
	}
	return queued_;
}

Dictionary FrameBudgetNative::get_overruns() const {
	Dictionary out;
	for (int i = 0; i < N_SYS; i++) {
		if (overruns_arr_[i] > 0) {
			out[sys_names_[i]] = overruns_arr_[i];
		}
	}
	return out;
}

Dictionary FrameBudgetNative::get_catchups() const {
	Dictionary out;
	for (int i = 0; i < N_SYS; i++) {
		if (catchups_arr_[i] > 0) {
			out[sys_names_[i]] = catchups_arr_[i];
		}
	}
	return out;
}

Dictionary FrameBudgetNative::get_joint_clipped() const {
	Dictionary out;
	for (int i = 0; i < N_SYS; i++) {
		if (joint_clipped_arr_[i]) {
			out[sys_names_[i]] = true;
		}
	}
	return out;
}

void FrameBudgetNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("frame_end"), &FrameBudgetNative::frame_end);
	ClassDB::bind_method(D_METHOD("grant", "system", "scale", "behind"), &FrameBudgetNative::grant, DEFVAL(1), DEFVAL(false));
	ClassDB::bind_method(D_METHOD("joint_defer", "system", "start", "allow", "est"), &FrameBudgetNative::joint_defer);
	ClassDB::bind_method(D_METHOD("joint_went", "system"), &FrameBudgetNative::joint_went);
	ClassDB::bind_method(D_METHOD("item_est", "system", "kind"), &FrameBudgetNative::item_est, DEFVAL(String()));
	ClassDB::bind_method(D_METHOD("note_item", "system", "usec", "kind"), &FrameBudgetNative::note_item, DEFVAL(String()));
	ClassDB::bind_method(D_METHOD("fits", "start", "allow", "done", "est"), &FrameBudgetNative::fits);
	ClassDB::bind_method(D_METHOD("spent", "system", "usec", "waiting"), &FrameBudgetNative::spent);
	ClassDB::bind_method(D_METHOD("waiting", "system", "n"), &FrameBudgetNative::waiting);
	ClassDB::bind_method(D_METHOD("snapshot"), &FrameBudgetNative::snapshot);
	ClassDB::bind_method(D_METHOD("test_next_frame"), &FrameBudgetNative::test_next_frame);
	ClassDB::bind_method(D_METHOD("reset"), &FrameBudgetNative::reset);

	ClassDB::bind_method(D_METHOD("get_used"), &FrameBudgetNative::get_used);
	ClassDB::bind_method(D_METHOD("get_granted"), &FrameBudgetNative::get_granted);
	ClassDB::bind_method(D_METHOD("get_queued"), &FrameBudgetNative::get_queued);
	ClassDB::bind_method(D_METHOD("get_overruns"), &FrameBudgetNative::get_overruns);
	ClassDB::bind_method(D_METHOD("get_catchups"), &FrameBudgetNative::get_catchups);
	ClassDB::bind_method(D_METHOD("get_joint_clipped"), &FrameBudgetNative::get_joint_clipped);

	ClassDB::bind_method(D_METHOD("get_item_ema"), &FrameBudgetNative::get_item_ema);
	ClassDB::bind_method(D_METHOD("set_item_ema", "v"), &FrameBudgetNative::set_item_ema);
	ADD_PROPERTY(PropertyInfo(Variant::DICTIONARY, "item_ema"), "set_item_ema", "get_item_ema");

	ClassDB::bind_method(D_METHOD("get_shared"), &FrameBudgetNative::get_shared);
	ClassDB::bind_method(D_METHOD("set_shared", "v"), &FrameBudgetNative::set_shared);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "shared"), "set_shared", "get_shared");

	ClassDB::bind_method(D_METHOD("get_belts_first"), &FrameBudgetNative::get_belts_first);
	ClassDB::bind_method(D_METHOD("set_belts_first", "v"), &FrameBudgetNative::set_belts_first);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "belts_first"), "set_belts_first", "get_belts_first");

	ClassDB::bind_method(D_METHOD("get_far_priority_boost"), &FrameBudgetNative::get_far_priority_boost);
	ClassDB::bind_method(D_METHOD("set_far_priority_boost", "v"), &FrameBudgetNative::set_far_priority_boost);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "far_priority_boost"), "set_far_priority_boost", "get_far_priority_boost");

	ClassDB::bind_method(D_METHOD("get_far_urgent"), &FrameBudgetNative::get_far_urgent);
	ClassDB::bind_method(D_METHOD("set_far_urgent", "v"), &FrameBudgetNative::set_far_urgent);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "far_urgent"), "set_far_urgent", "get_far_urgent");

	ClassDB::bind_method(D_METHOD("get_hard_cap"), &FrameBudgetNative::get_hard_cap);
	ClassDB::bind_method(D_METHOD("set_hard_cap", "v"), &FrameBudgetNative::set_hard_cap);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "hard_cap"), "set_hard_cap", "get_hard_cap");

	ClassDB::bind_method(D_METHOD("get_reduce_floors"), &FrameBudgetNative::get_reduce_floors);
	ClassDB::bind_method(D_METHOD("set_reduce_floors", "v"), &FrameBudgetNative::set_reduce_floors);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "reduce_floors"), "set_reduce_floors", "get_reduce_floors");

	ClassDB::bind_method(D_METHOD("get_floor_cap"), &FrameBudgetNative::get_floor_cap);
	ClassDB::bind_method(D_METHOD("set_floor_cap", "v"), &FrameBudgetNative::set_floor_cap);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "floor_cap"), "set_floor_cap", "get_floor_cap");

	ClassDB::bind_method(D_METHOD("get_spent_aware"), &FrameBudgetNative::get_spent_aware);
	ClassDB::bind_method(D_METHOD("set_spent_aware", "v"), &FrameBudgetNative::set_spent_aware);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "spent_aware"), "set_spent_aware", "get_spent_aware");

	ClassDB::bind_method(D_METHOD("get_predict"), &FrameBudgetNative::get_predict);
	ClassDB::bind_method(D_METHOD("set_predict", "v"), &FrameBudgetNative::set_predict);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "predict"), "set_predict", "get_predict");

	ClassDB::bind_method(D_METHOD("get_stream_joint"), &FrameBudgetNative::get_stream_joint);
	ClassDB::bind_method(D_METHOD("set_stream_joint", "v"), &FrameBudgetNative::set_stream_joint);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "stream_joint"), "set_stream_joint", "get_stream_joint");

	ClassDB::bind_method(D_METHOD("get_boost"), &FrameBudgetNative::get_boost);
	ClassDB::bind_method(D_METHOD("set_boost", "v"), &FrameBudgetNative::set_boost);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "boost"), "set_boost", "get_boost");

	ClassDB::bind_method(D_METHOD("get_test_no_deadline"), &FrameBudgetNative::get_test_no_deadline);
	ClassDB::bind_method(D_METHOD("set_test_no_deadline", "v"), &FrameBudgetNative::set_test_no_deadline);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "test_no_deadline"), "set_test_no_deadline", "get_test_no_deadline");

	ClassDB::bind_method(D_METHOD("get_measure_frame"), &FrameBudgetNative::get_measure_frame);
	ClassDB::bind_method(D_METHOD("set_measure_frame", "v"), &FrameBudgetNative::set_measure_frame);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "measure_frame"), "set_measure_frame", "get_measure_frame");

	ClassDB::bind_method(D_METHOD("get_test_spent_other_usec"), &FrameBudgetNative::get_test_spent_other_usec);
	ClassDB::bind_method(D_METHOD("set_test_spent_other_usec", "v"), &FrameBudgetNative::set_test_spent_other_usec);
	ADD_PROPERTY(PropertyInfo(Variant::INT, "test_spent_other_usec"), "set_test_spent_other_usec", "get_test_spent_other_usec");

	ClassDB::bind_method(D_METHOD("get_test_other_usec"), &FrameBudgetNative::get_test_other_usec);
	ClassDB::bind_method(D_METHOD("set_test_other_usec", "v"), &FrameBudgetNative::set_test_other_usec);
	ADD_PROPERTY(PropertyInfo(Variant::INT, "test_other_usec"), "set_test_other_usec", "get_test_other_usec");

	ClassDB::bind_method(D_METHOD("get_pool"), &FrameBudgetNative::get_pool);
	ClassDB::bind_method(D_METHOD("set_pool", "v"), &FrameBudgetNative::set_pool);
	ADD_PROPERTY(PropertyInfo(Variant::INT, "pool"), "set_pool", "get_pool");

	ClassDB::bind_method(D_METHOD("get_used_total"), &FrameBudgetNative::get_used_total);
	ClassDB::bind_method(D_METHOD("set_used_total", "v"), &FrameBudgetNative::set_used_total);
	ADD_PROPERTY(PropertyInfo(Variant::INT, "used_total"), "set_used_total", "get_used_total");

	ClassDB::bind_method(D_METHOD("get_other_usec"), &FrameBudgetNative::get_other_usec);
	ClassDB::bind_method(D_METHOD("set_other_usec", "v"), &FrameBudgetNative::set_other_usec);
	ADD_PROPERTY(PropertyInfo(Variant::INT, "other_usec"), "set_other_usec", "get_other_usec");

	ClassDB::bind_method(D_METHOD("get_other_ema"), &FrameBudgetNative::get_other_ema);
	ClassDB::bind_method(D_METHOD("set_other_ema", "v"), &FrameBudgetNative::set_other_ema);
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "other_ema"), "set_other_ema", "get_other_ema");

	ClassDB::bind_method(D_METHOD("get_frame"), &FrameBudgetNative::get_frame);
	ClassDB::bind_method(D_METHOD("set_frame", "v"), &FrameBudgetNative::set_frame);
	ADD_PROPERTY(PropertyInfo(Variant::INT, "frame"), "set_frame", "get_frame");

	ClassDB::bind_method(D_METHOD("get_frame_start"), &FrameBudgetNative::get_frame_start);
	ClassDB::bind_method(D_METHOD("set_frame_start", "v"), &FrameBudgetNative::set_frame_start);
	ADD_PROPERTY(PropertyInfo(Variant::INT, "frame_start"), "set_frame_start", "get_frame_start");

	ClassDB::bind_method(D_METHOD("get_end_frame"), &FrameBudgetNative::get_end_frame);
	ClassDB::bind_method(D_METHOD("set_end_frame", "v"), &FrameBudgetNative::set_end_frame);
	ADD_PROPERTY(PropertyInfo(Variant::INT, "end_frame"), "set_end_frame", "get_end_frame");

	ClassDB::bind_method(D_METHOD("get_end_usec"), &FrameBudgetNative::get_end_usec);
	ClassDB::bind_method(D_METHOD("set_end_usec", "v"), &FrameBudgetNative::set_end_usec);
	ADD_PROPERTY(PropertyInfo(Variant::INT, "end_usec"), "set_end_usec", "get_end_usec");
}
