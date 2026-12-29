// SPDX-License-Identifier: GPL-3.0-or-later
// WorldStoreNative: C++ spatial & chunk entity store, prototype mirror, 2D/3D pickers,
// rail height grid, neighbour-join solver, and subscription/LOD band helpers.
#pragma once

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/callable.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_float64_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_int64_array.hpp>
#include <godot_cpp/variant/string.hpp>
#include <godot_cpp/variant/vector2.hpp>
#include <godot_cpp/variant/vector2i.hpp>
#include <godot_cpp/variant/vector3.hpp>

#include <cstdint>
#include <unordered_map>
#include <unordered_set>
#include <vector>

namespace godot {

class WorldStoreNative : public RefCounted {
	GDCLASS(WorldStoreNative, RefCounted)

public:
	static constexpr double PICK_CELL = 2.0;
	static constexpr double RAIL_CELL = 4.0;
	static constexpr int32_t CHUNK_SIZE = 32;
	static constexpr double RAMP_LENGTH = 16.0;
	static constexpr double AIM_FLAT = 0.05;
	static constexpr double AIM_REMNANT = 0.3;
	static constexpr double AIM_TIE = 0.01;
	static constexpr int32_t SECTORS = 8;
	static constexpr int32_t BEHIND = 3;
	static constexpr double LOD_LOOK_AGAIN = 0.03;
	static constexpr int32_t LOD_GEN_MSEC = 250;

	// ProtoDB PF_* flags (kept identical to scripts/world/protos.gd)
	static constexpr uint32_t PF_REMNANT = 1u << 0;
	static constexpr uint32_t PF_PIPE_FLUID = 1u << 1;
	static constexpr uint32_t PF_PIPE_PLAIN = 1u << 2;
	static constexpr uint32_t PF_PIPE_GROUND = 1u << 3;
	static constexpr uint32_t PF_PIPE_HEAT = 1u << 4;
	static constexpr uint32_t PF_PIPE_ANY = PF_PIPE_FLUID | PF_PIPE_GROUND | PF_PIPE_HEAT;
	static constexpr uint32_t PF_BELT = 1u << 5;
	static constexpr uint32_t PF_BELT_CAPPED = 1u << 6;
	static constexpr uint32_t PF_BELT_UNDER = 1u << 7;
	static constexpr uint32_t PF_WALL = 1u << 8;
	static constexpr uint32_t PF_GATE = 1u << 9;
	static constexpr uint32_t PF_WALL_ANY = PF_WALL | PF_GATE;
	static constexpr uint32_t PF_CARGO = 1u << 10;
	static constexpr uint32_t PF_CARGO_BAY = 1u << 11;
	static constexpr uint32_t PF_COMPUTED = 1u << 30;

	// Entity extra flags
	static constexpr uint32_t EF_HIDDEN = 1u << 0;
	static constexpr uint32_t EF_GHOST = 1u << 1;
	static constexpr uint32_t EF_TILE_GHOST = 1u << 2;
	static constexpr uint32_t EF_PC_MOD = 1u << 3;
	static constexpr uint32_t EF_BELT_OUT = 1u << 4;
	static constexpr uint32_t EF_BELT_LEFT = 1u << 5;
	static constexpr uint32_t EF_BELT_RIGHT = 1u << 6;

	// Packed join delta bitmask
	static constexpr int64_t JOIN_BELT_CHANGED = 1LL << 0;
	static constexpr int64_t JOIN_PIPE_MASK_CHANGED = 1LL << 1;
	static constexpr int64_t JOIN_PIPE_WINDOW_CHANGED = 1LL << 2;
	static constexpr int64_t JOIN_WALL_CHANGED = 1LL << 3;
	static constexpr int64_t JOIN_CARGO_CHANGED = 1LL << 4;

	// Prototype mirror
	void clear_protos();
	void set_entity_proto(int32_t id, const String &name, const String &type, int64_t flags,
			const Vector2 &box_min, const Vector2 &box_max, const Vector2i &tile_size,
			bool hidden = false, bool remnant = false, double height = -1.0);
	void set_entity_protos(const Array &list);
	void set_proto_height(int32_t id, double height);
	int32_t proto_count() const;
	double get_pick_reach() const;

	// Spatial & chunk entity store
	void clear_entities();
	int64_t upsert_entity(int64_t id, int32_t proto_id, int32_t fx, int32_t fy, int32_t dir,
			int32_t gh_proto_id = 0, int64_t extra_flags = 0, int32_t pipe_mask = -1);
	bool remove_entity(int64_t id);
	void set_entity_hidden(int64_t id, bool hidden);
	void set_entity_pipe_mask(int64_t id, int32_t pipe_mask);
	void unload_chunk(int32_t cx, int32_t cy, bool keep_cargo_left = true);
	void clear_chunk_cargo_left(int32_t cx, int32_t cy);
	void remove_cargo_left(int64_t id);
	int32_t entity_count() const;
	int32_t chunk_count() const;
	PackedInt64Array chunk_entities(int32_t cx, int32_t cy) const;
	// A chunk's entities of these prototypes: [prototype, x, y (1/256 tile), direction, ...]. Hidden ones left out.
	PackedInt32Array chunk_things(int32_t cx, int32_t cy, const PackedInt32Array &protos) const;
	// For each of the places [x, y, ...] (1/256 tile) the nearest entity of these prototypes less than `reach` away:
	// [prototype, x, y, ...], prototype 0 where there is none. Hidden ones left out.
	PackedInt32Array nearest_things(const PackedInt32Array &places, const PackedInt32Array &protos, int32_t reach) const;

	// Spatial queries & pickers
	int64_t pick_point(double x, double z) const;
	PackedInt64Array recs_at(double x, double z) const;
	PackedInt64Array entities_overlapping(double x0, double y0, double x1, double y1) const;
	Array pick_ray(const Vector3 &from, const Vector3 &dir, double limit, const Callable &ground_height_cb = Callable());
	double entity_height(int64_t id) const;
	double stand_height_at(double x, double z, int32_t mode = 0) const;
	double rail_height(double x, double z, double was, double elevated_track, double elevation) const;

	// Neighbour-join solver
	void set_belt_ends_enabled(bool enabled);
	Array compute_joins(const Variant &dirty_chunks = Variant());
	PackedInt64Array compute_joins_packed(const Variant &dirty_chunks = Variant());
	PackedInt32Array take_dirty_cargo_chunks();
	int64_t compute_cargo_mask(int32_t x0, int32_t y0, int32_t x1, int32_t y1, bool ghosts = false) const;
	PackedInt64Array unlink_pipes_around(int32_t tile_x, int32_t tile_y);

	// Subscription ring diff & LOD band sweep helpers
	Dictionary sub_ring_diff(const Vector2i &old_center, int32_t old_radius,
			const Vector2i &new_center, int32_t new_radius) const;
	Array sub_shift_rows(const Vector2i &old_center, const Vector2i &new_center,
			int32_t radius, const Array &sub_rows) const;
	PackedInt32Array sub_prio_order(int32_t radius, int32_t sector, const Vector2i &lead, bool walk_mode = true);
	Array sub_square_rows(const Vector2i &center, int32_t radius, const Array &row_grid) const;
	Dictionary lod_band_sweep(const Vector2i &center, int32_t lo, int32_t hi,
			int32_t start_ring, int32_t start_pos, int32_t max_cells,
			int32_t min_cx = -0x3fffffff, int32_t max_cx = 0x3fffffff,
			int32_t min_cy = -0x3fffffff, int32_t max_cy = 0x3fffffff) const;
	PackedInt32Array lod_bands_due(const PackedFloat64Array &band_state, const Vector3 &at,
			double p, bool ortho, int32_t gen, int64_t now_msec, double high, int32_t reach) const;

protected:
	static void _bind_methods();

private:
	enum ProtoKind : uint32_t {
		PK_HIDDEN = 1u << 0,
		PK_REMNANT = 1u << 1,
		PK_ENTITY_GHOST = 1u << 2,
		PK_RESOURCE = 1u << 3,
		PK_TILE_GHOST = 1u << 4,
		PK_GROUND_PICK = 1u << 5,
		PK_RAIL = 1u << 6,
		PK_ELEVATED_RAIL = 1u << 7,
		PK_RAIL_RAMP = 1u << 8,
		PK_WALK_ON = 1u << 9,
		PK_WALK_BELT = 1u << 10,
		PK_TRANSPORT_BELT = 1u << 11,
	};

	struct ProtoEntry {
		bool valid = false;
		int32_t id = 0;
		uint32_t flags = 0;
		uint32_t kind = 0;
		float box_min_x = 0.0f;
		float box_min_y = 0.0f;
		float box_max_x = 0.0f;
		float box_max_y = 0.0f;
		int32_t tile_w = 1;
		int32_t tile_h = 1;
		float fallback_height = 0.3f;
		float model_height = -1.0f;
		float rail_reach = 0.0f;
	};

	struct RailCellEntry {
		uint32_t slot = 0;
		uint8_t kind = 0; // 0 ground, 1 elevated, 2 ramp
		int32_t dir = 0;
		float pos_x = 0.0f;
		float pos_y = 0.0f;
		float reach_sq = 0.0f;
	};

	struct CargoRect {
		int32_t x0 = 0;
		int32_t y0 = 0;
		int32_t x1 = 0;
		int32_t y1 = 0;
		int32_t chunk_x = 0;
		int32_t chunk_y = 0;
		int64_t id = 0;
		bool ghost = false;
	};

	struct EntityEntry {
		bool active = false;
		int64_t id = 0;
		int32_t proto_id = 0;
		int32_t gh_proto_id = 0;
		int32_t fx = 0;
		int32_t fy = 0;
		float pos_x = 0.0f;
		float pos_y = 0.0f;
		int32_t dir = 0;
		int32_t chunk_x = 0;
		int32_t chunk_y = 0;
		uint32_t flags = 0;

		bool has_pc = false;
		bool has_wc = false;
		bool has_cb = false;
		uint8_t pipe_mask = 0;
		uint8_t pipe_window = 0;
		uint8_t wall_mask = 0;
		uint8_t wall_gmask = 0;
		uint8_t belt_ends = 0;
		uint32_t cargo_mask = 0;

		float rect_x0 = 0.0f;
		float rect_y0 = 0.0f;
		float rect_x1 = 0.0f;
		float rect_y1 = 0.0f;
		float pick_area = 0.0f;
		int32_t pick_cx0 = 0;
		int32_t pick_cy0 = 0;
		int32_t pick_cx1 = -1;
		int32_t pick_cy1 = -1;

		int32_t tile_x = 0;
		int32_t tile_y = 0;
		int32_t belt_tx0 = 0;
		int32_t belt_ty0 = 0;
		int32_t belt_tx1 = 0;
		int32_t belt_ty1 = 0;
		uint8_t belt_tile_count = 0;

		bool in_belt_grid = false;
		bool in_pipe_grid = false;
		bool in_wall_grid = false;
		bool in_cargo_grid = false;
		bool in_cargo_ghost_grid = false;
		bool in_rail_grid = false;
		int32_t rail_cx0 = 0;
		int32_t rail_cy0 = 0;
		int32_t rail_cx1 = -1;
		int32_t rail_cy1 = -1;
	};

	struct JoinDelta {
		int64_t id = 0;
		int64_t changed_bits = 0;
		uint8_t belt_ends = 0;
		int32_t pipe_mask = -1;
		int32_t wall_mask = -1;
		int32_t wall_gmask = 0;
		int32_t pipe_window = 0;
		int64_t cargo_mask = -1;
	};

	// Prototype storage
	std::vector<ProtoEntry> protos_;
	std::unordered_map<int32_t, ProtoEntry> protos_overflow_;
	int32_t proto_count_ = 0;
	float max_proto_reach_ = 0.0f;

	// Entity & spatial storage
	std::vector<EntityEntry> slots_;
	std::vector<uint32_t> free_slots_;
	std::unordered_map<int64_t, uint32_t> id_to_slot_;
	std::unordered_map<uint64_t, std::vector<uint32_t>> chunk_buckets_;
	std::unordered_map<uint64_t, std::vector<uint32_t>> pick_grid_;
	std::unordered_map<uint64_t, std::vector<RailCellEntry>> rail_grid_;

	// Join tile grids
	bool belt_ends_enabled_ = false;
	std::unordered_map<uint64_t, uint32_t> belt_grid_;
	std::unordered_map<uint64_t, uint32_t> pipe_grid_;
	std::unordered_map<uint64_t, uint32_t> wall_grid_;
	std::unordered_map<uint64_t, CargoRect> cargo_rects_; // key: slot or id -> CargoRect
	std::unordered_map<uint64_t, CargoRect> cargo_ghost_rects_;
	std::unordered_map<uint64_t, int32_t> cargo_tiles_;
	std::unordered_map<uint64_t, int32_t> cargo_ghost_tiles_;
	std::vector<CargoRect> cargo_left_;

	// Dirty join trackers
	std::unordered_set<uint64_t> dirty_belt_tiles_;
	std::unordered_set<uint64_t> dirty_pipe_tiles_;
	std::unordered_set<uint64_t> dirty_wall_tiles_;
	std::vector<CargoRect> dirty_cargo_rects_;
	std::vector<int32_t> last_dirty_cargo_chunks_;

	// Scratch buffers for zero-alloc ray/overlap/join deduplication
	mutable std::vector<uint32_t> stamp_gen_;
	mutable uint32_t stamp_cur_ = 0;

	// Cached priority order tables: key -> flat [dx, dy, ...]
	std::unordered_map<uint64_t, PackedInt32Array> prio_cache_;

	const ProtoEntry *find_proto(int32_t id) const;
	ProtoEntry *find_proto_mut(int32_t id);
	void update_proto_reach(const ProtoEntry &pe);
	void recompute_all_proto_reach();

	void detach_slot_grids(uint32_t slot, bool keep_cargo_left);
	void attach_slot_grids(uint32_t slot);
	void release_slot(uint32_t slot, bool keep_cargo_left);

	float slot_height(const EntityEntry &e) const;
	uint32_t next_stamp() const;
	void solve_joins_internal(const Variant &dirty_chunks, std::vector<JoinDelta> &out_deltas);
	uint8_t compute_belt_ends_for(const EntityEntry &e) const;
	bool belt_fed_at(const EntityEntry &r, int32_t tx, int32_t ty) const;
	bool belt_taken_at(const EntityEntry &r, int32_t tx, int32_t ty) const;
	bool cargo_tile_covered(int32_t tx, int32_t ty, bool ghosts) const;
	void add_cargo_rect_tiles(const CargoRect &rect, int32_t delta);
};

} // namespace godot
