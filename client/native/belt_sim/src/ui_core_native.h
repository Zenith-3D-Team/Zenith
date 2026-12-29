#pragma once
// SPDX-License-Identifier: GPL-3.0-or-later
// UiCoreNative: pure data/compute/codec/layout logic for Factorio UI core scripts
// (ui_model, planner_model, pins, pins_hud, mod_owners, smooth_bar, pedia_cache,
// recipe_ahead, rich_text, bp_string, info_text, map_search, ui_skins, ui_sounds, research_window).

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/callable.hpp>
#include <godot_cpp/variant/color.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_float64_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_string_array.hpp>
#include <godot_cpp/variant/packed_vector2_array.hpp>
#include <godot_cpp/variant/projection.hpp>
#include <godot_cpp/variant/rect2.hpp>
#include <godot_cpp/variant/string.hpp>
#include <godot_cpp/variant/string_name.hpp>
#include <godot_cpp/variant/transform2d.hpp>
#include <godot_cpp/variant/transform3d.hpp>
#include <godot_cpp/variant/variant.hpp>
#include <godot_cpp/variant/vector2.hpp>
#include <godot_cpp/variant/vector2i.hpp>
#include <godot_cpp/variant/vector3.hpp>

#include <cstdint>

namespace godot {

class UiCoreNative : public RefCounted {
	GDCLASS(UiCoreNative, RefCounted)

public:
	UiCoreNative();

	// --- bp_string.gd ---
	Dictionary bp_decode(const String &p_text) const;
	String bp_encode(const Dictionary &p_record) const;
	Variant bp_plain(const Variant &p_v) const;
	String bp_kind(const Dictionary &p_record) const;
	String bp_item_of(const Dictionary &p_record) const;
	Dictionary bp_body(const Dictionary &p_record) const;
	Array bp_icons(const Dictionary &p_record) const;
	void bp_set_icons(Dictionary p_record, const Array &p_list) const;
	Array bp_components(const Dictionary &p_record) const;
	void bp_remove_component(Dictionary p_record, const String &p_name, const String &p_what) const;
	Array bp_pages(const Dictionary &p_record) const;
	void bp_set_pages(Dictionary p_record, const Array &p_list) const;
	int bp_upgrade(Dictionary p_record, const Dictionary &p_planner) const;

	// --- rich_text.gd ---
	Variant rich_color_of(const String &p_value) const;
	Array rich_parse(const String &p_text) const;
	bool rich_has_tags(const String &p_text) const;
	Array rich_gps_of(const Variant &p_meta) const;
	String rich_plain(const String &p_text, const Callable &p_pretty_fn) const;

	// --- info_text.gd ---
	String info_num(double p_v) const;
	String info_si(double p_v, const String &p_unit) const;
	String info_seconds(double p_s) const;
	String info_amount_text(double p_amount, const Array &p_fine) const;
	bool info_tooltip_health(const Dictionary &p_d, bool p_tooltip_full) const;
	Array info_entity_lines(const Dictionary &p_d, bool p_tooltip, bool p_tooltip_full, const Callable &p_pretty_fn) const;
	Array info_item_lines(const Dictionary &p_d, bool p_tooltip, bool p_tooltip_full, const Callable &p_pretty_fn) const;
	String info_trigger_text(const Array &p_detail, const String &p_trigger, const Callable &p_pretty_fn, const Callable &p_entity_fn) const;
	Array info_effect_line(const Array &p_e, const Callable &p_recipe_fn, const Callable &p_pretty_fn, const Callable &p_mod_desc_fn) const;

	// --- smooth_bar.gd ---
	PackedFloat64Array smooth_bar_report(const PackedFloat64Array &p_state, double p_v, double p_per_second,
			bool p_running, int64_t p_now_ms, int64_t p_tick, bool p_wraps, int64_t p_wait_ms, bool p_rises) const;
	PackedFloat64Array smooth_bar_advance(const PackedFloat64Array &p_state, double p_delta,
			int64_t p_now_ms, bool p_wraps, int64_t p_wait_ms) const;

	// --- pins.gd & pins_hud.gd ---
	String pins_distance_text(double p_d) const;
	Dictionary pins_place_near(const Array &p_list, Vector2 p_at, int p_si, double p_near_dist) const;
	Dictionary pins_by_index(const Array &p_list, int p_index) const;
	Dictionary pins_of_unit(const Array &p_list, int p_unit) const;
	bool pins_apply_pinp(Array p_list, const Variant &p_msg_l, const Variant &p_msg_g) const;
	Vector2 pins_edge_point(Rect2 p_view, Vector2 p_p, double p_inset) const;
	Array pins_unproject_3d(const Transform3D &p_cam_xform, const Projection &p_cam_proj, double p_cam_near,
			const Transform2D &p_to_self, Vector2 p_view_size, Vector3 p_world_pos) const;
	Dictionary pins_pack_hud(const Array &p_pins_list, int p_shown_si, bool p_has_char, Vector2 p_char_at,
			const PackedVector2Array &p_resolved_positions, const PackedFloat64Array &p_world_heights,
			bool p_map_open, const PackedVector2Array &p_map_screen_pts,
			const Transform3D &p_cam_xform, const Projection &p_cam_proj, double p_cam_near,
			const Transform2D &p_to_self, Vector2 p_view_size, double p_ui_scale) const;

	// --- mod_owners.gd ---
	Dictionary mod_owners_set_rows(const Array &p_rows) const;
	Array mod_owners_chain_of(const Dictionary &p_owners, const String &p_kind, const String &p_name) const;
	String mod_owners_text(const Dictionary &p_owners, const String &p_kind, const String &p_name, const Callable &p_title_fn) const;

	// --- pedia_cache.gd & recipe_ahead.gd ---
	bool pedia_is_cacheable_kind(const String &p_kind) const;
	Dictionary pedia_filter_pages(const Dictionary &p_pages) const;
	Dictionary pedia_validate_payload(const Variant &p_raw, int p_expected_version, const String &p_fp) const;
	PackedStringArray recipe_ahead_queue(const Array &p_recipes, const Array &p_pedia_index, const Dictionary &p_pedia_pages) const;

	// --- planner_model.gd ---
	PackedStringArray planner_split_parts(const String &p_text, int p_part_size) const;
	String planner_join_parts(const Dictionary &p_parts) const;
	Array planner_unlocked_qualities(const Array &p_qualities) const;
	Array planner_parse_bpl(const Variant &p_list) const;
	Array planner_parse_quals(const Variant &p_list) const;

	// --- map_search.gd ---
	String map_search_clean(const String &p_text) const;
	PackedVector2Array map_search_cell_edges(const Variant &p_keys_or_cells, int p_cell_size) const;
	Array map_search_tags_matching(const Array &p_tags, const String &p_needle, const Callable &p_pretty_fn) const;
	Array map_search_unpack_found(const Dictionary &p_msg, const Callable &p_recipe_fn,
			const Callable &p_entity_fn, const Callable &p_plain_fn) const;
	Dictionary map_search_build(const Array &p_found, const Array &p_tags, const String &p_needle,
			Vector2 p_centre, const Dictionary &p_picked, const Callable &p_pretty_fn, const Callable &p_plain_fn) const;

	// --- ui_skins.gd ---
	String ui_skin_resolve(const String &p_setting_value, const String &p_look_id,
			const String &p_look_skin, const String &p_cli, const Dictionary &p_known_skins) const;
	PackedByteArray ui_skin_rounded_rect_rgba8(int p_w, int p_h, int p_r, int p_bw, Color p_fill, Color p_border) const;
	PackedByteArray ui_skin_checkbox_rgba8(int p_size, int p_r, int p_bw, Color p_fill, Color p_border,
			bool p_checked, Color p_tick_color) const;
	PackedByteArray ui_skin_bevel_rgba8(int p_w, int p_h, int p_bw, Color p_bg, Color p_hi, Color p_lo, Color p_border) const;

	// --- ui_sounds.gd ---
	Dictionary ui_sounds_parse_lua(const String &p_text) const;

	// --- research_window.gd ---
	PackedStringArray research_sorted_techs(const Dictionary &p_techs) const;
	PackedStringArray research_list_order(const Dictionary &p_techs, const PackedStringArray &p_sorted,
			bool p_essential_only, const String &p_selected) const;
	PackedStringArray research_missing_prerequisites(const Dictionary &p_techs, const String &p_tech,
			const PackedStringArray &p_queued) const;
	Dictionary research_chain_blocked_map(const Dictionary &p_techs) const;
	int research_slot_state(const Dictionary &p_techs, const String &p_tech, bool p_research_chain,
			bool p_orange_factorio, const PackedStringArray &p_queued, const Dictionary &p_blocked_cache) const;
	PackedStringArray research_required_by(const Dictionary &p_techs, const PackedStringArray &p_sorted,
			const String &p_tech) const;
	bool research_matches(const Dictionary &p_techs, const String &p_tech, const String &p_query,
			const String &p_title, const Callable &p_recipe_fn) const;
	Dictionary research_build_tree_layout(const Dictionary &p_techs, const PackedStringArray &p_sorted,
			const String &p_selected, bool p_essential_only, Vector2 p_cell, Vector2 p_big,
			Vector2 p_gap, Vector2 p_margin, Vector2 p_view, double p_scale) const;

	// --- ui_model.gd ---
	Array ui_slot_dicts(const Array &p_slots, int p_min_size = 0) const;
	Dictionary ui_diff_slots(const Array &p_prev_slots, const PackedInt32Array &p_prev_highlights,
			const Array &p_new_slots, bool p_track_highlights, int64_t p_now_ms) const;
	int ui_refill_slot(const Array &p_slots, const String &p_item, const String &p_quality) const;
	String ui_built_quality(const Array &p_slots, const String &p_item, const String &p_wanted) const;
	Array ui_spend_from_slots(const Array &p_main_slots, const Dictionary &p_spent,
			int p_spent_hand, const String &p_spent_held, const String &p_spent_quality) const;
	void ui_update_craftable(Array p_recipes, const Dictionary &p_counts) const;
	int ui_craftable_now(const Dictionary &p_r, int p_n, const Array &p_pending_crafts,
			const Array &p_recipes, const Dictionary &p_counts) const;
	Dictionary ui_total_raw(const String &p_name, const Array &p_recipes, const Dictionary &p_given, int p_max_depth) const;
	Dictionary ui_short_ingredients(const Dictionary &p_r, const Array &p_recipes, const Dictionary &p_counts, int p_max_depth) const;
	Dictionary ui_apply_recipe_details(const Array &p_rdet, const Dictionary &p_craftable,
			const Array &p_hand_categories, const Array &p_group_order) const;
	PackedStringArray ui_made_in(const Array &p_categories, const Dictionary &p_category_machines,
			const Array &p_pedia_made_in) const;
	Dictionary ui_parse_techs(const Array &p_list) const;
	PackedVector2Array ui_territory_borders(const Array &p_territories) const;
	bool ui_patch_has(const Dictionary &p_patch, Vector2i p_tile) const;
	Dictionary ui_roboport_chunks(const PackedInt32Array &p_l) const;
	bool ui_chunk_covered(Vector2i p_chunk, Vector2 p_character_at, int p_map_si,
			bool p_map_coverage_known, bool p_map_coverage_all, const Array &p_map_coverage,
			const Dictionary &p_roboport_chunks) const;
	Array ui_parse_trl(const Array &p_list) const;
	Array ui_parse_tsl(const Array &p_list) const;
	Dictionary ui_parse_tr(const Array &p_list) const;
	Dictionary ui_parse_eq(const Dictionary &p_msg) const;
	Array ui_parse_requests(const Variant &p_v) const;
	Array ui_pack_request_list(const Array &p_requests) const;
	bool ui_same_record(const Dictionary &p_a, const Dictionary &p_b) const;
	Dictionary ui_recs_of(const Variant &p_list) const;
	Dictionary ui_equipment_at(const Array &p_equipment, Vector2i p_cell) const;
	Array ui_others_on(const Dictionary &p_other_players, const Array &p_players, int p_me_player) const;
	Dictionary ui_parse_hinfo(const Dictionary &p_msg, int64_t p_now_ms) const;
	Array ui_expire_predicted_crafts(const Array &p_pending_crafts, const Array &p_server_queue,
			int64_t p_now_ms, int p_last_cq_tick, int p_max_ticks, int p_max_ms) const;
	Array ui_build_craft_queue(const Array &p_server_queue, const Array &p_pending_crafts) const;

protected:
	static void _bind_methods();

private:
	// Member StringName keys (avoids function-local static StringName teardown issues).
	StringName k_item;
	StringName k_count;
	StringName k_quality;
	StringName k_freshness;
	StringName k_durability;
	StringName k_name;
	StringName k_group;
	StringName k_subgroup;
	StringName k_order;
	StringName k_group_index;
	StringName k_energy;
	StringName k_categories;
	StringName k_hand;
	StringName k_ingredients;
	StringName k_products;
	StringName k_server_craftable;
	StringName k_craftable;
	StringName k_recipe;
	StringName k_progress;
	StringName k_predicted;
	StringName k_prerequisites;
	StringName k_seconds;
	StringName k_state;
	StringName k_trigger;
	StringName k_effects;
	StringName k_level;
	StringName k_max_level;
	StringName k_trigger_detail;
	StringName k_saved;
	StringName k_formula;
	StringName k_essential;
	StringName k_effects_more;
	StringName k_t;
	StringName k_s;
	StringName k_color;
	StringName k_font;
	StringName k_tip;
	StringName k_kind;
	StringName k_at;
	StringName k_surface;
	StringName k_id;
	StringName k_si;
	StringName k_u;
	StringName k_p;
	StringName k_m;
	StringName k_h;
	StringName k_lbl;
	StringName k_av;
	StringName k_pd;
	StringName k_i;
	StringName k_type;
	StringName k_parent;
	StringName k_click;
	StringName k_opened;
	StringName k_path;
	StringName k_volume;
	StringName k_found;
	StringName k_text;
	StringName k_icon_name;
	StringName k_position;
	StringName k_label;
	StringName k_n;
	StringName k_boxes;
	StringName k_edges;
	StringName k_cells;
	StringName k_tag;
	StringName k_x;
	StringName k_y;
	StringName k_w;
	StringName k_src;
	StringName k_ix;
	StringName k_ic;
	StringName k_min;
	StringName k_max;
	StringName k_index;
	StringName k_connected;
	StringName k_unit;
};

} // namespace godot
