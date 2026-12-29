#pragma once
// SPDX-License-Identifier: GPL-3.0-or-later
// Native C++ acceleration for map_layers.gd, map_cache.gd, ui_model.gd, and entity_info.gd:
// - Spatial chunk-overlay indexing, fog/coverage hashing, unseen run merging, territory mesh
//   & train/pollution geometry batching (map_layers.gd)
// - Chart RGB/RGBA8 nearest-resize page blitting & stale/trim chunk runs (map_cache.gd)
// - Inventory slot diffing/highlights & craftable recipe recounting (ui_model.gd)
// - Fast hover panel dirty-key 128-bit hashing without JSON.stringify (entity_info.gd)

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_color_array.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_int64_array.hpp>
#include <godot_cpp/variant/packed_string_array.hpp>
#include <godot_cpp/variant/packed_vector2_array.hpp>
#include <godot_cpp/variant/rect2.hpp>
#include <godot_cpp/variant/rect2i.hpp>
#include <godot_cpp/variant/string.hpp>
#include <godot_cpp/variant/variant.hpp>
#include <godot_cpp/variant/vector2.hpp>
#include <godot_cpp/variant/vector2i.hpp>

#include <cstdint>
#include <unordered_map>
#include <unordered_set>
#include <utility>
#include <vector>

namespace godot {

class MapLayersNative : public RefCounted {
	GDCLASS(MapLayersNative, RefCounted)

public:
	// --- MapLayers: spatial chunk-overlay indexing & hashing ---
	void clear_overlays();
	// Updates one chunk's chart/pollution/overlays and returns bitmask of changed layers:
	// bit 0 = shade, bit 1 = electric, bit 2 = turret, bit 3 = logistic/construction, bit 4 = wires, bit 5 = marks,
	// bit 6 = artillery ranges.
	int set_chunk_chart(Vector2i p_chunk, bool p_charted, int64_t p_pollution, const Variant &p_overlays);
	bool has_chunk(Vector2i p_chunk) const;
	int overlay_chunk_count() const;
	int charted_chunk_count() const;

	// Screen-space geometry batching queries (matching map_layers.gd).
	PackedFloat32Array query_electric_rects(Vector2 p_centre, Vector2 p_half_view, double p_scale_px,
			Vector2 p_screen_size) const;
	PackedFloat32Array query_turret_circles(Vector2 p_centre, Vector2 p_half_view, double p_scale_px,
			Vector2 p_screen_size) const;
	// Screen x, y, radius of every artillery turret's range ("a" rows) whose edge crosses the view.
	PackedFloat32Array query_artillery_circles(Vector2 p_centre, Vector2 p_half_view, double p_scale_px,
			Vector2 p_screen_size) const;
	PackedVector2Array query_wire_lines(Vector2 p_centre, Vector2 p_half_view, double p_scale_px,
			Vector2 p_screen_size) const;
	PackedFloat32Array query_roboport_rects(const PackedInt32Array &p_ports, int p_kind_idx, Vector2 p_centre,
			Vector2 p_half_view, double p_scale_px, Vector2 p_screen_size, double p_margin) const;
	Array query_marks(Vector2 p_centre, Vector2 p_half_view, double p_scale_px, Vector2 p_screen_size,
			int p_want_mask) const;
	PackedFloat32Array query_pollution_rects(Vector2 p_centre, Vector2 p_half_view, double p_scale_px,
			Vector2 p_screen_size, double p_pollution_full) const;

	// --- MapLayers: fog / coverage hashing & unseen runs ---
	int64_t near_coverage_sig(Vector2 p_char_at, double p_radius) const;
	int64_t coverage_sig(const Array &p_coverage, bool p_known, int p_si) const;
	void set_coverage(const Array &p_coverage, bool p_known, bool p_all, const PackedInt32Array &p_roboports_l);
	PackedInt32Array compute_unseen_runs(Vector2i p_first, Vector2i p_last, Vector2 p_char_at, bool p_check_char,
			double p_char_radius, bool p_merge_runs) const;

	// --- MapLayers: territory & train geometry batching ---
	Array build_territory_mesh(const PackedInt32Array &p_chunks_xy, const PackedVector2Array &p_edges,
			double p_band, bool p_striped) const;
	int count_territory_chunks_in_view(const PackedInt32Array &p_chunks_xy, Rect2 p_view) const;
	int count_territory_edges_in_view(const PackedVector2Array &p_edges, Rect2 p_view) const;
	PackedFloat32Array batch_trains(const PackedInt32Array &p_cars, Vector2 p_centre, Vector2 p_half_view,
			double p_scale_px, Vector2 p_screen_size) const;

	// --- MapCache: chart RGB/RGBA8 page blitting & stale/trim ---
	PackedByteArray blit_chart_to_page(PackedByteArray p_page_buf, int p_page_px, const PackedByteArray &p_src_data,
			int p_src_w, int p_src_h, int p_src_fmt, int p_dst_chunk_x, int p_dst_chunk_y, int p_chunk_px) const;
	PackedByteArray chart_rgb_to_rgba(int p_n, const Array &p_pal, const Array &p_px, int p_dst_px) const;
	void cache_reset();
	void cache_set_charted(Vector2i p_c, double p_time);
	void cache_set_uncharted(Vector2i p_c);
	void cache_sync_state(const Dictionary &p_charted, const Dictionary &p_uncharted);
	Array stale_runs(Rect2i p_block, double p_since) const;
	Rect2i trim_block(Rect2i p_block, int p_frontier) const;

	// --- UiModel: inventory slot diffing & craftable recount ---
	Array slot_dicts_from_protocol(const Array &p_slots, int p_min_size) const;
	Array diff_inventory_slots(const Array &p_old_slots, const Array &p_old_highlights, const Array &p_new_slots,
			bool p_track_highlights, int64_t p_now_msec) const;
	void set_recipes_table(const Array &p_recipes);
	int recount_craftable(const Array &p_recipes, const Dictionary &p_counts, int p_no_limit);
	PackedInt32Array compute_craftable_counts(const Dictionary &p_counts, int p_no_limit) const;

	// --- EntityInfo: fast native hover dirty-key hashing ---
	String hover_dirty_key(const Variant &p_rec_key, const Dictionary &p_extra, double p_health, int64_t p_working,
			const Array &p_icon, int64_t p_stats_size, const Dictionary &p_effects, int64_t p_power,
			int64_t p_fluids_hash, bool p_full_tooltip = false) const;

protected:
	static void _bind_methods();

private:
	struct MarkEntry {
		uint8_t kind = 0;  // 0='b', 1='g', 2='c', 3='s'
		float x = 0.0f;
		float y = 0.0f;
		int32_t s1 = 0;
		int32_t s2 = 0;
		String text;
	};

	struct ChunkOverlays {
		int x = 0;
		int y = 0;
		bool charted = false;
		int64_t pollution = 0;
		std::vector<float> e_pts;  // stride 3: x, y, r
		std::vector<float> t_pts;  // stride 3: x, y, r
		std::vector<float> a_pts;  // stride 3: x, y, r
		std::vector<float> l_pts;  // stride 4: x, y, r_log, r_con
		std::vector<float> w_segs;  // stride 4: x1, y1, x2, y2
		std::vector<MarkEntry> marks;
		uint64_t sigs[8] = { 0, 0, 0, 0, 0, 0, 0, 0 };
	};

	struct CompiledRecipe {
		bool hand = true;
		int32_t server_craftable = -1;
		int32_t last_craftable = -999999;
		bool empty_ing = false;
		std::vector<std::pair<int32_t, int32_t>> ings;  // (item_idx, need)
	};

	static int64_t key_of(int p_x, int p_y) { return ((int64_t)p_x << 32) | (int64_t)(uint32_t)p_y; }
	void gather_chunks_in_view(const Rect2 &p_view, std::vector<const ChunkOverlays *> &p_out) const;

	// MapLayers state
	std::unordered_map<int64_t, ChunkOverlays> overlay_chunks;
	std::unordered_set<int64_t> charted_set;
	std::vector<int32_t> cov_rects;  // stride 4: x, y, w, h
	std::unordered_set<int64_t> roboport_chunks;
	bool cov_known = false;
	bool cov_all = false;

	// MapCache state
	std::unordered_map<int64_t, double> cache_charted;
	std::unordered_set<int64_t> cache_uncharted;

	// UiModel compiled recipes
	std::vector<CompiledRecipe> compiled_recipes;
	std::vector<String> recipe_items;
};

} // namespace godot
