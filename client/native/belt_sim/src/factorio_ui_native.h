#pragma once
// SPDX-License-Identifier: GPL-3.0-or-later
// FactorioUiNative: pure math, layout, formatting, filtering, grouping, graph,
// space map projection, preview camera/anim/turret, and slot logic for Factorio UI scripts.

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/aabb.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/callable.hpp>
#include <godot_cpp/variant/color.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_float64_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_string_array.hpp>
#include <godot_cpp/variant/packed_vector2_array.hpp>
#include <godot_cpp/variant/packed_vector3_array.hpp>
#include <godot_cpp/variant/rect2.hpp>
#include <godot_cpp/variant/string.hpp>
#include <godot_cpp/variant/string_name.hpp>
#include <godot_cpp/variant/transform3d.hpp>
#include <godot_cpp/variant/variant.hpp>
#include <godot_cpp/variant/vector2.hpp>
#include <godot_cpp/variant/vector3.hpp>

#include <cstdint>

namespace godot {

class FactorioUiNative : public RefCounted {
	GDCLASS(FactorioUiNative, RefCounted)

public:
	FactorioUiNative();

	// --- slot.gd ---
	Color slot_freshness_color(double p_f) const;
	Color slot_quality_color(const String &p_quality, const Color &p_fallback) const;
	Array slot_extra_lines(const Dictionary &p_stack, const Color &p_disabled_color) const;
	int slot_hand_left_of(const Array &p_hand_slot, const Dictionary &p_stack) const;
	PackedVector2Array slot_pie_points(Rect2 p_rect, double p_done) const;
	Array slot_record_icon_draws(const Array &p_icons, Rect2 p_rect) const;
	Dictionary slot_parse_extra(const Dictionary &p_stack) const;

	// --- hud.gd ---
	Dictionary hud_health_state(int p_hp, int p_max_hp, double p_prev_color) const;
	Dictionary hud_shield_state(int p_shield, int p_max_shield) const;
	Dictionary hud_energy_state(double p_now, double p_full) const;
	String hud_short_key(const String &p_key) const;
	String hud_short_label(const String &p_label) const;
	bool hud_in_a_row(const PackedStringArray &p_keys) const;
	String hud_range_text(const String &p_a, const String &p_b) const;
	Dictionary hud_format_help(const Array &p_sections, const Dictionary &p_action_keys,
			const String &p_key_hex, const String &p_caption_hex) const;

	// --- space_map.gd ---
	Dictionary space_fit_view(const Array &p_locations, Vector2 p_size, double p_ui_scale,
			double p_planet_size) const;
	Vector2 space_to_screen(Vector2 p_map_pos, Vector2 p_size, Vector2 p_view_center,
			double p_view_scale) const;
	Vector2 space_to_map(Vector2 p_screen_pos, Vector2 p_size, Vector2 p_view_center,
			double p_view_scale) const;
	double space_planet_radius(const Dictionary &p_loc, double p_view_scale, double p_ui_scale,
			double p_planet_size) const;
	String space_km(int64_t p_n) const;
	String space_danger_text(double p_d) const;
	PackedVector2Array space_route_ends(const Dictionary &p_a, const Dictionary &p_b, Vector2 p_size,
			Vector2 p_view_center, double p_view_scale, double p_ui_scale, double p_planet_size) const;
	PackedVector2Array space_dashed_segments(Vector2 p_a, Vector2 p_b, double p_dash, double p_gap) const;
	Array space_platform_spots(const Dictionary &p_platforms, const Array &p_locations, Vector2 p_size,
			Vector2 p_view_center, double p_view_scale, double p_ui_scale, double p_planet_size) const;
	Dictionary space_pick(Vector2 p_pos, const Array &p_spots, const Array &p_locations,
			const Array &p_connections, int p_selected, Vector2 p_size, Vector2 p_view_center,
			double p_view_scale, double p_ui_scale, double p_planet_size) const;
	Dictionary space_zoom_at(Vector2 p_at, double p_factor, Vector2 p_size, Vector2 p_view_center,
			double p_view_scale) const;

	// --- trains_window.gd ---
	String trains_route_text(const Dictionary &p_t, const String &p_manual_route,
			const String &p_empty_route, const String &p_arrow) const;
	String trains_state_text(const Dictionary &p_t, bool p_train_distance_on, bool p_rich,
			const String &p_remark_color) const;
	Array trains_filter(const Array &p_trains, int p_si, const String &p_search,
			bool p_factorio_lists, bool p_train_distance_on) const;
	Array trains_group_entries(const Array &p_trains, const String &p_tab, bool p_by_route,
			const String &p_search, const Array &p_stop_names, const String &p_manual_route,
			const String &p_empty_route, const String &p_arrow, const Callable &p_pretty_fn) const;
	Dictionary trains_station_entries(const Array &p_trains, const Array &p_stations_overview,
			int p_si, const String &p_search, const Callable &p_pretty_fn) const;

	// --- stats_window.gd ---
	Array stats_axis_span(int p_seconds) const;
	String stats_axis_num(double p_v) const;
	String stats_short_value(double p_v, const String &p_unit) const;
	Dictionary stats_graph_layout(Rect2 p_rect, const Array &p_lines, const Dictionary &p_colors,
			const String &p_unit, int p_seconds, double p_ui_scale) const;
	Array stats_sorted_rows(const Array &p_rows, int p_side, bool p_is_all) const;
	PackedStringArray stats_busiest(const Array &p_rows, bool p_is_all, int p_graph_lines) const;
	Array stats_storage_rows(const Array &p_storage) const;
	Dictionary stats_electric_summary(const Array &p_flow, const Array &p_rows,
			const Array &p_storage) const;
	String stats_value_text(double p_v, int p_side, const String &p_kind, bool p_is_all) const;

	// --- production_panels.gd ---
	String prod_format_num(double p_v) const;
	String prod_weight_text(double p_grams) const;
	double prod_have_amount(const Array &p_slots, const Array &p_fluid_boxes,
			const String &p_type, const String &p_name) const;
	int prod_slot_of(bool p_knows_slots, const Array &p_slots, const String &p_name) const;
	// The triangles lying wholly at or above min_y, as an index list (no indices: every three vertices a triangle).
	PackedInt32Array prod_triangles_above(const PackedVector3Array &p_verts, const PackedInt32Array &p_indices,
			double p_min_y) const;
	Dictionary prod_fit_preview_camera(const AABB &p_box, Vector2 p_vp_size, Vector2 p_footprint,
			int p_preview_height, double p_preview_tile) const;
	Dictionary prod_sort_recipes(const Array &p_recipes, const Array &p_groups) const;
	Array prod_filter_recipes(const Array &p_rows, const String &p_query, const String &p_group,
			int p_group_count, int p_columns, const Callable &p_recipe_name_fn) const;

	// --- preview_anim.gd ---
	Dictionary anim_signal_step(double p_t, double p_delta, double p_hold,
			const PackedInt32Array &p_cycle, int p_cur_state, bool p_playing) const;
	Dictionary anim_arm_step(double p_clock, double p_tick, double p_delta, double p_cycle,
			double p_pose_angle, double p_pose_reach, bool p_holding, double p_close,
			double p_close_time, double p_seen_angle, double p_seen_reach, double p_moved_at,
			double p_still, double p_moving_hold, bool p_cur_moving) const;

	// --- preview_turret.gd ---
	double turret_orientation(Vector3 p_d) const;
	Dictionary turret_step_report(double p_clock, double p_delta, double p_report,
			double p_report_ticks, double p_sweep, double p_sweep_seconds,
			const Transform3D &p_base, Vector3 p_target, bool p_first, bool p_has_state,
			double p_st_yaw, double p_aimed, double p_cooldown, double p_owed) const;
	Dictionary turret_step_flyers(const Array &p_flyers, int p_tick, double p_clock) const;

	// --- model_preview.gd ---
	Dictionary preview_place_camera(Vector3 p_centre, double p_dist, double p_radius,
			double p_tilt_deg, double p_fov_deg, Vector2 p_vp_size, Vector2 p_pan,
			double p_pan_limit) const;
	Rect2 preview_box_on_screen(const AABB &p_box, const Transform3D &p_world_xf,
			Vector3 p_holder_pos, double p_angle, const Transform3D &p_cam_xf,
			double p_fov_deg, Vector2 p_vp_size) const;
	Dictionary preview_frame_math(const AABB &p_box, double p_fov_deg, Vector2 p_vp_size,
			double p_tilt_deg, double p_default_tilt, Vector2 p_pan, double p_pan_limit,
			double p_zoom, double p_fill, int p_turn_samples, bool p_is_sprite,
			double p_px_per_tile, double p_picture_zoom, const Transform3D &p_world_xf) const;
	Vector2 preview_pan_delta(Vector2 p_pixels, Vector2 p_pan, double p_view_h,
			double p_fit_dist, double p_zoom, double p_fov_deg) const;
	Dictionary preview_orbit_step(Vector2 p_pixels, double p_tilt, double p_drag_deg,
			double p_tilt_min, double p_tilt_max) const;
	double preview_zoom_step(double p_zoom, double p_factor, double p_zoom_min,
			double p_zoom_max) const;

	// --- factorio_ui.gd ---
	Dictionary ui_slot_counts(const Array &p_slots) const;
	bool ui_has_gap(const Array &p_slots, const String &p_role,
			const Dictionary &p_main_filters, const Array &p_cargo_filters) const;
	Dictionary ui_fit_shortcuts(Rect2 p_room, const PackedVector2Array &p_col_needs,
			int p_shown_count, double p_alert_h) const;
	Dictionary ui_layout_bottom(Vector2 p_view, Vector2 p_weapons_size, Vector2 p_quickbar_size,
			double p_quickbar_left_px, double p_bar_gap_px) const;
	Dictionary ui_spread_even(int p_total, const Array &p_slots, const Array &p_added,
			const Array &p_origin, const String &p_role, int p_index, bool p_stack_empty) const;
	Array ui_group_picked(const Array &p_list) const;

protected:
	static void _bind_methods();

private:
	StringName k_item;
	StringName k_count;
	StringName k_quality;
	StringName k_freshness;
	StringName k_durability;
	StringName k_icons;
	StringName k_name;
	StringName k_rect;
	StringName k_position;
	StringName k_magnitude;
	StringName k_type;
	StringName k_from;
	StringName k_to;
	StringName k_loc;
	StringName k_d;
	StringName k_platform;
	StringName k_planet;
	StringName k_route;
	StringName k_route_n;
	StringName k_manual;
	StringName k_state;
	StringName k_stop;
	StringName k_dist;
	StringName k_si;
	StringName k_group;
	StringName k_stops;
	StringName k_entries;
	StringName k_info;
	StringName k_a;
	StringName k_k;
	StringName k_w;
	StringName k_j;
	StringName k_r;
	StringName k_all;
};

} // namespace godot
