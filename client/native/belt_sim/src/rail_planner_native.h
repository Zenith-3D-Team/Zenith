#pragma once
// SPDX-License-Identifier: GPL-3.0-or-later
// Native A* rail planner and obstacle-grid cache for rail_planner.gd & rail_obstacles.gd.
// Uses a binary min-heap (std::priority_queue) and packed 64-bit integer state keys (x, y, dir).

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_vector2_array.hpp>
#include <godot_cpp/variant/string.hpp>
#include <godot_cpp/variant/vector2.hpp>
#include <godot_cpp/variant/vector2i.hpp>

#include <array>
#include <cstdint>
#include <unordered_map>
#include <vector>

namespace godot {

class RailPlannerNative : public RefCounted {
	GDCLASS(RailPlannerNative, RefCounted)

public:
	static constexpr int NUM_DIRS = 16;
	static constexpr int CHUNK = 32;
	static constexpr int MAX_PIECES = 120;
	static constexpr float MAX_REACH = 120.0f;

	// Parses rail_extensions.json ("ext" table), precomputing step costs and covered tile offsets.
	void set_extensions(const Dictionary &p_data);
	bool has_extensions() const { return _ext_loaded; }

	// Populates C++ 32x32 obstacle grids (Vector2i chunk -> PackedByteArray) with owner/revision tag.
	void set_obstacles(const Dictionary &p_chunks, int64_t p_owner_id = 0, int64_t p_rev = 0);
	void set_obstacle_chunk(Vector2i p_chunk, const PackedByteArray &p_grid);
	void erase_obstacle_chunk(Vector2i p_chunk);
	void clear_obstacles();
	int64_t obstacles_owner() const { return _obs_owner_id; }
	int64_t obstacles_rev() const { return _obs_rev; }

	// Direct grid & geometry helpers (for tests and callers).
	bool is_tile_blocked(Vector2i p_tile) const;
	PackedVector2Array piece_tiles(int p_dir, int p_index) const;

	// A* search over Factorio's rail extensions.
	// If p_use_obstacles is true: uses p_avoid's _merged_grid / C++ _obs_chunks when available,
	// or falls back to p_avoid.blocked() / p_avoid.piece_blocked() for custom mock objects.
	Array find_path(Vector2i p_start, int p_dir, int p_layer, Vector2 p_goal,
			int p_max_expansions, float p_avoid_weight,
			const Variant &p_avoid = Variant(), bool p_use_obstacles = false);

	// The path from an end on p_layer (0 ground, 1 elevated) to a rail end on the other layer, over one ramp:
	// it ends on p_goal exactly, travelling in one of p_goal_dirs. The pieces are as find_path's; a ramp's has
	// no "ext". Empty when none is found in the budget.
	Array find_path_to_layer(Vector2i p_start, int p_dir, int p_layer, Vector2i p_goal,
			const PackedInt32Array &p_goal_dirs, int p_max_expansions, float p_weight) const;

protected:
	static void _bind_methods();

private:
	struct ExtEntry {
		String name;
		String elevated_name;
		int rail_dir = 0;
		int dx = 0;
		int dy = 0;
		int goal_dir = 0;
		int goal_dx = 0;
		int goal_dy = 0;
		double step_cost = 0.0;
		std::vector<Vector2i> tiles;
		Array raw; // kept for mock avoid.piece_blocked() fallback
	};

	std::array<std::vector<ExtEntry>, NUM_DIRS> _ext;
	bool _ext_loaded = false;

	// Obstacle grid cache: chunk_key(cx, cy) -> empty (unheld) or 1024-byte 32x32 grid.
	int64_t _obs_owner_id = 0;
	int64_t _obs_rev = 0;
	std::unordered_map<int64_t, std::vector<uint8_t>> _obs_chunks;
	std::unordered_map<uint64_t, uint8_t> _obs_piece_cache;
	int32_t _last_cx = 0x3fffffff;
	int32_t _last_cy = 0x3fffffff;
	const std::vector<uint8_t> *_last_grid = nullptr;

	bool _grid_tile_blocked(int p_tx, int p_ty, Object *p_grid_source);
	bool _grid_piece_blocked(int p_fx, int p_fy, int p_dir, int p_index, Object *p_grid_source);
};

} // namespace godot
