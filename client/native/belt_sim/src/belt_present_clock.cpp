// SPDX-License-Identifier: GPL-3.0-or-later
#include "belt_present_clock.h"

#include <godot_cpp/classes/os.hpp>
#include <godot_cpp/core/class_db.hpp>

#include <algorithm>
#include <cmath>
#include <cstdint>

using namespace godot;

namespace {

inline double clampd(double v, double lo, double hi) {
	return v < lo ? lo : (v > hi ? hi : v);
}

} // namespace

BeltPresentClock::BeltPresentClock() {
	OS *os = OS::get_singleton();
	if (os != nullptr) {
		auto scan = [&](const PackedStringArray &args) {
			for (int64_t i = 0; i < args.size(); ++i) {
				const String a = args[i];
				if (a == "--belt-v2-clock-align=off" || a == "--belt-v2-clock-align=false" || a == "--belt-v2-clock-align=0") {
					clock_align_ = false;
				} else if (a == "--belt-v2-clock-align=on" || a == "--belt-v2-clock-align=true" || a == "--belt-v2-clock-align=1" || a == "--belt-v2-clock-align") {
					clock_align_ = true;
				}
			}
		};
		scan(os->get_cmdline_args());
		scan(os->get_cmdline_user_args());
	}
}

void BeltPresentClock::reset() {
	fc_delay_ = 0.0;
	fc_target_ = -1.0e18;
	fc_last_ = -1.0e18;
	fc_floor_ = -1.0e18;
	fc_ct_ = -1.0e18;
	fc_need_.clear();
	fc_i_ = 0;
	fc_excess_frames_ = 0;
	req_tick_ = -1.0;
	presented_tick_ = -1.0;
	rate_scale_ = 1.0;
	last_cap_tick_ = -1.0;
	last_tables_from_ = -1.0e18;
}

double BeltPresentClock::compute_direct_target(double p_game_tick, double p_game_gap, double p_margin) const {
	if (p_game_tick < 0.0) {
		return -1.0;
	}
	return p_game_tick - p_game_gap - p_margin;
}

double BeltPresentClock::follow(double p_target, double p_cap_tick, double p_tables_from) {
	const double ct = p_cap_tick;
	last_cap_tick_ = ct;
	last_tables_from_ = p_tables_from;

	const bool first_or_jump = (fc_last_ < -1.0e17) || (ct < fc_ct_ - 60.0) || (ct - fc_ct_ > 600.0);
	if (ct < fc_ct_ || ct - fc_ct_ > 600.0) {
		fc_floor_ = ct;
	}
	fc_ct_ = ct;

	const double lim = std::max(ct - draw_edge_, std::min(fc_floor_, ct));
	const double soft_ceiling = std::max(lim, ct - draw_edge_ * 0.5);
	const double need = p_target - lim;
	const double step = (fc_target_ > -1.0e17) ? std::max(0.0, p_target - fc_target_) : 0.0;
	fc_target_ = p_target;

	if (int(fc_need_.size()) != FC_WINDOW || first_or_jump) {
		fc_need_.assign(FC_WINDOW, need);
		fc_delay_ = std::max(0.0, need);
		fc_i_ = 0;
		fc_excess_frames_ = 0;
	}
	fc_need_[size_t(fc_i_)] = need;
	fc_i_ = (fc_i_ + 1) % FC_WINDOW;

	double peak = need;
	for (double v : fc_need_) {
		peak = std::max(peak, v);
	}
	const double want = std::max(0.0, peak);
	const double catchup_drop = fc_delay_ - want;
	if (clock_align_ && draw_catchup_ > 0.0 && catchup_drop > 4.0) {
		fc_excess_frames_++;
	} else {
		fc_excess_frames_ = 0;
	}
	const bool sustained_catchup = clock_align_ && draw_catchup_ > 0.0 && fc_excess_frames_ > FC_WINDOW / 2;
	const bool did_catchup = std::abs(want - fc_delay_) > 600.0 || (draw_catchup_ > 0.0 && catchup_drop > draw_catchup_);
	if (did_catchup) {
		fc_delay_ = want;
		fc_excess_frames_ = 0;
	} else if (sustained_catchup) {
		const double drain = std::min(catchup_drop, std::max(0.5, catchup_drop / 8.0));
		fc_delay_ -= drain;
	} else {
		const double rate = clampd(std::abs(want - fc_delay_) / std::max(1.0, draw_edge_), FC_RATE * 0.25, FC_RATE);
		const double slew = std::min(FC_SLEW, rate * step);
		fc_delay_ += clampd(want - fc_delay_, -slew, slew);
	}

	double t = p_target - fc_delay_;

	if (!clock_align_) {
		// Legacy behavior: hard clamp at ct - draw_edge * 0.5
		if (t > soft_ceiling) {
			t = soft_ceiling;
			fc_delay_ = p_target - t;
		}
		if (t < fc_last_ && fc_last_ <= ct && fc_last_ - t < 600.0) {
			t = fc_last_;
			fc_delay_ = std::max(0.0, p_target - t);
		}
		if (draw_floor_ && p_tables_from > -1.0e17 && t < p_tables_from) {
			t = std::min(p_tables_from, ct);
			fc_delay_ = std::max(0.0, p_target - t);
		}
		fc_last_ = t;
		req_tick_ = t;
		rate_scale_ = 1.0;
		return t;
	}

	// Clock-align mode: lift hard clamp from ct - 6.0 to cap_tick_, using soft_ceiling ONLY
	// to steer playback rate smoothly in [0.96, 1.04].
	if (!first_or_jump && !did_catchup && !sustained_catchup && fc_last_ > -1.0e17 && step > 0.0 && step <= 4.0 && t > fc_last_) {
		const double err = t - fc_last_;
		if (t > soft_ceiling && fc_last_ + step > soft_ceiling && err <= 4.0) {
			const double reserve = std::max(1.0, ct - soft_ceiling);
			const double over = clampd((t - soft_ceiling) / reserve, 0.0, 1.0);
			rate_scale_ = 1.0 - 0.04 * over;
			t = fc_last_ + std::min(err, step * rate_scale_);
		} else if (t <= soft_ceiling && err > step * (1.0 + FC_RATE) + 1e-6 && err - step <= 1.0) {
			const double gain = clampd((err - step) / std::max(1.0, draw_edge_ * 0.5), 0.0, 1.0);
			rate_scale_ = 1.0 + 0.04 * gain;
			t = fc_last_ + std::min(err, step * rate_scale_);
		} else {
			rate_scale_ = 1.0;
		}
	} else {
		rate_scale_ = 1.0;
	}

	// Cap single-frame forward step to min(4.0, cap_tick_ - req_tick) unless req_tick < tables_from,
	// first/rewind/huge jump, or post-join giant (>200-tick) worker-backlog catchup (--belt-v2-draw-catchup).
	const bool huge_worker_catchup = did_catchup && draw_catchup_ > 0.0 && catchup_drop > 200.0;
	if (!first_or_jump && !huge_worker_catchup && fc_last_ > -1.0e17 && t > fc_last_) {
		const bool below_tables = (draw_floor_ && p_tables_from > -1.0e17 && fc_last_ < p_tables_from);
		if (!below_tables) {
			const double max_frame_step = std::min(4.0, std::max(0.0, ct - fc_last_));
			if (t - fc_last_ > max_frame_step) {
				t = fc_last_ + max_frame_step;
			}
		}
	}

	// Strictly enforce <= cap_tick_ (zero extrapolation past cap_tick_).
	if (t >= ct) {
		t = ct;
		fc_delay_ = std::max(0.0, p_target - t);
	}

	// Monotonicity (except reset / attach / large rewind).
	if (fc_last_ > -1.0e17 && t < fc_last_ && fc_last_ <= ct && fc_last_ - t < 600.0) {
		t = fc_last_;
		fc_delay_ = std::max(0.0, p_target - t);
	}

	// Enforce tables_from <= req_tick <= cap_tick_ when tables_from <= cap_tick_.
	if (draw_floor_ && p_tables_from > -1.0e17 && t < p_tables_from) {
		t = std::min(p_tables_from, ct);
		fc_delay_ = std::max(0.0, p_target - t);
	}

	fc_last_ = t;
	req_tick_ = t;
	return t;
}

void BeltPresentClock::_bind_methods() {
	ClassDB::bind_method(D_METHOD("reset"), &BeltPresentClock::reset);
	ClassDB::bind_method(D_METHOD("follow", "target", "cap_tick", "tables_from"), &BeltPresentClock::follow, DEFVAL(-1.0e18));
	ClassDB::bind_method(D_METHOD("compute_direct_target", "game_tick", "game_gap", "margin"), &BeltPresentClock::compute_direct_target, DEFVAL(12.0));
	ClassDB::bind_method(D_METHOD("mark_presented", "tick"), &BeltPresentClock::mark_presented);

	ClassDB::bind_method(D_METHOD("get_clock_align"), &BeltPresentClock::get_clock_align);
	ClassDB::bind_method(D_METHOD("set_clock_align", "on"), &BeltPresentClock::set_clock_align);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "clock_align"), "set_clock_align", "get_clock_align");

	ClassDB::bind_method(D_METHOD("get_draw_edge"), &BeltPresentClock::get_draw_edge);
	ClassDB::bind_method(D_METHOD("set_draw_edge", "v"), &BeltPresentClock::set_draw_edge);
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "draw_edge"), "set_draw_edge", "get_draw_edge");

	ClassDB::bind_method(D_METHOD("get_draw_catchup"), &BeltPresentClock::get_draw_catchup);
	ClassDB::bind_method(D_METHOD("set_draw_catchup", "v"), &BeltPresentClock::set_draw_catchup);
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "draw_catchup"), "set_draw_catchup", "get_draw_catchup");

	ClassDB::bind_method(D_METHOD("get_draw_floor"), &BeltPresentClock::get_draw_floor);
	ClassDB::bind_method(D_METHOD("set_draw_floor", "on"), &BeltPresentClock::set_draw_floor);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "draw_floor"), "set_draw_floor", "get_draw_floor");

	ClassDB::bind_method(D_METHOD("get_req_tick"), &BeltPresentClock::get_req_tick);
	ClassDB::bind_method(D_METHOD("get_presented_tick"), &BeltPresentClock::get_presented_tick);
	ClassDB::bind_method(D_METHOD("get_delay"), &BeltPresentClock::get_delay);
	ClassDB::bind_method(D_METHOD("get_rate_scale"), &BeltPresentClock::get_rate_scale);
	ClassDB::bind_method(D_METHOD("get_cap_tick"), &BeltPresentClock::get_cap_tick);
	ClassDB::bind_method(D_METHOD("get_tables_from"), &BeltPresentClock::get_tables_from);
}
