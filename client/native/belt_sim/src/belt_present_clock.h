#pragma once
// SPDX-License-Identifier: GPL-3.0-or-later
// Deterministic Belt V2 presentation follow-clock with smooth [0.96, 1.04] steering,
// zero extrapolation past cap_tick, and bounded stall recovery.

#include <godot_cpp/classes/ref_counted.hpp>

#include <vector>

namespace godot {

class BeltPresentClock : public RefCounted {
	GDCLASS(BeltPresentClock, RefCounted)

public:
	static constexpr int FC_WINDOW = 120;
	static constexpr double FC_SLEW = 0.25;
	static constexpr double FC_RATE = 0.125;

private:
	bool clock_align_ = true;
	double draw_edge_ = 12.0;
	double draw_catchup_ = 12.0;
	bool draw_floor_ = true;

	double fc_delay_ = 0.0;
	double fc_target_ = -1.0e18;
	double fc_last_ = -1.0e18;
	double fc_floor_ = -1.0e18;
	double fc_ct_ = -1.0e18;
	std::vector<double> fc_need_;
	int fc_i_ = 0;
	int fc_excess_frames_ = 0;

	double req_tick_ = -1.0;
	double presented_tick_ = -1.0;
	double rate_scale_ = 1.0;
	double last_cap_tick_ = -1.0;
	double last_tables_from_ = -1.0e18;

public:
	BeltPresentClock();

	void reset();
	double follow(double p_target, double p_cap_tick, double p_tables_from = -1.0e18);
	double compute_direct_target(double p_game_tick, double p_game_gap, double p_margin = 12.0) const;
	void mark_presented(double p_tick) { presented_tick_ = p_tick; }

	bool get_clock_align() const { return clock_align_; }
	void set_clock_align(bool p_on) { clock_align_ = p_on; }
	double get_draw_edge() const { return draw_edge_; }
	void set_draw_edge(double p_v) { draw_edge_ = p_v; }
	double get_draw_catchup() const { return draw_catchup_; }
	void set_draw_catchup(double p_v) { draw_catchup_ = p_v; }
	bool get_draw_floor() const { return draw_floor_; }
	void set_draw_floor(bool p_on) { draw_floor_ = p_on; }

	double get_req_tick() const { return req_tick_; }
	double get_presented_tick() const { return presented_tick_; }
	double get_delay() const { return fc_delay_; }
	double get_rate_scale() const { return rate_scale_; }
	double get_cap_tick() const { return last_cap_tick_; }
	double get_tables_from() const { return last_tables_from_; }

protected:
	static void _bind_methods();
};

} // namespace godot
