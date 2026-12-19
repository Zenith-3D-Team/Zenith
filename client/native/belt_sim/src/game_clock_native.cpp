// SPDX-License-Identifier: GPL-3.0-or-later
#include "game_clock_native.h"

#include <godot_cpp/core/class_db.hpp>

#include <algorithm>
#include <cmath>

using namespace godot;

namespace {

inline double clampd(double v, double lo, double hi) {
	return v < lo ? lo : (v > hi ? hi : v);
}

inline double lerpd(double a, double b, double t) {
	return a + (b - a) * t;
}

} // namespace

void GameClockNative::heard(double p_k, double p_period) {
	const double now = now_;
	if (p_k <= newest_ && tick_ >= 0.0) {
		return;
	}
	if (p_period > 0.0) {
		gap_goal_ = clampd(p_period, 1.0, GAP_MAX);
	} else if (newest_ >= 0.0 && p_k - newest_ <= 60.0) {
		gap_ = lerpd(gap_, clampd(p_k - newest_, 1.0, 30.0), 0.2);
		gap_goal_ = -1.0;
	}
	newest_ = p_k;
	newest_t_ = now;
	if (tick_ < 0.0 || p_k < tick_ - 60.0 || p_k > tick_ + std::max(300.0, gap_ * 4.0)) {
		if (moment_hold_ && tick_ >= 0.0) {
			anchor_k_ = p_k;
			anchor_t_ = now;
			return;
		}
		tick_ = p_k;
		if (gap_goal_ > 0.0) {
			gap_ = gap_goal_;
		}
		anchor_k_ = p_k;
		anchor_t_ = now;
		return;
	}
	_measure_rate(p_k, now);
}

void GameClockNative::heard_sync(double p_k, double p_period, bool p_smooth_rate, bool p_resync, bool p_moment_hold) {
	smooth_rate_ = p_smooth_rate;
	resync_ = p_resync;
	moment_hold_ = p_moment_hold;
	heard(p_k, p_period);
}

void GameClockNative::_measure_rate(double p_k, double p_now) {
	const double span = p_now - anchor_t_;
	if (span > 2.0) {
		anchor_k_ = p_k;
		anchor_t_ = p_now;
		return;
	}
	const double win = smooth_rate_ ? RATE_WINDOW_SMOOTH : RATE_WINDOW;
	if (span >= win) {
		double measured = (p_k - anchor_k_) / span;
		if (smooth_rate_ && measured_ && resync_ && _resynced(measured)) {
			anchor_k_ = p_k;
			anchor_t_ = p_now;
			return;
		}
		if (smooth_rate_ && measured_) {
			measured = clampd(measured, rate_ * 0.75, rate_ * 1.33);
			rate_ = clampd(lerpd(rate_, measured, 0.15), RATE_MIN, RATE_MAX);
		} else if (smooth_rate_) {
			rate_ = clampd(measured, 15.0, 66.0);
		} else {
			rate_ = clampd(!measured_ ? measured : lerpd(rate_, measured, 0.3), RATE_MIN, RATE_MAX);
		}
		measured_ = true;
		anchor_k_ = p_k;
		anchor_t_ = p_now;
	}
}

bool GameClockNative::_resynced(double p_measured) {
	raw_.push_back(p_measured);
	if ((int)raw_.size() > RESYNC_WINDOWS) {
		raw_.erase(raw_.begin());
	}
	if ((int)raw_.size() < RESYNC_WINDOWS) {
		return false;
	}
	std::vector<double> sorted = raw_;
	std::sort(sorted.begin(), sorted.end());
	const double med = sorted[RESYNC_WINDOWS / 2];
	if (med <= 0.0) {
		return false;
	}
	for (double m : raw_) {
		if (std::abs(m - med) > med * RESYNC_AGREE || std::abs(m - rate_) <= rate_ * RESYNC_OFF) {
			return false;
		}
	}
	rate_ = clampd(med, RATE_MIN, RATE_MAX);
	raw_.clear();
	return true;
}

void GameClockNative::tick_heard(double p_k) {
	if (tick_ < 0.0) {
		heard(p_k, 2.0);
		return;
	}
	const double now = now_;
	if (p_k <= newest_) {
		return;
	}
	newest_ = p_k;
	newest_t_ = now;
	if (p_k < tick_ - 60.0 || p_k > tick_ + std::max(300.0, gap_ * 4.0)) {
		if (moment_hold_) {
			anchor_k_ = p_k;
			anchor_t_ = now;
			return;
		}
		tick_ = p_k;
		anchor_k_ = p_k;
		anchor_t_ = now;
		return;
	}
	_measure_rate(p_k, now);
}

void GameClockNative::tick_heard_sync(double p_k, bool p_smooth_rate, bool p_resync, bool p_moment_hold) {
	smooth_rate_ = p_smooth_rate;
	resync_ = p_resync;
	moment_hold_ = p_moment_hold;
	tick_heard(p_k);
}

double GameClockNative::gap_goal() const {
	return gap_goal_ > 0.0 ? gap_goal_ : gap_;
}

double GameClockNative::advance(double p_delta) {
	now_ += p_delta;
	if (tick_ < 0.0) {
		return -1.0;
	}
	if (moment_hold_) {
		return tick_ - gap_ * DELAY_SENDS;
	}
	if (gap_goal_ > 0.0 && gap_ != gap_goal_) {
		const bool up = gap_goal_ > gap_;
		const double step = p_delta * rate_ * (up ? ease_ : 1.0);
		if (std::abs(gap_goal_ - gap_) <= step) {
			gap_ = gap_goal_;
		} else {
			gap_ += (gap_goal_ > gap_ ? step : -step);
		}
	}
	const double expected = newest_ + (now_ - newest_t_) * rate_;
	const double steer = smooth_rate_ ? 0.75 : 2.0;
	tick_ += p_delta * rate_ + (expected - tick_) * std::min(1.0, p_delta * steer);
	const double upper_hold = stall_lead_
		? std::max(newest_ + gap_ * DELAY_SENDS, newest_ + gap_ + 6.0)
		: (newest_ + gap_ * DELAY_SENDS);
	tick_ = std::min(tick_, upper_hold);
	return tick_ - gap_ * DELAY_SENDS;
}

double GameClockNative::advance_sync(double p_delta, bool p_smooth_rate, bool p_resync, bool p_moment_hold) {
	smooth_rate_ = p_smooth_rate;
	resync_ = p_resync;
	moment_hold_ = p_moment_hold;
	return advance(p_delta);
}

void GameClockNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("heard", "k", "period"), &GameClockNative::heard, DEFVAL(0.0));
	ClassDB::bind_method(D_METHOD("heard_sync", "k", "period", "smooth_rate", "resync", "moment_hold"), &GameClockNative::heard_sync);
	ClassDB::bind_method(D_METHOD("tick_heard", "k"), &GameClockNative::tick_heard);
	ClassDB::bind_method(D_METHOD("tick_heard_sync", "k", "smooth_rate", "resync", "moment_hold"), &GameClockNative::tick_heard_sync);
	ClassDB::bind_method(D_METHOD("gap_goal"), &GameClockNative::gap_goal);
	ClassDB::bind_method(D_METHOD("advance", "delta"), &GameClockNative::advance);
	ClassDB::bind_method(D_METHOD("advance_sync", "delta", "smooth_rate", "resync", "moment_hold"), &GameClockNative::advance_sync);

	ClassDB::bind_method(D_METHOD("get_tick"), &GameClockNative::get_tick);
	ClassDB::bind_method(D_METHOD("set_tick", "v"), &GameClockNative::set_tick);
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "tick"), "set_tick", "get_tick");

	ClassDB::bind_method(D_METHOD("get_newest"), &GameClockNative::get_newest);
	ClassDB::bind_method(D_METHOD("set_newest", "v"), &GameClockNative::set_newest);
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "newest"), "set_newest", "get_newest");

	ClassDB::bind_method(D_METHOD("get_gap"), &GameClockNative::get_gap);
	ClassDB::bind_method(D_METHOD("set_gap", "v"), &GameClockNative::set_gap);
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "gap"), "set_gap", "get_gap");

	ClassDB::bind_method(D_METHOD("get_rate"), &GameClockNative::get_rate);
	ClassDB::bind_method(D_METHOD("set_rate", "v"), &GameClockNative::set_rate);
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "rate"), "set_rate", "get_rate");

	ClassDB::bind_method(D_METHOD("get_ease"), &GameClockNative::get_ease);
	ClassDB::bind_method(D_METHOD("set_ease", "v"), &GameClockNative::set_ease);
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "ease"), "set_ease", "get_ease");

	ClassDB::bind_method(D_METHOD("get_smooth_rate"), &GameClockNative::get_smooth_rate);
	ClassDB::bind_method(D_METHOD("set_smooth_rate", "v"), &GameClockNative::set_smooth_rate);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "smooth_rate"), "set_smooth_rate", "get_smooth_rate");

	ClassDB::bind_method(D_METHOD("get_resync"), &GameClockNative::get_resync);
	ClassDB::bind_method(D_METHOD("set_resync", "v"), &GameClockNative::set_resync);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "resync"), "set_resync", "get_resync");

	ClassDB::bind_method(D_METHOD("get_moment_hold"), &GameClockNative::get_moment_hold);
	ClassDB::bind_method(D_METHOD("set_moment_hold", "v"), &GameClockNative::set_moment_hold);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "moment_hold"), "set_moment_hold", "get_moment_hold");

	ClassDB::bind_method(D_METHOD("get_stall_lead"), &GameClockNative::get_stall_lead);
	ClassDB::bind_method(D_METHOD("set_stall_lead", "v"), &GameClockNative::set_stall_lead);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "stall_lead"), "set_stall_lead", "get_stall_lead");
}
