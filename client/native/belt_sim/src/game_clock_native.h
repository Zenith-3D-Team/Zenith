#pragma once
// SPDX-License-Identifier: GPL-3.0-or-later
// Native port of client/scripts/world/game_clock.gd.

#include <godot_cpp/classes/ref_counted.hpp>

#include <vector>

namespace godot {

class GameClockNative : public RefCounted {
	GDCLASS(GameClockNative, RefCounted)

public:
	static constexpr double DELAY_SENDS = 2.0;
	static constexpr double RATE_WINDOW = 0.5;
	static constexpr double RATE_WINDOW_SMOOTH = 1.0;
	static constexpr double RATE_MIN = 6.0;
	static constexpr double RATE_MAX = 600.0;
	static constexpr int RESYNC_WINDOWS = 3;
	static constexpr double RESYNC_OFF = 0.1;
	static constexpr double RESYNC_AGREE = 0.15;
	static constexpr double GAP_MAX = 120.0;

private:
	double tick_ = -1.0;
	double newest_ = -1.0;
	double gap_ = 2.0;
	double rate_ = 60.0;
	double ease_ = 0.25;

	double anchor_k_ = -1.0;
	double anchor_t_ = 0.0;
	double now_ = 0.0;
	double newest_t_ = 0.0;
	bool measured_ = false;
	std::vector<double> raw_;
	double gap_goal_ = -1.0;

	bool smooth_rate_ = true;
	bool resync_ = true;
	bool moment_hold_ = false;
	bool stall_lead_ = false;

	void _measure_rate(double p_k, double p_now);
	bool _resynced(double p_measured);

public:
	void heard(double p_k, double p_period = 0.0);
	void heard_sync(double p_k, double p_period, bool p_smooth_rate, bool p_resync, bool p_moment_hold);
	void tick_heard(double p_k);
	void tick_heard_sync(double p_k, bool p_smooth_rate, bool p_resync, bool p_moment_hold);
	double gap_goal() const;
	double advance(double p_delta);
	double advance_sync(double p_delta, bool p_smooth_rate, bool p_resync, bool p_moment_hold);

	double get_tick() const { return tick_; }
	void set_tick(double p_v) { tick_ = p_v; }
	double get_newest() const { return newest_; }
	void set_newest(double p_v) { newest_ = p_v; }
	double get_gap() const { return gap_; }
	void set_gap(double p_v) { gap_ = p_v; }
	double get_rate() const { return rate_; }
	void set_rate(double p_v) { rate_ = p_v; }
	double get_ease() const { return ease_; }
	void set_ease(double p_v) { ease_ = p_v; }

	bool get_smooth_rate() const { return smooth_rate_; }
	void set_smooth_rate(bool p_v) { smooth_rate_ = p_v; }
	bool get_resync() const { return resync_; }
	void set_resync(bool p_v) { resync_ = p_v; }
	bool get_moment_hold() const { return moment_hold_; }
	void set_moment_hold(bool p_v) { moment_hold_ = p_v; }
	bool get_stall_lead() const { return stall_lead_; }
	void set_stall_lead(bool p_v) { stall_lead_ = p_v; }

protected:
	static void _bind_methods();
};

} // namespace godot
