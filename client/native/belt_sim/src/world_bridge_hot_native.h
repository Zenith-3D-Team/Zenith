// SPDX-License-Identifier: GPL-3.0-or-later
// WorldBridgeHotNative: C++ hot per-frame and per-packet math, routing, culling,
// and state-machine helpers for world.gd, bridge.gd, and main.gd.
#pragma once

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_float64_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_int64_array.hpp>
#include <godot_cpp/variant/packed_vector2_array.hpp>
#include <godot_cpp/variant/packed_vector3_array.hpp>
#include <godot_cpp/variant/rect2.hpp>
#include <godot_cpp/variant/string.hpp>
#include <godot_cpp/variant/variant.hpp>
#include <godot_cpp/variant/vector2.hpp>
#include <godot_cpp/variant/vector2i.hpp>
#include <godot_cpp/variant/vector3.hpp>
#include <godot_cpp/variant/vector4.hpp>

#include <cstdint>
#include <unordered_map>
#include <vector>

namespace godot {

class WorldBridgeHotNative : public RefCounted {
	GDCLASS(WorldBridgeHotNative, RefCounted)

public:
	static constexpr int32_t MAX_SUB_RADIUS = 512;
	static constexpr int32_t MAX_RING_RADIUS = 100000;
	static constexpr int32_t MAX_HULL_VERTS = 65536;
	static constexpr int32_t MAX_NACK_GAP = 4096;
	static constexpr int32_t MAX_REORDER_SIZE = 65536;

	// Main._on_message route IDs (bits 0..6 of classify_main_message)
	enum MainRoute : int64_t {
		MAIN_ROUTE_NONE = 0,
		MAIN_ROUTE_ME = 1,
		MAIN_ROUTE_MV = 2,
		MAIN_ROUTE_RB = 3,
		MAIN_ROUTE_BS = 4,
		MAIN_ROUTE_HSW = 5,
		MAIN_ROUTE_BI = 6,
		MAIN_ROUTE_BFAR = 7,
		MAIN_ROUTE_IH = 8,
		MAIN_ROUTE_IE = 9,
		MAIN_ROUTE_GI = 10,
		MAIN_ROUTE_DPROTOS = 11,
		MAIN_ROUTE_DEC = 12,
		MAIN_ROUTE_IUSE = 13,
		MAIN_ROUTE_HP = 14,
		MAIN_ROUTE_TF = 15,
		MAIN_ROUTE_TS = 16,
		MAIN_ROUTE_ACOL = 17,
		MAIN_ROUTE_PJ = 18,
		MAIN_ROUTE_NOOP = 19, // shot, gf
		MAIN_ROUTE_DIED = 20,
		MAIN_ROUTE_EN = 21,
		MAIN_ROUTE_GUNS = 22,
		MAIN_ROUTE_FL_PW_HT = 23,
		MAIN_ROUTE_MND = 24,
		MAIN_ROUTE_PKU = 25,
		MAIN_ROUTE_SURFACE = 26,
		MAIN_ROUTE_RAISE = 27,
		MAIN_ROUTE_COV = 28,
		MAIN_ROUTE_POL = 29,
		MAIN_ROUTE_POLS = 30,
		MAIN_ROUTE_LOD = 31, // lodm, lodr, lod
		MAIN_ROUTE_PLAT = 32,
		MAIN_ROUTE_SKY = 33,
		MAIN_ROUTE_INV = 34,
		MAIN_ROUTE_RECIPES = 35,
		MAIN_ROUTE_GUI = 36,
		MAIN_ROUTE_MSG = 37,
		MAIN_ROUTE_EPROPS = 38,
		MAIN_ROUTE_DEL = 39,
		MAIN_ROUTE_ADD = 40,
		MAIN_ROUTE_OTHER = 41,
		MAIN_ROUTE_TR = 42,
	};

	static constexpr int64_t MAIN_ROUTE_MASK = 0x7fLL;
	static constexpr int64_t MAIN_FLAG_FX = 1LL << 8;
	static constexpr int64_t MAIN_FLAG_SI_MATCH = 1LL << 9;
	static constexpr int64_t MAIN_FLAG_HAS_TECH = 1LL << 10;
	static constexpr int64_t MAIN_FLAG_MND_BELT = 1LL << 11;
	static constexpr int64_t MAIN_FLAG_IS_LOD_EXACT = 1LL << 12;
	static constexpr int64_t MAIN_FLAG_HAS_POL = 1LL << 13;
	static constexpr int64_t MAIN_FLAG_HAS_K = 1LL << 14;
	static constexpr int64_t MAIN_FLAG_HAS_RF = 1LL << 15;
	static constexpr int64_t MAIN_FLAG_HAS_S = 1LL << 16;

	// --- world.gd: Shadow hull & row-run culling ---
	Vector2 hull_row(const PackedVector2Array &hull, double y0, double y1) const;
	bool rect_meets_hull(const Rect2 &rect, const PackedVector2Array &hull) const;
	PackedInt32Array hull_chunk_runs(const PackedVector2Array &hull, const PackedInt32Array &row_ys, int32_t chunk_size) const;
	Array shadow_run_diffs(const PackedVector2Array &hull, const PackedInt32Array &row_ys,
			const PackedInt32Array &prev_runs, int32_t chunk_size) const;
	PackedVector2Array expand_shadow_points(const PackedVector2Array &pts, double pad, const Vector2 &up_sun) const;

	// --- world.gd: Subscription ring diffing, row-runs & queue ranking ---
	Vector2i sector_vector(int32_t sector, int32_t sectors = 8) const;
	int64_t distance_along(const Vector2i &d, const Vector2i &f, int32_t behind = 3) const;
	int64_t distance_along_lead(const Vector2i &d, const Vector2i &f, const Vector2i &lead, int32_t behind = 3) const;
	int64_t chunk_build_rank(const Vector2i &d, const Vector2i &f, const Vector2i &lead, bool is_hidden, int32_t behind = 3) const;
	Vector2i compute_lookahead_lead(const Vector2 &vel, int32_t radius, bool walk_mode, bool prev_active) const;
	Vector2 compute_sector_bias(const Vector2 &vel, bool lookahead_on, bool walk_mode, bool prev_active,
			double moving_speed = 3.0) const;
	Array square_rows(const Vector2i &center, int32_t radius, const Array &list) const;
	Array square_rows_from_rows(const Vector2i &center, int32_t radius, const Array &row_grid) const;
	Dictionary sub_ring_diff_and_shift(const Vector2i &old_center, const Vector2i &new_center,
			int32_t radius, const Array &row_grid) const;
	Dictionary sub_pick_from_order(const PackedInt32Array &ord_flat, const Array &row_grid,
			const Vector2i &center, int32_t radius, int32_t cursor, int32_t lim, int32_t max_pick) const;
	PackedInt32Array prio_order_packed(int32_t radius, int32_t sector, const Vector2i &lead,
			int32_t sectors = 8, int32_t behind = 3, bool walk_mode = true) const;
	Array rank_order_chunks(const Array &cs, const Vector2i &center, const Vector2i &wanted_f,
			const Dictionary &live_a, const Dictionary &live_b, const Dictionary &hidden_map,
			bool live_on, int32_t behind = 3, const Vector2i &lead = Vector2i(0, 0)) const;
	PackedInt32Array select_warm_evictions(const Dictionary &warm, const Vector2i &sq_center,
			int32_t sq_radius, int32_t max_rings, int32_t limit,
			const Array &hidden_maps, const Variant &chunks_map = Variant(),
			bool shrink_low_mem = false) const;

	// --- world.gd: LOD band sweeps, priority scoring & hydration index math ---
	double lod_motion_speed(const Vector3 &at, const Vector3 &prev, double p, double prev_p,
			double delta, double zoom_ref = 32.0) const;
	Vector2i lod_ring_offset(int32_t r, int32_t pos) const;
	PackedInt32Array lod_ring_offsets(int32_t r, int32_t start_pos, int32_t count) const;
	PackedInt32Array lod_due_bands(const PackedFloat64Array &band_buf, const Vector3 &at,
			double p, bool ortho, int32_t gen, int64_t now_msec, double high, int32_t reach,
			int32_t chunk_size = 32, int32_t gen_msec = 250, double look_again = 0.03) const;
	// --- world.gd: Stateful LOD chunk index & batch band filter (--native-main-trim) ---
	void lod_clear_chunks();
	void lod_erase_chunk(int32_t cx, int32_t cy);
	void lod_set_chunk_visible(int32_t cx, int32_t cy, bool visible);
	void lod_upsert_chunk(int32_t cx, int32_t cy, bool visible, bool has_lods, bool lod_partial,
			bool has_fades, int32_t lod_gen, double lod_allowed, double safe_min, double safe_max,
			const Vector4 &safe_sig);
	int32_t lod_chunk_count() const { return (int32_t)lod_chunks_.size(); }
	Array select_lod_updates(const PackedInt32Array &coords, const Vector3 &at, double per_tile,
			double flat, const PackedVector3Array &ahead_points, bool zoom_guard_on,
			const Vector2 &guard_focus, const Vector3 &guard_at, double guard_per_tile,
			double guard_flat, double guard_radius, int32_t level_gen, const Vector4 &lod_sig,
			double look_again, int32_t chunk_size, double lod_height, bool cut_rest_active,
			const Dictionary &cut_view);
	void lod_commit_safe_allowed(int32_t stop_cand);
	double lod_sync_diverged_allowed(int32_t cx, int32_t cy);
	PackedInt32Array compute_xi_cursors(const PackedInt32Array &xi, int32_t xe_size,
			int32_t n, int32_t slice_size) const;
	PackedInt32Array hydrate_step_plan(int32_t step, int32_t num_msgs, int32_t num_deltas,
			int32_t num_decs, int32_t ri, int32_t ents_count, int32_t slice_size, bool is_sliced) const;
	Array prioritize_states(const Array &st_lists, int32_t st_at, int32_t st_i,
			const Vector2i &center, const Dictionary &entities, int32_t near_rings = 2) const;

	// --- bridge.gd: Reorder window, NACK list packing & batch coalescing ---
	Variant check_reliable_seq_step(const Dictionary &msg, const String &t, int64_t now_msec,
			int64_t expected_r, bool seq_connected, bool seq_world_ready, bool world_ready,
			int32_t prio_barriers, bool nack_enabled, bool resync_guard, int32_t max_gap,
			int32_t nack_grace_msec, Dictionary nack_pending, Dictionary nack_expired,
			Dictionary reorder_gap_ok) const;
	Variant reorder_step(const Dictionary &msg, const String &t, int32_t length, int64_t usec,
			int64_t now_msec, int64_t expected_r, bool seq_connected, bool seq_world_ready,
			bool world_ready, int32_t prio_barriers, bool nack_enabled, bool reliable_reorder,
			int32_t max_gap, int32_t reorder_max, Dictionary reorder, int64_t reorder_high,
			int64_t reorder_since, Dictionary nack_pending, Dictionary nack_expired,
			Dictionary reorder_gap_ok) const;
	Array reorder_flush_step(int64_t now_msec, int64_t expected_r, Dictionary reorder,
			Dictionary nack_pending, Dictionary nack_expired, Dictionary reorder_gap_ok) const;
	Array check_nack_timeouts_step(int64_t now_msec, int32_t reorder_max_msec, int32_t reorder_max,
			int32_t nack_timeout_msec, int32_t nack_grace_msec, const Dictionary &reorder,
			int64_t reorder_since, Dictionary nack_pending, Dictionary nack_expired) const;
	Array coalesce_compact_fast(const Array &queue, bool world_ready, bool coalesce_updates) const;
	int32_t drop_stale_range(Array waiting, int32_t from_idx, int32_t stale_until) const;

	// --- main.gd: Per-frame message/entity delta batch routing & frame math ---
	int64_t classify_main_message(const Dictionary &msg, int32_t world_surface_idx = -1) const;
	PackedInt64Array classify_main_batch(const Array &msgs, int32_t world_surface_idx = -1) const;
	PackedInt32Array extract_belt_change(const Dictionary &msg, bool is_del) const;
	Array ups_window_step(double now_sec, double newest_tick,
			const PackedFloat64Array &times_in, const PackedFloat64Array &ticks_in) const;
	Vector3 sky_step(double daytime, double darkness, double sky_daytime, double sky_darkness,
			double delta, bool has_forced, double forced_daytime, double forced_darkness) const;
	Array planet_pose_calc(double u) const;
	int32_t compute_view_half_radius(const Rect2 &vr_rect) const;
	Vector2 compute_ortho_view_tan(double fov_deg, const Vector2 &vp_size, bool keep_width) const;

private:
	struct LodChunkEntry {
		bool visible = true;
		bool has_lods = false;
		bool lod_partial = false;
		bool has_fades = false;
		bool allowed_diverged = false;
		int32_t lod_gen = -1;
		double lod_allowed = -1.0;
		double safe_min = 0.0;
		double safe_max = -1.0;
		Vector4 safe_sig = Vector4(0.0f, 0.0f, 0.0f, 0.0f);
	};
	std::unordered_map<uint64_t, LodChunkEntry> lod_chunks_;
	struct PendingSafeAllowed {
		uint64_t key = 0;
		int32_t cand_idx = 0;
		double allowed = 0.0;
	};
	std::vector<PendingSafeAllowed> pending_safe_allowed_;

protected:
	static void _bind_methods();
};

} // namespace godot
