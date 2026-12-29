// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once
// BuildingJoinsNative: what joins what between buildings, kept as records come and go (building_joins.gd).
// - Heat: every connection of a heat buffer as (its own tile, the tile it leads onto); two that lead onto each
//   other are joined, whatever they belong to (heat pipe, reactor, heat exchanger).
// - Rails: every rail's two ends as (point, heading, layer); an end is open when no rail has one there facing back.
//   An open end is only reported once every chunk that could hold the rail joining it is there (settle's `ready`).
// Main thread only; owns no scene objects.

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_int64_array.hpp>
#include <godot_cpp/variant/vector2.hpp>
#include <godot_cpp/variant/vector2i.hpp>

#include <cstdint>
#include <unordered_map>
#include <unordered_set>
#include <vector>

namespace godot {

class BuildingJoinsNative : public RefCounted {
	GDCLASS(BuildingJoinsNative, RefCounted)

	struct HeatPort {
		int32_t ox, oy, nx, ny; // own tile, next tile
		int32_t bit;
	};
	struct HeatShape {
		std::vector<float> xy; // x, y a connection, facing north
		std::vector<int32_t> way; // 0, 4, 8, 12
	};
	struct Heat {
		std::vector<HeatPort> ports;
		int64_t mask = 0;
		bool sent = false;
	};
	struct RailEnd {
		int32_t x = 0, y = 0, dir = 0, layer = 0;
	};
	struct Rail {
		RailEnd ends[2];
		int32_t open = 0; // as last reported
	};
	struct Lead { // where the middle of a rail joining an end may be, from the end's point
		int32_t x, y;
	};

	std::unordered_map<int64_t, HeatShape> heat_shapes_;
	std::unordered_map<int64_t, Heat> heat_;
	std::unordered_map<uint64_t, std::vector<int64_t>> heat_ports_; // (own, next) -> ids
	std::unordered_set<int64_t> heat_dirty_;

	std::unordered_map<int64_t, std::vector<RailEnd>> rail_shapes_; // kind * 16 + dir -> its two ends
	std::unordered_map<int32_t, std::vector<Lead>> leads_; // heading * 2 + layer -> middles
	std::unordered_map<int64_t, Rail> rails_;
	std::unordered_map<uint64_t, std::vector<int64_t>> rail_ends_;
	std::unordered_set<int64_t> rail_dirty_;
	std::unordered_set<int64_t> rail_waiting_; // an open end whose neighbour chunk isn't there

	static uint64_t heat_key(int32_t ox, int32_t oy, int32_t nx, int32_t ny);
	static uint64_t end_key(const RailEnd &e, bool back);
	void touch_heat(const HeatPort &p);
	void touch_rail(const RailEnd &e);
	bool joined(int64_t id, const RailEnd &e) const;
	void chunks_of(const RailEnd &e, std::unordered_set<uint64_t> &out) const;

protected:
	static void _bind_methods();

public:
	void clear();

	void set_heat_shape(int64_t p_proto, const PackedFloat32Array &p_xyway);
	void clear_heat(); // the shapes too
	bool has_heat_shape(int64_t p_proto) const { return heat_shapes_.count(p_proto) != 0; }
	void add_heat(int64_t p_id, int64_t p_proto, int p_dir, bool p_mirrored, const Vector2 &p_pos);
	bool remove_heat(int64_t p_id);
	// Whether something on tile `own` has a heat connection leading onto the neighbouring tile `next`.
	bool heat_leads(const Vector2i &p_own, const Vector2i &p_next) const;
	// [id, mask of joined connections (a bit each, by its index), ...] of what changed since the last call.
	PackedInt64Array take_heat();

	// p_ends: x, y, heading, layer of each end, from the rail's middle.
	void set_rail_shape(int p_kind, int p_dir, const PackedInt32Array &p_ends);
	void add_rail(int64_t p_id, int p_kind, int p_dir, int p_x, int p_y);
	bool remove_rail(int64_t p_id);
	bool rails_pending() const { return !rail_dirty_.empty(); }
	bool rails_waiting() const { return !rail_waiting_.empty(); }
	// The chunks (cx, cy, ...) that settle_rails needs to know about.
	PackedInt32Array ask_chunks() const;
	// p_chunks as ask_chunks gave them, p_ready 1 for each that is there whole.
	// [id, open ends (1 the first, 2 the second), ...] of the rails whose open ends changed.
	PackedInt64Array settle_rails(const PackedInt32Array &p_chunks, const PackedByteArray &p_ready);
	int rail_count() const { return (int)rails_.size(); }
};

} // namespace godot
