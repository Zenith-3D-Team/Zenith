#pragma once
// SPDX-License-Identifier: GPL-3.0-or-later
// movers.gd's simulated-robot grid sweep on a C++ copy of its state (lt-main-trim step 2). movers.gd tells it as
// they change: which units are simulated (in _sim_movers' order), each one's record slot, whether it is recorded,
// the tick it was last heard, whether it is a swarm robot and its grid cell. sweep() does the GDScript loop's work: a
// slice of the units a frame, the ones quiet too long given back to be removed, the recorded ones' positions from
// their records (as mover_records.gd's batch_positions: the records' native store, else MoversNative.positions), and only the robots whose grid cell changed (all of them while the remote
// view's fog is on) handed back to movers.gd. The last position swept is kept for a robot's target when the fog
// comes on (target_of).

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/templates/hash_map.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_int64_array.hpp>
#include <godot_cpp/variant/packed_vector3_array.hpp>
#include <godot_cpp/variant/vector2i.hpp>
#include <godot_cpp/variant/vector3.hpp>

#include <cstdint>
#include <vector>

namespace godot {

class RobotSweepNative : public RefCounted {
	GDCLASS(RobotSweepNative, RefCounted)

	struct Entry {
		int slot = -1;
		bool recorded = false;
		bool bot = false;
		bool has_last = false;
		double heard = 0.0;
		Vector2i cell;
		Vector3 last;
	};
	HashMap<int64_t, Entry> map_;
	std::vector<int64_t> list_;
	int64_t at_ = 0;

public:
	// A unit simulated (_sim_movers[unit] = m) with its mover's fields now.
	void put(int64_t unit, int slot, bool recorded, double heard, bool bot, const Vector2i &cell);
	void erase(int64_t unit);
	// _sim_movers cleared, the sweep's list too.
	void clear();
	// A field of a simulated unit changed (nothing for other units).
	void set_slot(int64_t unit, int slot);
	void set_recorded(int64_t unit, bool recorded);
	void set_heard(int64_t unit, double heard);
	void set_bot(int64_t unit, bool bot);
	void set_cell(int64_t unit, const Vector2i &cell);
	// movers.gd set the robot's target itself: the swept one is older.
	void forget_target(int64_t unit);
	// The last swept position, null when none is newer than movers.gd's own.
	Variant target_of(int64_t unit) const;
	int size() const { return (int)map_.size(); }

	// One frame's slice (movers.gd's _sim_grid_sweep): [units quiet over `expire` ticks before `latest` (to be
	// removed), units handed back, their positions]. Handed back: every recorded unit picked while `fogging`,
	// otherwise the swarm robots whose cell (GRID tiles) changed.
	// `store`: the records' native store (MoversNative with store_positions) or null, then `movers_native` reads `data`.
	Array sweep(double latest, double expire, int slice, double grid, bool fogging, Object *store, Object *movers_native,
			const PackedFloat32Array &data, double c_even, double c_odd, double rate);

protected:
	static void _bind_methods();
};

} // namespace godot
