// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once
// PlayerToolsNative: hot math, geometry, spatial checks, and hashing for player_input.gd,
// train_vis.gd, wire_tool.gd, resource_hints.gd, spider_remote.gd, tile_brush.gd,
// capsule_aim.gd, drop_lane.gd, pole_coverage.gd, and character_gltf.gd bone-pose math.

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/basis.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_float64_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_int64_array.hpp>
#include <godot_cpp/variant/packed_vector2_array.hpp>
#include <godot_cpp/variant/packed_vector3_array.hpp>
#include <godot_cpp/variant/rect2.hpp>
#include <godot_cpp/variant/string.hpp>
#include <godot_cpp/variant/string_name.hpp>
#include <godot_cpp/variant/transform3d.hpp>
#include <godot_cpp/variant/typed_array.hpp>
#include <godot_cpp/variant/vector2.hpp>
#include <godot_cpp/variant/vector2i.hpp>
#include <godot_cpp/variant/vector3.hpp>

#include <cstdint>

namespace godot {

class PlayerToolsNative : public RefCounted {
	GDCLASS(PlayerToolsNative, RefCounted)

private:
	uint64_t hash_a = 0;
	uint64_t hash_b = 0;
	uint64_t prev_hash_a = 0;
	uint64_t prev_hash_b = 0;
	bool prev_hash_valid = false;

	// Member StringNames
	StringName sn_centres;
	StringName sn_axes;
	StringName sn_ys;
	StringName sn_last;
	StringName sn_used_chunks;
	StringName sn_speed;
	StringName sn_combat;
	StringName sn_fire_timer;
	StringName sn_fall;
	StringName sn_root_rot_x;
	StringName sn_root_pos;
	StringName sn_run_phase;
	StringName sn_footfalls;
	StringName sn_right_foot;
	StringName sn_stride;
	StringName sn_hold_pickaxe;
	StringName sn_hold_pistol;
	StringName sn_anim_choice;
	StringName sn_anim_rate;

protected:
	static void _bind_methods();

public:
	PlayerToolsNative();

	// --- Highlight key hashing ---
	void highlight_hash_reset();
	void highlight_hash_int(int64_t p_v);
	void highlight_hash_float(double p_v);
	void highlight_hash_vec2(const Vector2 &p_v);
	void highlight_hash_str(const String &p_s);
	void highlight_hash_ints(const PackedInt32Array &p_arr);
	bool highlight_hash_commit();
	void highlight_hash_invalidate();

	// --- Picking & spatial helpers (player_input.gd) ---
	static int yaw_direction(double p_yaw);
	static double snap_coord(double p_v, int p_size);
	static Vector2 snap_pos(const Vector2 &p_at, const Vector2i &p_size, bool p_straight_rail);
	static int wire_coord(double p_v, bool p_wire_floor);
	static bool in_reach(const Vector2 &p_char_pos, const Vector2 &p_pos, const Vector2i &p_size, double p_build_reach);
	static Vector2 build_point_offset(const Vector3 &p_at, const Vector3 &p_normal, const Vector2i &p_tile_size,
			int p_build_dir, const Vector2 &p_ground);
	static Vector2 paste_centre_at(const Vector2 &p_at, const Vector2 &p_first_offset, const Vector2i &p_first_tile_size,
			int p_first_dir, int p_turn);
	static int effective_build_dir(int p_type_kind, int p_build_dir, bool p_is_rail_attachment,
			bool p_non_rotatable, bool p_vt_eligible, bool p_has_fo);
	static int hover_motion_fast(double p_dt_s, const Vector3 &p_cam_dir, const Vector3 &p_last_cam_dir,
			const Vector2 &p_screen, const Vector2 &p_last_screen, const Vector2 &p_focus_now,
			const Vector2 &p_last_focus, bool p_aims_center);
	static int nearest_entity_unit(const PackedVector2Array &p_positions, const PackedInt32Array &p_units,
			const Vector2 &p_here);
	static PackedFloat64Array rolling_stock_spot(const PackedVector2Array &p_positions, const PackedInt32Array &p_dirs,
			const Vector2 &p_at, int p_dir, double p_search_radius);
	static PackedVector2Array nearest_poles(const PackedVector2Array &p_positions, const PackedFloat32Array &p_wires,
			const Vector2 &p_pos, double p_held_wire, int p_max_count);
	static PackedInt32Array walk_input_encode(const Vector2 &p_input, const Vector3 &p_cam_right,
			const Vector3 &p_cam_forward);
	static bool selection_touches(const Rect2 &p_box, const Rect2 &p_area);
	static Rect2 box_rect(const Vector2 &p_a, const Vector2 &p_b, const Vector2 &p_pos, int p_dir);
	static Rect2 selection_rect(const Vector2 &p_sel_min, const Vector2 &p_sel_max, const Vector2 &p_pos, int p_dir);
	static Rect2 held_build_area(const Vector2 &p_pos, const Vector2i &p_size, const Vector2i &p_tile_size,
			bool p_has_cb, const Vector2 &p_cb_min, const Vector2 &p_cb_max);
	static bool check_rects_intersect(const Rect2 &p_area, const PackedVector2Array &p_positions,
			const PackedInt32Array &p_dirs, const PackedByteArray &p_has_cb, const PackedVector2Array &p_cb_min,
			const PackedVector2Array &p_cb_max, const PackedVector2Array &p_sel_min,
			const PackedVector2Array &p_sel_max);
	static PackedInt32Array filter_selection_rects(const PackedVector2Array &p_sel_min,
			const PackedVector2Array &p_sel_max, const PackedVector2Array &p_positions,
			const PackedInt32Array &p_dirs, const Rect2 &p_area, int p_limit);

	// --- TrainVis (train_vis.gd) ---
	static Vector2 train_vis_rail_vec(int p_dir);
	Dictionary train_vis_boxes(const PackedVector2Array &p_end_a_pos, const PackedInt32Array &p_end_a_dir,
			const PackedInt32Array &p_end_a_layer, const PackedVector2Array &p_end_b_pos,
			const PackedInt32Array &p_end_b_dir, const PackedInt32Array &p_end_b_layer,
			const PackedVector2Array &p_rail_pos, const PackedInt64Array &p_rail_keys,
			const Vector2 &p_stop_pos, int p_stop_dir, int p_count, double p_el_y) const;

	// --- WireTool (wire_tool.gd) ---
	static PackedVector3Array wire_span_tris(const Vector3 &p_a, const Vector3 &p_b, double p_sag, double p_half_width);
	static PackedVector3Array wire_ring_tris(const Vector3 &p_center, double p_radius, double p_half_width, int p_segments);
	static bool wire_sides_differ(const Vector2 &p_first_pos, const Vector2 &p_second_pos,
			const Vector2 &p_rec_pos, int p_rec_dir);
	static bool wire_reach_ok(const Vector2 &p_a_pos, const Vector2 &p_b_pos, double p_limit, double p_slack);

	// --- ResourceHints (resource_hints.gd) ---
	static PackedInt32Array resource_filter_in(const PackedVector2Array &p_positions, const Vector2 &p_pos, double p_r);
	static bool pipe_points_at(const Vector2 &p_rec_pos, int p_rec_dir, const PackedVector2Array &p_offsets,
			const PackedInt32Array &p_dirs, const PackedByteArray &p_flows, bool p_use_fc,
			bool p_has_fo, bool p_crafter, int p_fa, bool p_outputs_only, const Vector2i &p_tile);

	// --- FluidMix (fluid_mix.gd): the different fluids a held pipe, pipe to ground or storage tank would join ---
	static PackedStringArray fluid_mix(Object *p_world, const Dictionary &p_fluids, const Dictionary &p_eprops,
			const String &p_type, int p_proto_id, const Vector2 &p_pos, int p_dir, bool p_mirrored, Object *p_partner);

	// --- StockCouple (stock_couple.gd): [joint of the held stock, joint of the train's, ...] where they would couple ---
	static PackedVector2Array stock_couplings(const Vector2 &p_pos, int p_dir, const PackedVector2Array &p_centres,
			const PackedFloat32Array &p_yaws, double p_joints, double p_pitch, double p_nearer, double p_further);

	// --- SpiderRemote (spider_remote.gd) ---
	static PackedInt32Array spiders_in_rect(const PackedVector2Array &p_positions,
			const PackedVector2Array &p_half_sizes, const PackedInt32Array &p_units, const Rect2 &p_rect);
	static int spider_patrol_from(const PackedVector2Array &p_points, const PackedInt32Array &p_counts,
			const Vector2 &p_to, double p_snap);

	// --- TileBrush (tile_brush.gd) ---
	static TypedArray<Vector2i> tile_brush_coords(const Vector2 &p_at, int p_n);
	static PackedInt32Array tile_brush_eval(const Vector2 &p_at, int p_n, const PackedInt32Array &p_tile_ids,
			const PackedByteArray &p_is_want, const PackedByteArray &p_is_on, const Vector2 &p_reach_from,
			double p_max_reach, bool p_ghost_mode);

	// --- CapsuleAim (capsule_aim.gd) ---
	static bool capsule_in_range(const Vector2 &p_avatar_pos, const Vector2 &p_at, double p_range, bool p_use_on_self);
	static PackedVector3Array capsule_ring_verts(const Vector2 &p_center, double p_radius, double p_y, int p_segments);

	// --- DropLane (drop_lane.gd) ---
	static Vector2 drop_lane_turn(const Vector2 &p_v, int p_dir);
	static Vector2 drop_lane_drop_at(int p_kind, const Vector2 &p_vec, const Vector2 &p_pos, int p_dir, bool p_mirrored);
	static Vector2 drop_lane_shift(const Vector2 &p_drop, const PackedVector2Array &p_belt_pos,
			const PackedInt32Array &p_belt_dir, bool p_mirrored);

	// --- PoleCoverage & CursorOverlay rect algebra (pole_coverage.gd / cursor_overlay.gd) ---
	static Array union_rects(const Array &p_rects);
	static Array minus_rects(const Rect2 &p_rect, const Array &p_holes);
	static Array pole_coverage_areas(const PackedVector2Array &p_positions, const PackedFloat32Array &p_supplies);

	// --- CharacterGltf separable bone-pose / anim-state math (character_gltf.gd) ---
	Dictionary gltf_step_math(double p_delta, double p_distance, bool p_running, bool p_mining, bool p_aiming,
			bool p_firing, bool p_dead, double p_speed, double p_combat, double p_fire_timer, double p_fall,
			double p_run_phase, int p_footfalls, bool p_right_foot) const;
	static Transform3D gltf_compose_point_frame(const Transform3D &p_skel_local, const Transform3D &p_bone_global_pose,
			const Basis &p_basis, const Vector3 &p_offset);
	static Transform3D gltf_local_xform_chain(const Array &p_transforms);
	static int64_t gltf_check_glb_header(const PackedByteArray &p_bytes, int64_t p_file_len);
};

} // namespace godot
