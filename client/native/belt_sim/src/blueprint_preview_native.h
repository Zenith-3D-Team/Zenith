#pragma once
// SPDX-License-Identifier: GPL-3.0-or-later
// Native blueprint layout/join/collision/MultiMesh packer (blueprint_preview.gd),
// drag-build spatial steppers (drag_build.gd), and rail graph / signal-block solver (rail_blocks.gd).

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/callable.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/string.hpp>
#include <godot_cpp/variant/vector2.hpp>
#include <godot_cpp/variant/vector2i.hpp>

#include <array>
#include <cstdint>
#include <unordered_map>
#include <unordered_set>
#include <vector>

namespace godot {

class BlueprintPreviewNative : public RefCounted {
	GDCLASS(BlueprintPreviewNative, RefCounted)

public:
	// --- Blueprint Preview (blueprint_preview.gd) ---
	void bp_begin(const Array &p_entries, const Array &p_tiles, int32_t p_turn, bool p_mirror, Object *p_protos);
	Dictionary bp_step_place(int32_t p_from, int32_t p_count);
	Dictionary bp_step_extra(int32_t p_from, int32_t p_count, const Dictionary &p_fluid_ports);
	Array bp_get_build_slice(int32_t p_from, int32_t p_count) const;
	Array bp_get_alt_entries() const;
	PackedFloat32Array bp_pack_transforms(const Array &p_xforms, int32_t p_from = 0, int32_t p_count = -1) const;
	PackedFloat32Array bp_tile_transforms_packed(const Array &p_tiles, int32_t p_turn, bool p_mirror) const;

	// Blueprint overlap/collision checking.
	void bp_set_check_items(const Array &p_items, Object *p_protos, const Dictionary &p_replace_groups, const Callable &p_xprops);
	Dictionary bp_check_step(Object *p_world, Vector2 p_centre, int32_t p_mode, int32_t p_check_i,
			int32_t p_check_left, int64_t p_deadline_usec, const Callable &p_xprops, const Callable &p_refused,
			bool p_can_decon_cliffs = false);
	bool bp_on_changed(Vector2i p_chunk);
	void bp_clear_index();
	void bp_reset_check();

	// --- Drag Build (drag_build.gd) ---
	Vector2i drag_follow_step(Vector2i p_d, Vector2i p_heading) const;
	Vector2i drag_wall_step(Vector2i p_d) const;
	Vector2 drag_aim(Vector2i p_tile, Vector2i p_size) const;
	bool drag_overlaps(Vector2i p_a, Vector2i p_b, Vector2i p_size) const;
	Vector2i drag_size_for(Vector2i p_tile_size, int32_t p_dir) const;
	Array drag_pole_interp(Vector2i p_from, Vector2i p_to) const;
	Dictionary drag_wall_path(Vector2i p_cur, Vector2i p_target, int32_t p_budget, Dictionary p_walled) const;
	Array drag_pipe_steps(Vector2i p_cur, Vector2i p_target, int32_t p_budget) const;
	Dictionary drag_belt_follow_steps(Vector2i p_cur, Vector2i p_target, Vector2i p_heading, int32_t p_budget) const;
	Dictionary drag_line_steps(Vector2i p_cur, Vector2i p_target, Vector2i p_axis, int32_t p_budget) const;
	Dictionary drag_pole_eval(const Array &p_path, Vector2i p_line_last, Vector2i p_size, float p_reach,
			const Callable &p_is_pole, const Callable &p_blocked,
			bool p_exact = false, Vector2 p_pole_last_pos = Vector2(), float p_pole_last_wire = 0.0f) const;

	// --- Rail Blocks (rail_blocks.gd) ---
	void rail_set_data(const Dictionary &p_data);
	bool rail_has_data() const { return _rail_data_loaded; }
	Array rail_ends_for(const String &p_rail_type, int32_t p_dir, Vector2 p_pos) const;
	bool rail_ramp_blocks_spot(Vector2 p_ramp_pos, int32_t p_ramp_dir, Vector2 p_spos, Vector2 p_half) const;
	Array rail_collect_spot_candidates(const Array &p_rails, bool p_is_stop) const;
	Array rail_outline_marks(const Array &p_spots, Vector2 p_at, bool p_is_stop,
			bool p_has_active, Vector2 p_active_pos, int32_t p_active_el, float p_elevated_y) const;
	Dictionary rail_solve_blocks(Object *p_world, const Array &p_real_rails, const Array &p_real_signals,
			Vector2 p_at, float p_elevated_y, bool p_anchors_on, const Dictionary &p_bridge_cache,
			const Array &p_last_query_units, const Array &p_last_query_rev,
			int64_t p_last_query_msec, int64_t p_now_msec) const;

protected:
	static void _bind_methods();

private:
	static constexpr int32_t CHUNK = 32;
	static constexpr int32_t MIXED = -1;
	static constexpr int32_t VOID_TILE = -2;
	static constexpr int32_t MAX_INDEXED = 400;
	static constexpr float REACH = 6.0f;

	enum BpProtoFlags : uint32_t {
		BPF_NONE = 0,
		BPF_BELT = 1u << 0,
		BPF_BELT_LIKE = 1u << 1,
		BPF_CAPPED_BELT = 1u << 2,
		BPF_TRANSPORT_BELT = 1u << 3,
		BPF_UNDERGROUND_BELT = 1u << 4,
		BPF_PIPE = 1u << 5,
		BPF_HEAT_PIPE = 1u << 6,
		BPF_PIPE_TO_GROUND = 1u << 7,
		BPF_WALL = 1u << 8,
		BPF_GATE = 1u << 9,
		BPF_MIRROR = 1u << 10,
		BPF_TURRET = 1u << 11,
		BPF_PASSABLE = 1u << 12,
		BPF_NATURE = 1u << 13,
		BPF_CLIFF = 1u << 14,
	};

	struct BpProtoInfo {
		int32_t id = 0;
		String name;
		String type;
		Vector2i tile_size = Vector2i(1, 1);
		Vector2 box_min;
		Vector2 box_max;
		uint32_t flags = BPF_NONE;
		Variant proto_obj;
	};

	struct BpPlaceEntry {
		bool valid = false;
		int32_t proto_id = 0;
		Vector2 at;
		int32_t dir = 0;
		bool flipped = false;
		Dictionary raw_x;
		Dictionary extra;
		int32_t belt_ends = 0;
		Vector2i size = Vector2i(1, 1);
		Vector2 gpos = Vector2(0.5f, 0.5f);
	};

	struct BpXpropsInfo {
		bool loaded = false;
		String fg;
		bool on_water = false;
		bool has_cb = false;
		Vector2 cb_min;
		Vector2 cb_max;
	};

	struct BpCheckItem {
		int32_t proto_id = 0;
		Vector2 local_at;
		Vector2i size = Vector2i(1, 1);
		String type;
		String group;
		String fg;
		bool on_water = false;
	};

	struct BpChunkIndex {
		int64_t inst_id = -1;
		std::array<int32_t, 1024> solid;
		std::array<uint8_t, 1024> nature;
		std::array<uint8_t, 1024> water;
	};

	// Blueprint layout state
	int64_t _protos_ver = -1;
	std::unordered_map<int32_t, BpProtoInfo> _protos;
	Array _entries;
	Array _tiles;
	int32_t _turn = 0;
	bool _mirror = false;
	std::vector<BpPlaceEntry> _place;
	std::unordered_map<int64_t, int32_t> _belt_at;
	std::unordered_map<int64_t, int32_t> _belt_tile_at;
	std::unordered_map<int64_t, int32_t> _pipe_at;
	std::unordered_map<int64_t, int32_t> _wall_at;
	std::unordered_set<uint64_t> _models_seen;
	Array _turret_spots;

	// Blueprint check state
	std::vector<BpCheckItem> _check_items;
	std::vector<uint8_t> _bad;
	Dictionary _replace_groups;
	std::unordered_map<int32_t, BpXpropsInfo> _xprops_cache;
	std::unordered_map<int32_t, bool> _refused_cache;
	std::unordered_map<int64_t, BpChunkIndex> _index;
	std::unordered_set<int64_t> _unloaded;
	int32_t _last_idx_cx = 1 << 30;
	int32_t _last_idx_cy = 0;
	const BpChunkIndex *_last_idx_ptr = nullptr;

	// Rail data state
	struct RailEndDef {
		float dx = 0.0f;
		float dy = 0.0f;
		int32_t dir = 0;
		int32_t layer = 0;
	};
	struct RailSignalOffset {
		float dx = 0.0f;
		float dy = 0.0f;
		int32_t dir = 0;
	};
	struct GodotStringHash {
		size_t operator()(const String &p_s) const {
			return static_cast<size_t>(p_s.hash());
		}
	};

	bool _rail_data_loaded = false;
	std::unordered_map<String, std::vector<RailEndDef>, GodotStringHash> _rail_ends;
	std::vector<RailEndDef> _rail_ramp_ends;
	std::array<std::vector<RailSignalOffset>, 16> _rail_signals;

	void _sync_protos(Object *p_protos);
	const BpXpropsInfo &_get_xprops(int32_t p_pid, const Variant &p_proto_obj, const Callable &p_xprops);
	const BpChunkIndex *_index_for(Object *p_world, const Dictionary &p_chunks, Object *p_protos_obj,
			int32_t p_cx, int32_t p_cy, const Callable &p_xprops);
	bool _is_item_blocked(int32_t p_idx, Object *p_world, const Dictionary &p_chunks, Object *p_protos_obj,
			Vector2 p_centre, int32_t p_mode, const Dictionary &p_replace_groups,
			const Callable &p_xprops, const Callable &p_refused, bool p_can_decon_cliffs);

	String _belt_shape(int32_t kx, int32_t ky, int32_t dir) const;
	bool _belt_feeds_at(int32_t kx, int32_t ky, int32_t dir) const;
	int32_t _pipe_mask(int32_t kx, int32_t ky, bool heat) const;
	int32_t _wall_mask(int32_t kx, int32_t ky) const;
	int32_t _compute_belt_ends(const BpProtoInfo &p_info, const BpPlaceEntry &p_pe) const;
};

} // namespace godot
